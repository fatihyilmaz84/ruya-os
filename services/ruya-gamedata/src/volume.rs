//! Which Devices1 volume an import may read (ADR-048 A11 point 5 as narrowed by RUY-1384): the
//! service resolves the shell's volume id itself, from Devices1's `ListVolumes` (`devices.rs`), and
//! trusts nothing of that record but as a hint. A volume is importable when the record says
//! removable and mounted and its `mount_point` is exactly one plain name below the shell's media
//! folder ([`MEDIA_DIR`]: a parent equal to it, compared by component, and a last name that passes
//! `ruya_fs::valid_file_name`; never a string-prefix test). The folder itself is then opened and
//! checked on its handle ([`open_drive`], Linux): the media folder opened for search only (the
//! service may search it, never list it: tmpfiles' ACL `user:ruya-gamedata:--x`), that one name
//! opened from it with `O_DIRECTORY | O_NOFOLLOW` (`ruya_fs::Dir::walk`; no `openat2`, which the
//! unit's `RestrictSUIDSGID` answers with ENOSYS), and on that descriptor ([`drive_ok`]): the root
//! of a mount (`statx` `STATX_ATTR_MOUNT_ROOT`), a file system Devices1 mounts (`fstatfs`: a kernel
//! driver's magic, [`SUPPORTED`], or FUSE's when the mount is a block device's, below), and not on
//! /var's device (so never the collection, its read-only view or the staging folder). Anything else
//! is `not-found`, one answer for an unknown, unmounted or refused volume. `ImportAvailable` asks
//! the record only ([`available`]): nothing on the drive is opened before a player's action
//! (ADR-020 (6)).
//!
//! **NTFS** (RUY-2203): udisks mounts it through ntfs-3g, whose `fstatfs` magic is that of every
//! FUSE file system. Such a drive is taken only when the mount its open handle is on, found by its
//! mount id (`statx` `STATX_MNT_ID`, never by its path) in this process's own mount table, has the
//! type `fuseblk`, which the kernel gives to a mount of a block device made by root alone, and a
//! source below `/dev` ([`is_block_fuse`]). A plain `fuse` or `fuse.<x>` mount, whose files a program
//! makes up, stays refused, and so does a mount the table does not have.

use std::collections::HashMap;
use std::io;
use std::path::{Component, Path};

use crate::index::Place;
use ruya_fs::mountinfo::parse_mountinfo;
use zbus::OwnedVariant;

/// The folder Devices1 (udisks, as ruya-shell) mounts the removable volumes in.
pub const MEDIA_DIR: &str = "/run/media/ruya-shell";

/// The kernel's own drivers of the file systems Devices1 mounts (Devices1.xml `filesystem`), by
/// their `fstatfs` magic: ext4 (`EXT4_SUPER_MAGIC`), btrfs, exFAT, vfat (`MSDOS_SUPER_MAGIC`) and
/// NTFS (the ntfs3 driver's and the older driver's). The image's udisks mounts NTFS with neither of
/// the last two but with ntfs-3g ([`FUSE_MAGIC`]).
pub const SUPPORTED: [(u64, &str); 6] = [
    (0xEF53, "ext4"),
    (0x9123_683E, "btrfs"),
    (0x2011_BAB0, "exfat"),
    (0x4D44, "vfat"),
    (0x7366_746E, "ntfs"),
    (0x5346_544E, "ntfs"),
];

/// `FUSE_SUPER_MAGIC`: ntfs-3g's `fstatfs` magic, and every other FUSE file system's, so it says
/// nothing alone ([`is_block_fuse`]).
pub const FUSE_MAGIC: u64 = 0x6573_5546;

/// The longest job title taken from a volume's label.
pub const MAX_LABEL: usize = crate::jobs::MAX_TITLE;

/// The file systems that may hold a location, by Devices1's names (ADR-048 A42 point 2): ext4 and
/// btrfs carry the owners and modes of another system.
const KEEPS_LOCATIONS: [&str; 3] = ["exfat", "vfat", "ntfs"];

