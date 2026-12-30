//! File access below a trusted folder that never follows a link (RUY-911): the one way a
//! service touches a folder that someone else controls (a profile's home, a sandboxed app's
//! data).
//!
//! A [`Dir`] is an open folder. Every path below it is walked one component at a time, each
//! folder opened from the one above with `openat(dirfd, name, O_NOFOLLOW | O_DIRECTORY |
//! O_CLOEXEC)`, and every call acts on one entry of an open folder (`openat`, `mkdirat`,
//! `unlinkat`, `renameat`). So a link at any component is refused ([`NotFollowed`]), and a folder
//! swapped for a link after it was opened cannot redirect anything: the handle still names the
//! folder that was opened.
//!
//! On it:
//! - [`Dir::read`] and [`Dir::open_file`]: a regular file only, opened `O_NONBLOCK` (a FIFO or a
//!   device planted there is refused at once), [`Dir::read`] with a size cap;
//! - [`Dir::write`]: atomic, a temporary file ([`temp_name`]) created `O_CREAT | O_EXCL |
//!   O_NOFOLLOW` 0600 in the parent folder, flushed, renamed over the file (`renameat`), the folder
//!   flushed; missing folders above it are made 0700;
//! - [`Dir::kind`] and [`Dir::entries`]: what an entry is, and what a folder holds (names and
//!   kinds), a link reported as a link;
//! - [`Dir::list`] and [`Dir::stat`]: the bounded read the walker ([`walk`]) is built on, a folder's
//!   names with a cap and a stop check, one entry's size, device and inode, a link not followed;
//! - [`Dir::from_fd`] (Linux): a folder handed over as an open file descriptor, and its
//!   descriptor handed on (`AsFd`);
//! - [`Dir::open_search`]: a trusted folder opened for search only (`O_PATH`), the walk's start
//!   where this user may search but not list;
//! - [`Dir::open_file_on_mount`]: [`Dir::open_file`] with every descriptor held to the folder's own
//!   mount by its unique mount id ([`OtherMount`]);
//! - [`Dir::open_entry_on_mount`] (Linux): the fd door's open (ADR-048 A10 point 1), the same, but the
//!   last name is opened whatever it is, for the caller's rule on the handle. No service uses
//!   `openat2` (`services/clippy.toml`): `RestrictSUIDSGID` answers it with ENOSYS;
//! - [`Dir::walk_on_mount`]: the walk alone, held to the folder's own mount in the same way;
//! - [`walk::walk`]: one bounded walk (depth, entries, wall clock, cancel; never over a link or a
//!   mount, hard links once) over a [`walk::ScanSource`], [`walk::DirSource`] being the one that
//!   reads below a [`Dir`] (RUY-1305);
//! - [`Dir::make_dirs`]: private folders (0700);
//! - [`Dir::remove`]: a tree removed entry by entry (`unlinkat`, `AT_REMOVEDIR` for a folder), each
//!   folder made 0700 before it is emptied so a read-only one does not stop it; a link is removed,
//!   never followed;
//! - [`Dir::remove_flat`]: a folder of files alone removed with no mode changed, on this folder's mount
//!   (a drive, whose files are another user's); one that holds a folder is left as it is;
//! - [`Dir::copy`]: a tree copied (folders and regular files with their modes, links made again as
//!   links with the same target, never followed; FIFOs, devices and sockets skipped), with a depth
//!   cap; a file's bytes are shared with a reflink (`FICLONE`) where the file system can, else
//!   copied (RUY-1019);
//! - [`Dir::rename`]: an entry moved to another folder of the same file system (`renameat`), a
//!   link as a link;
//! - [`Dir::set_mode`] and [`Dir::read_link`]: a folder's or file's mode set, a link's target
//!   read, neither through a link;
//! - [`Dir::copy_file`]: one regular file into a new one of another folder, by reflink where the file
//!   system can, else at most a number of bytes;
//! - [`Dir::sync`] and [`set_file_mode`]: a folder flushed after a create or a rename in it, an
//!   open file's mode set on its handle (the umask does not apply);
//! - [`drop_cached`]: the next read of a flushed file comes from the disk;
//! - [`Dir::sync_file_system`] and [`Dir::space`]: everything on the folder's file system flushed at
//!   once (many new files), its size and what is free;
//! - [`mountinfo`]: the one parser of the kernel's mount table;
//! - [`open_file`]: [`Dir::open_file`] for a file whose folder is itself trusted;
//! - [`write_atomic`]: [`Dir::write`] for a file whose folder is itself trusted.
//!
//! The Linux part is built on `rustix` (`linux.rs`). Off Linux (host builds and tests) the same API runs on plain
//! path calls that look at each entry first (`fallback.rs`): links are refused, but a race can win
//! there, modes are not set and links cannot be made.

use std::ffi::{OsStr, OsString};
use std::fmt;
use std::fs::{self, File};
use std::io::{self, Read as _, Write as _};
use std::path::{Component, Path, PathBuf};
use std::time::SystemTime;

pub mod mountinfo;
pub mod walk;
use walk::{list_capped, Listing, Meta};

#[cfg(not(target_os = "linux"))]
mod fallback;
#[cfg(target_os = "linux")]
mod linux;
#[cfg(not(target_os = "linux"))]
use fallback as imp;
#[cfg(target_os = "linux")]
use linux as imp;

/// What an entry is, read without following a link.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// A folder.
    Dir,
    /// A regular file.
    File,
    /// A symbolic link.
    Link,
    /// Anything else (a device, a FIFO, a socket).
    Other,
}

/// Which file a name held when it was read ([`Dir::read_identified`]): two reads of one name give
/// the same `FileId` exactly when the file was neither written nor replaced between them. Compared
/// only with another one, never with a clock, which can be set back or forward meanwhile.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FileId {
    /// The file's last change.
    pub modified: SystemTime,
    /// Its inode (on Windows its file index), another one after an atomic replace.
    pub inode: u64,
}

/// The number the file system knows the open file `file` by.
#[cfg(not(windows))]
fn inode(_file: &File, meta: &fs::Metadata) -> io::Result<u64> {
    Ok(walk::allocated(meta).2)
}

