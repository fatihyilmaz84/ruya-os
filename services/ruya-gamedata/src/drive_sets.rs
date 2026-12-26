//! The changes of the sets on a drive (ADR-048 A42 points 8 and 9, RUY-2236): the folder of one
//! location as a root of whole sets ([`DriveSets`]), what a change does there ([`work`]), and what
//! puts every set the plan names where the index says ([`settle`]). `manage.rs` (Delete) and
//! `set_system.rs` (SetSystem) are the changes; `locations.rs` settles a drive when it is attached.
//!
//! **What is on the drive is the player's.** Only a folder the plan names is ever removed, and only when
//! the index does not place its entry there: `<system>/<entry-id>`, and `<system>/.<entry-id>`, where a
//! Delete puts a set aside. Everything else stays, a folder under an entry's id that no plan names
//! included. A set folder that holds a folder, or more than [`MAX_SET_FOLDER_NAMES`] names, is not
//! removed either: a set holds files alone. No mode or owner is set (the files are ruya-shell's by the
//! mount), no link is followed and no other mount entered.
//!
//! **The drive in hand** is the mount that was attached: its unique id is compared again before every
//! change ([`DriveSets::same`]), and after the flush, which is what says that the work before it is on
//! the drive.
//!
//! **Locks.** All of this runs under `Shared::placing`, which nobody waits for, and with no other
//! lock held: a drive that hangs holds up its own change alone. The plan is written before, under
//! `Shared::job`, and that lock is let go; it is taken again for the index write, and when an
//! import or another change has it then, the change is taken back (`busy`). Such a one keeps the
//! drive's sets in the plan, and changes nothing about where the index places an entry on a drive,
//! which takes `Shared::placing`.
//!
//! **Settling** is the one end of every change on a drive, done, failed or cut short: a set the
//! index places here goes back to its folder (put aside by a Delete, or moved by a SetSystem the
//! index does not know of), a set it does not place here is removed, the file system is flushed,
//! and then the plan drops the set. It can be done again at any step. What it cannot do now stays
//! in the plan for the next look at the drive, and so does what [`SETTLE_TIME`] did not suffice
//! for: those sets are not available meanwhile. The presence is told what was found ([`Work::end`];
//! a look does it at the attach), as the drive can have been listed while the change had a set
//! aside. Not when the index in memory may differ from the file (`Shared::index_is_sure`), and not
//! for an entry the index left out: then nothing is moved or removed.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fs::File;
use std::io;
use std::path::Path;
use std::time::Instant;

use ruya_fs::{Dir, Kind};
use ruya_ids::MAX_SET_FOLDER_NAMES;

use crate::collection::{Placing, Shared, Turn};
use crate::fsio::{CollectionFs, SetFolders, StateStore};
use crate::layout;
use crate::locations::{open_attached, plain, DriveSource, Mounted, SETTLE_TIME};
use crate::pending::{dirs_of, settle_set, Others, PendingSet, Plan};
use crate::status::Status;

/// The console's folder on an attached drive, for one change (module docs).
pub struct DriveSets<'a, S> {
    drives: &'a S,
    at: Mounted,
    home: Dir,
}

impl<'a, S: DriveSource> DriveSets<'a, S> {
    /// `home` is the console's folder on the drive attached as `at`.
    pub(crate) fn new(drives: &'a S, at: Mounted, home: Dir) -> Self {
        DriveSets { drives, at, home }
    }

    /// The console's folder on the drive.
    pub(crate) fn home(&self) -> &Dir {
        &self.home
    }

    /// The drive attached as `at`, opened: `Unavailable` when it is not there, `Failed` when the
    /// console's folder is not on it (each logged).
    fn open(drives: &'a S, at: Mounted) -> Result<Self, Status> {
        let refuse = |status, why: String| {
            eprintln!("ruya-gamedata: nothing is changed on a drive: {why}");
            status
        };
        let drive = open_attached(drives, &at).map_err(|why| refuse(Status::Unavailable, why))?;
        let home = drive
            .home()
            .map_err(|e| refuse(Status::Failed, plain(&e.to_string())))?;
        Ok(DriveSets::new(drives, at, home))
    }

    /// The drive is still the mount that was attached.
    fn same(&self) -> io::Result<()> {
        open_attached(self.drives, &self.at)
            .map(|_| ())
            .map_err(io::Error::other)
    }

    /// What a failure here is to the caller: `Unavailable` when the drive left, else `Failed`.
    fn fault(&self) -> Status {
        match self.same() {
            Ok(()) => Status::Failed,
            Err(_) => Status::Unavailable,
        }
    }

    /// [`Self::same`], and it can be written to: a file system that met a fault of the disk goes
    /// read-only under a mount that stays.
    fn is_writable(&self) -> io::Result<()> {
        let drive = open_attached(self.drives, &self.at).map_err(io::Error::other)?;
        match drive.read_only {
            true => Err(io::ErrorKind::ReadOnlyFilesystem.into()),
            false => Ok(()),
        }
    }

    /// The system folder `dir`; `None` when it is not there.
    fn system(&self, dir: &str) -> io::Result<Option<Dir>> {
        match self.home.walk_on_mount(Path::new(dir)) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
            dir => dir.map(Some),
        }
    }

    /// Whether the folder `<dir>/<name>` is there; an error for anything else at that name.
    fn has(&self, dir: &str, name: &str) -> io::Result<bool> {
        let Some(system) = self.system(dir)? else {
            return Ok(false);
        };
        match system.kind(Path::new(name))? {
            None => Ok(false),
            Some(Kind::Dir) => Ok(true),
            Some(_) => Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "a set's name is no folder",
            )),
        }
    }

    /// Rename the folder `from` to `to`, each a system folder and a name in it, as
    /// `SetFolders::move_set`.
    fn rename(&self, from: (&str, &str), to: (&str, &str)) -> io::Result<()> {
        self.same()?;
        if !self.has(from.0, from.1)? {
            return Err(io::ErrorKind::NotFound.into());
        }
        let source = self.home.walk_on_mount(Path::new(from.0))?;
        let target = self.home.make_dirs_on_mount(Path::new(to.0))?;
        if target.kind(Path::new(to.1))?.is_some() {
            return Err(io::ErrorKind::AlreadyExists.into());
        }
        source.rename(Path::new(from.1), &target, Path::new(to.1))
    }

    /// Put the set a Delete is to remove aside, under its hidden name. A set that is not there is
    /// none to put aside (the player removed it, or an earlier Delete put it aside already); one that
    /// could not be removed later (module docs) is refused and stays.
    pub(crate) fn put_aside(&mut self, s: &PendingSet) -> io::Result<()> {
        self.same()?;
        if !self.has(&s.dir, &s.id)? {
            return Ok(());
        }
        let system = self.home.walk_on_mount(Path::new(&s.dir))?;
        system.is_flat(&s.id, MAX_SET_FOLDER_NAMES)?;
        self.rename((&s.dir, &s.id), (&s.dir, &layout::temp_set_name(&s.id)))
    }
}

impl<S: DriveSource> SetFolders for DriveSets<'_, S> {
    fn remove_set(&mut self, dir: &str, name: &str) -> io::Result<()> {
        self.same()?;
        match self.system(dir)? {
            Some(system) => system.remove_flat(name, MAX_SET_FOLDER_NAMES),
            None => Ok(()),
        }
    }

    fn is_there(&mut self, dir: &str, name: &str) -> io::Result<bool> {
        self.same()?;
        match self.system(dir)? {
            Some(system) => Ok(system.kind(Path::new(name))?.is_some()),
            None => Ok(false),
        }
    }

    fn open_set(&mut self, dir: &str, name: &str) -> io::Result<Dir> {
        self.same()?;
        self.home.walk_on_mount(&Path::new(dir).join(name))
    }

    fn place_set(&mut self, dir: &str, id: &str) -> io::Result<()> {
        self.is_writable()?;
        self.rename((dir, &layout::temp_set_name(id)), (dir, id))
    }

    fn move_set(&mut self, from: &str, to: &str, id: &str) -> io::Result<()> {
        self.rename((from, id), (to, id))
    }

    fn flush_moves(&mut self, dirs: &BTreeSet<&str>) -> io::Result<()> {
        self.same()?;
        self.drives.flush(&self.home, dirs)?;
        self.same()
    }
}

/// The writes of a set that comes to the drive (`relocate.rs`).
impl<S: DriveSource> CollectionFs for DriveSets<'_, S> {
    type Set = Dir;
    type Member = File;

    fn start_set(&mut self, dir: &str, id: &str) -> io::Result<Dir> {
        self.is_writable()?;
        let system = self.home.make_dirs_on_mount(Path::new(dir))?;
        let hidden = layout::temp_set_name(id);
        if system.kind(Path::new(&hidden))?.is_some() {
            return Err(io::ErrorKind::AlreadyExists.into());
        }
        system.make_dirs_on_mount(Path::new(&hidden))
    }

    fn create(&mut self, set: &Dir, name: &str) -> io::Result<File> {
        self.is_writable()?;
        set.create_new(name, layout::FILE_MODE)
    }

    fn finish(&mut self, file: File) -> io::Result<()> {
        file.sync_all()
    }

    fn open_member(&mut self, set: &Dir, name: &str) -> io::Result<File> {
        set.open_file_on_mount(Path::new(name))
    }

    fn reread(&mut self, set: &Dir, name: &str) -> io::Result<File> {
        self.same()?;
        let file = self.open_member(set, name)?;
        ruya_fs::drop_cached(&file)?;
        Ok(file)
    }

    fn close_set(&mut self, set: Dir) -> io::Result<()> {
        set.sync()
    }
}

