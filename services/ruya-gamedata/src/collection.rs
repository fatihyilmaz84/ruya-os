//! The calls of GameData1, without the bus: the systems, a page of entries, and the members of an
//! entry to open. The opening is behind `Opener` (`open::ViewOpener` on Linux, a fake in tests), so
//! the order of the checks and the all-or-nothing answer are tested on any host. The service
//! shares the collection between the bus and the mover as [`Shared`]: every call reads under one
//! read lock, so a page never sees half of a change; the mover adds entries with [`Shared::add`]
//! (the index file written first, then the index in memory swapped, so the two never differ).

use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, RwLock, RwLockReadGuard};

use crate::index::{Entry, Filter, Index, Member, MAX_INDEX, MAX_PAGE};
use crate::layout;
use crate::mover::{poisoned, StateStore};
use crate::status::Status;
use ruya_systems::{System, Systems};

/// The collection as the bus calls and the mover share it.
pub struct Shared {
    collection: RwLock<Collection>,
    /// One writer at a time (the mover; a delete later), held while the index file is written,
    /// so the readers wait for the swap only, never for the file.
    writer: Mutex<()>,
    /// One import job at a time (`mover::import` holds it from its first read to its last
    /// write): the job's plan in `pending.json` and its duplicate check see no other job. Readers
    /// never take it.
    job: Mutex<()>,
}

/// What became of an index write (`Shared::add`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Added {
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
        }
    }

    /// The collection under a read lock (`Failed` when a panic poisoned it).
    pub fn read(&self) -> Result<RwLockReadGuard<'_, Collection>, Status> {
        self.collection.read().map_err(poisoned)
    }

    /// The import jobs' lock: a second job waits for the first to end.
    pub fn job(&self) -> Result<MutexGuard<'_, ()>, Status> {
        self.job.lock().map_err(poisoned)
    }

    /// Add the mover's new entries: the index with them is made under the read lock, written to
    /// `store` (atomically, `Index::to_json`, kept entries as they were read) with no lock held but
    /// the writers', then swapped in under the write lock. Refused with nothing written: an index
    /// that could not be read (`Err`: a corrupt index is never overwritten), and an index file
    /// that would be larger than `MAX_INDEX`. A write that reports an error is read back: the new
    /// text on disk (the rename happened, a later flush failed) counts as written; the old one as
    /// not written; no answer is `Unknown`.
    pub fn add(&self, added: Vec<Entry>, store: &mut dyn StateStore) -> Added {
        let poisoned_lock = || Added::NotWritten("a lock is poisoned".to_owned());
        let Ok(_writer) = self.writer.lock() else {
            return poisoned_lock();
        };
        let next = match self.read() {
            Ok(c) => c.with_added(added),
            Err(_) => return poisoned_lock(),
        };
        let (next, text) = match next {
            Ok(next) => next,
            Err(why) => return Added::NotWritten(why),
        };
        if let Err(e) = store.write_index(&text) {
            match store.read_index() {
                Ok(Some(on_disk)) if on_disk == text => {
                    eprintln!("ruya-gamedata: the index write reported {e}, but the new index is in place");
                }
                Ok(_) => return Added::NotWritten(format!("the index was not written: {e}")),
                Err(again) => {
                    return Added::Unknown(format!(
                        "the index write reported {e} and it cannot be read back: {again}"
                    ))
                }
            }
        }
        match self.collection.write() {
            Ok(mut c) => {
                c.index = Ok(next);
                Added::Written
            }
            // The file is the new one: the next start reads it.
            Err(_) => {
                Added::Unknown("the collection's lock is poisoned after the write".to_owned())
            }
        }
    }
}

/// Opens the members of one entry, every one or none.
pub trait Opener {
    /// What one opened member is (an `OwnedFd` on Linux).
    type Fd;
    /// The members at these paths below the collection root, in order; an error (which member and
    /// why) when any of them cannot be opened or may not leave (`fdrule::may_leave`), and then no
    /// fd is kept.
    fn open_all(&self, members: &[PathBuf]) -> Result<Vec<Self::Fd>, String>;
}

