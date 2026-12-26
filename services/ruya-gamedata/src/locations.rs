//! The locations on drives (ADR-048 A42 points 1, 4 to 7, RUY-2234): which are there now, and how an
//! entry on one is opened. The index keeps which locations exist (`index::Place`: the id, the name, the
//! UUID of the drive's file system) and which entry is at which; whether a drive is there is kept here,
//! in memory alone ([`Presence`], part of the collection), and [`Presence::reach`] is the one place that
//! says whether an entry can be opened: every record, filter and call asks it.
//!
//! **On the drive** a location is the folder [`HOME`], laid out as the internal collection
//! (`layout.rs`), with the marker [`MARKER`]: `{"version": 1, "id": "<32 hex>"}`. A drive is hostile
//! input: it can be changed elsewhere, copied, or pulled at any moment. Nothing on it is ever run.
//!
//! **Attaching** ([`look`], on a thread of its own: a slow drive holds up no call). Devices1's volumes
//! are taken in by [`Presence::see`], at once, on the thread that follows them: a location whose volume
//! is not in them is away. Then each location of the index that is away and whose file system UUID a
//! volume has is looked at: the drive opened and checked (`volume::open_drive`; exFAT, vfat or NTFS), its
//! marker read (a regular file of at most [`MAX_MARKER`] bytes, never through a link) and compared with
//! the location's id, and one bounded listing made of each system folder the index has entries in, for
//! the sets that are gone. A drive with no such UUID is never opened (ADR-020 (6)), so one that was
//! formatted again is not either. Of two drives with one UUID (a byte for byte copy) the first attached
//! keeps the location.
//!
//! Then, before the location counts as there, the sets the plan names at it are put where the index says
//! (`drive_sets::settle`: a Delete or a SetSystem that was cut short). A look that finds the drive still
//! attached does the same for what is still planned. While another change of the drives is at work this
//! waits for a later look, and the location is there all the same, without the sets that are not where
//! the index says. That change may have just these aside, so the later look lists the drive again
//! ([`Attached::in_doubt`]). It is asked for when that change ends (`collection::Placing`), however long
//! that took.
//!
//! **The size** of a location's drive, Devices1's, is kept in the index ([`keep_size`]), so that two drives
//! of one name can be told apart while one is away. AddLocation writes it, and a look that attaches the
//! drive writes it again when it is another one.
//!
//! **Presence** is the unique id of the drive's mount (`STATX_MNT_ID_UNIQUE`, `ruya_fs`), as it was when
//! it was attached. Every open compares it ([`open_attached`]): another drive under the same name, and
//! the same drive mounted again, have another one. Without such ids (before Linux 6.8) no drive is
//! attached; there is no fallback, as the older ids are given out again. An open that finds another
//! mount asks for a new look (`Shared::look_again`), and so does every change of the volumes. A drive
//! that Devices1 lists and that did not open or read is looked at again after [`RETRY_AFTER`], and then
//! not until something asks: a passing fault does not keep a location away, a broken drive is not
//! polled.
//!
//! **What a drive holds is not logged**: a message says which check failed ([`Miss`]), and an error
//! that may carry a name of the drive is escaped and cut ([`plain`]).
//!
//! **No fd stays open** on a drive between calls: each call opens the drive by its name and closes it.

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::MutexGuard;
use std::time::{Duration, Instant};

use serde::Deserialize;

use ruya_fd_door::open::{open_below, Below, Opener, ViewFd, ViewOpener};
use ruya_fs::{Dir, Space};

use crate::changes::ChangedIds;
use crate::collection::{IndexWrite, Shared};
use crate::drive_sets::{self, DriveSets, Settled};
use crate::fsio::{SetFolders, StateStore};
use crate::index::{Change, Entry, Index, Place, PlaceChange};
use crate::layout;
use crate::pending;
use crate::room::Disk;
use crate::status::Status;
use crate::volume::Volume;

/// The console's folder on a drive: the one folder of it the console writes in. The import helper leaves
/// it out of a location's drive.
pub use ruya_ids::LOCATION_HOME as HOME;
/// The marker in it, which says which location it is.
pub const MARKER: &str = "ruyaos-location.json";
/// The largest marker read, in bytes.
pub const MAX_MARKER: u64 = 4096;
/// The most names one listing of a system folder reads. A folder with more is not read whole: its
/// sets count as there, and an open decides.
pub const MAX_LISTED: usize = 100_000;
/// How long the listings of one drive may take; what is not listed by then counts as there.
pub const LIST_TIME: Duration = Duration::from_secs(30);
/// How long settling the planned sets on one drive, or those of one change, may take
/// (`drive_sets::settle`): no set is begun after it. The others stay planned for the next look, and are
/// not available until then.
pub const SETTLE_TIME: Duration = Duration::from_secs(30);

/// When a drive that did not open or read is looked at again, each time after the look before.
pub const RETRY_AFTER: [Duration; 3] = [
    Duration::from_secs(1),
    Duration::from_secs(5),
    Duration::from_secs(30),
];
/// The most characters of an error with a drive's names in it that are logged.
const MAX_TOLD: usize = 256;

/// Whether Scan and Import leave the console's folder out on the drive with this file system UUID: it is
/// a location of this console, so the games there are in the collection already (ADR-048 A42.11). Another
/// drive's is imported from, whatever put it there. Without a readable index nothing is known to be a
/// location, and an import files nothing.
pub(crate) fn is_left_out(shared: &Shared, fs_uuid: &str) -> bool {
    let is_place = |index: &Index| index.place_on(fs_uuid).is_some();
    shared.read().is_ok_and(|c| c.index().is_ok_and(is_place))
}

/// `text`, which may hold names of a drive, as it may be logged: escaped, on one line, and cut.
pub(crate) fn plain(text: &str) -> String {
    text.escape_debug().take(MAX_TOLD).collect()
}

/// Whether an entry can be opened now.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reach {
    /// Yes: in the internal collection, or on a drive that is attached.
    Here,
    /// Its drive is not attached, or the index does not have its location.
    Away,
    /// Its drive is attached, and its folder was not on it.
    Gone,
}

impl Reach {
    /// The records' `available`.
    pub fn is_here(self) -> bool {
        self == Reach::Here
    }
}

/// A volume that may hold a location: importable by its record (`Volume::media_name`) and with a UUID.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Seen {
    /// The Devices1 volume id.
    pub volume: String,
    pub fs_uuid: String,
    /// Its total size (`Volume::size`).
    pub size: u64,
    /// The name of its mount point in the media folder.
    pub folder: String,
}

impl Seen {
    pub fn of(volume: &Volume, media: &Path) -> Option<Seen> {
        if volume.fs_uuid.is_empty() {
            return None;
        }
        Some(Seen {
            volume: volume.id.clone(),
            fs_uuid: volume.fs_uuid.clone(),
            size: volume.size,
            folder: volume.media_name(media)?.to_owned(),
        })
    }
}

/// The mount a location was attached on: what an open finds again, or refuses.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Mounted {
    /// The name of the mount point in the media folder.
    pub folder: String,
    /// The unique id of the mount.
    pub mount: u64,
}

/// A location that is there.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Attached {
    pub seen: Seen,
    pub mount: u64,
    pub read_only: bool,
    /// Its file system, for the room games need there.
    pub disk: Disk,
    /// The entries at the location whose folder was not on the drive.
    pub gone: HashSet<String>,
    /// It was listed while a change of the drives was at work, which may have had a set of `gone` aside
    /// for a moment: the next look lists it again.
    pub in_doubt: bool,
}

impl Attached {
    pub fn mounted(&self) -> Mounted {
        Mounted {
            folder: self.seen.folder.clone(),
            mount: self.mount,
        }
    }
}

/// Which locations are there (module docs).
#[derive(Debug, Default)]
pub struct Presence {
    /// The volumes a location may be on, as Devices1 listed them last.
    seen: Vec<Seen>,
    /// By location id.
    attached: BTreeMap<String, Attached>,
}

impl Presence {
    /// Devices1 lists `volumes` now (none: it is not there): a location whose volume is not among
    /// them, or is mounted elsewhere, is away from now on.
    pub fn see(&mut self, volumes: &[Volume], media: &Path) {
        let seen = volumes.iter().filter_map(|v| Seen::of(v, media));
        self.seen = seen.collect();
        let seen = &self.seen;
        self.attached.retain(|_, at| seen.contains(&at.seen));
    }

    /// Whether Devices1 still listed `seen` when it was asked last.
    pub fn sees(&self, seen: &Seen) -> bool {
        self.seen.contains(seen)
    }

