//! The calls of GameData1, without the bus: the systems, a page of entries, and the members of an
//! entry to open. The opening is behind `Opener` (`open::ViewOpener` on Linux, a fake in tests), so
//! the order of the checks and the all-or-nothing answer are tested on any host. The service
//! shares the collection between the bus and the mover as [`Shared`]: every call reads under one
//! read lock, so a page never sees half of a change. [`Shared::write`] is the one writer of the
//! index: the mover's new entries, Delete's removals, FixMatch's corrections (`manage.rs`),
//! SetSystem's filed entries (`set_system.rs`) and the
//! identification's matches (`ident.rs`) are each an `index::Change` (the index file written first,
//! then the index in memory swapped, so the two never differ).
//!
//! **Lock order** (ADR-056; the service's one order, every thread takes its locks in it):
//! `Shared::job` -> `ArtStore::writer` (`art.rs`) -> `Shared::writer` -> the collection's
//! `RwLock` -> the art tokens' `RwLock` (`ArtStore::tokens`, read under the collection's lock by
//! the record replies, written after the writer's listing). A Delete holds the job lock and takes the
//! others in turn; a FixMatch of `match` and a SetSystem hold it and the art writer while they write
//! the index (`ArtStore::write_index_without`, ADR-048 A36 point 10); the cover fetch (`covers.rs`) never takes the job lock and
//! reads the collection under the art writer, in the store's precondition. Every other lock (the
//! missed covers' set, `Tables`, `SettingsStore`, `Jobs`, `Scans`) is a leaf: nothing else is
//! taken while it is held. No lock is held across a helper connection (a table's or a cover's
//! fetch). The wake ([`Shared::on_wake`]) is sent with locks held: it only queues work for a thread that
//! takes its own locks.

use std::collections::HashSet;
use std::io;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, OnceLock, RwLock, RwLockReadGuard, TryLockError};

use crate::fsio::{poisoned, StateStore};
use crate::index::{
    Change, Entry, Filter, Index, ManageFilter, Member, INTERNAL_LOCATION, MAX_INDEX, MAX_PAGE,
};
use crate::layout;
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
    /// The identification thread's one channel (`ident.rs`, ADR-056): told the systems of the
    /// unidentified entries a write added or changed (RUY-1418: an import's new entries, a
    /// SetSystem's entries filed under another system) and the covers to fetch (RUY-1797); none
    /// until the service sets it ([`Shared::on_wake`]).
    wake: OnceLock<Wake>,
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
    /// Written and swapped in.
    Written,
    /// Not written: the file on disk is the old one (refused, or the write failed before its
    /// rename).
    NotWritten(String),
    /// The write reported an error, and the file could not be read back to tell whether the new
    /// one is in place: the old index stays in memory and nothing may be undone on disk.
    Unknown(String),
}

impl Shared {
    pub fn new(collection: Collection) -> Shared {
        Shared {
            collection: RwLock::new(collection),
            writer: Mutex::new(()),
            job: Mutex::new(()),
            wake: OnceLock::new(),
        }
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
    pub fn job(&self) -> Result<MutexGuard<'_, ()>, Status> {
        self.job.lock().map_err(poisoned)
    }