/// The number the file system knows the open file `file` by: the index NTFS gives each file.
#[cfg(windows)]
fn inode(file: &File, _meta: &fs::Metadata) -> io::Result<u64> {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::Storage::FileSystem::{
        GetFileInformationByHandle, BY_HANDLE_FILE_INFORMATION,
    };
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    // SAFETY: the handle is open for as long as `file` is borrowed, and `info` is a writable
    // struct of the type the call fills.
    if unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut info) } == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(u64::from(info.nFileIndexHigh) << 32 | u64::from(info.nFileIndexLow))
}

/// The file system a folder is on ([`Dir::space`]), in bytes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Space {
    pub size: u64,
    /// What this user may still write.
    pub free: u64,
    /// What it gives out at a time (the fragment size; FAT's, exFAT's and NTFS's cluster): a file takes
    /// a whole number of them.
    pub block: u64,
}

/// What an open of one entry found.
pub(crate) enum Found<T> {
    /// The folder or regular file asked for.
    It(T),
    /// A link: not followed.
    Link,
    /// Something else (a file where a folder belongs, a FIFO where a file belongs).
    Other,
}

/// The mode of every folder this crate makes.
pub const PRIVATE_DIR: u32 = 0o700;
/// The mode of every file [`Dir::write`] and [`write_atomic`] make.
pub const PRIVATE_FILE: u32 = 0o600;
/// The mode of a file other users must read, written by [`write_atomic_readable`] (a Flatpak
/// override: `flatpak run` reads it as the player).
pub const READABLE_FILE: u32 = 0o644;

/// The error of a call that met a link on its path: the link is not followed, and the caller
/// decides whether that is fatal.
#[derive(Debug)]
pub struct NotFollowed(pub String);

impl fmt::Display for NotFollowed {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} is a link; it is not followed", self.0)
    }
}

impl std::error::Error for NotFollowed {}

impl NotFollowed {
    /// The `io::Error` for `path`.
    pub fn error(path: &str) -> io::Error {
        io::Error::new(io::ErrorKind::InvalidInput, NotFollowed(path.to_string()))
    }

    /// True when `err` is a [`NotFollowed`].
    pub fn is(err: &io::Error) -> bool {
        err.get_ref()
            .is_some_and(|e| e.downcast_ref::<NotFollowed>().is_some())
    }
}

/// The error of an open below a [`Dir`] that met another mount ([`Dir::open_entry_on_mount`]):
/// `rel`, the names from the folder up to that point, is on mount `mount`, the folder on `root`.
/// Nothing on another mount is opened past that point.
#[derive(Debug)]
pub struct OtherMount {
    pub rel: PathBuf,
    pub mount: u64,
    pub root: u64,
}

impl fmt::Display for OtherMount {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "{} is on another mount (mount id {}, the folder's is {}); it is not crossed",
            self.rel.display(),
            self.mount,
            self.root
        )
    }
}

impl std::error::Error for OtherMount {}

impl OtherMount {
    /// The `io::Error` that carries it.
    pub fn error(self) -> io::Error {
        io::Error::new(io::ErrorKind::InvalidInput, self)
    }

    /// The [`OtherMount`] that `err` carries, if it is one.
    pub fn of(err: &io::Error) -> Option<&OtherMount> {
        err.get_ref().and_then(|e| e.downcast_ref::<OtherMount>())
    }
}

/// `mount`, which `rel` is on, is `root`, the mount of the folder it was reached from.
#[cfg(target_os = "linux")]
fn same_mount(rel: &Path, mount: u64, root: u64) -> io::Result<()> {
    if mount == root {
        return Ok(());
    }
    let rel = rel.to_path_buf();
    Err(OtherMount { rel, mount, root }.error())
}

/// The error of a path where a folder should be but something else is.
pub fn not_a_folder(path: &str) -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidInput,
        format!("{path} is not a folder"),
    )
}

/// The error of a copy whose tree is deeper than `max` folders.
pub fn too_deep(path: &str, max: usize) -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidInput,
        format!("{path} is more than {max} folders deep"),
    )
}

fn refuse(path: &Path, what: &str) -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidInput,
        format!("{}: {what}", path.display()),
    )
}

/// The longest file name, in bytes (Linux's `NAME_MAX`).
pub const MAX_FILE_NAME: usize = 255;

/// The text of the file at `path` (a regular file, never through a link, at most `limit` bytes): a
/// catalogue the image ships. The error names the file.
pub fn read_text(path: &Path, limit: u64) -> Result<String, String> {
    let shown = path.display();
    let (Some(dir), Some(name)) = (path.parent(), path.file_name()) else {
        return Err(format!("{shown}: not a file path"));
    };
    let bytes = Dir::open(dir)
        .and_then(|d| d.read(Path::new(name), limit))
        .map_err(|e| format!("{shown}: {e}"))?;
    String::from_utf8(bytes).map_err(|_| format!("{shown}: not UTF-8"))
}

/// A plain file name that someone else gave (a volume file, a ROM member): not empty, at most
/// [`MAX_FILE_NAME`] bytes, no `/` or `\`, no NUL or other control character, and not starting
/// with `.` (so never `.` or `..`, and nothing hidden). The one rule (RUY-1153).
pub fn valid_file_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= MAX_FILE_NAME
        && !name.starts_with('.')
        && !name.contains(['/', '\\'])
        && !name.chars().any(char::is_control)
}

/// After a file's name in the name of its temporary file.
pub const TMP_SUFFIX: &str = ".tmp";

/// The temporary file [`Dir::write`] uses for `name`: `<name>.tmp`, next to it.
pub fn temp_name(name: &OsStr) -> OsString {
    let mut tmp = name.to_os_string();
    tmp.push(TMP_SUFFIX);
    tmp
}

/// The names of `rel`, each a plain name (no root, `.` or `..`).
fn names(rel: &Path) -> io::Result<Vec<&OsStr>> {
    rel.components()
        .map(|c| match c {
            Component::Normal(name) => Ok(name),
            _ => Err(refuse(rel, "not a plain relative path")),
        })
        .collect()
}

/// The names of `rel` for [`Dir::open_entry_on_mount`], read from its bytes: [`Path::components`]
/// drops a `.` and an empty name in the middle without a word, so this refuses `..`, `.`, an
/// empty name (`a//b`, a trailing `/`), an absolute path and an empty `rel` before anything is
/// opened.
#[cfg(target_os = "linux")]
fn plain_names(rel: &Path) -> io::Result<Vec<&OsStr>> {
    use std::os::unix::ffi::OsStrExt as _;
    let names: Vec<&OsStr> = rel
        .as_os_str()
        .as_bytes()
        .split(|b| *b == b'/')
        .map(OsStr::from_bytes)
        .collect();
    if names
        .iter()
        .any(|n| n.is_empty() || *n == OsStr::new(".") || *n == OsStr::new(".."))
    {
        return Err(refuse(rel, "not a path of plain names"));
    }
    Ok(names)
}

