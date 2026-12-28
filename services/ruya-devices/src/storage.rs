//! Drives and volumes (org.ruyaos.Devices1.Storage, T-174). udisks2 knows every block device; the
//! rules here pick the volumes worth showing, decide which are mounted and how, and turn the
//! outcome into the contract's strings. Pure and tested on any host; the udisks2 side is
//! `udisks.rs`.
//!
//! Policy (CLAUDE.md: nothing auto-runs from removable media): a removable volume with a
//! filesystem we know is mounted once, when it first shows up, with `nosuid,nodev,noexec` and
//! read-write. Read-only was not chosen because people copy saves and screenshots onto a stick;
//! those three options already make sure nothing on it runs, gets privileges or acts as a device.
//! A filesystem without owners of its own (FAT, exFAT, NTFS) is mounted for the group
//! [`MEDIA_GROUP`], whose members may change its folders (ADR-048 A42.3). A filesystem we do not
//! know is listed but never mounted.

use crate::blockdev::SystemUse;
use crate::format::{EraseError, RawDrive, RawPartition, Table};
use crate::log;
use std::collections::HashSet;
use std::sync::{Mutex, MutexGuard};

/// The options of every volume this service mounts.
const SAFE_OPTIONS: &str = "nosuid,nodev,noexec";

/// The modes of a filesystem without owners: folders 0775, files 0644. The files are ruya-shell's
/// and only its to write, so ruya-gamedata's fd rule (ADR-048 A10.2) holds on a drive too. `fmask`
/// also takes the execute bits, which exFAT and NTFS otherwise set on every file (RUY-2233).
const SHARED_MASKS: &str = "dmask=0002,fmask=0133";

/// The group whose members may change the folders of a drive without owners: ruya-shell, which
/// mounts it, and ruya-gamedata (`sysusers.d/ruyaos.conf`). udisks takes a `gid=` only from a
/// caller who is in that group.
pub const MEDIA_GROUP: &str = "ruya-media";

/// A filesystem this service mounts.
struct Filesystem {
    /// udisks' `IdType` and the contract's `filesystem`.
    name: &'static str,
    /// It stores an owner and a mode for each file; the mount options cannot set them.
    owners: bool,
}

const FILESYSTEMS: &[Filesystem] = &[
    Filesystem {
        name: "ext4",
        owners: true,
    },
    Filesystem {
        name: "btrfs",
        owners: true,
    },
    Filesystem {
        name: "exfat",
        owners: false,
    },
    Filesystem {
        name: "vfat",
        owners: false,
    },
    Filesystem {
        name: "ntfs",
        owners: false,
    },
];

fn known_filesystem(id_type: &str) -> Option<&'static Filesystem> {
    FILESYSTEMS.iter().find(|f| f.name == id_type)
}

/// The mount options of a filesystem, `media_gid` being [`MEDIA_GROUP`]'s. Without the group the
/// player still gets the drive; only ruya-gamedata cannot write to it.
fn mount_options(filesystem: &Filesystem, media_gid: Option<u32>) -> String {
    match (filesystem.owners, media_gid) {
        (true, _) => SAFE_OPTIONS.to_owned(),
        (false, Some(gid)) => format!("{SAFE_OPTIONS},gid={gid},{SHARED_MASKS}"),
        (false, None) => format!("{SAFE_OPTIONS},{SHARED_MASKS}"),
    }
}

/// Mount points of the running system itself. An internal volume mounted only there is the OS,
/// not something to show in Settings.
const SYSTEM_MOUNTS: &[&str] = &[
    "/",
    "/boot",
    "/boot/efi",
    "/efi",
    "/sysroot",
    "/var",
    "/home",
    "/etc",
    "/usr",
];

/// What udisks says about one block device that has a filesystem, plus the free space the
/// adapter read from its mount point.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawVolume {
    /// The udisks object path of the block device.
    pub id: String,
    /// The udisks object path of its drive; empty when it has none (loop devices, zram).
    pub drive: String,
    /// `IdLabel`.
    pub label: String,
    /// The drive's vendor and model, joined.
    pub model: String,
    /// `IdType`: "ext4", "vfat", "exfat", "ntfs", "btrfs", ...
    pub id_type: String,
    /// `IdUUID`; empty when udisks knows none.
    pub fs_uuid: String,
    pub size_bytes: u64,
    /// Free bytes at the mount point; 0 when not mounted or unreadable.
    pub free_bytes: u64,
    /// `HintSystem` of the block device: udisks thinks it belongs to the machine.
    pub hint_system: bool,
    /// `HintIgnore`.
    pub hint_ignore: bool,
    /// The drive's `Removable` flag.
    pub drive_removable: bool,
    /// The drive's `ConnectionBus`: "usb", "sdio", "" ...
    pub bus: String,
    pub mount_points: Vec<String>,
    pub read_only: bool,
    /// Whether its disk is one the running system stands on (`blockdev.rs`): what udisks' hints do
    /// not say about a disk on USB.
    pub system: SystemUse,
}

/// A listed volume (the contract's dictionary).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Volume {
    pub id: String,
    /// The udisks drive object the volume lives on; partitions of one stick share it.
    pub drive: String,
    pub label: String,
    pub filesystem: &'static str,
    /// The filesystem's own UUID, "" when unknown. It is copied with the drive: no proof of
    /// anything.
    pub fs_uuid: String,
    pub size_bytes: i64,
    pub free_bytes: i64,
    pub removable: bool,
    pub mounted: bool,
    pub mount_point: String,
    pub read_only: bool,
}

/// The filesystem names of the contract; "unknown" is one we do not mount.
fn filesystem_of(id_type: &str) -> &'static str {
    known_filesystem(id_type).map_or("unknown", |f| f.name)
}

/// USB sticks, SD cards (an SDIO bus) and drives whose media can be taken out, unless udisks
/// says the device belongs to the machine or the running system is on it (udisks gives no such hint
/// for a disk on USB, so a console that starts from one would offer its own disk for ejecting). Not
/// knowing the system's disks changes nothing here: a stick is still mounted and ejected, which can
/// be undone; only a format is refused then (`format.rs`).
fn is_removable(raw: &RawVolume) -> bool {
    raw.system != SystemUse::Yes && removable_drive(raw.hint_system, raw.drive_removable, &raw.bus)
}

/// The same for a drive, by udisks' hints alone.
pub(crate) fn removable_drive(hint_system: bool, removable: bool, bus: &str) -> bool {
    !hint_system && (removable || bus == "usb" || bus == "sdio")
}