/// The volume id of the internal collection (/var/lib/ruyaos/roms). A Devices1 volume id is a
/// udisks object path, so none is this.
pub const INTERNAL_VOLUME: &str = "internal";
/// The longest volume id `EntriesOn` takes, in bytes.
pub const MAX_VOLUME_ID: usize = 256;

/// Where a member file is, until the collection has locations (RUY-1155): every member of every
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

    /// The index with `added` and the text of its file (`Shared::add`); refused for an index that
    /// could not be read and for a file larger than `MAX_INDEX`.
    fn with_added(&self, added: Vec<Entry>) -> Result<(Index, String), String> {
        let index = self
            .index
            .as_ref()
            .map_err(|why| format!("the index is not usable: {why}"))?;
        let next = index.with_added(added);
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

    /// The ids of `ids` that name an entry and are on `volume`, each once, in the order asked
    /// (`Entry::is_on`: every member). `InvalidArgument` for a volume id that is empty, longer than
    /// `MAX_VOLUME_ID` or not plain text, for an id that is not an entry id, or for more than
    /// `MAX_PAGE` ids. An id no entry has, or a volume that holds nothing, is not an error.
    pub fn entries_on(&self, volume: &str, ids: &[String]) -> Result<Vec<String>, Status> {
        if volume.is_empty()
            || volume.len() > MAX_VOLUME_ID
            || !ruya_ids::plain_text(volume)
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

    /// Opens a path by name: the fd is its path; a path named in `refuse` fails the whole call.
    #[derive(Default)]
    struct FakeOpener {
        refuse: Vec<String>,
        asked: RefCell<Vec<Vec<PathBuf>>>,
    }

    impl Opener for FakeOpener {
        type Fd = String;
        fn open_all(&self, members: &[PathBuf]) -> Result<Vec<String>, String> {
            self.asked.borrow_mut().push(members.to_vec());
            let names: Vec<String> = members
                .iter()
                .map(|p| p.to_string_lossy().replace('\\', "/"))
                .collect();
            match names
                .iter()
                .find(|n| self.refuse.iter().any(|r| n.ends_with(r.as_str())))
            {
                Some(n) => Err(format!("{n}: group- or other-writable (mode 0666)")),
                None => Ok(names),
            }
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
            .map(|i| (format!("m{i}.bin"), format!("psx/{}/m{i}.bin", id(1))))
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

    impl crate::mover::StateStore for MemStore {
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
        Entry::new(id(n), "nes".into(), "New".into(), 0, vec![m], &systems()).unwrap()
    }

    /// `add` writes the file first, then swaps; a failed write keeps the old index, and an index
    /// that could not be read is never overwritten.
    #[test]
    fn add_writes_the_index_then_swaps_it() {
        let c = Shared::new(collection(&[entry_json(1, "nes", "A", 1)]));
        let mut store = MemStore {
            fail: true,
            ..MemStore::default()
        };
        assert!(matches!(
            c.add(vec![new_entry(2)], &mut store),
            Added::NotWritten(_)
        ));
        assert_eq!(c.read().unwrap().count(&Filter::default()), Ok((1, 0)));
        store.fail = false;
        assert_eq!(c.add(vec![new_entry(2)], &mut store), Added::Written);
        assert_eq!(c.read().unwrap().count(&Filter::default()), Ok((2, 1)));
        let written = Index::parse(store.index.as_deref().unwrap(), &systems())
            .unwrap()
            .0;
        assert_eq!(c.read().unwrap().index().unwrap(), &written);
        let broken = Shared::new(Collection::new(systems(), Err("garbled".into())));
        let mut store = MemStore::default();
        assert!(matches!(
            broken.add(vec![new_entry(3)], &mut store),
            Added::NotWritten(_)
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
        assert_eq!(c.systems().len(), 2);
    }
}