/// Whether this kernel reports unique mount ids (`STATX_MNT_ID_UNIQUE`, Linux 6.8): without them
/// [`Dir::open_entry_on_mount`] refuses every open (`Unsupported`).
#[cfg(target_os = "linux")]
pub fn unique_mount_ids() -> bool {
    imp::Dir::open(Path::new("/"))
        .and_then(|root| root.mount_id())
        .is_ok()
}

/// The folder's descriptor (Linux), for a caller that hands it on (`SCM_RIGHTS`) or asks the
/// kernel about the folder itself (`statx`, `fstatfs`); ruya-gamedata's import (RUY-1384).
#[cfg(target_os = "linux")]
impl std::os::fd::AsFd for Dir {
    fn as_fd(&self) -> std::os::fd::BorrowedFd<'_> {
        self.inner.as_fd()
    }
}

/// Every name in a folder (a folder this crate empties or copies is read whole; [`Dir::list`] is
/// the bounded read).
fn all_names(inner: &imp::Dir) -> io::Result<Vec<OsString>> {
    inner.entry_iter()?.collect()
}

/// The error of an open of a file that found something else there (a FIFO, a device, a folder).
fn not_regular(shown: &dyn fmt::Display) -> io::Error {
    let what = format!("{shown} is not a regular file");
    io::Error::new(io::ErrorKind::InvalidInput, what)
}

fn ignore_missing(r: io::Result<()>) -> io::Result<()> {
    match r {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        r => r,
    }
}

/// An open folder; every path given to it is below it, walked without following a link.
#[derive(Debug)]
pub struct Dir {
    inner: imp::Dir,
    /// For messages only: never opened again.
    path: PathBuf,
}

impl Dir {
    /// Open the trusted folder `path` (a link in `path` itself is followed: the base is the
    /// caller's to trust; everything below it is not).
    pub fn open(path: &Path) -> io::Result<Dir> {
        Ok(Dir {
            inner: imp::Dir::open(path)?,
            path: path.to_path_buf(),
        })
    }

    /// Open the trusted folder `path` for search only (Linux `O_PATH`, RUY-1384): a folder this
    /// user may search but not list (an ACL entry `--x`, as ruya-gamedata's on
    /// `/run/media/ruya-shell`) is still the folder the names below it are walked from
    /// ([`Self::walk`]); listing or reading it fails. Off Linux the same as [`Self::open`].
    pub fn open_search(path: &Path) -> io::Result<Dir> {
        Ok(Dir {
            inner: imp::Dir::open_search(path)?,
            path: path.to_path_buf(),
        })
    }

    /// The folder an open file descriptor names (a `Dir` the caller was handed, e.g. a volume's
    /// root over D-Bus). It is taken over: closed with the `Dir`, and also when refused. A
    /// descriptor that is not a folder (a file, a pipe, a socket, a link opened with `O_PATH`)
    /// is refused with [`not_a_folder`]. [`Self::path`] is `/proc/self/fd/<n>` for the number
    /// the descriptor has now, for messages only: it is never opened.
    #[cfg(target_os = "linux")]
    pub fn from_fd(fd: std::os::fd::OwnedFd) -> io::Result<Dir> {
        use std::os::fd::AsRawFd as _;
        let path = PathBuf::from(format!("/proc/self/fd/{}", fd.as_raw_fd()));
        Ok(Dir {
            inner: imp::Dir::from_fd(fd, &path)?,
            path,
        })
    }

    /// The unique id of the mount this folder is on (`STATX_MNT_ID_UNIQUE`), which no later mount
    /// gets again: a drive that was unplugged, or unmounted and mounted again, has another one
    /// whatever its name and device are. `Unsupported` before Linux 6.8, never a guess.
    #[cfg(target_os = "linux")]
    pub fn unique_mount_id(&self) -> io::Result<u64> {
        self.inner.mount_id()
    }

    /// The path this folder was reached by (for messages).
    pub fn path(&self) -> &Path {
        &self.path
    }

    fn try_clone(&self) -> io::Result<Dir> {
        Ok(Dir {
            inner: self.inner.try_clone()?,
            path: self.path.clone(),
        })
    }

    fn shown(&self, name: &OsStr) -> String {
        self.path.join(name).display().to_string()
    }

    /// The folder `name` in this one: a link is [`NotFollowed`], a file not a folder.
    fn child(&self, name: &OsStr) -> io::Result<Dir> {
        match self.inner.open_dir(name)? {
            Found::It(inner) => Ok(Dir {
                inner,
                path: self.path.join(name),
            }),
            Found::Link => Err(NotFollowed::error(&self.shown(name))),
            Found::Other => Err(not_a_folder(&self.shown(name))),
        }
    }

    fn walk_names(&self, names: &[&OsStr]) -> io::Result<Dir> {
        self.walk_names_with(names, &mut |_| Ok(()))
    }

    /// The one walk: each folder of `names` opened from the one above ([`Self::child`]), `step`
    /// asked about each as soon as it is open (its error ends the walk).
    fn walk_names_with(
        &self,
        names: &[&OsStr],
        step: &mut dyn FnMut(&Dir) -> io::Result<()>,
    ) -> io::Result<Dir> {
        let mut cur = self.try_clone()?;
        for name in names {
            cur = cur.child(name)?;
            step(&cur)?;
        }
        Ok(cur)
    }

    /// The folder `rel` below this one (`NotFound` when a part is missing).
    pub fn walk(&self, rel: &Path) -> io::Result<Dir> {
        self.walk_names(&names(rel)?)
    }

    /// [`Self::walk`], every folder on this folder's mount by its unique mount id: else
    /// [`OtherMount`], and `Unsupported` on a kernel without such ids. Off Linux [`Self::walk`].
    pub fn walk_on_mount(&self, rel: &Path) -> io::Result<Dir> {
        #[cfg(target_os = "linux")]
        return self.walk_names_on_mount(&names(rel)?, &mut |_| {});
        #[cfg(not(target_os = "linux"))]
        self.walk(rel)
    }

