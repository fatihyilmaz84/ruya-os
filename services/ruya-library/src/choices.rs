//! Each profile's choices in the library: the runner choice per `.play` game (RUY-959, 05 section
//! 6.2: `package`, the default, `bundled` or `system`, the values `ruya-play-launch` takes as
//! `--runner`, `ruya_play_launch::parse_choice`, ADR-037), which controller each game sees (RUY-2340,
//! `controller.rs`: `match` or `xbox`, no entry when the console decides), its say over its games
//! (RUY-137, `games::GameChoices`): the installations it linked and the one Play uses per game, and
//! its Play with choices (ADR-048 A13, `play_with.rs`), its Home (RUY-1879, `home.rs`) and its views of the
//! library's pages (RUY-1914, `views.rs`); plus the console's all-profiles Play with layer.
//!
//! One file per profile, `<dir>/<profile>.json` (`/var/lib/ruyaos/library`, the unit's
//! StateDirectory), format 7: `{"format":7,"choices":{"play.<id>":"bundled"},
//! "controllers":{"<app id>":"xbox"},
//! "links":{"<anchor id>":["<item id>"]},"preferred":{"<game id>":"<item id>"},
//! "play_with":{"system:psx":{"app":"<app id>","commit":"<commit>","maker":"<maker>"}},
//! "home":{"rows":[{"id":"continue","hidden":false}],"pinned":["<item id>"],"hidden":["<item id>"]},
//! "views":{"games":{"source":["rom"],"system":["psx"],"query":"","sort":"played","size":"medium"}}}`
//! (no rows: the default ones; no view: the default one; `maker` only when the app has one, ADR-064).
//! The all-profiles layer is its own file, `<dir>/all-profiles.console.json` (`CONSOLE_FILE`: a name
//! with a dot is no profile id), format 2: `{"format":2,"play_with":{...}}`. No setter is stored. Any other format is
//! garbled (no migration: RuyaOS is not in production). Every file is written atomically (tmp,
//! sync, rename) like the other services' stores; a file with nothing left goes. A file that does
//! not parse is logged and moved aside (`<file>.corrupt-<time>`) before the next write, never
//! overwritten silently; until then it reads as empty (all of that is `store.rs`, shared with
//! `added.rs`).
//!
//! What a profile chose about a Flatpak app goes with the app (ADR-064 point 6, `ProfileState::forget`):
//! the watch hands every complete list of the installed apps here, with what was kept before the list
//! was read (`Kept`).

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

use crate::catalog::Item;
use crate::controller::Pads;
use crate::games::GameChoices;
use crate::home::HomeLayout;
use crate::installed::App;
use crate::play_with::{self, Choice, Layer};
use crate::store::{document, object, original_name, Store, Stored};
use crate::views::Views;
use ruya_flatpak::maker::Build;
use ruya_ids::{parse_item, valid_profile_id, ItemId};

/// The choice a game has when its profile stored none.
pub const DEFAULT_CHOICE: &str = "package";
/// The file of the all-profiles Play with layer, in the choices folder.
pub const CONSOLE_FILE: &str = "all-profiles.console.json";
/// After the profile's id in the name of its file.
const PROFILE_SUFFIX: &str = ".json";
/// The format of a profile's file.
const PROFILE_FORMAT: u64 = 7;
/// The format of the console's file.
const CONSOLE_FORMAT: u64 = 2;
/// The most bytes of either file: `play_with::MAX_KEYS` choices with their builds and a full Home.
pub const MAX_BYTES: u64 = 1024 * 1024;

