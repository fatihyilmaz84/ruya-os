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
//! The format, version 2: `{"version": 2, "apps": {"<app id>": {"<capability>": {"allowed":
//! true|false, "commit": "<the app's deployed commit>", "maker": "<who made it>"}}}}`; a key that is
//! not there is unset (its family's default, `capabilities.rs`; ADR-048 A3). `commit` and `maker`
//! are the build the choice was made for (ADR-064: an app id does not say who made the app;
//! `builds.rs` decides whether it counts). `maker` is absent while nobody can say; `commit` is
//! absent only in a no given while the installed app was not known. A no for a `rom.<sha1>` may have
//! `"covers": ["<sha1>", ...]`, at most [`MAX_COVERS`]: the other SHA-1s the refused requests named that
//! were not in the collection and had no choice of their own (ADR-048 A39). They are refused with it while they
//! have none, and go with this record. A full list covers every ROM ([`Choice::covers_rom`]). Three caps keep one app from locking out the rest of its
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

use ruya_flatpak::maker::Build;
use ruya_flatpak::{valid_app_id, valid_checksum};
use ruya_fs::{Dir, Kind};
use ruya_ids::{valid_profile_id, valid_sha1};
use serde::{Deserialize, Serialize};

use crate::capabilities::{family, is_rom_key};

pub const SCHEMA_VERSION: u32 = 2;
/// The largest permission file, read or written.
pub const MAX_FILE: u64 = 1024 * 1024;
/// The most `rom.<sha1>` keys one app has in one profile (ADR-048 A3).
pub const MAX_ROM_KEYS: usize = 256;
/// The most keys of every family one app has in one profile: the ROM keys, one key per system
/// (the systems file holds a few dozen), `roms.all`, `roms.manage` and `lifecycle`.
pub const MAX_APP_KEYS: usize = 512;
/// The most SHA-1s a no covers. One request names 15 beside the copy, and each further card that was open
/// for that copy at the same time may add 15 more. The door does not limit how many instances ask at
/// once, so the bound is the app's own on ROMs: with the copy itself as many as it has keys.
pub const MAX_COVERS: usize = MAX_ROM_KEYS - 1;
const PROFILES: &str = "profiles";
const SUFFIX: &str = ".json";

/// The longest maker taken (`remote:<name>`; a remote's name is the only part without a fixed size).
const MAX_MAKER: usize = 300;

/// The player's yes or no, and the build of the app it was given for.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "Record", into = "Record")]
pub struct Choice {
    pub allowed: bool,
    /// `None` only for a no, given while the installed app was not known.
    pub build: Option<Build>,
    /// The SHA-1s refused with this one (a no for a `rom.<sha1>` only; the module's text).
    pub covers: BTreeSet<String>,
}

impl Choice {
    /// Is the ROM `sha1` refused with this no, while it has no choice of its own? A full list has no room
    /// to say what else was refused, so it covers every ROM.
    pub fn covers_rom(&self, sha1: &str) -> bool {
        self.covers.len() >= MAX_COVERS || self.covers.contains(sha1)
    }
}

/// A [`Choice`] as the file holds it.
#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Record {
    allowed: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    commit: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    maker: Option<String>,
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    covers: BTreeSet<String>,
}

impl From<Choice> for Record {
    fn from(choice: Choice) -> Record {
        let (commit, maker) = match choice.build {
            Some(build) => (Some(build.commit), build.maker),
            None => (None, None),
        };
        Record {
            allowed: choice.allowed,
            commit,
            maker,
            covers: choice.covers,
        }
    }
}

impl TryFrom<Record> for Choice {
    type Error = &'static str;

    fn try_from(record: Record) -> Result<Choice, &'static str> {
        if !record.covers.is_empty() && record.allowed {
            return Err("an allow covers nothing");
        }
        if record.covers.len() > MAX_COVERS || !record.covers.iter().all(|s| valid_sha1(s)) {
            return Err("not the covered SHA-1s of a request");
        }
        let build = match (record.commit, record.maker) {
            (Some(commit), _) if !valid_checksum(&commit) => return Err("not a commit"),
            (_, Some(maker)) if maker.is_empty() || maker.len() > MAX_MAKER => {
                return Err("not a maker")
            }
            (Some(commit), maker) => Some(Build { commit, maker }),
            (None, Some(_)) => return Err("a maker without a commit"),
            (None, None) if record.allowed => return Err("allowed for no build"),
            (None, None) => None,
        };
        Ok(Choice {
            allowed: record.allowed,
            build,
            covers: record.covers,
        })
    }
}

