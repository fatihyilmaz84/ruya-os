//! GameData1's jobs, imports, moves and checks (ADR-048 A12.1 point 5, A12.2 point 1; RUY-1384, RUY-2277, RUY-2289): the job table, who
//! may cancel a job, and the record served for one.
//!
//! **The table** ([`JobTable`]) holds the running job (one at a time: a second `Import` or `Move` is `busy`)
//! and the last [`KEEP_FINISHED`] finished ones, kept across a restart in the state folder's
//! [`JOBS_FILE`] (`ruya_jobs::table`: its frame, its damage policy, the atomic 0600 write). Each
//! job keeps its **owner**, the profile the shell said started it (`Import`'s or `Move`'s `owner`): persisted,
//! never in a record; `ListJobs` and `JobChanged` hand it beside the record, and the door computes
//! `mine` from it. A job that was running when the service stopped is finished at the next start,
//! `failed` with the reason [`REASON_INTERRUPTED`]. What the helper, the mover or the move refused is kept per
//! job ([`RomJob::refusals`]): counted by problem code, and the first
//! [`MAX_NAMED`](crate::refusals::MAX_NAMED) named, for as long as the job is, across a restart too.
//!
//! **What a job did** (ADR-048 A21 points 3 and 4) is told in two places: the record carries
//! counts and no name ([`RomCounts`]), and `JobProblems` ([`JobTable::problems`]) names the files,
//! to the shell alone. Both are empty while the job runs.
//!
//! **Who may cancel** is this module's rule ([`JobTable::may_cancel`], A12.1 point 5 applied to the
//! actor the caller names, A12.2 point 1): an admin any job, any other profile only the jobs it
//! started; an empty or malformed profile none (`not-allowed`); an unknown job `not-found`. The
//! door and the shell gate guests before they call (A12.3).
//!
//! **The record** ([`RomJob::to_record`]) is `ruya_jobs::record::JobRecord` of the job's kind ([`RomJob::kind`]),
//! served through [`JobRecord::gamedata_dict`]: the ROM Manager's keys without `mine`, never a
//! path, a volume or a profile id. An import's phases are what the player waits for (RUY-1877): `scan` (the
//! helper looks at the drive), `copy` (it copies and unpacks the games into the staging folder:
//! [`RomJob::copied`], the long part) and `add` (the mover puts them into the collection:
//! [`RomJob::adding`]). A move is in `copy` from its start to its end ([`RomJob::copied`]), and what it
//! moved ([`RomJob::moved_batch`]) is written to the table batch by batch, so a job the service stopped
//! under still counts it (a lower bound). A check of a drive's games (`check_job.rs`) is in `scan` from its
//! start to its end, with a rate ([`RomJob::read`]). An import's `bytes_total` is what the scan found of the chosen groups, from the job's
//! start on, or 0 until `add` for an import without one; it never shrinks, `bytes_done` never
//! passes it nor goes back, and `percent` is their share, 100 only for a job that ended `ok`. Its `reason` says why a job ended `failed`:
//! [`REASON_INTERRUPTED`], [`REASON_NO_SPACE`] (/var holds no more than the 2 GiB reserve, or the
//! helper's staging ran out), [`REASON_BAD_ARCHIVE`] (the connection ended after an `archive`
//! message without `done` or `failed`: that archive ended the helper), the helper's own failures
//! `stage-failed` and `drive-unreadable`, [`REASON_HELPER`] (the helper could not be reached, refused
//! the request, broke its wire or stopped answering) and [`REASON_COLLECTION`] (the collection's free
//! space could not be read, or the mover or the move could not read the index or write it or the
//! collection's plan). A move and a check also end for their drives (`relocate::Problem::DriveGone`).
//!
//! [`Jobs`] is the table as the bus calls and the job's thread share it: one lock for the table
//! (held for memory only), one for the file (a save holds it, not the table's), the running job's
//! [`Control`] (its cancel), and where each change is announced (`JobChanged`, paced by
//! [`announcer`] on the service's thread with `ruya_jobs::pace`).

use std::collections::BTreeMap;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};

use ruya_jobs::pace::Pacer;
use ruya_jobs::rate::{eta_s, Rate};
use ruya_jobs::record::{
    Dict, JobRecord, RomCounts, RomJobPart, State, REASON_INTERRUPTED, ROM_JOB_KINDS, ROM_MOVE,
    STATUS_CANCELLED, STATUS_FAILED, STATUS_OK,
};
use ruya_jobs::table::{job_number, Line, Loaded, TableFile};

use crate::collection::Shared;

use crate::refusals::{NamedProblem, Refusals};
use crate::status::Status;

/// The job table in the service's state folder (`/var/lib/ruyaos/gamedata/jobs`).
pub const JOBS_FILE: &str = "jobs";
/// The table's format (`ruya_jobs::table`).
pub const JOBS_FORMAT: u64 = 1;
/// The finished jobs kept (the oldest goes first).
pub const KEEP_FINISHED: usize = 16;
/// The record's `source`: not served (the ROM Manager's keys leave it out), kept for the journal.
pub const SOURCE: &str = "gamedata";
/// The helper looks at the drive: nothing is staged yet.
pub const PHASE_SCAN: &str = "scan";
/// The helper stages the games: the drive's bytes are copied and unpacked. A move's only phase.
pub const PHASE_COPY: &str = "copy";
/// The mover puts the staged sets into the collection; a cancel comes too late.
pub const PHASE_ADD: &str = "add";
/// The phases a job has (GameData1.xml's `phase`).
pub const PHASES: [&str; 3] = [PHASE_SCAN, PHASE_COPY, PHASE_ADD];
/// /var holds no more than the reserve, or the helper's staging ran out of room.
pub const REASON_NO_SPACE: &str = "no-space";
/// The connection ended after an `archive` message without `done` or `failed`.
pub const REASON_BAD_ARCHIVE: &str = "bad-archive";
/// The helper could not be reached, refused, broke its wire or stopped answering.
pub const REASON_HELPER: &str = "helper-failed";
/// The mover or the move could not read or write the index or the collection's plan.
pub const REASON_COLLECTION: &str = "collection-failed";
/// The longest title (a drive's label, a location's name) and reason kept.
pub const MAX_TITLE: usize = 64;
const MAX_WORD: usize = 32;

/// Where the games of a job go, for its start.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Goes<'a> {
    /// [`RomJob::title`].
    pub title: &'a str,
    /// [`RomJob::from`].
    pub from: &'a str,
    /// [`RomJob::location`].
    pub location: &'a str,
}

