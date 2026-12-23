//! The kernel's mount table as this process sees it, `/proc/self/mountinfo` (`proc(5)`): the one
//! parser. Pure but for [`read_self`], so it runs on every host. The ids and the
//! propagation differ between mount namespaces, so a service reads its own table, never another
//! process's.

use std::io;
use std::path::PathBuf;

/// The table of the process that reads it.
pub const SELF: &str = "/proc/self/mountinfo";

/// [`SELF`] as text ([`text_of`]).
pub fn read_self() -> io::Result<String> {
    std::fs::read(SELF).map(|bytes| text_of(&bytes))
}

/// The table's bytes as text without the lines that are not UTF-8: the kernel writes a mount's name
/// as it is, so one oddly named mount must not hide the others, and a name that would have to be
/// changed to be read is no name to judge a mount by.
pub fn text_of(bytes: &[u8]) -> String {
    bytes
        .split_inclusive(|b| *b == b'\n')
        .filter_map(|line| std::str::from_utf8(line).ok())
        .collect()
}

/// One line of the table, the parts the checks need.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Mount {
    /// The mount's id: what `statx` answers as `STATX_MNT_ID` for a file on it, in the same mount
    /// namespace. The kernel gives it again only once nothing holds the mount any more, so it names
    /// one mount as long as a descriptor on that mount is open.
    pub id: u64,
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
fn unescape(field: &str) -> String {
    let b = field.as_bytes();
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
    String::from_utf8_lossy(&out).into_owned()
}

/// Parse `/proc/self/mountinfo`: `id parent major:minor root point options [optional...] - fstype
/// source super-options`. Lines that do not have that shape are skipped.
pub fn parse_mountinfo(text: &str) -> Vec<Mount> {
    text.lines()
        .filter_map(|line| {
            let fields: Vec<&str> = line.split(' ').collect();
            let sep = fields.iter().position(|f| *f == "-")?;
            if sep < 6 || fields.len() < sep + 3 {
                return None;
            }
            Some(Mount {
                id: fields[0].parse().ok()?,
                point: PathBuf::from(unescape(fields[4])),
                options: fields[5].split(',').map(str::to_string).collect(),
                fstype: fields[sep + 1].to_string(),
                source: unescape(fields[sep + 2]),
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    /// A line that is not UTF-8 is left out, alone; the lines around it stay.
    #[test]
    fn a_mount_whose_name_is_not_utf8_hides_no_other() {
        let table = b"1 0 8:1 / /a rw - xfs /dev/a rw\n2 0 8:2 / /b\xff rw - fuseblk /dev/b rw\n3 0 8:3 / /c rw - fuseblk /dev/c rw\n";
        let ids: Vec<u64> = parse_mountinfo(&text_of(table))
            .iter()
            .map(|m| m.id)
            .collect();
        assert_eq!(ids, [1, 3]);
    }

    /// The fields by their place, whatever optional fields a line has; the names decoded; a line of
    /// another shape skipped, an id that is no number too.
    #[test]
    fn a_line_is_its_id_point_options_type_and_source() {
        let mounts = parse_mountinfo(concat!(
            "22 1 253:0 / / rw,relatime - xfs /dev/vda3 rw\n",
            "347 655 8:17 / /run/media/ruya-shell/MY\\040\\134DRIVE rw,nosuid,nodev,noexec shared:1140 master:1127 - fuseblk /dev/mapper/a\\040b rw,user_id=0\n",
            "x 22 8:33 / /mnt rw shared:31 - exfat /dev/sdc1 rw\n",
            "23 22 8:33 / /mnt rw shared:31\n",
            "garbage line\n",
        ));
        assert_eq!(mounts.len(), 2);
        assert_eq!(mounts[0].id, 22);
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
