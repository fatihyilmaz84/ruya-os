//! The art store (ADR-048 A14, RUY-1796; RUY-1450's decisions). One WebP file per entry and
//! role (`ruya_ids::ArtRole`: the box art, and the snap or title picture behind it, A35 points 10 to
//! 12, RUY-1952) in the art folder [`ART_DIR`] (tmpfiles.d 2750 ruya-gamedata:ruya-shell: the setgid folder
//! gives each file the group ruya-shell, which reads it; nobody else does), named
//! `<entry-id>-<role>-<token>.webp` by `ruya_ids::art_file_name`, the one name rule. The token is a
//! version: a new picture has a new name, so a reader's cache never serves the old art for
//! it. The folder is outside the collection (`roms/`, private state) and the service's state
//! (`gamedata/`); art is rebuildable, so this module lists the folder freely.
//!
//! **In memory** (ADR-048 A35 point 8, `art_folder.rs`): the tokens ([`Tokens`], served as the
//! records' `art`) and the files with their bytes, read from the folder once when the index loads
//! ([`ArtStore::load`]) and changed with each file this module writes or removes, under the writer
//! lock; when a file operation fails, the folder is read again. So a store lists nothing and stats
//! nothing, however many pictures there are. An entry with several files of one role (a write cut
//! short before the old file was removed) has the newest by mtime as its art (`art_folder::classify`; the
//! start's [`ArtStore::sweep`] removes the others). A name of any other form is never served.
//!
//! **Writes** ([`ArtStore::store`], `ruya_fs::Dir::write_with_mode`): a temporary name
//! (`ruya_ids::art_temp_name`), created exclusively, set to [`ART_FILE_MODE`] on its descriptor
//! (the unit's `UMask=0077` would leave it 0600; never a setgid mode: `RestrictSUIDSGID`),
//! written, flushed, renamed into place, the folder flushed, then the entry's older files of that
//! role removed. One change of the folder at a time ([`ArtStore`]'s writer lock); readers never take it. Its one writer is the cover fetch
//! (`covers.rs`, RUY-1797), which passes a precondition that [`ArtStore::store`] runs under that
//! lock, after the room check ([`room`]: at most [`ART_QUOTA`] in the folder, less for a snap or
//! title picture, the free space above `ruya_ids::ROM_RESERVE_BYTES`; refused and logged, nothing
//! evicted), so a Delete, a FixMatch, a
//! SetSystem or artwork turned off during a fetch leaves no file.
//!
//! **Removals**: a FixMatch of `match` (`manage.rs`) and a SetSystem (`set_system.rs`) remove the art
//! of the entries they change **before** the index write ([`ArtStore::write_index_without`], ADR-048
//! A36 point 10), so that no crash leaves an entry with the art of another game. Delete removes the
//! art of the entries it removed after its index write (`manage.rs`), DeleteArtwork every art file ([`ArtStore::delete_all`]),
//! and the start's [`ArtStore::sweep`] the temporary files, the older files of an entry and, only when the
//! index read cleanly, every file that is not the art of an entry of the index.
//!
//! **OpenArt** ([`covers`], then [`reply`]; the box art only; up to `ruya_ids::MAX_ART_IDS` entries, ADR-048 A33):
//! through the read-only view [`ART_VIEW_DIR`] by the fd door's one opener (`open.rs`,
//! `fdrule::may_leave`), so a link, a FIFO or a group- or other-writable file is refused and each fd
//! is read-only on a read-only mount. `ok` carries the entries whose art opened, each with the token
//! its file was named by, every other status none (never a placeholder, RUY-1826).

use std::collections::HashSet;
use std::ffi::{OsStr, OsString};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, RwLock, RwLockReadGuard};

use ruya_fd_door::open::{Opener, ViewOpener};
use ruya_ids::ArtRole;

pub use crate::art_folder::Tokens;
use crate::art_folder::{self, folder_at, ArtFiles, Holding, OpenFolder};
use crate::changes::ChangedIds;
use crate::collection::{Collection, IndexWrite, Shared};
use crate::fsio::{free_bytes, poisoned, FreeBytes, StateStore};
use crate::index::Change;
use crate::status::Status;

/// The art folder (tmpfiles.d/ruyaos.conf, 2750 ruya-gamedata:ruya-shell; the unit's
/// `ReadWritePaths=`).
pub const ART_DIR: &str = ruya_ids::ART_DIR;
/// The service's read-only view of it (the unit's `BindReadOnlyPaths=`), which OpenArt opens through.
pub const ART_VIEW_DIR: &str = "/run/ruya-gamedata/art";
/// The mode of an art file: the owner writes, the group ruya-shell reads (the folder's setgid
/// bit gives the group).
pub const ART_FILE_MODE: u32 = 0o640;

/// The art folder as the service holds it: its tokens and its files' weight in memory
/// (`art_folder.rs`), its changes one at a time.
pub struct ArtStore {
    open: OpenFolder,
    /// OpenArt's opener, through the read-only view (Linux only).
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    view: ViewOpener,
    tokens: RwLock<Tokens>,
    /// One change of the folder at a time, held across its I/O; readers never take it. In the
    /// service's lock order (`collection.rs`) after `Shared::job` and before `Shared::writer`
    /// and the collection's lock. It holds the folder's files; `None` until the first read, and
    /// after a read that failed: the next change reads the folder first.
    writer: Mutex<Option<Holding>>,
    /// The most bytes the folder holds ([`ART_QUOTA`]).
    quota: Quota,
    /// What the folder weighed when a snap or title picture was last refused at its quota.
    behind_full: AtomicU64,
    /// The bytes free on the folder's file system (`fsio::free_bytes`).
    free: FreeBytes,
}

/// One change of the folder ([`ArtStore::change`]): each file it writes or removes changes the
/// memory with it.
struct Writing<'a> {
    folder: &'a dyn ArtFiles,
    tokens: &'a RwLock<Tokens>,
    held: &'a mut Holding,
    /// A file operation failed: what the folder holds is not known, it is read again.
    failed: bool,
}

impl Writing<'_> {
    fn tokens(&self, change: impl FnOnce(&mut Tokens)) {
        match self.tokens.write() {
            Ok(mut tokens) => change(&mut tokens),
            Err(_) => eprintln!("ruya-gamedata: art: the tokens' lock is poisoned"),
        }
    }

    /// Write `entry`'s art file `name` of `role` and `token`, its picture from now on.
    fn write(
        &mut self,
        (entry, role, token): (&str, ArtRole, &str),
        name: &str,
        bytes: &[u8],
    ) -> io::Result<()> {
        if let Err(e) = self.folder.write(name, bytes) {
            self.failed = true;
            if let Some(temp) = ruya_ids::art_temp_name(entry, role, token) {
                let _ = self.folder.remove(OsStr::new(&temp));
            }
            return Err(e);
        }
        self.held.written(name, bytes.len() as u64);
        self.tokens(|t| t.set(entry, role, token));
        Ok(())
    }

    /// Remove every file of the entries `ids`; whether every one is gone.
    fn remove_entries(&mut self, ids: &[String]) -> bool {
        let names: Vec<String> = ids.iter().flat_map(|id| self.held.of_entry(id)).collect();
        self.remove(&names)
    }

    /// Remove each of `names`; whether every one is gone (a failure is logged, the others are
    /// still tried).
    fn remove<N: AsRef<OsStr>>(&mut self, names: &[N]) -> bool {
        let mut all = true;
        for name in names.iter().map(AsRef::as_ref) {
            if let Err(e) = self.folder.remove(name) {
                eprintln!(
                    "ruya-gamedata: art: {} not removed: {e}",
                    name.to_string_lossy()
                );
                self.failed = true;
                all = false;
                continue;
            }
            self.held.removed(name);
            if let Some(name) = name.to_str() {
                self.tokens(|t| t.removed(name));
            }
        }
        all
    }
}

