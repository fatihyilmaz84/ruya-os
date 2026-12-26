//! The player's changes of the locations on drives (ADR-048 A42, A42.1; RUY-2235): [`add`]
//! (AddLocation), [`remove`] (RemoveLocation) and [`drives`] (LocationDrives, which drives a location
//! could be on). Which locations are there, and how a drive is opened, is `locations.rs`'s.
//!
//! **AddLocation**, in this order: the drive is opened and checked (`DriveSource`); its marker is read; [`judge`] says from the
//! marker and the index what this drive is ([`Verdict`]), or why it is refused; the folder is listed
//! ([`look_through`]), by names alone; then `RuyaOS/ROMs` and the marker are written (a temporary name, flushed,
//! renamed) and the file system is flushed; the drive is opened again and must be the same mount; and
//! last, under the changes' lock and judged again, the index gets the record. A crash or a pull before
//! that leaves nothing listed: at most a folder with a marker the index does not know, whose id the
//! next AddLocation takes over.
//!
//! What the folder holds that the index does not know there ([`Found`]) is the check's (`check_job.rs`), a
//! job that is started under the same turn as the index write, right after it. So the location is there first, without those
//! games, and an AddLocation of a location's own drive starts the check again for what is still not known.
//!
//! **What is on the drive is the player's.** Nothing there is changed or removed but the marker and
//! its own temporary file, and no mode or owner is set (the files are ruya-shell's by the mount). A marker
//! that is there is never written over, not even a broken one.
//!
//! **Locks.** `Shared::placing` is held by the one change of the drives that is at work (a Delete or a
//! SetSystem there is one too, `drive_sets.rs`), and never waited for. No other lock is held while the
//! drive is read or written.
//!
//! **RemoveLocation** is one write of the index: the record and its entries go, then their art, as a
//! Delete's; then the plan drops the sets a Delete or a SetSystem left at it. No drive is opened, so it
//! works while the drive is away, and what is on it stays.

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::io;
use std::path::Path;
use std::time::Instant;

use ruya_fs::Dir;
use ruya_romimport_wire::wire::CheckSet;
use ruya_romimport_wire::Problem as HelperProblem;

use crate::art::ArtStore;
use crate::changes::ChangedIds;
use crate::check_job::Problem as CheckProblem;
use crate::collection::{Collection, IndexWrite, Shared};
use crate::drive_sets::is_litter;
use crate::fsio::{random_id_bytes, StateStore};
use crate::index::{Change, Place, PlaceChange, MAX_PLACES};
use crate::jobs::Jobs;
use crate::layout::NEEDS_SYSTEM_DIR;
use crate::locations::{
    self, open_attached, plain, Attached, DriveSource, Miss, Mounted, News, Seen, HOME, LIST_TIME,
    MARKER, MAX_LISTED,
};
use crate::pending::Plan;
use crate::refusals::Refusals;
use crate::status::Status;
use crate::volume::{self, Volume};

/// What LocationDrives says of a drive.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DriveState {
    /// AddLocation can be asked for it.
    Free,
    /// A location is on it.
    Added,
    /// It cannot be written to.
    ReadOnly,
    /// Its file system keeps no location.
    Unsupported,
    /// Another drive that is plugged in has its location.
    Twin,
}

impl DriveState {
    /// Every state, in the order of the contract.
    pub const ALL: [DriveState; 5] = [
        DriveState::Free,
        DriveState::Added,
        DriveState::ReadOnly,
        DriveState::Unsupported,
        DriveState::Twin,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            DriveState::Free => "free",
            DriveState::Added => "added",
            DriveState::ReadOnly => "read-only",
            DriveState::Unsupported => "unsupported",
            DriveState::Twin => "twin",
        }
    }
}

/// One drive of LocationDrives.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DriveRow {
    /// The Devices1 volume id.
    pub volume: String,
    /// The location on it; "" when there is none.
    pub location: String,
    pub state: DriveState,
}

/// LocationDrives: each volume of `volumes` that is plugged in and mounted, in Devices1's order, from
/// its record and what is attached. Nothing is opened, so a marker is not known: a copy of a
/// location's drive with a file system of its own is `Free` here, and AddLocation finds the twin.
pub fn drives(c: &Collection, volumes: &[Volume], media: &Path) -> Result<Vec<DriveRow>, Status> {
    let index = c.index()?;
    let row = |v: &Volume| {
        v.media_name(media)?;
        let seen = Seen::of(v, media);
        let place = index.place_on(&v.fs_uuid);
        let mut location = "";
        let state = match (seen, place) {
            _ if !v.keeps_locations() => DriveState::Unsupported,
            (Some(seen), Some(place)) if c.presence().is_elsewhere(place, &seen) => {
                DriveState::Twin
            }
            (_, Some(place)) if c.presence().at(&place.id).is_some() => {
                location = &place.id;
                DriveState::Added
            }
            _ if v.read_only => DriveState::ReadOnly,
            _ => DriveState::Free,
        };
        Some(DriveRow {
            volume: v.id.clone(),
            location: location.to_owned(),
            state,
        })
    };
    Ok(volumes.iter().filter_map(row).collect())
}

/// A volume an AddLocation is asked for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Candidate {
    seen: Seen,
    /// The name of a new location on it.
    name: String,
}

/// The volume `id` of `volumes`, by its record: `NotFound` when it is not a mounted removable volume
/// in the media folder, `Unsupported` when it keeps no location.
pub fn candidate(volumes: &[Volume], media: &Path, id: &str) -> Result<Candidate, Status> {
    let Some((volume, _)) = volume::find(volumes, id, media) else {
        return refuse(
            Status::NotFound,
            "it is not a mounted removable volume in the media folder",
        );
    };
    match Seen::of(volume, media) {
        Some(seen) if volume.keeps_locations() => Ok(Candidate {
            seen,
            name: volume.title(),
        }),
        _ => refuse(
            Status::Unsupported,
            "its file system keeps no location, or has no UUID",
        ),
    }
}

/// `status`, logged with why.
fn refuse<T>(status: Status, why: &str) -> Result<T, Status> {
    eprintln!("ruya-gamedata: AddLocation: {}: {why}", status.as_str());
    Err(status)
}

/// What became of doing `what` on the drive, as a status: a full drive, one that cannot be written to
/// (an error can lock a drive that could be when it was opened), or `Failed`.
fn on_drive<T>(what: &str, done: io::Result<T>) -> Result<T, Status> {
    done.or_else(|e| {
        let status = match e.kind() {
            io::ErrorKind::StorageFull => Status::NoSpace,
            io::ErrorKind::ReadOnlyFilesystem => Status::ReadOnly,
            _ => Status::Failed,
        };
        refuse(status, &format!("{what}: {}", plain(&e.to_string())))
    })
}

/// What a drive is to this console, by its marker and its file system's UUID.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Verdict {
    /// The drive of this location: nothing is written.
    Its(Place),
    /// A copy of this location's drive, which is not there: the location is on this one now.
    Moved(Place),
    /// This location's drive, whose marker is gone: it gets the same one again.
    Wiped(Place),
    /// A marker the index does not know: a location of its id.
    Marked(String),
    /// A drive with neither: a location of a new id.
    New,
}

impl Verdict {
    /// The location of the index it is about.
    fn place(&self) -> Option<&Place> {
        match self {
            Verdict::Its(place) | Verdict::Moved(place) | Verdict::Wiped(place) => Some(place),
            Verdict::Marked(_) | Verdict::New => None,
        }
    }

    /// Whether the sets the index has at its location may be in the folder.
    fn may_hold_sets(&self) -> bool {
        matches!(self, Verdict::Its(_) | Verdict::Moved(_))
    }
}

/// What the drive `seen` with the marker `marker` is to the index of `c`, or why no location can be
/// on it: `Twin` when another drive that is plugged in has the location, `LimitReached` when a new
/// record is one too many, `Failed` for a drive of one location with the marker of another.
fn judge(c: &Collection, marker: Option<&str>, seen: &Seen) -> Result<Verdict, Status> {
    let index = c.index()?;
    let places = index.places();
    let by_uuid = index.place_on(&seen.fs_uuid);
    let by_marker = places.iter().find(|p| Some(p.id.as_str()) == marker);
    let twin = [by_uuid, by_marker]
        .into_iter()
        .flatten()
        .any(|place| c.presence().is_elsewhere(place, seen));
    if twin {
        return refuse(Status::Twin, "another drive that is plugged in has it");
    }
    let verdict = match (marker, by_marker, by_uuid) {
        (Some(_), Some(place), Some(its)) if place == its => Verdict::Its(place.clone()),
        (Some(_), Some(place), None) => Verdict::Moved(place.clone()),
        (None, _, Some(place)) => Verdict::Wiped(place.clone()),
        (Some(id), None, None) => Verdict::Marked(id.to_owned()),
        (None, _, None) => Verdict::New,
        (Some(_), _, Some(_)) => {
            // Which of the two it is, only the player knows: RemoveLocation of the one lets the
            // other be added.
            return refuse(
                Status::Failed,
                "it is one location's drive with another one's marker",
            );
        }
    };
    if verdict.place().is_none() && places.len() >= MAX_PLACES {
        return refuse(
            Status::LimitReached,
            &format!("there are {MAX_PLACES} locations"),
        );
    }
    Ok(verdict)
}