/// The answer of a choice call, of `ListItems` and of the root-only call (Library1 status strings).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    /// `ListItems`: a first read of the profile's library has not ended (`first_reads.rs`).
    Reading,
    /// No item (an installation, or a game for SetPreferredInstallation; a ROM item for the Play
    /// with calls) with that id is installed; for the Home calls also a row or a pin the layout
    /// does not hold.
    Unknown,
    /// The item is not a `.play` app.
    NotPlay,
    /// The controller calls: the console does not ask which controller this app sees
    /// (`controller::app_of`).
    NoChoice,
    /// A malformed profile id, a choice that is not one of the three, or an installation call that
    /// makes no sense (an installation linked to itself, one of another game, nothing to separate);
    /// for SetPlayWith a key outside the grammar or of an unknown system, an app that is no
    /// current candidate.
    Invalid,
    /// The choice could not be stored.
    Failed,
    /// The root-only call (PutProfileItems) from a caller whose uid is not 0; an
    /// all-profiles SetPlayWith from a temporary guest.
    NotAllowed,
    /// PlayWith: no app plays the item.
    NoApp,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::Reading => "reading",
            Status::Unknown => "unknown",
            Status::NotPlay => "not_play",
            Status::NoChoice => "no_choice",
            Status::Invalid => "invalid",
            Status::Failed => "failed",
            Status::NotAllowed => "not_allowed",
            Status::NoApp => "no_app",
        }
    }
}

/// The Flatpak item `id` among the Flatpak items `items` with its Flatpak id, the key a choice about
/// it is stored under. An item of another source is `other`, whoever has it.
pub fn flatpak_app<'a>(
    items: &'a [Item],
    id: &str,
    other: Status,
) -> Result<(&'a str, &'a Item), Status> {
    if matches!(parse_item(id), Some(ItemId::Steam(_) | ItemId::Rom(_))) {
        return Err(other);
    }
    let item = items.iter().find(|i| i.id == id).ok_or(Status::Unknown)?;
    Ok((app_of(&item.id).ok_or(other)?, item))
}

/// The Flatpak id of the `.play` item `id` among the Flatpak items `items`.
pub fn play_app(items: &[Item], id: &str) -> Result<String, Status> {
    let (app, item) = flatpak_app(items, id, Status::NotPlay)?;
    match item.play {
        Some(_) => Ok(app.to_owned()),
        None => Err(Status::NotPlay),
    }
}

/// A known choice name (`ruya_play_launch::parse_choice`, the launcher's own list).
pub fn valid_choice(choice: &str) -> bool {
    ruya_play_launch::parse_choice(choice).is_some()
}

/// The profile whose file (`<id>.json`), a copy of it moved aside or the temporary file of a write
/// that never ended (a power cut) `name` is. The console's files have a dot before their `.json`, so
/// they are nobody's; `all-profiles.json` is the profile `all-profiles`' file.
fn profile_of(name: &str) -> Option<&str> {
    original_name(name)
        .strip_suffix(PROFILE_SUFFIX)
        .filter(|id| valid_profile_id(id))
}

/// What one profile chose: the runner per `.play` game (Flatpak id to choice, never "package"),
/// the controller per app (Flatpak id to pads; no entry when the console decides), its games' links
/// and preferences, its Play with layer, its Home and its library views.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ProfileState {
    pub runners: BTreeMap<String, String>,
    pub controllers: BTreeMap<String, Pads>,
    pub games: GameChoices,
    pub play_with: Layer,
    pub home: HomeLayout,
    pub views: Views,
}

/// What the console's file holds: the all-profiles Play with layer.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ConsoleState {
    pub play_with: Layer,
}

/// The installed Flatpak apps with their build, `None` while it cannot be told: a whole list.
pub type InstalledApps<'a> = BTreeMap<&'a str, Option<&'a Build>>;

/// `apps`, a whole list of `Installed::read`, by app id.
pub fn by_id(apps: &[App]) -> InstalledApps<'_> {
    apps.iter()
        .map(|app| (app.id.as_str(), app.build.as_ref()))
        .collect()
}

/// Everything that is kept, as it was read at one moment.
#[derive(Debug, Clone, Default)]
pub struct Kept {
    /// The profiles that chose something.
    pub profiles: BTreeMap<String, ProfileState>,
    pub console: ConsoleState,
}

/// The Flatpak app that the item `id` is.
fn app_of(id: &str) -> Option<&str> {
    match parse_item(id)? {
        ItemId::Flatpak(app) => Some(app),
        _ => None,
    }
}

