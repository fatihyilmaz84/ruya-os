//! The calls of GameData1, without the bus: the systems, a page of entries, and the members of an
//! entry to open. The opening is behind `Opener` (`open::ViewOpener` on Linux, a fake in tests), so
//! the order of the checks and the all-or-nothing answer are tested on any host.

use std::path::PathBuf;

use crate::index::{Entry, Filter, Index};
use crate::layout;
use crate::status::Status;
use crate::systems::{System, Systems};

/// Opens the members of one entry, every one or none.
pub trait Opener {
    /// What one opened member is (an `OwnedFd` on Linux).
    type Fd;
    /// The members at these paths below the collection root, in order; an error (which member and
    /// why) when any of them cannot be opened or may not leave (`fdrule::may_leave`), and then no
    /// fd is kept.
    fn open_all(&self, members: &[PathBuf]) -> Result<Vec<Self::Fd>, String>;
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

    fn index(&self) -> Result<&Index, Status> {
        self.index.as_ref().map_err(|why| {
            eprintln!("ruya-gamedata: the index is not usable: {why}");
            Status::Failed
        })
    }

    /// One page of entries (`Index::page`).
    pub fn entries(&self, filter: &Filter, offset: u32, limit: u32) -> Result<Vec<&Entry>, Status> {
        Ok(self.index()?.page(filter, offset, limit))
    }

    /// The members of entry `id` with their opened fds, in the record's order: `InvalidArgument`
    /// for an id that is not an entry id, `NotFound` when no entry has it, `Failed` when any member
    /// cannot be opened or may not leave (logged; no fd is returned).
    pub fn open<O: Opener>(&self, opener: &O, id: &str) -> Result<Vec<(String, O::Fd)>, Status> {
        if !ruya_ids::valid_entry_id(id) {
            return Err(Status::InvalidArgument);
        }
        let entry = self.index()?.get(id).ok_or(Status::NotFound)?;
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

    #[test]
    fn an_unusable_index_fails_every_entry_call() {
        let c = Collection::new(systems(), Err("garbled".into()));
        let opener = FakeOpener::default();
        assert_eq!(c.open(&opener, &id(1)), Err(Status::Failed));
        assert_eq!(
            c.entries(&Filter::default(), 0, 10).map(|p| p.len()),
            Err(Status::Failed)
        );
        assert_eq!(c.systems().len(), 2);
    }
}
