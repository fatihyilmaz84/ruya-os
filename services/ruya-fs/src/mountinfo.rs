//! The kernel's mount table as this process sees it, `/proc/self/mountinfo` (`proc(5)`): the one
//! parser. Pure but for [`read_self`], so it runs on every host. The ids and the
//! propagation differ between mount namespaces, so a service reads its own table, never another
//! process's.

use std::io;
use std::path::PathBuf;

/// The table of the process that reads it.
pub const SELF: &str = "/proc/self/mountinfo";

/// [`SELF`] as it is: the kernel writes a mount's names as they were given, UTF-8 or not.
pub fn read_self() -> io::Result<Vec<u8>> {
    std::fs::read(SELF)
}

/// One line of the table, the parts the checks need. Of a line that cannot be read whole (a name
/// that is not UTF-8, another shape) only the id and the point are kept and the rest is empty: such
/// a mount is never safe and of no type or source, and it still hides the one beneath it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Mount {
    /// The mount's id: what `statx` answers as `STATX_MNT_ID` for a file on it, in the same mount
    /// namespace. The kernel gives it again only once nothing holds the mount any more, so it names
    /// one mount as long as a descriptor on that mount is open.
    pub id: u64,
    /// The device number, `major:minor` as sysfs names it (`/sys/dev/block/8:17`); major 0 is a mount
    /// without a block device of its own (tmpfs, overlay, but btrfs too). Empty when it cannot be read.
    pub device: String,
    /// Where it is mounted (octal escapes decoded).
    pub point: PathBuf,
    /// The per-mount options (`rw,nosuid,nodev,noexec,relatime`).
    pub options: Vec<String>,
    /// The filesystem type (`fuseblk`, `fuse.sshfs`).
    pub fstype: String,
    /// The mount source (`/dev/sdb1`; octal escapes decoded).
    pub source: String,
}

impl Mount {
    /// Mounted `nosuid,nodev,noexec` (05 §7.3 step 1; `ruya-devices` always mounts so).
    pub fn is_safe(&self) -> bool {
        ["nosuid", "nodev", "noexec"]
            .iter()
            .all(|want| self.options.iter().any(|o| o == want))
    }
}

