//! RUY-403: the interface ruya-library serves is the one in api/dbus/org.ruyaos.Library1.xml.

use std::collections::BTreeMap;

use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, record_signatures,
};
use ruya_library::catalog::{scan, Source};
use ruya_library::dbus::{
    installation_record, record, resolution_record, runner_record, LibraryIface, Sources,
};
use ruya_library::flatpak::FixtureLister;
use ruya_library::games::{group, GameChoices};
use ruya_library::play::PlayRom;
use ruya_library::profile_items::{self, Game, SteamRead};
use ruya_library::roms::RomInfo;
use ruya_library::runners::{Resolution, Runner};
use ruya_play_format::manifest::{RomDump, RomRequirement};

mod common;
use common::{full_deployment, FULL_ROW};

#[test]
fn library1_matches_the_contract() {
    // The first scan stores the Flatpak baseline (`added.rs`): in a folder of its own.
    let state = tempfile::tempdir().unwrap();
    let iface = LibraryIface::new(Sources {
        lister: Box::new(FixtureLister::new("")),
        play_root: std::path::PathBuf::from("/nonexistent"),
        play_runners: std::path::PathBuf::from("/nonexistent"),
        choices_dir: state.path().to_path_buf(),
        systems: None,
    });
    assert_serves("org.ruyaos.Library1.xml", &iface, &[]);
    assert_interfaces_are("org.ruyaos.Library1.xml", &["org.ruyaos.Library1"]);
}

/// RUY-885: the keys of the `a{sv}` item record, with their signatures, are the ones the contract
/// documents: a plain Flatpak app, a Steam game and a fully populated `.play` app go through the
/// same `record()` the service serves. The samples between them serve every documented key.
#[test]
fn library1_item_records_have_the_documented_keys() {
    let dir = tempfile::tempdir().unwrap();
    full_deployment(dir.path());
    let rows = format!("org.example.App\tApp\tflathub\n{FULL_ROW}");
    let mut items = scan(
        &FixtureLister::new(&rows),
        dir.path(),
        &dir.path().join("runners"),
        None,
    );
    // A Steam game as PutProfileItems takes it in (RUY-1056): the reader's document, decoded.
    let steam = profile_items::encode(&SteamRead {
        games: vec![Game {
            appid: "220".into(),
            name: "Turbo Racer".into(),
            last_played: 1_700_000_000,
        }],
        ..SteamRead::new()
    });
    items.extend(profile_items::decode(&steam).unwrap().items);
    // The runner keys come from the launcher's resolution, which only Linux runs on a real folder
    // (play.rs tests the mapping): one sample that resolves and one that is refused serve them on
    // every host.
    let play = items
        .iter()
        .find(|i| i.id == "flatpak:play.com.example.starhopper")
        .unwrap();
    let mut resolved = play.clone();
    resolved.id = "flatpak:play.resolved".into();
    let info = resolved.play.as_mut().unwrap();
    info.resolution.resolve_error = None;
    info.resolution.runner = Some("wine 10.2".into());
    info.resolution.runner_source = Some("system".into());
    info.resolution.runner_tested = Some("9.20".into());
    // play_fallback is ResolveRunner's (a choice); the item record shares the key and the code.
    info.resolution.fallback = true;
    // RUY-1985: a port that needs the player's ROM (with its size, so every play_rom_* key is
    // served); the links are View's (romlink.rs), set here as it sets them.
    let mut port = play.clone();
    port.id = "flatpak:play.port".into();
    let matched = ruya_ids::rom_item(&ruya_ids::entry_id_from([1; ruya_ids::ENTRY_ID_BYTES]));
    port.play.as_mut().unwrap().requires_rom = Some(PlayRom {
        matches: Some(vec![matched.clone()]),
        match_labels: [(matched, "Europe, Rev 1".to_string())].into(),
        ..PlayRom::new(
            RomRequirement {
                system: "psx".into(),
                name: [("en".to_string(), "Ashen Odyssey".to_string())].into(),
                dumps: vec![RomDump {
                    sha1: "a".repeat(40),
                    label: Some("Europe, Rev 1".into()),
                    size: Some(4096),
                }],
            },
            None,
        )
    });
    let mut refused = play.clone();
    refused.id = "flatpak:play.refused".into();
    let why = &mut refused.play.as_mut().unwrap().resolution;
    why.resolve_error = Some("No runner.".into());
    why.resolve_code = Some("resolve.no_system_runner".into());
    items.extend([resolved, refused, port]);
    // A game of two installations (the player linked a plain app and a .play app, so the .play's
    // runner and version are an installation's) and two games with one title (a suggestion each).
    let mut racer = items[0].clone();
    racer.id = "flatpak:org.example.Racer".into();
    racer.title = "Turbo Racer".into();
    items.push(racer);
    // RUY-2303: an emulator, whose one controller choice counts for every game it runs.
    let mut emulator = items[0].clone();
    emulator.id = "flatpak:org.example.Emulator".into();
    emulator.play = None;
    emulator.systems = vec!["psx".into()];
    items.push(emulator);
    // RUY-144: a ROM set with a region and one without, absent from the internal collection.
    for (n, region, available) in [(1u8, Some("Europe"), true), (2, None, false)] {
        let mut rom = items[0].clone();
        rom.id = ruya_ids::rom_item(&ruya_ids::entry_id_from([n; ruya_ids::ENTRY_ID_BYTES]));
        rom.source = Source::Rom;
        rom.play = None;
        rom.launch = String::new();
        rom.rom = Some(RomInfo {
            system: "psx".into(),
            system_name: "PlayStation".into(),
            region: region.map(str::to_owned),
            members: 3,
            discs: 2,
            available,
            location: (n == 2).then(|| "d0".repeat(16)),
            sha1: None,
            size: 1 << 33,
            ports: if n == 1 {
                vec!["flatpak:play.port".into()]
            } else {
                Vec::new()
            },
        });
        items.push(rom);
    }
    let mut choices = GameChoices::default();
    choices.links.insert(
        "flatpak:org.example.App".into(),
        vec!["flatpak:play.resolved".into()],
    );
    let games = group(&ruya_library::catalog::merge(items, Vec::new()), &choices);
    let samples: Vec<(String, BTreeMap<String, String>)> = games
        .iter()
        .map(|g| (g.id.clone(), record_signatures(&record(g))))
        .collect();
    let labelled: Vec<(&str, BTreeMap<String, String>)> = samples
        .iter()
        .map(|(l, k)| (l.as_str(), k.clone()))
        .collect();
    assert_record_served("org.ruyaos.Library1.xml", "Item", &labelled);
    let linked = games
        .iter()
        .find(|g| g.id == "flatpak:org.example.App")
        .unwrap();
    assert_eq!(linked.installations.len(), 2);
    assert!(games.iter().any(|g| !g.suggestions.is_empty()));

    // RUY-137: the Installation record, every installation of every game.
    let installs: Vec<(String, BTreeMap<String, String>)> = games
        .iter()
        .flat_map(|g| {
            g.installations.iter().enumerate().map(move |(n, i)| {
                let label = format!("{} in {}", i.id, g.id);
                (
                    label,
                    record_signatures(&installation_record(i, n == g.preferred)),
                )
            })
        })
        .collect();
    let labelled: Vec<(&str, BTreeMap<String, String>)> = installs
        .iter()
        .map(|(l, k)| (l.as_str(), k.clone()))
        .collect();
    assert_record_served("org.ruyaos.Library1.xml", "Installation", &labelled);
}

