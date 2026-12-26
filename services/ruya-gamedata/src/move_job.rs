//! GameData1's `Move` as a job (ADR-048 A42 points 8 to 10, RUY-2277): what a call moves ([`asked`], from
//! the index in memory alone; [`counted`] is the same for the player's card), the owner's two rules a call must
//! pass ([`Asked::check_closed`], [`Asked::check_room`]: all of it moves or nothing), and the job on its own thread
//! ([`MoveJob`]), which has the engine (`relocate.rs`) do it and writes down in the job table what the engine tells.
//!
//! **Progress.** A byte counts half when it is copied and half when it is read back; what is not copied of
//! a game that is refused is behind the job at once, and no measure of speed (as `RomJob::copied`). So the
//! bytes reach the total when the last game is moved or refused.
//!
//! **What it moved** is written to the table with every batch, before the batch is announced: a job the
//! service stopped under still counts it.

use std::cell::RefCell;
use std::io;
use std::time::Instant;

use ruya_jobs::rate::Rate;
use ruya_jobs::record::{STATUS_CANCELLED, STATUS_FAILED, STATUS_OK};

use crate::collection::{Collection, Shared};
use crate::fsio::{CollectionFs, StateStore};
use crate::index::{Entry, ManageFilter, Place, INTERNAL_LOCATION};
use crate::jobs::{Control, Goes, Jobs};
use crate::locations::{self, Attached, DriveSource, Mounted};
use crate::marks::Marks;
use crate::relocate::{relocate, Ended, Limits, Move, Told};
use crate::room;
use crate::status::Status;

/// What a call of `Move` moves.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Asked {
    /// At least one, none of them at the target.
    pub entries: Vec<Entry>,
    /// The location they go to; `None`: the internal collection.
    pub target: Option<String>,
    /// The target's name, the job's title: "" for the internal collection, and for a drive without a label
    /// fit to show.
    pub title: String,
    /// The one location the games come from, as [`Counted::from`].
    pub from: String,
    /// The room its games need at the target, as [`Counted::need`].
    pub need: u64,
    /// How the target's drive is attached; `None`: the console.
    pub on: Option<Mounted>,
}

impl Asked {
    /// Where the job's games go.
    pub fn goes(&self) -> Goes<'_> {
        Goes {
            title: &self.title,
            from: &self.from,
            location: self.target.as_deref().unwrap_or(INTERNAL_LOCATION),
        }
    }

    /// The bytes of the files of every entry.
    pub fn bytes(&self) -> u64 {
        bytes_of(&self.entries)
    }

    /// `InUse` when one of the entries is open: then none of them is moved.
    pub fn check_closed(&self, marks: &Marks) -> Result<(), Status> {
        match marks.is_any_open(self.entries.iter().map(|e| &e.id)) {
            true => Err(Status::InUse),
            false => Ok(()),
        }
    }

    /// `NoSpace` when the target has not the room for all the games; `free_bytes` are the console's. `Unavailable`
    /// when its drive cannot be asked, `Failed` when the console cannot. It opens the target's drive.
    pub fn check_room(
        &self,
        drives: &impl DriveSource,
        free_bytes: &dyn Fn() -> io::Result<u64>,
    ) -> Result<(), Status> {
        let free = match &self.on {
            Some(at) => locations::free_on(drives, at).ok_or(Status::Unavailable)?,
            None => free_bytes().map(room::above_reserve).map_err(|e| {
                eprintln!("ruya-gamedata: Move: the free space is not known: {e}");
                Status::Failed
            })?,
        };
        match free >= self.need {
            true => Ok(()),
            false => Err(Status::NoSpace),
        }
    }
}

/// What a move of a filter to a location is about.
struct Selected<'a> {
    /// The entries that are not there, in the index's order.
    entries: Vec<&'a Entry>,
    /// Those of them that can be moved as the drives are now, and how many no connected drive has or are on one
    /// that nothing can be written to: `relocate` refuses these.
    moves: Vec<&'a Entry>,
    away: usize,
    readonly: usize,
    /// The location on a drive, and how it is attached; `None`: the internal collection.
    target: Option<(&'a Place, &'a Attached)>,
}

impl Selected<'_> {
    /// The room `moves` need at the target.
    fn need(&self) -> u64 {
        room::need(
            self.moves.iter().copied(),
            self.target.map(|(_, at)| at.disk),
        )
    }

    /// The one location `moves` are at; "" when they are at several, and when there are none.
    fn from(&self) -> String {
        let mut places = self.moves.iter().map(|e| e.location());
        match places.next() {
            Some(first) if places.all(|place| place == first) => first.to_owned(),
            _ => String::new(),
        }
    }
}

