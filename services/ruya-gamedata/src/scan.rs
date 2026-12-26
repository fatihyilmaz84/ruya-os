//! The import preview (ADR-048 A16; RUY-1745): `Scan`, `ScanResult`, `CancelScan` and
//! `ScanFinished`. A scan is not a job: it is never in the job table, `ListJobs`, `JobChanged` or
//! Downloads, it lives in memory only and its ids are `scan-<n>`.
//!
//! **The held scan** ([`Scans`]) is the one state machine of A16 point 7: one scan is held at a
//! time, and a new `Scan` replaces it. It is dropped by `CancelScan`, by an `Import` that names it
//! ([`Scans::take`]), when Devices1 no longer lists its volume removable and mounted in the media
//! folder ([`Scans::volumes`], the rule `Import` resolves a volume by, `volume::find`; Devices1
//! without an owner lists nothing), or lists another drive as it (another file system UUID), [`KEEP`] after it ended (looked at on every call, so a scan
//! nobody asks about again costs nothing), and when the service stops (memory only). A dropped
//! scan is `not-found` to `ScanResult`, `CancelScan` and `Import`'s `scan`. A running scan that is
//! dropped or replaced is cancelled: its helper connection is shut down ([`Control`], CancelJob's).
//!
//! **One scan's run** ([`run`], on its own thread, over an injected [`ScanIo`]): the duplicates'
//! [`Prediction`] is built from the index under one read lock, a connection to `ruya-romimport`
//! is made and the request `scan` sent with the drive's folder alone (without the console's folder on it when
//! the drive is a location, `locations::is_left_out`, as the import; no staging folder exists for
//! a scan, so nothing can be staged; the helper copies and hashes nothing either, A16 point 2).
//! The helper's messages are tallied as they arrive ([`Tally`]; no entry is kept): each
//! `scan-entry` that is not a predicted duplicate counts as a game of its group, with its members'
//! bytes and its discs, and every entry's bytes are its group's `room` (a duplicate is staged too);
//! at most [`MAX_INCOMPLETE`] `scan-incomplete` and the first [`MAX_NAMED`]
//! `problem`s are kept (each name cut to its last
//! [`MAX_PROBLEM_NAME`](crate::refusals::MAX_PROBLEM_NAME) bytes, A16 point 12); `scan-done` brings
//! the counts the service cannot make (files, folders, not games, incomplete sets, problems). It
//! ends `ok`, `cancelled` (CancelScan, a new Scan, an unplug), or `failed` with a reason:
//! `drive-unreadable` (the helper's), `bad-archive` (the connection ended after an `archive`
//! message), `helper-failed` (not reached, refused, `no-systems` included, a broken wire, any other
//! failure). Then the held scan is told its summary (when it is still the held one) and
//! `ScanFinished(scan)` is sent: once for every scan that stopped running, whatever the reason.
//!
//! **Duplicates are predicted, not decided** (A16 point 4): a scanned entry is "already in the
//! collection" when one entry of the index of its group has every one of its (name, size) members,
//! by the mover's one duplicate rule (`twins::Twins`, its key the member's name and size instead of
//! its sha1): the same set, a disc or a file of a known set (A28 point 3), a group `""` against every system (an entry that needs a system could be filed under any, as the mover
//! decides it). Nothing is hashed; duplicates within the drive are not predicted.
//!
//! Cost of one scan: one read lock over the index (one pass, 40 entries: 40 inserts), one
//! connection and one `sendmsg`, then one `recvmsg` per helper message and one hash lookup per
//! member; no spawn, no bus call, no file read or written (the drive is the helper's to read). A
//! `ScanResult` reads memory only (at most N+1 system rows, 16 incomplete sets and 16 problems).

use std::collections::{BTreeMap, HashMap};
use std::io;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use ruya_jobs::record::{STATUS_CANCELLED, STATUS_FAILED, STATUS_OK};
use ruya_romimport_wire::wire::{
    self, Message, ScanDone, ScanEntry, ScanIncomplete, ScanMember, Wanted,
};
use ruya_romimport_wire::{Failure, Problem};
use ruya_systems::Systems;

use crate::collection::Shared;
use crate::import::{converse, Ending};
use crate::index::Index;
use crate::jobs::{Control, REASON_BAD_ARCHIVE, REASON_HELPER};
use crate::locations::is_left_out;
use crate::refusals::{NamedProblem, MAX_NAMED};
use crate::status::Status;
use crate::twins::Twins;
use crate::volume::{self, Volume};
use ruya_seqpacket::client::{Client, Exchange};

/// How long a scan that ended stays held (A16 point 7).
pub const KEEP: Duration = Duration::from_secs(15 * 60);
/// The incomplete sets a result names (A16 point 9); all are counted.
pub const MAX_INCOMPLETE: usize = wire::MAX_INCOMPLETE;
/// The scan record's `state` while the helper reads the drive, and after.
pub const STATE_RUNNING: &str = "running";
pub const STATE_FINISHED: &str = "finished";

/// The counts of the Scan record (GameData1.xml); all 0 while it runs and when it did not end ok.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Counts {
    pub files: u32,
    pub folders: u32,
    pub games: u32,
    pub bytes: u64,
    pub duplicates: u32,
    pub not_games: u32,
    pub incomplete: u32,
    pub problems: u32,
}

/// One ScanSystem row: a group with a game the import would add.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SystemRow {
    /// A systems.toml id, `""` for the entries that need a system.
    pub system: String,
    pub games: u32,
    pub multi_disc: u32,
    pub bytes: u64,
    /// Of its games, those whose bytes decide and the scan did not read (ADR-048 A25 point 2: the
    /// helper's mark, only ever in the `""` row): the import decides them.
    pub unchecked: u32,
    /// Its entries the collection has already ([`Counts::duplicates`] are every row's).
    pub duplicates: u32,
    /// What its import puts on /var before the mover removes anything: the helper stages every entry
    /// of the chosen groups first, the duplicates too (the mover decides them, A30), and the mover
    /// starts when it is done. Each file in whole blocks.
    pub room: u64,
}

/// The block a file on /var is made of (xfs' default, the images').
const BLOCK: u64 = 4096;

/// How a scan ended, and what it found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Summary {
    /// `ok`, `failed` or `cancelled`.
    pub status: &'static str,
    /// Why it ended `failed`; `""` otherwise.
    pub reason: &'static str,
    pub counts: Counts,
    /// systems.toml's order, `""` last; only groups with a game.
    pub systems: Vec<SystemRow>,
    /// What an import stages of each group with an entry: the bytes of its entries, the duplicates
    /// too (never served; [`Scans::take`] sums the chosen ones as the job's `bytes_total`).
    pub to_stage: BTreeMap<String, u64>,
    /// At most [`MAX_INCOMPLETE`], in the walk's order.
    pub incomplete: Vec<ScanIncomplete>,
    /// The first [`MAX_NAMED`], in the walk's order (`counts.problems` counts them all).
    pub problems: Vec<NamedProblem>,
}

