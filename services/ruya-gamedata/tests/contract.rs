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
use ruya_gamedata::systems::Systems;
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
