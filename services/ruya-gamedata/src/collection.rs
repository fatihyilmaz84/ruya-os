//! The calls of GameData1, without the bus: the systems, a page of entries, and the members of an
//! entry to open. The opening is behind `locations::Doors` (the read-only view and the drives, a fake
//! in tests), so the order of the checks and the all-or-nothing answer are tested on any host; it
//! happens after the lock ([`Collection::to_open`], then [`ToOpen::open`]), so a slow drive holds up
//! nobody else. Which drives are there (`locations::Presence`, ADR-048 A42) is under the same lock as
//! the index, and [`Collection::reach`] is what every call asks. The service
//! shares the collection between the bus and the mover as [`Shared`]: every call reads under one
//! read lock, so a page never sees half of a change. [`Shared::write`] is the one writer of the
//! index: the mover's new entries, Delete's removals, FixMatch's corrections (`manage.rs`),
//! SetSystem's filed entries (`set_system.rs`), the locations that are added and removed
//! (`location_changes.rs`) and the
//! identification's matches (`ident.rs`) are each an `index::Change` (the index file written first,
//! then the index in memory swapped, so the two never differ).
//!
//! **Lock order** (ADR-056; the service's one order, every thread takes its locks in it):
//! `Shared::placing` -> `Shared::job` -> `ArtStore::writer` (`art.rs`) -> `Shared::writer` -> the
//! collection's `RwLock` -> the art tokens' `RwLock` (`ArtStore::tokens`, read under the
//! collection's lock by the record replies, written after the writer's listing). A Delete holds the
//! job lock and takes the others in turn; a FixMatch of `match` and a SetSystem hold it and the art
//! writer while they write the index (`ArtStore::write_index_without`, ADR-048 A36 point 10); the
//! cover fetch (`covers.rs`) never takes the job lock and reads the collection under the art
//! writer, in the store's precondition. Every other lock (the missed covers' set, the sets a move
//! copies, the open games (`marks.rs`), `Tables`, `SettingsStore`, `Jobs`, `Scans`) is a leaf: nothing else is taken while it is
//! held; `Shared::look_is_owed` alone tries `job` under it, and never waits there. No lock is held across a helper connection (a table's or a cover's fetch). The wake
//! ([`Shared::on_wake`]) is sent with locks held: it only queues work for a thread that takes its
//! own locks. A panic with `placing` or `job` held does not end the changes: the next one takes the
//! lock over ([`taken_over`]).

use std::collections::{HashMap, HashSet};
use std::io;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, MutexGuard, OnceLock, RwLock, RwLockReadGuard, TryLockError};

use ruya_fd_door::open::Below;

use crate::changes::ChangedIds;
use crate::fsio::{poisoned, StateStore};
use crate::index::{
    Change, Entry, Filter, Index, ManageFilter, INTERNAL_LOCATION, MAX_INDEX, MAX_PAGE,
};
use crate::layout;
use crate::locations::{Doors, DriveFault, Mounted, News, Presence, Reach};
use crate::marks::{Holder, Marks};
use crate::status::Status;
use ruya_systems::{System, Systems};

/// The collection as the bus calls and the mover share it.
pub struct Shared {
    collection: RwLock<Collection>,
    /// One index write at a time, held while the index file is written, so the readers wait
    /// for the swap only, never for the file.
    writer: Mutex<()>,
    /// One change of the collection at a time: an import job (`mover::import` holds it from its
    /// first read to its last write), a Delete, a FixMatch or a SetSystem (`manage.rs`,
    /// `set_system.rs`, which never wait for it: `busy`). The plan in `pending.json` and each duplicate check see no other change.
    /// Readers never take it.
    job: Mutex<()>,
    /// One change of the drives at a time: an AddLocation or a RemoveLocation (`location_changes.rs`),
    /// a Delete or a SetSystem of an entry on a drive, and the look that carries out what the plan
    /// names there (`drive_sets.rs`). It is held while a drive is read and written, however slow that
    /// is, so nobody ever waits for it: another call is `busy`, and a look comes back later. Whoever lets
    /// go of it asks for that look ([`Placing`]).
    placing: Mutex<()>,
    /// The last index write is `IndexWrite::Unknown`, or the start could not flush the file: after a
    /// power cut it may not be what is in memory.
    unsure: AtomicBool,
    /// What the plan names in the internal collection was left alone until the index became sure again, or
    /// could not be settled when its change ended: `pending::settle_left` is due.
    left_inside: AtomicBool,
    /// Planned sets could not leave the plan, as somebody held `job`: whoever lets go of it asks for a look
    /// ([`Turn`]). Held while `job` is let go of, and while [`Shared::job_or_look_later`] tries it: so a try
    /// that fails is always seen by the one that kept it from the lock, and one that does not owes nothing.
    look_is_owed: Mutex<bool>,
    /// Somebody found `job` held in [`Shared::job`] and waits for it, or did.
    #[cfg(test)]
    pub(crate) has_waited: AtomicBool,
    /// The identification thread's one channel (`ident.rs`, ADR-056): told the systems of the
    /// unidentified entries a write added or changed (RUY-1418: an import's new entries, a
    /// SetSystem's entries filed under another system) and the covers to fetch (RUY-1797); none
    /// until the service sets it ([`Shared::on_wake`]).
    wake: OnceLock<Wake>,
    /// Asks the thread that looks for the locations' drives to look (`locations::run`); none until
    /// the service sets it ([`Shared::on_look`]).
    look: OnceLock<Box<dyn Fn() + Send + Sync>>,
    /// The sets a running move copies now ([`Shared::copy_guard`]).
    copying: Mutex<Option<Copying>>,
    /// Sends what a look, or the end of a change on a drive, changed of the presence; none until the
    /// service sets it ([`Shared::on_news`]).
    news: OnceLock<Box<dyn Fn(News) + Send + Sync>>,
    /// The games that are open.
    marks: Marks,
}

/// `Shared::job`, held by a change of the collection. When what a look or the end of a change settled could
/// not leave the plan for it ([`Shared::job_or_look_later`]), a look is asked for as it is let go of,
/// however long that took: an import can hold it for longer than a look tries.
#[must_use]
pub struct Turn<'a> {
    shared: &'a Shared,
    lock: Option<MutexGuard<'a, ()>>,
}

impl Drop for Turn<'_> {
    fn drop(&mut self) {
        let is_owed = {
            let mut owed = take(&self.shared.look_is_owed);
            // First, so that the look finds it free.
            drop(self.lock.take());
            std::mem::take(&mut *owed)
        };
        if is_owed {
            self.shared.look_again();
        }
    }
}

/// `Shared::placing`, held by a change of the drives. A look that found it taken left its drive for later,
/// and may have run out of tries since: so when a change lets go of it, whatever became of the change, a
/// look at the drives is asked for. A look itself holds the bare lock ([`Shared::try_placing_to_look`]):
/// it would ask for ever.
#[must_use]
pub struct Placing<'a> {
    shared: &'a Shared,
    lock: Option<MutexGuard<'a, ()>>,
}

impl Drop for Placing<'_> {
    fn drop(&mut self) {
        // First, so that the look finds it free.
        drop(self.lock.take());
        self.shared.look_again();
    }
}

/// The sets one batch of a move (`relocate.rs`) copies: the location they come to (`None`: the internal
/// collection, which no look settles) and their ids.
struct Copying {
    place: Option<String>,
    ids: HashSet<String>,
    /// A look passed them over.
    is_passed_over: bool,
}

/// The sets of a running copy are planned at their new place, and the index does not have them there yet:
/// to a look they are what a crash left. While this is held no look settles them
/// (`drive_sets::settle`, `pending::settle_inside`), also when the copy ends by a panic. When one passed
/// them over, another is asked for as it is let go of: whatever ends the copy may have left them planned.
#[must_use]
pub(crate) struct CopyGuard<'a>(&'a Shared);

impl Drop for CopyGuard<'_> {
    fn drop(&mut self) {
        let copying = take(&self.0.copying).take();
        if copying.is_some_and(|c| c.is_passed_over) {
            self.0.settle_inside_soon();
        }
    }
}

/// The work the identification thread is woken for (ADR-056: one typed channel, one thread).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Work {
    /// Identify these systems' unidentified entries (each once, sorted).
    Systems(Vec<String>),
    /// Fetch the box art of these entries, when they are identified and have none (`covers.rs`).
    Art(Vec<String>),
    /// Fetch the box art of every identified entry that has none: the start, artwork turned on,
    /// DeleteArtwork.
    ArtAll,
    /// Artwork was turned off: nothing is tried again by itself.
    ArtOff,
    /// The console is connected (Devices1): a waiting try is due.
    Connected,
}

