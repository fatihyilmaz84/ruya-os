//! The player's Platform permissions, one file per profile that only the service's user
//! `ruya-platform` reads (ADR-047; lead decision, ADR-046 point 4 amended by lead-44):
//! `<root>/profiles/<profile-id>.json`, `<root>` being `/var/lib/ruyaos/platform`. Not in the
//! profile's home, so an app with home access cannot grant itself anything. The folders are 0700
//! and the files 0600 (owned by `ruya-platform`), written atomically
//! (`ruya-fs`: a temporary file, flushed and renamed). A file is removed when its profile leaves
//! Profiles1.
//!
//! It holds Platform capabilities only (keyed by app id, then capability): never a Flatpak
//! override (network, files, devices: `Store1`, RUY-744) and never a sandbox grant.
//!
//! The format, version 1: `{"version": 1, "apps": {"<app id>": {"<capability>": true|false}}}`:
//! true allowed, false denied, a key that is not there unset (its family's default,
//! `capabilities.rs`; ADR-048 A3). Three caps keep one app from locking out the rest of its
//! profile (a file past [`MAX_FILE`] fails closed for every app in it): an app has at most
//! [`MAX_ROM_KEYS`] `rom.<sha1>` keys and [`MAX_APP_KEYS`] keys in all, and a file never grows past
//! [`MAX_FILE`]. A set beyond one is refused ([`WriteError::Full`], [`WriteError::TooManyKeys`],
//! [`WriteError::TooBig`]), nothing is evicted and the file is not touched; a key that is set
//! already may change. A file that is not that (another version, bad JSON, an invalid id or a key
//! of no family inside, too many keys, too big) is an error: reads fail closed and a write is
//! refused, so a corrupt file is never overwritten.

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsStr;
use std::io;
use std::path::{Path, PathBuf};

use ruya_flatpak::valid_app_id;
use ruya_fs::{Dir, Kind};
use ruya_ids::valid_profile_id;
use serde::{Deserialize, Serialize};

use crate::capabilities::{family, is_rom_key};

pub const SCHEMA_VERSION: u32 = 1;
/// The largest permission file, read or written.
pub const MAX_FILE: u64 = 1024 * 1024;
/// The most `rom.<sha1>` keys one app has in one profile (ADR-048 A3).
pub const MAX_ROM_KEYS: usize = 256;
/// The most keys of every family one app has in one profile: the ROM keys, one key per system
/// (the systems file holds a few dozen), `roms.all`, `roms.manage` and `lifecycle`.
pub const MAX_APP_KEYS: usize = 512;
const PROFILES: &str = "profiles";
const SUFFIX: &str = ".json";

/// app id -> capability -> allowed.
pub type Choices = BTreeMap<String, BTreeMap<String, bool>>;

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct File {
    version: u32,
    apps: Choices,
}

/// Why a choice was not written.
#[derive(Debug)]
pub enum WriteError {
    /// The app has [`MAX_ROM_KEYS`] ROM keys already: nothing was written.
    Full,
    /// The app has [`MAX_APP_KEYS`] keys already: nothing was written.
    TooManyKeys,
    /// The file would pass [`MAX_FILE`]: nothing was written.
    TooBig,
    Io(io::Error),
}

impl From<io::Error> for WriteError {
    fn from(err: io::Error) -> WriteError {
        WriteError::Io(err)
    }
}

impl std::fmt::Display for WriteError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            WriteError::Full => write!(f, "{MAX_ROM_KEYS} rom keys already"),
            WriteError::TooManyKeys => write!(f, "{MAX_APP_KEYS} keys already"),
            WriteError::TooBig => write!(f, "the file would pass {MAX_FILE} bytes"),
            WriteError::Io(err) => err.fmt(f),
        }
    }
}

fn invalid(path: &Path, why: &str) -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        format!("{}: {why}", path.display()),
    )
}

pub struct Store {
    root: Dir,
}

impl Store {
    /// The store under `root`, made (0700) when it is missing; the folder above it must exist.
    pub fn open(root: &Path) -> io::Result<Store> {
        let (Some(parent), Some(name)) = (root.parent(), root.file_name()) else {
            return Err(invalid(root, "names no folder"));
        };
        let parent = if parent.as_os_str().is_empty() {
            Path::new(".")
        } else {
            parent
        };
        Ok(Store {
            root: Dir::open(parent)?.make_dirs(Path::new(name))?,
        })
    }

