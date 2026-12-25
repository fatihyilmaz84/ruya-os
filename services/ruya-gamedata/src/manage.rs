//! The ROM Manager's changes of one or more entries (ADR-048 A12, A12.2; RUY-1399): `Delete` (the
//! shell's, after the player confirmed) and `FixMatch` (an admin's, the door's or the shell's);
//! the system of an entry is `SetSystem`'s (`set_system.rs`). Neither is a second writer: each takes
//! the changes' lock (`Shared::try_job`, so a Delete or a FixMatch during an import answers `busy`
//! and never waits) and writes the index through `Shared::write`, the one writer.
//!
//! **Delete**, per call: the plan in `pending.json` (`pending::Plan`) names every set to delete
//! (`<system>/<id>`), then the index stops naming them (one write), then each set folder is removed
//! with every member, never through a link (`ruya_fs::Dir::remove`). A crash before the index write
//! leaves every entry whole (the start-up sweep, `pending::sweep`, keeps a set the index names);
//! after it, the sweep removes every folder the index no longer names, a half-removed one included.
//! An fd an app holds stays valid: a file goes with its last fd. A folder that cannot be removed now
//! is left to a later look, or the next start (the plan kept, `Shared::settle_inside_soon`).
//!
//! **Delete of a set on a drive** (ADR-048 A42, `drive_sets.rs`): the plan names it with its location;
//! its folder is put aside under its hidden name (`<system>/.<id>`, one rename) and the drive flushed;
//! the index stops naming it; the folder is removed, the drive flushed, and the plan drops it. So the
//! index names a whole set or nothing at every step. When the process dies, or the drive is pulled:
//!
//! | After | On the drive | The index | At the next attach (`drive_sets::settle`) |
//! |---|---|---|---|
//! | the plan | whole, in its place | names it | nothing to do: the entry stays |
//! | putting it aside | whole, hidden | names it | renamed back: the entry stays |
//! | the index | whole or in part, hidden | does not | removed: the entry is gone |
//! | the plan dropped it | gone | does not | nothing is planned |
//!
//! The start's sweep mends none of it, as no drive is there yet; it keeps the plan. The changes' lock
//! is let go while the drive is worked on, and taken again for the index write, which is under it with
//! the internal sets of the call. A call is all or nothing: when a set on one drive cannot be put
//! aside, its drive left before the index write, or an import or another change has the lock then
//! (`busy`: it is not waited for), every set goes back and nothing is deleted. An
//! entry whose drive is there and whose set folder is not has nothing to put aside and is removed.
//!
//! **FixMatch**: exactly one of `title` (white space trimmed, then display text of at most
//! `MAX_TITLE` bytes) or `match` (a row's sha1 in the entry's system's identification table,
//! `ident::Tables`, else `not-found`; `Entry::matched`: the row's title, unless the title is the
//! player's, and region). A title becomes the player's (`Entry::titled`), which a later match keeps.
//! Either is one index write; no folder moves.
//!
//! **Box art** (RUY-1796, `art.rs`): Delete removes the art of the entries it removed, after their
//! folders; a FixMatch of `match` that changes the entry removes its art (it showed another game)
//! before the index write (ADR-048 A36 point 10, `ArtStore::write_index_without`), a `title` fix keeps
//! it. A removal that fails is logged and leaves the art: the start's sweep removes the art of an
//! entry the index no longer names. After the write the fix wakes the cover fetch of its entry
//! (RUY-1797, `covers.rs`: the new row's art, or the old one's again when the index was not
//! written); a fetch that was running for the old match stores nothing (its precondition).

use std::collections::HashSet;

use crate::art::ArtStore;
use crate::collection::{IndexWrite, Shared, Turn};
use crate::drive_sets::{self, DriveSets};
use crate::fsio::{SetFolders, StateStore};
use crate::ident::Tables;
use crate::index::{Change, Entry, MAX_PAGE, MAX_TITLE};
use crate::layout;
use crate::locations::{DriveSource, Reach};
use crate::pending::{dirs_of, PendingSet, Plan};
use crate::status::Status;
use ruya_systems::display_text;