/// The entries of `filter` that are not at `location`, and that location. `InvalidArgument` for a location of
/// neither form, `Failed` for an index that could not be read, `NotFound` for a location that is not there,
/// `Unavailable` when its drive is not and `ReadOnly` when nothing can be written to it. One pass over the index, and no drive is asked. The one answer to which
/// games a move is about: [`asked`] and [`counted`] both take it.
fn selected<'a>(
    c: &'a Collection,
    filter: &ManageFilter,
    location: &str,
) -> Result<Selected<'a>, Status> {
    if !ruya_ids::valid_location_id(location) {
        return Err(Status::InvalidArgument);
    }
    let index = c.index()?;
    let target = match location {
        INTERNAL_LOCATION => None,
        id => {
            let place = index.places().iter().find(|p| p.id == id);
            let place = place.ok_or(Status::NotFound)?;
            let at = c.presence().at(id).ok_or(Status::Unavailable)?;
            if at.read_only {
                return Err(Status::ReadOnly);
            }
            Some((place, at))
        }
    };
    let is_here = |e: &Entry| c.reach(e).is_here();
    let at = target.map(|(place, _)| place.id.as_str());
    let goes = |e: &&Entry| e.place() != at && filter.takes(e, &is_here);
    let entries: Vec<&Entry> = index.all().iter().filter(goes).collect();
    let here = entries.iter().copied().filter(|e| is_here(e));
    let is_locked = |e: &&Entry| {
        let at = e.place().and_then(|id| c.presence().at(id));
        at.is_some_and(|at| at.read_only)
    };
    let (locked, moves): (Vec<&Entry>, Vec<&Entry>) = here.partition(is_locked);
    Ok(Selected {
        away: entries.len() - locked.len() - moves.len(),
        readonly: locked.len(),
        entries,
        moves,
        target,
    })
}

/// What a move of `filter` to `location` moves, `None` when nothing has to; refused as [`selected`] says, and
/// `Unavailable` when none of the entries can be moved now.
pub fn asked(
    c: &Collection,
    filter: &ManageFilter,
    location: &str,
) -> Result<Option<Asked>, Status> {
    let s = selected(c, filter, location)?;
    if s.entries.is_empty() {
        return Ok(None);
    }
    if s.moves.is_empty() {
        return Err(Status::Unavailable);
    }
    let place = s.target.map(|(place, _)| place);
    Ok(Some(Asked {
        need: s.need(),
        from: s.from(),
        on: s.target.map(|(_, at)| at.mounted()),
        target: place.map(|place| place.id.clone()),
        title: place.map(|place| place.name.clone()).unwrap_or_default(),
        entries: s.entries.into_iter().cloned().collect(),
    }))
}

/// `CountMove`: what the player is told before a move.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Counted {
    /// The entries that would be moved, and the bytes of their files.
    pub entries: u32,
    pub bytes: u64,
    /// The room they need at the target (`room.rs`).
    pub need: u64,
    /// The entries that stay where they are, because no connected drive has them.
    pub away: u32,
    /// The entries that stay where they are, because nothing can be written to their drive.
    pub readonly: u32,
    /// The one location `entries` are at; "" when there are several, or no entries.
    pub from: String,
}

/// The entries [`asked`] takes for the same `filter` and `location`, counted by what the job does with them as
/// the drives are now (`relocate` refuses those of a drive that is away or read-only); refused as that is.
pub fn counted(c: &Collection, filter: &ManageFilter, location: &str) -> Result<Counted, Status> {
    let s = selected(c, filter, location)?;
    let count = |n: usize| u32::try_from(n).unwrap_or(u32::MAX);
    Ok(Counted {
        entries: count(s.moves.len()),
        bytes: bytes_of(s.moves.iter().copied()),
        need: s.need(),
        away: count(s.away),
        readonly: count(s.readonly),
        from: s.from(),
    })
}

/// The bytes of the files of `entries`.
fn bytes_of<'a>(entries: impl IntoIterator<Item = &'a Entry>) -> u64 {
    entries
        .into_iter()
        .fold(0, |sum, e| sum.saturating_add(e.bytes()))
}

/// The job `id` of the table, which runs, and what its engine works on.
pub struct MoveJob<'a, C, S> {
    pub shared: &'a Shared,
    pub jobs: &'a Jobs,
    pub id: &'a str,
    pub control: &'a Control,
    /// The internal collection.
    pub fs: &'a mut C,
    pub drives: &'a S,
    pub store: &'a mut dyn StateStore,
    /// The bytes free for the internal collection.
    pub free_bytes: &'a dyn Fn() -> io::Result<u64>,
    /// The entries of one batch are at their new place (`EntriesChanged`'s `changed`).
    pub announce: &'a dyn Fn(Vec<String>),
    pub limits: Limits,
}