impl ArtStore {
    /// The store of the art folder `folder` and its read-only view `view`; no token until
    /// [`Self::load`]. Its room is [`ART_QUOTA`] and the folder's free space.
    pub fn new(folder: &Path, view: &Path) -> ArtStore {
        let of = folder.to_path_buf();
        let free = Box::new(move || free_bytes(&of));
        ArtStore::with(folder_at(folder.to_path_buf()), view, ART_QUOTA, free)
    }

    /// [`Self::new`] with another folder, quota and free space (tests).
    pub fn with(open: OpenFolder, view: &Path, quota: Quota, free: FreeBytes) -> ArtStore {
        ArtStore {
            open,
            view: ViewOpener::new(view),
            tokens: RwLock::new(Tokens::default()),
            writer: Mutex::new(None),
            quota,
            behind_full: AtomicU64::new(u64::MAX),
            free,
        }
    }

    /// Whether a snap or title picture may have room: none was refused at their quota, or files
    /// were removed since. No I/O but another change's.
    pub fn room_behind(&self) -> bool {
        let full = self.behind_full.load(Ordering::Relaxed);
        full == u64::MAX
            || self
                .writer
                .lock()
                .is_ok_and(|held| held.as_ref().is_some_and(|held| held.bytes() < full))
    }

    /// OpenArt's opener.
    pub fn view(&self) -> &ViewOpener {
        &self.view
    }

    /// The tokens under a read lock (`Failed` when a panic poisoned it).
    pub fn tokens(&self) -> Result<RwLockReadGuard<'_, Tokens>, Status> {
        self.tokens.read().map_err(poisoned)
    }

    /// Read the folder (when the index loads). One that is not there holds nothing; one that does
    /// not read keeps the tokens as they were (logged).
    pub fn load(&self) {
        let _ = self.change(Memory::ReadAgain, |_| ());
    }

    fn read(&self, folder: &dyn ArtFiles) -> io::Result<Holding> {
        let (tokens, held) = art_folder::read(folder).inspect_err(|e| {
            eprintln!(
                "ruya-gamedata: art: the folder is not read, the art served is unchanged: {e}"
            );
        })?;
        self.set(tokens);
        Ok(held)
    }

    fn set(&self, tokens: Tokens) {
        match self.tokens.write() {
            Ok(mut t) => *t = tokens,
            Err(_) => eprintln!("ruya-gamedata: art: the tokens' lock is poisoned"),
        }
    }

    /// Run `change` on the open folder under the writer lock, with what the folder holds: from
    /// memory, or read first (`memory`, or nothing in memory). When a file operation of the change
    /// failed, the folder is read again, so the memory never guesses. `Ok(None)` when the folder
    /// is not there (and holds nothing then); an error (logged) when it does not open or read.
    fn change<T>(
        &self,
        memory: Memory,
        change: impl FnOnce(&mut Writing<'_>) -> T,
    ) -> io::Result<Option<T>> {
        let mut writer = self
            .writer
            .lock()
            .map_err(|e| io::Error::other(poisoned(e).as_str()))?;
        self.change_held(&mut writer, memory, change)
    }

    /// [`Self::change`] for a caller that holds the writer lock (`writer`) and keeps it afterwards.
    fn change_held<T>(
        &self,
        writer: &mut Option<Holding>,
        memory: Memory,
        change: impl FnOnce(&mut Writing<'_>) -> T,
    ) -> io::Result<Option<T>> {
        let folder = (self.open)().inspect_err(|e| {
            eprintln!("ruya-gamedata: art: the folder does not open: {e}");
        })?;
        let Some(folder) = folder else {
            *writer = None;
            self.set(Tokens::default());
            return Ok(None);
        };
        let mut held = match writer.take() {
            Some(held) if memory == Memory::Trusted => held,
            _ => self.read(&*folder)?,
        };
        let mut writing = Writing {
            folder: &*folder,
            tokens: &self.tokens,
            held: &mut held,
            failed: false,
        };
        let done = change(&mut writing);
        *writer = if writing.failed {
            self.read(&*folder).ok()
        } else {
            Some(held)
        };
        Ok(Some(done))
    }

    /// Remove every file of the entries `ids` (their art, older and temporary files): Delete's
    /// (`manage.rs`). `Failed` (logged) when the folder does not open or a file is not removed.
    pub fn remove(&self, ids: &[String]) -> Result<(), Status> {
        if ids.is_empty() {
            return Ok(());
        }
        match self.change(Memory::Trusted, |w| w.remove_entries(ids)) {
            Ok(None | Some(true)) => Ok(()),
            Ok(Some(false)) | Err(_) => Err(Status::Failed),
        }
    }

    /// Write `change` to the index (`Shared::write`), whose replaced entries show another game from
    /// now on: a SetSystem's, a FixMatch's of `match` (ADR-048 A36 point 10). Their art goes first,
    /// and the writer lock is held until the index is written, so no fetch stores the old cover
    /// between the two. A crash in between leaves them without art, which the start asks for again.
    /// Art that cannot be removed is logged and does not stop the write.
    ///
    /// Then the cover fetch is woken for them, also when the index was not written: they lost their
    /// art either way. Not after [`IndexWrite::Unknown`]: the old index is in memory and the new one
    /// may be on disk, so a cover fetched now could be the old one after the next start, which asks
    /// for those still missing.
    pub fn write_index_without(
        &self,
        shared: &Shared,
        change: Change,
        store: &mut dyn StateStore,
    ) -> IndexWrite {
        let ids: Vec<String> = change.replaced.iter().map(|e| e.id.clone()).collect();
        let written = self.removed_first(&ids, || shared.write(change, store));
        if !matches!(written, IndexWrite::Unknown(_)) {
            shared.wake_art(ids);
        }
        written
    }

    /// Remove every file of the entries `ids` and flush the folder once, then run `write`, all under
    /// the writer lock. `write` runs whatever became of the art (logged): the folder not there,
    /// a file that stays, a poisoned lock.
    fn removed_first<T>(&self, ids: &[String], write: impl FnOnce() -> T) -> T {
        // A poisoned lock is held through its error too.
        let mut writer = self.writer.lock();
        let gone = match &mut writer {
            Ok(held) => self.change_held(held, Memory::Trusted, |w| {
                let gone = w.remove_entries(ids);
                if let Err(e) = w.folder.flush() {
                    eprintln!("ruya-gamedata: art: the folder is not flushed: {e}");
                    return false;
                }
                gone
            }),
            Err(_) => Err(io::Error::other("the writer's lock is poisoned")),
        };
        if !matches!(gone, Ok(None | Some(true))) {
            eprintln!("ruya-gamedata: art: the old art of changed entries may stay");
        }
        let written = write();
        drop(writer);
        written
    }

    /// DeleteArtwork: remove every art file and every temporary file (an odd name is left for the
    /// start's sweep), from a fresh read of the folder. The entries whose art was removed (`behind`:
    /// those that had no cover), and `Failed` (logged) when the folder does not read or a file is
    /// not removed (what was removed stays removed and is in the list).
    pub fn delete_all(&self) -> (ChangedIds, Result<(), Status>) {
        let done = self.change(Memory::ReadAgain, |w| {
            let had = match w.tokens.read() {
                Ok(tokens) => tokens.clone(),
                Err(e) => return (ChangedIds::default(), Err(poisoned(e))),
            };
            let all = w.remove(&w.held.files());
            let gone = match w.tokens.read() {
                Ok(tokens) => had.changed(&tokens),
                Err(e) => return (ChangedIds::default(), Err(poisoned(e))),
            };
            (gone, if all { Ok(()) } else { Err(Status::Failed) })
        });
        match done {
            Ok(done) => done.unwrap_or((ChangedIds::default(), Ok(()))),
            Err(_) => (ChangedIds::default(), Err(Status::Failed)),
        }
    }

    /// Store `bytes` as the `role` picture of `entry` with `token` (module docs: a temporary name, 0640 on the
    /// descriptor, flushed, renamed, the folder flushed), then remove its other files of that role (one
    /// that stays is logged and left to the next start's sweep: the new file is the newest).
    /// Everything is decided under the writer lock, from memory (no listing, no stat): a `token`
    /// that names the entry's file already is refused (`InvalidInput`: a new file has a new name,
    /// so a reader's cache never serves the old art for it); then the room ([`room`]: the folder's
    /// bytes within the role's quota, the free space above the reserve; else [`StoreError::Full`] or
    /// [`StoreError::FullBehind`], nothing removed); then the caller's `may`, run under the same lock (else [`StoreError::Refused`]).
    /// `may` may take `Shared::writer` and the collection's lock (`covers.rs` reads the index in
    /// it), which come after this writer in the service's lock order (`collection.rs`); it must not
    /// take `Shared::job`. An entry id or a token not of its form is `InvalidInput`; a folder that
    /// is not there, `NotFound`.
    pub fn store(
        &self,
        entry: &str,
        role: ArtRole,
        token: &str,
        bytes: &[u8],
        may: impl FnOnce() -> Result<(), String>,
    ) -> Result<(), StoreError> {
        let invalid = |why| StoreError::Io(io::Error::new(io::ErrorKind::InvalidInput, why));
        let Some(name) = ruya_ids::art_file_name(entry, role, token) else {
            return Err(invalid("not an entry id and an art token"));
        };
        let stored = self.change(Memory::Trusted, |w| {
            if w.held.holds(&name) {
                return Err(invalid("the token names the entry's art already"));
            }
            let (len, used) = (bytes.len() as u64, w.held.bytes());
            room(len, used, self.quota.all, (self.free)()).map_err(StoreError::Full)?;
            if role != ArtRole::Cover {
                within(len, used, self.quota.behind).map_err(|why| {
                    self.behind_full.store(used, Ordering::Relaxed);
                    StoreError::FullBehind(why)
                })?;
                self.behind_full.store(u64::MAX, Ordering::Relaxed);
            }
            may().map_err(StoreError::Refused)?;
            let older = w.held.of_role(entry, role);
            w.write((entry, role, token), &name, bytes)?;
            w.remove(&older);
            Ok(())
        })?;
        stored.unwrap_or_else(|| Err(io::Error::from(io::ErrorKind::NotFound).into()))
    }

    /// The start's sweep (module docs): the temporary files and every older file of an entry
    /// always; with `entries` (the ids of the index, only when it read cleanly) also the art of
    /// every other entry and every odd name. A folder that is not there is not swept; a failure is
    /// logged.
    pub fn sweep(&self, entries: Option<&HashSet<String>>) -> Swept {
        let swept = self.change(Memory::Trusted, |w| {
            let (stale, orphans) = match w.tokens.read() {
                Ok(tokens) => {
                    let no_entry = |id: &&str| entries.is_some_and(|known| !known.contains(*id));
                    let orphans: Vec<OsString> = tokens
                        .entries()
                        .filter(no_entry)
                        .flat_map(|id| tokens.names_of(id))
                        .map(OsString::from)
                        .collect();
                    (w.held.stale(&tokens), orphans)
                }
                Err(_) => return Swept::default(),
            };
            let mut unlisted = orphans;
            if entries.is_some() {
                unlisted.extend(w.held.odd());
            }
            w.remove(&stale);
            w.remove(&unlisted);
            Swept {
                stale: stale.len(),
                unlisted: unlisted.len(),
            }
        });
        swept.ok().flatten().unwrap_or_default()
    }
}

/// What [`ArtStore::change`] starts from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Memory {
    /// What is in memory (read first when nothing is).
    Trusted,
    /// The folder, read again.
    ReadAgain,
}

