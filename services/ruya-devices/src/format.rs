//! Formatting a removable drive (`Storage.Format`, RUY-56): the whole drive is erased and gets one
//! partition with one empty filesystem. This is the one place in RuyaOS that erases a disk on
//! purpose, so everything that is not certain is refused.
//!
//! A drive is chosen by a token, which stands for a [`Snapshot`]: the udisks drive and its one disk, the
//! kernel's `diskseq` (a new number each time a disk is attached), serial, size and every partition.
//! The drive is read again and compared at the call, before the unmount and right before the erase.
//! What stays open is the moment between the last comparison and udisks opening the device: it
//! cannot be closed over D-Bus. The `diskseq` is compared once more before the partition is made.
//!
//! The rules are here and know no D-Bus: who may ask is `dbus.rs`, with [`admin_rule`]; the calls to
//! udisks2 are `udisks.rs`; the volumes' side of it (unmounting, the mark that keeps other calls
//! away, mounting the new volume) is `storage.rs`.

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex, MutexGuard};

use crate::blockdev::SystemUse;
use crate::log;
use crate::pairing::is_format_char;
use crate::storage::{
    classify, drive_name, removable_drive, After, Changes, RawVolume, Storage, Udisks, UnmountError,
};

/// What can be made. exFAT holds games and files of any size, and every PC reads it; the tools of
/// others are not all in the image, and ext4 and btrfs cannot hold a games folder (ADR-048 A42.2).
pub const EXFAT: &str = "exfat";
/// An exFAT label's length in UTF-16 units.
pub const MAX_LABEL: usize = 11;
/// Below this there is no room for the partition's alignment and a filesystem.
const MIN_BYTES: u64 = 16 << 20;
/// An MBR counts 32-bit sectors: 2 TiB.
const MAX_DOS_BYTES: u64 = 2 << 40;

/// The contract's strings.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    Invalid,
    Unsupported,
    Changed,
    NotRemovable,
    SystemDrive,
    ReadOnly,
    Busy,
    Forbidden,
    PinRequired,
    WrongPin,
    LockedOut,
    Failed,
}

impl Status {
    pub const ALL: [Status; 13] = [
        Status::Ok,
        Status::Invalid,
        Status::Unsupported,
        Status::Changed,
        Status::NotRemovable,
        Status::SystemDrive,
        Status::ReadOnly,
        Status::Busy,
        Status::Forbidden,
        Status::PinRequired,
        Status::WrongPin,
        Status::LockedOut,
        Status::Failed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::Invalid => "invalid",
            Status::Unsupported => "unsupported",
            Status::Changed => "changed",
            Status::NotRemovable => "not-removable",
            Status::SystemDrive => "system-drive",
            Status::ReadOnly => "read-only",
            Status::Busy => "busy",
            Status::Forbidden => "forbidden",
            Status::PinRequired => "pin-required",
            Status::WrongPin => "wrong-pin",
            Status::LockedOut => "locked-out",
            Status::Failed => "failed",
        }
    }
}

// --- what a drive is --------------------------------------------------------------------------------

/// One partition of a disk.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawPartition {
    /// The udisks object path of its block device.
    pub id: String,
    pub offset: u64,
    pub size_bytes: u64,
    /// The type and UUID of what is on it.
    pub content: String,
    /// An extended partition: it only holds the others.
    pub container: bool,
}

/// A whole-disk block device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawDisk {
    /// The udisks object path of its block device.
    pub id: String,
    pub size_bytes: u64,
    /// The kernel's number of this attachment; `None` when it cannot be read.
    pub diskseq: Option<u64>,
    pub hint_system: bool,
    pub hint_ignore: bool,
    pub read_only: bool,
    pub system: SystemUse,
    /// Whether a mapped device (LUKS, LVM, RAID) stands on it; `None` when it cannot be read.
    pub held: Option<bool>,
    /// The type and UUID of what is on the disk itself, "" for nothing or a partition table.
    pub content: String,
    pub partitions: Vec<RawPartition>,
}

/// What udisks and the kernel say about one drive.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawDrive {
    /// The udisks object path of the drive.
    pub id: String,
    /// Vendor and model, joined.
    pub model: String,
    /// Serial number and WWN.
    pub serial: String,
    pub wwn: String,
    pub removable: bool,
    /// `ConnectionBus`.
    pub bus: String,
    /// A drive for discs.
    pub optical: bool,
    /// Its whole-disk block devices: one, unless the same disk is reached twice.
    pub disks: Vec<RawDisk>,
    /// Its filesystems, as `Udisks::volumes` gives them.
    pub volumes: Vec<RawVolume>,
}

impl RawDrive {
    fn has_medium(&self) -> bool {
        self.disks.iter().any(|d| d.size_bytes > 0)
    }

    fn removable(&self) -> bool {
        self.disks
            .iter()
            .all(|d| removable_drive(d.hint_system, self.removable, &self.bus))
    }

    /// The partitions (or the content of a disk without any) that ListVolumes does not show.
    fn other_partitions(&self) -> usize {
        let shown: Vec<String> = self.listed_volumes();
        let hidden = |id: &str| !shown.iter().any(|s| s == id);
        self.disks
            .iter()
            .map(|disk| {
                let parts = disk.partitions.iter();
                let others = parts.filter(|p| !p.container && hidden(&p.id)).count();
                let bare = disk.partitions.is_empty() && !disk.content.is_empty();
                others + usize::from(bare && hidden(&disk.id))
            })
            .sum()
    }

