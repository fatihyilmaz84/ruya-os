//! The primitives on a folder handle (Linux, on `rustix`, as `ruya-play`'s staging handles): every
//! call names one entry of the open folder (`openat`, `mkdirat`, `unlinkat`, `renameat`,
//! `statat`, `readlinkat`, `symlinkat`), so a folder that is swapped for a link after it was
//! opened cannot redirect anything, and an entry that is a link is never followed (`O_NOFOLLOW`,
//! `AT_SYMLINK_NOFOLLOW`).

use crate::walk::Meta;
use crate::{Found, Kind, Space};
use rustix::fs::{self as rfs, AtFlags, FileType, Mode, OFlags, StatxFlags};
use rustix::io::Errno;
use std::ffi::{OsStr, OsString};
use std::fs::File;
use std::io;
use std::os::fd::{AsFd, AsRawFd, OwnedFd};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};

/// An open folder.
#[derive(Debug)]
pub(crate) struct Dir {
    fd: OwnedFd,
}

fn dir_flags() -> OFlags {
    OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC
}

/// How a file is opened for reading: no link at the end, a FIFO or a device without blocking and
/// never as the controlling terminal, never inherited.
pub(crate) fn read_flags() -> OFlags {
    OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::NOCTTY | OFlags::CLOEXEC
}

/// `STATX_MNT_ID_UNIQUE` (`linux/stat.h`, Linux 6.8): rustix 1.1 names only `STATX_MNT_ID`, whose
/// ids are reused after an unmount.
const STATX_MNT_ID_UNIQUE: u32 = 0x4000;

/// The unique id of the mount an open descriptor is on (`statx(fd, "", AT_EMPTY_PATH,
/// STATX_MNT_ID_UNIQUE)`); a kernel that does not report one (before 6.8) is an `Unsupported`
/// error, never a guess. Not `st_dev`: a bind mount of another folder of the same file system keeps
/// the same device.
pub(crate) fn mount_id(fd: impl AsFd) -> io::Result<u64> {
    let st = rfs::statx(
        fd,
        "",
        AtFlags::EMPTY_PATH,
        StatxFlags::from_bits_retain(STATX_MNT_ID_UNIQUE),
    )?;
    if st.stx_mask & STATX_MNT_ID_UNIQUE == 0 {
        return Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "the kernel reports no unique mount id (STATX_MNT_ID_UNIQUE, Linux 6.8 or later)",
        ));
    }
    Ok(st.stx_mnt_id)
}

fn mode(bits: u32) -> Mode {
    Mode::from_raw_mode(bits & 0o7777)
}

fn kind_of(st_mode: u32) -> Kind {
    match FileType::from_raw_mode(st_mode) {
        FileType::Directory => Kind::Dir,
        FileType::RegularFile => Kind::File,
        FileType::Symlink => Kind::Link,
        _ => Kind::Other,
    }
}

/// A `struct stat` number as `u64`: its type differs by architecture (signed or not, 32 or 64
/// bits); a negative one cannot be, and is 0.
fn wide(n: impl TryInto<u64>) -> u64 {
    n.try_into().unwrap_or(0)
}

fn meta_of(st: &rfs::Stat) -> Meta {
    Meta {
        kind: kind_of(st.st_mode),
        bytes: wide(st.st_blocks).saturating_mul(512),
        size: wide(st.st_size),
        dev: wide(st.st_dev),
        ino: wide(st.st_ino),
        links: wide(st.st_nlink),
        modified: moment(st.st_mtime, st.st_mtime_nsec),
        changed: moment(st.st_ctime, st.st_ctime_nsec),
    }
}

/// A time of a `struct stat`, whose number types differ by architecture.
fn moment(secs: impl TryInto<i64>, nanos: impl TryInto<i64>) -> i64 {
    crate::walk::nanos(secs.try_into().unwrap_or(0), nanos.try_into().unwrap_or(0))
}

