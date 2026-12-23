//! The art folder's files and what the service holds of them in memory (ADR-048 A35 point 8,
//! RUY-1442): the folder is the truth, [`Holding`] and [`Tokens`] are its copy, read from it by the
//! one [`read`] and changed with each file the art store (`art.rs`) writes or removes. There is no
//! index file, so none can be damaged. The folder is behind [`ArtFiles`], so a test counts the
//! listings and stats a change makes and lets a write or a removal fail.

use std::collections::BTreeMap;
use std::ffi::{OsStr, OsString};
use std::io;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use crate::art::ART_FILE_MODE;

/// The open art folder: single names in it, no link followed.
pub trait ArtFiles {
    /// Every name and what it is (one listing).
    fn list(&self) -> io::Result<Vec<(OsString, ruya_fs::Kind)>>;
    /// A file's bytes (one stat).
    fn size(&self, name: &OsStr) -> io::Result<u64>;
    /// A regular file's mtime (one stat); `None` when it cannot be read (a link, a FIFO, a folder).
    fn modified(&self, name: &str) -> Option<SystemTime>;
    /// Write the file whole: a temporary name (`ruya_ids::art_temp_name`), [`ART_FILE_MODE`],
    /// flushed, renamed into place, the folder flushed.
    fn write(&self, name: &str, bytes: &[u8]) -> io::Result<()>;
    /// Remove the name (a link is removed, never followed); nothing there is not an error.
    fn remove(&self, name: &OsStr) -> io::Result<()>;
    /// Flush the folder itself, so that the removals so far outlast a crash.
    fn flush(&self) -> io::Result<()>;
}

impl ArtFiles for ruya_fs::Dir {
    fn list(&self) -> io::Result<Vec<(OsString, ruya_fs::Kind)>> {
        self.entries(Path::new(""))
    }

    fn size(&self, name: &OsStr) -> io::Result<u64> {
        self.stat(Path::new(name)).map(|m| m.size)
    }

    fn modified(&self, name: &str) -> Option<SystemTime> {
        let file = self.open_file(Path::new(name)).ok()?;
        file.metadata().ok()?.modified().ok()
    }

    fn write(&self, name: &str, bytes: &[u8]) -> io::Result<()> {
        self.write_with_mode(Path::new(name), bytes, ART_FILE_MODE)
    }

    fn remove(&self, name: &OsStr) -> io::Result<()> {
        ruya_fs::Dir::remove(self, Path::new(name), 0)
    }

    fn flush(&self) -> io::Result<()> {
        self.sync()
    }
}

/// Opens the art folder for one change; `None` when it is not there (a development machine; the
/// image makes it).
pub type OpenFolder = Box<dyn Fn() -> io::Result<Option<Box<dyn ArtFiles>>> + Send + Sync>;

/// [`OpenFolder`] of the real folder at `folder`.
pub fn folder_at(folder: PathBuf) -> OpenFolder {
    Box::new(move || match ruya_fs::Dir::open(&folder) {
        Ok(dir) => Ok(Some(Box::new(dir))),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    })
}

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

    /// `entry`'s art is the file of `token` now.
    pub(crate) fn set(&mut self, entry: &str, token: &str) {
        self.0.insert(entry.to_owned(), token.to_owned());
    }

    /// The file `name` is gone: when it was its entry's art, the entry has none.
    pub(crate) fn removed(&mut self, name: &str) {
        if self.is_art(name) {
            if let Some((entry, _)) = ruya_ids::parse_art_file_name(name) {
                self.0.remove(entry);
            }
        }
    }

    /// Whether `name` is the file served as its entry's art.
    fn is_art(&self, name: &str) -> bool {
        ruya_ids::parse_art_file_name(name).is_some_and(|(entry, token)| self.of(entry) == token)
    }
}

/// The files of the art folder and what they weigh, as the last read found them and every change
/// since left them.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Holding {
    /// The art files and the temporary files a cut write left, by name.
    files: BTreeMap<String, u64>,
    /// Every other name: never served, removed by the start's sweep only.
    odd: BTreeMap<OsString, u64>,
    bytes: u64,
}

impl Holding {
    /// The bytes of every file in the folder.
    pub fn bytes(&self) -> u64 {
        self.bytes
    }

    pub fn holds(&self, name: &str) -> bool {
        self.files.contains_key(name)
    }

    /// Every art and temporary file, by name.
    pub fn files(&self) -> Vec<String> {
        self.files.keys().cloned().collect()
    }

    /// The files of `entry`: its art, older and temporary ones.
    pub fn of_entry(&self, entry: &str) -> Vec<String> {
        // Both name forms begin with the entry id and a dash (`ruya_ids::art_file_name`).
        let prefix = format!("{entry}-");
        self.files
            .range(prefix.clone()..)
            .map(|(name, _)| name)
            .take_while(|name| name.starts_with(&prefix))
            .cloned()
            .collect()
    }

    /// The files no record serves: the temporary ones and an entry's older ones.
    pub fn stale(&self, tokens: &Tokens) -> Vec<String> {
        self.files
            .keys()
            .filter(|name| !tokens.is_art(name))
            .cloned()
            .collect()
    }

