//! The box art store (ADR-048 A14 and B10, RUY-1796; RUY-1450's decisions). One WebP file per
//! entry in the art folder [`ART_DIR`] (tmpfiles.d 2750 ruya-gamedata:ruya-shell: the setgid folder
//! gives each file the group ruya-shell, which reads it; nobody else does), named
//! `<entry-id>-<token>.webp` by `ruya_ids::art_file_name`, the one name rule. The token is a
//! version: a new file of an entry has a new name, so a reader's cache never serves the old art for
//! it. The folder is outside the collection (`roms/`, private state) and the service's state
//! (`gamedata/`); art is rebuildable, so this module lists the folder freely.
//!
//! **Tokens** ([`Tokens`], served as the records' `art`): read from the folder's names once when the
//! index loads ([`ArtStore::load`]) and again after each change this module makes, never per record.
//! An entry with several files (a write cut short before the old file was removed) has the newest by
//! mtime as its art ([`classify`]; the start's [`sweep`] removes the others). A name of any other
//! form is never served.
//!
//! **Writes** ([`ArtStore::store`]): a hidden temporary name (`ruya_ids::art_temp_name`), created
//! exclusively, set to [`ART_FILE_MODE`] on its descriptor (the unit's `UMask=0077` would leave it
//! 0600; never a setgid mode: `RestrictSUIDSGID`), written, flushed, renamed into place, the folder
//! flushed, then the entry's older files removed. One change of the folder at a time
//! ([`ArtStore`]'s writer lock); readers never take it. Its one writer is the cover fetch
//! (`covers.rs`, RUY-1797), which passes a precondition that [`ArtStore::store`] runs under that
//! lock, after the room check ([`room`]: at most [`ART_QUOTA`] in the folder, the free space above
//! `ruya_ids::ROM_RESERVE_BYTES`; refused and logged, nothing evicted), so a Delete, a FixMatch or
//! artwork turned off during a fetch leaves no file.
//!
//! **Removals**: Delete removes the art of the entries it removed, a FixMatch of `match` or
//! `system` the art of its entry (`manage.rs`), DeleteArtwork every art file ([`ArtStore::delete_all`]),
//! and the start's [`sweep`] the temporary files, the older files of an entry and, only when the
//! index read cleanly, every file that is not the art of an entry of the index.
//!
//! **OpenArt** ([`covers`], then [`reply`]; up to `ruya_ids::MAX_ART_IDS` entries, ADR-048 A33):
//! through the read-only view [`ART_VIEW_DIR`] by the fd door's one opener (`open.rs`,
//! `fdrule::may_leave`), so a link, a FIFO or a group- or other-writable file is refused and each fd
//! is read-only on a read-only mount. `ok` carries the entries whose art opened, each with the token
//! its file was named by, every other status none (never a placeholder, RUY-1826).

use std::collections::BTreeMap;
use std::ffi::OsString;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, RwLock, RwLockReadGuard};
use std::time::SystemTime;

use crate::collection::{Collection, Opener};
use crate::fsio::{free_bytes, poisoned, FreeBytes};
use crate::index::Index;
use crate::open::ViewOpener;
use crate::status::Status;

/// The art folder (tmpfiles.d/ruyaos.conf, 2750 ruya-gamedata:ruya-shell; the unit's
/// `ReadWritePaths=`).
pub const ART_DIR: &str = ruya_ids::ART_DIR;
/// The service's read-only view of it (the unit's `BindReadOnlyPaths=`), which OpenArt opens through.
pub const ART_VIEW_DIR: &str = "/run/ruya-gamedata/art";
/// The mode of an art file: the owner writes, the group ruya-shell reads (the folder's setgid
/// bit gives the group).
pub const ART_FILE_MODE: u32 = 0o640;

/// Each entry's art token, as the records serve it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Tokens(BTreeMap<String, String>);

impl Tokens {
    /// The token of `entry`'s art; "" when it has none.
    pub fn of(&self, entry: &str) -> &str {
        self.0.get(entry).map_or("", String::as_str)
    }

    /// The entries that have art, in id order.
    pub fn entries(&self) -> impl Iterator<Item = &str> {
        self.0.keys().map(String::as_str)
    }
}