/// Every name in `dir`; an error when it was not read whole, as nothing can be said of the rest.
fn whole(dir: &Dir, stop: &dyn Fn() -> bool) -> Result<Vec<String>, String> {
    let listing = dir
        .list(Path::new(""), MAX_LISTED, stop)
        .map_err(|e| plain(&e.to_string()))?;
    if !listing.is_whole() || listing.skipped > 0 {
        return Err("a folder was not read whole".to_owned());
    }
    Ok(listing.names)
}

/// What a location's folder holds that the index does not know there: a check's work (`check_job.rs`).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Found {
    /// The folders that may be sets, by their names: at most [`MAX_LISTED`].
    pub sets: Vec<CheckSet>,
    /// What is none, by its name alone.
    pub refusals: Refusals,
}

impl Found {
    fn is_empty(&self) -> bool {
        self.sets.is_empty() && self.refusals.named().is_empty()
    }

    /// The name `set` in the system folder `folder`, which the index does not have there.
    fn note(&mut self, folder: &str, set: String) {
        let hidden = set.strip_prefix('.').is_some_and(ruya_ids::valid_entry_id);
        let problem = match () {
            _ if ruya_ids::valid_entry_id(&set) => {
                let folder = folder.to_owned();
                self.sets.push(CheckSet { folder, id: set });
                return;
            }
            // Whose it is, and whether it is whole, nobody can say: a change that was cut short, here or on
            // another console, whose plan may still name it.
            _ if hidden => CheckProblem::UnfinishedChange,
            _ if is_litter(&set) => return,
            _ => CheckProblem::BadFolder,
        };
        let path = format!("{HOME}/{folder}/{set}");
        self.refusals.add(problem, &path, "");
    }
}

/// The sets of `known` (by their system's folder) that are in `home`, and what else is but the marker,
/// what a marker's write left, and what other systems leave there. An error, which names nothing of the
/// drive, when it was not read whole, or a folder of `systems` is none.
fn look_through(
    home: &Dir,
    systems: &HashSet<String>,
    known: &BTreeMap<String, Vec<String>>,
    stop: &dyn Fn() -> bool,
    max: usize,
) -> Result<(HashSet<String>, Found), String> {
    let ours = ruya_fs::temp_name(MARKER.as_ref());
    let mut there = HashSet::new();
    let mut found = Found::default();
    for name in whole(home, stop)? {
        // A listing asks only every so many names, and a drive can have many short ones.
        if stop() {
            return Err("it was not read whole: the drive left, or it took too long".to_owned());
        }
        if name == MARKER {
            continue; // read before: a regular file
        }
        if ours == *name {
            if home.kind(name.as_ref()).ok().flatten() == Some(ruya_fs::Kind::File) {
                continue;
            }
            return Err("the marker's temporary file is no file".to_owned());
        }
        if name != NEEDS_SYSTEM_DIR && !systems.contains(&name) {
            if !is_litter(&name) {
                let path = format!("{HOME}/{name}");
                found.refusals.add(CheckProblem::UnknownSystem, &path, "");
            }
            continue;
        }
        let dir = home
            .walk_on_mount(name.as_ref())
            .map_err(|e| plain(&e.to_string()))?;
        let sets: HashSet<&String> = known.get(&name).into_iter().flatten().collect();
        let mut are_too_many = false;
        for set in whole(&dir, stop)? {
            if sets.contains(&set) {
                there.insert(set);
            } else if found.sets.len() >= max && ruya_ids::valid_entry_id(&set) {
                are_too_many = true;
            } else {
                found.note(&name, set);
            }
        }
        if are_too_many {
            // Once for the folder.
            let path = format!("{HOME}/{name}");
            found.refusals.add(HelperProblem::TooManyFiles, &path, "");
        }
    }
    Ok((there, found))
}

/// What an AddLocation does next: its tests act there, as a pull or a crash does.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Step {
    Read,
    MakeFolders,
    WriteMarker,
    Flush,
    OpenAgain,
    Record,
}

/// A location that was added: its id, and what to announce.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Added {
    pub location: String,
    pub news: News,
    /// The check of what its folder holds besides, "" when there is nothing; the error is a check that did
    /// not start.
    pub job: Result<String, Status>,
}

/// Starts the check of what was found at a location, on the drive that is attached so; its job's id. Called
/// while `Shared::job` is held.
pub type StartCheck<'a> = dyn FnMut(&Place, Mounted, Found) -> Result<String, Status> + 'a;

/// AddLocation (module docs) of the drive `wanted` ([`candidate`]). Blocking, for as long as the
/// drive takes. `Busy` while a job, another AddLocation or RemoveLocation, or at its end another
/// change of the collection runs; `NotFound` when the service does not see the volume (any more);
/// [`judge`]'s refusals; `ReadOnly` when the drive cannot be written to, unless it is a location
/// already; `NoSpace`; `Failed` for everything else (logged), a drive that left meanwhile among it.
/// `check` is called when there is something to check, once the location is in the index and attached.
pub fn add(
    shared: &Shared,
    jobs: &Jobs,
    drives: &impl DriveSource,
    store: &mut dyn StateStore,
    wanted: &Candidate,
    check: &mut StartCheck<'_>,
) -> Result<Added, Status> {
    add_by_steps(shared, jobs, drives, store, wanted, check, &|_| Ok(()))
}

fn add_by_steps(
    shared: &Shared,
    jobs: &Jobs,
    drives: &impl DriveSource,
    store: &mut dyn StateStore,
    Candidate { seen, name }: &Candidate,
    check: &mut StartCheck<'_>,
    before: &dyn Fn(Step) -> io::Result<()>,
) -> Result<Added, Status> {
    // Its end asks for a look: also because one that began before the marker was there may still say that
    // this drive is not the location's.
    let _placing = shared.try_placing()?;
    if jobs.busy()? {
        return Err(Status::Busy);
    }
    let sees = || shared.read().is_ok_and(|c| c.presence().sees(seen));
    if !sees() {
        return refuse(Status::NotFound, "the drive left, or was not seen yet");
    }
    let begun = Instant::now();
    let stop = || begun.elapsed() >= LIST_TIME || !sees();

    let opened = before(Step::Read).and_then(|()| drives.open(&seen.folder));
    let drive = on_drive("the drive does not open", opened)?;
    let home = match drive.home() {
        Err(e) if e.kind() == io::ErrorKind::NotFound => None,
        home => Some(on_drive(HOME, home)?),
    };
    let marker = home.as_ref().map(marker_in).transpose()?.flatten();
    let (verdict, known, systems) = {
        let c = shared.read()?;
        let verdict = judge(&c, marker.as_deref(), seen)?;
        let known = match verdict.place() {
            Some(place) if verdict.may_hold_sets() => locations::sets_at(c.index()?, &place.id),
            _ => BTreeMap::new(),
        };
        let systems: HashSet<String> = c.systems().iter().map(|s| s.id.clone()).collect();
        (verdict, known, systems)
    };
    let is_added = matches!(verdict, Verdict::Its(_));
    if drive.read_only && !is_added {
        return refuse(Status::ReadOnly, "the drive is mounted read-only");
    }
    let (there, found) = match &home {
        Some(home) => look_through(home, &systems, &known, &stop, MAX_LISTED)
            .or_else(|why| refuse(Status::Failed, &why))?,
        None => Default::default(),
    };

    let place = match &verdict {
        Verdict::Its(place) => place.clone(),
        Verdict::Wiped(place) | Verdict::Moved(place) => Place {
            fs_uuid: seen.fs_uuid.clone(),
            size: seen.size,
            ..place.clone()
        },
        Verdict::Marked(id) => new_place(id.clone(), name, seen),
        Verdict::New => {
            let id = on_drive("no random bytes", random_id_bytes())?;
            new_place(ruya_ids::entry_id_from(id), name, seen)
        }
    };
    if marker.is_none() {
        let made =
            before(Step::MakeFolders).and_then(|()| drive.root.make_dirs_on_mount(Path::new(HOME)));
        let home = on_drive("its folder is not made", made)?;
        let text = locations::marker_text(&place.id);
        let written =
            before(Step::WriteMarker).and_then(|()| home.write(Path::new(MARKER), text.as_bytes()));
        on_drive("its marker is not written", written)?;
    }
    if !is_added {
        // A marker that was there too: a crash may have come before its own flush.
        let flushed =
            before(Step::Flush).and_then(|()| drives.flush(&drive.root, &BTreeSet::new()));
        on_drive("the drive is not flushed", flushed)?;
    }
    let at = Mounted {
        folder: seen.folder.clone(),
        mount: drive.mount,
    };
    on_drive("the drive left", before(Step::OpenAgain))?;
    let again = open_attached(drives, &at).or_else(|why| refuse(Status::Failed, &why))?;
    let (read_only, disk) = (again.read_only, again.disk);
    drop(again);
    on_drive("the drive left", before(Step::Record))?;

    let _job = shared.try_job()?;
    if jobs.busy()? {
        return Err(Status::Busy);
    }
    let gone: HashSet<String> = {
        let c = shared.read()?;
        if !c.presence().sees(seen) {
            return refuse(Status::Failed, "the drive left");
        }
        if judge(&c, marker.as_deref(), seen)? != verdict {
            return refuse(Status::Failed, "the locations changed meanwhile");
        }
        let sets = locations::sets_at(c.index()?, &place.id);
        let sets = sets.into_values().flatten();
        sets.filter(|id| !there.contains(id)).collect()
    };
    if !is_added {
        let put = Change {
            place: Some(PlaceChange::Put(place.clone())),
            ..Change::default()
        };
        write(shared, store, "AddLocation", put)?;
    }
    let attached = Attached {
        seen: seen.clone(),
        mount: drive.mount,
        read_only,
        disk,
        gone,
        in_doubt: false,
    };
    let mut news = shared
        .change_presence(|presence| presence.attach(&place.id, attached))
        .unwrap_or_default();
    news.locations |= !is_added;
    let job = match found.is_empty() {
        true => Ok(String::new()),
        false => check(&place, at, found),
    };
    Ok(Added {
        location: place.id,
        news,
        job,
    })
}