/// Whether a drive with this `fstatfs` magic, which [`drive_ok`] passed, may hold a location
/// ([`KEEPS_LOCATIONS`]).
pub fn keeps_locations(magic: u64) -> bool {
    magic == FUSE_MAGIC
        || SUPPORTED
            .iter()
            .any(|(m, name)| *m == magic && KEEPS_LOCATIONS.contains(name))
}

/// The most bytes one file can have on a drive with this `fstatfs` magic: FAT writes its size in 32 bits;
/// for the others no limit counts here.
pub fn largest_file(magic: u64) -> u64 {
    let is_fat = SUPPORTED.contains(&(magic, "vfat"));
    if is_fat {
        u64::from(u32::MAX)
    } else {
        u64::MAX
    }
}

/// What the service reads of one `ListVolumes` record (Devices1.xml): the shell's word for it,
/// checked again on the folder before anything is read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Volume {
    pub id: String,
    /// The UUID of its file system; "" when it is not known. With the id it says which drive this is:
    /// a drive that takes another's place gets the same id.
    pub fs_uuid: String,
    /// Its total size in bytes; 0 when it is not known. Only ever shown.
    pub size: u64,
    pub label: String,
    /// Its file system by Devices1's name; "" when it is not known.
    pub filesystem: String,
    pub removable: bool,
    pub mounted: bool,
    pub read_only: bool,
    pub mount_point: String,
}

fn text(record: &HashMap<String, OwnedVariant>, key: &str) -> Option<String> {
    record
        .get(key)
        .and_then(|v| <&str>::try_from(&**v).ok())
        .map(str::to_owned)
}

fn flag(record: &HashMap<String, OwnedVariant>, key: &str) -> Option<bool> {
    record.get(key).and_then(|v| bool::try_from(&**v).ok())
}

/// The number of a key Devices1 gives as `x`; `None` for a negative one too.
fn count(record: &HashMap<String, OwnedVariant>, key: &str) -> Option<u64> {
    let number = record.get(key).and_then(|v| i64::try_from(&**v).ok())?;
    u64::try_from(number).ok()
}

impl Volume {
    /// The volume of one record; `None` when a key the service reads is missing or of another
    /// type (such a volume is never importable).
    pub fn of(record: &HashMap<String, OwnedVariant>) -> Option<Volume> {
        Some(Volume {
            id: text(record, "id")?,
            fs_uuid: text(record, "fs_uuid").unwrap_or_default(),
            size: count(record, "size_bytes").unwrap_or_default(),
            label: text(record, "label").unwrap_or_default(),
            filesystem: text(record, "filesystem").unwrap_or_default(),
            removable: flag(record, "removable")?,
            mounted: flag(record, "mounted")?,
            read_only: flag(record, "read_only").unwrap_or_default(),
            mount_point: text(record, "mount_point")?,
        })
    }

    /// It is the drive `other` was, not one that took its place.
    pub fn same_drive(&self, other: &Volume) -> bool {
        self.id == other.id && self.fs_uuid == other.fs_uuid
    }

    /// The name of its mount point in `media` when it is importable (module docs), else `None`.
    pub fn media_name(&self, media: &Path) -> Option<&str> {
        if !(self.removable && self.mounted) {
            return None;
        }
        let point = Path::new(&self.mount_point);
        if point.parent() != Some(media) {
            return None;
        }
        match point.components().next_back() {
            Some(Component::Normal(name)) => name.to_str().filter(|n| ruya_fs::valid_file_name(n)),
            _ => None,
        }
    }

    /// Whether a location can be kept on it, by its record: the file system ([`KEEPS_LOCATIONS`])
    /// and a UUID the index can hold, which says that it is this drive.
    pub fn keeps_locations(&self) -> bool {
        KEEPS_LOCATIONS.contains(&self.filesystem.as_str()) && Place::valid_uuid(&self.fs_uuid)
    }

    /// The title of its job and the name of its location: the label when it is plain text of at most [`MAX_LABEL`] bytes, else "".
    pub fn title(&self) -> String {
        if ruya_systems::display_text(&self.label, MAX_LABEL) {
            self.label.clone()
        } else {
            String::new()
        }
    }
}