impl<C: CollectionFs, S: DriveSource> MoveJob<'_, C, S> {
    /// Move what was `asked` and end the job; `clock` is the time in Unix seconds.
    pub fn run(self, asked: Asked, clock: &dyn Fn() -> i64) {
        let progress = RefCell::new(Progress {
            jobs: self.jobs,
            id: self.id,
            begun: Instant::now(),
            rate: Rate::default(),
            copied: 0,
            behind: 0,
        });
        let tell = |told| {
            let moved = progress.borrow_mut().note(told);
            if let Some(ids) = moved {
                (self.announce)(ids);
            }
        };
        let job = Move {
            shared: self.shared,
            fs: self.fs,
            drives: self.drives,
            store: self.store,
            control: self.control,
            free_bytes: self.free_bytes,
            tell: &tell,
            limits: self.limits,
        };
        let (status, reason) = match relocate(job, asked.entries, asked.target.as_deref()) {
            Ended::Done => (STATUS_OK, ""),
            Ended::Cancelled => (STATUS_CANCELLED, ""),
            Ended::Failed(reason) => (STATUS_FAILED, reason),
        };
        self.jobs.finish(self.id, status, reason, clock());
    }
}

/// What the job has told so far (module docs).
struct Progress<'a> {
    jobs: &'a Jobs,
    id: &'a str,
    begun: Instant,
    rate: Rate,
    /// The bytes that were copied and those that were read back.
    copied: u64,
    /// The same, and those of the refused games that never will be.
    behind: u64,
}