/// What the art folder holds, read from its names ([`classify`]).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Found {
    /// Each entry's art: the token of its newest file.
    pub tokens: Tokens,
    /// The other files of an entry that has several (each an art file name), sorted.
    pub older: Vec<String>,
    /// Temporary files a write left (`ruya_ids::is_art_temp_name`), sorted.
    pub temps: Vec<String>,
    /// Every other name, sorted: never served.
    pub odd: Vec<OsString>,
}

/// The art in a folder of `names`. `modified` (the mtime of a name, `None` when it cannot be read)
/// is asked only about the files of an entry that has several: the newest is its art (no mtime is
/// the oldest; the same mtime, the greater token).
pub fn classify(
    names: impl IntoIterator<Item = OsString>,
    modified: &dyn Fn(&str) -> Option<SystemTime>,
) -> Found {
    let mut found = Found::default();
    let mut by_entry: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for name in names {
        let Some(text) = name.to_str() else {
            found.odd.push(name);
            continue;
        };
        if let Some((entry, token)) = ruya_ids::parse_art_file_name(text) {
            by_entry
                .entry(entry.to_owned())
                .or_default()
                .push(token.to_owned());
        } else if ruya_ids::is_art_temp_name(text) {
            found.temps.push(text.to_owned());
        } else {
            found.odd.push(name);
        }
    }
    for (entry, tokens) in by_entry {
        let mut dated: Vec<(Option<SystemTime>, String)> = if tokens.len() == 1 {
            tokens.into_iter().map(|t| (None, t)).collect()
        } else {
            tokens
                .into_iter()
                .map(|t| (file_name(&entry, &t).and_then(|n| modified(&n)), t))
                .collect()
        };
        dated.sort();
        let Some((_, newest)) = dated.pop() else {
            continue;
        };
        found
            .older
            .extend(dated.iter().filter_map(|(_, t)| file_name(&entry, t)));
        found.tokens.0.insert(entry, newest);
    }
    found.older.sort();
    found.temps.sort();
    found.odd.sort();
    found
}

/// The file name of a parsed entry and token (both checked already).
fn file_name(entry: &str, token: &str) -> Option<String> {
    ruya_ids::art_file_name(entry, token)
}

/// The entry an art file or a temporary file is of.
fn entry_of(name: &str) -> Option<&str> {
    let art = name.strip_prefix('.').unwrap_or(name);
    ruya_ids::parse_art_file_name(art).map(|(entry, _)| entry)
}

/// Every name in the folder, and the mtime of a regular file (opened without following a link;
/// a link, a FIFO or a folder has none).
fn read_folder(dir: &ruya_fs::Dir) -> io::Result<Found> {
    let names = dir.entries(Path::new(""))?.into_iter().map(|(n, _)| n);
    Ok(classify(names, &|name| {
        dir.open_file(Path::new(name))
            .ok()?
            .metadata()
            .ok()?
            .modified()
            .ok()
    }))
}

/// The art folder, or `None` when it is not there (a development machine; the image makes it).
fn open_folder(folder: &Path) -> io::Result<Option<ruya_fs::Dir>> {
    match ruya_fs::Dir::open(folder) {
        Ok(dir) => Ok(Some(dir)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    }
}

/// Remove each of `names` (one name in the folder; a link is removed, never followed); the first
/// error after trying them all.
fn remove_names<'a>(
    dir: &ruya_fs::Dir,
    names: impl IntoIterator<Item = &'a Path>,
) -> io::Result<()> {
    let mut first = None;
    for name in names {
        if let Err(e) = dir.remove(name, 0) {
            eprintln!("ruya-gamedata: art: {} not removed: {e}", name.display());
            first.get_or_insert(e);
        }
    }
    first.map_or(Ok(()), Err)
}

/// The art folder as the service holds it: its tokens in memory, its changes one at a time.
pub struct ArtStore {
    folder: PathBuf,
    /// OpenArt's opener, through the read-only view (Linux only).
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    view: ViewOpener,
    tokens: RwLock<Tokens>,
    /// One change of the folder at a time, held across its I/O; readers never take it. In the
    /// service's lock order (`collection.rs`) after `Shared::job` and before `Shared::writer`
    /// and the collection's lock.
    writer: Mutex<()>,
    /// The most bytes the folder holds ([`ART_QUOTA`]).
    quota: u64,
    /// The bytes free on the folder's file system (`fsio::free_bytes`).
    free: FreeBytes,
}