    fn listed_volumes(&self) -> Vec<String> {
        let mut ids: Vec<String> = self
            .volumes
            .iter()
            .filter_map(classify)
            .map(|v| v.id)
            .collect();
        ids.sort();
        ids
    }
}

/// What a token stands for: this drive, attached this once, with these partitions.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Snapshot {
    drive: String,
    serial: String,
    wwn: String,
    disk: String,
    diskseq: u64,
    size_bytes: u64,
    content: String,
    partitions: Vec<RawPartition>,
}

impl Snapshot {
    /// Whether `now` is the same drive on the same attachment, whatever is on it.
    fn same_attachment(&self, now: &Snapshot) -> bool {
        let blank = |s: &Snapshot| Snapshot {
            content: String::new(),
            partitions: Vec::new(),
            ..s.clone()
        };
        blank(self) == blank(now)
    }
}

/// Every rule about the drive itself: its snapshot when it may be formatted, or the refusal.
pub fn examine(drive: &RawDrive) -> Result<Snapshot, Status> {
    if drive.optical || !drive.removable() {
        return Err(Status::NotRemovable);
    }
    if drive.disks.iter().any(|d| d.system != SystemUse::No) {
        return Err(Status::SystemDrive);
    }
    let [disk] = drive.disks.as_slice() else {
        return Err(Status::Unsupported);
    };
    match disk.held {
        Some(false) => {}
        Some(true) => return Err(Status::Busy),
        None => return Err(Status::Failed),
    }
    if disk.read_only {
        return Err(Status::ReadOnly);
    }
    if disk.size_bytes < MIN_BYTES {
        return Err(Status::Unsupported);
    }
    let mut partitions = disk.partitions.clone();
    partitions.sort_by(|a, b| a.id.cmp(&b.id));
    Ok(Snapshot {
        drive: drive.id.clone(),
        serial: drive.serial.clone(),
        wwn: drive.wwn.clone(),
        disk: disk.id.clone(),
        // Without it two attachments cannot be told apart.
        diskseq: disk.diskseq.ok_or(Status::Failed)?,
        size_bytes: disk.size_bytes,
        content: disk.content.clone(),
        partitions,
    })
}

// --- what is asked ----------------------------------------------------------------------------------

/// The arguments alone. A label is checked here, not left to mkfs: that would refuse it only after the
/// drive is erased.
pub fn check_request(
    token: &str,
    filesystem: &str,
    label: &str,
    args: usize,
) -> Result<(), Status> {
    if args > 0 || token.is_empty() || filesystem.is_empty() || !valid_label(label) {
        return Err(Status::Invalid);
    }
    if filesystem != EXFAT {
        return Err(Status::Unsupported);
    }
    Ok(())
}

fn valid_label(label: &str) -> bool {
    (1..=MAX_LABEL).contains(&label.encode_utf16().count())
        && !label
            .chars()
            .any(|c| c.is_control() || is_format_char(c) || matches!(c, '/' | '\\'))
        && !label.trim().is_empty()
        // It becomes the name of the mount point.
        && !matches!(label, "." | "..")
}

/// A profile of Profiles1, as far as the rule needs it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Profile {
    pub id: String,
    pub admin: bool,
    pub has_pin: bool,
}

/// Whether the PIN is still to be checked.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Admin {
    Allowed,
    CheckPin,
}

/// Who may format: root; and the user this service runs as (`own`, the shell) for the active profile,
/// which must be an admin and the one that is named. `profiles`: the active profile's id and all
/// profiles, `None` without an answer. A PIN that is missing is only said once the drive may be
/// formatted, so this leaves it to the caller.
pub fn admin_rule(
    caller: Option<u32>,
    own: Option<u32>,
    profiles: Option<&(String, Vec<Profile>)>,
    admin_id: &str,
) -> Result<Admin, Status> {
    match caller {
        Some(0) => return Ok(Admin::Allowed),
        Some(uid) if Some(uid) == own => {}
        _ => return Err(Status::Forbidden),
    }
    let (active, all) = profiles.ok_or(Status::Forbidden)?;
    let named = all
        .iter()
        .find(|p| !p.id.is_empty() && p.id == *active && p.id == admin_id)
        .ok_or(Status::Forbidden)?;
    match (named.admin, named.has_pin) {
        (false, _) => Err(Status::Forbidden),
        (true, true) => Ok(Admin::CheckPin),
        (true, false) => Ok(Admin::Allowed),
    }
}

/// Profiles1.VerifyAdmin's answer as ours; what is not known is a no.
pub fn pin_status(status: &str) -> Status {
    match status {
        "ok" => Status::Ok,
        "wrong-pin" => Status::WrongPin,
        "locked-out" => Status::LockedOut,
        "pin-required" => Status::PinRequired,
        // A PIN that is no PIN: not 4 to 6 digits.
        "invalid" => Status::Invalid,
        _ => Status::Forbidden,
    }
}

// --- the calls to udisks ----------------------------------------------------------------------------

/// Why an erase did not end well.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EraseError {
    /// udisks did not take the call: nothing was written.
    Refused(String),
    /// It failed on the way: the drive has to be taken as erased.
    Failed(String),
}

/// The partition table of the erased disk, and what the partition in it is marked as.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Table {
    Dos,
    Gpt,
}