/// The volumes of a `ListVolumes` answer the service can read (a record it cannot is left out).
pub fn volumes_of(records: &[HashMap<String, OwnedVariant>]) -> Vec<Volume> {
    records.iter().filter_map(Volume::of).collect()
}

/// The volume `id` and its mount point's name in `media`, when it is importable.
pub fn find<'a>(volumes: &'a [Volume], id: &str, media: &Path) -> Option<(&'a Volume, &'a str)> {
    volumes
        .iter()
        .find(|v| v.id == id)
        .and_then(|v| v.media_name(media).map(|name| (v, name)))
}

/// `ImportAvailable`: some volume is importable by its record (nothing on it is opened).
pub fn available(volumes: &[Volume], media: &Path) -> bool {
    volumes.iter().any(|v| v.media_name(media).is_some())
}

/// What the kernel says of an opened drive folder ([`open_drive`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DriveFacts {
    /// `STATX_ATTR_MOUNT_ROOT` is reported and set.
    pub mount_root: bool,
    /// `fstatfs`'s `f_type`.
    pub magic: u64,
    /// `fstat`'s `st_dev`.
    pub dev: u64,
    /// `STATX_MNT_ID`, when the kernel reports it: the mount's id in this process's mount table.
    pub mount_id: Option<u64>,
}

/// Whether the mount `id` of the mount table `table` is a block device's FUSE mount (module docs).
fn is_block_fuse(table: &[u8], id: u64) -> bool {
    parse_mountinfo(table)
        .iter()
        .find(|m| m.id == id)
        .is_some_and(|m| m.fstype == "fuseblk" && is_device_path(&m.source))
}

/// Whether `source` names something below `/dev`, by plain names only.
fn is_device_path(source: &str) -> bool {
    Path::new(source).strip_prefix("/dev").is_ok_and(|below| {
        below.components().next().is_some()
            && below
                .components()
                .all(|c| matches!(c, Component::Normal(_)))
    })
}

/// Whether a drive folder may be imported from (module docs): why not, else `Ok`. `table` reads
/// this process's mount table; it is asked for a FUSE mount only.
pub fn drive_ok(
    facts: DriveFacts,
    table: impl FnOnce() -> io::Result<Vec<u8>>,
    var_dev: u64,
) -> Result<(), &'static str> {
    if !facts.mount_root {
        return Err("it is not the root of a mount");
    }
    if facts.magic == FUSE_MAGIC {
        let id = facts
            .mount_id
            .ok_or("the kernel does not report its mount id")?;
        let table = table().map_err(|_| "the mount table is not read")?;
        if !is_block_fuse(&table, id) {
            return Err("it is a FUSE mount of no block device");
        }
    } else if !SUPPORTED.iter().any(|(magic, _)| *magic == facts.magic) {
        return Err("its file system is not one Devices1 mounts");
    }
    if facts.dev == var_dev {
        return Err("it is on /var's device");
    }
    Ok(())
}

/// Open the drive folder `<media>/<name>` and check it on its handle (module docs); `var_dev` is
/// `st_dev` of the collection's folder. The error says why (for the journal; the caller answers
/// `not-found`).
#[cfg(target_os = "linux")]
pub fn open_drive(media: &Path, name: &str, var_dev: u64) -> io::Result<ruya_fs::Dir> {
    use rustix::fs::{fstat, fstatfs, statx, AtFlags, StatxAttributes, StatxFlags};
    let drive = ruya_fs::Dir::open_search(media)?.walk(Path::new(name))?;
    let wanted = StatxFlags::BASIC_STATS | StatxFlags::MNT_ID;
    let st = statx(&drive, "", AtFlags::EMPTY_PATH, wanted)?;
    let facts = DriveFacts {
        mount_root: st.stx_attributes_mask.contains(StatxAttributes::MOUNT_ROOT)
            && st.stx_attributes.contains(StatxAttributes::MOUNT_ROOT),
        #[allow(clippy::unnecessary_cast)] // f_type's type differs by architecture
        magic: fstatfs(&drive)?.f_type as u64,
        #[allow(clippy::unnecessary_cast)] // st_dev's type differs by architecture
        dev: fstat(&drive)?.st_dev as u64,
        mount_id: StatxFlags::from_bits_retain(st.stx_mask)
            .contains(StatxFlags::MNT_ID)
            .then_some(st.stx_mnt_id),
    };
    drive_ok(facts, ruya_fs::mountinfo::read_self, var_dev)
        .map_err(|why| io::Error::new(io::ErrorKind::InvalidInput, why))?;
    Ok(drive)
}