impl ArtStore {
    /// The store of the art folder `folder` and its read-only view `view`; no token until
    /// [`Self::load`]. Its room is [`ART_QUOTA`] and the folder's free space.
    pub fn new(folder: &Path, view: &Path) -> ArtStore {
        let of = folder.to_path_buf();
        ArtStore::with_room(folder, view, ART_QUOTA, Box::new(move || free_bytes(&of)))
    }

    /// [`Self::new`] with another quota and free space (tests).
    pub fn with_room(folder: &Path, view: &Path, quota: u64, free: FreeBytes) -> ArtStore {
        ArtStore {
            folder: folder.to_path_buf(),
            view: ViewOpener::new(view),
            tokens: RwLock::new(Tokens::default()),
            writer: Mutex::new(()),
            quota,
            free,
        }
    }

    /// OpenArt's opener.
    pub fn view(&self) -> &ViewOpener {
        &self.view
    }

    /// The tokens under a read lock (`Failed` when a panic poisoned it).
    pub fn tokens(&self) -> Result<RwLockReadGuard<'_, Tokens>, Status> {
        self.tokens.read().map_err(poisoned)
    }

    /// Read the tokens from the folder (when the index loads): one listing, swapped in under the
    /// write lock. A folder that is not there holds none; one that does not read keeps the tokens
    /// as they were (logged).
    pub fn load(&self) {
        match open_folder(&self.folder).and_then(|dir| dir.map(|d| read_folder(&d)).transpose()) {
            Ok(found) => self.set(found.map(|f| f.tokens).unwrap_or_default()),
            Err(e) => eprintln!(
                "ruya-gamedata: art: {} not read, the art served is unchanged: {e}",
                self.folder.display()
            ),
        }
    }

    fn set(&self, tokens: Tokens) {
        match self.tokens.write() {
            Ok(mut t) => *t = tokens,
            Err(_) => eprintln!("ruya-gamedata: art: the tokens' lock is poisoned"),
        }
    }

    fn change<T>(&self, change: impl FnOnce(Option<&ruya_fs::Dir>) -> T) -> Result<T, Status> {
        let _writer = self.writer.lock().map_err(poisoned)?;
        let dir = open_folder(&self.folder).map_err(|e| {
            eprintln!(
                "ruya-gamedata: art: {} does not open: {e}",
                self.folder.display()
            );
            Status::Failed
        })?;
        let done = change(dir.as_ref());
        self.load();
        Ok(done)
    }

    /// Remove every file of the entries `ids` (their art, older and temporary files), then read
    /// the tokens again: Delete's and FixMatch's (`manage.rs`). `Failed` (logged) when the folder
    /// does not open or a file is not removed.
    pub fn remove(&self, ids: &[String]) -> Result<(), Status> {
        if ids.is_empty() {
            return Ok(());
        }
        self.change(|dir| {
            let Some(dir) = dir else { return Ok(()) };
            let names = dir.entries(Path::new("")).map_err(|e| {
                eprintln!("ruya-gamedata: art: the folder is not read: {e}");
                Status::Failed
            })?;
            let of_ids: Vec<PathBuf> = names
                .into_iter()
                .filter_map(|(n, _)| n.into_string().ok())
                .filter(|n| entry_of(n).is_some_and(|e| ids.iter().any(|id| id == e)))
                .map(PathBuf::from)
                .collect();
            remove_names(dir, of_ids.iter().map(PathBuf::as_path)).map_err(|_| Status::Failed)
        })?
    }

    /// DeleteArtwork: remove every art file and every temporary file (an odd name is left for the
    /// start's sweep), then read the tokens again. The entries whose art was removed, and `Failed`
    /// (logged) when the folder does not read or a file is not removed (what was removed stays
    /// removed and is in the list).
    pub fn delete_all(&self) -> (Vec<String>, Result<(), Status>) {
        let done = self.change(|dir| {
            let Some(dir) = dir else {
                return (Vec::new(), Ok(()));
            };
            let found = match read_folder(dir) {
                Ok(found) => found,
                Err(e) => {
                    eprintln!("ruya-gamedata: art: the folder is not read: {e}");
                    return (Vec::new(), Err(Status::Failed));
                }
            };
            let mut names: Vec<String> = found
                .tokens
                .0
                .iter()
                .filter_map(|(e, t)| file_name(e, t))
                .collect();
            names.extend(found.older.iter().cloned());
            names.extend(found.temps.iter().cloned());
            let removed = remove_names(dir, names.iter().map(Path::new));
            let entries: Vec<String> = found
                .tokens
                .entries()
                .filter(|e| {
                    // Gone now: its art was removed.
                    file_name(e, found.tokens.of(e))
                        .is_some_and(|n| dir.kind(Path::new(&n)).ok().flatten().is_none())
                })
                .map(str::to_owned)
                .collect();
            (entries, removed.map_err(|_| Status::Failed))
        });
        done.unwrap_or_else(|status| (Vec::new(), Err(status)))
    }

    /// Store `bytes` as the art of `entry` with `token` (module docs: a temporary name, 0640 on the
    /// descriptor, flushed, renamed, the folder flushed), then remove the entry's other files and
    /// read the tokens again. Everything is decided under the writer lock, from one listing of the
    /// folder: a `token` that names the entry's file already is refused (`InvalidInput`: a new file
    /// has a new name, so a reader's cache never serves the old art for it); then the room
    /// ([`room`]: the folder's bytes within the quota, the free space above the reserve; else
    /// [`StoreError::Full`], nothing removed); then the caller's `may`, run under the same lock
    /// (else [`StoreError::Refused`]). `may` may take `Shared::writer` and the collection's lock
    /// (`covers.rs` reads the index in it), which come after this writer in the service's lock
    /// order (`collection.rs`); it must not take `Shared::job`. An entry id or a token not of its
    /// form is `InvalidInput`; a folder that is not there, `NotFound`.
    pub fn store(
        &self,
        entry: &str,
        token: &str,
        bytes: &[u8],
        may: impl FnOnce() -> Result<(), String>,
    ) -> Result<(), StoreError> {
        let (Some(name), Some(temp)) = (
            ruya_ids::art_file_name(entry, token),
            ruya_ids::art_temp_name(entry, token),
        ) else {
            return Err(StoreError::Io(io::Error::new(
                io::ErrorKind::InvalidInput,
                "not an entry id and an art token",
            )));
        };
        let stored = self.change(|dir| {
            let dir = dir.ok_or_else(|| io::Error::from(io::ErrorKind::NotFound))?;
            let listed = dir.entries(Path::new(""))?;
            let mut used = 0u64;
            let mut others = Vec::new();
            for (n, kind) in &listed {
                if kind == &ruya_fs::Kind::File {
                    // A file removed since the listing weighs nothing.
                    used = used.saturating_add(dir.stat(Path::new(n)).map_or(0, |m| m.size));
                }
                match n.to_str() {
                    Some(n) if n == name => {
                        return Err(StoreError::Io(io::Error::new(
                            io::ErrorKind::InvalidInput,
                            "the token names the entry's art already",
                        )))
                    }
                    Some(n) if entry_of(n) == Some(entry) => others.push(PathBuf::from(n)),
                    _ => {}
                }
            }
            room(bytes.len() as u64, used, self.quota, (self.free)()).map_err(StoreError::Full)?;
            may().map_err(StoreError::Refused)?;
            write_file(dir, &temp, &name, bytes).inspect_err(|_| {
                let _ = dir.remove(Path::new(&temp), 0);
            })?;
            Ok(remove_names(dir, others.iter().map(PathBuf::as_path))?)
        });
        stored.map_err(|status| {
            StoreError::Io(io::Error::other(format!(
                "the art folder does not open or its lock is poisoned ({})",
                status.as_str()
            )))
        })?
    }
}

