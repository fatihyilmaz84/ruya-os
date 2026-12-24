//! The store of one app, `~/.local/state/ruyaos/saves/<app-id>` (08 §3.5): `versions/<number>-<id>/` with the
//! copied files at `data/...` and `config/...` and their `manifest.json`, and the `journal.json` of a
//! restore. What a run may do there is [`Store`], so that every step can be cut in a test.

use std::io;

use ruya_fs::walk::join;
use ruya_fs::{Kind, Space};
use ruya_ids::{entry_id_from, ENTRY_ID_BYTES};
use ruya_saves_format::answer::LeftOut;
use ruya_saves_format::files::{is_no_file, Files};
use ruya_saves_format::limits::{MAX_MANIFEST, MAX_NUMBER, MAX_VERSIONS};
use ruya_saves_format::manifest::{self, Found, Manifest, MANIFEST_JSON};
use ruya_saves_format::names::{version_name, version_number};

use crate::retention::Entry;

/// The folder of the versions in an app's store.
pub const VERSIONS: &str = "versions";
/// Written by a restore or a delete (RUY-2210) while it changes the app's folder.
pub const JOURNAL_JSON: &str = "journal.json";

/// An empty file, there while the app's automatic versions are refused for its room (08 §3.3): the player
/// was told.
pub const FULL: &str = "full";

/// The writes of a run. No path leaves the store, no link is followed, and nothing there is replaced
/// but a manifest.
pub trait Store: Files {
    /// The app's folder, which is only read.
    type App: Files;

    /// Copies the regular file `from` of `app` to the new file `to`, by reflink where the disk can,
    /// else at most `limit` bytes; the folders above it are made. The source's permission bits.
    fn copy(&self, app: &Self::App, from: &str, to: &str, limit: u64) -> io::Result<u32>;
    /// Writes the file `path` whole or not at all, and flushes it.
    fn write(&self, path: &str, bytes: &[u8]) -> io::Result<()>;
    /// Removes `path` and what is in it; nothing there is fine.
    fn remove(&self, path: &str) -> io::Result<()>;
    /// What was made and removed in the folder `path` survives a power cut from here on.
    fn flush_folder(&self, path: &str) -> io::Result<()>;
    /// Every file copied so far survives a power cut from here on.
    fn flush(&self) -> io::Result<()>;
    fn space(&self) -> io::Result<Space>;
    /// Bytes for a version's id.
    fn random(&self) -> io::Result<[u8; ENTRY_ID_BYTES]>;
}

/// The folder of the version `id`.
pub fn folder_of(id: &str) -> String {
    join(VERSIONS, id)
}

fn manifest_of(id: &str) -> String {
    join(&folder_of(id), MANIFEST_JSON)
}

/// One version of the store: its id, the number in that, and what its manifest says.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Stored {
    pub id: String,
    pub n: u64,
    pub found: Found,
}

impl Stored {
    /// Its manifest, when this console knows the format.
    pub fn manifest(&self) -> Option<&Manifest> {
        match &self.found {
            Found::Version(manifest) => Some(manifest),
            _ => None,
        }
    }

    /// What the count of §3.3 looks at. A damaged one has nothing to count.
    pub fn entry(&self) -> Option<Entry<'_>> {
        let id = self.id.clone();
        match &self.found {
            Found::Version(m) => Some(Entry {
                id,
                game: m.game.clone(),
                n: m.n,
                time: m.time,
                reason: Some(m.reason),
                kept: m.kept,
                all: m.all,
                bytes: m.bytes,
                slots: &m.slots,
                left_out: &m.slots_left_out,
            }),
            Found::Newer(head) => Some(Entry {
                id,
                game: head.game.clone(),
                n: head.n,
                time: head.time,
                reason: None,
                kept: head.kept,
                all: false,
                bytes: head.bytes,
                slots: &[],
                left_out: &[],
            }),
            Found::Damaged => None,
        }
    }
}

/// Whether all versions of a store were seen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Seen {
    All,
    /// There are more than are read.
    TooMany,
    /// The disk gave an error in the place of a name.
    Unreadable,
}

impl Seen {
    /// Says in `left_out` what of the store's versions was not seen.
    pub fn tell(self, left_out: &mut LeftOut) {
        left_out.versions = self != Seen::All;
        left_out.unreadable |= self == Seen::Unreadable;
    }
}

/// The versions of `app` in its store, newest first, and whether that is all of them. The files a
/// manifest lists are checked and then dropped, so that many big ones fit in memory.
pub fn versions<F: Files>(store: &F, app: &str) -> io::Result<(Vec<Stored>, Seen)> {
    let (ids, seen) = ids(store)?;
    let mut found: Vec<Stored> = ids.iter().filter_map(|id| read(store, app, id)).collect();
    newest_first(&mut found);
    Ok((found, seen))
}

/// The highest number of a version whose manifest cannot be read ([`crate::retention::plan`]).
pub fn unread(versions: &[Stored]) -> Option<u64> {
    let damaged = versions.iter().filter(|v| v.found == Found::Damaged);
    damaged.map(|v| v.n).max()
}

/// The version `id`; `None` without a manifest: no version, but what a cut run left ([`sweep`]).
fn read<F: Files>(store: &F, app: &str, id: &str) -> Option<Stored> {
    let n = version_number(id)?;
    let mut found = match store.read(&manifest_of(id), MAX_MANIFEST) {
        Ok(bytes) => manifest::parse(&bytes, app, n),
        Err(e) if e.kind() == io::ErrorKind::NotFound => return None,
        Err(_) => Found::Damaged,
    };
    if let Found::Version(manifest) = &mut found {
        manifest.files = Vec::new();
    }
    let id = id.to_owned();
    Some(Stored { id, n, found })
}

