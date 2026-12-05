//! The classifier's lists against the baseline, and the first-party apps against the classifier
//! (ADR-048 A15 amendment (b), (f), (g); RUY-1482).

use std::path::{Path, PathBuf};

use ruya_flatpak::escape::{negations, GLOBAL_DENIES, RUN_DATA_RO, RUN_KEEP};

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

/// Every first-party manifest (a `samples/<app>/*.json` with `finish-args`; the app template,
/// T-252, lands there too) asks for nothing the floor negates.
#[test]
fn the_first_party_apps_pass_unnegated() {
    let mut seen = Vec::new();
    let mut dirs: Vec<PathBuf> = std::fs::read_dir(repo().join("samples"))
        .unwrap()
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
            let floor = negations(&metadata_of(args)).unwrap();
            assert!(floor.is_empty(), "{}: {floor:?}", file.display());
            seen.push(file);
        }
    }
    // Control: HelloGame and HelloRunner were read.
    assert!(seen.len() >= 2, "manifests read: {seen:?}");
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