    fn rel(profile: &str) -> io::Result<PathBuf> {
        if !valid_profile_id(profile) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("not a profile id: {profile:?}"),
            ));
        }
        Ok(Path::new(PROFILES).join(format!("{profile}{SUFFIX}")))
    }

    /// The choices of `profile`; none when it has no file.
    pub fn load(&self, profile: &str) -> io::Result<Choices> {
        let rel = Self::rel(profile)?;
        let bytes = match self.root.read(&rel, MAX_FILE) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Choices::new()),
            r => r?,
        };
        let path = self.root.path().join(&rel);
        let file: File =
            serde_json::from_slice(&bytes).map_err(|e| invalid(&path, &e.to_string()))?;
        if file.version != SCHEMA_VERSION {
            return Err(invalid(
                &path,
                &format!("version {} is not {SCHEMA_VERSION}", file.version),
            ));
        }
        for (app, caps) in &file.apps {
            if !valid_app_id(app) {
                return Err(invalid(&path, &format!("not an app id: {app:?}")));
            }
            if let Some(cap) = caps.keys().find(|c| family(c).is_none()) {
                return Err(invalid(&path, &format!("not a capability: {cap:?}")));
            }
            if rom_keys(caps) > MAX_ROM_KEYS {
                return Err(invalid(
                    &path,
                    &format!("{app}: over {MAX_ROM_KEYS} rom keys"),
                ));
            }
            if caps.len() > MAX_APP_KEYS {
                return Err(invalid(&path, &format!("{app}: over {MAX_APP_KEYS} keys")));
            }
        }
        Ok(file.apps)
    }

    /// The player's choice for (profile, app, capability), `None` when it was never set.
    pub fn choice(
        &self,
        profile: &str,
        app_id: &str,
        capability: &str,
    ) -> io::Result<Option<bool>> {
        Ok(self
            .load(profile)?
            .get(app_id)
            .and_then(|caps| caps.get(capability))
            .copied())
    }

    /// Sets one choice and writes the profile's file at once. A file that cannot be read is left
    /// as it is and the write refused; a new ROM key beyond [`MAX_ROM_KEYS`] is
    /// [`WriteError::Full`], a new key beyond [`MAX_APP_KEYS`] is [`WriteError::TooManyKeys`] and
    /// a file that would pass [`MAX_FILE`] is [`WriteError::TooBig`] (a key that is set already
    /// may change; the file is untouched in every refusal).
    pub fn set(
        &self,
        profile: &str,
        app_id: &str,
        capability: &str,
        allowed: bool,
    ) -> Result<(), WriteError> {
        checked(app_id, capability)?;
        let mut apps = self.load(profile)?;
        let caps = apps.entry(app_id.to_owned()).or_default();
        let new = !caps.contains_key(capability);
        if new && is_rom_key(capability) && rom_keys(caps) >= MAX_ROM_KEYS {
            return Err(WriteError::Full);
        }
        if new && caps.len() >= MAX_APP_KEYS {
            return Err(WriteError::TooManyKeys);
        }
        caps.insert(capability.to_owned(), allowed);
        self.write(profile, apps)
    }

    /// Makes one choice unset again: the key leaves the file (and an app with no key left leaves
    /// it too), written at once. False, and nothing written, when it was not set.
    pub fn clear(&self, profile: &str, app_id: &str, capability: &str) -> io::Result<bool> {
        checked(app_id, capability)?;
        let mut apps = self.load(profile)?;
        let Some(caps) = apps.get_mut(app_id) else {
            return Ok(false);
        };
        if caps.remove(capability).is_none() {
            return Ok(false);
        }
        if caps.is_empty() {
            apps.remove(app_id);
        }
        self.write(profile, apps).map_err(|e| match e {
            WriteError::Io(err) => err,
            limit => io::Error::other(limit.to_string()),
        })?;
        Ok(true)
    }

    /// Writes `apps` as `profile`'s whole file, unless that would pass [`MAX_FILE`]: then
    /// [`WriteError::TooBig`] and the file is untouched (also a clear: a file written compact by
    /// hand is pretty-printed larger).
    fn write(&self, profile: &str, apps: Choices) -> Result<(), WriteError> {
        let file = File {
            version: SCHEMA_VERSION,
            apps,
        };
        let mut bytes = serde_json::to_vec_pretty(&file).map_err(io::Error::other)?;
        bytes.push(b'\n');
        if bytes.len() as u64 > MAX_FILE {
            return Err(WriteError::TooBig);
        }
        Ok(self.root.write(&Self::rel(profile)?, &bytes)?)
    }

    /// Removes `profile`'s file (and a temporary file left of it); nothing there is fine.
    pub fn remove(&self, profile: &str) -> io::Result<()> {
        let rel = Self::rel(profile)?;
        self.root.remove(&rel, 0)?;
        let tmp = ruya_fs::temp_name(rel.file_name().unwrap_or_default());
        self.root.remove(&Path::new(PROFILES).join(tmp), 0)
    }

    /// The profiles that have a file (or a temporary file), by the file names.
    pub fn profiles(&self) -> io::Result<BTreeSet<String>> {
        let entries = match self.root.entries(Path::new(PROFILES)) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(BTreeSet::new()),
            r => r?,
        };
        Ok(entries
            .into_iter()
            .filter(|(_, kind)| *kind == Kind::File)
            .filter_map(|(name, _)| profile_of_file(&name))
            .collect())
    }

    /// Removes the file of every profile that is not in `known` (a profile deleted while the
    /// service ran, or before it started). The profiles removed.
    pub fn retain(&self, known: &BTreeSet<String>) -> io::Result<Vec<String>> {
        let mut removed = Vec::new();
        for profile in self.profiles()? {
            if !known.contains(&profile) {
                self.remove(&profile)?;
                removed.push(profile);
            }
        }
        Ok(removed)
    }
}