fn newest_first(versions: &mut [Stored]) {
    versions.sort_by(|a, b| (b.n, &b.id).cmp(&(a.n, &a.id)));
}

/// Brings `versions` up to date with the version `id`, which was made or marked since they were read.
pub fn read_again<F: Files>(store: &F, app: &str, versions: &mut Vec<Stored>, id: &str) {
    versions.retain(|v| v.id != id);
    versions.extend(read(store, app, id));
    newest_first(versions);
}

/// The folders in `versions` that have a version's name, and whether that is all of them.
fn ids<F: Files>(store: &F) -> io::Result<(Vec<String>, Seen)> {
    match store.kind(VERSIONS)? {
        None => return Ok((Vec::new(), Seen::All)),
        Some(Kind::Dir) => {}
        Some(_) => return Err(ruya_fs::not_a_folder(VERSIONS)),
    }
    let listing = store.list(VERSIONS, MAX_VERSIONS, &|| false);
    let listing = listing.map_err(io::Error::other)?;
    let seen = match (listing.failed, listing.truncated) {
        (0, false) => Seen::All,
        (0, true) => Seen::TooMany,
        _ => Seen::Unreadable,
    };
    let mut names = listing.names;
    // A link or a file with such a name is nobody's version: it is neither read nor removed.
    // One that cannot be looked at is there all the same: its manifest will not be read either.
    let may_be = |id: &str| matches!(store.kind(&folder_of(id)), Ok(Some(Kind::Dir)) | Err(_));
    names.retain(|name| version_number(name).is_some() && may_be(name));
    Ok((names, seen))
}

/// Whether there is a version `id`, read with the others or not.
pub fn is_there<F: Files>(store: &F, id: &str) -> io::Result<bool> {
    match store.kind(&manifest_of(id)) {
        Ok(kind) => Ok(kind.is_some()),
        Err(e) if is_no_file(&e) => Ok(false),
        Err(e) => Err(e),
    }
}

/// Whether there is surely no version `id`: its manifest is not there, whatever else is.
pub fn is_gone<F: Files>(store: &F, id: &str) -> bool {
    matches!(store.kind(&manifest_of(id)), Ok(None))
}

/// Removes the folders that a cut run left without a manifest. Only one run writes to a store at a time
/// (ruya-session gives them one unit name), so none of them is being made. One that cannot be removed is
/// no version either: it stays for the next run and ends nothing.
pub fn sweep<S: Store>(store: &S) -> io::Result<()> {
    for id in ids(store)?.0 {
        if matches!(store.kind(&manifest_of(&id)), Ok(None)) {
            if let Err(e) = store.remove(&folder_of(&id)) {
                eprintln!("ruya-saves-agent: {id} is left: {:?}", e.to_string());
            }
        }
    }
    Ok(())
}

/// The number and the id of a new version: one above the highest, also when that one is damaged.
pub fn new_version<S: Store>(store: &S, versions: &[Stored]) -> io::Result<(u64, String)> {
    let highest = versions.iter().map(|v| v.n).max().unwrap_or(0);
    let n = (highest + 1).min(MAX_NUMBER);
    Ok((n, version_name(n, &entry_id_from(store.random()?))))
}

/// Whether the player was told that the app has no room. An entry nobody can look at counts: better not
/// told than told after every game.
pub fn is_full<F: Files>(store: &F) -> bool {
    !matches!(store.kind(FULL), Ok(None))
}

/// Makes the folder `id`, whose files are copied, a version. Everything it names is flushed before the
/// manifest is there, so a cut at any step leaves the whole version or none.
pub fn commit<S: Store>(store: &S, id: &str, manifest: &[u8]) -> io::Result<()> {
    store.flush()?;
    store.write(&manifest_of(id), manifest)
}

/// Removes a version: the manifest first and for good, so a cut leaves no version with files missing.
pub fn remove<S: Store>(store: &S, id: &str) -> io::Result<()> {
    store.remove(&manifest_of(id))?;
    store.flush_folder(&folder_of(id))?;
    store.remove(&folder_of(id))
}

/// Why a version cannot be marked.
#[derive(Debug)]
pub enum NotMarked {
    Missing,
    /// Of a newer format, whose manifest this console must not write.
    Newer,
    Damaged,
    Io(io::Error),
}

/// Writes the manifest of the version `id` again with what `change` does to it.
pub fn mark<S: Store>(
    store: &S,
    app: &str,
    id: &str,
    change: impl FnOnce(&mut Manifest),
) -> Result<(), NotMarked> {
    let n = version_number(id).ok_or(NotMarked::Missing)?;
    let bytes = match store.read(&manifest_of(id), MAX_MANIFEST) {
        Ok(bytes) => bytes,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Err(NotMarked::Missing),
        Err(e) => return Err(NotMarked::Io(e)),
    };
    let mut manifest = match manifest::parse(&bytes, app, n) {
        Found::Version(manifest) => manifest,
        Found::Newer(_) => return Err(NotMarked::Newer),
        Found::Damaged => return Err(NotMarked::Damaged),
    };
    let before = manifest.clone();
    change(&mut manifest);
    if manifest == before {
        return Ok(());
    }
    let bytes = manifest.encode().ok_or(NotMarked::Damaged)?;
    store.write(&manifest_of(id), &bytes).map_err(NotMarked::Io)
}
