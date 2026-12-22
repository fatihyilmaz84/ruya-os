//! The ROM Manager's changes of the collection (ADR-048 A12, A12.2; RUY-1399): `Delete` (the
//! shell's, after the player confirmed) and `FixMatch` (an admin's, the door's or the shell's).
//! Neither is a second writer: each takes the changes' lock (`Shared::try_job`, so a Delete or a
//! FixMatch during an import answers `busy` and never waits), plans in `pending.json` what it will
//! touch (`pending::Plan`), and writes the index through `Shared::write`, the one writer. The start-up
//! sweep (`pending::sweep`) finishes or takes back a change a crash cut short.
//!
//! **Delete**, per call: the plan names every set to delete (`<system>/<id>`), then the index stops
//! naming them (one write), then each set folder is removed with every member, never through a
//! link (`ruya_fs::Dir::remove`). A crash before the index write leaves every entry whole (the
//! sweep keeps a set the index names); after it, the sweep removes every folder the index no
//! longer names, a half-removed one included. An fd an app holds stays valid: a file goes with its
//! last fd. A folder that cannot be removed now is left to the next start (the plan kept).
//!
//! **FixMatch**: exactly one of `title` (white space trimmed, then display text of at most
//! `MAX_TITLE` bytes), `system` (a system of systems.toml, never one that has an entry of exactly
//! the same members, `twins::same_entry`; the entry's match is dropped, `Entry::filed`) or
//! `match` (a row's sha1 in the entry's system's identification table, `ident::Tables`, else
//! `not-found`; `Entry::matched`: the row's title, unless the title is the player's, and region).
//! A title becomes the player's (`Entry::titled`), which a later match keeps. A title or a match is
//! one index write. A system moves the set's folder whole: the plan names
//! the move (`from` and `dir`), the folder is renamed (`CollectionFs::move_set`), then the index is
//! written; a rename or an index write that fails is taken back at once, and a crash at any step
//! is put right by the sweep, which renames the folder to where the index says.
//!
//! **Box art** (RUY-1796, `art.rs`): Delete removes the art of the entries it removed, after their
//! folders; a FixMatch of `match` or `system` that changed the entry removes its art (it showed
//! another game), a `title` fix keeps it. A removal that fails is logged and leaves the art: the
//! start's sweep removes the art of an entry the index no longer names. After that removal the fix
//! wakes the cover fetch of its entry (RUY-1797, `covers.rs`: the new row's art, once the entry is
//! identified); a fetch that was running for the old match stores nothing (its precondition).

use std::collections::HashSet;

use crate::art::ArtStore;
use crate::collection::{IndexWrite, Shared};
use crate::fsio::{CollectionFs, StateStore, PENDING_FILE};
use crate::ident::Tables;
use crate::index::{Change, MAX_PAGE, MAX_TITLE};
use crate::layout;
use crate::pending::{moved_already, PendingSet, Plan};
use crate::status::Status;
use crate::twins;
use ruya_systems::display_text;

/// FixMatch's fix: exactly one of its three keys, each checked for its form ([`Fix::new`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Fix {
    /// An identification database entry's id (a Candidates `match`).
    Match(String),
    /// A system id; that it is in systems.toml is checked against the collection's systems.
    System(String),
    /// The new display title, trimmed.
    Title(String),
}

impl Fix {
    /// The fix of one key and its text: `InvalidArgument` for another key, a title that is empty
    /// once trimmed, longer than `MAX_TITLE` bytes or not plain text, a system outside the system-id
    /// grammar, a match that is empty, longer than `ruya_ids::MAX_ROM_MATCH` bytes or not plain
    /// text.
    pub fn new(key: &str, value: &str) -> Result<Fix, Status> {
        let fix = match key {
            "title" => {
                let title = value.trim();
                display_text(title, MAX_TITLE).then(|| Fix::Title(title.to_owned()))
            }
            "system" => ruya_ids::valid_system_id(value).then(|| Fix::System(value.to_owned())),
            "match" => {
                display_text(value, ruya_ids::MAX_ROM_MATCH).then(|| Fix::Match(value.to_owned()))
            }
            _ => None,
        };
        fix.ok_or(Status::InvalidArgument)
    }
}

