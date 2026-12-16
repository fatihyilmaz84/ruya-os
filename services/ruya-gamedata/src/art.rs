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
//! ([`ArtStore`]'s writer lock); readers never take it.
//!
//! **Removals**: Delete removes the art of the entries it removed, a FixMatch of `match` or
//! `system` the art of its entry (`manage.rs`), DeleteArtwork every art file ([`ArtStore::delete_all`]),
//! and the start's [`sweep`] the temporary files, the older files of an entry and, only when the
//! index read cleanly, every file that is not the art of an entry of the index.
//!
//! **OpenArt** ([`art_path`], then [`open`]): through the read-only view [`ART_VIEW_DIR`] by the fd
//! door's one opener (`open.rs`, `fdrule::may_leave`), so a link, a FIFO or a group- or
//! other-writable file is refused and the fd is read-only on a read-only mount.

use std::collections::BTreeMap;
use std::ffi::OsString;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, RwLock, RwLockReadGuard};
use std::time::SystemTime;

use crate::collection::{Collection, Opener};
use crate::index::Index;
use crate::mover::poisoned;
use crate::open::ViewOpener;
use crate::status::Status;

/// The art folder (tmpfiles.d/ruyaos.conf, 2750 ruya-gamedata:ruya-shell; the unit's
/// `ReadWritePaths=`).
pub const ART_DIR: &str = "/var/lib/ruyaos/romart";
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
    /// One change of the folder at a time, held across its I/O; readers never take it.
    writer: Mutex<()>,
}

