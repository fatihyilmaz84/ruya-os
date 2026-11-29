//! The job table (`ListJobs`, `JobChanged`): what is queued, running or paused and the last
//! finished jobs, with the job record v2 of ADR-026 (bytes, rate, ETA, queue position), kept in a
//! small text file so a restarted service still knows them. The file is read as untrusted input:
//! a line that does not parse is dropped, and every app id, remote, branch and boot id passes its
//! check again.

use crate::app::{valid_branch, valid_remote_name, JobStatus};
use crate::flatpak::{FlatpakError, Operation, Phase};
use ruya_flatpak::valid_app_id;
use ruya_jobs::record::{JobRecord, REASON_INTERRUPTED, REASON_PLAYING};

/// `source` of the Store's records.
pub const SOURCE: &str = "store";

/// Finished jobs kept besides the active ones.
pub const FINISHED_KEPT: usize = 20;

/// The longest title kept (a catalogue name; longer ones are cut).
const TITLE_MAX: usize = 256;

/// The longest failure detail kept (Flatpak's message; longer ones are cut).
const DETAIL_MAX: usize = 512;

const HEADER_V1: &str = "ruya-store-jobs 1";
const HEADER_V2: &str = "ruya-store-jobs 2";
/// v3 adds the failure detail (RUY-1316).
const HEADER: &str = "ruya-store-jobs 3";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum JobKind {
    Install,
    Remove,
    Update,
    Rollback,
}

impl JobKind {
    pub fn of(op: &Operation) -> Self {
        match op {
            Operation::Install { .. } => JobKind::Install,
            Operation::Uninstall { .. } => JobKind::Remove,
            Operation::Update { .. } => JobKind::Update,
            Operation::Rollback { .. } => JobKind::Rollback,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            JobKind::Install => "install",
            JobKind::Remove => "remove",
            JobKind::Update => "update",
            JobKind::Rollback => "rollback",
        }
    }

    fn parse(text: &str) -> Option<Self> {
        Some(match text {
            "install" => JobKind::Install,
            "remove" => JobKind::Remove,
            "update" => JobKind::Update,
            "rollback" => JobKind::Rollback,
            _ => return None,
        })
    }

    /// The phase a job of this kind starts in.
    pub fn phase(self) -> Phase {
        match self {
            JobKind::Install => Phase::Install,
            JobKind::Remove => Phase::Remove,
            JobKind::Update | JobKind::Rollback => Phase::Update,
        }
    }

    /// PauseJob is offered: the kinds that download (`resumable` of the record). A remove or a
    /// rollback fetches nothing a pause could keep.
    pub fn resumable(self) -> bool {
        matches!(self, JobKind::Install | JobKind::Update)
    }
}

/// Where a job is: the served record's states, all four (a job stopped by PauseJob or the download
/// policy keeps its place in the table, not in the queue, and runs again after ResumeJob).
pub use ruya_jobs::record::State as JobState;

/// `reason` of the record.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Reason {
    #[default]
    None,
    /// The service died while the job was queued or running (it is finished, `failed`).
    Interrupted,
    /// Paused by the download policy, not by the player (RUY-31); ResumeJob clears it.
    Playing,
    /// Paused in an earlier boot: the objects it fetched are gone, Resume starts over.
    Restarted,
}

