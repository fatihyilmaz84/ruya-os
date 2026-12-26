//! Play with (ADR-048 A13.1-2, RUY-838): which app plays a ROM game. Pure: the choices come in as
//! [`Layer`]s (`choices.rs` keeps the profile's in its file and the console's all-profiles layer in
//! its own), the candidates from the Flatpak items of the view.
//!
//! A choice is stored under a key: `system:<system id>` (the profile's default app for a system)
//! or `item:rom:<entry-id>` (one game). Resolution, first that names a current candidate:
//! the item key in the all-profiles layer, then in the profile's; the system key in the
//! all-profiles layer, then in the profile's; then the one candidate when there is exactly one.
//! A system's candidates are the apps that declare it. A ROM's are those plus the `.play` ports made
//! for it (its `rom_ports`, `romlink.rs`; RUY-2095): a port plays one game, so a system key never
//! names one.
//! A choice belongs to the build of the app it was made for (ADR-064, `ruya_flatpak::maker`): it
//! counts while that build is deployed, or another one of the same maker. One that does not count, or
//! names no current candidate (the app no longer declares the system), is no choice. [`reconcile`]
//! deletes those of an app that is gone or another maker's; an app that no longer declares the system
//! keeps its choice.

use std::collections::{BTreeMap, BTreeSet};

use ruya_flatpak::maker::{Build, Carried};

use crate::catalog::{Item, Source};
use crate::choices::Status;
use crate::installed::Builds;

/// The prefix of a system key.
pub const SYSTEM_KEY: &str = "system:";
/// The prefix of an item key; the item is a ROM entry's id (`rom:<entry-id>`).
pub const ITEM_KEY: &str = "item:";
/// The most keys one layer stores (the profile's, the console's): far above a real collection's
/// systems and per-game choices, and a layer of them fits in its file (`choices::MAX_BYTES`).
pub const MAX_KEYS: usize = 1024;

/// A stored choice: an app, and the build of it that the player chose.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Choice {
    /// Its Flatpak id.
    pub app: String,
    pub build: Build,
}

impl Choice {
    /// Is it for the app that is deployed now? Not while that cannot be told.
    fn counts(&self, builds: &Builds) -> bool {
        matches!(self.build.carried_to(builds.get(&self.app)), Carried::To(_))
    }
}

/// One layer of choices, by key.
pub type Layer = BTreeMap<String, Choice>;

/// Brings `layer` in line with the installed apps (ADR-064 point 6; `installed` is the whole list,
/// `None` for a build that cannot be told now): a choice goes along with its maker's update, and one
/// for an app that is gone or another maker's is deleted. Only what `held`, read before the list,
/// has too: a choice made since is for an app the list may not know. True when the layer changed.
pub fn reconcile(
    layer: &mut Layer,
    held: &Layer,
    installed: &BTreeMap<&str, Option<&Build>>,
) -> bool {
    let mut changed = false;
    layer.retain(|key, choice| {
        if held.get(key) != Some(choice) {
            return true;
        }
        let carried = installed
            .get(choice.app.as_str())
            .map_or(Carried::Not, |build| choice.build.carried_to(*build));
        match carried {
            Carried::To(build) => {
                changed |= build != choice.build;
                choice.build = build;
                true
            }
            Carried::Waits => true,
            Carried::Not => {
                changed = true;
                false
            }
        }
    });
    changed
}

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

/// Why an app can play a ROM (Library1 Candidate record `kind`), in the order candidates are listed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum CandidateKind {
    /// Its metainfo declares the ROM's system.
    Emulator,
    /// A `.play` port whose `requires.rom` names this ROM: no candidate for the system.
    Port,
}

impl CandidateKind {
    pub fn as_str(self) -> &'static str {
        match self {
            CandidateKind::Emulator => "emulator",
            CandidateKind::Port => "port",
        }
    }
}

/// An installed app that can play a system's games, or one ROM.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Candidate {
    /// Its Flatpak id.
    pub app: String,
    /// Its title in the library.
    pub name: String,
    pub kind: CandidateKind,
}

/// The candidates among the Flatpak items `apps` for a ROM of `system` whose ports are the items
/// `ports` (its `rom_ports`; none for the system itself): the apps that declare the system, then the
/// ports, each by name (case-insensitive), then id. A package with a `requires.rom` plays that one
/// game, so it is a candidate as a port only, whatever its metainfo declares.
pub fn candidates(apps: &[Item], system: &str, ports: &[String]) -> Vec<Candidate> {
    let kind = |i: &Item| {
        if i.play.as_ref().is_some_and(|p| p.requires_rom.is_some()) {
            ports.contains(&i.id).then_some(CandidateKind::Port)
        } else {
            let plays = i.systems.iter().any(|s| s == system);
            plays.then_some(CandidateKind::Emulator)
        }
    };
    let mut out: Vec<Candidate> = apps
        .iter()
        .filter(|i| i.source == Source::Flatpak)
        .filter_map(|i| {
            Some(Candidate {
                kind: kind(i)?,
                app: i.id.strip_prefix(ruya_ids::FLATPAK_ITEM)?.to_owned(),
                name: i.title.clone(),
            })
        })
        .collect();
    out.sort_by_cached_key(|c| (c.kind, c.name.to_lowercase(), c.app.clone()));
    out
}