/// The most bytes the art folder holds (ADR-048 A35 point 11): a lossless 1024 px WebP is about
/// 330 KB, so 5,000 covers are about 1.65 GB.
/// A snap or title picture is stored only up to 3 GiB, so the covers always have the last 1 GiB.
pub const ART_QUOTA: Quota = Quota {
    all: 4 << 30,
    behind: 3 << 30,
};

/// The most bytes the art folder holds.
#[derive(Debug, Clone, Copy)]
pub struct Quota {
    pub all: u64,
    /// After a snap or title picture was stored.
    pub behind: u64,
}

/// Why [`ArtStore::store`] wrote nothing.
#[derive(Debug)]
pub enum StoreError {
    /// No room ([`room`]): the art run stops until its next wake (`covers.rs`).
    Full(String),
    /// No room for a snap or title picture ([`Quota::behind`]); a cover may still have some.
    FullBehind(String),
    /// The caller's precondition refused it (the entry is gone, its match changed, artwork is off).
    Refused(String),
    /// The folder or a file: not there, not written, a name not of its form.
    Io(io::Error),
}

impl From<io::Error> for StoreError {
    fn from(e: io::Error) -> StoreError {
        StoreError::Io(e)
    }
}

impl std::fmt::Display for StoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            StoreError::Full(why) | StoreError::FullBehind(why) => write!(f, "no room: {why}"),
            StoreError::Refused(why) => write!(f, "not stored: {why}"),
            StoreError::Io(e) => write!(f, "not stored: {e}"),
        }
    }
}

/// Whether the art folder's `used` bytes and `len` more are within `quota`.
fn within(len: u64, used: u64, quota: u64) -> Result<(), String> {
    if used.saturating_add(len) > quota {
        return Err(format!(
            "the art folder holds {used} bytes, {len} more would pass the quota of {quota}"
        ));
    }
    Ok(())
}

/// Whether `len` more bytes fit: the art folder's `used` bytes plus them within `quota`
/// ([`ART_QUOTA`]'s `all`), and `free` (the file system's, `fsio::free_bytes`) at least them plus the
/// 2 GiB the collection keeps free (`ruya_ids::ROM_RESERVE_BYTES`, the import's rule). A free
/// space that cannot be read is no room (never a guess). The art is never evicted to make room.
pub fn room(len: u64, used: u64, quota: u64, free: io::Result<u64>) -> Result<(), String> {
    within(len, used, quota)?;
    match free {
        Ok(free) if free >= len.saturating_add(ruya_ids::ROM_RESERVE_BYTES) => Ok(()),
        Ok(free) => Err(format!(
            "{free} bytes are free, {len} more would go below the reserve of {}",
            ruya_ids::ROM_RESERVE_BYTES
        )),
        Err(e) => Err(format!("the free space is not known ({e})")),
    }
}