    /// The changes' lock for a Delete, a FixMatch or a SetSystem, which never wait: `Busy` while an import job
    /// or another change holds it.
    pub fn try_job(&self) -> Result<MutexGuard<'_, ()>, Status> {
        match self.job.try_lock() {
            Ok(guard) => Ok(guard),
            Err(TryLockError::WouldBlock) => Err(Status::Busy),
            Err(TryLockError::Poisoned(e)) => Err(poisoned(e)),
        }
    }

    /// Make `change` (`Index::with_change`): the new index is made under the read lock, written
    /// to `store` (atomically, `Index::to_json`, kept entries as they were read) with no lock held
    /// but the writers', then swapped in under the write lock. Refused with nothing written: an
    /// index that could not be read (`Err`: a corrupt index is never overwritten), and an index
    /// file that would be larger than `MAX_INDEX`. A write that reports an error is read back: the
    /// new text on disk (the rename happened, a later flush failed) counts as written; the old one
    /// as not written; no answer is `Unknown`. Once written, the systems of the unidentified entries
    /// the change added or replaced go to the wake ([`Shared::on_unidentified`]).
    pub fn write(&self, change: Change, store: &mut dyn StateStore) -> IndexWrite {
        let touched = unidentified_systems(change.added.iter().chain(&change.replaced));
        let written = self.write_index(change, store);
        if written == IndexWrite::Written {
            self.wake_with(touched);
        }
        written
    }

    fn write_index(&self, change: Change, store: &mut dyn StateStore) -> IndexWrite {
        let poisoned_lock = || IndexWrite::NotWritten("a lock is poisoned".to_owned());
        let Ok(_writer) = self.writer.lock() else {
            return poisoned_lock();
        };
        let next = match self.read() {
            Ok(c) => c.with_change(change),
            Err(_) => return poisoned_lock(),
        };
        let (next, text) = match next {
            Ok(next) => next,
            Err(why) => return IndexWrite::NotWritten(why),
        };
        if let Err(e) = store.write_index(&text) {
            match store.read_index() {
                Ok(Some(on_disk)) if on_disk == text => {
                    eprintln!("ruya-gamedata: the index write reported {e}, but the new index is in place");
                }
                Ok(_) => return IndexWrite::NotWritten(format!("the index was not written: {e}")),
                Err(again) => {
                    return IndexWrite::Unknown(format!(
                        "the index write reported {e} and it cannot be read back: {again}"
                    ))
                }
            }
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

/// The systems of the unidentified entries among `entries` (those that need a system aside: they
/// have no table), each once, sorted.
pub(crate) fn unidentified_systems<'a>(entries: impl Iterator<Item = &'a Entry>) -> Vec<String> {
    let systems: std::collections::BTreeSet<&str> = entries
        .filter(|e| !e.identified() && !e.needs_system())
        .map(|e| e.system.as_str())
        .collect();
    systems.into_iter().map(str::to_owned).collect()
}

/// Opens files of one read-only view: the members of one entry, every one or none, or several
/// entries' box art, each on its own.
pub trait Opener {
    /// What one opened member is (an `OwnedFd` on Linux).
    type Fd;
    /// The files at these paths below the view's root, one answer each in order: its fd, or why it
    /// cannot be opened or may not leave (`fdrule::may_leave`). An error when the view itself does
    /// not open.
    fn open_each(&self, paths: &[PathBuf]) -> Result<Vec<Result<Self::Fd, String>>, String>;

    /// Every file at these paths, in order; an error (which one and why) when any of them does not
    /// open or may not leave, and then no fd is kept.
    fn open_all(&self, paths: &[PathBuf]) -> Result<Vec<Self::Fd>, String> {
        self.open_each(paths)?.into_iter().collect()
    }
}

/// The volume id of the internal collection (/var/lib/ruyaos/roms). A Devices1 volume id is a
/// udisks object path, so none is this.
pub const INTERNAL_VOLUME: &str = "internal";
/// The longest volume id `EntriesOn` and `Import` take, in bytes.
pub const MAX_VOLUME_ID: usize = 256;

/// A volume id of `EntriesOn` and `Import`: not empty, at most `MAX_VOLUME_ID` bytes, plain text.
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
    /// An in-place location on a drive (RUY-1420; none in v1).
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
    /// A drive's label; "" for the internal one, which the app names itself.
    pub name: String,
    pub kind: LocationKind,
    pub present: bool,
    /// How many entries there have a system (the games).
    pub entries: u32,
    /// How many more need one (ADR-048 A20 point 8): `entries` plus this is every entry.
    pub needs_system: u32,
    pub bytes: u64,
    pub free: u64,
}

/// Where a member file is, until the collection has locations (RUY-1420): every member of every
/// entry is in the internal collection and nowhere else.
fn member_on(_member: &Member, volume: &str) -> bool {
    volume == INTERNAL_VOLUME
}

/// The collection as the service holds it: the systems (read once at start) and the index (`Err`
/// when the file could not be read: every entry call is then `failed`).
pub struct Collection {
    systems: Systems,
    index: Result<Index, String>,
}