/// What [`Shared`] tells the identification thread.
pub type Wake = Box<dyn Fn(Work) + Send + Sync>;

/// What became of an index write (`Shared::write`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum IndexWrite {
    /// Written and flushed, so that a power cut does not take it back, and swapped in.
    Written,
    /// Not written: the file on disk is the old one (refused, or the write failed before its
    /// rename).
    NotWritten(String),
    /// The write reported an error, and the new file is in place but perhaps not flushed, or could not
    /// be read back: after a power cut the file can be either one. The old index stays in memory, and
    /// nothing may be undone or removed on disk by either.
    Unknown(String),
}

impl Shared {
    pub fn new(collection: Collection) -> Shared {
        Shared {
            collection: RwLock::new(collection),
            writer: Mutex::new(()),
            job: Mutex::new(()),
            placing: Mutex::new(()),
            unsure: AtomicBool::new(false),
            left_inside: AtomicBool::new(false),
            look_is_owed: Mutex::new(false),
            #[cfg(test)]
            has_waited: AtomicBool::new(false),
            wake: OnceLock::new(),
            look: OnceLock::new(),
            copying: Mutex::new(None),
            news: OnceLock::new(),
            marks: Marks::default(),
        }
    }

    /// From now on [`Self::look_again`] calls `look`, which only asks a thread; set once.
    pub fn on_look(&self, look: Box<dyn Fn() + Send + Sync>) {
        if self.look.set(look).is_err() {
            eprintln!("ruya-gamedata: the locations' look is set already");
        }
    }

    /// Ask for a look at the locations' drives (`locations::look`): the volumes changed, an open found
    /// another mount than the attached one, a change of the drives ended ([`Placing`]), or what waited for
    /// `job` ([`Turn`]) or for an index that is sure ([`Self::write`]) can be done.
    pub fn look_again(&self) {
        if let Some(look) = self.look.get() {
            look();
        }
    }

    /// From now on [`Self::tell`] calls `tell`, which sends the signals; set once.
    pub fn on_news(&self, tell: Box<dyn Fn(News) + Send + Sync>) {
        if self.news.set(tell).is_err() {
            eprintln!("ruya-gamedata: the locations' news are set already");
        }
    }

    /// Announce `news` of a change that has no reply to carry them ([`Self::change_presence`]). Call it
    /// with no lock held.
    pub fn tell(&self, news: News) {
        if let Some(tell) = self.news.get() {
            tell(news);
        }
    }

    /// Make `change` of which locations are there, the one way to: what it changed for the entries and
    /// the locations, to be announced. In memory alone, so it holds nobody up.
    pub fn change_presence(&self, change: impl FnOnce(&mut Presence)) -> Result<News, Status> {
        let mut c = self.collection.write().map_err(poisoned)?;
        let c = &mut *c;
        let Ok(index) = &c.index else {
            change(&mut c.presence);
            return Ok(News::default());
        };
        let on_drives = || index.all().iter().filter(|e| e.place().is_some());
        let state = |p: &Presence| -> (Vec<bool>, Vec<Option<bool>>) {
            let read_only = |id| p.at(id).map(|at| at.read_only);
            (
                on_drives().map(|e| p.reach(e).is_here()).collect(),
                index.places().iter().map(|l| read_only(&l.id)).collect(),
            )
        };
        let (entries, places) = state(&c.presence);
        change(&mut c.presence);
        // A look that began before a location was removed must not attach it.
        c.presence.keep(index.places());
        let (entries_now, places_now) = state(&c.presence);
        let changed = on_drives()
            .zip(entries.iter().zip(&entries_now))
            .filter(|(_, (was, is))| was != is)
            .map(|(e, _)| e.id.clone())
            .collect();
        Ok(News {
            entries: ChangedIds {
                changed,
                ..ChangedIds::default()
            },
            locations: places != places_now,
        })
    }

    /// OpenEntry. An internal entry is opened under the read lock, so nothing the index still names is
    /// moved or deleted while it opens. An entry on a drive is opened without it, as a slow drive must
    /// not hold up the index: a change of the entry in between can make the open fail, and never opens
    /// anything but the members the index named, on the mount that was attached. A drive that is not
    /// the attached one is looked at again.
    ///
    /// From the lookup on the entry is open for `holder`, unless it does not open after all; `Busy` while a move
    /// writes its new place (`marks.rs`).
    pub fn open_entry<D: Doors>(
        &self,
        doors: &D,
        id: &str,
        holder: Option<&Holder>,
    ) -> Result<Vec<(String, D::Fd)>, Status> {
        let collection = self.read()?;
        let set = collection.to_open(id)?;
        let is_first = self.marks.open(holder, id)?;
        let opened = match set.on.is_none() {
            true => set.open(doors),
            false => {
                drop(collection);
                set.open(doors)
            }
        };
        if let (Err(_), true, Some(holder)) = (&opened, is_first, holder) {
            self.marks.not_opened(holder, id);
        }
        if matches!(opened, Err(Status::Unavailable)) {
            self.look_again();
        }
        opened
    }

    /// Which entries are open.
    pub fn marks(&self) -> &Marks {
        &self.marks
    }

    /// SetHeld: `ids` is all that `holder` has open; `InvalidArgument` for one that is not an entry id. The index is
    /// not asked: a mark of an entry it does not have holds nothing, and one that could not be read is no reason for
    /// ruya-platform to say it again and again.
    pub fn set_held(&self, holder: Holder, ids: Vec<String>) -> Result<(), Status> {
        if !ids.iter().all(|id| ruya_ids::valid_entry_id(id)) {
            return Err(Status::InvalidArgument);
        }
        self.marks.set(holder, ids.into_iter().collect());
        Ok(())
    }

    /// From now on the identification thread's work goes to `wake`, which queues it and takes no lock
    /// of the service (it is called with some held): every index write that adds or
    /// changes an unidentified entry sends their systems (after the write), and
    /// [`Self::wake_art`], [`Self::wake_art_all`] and [`Self::wake_art_off`] the covers; set once, a second call is
    /// ignored.
    pub fn on_wake(&self, wake: Wake) {
        if self.wake.set(wake).is_err() {
            eprintln!("ruya-gamedata: the identification wake is set already");
        }
    }

    /// Wake the identification of every system that has an unidentified entry now (the start, and
    /// artwork turned on); nothing when none has or no wake is set.
    pub fn wake_unidentified(&self) {
        let systems = match self.read() {
            Ok(c) => match c.index() {
                Ok(index) => unidentified_systems(index.all().iter()),
                Err(_) => return,
            },
            Err(_) => return,
        };
        self.wake_with(systems);
    }

    fn wake_with(&self, systems: Vec<String>) {
        if !systems.is_empty() {
            self.send(Work::Systems(systems));
        }
    }

    /// Wake the cover fetch of the entries `ids` (a FixMatch or a SetSystem, after their old art was
    /// removed: `ArtStore::write_index_without`); nothing for none.
    pub fn wake_art(&self, ids: Vec<String>) {
        if !ids.is_empty() {
            self.send(Work::Art(ids));
        }
    }

    /// Wake the cover fetch of every identified entry without art (the start, artwork turned on,
    /// DeleteArtwork). Call it with no lock held.
    pub fn wake_art_all(&self) {
        self.send(Work::ArtAll);
    }

    /// Tell the cover fetch that artwork was turned off. Call it with no lock held.
    pub fn wake_art_off(&self) {
        self.send(Work::ArtOff);
    }

    /// Tell the identification thread that the console is connected.
    pub fn wake_connected(&self) {
        self.send(Work::Connected);
    }

    fn send(&self, work: Work) {
        if let Some(wake) = self.wake.get() {
            wake(work);
        }
    }

