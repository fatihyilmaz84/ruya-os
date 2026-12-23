//! `SetSystem` (ADR-048 A36, RUY-1872): files up to `MAX_PAGE` entries under one system, the one
//! way to give a system. An admin's, as FixMatch (the door's and the shell's gate); like it no
//! second writer: it takes the changes' lock (`Shared::try_job`: `busy`, never a wait), plans in
//! `pending.json` and writes the index through `Shared::write`.
//!
//! **Which entries are filed** ([`judge`], under one read lock): each of `ids` in its order, but one
//! that is under the system already (nothing to do), one no entry has (`not-found`) and one whose
//! members an entry of the system has exactly (`duplicate`, `twins::SameEntries`; a disc whose
//! whole set is there is none, A28 point 3). Of two with the same members in one call the first is
//! filed and the second is its duplicate; when the first fails, the second takes its reason.
//!
//! **One change**: one plan names every move (`from` and `dir`), each set's folder is renamed whole
//! (`CollectionFs::move_set`; one that cannot be is `failed`, it stays where it was, and the others
//! go on), the folders are flushed once, then the index is written once. A flush or an index write
//! that fails takes every move back, and nothing is filed. A crash at any step is put right by the
//! start's sweep (`pending::sweep`), which renames each folder to where the index says; so is an
//! index write of which it cannot be told whether it happened.
//!
//! **After it** ([`Entry::filed`](crate::index::Entry::filed)): a filed entry has no match, so the index write wakes the
//! identification of the system; its box art, which showed another game, is removed, and then the
//! cover fetch is woken for all of them (`covers.rs`: a cover fetched for the new match before the
//! removal would go with the old one). One wake each, however many entries.

use std::collections::{BTreeSet, HashMap, HashSet};

use ruya_systems::Systems;

use crate::art::ArtStore;
use crate::collection::{IndexWrite, Shared};
use crate::fsio::{CollectionFs, StateStore, PENDING_FILE};
use crate::index::{Change, Entry, Index, MAX_PAGE};
use crate::layout;
use crate::pending::{moved_already, PendingSet, Plan};
use crate::status::Status;
use crate::twins::SameEntries;

/// Why an entry was not filed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reason {
    /// An entry of the system has exactly its members: that entry's id and title.
    Duplicate { twin: String, twin_title: String },
    /// No entry has the id.
    NotFound,
    /// Its folder could not be moved: it is where it was.
    Failed,
}