    /// Whether `place` is another drive's than `seen`: attached there or, while it is attached
    /// nowhere, to be looked for there. Such a drive keeps it.
    pub fn is_elsewhere(&self, place: &Place, seen: &Seen) -> bool {
        match self.at(&place.id) {
            Some(at) => at.seen != *seen,
            None => self
                .seen
                .iter()
                .any(|s| s.fs_uuid == place.fs_uuid && s != seen),
        }
    }

    /// Only these locations are there.
    pub(crate) fn keep(&mut self, places: &[Place]) {
        self.attached
            .retain(|id, _| places.iter().any(|p| p.id == *id));
    }

    /// The volumes to look for `place` on: the one it is attached on first, then the others with its
    /// UUID in Devices1's order. A look ends at the first that has it, so a location stays where it
    /// is while that drive is there, and its twin waits.
    fn candidates(&self, place: &Place) -> Vec<Seen> {
        let its = |s: &&Seen| s.fs_uuid == place.fs_uuid;
        let mut candidates: Vec<Seen> = self.seen.iter().filter(its).cloned().collect();
        let on = self.attached.get(&place.id).map(|at| &at.seen);
        candidates.sort_by_key(|s| Some(s) != on);
        candidates
    }

    /// The location `id` is on the drive of `at`; nothing when Devices1 no longer lists that volume
    /// (the look at it took longer than it was there).
    pub fn attach(&mut self, id: &str, at: Attached) {
        if self.sees(&at.seen) {
            self.attached.insert(id.to_owned(), at);
        }
    }

    /// [`Self::attach`] for a look. What it found gone may be older than what is known of the mount
    /// (an AddLocation that listed the drive meanwhile): on the same mount that stays, unless it is in
    /// doubt, but for the sets that were `settled` now.
    fn attach_found(&mut self, id: &str, mut at: Attached, settled: &Settled) {
        let known = self.at(id).filter(|known| known.mount == at.mount);
        if let Some(known) = known.filter(|known| !known.in_doubt) {
            at.gone = known.gone.clone();
            at.in_doubt = false;
        }
        let mounted = at.mounted();
        self.attach(id, at);
        self.settled(id, &mounted, settled);
    }

    /// What was `settled` at the location `id`, on the mount `on`: nothing when that is not the mount it
    /// is attached on.
    pub(crate) fn settled(&mut self, id: &str, on: &Mounted, settled: &Settled) {
        if let Some(at) = self.attached.get_mut(id).filter(|at| at.mounted() == *on) {
            at.gone.retain(|id| !settled.there.contains(id));
            at.gone.extend(settled.gone.iter().cloned());
        }
    }

    /// The location `id` is not on the volume `seen` after all.
    pub fn detach(&mut self, id: &str, seen: &Seen) {
        if self.attached.get(id).is_some_and(|a| a.seen == *seen) {
            self.attached.remove(id);
        }
    }

    /// The location `id`, when it is there.
    pub fn at(&self, id: &str) -> Option<&Attached> {
        self.attached.get(id)
    }

    /// The one answer to whether `e` can be opened now (module docs).
    pub fn reach(&self, e: &Entry) -> Reach {
        match e.place().map(|id| self.at(id)) {
            None => Reach::Here,
            Some(None) => Reach::Away,
            Some(Some(at)) if at.gone.contains(&e.id) => Reach::Gone,
            Some(Some(_)) => Reach::Here,
        }
    }
}

/// What a change of the presence changed ([`Shared::change_presence`]).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct News {
    /// The entries whose `available` changed, as `EntriesChanged`'s `changed`.
    pub entries: ChangedIds,
    /// The `present`, `read_only` or `size` of a location changed: `LocationsChanged`.
    pub locations: bool,
}

/// A drive opened for one call.
pub struct OpenDrive {
    /// The root of its file system.
    pub root: Dir,
    /// The unique id of the mount `root` is on.
    pub mount: u64,
    pub read_only: bool,
    pub disk: Disk,
}

impl OpenDrive {
    /// The console's folder on it, never through a link nor on another mount than the drive's.
    pub(crate) fn home(&self) -> io::Result<Dir> {
        self.root.walk_on_mount(Path::new(HOME))
    }
}

/// Opens the drives of the media folder ([`MediaDrives`]; a folder in tests).
pub trait DriveSource {
    /// The drive mounted at the name `folder`, checked on its handle.
    fn open(&self, folder: &str) -> io::Result<OpenDrive>;

    /// What is free on `drive`.
    fn space(&self, drive: &OpenDrive) -> io::Result<Space> {
        drive.root.space()
    }

    /// Flush everything that was written to the drive ([`flush_drive`]).
    fn flush(&self, root: &Dir, dirs: &BTreeSet<&str>) -> io::Result<()> {
        flush_drive(root, dirs)
    }

    /// Whether the device under the mount of `drive` still answers; the error is why not. A drive that was
    /// pulled keeps its mount until the system takes it away, and an open and a comparison of the mount go on
    /// working from memory meanwhile, while every read fails. Asked through [`open_answering`].
    fn answers(&self, drive: &OpenDrive) -> io::Result<()> {
        marker_answers(drive)
    }
}

/// [`DriveSource::answers`] by one read: the marker of the location, which every attached drive has, read from
/// the device and not from the kernel's memory. ntfs-3g may still answer it from the cache of the disk below it.
fn marker_answers(drive: &OpenDrive) -> io::Result<()> {
    use std::io::Read as _;
    let mut marker = drive.home()?.open_file_on_mount(Path::new(MARKER))?;
    ruya_fs::drop_cached(&marker)?;
    marker.read_exact(&mut [0])
}

/// Everything on the file system of `root`, a folder on a drive, then its folders `dirs` (one that is not
/// there has nothing to flush) and itself. In this order ([`flush_in_order`]): `syncfs` hands every write to the drive, and may
/// leave them in the drive's own write cache (it does on FAT and exFAT, measured); the flush of a folder
/// empties that cache too. So what was renamed before outlasts a pull or a power cut after.
pub(crate) fn flush_drive(root: &Dir, dirs: &BTreeSet<&str>) -> io::Result<()> {
    flush_in_order(dirs, &mut |what| match what {
        Flushed::Everything => root.sync_file_system(),
        Flushed::Folder(dir) => match root.walk_on_mount(Path::new(dir)) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
            dir => dir?.sync(),
        },
        Flushed::Root => root.sync(),
    })
}

/// One flush of [`flush_drive`].
#[derive(Debug, PartialEq, Eq)]
enum Flushed<'d> {
    /// The whole file system (`syncfs`).
    Everything,
    Folder(&'d str),
    Root,
}

/// The order of [`flush_drive`]'s flushes, each made by `flush`; the first that fails ends it.
fn flush_in_order(
    dirs: &BTreeSet<&str>,
    flush: &mut dyn FnMut(Flushed<'_>) -> io::Result<()>,
) -> io::Result<()> {
    flush(Flushed::Everything)?;
    for dir in dirs {
        flush(Flushed::Folder(dir))?;
    }
    flush(Flushed::Root)
}

/// The drives the shell mounted (`volume.rs`).
#[derive(Debug, Clone)]
pub struct MediaDrives {
    /// The shell's media folder.
    pub media: PathBuf,
    /// The internal collection's folder: a drive is never on its device.
    pub collection: PathBuf,
}

impl DriveSource for MediaDrives {
    #[cfg(target_os = "linux")]
    fn open(&self, folder: &str) -> io::Result<OpenDrive> {
        use crate::volume;
        use rustix::fs::{fstatfs, fstatvfs, StatVfsMountFlags};
        let var_dev = volume::device_of(&self.collection)?;
        let root = volume::open_drive(&self.media, folder, var_dev)?;
        #[allow(clippy::unnecessary_cast)] // f_type's type differs by architecture
        let magic = fstatfs(&root)?.f_type as u64;
        if !volume::keeps_locations(magic) {
            let why = "its file system keeps no location";
            return Err(io::Error::new(io::ErrorKind::InvalidInput, why));
        }
        let says = fstatvfs(&root)?;
        Ok(OpenDrive {
            mount: root.unique_mount_id()?,
            read_only: says.f_flag.contains(StatVfsMountFlags::RDONLY),
            disk: Disk {
                block: says.f_frsize,
                largest_file: volume::largest_file(magic),
            },
            root,
        })
    }

    /// The kernel still lists the block device, and the marker is read from it. Neither is enough alone: reads
    /// fail a moment before the device is off the list, and ntfs-3g can answer a read of a device that is gone.
    #[cfg(target_os = "linux")]
    fn answers(&self, drive: &OpenDrive) -> io::Result<()> {
        use crate::volume::{is_listed, BLOCK_DEVICES};
        let dev = rustix::fs::fstat(&drive.root)?.st_dev;
        if !is_listed(Path::new(BLOCK_DEVICES), dev) {
            let why = "its device is gone";
            return Err(io::Error::new(io::ErrorKind::NotFound, why));
        }
        marker_answers(drive)
    }

    #[cfg(not(target_os = "linux"))]
    fn open(&self, folder: &str) -> io::Result<OpenDrive> {
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            format!("{folder}: no drive is opened off Linux"),
        ))
    }
}

