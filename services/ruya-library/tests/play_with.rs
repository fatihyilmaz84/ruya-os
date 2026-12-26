//! RUY-1413 (ADR-048 A13.1-2): Library1's Play with through the interface the service serves (its
//! rules, without a bus): the candidates an installation's metainfo makes, the two layers, the
//! resolution order and the checks of SetPlayWith.

use std::collections::HashMap;
use std::fs;
use std::path::Path;
use std::sync::{Arc, Mutex};

use ruya_library::catalog::{Item, Kind, Source};
use ruya_library::choices::{Status, CONSOLE_FILE};
use ruya_library::dbus::{CandidateChoice, LibraryIface, Sources};
use ruya_library::flatpak::AppLister;
use ruya_library::installed::{Announcer, Installed};
use ruya_library::play_with::Origin;
use ruya_library::roms::RomInfo;

mod common;
use common::choice_files;
use ruya_contract_test::installation::{commit, signed, trust, unlink, Console, CLAIM};
use ruya_systems::Systems;

const SYSTEMS: &str = "[[system]]\nid = \"psx\"\nname = \"PlayStation\"\nlibretro = \"P\"\n\
                       [[system]]\nid = \"snes\"\nname = \"Super Nintendo\"\nlibretro = \"S\"\n\
                       [[system]]\nid = \"n64\"\nname = \"Nintendo 64\"\nlibretro = \"N\"\n";
const ASHEN: &str = "rom:0123456789abcdef0123456789abcdef";
const KART: &str = "rom:fedcba9876543210fedcba9876543210";
const CASTLE: &str = "rom:00000000000000000000000000000001";
const DUCK: &str = "org.example.DuckStation";
const BEETLE: &str = "org.example.Beetle";
const SNES9X: &str = "org.example.Snes9x";

/// A Flatpak installation whose `flatpak list` the test changes (an install, an uninstall), and its
/// apps on disk.
#[derive(Clone)]
struct Installation {
    console: Arc<Console>,
    rows: Arc<Mutex<String>>,
    metainfo: Arc<HashMap<String, String>>,
}

impl AppLister for Installation {
    fn list(&self, _: ruya_flatpak::Installation) -> Result<Option<String>, String> {
        Ok(Some(self.rows.lock().unwrap().clone()))
    }

    fn metainfo(&self, _: ruya_flatpak::Installation, id: &str) -> Option<String> {
        self.metainfo.get(id).cloned()
    }
}

fn metainfo(systems: &str) -> String {
    format!(
        "<component><custom><value key=\"x-ruya-systems\">{systems}</value></custom></component>"
    )
}

const ALL_ROWS: &str = "org.example.DuckStation\tDuckStation\tflathub\n\
                        org.example.Beetle\tBeetle PSX\tflathub\n\
                        org.example.Snes9x\tSnes9x\tflathub\n\
                        org.example.Hostile\tHostile\tflathub\n\
                        org.example.Plain\tPlain\tflathub\n";

/// `None` where this host lets nobody make a link.
fn installation() -> Option<Installation> {
    let console = Console::new()?;
    for row in ALL_ROWS.lines() {
        let id = row.split('\t').next().unwrap();
        console.deploy(id, "flathub", &commit('a'));
    }
    let mut meta = HashMap::new();
    meta.insert(DUCK.to_owned(), metainfo("psx"));
    meta.insert(BEETLE.to_owned(), metainfo("psx, snes"));
    meta.insert(SNES9X.to_owned(), metainfo("snes"));
    // Hostile metainfo: a malformed id makes the whole value nothing; it is a candidate for no
    // system, not even the good ones it names.
    meta.insert("org.example.Hostile".to_owned(), metainfo("psx,../snes"));
    Some(Installation {
        console: Arc::new(console),
        rows: Arc::new(Mutex::new(ALL_ROWS.to_owned())),
        metainfo: Arc::new(meta),
    })
}

