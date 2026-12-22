//! The job table: what is queued or running and the last finished jobs, kept in a small file so a
//! restarted service still knows them (`Play1.ListJobs`, RUY-96). The record uses ADR-026's v2
//! field names where they apply (`job`, `source` = `"play"`, `kind`, `state`, `phase`,
//! `bytes_done`, `bytes_total`, `started`, `finished`, `error`) plus the contract's own (`path`,
//! `app`, `status`, `reason`, `percent`).
//!
//! The file (`<state>/jobs`) is a `ruya_jobs::table` file of format [`JOBS_FORMAT`]: a header
//! `{"format":1,"counter":N}`, then one job per line ([`RawJob`]). The table module owns the
//! frame and its damage policy (a line that does not parse or breaks a rule is dropped; a file
//! that cannot be read as a whole is moved to `jobs.corrupt` and the service starts empty; a
//! newer format keeps the table in memory only, RUY-1330). Nothing in it is ever resumed: a job
//! left queued or running is settled once to `failed` with the reason `interrupted`.
//!
//! **Forward-compatible (RUY-900):** a key this service does not know, in the header or on a job
//! line, is ignored, so a file written by a newer image still reads after a bootc rollback. A
//! field may only be added with a safe default for a reader that does not know it; a change an
//! older reader must not misread raises `format`.

use crate::core::codes;
use crate::core::status::{JobStatus, Phase};
use ruya_jobs::record::{self as served, State, REASON_INTERRUPTED};
use ruya_jobs::table::{job_number, Line, TableFile};
use ruya_play_format::Problem;
use ruya_play_trust::time::UnixSeconds;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

/// `source` of Play's records.
pub const SOURCE: &str = "play";
/// Finished jobs kept besides the active ones (the contract's "last 20").
pub const FINISHED_KEPT: usize = 20;
/// The format of the file this console writes.
pub const JOBS_FORMAT: u64 = 1;
/// Most bytes of a package path in a record.
pub const MAX_PATH_BYTES: usize = 4096;
/// Most bytes of an app's display name in a record.
pub const MAX_NAME_BYTES: usize = 1024;

/// What a job does.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum JobKind {
    /// Import a package.
    Install,
    /// Re-hash an installed package (RUY-100).
    Verify,
    /// Uninstall an installed package (RUY-816).
    Remove,
    /// Bring back the build an update replaced (RUY-1245). An older reader skips such a line (an
    /// unknown word), so a table written here still reads after a bootc rollback.
    Rollback,
}

impl JobKind {
    /// The contract's word.
    pub fn as_str(self) -> &'static str {
        match self {
            JobKind::Install => "install",
            JobKind::Verify => "verify",
            JobKind::Remove => "remove",
            JobKind::Rollback => "rollback",
        }
    }

    fn parse(word: &str) -> Option<JobKind> {
        match word {
            "install" => Some(JobKind::Install),
            "verify" => Some(JobKind::Verify),
            "remove" => Some(JobKind::Remove),
            "rollback" => Some(JobKind::Rollback),
            _ => None,
        }
    }
}

/// Where a job is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum JobState {
    /// Waiting for the one running job.
    Queued,
    /// Running.
    Running,
    /// Done; `status` says how.
    Finished,
}

impl From<JobState> for State {
    fn from(state: JobState) -> State {
        match state {
            JobState::Queued => State::Queued,
            JobState::Running => State::Running,
            JobState::Finished => State::Finished,
        }
    }
}

impl JobState {
    /// The contract's word (the served record's, `ruya_jobs::record::State`).
    pub fn as_str(self) -> &'static str {
        State::from(self).as_str()
    }

    fn parse(word: &str) -> Option<JobState> {
        match word {
            "queued" => Some(JobState::Queued),
            "running" => Some(JobState::Running),
            "finished" => Some(JobState::Finished),
            _ => None,
        }
    }
}