/// RUY-137, RUY-1879, RUY-1914, RUY-2340: the installation, Home, view and controller calls take the
/// caller rule of SetRunnerChoice: the shell and root (the bus policy), never root only. None carries
/// `org.ruyaos.Caller`, which would make lint-bus-policies deny it to ruya-shell, the policy names
/// none of them, and its default context denies everyone else.
#[test]
fn the_installation_home_view_and_controller_calls_are_for_the_shell_and_root() {
    let xml = ruya_contract_test::read_contract("org.ruyaos.Library1.xml");
    let policy =
        include_str!("../../../image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.Library1.conf");
    for method in [
        "SetPreferredInstallation",
        "LinkInstallations",
        "UnlinkInstallation",
        "GetHome",
        "SetHomeRowHidden",
        "MoveHomeRow",
        "PinItem",
        "UnpinItem",
        "MovePin",
        "SetItemHidden",
        "GetViews",
        "SetView",
        "MatchRom",
        "GetControllerChoice",
        "SetControllerChoice",
    ] {
        let at = xml
            .find(&format!("<method name=\"{method}\">"))
            .unwrap_or_else(|| panic!("{method} is not in the contract"));
        let body = &xml[at..at + xml[at..].find("</method>").unwrap()];
        assert!(
            !body.contains("org.ruyaos.Caller"),
            "{method} is not root only"
        );
        assert!(!policy.contains(method), "the policy names {method}");
    }
    let default = &policy[policy.find("<policy context=\"default\">").unwrap()..];
    assert!(default.contains("<deny send_destination=\"org.ruyaos.Library1\"/>"));
    let shell = &policy[policy.find("<policy user=\"ruya-shell\">").unwrap()..];
    assert!(shell.contains("<allow send_destination=\"org.ruyaos.Library1\"/>"));
}

