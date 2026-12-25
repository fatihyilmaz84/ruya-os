//! What a change plans and what the start-up sweep takes back (ADR-048 A11 point 4; split from
//! `mover.rs`, RUY-1809): the sets of `pending.json` ([`PendingSet`], [`Plan`]), the sweep that
//! removes or moves what a crash left ([`sweep`], [`sweep_staging`]) and [`moved_already`]. A set
//! that moves between the console and a drive is planned at both (`relocate.rs`). An import
//! (`mover::import`), Delete (`manage.rs`) and SetSystem (`set_system.rs`) write their plan here
//! before they touch a folder.
//!
//! **A set on a drive** names its location (ADR-048 A42 point 9). The start's sweep keeps it, as no
//! drive is there yet, and `drive_sets::settle` carries it out when the drive is attached. Only a set
//! of a location the index does not have any more leaves the plan here: its files are the player's.
//!
//! **Who holds what.** `pending.json` is changed and written under `Shared::job` alone, by whoever
//! holds it, always from what was read under that same lock. Two read it without:
//! `drive_sets::planned_at` and `drive_sets::settle`, which must not hold up an import while they
//! work on a drive. That is safe: the file is replaced whole, so they read one state of it, and
//! only a change that holds `Shared::placing`, as `settle`'s caller does, adds or drops a set of a
//! location the index has (a move adds those it is about to copy without it, and
//! `Shared::copy_guard` has `settle` pass them over); what others write meanwhile (an import's own
//! sets) keeps those as they are. `planned_at` only decides whether to take `placing`; `settle`
//! reads the plan again under it. To drop what is settled the plan is read anew under `job`
//! (`Shared::try_job`).

use std::collections::{BTreeSet, HashSet};
use std::io;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::collection::Shared;
use crate::fsio::{SetFolders, StateStore, PENDING_FILE};
use crate::index::Index;
use crate::layout::{self, NEEDS_SYSTEM_DIR};
use crate::status::Status;

/// One planned set of `pending.json`: a set an import fills or a Delete removes is at `<dir>/<id>`
/// (the sweep removes it when the index does not place its entry there); a set SetSystem moves (`from`) goes from
/// `<from>/<id>` to `<dir>/<id>` (the sweep puts it where the index says).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PendingSet {
    pub dir: String,
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
    /// The location of the drive it is on; `None` in the internal collection.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub location: Option<String>,
}

