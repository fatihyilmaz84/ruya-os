//! The verbs on folders in memory: what a version holds, what a change, a cut, a damaged or a hostile
//! folder does to it, and what `list` tells.

use std::collections::BTreeMap;
use std::io::{self, ErrorKind};
use std::sync::Mutex;
use std::time::Duration;

use serde_json::{json, Value};

use ruya_fs::Space;
use ruya_saves_format::answer::read_list;
use ruya_saves_format::files::Files;
use ruya_saves_format::fixture::{FakeFiles, Node};
use ruya_saves_format::manifest::{parse, Found, Manifest, Reason, Root};
use ruya_saves_format::names::version_number;

use crate::run::{list, Apps};
use crate::testsupport::{
    a_version, ask, ask_by, dice, save, FakeStore, APP, DAY, GIB, NOON, ROOM,
};

fn version(more: &str) -> String {
    format!(r#"{{"verb":"version","app":"{APP}","room":{ROOM},{more}}}"#)
}

fn played() -> String {
    version(r#""reason":"played""#)
}

fn trim() -> String {
    format!(r#"{{"verb":"trim","app":"{APP}","room":{ROOM}}}"#)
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
        (format!(r#"{{"verb":"trim","app":"{APP}","room":0}}"#), 4),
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
    let kept = |room: u64| {
        format!(r#"{{"verb":"version","app":"{APP}","reason":"kept","game":"main","room":{room}}}"#)
    };
    let bytes = ask(&FakeStore::new(), &app, &played(), NOON)["bytes"].as_u64();
    let bytes = bytes.expect("bytes");
    for (free, room, status) in [
        (2 * GIB - 1, ROOM, "no-space"),
        // The disk comes first: what it stops says nothing of the room.
        (2 * GIB - 1, 0, "no-space"),
        (2 * GIB, bytes - 1, "saves-full"),
        (2 * GIB, bytes, "ok"),
    ] {
        for reason in ["played", "crashed", "found"] {
            let store = FakeStore::new().with_space(1_000 * GIB, free);
            let answer = ask(&store, &app, &in_room(reason, room), NOON);
            assert_eq!(made(&answer), [status], "{reason}");
            if status != "ok" {
                assert_eq!(answer["versions"], json!([]));
                assert!(!store.seen.nodes().contains_key(&folder(&store, 1)));
                assert_eq!(made(&ask(&store, &app, &kept(room), NOON)), ["ok"]);
            }
        }
    }
    // A disk that fills during the copy: nothing of it stays.
    let store = FakeStore::new().copies_fail(ErrorKind::StorageFull);
    assert_eq!(made(&ask(&store, &app, &kept(ROOM), NOON)), ["no-space"]);
    assert_eq!(store.seen.nodes().len(), 0);
    let store = FakeStore::new().copies_fail(ErrorKind::PermissionDenied);
    assert_eq!(made(&ask(&store, &app, &kept(ROOM), NOON)), ["failed"]);
}

/// The folder of the first version with the number `n`, if there is one.
fn folder(store: &FakeStore, n: u64) -> String {
    let nodes = store.seen.nodes();
    let mut folders = nodes.keys().filter(|path| path.matches('/').count() == 1);
    let start = format!("versions/{n}-");
    let found = folders.find(|path| path.starts_with(&start));
    found.cloned().unwrap_or_default()
}

/// A run of an automatic version of every game, with `room` for all versions of the app.
fn in_room(reason: &str, room: u64) -> String {
    format!(r#"{{"verb":"version","app":"{APP}","reason":"{reason}","room":{room}}}"#)
}

/// The numbers of the versions of an answer, newest first.
fn numbers(answer: &Value) -> Vec<u64> {
    let versions = answer["versions"].as_array().expect("versions").iter();
    let names = versions.map(|v| v["version"].as_str().expect("id"));
    names.map(|id| version_number(id).expect("n")).collect()
}

/// A store with five versions of `main`, all of the same size, and that size.
fn five() -> (FakeFiles, FakeStore, u64) {
    let app = one_save();
    let store = FakeStore::new();
    let mut last = Value::Null;
    for day in 0..5 {
        save(&app, "save", "main", "slot1", 3 + day, "123");
        last = ask(&store, &app, &played(), NOON + day as i64 * DAY);
    }
    let bytes = last["bytes"].as_u64().expect("bytes");
    assert_eq!((numbers(&last).len(), bytes % 5), (5, 0));
    (app, store, bytes / 5)
}

#[test]
fn trim_clears_only_what_is_above_the_room() {
    let (app, store, bytes) = five();
    let cleared = |room: u64| {
        let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":{room}}}"#);
        let answer = ask(&store, &app, &trim, NOON + 4 * DAY);
        assert_eq!(answer["status"], "ok");
        answer["cleared"].as_array().map(Vec::len).expect("cleared")
    };
    assert_eq!(cleared(5 * bytes), 0);
    assert_eq!(cleared(5 * bytes - 1), 1);
    assert_eq!(cleared(0), 3, "the newest good one stays");
    assert_eq!(cleared(0), 0);
}

/// What the player sees of an app that fills its room: each save gets its version, the oldest go.
#[test]
fn an_app_at_its_room_keeps_getting_versions() {
    for holds in 1..4 {
        let (app, store, bytes) = five();
        for n in 8..20 {
            save(&app, "save", "main", "slot1", n, "123");
            // (A number with more digits makes its slot.json a little longer.)
            let room = holds * (bytes + 20);
            let request = in_room("played", room);
            let answer = ask(&store, &app, &request, NOON + n as i64 * DAY);
            assert_eq!(made(&answer), ["ok"]);
            let newest: Vec<u64> = (0..holds).map(|back| n - 2 - back).collect();
            assert_eq!(numbers(&answer), newest);
            let versions = answer["versions"].as_array().expect("versions").iter();
            let sizes: Vec<_> = versions.map(|v| v["bytes"].as_u64().expect("n")).collect();
            assert_eq!(answer["bytes"], json!(sizes.iter().sum::<u64>()));
            assert!(sizes.iter().sum::<u64>() <= room);
            assert_eq!(answer["stays"], json!(sizes[0]));
        }
        // One byte less than the newest alone: none is made, and none goes for it.
        save(&app, "save", "main", "slot1", 20, "123");
        let before = store.safe_versions();
        let answer = ask(&store, &app, &in_room("played", bytes - 1), NOON + 20 * DAY);
        assert_eq!(made(&answer), ["saves-full"]);
        let left = store.safe_versions();
        assert_eq!(left.last(), before.last());
    }
}

/// A crash or a find does not replace the last good version, so both must fit.
#[test]
fn what_stays_and_the_new_one_must_fit_together() {
    for reason in ["crashed", "found"] {
        let (app, store, bytes) = five();
        save(&app, "save", "main", "slot1", 8, "123");
        let small = ask(&store, &app, &in_room(reason, 2 * bytes - 1), NOON);
        assert_eq!(made(&small), ["saves-full"], "{reason}");
        let answer = ask(&store, &app, &in_room(reason, 2 * bytes), NOON);
        assert_eq!(made(&answer), ["ok"], "{reason}");
        assert_eq!(numbers(&answer), [6, 5], "{reason}");
        // The next one takes the place of that one, and of nothing else.
        assert_eq!(answer["stays"], json!(2 * bytes), "{reason}");
        save(&app, "save", "main", "slot1", 9, "123");
        let small = ask(&store, &app, &in_room(reason, 2 * bytes - 1), NOON);
        assert_eq!(made(&small), ["saves-full"], "{reason}");
        assert_eq!(numbers(&small), [6, 5], "{reason}");
        let answer = ask(&store, &app, &in_room(reason, 2 * bytes), NOON);
        assert_eq!(made(&answer), ["ok"], "{reason}");
        assert_eq!(numbers(&answer), [7, 5], "{reason}");
    }
    // What the player keeps is there for good: nothing is copied to find that out.
    let (app, store, bytes) = five();
    let id = folder(&store, 1).replace("versions/", "");
    let keep = format!(r#"{{"verb":"set-kept","app":"{APP}","version":"{id}","kept":true}}"#);
    let answer = ask(&store, &app, &keep, NOON);
    assert_eq!(answer["stays"], json!(2 * bytes));
    save(&app, "save", "main", "slot1", 8, "123");
    let copies = store.copies();
    let answer = ask(&store, &app, &in_room("played", bytes - 1), NOON);
    assert_eq!(made(&answer), ["saves-full"]);
    assert_eq!(store.copies(), copies);
}

/// Only the copies show that a slot is damaged, and that the old version with it whole must stay.
#[test]
fn a_damaged_slot_counts_in_the_room() {
    let app = FakeFiles::new();
    save(&app, "save", "main", "slot1", 1, "one");
    save(&app, "save", "main", "slot2", 1, "two");
    let store = FakeStore::new();
    let first = ask(&store, &app, &played(), NOON)["bytes"].as_u64();
    let first = first.expect("bytes");
    app.file("data/saves/main/slot1/data-1", b"ONE");
    let answer = ask(&store, &app, &in_room("played", first), NOON);
    assert_eq!(made(&answer), ["saves-full"]);
    assert_eq!(numbers(&answer), [1]);
    assert_eq!(folder(&store, 2), "", "its copies are gone");
    let answer = ask(&store, &app, &in_room("played", 2 * first), NOON);
    assert_eq!((made(&answer), numbers(&answer)), (vec!["ok"], vec![2, 1]));
}

/// What a run made stays to its end, whoever else needs the room.
#[test]
fn a_run_never_clears_what_it_made() {
    // Two games that crashed: the version of the first is not given up for one of the second.
    let app = FakeFiles::new();
    save(&app, "save", "a", "slot1", 1, "123");
    let store = FakeStore::new();
    let bytes = ask(&store, &app, &played(), NOON)["bytes"].as_u64();
    let bytes = bytes.expect("bytes");
    app.file("data/saves/a/slot1/data-1", b"123");
    save(&app, "save", "b", "slot1", 1, "123");
    let answer = ask(&store, &app, &in_room("crashed", 2 * bytes), NOON);
    assert_eq!(made(&answer), ["ok", "saves-full"]);
    assert_eq!(numbers(&answer), [2, 1]);
    // An old version that the disk does not let go of: the app is above its room then.
    let (app, filled, bytes) = five();
    let store = FakeStore::on(&filled.seen).stuck_at(&folder(&filled, 1));
    save(&app, "save", "main", "slot1", 8, "123");
    let answer = ask(&store, &app, &in_room("crashed", 2 * bytes), NOON);
    assert_eq!(
        (made(&answer), numbers(&answer)),
        (vec!["ok"], vec![6, 5, 1])
    );
    // The player's own copy is made in any room, and the automatic ones go for it.
    let store = FakeStore::on(&filled.seen);
    let kept = version(r#""reason":"kept","game":"main""#).replace(&ROOM.to_string(), "0");
    let answer = ask(&store, &app, &kept, NOON);
    assert_eq!((made(&answer), numbers(&answer)), (vec!["ok"], vec![6, 5]));
    assert_eq!(answer["versions"][0]["kept"], true);
}

/// The power goes at any step of a run at the room: an old version is missing only when the new one is
/// surely there.
#[test]
fn the_new_version_is_whole_before_an_old_one_goes() {
    let (app, filled, bytes) = five();
    save(&app, "save", "main", "slot1", 8, "123");
    let mut cleared_late = 0;
    for steps in 0.. {
        let store = FakeStore::on(&filled.seen).cut_after(steps);
        ask(&store, &app, &in_room("played", bytes), NOON + 5 * DAY);
        for view in [store.seen.snapshot(), store.disk()] {
            let there = |n: u64| {
                let start = format!("versions/{n}-");
                let nodes = view.nodes();
                let mut paths = nodes.keys().filter(|p| p.ends_with("/manifest.json"));
                paths.any(|path| path.starts_with(&start))
            };
            let old = (1..=5).filter(|n| there(*n)).count();
            assert!(old == 5 || there(6), "cut after {steps}");
            cleared_late += usize::from(old < 5);
        }
        store.safe_versions();
        if !store.was_cut() {
            assert_eq!(store.safe_versions().len(), 1);
            break;
        }
    }
    assert!(cleared_late > 2);
}

/// Less than 2 GiB free: the old versions share their bytes with the game, so clearing them may free
/// nothing.
#[test]
fn a_low_disk_clears_nothing_for_the_count_or_the_room() {
    let (app, filled, _) = five();
    save(&app, "save", "main", "slot1", 8, "123");
    let low = || FakeStore::on(&filled.seen).with_space(1_000 * GIB, 2 * GIB - 1);
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":0}}"#);
    let store = low();
    let answer = ask(&store, &app, &trim, NOON + 90 * DAY);
    assert_eq!(answer["status"], "no-space");
    assert_eq!(answer["cleared"], json!([]));
    assert_eq!(store.seen.nodes(), filled.seen.nodes());
    let answer = ask(&store, &app, &in_room("played", 0), NOON);
    assert_eq!(
        (made(&answer), numbers(&answer).len()),
        (vec!["no-space"], 5)
    );
    assert_eq!(store.seen.nodes(), filled.seen.nodes());
    // The player's own copy is made, and nothing goes for it.
    let kept = version(r#""reason":"kept","game":"main""#).replace(&ROOM.to_string(), "0");
    let answer = ask(&store, &app, &kept, NOON);
    assert_eq!((made(&answer), numbers(&answer).len()), (vec!["ok"], 6));
}

/// After a power cut the save may be torn: the last version from a normal end stays, however many follow.
/// What the player deleted goes after its 30 days on a low disk too, with what goes with it, and nothing else.
#[test]
fn a_low_disk_does_not_stop_the_30_days() {
    let app = one_save();
    let filled = FakeStore::new();
    ask(&filled, &app, &played(), NOON);
    save(&app, "save", "main", "slot1", 3, "three");
    let answer = ask(&filled, &app, &played(), NOON);
    as_deleted(&filled, &answer, Some(NOON));
    for n in 1..8 {
        save(&app, "save", "other", "slot1", n, "123");
        let other = version(r#""reason":"played","game":"other""#);
        ask_by(&filled, &app, &other, NOON, false);
    }
    save(&app, "save", "other", "slot1", 8, "123");
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":0}}"#);
    let of_other = version(r#""reason":"played","game":"other""#);
    for (request, statuses) in [(trim, vec![]), (of_other, vec!["no-space"])] {
        for (days, trusted, left) in [(29, true, 9), (90, false, 9), (30, true, 7)] {
            let store = FakeStore::on(&filled.seen).with_space(1_000 * GIB, 2 * GIB - 1);
            let answer = ask_by(&store, &app, &request, NOON + days * DAY, trusted);
            match statuses.is_empty() {
                true => assert_eq!(answer["status"], "no-space"),
                false => assert_eq!(made(&answer), statuses),
            }
            let there = numbers(&answer);
            assert_eq!(there.len(), left, "{request} on day {days}: {answer}");
            assert_eq!(there.contains(&1), left == 9);
            assert_eq!(answer["cleared"].as_array().map(Vec::len), Some(9 - left));
        }
    }
}

#[test]
fn a_version_found_at_sign_in_is_not_a_good_one() {
    let app = one_save();
    let store = FakeStore::new();
    let first = ask(&store, &app, &played(), NOON);
    for n in 3..15 {
        save(&app, "save", "main", "slot1", n, "torn");
        let answer = ask(&store, &app, &in_room("found", ROOM), NOON + n as i64 * DAY);
        assert_eq!(made(&answer), ["ok"]);
        assert_eq!(answer["versions"][0]["reason"], "found");
        assert_eq!(numbers(&answer).last(), Some(&1));
        assert!(numbers(&answer).len() <= 6);
    }
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":0}}"#);
    let answer = ask(&store, &app, &trim, NOON + 20 * DAY);
    assert_eq!(numbers(&answer), [13, 1]);
    assert_eq!(
        answer["versions"][1]["version"],
        first["versions"][0]["version"]
    );
    // A game nobody ever saw end keeps its newest.
    let store = FakeStore::new();
    for n in 15..18 {
        save(&app, "save", "main", "slot1", n, "torn");
        ask(&store, &app, &in_room("found", ROOM), NOON);
    }
    assert_eq!(numbers(&ask(&store, &app, &trim, NOON)), [3]);
}

#[test]
fn the_player_is_told_once_that_the_room_is_full() {
    let (app, store, bytes) = five();
    let state = |answer: &Value| (answer["full"] == true, answer["full_new"] == true);
    let line = |store: &FakeStore| {
        let stores = Folders::default().with(APP, &store.seen);
        listed(&Folders::default(), &stores)[0]["full"] == true
    };
    let mut n = 8;
    let mut run = |store: &FakeStore, room: u64| {
        save(&app, "save", "main", "slot1", n, "123");
        n += 1;
        ask(store, &app, &in_room("played", room), NOON)
    };
    for _ in 0..2 {
        assert_eq!(state(&run(&store, bytes + 20)), (false, false));
        assert!(!line(&store));
        assert_eq!(state(&run(&store, 0)), (true, true));
        assert_eq!(store.seen.regular("full").expect("a file").size, 0);
        assert_eq!(state(&run(&store, 0)), (true, false));
        assert!(line(&store));
        // The player's own copy and a trim are no automatic version.
        let kept = version(r#""reason":"kept","game":"main""#);
        assert_eq!(state(&ask(&store, &app, &kept, NOON)), (true, false));
        assert_eq!(state(&ask(&store, &app, &trim(), NOON)), (true, false));
        assert_eq!(state(&run(&store, 0)), (true, false));
        // Nor does a low disk say anything of the room.
        let low = FakeStore::on(&store.seen).with_space(1_000 * GIB, 0);
        assert_eq!(state(&run(&low, 0)), (true, false));
        // Nor does a run that made nothing, whatever the reason.
        let unchanged = FakeStore::on(&store.seen);
        assert_eq!(state(&run(&unchanged, ROOM)), (false, false));
        unchanged.seen.file("full", b"");
        let again = ask(&unchanged, &app, &in_room("played", ROOM), NOON);
        assert_eq!(
            (made(&again), state(&again)),
            (vec!["unchanged"], (true, false))
        );
        let failed = FakeStore::on(&store.seen).copies_fail(ErrorKind::Other);
        let answer = run(&failed, ROOM);
        assert_eq!(
            (made(&answer), state(&answer)),
            (vec!["failed"], (true, false))
        );
        let json = "data/saves/main/slot1/slot.json";
        app.close(json);
        let answer = ask(&store, &app, &in_room("played", ROOM), NOON);
        assert_eq!(
            (made(&answer), state(&answer)),
            (vec!["damaged"], (true, false))
        );
        app.mend(json);
        assert_eq!(state(&run(&store, 0)), (true, false), "not told again");
        // The kept ones make the room bigger for the next round.
        for id in store.safe_versions().iter().filter(|m| m.kept) {
            let id = folder(&store, id.n).replace("versions/", "");
            let delete = format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{id}"}}"#);
            assert_eq!(state(&ask(&store, &app, &delete, NOON)), (true, false));
        }
    }
    // One game that is refused among others that are not.
    save(&app, "save", "a", "slot1", 1, "1");
    let store = FakeStore::new();
    let answer = ask(&store, &app, &in_room("played", bytes), NOON);
    assert_eq!(made(&answer), ["ok", "saves-full"]);
    assert_eq!(state(&answer), (true, true));
    // It cannot be remembered: not told, as it would be told after every game.
    let store = FakeStore::on(&five().1.seen).full();
    assert_eq!(state(&run(&store, 0)), (false, false));
    // Anything in its place is as good as the file.
    let store = five().1;
    store.seen.link("full");
    assert_eq!(state(&run(&store, 0)), (true, false));
    assert_eq!(state(&run(&store, ROOM)), (false, false));
    assert!(!store.seen.nodes().contains_key("full"));
}

/// Of an app that is skipped nothing is opened, not its folder and not its store.
#[test]
fn a_skipped_app_is_not_opened() {
    let steam = "com.valvesoftware.Steam";
    let app = one_save();
    let store = FakeStore::new();
    ask(&store, &app, &played(), NOON);
    let apps = Folders::default().with(APP, &app).with(steam, &app);
    let stores = (Folders::default().with(APP, &store.seen)).with(steam, &store.seen);
    let lines = list_without(&apps, &stores, &[steam.to_owned()]);
    let names: Vec<_> = lines.iter().map(|l| l["app"].as_str()).collect();
    assert_eq!(names, [Some(APP), None]);
    assert_eq!(lines[1]["apps"], 1);
    for folders in [&apps, &stores] {
        assert_eq!(*folders.opened.lock().expect("lock"), [APP]);
    }
    assert_eq!(listed(&apps, &stores).len(), 3);
}

#[test]
fn a_list_tells_what_the_versions_take_and_may_take() {
    let (app, store, bytes) = five();
    let answer = ask(&store, &app, &trim(), NOON);
    as_deleted(&store, &answer, Some(NOON));
    let bad = format!("versions/{}/manifest.json", a_version(9, "f"));
    store.seen.file(&bad, b"{");
    let disk = |size: u64| {
        Some(Space {
            size,
            free: 0,
            block: 4096,
        })
    };
    let mut apps = Folders::default().with(APP, &app);
    let mut stores = Folders::default().with(APP, &store.seen);
    let lines = listed(&apps, &stores);
    // The deleted one, and the newest good one below it; nobody knows the size of the damaged one.
    assert_eq!(lines[0]["bytes"], json!(5 * bytes));
    assert_eq!(lines[0]["stays"], json!(2 * bytes));
    assert_eq!(lines[0]["full"], false);
    assert_eq!(lines[1].get("limit"), None);
    // A new profile has the apps' folders and no stores.
    apps.space = disk(1_000 * GIB);
    assert_eq!(listed(&apps, &stores)[1]["limit"], json!(10 * GIB));
    stores.space = disk(100 * GIB);
    assert_eq!(listed(&apps, &stores)[1]["limit"], json!(5 * GIB));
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
    assert_eq!(set(&a_version(1, "f"), true)["status"], "not-found");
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
        &format!(r#"{{"verb":"trim","app":"{APP}","room":{ROOM}}}"#),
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
        let id = a_version(1, "a");
        for request in [
            played(),
            format!(r#"{{"verb":"trim","app":"{APP}","room":{ROOM}}}"#),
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
    let numbers = BTreeMap::from([("a", 7), ("b", 2), ("c", 12), ("d", 9), ("e", 8)]);
    let name = |c: &str| a_version(numbers[c], c);
    let folder = |c: &str| format!("versions/{}", name(c));
    // A link with a version's name, a version whose manifest is a link, one that is no JSON, and one of a console
    // to come; a folder with a name of its own is not the agent's.
    good.link(&folder("a"));
    good.link(&format!("{}/manifest.json", folder("b")));
    good.file(&format!("{}/manifest.json", folder("c")), b"{");
    let newer = br#"{"format":2,"n":9,"time":5,"bytes":7,"game":"main","files":{}}"#;
    good.file(&format!("{}/manifest.json", folder("d")), newer);
    good.file("versions/mine/file", b"mine");
    // A sound manifest under another number, and a name without one.
    let sound = good
        .nodes()
        .into_iter()
        .find_map(|(path, node)| match node {
            Node::File(file) if path.ends_with("/manifest.json") && path.contains("/1-") => {
                Some(file.bytes)
            }
            _ => None,
        });
    let sound = sound.expect("a manifest");
    good.file(&format!("{}/manifest.json", folder("e")), &sound);
    let no_number = format!("versions/{}/manifest.json", "0".repeat(32));
    good.file(&no_number, &sound);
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
    // By the number in the folder's name: the new one is above all of them.
    assert_eq!(told, [sound, damaged, newer, damaged, damaged, sound]);
    let delete = |c: &str| {
        let id = name(c);
        let request = format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{id}"}}"#);
        ask(&store, &app, &request, NOON)["status"].clone()
    };
    let keep = format!(
        r#"{{"verb":"set-kept","app":"{APP}","version":"{}","kept":true}}"#,
        name("d")
    );
    assert_eq!(ask(&store, &app, &keep, NOON)["status"], "unsupported");
    assert_eq!(delete("a"), "not-found");
    assert!(store.seen.nodes().contains_key(&folder("a")));
    for c in ["b", "c", "d", "e"] {
        assert_eq!(delete(c), "ok", "{c}");
    }
    assert!(store.seen.nodes().contains_key("versions/mine/file"));
    assert!(store.seen.nodes().contains_key(&no_number));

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
    space: Option<Space>,
    /// The apps whose folder was opened.
    opened: Mutex<Vec<String>>,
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

    fn space(&self) -> io::Result<Option<Space>> {
        Ok(self.space)
    }

    fn open(&self, app: &str) -> io::Result<Option<FakeFiles>> {
        self.opened.lock().expect("lock").push(app.to_owned());
        Ok(self.folders.get(app).cloned())
    }
}

fn listed(apps: &Folders, stores: &Folders) -> Vec<Value> {
    list_without(apps, stores, &[])
}

fn list_without(apps: &Folders, stores: &Folders, skip: &[String]) -> Vec<Value> {
    let mut lines = Vec::new();
    let mut out = |line: &str| {
        lines.push(line.to_owned());
        Ok(())
    };
    list(apps, stores, skip, &|| Duration::ZERO, &mut out).expect("an answer");
    let whole = lines.iter().map(|line| format!("{line}\n"));
    let whole = whole.collect::<String>();
    assert!(read_list(whole.as_bytes()).is_some(), "{whole}");
    let value = |line: &String| serde_json::from_str(line).expect("JSON");
    lines.iter().map(value).collect()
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
        (&slots[2]["save"]["title"], &slots[2]["picture"]),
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

/// Above what is read together, the longest line is told in short and the others stay whole.
#[test]
fn an_app_that_says_too_much_loses_its_own_list_alone() {
    use crate::run::Lines;
    use ruya_saves_format::answer::{App, LeftOut};
    let line = |app: &str, versions: u64| App {
        app: app.to_owned().into(),
        journal: false,
        games: Vec::new(),
        versions: (1..=versions)
            .rev()
            .map(|n| ruya_saves_format::answer::Version {
                version: ruya_saves_format::names::version_name(n, &"0".repeat(32)).into(),
                damaged: true,
                ..Default::default()
            })
            .collect(),
        bytes: 9,
        stays: 8,
        full: true,
        left_out: LeftOut::default(),
    };
    let mut lines = Lines::new(3_000);
    let small = serde_json::to_string(&line("org.example.B", 2)).unwrap();
    for (app, versions) in [
        ("org.example.A", 12),
        ("org.example.B", 2),
        ("org.example.C", 20),
    ] {
        lines.add(line(app, versions)).unwrap();
        assert!(lines.bytes <= 3_000);
    }
    let sum: usize = lines.lines.iter().map(|(line, _)| line.len() + 1).sum();
    assert_eq!(sum, lines.bytes);
    let whole: Vec<bool> = lines
        .lines
        .iter()
        .map(|(l, _)| !l.contains(r#""versions":[]"#))
        .collect();
    assert_eq!(
        whole,
        [true, true, false],
        "the longest, and no more than needed"
    );
    assert_eq!(lines.lines[1].0, small);
    let mut text: String = lines
        .lines
        .iter()
        .map(|(line, _)| format!("{line}\n"))
        .collect();
    text.push_str("{\"end\":true,\"apps\":3,\"left_out\":false}\n");
    let list = ruya_saves_format::answer::read_list(text.as_bytes()).expect("it is read");
    let short = &list.apps[2];
    assert!(short.left_out.versions && !short.left_out.games && short.full);
    assert_eq!((short.bytes, short.stays), (9, 8));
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
    let n = version_number(id).expect("a version's name");
    let Found::Version(manifest) = parse(&bytes, APP, n) else {
        panic!("{id} is damaged");
    };
    *manifest
}

/// Both of the only copies of a game: one played, and what the player deleted. Each case is the time the
/// delete was given, and the clock of the runs after it.
#[test]
fn a_wrong_clock_never_clears_what_the_player_deleted() {
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":{ROOM}}}"#);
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

/// The newest version left slot1 out, and only its manifest says so. While that cannot be read the last whole
/// copy of slot1 stays, in a `trim` and in a run that makes a version of another game. The version before it
/// says nothing of slot1: the player had removed it, and brought it back since.
#[test]
fn the_only_whole_copy_stays_when_a_manifest_cannot_be_read() {
    let app = FakeFiles::new();
    save(&app, "save", "main", "slot2", 1, "one");
    let store = FakeStore::new();
    ask(&store, &app, &in_room("played", ROOM), NOON);
    save(&app, "save", "main", "slot1", 1, "only");
    save(&app, "save", "main", "slot2", 2, "two");
    ask(&store, &app, &in_room("crashed", ROOM), NOON);
    app.take_away("data/saves/main/slot1");
    ask(&store, &app, &in_room("crashed", ROOM), NOON);
    save(&app, "save", "main", "slot1", 1, "only");
    app.file("data/saves/main/slot1/data-1", b"ONLY");
    save(&app, "save", "main", "slot2", 3, "three");
    let answer = ask(&store, &app, &in_room("played", ROOM), NOON);
    assert_eq!(numbers(&answer), [4, 3, 2, 1]);
    assert_eq!(answer["versions"][0]["slots_left_out"], 1);
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":0}}"#);
    let of_other = version(r#""reason":"kept","game":"other""#).replace(&ROOM.to_string(), "0");
    save(&app, "save", "other", "slot1", 1, "1");
    for request in [trim, of_other] {
        let store = FakeStore::on(&store.seen);
        let newest = format!("{}/manifest.json", folder(&store, 4));
        store.seen.close(&newest);
        let answer = ask(&store, &app, &request, NOON);
        assert_eq!(answer["status"], "ok", "{request}");
        assert!(numbers(&answer).contains(&2), "{request}: {answer}");
        store.seen.mend(&newest);
        let answer = ask(&store, &app, &request, NOON);
        assert!(numbers(&answer).ends_with(&[4, 2]), "{request}: {answer}");
    }
}

/// The version after a crash alone has slot1, which is damaged then. No version says so yet: a run that is
/// refused for the room, one that finds nothing whole and a `trim` must leave it.
#[test]
fn a_slot_damaged_since_the_newest_version_stays_in_it() {
    let filled = |app: &FakeFiles| {
        save(app, "save", "main", "slot2", 1, "two");
        let store = FakeStore::new();
        ask(&store, app, &in_room("played", ROOM), NOON);
        save(app, "save", "main", "slot1", 1, "one");
        let answer = ask(&store, app, &in_room("crashed", ROOM), NOON);
        assert_eq!(numbers(&answer), [2, 1]);
        app.file("data/saves/main/slot1/data-1", b"ONE");
        (store, answer["bytes"].as_u64().expect("bytes"))
    };
    let app = FakeFiles::new();
    let (store, bytes) = filled(&app);
    let answer = ask(&store, &app, &in_room("crashed", bytes - 1), NOON);
    assert_eq!(made(&answer), ["saves-full"]);
    assert_eq!(numbers(&answer), [2, 1]);
    assert_eq!(answer["stays"], json!(bytes));
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":0}}"#);
    assert_eq!(numbers(&ask(&store, &app, &trim, NOON)), [2, 1]);
    app.file("data/saves/main/slot2/data-1", b"TWO");
    let answer = ask(&store, &app, &in_room("played", 0), NOON);
    assert_eq!(
        (made(&answer), numbers(&answer)),
        (vec!["damaged"], vec![2, 1])
    );
}

/// The numbers of the writes of a slot that the versions hold, as their manifests say. (`save` calls the
/// write `n` "Part n".)
fn writes_held(store: &FakeStore, game: &str, slot: &str) -> Vec<u64> {
    let mut found = Vec::new();
    for (path, node) in store.seen.nodes() {
        let Node::File(file) = node else { continue };
        let Some(id) = path.strip_suffix("/manifest.json") else {
            continue;
        };
        let n = version_number(id.trim_start_matches("versions/")).expect("n");
        let Found::Version(manifest) = parse(&file.bytes, APP, n) else {
            panic!("{path} is damaged");
        };
        let of_game = manifest.game.as_deref() == Some(game);
        for held in manifest.slots.iter().filter(|s| of_game && s.slot == slot) {
            let title = held.title.as_deref().and_then(|t| t.strip_prefix("Part "));
            found.push(title.expect("a title").parse().expect("a number"));
        }
    }
    found
}

/// How many histories the next test plays: enough for each case, in a few seconds. `SAVES_HISTORIES` asks for
/// more by hand.
const HISTORIES: u64 = 300;

/// An app over many runs: its slots are played, damaged and removed between them, the room is often a few
/// bytes too small, the disk may be low, and some manifests cannot be read or are of a newer format for one
/// run. The last write of a damaged slot that any version held whole is still held whole.
#[test]
fn the_last_whole_write_of_a_damaged_slot_is_never_lost() {
    const SLOTS: [(&str, &str); 4] = [("main", "a"), ("main", "b"), ("main", "c"), ("other", "a")];
    #[derive(Clone, Copy, Default)]
    struct Truth {
        /// The number of its last write, and of its first since it was there.
        last: u64,
        first: u64,
        there: bool,
        damaged: bool,
        /// The last write any version held.
        held: Option<u64>,
        /// It was removed and brought back, and no version was made since: none says that it is there again.
        back: bool,
    }
    let asked = std::env::var("SAVES_HISTORIES").ok();
    let histories = asked.map_or(HISTORIES, |n| n.parse().expect("a number"));
    let mut roll = dice();
    let (mut checked, mut refused, mut cleared) = (0, 0, 0);
    for round in 0..histories {
        let app = FakeFiles::new();
        let store = FakeStore::new();
        let mut slots = [Truth::default(); SLOTS.len()];
        let (mut bytes, mut time) = (0, NOON);
        for run in 0..28 {
            for _ in 0..roll(3) {
                let i = roll(SLOTS.len() as u64) as usize;
                let ((game, slot), truth) = (SLOTS[i], &mut slots[i]);
                let at = format!("data/saves/{game}/{slot}");
                match roll(8) {
                    0 => {
                        app.take_away(&at);
                        (truth.there, truth.damaged, truth.held) = (false, false, None);
                    }
                    1..=3 if truth.there => {
                        app.file(&format!("{at}/data-{}", truth.last), b"damaged");
                        if roll(2) == 0 {
                            app.take_away(&format!("{at}/data-{}", truth.last - 1));
                        }
                        truth.damaged = true;
                    }
                    1..=5 if !truth.there && truth.last > 0 => {
                        save(&app, "save", game, slot, truth.last, "123");
                        (truth.there, truth.back) = (true, true);
                    }
                    _ => {
                        truth.last += 1;
                        if !truth.there {
                            truth.first = truth.last;
                        }
                        (truth.there, truth.damaged) = (true, false);
                        save(&app, "save", game, slot, truth.last, "123");
                    }
                }
            }
            // For this run only.
            let mut hidden = Vec::new();
            let manifests: Vec<(String, Node)> = (store.seen.nodes().into_iter())
                .filter(|(path, _)| path.ends_with("/manifest.json"))
                .collect();
            for (path, node) in &manifests {
                let Node::File(file) = node else {
                    panic!("{path} is no file");
                };
                match roll(12) {
                    0 => store.seen.close(path),
                    1 => {
                        let mut json: Value = serde_json::from_slice(&file.bytes).expect("JSON");
                        json["format"] = 2.into();
                        store.seen.file(path, json.to_string().as_bytes());
                    }
                    _ => continue,
                }
                hidden.push((path, &file.bytes));
            }
            let room = match roll(6) {
                0 => 0,
                1 => ROOM,
                2 => bytes + roll(400),
                _ => bytes.saturating_sub(1 + roll(40)),
            };
            let request = match roll(4) {
                0 => format!(r#"{{"verb":"trim","app":"{APP}","room":{room}}}"#),
                n => in_room(["played", "crashed", "found"][n as usize - 1], room),
            };
            time += roll(3) as i64 * DAY / 2;
            let answer = ask_by(&store, &app, &request, time, roll(4) > 0);
            for (path, bytes) in hidden {
                store.seen.mend(path);
                store.seen.file(path, bytes);
            }
            bytes = answer["bytes"].as_u64().expect("bytes");
            refused += u32::from(answer["made"].to_string().contains("saves-full"));
            cleared += answer["cleared"].as_array().map_or(0, Vec::len);
            for ((game, slot), truth) in SLOTS.iter().zip(&mut slots) {
                let made = answer["made"].as_array().expect("made").iter();
                let is_new = |m: &Value| m["game"] == *game && m["status"] == "ok";
                truth.back &= !made.into_iter().any(is_new);
                if !truth.there || truth.back {
                    continue;
                }
                let held = writes_held(&store, game, slot);
                let now = held.into_iter().filter(|n| *n >= truth.first).max();
                if truth.damaged {
                    let what = format!("history {round}, run {run}: {game}/{slot}: {request}");
                    assert!(now >= truth.held, "{what}: {now:?}, not {:?}", truth.held);
                    checked += u32::from(truth.held.is_some());
                }
                truth.held = truth.held.max(now);
            }
        }
    }
    let least = histories as u32;
    assert!(
        checked > 5 * least && refused > least,
        "{checked} {refused}"
    );
    assert!(cleared > 3 * least as usize, "{cleared}");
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
        files.file(&format!("versions/{}-{n:032x}/manifest.json", n + 1), b"{");
    }
    let store = FakeStore::on(&files);
    let id = a_version(1, "0");
    for request in [
        played(),
        format!(r#"{{"verb":"trim","app":"{APP}","room":{ROOM}}}"#),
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
        let request = format!(
            r#"{{"verb":"delete-version","app":"{APP}","version":"{}-{n:032x}"}}"#,
            n + 1
        );
        ask(&store, &one_save(), &request, NOON)
    };
    let answer = delete(5_000);
    assert_eq!(answer["status"], "ok");
    assert_eq!(answer["left_out"]["versions"], true);
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":{ROOM}}}"#);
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
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":0}}"#);
    let delete =
        |id: &str| format!(r#"{{"verb":"delete-version","app":"{APP}","version":"{id}"}}"#);
    for (request, status, left) in [
        // Nothing goes by itself: that may free nothing.
        (trim, "no-space", 6),
        (delete(oldest), "ok", 5),
        (delete(&deleted), "ok", 5),
    ] {
        let store = FakeStore::on(&filled.seen)
            .full()
            .with_space(1_000 * GIB, 0);
        let answer = ask(&store, &app, &request, NOON + 90 * DAY);
        assert_eq!(answer["status"], status, "{request}");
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
    let room = 5 * bytes;
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":{room}}}"#);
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
    let one = a_version(1, "01");
    for after in 0..=5 {
        store.seen.cut_list("versions", after);
        for request in [
            played(),
            format!(r#"{{"verb":"trim","app":"{APP}","room":0}}"#),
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
fn a_new_version_is_above_those_that_cannot_be_read() {
    for (closed, bad) in [(1, false), (3, false), (5, false), (1, true), (5, true)] {
        let app = one_save();
        let store = FakeStore::new();
        if bad {
            let path = format!("versions/{}/manifest.json", a_version(7, "f"));
            store.seen.file(&path, b"{");
        }
        for n in 3..8 {
            save(&app, "save", "main", "slot1", n, "more");
            ask(&store, &app, &played(), NOON);
        }
        let told = |answer: &Value| {
            let versions = answer["versions"].as_array().expect("versions");
            let sound = versions.iter().filter(|v| v["damaged"] != true);
            let ids = sound.map(|v| v["version"].as_str().expect("id").to_owned());
            ids.collect::<Vec<_>>()
        };
        let there = told(&ask(&store, &app, &trim(), NOON));
        assert_eq!(there.len(), 5);
        let path = |id: &String| format!("versions/{id}/manifest.json");
        let hidden: Vec<_> = there[..closed].iter().map(path).collect();
        hidden.iter().for_each(|path| store.seen.close(path));
        save(&app, "save", "main", "slot1", 8, "new");
        let answer = ask(&store, &app, &played(), NOON);
        assert_eq!(made(&answer), ["ok"]);
        assert_eq!(answer["cleared"], json!([]));
        let new = answer["made"][0]["version"].as_str().expect("id");
        let highest = version_number(&there[0]).expect("n");
        assert_eq!(version_number(new), Some(highest + 1), "{closed} {bad}");
        assert_eq!(manifest(&store, new).n, highest + 1);
        hidden.iter().for_each(|path| store.seen.mend(path));
        // It is the newest, also for the runs that follow.
        let after = told(&ask(&store, &app, &trim(), NOON));
        assert_eq!(after[0], new, "{closed} {bad}");
        assert_eq!(after[1..], there[..4], "the count takes the oldest");
        save(&app, "save", "main", "slot1", 9, "newer");
        assert_eq!(told(&ask(&store, &app, &played(), NOON))[1], new);
    }
}

/// Two bad days: first three manifests cannot be read, later only the one that was made then.
#[test]
fn the_newest_stays_after_two_episodes_of_a_bad_disk() {
    let app = one_save();
    let store = FakeStore::new();
    let mut run = {
        let mut n = 2;
        let (app, store) = (app.clone(), &store);
        move || {
            n += 1;
            save(&app, "save", "main", "slot1", n, "more");
            let answer = ask(store, &app, &played(), NOON);
            answer["made"][0]["version"]
                .as_str()
                .expect("id")
                .to_owned()
        }
    };
    let path = |id: &String| format!("versions/{id}/manifest.json");
    let three: Vec<_> = (0..3).map(|_| path(&run())).collect();
    three.iter().for_each(|path| store.seen.close(path));
    let seventh = run();
    three.iter().for_each(|path| store.seen.mend(path));
    store.seen.close(&path(&seventh));
    let eighth = run();
    store.seen.mend(&path(&seventh));
    let both = [&seventh, &eighth].map(|id| version_number(id));
    assert_eq!(both, [Some(4), Some(5)]);
    let trim = format!(r#"{{"verb":"trim","app":"{APP}","room":0}}"#);
    let answer = ask(&store, &app, &trim, NOON);
    assert_eq!(answer["versions"].as_array().map(Vec::len), Some(1));
    assert_eq!(answer["versions"][0]["version"], json!(eighth));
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
        let first = a_version(1, "01");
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
                let first = a_version(1, "01");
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