/// One entry's art as OpenArt's lookup found it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cover {
    pub id: String,
    pub token: String,
    /// The file below the art folder, named by the two.
    pub path: PathBuf,
}

/// OpenArt's lookup (no I/O): the box art of each entry of `ids`, in their order, each once; an id no
/// entry (one that needs a system included) has and one without art are left out.
/// `InvalidArgument` when `ids` is not a list `ruya_ids::art_ids` takes, `Failed` when the index
/// could not be read.
pub fn covers(
    collection: &Collection,
    tokens: &Tokens,
    ids: Vec<String>,
) -> Result<Vec<Cover>, Status> {
    let ids = ruya_ids::art_ids(ids).ok_or(Status::InvalidArgument)?;
    let index = collection.index()?;
    Ok(ids
        .into_iter()
        .filter(|id| index.get(id).is_some())
        .filter_map(|id| {
            let token = tokens.of(&id, ArtRole::Cover).to_owned();
            let path = PathBuf::from(ruya_ids::art_file_name(&id, ArtRole::Cover, &token)?);
            Some(Cover { id, token, path })
        })
        .collect())
}

/// OpenArt's answer for `looked_up` (what [`covers`] found): each art opened through `opener` (the
/// read-only view and the fd rule), as (entry id, token, fd). One that does not open or may not
/// leave is logged and left out; `Failed` when the view itself does not open. Any status but `Ok`
/// gives no fd at all (ADR-048, RUY-1826: no fd leaves the service but one the fd rule passed,
/// never a placeholder).
pub fn reply<O: Opener>(
    opener: &O,
    looked_up: Result<Vec<Cover>, Status>,
) -> (Status, Vec<(String, String, O::Fd)>) {
    let found = match looked_up {
        Ok(found) => found,
        Err(status) => return (status, Vec::new()),
    };
    if found.is_empty() {
        return (Status::Ok, Vec::new());
    }
    let paths: Vec<PathBuf> = found.iter().map(|c| c.path.clone()).collect();
    let opened = match opener.open_each(&paths) {
        // One answer per path, else no fd could be told from another's.
        Ok(opened) if opened.len() == paths.len() => opened,
        Ok(opened) => {
            eprintln!(
                "ruya-gamedata: OpenArt: no fd handed out: {} answers for {} files",
                opened.len(),
                paths.len()
            );
            return (Status::Failed, Vec::new());
        }
        Err(why) => {
            eprintln!("ruya-gamedata: OpenArt: no fd handed out: {why}");
            return (Status::Failed, Vec::new());
        }
    };
    let art = found
        .into_iter()
        .zip(opened)
        .filter_map(|(cover, fd)| match fd {
            Ok(fd) => Some((cover.id, cover.token, fd)),
            Err(why) => {
                eprintln!("ruya-gamedata: OpenArt {}: left out: {why}", cover.id);
                None
            }
        })
        .collect();
    (Status::Ok, art)
}

