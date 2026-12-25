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

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::io;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::collection::Shared;
use crate::drive_sets::holds_only;
use crate::fsio::{SetFolders, StateStore, PENDING_FILE};
use crate::index::Index;
use crate::layout::{self, NEEDS_SYSTEM_DIR};
use crate::status::Status;

/// One planned set of `pending.json`: a set an import fills or a Delete removes is at `<dir>/<id>`
/// (it goes when the index does not place its entry there); a set SetSystem moves (`from`) goes from
/// `<from>/<id>` to `<dir>/<id>`. An entry can have several, of changes whose end was not written: they are
/// settled together ([`settle_set`]).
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
    /// Whether it is in the internal collection.
    fn is_inside(&self) -> bool {
        self.location.is_none()
    }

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
/// sets an earlier change or the sweep kept for a look or the next start, which every write keeps.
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

    /// Write the kept sets and `own`, before anything of `own` is touched; one that is kept already is not
    /// written twice, or a call that is made again and again while nothing can be settled would let the file
    /// grow. A write that reports an error may
    /// have happened: a look is asked for, or `own` would stay planned though nothing is changed.
    pub(crate) fn write(
        &self,
        shared: &Shared,
        store: &mut dyn StateStore,
        own: &[PendingSet],
    ) -> io::Result<()> {
        let new = own.iter().filter(|s| !self.kept.contains(s));
        let pending: Vec<PendingSet> = self.kept.iter().chain(new).cloned().collect();
        let written = store.write_pending(&pending_text(&pending));
        if written.is_err() {
            shared.settle_inside_soon();
        }
        written
    }

    /// [`Self::write`] for the call `what`: `Failed` (logged) when it is not written.
    pub(crate) fn write_for(
        &self,
        shared: &Shared,
        store: &mut dyn StateStore,
        own: &[PendingSet],
        what: &str,
    ) -> Result<(), Status> {
        self.write(shared, store, own).map_err(|e| {
            eprintln!("ruya-gamedata: {what}: {PENDING_FILE} not written, nothing changed: {e}");
            Status::Failed
        })
    }

    /// The change is done (or wholly taken back): `pending.json` back to the kept sets. When it cannot be
    /// written a look is asked for ([`Shared::settle_inside_soon`]): a set that stays named keeps its game
    /// from being moved.
    pub(crate) fn end(&self, shared: &Shared, store: &mut dyn StateStore) {
        if !clear_pending(store, &self.kept) {
            shared.settle_inside_soon();
        }
    }

    /// The change of sets that moved in the internal collection is done: `pending.json` back to the kept sets,
    /// without an earlier move there of a set of `moved` (its folder is where this change put it and the index
    /// says; what is planned of it on a drive stays), and with the moves of `left`, whose folders are not where the index says: a look is asked for
    /// that puts them there.
    pub(crate) fn end_moves(
        &self,
        shared: &Shared,
        store: &mut dyn StateStore,
        moved: &[PendingSet],
        left: &[PendingSet],
    ) {
        let over: HashSet<&str> = moved.iter().map(|s| s.id.as_str()).collect();
        let is_over = |s: &PendingSet| s.is_inside() && s.from.is_some();
        let kept = |s: &&PendingSet| !is_over(s) || !over.contains(s.id.as_str());
        let sets: Vec<PendingSet> = self.kept.iter().filter(kept).chain(left).cloned().collect();
        if !clear_pending(store, &sets) || !left.is_empty() {
            shared.settle_inside_soon();
        }
    }
}

/// Write `pending.json` back to `kept` (the sets an earlier change or the sweep left for the next
/// start; empty when there are none). A failure is logged: the next settling finds every set it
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
    /// `pending.json` still names sets of the internal collection (why, logged).
    pub kept: bool,
    /// Another try may settle those (`Shared::settle_inside_later`): the index and the plan are known, and a
    /// folder or the plan was not written.
    pub again: bool,
    /// The index that was read could not be flushed: a power cut can bring an older one back, so nothing was
    /// removed by it, and nothing may be (`Shared::doubt_index`).
    pub in_doubt: bool,
}

