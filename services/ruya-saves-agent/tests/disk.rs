//! The program itself on real folders: a request on standard input, a home and a store made as the unit
//! makes them. What only Linux has (links, FIFOs, modes, the disk's free space) runs there.

use std::ffi::OsStr;
use std::fs;
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde_json::{json, Value};

const APP: &str = "org.example.Game";

struct Home {
    tmp: tempfile::TempDir,
}

impl Home {
    /// A home with nothing in it.
    fn new() -> Home {
        let tmp = tempfile::tempdir().expect("tmp");
        Home { tmp }
    }

    /// A home with the app's folder and its store, which systemd makes.
    fn with_app() -> Home {
        let home = Home::new();
        fs::create_dir_all(home.app()).expect("mkdir");
        fs::create_dir_all(home.store()).expect("mkdir");
        home
    }

    fn app(&self) -> PathBuf {
        self.tmp.path().join(".var/app").join(APP)
    }

    fn store(&self) -> PathBuf {
        let stores = self.tmp.path().join(".local/state/ruyaos/saves");
        stores.join(APP)
    }

    /// A file in the app's folder.
    fn file(&self, path: &str, bytes: &[u8]) {
        let path = self.app().join(path);
        fs::create_dir_all(path.parent().expect("parent")).expect("mkdir");
        fs::write(path, bytes).expect("write");
    }

    /// The lines of an answer to `request`, with `state` as the unit's `STATE_DIRECTORY`.
    fn ask_with(&self, request: &str, state: Option<&OsStr>) -> Vec<Value> {
        ask_in(Some(self.tmp.path()), request, state)
    }

    fn ask(&self, request: &str) -> Value {
        let mut lines = self.ask_with(request, Some(self.store().as_os_str()));
        assert_eq!(lines.len(), 1);
        lines.remove(0)
    }

    fn version(&self, reason: &str) -> Value {
        let block = r#""room":1000000000,"block":true"#;
        self.ask(&format!(
            r#"{{"verb":"version","app":"{APP}","reason":"{reason}","clock_trusted":true,{block}}}"#
        ))
    }

    /// The folder of the version `at` of an answer.
    fn folder(&self, answer: &Value, at: usize) -> PathBuf {
        let id = answer["versions"][at]["version"].as_str().expect("id");
        self.store().join("versions").join(id)
    }
}

/// The lines of the agent's answer to `request` in the home `home`.
fn ask_in(home: Option<&Path>, request: &str, state: Option<&OsStr>) -> Vec<Value> {
    let mut command = Command::new(env!("CARGO_BIN_EXE_ruya-saves-agent"));
    match home {
        Some(home) => command.env("HOME", home),
        None => command.env_remove("HOME"),
    };
    match state {
        Some(state) => command.env("STATE_DIRECTORY", state),
        None => command.env_remove("STATE_DIRECTORY"),
    };
    command.stdin(Stdio::piped()).stdout(Stdio::piped());
    let mut child = command.spawn().expect("the agent starts");
    let mut stdin = child.stdin.take().expect("stdin");
    // A request that is too long is not read to its end.
    let _ = stdin.write_all(request.as_bytes());
    drop(stdin);
    let output = child.wait_with_output().expect("it ends");
    assert!(output.status.success(), "{request}: {output:?}");
    let text = String::from_utf8(output.stdout).expect("text");
    let lines = text.lines();
    lines.map(|l| serde_json::from_str(l).expect(l)).collect()
}

fn entries(folder: &Path) -> Vec<String> {
    let entries = fs::read_dir(folder).expect("a folder");
    let name = |e: std::io::Result<fs::DirEntry>| e.expect("entry").file_name();
    let mut names: Vec<_> = entries
        .map(|e| name(e).into_string().expect("text"))
        .collect();
    names.sort();
    names
}

