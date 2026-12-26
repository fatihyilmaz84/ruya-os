//! A move of games between the console and a drive, or from one drive to another (ADR-048 A42
//! points 8 to 10, RUY-2237): [`relocate`], the work of one job. A game moves whole, and at every
//! moment the index names a complete copy of it.
//!
//! **One batch** ([`Limits`]) at a time, from each set's place S (its source) to T (the target):
//!
//! | Step | Locks | On disk | The index | After a crash or a pull |
//! |---|---|---|---|---|
//! | 1 plan T | `job`, short | S whole | S | nothing to do |
//! | 2 copy into T's hidden folder, each file flushed | none | S whole, T in part | S | T's hidden folder is removed |
//! | 3 read the copy back | none | both whole, T hidden | S | the same |
//! | 4 rename on T, flush it | `placing` | both whole | S | T's folder is removed |
//! | 5 judge the entry again, plan S | `placing`, `job` | both whole | S | T is removed, S stays |
//! | 6 write the index | the same | both whole | **T** | S is removed |
//! | 7 remove S, flush | `placing`, and `job` for the console's | T whole, S in part or gone | T | S is removed |
//! | 8 take both out of the plan | the same | T whole | T | nothing is planned |
//!
//! **Who mends it.** The internal collection: the start's sweep (`pending::sweep`). A drive: the
//! look at its attach (`drive_sets::settle`). Neither needs the other, as each asks only whether
//! the index places the entry here. The batch itself ends the same way, whatever became of it: both
//! sides are settled.
//!
//! **While it copies** no lock is held, so no call waits for a drive. The planned sets of T look
//! like what a crash left; `Shared::copy_guard` keeps a look from removing them. Everything else
//! may change meanwhile: step 5 compares the entry with the one that was copied (its system, its
//! files, its place; else [`Problem::Changed`]) and writes it as it is by then with another
//! location, so a title or a match that came meanwhile stays. A game that is open by then stays where it is
//! ([`Problem::InUse`]), and none of the others is opened until step 6 is done (`marks.rs`). For the locks of the later steps the
//! job asks again and again, and gives up when it is cancelled.
//!
//! **When nobody knows the index** (`IndexWrite::Unknown`: its write reported an error, and the new
//! one may or may not last) nothing is removed: both copies stay, with the plan of both, until a
//! later write of the index succeeds or the service starts again.
//!
//! **What is checked.** Every file is hashed as it is copied and compared with the index
//! ([`Problem::SourceChanged`]); the whole file's hash is compared with that of the copy, read from the
//! disk (as far as the file system lets it: `ruya_fs::drop_cached`). A source folder that holds
//! more than the set is refused before the copy and before step 5 (`drive_sets::holds_only`): the
//! move would remove it. A folder of the entry's id at T that no plan names is somebody else's: refused.
//!
//! **A drive** is opened for each set and each step, and only as the mount it was when the job first
//! used it. No fd is kept on it between sets, so it can be ejected there. When T is lost the job
//! ends; when S is, its sets are refused and those of other sources go on.
//!
//! **Cancel** is looked at before each read of 256 KiB and between the steps. The sets that are
//! copied whole by then are moved, the one that is not is removed.

use std::cell::Cell;
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::fs::File;
use std::io::{self, Read};
use std::path::Path;
use std::time::{Duration, Instant};

use ruya_fs::Dir;

use crate::collection::{CopyGuard, IndexWrite, Shared, Turn};
use crate::drive_sets::{self, holds_only, DriveSets};
use crate::fsio::{CollectionFs, SetFolders, StateStore};
use crate::index::{Change, Entry};
use crate::jobs::{Control, REASON_COLLECTION};
use crate::layout;
use crate::locations::{
    open_answering, open_attached, plain, DriveSource, Mounted, OpenDrive, SETTLE_TIME,
};
use crate::mover::{copy_hashing, problems};
use crate::pending::{self, PendingSet, Plan};
use crate::room::{self, Disk};
use crate::status::Status;

problems! {
    /// Why one game was not moved, or (the last two) why the job ended: its stable code, then its reason.
    Problem {
        /// The target has no room for it.
        NoSpace = "no-space", "no-space";
        /// A file of it is larger than the target's file system can hold.
        TooBig = "too-big", "too-large";
        /// A file's name cannot be on the target's file system.
        NameNotAllowed = "name-not-allowed", "bad-name";
        /// Its folder does not hold what the index says, or holds more.
        SourceChanged = "source-changed", "damaged";
        /// It was deleted, filed under another system or moved meanwhile, or a change of it is not finished.
        Changed = "changed", "failed";
        /// It could not be read or written, or what was written reads back otherwise.
        CopyFailed = "copy-failed", "failed";
        /// It was opened since the job began (`marks.rs`).
        InUse = "in-use", "failed";
        /// The drive is not there, or not as it was attached.
        DriveGone = "drive-gone", "failed";
        /// Nothing can be written to the drive, so nothing can be moved from it either.
        DriveReadOnly = "drive-read-only", "failed";
    }
}

/// How much is moved at once. A batch is one write of the index: larger ones write it less often, and
/// leave more to be copied again after a crash.
#[derive(Debug, Clone, Copy)]
pub struct Limits {
    /// The bytes of one batch; a larger set is one alone.
    pub bytes: u64,
    /// Its sets.
    pub sets: usize,
    /// No set is begun after it.
    pub time: Duration,
    /// How long until a lock that somebody holds is asked for again.
    pub poll: Duration,
    /// How long the end of a batch goes on at one drive once the job is cancelled. A job that is not takes the
    /// time it needs: a set that stays planned cannot be in the next batch.
    pub settle: Duration,
    /// How long the end of a batch waits for `Shared::job` to take its sets out of the plan: other calls hold
    /// it for a moment only, as no import runs beside a move. For a drive's sets a cancelled job does not wait.
    /// What is not out of the plan then is the next look's, on the drives and in the console alike.
    pub clear: Duration,
}

impl Limits {
    /// The service's (ADR-048 A42 point 8).
    pub const SERVICE: Limits = Limits {
        bytes: 1 << 30,
        sets: 256,
        time: Duration::from_secs(30),
        poll: Duration::from_millis(250),
        settle: SETTLE_TIME,
        clear: Duration::from_secs(10),
    };
}

/// What a move tells while it runs. No lock that another call waits for is held then.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Told {
    /// So many bytes more were copied, or read back: a moved set's are told twice.
    Bytes(u64),
    /// These entries are at the target now (`EntriesChanged`'s `changed`), one batch, with the bytes of
    /// their files.
    Moved { ids: Vec<String>, bytes: u64 },
    /// This entry stays where it is.
    Refused {
        id: String,
        problem: Problem,
        /// The name of its first file, and of the one the problem is about ("": of the whole set).
        file: String,
        member: String,
        /// The bytes of [`Told::Bytes`] that were not told of it, and will not be: with them every entry a job
        /// that ends [`Ended::Done`] was given is told twice its size.
        left: u64,
    },
}

/// How a move ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ended {
    /// Every entry was moved, or refused by itself.
    Done,
    Cancelled,
    /// The job's reason: the target was lost, or the one source ([`Problem::DriveGone`],
    /// [`Problem::DriveReadOnly`]), or the state could not be written ([`REASON_COLLECTION`]). What was moved
    /// by then stays moved.
    Failed(&'static str),
}

/// What a move needs besides its entries.
pub struct Move<'a, C, S> {
    pub shared: &'a Shared,
    /// The internal collection.
    pub fs: &'a mut C,
    pub drives: &'a S,
    pub store: &'a mut dyn StateStore,
    pub control: &'a Control,
    /// The bytes free for the internal collection (`statvfs`).
    pub free_bytes: &'a dyn Fn() -> io::Result<u64>,
    pub tell: &'a dyn Fn(Told),
    pub limits: Limits,
}

/// Move `entries` to the location `target`, `None` for the internal collection (module docs). Blocking, for as
/// long as the drives take. One that is there already is left out.
pub fn relocate<C: CollectionFs, S: DriveSource>(
    job: Move<'_, C, S>,
    entries: Vec<Entry>,
    target: Option<&str>,
) -> Ended {
    let mut run = Run {
        job,
        target: None,
        queue: entries.into(),
        sources: BTreeMap::new(),
    };
    run.queue.retain(|e| e.place() != target);
    let places: BTreeSet<Option<String>> = run
        .queue
        .iter()
        .map(|e| e.place().map(str::to_owned))
        .collect();
    if let Some(place) = target {
        // As it is attached now, for the whole job: mounted again, it is another drive to it.
        let at = run.mounted(place).and_then(|at| {
            run.open(&at)?;
            Ok(at)
        });
        match at {
            Ok(at) => run.target = Some((place.to_owned(), at)),
            Err(lost) => return Ended::Failed(lost.code()),
        }
    }
    let ended = run.batches();
    if ended != Ended::Done {
        return ended;
    }
    // Every source lost: that is why the job did not do what it was asked.
    let lost = |place: &Option<String>| run.lost(place.as_deref());
    let all_lost: Option<Vec<Problem>> = places.iter().map(lost).collect();
    match all_lost.as_deref() {
        Some([.., why]) => Ended::Failed(why.code()),
        _ => Ended::Done,
    }
}

/// What stopped the work on one set.
enum Fault {
    /// This set alone is refused: why, and the file it is about.
    Set(Problem, String),
    /// Its drive is lost.
    Source(Problem),
    /// The target is: the job ends.
    Target(Problem),
    Cancelled,
}

/// Where in [`copy_into`] the work on a set stopped, before anybody asked which drive is still there.
enum Broke {
    Refused(Problem, String),
    Read(io::Error, String),
    Write(io::Error, String),
    Cancelled,
}

/// A set of the running batch.
struct Planned {
    /// As it was when it was planned.
    entry: Entry,
    /// Its system folder.
    dir: String,
    state: State,
    /// What [`Told::Bytes`] said of it so far.
    told: Cell<u64>,
}

/// The planned sets of a batch, and the guard that keeps a look from them.
type Batch<'a> = (Vec<Planned>, CopyGuard<'a>);

/// The drive (its location and mount) or the internal collection, and the ids that were planned there.
type Side = (Option<(String, Mounted)>, Vec<String>);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum State {
    /// Not begun.
    Waiting,
    /// Whole at the target and read back.
    Copied,
    /// The index has it at the target.
    Moved,
    Refused,
}

/// The folders of one side, opened for one step.
enum Folders<'f, 'a, C, S> {
    Inside(&'f mut C),
    Drive(DriveSets<'a, S>),
}

impl<C: CollectionFs, S: DriveSource> Folders<'_, '_, C, S> {
    fn get(&mut self) -> &mut dyn SetFolders {
        match self {
            Folders::Inside(fs) => *fs,
            Folders::Drive(fs) => fs,
        }
    }
}

struct Run<'a, C, S> {
    job: Move<'a, C, S>,
    /// The location and the mount of the drive the games go to; `None`: the internal collection.
    target: Option<(String, Mounted)>,
    /// The entries that are not planned yet.
    queue: VecDeque<Entry>,
    /// The drives games come from, as they were attached when the first set of each was begun, or why
    /// they are lost.
    sources: BTreeMap<String, Result<Mounted, Problem>>,
}

impl<'a, C: CollectionFs, S: DriveSource> Run<'a, C, S> {
    fn batches(&mut self) -> Ended {
        while !self.queue.is_empty() {
            if self.job.control.cancelled() {
                return Ended::Cancelled;
            }
            let planned = self.plan();
            let (mut batch, guard) = match planned {
                Ok(Some(batch)) => batch,
                Ok(None) => continue,
                Err(ended) => return ended,
            };
            let stopped = self.copy_all(&mut batch);
            let ended = self.commit(&mut batch, guard, stopped);
            if let Some(ended) = ended {
                return ended;
            }
            let not_begun = batch.into_iter().filter(|s| s.state == State::Waiting);
            let not_begun: Vec<Entry> = not_begun.map(|s| s.entry).collect();
            not_begun
                .into_iter()
                .rev()
                .for_each(|e| self.queue.push_front(e));
        }
        Ended::Done
    }

    /// Step 1: the next batch, planned at the target, with the guard against a look; `None` when none of the
    /// sets taken from the queue can be moved.
    fn plan(&mut self) -> Result<Option<Batch<'a>>, Ended> {
        let mut batch: Vec<Planned> = Vec::new();
        let mut bytes = 0u64;
        while batch.len() < self.job.limits.sets {
            let Some(asked) = self.queue.front() else {
                break;
            };
            bytes = bytes.saturating_add(asked.bytes());
            if !batch.is_empty() && bytes > self.job.limits.bytes {
                break;
            }
            let Some(asked) = self.queue.pop_front() else {
                break;
            };
            if let Some(lost) = self.lost(asked.place()) {
                self.refuse(&asked, lost, "", 0);
                continue;
            }
            // As it is now: its title or its system may be another one since the call.
            let now = self
                .job
                .shared
                .read()
                .ok()
                .and_then(|c| c.index().ok()?.get(&asked.id).cloned());
            match now {
                Some(entry) if entry.place() == asked.place() => batch.push(Planned {
                    dir: layout::folder_of(&entry.system).to_owned(),
                    entry,
                    state: State::Waiting,
                    told: Cell::new(0),
                }),
                _ => self.refuse(&asked, Problem::Changed, "", 0),
            }
        }
        self.leave_foreign(&mut batch)?;
        let ids = batch.iter().map(|s| s.entry.id.clone());
        let shared = self.job.shared;
        // Before the plan has them, so that no look sees them without it.
        let place = self.target.as_ref().map(|(place, _)| place.as_str());
        let guard = shared.copy_guard(place, ids);

        let job = self.turn(|| shared.try_job()).ok_or(Ended::Cancelled)?;
        let failed = |_: Status| Ended::Failed(REASON_COLLECTION);
        let plan = Plan::read(&*self.job.store, "a move").map_err(failed)?;
        let mut unfinished = Vec::new();
        batch.retain(|s| {
            let is_free = !plan.names(&s.entry.id);
            if !is_free {
                unfinished.push(s.entry.clone());
            }
            is_free
        });
        if !batch.is_empty() {
            let sets: Vec<PendingSet> = batch
                .iter()
                .map(|s| pending_set(s, self.target_place()))
                .collect();
            plan.write_for(shared, self.job.store, &sets, "a move")
                .map_err(failed)?;
        }
        drop(job);
        for entry in &unfinished {
            self.refuse(entry, Problem::Changed, "", 0);
        }
        Ok((!batch.is_empty()).then_some((batch, guard)))
    }

    /// The sets of `batch` at whose place something is already at the target are refused: no plan names
    /// it, or [`Self::plan`] refuses the set for that, so it is not ours, and planned it would be
    /// removed.
    fn leave_foreign(&mut self, batch: &mut Vec<Planned>) -> Result<(), Ended> {
        if batch.is_empty() {
            return Ok(());
        }
        let is_taken = |to: &mut dyn SetFolders, s: &Planned| -> io::Result<bool> {
            let hidden = layout::temp_set_name(&s.entry.id);
            Ok(to.is_there(&s.dir, &s.entry.id)? || to.is_there(&s.dir, &hidden)?)
        };
        let taken: Vec<io::Result<bool>> = {
            let mut to = self.target().map_err(|p| Ended::Failed(p.code()))?;
            batch.iter().map(|s| is_taken(to.get(), s)).collect()
        };
        let sets = std::mem::take(batch);
        for (set, taken) in sets.into_iter().zip(taken) {
            match taken {
                Ok(false) => batch.push(set),
                Ok(true) => {
                    eprintln!(
                        "ruya-gamedata: a move: {}/{} is at the target already, and not ours",
                        set.dir, set.entry.id
                    );
                    self.refuse(&set.entry, Problem::CopyFailed, "", 0);
                }
                Err(e) => match self.write_fault(&e, String::new()) {
                    Fault::Target(lost) => return Err(Ended::Failed(lost.code())),
                    _ => self.refuse(&set.entry, Problem::CopyFailed, "", 0),
                },
            }
        }
        Ok(())
    }

