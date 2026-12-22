//! ADR-062: whoever keeps something per profile drops it when the profile goes, by reconciling
//! against who exists. Every unit of the image with a `StateDirectory=` says here how it does, or
//! that it keeps nothing per profile. A new one fails until its line is written.

use std::collections::{BTreeMap, BTreeSet};
use std::path::PathBuf;

use ruya_contract_test::unit_files::values;

/// A unit's per-profile state.
enum State {
    /// None; why what it keeps is the console's.
    None(&'static str),
    /// It owns the list of who exists.
    Source,
    /// Dropped when the profile goes: the file that does it, and the code there that says so.
    Reconciled(&'static str, &'static str),
}
use State::{None, Reconciled, Source};

const UNITS: &[(&str, State)] = &[
    (
        "ruya-devices.service",
        None("the console's audio levels"),
    ),
    (
        "ruya-gamedata.service",
        None("the console's one ROM collection; an import's record names who started it and goes with the last 16"),
    ),
    // The shell's part: at its start, after a delete and for each guest that leaves.
    (
        "ruya-inputd.service",
        Reconciled("shell/src/profiles/Profiles.cpp", "in->storedConsoleProfiles()"),
    ),
    (
        "ruya-library.service",
        Reconciled("services/ruya-library/src/dbus.rs", "ruya_profiles_client::follow_directory("),
    ),
    (
        "ruya-notifications.service",
        Reconciled("services/ruya-notifications/src/dbus.rs", "ruya_profiles_client::follow("),
    ),
    (
        "ruya-platform.service",
        Reconciled("services/ruya-platform/src/dbus.rs", "ruya_profiles_client::follow("),
    ),
    (
        "ruya-play.service",
        None("packages, their trust and the installs, one set for the console"),
    ),
    ("ruya-profiles.service", Source),
    // Once a minute: the play ledger's folders.
    (
        "ruya-session.service",
        Reconciled("services/ruya-session/src/dbus.rs", ".purge_except(&ids)"),
    ),
    ("ruya-store.service", None("the sources and the jobs")),
    ("ruya-update.service", None("the update's job")),
];

fn repo() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..")
}

/// The image's units with a `StateDirectory=`, drop-ins included.
fn units_with_state() -> BTreeSet<String> {
    let mut found = BTreeSet::new();
    for manager in ["system", "user"] {
        let dir = repo().join("image/rootfs/usr/lib/systemd").join(manager);
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            let name = path.file_name().unwrap().to_str().unwrap().to_owned();
            let files = if path.is_dir() {
                let drop_ins = std::fs::read_dir(&path).unwrap();
                drop_ins.map(|e| e.unwrap().path()).collect()
            } else {
                vec![path]
            };
            let keeps = |file: &PathBuf| {
                let text = std::fs::read_to_string(file).unwrap();
                !values(&text, "StateDirectory").is_empty()
            };
            if files.iter().any(keeps) {
                found.insert(name.trim_end_matches(".d").to_owned());
            }
        }
    }
    found
}

#[test]
fn every_unit_with_state_says_what_becomes_of_a_profile_s() {
    let said: BTreeMap<&str, &State> = UNITS.iter().map(|(unit, state)| (*unit, state)).collect();
    let units = units_with_state();
    let said_for: BTreeSet<String> = said.keys().map(|unit| (*unit).to_owned()).collect();
    assert_eq!(units, said_for, "units with a StateDirectory, and UNITS");
    for (unit, state) in said {
        match state {
            None(why) => assert!(!why.is_empty(), "{unit}"),
            Source => assert_eq!(unit, "ruya-profiles.service"),
            Reconciled(file, code) => {
                let text = std::fs::read_to_string(repo().join(file)).expect(file);
                assert!(text.contains(code), "{unit}: {file} has no {code}");
            }
        }
    }
}
