//! The classifier's lists against the baseline, the global override against the classifier, and
//! the first-party apps against the classifier (ADR-048 A15 amendment (b), (f), (g), (i), (n);
//! (o); RUY-1482, RUY-1512, RUY-2219, RUY-2223).

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

use ruya_flatpak::escape::{
    filesystem_escapes, floor, negations, nested_grants, FlatpakToken, FLATPAK_TOKENS,
    GLOBAL_DENIES, RUN_DATA_RO, RUN_KEEP,
};

fn baseline() -> serde_json::Value {
    serde_json::from_str(include_str!("../../../image/security-baseline.json")).unwrap()
}

/// The `field` of every entry of the baseline's list `key`, in file order.
fn listed(key: &str, field: &str) -> Vec<String> {
    baseline()[key]
        .as_array()
        .unwrap_or_else(|| panic!("security-baseline.json has no list {key}"))
        .iter()
        .map(|e| e[field].as_str().unwrap().to_owned())
        .collect()
}

#[test]
fn the_keep_lists_and_the_denies_are_the_baselines() {
    assert_eq!(listed("flatpak_run_keep", "path"), RUN_KEEP);
    assert_eq!(listed("flatpak_run_data_ro", "path"), RUN_DATA_RO);
    assert_eq!(listed("flatpak_global_denies", "token"), GLOBAL_DENIES);
}

/// The measurement table (amendment (i)): the baseline's `flatpak_tokens` (`stored` null when
/// Flatpak refuses the token), measured on `flatpak_tokens_version`, a version "X.Y.Z" as
/// `flatpak --version` prints it.
#[test]
fn the_flatpak_tokens_are_the_baselines() {
    let base = baseline();
    let tokens: Vec<(String, Option<String>)> = base["flatpak_tokens"]
        .as_array()
        .expect("security-baseline.json has no list flatpak_tokens")
        .iter()
        .map(|e| {
            (
                e["token"].as_str().unwrap().to_owned(),
                e["stored"].as_str().map(str::to_owned),
            )
        })
        .collect();
    let ours: Vec<(String, Option<String>)> = FLATPAK_TOKENS
        .iter()
        .map(|t| (t.token.to_owned(), t.stored.map(str::to_owned)))
        .collect();
    assert_eq!(tokens, ours);
    let version = base["flatpak_tokens_version"].as_str().unwrap();
    let parts: Vec<&str> = version.split('.').collect();
    assert!(
        parts.len() == 3
            && parts
                .iter()
                .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit())),
        "flatpak_tokens_version {version:?} is no X.Y.Z"
    );
}

/// Whether the bare token `t` escapes in both `ro` and `rw` mode.
fn escapes_always(t: &str) -> bool {
    filesystem_escapes(&format!("{t}:ro")) && filesystem_escapes(&format!("{t}:rw"))
}

/// Amendment (i) point 3: the global's filesystem denies are the classifier's projection onto
/// Flatpak's bare tokens, in the form Flatpak stores each. `filesystem_escapes` does not look the
/// global up, so this is no circle.
#[test]
fn global_is_the_classifiers_projection() {
    let denied: BTreeSet<&str> = GLOBAL_DENIES
        .iter()
        .filter_map(|t| t.strip_prefix("--nofilesystem="))
        .collect();
    let named = |t: &str| -> Option<&FlatpakToken> { FLATPAK_TOKENS.iter().find(|f| f.token == t) };
    // A stored form is itself a token of the table, stored as itself.
    for t in &FLATPAK_TOKENS {
        if let Some(stored) = t.stored {
            assert_eq!(
                named(stored).and_then(|s| s.stored),
                Some(stored),
                "{}: stored as {stored}, which the table does not store as itself",
                t.token
            );
        }
    }
    // Every accepted token that escapes in both modes is in the global, as Flatpak stores it.
    for t in &FLATPAK_TOKENS {
        if let Some(stored) = t.stored {
            assert_eq!(
                denied.contains(stored),
                escapes_always(t.token),
                "{}: --nofilesystem={stored} is in the global exactly when {} escapes ro and rw",
                t.token,
                t.token
            );
        }
    }
    // Every --nofilesystem= entry is an accepted token, stored as itself, that escapes that way.
    for d in &denied {
        assert_eq!(
            named(d).and_then(|t| t.stored),
            Some(*d),
            "--nofilesystem={d} is no token Flatpak accepts and stores as itself"
        );
        assert!(
            escapes_always(d),
            "--nofilesystem={d} does not escape in ro and rw mode"
        );
    }
    // No refused token is in the global.
    for t in FLATPAK_TOKENS.iter().filter(|t| t.stored.is_none()) {
        assert!(
            !denied.contains(t.token),
            "the refused {} is in the global",
            t.token
        );
    }
}