/// What a drive is called when nobody gave it a name: its model, or a word for its kind.
pub(crate) fn drive_name(model: &str, removable: bool) -> &str {
    match (model.trim(), removable) {
        ("", true) => "USB drive",
        ("", false) => "Internal drive",
        (model, _) => model,
    }
}

/// Below `/sysroot` too: ostree mounts each deployment's `/var` there a second time.
fn is_system_mount(point: &str) -> bool {
    SYSTEM_MOUNTS.contains(&point) || point.starts_with("/sysroot/")
}

/// The listed form of a block device, or `None` when it is not for the shell: ignored by udisks,
/// without a drive, or an internal volume that is the OS itself or not mounted (we never mount
/// internal disks, so there is nothing to show).
pub fn classify(raw: &RawVolume) -> Option<Volume> {
    if raw.hint_ignore || raw.drive.is_empty() {
        return None;
    }
    let removable = is_removable(raw);
    let filesystem = filesystem_of(&raw.id_type);
    let mounted = !raw.mount_points.is_empty();
    if !removable {
        let outside_system = raw.mount_points.iter().any(|p| !is_system_mount(p));
        if filesystem == "unknown" || !outside_system {
            return None;
        }
    }
    let label = raw.label.trim();
    let label = if label.is_empty() {
        drive_name(&raw.model, removable)
    } else {
        label
    };
    Some(Volume {
        id: raw.id.clone(),
        drive: raw.drive.clone(),
        label: label.to_owned(),
        filesystem,
        fs_uuid: raw.fs_uuid.clone(),
        size_bytes: i64::try_from(raw.size_bytes).unwrap_or(i64::MAX),
        free_bytes: if mounted {
            i64::try_from(raw.free_bytes).unwrap_or(i64::MAX)
        } else {
            0
        },
        removable,
        mounted,
        mount_point: raw.mount_points.first().cloned().unwrap_or_default(),
        read_only: raw.read_only,
    })
}

/// Internal volumes first, then removable ones; each group by id (a stable order).
pub fn listed(raws: &[RawVolume]) -> Vec<Volume> {
    let mut out: Vec<Volume> = raws.iter().filter_map(classify).collect();
    sort(&mut out);
    out
}

fn sort(volumes: &mut [Volume]) {
    volumes.sort_by(|a, b| a.removable.cmp(&b.removable).then_with(|| a.id.cmp(&b.id)));
}

/// Why an unmount did not happen.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UnmountError {
    /// Something still has a file open on the volume.
    Busy,
    Failed(String),
}

/// udisks2, as far as the core needs it. `udisks::UdisksClient` talks to the bus.
pub trait Udisks: Send + Sync {
    /// Every block device with a filesystem.
    fn volumes(&self) -> Result<Vec<RawVolume>, String>;
    /// The gid of [`MEDIA_GROUP`], when the group exists and udisks takes it from this service.
    fn media_gid(&self) -> Option<u32>;
    /// Mounts with the given comma-separated options. Already mounted counts as success.
    fn mount(&self, id: &str, options: &str) -> Result<(), String>;
    fn unmount(&self, id: &str) -> Result<(), UnmountError>;
    /// Powers the drive of this volume off (or ejects its media when it cannot be powered off).
    fn power_off(&self, id: &str) -> Result<(), String>;
    /// Every drive, with its disk, partitions and filesystems.
    fn drives(&self) -> Result<Vec<RawDrive>, String>;
    /// Whether this filesystem can be made here.
    fn can_format(&self, filesystem: &str) -> Result<bool, String>;
    /// Erases the whole disk (a whole-disk block device) and writes an empty partition table.
    fn erase(&self, disk: &str, table: Table) -> Result<(), EraseError>;
    /// One partition over the whole of an erased disk, with this filesystem; its block device.
    fn make_filesystem(
        &self,
        disk: &str,
        table: Table,
        filesystem: &str,
        label: &str,
    ) -> Result<String, String>;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    UnknownVolume,
    Busy,
    Unsupported,
    Invalid,
    Failed,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::UnknownVolume => "unknown-volume",
            Status::Busy => "busy",
            Status::Unsupported => "unsupported",
            Status::Invalid => "invalid",
            Status::Failed => "failed",
        }
    }
}

/// What a refresh found, for the signals.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Changes {
    /// Removable volumes that appeared after the first successful read (hot-plug).
    pub added: Vec<String>,
    /// The list differs from the last one.
    pub changed: bool,
}

impl Changes {
    pub fn any(&self) -> bool {
        self.changed || !self.added.is_empty()
    }
}

/// What tells one volume from another: the block device and the filesystem on it. The device alone is
/// not enough, for the kernel gives a drive plugged in right after another one the same name.
type Identity = (String, String);

#[derive(Default)]
struct State {
    list: Vec<Volume>,
    /// The first read succeeded: volumes seen from now on are hot-plugged.
    started: bool,
    /// Removable volumes with a supported filesystem that we have seen. A volume is mounted once,
    /// when first seen; after an eject or a manual unmount it stays as it is.
    seen: HashSet<Identity>,
    /// The drive that is being formatted (`format.rs`). Its volumes stay in the list as they were, not
    /// mounted; nothing here mounts, ejects or announces them until it ended.
    formatting: Option<String>,
}

/// How a format ended, for the drive's volumes.
pub(crate) enum After {
    /// The new filesystem is there: it is mounted.
    Made,
    /// Nothing was erased; these ids had been unmounted for it and are mounted again.
    Untouched(Vec<String>),
    /// The erase had begun: whatever is there now stays unmounted.
    Erased,
}

pub struct Storage<U: Udisks> {
    udisks: U,
    state: Mutex<State>,
    /// Serialises refreshes and ejects, which both mount and unmount.
    ops: Mutex<()>,
}

impl Volume {
    fn identity(&self) -> Identity {
        (self.id.clone(), self.fs_uuid.clone())
    }

    fn unmounted(&self) -> Volume {
        Volume {
            mounted: false,
            mount_point: String::new(),
            free_bytes: 0,
            ..self.clone()
        }
    }
}

impl<U: Udisks> Storage<U> {
    pub fn new(udisks: U) -> Self {
        Storage {
            udisks,
            state: Mutex::new(State::default()),
            ops: Mutex::new(()),
        }
    }

    fn state_lock(&self) -> MutexGuard<'_, State> {
        // A poisoned lock only means another call panicked; the state is plain data.
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn ops_lock(&self) -> MutexGuard<'_, ()> {
        self.ops.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn list(&self) -> Vec<Volume> {
        self.state_lock().list.clone()
    }

