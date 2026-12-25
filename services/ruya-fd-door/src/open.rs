//! The fd door (ADR-048 A10 points 1 and 2): every fd a service hands out is opened through its
//! own read-only view of the folder it serves (ruya-gamedata's: `/run/ruya-gamedata/ro`, the
//! unit's `BindReadOnlyPaths=`), so a reopen of it for writing through `/proc/self/fd/N` meets a
//! read-only mount (EROFS) whatever the file's mode. The view's root is opened once per call
//! (`O_PATH | O_DIRECTORY`) and taken as a `ruya_fs::Dir`; each member is opened below it with
//! ruya-fs's one confined walk, `Dir::open_entry_on_mount`: plain names only, every folder and the
//! member `openat` with `O_NOFOLLOW` from the one above, the member
//! `O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY | O_CLOEXEC` (a FIFO planted there opens
//! without blocking and is then refused), and every fd on the view root's own mount by its unique
//! mount id (no other mount, a bind of the same file system included). Never `openat2`: the unit's
//! `RestrictSUIDSGID=yes` makes its seccomp filter answer it with ENOSYS (lead-57, image 0.0.111).
//! Then `fstat` of the member's fd decides (`fdrule::may_leave`). Nothing looks at the path before
//! the open. Off Linux there are no fds: `ViewOpener` refuses every open.
//!
//! **A drive** (ADR-048 A42 point 5) is no view of the service's: [`open_below`] opens members below a
//! folder the service opened and checked itself, by the same walk and the same rule, each of the size
//! the caller names. Its mount can be written, so there the rule alone keeps an fd from being
//! reopened for writing.
//!
//! What the door returns is a [`ViewFd`], not an `OwnedFd`: its field is private to this module and
//! only `open_member` builds one, after `may_leave`, so no other fd reaches a bus reply by the
//! types. A service's `dbus.rs` turns it into the bus's `zvariant::OwnedFd` (`From<ViewFd>`) and
//! never builds one from a raw fd: its test calls [`crate::bus_source::assert_only_view_fds`].

use std::path::{Path, PathBuf};

/// Opens files of one read-only view: the members of one entry, every one or none, or several
/// entries' box art, each on its own.
pub trait Opener {
    /// What one opened member is ([`ViewFd`] for [`ViewOpener`]).
    type Fd;
    /// The files at these paths below the view's root, one answer each in order: its fd, or why it
    /// cannot be opened or may not leave (`fdrule::may_leave`). An error when the view itself does
    /// not open.
    fn open_each(&self, paths: &[PathBuf]) -> Result<Vec<Result<Self::Fd, String>>, String>;

    /// Every file at these paths, in order; an error (which one and why) when any of them does not
    /// open or may not leave, and then no fd is kept.
    fn open_all(&self, paths: &[PathBuf]) -> Result<Vec<Self::Fd>, String> {
        self.open_each(paths)?.into_iter().collect()
    }
}

/// An fd the fd rule passed (`fdrule::may_leave`): the only fd a service puts on the bus. The
/// field is private to this module and no `From<OwnedFd>` exists, so `open_member` is the one
/// place that builds one (RUY-1831; `scripts/lint-shared-homes.ps1` `fd-maker` pins the services).
/// Off Linux there are no fds, and no value of this type can exist.
///
/// ```
/// fn takes(_: ruya_fd_door::open::ViewFd) {}
/// ```
///
/// Another crate cannot build one:
///
/// ```compile_fail,E0603
/// let _ = ruya_fd_door::open::ViewFd(todo!());
/// ```
///
/// nor convert a raw fd into one (checked where there are fds, on Linux):
///
/// ```compile_fail
/// fn raw(fd: std::os::fd::OwnedFd) -> ruya_fd_door::open::ViewFd {
///     fd.into()
/// }
/// ```
#[derive(Debug)]
pub struct ViewFd(Inner);