fn rom(id: &str, system: &str) -> Item {
    Item {
        id: id.into(),
        kind: Kind::Game,
        title: id.into(),
        source: Source::Rom,
        launch: String::new(),
        art: Vec::new(),
        last_played: 0,
        added: 0,
        play: None,
        declared: Vec::new(),
        rom: Some(RomInfo {
            system: system.into(),
            system_name: system.into(),
            region: None,
            members: 1,
            discs: 1,
            available: true,
            location: Some(ruya_ids::INTERNAL_LOCATION.into()),
            sha1: None,
            size: 0,
            ports: Vec::new(),
        }),
        systems: Vec::new(),
        image: false,
        emulator: false,
        remote: String::new(),
    }
}

fn library(fp: &Installation, state: &Path) -> LibraryIface {
    let lib = LibraryIface::new(Sources {
        lister: Box::new(fp.clone()),
        play_root: fp.console.system(),
        play_runners: "/nonexistent".into(),
        choices_dir: state.to_path_buf(),
        systems: Some(Systems::parse(SYSTEMS).unwrap()),
    })
    .with_image_root(&fp.console.image());
    lib.set_roms(vec![
        rom(ASHEN, "psx"),
        rom(KART, "snes"),
        rom(CASTLE, "n64"),
    ]);
    lib
}

/// PlayWith's answer.
fn play(lib: &LibraryIface, profile: &str, item: &str) -> Result<(String, &'static str), Status> {
    zbus::block_on(lib.play_with_app(profile, item)).map(|(app, origin)| (app, origin.as_str()))
}

/// PlayWithCandidates' answer.
fn choices(lib: &LibraryIface, profile: &str, item: &str) -> Result<Vec<CandidateChoice>, Status> {
    zbus::block_on(lib.play_with_choices(profile, item))
}

fn ok(app: &str, origin: &'static str) -> Result<(String, &'static str), Status> {
    Ok((app.to_owned(), origin))
}

#[test]
fn candidates_are_the_apps_whose_metainfo_declares_the_system() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    let names = |item| -> Vec<(String, String, bool, bool)> {
        choices(&lib, "p1", item)
            .unwrap()
            .into_iter()
            .map(|c| {
                (
                    c.candidate.app,
                    c.candidate.name,
                    c.chosen,
                    c.default.is_some(),
                )
            })
            .collect()
    };
    // Two candidates, by name; none chosen, so neither is the default.
    assert_eq!(
        names(ASHEN),
        [
            (BEETLE.into(), "Beetle PSX".into(), false, false),
            (DUCK.into(), "DuckStation".into(), false, false)
        ]
    );
    // Two for snes too; the hostile app for none.
    assert_eq!(names(KART).len(), 2);
    assert!(names(CASTLE).is_empty(), "no app declares n64");
}

#[test]
fn no_candidate_is_no_app_and_one_is_the_only_one() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    assert_eq!(play(&lib, "p1", CASTLE), Err(Status::NoApp));
    assert_eq!(
        play(&lib, "p1", ASHEN),
        Err(Status::NoApp),
        "two candidates, nothing chosen"
    );
    *fp.rows.lock().unwrap() = "org.example.DuckStation\tDuckStation\tflathub\n".into();
    lib.refresh();
    assert_eq!(play(&lib, "p1", ASHEN), ok(DUCK, "only"));
    let only = choices(&lib, "p1", ASHEN).unwrap();
    assert!(only[0].chosen && only[0].default == Some(Origin::Only));
}

