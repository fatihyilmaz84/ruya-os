//! The case files every reader of a slot must pass (`api/saves/cases`, its README.md), on a folder in
//! memory everywhere and on a real one: all of them on Linux, elsewhere those without a link or a FIFO.

use std::path::Path;

use ruya_contract_test::unit_files::repo_file;
use ruya_fs::{Dir, Kind};
use serde_json::Value;

use crate::files::Files;
use crate::fixture::{FakeFiles, Node};
use crate::slot::{self, Fault, Generation, SlotKind};

const FOLDER: &str = "data/saves/main/slot";

fn cases() -> Vec<Value> {
    let files = [
        repo_file("api/saves/cases/whole.json"),
        repo_file("api/saves/cases/cut.json"),
        repo_file("api/saves/cases/damaged.json"),
        repo_file("api/saves/cases/hostile.json"),
    ];
    let mut all = Vec::new();
    for text in files {
        let mut file: Value = serde_json::from_str(&text).expect("a case file is JSON");
        let cases = file["cases"].as_array_mut().expect("cases");
        assert!(!cases.is_empty());
        all.append(cases);
    }
    all
}

/// What a file of a case is, and its bytes.
fn node(entry: &Value) -> Result<Vec<u8>, Node> {
    let entry = entry.as_object().expect("an entry");
    if let Some(hex) = entry.get("hex") {
        let hex = hex.as_str().expect("hex");
        let byte = |i| u8::from_str_radix(&hex[i..i + 2], 16).expect("hex");
        return Ok((0..hex.len()).step_by(2).map(byte).collect());
    }
    let mut bytes = if let Some(text) = entry.get("text") {
        text.as_str().expect("text").as_bytes().to_vec()
    } else if let Some(json) = entry.get("json") {
        serde_json::to_vec(json).expect("json")
    } else if entry.contains_key("link") {
        return Err(Node::Link);
    } else if entry.contains_key("folder") {
        return Err(Node::Folder);
    } else {
        assert!(entry.contains_key("fifo"), "a new kind of entry: {entry:?}");
        return Err(Node::Fifo);
    };
    let pad = entry.get("pad_to").map_or(0, |n| n.as_u64().expect("n"));
    bytes.resize(bytes.len().max(pad as usize), b' ');
    Ok(bytes)
}

fn entries(case: &Value) -> Vec<(String, Result<Vec<u8>, Node>)> {
    let files = case["files"].as_object().expect("files");
    let of = |(name, entry): (&String, &Value)| (name.clone(), node(entry));
    files.iter().map(of).collect()
}

/// The library's `read`: whether the write fits is looked at before its bytes. The console never loads
/// a save, so this rule of the game's side is the test's own.
fn read_as_a_game(files: &dyn Files, kind: SlotKind, accepts: &[&str]) -> (String, Option<u64>) {
    let says = |word: &str| (word.to_owned(), None);
    match files.kind(FOLDER) {
        Ok(Some(Kind::Dir)) => {}
        _ => return says("refused"),
    }
    let found = match slot::read(files, FOLDER, kind) {
        Ok(found) => found,
        Err(Fault::Missing) => return says("missing"),
        Err(Fault::Damaged) => return says("damaged"),
        Err(Fault::Newer) => return says("unsupported"),
    };
    let fits = |g: &Generation| (g.compat.as_deref()).is_none_or(|c| accepts.contains(&c));
    if !fits(&found.current) {
        return says("unsupported");
    }
    let whole = |g: &Generation| g.is_whole(files, FOLDER, kind).expect("readable");
    if whole(&found.current) {
        return ("current".to_owned(), Some(found.current.n));
    }
    match found.previous {
        None => says("damaged"),
        Some(g) if !fits(&g) => says("unsupported"),
        Some(ref g) if whole(g) => ("previous".to_owned(), Some(g.n)),
        Some(_) => says("damaged"),
    }
}

/// What the console's list says of the slot, with the keys of a case's `list`.
fn listed(files: &dyn Files, kind: SlotKind, accepts: &[&str]) -> Value {
    if !matches!(files.kind(FOLDER), Ok(Some(Kind::Dir))) {
        return Value::Null;
    }
    let found = match slot::read(files, FOLDER, kind) {
        Ok(found) => found,
        Err(Fault::Missing) => return Value::Null,
        Err(fault) => return serde_json::json!({"damaged": fault == Fault::Damaged, "fits": false}),
    };
    let g = &found.current;
    serde_json::json!({
        "damaged": false,
        "fits": g.compat.as_deref().is_none_or(|c| accepts.contains(&c)),
        "title": g.title,
        "progress": g.progress,
        "game_title": found.game_title,
        "system": found.system,
        "saved_at": g.saved_at,
        "size": g.size,
        "play_seconds": g.play_seconds,
        "auto": g.auto,
        "compat": g.compat,
        "format_id": g.format_id,
        "picture": g.picture_in(files, FOLDER),
    })
}