/// `app`'s entry in `choices` is `choice` from now on, none for the default. True when it differs
/// from before.
fn put<T: PartialEq>(choices: &mut BTreeMap<String, T>, app: &str, choice: Option<T>) -> bool {
    if choices.get(app) == choice.as_ref() {
        return false;
    }
    match choice {
        Some(choice) => choices.insert(app.to_owned(), choice),
        None => choices.remove(app),
    };
    true
}

impl Stored for ProfileState {
    const MAX_BYTES: u64 = MAX_BYTES;

    fn parse(bytes: &[u8]) -> Result<Self, String> {
        parse_profile(bytes)
    }

    fn serialise(&self) -> Vec<u8> {
        let controllers: BTreeMap<&str, &str> = self
            .controllers
            .iter()
            .map(|(app, pads)| (app.as_str(), pads.as_str()))
            .collect();
        serde_json::json!({
            "format": PROFILE_FORMAT,
            "choices": self.runners,
            "controllers": controllers,
            "links": self.games.links,
            "preferred": self.games.preferred,
            "play_with": layer_json(&self.play_with),
            "home": self.home.to_json(),
            "views": self.views.to_json(),
        })
        .to_string()
        .into_bytes()
    }

    fn is_empty(&self) -> bool {
        self.runners.is_empty()
            && self.controllers.is_empty()
            && self.games.is_empty()
            && self.play_with.is_empty()
            && self.home.is_empty()
            && self.views.is_empty()
    }
}

impl Stored for ConsoleState {
    const MAX_BYTES: u64 = MAX_BYTES;

    fn parse(bytes: &[u8]) -> Result<Self, String> {
        let v = document(bytes, CONSOLE_FORMAT)?;
        Ok(ConsoleState {
            play_with: play_with_layer(&v)?,
        })
    }

    fn serialise(&self) -> Vec<u8> {
        serde_json::json!({ "format": CONSOLE_FORMAT, "play_with": layer_json(&self.play_with) })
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

    /// The Flatpak apps the runner and controller choices, the links, the preferences and Home name.
    fn apps(&self) -> BTreeSet<&str> {
        let links = self.games.links.iter();
        let linked = links.flat_map(|(anchor, members)| std::iter::once(anchor).chain(members));
        let preferred = self.games.preferred.iter();
        linked
            .chain(preferred.flat_map(|(game, installation)| [game, installation]))
            .chain(self.home.items())
            .filter_map(|id| app_of(id))
            .chain(self.runners.keys().map(String::as_str))
            .chain(self.controllers.keys().map(String::as_str))
            .collect()
    }

    /// Forgets the runner choice, the controller choice, the link, the preference, the pin and the
    /// hidden mark of each Flatpak app that is not `installed`, and brings the Play with choices in
    /// line with the list (`play_with::reconcile`). Only what `held`, the state before the list was read, names too: an
    /// app installed since is not gone. A pin or a hidden mark of an app the player had linked goes
    /// on under the rest of the link. Every other installation keeps its own: a Steam game whose
    /// drive is out is absent, not removed. True when the state changed.
    pub fn forget(&mut self, held: &ProfileState, installed: &InstalledApps) -> bool {
        let mut gone = held.apps();
        gone.retain(|app| !installed.contains_key(app));
        let changed = play_with::reconcile(&mut self.play_with, &held.play_with, installed);
        if self.apps().is_disjoint(&gone) {
            return changed;
        }
        let is_gone = |id: &str| app_of(id).is_some_and(|app| gone.contains(app));
        self.home.leave(is_gone, |id| self.games.heir(id, is_gone));
        self.games.forget(is_gone);
        self.runners.retain(|app, _| !gone.contains(app.as_str()));
        self.controllers
            .retain(|app, _| !gone.contains(app.as_str()));
        true
    }
}

/// The store of every profile's choices and of the console's all-profiles layer.
pub struct Choices {
    store: Store,
}

impl Choices {
    pub fn new(dir: impl Into<PathBuf>) -> Choices {
        Choices {
            store: Store::new(dir),
        }
    }

