//! Play with (ADR-048 A13.1-2, RUY-838): which app plays a ROM game. Pure: the choices come in as
//! [`Layer`]s (`choices.rs` keeps the profile's in its file and the console's all-profiles layer in
//! its own), the candidates from the Flatpak items of the view.
//!
//! A choice is stored under a key: `system:<system id>` (the profile's default app for a system)
//! or `item:rom:<entry-id>` (one game). Resolution, first that names a current candidate:
//! the item key in the all-profiles layer, then in the profile's; the system key in the
//! all-profiles layer, then in the profile's; then the one candidate when there is exactly one.
//! A choice that is no current candidate (the app was removed, or no longer declares the system)
//! is kept and ignored, and counts again when it is back (the `games.rs` preference rule).

use std::collections::BTreeMap;

use crate::catalog::{Item, Source};
use crate::choices::Status;

/// The prefix of a system key.
pub const SYSTEM_KEY: &str = "system:";
/// The prefix of an item key; the item is a ROM entry's id (`rom:<entry-id>`).
pub const ITEM_KEY: &str = "item:";
/// The most keys one layer stores (the profile's, the console's): far above a real collection's
/// systems and per-game choices, far below the file's 256 KiB cap.
pub const MAX_KEYS: usize = 1024;
/// What every candidate's record says it is (Library1 Candidate record `kind`); recomps come with
/// PW-1b.
pub const EMULATOR: &str = "emulator";

/// One layer of choices: key to the Flatpak id of the app.
pub type Layer = BTreeMap<String, String>;

/// What a key names.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Key<'a> {
    /// A system id (`ruya_ids::valid_system_id`; whether `systems.toml` knows it is the caller's).
    System(&'a str),
    /// A ROM item id (`rom:<entry-id>`, a `ruya_ids::valid_entry_id`).
    Item(&'a str),
}

/// The grammar of a key: `system:<[a-z0-9_]{1,32}>` or `item:rom:<entry-id>`. `None` for anything
/// else.
pub fn parse_key(key: &str) -> Option<Key<'_>> {
    if let Some(system) = key.strip_prefix(SYSTEM_KEY) {
        return ruya_ids::valid_system_id(system).then_some(Key::System(system));
    }
    let item = key.strip_prefix(ITEM_KEY)?;
    match ruya_ids::parse_item(item)? {
        ruya_ids::ItemId::Rom(_) => Some(Key::Item(item)),
        _ => None,
    }
}

/// The key of a system's default app.
pub fn system_key(system: &str) -> String {
    format!("{SYSTEM_KEY}{system}")
}

/// The key of one ROM item's choice (`item` is `rom:<entry-id>`).
pub fn item_key(item: &str) -> String {
    format!("{ITEM_KEY}{item}")
}

/// Where a resolved app comes from (Library1 PlayWith `origin`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Origin {
    /// The item key of the all-profiles layer.
    ItemAll,
    /// The item key of the profile's layer.
    Item,
    /// The system key of the all-profiles layer.
    SystemAll,
    /// The system key of the profile's layer.
    System,
    /// Nothing chosen: the one candidate there is.
    Only,
}

impl Origin {
    pub fn as_str(self) -> &'static str {
        match self {
            Origin::ItemAll => "item_all",
            Origin::Item => "item",
            Origin::SystemAll => "system_all",
            Origin::System => "system",
            Origin::Only => "only",
        }
    }
}

/// An app that plays a system: an installed Flatpak app whose metainfo declares it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Candidate {
    /// Its Flatpak id.
    pub app: String,
    /// Its title in the library.
    pub name: String,
}

/// The candidates for `system` among the Flatpak items `apps`, by name (case-insensitive), then id.
pub fn candidates(apps: &[Item], system: &str) -> Vec<Candidate> {
    let mut out: Vec<Candidate> = apps
        .iter()
        .filter(|i| i.source == Source::Flatpak && i.systems.iter().any(|s| s == system))
        .filter_map(|i| {
            let app = i.id.strip_prefix(ruya_ids::FLATPAK_ITEM)?;
            Some(Candidate {
                app: app.to_owned(),
                name: i.title.clone(),
            })
        })
        .collect();
    out.sort_by(|a, b| {
        a.name
            .to_lowercase()
            .cmp(&b.name.to_lowercase())
            .then_with(|| a.app.cmp(&b.app))
    });
    out
}