/// The two layers a profile's play reads, and the deployed builds their choices must be for.
#[derive(Debug, Clone, Copy)]
pub struct Layers<'a> {
    /// The all-profiles layer (the console's file).
    pub all: &'a Layer,
    /// The profile's own.
    pub profile: &'a Layer,
    /// The builds of the apps in `chosen_apps`.
    pub builds: &'a Builds,
}

/// The apps the two layers name for ROM item `item` (`None`: for the system alone) of `system`: the
/// ones whose build says whether the choice counts.
pub fn chosen_apps(
    all: &Layer,
    profile: &Layer,
    item: Option<&str>,
    system: &str,
) -> BTreeSet<String> {
    let keys: Vec<String> = item
        .map(item_key)
        .into_iter()
        .chain([system_key(system)])
        .collect();
    [all, profile]
        .into_iter()
        .flat_map(|layer| keys.iter().filter_map(|key| layer.get(key)))
        .map(|choice| choice.app.clone())
        .collect()
}

impl Layers<'_> {
    /// The choice of `key` in the all-profiles layer, else in the profile's, that counts and names
    /// one of `candidates`, with the origin of its layer (`origins`, in that order).
    fn stored<'c>(
        &self,
        key: &str,
        origins: [Origin; 2],
        candidates: impl Iterator<Item = &'c Candidate> + Clone,
    ) -> Option<(String, Origin)> {
        [self.all, self.profile]
            .into_iter()
            .zip(origins)
            .find_map(|(layer, origin)| {
                let choice = layer.get(key)?;
                let offered = candidates.clone().any(|c| c.app == choice.app);
                (offered && choice.counts(self.builds)).then(|| (choice.app.clone(), origin))
            })
    }

    /// The system's stored default among `candidates` (a port is never one).
    fn stored_default(&self, system: &str, candidates: &[Candidate]) -> Option<(String, Origin)> {
        self.stored(
            &system_key(system),
            [Origin::SystemAll, Origin::System],
            system_apps(candidates),
        )
    }

    /// The system's default: its key in the all-profiles layer, then in the profile's, then the
    /// system's only app. `candidates` may be a ROM's: its ports do not count.
    pub fn default_app(&self, system: &str, candidates: &[Candidate]) -> Option<(String, Origin)> {
        self.stored_default(system, candidates)
            .or_else(|| only(system_apps(candidates)))
    }

    /// The app Play of ROM item `item` (its system `system`) uses, and where it comes from; `None`
    /// when nothing resolves (Library1 `no_app`).
    pub fn resolve(
        &self,
        item: &str,
        system: &str,
        candidates: &[Candidate],
    ) -> Option<(String, Origin)> {
        let origins = [Origin::ItemAll, Origin::Item];
        self.stored(&item_key(item), origins, candidates.iter())
            .or_else(|| self.stored_default(system, candidates))
            .or_else(|| only(candidates.iter()))
    }
}

/// The candidates that play the whole system.
fn system_apps(candidates: &[Candidate]) -> impl Iterator<Item = &Candidate> + Clone {
    candidates
        .iter()
        .filter(|c| c.kind == CandidateKind::Emulator)
}

/// The one candidate, when there is exactly one.
fn only<'c>(mut candidates: impl Iterator<Item = &'c Candidate>) -> Option<(String, Origin)> {
    match (candidates.next(), candidates.next()) {
        (Some(one), None) => Some((one.app.clone(), Origin::Only)),
        _ => None,
    }
}

/// A layer that holds `MAX_KEYS` keys already: a new key is not stored.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Full;