impl<'a> Goes<'a> {
    /// To `location`, and from none.
    pub fn to(title: &'a str, location: &'a str) -> Goes<'a> {
        Goes {
            title,
            from: "",
            location,
        }
    }
}

/// One import, move or check job.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RomJob {
    /// `job-<n>`.
    pub id: String,
    /// One of `ruya_jobs::record::ROM_JOB_KINDS`.
    pub kind: &'static str,
    /// The profile that started it (the `owner` of `Import`, `Move` or `AddLocation`): never served.
    pub owner: String,
    /// The drive it imports from, the location it moves to or the one it checks: its label ("" when it has none fit to
    /// show, and for the internal collection).
    pub title: String,
    /// The location its games go to, a check's are at (`ruya_ids::valid_location_id`): the internal collection for an import.
    pub location: String,
    /// The one location a move's games were at when it began; "" for several, and for an import and a check.
    pub from: String,
    /// `Running` or `Finished`.
    pub state: State,
    /// "" until finished, then `ok`, `failed` or `cancelled`.
    pub status: String,
    /// Why it ended `failed` (the module's reasons), "" otherwise.
    pub reason: String,
    /// One of [`PHASES`].
    pub phase: &'static str,
    pub bytes_done: u64,
    pub bytes_total: u64,
    /// The rate of the copy, or of what a check reads, and the seconds it leaves, 0 while unknown; not
    /// kept across a restart (no job runs on).
    pub rate_bps: u64,
    pub eta_s: u32,
    /// Unix seconds.
    pub started: i64,
    /// Unix seconds; 0 until finished.
    pub finished: i64,
    /// The entries it added.
    pub added: u32,
    /// The bytes of their files.
    pub bytes_added: u64,
    /// The files that are not games: the helper's count, and what the mover dropped.
    pub not_games: u32,
    /// The entries it moved to its location, and the bytes of their files.
    pub moved: u32,
    pub bytes_moved: u64,
    /// What the helper, the mover or the move refused.
    pub refusals: Refusals,
}

/// The job's line in the table (unknown keys ignored, RUY-900).
#[derive(Serialize, Deserialize)]
struct Raw {
    id: String,
    kind: String,
    owner: String,
    title: String,
    location: String,
    from: String,
    state: String,
    status: String,
    reason: String,
    phase: String,
    bytes_done: u64,
    bytes_total: u64,
    started: i64,
    finished: i64,
    added: u32,
    bytes_added: u64,
    not_games: u32,
    moved: u32,
    bytes_moved: u64,
    /// How many of each problem code.
    refused: BTreeMap<String, u32>,
    problems: Vec<RawProblem>,
}

/// A named problem in the job's line; its reason follows from the code.
#[derive(Serialize, Deserialize)]
struct RawProblem {
    code: String,
    file: String,
    member: String,
}

/// A word of a job line: plain text of at most `max` bytes.
fn word_ok(word: &str, max: usize) -> bool {
    word.len() <= max && ruya_ids::plain_text(word)
}

fn phase_of(word: &str) -> Option<&'static str> {
    PHASES.into_iter().find(|p| *p == word)
}

fn kind_of(word: &str) -> Option<&'static str> {
    ROM_JOB_KINDS.iter().copied().find(|k| *k == word)
}

impl RomJob {
    /// A new running job of `total` bytes (0: not known).
    pub fn new(
        id: String,
        kind: &'static str,
        owner: &str,
        goes: Goes<'_>,
        total: u64,
        now: i64,
    ) -> RomJob {
        RomJob {
            id,
            kind,
            owner: owner.to_owned(),
            title: goes.title.to_owned(),
            location: goes.location.to_owned(),
            from: goes.from.to_owned(),
            state: State::Running,
            status: String::new(),
            reason: String::new(),
            // A move looks at nothing before it copies.
            phase: match kind {
                ROM_MOVE => PHASE_COPY,
                _ => PHASE_SCAN,
            },
            bytes_done: 0,
            bytes_total: total,
            rate_bps: 0,
            eta_s: 0,
            started: now,
            finished: 0,
            added: 0,
            bytes_added: 0,
            not_games: 0,
            moved: 0,
            bytes_moved: 0,
            refusals: Refusals::default(),
        }
    }

    pub fn running(&self) -> bool {
        self.state == State::Running
    }

    /// What the record counts: nothing while the job runs.
    fn counts(&self) -> RomCounts {
        if self.running() {
            return RomCounts::default();
        }
        RomCounts {
            added: self.added,
            bytes_added: self.bytes_added,
            duplicates: self.refusals.duplicates(),
            not_games: self.not_games,
            problems: self.refusals.problems(),
            moved: self.moved,
            bytes_moved: self.bytes_moved,
        }
    }

    /// The problems it names: none while the job runs.
    pub fn problems(&self) -> &[NamedProblem] {
        if self.running() {
            &[]
        } else {
            self.refusals.named()
        }
    }

    /// The helper, or a move, has `bytes` behind it at `now_ms` and has written `copied`, `rate` being the job's
    /// from its first one on. What is behind it is held to the total (an archive's files beside a set
    /// are not in it) and is no measure of speed: a refused file is behind it at once, uncopied.
    pub fn copied(&mut self, bytes: u64, copied: u64, rate: &mut Rate, now_ms: u64) {
        self.phase = PHASE_COPY;
        self.read(bytes, copied, rate, now_ms);
    }

    /// [`Self::copied`] in the phase the job is in: a check reads and copies nothing.
    pub fn read(&mut self, bytes: u64, read: u64, rate: &mut Rate, now_ms: u64) {
        let most = match self.bytes_total {
            0 => u64::MAX,
            total => total,
        };
        self.bytes_done = self.bytes_done.max(bytes.min(most));
        rate.sample(now_ms, read);
        self.rate_bps = rate.bps(now_ms);
        self.eta_s = eta_s(
            self.bytes_total.saturating_sub(self.bytes_done),
            self.rate_bps,
        );
    }

    /// `ids` more entries with `bytes` in their files are in the collection now.
    pub fn added_batch(&mut self, ids: usize, bytes: u64) {
        let ids = u32::try_from(ids).unwrap_or(u32::MAX);
        self.added = self.added.saturating_add(ids);
        self.bytes_added = self.bytes_added.saturating_add(bytes);
    }