impl Progress<'_> {
    /// Write `told` into the job; the entries of a batch that is at its new place, to be announced.
    fn note(&mut self, told: Told) -> Option<Vec<String>> {
        match told {
            Told::Bytes(n) => {
                self.copied = self.copied.saturating_add(n);
                self.behind = self.behind.saturating_add(n);
                self.go_on();
                None
            }
            Told::Refused {
                problem,
                file,
                member,
                left,
                ..
            } => {
                self.behind = self.behind.saturating_add(left);
                self.jobs.update(self.id, false, |job| {
                    job.refusals.add(problem, &file, &member)
                });
                self.go_on();
                None
            }
            Told::Moved { ids, bytes } => {
                self.jobs
                    .update(self.id, true, |job| job.moved_batch(ids.len(), bytes));
                Some(ids)
            }
        }
    }

    fn go_on(&mut self) {
        let now = u64::try_from(self.begun.elapsed().as_millis()).unwrap_or(u64::MAX);
        let (behind, copied, rate) = (self.behind / 2, self.copied / 2, &mut self.rate);
        self.jobs
            .update(self.id, false, |job| job.copied(behind, copied, rate, now));
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use super::*;
    use crate::index::EntryState;
    use crate::jobs::tests::{recorded, NOW};
    use crate::jobs::{Change, RomJob, PHASE_COPY, REASON_COLLECTION};
    use crate::locations::tests::BLOCK;
    use crate::relocate::tests::Bench;
    use crate::testsupport::{PLACE, PLACE2};
    use ruya_jobs::record::{REASON_INTERRUPTED, ROM_MOVE};

    /// What `Move` finds for the games `ids` (none: every one) in the bench's index.
    fn asked_for(b: &Bench, ids: &[&String], location: &str) -> Result<Option<Asked>, Status> {
        let ids = (!ids.is_empty()).then(|| ids.iter().map(|id| (*id).clone()).collect());
        let filter = ManageFilter::new(None, ids, None, None).unwrap();
        asked(&b.w.collection.read().unwrap(), &filter, location)
    }

    /// What a job of `asked` did: its last state, what was announced, and each change of it.
    struct Did {
        job: RomJob,
        batches: Vec<Vec<String>>,
        changes: Vec<Change>,
        /// What the table on the disk says after a crash at the first batch's announcement.
        crashed: Option<RomJob>,
    }

    /// The job runs as on its thread; `at_a_batch` is called when one is announced.
    fn run(b: &mut Bench, asked: Asked, at_a_batch: &dyn Fn(&Bench, &Jobs, &str)) -> Did {
        let free = b.w.free;
        run_with(b, asked, at_a_batch, &|| Ok(free))
    }

    /// [`run`] with `free_bytes` telling what is free in the console.
    fn run_with(
        b: &mut Bench,
        asked: Asked,
        at_a_batch: &dyn Fn(&Bench, &Jobs, &str),
        free_bytes: &dyn Fn() -> io::Result<u64>,
    ) -> Did {
        let state = tempfile::tempdir().unwrap();
        let (jobs, seen) = recorded(state.path());
        let (id, control) = jobs
            .start(ROM_MOVE, "p1", asked.goes(), asked.bytes(), NOW)
            .unwrap();
        let shared = Arc::clone(&b.w.collection);
        let batches = RefCell::new(Vec::new());
        let crashed = RefCell::new(None);
        let mut fs = crate::fsio::CollectionDir::open(b.w.coll.path()).unwrap();
        let mut store = crate::fsio::StateDir::open(b.w.state.path()).unwrap();
        let job = MoveJob {
            shared: &shared,
            jobs: &jobs,
            id: &id,
            control: &control,
            fs: &mut fs,
            drives: &b.drives,
            store: &mut store,
            free_bytes,
            announce: &|ids| {
                if batches.borrow().is_empty() {
                    let (again, _) = recorded(state.path());
                    *crashed.borrow_mut() = again.table().unwrap().get(&id).cloned();
                }
                batches.borrow_mut().push(ids);
                at_a_batch(b, &jobs, &id);
            },
            limits: b.limits,
        };
        job.run(asked, &|| NOW + 9);
        let job = jobs.table().unwrap().get(&id).unwrap().clone();
        let changes = seen.lock().unwrap().clone();
        Did {
            job,
            batches: batches.into_inner(),
            changes,
            crashed: crashed.into_inner(),
        }
    }

    fn nothing(_: &Bench, _: &Jobs, _: &str) {}

    /// Three batches: each is announced once, with its ids and after the table has it, so a crash there leaves a
    /// job that is interrupted and counts what moved. The counts and the bytes are whole at the end.
    #[test]
    fn each_batch_is_written_down_and_announced_once() {
        let mut b = Bench::new();
        b.limits.sets = 1;
        let asked = asked_for(&b, &[], PLACE).unwrap().unwrap();
        assert_eq!(asked.target.as_deref(), Some(PLACE));
        assert!(!asked.title.is_empty(), "the name of the drive");
        let (title, bytes) = (asked.title.clone(), asked.bytes());
        let route = (INTERNAL_LOCATION, PLACE);
        let first = asked.entries[0].clone();
        let did = run(&mut b, asked, &nothing);
        b.whole("moved");
        assert_eq!(did.batches.len(), 3);
        assert!(did.batches.iter().all(|ids| ids.len() == 1));
        let job = &did.job;
        assert_eq!((job.kind, job.title.as_str()), (ROM_MOVE, title.as_str()));
        assert_eq!((job.from.as_str(), job.location.as_str()), route);
        assert_eq!((job.status.as_str(), job.reason.as_str()), (STATUS_OK, ""));
        assert_eq!((job.moved, job.bytes_moved), (3, bytes));
        assert_eq!((job.bytes_done, job.bytes_total), (bytes, bytes));
        assert!(job.refusals.named().is_empty());

        let crashed = did.crashed.unwrap();
        assert_eq!(crashed.reason, REASON_INTERRUPTED);
        assert_eq!((crashed.kind, crashed.moved), (ROM_MOVE, 1));
        assert_eq!(crashed.bytes_moved, first.bytes());
        // The service that starts again reads where they came from, though a part of them is not there now.
        assert_eq!((crashed.from.as_str(), crashed.location.as_str()), route);

        // While it runs: always copying, its bytes only grow, and it counts nothing yet.
        let mut done = 0;
        for change in did.changes.iter().filter(|c| !c.last) {
            let of = |key: &str| u64::try_from(&*change.record[key]).unwrap();
            let phase = <&str>::try_from(&*change.record["phase"]).unwrap();
            assert_eq!((phase, of("bytes_moved")), (PHASE_COPY, 0));
            let word = |key: &str| <&str>::try_from(&*change.record[key]).unwrap();
            assert_eq!((word("from"), word("location")), route, "from the start on");
            assert!(of("bytes_done") >= done && of("bytes_done") <= bytes);
            done = of("bytes_done");
        }
    }

    /// A game that is refused is a problem by the name of its first file, the others move, and the bytes
    /// reach the total, though nothing or only a part of it was copied.
    #[test]
    fn a_refused_game_is_a_problem_and_is_behind_the_job() {
        let mut b = Bench::new();
        // The set has no room, by one byte: its six small files, 74 clusters, 5 of its folder and one of its system's.
        b.drives.free.set(Some((6 + 74 + 5 + 1) * BLOCK - 1));
        // The last byte of the file with a header is another one: found when all of it is copied.
        let head = b.w.path(&format!("nes/{}/Head.nes", b.headed));
        let mut bytes = std::fs::read(&head).unwrap();
        *bytes.last_mut().unwrap() ^= 1;
        std::fs::write(&head, bytes).unwrap();
        let asked = asked_for(&b, &[], PLACE).unwrap().unwrap();
        let total = asked.bytes();
        let did = run(&mut b, asked, &nothing);
        let named = did.job.refusals.named().iter();
        let named: Vec<_> = named
            .map(|p| (p.code.name(), p.file.as_str(), p.member.as_str()))
            .collect();
        assert_eq!(
            named,
            [
                ("no-space", "Game.m3u", ""),
                ("source-changed", "Head.nes", "Head.nes")
            ]
        );
        assert_eq!(did.job.status, STATUS_OK);
        assert_eq!(did.job.moved, 1);
        assert_eq!((did.job.bytes_done, did.job.bytes_total), (total, total));
        assert_eq!(did.batches.concat().len(), did.job.moved as usize);
    }

    /// What was copied of a refused game counts once: right after the refusal the job is exactly that game further,
    /// and the larger one after it is still to come.
    #[test]
    fn a_refused_game_is_behind_the_job_once() {
        let mut b = Bench::new();
        let head = b.w.path(&format!("nes/{}/Head.nes", b.headed));
        let mut bytes = std::fs::read(&head).unwrap();
        *bytes.last_mut().unwrap() ^= 1;
        let size = bytes.len() as u64;
        std::fs::write(&head, bytes).unwrap();
        let mut asked = asked_for(&b, &[], PLACE).unwrap().unwrap();
        let headed = b.headed.clone();
        asked.entries.sort_by_key(|e| e.id != headed);
        let did = run(&mut b, asked, &nothing);
        let done = |c: &Change| u64::try_from(&*c.record["bytes_done"]).unwrap();
        let refused = did.changes.iter().map(done).find(|done| *done > size / 2);
        assert_eq!(refused, Some(size));
        assert_eq!(did.job.refusals.named().len(), 1);
    }

    /// A cancel, and the drive that leaves, after the first batch: how the job ends, and that it counts what is
    /// moved, which stays so.
    #[test]
    fn a_job_that_stops_keeps_and_counts_what_moved() {
        for (status, reason) in [
            (STATUS_CANCELLED, ""),
            (STATUS_FAILED, "drive-gone"),
            (STATUS_FAILED, REASON_COLLECTION),
        ] {
            let mut b = Bench::new();
            b.limits.sets = 1;
            let asked = asked_for(&b, &[], PLACE).unwrap().unwrap();
            let did = run(&mut b, asked, &|b, jobs, id| match reason {
                "" => assert_eq!(jobs.cancel(id, "p1", false), Status::Ok),
                REASON_COLLECTION => {
                    // A plan that does not read is never written over.
                    std::fs::write(b.w.state.path().join("pending.json"), "?").unwrap();
                }
                _ => drop(b.drives.mounts.borrow_mut().remove("STICK")),
            });
            let ended = (did.job.status.as_str(), did.job.reason.as_str());
            assert_eq!(ended, (status, reason));
            assert_eq!((did.job.moved, did.batches.len()), (1, 1), "{reason}");
            assert!(did.job.bytes_done < did.job.bytes_total);
            let index = b.w.reread();
            let there = index.all().iter().filter(|e| e.place() == Some(PLACE));
            assert_eq!((there.count(), index.len()), (1, 3), "{reason}");
        }
    }

    /// The filter is ManageList's, an entry that is at the target is left out, and what the target is decides
    /// before anything starts; no drive is opened for it.
    #[test]
    fn what_a_call_moves_is_read_from_the_index_alone() {
        let mut b = Bench::new();
        let ids = |a: Result<Option<Asked>, Status>| -> Vec<String> {
            let a = a.unwrap().map(|a| a.entries).unwrap_or_default();
            a.into_iter().map(|e| e.id).collect()
        };
        let small = b.small.clone();
        let asked_small = asked_for(&b, &[&small], PLACE).unwrap().unwrap();
        run(&mut b, asked_small, &nothing);

        let opens = b.drives.opens.get();
        assert_eq!(ids(asked_for(&b, &[], PLACE)).len(), 2, "one is there");
        assert_eq!(asked_for(&b, &[&small], PLACE), Ok(None));
        assert_eq!(ids(asked_for(&b, &[], PLACE2)).len(), 3);
        let back = asked_for(&b, &[], INTERNAL_LOCATION).unwrap().unwrap();
        assert_eq!((back.title.as_str(), back.target.as_deref()), ("", None));
        assert_eq!(back.entries.len(), 1);
        let of =
            |filter: ManageFilter| ids(asked(&b.w.collection.read().unwrap(), &filter, PLACE2));
        let at = |place: &str| ManageFilter::new(None, None, Some(place.into()), None).unwrap();
        assert_eq!(of(at(PLACE)), std::slice::from_ref(&small));
        let nes = ManageFilter::new(Some("nes".into()), None, None, None).unwrap();
        assert_eq!(of(nes).len(), 2);
        let needs = ManageFilter::new(None, None, None, Some(EntryState::NeedsSystem)).unwrap();
        assert_eq!(of(needs), [b.discs.clone()]);

        assert_eq!(asked_for(&b, &[], "STICK"), Err(Status::InvalidArgument));
        assert_eq!(asked_for(&b, &[], &"9".repeat(32)), Err(Status::NotFound));
        let presence = |change: &dyn Fn(&mut crate::locations::Presence)| {
            b.w.collection.change_presence(|p| change(p)).unwrap();
        };
        let mut at =
            b.w.collection
                .read()
                .unwrap()
                .presence()
                .at(PLACE)
                .unwrap()
                .clone();
        at.read_only = true;
        presence(&|p| p.attach(PLACE, at.clone()));
        assert_eq!(asked_for(&b, &[], PLACE), Err(Status::ReadOnly));
        presence(&|p| p.detach(PLACE, &at.seen));
        assert_eq!(asked_for(&b, &[], PLACE), Err(Status::Unavailable));
        assert_eq!(b.drives.opens.get(), opens, "a drive was opened");
    }

    /// The card's numbers are the job's (RUY-2290): for every filter and target, `counted` and `asked` name the
    /// same entries or refuse alike, with the games that need a system and without those at the target. The ones
    /// no connected drive has are `away` alone, and `from` is one place or none.
    #[test]
    fn the_count_is_of_the_entries_a_move_takes() {
        let mut b = Bench::new();
        let small = b.small.clone();
        let there = asked_for(&b, &[&small], PLACE).unwrap().unwrap();
        run(&mut b, there, &nothing);
        // `of`: (entries, away, from) of every entry's move to the other drive.
        let agree = |b: &Bench, what: &str| {
            let c = b.w.collection.read().unwrap();
            let texts = |list: &[&str]| -> Vec<Option<String>> {
                let some = list.iter().map(|s| Some((*s).to_owned()));
                std::iter::once(None).chain(some).collect()
            };
            let ids = [
                None,
                Some(vec![small.clone()]),
                Some(vec![small.clone(), b.discs.clone(), "9".repeat(32)]),
                Some(vec!["9".repeat(32)]),
            ];
            let states = [
                None,
                Some(EntryState::Unidentified),
                Some(EntryState::NeedsSystem),
                Some(EntryState::Unavailable),
            ];
            let mut moves = 0;
            for system in texts(&["nes", "psx"]) {
                for ids in &ids {
                    for place in texts(&[INTERNAL_LOCATION, PLACE, PLACE2]) {
                        for state in states {
                            let filter = ManageFilter::new(
                                system.clone(),
                                ids.clone(),
                                place.clone(),
                                state,
                            )
                            .unwrap();
                            for to in [INTERNAL_LOCATION, PLACE, PLACE2, &"9".repeat(32), "STICK"] {
                                let asked = asked(&c, &filter, to);
                                let counted = counted(&c, &filter, to);
                                let what = format!("{what}: {filter:?} to {to}");
                                let (asked, counted) = match (asked, counted) {
                                    (Ok(asked), Ok(counted)) => (asked, counted),
                                    // None of them can go: Move refuses, and the card has the numbers for why.
                                    (Err(Status::Unavailable), Ok(c)) => {
                                        assert_eq!(
                                            (c.entries, c.bytes, c.need),
                                            (0, 0, 0),
                                            "{what}"
                                        );
                                        assert!(c.away + c.readonly > 0, "{what}");
                                        continue;
                                    }
                                    (asked, counted) => {
                                        assert_eq!(asked.err(), counted.err(), "{what}");
                                        continue;
                                    }
                                };
                                let need = asked.as_ref().map_or(0, |a| a.need);
                                assert_eq!(counted.need, need, "{what}");
                                let from = asked.as_ref().map_or("", |a| a.goes().from);
                                assert_eq!(counted.from, from, "{what}");
                                let all = asked.map(|a| a.entries).unwrap_or_default();
                                let (here, away): (Vec<Entry>, Vec<Entry>) =
                                    all.into_iter().partition(|e| c.reach(e).is_here());
                                let n = |list: &[Entry]| list.len() as u32;
                                let bytes: u64 = here.iter().map(Entry::bytes).sum();
                                assert_eq!(
                                    (counted.entries, counted.bytes, counted.away),
                                    (n(&here), bytes, n(&away)),
                                    "{what}"
                                );
                                let one = here.first().map_or("", Entry::location);
                                let one = here.iter().all(|e| e.location() == one).then_some(one);
                                assert_eq!(counted.from, one.unwrap_or_default(), "{what}");
                                moves += here.len() + away.len();
                            }
                        }
                    }
                }
            }
            assert!(moves > 0, "{what}: nothing would be moved");
            let every = ManageFilter::new(None, None, None, None).unwrap();
            let c = counted(&c, &every, PLACE2).unwrap();
            assert_eq!(c.readonly, 0, "{what}");
            (c.entries, c.away, c.from)
        };
        let all = |from: &str, entries, away| (entries, away, from.to_owned());
        assert_eq!(agree(&b, "all there"), all("", 3, 0), "from two places");

        let shared = Arc::clone(&b.w.collection);
        let at = shared.read().unwrap().presence().at(PLACE).unwrap().clone();
        let change = |change: &dyn Fn(&mut crate::locations::Presence)| {
            shared.change_presence(|p| change(p)).unwrap();
        };
        // Its folder is gone from the drive that is there, then the drive is away.
        let mut gone = at.clone();
        gone.gone.insert(small.clone());
        change(&|p| p.attach(PLACE, gone.clone()));
        assert_eq!(agree(&b, "gone"), all(INTERNAL_LOCATION, 2, 1));
        change(&|p| p.detach(PLACE, &at.seen));
        assert_eq!(agree(&b, "away"), all(INTERNAL_LOCATION, 2, 1));
    }

    /// The card's numbers are what the job then does (RUY-2290): of one selection with a game that can go, one
    /// that is at the target already and one on another drive, for each way that drive can be. The job moves
    /// `entries` and `bytes`, and its problems are the `away` and `readonly` ones.
    #[test]
    fn the_count_is_what_the_job_moves() {
        type Prepare = fn(&mut Bench);
        let ways: [(&str, Prepare, [u32; 3], &[&str]); 4] = [
            ("there", |_| (), [2, 0, 0], &[]),
            (
                "away",
                |b| {
                    b.drives.mounts.borrow_mut().remove("STICK");
                },
                [1, 1, 0],
                &["drive-gone"],
            ),
            (
                "read-only",
                |b| {
                    b.drives.locked.borrow_mut().insert("STICK".into());
                },
                [1, 0, 1],
                &["drive-read-only"],
            ),
            (
                "folder gone",
                |b| {
                    let set = b.drives.home("STICK").join("nes").join(&b.small);
                    std::fs::remove_dir_all(set).unwrap();
                },
                [1, 1, 0],
                &["source-changed"],
            ),
        ];
        for (what, prepare, [entries, away, readonly], problems) in ways {
            let mut b = Bench::new();
            let (small, headed) = (b.small.clone(), b.headed.clone());
            for (id, to) in [(&small, PLACE), (&headed, PLACE2)] {
                let asked = asked_for(&b, &[id], to).unwrap().unwrap();
                run(&mut b, asked, &nothing);
            }
            prepare(&mut b);
            // The drives are plugged in again, so that the service sees them as they are now.
            crate::locations::tests::see(&b.w.collection, &[]);
            b.attach();
            let every = ManageFilter::new(None, None, None, None).unwrap();
            let count =
                |b: &Bench, to: &str| counted(&b.w.collection.read().unwrap(), &every, to).unwrap();
            let told = count(&b, PLACE2);
            assert_eq!(
                (told.entries, told.away, told.readonly),
                (entries, away, readonly),
                "{what}"
            );
            let from = if entries == 1 { INTERNAL_LOCATION } else { "" };
            assert_eq!(told.from, from, "{what}");

            let asked = asked_for(&b, &[], PLACE2).unwrap().unwrap();
            let job = run(&mut b, asked, &nothing).job;
            assert_eq!(job.status, STATUS_OK, "{what}");
            let moved = (u64::from(told.entries), told.bytes);
            assert_eq!((job.moved.into(), job.bytes_moved), moved, "{what}");
            let named = job.refusals.named().iter();
            let named: Vec<&str> = named.map(|p| p.code.name()).collect();
            assert_eq!(named, problems, "{what}");

            // Only the game that cannot go is left: `entries` is 0, and there is no job for it.
            let left = count(&b, PLACE2);
            assert_eq!(
                (left.entries, left.bytes, left.from.as_str()),
                (0, 0, ""),
                "{what}"
            );
            assert_eq!((left.away, left.readonly), (away, readonly), "{what}");
            let none = match problems {
                [] => Ok(None),
                _ => Err(Status::Unavailable),
            };
            assert_eq!(asked_for(&b, &[], PLACE2), none, "{what}");
        }
    }

    /// The room of a call (RUY-2307): with one byte less than the card's `need` nothing is moved, with it every game
    /// goes, to a drive and to the console, where the import's reserve stays free. A drive that is another one by
    /// then is `Unavailable`, a console that does not say its space `Failed`.
    #[test]
    fn a_move_without_room_for_all_is_refused() {
        let mut b = Bench::new();
        let room = |b: &Bench, asked: &Asked, free: u64| asked.check_room(&b.drives, &|| Ok(free));
        let need = |b: &Bench, to: &str| {
            let every = ManageFilter::new(None, None, None, None).unwrap();
            counted(&b.w.collection.read().unwrap(), &every, to)
                .unwrap()
                .need
        };
        let out = asked_for(&b, &[], PLACE).unwrap().unwrap();
        let on_the_drive = need(&b, PLACE);
        assert!(on_the_drive > out.bytes());
        b.drives.free.set(Some(on_the_drive - 1));
        assert_eq!(room(&b, &out, u64::MAX), Err(Status::NoSpace));
        b.drives.free.set(Some(on_the_drive));
        assert_eq!(room(&b, &out, 0), Ok(()));
        let job = run(&mut b, out.clone(), &nothing).job;
        assert_eq!((job.moved, job.refusals.named().len()), (3, 0));

        let back = asked_for(&b, &[], INTERNAL_LOCATION).unwrap().unwrap();
        let inside = need(&b, INTERNAL_LOCATION);
        assert!(inside > back.bytes());
        let free = inside + ruya_ids::ROM_RESERVE_BYTES;
        assert_eq!(room(&b, &back, free - 1), Err(Status::NoSpace));
        assert_eq!(room(&b, &back, free), Ok(()));
        let unread = back.check_room(&b.drives, &|| Err(io::Error::other("no")));
        assert_eq!(unread, Err(Status::Failed));
        b.drives.mounts.borrow_mut().remove("STICK");
        assert_eq!(room(&b, &out, u64::MAX), Err(Status::Unavailable));
    }

    /// The bytes the files and folders below `dir` take in the console, by whole blocks.
    fn taken(dir: &std::path::Path) -> u64 {
        let entries = std::fs::read_dir(dir).unwrap().map(Result::unwrap);
        let of = |e: std::fs::DirEntry| match e.file_type().unwrap().is_dir() {
            true => taken(&e.path()),
            false => e.metadata().unwrap().len().div_ceil(4096) * 4096,
        };
        4096 + entries.map(of).sum::<u64>()
    }

    /// What a move takes of the console's room falls while it runs, by its files, their folders and its plan. With
    /// just the `need` that Move asks for every game still goes, the last one too, in one batch and in many.
    #[test]
    fn a_move_to_the_console_has_room_to_its_last_game() {
        for sets in [1, 256] {
            let mut b = Bench::new();
            let out = asked_for(&b, &[], PLACE).unwrap().unwrap();
            run(&mut b, out, &nothing);
            b.limits.sets = sets;
            let back = asked_for(&b, &[], INTERNAL_LOCATION).unwrap().unwrap();
            let free = back.need + ruya_ids::ROM_RESERVE_BYTES;
            let folders = [b.w.coll.path().to_owned(), b.w.state.path().to_owned()];
            let now = move || folders.iter().map(|f| taken(f)).sum::<u64>();
            let before = now();
            let least = std::cell::Cell::new(free);
            let left = || {
                let left = free - now().saturating_sub(before);
                least.set(least.get().min(left));
                Ok(left)
            };
            assert_eq!(back.check_room(&b.drives, &left), Ok(()));
            let job = run_with(&mut b, back, &nothing, &left).job;
            assert_eq!((job.moved, job.refusals.named().len()), (3, 0), "{sets}");
            assert!(least.get() < free, "the job saw it fall");
        }
    }

    /// Whoever has one of the games open keeps all of them where they are, also one that no drive has now; a game
    /// that is open and not of the selection, or at the target already, does not.
    #[test]
    fn a_move_of_an_open_game_is_refused() {
        let mut b = Bench::new();
        let (small, headed) = (b.small.clone(), b.headed.clone());
        let there = asked_for(&b, &[&small], PLACE).unwrap().unwrap();
        run(&mut b, there, &nothing);
        let holder = || crate::marks::Holder::new(":1.5", "one").unwrap();
        let hold = |id: &String| {
            b.w.collection.set_held(holder(), vec![id.clone()]).unwrap();
        };
        let closed = |ids: &[&String], to: &str| {
            let asked = asked_for(&b, ids, to).unwrap().unwrap();
            asked.check_closed(b.w.collection.marks())
        };
        hold(&headed);
        assert_eq!(closed(&[], PLACE), Err(Status::InUse));
        assert_eq!(closed(&[&b.discs], PLACE), Ok(()));
        hold(&small);
        assert_eq!(closed(&[], PLACE), Ok(()), "it is there already");
        assert_eq!(closed(&[], PLACE2), Err(Status::InUse));
        let at = b.w.collection.read().unwrap().presence().at(PLACE).cloned();
        let away =
            b.w.collection
                .change_presence(|p| p.detach(PLACE, &at.unwrap().seen));
        assert!(away.is_ok());
        assert_eq!(closed(&[], PLACE2), Err(Status::InUse), "it is away");
    }
}