/// Whether the set folder `set` holds nothing but files of `members` and what other systems leave
/// beside each file or in each folder they show ([`is_litter`]). Anything else is the player's: a save
/// that an emulator on a PC wrote beside the game.
pub(crate) fn holds_only(set: &Dir, members: &[String]) -> io::Result<bool> {
    let held = set.list(Path::new(""), MAX_SET_FOLDER_NAMES, &|| false)?;
    if !held.is_whole() || held.skipped > 0 {
        return Ok(false);
    }
    for name in &held.names {
        let known = members.contains(name) || is_litter(name);
        if !known || set.kind(Path::new(name))? == Some(Kind::Dir) {
            return Ok(false);
        }
    }
    Ok(true)
}

/// A file macOS or Windows makes by itself: nothing of the player's is in it.
pub(crate) fn is_litter(name: &str) -> bool {
    let made = [".DS_Store", "desktop.ini", "Thumbs.db"];
    name.starts_with("._") || made.iter().any(|n| n.eq_ignore_ascii_case(name))
}

/// What a change did on the drives of its sets. No fd on a drive is kept while the change waits for its
/// turn at the index.
pub(crate) struct Work<'a, S> {
    drives: &'a S,
    /// The mounts of the drives that opened, by location.
    on: BTreeMap<String, Mounted>,
    /// Its sets, by location.
    sets: BTreeMap<String, Vec<String>>,
    /// The entries whose set is not as the change wants it, and flushed: `Unavailable` or `Failed`.
    pub(crate) failed: HashMap<String, Status>,
}

/// Do `act` to each of `sets`, which are planned, on the drive of its location, and flush each drive.
pub(crate) fn work<'a, S: DriveSource>(
    shared: &Shared,
    drives: &'a S,
    sets: &[PendingSet],
    act: impl Fn(&mut DriveSets<'a, S>, &PendingSet) -> io::Result<()>,
) -> Work<'a, S> {
    let mut by_place: BTreeMap<String, Vec<&PendingSet>> = BTreeMap::new();
    for s in sets {
        if let Some(place) = &s.location {
            by_place.entry(place.clone()).or_default().push(s);
        }
    }
    let mut work = Work {
        drives,
        on: BTreeMap::new(),
        sets: BTreeMap::new(),
        failed: HashMap::new(),
    };
    for (place, sets) in by_place {
        let ids: Vec<String> = sets.iter().map(|s| s.id.clone()).collect();
        let at = shared
            .read()
            .map(|c| c.presence().at(&place).map(|at| at.mounted()));
        let opened = at
            .and_then(|at| at.ok_or(Status::Unavailable))
            .and_then(|at| DriveSets::open(drives, at));
        match opened {
            Err(status) => work.fail(&ids, status),
            Ok(mut fs) => {
                for s in &sets {
                    if let Err(e) = act(&mut fs, s) {
                        let why = plain(&e.to_string());
                        eprintln!("ruya-gamedata: {}/{} on a drive: {why}", s.dir, s.id);
                        work.fail(std::slice::from_ref(&s.id), fs.fault());
                    }
                }
                if ids.iter().any(|id| !work.failed.contains_key(id)) {
                    if let Err(e) = fs.flush_moves(&dirs_of(sets.iter().copied())) {
                        let why = plain(&e.to_string());
                        eprintln!("ruya-gamedata: a drive is not flushed: {why}");
                        work.fail(&ids, fs.fault());
                    }
                }
                work.on.insert(place.clone(), fs.at);
            }
        }
        work.sets.insert(place, ids);
    }
    work
}

impl<S: DriveSource> Work<'_, S> {
    /// The first reason of an entry stays.
    fn fail(&mut self, ids: &[String], status: Status) {
        for id in ids {
            self.failed.entry(id.clone()).or_insert(status);
        }
    }

    /// Under the changes' lock, before the index names what was done: the sets of a drive that is not
    /// attached as it was, so that left meanwhile, are `Unavailable`.
    pub(crate) fn check_attached(&mut self, shared: &Shared) -> Result<(), Status> {
        let c = shared.read()?;
        let left: Vec<String> = self
            .on
            .iter()
            .filter(|(place, on)| {
                c.presence().at(place).map(|at| at.mounted()).as_ref() != Some(on)
            })
            .flat_map(|(place, _)| self.sets[place].clone())
            .collect();
        self.fail(&left, Status::Unavailable);
        Ok(())
    }

    /// Why the whole change cannot be, when any part of it cannot: `Unavailable` before `Failed`.
    pub(crate) fn worst(&self) -> Option<Status> {
        let failed = || self.failed.values().copied();
        failed()
            .find(|s| *s == Status::Unavailable)
            .or_else(|| failed().next())
    }

    /// The end of the change, whatever became of it: settle its sets on every drive, within
    /// [`SETTLE_TIME`] in all, let go of the drives' lock `placing`, and tell which games are available
    /// now and are not. The look that letting go asks for ([`Placing`]) does the rest.
    pub(crate) fn end(
        self,
        shared: &Shared,
        store: &mut dyn StateStore,
        placing: Option<Placing<'_>>,
    ) {
        let begun = Instant::now();
        let stop = || begun.elapsed() >= SETTLE_TIME;
        let mut news = Vec::new();
        for (place, ids) in &self.sets {
            let at = self.on.get(place).cloned();
            let Some(Ok(mut fs)) = at.map(|at| DriveSets::open(self.drives, at)) else {
                continue;
            };
            let job = || shared.try_job().ok();
            let settled = settle(shared, store, place, &mut fs, Some(ids), &stop, &job);
            news.extend(
                shared.change_presence(|presence| presence.settled(place, &fs.at, &settled)),
            );
        }
        drop(placing);
        news.into_iter().for_each(|news| shared.tell(news));
    }
}

/// What [`settle`] found of the sets it was to settle, by entry id.
#[derive(Debug, Default)]
pub(crate) struct Settled {
    /// Their folder is where the index says.
    pub(crate) there: HashSet<String>,
    /// It is not.
    pub(crate) gone: HashSet<String>,
    /// Some set is still planned, and another try can end it.
    pub(crate) again: bool,
}

/// Whether the plan names a set at `place`.
pub(crate) fn planned_at(store: &dyn StateStore, place: &str) -> bool {
    Plan::read(store, "the drives").is_ok_and(|plan| !plan.at(place).is_empty())
}

/// Put the sets the plan names at `place`, on the drive `fs`, where the index says (module docs): of the
/// entries `only`, or all of them; none is begun once `stop` says so. `job` takes `Shared::job` for the
/// plan's write, once the drive is done; `None` leaves the sets planned, and a look is asked for when
/// whoever has it lets go of it (`collection::Turn`). The caller holds `Shared::placing`
/// and no other lock, and tells the presence.
pub(crate) fn settle<'s, S: DriveSource>(
    shared: &'s Shared,
    store: &mut dyn StateStore,
    place: &str,
    fs: &mut DriveSets<'_, S>,
    only: Option<&[String]>,
    stop: &dyn Fn() -> bool,
    job: &dyn Fn() -> Option<Turn<'s>>,
) -> Settled {
    let mut settled = Settled::default();
    let Ok(plan) = Plan::read(&*store, "the drives") else {
        return settled;
    };
    let mut planned: BTreeMap<String, Vec<PendingSet>> = BTreeMap::new();
    for s in plan.at(place) {
        // A running move's own sets are not what a change left.
        let is_running = shared.is_copied_to(Some(place), &s.id);
        if !is_running && only.is_none_or(|ids| ids.contains(&s.id)) {
            planned.entry(s.id.clone()).or_default().push(s);
        }
    }
    if planned.is_empty() {
        return settled;
    }
    let Some(placed) = placed_at(shared, place, planned.keys()) else {
        eprintln!(
            "ruya-gamedata: the index is not sure or has no such location: the planned sets on a drive stay as they are"
        );
        return settled;
    };
    let mut over: HashSet<&str> = HashSet::new();
    let mut dirs: BTreeSet<&str> = BTreeSet::new();
    let mut late = 0;
    for (id, sets) in &planned {
        let Some(Placed { folder, members }) = placed.get(id) else {
            eprintln!("ruya-gamedata: {id} on a drive: the index left it out; it stays as it is");
            continue;
        };
        if stop() {
            late += 1;
            if folder.is_some() {
                settled.gone.insert(id.clone());
            }
            continue;
        }
        let all: Vec<&PendingSet> = sets.iter().collect();
        let others = Others::Players(members);
        let there = match settle_set(fs, id, &all, folder.as_deref(), others) {
            Ok(there) => {
                over.insert(id);
                dirs.extend(dirs_of(sets));
                dirs.extend(folder.as_deref());
                there
            }
            Err(e) => {
                eprintln!(
                    "ruya-gamedata: {id} on a drive is not settled: {}",
                    plain(&e.to_string())
                );
                settled.again = true;
                // Not known to be gone when it cannot be asked.
                let asked = folder.as_deref().map(|dir| fs.has(dir, id));
                !matches!(asked, Some(Ok(false)))
            }
        };
        if folder.is_some() {
            let known = match there {
                true => &mut settled.there,
                false => &mut settled.gone,
            };
            known.insert(id.clone());
        }
    }
    if late > 0 {
        eprintln!(
            "ruya-gamedata: a drive is slow: {late} planned sets on it wait for the next look"
        );
        settled.again = true;
    }
    if over.is_empty() {
        return settled;
    }
    // Also when nothing was moved now: a try before this one may have ended before its flush.
    let forgotten = match fs.flush_moves(&dirs) {
        Ok(()) => job()
            .or_else(|| shared.job_or_look_later())
            .is_some_and(|_job| {
                let is_over = |s: &PendingSet| s.is_at(place) && over.contains(s.id.as_str());
                Plan::read(&*store, "the drives").is_ok_and(|plan| plan.forget(store, is_over))
            }),
        Err(e) => {
            let why = plain(&e.to_string());
            eprintln!("ruya-gamedata: a drive is not flushed, its sets stay planned: {why}");
            false
        }
    };
    settled.again |= !forgotten;
    if late > 0 && forgotten {
        // At once, and as often as it takes: each time the plan has fewer sets.
        shared.look_again();
    }
    settled
}

