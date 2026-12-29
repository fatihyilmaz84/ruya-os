//! Where a controller profile applies (06-input.md §7.1): its level (one game, one app, all games)
//! and its slot there (one device, one family, all controllers). Pure.

use ruya_flatpak::{installation_for, valid_session_app_id, Installation, STEAM_APP_ID};
use ruya_ids::{flatpak_item, parse_item, ItemId};

use crate::profile::{self, Profile, Scope};

/// `AssignProfile`'s scope of all games, and its key in the assignments file.
pub const ALL_GAMES: &str = "global";

/// The controllers of a level a profile is for (RUY-545).
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub enum Slot {
    All,
    Family(String),
    Device(String),
}

impl Slot {
    /// `AssignProfile`'s scope_id: "" | "family:<f>" | "device:<id>"; `None` for anything else.
    pub fn parse(scope_id: &str) -> Option<Slot> {
        if scope_id.is_empty() {
            return Some(Slot::All);
        }
        if let Some(f) = scope_id.strip_prefix("family:") {
            return profile::valid_family(f).then(|| Slot::Family(f.to_owned()));
        }
        if let Some(d) = scope_id.strip_prefix("device:") {
            return profile::valid_device(d).then(|| Slot::Device(d.to_owned()));
        }
        None
    }

    pub fn scope_id(&self) -> String {
        match self {
            Slot::All => String::new(),
            Slot::Family(f) => format!("family:{f}"),
            Slot::Device(d) => format!("device:{d}"),
        }
    }

    /// The slot a profile's `match` names: its device, else its family, else all controllers.
    pub fn of(p: &Profile) -> Slot {
        let m = p.matches.clone().unwrap_or_default();
        match (m.device, m.family) {
            (Some(d), _) => Slot::Device(d),
            (None, Some(f)) => Slot::Family(f),
            (None, None) => Slot::All,
        }
    }

    /// The key in the assignments file: "all" for all controllers, else the scope_id.
    pub fn key(&self) -> String {
        match self {
            Slot::All => "all".to_owned(),
            other => other.scope_id(),
        }
    }

    pub fn from_key(key: &str) -> Option<Slot> {
        match key {
            "all" => Some(Slot::All),
            "" => None,
            other => Slot::parse(other),
        }
    }

    /// The slots a pad (`family`, stable id `device`; "" for none) looks in, the first that has a
    /// profile that fits counts.
    pub fn of_pad(family: &str, device: &str) -> Vec<Slot> {
        let mut slots = Vec::with_capacity(3);
        if !device.is_empty() {
            slots.push(Slot::Device(device.to_owned()));
        }
        if !family.is_empty() {
            slots.push(Slot::Family(family.to_owned()));
        }
        slots.push(Slot::All);
        slots
    }
}

/// What a profile is for: all games, or one item. A game's app is an item like any other: what is
/// set for it counts for everything it runs.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub enum Level {
    AllGames,
    Item(String),
}

impl Level {
    /// `AssignProfile`'s scope: "global", or an item that can have controls of its own. `None` for
    /// anything else.
    pub fn parse(scope: &str) -> Option<Level> {
        match scope {
            ALL_GAMES => Some(Level::AllGames),
            item => has_controls(item).then(|| Level::Item(item.to_owned())),
        }
    }

    /// The level a profile's `scope` names. A built-in is for all games: a layout for one game is a
    /// profile of that game that names it. `None` for an item that has no controls of its own.
    pub fn of(p: &Profile) -> Option<Level> {
        match &p.scope {
            Scope::Builtin | Scope::Global => Some(Level::AllGames),
            Scope::Game(item) => Level::parse(item).filter(|l| *l != Level::AllGames),
        }
    }

    pub fn scope(&self) -> &str {
        match self {
            Level::AllGames => ALL_GAMES,
            Level::Item(item) => item,
        }
    }
}

/// Whether an item can have controls of its own. Not the Steam client and what it runs (Steam Input
/// is the place for them), and no app of the image, whose pads run `default` (RUY-1789).
fn has_controls(item: &str) -> bool {
    match parse_item(item) {
        Some(ItemId::Flatpak(id)) => {
            valid_session_app_id(id)
                && id != STEAM_APP_ID
                && installation_for(id) != Installation::Image
        }
        Some(ItemId::Rom(_)) => true,
        Some(ItemId::Steam(_)) | None => false,
    }
}

/// What runs, as the levels above all games: the item's, then that of the app that runs it, those that
/// can have controls. Empty when nothing runs.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Running {
    levels: Vec<Level>,
}

impl Running {
    /// `app_id` is a valid app id or "". `item` "" is a game of that app that has nothing of its own.
    /// `None` for what is no item, for the item of another app, and for an item without its app.
    pub fn of(app_id: &str, item: &str) -> Option<Running> {
        let app = flatpak_item(app_id);
        let fits = match (item, app_id) {
            ("", _) => true,
            (_, "") => false,
            _ => match parse_item(item)? {
                ItemId::Flatpak(id) => id == app_id,
                ItemId::Rom(_) | ItemId::Steam(_) => true,
            },
        };
        let mut levels: Vec<Level> = [item, &app].into_iter().filter_map(Level::parse).collect();
        levels.dedup();
        fits.then_some(Running { levels })
    }

    /// Most specific first.
    pub fn levels(&self) -> &[Level] {
        &self.levels
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const APP: &str = "org.example.Emu";
    const ROM: &str = "rom:0123456789abcdef0123456789abcdef";

    fn levels(app_id: &str, item: &str) -> Option<Vec<String>> {
        let running = Running::of(app_id, item)?;
        let scopes = running.levels().iter().map(|l| l.scope().to_owned());
        Some(scopes.collect())
    }

    #[test]
    fn a_game_stands_on_the_app_that_runs_it() {
        let app = flatpak_item(APP);
        assert_eq!(levels(APP, ROM), Some(vec![ROM.to_owned(), app.clone()]));
        assert_eq!(levels(APP, &app), Some(vec![app.clone()]), "one, not two");
        assert_eq!(levels(APP, ""), Some(vec![app]), "any game of it");
        assert_eq!(levels("", ""), Some(vec![]));
    }

    #[test]
    fn an_item_is_an_item_of_the_app_that_runs() {
        for item in [
            "flatpak:org.example.Other",
            "quake",
            "global",
            "rom:1",
            "x:y",
        ] {
            assert_eq!(levels(APP, item), None, "{item}");
        }
        assert_eq!(levels("", ROM), None, "no app");
    }

    #[test]
    fn steam_and_the_images_apps_have_no_controls_of_their_own() {
        for (app, item) in [
            (STEAM_APP_ID, "steam:70".to_owned()),
            (STEAM_APP_ID, flatpak_item(STEAM_APP_ID)),
            (
                "org.ruyaos.RomManager",
                flatpak_item("org.ruyaos.RomManager"),
            ),
        ] {
            assert_eq!(levels(app, &item), Some(vec![]), "{item}");
            assert_eq!(Level::parse(&item), None, "{item}");
        }
        for scope in ["", "game", "quake", "flatpak:", "flatpak:nodots", "steam:x"] {
            assert_eq!(Level::parse(scope), None, "{scope}");
        }
        assert_eq!(Level::parse("global"), Some(Level::AllGames));
        assert_eq!(Level::parse(ROM), Some(Level::Item(ROM.to_owned())));
    }
}
