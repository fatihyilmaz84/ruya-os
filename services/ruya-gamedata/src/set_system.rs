//! `SetSystem` (ADR-048 A36, RUY-1872): files up to `MAX_PAGE` entries under one system, the one
//! way to give a system. An admin's, as FixMatch (the door's and the shell's gate); like it no
//! second writer: it takes the changes' lock (`Shared::try_job`: `busy`, never a wait), plans in
//! `pending.json` and writes the index through `Shared::write`.
//!
//! **Which entries are filed** ([`judge`], under one read lock): each of `ids` in its order, but
//! one that is under the system already (nothing to do), one no entry has (`not-found`) and one
//! whose members an entry of the system has exactly (`duplicate`, `twins::SameEntries`; a disc
//! whose whole set is there is none, A28 point 3), and one that is not there now (`unavailable`,
//! A42 point 7). The hashes compared are those the entry has under the system: the index keeps a
//! file's under every copier-header rule (A37, `Entry::filed`), so no file is opened. Of two with
//! the same members in one call the first is filed and the second is its duplicate; when the first
//! fails, the second takes its reason.
//!
//! **One change**: one plan names every move (`from` and `dir`), each set's folder is renamed whole
//! (`SetFolders::move_set`; one that cannot be is `failed`, it stays where it was, and the others
//! go on), the folders are flushed once, the box art of the moved entries, which showed another
//! game, is removed (A36 point 10, `ArtStore::write_index_without`), then the index is written
//! once. A flush or an index write that fails takes every move back, and nothing is filed. A crash
//! at any step is put right by the start's sweep (`pending::sweep`), which renames each folder to
//! where the index says; so is an index write of which it cannot be told whether it happened.
//!
//! **A set on a drive** (ADR-048 A42, `drive_sets.rs`) is moved first: the plan names it with its
//! location, its folder is renamed and the drive flushed, with the changes' lock let go; then,
//! under that lock again, all ids are judged again, the internal sets are moved and the index is
//! written once for all; last the plan drops the drive's sets. When an import or another change has
//! the lock by then it is not waited for: the folders go back, nothing is filed and the call is
//! `busy`. When the process dies, or the drive is pulled:
//!
//! | After | On the drive | The index | At the next attach (`drive_sets::settle`) |
//! |---|---|---|---|
//! | the plan | under the old system | the old one | nothing to do |
//! | the move | under the new system | the old one | renamed back: it is not filed |
//! | the index | under the new system | the new one | nothing to do: it is filed |
//! | the plan dropped it | under the new system | the new one | nothing is planned |
//!
//! The start's sweep mends none of it, as no drive is there yet; it keeps the plan. Between the move and
//! the index the entry does not open (`failed`). A set whose drive left is `unavailable`, one that could
//! not be moved or flushed is `failed`, and the other ids go on.
//!
//! **After it** ([`Entry::filed`](crate::index::Entry::filed)): a filed entry has no match, so the
//! index write wakes the identification of the system, and then the cover fetch is woken for all of
//! them, also when the index was not written, as their art is gone. One wake each, however many
//! entries.

use std::collections::{HashMap, HashSet};

use crate::art::ArtStore;
use crate::collection::{Collection, IndexWrite, Shared};
use crate::drive_sets;
use crate::fsio::{SetFolders, StateStore};
use crate::index::{Change, Entry, MAX_PAGE};
use crate::layout;
use crate::locations::DriveSource;
use crate::pending::{dirs_of, moved_already, PendingSet, Plan};
use crate::status::Status;
use crate::twins::SameEntries;

/// Why an entry was not filed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reason {
    /// An entry of the system has exactly its members: that entry's id and title.
    Duplicate { twin: String, twin_title: String },
    /// No entry has the id.
    NotFound,
    /// It is on a drive that is not there: its folder cannot be moved.
    Unavailable,
    /// Its folder could not be moved: it is where it was.
    Failed,
}

impl Reason {
    /// The KeptEntry record's `reason`.
    pub fn as_str(&self) -> &'static str {
        match self {
            Reason::Duplicate { .. } => "duplicate",
            Reason::NotFound => "not-found",
            Reason::Unavailable => "unavailable",
            Reason::Failed => "failed",
        }
    }
}

/// An entry that was not filed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Kept {
    pub id: String,
    pub reason: Reason,
}

/// What a call did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Filed {
    /// The entries filed, in the order asked (`EntriesChanged`'s `changed`).
    pub filed: Vec<String>,
    /// The entries not filed, in the order asked; one under the system already is in neither.
    pub kept: Vec<Kept>,
}

/// What becomes of one of the call's ids.
enum Judged {
    /// Under the system already.
    Here,
    Kept(Reason),
    /// To be filed: its folder now, and the entry as it will be.
    File(String, Box<Entry>),
    /// The same members as the call's id at this place, which is filed or fails before it.
    SameAs(usize),
}

/// File the entries `ids` under `system` (module docs). `InvalidArgument` for no id, more than
/// `MAX_PAGE`, one that is not an entry id or is there twice, and a system not in systems.toml;
/// `Busy` while another change runs, or came while a drive was worked on (nothing filed); `Failed` when the index could not be read, or the plan, the
/// flush or the index could not be written (logged; nothing filed, or a later look or the next start decides).
pub fn set_system<C: SetFolders, S: DriveSource>(
    shared: &Shared,
    art: &ArtStore,
    fs: &mut C,
    drives: &S,
    store: &mut dyn StateStore,
    ids: &[String],
    system: &str,
) -> Result<Filed, Status> {
    let mut seen = HashSet::new();
    if ids.is_empty()
        || ids.len() > MAX_PAGE
        || !ids
            .iter()
            .all(|id| ruya_ids::valid_entry_id(id) && seen.insert(id))
        || !shared.read()?.systems_file().contains(system)
    {
        return Err(Status::InvalidArgument);
    }
    let placing = shared.try_placing_for(ids)?;
    let job = shared.try_job()?;
    let judged = judge(&*shared.read()?, ids, system)?;
    let on_drives: Vec<PendingSet> = moves_of(&judged, system)
        .filter(|s| s.location.is_some())
        .collect();
    if on_drives.is_empty() {
        return file(
            shared,
            art,
            fs,
            store,
            ids,
            system,
            judged,
            &OnDrives::default(),
        );
    }
    if placing.is_none() {
        // An entry came to a drive since it was asked: another change ran.
        return Err(Status::Busy);
    }
    Plan::read(&*store, "SetSystem")?.write_for(shared, store, &on_drives, "SetSystem")?;
    drop(job);

    let mut work = drive_sets::work(shared, drives, &on_drives, |fs, s| {
        fs.move_set(from_of(s), &s.dir, &s.id)
    });
    let done = shared.try_job().and_then(|_job| {
        work.check_attached(shared)?;
        // Again: an import or an internal change could run meanwhile.
        let mut now = judge(&*shared.read()?, ids, system)?;
        for (now, before) in now.iter_mut().zip(judged) {
            // What was kept on a drive then was not moved, whatever could be done with it now.
            if matches!(now, Judged::File(_, e) if e.place().is_some())
                && matches!(before, Judged::Kept(_))
            {
                *now = before;
            }
        }
        let ids_moved = on_drives.iter().map(|s| s.id.clone());
        let on_drives = OnDrives {
            moved: ids_moved
                .filter(|id| !work.failed.contains_key(id))
                .collect(),
            failed: work.failed.clone(),
        };
        file(shared, art, fs, store, ids, system, now, &on_drives)
    });
    work.end(shared, store, placing);
    done
}

