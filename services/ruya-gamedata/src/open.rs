//! The fd door (ADR-048 A10 points 1 and 2): every fd the service hands out is opened through its
//! read-only view of the collection, `/run/ruya-gamedata/ro` (the unit's
//! `BindReadOnlyPaths=/var/lib/ruyaos/roms:/run/ruya-gamedata/ro`), so a reopen of it for writing
//! through `/proc/self/fd/N` meets a read-only mount (EROFS) whatever the file's mode. The view's
//! root is opened once per call (`O_PATH | O_DIRECTORY`); each member is opened below it with
//! `openat2` and `RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS | RESOLVE_NO_XDEV` (no `..` out of the
//! root, no link anywhere on the path, no other mount) and `O_RDONLY | O_NOFOLLOW | O_NONBLOCK |
//! O_CLOEXEC` (a FIFO planted there opens without blocking and is then refused); then `fstat` of
//! that fd decides (`fdrule::may_leave`). Nothing looks at the path before the open. Off Linux
//! there are no fds: `ViewOpener` refuses every open.

use std::path::{Path, PathBuf};

use crate::collection::Opener;

/// The service's read-only view of the collection.
pub const VIEW_DIR: &str = "/run/ruya-gamedata/ro";

/// Opens members through the read-only view at `root`.
pub struct ViewOpener {
    root: PathBuf,
}

impl ViewOpener {
    pub fn new(root: &Path) -> ViewOpener {
        ViewOpener {
            root: root.to_path_buf(),
        }
    }
}

#[cfg(target_os = "linux")]
mod imp {
    use super::*;
    use crate::fdrule::{may_leave, FileKind, FileStat, Refusal};
    use rustix::fs::{self as rfs, FileType, Mode, OFlags, ResolveFlags};
    use rustix::io::Errno;
    use std::fmt;
    use std::os::fd::{AsFd, OwnedFd};

    /// Why one member does not leave.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub(super) enum MemberError {
        /// `openat2` refused it (EXDEV: out of the view or across a mount; ELOOP: a link on the path).
        Open(Errno),
        /// `fstat` of the opened fd failed.
        Stat(Errno),
        /// The fd rule refused what the fd is.
        Refused(Refusal),
    }

    impl fmt::Display for MemberError {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            match self {
                MemberError::Open(e) => write!(f, "{e}"),
                MemberError::Stat(e) => write!(f, "fstat: {e}"),
                MemberError::Refused(why) => write!(f, "{why}"),
            }
        }
    }

    /// The fd rule's view of `fstat` on an fd.
    fn stat_of(fd: &OwnedFd) -> rustix::io::Result<FileStat> {
        let st = rfs::fstat(fd)?;
        let kind = match FileType::from_raw_mode(st.st_mode) {
            FileType::RegularFile => FileKind::Regular,
            FileType::Directory => FileKind::Directory,
            FileType::Symlink => FileKind::Symlink,
            FileType::Fifo => FileKind::Fifo,
            _ => FileKind::Other,
        };
        Ok(FileStat {
            kind,
            mode: st.st_mode & 0o7777,
            uid: st.st_uid,
        })
    }

    /// The open flags of a handed-out fd (A10 point 1).
    pub(super) fn member_flags() -> OFlags {
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC
    }

    /// How a member's path is resolved (A10 point 1).
    pub(super) fn member_resolve() -> ResolveFlags {
        ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_XDEV
    }

    /// One member below the open view `root`: `openat2`, then the rule on `fstat` of that fd.
    pub(super) fn open_member(root: impl AsFd, rel: &Path) -> Result<OwnedFd, MemberError> {
        let fd = rfs::openat2(root, rel, member_flags(), Mode::empty(), member_resolve())
            .map_err(MemberError::Open)?;
        let stat = stat_of(&fd).map_err(MemberError::Stat)?;
        may_leave(&stat).map_err(MemberError::Refused)?;
        Ok(fd)
    }

    impl Opener for ViewOpener {
        type Fd = OwnedFd;

        fn open_all(&self, members: &[PathBuf]) -> Result<Vec<OwnedFd>, String> {
            let root = rfs::open(
                &self.root,
                OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC,
                Mode::empty(),
            )
            .map_err(|e| format!("{}: {e}", self.root.display()))?;
            members
                .iter()
                .map(|rel| open_member(&root, rel).map_err(|e| format!("{}: {e}", rel.display())))
                .collect()
        }
    }
}

/// Off Linux there are no fds to hand out (development on the session bus).
#[cfg(not(target_os = "linux"))]
pub enum NoFd {}

#[cfg(not(target_os = "linux"))]
impl Opener for ViewOpener {
    type Fd = NoFd;

    fn open_all(&self, _members: &[PathBuf]) -> Result<Vec<NoFd>, String> {
        Err(format!(
            "{}: read-only fds are Linux only",
            self.root.display()
        ))
    }
}