/// Delete the entries `ids` (module docs): the ids removed, each once, in the order asked; an id
/// no entry has is left out. `InvalidArgument` for no id, more than `MAX_PAGE` or one that is not
/// an entry id; `Busy` while another change runs; `Failed` when the index could not be read, the
/// plan or the index could not be written (logged; nothing removed, or the next start finishes).
/// The removed entries' art goes last (module docs).
pub fn delete<C: CollectionFs>(
    shared: &Shared,
    fs: &mut C,
    store: &mut dyn StateStore,
    art: &ArtStore,
    ids: &[String],
) -> Result<Vec<String>, Status> {
    if ids.is_empty() || ids.len() > MAX_PAGE || !ids.iter().all(|id| ruya_ids::valid_entry_id(id))
    {
        return Err(Status::InvalidArgument);
    }
    let _job = shared.try_job()?;
    let plan = Plan::read(&*store, "Delete")?;
    let sets: Vec<PendingSet> = {
        let c = shared.read()?;
        let index = c.index()?;
        let mut seen = HashSet::new();
        ids.iter()
            .filter(|id| seen.insert(id.as_str()))
            .filter_map(|id| index.get(id))
            .map(|e| PendingSet {
                dir: layout::folder_of(&e.system).to_owned(),
                id: e.id.clone(),
                from: None,
            })
            .collect()
    };
    if sets.is_empty() {
        return Ok(Vec::new());
    }
    plan.write(store, &sets).map_err(|e| {
        eprintln!("ruya-gamedata: Delete: {PENDING_FILE} not written, nothing removed: {e}");
        Status::Failed
    })?;
    let removed: Vec<String> = sets.iter().map(|s| s.id.clone()).collect();
    let change = Change {
        removed: removed.clone(),
        ..Change::default()
    };
    match shared.write(change, store) {
        IndexWrite::Written => {}
        IndexWrite::NotWritten(why) => {
            eprintln!("ruya-gamedata: Delete: {why}; nothing removed");
            plan.end(store);
            return Err(Status::Failed);
        }
        IndexWrite::Unknown(why) => {
            // index.json may no longer name them: the plan stays, the next start removes what it
            // does not name and keeps the rest.
            eprintln!("ruya-gamedata: Delete: {why}; the sets are left to the next start");
            return Err(Status::Failed);
        }
    }
    let mut left = false;
    for s in &sets {
        if let Err(e) = fs.remove_set(&s.dir, &s.id) {
            // No entry names it any more; the plan keeps it for the next start's sweep.
            eprintln!(
                "ruya-gamedata: Delete: {}/{} not removed now: {e}",
                s.dir, s.id
            );
            left = true;
        }
    }
    if !left {
        plan.end(store);
    }
    if art.remove(&removed).is_err() {
        eprintln!("ruya-gamedata: Delete: some art is left to the next start's sweep");
    }
    Ok(removed)
}

/// Correct the entry `id` with `fix` (module docs): `Ok(true)` when its record changed, `Ok(false)`
/// when the fix changes nothing (nothing written). `InvalidArgument` for an id that is not an
/// entry id, a system not in systems.toml or one that would make a duplicate; `NotFound` when no
/// entry has the id, and for a match that is no row of the entry's system's table (none kept, or
/// an entry that needs a system: `ident::Tables`); `Busy` while another
/// change runs; `Failed` when the index could not be read, or the plan, the move or the index
/// could not be written (logged; taken back, or put right by the next start). A `match` or a
/// `system` that changed the entry removes its art (module docs).
pub fn fix_match<C: CollectionFs>(
    shared: &Shared,
    tables: &Tables,
    art: &ArtStore,
    fs: &mut C,
    store: &mut dyn StateStore,
    id: &str,
    fix: &Fix,
) -> Result<bool, Status> {
    let changed = fix_entry(shared, tables, fs, store, id, fix)?;
    let shows_another_game = matches!(fix, Fix::Match(_) | Fix::System(_));
    if changed && shows_another_game {
        if art.remove(&[id.to_owned()]).is_err() {
            eprintln!("ruya-gamedata: FixMatch {id}: its old art is not removed");
        }
        // Only now, after the removal: a cover fetched for the new match before it would be
        // removed with the old one (`covers.rs`).
        shared.wake_art(vec![id.to_owned()]);
    }
    Ok(changed)
}