/// The start-up sweep of the sets a change left (module docs): every set `pending.json` names in the
/// internal collection is put where `index` says ([`settle_sets`]), and leaves the plan. `index` is `Some`
/// only when the index read cleanly (the file read, and no entry left out): with a corrupt or partly read index
/// nothing but hidden folders (`<dir>/.<id>`, never in the index) is removed and `pending.json` is kept, so a
/// sweep can never take a listed entry. A `pending.json` that does not read is kept and nothing is removed.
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
    let Some(index) = index else {
        for s in sets.iter().filter(|s| s.is_inside() && s.from.is_none()) {
            match fs.remove_set(&s.dir, &layout::temp_set_name(&s.id)) {
                Ok(()) => swept.named += 1,
                Err(e) => eprintln!("ruya-gamedata: sweep: {}/.{} not removed: {e}", s.dir, s.id),
            }
        }
        swept.kept = sets.iter().any(PendingSet::is_inside);
        eprintln!(
            "ruya-gamedata: the index did not read cleanly or is not flushed: {PENDING_FILE} is kept, no set folder is removed"
        );
        return swept;
    };
    let inside: Vec<&PendingSet> = sets.iter().filter(|s| s.is_inside()).collect();
    let folders = folders_inside(index, &inside);
    let (over, is_flushed) = settle_sets(fs, &inside, &folders);
    for s in inside.iter().filter(|s| over.contains(&s.id)) {
        let folder = folders.get(&s.id);
        swept.named += usize::from(s.from.is_none());
        match s.from {
            Some(_) if folder.is_some() => swept.moved += 1,
            None if folder == Some(&s.dir) => {}
            _ => swept.unlisted += 1,
        }
    }
    let has = |place: &str| index.places().iter().any(|p| p.id == place);
    let stays = |s: &&PendingSet| match s.location.as_deref() {
        None => !is_flushed || !over.contains(&s.id),
        Some(place) => has(place),
    };
    let left: Vec<PendingSet> = sets.iter().filter(stays).cloned().collect();
    let is_written = left.len() == sets.len() || clear_pending(store, &left);
    swept.again = !is_written || left.iter().any(PendingSet::is_inside);
    swept.kept = swept.again;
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

/// [`folder_inside`] of the entries `sets` are of, by id; one that is not in it has no set there.
fn folders_inside(index: &Index, sets: &[&PendingSet]) -> HashMap<String, String> {
    let folder = |s: &&PendingSet| Some((s.id.clone(), folder_inside(index, &s.id)?.to_owned()));
    sets.iter().filter_map(folder).collect()
}

/// Whose the folders are that the plan names and that are not the entry's set ([`settle_set`]).
#[derive(Debug, Clone, Copy)]
pub(crate) enum Others<'a> {
    /// The internal collection's: nobody else writes there, so they go. A hidden folder there is a copy that
    /// did not get to its place, never the set.
    Ours,
    /// On a drive, which may have been at a PC since: beside the set they stay. When the index has the entry
    /// somewhere else, a folder goes only while it holds nothing but the entry's files, which these are (none
    /// when no entry has the id: then it goes). A hidden folder may be the set, which a Delete put aside.
    Players(&'a [String]),
}

/// Put the set of the entry `id` where the index says, at one place (`fs`): in the system folder `folder`, or
/// nowhere there. `planned` are **all** the sets the plan names of it at that place. They are settled together
/// because one alone does not say where the set is: a set of an earlier change that could not leave the plan
/// would take the folder that a later one is to rename. So nothing is removed before the set is in its
/// folder. Whether it is there now. It can be done again at any step, and lasts once the folders are flushed.
pub(crate) fn settle_set<F: SetFolders + ?Sized>(
    fs: &mut F,
    id: &str,
    planned: &[&PendingSet],
    folder: Option<&str>,
    others: Others<'_>,
) -> io::Result<bool> {
    let hidden = layout::temp_set_name(id);
    // Where the plan says something of it may be: a SetSystem's two folders, or another change's and the hidden
    // one in it.
    let named: BTreeSet<(&str, &str)> = planned
        .iter()
        .flat_map(|s| match &s.from {
            Some(from) => [(from.as_str(), id), (s.dir.as_str(), id)],
            None => [(s.dir.as_str(), id), (s.dir.as_str(), hidden.as_str())],
        })
        .collect();
    let Some(folder) = folder else {
        for (dir, name) in named {
            if let Others::Players(files @ [_, ..]) = others {
                let is_ours = match set_at(fs, dir, name)? {
                    Some(set) => holds_only(&set, files)?,
                    None => true,
                };
                if !is_ours {
                    eprintln!(
                        "ruya-gamedata: {dir}/{name} on a drive holds other files now: it stays"
                    );
                    continue;
                }
            }
            fs.remove_set(dir, name)?;
        }
        return Ok(false);
    };
    let mut is_there = set_at(fs, folder, id)?.is_some();
    if !is_there {
        let mut found = Vec::new();
        for (dir, name) in &named {
            let may_be_it = *name == id || matches!(others, Others::Players(_));
            if may_be_it && set_at(fs, dir, name)?.is_some() {
                found.push((*dir, *name));
            }
        }
        match found[..] {
            [] => {}
            [(dir, name)] => {
                if name != id {
                    fs.place_set(dir, id)?;
                }
                if dir != folder {
                    fs.move_set(dir, folder, id)?;
                }
                is_there = true;
            }
            _ => {
                return Err(io::Error::other(
                    "it is in two places, and neither is its own",
                ))
            }
        }
    }
    if matches!(others, Others::Ours) {
        for (dir, name) in named {
            if (dir, name) != (folder, id) {
                fs.remove_set(dir, name)?;
            }
        }
    }
    Ok(is_there)
}