impl Table {
    fn for_size(bytes: u64) -> Table {
        if bytes > MAX_DOS_BYTES {
            Table::Gpt
        } else {
            Table::Dos
        }
    }

    /// udisks' name of it.
    pub fn name(self) -> &'static str {
        match self {
            Table::Dos => "dos",
            Table::Gpt => "gpt",
        }
    }

    /// The type of a partition with exFAT or NTFS, which Windows goes by.
    pub fn data_partition(self) -> &'static str {
        match self {
            Table::Dos => "0x07",
            Table::Gpt => "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7",
        }
    }
}

// --- the service's side -----------------------------------------------------------------------------

/// One row of ListFormatDrives.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FormatDrive {
    pub drive: String,
    pub token: String,
    pub name: String,
    pub size_bytes: u64,
    pub volumes: Vec<String>,
    pub other_partitions: usize,
    /// [`EXFAT`] can be made here.
    pub exfat: bool,
    pub refused: Option<Status>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum State {
    #[default]
    Idle,
    Working,
    Ok,
    Failed,
}

impl State {
    pub fn as_str(self) -> &'static str {
        match self {
            State::Idle => "idle",
            State::Working => "working",
            State::Ok => "ok",
            State::Failed => "failed",
        }
    }
}

/// GetFormat.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Report {
    pub state: State,
    pub drive: String,
    pub reason: Option<Status>,
    pub erased: bool,
    pub volume: String,
}

/// A format that was started: [`Formats::run`] does it.
#[derive(Debug)]
pub struct Job {
    chosen: Snapshot,
    label: String,
    /// The volumes ListVolumes shows of the drive, for who still reads them.
    pub volumes: Vec<String>,
}

#[derive(Default)]
struct Inner {
    /// By drive: the token and what it stands for.
    tokens: BTreeMap<String, (String, Snapshot)>,
    report: Report,
}

/// 16 bytes nobody can guess, `None` when there are none to be had.
pub type Entropy = Box<dyn Fn() -> Option<[u8; 16]> + Send + Sync>;

pub struct Formats<U: Udisks> {
    storage: Arc<Storage<U>>,
    entropy: Entropy,
    eraser: Eraser,
    inner: Mutex<Inner>,
}

/// How a run went on: the new volume, or why not and whether the erase had begun.
type Ended = Result<String, (Status, bool)>;

/// What erases a drive. Without one no drive can be formatted: `ListFormatDrives` gives no token and
/// `Format` answers `unsupported` before it asks for a PIN or unmounts anything.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Eraser {
    /// The console, until it has `ruya-drive-format` (ADR-070): polkit refuses `ruya-shell` every erase.
    Missing,
    /// `Udisks::erase` and `Udisks::make_filesystem`: the fake of `--session` and the tests.
    Udisks,
}