#[test]
fn the_choice_is_per_profile_and_the_item_beats_the_system() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    assert_eq!(
        lib.store_play_with("p1", "system:psx", DUCK, false, false),
        Ok(true)
    );
    assert_eq!(play(&lib, "p1", ASHEN), ok(DUCK, "system"));
    assert_eq!(play(&lib, "p2", ASHEN), Err(Status::NoApp), "per profile");
    let item = format!("item:{ASHEN}");
    assert_eq!(
        lib.store_play_with("p1", &item, BEETLE, false, false),
        Ok(true)
    );
    assert_eq!(play(&lib, "p1", ASHEN), ok(BEETLE, "item"));
    let marks: Vec<(String, bool, Option<Origin>)> = choices(&lib, "p1", ASHEN)
        .unwrap()
        .into_iter()
        .map(|c| (c.candidate.app, c.chosen, c.default))
        .collect();
    assert_eq!(
        marks,
        [
            (BEETLE.into(), true, None),
            (DUCK.into(), false, Some(Origin::System))
        ],
        "the game's choice is chosen, the system's is the default"
    );
    // Clearing the item's choice gives the system's back; a second clear changes nothing.
    assert_eq!(lib.store_play_with("p1", &item, "", false, false), Ok(true));
    assert_eq!(
        lib.store_play_with("p1", &item, "", false, false),
        Ok(false)
    );
    assert_eq!(play(&lib, "p1", ASHEN), ok(DUCK, "system"));
    // The choice survives a restart.
    let again = library(&fp, state.path());
    assert_eq!(play(&again, "p1", ASHEN), ok(DUCK, "system"));
}

#[test]
fn the_all_profiles_layer_beats_the_profiles_value_and_clearing_it_restores_it() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    lib.store_play_with("p1", "system:psx", DUCK, false, false)
        .unwrap();
    assert_eq!(
        lib.store_play_with("p2", "system:psx", BEETLE, true, false),
        Ok(true)
    );
    assert_eq!(play(&lib, "p1", ASHEN), ok(BEETLE, "system_all"));
    assert_eq!(play(&lib, "p3", ASHEN), ok(BEETLE, "system_all"));
    // The profile's item key still beats the all-profiles system key.
    let item = format!("item:{ASHEN}");
    lib.store_play_with("p1", &item, DUCK, false, false)
        .unwrap();
    assert_eq!(play(&lib, "p1", ASHEN), ok(DUCK, "item"));
    assert_eq!(
        lib.store_play_with("p3", &item, BEETLE, true, false),
        Ok(true)
    );
    assert_eq!(play(&lib, "p1", ASHEN), ok(BEETLE, "item_all"));
    // Clearing the all-profiles values restores the profile's own.
    lib.store_play_with("p3", &item, "", true, false).unwrap();
    assert_eq!(play(&lib, "p1", ASHEN), ok(DUCK, "item"));
    lib.store_play_with("p1", &item, "", false, false).unwrap();
    lib.store_play_with("p3", "system:psx", "", true, false)
        .unwrap();
    assert_eq!(play(&lib, "p1", ASHEN), ok(DUCK, "system"));
    assert!(
        !state.path().join(CONSOLE_FILE).exists(),
        "an empty console layer leaves no file"
    );
    assert!(
        !state.path().join("p2.json").exists(),
        "an all-profiles choice is not the setter's"
    );
}

#[test]
fn a_temporary_guest_may_not_set_the_all_profiles_layer() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    assert_eq!(
        lib.store_play_with("p11", "system:psx", DUCK, true, true),
        Err(Status::NotAllowed)
    );
    assert!(!state.path().join(CONSOLE_FILE).exists());
    // Its own layer is its own.
    assert_eq!(
        lib.store_play_with("p11", "system:psx", DUCK, false, true),
        Ok(true)
    );
    // A kept profile (any role) may.
    assert_eq!(
        lib.store_play_with("p3", "system:psx", DUCK, true, false),
        Ok(true)
    );
}

/// What is on disk of the two layers of p1.
fn stored(state: &Path) -> [String; 2] {
    ["p1.json", CONSOLE_FILE].map(|name| fs::read_to_string(state.join(name)).unwrap_or_default())
}

