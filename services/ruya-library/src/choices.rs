//! Each profile's choices in the library: the runner choice per `.play` game (RUY-959, 05 section
//! 6.2: `package`, the default, `bundled` or `system`, the values `ruya-play-launch` takes as
//! `--runner`, `ruya_play_launch::parse_choice`, ADR-037), its say over its games (RUY-137,
//! `games::GameChoices`): the installations it linked and the one Play uses per game, and its Play
//! with choices (ADR-048 A13, `play_with.rs`); plus the console's all-profiles Play with layer.
//!
//! One file per profile, `<dir>/<profile>.json` (`/var/lib/ruyaos/library`, the unit's
//! StateDirectory), format 3: `{"format":3,"choices":{"play.<id>":"bundled"},
//! "links":{"<anchor id>":["<item id>"]},"preferred":{"<game id>":"<item id>"},
//! "play_with":{"system:psx":"<app id>","item:rom:<entry-id>":"<app id>"}}`. The all-profiles layer
//! is its own file, `<dir>/all-profiles.console.json` (`CONSOLE_FILE`: a name with a dot is no
//! profile id), format 1: `{"format":1,"play_with":{...}}`. No setter is stored. Any other format is
//! garbled (no migration: RuyaOS is not in production). Every file is written atomically (tmp,
//! sync, rename) like the other services' stores; a file with nothing left goes. A file that does
//! not parse is logged and moved aside (`<file>.corrupt-<time>`) before the next write, never
//! overwritten silently; until then it reads as empty.

use std::collections::BTreeMap;
use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use crate::catalog::Item;
use crate::games::GameChoices;
use crate::play_with::{self, Layer};
use ruya_ids::valid_profile_id;

/// The choice a game has when its profile stored none.
pub const DEFAULT_CHOICE: &str = "package";
/// More than this in a file is read as garbled (a choice or a link is a few dozen bytes).
const MAX_FILE_BYTES: u64 = 256 * 1024;
/// The file of the all-profiles Play with layer, in the choices folder.
pub const CONSOLE_FILE: &str = "all-profiles.console.json";
/// The format of a profile's file.
const PROFILE_FORMAT: u64 = 3;
/// The format of the console's file.
const CONSOLE_FORMAT: u64 = 1;

/// The answer of a choice call, and of the root-only calls (Library1 status strings).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    /// No item (an installation, or a game for SetPreferredInstallation; a ROM item for the Play
    /// with calls) with that id is installed.
    Unknown,
    /// The item is not a `.play` app.
    NotPlay,
    /// A malformed profile id, a choice that is not one of the three, or an installation call that
    /// makes no sense (an installation linked to itself, one of another game, nothing to separate);
    /// for SetPlayWith a key outside the grammar or of an unknown system, an app that is no
    /// current candidate.
    Invalid,
    /// The choice could not be stored.
    Failed,
    /// A root-only call (PutProfileItems, SetActiveProfile) from a caller whose uid is not 0; an
    /// all-profiles SetPlayWith from a temporary guest.
    NotAllowed,
    /// PlayWith: no app plays the item.
    NoApp,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::Unknown => "unknown",
            Status::NotPlay => "not_play",
            Status::Invalid => "invalid",
            Status::Failed => "failed",
            Status::NotAllowed => "not_allowed",
            Status::NoApp => "no_app",
        }
    }
}

/// The Flatpak id of the `.play` item `id` in `items`: the key its choice is stored under.
pub fn play_app(items: &[Item], id: &str) -> Result<String, Status> {
    let item = items.iter().find(|i| i.id == id).ok_or(Status::Unknown)?;
    if item.play.is_none() {
        return Err(Status::NotPlay);
    }
    item.id
        .strip_prefix("flatpak:")
        .map(str::to_owned)
        .ok_or(Status::NotPlay)
}

/// A known choice name (`ruya_play_launch::parse_choice`, the launcher's own list).
pub fn valid_choice(choice: &str) -> bool {
    ruya_play_launch::parse_choice(choice).is_some()
}

/// What one profile chose: the runner per `.play` game (Flatpak id to choice, never "package"),
/// its games' links and preferences, and its Play with layer.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ProfileState {
    pub runners: BTreeMap<String, String>,
    pub games: GameChoices,
    pub play_with: Layer,
}

/// What the console's file holds: the all-profiles Play with layer.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ConsoleState {
    pub play_with: Layer,
}

