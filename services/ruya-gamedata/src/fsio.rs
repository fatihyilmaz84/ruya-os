//! The mover's real folders and system calls (split from `mover.rs`, RUY-1809): the collection
//! folder ([`CollectionDir`]), the state folder ([`StateDir`]), a job's staging folder
//! (`StageJob`, Linux), the free bytes ([`free_bytes`]), the random source ([`random_bytes`]) and
//! the lock error every holder maps ([`poisoned`]). The rules that use them stay in `mover.rs`.

use std::io;
use std::path::Path;

use crate::index::INDEX_FILE;
use crate::layout::{self, FILE_MODE};
use crate::mover::{CollectionFs, StateStore};
#[cfg(target_os = "linux")]
use crate::mover::{StagedStat, Staging};
use crate::pending::{MAX_PENDING, PENDING_FILE};
use crate::status::Status;
use ruya_ids::ENTRY_ID_BYTES;

/// A poisoned lock (a thread panicked holding it): the call fails, the service goes on.
pub(crate) fn poisoned<T>(_: T) -> Status {
    eprintln!("ruya-gamedata: the collection's lock is poisoned");
    Status::Failed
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
    type File = std::fs::File;
    type Member = std::fs::File;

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

    fn create(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
        let file = set.dir.create_new(name, FILE_MODE)?;
        // On the handle: the unit's UMask=0077 made it 0600.
        ruya_fs::set_file_mode(&file, FILE_MODE)?;
        Ok(file)
    }

    fn finish(&mut self, file: std::fs::File) -> io::Result<()> {
        file.sync_all()
    }

    fn open_member(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
        // O_RDONLY | O_NOFOLLOW in the 0700 hidden folder, a regular file only (`ruya_fs`); the
        // member was created write-only, and is never opened for writing again.
        set.dir.open_file(Path::new(name))
    }

    fn commit_set(&mut self, set: OpenSet, dir: &str, id: &str) -> io::Result<()> {
        set.dir.sync()?;
        let new_system = set.new_system;
        drop(set);
        let parent = self.root.walk(Path::new(dir))?;
        parent.rename(
            Path::new(&layout::temp_set_name(id)),
            &parent,
            Path::new(id),
        )?;
        parent.sync()?;
        // A system folder this set made is an entry of the collection root: flushed too, so the
        // index never names a set under a folder a power cut took back.
        if new_system {
            self.root.sync()?;
        }
        Ok(())
    }

    fn remove_set(&mut self, dir: &str, name: &str) -> io::Result<()> {
        self.root.remove(&Path::new(dir).join(name), 1)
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
        let new_system = self.root.kind(Path::new(to))?.is_none();
        self.root.rename(&src, &self.root, &dst)?;
        self.root.walk(Path::new(to))?.sync()?;
        self.root.walk(Path::new(from))?.sync()?;
        // A system folder the move made is an entry of the collection root: flushed too.
        if new_system {
            self.root.sync()?;
        }
        Ok(())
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
    type File = std::fs::File;

    fn open(&mut self, staged: u32) -> io::Result<(std::fs::File, StagedStat)> {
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

    fn remove(&mut self, staged: u32) -> io::Result<()> {
        self.dir.remove(Path::new(&staged.to_string()), 0)
    }
}
