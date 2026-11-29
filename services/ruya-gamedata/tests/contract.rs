//! RUY-403: the interface ruya-gamedata serves is the one in api/dbus/org.ruyaos.GameData1.xml,
//! and the Entry record has exactly the documented keys (RUY-885).

use std::collections::HashMap;
use std::path::Path;

use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, record_signatures,
};
use ruya_gamedata::collection::Collection;
use ruya_gamedata::dbus::{entry_record, filter_of, GameDataIface};
use ruya_gamedata::index::{Filter, Index};
use ruya_gamedata::open::ViewOpener;
use ruya_gamedata::status::Status;
use ruya_systems::Systems;
use zbus::zvariant::{OwnedValue, Value};

const SYSTEMS: &str =
    "[[system]]\nid = \"psx\"\nname = \"PlayStation\"\nlibretro = \"Sony - PlayStation\"\n";
const ENTRY_A: &str = "0123456789abcdef0123456789abcdef";
const ENTRY_B: &str = "fedcba9876543210fedcba9876543210";

fn collection() -> Collection {
    let systems = Systems::parse(SYSTEMS).unwrap();
    let sha = |c: char| c.to_string().repeat(40);
    let text = format!(
        r#"{{"version": 1, "entries": [
            {{"id": "{ENTRY_A}", "system": "psx", "title": "Disc", "region": "Europe", "primary": 1,
              "members": [{{"name": "Disc.cue", "size": 120, "sha1": "{}"}},
                          {{"name": "Disc (Track 1).bin", "size": 4096, "sha1": "{}"}}]}},
            {{"id": "{ENTRY_B}", "system": "psx", "title": "Plain",
              "members": [{{"name": "Plain.bin", "size": 1, "sha1": "{}"}}]}}]}}"#,
        sha('a'),
        sha('b'),
        sha('c')
    );
    let (index, left_out) = Index::parse(&text, &systems).unwrap();
    assert!(left_out.is_empty(), "{left_out:?}");
    Collection::new(systems, Ok(index))
}

#[test]
fn gamedata1_matches_the_contract() {
    let iface = GameDataIface::new(collection(), ViewOpener::new(Path::new("/nonexistent")));
    // zvariant has no fd type off Unix: the host build does not serve OpenEntry (dbus.rs); the
    // Linux build (CI, the image) compares all three.
    let not_built: &[&str] = if cfg!(target_os = "linux") {
        &[]
    } else {
        &["OpenEntry"]
    };
    assert_serves("org.ruyaos.GameData1.xml", &iface, not_built);
    assert_interfaces_are("org.ruyaos.GameData1.xml", &["org.ruyaos.GameData1"]);
}

/// The record of an entry with a region and of one without: between them every documented key,
/// each with its signature; the record hash is the primary member's (A10 point 6).
#[test]
fn entry_records_have_the_documented_keys() {
    let c = collection();
    let page = c.entries(&Filter::default(), 0, 10).unwrap();
    let records: Vec<_> = page.iter().map(|e| entry_record(e)).collect();
    let samples: Vec<(&str, _)> = vec![
        ("an entry with a region", record_signatures(&records[0])),
        ("an entry without one", record_signatures(&records[1])),
    ];
    assert_record_served("org.ruyaos.GameData1.xml", "Entry", &samples);
    let hashes: HashMap<String, String> =
        HashMap::try_from(records[0]["hashes"].try_clone().unwrap()).unwrap();
    assert_eq!(hashes["sha1"], "b".repeat(40));
    assert!(!records[1].contains_key("region"));
}