    /// `ids` more entries with `bytes` in their files are at the move's location now.
    pub fn moved_batch(&mut self, ids: usize, bytes: u64) {
        let ids = u32::try_from(ids).unwrap_or(u32::MAX);
        self.moved = self.moved.saturating_add(ids);
        self.bytes_moved = self.bytes_moved.saturating_add(bytes);
    }

    /// The helper is done, its sets have `found` bytes, and the mover starts: whatever became of the
    /// files, nothing is left to copy. A total that was not known is now what is behind it, never
    /// less than the job said before.
    pub fn adding(&mut self, found: u64) {
        self.phase = PHASE_ADD;
        self.bytes_total = self.bytes_total.max(found).max(self.bytes_done);
        self.bytes_done = self.bytes_total;
        (self.rate_bps, self.eta_s) = (0, 0);
    }

    /// The share of the bytes that are done, 0 while the total is not known; 100 is a job that
    /// ended `ok`, and no other.
    fn percent(&self) -> u32 {
        if self.state == State::Finished && self.status == STATUS_OK {
            return 100;
        }
        let share = (u128::from(self.bytes_done) * 100)
            .checked_div(u128::from(self.bytes_total))
            .unwrap_or(0);
        u32::try_from(share).map_or(99, |p| p.min(99))
    }

    /// End it: `status` and `reason`, at `now`.
    pub fn finish(&mut self, status: &str, reason: &str, now: i64) {
        self.state = State::Finished;
        self.status = status.to_owned();
        self.reason = reason.to_owned();
        self.finished = now;
        (self.rate_bps, self.eta_s) = (0, 0);
    }

    /// The served record (module docs): GameData1's keys only.
    pub fn to_record(&self) -> Dict {
        JobRecord {
            id: self.id.clone(),
            source: SOURCE,
            kind: self.kind,
            app: String::new(),
            title: self.title.clone(),
            state: self.state,
            status: self.status.clone(),
            reason: self.reason.clone(),
            phase: self.phase,
            percent: self.percent(),
            bytes_done: self.bytes_done,
            bytes_total: self.bytes_total,
            rate_bps: self.rate_bps,
            eta_s: self.eta_s,
            position: 0,
            resumable: false,
            started: self.started,
            finished: self.finished,
            detail: None,
            path: None,
            rom: Some(RomJobPart {
                location: self.location.clone(),
                from: self.from.clone(),
                counts: self.counts(),
            }),
        }
        .gamedata_dict()
    }

    fn raw(&self) -> Raw {
        Raw {
            id: self.id.clone(),
            kind: self.kind.to_owned(),
            owner: self.owner.clone(),
            title: self.title.clone(),
            location: self.location.clone(),
            from: self.from.clone(),
            state: self.state.as_str().to_owned(),
            status: self.status.clone(),
            reason: self.reason.clone(),
            phase: self.phase.to_owned(),
            bytes_done: self.bytes_done,
            bytes_total: self.bytes_total,
            started: self.started,
            finished: self.finished,
            added: self.added,
            bytes_added: self.bytes_added,
            not_games: self.not_games,
            moved: self.moved,
            bytes_moved: self.bytes_moved,
            refused: self
                .refusals
                .counts()
                .iter()
                .map(|(code, n)| ((*code).to_owned(), *n))
                .collect(),
            problems: self
                .refusals
                .named()
                .iter()
                .map(|p| RawProblem {
                    code: p.code.name().to_owned(),
                    file: p.file.clone(),
                    member: p.member.clone(),
                })
                .collect(),
        }
    }

    /// The job of a line, when every field keeps its rule.
    fn of(raw: Raw) -> Option<RomJob> {
        let state =
            State::parse(&raw.state).filter(|s| matches!(s, State::Running | State::Finished))?;
        let status_ok = match state {
            State::Running => raw.status.is_empty(),
            _ => [STATUS_OK, STATUS_FAILED, STATUS_CANCELLED].contains(&raw.status.as_str()),
        };
        let fields_ok = job_number(&raw.id).is_some()
            && ruya_ids::valid_profile_id(&raw.owner)
            && word_ok(&raw.title, MAX_TITLE)
            && ruya_ids::valid_location_id(&raw.location)
            && (raw.from.is_empty() || ruya_ids::valid_location_id(&raw.from))
            && word_ok(&raw.reason, MAX_WORD);
        if !status_ok || !fields_ok {
            return None;
        }
        let named = raw
            .problems
            .iter()
            .map(|p| NamedProblem::read(&p.code, &p.file, &p.member))
            .collect::<Option<Vec<_>>>()?;
        let refusals = Refusals::read(&raw.refused, named)?;
        Some(RomJob {
            id: raw.id,
            kind: kind_of(&raw.kind)?,
            owner: raw.owner,
            title: raw.title,
            location: raw.location,
            from: raw.from,
            state,
            status: raw.status,
            reason: raw.reason,
            phase: phase_of(&raw.phase)?,
            bytes_done: raw.bytes_done,
            bytes_total: raw.bytes_total,
            rate_bps: 0,
            eta_s: 0,
            started: raw.started,
            finished: raw.finished,
            added: raw.added,
            bytes_added: raw.bytes_added,
            not_games: raw.not_games,
            moved: raw.moved,
            bytes_moved: raw.bytes_moved,
            refusals,
        })
    }
}

impl Line for RomJob {
    fn decode(line: &str) -> Option<RomJob> {
        serde_json::from_str::<Raw>(line).ok().and_then(RomJob::of)
    }

    fn encode(&self) -> Option<String> {
        serde_json::to_string(&self.raw()).ok()
    }

    fn id(&self) -> &str {
        &self.id
    }
}

/// The table of the service's jobs (module docs).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct JobTable {
    counter: u64,
    jobs: Vec<RomJob>,
}

impl JobTable {
    /// The table as it was loaded; a job that was running is finished now as interrupted. Also
    /// answers how many were.
    pub fn of(loaded: Loaded<RomJob>, now: i64) -> (JobTable, usize) {
        let mut jobs = loaded.jobs;
        let mut interrupted = 0;
        for job in jobs.iter_mut().filter(|j| j.running()) {
            job.finish(STATUS_FAILED, REASON_INTERRUPTED, now);
            interrupted += 1;
        }
        let mut table = JobTable {
            counter: loaded.counter,
            jobs,
        };
        table.trim();
        (table, interrupted)
    }

    pub fn counter(&self) -> u64 {
        self.counter
    }

    pub fn jobs(&self) -> &[RomJob] {
        &self.jobs
    }

    pub fn running(&self) -> Option<&RomJob> {
        self.jobs.iter().find(|j| j.running())
    }