/// Off Linux there is no drive to open.
#[cfg(not(target_os = "linux"))]
pub fn open_drive(_media: &Path, name: &str, _var_dev: u64) -> io::Result<ruya_fs::Dir> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        format!("{name}: no drive is opened off Linux"),
    ))
}

/// Where the kernel lists its block devices by their numbers, `<major>:<minor>`: a device that was pulled is
/// taken off it, also while a mount of it is still there.
pub const BLOCK_DEVICES: &str = "/sys/dev/block";

/// Whether the block device `dev` (an `st_dev`) is in `list` ([`BLOCK_DEVICES`]). A list that is not there at
/// all says nothing of a device.
#[cfg(target_os = "linux")]
pub(crate) fn is_listed(list: &Path, dev: u64) -> bool {
    let (major, minor) = (rustix::fs::major(dev), rustix::fs::minor(dev));
    // The entry is a link; what it leads to does not count.
    match std::fs::symlink_metadata(list.join(format!("{major}:{minor}"))) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => !list.is_dir(),
        _ => true,
    }
}

/// `st_dev` of `path` (the collection's folder, on /var).
pub fn device_of(path: &Path) -> io::Result<u64> {
    #[cfg(target_os = "linux")]
    {
        use std::os::unix::fs::MetadataExt as _;
        Ok(std::fs::metadata(path)?.dev())
    }
    #[cfg(not(target_os = "linux"))]
    {
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            format!("{}: no st_dev off Linux", path.display()),
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zbus::Variant;

    fn record(
        id: &str,
        removable: bool,
        mounted: bool,
        point: &str,
    ) -> HashMap<String, OwnedVariant> {
        let pairs: [(&str, Variant<'static>); 6] = [
            ("id", Variant::from(id.to_owned())),
            ("label", Variant::from("STICK")),
            ("removable", Variant::from(removable)),
            ("mounted", Variant::from(mounted)),
            ("mount_point", Variant::from(point.to_owned())),
            ("filesystem", Variant::from("vfat")),
        ];
        pairs
            .into_iter()
            .map(|(k, v)| (k.to_owned(), OwnedVariant::try_from(v).unwrap()))
            .collect()
    }

    /// A device is there while the kernel lists its numbers; without a list nothing is said to be gone.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_device_is_there_while_it_is_listed() {
        let dir = tempfile::tempdir().unwrap();
        let list = dir.path().join("block");
        let (one, two) = (rustix::fs::makedev(8, 17), rustix::fs::makedev(8, 1));
        assert!(is_listed(&list, one), "no list");
        std::fs::create_dir(&list).unwrap();
        std::os::unix::fs::symlink("../../devices/gone", list.join("8:17")).unwrap();
        assert!(is_listed(&list, one));
        assert!(!is_listed(&list, two));
    }

    fn media() -> &'static Path {
        Path::new(MEDIA_DIR)
    }

    /// Criterion 1: a mount point outside the media folder, deeper in it, the folder itself, a
    /// `..` or a hidden name, an internal or unmounted volume, is never importable.
    #[test]
    fn only_one_plain_name_below_the_media_folder_is_importable() {
        let ok = Volume::of(&record("v1", true, true, "/run/media/ruya-shell/STICK")).unwrap();
        assert_eq!(ok.media_name(media()), Some("STICK"));
        assert_eq!(
            Volume::of(&record("v", true, true, "/run/media//ruya-shell/STICK"))
                .unwrap()
                .media_name(media()),
            Some("STICK"),
            "the same path, compared by component"
        );
        for point in [
            "/var/lib/ruyaos/roms",
            "/run/ruya-gamedata/ro",
            "/proc",
            "/run/media/ruya-shell",
            "/run/media/ruya-shell/STICK/sub",
            "/run/media/ruya-shell/../ruya-shell/STICK",
            "/run/media/ruya-shell/..",
            "/run/media/ruya-shell/.hidden",
            "/run/media/ruya-shellX/STICK",
            "/run/media/other/STICK",
            "run/media/ruya-shell/STICK",
            "",
        ] {
            let v = Volume::of(&record("v", true, true, point)).unwrap();
            assert_eq!(v.media_name(media()), None, "{point}");
        }
        let internal = Volume::of(&record("v", false, true, "/run/media/ruya-shell/DISK")).unwrap();
        assert_eq!(internal.media_name(media()), None, "not removable");
        let unmounted =
            Volume::of(&record("v", true, false, "/run/media/ruya-shell/STICK")).unwrap();
        assert_eq!(unmounted.media_name(media()), None, "not mounted");
    }

    /// The volume is found by its id; a record the service cannot read is left out; availability
    /// is some importable volume.
    #[test]
    fn a_volume_is_found_by_id_and_availability_follows_the_records() {
        let mut broken = record("v3", true, true, "/run/media/ruya-shell/C");
        broken.insert("mounted".into(), OwnedVariant::from(1u32));
        let records = vec![
            record("v1", false, true, "/var/home"),
            record("v2", true, true, "/run/media/ruya-shell/B"),
            broken,
        ];
        let volumes = volumes_of(&records);
        assert_eq!(volumes.len(), 2);
        let (v, name) = find(&volumes, "v2", media()).unwrap();
        assert_eq!((v.id.as_str(), name), ("v2", "B"));
        assert!(find(&volumes, "v1", media()).is_none());
        assert!(find(&volumes, "v3", media()).is_none());
        assert!(find(&volumes, "nope", media()).is_none());
        assert!(available(&volumes, media()));
        assert!(!available(&volumes[..1], media()));
        assert!(!available(&[], media()));
    }

    /// A size that is missing, negative or of another type is not known; the volume is used all the same.
    #[test]
    fn a_volumes_size_is_devices1s() {
        let size = |value: Option<Variant<'static>>| {
            let mut r = record("v1", true, true, "/run/media/ruya-shell/STICK");
            r.extend(value.map(|v| ("size_bytes".to_owned(), OwnedVariant::try_from(v).unwrap())));
            Volume::of(&r).unwrap().size
        };
        assert_eq!(size(Some(Variant::from(64_000_000_000i64))), 64_000_000_000);
        for unknown in [None, Some(Variant::from(-1i64)), Some(Variant::from("64"))] {
            assert_eq!(size(unknown), 0);
        }
    }

    /// ADR-048 A42 point 2: of what may be imported from, three hold a location.
    #[test]
    fn only_exfat_vfat_and_ntfs_keep_locations() {
        for (magic, name) in SUPPORTED {
            assert_eq!(
                keeps_locations(magic),
                !matches!(name, "ext4" | "btrfs"),
                "{name}"
            );
        }
        assert!(keeps_locations(FUSE_MAGIC), "ntfs-3g's");
        assert!(!keeps_locations(0x0102_1994), "tmpfs");
    }

    fn no_table() -> io::Result<Vec<u8>> {
        Err(io::Error::other("not read"))
    }

    const VFAT: DriveFacts = DriveFacts {
        mount_root: true,
        magic: 0x4D44,
        dev: 9,
        mount_id: Some(347),
    };

    /// The opened folder: a mount's root, a supported file system, not /var's device. A kernel
    /// driver's drive needs no mount table.
    #[test]
    fn the_drive_must_be_a_mount_root_of_a_supported_fs_off_var() {
        for (magic, _) in SUPPORTED {
            let facts = DriveFacts { magic, ..VFAT };
            assert_eq!(drive_ok(facts, no_table, 8), Ok(()), "{magic:x}");
        }
        let inner = DriveFacts {
            mount_root: false,
            ..VFAT
        };
        assert!(drive_ok(inner, no_table, 8).is_err());
        // tmpfs, proc, overlay.
        for magic in [0x0102_1994, 0x9FA0, 0x794C_7630] {
            assert!(
                drive_ok(DriveFacts { magic, ..VFAT }, no_table, 8).is_err(),
                "{magic:x}"
            );
        }
        assert!(drive_ok(VFAT, no_table, 9).is_err(), "on /var's device");
    }

    /// ntfs-3g's drive (RUY-2203): a FUSE magic passes only for the mount the handle is on, when
    /// that is a `fuseblk` of a device path. The table is the Dell's, with a name that is escaped
    /// and one mount of each refused kind.
    #[test]
    fn a_fuse_drive_must_be_a_block_devices_mount() {
        const TABLE: &str = concat!(
            "22 1 253:0 / / rw,relatime shared:1 - xfs /dev/vda3 rw\n",
            "347 655 8:17 / /run/media/ruya-shell/MY\\040DRIVE rw,nosuid,nodev,noexec,relatime shared:1140 master:1127 - fuseblk /dev/sdb1 rw,user_id=0,group_id=0,default_permissions,allow_other,blksize=4096\n",
            "348 655 0:60 / /run/media/ruya-shell/A rw,nosuid,nodev - fuse /dev/sdb1 rw\n",
            "349 655 0:61 / /run/media/ruya-shell/B rw,nosuid,nodev - fuse.sshfs /dev/sdb1 rw\n",
            "350 655 0:62 / /run/media/ruya-shell/C rw,nosuid,nodev - fuseblk host:/dev/sdb1 rw\n",
            "351 655 0:63 / /run/media/ruya-shell/D rw,nosuid,nodev - fuseblk /dev rw\n",
            "352 655 0:64 / /run/media/ruya-shell/E rw,nosuid,nodev - fuseblk /dev/../tmp/x rw\n",
            "353 655 0:65 / /run/media/ruya-shell/F rw,nosuid,nodev - fuseblk /devious/sdb1 rw\n",
            "354 655 8:18 / /run/media/ruya-shell/G rw,nosuid,nodev fuseblk /dev/sdb2 rw\n",
            "355 655 0:66 / /run/media/ruya-shell/H\\040-\\040fuseblk\\040/dev/sdb1 rw - fuse x rw\n",
            "356 655 8:19 / /run/media/ruya-shell/I rw - fuseblk /dev/mapper/a\\040b rw\n",
        );
        // The last one's source is not UTF-8: it is no device path, and its line hides no other.
        let odd = b"357 655 8:20 / /run/media/ruya-shell/J rw - fuseblk /dev/mapper/a\xff rw\n";
        let table = || Ok([odd, TABLE.as_bytes()].concat());
        let on = |id| DriveFacts {
            magic: FUSE_MAGIC,
            mount_id: id,
            ..VFAT
        };
        assert_eq!(drive_ok(on(Some(347)), table, 8), Ok(()));
        assert_eq!(drive_ok(on(Some(356)), table, 8), Ok(()));
        for id in [22, 348, 349, 350, 351, 352, 353, 354, 355, 357, 999] {
            assert!(drive_ok(on(Some(id)), table, 8).is_err(), "mount {id}");
        }
        assert!(drive_ok(on(None), table, 8).is_err(), "no mount id");
        assert!(drive_ok(on(Some(347)), no_table, 8).is_err(), "no table");
        assert!(drive_ok(on(Some(347)), table, 9).is_err(), "/var's device");
        let inner = DriveFacts {
            mount_root: false,
            ..on(Some(347))
        };
        assert!(drive_ok(inner, table, 8).is_err(), "not a mount's root");
    }

    /// The title is the label when it is fit to show.
    #[test]
    fn the_title_is_a_plain_label() {
        let mut v = Volume::of(&record("v", true, true, "/run/media/ruya-shell/S")).unwrap();
        assert_eq!(v.title(), "STICK");
        v.label = "a\u{202e}b".into();
        assert_eq!(v.title(), "");
        v.label = "x".repeat(MAX_LABEL + 1);
        assert_eq!(v.title(), "");
    }
}