/// A state one file holds.
trait Stored: Default {
    fn parse(bytes: &[u8]) -> Result<Self, String>;
    fn serialise(&self) -> Vec<u8>;
    fn is_empty(&self) -> bool;
}

impl Stored for ProfileState {
    fn parse(bytes: &[u8]) -> Result<Self, String> {
        parse_profile(bytes)
    }

    fn serialise(&self) -> Vec<u8> {
        serde_json::json!({
            "format": PROFILE_FORMAT,
            "choices": self.runners,
            "links": self.games.links,
            "preferred": self.games.preferred,
            "play_with": self.play_with,
        })
        .to_string()
        .into_bytes()
    }

    fn is_empty(&self) -> bool {
        self.runners.is_empty() && self.games.is_empty() && self.play_with.is_empty()
    }
}

impl Stored for ConsoleState {
    fn parse(bytes: &[u8]) -> Result<Self, String> {
        let v = document(bytes, CONSOLE_FORMAT)?;
        Ok(ConsoleState {
            play_with: play_with_layer(&v)?,
        })
    }

    fn serialise(&self) -> Vec<u8> {
        serde_json::json!({ "format": CONSOLE_FORMAT, "play_with": self.play_with })
            .to_string()
            .into_bytes()
    }

    fn is_empty(&self) -> bool {
        self.play_with.is_empty()
    }
}

impl ProfileState {
    pub fn is_empty(&self) -> bool {
        Stored::is_empty(self)
    }
}

/// The store of every profile's choices and of the console's all-profiles layer.
pub struct Choices {
    dir: PathBuf,
    /// One change at a time: a change reads, changes and writes a file.
    writing: Mutex<()>,
}

/// What a file says. Garbled when it does not parse.
enum Read<S> {
    State(S),
    Garbled(String),
}

impl Choices {
    pub fn new(dir: impl Into<PathBuf>) -> Choices {
        Choices {
            dir: dir.into(),
            writing: Mutex::new(()),
        }
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    fn path(&self, profile: &str) -> PathBuf {
        self.dir.join(format!("{profile}.json"))
    }

    fn console_path(&self) -> PathBuf {
        self.dir.join(CONSOLE_FILE)
    }

    fn read<S: Stored>(path: &Path) -> io::Result<Read<S>> {
        let bytes = match fs::read(path) {
            Ok(b) => b,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Read::State(S::default())),
            Err(e) => return Err(e),
        };
        if bytes.len() as u64 > MAX_FILE_BYTES {
            return Ok(Read::Garbled("too big".into()));
        }
        Ok(match S::parse(&bytes) {
            Ok(state) => Read::State(state),
            Err(why) => Read::Garbled(why),
        })
    }

    /// What the file at `path` holds: empty when it holds nothing or is garbled (logged).
    fn load<S: Stored>(path: &Path) -> Result<S, Status> {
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
    fn change<S: Stored>(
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
            match fs::remove_file(path) {
                Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(fail(e)),
                _ => {}
            }
        } else {
            write_atomic(&self.dir, path, &state.serialise()).map_err(fail)?;
        }
        Ok((true, state))
    }

    /// Everything the profile chose: nothing when it chose nothing, or when the file is garbled
    /// (logged).
    pub fn state(&self, profile: &str) -> Result<ProfileState, Status> {
        if !valid_profile_id(profile) {
            return Err(Status::Invalid);
        }
        Self::load(&self.path(profile))
    }

    /// The console's all-profiles layer: empty when there is none, or when the file is garbled
    /// (logged).
    pub fn console(&self) -> Result<ConsoleState, Status> {
        Self::load(&self.console_path())
    }

    /// The profile's choice for the game with Flatpak id `app`: [`DEFAULT_CHOICE`] when none is
    /// stored (or the file is garbled, which is logged).
    pub fn get(&self, profile: &str, app: &str) -> Result<String, Status> {
        Ok(self
            .state(profile)?
            .runners
            .get(app)
            .cloned()
            .unwrap_or_else(|| DEFAULT_CHOICE.to_owned()))
    }