/// [`fix_match`] but the art.
fn fix_entry<C: CollectionFs>(
    shared: &Shared,
    tables: &Tables,
    fs: &mut C,
    store: &mut dyn StateStore,
    id: &str,
    fix: &Fix,
) -> Result<bool, Status> {
    if !ruya_ids::valid_entry_id(id) {
        return Err(Status::InvalidArgument);
    }
    let _job = shared.try_job()?;
    // A match's row is in the entry's system's table, read before the read lock (no I/O under it;
    // the changes' lock keeps the entry as it is meanwhile).
    let table = match fix {
        Fix::Match(_) => {
            let system = {
                let c = shared.read()?;
                let index = c.index()?;
                index.get(id).ok_or(Status::NotFound)?.system.clone()
            };
            tables.get(&system)
        }
        Fix::Title(_) | Fix::System(_) => None,
    };
    let (old_system, fixed) = {
        let c = shared.read()?;
        let index = c.index()?;
        let systems = c.systems_file();
        let entry = index.get(id).ok_or(Status::NotFound)?;
        let fixed = match fix {
            Fix::Match(m) => {
                let row = table
                    .as_deref()
                    .and_then(|t| t.get(m))
                    .ok_or(Status::NotFound)?;
                entry.matched(row, systems)
            }
            Fix::Title(title) => entry.titled(title, systems),
            Fix::System(system) => {
                if !systems.contains(system) {
                    return Err(Status::InvalidArgument);
                }
                if *system == entry.system {
                    return Ok(false);
                }
                if twins::same_entry(index, system, &entry.members) {
                    return Err(Status::InvalidArgument);
                }
                entry.filed(system, systems)
            }
        }
        .map_err(|why| {
            // The fix's form, the system and the row were checked: a broken invariant.
            eprintln!("ruya-gamedata: FixMatch {id}: {why}");
            Status::Failed
        })?;
        if fixed == *entry {
            return Ok(false);
        }
        (entry.system.clone(), fixed)
    };
    let from = layout::folder_of(&old_system).to_owned();
    let to = layout::folder_of(&fixed.system).to_owned();
    let change = Change {
        replaced: vec![fixed],
        ..Change::default()
    };
    if from == to {
        return match shared.write(change, store) {
            IndexWrite::Written => Ok(true),
            IndexWrite::NotWritten(why) | IndexWrite::Unknown(why) => {
                eprintln!("ruya-gamedata: FixMatch {id}: {why}");
                Err(Status::Failed)
            }
        };
    }
    let plan = Plan::read(&*store, "FixMatch")?;
    let set = PendingSet {
        dir: to.clone(),
        id: id.to_owned(),
        from: Some(from.clone()),
    };
    plan.write(store, std::slice::from_ref(&set)).map_err(|e| {
        eprintln!("ruya-gamedata: FixMatch {id}: {PENDING_FILE} not written, nothing moved: {e}");
        Status::Failed
    })?;
    if let Err(e) = fs.move_set(&from, &to, id) {
        eprintln!("ruya-gamedata: FixMatch {id}: {from}/{id} not moved to {to}: {e}");
        take_back(fs, store, &plan, &set);
        return Err(Status::Failed);
    }
    match shared.write(change, store) {
        IndexWrite::Written => {
            plan.end(store);
            Ok(true)
        }
        IndexWrite::NotWritten(why) => {
            eprintln!("ruya-gamedata: FixMatch {id}: {why}; the move is taken back");
            take_back(fs, store, &plan, &set);
            Err(Status::Failed)
        }
        IndexWrite::Unknown(why) => {
            // index.json may name either system: the plan stays, the next start puts the folder
            // where the index says.
            eprintln!("ruya-gamedata: FixMatch {id}: {why}; the move is left to the next start");
            Err(Status::Failed)
        }
    }
}

