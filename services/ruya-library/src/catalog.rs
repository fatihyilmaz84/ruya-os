//! The merged library: Steam games and Flatpak apps in one deterministic order.

use std::path::Path;

use crate::flatpak::{self, AppLister};
use crate::games::Key;
use crate::play::{self, PlayInfo};
use crate::roms::RomInfo;
use ruya_systems::Systems;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Game,
    App,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Game => "game",
            Kind::App => "app",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    Steam,
    Flatpak,
    /// An entry of the console's ROM collection (GameData1, ADR-048 point 7; `roms.rs`).
    Rom,
}

impl Source {
    pub fn as_str(self) -> &'static str {
        match self {
            Source::Steam => "steam",
            Source::Flatpak => "flatpak",
            Source::Rom => "rom",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Item {
    /// `steam:<appid>` or `flatpak:<application id>`.
    pub id: String,
    pub kind: Kind,
    pub title: String,
    pub source: Source,
    /// Opaque to the shell; the session service starts it.
    pub launch: String,
    /// Role (`tile`, `hero`, `icon`) to file or URL. Empty until artwork is found.
    pub art: Vec<(String, String)>,
    /// Unix seconds, 0 if unknown.
    pub last_played: i64,
    /// Unix seconds the library first saw the item, 0 if unknown (`added.rs`, RUY-1880). Set when
    /// the source is read, never by the source itself.
    pub added: i64,
    /// Set for a `.play` app with a readable `play.json` (`play.rs`).
    pub play: Option<PlayInfo>,
    /// Identification keys its source declares beside the one its own id is (`games::keys`): none
    /// from Steam and Flatpak today; an app-provided game declares its Steam app id (RUY-452).
    pub declared: Vec<Key>,
    /// Set for a ROM entry (`roms.rs`); `None` for every other source.
    pub rom: Option<RomInfo>,
    /// The ROM systems a Flatpak app says it plays (its metainfo `x-ruya-systems`, known to
    /// `systems.toml`; ADR-048 A13.2): it is a Play-with candidate for their games (`play_with.rs`).
    /// Empty for every other app and source. Not served in the item record.
    pub systems: Vec<String>,
    /// True for an app of the image's own installation `ruyaos` (ADR-048 A15.6; read-only,
    /// first-party), also when the system installation has the same id: it is listed once, as the
    /// image's. False for every other app and source. Not served in the item record.
    pub image: bool,
    /// True for a Flatpak app whose desktop entry has the categories `Game` and `Emulator`, with or
    /// without `systems` (few emulators declare them): its games see the pads of an emulator
    /// (`controller.rs`). False for every other app and source. Not served in the item record.
    pub emulator: bool,
    /// The Flatpak remote an app was installed from, whose AppStream data may have its icon
    /// (`icons.rs`); "" for every other source. Not served in the item record.
    pub remote: String,
}

/// Last played first, then title (case-insensitive), then id, so equal titles keep a fixed order.
pub fn merge(steam: Vec<Item>, flatpak: Vec<Item>) -> Vec<Item> {
    let mut items: Vec<Item> = steam.into_iter().chain(flatpak).collect();
    items.sort_by(|a, b| {
        b.last_played
            .cmp(&a.last_played)
            .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
            .then_with(|| a.id.cmp(&b.id))
    });
    items.dedup_by(|a, b| a.id == b.id);
    items
}

/// The most characters a title from a file this service does not control keeps (a `.play` app's
/// `play.json`, a profile's Steam item).
pub const MAX_TEXT_CHARS: usize = 120;

/// Text from a file this service does not control, as an item shows it: control characters and
/// bidirectional overrides stripped (`ruya_ids::plain_char`), trimmed, cut at `MAX_TEXT_CHARS`;
/// `None` when nothing is left.
pub fn clip(s: &str) -> Option<String> {
    let clean: String = s.chars().filter(|&c| ruya_ids::plain_char(c)).collect();
    let clean = clean.trim();
    (!clean.is_empty()).then(|| clean.chars().take(MAX_TEXT_CHARS).collect())
}

/// The Flatpak items of the system installation and of the image's (`flatpak::list_apps`; a `.play`
/// app with its extra keys, an emulator with the systems it plays, known to `systems`), in the order
/// of `merge`. An installation whose list fails gives nothing (and is logged). The Steam items are
/// per profile and come in through `PutProfileItems` (ADR-045, `view.rs`): this service reads no
/// home.
pub fn scan(
    lister: &dyn AppLister,
    play_root: &Path,
    runners_dir: &Path,
    systems: Option<&Systems>,
) -> Vec<Item> {
    scan_read(lister, play_root, runners_dir, systems).items
}

/// One read of a source: a Flatpak scan (`scan_read`), a profile's Steam document
/// (`profile_items::decode`) or a read of the ROM collection.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Scan {
    pub items: Vec<Item>,
    /// Ids of items the source holds but does not list now (a Steam game being updated).
    pub not_ready: Vec<String>,
    /// True when the whole source was read: only then does a missing item mean it is gone.
    pub complete: bool,
}

impl Scan {
    /// A complete read that lists `items`.
    pub fn whole(items: Vec<Item>) -> Scan {
        Scan {
            items,
            not_ready: Vec::new(),
            complete: true,
        }
    }
}

/// `scan`, and whether the scan was a complete one.
pub fn scan_read(
    lister: &dyn AppLister,
    play_root: &Path,
    runners_dir: &Path,
    systems: Option<&Systems>,
) -> Scan {
    let listed = flatpak::list_apps(lister, systems);
    let mut items = listed.items;
    for item in &mut items {
        // Only apps from the console's own remote: another remote's `play.*` app could ship a
        // trust.json of its own. The image's apps come from no remote.
        if item.image {
            continue;
        }
        if let Some(id) = item.id.strip_prefix("flatpak:") {
            if listed.play_ids.contains(id) {
                let id = id.to_owned();
                play::enrich(item, &id, play_root, runners_dir, systems);
            }
        }
    }
    Scan {
        items: merge(Vec::new(), items),
        not_ready: Vec::new(),
        complete: listed.complete,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flatpak::FixtureLister;

    fn item(id: &str, source: Source, title: &str, last_played: i64) -> Item {
        Item {
            id: id.to_owned(),
            kind: if source == Source::Steam {
                Kind::Game
            } else {
                Kind::App
            },
            title: title.to_owned(),
            source,
            launch: String::new(),
            art: Vec::new(),
            last_played,
            added: 0,
            play: None,
            declared: Vec::new(),
            rom: None,
            systems: Vec::new(),
            image: false,
            emulator: false,
            remote: String::new(),
        }
    }

    #[test]
    fn order_is_last_played_then_title_then_id() {
        let steam = vec![
            item("steam:2", Source::Steam, "banana", 0),
            item("steam:1", Source::Steam, "Zeta", 100),
        ];
        let flat = vec![
            item("flatpak:b", Source::Flatpak, "Apple", 0),
            item("flatpak:a", Source::Flatpak, "apple", 0),
            item("flatpak:c", Source::Flatpak, "Mid", 50),
        ];
        let ids: Vec<String> = merge(steam, flat).into_iter().map(|i| i.id).collect();
        assert_eq!(
            ids,
            ["steam:1", "flatpak:c", "flatpak:a", "flatpak:b", "steam:2"]
        );
    }

    #[test]
    fn order_does_not_depend_on_input_order() {
        let a = vec![item("steam:1", Source::Steam, "Same", 0)];
        let b = vec![item("flatpak:x", Source::Flatpak, "Same", 0)];
        assert_eq!(merge(a.clone(), b.clone()), merge(b.clone(), a.clone()));
        assert_eq!(merge(a, b)[0].id, "flatpak:x");
    }

    #[test]
    fn scan_lists_the_flatpak_apps_and_survives_a_failing_lister() {
        struct Broken;
        impl AppLister for Broken {
            fn list(&self, _: ruya_flatpak::Installation) -> Result<Option<String>, String> {
                Err("no flatpak".into())
            }
        }
        let lister = FixtureLister::new("a.b.C\tCee\tflathub\nd.e.Game\tTux\tflathub\n")
            .with_desktop("d.e.Game", "[Desktop Entry]\nCategories=Game;\n");
        let none = Path::new("/nonexistent");
        let kinds: Vec<(String, Kind)> = scan(&lister, none, none, None)
            .into_iter()
            .map(|i| (i.id, i.kind))
            .collect();
        assert_eq!(
            kinds,
            [
                ("flatpak:a.b.C".to_owned(), Kind::App),
                ("flatpak:d.e.Game".to_owned(), Kind::Game)
            ]
        );
        assert!(scan(&Broken, none, none, None).is_empty());
    }

    /// The scan keeps the image's installation's apps (RUY-1454): one item for an id in both, marked
    /// as the image's, in the order of `merge`.
    #[test]
    fn scan_lists_the_image_installation_beside_the_system_one() {
        let lister =
            FixtureLister::new("org.ruyaos.Notes\tNotes\truyaos\nd.e.Game\tTux\tflathub\n")
                .with_image("org.ruyaos.Notes\tNotes\truyaos\norg.ruyaos.Racer\tRacer\truyaos\n");
        let none = Path::new("/nonexistent");
        let listed: Vec<(String, bool)> = scan(&lister, none, none, None)
            .into_iter()
            .map(|i| (i.id, i.image))
            .collect();
        assert_eq!(
            listed,
            [
                ("flatpak:org.ruyaos.Notes".to_owned(), true),
                ("flatpak:org.ruyaos.Racer".to_owned(), true),
                ("flatpak:d.e.Game".to_owned(), false),
            ]
        );
    }

    #[test]
    fn clip_strips_control_characters_trims_and_cuts() {
        assert_eq!(clip("  a\u{7}b\nc  ").as_deref(), Some("abc"));
        assert_eq!(clip(" \t\n "), None);
        // A bidirectional override or isolate would reorder what the shell shows around it.
        assert_eq!(clip("a\u{202e}b\u{2066}c\u{2069}").as_deref(), Some("abc"));
        assert_eq!(clip("\u{202e}\u{2067}"), None);
        assert_eq!(
            clip(&"\u{e9}".repeat(130)).unwrap().chars().count(),
            MAX_TEXT_CHARS
        );
    }
}
