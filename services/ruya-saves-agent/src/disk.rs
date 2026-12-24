//! The real folders: [`Dir`]s of `ruya-fs`, so every name is opened from the folder above it and no link
//! is followed, also not in the place of an app's folder or its store. `~/.var/app/<id>` is only read.

use std::ffi::OsStr;
use std::io;
use std::path::{Path, PathBuf};

use ruya_fs::walk::{Listing, Meta, ScanSource};
use ruya_fs::{Dir, Kind, Space};
use ruya_ids::ENTRY_ID_BYTES;
use ruya_saves_format::files::Files;
use ruya_saves_format::limits::{MAX_APPS, MAX_DEPTH};

use crate::run::Apps;
use crate::store::Store;

/// The apps' folders below the profile's home.
const APPS: &str = ".var/app";
/// The stores below it: where `StateDirectory=ruyaos/saves/<app-id>` of the agent's unit is.
const STORES: &str = ".local/state/ruyaos/saves";
/// The folders in a store above those of a version's files: `versions/<version>/data`.
const ABOVE_FILES: usize = 3;

/// A folder of apps, that there is none, or why it cannot be opened (a link in its place).
pub struct AppFolders(io::Result<Option<Dir>>);

impl AppFolders {
    /// `~/.var/app` of the home `home`, if there is one.
    pub fn apps(home: Option<&Path>) -> AppFolders {
        AppFolders(home.map_or(Ok(None), |home| below(home, APPS)))
    }

    /// The stores of the home `home`.
    pub fn stores(home: Option<&Path>) -> AppFolders {
        AppFolders(home.map_or(Ok(None), |home| below(home, STORES)))
    }

    fn folder(&self) -> io::Result<Option<&Dir>> {
        let again = |e: &io::Error| io::Error::new(e.kind(), e.to_string());
        self.0.as_ref().map(Option::as_ref).map_err(again)
    }
}

/// The folder `rel` of the home; none also without a home: a unit that shows only what is there makes no
/// home when nothing in it is (08 §4.1).
fn below(home: &Path, rel: &str) -> io::Result<Option<Dir>> {
    there(Dir::open(home).and_then(|home| home.walk(Path::new(rel))))
}

fn there(found: io::Result<Dir>) -> io::Result<Option<Dir>> {
    match found {
        Ok(dir) => Ok(Some(dir)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    }
}

impl Apps for AppFolders {
    type Folder = Dir;

    fn names(&self) -> io::Result<(Vec<String>, bool)> {
        let Some(dir) = self.folder()? else {
            return Ok((Vec::new(), true));
        };
        let listing = Dir::list(dir, Path::new(""), MAX_APPS, &|| false)?;
        let all = listing.is_whole();
        Ok((listing.names, all))
    }

    fn space(&self) -> io::Result<Option<Space>> {
        self.folder()?.map(Dir::space).transpose()
    }

    fn open(&self, app: &str) -> io::Result<Option<Dir>> {
        match self.folder()? {
            Some(dir) => there(dir.walk(Path::new(app))),
            None => Ok(None),
        }
    }
}

/// The store of one app.
pub struct DiskStore(Dir);

impl DiskStore {
    /// The store at `state`, the unit's `STATE_DIRECTORY`; `None` when that is not one absolute path to
    /// the folder of `app`. The unit makes the folder: it is never made here.
    pub fn open(state: Option<&OsStr>, app: &str) -> io::Result<Option<DiskStore>> {
        let state = state.map(PathBuf::from).unwrap_or_default();
        // Several folders come joined by a colon, which no app id has.
        if !state.is_absolute() || state.file_name() != Some(OsStr::new(app)) {
            return Ok(None);
        }
        let Some(above) = state.parent() else {
            return Ok(None);
        };
        let dir = Dir::open(above)?.walk(Path::new(app))?;
        Ok(Some(DiskStore(dir)))
    }
}

impl ScanSource for DiskStore {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        ScanSource::list(&self.0, dir, max, stop)
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        ScanSource::stat(&self.0, path)
    }
}

impl Files for DiskStore {
    fn kind(&self, path: &str) -> io::Result<Option<Kind>> {
        Files::kind(&self.0, path)
    }

    fn read(&self, path: &str, limit: u64) -> io::Result<Vec<u8>> {
        Files::read(&self.0, path, limit)
    }

    fn hash(&self, path: &str, limit: u64) -> io::Result<Option<(String, u64)>> {
        Files::hash(&self.0, path, limit)
    }
}

impl Store for DiskStore {
    type App = Dir;

    fn copy(&self, app: &Dir, from: &str, to: &str, limit: u64) -> io::Result<u32> {
        app.copy_file(Path::new(from), &self.0, Path::new(to), limit)
    }

    fn write(&self, path: &str, bytes: &[u8]) -> io::Result<()> {
        self.0.write(Path::new(path), bytes)
    }

    fn remove(&self, path: &str) -> io::Result<()> {
        self.0.remove(Path::new(path), MAX_DEPTH + ABOVE_FILES)
    }

    fn flush_folder(&self, path: &str) -> io::Result<()> {
        self.0.walk(Path::new(path))?.sync()
    }

    fn flush(&self) -> io::Result<()> {
        self.0.sync_file_system()
    }

    fn space(&self) -> io::Result<Space> {
        self.0.space()
    }

    fn random(&self) -> io::Result<[u8; ENTRY_ID_BYTES]> {
        let mut bytes = [0; ENTRY_ID_BYTES];
        getrandom::getrandom(&mut bytes).map_err(|e| io::Error::other(e.to_string()))?;
        Ok(bytes)
    }
}