/// The two layers a profile's play reads.
#[derive(Debug, Clone, Copy)]
pub struct Layers<'a> {
    /// The all-profiles layer (the console's file).
    pub all: &'a Layer,
    /// The profile's own.
    pub profile: &'a Layer,
}

impl Layers<'_> {
    /// The first of `steps` (a layer's value of a key, with the origin it gives) that names a
    /// candidate.
    fn first(
        &self,
        steps: &[(&Layer, &str, Origin)],
        candidates: &[Candidate],
    ) -> Option<(String, Origin)> {
        steps.iter().find_map(|(layer, key, origin)| {
            let app = layer.get(*key)?;
            candidates
                .iter()
                .any(|c| &c.app == app)
                .then(|| (app.clone(), *origin))
        })
    }

    /// The system's default: its key in the all-profiles layer, then in the profile's, then the
    /// only candidate. What Play uses for a game with no choice of its own.
    pub fn default_app(&self, system: &str, candidates: &[Candidate]) -> Option<(String, Origin)> {
        let key = system_key(system);
        self.first(
            &[
                (self.all, &key, Origin::SystemAll),
                (self.profile, &key, Origin::System),
            ],
            candidates,
        )
        .or_else(|| match candidates {
            [only] => Some((only.app.clone(), Origin::Only)),
            _ => None,
        })
    }

    /// The app Play of ROM item `item` (its system `system`) uses, and where it comes from; `None`
    /// when nothing resolves (Library1 `no_app`).
    pub fn resolve(
        &self,
        item: &str,
        system: &str,
        candidates: &[Candidate],
    ) -> Option<(String, Origin)> {
        let key = item_key(item);
        self.first(
            &[
                (self.all, &key, Origin::ItemAll),
                (self.profile, &key, Origin::Item),
            ],
            candidates,
        )
        .or_else(|| self.default_app(system, candidates))
    }
}

/// A layer that holds `MAX_KEYS` keys already: a new key is not stored.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Full;

/// Sets (`app` not empty) or clears (`app` empty) `key` in `layer`. True when the layer changed.
/// A new key beyond `MAX_KEYS` is refused (`Full`); a change of a stored key or a clear never is.
pub fn store(layer: &mut Layer, key: &str, app: &str) -> Result<bool, Full> {
    if app.is_empty() {
        return Ok(layer.remove(key).is_some());
    }
    if layer.get(key).map(String::as_str) == Some(app) {
        return Ok(false);
    }
    if !layer.contains_key(key) && layer.len() >= MAX_KEYS {
        return Err(Full);
    }
    layer.insert(key.to_owned(), app.to_owned());
    Ok(true)
}

/// Whether `profile` is a temporary guest, from Profiles1 ListGuests' ids or why they could not be
/// read. Fails closed: no answer is `failed` (nothing may be stored on a guess).
pub fn guest_rule(guests: Result<Vec<String>, String>, profile: &str) -> Result<bool, Status> {
    match guests {
        Ok(guests) => Ok(guests.iter().any(|g| g == profile)),
        Err(err) => {
            eprintln!("ruya-library: SetPlayWith: Profiles1 does not answer: {err}");
            Err(Status::Failed)
        }
    }
}