impl<U: Udisks> Formats<U> {
    pub fn new(storage: Arc<Storage<U>>, entropy: Entropy, eraser: Eraser) -> Self {
        Formats {
            storage,
            entropy,
            eraser,
            inner: Mutex::default(),
        }
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn report(&self) -> Report {
        self.lock().report.clone()
    }

    fn can_make(&self) -> bool {
        if self.eraser == Eraser::Missing {
            return false;
        }
        self.storage
            .udisks()
            .can_format(EXFAT)
            .unwrap_or_else(|err| {
                log::warn(&format!("udisks2 does not say what it can format: {err}"));
                false
            })
    }

    /// Blocks (udisks2 is read), as everything here but [`Formats::report`].
    pub fn list(&self) -> Vec<FormatDrive> {
        let mut drives = match self.storage.udisks().drives() {
            Ok(drives) => drives,
            Err(err) => {
                log::warn(&format!("reading udisks2 failed: {err}"));
                return Vec::new();
            }
        };
        drives.retain(|d| d.has_medium() && !d.optical && d.removable());
        drives.retain(|d| !d.disks.iter().any(|disk| disk.hint_ignore));
        drives.sort_by(|a, b| a.id.cmp(&b.id));
        let exfat = !drives.is_empty() && self.can_make();
        let mut inner = self.lock();
        let working = inner.report.state == State::Working;
        // A drive that left or changed takes its token along.
        let mut before = std::mem::take(&mut inner.tokens);
        let mut rows = Vec::new();
        for drive in &drives {
            let token = match examine(drive) {
                _ if working => Err(Status::Busy),
                Ok(_) if !exfat => Err(Status::Unsupported),
                Err(refused) => Err(refused),
                Ok(now) => {
                    let kept = before.remove(&drive.id).filter(|(_, was)| *was == now);
                    match kept.map(|(token, _)| token).or_else(|| self.new_token()) {
                        Some(token) => {
                            let held = (token.clone(), now);
                            inner.tokens.insert(drive.id.clone(), held);
                            Ok(token)
                        }
                        None => Err(Status::Failed),
                    }
                }
            };
            rows.push(FormatDrive {
                drive: drive.id.clone(),
                refused: token.as_ref().err().copied(),
                token: token.unwrap_or_default(),
                name: drive_name(&drive.model, true).to_owned(),
                size_bytes: drive.disks.iter().map(|d| d.size_bytes).max().unwrap_or(0),
                volumes: drive.listed_volumes(),
                other_partitions: drive.other_partitions(),
                exfat,
            });
        }
        rows
    }

    fn new_token(&self) -> Option<String> {
        let bytes = (self.entropy)()?;
        Some(bytes.iter().map(|b| format!("{b:02x}")).collect())
    }

    /// The drive as it is now, when it is still what `chosen` says and may be formatted.
    fn still(&self, chosen: &Snapshot) -> Result<RawDrive, Status> {
        let drives = self.storage.udisks().drives().map_err(|err| {
            log::warn(&format!("reading udisks2 failed: {err}"));
            Status::Failed
        })?;
        let drive = drives
            .into_iter()
            .find(|d| d.id == chosen.drive && d.has_medium())
            .ok_or(Status::Changed)?;
        if examine(&drive)? != *chosen {
            return Err(Status::Changed);
        }
        Ok(drive)
    }

    fn chosen(inner: &Inner, token: &str) -> Result<Snapshot, Status> {
        if inner.report.state == State::Working {
            return Err(Status::Busy);
        }
        let mut held = inner.tokens.values();
        held.find(|(own, _)| own == token)
            .map(|(_, snapshot)| snapshot.clone())
            .ok_or(Status::Changed)
    }

    /// Whether a format of this drive would start, so that a PIN is asked for only then.
    pub fn check(&self, token: &str) -> Result<(), Status> {
        if !self.can_make() {
            return Err(Status::Unsupported);
        }
        let chosen = Self::chosen(&self.lock(), token)?;
        self.still(&chosen)?;
        Ok(())
    }

    /// Takes the token and keeps every other call away from the drive. The caller has checked the
    /// arguments, the drive ([`Formats::check`]) and the admin.
    pub fn start(&self, token: &str, label: &str) -> Result<Job, Status> {
        let chosen = {
            let mut inner = self.lock();
            let chosen = Self::chosen(&inner, token)?;
            inner.tokens.clear();
            inner.report = Report {
                state: State::Working,
                drive: chosen.drive.clone(),
                ..Report::default()
            };
            chosen
        };
        Ok(Job {
            volumes: self.storage.begin_format(&chosen.drive),
            chosen,
            label: label.to_owned(),
        })
    }

    /// The format, start to end; may take minutes. What changed in the list of volumes comes back
    /// for the signals.
    pub fn run(&self, job: &Job) -> Changes {
        let drive = &job.chosen.drive;
        let mut unmounted = Vec::new();
        let ended = self.erase_and_make(job, &mut unmounted);
        if let Err((status, erased)) = &ended {
            let status = status.as_str();
            log::warn(&format!(
                "formatting {drive} ended: {status}, erased: {erased}"
            ));
        }
        let after = match &ended {
            Ok(_) => After::Made,
            Err((_, true)) => After::Erased,
            Err((_, false)) => After::Untouched(unmounted),
        };
        let changes = self.storage.end_format(drive, &after);
        let done = |state| Report {
            state,
            drive: drive.clone(),
            ..Report::default()
        };
        self.lock().report = match ended {
            Ok(volume) => Report {
                erased: true,
                volume,
                ..done(State::Ok)
            },
            Err((reason, erased)) => Report {
                reason: Some(reason),
                erased,
                ..done(State::Failed)
            },
        };
        changes.unwrap_or_else(|err| {
            log::warn(&format!("reading udisks2 failed: {err}"));
            Changes::default()
        })
    }

    /// `unmounted`: the volumes that have to be mounted again if nothing was erased.
    fn erase_and_make(&self, job: &Job, unmounted: &mut Vec<String>) -> Ended {
        let untouched = |status| (status, false);
        let udisks = self.storage.udisks();
        let chosen = &job.chosen;
        let drive = self.still(chosen).map_err(untouched)?;
        let mounted: Vec<&RawVolume> = drive
            .volumes
            .iter()
            .filter(|v| !v.mount_points.is_empty())
            .collect();
        self.storage
            .unmount_all(&mounted)
            .map_err(|err| match err {
                UnmountError::Busy => untouched(Status::Busy),
                UnmountError::Failed(_) => untouched(Status::Failed),
            })?;
        unmounted.extend(mounted.iter().map(|v| v.id.clone()));
        self.still(chosen).map_err(untouched)?;

        let table = Table::for_size(chosen.size_bytes);
        udisks.erase(&chosen.disk, table).map_err(|err| match err {
            EraseError::Refused(why) => {
                log::warn(&format!("udisks2 does not erase {}: {why}", chosen.disk));
                untouched(Status::Failed)
            }
            EraseError::Failed(why) => {
                log::warn(&format!("erasing {} failed: {why}", chosen.disk));
                (Status::Failed, true)
            }
        })?;
        self.same_disk(chosen).map_err(|status| (status, true))?;
        udisks
            .make_filesystem(&chosen.disk, table, EXFAT, &job.label)
            .map_err(|why| {
                log::warn(&format!("the filesystem on {} failed: {why}", chosen.disk));
                (Status::Failed, true)
            })
    }

    /// Whether the erased disk is still attached, and is the one that was erased.
    fn same_disk(&self, chosen: &Snapshot) -> Result<(), Status> {
        let drives = self.storage.udisks().drives().map_err(|_| Status::Failed)?;
        let now = drives
            .iter()
            .find(|d| d.id == chosen.drive && d.has_medium())
            .ok_or(Status::Failed)?;
        if !chosen.same_attachment(&examine(now)?) {
            return Err(Status::Changed);
        }
        Ok(())
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::storage::FakeUdisks;
    use std::sync::atomic::{AtomicU8, Ordering};

    fn part(n: u32, content: &str) -> RawPartition {
        RawPartition {
            id: format!("/b/sdb{n}"),
            offset: u64::from(n) << 20,
            size_bytes: 1 << 30,
            content: content.to_owned(),
            container: false,
        }
    }

    pub(crate) fn volume(id: &str, drive: &str, uuid: &str) -> RawVolume {
        RawVolume {
            id: id.to_owned(),
            drive: drive.to_owned(),
            label: "STICK".to_owned(),
            model: String::new(),
            id_type: "vfat".to_owned(),
            fs_uuid: uuid.to_owned(),
            size_bytes: 1 << 30,
            free_bytes: 0,
            hint_system: false,
            hint_ignore: false,
            drive_removable: true,
            bus: "usb".to_owned(),
            mount_points: Vec::new(),
            read_only: false,
            system: SystemUse::No,
        }
    }

    /// The stick `/d/sdb` on `/b/sdb` with these partitions.
    pub(crate) fn stick(partitions: Vec<RawPartition>) -> RawDrive {
        RawDrive {
            id: "/d/sdb".to_owned(),
            model: " Ruya Stick ".to_owned(),
            serial: "0001".to_owned(),
            wwn: String::new(),
            removable: true,
            bus: "usb".to_owned(),
            optical: false,
            disks: vec![RawDisk {
                id: "/b/sdb".to_owned(),
                size_bytes: 8 << 30,
                diskseq: Some(5),
                hint_system: false,
                hint_ignore: false,
                read_only: false,
                system: SystemUse::No,
                held: Some(false),
                content: String::new(),
                partitions,
            }],
            volumes: Vec::new(),
        }
    }

    struct Bench {
        storage: Arc<Storage<FakeUdisks>>,
        formats: Formats<FakeUdisks>,
    }

    impl Bench {
        /// The stick with two filesystems, both mounted, and a third partition nobody can read.
        fn new() -> Bench {
            let fake = FakeUdisks::new(vec![
                volume("/b/sdb1", "/d/sdb", "A"),
                volume("/b/sdb2", "/d/sdb", "B"),
            ]);
            fake.set_drives(vec![stick(vec![part(1, "A"), part(2, "B"), part(3, "")])]);
            Bench::of(fake)
        }

        fn of(fake: FakeUdisks) -> Bench {
            let storage = Arc::new(Storage::new(fake));
            storage.refresh().expect("refresh");
            let next = AtomicU8::new(1);
            let entropy = Box::new(move || Some([next.fetch_add(1, Ordering::Relaxed); 16]));
            Bench {
                formats: Formats::new(storage.clone(), entropy, Eraser::Udisks),
                storage,
            }
        }

        fn fake(&self) -> &FakeUdisks {
            self.storage.udisks()
        }

        fn row(&self) -> FormatDrive {
            self.formats.list().remove(0)
        }

        fn token(&self) -> String {
            let row = self.row();
            assert_eq!(row.refused, None);
            row.token
        }

        /// The calls since the volumes were mounted at the start.
        fn calls(&self) -> Vec<String> {
            let mounts = |c: &String| c.starts_with("mount:");
            self.fake().calls().into_iter().skip_while(mounts).collect()
        }

        fn job(&self) -> Job {
            let token = self.token();
            assert_eq!(self.formats.check(&token), Ok(()));
            self.formats.start(&token, "GAMES").expect("started")
        }

        fn run(&self) -> Report {
            self.formats.run(&self.job());
            self.formats.report()
        }

        fn mounted(&self) -> Vec<String> {
            let list = self.storage.list();
            let mounted = list.into_iter().filter(|v| v.mounted);
            mounted.map(|v| v.id).collect()
        }
    }

    fn failed(reason: Status, erased: bool) -> Report {
        Report {
            state: State::Failed,
            drive: "/d/sdb".to_owned(),
            reason: Some(reason),
            erased,
            volume: String::new(),
        }
    }

    const UNMOUNTS: [&str; 2] = ["unmount:/b/sdb1", "unmount:/b/sdb2"];

    #[test]
    fn a_format_unmounts_erases_and_makes_one_exfat_that_is_mounted_and_announced() {
        let b = Bench::new();
        let job = b.job();
        assert_eq!(job.volumes, ["/b/sdb1", "/b/sdb2"]);
        assert_eq!(b.formats.report().state, State::Working);
        let changes = b.formats.run(&job);
        let mount = "mount:/b/sdb1:nosuid,nodev,noexec,gid=960,dmask=0002,fmask=0133";
        let make = "make:/b/sdb:dos:exfat:GAMES";
        assert_eq!(
            b.calls(),
            [UNMOUNTS[0], UNMOUNTS[1], "erase:/b/sdb:dos", make, mount]
        );
        assert_eq!(changes.added, ["/b/sdb1"]);
        assert!(changes.changed);
        let want = Report {
            state: State::Ok,
            drive: "/d/sdb".to_owned(),
            reason: None,
            erased: true,
            volume: "/b/sdb1".to_owned(),
        };
        assert_eq!(b.formats.report(), want);
        assert_eq!(b.mounted(), ["/b/sdb1"]);
        assert_eq!(b.storage.list().len(), 1);
    }

    #[test]
    fn a_drive_an_mbr_cannot_address_gets_a_gpt() {
        assert_eq!(Table::for_size(2 << 40), Table::Dos);
        assert_eq!(Table::for_size((2 << 40) + 512), Table::Gpt);
    }

    // ---- the list

    #[test]
    fn the_list_names_the_whole_drive_and_counts_what_the_volumes_do_not_show() {
        let b = Bench::new();
        let row = b.row();
        assert_eq!(row.name, "Ruya Stick");
        assert_eq!(row.size_bytes, 8 << 30);
        assert_eq!(row.volumes, ["/b/sdb1", "/b/sdb2"]);
        assert_eq!(row.other_partitions, 1, "the one nobody can read");
        assert!(row.exfat);
        assert_eq!(row.token.len(), 32);
        assert_eq!(b.row().token, row.token, "the same drive keeps its token");
    }

    #[test]
    fn a_blank_an_encrypted_and_an_extended_drive_are_listed_for_what_they_are() {
        let others = |change: fn(&mut RawDisk)| {
            let mut drive = stick(Vec::new());
            change(&mut drive.disks[0]);
            let b = Bench::of(FakeUdisks::new(Vec::new()));
            b.fake().set_drives(vec![drive]);
            let row = b.row();
            assert!(row.volumes.is_empty() && !row.token.is_empty(), "{row:?}");
            row.other_partitions
        };
        assert_eq!(others(|_| {}), 0, "blank");
        assert_eq!(others(|d| d.content = "crypto_LUKS".to_owned()), 1);
        let extended = others(|d| {
            d.partitions = vec![part(1, ""), part(5, "")];
            d.partitions[0].container = true;
        });
        assert_eq!(
            extended, 1,
            "the container is not counted beside what it holds"
        );
    }

    #[test]
    fn internal_drives_empty_readers_and_disc_drives_are_not_listed() {
        let b = Bench::new();
        let changes: [fn(&mut RawDrive); 4] = [
            |d| d.disks[0].hint_system = true,
            |d| d.disks[0].size_bytes = 0,
            |d| d.optical = true,
            |d| d.disks[0].hint_ignore = true,
        ];
        for (n, change) in changes.into_iter().enumerate() {
            b.fake().set_drives(vec![stick(Vec::new())]);
            assert_eq!(b.formats.list().len(), 1);
            b.fake().change_drive("/d/sdb", change);
            assert!(b.formats.list().is_empty(), "{n}");
        }
    }

    // ---- the refusals

    /// Every refusal of the drive itself: in the list without a token, at the call, and when it comes up
    /// after the start; nothing is unmounted or erased.
    #[test]
    fn a_drive_that_may_not_be_formatted_is_refused_at_every_step() {
        type Change = fn(&mut RawDrive);
        let cases: [(Status, Change); 11] = [
            (Status::NotRemovable, |d| d.disks[0].hint_system = true),
            (Status::NotRemovable, |d| {
                d.removable = false;
                d.bus = "ata".to_owned();
            }),
            (Status::NotRemovable, |d| d.optical = true),
            (Status::SystemDrive, |d| d.disks[0].system = SystemUse::Yes),
            (Status::SystemDrive, |d| {
                d.disks[0].system = SystemUse::Unknown;
            }),
            (Status::Busy, |d| d.disks[0].held = Some(true)),
            (Status::Failed, |d| d.disks[0].held = None),
            (Status::ReadOnly, |d| d.disks[0].read_only = true),
            (Status::Unsupported, |d| d.disks.push(d.disks[0].clone())),
            (Status::Unsupported, |d| {
                d.disks[0].size_bytes = (16 << 20) - 1
            }),
            (Status::Failed, |d| d.disks[0].diskseq = None),
        ];
        for (n, (status, change)) in cases.into_iter().enumerate() {
            let b = Bench::new();
            let token = b.token();
            b.fake().change_drive("/d/sdb", change);
            assert_eq!(b.formats.check(&token), Err(status), "{n}");
            let job = b.formats.start(&token, "GAMES").expect("the token");
            b.formats.run(&job);
            assert_eq!(b.formats.report(), failed(status, false), "{n}");
            assert_eq!(b.calls(), Vec::<String>::new(), "{n} {status:?}");
            if status != Status::NotRemovable {
                let row = b.row();
                assert_eq!((row.refused, row.token.as_str()), (Some(status), ""), "{n}");
            }
        }
    }

    #[test]
    fn a_drive_that_is_not_the_chosen_one_any_more_is_changed() {
        type Change = fn(&mut RawDrive);
        let cases: [Change; 8] = [
            // The same stick by serial, size and UUIDs, plugged in again (or a copy of it).
            |d| d.disks[0].diskseq = Some(6),
            |d| d.serial = "0002".to_owned(),
            |d| d.wwn = "0x5".to_owned(),
            |d| d.disks[0].size_bytes += 512,
            |d| d.disks[0].id = "/b/sdc".to_owned(),
            |d| d.disks[0].content = "exfat".to_owned(),
            |d| d.disks[0].partitions[2].content = "D".to_owned(),
            |d| d.disks[0].partitions[0].offset += 512,
        ];
        for (n, change) in cases.into_iter().enumerate() {
            let b = Bench::new();
            let token = b.token();
            b.fake().change_drive("/d/sdb", change);
            assert_eq!(b.formats.check(&token), Err(Status::Changed), "{n}");
            let job = b.formats.start(&token, "GAMES").expect("the token");
            b.formats.run(&job);
            assert_eq!(b.formats.report(), failed(Status::Changed, false), "{n}");
            assert_eq!(b.calls(), Vec::<String>::new(), "{n}");
        }
        let b = Bench::new();
        let token = b.token();
        assert_eq!(b.formats.check("0f0f"), Err(Status::Changed), "never given");
        b.fake()
            .change_drive("/d/sdb", |d| d.disks[0].diskseq = Some(6));
        assert_ne!(b.token(), token, "another attachment, another token");
        assert_eq!(b.formats.check(&token), Err(Status::Changed));
        b.fake().set_drives(Vec::new());
        assert!(b.formats.list().is_empty());
        assert_eq!(b.formats.check(&token), Err(Status::Changed), "pulled");
    }

    #[test]
    fn a_swap_between_the_unmount_and_the_erase_formats_nothing() {
        let b = Bench::new();
        b.fake().after("unmount:/b/sdb2", |fake| {
            fake.change_drive("/d/sdb", |d| d.disks[0].diskseq = Some(6));
        });
        assert_eq!(b.run(), failed(Status::Changed, false));
        let calls = b.calls();
        assert_eq!(calls[..2], UNMOUNTS);
        assert!(!calls.iter().any(|c| c.starts_with("erase")), "{calls:?}");
        assert_eq!(
            b.mounted(),
            ["/b/sdb1", "/b/sdb2"],
            "the ones that are there now"
        );
    }

    #[test]
    fn a_swap_after_the_erase_gets_no_filesystem() {
        for (change, status) in [
            (Some(6), Status::Changed),
            // Pulled.
            (None, Status::Failed),
        ] {
            let b = Bench::new();
            b.fake().after("erase:", move |fake| match change {
                Some(_) => fake.change_drive("/d/sdb", |d| d.disks[0].diskseq = change),
                None => fake.set_drives(Vec::new()),
            });
            assert_eq!(b.run(), failed(status, true));
            assert_eq!(
                b.calls().last().map(String::as_str),
                Some("erase:/b/sdb:dos")
            );
        }
    }

    #[test]
    fn a_partition_in_use_keeps_the_drive_and_the_others_are_mounted_again() {
        let b = Bench::new();
        b.fake().set_busy("/b/sdb2", true);
        assert_eq!(b.run(), failed(Status::Busy, false));
        let calls = b.calls();
        assert_eq!(calls[..2], UNMOUNTS);
        assert!(calls[2].starts_with("mount:/b/sdb1:"), "{calls:?}");
        assert_eq!(calls.len(), 3);
        assert_eq!(b.mounted(), ["/b/sdb1", "/b/sdb2"]);
    }

    #[test]
    fn an_erase_udisks_does_not_take_leaves_the_drive_as_it_was() {
        let b = Bench::new();
        // The second one was ejected by hand: it is not mounted again.
        b.fake().unmount("/b/sdb2").expect("unmounted");
        b.fake()
            .fail_erase(EraseError::Refused("polkit".to_owned()));
        assert_eq!(b.run(), failed(Status::Failed, false));
        assert_eq!(b.mounted(), ["/b/sdb1"]);
    }

    #[test]
    fn a_failure_after_the_erase_says_so_and_mounts_nothing() {
        let b = Bench::new();
        b.fake()
            .fail_erase(EraseError::Failed("I/O error".to_owned()));
        assert_eq!(b.run(), failed(Status::Failed, true));
        assert_eq!(b.mounted(), Vec::<String>::new());

        let b = Bench::new();
        b.fake().fail_make();
        assert_eq!(b.run(), failed(Status::Failed, true));
        assert_eq!(b.storage.list().len(), 1, "what mkfs left is listed");
        assert_eq!(b.mounted(), Vec::<String>::new());
        b.storage.refresh().expect("refresh");
        assert_eq!(b.mounted(), Vec::<String>::new(), "nor by the next refresh");
    }

    #[test]
    fn without_mkfs_exfat_every_drive_is_unsupported() {
        let b = Bench::new();
        let token = b.token();
        b.fake().without_exfat();
        assert_eq!(b.formats.check(&token), Err(Status::Unsupported));
        let row = b.row();
        assert!(!row.exfat && row.token.is_empty());
        assert_eq!(row.refused, Some(Status::Unsupported));
    }

    /// The console without `ruya-drive-format` (ADR-070).
    #[test]
    fn without_an_eraser_nothing_is_formatted_and_nothing_unmounted() {
        let b = Bench::new();
        let entropy = Box::new(|| Some([7; 16]));
        let formats = Formats::new(b.storage.clone(), entropy, Eraser::Missing);
        let row = formats.list().remove(0);
        assert_eq!(row.refused, Some(Status::Unsupported));
        assert!(!row.exfat && row.token.is_empty());
        for token in ["", "07070707070707070707070707070707", &b.token()] {
            assert_eq!(formats.check(token), Err(Status::Unsupported), "{token}");
            assert!(formats.start(token, "GAMES").is_err(), "{token}");
        }
        assert_eq!(formats.report(), Report::default());
        assert_eq!(b.calls(), Vec::<String>::new());
        assert_eq!(b.mounted(), ["/b/sdb1", "/b/sdb2"]);
    }

    #[test]
    fn without_random_bytes_there_is_no_token() {
        let b = Bench::new();
        let formats = Formats::new(b.storage.clone(), Box::new(|| None), Eraser::Udisks);
        let row = formats.list().remove(0);
        assert_eq!(
            (row.refused, row.token.as_str()),
            (Some(Status::Failed), "")
        );
        assert_eq!(formats.check(""), Err(Status::Changed));
    }

    // ---- while a format runs

    #[test]
    fn a_format_keeps_its_drive_to_itself_and_leaves_the_others_alone() {
        let b = Bench::new();
        let token = b.token();
        let job = b.job();
        // A second one.
        assert_eq!(b.formats.check(&token), Err(Status::Busy));
        assert!(b.formats.start(&token, "X").is_err());
        assert_eq!(b.row().refused, Some(Status::Busy));
        // Another drive comes.
        b.fake().plug(volume("/b/sdc1", "/d/sdc", "C"));
        let changes = b.storage.refresh().expect("refresh");
        assert_eq!(changes.added, ["/b/sdc1"]);
        assert_eq!(
            b.mounted(),
            ["/b/sdc1"],
            "the drive's own are shown unmounted"
        );
        assert_eq!(b.storage.list().len(), 3, "and stay in the list");
        // Its own volumes.
        for id in ["/b/sdb1", "/b/sdb2"] {
            assert!(b.storage.is_formatting(id));
            assert_eq!(b.storage.eject(id, || ()), crate::storage::Status::Busy);
        }
        assert!(!b.storage.is_formatting("/b/sdc1"));
        // udisks announces the new filesystem while the format still runs: nobody mounts it early.
        b.fake().plug(volume("/b/sdb9", "/d/sdb", "N"));
        assert!(!b.storage.refresh().expect("refresh").any());
        b.formats.run(&job);
        assert!(!b.storage.is_formatting("/b/sdb1"));
        assert_eq!(b.mounted(), ["/b/sdb1", "/b/sdc1"]);
        assert_eq!(b.formats.check(&token), Err(Status::Changed), "used up");
        assert_eq!(b.row().refused, None);
    }

    // ---- what is asked, and by whom

    #[test]
    fn the_arguments_are_checked_before_anything_else() {
        let ask = |fs, label: &str| check_request("t", fs, label, 0);
        for good in [
            "G",
            "GAMES",
            "12345678901",
            "Oyunlar\u{131}m",
            "My Games",
            "\u{1F3AE}234567890",
        ] {
            assert_eq!(ask("exfat", good), Ok(()), "{good:?}");
        }
        for bad in [
            "",
            "123456789012",
            // Eleven characters, twelve units.
            "\u{1F3AE}2345678901",
            "a/b",
            "a\\b",
            "a\nb",
            "a\u{7f}b",
            "a\u{202E}b",
            "a\u{200B}b",
            "   ",
            ".",
            "..",
        ] {
            assert_eq!(ask("exfat", bad), Err(Status::Invalid), "{bad:?}");
        }
        assert_eq!(ask("", "GAMES"), Err(Status::Invalid));
        assert_eq!(ask("ext4", "GAMES"), Err(Status::Unsupported));
        assert_eq!(check_request("", "exfat", "G", 0), Err(Status::Invalid));
        assert_eq!(check_request("t", "exfat", "G", 1), Err(Status::Invalid));
    }

    #[test]
    fn only_root_and_the_active_admin_by_name_may_format() {
        let profile = |id: &str, admin, has_pin| Profile {
            id: id.to_owned(),
            admin,
            has_pin,
        };
        let all = vec![
            profile("p1", true, true),
            profile("p2", false, true),
            profile("p3", true, false),
        ];
        let active = |id: &str| Some((id.to_owned(), all.clone()));
        let shell = Some(972);
        let ask = |state: Option<(String, Vec<Profile>)>, id| {
            admin_rule(shell, shell, state.as_ref(), id)
        };
        assert_eq!(admin_rule(Some(0), shell, None, ""), Ok(Admin::Allowed));
        assert_eq!(ask(active("p1"), "p1"), Ok(Admin::CheckPin));
        assert_eq!(ask(active("p3"), "p3"), Ok(Admin::Allowed), "no PIN set");
        let no = Err(Status::Forbidden);
        assert_eq!(ask(active("p2"), "p2"), no, "a standard profile");
        assert_eq!(ask(active("p2"), "p1"), no, "with an admin's id");
        assert_eq!(ask(active("p1"), "p3"), no, "another admin's id");
        assert_eq!(ask(active("p1"), ""), no);
        assert_eq!(ask(active(""), ""), no, "nobody is signed in");
        assert_eq!(ask(Some((String::new(), vec![])), ""), no, "no profiles");
        assert_eq!(ask(None, "p1"), no, "Profiles1 is silent");
        let named = active("p1");
        assert_eq!(admin_rule(Some(1000), shell, named.as_ref(), "p1"), no);
        assert_eq!(admin_rule(None, shell, named.as_ref(), "p1"), no);
        assert_eq!(admin_rule(None, None, named.as_ref(), "p1"), no);
    }

    #[test]
    fn only_ok_is_a_yes_to_a_pin() {
        for (answer, status) in [
            ("ok", Status::Ok),
            ("wrong-pin", Status::WrongPin),
            ("locked-out", Status::LockedOut),
            ("pin-required", Status::PinRequired),
            ("invalid", Status::Invalid),
            ("not-allowed", Status::Forbidden),
            ("something new", Status::Forbidden),
        ] {
            assert_eq!(pin_status(answer), status, "{answer}");
        }
    }
}