    /// The collection under a read lock (`Failed` when a panic poisoned it).
    pub fn read(&self) -> Result<RwLockReadGuard<'_, Collection>, Status> {
        self.collection.read().map_err(poisoned)
    }

    /// The changes' lock for an import job: a second job waits for the first to end.
    pub fn job(&self) -> Result<Turn<'_>, Status> {
        #[cfg(test)]
        if try_lock(&self.job).is_err() {
            self.has_waited.store(true, Ordering::SeqCst);
        }
        Ok(self.turn(take(&self.job)))
    }

    /// The changes' lock for a Delete, a FixMatch or a SetSystem, which never wait: `Busy` while an import job
    /// or another change holds it. A change on a drive lets go of it while it reads and writes there, and
    /// takes it again, the same way, for the index write.
    pub fn try_job(&self) -> Result<Turn<'_>, Status> {
        Ok(self.turn(try_lock(&self.job)?))
    }

    fn turn<'a>(&'a self, lock: MutexGuard<'a, ()>) -> Turn<'a> {
        Turn {
            shared: self,
            lock: Some(lock),
        }
    }

    /// [`Self::try_job`] for the end of what was settled; when somebody holds the lock, and only then, a look
    /// is asked for once it is let go of.
    pub(crate) fn job_or_look_later(&self) -> Option<Turn<'_>> {
        let mut owed = take(&self.look_is_owed);
        let turn = self.try_job().ok();
        if turn.is_none() {
            *owed = true;
        }
        turn
    }

    /// The lock of a change of the drives: `Busy` while another one, or a look, is at work.
    pub fn try_placing(&self) -> Result<Placing<'_>, Status> {
        let lock = Some(self.try_placing_to_look()?);
        Ok(Placing { shared: self, lock })
    }

    /// The same lock for a look at the drives, which asks for no other look when it lets go of it.
    pub(crate) fn try_placing_to_look(&self) -> Result<MutexGuard<'_, ()>, Status> {
        try_lock(&self.placing)
    }

    /// [`Self::try_placing`] for a change of the entries `ids` when one of them is on a drive, before
    /// the changes' lock; `None` when none is.
    pub(crate) fn try_placing_for(&self, ids: &[String]) -> Result<Option<Placing<'_>>, Status> {
        let on_a_drive = {
            let c = self.read()?;
            let index = c.index()?;
            ids.iter()
                .any(|id| index.get(id).is_some_and(|e| e.place().is_some()))
        };
        on_a_drive.then(|| self.try_placing()).transpose()
    }

    /// From now on no look settles the sets of `ids` at the location `place`: a move copies them there. For one
    /// batch at a time, as one job runs at a time.
    pub(crate) fn copy_guard(
        &self,
        place: Option<&str>,
        ids: impl Iterator<Item = String>,
    ) -> CopyGuard<'_> {
        *take(&self.copying) = Some(Copying {
            place: place.map(str::to_owned),
            ids: ids.collect(),
            is_passed_over: false,
        });
        CopyGuard(self)
    }

    /// Whether a move copies the set `id` to the location `place` (`None`: the internal collection) now: a look
    /// that asks passes it over ([`CopyGuard`]).
    pub(crate) fn is_copied_to(&self, place: Option<&str>, id: &str) -> bool {
        let mut copying = take(&self.copying);
        let found = copying
            .as_mut()
            .filter(|c| c.place.as_deref() == place && c.ids.contains(id));
        found.map(|c| c.is_passed_over = true).is_some()
    }

    /// Whether the index file is known to be what is in memory: no folder is moved or removed by an
    /// index that the next start may read otherwise. The next write that succeeds makes it known again
    /// ([`Self::write`]). A write that ended by a panic left its lock poisoned, and nobody knows how far it came.
    pub(crate) fn index_is_sure(&self) -> bool {
        !self.unsure.load(Ordering::SeqCst) && !self.writer.is_poisoned()
    }

    /// Whether planned sets of the internal collection wait to be settled; they do not from now on, until
    /// [`Self::settle_inside_later`].
    pub(crate) fn take_left_inside(&self) -> bool {
        self.left_inside.swap(false, Ordering::SeqCst)
    }

    /// The next look settles what the plan names in the internal collection (`pending::settle_left`).
    pub fn settle_inside_later(&self) {
        self.left_inside.store(true, Ordering::SeqCst);
    }

    /// [`Self::settle_inside_later`], and ask for that look: a change could not settle its sets in the internal
    /// collection, or not take them out of the plan. Locks may be held: the look comes back when they are let
    /// go of ([`Turn`], [`Placing`]). While the index is not sure nothing is asked for, as no look could do
    /// anything: the write that makes it sure asks itself ([`Self::write`]).
    pub(crate) fn settle_inside_soon(&self) {
        if self.index_is_sure() {
            self.settle_inside_later();
            self.look_again();
        }
    }

    /// From now on the index file is in doubt ([`Self::index_is_sure`]): the start could not flush what it
    /// read (`pending::sweep`).
    pub fn doubt_index(&self) {
        self.unsure.store(true, Ordering::SeqCst);
    }

    /// Make `change` (`Index::with_change`): the new index is made under the read lock, written
    /// to `store` (atomically, `Index::to_json`, kept entries as they were read) with no lock held
    /// but the writers', then swapped in under the write lock. Refused with nothing written: an
    /// index that could not be read (`Err`: a corrupt index is never overwritten), and an index
    /// file that would be larger than `MAX_INDEX`. A write that reports an error is read back: the
    /// old text on disk is not written; the new one is `Unknown`, as the rename happened and its flush
    /// did not (a folder removed by it would be missing if a power cut brought the old index back); no
    /// answer is `Unknown` too. The first one that is written after that makes the file known again, and asks
    /// for the look that carries out what waited for it. Once written, the systems of the unidentified entries
    /// the change added or replaced go to the wake ([`Shared::on_unidentified`]).
    pub fn write(&self, change: Change, store: &mut dyn StateStore) -> IndexWrite {
        let touched = unidentified_systems(change.added.iter().chain(&change.replaced));
        let mut is_sure_again = false;
        let written = {
            let Ok(_writer) = self.writer.lock() else {
                return IndexWrite::NotWritten("a lock is poisoned".to_owned());
            };
            let written = self.write_index(change, store);
            // Under the writers' lock: of two writes the later one says whether the file is known.
            match written {
                IndexWrite::Written => is_sure_again = self.unsure.swap(false, Ordering::SeqCst),
                IndexWrite::Unknown(_) => self.unsure.store(true, Ordering::SeqCst),
                IndexWrite::NotWritten(_) => {}
            }
            written
        };
        if is_sure_again {
            self.left_inside.store(true, Ordering::SeqCst);
            self.look_again();
        }
        if written == IndexWrite::Written {
            self.wake_with(touched);
        }
        written
    }

    /// [`Self::write`]'s work, under the writers' lock.
    fn write_index(&self, change: Change, store: &mut dyn StateStore) -> IndexWrite {
        let poisoned_lock = || IndexWrite::NotWritten("a lock is poisoned".to_owned());
        let next = match self.read() {
            Ok(c) => c.with_change(change),
            Err(_) => return poisoned_lock(),
        };
        let (next, text) = match next {
            Ok(next) => next,
            Err(why) => return IndexWrite::NotWritten(why),
        };
        if let Err(e) = store.write_index(&text) {
            return match store.read_index() {
                Ok(Some(on_disk)) if on_disk == text => IndexWrite::Unknown(format!(
                    "the index write reported {e}: the new index is in place, but may not last"
                )),
                Ok(_) => IndexWrite::NotWritten(format!("the index was not written: {e}")),
                Err(again) => IndexWrite::Unknown(format!(
                    "the index write reported {e} and it cannot be read back: {again}"
                )),
            };
        }
        match self.collection.write() {
            Ok(mut c) => {
                c.index = Ok(next);
                IndexWrite::Written
            }
            // The file is the new one: the next start reads it.
            Err(_) => {
                IndexWrite::Unknown("the collection's lock is poisoned after the write".to_owned())
            }
        }
    }
}

/// `lock`, never waited for: `Busy` while somebody has it.
fn try_lock(lock: &Mutex<()>) -> Result<MutexGuard<'_, ()>, Status> {
    match lock.try_lock() {
        Ok(guard) => Ok(guard),
        Err(TryLockError::WouldBlock) => Err(Status::Busy),
        Err(TryLockError::Poisoned(e)) => Ok(taken_over(lock, e.into_inner())),
    }
}

/// `lock`, waited for.
fn take<T>(lock: &Mutex<T>) -> MutexGuard<'_, T> {
    lock.lock()
        .unwrap_or_else(|e| taken_over(lock, e.into_inner()))
}

/// The lock of a change that ended by a panic, for the next one. What such a lock guards is on disk, the
/// plan and the index, and each change reads both anew: the next one finds what a crash would have
/// left. The collection itself, in memory, is not taken over so ([`Shared::read`]).
fn taken_over<'a, T>(lock: &Mutex<T>, guard: MutexGuard<'a, T>) -> MutexGuard<'a, T> {
    eprintln!("ruya-gamedata: a change ended by a panic; the next one goes on");
    lock.clear_poison();
    guard
}

/// The systems of the unidentified entries among `entries` (those that need a system aside: they
/// have no table), each once, sorted.
pub(crate) fn unidentified_systems<'a>(entries: impl Iterator<Item = &'a Entry>) -> Vec<String> {
    let systems: std::collections::BTreeSet<&str> = entries
        .filter(|e| !e.identified() && !e.needs_system())
        .map(|e| e.system.as_str())
        .collect();
    systems.into_iter().map(str::to_owned).collect()
}