/// A stored layer as the files hold it: every key in the grammar and every app a Flatpak id.
pub fn valid_entry(key: &str, app: &str) -> bool {
    parse_key(key).is_some() && ruya_flatpak::valid_app_id(app)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::Kind;

    const ROM: &str = "rom:0123456789abcdef0123456789abcdef";

    fn app(id: &str, title: &str, systems: &[&str]) -> Item {
        Item {
            id: format!("flatpak:{id}"),
            kind: Kind::App,
            title: title.into(),
            source: Source::Flatpak,
            launch: format!("flatpak:{id}"),
            art: Vec::new(),
            last_played: 0,
            added: 0,
            play: None,
            declared: Vec::new(),
            rom: None,
            systems: systems.iter().map(|s| s.to_string()).collect(),
            image: false,
        }
    }

    fn layer(pairs: &[(&str, &str)]) -> Layer {
        pairs
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect()
    }

    #[test]
    fn the_key_grammar() {
        assert_eq!(parse_key("system:psx"), Some(Key::System("psx")));
        assert_eq!(parse_key(&item_key(ROM)), Some(Key::Item(ROM)));
        for bad in [
            "",
            "system:",
            "system:PSX",
            "system:all",
            "system:ps-x",
            &format!("system:{}", "x".repeat(33)),
            "system:psx/..",
            "item:",
            "item:rom:0123",
            "item:flatpak:org.example.App",
            "item:steam:220",
            "rom:0123456789abcdef0123456789abcdef",
            "items:rom:0123456789abcdef0123456789abcdef",
            "System:psx",
        ] {
            assert_eq!(parse_key(bad), None, "{bad}");
        }
    }

    /// RUY-1421 (the architect's check 2): a key is `^(system|item):` and nothing else. Every
    /// string made of a prefix, a body and a tail (the shapes a caller could mistake for a key: a
    /// bare ROM item, another item kind, a doubled prefix, another case, white space around) is
    /// tried; what parses starts with one of the two prefixes, and only the two keys that are
    /// well formed parse.
    #[test]
    fn a_key_starts_with_system_or_item_and_nothing_else_parses() {
        let prefixes = [
            "",
            " ",
            "system:",
            " system:",
            "\nsystem:",
            "item:",
            " item:",
            "rom:",
            "flatpak:",
            "steam:",
            "System:",
            "ITEM:",
            "item:item:",
            "system:system:",
            "item:system:",
            "system:item:",
        ];
        let bodies = [
            "psx",
            ROM,
            "flatpak:org.example.App",
            "steam:220",
            "../psx",
            "",
        ];
        let tails = ["", "\n", " ", "\0"];
        let mut parsed = Vec::new();
        for prefix in prefixes {
            for body in bodies {
                for tail in tails {
                    let key = format!("{prefix}{body}{tail}");
                    if parse_key(&key).is_some() {
                        assert!(
                            key.starts_with(SYSTEM_KEY) || key.starts_with(ITEM_KEY),
                            "{key:?} parses but is not ^(system|item):"
                        );
                        parsed.push(key);
                    }
                }
            }
        }
        parsed.sort();
        parsed.dedup();
        assert_eq!(parsed, [item_key(ROM), system_key("psx")]);
    }

    #[test]
    fn candidates_are_the_flatpak_apps_that_declare_the_system_by_name() {
        let mut steam = app("x.y.Z", "Steam thing", &["psx"]);
        steam.source = Source::Steam;
        let apps = [
            app("org.example.Zeta", "zeta", &["psx"]),
            app("org.example.Alpha", "Alpha", &["snes", "psx"]),
            app("org.example.Other", "Other", &["snes"]),
            steam,
        ];
        let names: Vec<String> = candidates(&apps, "psx")
            .into_iter()
            .map(|c| c.app)
            .collect();
        assert_eq!(names, ["org.example.Alpha", "org.example.Zeta"]);
        assert!(candidates(&apps, "n64").is_empty());
    }

    fn cands(ids: &[&str]) -> Vec<Candidate> {
        ids.iter()
            .map(|id| Candidate {
                app: id.to_string(),
                name: id.to_string(),
            })
            .collect()
    }

    #[test]
    fn the_item_beats_the_system_and_all_profiles_beats_the_profile() {
        let c = cands(&["a.b.One", "a.b.Two", "a.b.Three"]);
        let all = layer(&[]);
        let mine = layer(&[("system:psx", "a.b.One")]);
        let l = Layers {
            all: &all,
            profile: &mine,
        };
        assert_eq!(
            l.resolve(ROM, "psx", &c),
            Some(("a.b.One".into(), Origin::System))
        );
        let mine = layer(&[("system:psx", "a.b.One"), (&item_key(ROM), "a.b.Two")]);
        let l = Layers {
            all: &all,
            profile: &mine,
        };
        assert_eq!(
            l.resolve(ROM, "psx", &c),
            Some(("a.b.Two".into(), Origin::Item))
        );
        let all = layer(&[("system:psx", "a.b.Three")]);
        let l = Layers {
            all: &all,
            profile: &mine,
        };
        assert_eq!(
            l.resolve(ROM, "psx", &c),
            Some(("a.b.Two".into(), Origin::Item)),
            "the profile's item key beats the all-profiles system key"
        );
        assert_eq!(
            l.default_app("psx", &c),
            Some(("a.b.Three".into(), Origin::SystemAll))
        );
        let all = layer(&[(&item_key(ROM), "a.b.Three")]);
        let l = Layers {
            all: &all,
            profile: &mine,
        };
        assert_eq!(
            l.resolve(ROM, "psx", &c),
            Some(("a.b.Three".into(), Origin::ItemAll))
        );
    }

    #[test]
    fn one_candidate_is_the_default_and_none_or_several_resolve_nothing() {
        let empty = layer(&[]);
        let l = Layers {
            all: &empty,
            profile: &empty,
        };
        assert_eq!(
            l.resolve(ROM, "psx", &cands(&["a.b.One"])),
            Some(("a.b.One".into(), Origin::Only))
        );
        assert_eq!(l.resolve(ROM, "psx", &cands(&[])), None);
        assert_eq!(l.resolve(ROM, "psx", &cands(&["a.b.One", "a.b.Two"])), None);
    }

    #[test]
    fn a_choice_that_is_no_candidate_is_ignored() {
        let all = layer(&[(&item_key(ROM), "a.b.Gone")]);
        let mine = layer(&[("system:psx", "a.b.Gone")]);
        let l = Layers {
            all: &all,
            profile: &mine,
        };
        assert_eq!(l.resolve(ROM, "psx", &cands(&["a.b.One", "a.b.Two"])), None);
        assert_eq!(
            l.resolve(ROM, "psx", &cands(&["a.b.Gone", "a.b.Two"])),
            Some(("a.b.Gone".into(), Origin::ItemAll)),
            "back when it is a candidate again"
        );
    }

    #[test]
    fn store_sets_clears_and_caps_new_keys() {
        let mut l = Layer::new();
        assert_eq!(store(&mut l, "system:psx", "a.b.One"), Ok(true));
        assert_eq!(store(&mut l, "system:psx", "a.b.One"), Ok(false));
        assert_eq!(store(&mut l, "system:psx", ""), Ok(true));
        assert_eq!(store(&mut l, "system:psx", ""), Ok(false));
        for n in 0..MAX_KEYS {
            store(&mut l, &format!("system:s{n}"), "a.b.One").unwrap();
        }
        assert_eq!(store(&mut l, "system:psx", "a.b.One"), Err(Full));
        assert_eq!(store(&mut l, "system:s0", "a.b.Two"), Ok(true));
        assert_eq!(store(&mut l, "system:s0", ""), Ok(true));
        assert_eq!(l.len(), MAX_KEYS - 1);
    }

    #[test]
    fn the_guest_rule_names_listed_guests_and_fails_closed() {
        let listed = || Ok(vec!["p11".to_owned(), "p12".to_owned()]);
        assert_eq!(guest_rule(listed(), "p11"), Ok(true));
        assert_eq!(guest_rule(listed(), "p1"), Ok(false));
        assert_eq!(guest_rule(Ok(Vec::new()), "p11"), Ok(false));
        assert_eq!(guest_rule(Err("no bus".into()), "p1"), Err(Status::Failed));
    }

    #[test]
    fn the_origins_are_the_contracts() {
        let xml = include_str!("../../../api/dbus/org.ruyaos.Library1.xml");
        for o in [
            Origin::ItemAll,
            Origin::Item,
            Origin::SystemAll,
            Origin::System,
            Origin::Only,
        ] {
            assert!(xml.contains(&format!("\"{}\"", o.as_str())), "{o:?}");
        }
    }
}