impl Reason {
    pub fn as_str(self) -> &'static str {
        match self {
            Reason::None => "",
            Reason::Interrupted => REASON_INTERRUPTED,
            Reason::Playing => REASON_PLAYING,
            Reason::Restarted => "restarted",
        }
    }

    fn parse(text: &str) -> Option<Self> {
        Some(match text {
            "" => Reason::None,
            "interrupted" => Reason::Interrupted,
            "playing" => Reason::Playing,
            "restarted" => Reason::Restarted,
            _ => return None,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JobInfo {
    pub id: String,
    pub app: String,
    /// The app's name from the catalogue when it was queued, else its id.
    pub title: String,
    pub kind: JobKind,
    pub state: JobState,
    /// Set once the job is finished.
    pub status: Option<JobStatus>,
    pub reason: Reason,
    /// Why a job Flatpak failed, in Flatpak's words (one line, never empty for one); "" otherwise.
    pub detail: String,
    /// Never decreasing within a job, across its runs too.
    pub percent: u32,
    pub phase: Phase,
    /// Network bytes of all the job's runs.
    pub bytes_done: u64,
    /// The download size of the last run's operations; 0 = unknown.
    pub bytes_total: u64,
    /// Smoothed, 0 = unknown (`ruya_jobs::Rate`); only while running.
    pub rate_bps: u64,
    /// 0 = unknown (`ruya_jobs::eta_s`); only while running.
    pub eta_s: u32,
    /// 1-based among the queued jobs, 0 otherwise (kept by the service as the queue changes).
    pub position: u32,
    /// Unix seconds it first ran (0: never) and finished (0: not yet).
    pub started: i64,
    pub finished: i64,
    /// An install's remote and branch: what it runs again after a pause, also after a restart.
    pub remote: String,
    pub branch: String,
    /// The boot id a paused job was paused in ("" otherwise): its fetched objects live only there.
    pub boot: String,
}

impl JobInfo {
    pub fn queued(id: &str, op: &Operation, title: &str) -> Self {
        let kind = JobKind::of(op);
        let (remote, branch) = match op {
            Operation::Install { remote, branch, .. } => (remote.clone(), branch.clone()),
            _ => (String::new(), String::new()),
        };
        JobInfo {
            id: id.to_owned(),
            app: op.app().to_owned(),
            title: if title.is_empty() {
                op.app().to_owned()
            } else {
                clean_title(title)
            },
            kind,
            state: JobState::Queued,
            status: None,
            reason: Reason::None,
            detail: String::new(),
            percent: 0,
            phase: kind.phase(),
            bytes_done: 0,
            bytes_total: 0,
            rate_bps: 0,
            eta_s: 0,
            position: 0,
            started: 0,
            finished: 0,
            remote,
            branch,
            boot: String::new(),
        }
    }

    pub fn is_active(&self) -> bool {
        self.state != JobState::Finished
    }

    pub fn resumable(&self) -> bool {
        self.kind.resumable()
    }

    /// The served record v2 (`ruya_jobs::record`), with the failure `detail` always.
    pub fn to_record(&self) -> JobRecord {
        JobRecord {
            id: self.id.clone(),
            source: SOURCE,
            kind: self.kind.as_str(),
            app: self.app.clone(),
            title: self.title.clone(),
            state: self.state,
            status: self.status.map_or("", |s| s.as_str()).to_owned(),
            reason: self.reason.as_str().to_owned(),
            phase: self.phase.as_str(),
            percent: self.percent,
            bytes_done: self.bytes_done,
            bytes_total: self.bytes_total,
            rate_bps: self.rate_bps,
            eta_s: self.eta_s,
            position: self.position,
            resumable: self.resumable(),
            started: self.started,
            finished: self.finished,
            detail: Some(self.detail.clone()),
            path: None,
        }
    }

    /// The transaction a paused job runs again (installs and updates; nothing else pauses).
    pub fn operation(&self) -> Option<Operation> {
        match self.kind {
            JobKind::Install => Some(Operation::Install {
                id: self.app.clone(),
                remote: self.remote.clone(),
                branch: self.branch.clone(),
            }),
            JobKind::Update => Some(Operation::Update {
                id: self.app.clone(),
            }),
            JobKind::Remove | JobKind::Rollback => None,
        }
    }

    /// The job ends: no rate, no place in the queue, `finished` set.
    pub fn finish(&mut self, status: JobStatus, now: i64) {
        self.state = JobState::Finished;
        self.status = Some(status);
        self.detail.clear();
        if status == JobStatus::Ok {
            self.percent = 100;
        }
        self.rate_bps = 0;
        self.eta_s = 0;
        self.position = 0;
        self.boot.clear();
        self.finished = now;
    }

    /// The job ends because Flatpak failed it: `finish` with the failure's status and its words.
    pub fn fail(&mut self, error: &FlatpakError, now: i64) {
        self.finish(error.job_status(), now);
        self.detail = one_line(error.detail(), DETAIL_MAX);
    }
}

/// A catalogue name as one line of bounded length (`one_line`).
fn clean_title(title: &str) -> String {
    one_line(title, TITLE_MAX)
}

/// Text as one line: control characters (tabs, newlines) become spaces, cut to `max` bytes on a
/// character boundary.
fn one_line(text: &str, max: usize) -> String {
    let mut out = String::new();
    for c in text.chars() {
        let c = if c.is_control() { ' ' } else { c };
        if out.len() + c.len_utf8() > max {
            break;
        }
        out.push(c);
    }
    out
}

/// A boot id as `/proc/sys/kernel/random/boot_id` has it (hex and dashes).
pub fn valid_boot(boot: &str) -> bool {
    boot.len() <= 64 && boot.chars().all(|c| c.is_ascii_hexdigit() || c == '-')
}

/// Drops the oldest finished jobs beyond `FINISHED_KEPT`; active jobs stay.
pub fn trim(jobs: &mut Vec<JobInfo>) {
    let finished = jobs.iter().filter(|j| !j.is_active()).count();
    let mut drop = finished.saturating_sub(FINISHED_KEPT);
    jobs.retain(|j| {
        if drop > 0 && !j.is_active() {
            drop -= 1;
            false
        } else {
            true
        }
    });
}

/// The number in "job-12".
pub fn job_number(id: &str) -> Option<u64> {
    id.strip_prefix("job-")?.parse().ok()
}

/// The file's content: the highest job number handed out (names are never reused), then one line
/// per job. Fields are tab-separated; none can contain a tab (ids, remotes and branches are
/// validated, the title is cleaned, the rest are fixed words and numbers).
pub fn encode(counter: u64, jobs: &[JobInfo]) -> String {
    let mut text = format!("{HEADER}\ncounter\t{counter}\n");
    for j in jobs {
        text.push_str(&format!(
            "job\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\t{}\n",
            j.id,
            j.app,
            j.kind.as_str(),
            j.state.as_str(),
            j.status.map_or("", |s| s.as_str()),
            j.reason.as_str(),
            j.percent.min(100),
            j.bytes_done,
            j.bytes_total,
            j.started,
            j.finished,
            j.remote,
            j.branch,
            j.boot,
            clean_title(&j.title),
            one_line(&j.detail, DETAIL_MAX),
        ));
    }
    text
}

/// The counter and the jobs of a file written by `encode` (or by an older service, without the
/// v2 fields or the v3 detail); nothing for a file that is not one. The counter is at least the
/// highest number of any job read.
pub fn decode(text: &str) -> (u64, Vec<JobInfo>) {
    let mut lines = text.lines();
    let version = match lines.next() {
        Some(HEADER) => 3,
        Some(HEADER_V2) => 2,
        Some(HEADER_V1) => 1,
        _ => return (0, Vec::new()),
    };
    let mut counter = 0u64;
    let mut jobs: Vec<JobInfo> = Vec::new();
    for line in lines {
        let f: Vec<&str> = line.split('\t').collect();
        if let ["counter", n] = f.as_slice() {
            counter = counter.max(n.parse().unwrap_or(0));
            continue;
        }
        let job = match version {
            1 => job_v1(&f),
            2 => job_v2(&f),
            _ => job_v3(&f),
        };
        let Some(job) = job else {
            continue;
        };
        if jobs.iter().any(|j| j.id == job.id) {
            continue;
        }
        if let Some(number) = job_number(&job.id) {
            counter = counter.max(number);
        }
        jobs.push(job);
    }
    (counter, jobs)
}

/// The fields every version has: id, app, kind, state, status, reason, percent.
fn job_common(f: &[&str]) -> Option<JobInfo> {
    let [id, app, kind, state, status, reason, percent, ..] = f else {
        return None;
    };
    job_number(id)?;
    let kind = JobKind::parse(kind)?;
    let state = JobState::parse(state)?;
    let status = if status.is_empty() {
        None
    } else {
        Some(JobStatus::parse(status)?)
    };
    // A finished job has a result, an active one has none.
    if (state == JobState::Finished) != status.is_some() || !valid_app_id(app) {
        return None;
    }
    // Only a job that downloads can be paused.
    if state == JobState::Paused && !kind.resumable() {
        return None;
    }
    Some(JobInfo {
        id: (*id).to_owned(),
        app: (*app).to_owned(),
        title: (*app).to_owned(),
        kind,
        state,
        status,
        reason: Reason::parse(reason)?,
        detail: String::new(),
        percent: percent.parse::<u32>().unwrap_or(0).min(100),
        phase: kind.phase(),
        bytes_done: 0,
        bytes_total: 0,
        rate_bps: 0,
        eta_s: 0,
        position: 0,
        started: 0,
        finished: 0,
        remote: String::new(),
        branch: String::new(),
        boot: String::new(),
    })
}

fn job_v1(f: &[&str]) -> Option<JobInfo> {
    let ["job", rest @ ..] = f else {
        return None;
    };
    if rest.len() != 7 {
        return None;
    }
    let job = job_common(rest)?;
    // v1 knew no pause.
    (job.state != JobState::Paused).then_some(job)
}

fn job_v2(f: &[&str]) -> Option<JobInfo> {
    let ["job", rest @ ..] = f else {
        return None;
    };
    let [_, _, _, _, _, _, _, bytes_done, bytes_total, started, finished, remote, branch, boot, title] =
        rest
    else {
        return None;
    };
    let mut job = job_common(rest)?;
    job.bytes_done = bytes_done.parse().ok()?;
    job.bytes_total = bytes_total.parse().ok()?;
    job.started = started.parse().ok()?;
    job.finished = finished.parse().ok()?;
    if job.kind == JobKind::Install {
        if !valid_remote_name(remote) || !valid_branch(branch) {
            return None;
        }
        job.remote = (*remote).to_owned();
        job.branch = (*branch).to_owned();
    } else if !remote.is_empty() || !branch.is_empty() {
        return None;
    }
    if !valid_boot(boot) {
        return None;
    }
    job.boot = (*boot).to_owned();
    if !title.is_empty() {
        job.title = clean_title(title);
    }
    Some(job)
}

/// v2's fields, then the failure detail, which only a job that finished with a failure has.
fn job_v3(f: &[&str]) -> Option<JobInfo> {
    let [v2 @ .., detail] = f else {
        return None;
    };
    let mut job = job_v2(v2)?;
    let failed = job
        .status
        .is_some_and(|s| s != JobStatus::Ok && s != JobStatus::Cancelled);
    if !failed && !detail.is_empty() {
        return None;
    }
    job.detail = one_line(detail, DETAIL_MAX);
    Some(job)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn job(n: u64, state: JobState, status: Option<JobStatus>) -> JobInfo {
        let mut j = JobInfo::queued(
            &format!("job-{n}"),
            &Operation::Install {
                id: "org.example.Racer".into(),
                remote: "ruyaos".into(),
                branch: "stable".into(),
            },
            "Turbo Racer",
        );
        j.state = state;
        j.status = status;
        j.percent = 40;
        j
    }

    fn update(id: &str) -> Operation {
        Operation::Update { id: id.into() }
    }

    #[test]
    fn the_file_round_trips() {
        let mut interrupted = job(3, JobState::Finished, Some(JobStatus::Failed));
        interrupted.reason = Reason::Interrupted;
        let mut failed = job(8, JobState::Finished, None);
        failed.fail(
            &FlatpakError::Other("Ref app/org.example.Racer/x86_64/master not installed".into()),
            1_790_000_200,
        );
        let mut paused = job(5, JobState::Paused, None);
        paused.bytes_done = 123_456_789;
        paused.bytes_total = 300_000_000;
        paused.started = 1_790_000_000;
        paused.boot = "6c1e8a2e-1d2f-4b8a-9a55-0f1e2d3c4b5a".into();
        paused.reason = Reason::Playing;
        let mut cancelled = job(6, JobState::Finished, Some(JobStatus::Cancelled));
        cancelled.finished = 1_790_000_100;
        let mut queued_update = JobInfo::queued("job-7", &update("org.example.Racer"), "Racer");
        queued_update.percent = 3;
        let jobs = vec![
            job(1, JobState::Finished, Some(JobStatus::Ok)),
            job(2, JobState::Running, None),
            interrupted,
            job(4, JobState::Queued, None),
            paused,
            cancelled,
            queued_update,
            failed,
        ];
        let (counter, back) = decode(&encode(9, &jobs));
        assert_eq!(
            counter, 9,
            "the counter outlives the jobs that were trimmed"
        );
        assert_eq!(back, jobs);
    }

    #[test]
    fn a_title_is_one_line_of_bounded_length() {
        let j = JobInfo::queued(
            "job-1",
            &update("org.example.Racer"),
            "Turbo\tRacer\nDeluxe",
        );
        assert_eq!(j.title, "Turbo Racer Deluxe");
        let long = JobInfo::queued("job-2", &update("org.a.B"), &"é".repeat(300));
        assert!(long.title.len() <= TITLE_MAX && long.title.chars().all(|c| c == 'é'));
        let none = JobInfo::queued("job-3", &update("org.a.B"), "");
        assert_eq!(none.title, "org.a.B", "no name: the id");
        assert_eq!(decode(&encode(3, std::slice::from_ref(&j))).1, [j]);
    }

    #[test]
    fn a_v1_file_is_still_read() {
        let text = "ruya-store-jobs 1\ncounter\t4\n\
                    job\tjob-3\torg.example.Racer\tinstall\tfinished\tfailed\tinterrupted\t40\n\
                    job\tjob-4\torg.example.Racer\tupdate\tqueued\t\t\t0\n";
        let (counter, jobs) = decode(text);
        assert_eq!(counter, 4);
        assert_eq!(jobs.len(), 2);
        assert_eq!(jobs[0].reason, Reason::Interrupted);
        assert_eq!(
            (jobs[0].bytes_done, jobs[0].title.as_str()),
            (0, "org.example.Racer")
        );
        assert_eq!(jobs[1].kind, JobKind::Update);
    }

    #[test]
    fn a_v2_file_is_still_read_without_a_detail() {
        let text = "ruya-store-jobs 2\ncounter\t2\n\
                    job\tjob-2\torg.example.Racer\tremove\tfinished\tfailed\t\t0\t0\t0\t0\t9\t\t\t\tRacer\n";
        let (counter, jobs) = decode(text);
        assert_eq!((counter, jobs.len()), (2, 1));
        assert_eq!(
            (jobs[0].status, jobs[0].detail.as_str()),
            (Some(JobStatus::Failed), "")
        );
    }

    #[test]
    fn a_failure_detail_is_one_bounded_line_and_a_new_run_clears_it() {
        let mut j = job(1, JobState::Running, None);
        j.fail(&FlatpakError::Network("a\tb\nc".into()), 5);
        assert_eq!(
            (j.status, j.detail.as_str()),
            (Some(JobStatus::Network), "a b c")
        );
        j.fail(&FlatpakError::Other("é".repeat(400)), 5);
        assert!(j.detail.len() <= DETAIL_MAX && j.detail.chars().all(|c| c == 'é'));
        j.fail(&FlatpakError::Other(String::new()), 5);
        assert!(!j.detail.is_empty(), "never an empty detail for a failure");
        j.finish(JobStatus::Ok, 6);
        assert_eq!(j.detail, "", "only a failure has a detail");
    }

    #[test]
    fn the_counter_is_at_least_the_highest_job() {
        let text = encode(0, &[job(7, JobState::Queued, None)]);
        assert_eq!(decode(&text).0, 7);
    }

    #[test]
    fn a_damaged_file_gives_what_is_readable() {
        assert_eq!(decode(""), (0, Vec::new()));
        assert_eq!(decode("something else\ncounter\t5\n"), (0, Vec::new()));
        let good = encode(2, &[job(2, JobState::Queued, None)]);
        // Each line a v3 one (an empty detail last) with one defect.
        let line = |fields: &str| format!("job\t{fields}\t\n");
        let tail = "\t0\t0\t0\t0\t0";
        let text = [
            good,
            line(&format!("job-x\torg.example.Racer\tinstall\tqueued\t\t{tail}\truyaos\tstable\t\tR")),
            line(&format!("job-5\t--user\tinstall\tqueued\t\t{tail}\truyaos\tstable\t\tR")),
            line(&format!("job-6\torg.example.Racer\tfly\tqueued\t\t{tail}\truyaos\tstable\t\tR")),
            line(&format!("job-7\torg.example.Racer\tinstall\tfinished\t\t{tail}\truyaos\tstable\t\tR")),
            line(&format!("job-8\torg.example.Racer\tinstall\tqueued\tok\t{tail}\truyaos\tstable\t\tR")),
            line(&format!("job-9\torg.example.Racer\tinstall\tqueued\t\t{tail}\t--x\tstable\t\tR")),
            line(&format!("job-10\torg.example.Racer\tinstall\tqueued\t\t{tail}\truyaos\t../b\t\tR")),
            line(&format!("job-11\torg.example.Racer\tremove\tpaused\t\t{tail}\t\t\t\tR")),
            line(&format!("job-12\torg.example.Racer\tinstall\tpaused\t\tbored{tail}\truyaos\tstable\t\tR")),
            line(&format!("job-13\torg.example.Racer\tinstall\tpaused\t\t{tail}\truyaos\tstable\t/etc\tR")),
            line("job-14\torg.example.Racer\tinstall\tqueued\t\t\t0\tmany\t0\t0\t0\truyaos\tstable\t\tR"),
            line(&format!("job-15\torg.example.Racer\tupdate\tqueued\t\t{tail}\truyaos\t\t\tR")),
            line(&format!("job-16\torg.example.Racer\tinstall\tqueued\t\t{tail}\truyaos\tstable\t\tR\textra")),
            line(&format!("job-2\torg.example.Racer\tinstall\tqueued\t\t{tail}\truyaos\tstable\t\tR")),
            // A detail on a job that did not fail.
            format!("job\tjob-17\torg.example.Racer\tinstall\tqueued\t\t{tail}\truyaos\tstable\t\tR\tboom\n"),
            format!("job\tjob-18\torg.example.Racer\tinstall\tfinished\tok\t{tail}\truyaos\tstable\t\tR\tboom\n"),
            "half a line\n".to_owned(),
        ]
        .concat();
        let (counter, jobs) = decode(&text);
        assert_eq!(jobs.len(), 1, "{jobs:?}");
        assert_eq!(counter, 2);
    }

    #[test]
    fn only_the_newest_finished_jobs_are_kept() {
        let mut jobs: Vec<JobInfo> = (1..=25)
            .map(|n| job(n, JobState::Finished, Some(JobStatus::Ok)))
            .collect();
        jobs.insert(0, job(100, JobState::Running, None));
        trim(&mut jobs);
        assert_eq!(jobs.len(), FINISHED_KEPT + 1);
        assert_eq!(jobs[0].id, "job-100", "an active job is never dropped");
        assert_eq!(jobs[1].id, "job-6", "the oldest finished ones went");
    }

    #[test]
    fn only_jobs_that_download_are_resumable() {
        assert!(JobKind::Install.resumable());
        assert!(JobKind::Update.resumable());
        assert!(!JobKind::Remove.resumable());
        assert!(!JobKind::Rollback.resumable());
    }
}