/// The most bytes the art folder holds (RUY-1797, ADR-048 A14): a lossless 1024 px WebP is about
/// 330 KB, so 2000 covers are about 650 MB.
pub const ART_QUOTA: u64 = 1 << 30;

/// Why [`ArtStore::store`] wrote nothing.
#[derive(Debug)]
pub enum StoreError {
    /// No room ([`room`]): the art run stops until its next wake (`covers.rs`).
    Full(String),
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
            StoreError::Full(why) => write!(f, "no room: {why}"),
            StoreError::Refused(why) => write!(f, "not stored: {why}"),
            StoreError::Io(e) => write!(f, "not stored: {e}"),
        }
    }
}

/// Whether `len` more bytes fit: the art folder's `used` bytes plus them within `quota`
/// ([`ART_QUOTA`]), and `free` (the file system's, `fsio::free_bytes`) at least them plus the
/// 2 GiB the collection keeps free (`ruya_ids::ROM_RESERVE_BYTES`, the import's rule). A free
/// space that cannot be read is no room (never a guess). The art is never evicted to make room.
pub fn room(len: u64, used: u64, quota: u64, free: io::Result<u64>) -> Result<(), String> {
    if used.saturating_add(len) > quota {
        return Err(format!(
            "the art folder holds {used} bytes, {len} more would pass its quota of {quota}"
        ));
    }
    match free {
        Ok(free) if free >= len.saturating_add(ruya_ids::ROM_RESERVE_BYTES) => Ok(()),
        Ok(free) => Err(format!(
            "{free} bytes are free, {len} more would go below the reserve of {}",
            ruya_ids::ROM_RESERVE_BYTES
        )),
        Err(e) => Err(format!("the free space is not known ({e})")),
    }
}