    pub fn get(&self, id: &str) -> Option<&RomJob> {
        self.jobs.iter().find(|j| j.id == id)
    }

    pub fn get_mut(&mut self, id: &str) -> Option<&mut RomJob> {
        self.jobs.iter_mut().find(|j| j.id == id)
    }

    /// A new running job of `total` bytes (0: not known) for `owner`: `Busy` while another runs.
    pub fn start(
        &mut self,
        kind: &'static str,
        owner: &str,
        goes: Goes<'_>,
        total: u64,
        now: i64,
    ) -> Result<&RomJob, Status> {
        if self.running().is_some() {
            return Err(Status::Busy);
        }
        self.counter += 1;
        self.jobs.push(RomJob::new(
            format!("job-{}", self.counter),
            kind,
            owner,
            goes,
            total,
            now,
        ));
        self.trim();
        Ok(self.jobs.last().expect("the job was just pushed"))
    }

    /// Who may cancel (module docs): `Ok(running)` when `profile` (an admin when `admin`) may
    /// cancel `id`; `NotAllowed` for an empty or malformed profile and for another profile's job
    /// without `admin`; `NotFound` when no job has that id.
    pub fn may_cancel(&self, id: &str, profile: &str, admin: bool) -> Result<bool, Status> {
        if !ruya_ids::valid_profile_id(profile) {
            return Err(Status::NotAllowed);
        }
        let job = self.get(id).ok_or(Status::NotFound)?;
        if !admin && job.owner != profile {
            return Err(Status::NotAllowed);
        }
        Ok(job.running())
    }

    /// The problems the job `id` names (`JobProblems`): `NotFound` when no job has that id.
    pub fn problems(&self, id: &str) -> Result<&[NamedProblem], Status> {
        self.get(id).map(RomJob::problems).ok_or(Status::NotFound)
    }

    /// Every job with its owner, oldest first.
    pub fn list(&self) -> Vec<(String, Dict)> {
        self.jobs
            .iter()
            .map(|j| (j.owner.clone(), j.to_record()))
            .collect()
    }

    /// Keep the running job and the last [`KEEP_FINISHED`] finished ones.
    fn trim(&mut self) {
        let finished = self.jobs.iter().filter(|j| !j.running()).count();
        let mut drop = finished.saturating_sub(KEEP_FINISHED);
        self.jobs.retain(|j| {
            if drop > 0 && !j.running() {
                drop -= 1;
                false
            } else {
                true
            }
        });
    }
}

/// One change of a job to announce (`JobChanged(owner, job)`): `last` is its final state.
#[derive(Debug, Clone, PartialEq)]
pub struct Change {
    pub id: String,
    pub owner: String,
    pub record: Dict,
    pub last: bool,
}

/// Where [`Jobs`] tells its changes (the service's announcer, which paces them).
pub type Announce = Box<dyn Fn(Change) + Send + Sync>;

/// The running job's cancel: a flag the job looks at between its steps, and what ends its wait for
/// the helper at once (the connection's shutdown, set while the job talks to the helper).
#[derive(Default)]
pub struct Control {
    cancelled: AtomicBool,
    interrupt: Mutex<Option<Box<dyn Fn() + Send>>>,
}

impl Control {
    pub fn cancelled(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst)
    }

    /// Cancel: the flag, then the interrupt when one is set.
    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::SeqCst);
        if let Ok(interrupt) = self.interrupt.lock() {
            if let Some(stop) = interrupt.as_ref() {
                stop();
            }
        }
    }

    /// `take`, a lock of the collection, asked for every `poll` until it is there; `None` when the job is
    /// cancelled before. It is asked for once when it is cancelled already: what is done can still be kept.
    pub(crate) fn turn<T>(
        &self,
        poll: Duration,
        take: impl Fn() -> Result<T, Status>,
    ) -> Option<T> {
        loop {
            match take() {
                Ok(lock) => return Some(lock),
                Err(_) if self.cancelled() => return None,
                Err(_) => std::thread::sleep(poll),
            }
        }
    }

    /// From now on a cancel calls `stop` (at once when it came already); `None` takes it back.
    pub fn on_cancel(&self, stop: Option<Box<dyn Fn() + Send>>) {
        if let Ok(mut interrupt) = self.interrupt.lock() {
            *interrupt = stop;
            if let (true, Some(stop)) = (self.cancelled(), interrupt.as_ref()) {
                stop();
            }
        }
    }
}

/// The table as the bus calls and the job's thread share it (module docs).
pub struct Jobs {
    table: Mutex<JobTable>,
    /// Taken while the table's lock is still held and kept for the write alone, so saves are in
    /// the order of the changes and no reader waits for a file.
    file: Mutex<TableFile>,
    running: Mutex<Option<Arc<Control>>>,
    announce: OnceLock<Announce>,
}

fn poisoned<T>(_: T) -> Status {
    eprintln!("ruya-gamedata: the job table's lock is poisoned");
    Status::Failed
}

impl Jobs {
    /// The table of `file`, loaded once (`ruya_jobs::table`'s damage policy); a job that was
    /// running is finished as interrupted and the table saved again.
    pub fn load(mut file: TableFile, now: i64) -> Jobs {
        let loaded = file.load::<RomJob>();
        if loaded.dropped > 0 {
            eprintln!(
                "ruya-gamedata: job table: {} lines left out",
                loaded.dropped
            );
        }
        let (table, interrupted) = JobTable::of(loaded, now);
        if interrupted > 0 {
            eprintln!("ruya-gamedata: {interrupted} jobs were interrupted by the stop");
            if let Err(e) = file.save(table.counter(), table.jobs()) {
                eprintln!("ruya-gamedata: job table not written: {e}");
            }
        }
        Jobs {
            table: Mutex::new(table),
            file: Mutex::new(file),
            running: Mutex::new(None),
            announce: OnceLock::new(),
        }
    }

    /// From now on every change of a job is told to `announce` (set once).
    pub fn on_change(&self, announce: Announce) {
        if self.announce.set(announce).is_err() {
            eprintln!("ruya-gamedata: the job announcer is set already");
        }
    }

