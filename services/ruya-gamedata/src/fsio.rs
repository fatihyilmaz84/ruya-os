//! The storage of the collection's changes (split from `mover.rs`, RUY-1809, RUY-1930): the traits
//! the mover, Delete, FixMatch, SetSystem and the sweep write through ([`SetFolders`] and what the
//! mover needs besides it, [`CollectionFs`]; [`StateStore`], [`Staging`]), the names of the state
//! and staging places ([`PENDING_FILE`], [`STAGE_DIR`]), and their real folders and system calls:
//! the internal collection's folder ([`CollectionDir`]; a location's on a drive is
//! `drive_sets.rs`'s), the state folder ([`StateDir`]), a job's staging folder (`StageJob`, Linux),
//! the free bytes ([`free_bytes`]), the random source ([`random_bytes`]) and the lock error every
//! holder maps ([`poisoned`]). The rules that use them are in `mover.rs`, `manage.rs`,
//! `set_system.rs` and `pending.rs`; this module knows none of them.

use std::collections::BTreeSet;
use std::fs::File;
use std::io::{self, Read, Seek};
use std::path::Path;

use crate::index::INDEX_FILE;
use crate::layout::{self, FILE_MODE};
use crate::status::Status;
use ruya_ids::ENTRY_ID_BYTES;

/// A poisoned lock (a thread panicked holding it): the call fails, the service goes on.
pub(crate) fn poisoned<T>(_: T) -> Status {
    eprintln!("ruya-gamedata: the collection's lock is poisoned");
    Status::Failed
}

/// The import's staging folder (`tmpfiles.d/ruyaos.conf`, 2770 ruya-gamedata:ruya-romstage).
pub const STAGE_DIR: &str = "/var/lib/ruyaos/romstage";

/// The planned sets of the running job, in the service's state folder beside the index.
pub const PENDING_FILE: &str = "pending.json";
/// The largest pending file read (a job of 100 000 entries is about 7 MiB).
pub const MAX_PENDING: u64 = 16 * 1024 * 1024;

/// What `fstat` of an opened staged file says.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StagedStat {
    pub regular: bool,
    pub links: u64,
    pub uid: u32,
    pub size: u64,
}

/// The job's staging folder `<job>/` (`StageJob` on Linux, a fake in tests).
pub trait Staging {
    type File: Read + Seek;
    /// Open `<job>/<staged>` for reading (never through a link) and `fstat` the handle.
    fn open(&mut self, staged: u32) -> io::Result<(Self::File, StagedStat)>;
    /// Give the new, empty `to` the opened file's bytes without writing them
    /// (`ruya_fs::share_bytes`); `false`, and `to` still empty, where that cannot be.
    fn share(&mut self, from: &Self::File, to: &File) -> io::Result<bool>;
    /// Remove `<job>/<staged>`.
    fn remove(&mut self, staged: u32) -> io::Result<()>;
}

/// What a change does to whole sets, below the root of a collection: the internal one's
/// (`CollectionDir`, or a fake in tests) or a drive's (`drive_sets::DriveSets`). `dir` is a system folder
/// (`layout::system_dir`), `id` an entry id.
pub trait SetFolders {
    /// Remove `<dir>/<name>` (a set folder or a hidden one) and what is in it, never through a
    /// link; nothing there is not an error.
    fn remove_set(&mut self, dir: &str, name: &str) -> io::Result<()>;
    /// Whether anything is at `<dir>/<name>`, whatever it is.
    fn is_there(&mut self, dir: &str, name: &str) -> io::Result<bool>;
    /// The folder `<dir>/<name>`, to be read; `NotFound` when it is not there.
    fn open_set(&mut self, dir: &str, name: &str) -> io::Result<ruya_fs::Dir>;
    /// Rename the whole set in the hidden folder `<dir>/.<id>` to its place `<dir>/<id>`, where nothing
    /// may be. It lasts once [`Self::flush_moves`] flushed `<dir>`.
    fn place_set(&mut self, dir: &str, id: &str) -> io::Result<()>;
    /// Rename the set folder `<from>/<id>` to `<to>/<id>` whole (SetSystem; `<to>` made when
    /// missing). An error means that nothing moved: nothing at `<from>/<id>` is `NotFound` (a live
    /// SetSystem fails on it; the take-back and the sweep read it as "moved already",
    /// `pending::moved_already`), a folder at `<to>/<id>` as well is `AlreadyExists`. The moves
    /// last once [`Self::flush_moves`] flushed their folders.
    fn move_set(&mut self, from: &str, to: &str, id: &str) -> io::Result<()>;
    /// Flush these system folders (one that is not there has nothing to flush) and the root, whose
    /// entry a system folder made by a move is: once for all the moves of a change.
    fn flush_moves(&mut self, dirs: &BTreeSet<&str>) -> io::Result<()>;
}