    /// Stores the profile's choice for `app` ([`DEFAULT_CHOICE`] removes the entry, and the file
    /// with its last entry). True when the choice differs from before.
    pub fn set(&self, profile: &str, app: &str, choice: &str) -> Result<bool, Status> {
        if !valid_profile_id(profile) || !valid_choice(choice) {
            return Err(Status::Invalid);
        }
        self.update(profile, |state| {
            let before = state
                .runners
                .get(app)
                .map_or(DEFAULT_CHOICE, String::as_str);
            if before == choice {
                return Ok(false);
            }
            if choice == DEFAULT_CHOICE {
                state.runners.remove(app);
            } else {
                state.runners.insert(app.to_owned(), choice.to_owned());
            }
            Ok(true)
        })
        .map(|(changed, _)| changed)
    }

    /// Changes the profile's state with `change` (Ok(true): it changed something) and stores the
    /// result; the file goes with the last choice. Answers whether it changed, and the state after.
    pub fn update(
        &self,
        profile: &str,
        change: impl FnOnce(&mut ProfileState) -> Result<bool, Status>,
    ) -> Result<(bool, ProfileState), Status> {
        if !valid_profile_id(profile) {
            return Err(Status::Invalid);
        }
        self.change(&self.path(profile), change)
    }

    /// Changes the console's all-profiles layer with `change`, as `update` a profile's.
    pub fn update_console(
        &self,
        change: impl FnOnce(&mut ConsoleState) -> Result<bool, Status>,
    ) -> Result<(bool, ConsoleState), Status> {
        self.change(&self.console_path(), change)
    }
}

/// The JSON object of a file of `format`.
fn document(bytes: &[u8], format: u64) -> Result<serde_json::Value, String> {
    let v: serde_json::Value = serde_json::from_slice(bytes).map_err(|e| e.to_string())?;
    if v.get("format").and_then(serde_json::Value::as_u64) != Some(format) {
        return Err(format!("not format {format}"));
    }
    Ok(v)
}

