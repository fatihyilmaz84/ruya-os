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
    use crate::fdrule::{may_leave, FileKind, FileStat};
    use rustix::fs::{self as rfs, FileType, Mode, OFlags, ResolveFlags};
    use std::os::fd::OwnedFd;

    /// The fd rule's view of `fstat` on an fd.
    pub(super) fn stat_of(fd: &OwnedFd) -> rustix::io::Result<FileStat> {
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

    impl Opener for ViewOpener {
        type Fd = OwnedFd;

        fn open_all(&self, members: &[PathBuf]) -> Result<Vec<OwnedFd>, String> {
            let root = rfs::open(
                &self.root,
                OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC,
                Mode::empty(),
            )
            .map_err(|e| format!("{}: {e}", self.root.display()))?;
            let mut fds = Vec::with_capacity(members.len());
            for rel in members {
                let fd = rfs::openat2(&root, rel, member_flags(), Mode::empty(), member_resolve())
                    .map_err(|e| format!("{}: {e}", rel.display()))?;
                let stat = stat_of(&fd).map_err(|e| format!("{}: fstat: {e}", rel.display()))?;
                may_leave(&stat).map_err(|why| format!("{}: {why}", rel.display()))?;
                fds.push(fd);
            }
            Ok(fds)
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

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;
    use std::os::unix::fs::{symlink, PermissionsExt};

    const ENTRY: &str = "0123456789abcdef0123456789abcdef";

    fn tree() -> (tempfile::TempDir, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let entry = dir.path().join("nes").join(ENTRY);
        std::fs::create_dir_all(&entry).unwrap();
        (dir, Path::new("nes").join(ENTRY))
    }

    fn put(dir: &Path, rel: &Path, mode: u32) {
        let p = dir.join(rel);
        std::fs::write(&p, b"rom").unwrap();
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(mode)).unwrap();
    }

    /// A file the test's own uid owns: it leaves read-only when that uid is no app's (root, a system
    /// user), and is refused as app-owned when it is one (a CI runner is uid 1001, in the profile
    /// range): both are the rule.
    #[test]
    fn a_good_member_opens_read_only() {
        let (dir, entry) = tree();
        put(dir.path(), &entry.join("a.nes"), 0o644);
        let got = ViewOpener::new(dir.path()).open_all(&[entry.join("a.nes")]);
        let me = rustix::process::getuid().as_raw();
        if ruya_accounts::account::may_be_profile_uid(me) {
            let err = got.unwrap_err();
            assert!(err.contains(&format!("owned by uid {me}")), "{err}");
            return;
        }
        let fds = got.unwrap();
        let flags = rustix::fs::fcntl_getfl(&fds[0]).unwrap();
        assert_eq!(
            flags & rustix::fs::OFlags::RWMODE,
            rustix::fs::OFlags::RDONLY
        );
    }

    #[test]
    fn a_writable_member_refuses_the_whole_entry() {
        let (dir, entry) = tree();
        put(dir.path(), &entry.join("a.nes"), 0o644);
        put(dir.path(), &entry.join("b.nes"), 0o666);
        let err = ViewOpener::new(dir.path())
            .open_all(&[entry.join("b.nes"), entry.join("a.nes")])
            .unwrap_err();
        assert!(err.contains("b.nes: group- or other-writable"), "{err}");
    }

    #[test]
    fn a_link_a_fifo_a_folder_and_a_way_out_are_refused() {
        let (dir, entry) = tree();
        put(dir.path(), &entry.join("a.nes"), 0o644);
        symlink("a.nes", dir.path().join(&entry).join("link.nes")).unwrap();
        rustix::fs::mknodat(
            rustix::fs::CWD,
            dir.path().join(&entry).join("fifo.nes"),
            rustix::fs::FileType::Fifo,
            rustix::fs::Mode::from_raw_mode(0o644),
            0,
        )
        .unwrap();
        let opener = ViewOpener::new(dir.path());
        for (rel, why) in [
            (entry.join("link.nes"), "link.nes"),
            (entry.join("fifo.nes"), "not a regular file (Fifo)"),
            (entry.clone(), "not a regular file (Directory)"),
            (PathBuf::from("../escape"), "escape"),
        ] {
            let err = opener.open_all(std::slice::from_ref(&rel)).unwrap_err();
            assert!(err.contains(why), "{rel:?}: {err}");
        }
    }

    #[test]
    fn the_flags_are_the_adrs() {
        use rustix::fs::{OFlags, ResolveFlags};
        assert_eq!(
            imp::member_flags(),
            OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC
        );
        assert_eq!(
            imp::member_resolve(),
            ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_XDEV
        );
    }
}