/// ADR-064 points 1, 5 and 6, in both layers: which build of the app a choice is for.
#[test]
fn a_choice_counts_for_its_build_and_its_makers_next_ones() {
    const BUNDLE: &str = "racer-origin";
    const OURS: &str = "ruyaos-play-local";
    const OTHER: &str = "00000000000000000000000000000000";
    // (what happened, the build that was chosen, the build now, whether the choice counts); a build
    // is its commit, its origin and its claim.
    type App = (char, &'static str, Option<&'static str>);
    let cases: [(&str, App, App, bool); 8] = [
        (
            "the same commit",
            ('a', BUNDLE, None),
            ('a', BUNDLE, None),
            true,
        ),
        (
            "a remote's update",
            ('a', "flathub", None),
            ('b', "flathub", None),
            true,
        ),
        (
            "a signed update",
            ('a', OURS, Some(CLAIM)),
            ('b', OURS, Some(CLAIM)),
            true,
        ),
        (
            "a new unsigned build",
            ('a', OURS, None),
            ('b', OURS, None),
            false,
        ),
        (
            "unsigned, then signed",
            ('a', OURS, None),
            ('b', OURS, Some(CLAIM)),
            false,
        ),
        (
            "another key record",
            ('a', OURS, Some(CLAIM)),
            ('b', OURS, Some(OTHER)),
            false,
        ),
        (
            "another remote",
            ('a', OURS, Some(CLAIM)),
            ('b', "flathub", None),
            false,
        ),
        (
            "another bundle",
            ('a', BUNDLE, None),
            ('b', BUNDLE, None),
            false,
        ),
    ];
    for (what, chosen, now, counts) in cases {
        for all_profiles in [false, true] {
            let at = format!("{what}, all profiles {all_profiles}");
            let Some(fp) = installation() else { return };
            let deploy = |(digit, origin, claim): App| {
                let folder = fp.console.deploy(DUCK, origin, &commit(digit));
                if let Some(claim) = claim {
                    trust(&folder, &signed(claim));
                }
            };
            deploy(chosen);
            let state = tempfile::tempdir().unwrap();
            let lib = library(&fp, state.path());
            let key = format!("item:{ASHEN}");
            let origin = if all_profiles { "item_all" } else { "item" };
            assert_eq!(
                lib.store_play_with("p1", &key, DUCK, all_profiles, false),
                Ok(true)
            );
            assert_eq!(play(&lib, "p1", ASHEN), ok(DUCK, origin), "{at}");

            deploy(now);
            // The answer looks at the disk itself: before and after the watch saw the change.
            let mut announcer = Announcer::default();
            for look in ["before the look", "after the look"] {
                let want = if counts {
                    ok(DUCK, origin)
                } else {
                    Err(Status::NoApp)
                };
                assert_eq!(play(&lib, "p1", ASHEN), want, "{at}, {look}");
                let chosen = choices(&lib, "p1", ASHEN).unwrap();
                let chosen: Vec<_> = chosen.iter().filter(|c| c.chosen).collect();
                assert_eq!(chosen.len(), usize::from(counts), "{at}, {look}");
                lib.follow_apps(&mut announcer, true);
            }
            let layer = &stored(state.path())[usize::from(all_profiles)];
            assert_eq!(layer.contains(&commit(now.0)), counts, "{at}: {layer}");
            assert_eq!(layer.is_empty(), !counts, "{at}: {layer}");
            // A deleted choice stays away when the build it was for is back.
            deploy(chosen);
            let want = if counts {
                ok(DUCK, origin)
            } else {
                Err(Status::NoApp)
            };
            assert_eq!(play(&lib, "p1", ASHEN), want, "{at}, the first build again");
        }
    }
}

/// The service was down when the app went: its first look says so. The app is no candidate of another
/// maker's choice when it comes back.
#[test]
fn an_uninstalled_choice_is_forgotten_at_the_next_start() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    for all_profiles in [false, true] {
        lib.store_play_with("p1", "system:psx", DUCK, all_profiles, false)
            .unwrap();
        lib.store_play_with("p1", "system:snes", BEETLE, all_profiles, false)
            .unwrap();
    }
    drop(lib);
    fp.console.remove(DUCK);
    let lib = library(&fp, state.path());
    assert_eq!(
        play(&lib, "p1", "system:psx"),
        Err(Status::NoApp),
        "before the look"
    );
    assert!(lib.follow_apps(&mut Announcer::default(), false).is_some());
    for layer in stored(state.path()) {
        assert!(!layer.contains(DUCK) && layer.contains(BEETLE), "{layer}");
    }
    fp.console.deploy(DUCK, "flathub", &commit('a'));
    assert_eq!(
        play(&lib, "p1", "system:psx"),
        Err(Status::NoApp),
        "the same build is back"
    );
}