/// One job.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JobRecord {
    /// `job-N`; names are never reused.
    pub job: String,
    /// What it does.
    pub kind: JobKind,
    /// The package path (install) or `""` (verify).
    pub path: String,
    /// `play.<id>` once the manifest is read, else `""`.
    pub app: String,
    /// The app's display name (English, else the first language) once known, else `""`
    /// (RUY-816: a toast after a restart says what the job was about). Private: written only by
    /// [`JobRecord::set_name`], read by [`JobRecord::name`] (RUY-1153).
    name: String,
    /// Where it is.
    pub state: JobState,
    /// Set once finished.
    pub status: Option<JobStatus>,
    /// The service stopped while the job was queued or running.
    pub interrupted: bool,
    /// The current phase.
    pub phase: Phase,
    /// 0-100, never decreasing.
    pub percent: u32,
    /// Payload bytes written so far.
    pub bytes_done: u64,
    /// Payload bytes in all (0 = not known yet).
    pub bytes_total: u64,
    /// When it started running (0 = not yet).
    pub started: UnixSeconds,
    /// When it finished (0 = not yet).
    pub finished: UnixSeconds,
    /// The code of the first problem of a job that did not end `ok`, else `""`.
    pub error: String,
}

impl JobRecord {
    /// The app's display name, `""` when unknown.
    pub fn name(&self) -> &str {
        &self.name
    }

    /// The one writer of the name (RUY-1153): text that is not the record's own rule
    /// ([`plain_text`] of at most [`MAX_NAME_BYTES`], the rule the job file is loaded with) gives
    /// `""`, so no record is written that the next start would drop.
    pub fn set_name(&mut self, name: &str) {
        self.name = if plain_text(name, MAX_NAME_BYTES) {
            name.to_owned()
        } else {
            String::new()
        };
    }

    /// A new queued job.
    pub fn queued(job: &str, kind: JobKind, path: &str) -> JobRecord {
        JobRecord {
            job: job.to_string(),
            kind,
            path: path.to_string(),
            app: String::new(),
            name: String::new(),
            state: JobState::Queued,
            status: None,
            interrupted: false,
            phase: Phase::None,
            percent: 0,
            bytes_done: 0,
            bytes_total: 0,
            started: 0,
            finished: 0,
            error: String::new(),
        }
    }

    /// Queued or running.
    pub fn is_active(&self) -> bool {
        self.state != JobState::Finished
    }

    /// `"interrupted"` or `""` (the contract's `reason`).
    pub fn reason(&self) -> &'static str {
        if self.interrupted {
            REASON_INTERRUPTED
        } else {
            ""
        }
    }

    /// The served record v2 (`ruya_jobs::record`) with source "play" and the package `path`;
    /// `position` is its place among the queued jobs ([`positions`](crate::dbus::positions)). A
    /// `.play` job is not paused and measures no rate: `resumable` is false, `rate_bps` and
    /// `eta_s` are 0 (unknown). The title is the app's name ([`JobRecord::name`]); `status` is
    /// served once finished; `percent` is clamped to 100.
    pub fn to_record(&self, position: u32) -> served::JobRecord {
        let status = match (self.state, self.status) {
            (JobState::Finished, Some(s)) => s.as_str(),
            _ => "",
        };
        served::JobRecord {
            id: self.job.clone(),
            source: SOURCE,
            kind: self.kind.as_str(),
            app: self.app.clone(),
            title: self.name.clone(),
            state: self.state.into(),
            status: status.to_owned(),
            reason: self.reason().to_owned(),
            phase: self.phase.as_str(),
            percent: self.percent.min(100),
            bytes_done: self.bytes_done,
            bytes_total: self.bytes_total,
            rate_bps: 0,
            eta_s: 0,
            position,
            resumable: false,
            started: self.started,
            finished: self.finished,
            detail: None,
            path: Some(self.path.clone()),
            import: None,
        }
    }

    /// Finish with `status`; `error` is the first problem's code.
    pub fn finish(&mut self, status: JobStatus, error: &str, now: UnixSeconds) {
        self.state = JobState::Finished;
        self.status = Some(status);
        self.error = if status == JobStatus::Ok {
            String::new()
        } else {
            error.to_string()
        };
        self.finished = now;
        if status == JobStatus::Ok {
            self.percent = 100;
        }
    }
}