const PROFILES1: &str = "org.ruyaos.Profiles1";

fn baseline() -> serde_json::Value {
    serde_json::from_str(include_str!("../../../image/security-baseline.json")).unwrap()
}

/// RUY-144: ruya-library calls GameData1's ListEntries and nothing else of an internal service
/// (its per-method allow-list): never CountEntries (the shell's, ADR-048 A11 point 3)
/// and never OpenEntry (no ROM fd reaches the library). Of Profiles1 it calls ListGuests (the
/// guest rule of the all-profiles Play with layer, RUY-1413) and, with it, ListProfiles (who
/// exists, ADR-062), and reads no property. The lint holds the bus policy to this table; this holds
/// the table to these three methods, and the source to the table.
#[test]
fn the_library_may_call_list_entries_and_the_two_profile_lists_only() {
    let baseline = baseline();
    let methods = baseline["method_callers"]["ruya-library"]["methods"]
        .as_array()
        .expect("ruya-library has a method_callers entry");
    let calls: Vec<[&str; 3]> = methods
        .iter()
        .map(|m| ["destination", "interface", "member"].map(|key| m[key].as_str().unwrap()))
        .collect();
    let gamedata1 = "org.ruyaos.GameData1";
    assert_eq!(
        calls,
        [
            [gamedata1, gamedata1, "ListEntries"],
            [PROFILES1, PROFILES1, "ListGuests"],
            [PROFILES1, PROFILES1, "ListProfiles"],
        ]
    );
    let src = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    for entry in std::fs::read_dir(src).unwrap() {
        let path = entry.unwrap().path();
        let text = std::fs::read_to_string(&path).unwrap();
        for member in ["CountEntries", "OpenEntry", "ListSystems"] {
            assert!(
                !text.contains(member),
                "{} names GameData1.{member}",
                path.display()
            );
        }
        // Profiles1 only through its two client crates, and there only what reads no property
        // (`ruya-profiles-follow/tests/follow.rs` holds the follow to the two lists).
        assert!(!text.contains(PROFILES1), "{}", path.display());
        for (krate, allowed) in [
            (
                "ruya_profiles_client::",
                &["temporary_guests(", "Directory;"][..],
            ),
            ("ruya_profiles_follow::", &["follow_directory("][..]),
        ] {
            for used in text.split(krate).skip(1) {
                assert!(
                    allowed.iter().any(|may| used.starts_with(may)),
                    "{} uses {krate}{}",
                    path.display(),
                    used.lines().next().unwrap_or_default()
                );
            }
        }
    }
}

/// ADR-062 point 5: the one signal of Profiles1 that reaches the library is ProfilesChanged, in
/// both tables (the lint holds the two policies to them).
#[test]
fn the_library_hears_profiles_changed_only() {
    let baseline = baseline();
    let signals = |list: &serde_json::Value, from: [&str; 2], to: [&str; 2]| -> Vec<[String; 2]> {
        let own = |v: &serde_json::Value| v.as_str().unwrap().to_owned();
        let list = list.as_array().unwrap().iter();
        list.filter(|s| s[from[0]] == from[1] && s[to[0]] == to[1])
            .map(|s| [own(&s["interface"]), own(&s["member"])])
            .collect()
    };
    let only = [[PROFILES1.to_owned(), "ProfilesChanged".to_owned()]];
    let sent = signals(
        &baseline["service_signals"],
        ["user", "ruya-profiles"],
        ["destination", "org.ruyaos.Library1"],
    );
    assert_eq!(sent, only, "service_signals");
    let followed = signals(
        &baseline["signal_followers"]["followers"],
        ["name", PROFILES1],
        ["follower", "ruya-library"],
    );
    assert_eq!(followed, only, "signal_followers");
}

/// RUY-959: the Runner record of ListRunners and the Resolution record of ResolveRunner, through
/// the functions the service serves them with.
#[test]
fn library1_runner_and_resolution_records_have_the_documented_keys() {
    let full = Runner {
        family: "proton-ge".into(),
        kind: "proton".into(),
        version: "GE-Proton11-13".into(),
        licence: Some("BSD-3-Clause".into()),
        source_url: Some("https://example.org/ge".into()),
    };
    let bare = Runner {
        licence: None,
        source_url: None,
        ..full.clone()
    };
    assert_record_served(
        "org.ruyaos.Library1.xml",
        "Runner",
        &[
            ("full", record_signatures(&runner_record(&full))),
            ("bare", record_signatures(&runner_record(&bare))),
        ],
    );
    let resolved = Resolution {
        runner: Some("wine 10.2".into()),
        runner_source: Some("system".into()),
        runner_tested: Some("9.20".into()),
        resolve_error: None,
        resolve_code: None,
        fallback: true,
    };
    let refused = Resolution {
        resolve_error: Some("No runner.".into()),
        resolve_code: Some("resolve.no_system_runner".into()),
        ..Resolution::default()
    };
    assert_record_served(
        "org.ruyaos.Library1.xml",
        "Resolution",
        &[
            ("resolved", record_signatures(&resolution_record(&resolved))),
            ("refused", record_signatures(&resolution_record(&refused))),
            (
                "native",
                record_signatures(&resolution_record(&Resolution::default())),
            ),
        ],
    );
}