/// While the build of the app cannot be told nothing is chosen and nothing is lost, and no list at
/// all changes nothing.
#[test]
fn a_choice_waits_while_its_app_cannot_be_told() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    for all_profiles in [false, true] {
        lib.store_play_with("p1", "system:psx", DUCK, all_profiles, false)
            .unwrap();
    }
    let before = stored(state.path());
    let mut announcer = Announcer::default();
    assert!(lib.follow_apps(&mut announcer, true).is_some());
    assert_eq!(stored(state.path()), before);

    let active = fp.console.app(DUCK).join("x86_64/stable/active");
    unlink(&active);
    assert_eq!(
        play(&lib, "p1", "system:psx"),
        Err(Status::NoApp),
        "half changed"
    );
    assert_eq!(
        lib.store_play_with("p1", "system:psx", DUCK, false, false),
        Err(Status::Failed),
        "no build to store it for"
    );
    assert!(lib.follow_apps(&mut announcer, true).is_some());
    assert_eq!(stored(state.path()), before);

    let config = fp.console.system().join("repo/config");
    let away = fp.console.system().join("config.away");
    fp.console.remove(DUCK);
    fs::rename(&config, &away).unwrap();
    assert_eq!(lib.follow_apps(&mut announcer, true), None, "no whole list");
    assert_eq!(stored(state.path()), before);
    fp.console.deploy(DUCK, "flathub", &commit('a'));
    assert_eq!(
        play(&lib, "p1", "system:psx"),
        Err(Status::NoApp),
        "no remotes"
    );
    fs::rename(&away, &config).unwrap();
    assert_eq!(play(&lib, "p1", "system:psx"), ok(DUCK, "system_all"));
}

/// A choice made while the list is read is for an app that list may not know.
#[test]
fn a_choice_stored_while_the_list_is_read_stays() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    let set = |all_profiles| {
        lib.store_play_with("p1", "system:psx", DUCK, all_profiles, false)
            .unwrap();
    };
    // A look whose list was read just before `meanwhile` happened.
    let look = |meanwhile: &dyn Fn()| {
        let installed = Installed::new(&fp.console.system(), &fp.console.image());
        let read = || {
            let apps = installed.read();
            meanwhile();
            apps
        };
        let told = lib.follow_list(&mut Announcer::default(), true, read);
        assert!(told.is_some());
    };
    fp.console.remove(DUCK);
    // The first choice of p1 and of the console: neither had a file when the list was asked for.
    look(&|| {
        fp.console.deploy(DUCK, "flathub", &commit('a'));
        set(false);
        set(true);
    });
    assert_eq!(play(&lib, "p1", "system:psx"), ok(DUCK, "system_all"));
    // A choice for another maker's app that replaced this one while the list was read.
    look(&|| {
        fp.console.deploy(DUCK, "racer-origin", &commit('b'));
        set(false);
        set(true);
    });
    for layer in stored(state.path()) {
        assert!(layer.contains(&commit('b')), "{layer}");
    }
    assert_eq!(play(&lib, "p1", "system:psx"), ok(DUCK, "system_all"));
}