    /// The walk of [`Self::walk_on_mount`], `between` told the names walked so far after each
    /// folder passed.
    #[cfg(target_os = "linux")]
    fn walk_names_on_mount(
        &self,
        names: &[&OsStr],
        between: &mut dyn FnMut(&Path),
    ) -> io::Result<Dir> {
        let root = self.inner.mount_id()?;
        self.walk_names_with(names, &mut |dir| {
            between(self.on_mount(dir, root)?);
            Ok(())
        })
    }

    /// `dir`, reached from this folder, is on the mount `root`: its names below this folder.
    #[cfg(target_os = "linux")]
    fn on_mount<'a>(&self, dir: &'a Dir, root: u64) -> io::Result<&'a Path> {
        let at = dir.path.strip_prefix(&self.path).unwrap_or(&dir.path);
        same_mount(at, dir.inner.mount_id()?, root)?;
        Ok(at)
    }

    fn make_names(&self, names: &[&OsStr]) -> io::Result<Dir> {
        self.make_names_with(names, &mut |_| Ok(()))
    }

    /// [`Self::walk_names_with`], a missing folder made: `step` is asked about each folder before
    /// anything is made in it.
    fn make_names_with(
        &self,
        names: &[&OsStr],
        step: &mut dyn FnMut(&Dir) -> io::Result<()>,
    ) -> io::Result<Dir> {
        let mut cur = self.try_clone()?;
        for name in names {
            cur = match cur.child(name) {
                Err(e) if e.kind() == io::ErrorKind::NotFound => {
                    match cur.inner.make_dir(name, PRIVATE_DIR) {
                        // Made by someone else in between: `child` checks it is a folder.
                        Err(e) if e.kind() != io::ErrorKind::AlreadyExists => return Err(e),
                        _ => cur.child(name)?,
                    }
                }
                r => r?,
            };
            step(&cur)?;
        }
        Ok(cur)
    }

    /// Make the folders of `rel` below this one that are missing (0700); the last one, open.
    pub fn make_dirs(&self, rel: &Path) -> io::Result<Dir> {
        self.make_names(&names(rel)?)
    }

    /// [`Self::make_dirs`], every folder on this folder's mount as in [`Self::walk_on_mount`]:
    /// nothing is made in a folder that is another mount. Off Linux [`Self::make_dirs`].
    pub fn make_dirs_on_mount(&self, rel: &Path) -> io::Result<Dir> {
        #[cfg(target_os = "linux")]
        {
            let root = self.inner.mount_id()?;
            self.make_names_with(&names(rel)?, &mut |dir| {
                self.on_mount(dir, root).map(|_| ())
            })
        }
        #[cfg(not(target_os = "linux"))]
        self.make_dirs(rel)
    }

    /// The folder above `rel`'s last name (made when `make`), and that name.
    fn parent_of<'a>(&self, rel: &'a Path, make: bool) -> io::Result<(Dir, &'a OsStr)> {
        let names = names(rel)?;
        let Some((last, parents)) = names.split_last() else {
            return Err(refuse(rel, "names nothing below the folder"));
        };
        let parent = if make {
            self.make_names(parents)?
        } else {
            self.walk_names(parents)?
        };
        Ok((parent, last))
    }

    /// What `rel` is (a link at its end is [`Kind::Link`], not followed); `None` when nothing is
    /// there or a folder above it is missing. A link among the folders above it is
    /// [`NotFollowed`]. An empty `rel` is this folder: [`Kind::Dir`].
    pub fn kind(&self, rel: &Path) -> io::Result<Option<Kind>> {
        let names = names(rel)?;
        let Some((last, parents)) = names.split_last() else {
            return Ok(Some(Kind::Dir));
        };
        match self.walk_names(parents) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(e),
            Ok(dir) => dir.inner.kind(last),
        }
    }

    /// The names and kinds of what is in the folder `rel` (this folder when `rel` is empty), in
    /// no order; a link is [`Kind::Link`], never followed. A link among the folders of `rel` is
    /// [`NotFollowed`], `NotFound` when it is missing. An entry removed while listing is left out.
    pub fn entries(&self, rel: &Path) -> io::Result<Vec<(OsString, Kind)>> {
        let dir = self.walk(rel)?;
        let mut out = Vec::new();
        for name in all_names(&dir.inner)? {
            if let Some(kind) = dir.inner.kind(&name)? {
                out.push((name, kind));
            }
        }
        Ok(out)
    }

    /// The names in the folder `rel` (this folder when `rel` is empty), at most `max` of them
    /// and never the whole folder read first: `stop` is asked every [`walk::CHECK_EVERY`]
    /// entries and the listing ends, `truncated`, when it says so or the cap is reached. A name
    /// that is not UTF-8 is counted in `skipped`, not returned. A link among the folders of
    /// `rel` is [`NotFollowed`], `NotFound` when it is missing.
    pub fn list(&self, rel: &Path, max: usize, stop: &dyn Fn() -> bool) -> io::Result<Listing> {
        let dir = self.walk(rel)?;
        Ok(list_capped(dir.inner.entry_iter()?, max, stop))
    }

    /// What `rel` is and weighs (an empty `rel` is this folder), a link at its end described and
    /// not followed: kind, allocated bytes, device, inode, number of links. A link among the
    /// folders above it is [`NotFollowed`]; `NotFound` when nothing is there. Off Linux there are
    /// no blocks or inodes (the apparent size, device and inode 0).
    pub fn stat(&self, rel: &Path) -> io::Result<Meta> {
        let names = names(rel)?;
        match names.split_last() {
            None => self.inner.own_meta(),
            Some((last, parents)) => self.walk_names(parents)?.inner.meta(last),
        }
    }

    /// Open the regular file `rel` for reading. A link at any step is [`NotFollowed`]; a FIFO, a
    /// device or a folder is refused without blocking; `NotFound` when nothing is there.
    pub fn open_file(&self, rel: &Path) -> io::Result<File> {
        let (dir, name) = self.parent_of(rel, false)?;
        dir.open_name(name)
    }

    /// Open the regular file `rel` for reading without leaving this folder's mount:
    /// [`Self::open_entry_on_mount`], and anything that is no regular file is refused on the handle,
    /// without blocking. Off Linux [`Self::open_file`].
    pub fn open_file_on_mount(&self, rel: &Path) -> io::Result<File> {
        #[cfg(target_os = "linux")]
        {
            let file = self.open_entry_on_mount(rel)?;
            if !file.metadata()?.is_file() {
                return Err(not_regular(&self.path.join(rel).display()));
            }
            Ok(file)
        }
        #[cfg(not(target_os = "linux"))]
        self.open_file(rel)
    }

    /// Open `rel` for reading without leaving this folder's mount (ADR-048 A10 point 1, the fd
    /// door's one open; no `openat2`, which `RestrictSUIDSGID` answers with ENOSYS). `rel` is
    /// plain names only: `..`, `.`, an empty name and an absolute path are refused before any
    /// open. Each folder is opened from the one above (`O_RDONLY | O_DIRECTORY | O_NOFOLLOW |
    /// O_CLOEXEC`), the last name with `O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY |
    /// O_CLOEXEC`, and every descriptor so opened, the last one's included, must be on this
    /// folder's mount by its unique mount id: else [`OtherMount`] (a bind of another folder of
    /// the same file system included), and a kernel without unique mount ids is `Unsupported`. A
    /// link anywhere is [`NotFollowed`]; a file where a folder belongs is [`not_a_folder`].
    /// Whatever the last name is (a FIFO, a device, a folder) is opened and returned without
    /// blocking: what may leave is the caller's rule, run on the handle; a caller that only reads
    /// files uses [`Self::open_file_on_mount`]. A hard link is not refused (it is a file on this
    /// mount; its owner and mode are the caller's to judge).
    #[cfg(target_os = "linux")]
    pub fn open_entry_on_mount(&self, rel: &Path) -> io::Result<File> {
        self.open_on_mount(rel, &mut |_| {})
    }

    /// [`Self::open_entry_on_mount`], `between` told the names walked so far after each folder
    /// passed (the tests swap a folder there).
    #[cfg(target_os = "linux")]
    fn open_on_mount(&self, rel: &Path, between: &mut dyn FnMut(&Path)) -> io::Result<File> {
        let names = plain_names(rel)?;
        let Some((last, parents)) = names.split_last() else {
            return Err(refuse(rel, "names nothing below the folder"));
        };
        let dir = self.walk_names_on_mount(parents, between)?;
        let Some(file) = dir.inner.open_entry(last)? else {
            return Err(NotFollowed::error(&dir.shown(last)));
        };
        same_mount(rel, imp::mount_id(&file)?, self.inner.mount_id()?)?;
        Ok(file)
    }

    /// The kind is read first, so a FIFO or a device is not even opened; the open itself refuses
    /// a link (`O_NOFOLLOW`) and the kind is checked again on the handle.
    fn open_name(&self, name: &OsStr) -> io::Result<File> {
        let found = match self.inner.kind(name)? {
            None => return Err(io::ErrorKind::NotFound.into()),
            Some(Kind::File) => self.inner.open_read(name)?,
            Some(Kind::Link) => Found::Link,
            Some(_) => Found::Other,
        };
        match found {
            Found::It(file) => Ok(file),
            Found::Link => Err(NotFollowed::error(&self.shown(name))),
            Found::Other => Err(not_regular(&self.shown(name))),
        }
    }

    /// The bytes of the regular file `rel` ([`Self::open_file`]); a file bigger than `limit`
    /// bytes is an error (`InvalidData`).
    pub fn read(&self, rel: &Path, limit: u64) -> io::Result<Vec<u8>> {
        self.read_open(self.open_file(rel)?, rel, limit)
    }

    /// [`Self::read`], and which file that was, from the handle the bytes were read from
    /// (`fstat`), so it is the file read even when a name was swapped meanwhile (app-run's reads of
    /// a `.play` launcher's status file, ADR-060).
    pub fn read_identified(&self, rel: &Path, limit: u64) -> io::Result<(Vec<u8>, FileId)> {
        let file = self.open_file(rel)?;
        let meta = file.metadata()?;
        let id = FileId {
            modified: meta.modified()?,
            inode: inode(&file, &meta)?,
        };
        Ok((self.read_open(file, rel, limit)?, id))
    }

    /// The bytes of the open file `file` (`rel` below this folder, for the message); bigger than
    /// `limit` bytes is an error (`InvalidData`).
    fn read_open(&self, file: File, rel: &Path, limit: u64) -> io::Result<Vec<u8>> {
        let mut bytes = Vec::new();
        file.take(limit.saturating_add(1)).read_to_end(&mut bytes)?;
        if bytes.len() as u64 > limit {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                format!(
                    "{} is bigger than {limit} bytes",
                    self.path.join(rel).display()
                ),
            ));
        }
        Ok(bytes)
    }

    /// Write `data` to `rel` atomically (a reader sees the old file or all of the new one): the
    /// folders above it are made when missing (0700), a stale [`temp_name`] is removed without
    /// following it, the new one is created exclusively 0600, flushed and renamed over `rel`
    /// (a link there is replaced, not followed), then the folder is flushed.
    pub fn write(&self, rel: &Path, data: &[u8]) -> io::Result<()> {
        let (dir, name) = self.parent_of(rel, true)?;
        dir.write_name(name, data, PRIVATE_FILE, false)
    }

    /// [`Self::write`] of a file that ends with exactly the permission bits `mode`, whatever the
    /// process umask (set on the descriptor, before the file has its name): for a file another
    /// user reads through the folder's group, written by a service whose `UMask=` is 0077.
    pub fn write_with_mode(&self, rel: &Path, data: &[u8], mode: u32) -> io::Result<()> {
        let (dir, name) = self.parent_of(rel, true)?;
        dir.write_name(name, data, mode, true)
    }

    /// Create the regular file `name` in this folder and open it for writing, for a writer that
    /// streams a file it names itself (the ROM import helper's staging, RUY-1309): one plain name
    /// (no folder, `.` or `..`), created exclusively (`O_CREAT | O_EXCL | O_NOFOLLOW`) with `mode`
    /// (the process umask still applies; ignored off Linux). Anything already there, a link
    /// included, is `AlreadyExists` and is left as it is.
    pub fn create_new(&self, name: &str, mode: u32) -> io::Result<File> {
        match names(Path::new(name))?.as_slice() {
            [only] => self.inner.create(only, mode),
            _ => Err(refuse(Path::new(name), "is not one plain name")),
        }
    }

    /// `mode` is the temporary file's, kept by the rename; the process umask applies unless the
    /// mode is to be `exact`.
    fn write_name(&self, name: &OsStr, data: &[u8], mode: u32, exact: bool) -> io::Result<()> {
        let tmp = temp_name(name);
        match self.inner.kind(&tmp)? {
            Some(Kind::Dir) => return Err(refuse(&self.path.join(&tmp), "is a folder")),
            Some(_) => ignore_missing(self.inner.unlink(&tmp))?,
            None => {}
        }
        self.write_temp(&tmp, mode, |f| {
            if exact {
                imp::set_file_mode(f, mode)?;
            }
            f.write_all(data)
        })?;
        self.inner
            .rename(&tmp, &self.inner, name)
            .inspect_err(|_| {
                let _ = self.inner.unlink(&tmp);
            })?;
        self.inner.sync()
    }

    /// A new file `tmp`, filled and flushed; one that cannot be (a full disk) is removed.
    fn write_temp(
        &self,
        tmp: &OsStr,
        mode: u32,
        fill: impl FnOnce(&mut File) -> io::Result<()>,
    ) -> io::Result<()> {
        let mut f = self.inner.create(tmp, mode)?;
        let filled = fill(&mut f).and_then(|()| f.sync_all());
        drop(f);
        filled.inspect_err(|_| {
            let _ = self.inner.unlink(tmp);
        })
    }

    /// Remove `rel` and everything in it; a link is removed, never followed. Nothing there (or a
    /// folder above it missing) is not an error. A folder the owner closed to itself (any mode)
    /// is opened up first; one deeper than `max_depth` folders (counted as in [`Self::copy`]) is
    /// refused ([`too_deep`]) with what was emptied before it already gone.
    pub fn remove(&self, rel: &Path, max_depth: usize) -> io::Result<()> {
        let (dir, name) = match self.parent_of(rel, false) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(()),
            r => r?,
        };
        dir.remove_name(name, 0, max_depth)
    }

    /// `depth` is the level of `name` (0 for the root of the removal), checked before it is opened.
    fn remove_name(&self, name: &OsStr, depth: usize, max: usize) -> io::Result<()> {
        if depth > max {
            return Err(too_deep(&self.shown(name), max));
        }
        match self.inner.kind(name)? {
            None => Ok(()),
            Some(Kind::Dir) => match self.inner.open_dir_for_removal(name) {
                Ok(Found::It(inner)) => {
                    let sub = Dir {
                        inner,
                        path: self.path.join(name),
                    };
                    // Writable before it is emptied: a read-only folder (a template's, a save's)
                    // would stop the removal otherwise.
                    sub.inner.set_mode(PRIVATE_DIR)?;
                    for entry in all_names(&sub.inner)? {
                        sub.remove_name(&entry, depth + 1, max)?;
                    }
                    ignore_missing(self.inner.remove_dir(name))
                }
                // Swapped for a link or a file since it was looked at: removed as that.
                Ok(_) => ignore_missing(self.inner.unlink(name)),
                Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
                Err(e) => Err(e),
            },
            Some(_) => ignore_missing(self.inner.unlink(name)),
        }
    }

    /// Remove the folder `name` in this one and the files in it, with no mode changed (only an owner
    /// may, and the files of a drive are another user's). Refused with nothing removed when it is no
    /// folder, is another mount, holds a folder or holds more than `max` names ([`Self::is_flat`]). A
    /// link in it is removed, never followed. Nothing there is not an error.
    pub fn remove_flat(&self, name: &str, max: usize) -> io::Result<()> {
        let Some((sub, held)) = self.flat(name, max)? else {
            return Ok(());
        };
        for entry in held {
            ignore_missing(sub.inner.unlink(&entry))?;
        }
        ignore_missing(self.inner.remove_dir(OsStr::new(name)))
    }

    /// Whether the folder `name` in this one is there; an error when [`Self::remove_flat`] would
    /// refuse it.
    pub fn is_flat(&self, name: &str, max: usize) -> io::Result<bool> {
        Ok(self.flat(name, max)?.is_some())
    }

    /// The folder `name` in this one, on this folder's mount, and the at most `max` names in it, of
    /// which none is a folder.
    fn flat(&self, name: &str, max: usize) -> io::Result<Option<(Dir, Vec<OsString>)>> {
        if names(Path::new(name))?.len() != 1 {
            return Err(refuse(Path::new(name), "is not one plain name"));
        }
        let sub = match self.walk_on_mount(Path::new(name)) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            sub => sub?,
        };
        let held: Vec<OsString> = sub
            .inner
            .entry_iter()?
            .take(max.saturating_add(1))
            .collect::<io::Result<_>>()?;
        if held.len() > max {
            return Err(refuse(&sub.path, "holds too many names"));
        }
        for entry in &held {
            if sub.inner.kind(entry)? == Some(Kind::Dir) {
                return Err(refuse(&sub.path, "holds a folder"));
            }
        }
        Ok(Some((sub, held)))
    }

    /// Copy `rel` (a file, a folder with everything in it, or a link; this folder itself when
    /// `rel` is empty) to `to_rel` below `to`, replacing what is there; the folders above `to_rel`
    /// are made when missing. Inside the tree folders and regular files keep their modes (a
    /// folder is 0700 while it fills), links are made again with the same target and never
    /// followed, FIFOs, devices and sockets are skipped. A link among the folders of either path
    /// is [`NotFollowed`]; a tree deeper than `max_depth` folders is refused ([`too_deep`]).
    /// `Ok(false)` when nothing is at `rel`.
    pub fn copy(&self, rel: &Path, to: &Dir, to_rel: &Path, max_depth: usize) -> io::Result<bool> {
        let names = names(rel)?;
        let Some((last, parents)) = names.split_last() else {
            let (dst, dst_name) = to.parent_of(to_rel, true)?;
            self.copy_dir_into(&dst, dst_name, 0, max_depth)?;
            return Ok(true);
        };
        let src = match self.walk_names(parents) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(false),
            r => r?,
        };
        if src.inner.kind(last)?.is_none() {
            return Ok(false);
        }
        let (dst, dst_name) = to.parent_of(to_rel, true)?;
        src.copy_name(last, &dst, dst_name, 0, max_depth)?;
        Ok(true)
    }

    fn copy_name(
        &self,
        name: &OsStr,
        dst: &Dir,
        dst_name: &OsStr,
        depth: usize,
        max: usize,
    ) -> io::Result<()> {
        if depth > max {
            return Err(too_deep(&self.shown(name), max));
        }
        match self.inner.kind(name)? {
            None => Err(io::Error::new(
                io::ErrorKind::NotFound,
                format!("{} went away during the copy", self.shown(name)),
            )),
            Some(Kind::Link) => {
                let target = self.inner.read_link(name)?;
                dst.remove_name(dst_name, 0, max)?;
                dst.inner.symlink(&target, dst_name)
            }
            Some(Kind::Dir) => self.child(name)?.copy_dir_into(dst, dst_name, depth, max),
            Some(Kind::File) => {
                let from = self.open_name(name)?;
                let mode = imp::file_mode(&from)? & 0o777;
                dst.remove_name(dst_name, 0, max)?;
                fill(&from, &dst.inner.create(dst_name, mode)?, u64::MAX)
            }
            Some(Kind::Other) => Ok(()),
        }
    }

    /// Copy the regular file `rel` ([`Self::open_file`]: never through a link) to a new file `to_rel`
    /// below `to`, 0600, whose folders are made when missing (0700); something already there is
    /// `AlreadyExists`. The bytes are shared where the file system can ([`share_bytes`]: all of them
    /// as they are at one moment, whatever their number), else copied, and more than `limit` of
    /// them are `InvalidData`; what was made then stays, the caller's to remove. Nothing is
    /// flushed. The answer is the source's permission bits, read from its handle.
    pub fn copy_file(&self, rel: &Path, to: &Dir, to_rel: &Path, limit: u64) -> io::Result<u32> {
        let from = self.open_file(rel)?;
        let mode = imp::file_mode(&from)? & 0o777;
        let (dst, dst_name) = to.parent_of(to_rel, true)?;
        fill(&from, &dst.inner.create(dst_name, PRIVATE_FILE)?, limit)?;
        Ok(mode)
    }

    /// This folder's content into `dst/dst_name` (a folder there is kept, anything else replaced).
    /// `depth` is this folder's level, already checked by [`Self::copy_name`] (0 for the root).
    fn copy_dir_into(
        &self,
        dst: &Dir,
        dst_name: &OsStr,
        depth: usize,
        max: usize,
    ) -> io::Result<()> {
        if dst.inner.kind(dst_name)? != Some(Kind::Dir) {
            dst.remove_name(dst_name, 0, max)?;
            dst.inner.make_dir(dst_name, PRIVATE_DIR)?;
        }
        let to = dst.child(dst_name)?;
        // Writable while it fills; the source's mode (a read-only folder too) once it is full.
        to.inner.set_mode(PRIVATE_DIR)?;
        for entry in all_names(&self.inner)? {
            self.copy_name(&entry, &to, &entry, depth + 1, max)?;
        }
        to.inner.set_mode(self.inner.mode()?)
    }

    /// Move `rel` (a file, a folder with everything in it, or a link, moved as the link) to
    /// `to_rel` below `to`, which must be on the same file system (`renameat`: nothing is
    /// copied). The folders above `to_rel` are made when missing (0700); a file or a link at
    /// `to_rel` is replaced, never followed, an empty folder by a folder only. A link among the
    /// folders of either path is [`NotFollowed`]; `NotFound` when nothing is at `rel`.
    pub fn rename(&self, rel: &Path, to: &Dir, to_rel: &Path) -> io::Result<()> {
        let (src, name) = self.parent_of(rel, false)?;
        if src.inner.kind(name)?.is_none() {
            return Err(io::Error::new(
                io::ErrorKind::NotFound,
                format!("{} is not there", src.shown(name)),
            ));
        }
        let (dst, dst_name) = to.parent_of(to_rel, true)?;
        src.inner.rename(name, &dst.inner, dst_name)
    }

    /// Set the permission bits of the folder or regular file `rel` (an empty `rel` is this
    /// folder). A link at its end or among its folders is [`NotFollowed`]; a folder its owner
    /// closed to itself is opened up first, as [`Self::remove`] does. Nothing off Linux.
    pub fn set_mode(&self, rel: &Path, mode: u32) -> io::Result<()> {
        let names = names(rel)?;
        let Some((last, parents)) = names.split_last() else {
            return self.inner.set_mode(mode);
        };
        let dir = self.walk_names(parents)?;
        match dir.inner.kind(last)? {
            None => Err(io::ErrorKind::NotFound.into()),
            Some(Kind::Dir) => match dir.inner.open_dir_for_removal(last)? {
                Found::It(inner) => inner.set_mode(mode),
                Found::Link => Err(NotFollowed::error(&dir.shown(last))),
                Found::Other => Err(not_a_folder(&dir.shown(last))),
            },
            Some(_) => imp::set_file_mode(&dir.open_name(last)?, mode),
        }
    }

    /// Flush this folder (`fsync` of its handle): after a [`Self::create_new`] or a
    /// [`Self::rename`] in it, its entries survive a power cut (ROM sets, RUY-1310). [`Self::write`]
    /// flushes its own folder.
    pub fn sync(&self) -> io::Result<()> {
        self.inner.sync()
    }

    /// Flush everything on the file system this folder is on (`syncfs`): cheaper than an `fsync` of
    /// each after many new files (a version of a game's data, RUY-2207). On FAT and exFAT the last writes
    /// may still be in the drive's own write cache after it; a [`Self::sync`] of any folder there empties
    /// that too (RUY-2237). Nothing off Linux.
    pub fn sync_file_system(&self) -> io::Result<()> {
        self.inner.sync_file_system()
    }

    /// The size of the file system this folder is on and what is free there for this user
    /// (`fstatvfs`). Off Linux there is none: an error (`Unsupported`), never a guess.
    pub fn space(&self) -> io::Result<Space> {
        self.inner.space()
    }

    /// The target of the link `rel`, as written (never followed). A link among its folders is
    /// [`NotFollowed`]; something that is not a link is refused.
    pub fn read_link(&self, rel: &Path) -> io::Result<PathBuf> {
        let (dir, name) = self.parent_of(rel, false)?;
        match dir.inner.kind(name)? {
            None => Err(io::ErrorKind::NotFound.into()),
            Some(Kind::Link) => dir.inner.read_link(name),
            Some(_) => Err(refuse(&dir.path.join(name), "is not a link")),
        }
    }

    /// Make `rel` a link to `target` (the folders above it made when missing, whatever is at
    /// `rel` removed first, not followed, with the depth cap of [`Self::remove`]).
    pub fn symlink(&self, target: &Path, rel: &Path, max_depth: usize) -> io::Result<()> {
        let (dir, name) = self.parent_of(rel, true)?;
        dir.remove_name(name, 0, max_depth)?;
        dir.inner.symlink(target, name)
    }
}