/// The writes of a new set (the mover's, a move's), below the collection's root.
pub trait CollectionFs: SetFolders {
    /// An open hidden set folder.
    type Set;
    /// A member of an open set folder, opened again for reading.
    type Member: Read + Seek;
    /// Make `<dir>/.<id>/` (0700) empty: what is there is removed first, never followed; on a drive, where
    /// it may be the player's, it is `AlreadyExists`.
    fn start_set(&mut self, dir: &str, id: &str) -> io::Result<Self::Set>;
    /// Create the member `name` in the set folder, exclusively, with mode 0644 (the mount's on a drive).
    fn create(&mut self, set: &Self::Set, name: &str) -> io::Result<File>;
    /// Flush a member's bytes (`fsync`).
    fn finish(&mut self, file: File) -> io::Result<()>;
    /// Open the member `name` of the set folder for reading, never through a link (the mover's
    /// reads of its own copy: a shared one's hash, and the confirm, ADR-048 A18 point 6).
    fn open_member(&mut self, set: &Self::Set, name: &str) -> io::Result<Self::Member>;
    /// [`Self::open_member`] of a flushed member, read from the disk and not from the kernel's memory
    /// (`ruya_fs::drop_cached`).
    fn reread(&mut self, set: &Self::Set, name: &str) -> io::Result<Self::Member>;
    /// Flush the set folder, which is full, and let go of it.
    fn close_set(&mut self, set: Self::Set) -> io::Result<()>;
    /// Flush the set folder, rename `<dir>/.<id>` to `<dir>/<id>` and flush `<dir>`.
    fn commit_set(&mut self, set: Self::Set, dir: &str, id: &str) -> io::Result<()> {
        self.close_set(set)?;
        self.place_set(dir, id)?;
        self.flush_moves(&BTreeSet::from([dir]))
    }
}

/// The service's state files: the index and the pending sets (`StateDir`, or a fake in tests).
pub trait StateStore {
    /// Write `index.json` atomically (0600).
    fn write_index(&mut self, text: &str) -> io::Result<()>;
    /// Write `pending.json` atomically (0600).
    fn write_pending(&mut self, text: &str) -> io::Result<()>;
    /// `pending.json`; `None` when there is none.
    fn read_pending(&self) -> io::Result<Option<String>>;
    /// `index.json` as it is on disk (`None` when there is none): read back only when its write
    /// reported an error (`Shared::write`).
    fn read_index(&self) -> io::Result<Option<String>>;
    /// Flush the folder, so that the files a process before this one renamed into it outlast a power
    /// cut: it can have ended between a rename and its flush.
    fn flush(&mut self) -> io::Result<()>;
}

/// A hidden set folder `CollectionDir` filled, and whether its system folder is new.
pub struct OpenSet {
    dir: ruya_fs::Dir,
    new_system: bool,
}

/// `CollectionFs` on the collection folder, through `ruya-fs` (every folder below it opened
/// without following a link; new folders 0700).
pub struct CollectionDir {
    root: ruya_fs::Dir,
}

impl CollectionDir {
    pub fn open(root: &Path) -> io::Result<CollectionDir> {
        Ok(CollectionDir {
            root: ruya_fs::Dir::open(root)?,
        })
    }
}

impl CollectionFs for CollectionDir {
    type Set = OpenSet;
    type Member = File;