/// A move the index does not name is taken back (the folder renamed to `from` again, nothing
/// there is no error); the plan ends when it is, and is left to the next start's sweep otherwise.
fn take_back<C: CollectionFs>(
    fs: &mut C,
    store: &mut dyn StateStore,
    plan: &Plan,
    set: &PendingSet,
) {
    let from = set.from.as_deref().unwrap_or(&set.dir);
    match moved_already(fs.move_set(&set.dir, from, &set.id)) {
        Ok(()) => plan.end(store),
        Err(e) => eprintln!(
            "ruya-gamedata: FixMatch {}: not moved back to {from}, left to the next start: {e}",
            set.id
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::index::Filter;
    use crate::testsupport::{ok, World};
    use std::panic::{catch_unwind, AssertUnwindSafe};

    /// A world with a needs-system cue set of three members (`.cue` names no system in the tests'
    /// systems) and a single nes file; their ids.
    fn planted() -> (World, String, String) {
        let mut w = World::new();
        let set = w.stage.entry(
            1,
            &[
                ("Disc.cue", b"cue"),
                ("Disc (Track 1).bin", b"one"),
                ("Disc (Track 2).bin", b"two"),
            ],
        );
        let one = w.stage.entry(0, &[("Game.nes", b"rom")]);
        let ids = ok(&w.run(&[set, one]).unwrap());
        (w, ids[0].clone(), ids[1].clone())
    }

    fn delete_in(w: &mut World, ids: &[String]) -> Result<Vec<String>, Status> {
        delete(&w.collection, &mut w.fs, &mut w.store, &w.art, ids)
    }

    fn fix_in(w: &mut World, id: &str, key: &str, value: &str) -> Result<bool, Status> {
        let fix = Fix::new(key, value)?;
        let tables = Tables::in_state(w.state.path());
        fix_match(
            &w.collection,
            &tables,
            &w.art,
            &mut w.fs,
            &mut w.store,
            id,
            &fix,
        )
    }

    fn crashed(f: impl FnOnce()) {
        assert!(
            catch_unwind(AssertUnwindSafe(f)).is_err(),
            "the step did not die"
        );
    }

    /// The members of every entry of the index are in its folder and nothing else is below the
    /// collection (no hidden folder, no folder the index does not name); the plan is empty. The
    /// entries the index has, as (id, system).
    fn agrees(w: &World) -> Vec<(String, String)> {
        let index = w.reread();
        let mut want: Vec<String> = Vec::new();
        for e in index.all() {
            let dir = layout::folder_of(&e.system);
            want.push(dir.to_owned());
            want.push(format!("{dir}/{}", e.id));
            for m in &e.members {
                want.push(format!("{dir}/{}/{}", e.id, m.name));
            }
        }
        let mut tree: Vec<String> = w.tree();
        // An empty system folder may stay (a folder of no entry, never a set).
        tree.retain(|p| p.contains('/') || want.contains(p));
        want.sort();
        want.dedup();
        tree.sort();
        assert_eq!(tree, want, "the collection is not what the index says");
        assert!(w.pending().is_empty(), "the plan was not ended");
        assert_eq!(
            w.collection.read().unwrap().index().unwrap(),
            &index,
            "memory and file differ"
        );
        index
            .all()
            .iter()
            .map(|e| (e.id.clone(), e.system.clone()))
            .collect()
    }

    fn id(n: u8) -> String {
        crate::index::tests::id(n)
    }

    /// Criterion 1: a Delete of a set removes every member and its folder and the index entry; an
    /// id written twice counts once; an id no entry has is left out of the answer.
    #[test]
    fn a_delete_of_a_set_removes_every_member() {
        let (mut w, set, one) = planted();
        let asked = [set.clone(), id(77), set.clone()];
        assert_eq!(delete_in(&mut w, &asked), Ok(vec![set.clone()]));
        assert_eq!(agrees(&w), [(one.clone(), "nes".to_owned())]);
        assert!(!w.path(&format!("needs-system/{set}")).exists());
        // Nothing an entry has: "ok" and nothing removed.
        assert_eq!(delete_in(&mut w, &[id(78)]), Ok(vec![]));
        assert_eq!(delete_in(&mut w, std::slice::from_ref(&one)), Ok(vec![one]));
        assert!(agrees(&w).is_empty());
    }

    /// Criterion 1: what is not of its form is refused before anything is read or written.
    #[test]
    fn a_delete_not_of_its_form_is_refused() {
        let (mut w, set, one) = planted();
        let too_many: Vec<String> = (0..=MAX_PAGE).map(|_| set.clone()).collect();
        for ids in [
            vec![],
            too_many,
            vec![set.clone(), "../x".into()],
            vec!["AB".repeat(16)],
        ] {
            assert_eq!(delete_in(&mut w, &ids), Err(Status::InvalidArgument));
        }
        assert_eq!(agrees(&w).len(), 2, "nothing was removed");
        let at_cap: Vec<String> = (0..MAX_PAGE).map(|_| set.clone()).collect();
        assert_eq!(delete_in(&mut w, &at_cap), Ok(vec![set]));
        assert_eq!(agrees(&w), [(one, "nes".to_owned())]);
    }

    /// Scope 2: a Delete or a FixMatch while an import job (or another change) holds the
    /// collection answers `busy` at once and changes nothing.
    #[test]
    fn a_change_during_an_import_is_busy() {
        let (mut w, set, one) = planted();
        let job = w.collection.job().unwrap();
        assert_eq!(
            delete(
                &w.collection,
                &mut w.fs,
                &mut w.store,
                &w.art,
                std::slice::from_ref(&set)
            ),
            Err(Status::Busy)
        );
        let fix = Fix::new("title", "New").unwrap();
        assert_eq!(
            fix_match(
                &w.collection,
                &Tables::in_state(w.state.path()),
                &w.art,
                &mut w.fs,
                &mut w.store,
                &one,
                &fix
            ),
            Err(Status::Busy)
        );
        drop(job);
        assert_eq!(agrees(&w).len(), 2);
        assert_eq!(delete_in(&mut w, std::slice::from_ref(&set)), Ok(vec![set]));
    }

    /// Criterion 1 (a test that kills at each step): a Delete cut short anywhere leaves each entry
    /// whole or gone after the next start, never a half entry or a folder no entry names.
    #[test]
    fn a_delete_cut_short_at_any_step_is_whole_after_the_sweep() {
        type Kill = fn(&mut World);
        let steps: [(&str, Kill, bool); 5] = [
            (
                "writing the plan",
                |w| w.store.die_at_next_pending_write(1),
                false,
            ),
            ("writing the index", |w| w.store.index_dies = true, false),
            (
                "removing the first set",
                |w| w.fs.die_at_next_remove(1),
                true,
            ),
            (
                "removing the second set",
                |w| w.fs.die_at_next_remove(2),
                true,
            ),
            (
                "ending the plan",
                |w| w.store.die_at_next_pending_write(2),
                true,
            ),
        ];
        for (step, kill, gone) in steps {
            let (mut w, set, one) = planted();
            kill(&mut w);
            let ids = [set.clone(), one.clone()];
            crashed(|| {
                let _ = delete_in(&mut w, &ids);
            });
            w.restart();
            let left = agrees(&w);
            assert_eq!(left.is_empty(), gone, "{step}: {left:?}");
            if !gone {
                assert_eq!(left.len(), 2, "{step}");
            }
        }
        // A set half removed when the process died: the rest goes at the next start.
        let (mut w, set, one) = planted();
        w.fs.die_at_next_remove(1);
        crashed(|| {
            let _ = delete_in(&mut w, std::slice::from_ref(&set));
        });
        std::fs::remove_file(w.path(&format!("needs-system/{set}/Disc.cue"))).unwrap();
        let swept = w.restart();
        assert_eq!(swept.unlisted, 1);
        assert_eq!(agrees(&w), [(one, "nes".to_owned())]);
    }

    /// A Delete whose index cannot be written removes nothing and ends its plan; one whose folder
    /// cannot be removed answers the ids (no entry names them) and leaves the folder to the next
    /// start.
    #[test]
    fn a_delete_that_cannot_write_removes_nothing() {
        let (mut w, set, _) = planted();
        w.store.index_fails = true;
        assert_eq!(
            delete_in(&mut w, std::slice::from_ref(&set)),
            Err(Status::Failed)
        );
        assert_eq!(agrees(&w).len(), 2);
        w.store.index_fails = false;
        w.fs.cleanup_fails = true;
        assert_eq!(
            delete_in(&mut w, std::slice::from_ref(&set)),
            Ok(vec![set.clone()])
        );
        assert!(w.path(&format!("needs-system/{set}/Disc.cue")).exists());
        assert_eq!(w.pending().len(), 1, "kept for the next start");
        assert_eq!(w.restart().unlisted, 1);
        assert_eq!(agrees(&w).len(), 1);
    }

    /// Plant art for `ids` in the world's art folder (one file each, token "t1") and read it in.
    fn with_art(w: &World, ids: &[&String]) {
        for id in ids {
            crate::art::tests::plant(w.art_dir.path(), &crate::art::tests::art(id, "t1"), 1);
        }
        w.art.load();
    }

    fn art_of(w: &World, id: &str) -> String {
        w.art.tokens().unwrap().of(id).to_owned()
    }

    /// RUY-1796: Delete removes the art of the entries it removed (the files and the token), and
    /// leaves the art of the others.
    #[test]
    fn a_delete_removes_the_art_of_the_entries_removed() {
        let (mut w, set, one) = planted();
        with_art(&w, &[&set, &one]);
        assert_eq!(art_of(&w, &set), "t1");
        assert_eq!(
            delete_in(&mut w, std::slice::from_ref(&set)),
            Ok(vec![set.clone()])
        );
        assert_eq!(art_of(&w, &set), "");
        assert!(!w
            .art_dir
            .path()
            .join(crate::art::tests::art(&set, "t1"))
            .exists());
        assert_eq!(art_of(&w, &one), "t1", "another entry's art stays");
    }

    /// RUY-1796: a FixMatch of `match` or `system` that changes the entry removes its art (it
    /// showed another game); a `title` fix, or a fix that changes nothing, keeps it.
    #[test]
    fn a_match_or_system_fix_drops_the_art_and_a_title_fix_keeps_it() {
        let (mut w, set, one) = planted();
        with_art(&w, &[&set, &one]);
        assert_eq!(fix_in(&mut w, &one, "title", "Renamed"), Ok(true));
        assert_eq!(art_of(&w, &one), "t1", "a title fix keeps the art");
        assert_eq!(fix_in(&mut w, &one, "system", "nes"), Ok(false));
        assert_eq!(
            art_of(&w, &one),
            "t1",
            "a fix that changes nothing keeps it"
        );
        assert_eq!(fix_in(&mut w, &set, "system", "psx"), Ok(true));
        assert_eq!(art_of(&w, &set), "", "a system fix drops it");
        // A match: the nes table's row of another sha1 is the entry's new match.
        let row = ruya_romfetch_wire::table::Row {
            sha1: "e".repeat(40),
            crc32: None,
            title: "Other Game (USA)".to_owned(),
            region: "USA".to_owned(),
            serial: String::new(),
        };
        let mut table = ruya_romfetch_wire::table::Table::new();
        table.insert(row).unwrap();
        Tables::in_state(w.state.path())
            .store("nes", &ruya_romfetch_wire::table::encode(&table))
            .unwrap();
        assert_eq!(fix_in(&mut w, &one, "match", &"e".repeat(40)), Ok(true));
        assert_eq!(art_of(&w, &one), "", "a match fix drops it");
        assert!(std::fs::read_dir(w.art_dir.path())
            .unwrap()
            .next()
            .is_none());
    }

    /// Scope 2: an entry an app holds open can be deleted, and the app's fd stays valid: it reads
    /// the member's bytes after the entry is gone.
    #[test]
    fn a_held_member_stays_readable_after_its_delete() {
        use std::io::Read;
        let (mut w, _, one) = planted();
        let member = w.path(&format!("nes/{one}/Game.nes"));
        let mut held = std::fs::File::open(&member).unwrap();
        assert_eq!(delete_in(&mut w, std::slice::from_ref(&one)), Ok(vec![one]));
        assert!(!member.exists());
        let mut bytes = Vec::new();
        held.read_to_end(&mut bytes).unwrap();
        assert_eq!(bytes, b"rom");
        assert_eq!(agrees(&w).len(), 1);
    }

    /// Criterion 1: a title is trimmed and must be display text; the record changes, nothing moves.
    #[test]
    fn a_title_fix_is_cleaned_and_written() {
        let (mut w, set, _) = planted();
        assert_eq!(fix_in(&mut w, &set, "title", "  Zelda \t"), Ok(true));
        let index = w.reread();
        assert_eq!(index.get(&set).unwrap().title, "Zelda");
        assert_eq!(index.get(&set).unwrap().members.len(), 3);
        agrees(&w);
        // The same title again changes nothing.
        assert_eq!(fix_in(&mut w, &set, "title", "Zelda"), Ok(false));
        let long = "t".repeat(MAX_TITLE + 1);
        for bad in ["", "   ", "a\u{7}b", "a\u{202e}b", long.as_str()] {
            assert_eq!(
                fix_in(&mut w, &set, "title", bad),
                Err(Status::InvalidArgument),
                "{bad:?}"
            );
        }
        assert_eq!(
            fix_in(&mut w, &set, "title", &"t".repeat(MAX_TITLE)),
            Ok(true)
        );
    }

    /// Criterion 1: a system fix files a set that needs one under that system: its folder moves
    /// whole, and the entry is served from then on.
    #[test]
    fn a_system_fix_moves_the_whole_set() {
        let (mut w, set, one) = planted();
        let served = |w: &World| w.collection.read().unwrap().count(&Filter::default());
        assert_eq!(served(&w), Ok((1, 3)));
        assert_eq!(fix_in(&mut w, &set, "system", "psx"), Ok(true));
        let mut left = agrees(&w);
        left.sort();
        let mut want = vec![(set.clone(), "psx".to_owned()), (one, "nes".to_owned())];
        want.sort();
        assert_eq!(left, want);
        for m in ["Disc.cue", "Disc (Track 1).bin", "Disc (Track 2).bin"] {
            assert!(w.path(&format!("psx/{set}/{m}")).exists(), "{m}");
        }
        assert_eq!(served(&w), Ok((2, 3 + 3 + 3 + 3)));
        // On to another system, and the same system again (nothing to do).
        assert_eq!(fix_in(&mut w, &set, "system", "nes"), Ok(true));
        assert_eq!(fix_in(&mut w, &set, "system", "nes"), Ok(false));
        assert_eq!(agrees(&w).len(), 2);
        assert!(w.path(&format!("nes/{set}/Disc.cue")).exists());
    }

    /// Criterion 1: a bad id, an id no entry has, a system not in systems.toml, a match of no
    /// table, a duplicate set: each refused with nothing changed.
    #[test]
    fn a_fix_is_refused_for_a_bad_id_a_system_not_listed_or_a_duplicate() {
        let mut w = World::new();
        let nes = w.stage.entry(0, &[("Game.nes", b"rom")]);
        let nes = ok(&w.run(&[nes]).unwrap()).remove(0);
        // The same bytes again, needing a system: an import cannot make this pair any more (A18
        // point 7), so the index gets it as an older one could have had it.
        let loose = {
            let c = w.collection.read().unwrap();
            let mut twin = c.index().unwrap().get(&nes).unwrap().clone();
            twin.id = id(9);
            twin.system = String::new();
            twin
        };
        let loose_id = loose.id.clone();
        let planted = Change {
            added: vec![loose],
            ..Change::default()
        };
        assert_eq!(
            w.collection.write(planted, &mut w.store),
            IndexWrite::Written
        );
        let loose = loose_id;
        // Its folder too, as an older import would have left it.
        let dir = w.path(&format!("needs-system/{loose}"));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("Game.nes"), b"rom").unwrap();
        assert_eq!(
            fix_in(&mut w, &loose, "system", "nes"),
            Err(Status::InvalidArgument),
            "a duplicate of the nes entry"
        );
        assert_eq!(
            fix_in(&mut w, "../x", "title", "A"),
            Err(Status::InvalidArgument)
        );
        assert_eq!(
            fix_in(&mut w, &"AB".repeat(16), "title", "A"),
            Err(Status::InvalidArgument)
        );
        assert_eq!(fix_in(&mut w, &id(99), "title", "A"), Err(Status::NotFound));
        assert_eq!(
            fix_in(&mut w, &nes, "system", "snes"),
            Err(Status::InvalidArgument),
            "not in systems.toml"
        );
        assert_eq!(fix_in(&mut w, &nes, "match", "m-1"), Err(Status::NotFound));
        let long = "m".repeat(ruya_ids::MAX_ROM_MATCH + 1);
        for (key, value) in [
            ("system", "NES"),
            ("system", ""),
            ("match", ""),
            ("match", long.as_str()),
            ("match", "a\u{7}"),
            ("region", "Europe"),
        ] {
            assert_eq!(Fix::new(key, value), Err(Status::InvalidArgument), "{key}");
        }
        assert_eq!(agrees(&w).len(), 2);
        assert_eq!(w.reread().get(&loose).unwrap().system, "");
        // Another system is no duplicate: the twin of the nes entry is filed there.
        assert_eq!(fix_in(&mut w, &loose, "system", "psx"), Ok(true));
        assert_eq!(w.reread().get(&loose).unwrap().system, "psx");
        assert_eq!(agrees(&w).len(), 2);
    }

    /// RUY-1911 (A18 point 7): a fix of an entry that needs a system to its system returns ok:
    /// the entry is no duplicate of itself; a different disc of the system and the other's own fix are unaffected.
    #[test]
    fn a_system_fix_of_a_needs_system_entry_is_no_duplicate_of_itself() {
        let (mut w, set, one) = planted();
        assert_eq!(w.reread().get(&set).unwrap().system, "");
        assert_eq!(fix_in(&mut w, &set, "system", "psx"), Ok(true));
        assert_eq!(w.reread().get(&set).unwrap().system, "psx");
        // A single needing-a-system file, with another disc already under nes.
        let other = w
            .stage
            .entry(0, &[("Other.chd", &crate::testsupport::chd(b"other"))]);
        let other = ok(&w.run(&[other]).unwrap()).remove(0);
        assert_eq!(w.reread().get(&other).unwrap().system, "");
        assert_eq!(fix_in(&mut w, &other, "system", "nes"), Ok(true));
        let left = agrees(&w);
        assert!(left.contains(&(other, "nes".to_owned())));
        assert!(left.contains(&(one, "nes".to_owned())));
    }

    /// ADR-048 A28 point 3: a disc that came in before its whole set stays beside it, and is filed
    /// under the set's system like any entry, before the set is and after it; so is the set. Only
    /// an entry of exactly the same members refuses the fix.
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
            for set_first in [false, true] {
                let mut w = World::new();
                let primary = disc.len() - 1;
                let disc_1 = w.stage.entry(primary, disc);
                let disc_1 = ok(&w.run(&[disc_1]).unwrap()).remove(0);
                let set = w.stage.entry(primary + 1, whole);
                let set = ok(&w.run(&[set]).unwrap()).remove(0);
                let mut fixes = [&disc_1, &set];
                if set_first {
                    fixes.reverse();
                }
                for id in fixes {
                    assert_eq!(w.reread().get(id).unwrap().system, "");
                    let what = format!("{} set_first: {set_first}", disc[0].0);
                    assert_eq!(fix_in(&mut w, id, "system", "psx"), Ok(true), "{what}");
                    assert_eq!(w.reread().get(id).unwrap().system, "psx");
                }
                assert_eq!(agrees(&w).len(), 2);

                // An entry of the same members under the target system, listed in another order.
                let mut twin = w.reread().get(&disc_1).unwrap().clone();
                twin.id = id(9);
                twin.system = "nes".into();
                twin.members.reverse();
                let planted = Change {
                    added: vec![twin],
                    ..Change::default()
                };
                let written = w.collection.write(planted, &mut w.store);
                assert_eq!(written, IndexWrite::Written);
                assert_eq!(
                    fix_in(&mut w, &disc_1, "system", "nes"),
                    Err(Status::InvalidArgument)
                );
                assert_eq!(w.reread().get(&disc_1).unwrap().system, "psx");
            }
        }
    }

    /// RUY-1899 (A18 points 6 and 7): a disc known as `""` (the unsigned track of a cue set here)
    /// is the twin of the same disc signed: its import as an xiso is `duplicate`, filed nowhere;
    /// FixMatch then files the `""` set under `xbox`, no duplicate of itself.
    #[test]
    fn a_known_empty_twin_refuses_the_signed_import_and_its_fix_still_files_it() {
        let mut w = World::with_systems(crate::testsupport::image_systems());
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
        let system_of = |w: &World, id: &str| {
            let c = w.collection.read().unwrap();
            let index = c.index().unwrap();
            index.get(id).map(|e| e.system.clone())
        };
        assert_eq!(system_of(&w, &set).as_deref(), Some(""));
        let signed = w.stage.entry(0, &[("Halo.iso", &disc)]);
        let moved = w.run(&[signed]).unwrap();
        assert_eq!(crate::testsupport::problems(&moved), ["duplicate"]);
        assert_eq!(fix_in(&mut w, &set, "system", "xbox"), Ok(true));
        assert_eq!(system_of(&w, &set).as_deref(), Some("xbox"));
        assert!(w.path(&format!("xbox/{set}/Halo (Track 2).bin")).exists());
    }

    /// RUY-1418: a match is a row's sha1 of the entry's system's table: FixMatch sets `match`, the
    /// row's title and region; the player's title (an earlier title fix) wins over a later match;
    /// a row of no table, or an entry that needs a system, is `not-found`; filing the entry under
    /// another system drops its match.
    #[test]
    fn a_match_fix_carries_the_row_and_keeps_the_players_title() {
        let (mut w, set, one) = planted();
        let row = |sha1: &str, title: &str| ruya_romfetch_wire::table::Row {
            sha1: sha1.to_owned(),
            crc32: None,
            title: title.to_owned(),
            region: "Japan".to_owned(),
            serial: String::new(),
        };
        let (a, b) = ("a".repeat(40), "b".repeat(40));
        let mut t = ruya_romfetch_wire::table::Table::new();
        t.insert(row(&a, "Game A (Japan)")).unwrap();
        t.insert(row(&b, "Game B (Japan)")).unwrap();
        Tables::in_state(w.state.path())
            .store("nes", &ruya_romfetch_wire::table::encode(&t))
            .unwrap();
        assert_eq!(
            fix_in(&mut w, &one, "match", &"c".repeat(40)),
            Err(Status::NotFound)
        );
        assert_eq!(
            fix_in(&mut w, &set, "match", &a),
            Err(Status::NotFound),
            "needs a system"
        );
        assert_eq!(fix_in(&mut w, &one, "match", &a), Ok(true));
        let e = w.reread().get(&one).unwrap().clone();
        assert_eq!(
            (e.match_id(), e.title.as_str(), e.region.as_deref()),
            (a.as_str(), "Game A (Japan)", Some("Japan"))
        );
        assert_eq!(
            fix_in(&mut w, &one, "match", &a),
            Ok(false),
            "the match it has"
        );
        assert_eq!(fix_in(&mut w, &one, "title", "Mine"), Ok(true));
        assert_eq!(fix_in(&mut w, &one, "match", &b), Ok(true));
        let e = w.reread().get(&one).unwrap().clone();
        assert_eq!(
            (e.match_id(), e.title.as_str()),
            (b.as_str(), "Mine"),
            "the player's title wins over a later match"
        );
        assert_eq!(fix_in(&mut w, &one, "system", "psx"), Ok(true));
        assert!(!w.reread().get(&one).unwrap().identified());
        agrees(&w);
    }

    /// Criterion 1 (a test that kills at each step): a system fix cut short anywhere leaves the
    /// folder where the index says after the next start, whole; the index names one system.
    #[test]
    fn a_system_fix_cut_short_at_any_step_agrees_after_the_sweep() {
        type Kill = fn(&mut World);
        let steps: [(&str, Kill, &str); 5] = [
            (
                "writing the plan",
                |w| w.store.die_at_next_pending_write(1),
                "",
            ),
            ("before the move", |w| w.fs.die_before_move = true, ""),
            ("after the move", |w| w.fs.die_after_move = true, ""),
            ("writing the index", |w| w.store.index_dies = true, ""),
            (
                "ending the plan",
                |w| w.store.die_at_next_pending_write(2),
                "psx",
            ),
        ];
        for (step, kill, system) in steps {
            let (mut w, set, _) = planted();
            kill(&mut w);
            crashed(|| {
                let _ = fix_in(&mut w, &set, "system", "psx");
            });
            let swept = w.restart();
            let left = agrees(&w);
            assert!(
                left.contains(&(set.clone(), system.to_owned())),
                "{step}: {left:?}"
            );
            assert_eq!(left.len(), 2, "{step}");
            // Every step after the plan was written leaves a move for the sweep to settle.
            assert_eq!(
                swept.moved,
                usize::from(step != "writing the plan"),
                "{step}"
            );
        }
    }

    /// Review r1 (blocking): a move the plan kept (its take-back failed) and then a Delete of the
    /// same entry leave no folder after the next start, and the plan is emptied.
    #[test]
    fn a_kept_move_and_a_delete_leave_no_orphan() {
        let (mut w, set, one) = planted();
        w.store.index_fails = true;
        w.fs.fail_next_move(2);
        assert_eq!(fix_in(&mut w, &set, "system", "psx"), Err(Status::Failed));
        assert!(
            w.path(&format!("psx/{set}/Disc.cue")).exists(),
            "moved, not taken back"
        );
        assert_eq!(w.pending().len(), 1, "the move is kept for the next start");
        w.store.index_fails = false;
        assert_eq!(
            delete_in(&mut w, std::slice::from_ref(&set)),
            Ok(vec![set.clone()])
        );
        let swept = w.restart();
        assert_eq!(swept.unlisted, 1, "{swept:?}");
        assert_eq!(agrees(&w), [(one, "nes".to_owned())]);
        assert!(!w.path(&format!("psx/{set}")).exists());
        assert!(!w.path(&format!("needs-system/{set}")).exists());
    }

    /// Review r1: a live FixMatch of an entry whose folder is missing fails and repoints nothing.
    #[test]
    fn a_fix_of_an_entry_whose_folder_is_missing_fails() {
        let (mut w, set, _) = planted();
        std::fs::remove_dir_all(w.path(&format!("needs-system/{set}"))).unwrap();
        assert_eq!(fix_in(&mut w, &set, "system", "psx"), Err(Status::Failed));
        assert_eq!(
            w.reread().get(&set).unwrap().system,
            "",
            "the index is not repointed"
        );
        assert!(w.pending().is_empty(), "nothing moved: the plan is ended");
    }

    /// A move that fails, or an index that cannot be written after the move, is taken back at
    /// once: the folder where it was, the plan ended, `failed`.
    #[test]
    fn a_system_fix_that_cannot_complete_is_taken_back() {
        let (mut w, set, _) = planted();
        w.fs.move_fails = true;
        assert_eq!(fix_in(&mut w, &set, "system", "psx"), Err(Status::Failed));
        assert!(agrees(&w).contains(&(set.clone(), String::new())));
        w.fs.move_fails = false;
        w.store.index_fails = true;
        assert_eq!(fix_in(&mut w, &set, "system", "psx"), Err(Status::Failed));
        assert!(agrees(&w).contains(&(set.clone(), String::new())));
        assert!(w.path(&format!("needs-system/{set}/Disc.cue")).exists());
    }
}
