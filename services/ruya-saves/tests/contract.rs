//! The interface ruya-saves serves is the one in api/dbus/org.ruyaos.Saves1.xml, its records have exactly the
//! documented keys, and the image's tables name what it calls and sends.

use std::collections::BTreeSet;

use ruya_contract_test::unit_files::repo_file;
use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, member_annotations, quoted_values,
    read_contract, record_signatures,
};
use ruya_saves::catalogue::Game;
use ruya_saves::dbus::SavesIface;
use ruya_saves::jobs::{reason, Jobs, Kind};
use ruya_saves::records;
use ruya_saves::service::{AppView, Saves, Summary};
use ruya_saves_format::answer::{SaveLine, Slot, Status as Word, Version};
use ruya_saves_format::manifest::{Reason, SlotRecord};
use ruya_saves_format::slot::SlotKind;
use zbus::zvariant::OwnedValue;

const FILE: &str = "org.ruyaos.Saves1.xml";

#[test]
fn saves1_matches_the_contract() {
    assert_serves(
        FILE,
        &SavesIface::new(Saves::new(String::new()), false),
        &[],
    );
    assert_interfaces_are(FILE, &["org.ruyaos.Saves1"]);
}

fn game(full: bool) -> Game {
    let text = |s: &str| full.then(|| s.to_owned());
    Game {
        id: "0".repeat(32),
        app: "org.example.A".to_owned(),
        name: text("main"),
        title: text("Lanternfall"),
        system: text("snes"),
        saves: 1,
        states: 2,
        bytes: 3,
        changed: 4,
        versions: 5,
        versions_bytes: 6,
        deleted: full,
        deleted_until: full.then_some(7),
        too_large: false,
        unreadable: false,
        states_left_out: false,
    }
}

fn slot_record(full: bool) -> SlotRecord {
    let text = || full.then(|| "Harbour".to_owned());
    SlotRecord {
        kind: SlotKind::Save,
        slot: "slot1".to_owned(),
        title: text(),
        progress: text(),
        saved_at: 1,
        size: 2,
        play_seconds: 3,
        auto: false,
        compat: None,
        format_id: None,
        previous: full,
    }
}

/// Each record with everything known and with nothing: between them every documented key.
#[test]
fn the_records_have_the_documented_keys() {
    let served = |name: &str, records: [ruya_jobs::record::Dict; 2]| {
        let [all, least] = records.map(|r| record_signatures(&r));
        assert_record_served(FILE, name, &[("everything", all), ("nothing", least)]);
    };
    served(
        "Game",
        [true, false].map(|full| records::game(&game(full), false, true)),
    );
    let app = AppView {
        app: "org.example.A".to_owned(),
        bytes: 1,
        stays: 1,
        full: true,
        damaged: 1,
        interrupted: false,
        left_out: false,
        versions_unknown: false,
        running: false,
        installed: true,
    };
    served("App", [records::app(&app), records::app(&app)]);
    served(
        "Summary",
        [Some(1), None].map(|limit| {
            records::summary(&Summary {
                known: true,
                listing: false,
                bytes: 1,
                limit,
                low_disk: false,
                left_out: false,
            })
        }),
    );
    let save = |full: bool| SaveLine {
        title: full.then(|| "Harbour".into()),
        progress: full.then(|| "3 of 9".into()),
        saved_at: 1,
        size: 2,
        play_seconds: 3,
        auto: false,
        compat: None,
        format_id: None,
    };
    served(
        "Slot",
        [Some(save(true)), None].map(|save| {
            records::slot(&Slot {
                kind: SlotKind::State,
                slot: "slot1".into(),
                damaged: save.is_none(),
                newer: false,
                picture: true,
                save,
            })
        }),
    );
    let whole = Version {
        version: "7".into(),
        time: Some(1),
        reason: Some(Reason::Played),
        app_version: Some("1.0".into()),
        slots: vec![slot_record(true)].into(),
        ..Version::default()
    };
    let damaged = Version {
        version: "8".into(),
        damaged: true,
        ..Version::default()
    };
    let version = |v: &Version| records::version("org.example.A", v).expect("a record");
    served("Version", [version(&whole), version(&damaged)]);
    served(
        "VersionSlot",
        [true, false].map(|full| records::version_slot(&slot_record(full))),
    );
    let mut jobs = Jobs::default();
    let kept = jobs.add(
        Kind::Keep,
        "org.example.A",
        Some(game(true)),
        Some("7".to_owned()),
    );
    let bare = jobs.add(Kind::DeleteVersion, "org.example.A", None, None);
    let job = |n: Option<u64>| jobs.dict(n.expect("added")).expect("there");
    served("Job", [job(kept), job(bare)]);
}