/// The drive a location was attached on, opened again: refused when what is mounted under its name
/// now is another mount (module docs).
pub fn open_attached(drives: &impl DriveSource, at: &Mounted) -> Result<OpenDrive, String> {
    let drive = drives
        .open(&at.folder)
        .map_err(|e| format!("the drive does not open: {}", plain(&e.to_string())))?;
    if drive.mount != at.mount {
        return Err("another mount than the one that was attached is there".to_owned());
    }
    Ok(drive)
}

/// [`open_attached`] after something on the drive failed or was not as expected, before that is put down to a
/// set or a file: also refused when the device under the mount does not answer ([`DriveSource::answers`]).
/// It is one small read, so it is asked once for each batch or fault, never for each file.
pub fn open_answering(drives: &impl DriveSource, at: &Mounted) -> Result<OpenDrive, String> {
    let drive = open_attached(drives, at)?;
    let is = drives.answers(&drive);
    is.map_err(|e| format!("its device does not answer: {}", plain(&e.to_string())))?;
    Ok(drive)
}

/// The bytes free on the drive of `at`; `None` (logged) when it cannot be asked.
pub fn free_on(drives: &impl DriveSource, at: &Mounted) -> Option<u64> {
    let free = open_attached(drives, at)
        .and_then(|drive| {
            let space = drives.space(&drive);
            space.map_err(|e| plain(&e.to_string()))
        })
        .map(|space| space.free);
    free.map_err(|why| eprintln!("ruya-gamedata: no free space of a drive is known: {why}"))
        .ok()
}

/// Why no fd of an entry on a drive is handed out.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DriveFault {
    /// The drive that was attached is not there, or has a member (or its folder) no more: `unavailable`.
    Away(String),
    /// A member is there and does not open, or is not what the index says: `failed`.
    Member(String),
}

/// Opens the members of an entry, all of them or none (`collection::ToOpen::open`).
pub trait Doors {
    /// What one opened member is.
    type Fd;
    /// In the internal collection: the files at these paths below it.
    fn inside(&self, paths: &[PathBuf]) -> Result<Vec<Self::Fd>, String>;
    /// On the drive attached as `at`: the files below [`HOME`].
    fn on_drive(&self, at: &Mounted, members: &[Below]) -> Result<Vec<Self::Fd>, DriveFault>;
}

/// The service's doors: its read-only view of the internal collection, and the drives.
pub struct EntryDoors<V, S> {
    pub view: V,
    pub drives: S,
}

impl<V: std::ops::Deref<Target = ViewOpener>, S: DriveSource> Doors for EntryDoors<V, S> {
    type Fd = ViewFd;

    fn inside(&self, paths: &[PathBuf]) -> Result<Vec<ViewFd>, String> {
        self.view.open_all(paths)
    }

    fn on_drive(&self, at: &Mounted, members: &[Below]) -> Result<Vec<ViewFd>, DriveFault> {
        let drive = open_attached(&self.drives, at).map_err(DriveFault::Away)?;
        let fault = |missing: bool, why: String| match missing {
            true => DriveFault::Away(why),
            false => DriveFault::Member(why),
        };
        let home = drive.home().map_err(|e| {
            let why = format!("{HOME}: {}", plain(&e.to_string()));
            fault(e.kind() == io::ErrorKind::NotFound, why)
        })?;
        open_below(&home, members).map_err(|e| fault(e.missing, plain(&e.why)))
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // the marker: version and id
struct MarkerDoc {
    version: u32,
    id: String,
}

/// Why a volume with a location's UUID does not have the location.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Miss {
    /// It did not open or read, which can pass: worth another look.
    Unread(String),
    /// What is on it is not the location.
    NotIt(String),
}

impl Miss {
    /// `e`, of reading `what` on an open drive: what is not there or is not of its form stays so.
    pub(crate) fn of(what: &str, e: &io::Error) -> Miss {
        use io::ErrorKind::{InvalidData, InvalidInput, NotFound, Unsupported};
        let why = format!("{what}: {}", plain(&e.to_string()));
        match e.kind() {
            NotFound | InvalidInput | InvalidData | Unsupported => Miss::NotIt(why),
            _ => Miss::Unread(why),
        }
    }
}

/// The text of the marker of the location `id`.
pub(crate) fn marker_text(id: &str) -> String {
    format!(r#"{{"version": 1, "id": "{id}"}}"#)
}

/// The marker in `home` is that of the location `id`.
fn check_marker(home: &Dir, id: &str) -> Result<(), Miss> {
    match read_marker(home)? {
        named if named == id => Ok(()),
        _ => Err(Miss::NotIt(format!("{MARKER}: it is another location's"))),
    }
}

/// The location id the marker in `home` names.
pub(crate) fn read_marker(home: &Dir) -> Result<String, Miss> {
    let bytes = home
        .read(Path::new(MARKER), MAX_MARKER)
        .map_err(|e| Miss::of(MARKER, &e))?;
    // serde's message can quote the file.
    let why = match serde_json::from_slice::<MarkerDoc>(&bytes) {
        Err(_) => "it is no marker (JSON with a version and an id alone)",
        Ok(doc) if doc.version != 1 => "its version is not 1",
        Ok(doc) if !ruya_ids::valid_entry_id(&doc.id) => "its id is not 32 lowercase hex digits",
        Ok(doc) => return Ok(doc.id),
    };
    Err(Miss::NotIt(format!("{MARKER}: {why}")))
}

/// The entries of `index` at `place`, by their system's folder.
pub(crate) fn sets_at(index: &Index, place: &str) -> BTreeMap<String, Vec<String>> {
    let mut sets: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for e in index.all().iter().filter(|e| e.place() == Some(place)) {
        let folder = layout::folder_of(&e.system).to_owned();
        sets.entry(folder).or_default().push(e.id.clone());
    }
    sets
}

/// Which of `sets` are not in `home`, by one listing of at most `max` names per system folder. What
/// was not read whole (too many, `stop`, a read that failed) counts as there.
fn gone_from(
    home: &Dir,
    sets: BTreeMap<String, Vec<String>>,
    max: usize,
    stop: &dyn Fn() -> bool,
) -> HashSet<String> {
    let mut gone = HashSet::new();
    for (folder, ids) in sets {
        // A listing asks only every so many names, and a drive can have many short ones.
        if stop() {
            eprintln!("ruya-gamedata: a drive was not read whole; its other games count as there");
            break;
        }
        let listed = home
            .walk_on_mount(Path::new(&folder))
            .and_then(|dir| dir.list(Path::new(""), max, stop));
        match listed {
            Ok(listing) if listing.is_whole() => {
                let there: HashSet<String> = listing.names.into_iter().collect();
                gone.extend(ids.into_iter().filter(|id| !there.contains(id)));
            }
            Ok(_) => eprintln!(
                "ruya-gamedata: a drive's {folder}/ was not read whole; its games count as there"
            ),
            Err(e) if e.kind() == io::ErrorKind::NotFound => gone.extend(ids),
            Err(e) => eprintln!(
                "ruya-gamedata: a drive's {folder}/ is not read; its games count as there: {}",
                plain(&e.to_string())
            ),
        }
    }
    gone
}

/// What a look at a volume found.
struct Found<'a> {
    at: Attached,
    settled: Settled,
    /// Held until the location counts as there: no change of its sets runs before that.
    _placing: Option<MutexGuard<'a, ()>>,
}

/// Look for `place` on the volume `seen` (module docs): what to attach, or why it is not there.
fn attach_on<'a>(
    shared: &'a Shared,
    drives: &impl DriveSource,
    store: &mut dyn StateStore,
    place: &Place,
    seen: &Seen,
) -> Result<Found<'a>, Miss> {
    let begun = Instant::now();
    // Devices1 lists it as mounted, so whatever keeps it from opening can pass.
    let drive = drives
        .open(&seen.folder)
        .map_err(|e| Miss::Unread(format!("it does not open: {}", plain(&e.to_string()))))?;
    let before = {
        let c = shared
            .read()
            .map_err(|_| Miss::NotIt("the collection is not read".to_owned()))?;
        c.presence().at(&place.id).cloned()
    };
    let mut found = Found {
        at: Attached {
            seen: seen.clone(),
            mount: drive.mount,
            read_only: drive.read_only,
            disk: drive.disk,
            gone: HashSet::new(),
            in_doubt: false,
        },
        settled: Settled::default(),
        _placing: None,
    };
    let known = before.filter(|at| at.mount == drive.mount);
    let is_known = known.is_some();
    if let Some(at) = known {
        found.at.gone = at.gone;
        found.at.in_doubt = at.in_doubt;
    }
    let planned = drive_sets::planned_at(&*store, &place.id);
    if is_known && !planned && !found.at.in_doubt {
        // The mount it was attached on: nothing on it is looked at again.
        return Ok(found);
    }
    if planned || found.at.in_doubt {
        // Before anything is read, so that no change of its sets runs from the marker to the attach.
        found._placing = shared.try_placing_to_look().ok();
        if found._placing.is_none() {
            found.settled.again = true;
            if is_known {
                return Ok(found);
            }
        }
    }
    let home = drive.home().map_err(|e| Miss::of(HOME, &e));
    let home = home.and_then(|home| check_marker(&home, &place.id).map(|()| home));
    let home = match home {
        Err(Miss::Unread(why)) if is_known => {
            eprintln!("ruya-gamedata: the planned sets on a drive wait: {why}");
            found.settled.again = true;
            return Ok(found);
        }
        home => home?,
    };
    let mut fs = DriveSets::new(drives, found.at.mounted(), home);
    let is_waiting = found.settled.again;
    if planned && !is_waiting {
        let begun = Instant::now();
        let stop = || begun.elapsed() >= SETTLE_TIME;
        let job = || shared.try_job().ok();
        found.settled = drive_sets::settle(shared, store, &place.id, &mut fs, None, &stop, &job);
    }
    if !is_known || found.at.in_doubt {
        found.at.in_doubt = is_waiting;
        // After the settling: what is not where the index says now is gone.
        let sets = shared
            .read()
            .and_then(|c| Ok(sets_at(c.index()?, &place.id)))
            .map_err(|_| Miss::NotIt("the collection is not read".to_owned()))?;
        let there = || shared.read().is_ok_and(|c| c.presence().sees(seen));
        let stop = || begun.elapsed() >= LIST_TIME || !there();
        found.at.gone = gone_from(fs.home(), sets, MAX_LISTED, &stop);
    }
    Ok(found)
}