/// Drop the oldest finished jobs beyond [`FINISHED_KEPT`]; active jobs stay.
pub fn trim(jobs: &mut Vec<JobRecord>) {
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

/// Settle what a previous run left queued or running: `failed`, reason `interrupted`, error
/// `job.interrupted`. Nothing is resumed. Returns how many jobs changed.
pub fn settle(jobs: &mut [JobRecord], now: UnixSeconds) -> usize {
    let mut n = 0;
    for j in jobs.iter_mut().filter(|j| j.is_active()) {
        j.interrupted = true;
        j.finish(JobStatus::Failed, codes::JOB_INTERRUPTED, now);
        n += 1;
    }
    n
}

#[derive(Serialize, Deserialize)]
struct RawJob {
    job: String,
    source: String,
    kind: String,
    path: String,
    app: String,
    /// Added by RUY-816: a file written before it has no name.
    #[serde(default)]
    name: String,
    state: String,
    status: String,
    reason: String,
    phase: String,
    percent: u32,
    bytes_done: u64,
    bytes_total: u64,
    started: i64,
    finished: i64,
    error: String,
}

/// At most `max` bytes of `ruya_ids::plain_text` (no control character, no direction override):
/// the rule of a job record, at load and at every gate that writes one (`queue_install`, `name_in`).
pub(crate) fn plain_text(s: &str, max: usize) -> bool {
    s.len() <= max && ruya_ids::plain_text(s)
}

/// Empty (a job without an app) or a `.play` package's Flatpak id: `play.` and an id
/// `valid_app_id` accepts.
fn valid_app(app: &str) -> bool {
    app.is_empty() || (app.starts_with("play.") && ruya_flatpak::valid_app_id(app))
}

fn valid_code(code: &str) -> bool {
    code.len() <= 64
        && code
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'.' || b == b'_')
}

impl RawJob {
    fn of(j: &JobRecord) -> RawJob {
        RawJob {
            job: j.job.clone(),
            source: SOURCE.into(),
            kind: j.kind.as_str().into(),
            path: j.path.clone(),
            app: j.app.clone(),
            name: j.name.clone(),
            state: j.state.as_str().into(),
            status: j.status.map_or("", JobStatus::as_str).into(),
            reason: j.reason().into(),
            phase: j.phase.as_str().into(),
            percent: j.percent.min(100),
            bytes_done: j.bytes_done,
            bytes_total: j.bytes_total,
            started: j.started,
            finished: j.finished,
            error: j.error.clone(),
        }
    }

    fn record(self) -> Option<JobRecord> {
        job_number(&self.job)?;
        let kind = JobKind::parse(&self.kind)?;
        let state = JobState::parse(&self.state)?;
        let phase = Phase::parse(&self.phase)?;
        let status = match self.status.as_str() {
            "" => None,
            s => Some(JobStatus::parse(s)?),
        };
        let interrupted = match self.reason.as_str() {
            "" => false,
            "interrupted" => true,
            _ => return None,
        };
        // A finished job has a result, an active one has none.
        let ok = self.source == SOURCE
            && (state == JobState::Finished) == status.is_some()
            && plain_text(&self.path, MAX_PATH_BYTES)
            && valid_app(&self.app)
            && plain_text(&self.name, MAX_NAME_BYTES)
            && valid_code(&self.error)
            && self.percent <= 100
            && self.started >= 0
            && self.finished >= 0;
        ok.then_some(JobRecord {
            job: self.job,
            kind,
            path: self.path,
            app: self.app,
            name: self.name,
            state,
            status,
            interrupted,
            phase,
            percent: self.percent,
            bytes_done: self.bytes_done,
            bytes_total: self.bytes_total,
            started: self.started,
            finished: self.finished,
            error: self.error,
        })
    }
}