/// Open the regular file `path` for reading ([`Dir::open_file`]) when the caller has only a path:
/// the folder above it is the caller's to trust, a link as the file itself is [`NotFollowed`].
pub fn open_file(path: &Path) -> io::Result<File> {
    let Some(name) = path.file_name() else {
        return Err(refuse(path, "names no file"));
    };
    let folder = match path.parent() {
        Some(p) if !p.as_os_str().is_empty() => p,
        _ => Path::new("."),
    };
    Dir::open(folder)?.open_name(name)
}

/// Set the permission bits of an open file (`fchmod` of its handle, so the umask does not apply
/// and no path is looked at again): a file made with [`Dir::create_new`] that others must read
/// (the ROM collection's 0644 members, RUY-1310). Nothing off Linux, as [`Dir::set_mode`].
pub fn set_file_mode(file: &File, mode: u32) -> io::Result<()> {
    imp::set_file_mode(file, mode)
}

/// Forget what the kernel keeps in memory of the open file `file`, so that the next read of it is the
/// disk's (`POSIX_FADV_DONTNEED`). Only what was flushed is forgotten (`File::sync_all` first), and a file
/// system in user space may still answer from a cache of its own. Nothing off Linux.
pub fn drop_cached(file: &File) -> io::Result<()> {
    imp::drop_cached(file)
}

