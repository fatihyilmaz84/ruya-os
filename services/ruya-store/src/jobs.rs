//! The job table (`ListJobs`, `JobChanged`): what is queued, running or paused and the last
//! finished jobs, with the job record v2 of ADR-026 (bytes, rate, ETA, queue position), kept so a
//! restarted service still knows them.
//!
//! The file (`/var/lib/ruya-store/jobs`) is a `ruya_jobs::table` file of [`JOBS_FORMAT`]: a
//! header `{"format":1,"counter":N}`, then one job per line ([`RawJob`]). The table module owns
//! the frame and its damage policy (a file that cannot be read as a whole is moved to
//! `jobs.corrupt` and the service starts empty; a newer format keeps the table in memory only,
//! RUY-1330). A line is untrusted input: one that breaks a rule of [`RawJob::info`] is dropped,
//! and every app id, remote, branch and boot id passes its check again.

use crate::app::{valid_branch, valid_remote_name, JobStatus};
use crate::flatpak::{FlatpakError, Operation, Phase};
use crate::overrides::HIGH_RISK;
use crate::refused::RefusedFor;
use ruya_flatpak::valid_app_id;
use ruya_jobs::record::{JobRecord, REASON_INTERRUPTED, REASON_PLAYING};
use ruya_jobs::table::{job_number, Line, TableFile};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

/// `source` of the Store's records.
pub const SOURCE: &str = "store";

/// Finished jobs kept besides the active ones.
pub const FINISHED_KEPT: usize = 20;

/// The longest title kept (a catalogue name; longer ones are cut).
const TITLE_MAX: usize = 256;

/// The longest failure detail kept (Flatpak's message; longer ones are cut).
const DETAIL_MAX: usize = 512;

/// The format of the Store's job table (`ruya_jobs::table`); a change an older reader must not
/// misread raises it.
pub const JOBS_FORMAT: u64 = 1;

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
    /// Refused because the app's override would pass its cap (`refused::RefusedFor::Length`), not
    /// for what the app asks.
    OverrideFull,
}