fn new_place(id: String, name: &str, seen: &Seen) -> Place {
    Place {
        id,
        name: name.to_owned(),
        fs_uuid: seen.fs_uuid.clone(),
        size: seen.size,
    }
}

/// The location id the marker in `home` names; `None` without a marker, `Failed` for one that is not
/// a marker or does not read.
fn marker_in(home: &Dir) -> Result<Option<String>, Status> {
    if on_drive(MARKER, home.kind(Path::new(MARKER)))?.is_none() {
        return Ok(None);
    }
    match locations::read_marker(home) {
        Ok(id) => Ok(Some(id)),
        Err(Miss::Unread(why) | Miss::NotIt(why)) => refuse(Status::Failed, &why),
    }
}

/// The one index write of `what`: `Failed` (logged) when the index is not known to be the new one.
fn write(
    shared: &Shared,
    store: &mut dyn StateStore,
    what: &str,
    change: Change,
) -> Result<(), Status> {
    match shared.write(change, store) {
        IndexWrite::Written => Ok(()),
        IndexWrite::NotWritten(why) | IndexWrite::Unknown(why) => {
            eprintln!("ruya-gamedata: {what}: {why}");
            Err(Status::Failed)
        }
    }
}

/// RemoveLocation (module docs): what to announce. `InvalidArgument` for an id that is not a drive
/// location's ("internal" too); `Busy` while a job or another change runs, or while `pending.json`
/// still names one of its entries' sets elsewhere than at the location; `NotFound` when the index has no
/// such location; `Failed` when the index or the plan could not be read or written (logged; nothing
/// removed).
pub fn remove(
    shared: &Shared,
    jobs: &Jobs,
    store: &mut dyn StateStore,
    art: &ArtStore,
    location: &str,
) -> Result<News, Status> {
    if !ruya_ids::valid_entry_id(location) {
        return Err(Status::InvalidArgument);
    }
    let _placing = shared.try_placing()?;
    let _job = shared.try_job()?;
    if jobs.busy()? {
        return Err(Status::Busy);
    }
    let removed: Vec<String> = {
        let c = shared.read()?;
        let index = c.index()?;
        if !index.places().iter().any(|p| p.id == location) {
            return Err(Status::NotFound);
        }
        let sets = locations::sets_at(index, location);
        sets.into_values().flatten().collect()
    };
    let plan = Plan::read(&*store, "RemoveLocation")?;
    if plan.names_off(location, &removed) {
        return Err(Status::Busy);
    }
    let change = Change {
        removed: removed.clone(),
        place: Some(PlaceChange::Drop(location.to_owned())),
        ..Change::default()
    };
    write(shared, store, "RemoveLocation", change)?;
    // Nor does the plan name anything at it any more: what is on the drive stays as it is. (Not
    // written: the next start's sweep drops them, `pending::sweep`.)
    plan.forget(store, |s| s.is_at(location));
    // The index names it no more: it is not attached either.
    let _ = shared.change_presence(|_| ());
    if art.remove(&removed).is_err() {
        eprintln!("ruya-gamedata: RemoveLocation: some art is left to the next start's sweep");
    }
    Ok(News {
        entries: ChangedIds {
            removed,
            ..ChangedIds::default()
        },
        locations: true,
    })
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;
    use std::path::PathBuf;

    use super::*;
    use crate::index::INTERNAL_LOCATION;
    use crate::jobs::{Goes, JOBS_FILE, JOBS_FORMAT};
    use crate::locations::marker_text;
    use crate::locations::tests::{look_at, see, Drives, OTHER_UUID};
    use crate::locations::Reach;
    use crate::pending::{pending_text, PendingSet};
    use crate::testsupport::{
        art_files, changed, crashed, id, planted, volume, with_art, World, MEDIA, PLACE, PLACE_UUID,
    };
    use ruya_jobs::record::ROM_IMPORT;

    /// The size of a drive that is plugged in.
    const DRIVE_BYTES: u64 = 64_000_000_000;

    /// A console with a needs-system set (`games[0]`) and a nes file (`games[1]`), and its drives.
    struct Bench {
        w: World,
        games: [String; 2],
        jobs: Jobs,
        drives: Drives,
        listed: Vec<Volume>,
        /// What each check was started with.
        checks: Vec<(Place, Mounted, Found)>,
        /// No check starts.
        starts_none: bool,
    }

    /// What was found: the sets as `<folder>/<id>`, and the problems as (code, path).
    fn found(found: &Found) -> (Vec<String>, Vec<(&str, &str)>) {
        let sets = found.sets.iter();
        let named = found.refusals.named().iter();
        (
            sets.map(|s| format!("{}/{}", s.folder, s.id)).collect(),
            named.map(|p| (p.code.name(), p.file.as_str())).collect(),
        )
    }

    impl Bench {
        /// Both games are in the internal collection; no location, no drive.
        fn new() -> Bench {
            let (w, set, file) = planted();
            let table =
                ruya_jobs::table::TableFile::new(w.state.path().join(JOBS_FILE), JOBS_FORMAT);
            Bench {
                jobs: Jobs::load(table, 0),
                w,
                games: [set, file],
                drives: Drives::new(),
                listed: Vec::new(),
                checks: Vec::new(),
                starts_none: false,
            }
        }

        /// Both games are at [`PLACE`], on the drive [`PLACE_UUID`], which is away.
        fn with_a_location() -> Bench {
            let mut b = Bench::new();
            let games = b.games.clone();
            b.w.on_a_drive(&[&games[0], &games[1]]);
            b
        }

        /// Plug in an exFAT drive with nothing on it, mounted at `folder`.
        fn plug(&mut self, folder: &str, fs_uuid: &str) -> Volume {
            std::fs::create_dir_all(self.root(folder)).unwrap();
            let mount = 100 + self.listed.len() as u64;
            self.drives.mounts.borrow_mut().insert(folder.into(), mount);
            let v = Volume {
                size: DRIVE_BYTES,
                ..volume(&format!("v-{folder}"), fs_uuid, folder)
            };
            self.listed.push(v.clone());
            see(&self.w.collection, &self.listed);
            v
        }

        /// The same with the folder of the location `id` on it, and these sets.
        fn plug_marked(&mut self, folder: &str, uuid: &str, id: &str, sets: &[(&str, String)]) {
            self.plug(folder, uuid);
            let mount = self.drives.mounts.borrow()[folder];
            self.drives.mount(folder, mount, &marker_text(id), sets);
        }

        fn unplug(&mut self, folder: &str) {
            self.drives.mounts.borrow_mut().remove(folder);
            self.listed.retain(|v| v.id != format!("v-{folder}"));
            see(&self.w.collection, &self.listed);
        }

        fn root(&self, folder: &str) -> PathBuf {
            self.drives.dir.path().join(folder)
        }

        fn add(&mut self, folder: &str) -> Result<Added, Status> {
            self.add_with(folder, &|_| Ok(()))
        }

        fn add_with(
            &mut self,
            folder: &str,
            before: &dyn Fn(Step) -> io::Result<()>,
        ) -> Result<Added, Status> {
            let wanted = candidate(&self.listed, Path::new(MEDIA), &format!("v-{folder}"))?;
            let shared = std::sync::Arc::clone(&self.w.collection);
            let (checks, starts_none) = (&mut self.checks, self.starts_none);
            let mut check = |place: &Place, at: Mounted, found: Found| {
                // As the job finds it.
                let c = shared.read().unwrap();
                assert!(c.index().unwrap().places().contains(place));
                assert_eq!(c.presence().at(&place.id).unwrap().mounted(), at);
                assert!(shared.try_job().is_err(), "under the turn of the write");
                if starts_none {
                    return Err(Status::Failed);
                }
                checks.push((place.clone(), at, found));
                Ok(format!("job-{}", checks.len()))
            };
            add_by_steps(
                &shared,
                &self.jobs,
                &self.drives,
                &mut self.w.store,
                &wanted,
                &mut check,
                before,
            )
        }

        fn remove(&mut self, location: &str) -> Result<News, Status> {
            let shared = std::sync::Arc::clone(&self.w.collection);
            remove(
                &shared,
                &self.jobs,
                &mut self.w.store,
                &self.w.art,
                location,
            )
        }

        /// The locations of the index, which memory and the file agree on: (id, UUID).
        fn places(&self) -> Vec<(String, String)> {
            let on_disk = self.w.reread();
            let c = self.w.collection.read().unwrap();
            assert_eq!(c.index().unwrap(), &on_disk, "memory and file differ");
            let places = on_disk.places().iter();
            places.map(|p| (p.id.clone(), p.fs_uuid.clone())).collect()
        }

        fn reach(&self, n: usize) -> Reach {
            let c = self.w.collection.read().unwrap();
            c.reach(c.index().unwrap().get(&self.games[n]).unwrap())
        }

        /// LocationDrives, as (volume, location, state).
        fn rows(&self) -> Vec<(String, String, &'static str)> {
            let c = self.w.collection.read().unwrap();
            let rows = drives(&c, &self.listed, Path::new(MEDIA)).unwrap();
            let row = |r: DriveRow| (r.volume, r.location, r.state.as_str());
            rows.into_iter().map(row).collect()
        }

        /// The marker on the drive at `folder`, if it is one.
        fn marker(&self, folder: &str) -> Option<String> {
            let home = Dir::open(&self.drives.home(folder)).ok()?;
            locations::read_marker(&home).ok()
        }
    }

    /// Every path below `root` with a file's bytes, sorted.
    fn tree(root: &Path) -> Vec<(PathBuf, Option<Vec<u8>>)> {
        let mut out = Vec::new();
        let mut todo = vec![root.to_owned()];
        while let Some(dir) = todo.pop() {
            for e in std::fs::read_dir(dir).unwrap() {
                let path = e.unwrap().path();
                let kind = path.symlink_metadata().unwrap();
                if kind.is_dir() {
                    todo.push(path.clone());
                }
                let bytes = kind.is_file().then(|| std::fs::read(&path).unwrap());
                out.push((path, bytes));
            }
        }
        out.sort();
        out
    }

    fn write_file(path: &Path, text: &str) {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, text).unwrap();
    }

    const STEPS: [Step; 6] = [
        Step::Read,
        Step::MakeFolders,
        Step::WriteMarker,
        Step::Flush,
        Step::OpenAgain,
        Step::Record,
    ];

    /// ADR-048 A42 points 1 and 4: a drive with nothing on it gets the folder and the marker, then
    /// the index the location, which is attached at once; the player's files are as they were.
    #[test]
    fn a_new_drive_becomes_a_location() {
        let mut b = Bench::new();
        b.plug("STICK", OTHER_UUID);
        write_file(&b.root("STICK").join("roms/Game.nes"), "mine");
        write_file(&b.root("STICK").join("RuyaOS/notes.txt"), "mine too");
        assert_eq!(b.rows(), [("v-STICK".into(), String::new(), "free")]);
        let steps = RefCell::new(Vec::new());
        let added = b
            .add_with("STICK", &|step| {
                steps.borrow_mut().push(step);
                Ok(())
            })
            .unwrap();
        assert_eq!(steps.into_inner(), STEPS, "the drive first, the index last");
        assert!(ruya_ids::valid_entry_id(&added.location));
        assert!(added.news.locations && added.news.entries.is_empty());
        assert_eq!(b.places(), [(added.location.clone(), OTHER_UUID.into())]);
        assert_eq!(b.marker("STICK"), Some(added.location.clone()));
        let c = b.w.collection.read().unwrap();
        let listed = c.locations(Ok(0), &Default::default()).unwrap();
        assert_eq!(
            (listed[1].name.as_str(), listed[1].present),
            ("STICK", true)
        );
        assert_eq!(listed[1].size, DRIVE_BYTES);
        drop(c);
        let rel = |p: &Path| p.strip_prefix(b.root("STICK")).unwrap().to_owned();
        let files: Vec<PathBuf> = tree(&b.root("STICK"))
            .iter()
            .filter(|(_, bytes)| bytes.is_some())
            .map(|(p, _)| rel(p))
            .collect();
        let marker = Path::new(HOME).join(MARKER);
        assert_eq!(
            files,
            [marker, "RuyaOS/notes.txt".into(), "roms/Game.nes".into()]
        );
        assert_eq!(
            b.rows(),
            [("v-STICK".into(), added.location.clone(), "added")]
        );
        // The drive comes back, and the service has started again: the look finds it.
        b.unplug("STICK");
        b.w.restart();
        b.plug("STICK", OTHER_UUID);
        assert_eq!(b.rows()[0].2, "free", "not looked at yet");
        assert!(look_at(&b.w.collection, &b.drives)[0].locations);
        assert_eq!(b.rows()[0].2, "added");
    }

    /// A label is text from outside: one that is not fit to show is no name, and a name the index
    /// takes is one the next start takes too (`Bench::places` reads it back).
    #[test]
    fn a_label_that_is_not_fit_to_show_is_no_name() {
        let long = "x".repeat(volume::MAX_LABEL + 1);
        for (label, name) in [
            ("a\u{202e}b", ""),
            ("a\nb", ""),
            ("", ""),
            (long.as_str(), ""),
            ("../\"{", "../\"{"),
        ] {
            let mut b = Bench::new();
            b.plug("STICK", OTHER_UUID);
            b.listed[0].label = label.into();
            b.add("STICK").unwrap();
            assert_eq!(b.places().len(), 1, "{label:?}");
            assert_eq!(b.w.reread().places()[0].name, name, "{label:?}");
        }
    }

    /// Criterion 2: at whatever step the drive fails, the service dies or the drive is pulled, the
    /// index has no location, and the next AddLocation makes one, of the marker's id when that was
    /// written.
    #[test]
    fn a_fault_a_crash_or_a_pull_at_any_step_leaves_nothing_listed() {
        for at in STEPS {
            for how in ["fault", "crash", "pull", "pull, back as another mount"] {
                let mut b = Bench::new();
                b.plug("STICK", OTHER_UUID);
                let shared = std::sync::Arc::clone(&b.w.collection);
                let act = |step: Step| -> io::Result<()> {
                    if step != at {
                        return Ok(());
                    }
                    match how {
                        "fault" => return Err(io::Error::from_raw_os_error(5)),
                        "crash" => panic!("the process dies before {at:?}"),
                        _ => {
                            see(&shared, &[]);
                        }
                    }
                    Ok(())
                };
                if how == "crash" {
                    crashed(|| {
                        let _ = b.add_with("STICK", &act);
                    });
                    b.w.restart();
                } else {
                    assert_eq!(
                        b.add_with("STICK", &act),
                        Err(Status::Failed),
                        "{at:?} {how}"
                    );
                }
                assert!(b.places().is_empty(), "{at:?} {how}");
                let left = b.marker("STICK");
                if at > Step::WriteMarker {
                    assert!(left.is_some(), "{at:?}: the marker is before the index");
                }
                see(&b.w.collection, &b.listed);
                let added = b.add("STICK").unwrap();
                assert_eq!(b.places().len(), 1);
                assert_eq!(left.unwrap_or(added.location.clone()), added.location);
            }
        }
    }

    /// A folder of many short ones is given up when the time is over, or the drive left: at the next
    /// folder, not after the last.
    #[test]
    fn a_listing_is_given_up_between_two_folders() {
        let mut b = Bench::new();
        b.plug("STICK", OTHER_UUID);
        let home = b.drives.home("STICK");
        for system in ["nes", "psx", NEEDS_SYSTEM_DIR] {
            std::fs::create_dir_all(home.join(system)).unwrap();
        }
        let systems = HashSet::from(["nes", "psx"].map(String::from));
        let look = |stop: &dyn Fn() -> bool| {
            let home = Dir::open(&home).unwrap();
            look_through(&home, &systems, &BTreeMap::new(), stop, MAX_LISTED)
        };
        assert_eq!(look(&|| false), Ok(Default::default()));
        let asked = std::cell::Cell::new(0);
        let second = || {
            asked.set(asked.get() + 1);
            asked.get() == 2
        };
        assert!(look(&second).is_err());
        assert_eq!(asked.get(), 2, "nothing is read after it");

        // Pulled as it is read: given up before anything is written.
        let shared = std::sync::Arc::clone(&b.w.collection);
        let pull = |step: Step| {
            if step == Step::Read {
                see(&shared, &[]);
            }
            Ok(())
        };
        assert_eq!(b.add_with("STICK", &pull), Err(Status::Failed));
        assert_eq!(b.marker("STICK"), None);
    }

    /// The same drive mounted again meanwhile, or another one under its name, is another mount: what
    /// was written may be on neither.
    #[test]
    fn another_mount_meanwhile_is_not_added() {
        let mut b = Bench::new();
        b.plug("STICK", OTHER_UUID);
        let wanted = candidate(&b.listed, Path::new(MEDIA), "v-STICK").unwrap();
        let mounts = &b.drives.mounts;
        let swap = |step: Step| {
            if step == Step::OpenAgain {
                mounts.borrow_mut().insert("STICK".into(), 999);
            }
            Ok(())
        };
        let shared = std::sync::Arc::clone(&b.w.collection);
        let (jobs, drives, store) = (&b.jobs, &b.drives, &mut b.w.store);
        let none = &mut |_: &Place, _, _| panic!("nothing to check");
        let added = add_by_steps(&shared, jobs, drives, store, &wanted, none, &swap);
        assert_eq!(added, Err(Status::Failed));
        assert!(b.places().is_empty());
    }

    /// The process dies as the index is written, or its write fails: nothing is listed, and the
    /// marker's id is taken over; when it dies after the write, the location is there.
    #[test]
    fn a_crash_at_the_index_write_leaves_the_marker_to_the_next() {
        let mut b = Bench::new();
        b.plug("STICK", OTHER_UUID);
        b.w.store.index_dies = true;
        crashed(|| {
            let _ = b.add("STICK");
        });
        b.w.restart();
        see(&b.w.collection, &b.listed);
        assert!(b.places().is_empty());
        let marker = b.marker("STICK").unwrap();
        b.w.store.index_fails = true;
        assert_eq!(b.add("STICK"), Err(Status::Failed));
        assert!(b.places().is_empty());
        assert_eq!(b.rows()[0].2, "free");
        b.w.store.index_fails = false;
        b.w.store.index_dies_after = true;
        crashed(|| {
            let _ = b.add("STICK");
        });
        b.w.restart();
        assert_eq!(b.places(), [(marker, OTHER_UUID.into())]);
    }

    /// ADR-048 A42.11: the location is added with what its folder holds, all of which stays as it is, but for a
    /// marker where there was none; the check gets the sets, and each other name with what is wrong with it. What
    /// other systems leave behind is nothing.
    #[test]
    fn a_folder_that_holds_anything_is_added_and_checked() {
        let set = id(0xab);
        let set = set.as_str();
        let big = set.to_uppercase();
        for (path, sets, problems) in [
            (
                format!("nes/{set}/a.nes"),
                vec![format!("nes/{set}")],
                vec![],
            ),
            (
                format!("needs-system/{set}/a.bin"),
                vec![format!("needs-system/{set}")],
                vec![],
            ),
            ("Game.nes".into(), vec![], vec!["unknown-system Game.nes"]),
            (".hidden".into(), vec![], vec!["unknown-system .hidden"]),
            ("roms/a.nes".into(), vec![], vec!["unknown-system roms"]),
            ("NES/x/a".into(), vec![], vec!["unknown-system NES"]),
            (
                format!("nes/.{set}/a.nes"),
                vec![],
                vec!["unfinished-change nes/.SET"],
            ),
            ("nes/a.nes".into(), vec![], vec!["bad-folder nes/a.nes"]),
            ("nes/.x/a".into(), vec![], vec!["bad-folder nes/.x"]),
            (format!("nes/{big}/a"), vec![], vec!["bad-folder nes/BIG"]),
            (".DS_Store".into(), vec![], vec![]),
            ("nes/._x".into(), vec![], vec![]),
            ("nes/Thumbs.db".into(), vec![], vec![]),
        ] {
            for marked in [false, true] {
                let mut b = Bench::new();
                b.plug("STICK", OTHER_UUID);
                let home = b.drives.home("STICK");
                write_file(&home.join(&path), "mine");
                let marker = home.join(MARKER);
                if marked {
                    std::fs::write(&marker, marker_text(PLACE)).unwrap();
                }
                let before = tree(&b.root("STICK"));
                let added = b.add("STICK").unwrap();
                assert_eq!(b.places().len(), 1, "{path}");
                assert!(added.news.locations);
                let mut after = tree(&b.root("STICK"));
                if !marked {
                    after.retain(|(path, _)| *path != marker);
                }
                assert_eq!(after, before, "{path}: only a marker is new");
                if sets.is_empty() && problems.is_empty() {
                    assert_eq!((added.job, b.checks.len()), (Ok(String::new()), 0));
                    continue;
                }
                assert_eq!(added.job, Ok("job-1".into()), "{path}");
                let [(place, at, what)] = b.checks.as_slice() else {
                    panic!("one check: {:?}", b.checks)
                };
                assert_eq!((&place.id, &*at.folder), (&added.location, "STICK"));
                let want: Vec<String> = problems
                    .iter()
                    .map(|p| p.replace("SET", set).replace("BIG", &big))
                    .map(|p| p.replace(' ', " RuyaOS/ROMs/"))
                    .collect();
                let (is, named) = found(what);
                let named: Vec<String> = named.iter().map(|(c, p)| format!("{c} {p}")).collect();
                assert_eq!((is, named), (sets.clone(), want), "{path}");
            }
        }
    }

    /// A check that does not start is told, and the location is there: its news are for everybody.
    #[test]
    fn a_check_that_does_not_start_leaves_the_location() {
        let mut b = Bench::new();
        b.plug_marked("STICK", OTHER_UUID, PLACE, &[("nes", id(7))]);
        b.starts_none = true;
        let added = b.add("STICK").unwrap();
        assert_eq!(added.job, Err(Status::Failed));
        assert!(added.news.locations);
        assert_eq!(b.places().len(), 1);
        b.starts_none = false;
        assert_eq!(b.add("STICK").unwrap().job, Ok("job-1".into()), "again");
    }

    /// At most so many sets are taken from a drive: each folder with more is a problem once, and a known set
    /// after them is still there.
    #[test]
    fn the_sets_of_one_check_are_bounded() {
        let mut b = Bench::new();
        let sets = [
            ("nes", id(7)),
            ("nes", id(8)),
            ("nes", id(9)),
            ("psx", id(10)),
        ];
        b.plug_marked("STICK", OTHER_UUID, PLACE, &sets);
        let systems = HashSet::from(["nes", "psx"].map(String::from));
        let known = BTreeMap::from([("psx".to_owned(), vec![id(10)])]);
        let home = Dir::open(&b.drives.home("STICK")).unwrap();
        let (there, what) = look_through(&home, &systems, &known, &|| false, 2).unwrap();
        assert_eq!(there, HashSet::from([id(10)]));
        assert_eq!(what.sets.len(), 2);
        assert_eq!(found(&what).1, [("too-many-files", "RuyaOS/ROMs/nes")]);
    }

    /// Rule 2: a file or a folder where the console's own is to be makes the folder `failed`: nothing is
    /// written, not even a marker, and what is there is as it was.
    #[test]
    fn a_folder_that_cannot_be_the_consoles_is_left_alone() {
        for (what, file) in [
            ("a file named as a system", "RuyaOS/ROMs/nes".to_owned()),
            ("a file at RuyaOS", "RuyaOS".into()),
            ("a file at ROMs", "RuyaOS/ROMs".into()),
            (
                "a folder at the temporary name",
                format!("RuyaOS/ROMs/{MARKER}.tmp/x"),
            ),
            ("a folder at the marker", format!("RuyaOS/ROMs/{MARKER}/x")),
        ] {
            for marked in [false, true] {
                let mut b = Bench::new();
                b.plug("STICK", OTHER_UUID);
                write_file(&b.root("STICK").join(&file), "mine");
                let marker = b.drives.home("STICK").join(MARKER);
                if marked && b.drives.home("STICK").is_dir() && !marker.exists() {
                    std::fs::write(marker, marker_text(PLACE)).unwrap();
                }
                let before = tree(&b.root("STICK"));
                assert_eq!(b.add("STICK"), Err(Status::Failed), "{what}");
                assert_eq!(tree(&b.root("STICK")), before, "{what}");
                assert!(b.places().is_empty(), "{what}");
            }
        }
    }

    /// An empty folder that no system has is the player's too: it is told and stays.
    #[test]
    fn an_empty_folder_of_the_player_is_told() {
        let mut b = Bench::new();
        b.plug("STICK", OTHER_UUID);
        let photos = b.drives.home("STICK").join("Photos");
        std::fs::create_dir_all(&photos).unwrap();
        b.add("STICK").unwrap();
        assert_eq!(
            found(&b.checks[0].2).1,
            [("unknown-system", "RuyaOS/ROMs/Photos")]
        );
        assert!(photos.is_dir());
    }

    /// Rule 2, the other side: the empty folders of systems and what a marker's write left.
    #[test]
    fn empty_system_folders_and_our_own_leftover_are_empty() {
        let mut b = Bench::new();
        b.plug("STICK", OTHER_UUID);
        let home = b.drives.home("STICK");
        for system in ["nes", "psx", NEEDS_SYSTEM_DIR] {
            std::fs::create_dir_all(home.join(system)).unwrap();
        }
        std::fs::write(home.join(format!("{MARKER}.tmp")), "{\"ver").unwrap();
        let added = b.add("STICK").unwrap();
        assert_eq!(b.marker("STICK"), Some(added.location));
        assert!(!home.join(format!("{MARKER}.tmp")).exists());
    }

    /// Rule 3: a marker that is not one is never written over.
    #[test]
    fn a_broken_marker_is_kept() {
        let big = format!("{}{}", marker_text(PLACE), " ".repeat(5000));
        for text in [
            "",
            "location",
            big.as_str(),
            &marker_text(PLACE).replace('1', "2"),
            &marker_text("../../x"),
            &marker_text(PLACE).replace('}', r#", "more": 1}"#),
        ] {
            let mut b = Bench::new();
            b.plug("STICK", OTHER_UUID);
            write_file(&b.drives.home("STICK").join(MARKER), text);
            let before = tree(&b.root("STICK"));
            assert_eq!(b.add("STICK"), Err(Status::Failed), "{text:.40}");
            assert_eq!(tree(&b.root("STICK")), before, "{text:.40}");
            assert!(b.places().is_empty(), "{text:.40}");
        }
    }

    /// A link at `RuyaOS`, `ROMs`, a system's folder, the marker or its temporary name is not
    /// followed: nothing is written, there or where it points.
    #[cfg(unix)]
    #[test]
    fn a_link_on_the_drive_is_not_followed() {
        use std::os::unix::fs::symlink;
        for (link, target) in [
            ("RuyaOS", "aside"),
            ("RuyaOS/ROMs", "../aside"),
            ("RuyaOS/ROMs/nes", "../../aside"),
            ("RuyaOS/ROMs/ruyaos-location.json", "../../aside/marker"),
            ("RuyaOS/ROMs/ruyaos-location.json.tmp", "../../aside/marker"),
            ("RuyaOS/ROMs/ruyaos-location.json", "nowhere"),
        ] {
            let mut b = Bench::new();
            b.plug("STICK", OTHER_UUID);
            let root = b.root("STICK");
            write_file(&root.join("aside/marker"), &marker_text(PLACE));
            std::fs::create_dir_all(root.join(link).parent().unwrap()).unwrap();
            symlink(target, root.join(link)).unwrap();
            let before = tree(&root);
            assert_eq!(b.add("STICK"), Err(Status::Failed), "{link}");
            assert_eq!(tree(&root), before, "{link}");
            assert!(b.places().is_empty(), "{link}");
        }
    }

    /// Rule 3: a marker of an id the index does not know gives the location that id; the drive is
    /// not written.
    #[test]
    fn a_marker_the_index_does_not_know_is_taken_over() {
        let mut b = Bench::new();
        b.plug_marked("STICK", OTHER_UUID, PLACE, &[]);
        let before = tree(&b.root("STICK"));
        assert_eq!(b.add("STICK").unwrap().location, PLACE);
        assert_eq!(b.places(), [(PLACE.into(), OTHER_UUID.into())]);
        assert_eq!(tree(&b.root("STICK")), before);
    }

    /// Rule 3: this location's own drive is `ok`, nothing written on it or in the index, also when
    /// it is read-only; it is attached, with the sets that are gone told. A set the index does not
    /// know there is checked, and only that one.
    #[test]
    fn the_locations_own_drive_is_ok_and_nothing_is_written() {
        let mut b = Bench::with_a_location();
        let file = ("nes", b.games[1].clone());
        b.plug_marked("STICK", PLACE_UUID, PLACE, &[file]);
        b.drives.read_only.set(true);
        let (before, writes) = (tree(&b.root("STICK")), b.w.store.index_writes);
        let added = b.add("STICK").unwrap();
        assert_eq!(added.location, PLACE);
        assert!(added.news.locations, "it is there now");
        assert_eq!(added.news.entries, changed(&[&b.games[1]]));
        assert_eq!([b.reach(0), b.reach(1)], [Reach::Gone, Reach::Here]);
        let again = b.add("STICK").unwrap();
        assert_eq!(again.news, News::default(), "nothing changed");
        assert_eq!(b.w.store.index_writes, writes);
        assert_eq!(tree(&b.root("STICK")), before);

        let set = b.drives.home("STICK").join("nes").join(id(7));
        std::fs::create_dir(&set).unwrap();
        assert!(b.checks.is_empty(), "there was nothing to check");
        assert_eq!(b.add("STICK").unwrap().job, Ok("job-1".into()));
        std::fs::remove_dir(&set).unwrap();
        // A set of the index in another system's folder is none it knows there.
        let elsewhere = b.drives.home("STICK").join("psx").join(&b.games[1]);
        std::fs::create_dir_all(&elsewhere).unwrap();
        assert_eq!(b.add("STICK").unwrap().job, Ok("job-2".into()));
        let sets = b.checks.iter().map(|c| found(&c.2).0);
        let want = [format!("nes/{}", id(7)), format!("psx/{}", b.games[1])];
        assert_eq!(sets.collect::<Vec<_>>().concat(), want);
        assert_eq!(b.w.store.index_writes, writes, "the check's, not ours");
        assert_eq!(b.reach(1), Reach::Here, "it stays attached");
    }

    /// Rule 3: a copy of the location's drive is a twin while the first one is plugged in, attached
    /// or not looked at yet; without it the location is on the copy, with its sets.
    #[test]
    fn a_copy_is_a_twin_until_the_first_drive_is_gone() {
        for looked in [true, false] {
            let mut b = Bench::with_a_location();
            let sets = [("nes", b.games[1].clone())];
            b.plug_marked("STICK", PLACE_UUID, PLACE, &sets);
            b.plug_marked("COPY", OTHER_UUID, PLACE, &sets);
            if looked {
                look_at(&b.w.collection, &b.drives);
            }
            let before = tree(&b.root("COPY"));
            assert_eq!(b.add("COPY"), Err(Status::Twin), "looked: {looked}");
            assert_eq!(b.places(), [(PLACE.into(), PLACE_UUID.into())]);
            // No drive is opened for the rows, so the copy's marker is not known.
            assert_eq!(b.rows()[1], ("v-COPY".into(), String::new(), "free"));
            b.unplug("STICK");
            let added = b.add("COPY").unwrap();
            assert_eq!(added.location, PLACE);
            assert_eq!(added.news.entries, changed(&[&b.games[1]]));
            assert_eq!(b.places(), [(PLACE.into(), OTHER_UUID.into())]);
            assert_eq!([b.reach(0), b.reach(1)], [Reach::Gone, Reach::Here]);
            assert_eq!(tree(&b.root("COPY")), before);
            let place = b.w.reread().places()[0].clone();
            assert_eq!(place.name, "STICK", "the name it had");
            assert_eq!(place.size, DRIVE_BYTES, "the drive it is on now");
        }
    }

    /// Rule 3: the location's own drive comes back while its copy is read: the copy is a twin then,
    /// though nothing was wrong when the reading began.
    #[test]
    fn the_first_drive_that_comes_back_meanwhile_keeps_the_location() {
        let mut b = Bench::with_a_location();
        b.plug_marked("STICK", PLACE_UUID, PLACE, &[]);
        b.plug_marked("COPY", OTHER_UUID, PLACE, &[]);
        let both = b.listed.clone();
        b.unplug("STICK");
        let shared = std::sync::Arc::clone(&b.w.collection);
        let back = |step: Step| {
            if step == Step::Record {
                see(&shared, &both);
            }
            Ok(())
        };
        assert_eq!(b.add_with("COPY", &back), Err(Status::Twin));
        assert_eq!(b.places(), [(PLACE.into(), PLACE_UUID.into())]);
    }

    /// A byte for byte copy has the UUID too: the rows say so without opening it, and with or
    /// without a marker it is a twin.
    #[test]
    fn a_byte_for_byte_copy_is_a_twin() {
        let mut b = Bench::with_a_location();
        b.plug_marked("STICK", PLACE_UUID, PLACE, &[]);
        look_at(&b.w.collection, &b.drives);
        b.plug_marked("COPY", PLACE_UUID, PLACE, &[]);
        assert_eq!(
            b.rows(),
            [
                ("v-STICK".into(), PLACE.into(), "added"),
                ("v-COPY".into(), String::new(), "twin")
            ]
        );
        assert_eq!(b.add("COPY"), Err(Status::Twin));
        let marker = b.drives.home("COPY").join(MARKER);
        std::fs::remove_file(&marker).unwrap();
        assert_eq!(b.add("COPY"), Err(Status::Twin));
        assert!(!marker.exists());
    }

    /// Rule 4: the player emptied the location's drive: it gets the same marker again, and its games
    /// show as gone, on the mount it was attached on too. A set that is left is checked.
    #[test]
    fn a_wiped_drive_gets_its_marker_again() {
        for attached in [true, false] {
            let mut b = Bench::with_a_location();
            let file = ("nes", b.games[1].clone());
            b.plug_marked("STICK", PLACE_UUID, PLACE, &[file]);
            if attached {
                look_at(&b.w.collection, &b.drives);
            }
            let home = b.drives.home("STICK");
            std::fs::remove_file(home.join(MARKER)).unwrap();
            assert_eq!(b.add("STICK").unwrap().job, Ok("job-1".into()));
            assert_eq!(b.marker("STICK").as_deref(), Some(PLACE));
            assert_eq!(found(&b.checks[0].2).0, [format!("nes/{}", b.games[1])]);
            std::fs::remove_dir_all(b.root("STICK").join("RuyaOS")).unwrap();
            let added = b.add("STICK").unwrap();
            assert_eq!(added.location, PLACE);
            assert_eq!(b.marker("STICK").as_deref(), Some(PLACE));
            assert_eq!([b.reach(0), b.reach(1)], [Reach::Gone, Reach::Gone]);
            // A look that listed the drive before is not newer than this.
            look_at(&b.w.collection, &b.drives);
            assert_eq!(b.reach(1), Reach::Gone);
            assert_eq!(b.places(), [(PLACE.into(), PLACE_UUID.into())]);
        }
    }

    /// The drive of one location with the marker of another, or of one the index does not know: only
    /// the player can say which it is.
    #[test]
    fn a_drive_with_another_locations_marker_is_refused() {
        for other in [id(0x51), id(0x52)] {
            let mut b = Bench::with_a_location();
            b.plug("OTHER", OTHER_UUID);
            write_file(
                &b.drives.home("OTHER").join(MARKER),
                &marker_text(&id(0x51)),
            );
            b.add("OTHER").unwrap();
            b.unplug("OTHER");
            b.plug_marked("STICK", PLACE_UUID, &other, &[]);
            assert_eq!(b.add("STICK"), Err(Status::Failed));
            assert_eq!(b.places().len(), 2);
            assert_eq!(b.marker("STICK"), Some(other.clone()));
            b.remove(PLACE).unwrap();
            assert_eq!(b.add("STICK").unwrap().location, other);
        }
    }

    /// `read-only`: the mount says so, or the first write does; `no-space`: a write does. Nothing is
    /// listed.
    #[test]
    fn a_drive_that_cannot_be_written_is_told_apart() {
        use io::ErrorKind::{ReadOnlyFilesystem, StorageFull};
        for marked in [false, true] {
            let mut b = Bench::new();
            b.plug("STICK", OTHER_UUID);
            if marked {
                write_file(&b.drives.home("STICK").join(MARKER), &marker_text(PLACE));
            }
            b.drives.read_only.set(true);
            let before = tree(&b.root("STICK"));
            assert_eq!(b.add("STICK"), Err(Status::ReadOnly));
            assert_eq!(tree(&b.root("STICK")), before);
            assert!(b.places().is_empty());
        }
        for at in [Step::MakeFolders, Step::WriteMarker, Step::Flush] {
            for (kind, status) in [
                (ReadOnlyFilesystem, Status::ReadOnly),
                (StorageFull, Status::NoSpace),
            ] {
                let mut b = Bench::new();
                b.plug("STICK", OTHER_UUID);
                let fault = |step| if step == at { Err(kind.into()) } else { Ok(()) };
                assert_eq!(b.add_with("STICK", &fault), Err(status), "{at:?}");
                assert!(b.places().is_empty());
            }
        }
    }

    /// `limit-reached` counts every record, there or not; a known location is still `ok`.
    #[test]
    fn the_seventeenth_location_is_refused() {
        let mut b = Bench::new();
        for n in 0..MAX_PLACES {
            let folder = format!("S{n}");
            b.plug(&folder, &format!("U-{n}"));
            b.add(&folder).unwrap();
            if n > 0 {
                b.unplug(&folder);
            }
        }
        b.plug("LAST", OTHER_UUID);
        let before = tree(&b.root("LAST"));
        assert_eq!(b.add("LAST"), Err(Status::LimitReached));
        assert_eq!(tree(&b.root("LAST")), before);
        b.add("S0").unwrap();
        let first = b.places()[0].0.clone();
        b.remove(&first).unwrap();
        b.add("LAST").unwrap();
        assert_eq!(b.places().len(), MAX_PLACES);
    }

    /// `not-found` and `unsupported` by Devices1's record alone, which opens nothing; LocationDrives
    /// has no row for what is not plugged in and mounted.
    #[test]
    fn a_volume_that_can_hold_no_location_is_not_opened() {
        let mut b = Bench::new();
        b.plug("STICK", OTHER_UUID);
        let good = b.listed[0].clone();
        let refused = |b: &mut Bench, v: Volume, status: Status, row: Option<&str>| {
            b.listed = vec![v];
            let rows: Vec<&str> = b.rows().iter().map(|r| r.2).collect();
            assert_eq!(rows, row.into_iter().collect::<Vec<_>>());
            assert_eq!(b.add("STICK"), Err(status), "{:?}", b.listed);
        };
        for fs in ["ext4", "btrfs", "unknown", ""] {
            let v = Volume {
                filesystem: fs.into(),
                ..good.clone()
            };
            refused(&mut b, v, Status::Unsupported, Some("unsupported"));
        }
        for uuid in ["", "a\nb", &"u".repeat(65)] {
            let v = Volume {
                fs_uuid: uuid.into(),
                ..good.clone()
            };
            refused(&mut b, v, Status::Unsupported, Some("unsupported"));
        }
        let internal = Volume {
            removable: false,
            ..good.clone()
        };
        let unmounted = Volume {
            mounted: false,
            ..good.clone()
        };
        let elsewhere = Volume {
            mount_point: "/var/lib/ruyaos/roms".into(),
            ..good.clone()
        };
        for v in [internal, unmounted, elsewhere] {
            refused(&mut b, v, Status::NotFound, None);
        }
        // Devices1's list was newer than what the service follows: the drive has left.
        b.listed = vec![good.clone()];
        see(&b.w.collection, &[]);
        assert_eq!(b.add("STICK"), Err(Status::NotFound));
        assert!(b.drives.opened().is_empty(), "no drive was opened");
        for fs in ["vfat", "exfat", "ntfs"] {
            b.listed[0].filesystem = fs.into();
            assert_eq!(b.rows()[0].2, "free", "{fs}");
        }
        b.listed[0].read_only = true;
        assert_eq!(b.rows()[0].2, "read-only");
        assert!(b.drives.opened().is_empty(), "no drive was opened");
    }

    /// `busy`: a job, another AddLocation or RemoveLocation, or another change of the collection. A
    /// job or a change that began while the drive was written is seen before the index is.
    #[test]
    fn a_running_change_makes_both_busy() {
        let mut b = Bench::with_a_location();
        b.plug("STICK", OTHER_UUID);
        let shared = std::sync::Arc::clone(&b.w.collection);
        {
            let _other = shared.try_placing().unwrap();
            assert_eq!(b.add("STICK"), Err(Status::Busy));
            assert_eq!(b.remove(PLACE), Err(Status::Busy));
        }
        {
            let _change = shared.try_job().unwrap();
            assert_eq!(b.remove(PLACE), Err(Status::Busy));
            assert_eq!(b.add("STICK"), Err(Status::Busy), "at its end");
        }
        // No lock but its own is held while the drive is read and written.
        let free = |_: Step| {
            assert!(shared.try_job().is_ok() && shared.is_unlocked());
            Ok(())
        };
        b.jobs
            .start(
                ROM_IMPORT,
                "p1",
                Goes::to("STICK", crate::index::INTERNAL_LOCATION),
                0,
                0,
            )
            .unwrap();
        assert_eq!(b.add("STICK"), Err(Status::Busy));
        assert_eq!(b.remove(PLACE), Err(Status::Busy));
        assert_eq!(b.places().len(), 1);
        let job = b.jobs.list().unwrap()[0].1["id"].clone();
        b.jobs.finish(<&str>::try_from(&*job).unwrap(), "ok", "", 0);
        assert_eq!(
            b.add_with("STICK", &free).map(|a| a.news.locations),
            Ok(true)
        );
    }

    /// A drive that was plugged in while one of them ran found the drives' lock taken: when it ends, done or
    /// refused, a look is asked for, and finds the lock free.
    #[test]
    fn the_end_of_either_asks_for_a_look() {
        let mut b = Bench::with_a_location();
        b.plug("STICK", OTHER_UUID);
        let (ask, asks) = std::sync::mpsc::channel();
        let ask = std::sync::Mutex::new(ask);
        let shared = std::sync::Arc::downgrade(&b.w.collection);
        b.w.collection.on_look(Box::new(move || {
            let is_free = shared.upgrade().unwrap().try_placing_to_look().is_ok();
            ask.lock().unwrap().send(is_free).unwrap();
        }));
        let pulled = |step| match step {
            Step::Flush => Err(io::ErrorKind::NotConnected.into()),
            _ => Ok(()),
        };
        assert_eq!(b.add_with("STICK", &pulled), Err(Status::Failed));
        assert_eq!(asks.try_iter().collect::<Vec<_>>(), [true], "it failed");
        assert!(b.add("STICK").is_ok());
        assert_eq!(asks.try_iter().collect::<Vec<_>>(), [true], "added");
        assert!(b.remove(PLACE).is_ok());
        assert_eq!(asks.try_iter().collect::<Vec<_>>(), [true], "removed");
        assert_eq!(b.remove(PLACE), Err(Status::NotFound));
        assert_eq!(asks.try_iter().collect::<Vec<_>>(), [true], "refused");
    }

    /// Criterion 3: RemoveLocation takes the record, its entries and their art, in one write, with
    /// the drive there or not, opens no drive and changes no file; an internal game stays.
    #[test]
    fn a_removed_location_leaves_every_file() {
        for plugged in [true, false] {
            let mut b = Bench::new();
            let [inside, on_drive] = b.games.clone();
            b.w.on_a_drive(&[&on_drive]);
            with_art(&b.w, &[&inside, &on_drive]);
            b.plug_marked("STICK", PLACE_UUID, PLACE, &[("nes", on_drive.clone())]);
            look_at(&b.w.collection, &b.drives);
            if !plugged {
                b.unplug("STICK");
            }
            let (before, writes) = (tree(&b.root("STICK")), b.w.store.index_writes);
            b.drives.opened();
            let news = b.remove(PLACE).unwrap();
            assert!(news.locations);
            assert_eq!(news.entries.removed, std::slice::from_ref(&on_drive));
            assert_eq!(b.w.store.index_writes, writes + 1);
            assert!(b.places().is_empty());
            let left: Vec<String> = b.w.reread().all().iter().map(|e| e.id.clone()).collect();
            assert_eq!(left, std::slice::from_ref(&inside));
            assert_eq!(art_files(&b.w).len(), 1);
            assert_eq!(tree(&b.root("STICK")), before);
            assert_eq!(b.rows().len(), usize::from(plugged));
            assert!(b.rows().iter().all(|r| r.2 == "free" && r.1.is_empty()));
            look_at(&b.w.collection, &b.drives);
            assert!(b.drives.opened().is_empty(), "no drive was opened");
            assert_eq!(b.remove(PLACE), Err(Status::NotFound));
            // Its games are there, and the index does not know them: they are checked.
            if plugged {
                assert_eq!(b.add("STICK").unwrap().job, Ok("job-1".into()));
                assert_eq!(found(&b.checks[0].2).0, [format!("nes/{on_drive}")]);
            }
        }
    }

    /// A look that found the drive before the location was removed attaches nothing after it.
    #[test]
    fn a_late_look_does_not_bring_a_removed_location_back() {
        let mut b = Bench::with_a_location();
        b.plug_marked("STICK", PLACE_UUID, PLACE, &[]);
        look_at(&b.w.collection, &b.drives);
        let found = {
            let c = b.w.collection.read().unwrap();
            c.presence().at(PLACE).unwrap().clone()
        };
        b.remove(PLACE).unwrap();
        let news = b.w.collection.change_presence(|p| p.attach(PLACE, found));
        assert_eq!(news, Ok(News::default()));
        let c = b.w.collection.read().unwrap();
        assert!(c.presence().at(PLACE).is_none());
    }

    #[test]
    fn a_removal_that_cannot_be_is_refused() {
        let mut b = Bench::with_a_location();
        for bad in [INTERNAL_LOCATION, "", "../x", &PLACE.to_uppercase()] {
            assert_eq!(b.remove(bad), Err(Status::InvalidArgument), "{bad}");
        }
        assert_eq!(b.remove(&id(9)), Err(Status::NotFound));
        let set = |id: &str| PendingSet {
            dir: "nes".into(),
            id: id.into(),
            from: None,
            location: None,
        };
        let plan = pending_text(&[set(&id(9)), set(&b.games[1])]);
        b.w.store.write_pending(&plan).unwrap();
        assert_eq!(b.remove(PLACE), Err(Status::Busy), "its set is planned");
        b.w.store.write_pending("garbled").unwrap();
        assert_eq!(b.remove(PLACE), Err(Status::Failed), "nobody knows");
        b.w.store
            .write_pending(&pending_text(&[set(&id(9))]))
            .unwrap();
        b.w.store.index_fails = true;
        assert_eq!(b.remove(PLACE), Err(Status::Failed));
        assert_eq!(b.places().len(), 1);
        assert_eq!(b.w.reread().len(), 2);
        b.w.store.index_fails = false;
        assert!(b.remove(PLACE).is_ok());
    }

    /// No fd on the drive outlives a call, whether it added the drive or refused it.
    #[cfg(target_os = "linux")]
    #[test]
    fn no_fd_is_kept_on_a_drive() {
        let mut b = Bench::new();
        b.plug("STICK", OTHER_UUID);
        let root = b.drives.dir.path().canonicalize().unwrap();
        let held = || {
            let fds = std::fs::read_dir("/proc/self/fd").unwrap();
            fds.filter_map(|fd| std::fs::read_link(fd.ok()?.path()).ok())
                .filter(|to| to.starts_with(&root))
                .count()
        };
        write_file(&b.drives.home("STICK").join("nes"), "mine");
        assert_eq!(b.add("STICK"), Err(Status::Failed));
        assert_eq!(held(), 0);
        std::fs::remove_file(b.drives.home("STICK").join("nes")).unwrap();
        write_file(&b.drives.home("STICK").join("x"), "mine");
        b.add("STICK").unwrap();
        assert_eq!(held(), 0);
    }
}