    /// Mounts a volume with the options of its filesystem; one we do not know is not mounted.
    fn mount(&self, id: &str, id_type: &str) -> Result<(), String> {
        let filesystem = known_filesystem(id_type)
            .ok_or_else(|| format!("the filesystem {id_type:?} is not supported"))?;
        let media_gid = if filesystem.owners {
            None
        } else {
            let gid = self.udisks.media_gid();
            if gid.is_none() {
                log::warn(&format!(
                    "no group {MEDIA_GROUP} with this service's user in it: {id} is mounted \
                     without it, and the ROM collection cannot be kept on it"
                ));
            }
            gid
        };
        self.udisks.mount(id, &mount_options(filesystem, media_gid))
    }

    /// Reads udisks again, mounts the removable volumes seen for the first time and returns what
    /// changed. The mounting happens before the list is published, so a volume is announced
    /// already mounted.
    pub fn refresh(&self) -> Result<Changes, String> {
        let _ops = self.ops_lock();
        self.read_again(None)
    }

    /// Every volume but those of the drive that is being formatted.
    fn volumes(&self) -> Result<Vec<RawVolume>, String> {
        let mut raws = self.udisks.volumes()?;
        let state = self.state_lock();
        raws.retain(|r| state.formatting.as_ref() != Some(&r.drive));
        Ok(raws)
    }

    /// The refresh itself, `ops` held. New volumes of the drive `leave` count as seen and are not mounted.
    fn read_again(&self, leave: Option<&str>) -> Result<Changes, String> {
        let mut raws = self.volumes()?;
        // Decide under the lock, mount after releasing it: a mount is a blocking D-Bus call and
        // ListVolumes must keep answering meanwhile.
        let to_mount: Vec<(String, &str)> = {
            let mut state = self.state_lock();
            raws.iter()
                .filter_map(classify)
                .filter(|v| v.removable && v.filesystem != "unknown")
                .filter(|v| state.seen.insert(v.identity()) && !v.mounted)
                .filter(|v| leave != Some(v.drive.as_str()))
                .map(|v| (v.id, v.filesystem))
                .collect()
        };
        let mut mounted_any = false;
        for (id, filesystem) in &to_mount {
            match self.mount(id, filesystem) {
                Ok(()) => mounted_any = true,
                Err(err) => log::warn(&format!("mounting {id} failed: {err}")),
            }
        }
        if mounted_any {
            if let Ok(again) = self.volumes() {
                raws = again;
            }
        }
        let mut now = listed(&raws);
        let mut state = self.state_lock();
        if let Some(drive) = &state.formatting {
            let kept = state.list.iter().filter(|v| v.drive == *drive);
            now.extend(kept.map(Volume::unmounted));
            sort(&mut now);
        }
        let present: HashSet<Identity> = now.iter().map(Volume::identity).collect();
        state.seen.retain(|volume| present.contains(volume));
        let added = if state.started {
            now.iter()
                .filter(|v| {
                    v.removable && !state.list.iter().any(|old| old.identity() == v.identity())
                })
                .map(|v| v.id.clone())
                .collect()
        } else {
            Vec::new()
        };
        let changed = state.list != now;
        state.list = now;
        state.started = true;
        Ok(Changes { added, changed })
    }

    /// Unmounts the volume (and the other mounted partitions of its drive, which go away with
    /// it) and powers the drive off. A power-off can take longer than a caller waits, so between the
    /// two the drive is listed unmounted and `unmounted` is called, if that changed the list. `ops`
    /// stays held: a refresh in between would mount the drive again.
    pub fn eject(&self, id: &str, unmounted: impl FnOnce()) -> Status {
        if id.is_empty() {
            return Status::Invalid;
        }
        let _ops = self.ops_lock();
        if self.is_formatting(id) {
            return Status::Busy;
        }
        let Ok(raws) = self.udisks.volumes() else {
            return Status::Failed;
        };
        let Some(target) = raws.iter().find(|r| r.id == id) else {
            return Status::UnknownVolume;
        };
        let Some(volume) = classify(target) else {
            return Status::UnknownVolume;
        };
        if !volume.removable {
            return Status::Failed;
        }
        if volume.filesystem == "unknown" {
            return Status::Unsupported;
        }
        let drive = target.drive.clone();
        let mounted: Vec<&RawVolume> = raws
            .iter()
            .filter(|r| r.drive == drive && !r.mount_points.is_empty())
            .collect();
        {
            // Whatever happens next, the refresh that follows must not mount them again.
            let mut state = self.state_lock();
            for r in &mounted {
                state.seen.insert((r.id.clone(), r.fs_uuid.clone()));
            }
        }
        match self.unmount_all(&mounted) {
            Ok(()) => {}
            Err(UnmountError::Busy) => return Status::Busy,
            Err(UnmountError::Failed(_)) => return Status::Failed,
        }
        if self.publish_unmounted(&drive) {
            unmounted();
        }
        match self.udisks.power_off(id) {
            Ok(()) => Status::Ok,
            Err(err) => {
                log::warn(&format!("powering {id} off failed: {err}"));
                Status::Failed
            }
        }
    }

    /// Lists the volumes of `drive` as unmounted; whether that changed the list.
    fn publish_unmounted(&self, drive: &str) -> bool {
        let mut state = self.state_lock();
        let mut changed = false;
        for volume in state.list.iter_mut().filter(|v| v.drive == drive) {
            changed |= volume.mounted;
            *volume = volume.unmounted();
        }
        changed
    }

    /// Unmounts all of them or none: when one cannot be, those before it are mounted again.
    pub(crate) fn unmount_all(&self, mounted: &[&RawVolume]) -> Result<(), UnmountError> {
        for (n, r) in mounted.iter().enumerate() {
            let Err(err) = self.udisks.unmount(&r.id) else {
                continue;
            };
            if let UnmountError::Failed(why) = &err {
                log::warn(&format!("unmounting {} failed: {why}", r.id));
            }
            for back in &mounted[..n] {
                if let Err(e) = self.mount(&back.id, &back.id_type) {
                    log::warn(&format!("mounting {} again failed: {e}", back.id));
                }
            }
            return Err(err);
        }
        Ok(())
    }

    // --- the volumes' side of a format (`format.rs`)

    pub(crate) fn udisks(&self) -> &U {
        &self.udisks
    }

    /// The ids of all volumes on this one's drive; this one also when it is not listed.
    pub fn on_the_drive_of(&self, id: &str) -> Vec<String> {
        let list = self.list();
        let drive = list.iter().find(|v| v.id == id).map(|v| &v.drive);
        let others = list
            .iter()
            .filter(|v| Some(&v.drive) == drive && v.id != id);
        let own = std::iter::once(id.to_owned());
        own.chain(others.map(|v| v.id.clone())).collect()
    }