impl PendingSet {
    /// Whether it is at the location `place`.
    pub(crate) fn is_at(&self, place: &str) -> bool {
        self.location.as_deref() == Some(place)
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct PendingDoc {
    version: u32,
    sets: Vec<PendingSet>,
}

pub(crate) fn pending_text(sets: &[PendingSet]) -> String {
    let doc = PendingDoc {
        version: 1,
        sets: sets.to_vec(),
    };
    // Strings only: serialising cannot fail.
    serde_json::to_string(&doc).expect("the pending sets serialise")
}

/// The pending sets of `text`; the whole file is refused when one set is not a system folder and
/// an entry id, moves from a folder that is not a system folder, or has a location that is not a
/// location's id (it is never acted on in part).
pub(crate) fn parse_pending(text: &str) -> Result<Vec<PendingSet>, String> {
    let doc: PendingDoc = serde_json::from_str(text).map_err(|e| e.to_string())?;
    if doc.version != 1 {
        return Err(format!("version {}, not 1", doc.version));
    }
    let folder = |dir: &str| dir == NEEDS_SYSTEM_DIR || ruya_ids::valid_system_id(dir);
    for s in &doc.sets {
        if !folder(&s.dir)
            || !ruya_ids::valid_entry_id(&s.id)
            || s.from.as_deref().is_some_and(|from| !folder(from))
            || s.location
                .as_deref()
                .is_some_and(|place| !ruya_ids::valid_entry_id(place))
        {
            return Err(format!("{:?}/{:?} is not a set folder", s.dir, s.id));
        }
    }
    Ok(doc.sets)
}

/// The sets of `pending.json` (none without the file), or why it is not usable.
fn read_sets(store: &dyn StateStore) -> Result<Vec<PendingSet>, String> {
    let text = store.read_pending().map_err(|e| e.to_string())?;
    text.map_or(Ok(Vec::new()), |text| parse_pending(&text))
}

/// The plan of the running change (an import job, a Delete, a SetSystem), in `pending.json`: the
/// sets an earlier change or the sweep kept for the next start, which every write keeps.
pub(crate) struct Plan {
    kept: Vec<PendingSet>,
}

impl Plan {
    /// The kept sets of `pending.json`. `Failed` (logged with `what`) when it does not read: it
    /// may name folders to remove, so it is never overwritten (fail closed).
    pub(crate) fn read(store: &dyn StateStore, what: &str) -> Result<Plan, Status> {
        match read_sets(store) {
            Ok(kept) => Ok(Plan { kept }),
            Err(why) => {
                eprintln!(
                    "ruya-gamedata: {what}: {PENDING_FILE} is not usable, nothing changed: {why}"
                );
                Err(Status::Failed)
            }
        }
    }

    /// Whether a kept set that is not at the location `place` is one of the entries `ids`.
    pub(crate) fn names_off(&self, place: &str, ids: &[String]) -> bool {
        self.kept
            .iter()
            .any(|s| !s.is_at(place) && ids.contains(&s.id))
    }

    /// Whether a kept set, wherever it is, is the entry `id`: a change of it is not finished.
    pub(crate) fn names(&self, id: &str) -> bool {
        self.kept.iter().any(|s| s.id == id)
    }

    /// The kept sets at the location `place`.
    pub(crate) fn at(&self, place: &str) -> Vec<PendingSet> {
        self.kept
            .iter()
            .filter(|s| s.is_at(place))
            .cloned()
            .collect()
    }

    /// Take the kept sets `over` says are over out of `pending.json`; whether they are (a write that
    /// fails is logged, and they stay). Nothing is written when there are none.
    pub(crate) fn forget(
        mut self,
        store: &mut dyn StateStore,
        over: impl Fn(&PendingSet) -> bool,
    ) -> bool {
        let before = self.kept.len();
        self.kept.retain(|s| !over(s));
        self.kept.len() == before || clear_pending(store, &self.kept)
    }

    /// Write the kept sets and `own`, before anything of `own` is touched.
    pub(crate) fn write(&self, store: &mut dyn StateStore, own: &[PendingSet]) -> io::Result<()> {
        let pending: Vec<PendingSet> = self.kept.iter().chain(own).cloned().collect();
        store.write_pending(&pending_text(&pending))
    }

    /// [`Self::write`] for the call `what`: `Failed` (logged) when it is not written.
    pub(crate) fn write_for(
        &self,
        store: &mut dyn StateStore,
        own: &[PendingSet],
        what: &str,
    ) -> Result<(), Status> {
        self.write(store, own).map_err(|e| {
            eprintln!("ruya-gamedata: {what}: {PENDING_FILE} not written, nothing changed: {e}");
            Status::Failed
        })
    }

    /// The change is done (or wholly taken back): `pending.json` back to the kept sets.
    pub(crate) fn end(&self, store: &mut dyn StateStore) {
        clear_pending(store, &self.kept);
    }

    /// The change of sets that moved is done: `pending.json` back to the kept sets, without an
    /// earlier move of a set of `moved` (its folder is where this change put it and the index
    /// says), and with the moves of `left`, whose folders are not where the index says.
    pub(crate) fn end_moves(
        &self,
        store: &mut dyn StateStore,
        moved: &[PendingSet],
        left: &[PendingSet],
    ) {
        let over: HashSet<&str> = moved.iter().map(|s| s.id.as_str()).collect();
        let kept = |s: &&PendingSet| s.from.is_none() || !over.contains(s.id.as_str());
        let sets: Vec<PendingSet> = self.kept.iter().filter(kept).chain(left).cloned().collect();
        clear_pending(store, &sets);
    }
}

/// Write `pending.json` back to `kept` (the sets an earlier change or the sweep left for the next
/// start; empty when there are none). A failure is logged: the next start finds every set it
/// names in the index, or removes it, and empties it then. Whether it is written.
fn clear_pending(store: &mut dyn StateStore, kept: &[PendingSet]) -> bool {
    store
        .write_pending(&pending_text(kept))
        .map_err(|e| eprintln!("ruya-gamedata: {PENDING_FILE} not emptied: {e}"))
        .is_ok()
}

/// What the start-up sweep did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Swept {
    /// The sets `pending.json` named whose hidden folders are gone now.
    pub named: usize,
    /// Of those, the ones the index does not place there, whose set folders are gone now too.
    pub unlisted: usize,
    /// The sets a SetSystem moved whose folder is now where the index says (`PendingSet::from`).
    pub moved: usize,
    /// `pending.json` was kept for the next start (why, logged).
    pub kept: bool,
    /// The index that was read could not be flushed: a power cut can bring an older one back, so nothing was
    /// removed by it, and nothing may be (`Shared::doubt_index`).
    pub in_doubt: bool,
}

/// The start-up sweep of the sets a change left (module docs): every set `pending.json` names loses
/// its hidden folder `<dir>/.<id>` (never in the index), and its folder `<dir>/<id>` when `index`
/// does not place its entry there, in the internal collection and in that folder (an import's set the index
/// never got, a Delete's set the index no longer names, a set that was moved to a drive or was not moved
/// from one). A set a SetSystem moved is put where `index` says: its folder renamed back to `<from>`
/// or on to `<dir>` (`SetFolders::move_set`, the folders flushed once after all of them); when `index` no longer places it in the internal collection (a Delete after a
/// move the plan kept), both `<from>/<id>` and `<dir>/<id>` are removed, as for any set the index
/// does not name. `index` is `Some` only when the
/// index read cleanly (the file read, and no entry left out): with a corrupt or partly read index
/// nothing but hidden folders is removed or moved and `pending.json` is kept, so a sweep can never
/// take a listed entry. A `pending.json` that does not read is kept and nothing is removed.
/// The same goes for an index that cannot be flushed first ([`Swept::in_doubt`]): the process before this
/// one can have ended between the index's rename and its flush.
/// Nothing outside what it names is ever looked at. A set on a drive stays in `pending.json` until its
/// drive is attached (module docs), unless `index` has its location no more.
pub fn sweep<C: SetFolders>(
    fs: &mut C,
    store: &mut dyn StateStore,
    index: Option<&Index>,
) -> Swept {
    let mut swept = Swept::default();
    let sets = match read_sets(store) {
        Ok(sets) => sets,
        Err(why) => {
            eprintln!("ruya-gamedata: {PENDING_FILE} is not usable, kept, nothing swept: {why}");
            swept.kept = true;
            return swept;
        }
    };
    if sets.is_empty() {
        return swept;
    }
    let mut index = index;
    if let Err(e) = store.flush() {
        eprintln!("ruya-gamedata: sweep: the index is not flushed, no set is removed by it: {e}");
        (swept.in_doubt, index) = (true, None);
    }
    let (sets, on_drives): (Vec<PendingSet>, Vec<PendingSet>) =
        sets.into_iter().partition(|s| s.location.is_none());
    let planned = on_drives.len();
    let has = |place: &str| index.is_none_or(|i| i.places().iter().any(|p| p.id == place));
    let on_drives: Vec<PendingSet> = on_drives
        .into_iter()
        .filter(|s| s.location.as_deref().is_some_and(has))
        .collect();
    if sets.is_empty() && on_drives.len() == planned {
        return swept;
    }
    let mut all_done = true;
    let mut changed_in: BTreeSet<&str> = BTreeSet::new();
    for s in &sets {
        if let Some(from) = &s.from {
            let Some(index) = index else { continue };
            changed_in.extend([from.as_str(), s.dir.as_str()]);
            match sweep_move(fs, folder_inside(index, &s.id), from, s) {
                Ok(Settled::Moved) => swept.moved += 1,
                Ok(Settled::Removed) => swept.unlisted += 1,
                Err(why) => {
                    eprintln!("ruya-gamedata: sweep: {}/{}: {why}", s.dir, s.id);
                    all_done = false;
                }
            }
            continue;
        }
        changed_in.insert(&s.dir);
        match fs.remove_set(&s.dir, &layout::temp_set_name(&s.id)) {
            Ok(()) => swept.named += 1,
            Err(e) => {
                eprintln!("ruya-gamedata: sweep: {}/.{} not removed: {e}", s.dir, s.id);
                all_done = false;
            }
        }
        let Some(index) = index else { continue };
        if folder_inside(index, &s.id) == Some(s.dir.as_str()) {
            continue;
        }
        match fs.remove_set(&s.dir, &s.id) {
            Ok(()) => swept.unlisted += 1,
            Err(e) => {
                eprintln!("ruya-gamedata: sweep: {}/{} not removed: {e}", s.dir, s.id);
                all_done = false;
            }
        }
    }
    if !changed_in.is_empty() {
        // Before the plan forgets them: a removed folder a power cut brought back would stay for ever.
        if let Err(e) = fs.flush_moves(&changed_in) {
            eprintln!("ruya-gamedata: sweep: the sets' folders are not flushed: {e}");
            all_done = false;
        }
    }
    if index.is_none() {
        eprintln!(
            "ruya-gamedata: the index did not read cleanly or is not flushed: {PENDING_FILE} is kept, no set folder is removed"
        );
        swept.kept = true;
    } else if all_done {
        clear_pending(store, &on_drives);
    } else {
        swept.kept = true;
    }
    swept
}

/// The system folders the changes of these sets are in.
pub(crate) fn dirs_of<'s>(sets: impl IntoIterator<Item = &'s PendingSet>) -> BTreeSet<&'s str> {
    let both = |s: &'s PendingSet| s.from.as_deref().into_iter().chain([s.dir.as_str()]);
    sets.into_iter().flat_map(both).collect()
}