/// Where the index has an entry, to one location.
struct Placed {
    /// The system folder it is in at the location; `None`: not there.
    folder: Option<String>,
    /// The names of its files; none when no entry has the id.
    members: Vec<String>,
}

/// Where the index places each of `ids` at `place`, without those it
/// left out; `None` when it cannot be trusted, or does not have the location (any more): what is on the
/// drive is the player's then.
fn placed_at<'i>(
    shared: &Shared,
    place: &str,
    ids: impl Iterator<Item = &'i String>,
) -> Option<HashMap<String, Placed>> {
    let c = shared.read().ok()?;
    let index = c.index().ok()?;
    let is_known = index.places().iter().any(|p| p.id == place);
    if !is_known || !shared.index_is_sure() {
        return None;
    }
    // A left-out record may be of any of them when its own id is broken: then none is removed.
    let kept = index.kept_ids();
    let doubt = kept.iter().any(|id| !ruya_ids::valid_entry_id(id));
    let placed = |id: &String| {
        let entry = index.get(id);
        let here = entry.filter(|e| e.place() == Some(place));
        Placed {
            folder: here.map(|e| layout::folder_of(&e.system).to_owned()),
            members: entry.map_or(Vec::new(), |e| {
                e.members.iter().map(|m| m.name.clone()).collect()
            }),
        }
    };
    Some(
        ids.filter(|id| !kept.contains(*id))
            .map(|id| (id.clone(), placed(id)))
            .filter(|(_, placed)| placed.folder.is_some() || !doubt)
            .collect(),
    )
}

#[cfg(test)]
mod tests {
    use std::panic::{catch_unwind, AssertUnwindSafe};
    use std::path::PathBuf;
    use std::sync::atomic::Ordering;
    use std::sync::{mpsc, Arc, Mutex};
    use std::time::Duration;

    use super::*;
    use crate::locations::tests::{see, Drives, OTHER_UUID};
    use crate::locations::{look, marker_text, run, News, Reach};
    use crate::manage::delete;
    use crate::pending::pending_text;
    use crate::set_system::{set_system, Filed, Reason};
    use crate::testsupport::{
        art_files, crashed, files, id, planted, volume, with_art, write, Files, World, PLACE,
        PLACE2, PLACE_UUID,
    };

    /// A console with a needs-system set of three files (`set`) and a nes file (`one`) at [`PLACE`], on
    /// the drive STICK, with files of the player's beside them.
    struct Bench {
        w: World,
        drives: Drives,
        set: String,
        one: String,
        /// The files of each game.
        games: BTreeMap<String, Files>,
        /// The files on STICK that no change may touch.
        players: Files,
    }

    impl Bench {
        fn new() -> Bench {
            let (w, set, one) = planted();
            let games = [(&set, "needs-system"), (&one, "nes")]
                .map(|(id, dir)| (id.clone(), files(&w.path(&format!("{dir}/{id}")))));
            let mut b = Bench {
                w,
                drives: Drives::new(),
                games: games.into(),
                players: Files::new(),
                set,
                one,
            };
            b.drives.mount("STICK", 7, &marker_text(PLACE), &[]);
            b.put("STICK", "needs-system", &b.set.clone(), &b.set.clone());
            b.put("STICK", "nes", &b.one.clone(), &b.one.clone());
            let players = [
                "roms/Mine.nes".to_owned(),
                "RuyaOS/notes.txt".to_owned(),
                "RuyaOS/ROMs/nes/readme.txt".to_owned(),
                format!("RuyaOS/ROMs/nes/{}/Theirs.nes", id(90)),
                format!("RuyaOS/ROMs/psx/{}/Theirs.cue", id(91)),
                format!("RuyaOS/ROMs/nes/.{}/Theirs.nes", id(92)),
            ];
            for rel in players {
                write(&b.root("STICK").join(&rel), b"the player's");
                b.players.insert(rel, b"the player's".to_vec());
            }
            let marker = files(&b.root("STICK")).remove("RuyaOS/ROMs/ruyaos-location.json");
            b.players.insert(
                "RuyaOS/ROMs/ruyaos-location.json".into(),
                marker.expect("the marker"),
            );
            b.w.on_a_drive(&[&b.set.clone(), &b.one.clone()]);
            b.attach();
            b
        }

        /// The same with `one` at [`PLACE2`], on the drive STICK2.
        fn on_two_drives() -> Bench {
            let mut b = Bench::new();
            let one = b.one.clone();
            b.drives.mount("STICK2", 8, &marker_text(PLACE2), &[]);
            b.put("STICK2", "nes", &one, &one);
            std::fs::remove_dir_all(b.home().join("nes").join(&one)).unwrap();
            b.w.edit_index(|doc| {
                let second =
                    serde_json::json!({"id": PLACE2, "name": "TWO", "fs_uuid": OTHER_UUID});
                doc["locations"].as_array_mut().unwrap().push(second);
                for e in doc["entries"].as_array_mut().unwrap() {
                    if e["id"] == one.as_str() {
                        e["location"] = PLACE2.into();
                    }
                }
            });
            b.attach();
            b
        }

        /// The same with `one` in the internal collection.
        fn one_inside() -> Bench {
            let mut b = Bench::new();
            let one = b.one.clone();
            std::fs::remove_dir_all(b.home().join("nes").join(&one)).unwrap();
            for (name, bytes) in &b.games[&one] {
                write(&b.w.path(&format!("nes/{one}/{name}")), bytes);
            }
            b.w.edit_index(|doc| {
                for e in doc["entries"].as_array_mut().unwrap() {
                    if e["id"] == one.as_str() {
                        e.as_object_mut().unwrap().remove("location");
                    }
                }
            });
            b.attach();
            b
        }

        fn root(&self, drive: &str) -> PathBuf {
            self.drives.dir.path().join(drive)
        }

        /// STICK's folder of the console.
        fn home(&self) -> PathBuf {
            self.drives.home("STICK")
        }

        /// The files of the game `game` in `<dir>/<name>` of `drive`.
        fn put(&self, drive: &str, dir: &str, name: &str, game: &str) {
            for (file, bytes) in &self.games[game] {
                write(
                    &self.drives.home(drive).join(dir).join(name).join(file),
                    bytes,
                );
            }
        }

        /// The drives that are mounted are listed by Devices1, and looked at; whether another look is
        /// due.
        fn attach(&mut self) -> bool {
            self.drives.on_open(|_, _| ());
            see(&self.w.collection, &self.listed());
            self.look()
        }

        /// The drives Devices1 listed last are looked at; whether another look is due.
        fn look(&mut self) -> bool {
            look(&self.w.collection, &self.drives, &mut self.w.store, &|_| ())
        }

        fn listed(&self) -> Vec<crate::volume::Volume> {
            let mounts = self.drives.mounts.borrow();
            let volume = |(folder, uuid)| volume(&format!("v-{folder}"), uuid, folder);
            [("STICK", PLACE_UUID), ("STICK2", OTHER_UUID)]
                .into_iter()
                .filter(|(folder, _)| mounts.contains_key(*folder))
                .map(volume)
                .collect()
        }

        fn delete(&mut self, ids: &[&String]) -> Result<Vec<String>, Status> {
            let ids: Vec<String> = ids.iter().map(|id| (*id).clone()).collect();
            let w = &mut self.w;
            delete(
                &w.collection,
                &mut w.fs,
                &self.drives,
                &mut w.store,
                &w.art,
                &ids,
            )
        }

        fn file(&mut self, ids: &[&String], system: &str) -> Result<Filed, Status> {
            let ids: Vec<String> = ids.iter().map(|id| (*id).clone()).collect();
            let w = &mut self.w;
            let (fs, store) = (&mut w.fs, &mut w.store);
            set_system(&w.collection, &w.art, fs, &self.drives, store, &ids, system)
        }

        fn reach(&self, id: &str) -> Reach {
            let c = self.w.collection.read().unwrap();
            c.reach(c.index().unwrap().get(id).unwrap())
        }

        fn plan(&mut self, sets: &[PendingSet]) {
            self.w.store.write_pending(&pending_text(sets)).unwrap();
        }

