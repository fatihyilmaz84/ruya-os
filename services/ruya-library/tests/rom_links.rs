//! RUY-1985: a `.play` port that needs the player's ROM (`requires.rom`) and the collection's
//! entries, linked both ways in what `ListItems` serves (`view.rs`, `romlink.rs`, `dbus::record`):
//! `play_rom_*` on the port, `rom_ports` and `rom_size` on an entry, by the launcher's one rule.

use std::collections::HashMap;

use ruya_library::catalog::{Item, Kind, Source};
use ruya_library::choices::Status;
use ruya_library::dbus::{record, Dict, LibraryIface, Sources};
use ruya_library::flatpak::FixtureLister;
use ruya_library::games::GameChoices;
use ruya_library::play::{PlayInfo, PlayRom};
use ruya_library::profile_items::{self, Game as SteamGame, SteamRead};
use ruya_library::romlink::requirement;
use ruya_library::roms::RomInfo;
use ruya_library::view::View;
use ruya_play_format::manifest::{RomDump, RomRequirement};
use ruya_systems::Systems;
use zbus::zvariant::OwnedValue;

const SYSTEMS: &str = "[[system]]\nid = \"megadrive\"\nname = \"Mega Drive\"\nlibretro = \"Sega - Mega Drive - Genesis\"\n";
const A: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const B: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
const C: &str = "cccccccccccccccccccccccccccccccccccccccc";
const PLAY_KEYS: [&str; 6] = [
    "play_rom_system",
    "play_rom_system_name",
    "play_rom_name",
    "play_rom_size",
    "play_rom_matches",
    "play_rom_match_labels",
];

fn flatpak(id: &str, title: &str, play: Option<PlayInfo>) -> Item {
    Item {
        id: format!("flatpak:{id}"),
        kind: Kind::Game,
        title: title.into(),
        source: Source::Flatpak,
        launch: format!("flatpak:{id}"),
        art: Vec::new(),
        last_played: 0,
        added: 0,
        play,
        declared: Vec::new(),
        rom: None,
        systems: Vec::new(),
        image: false,
        emulator: false,
        remote: String::new(),
    }
}

/// The label [`port`] gives the dump B; A and C have none.
const B_LABEL: &str = "Europe, Rev 1";

/// A port `play.<id>` that needs the Mega Drive game whose good dumps are `sha1s`.
fn port(id: &str, title: &str, sha1s: &[&str]) -> Item {
    let systems = Systems::parse(SYSTEMS).unwrap();
    let need = RomRequirement {
        system: "megadrive".into(),
        name: [
            ("de".to_string(), "Laternenfall".to_string()),
            ("en".to_string(), "Lanternfall".to_string()),
        ]
        .into(),
        dumps: sha1s
            .iter()
            .map(|s| RomDump {
                sha1: s.to_string(),
                label: (*s == B).then(|| B_LABEL.to_owned()),
                size: Some(1_048_576),
            })
            .collect(),
    };
    flatpak(
        &format!("play.{id}"),
        title,
        Some(PlayInfo {
            requires_rom: Some(PlayRom::new(need, Some(&systems))),
            ..PlayInfo::default()
        }),
    )
}

fn entry_id(n: u8) -> String {
    ruya_ids::rom_item(&ruya_ids::entry_id_from([n; ruya_ids::ENTRY_ID_BYTES]))
}

fn entry(n: u8, sha1: &str, available: bool) -> Item {
    Item {
        id: entry_id(n),
        kind: Kind::Game,
        title: format!("Lanternfall ({n})"),
        source: Source::Rom,
        launch: String::new(),
        art: Vec::new(),
        last_played: 0,
        added: 0,
        play: None,
        declared: Vec::new(),
        rom: Some(RomInfo {
            system: "megadrive".into(),
            system_name: "Mega Drive".into(),
            region: None,
            members: 1,
            discs: 1,
            available,
            location: Some(ruya_ids::INTERNAL_LOCATION.into()),
            sha1: Some(sha1.into()),
            size: 1_048_576,
            ports: Vec::new(),
        }),
        systems: Vec::new(),
        image: false,
        emulator: false,
        remote: String::new(),
    }
}