#[cfg(target_os = "linux")]
type Inner = std::os::fd::OwnedFd;
#[cfg(not(target_os = "linux"))]
type Inner = std::convert::Infallible;

/// Opens members through the read-only view at `root`.
pub struct ViewOpener {
    root: PathBuf,
}

impl ViewOpener {
    /// `root` is a constant of the service: a folder that holds only files meant to leave it, read-only to the
    /// service (its unit binds it so) wherever nothing has to be written there. The rule passes any regular file
    /// the service may read, its private ones too, so a wrong root hands them out.
    pub fn new(root: &Path) -> ViewOpener {
        ViewOpener {
            root: root.to_path_buf(),
        }
    }
}

/// One member of a set [`open_below`] opens: its path below the folder, plain names, and the bytes it
/// must have.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Below {
    pub path: PathBuf,
    pub size: u64,
}

/// Why [`open_below`] hands out no fd.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BelowError {
    /// The member, or a folder on its path, is not there. Every other refusal is `false`.
    pub missing: bool,
    /// Which member and why, for a log.
    pub why: String,
}

/// Every one of `members` below `folder`, in order, or an error and no fd: opened
/// as [`ViewOpener`] opens them, on the mount `folder` is on, and each exactly as big as it says (a
/// file that was changed elsewhere is not the one the service knows). `folder` is the caller's to
/// check: the module docs.
#[cfg(target_os = "linux")]
pub fn open_below(folder: &ruya_fs::Dir, members: &[Below]) -> Result<Vec<ViewFd>, BelowError> {
    members
        .iter()
        .map(|m| {
            imp::open_sized(folder, m).map_err(|e| BelowError {
                missing: e.is_missing(),
                why: format!("{}: {e}", m.path.display()),
            })
        })
        .collect()
}