fn dict(entries: &[(&str, Value<'static>)]) -> HashMap<String, OwnedValue> {
    entries
        .iter()
        .map(|(k, v)| {
            (
                (*k).to_owned(),
                OwnedValue::try_from(v.try_clone().unwrap()).unwrap(),
            )
        })
        .collect()
}

/// The a{sv} filter as the bus brings it: the three keys, each of its type; anything else is
/// invalid-argument.
#[test]
fn the_filter_reads_its_three_keys() {
    let c = collection();
    let take = |f: &HashMap<String, OwnedValue>| -> Vec<String> {
        let filter = filter_of(f).unwrap();
        c.entries(&filter, 0, 10)
            .unwrap()
            .into_iter()
            .map(|e| e.id.clone())
            .collect()
    };
    assert_eq!(take(&dict(&[])).len(), 2);
    assert_eq!(take(&dict(&[("system", Value::from("psx"))])).len(), 2);
    assert_eq!(
        take(&dict(&[("sha1s", Value::from(vec!["b".repeat(40)]))])),
        [ENTRY_A]
    );
    // The cue's sha1 is a member's, not the record's: it matches nothing.
    assert!(take(&dict(&[("sha1s", Value::from(vec!["a".repeat(40)]))])).is_empty());
    assert_eq!(
        take(&dict(&[("ids", Value::from(vec![ENTRY_B.to_owned()]))])),
        [ENTRY_B]
    );
    for bad in [
        dict(&[("region", Value::from("Europe"))]),
        dict(&[("system", Value::from(7u32))]),
        dict(&[("system", Value::from(vec!["psx"]))]),
        dict(&[("ids", Value::from(ENTRY_A))]),
        dict(&[("sha1s", Value::from(vec![1u32]))]),
        dict(&[("system", Value::from("PSX"))]),
    ] {
        assert_eq!(filter_of(&bad), Err(Status::InvalidArgument), "{bad:?}");
    }
}

/// CountEntries takes ListEntries' filter from the bus (same keys, same refusals, RUY-1313) and
/// counts a set once, with every member's bytes: Disc has 120 + 4096, Plain 1.
#[test]
fn count_entries_takes_the_list_filter_and_answers_the_set_once() {
    let iface = GameDataIface::new(collection(), ViewOpener::new(Path::new("/nonexistent")));
    let count = |f: &HashMap<String, OwnedValue>| iface.count_reply(f);
    assert_eq!(count(&dict(&[])), ("ok".into(), 2, 120 + 4096 + 1));
    assert_eq!(
        count(&dict(&[("ids", Value::from(vec![ENTRY_A.to_owned()]))])),
        ("ok".into(), 1, 120 + 4096)
    );
    assert_eq!(
        count(&dict(&[("sha1s", Value::from(vec!["c".repeat(40)]))])),
        ("ok".into(), 1, 1)
    );
    // The cue's sha1 is a member's, not the record's: it takes nothing.
    assert_eq!(
        count(&dict(&[("sha1s", Value::from(vec!["a".repeat(40)]))])),
        ("ok".into(), 0, 0)
    );
    assert_eq!(
        count(&dict(&[("system", Value::from("psx"))])),
        ("ok".into(), 2, 120 + 4096 + 1)
    );
    // Every filter ListEntries refuses is refused the same way, with no count.
    let too_many: Vec<String> = (0..=500).map(|_| ENTRY_A.to_owned()).collect();
    for bad in [
        dict(&[("region", Value::from("Europe"))]),
        dict(&[("system", Value::from(7u32))]),
        dict(&[("system", Value::from("PSX"))]),
        dict(&[("ids", Value::from(too_many))]),
    ] {
        assert_eq!(count(&bad), ("invalid-argument".into(), 0, 0), "{bad:?}");
    }
}

/// EntriesOn over the bus's types: the internal collection's volume holds every entry, no other
/// volume holds any, and the answer is ids only.
#[test]
fn entries_on_answers_ids_only_for_the_internal_volume() {
    let iface = GameDataIface::new(collection(), ViewOpener::new(Path::new("/nonexistent")));
    let ask = vec![ENTRY_B.to_owned(), "0".repeat(32), ENTRY_A.to_owned()];
    assert_eq!(
        iface.entries_on_reply("internal", &ask),
        ("ok".into(), vec![ENTRY_B.to_owned(), ENTRY_A.to_owned()])
    );
    assert_eq!(
        iface.entries_on_reply("/org/freedesktop/UDisks2/block_devices/sdb1", &ask),
        ("ok".into(), vec![])
    );
    assert_eq!(
        iface.entries_on_reply("", &ask),
        ("invalid-argument".into(), vec![])
    );
    assert_eq!(
        iface.entries_on_reply("internal", &["../x".to_owned()]),
        ("invalid-argument".into(), vec![])
    );
}

/// CountEntries and EntriesOn are the shell's (ADR-048 A11 point 3): no per-method allow-list of
/// security-baseline.json (ruya-platform's, ruya-link's) may name them. The lint holds the bus
/// policy to that table; this holds the table to the two methods.
#[test]
fn no_method_caller_may_call_the_shell_only_methods() {
    let baseline: serde_json::Value =
        serde_json::from_str(include_str!("../../../image/security-baseline.json")).unwrap();
    let callers = baseline["method_callers"].as_object().unwrap();
    let mut listed_gamedata = 0;
    for (user, entry) in callers {
        for m in entry["methods"].as_array().into_iter().flatten() {
            if m["destination"] != "org.ruyaos.GameData1" {
                continue;
            }
            listed_gamedata += 1;
            let member = m["member"].as_str().unwrap();
            assert!(
                !["CountEntries", "EntriesOn"].contains(&member),
                "{user} may not call {member}: it is the shell's"
            );
        }
    }
    // Control: the door's two forwarded methods and the library's ListEntries (RUY-144) are
    // there, so the loop did look at the table.
    assert_eq!(listed_gamedata, 3);
}