/// Sets or clears (`None`) `key` in `layer`. True when the layer changed.
/// A new key beyond `MAX_KEYS` is refused (`Full`); a change of a stored key or a clear never is.
pub fn store(layer: &mut Layer, key: &str, choice: Option<Choice>) -> Result<bool, Full> {
    let Some(choice) = choice else {
        return Ok(layer.remove(key).is_some());
    };
    if layer.get(key) == Some(&choice) {
        return Ok(false);
    }
    if !layer.contains_key(key) && layer.len() >= MAX_KEYS {
        return Err(Full);
    }
    layer.insert(key.to_owned(), choice);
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

/// A stored choice as the files hold it: its key in the grammar, its app a Flatpak id and its commit
/// a Flatpak commit.
pub fn valid_entry(key: &str, choice: &Choice) -> bool {
    parse_key(key).is_some()
        && ruya_flatpak::valid_app_id(&choice.app)
        && ruya_flatpak::valid_checksum(&choice.build.commit)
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
            emulator: false,
            remote: String::new(),
        }
    }

    fn build(commit: &str, maker: Option<&str>) -> Build {
        Build {
            commit: commit.into(),
            maker: maker.map(str::to_owned),
        }
    }

    fn choice(app: &str) -> Choice {
        Choice {
            app: app.into(),
            build: build("a", None),
        }
    }

    fn layer(pairs: &[(&str, &str)]) -> Layer {
        pairs
            .iter()
            .map(|(k, v)| (k.to_string(), choice(v)))
            .collect()
    }

    /// The build every `choice` is for, deployed for every candidate.
    fn builds(candidates: &[Candidate]) -> Builds {
        let app = |c: &Candidate| (c.app.clone(), build("a", None));
        candidates.iter().map(app).collect()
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
        let names: Vec<String> = candidates(&apps, "psx", &[])
            .into_iter()
            .map(|c| c.app)
            .collect();
        assert_eq!(names, ["org.example.Alpha", "org.example.Zeta"]);
        assert!(candidates(&apps, "n64", &[]).is_empty());
    }

    fn cands(ids: &[&str]) -> Vec<Candidate> {
        ids.iter()
            .map(|id| Candidate {
                app: id.to_string(),
                name: id.to_string(),
                kind: CandidateKind::Emulator,
            })
            .collect()
    }

    #[test]
    fn the_item_beats_the_system_and_all_profiles_beats_the_profile() {
        let c = cands(&["a.b.One", "a.b.Two", "a.b.Three"]);
        let b = builds(&c);
        let all = layer(&[]);
        let mine = layer(&[("system:psx", "a.b.One")]);
        let l = Layers {
            all: &all,
            profile: &mine,
            builds: &b,
        };
        assert_eq!(
            l.resolve(ROM, "psx", &c),
            Some(("a.b.One".into(), Origin::System))
        );
        let mine = layer(&[("system:psx", "a.b.One"), (&item_key(ROM), "a.b.Two")]);
        let l = Layers {
            all: &all,
            profile: &mine,
            builds: &b,
        };
        assert_eq!(
            l.resolve(ROM, "psx", &c),
            Some(("a.b.Two".into(), Origin::Item))
        );
        let all = layer(&[("system:psx", "a.b.Three")]);
        let l = Layers {
            all: &all,
            profile: &mine,
            builds: &b,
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
            builds: &b,
        };
        assert_eq!(
            l.resolve(ROM, "psx", &c),
            Some(("a.b.Three".into(), Origin::ItemAll))
        );
    }

    #[test]
    fn one_candidate_is_the_default_and_none_or_several_resolve_nothing() {
        let (empty, b) = (layer(&[]), Builds::new());
        let l = Layers {
            all: &empty,
            profile: &empty,
            builds: &b,
        };
        assert_eq!(
            l.resolve(ROM, "psx", &cands(&["a.b.One"])),
            Some(("a.b.One".into(), Origin::Only))
        );
        assert_eq!(l.resolve(ROM, "psx", &cands(&[])), None);
        assert_eq!(l.resolve(ROM, "psx", &cands(&["a.b.One", "a.b.Two"])), None);
    }

    #[test]
    fn a_system_key_never_resolves_to_a_port() {
        let mut c = cands(&["a.b.One", "play.a.port"]);
        c[1].kind = CandidateKind::Port;
        let (empty, b) = (layer(&[]), builds(&c));
        let l = |mine| Layers {
            all: &empty,
            profile: mine,
            builds: &b,
        };
        // SetPlayWith refuses it; a stored value (a file, an app that became a port) must not count.
        let mine = layer(&[("system:psx", "play.a.port")]);
        assert_eq!(l(&mine).resolve(ROM, "psx", &c), None);
        let only_app = Some(("a.b.One".to_owned(), Origin::Only));
        assert_eq!(l(&mine).default_app("psx", &c), only_app);
        assert_eq!(l(&mine).default_app("psx", &c[1..]), None);
        let mine = layer(&[(&item_key(ROM), "play.a.port"), ("system:psx", "a.b.One")]);
        assert_eq!(
            l(&mine).resolve(ROM, "psx", &c),
            Some(("play.a.port".into(), Origin::Item))
        );
    }

    #[test]
    fn a_choice_that_is_no_candidate_is_ignored() {
        let all = layer(&[(&item_key(ROM), "a.b.Gone")]);
        let mine = layer(&[("system:psx", "a.b.Gone")]);
        let b = builds(&cands(&["a.b.Gone", "a.b.One", "a.b.Two"]));
        let l = Layers {
            all: &all,
            profile: &mine,
            builds: &b,
        };
        assert_eq!(l.resolve(ROM, "psx", &cands(&["a.b.One", "a.b.Two"])), None);
        assert_eq!(
            l.resolve(ROM, "psx", &cands(&["a.b.Gone", "a.b.Two"])),
            Some(("a.b.Gone".into(), Origin::ItemAll)),
            "back when it is a candidate again"
        );
    }

    #[test]
    fn a_choice_for_another_build_leaves_the_next_layer_to_answer() {
        let c = cands(&["a.b.One", "a.b.Two"]);
        let mut all = layer(&[(&item_key(ROM), "a.b.One")]);
        let mine = layer(&[("system:psx", "a.b.Two")]);
        let b = builds(&c);
        let resolve = |all: &Layer, builds: &Builds| {
            let l = Layers {
                all,
                profile: &mine,
                builds,
            };
            l.resolve(ROM, "psx", &c)
        };
        assert_eq!(resolve(&all, &b), Some(("a.b.One".into(), Origin::ItemAll)));
        all.values_mut().for_each(|c| c.build = build("b", None));
        assert_eq!(resolve(&all, &b), Some(("a.b.Two".into(), Origin::System)));
        assert_eq!(resolve(&all, &Builds::new()), None, "no build can be told");
    }

    #[test]
    fn the_builds_an_answer_needs_are_those_of_its_own_keys() {
        let other = item_key("rom:fedcba9876543210fedcba9876543210");
        let all = layer(&[(&item_key(ROM), "a.b.One"), ("system:snes", "a.b.Snes")]);
        let mine = layer(&[("system:psx", "a.b.Two"), (&other, "a.b.Other")]);
        let of = |item, system| -> Vec<String> {
            let apps = chosen_apps(&all, &mine, item, system);
            apps.into_iter().collect()
        };
        assert_eq!(of(Some(ROM), "psx"), ["a.b.One", "a.b.Two"]);
        assert_eq!(of(None, "psx"), ["a.b.Two"]);
        assert!(of(None, "n64").is_empty());
    }

    #[test]
    fn a_layer_follows_the_installed_apps() {
        let made = |app: &str, commit: &str, maker| Choice {
            app: app.into(),
            build: build(commit, maker),
        };
        let (new, other) = (build("b", Some("remote:x")), build("b", None));
        let known = build("a", Some("remote:x"));
        // (what is installed, the choice, what is left of it)
        type Case<'a> = (&'a str, Option<Option<&'a Build>>, Choice, Option<Choice>);
        let old = || made("a.b.App", "a", Some("remote:x"));
        let nobodys = || made("a.b.App", "a", None);
        let cases: [Case; 6] = [
            ("its build", Some(Some(&known)), old(), Some(old())),
            (
                "its maker's next build",
                Some(Some(&new)),
                old(),
                Some(made("a.b.App", "b", Some("remote:x"))),
            ),
            (
                "its maker is learnt",
                Some(Some(&known)),
                nobodys(),
                Some(old()),
            ),
            ("another build", Some(Some(&other)), nobodys(), None),
            ("no build can be told", Some(None), old(), Some(old())),
            ("it is gone", None, old(), None),
        ];
        for (what, app, choice, want) in cases {
            let installed = app.map(|build| ("a.b.App", build)).into_iter().collect();
            let held = Layer::from([("system:psx".to_owned(), choice.clone())]);
            let mut layer = held.clone();
            let changed = reconcile(&mut layer, &held, &installed);
            assert_eq!(layer.get("system:psx"), want.as_ref(), "{what}");
            assert_eq!(changed, want != Some(choice.clone()), "{what}");
            // Made since the list was asked for: not judged by it.
            let mut layer = held.clone();
            assert!(!reconcile(&mut layer, &Layer::new(), &installed), "{what}");
            assert_eq!(layer, held, "{what}");
        }
    }

    #[test]
    fn store_sets_clears_and_caps_new_keys() {
        let mut l = Layer::new();
        assert_eq!(
            store(&mut l, "system:psx", Some(choice("a.b.One"))),
            Ok(true)
        );
        assert_eq!(
            store(&mut l, "system:psx", Some(choice("a.b.One"))),
            Ok(false)
        );
        assert_eq!(store(&mut l, "system:psx", None), Ok(true));
        assert_eq!(store(&mut l, "system:psx", None), Ok(false));
        for n in 0..MAX_KEYS {
            store(&mut l, &format!("system:s{n}"), Some(choice("a.b.One"))).unwrap();
        }
        assert_eq!(
            store(&mut l, "system:psx", Some(choice("a.b.One"))),
            Err(Full)
        );
        assert_eq!(
            store(&mut l, "system:s0", Some(choice("a.b.Two"))),
            Ok(true)
        );
        assert_eq!(store(&mut l, "system:s0", None), Ok(true));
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