/// The longest volume id `Import`, `Scan` and `AddLocation` take, in bytes.
pub const MAX_VOLUME_ID: usize = 256;

/// A volume id of `Import`, `Scan` and `AddLocation`: not empty, at most `MAX_VOLUME_ID` bytes, plain text.
pub fn valid_volume_id(volume: &str) -> bool {
    !volume.is_empty() && volume.len() <= MAX_VOLUME_ID && ruya_ids::plain_text(volume)
}

/// One row of `ManageSystems`: (id, display name, entries, bytes).
pub type SystemCount = (String, String, u32, u64);

/// One row of the identification table an entry could be (`Candidates`' record, `ident.rs`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Candidate {
    /// The row's id, its sha1: what FixMatch's `match` takes.
    pub match_id: String,
    pub title: String,
    pub system: String,
    pub region: Option<String>,
}

/// What a location is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocationKind {
    /// The internal collection, /var/lib/ruyaos/roms.
    Internal,
    /// The console's folder on a drive (ADR-048 A42, `locations.rs`).
    Drive,
}

impl LocationKind {
    pub fn as_str(self) -> &'static str {
        match self {
            LocationKind::Internal => "internal",
            LocationKind::Drive => "drive",
        }
    }
}

/// One location of the collection (`ListLocations`' record): names and sizes, never a path or a
/// volume (ADR-048 A12 point 2).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Location {
    pub id: String,
    /// A drive's label when it was added; "" for the internal one, which the app names itself.
    pub name: String,
    pub kind: LocationKind,
    pub present: bool,
    /// Nothing can be written there now; false while it is not present.
    pub read_only: bool,
    /// How many entries there have a system (the games).
    pub entries: u32,
    /// How many more need one (ADR-048 A20 point 8): `entries` plus this is every entry.
    pub needs_system: u32,
    pub bytes: u64,
    /// The drive's total size when it was last there (`Place::size`); 0 for the internal one.
    pub size: u64,
    pub free: u64,
}

/// The members of an entry [`Collection::to_open`] found, to be opened without the collection's lock.
#[derive(Debug, PartialEq, Eq)]
pub struct ToOpen {
    id: String,
    /// The drive's mount; `None` in the internal collection.
    on: Option<Mounted>,
    names: Vec<String>,
    /// Their paths below the collection or the location's folder, and their sizes.
    members: Vec<Below>,
}

impl ToOpen {
    /// Each member's name with its opened fd, in the record's order. `Failed` when any cannot be
    /// opened or may not leave, `Unavailable` when the drive is not there (each logged; no fd is
    /// returned).
    pub fn open<D: Doors>(self, doors: &D) -> Result<Vec<(String, D::Fd)>, Status> {
        let fds = match &self.on {
            None => {
                let paths: Vec<PathBuf> = self.members.into_iter().map(|m| m.path).collect();
                doors.inside(&paths).map_err(DriveFault::Member)
            }
            Some(at) => doors.on_drive(at, &self.members),
        };
        let fds = fds.map_err(|fault| {
            let (status, why) = match fault {
                DriveFault::Away(why) => (Status::Unavailable, why),
                DriveFault::Member(why) => (Status::Failed, why),
            };
            eprintln!(
                "ruya-gamedata: OpenEntry {}: no fd handed out: {why}",
                self.id
            );
            status
        })?;
        Ok(self.names.into_iter().zip(fds).collect())
    }
}

/// The collection as the service holds it: the systems (read once at start), the index (`Err`
/// when the file could not be read: every entry call is then `failed`) and which locations are there.
pub struct Collection {
    systems: Systems,
    index: Result<Index, String>,
    presence: Presence,
}

impl Collection {
    pub fn new(systems: Systems, index: Result<Index, String>) -> Collection {
        Collection {
            systems,
            index,
            presence: Presence::default(),
        }
    }

    /// Which locations are there now.
    pub fn presence(&self) -> &Presence {
        &self.presence
    }

    /// Whether `e` can be opened now: what `available` is in every record and what every call that
    /// needs its files asks.
    pub fn reach(&self, e: &Entry) -> Reach {
        self.presence.reach(e)
    }

    pub fn systems(&self) -> &[System] {
        self.systems.list()
    }

    /// The systems file as read at start (the mover's rules take it).
    pub fn systems_file(&self) -> &Systems {
        &self.systems
    }

    /// The index with `change` and the text of its file (`Shared::write`); refused for an index
    /// that could not be read and for a file larger than `MAX_INDEX`.
    fn with_change(&self, change: Change) -> Result<(Index, String), String> {
        let index = self
            .index
            .as_ref()
            .map_err(|why| format!("the index is not usable: {why}"))?;
        let next = index.with_change(change);
        let text = next.to_json();
        if text.len() as u64 > MAX_INDEX {
            return Err(format!(
                "the index would be {} bytes, more than {MAX_INDEX}",
                text.len()
            ));
        }
        Ok((next, text))
    }

    /// The index as read (the mover's snapshot); `Failed` when it could not be read.
    pub fn index(&self) -> Result<&Index, Status> {
        self.index.as_ref().map_err(|why| {
            eprintln!("ruya-gamedata: the index is not usable: {why}");
            Status::Failed
        })
    }

    /// One page of entries (`Index::page`).
    pub fn entries(&self, filter: &Filter, offset: u32, limit: u32) -> Result<Vec<&Entry>, Status> {
        Ok(self.index()?.page(filter, offset, limit))
    }

    /// How many entries `filter` takes and the bytes of all their members; a set is one entry.
    /// The count is saturated at `u32::MAX` (the index holds far fewer).
    pub fn count(&self, filter: &Filter) -> Result<(u32, u64), Status> {
        let (entries, bytes) = self.index()?.count(filter);
        Ok((u32::try_from(entries).unwrap_or(u32::MAX), bytes))
    }