/// The object under `key` (an empty one when it is absent).
fn object(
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

/// The `play_with` object of a file: every key in the grammar, every app a Flatpak id, at most
/// `play_with::MAX_KEYS`.
fn play_with_layer(v: &serde_json::Value) -> Result<Layer, String> {
    let layer = object(v, "play_with")?;
    if layer.len() > play_with::MAX_KEYS {
        return Err("too many Play with choices".into());
    }
    layer
        .iter()
        .map(|(key, app)| match app.as_str() {
            Some(app) if play_with::valid_entry(key, app) => Ok((key.clone(), app.to_owned())),
            _ => Err(format!("{key:?} has no valid Play with choice")),
        })
        .collect()
}

fn parse_profile(bytes: &[u8]) -> Result<ProfileState, String> {
    let v = document(bytes, PROFILE_FORMAT)?;
    let runners = object(&v, "choices")?
        .iter()
        .map(|(app, c)| match c.as_str() {
            Some(c) if valid_choice(c) && c != DEFAULT_CHOICE => Ok((app.clone(), c.to_owned())),
            _ => Err(format!("{app} has no valid choice")),
        })
        .collect::<Result<_, String>>()?;
    let item = |id: &str| match ruya_ids::parse_item(id) {
        Some(_) => Ok(id.to_owned()),
        None => Err(format!("{id:?} is not an item id")),
    };
    let links = object(&v, "links")?
        .iter()
        .map(|(anchor, members)| {
            let members = members
                .as_array()
                .filter(|m| !m.is_empty())
                .ok_or_else(|| format!("the link of {anchor} is not a list"))?
                .iter()
                .map(|m| {
                    m.as_str()
                        .map_or_else(|| Err("a link that is not text".into()), item)
                })
                .collect::<Result<Vec<String>, String>>()?;
            Ok((item(anchor)?, members))
        })
        .collect::<Result<_, String>>()?;
    let preferred = object(&v, "preferred")?
        .iter()
        .map(|(game, i)| {
            let i = i
                .as_str()
                .ok_or_else(|| format!("the preference of {game} is not text"))?;
            Ok((item(game)?, item(i)?))
        })
        .collect::<Result<_, String>>()?;
    Ok(ProfileState {
        runners,
        games: GameChoices { links, preferred },
        play_with: play_with_layer(&v)?,
    })
}

/// `path` written through `<path>.tmp`, on disk before the rename, so a power cut leaves the old
/// file or the new one.
fn write_atomic(dir: &Path, path: &Path, bytes: &[u8]) -> io::Result<()> {
    fs::create_dir_all(dir)?;
    let mut tmp = path.as_os_str().to_os_string();
    tmp.push(".tmp");
    let tmp = PathBuf::from(tmp);
    {
        let mut file = fs::File::create(&tmp)?;
        file.write_all(bytes)?;
        file.sync_all()?;
    }
    fs::rename(&tmp, path)
}

/// Renames `path` to `<path>.corrupt-<unix seconds>`, so a later garbled file never replaces an
/// earlier copy.
fn move_aside(path: &Path) -> io::Result<PathBuf> {
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    let mut name = path.as_os_str().to_os_string();
    name.push(format!(".corrupt-{secs}"));
    let aside = PathBuf::from(name);
    fs::rename(path, &aside)?;
    Ok(aside)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::{Kind, Source};
    use crate::play::PlayInfo;

    fn item(id: &str, play: bool) -> Item {
        Item {
            id: id.into(),
            kind: Kind::Game,
            title: id.into(),
            source: if id.starts_with("steam:") {
                Source::Steam
            } else {
                Source::Flatpak
            },
            launch: id.into(),
            art: Vec::new(),
            last_played: 0,
            play: play.then(PlayInfo::default),
            declared: Vec::new(),
            rom: None,
            systems: Vec::new(),
            image: false,
        }
    }

    #[test]
    fn only_an_installed_play_item_takes_a_choice() {
        let items = [
            item("flatpak:play.com.example.hop", true),
            item("flatpak:org.example.App", false),
            item("flatpak:play.from.elsewhere", false),
            item("steam:220", false),
        ];
        assert_eq!(
            play_app(&items, "flatpak:play.com.example.hop").as_deref(),
            Ok("play.com.example.hop")
        );
        assert_eq!(
            play_app(&items, "flatpak:org.example.App"),
            Err(Status::NotPlay)
        );
        assert_eq!(
            play_app(&items, "flatpak:play.from.elsewhere"),
            Err(Status::NotPlay),
            "a play.* app of another remote is a plain item"
        );
        assert_eq!(play_app(&items, "steam:220"), Err(Status::NotPlay));
        assert_eq!(
            play_app(&items, "flatpak:play.not.installed"),
            Err(Status::Unknown)
        );
    }

    #[test]
    fn the_choice_is_per_profile_and_package_is_the_default() {
        let dir = tempfile::tempdir().unwrap();
        let c = Choices::new(dir.path());
        assert_eq!(c.get("p1", "play.a").as_deref(), Ok("package"));
        assert_eq!(c.set("p1", "play.a", "bundled"), Ok(true));
        assert_eq!(c.set("p2", "play.a", "system"), Ok(true));
        assert_eq!(c.get("p1", "play.a").as_deref(), Ok("bundled"));
        assert_eq!(c.get("p2", "play.a").as_deref(), Ok("system"));
        assert_eq!(c.get("p3", "play.a").as_deref(), Ok("package"));
        assert_eq!(c.get("p1", "play.b").as_deref(), Ok("package"));
        assert_eq!(c.set("p1", "play.a", "bundled"), Ok(false), "no change");
        assert!(dir.path().join("p1.json").is_file());
    }

    #[test]
    fn a_choice_survives_a_new_store_on_the_same_folder() {
        let dir = tempfile::tempdir().unwrap();
        Choices::new(dir.path())
            .set("p1", "play.a", "system")
            .unwrap();
        assert_eq!(
            Choices::new(dir.path()).get("p1", "play.a").as_deref(),
            Ok("system")
        );
    }

    #[test]
    fn package_clears_the_entry_and_the_last_one_the_file() {
        let dir = tempfile::tempdir().unwrap();
        let c = Choices::new(dir.path());
        c.set("p1", "play.a", "bundled").unwrap();
        c.set("p1", "play.b", "system").unwrap();
        assert_eq!(c.set("p1", "play.a", "package"), Ok(true));
        assert_eq!(c.get("p1", "play.a").as_deref(), Ok("package"));
        let text = fs::read_to_string(dir.path().join("p1.json")).unwrap();
        assert!(!text.contains("play.a"), "{text}");
        assert_eq!(c.set("p1", "play.b", "package"), Ok(true));
        assert!(!dir.path().join("p1.json").exists());
        assert_eq!(c.set("p1", "play.b", "package"), Ok(false));
    }

    #[test]
    fn an_unknown_choice_or_a_malformed_profile_is_invalid() {
        let dir = tempfile::tempdir().unwrap();
        let c = Choices::new(dir.path());
        for choice in ["", "Bundled", "proton", "--runner=system"] {
            assert_eq!(
                c.set("p1", "play.a", choice),
                Err(Status::Invalid),
                "{choice}"
            );
        }
        for profile in ["", "../etc", "a/b", &"x".repeat(33)] {
            assert_eq!(
                c.set(profile, "play.a", "system"),
                Err(Status::Invalid),
                "{profile}"
            );
            assert_eq!(c.get(profile, "play.a"), Err(Status::Invalid), "{profile}");
        }
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    }

    #[test]
    fn a_garbled_file_reads_as_no_choice_and_is_moved_aside_before_a_write() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("p1.json");
        fs::write(&file, b"{ not json").unwrap();
        let c = Choices::new(dir.path());
        assert_eq!(c.get("p1", "play.a").as_deref(), Ok("package"));
        assert_eq!(
            fs::read(&file).unwrap(),
            b"{ not json",
            "a read changes nothing"
        );
        assert_eq!(c.set("p1", "play.a", "system"), Ok(true));
        let aside: Vec<_> = fs::read_dir(dir.path())
            .unwrap()
            .flatten()
            .filter(|e| {
                e.file_name()
                    .to_string_lossy()
                    .starts_with("p1.json.corrupt-")
            })
            .collect();
        assert_eq!(aside.len(), 1);
        assert_eq!(fs::read(aside[0].path()).unwrap(), b"{ not json");
        assert_eq!(c.get("p1", "play.a").as_deref(), Ok("system"));
    }

    fn linked() -> GameChoices {
        let mut games = GameChoices::default();
        games.links.insert(
            "flatpak:org.example.Racer".into(),
            vec!["flatpak:play.org.example.racer".into()],
        );
        games.preferred.insert(
            "flatpak:org.example.Racer".into(),
            "flatpak:org.example.Racer".into(),
        );
        games
    }

    #[test]
    fn links_and_preferences_are_stored_with_the_runner_choices_as_format_3() {
        let dir = tempfile::tempdir().unwrap();
        let c = Choices::new(dir.path());
        c.set("p1", "play.a", "system").unwrap();
        let (changed, after) = c
            .update("p1", |s| {
                s.games = linked();
                Ok(true)
            })
            .unwrap();
        assert!(changed);
        assert_eq!(
            after.runners.get("play.a").map(String::as_str),
            Some("system")
        );
        let again = Choices::new(dir.path()).state("p1").unwrap();
        assert_eq!(again, after, "back after a restart");
        let text = fs::read_to_string(dir.path().join("p1.json")).unwrap();
        assert!(text.contains("\"format\":3"), "{text}");
        assert_eq!(
            c.state("p2").unwrap(),
            ProfileState::default(),
            "per profile"
        );
        // Nothing changed: nothing written.
        assert_eq!(c.update("p1", |_| Ok(false)).map(|(c, _)| c), Ok(false));
        // The last choice gone: the file goes.
        c.set("p1", "play.a", "package").unwrap();
        c.update("p1", |s| {
            s.games = GameChoices::default();
            Ok(true)
        })
        .unwrap();
        assert!(!dir.path().join("p1.json").exists());
    }

    /// No migration (RuyaOS is not in production): a file of an older format is garbled, read as
    /// empty and moved aside before the next write.
    #[test]
    fn an_older_format_is_garbled_and_moved_aside() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("p1.json");
        fs::write(&file, br#"{"format":2,"choices":{"play.a":"bundled"}}"#).unwrap();
        let c = Choices::new(dir.path());
        assert_eq!(c.state("p1").unwrap(), ProfileState::default());
        c.set("p1", "play.b", "system").unwrap();
        assert_eq!(c.get("p1", "play.a").as_deref(), Ok("package"));
        let text = fs::read_to_string(&file).unwrap();
        assert!(text.contains("\"format\":3"), "{text}");
        assert_eq!(
            fs::read_dir(dir.path()).unwrap().count(),
            2,
            "the file and its copy aside"
        );
    }

    #[test]
    fn a_link_or_preference_that_is_no_item_id_garbles_the_file() {
        for body in [
            r#"{"format":3,"choices":{},"links":{"flatpak:a":[]},"preferred":{}}"#,
            r#"{"format":3,"choices":{},"links":{"flatpak:a":["nope:1"]},"preferred":{}}"#,
            r#"{"format":3,"choices":{},"links":{"steam:x":["flatpak:a"]},"preferred":{}}"#,
            r#"{"format":3,"choices":{},"links":{},"preferred":{"flatpak:a":7}}"#,
            r#"{"format":3,"choices":{},"links":[],"preferred":{}}"#,
            r#"{"format":3,"play_with":{"system:PSX":"org.example.Emu"}}"#,
            r#"{"format":3,"play_with":{"system:psx":"../../bin/sh"}}"#,
            r#"{"format":3,"play_with":{"item:steam:220":"org.example.Emu"}}"#,
            r#"{"format":3,"play_with":{"system:psx":7}}"#,
            r#"{"format":3,"play_with":[]}"#,
            r#"{"format":2,"choices":{}}"#,
            r#"{"format":4}"#,
            r#"{"choices":{}}"#,
        ] {
            assert!(parse_profile(body.as_bytes()).is_err(), "{body}");
        }
        assert!(parse_profile(br#"{"format":3}"#).unwrap().is_empty());
    }

    #[test]
    fn the_status_strings_are_the_contracts() {
        let all = [
            Status::Ok,
            Status::Unknown,
            Status::NotPlay,
            Status::Invalid,
            Status::Failed,
            Status::NotAllowed,
            Status::NoApp,
        ];
        let xml = include_str!("../../../api/dbus/org.ruyaos.Library1.xml");
        for s in all {
            assert!(xml.contains(&format!("\"{}\"", s.as_str())), "{s:?}");
        }
    }

    #[test]
    fn the_play_with_layer_is_stored_with_the_profile_and_the_console_layer_alone() {
        let dir = tempfile::tempdir().unwrap();
        let c = Choices::new(dir.path());
        c.update("p1", |s| {
            s.play_with
                .insert("system:psx".into(), "org.example.Emu".into());
            Ok(true)
        })
        .unwrap();
        c.update_console(|s| {
            s.play_with
                .insert("system:snes".into(), "org.example.Other".into());
            Ok(true)
        })
        .unwrap();
        let again = Choices::new(dir.path());
        assert_eq!(
            again
                .state("p1")
                .unwrap()
                .play_with
                .get("system:psx")
                .map(String::as_str),
            Some("org.example.Emu")
        );
        assert!(
            again.state("p2").unwrap().play_with.is_empty(),
            "per profile"
        );
        assert_eq!(
            again
                .console()
                .unwrap()
                .play_with
                .get("system:snes")
                .map(String::as_str),
            Some("org.example.Other")
        );
        let console = fs::read_to_string(dir.path().join(CONSOLE_FILE)).unwrap();
        assert_eq!(
            console, r#"{"format":1,"play_with":{"system:snes":"org.example.Other"}}"#,
            "no setter is stored"
        );
        // The console layer emptied: its file goes.
        c.update_console(|s| {
            s.play_with.clear();
            Ok(true)
        })
        .unwrap();
        assert!(!dir.path().join(CONSOLE_FILE).exists());
    }

    #[test]
    fn a_corrupt_console_file_reads_as_empty_and_is_moved_aside_before_a_write() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join(CONSOLE_FILE);
        fs::write(&file, b"{ not json").unwrap();
        let c = Choices::new(dir.path());
        assert_eq!(c.console().unwrap(), ConsoleState::default());
        assert_eq!(
            fs::read(&file).unwrap(),
            b"{ not json",
            "a read changes nothing"
        );
        c.update_console(|s| {
            s.play_with
                .insert("system:psx".into(), "org.example.Emu".into());
            Ok(true)
        })
        .unwrap();
        let aside: Vec<_> = fs::read_dir(dir.path())
            .unwrap()
            .flatten()
            .filter(|e| {
                e.file_name()
                    .to_string_lossy()
                    .starts_with("all-profiles.console.json.corrupt-")
            })
            .collect();
        assert_eq!(aside.len(), 1);
        assert_eq!(fs::read(aside[0].path()).unwrap(), b"{ not json");
        assert_eq!(c.console().unwrap().play_with.len(), 1);
        // Too big is garbled too.
        fs::write(&file, vec![b' '; MAX_FILE_BYTES as usize + 1]).unwrap();
        assert_eq!(c.console().unwrap(), ConsoleState::default());
    }

    #[test]
    fn the_console_file_is_no_profile() {
        assert!(!valid_profile_id(CONSOLE_FILE.trim_end_matches(".json")));
    }
}