/// Linux only (CI runs them): every case asserts the exact error, so a missing resolve flag turns
/// it red. Removing RESOLVE_BENEATH reds `a_way_out_of_the_view_is_exdev`, removing
/// RESOLVE_NO_SYMLINKS reds `a_link_in_the_middle_is_eloop`; O_NOFOLLOW and RESOLVE_NO_SYMLINKS
/// each make a link at the end ELOOP alone, and RESOLVE_NO_XDEV needs a mount (vm-roms-check.sh
/// inplace), so those three are covered by `the_flags_are_the_adrs` only.
#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::imp::{member_flags, member_resolve, open_member, MemberError};
    use super::*;
    use crate::fdrule::{FileKind, Refusal};
    use rustix::fs::{self as rfs, Mode, OFlags, ResolveFlags};
    use rustix::io::Errno;
    use std::os::fd::OwnedFd;
    use std::os::unix::fs::{symlink, PermissionsExt};

    const ENTRY: &str = "0123456789abcdef0123456789abcdef";

    /// `<tmp>/view/nes/<ENTRY>/` and `<tmp>/outside/secret.nes` (0644): the view's root opened as
    /// the service opens it, and the entry folder below it.
    fn view() -> (tempfile::TempDir, OwnedFd, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(dir.path().join("view/nes").join(ENTRY)).unwrap();
        std::fs::create_dir_all(dir.path().join("outside")).unwrap();
        put(&dir.path().join("outside/secret.nes"), 0o644);
        let root = rfs::open(
            dir.path().join("view"),
            OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )
        .unwrap();
        (dir, root, Path::new("nes").join(ENTRY))
    }

    fn put(path: &Path, mode: u32) {
        std::fs::write(path, b"rom").unwrap();
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode)).unwrap();
    }

    fn err_of(r: Result<OwnedFd, MemberError>) -> MemberError {
        r.map(drop).unwrap_err()
    }

    /// The success path needs a file no app uid owns, and the test may run as one (a CI runner is
    /// uid 1001): /etc/passwd is root's and 0644 on every Linux.
    #[test]
    fn a_good_member_opens_read_only() {
        let fds = ViewOpener::new(Path::new("/etc"))
            .open_all(&[PathBuf::from("passwd")])
            .unwrap();
        assert_eq!(fds.len(), 1);
        let flags = rfs::fcntl_getfl(&fds[0]).unwrap();
        assert_eq!(flags & OFlags::RWMODE, OFlags::RDONLY);
        assert_eq!(rfs::fstat(&fds[0]).unwrap().st_uid, 0);
    }

    #[test]
    fn a_writable_member_is_refused_and_refuses_the_entry() {
        let (dir, root, entry) = view();
        let base = dir.path().join("view");
        put(&base.join(&entry).join("b.nes"), 0o666);
        assert_eq!(
            err_of(open_member(&root, &entry.join("b.nes"))),
            MemberError::Refused(Refusal::Writable(0o666))
        );
        put(&base.join(&entry).join("a.nes"), 0o644);
        let err = ViewOpener::new(&base)
            .open_all(&[entry.join("b.nes"), entry.join("a.nes")])
            .unwrap_err();
        assert!(err.contains("b.nes: group- or other-writable"), "{err}");
    }

    /// A real file outside the view: `..` out of it is EXDEV (RESOLVE_BENEATH), not opened.
    #[test]
    fn a_way_out_of_the_view_is_exdev() {
        let (_dir, root, _entry) = view();
        assert_eq!(
            err_of(open_member(&root, Path::new("../outside/secret.nes"))),
            MemberError::Open(Errno::XDEV)
        );
    }

    /// A link among the folders (to a folder inside the view, and one out of it) is ELOOP
    /// (RESOLVE_NO_SYMLINKS), though O_NOFOLLOW alone would follow it.
    #[test]
    fn a_link_in_the_middle_is_eloop() {
        let (dir, root, entry) = view();
        let base = dir.path().join("view");
        put(&base.join(&entry).join("a.nes"), 0o644);
        symlink(ENTRY, base.join("nes/alias")).unwrap();
        symlink("../../outside", base.join("nes/out")).unwrap();
        for rel in ["nes/alias/a.nes", "nes/out/secret.nes"] {
            assert_eq!(
                err_of(open_member(&root, Path::new(rel))),
                MemberError::Open(Errno::LOOP),
                "{rel}"
            );
        }
    }

    #[test]
    fn a_link_at_the_end_is_eloop() {
        let (dir, root, entry) = view();
        let base = dir.path().join("view");
        put(&base.join(&entry).join("a.nes"), 0o644);
        symlink("a.nes", base.join(&entry).join("link.nes")).unwrap();
        assert_eq!(
            err_of(open_member(&root, &entry.join("link.nes"))),
            MemberError::Open(Errno::LOOP)
        );
    }

    /// A FIFO opens without blocking (O_NONBLOCK) and a folder opens read-only; the rule on the
    /// fd refuses both by what they are.
    #[test]
    fn a_fifo_and_a_folder_are_refused_by_the_rule() {
        let (dir, root, entry) = view();
        rfs::mknodat(
            rfs::CWD,
            dir.path().join("view").join(&entry).join("fifo.nes"),
            rfs::FileType::Fifo,
            Mode::from_raw_mode(0o644),
            0,
        )
        .unwrap();
        assert_eq!(
            err_of(open_member(&root, &entry.join("fifo.nes"))),
            MemberError::Refused(Refusal::NotRegular(FileKind::Fifo))
        );
        assert_eq!(
            err_of(open_member(&root, &entry)),
            MemberError::Refused(Refusal::NotRegular(FileKind::Directory))
        );
    }

    #[test]
    fn the_flags_are_the_adrs() {
        assert_eq!(
            member_flags(),
            OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC
        );
        assert_eq!(
            member_resolve(),
            ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_XDEV
        );
    }
}