        /// STICK holds the player's files, whole, and the games the index has there, whole and each in
        /// its folder, and nothing else; the plan is empty, and memory and file agree. Those games,
        /// as (id, system folder).
        fn agrees(&self, what: &str) -> Vec<(String, String)> {
            let index = self.w.reread();
            let mut want = self.players.clone();
            let mut games = Vec::new();
            for e in index.all().iter().filter(|e| e.place() == Some(PLACE)) {
                let dir = layout::folder_of(&e.system);
                for (name, bytes) in &self.games[&e.id] {
                    want.insert(format!("RuyaOS/ROMs/{dir}/{}/{name}", e.id), bytes.clone());
                }
                games.push((e.id.clone(), dir.to_owned()));
            }
            assert_eq!(files(&self.root("STICK")), want, "{what}");
            for id in self.games.keys() {
                let hidden = |dir: &str| self.home().join(dir).join(format!(".{id}")).exists();
                assert!(!hidden("nes") && !hidden("needs-system"), "{what}");
            }
            assert!(
                self.w.pending().is_empty(),
                "{what}: the plan was not ended"
            );
            let c = self.w.collection.read().unwrap();
            assert_eq!(c.index().unwrap(), &index, "{what}: memory and file differ");
            for (id, _) in &games {
                assert_eq!(c.reach(index.get(id).unwrap()), Reach::Here, "{what}");
            }
            games
        }
    }

    fn set_at(place: &str, dir: &str, id: &str, from: Option<&str>) -> PendingSet {
        PendingSet {
            dir: dir.to_owned(),
            id: id.to_owned(),
            from: from.map(str::to_owned),
            location: Some(place.to_owned()),
        }
    }

    /// The two changes, of both games: a Delete, and a SetSystem to psx.
    #[derive(Debug, Clone, Copy, PartialEq)]
    enum Call {
        Delete,
        File,
    }

    impl Call {
        /// Ask for it for both games of `b`.
        fn ask(self, b: &mut Bench) -> Result<(), Status> {
            let (set, one) = (b.set.clone(), b.one.clone());
            match self {
                Call::Delete => b.delete(&[&set, &one]).map(|_| ()),
                Call::File => b.file(&[&set, &one], "psx").map(|_| ()),
            }
        }

        /// Run it on both games of `b`; whether it did it to them (`false`: `unavailable`).
        fn run(self, b: &mut Bench) -> bool {
            let (set, one) = (b.set.clone(), b.one.clone());
            match self {
                Call::Delete => match b.delete(&[&set, &one]) {
                    Ok(removed) => {
                        assert_eq!(removed, [set, one]);
                        true
                    }
                    Err(status) => {
                        assert_eq!(status, Status::Unavailable);
                        false
                    }
                },
                Call::File => {
                    let done = b.file(&[&set, &one], "psx").unwrap();
                    assert_eq!(done.filed.len() + done.kept.len(), 2);
                    assert!(done.kept.iter().all(|k| k.reason == Reason::Unavailable));
                    !done.filed.is_empty()
                }
            }
        }

        /// The games of STICK before it, or when it is done.
        fn games(self, b: &Bench, done: bool) -> Vec<(String, String)> {
            let at = |dirs: [&str; 2]| {
                let mut games = vec![
                    (b.set.clone(), dirs[0].to_owned()),
                    (b.one.clone(), dirs[1].to_owned()),
                ];
                games.sort();
                games
            };
            match (self, done) {
                (_, false) => at(["needs-system", "nes"]),
                (Call::Delete, true) => Vec::new(),
                (Call::File, true) => at(["psx", "psx"]),
            }
        }
    }

    fn sorted(mut games: Vec<(String, String)>) -> Vec<(String, String)> {
        games.sort();
        games
    }

    /// Point 4: while a drive is opened, which is before each change on it, no lock another call waits
    /// for is held. Both changes do what they say and leave the player's files.
    #[test]
    fn a_change_on_a_drive_holds_no_lock_while_it_works_there() {
        for call in [Call::Delete, Call::File] {
            let mut b = Bench::new();
            with_art(&b.w, &[&b.set, &b.one]);
            let shared = Arc::clone(&b.w.collection);
            b.drives.on_open(move |_, _| {
                assert!(shared.is_unlocked(), "a list waits for the drive");
                assert!(shared.try_job().is_ok(), "an import waits for the drive");
                assert!(shared.try_placing().is_err());
            });
            assert!(call.run(&mut b));
            assert!(b.drives.opens.get() > 4, "it was asked");
            assert_eq!(sorted(b.agrees("done")), call.games(&b, true));
            assert!(art_files(&b.w).is_empty(), "{call:?}");
            assert!(b.w.collection.try_placing().is_ok());
        }
    }

    /// Point 9: the process dies before each step on the drive and at each write of the state. The start
    /// keeps the plan, and the attach puts every game where the index says, whole or gone.
    #[test]
    fn a_change_cut_short_at_any_step_is_whole_after_the_attach() {
        type Kill = Box<dyn Fn(&mut Bench)>;
        for call in [Call::Delete, Call::File] {
            let mut kills: Vec<(String, Kill)> = vec![
                (
                    "plan".into(),
                    Box::new(|b| b.w.store.die_at_next_pending_write(1)),
                ),
                ("index".into(), Box::new(|b| b.w.store.index_dies = true)),
                (
                    "indexed".into(),
                    Box::new(|b| b.w.store.index_dies_after = true),
                ),
                (
                    "ending".into(),
                    Box::new(|b| b.w.store.die_at_next_pending_write(2)),
                ),
            ];
            let mut b = Bench::new();
            b.drives.on_open(|_, _| ());
            assert!(call.run(&mut b));
            for at in 1..=b.drives.opens.get() {
                let kill = move |b: &mut Bench| {
                    b.drives
                        .on_open(move |_, n| assert!(n != at, "the process dies"))
                };
                kills.push((format!("open {at}"), Box::new(kill)));
            }
            let mut ends = [0, 0];
            for (step, kill) in kills {
                let what = format!("{call:?} dies at {step}");
                let mut b = Bench::new();
                kill(&mut b);
                crashed(|| {
                    call.run(&mut b);
                });
                let planned = b.w.pending();
                b.w.restart();
                assert_eq!(b.w.pending(), planned, "{what}: the start keeps the plan");
                assert!(!b.attach(), "{what}");
                let done = b.w.reread().get(&b.one).is_none_or(|e| e.system == "psx");
                assert_eq!(sorted(b.agrees(&what)), call.games(&b, done), "{what}");
                ends[usize::from(done)] += 1;
            }
            assert!(ends[0] > 2 && ends[1] > 2, "{call:?}: {ends:?}");
        }
    }

    /// An import, or another change, that takes the changes' lock while the drive is worked on is not
    /// waited for: the change is `busy`, and every folder is where it was. The plan is ended by a later look.
    #[test]
    fn a_change_overtaken_by_an_import_is_busy_and_goes_back() {
        for call in [Call::Delete, Call::File] {
            let mut b = Bench::new();
            let (set, one) = (b.set.clone(), b.one.clone());
            let before = files(&b.root("STICK"));
            let (end, ended) = mpsc::channel::<()>();
            let (shared, ended) = (Arc::clone(&b.w.collection), Mutex::new(Some(ended)));
            b.drives.on_open(move |_, n| {
                if n == 2 {
                    let shared = Arc::clone(&shared);
                    let ended = ended.lock().unwrap().take().unwrap();
                    let (began, has_begun) = mpsc::channel();
                    std::thread::spawn(move || {
                        let _job = shared.job().unwrap();
                        began.send(()).unwrap();
                        // It lasts until the change has answered, however slow that is, or waits for it:
                        // that one goes on then, and fails the test.
                        let tick = Duration::from_millis(5);
                        while !shared.has_waited.load(Ordering::SeqCst) {
                            if ended.recv_timeout(tick) != Err(mpsc::RecvTimeoutError::Timeout) {
                                break;
                            }
                        }
                    });
                    has_begun.recv().unwrap();
                }
            });
            assert_eq!(call.ask(&mut b), Err(Status::Busy), "{call:?}");
            assert_eq!(files(&b.root("STICK")), before, "{call:?}");
            assert_eq!([&set, &one].map(|id| b.reach(id)), [Reach::Here; 2]);
            assert_eq!(b.w.pending().len(), 2, "the import has the plan");
            end.send(()).unwrap();
            drop(b.w.collection.job().unwrap());
            assert!(!b.look());
            assert_eq!(sorted(b.agrees("later")), call.games(&b, false));
        }
    }