/// The folder `<dir>/<name>`, `None` when nothing is there; an error for anything else at that name.
fn set_at<F: SetFolders + ?Sized>(
    fs: &mut F,
    dir: &str,
    name: &str,
) -> io::Result<Option<ruya_fs::Dir>> {
    match fs.open_set(dir, name) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        set => set.map(Some),
    }
}

/// Put the planned `sets` of the internal collection where the index says (`folders`, [`folders_inside`]), the
/// sets of each entry together ([`settle_set`]), and flush their folders: the one way for the start's [`sweep`]
/// and for [`settle_inside`]. The ids that are settled, and whether that is flushed: then alone their sets may
/// leave the plan. Why one is not is logged.
fn settle_sets<F: SetFolders + ?Sized>(
    fs: &mut F,
    sets: &[&PendingSet],
    folders: &HashMap<String, String>,
) -> (HashSet<String>, bool) {
    let mut by_id: BTreeMap<&str, Vec<&PendingSet>> = BTreeMap::new();
    for s in sets {
        by_id.entry(&s.id).or_default().push(s);
    }
    let mut over = HashSet::new();
    let mut dirs: BTreeSet<&str> = BTreeSet::new();
    for (id, planned) in by_id {
        let folder = folders.get(id).map(String::as_str);
        match settle_set(fs, id, &planned, folder, Others::Ours) {
            Ok(_) => {
                over.insert(id.to_owned());
                dirs.extend(dirs_of(planned));
                dirs.extend(folder);
            }
            Err(e) => eprintln!("ruya-gamedata: {id} in the collection stays planned: {e}"),
        }
    }
    if over.is_empty() {
        return (over, true);
    }
    // Before the plan forgets them: a removed folder a power cut brought back would stay for ever.
    let flushed = fs.flush_moves(&dirs);
    if let Err(e) = &flushed {
        eprintln!("ruya-gamedata: the collection is not flushed, the plan stays: {e}");
    }
    (over, flushed.is_ok())
}

/// Put the planned sets of the entries `ids` (`None`: of all) in the internal collection where the index says,
/// as the next start's [`sweep`] would ([`settle_sets`]); then the plan drops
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
    let is_asked = |s: &&PendingSet| match ids {
        Some(ids) => ids.contains(&s.id),
        None => !shared.is_copied_to(None, &s.id),
    };
    let inside = plan.kept.iter().filter(|s| s.is_inside());
    let planned: Vec<&PendingSet> = inside.filter(is_asked).collect();
    let folders = {
        let Ok(c) = shared.read() else { return false };
        let Ok(index) = c.index() else { return false };
        // As the start's: with an entry left out nobody knows which sets are not listed.
        if !shared.index_is_sure() || (ids.is_none() && index.has_left_out()) {
            return false;
        }
        folders_inside(index, &planned)
    };
    let (over, is_flushed) = settle_sets(fs, &planned, &folders);
    let is_all = planned.iter().all(|s| over.contains(&s.id));
    is_flushed && plan.forget(store, |s| s.is_inside() && over.contains(&s.id)) && is_all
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

/// A move whose source is not there is one that happened already (the take-back): `Ok`. Any other answer as
/// it is.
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
