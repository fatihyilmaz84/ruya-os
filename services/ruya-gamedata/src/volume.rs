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
//! of a mount (`statx` `STATX_ATTR_MOUNT_ROOT`), a file system Devices1 mounts ([`SUPPORTED`],
//! `fstatfs`; the magic numbers of ext4, btrfs, exFAT, vfat and NTFS), and not on /var's device (so
//! never the collection, its read-only view or the staging folder). Anything else is `not-found`,
//! one answer for an unknown, unmounted or refused volume. `ImportAvailable` asks the record only
//! ([`available`]): nothing on the drive is opened before a player's action (ADR-020 (6)).

use std::collections::HashMap;
use std::io;
use std::path::{Component, Path};

use zbus::zvariant::OwnedValue;

/// The folder Devices1 (udisks, as ruya-shell) mounts the removable volumes in.
pub const MEDIA_DIR: &str = "/run/media/ruya-shell";

/// The file systems Devices1 mounts (Devices1.xml `filesystem`), by their `fstatfs` magic:
/// ext4 (`EXT4_SUPER_MAGIC`), btrfs, exFAT, vfat (`MSDOS_SUPER_MAGIC`) and NTFS (the ntfs3 driver's
/// and the older driver's). A FUSE mount (ntfs-3g) is none of them.
pub const SUPPORTED: [(u64, &str); 6] = [
    (0xEF53, "ext4"),
    (0x9123_683E, "btrfs"),
    (0x2011_BAB0, "exfat"),
    (0x4D44, "vfat"),
    (0x7366_746E, "ntfs"),
    (0x5346_544E, "ntfs"),
];

/// The longest job title taken from a volume's label.
pub const MAX_LABEL: usize = crate::jobs::MAX_TITLE;

/// What the service reads of one `ListVolumes` record (Devices1.xml): the shell's word for it,
/// checked again on the folder before anything is read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Volume {
    pub id: String,
    pub label: String,
    pub removable: bool,
    pub mounted: bool,
    pub mount_point: String,
}

fn text(record: &HashMap<String, OwnedValue>, key: &str) -> Option<String> {
    record
        .get(key)
        .and_then(|v| <&str>::try_from(&**v).ok())
        .map(str::to_owned)
}

fn flag(record: &HashMap<String, OwnedValue>, key: &str) -> Option<bool> {
    record.get(key).and_then(|v| bool::try_from(&**v).ok())
}

impl Volume {
    /// The volume of one record; `None` when a key the service reads is missing or of another
    /// type (such a volume is never importable).
    pub fn of(record: &HashMap<String, OwnedValue>) -> Option<Volume> {
        Some(Volume {
            id: text(record, "id")?,
            label: text(record, "label").unwrap_or_default(),
            removable: flag(record, "removable")?,
            mounted: flag(record, "mounted")?,
            mount_point: text(record, "mount_point")?,
        })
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

    /// The job's title: the label when it is plain text of at most [`MAX_LABEL`] bytes, else "".
    pub fn title(&self) -> String {
        if self.label.len() <= MAX_LABEL && ruya_ids::plain_text(&self.label) {
            self.label.clone()
        } else {
            String::new()
        }
    }
}

/// The volumes of a `ListVolumes` answer the service can read (a record it cannot is left out).
pub fn volumes_of(records: &[HashMap<String, OwnedValue>]) -> Vec<Volume> {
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
}

/// Whether a drive folder may be imported from (module docs): why not, else `Ok`.
pub fn drive_ok(facts: DriveFacts, var_dev: u64) -> Result<(), &'static str> {
    if !facts.mount_root {
        return Err("it is not the root of a mount");
    }
    if !SUPPORTED.iter().any(|(magic, _)| *magic == facts.magic) {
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
    let st = statx(&drive, "", AtFlags::EMPTY_PATH, StatxFlags::BASIC_STATS)?;
    let facts = DriveFacts {
        mount_root: st.stx_attributes_mask.contains(StatxAttributes::MOUNT_ROOT)
            && st.stx_attributes.contains(StatxAttributes::MOUNT_ROOT),
        #[allow(clippy::unnecessary_cast)] // f_type's type differs by architecture
        magic: fstatfs(&drive)?.f_type as u64,
        #[allow(clippy::unnecessary_cast)] // st_dev's type differs by architecture
        dev: fstat(&drive)?.st_dev as u64,
    };
    drive_ok(facts, var_dev).map_err(|why| io::Error::new(io::ErrorKind::InvalidInput, why))?;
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
    use zbus::zvariant::Value;

    fn record(
        id: &str,
        removable: bool,
        mounted: bool,
        point: &str,
    ) -> HashMap<String, OwnedValue> {
        let pairs: [(&str, Value<'static>); 6] = [
            ("id", Value::from(id.to_owned())),
            ("label", Value::from("STICK")),
            ("removable", Value::from(removable)),
            ("mounted", Value::from(mounted)),
            ("mount_point", Value::from(point.to_owned())),
            ("filesystem", Value::from("vfat")),
        ];
        pairs
            .into_iter()
            .map(|(k, v)| (k.to_owned(), OwnedValue::try_from(v).unwrap()))
            .collect()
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
        broken.insert("mounted".into(), OwnedValue::from(1u32));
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

    /// The opened folder: a mount's root, a supported file system, not /var's device.
    #[test]
    fn the_drive_must_be_a_mount_root_of_a_supported_fs_off_var() {
        let vfat = DriveFacts {
            mount_root: true,
            magic: 0x4D44,
            dev: 9,
        };
        assert_eq!(drive_ok(vfat, 8), Ok(()));
        for (magic, _) in SUPPORTED {
            assert_eq!(drive_ok(DriveFacts { magic, ..vfat }, 8), Ok(()));
        }
        assert!(drive_ok(
            DriveFacts {
                mount_root: false,
                ..vfat
            },
            8
        )
        .is_err());
        // tmpfs, proc, FUSE, overlay.
        for magic in [0x0102_1994, 0x9FA0, 0x6573_5546, 0x794C_7630] {
            assert!(
                drive_ok(DriveFacts { magic, ..vfat }, 8).is_err(),
                "{magic:x}"
            );
        }
        assert!(drive_ok(vfat, 9).is_err(), "on /var's device");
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