    /// ruya-devices restarts during a change: its list is empty, then has the same mount, and a look lists
    /// the drive while a game is put aside or moved. The game is available again when the change ends, with
    /// no replug, and each change of `available` was told. (A SetSystem keeps the games that were listed as
    /// gone by then.)
    #[test]
    fn a_drive_listed_during_a_change_has_its_games_after_it() {
        for call in [Call::Delete, Call::File] {
            let mut amid = 0;
            for at in 1.. {
                let what = format!("{call:?}, listed again at {at}");
                let mut b = Bench::new();
                let (set, one) = (b.set.clone(), b.one.clone());
                // How often each game's `available` changed, by what was told.
                let flips: Arc<Mutex<BTreeMap<String, usize>>> = Arc::default();
                let count = |flips: &Mutex<BTreeMap<String, usize>>, news: News| {
                    for id in news.entries.changed {
                        *flips.lock().unwrap().entry(id).or_default() += 1;
                    }
                };
                let told = Arc::clone(&flips);
                b.w.collection
                    .on_news(Box::new(move |news| count(&told, news)));
                let (shared, state) = (Arc::clone(&b.w.collection), b.w.state.path().to_owned());
                let (told, listed) = (Arc::clone(&flips), b.listed());
                let was_gone = Arc::new(Mutex::new(None));
                let seen_gone = Arc::clone(&was_gone);
                b.drives.on_open(move |drives, n| {
                    if n != at {
                        return;
                    }
                    count(&told, see(&shared, &[]));
                    count(&told, see(&shared, &listed));
                    let mut store = crate::fsio::StateDir::open(&state).unwrap();
                    look(&shared, drives, &mut store, &|news| count(&told, news));
                    let c = shared.read().unwrap();
                    let gone = c.presence().at(PLACE).unwrap().gone.len();
                    *seen_gone.lock().unwrap() = Some(gone);
                });
                b.w.store.index_fails = call == Call::Delete;
                match call {
                    Call::Delete => assert_eq!(b.delete(&[&set, &one]), Err(Status::Failed)),
                    Call::File => drop(call.run(&mut b)),
                }
                let Some(gone) = *was_gone.lock().unwrap() else {
                    break;
                };
                amid += usize::from(gone > 0);
                assert_eq!(b.agrees(&what).len(), 2, "{what}");
                let flips = flips.lock().unwrap();
                assert!(flips.values().all(|n| n % 2 == 0), "{what}: {flips:?}");
            }
            assert!(amid > 1, "{call:?}: no game was aside");
        }
    }

    /// A drive is plugged in, with a set an earlier change left, while a change of another drive takes longer
    /// than every try of the look: when that change ends, a look is asked for, which settles it.
    #[test]
    fn a_drive_that_came_during_a_change_of_another_is_settled_after_it() {
        for call in [Call::Delete, Call::File] {
            let mut b = Bench::on_two_drives();
            let (set, one) = (b.set.clone(), b.one.clone());
            b.drives.mounts.borrow_mut().remove("STICK");
            b.attach();
            let system = b.home().join("needs-system");
            std::fs::rename(system.join(&set), system.join(format!(".{set}"))).unwrap();
            b.plan(&[set_at(PLACE, "needs-system", &set, None)]);
            let asked = Arc::new(Mutex::new(0));
            let (ask, shared) = (Arc::clone(&asked), Arc::downgrade(&b.w.collection));
            b.w.collection.on_look(Box::new(move || {
                let shared = shared.upgrade().unwrap();
                assert!(
                    shared.try_placing_to_look().is_ok(),
                    "it would find it taken"
                );
                *ask.lock().unwrap() += 1;
            }));
            let (shared, state) = (Arc::clone(&b.w.collection), b.w.state.path().to_owned());
            b.drives.on_open(move |drives, n| {
                if n != 1 {
                    return;
                }
                drives.mounts.borrow_mut().insert("STICK".into(), 7);
                let sticks = [("STICK", PLACE_UUID), ("STICK2", OTHER_UUID)];
                see(
                    &shared,
                    &sticks.map(|(folder, uuid)| volume(&format!("v-{folder}"), uuid, folder)),
                );
                let mut store = crate::fsio::StateDir::open(&state).unwrap();
                for _ in 0..=crate::locations::RETRY_AFTER.len() {
                    assert!(look(&shared, drives, &mut store, &|_| ()));
                }
            });
            match call {
                Call::Delete => assert_eq!(b.delete(&[&one]), Ok(vec![one])),
                Call::File => assert_eq!(b.file(&[&one], "psx").unwrap().filed, [one]),
            }
            assert_eq!(b.reach(&set), Reach::Gone, "{call:?}");
            assert_eq!(*asked.lock().unwrap(), 1, "{call:?}");
            assert!(!b.look());
            assert_eq!(b.agrees("looked at"), [(set, "needs-system".to_owned())]);
            assert_eq!(*asked.lock().unwrap(), 1, "a look asks for no look");
        }
    }

    /// A look lists the drive while a change has a set aside, and that change ends with the set in its place
    /// and nothing planned: the next look does not go by that listing.
    #[test]
    fn a_listing_made_during_a_change_is_in_doubt() {
        let mut b = Bench::new();
        let one = b.one.clone();
        let nes = b.home().join("nes");
        b.plan(&[set_at(PLACE, "nes", &one, None)]);
        std::fs::rename(nes.join(&one), nes.join(format!(".{one}"))).unwrap();
        let shared = Arc::clone(&b.w.collection);
        let placing = shared.try_placing().unwrap();
        see(&shared, &[]);
        assert!(b.attach(), "another look is due");
        assert_eq!(b.reach(&one), Reach::Gone);
        std::fs::rename(nes.join(format!(".{one}")), nes.join(&one)).unwrap();
        b.plan(&[]);
        drop(placing);
        assert!(!b.look());
        b.agrees("listed again");
    }

    /// What was settled counts as done only when it is flushed: with the drive gone before the flush, or
    /// before its answer is known to be this drive's, the plan stays, and the next attach ends it.
    #[test]
    fn a_settling_that_is_not_flushed_keeps_its_plan() {
        let hidden = |b: &Bench| {
            let system = b.home().join("nes");
            std::fs::rename(system.join(&b.one), system.join(format!(".{}", b.one))).unwrap();
            [set_at(PLACE, "nes", &b.one, None)]
        };
        let mut b = Bench::new();
        let sets = hidden(&b);
        b.plan(&sets);
        b.drives.on_open(|_, _| ());
        assert!(!b.look());
        let opens = b.drives.opens.get();
        b.agrees("flushed");
        for at in [opens - 1, opens] {
            let mut b = Bench::new();
            let sets = hidden(&b);
            b.plan(&sets);
            b.drives.on_open(move |drives, n| {
                if n == at {
                    drives.mounts.borrow_mut().remove("STICK");
                }
            });
            assert!(b.look(), "it is tried again");
            assert!(b.home().join("nes").join(&b.one).exists(), "it was settled");
            assert_eq!(b.w.pending(), sets, "not flushed at {at}");
            b.drives.mounts.borrow_mut().insert("STICK".into(), 8);
            assert!(!b.attach());
            b.agrees("flushed later");
        }
    }

    /// A settling that takes too long ends between two sets: the others stay planned and are not available,
    /// and the next look, asked for at once when this one got anywhere, does them.
    #[test]
    fn a_settling_out_of_time_leaves_the_rest_to_the_next_look() {
        for (done, asks) in [(0, 0), (1, 1)] {
            let mut b = Bench::new();
            let sets = [
                set_at(PLACE, "nes", &b.one, None),
                set_at(PLACE, "needs-system", &b.set, None),
            ];
            b.plan(&sets);
            let asked = Arc::new(Mutex::new(0));
            let ask = Arc::clone(&asked);
            b.w.collection
                .on_look(Box::new(move || *ask.lock().unwrap() += 1));
            let at = Mounted {
                folder: "STICK".into(),
                mount: 7,
            };
            let mut fs = DriveSets::open(&b.drives, at).ok().unwrap();
            let left = std::cell::Cell::new(done);
            let stop = || left.replace(left.get().max(1) - 1) == 0;
            let shared = Arc::clone(&b.w.collection);
            let job = || shared.try_job().ok();
            let settled = settle(&shared, &mut b.w.store, PLACE, &mut fs, None, &stop, &job);
            assert!(settled.again);
            assert_eq!((settled.there.len(), settled.gone.len()), (done, 2 - done));
            assert_eq!(b.w.pending().len(), 2 - done);
            assert_eq!(*asked.lock().unwrap(), asks);
            assert!(!b.look());
            b.agrees("the next look");
        }
    }

    /// A drive that is there and does not read now is not away: its planned sets wait, and its games stay.
    /// (Windows has such an error at hand: a file that is held open for one alone.)
    #[cfg(windows)]
    #[test]
    fn a_known_drive_that_does_not_read_stays() {
        use std::os::windows::fs::OpenOptionsExt;
        let mut b = Bench::new();
        let one = b.one.clone();
        b.plan(&[set_at(PLACE, "nes", &one, None)]);
        let marker = b.home().join(crate::locations::MARKER);
        let held = std::fs::OpenOptions::new()
            .read(true)
            .share_mode(0)
            .open(marker)
            .unwrap();
        assert!(b.look(), "it is tried again");
        assert_eq!(b.reach(&one), Reach::Here);
        assert_eq!(b.w.pending().len(), 1);
        drop(held);
        assert!(!b.look());
        b.agrees("read");
    }

    /// What happens to the drive at a step.
    #[derive(Debug, Clone, Copy, PartialEq)]
    enum Pull {
        /// It is gone, and Devices1 says so.
        Told,
        /// It is gone, and nobody knows yet.
        Untold,
        /// Something else is mounted under its name.
        Another,
    }