/// `\040` and the other octal escapes the kernel writes for space, tab, newline and backslash.
fn unescape(b: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'\\'
            && i + 3 < b.len()
            && (b'0'..=b'3').contains(&b[i + 1])
            && b[i + 2..i + 4].iter().all(|d| (b'0'..=b'7').contains(d))
        {
            let v = (b[i + 1] - b'0') * 64 + (b[i + 2] - b'0') * 8 + (b[i + 3] - b'0');
            out.push(v);
            i += 4;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    out
}

/// A path of the table, byte for byte.
fn path_of(bytes: &[u8]) -> PathBuf {
    #[cfg(unix)]
    {
        use std::os::unix::ffi::OsStrExt as _;
        PathBuf::from(std::ffi::OsStr::from_bytes(bytes))
    }
    #[cfg(not(unix))]
    {
        PathBuf::from(String::from_utf8_lossy(bytes).into_owned())
    }
}

/// `8:17`: two numbers, nothing else.
fn device_of(field: &[u8]) -> Option<String> {
    let text = std::str::from_utf8(field).ok()?;
    let (major, minor) = text.split_once(':')?;
    let number = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    (number(major) && number(minor)).then(|| text.to_owned())
}

/// The options, the type and the source of a line; `None` when it is not UTF-8 or of another shape.
fn details(line: &[u8]) -> Option<(Vec<String>, String, String)> {
    let fields: Vec<&str> = std::str::from_utf8(line).ok()?.split(' ').collect();
    let sep = fields.iter().position(|f| *f == "-")?;
    if sep < 6 || fields.len() < sep + 3 {
        return None;
    }
    Some((
        fields[5].split(',').map(str::to_string).collect(),
        fields[sep + 1].to_string(),
        String::from_utf8(unescape(fields[sep + 2].as_bytes())).ok()?,
    ))
}

/// Parse `/proc/self/mountinfo`: `id parent major:minor root point options [optional...] - fstype
/// source super-options`. A line without an id and a point is skipped; one of which only those can
/// be read is a [`Mount`] that no check accepts.
pub fn parse_mountinfo(table: impl AsRef<[u8]>) -> Vec<Mount> {
    table
        .as_ref()
        .split(|b| *b == b'\n')
        .filter_map(|line| {
            let mut fields = line.split(|b| *b == b' ');
            let id = std::str::from_utf8(fields.next()?).ok()?.parse().ok()?;
            let device = fields.nth(1)?;
            let point = path_of(&unescape(fields.nth(1)?));
            let (options, fstype, source) = details(line).unwrap_or_default();
            Some(Mount {
                id,
                device: device_of(device).unwrap_or_default(),
                point,
                options,
                fstype,
                source,
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    /// A line that is not UTF-8, in the point or only in the source, or that has lost its end hides
    /// no other line, and is itself an unsafe mount of no type on its point.
    #[test]
    fn a_line_that_cannot_be_read_is_an_unsafe_mount_on_its_point() {
        let mounts = parse_mountinfo(
            b"1 0 8:1 / /a rw,nosuid,nodev,noexec - xfs /dev/a rw\n\
              2 0 8:2 / /b\xff rw,nosuid,nodev,noexec - fuseblk /dev/b rw\n\
              3 0 8:3 / /a rw,nosuid,nodev,noexec - fuseblk /dev/c\xff rw\n\
              4 0 8:4 / /d rw,nosuid,nodev,noexec shared:31\n\
              5 0 8:5 / /e rw,nosuid,nodev,noexec - xfs /dev/e rw\n",
        );
        let ids: Vec<u64> = mounts.iter().map(|m| m.id).collect();
        assert_eq!(ids, [1, 2, 3, 4, 5]);
        let safe: Vec<u64> = mounts
            .iter()
            .filter(|m| m.is_safe())
            .map(|m| m.id)
            .collect();
        assert_eq!(safe, [1, 5]);
        assert_eq!(mounts[2].point, Path::new("/a"));
        assert_eq!(
            (mounts[2].fstype.as_str(), mounts[2].source.as_str()),
            ("", "")
        );
        assert_ne!(mounts[1].point, Path::new("/b"));
        // The device is known whatever else is not; one that is no number is empty.
        assert_eq!(mounts[2].device, "8:3");
        let odd = parse_mountinfo("1 0 8:x / /a rw - xfs /dev/a rw\n");
        assert_eq!((odd.len(), odd[0].device.as_str()), (1, ""));
    }

    /// The fields by their place, whatever optional fields a line has; the names decoded; a line
    /// without an id or a point is skipped.
    #[test]
    fn a_line_is_its_id_point_options_type_and_source() {
        let mounts = parse_mountinfo(concat!(
            "22 1 253:0 / / rw,relatime - xfs /dev/vda3 rw\n",
            "347 655 8:17 / /run/media/ruya-shell/MY\\040\\134DRIVE rw,nosuid,nodev,noexec shared:1140 master:1127 - fuseblk /dev/mapper/a\\040b rw,user_id=0\n",
            "x 22 8:33 / /mnt rw shared:31 - exfat /dev/sdc1 rw\n",
            "23 22 8:33 /\n",
            "garbage line\n",
        ));
        assert_eq!(mounts.len(), 2);
        assert_eq!(mounts[0].id, 22);
        assert_eq!(mounts[0].device, "253:0");
        assert_eq!(mounts[1].device, "8:17");
        assert_eq!(mounts[0].fstype, "xfs");
        assert!(!mounts[0].is_safe());
        assert_eq!(mounts[1].id, 347);
        assert_eq!(
            mounts[1].point,
            Path::new("/run/media/ruya-shell/MY \\DRIVE")
        );
        assert_eq!(mounts[1].fstype, "fuseblk");
        assert_eq!(mounts[1].source, "/dev/mapper/a b");
        assert!(mounts[1].is_safe());
    }
}