impl Summary {
    /// A scan that found nothing to show: `failed` with `reason`, or `cancelled`.
    pub fn ended(status: &'static str, reason: &'static str) -> Summary {
        Summary {
            status,
            reason,
            counts: Counts::default(),
            systems: Vec::new(),
            to_stage: BTreeMap::new(),
            incomplete: Vec::new(),
            problems: Vec::new(),
        }
    }
}

/// What `ScanResult` serves of a held scan.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum View {
    Running,
    Finished(Summary),
}

enum Progress {
    Running,
    Finished { summary: Summary, ended: Instant },
}

struct Held {
    id: String,
    /// The volume it reads: a drive that took its place is another one (`Volume::same_drive`).
    volume: Volume,
    control: Arc<Control>,
    progress: Progress,
}

impl Held {
    /// Drop it: a running scan's helper connection is shut down.
    fn drop_now(self, why: &str) {
        if matches!(self.progress, Progress::Running) {
            self.control.cancel();
        }
        eprintln!("ruya-gamedata: scan {}: dropped ({why})", self.id);
    }
}

/// The held scan (module docs): one at a time, memory only.
#[derive(Default)]
pub struct Scans {
    held: Mutex<Option<Held>>,
    /// The last `scan-<n>` given (never reused while the service runs).
    counter: AtomicU64,
}

fn poisoned<T>(_: T) -> Status {
    eprintln!("ruya-gamedata: the held scan's lock is poisoned");
    Status::Failed
}

/// The rule of [`Scans::claim`].
fn claimed<'a>(held: &'a Option<Held>, id: &str, volume: &str) -> Result<&'a Summary, Status> {
    let h = held
        .as_ref()
        .filter(|h| h.id == id)
        .ok_or(Status::NotFound)?;
    match &h.progress {
        Progress::Finished { summary, .. } if summary.status == STATUS_OK => {
            if h.volume.id != volume {
                return Err(Status::InvalidArgument);
            }
            Ok(summary)
        }
        _ => Err(Status::NotFound),
    }
}

impl Scans {
    /// The held scan, after the expiry rule ran at `now`.
    fn held(&self, now: Instant) -> Result<MutexGuard<'_, Option<Held>>, Status> {
        let mut held = self.held.lock().map_err(poisoned)?;
        let expired = matches!(
            held.as_ref().map(|h| &h.progress),
            Some(Progress::Finished { ended, .. }) if now.saturating_duration_since(*ended) >= KEEP
        );
        if expired {
            if let Some(h) = held.take() {
                h.drop_now("15 minutes after it ended");
            }
        }
        Ok(held)
    }

    /// A new scan of `volume`, held from now on: it replaces the held one (a running one is
    /// cancelled). Its id and its cancel.
    pub fn start(&self, volume: &Volume, now: Instant) -> Result<(String, Arc<Control>), Status> {
        let mut held = self.held(now)?;
        let id = format!("scan-{}", self.counter.fetch_add(1, Ordering::SeqCst) + 1);
        let control = Arc::new(Control::default());
        if let Some(old) = held.replace(Held {
            id: id.clone(),
            volume: volume.clone(),
            control: Arc::clone(&control),
            progress: Progress::Running,
        }) {
            old.drop_now("a new scan replaced it");
        }
        Ok((id, control))
    }

    /// The scan `id` stopped running at `now` with `summary`; nothing when it is no longer held.
    pub fn finish(&self, id: &str, summary: Summary, now: Instant) {
        let Ok(mut held) = self.held(now) else { return };
        if let Some(h) = held.as_mut().filter(|h| h.id == id) {
            if matches!(h.progress, Progress::Running) {
                h.progress = Progress::Finished {
                    summary,
                    ended: now,
                };
            }
        }
    }

    /// Forget the scan `id` without a word (its thread did not start: there is no scan).
    pub fn forget(&self, id: &str) {
        if let Ok(mut held) = self.held.lock() {
            if held.as_ref().is_some_and(|h| h.id == id) {
                *held = None;
            }
        }
    }

    /// `ScanResult`: the held scan `id`, else `NotFound`.
    pub fn result(&self, id: &str, now: Instant) -> Result<View, Status> {
        let held = self.held(now)?;
        match held.as_ref().filter(|h| h.id == id) {
            Some(Held {
                progress: Progress::Running,
                ..
            }) => Ok(View::Running),
            Some(Held {
                progress: Progress::Finished { summary, .. },
                ..
            }) => Ok(View::Finished(summary.clone())),
            None => Err(Status::NotFound),
        }
    }

    /// `CancelScan`: the held scan `id` is cancelled (when it runs) and dropped; else `NotFound`.
    pub fn cancel(&self, id: &str, now: Instant) -> Status {
        let mut held = match self.held(now) {
            Ok(held) => held,
            Err(status) => return status,
        };
        match held.take_if(|h| h.id == id) {
            Some(h) => {
                h.drop_now("CancelScan");
                Status::Ok
            }
            None => Status::NotFound,
        }
    }

    /// `Import`'s `scan`, checked before Devices1 is asked (nothing changes): the held scan `id`
    /// ended `ok` and is of `volume`, else `NotFound` (not held, still running, not `ok`) or
    /// `InvalidArgument` (another volume).
    pub fn claim(&self, id: &str, volume: &str, now: Instant) -> Result<(), Status> {
        let held = self.held(now)?;
        claimed(&held, id, volume).map(|_| ())
    }

    /// [`Scans::claim`], and the scan is dropped (the import consumes it, A16 point 6): the bytes
    /// an import of the groups of `wanted` stages, by what it found. `NotFound` for a scan of another
    /// drive that had the id of `volume` (its follow of Devices1 is about to drop it).
    pub fn take(
        &self,
        id: &str,
        volume: &Volume,
        wanted: &Wanted,
        now: Instant,
    ) -> Result<u64, Status> {
        let mut held = self.held(now)?;
        let found = claimed(&held, id, &volume.id)?;
        if !held.as_ref().is_some_and(|h| h.volume.same_drive(volume)) {
            return Err(Status::NotFound);
        }
        let bytes = found
            .to_stage
            .iter()
            .filter(|(group, _)| wanted.takes(group))
            .fold(0u64, |sum, (_, bytes)| sum.saturating_add(*bytes));
        if let Some(h) = held.take() {
            h.drop_now("an Import took it");
        }
        Ok(bytes)
    }

    /// What Devices1 lists now (`devices::follow`; nothing when it has no owner): the held scan is
    /// dropped when its volume is no longer one `Import` would take (removable, mounted, one plain
    /// name in `media`), or is another drive now.
    pub fn volumes(&self, volumes: &[Volume], media: &Path, now: Instant) {
        let Ok(mut held) = self.held(now) else { return };
        let gone = held.as_ref().is_some_and(|h| {
            !volume::find(volumes, &h.volume.id, media)
                .is_some_and(|(v, _)| v.same_drive(&h.volume))
        });
        if gone {
            if let Some(h) = held.take() {
                h.drop_now("Devices1 no longer lists its drive removable and mounted");
            }
        }
    }
}

/// The duplicates a scan predicts (module docs): the index's entries by their members' names and
/// sizes.
pub struct Prediction(Twins<(String, u64), ()>);