fn check(case: &Value, files: &dyn Files, on: &str) {
    let name = format!("{} ({on})", case["name"].as_str().expect("name"));
    let kind = match case["kind"].as_str() {
        Some("save") => SlotKind::Save,
        Some("state") => SlotKind::State,
        other => panic!("{name}: a new kind {other:?}"),
    };
    let accepts: Vec<&str> = case["accepts"]
        .as_array()
        .map(|ids| ids.iter().map(|id| id.as_str().expect("id")).collect())
        .unwrap_or_default();
    let (read, n) = read_as_a_game(files, kind, &accepts);
    assert_eq!(Some(read.as_str()), case["read"].as_str(), "{name}");
    let data = n.map(|n| {
        let bytes = files.read(&format!("{FOLDER}/data-{n}"), 1 << 20);
        String::from_utf8(bytes.expect("the bytes")).expect("text")
    });
    assert_eq!(data.as_deref(), case["data"].as_str(), "{name}");
    let list = listed(files, kind, &accepts);
    match case["list"].as_object() {
        None => assert_eq!(list, Value::Null, "{name}"),
        Some(want) => {
            for (key, value) in want {
                // Where the two readers differ, the case says what the console's reader has.
                let value = match key.as_str() {
                    "title" => want.get("console_title").unwrap_or(value),
                    "console_title" => continue,
                    _ => value,
                };
                assert_eq!(&list[key], value, "{name}: {key}");
            }
        }
    }
}

#[test]
fn every_case_file_passes_in_memory() {
    for case in cases() {
        let files = FakeFiles::new();
        files.folder(FOLDER);
        for (name, entry) in entries(&case) {
            let path = format!("{FOLDER}/{name}");
            match entry {
                Ok(bytes) => drop(files.file(&path, &bytes)),
                Err(node) => files.put(&path, node),
            }
        }
        if case["folder"] == "link" {
            files.take_away(FOLDER);
            files.link(FOLDER);
        }
        check(&case, &files, "in memory");
    }
}

#[test]
fn every_case_file_passes_on_a_real_folder() {
    let mut ran = 0;
    let all = cases();
    for case in &all {
        let entries = entries(case);
        let special = |e: &Result<_, Node>| matches!(e, Err(Node::Link | Node::Fifo));
        let linked = case["folder"] == "link";
        if cfg!(not(unix)) && (linked || entries.iter().any(|(_, e)| special(e))) {
            continue;
        }
        let tmp = tempfile::tempdir().expect("tmp");
        let slot = tmp.path().join(FOLDER);
        let at = if linked {
            tmp.path().join("elsewhere")
        } else {
            slot.clone()
        };
        std::fs::create_dir_all(&at).expect("mkdir");
        std::fs::create_dir_all(slot.parent().expect("parent")).expect("mkdir");
        if linked {
            link("../../../elsewhere", &slot);
        }
        for (name, entry) in &entries {
            let path = at.join(name);
            match entry {
                Ok(bytes) => std::fs::write(path, bytes).expect("write"),
                Err(Node::Folder) => std::fs::create_dir(path).expect("mkdir"),
                Err(Node::Fifo) => fifo(&path),
                Err(_) => {
                    let target = case["files"][name]["link"].as_str().expect("link");
                    link(target, &path);
                }
            }
        }
        check(case, &Dir::open(tmp.path()).expect("open"), "on disk");
        ran += 1;
    }
    assert!(ran == all.len() || cfg!(not(unix)) && ran > 100, "{ran}");
}

#[cfg(unix)]
fn link(target: &str, path: &Path) {
    std::os::unix::fs::symlink(target, path).expect("symlink");
}

#[cfg(unix)]
fn fifo(path: &Path) {
    let made = std::process::Command::new("mkfifo").arg(path).status();
    assert!(made.expect("mkfifo runs").success());
}

#[cfg(not(unix))]
fn link(_target: &str, _path: &Path) {
    unreachable!("skipped here");
}

#[cfg(not(unix))]
fn fifo(_path: &Path) {
    unreachable!("skipped here");
}