/// The ports: one with no copy (C is in no entry), one with one, one with several (A before B in
/// its list), and a `.play` app that needs no ROM.
fn library() -> Vec<Item> {
    vec![
        port("needs", "Needs DX", &[C]),
        port("one", "One DX", &[B]),
        port("several", "Several DX", &[A, B]),
        flatpak("play.plain", "Plain", Some(PlayInfo::default())),
    ]
}

/// Entry 7 holds B and is on an absent drive; entries 5 and 3 hold A.
fn collection() -> Vec<Item> {
    vec![entry(7, B, false), entry(5, A, true), entry(3, A, true)]
}

fn served(view: &View) -> Vec<Dict> {
    served_to(view, "", &GameChoices::default())
}

fn served_to(view: &View, profile: &str, choices: &GameChoices) -> Vec<Dict> {
    let games = view.games_of(profile, choices);
    games.iter().map(record).collect()
}

fn find<'a>(list: &'a [Dict], id: &str) -> &'a Dict {
    list.iter()
        .find(|r| String::try_from(r["id"].try_clone().unwrap()).unwrap() == id)
        .unwrap_or_else(|| panic!("{id} is not a game of the list"))
}

fn strings(r: &Dict, key: &str) -> Vec<String> {
    Vec::try_from(r[key].try_clone().unwrap()).unwrap()
}

fn text(r: &Dict, key: &str) -> String {
    String::try_from(r[key].try_clone().unwrap()).unwrap()
}

fn installations(r: &Dict) -> Vec<HashMap<String, OwnedValue>> {
    Vec::try_from(r["installations"].try_clone().unwrap()).unwrap()
}

#[test]
fn a_port_with_no_copy_needs_one_and_lists_no_match() {
    let mut view = View::new(library());
    view.set_roms(collection());
    let list = served(&view);
    let needs = find(&list, "flatpak:play.needs");
    assert_eq!(strings(needs, "play_rom_matches"), Vec::<String>::new());
    assert_eq!(text(needs, "play_rom_system"), "megadrive");
    assert_eq!(text(needs, "play_rom_system_name"), "Mega Drive");
    assert_eq!(
        text(needs, "play_rom_name"),
        "Lanternfall",
        "English, not the first language"
    );
    assert_eq!(
        u64::try_from(needs["play_rom_size"].try_clone().unwrap()).unwrap(),
        1_048_576
    );
}

#[test]
fn one_and_several_matches_are_in_the_launchers_pick_order() {
    let mut view = View::new(library());
    view.set_roms(collection());
    let list = served(&view);
    assert_eq!(
        strings(find(&list, "flatpak:play.one"), "play_rom_matches"),
        [entry_id(7)]
    );
    // A's entries first (the list's first SHA-1), the lower id first, then B's.
    assert_eq!(
        strings(find(&list, "flatpak:play.several"), "play_rom_matches"),
        [entry_id(3), entry_id(5), entry_id(7)]
    );
}

/// ADR-048 A28 point 4: a set and its disc 1 alone have the same primary SHA-1; the set comes first
/// whatever the ids are.
#[test]
fn a_whole_set_comes_before_its_first_disc_alone() {
    let mut set = entry(9, B, true);
    let rom = set.rom.as_mut().unwrap();
    (rom.members, rom.discs) = (3, 2);
    let mut view = View::new(library());
    view.set_roms(vec![entry(1, B, true), set]);
    assert_eq!(
        strings(find(&served(&view), "flatpak:play.one"), "play_rom_matches"),
        [entry_id(9), entry_id(1)]
    );
}

/// ADR-039 amendment 3: `play_rom_match_labels` names the dump of each match that has a label, on
/// the port's record only: no key of the entry's own record holds it.
#[test]
fn the_matches_labels_are_the_ports_alone() {
    let mut view = View::new(library());
    view.set_roms(collection());
    let list = served(&view);
    let labels = |id: &str| -> HashMap<String, String> {
        HashMap::try_from(
            find(&list, id)["play_rom_match_labels"]
                .try_clone()
                .unwrap(),
        )
        .unwrap()
    };
    let only_b = HashMap::from([(entry_id(7), B_LABEL.to_owned())]);
    assert_eq!(labels("flatpak:play.one"), only_b);
    assert_eq!(
        labels("flatpak:play.several"),
        only_b,
        "A's two have no label"
    );
    assert!(
        labels("flatpak:play.needs").is_empty(),
        "no match, no label"
    );
    let entry = format!("{:?}", find(&list, &entry_id(7)));
    assert!(!entry.contains(B_LABEL), "{entry}");
}