impl Collection {
    pub fn new(systems: Systems, index: Result<Index, String>) -> Collection {
        Collection { systems, index }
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
    /// `InvalidArgument` for a limit above `MAX_PAGE` (checked before the index is read).
    pub fn manage_entries(
        &self,
        filter: &ManageFilter,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<&Entry>, Status> {
        if limit as usize > MAX_PAGE {
            return Err(Status::InvalidArgument);
        }
        Ok(self.index()?.manage_page(filter, offset, limit))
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

    /// The collection's locations (`ListLocations`): in v1 the internal one, with its games, the
    /// entries that need a system (counted apart, A20 point 8), the bytes of both and `free`, the
    /// bytes `free_bytes` (statvfs of the collection's file system) says are free above
    /// `ruya_ids::ROM_RESERVE_BYTES`. `Failed` when the index or the free space cannot be read
    /// (logged).
    pub fn locations(&self, free_bytes: io::Result<u64>) -> Result<Vec<Location>, Status> {
        let held = self.index()?.at_location(INTERNAL_LOCATION);
        let free = free_bytes.map_err(|e| {
            eprintln!("ruya-gamedata: ListLocations: the free space is not known: {e}");
            Status::Failed
        })?;
        Ok(vec![Location {
            id: INTERNAL_LOCATION.to_owned(),
            name: String::new(),
            kind: LocationKind::Internal,
            present: true,
            entries: u32::try_from(held.games).unwrap_or(u32::MAX),
            needs_system: u32::try_from(held.needs_system).unwrap_or(u32::MAX),
            bytes: held.bytes,
            free: free.saturating_sub(ruya_ids::ROM_RESERVE_BYTES),
        }])
    }

    /// The ids of `ids` that name an entry and are on `volume`, each once, in the order asked
    /// (`Entry::is_on`: every member). `InvalidArgument` for a volume id that is empty, longer than
    /// `MAX_VOLUME_ID` or not plain text, for an id that is not an entry id, or for more than
    /// `MAX_PAGE` ids. An id no entry has, or a volume that holds nothing, is not an error.
    pub fn entries_on(&self, volume: &str, ids: &[String]) -> Result<Vec<String>, Status> {
        if !valid_volume_id(volume)
            || ids.len() > MAX_PAGE
            || !ids.iter().all(|id| ruya_ids::valid_entry_id(id))
        {
            return Err(Status::InvalidArgument);
        }
        let index = self.index()?;
        let mut seen = HashSet::new();
        Ok(ids
            .iter()
            .filter(|id| seen.insert(id.as_str()))
            .filter(|id| {
                index
                    .served(id)
                    .is_some_and(|entry| entry.is_on(volume, member_on))
            })
            .cloned()
            .collect())
    }

    /// The members of entry `id` with their opened fds, in the record's order: `InvalidArgument`
    /// for an id that is not an entry id, `NotFound` when no served entry has it (one that needs a
    /// system is not served), `Failed` when any member cannot be opened or may not leave (logged;
    /// no fd is returned).
    pub fn open<O: Opener>(&self, opener: &O, id: &str) -> Result<Vec<(String, O::Fd)>, Status> {
        if !ruya_ids::valid_entry_id(id) {
            return Err(Status::InvalidArgument);
        }
        let entry = self.index()?.served(id).ok_or(Status::NotFound)?;
        let paths = entry
            .members
            .iter()
            .map(|m| layout::member_path(&self.systems, &entry.system, &entry.id, &m.name))
            .collect::<Result<Vec<PathBuf>, Status>>()
            .map_err(|_| {
                // The index checked every part; a path it cannot make is a broken invariant.
                eprintln!(
                    "ruya-gamedata: OpenEntry {id}: the entry has a member the layout refuses"
                );
                Status::Failed
            })?;
        let fds = opener.open_all(&paths).map_err(|why| {
            eprintln!("ruya-gamedata: OpenEntry {id}: no fd handed out: {why}");
            Status::Failed
        })?;
        Ok(entry
            .members
            .iter()
            .map(|m| m.name.clone())
            .zip(fds)
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::index::tests::{doc, entry_json, id, systems};
    use std::cell::RefCell;

    /// Opens a path by name: the fd is its path; a path named in `refuse` does not open.
    #[derive(Default)]
    struct FakeOpener {
        refuse: Vec<String>,
        asked: RefCell<Vec<Vec<PathBuf>>>,
    }

    impl Opener for FakeOpener {
        type Fd = String;
        fn open_each(&self, paths: &[PathBuf]) -> Result<Vec<Result<String, String>>, String> {
            self.asked.borrow_mut().push(paths.to_vec());
            Ok(paths
                .iter()
                .map(|p| p.to_string_lossy().replace('\\', "/"))
                .map(
                    |n| match self.refuse.iter().any(|r| n.ends_with(r.as_str())) {
                        true => Err(format!("{n}: group- or other-writable (mode 0666)")),
                        false => Ok(n),
                    },
                )
                .collect())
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

    #[test]
    fn entries_on_answers_the_entries_the_volume_holds_in_the_order_asked() {
        let c = collection(&[entry_json(1, "nes", "A", 1), entry_json(2, "psx", "B", 3)]);
        // Every entry is in the internal collection and on no other volume (no locations yet).
        let ask = vec![id(2), id(9), id(1), id(2)];
        assert_eq!(c.entries_on(INTERNAL_VOLUME, &ask), Ok(vec![id(2), id(1)]));
        assert_eq!(
            c.entries_on("/org/freedesktop/UDisks2/block_devices/sdb1", &ask),
            Ok(vec![])
        );
        assert_eq!(c.entries_on(INTERNAL_VOLUME, &[]), Ok(vec![]));
    }

    #[test]
    fn entries_on_refuses_what_is_not_of_its_form() {
        let c = collection(&[entry_json(1, "nes", "A", 1)]);
        let too_many: Vec<String> = (0..=MAX_PAGE).map(|_| id(1)).collect();
        let cases: Vec<(String, Vec<String>)> = vec![
            (String::new(), vec![id(1)]),
            ("v".repeat(MAX_VOLUME_ID + 1), vec![id(1)]),
            ("a\x07b".into(), vec![id(1)]),
            (INTERNAL_VOLUME.into(), vec!["../x".into()]),
            (INTERNAL_VOLUME.into(), vec!["AB".repeat(16)]),
            (INTERNAL_VOLUME.into(), too_many),
        ];
        for (volume, ids) in cases {
            assert_eq!(
                c.entries_on(&volume, &ids),
                Err(Status::InvalidArgument),
                "{volume:?} {} ids",
                ids.len()
            );
        }
        // At the limits it answers.
        let at_limit: Vec<String> = (0..MAX_PAGE).map(|_| id(1)).collect();
        assert_eq!(
            c.entries_on(&"v".repeat(MAX_VOLUME_ID), &at_limit),
            Ok(vec![])
        );
    }

    /// ADR-048 A11 point 3, owner 2026-11-29: a set is on a volume only when ALL its members are.
    /// Nothing places a member elsewhere yet, so the rule is tested where locations will plug in.
    #[test]
    fn a_set_is_on_a_volume_only_when_all_its_members_are() {
        let c = collection(&[entry_json(1, "psx", "Three discs", 3)]);
        let set = c.index().unwrap().get(&id(1)).unwrap();
        // Disc 2 (m1.bin) is on the drive "usb", the others on "internal".
        let place = |m: &Member, volume: &str| match m.name.as_str() {
            "m1.bin" => volume == "usb",
            _ => volume == "internal",
        };
        assert!(
            !set.is_on("usb", place),
            "one disc on the drive is not the set"
        );
        assert!(
            !set.is_on("internal", place),
            "two discs inside is not the set"
        );
        // Every member on one volume: the set is on it, and only on it.
        let all_usb = |_: &Member, volume: &str| volume == "usb";
        assert!(set.is_on("usb", all_usb));
        assert!(!set.is_on("internal", all_usb));
        assert!(set.is_on(INTERNAL_VOLUME, member_on));
    }

    /// A11 point 6 (RUY-1310): an entry that needs a system opens for nobody and is on no volume.
    #[test]
    fn an_entry_that_needs_a_system_is_not_opened_or_placed() {
        let c = collection(&[entry_json(1, "", "Disc", 2), entry_json(2, "nes", "A", 1)]);
        let opener = FakeOpener::default();
        assert_eq!(c.open(&opener, &id(1)), Err(Status::NotFound));
        assert!(opener.asked.borrow().is_empty());
        assert_eq!(
            c.entries_on(INTERNAL_VOLUME, &[id(1), id(2)]),
            Ok(vec![id(2)])
        );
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
        assert_eq!(c.entries_on(INTERNAL_VOLUME, &[id(1)]), Err(Status::Failed));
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
        assert_eq!(c.locations(Ok(u64::MAX)), Err(Status::Failed));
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
            entries: 1,
            needs_system: 2,
            bytes: 30,
            free: 3 * gib,
        };
        assert_eq!(c.locations(Ok(5 * gib)), Ok(vec![want.clone()]));
        assert_eq!(c.locations(Ok(gib)), Ok(vec![Location { free: 0, ..want }]));
        assert_eq!(
            c.locations(Err(io::Error::other("no statvfs"))),
            Err(Status::Failed)
        );
    }
}