/// Give the new, empty `to` all of `from`'s bytes as they are at this moment, without writing them:
/// a reflink (btrfs, XFS). Each file keeps its own inode, and a later write to one, through a
/// handle opened before too, never changes the other. `false`, and `to` still empty, where the
/// file system cannot (the caller then copies); any other error is the caller's.
pub fn share_bytes(from: &File, to: &File) -> io::Result<bool> {
    imp::share_bytes(from, to)
}

/// All of `from`'s bytes into the new, empty `to`: shared ([`share_bytes`]), else copied, where more
/// than `limit` bytes are an error (`InvalidData`).
fn fill(from: &File, mut to: &File, limit: u64) -> io::Result<()> {
    if share_bytes(from, to)? {
        return Ok(());
    }
    if io::copy(&mut from.take(limit.saturating_add(1)), &mut to)? > limit {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            format!("the file is bigger than {limit} bytes"),
        ));
    }
    Ok(())
}

/// [`Dir::write`] for `path` in a folder that is itself trusted (a service's own state folder):
/// only the file and its temporary file are protected from links. The folder is not made.
pub fn write_atomic(path: &Path, data: &[u8]) -> io::Result<()> {
    write_atomic_mode(path, data, PRIVATE_FILE)
}

/// Between a file's name and the time it was moved aside ([`move_aside`]).
pub const ASIDE: &str = ".corrupt-";