    pub fn dir(&self) -> &Path {
        self.store.dir()
    }

    fn path(&self, profile: &str) -> PathBuf {
        self.store.dir().join(format!("{profile}{PROFILE_SUFFIX}"))
    }

    fn console_path(&self) -> PathBuf {
        self.store.dir().join(CONSOLE_FILE)
    }

    /// Everything the profile chose: nothing when it chose nothing, or when the file is garbled
    /// (logged).
    pub fn state(&self, profile: &str) -> Result<ProfileState, Status> {
        if !valid_profile_id(profile) {
            return Err(Status::Invalid);
        }
        Store::load(&self.path(profile))
    }

    /// The console's all-profiles layer: empty when there is none, or when the file is garbled
    /// (logged).
    pub fn console(&self) -> Result<ConsoleState, Status> {
        Store::load(&self.console_path())
    }

    /// Everything that is kept now. A file that cannot be read is left out (logged): nothing of it is
    /// forgotten.
    pub fn kept(&self) -> Kept {
        let state = |id: String| {
            let state = self.state(&id).ok().filter(|state| !state.is_empty())?;
            Some((id, state))
        };
        Kept {
            profiles: self.profiles().into_iter().filter_map(state).collect(),
            console: self.console().unwrap_or_default(),
        }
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
        let choice = (choice != DEFAULT_CHOICE).then(|| choice.to_owned());
        self.update(profile, |state| Ok(put(&mut state.runners, app, choice)))
            .map(|(changed, _)| changed)
    }

    /// The controller the profile chose for the app with Flatpak id `app`; `None`: the console
    /// decides.
    pub fn controller(&self, profile: &str, app: &str) -> Result<Option<Pads>, Status> {
        Ok(self.state(profile)?.controllers.get(app).copied())
    }