    /// Whether this volume's drive is being formatted: every call for it is answered `busy`.
    pub fn is_formatting(&self, id: &str) -> bool {
        let state = self.state_lock();
        let of = |v: &Volume| v.id == id && state.formatting.as_ref() == Some(&v.drive);
        state.list.iter().any(of)
    }

    /// From here on the drive belongs to the format; waits for a refresh or an eject that runs.
    /// Answers the ids of its volumes.
    pub(crate) fn begin_format(&self, drive: &str) -> Vec<String> {
        let _ops = self.ops_lock();
        let mut state = self.state_lock();
        state.formatting = Some(drive.to_owned());
        let own = state.list.iter().filter(|v| v.drive == drive);
        own.map(|v| v.id.clone()).collect()
    }

    /// The format ended: the drive is an ordinary one again and the volumes are read.
    pub(crate) fn end_format(&self, drive: &str, after: &After) -> Result<Changes, String> {
        let _ops = self.ops_lock();
        {
            let mut state = self.state_lock();
            state.formatting = None;
            // A volume that is not in `seen` is mounted.
            if let After::Untouched(ids) = after {
                state.seen.retain(|(id, _)| !ids.contains(id));
            }
        }
        self.read_again(matches!(after, After::Erased).then_some(drive))
    }
}

/// A scripted udisks for tests and `--session` development: mounting and unmounting change the
/// scripted volumes, powering off removes the whole drive.
#[derive(Default)]
pub struct FakeUdisks {
    inner: Mutex<FakeInner>,
}

#[derive(Default)]
struct FakeInner {
    volumes: Vec<RawVolume>,
    /// Ids that refuse to unmount (a file is open).
    busy: HashSet<String>,
    /// Ids that refuse to mount.
    unmountable: HashSet<String>,
    /// The gid of [`MEDIA_GROUP`].
    media_gid: Option<u32>,
    /// Calls, in order: "mount:id:options", "unmount:id", "power-off:id", "erase:disk:table",
    /// "make:disk:table:filesystem:label".
    calls: Vec<String>,
    /// The drives, without their volumes.
    drives: Vec<RawDrive>,
    /// What happens right after a call that begins so (a stick is pulled, or another one put in).
    then: Vec<(String, Hook)>,
    erase_error: Option<EraseError>,
    make_error: bool,
    power_off_error: bool,
    no_exfat: bool,
}

type Hook = Box<dyn FnOnce(&FakeUdisks) + Send>;

/// [`FakeUdisks`]' gid of [`MEDIA_GROUP`].
const FAKE_MEDIA_GID: u32 = 960;

impl FakeUdisks {
    pub fn new(volumes: Vec<RawVolume>) -> Self {
        let fake = FakeUdisks::default();
        fake.set(volumes);
        fake.set_media_gid(Some(FAKE_MEDIA_GID));
        fake
    }

    fn inner(&self) -> MutexGuard<'_, FakeInner> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn set(&self, volumes: Vec<RawVolume>) {
        self.inner().volumes = volumes;
    }

    pub fn plug(&self, volume: RawVolume) {
        self.inner().volumes.push(volume);
    }

    pub fn set_busy(&self, id: &str, busy: bool) {
        let mut inner = self.inner();
        if busy {
            inner.busy.insert(id.to_owned());
        } else {
            inner.busy.remove(id);
        }
    }

    pub fn set_media_gid(&self, gid: Option<u32>) {
        self.inner().media_gid = gid;
    }

    pub fn refuse_mount(&self, id: &str) {
        self.inner().unmountable.insert(id.to_owned());
    }

    pub fn calls(&self) -> Vec<String> {
        self.inner().calls.clone()
    }

    pub fn set_drives(&self, drives: Vec<RawDrive>) {
        self.inner().drives = drives;
    }

    /// Changes the drive `id`.
    pub fn change_drive(&self, id: &str, change: impl FnOnce(&mut RawDrive)) {
        if let Some(drive) = self.inner().drives.iter_mut().find(|d| d.id == id) {
            change(drive);
        }
    }

    /// Runs `hook` once, after the first call that begins with `call`.
    pub fn after(&self, call: &str, hook: impl FnOnce(&FakeUdisks) + Send + 'static) {
        self.inner().then.push((call.to_owned(), Box::new(hook)));
    }

    pub fn fail_erase(&self, error: EraseError) {
        self.inner().erase_error = Some(error);
    }

    pub fn fail_make(&self) {
        self.inner().make_error = true;
    }

    pub fn fail_power_off(&self) {
        self.inner().power_off_error = true;
    }

    pub fn without_exfat(&self) {
        self.inner().no_exfat = true;
    }

    fn called(&self, call: &str) {
        let hook = {
            let mut inner = self.inner();
            let at = inner.then.iter().position(|(c, _)| call.starts_with(c));
            at.map(|at| inner.then.remove(at).1)
        };
        if let Some(hook) = hook {
            hook(self);
        }
    }
}

impl Udisks for FakeUdisks {
    fn volumes(&self) -> Result<Vec<RawVolume>, String> {
        Ok(self.inner().volumes.clone())
    }

    fn media_gid(&self) -> Option<u32> {
        self.inner().media_gid
    }

    fn mount(&self, id: &str, options: &str) -> Result<(), String> {
        let mut inner = self.inner();
        inner.calls.push(format!("mount:{id}:{options}"));
        if inner.unmountable.contains(id) {
            return Err("cannot mount".to_owned());
        }
        let Some(v) = inner.volumes.iter_mut().find(|v| v.id == id) else {
            return Err("no such volume".to_owned());
        };
        if v.mount_points.is_empty() {
            v.mount_points = vec![format!("/run/media/ruya-shell/{}", v.label)];
            v.free_bytes = v.size_bytes / 2;
        }
        Ok(())
    }

    fn unmount(&self, id: &str) -> Result<(), UnmountError> {
        let mut inner = self.inner();
        inner.calls.push(format!("unmount:{id}"));
        if inner.busy.contains(id) {
            return Err(UnmountError::Busy);
        }
        match inner.volumes.iter_mut().find(|v| v.id == id) {
            Some(v) => {
                v.mount_points.clear();
                v.free_bytes = 0;
            }
            None => return Err(UnmountError::Failed("no such volume".to_owned())),
        }
        drop(inner);
        self.called(&format!("unmount:{id}"));
        Ok(())
    }