fn keys<'a>(members: impl Iterator<Item = (&'a str, u64)>) -> Vec<(String, u64)> {
    members.map(|(n, s)| (n.to_owned(), s)).collect()
}

impl Prediction {
    pub fn of(index: &Index) -> Prediction {
        let mut twins = Twins::new();
        for e in index.all() {
            twins.remember(
                &e.system,
                (),
                &keys(e.members.iter().map(|m| (m.name.as_str(), m.size))),
            );
        }
        Prediction(twins)
    }

    /// No entry is known (the index could not be read: nothing is predicted).
    pub fn none() -> Prediction {
        Prediction(Twins::new())
    }

    /// A scanned entry of `group` with these members is already in the collection.
    pub fn duplicate(&self, group: &str, members: &[ScanMember]) -> bool {
        let keys = keys(members.iter().map(|m| (m.name.as_str(), m.size)));
        self.0.of(group, &keys).next().is_some()
    }
}

/// The helper's messages of one scan, counted as they arrive (no entry is kept).
pub struct Tally {
    counts: Counts,
    /// One row per system in systems.toml's order, then `""`.
    rows: Vec<SystemRow>,
    /// A group's place in `rows`.
    at: HashMap<String, usize>,
    /// [`Summary::to_stage`].
    to_stage: BTreeMap<String, u64>,
    incomplete: Vec<ScanIncomplete>,
    problems: Vec<NamedProblem>,
    /// Entries of a group systems.toml does not name (the helper reads the same file, so never):
    /// counted as problems.
    strays: u32,
    done: Option<ScanDone>,
}

fn add(n: &mut u32) {
    *n = n.saturating_add(1);
}

impl Tally {
    pub fn new(systems: &Systems) -> Tally {
        let rows: Vec<SystemRow> = systems
            .list()
            .iter()
            .map(|s| s.id.as_str())
            .chain([""])
            .map(|id| SystemRow {
                system: id.to_owned(),
                ..SystemRow::default()
            })
            .collect();
        let at = rows
            .iter()
            .enumerate()
            .map(|(n, r)| (r.system.clone(), n))
            .collect();
        Tally {
            counts: Counts::default(),
            rows,
            at,
            to_stage: BTreeMap::new(),
            incomplete: Vec::new(),
            problems: Vec::new(),
            strays: 0,
            done: None,
        }
    }

    /// One scanned entry: a duplicate, or a game of its group.
    pub fn entry(&mut self, e: &ScanEntry, prediction: &Prediction) {
        let Some(&at) = self.at.get(&e.group) else {
            add(&mut self.strays);
            return;
        };
        let row = &mut self.rows[at];
        row.room = e.members.iter().fold(row.room, |sum, m| {
            sum.saturating_add(m.size.div_ceil(BLOCK).saturating_mul(BLOCK))
        });
        let bytes = e
            .members
            .iter()
            .fold(0u64, |sum, m| sum.saturating_add(m.size));
        let staged = self.to_stage.entry(e.group.clone()).or_default();
        *staged = staged.saturating_add(bytes);
        if prediction.duplicate(&e.group, &e.members) {
            add(&mut self.counts.duplicates);
            add(&mut row.duplicates);
            return;
        }
        add(&mut row.games);
        if e.discs > 1 {
            add(&mut row.multi_disc);
        }
        if e.unchecked {
            add(&mut row.unchecked);
        }
        row.bytes = row.bytes.saturating_add(bytes);
        add(&mut self.counts.games);
        self.counts.bytes = self.counts.bytes.saturating_add(bytes);
    }

    /// One incomplete set: kept while fewer than [`MAX_INCOMPLETE`] are.
    pub fn incomplete(&mut self, i: ScanIncomplete) {
        if self.incomplete.len() < MAX_INCOMPLETE {
            self.incomplete.push(i);
        }
    }

    /// One problem the helper sent: kept while fewer than [`MAX_NAMED`] are (scan-done counts
    /// them all).
    pub fn problem(&mut self, problem: Problem, file: &str, member: &str) {
        if self.problems.len() < MAX_NAMED {
            self.problems.push(NamedProblem::new(problem, file, member));
        }
    }

    /// The scan's summary once the helper said `scan-done`.
    pub fn summary(self) -> Summary {
        let done = self.done.unwrap_or_default();
        let counts = Counts {
            files: done.files,
            folders: done.folders,
            not_games: done.not_games,
            incomplete: done.incomplete,
            problems: done.problems.saturating_add(self.strays),
            ..self.counts
        };
        Summary {
            status: STATUS_OK,
            reason: "",
            counts,
            systems: self.rows.into_iter().filter(|r| r.games > 0).collect(),
            to_stage: self.to_stage,
            incomplete: self.incomplete,
            problems: self.problems,
        }
    }
}

/// Read the helper's messages of a scan until it ends; the tally and how it ended.
pub fn hear(conn: &mut dyn Exchange, tally: &mut Tally, prediction: &Prediction) -> Ending {
    converse(conn, |msg| match msg {
        Message::ScanEntry(e) => {
            tally.entry(&e, prediction);
            None
        }
        Message::ScanIncomplete(i) => {
            tally.incomplete(i);
            None
        }
        Message::ScanDone(d) => {
            tally.done = Some(d);
            Some(Ending::Done)
        }
        // The first are kept; the helper's scan-done counts them all.
        Message::Problem {
            problem,
            path,
            inner,
        } => {
            tally.problem(problem, &path, &inner);
            None
        }
        _ => Some(Ending::Broken(
            "another request's message in a scan".to_owned(),
        )),
    })
}

/// How the helper's side of a scan ended, as the Scan record's status and reason (module docs).
pub fn ending_of(ending: &Ending) -> Option<(&'static str, &'static str)> {
    match ending {
        Ending::Done => None,
        Ending::Failed(Failure::DriveUnreadable) => {
            Some((STATUS_FAILED, Failure::DriveUnreadable.as_str()))
        }
        Ending::BadArchive(_) => Some((STATUS_FAILED, REASON_BAD_ARCHIVE)),
        Ending::Failed(_) | Ending::Refused(_) | Ending::Broken(_) => {
            Some((STATUS_FAILED, REASON_HELPER))
        }
    }
}

/// What one scan does outside its own logic: the helper's connection (Linux), a fake in tests.
pub trait ScanIo {
    type Conn: Exchange;
    /// Connect to the helper and send `request` with the drive's folder; `control` gets
    /// what ends the wait for the helper.
    fn open(&mut self, control: &Control, request: &wire::Request) -> io::Result<Self::Conn>;
}

/// Run the scan `id` (module docs) of the drive whose file system UUID is `fs_uuid`: its
/// summary to the held scan, then `finished(id)` once.
pub fn run<I: ScanIo>(
    io: &mut I,
    scans: &Scans,
    shared: &Shared,
    (id, control): (&str, &Control),
    fs_uuid: &str,
    finished: &dyn Fn(&str),
    clock: &dyn Fn() -> Instant,
) {
    let summary = steps(io, shared, (id, control), fs_uuid);
    control.on_cancel(None);
    eprintln!(
        "ruya-gamedata: scan {id}: {} {}: {} games, {} duplicates, {} not games, {} incomplete, {} problems",
        summary.status,
        summary.reason,
        summary.counts.games,
        summary.counts.duplicates,
        summary.counts.not_games,
        summary.counts.incomplete,
        summary.counts.problems
    );
    scans.finish(id, summary, clock());
    finished(id);
}