    /// Steps 2 and 3 of the sets of `batch`, until the time is over; why the job ends, when it does.
    fn copy_all(&mut self, batch: &mut [Planned]) -> Option<Ended> {
        let begun = Instant::now();
        for (n, set) in batch.iter_mut().enumerate() {
            if n > 0 && begun.elapsed() >= self.job.limits.time {
                return None;
            }
            let fault = match self.copy(set) {
                Ok(()) => {
                    set.state = State::Copied;
                    continue;
                }
                Err(fault) => fault,
            };
            if let Fault::Target(lost) = fault {
                return Some(Ended::Failed(lost.code()));
            }
            // At once: the next set needs the room.
            self.clear(set);
            match fault {
                Fault::Cancelled => return Some(Ended::Cancelled),
                fault => self.refuse_for(set, fault),
            }
        }
        None
    }

    /// Copy one set into its hidden folder at the target, and read it back.
    fn copy(&mut self, set: &Planned) -> Result<(), Fault> {
        if self.job.control.cancelled() {
            return Err(Fault::Cancelled);
        }
        let entry = &set.entry;
        let from = self.source_folder(set)?;
        let target = self.target.as_ref().map(|(_, at)| at.clone());
        let tell = |told: Told| {
            if let Told::Bytes(n) = &told {
                set.told.set(set.told.get() + n);
            }
            (self.job.tell)(told);
        };
        let broke = match target {
            None => {
                let free = (self.job.free_bytes)().map(room::above_reserve);
                has_room(free, room::of_one(entry, room::CONSOLE))?;
                copy_into(self.job.fs, &from, set, self.job.control, &tell)
            }
            Some(at) => {
                let (drive, mut to) = self.open(&at).map_err(Fault::Target)?;
                fits(entry, drive.disk)?;
                let free = self.job.drives.space(&drive).map(|s| s.free);
                has_room(free, room::of_one(entry, drive.disk))?;
                // The set's own handles are the only ones on the drive.
                drop(drive);
                copy_into(&mut to, &from, set, self.job.control, &tell)
            }
        };
        broke.map_err(|broke| match broke {
            Broke::Cancelled => Fault::Cancelled,
            Broke::Refused(problem, member) => Fault::Set(problem, member),
            Broke::Read(e, member) => self.read_fault(set, &e, member),
            Broke::Write(e, member) => self.write_fault(&e, member),
        })
    }

    /// The source folder of `set`, which holds nothing but the set.
    fn source_folder(&mut self, set: &Planned) -> Result<Dir, Fault> {
        let opened = match set.entry.place() {
            None => self.job.fs.open_set(&set.dir, &set.entry.id),
            Some(place) => {
                let at = self.source(place).map_err(Fault::Source)?;
                let (_, mut from) = self.open(&at).map_err(Fault::Source)?;
                from.open_set(&set.dir, &set.entry.id)
            }
        };
        let members: Vec<String> = set.entry.members.iter().map(|m| m.name.clone()).collect();
        let held = opened.and_then(|dir| Ok((holds_only(&dir, &members)?, dir)));
        match held {
            Ok((true, dir)) => Ok(dir),
            Ok((false, _)) => {
                eprintln!(
                    "ruya-gamedata: a move: the folder of {} holds more than its files: it stays",
                    set.entry.id
                );
                Err(Fault::Set(Problem::SourceChanged, String::new()))
            }
            Err(e) => Err(self.read_fault(set, &e, String::new())),
        }
    }

    /// Steps 4 to 8: the sets of `batch` that are copied move, all others are taken back. `stopped` is why the
    /// copying ended before its time; the answer is why the job ends.
    fn commit(
        &mut self,
        batch: &mut [Planned],
        guard: CopyGuard<'a>,
        stopped: Option<Ended>,
    ) -> Option<Ended> {
        let shared = self.job.shared;
        let ids: Vec<String> = batch.iter().map(|s| s.entry.id.clone()).collect();
        let Some(placing) = self.turn(|| shared.try_placing()) else {
            // Cancelled while another change of the drives runs. A drive's sets are the next look's.
            drop(guard);
            match &self.target {
                Some(_) => shared.look_again(),
                None => self.settle_inside(&ids),
            }
            return Some(Ended::Cancelled);
        };
        // Nobody settles a drive from here on but this job.
        drop(guard);
        let mut ended = stopped;
        if !matches!(ended, Some(Ended::Failed(_))) {
            match self.place(batch) {
                Err(lost) => ended = Some(Ended::Failed(lost.code())),
                Ok(()) => {
                    self.judge_sources(batch);
                    match self.switch(batch) {
                        Switched::Done => {}
                        Switched::Cancelled => ended = Some(Ended::Cancelled),
                        Switched::NotWritten => {
                            ended = Some(Ended::Failed(REASON_COLLECTION));
                        }
                    }
                }
            }
        }
        let news = self.settle(batch, &ids);
        drop(placing);
        news.into_iter().for_each(|news| shared.tell(news));
        let moved = || batch.iter().filter(|s| s.state == State::Moved);
        if moved().next().is_some() {
            (self.job.tell)(Told::Moved {
                ids: moved().map(|s| s.entry.id.clone()).collect(),
                bytes: moved().fold(0, |sum, s| sum.saturating_add(s.entry.bytes())),
            });
        }
        ended
    }

    /// Step 4: every copied set in its place at the target, flushed. The error is a target that is lost.
    fn place(&mut self, batch: &mut [Planned]) -> Result<(), Problem> {
        let copied = batch.iter_mut().filter(|s| s.state == State::Copied);
        let mut copied: Vec<&mut Planned> = copied.collect();
        if copied.is_empty() {
            return Ok(());
        }
        let done: Vec<io::Result<()>> = {
            let mut to = self.target()?;
            let sets = copied.iter();
            sets.map(|s| to.get().place_set(&s.dir, &s.entry.id))
                .collect()
        };
        for (set, done) in copied.iter_mut().zip(done) {
            if let Err(e) = done {
                match self.write_fault(&e, String::new()) {
                    Fault::Target(lost) => return Err(lost),
                    fault => self.refuse_for(set, fault),
                }
            }
        }
        copied.retain(|s| s.state == State::Copied);
        let dirs: BTreeSet<&str> = copied.iter().map(|s| s.dir.as_str()).collect();
        let flushed = self.target()?.get().flush_moves(&dirs);
        if let Err(e) = flushed {
            for set in &mut copied {
                match self.write_fault(&e, String::new()) {
                    Fault::Target(lost) => return Err(lost),
                    fault => self.refuse_for(set, fault),
                }
            }
        }
        Ok(())
    }

    /// The source folders again, right before the index stops naming them: what came into one since it was
    /// copied would be removed with it.
    fn judge_sources(&mut self, batch: &mut [Planned]) {
        for set in batch.iter_mut().filter(|s| s.state == State::Copied) {
            if let Err(fault) = self.source_folder(set) {
                self.refuse_for(set, fault);
            }
        }
    }

    /// Steps 5 and 6: the entries of the copied sets that are still what was copied are at the target from
    /// here on.
    fn switch(&mut self, batch: &mut [Planned]) -> Switched {
        if batch.iter().all(|s| s.state != State::Copied) {
            return Switched::Done;
        }
        let shared = self.job.shared;
        let Some(job) = self.turn(|| shared.try_job()) else {
            return Switched::Cancelled;
        };
        let place = self.target_place().map(str::to_owned);
        let mut entries: Vec<Entry> = Vec::new();
        let mut changed: Vec<&mut Planned> = Vec::new();
        let mut moving: Vec<&mut Planned> = Vec::new();
        {
            let Ok(c) = shared.read() else {
                return Switched::NotWritten;
            };
            let Ok(index) = c.index() else {
                return Switched::NotWritten;
            };
            let is_known = |place: &String| index.places().iter().any(|p| p.id == *place);
            if !place.as_ref().is_none_or(is_known) {
                eprintln!("ruya-gamedata: a move: the index does not have the location any more");
                return Switched::NotWritten;
            }
            for set in batch.iter_mut().filter(|s| s.state == State::Copied) {
                let now = index.get(&set.entry.id).filter(|e| is_same(e, &set.entry));
                let moved = now.map(|e| e.moved_to(place.as_deref(), c.systems_file()));
                match moved {
                    Some(Ok(entry)) => {
                        entries.push(entry);
                        moving.push(set);
                    }
                    Some(Err(why)) => {
                        // Only its location changed, which was checked: a broken invariant.
                        eprintln!("ruya-gamedata: a move: {}: {why}", set.entry.id);
                        return Switched::NotWritten;
                    }
                    None => changed.push(set),
                }
            }
        }
        // What is open stays. The others are opened by nobody until the index has their new place.
        let ids: Vec<String> = entries.iter().map(|e| e.id.clone()).collect();
        let (taken, leaving) = shared.marks().leave(&ids);
        entries.retain(|e| taken.contains(&e.id));
        let (mut moving, open): (Vec<&mut Planned>, Vec<&mut Planned>) = moving
            .into_iter()
            .partition(|s| taken.contains(&s.entry.id));
        let switched = match moving.is_empty() {
            true => Switched::Done,
            false => {
                let sources = moving.iter().map(|s| pending_set(s, s.entry.place()));
                self.write(&sources.collect::<Vec<_>>(), entries)
            }
        };
        drop(leaving);
        drop(job);
        if switched == Switched::Done {
            moving.iter_mut().for_each(|s| s.state = State::Moved);
        }
        for set in changed {
            self.refuse_for(set, Fault::Set(Problem::Changed, String::new()));
        }
        for set in open {
            self.refuse_for(set, Fault::Set(Problem::InUse, String::new()));
        }
        switched
    }

    /// `sources` in the plan beside the target's sets, then the index with `entries`. Under `Shared::job`.
    fn write(&mut self, sources: &[PendingSet], entries: Vec<Entry>) -> Switched {
        let shared = self.job.shared;
        let store = &mut *self.job.store;
        let planned = Plan::read(&*store, "a move")
            .and_then(|plan| plan.write_for(shared, &mut *store, sources, "a move"));
        if planned.is_err() {
            return Switched::NotWritten;
        }
        let change = Change {
            replaced: entries,
            ..Change::default()
        };
        match shared.write(change, store) {
            IndexWrite::Written => Switched::Done,
            IndexWrite::NotWritten(why) => {
                eprintln!("ruya-gamedata: a move: {why}; the games stay where they are");
                Switched::NotWritten
            }
            IndexWrite::Unknown(why) => {
                eprintln!("ruya-gamedata: a move: {why}; both copies stay for now");
                Switched::NotWritten
            }
        }
    }

    /// Steps 7 and 8, and the way back of what did not move: every planned set of `batch` (`ids`) is put
    /// where the index says, first at the sources, then at the target. What cannot be done now stays planned.
    /// While nobody knows what the index file has (`Shared::index_is_sure`) that is all of it: both copies stay for
    /// the look after the next good write, or the next start. The news of the drives' presence, to be told once
    /// the locks are let go.
    fn settle(&mut self, batch: &[Planned], ids: &[String]) -> Vec<crate::locations::News> {
        let mut sides: Vec<Side> = Vec::new();
        let sources: BTreeSet<Option<&str>> = batch.iter().map(|s| s.entry.place()).collect();
        for place in sources {
            let of = batch.iter().filter(|s| s.entry.place() == place);
            let of: Vec<String> = of.map(|s| s.entry.id.clone()).collect();
            match place {
                None => sides.push((None, of)),
                Some(place) => {
                    if let Some(Ok(at)) = self.sources.get(place) {
                        sides.push((Some((place.to_owned(), at.clone())), of));
                    }
                }
            }
        }
        sides.push((self.target.clone(), ids.to_vec()));
        let shared = self.job.shared;
        let mut news = Vec::new();
        for (side, ids) in sides {
            let Some((place, at)) = side else {
                self.settle_inside(&ids);
                continue;
            };
            let Ok((_, mut fs)) = self.open(&at) else {
                continue;
            };
            let begun = Instant::now();
            let (control, limits) = (self.job.control, self.job.limits);
            let stop = || control.cancelled() && begun.elapsed() >= limits.settle;
            // `placing` stays held: whoever else wants it for a change needs `job` as well.
            let job = || wait_for_job(shared, &limits, &|| control.cancelled());
            let store = &mut *self.job.store;
            let settled =
                drive_sets::settle(shared, store, &place, &mut fs, Some(&ids), &stop, &job);
            news.extend(shared.change_presence(|p| p.settled(&place, &at, &settled)));
        }
        news
    }

    /// The planned sets of `ids` in the console; a look is asked for when that cannot be done now.
    fn settle_inside(&mut self, ids: &[String]) {
        let shared = self.job.shared;
        let is_settled = wait_for_job(shared, &self.job.limits, &|| false).is_some_and(|_job| {
            pending::settle_inside(shared, self.job.fs, self.job.store, Some(ids))
        });
        if !is_settled {
            shared.settle_inside_soon();
        }
    }

    /// The half copied set is removed from the target. A failure is only logged: it is planned.
    fn clear(&mut self, set: &Planned) {
        let hidden = layout::temp_set_name(&set.entry.id);
        let removed = self
            .target()
            .map(|mut to| to.get().remove_set(&set.dir, &hidden));
        if let Ok(Err(e)) = removed {
            let why = plain(&e.to_string());
            eprintln!(
                "ruya-gamedata: a move: {}/{hidden} not removed now: {why}",
                set.dir
            );
        }
    }

    /// [`Control::turn`], also once when the job is cancelled already: what is copied can still move.
    fn turn<T>(&self, take: impl Fn() -> Result<T, Status>) -> Option<T> {
        self.job.control.turn(self.job.limits.poll, take)
    }

    fn target_place(&self) -> Option<&str> {
        self.target.as_ref().map(|(place, _)| place.as_str())
    }

    /// The target's folders, opened for one step.
    fn target(&mut self) -> Result<Folders<'_, 'a, C, S>, Problem> {
        match &self.target {
            None => Ok(Folders::Inside(&mut *self.job.fs)),
            Some((_, at)) => Ok(Folders::Drive(self.open(at)?.1)),
        }
    }

    /// The drive attached as `at`, which can be written to, and its folders.
    fn open(&self, at: &Mounted) -> Result<(OpenDrive, DriveSets<'a, S>), Problem> {
        let drive = usable(open_attached(self.job.drives, at))?;
        let home = drive.home().map_err(|e| gone(&plain(&e.to_string())))?;
        let sets = DriveSets::new(self.job.drives, at.clone(), home);
        Ok((drive, sets))
    }