    fn start_set(&mut self, dir: &str, id: &str) -> io::Result<OpenSet> {
        let new_system = self.root.kind(Path::new(dir))?.is_none();
        let rel = Path::new(dir).join(layout::temp_set_name(id));
        self.root.remove(&rel, 1)?;
        // ruya-fs makes every folder 0700 (`ruya_fs::PRIVATE_DIR`), the collection's mode.
        Ok(OpenSet {
            dir: self.root.make_dirs(&rel)?,
            new_system,
        })
    }

    fn create(&mut self, set: &OpenSet, name: &str) -> io::Result<File> {
        let file = set.dir.create_new(name, FILE_MODE)?;
        // On the handle: the unit's UMask=0077 made it 0600.
        ruya_fs::set_file_mode(&file, FILE_MODE)?;
        Ok(file)
    }

    fn finish(&mut self, file: File) -> io::Result<()> {
        file.sync_all()
    }

    fn open_member(&mut self, set: &OpenSet, name: &str) -> io::Result<File> {
        // O_RDONLY | O_NOFOLLOW in the 0700 hidden folder, a regular file only (`ruya_fs`); the
        // member was created write-only, and is never opened for writing again.
        set.dir.open_file(Path::new(name))
    }

    fn reread(&mut self, set: &OpenSet, name: &str) -> io::Result<File> {
        let file = self.open_member(set, name)?;
        ruya_fs::drop_cached(&file)?;
        Ok(file)
    }

    fn close_set(&mut self, set: OpenSet) -> io::Result<()> {
        set.dir.sync()
    }

    fn commit_set(&mut self, set: OpenSet, dir: &str, id: &str) -> io::Result<()> {
        let new_system = set.new_system;
        self.close_set(set)?;
        self.place_set(dir, id)?;
        self.root.walk(Path::new(dir))?.sync()?;
        // A system folder this set made is an entry of the collection root: flushed too, so the
        // index never names a set under a folder a power cut took back.
        if new_system {
            self.root.sync()?;
        }
        Ok(())
    }
}

impl SetFolders for CollectionDir {
    fn remove_set(&mut self, dir: &str, name: &str) -> io::Result<()> {
        self.root.remove(&Path::new(dir).join(name), 1)
    }

    fn is_there(&mut self, dir: &str, name: &str) -> io::Result<bool> {
        Ok(self.root.kind(&Path::new(dir).join(name))?.is_some())
    }

    fn open_set(&mut self, dir: &str, name: &str) -> io::Result<ruya_fs::Dir> {
        self.root.walk(&Path::new(dir).join(name))
    }

    fn place_set(&mut self, dir: &str, id: &str) -> io::Result<()> {
        if self.is_there(dir, id)? {
            return Err(io::ErrorKind::AlreadyExists.into());
        }
        let parent = self.root.walk(Path::new(dir))?;
        let hidden = layout::temp_set_name(id);
        parent.rename(Path::new(&hidden), &parent, Path::new(id))
    }

    fn move_set(&mut self, from: &str, to: &str, id: &str) -> io::Result<()> {
        let (src, dst) = (Path::new(from).join(id), Path::new(to).join(id));
        if self.root.kind(&src)?.is_none() {
            return Err(io::Error::new(
                io::ErrorKind::NotFound,
                format!("{from}/{id} is not there"),
            ));
        }
        if self.root.kind(&dst)?.is_some() {
            return Err(io::Error::new(
                io::ErrorKind::AlreadyExists,
                format!("{to}/{id} is there already"),
            ));
        }
        self.root.rename(&src, &self.root, &dst)
    }

    fn flush_moves(&mut self, dirs: &BTreeSet<&str>) -> io::Result<()> {
        for dir in dirs {
            if self.root.kind(Path::new(dir))?.is_some() {
                self.root.walk(Path::new(dir))?.sync()?;
            }
        }
        self.root.sync()
    }
}

/// `StateStore` on the service's state folder (`/var/lib/ruyaos/gamedata`).
pub struct StateDir {
    dir: ruya_fs::Dir,
}

impl StateDir {
    pub fn open(state: &Path) -> io::Result<StateDir> {
        Ok(StateDir {
            dir: ruya_fs::Dir::open(state)?,
        })
    }
}

