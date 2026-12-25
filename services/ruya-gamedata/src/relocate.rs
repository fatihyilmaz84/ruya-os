//! A move of games between the console and a drive, or from one drive to another (ADR-048 A42 points 8 to
//! 10, RUY-2237): [`relocate`], the work of one job. A game moves whole, and at every moment the index
//! names a complete copy of it.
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
//! **Who mends it.** The internal collection: the start's sweep (`pending::sweep`). A drive: the look at its
//! attach (`drive_sets::settle`). Neither needs the other, as each asks only whether the index places the
//! entry here. The batch itself ends the same way, whatever became of it: both sides are settled.
//!
//! **While it copies** no lock is held, so no call waits for a drive. The planned sets of T look like what a
//! crash left; `Shared::copy_guard` keeps a look from removing them. Everything else may change
//! meanwhile: step 5 compares the entry with the one that was copied (its system, its files, its place;
//! else [`Problem::Changed`]) and writes it as it is by then with another location, so a title or a match
//! that came meanwhile stays. For the locks of the later steps the job asks again and again, and
//! gives up when it is cancelled.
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
//! **Cancel** is looked at before each read of 256 KiB and between the steps. The sets that are copied whole
//! by then are moved, the one that is not is removed.

use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::fs::File;
use std::io::{self, Read};
use std::path::Path;
use std::time::{Duration, Instant};

use ruya_fs::Dir;
use ruya_ids::ROM_RESERVE_BYTES;

use crate::collection::{CopyGuard, IndexWrite, Shared};
use crate::drive_sets::{self, holds_only, DriveSets};
use crate::fsio::{CollectionFs, SetFolders, StateStore};
use crate::index::{Change, Entry};
use crate::jobs::{Control, REASON_COLLECTION};
use crate::layout;
use crate::locations::{open_attached, plain, DriveSource, Mounted, OpenDrive, SETTLE_TIME};
use crate::mover::{copy_hashing, problems};
use crate::pending::{self, PendingSet, Plan};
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
}

impl Limits {
    /// The service's (ADR-048 A42 point 8).
    pub const SERVICE: Limits = Limits {
        bytes: 1 << 30,
        sets: 256,
        time: Duration::from_secs(30),
        poll: Duration::from_millis(250),
    };
}