    /// After a read or a write that failed on the drive attached as `at`: why the drive is lost. Else the fault
    /// is the set's.
    fn still_there(&self, at: &Mounted) -> Result<(), Problem> {
        usable(open_answering(self.job.drives, at)).map(drop)
    }

    /// How the location `place` is attached now.
    fn mounted(&self, place: &str) -> Result<Mounted, Problem> {
        let c = self.job.shared.read().map_err(|_| Problem::DriveGone)?;
        let at = c.presence().at(place).map(|at| at.mounted());
        at.ok_or(Problem::DriveGone)
    }

    /// The source `place` as the job first found it, or why it is lost.
    fn source(&mut self, place: &str) -> Result<Mounted, Problem> {
        if let Some(known) = self.sources.get(place) {
            return known.clone();
        }
        let at = self.mounted(place);
        self.sources.insert(place.to_owned(), at.clone());
        at
    }

    fn lost(&self, place: Option<&str>) -> Option<Problem> {
        self.sources.get(place?)?.as_ref().err().copied()
    }

    /// What a failed read of the source of `set` is: its drive is lost, what is there is not the set, or it does
    /// not read.
    fn read_fault(&self, set: &Planned, e: &io::Error, member: String) -> Fault {
        use io::ErrorKind::{InvalidData, InvalidInput, NotADirectory, NotFound};
        self.log(&set.entry.id, "not read", e);
        if let Some(Some(Ok(at))) = set.entry.place().map(|place| self.sources.get(place)) {
            if let Err(lost) = self.still_there(at) {
                return Fault::Source(lost);
            }
        }
        let problem = match e.kind() {
            NotFound | InvalidInput | InvalidData | NotADirectory => Problem::SourceChanged,
            _ => Problem::CopyFailed,
        };
        Fault::Set(problem, member)
    }

    /// What a failed write at the target is: the drive is lost, or this set cannot be there.
    fn write_fault(&self, e: &io::Error, member: String) -> Fault {
        use io::ErrorKind::{FileTooLarge, QuotaExceeded, ReadOnlyFilesystem, StorageFull};
        self.log("the target", "not written", e);
        if let Some((_, at)) = &self.target {
            if let Err(lost) = self.still_there(at) {
                return Fault::Target(lost);
            }
            if e.kind() == ReadOnlyFilesystem {
                return Fault::Target(Problem::DriveReadOnly);
            }
        }
        let problem = match e.kind() {
            StorageFull | QuotaExceeded => Problem::NoSpace,
            FileTooLarge => Problem::TooBig,
            _ => Problem::CopyFailed,
        };
        Fault::Set(problem, member)
    }

    fn log(&self, what: &str, how: &str, e: &io::Error) {
        // The kind alone: the text can hold a file's name (ADR-048 A21 point 4).
        eprintln!("ruya-gamedata: a move: {what}: {how}: {:?}", e.kind());
    }

    /// `set` is refused for `fault`, which is not the target's. A source that is lost is so for its other sets.
    fn refuse_for(&mut self, set: &mut Planned, fault: Fault) {
        let (problem, member) = match fault {
            Fault::Set(problem, member) => (problem, member),
            Fault::Source(problem) | Fault::Target(problem) => {
                if let Some(place) = set.entry.place() {
                    self.sources.insert(place.to_owned(), Err(problem));
                }
                (problem, String::new())
            }
            // The caller's own.
            Fault::Cancelled => return,
        };
        set.state = State::Refused;
        // A set that was deleted or filed elsewhere under the copy looks broken.
        let looks_broken = matches!(problem, Problem::SourceChanged | Problem::CopyFailed);
        let is_changed = looks_broken
            && self.job.shared.read().is_ok_and(|c| {
                c.index().is_ok_and(|index| {
                    !index
                        .get(&set.entry.id)
                        .is_some_and(|e| is_same(e, &set.entry))
                })
            });
        let (problem, member) = match is_changed {
            true => (Problem::Changed, String::new()),
            false => (problem, member),
        };
        self.refuse(&set.entry, problem, &member, set.told.get());
    }

    /// `entry` stays where it is; `told` bytes were told of it.
    fn refuse(&self, entry: &Entry, problem: Problem, member: &str, told: u64) {
        eprintln!(
            "ruya-gamedata: a move: {} stays where it is: {}",
            entry.id,
            problem.code()
        );
        (self.job.tell)(Told::Refused {
            id: entry.id.clone(),
            problem,
            file: entry.members[0].name.clone(),
            member: member.to_owned(),
            left: entry.bytes().saturating_mul(2).saturating_sub(told),
        });
    }
}

/// `Shared::job` for the end of a batch, asked for until [`Limits::clear`] is over or `stop` says
/// so; `None`: the sets stay planned.
fn wait_for_job<'s>(
    shared: &'s Shared,
    limits: &Limits,
    stop: &dyn Fn() -> bool,
) -> Option<Turn<'s>> {
    let begun = Instant::now();
    loop {
        match shared.try_job() {
            Ok(job) => return Some(job),
            Err(_) if begun.elapsed() < limits.clear && !stop() => std::thread::sleep(limits.poll),
            Err(_) => {
                eprintln!("ruya-gamedata: a move: its sets stay planned: another change runs");
                return None;
            }
        }
    }
}

/// What became of the index write.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Switched {
    /// Written, or there was nothing to write.
    Done,
    /// Or nobody knows whether it was.
    NotWritten,
    Cancelled,
}

fn pending_set(set: &Planned, place: Option<&str>) -> PendingSet {
    PendingSet {
        dir: set.dir.clone(),
        id: set.entry.id.clone(),
        from: None,
        location: place.map(str::to_owned),
    }
}

/// Whether the entry is still what was copied: the same files at the same place.
fn is_same(now: &Entry, copied: &Entry) -> bool {
    now.system == copied.system && now.members == copied.members && now.place() == copied.place()
}

/// The names Windows gives its devices, with any extension: no file can have one there.
fn is_device_name(name: &str) -> bool {
    let stem = name.split('.').next().unwrap_or(name).trim_end();
    let stem = stem.to_ascii_uppercase();
    let numbered = |prefix: &str| {
        let rest = stem.strip_prefix(prefix);
        rest.is_some_and(|n| {
            let mut n = n.chars();
            let is_number =
                |c: char| c.is_ascii_digit() || matches!(c, '\u{b9}' | '\u{b2}' | '\u{b3}');
            n.next().is_some_and(is_number) && n.next().is_none()
        })
    };
    ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].contains(&stem.as_str())
        || numbered("COM")
        || numbered("LPT")
}

/// Whether exFAT, FAT and NTFS, and every system that reads them, can have a file of this name. A name is
/// never changed instead: a cue and an m3u name their files.
fn is_drive_name(name: &str) -> bool {
    !name.contains(['"', '*', ':', '<', '>', '?', '|'])
        && !name.ends_with(['.', ' '])
        && !is_device_name(name)
}

fn gone(why: &str) -> Problem {
    eprintln!("ruya-gamedata: a move: a drive is lost: {why}");
    Problem::DriveGone
}

/// The drive that was `opened`, which must be one that can be written to.
fn usable(opened: Result<OpenDrive, String>) -> Result<OpenDrive, Problem> {
    let drive = opened.map_err(|why| gone(&why))?;
    if drive.read_only {
        eprintln!("ruya-gamedata: a move: nothing can be written to a drive");
        return Err(Problem::DriveReadOnly);
    }
    Ok(drive)
}

/// Whether the drive `disk` can take `entry`: every file by its name and its size.
pub(crate) fn can_be_on(entry: &Entry, disk: Disk) -> bool {
    fits(entry, disk).is_ok()
}

fn fits(entry: &Entry, disk: Disk) -> Result<(), Fault> {
    let mut names = BTreeSet::new();
    for m in &entry.members {
        // Two names that differ in case alone are one name there.
        if !is_drive_name(&m.name) || !names.insert(m.name.to_lowercase()) {
            return Err(Fault::Set(Problem::NameNotAllowed, m.name.clone()));
        }
        if m.size > disk.largest_file {
            return Err(Fault::Set(Problem::TooBig, m.name.clone()));
        }
    }
    Ok(())
}

fn has_room(free: io::Result<u64>, need: u64) -> Result<(), Fault> {
    let free = free.unwrap_or_else(|e| {
        // Never guessed.
        eprintln!(
            "ruya-gamedata: a move: no free space is known: {:?}",
            e.kind()
        );
        0
    });
    match free >= need {
        true => Ok(()),
        false => Err(Fault::Set(Problem::NoSpace, String::new())),
    }
}

/// The file that is copied or read back: a cancel ends the read, and what was read is told.
struct Watched<'a> {
    file: &'a mut dyn Read,
    control: &'a Control,
    tell: &'a dyn Fn(Told),
    /// It was the read that failed, and not the write of what was read.
    failed: bool,
}

impl Read for Watched<'_> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.control.cancelled() {
            return Err(io::Error::other("cancelled"));
        }
        let read = self.file.read(buf);
        match &read {
            Ok(0) => {}
            Ok(n) => (self.tell)(Told::Bytes(*n as u64)),
            Err(e) => self.failed = e.kind() != io::ErrorKind::Interrupted,
        }
        read
    }
}