/// The words a record uses are those its key's description lists.
#[test]
fn the_words_of_the_records_are_documented() {
    let xml = read_contract(FILE);
    let listed = |record: &str, key: &str| {
        let words = quoted_values(&xml, record, key).unwrap().expect("the key");
        words.into_iter().collect::<BTreeSet<String>>()
    };
    let reasons = [
        Reason::Played,
        Reason::Crashed,
        Reason::Found,
        Reason::Kept,
        Reason::BeforeRestore,
        Reason::BeforeFresh,
        Reason::Deleted,
    ];
    let served = reasons.map(|r| records::reason(r).to_owned());
    assert_eq!(listed("Version", "reason"), BTreeSet::from(served));
    // Every word of the agent, what the service says by itself, and "" of a job that did not fail.
    let words = [
        Word::Unchanged,
        Word::Empty,
        Word::TooLarge,
        Word::Unreadable,
        Word::Changed,
        Word::Damaged,
        Word::NoSpace,
        Word::SavesFull,
        Word::KeptFull,
        Word::NotFound,
        Word::Unsupported,
        Word::TooMany,
        Word::Interrupted,
        Word::NoStore,
        Word::BadRequest,
        Word::Failed,
    ];
    let mut served = BTreeSet::from(words.map(|w| reason(w).to_owned()));
    served.extend(["running".to_owned(), String::new()]);
    assert_eq!(listed("Job", "reason"), served);
}

fn table(name: &str) -> serde_json::Value {
    let text = repo_file("image/security-baseline.json");
    let baseline: serde_json::Value = serde_json::from_str(&text).unwrap();
    baseline[name].clone()
}

/// What the service calls and sends is what the image lets it, nothing more.
#[test]
fn the_images_tables_name_what_is_called_and_sent() {
    let callers = table("method_callers");
    let methods = callers["ruya-saves"]["methods"]
        .as_array()
        .expect("an entry");
    let methods: Vec<_> = methods
        .iter()
        .map(|m| (&m["destination"], &m["member"]))
        .collect();
    let want = ("org.ruyaos.Library1".into(), "InstalledApps".into());
    assert_eq!(methods, [(&want.0, &want.1)]);
    let signals = table("service_signals");
    let sent = signals.as_array().expect("a list").iter();
    let sent = sent.filter(|s| s["user"] == "ruya-saves");
    let sent: Vec<_> = sent
        .map(|s| format!("{} {}", s["destination"], s["member"]))
        .collect();
    // To the session what it runs, to the saves door what the Saves app hears (RUY-2208).
    let want = [
        ("Session1", "RunWanted"),
        ("Session1", "RunUnwanted"),
        ("Platform1", "GamesChanged"),
        ("Platform1", "JobChanged"),
    ];
    assert_eq!(
        sent,
        want.map(|(to, m)| format!("\"org.ruyaos.{to}\" \"{m}\""))
    );
}

/// The methods that only root may call: the service checks each (tests/runs.rs), and the policy denies each
/// to the shell. Those of the shell alone are never in a per-method allow-list (lint-bus-policies.ps1).
#[test]
fn the_policy_denies_the_shell_what_is_roots() {
    let marked = member_annotations(&read_contract(FILE), "org.ruyaos.Caller").unwrap();
    let of = |who: &str| -> BTreeSet<String> {
        let marked = marked.iter().filter(|(_, by)| *by == who);
        let member = |m: &String| m.trim_start_matches("org.ruyaos.Saves1.").to_owned();
        marked.map(|(m, _)| member(m)).collect()
    };
    let roots = [
        "AppEnded",
        "AppStarted",
        "Forget",
        "PutResult",
        "SignedIn",
        "TakeRun",
    ];
    assert_eq!(of("root"), BTreeSet::from(roots.map(str::to_owned)));
    assert_eq!(of("shell"), BTreeSet::from(["DeleteVersion".to_owned()]));
    let policy = repo_file("image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.Saves1.conf");
    let shell = policy
        .split("<policy user=\"ruya-shell\">")
        .nth(1)
        .expect("the shell's");
    let shell = shell.split("</policy>").next().expect("its end");
    let denied: BTreeSet<_> = shell
        .lines()
        .filter(|l| l.contains("<deny "))
        .filter_map(|l| l.split("send_member=\"").nth(1)?.split('"').next())
        .map(str::to_owned)
        .collect();
    assert_eq!(denied, of("root"));
}

/// No key of any record can hold a path of the profile: what is served is ids, counts and the app's words.
#[test]
fn a_record_says_no_folder_and_no_name_in_the_store() {
    let served = records::game(&game(true), false, true);
    let texts = served
        .values()
        .filter_map(|v: &OwnedValue| <&str>::try_from(&**v).ok());
    assert!(texts.into_iter().all(|t| t != "main"), "the folder's name");
    let version = Version {
        version: "7-0123456789abcdef0123456789abcdef".into(),
        ..Version::default()
    };
    let served = records::version("org.example.A", &version).expect("a record");
    let id = <&str>::try_from(&*served["id"]).expect("text");
    assert!(ruya_ids::valid_entry_id(id) && !id.contains("0123456789abcdef"));
}