    /// One page of the manager's entries (`ManageList`), those that need a system included:
    /// `InvalidArgument` for a limit above `MAX_PAGE` (checked before the index is read). `Failed`
    /// when a page could wrongly say that an entry `ids` names is gone (`Index::may_miss`,
    /// RUY-2455).
    pub fn manage_entries(
        &self,
        filter: &ManageFilter,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<&Entry>, Status> {
        if limit as usize > MAX_PAGE {
            return Err(Status::InvalidArgument);
        }
        let index = self.index()?;
        if index.may_miss(filter) {
            return Err(Status::Failed);
        }
        let available = |e: &Entry| self.reach(e).is_here();
        Ok(index.manage_page(filter, available, offset, limit))
    }

    /// Every system of systems.toml in its order with its entries and their bytes
    /// (`ManageSystems`), from one pass over the index.
    pub fn manage_systems(&self) -> Result<Vec<SystemCount>, Status> {
        let counts = self.index()?.per_system();
        Ok(self
            .systems()
            .iter()
            .map(|s| {
                let (n, bytes) = counts.get(s.id.as_str()).copied().unwrap_or_default();
                (
                    s.id.clone(),
                    s.name.clone(),
                    u32::try_from(n).unwrap_or(u32::MAX),
                    bytes,
                )
            })
            .collect())
    }

    /// The entry `Candidates(id, query)` asks about, a copy (its system's table is read after the
    /// lock, `ident::candidates`): `InvalidArgument` for an id that is not an entry id or a query
    /// longer than `ruya_ids::MAX_ROM_QUERY` bytes or not plain text, `NotFound` when no entry (one
    /// that needs a system included) has it.
    pub fn candidates_for(&self, id: &str, query: &str) -> Result<Entry, Status> {
        if !ruya_ids::valid_entry_id(id)
            || query.len() > ruya_ids::MAX_ROM_QUERY
            || !ruya_ids::plain_text(query)
        {
            return Err(Status::InvalidArgument);
        }
        self.index()?.get(id).cloned().ok_or(Status::NotFound)
    }

    /// The collection's locations (`ListLocations`): the internal one, then every location on a drive
    /// in the index's order, there or not. Each with its games, the entries that need a system
    /// (counted apart, A20 point 8) and the bytes of both. `free_bytes` (statvfs of the collection's
    /// file system) gives the internal one its `free`, what is above `ruya_ids::ROM_RESERVE_BYTES`;
    /// `on_drives` the drives theirs, by location id (0 for one that is not in it: away, read-only or
    /// not to be asked). `Failed` when the index or the internal free space cannot be read (logged).
    pub fn locations(
        &self,
        free_bytes: io::Result<u64>,
        on_drives: &HashMap<String, u64>,
    ) -> Result<Vec<Location>, Status> {
        let index = self.index()?;
        let free = free_bytes.map_err(|e| {
            eprintln!("ruya-gamedata: ListLocations: the free space is not known: {e}");
            Status::Failed
        })?;
        let held = index.by_location();
        let location = |id: &str, name: &str, kind| {
            let held = held.get(id).copied().unwrap_or_default();
            Location {
                id: id.to_owned(),
                name: name.to_owned(),
                kind,
                present: false,
                read_only: false,
                entries: u32::try_from(held.games).unwrap_or(u32::MAX),
                needs_system: u32::try_from(held.needs_system).unwrap_or(u32::MAX),
                bytes: held.bytes,
                size: 0,
                free: 0,
            }
        };
        let internal = Location {
            present: true,
            free: free.saturating_sub(ruya_ids::ROM_RESERVE_BYTES),
            ..location(INTERNAL_LOCATION, "", LocationKind::Internal)
        };
        let drives = index.places().iter().map(|place| {
            let at = self.presence.at(&place.id);
            Location {
                present: at.is_some(),
                read_only: at.is_some_and(|at| at.read_only),
                size: place.size,
                free: on_drives.get(&place.id).copied().unwrap_or(0),
                ..location(&place.id, &place.name, LocationKind::Drive)
            }
        });
        Ok([internal].into_iter().chain(drives).collect())
    }

    /// The locations on drives that are there and can be written, for their free space.
    pub fn writable_drives(&self) -> Vec<(String, Mounted)> {
        let places = self.index.as_ref().map_or(&[][..], |i| i.places());
        places
            .iter()
            .filter_map(|p| Some((p.id.clone(), self.presence.at(&p.id)?)))
            .filter(|(_, at)| !at.read_only)
            .map(|(id, at)| (id, at.mounted()))
            .collect()
    }

    /// The members of entry `id`, where they are, in the record's order: `InvalidArgument`
    /// for an id that is not an entry id, `NotFound` when no served entry has it (one that needs a
    /// system is not served), `Unavailable` when it cannot be opened now ([`Self::reach`]).
    pub fn to_open(&self, id: &str) -> Result<ToOpen, Status> {
        if !ruya_ids::valid_entry_id(id) {
            return Err(Status::InvalidArgument);
        }
        let entry = self.index()?.served(id).ok_or(Status::NotFound)?;
        if !self.reach(entry).is_here() {
            return Err(Status::Unavailable);
        }
        let members = entry
            .members
            .iter()
            .map(|m| {
                let path = layout::member_path(&self.systems, &entry.system, &entry.id, &m.name)?;
                Ok(Below { path, size: m.size })
            })
            .collect::<Result<Vec<Below>, Status>>()
            .map_err(|_| {
                // The index checked every part; a path it cannot make is a broken invariant.
                eprintln!(
                    "ruya-gamedata: OpenEntry {id}: the entry has a member the layout refuses"
                );
                Status::Failed
            })?;
        Ok(ToOpen {
            id: id.to_owned(),
            on: entry
                .place()
                .and_then(|place| self.presence.at(place))
                .map(|at| at.mounted()),
            names: entry.members.iter().map(|m| m.name.clone()).collect(),
            members,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::index::tests::{doc, doc_with, entry_json, id, place_json, placed, systems};
    use crate::index::Member;
    use crate::index::INDEX_FILE;
    use crate::locations::{Attached, Seen};
    use crate::volume::Volume;
    use std::cell::RefCell;

    /// Opens a path by name: the fd is its path; a path named in `refuse` does not open.
    #[derive(Default)]
    struct FakeOpener {
        refuse: Vec<String>,
        asked: RefCell<Vec<Vec<PathBuf>>>,
    }

    impl Doors for FakeOpener {
        type Fd = String;
        fn inside(&self, paths: &[PathBuf]) -> Result<Vec<String>, String> {
            self.asked.borrow_mut().push(paths.to_vec());
            paths
                .iter()
                .map(|p| p.to_string_lossy().replace('\\', "/"))
                .map(
                    |n| match self.refuse.iter().any(|r| n.ends_with(r.as_str())) {
                        true => Err(format!("{n}: group- or other-writable (mode 0666)")),
                        false => Ok(n),
                    },
                )
                .collect()
        }
        /// The fd is the drive's folder, its mount, the path and the size asked for.
        fn on_drive(&self, at: &Mounted, members: &[Below]) -> Result<Vec<String>, DriveFault> {
            if self.refuse.contains(&at.folder) {
                return Err(DriveFault::Away("another mount".into()));
            }
            let shown = |m: &Below| m.path.to_string_lossy().replace('\\', "/");
            if let Some(m) = members.iter().find(|m| self.refuse.contains(&shown(m))) {
                return Err(DriveFault::Member(format!("{}: 1 bytes", shown(m))));
            }
            let fd = |m: &Below| format!("{}#{}/{} {}", at.folder, at.mount, shown(m), m.size);
            Ok(members.iter().map(fd).collect())
        }
    }

    impl Shared {
        /// Nobody has the collection's lock or the index writer's.
        pub(crate) fn is_unlocked(&self) -> bool {
            self.collection.try_write().is_ok() && self.writer.try_lock().is_ok()
        }
    }

    impl Collection {
        /// OpenEntry, as `Shared::open_entry` does it.
        fn open<D: Doors>(&self, doors: &D, id: &str) -> Result<Vec<(String, D::Fd)>, Status> {
            self.to_open(id)?.open(doors)
        }
    }

    fn collection(entries: &[String]) -> Collection {
        let s = systems();
        let index = Index::parse(&doc(entries), &s).map(|(i, _)| i);
        Collection::new(s, index)
    }

    #[test]
    fn an_entry_opens_every_member_in_order_below_its_folder() {
        let c = collection(&[entry_json(1, "psx", "Disc", 3)]);
        let opener = FakeOpener::default();
        let got = c.open(&opener, &id(1)).unwrap();
        let want: Vec<(String, String)> = (0..3)
            .map(|i| {
                let name = if i == 0 {
                    "m0.cue".to_owned()
                } else {
                    format!("m{i}.bin")
                };
                (name.clone(), format!("psx/{}/{name}", id(1)))
            })
            .collect();
        assert_eq!(got, want);
        assert_eq!(opener.asked.borrow().len(), 1);
    }

    #[test]
    fn one_refused_member_refuses_the_entry() {
        let c = collection(&[entry_json(1, "psx", "Disc", 3)]);
        let opener = FakeOpener {
            refuse: vec!["m1.bin".into()],
            ..FakeOpener::default()
        };
        assert_eq!(c.open(&opener, &id(1)), Err(Status::Failed));
    }

    #[test]
    fn a_bad_or_unknown_id_opens_nothing() {
        let c = collection(&[entry_json(1, "nes", "A", 1)]);
        let opener = FakeOpener::default();
        assert_eq!(c.open(&opener, "../x"), Err(Status::InvalidArgument));
        assert_eq!(
            c.open(&opener, &"AB".repeat(16)),
            Err(Status::InvalidArgument)
        );
        assert_eq!(c.open(&opener, &id(2)), Err(Status::NotFound));
        assert!(opener.asked.borrow().is_empty());
    }

    fn filter(system: Option<&str>, ids: Option<Vec<String>>) -> Filter {
        Filter::new(system.map(str::to_owned), None, ids).unwrap()
    }

    /// A three-disc set is ONE entry whose bytes are all three members' (RUY-1313, owner 2026-11-29).
    #[test]
    fn a_set_counts_once_and_its_bytes_are_all_its_members() {
        // Members are 0, 10 and 20 bytes (index.rs `entry_json`): 30 for the set, 0 for one file.
        let c = collection(&[
            entry_json(1, "psx", "Set", 3),
            entry_json(2, "psx", "One", 1),
            entry_json(3, "nes", "Other", 2),
        ]);
        assert_eq!(c.count(&Filter::default()), Ok((3, 30 + 10)));
        assert_eq!(c.count(&filter(Some("psx"), None)), Ok((2, 30)));
        assert_eq!(c.count(&filter(Some("nes"), None)), Ok((1, 10)));
        assert_eq!(c.count(&filter(None, Some(vec![id(1)]))), Ok((1, 30)));
        // The filter is ListEntries' own: nothing taken is 0 and 0.
        assert_eq!(c.count(&filter(Some("psx"), Some(vec![id(3)]))), Ok((0, 0)));
        assert_eq!(c.count(&filter(Some("n64"), None)), Ok((0, 0)));
        let page = c.entries(&filter(Some("psx"), None), 0, 10).unwrap();
        assert_eq!(page.len(), 2);
    }

    #[test]
    fn the_bytes_of_a_huge_collection_saturate() {
        let big = entry_json(1, "nes", "Big", 1)
            .replace(r#""size": 0"#, &format!(r#""size": {}"#, u64::MAX));
        let c = collection(&[big, entry_json(2, "nes", "Small", 3)]);
        assert_eq!(c.count(&Filter::default()), Ok((2, u64::MAX)));
    }

    /// The size of the drive of [`stick`].
    const DRIVE_BYTES: u64 = 64_000_000_000;

    /// The location [`on_drive`]'s entries are at, and the volume of its drive.
    fn stick() -> (String, Seen) {
        let seen = Seen {
            volume: "usb".into(),
            fs_uuid: "6257-3969".into(),
            size: DRIVE_BYTES,
            folder: "STICK".into(),
        };
        (id(0xa), seen)
    }

    /// A collection of `inside`, and `on_drive` at the location [`stick`], which is away.
    fn on_drive(inside: &[String], on_drive: &[String]) -> Collection {
        let (place, seen) = stick();
        let on_drive = on_drive.iter().map(|e| placed(e, &place));
        let entries: Vec<String> = inside.iter().cloned().chain(on_drive).collect();
        let known = format!(r#", "size": {DRIVE_BYTES}}}"#);
        let places = [place_json(&place, "STICK", &seen.fs_uuid).replace('}', &known)];
        let (index, left_out) = Index::parse(&doc_with(&places, &entries), &systems()).unwrap();
        assert!(left_out.is_empty(), "{left_out:?}");
        Collection::new(systems(), Ok(index))
    }

    /// The drive of [`stick`] is attached, without the sets `gone`.
    fn plug_in(shared: &Shared, read_only: bool, gone: &[String]) -> News {
        let (place, seen) = stick();
        let volume = Volume {
            id: seen.volume.clone(),
            fs_uuid: seen.fs_uuid.clone(),
            size: seen.size,
            label: String::new(),
            filesystem: "exfat".into(),
            removable: true,
            mounted: true,
            read_only: false,
            mount_point: "/m/STICK".into(),
        };
        shared
            .change_presence(|p| {
                p.see(&[volume], std::path::Path::new("/m"));
                let at = Attached {
                    seen,
                    mount: 7,
                    read_only,
                    disk: crate::locations::tests::DISK,
                    gone: gone.iter().cloned().collect(),
                    in_doubt: false,
                };
                p.attach(&place, at);
            })
            .unwrap()
    }

    fn unplug(shared: &Shared) -> News {
        shared
            .change_presence(|p| p.see(&[], std::path::Path::new("/m")))
            .unwrap()
    }

    /// ADR-048 A11 point 3: which of the games that are open (HeldOpen's ids) are at a drive's location,
    /// with their titles, before an eject and after a pull alike: the answer is the same while the drive is
    /// away. A set is one entry of it, and an id no entry has is none.
    #[test]
    fn the_open_games_of_a_drive_are_told_there_or_not() {
        let inside = [entry_json(1, "psx", "Three discs", 3)];
        let c = Shared::new(on_drive(
            &inside,
            &[
                entry_json(2, "psx", "On the drive", 3),
                entry_json(3, "psx", "Not open", 1),
            ],
        ));
        let open = |location: &str| {
            let ids = Some(vec![id(1), id(2), id(9)]);
            let filter = ManageFilter::new(None, ids, Some(location.to_owned()), None).unwrap();
            let c = c.read().unwrap();
            let page = c.manage_entries(&filter, 0, 500).unwrap();
            page.iter().map(|e| e.title.clone()).collect::<Vec<_>>()
        };
        let place = stick().0;
        for turn in ["before it was there", "there", "pulled"] {
            match turn {
                "there" => drop(plug_in(&c, false, &[])),
                "pulled" => drop(unplug(&c)),
                _ => {}
            }
            assert_eq!(open(&place), ["On the drive"], "{turn}");
            assert_eq!(open(INTERNAL_LOCATION), ["Three discs"], "{turn}");
        }
    }

    /// ADR-048 A42 points 5 to 7: an entry on a drive opens on the mount that was attached, each
    /// member with the size of the index; while the drive is away, or the set is gone from it, nothing
    /// is tried and it is `unavailable`; an open that finds another mount too, and asks for a new look.
    #[test]
    fn an_entry_on_a_drive_opens_only_while_it_is_there() {
        let inside = [entry_json(1, "nes", "A", 1)];
        let c = Shared::new(on_drive(&inside, &[entry_json(2, "psx", "B", 2)]));
        let looks = std::sync::Arc::new(Mutex::new(0));
        let look = std::sync::Arc::clone(&looks);
        c.on_look(Box::new(move || *look.lock().unwrap() += 1));
        let opener = FakeOpener::default();
        assert_eq!(
            c.open_entry(&opener, &id(2), None),
            Err(Status::Unavailable)
        );
        plug_in(&c, false, &[]);
        let dir = format!("STICK#7/psx/{}", id(2));
        assert_eq!(
            c.open_entry(&opener, &id(2), None),
            Ok(vec![
                ("m0.cue".into(), format!("{dir}/m0.cue 0")),
                ("m1.bin".into(), format!("{dir}/m1.bin 10")),
            ])
        );
        assert_eq!(*looks.lock().unwrap(), 0);
        let swapped = FakeOpener {
            refuse: vec!["STICK".into()],
            ..FakeOpener::default()
        };
        assert_eq!(
            c.open_entry(&swapped, &id(2), None),
            Err(Status::Unavailable)
        );
        assert_eq!(*looks.lock().unwrap(), 1);
        assert!(
            c.open_entry(&swapped, &id(1), None).is_ok(),
            "the internal one"
        );
        let changed = FakeOpener {
            refuse: vec![format!("psx/{}/m1.bin", id(2))],
            ..FakeOpener::default()
        };
        assert_eq!(c.open_entry(&changed, &id(2), None), Err(Status::Failed));
        plug_in(&c, false, &[id(2)]);
        assert_eq!(
            c.open_entry(&opener, &id(2), None),
            Err(Status::Unavailable)
        );
        assert_eq!(*looks.lock().unwrap(), 1, "nothing was opened: no new look");
    }

    /// Says for each open whether the index can be written meanwhile.
    struct LockSeen<'a>(&'a Shared);

    impl Doors for LockSeen<'_> {
        type Fd = bool;
        fn inside(&self, paths: &[PathBuf]) -> Result<Vec<bool>, String> {
            Ok(vec![self.0.collection.try_write().is_ok(); paths.len()])
        }
        fn on_drive(&self, _: &Mounted, members: &[Below]) -> Result<Vec<bool>, DriveFault> {
            Ok(vec![self.0.collection.try_write().is_ok(); members.len()])
        }
    }

    /// An internal entry opens under the read lock, which a Delete's index write waits for; one on a
    /// drive, which can be slow, without it.
    #[test]
    fn only_an_open_on_a_drive_lets_the_index_change() {
        let inside = [entry_json(1, "nes", "A", 1)];
        let c = Shared::new(on_drive(&inside, &[entry_json(2, "nes", "B", 1)]));
        plug_in(&c, false, &[]);
        let writable = |n| c.open_entry(&LockSeen(&c), &id(n), None).unwrap()[0].1;
        assert!(!writable(1), "internal");
        assert!(writable(2), "on a drive");
    }

    /// Says for each open whether the entry is marked as open meanwhile; `true`: none opens.
    struct MarkSeen<'a>(&'a Shared, String, bool);

    impl MarkSeen<'_> {
        fn seen(&self, n: usize) -> Result<Vec<bool>, String> {
            match self.2 {
                true => Err("refused".into()),
                false => Ok(vec![self.0.marks.is_any_open([&self.1].into_iter()); n]),
            }
        }
    }

    impl Doors for MarkSeen<'_> {
        type Fd = bool;
        fn inside(&self, paths: &[PathBuf]) -> Result<Vec<bool>, String> {
            self.seen(paths.len())
        }
        fn on_drive(&self, _: &Mounted, members: &[Below]) -> Result<Vec<bool>, DriveFault> {
            self.seen(members.len()).map_err(DriveFault::Member)
        }
    }

    /// RUY-2307: a game is open from before its files are, in the console and on a drive, until SetHeld leaves it
    /// out; one that did not open is not, unless it was open before; without a holder nothing is marked. SetHeld takes
    /// entry ids alone.
    #[test]
    fn a_game_that_is_opened_is_marked_until_its_holder_lets_go() {
        let inside = [entry_json(1, "nes", "A", 1)];
        let c = Shared::new(on_drive(&inside, &[entry_json(2, "nes", "B", 1)]));
        plug_in(&c, false, &[]);
        let one = || Holder::new(":1.5", "one").unwrap();
        for n in [1, 2] {
            let is_open = || c.marks.is_any_open([&id(n)].into_iter());
            let open = |holder: Option<&Holder>, fails| {
                let opened = c.open_entry(&MarkSeen(&c, id(n), fails), &id(n), holder);
                opened.map(|fds| fds[0].1)
            };
            assert_eq!(open(None, false), Ok(false));
            assert_eq!(open(Some(&one()), true), Err(Status::Failed));
            assert!(!is_open(), "it did not open");
            assert_eq!(open(Some(&one()), false), Ok(true), "before its files");
            assert_eq!(open(Some(&one()), true), Err(Status::Failed));
            assert!(is_open(), "the first one is");
            assert_eq!(c.set_held(one(), vec![]), Ok(()));
            assert!(!is_open());
        }
        assert_eq!(c.set_held(one(), vec![id(2)]), Ok(()));
        assert!(c.marks.is_any_open([&id(2)].into_iter()));
        let bad = c.set_held(one(), vec!["2".into()]);
        assert_eq!(bad, Err(Status::InvalidArgument));
        assert!(c.marks.is_any_open([&id(2)].into_iter()), "as it was");
    }

    /// With an index that could not be read ruya-platform's SetHeld arrives all the same, else it would send it
    /// for ever.
    #[test]
    fn set_held_needs_no_index() {
        let c = Shared::new(Collection::new(systems(), Err("not JSON".into())));
        let one = || Holder::new(":1.5", "one").unwrap();
        assert_eq!(c.set_held(one(), vec![id(2)]), Ok(()));
        assert_eq!(c.set_held(one(), vec![]), Ok(()));
        assert!(!c.marks.is_any_open([&id(2)].into_iter()));
    }

    /// An open marks the entry while it still has the lock it found it with, also on a drive, whose files it opens
    /// without: else a move could write the new place in between, and remove the files that are opened. The mark
    /// waits here, for as long as this test has the marks; the index cannot change meanwhile.
    #[test]
    fn an_entry_is_marked_before_the_index_can_change() {
        use std::time::{Duration, Instant};
        let inside = [entry_json(1, "nes", "A", 1)];
        let c = Shared::new(on_drive(&inside, &[entry_json(2, "nes", "B", 1)]));
        plug_in(&c, false, &[]);
        let one = Holder::new(":1.5", "one").unwrap();
        let is_locked = || c.collection.try_write().is_err();
        for n in [1, 2] {
            std::thread::scope(|s| {
                let marks = c.marks.hold();
                let open = s.spawn(|| c.open_entry(&LockSeen(&c), &id(n), Some(&one)));
                let end = Instant::now() + Duration::from_secs(20);
                while !is_locked() && Instant::now() < end {
                    std::thread::yield_now();
                }
                // An open that lets go before it marks does so right after it was seen.
                let stays = (0..200).all(|_| {
                    std::thread::sleep(Duration::from_millis(1));
                    is_locked()
                });
                drop(marks);
                assert!(open.join().unwrap().is_ok());
                assert!(stays, "{n}: it was marked without the lock");
            });
        }
    }

    /// ADR-048 A42 point 6, RUY-1990: whatever changes `available` names each entry it changed for,
    /// once, and no other; a change that changes nothing names none.
    #[test]
    fn every_change_of_available_is_told() {
        let drive = [2, 3].map(|n| entry_json(n, "nes", "B", 1));
        let c = Shared::new(on_drive(&[entry_json(1, "nes", "A", 1)], &drive));
        let available = || -> Vec<bool> {
            let c = c.read().unwrap();
            let at = |n| c.reach(c.index().unwrap().get(&id(n)).unwrap()).is_here();
            [1, 2, 3].map(at).to_vec()
        };
        let news = |ids: &[u8], locations| News {
            entries: crate::testsupport::changed(&ids.iter().map(|n| id(*n)).collect::<Vec<_>>()),
            locations,
        };
        assert_eq!(available(), [true, false, false]);
        assert_eq!(plug_in(&c, false, &[id(3)]), news(&[2], true));
        assert_eq!(available(), [true, true, false]);
        assert_eq!(plug_in(&c, false, &[id(3)]), News::default());
        assert_eq!(plug_in(&c, true, &[id(3)]), news(&[], true), "read-only");
        assert_eq!(plug_in(&c, true, &[id(2)]), news(&[2, 3], false));
        assert_eq!(unplug(&c), news(&[3], true));
        assert_eq!(unplug(&c), News::default());
        assert_eq!(available(), [true, false, false]);
        let unavailable = ManageFilter::new(
            None,
            None,
            None,
            Some(crate::index::EntryState::Unavailable),
        )
        .unwrap();
        let c = c.read().unwrap();
        let page = c.manage_entries(&unavailable, 0, 10).unwrap();
        assert_eq!(page.len(), 2);
    }

    /// An entry of a location the index does not have is listed, and not available.
    #[test]
    fn an_entry_of_an_unknown_location_is_listed_and_not_available() {
        let c = collection(&[placed(&entry_json(1, "nes", "A", 1), &id(0xb))]);
        let page = c.entries(&Filter::default(), 0, 10).unwrap();
        assert_eq!(page.len(), 1);
        assert_eq!(c.reach(page[0]), Reach::Away);
        assert_eq!(
            c.open(&FakeOpener::default(), &id(1)),
            Err(Status::Unavailable)
        );
        assert_eq!(c.locations(Ok(0), &HashMap::new()).unwrap().len(), 1);
    }

    /// ListLocations: a drive's location is listed there or not, with what the index has of it.
    #[test]
    fn a_drives_location_is_listed_there_or_not() {
        let entries = [entry_json(2, "psx", "B", 3), entry_json(3, "", "C", 2)];
        let c = Shared::new(on_drive(&[entry_json(1, "nes", "A", 2)], &entries));
        let free = HashMap::from([(id(0xa), 99)]);
        let list = |free: &HashMap<String, u64>| {
            let mut all = c.read().unwrap().locations(Ok(0), free).unwrap();
            assert_eq!((all.len(), all[0].bytes), (2, 10));
            all.remove(1)
        };
        let away = Location {
            id: id(0xa),
            name: "STICK".into(),
            kind: LocationKind::Drive,
            present: false,
            read_only: false,
            entries: 1,
            needs_system: 1,
            bytes: 40,
            size: DRIVE_BYTES,
            free: 0,
        };
        assert_eq!(list(&HashMap::new()), away);
        assert!(c.read().unwrap().writable_drives().is_empty());
        plug_in(&c, false, &[]);
        let there = Location {
            present: true,
            free: 99,
            ..away
        };
        assert_eq!(list(&free), there);
        let on = Mounted {
            folder: "STICK".into(),
            mount: 7,
        };
        assert_eq!(c.read().unwrap().writable_drives(), [(id(0xa), on)]);
        plug_in(&c, true, &[]);
        let locked = Location {
            read_only: true,
            free: 0,
            ..there
        };
        assert_eq!(list(&HashMap::new()), locked);
        assert!(c.read().unwrap().writable_drives().is_empty());
    }

    /// A11 point 6 (RUY-1310): an entry that needs a system opens for nobody.
    #[test]
    fn an_entry_that_needs_a_system_is_not_opened() {
        let c = collection(&[entry_json(1, "", "Disc", 2), entry_json(2, "nes", "A", 1)]);
        let opener = FakeOpener::default();
        assert_eq!(c.open(&opener, &id(1)), Err(Status::NotFound));
        assert!(opener.asked.borrow().is_empty());
    }

    /// The index file in memory, with a write that can fail.
    #[derive(Default)]
    struct MemStore {
        index: Option<String>,
        fail: bool,
    }

    impl crate::fsio::StateStore for MemStore {
        fn write_index(&mut self, text: &str) -> std::io::Result<()> {
            if self.fail {
                return Err(std::io::Error::other("read-only"));
            }
            self.index = Some(text.to_owned());
            Ok(())
        }
        fn write_pending(&mut self, _: &str) -> std::io::Result<()> {
            Ok(())
        }
        fn read_pending(&self) -> std::io::Result<Option<String>> {
            Ok(None)
        }
        fn read_index(&self) -> std::io::Result<Option<String>> {
            Ok(self.index.clone())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    fn new_entry(n: u8) -> Entry {
        let m = Member {
            name: "a.nes".into(),
            size: 1,
            sha1: crate::index::tests::sha(n),
        };
        let one = crate::index::Shape::SINGLE;
        Entry::new(
            id(n),
            "nes".into(),
            "New".into(),
            one,
            vec![m],
            7,
            &systems(),
        )
        .unwrap()
    }

    fn added(entries: Vec<Entry>) -> Change {
        Change {
            added: entries,
            ..Change::default()
        }
    }

    /// `write` writes the file first, then swaps; a failed write keeps the old index, and an index
    /// that could not be read is never overwritten.
    #[test]
    fn write_writes_the_index_then_swaps_it() {
        let c = Shared::new(collection(&[entry_json(1, "nes", "A", 1)]));
        let mut store = MemStore {
            fail: true,
            ..MemStore::default()
        };
        assert!(matches!(
            c.write(added(vec![new_entry(2)]), &mut store),
            IndexWrite::NotWritten(_)
        ));
        assert_eq!(c.read().unwrap().count(&Filter::default()), Ok((1, 0)));
        store.fail = false;
        assert_eq!(
            c.write(added(vec![new_entry(2)]), &mut store),
            IndexWrite::Written
        );
        assert_eq!(c.read().unwrap().count(&Filter::default()), Ok((2, 1)));
        let written = Index::parse(store.index.as_deref().unwrap(), &systems())
            .unwrap()
            .0;
        assert_eq!(c.read().unwrap().index().unwrap(), &written);
        let broken = Shared::new(Collection::new(systems(), Err("garbled".into())));
        let mut store = MemStore::default();
        assert!(matches!(
            broken.write(added(vec![new_entry(3)]), &mut store),
            IndexWrite::NotWritten(_)
        ));
        assert!(
            store.index.is_none(),
            "a corrupt index is never overwritten"
        );
    }

    #[test]
    fn an_unusable_index_fails_every_entry_call() {
        let c = Collection::new(systems(), Err("garbled".into()));
        let opener = FakeOpener::default();
        assert_eq!(c.open(&opener, &id(1)), Err(Status::Failed));
        assert_eq!(
            c.entries(&Filter::default(), 0, 10).map(|p| p.len()),
            Err(Status::Failed)
        );
        assert_eq!(c.count(&Filter::default()), Err(Status::Failed));

        // The manager's calls too (RUY-1366): `failed`, and nothing is written (they only read).
        assert_eq!(
            c.manage_entries(&ManageFilter::default(), 0, 10)
                .map(|p| p.len()),
            Err(Status::Failed)
        );
        assert_eq!(c.manage_systems(), Err(Status::Failed));
        assert_eq!(
            c.candidates_for(&id(1), "").map(|e| e.id),
            Err(Status::Failed)
        );
        assert_eq!(
            c.locations(Ok(u64::MAX), &HashMap::new()),
            Err(Status::Failed)
        );
        assert_eq!(c.systems().len(), 2);
    }

    /// ManageList: the entries that need a system are the manager's too; a limit above 500 is
    /// refused (the door caps its own), one of 500 answers.
    #[test]
    fn the_manager_lists_every_entry_and_refuses_a_page_over_500() {
        let c = collection(&[entry_json(1, "", "Needs", 1), entry_json(2, "nes", "A", 1)]);
        let all = ManageFilter::default();
        let ids = |page: Vec<&Entry>| page.iter().map(|e| e.id.clone()).collect::<Vec<_>>();
        assert_eq!(ids(c.manage_entries(&all, 0, 500).unwrap()), [id(1), id(2)]);
        assert!(c.manage_entries(&all, 0, 0).unwrap().is_empty());
        assert!(c.manage_entries(&all, 2, 10).unwrap().is_empty());
        for limit in [501, u32::MAX] {
            assert_eq!(
                c.manage_entries(&all, 0, limit).map(|p| p.len()),
                Err(Status::InvalidArgument)
            );
        }
    }

    /// An entry the service left out is still the file's: asking for it by id never answers a
    /// page without it (RUY-2455). A list that does not name it is as ever.
    #[test]
    fn the_manager_cannot_be_told_that_a_left_out_entry_is_gone() {
        let c = collection(&[entry_json(1, "nes", "A", 1), entry_json(2, "gone", "B", 1)]);
        let listed = |ids: Option<Vec<String>>| {
            let filter = ManageFilter::new(None, ids, None, None).unwrap();
            c.manage_entries(&filter, 0, 500).map(|p| p.len())
        };
        assert_eq!(listed(None), Ok(1));
        assert_eq!(listed(Some(vec![id(1), id(3)])), Ok(1));
        assert_eq!(listed(Some(vec![id(1), id(2)])), Err(Status::Failed));
    }

    /// A lost index file must not say that every entry is gone (RUY-2455): until an index is
    /// written, no question by id is answered. The written one is kept when it is empty.
    #[test]
    fn with_no_index_file_nothing_is_said_to_be_gone_until_one_is_written() {
        let dir = tempfile::tempdir().unwrap();
        let read = || Index::read(dir.path(), &systems()).unwrap().0;
        let listed = |c: &Collection, ids: Option<Vec<String>>| {
            let filter = ManageFilter::new(None, ids, None, None).unwrap();
            c.manage_entries(&filter, 0, 500).map(|p| p.len())
        };
        let shared = Shared::new(Collection::new(systems(), Ok(read())));
        let both = |shared: &Shared| {
            let c = shared.read().unwrap();
            (listed(&c, None), listed(&c, Some(vec![id(1)])))
        };
        assert_eq!(both(&shared), (Ok(0), Err(Status::Failed)));
        let mut store = MemStore::default();
        assert_eq!(
            shared.write(Change::default(), &mut store),
            IndexWrite::Written
        );
        assert_eq!(both(&shared), (Ok(0), Ok(0)));
        // The next start reads the empty index that was written.
        std::fs::write(dir.path().join(INDEX_FILE), store.index.unwrap()).unwrap();
        let c = Collection::new(systems(), Ok(read()));
        assert_eq!(listed(&c, Some(vec![id(1)])), Ok(0));
    }

    /// ManageSystems: every system of the file in its order, a set once with all its bytes, an
    /// entry that needs a system in no row.
    #[test]
    fn manage_systems_counts_every_system_of_the_file() {
        let c = collection(&[
            entry_json(1, "psx", "Set", 3),
            entry_json(2, "psx", "One", 1),
            entry_json(3, "", "Needs", 2),
        ]);
        assert_eq!(
            c.manage_systems(),
            Ok(vec![
                ("nes".into(), "N".into(), 0, 0),
                ("psx".into(), "P".into(), 2, 30),
            ])
        );
    }

    /// Candidates: any entry's (one that needs a system included) is looked up; the id and the
    /// query are checked first (what the table answers is `ident.rs`'s).
    #[test]
    fn candidates_check_their_arguments() {
        let c = collection(&[entry_json(1, "", "Needs", 1), entry_json(2, "nes", "A", 1)]);
        let max = "q".repeat(ruya_ids::MAX_ROM_QUERY);
        for (id_, query) in [(id(1), ""), (id(2), "Mario"), (id(2), max.as_str())] {
            assert_eq!(
                c.candidates_for(&id_, query).map(|e| e.id),
                Ok(id_.clone()),
                "{query}"
            );
        }
        assert_eq!(
            c.candidates_for(&id(9), "").map(|e| e.id),
            Err(Status::NotFound)
        );
        let long = "q".repeat(ruya_ids::MAX_ROM_QUERY + 1);
        for (id_, query) in [
            ("../x".to_owned(), ""),
            ("AB".repeat(16), ""),
            (id(2), long.as_str()),
            (id(2), "a\u{7}b"),
            (id(2), "a\u{202e}b"),
        ] {
            assert_eq!(
                c.candidates_for(&id_, query).map(|e| e.id),
                Err(Status::InvalidArgument),
                "{id_} {query:?}"
            );
        }
    }

    /// ListLocations: the one internal location counts its games and the entries that need a
    /// system apart (A20 point 8) and holds the bytes of both; `free` is above the 2 GiB reserve
    /// (0 below it); a free space that cannot be read is `failed`.
    #[test]
    fn the_internal_location_counts_games_and_the_needs_system_pile_apart() {
        let c = collection(&[
            entry_json(1, "", "Needs", 3),
            entry_json(2, "nes", "A", 1),
            entry_json(3, "", "Also needs", 1),
        ]);
        let gib = 1u64 << 30;
        let want = Location {
            id: "internal".into(),
            name: String::new(),
            kind: LocationKind::Internal,
            present: true,
            read_only: false,
            entries: 1,
            needs_system: 2,
            bytes: 30,
            size: 0,
            free: 3 * gib,
        };
        let locations = |free| c.locations(free, &HashMap::new());
        assert_eq!(locations(Ok(5 * gib)), Ok(vec![want.clone()]));
        assert_eq!(locations(Ok(gib)), Ok(vec![Location { free: 0, ..want }]));
        assert_eq!(
            locations(Err(io::Error::other("no statvfs"))),
            Err(Status::Failed)
        );
    }
}