    /// Points 4 and 9: the drive leaves at each step. The call is done or `unavailable`, nothing is
    /// written to another mount under its name, and when the drive is back every game is whole or gone.
    #[test]
    fn a_drive_pulled_at_any_step_comes_back_whole() {
        for call in [Call::Delete, Call::File] {
            for pull in [Pull::Told, Pull::Untold, Pull::Another] {
                let mut ends = [0, 0];
                for at in 1.. {
                    let what = format!("{call:?}, {pull:?} at {at}");
                    let mut b = Bench::new();
                    let shared = Arc::clone(&b.w.collection);
                    let found: Arc<Mutex<Option<Files>>> = Arc::default();
                    let seen = Arc::clone(&found);
                    b.drives.on_open(move |drives, n| {
                        if n != at {
                            return;
                        }
                        *seen.lock().unwrap() = Some(files(&drives.dir.path().join("STICK")));
                        let mut mounts = drives.mounts.borrow_mut();
                        match pull {
                            Pull::Another => mounts.insert("STICK".into(), 99),
                            _ => mounts.remove("STICK"),
                        };
                        if pull == Pull::Told {
                            see(&shared, &[]);
                        }
                    });
                    let done = call.run(&mut b);
                    let Some(found) = found.lock().unwrap().take() else {
                        assert!(done && at > 4, "{what}");
                        break;
                    };
                    assert_eq!(files(&b.root("STICK")), found, "{what}: it was written to");
                    ends[usize::from(done)] += 1;
                    see(&b.w.collection, &[]);
                    b.drives.mounts.borrow_mut().insert("STICK".into(), 100);
                    assert!(!b.attach(), "{what}");
                    assert_eq!(sorted(b.agrees(&what)), call.games(&b, done), "{what}");
                }
                assert!(ends[0] > 1 && ends[1] > 0, "{call:?}, {pull:?}: {ends:?}");
            }
        }
    }

    /// The drive was plugged in again, and attached, after the last look at it and before the index write:
    /// what was done is not known to be on the drive that is there now, so it does not count.
    #[test]
    fn a_drive_attached_again_before_the_index_write_is_unavailable() {
        for (call, last) in [(Call::Delete, 5), (Call::File, 4)] {
            let mut b = Bench::new();
            let set = b.set.clone();
            let shared = Arc::clone(&b.w.collection);
            b.drives.on_open(move |_, n| {
                if n == last {
                    let again = shared.change_presence(|p| {
                        let mut at = p.at(PLACE).unwrap().clone();
                        at.mount = 8;
                        p.attach(PLACE, at);
                    });
                    assert!(again.is_ok());
                }
            });
            match call {
                Call::Delete => assert_eq!(b.delete(&[&set]), Err(Status::Unavailable)),
                Call::File => {
                    let done = b.file(&[&set], "psx").unwrap();
                    assert!(done.filed.is_empty());
                    assert_eq!(done.kept[0].reason, Reason::Unavailable);
                }
            }
            assert!(b.drives.opens.get() > last, "{call:?}");
            b.drives.mounts.borrow_mut().insert("STICK".into(), 8);
            assert!(!b.attach());
            assert_eq!(sorted(b.agrees("again")), call.games(&b, false));
        }
    }

    /// Point 9: every combination of what is planned, what the index says and which folders are there. A
    /// folder is removed only when the plan names it and the index does not place the entry there; a game
    /// the index has goes to its folder from the one other place the plan names, or nothing moves.
    #[test]
    fn the_attach_settles_every_combination() {
        let places = [
            ("needs-system", ""),
            ("psx", ""),
            ("needs-system", "."),
            ("psx", "."),
        ];
        // The plans of a Delete, of a SetSystem, and of a Delete after a SetSystem that stayed.
        let plans: [&[(&str, Option<&str>)]; 3] = [
            &[("needs-system", None)],
            &[("psx", Some("needs-system"))],
            &[("psx", Some("needs-system")), ("psx", None)],
        ];
        let set = Bench::new().set;
        for (p, plan) in plans.iter().enumerate() {
            let named: Vec<usize> = (0..places.len())
                .filter(|i| {
                    let (dir, dot) = places[*i];
                    plan.iter().any(|(to, from)| match from {
                        Some(from) => dot.is_empty() && (dir == *to || dir == *from),
                        None => dir == *to,
                    })
                })
                .collect();
            // Where the index has the entry: its folder here, nowhere, or under a system at another place.
            let (here, inside) = (Some(PLACE), None);
            for (listed, index) in [
                (Some((0, here)), Some(0)),
                (Some((1, here)), Some(1)),
                (None, None),
                (Some((0, Some(PLACE2))), None),
                (Some((1, Some(PLACE2))), None),
                (Some((0, inside)), None),
            ] {
                let mut b = Bench::new();
                let id = set.clone();
                b.w.edit_index(|doc| {
                    let second =
                        serde_json::json!({"id": PLACE2, "name": "TWO", "fs_uuid": OTHER_UUID});
                    doc["locations"].as_array_mut().unwrap().push(second);
                    let entries = doc["entries"].as_array_mut().unwrap();
                    entries.retain(|e| listed.is_some() || e["id"] != id.as_str());
                    for e in entries.iter_mut().filter(|e| e["id"] == id.as_str()) {
                        let (system, place) = listed.unwrap();
                        e["system"] = ["", "psx"][system].into();
                        match place {
                            Some(place) => e["location"] = place.into(),
                            None => drop(e.as_object_mut().unwrap().remove("location")),
                        }
                    }
                });
                for there in 0..16_usize {
                    let what = format!("plan {p}, index {listed:?}, folders {there:04b}");
                    for (dir, dot) in places {
                        let folder = b.home().join(dir).join(format!("{dot}{set}"));
                        let _ = std::fs::remove_dir_all(folder);
                    }
                    let mut want: HashSet<usize> =
                        (0..4).filter(|i| there & (1 << i) != 0).collect();
                    for i in &want {
                        let (dir, dot) = places[*i];
                        b.put("STICK", dir, &format!("{dot}{set}"), &set);
                    }
                    let mut settled = true;
                    let others: Vec<usize> =
                        named.iter().copied().filter(|i| want.contains(i)).collect();
                    match index {
                        None => want.retain(|i| !named.contains(i)),
                        Some(at) if want.contains(&at) => {}
                        Some(at) => match others[..] {
                            [] => {}
                            [only] => {
                                want.remove(&only);
                                want.insert(at);
                            }
                            _ => settled = false,
                        },
                    }
                    let sets: Vec<PendingSet> = plan
                        .iter()
                        .map(|(dir, from)| set_at(PLACE, dir, &set, *from))
                        .collect();
                    b.plan(&sets);
                    b.drives.mounts.borrow_mut().remove("STICK");
                    b.attach();
                    b.drives.mounts.borrow_mut().insert("STICK".into(), 7);
                    assert_eq!(b.attach(), !settled, "{what}");
                    let now: HashSet<usize> = (0..4)
                        .filter(|i| {
                            let (dir, dot) = places[*i];
                            let folder = b.home().join(dir).join(format!("{dot}{set}"));
                            let is_there = folder.exists();
                            assert!(!is_there || files(&folder) == b.games[&set], "{what}");
                            is_there
                        })
                        .collect();
                    assert_eq!(now, want, "{what}");
                    assert_eq!(b.w.pending().is_empty(), settled, "{what}");
                    if let Some(at) = index {
                        let reach = if want.contains(&at) {
                            Reach::Here
                        } else {
                            Reach::Gone
                        };
                        assert_eq!(b.reach(&set), reach, "{what}");
                    }
                }
            }
        }
    }

    /// Point 6: the plan names an id, and what is under it is another's: with a folder in it, or too much,
    /// nothing of it is removed; what the plan does not name is not even looked at (every bench's
    /// `players`).
    #[test]
    fn a_planned_folder_that_is_no_set_of_ours_stays() {
        let mut b = Bench::new();
        let other = id(77);
        let folder = b.home().join("nes").join(&other);
        write(&folder.join("a.nes"), b"a");
        write(&folder.join("deep/b.nes"), b"b");
        let much = b.home().join("nes").join(id(78));
        for n in 0..=MAX_SET_FOLDER_NAMES {
            write(&much.join(format!("{n}")), b"");
        }
        let before = files(&b.root("STICK"));
        let sets = [other, id(78)].map(|id| set_at(PLACE, "nes", &id, None));
        b.plan(&sets);
        let asked = Arc::new(Mutex::new(0));
        let ask = Arc::clone(&asked);
        b.w.collection
            .on_look(Box::new(move || *ask.lock().unwrap() += 1));
        assert!(b.attach(), "it is tried again");
        assert_eq!(*asked.lock().unwrap(), 0, "and not at once, for ever");
        assert_eq!(files(&b.root("STICK")), before);
        assert_eq!(b.w.pending(), sets);
        assert_eq!(
            b.reach(&b.one),
            Reach::Here,
            "the location is there all the same"
        );
    }