#[test]
fn a_bad_key_or_app_is_invalid_and_nothing_is_stored() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    let item = format!("item:{ASHEN}");
    for (profile, key, app) in [
        ("p1", "psx", DUCK),
        ("p1", "system:", DUCK),
        ("p1", "system:PSX", DUCK),
        ("p1", "system:gba", DUCK),
        ("p1", "item:steam:220", DUCK),
        ("p1", "item:rom:0123", DUCK),
        ("p1", "system:psx", "org/example/DuckStation"),
        ("p1", "system:psx", "../org.example.DuckStation"),
        ("p1", "system:psx", "org..example.DuckStation"),
        ("p1", "system:psx", SNES9X),
        ("p1", "system:psx", "org.example.Plain"),
        ("p1", "system:psx", "org.example.Hostile"),
        ("p1", "system:psx", "org.example.NotInstalled"),
        ("p1", &item, SNES9X),
        ("../etc", "system:psx", DUCK),
        ("", "system:psx", DUCK),
    ] {
        for all in [false, true] {
            assert_eq!(
                lib.store_play_with(profile, key, app, all, false),
                Err(Status::Invalid),
                "{profile:?} {key:?} {app:?} all {all}"
            );
        }
    }
    // A game the collection does not hold is unknown; a clear of its key is fine.
    let gone = "item:rom:99999999999999999999999999999999";
    assert_eq!(
        lib.store_play_with("p1", gone, DUCK, false, false),
        Err(Status::Unknown)
    );
    assert_eq!(lib.store_play_with("p1", gone, "", false, false), Ok(false));
    assert_eq!(choice_files(state.path()), 0, "nothing was stored");
}

#[test]
fn the_read_calls_check_their_arguments() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    for item in [
        "flatpak:org.example.DuckStation",
        "rom:0123",
        "steam:220",
        "",
    ] {
        assert_eq!(play(&lib, "p1", item), Err(Status::Invalid), "{item}");
        assert_eq!(choices(&lib, "p1", item).err(), Some(Status::Invalid));
    }
    let gone = "rom:99999999999999999999999999999999";
    assert_eq!(play(&lib, "p1", gone), Err(Status::Unknown));
    assert_eq!(choices(&lib, "p1", gone).err(), Some(Status::Unknown));
    assert_eq!(play(&lib, "a/b", ASHEN), Err(Status::Invalid));
}

/// ADR-048 A17.2 (RUY-1816): `system:<id>` as the item of the two read calls answers the system
/// layers only, each origin and `no_app`; a system systems.toml does not name is `invalid`.
#[test]
fn a_system_key_reads_the_system_layers_only() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    let psx = "system:psx";
    let default_of = |profile: &str| -> Vec<(String, bool, Option<Origin>)> {
        choices(&lib, profile, psx)
            .unwrap()
            .into_iter()
            .map(|c| (c.candidate.app, c.chosen, c.default))
            .collect()
    };
    // no_app: two candidates and nothing chosen.
    assert_eq!(play(&lib, "p1", psx), Err(Status::NoApp));
    assert_eq!(
        default_of("p1"),
        [(BEETLE.into(), false, None), (DUCK.into(), false, None)]
    );
    // An item key never reaches a system read.
    let item = format!("item:{ASHEN}");
    lib.store_play_with("p1", &item, BEETLE, false, false)
        .unwrap();
    assert_eq!(play(&lib, "p1", psx), Err(Status::NoApp));
    lib.store_play_with("p1", &item, "", false, false).unwrap();
    // system: the profile's layer.
    lib.store_play_with("p1", psx, DUCK, false, false).unwrap();
    assert_eq!(play(&lib, "p1", psx), ok(DUCK, "system"));
    assert_eq!(
        default_of("p1"),
        [
            (BEETLE.into(), false, None),
            (DUCK.into(), true, Some(Origin::System))
        ]
    );
    assert_eq!(play(&lib, "p2", psx), Err(Status::NoApp));
    // system_all: the all-profiles layer beats the profile's.
    lib.store_play_with("p3", psx, BEETLE, true, false).unwrap();
    assert_eq!(play(&lib, "p1", psx), ok(BEETLE, "system_all"));
    assert_eq!(
        default_of("p1"),
        [
            (BEETLE.into(), true, Some(Origin::SystemAll)),
            (DUCK.into(), false, None)
        ]
    );
    // only: nothing chosen and exactly one candidate.
    lib.store_play_with("p3", psx, "", true, false).unwrap();
    lib.store_play_with("p1", psx, "", false, false).unwrap();
    *fp.rows.lock().unwrap() = "org.example.DuckStation\tDuckStation\tflathub\n".into();
    lib.refresh();
    assert_eq!(play(&lib, "p1", psx), ok(DUCK, "only"));
    assert_eq!(default_of("p1"), [(DUCK.into(), true, Some(Origin::Only))]);
    // A system no app plays is ok and empty, and no_app.
    assert_eq!(play(&lib, "p1", "system:n64"), Err(Status::NoApp));
    assert!(choices(&lib, "p1", "system:n64").unwrap().is_empty());
}