    fn power_off(&self, id: &str) -> Result<(), String> {
        let call = format!("power-off:{id}");
        self.inner().calls.push(call.clone());
        self.called(&call);
        let mut inner = self.inner();
        if inner.power_off_error {
            return Err("cannot power off".to_owned());
        }
        let drive = inner
            .volumes
            .iter()
            .find(|v| v.id == id)
            .map(|v| v.drive.clone())
            .ok_or_else(|| "no such volume".to_owned())?;
        inner.volumes.retain(|v| v.drive != drive);
        inner.drives.retain(|d| d.id != drive);
        Ok(())
    }

    fn drives(&self) -> Result<Vec<RawDrive>, String> {
        let inner = self.inner();
        let mut drives = inner.drives.clone();
        for drive in &mut drives {
            let own = inner.volumes.iter().filter(|v| v.drive == drive.id);
            drive.volumes = own.cloned().collect();
        }
        Ok(drives)
    }

    fn can_format(&self, _filesystem: &str) -> Result<bool, String> {
        Ok(!self.inner().no_exfat)
    }

    fn erase(&self, disk: &str, table: Table) -> Result<(), EraseError> {
        let call = format!("erase:{disk}:{}", table.name());
        {
            let mut inner = self.inner();
            inner.calls.push(call.clone());
            let error = inner.erase_error.take();
            if let Some(EraseError::Refused(why)) = error {
                return Err(EraseError::Refused(why));
            }
            let found = inner
                .drives
                .iter_mut()
                .find_map(|d| Some((d.id.clone(), d.disks.iter_mut().find(|k| k.id == disk)?)));
            let Some((drive, erased)) = found else {
                return Err(EraseError::Failed("no such disk".to_owned()));
            };
            erased.content.clear();
            erased.partitions.clear();
            inner.volumes.retain(|v| v.drive != drive);
            if let Some(error) = error {
                return Err(error);
            }
        }
        self.called(&call);
        Ok(())
    }