/// The system folder of the internal collection where `index` places the entry `id`: the folder there is its
/// set. `None` for no entry, and for one that is on a drive now: it was moved there (`relocate.rs`).
fn folder_inside<'i>(index: &'i Index, id: &str) -> Option<&'i str> {
    let entry = index.get(id).filter(|e| e.place().is_none())?;
    Some(layout::folder_of(&entry.system))
}

/// Put the planned sets of the entries `ids` (`None`: of all) in the internal collection where the index says,
/// as the next start's [`sweep`] would: each loses its hidden folder, and its folder unless the index places
/// the entry there, and one a SetSystem moved goes to the folder the index names; then the plan drops
/// them. What cannot be done now stays planned; whether nothing does. The sets a running move copies are
/// passed over. The caller holds `Shared::job`, and `Shared::placing` unless `ids` are its own.
pub(crate) fn settle_inside<C: SetFolders + ?Sized>(
    shared: &Shared,
    fs: &mut C,
    store: &mut dyn StateStore,
    ids: Option<&[String]>,
) -> bool {
    let Ok(plan) = Plan::read(&*store, "the planned sets") else {
        return false;
    };
    let planned: Vec<(PendingSet, Option<String>)> = {
        let Ok(c) = shared.read() else { return false };
        let Ok(index) = c.index() else { return false };
        // As the start's: with an entry left out nobody knows which sets are not listed.
        if !shared.index_is_sure() || (ids.is_none() && index.has_left_out()) {
            return false;
        }
        let is_asked = |s: &&PendingSet| match ids {
            Some(ids) => ids.contains(&s.id),
            None => !shared.is_copied_to(None, &s.id),
        };
        let sets = plan.kept.iter().filter(|s| s.location.is_none());
        sets.filter(is_asked)
            .map(|s| (s.clone(), folder_inside(index, &s.id).map(str::to_owned)))
            .collect()
    };
    let mut over: Vec<&PendingSet> = Vec::new();
    for (s, folder) in &planned {
        let settled = match &s.from {
            Some(from) => sweep_move(fs, folder.as_deref(), from, s).map(|_| ()),
            None => {
                let hidden = layout::temp_set_name(&s.id);
                let mut cleared = fs.remove_set(&s.dir, &hidden);
                if folder.as_deref() != Some(s.dir.as_str()) {
                    cleared = cleared.and_then(|()| fs.remove_set(&s.dir, &s.id));
                }
                cleared.map_err(|e| e.to_string())
            }
        };
        match settled {
            Ok(()) => over.push(s),
            Err(why) => eprintln!("ruya-gamedata: {}/{} stays planned: {why}", s.dir, s.id),
        }
    }
    if over.is_empty() {
        return planned.is_empty();
    }
    match fs.flush_moves(&dirs_of(over.iter().copied())) {
        Ok(()) => plan.forget(store, |s| over.contains(&s)) && over.len() == planned.len(),
        Err(e) => {
            eprintln!("ruya-gamedata: the collection is not flushed, the plan stays: {e}");
            false
        }
    }
}

