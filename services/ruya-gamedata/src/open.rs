//! The fd door (ADR-048 A10 points 1 and 2): every fd the service hands out is opened through its
//! read-only view of the collection, `/run/ruya-gamedata/ro` (the unit's
//! `BindReadOnlyPaths=/var/lib/ruyaos/roms:/run/ruya-gamedata/ro`), so a reopen of it for writing
//! through `/proc/self/fd/N` meets a read-only mount (EROFS) whatever the file's mode. The view's
//! root is opened once per call (`O_PATH | O_DIRECTORY`) and taken as a `ruya_fs::Dir`; each
//! member is opened below it with ruya-fs's one confined walk, `Dir::open_file_on_mount`: plain
//! names only, every folder and the member `openat` with `O_NOFOLLOW` from the one above, the
//! member `O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY | O_CLOEXEC` (a FIFO planted there opens
//! without blocking and is then refused), and every fd on the view root's own mount by its unique
//! mount id (no other mount, a bind of the same file system included). Never `openat2`: the unit's
//! `RestrictSUIDSGID=yes` makes its seccomp filter answer it with ENOSYS (lead-57, image 0.0.111).
//! Then `fstat` of the member's fd decides (`fdrule::may_leave`). Nothing looks at the path before
//! the open. Off Linux there are no fds: `ViewOpener` refuses every open.
//!
//! What the door returns is a [`ViewFd`], not an `OwnedFd`: its field is private to this module and
//! only `open_member` builds one, after `may_leave`, so no other fd reaches a bus reply by the
//! types. `dbus.rs` turns it into the bus's `zvariant::OwnedFd` (`From<ViewFd>`) and never builds
//! one from a raw fd: `no_other_fd_reaches_the_bus` reads its source for that.

use std::path::{Path, PathBuf};

use crate::collection::Opener;

/// The service's read-only view of the collection.
pub const VIEW_DIR: &str = "/run/ruya-gamedata/ro";