impl StateStore for StateDir {
    fn write_index(&mut self, text: &str) -> io::Result<()> {
        self.dir.write(Path::new(INDEX_FILE), text.as_bytes())
    }

    fn write_pending(&mut self, text: &str) -> io::Result<()> {
        self.dir.write(Path::new(PENDING_FILE), text.as_bytes())
    }

    fn read_pending(&self) -> io::Result<Option<String>> {
        read_text(&self.dir, PENDING_FILE, MAX_PENDING)
    }

    fn read_index(&self) -> io::Result<Option<String>> {
        read_text(&self.dir, INDEX_FILE, crate::index::MAX_INDEX)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.dir.sync()
    }
}

/// A state file's text (`None` when there is none).
fn read_text(dir: &ruya_fs::Dir, name: &str, limit: u64) -> io::Result<Option<String>> {
    match dir.read(Path::new(name), limit) {
        Ok(bytes) => String::from_utf8(bytes)
            .map(Some)
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "not UTF-8")),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    }
}

/// `ENTRY_ID_BYTES` bytes of the system's random source, for `Job::random`.
pub fn random_id_bytes() -> io::Result<[u8; ENTRY_ID_BYTES]> {
    random_bytes()
}

/// [`free_bytes`] of one folder as a shared function (a fake in tests): ListLocations' `free`
/// (the collection, `dbus.rs`) and the art store's reserve check (the art folder, `art.rs`).
pub type FreeBytes = Box<dyn Fn() -> io::Result<u64> + Send + Sync>;

/// `N` bytes of the system's random source (`getrandom`): an entry id's ([`random_id_bytes`]) and
/// an art token's (`ruya_ids::art_token_from`, `covers.rs`).
pub fn random_bytes<const N: usize>() -> io::Result<[u8; N]> {
    let mut bytes = [0u8; N];
    getrandom::getrandom(&mut bytes).map_err(|e| io::Error::other(e.to_string()))?;
    Ok(bytes)
}

/// The bytes free for this user on the file system of `path` (`statvfs`: available blocks times
/// the fragment size), for `Job::free_bytes` with the collection folder. Off Linux there is no
/// statvfs: an error, which the mover answers with `no-space` (it never guesses room).
pub fn free_bytes(path: &Path) -> io::Result<u64> {
    #[cfg(target_os = "linux")]
    {
        let st = rustix::fs::statvfs(path)?;
        Ok(st.f_bavail.saturating_mul(st.f_frsize))
    }
    #[cfg(not(target_os = "linux"))]
    {
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            format!("{}: no statvfs off Linux", path.display()),
        ))
    }
}

/// The job's staging folder on Linux: each staged file opened by ruya-fs's confined walk
/// (`O_NOFOLLOW`, a regular file only, `O_NONBLOCK`) and `fstat` on that handle.
#[cfg(target_os = "linux")]
pub struct StageJob {
    dir: ruya_fs::Dir,
}

#[cfg(target_os = "linux")]
impl StageJob {
    /// `<stage>/<job>/`.
    pub fn open(stage: &Path, job: &str) -> io::Result<StageJob> {
        Ok(StageJob {
            dir: ruya_fs::Dir::open(stage)?.walk(Path::new(job))?,
        })
    }
}

#[cfg(target_os = "linux")]
impl Staging for StageJob {
    type File = File;

    fn open(&mut self, staged: u32) -> io::Result<(File, StagedStat)> {
        use std::os::unix::fs::MetadataExt as _;
        let file = self.dir.open_file(Path::new(&staged.to_string()))?;
        // `File::metadata` is fstat of the handle, never a look at the path.
        let st = file.metadata()?;
        let stat = StagedStat {
            regular: st.file_type().is_file(),
            links: st.nlink(),
            uid: st.uid(),
            size: st.len(),
        };
        Ok((file, stat))
    }

    fn share(&mut self, from: &File, to: &File) -> io::Result<bool> {
        ruya_fs::share_bytes(from, to)
    }

    fn remove(&mut self, staged: u32) -> io::Result<()> {
        self.dir.remove(Path::new(&staged.to_string()), 0)
    }
}