impl Reason {
    pub fn as_str(self) -> &'static str {
        match self {
            Reason::None => "",
            Reason::Interrupted => REASON_INTERRUPTED,
            Reason::Playing => REASON_PLAYING,
            Reason::Restarted => "restarted",
            Reason::OverrideFull => "override-full",
        }
    }

    fn parse(text: &str) -> Option<Self> {
        Some(match text {
            "" => Reason::None,
            "interrupted" => Reason::Interrupted,
            "playing" => Reason::Playing,
            "restarted" => Reason::Restarted,
            "override-full" => Reason::OverrideFull,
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
    /// The high-risk permissions (`HIGH_RISK`) an admin approved: a version that adds another one is not
    /// deployed (not part of the record).
    pub approved: Vec<String>,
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
            approved: Vec::new(),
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
            rom: None,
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
        if let FlatpakError::Refused(RefusedFor::Length, _) = error {
            self.reason = Reason::OverrideFull;
        }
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

/// One job line of the file, JSON. Every key is needed but `approved` (without it nobody approved
/// anything); a key this service does not know is ignored (RUY-900). Fields are as in [`JobInfo`]; `job` is its id.
#[derive(Serialize, Deserialize)]
struct RawJob {
    job: String,
    app: String,
    title: String,
    kind: String,
    state: String,
    status: String,
    reason: String,
    detail: String,
    percent: u32,
    bytes_done: u64,
    bytes_total: u64,
    started: i64,
    finished: i64,
    remote: String,
    branch: String,
    boot: String,
    #[serde(default)]
    approved: Vec<String>,
}

impl RawJob {
    fn of(j: &JobInfo) -> RawJob {
        RawJob {
            job: j.id.clone(),
            app: j.app.clone(),
            title: clean_title(&j.title),
            kind: j.kind.as_str().into(),
            state: j.state.as_str().into(),
            status: j.status.map_or("", |s| s.as_str()).into(),
            reason: j.reason.as_str().into(),
            detail: one_line(&j.detail, DETAIL_MAX),
            percent: j.percent.min(100),
            bytes_done: j.bytes_done,
            bytes_total: j.bytes_total,
            started: j.started,
            finished: j.finished,
            remote: j.remote.clone(),
            branch: j.branch.clone(),
            boot: j.boot.clone(),
            approved: j.approved.clone(),
        }
    }

    /// The job of a line; `None` when it breaks a rule: a name that is not `job-<n>`, an unknown
    /// kind, state, status or reason, a finished job without a result or an active one with one,
    /// an app id, remote, branch or boot id that fails its check, a remote or branch on a job
    /// that is no install, a pause of a kind that does not download, a detail on a job that did not
    /// fail, or an approval of what is no high-risk permission.
    fn info(self) -> Option<JobInfo> {
        job_number(&self.job)?;
        let kind = JobKind::parse(&self.kind)?;
        let state = JobState::parse(&self.state)?;
        let status = if self.status.is_empty() {
            None
        } else {
            Some(JobStatus::parse(&self.status)?)
        };
        // A finished job has a result, an active one has none.
        if (state == JobState::Finished) != status.is_some() || !valid_app_id(&self.app) {
            return None;
        }
        // Only a job that downloads can be paused.
        if state == JobState::Paused && !kind.resumable() {
            return None;
        }
        if kind == JobKind::Install {
            if !valid_remote_name(&self.remote) || !valid_branch(&self.branch) {
                return None;
            }
        } else if !self.remote.is_empty() || !self.branch.is_empty() {
            return None;
        }
        if !valid_boot(&self.boot) {
            return None;
        }
        if !self
            .approved
            .iter()
            .all(|k| HIGH_RISK.contains(&k.as_str()))
        {
            return None;
        }
        // Only a job that failed has a detail.
        let failed = status.is_some_and(|s| s != JobStatus::Ok && s != JobStatus::Cancelled);
        if !failed && !self.detail.is_empty() {
            return None;
        }
        Some(JobInfo {
            title: if self.title.is_empty() {
                self.app.clone()
            } else {
                clean_title(&self.title)
            },
            id: self.job,
            app: self.app,
            kind,
            state,
            status,
            reason: Reason::parse(&self.reason)?,
            detail: one_line(&self.detail, DETAIL_MAX),
            percent: self.percent.min(100),
            phase: kind.phase(),
            bytes_done: self.bytes_done,
            bytes_total: self.bytes_total,
            rate_bps: 0,
            eta_s: 0,
            position: 0,
            started: self.started,
            finished: self.finished,
            remote: self.remote,
            branch: self.branch,
            boot: self.boot,
            approved: self.approved,
        })
    }
}

/// A job is one line of the table: `ruya_jobs::table` owns the frame, [`RawJob`] the line.
impl Line for JobInfo {
    fn decode(line: &str) -> Option<JobInfo> {
        serde_json::from_str::<RawJob>(line)
            .ok()
            .and_then(RawJob::info)
    }

    fn encode(&self) -> Option<String> {
        serde_json::to_string(&RawJob::of(self)).ok()
    }

    fn id(&self) -> &str {
        &self.id
    }
}

/// The job table at `path` (`/var/lib/ruya-store/jobs`), of [`JOBS_FORMAT`].
pub fn table_file(path: impl Into<PathBuf>) -> TableFile {
    TableFile::new(path, JOBS_FORMAT)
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

    /// The file's content (`ruya_jobs::table`'s frame, the Store's lines).
    fn encode(counter: u64, jobs: &[JobInfo]) -> String {
        ruya_jobs::table::encode(JOBS_FORMAT, counter, jobs)
    }

    /// The counter and the jobs of a table that parses as a whole.
    fn decode(text: &str) -> (u64, Vec<JobInfo>) {
        let loaded = ruya_jobs::table::parse::<JobInfo>(text.as_bytes(), JOBS_FORMAT).unwrap();
        (loaded.counter, loaded.jobs)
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
        paused.approved = vec!["all-devices".into()];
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

    /// The approval of a job is a list of high-risk permissions; without one nobody approved anything.
    #[test]
    fn an_approval_of_something_else_drops_the_line() {
        let mut approved = job(1, JobState::Queued, None);
        approved.approved = vec!["all-devices".into()];
        let line = encode(1, &[approved.clone()]);
        let list = "\"approved\":[\"all-devices\"]";
        assert!(line.contains(list), "{line}");
        assert_eq!(decode(&line).1, [approved.clone()]);
        assert_eq!(decode(&line.replace("all-devices", "network")).1, []);
        approved.approved.clear();
        assert_eq!(decode(&line.replace(&format!(",{list}"), "")).1, [approved]);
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
    fn a_damaged_line_loses_only_that_line() {
        use serde_json::{json, Value};
        let good = job(2, JobState::Queued, None);
        let base: Value = serde_json::from_str(&good.encode().unwrap()).unwrap();
        // The good job's line with some keys changed (`Null` removes the key).
        let with = |changes: &[(&str, Value)]| {
            let mut v = base.clone();
            for (key, value) in changes {
                if value.is_null() {
                    v.as_object_mut().unwrap().remove(*key);
                } else {
                    v[*key] = value.clone();
                }
            }
            v.to_string()
        };
        let lines = [
            with(&[("job", json!("job-x"))]),
            with(&[("job", json!("job-+5"))]),
            with(&[("job", json!("job-5")), ("app", json!("--user"))]),
            with(&[("job", json!("job-6")), ("kind", json!("fly"))]),
            // Finished without a result, active with one.
            with(&[("job", json!("job-7")), ("state", json!("finished"))]),
            with(&[("job", json!("job-8")), ("status", json!("ok"))]),
            with(&[("job", json!("job-9")), ("remote", json!("--x"))]),
            with(&[("job", json!("job-10")), ("branch", json!("../b"))]),
            // A remove cannot pause.
            with(&[
                ("job", json!("job-11")),
                ("kind", json!("remove")),
                ("state", json!("paused")),
                ("remote", json!("")),
                ("branch", json!("")),
            ]),
            with(&[("job", json!("job-12")), ("reason", json!("bored"))]),
            with(&[
                ("job", json!("job-13")),
                ("state", json!("paused")),
                ("boot", json!("/etc")),
            ]),
            with(&[("job", json!("job-14")), ("bytes_done", json!("many"))]),
            // An update has no remote.
            with(&[
                ("job", json!("job-15")),
                ("kind", json!("update")),
                ("branch", json!("")),
            ]),
            with(&[("job", json!("job-16")), ("percent", json!(-1))]),
            with(&[("job", json!("job-17")), ("title", Value::Null)]),
            // A detail on a job that did not fail.
            with(&[("job", json!("job-18")), ("detail", json!("boom"))]),
            with(&[
                ("job", json!("job-19")),
                ("state", json!("finished")),
                ("status", json!("ok")),
                ("detail", json!("boom")),
            ]),
            // The same job twice: the first line wins.
            with(&[("title", json!("Again"))]),
            "half a line".to_owned(),
        ];
        let text = format!(
            "{}{}\n",
            encode(2, std::slice::from_ref(&good)),
            lines.join("\n")
        );
        let loaded = ruya_jobs::table::parse::<JobInfo>(text.as_bytes(), JOBS_FORMAT).unwrap();
        assert_eq!(loaded.jobs, vec![good], "{:?}", loaded.jobs);
        assert_eq!(loaded.dropped, lines.len());
        assert_eq!(loaded.counter, 2, "a dropped line hands out no number");
        // A key a newer image added is ignored (RUY-900).
        let later = with(&[("job", json!("job-3")), ("later", json!(true))]);
        assert_eq!(decode(&format!("{}{later}\n", encode(2, &[]))).1.len(), 1);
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