/// What the start's sweep removed.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Swept {
    /// Temporary files and older files of an entry.
    pub stale: usize,
    /// Art of entries the index does not name, and odd names (only with a clean index).
    pub unlisted: usize,
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::art_folder::classify;
    use crate::index::Index;
    use crate::testsupport::changed;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::Arc;
    use std::time::{Duration, SystemTime};

    pub(crate) const A: &str = "0123456789abcdef0123456789abcdef";
    pub(crate) const B: &str = "fedcba9876543210fedcba9876543210";
    const C: &str = "ffffffffffffffffffffffffffffffff";

    pub(crate) const COVER: ArtRole = ArtRole::Cover;

    pub(crate) fn art(entry: &str, token: &str) -> String {
        ruya_ids::art_file_name(entry, COVER, token).unwrap()
    }

    pub(crate) fn snap(entry: &str, token: &str) -> String {
        ruya_ids::art_file_name(entry, ArtRole::Snap, token).unwrap()
    }

    /// The token of `entry`'s cover.
    pub(crate) fn cover<'a>(tokens: &'a Tokens, entry: &str) -> &'a str {
        tokens.of(entry, COVER)
    }

    /// Plant `name` in `folder` with `bytes`, its mtime `secs` after the epoch.
    pub(crate) fn plant(folder: &Path, name: &str, secs: u64) {
        let file = std::fs::File::create(folder.join(name)).unwrap();
        file.set_modified(SystemTime::UNIX_EPOCH + Duration::from_secs(secs))
            .unwrap();
    }

    fn names(folder: &Path) -> Vec<String> {
        let mut n: Vec<String> = std::fs::read_dir(folder)
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect();
        n.sort();
        n
    }

    /// A store of `folder` with this quota and free space (no view).
    pub(crate) fn store_with(folder: &Path, quota: Quota, free: FreeBytes) -> ArtStore {
        let open = folder_at(folder.to_path_buf());
        ArtStore::with(open, Path::new("/nonexistent"), quota, free)
    }

    /// The same quota for every picture.
    fn all(quota: u64) -> Quota {
        Quota {
            all: quota,
            behind: quota,
        }
    }

    /// A store of `folder` with room for everything.
    pub(crate) fn store_in(folder: &Path) -> ArtStore {
        store_with(folder, ART_QUOTA, Box::new(|| Ok(u64::MAX)))
    }

    /// What a store did with its folder, and what fails in it.
    #[derive(Default)]
    struct Watch {
        listings: AtomicUsize,
        stats: AtomicUsize,
        flushes: AtomicUsize,
        fail_write: AtomicBool,
        fail_remove: AtomicBool,
    }

    /// A real folder, counted and made to fail.
    struct Watched(ruya_fs::Dir, Arc<Watch>);

    impl ArtFiles for Watched {
        fn list(&self) -> io::Result<Vec<(OsString, ruya_fs::Kind)>> {
            self.1.listings.fetch_add(1, Ordering::SeqCst);
            ArtFiles::list(&self.0)
        }
        fn size(&self, name: &OsStr) -> io::Result<u64> {
            self.1.stats.fetch_add(1, Ordering::SeqCst);
            self.0.size(name)
        }
        fn modified(&self, name: &str) -> Option<SystemTime> {
            self.1.stats.fetch_add(1, Ordering::SeqCst);
            self.0.modified(name)
        }
        /// A failed write leaves its temporary file, as a cut one does.
        fn write(&self, name: &str, bytes: &[u8]) -> io::Result<()> {
            if self.1.fail_write.load(Ordering::SeqCst) {
                ArtFiles::write(&self.0, &format!("{name}.tmp"), &bytes[..1])?;
                return Err(io::Error::other("the disk failed"));
            }
            ArtFiles::write(&self.0, name, bytes)
        }
        fn remove(&self, name: &OsStr) -> io::Result<()> {
            if self.1.fail_remove.load(Ordering::SeqCst) {
                return Err(io::Error::other("the disk failed"));
            }
            ArtFiles::remove(&self.0, name)
        }
        fn flush(&self) -> io::Result<()> {
            self.1.flushes.fetch_add(1, Ordering::SeqCst);
            ArtFiles::flush(&self.0)
        }
    }

    fn watched(folder: &Path) -> (ArtStore, Arc<Watch>) {
        let watch = Arc::new(Watch::default());
        let (folder, told) = (folder.to_path_buf(), Arc::clone(&watch));
        let open: OpenFolder = Box::new(move || {
            let dir = ruya_fs::Dir::open(&folder)?;
            Ok(Some(Box::new(Watched(dir, Arc::clone(&told)))))
        });
        let free = Box::new(|| Ok(u64::MAX));
        let store = ArtStore::with(open, Path::new("/nonexistent"), ART_QUOTA, free);
        (store, watch)
    }

    /// What `store` has in memory equals a fresh read of `folder`.
    fn agrees(store: &ArtStore, folder: &Path, when: &str) {
        let (tokens, held) = art_folder::read(&ruya_fs::Dir::open(folder).unwrap()).unwrap();
        assert_eq!(*store.tokens().unwrap(), tokens, "{when}: the tokens");
        let memory = store.writer.lock().unwrap();
        assert_eq!(memory.as_ref(), Some(&held), "{when}: the files and bytes");
    }

    /// RUY-1442 criterion: in a folder of 1,000 files a store lists nothing and stats nothing.
    #[test]
    fn a_store_lists_and_stats_nothing() {
        let dir = tempfile::tempdir().unwrap();
        for n in 0..1000 {
            std::fs::write(dir.path().join(art(&format!("{n:032x}"), "t")), [0; 3]).unwrap();
        }
        let (store, watch) = watched(dir.path());
        store.load();
        let read = || {
            (
                watch.listings.load(Ordering::SeqCst),
                watch.stats.load(Ordering::SeqCst),
            )
        };
        assert_eq!(read(), (1, 1000), "read once at the start");
        store.store(A, COVER, "a1", b"new", || Ok(())).unwrap();
        store.store(A, COVER, "a2", b"replaced", || Ok(())).unwrap();
        assert_eq!(read(), (1, 1000), "a store and a replacement read nothing");
        agrees(&store, dir.path(), "after the stores");
    }

    /// RUY-1442 criterion: after each change, a failed one too, the memory equals a fresh read of
    /// the folder.
    #[test]
    fn the_memory_equals_a_fresh_read_after_every_change() {
        let dir = tempfile::tempdir().unwrap();
        let folder = dir.path();
        std::fs::write(folder.join("odd"), [0; 7]).unwrap();
        plant(
            folder,
            &ruya_ids::art_temp_name(B, COVER, "cut").unwrap(),
            1,
        );
        let (store, watch) = watched(folder);
        let set = |flag: &AtomicBool, on| flag.store(on, Ordering::SeqCst);
        store.load();
        agrees(&store, folder, "the start");
        store.store(A, COVER, "a1", &[1; 10], || Ok(())).unwrap();
        agrees(&store, folder, "a store");
        store.store(A, COVER, "a2", &[1; 20], || Ok(())).unwrap();
        agrees(&store, folder, "a replacement");
        store.store(B, COVER, "b1", &[1; 5], || Ok(())).unwrap();
        agrees(&store, folder, "a store over a temporary file");
        set(&watch.fail_remove, true);
        // The failed write's temporary file cannot be removed either.
        set(&watch.fail_write, true);
        assert!(store.store(A, COVER, "a3", &[1; 30], || Ok(())).is_err());
        agrees(&store, folder, "a failed write");
        assert_eq!(
            cover(&store.tokens().unwrap(), A),
            "a2",
            "the old art stays"
        );
        set(&watch.fail_write, false);
        store.store(A, COVER, "a4", &[1; 40], || Ok(())).unwrap();
        agrees(&store, folder, "a replacement whose old file stays");
        assert_eq!(cover(&store.tokens().unwrap(), A), "a4");
        assert_eq!(store.remove(&[B.to_owned()]), Err(Status::Failed));
        agrees(&store, folder, "a failed removal");
        assert_eq!(store.delete_all().1, Err(Status::Failed));
        agrees(&store, folder, "a failed DeleteArtwork");
        set(&watch.fail_remove, false);
        store.remove(&[A.to_owned()]).unwrap();
        agrees(&store, folder, "a removal");
        assert_eq!(names(folder), [art(B, "b1"), "odd".to_owned()]);
        store.sweep(Some(&HashSet::new()));
        agrees(&store, folder, "the sweep");
        store.store(A, COVER, "a5", &[1; 10], || Ok(())).unwrap();
        assert_eq!(store.delete_all(), (changed(&[A]), Ok(())));
        agrees(&store, folder, "DeleteArtwork");
        assert!(names(folder).is_empty());
    }

    /// ADR-048 A36 point 10: the art is gone and the folder flushed, once, before the index write
    /// runs, and the writer lock is held until it ends.
    #[test]
    fn the_art_goes_before_the_write_under_the_writer_lock() {
        let dir = tempfile::tempdir().unwrap();
        for name in [art(A, "a1"), art(A, "a2"), art(B, "b1")] {
            plant(dir.path(), &name, 1);
        }
        let (store, watch) = watched(dir.path());
        store.load();
        let seen = store.removed_first(&[A.to_owned()], || {
            assert_eq!(names(dir.path()), [art(B, "b1")]);
            assert_eq!(watch.flushes.load(Ordering::SeqCst), 1);
            assert_eq!(cover(&store.tokens().unwrap(), A), "");
            store.writer.try_lock().is_err()
        });
        assert!(seen, "the lock was free during the write");
        assert_eq!(watch.flushes.load(Ordering::SeqCst), 1);
        agrees(&store, dir.path(), "after the write");
        store.store(A, COVER, "a3", b"new", || Ok(())).unwrap();
    }

    /// A36 point 10: art that cannot be removed, a folder that is not there or does not open, and a
    /// poisoned lock do not stop the index write.
    #[test]
    fn the_write_runs_whatever_becomes_of_the_art() {
        let dir = tempfile::tempdir().unwrap();
        plant(dir.path(), &art(A, "a1"), 1);
        let ids = [A.to_owned()];
        let (store, watch) = watched(dir.path());
        store.load();
        watch.fail_remove.store(true, Ordering::SeqCst);
        assert_eq!(store.removed_first(&ids, || 7), 7);
        assert_eq!(
            cover(&store.tokens().unwrap(), A),
            "a1",
            "it is still there"
        );

        let missing = store_in(&dir.path().join("none"));
        assert_eq!(missing.removed_first(&ids, || 7), 7);

        let shut: OpenFolder = Box::new(|| Err(io::Error::other("the disk failed")));
        let free = Box::new(|| Ok(u64::MAX));
        let shut = ArtStore::with(shut, Path::new("/nonexistent"), ART_QUOTA, free);
        assert_eq!(shut.removed_first(&ids, || 7), 7);

        crate::testsupport::crashed(|| {
            store.removed_first(&ids, || panic!("the process dies"));
        });
        assert!(store.writer.is_poisoned());
        assert_eq!(store.removed_first(&ids, || 7), 7);
    }

    /// Delete's removal: every file of the entries named (art, older, temporary),
    /// nothing of another entry and no odd name; the tokens are read again.
    #[test]
    fn remove_takes_every_file_of_the_entries_named_only() {
        let dir = tempfile::tempdir().unwrap();
        for name in [
            art(A, "a1"),
            art(A, "a2"),
            ruya_ids::art_temp_name(A, COVER, "a3").unwrap(),
            art(B, "b1"),
            "odd".to_owned(),
        ] {
            plant(dir.path(), &name, 1);
        }
        let store = store_in(dir.path());
        store.load();
        assert_eq!(cover(&store.tokens().unwrap(), A), "a2");
        store.remove(&[A.to_owned()]).unwrap();
        assert_eq!(names(dir.path()), [art(B, "b1"), "odd".to_owned()]);
        assert_eq!(cover(&store.tokens().unwrap(), A), "");
        assert_eq!(cover(&store.tokens().unwrap(), B), "b1");
        // No art folder (a development machine): nothing to remove.
        let missing = store_in(&dir.path().join("none"));
        assert_eq!(missing.remove(&[A.to_owned()]), Ok(()));
    }

    /// DeleteArtwork: every art and temporary file goes, the entries that had art are told; an odd
    /// name stays for the sweep.
    #[test]
    fn delete_all_removes_every_art_file_and_names_its_entries() {
        let dir = tempfile::tempdir().unwrap();
        for name in [
            art(A, "a1"),
            art(A, "a2"),
            art(B, "b1"),
            ruya_ids::art_file_name(B, ArtRole::Snap, "b1").unwrap(),
            ruya_ids::art_temp_name(B, COVER, "b2").unwrap(),
            ruya_ids::art_file_name(C, ArtRole::Title, "c1").unwrap(),
            "odd".to_owned(),
        ] {
            plant(dir.path(), &name, 1);
        }
        let store = store_in(dir.path());
        store.load();
        let (entries, done) = store.delete_all();
        assert_eq!(done, Ok(()));
        let behind = vec![C.to_owned()];
        let want = ChangedIds {
            behind,
            ..changed(&[A, B])
        };
        assert_eq!(entries, want, "each in one array");
        assert_eq!(names(dir.path()), ["odd"]);
        assert_eq!(*store.tokens().unwrap(), Tokens::default());
        assert_eq!(
            store.delete_all(),
            (ChangedIds::default(), Ok(())),
            "nothing left"
        );
    }

    /// RUY-2119: what the sweep and DeleteArtwork take for a cut write is what ruya-fs leaves.
    #[test]
    fn the_temporary_name_is_the_one_ruya_fs_writes_under() {
        assert_eq!(
            ruya_fs::temp_name(art(A, "a1").as_ref()),
            *ruya_ids::art_temp_name(A, COVER, "a1").unwrap()
        );
    }

    /// The store writes the final name and no temporary file, and replaces the entry's older art.
    #[test]
    fn a_stored_file_replaces_the_entrys_older_art() {
        let dir = tempfile::tempdir().unwrap();
        plant(dir.path(), &art(A, "old"), 1);
        plant(dir.path(), &art(B, "keep"), 1);
        let store = store_in(dir.path());
        store.load();
        store.store(A, COVER, "new", b"RIFF", || Ok(())).unwrap();
        assert_eq!(names(dir.path()), [art(A, "new"), art(B, "keep")]);
        assert_eq!(
            std::fs::read(dir.path().join(art(A, "new"))).unwrap(),
            b"RIFF"
        );
        assert_eq!(cover(&store.tokens().unwrap(), A), "new");
        let kind = |e: StoreError| match e {
            StoreError::Io(e) => e.kind(),
            other => panic!("{other}"),
        };
        for (entry, token) in [("../x", "a"), (A, "A"), (A, "")] {
            let err = store
                .store(entry, COVER, token, b"x", || Ok(()))
                .unwrap_err();
            assert_eq!(kind(err), io::ErrorKind::InvalidInput, "{entry} {token}");
        }
        let missing = store_in(&dir.path().join("none"));
        assert_eq!(
            kind(missing.store(A, COVER, "t", b"x", || Ok(())).unwrap_err()),
            io::ErrorKind::NotFound
        );
    }

    /// RUY-1797: a store never reuses the entry's current token (a reader's cache would serve the
    /// old art); a refused precondition writes nothing and removes nothing.
    #[test]
    fn a_store_refuses_the_current_token_and_a_refused_precondition() {
        let dir = tempfile::tempdir().unwrap();
        let store = store_in(dir.path());
        store.store(A, COVER, "one", b"first", || Ok(())).unwrap();
        let again = store
            .store(A, COVER, "one", b"second", || Ok(()))
            .unwrap_err();
        assert!(
            matches!(&again, StoreError::Io(e) if e.kind() == io::ErrorKind::InvalidInput),
            "{again}"
        );
        assert_eq!(
            std::fs::read(dir.path().join(art(A, "one"))).unwrap(),
            b"first"
        );
        let refused = store
            .store(A, COVER, "two", b"second", || {
                Err("the entry is gone".into())
            })
            .unwrap_err();
        assert!(matches!(refused, StoreError::Refused(_)), "{refused}");
        assert_eq!(
            names(dir.path()),
            [art(A, "one")],
            "nothing written or removed"
        );
        assert_eq!(cover(&store.tokens().unwrap(), A), "one");
    }

    /// Criterion: over the quota or below the reserve the store refuses (Full), runs no
    /// precondition, writes nothing and removes nothing (no eviction).
    #[test]
    fn over_the_quota_or_below_the_reserve_nothing_is_stored_or_removed() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join(art(B, "old")), [0u8; 100]).unwrap();
        let reserve = ruya_ids::ROM_RESERVE_BYTES;
        let cases: [(u64, u64, bool); 4] = [
            (110, reserve + 10, true), // 100 + 10 = the quota; the reserve kept exactly
            (109, reserve + 10, false), // one byte over the quota
            (1000, reserve + 9, false), // one byte below the reserve
            (1000, u64::MAX, true),
        ];
        for (n, (quota, free, fits)) in cases.into_iter().enumerate() {
            let store = store_with(dir.path(), all(quota), Box::new(move || Ok(free)));
            let asked = std::cell::Cell::new(false);
            let token = format!("t{n}");
            let done = store.store(A, COVER, &token, &[0u8; 10], || {
                asked.set(true);
                Ok(())
            });
            if fits {
                done.unwrap();
                assert!(asked.get());
                std::fs::remove_file(dir.path().join(art(A, &token))).unwrap();
            } else {
                assert!(matches!(done, Err(StoreError::Full(_))), "case {n}");
                assert!(!asked.get(), "case {n}: no precondition after no room");
            }
            assert_eq!(
                names(dir.path()),
                [art(B, "old")],
                "case {n}: nothing else removed"
            );
        }
        let no_statvfs = Box::new(|| Err(io::Error::other("no statvfs")));
        let unknown = store_with(dir.path(), ART_QUOTA, no_statvfs);
        assert!(matches!(
            unknown.store(A, COVER, "u", b"x", || Ok(())),
            Err(StoreError::Full(_))
        ));
    }

    /// RUY-1952 (A35 points 11 and 12): a snap, a title picture and a cover of one entry are files of
    /// their own; a new one replaces the one of its role, and every removal takes all three.
    #[test]
    fn the_three_roles_are_stored_apart_and_removed_together() {
        let dir = tempfile::tempdir().unwrap();
        let folder = dir.path();
        let (store, _) = watched(folder);
        store.load();
        let fill = |token: &str| {
            for id in [A, B] {
                for role in ArtRole::ALL {
                    store.store(id, role, token, b"x", || Ok(())).unwrap();
                }
            }
        };
        let left = |ids: &[&str], token| {
            let of = |id: &&str| ArtRole::ALL.map(|r| ruya_ids::art_file_name(id, r, token));
            let mut want: Vec<_> = ids.iter().flat_map(of).flatten().collect();
            want.sort();
            assert_eq!(names(folder), want);
            agrees(&store, folder, "the files left");
        };
        fill("a1");
        left(&[A, B], "a1");
        fill("a2");
        left(&[A, B], "a2");
        store.remove(&[A.to_owned()]).unwrap();
        left(&[B], "a2");
        fill("a3");
        store.removed_first(&[B.to_owned()], || ());
        left(&[A], "a3");
        fill("a4");
        store.sweep(Some(&HashSet::from([B.to_owned()])));
        left(&[B], "a4");
        fill("a5");
        assert_eq!(store.delete_all(), (changed(&[A, B]), Ok(())));
        left(&[], "");
    }

    /// RUY-1952 criterion (A35 point 11): past the snaps' quota a snap is refused and a cover still
    /// stored; there is room again when files were removed, not when the folder only grew.
    #[test]
    fn a_snap_has_its_own_quota() {
        assert_eq!((ART_QUOTA.all, ART_QUOTA.behind), (4 << 30, 3 << 30));
        let dir = tempfile::tempdir().unwrap();
        let quota = Quota {
            all: 100,
            behind: 30,
        };
        let store = store_with(dir.path(), quota, Box::new(|| Ok(u64::MAX)));
        store.load();
        let (cover, snap) = (ArtRole::Cover, ArtRole::Snap);
        let put = |id, role, token| store.store(id, role, token, &[0; 10], || Ok(()));
        put(A, cover, "c1").unwrap();
        put(A, snap, "s1").unwrap();
        put(B, cover, "c1").unwrap();
        assert!(store.room_behind());
        for role in [snap, ArtRole::Title] {
            let full = put(B, role, "s1").unwrap_err();
            assert!(matches!(full, StoreError::FullBehind(_)), "{full}");
        }
        assert!(!store.room_behind());
        put(B, cover, "c2").unwrap();
        assert!(!store.room_behind(), "as full as before");
        store.remove(&[A.to_owned()]).unwrap();
        assert!(store.room_behind());
        put(B, snap, "s1").unwrap();
        // Past the folder's quota, for a snap too, there is no room for anything.
        let full = store.store(A, snap, "big", &[0; 90], || Ok(()));
        assert!(matches!(full, Err(StoreError::Full(_))));
    }

    /// The start's sweep: temporary and older files always; the art of entries the index does not
    /// name and odd names only with a clean index.
    #[test]
    fn the_sweep_keeps_all_art_when_the_index_did_not_read_cleanly() {
        let dir = tempfile::tempdir().unwrap();
        let planted = [
            (art(A, "old"), 1),
            (art(A, "new"), 2),
            (art(B, "orphan"), 1),
            (ruya_ids::art_temp_name(A, COVER, "cut").unwrap(), 1),
            ("odd".to_owned(), 1),
        ];
        for (name, secs) in &planted {
            plant(dir.path(), name, *secs);
        }
        let store = store_in(dir.path());
        store.load();
        let swept = store.sweep(None);
        assert_eq!(
            swept,
            Swept {
                stale: 2,
                unlisted: 0
            }
        );
        assert_eq!(
            names(dir.path()),
            [art(A, "new"), art(B, "orphan"), "odd".to_owned()],
            "no index: every art file stays"
        );
        let index = HashSet::from([A.to_owned()]);
        let swept = store.sweep(Some(&index));
        assert_eq!(
            swept,
            Swept {
                stale: 0,
                unlisted: 2
            }
        );
        assert_eq!(names(dir.path()), [art(A, "new")]);
        assert_eq!(
            store_in(&dir.path().join("none")).sweep(Some(&index)),
            Swept::default()
        );
    }

    /// OpenArt's lookup and reply, with a fake opener (ADR-048 A33): a batch answers the entries
    /// whose art opened, each once in the order asked, with the token its file was named by; the
    /// others are left out, and with none left it is `Ok` and empty. Any other status has no fd
    /// (RUY-1826), and an opener that gives anything but one answer per file is refused.
    #[test]
    fn open_art_answers_the_covers_that_open() {
        /// The fd is the path; a path ending in `refuse` does not open. `View` has no view,
        /// `Twice` gives one answer too many.
        #[derive(Clone, Copy)]
        enum Fake {
            Open { refuse: &'static str },
            View,
            Twice,
        }
        impl Opener for Fake {
            type Fd = PathBuf;
            fn open_each(&self, paths: &[PathBuf]) -> Result<Vec<Result<PathBuf, String>>, String> {
                let all = |refuse: &str| {
                    let one = |p: &PathBuf| match p.to_string_lossy().ends_with(refuse) {
                        true => Err("a link; links are not followed".to_owned()),
                        false => Ok(p.clone()),
                    };
                    paths.iter().map(one).collect::<Vec<_>>()
                };
                match self {
                    Fake::Open { refuse } => Ok(all(refuse)),
                    Fake::View => Err("/run/ruya-gamedata/art: not there".into()),
                    Fake::Twice => Ok([all("-"), all("-")].concat()),
                }
            }
        }
        const OPEN: Fake = Fake::Open { refuse: "-" };
        let (c, d) = ("c".repeat(32), "d".repeat(32));
        let systems = crate::index::tests::systems();
        let entry = |id: &str| {
            format!(
                r#"{{"id": "{id}", "system": "nes", "title": "T", "discs": 1, "added": 1,
                   "members": [{{"name": "T.nes", "size": 1, "sha1": "{}"}}]}}"#,
                id.chars().next().unwrap().to_string().repeat(40)
            )
        };
        let text = format!(
            r#"{{"version": 1, "entries": [{}, {}, {}]}}"#,
            entry(A),
            entry(B),
            entry(&c)
        );
        let (index, _) = Index::parse(&text, &systems).unwrap();
        let collection = Collection::new(systems.clone(), Ok(index));
        // A and C have art, B has none, D is no entry (its file is not served either).
        let files = [art(A, "t1"), art(&c, "t3"), art(&d, "t4")].map(|n| (OsString::from(n), 1));
        let (tokens, _) = classify(files, &|_| None);
        let opened = |col: &Collection, fake: Fake, ids: &[&str]| {
            let ids = ids.iter().map(|id| (*id).to_owned()).collect();
            reply(&fake, covers(col, &tokens, ids))
        };
        let a = (A.to_owned(), "t1".to_owned(), PathBuf::from(art(A, "t1")));
        let third = (c.clone(), "t3".to_owned(), PathBuf::from(art(&c, "t3")));
        let none = |status: Status| (status, Vec::new());
        assert_eq!(
            opened(&collection, OPEN, &[&c, B, &d, A, &c]),
            (Status::Ok, vec![third, a.clone()]),
            "in the order asked, the repeated one once"
        );
        assert_eq!(
            opened(&collection, Fake::Open { refuse: "t3.webp" }, &[&c, A]),
            (Status::Ok, vec![a]),
            "one that does not open is left out"
        );
        assert_eq!(
            opened(&collection, Fake::Open { refuse: ".webp" }, &[&c, A]),
            none(Status::Ok)
        );
        assert_eq!(opened(&collection, OPEN, &[B, &d]), none(Status::Ok));
        let many = vec![A; ruya_ids::MAX_ART_IDS + 1];
        for bad in [&[][..], &[A, "../x"], &[A, ""], &many] {
            assert_eq!(
                opened(&collection, OPEN, bad),
                none(Status::InvalidArgument),
                "{bad:?}"
            );
        }
        assert_eq!(opened(&collection, Fake::View, &[A]), none(Status::Failed));
        assert_eq!(opened(&collection, Fake::Twice, &[A]), none(Status::Failed));
        let broken = Collection::new(systems, Err("garbled".into()));
        assert_eq!(opened(&broken, OPEN, &[A]), none(Status::Failed));
    }

    /// The token names the bytes (ADR-048 A33 point 3): art stored after a caller read the old
    /// token is answered under the new one, by the file of that name.
    #[test]
    fn a_replaced_cover_is_answered_with_its_new_token() {
        let dir = tempfile::tempdir().unwrap();
        let store = store_in(dir.path());
        let systems = crate::index::tests::systems();
        let text = format!(
            r#"{{"version": 1, "entries": [{{"id": "{A}", "system": "nes", "title": "T",
               "discs": 1, "added": 1, "members": [{{"name": "T.nes", "size": 1,
               "sha1": "{}"}}]}}]}}"#,
            "a".repeat(40)
        );
        let (index, _) = Index::parse(&text, &systems).unwrap();
        let collection = Collection::new(systems, Ok(index));
        for (token, bytes) in [("old", b"old bytes"), ("new", b"new bytes")] {
            store.store(A, COVER, token, bytes, || Ok(())).unwrap();
            let found = covers(&collection, &store.tokens().unwrap(), vec![A.to_owned()]).unwrap();
            assert_eq!(found.len(), 1);
            assert_eq!(found[0].token, token);
            assert_eq!(
                std::fs::read(dir.path().join(&found[0].path)).unwrap(),
                bytes
            );
        }
    }
}