#[test]
fn an_entry_on_an_absent_drive_is_still_a_match_and_says_it_is_not_there() {
    let mut view = View::new(library());
    view.set_roms(collection());
    let list = served(&view);
    assert!(strings(find(&list, "flatpak:play.one"), "play_rom_matches").contains(&entry_id(7)));
    let absent = installations(find(&list, &entry_id(7)));
    assert!(
        !bool::try_from(absent[0]["available"].try_clone().unwrap()).unwrap(),
        "its installation is not available"
    );
}

#[test]
fn an_entry_lists_the_ports_that_use_it_and_its_size() {
    let mut view = View::new(library());
    view.set_roms(collection());
    let list = served(&view);
    assert_eq!(
        strings(find(&list, &entry_id(7)), "rom_ports"),
        ["flatpak:play.one", "flatpak:play.several"],
        "the Flatpak list's order: title, then id"
    );
    assert_eq!(
        strings(find(&list, &entry_id(3)), "rom_ports"),
        ["flatpak:play.several"]
    );
    assert_eq!(
        u64::try_from(find(&list, &entry_id(3))["rom_size"].try_clone().unwrap()).unwrap(),
        1_048_576
    );
}

#[test]
fn a_play_app_without_requires_rom_has_none_of_the_keys() {
    let mut view = View::new(library());
    view.set_roms(collection());
    let list = served(&view);
    let plain = find(&list, "flatpak:play.plain");
    for key in PLAY_KEYS {
        assert!(!plain.contains_key(key), "{key}");
    }
    assert!(!plain.contains_key("rom_ports"));
    // And an entry's keys are an entry's alone.
    let one = find(&list, "flatpak:play.one");
    assert!(!one.contains_key("rom_ports") && !one.contains_key("rom_size"));
}

/// The ids are installation ids, as ListItems serves them after the grouping (RUY-137): an entry the
/// player linked into a Steam game is no game of its own, yet the port's match still names it, and
/// exactly one game holds it as an installation.
#[test]
fn the_ids_are_installation_ids_after_the_grouping() {
    let mut view = View::new(library());
    view.set_roms(collection());
    view.put(
        "p1",
        profile_items::decode(&profile_items::encode(&SteamRead {
            games: vec![SteamGame {
                appid: "10".into(),
                name: "Lanternfall (Steam)".into(),
                last_played: 1,
            }],
            ..SteamRead::new()
        }))
        .unwrap(),
    );
    let mut choices = GameChoices::default();
    choices.links.insert(
        "steam:10".into(),
        vec![entry_id(3), "flatpak:play.one".into()],
    );
    let list = served_to(&view, "p1", &choices);
    let game_ids: Vec<String> = list.iter().map(|r| text(r, "id")).collect();
    assert!(
        !game_ids.contains(&entry_id(3)),
        "the entry is an installation of the Steam game"
    );
    let holders = |id: &str| {
        list.iter()
            .filter(|r| {
                installations(r)
                    .iter()
                    .any(|i| String::try_from(i["id"].try_clone().unwrap()).unwrap() == id)
            })
            .count()
    };
    let several = find(&list, "flatpak:play.several");
    for id in strings(several, "play_rom_matches") {
        assert_eq!(holders(&id), 1, "{id}");
    }
    // The port "one" is linked too: the Steam game's record is its preferred installation's (the
    // .play), and its match is served there under the game's id.
    let steam = find(&list, "steam:10");
    assert_eq!(strings(steam, "play_rom_matches"), [entry_id(7)]);
    // The entry's own link back still names the port by its installation id.
    let entry7 = find(&list, &entry_id(7));
    assert!(strings(entry7, "rom_ports").contains(&"flatpak:play.one".to_string()));
}