impl Dir {
    /// The folder an open descriptor names; anything else is refused (`shown` is its name for
    /// the message). The descriptor is used as it comes: no flag is changed.
    pub(crate) fn from_fd(fd: OwnedFd, shown: &Path) -> io::Result<Dir> {
        if kind_of(rfs::fstat(&fd)?.st_mode) != Kind::Dir {
            return Err(crate::not_a_folder(&shown.display().to_string()));
        }
        Ok(Dir { fd })
    }

    /// The trusted folder at `path` (links in `path` itself are the caller's to trust).
    pub(crate) fn open(path: &Path) -> io::Result<Dir> {
        let flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC;
        Ok(Dir {
            fd: rfs::openat(rfs::CWD, path, flags, Mode::empty())?,
        })
    }

    /// The trusted folder at `path`, opened for search only (`O_PATH`): it needs only search (x)
    /// permission, and serves as the folder the names below it are opened from (`openat`, `statat`)
    /// but can never be listed or read itself.
    pub(crate) fn open_search(path: &Path) -> io::Result<Dir> {
        let flags = OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC;
        Ok(Dir {
            fd: rfs::openat(rfs::CWD, path, flags, Mode::empty())?,
        })
    }

    /// The descriptor of this folder.
    pub(crate) fn as_fd(&self) -> std::os::fd::BorrowedFd<'_> {
        self.fd.as_fd()
    }

    pub(crate) fn try_clone(&self) -> io::Result<Dir> {
        Ok(Dir {
            fd: self.fd.try_clone()?,
        })
    }

    /// What `name` is, not following a link; `None` when nothing is there.
    pub(crate) fn kind(&self, name: &OsStr) -> io::Result<Option<Kind>> {
        match rfs::statat(&self.fd, name, AtFlags::SYMLINK_NOFOLLOW) {
            Ok(st) => Ok(Some(kind_of(st.st_mode))),
            Err(Errno::NOENT) => Ok(None),
            Err(e) => Err(e.into()),
        }
    }

    /// The folder `name`: a link there is [`Found::Link`], anything else not a folder
    /// [`Found::Other`]; `NotFound` when nothing is there.
    pub(crate) fn open_dir(&self, name: &OsStr) -> io::Result<Found<Dir>> {
        match rfs::openat(&self.fd, name, dir_flags(), Mode::empty()) {
            Ok(fd) => Ok(Found::It(Dir { fd })),
            Err(e) => self.not_a_folder(name, e),
        }
    }

    /// [`Self::open_dir`] for a folder about to be emptied: one the owner closed to itself (no
    /// read bit, e.g. mode 0 made by a game) refuses the open with `EACCES`, so it is opened as
    /// a bare `O_PATH` handle (`O_NOFOLLOW | O_DIRECTORY` refuse a link: `ELOOP`, or `ENOTDIR`
    /// where the kernel checks the type first), made 0700 through `/proc/self/fd/<fd>` (`fchmod`
    /// refuses an `O_PATH` fd) and opened through that same path, so the folder opened is the
    /// one made writable, not whatever the name means by then. A folder the caller may not change
    /// keeps its error; without `/proc` the error says so (not `NotFound`, which a removal reads
    /// as "already gone").
    pub(crate) fn open_dir_for_removal(&self, name: &OsStr) -> io::Result<Found<Dir>> {
        match rfs::openat(&self.fd, name, dir_flags(), Mode::empty()) {
            Ok(fd) => return Ok(Found::It(Dir { fd })),
            Err(Errno::ACCESS) => {}
            Err(e) => return self.not_a_folder(name, e),
        }
        let flags = OFlags::PATH | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC;
        let handle = match rfs::openat(&self.fd, name, flags, Mode::empty()) {
            Ok(fd) => fd,
            Err(e) => return self.not_a_folder(name, e),
        };
        let through = format!("/proc/self/fd/{}", handle.as_raw_fd());
        match rfs::chmod(&through, mode(0o700)) {
            Ok(()) => {}
            Err(Errno::NOENT) => {
                return Err(io::Error::other(format!(
                    "cannot open up {}: /proc is not mounted",
                    String::from_utf8_lossy(name.as_bytes())
                )))
            }
            Err(e) => return Err(e.into()),
        }
        // The magic link is followed on purpose: it is the inode the handle holds.
        let flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC;
        Ok(Found::It(Dir {
            fd: rfs::openat(rfs::CWD, &through, flags, Mode::empty())?,
        }))
    }

    /// What a refused folder open means: ELOOP for a link, ENOTDIR for a file (or a link, on a
    /// kernel that checks O_DIRECTORY first). Which one it was is read without following; any
    /// other error is the caller's.
    fn not_a_folder(&self, name: &OsStr, err: Errno) -> io::Result<Found<Dir>> {
        match err {
            Errno::LOOP | Errno::NOTDIR => Ok(match self.kind(name)? {
                Some(Kind::Link) => Found::Link,
                _ => Found::Other,
            }),
            e => Err(e.into()),
        }
    }

    /// The entry `name` for reading, whatever it is: nothing looks at it first, and
    /// [`read_flags`] open a FIFO or a device without blocking or making it the controlling
    /// terminal, so what it is is decided on the handle. `None`: a link, not followed
    /// (`O_NOFOLLOW`).
    pub(crate) fn open_entry(&self, name: &OsStr) -> io::Result<Option<File>> {
        match rfs::openat(&self.fd, name, read_flags(), Mode::empty()) {
            Ok(fd) => Ok(Some(File::from(fd))),
            Err(Errno::LOOP) => Ok(None),
            Err(e) => Err(e.into()),
        }
    }

    /// The regular file `name` for reading (the caller looked at its kind first).
    /// `O_NONBLOCK`, so a FIFO swapped in since is refused at once; the kind is checked again on
    /// the handle.
    pub(crate) fn open_read(&self, name: &OsStr) -> io::Result<Found<File>> {
        let Some(file) = self.open_entry(name)? else {
            return Ok(Found::Link);
        };
        if kind_of(rfs::fstat(&file)?.st_mode) != Kind::File {
            return Ok(Found::Other);
        }
        Ok(Found::It(file))
    }

    /// The id of the mount this folder is on ([`mount_id`]).
    pub(crate) fn mount_id(&self) -> io::Result<u64> {
        mount_id(&self.fd)
    }

    /// A new file `name` (`O_CREAT | O_EXCL | O_NOFOLLOW`: nothing that is there is opened) with
    /// `bits` (less the umask, as a plain create).
    pub(crate) fn create(&self, name: &OsStr, bits: u32) -> io::Result<File> {
        let flags = OFlags::WRONLY
            | OFlags::CREATE
            | OFlags::EXCL
            | OFlags::NOFOLLOW
            | OFlags::CLOEXEC
            | OFlags::NOCTTY;
        Ok(File::from(rfs::openat(&self.fd, name, flags, mode(bits))?))
    }

    pub(crate) fn make_dir(&self, name: &OsStr, bits: u32) -> io::Result<()> {
        Ok(rfs::mkdirat(&self.fd, name, mode(bits))?)
    }

    /// Remove the entry `name` that is not a folder (a link itself, never its target).
    pub(crate) fn unlink(&self, name: &OsStr) -> io::Result<()> {
        Ok(rfs::unlinkat(&self.fd, name, AtFlags::empty())?)
    }

    /// Remove the empty folder `name`.
    pub(crate) fn remove_dir(&self, name: &OsStr) -> io::Result<()> {
        Ok(rfs::unlinkat(&self.fd, name, AtFlags::REMOVEDIR)?)
    }

    /// Rename `from` in this folder to `to` in `to_dir` (this one or another on the same file
    /// system); `to` is replaced (a link there too, unfollowed), and a link at `from` is moved as
    /// a link.
    pub(crate) fn rename(&self, from: &OsStr, to_dir: &Dir, to: &OsStr) -> io::Result<()> {
        Ok(rfs::renameat(&self.fd, from, &to_dir.fd, to)?)
    }

    /// The target of the link `name`, as written.
    pub(crate) fn read_link(&self, name: &OsStr) -> io::Result<PathBuf> {
        let target = rfs::readlinkat(&self.fd, name, Vec::new())?;
        Ok(PathBuf::from(OsString::from_vec(target.into_bytes())))
    }

    /// Make `name` a link to `target`.
    pub(crate) fn symlink(&self, target: &Path, name: &OsStr) -> io::Result<()> {
        Ok(rfs::symlinkat(target, &self.fd, name)?)
    }

    /// The names in this folder (`.` and `..` left out), one at a time.
    pub(crate) fn entry_iter(&self) -> io::Result<impl Iterator<Item = io::Result<OsString>>> {
        Ok(
            rfs::Dir::read_from(&self.fd)?.filter_map(|entry| match entry {
                Err(e) => Some(Err(io::Error::from(e))),
                Ok(entry) => {
                    let bytes = entry.file_name().to_bytes();
                    (bytes != b"." && bytes != b"..")
                        .then(|| Ok(OsStr::from_bytes(bytes).to_os_string()))
                }
            }),
        )
    }

    /// What `name` is and weighs, not following a link.
    pub(crate) fn meta(&self, name: &OsStr) -> io::Result<Meta> {
        Ok(meta_of(&rfs::statat(
            &self.fd,
            name,
            AtFlags::SYMLINK_NOFOLLOW,
        )?))
    }

    /// What this folder itself is and weighs.
    pub(crate) fn own_meta(&self) -> io::Result<Meta> {
        Ok(meta_of(&rfs::fstat(&self.fd)?))
    }

    /// This folder's permission bits.
    pub(crate) fn mode(&self) -> io::Result<u32> {
        Ok(rfs::fstat(&self.fd)?.st_mode & 0o7777)
    }

    pub(crate) fn set_mode(&self, bits: u32) -> io::Result<()> {
        Ok(rfs::fchmod(&self.fd, mode(bits))?)
    }

    /// Flush the whole file system the folder is on (`syncfs`).
    pub(crate) fn sync_file_system(&self) -> io::Result<()> {
        Ok(rfs::syncfs(&self.fd)?)
    }

    /// The size of the file system the folder is on, and what this user may still write there.
    pub(crate) fn space(&self) -> io::Result<Space> {
        let st = rfs::fstatvfs(&self.fd)?;
        Ok(Space {
            size: st.f_blocks.saturating_mul(st.f_frsize),
            free: st.f_bavail.saturating_mul(st.f_frsize),
            block: st.f_frsize,
        })
    }

    /// Flush the folder (a rename in it is durable after this).
    pub(crate) fn sync(&self) -> io::Result<()> {
        Ok(rfs::fsync(&self.fd)?)
    }
}

/// The permission bits of an open file.
pub(crate) fn file_mode(file: &File) -> io::Result<u32> {
    Ok(rfs::fstat(file)?.st_mode & 0o7777)
}

/// Set the permission bits of an open file (its owner may, whatever it was opened for).
pub(crate) fn set_file_mode(file: &File, bits: u32) -> io::Result<()> {
    Ok(rfs::fchmod(file, mode(bits))?)
}

/// [`crate::drop_cached`]: all of the file, to its end.
pub(crate) fn drop_cached(file: &File) -> io::Result<()> {
    Ok(rfs::fadvise(file, 0, None, rfs::Advice::DontNeed)?)
}

/// [`crate::share_bytes`]: `FICLONE`. A file system without reflinks (`EOPNOTSUPP`, ext4, tmpfs),
/// two file systems (`EXDEV`) or a pair it cannot share (`EINVAL`) is `false`.
pub(crate) fn share_bytes(from: &File, to: &File) -> io::Result<bool> {
    match rfs::ioctl_ficlone(to, from) {
        Ok(()) => Ok(true),
        Err(Errno::OPNOTSUPP | Errno::XDEV | Errno::INVAL) => Ok(false),
        Err(e) => Err(e.into()),
    }
}