fn steps<I: ScanIo>(
    io: &mut I,
    shared: &Shared,
    (id, control): (&str, &Control),
    fs_uuid: &str,
) -> Summary {
    let (mut tally, prediction) = match shared.read() {
        Ok(c) => {
            let prediction = c
                .index()
                .map_or_else(|_| Prediction::none(), Prediction::of);
            (Tally::new(c.systems_file()), prediction)
        }
        Err(_) => return Summary::ended(STATUS_FAILED, REASON_HELPER),
    };
    if control.cancelled() {
        return Summary::ended(STATUS_CANCELLED, "");
    }
    let request = wire::Request::Scan {
        leave_out: is_left_out(shared, fs_uuid),
    };
    let mut conn = match io.open(control, &request) {
        Ok(conn) => conn,
        Err(e) => {
            eprintln!("ruya-gamedata: scan {id}: the import helper is not reached: {e}");
            return Summary::ended(STATUS_FAILED, REASON_HELPER);
        }
    };
    let ending = hear(&mut conn, &mut tally, &prediction);
    drop(conn);
    control.on_cancel(None);
    // A cancel shuts the connection down: its end then names no archive.
    if control.cancelled() {
        return Summary::ended(STATUS_CANCELLED, "");
    }
    match ending_of(&ending) {
        None => tally.summary(),
        Some((status, reason)) => {
            match &ending {
                Ending::Refused(r) => {
                    eprintln!("ruya-gamedata: scan {id}: the import helper refused: {r}")
                }
                Ending::Broken(why) => {
                    eprintln!("ruya-gamedata: scan {id}: the import helper: {why}")
                }
                _ => {}
            }
            Summary::ended(status, reason)
        }
    }
}

/// The Linux scan: the drive's opened folder and the helper's socket.
pub struct HelperScan {
    pub drive: ruya_fs::Dir,
    /// The helper's socket (`/run/ruya-romimport.sock`).
    pub socket: std::path::PathBuf,
}

impl ScanIo for HelperScan {
    type Conn = Client;

    #[cfg(target_os = "linux")]
    fn open(&mut self, control: &Control, request: &wire::Request) -> io::Result<Self::Conn> {
        use std::os::fd::AsFd as _;
        crate::import::ask_helper(&self.socket, control, request, &[self.drive.as_fd()])
    }