/// Before the collection was read once, nobody says that the player has no copy: not the port's own
/// record, not `MatchRom` (RUY-2009). The first read is told even when it is empty and the list stays
/// as it is, because who asked `MatchRom` waits for it.
#[test]
fn before_the_first_read_a_copy_is_not_known_and_the_first_read_is_told() {
    let need = requirement("megadrive", &[B.to_owned()]).unwrap();
    let plain = || vec![flatpak("org.example.App", "App", None)];
    for (items, collection, entries) in [
        (plain(), Vec::new(), Vec::new()),
        (library(), Vec::new(), Vec::new()),
        (library(), collection(), vec![entry_id(7)]),
    ] {
        let ported = items.len() > 1;
        let mut view = View::new(items.clone());
        // A new scan does not make it known.
        view.set_flatpak(items, true);
        assert_eq!(view.rom_matches(&need), None);
        if ported {
            let list = served(&view);
            let port = find(&list, "flatpak:play.one");
            assert_eq!(text(port, "play_rom_name"), "Lanternfall");
            for key in ["play_rom_matches", "play_rom_match_labels"] {
                assert!(!port.contains_key(key), "{key}");
            }
        }
        assert!(view.set_roms(collection.clone()), "the first read");
        assert!(!view.set_roms(collection), "the same read again");
        assert_eq!(view.rom_matches(&need), Some(entries.clone()));
        if ported {
            let list = served(&view);
            let port = find(&list, "flatpak:play.one");
            assert_eq!(strings(port, "play_rom_matches"), entries);
        }
    }
}

/// `MatchRom` as the service answers it, for a package that is not installed.
#[test]
fn match_rom_answers_for_a_package_that_is_not_installed() {
    let state = tempfile::tempdir().unwrap();
    let lib = LibraryIface::new(Sources {
        lister: Box::new(FixtureLister::new("")),
        play_root: "/nonexistent".into(),
        play_runners: "/nonexistent".into(),
        choices_dir: state.path().to_path_buf(),
        systems: Some(Systems::parse(SYSTEMS).unwrap()),
    });
    let ask = |system: &str, sha1s: &[&str]| {
        let sha1s: Vec<String> = sha1s.iter().map(|s| s.to_string()).collect();
        lib.rom_match(system, &sha1s)
    };
    let known = |ids: &[u8]| Ok(ids.iter().map(|n| entry_id(*n)).collect::<Vec<_>>());
    assert_eq!(ask("megadrive", &[A]), Err(Status::Failed), "not read yet");
    assert_eq!(ask("megadrive", &["a"]), Err(Status::Invalid));
    lib.set_roms(Vec::new());
    assert_eq!(ask("megadrive", &[A]), known(&[]));
    lib.set_roms(collection());
    assert_eq!(ask("megadrive", &[A, B]), known(&[3, 5, 7]));
    assert_eq!(ask("megadrive", &[B, A]), known(&[7, 3, 5]));
    assert_eq!(ask("megadrive", &[C]), known(&[]));
    assert_eq!(ask("chip8", &[A]), known(&[]), "another system");
    assert_eq!(ask("megadrive", &[]), Err(Status::Invalid));
}

/// The collection changes (GameData1's EntriesChanged reads it again): an emptied collection
/// leaves every port with no match and changes the served list (ItemsChanged), a new read brings
/// the links back; the same read again changes nothing.
#[test]
fn a_new_read_of_the_collection_relinks_and_counts_as_a_change() {
    let mut view = View::new(library());
    assert!(view.set_roms(collection()));
    assert!(!view.set_roms(collection()), "the same read again");
    assert!(view.set_roms(Vec::new()), "the entries were deleted");
    let list = served(&view);
    assert!(strings(find(&list, "flatpak:play.several"), "play_rom_matches").is_empty());
    assert!(view.set_roms(collection()), "imported again");
    let list = served(&view);
    assert_eq!(
        strings(find(&list, "flatpak:play.several"), "play_rom_matches").len(),
        3
    );
    // A new scan without the port drops its link from the entry.
    assert!(view.set_flatpak(vec![port("several", "Several DX", &[A, B])], true));
    let list = served(&view);
    assert_eq!(
        strings(find(&list, &entry_id(7)), "rom_ports"),
        ["flatpak:play.several"]
    );
}