/// One art file: `temp` created exclusively, [`ART_FILE_MODE`] on the descriptor, `bytes`
/// written and flushed, renamed to `name`, the folder flushed.
fn write_file(dir: &ruya_fs::Dir, temp: &str, name: &str, bytes: &[u8]) -> io::Result<()> {
    dir.remove(Path::new(temp), 0)?;
    let mut file = dir.create_new(temp, ART_FILE_MODE)?;
    ruya_fs::set_file_mode(&file, ART_FILE_MODE)?;
    file.write_all(bytes)?;
    file.sync_all()?;
    drop(file);
    dir.rename(Path::new(temp), dir, Path::new(name))?;
    dir.sync()
}

/// One entry's art as OpenArt's lookup found it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cover {
    pub id: String,
    pub token: String,
    /// The file below the art folder, named by the two.
    pub path: PathBuf,
}

/// OpenArt's lookup (no I/O): the art of each entry of `ids`, in their order, each once; an id no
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
            let token = tokens.of(&id).to_owned();
            let path = PathBuf::from(file_name(&id, &token)?);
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

/// The start's sweep of the art folder `folder` (module docs): the temporary files and every older
/// file of an entry always; with `index` (only when it read cleanly) also every name that is not
/// the art of an entry of the index. A folder that is not there is not swept; a failure is logged.
pub fn sweep(folder: &Path, index: Option<&Index>) -> Swept {
    let mut swept = Swept::default();
    let dir = match open_folder(folder) {
        Ok(Some(dir)) => dir,
        Ok(None) => return swept,
        Err(e) => {
            eprintln!("ruya-gamedata: art: {} not swept: {e}", folder.display());
            return swept;
        }
    };
    let found = match read_folder(&dir) {
        Ok(found) => found,
        Err(e) => {
            eprintln!("ruya-gamedata: art: {} not swept: {e}", folder.display());
            return swept;
        }
    };
    let stale: Vec<&Path> = found
        .temps
        .iter()
        .chain(&found.older)
        .map(Path::new)
        .collect();
    let _ = remove_names(&dir, stale.iter().copied());
    swept.stale = stale.len();
    let Some(index) = index else {
        return swept;
    };
    let unlisted: Vec<PathBuf> = found
        .tokens
        .0
        .iter()
        .filter(|(entry, _)| index.get(entry).is_none())
        .filter_map(|(e, t)| file_name(e, t))
        .map(PathBuf::from)
        .chain(found.odd.iter().map(PathBuf::from))
        .collect();
    let _ = remove_names(&dir, unlisted.iter().map(PathBuf::as_path));
    swept.unlisted = unlisted.len();
    swept
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::time::Duration;

    pub(crate) const A: &str = "0123456789abcdef0123456789abcdef";
    pub(crate) const B: &str = "fedcba9876543210fedcba9876543210";

    pub(crate) fn art(entry: &str, token: &str) -> String {
        ruya_ids::art_file_name(entry, token).unwrap()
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

    /// A store of `folder` with room for everything.
    pub(crate) fn store_in(folder: &Path) -> ArtStore {
        ArtStore::with_room(
            folder,
            Path::new("/nonexistent"),
            ART_QUOTA,
            Box::new(|| Ok(u64::MAX)),
        )
    }

    /// The newest file of an entry is its art, by mtime (the same mtime: the greater token; none:
    /// the oldest); the others are older, temporary and odd names are told apart and never served.
    #[test]
    fn the_newest_file_of_an_entry_is_its_art_and_odd_names_are_never_served() {
        let times: BTreeMap<String, u64> = [
            (art(A, "old"), 10),
            (art(A, "new"), 20),
            (art(B, "x"), 5),
            (art(B, "y"), 5),
        ]
        .into_iter()
        .collect();
        let asked = std::cell::RefCell::new(Vec::new());
        let names = [
            art(A, "old"),
            art(A, "new"),
            art(A, "gone"),
            art(B, "x"),
            art(B, "y"),
            ruya_ids::art_temp_name(A, "next").unwrap(),
            "readme.txt".to_owned(),
            format!("{A}-UP.webp"),
        ];
        let found = classify(names.iter().map(OsString::from), &|n| {
            asked.borrow_mut().push(n.to_owned());
            times
                .get(n)
                .map(|s| SystemTime::UNIX_EPOCH + Duration::from_secs(*s))
        });
        assert_eq!(found.tokens.of(A), "new");
        assert_eq!(found.tokens.of(B), "y", "the same mtime: the greater token");
        assert_eq!(found.tokens.of("0".repeat(32).as_str()), "");
        let mut older = vec![art(A, "gone"), art(A, "old"), art(B, "x")];
        older.sort();
        assert_eq!(found.older, older);
        assert_eq!(found.temps, [ruya_ids::art_temp_name(A, "next").unwrap()]);
        assert_eq!(
            found.odd,
            [OsString::from(format!("{A}-UP.webp")), "readme.txt".into()]
        );
        // One file of an entry: no mtime is read.
        let one = classify([OsString::from(art(B, "z"))], &|_| {
            panic!("no mtime is read for one file")
        });
        assert_eq!(one.tokens.of(B), "z");
        assert!(asked.borrow().iter().all(|n| entry_of(n).is_some()));
    }

    /// Delete's and FixMatch's removal: every file of the entries named (art, older, temporary),
    /// nothing of another entry and no odd name; the tokens are read again.
    #[test]
    fn remove_takes_every_file_of_the_entries_named_only() {
        let dir = tempfile::tempdir().unwrap();
        for name in [
            art(A, "a1"),
            art(A, "a2"),
            ruya_ids::art_temp_name(A, "a3").unwrap(),
            art(B, "b1"),
            "odd".to_owned(),
        ] {
            plant(dir.path(), &name, 1);
        }
        let store = store_in(dir.path());
        store.load();
        assert_eq!(store.tokens().unwrap().of(A), "a2");
        store.remove(&[A.to_owned()]).unwrap();
        assert_eq!(names(dir.path()), [art(B, "b1"), "odd".to_owned()]);
        assert_eq!(store.tokens().unwrap().of(A), "");
        assert_eq!(store.tokens().unwrap().of(B), "b1");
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
            ruya_ids::art_temp_name(B, "b2").unwrap(),
            "odd".to_owned(),
        ] {
            plant(dir.path(), &name, 1);
        }
        let store = store_in(dir.path());
        store.load();
        let (entries, done) = store.delete_all();
        assert_eq!(done, Ok(()));
        assert_eq!(entries, [A, B]);
        assert_eq!(names(dir.path()), ["odd"]);
        assert_eq!(*store.tokens().unwrap(), Tokens::default());
        assert_eq!(store.delete_all(), (Vec::new(), Ok(())), "nothing left");
    }

    /// The store writes the final name and no temporary file, and replaces the entry's older art.
    #[test]
    fn a_stored_file_replaces_the_entrys_older_art() {
        let dir = tempfile::tempdir().unwrap();
        plant(dir.path(), &art(A, "old"), 1);
        plant(dir.path(), &art(B, "keep"), 1);
        let store = store_in(dir.path());
        store.load();
        store.store(A, "new", b"RIFF", || Ok(())).unwrap();
        assert_eq!(names(dir.path()), [art(A, "new"), art(B, "keep")]);
        assert_eq!(
            std::fs::read(dir.path().join(art(A, "new"))).unwrap(),
            b"RIFF"
        );
        assert_eq!(store.tokens().unwrap().of(A), "new");
        let kind = |e: StoreError| match e {
            StoreError::Io(e) => e.kind(),
            other => panic!("{other}"),
        };
        for (entry, token) in [("../x", "a"), (A, "A"), (A, "")] {
            let err = store.store(entry, token, b"x", || Ok(())).unwrap_err();
            assert_eq!(kind(err), io::ErrorKind::InvalidInput, "{entry} {token}");
        }
        let missing = store_in(&dir.path().join("none"));
        assert_eq!(
            kind(missing.store(A, "t", b"x", || Ok(())).unwrap_err()),
            io::ErrorKind::NotFound
        );
    }

    /// RUY-1797: a store never reuses the entry's current token (a reader's cache would serve the
    /// old art); a refused precondition writes nothing and removes nothing.
    #[test]
    fn a_store_refuses_the_current_token_and_a_refused_precondition() {
        let dir = tempfile::tempdir().unwrap();
        let store = store_in(dir.path());
        store.store(A, "one", b"first", || Ok(())).unwrap();
        let again = store.store(A, "one", b"second", || Ok(())).unwrap_err();
        assert!(
            matches!(&again, StoreError::Io(e) if e.kind() == io::ErrorKind::InvalidInput),
            "{again}"
        );
        assert_eq!(
            std::fs::read(dir.path().join(art(A, "one"))).unwrap(),
            b"first"
        );
        let refused = store
            .store(A, "two", b"second", || Err("the entry is gone".into()))
            .unwrap_err();
        assert!(matches!(refused, StoreError::Refused(_)), "{refused}");
        assert_eq!(
            names(dir.path()),
            [art(A, "one")],
            "nothing written or removed"
        );
        assert_eq!(store.tokens().unwrap().of(A), "one");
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
            let store = ArtStore::with_room(
                dir.path(),
                Path::new("/nonexistent"),
                quota,
                Box::new(move || Ok(free)),
            );
            let asked = std::cell::Cell::new(false);
            let token = format!("t{n}");
            let done = store.store(A, &token, &[0u8; 10], || {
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
        let unknown = ArtStore::with_room(
            dir.path(),
            Path::new("/nonexistent"),
            ART_QUOTA,
            Box::new(|| Err(io::Error::other("no statvfs"))),
        );
        assert!(matches!(
            unknown.store(A, "u", b"x", || Ok(())),
            Err(StoreError::Full(_))
        ));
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
            (ruya_ids::art_temp_name(A, "cut").unwrap(), 1),
            ("odd".to_owned(), 1),
        ];
        for (name, secs) in &planted {
            plant(dir.path(), name, *secs);
        }
        let swept = sweep(dir.path(), None);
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
        let systems = crate::index::tests::systems();
        let text = format!(
            r#"{{"version": 1, "entries": [{{"id": "{A}", "system": "nes", "title": "T",
               "discs": 1, "added": 1, "members": [{{"name": "T.nes", "size": 1,
               "sha1": "{}"}}]}}]}}"#,
            "a".repeat(40)
        );
        let (index, left_out) = Index::parse(&text, &systems).unwrap();
        assert!(left_out.is_empty());
        let swept = sweep(dir.path(), Some(&index));
        assert_eq!(
            swept,
            Swept {
                stale: 0,
                unlisted: 2
            }
        );
        assert_eq!(names(dir.path()), [art(A, "new")]);
        assert_eq!(
            sweep(&dir.path().join("none"), Some(&index)),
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
        let files = [art(A, "t1"), art(&c, "t3"), art(&d, "t4")].map(OsString::from);
        let tokens = classify(files, &|_| None).tokens;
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
            store.store(A, token, bytes, || Ok(())).unwrap();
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
    use super::tests::{art, A};
    use super::*;
    use crate::fdrule::{may_leave, FileKind, FileStat};
    use crate::index::tests::systems;
    use rustix::fs::{self as rfs, Mode};
    use std::os::unix::fs::{symlink, MetadataExt, PermissionsExt};

    /// The stored file is 0640 under the unit's umask 077 (the mode is set on the descriptor).
    #[test]
    fn a_stored_file_is_0640_under_umask_077() {
        let dir = tempfile::tempdir().unwrap();
        let old = rustix::process::umask(Mode::from_raw_mode(0o077));
        let stored = super::tests::store_in(dir.path()).store(A, "t", b"x", || Ok(()));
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
            assert_eq!(tokens.of(A), "t", "listed");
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