impl ArtStore {
    /// The store of the art folder `folder` and its read-only view `view`; no token until
    /// [`Self::load`].
    pub fn new(folder: &Path, view: &Path) -> ArtStore {
        ArtStore {
            folder: folder.to_path_buf(),
            view: ViewOpener::new(view),
            tokens: RwLock::new(Tokens::default()),
            writer: Mutex::new(()),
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
    /// read the tokens again. An entry id or a token not of its form is `InvalidInput`; a folder
    /// that is not there, `NotFound`.
    pub fn store(&self, entry: &str, token: &str, bytes: &[u8]) -> io::Result<()> {
        let (Some(name), Some(temp)) = (
            ruya_ids::art_file_name(entry, token),
            ruya_ids::art_temp_name(entry, token),
        ) else {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "not an entry id and an art token",
            ));
        };
        let stored = self.change(|dir| {
            let dir = dir.ok_or_else(|| io::Error::from(io::ErrorKind::NotFound))?;
            write_file(dir, &temp, &name, bytes).inspect_err(|_| {
                let _ = dir.remove(Path::new(&temp), 0);
            })?;
            let others: Vec<PathBuf> = dir
                .entries(Path::new(""))?
                .into_iter()
                .filter_map(|(n, _)| n.into_string().ok())
                .filter(|n| *n != name && entry_of(n) == Some(entry))
                .map(PathBuf::from)
                .collect();
            remove_names(dir, others.iter().map(PathBuf::as_path))
        });
        stored.map_err(|_| io::Error::other("the art store's lock is poisoned"))?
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

/// The path of `id`'s art below the art folder, OpenArt's lookup (no I/O): `InvalidArgument` for
/// an id that is not an entry id, `Failed` when the index could not be read, `NotFound` when no
/// entry (one that needs a system included) has it, `NoArt` when it has no art.
pub fn art_path(collection: &Collection, tokens: &Tokens, id: &str) -> Result<PathBuf, Status> {
    if !ruya_ids::valid_entry_id(id) {
        return Err(Status::InvalidArgument);
    }
    collection.index()?.get(id).ok_or(Status::NotFound)?;
    let token = tokens.of(id);
    if token.is_empty() {
        return Err(Status::NoArt);
    }
    file_name(id, token).map(PathBuf::from).ok_or(Status::NoArt)
}

/// Open the art at `path` ([`art_path`]) through `opener` (the read-only view and the fd rule):
/// `Failed` (logged) when it does not open or may not leave.
pub fn open<O: Opener>(opener: &O, id: &str, path: &Path) -> Result<O::Fd, Status> {
    let refused = |why: String| {
        eprintln!("ruya-gamedata: OpenArt {id}: no fd handed out: {why}");
        Status::Failed
    };
    let mut fds = opener
        .open_all(std::slice::from_ref(&path.to_path_buf()))
        .map_err(refused)?;
    fds.pop()
        .ok_or_else(|| refused("the opener gave no fd".to_owned()))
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

    fn store_in(folder: &Path) -> ArtStore {
        ArtStore::new(folder, Path::new("/nonexistent"))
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
        store.store(A, "new", b"RIFF").unwrap();
        assert_eq!(names(dir.path()), [art(A, "new"), art(B, "keep")]);
        assert_eq!(
            std::fs::read(dir.path().join(art(A, "new"))).unwrap(),
            b"RIFF"
        );
        assert_eq!(store.tokens().unwrap().of(A), "new");
        for (entry, token) in [("../x", "a"), (A, "A"), (A, "")] {
            let err = store.store(entry, token, b"x").unwrap_err();
            assert_eq!(err.kind(), io::ErrorKind::InvalidInput, "{entry} {token}");
        }
        let missing = store_in(&dir.path().join("none"));
        assert_eq!(
            missing.store(A, "t", b"x").unwrap_err().kind(),
            io::ErrorKind::NotFound
        );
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

    /// OpenArt's lookup and open, with a fake opener: each status, and the art file's name below
    /// the view.
    #[test]
    fn open_art_answers_each_status() {
        struct Fake(bool);
        impl Opener for Fake {
            type Fd = PathBuf;
            fn open_all(&self, members: &[PathBuf]) -> Result<Vec<PathBuf>, String> {
                if self.0 {
                    Ok(members.to_vec())
                } else {
                    Err("a link; links are not followed".into())
                }
            }
        }
        let systems = crate::index::tests::systems();
        let entry = |id: &str| {
            format!(
                r#"{{"id": "{id}", "system": "nes", "title": "T", "discs": 1, "added": 1,
                   "members": [{{"name": "T.nes", "size": 1, "sha1": "{}"}}]}}"#,
                id.chars().next().unwrap().to_string().repeat(40)
            )
        };
        let text = format!(
            r#"{{"version": 1, "entries": [{}, {}]}}"#,
            entry(A),
            entry(B)
        );
        let (index, _) = Index::parse(&text, &systems).unwrap();
        let collection = Collection::new(systems.clone(), Ok(index));
        let tokens = classify([OsString::from(art(A, "t1"))], &|_| None).tokens;
        let opened = |c: &Collection, ok: bool, id: &str| {
            art_path(c, &tokens, id).and_then(|p| open(&Fake(ok), id, &p))
        };
        assert_eq!(
            opened(&collection, true, A),
            Ok(PathBuf::from(art(A, "t1")))
        );
        assert_eq!(opened(&collection, true, B), Err(Status::NoArt));
        assert_eq!(
            opened(&collection, true, &"0".repeat(32)),
            Err(Status::NotFound)
        );
        for bad in ["../x", "", &A.to_uppercase()] {
            assert_eq!(opened(&collection, true, bad), Err(Status::InvalidArgument));
        }
        assert_eq!(opened(&collection, false, A), Err(Status::Failed));
        let broken = Collection::new(systems, Err("garbled".into()));
        assert_eq!(opened(&broken, true, A), Err(Status::Failed));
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
        let stored = ArtStore::new(dir.path(), Path::new("/nonexistent")).store(A, "t", b"x");
        rustix::process::umask(old);
        stored.unwrap();
        let mode = std::fs::metadata(dir.path().join(art(A, "t")))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(mode & 0o7777, ART_FILE_MODE);
    }

    /// A link, a group- or other-writable file and a FIFO in the art folder named as the entry's
    /// art are each refused by the fd door: `failed`, never an fd.
    #[test]
    fn a_link_a_writable_file_or_a_fifo_is_failed() {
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
            let path = art_path(&collection, &tokens, A).unwrap();
            let meta = std::fs::symlink_metadata(&file).unwrap();
            (open(store.view(), A, &path).map(drop), meta)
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
        let want = if mounts && rule.is_ok() {
            Ok(())
        } else {
            Err(Status::Failed)
        };
        assert_eq!(
            good, want,
            "a good 0640 file (rule {rule:?}, unique mount ids {mounts})"
        );
        if !mounts {
            return;
        }
        for (what, plant) in planters {
            assert_eq!(opened(&*plant).0, Err(Status::Failed), "{what}");
        }
    }
}