/// Write the size of the drive `seen` to its location `id` in the index, when that has another one; whether
/// it did. An error, for another look: it was not written, or a change of the collection holds the index, and
/// then a look is asked for when that one ends, however long it took.
fn keep_size(
    shared: &Shared,
    store: &mut dyn StateStore,
    id: &str,
    seen: &Seen,
) -> Result<bool, String> {
    let outdated = || -> Result<Option<Place>, Status> {
        let c = shared.read()?;
        let its = |p: &&Place| p.id == id && p.fs_uuid == seen.fs_uuid;
        let place = c.index()?.places().iter().find(its);
        let is_known = |p: &&Place| seen.size == 0 || p.size == seen.size;
        Ok(place.filter(|p| !is_known(p)).cloned())
    };
    let failed = |status: Status| status.as_str().to_owned();
    if outdated().map_err(failed)?.is_none() {
        return Ok(false);
    }
    // Read again under the turn of the write: the location may be another drive's, or gone.
    let job = shared.job_or_look_later();
    let _job = job.ok_or_else(|| failed(Status::Busy))?;
    let Some(place) = outdated().map_err(failed)? else {
        return Ok(false);
    };
    let place = Place {
        size: seen.size,
        ..place
    };
    let change = Change {
        place: Some(PlaceChange::Put(place)),
        ..Change::default()
    };
    match shared.write(change, store) {
        IndexWrite::Written => Ok(true),
        IndexWrite::NotWritten(why) | IndexWrite::Unknown(why) => Err(why),
    }
}

/// Look at every location of the index on the volumes Devices1 listed last (module docs), and tell
/// `announce` what changed, once for each drive; whether a drive did not open or read, a set the plan
/// in `store` names there is not settled, or its size is not kept, so that another look may do it.
/// Blocking, for as long as a drive takes; no lock another call waits for is held meanwhile.
pub fn look(
    shared: &Shared,
    drives: &impl DriveSource,
    store: &mut dyn StateStore,
    announce: &dyn Fn(News),
) -> bool {
    let mut unread = false;
    let places = match shared.read() {
        Ok(c) => c.index().map(|i| i.places().to_vec()).unwrap_or_default(),
        Err(_) => return false,
    };
    for place in &places {
        let candidates = match shared.read() {
            Ok(c) => c.presence().candidates(place),
            Err(_) => return false,
        };
        for seen in &candidates {
            let found = attach_on(shared, drives, store, place, seen);
            match &found {
                Ok(found) => unread |= found.settled.again,
                Err(miss) => {
                    let volume = plain(&seen.volume);
                    let why = match miss {
                        Miss::Unread(why) => {
                            unread = true;
                            why
                        }
                        Miss::NotIt(why) => why,
                    };
                    eprintln!(
                        "ruya-gamedata: location {} is not on {volume}: {why}",
                        place.id
                    );
                }
            }
            let attached = found.is_ok();
            let is_resized = attached && {
                let kept = keep_size(shared, store, &place.id, seen);
                kept.unwrap_or_else(|why| {
                    eprintln!("ruya-gamedata: the size of a drive is not kept yet: {why}");
                    unread = true;
                    false
                })
            };
            let news = shared.change_presence(|presence| match &found {
                Ok(found) => presence.attach_found(&place.id, found.at.clone(), &found.settled),
                Err(_) => presence.detach(&place.id, seen),
            });
            drop(found);
            if let Ok(mut news) = news {
                news.locations |= is_resized;
                announce(news);
            }
            if attached {
                break;
            }
        }
    }
    unread
}