    pub(crate) fn table(&self) -> Result<MutexGuard<'_, JobTable>, Status> {
        self.table.lock().map_err(poisoned)
    }

    /// Save the table as `table` holds it now, after releasing it (the file's lock is taken first,
    /// so saves keep the order of the changes), then announce `job`'s change.
    fn commit(&self, table: MutexGuard<'_, JobTable>, id: &str, save: bool) -> Result<(), Status> {
        let change = table.get(id).map(|j| Change {
            id: j.id.clone(),
            owner: j.owner.clone(),
            record: j.to_record(),
            last: !j.running(),
        });
        let saved = if save {
            let snapshot = (table.counter(), table.jobs().to_vec());
            let file = self.file.lock().map_err(poisoned)?;
            drop(table);
            file.save(snapshot.0, &snapshot.1).map_err(|e| {
                eprintln!("ruya-gamedata: job table not written: {e}");
                Status::Failed
            })
        } else {
            drop(table);
            Ok(())
        };
        if let (Some(change), Some(announce)) = (change, self.announce.get()) {
            announce(change);
        }
        saved
    }

    /// Start a job of `total` bytes (0: not known), with its title and where its games go, for `owner` (`Busy` while one runs): it is saved with its owner before it is
    /// answered (`Failed`, and no job, when the table cannot be written).
    pub fn start(
        &self,
        kind: &'static str,
        owner: &str,
        goes: Goes<'_>,
        total: u64,
        now: i64,
    ) -> Result<(String, Arc<Control>), Status> {
        let mut table = self.table()?;
        let id = table.start(kind, owner, goes, total, now)?.id.clone();
        let control = Arc::new(Control::default());
        *self.running.lock().map_err(poisoned)? = Some(Arc::clone(&control));
        let snapshot = (table.counter(), table.jobs().to_vec());
        let file = self.file.lock().map_err(poisoned)?;
        drop(table);
        if let Err(e) = file.save(snapshot.0, &snapshot.1) {
            drop(file);
            eprintln!("ruya-gamedata: job table not written, the job is not started: {e}");
            self.table()?.jobs.retain(|j| j.id != id);
            *self.running.lock().map_err(poisoned)? = None;
            return Err(Status::Failed);
        }
        drop(file);
        self.commit(self.table()?, &id, false)?;
        Ok((id, control))
    }

    /// Change the job `id` (`save`: write the table too, for a change a restart should keep).
    pub fn update(&self, id: &str, save: bool, change: impl FnOnce(&mut RomJob)) {
        let Ok(mut table) = self.table() else { return };
        match table.get_mut(id) {
            Some(job) if job.running() => change(job),
            _ => return,
        }
        // A save that failed is logged; the job goes on.
        let _ = self.commit(table, id, save);
    }

    /// End the job `id` with `status` and `reason` at `now`; it is saved and its final state
    /// announced.
    pub fn finish(&self, id: &str, status: &str, reason: &str, now: i64) {
        let Ok(mut table) = self.table() else { return };
        match table.get_mut(id) {
            Some(job) if job.running() => job.finish(status, reason, now),
            _ => return,
        }
        table.trim();
        if let Ok(mut running) = self.running.lock() {
            *running = None;
        }
        let _ = self.commit(table, id, true);
    }

    /// `CancelJob`: the owner rule ([`JobTable::may_cancel`]); a running job is told to stop (it
    /// ends `cancelled` unless the mover adds an import's sets already, then it ends as it would); a
    /// finished one is `Ok` and stays as it is.
    pub fn cancel(&self, id: &str, profile: &str, admin: bool) -> Status {
        let running = match self.table().and_then(|t| t.may_cancel(id, profile, admin)) {
            Ok(running) => running,
            Err(status) => return status,
        };
        if running {
            if let Ok(Some(control)) = self.running.lock().map(|r| r.clone()) {
                control.cancel();
            }
        }
        Status::Ok
    }

    /// `ListJobs`: every job with its owner.
    pub fn list(&self) -> Result<Vec<(String, Dict)>, Status> {
        Ok(self.table()?.list())
    }

    /// `JobProblems`: the problems the job `id` names.
    pub fn problems(&self, id: &str) -> Result<Vec<NamedProblem>, Status> {
        self.table()?.problems(id).map(<[_]>::to_vec)
    }

    /// Whether a job runs now.
    pub fn busy(&self) -> Result<bool, Status> {
        Ok(self.table()?.running().is_some())
    }
}

/// `work`, which ends the job `id` itself, on its own thread `name`; its handle (tests wait on it). A job
/// whose thread does not start is over, `failed` for `unstarted`, and the answer is `Failed`. One whose
/// thread panics is over too, `failed` and [`REASON_INTERRUPTED`] as after a crash of the service, or it
/// would run for ever and no other could start; what it left planned is the next look's.
pub fn on_own_thread(
    jobs: &Arc<Jobs>,
    shared: &Arc<Shared>,
    (name, id): (&str, &str),
    unstarted: &str,
    work: impl FnOnce() + Send + 'static,
) -> Result<JoinHandle<()>, Status> {
    let (jobs_run, shared, id_run) = (Arc::clone(jobs), Arc::clone(shared), id.to_owned());
    let run = move || {
        // Nothing of the job is used after it but the table and the collection, whose locks say themselves
        // what a panic under them means.
        if catch_unwind(AssertUnwindSafe(work)).is_err() {
            eprintln!("ruya-gamedata: the thread of {id_run} panicked: the job is over");
            shared.settle_inside_later();
            shared.look_again();
            jobs_run.finish(&id_run, STATUS_FAILED, REASON_INTERRUPTED, now_secs());
        }
    };
    let spawned = std::thread::Builder::new().name(name.to_owned()).spawn(run);
    spawned.map_err(|e| {
        eprintln!("ruya-gamedata: {name}: the job's thread does not start: {e}");
        jobs.finish(id, STATUS_FAILED, unstarted, now_secs());
        Status::Failed
    })
}

/// Unix seconds now.
pub fn now_secs() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