/// app id -> capability -> the player's choice.
pub type Choices = BTreeMap<String, BTreeMap<String, Choice>>;

/// The one key every version of the file has.
#[derive(Deserialize)]
struct Version {
    version: u32,
}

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
        let malformed = |e: serde_json::Error| invalid(&path, &e.to_string());
        let Version { version } = serde_json::from_slice(&bytes).map_err(malformed)?;
        if version != SCHEMA_VERSION {
            return Err(invalid(
                &path,
                &format!("version {version} is not {SCHEMA_VERSION}"),
            ));
        }
        let file: File = serde_json::from_slice(&bytes).map_err(malformed)?;
        for (app, caps) in &file.apps {
            if !valid_app_id(app) {
                return Err(invalid(&path, &format!("not an app id: {app:?}")));
            }
            if let Some(cap) = caps.keys().find(|c| family(c).is_none()) {
                return Err(invalid(&path, &format!("not a capability: {cap:?}")));
            }
            let covers =
                |(cap, choice): (&String, &Choice)| !choice.covers.is_empty() && !is_rom_key(cap);
            if caps.iter().any(covers) {
                return Err(invalid(&path, &format!("{app}: only a rom key covers")));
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
        choice: Choice,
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
        caps.insert(capability.to_owned(), choice);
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

    /// Gives each choice of `held` that is still stored as it was to `judge`, which answers what is
    /// stored from now on or `None` to delete it; one write, and none when nothing changed. A choice
    /// made since `held` was read is not touched. What was deleted, as (app id, capability).
    pub fn reconcile(
        &self,
        profile: &str,
        held: &Choices,
        judge: impl Fn(&str, &Choice) -> Option<Choice>,
    ) -> Result<Vec<(String, String)>, WriteError> {
        let mut apps = self.load(profile)?;
        let (mut deleted, mut changed) = (Vec::new(), false);
        for (app_id, was) in held {
            let Some(caps) = apps.get_mut(app_id) else {
                continue;
            };
            for (capability, choice) in was {
                if caps.get(capability) != Some(choice) {
                    continue;
                }
                match judge(app_id, choice) {
                    Some(kept) if kept == *choice => {}
                    Some(kept) => {
                        caps.insert(capability.clone(), kept);
                        changed = true;
                    }
                    None => {
                        caps.remove(capability);
                        deleted.push((app_id.clone(), capability.clone()));
                    }
                }
            }
            if caps.is_empty() {
                apps.remove(app_id);
            }
        }
        if changed || !deleted.is_empty() {
            self.write(profile, apps)?;
        }
        Ok(deleted)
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
fn rom_keys(caps: &BTreeMap<String, Choice>) -> usize {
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

    fn commit(n: u8) -> String {
        format!("{n:02x}").repeat(32)
    }

    /// The player's yes or no, given for one build.
    fn given(allowed: bool) -> Choice {
        given_for(allowed, 1, Some("remote:flathub"))
    }

    fn given_for(allowed: bool, n: u8, maker: Option<&str>) -> Choice {
        Choice {
            allowed,
            build: Some(Build {
                commit: commit(n),
                maker: maker.map(str::to_owned),
            }),
            covers: BTreeSet::new(),
        }
    }

    /// What the file of `profile` holds for (app, capability).
    fn choice(
        store: &Store,
        profile: &str,
        app_id: &str,
        capability: &str,
    ) -> io::Result<Option<Choice>> {
        let mut apps = store.load(profile)?;
        Ok(apps.get_mut(app_id).and_then(|c| c.remove(capability)))
    }

    /// `text` with a valid choice for `@YES` and a commit for `@C`.
    fn filled(text: &str) -> String {
        let yes = serde_json::to_string(&given(true)).expect("encodes");
        text.replace("@YES", &yes).replace("@C", &commit(1))
    }

    /// Every bad file below differs from a good one in one thing.
    #[test]
    fn the_good_file_of_the_bad_ones() {
        let (dir, store) = store();
        store
            .set("p1", APP, "lifecycle", given(false))
            .expect("writes");
        let good = filled(r#"{"version":2,"apps":{"org.example.Racer":{"lifecycle":@YES}}}"#);
        std::fs::write(file(&dir, "p1"), good).expect("write");
        assert_eq!(
            choice(&store, "p1", APP, "lifecycle").expect("reads"),
            Some(given(true))
        );
    }

    #[test]
    fn a_choice_keeps_its_build_and_a_no_may_have_none() {
        let (_dir, store) = store();
        let unasked = Choice {
            allowed: false,
            build: None,
            covers: BTreeSet::new(),
        };
        for c in [
            given_for(true, 1, None),
            given_for(false, 2, Some("image")),
            unasked,
        ] {
            store.set("p1", APP, "roms.all", c.clone()).expect("writes");
            assert_eq!(
                choice(&store, "p1", APP, "roms.all").expect("reads"),
                Some(c)
            );
        }
    }

    /// ADR-064 point 6: only what was held before the list was asked for is judged by it.
    #[test]
    fn reconcile_judges_only_what_is_still_stored_as_it_was() {
        let (dir, store) = store();
        store
            .set("p1", APP, "roms.all", given(true))
            .expect("writes");
        store
            .set("p1", APP, "lifecycle", given(false))
            .expect("writes");
        store
            .set("p1", OTHER_APP, "roms.all", given(true))
            .expect("writes");
        let held = store.load("p1").expect("reads");
        // Meanwhile: another answer for one, and a new one.
        let newer = given_for(true, 2, None);
        store
            .set("p1", APP, "roms.all", newer.clone())
            .expect("writes");
        store
            .set("p1", APP, "roms.snes", newer.clone())
            .expect("writes");
        let deleted = store.reconcile("p1", &held, |_, _| None).expect("writes");
        let both = [(OTHER_APP, "roms.all"), (APP, "lifecycle")];
        assert_eq!(deleted, both.map(|(a, k)| (a.to_owned(), k.to_owned())));
        let left = store.load("p1").expect("reads");
        let kept = [("roms.all", &newer), ("roms.snes", &newer)];
        let kept = kept.map(|(k, c)| (k.to_owned(), c.clone())).into();
        assert_eq!(left, Choices::from([(APP.to_owned(), kept)]));

        let carried = given_for(true, 3, Some("image"));
        let judge = |_: &str, _: &Choice| Some(carried.clone());
        assert!(store
            .reconcile("p1", &left, judge)
            .expect("writes")
            .is_empty());
        assert_eq!(
            choice(&store, "p1", APP, "roms.snes").expect("reads"),
            Some(carried)
        );
        // Nothing to change writes nothing.
        let held = store.load("p1").expect("reads");
        std::fs::remove_file(file(&dir, "p1")).expect("remove");
        let same = |_: &str, c: &Choice| Some(c.clone());
        assert!(store
            .reconcile("p1", &held, same)
            .expect("reads")
            .is_empty());
        assert!(!file(&dir, "p1").exists());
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
        assert_eq!(choice(&store, "p1", APP, "lifecycle").expect("reads"), None);
        store
            .set("p1", APP, "lifecycle", given(false))
            .expect("writes");
        assert_eq!(
            choice(&store, "p1", APP, "lifecycle").expect("reads"),
            Some(given(false))
        );
        assert_eq!(
            choice(&store, "p2", APP, "lifecycle").expect("reads"),
            None,
            "another profile"
        );
        assert_eq!(
            choice(&store, "p1", "org.example.Other", "lifecycle").expect("reads"),
            None
        );
        assert_eq!(choice(&store, "p1", APP, "captures").expect("reads"), None);
        store
            .set("p1", APP, "lifecycle", given(true))
            .expect("writes");
        assert_eq!(
            choice(&store, "p1", APP, "lifecycle").expect("reads"),
            Some(given(true))
        );
    }

    #[test]
    fn the_file_has_a_version_and_is_replaced_whole() {
        let (dir, store) = store();
        store
            .set("p1", APP, "lifecycle", given(false))
            .expect("writes");
        let text = std::fs::read_to_string(file(&dir, "p1")).expect("a file");
        let json: serde_json::Value = serde_json::from_str(&text).expect("json");
        assert_eq!(json["version"], 2);
        assert_eq!(
            json["apps"][APP]["lifecycle"],
            serde_json::json!({"allowed": false, "commit": commit(1), "maker": "remote:flathub"})
        );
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
        store
            .set("p1", APP, "lifecycle", given(false))
            .expect("writes");
        assert_eq!(
            choice(&store, "p1", APP, "lifecycle").expect("reads"),
            Some(given(false))
        );
        assert!(!profiles.join("p1.json.tmp").exists());
    }

    #[test]
    fn a_corrupt_file_fails_closed_and_is_never_overwritten() {
        let (dir, store) = store();
        store
            .set("p1", APP, "lifecycle", given(true))
            .expect("writes");
        for bad in [
            r#"{"version":2,"apps":"#,
            r#"{"version":1,"apps":{"org.example.Racer":{"lifecycle":true}}}"#,
            r#"{"version":3,"apps":{}}"#,
            r#"{"version":2,"apps":{"Racer":{"lifecycle":@YES}}}"#,
            r#"{"version":2,"apps":{"org.example.Racer":{"Bad Key":@YES}}}"#,
            r#"{"version":2,"apps":{},"extra":1}"#,
            r#"{"version":2,"apps":{"org.example.Racer":{"lifecycle":true}}}"#,
            r#"{"version":2,"apps":{"org.example.Racer":{"lifecycle":{"allowed":true}}}}"#,
            r#"{"version":2,"apps":{"org.example.Racer":{"lifecycle":{"allowed":false,"maker":"image"}}}}"#,
            r#"{"version":2,"apps":{"org.example.Racer":{"lifecycle":{"allowed":true,"commit":"a1b2"}}}}"#,
            r#"{"version":2,"apps":{"org.example.Racer":{"lifecycle":{"allowed":true,"commit":"@C","maker":""}}}}"#,
            r#"{"version":2,"apps":{"org.example.Racer":{"lifecycle":{"allowed":true,"commit":"@C","by":"me"}}}}"#,
        ] {
            let bad = &filled(bad);
            std::fs::write(file(&dir, "p1"), bad).expect("write");
            assert!(choice(&store, "p1", APP, "lifecycle").is_err(), "{bad}");
            assert!(
                store.set("p1", APP, "lifecycle", given(false)).is_err(),
                "{bad}"
            );
            assert_eq!(
                std::fs::read_to_string(file(&dir, "p1")).expect("read"),
                *bad
            );
        }
    }

    fn rom(n: usize) -> String {
        format!("rom.{n:040x}")
    }

    /// The covered SHA-1s of a no come back as written; a list no refused request can have makes the
    /// file an error, so every read fails closed (RUY-2202).
    #[test]
    fn a_no_keeps_what_it_covers_and_a_wrong_list_fails_closed() {
        let (dir, store) = store();
        let sha1s = |n: std::ops::Range<usize>| n.map(|n| format!("{n:040x}")).collect();
        let no = |covers| Choice {
            covers,
            ..given(false)
        };
        let good = no(sha1s(1..MAX_COVERS + 1));
        store.set("p1", APP, &rom(0), good.clone()).expect("writes");
        assert_eq!(
            choice(&store, "p1", APP, &rom(0)).expect("reads"),
            Some(good)
        );
        let allow = Choice {
            covers: sha1s(1..2),
            ..given(true)
        };
        for (key, bad) in [
            (rom(0), no(sha1s(1..MAX_COVERS + 2))),
            (rom(0), no(["AB".repeat(20)].into())),
            (rom(0), no(["rom".to_owned()].into())),
            (rom(0), allow),
            ("roms.snes".to_owned(), no(sha1s(1..2))),
        ] {
            let apps = BTreeMap::from([(APP, BTreeMap::from([(key, bad)]))]);
            let text = serde_json::json!({"version": SCHEMA_VERSION, "apps": apps}).to_string();
            std::fs::write(file(&dir, "p1"), &text).expect("write");
            assert!(store.load("p1").is_err(), "{text}");
        }
    }

    #[test]
    fn a_choice_set_and_cleared_is_unset_again() {
        let (dir, store) = store();
        store
            .set("p1", APP, "roms.snes", given(true))
            .expect("writes");
        store
            .set("p1", APP, "lifecycle", given(false))
            .expect("writes");
        assert_eq!(
            choice(&store, "p1", APP, "roms.snes").expect("reads"),
            Some(given(true))
        );
        assert!(store.clear("p1", APP, "roms.snes").expect("clears"));
        assert_eq!(choice(&store, "p1", APP, "roms.snes").expect("reads"), None);
        assert_eq!(
            choice(&store, "p1", APP, "lifecycle").expect("reads"),
            Some(given(false)),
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
            store
                .set("p1", APP, &rom(n), given(n % 2 == 0))
                .expect("writes");
        }
        store
            .set("p1", APP, "roms.all", given(true))
            .expect("other families are not counted");
        let before = std::fs::read(file(&dir, "p1")).expect("a file");
        assert!(matches!(
            store.set("p1", APP, &rom(MAX_ROM_KEYS), given(true)),
            Err(WriteError::Full)
        ));
        assert_eq!(
            std::fs::read(file(&dir, "p1")).expect("a file"),
            before,
            "nothing written"
        );
        assert_eq!(
            choice(&store, "p1", APP, &rom(0)).expect("reads"),
            Some(given(true)),
            "none evicted"
        );
        store
            .set("p1", APP, &rom(1), given(true))
            .expect("a key that is set may change");
        store
            .set("p1", OTHER_APP, &rom(MAX_ROM_KEYS), given(true))
            .expect("per app");
        store
            .set("p2", APP, &rom(MAX_ROM_KEYS), given(true))
            .expect("per profile");
        assert!(store.clear("p1", APP, &rom(0)).expect("clears"));
        store
            .set("p1", APP, &rom(MAX_ROM_KEYS), given(true))
            .expect("room again");
    }

    #[test]
    fn a_file_with_too_many_rom_keys_or_a_key_of_no_family_fails_closed() {
        let (dir, store) = store();
        store
            .set("p1", APP, "lifecycle", given(true))
            .expect("writes");
        let many: BTreeMap<_, _> = (0..=MAX_ROM_KEYS).map(|n| (rom(n), given(true))).collect();
        let text = serde_json::json!({"version": 2, "apps": {APP: many}}).to_string();
        for bad in [
            text.as_str(),
            r#"{"version":2,"apps":{"org.example.Racer":{"captures":@YES}}}"#,
            r#"{"version":2,"apps":{"org.example.Racer":{"bios.psx":@YES}}}"#,
        ] {
            let bad = &filled(bad);
            std::fs::write(file(&dir, "p1"), bad).expect("write");
            assert!(store.load("p1").is_err(), "{}", &bad[..60.min(bad.len())]);
            assert!(store.clear("p1", APP, "lifecycle").is_err());
            assert_eq!(
                std::fs::read_to_string(file(&dir, "p1")).expect("read"),
                *bad
            );
        }
    }

    #[test]
    fn a_file_too_big_is_an_error() {
        let (dir, store) = store();
        store
            .set("p1", APP, "lifecycle", given(true))
            .expect("writes");
        std::fs::write(file(&dir, "p1"), vec![b' '; MAX_FILE as usize + 1]).expect("write");
        assert!(store.load("p1").is_err());
        assert!(matches!(
            store.set("p1", APP, "lifecycle", given(false)),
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
                (0..MAX_APP_KEYS).map(|k| (key(k), given(true))).collect(),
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
            apps.insert(
                last.clone(),
                (0..mid).map(|k| (key(k), given(true))).collect(),
            );
            if pretty(&apps).len() as u64 <= MAX_FILE {
                lo = mid;
            } else {
                hi = mid - 1;
            }
        }
        apps.insert(
            last.clone(),
            (0..lo).map(|k| (key(k), given(true))).collect(),
        );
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
            store.set("p1", &last, &key(keys), given(true)),
            Err(WriteError::TooBig)
        ));
        assert_eq!(
            std::fs::read(file(&dir, "p1")).expect("a file"),
            before,
            "nothing written"
        );
        store
            .set("p1", &last, &key(0), given(true))
            .expect("a write that does not grow the file is not refused");
        assert!(store.clear("p1", &last, &key(0)).expect("clears"));
        assert!(store.clear("p1", &last, &key(1)).expect("clears"));
        store
            .set("p1", &last, &key(keys), given(true))
            .expect("room again after a clear");
    }

    #[test]
    fn the_513th_key_of_an_app_is_refused_and_an_existing_key_may_change() {
        let (dir, store) = store();
        for n in 0..MAX_ROM_KEYS {
            store.set("p1", APP, &rom(n), given(true)).expect("writes");
        }
        for n in 0..(MAX_APP_KEYS - MAX_ROM_KEYS) {
            store.set("p1", APP, &key(n), given(true)).expect("writes");
        }
        let before = std::fs::read(file(&dir, "p1")).expect("a file");
        for next in [
            key(MAX_APP_KEYS),
            "lifecycle".to_owned(),
            "roms.all".to_owned(),
        ] {
            assert!(
                matches!(
                    store.set("p1", APP, &next, given(true)),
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
            .set("p1", APP, &key(3), given(false))
            .expect("a key that is set may change");
        store
            .set("p1", OTHER_APP, "lifecycle", given(true))
            .expect("per app");
        assert!(store.clear("p1", APP, &key(0)).expect("clears"));
        store
            .set("p1", APP, "lifecycle", given(true))
            .expect("room again");
    }

    #[test]
    fn a_file_with_too_many_keys_fails_closed() {
        let (dir, store) = store();
        let many: Choices = [(
            APP.to_owned(),
            (0..=MAX_APP_KEYS).map(|n| (key(n), given(true))).collect(),
        )]
        .into();
        store
            .set("p9", APP, "lifecycle", given(true))
            .expect("writes"); // makes the folder
        std::fs::write(file(&dir, "p1"), pretty(&many)).expect("write");
        assert!(store.load("p1").is_err());
        assert!(store
            .set("p1", OTHER_APP, "lifecycle", given(true))
            .is_err());
    }

    #[test]
    fn only_valid_ids_reach_a_path() {
        let (_dir, store) = store();
        for bad in ["", "../p1", "p1/x", "p 1", &"p".repeat(33)] {
            assert!(
                store.set(bad, APP, "lifecycle", given(true)).is_err(),
                "{bad:?}"
            );
            assert!(choice(&store, bad, APP, "lifecycle").is_err(), "{bad:?}");
            assert!(store.remove(bad).is_err(), "{bad:?}");
        }
        assert!(store.set("p1", "Racer", "lifecycle", given(true)).is_err());
        assert!(store.set("p1", APP, "Life Cycle", given(true)).is_err());
        assert!(store.profiles().expect("lists").is_empty());
    }

    #[test]
    fn a_profile_leaving_takes_its_file() {
        let (dir, store) = store();
        for p in ["p1", "p2", "g1"] {
            store
                .set(p, APP, "lifecycle", given(false))
                .expect("writes");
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
        assert_eq!(choice(&store, "p2", APP, "lifecycle").expect("reads"), None);
        store.remove("p9").expect("nothing there is fine");
    }

    #[cfg(unix)]
    #[test]
    fn folders_and_files_are_root_only() {
        use std::os::unix::fs::PermissionsExt;
        let (dir, store) = store();
        store
            .set("p1", APP, "lifecycle", given(true))
            .expect("writes");
        let mode = |p: &Path| std::fs::metadata(p).expect("stat").permissions().mode() & 0o777;
        assert_eq!(mode(&dir.path().join("platform")), 0o700);
        assert_eq!(mode(&dir.path().join("platform").join(PROFILES)), 0o700);
        assert_eq!(mode(&file(&dir, "p1")), 0o600);
    }
}
