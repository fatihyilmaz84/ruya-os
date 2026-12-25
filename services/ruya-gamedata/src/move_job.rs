//! GameData1's `Move` as a job (ADR-048 A42 points 8 to 10, RUY-2277): what a call moves ([`asked`], from
//! the index in memory alone), and the job on its own thread ([`MoveJob`]), which has the engine
//! (`relocate.rs`) do it and writes down in the job table what the engine tells.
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
use crate::index::{is_location, Entry, ManageFilter, INTERNAL_LOCATION};
use crate::jobs::{Control, Jobs};
use crate::locations::DriveSource;
use crate::relocate::{relocate, Ended, Limits, Move, Told};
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
}

impl Asked {
    /// The job's title and the location it goes to.
    pub fn goes(&self) -> (&str, &str) {
        let location = self.target.as_deref().unwrap_or(INTERNAL_LOCATION);
        (&self.title, location)
    }

    /// The bytes of the files of every entry.
    pub fn bytes(&self) -> u64 {
        self.entries
            .iter()
            .fold(0, |sum, e| sum.saturating_add(e.bytes()))
    }
}

/// The entries of `filter` that are not at `location`, in the index's order; `None` when there are none.
/// `InvalidArgument` for a location of neither form, `Failed` for an index that could not be read,
/// `NotFound` for a location that is not there, `Unavailable` when its drive is not and `ReadOnly` when
/// nothing can be written to it. One pass over the index, and no drive is asked.
pub fn asked(
    c: &Collection,
    filter: &ManageFilter,
    location: &str,
) -> Result<Option<Asked>, Status> {
    if !is_location(location) {
        return Err(Status::InvalidArgument);
    }
    let index = c.index()?;
    let (target, title) = match location {
        INTERNAL_LOCATION => (None, String::new()),
        id => {
            let place = index.places().iter().find(|p| p.id == id);
            let place = place.ok_or(Status::NotFound)?;
            let at = c.presence().at(id).ok_or(Status::Unavailable)?;
            if at.read_only {
                return Err(Status::ReadOnly);
            }
            (Some(place.id.clone()), place.name.clone())
        }
    };
    let is_here = |e: &Entry| c.reach(e).is_here();
    let goes = |e: &&Entry| e.place() != target.as_deref() && filter.takes(e, &is_here);
    let entries: Vec<Entry> = index.all().iter().filter(goes).cloned().collect();
    Ok((!entries.is_empty()).then_some(Asked {
        entries,
        target,
        title,
    }))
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
        let state = tempfile::tempdir().unwrap();
        let (jobs, seen) = recorded(state.path());
        let (id, control) = jobs
            .start(ROM_MOVE, "p1", asked.goes(), asked.bytes(), NOW)
            .unwrap();
        let shared = Arc::clone(&b.w.collection);
        let batches = RefCell::new(Vec::new());
        let crashed = RefCell::new(None);
        let free = b.w.free;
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
            free_bytes: &|| Ok(free),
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
        let first = asked.entries[0].clone();
        let did = run(&mut b, asked, &nothing);
        b.whole("moved");
        assert_eq!(did.batches.len(), 3);
        assert!(did.batches.iter().all(|ids| ids.len() == 1));
        let job = &did.job;
        assert_eq!((job.kind, job.title.as_str()), (ROM_MOVE, title.as_str()));
        assert_eq!(job.location, PLACE);
        assert_eq!((job.status.as_str(), job.reason.as_str()), (STATUS_OK, ""));
        assert_eq!((job.moved, job.bytes_moved), (3, bytes));
        assert_eq!((job.bytes_done, job.bytes_total), (bytes, bytes));
        assert!(job.refusals.named().is_empty());

        let crashed = did.crashed.unwrap();
        assert_eq!(crashed.reason, REASON_INTERRUPTED);
        assert_eq!((crashed.kind, crashed.moved), (ROM_MOVE, 1));
        assert_eq!(crashed.bytes_moved, first.bytes());
        assert_eq!(crashed.location, PLACE);

        // While it runs: always copying, its bytes only grow, and it counts nothing yet.
        let mut done = 0;
        for change in did.changes.iter().filter(|c| !c.last) {
            let of = |key: &str| u64::try_from(&*change.record[key]).unwrap();
            let phase = <&str>::try_from(&*change.record["phase"]).unwrap();
            assert_eq!((phase, of("bytes_moved")), (PHASE_COPY, 0));
            let location = <&str>::try_from(&*change.record["location"]);
            assert_eq!(location, Ok(PLACE), "from the start on");
            assert!(of("bytes_done") >= done && of("bytes_done") <= bytes);
            done = of("bytes_done");
        }
    }

    /// A game that is refused is a problem by the name of its first file, the others move, and the bytes
    /// reach the total, though nothing or only a part of it was copied.
    #[test]
    fn a_refused_game_is_a_problem_and_is_behind_the_job() {
        let mut b = Bench::new();
        // The set has no room, by one byte: its six small files, 74 clusters and two folders.
        b.drives.free.set(Some((6 + 74 + 2) * BLOCK - 1));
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
}