/// The announcer's loop (its own thread, as long as `changes` has a sender): each change of a job
/// is sent through `send` as the one pacer, `ruya_jobs::pace::Pacer`, allows: at most two a second
/// per job, the latest of what was held when its interval is over, the final state at once
/// (A12.2 point 5).
pub fn announcer(changes: Receiver<Change>, send: &dyn Fn(Change)) {
    let mut pacer: Pacer<String, Change> = Pacer::default();
    loop {
        let got = match pacer.next_due() {
            Some(at) => changes.recv_timeout(at.saturating_duration_since(Instant::now())),
            None => changes.recv().map_err(|_| RecvTimeoutError::Disconnected),
        };
        match got {
            Ok(change) => {
                let (id, last) = (change.id.clone(), change.last);
                if let Some(change) = pacer.offer(id, change, last, Instant::now()) {
                    send(change);
                }
            }
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => return,
        }
        for change in pacer.due(Instant::now()) {
            send(change);
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::index::INTERNAL_LOCATION;
    use crate::mover::Problem as MoverProblem;
    use ruya_jobs::record::ROM_IMPORT;
    use ruya_romimport_wire::Problem as HelperProblem;
    use std::sync::atomic::AtomicUsize;
    use zbus::Variant;

    pub(crate) const NOW: i64 = 1_764_460_800;

    /// A job whose thread panics is over, as one the service stopped under, its panic asks for a look, and the
    /// next job can start. One that ended itself before stays as it ended.
    #[test]
    fn a_job_whose_thread_panics_is_over() {
        for ended_before in [false, true] {
            let state = tempfile::tempdir().unwrap();
            let (jobs, seen) = recorded(state.path());
            let jobs = Arc::new(jobs);
            let shared = Arc::new(Shared::new(crate::collection::Collection::new(
                crate::testsupport::systems(),
                Ok(crate::index::Index::default()),
            )));
            let looks = Arc::new(AtomicUsize::new(0));
            let counted = Arc::clone(&looks);
            shared.on_look(Box::new(move || {
                counted.fetch_add(1, Ordering::SeqCst);
            }));
            let (id, _) = jobs
                .start(ROM_MOVE, "p1", Goes::to("", INTERNAL_LOCATION), 9, NOW)
                .unwrap();
            let (table, of) = (Arc::clone(&jobs), id.clone());
            let work = move || {
                table.update(&of, false, |job| job.moved_batch(2, 5));
                if ended_before {
                    table.finish(&of, STATUS_OK, "", NOW);
                }
                panic!("a test's panic");
            };
            let thread = on_own_thread(&jobs, &shared, ("move", &id), "helper-failed", work);
            thread.unwrap().join().unwrap();
            let job = jobs.table().unwrap().get(&id).unwrap().clone();
            let want = match ended_before {
                true => (STATUS_OK, ""),
                false => (STATUS_FAILED, REASON_INTERRUPTED),
            };
            assert_eq!((job.status.as_str(), job.reason.as_str()), want);
            assert_eq!((job.moved, job.bytes_moved), (2, 5));
            assert_eq!(seen.lock().unwrap().iter().filter(|c| c.last).count(), 1);
            assert_eq!(looks.load(Ordering::SeqCst), 1);
            assert!(shared.take_left_inside(), "the console's sets wait too");
            assert!(jobs
                .start(ROM_IMPORT, "p1", Goes::to("", INTERNAL_LOCATION), 0, NOW)
                .is_ok());
        }
    }

    fn table_in(dir: &std::path::Path) -> TableFile {
        TableFile::new(dir.join(JOBS_FILE), JOBS_FORMAT)
    }

    /// The job table in `dir` and every change it announces, as it is announced.
    pub(crate) fn recorded(dir: &std::path::Path) -> (Jobs, Arc<Mutex<Vec<Change>>>) {
        let jobs = Jobs::load(table_in(dir), NOW);
        let seen: Arc<Mutex<Vec<Change>>> = Arc::default();
        let to = Arc::clone(&seen);
        jobs.on_change(Box::new(move |c| to.lock().unwrap().push(c)));
        (jobs, seen)
    }

    fn text(d: &Dict, key: &str) -> String {
        <&str>::try_from(&*d[key]).unwrap().to_owned()
    }

    /// A finished job that added 3, found 5 not games and refused two problems and a duplicate.
    fn told(id: &str) -> RomJob {
        let mut job = RomJob::new(
            id.to_owned(),
            ROM_IMPORT,
            "p1",
            Goes::to("STICK", INTERNAL_LOCATION),
            0,
            NOW,
        );
        job.added = 3;
        job.not_games = 5;
        job.refusals.add(MoverProblem::Duplicate, "Dup.nes", "");
        job.refusals
            .add(HelperProblem::BadArchive, "zips/Broken.zip", "");
        job.refusals
            .add(MoverProblem::HashMismatch, "zips/Two.zip", "in/Two.nes");
        job.finish(STATUS_OK, "", NOW);
        job
    }

    /// ADR-048 A21 points 3 and 4: the counts are 0 and no problem is named while the job runs;
    /// once it is finished, however it ended, both are whole, and no value of the record holds a
    /// name of the drive.
    #[test]
    fn what_an_import_did_is_told_once_it_is_finished() {
        let counts = |d: &Dict| {
            ["added", "duplicates", "not_games", "problems"]
                .map(|k| u32::try_from(&*d[k]).expect("a count"))
        };
        for status in [STATUS_OK, STATUS_FAILED, STATUS_CANCELLED] {
            let mut job = told("job-1");
            job.state = State::Running;
            assert_eq!(counts(&job.to_record()), [0; 4]);
            assert!(job.problems().is_empty());
            job.finish(status, "", NOW);
            let record = job.to_record();
            assert_eq!(counts(&record), [3, 1, 5, 2], "{status}");
            let files: Vec<&str> = job.problems().iter().map(|p| p.file.as_str()).collect();
            assert_eq!(files, ["zips/Broken.zip", "zips/Two.zip", "Dup.nes"]);
            let served = format!("{record:?}");
            for name in ["Broken", "Two", "Dup", "zips"] {
                assert!(!served.contains(name), "{name} is in the record");
            }
        }
        let mut t = JobTable::default();
        t.start(ROM_IMPORT, "p1", Goes::to("", INTERNAL_LOCATION), 0, NOW)
            .unwrap();
        assert_eq!(t.problems("job-1"), Ok(&[][..]));
        assert_eq!(t.problems("job-2"), Err(Status::NotFound));
    }

    /// A21 point 4: the counts and the named problems are kept across a restart, reasons included;
    /// a line whose problems are off their rules is left out alone.
    #[test]
    fn a_restart_keeps_the_counts_and_the_named_problems() {
        let dir = tempfile::tempdir().unwrap();
        let line = told("job-1").encode().expect("a line");
        assert_eq!(RomJob::decode(&line), Some(told("job-1")));
        let damaged = [
            (
                "an unknown code",
                "\"code\":\"bad-archive\"",
                "\"code\":\"bad\"",
            ),
            ("a counted unknown code", "{\"bad-archive\":1", "{\"bad\":1"),
            ("a name that is not plain", "Broken", "Bro\u{202e}ken"),
            ("a name that is too long", "Broken", &"b".repeat(256)),
            ("no list", "\"problems\"", "\"other\""),
            ("no count", "\"not_games\"", "\"other\""),
            ("no count of a move", "\"moved\"", "\"other\""),
            ("no location", "\"internal\"", "\"/run/media\""),
            (
                "from no location",
                "\"from\":\"\"",
                "\"from\":\"/run/media\"",
            ),
            ("no kind of ours", "\"rom-import\"", "\"install\""),
            (
                "a problem that is not counted",
                "\"hash-mismatch\":1",
                "\"copy-failed\":1",
            ),
        ];
        {
            let jobs = Jobs::load(table_in(dir.path()), NOW);
            let (id, _) = jobs
                .start(
                    ROM_IMPORT,
                    "p1",
                    Goes::to("STICK", INTERNAL_LOCATION),
                    0,
                    NOW,
                )
                .unwrap();
            jobs.update(&id, true, |j| *j = told("job-1"));
        }
        let mut text = std::fs::read_to_string(dir.path().join(JOBS_FILE)).unwrap();
        for (n, (why, old, new)) in damaged.iter().enumerate() {
            let bad = line
                .replace("job-1", &format!("job-{}", n + 2))
                .replace(old, new);
            assert_eq!(bad.matches(new).count(), 1, "{why}: {bad}");
            assert_eq!(RomJob::decode(&bad), None, "{why}");
            text.push_str(&bad);
            text.push('\n');
        }
        std::fs::write(dir.path().join(JOBS_FILE), text).unwrap();
        let jobs = Jobs::load(table_in(dir.path()), NOW + 9);
        assert_eq!(jobs.table().unwrap().jobs(), [told("job-1")]);
        assert_eq!(
            jobs.problems("job-1").unwrap(),
            told("job-1").refusals.named()
        );
    }

    /// Criterion 2: the record is GameData1's keys (the ROM Manager's without `mine`), no owner,
    /// no profile, no path.
    #[test]
    fn the_record_has_the_gamedata_keys_and_no_owner() {
        let mut job = RomJob::new(
            "job-3".into(),
            ROM_IMPORT,
            "p1",
            Goes::to("STICK", INTERNAL_LOCATION),
            0,
            NOW,
        );
        job.refusals.add(HelperProblem::LinkOrDevice, "l", "");
        let d = job.to_record();
        let keys: Vec<&str> = d.keys().map(String::as_str).collect();
        let mut want: Vec<&str> = ruya_jobs::record::gamedata_job_keys()
            .map(|(k, _)| k)
            .collect();
        want.sort_unstable();
        assert_eq!(keys, want);
        assert_eq!(text(&d, "kind"), "rom-import");
        assert_eq!(text(&d, "state"), "running");
        assert_eq!(text(&d, "phase"), "scan");
        assert_eq!(text(&d, "title"), "STICK");
        for v in d.values() {
            if let Ok(s) = <&str>::try_from(&**v) {
                assert_ne!(s, "p1", "the owner is in the record");
            }
        }
        job.finish(STATUS_OK, "", NOW + 5);
        let d = job.to_record();
        assert_eq!(&*d["percent"], &Variant::from(100u32));
        assert_eq!(&*d["finished"], &Variant::from(NOW + 5));
    }

    /// One job at a time: a second start is `busy` until the first finished; ids count up.
    #[test]
    fn a_second_import_is_busy() {
        let mut t = JobTable::default();
        assert_eq!(
            t.start(ROM_IMPORT, "p1", Goes::to("A", INTERNAL_LOCATION), 0, NOW)
                .unwrap()
                .id,
            "job-1"
        );
        assert_eq!(
            t.start(ROM_IMPORT, "p2", Goes::to("B", INTERNAL_LOCATION), 0, NOW)
                .unwrap_err(),
            Status::Busy
        );
        t.get_mut("job-1").unwrap().finish(STATUS_OK, "", NOW);
        assert_eq!(
            t.start(ROM_IMPORT, "p2", Goes::to("B", INTERNAL_LOCATION), 0, NOW)
                .unwrap()
                .id,
            "job-2"
        );
    }

    /// A12.1 point 5 on the actor given (A12.2 point 1): an admin any job, a profile its own,
    /// another profile's `not-allowed`, an empty or malformed profile `not-allowed`, an unknown
    /// job `not-found`; a finished job is not running.
    #[test]
    fn who_may_cancel_is_the_owner_or_an_admin() {
        let mut t = JobTable::default();
        t.start(ROM_IMPORT, "p1", Goes::to("A", INTERNAL_LOCATION), 0, NOW)
            .unwrap();
        assert_eq!(t.may_cancel("job-1", "p1", false), Ok(true));
        assert_eq!(t.may_cancel("job-1", "p2", true), Ok(true));
        assert_eq!(t.may_cancel("job-1", "p2", false), Err(Status::NotAllowed));
        assert_eq!(t.may_cancel("job-1", "", true), Err(Status::NotAllowed));
        assert_eq!(t.may_cancel("job-1", "p 1", true), Err(Status::NotAllowed));
        assert_eq!(t.may_cancel("job-9", "p1", true), Err(Status::NotFound));
        assert_eq!(t.may_cancel("nonsense", "p1", true), Err(Status::NotFound));
        t.get_mut("job-1")
            .unwrap()
            .finish(STATUS_CANCELLED, "", NOW);
        assert_eq!(t.may_cancel("job-1", "p1", false), Ok(false));
    }

    /// The owner is kept across a restart (never served); a job that was running is finished as
    /// interrupted at the next start and the table written again; a line off its rules is left
    /// out alone.
    #[test]
    fn the_owner_survives_a_restart_and_a_running_job_is_interrupted() {
        let dir = tempfile::tempdir().unwrap();
        {
            let jobs = Jobs::load(table_in(dir.path()), NOW);
            let (id, _) = jobs
                .start(
                    ROM_IMPORT,
                    "p7",
                    Goes::to("STICK", INTERNAL_LOCATION),
                    0,
                    NOW,
                )
                .unwrap();
            assert_eq!(id, "job-1");
            jobs.update(&id, true, |j| {
                j.refusals.add(MoverProblem::Duplicate, "Dup.nes", "");
            });
        }
        let text = std::fs::read_to_string(dir.path().join(JOBS_FILE)).unwrap();
        assert!(text.contains("\"owner\":\"p7\""), "{text}");
        let mut file = std::fs::OpenOptions::new()
            .append(true)
            .open(dir.path().join(JOBS_FILE))
            .unwrap();
        use std::io::Write as _;
        writeln!(
            file,
            "{}",
            text.lines()
                .nth(1)
                .unwrap()
                .replace("job-1", "job-2")
                .replace("p7", "../x")
        )
        .unwrap();
        drop(file);
        let jobs = Jobs::load(table_in(dir.path()), NOW + 9);
        let list = jobs.list().unwrap();
        assert_eq!(list.len(), 1, "the line with a bad owner is left out");
        let (owner, record) = &list[0];
        assert_eq!(owner, "p7");
        assert_eq!(&*record["state"], &Variant::from("finished"));
        assert_eq!(&*record["status"], &Variant::from("failed"));
        assert_eq!(&*record["reason"], &Variant::from("interrupted"));
        assert_eq!(&*record["finished"], &Variant::from(NOW + 9));
        let again = Jobs::load(table_in(dir.path()), NOW + 20);
        let list = again.list().unwrap();
        assert_eq!(
            &*list[0].1["finished"],
            &Variant::from(NOW + 9),
            "written at the start"
        );
        assert_eq!(
            again
                .start(ROM_IMPORT, "p1", Goes::to("", INTERNAL_LOCATION), 0, NOW)
                .unwrap()
                .0,
            "job-2",
            "job-1 is never reused"
        );
    }

    fn change(id: &str, n: u64, last: bool) -> Change {
        let mut job = RomJob::new(
            id.to_owned(),
            ROM_IMPORT,
            "p1",
            Goes::to("", INTERNAL_LOCATION),
            0,
            NOW,
        );
        job.bytes_done = n;
        if last {
            job.finish(STATUS_OK, "", NOW);
        }
        Change {
            id: id.to_owned(),
            owner: "p1".to_owned(),
            record: job.to_record(),
            last,
        }
    }

    /// The announcer sends a job's first change at once, holds the next ones and sends the latest
    /// when the interval is over, and sends the final state at once (A12.2 point 5).
    #[test]
    fn the_announcer_paces_a_jobs_changes() {
        let (tx, rx) = std::sync::mpsc::channel();
        let (out_tx, out) = std::sync::mpsc::channel::<Change>();
        let thread = std::thread::spawn(move || announcer(rx, &|c| out_tx.send(c).unwrap()));
        let wait = std::time::Duration::from_secs(5);
        tx.send(change("job-1", 1, false)).unwrap();
        assert_eq!(
            &*out.recv_timeout(wait).unwrap().record["bytes_done"],
            &Variant::from(1u64)
        );
        tx.send(change("job-1", 2, false)).unwrap();
        tx.send(change("job-1", 3, false)).unwrap();
        // The held one goes out when the interval is over: the latest, 3, never 2.
        assert_eq!(
            &*out.recv_timeout(wait).unwrap().record["bytes_done"],
            &Variant::from(3u64)
        );
        tx.send(change("job-1", 4, false)).unwrap();
        tx.send(change("job-1", 5, true)).unwrap();
        // 3 just went out, so 4 waits the whole interval; the final state does not wait for it.
        let fin = out
            .recv_timeout(ruya_jobs::pace::JOB_INTERVAL * 3 / 5)
            .expect("the final state goes out at once, before the interval is over");
        assert!(fin.last, "the final state goes out at once");
        assert_eq!(&*fin.record["bytes_done"], &Variant::from(5u64));
        drop(tx);
        thread.join().unwrap();
        assert!(
            out.try_recv().is_err(),
            "4 was held and superseded by the final state"
        );
    }

    /// The running job and the last 16 finished ones are kept.
    #[test]
    fn the_last_finished_jobs_are_kept() {
        let mut t = JobTable::default();
        for n in 0..20 {
            let id = t
                .start(
                    ROM_IMPORT,
                    "p1",
                    Goes::to("", INTERNAL_LOCATION),
                    0,
                    NOW + n,
                )
                .unwrap()
                .id
                .clone();
            t.get_mut(&id).unwrap().finish(STATUS_OK, "", NOW + n);
        }
        t.start(ROM_IMPORT, "p1", Goes::to("", INTERNAL_LOCATION), 0, NOW)
            .unwrap();
        assert_eq!(t.jobs().len(), KEEP_FINISHED + 1);
        assert_eq!(t.jobs()[0].id, "job-5");
        assert!(t.running().is_some());
    }

    /// Every change is announced with its owner; the final one is `last`; a cancel of the
    /// running job reaches its control (and its interrupt, also one set after the cancel); a
    /// finished job answers ok and nothing changes.
    #[test]
    fn changes_are_announced_and_a_cancel_reaches_the_job() {
        let dir = tempfile::tempdir().unwrap();
        let (jobs, seen) = recorded(dir.path());
        let (id, control) = jobs
            .start(ROM_IMPORT, "p1", Goes::to("S", INTERNAL_LOCATION), 0, NOW)
            .unwrap();
        jobs.update(&id, false, |j| j.bytes_done = 7);
        assert_eq!(jobs.cancel(&id, "p2", false), Status::NotAllowed);
        assert!(!control.cancelled());
        let stops = Arc::new(AtomicUsize::new(0));
        let n = Arc::clone(&stops);
        control.on_cancel(Some(Box::new(move || {
            n.fetch_add(1, Ordering::SeqCst);
        })));
        assert_eq!(jobs.cancel(&id, "p1", false), Status::Ok);
        assert!(control.cancelled());
        assert_eq!(stops.load(Ordering::SeqCst), 1);
        let late = Arc::new(AtomicUsize::new(0));
        let n = Arc::clone(&late);
        control.on_cancel(Some(Box::new(move || {
            n.fetch_add(1, Ordering::SeqCst);
        })));
        assert_eq!(
            late.load(Ordering::SeqCst),
            1,
            "an interrupt set after the cancel runs at once"
        );
        jobs.finish(&id, STATUS_CANCELLED, "", NOW + 1);
        assert_eq!(jobs.cancel(&id, "p1", false), Status::Ok);
        let seen = seen.lock().unwrap();
        assert_eq!(seen.len(), 3);
        assert!(seen.iter().all(|c| c.owner == "p1" && c.id == id));
        assert_eq!(&*seen[1].record["bytes_done"], &Variant::from(7u64));
        assert_eq!(
            seen.iter().map(|c| c.last).collect::<Vec<_>>(),
            [false, false, true]
        );
        assert_eq!(&*seen[2].record["status"], &Variant::from("cancelled"));
        assert!(!jobs.busy().unwrap());
    }
}