/// RUY-1879: the Home record of GetHome, through the function the service serves it with, and the
/// built-in rows the contract names are the service's.
#[test]
fn library1_home_record_has_the_documented_keys() {
    use ruya_library::dbus::home_record;
    use ruya_library::home::{HomeLayout, BUILT_IN_ROWS};
    let home = HomeLayout::default().home(&Default::default());
    let served = record_signatures(&home_record(&home));
    assert_eq!(served.get("rows").map(String::as_str), Some("a(sb)"));
    assert_record_served("org.ruyaos.Library1.xml", "Home", &[("default", served)]);
    let xml = ruya_contract_test::read_contract("org.ruyaos.Library1.xml");
    let names = BUILT_IN_ROWS.map(|row| format!("{row:?}")).join(", ");
    assert!(xml.contains(&format!("{names}   the built-in rows")));
}

/// RUY-1413: the Candidate record of PlayWithCandidates through the function the service serves it
/// with, and the key grammar the contract documents is the one the service takes.
#[test]
fn library1_candidate_record_and_play_with_keys_are_the_documented_ones() {
    use ruya_library::dbus::{candidate_record, CandidateChoice};
    use ruya_library::play_with::{parse_key, Candidate, CandidateKind, Key, Origin};
    let c = |chosen, default| CandidateChoice {
        candidate: Candidate {
            app: "org.example.Emu".into(),
            name: "Emu".into(),
            kind: CandidateKind::Emulator,
        },
        chosen,
        default,
    };
    // `origin` is on the default's record and nowhere else (ADR-048 A17.2): the sample without a
    // default serves no `origin`, the one with it serves it, and the contract marks it optional.
    let plain = record_signatures(&candidate_record(&c(true, None)));
    let default = record_signatures(&candidate_record(&c(false, Some(Origin::System))));
    assert!(!plain.contains_key("origin"));
    assert_eq!(default.get("origin").map(String::as_str), Some("s"));
    assert_record_served(
        "org.ruyaos.Library1.xml",
        "Candidate",
        &[("chosen", plain), ("default", default)],
    );
    for origin in [Origin::SystemAll, Origin::System, Origin::Only] {
        let served = candidate_record(&c(false, Some(origin)));
        assert_eq!(
            String::try_from(served["origin"].try_clone().unwrap()).unwrap(),
            origin.as_str()
        );
    }
    let xml = ruya_contract_test::read_contract("org.ruyaos.Library1.xml");
    let entry = "0123456789abcdef0123456789abcdef";
    for kind in [CandidateKind::Emulator, CandidateKind::Port] {
        let mut choice = c(false, None);
        choice.candidate.kind = kind;
        let served = String::try_from(candidate_record(&choice)["kind"].try_clone().unwrap());
        assert_eq!(served.unwrap(), kind.as_str());
        assert!(
            xml.contains(&format!("\"{}\" (a", kind.as_str())),
            "{kind:?}"
        );
    }
    for (documented, key, parsed) in [
        (
            "\"system:<id>\"",
            "system:psx".to_owned(),
            Key::System("psx"),
        ),
        (
            "\"item:rom:<entry-id>\"",
            format!("item:rom:{entry}"),
            Key::Item(&format!("rom:{entry}")),
        ),
    ] {
        assert!(xml.contains(documented), "{documented} is not documented");
        assert_eq!(parse_key(&key), Some(parsed));
    }
    for bad in [
        "item:steam:220",
        "item:flatpak:org.example.App",
        "system:PSX",
        "psx",
    ] {
        assert_eq!(parse_key(bad), None, "{bad}");
    }
}

/// RUY-1914: the View record of GetViews, through the function the service serves it with.
#[test]
fn library1_view_record_has_the_documented_keys() {
    let served = record_signatures(&ruya_library::dbus::view_record(&Default::default()));
    assert_record_served("org.ruyaos.Library1.xml", "View", &[("default", served)]);
}