fn repo() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

/// A Flatpak manifest's `finish-args` as the metadata keyfile `flatpak build-finish` writes from
/// them: the arguments the floor reads (`--filesystem`, `--socket`, `--talk-name`, `--own-name`).
fn metadata_of(finish_args: &[serde_json::Value]) -> String {
    let (mut files, mut sockets, mut bus) = (String::new(), String::new(), String::new());
    for arg in finish_args.iter().filter_map(|a| a.as_str()) {
        let Some((option, value)) = arg.split_once('=') else {
            continue;
        };
        match option {
            "--filesystem" => files.push_str(&format!("{value};")),
            "--socket" => sockets.push_str(&format!("{value};")),
            "--talk-name" => bus.push_str(&format!("{value}=talk\n")),
            "--own-name" => bus.push_str(&format!("{value}=own\n")),
            _ => {}
        }
    }
    format!("[Context]\nfilesystems={files}\nsockets={sockets}\n\n[Session Bus Policy]\n{bus}")
}

/// Every first-party manifest (a `samples/<app>/*.json` or `apps/<app>/*.json` with `finish-args`;
/// the app template, T-252, lands in samples too; the apps, RUY-1408) asks for nothing the floor
/// negates, the global's tokens included (amendment (i) point 4), and for no folder together with
/// something below it (amendment (o) point 6).
#[test]
fn the_first_party_apps_pass_unnegated() {
    let mut seen = Vec::new();
    let mut dirs: Vec<PathBuf> = ["samples", "apps"]
        .iter()
        .flat_map(|top| std::fs::read_dir(repo().join(top)).unwrap())
        .map(|e| e.unwrap().path())
        .filter(|p| p.is_dir())
        .collect();
    dirs.sort();
    for dir in dirs {
        for file in std::fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()) {
            if file.extension().and_then(|e| e.to_str()) != Some("json") {
                continue;
            }
            let text = std::fs::read_to_string(&file).unwrap();
            let Ok(manifest) = serde_json::from_str::<serde_json::Value>(&text) else {
                continue;
            };
            let Some(args) = manifest["finish-args"].as_array() else {
                continue;
            };
            let withdrawn = floor(&metadata_of(args)).unwrap();
            assert!(withdrawn.is_empty(), "{}: {withdrawn:?}", file.display());
            let nested = nested_grants(&metadata_of(args)).unwrap();
            assert_eq!(nested, None, "{}", file.display());
            seen.push(file);
        }
    }
    // Control: HelloGame and HelloRunner were read, and the ROM Manager's (RUY-1408, built by RUY-1643).
    assert!(seen.len() >= 3, "manifests read: {seen:?}");
    assert!(
        seen.iter()
            .any(|f| f.ends_with("apps/rom-manager/org.ruyaos.RomManager.json")),
        "the ROM Manager's manifest was not read: {seen:?}"
    );
}

/// The ROM Manager plays the kit's cues (ADR-015 A4.6, RUY-1785): its one grant for sound is
/// `--socket=pulseaudio`, which the classifier keeps and the baseline's global denies do not
/// take away; nothing else for sound (no PipeWire socket, no pulse folder, no sound device).
#[test]
fn the_rom_manager_asks_pulseaudio_only_for_sound() {
    let path = repo().join("apps/rom-manager/org.ruyaos.RomManager.json");
    let manifest: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
    let args = manifest["finish-args"].as_array().unwrap();
    let sound: Vec<&str> = args
        .iter()
        .filter_map(|a| a.as_str())
        .filter(|a| {
            ["pulse", "pipewire", "snd", "alsa", "audio"]
                .iter()
                .any(|w| a.contains(w))
                || *a == "--device=all"
        })
        .collect();
    assert_eq!(sound, ["--socket=pulseaudio"]);
    assert!(floor(&metadata_of(args)).unwrap().is_empty());
    let denies = listed("flatpak_global_denies", "token");
    assert!(
        !denies.iter().any(|t| t.contains("pulseaudio")),
        "{denies:?}"
    );
}

/// The control of the conversion above: an escape in the finish-args is caught.
#[test]
fn an_escape_in_finish_args_is_caught() {
    let args: Vec<serde_json::Value> = [
        "--filesystem=xdg-run/dbus-1",
        "--talk-name=org.freedesktop.*",
    ]
    .iter()
    .map(|a| serde_json::Value::from(*a))
    .collect();
    assert_eq!(
        negations(&metadata_of(&args)).unwrap(),
        vec![
            "--no-talk-name=org.freedesktop.*".to_owned(),
            "--nofilesystem=xdg-run/dbus-1".to_owned()
        ]
    );
}