    /// Point 7: with the drive there a set folder that is not there is no reason to keep the entry; a
    /// folder of the console that is missing, something else under its name and an absent drive are.
    #[test]
    fn a_delete_of_a_missing_set_removes_the_entry_only_when_it_is_known_to_be_missing() {
        type Break = fn(&Bench);
        let cases: [(&str, Break, Result<(), Status>); 6] = [
            (
                "the set",
                |b| std::fs::remove_dir_all(b.home().join("nes").join(&b.one)).unwrap(),
                Ok(()),
            ),
            (
                "its system",
                |b| std::fs::remove_dir_all(b.home().join("nes")).unwrap(),
                Ok(()),
            ),
            (
                "a file in its place",
                |b| {
                    let folder = b.home().join("nes").join(&b.one);
                    std::fs::remove_dir_all(&folder).unwrap();
                    std::fs::write(folder, "x").unwrap();
                },
                Err(Status::Failed),
            ),
            (
                "a file for its system",
                |b| {
                    std::fs::remove_dir_all(b.home().join("nes")).unwrap();
                    std::fs::write(b.home().join("nes"), "x").unwrap();
                },
                Err(Status::Failed),
            ),
            (
                "the location's folder",
                |b| std::fs::remove_dir_all(b.home()).unwrap(),
                Err(Status::Failed),
            ),
            (
                "the drive",
                |b| {
                    b.drives.mounts.borrow_mut().remove("STICK");
                },
                Err(Status::Unavailable),
            ),
        ];
        for (what, broken, want) in cases {
            for again in [false, true] {
                let mut b = Bench::new();
                with_art(&b.w, &[&b.one]);
                broken(&b);
                if again && want.is_ok() {
                    // Known to be gone, too: `Reach::Gone`.
                    see(&b.w.collection, &[]);
                    b.attach();
                    assert_eq!(b.reach(&b.one), Reach::Gone, "{what}");
                }
                let one = b.one.clone();
                assert_eq!(b.delete(&[&one]).map(|_| ()), want, "{what}");
                assert_eq!(b.w.reread().get(&one).is_none(), want.is_ok(), "{what}");
                assert_eq!(art_files(&b.w).is_empty(), want.is_ok(), "{what}");
            }
        }
    }

    /// Something of another's under the hidden name, or a folder in the set: `failed`, and all as it was.
    #[test]
    fn a_delete_that_cannot_put_a_set_aside_changes_nothing() {
        for (what, rel) in [("hidden", ".ID/x.nes"), ("deep", "ID/more/x.nes")] {
            let mut b = Bench::new();
            let (set, one) = (b.set.clone(), b.one.clone());
            write(
                &b.home().join("nes").join(rel.replace("ID", &one)),
                b"theirs",
            );
            let before = files(&b.root("STICK"));
            assert_eq!(b.delete(&[&set, &one]), Err(Status::Failed), "{what}");
            assert_eq!(files(&b.root("STICK")), before, "{what}");
            assert!(b.w.pending().is_empty(), "{what}");
            assert_eq!(b.w.reread().len(), 2, "{what}");
        }
    }

    /// Point 2: one call may name games of several places, each changed at its own.
    #[test]
    fn one_call_changes_games_of_two_drives_and_the_console() {
        for make in [Bench::on_two_drives, Bench::one_inside] {
            let mut b = make();
            let (set, one) = (b.set.clone(), b.one.clone());
            assert_eq!([&set, &one].map(|id| b.reach(id)), [Reach::Here; 2]);
            let done = b.file(&[&one, &set], "psx").unwrap();
            assert_eq!(done.filed, [one.clone(), set.clone()]);
            assert_eq!(b.agrees("filed"), [(set.clone(), "psx".to_owned())]);
            assert_eq!(b.delete(&[&one, &set]), Ok(vec![one.clone(), set]));
            assert!(b.agrees("deleted").is_empty());
            assert!(b.w.tree().iter().all(|p| !p.contains(&one)));
            let second = b.drives.home("STICK2");
            assert!(
                !second.exists() || files(&second).len() == 1,
                "the marker alone"
            );
        }
        // The second drive leaves meanwhile: a Delete does nothing at all, a SetSystem files the other.
        for call in [Call::Delete, Call::File] {
            let mut b = Bench::on_two_drives();
            let (set, one) = (b.set.clone(), b.one.clone());
            b.drives.on_open(|drives, n| {
                if n == 2 {
                    drives.mounts.borrow_mut().remove("STICK2");
                }
            });
            match call {
                Call::Delete => {
                    assert_eq!(b.delete(&[&set, &one]), Err(Status::Unavailable));
                    assert_eq!(b.w.reread().len(), 2);
                }
                Call::File => {
                    let done = b.file(&[&set, &one], "psx").unwrap();
                    assert_eq!(done.filed, std::slice::from_ref(&set));
                    assert_eq!(done.kept[0].reason, Reason::Unavailable);
                }
            }
            assert_eq!(b.w.pending().len(), 1, "the one on the drive that left");
            see(&b.w.collection, &b.listed());
            b.drives.mounts.borrow_mut().insert("STICK2".into(), 9);
            assert!(!b.attach());
            b.agrees("back");
            assert_eq!(b.reach(&one), Reach::Here);
        }
    }

    /// Judged again before the index write: an entry that got the same members under the system while the
    /// drive was worked on is its twin now, and the folder goes back.
    #[test]
    fn a_twin_that_came_meanwhile_takes_the_move_back() {
        let mut b = Bench::new();
        let set = b.set.clone();
        let twin = {
            let c = b.w.collection.read().unwrap();
            let entry = c.index().unwrap().get(&set).unwrap();
            let mut twin = entry.filed("psx", c.systems_file()).unwrap();
            twin.id = id(60);
            twin
        };
        let (shared, state) = (Arc::clone(&b.w.collection), b.w.state.path().to_owned());
        b.drives.on_open(move |_, n| {
            if n == 2 {
                let change = crate::index::Change {
                    added: vec![twin.clone()],
                    ..Default::default()
                };
                let mut store = crate::fsio::StateDir::open(&state).unwrap();
                let written = shared.write(change, &mut store);
                assert_eq!(written, crate::collection::IndexWrite::Written);
            }
        });
        let done = b.file(&[&set], "psx").unwrap();
        assert!(done.filed.is_empty());
        let is_twin = |r: &Reason| matches!(r, Reason::Duplicate { twin, .. } if *twin == id(60));
        assert!(is_twin(&done.kept[0].reason), "{done:?}");
        let folder = b.home().join("needs-system").join(&set);
        assert_eq!(files(&folder), b.games[&set]);
        assert!(!b.home().join("psx").join(&set).exists());
        assert!(b.w.pending().is_empty());
    }

    /// The plan's file: without a location it is as it was, and one bad location refuses it whole.
    #[test]
    fn a_plan_with_a_location_is_read_as_written_or_not_at_all() {
        let inside = PendingSet {
            location: None,
            ..set_at(PLACE, "nes", &id(1), None)
        };
        let text = pending_text(std::slice::from_ref(&inside));
        assert!(!text.contains("location"), "{text}");
        let sets = [inside, set_at(PLACE, "psx", &id(2), Some("nes"))];
        let text = pending_text(&sets);
        assert_eq!(crate::pending::parse_pending(&text).unwrap(), sets);
        for bad in ["", "internal", "../x", &PLACE.to_uppercase()] {
            let text = text.replace(PLACE, bad);
            assert!(crate::pending::parse_pending(&text).is_err(), "{bad}");
        }
    }

    /// An index write that did not happen puts everything back. One nobody can tell of, or whose flush failed so
    /// that a power cut may bring the old index back, leaves the drive as it is, whatever looks at it, until the
    /// service has read the file again: then every game is where that index has it.
    #[test]
    fn an_index_that_is_not_written_or_not_known_keeps_the_games() {
        for call in [Call::Delete, Call::File] {
            for (unreadable, lost) in [(true, false), (false, false), (false, true)] {
                let mut b = Bench::new();
                b.w.store.index_fails = true;
                assert_eq!(call.ask(&mut b), Err(Status::Failed));
                b.w.store.index_fails = false;
                assert_eq!(sorted(b.agrees("not written")), call.games(&b, false));

                let old = b.w.store.read_index().unwrap().unwrap();
                (b.w.store.index_flush_fails, b.w.store.index_unreadable) = (true, unreadable);
                assert_eq!(call.ask(&mut b), Err(Status::Failed));
                (b.w.store.index_flush_fails, b.w.store.index_unreadable) = (false, false);
                let left = files(&b.root("STICK"));
                see(&b.w.collection, &[]);
                b.attach();
                assert_eq!(files(&b.root("STICK")), left, "{call:?}: not sure");
                assert_eq!(b.w.pending().len(), 2);
                if lost {
                    b.w.store.write_index(&old).unwrap();
                }
                b.w.restart();
                assert!(!b.attach());
                assert_eq!(sorted(b.agrees("read again")), call.games(&b, !lost));
            }
        }
    }

    /// The folders a change renamed or removed sets in are flushed with the drive, before the index is written
    /// and before the plan drops the sets.
    #[test]
    fn the_folders_of_a_change_are_flushed() {
        for (call, dirs) in [
            (Call::Delete, ["needs-system", "nes"].as_slice()),
            (Call::File, &["needs-system", "nes", "psx"]),
        ] {
            let mut b = Bench::new();
            b.drives.flushed.take();
            assert!(call.run(&mut b));
            assert_eq!(b.drives.flushed.take(), [dirs, dirs], "{call:?}");
        }
    }

    /// An entry the index left out is not known not to be there: nothing planned of it is removed, nor of
    /// any other when a left-out record's own id is broken.
    #[test]
    fn a_left_out_entry_keeps_its_folder() {
        for broken in [false, true] {
            let mut b = Bench::new();
            let one = b.one.clone();
            let text = b.w.store.read_index().unwrap().unwrap();
            let mut doc: serde_json::Value = serde_json::from_str(&text).unwrap();
            for e in doc["entries"].as_array_mut().unwrap() {
                if e["id"] == one.as_str() {
                    match broken {
                        true => e["id"] = "x".into(),
                        false => e["system"] = "no-system".into(),
                    }
                }
            }
            let systems = crate::testsupport::systems();
            let parsed = crate::index::Index::parse(&doc.to_string(), &systems).unwrap();
            assert_eq!(parsed.1.len(), 1);
            let collection = crate::collection::Collection::new(systems, Ok(parsed.0));
            b.w.collection = Arc::new(Shared::new(collection));
            let before = files(&b.root("STICK"));
            b.plan(&[set_at(PLACE, "nes", &one, None)]);
            b.attach();
            assert_eq!(files(&b.root("STICK")), before);
            assert_eq!(b.w.pending().len(), 1);
        }
    }