/// How many copies of one file [`move_aside`] keeps; the oldest beyond go.
pub const MAX_ASIDE: usize = 3;

/// Keeps a garbled state file of a service's own folder: renames `path` to
/// `<path>.corrupt-<unix seconds>` and says where it is (`services/PATTERNS.md`, "A damaged state
/// file"). The newest [`MAX_ASIDE`] copies of a file stay.
///
/// A copy never replaces an earlier one, and is always the newest: when the clock is not past the
/// newest one's second (two in one second, or a clock before NTP), it takes that second with the
/// next `-<n>`.
pub fn move_aside(path: &Path) -> io::Result<PathBuf> {
    let secs = SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    move_aside_at(path, secs)
}

fn move_aside_at(path: &Path, secs: u64) -> io::Result<PathBuf> {
    let (Some(folder), Some(name)) = (path.parent(), path.file_name()) else {
        return Err(refuse(path, "names no file"));
    };
    let mut prefix = name.to_os_string();
    prefix.push(ASIDE);
    let mut kept = Vec::new();
    for entry in fs::read_dir(if folder.as_os_str().is_empty() {
        Path::new(".")
    } else {
        folder
    })? {
        let entry = entry?;
        if let Some(age) = aside_age(&entry.file_name(), &prefix) {
            kept.push((age, entry.path()));
        }
    }
    kept.sort();
    let (secs, n) = match kept.last() {
        Some(&((newest, n), _)) if secs <= newest => (newest, n + 1),
        _ => (secs, 0),
    };
    let mut aside = prefix;
    aside.push(match n {
        0 => secs.to_string(),
        n => format!("{secs}-{n}"),
    });
    let aside = path.with_file_name(aside);
    fs::rename(path, &aside)?;
    let excess = (kept.len() + 1).saturating_sub(MAX_ASIDE);
    for (_, old) in kept.into_iter().take(excess) {
        // The copy is kept: an older one that stays is no failure.
        let _ = fs::remove_file(old);
    }
    Ok(aside)
}

/// The age of the copy `name` of the file whose copies start with `prefix`: its second and `-<n>`.
fn aside_age(name: &OsStr, prefix: &OsStr) -> Option<(u64, u32)> {
    let time = name.to_str()?.strip_prefix(prefix.to_str()?)?;
    let (secs, n) = time.split_once('-').unwrap_or((time, "0"));
    Some((secs.parse().ok()?, n.parse().ok()?))
}

/// [`write_atomic`] of a file other users must read ([`READABLE_FILE`]); everything else the
/// same. Only for a file whose reader is another user by design (a Flatpak override).
pub fn write_atomic_readable(path: &Path, data: &[u8]) -> io::Result<()> {
    write_atomic_mode(path, data, READABLE_FILE)
}

fn write_atomic_mode(path: &Path, data: &[u8], mode: u32) -> io::Result<()> {
    let Some(name) = path.file_name() else {
        return Err(refuse(path, "names no file"));
    };
    let folder = match path.parent() {
        Some(p) if !p.as_os_str().is_empty() => p,
        _ => Path::new("."),
    };
    Dir::open(folder)?.write_name(name, data, mode, false)
}

#[cfg(test)]
mod tests;