/// What the plan names in the internal collection, settled without a restart: due once an index write
/// succeeds after one of unknown end, which had every change leave its sets where they were
/// (`Shared::write`). For the thread that looks for the drives, on each look. Whether another try may do
/// what this one could not; when a lock is taken whoever lets go of it asks for the next look.
pub(crate) fn settle_left(
    shared: &Shared,
    fs: &mut dyn SetFolders,
    store: &mut dyn StateStore,
) -> bool {
    if !shared.take_left_inside() {
        return false;
    }
    // A move renames its copies into place under `placing` alone, before the index names them.
    let placing = shared.try_placing_to_look().ok();
    let job = placing.as_ref().and_then(|_| shared.job_or_look_later());
    if job.is_none() {
        shared.settle_inside_later();
        return false;
    }
    if settle_inside(shared, fs, store, None) {
        return false;
    }
    // One of unknown end again: the next good one asks.
    let is_due = shared.index_is_sure();
    if is_due {
        shared.settle_inside_later();
    }
    is_due
}

/// A SetSystem's move between `<from>/<id>` and `<dir>/<id>` made to agree with the index, which has the
/// entry in the internal folder `folder` ([`folder_inside`]): the
/// folder renamed to that one (from wherever of the two it is); both folders
/// removed when the index no longer names the entry there. An entry the index names under a third
/// folder is left as it is (an error: the plan is kept, nothing is guessed).
fn sweep_move<C: SetFolders + ?Sized>(
    fs: &mut C,
    folder: Option<&str>,
    from: &str,
    s: &PendingSet,
) -> Result<Settled, String> {
    let Some(want) = folder else {
        // No entry names it here any more (a Delete after the move, or it is on a drive now): neither
        // folder is a set.
        for dir in [from, s.dir.as_str()] {
            fs.remove_set(dir, &s.id)
                .map_err(|e| format!("{dir}/{} not removed: {e}", s.id))?;
        }
        return Ok(Settled::Removed);
    };
    let other = if want == s.dir {
        from
    } else if want == from {
        s.dir.as_str()
    } else {
        return Err(format!("the index files it under {want:?}: left as it is"));
    };
    moved_already(fs.move_set(other, want, &s.id))
        .map(|()| Settled::Moved)
        .map_err(|e| format!("not moved to {want}: {e}"))
}