    /// The names of no form of the art folder's.
    pub fn odd(&self) -> Vec<OsString> {
        self.odd.keys().cloned().collect()
    }

    fn add(&mut self, name: OsString, size: u64) {
        self.bytes = self.bytes.saturating_add(size);
        match name.into_string() {
            Ok(name) if is_ours(&name) => self.files.insert(name, size),
            Ok(name) => self.odd.insert(name.into(), size),
            Err(name) => self.odd.insert(name, size),
        };
    }

    /// The file `name` of `size` bytes was written (a new name: `ArtStore::store` refuses one that
    /// is there).
    pub(crate) fn written(&mut self, name: &str, size: u64) {
        self.add(name.into(), size);
    }

    /// `name` was removed.
    pub(crate) fn removed(&mut self, name: &OsStr) {
        let size = name
            .to_str()
            .and_then(|name| self.files.remove(name))
            .or_else(|| self.odd.remove(name));
        self.bytes = self.bytes.saturating_sub(size.unwrap_or(0));
    }
}

/// Whether `name` is an art file's or its temporary file's.
fn is_ours(name: &str) -> bool {
    ruya_ids::parse_art_file_name(name).is_some() || ruya_ids::is_art_temp_name(name)
}

/// What a folder of `names` (with their bytes) holds. `modified` (the mtime of a name, `None` when
/// it cannot be read) is asked only about the files of an entry that has several: the newest is its
/// art (no mtime is the oldest; the same mtime, the greater token).
pub fn classify(
    names: impl IntoIterator<Item = (OsString, u64)>,
    modified: &dyn Fn(&str) -> Option<SystemTime>,
) -> (Tokens, Holding) {
    let mut held = Holding::default();
    for (name, size) in names {
        held.add(name, size);
    }
    let mut by_entry: BTreeMap<&str, Vec<(&str, &str)>> = BTreeMap::new();
    for name in held.files.keys() {
        if let Some((entry, token)) = ruya_ids::parse_art_file_name(name) {
            by_entry.entry(entry).or_default().push((token, name));
        }
    }
    let mut tokens = Tokens::default();
    for (entry, files) in by_entry {
        let several = files.len() > 1;
        let newest = files
            .into_iter()
            .map(|(token, name)| (several.then(|| modified(name)).flatten(), token))
            .max();
        if let Some((_, token)) = newest {
            tokens.set(entry, token);
        }
    }
    (tokens, held)
}

/// Read the folder: one listing, one stat per file, and the mtimes [`classify`] asks for.
pub fn read(folder: &dyn ArtFiles) -> io::Result<(Tokens, Holding)> {
    let names = folder.list()?.into_iter().map(|(name, kind)| {
        // Only a file weighs; one removed since the listing weighs nothing.
        let size = match kind {
            ruya_fs::Kind::File => folder.size(&name).unwrap_or(0),
            _ => 0,
        };
        (name, size)
    });
    Ok(classify(names, &|name| folder.modified(name)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::art::tests::{art, A, B};
    use std::time::Duration;

    /// The newest file of an entry is its art, by mtime (the same mtime: the greater token; none:
    /// the oldest); the others are older, temporary and odd names are told apart and never served;
    /// every file weighs.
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
        let temp = ruya_ids::art_temp_name(A, "next").unwrap();
        let asked = std::cell::RefCell::new(Vec::new());
        let names = [
            art(A, "old"),
            art(A, "new"),
            art(A, "gone"),
            art(B, "x"),
            art(B, "y"),
            temp.clone(),
            "readme.txt".to_owned(),
            format!("{A}-UP.webp"),
        ];
        let (tokens, held) = classify(names.iter().map(|n| (OsString::from(n), 3)), &|n| {
            asked.borrow_mut().push(n.to_owned());
            times
                .get(n)
                .map(|s| SystemTime::UNIX_EPOCH + Duration::from_secs(*s))
        });
        assert_eq!(tokens.of(A), "new");
        assert_eq!(tokens.of(B), "y", "the same mtime: the greater token");
        assert_eq!(tokens.of("0".repeat(32).as_str()), "");
        let mut stale = vec![art(A, "gone"), art(A, "old"), art(B, "x"), temp.clone()];
        stale.sort();
        assert_eq!(held.stale(&tokens), stale);
        assert_eq!(
            held.odd(),
            [OsString::from(format!("{A}-UP.webp")), "readme.txt".into()]
        );
        assert_eq!(held.bytes(), 24, "odd and temporary files weigh too");
        let mut of_a = vec![art(A, "gone"), art(A, "new"), temp, art(A, "old")];
        of_a.sort();
        assert_eq!(held.of_entry(A), of_a, "nothing of another entry");
        assert!(asked
            .borrow()
            .iter()
            .all(|n| ruya_ids::parse_art_file_name(n).is_some()));
        // One file of an entry: no mtime is read.
        let (one, _) = classify([(OsString::from(art(B, "z")), 1)], &|_| {
            panic!("no mtime is read for one file")
        });
        assert_eq!(one.of(B), "z");
    }
}