/// An app id and a capability key a write may name.
fn checked(app_id: &str, capability: &str) -> io::Result<()> {
    if valid_app_id(app_id) && family(capability).is_some() {
        return Ok(());
    }
    Err(io::Error::new(
        io::ErrorKind::InvalidInput,
        format!("not an app id and capability: {app_id:?} {capability:?}"),
    ))
}

/// How many `rom.<sha1>` keys `caps` has.
fn rom_keys(caps: &BTreeMap<String, bool>) -> usize {
    caps.keys().filter(|k| is_rom_key(k)).count()
}

/// The profile id of a file name `<id>.json` or `<id>.json.tmp`, else `None`.
fn profile_of_file(name: &OsStr) -> Option<String> {
    let name = name.to_str()?;
    let stem = name
        .strip_suffix(".tmp")
        .unwrap_or(name)
        .strip_suffix(SUFFIX)?;
    valid_profile_id(stem).then(|| stem.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    const APP: &str = "org.example.Racer";
    const OTHER_APP: &str = "org.example.Chess";

    fn store() -> (tempfile::TempDir, Store) {
        let dir = tempfile::tempdir().expect("temp dir");
        let store = Store::open(&dir.path().join("platform")).expect("opens");
        (dir, store)
    }

    fn file(dir: &tempfile::TempDir, profile: &str) -> PathBuf {
        dir.path()
            .join("platform")
            .join(PROFILES)
            .join(format!("{profile}.json"))
    }

    #[test]
    fn a_choice_is_kept_per_profile_app_and_capability() {
        let (_dir, store) = store();
        assert_eq!(store.choice("p1", APP, "lifecycle").expect("reads"), None);
        store.set("p1", APP, "lifecycle", false).expect("writes");
        assert_eq!(
            store.choice("p1", APP, "lifecycle").expect("reads"),
            Some(false)
        );
        assert_eq!(
            store.choice("p2", APP, "lifecycle").expect("reads"),
            None,
            "another profile"
        );
        assert_eq!(
            store
                .choice("p1", "org.example.Other", "lifecycle")
                .expect("reads"),
            None
        );
        assert_eq!(store.choice("p1", APP, "captures").expect("reads"), None);
        store.set("p1", APP, "lifecycle", true).expect("writes");
        assert_eq!(
            store.choice("p1", APP, "lifecycle").expect("reads"),
            Some(true)
        );
    }

    #[test]
    fn the_file_has_a_version_and_is_replaced_whole() {
        let (dir, store) = store();
        store.set("p1", APP, "lifecycle", false).expect("writes");
        let text = std::fs::read_to_string(file(&dir, "p1")).expect("a file");
        let json: serde_json::Value = serde_json::from_str(&text).expect("json");
        assert_eq!(json["version"], 1);
        assert_eq!(json["apps"][APP]["lifecycle"], false);
        let tmp = dir
            .path()
            .join("platform")
            .join(PROFILES)
            .join("p1.json.tmp");
        assert!(!tmp.exists(), "no temporary file is left");
    }

    #[test]
    fn a_stale_temporary_file_does_not_hurt_a_write() {
        let (dir, store) = store();
        let profiles = dir.path().join("platform").join(PROFILES);
        std::fs::create_dir_all(&profiles).expect("mkdir");
        std::fs::write(profiles.join("p1.json.tmp"), b"half a wri").expect("write");
        store.set("p1", APP, "lifecycle", false).expect("writes");
        assert_eq!(
            store.choice("p1", APP, "lifecycle").expect("reads"),
            Some(false)
        );
        assert!(!profiles.join("p1.json.tmp").exists());
    }

    #[test]
    fn a_corrupt_file_fails_closed_and_is_never_overwritten() {
        let (dir, store) = store();
        store.set("p1", APP, "lifecycle", true).expect("writes");
        for bad in [
            "{\"version\":1,\"apps\":",
            "{\"version\":2,\"apps\":{}}",
            "{\"version\":1,\"apps\":{\"Racer\":{\"lifecycle\":true}}}",
            "{\"version\":1,\"apps\":{\"org.example.Racer\":{\"Bad Key\":true}}}",
            "{\"version\":1,\"apps\":{},\"extra\":1}",
            "{\"version\":1,\"apps\":{\"org.example.Racer\":{\"lifecycle\":\"yes\"}}}",
        ] {
            std::fs::write(file(&dir, "p1"), bad).expect("write");
            assert!(store.choice("p1", APP, "lifecycle").is_err(), "{bad}");
            assert!(store.set("p1", APP, "lifecycle", false).is_err(), "{bad}");
            assert_eq!(
                std::fs::read_to_string(file(&dir, "p1")).expect("read"),
                bad
            );
        }
    }

    fn rom(n: usize) -> String {
        format!("rom.{n:040x}")
    }

    #[test]
    fn a_choice_set_and_cleared_is_unset_again() {
        let (dir, store) = store();
        store.set("p1", APP, "roms.snes", true).expect("writes");
        store.set("p1", APP, "lifecycle", false).expect("writes");
        assert_eq!(
            store.choice("p1", APP, "roms.snes").expect("reads"),
            Some(true)
        );
        assert!(store.clear("p1", APP, "roms.snes").expect("clears"));
        assert_eq!(store.choice("p1", APP, "roms.snes").expect("reads"), None);
        assert_eq!(
            store.choice("p1", APP, "lifecycle").expect("reads"),
            Some(false),
            "only that key"
        );
        assert!(store.clear("p1", APP, "lifecycle").expect("clears"));
        let json: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(file(&dir, "p1")).expect("a file"))
                .expect("json");
        assert_eq!(
            json["apps"],
            serde_json::json!({}),
            "an app with no key left goes"
        );
        assert!(!store.clear("p1", APP, "lifecycle").expect("nothing set"));
        assert!(!store.clear("p2", APP, "roms.all").expect("no file"));
        assert!(
            !file(&dir, "p2").exists(),
            "a clear of nothing writes nothing"
        );
        assert!(store.clear("p1", APP, "bios.psx").is_err(), "no family");
    }

    #[test]
    fn the_257th_rom_key_of_an_app_is_refused_and_nothing_is_evicted() {
        let (dir, store) = store();
        for n in 0..MAX_ROM_KEYS {
            store.set("p1", APP, &rom(n), n % 2 == 0).expect("writes");
        }
        store
            .set("p1", APP, "roms.all", true)
            .expect("other families are not counted");
        let before = std::fs::read(file(&dir, "p1")).expect("a file");
        assert!(matches!(
            store.set("p1", APP, &rom(MAX_ROM_KEYS), true),
            Err(WriteError::Full)
        ));
        assert_eq!(
            std::fs::read(file(&dir, "p1")).expect("a file"),
            before,
            "nothing written"
        );
        assert_eq!(
            store.choice("p1", APP, &rom(0)).expect("reads"),
            Some(true),
            "none evicted"
        );
        store
            .set("p1", APP, &rom(1), true)
            .expect("a key that is set may change");
        store
            .set("p1", OTHER_APP, &rom(MAX_ROM_KEYS), true)
            .expect("per app");
        store
            .set("p2", APP, &rom(MAX_ROM_KEYS), true)
            .expect("per profile");
        assert!(store.clear("p1", APP, &rom(0)).expect("clears"));
        store
            .set("p1", APP, &rom(MAX_ROM_KEYS), true)
            .expect("room again");
    }

    #[test]
    fn a_file_with_too_many_rom_keys_or_a_key_of_no_family_fails_closed() {
        let (dir, store) = store();
        store.set("p1", APP, "lifecycle", true).expect("writes");
        let many: BTreeMap<String, bool> = (0..=MAX_ROM_KEYS).map(|n| (rom(n), true)).collect();
        let text = serde_json::json!({"version": 1, "apps": {APP: many}}).to_string();
        for bad in [
            text.as_str(),
            "{\"version\":1,\"apps\":{\"org.example.Racer\":{\"captures\":true}}}",
            "{\"version\":1,\"apps\":{\"org.example.Racer\":{\"bios.psx\":true}}}",
        ] {
            std::fs::write(file(&dir, "p1"), bad).expect("write");
            assert!(store.load("p1").is_err(), "{}", &bad[..60.min(bad.len())]);
            assert!(store.clear("p1", APP, "lifecycle").is_err());
            assert_eq!(
                std::fs::read_to_string(file(&dir, "p1")).expect("read"),
                bad
            );
        }
    }

    #[test]
    fn a_file_too_big_is_an_error() {
        let (dir, store) = store();
        store.set("p1", APP, "lifecycle", true).expect("writes");
        std::fs::write(file(&dir, "p1"), vec![b' '; MAX_FILE as usize + 1]).expect("write");
        assert!(store.load("p1").is_err());
        assert!(matches!(
            store.set("p1", APP, "lifecycle", false),
            Err(WriteError::Io(_))
        ));
        assert_eq!(
            std::fs::read(file(&dir, "p1")).expect("a file").len(),
            MAX_FILE as usize + 1,
            "an oversized file is refused and left as it is"
        );
    }

    fn key(n: usize) -> String {
        format!("roms.k{n}")
    }

    fn pretty(apps: &Choices) -> Vec<u8> {
        let file = File {
            version: SCHEMA_VERSION,
            apps: apps.clone(),
        };
        let mut bytes = serde_json::to_vec_pretty(&file).expect("encodes");
        bytes.push(b'\n');
        bytes
    }

    /// Writes `p1`'s file as full as a valid file gets: whole apps of [`MAX_APP_KEYS`] keys, then
    /// one app with as many keys as still fit in [`MAX_FILE`]. The app that has room for a key
    /// and the number of keys it has.
    fn nearly_full(dir: &tempfile::TempDir) -> (String, usize) {
        let mut apps = Choices::new();
        let mut n = 0;
        loop {
            let id = format!("org.example.Full{n}");
            apps.insert(
                id.clone(),
                (0..MAX_APP_KEYS).map(|k| (key(k), true)).collect(),
            );
            if pretty(&apps).len() as u64 > MAX_FILE {
                apps.remove(&id);
                break;
            }
            n += 1;
        }
        let last = format!("org.example.Full{n}");
        let (mut lo, mut hi) = (1, MAX_APP_KEYS - 1);
        while lo < hi {
            let mid = (lo + hi).div_ceil(2);
            apps.insert(last.clone(), (0..mid).map(|k| (key(k), true)).collect());
            if pretty(&apps).len() as u64 <= MAX_FILE {
                lo = mid;
            } else {
                hi = mid - 1;
            }
        }
        apps.insert(last.clone(), (0..lo).map(|k| (key(k), true)).collect());
        let bytes = pretty(&apps);
        assert!(
            bytes.len() as u64 <= MAX_FILE && lo < MAX_APP_KEYS - 1,
            "{lo}"
        );
        let path = file(dir, "p1");
        std::fs::create_dir_all(path.parent().expect("a folder")).expect("mkdir");
        std::fs::write(path, bytes).expect("write");
        (last, lo)
    }

    #[test]
    fn a_write_that_would_pass_the_file_cap_is_refused_and_leaves_the_file_alone() {
        let (dir, store) = store();
        let (last, keys) = nearly_full(&dir);
        let before = std::fs::read(file(&dir, "p1")).expect("a file");
        assert!(store.load("p1").is_ok(), "the file as it is is readable");
        assert!(matches!(
            store.set("p1", &last, &key(keys), true),
            Err(WriteError::TooBig)
        ));
        assert_eq!(
            std::fs::read(file(&dir, "p1")).expect("a file"),
            before,
            "nothing written"
        );
        store
            .set("p1", &last, &key(0), true)
            .expect("a write that does not grow the file is not refused");
        assert!(store.clear("p1", &last, &key(0)).expect("clears"));
        assert!(store.clear("p1", &last, &key(1)).expect("clears"));
        store
            .set("p1", &last, &key(keys), true)
            .expect("room again after a clear");
    }

    #[test]
    fn the_513th_key_of_an_app_is_refused_and_an_existing_key_may_change() {
        let (dir, store) = store();
        for n in 0..MAX_ROM_KEYS {
            store.set("p1", APP, &rom(n), true).expect("writes");
        }
        for n in 0..(MAX_APP_KEYS - MAX_ROM_KEYS) {
            store.set("p1", APP, &key(n), true).expect("writes");
        }
        let before = std::fs::read(file(&dir, "p1")).expect("a file");
        for next in [
            key(MAX_APP_KEYS),
            "lifecycle".to_owned(),
            "roms.all".to_owned(),
        ] {
            assert!(
                matches!(
                    store.set("p1", APP, &next, true),
                    Err(WriteError::TooManyKeys)
                ),
                "{next}"
            );
        }
        assert_eq!(
            std::fs::read(file(&dir, "p1")).expect("a file"),
            before,
            "nothing written"
        );
        store
            .set("p1", APP, &key(3), false)
            .expect("a key that is set may change");
        store
            .set("p1", OTHER_APP, "lifecycle", true)
            .expect("per app");
        assert!(store.clear("p1", APP, &key(0)).expect("clears"));
        store.set("p1", APP, "lifecycle", true).expect("room again");
    }

    #[test]
    fn a_file_with_too_many_keys_fails_closed() {
        let (dir, store) = store();
        let many: Choices = [(
            APP.to_owned(),
            (0..=MAX_APP_KEYS).map(|n| (key(n), true)).collect(),
        )]
        .into();
        store.set("p9", APP, "lifecycle", true).expect("writes"); // makes the folder
        std::fs::write(file(&dir, "p1"), pretty(&many)).expect("write");
        assert!(store.load("p1").is_err());
        assert!(store.set("p1", OTHER_APP, "lifecycle", true).is_err());
    }

    #[test]
    fn only_valid_ids_reach_a_path() {
        let (_dir, store) = store();
        for bad in ["", "../p1", "p1/x", "p 1", &"p".repeat(33)] {
            assert!(store.set(bad, APP, "lifecycle", true).is_err(), "{bad:?}");
            assert!(store.choice(bad, APP, "lifecycle").is_err(), "{bad:?}");
            assert!(store.remove(bad).is_err(), "{bad:?}");
        }
        assert!(store.set("p1", "Racer", "lifecycle", true).is_err());
        assert!(store.set("p1", APP, "Life Cycle", true).is_err());
        assert!(store.profiles().expect("lists").is_empty());
    }

    #[test]
    fn a_profile_leaving_takes_its_file() {
        let (dir, store) = store();
        for p in ["p1", "p2", "g1"] {
            store.set(p, APP, "lifecycle", false).expect("writes");
        }
        let profiles = dir.path().join("platform").join(PROFILES);
        std::fs::write(profiles.join("p3.json.tmp"), b"{").expect("a stale temporary file");
        std::fs::write(profiles.join("notes.txt"), b"x").expect("another file");
        let known: BTreeSet<String> = ["p1".to_owned()].into();
        assert_eq!(
            store.retain(&known).expect("sweeps"),
            vec!["g1", "p2", "p3"]
        );
        assert!(file(&dir, "p1").exists());
        assert!(!file(&dir, "p2").exists() && !file(&dir, "g1").exists());
        assert!(!profiles.join("p3.json.tmp").exists());
        assert!(
            profiles.join("notes.txt").exists(),
            "a file that is no profile's is left"
        );
        assert_eq!(store.choice("p2", APP, "lifecycle").expect("reads"), None);
        store.remove("p9").expect("nothing there is fine");
    }

    #[cfg(unix)]
    #[test]
    fn folders_and_files_are_root_only() {
        use std::os::unix::fs::PermissionsExt;
        let (dir, store) = store();
        store.set("p1", APP, "lifecycle", true).expect("writes");
        let mode = |p: &Path| std::fs::metadata(p).expect("stat").permissions().mode() & 0o777;
        assert_eq!(mode(&dir.path().join("platform")), 0o700);
        assert_eq!(mode(&dir.path().join("platform").join(PROFILES)), 0o700);
        assert_eq!(mode(&file(&dir, "p1")), 0o600);
    }
}