/// How long the end of a batch waits for `Shared::job` to take its sets out of the plan, cancelled or
/// not: other calls hold it for a moment only, as no import runs beside a move.
const CLEAR_WAIT: Duration = Duration::from_secs(10);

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
}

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
    #[allow(clippy::type_complexity)]
    fn plan(&mut self) -> Result<Option<(Vec<Planned>, CopyGuard<'a>)>, Ended> {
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
                self.refuse(&asked, lost, "");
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
                }),
                _ => self.refuse(&asked, Problem::Changed, ""),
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
            plan.write_for(self.job.store, &sets, "a move")
                .map_err(failed)?;
        }
        drop(job);
        for entry in &unfinished {
            self.refuse(entry, Problem::Changed, "");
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
                    self.refuse(&set.entry, Problem::CopyFailed, "");
                }
                Err(e) => match self.write_fault(&e, String::new()) {
                    Fault::Target(lost) => return Err(Ended::Failed(lost.code())),
                    _ => self.refuse(&set.entry, Problem::CopyFailed, ""),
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
        let broke = match target {
            None => {
                let need = entry.bytes().saturating_add(ROM_RESERVE_BYTES);
                has_room((self.job.free_bytes)(), need)?;
                copy_into(self.job.fs, &from, set, self.job.control, self.job.tell)
            }
            Some(at) => {
                let (drive, mut to) = self.open(&at).map_err(Fault::Target)?;
                fits(entry, drive.largest_file)?;
                let space = self.job.drives.space(&drive);
                let block = space.as_ref().map_or(1, |s| s.block);
                has_room(space.map(|s| s.free), room_on_a_drive(entry, block))?;
                // The set's own handles are the only ones on the drive.
                drop(drive);
                copy_into(&mut to, &from, set, self.job.control, self.job.tell)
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
        let mut is_known = true;
        if !matches!(ended, Some(Ended::Failed(_))) {
            match self.place(batch) {
                Err(lost) => ended = Some(Ended::Failed(lost.code())),
                Ok(()) => {
                    self.judge_sources(batch);
                    let switched = self.switch(batch);
                    is_known = switched != Switched::Unknown;
                    match switched {
                        Switched::Done => {}
                        Switched::Cancelled => ended = Some(Ended::Cancelled),
                        Switched::NotWritten | Switched::Unknown => {
                            ended = Some(Ended::Failed(REASON_COLLECTION));
                        }
                    }
                }
            }
        }
        if !is_known {
            // The file may name either place: both copies and the plan stay for the next start.
            return ended;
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
        let switched = match moving.is_empty() {
            true => Switched::Done,
            false => {
                let sources = moving.iter().map(|s| pending_set(s, s.entry.place()));
                self.write(&sources.collect::<Vec<_>>(), entries)
            }
        };
        drop(job);
        if switched == Switched::Done {
            moving.iter_mut().for_each(|s| s.state = State::Moved);
        }
        for set in changed {
            self.refuse_for(set, Fault::Set(Problem::Changed, String::new()));
        }
        switched
    }

    /// `sources` in the plan beside the target's sets, then the index with `entries`. Under `Shared::job`.
    fn write(&mut self, sources: &[PendingSet], entries: Vec<Entry>) -> Switched {
        let store = &mut *self.job.store;
        let planned = Plan::read(&*store, "a move")
            .and_then(|plan| plan.write_for(&mut *store, sources, "a move"));
        if planned.is_err() {
            return Switched::NotWritten;
        }
        let change = Change {
            replaced: entries,
            ..Change::default()
        };
        match self.job.shared.write(change, store) {
            IndexWrite::Written => Switched::Done,
            IndexWrite::NotWritten(why) => {
                eprintln!("ruya-gamedata: a move: {why}; the games stay where they are");
                Switched::NotWritten
            }
            IndexWrite::Unknown(why) => {
                eprintln!("ruya-gamedata: a move: {why}; both copies are left to the next start");
                Switched::Unknown
            }
        }
    }

    /// Steps 7 and 8, and the way back of what did not move: every planned set of `batch` (`ids`) is put
    /// where the index says, first at the sources, then at the target. What cannot be done now stays planned.
    /// The news of the drives' presence, to be told once the locks are let go.
    fn settle(&mut self, batch: &[Planned], ids: &[String]) -> Vec<crate::locations::News> {
        let mut sides: Vec<(Option<(String, Mounted)>, Vec<String>)> = Vec::new();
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
            let stop = || begun.elapsed() >= SETTLE_TIME;
            let store = &mut *self.job.store;
            let settled = drive_sets::settle(shared, store, &place, &mut fs, Some(&ids), &stop);
            news.extend(shared.change_presence(|p| p.settled(&place, &at, &settled)));
        }
        news
    }

    fn settle_inside(&mut self, ids: &[String]) {
        let shared = self.job.shared;
        let begun = Instant::now();
        let job = loop {
            match shared.try_job() {
                Ok(job) => break job,
                Err(_) if begun.elapsed() < CLEAR_WAIT => std::thread::sleep(self.job.limits.poll),
                Err(_) => {
                    eprintln!("ruya-gamedata: a move: its sets are left to the next start");
                    return;
                }
            }
        };
        pending::settle_inside(shared, self.job.fs, self.job.store, ids);
        drop(job);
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

    /// `take`, a lock, asked for until it is there; `None` when the job is cancelled before.
    fn turn<T>(&self, take: impl Fn() -> Result<T, Status>) -> Option<T> {
        loop {
            // Also once when it is cancelled already: what is copied can still move.
            match take() {
                Ok(lock) => return Some(lock),
                Err(_) if self.job.control.cancelled() => return None,
                Err(_) => std::thread::sleep(self.job.limits.poll),
            }
        }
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
        let gone = |why: String| {
            eprintln!("ruya-gamedata: a move: a drive is lost: {why}");
            Problem::DriveGone
        };
        let drive = open_attached(self.job.drives, at).map_err(gone)?;
        if drive.read_only {
            eprintln!("ruya-gamedata: a move: nothing can be written to a drive");
            return Err(Problem::DriveReadOnly);
        }
        let home = drive.home().map_err(|e| gone(plain(&e.to_string())))?;
        let sets = DriveSets::new(self.job.drives, at.clone(), home);
        Ok((drive, sets))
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
            if let Err(lost) = self.open(at) {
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
            if let Err(lost) = self.open(at) {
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
        self.refuse(&set.entry, problem, &member);
    }

    fn refuse(&self, entry: &Entry, problem: Problem, member: &str) {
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
        });
    }
}

/// What became of the index write.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Switched {
    /// Written, or there was nothing to write.
    Done,
    NotWritten,
    /// Nobody knows.
    Unknown,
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

/// The files of `entry` can be on a drive whose files have at most `largest` bytes.
fn fits(entry: &Entry, largest: u64) -> Result<(), Fault> {
    let mut names = BTreeSet::new();
    for m in &entry.members {
        // Two names that differ in case alone are one name there.
        if !is_drive_name(&m.name) || !names.insert(m.name.to_lowercase()) {
            return Err(Fault::Set(Problem::NameNotAllowed, m.name.clone()));
        }
        if m.size > largest {
            return Err(Fault::Set(Problem::TooBig, m.name.clone()));
        }
    }
    Ok(())
}

/// What the files of `entry` take on a drive that gives out `block` bytes at a time: each file whole
/// blocks, and one for each of its two folders.
fn room_on_a_drive(entry: &Entry, block: u64) -> u64 {
    let block = block.max(1);
    let whole = |size: u64| size.div_ceil(block).saturating_mul(block);
    entry
        .members
        .iter()
        .fold(block.saturating_mul(2), |sum, m| {
            sum.saturating_add(whole(m.size))
        })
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
        if !is.is_file() || is.len() != m.size {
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