/// How many descriptors one fd handed out is in the process at its peak: the opened one, and the
/// copy zvariant's `add_fd` makes into the reply until it is sent.
pub const FD_COPIES: usize = 2;
/// The descriptors the process holds apart from those: the bus connections, the helpers' sockets,
/// the state files and an import's staged files.
pub const BASE_FDS: usize = 256;
/// `LimitNOFILE=` of `ruya-gamedata.service` (`tests/units.rs` checks the unit): every fd
/// Platform1's doors have in flight was opened here, so the peak is theirs (ADR-048 A33), with room
/// to spare.
pub const LIMIT_NOFILE: usize = 4096;
const _: () = assert!(FD_COPIES * ruya_ids::MAX_FDS_IN_FLIGHT + BASE_FDS <= LIMIT_NOFILE);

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
    use rustix::fs::{self as rfs, FileType, Mode, OFlags};
    use rustix::io::Errno;
    use ruya_fs::{Dir, NotFollowed, OtherMount};
    use std::fmt;
    use std::io;
    use std::os::fd::{AsFd, BorrowedFd, OwnedFd};

    /// An fd the fd rule passed (`fdrule::may_leave`): the only fd the service puts on the bus.
    /// The field is private to this module and no `From<OwnedFd>` exists, so `open_member` is the
    /// one place that builds one (RUY-1831; `scripts/lint-shared-homes.ps1` `fd-maker` pins the
    /// other crates).
    #[derive(Debug)]
    pub struct ViewFd(OwnedFd);

    impl AsFd for ViewFd {
        fn as_fd(&self) -> BorrowedFd<'_> {
            self.0.as_fd()
        }
    }

    impl From<ViewFd> for zbus::zvariant::OwnedFd {
        fn from(fd: ViewFd) -> Self {
            zbus::zvariant::OwnedFd::from(fd.0)
        }
    }

    /// Why one member does not leave.
    #[derive(Debug)]
    pub(super) enum MemberError {
        /// A link on its path, a folder or the member itself (`ruya_fs::NotFollowed`: `O_NOFOLLOW`
        /// answered ELOOP, or ENOTDIR where the kernel checks `O_DIRECTORY` first).
        Link,
        /// A folder or the member is on another mount than the view's root
        /// (`ruya_fs::OtherMount`, which the error carries: its unique mount id differs).
        OtherMount(io::Error),
        /// The open failed otherwise: a name that is not plain, a part missing, a file where a
        /// folder belongs, a kernel without unique mount ids.
        Open(io::Error),
        /// `fstat` of the opened fd failed.
        Stat(Errno),
        /// The fd rule refused what the fd is.
        Refused(Refusal),
    }

    impl fmt::Display for MemberError {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            match self {
                MemberError::Link => write!(f, "a link on its path; links are not followed"),
                MemberError::OtherMount(m) => write!(f, "{m}"),
                MemberError::Open(e) => write!(f, "{e}"),
                MemberError::Stat(e) => write!(f, "fstat: {e}"),
                MemberError::Refused(why) => write!(f, "{why}"),
            }
        }
    }

    /// What the confined open's error means.
    fn open_error(err: io::Error) -> MemberError {
        if NotFollowed::is(&err) {
            MemberError::Link
        } else if OtherMount::of(&err).is_some() {
            MemberError::OtherMount(err)
        } else {
            MemberError::Open(err)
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

    /// One member below the open view `root`: the confined open, then the rule on `fstat` of
    /// that fd.
    pub(super) fn open_member(root: &Dir, rel: &Path) -> Result<ViewFd, MemberError> {
        let fd = OwnedFd::from(root.open_file_on_mount(rel).map_err(open_error)?);
        let stat = stat_of(&fd).map_err(MemberError::Stat)?;
        may_leave(&stat).map_err(MemberError::Refused)?;
        Ok(ViewFd(fd))
    }

    /// The view's root as the service opens it.
    pub(super) fn open_root(root: &Path) -> io::Result<Dir> {
        let fd = rfs::open(
            root,
            OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC,
            Mode::empty(),
        )?;
        Dir::from_fd(fd)
    }

    impl Opener for ViewOpener {
        type Fd = ViewFd;

        fn open_each(&self, paths: &[PathBuf]) -> Result<Vec<Result<ViewFd, String>>, String> {
            let root =
                open_root(&self.root).map_err(|e| format!("{}: {e}", self.root.display()))?;
            Ok(paths
                .iter()
                .map(|rel| open_member(&root, rel).map_err(|e| format!("{}: {e}", rel.display())))
                .collect())
        }
    }
}

#[cfg(target_os = "linux")]
pub use imp::ViewFd;

/// Off Linux there are no fds to hand out (development on the session bus).
#[cfg(not(target_os = "linux"))]
pub enum NoFd {}

#[cfg(not(target_os = "linux"))]
impl Opener for ViewOpener {
    type Fd = NoFd;

    fn open_each(&self, _paths: &[PathBuf]) -> Result<Vec<Result<NoFd, String>>, String> {
        Err(format!(
            "{}: read-only fds are Linux only",
            self.root.display()
        ))
    }
}

/// Linux only (CI and the lead's WSL run them; this Windows host only type-checks them): every case
/// asserts the exact error. The walk's own cases (a folder swapped between two steps, the flags)
/// are ruya-fs's (`src/tests/linux/on_mount.rs`); these hold the door's mapping and its rule.
/// Linux before 6.8 reports no unique mount id: there every open is refused, which [`checked`]
/// asserts instead of the case.
#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::imp::{open_member, open_root, MemberError};
    use super::*;
    use crate::fdrule::{may_leave, FileKind, FileStat, Refusal};
    use rustix::fs::{self as rfs, Mode, OFlags};
    use std::os::unix::fs::{symlink, MetadataExt, PermissionsExt};

    const ENTRY: &str = "0123456789abcdef0123456789abcdef";

    /// `<tmp>/view/nes/<ENTRY>/` and `<tmp>/outside/secret.nes` (0644): the view's root opened as
    /// the service opens it, and the entry folder below it.
    fn view() -> (tempfile::TempDir, ruya_fs::Dir, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(dir.path().join("view/nes").join(ENTRY)).unwrap();
        std::fs::create_dir_all(dir.path().join("outside")).unwrap();
        put(&dir.path().join("outside/secret.nes"), 0o644);
        let root = open_root(&dir.path().join("view")).unwrap();
        (dir, root, Path::new("nes").join(ENTRY))
    }

    fn put(path: &Path, mode: u32) {
        std::fs::write(path, b"rom").unwrap();
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode)).unwrap();
    }

    /// `Some(err)` on a kernel with unique mount ids; else the refusal (`Unsupported`) is asserted
    /// and `None` ends the case.
    fn checked(r: Result<ViewFd, MemberError>) -> Option<MemberError> {
        let err = r.map(drop).unwrap_err();
        if ruya_fs::unique_mount_ids() {
            return Some(err);
        }
        match err {
            MemberError::Open(e) => assert!(e.to_string().contains("no unique mount id"), "{e}"),
            other => panic!("refused without unique mount ids, not {other:?}"),
        }
        None
    }

    /// The success path needs a file no app uid owns, and the test may run as one (a CI runner is
    /// uid 1001): /etc/passwd is root's and 0644 on every Linux.
    #[test]
    fn a_good_member_opens_read_only() {
        let r = ViewOpener::new(Path::new("/etc")).open_all(&[PathBuf::from("passwd")]);
        if !ruya_fs::unique_mount_ids() {
            let err = r.map(drop).unwrap_err();
            assert!(
                err.contains("passwd: the kernel reports no unique mount id"),
                "{err}"
            );
            return;
        }
        let fds = r.unwrap();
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
        let Some(err) = checked(open_member(&root, &entry.join("b.nes"))) else {
            return;
        };
        assert!(
            matches!(err, MemberError::Refused(Refusal::Writable(0o666))),
            "{err:?}"
        );
        put(&base.join(&entry).join("a.nes"), 0o644);
        let err = ViewOpener::new(&base)
            .open_all(&[entry.join("b.nes"), entry.join("a.nes")])
            .unwrap_err();
        assert!(err.contains("b.nes: group- or other-writable"), "{err}");
    }

    /// `..` out of the view and an absolute path are refused by their names, before any open
    /// (both name a real file that is readable).
    #[test]
    fn a_way_out_of_the_view_is_refused_by_its_names() {
        let (dir, root, _entry) = view();
        let outside = dir.path().join("outside/secret.nes");
        for rel in [Path::new("../outside/secret.nes"), outside.as_path()] {
            let err = open_member(&root, rel).map(drop).unwrap_err();
            match err {
                MemberError::Open(e) => assert!(
                    e.to_string().ends_with("not a path of plain names"),
                    "{rel:?}: {e}"
                ),
                other => panic!("{rel:?}: {other:?}"),
            }
        }
    }

    /// A link among the folders, to a folder inside the view and to one out of it, is a link.
    #[test]
    fn a_link_in_the_middle_is_a_link() {
        let (dir, root, entry) = view();
        let base = dir.path().join("view");
        put(&base.join(&entry).join("a.nes"), 0o644);
        symlink(ENTRY, base.join("nes/alias")).unwrap();
        symlink("../../outside", base.join("nes/out")).unwrap();
        for rel in ["nes/alias/a.nes", "nes/out/secret.nes"] {
            let Some(err) = checked(open_member(&root, Path::new(rel))) else {
                return;
            };
            assert!(matches!(err, MemberError::Link), "{rel}: {err:?}");
            assert_eq!(
                err.to_string(),
                "a link on its path; links are not followed"
            );
        }
    }

    #[test]
    fn a_link_at_the_end_is_a_link() {
        let (dir, root, entry) = view();
        let base = dir.path().join("view");
        put(&base.join(&entry).join("a.nes"), 0o644);
        symlink("a.nes", base.join(&entry).join("link.nes")).unwrap();
        let Some(err) = checked(open_member(&root, &entry.join("link.nes"))) else {
            return;
        };
        assert!(matches!(err, MemberError::Link), "{err:?}");
    }

    /// A FIFO opens without blocking (O_NONBLOCK) and a folder opens read-only; the rule on the
    /// fd refuses both by what they are. (A FIFO that blocked would hang this test: ruya-fs's
    /// own FIFO case runs under a one-second limit.)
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
        let Some(err) = checked(open_member(&root, &entry.join("fifo.nes"))) else {
            return;
        };
        assert!(
            matches!(
                err,
                MemberError::Refused(Refusal::NotRegular(FileKind::Fifo))
            ),
            "{err:?}"
        );
        let err = open_member(&root, &entry).map(drop).unwrap_err();
        assert!(
            matches!(
                err,
                MemberError::Refused(Refusal::NotRegular(FileKind::Directory))
            ),
            "{err:?}"
        );
    }

    /// `/proc` is its own mount below `/`: a member below it, or the mount itself as the member,
    /// is on another mount than a view rooted at `/`.
    #[test]
    fn another_mount_is_refused() {
        let root = open_root(Path::new("/")).unwrap();
        for rel in ["proc/version", "proc"] {
            let Some(err) = checked(open_member(&root, Path::new(rel))) else {
                return;
            };
            match &err {
                MemberError::OtherMount(e) => {
                    let m = ruya_fs::OtherMount::of(e).expect("carried");
                    assert_eq!(m.rel, Path::new("proc"), "{rel}");
                }
                other => panic!("{rel}: {other:?}"),
            }
            assert!(
                err.to_string().starts_with("proc is on another mount"),
                "{err}"
            );
        }
    }

    /// The open does not prevent a hard link: it is a file on the view's mount, and the fd rule
    /// decides on its owner and mode (`fs.protected_hardlinks` and the 0700 folders keep apps
    /// from making one). Here the link is to a 0644 file the test's own uid owns: the result is
    /// exactly what the rule says of that file.
    #[test]
    fn a_hard_link_is_judged_by_the_rule() {
        let (dir, root, entry) = view();
        let outside = dir.path().join("outside/secret.nes");
        std::fs::hard_link(&outside, dir.path().join("view").join(&entry).join("h.nes")).unwrap();
        let meta = std::fs::metadata(&outside).unwrap();
        let want = may_leave(&FileStat {
            kind: FileKind::Regular,
            mode: meta.mode() & 0o7777,
            uid: meta.uid(),
        });
        let r = open_member(&root, &entry.join("h.nes"));
        if !ruya_fs::unique_mount_ids() {
            assert!(checked(r).is_none());
            return;
        }
        match (r, want) {
            (Ok(_), Ok(())) => {}
            (Err(MemberError::Refused(got)), Err(want)) => assert_eq!(got, want),
            (got, want) => panic!("{:?} against the rule's {want:?}", got.map(drop)),
        }
    }
}