/// The loop of the thread that looks: once for each time it was asked, however often it was asked
/// while it looked, and after each of the times `retry_after` for as long as a drive that is listed
/// did not open or read, or has a set that is not settled. Each time, what is left in the internal collection
/// `fs` since the index was in doubt goes first (`pending::settle_left`). It ends with the sender.
pub fn run(
    asked: &std::sync::mpsc::Receiver<()>,
    shared: &Shared,
    drives: &impl DriveSource,
    (fs, store): (&mut dyn SetFolders, &mut dyn StateStore),
    retry_after: &[Duration],
    announce: &dyn Fn(News),
) {
    use std::sync::mpsc::RecvTimeoutError::{Disconnected, Timeout};
    let mut waits = retry_after.iter();
    let mut wait: Option<&Duration> = None;
    loop {
        let asked_again = match wait {
            None => asked.recv().map_err(|_| Disconnected),
            Some(wait) => asked.recv_timeout(*wait),
        };
        match asked_again {
            Ok(()) => {
                while asked.try_recv().is_ok() {}
                waits = retry_after.iter();
            }
            Err(Timeout) => {}
            Err(Disconnected) => return,
        }
        let is_left = pending::settle_left(shared, fs, store);
        let unread = look(shared, drives, store, announce);
        wait = if unread || is_left {
            waits.next()
        } else {
            None
        };
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use std::cell::RefCell;
    use std::sync::{mpsc, Arc, Mutex};

    use super::{marker_text as marker, *};
    use crate::changes::MAX_SIGNAL_IDS;
    use crate::collection::Collection;
    use crate::fsio::StateDir;
    use crate::index::tests::{doc_with, entry_json, id, place_json, placed};
    use crate::status::Status;
    use crate::testsupport::{systems, volume, Faulty, MEDIA, PLACE, PLACE_UUID};

    pub(crate) const OTHER_UUID: &str = "D3F0-0001";

    /// The cluster of a drive whose free space a test says.
    pub(crate) const BLOCK: u64 = 4096;
    /// A drive that takes files of any size.
    pub(crate) const DISK: Disk = Disk {
        block: BLOCK,
        largest_file: u64::MAX,
    };

    /// The media folder: a folder of a temporary one for each mounted drive, and its mount's id.
    pub(crate) struct Drives {
        pub(crate) dir: tempfile::TempDir,
        pub(crate) mounts: RefCell<BTreeMap<String, u64>>,
        pub(crate) read_only: std::cell::Cell<bool>,
        /// The folders of the drives nothing can be written to while the others can.
        pub(crate) locked: RefCell<BTreeSet<String>>,
        /// What [`OpenDrive::largest_file`] is.
        pub(crate) largest_file: std::cell::Cell<u64>,
        /// What is free, when a test says so; else what is free where the folders are.
        pub(crate) free: std::cell::Cell<Option<u64>>,
        opened: RefCell<Vec<String>>,
        /// The system folders of each flush, in order ([`DriveSource::flush`]).
        pub(crate) flushed: RefCell<Vec<Vec<String>>>,
        /// A flush reports an error.
        pub(crate) flush_fails: std::cell::Cell<bool>,
        /// The mounts that are still there, and whose device is not.
        pub(crate) dead: RefCell<BTreeSet<u64>>,
        /// How many opens there were since [`Drives::on_open`].
        pub(crate) opens: std::cell::Cell<usize>,
        on_open: RefCell<OnOpen>,
    }

    /// What happens before the n-th open (1: the first) of a drive.
    type OnOpen = Box<dyn Fn(&Drives, usize) + Send>;

    impl Drives {
        pub(crate) fn new() -> Drives {
            Drives {
                dir: tempfile::tempdir().unwrap(),
                mounts: RefCell::default(),
                read_only: Default::default(),
                locked: RefCell::default(),
                largest_file: u64::MAX.into(),
                free: Default::default(),
                opened: RefCell::default(),
                flushed: RefCell::default(),
                flush_fails: Default::default(),
                dead: RefCell::default(),
                opens: Default::default(),
                on_open: RefCell::new(Box::new(|_, _| ())),
            }
        }

        /// From now on `then` runs before each open.
        pub(crate) fn on_open(&self, then: impl Fn(&Drives, usize) + Send + 'static) {
            self.opens.set(0);
            *self.on_open.borrow_mut() = Box::new(then);
        }

        /// Mount a drive at `folder`: a location's home with `marker`, and these set folders in it.
        pub(crate) fn mount(
            &self,
            folder: &str,
            mount: u64,
            marker: &str,
            sets: &[(&str, String)],
        ) {
            let home = self.home(folder);
            std::fs::create_dir_all(&home).unwrap();
            std::fs::write(home.join(MARKER), marker).unwrap();
            for (system, id) in sets {
                std::fs::create_dir_all(home.join(system).join(id)).unwrap();
            }
            self.mounts.borrow_mut().insert(folder.to_owned(), mount);
        }

        pub(crate) fn home(&self, folder: &str) -> PathBuf {
            self.dir.path().join(folder).join(HOME)
        }

        /// The names opened since the last time.
        pub(crate) fn opened(&self) -> Vec<String> {
            self.opened.take()
        }
    }

    impl DriveSource for Drives {
        fn open(&self, folder: &str) -> io::Result<OpenDrive> {
            self.opened.borrow_mut().push(folder.to_owned());
            self.opens.set(self.opens.get() + 1);
            (self.on_open.borrow())(self, self.opens.get());
            let mount = self.mounts.borrow().get(folder).copied();
            Ok(OpenDrive {
                mount: mount.ok_or_else(|| io::Error::from(io::ErrorKind::NotFound))?,
                root: Dir::open(&self.dir.path().join(folder))?,
                read_only: self.read_only.get() || self.locked.borrow().contains(folder),
                disk: Disk {
                    block: BLOCK,
                    largest_file: self.largest_file.get(),
                },
            })
        }

        fn flush(&self, root: &Dir, dirs: &BTreeSet<&str>) -> io::Result<()> {
            let of = dirs.iter().map(|dir| (*dir).to_owned());
            self.flushed.borrow_mut().push(of.collect());
            if self.flush_fails.get() {
                return Err(io::Error::other("cannot flush"));
            }
            flush_drive(root, dirs)
        }

        fn answers(&self, drive: &OpenDrive) -> io::Result<()> {
            match self.dead.borrow().contains(&drive.mount) {
                true => Err(io::Error::other("no such device")),
                false => marker_answers(drive),
            }
        }

        fn space(&self, drive: &OpenDrive) -> io::Result<Space> {
            let told = |free| Space {
                size: u64::MAX,
                free,
                block: BLOCK,
            };
            self.free
                .get()
                .map_or_else(|| drive.root.space(), |free| Ok(told(free)))
        }
    }

    /// A collection with one internal game (1) and the games `on_drive` of [`PLACE`].
    fn shared(on_drive: &[String]) -> Shared {
        let mut entries = vec![entry_json(1, "nes", "Inside", 1)];
        entries.extend(on_drive.iter().map(|e| placed(e, PLACE)));
        let places = [place_json(PLACE, "STICK", PLACE_UUID)];
        let (index, left_out) = Index::parse(&doc_with(&places, &entries), &systems()).unwrap();
        assert!(left_out.is_empty(), "{left_out:?}");
        Shared::new(Collection::new(systems(), Ok(index)))
    }

    fn game() -> Vec<String> {
        vec![entry_json(2, "nes", "On the drive", 1)]
    }

    /// [`game`] on the drive STICK, mount 7, looked at: the location is attached.
    fn attached_stick() -> (Shared, Drives, Mounted) {
        let c = shared(&game());
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
        look_at(&c, &drives);
        let at = c.read().unwrap().presence().at(PLACE).unwrap().mounted();
        (c, drives, at)
    }

    pub(crate) fn see(shared: &Shared, volumes: &[Volume]) -> News {
        shared
            .change_presence(|p| p.see(volumes, Path::new(MEDIA)))
            .unwrap()
    }

    /// One look: every news of it.
    pub(crate) fn look_at(shared: &Shared, drives: &Drives) -> Vec<News> {
        let news = RefCell::new(Vec::new());
        look(shared, drives, &mut no_plan(), &|n| {
            news.borrow_mut().push(n)
        });
        news.into_inner()
    }

    /// A state folder without a plan.
    fn no_plan() -> StateDir {
        // Its handle outlives the folder, and nothing is there to read.
        StateDir::open(tempfile::tempdir().unwrap().path()).unwrap()
    }

    /// The Devices1 volume the location is on.
    fn on(shared: &Shared) -> Option<String> {
        let c = shared.read().unwrap();
        c.presence().at(PLACE).map(|at| at.seen.volume.clone())
    }

    fn reach(shared: &Shared, n: u8) -> Reach {
        let c = shared.read().unwrap();
        c.reach(c.index().unwrap().get(&id(n)).unwrap())
    }

    /// RUY-2329: the size Devices1 has for a drive is kept in the index when the drive is attached and has
    /// another one, told once, and stays while it is away. An import that holds the collection for longer
    /// than a look tries asks for a look when it ends, which writes it. A drive of a size nobody knows keeps
    /// the known one.
    #[test]
    fn the_size_of_a_drive_is_kept_when_it_comes() {
        let c = shared(&game());
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        let state = tempfile::tempdir().unwrap();
        let mut store = StateDir::open(state.path()).unwrap();
        let mut look = || {
            let news = RefCell::new(Vec::new());
            let again = look(&c, &drives, &mut store, &|n| news.borrow_mut().push(n));
            (again, news.into_inner().iter().any(|n| n.locations))
        };
        let sized = |size| Volume {
            size,
            ..volume("sdb1", PLACE_UUID, "STICK")
        };
        let size = || {
            let c = c.read().unwrap();
            let listed = c.locations(Ok(0), &Default::default()).unwrap();
            (listed[1].size, listed[1].present)
        };
        let asked = Arc::new(Mutex::new(0));
        let ask = Arc::clone(&asked);
        c.on_look(Box::new(move || *ask.lock().unwrap() += 1));
        see(&c, &[sized(64_000_000_000)]);
        let import = c.job().unwrap();
        assert_eq!(look(), (true, true), "attached, and to be looked at again");
        for _ in RETRY_AFTER {
            assert_eq!(look(), (true, false));
        }
        assert_eq!(size(), (0, true));
        assert_eq!(*asked.lock().unwrap(), 0, "while the import runs");
        drop(import);
        assert_eq!(*asked.lock().unwrap(), 1, "when it ends");
        assert_eq!(look(), (false, true));
        assert_eq!(*asked.lock().unwrap(), 1, "none is owed any more");
        assert_eq!(size(), (64_000_000_000, true));
        assert_eq!(look(), (false, false), "nothing to write or to tell");
        see(&c, &[]);
        assert_eq!(size(), (64_000_000_000, false), "kept while it is away");
        let text = std::fs::read_to_string(state.path().join("index.json")).unwrap();
        let (again, _) = Index::parse(&text, &systems()).unwrap();
        assert_eq!(again.places()[0].size, 64_000_000_000, "after a restart");
        see(&c, &[sized(0)]);
        assert_eq!(look(), (false, true));
        assert_eq!(size(), (64_000_000_000, true));
    }

    /// ADR-048 A42 points 4 and 6: the drive with the location's UUID and marker is attached, the
    /// sets that are not on it are gone, and what changed is told once.
    #[test]
    fn a_drive_is_attached_by_its_uuid_and_marker() {
        let games = [2, 3, 4].map(|n| entry_json(n, if n == 4 { "psx" } else { "nes" }, "B", 1));
        let c = shared(&games);
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        assert!(look_at(&c, &drives).is_empty(), "no volume is listed");
        assert_eq!(
            see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]),
            News::default()
        );
        let news = look_at(&c, &drives);
        assert_eq!(news.len(), 1);
        assert!(news[0].locations);
        assert_eq!(news[0].entries, crate::testsupport::changed(&[id(2)]));
        assert_eq!(on(&c).as_deref(), Some("sdb1"));
        assert_eq!([1, 2, 3, 4].map(|n| reach(&c, n)), {
            use Reach::{Gone, Here};
            [Here, Here, Gone, Gone]
        });
        // Looked at again: the same mount, nothing changed and nothing told.
        assert_eq!(look_at(&c, &drives), [News::default()]);
        let left = see(&c, &[]);
        assert!(left.locations);
        assert_eq!(left.entries, crate::testsupport::changed(&[id(2)]));
        assert_eq!(reach(&c, 2), Reach::Away);
    }

    /// ADR-020 (6), A42 point 4: a drive with another UUID is never opened, so neither is the
    /// location's own after it was formatted, whatever its marker says.
    #[test]
    fn a_drive_with_another_uuid_is_never_opened() {
        let c = shared(&game());
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        let unlisted = Volume {
            removable: false,
            ..volume("sdc1", PLACE_UUID, "STICK")
        };
        for other in [
            volume("sdb1", OTHER_UUID, "STICK"),
            volume("sdb1", "", "STICK"),
            unlisted,
        ] {
            see(&c, &[other]);
            assert!(look_at(&c, &drives).is_empty());
            assert_eq!((drives.opened(), on(&c)), (vec![], None));
        }
        // Attached, then formatted while it stays mounted under its name.
        see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
        look_at(&c, &drives);
        assert_eq!(on(&c).as_deref(), Some("sdb1"));
        drives.opened();
        assert!(see(&c, &[volume("sdb1", OTHER_UUID, "STICK")]).locations);
        look_at(&c, &drives);
        assert_eq!((drives.opened(), on(&c)), (vec![], None));
    }

    /// A42 point 4: of two drives with one UUID and one marker the first attached keeps the
    /// location, whatever order Devices1 lists them in; when it leaves, the other one has it.
    #[test]
    fn a_twin_waits_until_the_first_leaves() {
        let c = shared(&game());
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        drives.mount("STICK1", 8, &marker(PLACE), &[]);
        let first = volume("sdc1", PLACE_UUID, "STICK");
        let twin = volume("sdb1", PLACE_UUID, "STICK1");
        see(&c, std::slice::from_ref(&first));
        look_at(&c, &drives);
        see(&c, &[twin.clone(), first]);
        look_at(&c, &drives);
        assert_eq!(on(&c).as_deref(), Some("sdc1"));
        assert_eq!(reach(&c, 2), Reach::Here);
        see(&c, &[twin]);
        look_at(&c, &drives);
        assert_eq!(on(&c).as_deref(), Some("sdb1"));
        assert_eq!(reach(&c, 2), Reach::Gone);
    }

    /// A42 point 4: a marker that is not one, or names another location, attaches nothing.
    #[test]
    fn a_bad_marker_attaches_nothing() {
        let too_big = format!("{}{}", marker(PLACE), " ".repeat(MAX_MARKER as usize));
        let c = shared(&game());
        for (what, text) in [
            ("empty", String::new()),
            ("no JSON", "location".into()),
            ("too big", too_big),
            ("another version", marker(PLACE).replace('1', "2")),
            ("another location", marker(&id(9))),
            ("no id", marker("../../x")),
            (
                "another key",
                marker(PLACE).replace('}', r#", "path": "/"}"#),
            ),
        ] {
            let drives = Drives::new();
            drives.mount("STICK", 7, &text, &[("nes", id(2))]);
            see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
            assert_eq!(look_at(&c, &drives), [News::default()], "{what}");
            assert_eq!(on(&c), None, "{what}");
        }
        let drives = Drives::new();
        drives.mount("STICK", 7, "", &[]);
        std::fs::remove_file(drives.home("STICK").join(MARKER)).unwrap();
        look_at(&c, &drives);
        assert_eq!(on(&c), None, "no marker");
        std::fs::create_dir(drives.home("STICK").join(MARKER)).unwrap();
        look_at(&c, &drives);
        assert_eq!(on(&c), None, "a folder");
    }

    /// Neither the marker nor a folder on the way to it is followed through a link.
    #[cfg(unix)]
    #[test]
    fn a_link_is_no_marker_and_no_home() {
        use std::os::unix::fs::symlink;
        let c = shared(&game());
        see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        let home = drives.home("STICK");
        std::fs::rename(home.join(MARKER), home.join("real")).unwrap();
        symlink("real", home.join(MARKER)).unwrap();
        look_at(&c, &drives);
        assert_eq!(on(&c), None, "the marker is a link");
        std::fs::remove_file(home.join(MARKER)).unwrap();
        std::fs::rename(home.join("real"), home.join(MARKER)).unwrap();
        let aside = home.with_file_name("aside");
        std::fs::rename(&home, &aside).unwrap();
        symlink("aside", &home).unwrap();
        look_at(&c, &drives);
        assert_eq!(on(&c), None, "the folder is a link");
        std::fs::remove_file(&home).unwrap();
        std::fs::rename(&aside, &home).unwrap();
        look_at(&c, &drives);
        assert!(on(&c).is_some());
    }

    /// A42 point 5: a drive mounted under the name of the attached one is another mount: no open and
    /// no figure is of it, and the next look reads its marker.
    #[test]
    fn another_drive_at_the_same_name_is_not_the_attached_one() {
        let (c, drives, at) = attached_stick();
        assert_eq!(open_attached(&drives, &at).map(|d| d.mount), Ok(7));
        drives.mount("STICK", 8, &marker(&id(9)), &[]);
        assert!(open_attached(&drives, &at).is_err());
        assert_eq!(free_on(&drives, &at), None);
        let news = look_at(&c, &drives);
        assert!(news[0].locations);
        assert_eq!(reach(&c, 2), Reach::Away);
        // The same drive mounted again: attached anew, its sets listed again.
        drives.mount("STICK", 9, &marker(PLACE), &[("nes", id(2))]);
        look_at(&c, &drives);
        assert_eq!(reach(&c, 2), Reach::Here);
        std::fs::remove_dir(drives.home("STICK").join("nes").join(id(2))).unwrap();
        drives.mount("STICK", 10, &marker(PLACE), &[]);
        let news = look_at(&c, &drives);
        assert_eq!(news[0].entries, crate::testsupport::changed(&[id(2)]));
        assert_eq!(reach(&c, 2), Reach::Gone);
    }

    /// The write lock of a drive is a location's `read_only`, told without a word for its entries.
    #[test]
    fn a_read_only_drive_is_there() {
        let c = shared(&game());
        let drives = Drives::new();
        drives.read_only.set(true);
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
        look_at(&c, &drives);
        assert!(c.read().unwrap().presence().at(PLACE).unwrap().read_only);
        assert_eq!(reach(&c, 2), Reach::Here);
        drives.read_only.set(false);
        let news = look_at(&c, &drives);
        assert!(news[0].locations && news[0].entries.is_empty());
    }

    /// The over-500 rule (A12.2 point 5) once for a drive with 2000 games over many systems' folders:
    /// one change, sent with nothing named, as it comes and as it goes.
    #[test]
    fn two_thousand_games_are_told_once_and_empty() {
        let entry = |n: u32| {
            let system = if n.is_multiple_of(2) { "nes" } else { "psx" };
            entry_json(2, system, "G", 1).replacen(&id(2), &format!("{n:032x}"), 1)
        };
        let games: Vec<String> = (0x1000..0x1000 + 2000).map(entry).collect();
        let c = shared(&games);
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[]);
        for n in 0x1000..0x1000 + 2000u32 {
            let system = if n.is_multiple_of(2) { "nes" } else { "psx" };
            let set = drives.home("STICK").join(system).join(format!("{n:032x}"));
            std::fs::create_dir_all(set).unwrap();
        }
        see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
        let mut news = look_at(&c, &drives);
        assert_eq!(news.len(), 1);
        let came = news.remove(0).entries;
        assert!(came.changed.len() == 2000 && 2000 > MAX_SIGNAL_IDS);
        assert_eq!(came.signal(), Some(ChangedIds::default()));
        assert_eq!(see(&c, &[]).entries.signal(), Some(ChangedIds::default()));
    }

    /// A look that began before an AddLocation listed the drive brings older news of the same mount:
    /// what the AddLocation found gone stays. Another mount is read anew.
    #[test]
    fn a_look_does_not_undo_what_an_add_found_gone() {
        let c = shared(&game());
        let stick = volume("sdb1", PLACE_UUID, "STICK");
        see(&c, std::slice::from_ref(&stick));
        let at = |mount, gone: &[String]| Attached {
            seen: Seen::of(&stick, Path::new(MEDIA)).unwrap(),
            mount,
            read_only: false,
            disk: DISK,
            gone: gone.iter().cloned().collect(),
            in_doubt: false,
        };
        c.change_presence(|p| p.attach(PLACE, at(7, &[id(2)])))
            .unwrap();
        assert_eq!(reach(&c, 2), Reach::Gone);
        let news = c.change_presence(|p| p.attach_found(PLACE, at(7, &[]), &Settled::default()));
        assert_eq!(news.unwrap(), News::default());
        assert_eq!(reach(&c, 2), Reach::Gone);
        c.change_presence(|p| p.attach_found(PLACE, at(8, &[]), &Settled::default()))
            .unwrap();
        assert_eq!(reach(&c, 2), Reach::Here);
        // A first attach that was too slow to list the drive has what its settling found gone.
        let settled = Settled {
            gone: HashSet::from([id(2)]),
            ..Settled::default()
        };
        see(&c, &[]);
        see(&c, std::slice::from_ref(&stick));
        c.change_presence(|p| p.attach_found(PLACE, at(8, &[]), &settled))
            .unwrap();
        assert_eq!(reach(&c, 2), Reach::Gone);
    }

    /// A drive that was listed while a change had a set aside is listed again by the next look, also when
    /// the change ended, and told the presence, before the listing was taken in: nothing is planned then.
    #[test]
    fn a_listing_in_doubt_is_made_again() {
        let c = shared(&game());
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        let stick = volume("sdb1", PLACE_UUID, "STICK");
        see(&c, std::slice::from_ref(&stick));
        let at = Attached {
            seen: Seen::of(&stick, Path::new(MEDIA)).unwrap(),
            mount: 7,
            read_only: false,
            disk: DISK,
            gone: HashSet::from([id(2)]),
            in_doubt: true,
        };
        c.change_presence(|p| p.attach(PLACE, at)).unwrap();
        let placing = c.try_placing().unwrap();
        assert!(look(&c, &drives, &mut no_plan(), &|_| ()), "not yet");
        assert_eq!(reach(&c, 2), Reach::Gone);
        drop(placing);
        let news = look_at(&c, &drives);
        assert_eq!(news[0].entries, crate::testsupport::changed(&[id(2)]));
        assert_eq!(reach(&c, 2), Reach::Here);
        assert!(!c.read().unwrap().presence().at(PLACE).unwrap().in_doubt);
    }

    /// What is not read whole counts as there, so a slow or huge drive hides no game.
    #[test]
    fn sets_that_were_not_listed_count_as_there() {
        let drives = Drives::new();
        drives.mount("STICK", 7, "", &[("nes", id(2)), ("nes", id(3))]);
        std::fs::write(drives.home("STICK").join("psx"), "a file").unwrap();
        let home = Dir::open(&drives.home("STICK")).unwrap();
        let gone = |system: &str, max, stop| {
            let sets = BTreeMap::from([(system.to_owned(), vec![id(2), id(4)])]);
            gone_from(&home, sets, max, &|| stop)
        };
        assert_eq!(gone("nes", 10, false), HashSet::from([id(4)]));
        assert_eq!(gone("nes", 1, false), HashSet::new(), "too many names");
        assert_eq!(gone("nes", 10, true), HashSet::new(), "no time left");
        assert_eq!(gone("psx", 10, false), HashSet::new(), "not a folder");
        assert_eq!(gone("snes", 10, false).len(), 2, "no such folder");
    }

    /// A drive that answers only when it is told to.
    struct Slow {
        drives: Drives,
        opening: mpsc::Sender<()>,
        go: mpsc::Receiver<()>,
    }

    impl DriveSource for Slow {
        fn open(&self, folder: &str) -> io::Result<OpenDrive> {
            self.opening.send(()).unwrap();
            self.go.recv().unwrap();
            self.drives.open(folder)
        }
    }

    struct Inside;

    impl Doors for Inside {
        type Fd = ();
        fn inside(&self, paths: &[PathBuf]) -> Result<Vec<()>, String> {
            Ok(vec![(); paths.len()])
        }
        fn on_drive(&self, _: &Mounted, _: &[Below]) -> Result<Vec<()>, DriveFault> {
            panic!("no drive is attached")
        }
    }

    /// The lead's rule: a drive that does not answer holds nobody up. While it is looked at, an
    /// internal game opens, the lists are read, and the drive can leave, after which what the look
    /// found is not taken in.
    #[test]
    fn a_slow_drive_holds_nobody_up() {
        let c = Arc::new(shared(&game()));
        let (ask, asked) = mpsc::channel();
        c.on_look(Box::new(move || ask.send(()).unwrap()));
        let (opening, opens) = mpsc::channel();
        let (go, gone) = mpsc::channel();
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        let slow = Slow {
            drives,
            opening,
            go: gone,
        };
        see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
        let (tell, told) = mpsc::channel();
        let looking = Arc::clone(&c);
        std::thread::spawn(move || {
            let mut fs = Faulty::new(slow.drives.dir.path());
            let left = (
                &mut fs as &mut dyn SetFolders,
                &mut no_plan() as &mut dyn StateStore,
            );
            run(&asked, &looking, &slow, left, &[], &|n| {
                tell.send(n).unwrap()
            })
        });
        c.look_again();
        opens.recv().unwrap();
        assert_eq!(c.open_entry(&Inside, &id(1), None).map(|m| m.len()), Ok(1));
        assert_eq!(
            c.open_entry(&Inside, &id(2), None),
            Err(Status::Unavailable)
        );
        assert_eq!(reach(&c, 2), Reach::Away);
        assert_eq!(see(&c, &[]), News::default());
        go.send(()).unwrap();
        assert_eq!(told.recv().unwrap(), News::default(), "it had left");
        assert_eq!(reach(&c, 2), Reach::Away);
        // It is back, and answers: the next look has it.
        see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
        c.look_again();
        opens.recv().unwrap();
        go.send(()).unwrap();
        assert!(told.recv().unwrap().locations);
        assert_eq!(reach(&c, 2), Reach::Here);
    }

    /// A drive whose open fails the first `failing` times.
    struct Flaky {
        drives: Drives,
        failing: usize,
        opening: mpsc::Sender<()>,
    }

    impl DriveSource for Flaky {
        fn open(&self, folder: &str) -> io::Result<OpenDrive> {
            let drive = self.drives.open(folder);
            self.opening.send(()).unwrap();
            if self.drives.opened.borrow().len() <= self.failing {
                return Err(io::Error::other("a passing fault"));
            }
            drive
        }
    }

    /// The looks at a drive that fails the first `failing` times, asked for once, until the loop
    /// waits to be asked again and ends: how often the drive was opened, and whether it is there.
    fn looks_at_a_flaky_drive(failing: usize, listed: bool) -> (usize, bool) {
        let c = Arc::new(shared(&game()));
        let (ask, asked) = mpsc::channel();
        let (opening, opens) = mpsc::channel();
        let (tell, told) = mpsc::channel();
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        let flaky = Flaky {
            drives,
            failing,
            opening,
        };
        see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
        ask.send(()).unwrap();
        let looking = Arc::clone(&c);
        let thread = std::thread::spawn(move || {
            let after = [Duration::from_millis(1); 3];
            let mut fs = Faulty::new(flaky.drives.dir.path());
            let left = (
                &mut fs as &mut dyn SetFolders,
                &mut no_plan() as &mut dyn StateStore,
            );
            run(&asked, &looking, &flaky, left, &after, &|n| {
                if !listed {
                    see(&looking, &[]);
                }
                tell.send(n).unwrap()
            });
        });
        let looks = if listed { failing.min(3) + 1 } else { 1 };
        for _ in 0..looks {
            told.recv_timeout(Duration::from_secs(20)).expect("a look");
        }
        let more = told.recv_timeout(Duration::from_millis(50));
        assert!(more.is_err(), "{failing} failing: {more:?}");
        // The loop has nothing to wait for but the next ask: it ends with the sender.
        drop(ask);
        thread.join().unwrap();
        (opens.iter().count(), on(&c).is_some())
    }

    /// A drive that fails once is there after the next look, with nothing plugged in or asked; one
    /// that always fails is looked at four times and then left alone, and one that left not again.
    #[test]
    fn a_passing_fault_does_not_keep_a_drive_away() {
        assert_eq!(looks_at_a_flaky_drive(0, true), (1, true));
        assert_eq!(looks_at_a_flaky_drive(1, true), (2, true));
        assert_eq!(looks_at_a_flaky_drive(3, true), (4, true));
        assert_eq!(looks_at_a_flaky_drive(usize::MAX, true), (4, false));
        assert_eq!(looks_at_a_flaky_drive(usize::MAX, false), (1, false));
    }

    /// A drive that opens as it was attached is there only while its device answers: its marker reads.
    #[test]
    fn a_mount_without_its_device_is_no_drive() {
        let (_, drives, at) = attached_stick();
        assert_eq!(open_answering(&drives, &at).map(|d| d.mount), Ok(7));
        drives.dead.borrow_mut().insert(7);
        assert!(open_attached(&drives, &at).is_ok(), "the mount is there");
        assert!(open_answering(&drives, &at).is_err());
        drives.dead.borrow_mut().clear();
        // What a FAT file system answers when its device is gone: nothing there, or nothing in it.
        let marker = drives.home("STICK").join(MARKER);
        std::fs::write(&marker, "").unwrap();
        assert!(open_answering(&drives, &at).is_err());
        std::fs::remove_file(&marker).unwrap();
        assert!(open_answering(&drives, &at).is_err());
        drives.mounts.borrow_mut().insert("STICK".into(), 8);
        assert!(open_answering(&drives, &at).is_err());
    }

    /// `syncfs` comes before every folder: the other way round what it hands to the drive stays in the drive's
    /// write cache on FAT and exFAT. A flush that fails is the last.
    #[test]
    fn a_drive_is_flushed_whole_and_then_folder_by_folder() {
        let dirs = BTreeSet::from(["nes", "psx"]);
        let all = [
            Flushed::Everything,
            Flushed::Folder("nes"),
            Flushed::Folder("psx"),
            Flushed::Root,
        ];
        for fails_at in 1..=all.len() + 1 {
            let mut done = 0;
            let flushed = flush_in_order(&dirs, &mut |what| {
                assert_eq!(what, all[done]);
                done += 1;
                match done == fails_at {
                    true => Err(io::Error::other("cannot flush")),
                    false => Ok(()),
                }
            });
            assert_eq!(done, fails_at.min(all.len()));
            assert_eq!(flushed.is_ok(), fails_at > all.len());
        }
    }

    /// Only what can pass is looked at again: a drive that is not the location is not.
    #[test]
    fn a_drive_that_is_not_the_location_is_not_looked_at_again() {
        let c = shared(&game());
        see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
        let drives = Drives::new();
        assert!(
            look(&c, &drives, &mut no_plan(), &|_| ()),
            "it does not open"
        );
        drives.mount("STICK", 7, &marker(&id(9)), &[]);
        assert!(
            !look(&c, &drives, &mut no_plan(), &|_| ()),
            "another marker"
        );
        std::fs::remove_dir_all(drives.home("STICK")).unwrap();
        assert!(
            !look(&c, &drives, &mut no_plan(), &|_| ()),
            "no folder of the console"
        );
        let hung = io::Error::from_raw_os_error(5);
        assert!(matches!(Miss::of(MARKER, &hung), Miss::Unread(_)));
    }

    /// Nothing a marker holds is in the message, and a name of the drive is escaped and cut.
    #[test]
    fn what_a_drive_holds_is_not_told() {
        let drives = Drives::new();
        for text in [
            r#"{"version": 1, "id": "x", "SECRET\u001b\n": 1}"#,
            r#"{"version": "SECRET", "id": "x"}"#,
            r#"{"version": 73, "id": "x"}"#,
            r#"{"version": 1, "id": "SECRET"}"#,
            &marker(&id(0x73)),
            "SECRET",
        ] {
            drives.mount("STICK", 7, text, &[]);
            let home = Dir::open(&drives.home("STICK")).unwrap();
            let Err(Miss::NotIt(why)) = check_marker(&home, PLACE) else {
                panic!("{text}");
            };
            assert!(why.starts_with(MARKER), "{why}");
            assert!(!why.contains("SECRET") && !why.contains("73"), "{why}");
        }
        let named = format!("a\nb\u{1b}[2J\u{202e}{}", "x".repeat(9999));
        let told = plain(&named);
        assert!(told.starts_with(r"a\nb\u{1b}[2J\u{202e}x"), "{told}");
        assert_eq!(told.chars().count(), MAX_TOLD);
        let Miss::Unread(why) = Miss::of(HOME, &io::Error::other(named)) else {
            panic!("it can pass");
        };
        assert!(!why.contains('\n') && why.len() < 300, "{why}");
    }

    /// What the drive has no more is `unavailable`'s; what is there and is not the file known is `failed`'s.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_member_that_is_gone_is_away_and_a_wrong_one_is_not() {
        let (_c, drives, at) = attached_stick();
        let home = drives.home("STICK");
        let folder = home.join("nes").join(id(2));
        let doors = EntryDoors {
            view: Arc::new(ViewOpener::new(&home)),
            drives,
        };
        let member = Below {
            path: layout::member_path(&systems(), "nes", &id(2), "m0.nes").unwrap(),
            size: 5,
        };
        let open = || {
            let opened = doors.on_drive(&at, std::slice::from_ref(&member));
            opened.map(|_| ()).unwrap_err()
        };
        let file = folder.join("m0.nes");
        std::fs::write(&file, "123456").unwrap();
        let size = open();
        assert!(matches!(size, DriveFault::Member(_)), "{size:?}");
        std::fs::remove_file(&file).unwrap();
        std::os::unix::fs::symlink("elsewhere", &file).unwrap();
        let link = open();
        assert!(matches!(link, DriveFault::Member(_)), "{link:?}");
        std::fs::remove_file(&file).unwrap();
        let gone = open();
        assert!(matches!(gone, DriveFault::Away(_)), "the file: {gone:?}");
        std::fs::remove_dir_all(&folder).unwrap();
        let gone = open();
        assert!(matches!(gone, DriveFault::Away(_)), "its folder: {gone:?}");
        std::fs::remove_dir_all(&home).unwrap();
        let gone = open();
        assert!(
            matches!(gone, DriveFault::Away(_)),
            "the console's folder: {gone:?}"
        );
    }

    /// No fd on a drive outlives a call: not a look's, not a refused open's, not a figure's; an
    /// open's are the members it hands out.
    #[cfg(target_os = "linux")]
    #[test]
    fn no_fd_is_kept_on_a_drive() {
        let c = shared(&game());
        let drives = Drives::new();
        drives.mount("STICK", 7, &marker(PLACE), &[("nes", id(2))]);
        let file = drives.home("STICK").join("nes").join(id(2)).join("m0.nes");
        std::fs::write(file, "").unwrap();
        let root = drives.dir.path().canonicalize().unwrap();
        let held = || crate::testsupport::open_below(&root);
        see(&c, &[volume("sdb1", PLACE_UUID, "STICK")]);
        look_at(&c, &drives);
        assert_eq!(reach(&c, 2), Reach::Here);
        assert_eq!(held(), 0, "after a look");
        let at = c.read().unwrap().presence().at(PLACE).unwrap().mounted();
        assert!(free_on(&drives, &at).is_some());
        assert_eq!(held(), 0, "after ListLocations");
        let kept = open_attached(&drives, &at).unwrap();
        assert_eq!(held(), 1, "the count sees an open one");
        drop(kept);
        // OpenEntry's own door, on a file that was changed elsewhere (0 bytes, not the 5 known) and
        // on another mount.
        let doors = EntryDoors {
            view: Arc::new(ViewOpener::new(&root)),
            drives,
        };
        let member = Below {
            path: layout::member_path(&systems(), "nes", &id(2), "m0.nes").unwrap(),
            size: 5,
        };
        let opened = |fault: Result<Vec<ViewFd>, DriveFault>| fault.map(|_| ()).unwrap_err();
        let changed = opened(doors.on_drive(&at, std::slice::from_ref(&member)));
        assert!(matches!(changed, DriveFault::Member(_)), "{changed:?}");
        assert_eq!(held(), 0, "after a member that is not the one known");
        doors.drives.mounts.borrow_mut().insert("STICK".into(), 8);
        let away = opened(doors.on_drive(&at, &[member]));
        assert!(matches!(away, DriveFault::Away(_)), "{away:?}");
        assert_eq!(held(), 0, "after a refused open");
    }
}