/// What was done with the call's sets on drives, by entry id.
#[derive(Default)]
struct OnDrives {
    /// Their folder is under the new system, and flushed.
    moved: HashSet<String>,
    failed: HashMap<String, Status>,
}

/// The planned moves of the sets to be filed under `system`.
fn moves_of<'j>(judged: &'j [Judged], system: &'j str) -> impl Iterator<Item = PendingSet> + 'j {
    judged.iter().filter_map(|j| match j {
        Judged::File(from, e) => Some(PendingSet {
            dir: layout::folder_of(system).to_owned(),
            id: e.id.clone(),
            from: Some(from.clone()),
            location: e.place().map(str::to_owned),
        }),
        _ => None,
    })
}

/// Move the internal sets of `judged` to `system`, and write the index with them and those `on_drives` (which the
/// caller settles, whatever comes of it). Under the changes' lock.
#[allow(clippy::too_many_arguments)] // the call's own, and what the drives did
fn file<C: SetFolders>(
    shared: &Shared,
    art: &ArtStore,
    fs: &mut C,
    store: &mut dyn StateStore,
    ids: &[String],
    system: &str,
    judged: Vec<Judged>,
    on_drives: &OnDrives,
) -> Result<Filed, Status> {
    let inside: Vec<PendingSet> = moves_of(&judged, system)
        .filter(|s| s.location.is_none())
        .collect();
    let plan = match inside.is_empty() {
        true => None,
        false => {
            let plan = Plan::read(&*store, "SetSystem")?;
            plan.write_for(shared, store, &inside, "SetSystem")?;
            Some(plan)
        }
    };
    let moved: Vec<PendingSet> = inside
        .into_iter()
        .filter(|s| match fs.move_set(from_of(s), &s.dir, &s.id) {
            Ok(()) => true,
            Err(e) => {
                let from = from_of(s);
                eprintln!(
                    "ruya-gamedata: SetSystem: {from}/{} not moved to {}: {e}",
                    s.id, s.dir
                );
                false
            }
        })
        .collect();
    let filed: HashSet<&str> = moved
        .iter()
        .map(|s| s.id.as_str())
        .chain(on_drives.moved.iter().map(String::as_str))
        .collect();
    let done = outcome(ids, &judged, &filed, &on_drives.failed);
    if moved.is_empty() {
        if let Some(plan) = &plan {
            plan.end(shared, store);
        }
    } else if let Err(e) = fs.flush_moves(&dirs_of(&moved)) {
        eprintln!("ruya-gamedata: SetSystem: the moves are not flushed, taken back: {e}");
        take_back(shared, fs, store, plan.as_ref(), &moved);
        return Err(Status::Failed);
    }
    if done.filed.is_empty() {
        return Ok(done);
    }
    let change = Change {
        replaced: judged
            .into_iter()
            .filter_map(|j| match j {
                Judged::File(_, e) if filed.contains(e.id.as_str()) => Some(*e),
                _ => None,
            })
            .collect(),
        ..Change::default()
    };
    match art.write_index_without(shared, change, store) {
        IndexWrite::Written => {
            if let Some(plan) = plan.filter(|_| !moved.is_empty()) {
                plan.end_moves(shared, store, &moved, &[]);
            }
            Ok(done)
        }
        IndexWrite::NotWritten(why) => {
            eprintln!("ruya-gamedata: SetSystem: {why}; the moves are taken back");
            take_back(shared, fs, store, plan.as_ref(), &moved);
            Err(Status::Failed)
        }
        IndexWrite::Unknown(why) => {
            // index.json may name either system: the plan stays, and the look after the next good
            // write, or the next start (the next attach after it for those on drives), puts the folders where the index says.
            eprintln!("ruya-gamedata: SetSystem: {why}; the moves are left as they are for now");
            Err(Status::Failed)
        }
    }
}

/// What becomes of each of `ids` (module docs), by the index and what is there now.
fn judge(c: &Collection, ids: &[String], system: &str) -> Result<Vec<Judged>, Status> {
    let (index, systems) = (c.index()?, c.systems_file());
    let there = SameEntries::of(index, system);
    let mut first: HashMap<Vec<String>, usize> = HashMap::new();
    let judged = ids
        .iter()
        .enumerate()
        .map(|(at, id)| {
            let Some(entry) = index.get(id) else {
                return Judged::Kept(Reason::NotFound);
            };
            if entry.system == system {
                return Judged::Here;
            }
            if !c.reach(entry).is_here() {
                return Judged::Kept(Reason::Unavailable);
            }
            let filed = match entry.filed(system, systems) {
                Ok(filed) => filed,
                Err(why) => {
                    // The system was checked: a broken invariant.
                    eprintln!("ruya-gamedata: SetSystem {id}: {why}");
                    return Judged::Kept(Reason::Failed);
                }
            };
            // By the hashes it has under the system (A37 point 4).
            let key = SameEntries::key(&filed.members);
            if let Some(twin) = there.get(&key) {
                return Judged::Kept(Reason::Duplicate {
                    twin: twin.id.clone(),
                    twin_title: twin.title.clone(),
                });
            }
            let key: Vec<String> = key.into_iter().map(str::to_owned).collect();
            if let Some(first) = first.get(&key) {
                return Judged::SameAs(*first);
            }
            first.insert(key, at);
            if !filed.read_by_rule(systems) {
                eprintln!(
                    "ruya-gamedata: SetSystem {id}: its import did not hash it by the header rule of {system}: it goes there with the hash it has ({} header bytes skipped); import it again to identify it",
                    filed.header()
                );
            }
            Judged::File(layout::folder_of(&entry.system).to_owned(), Box::new(filed))
        })
        .collect();
    Ok(judged)
}

/// The answer, when the entries `filed` are filed; `failed` is why the others on drives are not.
fn outcome(
    ids: &[String],
    judged: &[Judged],
    filed: &HashSet<&str>,
    failed: &HashMap<String, Status>,
) -> Filed {
    let not_filed = |j: &Judged| match j {
        Judged::Kept(reason) => reason.clone(),
        Judged::File(_, e) if failed.get(&e.id) == Some(&Status::Unavailable) => {
            Reason::Unavailable
        }
        _ => Reason::Failed,
    };
    let mut done = Filed::default();
    for (id, j) in ids.iter().zip(judged) {
        let reason = match j {
            Judged::Here => continue,
            Judged::File(..) if filed.contains(id.as_str()) => {
                done.filed.push(id.clone());
                continue;
            }
            Judged::File(..) | Judged::Kept(_) => not_filed(j),
            Judged::SameAs(first) => match &judged[*first] {
                Judged::File(_, e) if filed.contains(e.id.as_str()) => Reason::Duplicate {
                    twin: e.id.clone(),
                    twin_title: e.title.clone(),
                },
                first => not_filed(first),
            },
        };
        done.kept.push(Kept {
            id: id.clone(),
            reason,
        });
    }
    done
}

/// Where a planned move starts.
fn from_of(s: &PendingSet) -> &str {
    s.from.as_deref().unwrap_or(&s.dir)
}