/// The bus adapter takes the door's fd only (RUY-1831): `dbus.rs` names `OwnedFd` only as the bus's
/// `zbus::zvariant::OwnedFd` in a reply type (never `OwnedFd::from`, `::new`, `from_raw_fd`), so an
/// fd the fd rule has not passed has no way in by a line there. The conversion is `From<ViewFd>`
/// in this file. A source read, host and Linux alike (the interface is Linux only).
#[cfg(test)]
mod bus_source {
    /// The lines of `source` that build an fd by a route other than the door's `ViewFd`.
    fn raw_fd_lines(source: &str) -> Vec<String> {
        source
            .lines()
            .filter(|l| !l.trim_start().starts_with("//"))
            .filter(|l| {
                let mut rest = *l;
                let mut raw = l.contains("from_raw_fd") || l.contains("FromRawFd");
                while let Some(at) = rest.find("OwnedFd") {
                    let (before, after) = rest.split_at(at);
                    let after = &after["OwnedFd".len()..];
                    raw |= !before.ends_with("zvariant::") || after.starts_with("::");
                    rest = after;
                }
                raw
            })
            .map(|l| l.trim().to_owned())
            .collect()
    }

    #[test]
    fn no_other_fd_reaches_the_bus() {
        let source = include_str!("dbus.rs");
        let code = source.split("\n#[cfg(test)]\nmod tests {").next().unwrap();
        assert!(
            code.contains("zbus::zvariant::OwnedFd"),
            "the reply types moved: update this test"
        );
        assert_eq!(raw_fd_lines(code), Vec::<String>::new());
    }

    #[test]
    fn the_scan_sees_a_raw_fd() {
        for line in [
            "zbus::zvariant::OwnedFd::from(fd)",
            "std::os::fd::OwnedFd::from(file)",
            "let fd = unsafe { OwnedFd::from_raw_fd(3) };",
            "use std::os::fd::FromRawFd;",
            "fn f() -> Vec<OwnedFd> {",
        ] {
            assert_eq!(raw_fd_lines(line).len(), 1, "{line}");
        }
        for line in [
            "fn f() -> (String, Vec<zbus::zvariant::OwnedFd>) {",
            "// OwnedFd::from(fd) in a comment",
            "fds.into_iter().map(Into::into).collect(),",
        ] {
            assert!(raw_fd_lines(line).is_empty(), "{line}");
        }
    }
}