#[test]
fn a_version_is_made_listed_kept_and_deleted() {
    let home = Home::with_app();
    home.file("data/save.dat", b"progress");
    home.file("config/deep/game.ini", b"volume=3");
    let answer = home.version("kept");
    assert_eq!(answer["made"][0]["status"], "ok", "{answer}");
    let version = home.folder(&answer, 0);
    assert_eq!(entries(&version), ["config", "data", "manifest.json"]);
    assert_eq!(
        fs::read(version.join("data/save.dat")).expect("read"),
        b"progress"
    );
    assert_eq!(
        fs::read(version.join("config/deep/game.ini")).expect("read"),
        b"volume=3"
    );
    let list = |home: &Home| home.ask_with(r#"{"verb":"list"}"#, None);
    let lines = list(&home);
    assert_eq!((lines.len(), &lines[0]["app"]), (2, &json!(APP)));
    assert_eq!(lines[0]["games"][0]["changed"], false);
    home.file("data/save.dat", b"more progress");
    assert_eq!(list(&home)[0]["games"][0]["changed"], true);
    // The app writes on; the version has what was.
    assert_eq!(
        fs::read(version.join("data/save.dat")).expect("read"),
        b"progress"
    );
    // The other verbs do not look at the app's folder.
    fs::remove_dir_all(home.app()).expect("remove");
    let id = answer["versions"][0]["version"].as_str().expect("id");
    let set = format!(
        r#"{{"verb":"set-kept","app":"{APP}","version":"{id}","kept":false,"clock_trusted":true}}"#
    );
    assert_eq!(home.ask(&set)["versions"][0]["kept"], false);
    let delete = format!(
        r#"{{"verb":"delete-version","app":"{APP}","version":"{id}","clock_trusted":true}}"#
    );
    assert_eq!(home.ask(&delete)["status"], "ok");
    assert_eq!(
        entries(&home.store().join("versions")),
        Vec::<String>::new()
    );
    assert_eq!(home.version("kept")["status"], "not-found");
}

#[test]
fn a_list_works_in_a_new_home() {
    let list = r#"{"verb":"list"}"#;
    let nothing = [json!({"end": true, "apps": 0, "left_out": false})];
    let home = Home::new();
    assert_eq!(home.ask_with(list, None), nothing);
    // The unit shows an empty tree when neither folder is there: the home itself is missing then.
    let missing = home.tmp.path().join("home/ruya-p1");
    assert_eq!(ask_in(Some(&missing), list, None), nothing);
    assert_eq!(ask_in(None, list, None), nothing);
}

#[test]
fn without_its_store_nothing_is_written() {
    let home = Home::with_app();
    home.file("data/save.dat", b"progress");
    let request = format!(
        r#"{{"verb":"version","app":"{APP}","reason":"kept","room":1000000000,"block":true,"clock_trusted":true}}"#
    );
    let other = home.store().with_file_name("org.example.Other");
    fs::create_dir(&other).expect("mkdir");
    let two = format!("{0}:{0}", home.store().display());
    let missing = home.tmp.path().join("nowhere").join(APP);
    let states = [
        None,
        Some(OsStr::new("")),
        Some(OsStr::new(APP)),
        Some(other.as_os_str()),
        Some(missing.as_os_str()),
        Some(OsStr::new(&two)),
    ];
    for state in states {
        let lines = home.ask_with(&request, state);
        assert_eq!(lines[0]["status"], "no-store", "{state:?}");
    }
    assert!(!missing.exists() && !missing.with_file_name("").exists());
    assert_eq!(entries(&home.store()), Vec::<String>::new());
    assert_eq!(entries(&other), Vec::<String>::new());
}

#[test]
fn a_bad_request_is_answered_and_does_nothing() {
    let home = Home::with_app();
    let long = " ".repeat(1 << 20);
    for request in [
        "",
        "{}",
        r#"{"verb":"trim","app":"../x","room":1000000000,"clock_trusted":true}"#,
        &long,
    ] {
        assert_eq!(home.ask(request)["status"], "bad-request");
    }
}

#[cfg(target_os = "linux")]
mod linux {
    use super::*;
    use std::os::unix::fs::{symlink, PermissionsExt as _};
    use std::sync::atomic::{AtomicBool, Ordering};

    fn mode(path: &Path) -> u32 {
        fs::metadata(path).expect("stat").permissions().mode() & 0o7777
    }

    #[test]
    fn an_automatic_version_counts_and_is_private() {
        let home = Home::with_app();
        home.file("data/run.sh", b"#!/bin/sh");
        let source = home.app().join("data/run.sh");
        fs::set_permissions(&source, fs::Permissions::from_mode(0o755)).expect("chmod");
        fs::hard_link(&source, home.app().join("data/second")).expect("link");
        let answer = home.version("played");
        let status = &answer["made"][0]["status"];
        if status == "no-space" {
            // This disk has less than 2 GiB free.
            return;
        }
        assert_eq!(status, "ok", "{answer}");
        let version = home.folder(&answer, 0);
        assert_eq!(entries(&version.join("data")), ["run.sh", "second"]);
        assert_eq!(mode(&version), 0o700);
        assert_eq!(mode(&version.join("data")), 0o700);
        assert_eq!(mode(&version.join("data/run.sh")), 0o600);
        let manifest = fs::read_to_string(version.join("manifest.json")).expect("read");
        assert!(manifest.contains(r#""mode":493"#), "{manifest}");
        let trim = home.ask(&format!(
            r#"{{"verb":"trim","app":"{APP}","room":1000000000,"clock_trusted":true}}"#
        ));
        assert_eq!(
            (&trim["status"], &trim["cleared"]),
            (&json!("ok"), &json!([]))
        );
        let reasons = [&home.version("crashed")["made"][0]["status"]].map(Value::clone);
        assert_eq!(reasons, ["unchanged"]);
        // No room: told once, by a file in the store. The version's folder begins with its number.
        assert!(version.ends_with(answer["versions"][0]["version"].as_str().expect("id")));
        assert!(entries(&home.store().join("versions"))[0].starts_with("1-"));
        let found = |room: u64| {
            home.ask(&format!(
                r#"{{"verb":"version","app":"{APP}","reason":"found","room":{room},"clock_trusted":true}}"#
            ))
        };
        for told in [true, false] {
            home.file("data/run.sh", format!("written, {told}").as_bytes());
            let answer = found(0);
            assert_eq!(answer["made"][0]["status"], "saves-full", "{answer}");
            assert_eq!(
                (&answer["full"], &answer["full_new"]),
                (&json!(true), &json!(told))
            );
            assert_eq!(entries(&home.store()), ["full", "versions"]);
        }
        let list = home.ask_with(r#"{"verb":"list"}"#, None);
        assert_eq!(list[0]["full"], true);
        assert!(list[1]["limit"].as_u64().is_some_and(|limit| limit > 0));
        let skip = format!(r#"{{"verb":"list","skip":["{APP}"]}}"#);
        assert_eq!(home.ask_with(&skip, None).len(), 1);
        let answer = found(1_000_000_000);
        assert_eq!(answer["made"][0]["status"], "ok", "{answer}");
        assert_eq!(answer["full"], false);
        assert_eq!(entries(&home.store()), ["versions"]);
        assert_eq!(entries(&home.store().join("versions")).len(), 2);
    }

    #[test]
    fn no_link_is_followed_in_the_apps_folder() {
        let home = Home::with_app();
        let secret = home.tmp.path().join("secret");
        fs::create_dir(&secret).expect("mkdir");
        fs::write(secret.join("key"), "secret").expect("write");
        home.file("data/save.dat", b"progress");
        symlink(&secret, home.app().join("data/folder")).expect("link");
        symlink(secret.join("key"), home.app().join("data/file")).expect("link");
        symlink(&secret, home.app().join("config")).expect("link");
        let made = Command::new("mkfifo")
            .arg(home.app().join("data/fifo"))
            .status();
        assert!(made.expect("mkfifo").success());
        // `config` cannot be read, so the block is not whole; without it there is one file.
        assert_eq!(home.version("kept")["made"][0]["status"], "too-large");
        fs::remove_file(home.app().join("config")).expect("remove");
        let answer = home.version("kept");
        assert_eq!(answer["made"][0]["status"], "ok", "{answer}");
        let version = home.folder(&answer, 0);
        assert_eq!(entries(&version.join("data")), ["save.dat"]);

        // The app's folder itself is a link to another app's.
        fs::rename(home.app(), home.app().with_file_name("org.example.Other")).expect("move");
        symlink("org.example.Other", home.app()).expect("link");
        assert_eq!(home.version("kept")["status"], "failed");
        let lines = home.ask_with(r#"{"verb":"list"}"#, None);
        assert_eq!(
            (&lines[0]["app"], &lines[0]["games"]),
            (&json!(APP), &json!([]))
        );
        assert_eq!(lines[0]["left_out"]["unreadable"], true);
    }

    /// Closes a folder to its owner, and opens it again so that the test's folder can be removed.
    struct Closed(PathBuf);

    impl Closed {
        fn new(path: PathBuf) -> Closed {
            fs::set_permissions(&path, fs::Permissions::from_mode(0o000)).expect("chmod");
            Closed(path)
        }
    }

    impl Drop for Closed {
        fn drop(&mut self) {
            let _ = fs::set_permissions(&self.0, fs::Permissions::from_mode(0o700));
        }
    }

    /// (Not as root, whom no mode keeps out.)
    #[test]
    fn a_game_whose_saves_cannot_be_read_gets_no_version() {
        let home = Home::with_app();
        let slot = |kind: &str, n: u32| {
            let data = format!("write {n}");
            let sha256 = ruya_play_format::sha256_hex(data.as_bytes());
            let size = data.len();
            let write = format!(r#"{{"n":{n},"saved_at":5,"size":{size},"sha256":"{sha256}""#);
            let compat = if kind == "states" {
                r#","compat":"core-1""#
            } else {
                ""
            };
            let json = format!(r#"{{"format":1,"current":{write}{compat}}}}}"#);
            home.file(&format!("data/{kind}/main/one/data-{n}"), data.as_bytes());
            home.file(&format!("data/{kind}/main/one/slot.json"), json.as_bytes());
        };
        slot("saves", 1);
        slot("states", 1);
        let request = format!(
            r#"{{"verb":"version","app":"{APP}","reason":"kept","game":"main","room":1000000000,"clock_trusted":true}}"#
        );
        let answer = home.ask(&request);
        assert_eq!(answer["made"][0]["status"], "ok", "{answer}");
        assert_eq!(
            answer["versions"][0]["slots"].as_array().map(Vec::len),
            Some(2)
        );
        for folder in ["data/saves/main", "data/saves"] {
            let _closed = Closed::new(home.app().join(folder));
            slot("states", 2);
            let answer = home.ask(&request);
            assert_eq!(
                answer["made"][0]["status"], "unreadable",
                "{folder}: {answer}"
            );
            assert_eq!(answer["left_out"]["unreadable"], true);
        }
        let answer = home.ask(&request);
        assert_eq!(answer["made"][0]["status"], "ok", "{answer}");
    }

    /// One slot whose data nobody may read, beside a sound one and things that are no slots.
    #[test]
    fn a_save_that_cannot_be_read_costs_its_slot_alone() {
        let home = Home::with_app();
        for slot in ["one", "two"] {
            let sha256 = ruya_play_format::sha256_hex(slot.as_bytes());
            let json = format!(
                r#"{{"format":1,"current":{{"n":1,"saved_at":5,"size":3,"sha256":"{sha256}"}}}}"#
            );
            let at = format!("data/saves/main/{slot}");
            home.file(&format!("{at}/data-1"), slot.as_bytes());
            home.file(&format!("{at}/slot.json"), json.as_bytes());
        }
        home.file("data/states", b"no folder");
        let odd = std::os::unix::ffi::OsStrExt::from_bytes(b"\xff");
        let odd: &OsStr = odd;
        fs::create_dir(home.app().join("data/saves/main").join(odd)).expect("mkdir");
        let request = format!(
            r#"{{"verb":"version","app":"{APP}","reason":"played","room":1000000000,"clock_trusted":true}}"#
        );
        let slots = |answer: &Value| {
            let line = &answer["versions"][0];
            let slots = line["slots"].as_array().expect("slots").iter();
            let names: Vec<_> = slots.map(|s| s["slot"].to_string()).collect();
            (names.join(" "), line["slots_left_out"].clone())
        };
        {
            let _closed = Closed::new(home.app().join("data/saves/main/one/data-1"));
            let answer = home.ask(&request);
            assert_eq!(answer["made"][0]["status"], "ok", "{answer}");
            assert_eq!(answer["left_out"]["unreadable"], false);
            assert_eq!(slots(&answer), (r#""two""#.to_owned(), 1.into()));
            assert!(!home.folder(&answer, 0).join("data/saves/main/one").exists());
            let again = home.ask(&request);
            assert_eq!(again["made"][0]["status"], "unchanged", "{again}");
        }
        let answer = home.ask(&request);
        assert_eq!(answer["made"][0]["status"], "ok", "{answer}");
        assert_eq!(slots(&answer), (r#""one" "two""#.to_owned(), 0.into()));
    }

    #[test]
    fn no_link_is_followed_in_the_store() {
        let home = Home::with_app();
        home.file("data/save.dat", b"progress");
        let elsewhere = home.tmp.path().join("elsewhere");
        fs::create_dir(&elsewhere).expect("mkdir");
        fs::write(elsewhere.join("precious"), "mine").expect("write");
        symlink(&elsewhere, home.store().join("versions")).expect("link");
        assert_eq!(home.version("kept")["status"], "failed");
        assert_eq!(entries(&elsewhere), ["precious"]);
        fs::remove_file(home.store().join("versions")).expect("remove");
        // A folder left by a cut run is removed with its links, not what they name.
        let left = home
            .store()
            .join("versions")
            .join(format!("7-{}", "a".repeat(32)));
        fs::create_dir_all(&left).expect("mkdir");
        symlink(&elsewhere, left.join("data")).expect("link");
        let answer = home.version("kept");
        assert_eq!(answer["made"][0]["status"], "ok", "{answer}");
        assert!(!left.exists());
        assert_eq!(entries(&elsewhere), ["precious"]);
        // The store itself is a link.
        fs::rename(home.store(), home.tmp.path().join("moved")).expect("move");
        symlink("../../../../moved", home.store()).expect("link");
        assert_eq!(home.version("kept")["status"], "no-store");
    }

    /// Ends the writer below also when an assertion fails.
    struct Stop<'a>(&'a AtomicBool);

    impl Drop for Stop<'_> {
        fn drop(&mut self) {
            self.0.store(true, Ordering::Relaxed);
        }
    }

    /// The versions there, each of one moment: `a` is always written just before `b`.
    fn assert_no_mixed_version(home: &Home) {
        let versions = home.store().join("versions");
        for id in entries(&versions) {
            let data = versions.join(id).join("data");
            let n = |name: &str| {
                let text = fs::read_to_string(data.join(name)).expect("a file");
                // Between its truncation and its write a file is empty: that is a moment too.
                (!text.is_empty()).then(|| text.parse::<u32>().expect("a number"))
            };
            if let (Some(a), Some(b)) = (n("a"), n("b")) {
                assert!(a == b || a == b + 1, "{a} and {b}");
            }
        }
    }

    #[test]
    fn a_folder_that_changes_the_whole_time_never_gives_a_mixed_version() {
        let home = Home::with_app();
        let write = |n: u32| {
            for name in ["a", "b"] {
                home.file(&format!("data/{name}"), format!("{n:08}").as_bytes());
            }
        };
        write(0);
        let stop = AtomicBool::new(false);
        std::thread::scope(|scope| {
            scope.spawn(|| {
                for n in 1.. {
                    if stop.load(Ordering::Relaxed) {
                        break;
                    }
                    write(n);
                    // Now and then a moment without a write, in which a version is made.
                    if n % 50 == 0 {
                        std::thread::sleep(std::time::Duration::from_millis(20));
                    }
                }
            });
            let _stop = Stop(&stop);
            for _ in 0..60 {
                let answer = home.version("kept");
                match answer["made"][0]["status"].as_str() {
                    Some("ok" | "unchanged" | "changed") => {}
                    Some("kept-full") => {
                        let id = answer["versions"][0]["version"].as_str().expect("id");
                        home.ask(&format!(
                            r#"{{"verb":"delete-version","app":"{APP}","version":"{id}","clock_trusted":true}}"#
                        ));
                    }
                    other => panic!("{other:?}: {answer}"),
                }
                assert_no_mixed_version(&home);
            }
        });
        // Once it is still there is a version of what it has.
        let status = home.version("played")["made"][0]["status"].take();
        assert!(status == "ok" || status == "unchanged", "{status}");
        assert_no_mixed_version(&home);
    }
}