impl Reason {
    /// The KeptEntry record's `reason`.
    pub fn as_str(&self) -> &'static str {
        match self {
            Reason::Duplicate { .. } => "duplicate",
            Reason::NotFound => "not-found",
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
/// `Busy` while another change runs; `Failed` when the index could not be read, or the plan, the
/// flush or the index could not be written (logged; nothing filed, or the next start decides).
pub fn set_system<C: CollectionFs>(
    shared: &Shared,
    art: &ArtStore,
    fs: &mut C,
    store: &mut dyn StateStore,
    ids: &[String],
    system: &str,
) -> Result<Filed, Status> {
    let done = file(shared, fs, store, ids, system)?;
    if !done.filed.is_empty() {
        if art.remove(&done.filed).is_err() {
            eprintln!("ruya-gamedata: SetSystem: some old art is not removed");
        }
        shared.wake_art(done.filed.clone());
    }
    Ok(done)
}

/// [`set_system`] but the art.
fn file<C: CollectionFs>(
    shared: &Shared,
    fs: &mut C,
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
    let _job = shared.try_job()?;
    let judged = {
        let c = shared.read()?;
        judge(c.index()?, c.systems_file(), ids, system)
    };
    let to = layout::folder_of(system);
    let planned: Vec<PendingSet> = judged
        .iter()
        .filter_map(|j| match j {
            Judged::File(from, e) => Some(PendingSet {
                dir: to.to_owned(),
                id: e.id.clone(),
                from: Some(from.clone()),
            }),
            _ => None,
        })
        .collect();
    if planned.is_empty() {
        return Ok(outcome(ids, &judged, &HashSet::new()));
    }
    let plan = Plan::read(&*store, "SetSystem")?;
    plan.write(store, &planned).map_err(|e| {
        eprintln!("ruya-gamedata: SetSystem: {PENDING_FILE} not written, nothing moved: {e}");
        Status::Failed
    })?;
    let moved: Vec<PendingSet> = planned
        .into_iter()
        .filter(|s| match fs.move_set(from_of(s), &s.dir, &s.id) {
            Ok(()) => true,
            Err(e) => {
                let from = from_of(s);
                eprintln!(
                    "ruya-gamedata: SetSystem: {from}/{} not moved to {to}: {e}",
                    s.id
                );
                false
            }
        })
        .collect();
    let filed: HashSet<&str> = moved.iter().map(|s| s.id.as_str()).collect();
    let done = outcome(ids, &judged, &filed);
    if moved.is_empty() {
        plan.end(store);
        return Ok(done);
    }
    if let Err(e) = fs.flush_moves(&dirs_of(&moved)) {
        eprintln!("ruya-gamedata: SetSystem: the moves are not flushed, taken back: {e}");
        take_back(fs, store, &plan, &moved);
        return Err(Status::Failed);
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
    match shared.write(change, store) {
        IndexWrite::Written => {
            plan.end_moves(store, &moved, &[]);
            Ok(done)
        }
        IndexWrite::NotWritten(why) => {
            eprintln!("ruya-gamedata: SetSystem: {why}; the moves are taken back");
            take_back(fs, store, &plan, &moved);
            Err(Status::Failed)
        }
        IndexWrite::Unknown(why) => {
            // index.json may name either system: the plan stays, the next start puts the folders
            // where the index says.
            eprintln!("ruya-gamedata: SetSystem: {why}; the moves are left to the next start");
            Err(Status::Failed)
        }
    }
}

/// What becomes of each of `ids` (module docs), by the index alone.
fn judge(index: &Index, systems: &Systems, ids: &[String], system: &str) -> Vec<Judged> {
    let there = SameEntries::of(index, system);
    let mut first: HashMap<Vec<&str>, usize> = HashMap::new();
    ids.iter()
        .enumerate()
        .map(|(at, id)| {
            let Some(entry) = index.get(id) else {
                return Judged::Kept(Reason::NotFound);
            };
            if entry.system == system {
                return Judged::Here;
            }
            let key = SameEntries::key(&entry.members);
            if let Some(twin) = there.get(&key) {
                return Judged::Kept(Reason::Duplicate {
                    twin: twin.id.clone(),
                    twin_title: twin.title.clone(),
                });
            }
            if let Some(first) = first.get(&key) {
                return Judged::SameAs(*first);
            }
            first.insert(key, at);
            match entry.filed(system, systems) {
                Ok(e) => Judged::File(layout::folder_of(&entry.system).to_owned(), Box::new(e)),
                Err(why) => {
                    // The system was checked: a broken invariant.
                    eprintln!("ruya-gamedata: SetSystem {id}: {why}");
                    Judged::Kept(Reason::Failed)
                }
            }
        })
        .collect()
}

/// The answer, when the entries `filed` are filed.
fn outcome(ids: &[String], judged: &[Judged], filed: &HashSet<&str>) -> Filed {
    let mut done = Filed::default();
    for (id, j) in ids.iter().zip(judged) {
        let reason = match j {
            Judged::Here => continue,
            Judged::File(..) if filed.contains(id.as_str()) => {
                done.filed.push(id.clone());
                continue;
            }
            Judged::File(..) => Reason::Failed,
            Judged::Kept(reason) => reason.clone(),
            Judged::SameAs(first) => match &judged[*first] {
                Judged::File(_, e) if filed.contains(e.id.as_str()) => Reason::Duplicate {
                    twin: e.id.clone(),
                    twin_title: e.title.clone(),
                },
                _ => Reason::Failed,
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

/// The system folders these moves change.
fn dirs_of(moves: &[PendingSet]) -> BTreeSet<&str> {
    moves
        .iter()
        .flat_map(|s| [from_of(s), s.dir.as_str()])
        .collect()
}

/// Moves the index does not name are taken back (each folder renamed to `from` again). Those that
/// cannot be, or all when the folders cannot be flushed, stay planned for the next start's sweep.
fn take_back<C: CollectionFs>(
    fs: &mut C,
    store: &mut dyn StateStore,
    plan: &Plan,
    moved: &[PendingSet],
) {
    let mut left: Vec<PendingSet> = Vec::new();
    for s in moved {
        let from = from_of(s);
        if let Err(e) = moved_already(fs.move_set(&s.dir, from, &s.id)) {
            eprintln!(
                "ruya-gamedata: SetSystem {}: not moved back to {from}, left to the next start: {e}",
                s.id
            );
            left.push(s.clone());
        }
    }
    if let Err(e) = fs.flush_moves(&dirs_of(moved)) {
        eprintln!(
            "ruya-gamedata: SetSystem: the way back is not flushed, left to the next start: {e}"
        );
        left = moved.to_vec();
    }
    plan.end_moves(store, &[], &left);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::collection::Work;
    use crate::fetch::tests::webp;
    use crate::fsio::CollectionDir;
    use crate::ident::tests::{encode, row, Ident};
    use crate::ident::Tables;
    use crate::index::Filter;
    use crate::manage;
    use crate::pending::sweep;
    use crate::testsupport::{
        agrees, art_of, crashed, id, image_systems, ok, planted, problems, with_art, World,
    };

    fn file_in(w: &mut World, ids: &[&String], system: &str) -> Result<Filed, Status> {
        let ids: Vec<String> = ids.iter().map(|id| (*id).clone()).collect();
        set_system(&w.collection, &w.art, &mut w.fs, &mut w.store, &ids, system)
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
            set_system(&w.collection, &w.art, &mut w.fs, &mut w.store, ids, system)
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
    /// next start, its folder where the index says.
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
            let (mut w, set, one) = planted();
            let other = w
                .stage
                .entry(0, &[("Other.chd", &crate::testsupport::chd(b"other"))]);
            let other = ok(&w.run(&[other]).unwrap()).remove(0);
            w.fs.fail_next_move(2);
            kill(&mut w);
            let mut call = || drop(file_in(&mut w, &[&set, &one, &other], "psx"));
            if step == "nothing" {
                call();
            } else {
                crashed(call);
            }
            assert_eq!(w.restart().moved, swept, "{step}");
            let mut left = agrees(&w);
            let to = |system: &str| if done { "psx" } else { system }.to_owned();
            let mut want = [(set, to("")), (one, "nes".to_owned()), (other, to(""))];
            left.sort();
            want.sort();
            assert_eq!(left, want, "{step}");
        }
    }

    /// A36 point 5: a flush or an index write that fails takes every move back: `failed`, each
    /// folder where it was, the plan ended.
    #[test]
    fn a_call_that_cannot_complete_is_taken_back() {
        let fails: [fn(&mut World); 2] =
            [|w| w.fs.fail_next_flush(1), |w| w.store.index_fails = true];
        for fail in fails {
            let (mut w, set, one) = planted();
            with_art(&w, &[&set, &one]);
            let before = agrees(&w);
            fail(&mut w);
            assert_eq!(file_in(&mut w, &[&set, &one], "psx"), Err(Status::Failed));
            assert_eq!(agrees(&w), before);
            assert!(w.path(&format!("needs-system/{set}/Disc.cue")).exists());
            assert_eq!(
                art_of(&w, &set),
                "t1",
                "the art of what was not filed stays"
            );
        }
    }

    /// A36 point 5: when it cannot be told whether the index was written nothing is undone, and
    /// the next start puts the folders where the index says.
    #[test]
    fn an_index_write_of_unknown_end_is_left_to_the_next_start() {
        let (mut w, set, one) = planted();
        w.store.index_flush_fails = true;
        w.store.index_unreadable = true;
        assert_eq!(file_in(&mut w, &[&set, &one], "psx"), Err(Status::Failed));
        assert_eq!(w.pending().len(), 2);
        w.store.index_flush_fails = false;
        w.store.index_unreadable = false;
        assert_eq!(w.restart().moved, 2);
        // This write had happened.
        assert!(agrees(&w).iter().all(|(_, system)| system == "psx"));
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
        assert!(swept.kept);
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