/// One line of the job table: the frame (header, counter, dedup, damage) is
/// `ruya_jobs::table`'s; a line that breaks a rule of [`RawJob::record`] is dropped, an unknown
/// key on it is ignored (RUY-900).
impl Line for JobRecord {
    fn decode(line: &str) -> Option<JobRecord> {
        serde_json::from_str::<RawJob>(line)
            .ok()
            .and_then(RawJob::record)
    }

    fn encode(&self) -> Option<String> {
        serde_json::to_string(&RawJob::of(self)).ok()
    }

    fn id(&self) -> &str {
        &self.job
    }
}

/// The job table at `path` (`<state>/jobs`), of [`JOBS_FORMAT`].
pub fn table_file(path: impl Into<PathBuf>) -> TableFile {
    TableFile::new(path, JOBS_FORMAT)
}

/// The most problems [`problem_log_lines`] writes for one job.
pub const MAX_LOGGED_PROBLEMS: usize = 8;
/// The most characters of one field of a logged problem.
pub const MAX_LOGGED_FIELD: usize = 256;

/// The journal lines for a job that did not end `ok` (RUY-866): the job record keeps only the
/// first code, so the message (the io error text, the rule that was broken) is logged here, one
/// line per problem, at most [`MAX_LOGGED_PROBLEMS`], each field cleaned of control characters
/// and cut to [`MAX_LOGGED_FIELD`] characters. Problems never carry secrets (05 §7). No lines for
/// an `ok` or a `cancelled` job.
pub fn problem_log_lines(job: &str, status: JobStatus, problems: &[Problem]) -> Vec<String> {
    if matches!(status, JobStatus::Ok | JobStatus::Cancelled) {
        return Vec::new();
    }
    let clean = |s: &str| -> String {
        s.chars()
            .map(|c| if c.is_control() { ' ' } else { c })
            .take(MAX_LOGGED_FIELD)
            .collect()
    };
    let mut out: Vec<String> = problems
        .iter()
        .take(MAX_LOGGED_PROBLEMS)
        .map(|p| {
            format!(
                "ruya-play: {} {}: {} {}: {}",
                clean(job),
                status.as_str(),
                clean(&p.code),
                clean(&p.path),
                clean(&p.message)
            )
        })
        .collect();
    if problems.len() > MAX_LOGGED_PROBLEMS {
        out.push(format!(
            "ruya-play: {} {}: {} more problems",
            clean(job),
            status.as_str(),
            problems.len() - MAX_LOGGED_PROBLEMS
        ));
    }
    if out.is_empty() {
        out.push(format!(
            "ruya-play: {} {}: no problem given",
            clean(job),
            status.as_str()
        ));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_jobs::table::{self, Unreadable};

    fn encode(counter: u64, jobs: &[JobRecord]) -> String {
        table::encode(JOBS_FORMAT, counter, jobs)
    }

    /// The counter and the jobs of a table that parses as a whole.
    fn decode(text: &str) -> (u64, Vec<JobRecord>) {
        let loaded = table::parse::<JobRecord>(text.as_bytes(), JOBS_FORMAT).unwrap();
        (loaded.counter, loaded.jobs)
    }

    #[test]
    fn a_job_app_is_empty_or_a_play_flatpak_id() {
        assert!(valid_app(""));
        assert!(valid_app("play.com.example.mini"));
        // Not Flatpak ids: one element too few, an element opening with a digit, a stray `/`.
        for bad in [
            "play.mini",
            "play.com.1x.mini",
            "play.com.ex/ample.x",
            "org.example.Racer",
        ] {
            assert!(!valid_app(bad), "{bad:?}");
        }
    }

    #[test]
    fn a_failed_job_logs_each_problem_cleaned_and_bounded() {
        let p = Problem::new(
            codes::STAGING_IO,
            "",
            "Writing into the staging folder failed (Not a directory (os error 20)).\n\x1b[2Jx",
        );
        let lines = problem_log_lines("job-4", JobStatus::Failed, std::slice::from_ref(&p));
        assert_eq!(lines.len(), 1);
        assert!(lines[0].starts_with("ruya-play: job-4 failed: staging.io : Writing into"));
        assert!(lines[0].contains("(os error 20)"));
        assert!(!lines[0].chars().any(char::is_control));

        let long = Problem::new("x", "p".repeat(1000), "m".repeat(1000));
        let many = vec![long; MAX_LOGGED_PROBLEMS + 3];
        let lines = problem_log_lines("job-5", JobStatus::InvalidPackage, &many);
        assert_eq!(lines.len(), MAX_LOGGED_PROBLEMS + 1);
        assert!(lines[0].len() < 3 * MAX_LOGGED_FIELD);
        assert!(lines[MAX_LOGGED_PROBLEMS].ends_with("3 more problems"));
    }

    #[test]
    fn an_ok_job_logs_nothing_and_a_bare_failure_still_logs_a_line() {
        let p = Problem::new("x", "", "y");
        assert!(problem_log_lines("job-1", JobStatus::Ok, std::slice::from_ref(&p)).is_empty());
        assert!(problem_log_lines("job-1", JobStatus::Cancelled, &[p]).is_empty());
        assert_eq!(
            problem_log_lines("job-2", JobStatus::Failed, &[]),
            vec!["ruya-play: job-2 failed: no problem given".to_string()]
        );
    }

    fn job(n: u64, state: JobState, status: Option<JobStatus>) -> JobRecord {
        let mut j = JobRecord::queued(&format!("job-{n}"), JobKind::Install, "/run/media/a/x.play");
        j.state = state;
        j.status = status;
        j
    }

    /// RUY-1153: the one writer of the name keeps only what the file's own load rule keeps, so
    /// every record it writes reads back (none is dropped at the next start).
    #[test]
    fn a_name_that_is_not_plain_text_is_empty_and_the_record_reads_back() {
        for (given, kept) in [
            ("Mini", "Mini"),
            ("Mi\u{202e}ni", ""),
            ("Mi\u{2066}ni", ""),
            ("Mi\nni", ""),
            (&"n".repeat(MAX_NAME_BYTES + 1)[..], ""),
        ] {
            let mut j = job(5, JobState::Running, None);
            j.set_name(given);
            assert_eq!(j.name(), kept, "{given:?}");
            assert_eq!(
                decode(&encode(5, std::slice::from_ref(&j))),
                (5, vec![j]),
                "{given:?}"
            );
        }
    }

    #[test]
    fn the_file_round_trips() {
        let mut done = job(3, JobState::Finished, Some(JobStatus::Revoked));
        done.app = "play.com.example.game".into();
        done.error = "revoked.key".into();
        done.phase = Phase::Staging;
        done.bytes_total = 1234;
        done.started = 10;
        done.finished = 20;
        let jobs = vec![done, job(4, JobState::Running, None)];
        let text = encode(4, &jobs);
        assert!(text.contains("\"source\":\"play\""), "{text}");
        assert_eq!(decode(&text), (4, jobs));
    }

    #[test]
    fn a_file_from_a_newer_image_reads_after_a_rollback() {
        // Unknown keys in the header and on a job line are ignored, never a dropped table.
        let jobs = vec![job(3, JobState::Queued, None)];
        let text = encode(3, &jobs);
        let mut lines = text.lines();
        let header = lines.next().unwrap().replacen('{', "{\"later\":true,", 1);
        let line = lines.next().unwrap().replacen('{', "{\"eta_s\":12,", 1);
        assert_eq!(decode(&format!("{header}\n{line}\n")), (3, jobs));
    }

    #[test]
    fn a_format_newer_than_this_image_is_left_for_it() {
        // RUY-900, rolled back then forward: the newer image still needs its table.
        let newer = encode(3, &[job(3, JobState::Queued, None)]).replacen(
            "{\"format\":1,",
            "{\"format\":2,",
            1,
        );
        assert!(newer.starts_with("{\"format\":2,"), "{newer}");
        assert_eq!(
            table::parse::<JobRecord>(newer.as_bytes(), JOBS_FORMAT),
            Err(Unreadable::Newer(2))
        );
        let dir = tempfile::tempdir().unwrap();
        let mut file = table_file(dir.path().join("jobs"));
        std::fs::write(file.path(), &newer).unwrap();
        assert!(file.load::<JobRecord>().jobs.is_empty());
        assert!(file.memory_only());
        file.save(4, &[job(4, JobState::Queued, None)]).unwrap();
        assert_eq!(std::fs::read_to_string(file.path()).unwrap(), newer);
    }

    #[test]
    fn a_damaged_line_loses_only_that_line() {
        let good = encode(2, &[job(1, JobState::Queued, None)]);
        let mut text = good.clone();
        text.push_str("{not json\n");
        // A finished job without a status, a queued one with one, an unknown word, a bad app.
        for bad in [
            job(5, JobState::Finished, None),
            job(6, JobState::Queued, Some(JobStatus::Ok)),
        ] {
            text.push_str(encode(0, &[bad]).lines().nth(1).unwrap());
            text.push('\n');
        }
        let mut odd = encode(0, &[job(7, JobState::Queued, None)]);
        odd = odd.replace("\"queued\"", "\"paused\"");
        text.push_str(odd.lines().nth(1).unwrap());
        text.push('\n');
        let mut app = job(8, JobState::Queued, None);
        app.app = "org.evil\tapp".into();
        text.push_str(encode(0, &[app]).lines().nth(1).unwrap());
        text.push('\n');
        let loaded = table::parse::<JobRecord>(text.as_bytes(), JOBS_FORMAT).unwrap();
        assert_eq!(loaded.counter, 2);
        assert_eq!(loaded.jobs, vec![job(1, JobState::Queued, None)]);
        assert_eq!(loaded.dropped, 5);
    }

    /// RUY-1330: a file that is not a Play table as a whole is moved to `jobs.corrupt` as it was
    /// and the service starts empty (it used to read as an empty table and be overwritten).
    #[test]
    fn a_file_that_is_not_a_table_is_moved_aside() {
        for whole in ["ruya-store-jobs 1\n", "{\"format\":0,\"counter\":3}\n"] {
            let dir = tempfile::tempdir().unwrap();
            let mut file = table_file(dir.path().join("jobs"));
            std::fs::write(file.path(), whole).unwrap();
            let loaded = file.load::<JobRecord>();
            assert!(loaded.quarantined && loaded.jobs.is_empty(), "{whole}");
            assert_eq!(
                std::fs::read_to_string(dir.path().join("jobs.corrupt")).unwrap(),
                whole
            );
        }
    }

    #[test]
    fn the_counter_is_at_least_the_highest_job() {
        let text = encode(1, &[job(9, JobState::Queued, None)]);
        assert_eq!(decode(&text).0, 9);
    }

    #[test]
    fn only_the_newest_finished_jobs_are_kept() {
        let mut jobs: Vec<JobRecord> = (0..30)
            .map(|n| job(n, JobState::Finished, Some(JobStatus::Ok)))
            .collect();
        jobs.push(job(30, JobState::Queued, None));
        trim(&mut jobs);
        assert_eq!(jobs.len(), FINISHED_KEPT + 1);
        assert_eq!(jobs[0].job, "job-10");
        assert!(jobs.last().unwrap().is_active());
    }

    #[test]
    fn settling_fails_active_jobs_once() {
        let mut jobs = vec![
            job(1, JobState::Running, None),
            job(2, JobState::Queued, None),
            job(3, JobState::Finished, Some(JobStatus::Ok)),
        ];
        assert_eq!(settle(&mut jobs, 50), 2);
        for j in &jobs[..2] {
            assert_eq!(j.status, Some(JobStatus::Failed));
            assert!(j.interrupted);
            assert_eq!(j.error, "job.interrupted");
            assert_eq!(j.finished, 50);
        }
        assert!(!jobs[2].interrupted);
        assert_eq!(settle(&mut jobs, 60), 0);
        assert_eq!(jobs[0].finished, 50);
    }
}