/// Off Linux there are no fds to hand out.
#[cfg(not(target_os = "linux"))]
pub fn open_below(folder: &ruya_fs::Dir, _members: &[Below]) -> Result<Vec<ViewFd>, BelowError> {
    Err(BelowError {
        missing: false,
        why: format!("{}: read-only fds are Linux only", folder.path().display()),
    })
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
        /// It has another size than the caller knows ([`Below`]).
        Size { is: u64, known: u64 },
    }

    impl MemberError {
        /// The open met nothing where the member, or a folder on its path, should be.
        pub(super) fn is_missing(&self) -> bool {
            matches!(self, MemberError::Open(e) if e.kind() == io::ErrorKind::NotFound)
        }
    }

    impl fmt::Display for MemberError {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            match self {
                MemberError::Link => write!(f, "a link on its path; links are not followed"),
                MemberError::OtherMount(m) => write!(f, "{m}"),
                MemberError::Open(e) => write!(f, "{e}"),
                MemberError::Stat(e) => write!(f, "fstat: {e}"),
                MemberError::Refused(why) => write!(f, "{why}"),
                MemberError::Size { is, known } => write!(f, "{is} bytes, not the {known} known"),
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
        let fd = OwnedFd::from(root.open_entry_on_mount(rel).map_err(open_error)?);
        let stat = stat_of(&fd).map_err(MemberError::Stat)?;
        may_leave(&stat).map_err(MemberError::Refused)?;
        Ok(ViewFd(fd))
    }

    /// [`open_member`], and the size of the opened fd is the one `member` names.
    pub(super) fn open_sized(folder: &Dir, member: &Below) -> Result<ViewFd, MemberError> {
        let fd = open_member(folder, &member.path)?;
        // Never negative for the regular file the rule passed.
        let is = rfs::fstat(&fd).map_err(MemberError::Stat)?.st_size as u64;
        if is != member.size {
            return Err(MemberError::Size {
                is,
                known: member.size,
            });
        }
        Ok(fd)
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

/// Off Linux there are no fds to hand out (development on the session bus).
#[cfg(not(target_os = "linux"))]
impl Opener for ViewOpener {
    type Fd = ViewFd;

    fn open_each(&self, _paths: &[PathBuf]) -> Result<Vec<Result<ViewFd, String>>, String> {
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
    use super::imp::{open_member, open_root, open_sized, MemberError};
    use super::*;
    use crate::fdrule::{may_leave, FileKind, FileStat, Refusal};
    use rustix::fs::{self as rfs, Mode, OFlags};
    use rustix::io::Errno;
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

    /// ADR-048 A42 point 5: a member below a folder of the caller's opens only with the size it
    /// knows, read-only; one member off refuses the set. (/etc/passwd: no app uid owns it.)
    #[test]
    fn a_member_below_a_folder_has_the_size_the_caller_knows() {
        let etc = ruya_fs::Dir::open(Path::new("/etc")).unwrap();
        let size = std::fs::metadata("/etc/passwd").unwrap().len();
        let passwd = |size| Below {
            path: "passwd".into(),
            size,
        };
        if !ruya_fs::unique_mount_ids() {
            assert!(open_below(&etc, &[passwd(size)]).is_err());
            return;
        }
        let fds = open_below(&etc, &[passwd(size)]).unwrap();
        let flags = rfs::fcntl_getfl(&fds[0]).unwrap();
        assert_eq!(flags & OFlags::RWMODE, OFlags::RDONLY);
        for off in [size - 1, size + 1, 0] {
            let err = open_sized(&etc, &passwd(off)).map(drop).unwrap_err();
            assert!(
                matches!(err, MemberError::Size { is, known } if (is, known) == (size, off)),
                "{err:?}"
            );
            let set = open_below(&etc, &[passwd(size), passwd(off)]);
            let refused = set.unwrap_err();
            assert!(
                refused.why.starts_with("passwd: ") && !refused.missing,
                "{refused:?}"
            );
        }
    }

    /// Below a drive's folder too a link is not followed, whichever part it is, and the rule holds.
    #[test]
    fn a_link_or_a_writable_member_below_a_folder_is_refused() {
        let (dir, root, entry) = view();
        let base = dir.path().join("view");
        let member = |path: PathBuf| Below { path, size: 3 };
        put(&base.join(&entry).join("a.nes"), 0o666);
        let secret = dir.path().join("outside/secret.nes");
        symlink(&secret, base.join(&entry).join("link.nes")).unwrap();
        symlink(dir.path().join("outside"), base.join("snes")).unwrap();
        for (path, link) in [
            (entry.join("link.nes"), true),
            (PathBuf::from("snes/secret.nes"), true),
            (entry.join("a.nes"), false),
        ] {
            let Some(err) = checked(open_sized(&root, &member(path.clone()))) else {
                return;
            };
            match err {
                MemberError::Link => assert!(link, "{}", path.display()),
                MemberError::Refused(Refusal::Writable(0o666)) => {
                    assert!(!link, "{}", path.display())
                }
                other => panic!("{}: {other:?}", path.display()),
            }
        }
    }

    /// Only nothing there is `missing`: not a link, not another kind of thing, not a read that failed.
    #[test]
    fn only_a_member_that_is_not_there_is_missing() {
        let (dir, root, entry) = view();
        let base = dir.path().join("view");
        std::fs::create_dir(base.join(&entry).join("folder.nes")).unwrap();
        symlink("folder.nes", base.join(&entry).join("link.nes")).unwrap();
        let refused = |path: PathBuf| {
            let e = open_below(&root, &[Below { path, size: 3 }]).map(drop);
            e.unwrap_err()
        };
        for path in [entry.join("gone.nes"), PathBuf::from("snes/gone/a.nes")] {
            let e = refused(path);
            assert!(e.missing, "{e:?}");
        }
        for path in [entry.join("folder.nes"), entry.join("link.nes")] {
            let e = refused(path);
            assert!(!e.missing, "{e:?}");
        }
        let read = MemberError::Open(std::io::Error::from_raw_os_error(Errno::IO.raw_os_error()));
        assert!(!read.is_missing());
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