/// Moves the index does not name are taken back (each folder renamed to `from` again). Those that
/// cannot be, or all when the folders cannot be flushed, stay planned: a look is asked for (`Plan::end_moves`).
fn take_back<C: SetFolders>(
    shared: &Shared,
    fs: &mut C,
    store: &mut dyn StateStore,
    plan: Option<&Plan>,
    moved: &[PendingSet],
) {
    let Some(plan) = plan.filter(|_| !moved.is_empty()) else {
        return; // nothing internal was moved
    };
    let mut left: Vec<PendingSet> = Vec::new();
    for s in moved {
        let from = from_of(s);
        if let Err(e) = moved_already(fs.move_set(&s.dir, from, &s.id)) {
            eprintln!(
                "ruya-gamedata: SetSystem {}: not moved back to {from} now: {e}",
                s.id
            );
            left.push(s.clone());
        }
    }
    if let Err(e) = fs.flush_moves(&dirs_of(moved)) {
        eprintln!("ruya-gamedata: SetSystem: the way back is not flushed, the plan stays: {e}");
        left = moved.to_vec();
    }
    plan.end_moves(shared, store, &[], &left);
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    use super::*;
    use crate::collection::Work;
    use crate::fetch::tests::webp;
    use crate::fsio::CollectionDir;
    use crate::ident::tests::{encode, row, Ident};
    use crate::ident::Tables;
    use crate::index::{Filter, Index};
    use crate::locations::tests::Drives;
    use crate::manage;
    use crate::pending::{pending_text, settle_left, sweep};
    use crate::testsupport::{
        agrees, art_files, art_of, crashed, id, image_systems, ok, planted, planted_in, problems,
        sha1_of, systems, with_art, World,
    };

    fn file_in(w: &mut World, ids: &[&String], system: &str) -> Result<Filed, Status> {
        let ids: Vec<String> = ids.iter().map(|id| (*id).clone()).collect();
        set_system(
            &w.collection,
            &w.art,
            &mut w.fs,
            &Drives::new(),
            &mut w.store,
            &ids,
            system,
        )
    }

    /// The answer when all of `ids` are filed.
    fn filed(ids: &[&String]) -> Result<Filed, Status> {
        Ok(Filed {
            filed: ids.iter().map(|id| (*id).clone()).collect(),
            kept: vec![],
        })
    }

    fn kept(id: &str, reason: Reason) -> Kept {
        Kept {
            id: id.to_owned(),
            reason,
        }
    }

    fn duplicate(twin: &str, title: &str) -> Reason {
        Reason::Duplicate {
            twin: twin.to_owned(),
            twin_title: title.to_owned(),
        }
    }

    fn system_of(w: &World, id: &str) -> String {
        w.collection
            .read()
            .unwrap()
            .index()
            .unwrap()
            .get(id)
            .unwrap()
            .system
            .clone()
    }

    /// The header and the sha1 its record serves.
    fn dump_of(w: &World, id: &str) -> (u32, String) {
        let index = w.reread();
        let e = index.get(id).unwrap();
        (e.header(), e.primary().sha1.clone())
    }

    /// A file of `len` bytes. (As a `.dsk`, which several systems list, it needs a system.)
    fn file_of(len: usize) -> Vec<u8> {
        (0..len).map(|i| (i % 251) as u8).collect()
    }

    /// Import `file` under this name; its entry's id.
    fn import_one(w: &mut World, name: &str, file: &[u8], draw: u8) -> String {
        let staged = w.stage.entry(0, &[(name, file)]);
        w.draws = vec![[draw; ruya_ids::ENTRY_ID_BYTES]];
        ok(&w.run(&[staged]).unwrap()).remove(0)
    }

    /// The entry of `file` alone, headerless, as a clean dump of `system` in the index.
    fn plant_clean(w: &mut World, id: String, system: &str, dump: &[u8]) -> String {
        let entry = Entry::new(
            id.clone(),
            system.to_owned(),
            "Clean".to_owned(),
            crate::index::Shape::SINGLE,
            vec![crate::index::Member {
                name: "Clean.bin".to_owned(),
                size: dump.len() as u64,
                sha1: sha1_of(dump),
            }],
            1,
            &image_systems(),
        );
        let folder = w.path(&format!("{}/{id}", layout::folder_of(system)));
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::write(folder.join("Clean.bin"), dump).unwrap();
        let change = Change {
            added: vec![entry.unwrap()],
            ..Change::default()
        };
        let written = w.collection.write(change, &mut w.store);
        assert_eq!(written, IndexWrite::Written);
        id
    }

    /// ADR-048 A42 point 7: an entry on a drive that is away stays under its system (`unavailable`),
    /// the others are filed; so does one whose drive is said to be there and does not open
    /// (`drive_sets.rs` has the calls on a drive that is).
    #[test]
    fn an_entry_on_an_absent_drive_is_kept() {
        let (mut w, set, one) = planted();
        w.on_a_drive(&[&set]);
        let got = file_in(&mut w, &[&set, &one], "psx").unwrap();
        assert_eq!(got.filed, std::slice::from_ref(&one));
        assert_eq!(got.kept, [kept(&set, Reason::Unavailable)]);
        assert_eq!(system_of(&w, &set), "");
        w.plug_in();
        let got = file_in(&mut w, &[&set], "psx").unwrap();
        assert_eq!(got.kept, [kept(&set, Reason::Unavailable)]);
        assert_eq!(system_of(&w, &set), "");
    }

    /// Each system of the image with a header rule: its id, the header and a file length with one.
    const RULED: [(&str, usize, usize); 5] = [
        ("nes", 16, 4 * 1024 + 16),
        ("snes", 512, 4 * 1024 + 512),
        ("fds", 16, 65500 + 16),
        ("atari7800", 128, 4 * 1024 + 128),
        ("lynx", 64, 4 * 1024 + 64),
    ];

    /// ADR-048 A37 points 1 and 3: a headered file imported with no system gets, under each system
    /// with a rule, the header and the body's sha1, so it matches the dat's row of the body; no
    /// member is opened. Under a system without a rule it is the whole file again.
    #[test]
    fn a_headered_file_gets_the_reading_of_its_new_system() {
        for (system, header, len) in RULED {
            let mut w = World::with_systems(image_systems());
            let file = file_of(len);
            let id = import_one(&mut w, "Game.dsk", &file, 1);
            let whole = (0, sha1_of(&file));
            let body = (header as u32, sha1_of(&file[header..]));
            assert_eq!(system_of(&w, &id), "");
            assert_eq!(dump_of(&w, &id), whole);
            let opens = (w.fs.opens, w.stage.opens.clone());
            assert_eq!(file_in(&mut w, &[&id], system), filed(&[&id]));
            assert_eq!(dump_of(&w, &id), body, "{system}");
            {
                let c = w.collection.read().unwrap();
                let mut table = ruya_romfetch_wire::table::Table::new();
                table
                    .insert(row(&file[header..], "Game (USA)", "USA"))
                    .unwrap();
                let entries = c.index().unwrap().all();
                let found = crate::ident::identify(entries, c.systems_file(), system, &table);
                assert_eq!(found.len(), 1, "{system}");
                assert_eq!(found[0].title, "Game (USA)");
            }
            assert_eq!(file_in(&mut w, &[&id], "psx"), filed(&[&id]));
            assert_eq!(dump_of(&w, &id), whole, "{system}");
            assert_eq!(file_in(&mut w, &[&id], system), filed(&[&id]));
            assert_eq!(dump_of(&w, &id), body, "{system}");
            assert_eq!((w.fs.opens, w.stage.opens.clone()), opens, "{system}");
        }
    }

    /// A37 point 3: from one system with a rule to another, and back.
    #[test]
    fn a_file_goes_between_two_rules_and_back() {
        // 512 over a multiple of 1024 and 16 over a multiple of 65500.
        let both = (1..)
            .map(|sides| sides * 65500 + 16)
            .find(|len| len % 1024 == 512)
            .unwrap();
        for (len, name, first, other) in [
            (both, "Game.fds", ("fds", 16), ("snes", 512)),
            (4 * 1024 + 16, "Game.nes", ("nes", 16), ("snes", 0)),
        ] {
            let mut w = World::with_systems(image_systems());
            let file = file_of(len);
            let mut staged = w.stage.entry(0, &[(name, &file)]);
            staged.members[0].sha1 = sha1_of(&file[first.1..]);
            let id = ok(&w.run(&[staged]).unwrap()).remove(0);
            assert_eq!(system_of(&w, &id), first.0);
            for (system, header) in [other, first] {
                assert_eq!(file_in(&mut w, &[&id], system), filed(&[&id]));
                let want = (header as u32, sha1_of(&file[header..]));
                assert_eq!(dump_of(&w, &id), want, "{name} under {system}");
            }
        }
    }

    /// A37 point 4: a headered file is the duplicate of its clean dump, in the target system
    /// already or filed by the same call, whichever comes first.
    #[test]
    fn a_headered_file_is_the_duplicate_of_its_clean_dump() {
        let file = file_of(4 * 1024 + 512);
        for there in [true, false] {
            let mut w = World::with_systems(image_systems());
            let headered = import_one(&mut w, "Game.dsk", &file, 1);
            let system = if there { "snes" } else { "" };
            let clean = plant_clean(&mut w, id(9), system, &file[512..]);
            if there {
                let done = file_in(&mut w, &[&headered], "snes").unwrap();
                assert_eq!(done.kept, [kept(&headered, duplicate(&clean, "Clean"))]);
                assert_eq!(system_of(&w, &headered), "");
                assert_eq!(dump_of(&w, &headered), (0, sha1_of(&file)));
            } else {
                let done = file_in(&mut w, &[&clean, &headered], "snes").unwrap();
                assert_eq!(done.filed, std::slice::from_ref(&clean));
                assert_eq!(done.kept, [kept(&headered, duplicate(&clean, "Clean"))]);
            }
            // Under a system without a rule they are two files.
            assert_eq!(
                file_in(&mut w, &[&headered, &clean], "psx"),
                filed(&[&headered, &clean])
            );
        }
        let mut w = World::with_systems(image_systems());
        let headered = import_one(&mut w, "Game.dsk", &file, 1);
        let clean = plant_clean(&mut w, id(9), "", &file[512..]);
        let done = file_in(&mut w, &[&headered, &clean], "snes").unwrap();
        assert_eq!(done.kept, [kept(&clean, duplicate(&headered, "Game"))]);
        assert_eq!(agrees(&w).len(), 2);
    }

    /// A37 point 7: a file imported again is a duplicate after it was filed under a system with a
    /// header rule or without one. Its other readings are not its own: a clean dump beside a file
    /// filed whole is another file. Known under its own system only: the same bytes named as
    /// another system's come in (A18.7).
    #[test]
    fn a_file_imported_again_after_it_was_filed_is_a_duplicate() {
        let file = file_of(4 * 1024 + 512);
        for (system, clean) in [("snes", "duplicate"), ("psx", "ok")] {
            let mut w = World::with_systems(image_systems());
            let id = import_one(&mut w, "Game.dsk", &file, 1);
            assert_eq!(file_in(&mut w, &[&id], system), filed(&[&id]));
            w.draws = vec![[2; ruya_ids::ENTRY_ID_BYTES], [3; ruya_ids::ENTRY_ID_BYTES]];
            let again = w.stage.entry(0, &[("Game.dsk", &file)]);
            let dump = w.stage.entry(0, &[("Clean.dsk", &file[512..])]);
            let other = w.stage.entry(0, &[("Game.gba", &file)]);
            let moved = w.run(&[again, dump, other]).unwrap();
            assert_eq!(problems(&moved), ["duplicate", clean, "ok"], "{system}");
        }
    }

    /// `n` entries that need a system, each a CHD of its own bytes; their ids.
    fn pile(w: &mut World, n: u8) -> Vec<String> {
        let staged: Vec<_> = (0..n)
            .map(|i| {
                let name = format!("Game {i}.chd");
                w.stage
                    .entry(0, &[(name.as_str(), &crate::testsupport::chd(&[i]))])
            })
            .collect();
        ok(&w.run(&staged).unwrap())
    }

    /// An entry like `of` under `system` with the id `twin_id`, in the index and with its folder: a
    /// pair no import can make any more (A18 point 7), as an older one could have left it.
    fn plant_twin(w: &mut World, of: &str, twin_id: String, system: &str) -> String {
        let mut twin = w.reread().get(of).unwrap().clone();
        let from = w.path(&format!("{}/{of}", layout::folder_of(&twin.system)));
        let to = w.path(&format!("{}/{twin_id}", layout::folder_of(system)));
        std::fs::create_dir_all(&to).unwrap();
        for m in &twin.members {
            std::fs::copy(from.join(&m.name), to.join(&m.name)).unwrap();
        }
        twin.id = twin_id.clone();
        twin.system = system.to_owned();
        twin.title = format!("Twin {}", twin.title);
        let change = Change {
            added: vec![twin],
            ..Change::default()
        };
        assert_eq!(
            w.collection.write(change, &mut w.store),
            IndexWrite::Written
        );
        twin_id
    }

    /// Criterion: 22 ids are one change, one plan (written and ended), one flush of the folders and
    /// one index write.
    #[test]
    fn many_entries_are_one_change() {
        let mut w = World::new();
        let ids = pile(&mut w, 22);
        let (index, plans) = (w.store.index_writes, w.store.pending_writes.len());
        let flushes = w.fs.flushes;
        let all: Vec<&String> = ids.iter().collect();
        assert_eq!(file_in(&mut w, &all, "psx"), filed(&all));
        assert_eq!(w.store.index_writes, index + 1);
        assert_eq!(w.store.pending_writes.len(), plans + 2);
        assert_eq!(w.fs.flushes, flushes + 1);
        let left = agrees(&w);
        assert_eq!(left.len(), 22);
        assert!(left.iter().all(|(_, system)| system == "psx"), "{left:?}");
    }

    /// Criterion: a copy, a missing id and a move that fails are kept, in the order asked, and the
    /// rest are filed; an entry under the system already is neither.
    #[test]
    fn what_cannot_be_filed_is_kept_and_the_rest_filed() {
        let mut w = World::new();
        let ids = pile(&mut w, 4);
        let [a, copy, stuck, b] = [&ids[0], &ids[1], &ids[2], &ids[3]];
        let twin = plant_twin(&mut w, copy, id(90), "psx");
        let gone = id(91);
        // The moves are a's, stuck's and b's.
        w.fs.fail_next_move(2);
        let done = file_in(&mut w, &[&gone, a, &twin, copy, stuck, b], "psx");
        let want = Filed {
            filed: vec![a.clone(), b.clone()],
            kept: vec![
                kept(&gone, Reason::NotFound),
                kept(copy, duplicate(&twin, "Twin Game 1")),
                kept(stuck, Reason::Failed),
            ],
        };
        assert_eq!(done, Ok(want));
        assert_eq!(system_of(&w, copy), "");
        assert_eq!(system_of(&w, stuck), "");
        assert_eq!(agrees(&w).len(), 5);
        // Asked again, the one that failed is filed; what is filed is nothing to do.
        assert_eq!(file_in(&mut w, &[a, stuck], "psx"), filed(&[stuck]));
        // Nothing to file writes nothing.
        let writes = (w.store.index_writes, w.store.pending_writes.len());
        assert_eq!(file_in(&mut w, &[a, b], "psx"), filed(&[]));
        assert_eq!(
            file_in(&mut w, &[&gone], "psx"),
            Ok(Filed {
                filed: vec![],
                kept: vec![kept(&gone, Reason::NotFound)]
            })
        );
        assert_eq!(writes, (w.store.index_writes, w.store.pending_writes.len()));
    }

    /// The twin named is the entry of the lowest id among several (A36 point 3).
    #[test]
    fn the_twin_is_the_lowest_id() {
        let mut w = World::new();
        let copy = pile(&mut w, 1).remove(0);
        for n in [80, 70, 90] {
            plant_twin(&mut w, &copy, id(n), "psx");
        }
        // The lowest id is not the first in the index's order (system, title, id).
        let retitled = manage::fix_match(
            &w.collection,
            &Tables::in_state(w.state.path()),
            &w.art,
            &mut w.store,
            &id(70),
            &manage::Fix::new("title", "Zed").unwrap(),
        );
        assert_eq!(retitled, Ok(true));
        let done = file_in(&mut w, &[&copy], "psx").unwrap();
        assert_eq!(done.kept, [kept(&copy, duplicate(&id(70), "Zed"))]);
        // Of another system the entry is no copy.
        assert_eq!(file_in(&mut w, &[&copy], "nes"), filed(&[&copy]));
    }

    /// A36 point 4: of equal entries in one call the first is filed, the others are its duplicates;
    /// when the first fails they take its reason, and none is tried in its place.
    #[test]
    fn of_equal_entries_the_first_is_filed() {
        for fails in [false, true] {
            let mut w = World::new();
            let first = pile(&mut w, 1).remove(0);
            // Of a lower id than the first: the order asked decides, not the id.
            let second = plant_twin(&mut w, &first, id(0), "");
            let third = plant_twin(&mut w, &first, id(77), "nes");
            if fails {
                w.fs.fail_next_move(1);
            }
            let done = file_in(&mut w, &[&first, &second, &third], "psx").unwrap();
            let (want, reason) = if fails {
                (vec![], Reason::Failed)
            } else {
                (vec![first.clone()], duplicate(&first, "Game 0"))
            };
            assert_eq!(done.filed, want);
            let mut left = vec![kept(&second, reason.clone()), kept(&third, reason)];
            if fails {
                left.insert(0, kept(&first, Reason::Failed));
            }
            assert_eq!(done.kept, left);
            assert_eq!(system_of(&w, &second), "");
            assert_eq!(system_of(&w, &third), "nes");
            assert_eq!(agrees(&w).len(), 3);
        }
    }

    /// Criterion: what is not of its form is refused with nothing changed: no id, 501, one that is
    /// no entry id, one that is there twice, a system not in systems.toml.
    #[test]
    fn a_call_not_of_its_form_is_refused() {
        let (mut w, set, one) = planted();
        let writes = w.store.pending_writes.len();
        let numbered = |n: usize| -> Vec<String> { (0..n).map(|i| format!("{i:032x}")).collect() };
        let ask = |w: &mut World, ids: &[String], system: &str| {
            set_system(
                &w.collection,
                &w.art,
                &mut w.fs,
                &Drives::new(),
                &mut w.store,
                ids,
                system,
            )
        };
        for ids in [
            vec![],
            numbered(MAX_PAGE + 1),
            vec![set.clone(), "../x".to_owned()],
            vec!["AB".repeat(16)],
            vec![set.clone(), one.clone(), set.clone()],
        ] {
            assert_eq!(ask(&mut w, &ids, "psx"), Err(Status::InvalidArgument));
        }
        for system in ["snes", "", "NES", "needs-system", "../psx"] {
            assert_eq!(
                file_in(&mut w, &[&set], system),
                Err(Status::InvalidArgument),
                "{system:?}"
            );
        }
        assert_eq!(system_of(&w, &set), "");
        assert_eq!(w.store.pending_writes.len(), writes);
        assert_eq!(agrees(&w).len(), 2);
        let most = ask(&mut w, &numbered(MAX_PAGE), "psx").unwrap();
        assert_eq!(most.kept.len(), MAX_PAGE);
    }

    /// While a job or another change holds the collection the call answers `busy` at once.
    #[test]
    fn a_call_during_an_import_is_busy() {
        let (mut w, set, _) = planted();
        let shared = std::sync::Arc::clone(&w.collection);
        let job = shared.job().unwrap();
        assert_eq!(file_in(&mut w, &[&set], "psx"), Err(Status::Busy));
        drop(job);
        assert_eq!(system_of(&w, &set), "");
        assert_eq!(file_in(&mut w, &[&set], "psx"), filed(&[&set]));
    }

    /// Criterion: a call cut short at any step leaves every entry whole in one system after the
    /// next start, its folder where the index says, and its header and hash those of that system
    /// (A37 point 3).
    #[test]
    fn a_call_cut_short_at_any_step_agrees_after_the_sweep() {
        type Kill = fn(&mut World);
        // The moves are three, of which the second fails.
        let steps: [(&str, Kill, bool, usize); 9] = [
            (
                "writing the plan",
                |w| w.store.die_at_next_pending_write(1),
                false,
                0,
            ),
            (
                "before the first move",
                |w| w.fs.die_before_move = Some(1),
                false,
                3,
            ),
            (
                "after the first move",
                |w| w.fs.die_after_move = Some(1),
                false,
                3,
            ),
            (
                "before the last move",
                |w| w.fs.die_before_move = Some(3),
                false,
                3,
            ),
            (
                "after the last move",
                |w| w.fs.die_after_move = Some(3),
                false,
                3,
            ),
            (
                "flushing the folders",
                |w| w.fs.die_at_flush = true,
                false,
                3,
            ),
            ("writing the index", |w| w.store.index_dies = true, false, 3),
            (
                "ending the plan",
                |w| w.store.die_at_next_pending_write(2),
                true,
                3,
            ),
            ("nothing", |_| {}, true, 0),
        ];
        for (step, kill, done, swept) in steps {
            let (mut w, set, one) = planted_in(image_systems());
            let file = file_of(4 * 1024 + 512);
            let other = import_one(&mut w, "Other.dsk", &file, 9);
            w.fs.fail_next_move(2);
            kill(&mut w);
            let mut call = || drop(file_in(&mut w, &[&set, &one, &other], "snes"));
            if step == "nothing" {
                call();
            } else {
                crashed(call);
            }
            assert_eq!(w.restart().moved, swept, "{step}");
            let mut left = agrees(&w);
            let header = if done { 512 } else { 0 };
            assert_eq!(
                dump_of(&w, &other),
                (header as u32, sha1_of(&file[header..])),
                "{step}"
            );
            let to = |system: &str| if done { "snes" } else { system }.to_owned();
            let mut want = [(set, to("")), (one, "nes".to_owned()), (other, to(""))];
            left.sort();
            want.sort();
            assert_eq!(left, want, "{step}");
        }
    }

    /// A36 points 5 and 10: a flush or an index write that fails takes every move back: `failed`,
    /// each folder where it was, the plan ended. The art goes just before the index write, so only
    /// after that one is it gone, and the cover fetch woken to get it again.
    #[test]
    fn a_call_that_cannot_complete_is_taken_back() {
        type Fail = fn(&mut World);
        let fails: [(Fail, bool); 2] = [
            (|w| w.fs.fail_next_flush(1), false),
            (|w| w.store.index_fails = true, true),
        ];
        for (fail, art_gone) in fails {
            let (mut w, set, one) = planted();
            with_art(&w, &[&set, &one]);
            let woken = w.woken();
            let before = agrees(&w);
            fail(&mut w);
            assert_eq!(file_in(&mut w, &[&set, &one], "psx"), Err(Status::Failed));
            assert_eq!(agrees(&w), before);
            assert!(w.path(&format!("needs-system/{set}/Disc.cue")).exists());
            let (art, work) = if art_gone {
                ("", vec![Work::Art(vec![set.clone(), one])])
            } else {
                ("t1", vec![])
            };
            assert_eq!(art_of(&w, &set), art);
            assert_eq!(*woken.lock().unwrap(), work);
        }
    }

    /// A36 point 10: a call cut short after the removal of the art, or after the index write, never
    /// leaves an old cover: the entries moved have none after the next start, another keeps its own.
    #[test]
    fn a_call_cut_short_never_leaves_the_old_cover() {
        type Kill = fn(&mut World);
        let steps: [(&str, Kill, bool); 3] = [
            ("the removal", |w| w.store.index_dies = true, false),
            ("the index write", |w| w.store.index_dies_after = true, true),
            ("the swap", |w| w.store.die_at_next_pending_write(2), true),
        ];
        for (after, kill, done) in steps {
            let (mut w, set, one) = planted();
            let other = import_one(&mut w, "Other.nes", b"other", 9);
            with_art(&w, &[&set, &one, &other]);
            kill(&mut w);
            crashed(|| drop(file_in(&mut w, &[&set, &one], "psx")));
            w.restart();
            assert_eq!(system_of(&w, &one), if done { "psx" } else { "nes" });
            let kept = crate::art::tests::art(&other, "t1");
            assert_eq!(art_files(&w), [kept], "{after}");
            agrees(&w);
        }
    }

    /// A36 point 5: when it cannot be told whether the index was written nothing is undone, and
    /// the next start puts the folders where the index says.
    #[test]
    fn an_index_write_of_unknown_end_is_left_to_the_next_start() {
        let (mut w, set, one) = planted();
        with_art(&w, &[&set, &one]);
        let woken = w.woken();
        w.store.index_flush_fails = true;
        w.store.index_unreadable = true;
        assert_eq!(file_in(&mut w, &[&set, &one], "psx"), Err(Status::Failed));
        assert_eq!(w.pending().len(), 2);
        // Nothing is fetched by the old index, which the next start may not have any more.
        assert_eq!(*woken.lock().unwrap(), []);
        assert_eq!(art_files(&w), [""; 0]);
        w.store.index_flush_fails = false;
        w.store.index_unreadable = false;
        assert_eq!(w.restart().moved, 2);
        // This write had happened.
        assert!(agrees(&w).iter().all(|(_, system)| system == "psx"));
    }

    /// RUY-2279: the next index write that succeeds makes the file known again, and asks for the look that puts
    /// the folders back where the index says: the game opens without a restart. A failure is tried again,
    /// and a lock that is taken is not waited for, but asks for a look when it is let go of.
    #[test]
    fn a_write_after_one_of_unknown_end_settles_the_console() {
        let (mut w, set, one) = planted();
        let asked = Arc::new(AtomicUsize::new(0));
        let looks = {
            let asked = Arc::clone(&asked);
            move || asked.swap(0, Ordering::SeqCst)
        };
        let shared = Arc::clone(&w.collection);
        shared.on_look(Box::new(move || {
            asked.fetch_add(1, Ordering::SeqCst);
        }));
        w.store.index_flush_fails = true;
        assert_eq!(file_in(&mut w, &[&one], "psx"), Err(Status::Failed));
        w.store.index_flush_fails = false;
        assert!(!settle_left(&shared, &mut w.fs, &mut w.store));
        assert_eq!((looks(), w.pending().len()), (0, 1), "nobody knows yet");
        assert_eq!(file_in(&mut w, &[&set], "psx"), filed(&[&set]));
        assert_eq!(looks(), 1);

        let placing = shared.try_placing().unwrap();
        assert!(!settle_left(&shared, &mut w.fs, &mut w.store));
        drop(placing);
        assert_eq!(looks(), 1, "a change of the drives ended");
        let job = shared.job().unwrap();
        assert!(!settle_left(&shared, &mut w.fs, &mut w.store));
        assert_eq!((looks(), w.pending().len()), (0, 1));
        drop(job);
        assert_eq!(looks(), 1, "an import ended");
        w.fs.fail_next_move(1);
        assert!(settle_left(&shared, &mut w.fs, &mut w.store), "again");
        assert_eq!(w.pending().len(), 1);
        assert!(!settle_left(&shared, &mut w.fs, &mut w.store));
        let mut games = [(set, "psx".to_owned()), (one, "nes".to_owned())];
        games.sort();
        let mut there = agrees(&w);
        there.sort();
        assert_eq!(there, games);
        // Once is enough, and none of the tries asked for a look itself.
        assert_eq!(looks(), 0);
        w.fs.fail_next_move(1);
        assert!(!settle_left(&shared, &mut w.fs, &mut w.store));
        drop(shared.job().unwrap());
        assert_eq!(looks(), 0);
    }

    /// A set that is planned already is not written to the plan twice.
    #[test]
    fn a_kept_set_is_in_the_plan_once() {
        let (mut w, _, _) = planted();
        let set = |n: u8| PendingSet {
            dir: "nes".into(),
            id: id(n),
            from: None,
            location: None,
        };
        w.store.write_pending(&pending_text(&[set(90)])).unwrap();
        let shared = Arc::clone(&w.collection);
        let plan = Plan::read(&w.store, "a test").unwrap();
        let own = [set(90), set(91)];
        plan.write(&shared, &mut w.store, &own).unwrap();
        assert_eq!(w.pending(), own);
    }

    /// A look passes over the sets that a move copies to the console. When the copy ends and leaves them
    /// planned, another one is asked for; not when no look saw them.
    #[test]
    fn a_look_that_passed_over_a_copy_is_made_again() {
        let (mut w, _, _) = planted();
        let shared = Arc::clone(&w.collection);
        let asked = Arc::new(AtomicUsize::new(0));
        let asks = Arc::clone(&asked);
        shared.on_look(Box::new(move || {
            asks.fetch_add(1, Ordering::SeqCst);
        }));
        let left = PendingSet {
            dir: "nes".into(),
            id: id(90),
            from: None,
            location: None,
        };
        let text = pending_text(std::slice::from_ref(&left));
        w.store.write_pending(&text).unwrap();
        drop(shared.copy_guard(None, [id(90)].into_iter()));
        assert_eq!(asked.load(Ordering::SeqCst), 0);
        let copying = shared.copy_guard(None, [id(90)].into_iter());
        shared.settle_inside_later();
        assert!(!settle_left(&shared, &mut w.fs, &mut w.store));
        assert_eq!(w.pending(), [left]);
        drop(copying);
        assert_eq!(asked.load(Ordering::SeqCst), 1);
        assert!(!settle_left(&shared, &mut w.fs, &mut w.store));
        assert!(w.pending().is_empty());
    }

    /// While the index left an entry out nothing in the console is removed by it, as at the start.
    #[test]
    fn a_left_out_entry_keeps_what_is_planned_in_the_console() {
        let (mut w, set, one) = planted();
        let text = w.store.read_index().unwrap().unwrap();
        let mut doc: serde_json::Value = serde_json::from_str(&text).unwrap();
        for e in doc["entries"].as_array_mut().unwrap() {
            if e["id"] == one.as_str() {
                e["system"] = "nosuch".into();
            }
        }
        w.store.write_index(&doc.to_string()).unwrap();
        let (index, left_out) = Index::read(w.state.path(), &systems()).unwrap();
        assert_eq!(left_out.len(), 1);
        w.collection = Arc::new(Shared::new(Collection::new(systems(), Ok(index))));
        let planned = [&set, &one].map(|id| PendingSet {
            dir: "nes".into(),
            id: id.clone(),
            from: None,
            location: None,
        });
        w.store.write_pending(&pending_text(&planned)).unwrap();
        w.collection.settle_inside_later();
        settle_left(&w.collection, &mut w.fs, &mut w.store);
        assert_eq!(w.pending(), planned);
        assert!(w.path(&format!("nes/{one}")).is_dir());
    }

    /// Moves that cannot be taken back are kept for the next start, those alone; when the way back
    /// is not flushed, all of them are.
    #[test]
    fn what_is_not_taken_back_is_left_to_the_next_start() {
        // Two moves, then the two back.
        let (mut w, set, one) = planted();
        let before = agrees(&w);
        w.store.index_fails = true;
        w.fs.fail_next_move(4);
        assert_eq!(file_in(&mut w, &[&set, &one], "psx"), Err(Status::Failed));
        let left = w.pending();
        assert_eq!(left.len(), 1);
        assert_eq!(left[0].id, one);
        assert_eq!(w.restart().moved, 1);
        assert_eq!(agrees(&w), before);

        w.store.index_fails = true;
        w.fs.fail_next_flush(2);
        assert_eq!(file_in(&mut w, &[&set, &one], "psx"), Err(Status::Failed));
        assert_eq!(w.pending().len(), 2);
        // The set is where it was, so it can be filed now; its kept move is over with that.
        w.store.index_fails = false;
        assert_eq!(file_in(&mut w, &[&set], "nes"), filed(&[&set]));
        let left = w.pending();
        assert_eq!(left.len(), 1);
        assert_eq!(left[0].id, one);
        assert!(!w.restart().kept);
        assert!(agrees(&w).iter().all(|(_, system)| system == "nes"));
    }

    /// The start's sweep keeps the plan while the folders it moved are not flushed.
    #[test]
    fn a_sweep_whose_moves_are_not_flushed_is_done_again() {
        let (mut w, set, _) = planted();
        w.fs.die_after_move = Some(1);
        crashed(|| drop(file_in(&mut w, &[&set], "psx")));
        let index = w.reread();
        w.fs.fail_next_flush(1);
        let swept = sweep(&mut w.fs, &mut w.store, Some(&index));
        assert!(swept.kept && swept.again);
        assert_eq!(w.pending().len(), 1);
        assert!(!w.restart().kept);
        assert_eq!(agrees(&w).len(), 2);
    }

    /// Review r1 of RUY-1399 (blocking): a move the plan kept (its take-back failed) and then a
    /// Delete of the same entry leave no folder after the next start, and the plan is emptied.
    #[test]
    fn a_kept_move_and_a_delete_leave_no_orphan() {
        let (mut w, set, one) = planted();
        w.store.index_fails = true;
        w.fs.fail_next_move(2);
        assert_eq!(file_in(&mut w, &[&set], "psx"), Err(Status::Failed));
        assert!(
            w.path(&format!("psx/{set}/Disc.cue")).exists(),
            "moved, not taken back"
        );
        assert_eq!(w.pending().len(), 1, "the move is kept for the next start");
        w.store.index_fails = false;
        // Its folder is not where the index says: it cannot be filed until the next start.
        assert_eq!(
            file_in(&mut w, &[&set], "psx").unwrap().kept,
            [kept(&set, Reason::Failed)]
        );
        assert_eq!(w.pending().len(), 1, "and its kept move stays");
        let removed = manage::delete(
            &w.collection,
            &mut w.fs,
            &Drives::new(),
            &mut w.store,
            &w.art,
            std::slice::from_ref(&set),
        );
        assert_eq!(removed, Ok(vec![set.clone()]));
        let swept = w.restart();
        assert_eq!(swept.unlisted, 1, "{swept:?}");
        assert_eq!(agrees(&w), [(one, "nes".to_owned())]);
        assert!(!w.path(&format!("psx/{set}")).exists());
        assert!(!w.path(&format!("needs-system/{set}")).exists());
    }

    /// An entry whose folder is gone, or whose place is taken, is `failed` and its index record as
    /// it was; nothing is left planned.
    #[test]
    fn an_entry_whose_folder_cannot_move_is_failed() {
        let (mut w, set, one) = planted();
        std::fs::remove_dir_all(w.path(&format!("needs-system/{set}"))).unwrap();
        std::fs::create_dir_all(w.path(&format!("psx/{one}"))).unwrap();
        let done = file_in(&mut w, &[&set, &one], "psx").unwrap();
        assert_eq!(done.filed, [""; 0]);
        assert_eq!(
            done.kept,
            [kept(&set, Reason::Failed), kept(&one, Reason::Failed)]
        );
        let index = w.reread();
        assert_eq!(index.get(&set).unwrap().system, "");
        assert_eq!(index.get(&one).unwrap().system, "nes");
        assert!(w.path(&format!("nes/{one}/Game.nes")).exists());
        assert!(w.pending().is_empty(), "nothing moved: the plan is ended");
    }

    /// RUY-1399, criterion 1: a set that needs a system moves whole and is served from then on; it
    /// goes on to another system the same way.
    #[test]
    fn a_system_fix_moves_the_whole_set() {
        let (mut w, set, one) = planted();
        let served = |w: &World| w.collection.read().unwrap().count(&Filter::default());
        assert_eq!(served(&w), Ok((1, 3)));
        assert_eq!(file_in(&mut w, &[&set], "psx"), filed(&[&set]));
        let mut left = agrees(&w);
        left.sort();
        let mut want = vec![(set.clone(), "psx".to_owned()), (one, "nes".to_owned())];
        want.sort();
        assert_eq!(left, want);
        for m in ["Disc.cue", "Disc (Track 1).bin", "Disc (Track 2).bin"] {
            assert!(w.path(&format!("psx/{set}/{m}")).exists(), "{m}");
        }
        assert_eq!(served(&w), Ok((2, 3 + 3 + 3 + 3)));
        assert_eq!(file_in(&mut w, &[&set], "nes"), filed(&[&set]));
        assert_eq!(agrees(&w).len(), 2);
        assert!(w.path(&format!("nes/{set}/Disc.cue")).exists());
    }

    /// ADR-048 A28 point 3: a disc that came in before its whole set stays beside it, and is filed
    /// under the set's system like any entry, before the set is, after it and in one call with it.
    /// Only an entry of exactly the same members, in any order, refuses it.
    #[test]
    fn a_disc_beside_its_whole_set_can_be_given_the_sets_system() {
        let (one, two) = (crate::testsupport::chd(b"1"), crate::testsupport::chd(b"2"));
        type Files<'a> = &'a [(&'a str, &'a [u8])];
        let chd: [Files; 2] = [
            &[("1.chd", &one)],
            &[("Set.m3u", b"m"), ("1.chd", &one), ("2.chd", &two)],
        ];
        let cue: [Files; 2] = [
            &[("1.cue", b"cue 1"), ("1.bin", b"one")],
            &[
                ("Set.m3u", b"m"),
                ("1.cue", b"cue 1"),
                ("1.bin", b"one"),
                ("2.cue", b"cue 2"),
                ("2.bin", b"two"),
            ],
        ];
        for [disc, whole] in [chd, cue] {
            for order in ["disc", "set", "both"] {
                let mut w = World::new();
                let primary = disc.len() - 1;
                let disc_1 = w.stage.entry(primary, disc);
                let disc_1 = ok(&w.run(&[disc_1]).unwrap()).remove(0);
                let set = w.stage.entry(primary + 1, whole);
                let set = ok(&w.run(&[set]).unwrap()).remove(0);
                let calls = match order {
                    "disc" => vec![vec![&disc_1], vec![&set]],
                    "set" => vec![vec![&set], vec![&disc_1]],
                    _ => vec![vec![&disc_1, &set]],
                };
                for ids in calls {
                    assert_eq!(file_in(&mut w, &ids, "psx"), filed(&ids), "{order}");
                }
                assert_eq!(agrees(&w).len(), 2);

                // An entry of the same members under the target system, listed in another order.
                let mut twin = w.reread().get(&disc_1).unwrap().clone();
                twin.id = id(9);
                twin.system = "nes".into();
                twin.members.reverse();
                let title = twin.title.clone();
                let planted = Change {
                    added: vec![twin],
                    ..Change::default()
                };
                let written = w.collection.write(planted, &mut w.store);
                assert_eq!(written, IndexWrite::Written);
                let done = file_in(&mut w, &[&disc_1], "nes").unwrap();
                assert_eq!(done.kept, [kept(&disc_1, duplicate(&id(9), &title))]);
                assert_eq!(system_of(&w, &disc_1), "psx");
            }
        }
    }

    /// RUY-1899 (A18 points 6 and 7): a disc known as `""` (the unsigned track of a cue set here)
    /// is the twin of the same disc signed: its import as an xiso is `duplicate`, filed nowhere;
    /// SetSystem then files the `""` set under `xbox`, no duplicate of itself.
    #[test]
    fn a_known_empty_twin_refuses_the_signed_import_and_its_fix_still_files_it() {
        let mut w = World::with_systems(image_systems());
        let disc = ruya_systems::fixture::xiso(&["default.xbe"]);
        let set = w.stage.entry(
            1,
            &[
                ("Halo.cue", b"cue"),
                ("Halo (Track 1).bin", b"audio"),
                ("Halo (Track 2).bin", &disc),
            ],
        );
        let set = ok(&w.run(&[set]).unwrap()).remove(0);
        assert_eq!(system_of(&w, &set), "");
        let signed = w.stage.entry(0, &[("Halo.iso", &disc)]);
        let moved = w.run(&[signed]).unwrap();
        assert_eq!(problems(&moved), ["duplicate"]);
        assert_eq!(file_in(&mut w, &[&set], "xbox"), filed(&[&set]));
        assert_eq!(system_of(&w, &set), "xbox");
        assert!(w.path(&format!("xbox/{set}/Halo (Track 2).bin")).exists());
    }

    /// RUY-1796: the art of the filed entries goes (it showed another game), that of the others
    /// stays.
    #[test]
    fn a_filed_entry_loses_its_art() {
        let (mut w, set, one) = planted();
        with_art(&w, &[&set, &one]);
        assert_eq!(file_in(&mut w, &[&set, &one], "nes"), filed(&[&set]));
        assert_eq!(art_of(&w, &set), "");
        assert_eq!(art_of(&w, &one), "t1");
    }

    /// A36 point 5: a filed entry has no match but its own title and region, and the call wakes
    /// the identification of its system once and the cover fetch once, for the filed entries alone;
    /// that work identifies it by the new system's table and fetches its cover there.
    #[test]
    fn a_filed_entry_is_identified_and_gets_its_art_in_the_new_system() {
        let mut t = Ident::new();
        let (ids, mut source) = t.one_known_nes_entry();
        let other = t.w.stage.entry(0, &[("b.nes", b"nes b")]);
        let other = t.import(&[other]).remove(0);
        t.run(&source, vec![Work::Systems(vec!["nes".to_owned()])]);
        assert!(t.entry(&ids[0]).identified());
        t.take_work();
        let asked = [ids[0].clone(), id(99), other.clone()];
        let done = set_system(
            &t.shared,
            &t.w.art,
            &mut t.w.fs,
            &Drives::new(),
            &mut t.w.store,
            &asked,
            "psx",
        );
        let filed = vec![ids[0].clone(), other];
        assert_eq!(done.unwrap().filed, filed);
        let e = t.entry(&ids[0]);
        assert_eq!(
            (e.match_id(), e.title.as_str(), e.region.as_deref()),
            ("", "A (USA)", Some("USA"))
        );
        let work = t.take_work();
        assert_eq!(
            work,
            [Work::Systems(vec!["psx".to_owned()]), Work::Art(filed)]
        );
        source.dats.insert(
            "psx".to_owned(),
            encode(&[row(b"nes a", "A Disc (Japan)", "Japan")]),
        );
        source.covers.insert("A Disc (Japan)".to_owned(), webp(1));
        t.no_behind(&ids);
        source.calls.lock().unwrap().clear();
        t.run(&source, work);
        assert_eq!(source.calls(), ["dat psx", "art psx A Disc (Japan)"]);
        assert_eq!(t.entry(&ids[0]).title, "A Disc (Japan)");
        assert_ne!(art_of(&t.w, &ids[0]), "");
    }

    /// The real folders: a flush of a folder that is not there is no error, and a move makes the
    /// system's folder.
    #[test]
    fn the_collection_folder_flushes_what_is_there() {
        let (w, set, _) = planted();
        let mut fs = CollectionDir::open(w.coll.path()).unwrap();
        fs.move_set("needs-system", "psx", &set).unwrap();
        fs.flush_moves(&["needs-system", "psx", "saturn"].into())
            .unwrap();
        assert!(w.path(&format!("psx/{set}/Disc.cue")).exists());
        assert!(!w.path("saturn").exists());
    }
}