/// Linux only (CI and the lead's WSL run them; this Windows host only type-checks them).
#[cfg(all(test, target_os = "linux"))]
mod linux_tests {
    use super::tests::{art, A, COVER};
    use super::*;
    use crate::index::tests::systems;
    use crate::index::Index;
    use rustix::fs::{self as rfs, Mode};
    use ruya_fd_door::fdrule::{may_leave, FileKind, FileStat};
    use std::os::unix::fs::{symlink, MetadataExt, PermissionsExt};

    /// The stored file is 0640 under the unit's umask 077 (the mode is set on the descriptor).
    #[test]
    fn a_stored_file_is_0640_under_umask_077() {
        let dir = tempfile::tempdir().unwrap();
        let old = rustix::process::umask(Mode::from_raw_mode(0o077));
        let stored = super::tests::store_in(dir.path()).store(A, COVER, "t", b"x", || Ok(()));
        rustix::process::umask(old);
        stored.unwrap();
        let mode = std::fs::metadata(dir.path().join(art(A, "t")))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(mode & 0o7777, ART_FILE_MODE);
    }

    /// A link, a group- or other-writable file and a FIFO in the art folder named as the entry's
    /// art are each refused by the fd door: left out of the answer, never an fd.
    #[test]
    fn a_link_a_writable_file_or_a_fifo_is_left_out() {
        let index_text = format!(
            r#"{{"version": 1, "entries": [{{"id": "{A}", "system": "nes", "title": "T",
               "discs": 1, "added": 1, "members": [{{"name": "T.nes", "size": 1,
               "sha1": "{}"}}]}}]}}"#,
            "a".repeat(40)
        );
        let (index, _) = Index::parse(&index_text, &systems()).unwrap();
        let collection = Collection::new(systems(), Ok(index));
        let target = tempfile::NamedTempFile::new().unwrap();
        type Planter<'a> = (&'a str, Box<dyn Fn(&Path) + 'a>);
        let planters: [Planter; 3] = [
            (
                "link",
                Box::new(|p: &Path| symlink(target.path(), p).unwrap()),
            ),
            (
                "writable",
                Box::new(|p: &Path| {
                    std::fs::write(p, b"x").unwrap();
                    std::fs::set_permissions(p, std::fs::Permissions::from_mode(0o666)).unwrap();
                }),
            ),
            (
                "fifo",
                Box::new(|p: &Path| {
                    rfs::mknodat(
                        rfs::CWD,
                        p,
                        rfs::FileType::Fifo,
                        Mode::from_raw_mode(0o640),
                        0,
                    )
                    .unwrap();
                }),
            ),
        ];
        let opened = |plant: &dyn Fn(&Path)| {
            let dir = tempfile::tempdir().unwrap();
            let file = dir.path().join(art(A, "t"));
            plant(&file);
            let store = ArtStore::new(dir.path(), dir.path());
            store.load();
            let tokens = store.tokens().unwrap();
            assert_eq!(tokens.of(A, COVER), "t", "listed");
            let found = covers(&collection, &tokens, vec![A.to_owned()]);
            let meta = std::fs::symlink_metadata(&file).unwrap();
            let (status, art) = reply(store.view(), found);
            assert_eq!(status, Status::Ok);
            (art.len(), meta)
        };
        // The positive control (the review of round 1): a good 0640 file opens through the same
        // view, so the refusals below are the rule's and not every open failing. It opens when the
        // kernel reports unique mount ids and the fd rule lets the test's uid own it (a CI runner
        // is uid 1001, an app uid: there it is refused, as the rule says; open.rs's cases hold
        // each reason exactly). Without unique mount ids every open is refused and the refusals
        // below prove nothing, so the case ends, as open.rs's `checked` does.
        let (good, meta) = opened(&|p: &Path| {
            std::fs::write(p, b"x").unwrap();
            std::fs::set_permissions(p, std::fs::Permissions::from_mode(0o640)).unwrap();
        });
        let rule = may_leave(&FileStat {
            kind: FileKind::Regular,
            mode: meta.mode() & 0o7777,
            uid: meta.uid(),
        });
        let mounts = ruya_fs::unique_mount_ids();
        assert_eq!(
            good,
            usize::from(mounts && rule.is_ok()),
            "a good 0640 file (rule {rule:?}, unique mount ids {mounts})"
        );
        if !mounts {
            return;
        }
        for (what, plant) in planters {
            assert_eq!(opened(&*plant).0, 0, "{what}");
        }
        // A view that is not there is no answer at all (ADR-048 A33 point 2).
        let store = ArtStore::new(Path::new("/nonexistent"), Path::new("/nonexistent"));
        let found = vec![Cover {
            id: A.to_owned(),
            token: "t".to_owned(),
            path: art(A, "t").into(),
        }];
        assert!(matches!(
            reply(store.view(), Ok(found)),
            (Status::Failed, art) if art.is_empty()
        ));
    }
}