/// FixMatch's fix: exactly one of its two keys, each checked for its form ([`Fix::new`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Fix {
    /// An identification database entry's id (a Candidates `match`).
    Match(String),
    /// The new display title, trimmed.
    Title(String),
}

impl Fix {
    /// The fix of one key and its text: `InvalidArgument` for another key, a title that is empty
    /// once trimmed, longer than `MAX_TITLE` bytes or not plain text, a match that is empty, longer
    /// than `ruya_ids::MAX_ROM_MATCH` bytes or not plain text.
    pub fn new(key: &str, value: &str) -> Result<Fix, Status> {
        let fix = match key {
            "title" => {
                let title = value.trim();
                display_text(title, MAX_TITLE).then(|| Fix::Title(title.to_owned()))
            }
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
/// an entry id; `Busy` while another change runs, or came while a drive was worked on (nothing removed);
/// `Unavailable` when the drive of one of the entries is
/// not there, or left meanwhile (nothing removed, ADR-048 A42 point 7); `Failed` when the index could
/// not be read, the plan or the index could not be written or a set on a drive not put aside (logged;
/// nothing removed, or a later look or the next start finishes). The removed entries' art goes last (module
/// docs), before the folders on drives, which can take long.
pub fn delete<C: SetFolders, S: DriveSource>(
    shared: &Shared,
    fs: &mut C,
    drives: &S,
    store: &mut dyn StateStore,
    art: &ArtStore,
    ids: &[String],
) -> Result<Vec<String>, Status> {
    if ids.is_empty() || ids.len() > MAX_PAGE || !ids.iter().all(|id| ruya_ids::valid_entry_id(id))
    {
        return Err(Status::InvalidArgument);
    }
    let placing = shared.try_placing_for(ids)?;
    let job = shared.try_job()?;
    let plan = Plan::read(&*store, "Delete")?;
    let sets = sets_of(shared, ids)?;
    let on_drives: Vec<PendingSet> = on_drives(&sets).cloned().collect();
    if on_drives.is_empty() {
        return remove_sets(shared, fs, store, art, &plan, &sets, job);
    }
    if placing.is_none() {
        // An entry came to a drive since it was asked: another change ran.
        return Err(Status::Busy);
    }
    plan.write_for(shared, store, &on_drives, "Delete")?;
    drop(job);

    let mut work = drive_sets::work(shared, drives, &on_drives, DriveSets::put_aside);
    let removed = shared.try_job().and_then(|job| {
        work.check_attached(shared)?;
        if let Some(status) = work.worst() {
            return Err(status);
        }
        let plan = Plan::read(&*store, "Delete")?;
        // The internal ones again: they could change meanwhile.
        let sets = sets_of(shared, ids)?;
        remove_sets(shared, fs, store, art, &plan, &sets, job)
    });
    work.end(shared, store, placing);
    removed
}

/// The sets of the entries `ids`, each once, in the order asked. `Unavailable` when the drive of one is
/// not there.
fn sets_of(shared: &Shared, ids: &[String]) -> Result<Vec<PendingSet>, Status> {
    let c = shared.read()?;
    let index = c.index()?;
    let mut seen = HashSet::new();
    let entries: Vec<&Entry> = ids
        .iter()
        .filter(|id| seen.insert(id.as_str()))
        .filter_map(|id| index.get(id))
        .collect();
    if entries.iter().any(|e| c.reach(e) == Reach::Away) {
        return Err(Status::Unavailable);
    }
    let set = |e: &Entry| PendingSet {
        dir: layout::folder_of(&e.system).to_owned(),
        id: e.id.clone(),
        from: None,
        location: e.place().map(str::to_owned),
    };
    Ok(entries.into_iter().map(set).collect())
}

fn on_drives(sets: &[PendingSet]) -> impl Iterator<Item = &PendingSet> {
    sets.iter().filter(|s| s.location.is_some())
}

/// The index stops naming `sets`, then the folders of the internal ones go; those on drives, which
/// `plan` names already, are the caller's. Under the changes' lock `job`.
fn remove_sets<C: SetFolders>(
    shared: &Shared,
    fs: &mut C,
    store: &mut dyn StateStore,
    art: &ArtStore,
    plan: &Plan,
    sets: &[PendingSet],
    job: Turn<'_>,
) -> Result<Vec<String>, Status> {
    if sets.is_empty() {
        return Ok(Vec::new());
    }
    let inside: Vec<PendingSet> = sets
        .iter()
        .filter(|s| s.location.is_none())
        .cloned()
        .collect();
    if !inside.is_empty() {
        plan.write_for(shared, store, &inside, "Delete")?;
    }
    let removed: Vec<String> = sets.iter().map(|s| s.id.clone()).collect();
    let change = Change {
        removed: removed.clone(),
        ..Change::default()
    };
    match shared.write(change, store) {
        IndexWrite::Written => {}
        IndexWrite::NotWritten(why) => {
            eprintln!("ruya-gamedata: Delete: {why}; nothing removed");
            if !inside.is_empty() {
                plan.end(shared, store);
            }
            return Err(Status::Failed);
        }
        IndexWrite::Unknown(why) => {
            // index.json may no longer name them: the plan stays, and the look after the next good
            // write, or the next start (the next attach after it for those on drives), removes what it does not name and keeps the rest.
            eprintln!("ruya-gamedata: Delete: {why}; the sets are left as they are for now");
            return Err(Status::Failed);
        }
    }
    let mut left = false;
    for s in &inside {
        if let Err(e) = fs.remove_set(&s.dir, &s.id) {
            // No entry names it any more; the plan keeps it for the look that is asked for below.
            eprintln!(
                "ruya-gamedata: Delete: {}/{} not removed now: {e}",
                s.dir, s.id
            );
            left = true;
        }
    }
    if !left && !inside.is_empty() {
        // Before the plan forgets them: a folder a power cut brought back would stay for ever.
        match fs.flush_moves(&dirs_of(&inside)) {
            Ok(()) => plan.end(shared, store),
            Err(e) => {
                eprintln!("ruya-gamedata: Delete: not flushed, the plan stays: {e}");
                left = true;
            }
        }
    }
    if left {
        shared.settle_inside_soon();
    }
    if art.remove(&removed).is_err() {
        eprintln!("ruya-gamedata: Delete: some art is left to the next start's sweep");
    }
    drop(job);
    Ok(removed)
}

/// Correct the entry `id` with `fix` (module docs): `Ok(true)` when its record changed, `Ok(false)`
/// when the fix changes nothing (nothing written). `InvalidArgument` for an id that is not an
/// entry id; `NotFound` when no entry has the id, and for a match that is no row of the entry's
/// system's table (none kept, or an entry that needs a system: `ident::Tables`); `Busy` while
/// another change runs; `Failed` when the index could not be read or written (logged). A `match`
/// that changes the entry removes its art first (module docs).
pub fn fix_match(
    shared: &Shared,
    tables: &Tables,
    art: &ArtStore,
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
        Fix::Title(_) => None,
    };
    let fixed = {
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
        }
        .map_err(|why| {
            // The fix's form and the row were checked: a broken invariant.
            eprintln!("ruya-gamedata: FixMatch {id}: {why}");
            Status::Failed
        })?;
        if fixed == *entry {
            return Ok(false);
        }
        fixed
    };
    let change = Change {
        replaced: vec![fixed],
        ..Change::default()
    };
    let written = match fix {
        Fix::Match(_) => art.write_index_without(shared, change, store),
        Fix::Title(_) => shared.write(change, store),
    };
    match written {
        IndexWrite::Written => Ok(true),
        IndexWrite::NotWritten(why) | IndexWrite::Unknown(why) => {
            eprintln!("ruya-gamedata: FixMatch {id}: {why}");
            Err(Status::Failed)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::collection::Work;
    use crate::locations::tests::Drives;
    use crate::testsupport::{agrees, art_files, art_of, crashed, planted, with_art, World};

    fn delete_in(w: &mut World, ids: &[String]) -> Result<Vec<String>, Status> {
        delete(
            &w.collection,
            &mut w.fs,
            &Drives::new(),
            &mut w.store,
            &w.art,
            ids,
        )
    }

    fn fix_in(w: &mut World, id: &str, key: &str, value: &str) -> Result<bool, Status> {
        let fix = Fix::new(key, value)?;
        let tables = Tables::in_state(w.state.path());
        fix_match(&w.collection, &tables, &w.art, &mut w.store, id, &fix)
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

    /// ADR-048 A42 points 6 and 7: with one id on a drive that is away a Delete removes nothing; the
    /// entry's title can be corrected, and nothing takes its art. Nor does it when the drive is said to
    /// be there and does not open (`drive_sets.rs` has the Deletes on a drive that is).
    #[test]
    fn an_entry_on_an_absent_drive_is_not_deleted_and_keeps_its_art() {
        let (mut w, set, one) = planted();
        with_art(&w, &[&set, &one]);
        w.on_a_drive(&[&set]);
        let art = art_files(&w);
        let before = w.reread();
        let both = [one.clone(), set.clone()];
        assert_eq!(delete_in(&mut w, &both), Err(Status::Unavailable));
        assert_eq!(w.reread(), before);
        assert!(w.path(&format!("nes/{one}")).exists());
        assert!(w.pending().is_empty());
        assert_eq!(fix_in(&mut w, &set, "title", "Mine"), Ok(true));
        assert_eq!(w.reread().get(&set).unwrap().title, "Mine");
        assert!(w.reread().get(&set).unwrap().place().is_some());
        w.plug_in();
        assert_eq!(delete_in(&mut w, &both), Err(Status::Unavailable));
        assert!(w.path(&format!("nes/{one}")).exists());
        // The start's sweep knows it too.
        let ids = w.reread().all().iter().map(|e| e.id.clone()).collect();
        w.art.sweep(Some(&ids));
        assert_eq!(art_files(&w), art);
        assert_eq!(delete_in(&mut w, std::slice::from_ref(&one)), Ok(vec![one]));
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
                &Drives::new(),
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

    /// A removal that is not flushed stays planned, as a power cut can bring the folder back: of a Delete, and
    /// of the start's sweep, which removes it (again) and flushes.
    #[test]
    fn a_removal_that_is_not_flushed_stays_planned() {
        let (mut w, set, _) = planted();
        w.fs.fail_next_flush(1);
        assert_eq!(
            delete_in(&mut w, std::slice::from_ref(&set)),
            Ok(vec![set.clone()])
        );
        assert_eq!(w.pending().len(), 1);
        w.fs.fail_next_flush(1);
        let index = w.reread();
        let swept = crate::pending::sweep(&mut w.fs, &mut w.store, Some(&index));
        assert_eq!((swept.unlisted, swept.kept), (1, true));
        assert_eq!(w.pending().len(), 1);
        assert!(!w.restart().kept);
        assert!(w.pending().is_empty());
        assert_eq!(agrees(&w).len(), 1);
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

    /// The nes table knows one row, of the sha1 `e...`.
    fn other_row(w: &World) {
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
    }

    /// ADR-048 A36 point 10: a FixMatch of `match` cut short after its removal or after its index
    /// write never leaves the old cover: the entry has none after the next start.
    #[test]
    fn a_match_fix_cut_short_never_leaves_the_old_cover() {
        type Kill = fn(&mut World);
        let steps: [(&str, Kill, bool); 2] = [
            ("the removal", |w| w.store.index_dies = true, false),
            ("the index write", |w| w.store.index_dies_after = true, true),
        ];
        for (after, kill, matched) in steps {
            let (mut w, set, one) = planted();
            other_row(&w);
            with_art(&w, &[&set, &one]);
            kill(&mut w);
            crashed(|| {
                let _ = fix_in(&mut w, &one, "match", &"e".repeat(40));
            });
            w.restart();
            assert_eq!(w.reread().get(&one).unwrap().identified(), matched);
            assert_eq!(
                art_files(&w),
                [crate::art::tests::art(&set, "t1")],
                "{after}"
            );
            assert_eq!(art_of(&w, &one), "", "{after}");
        }
    }

    /// A36 point 10: when the index is not written the art is gone all the same, so the cover fetch
    /// is woken for the entry; when that cannot be told it is not (the next start asks). A `title`
    /// fix wakes nothing.
    #[test]
    fn a_match_fix_that_is_not_written_asks_for_the_art_again() {
        for known in [true, false] {
            let (mut w, _, one) = planted();
            other_row(&w);
            with_art(&w, &[&one]);
            let woken = w.woken();
            w.store.index_fails = true;
            assert_eq!(fix_in(&mut w, &one, "title", "New"), Err(Status::Failed));
            assert_eq!(art_of(&w, &one), "t1");
            w.store.index_unreadable = !known;
            let fixed = fix_in(&mut w, &one, "match", &"e".repeat(40));
            assert_eq!(fixed, Err(Status::Failed));
            assert_eq!(art_of(&w, &one), "");
            let want = if known {
                vec![Work::Art(vec![one])]
            } else {
                vec![]
            };
            assert_eq!(*woken.lock().unwrap(), want);
        }
    }

    /// RUY-1796: a FixMatch of `match` that changes the entry removes its art (it
    /// showed another game); a `title` fix, or a fix that changes nothing, keeps it.
    #[test]
    fn a_match_fix_drops_the_art_and_a_title_fix_keeps_it() {
        let (mut w, set, one) = planted();
        with_art(&w, &[&set, &one]);
        assert_eq!(fix_in(&mut w, &one, "title", "Renamed"), Ok(true));
        assert_eq!(art_of(&w, &one), "t1", "a title fix keeps the art");
        assert_eq!(fix_in(&mut w, &one, "title", "Renamed"), Ok(false));
        assert_eq!(
            art_of(&w, &one),
            "t1",
            "a fix that changes nothing keeps it"
        );
        // A match: the nes table's row of another sha1 is the entry's new match.
        other_row(&w);
        assert_eq!(fix_in(&mut w, &one, "match", &"e".repeat(40)), Ok(true));
        assert_eq!(art_of(&w, &one), "", "a match fix drops it");
        assert_eq!(art_of(&w, &set), "t1", "another entry's art stays");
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

    /// A bad id, an id no entry has, a key or a value not of its form (a system, which is
    /// SetSystem's, ADR-048 A36, included): each refused with nothing changed.
    #[test]
    fn a_fix_not_of_its_form_is_refused() {
        let (mut w, set, one) = planted();
        for bad in ["../x", &"AB".repeat(16)] {
            assert_eq!(
                fix_in(&mut w, bad, "title", "A"),
                Err(Status::InvalidArgument)
            );
        }
        assert_eq!(fix_in(&mut w, &id(99), "title", "A"), Err(Status::NotFound));
        assert_eq!(fix_in(&mut w, &one, "match", "m-1"), Err(Status::NotFound));
        let long = "m".repeat(ruya_ids::MAX_ROM_MATCH + 1);
        for (key, value) in [
            ("system", "psx"),
            ("match", ""),
            ("match", long.as_str()),
            ("match", "a\u{7}"),
            ("region", "Europe"),
        ] {
            assert_eq!(
                fix_in(&mut w, &set, key, value),
                Err(Status::InvalidArgument),
                "{key}"
            );
        }
        assert_eq!(w.reread().get(&set).unwrap().system, "");
        assert_eq!(agrees(&w).len(), 2);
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
        agrees(&w);
    }
}