/// Steps 2 and 3: the files of `set` from its folder `from` into its hidden folder at `to`, each hashed,
/// compared with the index and flushed; then each read from the disk again and compared with what was
/// written. The hidden folder of a set that fails is the caller's to remove.
fn copy_into<T: CollectionFs>(
    to: &mut T,
    from: &Dir,
    set: &Planned,
    control: &Control,
    tell: &dyn Fn(Told),
) -> Result<(), Broke> {
    let entry = &set.entry;
    let whole = |e| Broke::Write(e, String::new());
    let into = to.start_set(&set.dir, &entry.id).map_err(whole)?;
    let mut written: Vec<String> = Vec::new();
    for m in &entry.members {
        let name = || m.name.clone();
        let read = |e| Broke::Read(e, name());
        let write = |e| Broke::Write(e, name());
        let changed = || Broke::Refused(Problem::SourceChanged, name());
        let mut file: File = from.open_file_on_mount(Path::new(&m.name)).map_err(read)?;
        let is = file.metadata().map_err(read)?;
        if is.len() != m.size {
            return Err(changed());
        }
        let mut out = to.create(&into, &m.name).map_err(|e| match e.kind() {
            // The folder was new: the file system takes this name for another file's.
            io::ErrorKind::AlreadyExists => Broke::Refused(Problem::NameNotAllowed, name()),
            _ => write(e),
        })?;
        let mut watched = Watched {
            file: &mut file,
            control,
            tell,
            failed: false,
        };
        // The index's hash is of what follows the header, a single file's; the whole file's is ours.
        let mut headers = vec![0];
        if entry.header() != 0 {
            headers.push(entry.header());
        }
        let copied = copy_hashing(&mut watched, &mut out, m.size, &headers);
        let (copied, dumps) = copied.map_err(|e| match () {
            _ if watched.failed => read(e),
            _ if control.cancelled() => Broke::Cancelled,
            _ => write(e),
        })?;
        let hash = |header: u32| dumps.iter().find(|d| d.header == header).map(|d| &d.sha1);
        if copied != m.size || hash(entry.header()) != Some(&m.sha1) {
            return Err(changed());
        }
        written.extend(hash(0).cloned());
        to.finish(out).map_err(write)?;
    }
    for (m, sha1) in entry.members.iter().zip(&written) {
        let write = |e| Broke::Write(e, m.name.clone());
        let mut file = to.reread(&into, &m.name).map_err(write)?;
        let mut watched = Watched {
            file: &mut file,
            control,
            tell,
            failed: false,
        };
        let read = copy_hashing(&mut watched, &mut io::sink(), m.size, &[0]);
        let (read, dumps) = read.map_err(|e| match () {
            _ if !watched.failed && control.cancelled() => Broke::Cancelled,
            _ => write(e),
        })?;
        if read != m.size || dumps.iter().any(|d| d.sha1 != *sha1) {
            eprintln!(
                "ruya-gamedata: a move: {} reads back otherwise than it was written",
                entry.id
            );
            return Err(Broke::Refused(Problem::CopyFailed, m.name.clone()));
        }
    }
    to.close_set(into).map_err(whole)?;
    // By the names it has on the disk: a file system that writes one otherwise would not be found again.
    let hidden = layout::temp_set_name(&entry.id);
    let held = to
        .open_set(&set.dir, &hidden)
        .and_then(|dir| dir.list(Path::new(""), entry.members.len() + 1, &|| false))
        .map_err(whole)?;
    let held: BTreeSet<&str> = held.names.iter().map(String::as_str).collect();
    let want: BTreeSet<&str> = entry.members.iter().map(|m| m.name.as_str()).collect();
    match held == want {
        true => Ok(()),
        false => Err(Broke::Refused(Problem::NameNotAllowed, String::new())),
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use std::cell::{Cell, RefCell};
    use std::collections::BTreeMap;
    use std::path::PathBuf;
    use std::sync::Arc;

    use super::*;
    use crate::art::ArtStore;
    use crate::fsio::{CollectionDir, StateDir};
    use crate::ident::{tests::row, Tables};
    use crate::locations::tests::{see, Drives, BLOCK, OTHER_UUID};
    use crate::locations::{look, marker_text, Reach, HOME};
    use crate::manage::{delete, fix_match, Fix};
    use crate::marks::Holder;
    use crate::set_system::set_system;
    use crate::testsupport::{
        crashed, files, id, ok, volume, write, Files, World, PLACE, PLACE2, PLACE_UUID,
    };
    use ruya_systems::Systems;

    const STICK: Option<&str> = Some(PLACE);
    const STICK2: Option<&str> = Some(PLACE2);

    /// The location, the folder of its drive, the UUID and the mount.
    const DRIVES: [(&str, &str, &str, u64); 2] = [
        (PLACE, "STICK", PLACE_UUID, 7),
        (PLACE2, "STICK2", OTHER_UUID, 8),
    ];

    /// A console with three games in it and two drives, each with a location and files of the player's: a set
    /// of three discs (an m3u, three cues, three tracks), a file with a header its hash leaves out, and
    /// a small file.
    pub(crate) struct Bench {
        pub(crate) w: World,
        pub(crate) drives: Drives,
        control: Arc<Control>,
        pub(crate) limits: Limits,
        /// The files of each game.
        games: BTreeMap<String, Files>,
        pub(crate) discs: String,
        pub(crate) headed: String,
        pub(crate) small: String,
        /// The player's files on each drive.
        players: Files,
    }

    /// What a hook can use while a move runs.
    struct Meanwhile<'b> {
        shared: &'b Shared,
        drives: &'b Drives,
        art: &'b ArtStore,
        control: &'b Control,
        collection: &'b Path,
        state: &'b Path,
        listed: Vec<crate::volume::Volume>,
    }

    impl Meanwhile<'_> {
        fn store(&self) -> StateDir {
            StateDir::open(self.state).unwrap()
        }

        /// Devices1 lists nothing, then the drives again, and they are looked at; what is left in the
        /// console is settled too.
        fn look(&self) -> bool {
            see(self.shared, &[]);
            see(self.shared, &self.listed);
            let mut fs = CollectionDir::open(self.collection).unwrap();
            self.shared.settle_inside_later();
            pending::settle_left(self.shared, &mut fs, &mut self.store())
                | look(self.shared, self.drives, &mut self.store(), &|_| ())
        }

        fn delete(&self, id: &str) -> Result<Vec<String>, Status> {
            let mut fs = CollectionDir::open(self.collection).unwrap();
            let ids = [id.to_owned()];
            let mut store = self.store();
            delete(
                self.shared,
                &mut fs,
                self.drives,
                &mut store,
                self.art,
                &ids,
            )
        }

        fn file(&self, id: &str, system: &str) -> Vec<String> {
            let mut fs = CollectionDir::open(self.collection).unwrap();
            let (ids, mut store) = ([id.to_owned()], self.store());
            let (shared, art) = (self.shared, self.art);
            let filed = set_system(shared, art, &mut fs, self.drives, &mut store, &ids, system);
            filed.unwrap().filed
        }
    }

    fn systems() -> Systems {
        Systems::parse(
            "disc_images = [\"bin\"]\n\
             [[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\nextensions = [\"nes\"]\n\
             header = { size = 16, size_mod = 1024 }\n\
             [[system]]\nid = \"psx\"\nname = \"P\"\nlibretro = \"L\"\n",
        )
        .unwrap()
    }

    /// `len` bytes that differ from place to place.
    fn bytes(len: usize, seed: u8) -> Vec<u8> {
        (0..len)
            .map(|n| (n / 251) as u8 ^ (n % 251) as u8 ^ seed)
            .collect()
    }

    fn home_of(place: &str) -> &'static str {
        DRIVES.iter().find(|d| d.0 == place).unwrap().1
    }

    impl Bench {
        pub(crate) fn new() -> Bench {
            let tracks = [bytes(300_000, 1), bytes(700, 2), bytes(800, 3)];
            let discs: [(&str, &[u8]); 7] = [
                ("Game.m3u", b"D1.cue\nD2.cue\nD3.cue\n"),
                ("D1.cue", b"one"),
                // Two reads of the copy, so that something can happen inside a file.
                ("D1.bin", &tracks[0]),
                ("D2.cue", b"two"),
                ("D2.bin", &tracks[1]),
                ("D3.cue", b"three"),
                ("D3.bin", &tracks[2]),
            ];
            Bench::with((2, 3, &discs), 300 * 1024 + 16)
        }

        /// With the set `discs` (its primary, its discs and its files), and `headed` bytes in the file with
        /// a header.
        fn with(discs: (usize, usize, &[(&str, &[u8])]), headed: usize) -> Bench {
            let mut w = World::with_systems(systems());
            let (primary, count, members) = discs;
            let discs = crate::mover::StagedEntry {
                discs: count,
                ..w.stage.entry(primary, members)
            };
            let headed = bytes(headed, 4);
            let sha1 = crate::testsupport::sha1_of(&headed[16..]);
            let mut headed = w.stage.entry(0, &[("Head.nes", &headed)]);
            headed.members[0].sha1 = sha1;
            let small = w.stage.entry(0, &[("Small.nes", b"small")]);
            let ids = ok(&w.run(&[discs, headed, small]).unwrap());
            let of =
                |(id, dir): (&String, &str)| (id.clone(), files(&w.path(&format!("{dir}/{id}"))));
            let games = [
                (&ids[0], "needs-system"),
                (&ids[1], "nes"),
                (&ids[2], "nes"),
            ]
            .map(of);
            let mut b = Bench {
                w,
                drives: Drives::new(),
                control: Arc::default(),
                limits: Limits {
                    poll: Duration::from_millis(1),
                    ..Limits::SERVICE
                },
                games: games.into(),
                discs: ids[0].clone(),
                headed: ids[1].clone(),
                small: ids[2].clone(),
                players: Files::new(),
            };
            b.drives.free.set(Some(u64::MAX));
            for (place, folder, _, mount) in DRIVES {
                b.drives.mount(folder, mount, &marker_text(place), &[]);
            }
            for rel in [
                "roms/Mine.nes".to_owned(),
                "RuyaOS/ROMs/nes/readme.txt".to_owned(),
                format!("{HOME}/nes/{}/Theirs.nes", id(90)),
                format!("{HOME}/nes/.{}/Theirs.nes", id(91)),
            ] {
                b.players.insert(rel, b"the player's".to_vec());
            }
            for (_, folder, _, _) in DRIVES {
                for (rel, bytes) in &b.players {
                    write(&b.drives.dir.path().join(folder).join(rel), bytes);
                }
            }
            b.edit_index(|doc| {
                let place = |(id, name, uuid, _): (&str, &str, &str, u64)| {
                    serde_json::json!({"id": id, "name": name, "fs_uuid": uuid})
                };
                doc["locations"] = DRIVES.map(place).to_vec().into();
            });
            b.attach();
            b
        }

        /// The same with every game at `place`.
        fn at(place: Option<&str>) -> Bench {
            let mut b = Bench::new();
            b.put(&strs(&b.all()), place);
            b
        }

        /// [`Bench::at`] with less to copy, for the tests that make one for every step: the set is one disc of
        /// three files, the second of them of two reads.
        fn small_at(place: Option<&str>) -> Bench {
            let track = bytes(256 * 1024 + 10, 1);
            let disc: [(&str, &[u8]); 3] =
                [("D1.cue", b"one"), ("D1.bin", &track), ("D2.bin", b"two")];
            let mut b = Bench::with((1, 1, &disc), 1024 + 16);
            b.put(&strs(&b.all()), place);
            b
        }

        /// The service starts with the index `edit` makes, and the drives are attached.
        fn edit_index(&mut self, edit: impl FnOnce(&mut serde_json::Value)) {
            self.w.edit_index(edit);
            self.attach();
        }

        /// The games `ids`, which are in the internal collection, are at `place`.
        fn put(&mut self, ids: &[&str], place: Option<&str>) {
            let Some(place) = place else { return };
            for id in ids {
                for (name, bytes) in &self.games[*id] {
                    write(&self.folder(id, Some(place)).join(name), bytes);
                }
                std::fs::remove_dir_all(self.folder(id, None)).unwrap();
            }
            self.edit_index(|doc| {
                for e in doc["entries"].as_array_mut().unwrap() {
                    if ids.iter().any(|id| e["id"] == *id) {
                        e["location"] = place.into();
                    }
                }
            });
        }

        fn root(&self, place: Option<&str>) -> PathBuf {
            place.map_or(self.w.path(""), |place| self.drives.home(home_of(place)))
        }

        /// The folder of the game `id` at `place`.
        fn folder(&self, id: &str, place: Option<&str>) -> PathBuf {
            let dir = if id == self.discs {
                "needs-system"
            } else {
                "nes"
            };
            self.root(place).join(dir).join(id)
        }

        fn listed(&self) -> Vec<crate::volume::Volume> {
            let mounts = self.drives.mounts.borrow();
            let there = DRIVES.iter().filter(|d| mounts.contains_key(d.1));
            there
                .map(|d| volume(&format!("v-{}", d.1), d.2, d.1))
                .collect()
        }

        /// The mounted drives are listed and looked at as `locations::run` does it, until no look is due.
        pub(crate) fn attach(&mut self) {
            self.drives.on_open(|_, _| ());
            see(&self.w.collection, &self.listed());
            let w = &mut self.w;
            for _ in 0..4 {
                let is_left = pending::settle_left(&w.collection, &mut w.fs, &mut w.store);
                if !look(&w.collection, &self.drives, &mut w.store, &|_| ()) && !is_left {
                    return;
                }
            }
            panic!("a look is due for ever");
        }

        /// Move the games `ids` to `target`; `meanwhile` is called at everything the move tells, with its
        /// number (1: the first).
        fn run_with(
            &mut self,
            ids: &[&str],
            target: Option<&str>,
            meanwhile: &dyn Fn(&Meanwhile<'_>, usize, &Told),
        ) -> (Ended, Vec<Told>) {
            let entries: Vec<Entry> = {
                let c = self.w.collection.read().unwrap();
                let index = c.index().unwrap();
                ids.iter()
                    .map(|id| index.get(id).unwrap().clone())
                    .collect()
            };
            let listed = self.listed();
            let told = RefCell::new(Vec::new());
            let w = &mut self.w;
            let shared = Arc::clone(&w.collection);
            let with = Meanwhile {
                shared: &shared,
                drives: &self.drives,
                art: &w.art,
                control: &self.control,
                collection: w.coll.path(),
                state: w.state.path(),
                listed,
            };
            let free = w.free;
            let ended = relocate(
                Move {
                    shared: &shared,
                    fs: &mut w.fs,
                    drives: &self.drives,
                    store: &mut w.store,
                    control: &self.control,
                    free_bytes: &|| Ok(free),
                    tell: &|t| {
                        told.borrow_mut().push(t.clone());
                        let n = told.borrow().len();
                        meanwhile(&with, n, &t);
                    },
                    limits: self.limits,
                },
                entries,
                target,
            );
            (ended, told.into_inner())
        }

        fn run(&mut self, ids: &[&str], target: Option<&str>) -> (Ended, Vec<Told>) {
            self.run_with(ids, target, &|_, _, _| ())
        }

        /// Every game there is.
        fn all(&self) -> Vec<String> {
            self.games.keys().cloned().collect()
        }

        /// The console and both drives hold every game once, whole, where the index has it, and nothing else but
        /// the player's files, not even an empty folder of a set; the plan is empty, memory and file agree
        /// and every game can be opened. Where each game is.
        pub(crate) fn whole(&self, what: &str) -> BTreeMap<String, Option<String>> {
            let index = self.w.reread();
            assert_eq!(index.len(), self.games.len(), "{what}: a game is lost");
            for place in [None, STICK, STICK2] {
                let root = self.root(place);
                let mut want = Files::new();
                let mut sets: BTreeSet<PathBuf> = BTreeSet::new();
                for e in index.all().iter().filter(|e| e.place() == place) {
                    let set = Path::new(layout::folder_of(&e.system)).join(&e.id);
                    for (name, bytes) in &self.games[&e.id] {
                        want.insert(
                            format!("{}/{}/{name}", layout::folder_of(&e.system), e.id),
                            bytes.clone(),
                        );
                    }
                    sets.insert(set);
                }
                if let Some(place) = place {
                    want.insert(
                        crate::locations::MARKER.to_owned(),
                        marker_text(place).into_bytes(),
                    );
                    for (rel, bytes) in &self.players {
                        if let Some(rel) = rel.strip_prefix(&format!("{HOME}/")) {
                            want.insert(rel.to_owned(), bytes.clone());
                        }
                    }
                    sets.insert(Path::new("nes").join(id(90)));
                    sets.insert(Path::new("nes").join(format!(".{}", id(91))));
                }
                assert!(files(&root) == want, "{what}: {place:?} has other files");
                assert_eq!(folders(&root), sets, "{what}: {place:?}");
            }
            assert!(
                self.w.pending().is_empty(),
                "{what}: the plan was not ended"
            );
            let c = self.w.collection.read().unwrap();
            assert_eq!(c.index().unwrap(), &index, "{what}: memory and file differ");
            let entries = index.all().iter();
            entries
                .map(|e| {
                    assert_eq!(c.reach(e), Reach::Here, "{what}");
                    (e.id.clone(), e.place().map(str::to_owned))
                })
                .collect()
        }

        /// [`Self::whole`], with the games `ids` at `place` and the others in the console.
        fn are_at(&self, ids: &[&str], place: Option<&str>, what: &str) {
            for (id, at) in self.whole(what) {
                let want = place.filter(|_| ids.contains(&id.as_str()));
                assert_eq!(at.as_deref(), want, "{what}: {id}");
            }
        }

        /// By the index file every game has a whole copy where it is listed: what must hold at any moment.
        fn listed_whole(&self, what: &str) {
            for e in self.w.reread().all() {
                assert!(
                    files(&self.folder(&e.id, e.place())) == self.games[&e.id],
                    "{what}: {} is listed and not whole",
                    e.id
                );
            }
        }
    }

    /// The set folders (`<system>/<name>`) below `root`.
    fn folders(root: &Path) -> BTreeSet<PathBuf> {
        let below = |dir: &Path| -> Vec<PathBuf> {
            let all = std::fs::read_dir(dir).unwrap().map(|e| e.unwrap().path());
            all.filter(|p| p.is_dir()).collect()
        };
        let sets = below(root).into_iter().flat_map(|system| below(&system));
        sets.map(|set| set.strip_prefix(root).unwrap().to_owned())
            .collect()
    }

    fn strs(ids: &[String]) -> Vec<&str> {
        ids.iter().map(String::as_str).collect()
    }

    /// Why each game was refused, in order.
    fn refused(told: &[Told]) -> Vec<(String, &'static str, String)> {
        told.iter()
            .filter_map(|t| match t {
                Told::Refused {
                    id,
                    problem,
                    member,
                    ..
                } => Some((id.clone(), problem.code(), member.clone())),
                _ => None,
            })
            .collect()
    }

    fn moved(told: &[Told]) -> Vec<Vec<String>> {
        told.iter()
            .filter_map(|t| match t {
                Told::Moved { ids, .. } => Some(ids.clone()),
                _ => None,
            })
            .collect()
    }

    fn is_bytes(t: &Told) -> bool {
        matches!(t, Told::Bytes(_))
    }

    /// The codes are ours or mean what the mover's of the name means, and each has a reason a list knows.
    #[test]
    fn every_problem_has_one_meaning_and_a_reason_of_the_list() {
        use crate::refusals::ProblemCode;
        for p in Problem::ALL {
            let code = ProblemCode::of(p.code()).unwrap();
            assert_eq!(code.reason(), p.reason(), "{}", p.code());
            assert!(ruya_romimport_wire::problem::REASONS.contains(&p.reason()));
        }
    }

    /// Whole there and back, and from one drive to the other: the files, the title, the hashes, what is told, and
    /// one signal's worth of ids for the batch.
    #[test]
    fn every_game_moves_whole_there_and_back() {
        let mut b = Bench::new();
        let before = b.w.reread();
        assert_eq!(before.get(&b.discs).unwrap().discs(), 3);
        assert_eq!(before.get(&b.headed).unwrap().header(), 16);
        let all = b.all();
        let all = strs(&all);
        for target in [STICK, STICK2, None] {
            let (ended, told) = b.run(&all, target);
            assert_eq!(ended, Ended::Done, "{target:?}");
            b.are_at(&all, target, "moved");
            assert_eq!(moved(&told).len(), 1);
            let bytes: u64 = before.all().iter().map(Entry::bytes).sum();
            let said = told.iter().map(|t| match t {
                Told::Bytes(n) => *n,
                _ => 0,
            });
            assert_eq!(said.sum::<u64>(), 2 * bytes);
            assert!(matches!(told.last(), Some(Told::Moved { bytes: n, .. }) if *n == bytes));
            assert!(b.w.collection.try_placing().is_ok() && b.w.collection.try_job().is_ok());
        }
        assert_eq!(b.w.reread(), before, "nothing but the place ever changed");
        // There already: nothing to do.
        assert_eq!(b.run(&all, None), (Ended::Done, vec![]));
    }

    /// Where the process dies.
    #[derive(Debug, Clone, Copy)]
    enum Kill {
        /// At the n-th thing that is told, which the reads of the copy and the read-back are.
        Told(usize),
        /// Before the n-th open of a drive, which is before each step on it.
        Open(usize),
        /// Before the n-th write of the plan.
        Plan(usize),
        Index,
        Indexed,
        /// The internal collection's steps: a file made, a set put in its place, one removed, a flush.
        Create(usize),
        Place(usize),
        Placed(usize),
        Remove(usize),
        Flush,
    }

    /// Every step of a move of two games from `from` to `to`, by a run that ends.
    fn kills(from: Option<&str>, to: Option<&str>) -> Vec<Kill> {
        let mut b = Bench::small_at(from);
        let (one, two) = (b.discs.clone(), b.headed.clone());
        let plans = b.w.store.pending_writes.len();
        b.drives.on_open(|_, _| ());
        let (ended, told) = b.run(&[&one, &two], to);
        assert_eq!(ended, Ended::Done);
        let plans = b.w.store.pending_writes.len() - plans;
        let mut kills: Vec<Kill> = (1..=told.len()).map(Kill::Told).collect();
        kills.extend((1..=b.drives.opens.get()).map(Kill::Open));
        kills.extend((1..=plans).map(Kill::Plan));
        kills.extend([Kill::Index, Kill::Indexed]);
        if from.is_none() || to.is_none() {
            kills.push(Kill::Flush);
        }
        if from.is_none() {
            kills.extend([1, 2, 3, 4].map(Kill::Remove));
        }
        if to.is_none() {
            // Three files and one.
            kills.extend((1..=4).map(Kill::Create));
            kills.extend([1, 2].map(Kill::Place));
            kills.extend([1, 2].map(Kill::Placed));
        }
        kills
    }

    /// Tests 1 and 3 of the ticket: the process dies at every step of a move, inside a file and between two files
    /// of a set included. The service starts and the drive is attached, or the drive is looked at first, by
    /// the service that goes on without that thread: one whole listed copy of each game, nothing planned and
    /// no folder left.
    fn dies_at_every_step(from: Option<&str>, to: Option<&str>) {
        let mut ends = [0, 0];
        for kill in kills(from, to) {
            for looked_at_first in [false, true] {
                let what = format!("{kill:?}, looked at first: {looked_at_first}");
                let mut b = Bench::small_at(from);
                let (one, two) = (b.discs.clone(), b.headed.clone());
                let mut at_told = 0;
                match kill {
                    Kill::Told(n) => at_told = n,
                    Kill::Open(at) => b
                        .drives
                        .on_open(move |_, n| assert!(n != at, "the process dies")),
                    Kill::Plan(n) => b.w.store.die_at_next_pending_write(n),
                    Kill::Index => b.w.store.index_dies = true,
                    Kill::Indexed => b.w.store.index_dies_after = true,
                    Kill::Create(n) => b.w.fs.die_at_next_create(n),
                    Kill::Place(n) => b.w.fs.die_before_move = Some(n),
                    Kill::Placed(n) => b.w.fs.die_after_move = Some(n),
                    Kill::Remove(n) => b.w.fs.die_at_next_remove(n),
                    Kill::Flush => b.w.fs.die_at_flush = true,
                }
                crashed(|| {
                    b.run_with(&[&one, &two], to, &|_, n, _| {
                        assert!(n != at_told, "the process dies");
                    });
                });
                b.listed_whole(&what);
                if looked_at_first {
                    b.w.store.pending_dies_at = None;
                    b.attach();
                    b.listed_whole(&what);
                }
                b.w.restart();
                b.listed_whole(&what);
                b.attach();
                let places = b.whole(&what);
                assert_eq!(places[&one], places[&two], "{what}: one write of the index");
                ends[usize::from(places[&one].as_deref() == to)] += 1;
            }
        }
        assert!(ends[0] > 20 && ends[1] > 4, "{ends:?}");
    }

    #[test]
    fn a_move_to_a_drive_can_die_at_any_step() {
        dies_at_every_step(None, STICK);
    }

    #[test]
    fn a_move_from_a_drive_can_die_at_any_step() {
        dies_at_every_step(STICK, None);
    }

    #[test]
    fn a_move_between_drives_can_die_at_any_step() {
        dies_at_every_step(STICK, STICK2);
    }

    /// Test 2: the drive is pulled at each of those steps, and comes back as another mount. The job says that it
    /// lost it unless the games had moved, and everything is whole after the attach, with no start between.
    #[test]
    fn a_drive_pulled_at_any_step_leaves_whole_games() {
        for (from, to) in [
            (None, STICK),
            (STICK, None),
            (STICK, STICK2),
            (STICK2, STICK),
        ] {
            let mut ends = [0, 0];
            for kill in kills(from, to) {
                if !matches!(kill, Kill::Told(_) | Kill::Open(_)) {
                    continue;
                }
                let what = format!("{from:?} to {to:?}, pulled at {kill:?}");
                let mut b = Bench::small_at(from);
                let (one, two) = (b.discs.clone(), b.headed.clone());
                let mut at_told = 0;
                match kill {
                    Kill::Told(n) => at_told = n,
                    Kill::Open(at) => b.drives.on_open(move |drives, n| {
                        if n == at {
                            drives.mounts.borrow_mut().remove("STICK");
                        }
                    }),
                    _ => {}
                }
                let (ended, _) = b.run_with(&[&one, &two], to, &|with, n, _| {
                    if n == at_told {
                        with.drives.mounts.borrow_mut().remove("STICK");
                    }
                });
                b.listed_whole(&what);
                b.drives.mounts.borrow_mut().insert("STICK".into(), 17);
                b.attach();
                let places = b.whole(&what);
                // A source that is lost between the two takes the second one with it.
                let is_moved = [&one, &two].iter().all(|id| places[*id].as_deref() == to);
                let want = match is_moved {
                    true => Ended::Done,
                    false => Ended::Failed("drive-gone"),
                };
                assert_eq!(ended, want, "{what}");
                ends[usize::from(is_moved)] += 1;
            }
            assert!(ends[0] > 10 && ends[1] > 0, "{ends:?}");
        }
    }

    /// Test 3: the removal of the source was cut inside a set.
    #[test]
    fn a_source_that_is_half_removed_goes() {
        for (from, to) in [(None, STICK), (STICK, None)] {
            let mut b = Bench::at(from);
            let discs = b.discs.clone();
            b.w.store.index_dies_after = true;
            crashed(|| drop(b.run(&[&discs], to)));
            let source = b.folder(&discs, from);
            std::fs::remove_file(source.join("D1.cue")).unwrap();
            b.w.restart();
            b.attach();
            assert_eq!(b.whole("half")[&discs].as_deref(), to);
            assert!(!source.exists());
        }
    }

    /// The same, but the drive was at a PC before it came back, and an emulator there wrote a save beside the
    /// game: the folder is the player's now.
    #[test]
    fn a_save_that_came_into_a_left_source_stays() {
        let mut b = Bench::at(STICK);
        let (small, headed) = (b.small.clone(), b.headed.clone());
        b.w.store.index_dies_after = true;
        crashed(|| drop(b.run(&[&small, &headed], None)));
        let saved = b.folder(&small, STICK).join("Small.sav");
        std::fs::write(&saved, b"hours").unwrap();
        let litter = b.folder(&headed, STICK).join("._Head.nes");
        std::fs::write(litter, b"").unwrap();
        b.w.restart();
        b.attach();
        assert_eq!(std::fs::read(&saved).unwrap(), b"hours");
        assert!(
            !b.folder(&headed, STICK).exists(),
            "nothing of the player's"
        );
        assert!(b.w.pending().is_empty());
        std::fs::remove_dir_all(saved.parent().unwrap()).unwrap();
        b.whole("but for that folder");
    }

    /// Test 5: the plan names a game's internal folder, and the index has the game on a drive: the start removes
    /// the folder. In the internal collection, under the folder's system, it stays; under another one
    /// it is a stray.
    #[test]
    fn the_start_keeps_a_folder_only_where_the_index_has_the_game() {
        let mut b = Bench::at(STICK);
        let small = b.small.clone();
        let inside = b.folder(&small, None);
        let plan = |dir: &str, from: Option<&str>| PendingSet {
            dir: dir.into(),
            id: b.small.clone(),
            from: from.map(str::to_owned),
            location: None,
        };
        let (removed, filed) = (plan("nes", None), plan("nes", Some("psx")));
        let stray = plan("psx", None);
        for left in [removed.clone(), filed] {
            write(&inside.join("Small.nes"), b"small");
            let text = pending::pending_text(&[left]);
            b.w.store.write_pending(&text).unwrap();
            let swept = b.w.restart();
            assert_eq!((swept.unlisted, swept.kept), (1, false));
            assert!(!inside.exists());
            b.attach();
            b.whole("swept");
        }
        let mut b = Bench::new();
        let other = b.w.path(&format!("psx/{small}/Small.nes"));
        write(&other, b"small");
        let text = pending::pending_text(&[removed, stray]);
        b.w.store.write_pending(&text).unwrap();
        b.w.restart();
        assert!(!other.exists());
        std::fs::remove_dir(b.w.path("psx")).unwrap();
        b.attach();
        b.whole("inside");
    }

    /// Test 6: the drive is listed again and looked at, at every moment of the copy and of the read-back: the copy is
    /// left alone, on the drive and in the console.
    #[test]
    fn a_look_during_a_copy_leaves_it_alone() {
        for (from, to) in [(None, STICK), (STICK, None)] {
            let all = {
                let mut b = Bench::small_at(from);
                let (discs, headed) = (b.discs.clone(), b.headed.clone());
                b.run(&[&discs, &headed], to).1.len()
            };
            for at in 1..all {
                let what = format!("to {to:?}, looked at {at}");
                let mut b = Bench::small_at(from);
                let (discs, headed) = (b.discs.clone(), b.headed.clone());
                let (ended, told) = b.run_with(&[&discs, &headed], to, &|with, n, _| {
                    if n == at {
                        assert!(!with.look(), "no other look is due");
                    }
                });
                assert_eq!((ended, refused(&told)), (Ended::Done, vec![]), "{what}");
                let places = b.whole(&what);
                for id in [&discs, &headed] {
                    assert_eq!(places[id].as_deref(), to, "{what}");
                }
            }
        }
    }

    /// Test 7: a game that is deleted, or filed under another system, while it is copied is refused as changed and
    /// its copy goes; a title and a match that came meanwhile move with it. At every moment of the copy,
    /// both ways.
    #[test]
    fn a_change_during_a_copy_is_seen() {
        for (from, to) in [(None, STICK), (STICK, None)] {
            for at in 1..=4 {
                let what = format!("from {from:?}, at {at}");
                // Windows renames no folder with an open file in it: there only once the source is closed.
                let at_closed = if cfg!(windows) { at.max(3) } else { at };
                let mut b = Bench::at(from);
                let headed = b.headed.clone();
                let (ended, told) = b.run_with(&[&headed], to, &|with, n, _| {
                    if n == at_closed {
                        assert_eq!(with.delete(&headed), Ok(vec![headed.clone()]));
                    }
                });
                assert_eq!(ended, Ended::Done, "{what}");
                let why = (headed.clone(), "changed", String::new());
                assert_eq!(refused(&told), std::slice::from_ref(&why), "{what}");
                b.games.remove(&headed);
                b.attach();
                b.whole(&what);

                let mut b = Bench::at(from);
                let (ended, told) = b.run_with(&[&headed], to, &|with, n, _| {
                    if n == at_closed {
                        assert_eq!(with.file(&headed, "psx"), std::slice::from_ref(&headed));
                    }
                });
                assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]), "{what}");
                b.attach();
                b.whole(&what);
                assert_eq!(b.w.reread().get(&headed).unwrap().system, "psx");

                // One without a header has the same files under the other system.
                let mut b = Bench::at(from);
                let small = b.small.clone();
                let (_, told) = b.run_with(&[&headed, &small], to, &|with, n, _| {
                    if n == at {
                        assert_eq!(with.file(&small, "psx"), std::slice::from_ref(&small));
                    }
                });
                let why = (small.clone(), "changed", String::new());
                assert_eq!(refused(&told), [why], "{what}");
                b.attach();
                assert_eq!(b.whole(&what)[&headed].as_deref(), to);

                let mut b = Bench::at(from);
                let known = row(b"the dump", "A row's title", "Europe");
                let small = b.small.clone();
                let (ended, told) = b.run_with(&[&headed, &small], to, &|with, n, _| {
                    if n != at {
                        return;
                    }
                    let (tables, mut store) = (Tables::in_state(with.state), with.store());
                    let fix = Fix::new("title", "The player's").unwrap();
                    let fixed =
                        fix_match(with.shared, &tables, with.art, &mut store, &headed, &fix);
                    assert_eq!(fixed, Ok(true));
                    // As the identification does it (`ident.rs`).
                    let _job = with.shared.job().unwrap();
                    let entry = {
                        let c = with.shared.read().unwrap();
                        let entry = c.index().unwrap().get(&small).unwrap().clone();
                        entry.matched(&known, c.systems_file()).unwrap()
                    };
                    let change = Change {
                        replaced: vec![entry],
                        ..Change::default()
                    };
                    let written = with.shared.write(change, &mut store);
                    assert_eq!(written, IndexWrite::Written);
                });
                assert_eq!((ended, refused(&told)), (Ended::Done, vec![]), "{what}");
                let places = b.whole(&what);
                assert_eq!(places[&headed].as_deref(), to);
                assert_eq!(places[&small].as_deref(), to);
                let index = b.w.reread();
                let title = |id: &str| index.get(id).unwrap().title.clone();
                assert_eq!(title(&headed), "The player's");
                assert_eq!(title(&small), "A row's title");
                assert_eq!(index.get(&small).unwrap().match_id(), known.sha1);
            }
        }
    }

    /// RUY-2307: a game that is opened while the games are copied, both ways, stays whole where it is and the job goes
    /// on. One that is opened when the index is written is `Busy`, and right after that has its new place.
    #[test]
    fn a_game_that_is_opened_meanwhile_stays() {
        let holder = || Holder::new(":1.5", "one").unwrap();
        for (from, to) in [(None, STICK), (STICK, None), (STICK, STICK2)] {
            let mut b = Bench::at(from);
            let (headed, small) = (b.headed.clone(), b.small.clone());
            let shared = Arc::clone(&b.w.collection);
            let open = {
                let shared = Arc::clone(&shared);
                move |id: &str| {
                    let opened = shared.open_entry(&Paths, id, Some(&holder()));
                    opened.map(|members| members[0].1.clone())
                }
            };
            let heard = Arc::new(std::sync::Mutex::new(Vec::new()));
            b.w.store.at_index_write = Some(Box::new({
                let (open, heard, ids) = (
                    open.clone(),
                    Arc::clone(&heard),
                    [headed.clone(), small.clone()],
                );
                move || heard.lock().unwrap().push(ids.clone().map(|id| open(&id)))
            }));
            let at = |place: Option<&str>| match place {
                None => "the console",
                Some(place) => home_of(place),
            };
            let (ended, told) = b.run_with(&[&headed, &small], to, &|_, n, _| {
                if n == 1 {
                    assert_eq!(open(&headed).as_deref(), Ok(at(from)));
                }
            });
            assert_eq!(ended, Ended::Done);
            assert_eq!(refused(&told), [(headed.clone(), "in-use", String::new())]);
            assert_eq!(moved(&told).concat(), std::slice::from_ref(&small));
            let writes = heard.lock().unwrap().clone();
            assert_eq!(writes, [[Ok(at(from).to_owned()), Err(Status::Busy)]]);
            assert_eq!(open(&small).as_deref(), Ok(at(to)), "it is written");
            b.w.store.at_index_write = None;
            let places = b.whole("one was open");
            assert_eq!(places[&headed].as_deref(), from);
            assert_eq!(places[&small].as_deref(), to);
            // It moves once it is closed.
            shared.set_held(holder(), vec![]).unwrap();
            assert_eq!(refused(&b.run(&[&headed], to).1), []);
            assert_eq!(b.whole("closed")[&headed].as_deref(), to);
        }
    }

    /// Opens nothing: the fd is where the set is.
    struct Paths;

    impl crate::locations::Doors for Paths {
        type Fd = String;
        fn inside(&self, paths: &[PathBuf]) -> Result<Vec<String>, String> {
            Ok(vec!["the console".to_owned(); paths.len()])
        }
        fn on_drive(
            &self,
            at: &crate::locations::Mounted,
            members: &[ruya_fd_door::open::Below],
        ) -> Result<Vec<String>, crate::locations::DriveFault> {
            Ok(vec![at.folder.clone(); members.len()])
        }
    }

    /// Test 8: while a set is copied to a drive or from it, a game of that drive can be deleted, and every lock is
    /// free.
    #[test]
    fn another_change_on_the_drive_goes_on_during_a_copy() {
        for (from, to) in [(None, STICK), (STICK, None)] {
            let mut b = Bench::at(from);
            let (headed, small) = (b.headed.clone(), b.small.clone());
            if from.is_none() {
                b.put(&[&small], STICK);
            }
            let (ended, told) = b.run_with(&[&headed], to, &|with, n, t| {
                if is_bytes(t) {
                    assert!(with.shared.try_placing().is_ok() && with.shared.try_job().is_ok());
                }
                if n == 1 {
                    // Not the folder that is read, so on Windows too.
                    assert_eq!(with.delete(&small), Ok(vec![small.clone()]));
                }
            });
            assert_eq!((ended, refused(&told)), (Ended::Done, vec![]));
            b.games.remove(&small);
            assert_eq!(b.whole("deleted meanwhile")[&headed].as_deref(), to);
        }
    }

    /// Test 9: a set that has no room is refused before anything of it is written, by whole clusters and a
    /// folder's, and with the reserve in the console, and a smaller one goes on.
    #[test]
    fn a_set_without_room_is_refused_and_a_smaller_one_moves() {
        let mut b = Bench::new();
        let (discs, small) = (b.discs.clone(), b.small.clone());
        // Six files of one cluster, one of 74, five for the names of the seven, and one for the system's folder.
        let need = (6 + 74 + 5 + 1) * BLOCK;
        let no_space = |id: &str| (id.to_owned(), "no-space", String::new());
        b.drives.free.set(Some(need - 1));
        let (ended, told) = b.run(&[&discs, &small], STICK);
        assert_eq!(
            (ended, refused(&told)),
            (Ended::Done, vec![no_space(&discs)])
        );
        b.are_at(&[&small], STICK, "the small one");
        b.drives.free.set(Some(need));
        assert_eq!(refused(&b.run(&[&discs], STICK).1), []);

        // The console's blocks are as large as that drive's clusters.
        assert_eq!(room::CONSOLE.block, BLOCK);
        b.w.free = need + ruya_ids::ROM_RESERVE_BYTES - 1;
        let (ended, told) = b.run(&[&discs, &small], None);
        assert_eq!(
            (ended, refused(&told)),
            (Ended::Done, vec![no_space(&discs)])
        );
        b.are_at(&[&discs], STICK, "the small one is back");
        b.w.free += 1;
        assert_eq!(refused(&b.run(&[&discs], None).1), []);
        b.are_at(&[], None, "both are back");
    }

    /// Test 9: the target is full in the middle of a set: its hidden folder goes at once, and a smaller set
    /// moves.
    #[test]
    fn a_target_that_is_full_during_a_copy_refuses_that_set() {
        let mut b = Bench::at(STICK);
        let (discs, small) = (b.discs.clone(), b.small.clone());
        b.w.fs.fail_at_next_create(3, io::ErrorKind::StorageFull);
        let (ended, told) = b.run(&[&discs, &small], None);
        let why = (discs.clone(), "no-space", "D1.bin".to_owned());
        assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]));
        assert_eq!(b.whole("full")[&small], None);
    }

    /// Test 9: the names a drive cannot have, or that Windows cannot open on it; the console's own files keep
    /// theirs.
    #[test]
    fn a_name_that_cannot_be_on_a_drive_is_refused() {
        for bad in [
            "a\"b.nes",
            "a*.nes",
            "a:b.nes",
            "a<b.nes",
            "a>b.nes",
            "What?.nes",
            "a|b.nes",
            "Game.",
            "Game ",
            "CON",
            "con.nes",
            "Aux.tar.gz",
            "NUL .nes",
            "PRN.bin",
            "COM1.cue",
            "lpt9",
            "COM\u{b9}.bin",
            "CONIN$",
        ] {
            assert!(!is_drive_name(bad), "{bad:?}");
        }
        for good in [
            "Game.nes",
            "Console.nes",
            "COM.nes",
            "COM10.nes",
            "LPT.bin",
            "a.con",
            "Pok\u{e9}mon (E) [!].gb",
            "\u{30de}.sfc",
            "Auxiliary.bin",
        ] {
            assert!(is_drive_name(good), "{good:?}");
        }
        let b = Bench::new();
        let entry = |names: [&str; 2]| {
            let mut entry = b.w.reread().get(&b.discs).unwrap().clone();
            entry.members.truncate(2);
            for (m, name) in entry.members.iter_mut().zip(names) {
                m.name = name.to_owned();
            }
            entry
        };
        let disk = |largest_file| Disk {
            block: BLOCK,
            largest_file,
        };
        let of = |entry: &Entry, largest| match fits(entry, disk(largest)) {
            Err(Fault::Set(problem, member)) => Some((problem, member)),
            _ => None,
        };
        let name = |name: &str| Some((Problem::NameNotAllowed, name.to_owned()));
        assert_eq!(of(&entry(["a.cue", "b.bin"]), u64::MAX), None);
        assert_eq!(of(&entry(["a.cue", "b?.bin"]), u64::MAX), name("b?.bin"));
        assert_eq!(
            of(&entry(["\u{c9}.bin", "\u{e9}.BIN"]), u64::MAX),
            name("\u{e9}.BIN")
        );
        let mut large = entry(["a.cue", "b.bin"]);
        large.members[1].size = u64::from(u32::MAX);
        let fat = crate::volume::largest_file(0x4D44);
        assert_eq!(of(&large, fat), None);
        large.members[1].size += 1;
        assert_eq!(of(&large, fat), Some((Problem::TooBig, "b.bin".into())));
        for magic in [0x2011_BAB0, crate::volume::FUSE_MAGIC] {
            assert_eq!(of(&large, crate::volume::largest_file(magic)), None);
        }
    }

    /// Test 9, through the engine: a file that is too large for the drive's file system is refused before it is
    /// copied, and the names on the drive are the set's own: one that is taken when it is made, and one that
    /// the drive has besides, refuse the set.
    #[test]
    fn a_set_the_drive_does_not_take_as_it_is_stays() {
        let mut b = Bench::new();
        let (discs, small) = (b.discs.clone(), b.small.clone());
        b.drives.largest_file.set(299_999);
        let (ended, told) = b.run(&[&discs, &small], STICK);
        let why = (discs.clone(), "too-big", "D1.bin".to_owned());
        assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]));
        assert_eq!(
            told.iter().filter(|t| is_bytes(t)).count(),
            2,
            "the small one"
        );
        b.are_at(&[&small], STICK, "too big");

        for (name, member) in [("D1.cue", "D1.cue"), ("D1.cu_", "")] {
            let mut b = Bench::new();
            let hidden = b.root(STICK).join(format!("needs-system/.{discs}"));
            let (ended, told) = b.run_with(&[&discs], STICK, &|_, n, _| {
                if n == 1 {
                    std::fs::write(hidden.join(name), b"").unwrap();
                }
            });
            let why = (discs.clone(), "name-not-allowed", member.to_owned());
            assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]), "{name}");
            b.are_at(&[], None, name);
        }
    }

    /// Test 10: nothing moves to or from a drive that nothing can be written to; one that becomes so in the middle
    /// of the copy ends the job.
    #[test]
    fn a_read_only_drive_neither_gives_nor_takes() {
        let read_only = Ended::Failed("drive-read-only");
        let mut b = Bench::at(STICK);
        let small = b.small.clone();
        b.drives.read_only.set(true);
        assert_eq!(b.run(&[&small], STICK2), (read_only, vec![]));
        let (ended, told) = b.run(&[&small], None);
        let why = (small.clone(), "drive-read-only", String::new());
        assert_eq!((ended, refused(&told)), (read_only, vec![why]));
        b.drives.read_only.set(false);
        assert_eq!(b.whole("read-only")[&small].as_deref(), STICK);

        let bytes = {
            let mut b = Bench::new();
            let headed = b.headed.clone();
            b.run(&[&headed], STICK).1.len() - 1
        };
        for (from, to) in [(None, STICK), (STICK, None)] {
            for at in 1..=bytes {
                let what = format!("from {from:?}, at {at}");
                let mut b = Bench::at(from);
                let headed = b.headed.clone();
                let (ended, _) = b.run_with(&[&headed], to, &|with, n, _| {
                    if n == at {
                        with.drives.read_only.set(true);
                    }
                });
                assert_eq!(ended, read_only, "{what}");
                b.listed_whole(&what);
                b.drives.read_only.set(false);
                b.attach();
                assert_eq!(b.whole(&what)[&headed].as_deref(), from, "{what}");
            }
        }
    }

    /// Test 11: a source that does not hold what the index says, or holds more, is refused and left as it is; what
    /// macOS and Windows leave is no reason.
    #[test]
    fn a_source_that_is_not_the_set_stays() {
        type Spoil = fn(&Path);
        let cases: [(&str, Spoil, &str); 7] = [
            (
                "a changed byte",
                |set| {
                    let mut now = std::fs::read(set.join("D1.bin")).unwrap();
                    now[299_999] ^= 1;
                    std::fs::write(set.join("D1.bin"), now).unwrap();
                },
                "D1.bin",
            ),
            (
                "a longer file",
                |set| {
                    let mut now = std::fs::read(set.join("D2.cue")).unwrap();
                    now.push(0);
                    std::fs::write(set.join("D2.cue"), now).unwrap();
                },
                "D2.cue",
            ),
            (
                "a missing file",
                |set| std::fs::remove_file(set.join("D3.bin")).unwrap(),
                "D3.bin",
            ),
            (
                "a folder for a file",
                |set| {
                    std::fs::remove_file(set.join("D3.bin")).unwrap();
                    std::fs::create_dir(set.join("D3.bin")).unwrap();
                },
                "",
            ),
            (
                "a save",
                |set| std::fs::write(set.join("D1.sav"), b"hours").unwrap(),
                "",
            ),
            (
                "a folder",
                |set| write(&set.join("states/1.state"), b"hours"),
                "",
            ),
            (
                "a folder with a hidden name",
                |set| write(&set.join("._x/1.state"), b"hours"),
                "",
            ),
        ];
        for (from, to) in [(None, STICK), (STICK, None)] {
            for (what, spoil, member) in &cases {
                let mut b = Bench::at(from);
                let (discs, small) = (b.discs.clone(), b.small.clone());
                let set = b.folder(&discs, from);
                spoil(&set);
                let before = files(&set);
                let (ended, told) = b.run(&[&discs, &small], to);
                let why = (discs.clone(), "source-changed", (*member).to_owned());
                assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]), "{what}");
                assert!(files(&set) == before, "{what}");
                b.games.insert(discs.clone(), before);
                let places = b.w.reread();
                assert_eq!(places.get(&discs).unwrap().place(), from, "{what}");
                assert_eq!(places.get(&small).unwrap().place(), to, "{what}");
                assert!(!b.folder(&discs, to).exists() && b.w.pending().is_empty());
            }
            let mut b = Bench::at(from);
            let small = b.small.clone();
            for litter in ["._Small.nes", "desktop.ini", "thumbs.db", ".DS_Store"] {
                std::fs::write(b.folder(&small, from).join(litter), b"").unwrap();
            }
            assert_eq!(refused(&b.run(&[&small], to).1), []);
            assert_eq!(b.whole("litter")[&small].as_deref(), to);
        }
    }

    /// Test 11: a link and a FIFO are not files of the set.
    #[cfg(unix)]
    #[test]
    fn a_link_and_a_fifo_are_not_copied() {
        for from in [None, STICK] {
            for fifo in [false, true] {
                let mut b = Bench::at(from);
                let small = b.small.clone();
                let file = b.folder(&small, from).join("Small.nes");
                let aside = b.w.state.path().join("aside");
                std::fs::rename(&file, &aside).unwrap();
                if fifo {
                    let made = rustix::fs::mknodat(
                        rustix::fs::CWD,
                        &file,
                        rustix::fs::FileType::Fifo,
                        rustix::fs::Mode::from_raw_mode(0o644),
                        0,
                    );
                    made.unwrap();
                } else {
                    std::os::unix::fs::symlink(&aside, &file).unwrap();
                }
                let (ended, told) = b.run(&[&small], STICK2);
                let why = (small.clone(), "source-changed", "Small.nes".to_owned());
                assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]));
                std::fs::remove_file(&file).unwrap();
                std::fs::rename(&aside, &file).unwrap();
                assert_eq!(b.whole("not copied")[&small].as_deref(), from);
            }
        }
    }

    /// What came into the source folder while the set was copied refuses it, right before the switch.
    #[test]
    fn a_save_that_comes_during_the_copy_is_not_lost() {
        for (from, to) in [(None, STICK), (STICK, None)] {
            let mut b = Bench::at(from);
            let small = b.small.clone();
            let save = b.folder(&small, from).join("Small.sav");
            let (ended, told) = b.run_with(&[&small], to, &|_, n, _| {
                if n == 2 {
                    std::fs::write(&save, b"hours").unwrap();
                }
            });
            let why = (small.clone(), "source-changed", String::new());
            assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]));
            std::fs::remove_file(&save).unwrap();
            assert_eq!(b.whole("saved")[&small].as_deref(), from);
        }
    }

    /// Test 11: somebody else's folder under the game's id, or under its hidden name, stays, and so does the
    /// game.
    #[test]
    fn a_folder_that_is_there_already_is_not_ours() {
        for place in [STICK, None] {
            for dot in ["", "."] {
                let mut b = Bench::at(STICK2);
                let small = b.small.clone();
                let theirs = b.root(place).join(format!("nes/{dot}{small}/Small.nes"));
                write(&theirs, b"theirs");
                let (ended, told) = b.run(&[&small], place);
                let why = (small.clone(), "copy-failed", String::new());
                assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]));
                assert_eq!(std::fs::read(&theirs).unwrap(), b"theirs");
                b.w.restart();
                b.attach();
                assert_eq!(std::fs::read(&theirs).unwrap(), b"theirs");
                std::fs::remove_dir_all(theirs.parent().unwrap()).unwrap();
                assert_eq!(b.whole("theirs")[&small].as_deref(), STICK2);
            }
        }
    }

    /// A game the plan names has a change that is not finished: it is refused, and the plan stays as it was.
    #[test]
    fn a_game_with_an_unfinished_change_is_refused() {
        let mut b = Bench::new();
        let small = b.small.clone();
        let left = PendingSet {
            dir: "psx".into(),
            id: small.clone(),
            from: None,
            location: None,
        };
        let text = pending::pending_text(std::slice::from_ref(&left));
        b.w.store.write_pending(&text).unwrap();
        let (ended, told) = b.run(&[&small], STICK);
        let why = (small.clone(), "changed", String::new());
        assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]));
        assert_eq!(b.w.pending(), [left]);
        b.w.restart();
        b.attach();
        b.are_at(&[], None, "unfinished");
    }

    /// The copy reads back otherwise than it was written: a bad stick. The game stays.
    #[test]
    fn a_copy_that_reads_back_wrong_is_refused() {
        for (from, to) in [(None, STICK), (STICK, None)] {
            let mut b = Bench::at(from);
            let headed = b.headed.clone();
            let copy = b.root(to).join(format!("nes/.{headed}/Head.nes"));
            // Two reads of the copy, then the first of two of the read-back.
            let spoil = |_: &Meanwhile<'_>, n: usize, _: &Told| {
                if n == 3 {
                    let mut now = std::fs::read(&copy).unwrap();
                    *now.last_mut().unwrap() ^= 1;
                    std::fs::write(&copy, now).unwrap();
                }
            };
            let (ended, told) = b.run_with(&[&headed], to, &spoil);
            let why = (headed.clone(), "copy-failed", "Head.nes".to_owned());
            assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]));
            assert_eq!(b.whole("a bad copy")[&headed].as_deref(), from);
        }
    }

    /// Test 12: cancelled at every read and at every step on a drive: the sets that were whole by then are moved,
    /// the others stay, and nothing is left behind.
    #[test]
    fn a_cancel_keeps_what_is_whole() {
        for (from, to) in [(None, STICK), (STICK, None)] {
            let (told, opens) = {
                let mut b = Bench::small_at(from);
                b.drives.on_open(|_, _| ());
                let (small, discs) = (b.small.clone(), b.discs.clone());
                let told = b.run(&[&small, &discs], to).1;
                (told.len(), b.drives.opens.get())
            };
            let mut ends = BTreeMap::new();
            for at in 1..=told + opens {
                let what = format!("from {from:?}, cancelled at {at} of {told} + {opens}");
                let mut b = Bench::small_at(from);
                let (small, discs) = (b.small.clone(), b.discs.clone());
                if at > told {
                    let control = Arc::clone(&b.control);
                    b.drives.on_open(move |_, n| {
                        if n == at - told {
                            control.cancel();
                        }
                    });
                }
                let (ended, told) = b.run_with(&[&small, &discs], to, &|with, n, _| {
                    if n == at {
                        with.control.cancel();
                    }
                });
                assert_eq!(refused(&told), [], "{what}");
                let places = b.whole(&what);
                let moved = [&small, &discs].map(|id| places[id].as_deref() == to);
                match (ended, moved) {
                    (Ended::Done, [true, true]) | (Ended::Cancelled, [_, false]) => {}
                    other => panic!("{what}: {other:?}"),
                }
                *ends.entry(moved).or_insert(0) += 1;
            }
            // Before the first set was whole, between the two, and after both.
            assert_eq!(ends.len(), 3, "{ends:?}");
        }
    }

    /// A lock (`placing` or `job`) that another thread has, from now until this is dropped, or for `at_most`:
    /// a job that waits for it for ever fails its test then, and does not hang it.
    struct Held(
        Option<std::sync::mpsc::Sender<()>>,
        Option<std::thread::JoinHandle<()>>,
    );

    fn hold(shared: &Arc<Shared>, lock: &str, at_most: Duration) -> Held {
        let shared = Arc::clone(shared);
        let is_placing = lock == "placing";
        let (has, had) = std::sync::mpsc::channel();
        let (release, released) = std::sync::mpsc::channel::<()>();
        let thread = std::thread::spawn(move || {
            let placing = is_placing.then(|| shared.try_placing().unwrap());
            let job = (!is_placing).then(|| shared.try_job().unwrap());
            has.send(()).unwrap();
            let _ = released.recv_timeout(at_most);
            drop((placing, job));
        });
        had.recv().unwrap();
        Held(Some(release), Some(thread))
    }

    impl Drop for Held {
        fn drop(&mut self) {
            drop(self.0.take());
            self.1.take().unwrap().join().unwrap();
        }
    }

    /// When a test lets go of a lock it holds against a job, so that a job that waits for it fails the test and does
    /// not hang it: far longer than a move takes on a loaded PC. No test measures the time: a job that did not wait
    /// ends while the lock is still held.
    const HANG: Duration = Duration::from_secs(60);

    /// Test 12: cancelled while another change of the drives has the lock: the job does not wait for it. Nothing
    /// moves, and the next look clears the drive; the console is cleared at once.
    #[test]
    fn a_cancelled_move_waits_for_nobody() {
        for (from, to) in [(None, STICK), (STICK, None)] {
            let mut b = Bench::at(from);
            // A wait that no cancel ends would go on until the lock is let go of.
            b.limits.clear = 2 * HANG;
            let small = b.small.clone();
            let shared = Arc::clone(&b.w.collection);
            let held = RefCell::new(None);
            let (ended, _) = b.run_with(&[&small], to, &|with, n, _| {
                if n == 2 {
                    *held.borrow_mut() = Some(hold(&shared, "placing", HANG));
                    with.control.cancel();
                }
            });
            assert!(held.borrow().is_some());
            assert!(shared.try_placing().is_err(), "it waited");
            assert_eq!(ended, Ended::Cancelled);
            b.listed_whole("cancelled");
            assert_eq!(b.w.pending().is_empty(), to.is_none());
            drop(held);
            b.attach();
            assert_eq!(b.whole("cleared")[&small].as_deref(), from);
        }
    }

    /// A lock that another change has for a while is waited for.
    #[test]
    fn a_lock_that_is_taken_is_asked_for_again() {
        for lock in ["placing", "job"] {
            let mut b = Bench::new();
            let small = b.small.clone();
            let shared = Arc::clone(&b.w.collection);
            let held = RefCell::new(None);
            let (ended, _) = b.run_with(&[&small], STICK, &|_, n, _| {
                if n == 1 {
                    *held.borrow_mut() = Some(hold(&shared, lock, Duration::from_millis(50)));
                }
            });
            // Its thread let go by itself.
            drop(held);
            assert_eq!(ended, Ended::Done, "{lock}");
            b.are_at(&[&small], STICK, lock);
        }
    }

    /// While the copied sets wait for `placing` they are still kept from a look, which may be the one that has it.
    #[test]
    fn a_copy_that_waits_for_its_turn_is_left_alone() {
        let mut b = Bench::new();
        let small = b.small.clone();
        let shared = Arc::clone(&b.w.collection);
        let (seen, saw) = std::sync::mpsc::channel();
        let (ended, _) = b.run_with(&[&small], STICK, &|_, n, _| {
            // The one read of the read-back: nothing is told after it until the set has moved.
            if n != 2 {
                return;
            }
            let (shared, id, seen) = (Arc::clone(&shared), small.clone(), seen.clone());
            let (has, had) = std::sync::mpsc::channel();
            std::thread::spawn(move || {
                let looking = shared.try_placing_to_look().unwrap();
                has.send(()).unwrap();
                std::thread::sleep(Duration::from_millis(100));
                seen.send(shared.is_copied_to(Some(PLACE), &id)).unwrap();
                drop(looking);
            });
            had.recv().unwrap();
        });
        assert!(saw.recv().unwrap(), "a look would have removed the copy");
        assert_eq!(ended, Ended::Done);
        b.are_at(&[&small], STICK, "waited");
        assert!(!b.w.collection.is_copied_to(Some(PLACE), &small));
    }

    /// `then` runs once: at the first open of a drive after the index was written, which is the end of a batch.
    fn at_the_end_of_a_batch(b: &Bench, then: impl Fn() + Send + 'static) {
        let index = b.w.state.path().join(crate::index::INDEX_FILE);
        let before = std::fs::read(&index).unwrap();
        let is_done = Cell::new(false);
        b.drives.on_open(move |_, _| {
            if !is_done.get() && std::fs::read(&index).unwrap() != before {
                is_done.set(true);
                then();
            }
        });
    }

    /// `job` is taken for a moment when a batch takes its sets out of the plan (each index write wakes the
    /// identification, which takes it): the batch waits for it, else the next one would find its own plan and
    /// refuse every game that was planned and not begun.
    #[test]
    fn a_job_lock_that_is_taken_at_the_end_of_a_batch_is_waited_for() {
        for (from, to) in [(None, STICK), (STICK, None), (STICK, STICK2)] {
            let mut b = Bench::at(from);
            // One set in each batch, and the others planned and not begun.
            b.limits.time = Duration::ZERO;
            let all = b.all();
            let held = Arc::new(std::sync::Mutex::new(None));
            let (shared, holds) = (Arc::clone(&b.w.collection), Arc::clone(&held));
            at_the_end_of_a_batch(&b, move || {
                *holds.lock().unwrap() = Some(hold(&shared, "job", Duration::from_millis(60)));
            });
            let (ended, told) = b.run(&strs(&all), to);
            assert!(held.lock().unwrap().take().is_some(), "job was never held");
            assert_eq!((ended, refused(&told)), (Ended::Done, vec![]), "{to:?}");
            b.are_at(&strs(&all), to, "waited");
        }
    }

    /// Counts the looks that are asked for from now on.
    fn count_looks(b: &Bench) -> Arc<std::sync::atomic::AtomicUsize> {
        let looks = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let asked = Arc::clone(&looks);
        b.w.collection.on_look(Box::new(move || {
            asked.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        }));
        looks
    }

    /// `job` is held for longer than the end of a batch waits, or the console's folders are not flushed: the sets
    /// that stay planned in the console are settled by a look that is asked for, without a restart, and the
    /// game can move again.
    #[test]
    fn a_console_that_is_not_settled_at_the_end_of_a_batch_is_looked_at() {
        for is_held in [true, false] {
            let what = format!("held: {is_held}");
            let mut b = Bench::at(STICK);
            let small = b.small.clone();
            let looks = count_looks(&b);
            let held = Arc::new(std::sync::Mutex::new(None));
            if is_held {
                b.limits.clear = Duration::from_millis(5);
                let (shared, holds) = (Arc::clone(&b.w.collection), Arc::clone(&held));
                at_the_end_of_a_batch(&b, move || {
                    *holds.lock().unwrap() = Some(hold(&shared, "job", HANG));
                });
            } else {
                // The first is the rename's.
                b.w.fs.fail_next_flush(2);
            }
            assert_eq!(b.run(&[&small], None).0, Ended::Done, "{what}");
            assert_eq!(held.lock().unwrap().is_some(), is_held);
            let is_console = |s: &PendingSet| s.location.is_none();
            assert!(b.w.pending().iter().any(is_console), "{what}");
            looks.store(0, std::sync::atomic::Ordering::SeqCst);
            assert!(b.w.collection.take_left_inside(), "{what}");
            b.w.collection.settle_inside_later();
            drop(held.lock().unwrap().take());
            let asked = looks.load(std::sync::atomic::Ordering::SeqCst);
            assert_eq!(asked, usize::from(is_held), "{what}");
            b.attach();
            assert_eq!(b.whole(&what)[&small], None);
            assert_eq!(b.run(&[&small], STICK).0, Ended::Done);
            assert_eq!(b.whole(&what)[&small].as_deref(), STICK);
        }
    }

    /// The review of RUY-2277: a Move to the console leaves its plan, a SetSystem goes well, and the way back
    /// ends with nobody knowing the index. The game has two planned sets then, and the first of them alone would
    /// take the folder that the second is to rename.
    #[test]
    fn two_planned_sets_of_a_game_do_not_lose_it() {
        for is_restarted in [false, true] {
            let mut b = Bench::at(STICK);
            let small = b.small.clone();
            // The plan, the sources, the drive's end, the console's.
            b.w.store.fail_at_next_pending_write(4);
            assert_eq!(b.run(&[&small], None).0, Ended::Done);
            assert_eq!(b.w.pending().len(), 1);
            let file = |b: &mut Bench, system: &str| {
                let (w, ids) = (&mut b.w, [small.clone()]);
                let shared = Arc::clone(&w.collection);
                set_system(
                    &shared,
                    &w.art,
                    &mut w.fs,
                    &b.drives,
                    &mut w.store,
                    &ids,
                    system,
                )
            };
            assert!(file(&mut b, "psx").is_ok());
            b.w.store.index_flush_fails = true;
            assert_eq!(file(&mut b, "nes"), Err(Status::Failed));
            b.w.store.index_flush_fails = false;
            assert_eq!(b.w.pending().len(), 2);
            if is_restarted {
                b.w.restart();
            } else {
                let written = b.w.collection.write(Change::default(), &mut b.w.store);
                assert_eq!(written, IndexWrite::Written);
            }
            b.attach();
            assert_eq!(b.whole("two sets")[&small], None);
            // The file had the new one; memory the old one, which the good write wrote.
            let system = b.w.reread().get(&small).unwrap().system.clone();
            assert_eq!(system, if is_restarted { "nes" } else { "psx" });
        }
    }

    /// Cancelled then, it does not wait: what is planned at the drives is the next look's.
    #[test]
    fn a_job_cancelled_at_the_end_of_a_batch_does_not_wait() {
        let mut b = Bench::at(STICK);
        b.limits.time = Duration::ZERO;
        // A wait that no cancel ends would go on until the lock is let go of.
        b.limits.clear = 2 * HANG;
        let all = b.all();
        let held = Arc::new(std::sync::Mutex::new(None));
        let (shared, holds) = (Arc::clone(&b.w.collection), Arc::clone(&held));
        let control = Arc::clone(&b.control);
        at_the_end_of_a_batch(&b, move || {
            *holds.lock().unwrap() = Some(hold(&shared, "job", HANG));
            control.cancel();
        });
        let (ended, told) = b.run(&strs(&all), STICK2);
        assert!(held.lock().unwrap().is_some());
        assert!(b.w.collection.try_job().is_err(), "it waited");
        assert_eq!(ended, Ended::Cancelled);
        assert_eq!(moved(&told), [[all[0].clone()]], "the batch that was whole");
        b.listed_whole("cancelled");
        assert!(!b.w.pending().is_empty());
        drop(held.lock().unwrap().take());
        b.attach();
        let places = b.whole("the look did it");
        assert_eq!(places[&all[0]].as_deref(), STICK2);
        assert_eq!(places[&all[1]].as_deref(), STICK);
    }

    /// A cancelled job begins no set at a drive after `Limits::settle`; the next look does them.
    #[test]
    fn a_cancelled_job_leaves_a_slow_drive_to_the_look() {
        let mut b = Bench::new();
        b.limits.settle = Duration::ZERO;
        let small = b.small.clone();
        let control = Arc::clone(&b.control);
        at_the_end_of_a_batch(&b, move || control.cancel());
        assert_eq!(b.run(&[&small], STICK).0, Ended::Done, "it had moved");
        assert_eq!(b.w.pending().len(), 1);
        b.attach();
        b.are_at(&[&small], STICK, "looked at");
    }

    /// A game that is somewhere else than it was when the move was asked for, here by the same move, is
    /// `changed`: it is not looked for at the place it left, nor taken for a stranger's at the target.
    #[test]
    fn a_game_that_moved_since_it_was_asked_is_refused() {
        let mut b = Bench::new();
        b.limits.sets = 1;
        let small = b.small.clone();
        let (ended, told) = b.run(&[&small, &small], STICK);
        let why = (small.clone(), "changed", String::new());
        assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]));
        b.are_at(&[&small], STICK, "asked twice");
    }

    /// Test 13: an index that is not written leaves the games where they are, and one nobody knows the state of
    /// leaves both copies until the service starts again. The job ends either way.
    #[test]
    fn an_index_that_is_not_written_or_not_known_loses_nothing() {
        let failed = Ended::Failed(REASON_COLLECTION);
        for (from, to) in [(None, STICK), (STICK, None)] {
            let mut b = Bench::at(from);
            let all = b.all();
            b.w.store.index_fails = true;
            let (ended, told) = b.run(&strs(&all), to);
            assert_eq!((ended, moved(&told)), (failed, vec![]));
            b.w.store.index_fails = false;
            let places = b.whole("not written");
            assert!(places.values().all(|at| at.as_deref() == from));

            b.w.store.index_flush_fails = true;
            b.w.store.index_unreadable = true;
            assert_eq!(b.run(&strs(&all), to).0, failed);
            b.w.store.index_flush_fails = false;
            b.w.store.index_unreadable = false;
            b.attach();
            for id in &all {
                for place in [from, to] {
                    assert!(files(&b.folder(id, place)) == b.games[id], "{place:?}");
                }
            }
            assert_eq!(b.w.pending().len(), 2 * all.len());
            // The file has the new index.
            b.w.restart();
            b.attach();
            let places = b.whole("known again");
            assert!(places.values().all(|at| at.as_deref() == to));
        }
    }

    /// The index write reports an error after its rename, and reads back as the new one: the rename may not be on
    /// the disk. Nothing is removed by it, so whichever index a power cut leaves, each game has a whole copy
    /// where that one lists it. Without a power cut the next write of the index settles it.
    #[test]
    fn an_index_whose_flush_failed_removes_nothing() {
        let ways = [(None, STICK), (STICK, None), (STICK, STICK2)];
        for (from, to) in ways {
            for lost in [true, false] {
                let what = format!("{from:?} to {to:?}, the new index is lost: {lost}");
                let mut b = Bench::at(from);
                let all = b.all();
                let old = b.w.store.read_index().unwrap().unwrap();
                b.w.store.index_flush_fails = true;
                let (ended, told) = b.run(&strs(&all), to);
                b.w.store.index_flush_fails = false;
                assert_eq!(ended, Ended::Failed(REASON_COLLECTION), "{what}");
                assert!(moved(&told).is_empty(), "{what}");
                assert!(!b.w.collection.index_is_sure(), "{what}");
                b.attach();
                assert_eq!(b.w.pending().len(), 2 * all.len(), "{what}");
                if lost {
                    b.w.store.write_index(&old).unwrap();
                }
                b.listed_whole(&what);
                b.w.restart();
                b.attach();
                let want = if lost { from } else { to };
                let places = b.whole(&what);
                assert!(places.values().all(|at| at.as_deref() == want), "{what}");
            }
            let mut b = Bench::at(from);
            let (headed, small) = (b.headed.clone(), b.small.clone());
            b.w.store.index_flush_fails = true;
            b.run(&[&headed], to);
            b.w.store.index_flush_fails = false;
            assert_eq!(b.run(&[&small], to).0, Ended::Done);
            assert!(b.w.collection.index_is_sure());
            b.attach();
            // Without a restart: the look settles the console and the drives.
            for what in ["the next write", "restarted"] {
                let places = b.whole(what);
                assert_eq!(places[&headed].as_deref(), from, "as memory had it");
                assert_eq!(places[&small].as_deref(), to);
                b.w.restart();
                b.attach();
            }
        }
    }

    /// An index write of unknown end, then one that fails before it touched the file: the file is as unknown as
    /// before, and nothing is removed by what is in memory until the service starts again.
    #[test]
    fn an_index_write_that_fails_after_an_unknown_one_leaves_the_index_unsure() {
        for (from, to) in [(None, STICK), (STICK, None), (STICK, STICK2)] {
            for lost in [true, false] {
                let what = format!("{from:?} to {to:?}, the new index is lost: {lost}");
                let mut b = Bench::at(from);
                let (headed, small) = (b.headed.clone(), b.small.clone());
                let old = b.w.store.read_index().unwrap().unwrap();
                b.w.store.index_flush_fails = true;
                b.run(&[&headed], to);
                b.w.store.index_flush_fails = false;
                b.w.store.index_fails = true;
                let (ended, _) = b.run(&[&small], to);
                assert_eq!(ended, Ended::Failed(REASON_COLLECTION), "{what}");
                b.w.store.index_fails = false;
                assert!(!b.w.collection.index_is_sure(), "{what}");
                b.attach();
                if lost {
                    b.w.store.write_index(&old).unwrap();
                }
                b.listed_whole(&what);
                b.w.restart();
                b.attach();
                let places = b.whole(&what);
                let want = if lost { from } else { to };
                assert_eq!(places[&headed].as_deref(), want, "{what}");
                assert_eq!(places[&small].as_deref(), from, "{what}");
            }
        }
    }

    /// The service died between the rename of the index and its flush, and the next one cannot flush it either:
    /// it removes nothing by what it read, as a power cut can still bring the old one back.
    #[test]
    fn a_start_that_cannot_flush_the_index_removes_nothing_by_it() {
        for (from, to) in [(None, STICK), (STICK, None), (STICK, STICK2)] {
            for lost in [true, false] {
                let what = format!("{from:?} to {to:?}, the new index is lost: {lost}");
                let mut b = Bench::at(from);
                let all = b.all();
                let old = b.w.store.read_index().unwrap().unwrap();
                b.w.store.index_dies_after = true;
                crashed(|| drop(b.run(&strs(&all), to)));
                b.w.store.index_flush_fails = true;
                let swept = b.w.restart();
                assert!(swept.in_doubt, "{what}");
                b.attach();
                assert_eq!(b.w.pending().len(), 2 * all.len(), "{what}");
                b.w.store.index_flush_fails = false;
                if lost {
                    b.w.store.write_index(&old).unwrap();
                }
                b.listed_whole(&what);
                assert!(!b.w.restart().in_doubt, "{what}");
                b.attach();
                let want = if lost { from } else { to };
                let places = b.whole(&what);
                assert!(places.values().all(|at| at.as_deref() == want), "{what}");
            }
        }
    }

    /// Every rename and removal on a drive is flushed with the system folders it was in: at the target before
    /// the index names it, at both before the plan drops them. A target whose flush fails does not have the
    /// games, and what is planned there stays planned.
    #[test]
    fn the_folders_of_a_move_are_flushed_on_the_drive() {
        let both = ["needs-system".to_owned(), "nes".to_owned()].to_vec();
        for (from, to, flushes) in [(None, STICK, 2), (STICK, None, 1), (STICK, STICK2, 3)] {
            let mut b = Bench::at(from);
            let all = b.all();
            b.drives.flushed.take();
            assert_eq!(b.run(&strs(&all), to).0, Ended::Done);
            assert_eq!(b.drives.flushed.take(), vec![both.clone(); flushes]);
        }
        let mut b = Bench::new();
        let small = b.small.clone();
        b.drives.flush_fails.set(true);
        let (ended, told) = b.run(&[&small], STICK);
        let why = (small.clone(), "copy-failed", String::new());
        assert_eq!((ended, refused(&told)), (Ended::Done, vec![why]));
        assert_eq!(b.w.pending().len(), 1);
        b.drives.flush_fails.set(false);
        b.attach();
        b.are_at(&[], None, "not flushed");
    }

    /// The renames at the target are not flushed: the index does not name them, and the games stay.
    #[test]
    fn a_target_that_is_not_flushed_does_not_have_the_games() {
        let mut b = Bench::at(STICK);
        let (headed, small) = (b.headed.clone(), b.small.clone());
        b.w.fs.fail_next_flush(1);
        let (ended, told) = b.run(&[&headed, &small], None);
        let why = |id: &str| (id.to_owned(), "copy-failed", String::new());
        assert_eq!(
            (ended, refused(&told)),
            (Ended::Done, vec![why(&headed), why(&small)])
        );
        assert_eq!(b.whole("not flushed")[&small].as_deref(), STICK);
    }

    /// Test 13: the plan is not written: nothing is copied, or nothing is switched.
    #[test]
    fn a_plan_that_is_not_written_stops_the_move() {
        for n in [1, 2] {
            let mut b = Bench::new();
            let small = b.small.clone();
            b.w.store.fail_at_next_pending_write(n);
            let (ended, told) = b.run(&[&small], STICK);
            assert_eq!(ended, Ended::Failed(REASON_COLLECTION));
            assert_eq!(told.len(), if n == 1 { 0 } else { 2 });
            b.are_at(&[], None, "no plan");
        }
    }

    /// Test 14: the job's thread panics with both locks held. The next change of the drives and of the collection
    /// works, without a new start, and what the job left is settled by a look and the next start.
    #[test]
    fn a_panic_does_not_end_the_changes() {
        for (from, to) in [(None, STICK), (STICK, None)] {
            let mut b = Bench::at(from);
            let (headed, small) = (b.headed.clone(), b.small.clone());
            // The second write of the plan is under both.
            b.w.store.die_at_next_pending_write(2);
            let shared = Arc::clone(&b.w.collection);
            crashed(|| drop(b.run(&[&headed], to)));
            assert!(shared.try_placing().is_ok(), "placing");
            assert!(shared.try_job().is_ok(), "job");
            assert!(shared.job().is_ok(), "an import");
            b.w.store.pending_dies_at = None;
            b.attach();
            assert_eq!(b.run(&[&small], to).0, Ended::Done, "the next move");
            b.w.restart();
            b.attach();
            let places = b.whole("after a panic");
            assert_eq!(places[&headed].as_deref(), from);
            assert_eq!(places[&small].as_deref(), to);
        }
    }

    /// The batches: so many bytes, so many sets, and none begun after the time. Each is one write of the index; what
    /// was planned and not begun is planned again.
    #[test]
    fn a_move_is_made_in_batches() {
        let served = Limits {
            poll: Duration::from_millis(1),
            // A job that is not cancelled settles its sets however long it takes: one that stays planned
            // could not be in the next batch.
            settle: Duration::ZERO,
            ..Limits::SERVICE
        };
        for (limits, batches) in [
            (Limits { sets: 2, ..served }, 2),
            (Limits { bytes: 1, ..served }, 3),
            (
                Limits {
                    time: Duration::ZERO,
                    ..served
                },
                3,
            ),
        ] {
            let mut b = Bench::new();
            b.limits = limits;
            let all = b.all();
            let writes = b.w.store.index_writes;
            let (ended, told) = b.run(&strs(&all), STICK);
            assert_eq!(ended, Ended::Done);
            assert_eq!(moved(&told).len(), batches, "{limits:?}");
            assert_eq!(moved(&told).concat(), all, "in the order asked");
            assert_eq!(b.w.store.index_writes - writes, batches);
            b.are_at(&strs(&all), STICK, "batches");
        }
    }

    /// Games of two drives and the console in one move: a drive that is lost takes its own games with it, and the
    /// others go on.
    #[test]
    fn a_lost_source_does_not_stop_the_others() {
        let mut b = Bench::new();
        let (discs, headed, small) = (b.discs.clone(), b.headed.clone(), b.small.clone());
        b.put(&[&discs, &small], STICK2);
        b.limits.sets = 1;
        let (ended, told) = b.run_with(&[&discs, &small, &headed], STICK, &|with, n, _| {
            if n == 3 {
                with.drives.mounts.borrow_mut().remove("STICK2");
            }
        });
        assert_eq!(ended, Ended::Done);
        let gone = |id: &str| (id.to_owned(), "drive-gone", String::new());
        assert_eq!(refused(&told), [gone(&discs), gone(&small)]);
        b.drives.mounts.borrow_mut().insert("STICK2".into(), 18);
        b.attach();
        let places = b.whole("one lost");
        assert_eq!(places[&headed].as_deref(), STICK);
        assert_eq!(places[&small].as_deref(), STICK2);
        // Away from the start.
        b.drives.mounts.borrow_mut().remove("STICK2");
        b.attach();
        let away = Ended::Failed("drive-gone");
        assert_eq!(b.run(&[&small], None).0, away, "the source");
        assert_eq!(b.run(&[&headed], STICK2), (away, vec![]), "the target");
    }

    /// A drive that was pulled and whose mount is still there reads as a folder without the file (FAT), and nothing
    /// is written to it: that is the drive's, not the set's. The job ends, or goes on with other sources.
    #[test]
    fn a_dead_drive_under_its_mount_is_a_lost_one() {
        for (from, to, dead) in [
            (STICK, None, 7),
            (STICK, STICK2, 7),
            (STICK2, STICK, 7),
            (None, STICK, 7),
        ] {
            for is_dead in [false, true] {
                let mut b = Bench::at(from);
                let (discs, small) = (b.discs.clone(), b.small.clone());
                let is_source = from == STICK;
                let file = b.folder(&discs, from).join("D3.bin");
                match is_source {
                    true => std::fs::rename(&file, b.w.state.path().join("aside")).unwrap(),
                    false => b.drives.flush_fails.set(true),
                }
                if is_dead {
                    b.drives.dead.borrow_mut().insert(dead);
                }
                let (ended, told) = b.run(&[&discs, &small], to);
                let what = format!("{from:?} to {to:?}, {is_dead}");
                let code = |id: &str| {
                    let mut all = refused(&told).into_iter();
                    all.find(|r| r.0 == id).map(|r| r.1)
                };
                match (is_source, is_dead) {
                    (true, false) => {
                        assert_eq!(ended, Ended::Done, "{what}");
                        let codes = (code(&discs), code(&small));
                        assert_eq!(codes, (Some("source-changed"), None), "{what}");
                    }
                    (true, true) => {
                        assert_eq!(ended, Ended::Failed("drive-gone"), "{what}");
                        let gone = Some("drive-gone");
                        assert_eq!((code(&discs), code(&small)), (gone, gone), "{what}");
                    }
                    (false, false) => {
                        assert_eq!(ended, Ended::Done, "{what}");
                        let failed = Some("copy-failed");
                        assert_eq!((code(&discs), code(&small)), (failed, failed), "{what}");
                    }
                    (false, true) => {
                        assert_eq!(ended, Ended::Failed("drive-gone"), "{what}");
                        assert_eq!((code(&discs), code(&small)), (None, None), "{what}");
                    }
                }
            }
        }
    }

    /// No fd is held on a drive between two sets, so it can be ejected there.
    #[cfg(target_os = "linux")]
    #[test]
    fn nothing_is_open_on_a_drive_between_two_sets() {
        let mut b = Bench::at(STICK);
        b.limits.sets = 1;
        let all = b.all();
        let root = b.drives.dir.path().canonicalize().unwrap();
        let held = || crate::testsupport::open_below(&root);
        let most = Cell::new(0);
        let (ended, _) = b.run_with(&strs(&all), STICK2, &|_, _, t| match t {
            Told::Moved { .. } => assert_eq!(held(), 0),
            _ => most.set(held().max(most.get())),
        });
        assert_eq!(ended, Ended::Done);
        assert!(most.get() > 1, "the count sees open ones");
    }
}