    /// One change of the drives at a time, and nobody waits for it: a Delete there is `busy`, one of an
    /// internal game is not, and a look attaches the drive and settles it later.
    #[test]
    fn a_change_of_the_drives_at_work_is_busy_and_a_look_comes_back() {
        let mut b = Bench::one_inside();
        let (set, one) = (b.set.clone(), b.one.clone());
        let shared = Arc::clone(&b.w.collection);
        let placing = shared.try_placing().unwrap();
        assert_eq!(b.delete(&[&set]), Err(Status::Busy));
        assert_eq!(b.file(&[&set], "psx"), Err(Status::Busy));
        assert_eq!(b.delete(&[&one]), Ok(vec![one]));
        let from = b.home().join("needs-system").join(&set);
        std::fs::rename(&from, b.home().join("needs-system").join(format!(".{set}"))).unwrap();
        b.plan(&[set_at(PLACE, "needs-system", &set, None)]);
        see(&b.w.collection, &[]);
        assert!(b.attach(), "another look is due");
        assert_eq!(
            b.reach(&set),
            Reach::Gone,
            "its folder is not where the index says"
        );
        drop(placing);
        assert!(!b.attach());
        b.agrees("settled");
        // An import holds the plan: the folder is right at once, the plan is ended by a later look.
        b.plan(&[set_at(PLACE, "needs-system", &set, None)]);
        let job = shared.job().unwrap();
        assert!(b.attach());
        assert_eq!(b.reach(&set), Reach::Here);
        drop(job);
        assert!(!b.attach());
        b.agrees("ended");
    }

    /// How long a look of a test may take.
    const LONG: Duration = Duration::from_secs(20);

    /// The looks of a running service.
    struct Looks<'a> {
        shared: &'a Shared,
        /// One for each look that is over.
        looked: mpsc::Receiver<()>,
        ask: &'a Mutex<(Option<mpsc::Sender<()>>, usize)>,
    }

    impl Looks<'_> {
        /// How often one was asked for.
        fn asks(&self) -> usize {
            self.ask.lock().unwrap().1
        }

        fn wait(&self, times: usize, what: &str) {
            for _ in 0..times {
                self.looked.recv_timeout(LONG).expect(what);
            }
            let more = self.looked.recv_timeout(Duration::from_millis(100));
            assert!(more.is_err(), "one more look: {what}");
        }
    }

    /// `then`, while the thread that looks runs as in the service, with three tries after the first.
    fn while_looking(b: &mut Bench, then: impl FnOnce(&Looks<'_>)) {
        let shared = Arc::clone(&b.w.collection);
        let (ask, asked) = mpsc::channel();
        let (tell, looked) = mpsc::channel();
        let ask = Arc::new(Mutex::new((Some(ask), 0)));
        let to = Arc::clone(&ask);
        shared.on_look(Box::new(move || {
            let mut to = to.lock().unwrap();
            to.1 += 1;
            if let Some(ask) = &to.0 {
                ask.send(()).unwrap();
            }
        }));
        let (drives, w) = (&mut b.drives, &mut b.w);
        std::thread::scope(|threads| {
            // However this ends, the loop ends with its sender.
            let _end = End(&ask);
            let looking = &shared;
            threads.spawn(move || {
                let left = (&mut w.fs as &mut dyn SetFolders, &mut w.store as _);
                let after = [Duration::from_millis(1); 3];
                run(&asked, looking, &*drives, left, &after, &|_| {
                    // The test may be over.
                    let _ = tell.send(());
                });
            });
            then(&Looks {
                shared: &shared,
                looked,
                ask: &ask,
            });
        });
    }

    /// RUY-2279: an import holds `job` for longer than the looks try. Its end asks for one look, which ends the
    /// plan without another attach; the end of one that nothing waited for asks for none.
    #[test]
    fn a_plan_that_waited_for_an_import_is_ended_when_it_ends() {
        let mut b = Bench::new();
        let set = b.set.clone();
        let home = b.home().join("needs-system");
        std::fs::rename(home.join(&set), home.join(format!(".{set}"))).unwrap();
        b.plan(&[set_at(PLACE, "needs-system", &set, None)]);
        while_looking(&mut b, |looks| {
            let import = looks.shared.job().unwrap();
            looks.shared.look_again();
            looks.wait(4, "the looks gave up");
            assert_eq!(looks.asks(), 1);
            drop(import);
            looks.wait(1, "the look that was owed");
            assert_eq!(looks.asks(), 2);
            drop(looks.shared.job().unwrap());
            looks.wait(0, "nothing waited");
            assert_eq!(looks.asks(), 2);
        });
        b.agrees("without another attach");
    }

    /// A planned set of the console that cannot be settled is tried four times, and asks for no look itself: what
    /// a look does with the locks it got owes nobody one.
    #[test]
    fn a_look_that_cannot_settle_the_console_ends_after_its_tries() {
        let mut b = Bench::new();
        let left = PendingSet {
            location: None,
            ..set_at(PLACE, "nes", &id(90), None)
        };
        b.plan(std::slice::from_ref(&left));
        b.w.fs.cleanup_fails = true;
        while_looking(&mut b, |looks| {
            looks.shared.settle_inside_soon();
            looks.wait(4, "one and three tries");
            assert_eq!(looks.asks(), 1);
        });
        assert_eq!(b.w.pending(), [left]);
        b.w.fs.cleanup_fails = false;
        assert!(b.w.collection.take_left_inside(), "for any later look");
        b.w.collection.settle_inside_later();
        let (shared, w) = (Arc::clone(&b.w.collection), &mut b.w);
        crate::pending::settle_left(&shared, &mut w.fs, &mut w.store);
        assert!(b.w.pending().is_empty());
    }

    /// Takes the sender away when it is dropped.
    struct End<'a>(&'a Mutex<(Option<mpsc::Sender<()>>, usize)>);

    impl Drop for End<'_> {
        fn drop(&mut self) {
            self.0.lock().unwrap().0 = None;
        }
    }

    /// Point 5: the start drops the sets of a location the index does not have, and RemoveLocation those
    /// of its own; nothing on the drive is touched. (An index that did not read keeps them all.)
    #[test]
    fn a_location_that_is_no_more_leaves_the_plan() {
        let mut b = Bench::new();
        let mine = set_at(PLACE, "nes", &id(90), None);
        let sets = [set_at(PLACE2, "nes", &id(90), None), mine.clone()];
        b.plan(&sets);
        let mut fs = crate::fsio::CollectionDir::open(b.w.coll.path()).unwrap();
        crate::pending::sweep(&mut fs, &mut b.w.store, None);
        assert_eq!(b.w.pending(), sets);
        b.w.restart();
        assert_eq!(b.w.pending(), [mine]);
        let before = files(&b.root("STICK"));
        let table = ruya_jobs::table::TableFile::new(
            b.w.state.path().join(crate::jobs::JOBS_FILE),
            crate::jobs::JOBS_FORMAT,
        );
        let jobs = crate::jobs::Jobs::load(table, 0);
        let (shared, art) = (Arc::clone(&b.w.collection), Arc::clone(&b.w.art));
        let removed = crate::location_changes::remove(&shared, &jobs, &mut b.w.store, &art, PLACE);
        assert!(removed.is_ok());
        assert!(b.w.pending().is_empty());
        assert_eq!(files(&b.root("STICK")), before);
    }

    /// A look that began before the location was removed touches nothing after it, whatever is planned.
    #[test]
    fn a_late_look_settles_nothing_of_a_removed_location() {
        let mut b = Bench::new();
        let one = b.one.clone();
        b.w.edit_index(|doc| {
            doc["locations"] = serde_json::json!([]);
            doc["entries"] = serde_json::json!([]);
        });
        b.plan(&[set_at(PLACE, "nes", &one, None)]);
        let before = files(&b.root("STICK"));
        let at = Mounted {
            folder: "STICK".into(),
            mount: 7,
        };
        let mut fs = DriveSets::open(&b.drives, at).ok().unwrap();
        let settled = settle(
            &b.w.collection,
            &mut b.w.store,
            PLACE,
            &mut fs,
            None,
            &|| false,
            &|| None,
        );
        assert!(settled.there.is_empty() && settled.gone.is_empty() && !settled.again);
        assert_eq!(files(&b.root("STICK")), before);
        assert_eq!(b.w.pending().len(), 1);
    }

    /// A set half removed when the process died: the rest goes at the attach.
    #[test]
    fn a_set_half_removed_goes_at_the_attach() {
        let mut b = Bench::new();
        let set = b.set.clone();
        b.w.store.index_dies_after = true;
        let died = catch_unwind(AssertUnwindSafe(|| b.delete(&[&set]).is_ok()));
        assert!(died.is_err());
        let hidden = b.home().join("needs-system").join(format!(".{set}"));
        std::fs::remove_file(hidden.join("Disc.cue")).unwrap();
        b.w.restart();
        assert!(!b.attach());
        assert_eq!(b.agrees("removed"), [(b.one.clone(), "nes".to_owned())]);
    }
}
