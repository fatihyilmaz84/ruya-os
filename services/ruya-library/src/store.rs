//! The one way ruya-library keeps a JSON file under its StateDirectory (`choices.rs`: each profile's
//! choices and the console's Play with layer; `added.rs`: when each item first showed up). A file
//! holds one `Stored` state and is written atomically (tmp, sync, rename); a file with nothing left
//! goes; a file that does not parse is logged and moved aside (`<file>.corrupt-<time>`) before the
//! next write, never overwritten silently, and reads as empty until then. Only one change runs at a
//! time (a change reads, changes and writes a file).

use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use crate::choices::Status;

/// More than this in a file is read as garbled, unless its state says otherwise
/// (`Stored::MAX_BYTES`).
pub const MAX_FILE_BYTES: u64 = 256 * 1024;

/// A state one file holds.
pub trait Stored: Default {
    /// The most bytes the file may have.
    const MAX_BYTES: u64 = MAX_FILE_BYTES;
    fn parse(bytes: &[u8]) -> Result<Self, String>;
    fn serialise(&self) -> Vec<u8>;
    fn is_empty(&self) -> bool;
}

/// What a file says. Garbled when it does not parse.
enum Read<S> {
    State(S),
    Garbled(String),
}

/// The files of one folder.
pub struct Store {
    dir: PathBuf,
    /// One change at a time: a change reads, changes and writes a file.
    writing: Mutex<()>,
}

impl Store {
    pub fn new(dir: impl Into<PathBuf>) -> Store {
        Store {
            dir: dir.into(),
            writing: Mutex::new(()),
        }
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    fn read<S: Stored>(path: &Path) -> io::Result<Read<S>> {
        let bytes = match fs::read(path) {
            Ok(b) => b,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Read::State(S::default())),
            Err(e) => return Err(e),
        };
        if bytes.len() as u64 > S::MAX_BYTES {
            return Ok(Read::Garbled("too big".into()));
        }
        Ok(match S::parse(&bytes) {
            Ok(state) => Read::State(state),
            Err(why) => Read::Garbled(why),
        })
    }

    /// What the file at `path` holds: empty when it holds nothing or is garbled (logged).
    pub fn load<S: Stored>(path: &Path) -> Result<S, Status> {
        match Self::read(path) {
            Ok(Read::State(state)) => Ok(state),
            Ok(Read::Garbled(why)) => {
                eprintln!(
                    "ruya-library: {} is garbled ({why}); it reads as empty",
                    path.display()
                );
                Ok(S::default())
            }
            Err(err) => {
                eprintln!("ruya-library: {} cannot be read: {err}", path.display());
                Err(Status::Failed)
            }
        }
    }

    /// Changes the state in the file at `path` with `change` (Ok(true): it changed something) and
    /// stores the result; the file goes when nothing is left. Answers whether it changed, and the
    /// state after.
    pub fn change<S: Stored>(
        &self,
        path: &Path,
        change: impl FnOnce(&mut S) -> Result<bool, Status>,
    ) -> Result<(bool, S), Status> {
        let _one = self.writing.lock().map_err(|_| Status::Failed)?;
        let fail = |err: io::Error| {
            eprintln!("ruya-library: {} cannot be written: {err}", path.display());
            Status::Failed
        };
        let mut state = match Self::read(path).map_err(fail)? {
            Read::State(state) => state,
            Read::Garbled(why) => {
                let aside = move_aside(path).map_err(fail)?;
                eprintln!(
                    "ruya-library: {} is garbled ({why}); moved aside to {}, it starts empty",
                    path.display(),
                    aside.display()
                );
                S::default()
            }
        };
        if !change(&mut state)? {
            return Ok((false, state));
        }
        if state.is_empty() {
            remove_synced(path).map_err(fail)?;
        } else {
            let bytes = state.serialise();
            // A bigger file would read as garbled: refused, and what is stored stays.
            if bytes.len() as u64 > S::MAX_BYTES {
                eprintln!(
                    "ruya-library: {} would be {} bytes, over its {}; not stored",
                    path.display(),
                    bytes.len(),
                    S::MAX_BYTES
                );
                return Err(Status::Failed);
            }
            fs::create_dir_all(&self.dir).map_err(fail)?;
            ruya_fs::write_atomic(path, &bytes).map_err(fail)?;
        }
        Ok((true, state))
    }

    /// The names in the folder (one that is not UTF-8 is none this service wrote).
    pub fn names(&self) -> io::Result<Vec<String>> {
        let entries = match fs::read_dir(&self.dir) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            entries => entries?,
        };
        let mut names = Vec::new();
        for entry in entries {
            names.extend(entry?.file_name().into_string());
        }
        Ok(names)
    }

    /// Removes the folder's files whose name `unwanted` picks, on disk when this returns; answers
    /// which went. One that cannot be removed is logged and stays.
    pub fn remove(&self, unwanted: impl Fn(&str) -> bool) -> io::Result<Vec<String>> {
        let _one = self
            .writing
            .lock()
            .map_err(|_| io::Error::other("the store's lock is poisoned"))?;
        let mut removed = Vec::new();
        for name in self.names()? {
            if !unwanted(&name) {
                continue;
            }
            let path = self.dir.join(&name);
            match fs::remove_file(&path) {
                Ok(()) => removed.push(name),
                Err(err) => {
                    eprintln!("ruya-library: {} cannot be removed: {err}", path.display())
                }
            }
        }
        if !removed.is_empty() {
            ruya_fs::Dir::open(&self.dir)?.sync()?;
        }
        Ok(removed)
    }
}

/// Between a file's name and the time it was moved aside.
const ASIDE: &str = ".corrupt-";

/// The name of the file that `name` is, is a copy moved aside of (`move_aside`) or is the
/// temporary file of a write (`ruya_fs::write_atomic`) of.
pub fn original_name(name: &str) -> &str {
    match name.split_once(ASIDE) {
        Some((original, _)) => original,
        None => name.strip_suffix(ruya_fs::TMP_SUFFIX).unwrap_or(name),
    }
}

/// The JSON object of a file of `format`.
pub fn document(bytes: &[u8], format: u64) -> Result<serde_json::Value, String> {
    let v: serde_json::Value = serde_json::from_slice(bytes).map_err(|e| e.to_string())?;
    if v.get("format").and_then(serde_json::Value::as_u64) != Some(format) {
        return Err(format!("not format {format}"));
    }
    Ok(v)
}

/// The object under `key` (an empty one when it is absent).
pub fn object(
    v: &serde_json::Value,
    key: &str,
) -> Result<serde_json::Map<String, serde_json::Value>, String> {
    match v.get(key) {
        Some(o) => o
            .as_object()
            .cloned()
            .ok_or_else(|| format!("{key} is not an object")),
        None => Ok(serde_json::Map::new()),
    }
}

/// `path` gone (or not there), on disk when this returns, as `ruya_fs::write_atomic` leaves a write.
fn remove_synced(path: &Path) -> io::Result<()> {
    match fs::remove_file(path) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e),
        Ok(()) => path
            .parent()
            .map_or(Ok(()), |dir| ruya_fs::Dir::open(dir)?.sync()),
    }
}

/// Renames `path` to `<path>.corrupt-<unix seconds>`, so a later garbled file never replaces an
/// earlier copy.
fn move_aside(path: &Path) -> io::Result<PathBuf> {
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    let mut name = path.as_os_str().to_os_string();
    name.push(format!("{ASIDE}{secs}"));
    let aside = PathBuf::from(name);
    fs::rename(path, &aside)?;
    Ok(aside)
}