    /// Stores that choice, as `set` does the runner's.
    pub fn set_controller(
        &self,
        profile: &str,
        app: &str,
        choice: Option<Pads>,
    ) -> Result<bool, Status> {
        self.update(profile, |state| {
            Ok(put(&mut state.controllers, app, choice))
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
        self.store.change(&self.path(profile), change)
    }

    /// The profiles with a file, a copy of it moved aside or a write that never ended; none when the
    /// folder cannot be read (logged).
    pub fn profiles(&self) -> BTreeSet<String> {
        self.names_of(self.store.names())
    }

    /// Removes those files of the profiles `gone` (ADR-062): who of them had one. What cannot be
    /// removed is logged and stays until the next answer of Profiles1.
    pub fn drop_profiles(&self, gone: &BTreeSet<String>) -> BTreeSet<String> {
        let of_gone = |name: &str| profile_of(name).is_some_and(|id| gone.contains(id));
        self.names_of(self.store.remove(of_gone))
    }

    /// Whose files `names` are.
    fn names_of(&self, names: std::io::Result<Vec<String>>) -> BTreeSet<String> {
        names
            .unwrap_or_else(|err| {
                let dir = self.dir().display();
                eprintln!("ruya-library: {dir} cannot be read or cleaned up: {err}");
                Vec::new()
            })
            .iter()
            .filter_map(|name| profile_of(name))
            .map(str::to_owned)
            .collect()
    }

    /// Changes the console's all-profiles layer with `change`, as `update` a profile's.
    pub fn update_console(
        &self,
        change: impl FnOnce(&mut ConsoleState) -> Result<bool, Status>,
    ) -> Result<(bool, ConsoleState), Status> {
        self.store.change(&self.console_path(), change)
    }
}

/// `layer` as the `play_with` object of a file.
fn layer_json(layer: &Layer) -> serde_json::Value {
    let choice = |choice: &Choice| {
        let mut json = serde_json::json!({ "app": choice.app, "commit": choice.build.commit });
        if let Some(maker) = &choice.build.maker {
            json["maker"] = maker.as_str().into();
        }
        json
    };
    layer
        .iter()
        .map(|(key, stored)| (key.clone(), choice(stored)))
        .collect::<serde_json::Map<_, _>>()
        .into()
}

/// The choice `v` is in a file; `None` when it is none.
fn stored_choice(v: &serde_json::Value) -> Option<Choice> {
    let text = |key: &str| v.get(key)?.as_str().map(str::to_owned);
    let maker = match v.get("maker") {
        Some(_) => Some(text("maker").filter(|maker| !maker.is_empty())?),
        None => None,
    };
    Some(Choice {
        app: text("app")?,
        build: Build {
            commit: text("commit")?,
            maker,
        },
    })
}

/// The `play_with` object of a file: every entry a `play_with::valid_entry`, at most
/// `play_with::MAX_KEYS`.
fn play_with_layer(v: &serde_json::Value) -> Result<Layer, String> {
    let layer = object(v, "play_with")?;
    if layer.len() > play_with::MAX_KEYS {
        return Err("too many Play with choices".into());
    }
    layer
        .iter()
        .map(|(key, choice)| match stored_choice(choice) {
            Some(choice) if play_with::valid_entry(key, &choice) => Ok((key.clone(), choice)),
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
    let controllers = object(&v, "controllers")?
        .iter()
        .map(|(app, c)| match c.as_str().and_then(Pads::parse) {
            Some(pads) => Ok((app.clone(), pads)),
            None => Err(format!("{app} has no valid controller choice")),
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
        controllers,
        games: GameChoices { links, preferred },
        play_with: play_with_layer(&v)?,
        home: HomeLayout::from_json(v.get("home"))?,
        views: Views::from_json(v.get("views")),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::{Kind, Source};
    use crate::home;
    use crate::play::PlayInfo;
    use crate::views::{self, LibraryView};
    use std::fs;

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
            added: 0,
            play: play.then(PlayInfo::default),
            declared: Vec::new(),
            rom: None,
            systems: Vec::new(),
            image: false,
            emulator: false,
            remote: String::new(),
        }
    }

    fn made(app: &str, maker: Option<&str>) -> Choice {
        Choice {
            app: app.into(),
            build: Build {
                commit: "a".repeat(64),
                maker: maker.map(str::to_owned),
            },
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

    /// RUY-2340: the controller choice is stored like the runner's, beside it and apart from it.
    #[test]
    fn the_controller_choice_is_kept_beside_the_runner_choice() {
        let dir = tempfile::tempdir().unwrap();
        let c = Choices::new(dir.path());
        assert_eq!(c.controller("p1", "org.a.b"), Ok(None));
        assert_eq!(c.set_controller("p1", "org.a.b", None), Ok(false));
        assert_eq!(
            c.set_controller("p1", "org.a.b", Some(Pads::Xbox)),
            Ok(true)
        );
        assert_eq!(
            c.set_controller("p1", "org.a.b", Some(Pads::Xbox)),
            Ok(false)
        );
        assert_eq!(
            c.set_controller("p2", "org.a.b", Some(Pads::Match)),
            Ok(true)
        );
        let again = Choices::new(dir.path());
        assert_eq!(again.controller("p1", "org.a.b"), Ok(Some(Pads::Xbox)));
        assert_eq!(again.controller("p2", "org.a.b"), Ok(Some(Pads::Match)));
        assert_eq!(again.get("p1", "org.a.b").as_deref(), Ok("package"));
        assert_eq!(c.set_controller("p1", "org.a.b", None), Ok(true));
        assert!(!dir.path().join("p1.json").exists(), "the last choice");
        assert_eq!(c.controller("../x", "org.a.b"), Err(Status::Invalid));
        assert_eq!(
            c.set_controller("../x", "org.a.b", Some(Pads::Xbox)),
            Err(Status::Invalid)
        );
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
    fn links_and_preferences_are_stored_with_the_runner_choices() {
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
        assert!(text.contains("\"format\":7"), "{text}");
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
        fs::write(&file, br#"{"format":6,"choices":{"play.a":"bundled"}}"#).unwrap();
        let c = Choices::new(dir.path());
        assert_eq!(c.state("p1").unwrap(), ProfileState::default());
        c.set("p1", "play.b", "system").unwrap();
        assert_eq!(c.get("p1", "play.a").as_deref(), Ok("package"));
        let text = fs::read_to_string(&file).unwrap();
        assert!(text.contains("\"format\":7"), "{text}");
        assert_eq!(
            fs::read_dir(dir.path()).unwrap().count(),
            2,
            "the file and its copy aside"
        );
    }

    /// A state too big to be read back is refused, and what the file holds stays.
    #[test]
    fn a_state_over_the_file_cap_is_not_stored() {
        let dir = tempfile::tempdir().unwrap();
        let c = Choices::new(dir.path());
        c.set("p1", "play.a", "system").unwrap();
        let grown = c.update("p1", |s| {
            for n in 0..MAX_BYTES / 200 {
                let app = format!("play.{n}.{}", "x".repeat(200));
                s.runners.insert(app, "bundled".into());
            }
            Ok(true)
        });
        assert_eq!(grown, Err(Status::Failed));
        assert_eq!(c.state("p1").unwrap().runners.len(), 1);
        assert_eq!(c.get("p1", "play.a").as_deref(), Ok("system"));
    }

    #[test]
    fn a_link_or_preference_that_is_no_item_id_garbles_the_file() {
        for body in [
            r#"{"format":7,"choices":{},"links":{"flatpak:a":[]},"preferred":{}}"#,
            r#"{"format":7,"choices":{},"links":{"flatpak:a":["nope:1"]},"preferred":{}}"#,
            r#"{"format":7,"choices":{},"links":{"steam:x":["flatpak:a"]},"preferred":{}}"#,
            r#"{"format":7,"choices":{},"links":{},"preferred":{"flatpak:a":7}}"#,
            r#"{"format":7,"choices":{},"links":[],"preferred":{}}"#,
            r#"{"format":7,"play_with":[]}"#,
            r#"{"format":7,"home":[]}"#,
            r#"{"format":7,"home":{"rows":[],"pinned":["nope:1"],"hidden":[]}}"#,
            r#"{"format":7,"home":{"rows":[{"id":"a b","hidden":false}],"pinned":[],"hidden":[]}}"#,
            r#"{"format":7,"home":{"rows":[{"id":"added"}],"pinned":[],"hidden":[]}}"#,
            r#"{"format":7,"controllers":{"org.example.Racer":"auto"}}"#,
            r#"{"format":7,"controllers":{"org.example.Racer":7}}"#,
            r#"{"format":7,"controllers":[]}"#,
            r#"{"format":6,"choices":{}}"#,
            r#"{"format":8}"#,
            r#"{"choices":{}}"#,
        ] {
            assert!(parse_profile(body.as_bytes()).is_err(), "{body}");
        }
        assert!(parse_profile(br#"{"format":7}"#).unwrap().is_empty());
    }

    /// A bad view costs the profile nothing else, and a profile with a view alone has a file.
    #[test]
    fn a_bad_view_leaves_the_other_choices() {
        let body = r#"{"format":7,"choices":{"play.a":"system"},"views":{"games":{"sort":7,"query":"x"},"apps":3}}"#;
        let state = parse_profile(body.as_bytes()).unwrap();
        assert_eq!(state.runners.len(), 1);
        assert_eq!(state.views.iter().count(), 1);
        let views = ProfileState {
            views: state.views,
            ..ProfileState::default()
        };
        assert!(!views.is_empty());
        assert!(parse_profile(br#"{"format":7,"views":[]}"#).is_ok());
    }

    #[test]
    fn a_play_with_choice_without_its_build_garbles_the_file() {
        let commit = "a".repeat(64);
        let file = |key: &str, choice: &str| {
            let text = format!(r#"{{"format":7,"play_with":{{"{key}":{choice}}}}}"#);
            parse_profile(text.as_bytes()).map(|state| state.play_with)
        };
        let of = |app: &str, rest: &str| format!(r#"{{"app":"{app}"{rest}}}"#);
        let full = format!(r#","commit":"{commit}""#);
        let good = of("org.example.Emu", &full);
        assert_eq!(file("system:psx", &good).unwrap().len(), 1);
        for (key, choice) in [
            ("system:PSX", good.clone()),
            ("item:steam:220", good.clone()),
            ("system:psx", of("../../bin/sh", &full)),
            ("system:psx", of("org.example.Emu", "")),
            ("system:psx", of("org.example.Emu", r#","commit":"a""#)),
            (
                "system:psx",
                of("org.example.Emu", &format!(r#"{full},"maker":"""#)),
            ),
            (
                "system:psx",
                of("org.example.Emu", &format!(r#"{full},"maker":7"#)),
            ),
            ("system:psx", r#""org.example.Emu""#.to_owned()),
            ("system:psx", "7".to_owned()),
        ] {
            assert!(file(key, &choice).is_err(), "{key} {choice}");
        }
    }

    /// As many Play with choices, pins and hidden marks as there can be still fit beside full views,
    /// with ids and makers far longer than real ones.
    #[test]
    fn a_full_profile_fits_in_its_file() {
        let dir = tempfile::tempdir().unwrap();
        let c = Choices::new(dir.path());
        let long = "x".repeat(200);
        let stored = c.update("p1", |s| {
            for n in 0..play_with::MAX_KEYS {
                let maker = format!("remote:{long}");
                let choice = made(&format!("org.{long}.Emu"), Some(&maker));
                s.play_with.insert(format!("item:rom:{n:032x}"), choice);
            }
            let items: Vec<String> = (0..home::MAX_ITEMS)
                .map(|n| format!("flatpak:org.{long}.A{n}"))
                .collect();
            let lists = serde_json::json!({ "rows": [], "pinned": items, "hidden": items });
            s.home = HomeLayout::from_json(Some(&lists)).unwrap();
            let values = |max| (0..max).map(|n| format!("{n:0>32}")).collect();
            for page in views::PAGES {
                let full = LibraryView {
                    source: values(views::MAX_SOURCES),
                    system: values(views::MAX_SYSTEMS),
                    query: "\u{1f375}".repeat(views::MAX_QUERY),
                    ..LibraryView::default()
                };
                s.views.set(page, full)?;
            }
            Ok(true)
        });
        assert!(stored.is_ok());
        let state = c.state("p1").unwrap();
        assert_eq!(state.play_with.len(), play_with::MAX_KEYS);
        assert_eq!(state.home.items().count(), 2 * home::MAX_ITEMS);
        assert_eq!(state.views.iter().count(), views::PAGES.len());
    }

    #[test]
    fn the_status_strings_are_the_contracts() {
        let all = [
            Status::Ok,
            Status::Unknown,
            Status::NotPlay,
            Status::NoChoice,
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
                .insert("system:psx".into(), made("org.example.Emu", None));
            Ok(true)
        })
        .unwrap();
        c.update_console(|s| {
            s.play_with.insert(
                "system:snes".into(),
                made("org.example.Other", Some("remote:flathub")),
            );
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
                .cloned(),
            Some(made("org.example.Emu", None))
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
                .cloned(),
            Some(made("org.example.Other", Some("remote:flathub")))
        );
        let console = fs::read_to_string(dir.path().join(CONSOLE_FILE)).unwrap();
        assert_eq!(
            console,
            format!(
                r#"{{"format":2,"play_with":{{"system:snes":{{"app":"org.example.Other","commit":"{}","maker":"remote:flathub"}}}}}}"#,
                "a".repeat(64)
            ),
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
                .insert("system:psx".into(), made("org.example.Emu", None));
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
        fs::write(&file, vec![b' '; MAX_BYTES as usize + 1]).unwrap();
        assert_eq!(c.console().unwrap(), ConsoleState::default());
    }

    #[test]
    fn the_console_file_is_no_profile() {
        assert!(!valid_profile_id(CONSOLE_FILE.trim_end_matches(".json")));
    }
}