    fn make_filesystem(
        &self,
        disk: &str,
        table: Table,
        filesystem: &str,
        label: &str,
    ) -> Result<String, String> {
        let mut inner = self.inner();
        let table = table.name();
        inner
            .calls
            .push(format!("make:{disk}:{table}:{filesystem}:{label}"));
        let made = inner.calls.len();
        let error = inner.make_error;
        let drive = inner
            .drives
            .iter_mut()
            .find(|d| d.disks.iter().any(|k| k.id == disk))
            .ok_or_else(|| "no such disk".to_owned())?;
        let id = format!("{disk}1");
        let (own, bus) = (drive.id.clone(), drive.bus.clone());
        let mut size_bytes = 0;
        for d in drive.disks.iter_mut().filter(|d| d.id == disk) {
            size_bytes = d.size_bytes;
            d.partitions = vec![RawPartition {
                id: id.clone(),
                offset: 1 << 20,
                size_bytes,
                content: String::new(),
                container: false,
            }];
        }
        // As udisks: the filesystem can be there although the call failed on its way back.
        inner.volumes.push(RawVolume {
            id: id.clone(),
            drive: own,
            label: label.to_owned(),
            model: String::new(),
            id_type: filesystem.to_owned(),
            fs_uuid: format!("NEW-{made}"),
            size_bytes,
            free_bytes: 0,
            hint_system: false,
            hint_ignore: false,
            drive_removable: true,
            bus,
            mount_points: Vec::new(),
            read_only: false,
            system: SystemUse::No,
        });
        if error {
            return Err("mkfs failed".to_owned());
        }
        Ok(id)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn raw(id: &str, drive: &str, fs: &str) -> RawVolume {
        RawVolume {
            id: id.to_owned(),
            drive: drive.to_owned(),
            label: String::new(),
            model: String::new(),
            id_type: fs.to_owned(),
            fs_uuid: String::new(),
            size_bytes: 8_000_000_000,
            free_bytes: 0,
            hint_system: false,
            hint_ignore: false,
            drive_removable: false,
            bus: "usb".to_owned(),
            mount_points: Vec::new(),
            read_only: false,
            system: SystemUse::No,
        }
    }

    fn stick(id: &str, drive: &str) -> RawVolume {
        RawVolume {
            label: "STICK".to_owned(),
            ..raw(id, drive, "exfat")
        }
    }

    fn internal(id: &str, fs: &str, mount: &str) -> RawVolume {
        RawVolume {
            hint_system: true,
            bus: "ata".to_owned(),
            mount_points: if mount.is_empty() {
                Vec::new()
            } else {
                vec![mount.to_owned()]
            },
            free_bytes: 5_000_000_000,
            ..raw(id, "/drive/sda", fs)
        }
    }

    // ---- classification

    #[test]
    fn a_usb_stick_is_removable_and_an_internal_disk_is_not() {
        let s = classify(&stick("/b/sdb1", "/d/sdb")).expect("listed");
        assert!(s.removable);
        assert_eq!(s.filesystem, "exfat");
        let d = classify(&internal("/b/sda3", "ext4", "/mnt/games")).expect("listed");
        assert!(!d.removable);
        assert_eq!(d.mount_point, "/mnt/games");
    }

    #[test]
    fn a_card_reader_and_a_drive_with_removable_media_are_removable() {
        let sd = RawVolume {
            bus: "sdio".to_owned(),
            ..stick("/b/mmcblk0p1", "/d/mmc")
        };
        assert!(classify(&sd).expect("listed").removable);
        let reader = RawVolume {
            bus: String::new(),
            drive_removable: true,
            ..stick("/b/sdc1", "/d/sdc")
        };
        assert!(classify(&reader).expect("listed").removable);
    }

    #[test]
    fn a_usb_disk_that_udisks_calls_system_is_internal() {
        let r = RawVolume {
            hint_system: true,
            mount_points: vec!["/mnt/data".to_owned()],
            ..stick("/b/sdb1", "/d/sdb")
        };
        assert!(!classify(&r).expect("listed").removable);
    }

    /// The disk the console started from is on USB (udisks: no `HintSystem`): neither its partitions
    /// of the OS nor the one left over is offered, mounted or ejected.
    #[test]
    fn the_disk_the_system_started_from_is_never_offered_on_usb_either() {
        let part = |n: u8, fs: &str, mounts: &[&str]| RawVolume {
            system: SystemUse::Yes,
            mount_points: mounts.iter().map(|m| (*m).to_owned()).collect(),
            ..raw(&format!("/b/sdb{n}"), "/d/sdb", fs)
        };
        let deployed = "/sysroot/ostree/deploy/default/var";
        let s = storage(vec![
            part(1, "vfat", &["/boot/efi"]),
            part(2, "ext4", &["/var", deployed, "/sysroot", "/etc"]),
            part(3, "exfat", &[]),
        ]);
        s.refresh().expect("refresh");
        assert!(s.list().is_empty(), "{:?}", s.list());
        for id in ["/b/sdb1", "/b/sdb2", "/b/sdb3"] {
            assert_ne!(s.eject(id, || ()), Status::Ok, "{id}");
        }
        assert_eq!(s.udisks.calls(), Vec::<String>::new());
    }

    #[test]
    fn a_stick_is_mounted_and_ejected_when_the_systems_disks_are_not_known() {
        let s = storage(vec![RawVolume {
            system: SystemUse::Unknown,
            ..stick("/b/sdb1", "/d/sdb")
        }]);
        s.refresh().expect("refresh");
        assert!(s.list()[0].mounted);
        assert_eq!(s.eject("/b/sdb1", || ()), Status::Ok);
    }

    #[test]
    fn an_unknown_filesystem_is_listed_unmounted_as_unknown() {
        let v = classify(&raw("/b/sdb1", "/d/sdb", "f2fs")).expect("listed");
        assert_eq!(v.filesystem, "unknown");
        assert!(!v.mounted);
        assert_eq!(v.mount_point, "");
        assert_eq!(v.free_bytes, 0);
    }

    #[test]
    fn the_five_contract_filesystems_are_known() {
        for fs in ["ext4", "btrfs", "exfat", "vfat", "ntfs"] {
            assert_eq!(filesystem_of(fs), fs);
        }
        assert_eq!(FILESYSTEMS.len(), 5);
        assert_eq!(filesystem_of("xfs"), "unknown");
        assert_eq!(filesystem_of("ext3"), "unknown");
    }

    #[test]
    fn the_filesystems_own_uuid_is_passed_on_and_empty_when_unknown() {
        let mut r = stick("/b/sdb1", "/d/sdb");
        assert_eq!(classify(&r).expect("listed").fs_uuid, "");
        r.fs_uuid = "6257-3969".to_owned();
        assert_eq!(classify(&r).expect("listed").fs_uuid, "6257-3969");
    }

    #[test]
    fn the_os_itself_ignored_devices_and_drive_less_devices_are_not_listed() {
        assert!(classify(&internal("/b/sda2", "xfs", "/")).is_none());
        assert!(classify(&internal("/b/sda1", "vfat", "/boot/efi")).is_none());
        assert!(classify(&internal("/b/sda4", "ext4", "")).is_none());
        let ignored = RawVolume {
            hint_ignore: true,
            ..stick("/b/sdb1", "/d/sdb")
        };
        assert!(classify(&ignored).is_none());
        let loopdev = RawVolume {
            drive: String::new(),
            ..stick("/b/loop0", "")
        };
        assert!(classify(&loopdev).is_none());
    }

    #[test]
    fn free_space_is_reported_only_while_mounted() {
        let mut r = stick("/b/sdb1", "/d/sdb");
        r.free_bytes = 123;
        assert_eq!(classify(&r).expect("listed").free_bytes, 0);
        r.mount_points = vec!["/run/media/x/STICK".to_owned()];
        let v = classify(&r).expect("listed");
        assert!(v.mounted);
        assert_eq!(v.free_bytes, 123);
        assert_eq!(v.size_bytes, 8_000_000_000);
    }

    #[test]
    fn partitions_of_one_stick_share_the_drive_and_other_sticks_do_not() {
        let list = listed(&[
            stick("/b/sdb1", "/d/sdb"),
            stick("/b/sdb2", "/d/sdb"),
            raw("/b/sdb3", "/d/sdb", "f2fs"),
            stick("/b/sdc1", "/d/sdc"),
        ]);
        let drives: Vec<&str> = list.iter().map(|v| v.drive.as_str()).collect();
        assert_eq!(drives, ["/d/sdb", "/d/sdb", "/d/sdb", "/d/sdc"]);
    }

    #[test]
    fn the_label_falls_back_to_the_model_then_to_usb_drive() {
        let mut r = raw("/b/sdb1", "/d/sdb", "vfat");
        assert_eq!(classify(&r).expect("listed").label, "USB drive");
        r.model = " SanDisk Ultra ".to_owned();
        assert_eq!(classify(&r).expect("listed").label, "SanDisk Ultra");
        r.label = "  PHOTOS ".to_owned();
        assert_eq!(classify(&r).expect("listed").label, "PHOTOS");
    }

    #[test]
    fn internal_volumes_come_first_then_by_id() {
        let list = listed(&[
            stick("/b/sdc1", "/d/sdc"),
            stick("/b/sdb1", "/d/sdb"),
            internal("/b/sda3", "ext4", "/mnt/games"),
        ]);
        let ids: Vec<&str> = list.iter().map(|v| v.id.as_str()).collect();
        assert_eq!(ids, ["/b/sda3", "/b/sdb1", "/b/sdc1"]);
    }

    // ---- mounting and VolumeAdded

    fn storage(volumes: Vec<RawVolume>) -> Storage<FakeUdisks> {
        Storage::new(FakeUdisks::new(volumes))
    }

    #[test]
    fn volumes_present_at_start_are_mounted_but_not_announced_as_added() {
        let s = storage(vec![stick("/b/sdb1", "/d/sdb")]);
        let changes = s.refresh().expect("refresh");
        assert!(changes.added.is_empty());
        assert!(changes.changed);
        let v = &s.list()[0];
        assert!(v.mounted, "mounted at start");
        assert!(v.free_bytes > 0);
    }

    #[test]
    fn a_hot_plugged_volume_is_added_once_and_announced_already_mounted() {
        let s = storage(vec![]);
        s.refresh().expect("first");
        s.udisks.plug(stick("/b/sdb1", "/d/sdb"));
        let changes = s.refresh().expect("second");
        assert_eq!(changes.added, ["/b/sdb1"]);
        assert!(changes.changed);
        assert!(s.list()[0].mounted, "the list already shows it mounted");
        let again = s.refresh().expect("third");
        assert!(!again.any(), "nothing new: {again:?}");
    }

    /// The options each filesystem of the contract is mounted with (ADR-048 A42.3).
    #[test]
    fn each_filesystem_is_mounted_with_its_options() {
        let shared = "nosuid,nodev,noexec,gid=960,dmask=0002,fmask=0133";
        for (fs, want) in [
            ("ext4", "nosuid,nodev,noexec"),
            ("btrfs", "nosuid,nodev,noexec"),
            ("exfat", shared),
            ("vfat", shared),
            ("ntfs", shared),
        ] {
            let s = storage(vec![raw("/b/sdb1", "/d/sdb", fs)]);
            s.refresh().expect("refresh");
            assert_eq!(s.udisks.calls(), [format!("mount:/b/sdb1:{want}")], "{fs}");
        }
    }

    /// A filesystem without owners takes its modes from the mount options alone, so one added to
    /// the table without both masks would open its files or close its folders.
    #[test]
    fn every_filesystem_without_owners_sets_both_masks_with_and_without_the_group() {
        for fs in FILESYSTEMS {
            for gid in [Some(960), None] {
                let options = mount_options(fs, gid);
                let has = |key: &str| options.split(',').any(|o| o.starts_with(key));
                let owners = matches!(fs.name, "ext4" | "btrfs");
                assert_eq!(fs.owners, owners, "{}", fs.name);
                assert_eq!(has("dmask="), !owners, "{} {options}", fs.name);
                assert_eq!(has("fmask="), !owners, "{} {options}", fs.name);
                assert_eq!(has("gid="), !owners && gid.is_some(), "{options}");
                assert!(options.starts_with(SAFE_OPTIONS), "{options}");
            }
        }
    }

    #[test]
    fn without_the_media_group_the_drive_is_still_mounted() {
        let s = storage(vec![stick("/b/sdb1", "/d/sdb")]);
        s.udisks.set_media_gid(None);
        s.refresh().expect("refresh");
        assert_eq!(
            s.udisks.calls(),
            ["mount:/b/sdb1:nosuid,nodev,noexec,dmask=0002,fmask=0133"]
        );
        assert!(s.list()[0].mounted);
    }

    #[test]
    fn unknown_filesystems_internal_disks_and_mounted_volumes_are_never_mounted() {
        let mut already = stick("/b/sdd1", "/d/sdd");
        already.mount_points = vec!["/run/media/x/A".to_owned()];
        let s = storage(vec![
            raw("/b/sdb1", "/d/sdb", "f2fs"),
            internal("/b/sda3", "ext4", ""),
            already,
        ]);
        s.refresh().expect("refresh");
        assert_eq!(s.udisks.calls(), Vec::<String>::new());
    }

    #[test]
    fn a_hot_plugged_unsupported_volume_is_announced_but_not_mounted() {
        let s = storage(vec![]);
        s.refresh().expect("first");
        s.udisks.plug(raw("/b/sdb1", "/d/sdb", "f2fs"));
        let changes = s.refresh().expect("second");
        assert_eq!(changes.added, ["/b/sdb1"]);
        assert_eq!(s.udisks.calls(), Vec::<String>::new());
        assert!(!s.list()[0].mounted);
    }

    #[test]
    fn a_failed_mount_is_not_retried_on_every_refresh() {
        let s = storage(vec![]);
        s.refresh().expect("first");
        s.udisks.refuse_mount("/b/sdb1");
        s.udisks.plug(stick("/b/sdb1", "/d/sdb"));
        s.refresh().expect("second");
        s.refresh().expect("third");
        assert_eq!(s.udisks.calls().len(), 1);
        assert!(!s.list()[0].mounted);
    }

    #[test]
    fn a_volume_that_leaves_and_comes_back_is_a_new_hot_plug() {
        let s = storage(vec![]);
        s.refresh().expect("first");
        s.udisks.plug(stick("/b/sdb1", "/d/sdb"));
        s.refresh().expect("plugged");
        s.udisks.set(vec![]);
        let gone = s.refresh().expect("unplugged");
        assert!(gone.changed && gone.added.is_empty());
        s.udisks.plug(stick("/b/sdb1", "/d/sdb"));
        let back = s.refresh().expect("plugged again");
        assert_eq!(back.added, ["/b/sdb1"]);
        assert_eq!(s.udisks.calls().len(), 2, "mounted again");
    }

    #[test]
    fn another_drive_under_the_same_device_name_is_a_new_hot_plug() {
        let drive = |uuid: &str| RawVolume {
            fs_uuid: uuid.to_owned(),
            ..stick("/b/sdb1", "/d/sdb")
        };
        let s = storage(vec![]);
        s.refresh().expect("first");
        s.udisks.plug(drive("A"));
        s.refresh().expect("plugged");
        // No refresh between the two: udisks' signals are debounced.
        s.udisks.set(vec![drive("B")]);
        let swapped = s.refresh().expect("swapped");
        assert_eq!(swapped.added, ["/b/sdb1"]);
        assert!(s.list()[0].mounted, "the second drive is mounted too");
    }

    #[test]
    fn an_internal_disk_appearing_later_is_not_announced() {
        let s = storage(vec![]);
        s.refresh().expect("first");
        s.udisks.plug(internal("/b/sda3", "ext4", "/mnt/games"));
        let changes = s.refresh().expect("second");
        assert!(changes.added.is_empty());
        assert!(changes.changed);
    }

    #[test]
    fn listing_is_not_blocked_while_a_mount_runs() {
        use std::sync::{mpsc, Arc, Weak};
        use std::time::Duration;

        /// A udisks whose mount asks the storage for its list from another thread.
        struct Probe {
            fake: FakeUdisks,
            storage: Mutex<Weak<Storage<Probe>>>,
            answered: Mutex<Option<bool>>,
        }
        impl Udisks for Probe {
            fn volumes(&self) -> Result<Vec<RawVolume>, String> {
                self.fake.volumes()
            }
            fn media_gid(&self) -> Option<u32> {
                self.fake.media_gid()
            }
            fn mount(&self, id: &str, options: &str) -> Result<(), String> {
                let storage = self.storage.lock().expect("lock").upgrade().expect("alive");
                let (tx, rx) = mpsc::channel();
                std::thread::spawn(move || {
                    let _ = storage.list();
                    let _ = tx.send(());
                });
                let ok = rx.recv_timeout(Duration::from_secs(2)).is_ok();
                *self.answered.lock().expect("lock") = Some(ok);
                self.fake.mount(id, options)
            }
            fn unmount(&self, id: &str) -> Result<(), UnmountError> {
                self.fake.unmount(id)
            }
            fn power_off(&self, id: &str) -> Result<(), String> {
                self.fake.power_off(id)
            }
            fn drives(&self) -> Result<Vec<RawDrive>, String> {
                self.fake.drives()
            }
            fn can_format(&self, filesystem: &str) -> Result<bool, String> {
                self.fake.can_format(filesystem)
            }
            fn erase(&self, disk: &str, table: Table) -> Result<(), EraseError> {
                self.fake.erase(disk, table)
            }
            fn make_filesystem(
                &self,
                disk: &str,
                table: Table,
                filesystem: &str,
                label: &str,
            ) -> Result<String, String> {
                self.fake.make_filesystem(disk, table, filesystem, label)
            }
        }

        let storage = Arc::new(Storage::new(Probe {
            fake: FakeUdisks::new(vec![stick("/b/sdb1", "/d/sdb")]),
            storage: Mutex::new(Weak::new()),
            answered: Mutex::new(None),
        }));
        *storage.udisks.storage.lock().expect("lock") = Arc::downgrade(&storage);
        storage.refresh().expect("refresh");
        assert_eq!(
            *storage.udisks.answered.lock().expect("lock"),
            Some(true),
            "list() waited for the mount"
        );
    }

    // ---- eject

    #[test]
    fn eject_unmounts_powers_off_and_the_volume_leaves() {
        let s = storage(vec![stick("/b/sdb1", "/d/sdb")]);
        s.refresh().expect("start");
        assert_eq!(s.eject("/b/sdb1", || ()), Status::Ok);
        assert_eq!(
            s.udisks.calls()[1..],
            ["unmount:/b/sdb1".to_owned(), "power-off:/b/sdb1".to_owned()]
        );
        let changes = s.refresh().expect("after");
        assert!(changes.changed);
        assert!(s.list().is_empty());
    }

    #[test]
    fn the_drive_is_listed_unmounted_before_it_is_powered_off() {
        let s = storage(vec![
            stick("/b/sdb1", "/d/sdb"),
            stick("/b/sdb2", "/d/sdb"),
            stick("/b/sdc1", "/d/sdc"),
        ]);
        s.refresh().expect("start");
        let mut between = None;
        let status = s.eject("/b/sdb1", || between = Some((s.list(), s.udisks.calls())));
        assert_eq!(status, Status::Ok);
        let (list, calls) = between.expect("told between unmount and power-off");
        let mounted: Vec<bool> = list.iter().map(|v| v.mounted).collect();
        assert_eq!(mounted, [false, false, true], "{list:?}");
        assert_eq!((list[0].mount_point.as_str(), list[0].free_bytes), ("", 0));
        assert!(
            !calls.iter().any(|c| c.starts_with("power-off")),
            "{calls:?}"
        );
    }

    #[test]
    fn a_failed_power_off_leaves_the_drive_listed_unmounted() {
        let s = storage(vec![stick("/b/sdb1", "/d/sdb")]);
        s.refresh().expect("start");
        s.udisks.fail_power_off();
        let mut told = 0;
        assert_eq!(s.eject("/b/sdb1", || told += 1), Status::Failed);
        assert_eq!(told, 1);
        assert!(!s.list()[0].mounted);
        let after = s.refresh().expect("after");
        assert!(!after.any(), "said already: {after:?}");
        assert!(!s.list()[0].mounted, "not mounted again");
    }

    #[test]
    fn a_busy_volume_stays_mounted_and_listed() {
        let s = storage(vec![stick("/b/sdb1", "/d/sdb")]);
        s.refresh().expect("start");
        s.udisks.set_busy("/b/sdb1", true);
        assert_eq!(
            s.eject("/b/sdb1", || panic!("nothing changed")),
            Status::Busy
        );
        assert!(!s.udisks.calls().iter().any(|c| c.starts_with("power-off")));
        s.refresh().expect("after");
        assert!(s.list()[0].mounted);
    }

    #[test]
    fn a_busy_second_partition_brings_the_first_back() {
        let s = storage(vec![stick("/b/sdb1", "/d/sdb"), stick("/b/sdb2", "/d/sdb")]);
        s.refresh().expect("start");
        s.udisks.set_busy("/b/sdb2", true);
        assert_eq!(s.eject("/b/sdb1", || ()), Status::Busy);
        s.refresh().expect("after");
        assert!(s.list().iter().all(|v| v.mounted), "{:?}", s.list());
        let calls = s.udisks.calls();
        assert!(!calls.iter().any(|c| c.starts_with("power-off")));
        let first: Vec<&String> = calls
            .iter()
            .filter(|c| c.starts_with("mount:/b/sdb1:"))
            .collect();
        assert_eq!(first.len(), 2, "{calls:?}");
        assert_eq!(first[0], first[1], "back with the options it had");
    }

    #[test]
    fn eject_takes_every_partition_of_the_drive_off_together() {
        let s = storage(vec![stick("/b/sdb1", "/d/sdb"), stick("/b/sdb2", "/d/sdb")]);
        s.refresh().expect("start");
        assert_eq!(s.eject("/b/sdb2", || ()), Status::Ok);
        let calls = s.udisks.calls();
        assert_eq!(calls.iter().filter(|c| c.starts_with("unmount")).count(), 2);
        assert_eq!(
            calls.iter().filter(|c| c.starts_with("power-off")).count(),
            1
        );
    }

    #[test]
    fn an_ejected_volume_is_not_mounted_again_by_the_next_refresh() {
        // The drive is still there between the unmount and the power-off completing; udisks
        // signals that arrive then must not mount it again.
        let s = storage(vec![stick("/b/sdb1", "/d/sdb")]);
        s.refresh().expect("start");
        let mut pulled = stick("/b/sdb1", "/d/sdb");
        pulled.mount_points.clear();
        s.udisks.set(vec![pulled]);
        s.refresh().expect("unmounted by someone else");
        assert_eq!(
            s.udisks.calls().len(),
            1,
            "no second mount: {:?}",
            s.udisks.calls()
        );
    }

    #[test]
    fn eject_statuses_for_bad_ids_internal_and_unsupported_volumes() {
        let s = storage(vec![
            internal("/b/sda3", "ext4", "/mnt/games"),
            raw("/b/sdb1", "/d/sdb", "f2fs"),
        ]);
        s.refresh().expect("start");
        assert_eq!(s.eject("", || ()), Status::Invalid);
        assert_eq!(s.eject("/b/nope", || ()), Status::UnknownVolume);
        assert_eq!(s.eject("/b/sda3", || ()), Status::Failed);
        assert_eq!(s.eject("/b/sdb1", || ()), Status::Unsupported);
        assert!(s.udisks.calls().is_empty());
    }

    #[test]
    fn status_strings_are_the_contracts() {
        assert_eq!(Status::Ok.as_str(), "ok");
        assert_eq!(Status::UnknownVolume.as_str(), "unknown-volume");
        assert_eq!(Status::Busy.as_str(), "busy");
        assert_eq!(Status::Unsupported.as_str(), "unsupported");
        assert_eq!(Status::Invalid.as_str(), "invalid");
        assert_eq!(Status::Failed.as_str(), "failed");
    }
}
