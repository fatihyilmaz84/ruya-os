//! The verbs on folders in memory: what a version holds, what a change, a cut, a damaged or a hostile
//! folder does to it, and what `list` tells.

use std::collections::BTreeMap;
use std::io::{self, ErrorKind};
use std::time::Duration;

use serde_json::{json, Value};

use ruya_saves_format::files::Files;
use ruya_saves_format::fixture::{FakeFiles, Node};
use ruya_saves_format::limits::{MAX_NUMBER, NUMBER_GAP};
use ruya_saves_format::manifest::{parse, Found, Manifest, Reason, Root};

use crate::run::{list, Apps};
use crate::testsupport::{ask, ask_by, save, FakeStore, APP, DAY, GIB, NOON};

fn version(more: &str) -> String {
    format!(r#"{{"verb":"version","app":"{APP}","others":0,{more}}}"#)
}

fn played() -> String {
    version(r#""reason":"played""#)
}

fn trim() -> String {
    format!(r#"{{"verb":"trim","app":"{APP}","others":0}}"#)
}

/// The statuses of the games of a `version` run.
fn made(answer: &Value) -> Vec<&str> {
    let made = answer["made"].as_array().expect("made");
    let status = made.iter().map(|m| m["status"].as_str().expect("status"));
    status.collect()
}

/// An app with one game of a save, played to its second write.
fn one_save() -> FakeFiles {
    let app = FakeFiles::new();
    save(&app, "save", "main", "slot1", 1, "one");
    save(&app, "save", "main", "slot1", 2, "two");
    app
}

/// The files below the version's folder, without the manifest.
fn files(store: &FakeStore, id: &Value) -> Vec<String> {
    let below = format!("versions/{}/", id.as_str().expect("id"));
    let nodes = store.seen.nodes();
    let files = nodes.iter().filter(|(_, n)| matches!(n, Node::File(_)));
    let names = files.filter_map(|(path, _)| path.strip_prefix(&below));
    let names = names.filter(|name| *name != "manifest.json");
    names.map(str::to_owned).collect()
}

#[test]
fn a_version_holds_the_committed_write_of_each_slot() {
    let app = one_save();
    save(&app, "state", "main", "quick", 5, "state");
    app.file("data/saves/main/slot1/data-3", b"cut");
    app.file("data/saves/main/slot1/notes.txt", b"the app's own");
    app.file("data/options.ini", b"beside the slots");
    let store = FakeStore::new();
    let request = version(r#""reason":"played","app_version":"1.2","maker":"image""#);
    let answer = ask(&store, &app, &request, NOON);
    assert_eq!(
        (&answer["status"], made(&answer)),
        (&json!("ok"), vec!["ok"])
    );
    assert_eq!(
        files(&store, &answer["made"][0]["version"]),
        [
            "data/saves/main/slot1/data-2",
            "data/saves/main/slot1/slot.json",
            "data/states/main/quick/data-5",
            "data/states/main/quick/slot.json",
        ]
    );
    let line = &answer["versions"][0];
    assert_eq!(line["version"], answer["made"][0]["version"]);
    assert_eq!(
        (&line["game"], &line["title"]),
        (&json!("main"), &json!("Lanternfall"))
    );
    assert_eq!(
        (&line["reason"], &line["time"]),
        (&json!("played"), &json!(NOON))
    );
    assert_eq!(
        (&line["app_version"], &line["maker"]),
        (&json!("1.2"), &json!("image"))
    );
    assert_eq!(line["slots"][0]["title"], "Part 2");
    let versions = store.safe_versions();
    assert_eq!(versions.len(), 1);
    let paths: Vec<_> = versions[0].files.iter().map(|f| (f.root, f.mode)).collect();
    assert_eq!(paths, vec![(Root::Data, 0o644); 4]);

    // Nothing differs: no second one, and nothing is read but names and `slot.json`.
    let copies = store.copies();
    let again = ask(&store, &app, &played(), NOON + DAY);
    assert_eq!(made(&again), ["unchanged"]);
    assert_eq!(again["made"][0]["version"], line["version"]);
    assert_eq!(
        (again["versions"].as_array().map(Vec::len), store.copies()),
        (Some(1), copies)
    );
    // The same bytes written again are another file.
    save(&app, "save", "main", "slot1", 2, "two");
    assert_eq!(made(&ask(&store, &app, &played(), NOON + DAY)), ["ok"]);
}

#[test]
fn an_app_without_slots_is_one_block() {
    let app = FakeFiles::new();
    app.file("data/saves/slot.sav", b"progress")
        .file("data/.hidden/deep/file", b"more")
        .file("config/game.ini", b"volume=3")
        .file("cache/shader", b"not a save")
        .link("data/elsewhere")
        .folder("data/empty");
    let store = FakeStore::new();
    let answer = ask(&store, &app, &played(), NOON);
    assert_eq!(made(&answer), ["ok"]);
    assert_eq!(answer["made"][0].get("game"), None);
    assert_eq!(
        files(&store, &answer["made"][0]["version"]),
        [
            "config/game.ini",
            "data/.hidden/deep/file",
            "data/saves/slot.sav"
        ]
    );
    assert_eq!(answer["versions"][0]["bytes"], 20);
    store.safe_versions();
    let block = version(r#""reason":"kept","block":true"#);
    assert_eq!(ask(&store, &app, &block, NOON)["versions"][0]["kept"], true);
    // Nothing at all, or no folder of the app.
    let none = ask(&FakeStore::new(), &FakeFiles::new(), &played(), NOON);
    assert_eq!(none["status"], "empty");
}

/// Until RUY-138: the prefix of a Windows package and what its launcher notes of it.
#[test]
fn the_block_of_a_package_leaves_its_prefix_out() {
    let app = FakeFiles::new();
    app.file("data/prefix/system.reg", b"wine")
        .file("data/proton/pfx/system.reg", b"proton")
        .file("data/.ruya-play/state.json", b"{}")
        .file("data/save.dat", b"save");
    let look = |id: &str| {
        let live = crate::live::look(&app, id, &|| Duration::ZERO);
        let paths = live.games[0].sources.iter().map(|s| s.path.clone());
        paths.collect::<Vec<_>>()
    };
    assert_eq!(look("play.org.example.game"), ["save.dat"]);
    assert_eq!(look(APP).len(), 4);
}

/// Each kind of run, cut after each of its steps, on a store that has versions already: what a manifest
/// names is always whole, no version is lost that the run was not to clear, and the next run finishes.
#[test]
fn a_cut_at_every_step_leaves_whole_versions_only() {
    let app = one_save();
    app.file("data/saves/main/slot1/picture-2.png", b"png");
    let filled = FakeStore::new();
    for day in 0..5 {
        save(
            &app,
            "save",
            "main",
            "slot1",
            3 + day,
            &format!("day {day}"),
        );
        let answer = ask(&filled, &app, &played(), NOON + day as i64 * DAY);
        assert_eq!(made(&answer), ["ok"]);
    }
    save(&app, "save", "main", "slot1", 8, "the newest");
    save(&app, "save", "other", "slot1", 1, "another game");
    let before = filled.safe_versions();
    assert_eq!(before.len(), 5);
    let versions = filled.seen.snapshot();
    let ids: Vec<String> = ask(&filled, &app, &played(), NOON)["versions"]
        .as_array()
        .expect("versions")
        .iter()
        .map(|v| v["version"].as_str().expect("id").to_owned())
        .collect();
    let oldest = &ids[ids.len() - 1];
    let requests = [
        (played(), 1),
        (
            format!(r#"{{"verb":"trim","app":"{APP}","others":{}}}"#, 400 * GIB),
            4,
        ),
        (
            format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{oldest}"}}"#),
            1,
        ),
        (
            format!(r#"{{"verb":"set-kept","app":"{APP}","version":"{oldest}","kept":true}}"#),
            0,
        ),
    ];
    for (request, may_go) in requests {
        for steps in 0.. {
            let store = FakeStore::on(&versions).cut_after(steps);
            let answer = ask(&store, &app, &request, NOON + 5 * DAY);
            let left = store.safe_versions();
            let lost = before.iter().filter(|m| !left.iter().any(|l| l.n == m.n));
            assert!(lost.count() <= may_go, "{request} cut after {steps}");
            assert!(
                left.iter().any(|m| m.n == 5),
                "{request}: the newest good one"
            );
            if !store.was_cut() {
                assert_eq!(answer["status"], "ok", "{request}");
                assert!(steps > 1, "{request} has no step");
                break;
            }
            for view in [store.seen.snapshot(), store.disk()] {
                let store = FakeStore::on(&view);
                let answer = ask(&store, &app, &request, NOON + 5 * DAY);
                let status = answer["status"].as_str().expect("status");
                assert!(["ok", "not-found"].contains(&status), "{request}: {status}");
                store.safe_versions();
                for (path, node) in store.seen.nodes() {
                    let folder = path.starts_with("versions/") && path.matches('/').count() == 1;
                    let manifest = store.seen.kind(&format!("{path}/manifest.json"));
                    assert!(
                        !folder || node != Node::Folder || manifest.expect("kind").is_some(),
                        "{request} cut after {steps}: {path} is left"
                    );
                }
            }
        }
    }
}

type Change = fn(&FakeFiles);

/// What an app may do to its folder between the first look at it and the second.
fn changes() -> Vec<(&'static str, Change)> {
    vec![
        ("written", |app| {
            app.file("data/a", b"other");
        }),
        ("written, same size", |app| {
            app.file("data/a", b"ONE");
        }),
        ("a new file", |app| {
            app.file("data/new", b"new");
        }),
        ("a file gone", |app| app.take_away("data/b")),
        ("a link in its place", |app| {
            app.link("data/b");
        }),
        ("a folder in its place", |app| {
            app.take_away("data/b");
            app.folder("data/b");
        }),
        ("a FIFO in its place", |app| app.put("data/b", Node::Fifo)),
        ("its folder a link", |app| {
            app.take_away("data/deep");
            app.link("data/deep");
        }),
        ("moved", |app| {
            app.take_away("data/b");
            app.file("data/c", b"two");
        }),
    ]
}

fn small_block() -> FakeFiles {
    let app = FakeFiles::new();
    app.file("data/a", b"one")
        .file("data/b", b"two")
        .file("data/deep/file", b"three");
    app
}

#[test]
fn a_change_after_any_copy_is_seen_and_read_once_more() {
    for (what, change) in changes() {
        for at in 1..=3 {
            let app = small_block();
            let its = app.clone();
            let store = FakeStore::new().after_copy(move |copies| {
                if copies == at {
                    change(&its);
                }
            });
            let answer = ask(&store, &app, &played(), NOON);
            assert_eq!(made(&answer), ["ok"], "{what} after copy {at}");
            // The version is what the app has now, all of one moment.
            let versions = store.safe_versions();
            let mut now = BTreeMap::new();
            for (path, node) in app.nodes() {
                if let Node::File(file) = node {
                    now.insert(path, ruya_play_format::sha256_hex(&file.bytes));
                }
            }
            let kept = versions[0].files.iter();
            let kept = kept.map(|f| (format!("data/{}", f.path), f.sha256.clone()));
            assert_eq!(
                kept.collect::<BTreeMap<_, _>>(),
                now,
                "{what} after copy {at}"
            );
        }
    }
}

#[test]
fn a_folder_that_changes_twice_gives_no_version() {
    for (what, change) in changes() {
        let app = small_block();
        let its = app.clone();
        let store = FakeStore::new().after_copy(move |copies| {
            its.file("data/a", format!("write {copies}").as_bytes());
            change(&its);
        });
        let answer = ask(&store, &app, &played(), NOON);
        assert_eq!(made(&answer), ["changed"], "{what}");
        assert_eq!(answer["made"][0].get("version"), None);
        assert_eq!(answer["versions"], json!([]));
        let left: Vec<String> = store.seen.nodes().into_keys().collect();
        assert_eq!(left, ["versions"], "{what}");
    }
}

#[test]
fn a_save_written_during_the_copy_is_the_one_kept() {
    let app = one_save();
    let its = app.clone();
    let store = FakeStore::new().after_copy(move |copies| {
        if copies == 2 {
            save(&its, "save", "main", "slot1", 3, "three");
            its.take_away("data/saves/main/slot1/data-1");
        }
    });
    let answer = ask(&store, &app, &played(), NOON);
    assert_eq!(made(&answer), ["ok"]);
    assert_eq!(answer["versions"][0]["slots"][0]["title"], "Part 3");
}

#[test]
fn a_damaged_save_gives_the_one_before_and_never_another_slot_harm() {
    let app = one_save();
    app.file("data/saves/main/slot1/data-2", b"TWO");
    save(&app, "save", "main", "slot2", 1, "whole");
    save(&app, "save", "main", "slot3", 1, "gone");
    app.file("data/saves/main/slot3/data-1", b"GONE");
    app.file("data/saves/main/slot4/slot.json", b"{");
    app.file("data/saves/main/slot5/slot.json", br#"{"format":2}"#);
    let store = FakeStore::new();
    let answer = ask(&store, &app, &played(), NOON);
    assert_eq!(made(&answer), ["ok"]);
    let line = &answer["versions"][0];
    let slots = line["slots"].as_array().expect("slots");
    let titles: Vec<_> = slots.iter().map(|s| (&s["slot"], &s["title"])).collect();
    let part_1 = json!("Part 1");
    assert_eq!(
        titles,
        [(&json!("slot1"), &part_1), (&json!("slot2"), &part_1)]
    );
    assert_eq!(line["slots_left_out"], 3);
    let mut names = files(&store, &line["version"]);
    names.retain(|name| name.contains("/data-"));
    assert_eq!(
        names,
        [
            "data/saves/main/slot1/data-1",
            "data/saves/main/slot2/data-1"
        ]
    );
    store.safe_versions();
    // It is not made again and again.
    assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["unchanged"]);
    // Data of another size, as a cut disk leaves it, is not even copied.
    let app = one_save();
    app.big_file("data/saves/main/slot1/data-2", b"tw", 90 * GIB);
    let answer = ask(&FakeStore::new(), &app, &played(), NOON);
    assert_eq!(answer["versions"][0]["slots"][0]["title"], "Part 1");

    for json in [&b"{"[..], br#"{"format":2}"#] {
        let app = FakeFiles::new();
        app.file("data/saves/main/slot1/slot.json", json);
        let answer = ask(&FakeStore::new(), &app, &played(), NOON);
        assert_eq!(made(&answer), ["damaged"]);
    }
    let app = FakeFiles::new();
    save(&app, "save", "main", "slot1", 1, "one");
    app.file("data/saves/main/slot1/data-1", b"ONE");
    let store = FakeStore::new();
    assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["damaged"]);
    assert_eq!(store.seen.nodes().len(), 1, "only `versions`");
}

#[test]
fn a_block_above_the_limits_gets_none_and_says_so() {
    let app = FakeFiles::new();
    app.big_file("data/a", b"a", GIB / 2);
    app.big_file("data/b", b"b", GIB / 2);
    assert_eq!(made(&ask(&FakeStore::new(), &app, &played(), NOON)), ["ok"]);
    app.file("data/c", b"c");
    let store = FakeStore::new();
    assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["too-large"]);
    assert_eq!(store.copies(), 0);

    let app = FakeFiles::new();
    for i in 0..20_000 {
        app.file(&format!("data/d/{i}"), b"");
    }
    let store = FakeStore::new();
    assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["too-large"]);
    let app = FakeFiles::new();
    app.file(&format!("data/{}f", "d/".repeat(40)), b"deep");
    assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["too-large"]);
}

#[test]
fn states_go_with_the_saves_up_to_256_mib() {
    let big = |kind: &str, size: u64| {
        let app = one_save();
        save(&app, kind, "main", "big", 1, "big");
        let slot = format!("data/{kind}s/main/big/slot.json");
        let json = String::from_utf8(app.read(&slot, 1 << 20).expect("json")).expect("text");
        let json = json.replace(r#""size":3"#, &format!(r#""size":{size}"#));
        app.file(&slot, json.as_bytes());
        app.big_file(&format!("data/{kind}s/main/big/data-1"), b"big", size);
        ask(&FakeStore::new(), &app, &played(), NOON)["versions"][0].take()
    };
    let small = big("state", 255 << 20);
    assert_eq!(
        (
            &small["states_left_out"],
            small["slots"].as_array().map(Vec::len)
        ),
        (&json!(false), Some(2))
    );
    let large = big("state", 256 << 20);
    assert_eq!(
        (
            &large["states_left_out"],
            large["slots"].as_array().map(Vec::len)
        ),
        (&json!(true), Some(1))
    );
    assert_eq!(large["slots_left_out"], 0);
    assert_eq!(
        big("save", 256 << 20)["slots"].as_array().map(Vec::len),
        Some(2)
    );
}

#[test]
fn a_limit_stops_automatic_versions_and_never_the_players_own() {
    let app = one_save();
    let kept = version(r#""reason":"kept","game":"main""#);
    let others = |bytes: u64| {
        format!(r#"{{"verb":"version","app":"{APP}","reason":"played","others":{bytes}}}"#)
    };
    // 10 GiB, or 5 % of a small disk; 2 GiB free.
    let full = [
        (1_000 * GIB, 500 * GIB, 10 * GIB),
        (100 * GIB, 50 * GIB, 5 * GIB),
        (1_000 * GIB, 2 * GIB - 1, 0),
    ];
    for (size, free, bytes) in full {
        let store = FakeStore::new().with_space(size, free);
        assert_eq!(made(&ask(&store, &app, &others(bytes), NOON)), ["no-space"]);
        assert_eq!(store.copies(), 0);
        assert_eq!(made(&ask(&store, &app, &kept, NOON)), ["ok"]);
    }
    let store = FakeStore::new().with_space(100 * GIB, 50 * GIB);
    assert_eq!(made(&ask(&store, &app, &others(4 * GIB), NOON)), ["ok"]);
    // A disk that fills during the copy: nothing of it stays.
    let store = FakeStore::new().copies_fail(ErrorKind::StorageFull);
    assert_eq!(made(&ask(&store, &app, &kept, NOON)), ["no-space"]);
    assert_eq!(files(&store, &json!("")), Vec::<String>::new());
    let store = FakeStore::new().copies_fail(ErrorKind::PermissionDenied);
    assert_eq!(made(&ask(&store, &app, &kept, NOON)), ["failed"]);
}

#[test]
fn trim_clears_only_what_is_missing() {
    let app = one_save();
    let store = FakeStore::new();
    for day in 0..5 {
        save(&app, "save", "main", "slot1", 3 + day, "123");
        ask(&store, &app, &played(), NOON + day as i64 * DAY);
    }
    let bytes = ask(&store, &app, &played(), NOON)["versions"][0]["bytes"].as_u64();
    let bytes = bytes.expect("bytes");
    let trim = |others: u64| format!(r#"{{"verb":"trim","app":"{APP}","others":{others}}}"#);
    let cleared = |others: u64| {
        let answer = ask(&store, &app, &trim(others), NOON + 4 * DAY);
        answer["cleared"].as_array().map(Vec::len).expect("cleared")
    };
    assert_eq!(cleared(10 * GIB - 5 * bytes), 0);
    assert_eq!(cleared(10 * GIB - 5 * bytes + 1), 1);
    assert_eq!(cleared(10 * GIB), 3, "the newest good one stays");
    assert_eq!(cleared(0), 0);
}

#[test]
fn the_count_is_applied_after_each_version() {
    let app = one_save();
    let store = FakeStore::new();
    let mut last = Value::Null;
    for n in 3..12 {
        save(&app, "save", "main", "slot1", n, "tonight");
        last = ask(&store, &app, &played(), NOON + n as i64);
    }
    assert_eq!(last["versions"].as_array().map(Vec::len), Some(5));
    assert_eq!(last["cleared"].as_array().map(Vec::len), Some(1));
    let numbers: Vec<u64> = store.safe_versions().iter().map(|m| m.n).collect();
    assert_eq!(numbers, [5, 6, 7, 8, 9], "a number is not given twice");
}

#[test]
fn the_player_keeps_ten_and_can_undo() {
    let app = one_save();
    let store = FakeStore::new();
    let kept = version(r#""reason":"kept","game":"main""#);
    ask(&store, &app, &played(), NOON);
    // The present data has a version already: that one is kept.
    let answer = ask(&store, &app, &kept, NOON);
    assert_eq!(made(&answer), ["ok"]);
    let versions = answer["versions"].as_array().expect("versions");
    assert_eq!((versions.len(), &versions[0]["kept"]), (1, &json!(true)));
    assert_eq!(made(&ask(&store, &app, &kept, NOON)), ["unchanged"]);
    for n in 3..12 {
        save(&app, "save", "main", "slot1", n, "again");
        assert_eq!(made(&ask(&store, &app, &kept, NOON)), ["ok"]);
    }
    save(&app, "save", "main", "slot1", 12, "too many");
    assert_eq!(made(&ask(&store, &app, &kept, NOON)), ["kept-full"]);
    let answer = ask(&store, &app, &played(), NOON);
    let newest = answer["made"][0]["version"]
        .as_str()
        .expect("id")
        .to_owned();
    let set = |id: &str, kept: bool| {
        let request =
            format!(r#"{{"verb":"set-kept","app":"{APP}","version":"{id}","kept":{kept}}}"#);
        ask(&store, &app, &request, NOON)
    };
    assert_eq!(set(&newest, true)["status"], "kept-full");
    let oldest = answer["versions"][10]["version"].as_str().expect("id");
    let answer = set(oldest, false);
    assert_eq!(answer["status"], "ok");
    assert_eq!(
        answer["versions"].as_array().map(Vec::len),
        Some(11),
        "nothing is cleared"
    );
    assert_eq!(set(&newest, true)["status"], "ok");
    assert_eq!(set(&newest, true)["status"], "ok", "kept already");
    assert_eq!(set(oldest, true)["status"], "kept-full");
    assert_eq!(set(&"f".repeat(32), true)["status"], "not-found");
    // The other games have their own ten.
    save(&app, "save", "other", "slot1", 1, "other");
    let other = version(r#""reason":"kept","game":"other""#);
    assert_eq!(made(&ask(&store, &app, &other, NOON)), ["ok"]);
}

#[test]
fn only_the_games_that_changed_get_a_version() {
    let app = one_save();
    save(&app, "save", "other", "slot1", 1, "other");
    let store = FakeStore::new();
    assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["ok", "ok"]);
    let numbers: Vec<u64> = store.safe_versions().iter().map(|m| m.n).collect();
    assert_eq!(numbers, [1, 2]);
    save(&app, "save", "other", "slot1", 2, "more");
    let answer = ask(&store, &app, &version(r#""reason":"crashed""#), NOON);
    assert_eq!(made(&answer), ["unchanged", "ok"]);
    assert_eq!(answer["versions"][0]["reason"], "crashed");
    let one = version(r#""reason":"played","game":"main""#);
    assert_eq!(made(&ask(&store, &app, &one, NOON)), ["unchanged"]);
    let none = version(r#""reason":"played","game":"nobody""#);
    assert_eq!(ask(&store, &app, &none, NOON)["status"], "empty");
    // What the player deleted is no copy of what the game has.
    let mut deleted = store.safe_versions().remove(2);
    assert_eq!(deleted.reason, Reason::Crashed);
    deleted.reason = Reason::Deleted;
    let id = answer["versions"][0]["version"].as_str().expect("id");
    let bytes = deleted.encode().expect("small");
    store
        .seen
        .file(&format!("versions/{id}/manifest.json"), &bytes);
    assert_eq!(
        made(&ask(&store, &app, &played(), NOON)),
        ["unchanged", "ok"]
    );
}

#[test]
fn the_other_verbs_need_no_folder_of_the_app() {
    let store = FakeStore::new();
    ask(&store, &one_save(), &played(), NOON);
    let gone = FakeFiles::new();
    let versions = ask(
        &store,
        &gone,
        &format!(r#"{{"verb":"trim","app":"{APP}","others":0}}"#),
        NOON,
    );
    let id = versions["versions"][0]["version"].as_str().expect("id");
    for (verb, status) in [
        (r#""set-kept","kept":true"#, "ok"),
        (r#""set-kept","kept":false"#, "ok"),
        (r#""delete-version""#, "ok"),
        (r#""delete-version""#, "not-found"),
        (r#""set-kept","kept":true"#, "not-found"),
    ] {
        let request = format!(r#"{{"app":"{APP}","version":"{id}","verb":{verb}}}"#);
        assert_eq!(
            ask(&store, &gone, &request, NOON)["status"],
            status,
            "{verb}"
        );
    }
    assert_eq!(store.seen.nodes().len(), 1, "only `versions`");
}

#[test]
fn nothing_is_written_while_a_journal_is_there() {
    let app = one_save();
    let files = FakeFiles::new();
    for journal in [Node::Link, Node::Folder, Node::Fifo] {
        files.put("journal.json", journal);
        let store = FakeStore::on(&files);
        let id = "a".repeat(32);
        for request in [
            played(),
            format!(r#"{{"verb":"trim","app":"{APP}","others":0}}"#),
            format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{id}"}}"#),
        ] {
            assert_eq!(ask(&store, &app, &request, NOON)["status"], "interrupted");
        }
        assert_eq!(store.seen.nodes(), files.nodes());
    }
}

#[test]
fn a_store_that_was_changed_from_outside_harms_nothing() {
    let app = one_save();
    let store = FakeStore::new();
    ask(&store, &app, &played(), NOON);
    let good = store.seen.snapshot();
    let folder = |c: &str| format!("versions/{}", c.repeat(32));
    // A link with a version's name, a version whose manifest is a link, one that is no JSON, and one of a console
    // to come; a folder with a name of its own is not the agent's.
    good.link(&folder("a"));
    good.link(&format!("{}/manifest.json", folder("b")));
    good.file(&format!("{}/manifest.json", folder("c")), b"{");
    let newer = br#"{"format":2,"n":9,"time":5,"bytes":7,"game":"main","files":{}}"#;
    good.file(&format!("{}/manifest.json", folder("d")), newer);
    good.file("versions/mine/file", b"mine");
    let store = FakeStore::on(&good);
    save(&app, "save", "main", "slot1", 3, "three");
    let answer = ask(&store, &app, &played(), NOON);
    assert_eq!(made(&answer), ["ok"]);
    let versions = answer["versions"].as_array().expect("versions");
    let told: Vec<_> = versions
        .iter()
        .map(|v| (v["damaged"] == true, v["newer"] == true))
        .collect();
    let (sound, damaged, newer) = ((false, false), (true, false), (false, true));
    assert_eq!(told, [sound, newer, sound, damaged, damaged]);
    let delete = |c: &str| {
        let id = c.repeat(32);
        let request = format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{id}"}}"#);
        ask(&store, &app, &request, NOON)["status"].clone()
    };
    let keep = format!(
        r#"{{"verb":"set-kept","app":"{APP}","version":"{}","kept":true}}"#,
        "d".repeat(32)
    );
    assert_eq!(ask(&store, &app, &keep, NOON)["status"], "unsupported");
    assert_eq!(delete("a"), "not-found");
    assert!(store.seen.nodes().contains_key(&folder("a")));
    for c in ["b", "c", "d"] {
        assert_eq!(delete(c), "ok", "{c}");
    }
    assert!(store.seen.nodes().contains_key("versions/mine/file"));

    // The folder of the versions is a link: nothing is made, read or removed behind it.
    let files = FakeFiles::new();
    files.link("versions");
    let store = FakeStore::on(&files);
    assert_eq!(ask(&store, &app, &played(), NOON)["status"], "failed");
    assert_eq!(store.seen.nodes(), files.nodes());
}

#[derive(Default)]
struct Folders {
    folders: BTreeMap<String, FakeFiles>,
    broken: bool,
}

impl Folders {
    fn with(mut self, id: &str, files: &FakeFiles) -> Folders {
        self.folders.insert(id.to_owned(), files.clone());
        self
    }
}

impl Apps for Folders {
    type Folder = FakeFiles;

    fn names(&self) -> io::Result<(Vec<String>, bool)> {
        if self.broken {
            return Err(io::Error::other("a link"));
        }
        Ok((self.folders.keys().cloned().collect(), true))
    }

    fn open(&self, app: &str) -> io::Result<Option<FakeFiles>> {
        Ok(self.folders.get(app).cloned())
    }
}

fn listed(apps: &Folders, stores: &Folders) -> Vec<Value> {
    let mut lines = Vec::new();
    let mut out = |line: &str| {
        lines.push(serde_json::from_str(line).expect("JSON"));
        Ok(())
    };
    list(apps, stores, &|| Duration::ZERO, &mut out).expect("an answer");
    lines
}

#[test]
fn a_list_tells_each_app_its_games_slots_and_versions() {
    let app = one_save();
    app.file("data/saves/main/slot1/picture-2.png", b"png");
    app.file("data/saves/main/broken/slot.json", b"{");
    app.file("data/saves/main/later/slot.json", br#"{"format":2}"#);
    app.folder("data/saves/main/empty");
    app.link("data/saves/main/link");
    app.file("data/saves/Not A Game/slot1/slot.json", b"{}");
    let store = FakeStore::new();
    ask(&store, &app, &played(), NOON);
    let block = FakeFiles::new();
    block.file("config/a\nb", b"x");
    let gone = store.seen.snapshot();
    let journal = FakeFiles::new();
    journal.link("journal.json");
    let apps = Folders::default()
        .with(APP, &app)
        .with("org.example.Block", &block)
        .with("org.example.Empty", &FakeFiles::new())
        .with("no-app-id", &app);
    let stores = Folders::default()
        .with(APP, &store.seen)
        .with("org.example.Torn", &journal);
    let lines = listed(&apps, &stores);
    let names: Vec<_> = lines.iter().map(|l| l["app"].as_str()).collect();
    let block_id = Some("org.example.Block");
    assert_eq!(names, [block_id, Some(APP), Some("org.example.Torn"), None]);
    assert_eq!(lines[3], json!({"end": true, "apps": 3, "left_out": false}));
    assert_eq!(lines[2]["journal"], true);
    assert_eq!(lines[0]["games"][0].get("game"), None);
    assert_eq!(lines[0]["games"][0]["changed"], true);
    let game = &lines[1]["games"][0];
    assert_eq!(
        (&game["game"], &game["system"]),
        (&json!("main"), &json!("snes"))
    );
    let slots = game["slots"].as_array().expect("slots");
    let told: Vec<_> = slots
        .iter()
        .map(|s| s["slot"].as_str().expect("slot"))
        .collect();
    assert_eq!(told, ["broken", "later", "slot1"]);
    assert_eq!(
        slots[0],
        json!({"kind": "save", "slot": "broken", "damaged": true})
    );
    assert_eq!(
        slots[1],
        json!({"kind": "save", "slot": "later", "newer": true})
    );
    assert_eq!(
        (&slots[2]["title"], &slots[2]["picture"]),
        (&json!("Part 2"), &Value::Null)
    );
    // The version holds this already; after one more write it does not.
    assert_eq!(game["changed"], false);
    save(&app, "save", "main", "slot1", 3, "three");
    assert_eq!(listed(&apps, &stores)[1]["games"][0]["changed"], true);
    // The app is gone, its versions are not.
    let stores = Folders::default().with(APP, &gone);
    let lines = listed(&Folders::default(), &stores);
    assert_eq!((lines.len(), &lines[0]["games"]), (2, &json!([])));
    assert_eq!(lines[0]["versions"].as_array().map(Vec::len), Some(1));
}

#[test]
fn a_list_works_without_any_folder() {
    let lines = listed(&Folders::default(), &Folders::default());
    assert_eq!(lines, [json!({"end": true, "apps": 0, "left_out": false})]);
    let broken = Folders {
        broken: true,
        ..Folders::default()
    };
    let lines = listed(&Folders::default().with(APP, &one_save()), &broken);
    assert_eq!((lines.len(), &lines[1]["left_out"]), (2, &json!(true)));
}

/// Each limit of §3.3, and an app at all of them beside one with a save: nothing of it is missing.
#[test]
fn an_app_at_its_limits_leaves_the_others_whole() {
    let flags = |app: &FakeFiles| {
        let apps = Folders::default()
            .with("org.a.Greedy", app)
            .with(APP, &one_save());
        let lines = listed(&apps, &Folders::default());
        assert_eq!(lines.len(), 3);
        assert_eq!(lines[1]["app"], APP);
        let game = &lines[1]["games"][0];
        assert_eq!(game["slots"].as_array().map(Vec::len), Some(1));
        let mut none = lines[1]["left_out"].as_object().expect("flags").values();
        assert!(none.all(|flag| *flag == false));
        lines[0].clone()
    };
    let greedy = FakeFiles::new();
    for game in 0..=200 {
        save(&greedy, "save", &format!("g{game}"), "slot", 1, "x");
    }
    let line = flags(&greedy);
    assert_eq!(line["games"].as_array().map(Vec::len), Some(200));
    assert_eq!(
        (&line["left_out"]["games"], &line["left_out"]["slots"]),
        (&json!(true), &json!(false))
    );

    let greedy = FakeFiles::new();
    for slot in 0..=1_000 {
        save(&greedy, "state", "main", &format!("s{slot}"), 1, "x");
    }
    let line = flags(&greedy);
    let slots = line["games"][0]["slots"].as_array().map(Vec::len);
    assert_eq!(
        (slots, &line["left_out"]["slots"]),
        (Some(1_000), &json!(true))
    );
    // A second game that does not fit beside the first is left out whole.
    let greedy = FakeFiles::new();
    for slot in 0..600 {
        save(&greedy, "save", "a", &format!("s{slot}"), 1, "x");
        save(&greedy, "save", "b", &format!("s{slot}"), 1, "x");
    }
    let line = flags(&greedy);
    assert_eq!(line["games"].as_array().map(Vec::len), Some(1));
    assert_eq!(
        line["games"][0]["slots"].as_array().map(Vec::len),
        Some(600)
    );
    assert_eq!(line["left_out"]["slots"], true);

    let greedy = FakeFiles::new();
    for file in 0..=20_000 {
        greedy.file(&format!("data/f{file}"), b"x");
    }
    let line = flags(&greedy);
    assert_eq!(line["left_out"]["files"], true);
    assert_eq!(line["games"][0]["too_large"], true);
}

/// Makes the newest version of `store` the player's delete of all, as RUY-2210 will write it.
fn as_deleted(store: &FakeStore, answer: &Value, time: Option<i64>) -> String {
    let id = answer["versions"][0]["version"].as_str().expect("id");
    let mut manifest = manifest(store, id);
    (manifest.reason, manifest.all, manifest.time) = (Reason::Deleted, true, time);
    let bytes = manifest.encode().expect("small");
    store
        .seen
        .file(&format!("versions/{id}/manifest.json"), &bytes);
    id.to_owned()
}

fn manifest(store: &FakeStore, id: &str) -> Manifest {
    let path = format!("versions/{id}/manifest.json");
    let bytes = store.seen.read(&path, 1 << 20).expect("a manifest");
    let Found::Version(manifest) = parse(&bytes, APP) else {
        panic!("{id} is damaged");
    };
    *manifest
}

/// Both of the only copies of a game: one played, and what the player deleted. Each case is the time the
/// delete was given, and the clock of the runs after it.
#[test]
fn a_wrong_clock_never_clears_what_the_player_deleted() {
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","others":0}}"#);
    let count = |answer: &Value| answer["versions"].as_array().map(Vec::len);
    // No time (a clock not trusted), 1970, a time before the game was played, one to come.
    for given in [None, Some(5), Some(NOON - 1), Some(NOON + 900 * DAY)] {
        let app = one_save();
        let store = FakeStore::new();
        ask(&store, &app, &played(), NOON);
        save(&app, "save", "main", "slot1", 3, "three");
        let answer = ask(&store, &app, &played(), NOON);
        let id = as_deleted(&store, &answer, given);
        for clock in [NOON + 4_000 * DAY, 0, NOON] {
            let answer = ask_by(&store, &app, &trim, clock, false);
            assert_eq!((count(&answer), &answer["cleared"]), (Some(2), &json!([])));
            assert_eq!(manifest(&store, &id).time, given, "{given:?}");
        }
        // The first right clock starts the 30 days.
        let answer = ask(&store, &app, &trim, NOON + 60 * DAY);
        assert_eq!(count(&answer), Some(2), "{given:?}");
        assert_eq!(answer["versions"][0]["time"], json!(NOON + 60 * DAY));
        for (day, left) in [(89, 2), (90, 0)] {
            let answer = ask(&store, &app, &trim, NOON + day * DAY);
            assert_eq!(count(&answer), Some(left), "{given:?} on day {day}");
        }
    }
}

#[test]
fn a_run_with_a_wrong_clock_still_lists_and_keeps() {
    let app = one_save();
    let store = FakeStore::new();
    for n in 3..11 {
        save(&app, "save", "main", "slot1", n, "tonight");
        let answer = ask_by(&store, &app, &played(), 100 * n as i64, false);
        assert_eq!(
            (made(&answer), &answer["cleared"]),
            (vec!["ok"], &json!([]))
        );
        assert_eq!(answer["versions"][0]["time"], json!(100 * n));
    }
    // With the time comes the count.
    let answer = ask(&store, &app, &played(), NOON);
    assert_eq!(answer["cleared"].as_array().map(Vec::len), Some(3));
}

/// slot1 is damaged and the player goes on with slot2: the version with the whole slot1 stays.
#[test]
fn the_only_whole_copy_of_a_slot_stays() {
    for before in [false, true] {
        let app = FakeFiles::new();
        if before {
            save(&app, "save", "main", "slot1", 1, "one");
        }
        save(&app, "save", "main", "slot1", 2, "two");
        save(&app, "save", "main", "slot2", 1, "other");
        let store = FakeStore::new();
        ask(&store, &app, &played(), NOON);
        app.file("data/saves/main/slot1/data-2", b"TWO");
        let mut last = Value::Null;
        for day in 1..9 {
            let data = format!("day {day}");
            save(&app, "save", "main", "slot2", 1 + day, &data);
            last = ask(&store, &app, &played(), NOON + day as i64 * DAY);
        }
        let versions = last["versions"].as_array().expect("versions");
        assert_eq!(versions.len(), 6, "{last}");
        let slot = &versions[5]["slots"][0];
        assert_eq!(
            (&slot["slot"], &slot["title"]),
            (&json!("slot1"), &json!("Part 2"))
        );
        assert_eq!(versions[0]["slots_left_out"], usize::from(!before));
        let taken = &versions[0]["slots"][0]["previous"];
        assert_eq!(taken, &if before { json!(true) } else { Value::Null });
        // Whole again, the old one is one of many.
        save(&app, "save", "main", "slot1", 3, "three");
        let last = ask(&store, &app, &played(), NOON + 9 * DAY);
        assert_eq!(last["versions"].as_array().map(Vec::len), Some(5));
    }
}

#[test]
fn a_version_says_what_the_limits_left_out() {
    let app = FakeFiles::new();
    for slot in 0..1_003 {
        save(&app, "save", "main", &format!("s{slot:04}"), 1, "x");
    }
    app.folder("data/saves/main/s9999");
    let store = FakeStore::new();
    let answer = ask(&store, &app, &played(), NOON);
    assert_eq!(made(&answer), ["ok"]);
    assert_eq!(answer["left_out"]["slots"], true);
    assert_eq!(answer["versions"][0]["slots_left_out"], 3);
    let id = answer["versions"][0]["version"].as_str().expect("id");
    let names = manifest(&store, id).slots_left_out;
    let names: Vec<_> = names.iter().map(|s| s.slot.as_str()).collect();
    assert_eq!(names, ["s1000", "s1001", "s1002"]);

    let app = FakeFiles::new();
    for game in 0..=200 {
        save(&app, "save", &format!("g{game}"), "slot", 1, "x");
    }
    let answer = ask(&FakeStore::new(), &app, &played(), NOON);
    assert_eq!(
        (made(&answer).len(), &answer["left_out"]["games"]),
        (200, &json!(true))
    );
    let one = version(r#""reason":"played","game":"g0""#);
    let answer = ask(&FakeStore::new(), &app, &one, NOON);
    assert_eq!(answer["left_out"]["games"], false);
}

/// A game that saves by rename has a file that is there for a moment only.
#[test]
fn a_file_that_goes_while_the_block_is_looked_at_is_a_change() {
    for (listed, goes) in [
        ("data", "data/new.tmp"),
        ("data", "data/deep"),
        ("data/deep", "data/deep/new.tmp"),
        ("data/deep/b", "data/deep/a"),
    ] {
        let app = small_block();
        app.file("data/new.tmp", b"half")
            .file("data/deep/new.tmp", b"half")
            .file("data/deep/a/file", b"a")
            .file("data/deep/b/file", b"b");
        app.take_away_after_list(listed, goes);
        let store = FakeStore::new();
        let answer = ask(&store, &app, &played(), NOON);
        assert_eq!(made(&answer), ["ok"], "{goes}");
        assert_eq!(answer["left_out"]["files"], false, "{goes}");
        let versions = store.safe_versions();
        let gone = goes.trim_start_matches("data/");
        let mut paths = versions[0].files.iter().map(|f| f.path.as_str());
        assert!(!paths.any(|path| path.starts_with(gone)), "{goes}");
    }
    // It does not hide that a part of the same folder is out of reach.
    let app = small_block();
    app.file("data/deep/new.tmp", b"half")
        .file(&format!("data/deep/{}f", "d/".repeat(40)), b"far down");
    app.take_away_after_list("data/deep", "data/deep/new.tmp");
    let answer = ask(&FakeStore::new(), &app, &played(), NOON);
    assert_eq!(made(&answer), ["too-large"]);
}

/// The manifest is there and its write failed all the same: it goes before the files it names.
#[test]
fn a_manifest_that_failed_late_leaves_no_half_version() {
    let app = one_save();
    for steps in 0.. {
        let store = FakeStore::new().writes_fail_late().cut_after(steps);
        let answer = ask(&store, &app, &played(), NOON);
        store.safe_versions();
        if !store.was_cut() {
            assert_eq!(made(&answer), ["failed"]);
            assert_eq!(answer["versions"], json!([]));
            break;
        }
    }
}

#[test]
fn a_failed_run_says_which_versions_there_are() {
    let app = one_save();
    let filled = FakeStore::new();
    let answer = ask(&filled, &app, &played(), NOON);
    let id = answer["versions"][0]["version"].as_str().expect("id");
    let delete = format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{id}"}}"#);
    let store = FakeStore::on(&filled.seen).cut_after(0);
    let answer = ask(&store, &app, &delete, NOON);
    assert_eq!(answer["status"], "failed");
    assert_eq!(answer["versions"][0]["version"], id);
    // So does one that is refused for a journal.
    filled.seen.link("journal.json");
    let answer = ask(&filled, &app, &delete, NOON);
    assert_eq!(answer["status"], "interrupted");
    assert_eq!(answer["versions"][0]["version"], id);
}

#[test]
fn a_store_that_is_not_read_whole_takes_a_delete_only() {
    let files = FakeFiles::new();
    for n in 0..=5_000 {
        files.file(&format!("versions/{n:032x}/manifest.json"), b"{");
    }
    let store = FakeStore::on(&files);
    let id = "0".repeat(32);
    for request in [
        played(),
        format!(r#"{{"verb":"trim","app":"{APP}","others":0}}"#),
        format!(r#"{{"verb":"set-kept","app":"{APP}","version":"{id}","kept":true}}"#),
    ] {
        let answer = ask(&store, &one_save(), &request, NOON);
        assert_eq!(answer["status"], "too-many", "{request}");
        assert_eq!(answer["left_out"]["versions"], true);
        assert_eq!(answer["versions"].as_array().map(Vec::len), Some(5_000));
    }
    assert_eq!(store.seen.nodes(), files.nodes());
    // One that was read, the one that was not, and one that is not there.
    let delete = |n: u64| {
        let request = format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{n:032x}"}}"#);
        ask(&store, &one_save(), &request, NOON)
    };
    let answer = delete(5_000);
    assert_eq!(answer["status"], "ok");
    assert_eq!(answer["left_out"]["versions"], true);
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","others":0}}"#);
    assert_eq!(
        ask(&store, &one_save(), &trim, NOON)["status"],
        "ok",
        "a way out"
    );
    let answer = delete(0);
    assert_eq!(answer["status"], "ok");
    assert_eq!(answer["left_out"]["versions"], false);
    assert_eq!(answer["versions"].as_array().map(Vec::len), Some(4_999));
    assert_eq!(delete(0)["status"], "not-found");
}

/// Ways in which a folder can be there and not be read.
type Hide = fn(&FakeFiles, &str);
const HIDDEN: [(&str, Hide); 3] = [
    ("closed", |app, path| app.close(path)),
    ("an I/O error", |app, path| app.break_at(path)),
    ("a link", |app, path| {
        app.take_away(path);
        app.link(path);
    }),
];

/// The saves of a game cannot be read while its states go on: that is no word of the player's.
#[test]
fn a_game_with_a_folder_that_cannot_be_read_gets_no_version() {
    for (how, hide) in HIDDEN {
        for (hidden, goes_on) in [("saves", "state"), ("states", "save")] {
            for path in [format!("data/{hidden}/main"), format!("data/{hidden}")] {
                let app = FakeFiles::new();
                for kind in ["save", "state"] {
                    save(&app, kind, "main", "slot1", 1, kind);
                }
                save(&app, goes_on, "other", "slot1", 1, "other");
                let store = FakeStore::new();
                let first = ask(&store, &app, &played(), NOON);
                assert_eq!(made(&first), ["ok", "ok"]);
                hide(&app, &path);
                for day in 1..9 {
                    save(&app, goes_on, "main", "slot1", 1 + day, "more");
                    let main = version(r#""reason":"played","game":"main""#);
                    let answer = ask(&store, &app, &main, NOON + day as i64 * DAY);
                    let what = format!("{how}: {path}");
                    assert_eq!(made(&answer), ["unreadable"], "{what}");
                    assert_eq!(answer["left_out"]["unreadable"], true, "{what}");
                    assert_eq!(answer["cleared"], json!([]), "{what}");
                }
                let slots = store.safe_versions()[0].slots.len();
                assert_eq!(slots, 2, "{how}: {path}");
                // The list says it too, and only of this game when the folder is its own.
                let lines = listed(&Folders::default().with(APP, &app), &Folders::default());
                let games = lines[0]["games"].as_array().expect("games");
                let told: Vec<_> = games.iter().map(|g| &g["unreadable"]).collect();
                let other = json!(path == format!("data/{hidden}"));
                assert_eq!(told, [&json!(true), &other], "{how}: {path}");
            }
        }
    }
}

#[test]
fn a_game_that_is_only_a_folder_nobody_can_read_is_still_told() {
    for (how, hide) in HIDDEN {
        let app = one_save();
        save(&app, "save", "other", "slot1", 1, "other");
        hide(&app, "data/saves/main");
        let answer = ask(&FakeStore::new(), &app, &played(), NOON);
        assert_eq!(answer["left_out"]["unreadable"], how != "a link", "{how}");
        assert_eq!(made(&answer).last(), Some(&"ok"), "{how}: the other game");
        // Without another game nothing says that the app has slots: one block, not known whole.
        let app = one_save();
        app.file("data/settings", b"x");
        hide(&app, "data/saves/main");
        if how != "a link" {
            let answer = ask(&FakeStore::new(), &app, &played(), NOON);
            assert_eq!(made(&answer), ["too-large"], "{how}");
        }
    }
}

/// One slot whose folder or data cannot be read is a damaged slot: named, and its last whole copy stays.
#[test]
fn a_slot_that_cannot_be_read_is_left_out_by_name() {
    for path in ["data/saves/main/slot1", "data/saves/main/slot1/slot.json"] {
        let app = one_save();
        save(&app, "save", "main", "slot2", 1, "other");
        let store = FakeStore::new();
        ask(&store, &app, &played(), NOON);
        app.break_at(path);
        let mut last = Value::Null;
        for day in 1..9 {
            save(&app, "save", "main", "slot2", 1 + day, "more");
            last = ask(&store, &app, &played(), NOON + day as i64 * DAY);
        }
        if path.ends_with("slot1") {
            // Not even its kind is known: the folder of the game is not read whole.
            assert_eq!(made(&last), ["unreadable"]);
        } else {
            assert_eq!(made(&last), ["ok"]);
            assert_eq!(last["versions"][0]["slots_left_out"], 1);
        }
        let held = store.safe_versions();
        assert!(held.iter().any(|m| m.slots.len() == 2), "{path}");
    }
}

#[test]
fn a_game_with_more_entries_than_are_read_gets_no_version() {
    let app = FakeFiles::new();
    save(&app, "save", "main", "slot1", 1, "one");
    for n in 0..20_000 {
        app.file(&format!("data/saves/main/t{n}"), b"");
    }
    // The first slot is seen, this one is not.
    save(&app, "save", "main", "z", 1, "last");
    let answer = ask(&FakeStore::new(), &app, &played(), NOON);
    assert_eq!(made(&answer), ["too-large"]);
    assert_eq!(answer["left_out"]["files"], true);
}

/// A delete that has no time yet, a right clock, and no room to write that time.
#[test]
fn the_player_can_make_room_on_a_full_disk() {
    let app = one_save();
    let filled = FakeStore::new();
    for n in 3..9 {
        save(&app, "save", "main", "slot1", n, "more");
        ask_by(&filled, &app, &played(), NOON, false);
    }
    let answer = ask_by(&filled, &app, &played(), NOON, false);
    let deleted = as_deleted(&filled, &answer, None);
    let oldest = answer["versions"][5]["version"].as_str().expect("id");
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","others":{}}}"#, 400 * GIB);
    let delete =
        |id: &str| format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{id}"}}"#);
    for (request, left) in [(trim, 2), (delete(oldest), 5), (delete(&deleted), 5)] {
        let store = FakeStore::on(&filled.seen)
            .full()
            .with_space(1_000 * GIB, 0);
        let answer = ask(&store, &app, &request, NOON + 90 * DAY);
        assert_eq!(answer["status"], "ok", "{request}");
        let versions = answer["versions"].as_array().expect("versions");
        assert_eq!(versions.len(), left, "{request}");
        if !request.contains(&deleted) {
            assert_eq!(manifest(&store, &deleted).time, None, "{request}");
        }
        // With room again its days start.
        let store = FakeStore::on(&store.seen);
        ask(&store, &app, &played(), NOON + 91 * DAY);
        if !request.contains(&deleted) {
            assert_eq!(manifest(&store, &deleted).time, Some(NOON + 91 * DAY));
        }
    }
}

/// One version the disk does not let go of: the others are cleared in its place.
#[test]
fn a_version_that_cannot_be_removed_ends_nothing() {
    let app = one_save();
    let filled = FakeStore::new();
    let mut answer = Value::Null;
    for n in 3..9 {
        save(&app, "save", "main", "slot1", n, "123");
        answer = ask_by(&filled, &app, &played(), NOON, false);
    }
    let bytes = answer["versions"][0]["bytes"].as_u64().expect("bytes");
    let ids: Vec<&str> = (0..6)
        .map(|at| answer["versions"][at]["version"].as_str().expect("id"))
        .collect();
    let stuck = format!("versions/{}", ids[5]);
    // Room for five of the six: the oldest should go, the next one does.
    let store = FakeStore::on(&filled.seen).stuck_at(&stuck);
    let others = 10 * GIB - 5 * bytes;
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","others":{others}}}"#);
    let answer = ask_by(&store, &app, &trim, NOON, false);
    assert_eq!(
        (&answer["status"], &answer["cleared"]),
        (&json!("ok"), &json!([ids[4]]))
    );
    assert_eq!(answer["versions"].as_array().map(Vec::len), Some(5));
    // What a cut run left there does not end a run either.
    filled.seen.take_away(&format!("{stuck}/manifest.json"));
    let store = FakeStore::on(&filled.seen).stuck_at(&stuck);
    save(&app, "save", "main", "slot1", 9, "new");
    assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["ok"]);
    // Nor does a version that cannot be looked at: it is told as damaged.
    let store = FakeStore::on(&filled.seen);
    store.seen.break_at(&format!("versions/{}", ids[4]));
    let answer = ask(&store, &app, &played(), NOON);
    assert_eq!(made(&answer), ["ok"]);
    let versions = answer["versions"].as_array().expect("versions");
    let broken = versions.iter().find(|v| v["version"] == ids[4]);
    assert_eq!(broken.expect("told")["damaged"], true);
}

/// The disk gives an error in the middle of the versions: what it did not name is still there.
#[test]
fn versions_that_nobody_saw_are_not_pushed_out() {
    let app = one_save();
    let store = FakeStore::new();
    for n in 3..8 {
        save(&app, "save", "main", "slot1", n, "more");
        ask(&store, &app, &played(), NOON);
    }
    let ids: Vec<_> = store.safe_versions().iter().map(|m| m.n).collect();
    assert_eq!(ids, [1, 2, 3, 4, 5]);
    save(&app, "save", "main", "slot1", 8, "new");
    let before = store.seen.nodes();
    let one = "01".repeat(16);
    for after in 0..=5 {
        store.seen.cut_list("versions", after);
        for request in [
            played(),
            format!(r#"{{"verb":"trim","app":"{APP}","others":{}}}"#, 400 * GIB),
            format!(r#"{{"verb":"set-kept","app":"{APP}","version":"{one}","kept":true}}"#),
        ] {
            let answer = ask(&store, &app, &request, NOON);
            assert_eq!(answer["status"], "unreadable", "{after}: {request}");
            assert_eq!(answer["made"], json!([]));
            assert_eq!(answer["left_out"]["versions"], true);
            assert_eq!(answer["left_out"]["unreadable"], true);
            assert_eq!(answer["versions"].as_array().map(Vec::len), Some(after));
        }
        let stores = Folders::default().with(APP, &store.seen);
        let line = &listed(&Folders::default(), &stores)[0];
        assert_eq!(line["left_out"]["versions"], true, "{after}");
        assert_eq!(line["left_out"]["unreadable"], true, "{after}");
    }
    assert_eq!(store.seen.nodes(), before);
    store.seen.cut_list("versions", 0);
    let delete = format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{one}"}}"#);
    let answer = ask(&store, &app, &delete, NOON);
    assert_eq!(answer["status"], "ok");
    assert_eq!(answer["left_out"]["versions"], true);
    store.seen.mend("versions");
    assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["ok"]);
    assert_eq!(store.safe_versions().last().map(|m| m.n), Some(6));
}

/// Manifests that cannot be read for one run, the last `closed` of five; with `bad` one more that never can.
#[test]
fn a_number_is_not_given_twice_when_manifests_come_back() {
    for (closed, bad) in [(1, false), (5, false), (1, true), (5, true)] {
        let app = one_save();
        let store = FakeStore::new();
        if bad {
            store
                .seen
                .file(&format!("versions/{}/manifest.json", "f".repeat(32)), b"{");
        }
        for n in 3..8 {
            save(&app, "save", "main", "slot1", n, "more");
            ask(&store, &app, &played(), NOON);
        }
        let numbers = |store: &FakeStore| {
            let answer = ask(store, &app, &trim(), NOON);
            let versions = answer["versions"].as_array().expect("versions");
            let sound = versions.iter().filter(|v| v["damaged"] != true);
            let ids = sound.map(|v| v["version"].as_str().expect("id").to_owned());
            ids.map(|id| (manifest(store, &id).n, id))
                .collect::<Vec<_>>()
        };
        let there = numbers(&store);
        assert_eq!(there.len(), 5);
        let hidden: Vec<_> = there[..closed]
            .iter()
            .map(|(_, id)| format!("versions/{id}/manifest.json"))
            .collect();
        hidden.iter().for_each(|path| store.seen.close(path));
        save(&app, "save", "main", "slot1", 8, "new");
        let answer = ask(&store, &app, &played(), NOON);
        assert_eq!(made(&answer), ["ok"]);
        assert_eq!(answer["cleared"], json!([]));
        let new = answer["made"][0]["version"].as_str().expect("id");
        let highest = there.get(closed).map_or(0, |(n, _)| *n);
        let gap = NUMBER_GAP * (closed as u64 + u64::from(bad));
        assert_eq!(manifest(&store, new).n, highest + gap, "{closed} {bad}");
        hidden.iter().for_each(|path| store.seen.mend(path));
        // It is the newest, also for the runs that follow.
        assert_eq!(numbers(&store)[0].1, new, "{closed} {bad}");
        save(&app, "save", "main", "slot1", 9, "newer");
        ask(&store, &app, &played(), NOON);
        let after = numbers(&store);
        assert_eq!(after[1].1, new, "{closed} {bad}");
        assert!(after.windows(2).all(|two| two[0].0 > two[1].0), "{after:?}");
    }
}

#[test]
fn a_gap_near_the_end_of_the_numbers_stays_below_it() {
    let app = one_save();
    let store = FakeStore::new();
    let answer = ask(&store, &app, &played(), NOON);
    let id = answer["versions"][0]["version"].as_str().expect("id");
    let mut high = manifest(&store, id);
    high.n = MAX_NUMBER - 100;
    let path = format!("versions/{id}/manifest.json");
    store.seen.file(&path, &high.encode().expect("small"));
    let bad = format!("versions/{}/manifest.json", "f".repeat(32));
    store.seen.file(&bad, b"{");
    let mut last = high.n;
    for n in 3..6 {
        save(&app, "save", "main", "slot1", n, "more");
        let answer = ask(&store, &app, &played(), NOON);
        let id = answer["made"][0]["version"].as_str().expect("id");
        let n = manifest(&store, id).n;
        assert!(n > last && n < MAX_NUMBER, "{n}");
        last = n;
    }
}

/// What is no folder has no slot in it, and a name that is no text is none.
#[test]
fn what_can_never_be_a_slot_keeps_nothing_from_a_version() {
    type Put = fn(&FakeFiles);
    let odd: [(&str, Put); 6] = [
        ("a file for the saves", |app| {
            app.file("data/saves", b"x");
        }),
        ("a FIFO for the saves", |app| {
            app.put("data/saves", Node::Fifo)
        }),
        ("a file for the game's", |app| {
            app.file("data/saves/main", b"x");
        }),
        ("a name among the games", |app| {
            app.folder("data/saves").unnamed_entry("data/saves");
        }),
        ("a name among the slots", |app| {
            app.folder("data/saves/main")
                .unnamed_entry("data/saves/main");
        }),
        ("a name in a slot", |app| {
            app.unnamed_entry("data/states/main/slot1");
        }),
    ];
    for (what, put) in odd {
        let app = FakeFiles::new();
        save(&app, "state", "main", "slot1", 1, "one");
        put(&app);
        let answer = ask(&FakeStore::new(), &app, &played(), NOON);
        assert_eq!(made(&answer), ["ok"], "{what}");
        assert_eq!(answer["left_out"]["unreadable"], false, "{what}");
        let lines = listed(&Folders::default().with(APP, &app), &Folders::default());
        assert_eq!(lines[0]["games"][0]["unreadable"], false, "{what}");
    }
    // An error in the place of a name may be a slot.
    let app = FakeFiles::new();
    save(&app, "state", "main", "slot1", 1, "one");
    app.folder("data/saves/main").cut_list("data/saves/main", 0);
    let answer = ask(&FakeStore::new(), &app, &played(), NOON);
    assert_eq!(made(&answer), ["unreadable"]);
    // A block has no name for them, so it is not whole.
    let block: [(&str, Put); 4] = [
        ("a name", |app| app.unnamed_entry("data")),
        ("a name below", |app| app.unnamed_entry("data/more")),
        ("an error", |app| app.cut_list("data/more", 1)),
        ("a file for the folder", |app| {
            app.file("config", b"x");
        }),
    ];
    for (what, put) in block {
        let app = FakeFiles::new();
        app.file("data/more/a", b"a").file("data/more/b", b"b");
        put(&app);
        let answer = ask(&FakeStore::new(), &app, &played(), NOON);
        assert_eq!(made(&answer), ["too-large"], "{what}");
    }
}

/// A game of two slots, the first with two writes and a picture of the last.
fn two_slots() -> FakeFiles {
    let app = one_save();
    let at = "data/saves/main/slot1";
    let json = app.read(&format!("{at}/slot.json"), 1 << 20).expect("json");
    let mut json: Value = serde_json::from_slice(&json).expect("JSON");
    json["current"]["picture"] = true.into();
    app.file(&format!("{at}/slot.json"), json.to_string().as_bytes());
    app.file(&format!("{at}/picture-2.png"), b"picture");
    save(&app, "save", "main", "slot2", 1, "other");
    app
}

/// What the manifest of a new version has of `slot1` when `file` of it cannot be read: how many files, and
/// whether it is named as left out.
const UNREAD: [(&[&str], usize, bool); 4] = [
    (&["data-2"], 2, false),
    (&["data-2", "data-1"], 0, true),
    (&["slot.json"], 0, true),
    (&["picture-2.png"], 2, false),
];

/// Files of a slot that cannot be opened cost that slot and nothing else, for as long as it lasts.
#[test]
fn a_file_that_cannot_be_read_costs_its_slot_alone() {
    let slot1 = "data/saves/main/slot1";
    for (closed, left, is_left_out) in UNREAD {
        let app = two_slots();
        let store = FakeStore::new();
        assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["ok"]);
        let paths = closed.iter().map(|file| format!("{slot1}/{file}"));
        let paths: Vec<_> = paths.collect();
        paths.iter().for_each(|path| app.close(path));
        for n in 2..10 {
            save(&app, "save", "main", "slot2", n, "more");
            let time = NOON + n as i64 * DAY;
            let answer = ask(&store, &app, &played(), time);
            assert_eq!(made(&answer), ["ok"], "{closed:?}");
            let line = &answer["versions"][0];
            assert_eq!(line["slots_left_out"], usize::from(is_left_out));
            let held = files(&store, &line["version"]);
            let of_slot1 = held.iter().filter(|name| name.starts_with(slot1));
            assert_eq!(of_slot1.count(), left, "{closed:?}: {held:?}");
            // The same again gives no second one, and the player can keep this one.
            let again = ask(&store, &app, &played(), time);
            assert_eq!(made(&again), ["unchanged"], "{closed:?}");
            assert_eq!(again["versions"], answer["versions"]);
        }
        let last = NOON + 10 * DAY;
        let keep = version(r#""reason":"kept","game":"main""#);
        let answer = ask(&store, &app, &keep, last);
        assert_eq!(made(&answer), ["ok"]);
        assert_eq!(answer["versions"][0]["kept"], true);
        let whole = |m: &Manifest| m.slots.len() == 2 && m.files.len() == 5;
        let there = store.safe_versions();
        // (A picture is no save: no old version stays for it.)
        let picture = closed == ["picture-2.png"];
        let first = there.iter().any(|m| whole(m) && m.n == 1);
        assert_eq!(first, !picture, "{closed:?}");
        // Once it can be read it goes into a version, though nothing in the app's folder changed.
        paths.iter().for_each(|path| app.mend(path));
        assert_eq!(made(&ask(&store, &app, &played(), last)), ["ok"]);
        assert!(store.safe_versions().last().is_some_and(whole));
    }
}

/// The last write is damaged and the one before it cannot be looked at: the next run does.
#[test]
fn a_write_before_the_last_that_cannot_be_read_is_looked_at_again() {
    let app = two_slots();
    app.file("data/saves/main/slot1/data-2", b"TWO");
    let before = "data/saves/main/slot1/data-1";
    app.break_at(before);
    let store = FakeStore::new();
    let answer = ask(&store, &app, &played(), NOON);
    assert_eq!(answer["versions"][0]["slots_left_out"], 1);
    app.mend(before);
    let answer = ask(&store, &app, &played(), NOON);
    assert_eq!(made(&answer), ["ok"]);
    assert_eq!(answer["versions"][0]["slots_left_out"], 0);
}

/// The copy shares its bytes with the app's file, so an error may show only when it is read.
#[test]
fn a_copy_that_cannot_be_read_costs_its_slot_alone() {
    for (closed, left, is_left_out) in UNREAD {
        let app = two_slots();
        let store = FakeStore::new();
        let first = "01".repeat(16);
        for file in closed {
            let path = format!("versions/{first}/data/saves/main/slot1/{file}");
            store.seen.close(&path);
        }
        let answer = ask(&store, &app, &played(), NOON);
        assert_eq!(made(&answer), ["ok"], "{closed:?}");
        let line = &answer["versions"][0];
        assert_eq!(line["version"], first);
        assert_eq!(line["slots_left_out"], usize::from(is_left_out));
        let held = files(&store, &line["version"]);
        assert_eq!(held.len(), left + 2, "{closed:?}: {held:?}");
        // The next run looks again.
        assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["ok"]);
        assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["unchanged"]);
    }
}

#[test]
fn a_game_of_which_nothing_can_be_read_gets_no_version() {
    let app = one_save();
    app.close("data/saves/main/slot1/data-2");
    app.close("data/saves/main/slot1/data-1");
    let store = FakeStore::new();
    assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["damaged"]);
    assert_eq!(store.seen.nodes().len(), 1, "only `versions`");
    // A block is never copied in part.
    for copy in [false, true] {
        let app = small_block();
        let file = app.nodes().into_iter().rev();
        let mut file = file.filter(|(_, node)| matches!(node, Node::File(_)));
        let (file, _) = file.next().expect("a file");
        let store = FakeStore::new();
        match copy {
            true => {
                let first = "01".repeat(16);
                store.seen.close(&format!("versions/{first}/{file}"));
            }
            false => app.close(&file),
        }
        assert_eq!(made(&ask(&store, &app, &played(), NOON)), ["unreadable"]);
        assert_eq!(store.seen.nodes().len(), 1, "only `versions`");
    }
}

/// "Not there" is only said of what is surely not there.
#[test]
fn a_version_that_cannot_be_looked_at_is_not_told_as_missing() {
    let app = one_save();
    let store = FakeStore::new();
    let answer = ask(&store, &app, &played(), NOON);
    let id = answer["versions"][0]["version"].as_str().expect("id");
    store.seen.break_at(&format!("versions/{id}"));
    let delete = format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{id}"}}"#);
    let answer = ask(&store, &app, &delete, NOON);
    assert_eq!(answer["status"], "failed");
    assert_eq!(answer["versions"][0]["damaged"], true);
}