    #[cfg(not(target_os = "linux"))]
    fn open(&mut self, _control: &Control, _request: &wire::Request) -> io::Result<Self::Conn> {
        Err(crate::import::no_helper(&self.socket))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::collection::Collection;
    use ruya_romimport_wire::wire::EntryKind;
    use ruya_romimport_wire::Refusal;
    use std::sync::atomic::AtomicUsize;

    const MEDIA: &str = "/run/media/ruya-shell";

    fn systems() -> Systems {
        Systems::parse(
            "disc_images = [\"bin\", \"iso\", \"img\", \"chd\"]\n\
             [[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\nextensions = [\"nes\"]\n\
             [[system]]\nid = \"snes\"\nname = \"S\"\nlibretro = \"L\"\nextensions = [\"sfc\"]\n\
             [[system]]\nid = \"gb\"\nname = \"G\"\nlibretro = \"L\"\nextensions = [\"gb\"]\n\
             [[system]]\nid = \"psx\"\nname = \"P\"\nlibretro = \"L\"\n",
        )
        .unwrap()
    }

    /// The collection: an nes file `Dup.nes` (40 bytes), a psx cue set `Disc.cue` (120) and
    /// `Disc (Track 1).bin` (4096), and an iso that needs a system, `Mystery.iso` (7).
    fn index() -> Index {
        let sha = |c: char| c.to_string().repeat(40);
        let text = format!(
            r#"{{"version": 1, "entries": [
            {{"id": "{}", "system": "nes", "title": "Dup", "discs": 1, "added": 1,
              "members": [{{"name": "Dup.nes", "size": 40, "sha1": "{}"}}]}},
            {{"id": "{}", "system": "psx", "title": "Disc", "primary": 1, "discs": 1, "added": 1,
              "members": [{{"name": "Disc.cue", "size": 120, "sha1": "{}"}},
                          {{"name": "Disc (Track 1).bin", "size": 4096, "sha1": "{}"}}]}},
            {{"id": "{}", "system": "", "title": "Mystery", "discs": 1, "added": 1,
              "members": [{{"name": "Mystery.iso", "size": 7, "sha1": "{}"}}]}},
            {{"id": "{}", "system": "psx", "title": "Set", "primary": 2, "discs": 2, "added": 1,
              "members": [{{"name": "Set.m3u", "size": 30, "sha1": "{}"}},
                          {{"name": "Set (Disc 1).cue", "size": 80, "sha1": "{}"}},
                          {{"name": "Set (Disc 1).bin", "size": 800, "sha1": "{}"}},
                          {{"name": "Set (Disc 2).cue", "size": 80, "sha1": "{}"}},
                          {{"name": "Set (Disc 2).bin", "size": 900, "sha1": "{}"}}]}}]}}"#,
            "1".repeat(32),
            sha('a'),
            "2".repeat(32),
            sha('b'),
            sha('c'),
            "3".repeat(32),
            sha('d'),
            "4".repeat(32),
            sha('e'),
            sha('f'),
            sha('0'),
            sha('1'),
            sha('2'),
        );
        let (index, left_out) = Index::parse(&text, &systems()).unwrap();
        assert!(left_out.is_empty(), "{left_out:?}");
        index
    }

    fn shared() -> Shared {
        Shared::new(Collection::new(systems(), Ok(index())))
    }

    fn member(name: &str, size: u64) -> ScanMember {
        ScanMember {
            name: name.to_owned(),
            size,
        }
    }

    fn entry(group: &str, kind: EntryKind, discs: u16, members: &[(&str, u64)]) -> ScanEntry {
        ScanEntry {
            group: group.to_owned(),
            kind,
            unchecked: false,
            discs,
            members: members.iter().map(|(n, s)| member(n, *s)).collect(),
        }
    }

    fn file(group: &str, name: &str, size: u64) -> ScanEntry {
        entry(group, EntryKind::File, 1, &[(name, size)])
    }

    fn volume(id: &str, removable: bool, mounted: bool) -> Volume {
        Volume {
            id: id.to_owned(),
            fs_uuid: "6257-3969".to_owned(),
            size: 0,
            label: String::new(),
            filesystem: "exfat".into(),
            removable,
            mounted,
            read_only: false,
            mount_point: format!("{MEDIA}/{id}"),
        }
    }

    /// Another drive under the same name, mount point and id, as after a quick swap (RUY-2233): the
    /// held scan is not of it, whether Devices1's change arrives first or an Import does.
    #[test]
    fn a_held_scan_does_not_outlive_a_swap_to_another_drive() {
        let t0 = Instant::now();
        let first = volume("v1", true, true);
        let other = Volume {
            fs_uuid: "D3F0-0001".to_owned(),
            ..first.clone()
        };
        let scans = Scans::default();
        let (id, _) = scans.start(&first, t0).unwrap();
        scans.finish(&id, ok_summary(), t0);
        scans.volumes(std::slice::from_ref(&first), Path::new(MEDIA), t0);
        assert_eq!(
            scans.take(&id, &other, &Wanted::Every, t0),
            Err(Status::NotFound)
        );
        assert!(scans.result(&id, t0).is_ok(), "a refused take keeps it");
        scans.volumes(&[other], Path::new(MEDIA), t0);
        assert_eq!(scans.result(&id, t0), Err(Status::NotFound));
    }

    fn ok_summary() -> Summary {
        Summary::ended(STATUS_OK, "")
    }

    /// The held scan's drop rules (A16 point 7), one row each: the scan is held after `start`,
    /// ended ok; the rule runs; ScanResult and Import's claim then answer `not-found` (or the scan
    /// is still there, for the rows that must keep it).
    #[test]
    fn the_held_scan_is_dropped_by_each_rule_and_kept_otherwise() {
        type Rule = fn(&Scans, &str, Instant) -> Instant;
        let rules: [(&str, Rule, bool); 9] = [
            (
                "CancelScan",
                |s, id, t| {
                    assert_eq!(s.cancel(id, t), Status::Ok);
                    t
                },
                false,
            ),
            (
                "an Import naming it",
                |s, id, t| {
                    assert_eq!(
                        s.take(id, &volume("v1", true, true), &Wanted::Every, t),
                        Ok(0)
                    );
                    t
                },
                false,
            ),
            (
                "an Import's check (nothing taken)",
                |s, id, t| {
                    assert_eq!(s.claim(id, "v1", t), Ok(()));
                    t
                },
                true,
            ),
            (
                "Devices1 lists it no longer",
                |s, _, t| {
                    s.volumes(&[volume("v2", true, true)], Path::new(MEDIA), t);
                    t
                },
                false,
            ),
            (
                "Devices1 lists it unmounted",
                |s, _, t| {
                    s.volumes(&[volume("v1", true, false)], Path::new(MEDIA), t);
                    t
                },
                false,
            ),
            (
                "Devices1 lists it not removable",
                |s, _, t| {
                    s.volumes(&[volume("v1", false, true)], Path::new(MEDIA), t);
                    t
                },
                false,
            ),
            (
                "Devices1 has no owner (no volume)",
                |s, _, t| {
                    s.volumes(&[], Path::new(MEDIA), t);
                    t
                },
                false,
            ),
            (
                "Devices1 still lists it",
                |s, _, t| {
                    s.volumes(
                        &[volume("v2", true, true), volume("v1", true, true)],
                        Path::new(MEDIA),
                        t,
                    );
                    t
                },
                true,
            ),
            (
                "a moment before 15 minutes",
                |_, _, t| t + KEEP - Duration::from_secs(1),
                true,
            ),
        ];
        for (what, rule, kept) in rules {
            let scans = Scans::default();
            let t0 = Instant::now();
            let (id, _) = scans.start(&volume("v1", true, true), t0).unwrap();
            scans.finish(&id, ok_summary(), t0);
            let at = rule(&scans, &id, t0);
            let found = scans.result(&id, at);
            if kept {
                assert_eq!(found, Ok(View::Finished(ok_summary())), "{what}");
            } else {
                assert_eq!(found, Err(Status::NotFound), "{what}");
                assert_eq!(scans.claim(&id, "v1", at), Err(Status::NotFound), "{what}");
                assert_eq!(scans.cancel(&id, at), Status::NotFound, "{what}");
            }
        }
        // 15 minutes after it ended, and a new scan that replaces the held one.
        let scans = Scans::default();
        let t0 = Instant::now();
        let (id, _) = scans.start(&volume("v1", true, true), t0).unwrap();
        scans.finish(&id, ok_summary(), t0);
        assert_eq!(scans.result(&id, t0 + KEEP), Err(Status::NotFound));
        let (first, _) = scans.start(&volume("v1", true, true), t0).unwrap();
        scans.finish(&first, ok_summary(), t0);
        let (second, _) = scans.start(&volume("v1", true, true), t0).unwrap();
        assert_ne!(first, second);
        assert_eq!(scans.result(&first, t0), Err(Status::NotFound), "replaced");
        assert_eq!(scans.result(&second, t0), Ok(View::Running));
    }

    /// A running scan that is dropped or replaced is cancelled (its connection is shut down); a
    /// summary that arrives for a scan no longer held is not kept; Import takes only a finished
    /// `ok` scan of its own volume.
    #[test]
    fn a_dropped_running_scan_is_cancelled_and_import_takes_only_an_ok_scan_of_its_volume() {
        let t0 = Instant::now();
        let scans = Scans::default();
        let (a, control_a) = scans.start(&volume("v1", true, true), t0).unwrap();
        assert_eq!(scans.claim(&a, "v1", t0), Err(Status::NotFound), "it runs");
        let (b, control_b) = scans.start(&volume("v1", true, true), t0).unwrap();
        assert!(control_a.cancelled(), "a new Scan cancels the running one");
        scans.finish(&a, ok_summary(), t0);
        assert_eq!(scans.result(&a, t0), Err(Status::NotFound));
        assert_eq!(
            scans.result(&b, t0),
            Ok(View::Running),
            "the late summary is not b's"
        );
        scans.volumes(&[], Path::new(MEDIA), t0);
        assert!(control_b.cancelled(), "an unplug cancels the running scan");
        let (c, control_c) = scans.start(&volume("v1", true, true), t0).unwrap();
        assert_eq!(scans.cancel(&c, t0), Status::Ok);
        assert!(
            control_c.cancelled(),
            "CancelScan shuts the helper's connection"
        );
        for (status, want) in [
            (STATUS_FAILED, Err(Status::NotFound)),
            (STATUS_CANCELLED, Err(Status::NotFound)),
            (STATUS_OK, Ok(())),
        ] {
            let (id, _) = scans.start(&volume("v1", true, true), t0).unwrap();
            scans.finish(&id, Summary::ended(status, ""), t0);
            assert!(scans.claim(&id, "v2", t0).is_err(), "{status}");
            if status == STATUS_OK {
                assert_eq!(
                    scans.take(&id, &volume("v2", true, true), &Wanted::Every, t0),
                    Err(Status::InvalidArgument),
                    "another volume"
                );
                assert!(scans.result(&id, t0).is_ok(), "a refused take keeps it");
            }
            assert_eq!(scans.claim(&id, "v1", t0), want, "{status}");
        }
        assert_eq!(scans.claim("scan-99", "v1", t0), Err(Status::NotFound));
    }

    use crate::import::tests::FakeConn;

    struct FakeIo {
        messages: Vec<io::Result<Vec<u8>>>,
        open_fails: bool,
        /// Cancel the scan while it waits for the helper (as CancelScan from the bus).
        cancel: bool,
        opened: usize,
        /// What the helper was asked.
        asked: Option<wire::Request>,
    }

    impl FakeIo {
        fn new(messages: Vec<Message>) -> FakeIo {
            FakeIo {
                messages: messages.iter().map(|m| Ok(wire::encode(m))).collect(),
                open_fails: false,
                cancel: false,
                opened: 0,
                asked: None,
            }
        }
    }

    impl ScanIo for FakeIo {
        type Conn = FakeConn;
        fn open(&mut self, control: &Control, request: &wire::Request) -> io::Result<FakeConn> {
            self.asked = Some(request.clone());
            self.opened += 1;
            if self.open_fails {
                return Err(io::ErrorKind::ConnectionRefused.into());
            }
            if self.cancel {
                control.cancel();
            }
            Ok(FakeConn(std::mem::take(&mut self.messages).into()))
        }
    }

    /// Run one scan of `io` to its end: its held view and how often ScanFinished went out.
    fn run_scan(io: &mut FakeIo) -> (View, usize) {
        run_scan_on(io, &shared(), "6257-3969")
    }

    /// The same with the collection `shared`, of the drive `fs_uuid`.
    fn run_scan_on(io: &mut FakeIo, shared: &Shared, fs_uuid: &str) -> (View, usize) {
        let scans = Scans::default();
        let t0 = Instant::now();
        let (id, control) = scans.start(&volume("v1", true, true), t0).unwrap();
        let finished = AtomicUsize::new(0);
        run(
            io,
            &scans,
            shared,
            (&id, &control),
            fs_uuid,
            &|scan| {
                assert_eq!(scan, id);
                finished.fetch_add(1, Ordering::SeqCst);
            },
            &|| t0,
        );
        (scans.result(&id, t0).unwrap(), finished.into_inner())
    }

    fn done(d: ScanDone) -> Message {
        Message::ScanDone(d)
    }

    /// ADR-048 A42.11: a scan leaves out what the import of the same drive leaves out.
    #[test]
    fn a_locations_drive_is_scanned_without_its_folder() {
        use crate::testsupport::{with_a_place, PLACE_UUID};
        for (shared, fs_uuid, leave_out) in [
            (with_a_place(), PLACE_UUID, true),
            (with_a_place(), "D3F0-0001", false),
            (shared(), PLACE_UUID, false),
        ] {
            let mut io = FakeIo::new(vec![done(ScanDone::default())]);
            run_scan_on(&mut io, &shared, fs_uuid);
            let want = wire::Request::Scan { leave_out };
            assert_eq!(io.asked, Some(want), "{fs_uuid}");
        }
    }

    /// Criterion 2: a drive of an nes file, an snes file from a zip, two gb files, a cue set, an
    /// m3u of two discs, an iso, an incomplete set and the collection's own nes file and cue set:
    /// each set one game, `multi_disc` the m3u, the bytes all members', the duplicates by names
    /// and sizes (not counted as games), the rows in systems.toml's order with `""` last and only
    /// groups with a game; the helper's counts as it sent them; ScanFinished once.
    #[test]
    fn a_scan_counts_each_set_once_its_discs_and_its_predicted_duplicates() {
        let cue = entry(
            "",
            EntryKind::Cue,
            1,
            &[
                ("Game.cue", 100),
                ("Game (Track 1).bin", 2000),
                ("Game (Track 2).bin", 300),
            ],
        );
        let m3u = entry(
            "",
            EntryKind::M3u,
            2,
            &[
                ("Two.m3u", 30),
                ("Two (Disc 1).chd", 700),
                ("Two (Disc 2).chd", 800),
            ],
        );
        let known_set = entry(
            "",
            EntryKind::Cue,
            1,
            &[("Disc (Track 1).bin", 4096), ("Disc.cue", 120)],
        );
        let mut io = FakeIo::new(vec![
            Message::Archive {
                path: "zips/Mario.zip".into(),
            },
            Message::ScanEntry(file("nes", "Zelda.nes", 300)),
            Message::ScanEntry(file("snes", "Mario.sfc", 500)),
            Message::ScanEntry(file("gb", "A.gb", 32)),
            Message::ScanEntry(file("gb", "B.gb", 64)),
            Message::ScanEntry(cue),
            Message::ScanEntry(m3u),
            Message::ScanEntry(file("", "Big.iso", 900)),
            Message::ScanEntry(file("nes", "Dup.nes", 40)),
            Message::ScanEntry(known_set),
            Message::ScanIncomplete(ScanIncomplete {
                title: "Missing".into(),
                missing: vec![
                    "Missing (Track 1).bin".into(),
                    "Missing (Track 2).bin".into(),
                ],
            }),
            Message::Problem {
                problem: ruya_romimport_wire::Problem::LinkOrDevice,
                path: "link.nes".into(),
                inner: String::new(),
            },
            done(ScanDone {
                files: 21,
                folders: 6,
                not_games: 3,
                incomplete: 1,
                problems: 1,
            }),
        ]);
        let (view, finished) = run_scan(&mut io);
        assert_eq!(finished, 1);
        let View::Finished(s) = view else {
            panic!("the scan ended")
        };
        assert_eq!((s.status, s.reason), (STATUS_OK, ""));
        let cue_bytes = 100 + 2000 + 300;
        let m3u_bytes = 30 + 700 + 800;
        assert_eq!(
            s.counts,
            Counts {
                files: 21,
                folders: 6,
                games: 7,
                bytes: 300 + 500 + 32 + 64 + cue_bytes + m3u_bytes + 900,
                duplicates: 2,
                not_games: 3,
                incomplete: 1,
                problems: 1,
            }
        );
        let row = |system: &str, games, multi_disc, bytes| SystemRow {
            system: system.into(),
            games,
            multi_disc,
            bytes,
            unchecked: 0,
            duplicates: 0,
            room: 0,
        };
        // `room` and `duplicates` have their own test.
        let rows: Vec<_> = s
            .systems
            .iter()
            .map(|r| SystemRow {
                duplicates: 0,
                room: 0,
                ..r.clone()
            })
            .collect();
        assert_eq!(
            rows,
            [
                row("nes", 1, 0, 300),
                row("snes", 1, 0, 500),
                row("gb", 2, 0, 96),
                row("", 3, 1, cue_bytes + m3u_bytes + 900),
            ]
        );
        assert_eq!(
            s.incomplete,
            [ScanIncomplete {
                title: "Missing".into(),
                missing: vec![
                    "Missing (Track 1).bin".into(),
                    "Missing (Track 2).bin".into()
                ],
            }]
        );
        assert_eq!(
            s.problems,
            [NamedProblem {
                code: ruya_romimport_wire::Problem::LinkOrDevice.into(),
                file: "link.nes".into(),
                member: String::new(),
            }]
        );
        assert_eq!(io.opened, 1);
    }

    /// ADR-048 A25 point 2: a row counts the entries the helper marked as unchecked, a duplicate
    /// not among them. The mark alone counts: an entry of `""`
    /// without it (a loose container, a set) is a game that needs a system.
    #[test]
    fn a_row_counts_the_entries_the_scan_could_not_check() {
        let marked = |name: &str, size| {
            let mut e = file("", name, size);
            e.unchecked = true;
            Message::ScanEntry(e)
        };
        let set = entry("", EntryKind::Cue, 1, &[("Set.cue", 10), ("Set.bin", 2000)]);
        let (view, _) = run_scan(&mut FakeIo::new(vec![
            Message::ScanEntry(file("nes", "Zelda.nes", 300)),
            Message::ScanEntry(file("", "Loose.chd", 900)),
            Message::ScanEntry(set),
            marked("Zipped.iso", 700),
            marked("Zipped.chd", 800),
            // The collection has it: a duplicate.
            marked("Mystery.iso", 7),
            done(ScanDone::default()),
        ]));
        let View::Finished(s) = view else {
            panic!("the scan ended")
        };
        let rows: Vec<_> = s
            .systems
            .iter()
            .map(|r| (r.system.as_str(), r.games, r.unchecked))
            .collect();
        assert_eq!(rows, [("nes", 1, 0), ("", 4, 2)]);
        assert_eq!(s.counts.duplicates, 1);
    }

    /// RUY-2204: a row's `room` is what its import stages, the duplicates with it, in whole blocks.
    #[test]
    fn a_rows_room_counts_the_duplicates_and_whole_blocks() {
        let set = entry("", EntryKind::Cue, 1, &[("Set.cue", 1), ("Set.bin", 4096)]);
        let (view, _) = run_scan(&mut FakeIo::new(vec![
            Message::ScanEntry(file("nes", "Zelda.nes", 4097)),
            Message::ScanEntry(set),
            // The collection has it: a duplicate.
            Message::ScanEntry(file("", "Mystery.iso", 7)),
            done(ScanDone::default()),
        ]));
        let View::Finished(s) = view else {
            panic!("the scan ended")
        };
        assert_eq!(s.counts.duplicates, 1);
        let rows: Vec<_> = s
            .systems
            .iter()
            .map(|r| (r.system.as_str(), r.bytes, r.duplicates, r.room))
            .collect();
        assert_eq!(rows, [("nes", 4097, 0, 2 * 4096), ("", 4097, 1, 3 * 4096)]);
    }

    /// RUY-1877: what an import that takes a scan has to copy is the bytes of every entry of its
    /// groups, a duplicate's too (it is staged before the mover tells), also of a group that has
    /// nothing but duplicates and so no row.
    #[test]
    fn a_taken_scan_says_the_bytes_of_the_chosen_groups() {
        let (view, _) = run_scan(&mut FakeIo::new(vec![
            Message::ScanEntry(file("nes", "Zelda.nes", 4097)),
            Message::ScanEntry(file("nes", "Mario.nes", 3)),
            // The collection has it: a duplicate, the only entry of its group.
            Message::ScanEntry(file("", "Mystery.iso", 7)),
            done(ScanDone::default()),
        ]));
        let View::Finished(found) = view else {
            panic!("the scan ended")
        };
        assert_eq!(found.systems.len(), 1, "no row for a group of duplicates");
        let t0 = Instant::now();
        let only = |g: &str| Wanted::Only(vec![g.to_owned()]);
        for (wanted, bytes) in [(only("nes"), 4100), (only(""), 7), (Wanted::Every, 4107)] {
            let scans = Scans::default();
            let (id, _) = scans.start(&volume("v1", true, true), t0).unwrap();
            scans.finish(&id, found.clone(), t0);
            assert_eq!(
                scans.take(&id, &volume("v1", true, true), &wanted, t0),
                Ok(bytes),
                "{wanted:?}"
            );
            assert_eq!(scans.claim(&id, "v1", t0), Err(Status::NotFound), "taken");
        }
    }

    /// The wire checks only a path's length, so gamedata makes a problem's names plain itself: a
    /// control character and a direction override are `?` in the record.
    #[test]
    fn a_heard_problems_names_are_made_plain() {
        let msgs = vec![
            Message::Problem {
                problem: Problem::BadArchive,
                path: "zi\u{1b}p/\u{202e}Set.zip".into(),
                inner: "in\u{7}ner/\u{2066}Game.nes".into(),
            },
            done(ScanDone {
                problems: 1,
                ..ScanDone::default()
            }),
        ];
        let (view, _) = run_scan(&mut FakeIo::new(msgs));
        let View::Finished(s) = view else {
            panic!("the scan ended")
        };
        assert_eq!(
            s.problems,
            [NamedProblem {
                code: Problem::BadArchive.into(),
                file: "zi?p/?Set.zip".into(),
                member: "in?ner/?Game.nes".into(),
            }]
        );
    }

    /// RUY-1885 (A16 point 12): the first 16 problems are kept in the walk's order with their
    /// archive member, the count is scan-done's (past the cap); a name over 255 bytes keeps its
    /// last bytes, never half a character; a scan that did not end ok names none.
    #[test]
    fn the_first_sixteen_problems_are_kept_with_their_names_tails() {
        let problem = |p: Problem, path: &str, inner: &str| Message::Problem {
            problem: p,
            path: path.into(),
            inner: inner.into(),
        };
        // 300 bytes: "é" (2 bytes) 145 times, then "/Games.zip" (10 bytes).
        let long = format!("{}/Games.zip", "\u{e9}".repeat(145));
        assert_eq!(long.len(), 300);
        let mut msgs = vec![
            problem(Problem::UnsupportedArchive, "zip/Locked.zip", ""),
            problem(Problem::NestedArchive, "zip/Set.zip", "inner.zip"),
            problem(Problem::TooDeep, &long, &long),
        ];
        msgs.extend(
            (0..MAX_NAMED + 2).map(|n| problem(Problem::BadName, &format!("p{n:02}.nes"), "")),
        );
        msgs.push(done(ScanDone {
            problems: (MAX_NAMED + 5) as u32,
            ..ScanDone::default()
        }));
        let (view, _) = run_scan(&mut FakeIo::new(msgs.clone()));
        let View::Finished(s) = view else {
            panic!("the scan ended")
        };
        assert_eq!(s.counts.problems as usize, MAX_NAMED + 5);
        assert_eq!(s.problems.len(), MAX_NAMED);
        assert_eq!(
            s.problems[..2],
            [
                NamedProblem {
                    code: Problem::UnsupportedArchive.into(),
                    file: "zip/Locked.zip".into(),
                    member: String::new(),
                },
                NamedProblem {
                    code: Problem::NestedArchive.into(),
                    file: "zip/Set.zip".into(),
                    member: "inner.zip".into(),
                },
            ]
        );
        // 255 of 300 bytes from the end falls inside an "é": the cut starts after it (254).
        let cut = format!("{}/Games.zip", "\u{e9}".repeat(122));
        assert_eq!(cut.len(), 254);
        assert_eq!(
            (s.problems[2].file.as_str(), s.problems[2].member.as_str()),
            (cut.as_str(), cut.as_str())
        );
        assert_eq!(s.problems[3].file, "p00.nes");
        assert_eq!(s.problems[MAX_NAMED - 1].file, "p12.nes");

        // The same problems, then the helper fails: no problem is served.
        msgs.pop();
        msgs.push(Message::Failed(Failure::DriveUnreadable));
        let (view, _) = run_scan(&mut FakeIo::new(msgs));
        let View::Finished(s) = view else {
            panic!("the scan ended")
        };
        assert_eq!((s.status, s.reason), (STATUS_FAILED, "drive-unreadable"));
        assert!(s.problems.is_empty());
        assert_eq!(s.counts.problems, 0);
    }

    /// A16 point 4: a duplicate is predicted by the members' names and sizes, never their bytes:
    /// an entry whose members one known entry has, whatever their order (A28 point 3: a disc of a
    /// known set too, never a set of a known disc), within its group, and a group `""` against every system and a known `""` entry against any
    /// group (A18 point 7); a renamed or resized file is no duplicate.
    #[test]
    fn duplicates_are_predicted_by_names_and_sizes_within_the_group() {
        let p = Prediction::of(&index());
        let dup = |group: &str, members: &[(&str, u64)]| {
            let m: Vec<ScanMember> = members.iter().map(|(n, s)| member(n, *s)).collect();
            p.duplicate(group, &m)
        };
        assert!(dup("nes", &[("Dup.nes", 40)]));
        assert!(
            dup("", &[("Dup.nes", 40)]),
            "an entry that needs a system: any"
        );
        assert!(!dup("snes", &[("Dup.nes", 40)]), "another group");
        assert!(!dup("nes", &[("Dup.nes", 41)]), "another size");
        assert!(!dup("nes", &[("dup.nes", 40)]), "another name");
        assert!(dup("", &[("Disc (Track 1).bin", 4096), ("Disc.cue", 120)]));
        assert!(dup(
            "psx",
            &[("Disc.cue", 120), ("Disc (Track 1).bin", 4096)]
        ));
        assert!(
            dup("", &[("Disc (Track 1).bin", 4096)]),
            "a known set's member"
        );
        assert!(
            !dup(
                "",
                &[
                    ("Disc.cue", 120),
                    ("Disc (Track 1).bin", 4096),
                    ("Disc (Track 2).bin", 9)
                ]
            ),
            "a set with a member more"
        );
        let disc_2 = [("Set (Disc 2).cue", 80), ("Set (Disc 2).bin", 900)];
        assert!(dup("psx", &disc_2), "a disc of a known set");
        assert!(!dup("saturn", &disc_2), "another group's disc");
        assert!(
            !dup("psx", &[disc_2[0], ("Disc (Track 1).bin", 4096)]),
            "a member of one set and a member of another"
        );
        assert!(dup("", &[("Mystery.iso", 7)]));
        assert!(
            dup("nes", &[("Mystery.iso", 7)]),
            "A18 point 7: a known entry of \"\" is a twin of a new entry of any system (the same disc \
             imported once as \"\" and once signed is one disc)"
        );
        assert!(
            !dup("nes", &[("Mystery.iso", 8)]),
            "another size is another disc"
        );
        assert!(!Prediction::none().duplicate("nes", &[member("Dup.nes", 40)]));
    }

    /// At most 16 incomplete sets are kept (all are counted by the helper's scan-done); an entry
    /// of a group systems.toml does not name is a problem.
    #[test]
    fn at_most_sixteen_incomplete_sets_are_kept_and_a_stray_group_is_a_problem() {
        let mut msgs: Vec<Message> = (0..MAX_INCOMPLETE + 3)
            .map(|n| {
                Message::ScanIncomplete(ScanIncomplete {
                    title: format!("G{n:02}"),
                    missing: vec!["t1.bin".into()],
                })
            })
            .collect();
        msgs.push(Message::ScanEntry(file("vb", "A.vb", 1)));
        msgs.push(done(ScanDone {
            incomplete: (MAX_INCOMPLETE + 3) as u32,
            ..ScanDone::default()
        }));
        let (view, _) = run_scan(&mut FakeIo::new(msgs));
        let View::Finished(s) = view else {
            panic!("the scan ended")
        };
        assert_eq!(s.incomplete.len(), MAX_INCOMPLETE);
        assert_eq!(s.incomplete[0].title, "G00");
        assert_eq!(s.counts.incomplete as usize, MAX_INCOMPLETE + 3);
        assert_eq!((s.counts.games, s.counts.problems), (0, 1));
        assert!(s.systems.is_empty());
    }

    /// Every way a scan ends is named (A16's Scan record) with no count of a scan that did not
    /// end ok, and ScanFinished goes out once whatever the reason; the helper's `no-systems`
    /// refusal is `helper-failed`.
    #[test]
    fn every_way_a_scan_ends_is_named_and_finished_once() {
        let archive = || Message::Archive {
            path: "a.7z".into(),
        };
        // The helper's messages, its connection refused, a cancel while it reads; the ending.
        type Case = (Vec<Message>, bool, bool, (&'static str, &'static str));
        let cases: Vec<Case> = vec![
            (
                vec![archive()],
                false,
                false,
                (STATUS_FAILED, REASON_BAD_ARCHIVE),
            ),
            (
                vec![Message::Failed(Failure::DriveUnreadable)],
                false,
                false,
                (STATUS_FAILED, "drive-unreadable"),
            ),
            (
                vec![Message::Failed(Failure::NoSpace)],
                false,
                false,
                (STATUS_FAILED, REASON_HELPER),
            ),
            (
                vec![Message::Refused(Refusal::NoSystems)],
                false,
                false,
                (STATUS_FAILED, REASON_HELPER),
            ),
            (
                vec![Message::Refused(Refusal::NotThePeer)],
                false,
                false,
                (STATUS_FAILED, REASON_HELPER),
            ),
            (
                vec![Message::Done(wire::Done::default())],
                false,
                false,
                (STATUS_FAILED, REASON_HELPER),
            ),
            (vec![], false, false, (STATUS_FAILED, REASON_HELPER)),
            (vec![], true, false, (STATUS_FAILED, REASON_HELPER)),
            (
                vec![archive(), done(ScanDone::default())],
                false,
                true,
                (STATUS_CANCELLED, ""),
            ),
            (
                vec![
                    Message::ScanEntry(file("nes", "A.nes", 1)),
                    done(ScanDone::default()),
                ],
                false,
                false,
                (STATUS_OK, ""),
            ),
        ];
        for (messages, open_fails, cancel, (status, reason)) in cases {
            let mut io = FakeIo::new(messages);
            io.open_fails = open_fails;
            io.cancel = cancel;
            let (view, finished) = run_scan(&mut io);
            assert_eq!(finished, 1, "{status} {reason}");
            let View::Finished(s) = view else {
                panic!("the scan ended")
            };
            assert_eq!((s.status, s.reason), (status, reason));
            if status != STATUS_OK {
                assert_eq!(s.counts, Counts::default(), "{status} {reason}");
            }
        }
    }
}