/// What the sweep did with a planned move.
enum Settled {
    /// The folder is where the index says.
    Moved,
    /// The index no longer names the entry: both folders are gone.
    Removed,
}

/// A move whose source is not there is one that happened already (the take-back and the sweep,
/// which may run after the rename): `Ok`. Any other answer as it is.
pub(crate) fn moved_already(moved: io::Result<()>) -> io::Result<()> {
    match moved {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        other => other,
    }
}

/// The folders a job left in the staging folder, removed at start (no job runs then); their
/// names, for the job table to mark those jobs interrupted (RUY-1384). A folder that cannot be
/// removed is logged and left.
pub fn sweep_staging(stage: &ruya_fs::Dir) -> Vec<String> {
    let entries = match stage.entries(Path::new("")) {
        Ok(entries) => entries,
        Err(e) => {
            eprintln!("ruya-gamedata: the staging folder is not readable, not swept: {e}");
            return Vec::new();
        }
    };
    let mut removed = Vec::new();
    for (name, _) in entries {
        let shown = name.to_string_lossy().into_owned();
        // `<job>/<n>`: the job's folder and its files, one level.
        match stage.remove(Path::new(&name), 1) {
            Ok(()) => removed.push(shown),
            Err(e) => eprintln!("ruya-gamedata: staging: a stale job folder is not removed: {e}"),
        }
    }
    removed
}