#[test]
fn a_system_key_that_systems_toml_does_not_name_or_is_malformed_is_invalid() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    for item in [
        "system:gba",
        "system:",
        "system:PSX",
        "system:ps-x",
        "system:psx/..",
        "item:rom:0123456789abcdef0123456789abcdef",
    ] {
        assert_eq!(play(&lib, "p1", item), Err(Status::Invalid));
        assert_eq!(
            choices(&lib, "p1", item).err(),
            Some(Status::Invalid),
            "{item}"
        );
    }
    assert_eq!(
        play(&lib, "a/b", "system:psx"),
        Err(Status::Invalid),
        "a malformed profile is invalid first"
    );
    // Without a systems.toml nothing is named.
    let none = LibraryIface::new(Sources {
        lister: Box::new(fp.clone()),
        play_root: "/nonexistent".into(),
        play_runners: "/nonexistent".into(),
        choices_dir: state.path().to_path_buf(),
        systems: None,
    });
    assert_eq!(play(&none, "p1", "system:psx"), Err(Status::Invalid));
}

#[test]
fn a_corrupt_console_file_is_moved_aside_and_the_profiles_values_count() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    fs::write(state.path().join(CONSOLE_FILE), b"{ garbled").unwrap();
    let lib = library(&fp, state.path());
    lib.store_play_with("p1", "system:psx", DUCK, false, false)
        .unwrap();
    assert_eq!(play(&lib, "p1", ASHEN), ok(DUCK, "system"));
    assert_eq!(
        lib.store_play_with("p1", "system:psx", BEETLE, true, false),
        Ok(true)
    );
    assert_eq!(play(&lib, "p1", ASHEN), ok(BEETLE, "system_all"));
    let aside = fs::read_dir(state.path())
        .unwrap()
        .flatten()
        .filter(|e| {
            e.file_name()
                .to_string_lossy()
                .starts_with(&format!("{CONSOLE_FILE}.corrupt-"))
        })
        .count();
    assert_eq!(aside, 1);
}

/// The D-Bus adapter's path (RUY-1413 round 2): Profiles1's ListGuests answer goes through the guest
/// rule. A listed guest is refused, a profile not listed may, and no answer stores nothing.
#[test]
fn the_list_guests_answer_decides_the_all_profiles_write() {
    let Some(fp) = installation() else { return };
    let state = tempfile::tempdir().unwrap();
    let lib = library(&fp, state.path());
    let guests = || Ok(vec!["p11".to_owned()]);
    assert_eq!(
        lib.store_play_with_guests("p11", "system:psx", DUCK, true, guests()),
        Err(Status::NotAllowed)
    );
    assert_eq!(
        lib.store_play_with_guests("p1", "system:psx", DUCK, true, Err("no answer".into())),
        Err(Status::Failed)
    );
    assert!(
        !state.path().join(CONSOLE_FILE).exists(),
        "neither the guest nor a failed ListGuests stored anything"
    );
    assert_eq!(
        lib.store_play_with_guests("p1", "system:psx", DUCK, true, guests()),
        Ok(true)
    );
    assert!(state.path().join(CONSOLE_FILE).exists());
}
