//! RUY-403: the interface ruya-gamedata serves is the one in api/dbus/org.ruyaos.GameData1.xml,
//! and its records have exactly the documented keys (RUY-885): Entry, and the manager's
//! ManageEntry, Candidate, KeptEntry (ADR-048 A36), Location and Settings (RUY-1366), the import's Job (RUY-1384), and the
//! import preview's Scan, ScanSystem and ScanIncomplete (RUY-1745) and ScanProblem (RUY-1885), which
//! JobProblems serves too (RUY-1960).

use std::collections::{BTreeMap, HashMap};
use std::path::Path;

use ruya_contract_test::unit_files::repo_file;
use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, member_annotations, parse_records,
    quoted_values, read_contract, record_signatures,
};
use ruya_fd_door::open::ViewOpener;
use ruya_gamedata::art::Tokens;
use ruya_gamedata::changes::ChangedIds;
use ruya_gamedata::collection::{Candidate, Collection, Location, LocationKind};
use ruya_gamedata::dbus::{
    candidate_record, entry_record, filter_of, kept_record, location_record, manage_record,
    settings_record, Dict, Folders, GameDataIface,
};
use ruya_gamedata::index::{Filter, Index, ManageFilter};
use ruya_gamedata::jobs::{Goes, PHASES};
use ruya_gamedata::location_changes::DriveState;
use ruya_gamedata::locations::Reach;
use ruya_gamedata::refusals::NamedProblem;
use ruya_gamedata::scan::{Counts, Summary, SystemRow};
use ruya_gamedata::set_system::{Kept, Reason};
use ruya_gamedata::settings::{Settings, SettingsFile, SettingsStore};
use ruya_gamedata::status::Status;
use ruya_gamedata::volume::Volume;
use ruya_jobs::record::{ROM_CHECK, ROM_IMPORT, ROM_JOB_KINDS, ROM_MOVE};
use ruya_romimport_wire::problem::REASONS;
use ruya_romimport_wire::wire::{ScanIncomplete, Wanted};
use ruya_romimport_wire::Problem;
use ruya_systems::Systems;
use zbus::{OwnedVariant, Variant};

const FILE: &str = "org.ruyaos.GameData1.xml";
const SYSTEMS: &str =
    "[[system]]\nid = \"psx\"\nname = \"PlayStation\"\nlibretro = \"Sony - PlayStation\"\n";
const ENTRY_A: &str = "0123456789abcdef0123456789abcdef";
const ENTRY_B: &str = "fedcba9876543210fedcba9876543210";
/// An entry that needs a system (system ""): the manager's calls list it, ListEntries does not.
const ENTRY_C: &str = "00112233445566778899aabbccddeeff";

/// The volume the scans here are of.
fn stick() -> Volume {
    Volume {
        id: "v1".to_owned(),
        fs_uuid: "6257-3969".to_owned(),
        size: 0,
        label: "STICK".to_owned(),
        filesystem: "exfat".into(),
        removable: true,
        mounted: true,
        read_only: false,
        mount_point: "/run/media/ruya-shell/STICK".to_owned(),
    }
}

/// The index file of the three entries.
fn index_text() -> String {
    let sha = |c: char| c.to_string().repeat(40);
    format!(
        r#"{{"version": 1, "entries": [
            {{"id": "{ENTRY_A}", "system": "psx", "title": "Disc", "region": "Europe", "primary": 1,
              "discs": 1, "added": 1764460800,
              "members": [{{"name": "Disc.cue", "size": 120, "sha1": "{}"}},
                          {{"name": "Disc (Track 1).bin", "size": 4096, "sha1": "{}"}}]}},
            {{"id": "{ENTRY_B}", "system": "psx", "title": "Plain", "discs": 1, "added": 1764460801,
              "members": [{{"name": "Plain.bin", "size": 1, "sha1": "{}"}}]}},
            {{"id": "{ENTRY_C}", "system": "", "title": "Mystery", "discs": 1, "added": 1764460802,
              "members": [{{"name": "Mystery.iso", "size": 7, "sha1": "{}"}}]}}]}}"#,
        sha('a'),
        sha('b'),
        sha('c'),
        sha('d')
    )
}

fn collection() -> Collection {
    let systems = Systems::parse(SYSTEMS).unwrap();
    let (index, left_out) = Index::parse(&index_text(), &systems).unwrap();
    assert!(left_out.is_empty(), "{left_out:?}");
    Collection::new(systems, Ok(index))
}

/// The interface over `collection`, its settings and index in `state`, the collection's folder
/// `state/roms` (none there: Delete, FixMatch and SetSystem answer "failed"), 5 GiB free on /var.
fn iface_with(collection: Collection, state: &Path) -> GameDataIface {
    GameDataIface::new(
        collection,
        ViewOpener::new(Path::new("/nonexistent")),
        SettingsStore::load(SettingsFile::in_state(state)),
        Box::new(|| Ok(5 << 30)),
        folders(state),
    )
}

fn folders(state: &Path) -> Folders {
    Folders {
        collection: state.join("roms"),
        state: state.to_owned(),
        art: state.join("romart"),
        art_view: state.join("romart"),
    }
}

fn iface(state: &Path) -> GameDataIface {
    iface_with(collection(), state)
}

/// The members the contract marks `org.ruyaos.Caller` "shell" (root and ruya-shell only).
fn shell_only() -> Vec<String> {
    let marked = member_annotations(&read_contract(FILE), "org.ruyaos.Caller").unwrap();
    marked
        .into_iter()
        .filter(|(_, who)| who == "shell")
        .map(|(member, _)| {
            member
                .trim_start_matches("org.ruyaos.GameData1.")
                .to_owned()
        })
        .collect()
}

#[test]
fn gamedata1_matches_the_contract() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    // zbus has no fd type off Unix: the host build does not serve OpenEntry and OpenArt (dbus.rs);
    // the Linux build (CI, the image) compares them.
    let not_built: &[&str] = match cfg!(target_os = "linux") {
        true => &[],
        false => &["OpenEntry", "OpenArt"],
    };
    assert_serves(FILE, &iface, not_built);
    assert_interfaces_are(FILE, &["org.ruyaos.GameData1"]);
}

/// The record of an entry with a region and of one without: between them every documented key,
/// each with its signature; the record hash is the primary member's (A10 point 6).
#[test]
fn entry_records_have_the_documented_keys() {
    let c = collection();
    let page = c.entries(&Filter::default(), 0, 10).unwrap();
    let records: Vec<_> = page
        .iter()
        .map(|e| entry_record(e, &Tokens::default(), Reach::Here))
        .collect();
    let samples: Vec<(&str, _)> = vec![
        ("an entry with a region", record_signatures(&records[0])),
        ("an entry without one", record_signatures(&records[1])),
    ];
    assert_record_served("org.ruyaos.GameData1.xml", "Entry", &samples);
    let hashes: HashMap<String, String> =
        HashMap::try_from(records[0]["hashes"].try_clone().unwrap()).unwrap();
    assert_eq!(hashes["sha1"], "b".repeat(40));
    assert!(!records[1].contains_key("region"));
    // RUY-1590: the index's disc count: a cue set and a single file are one disc each (an m3u
    // set's 2 is ruya-library's tests/roms.rs, through this same entry_record).
    for r in &records {
        assert_eq!(u32::try_from(&*r["discs"]).unwrap(), 1);
    }
}

/// ADR-048 A23: both records' `header` is the index's value (the one the mover hashed with), not one
/// computed from the systems (none here has a rule); 0 when the index names none.
#[test]
fn the_records_serve_the_header_the_index_keeps() {
    let systems = Systems::parse(SYSTEMS).unwrap();
    let text = index_text().replace(
        r#""name": "Plain.bin", "size": 1,"#,
        r#""name": "Plain.bin", "size": 1536,"#,
    );
    let headered = text.replace(
        r#""title": "Plain", "discs": 1,"#,
        r#""title": "Plain", "discs": 1, "header": 512,"#,
    );
    for (text, want) in [(text, 0), (headered, 512)] {
        let (index, left_out) = Index::parse(&text, &systems).unwrap();
        assert!(left_out.is_empty(), "{left_out:?}");
        let e = index.get(ENTRY_B).unwrap();
        for record in [
            entry_record(e, &Tokens::default(), Reach::Here),
            manage_record(e, &Tokens::default(), Reach::Here),
        ] {
            assert_eq!(u32::try_from(&*record["header"]).unwrap(), want);
        }
        assert_eq!(e.members[0].size, 1536, "a member's size is its file's");
    }
}

/// RUY-1767: the Entry record says whether the entry matched a row of its system's table. A
/// matched one is `identified` and carries the row's region; an unmatched one is not, and its title
/// is the file's stem with no region. ManageList's record holds the same value.
#[test]
fn the_entry_record_says_whether_it_was_identified() {
    let sha = |c: char| c.to_string().repeat(40);
    let text = format!(
        r#"{{"version": 1, "entries": [
            {{"id": "{ENTRY_A}", "system": "psx", "title": "Disc (Europe)", "region": "Europe",
              "primary": 0, "discs": 1, "added": 1764460800, "match": "{}",
              "members": [{{"name": "Disc.bin", "size": 4096, "sha1": "{}"}}]}},
            {{"id": "{ENTRY_B}", "system": "psx", "title": "Plain", "primary": 0, "discs": 1,
              "added": 1764460801, "members": [{{"name": "Plain.bin", "size": 1, "sha1": "{}"}}]}}]}}"#,
        sha('a'),
        sha('a'),
        sha('b')
    );
    let systems = Systems::parse(SYSTEMS).unwrap();
    let (index, left_out) = Index::parse(&text, &systems).unwrap();
    assert!(left_out.is_empty(), "{left_out:?}");
    let collection = Collection::new(systems, Ok(index));
    let records: Vec<Dict> = collection
        .entries(&Filter::default(), 0, 10)
        .unwrap()
        .into_iter()
        .map(|e| entry_record(e, &Tokens::default(), Reach::Here))
        .collect();
    let identified = |r: &Dict| bool::try_from(&*r["identified"]).unwrap();
    let title = |r: &Dict| <&str>::try_from(&*r["title"]).unwrap().to_owned();
    let (matched, plain) = (&records[0], &records[1]);
    assert_eq!(title(matched), "Disc (Europe)");
    assert!(identified(matched));
    assert!(matched.contains_key("region"));
    assert_eq!(title(plain), "Plain");
    assert!(!identified(plain));
    assert!(!plain.contains_key("region"));
    let state = tempfile::tempdir().unwrap();
    let (_, manage) = iface_with(collection, state.path()).manage_list_reply(&dict(&[]), 0, 10);
    assert_eq!(
        manage.iter().map(identified).collect::<Vec<_>>(),
        [true, false]
    );
}

fn dict(entries: &[(&str, Variant<'static>)]) -> HashMap<String, OwnedVariant> {
    entries
        .iter()
        .map(|(k, v)| {
            (
                (*k).to_owned(),
                OwnedVariant::try_from(v.try_clone().unwrap()).unwrap(),
            )
        })
        .collect()
}

/// The a{sv} filter as the bus brings it: the three keys, each of its type; anything else is
/// invalid-argument.
#[test]
fn the_filter_reads_its_three_keys() {
    let c = collection();
    let take = |f: &HashMap<String, OwnedVariant>| -> Vec<String> {
        let filter = filter_of(f).unwrap();
        c.entries(&filter, 0, 10)
            .unwrap()
            .into_iter()
            .map(|e| e.id.clone())
            .collect()
    };
    assert_eq!(take(&dict(&[])).len(), 2);
    assert_eq!(take(&dict(&[("system", Variant::from("psx"))])).len(), 2);
    assert_eq!(
        take(&dict(&[("sha1s", Variant::from(vec!["b".repeat(40)]))])),
        [ENTRY_A]
    );
    // The cue's sha1 is a member's, not the record's: it matches nothing.
    assert!(take(&dict(&[("sha1s", Variant::from(vec!["a".repeat(40)]))])).is_empty());
    assert_eq!(
        take(&dict(&[("ids", Variant::from(vec![ENTRY_B.to_owned()]))])),
        [ENTRY_B]
    );
    for bad in [
        dict(&[("region", Variant::from("Europe"))]),
        dict(&[("system", Variant::from(7u32))]),
        dict(&[("system", Variant::from(vec!["psx"]))]),
        dict(&[("ids", Variant::from(ENTRY_A))]),
        dict(&[("sha1s", Variant::from(vec![1u32]))]),
        dict(&[("system", Variant::from("PSX"))]),
    ] {
        assert_eq!(filter_of(&bad), Err(Status::InvalidArgument), "{bad:?}");
    }
}

/// CountEntries takes ListEntries' filter from the bus (same keys, same refusals, RUY-1313) and
/// counts a set once, with every member's bytes: Disc has 120 + 4096, Plain 1.
#[test]
fn count_entries_takes_the_list_filter_and_answers_the_set_once() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let count = |f: &HashMap<String, OwnedVariant>| iface.count_reply(f);
    assert_eq!(count(&dict(&[])), ("ok".into(), 2, 120 + 4096 + 1));
    assert_eq!(
        count(&dict(&[("ids", Variant::from(vec![ENTRY_A.to_owned()]))])),
        ("ok".into(), 1, 120 + 4096)
    );
    assert_eq!(
        count(&dict(&[("sha1s", Variant::from(vec!["c".repeat(40)]))])),
        ("ok".into(), 1, 1)
    );
    // The cue's sha1 is a member's, not the record's: it takes nothing.
    assert_eq!(
        count(&dict(&[("sha1s", Variant::from(vec!["a".repeat(40)]))])),
        ("ok".into(), 0, 0)
    );
    assert_eq!(
        count(&dict(&[("system", Variant::from("psx"))])),
        ("ok".into(), 2, 120 + 4096 + 1)
    );
    // Every filter ListEntries refuses is refused the same way, with no count.
    let too_many: Vec<String> = (0..=500).map(|_| ENTRY_A.to_owned()).collect();
    for bad in [
        dict(&[("region", Variant::from("Europe"))]),
        dict(&[("system", Variant::from(7u32))]),
        dict(&[("system", Variant::from("PSX"))]),
        dict(&[("ids", Variant::from(too_many))]),
    ] {
        assert_eq!(count(&bad), ("invalid-argument".into(), 0, 0), "{bad:?}");
    }
}

/// A method the contract marks `org.ruyaos.Caller` "shell" (ADR-048 A11 point 3, A12.2 point 4)
/// is root's and the shell's: no per-method allow-list of security-baseline.json (ruya-platform's,
/// ruya-library's, ruya-link's) may name it. The marked members are read from the contract, never
/// written here. The lint holds the bus policy to that table; this holds the table to the XML.
#[test]
fn no_method_caller_may_call_a_shell_only_method() {
    let shell = shell_only();
    // Control: the contract does mark members, so the check below has something to refuse.
    assert!(!shell.is_empty(), "no member is marked org.ruyaos.Caller");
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
                !shell.iter().any(|s| s == member),
                "{user} may not call {member}: it is the shell's"
            );
        }
    }
    // Control: the library's ListEntries (RUY-144), the ROM door's two and its SetHeld (RUY-2307), the manager door's six
    // forwarded reads (RUY-1366), its FixMatch (RUY-1399) and SetSystem (ADR-048 A36), its ListJobs, CancelJob and
    // ImportAvailable (RUY-1677) and the box art's OpenArt and DeleteArtwork (RUY-1796) are there,
    // so the loop did look at the table.
    assert_eq!(listed_gamedata, 17);
}

fn signatures(records: &[Dict]) -> Vec<BTreeMap<String, String>> {
    records.iter().map(record_signatures).collect()
}

/// Every record the manager's calls serve has exactly its block's keys (RUY-885): ManageEntry
/// (with a region, without, and one that needs a system), Location, Candidate (with and without
/// a region, built from samples here; a served one is in `candidates_and_fix_match_carry_the_rows_match`)
/// and Settings.
#[test]
fn the_manager_records_have_the_documented_keys() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let (status, page) = iface.manage_list_reply(&dict(&[]), 0, 500);
    assert_eq!((status.as_str(), page.len()), ("ok", 3));
    let s = signatures(&page);
    assert_record_served(
        FILE,
        "ManageEntry",
        &[
            ("an entry with a region", s[0].clone()),
            ("an entry without one", s[1].clone()),
            ("an entry that needs a system", s[2].clone()),
        ],
    );
    let (status, locations) = iface.locations_reply();
    assert_eq!((status.as_str(), locations.len()), ("ok", 1));
    assert_record_served(
        FILE,
        "Location",
        &[("internal", record_signatures(&locations[0]))],
    );
    let candidate = |region: Option<&str>| Candidate {
        match_id: "m1".into(),
        title: "Game".into(),
        system: "psx".into(),
        region: region.map(str::to_owned),
    };
    assert_record_served(
        FILE,
        "Candidate",
        &[
            (
                "with a region",
                record_signatures(&candidate_record(&candidate(Some("Japan")))),
            ),
            (
                "without",
                record_signatures(&candidate_record(&candidate(None))),
            ),
        ],
    );
    // Every reason of a KeptEntry, and the contract's list of them.
    let reasons = [
        Reason::Duplicate {
            twin: ENTRY_B.into(),
            twin_title: "Plain".into(),
        },
        Reason::NotFound,
        Reason::Unavailable,
        Reason::Failed,
    ];
    let named: Vec<&str> = reasons.iter().map(Reason::as_str).collect();
    let xml = read_contract(FILE);
    let listed = quoted_values(&xml, "KeptEntry", "reason").unwrap();
    assert_eq!(listed.unwrap(), named);
    let kept: Vec<(&str, BTreeMap<String, String>)> = reasons
        .iter()
        .map(|reason| {
            let id = ENTRY_C.to_owned();
            let reason = reason.clone();
            let name = reason.as_str();
            (name, record_signatures(&kept_record(&Kept { id, reason })))
        })
        .collect();
    assert_record_served(FILE, "KeptEntry", &kept);
    let (status, settings) = iface.settings_reply();
    assert_eq!(status, "ok");
    assert_record_served(
        FILE,
        "Settings",
        &[("served", record_signatures(&settings))],
    );
    assert_eq!(settings_record(Settings::default()), settings);
}

/// The shell waits for AddLocation as long as the service may list the drive, for Delete as long as it
/// may remove the folders on one, and a while for the flushes: a slow drive is not "failed" on the screen
/// while it is added, nor a Delete that is done. Devices1's Eject flushes too, and waits as long.
#[test]
fn the_shell_waits_for_the_calls_that_write_to_a_drive() {
    let client = repo_file("shell/src/gamedata/DBusGameDataBackend.cpp");
    let shared = repo_file("shell/src/dbus/DBusValues.h");
    let ms = |source: &str, name: &str| -> u128 {
        let (_, value) = source
            .split_once(&format!("constexpr int {name} = "))
            .expect(name);
        value.split(';').next().unwrap().parse().expect(name)
    };
    use ruya_gamedata::locations::{LIST_TIME, SETTLE_TIME};
    assert!(ms(&shared, "DriveFlushMs") >= 60_000);
    for (call, name, time) in [
        ("addLocation", "AddLocationListMs", LIST_TIME),
        ("deleteEntries", "DeleteSettleMs", SETTLE_TIME),
    ] {
        assert_eq!(ms(&client, name), time.as_millis());
        let (_, body) = client.split_once(&format!("::{call}(")).expect(call);
        let (body, _) = body.split_once("DBusGameDataBackend::").expect(call);
        assert!(
            body.contains(&format!("}}, {name} + ruya::dbus::DriveFlushMs);")),
            "{call}"
        );
    }
    let storage = repo_file("shell/src/storage/DBusStorageBackend.cpp");
    // Format answers at once, but may have waited for the flush of an eject.
    for call in ["eject", "format"] {
        let (_, body) = storage.split_once(&format!("::{call}(")).expect(call);
        let (body, _) = body.split_once("DBusStorageBackend::").expect(call);
        assert!(body.contains("done, ruya::dbus::DriveFlushMs);"), "{call}");
    }
}

/// LocationDrives, AddLocation and RemoveLocation as the bus brings them (ADR-048 A42.1): the record's
/// keys and states, the owner's rule, `args` without a key, and which refusal is first.
#[test]
fn the_calls_for_a_drive_keep_the_contract() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let (status, drives) = iface.location_drives_reply(&[stick()]);
    assert_eq!(status, "ok");
    assert_record_served(
        FILE,
        "LocationDrive",
        &[("a free drive", record_signatures(&drives[0]))],
    );
    assert_eq!(<&str>::try_from(&*drives[0]["volume"]).unwrap(), "v1");
    assert_eq!(<&str>::try_from(&*drives[0]["state"]).unwrap(), "free");
    let states = quoted_values(&read_contract(FILE), "LocationDrive", "state").unwrap();
    assert_eq!(states.unwrap(), DriveState::ALL.map(DriveState::as_str));

    let none = dict(&[]);
    let some = dict(&[("scan", Variant::from("s"))]);
    let check = |volume, owner, args| iface.add_location_check(volume, owner, args);
    assert_eq!(check("v1", "p1", &none), Ok(()));
    assert_eq!(check("v1", "", &none), Err(Status::NotAllowed));
    let long = "v".repeat(257);
    for (volume, owner, args) in [
        ("v1", "p 1", &none),
        ("", "p1", &none),
        (long.as_str(), "p1", &none),
        ("v\n1", "p1", &none),
        ("v1", "p1", &some),
    ] {
        let refused = check(volume, owner, args);
        assert_eq!(refused, Err(Status::InvalidArgument), "{volume:?} {owner}");
    }
    let remove = |location: &str, args| iface.remove_location_reply(location, args).0;
    assert_eq!(remove("internal", &none), "invalid-argument");
    assert_eq!(remove(ENTRY_A, &some), "invalid-argument");
    assert_eq!(
        remove(ENTRY_A, &none),
        "not-found",
        "an entry is no location"
    );
    iface
        .jobs()
        .start(ROM_IMPORT, "p1", Goes::to("STICK", "internal"), 0, 0)
        .unwrap();
    assert_eq!(check("v1", "p1", &none), Err(Status::Busy));
    assert_eq!(remove(ENTRY_A, &none), "busy");
}

/// The values v1 serves (ADR-048 A12.1, RUY-1366): every entry is in "internal", unidentified (no table kept),
/// available, nothing missing; `added` is the index's; the entry that needs a system has system
/// "". The one location holds all three entries and the free bytes above the 2 GiB reserve.
#[test]
fn the_manager_serves_the_v1_values() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let text = |r: &Dict, k: &str| <&str>::try_from(&*r[k]).unwrap().to_owned();
    let (_, page) = iface.manage_list_reply(&dict(&[]), 0, 500);
    let ids: Vec<String> = page.iter().map(|r| text(r, "id")).collect();
    assert_eq!(ids, [ENTRY_C, ENTRY_A, ENTRY_B], "system \"\" first");
    assert_eq!(text(&page[0], "system"), "");
    for r in &page {
        assert_eq!(text(r, "location"), "internal");
        assert_eq!(text(r, "match"), "");
        assert!(!bool::try_from(&*r["identified"]).unwrap());
        assert!(bool::try_from(&*r["available"]).unwrap());
        let missing: Vec<String> = Vec::try_from(r["missing"].try_clone().unwrap()).unwrap();
        assert!(missing.is_empty());
    }
    assert_eq!(u64::try_from(&*page[1]["added"]).unwrap(), 1_764_460_800);
    assert_eq!(u64::try_from(&*page[0]["added"]).unwrap(), 1_764_460_802);
    // Each ManageEntry holds its Entry record, value for value, but the pictures behind it.
    let c = collection();
    let served = c.entries(&Filter::default(), 0, 10).unwrap();
    let mut entry = entry_record(served[0], &Tokens::default(), Reach::Here);
    entry.retain(|key, _| !["art_snap", "art_title"].contains(&key.as_str()));
    for (key, value) in entry {
        assert_eq!(page[1][&key], value, "{key}");
    }
    let (_, locations) = iface.locations_reply();
    let l = &locations[0];
    assert_eq!(
        (text(l, "id"), text(l, "name"), text(l, "kind")),
        ("internal".into(), String::new(), "internal".into())
    );
    assert!(bool::try_from(&*l["present"]).unwrap());
    assert!(!bool::try_from(&*l["read_only"]).unwrap());
    assert_eq!(u32::try_from(&*l["entries"]).unwrap(), 2, "the games");
    assert_eq!(
        u32::try_from(&*l["needs_system"]).unwrap(),
        1,
        "the entry that needs a system"
    );
    assert_eq!(u64::try_from(&*l["bytes"]).unwrap(), 120 + 4096 + 1 + 7);
    assert_eq!(u64::try_from(&*l["free"]).unwrap(), 3 << 30);
    assert_eq!(
        iface.manage_systems_reply(),
        (
            "ok".into(),
            vec![("psx".into(), "PlayStation".into(), 2, 120 + 4096 + 1)]
        )
    );
    assert_eq!(iface.candidates_reply(ENTRY_C, ""), ("ok".into(), vec![]));
    // location_record writes each field under its key.
    let drive = Location {
        id: ENTRY_A.into(),
        name: "USB".into(),
        kind: LocationKind::Drive,
        present: false,
        read_only: true,
        entries: 4,
        needs_system: 7,
        bytes: 5,
        size: 8,
        free: 6,
    };
    assert_eq!(text(&location_record(&drive), "kind"), "drive");
    assert!(bool::try_from(&*location_record(&drive)["read_only"]).unwrap());
    assert_eq!(
        u32::try_from(&*location_record(&drive)["needs_system"]).unwrap(),
        7
    );
    let number = |k: &str| u64::try_from(&*location_record(&drive)[k]).unwrap();
    assert_eq!(["bytes", "free", "size"].map(number), [5, 6, 8]);
    assert_eq!(
        manage_record(served[0], &Tokens::default(), Reach::Here).len(),
        15
    );
    // An entry on a drive (ADR-048 A42 point 6): not available when the drive is away, when nothing
    // was looked for, nor when its folder is gone, when every member is missing.
    for (reach, missing) in [
        (Reach::Away, vec![]),
        (Reach::Gone, vec!["Disc.cue", "Disc (Track 1).bin"]),
    ] {
        let record = manage_record(served[0], &Tokens::default(), reach);
        assert!(!bool::try_from(&*record["available"]).unwrap(), "{reach:?}");
        let named = Vec::<String>::try_from(record["missing"].try_clone().unwrap()).unwrap();
        assert_eq!(named, missing, "{reach:?}");
        let entry = entry_record(served[0], &Tokens::default(), reach);
        assert!(!bool::try_from(&*entry["available"]).unwrap(), "{reach:?}");
    }
}

/// The manage filter as the bus brings it: its four keys, each of its type.
#[test]
fn the_manage_filter_reads_its_four_keys() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let ids = |f: &[(&str, Variant<'static>)]| -> Vec<String> {
        let (status, page) = iface.manage_list_reply(&dict(f), 0, 500);
        assert_eq!(status, "ok", "{f:?}");
        page.iter()
            .map(|r| <&str>::try_from(&*r["id"]).unwrap().to_owned())
            .collect()
    };
    assert_eq!(ids(&[("system", Variant::from("psx"))]), [ENTRY_A, ENTRY_B]);
    assert_eq!(
        ids(&[("ids", Variant::from(vec![ENTRY_C.to_owned()]))]),
        [ENTRY_C]
    );
    assert_eq!(ids(&[("location", Variant::from("internal"))]).len(), 3);
    assert!(ids(&[("location", Variant::from(ENTRY_A))]).is_empty());
    assert_eq!(ids(&[("state", Variant::from("needs-system"))]), [ENTRY_C]);
    assert_eq!(ids(&[("state", Variant::from("unidentified"))]).len(), 3);
    assert!(ids(&[("state", Variant::from("unavailable"))]).is_empty());
    assert_eq!(
        ManageFilter::default(),
        ruya_gamedata::dbus::manage_filter_of(&dict(&[])).unwrap()
    );
}

/// The abuse cases (RUY-1366 criterion 3): each answers invalid-argument with nothing else.
#[test]
fn the_manager_refuses_what_is_not_of_its_form() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let invalid = ("invalid-argument".to_owned(), Vec::<Dict>::new());
    let too_many: Vec<String> = (0..=500).map(|_| ENTRY_A.to_owned()).collect();
    for bad in [
        dict(&[("sha1s", Variant::from(vec!["b".repeat(40)]))]),
        dict(&[("region", Variant::from("Europe"))]),
        dict(&[("system", Variant::from(7u32))]),
        dict(&[("system", Variant::from("PSX"))]),
        dict(&[("ids", Variant::from(vec!["../x".to_owned()]))]),
        dict(&[("ids", Variant::from(too_many))]),
        dict(&[("location", Variant::from("/var/lib/ruyaos/roms"))]),
        dict(&[("location", Variant::from(""))]),
        dict(&[("location", Variant::from(vec!["internal"]))]),
        dict(&[("state", Variant::from("lost"))]),
        dict(&[("state", Variant::from(true))]),
    ] {
        assert_eq!(iface.manage_list_reply(&bad, 0, 10), invalid, "{bad:?}");
    }
    assert_eq!(iface.manage_list_reply(&dict(&[]), 0, 501), invalid);
    assert_eq!(iface.manage_list_reply(&dict(&[]), 0, u32::MAX), invalid);
    assert_eq!(iface.manage_list_reply(&dict(&[]), 0, 500).0, "ok");
    // Candidates: a bad id, an over-long query (bytes, not characters), a control character.
    let long = "é".repeat(129); // 258 bytes, 129 characters
    for (id, query) in [
        ("../x", ""),
        ("0123456789ABCDEF0123456789ABCDEF", ""),
        (ENTRY_A, long.as_str()),
        (ENTRY_A, "a\nb"),
    ] {
        assert_eq!(iface.candidates_reply(id, query), invalid, "{id} {query:?}");
    }
    assert_eq!(iface.candidates_reply(ENTRY_A, &"é".repeat(128)).0, "ok");
    assert_eq!(
        iface.candidates_reply(&"0".repeat(32), "").0,
        "not-found",
        "an id no entry has"
    );
    // SetSetting: an unknown key, a value of another type; nothing is written.
    for (key, value) in [
        ("thumbnails", Variant::Bool(false)),
        ("artwork", Variant::from("off")),
        ("artwork", Variant::U32(0)),
    ] {
        assert_eq!(
            iface.set_setting_reply(key, &value),
            "invalid-argument",
            "{key}"
        );
    }
    assert!(std::fs::read_dir(state.path()).unwrap().next().is_none());
    assert_eq!(
        iface.set_setting_reply("artwork", &Variant::Bool(false)),
        "ok"
    );
    let (_, settings) = iface.settings_reply();
    assert!(!bool::try_from(&*settings["artwork"]).unwrap());
}

/// No record the manager serves holds a path, a mount, a volume, a dir or a UUID key (ADR-048 A12
/// point 2, A12.1 point 6, A42.1), looked at in what is served, not only in the contract.
#[test]
fn no_served_manager_record_names_a_path_a_mount_a_volume_or_a_dir() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let mut records = iface.manage_list_reply(&dict(&[]), 0, 500).1;
    records.extend(iface.locations_reply().1);
    records.push(iface.settings_reply().1);
    iface
        .jobs()
        .start(ROM_IMPORT, "p1", Goes::to("STICK", "internal"), 0, 0)
        .unwrap();
    records.extend(
        iface
            .list_jobs_reply()
            .1
            .into_iter()
            .map(|(_, job)| job.into_iter().collect::<Dict>()),
    );
    records.push(candidate_record(&Candidate {
        match_id: "m".into(),
        title: "t".into(),
        system: "psx".into(),
        region: Some("r".into()),
    }));
    assert!(records.len() >= 7);
    for record in &records {
        for key in record.keys() {
            let k = key.to_ascii_lowercase();
            assert!(
                !(k.contains("path")
                    || k.starts_with("mount")
                    || k.starts_with("volume")
                    || k.starts_with("dir")
                    || k.contains("uuid")),
                "{key}"
            );
        }
    }
}

/// A corrupt index answers `failed` to every manager read and is never overwritten (they only
/// read); the settings are a file of their own and still answer.
#[test]
fn a_corrupt_index_fails_every_manager_read() {
    let state = tempfile::tempdir().unwrap();
    let systems = Systems::parse(SYSTEMS).unwrap();
    let iface = iface_with(
        Collection::new(systems, Err("garbled".into())),
        state.path(),
    );
    let failed = ("failed".to_owned(), Vec::<Dict>::new());
    assert_eq!(iface.manage_list_reply(&dict(&[]), 0, 10), failed);
    assert_eq!(iface.locations_reply(), failed);
    assert_eq!(iface.candidates_reply(ENTRY_A, ""), failed);
    assert_eq!(iface.manage_systems_reply(), ("failed".into(), vec![]));
    assert_eq!(iface.settings_reply().0, "ok");
    // An argument that is not of its form is still refused first.
    assert_eq!(
        iface.manage_list_reply(&dict(&[]), 0, 501).0,
        "invalid-argument"
    );
}

/// ListLocations without a free space (statvfs failed) is `failed`, never a guess.
#[test]
fn an_unknown_free_space_fails_list_locations() {
    let state = tempfile::tempdir().unwrap();
    let iface = GameDataIface::new(
        collection(),
        ViewOpener::new(Path::new("/nonexistent")),
        SettingsStore::load(SettingsFile::in_state(state.path())),
        Box::new(|| Err(std::io::Error::other("no statvfs"))),
        folders(state.path()),
    );
    assert_eq!(iface.locations_reply(), ("failed".into(), vec![]));
}

/// A damaged settings file is moved aside (the job table's rule, ruya-jobs `table`) and the
/// defaults are served; a set writes a new file and keeps the damaged copy.
#[test]
fn a_damaged_settings_file_is_quarantined_at_start() {
    let state = tempfile::tempdir().unwrap();
    std::fs::write(state.path().join("settings.json"), "{garbled").unwrap();
    let iface = iface(state.path());
    let (status, settings) = iface.settings_reply();
    assert_eq!(status, "ok");
    assert!(
        bool::try_from(&*settings["artwork"]).unwrap(),
        "the default"
    );
    assert_eq!(
        std::fs::read_to_string(state.path().join("settings.json.corrupt")).unwrap(),
        "{garbled"
    );
    assert!(!state.path().join("settings.json").exists());
    assert_eq!(
        iface.set_setting_reply("artwork", &Variant::Bool(false)),
        "ok"
    );
    assert_eq!(
        std::fs::read_to_string(state.path().join("settings.json.corrupt")).unwrap(),
        "{garbled"
    );
}

/// The three entries on disk: the index in `state`, each member a file in `state/roms` (A and B
/// under psx, C, which needs a system, under needs-system); the interface over them.
fn planted(state: &Path) -> GameDataIface {
    std::fs::write(state.join("index.json"), index_text()).unwrap();
    for (dir, id, names) in [
        ("psx", ENTRY_A, &["Disc.cue", "Disc (Track 1).bin"][..]),
        ("psx", ENTRY_B, &["Plain.bin"][..]),
        ("needs-system", ENTRY_C, &["Mystery.iso"][..]),
    ] {
        let folder = state.join("roms").join(dir).join(id);
        std::fs::create_dir_all(&folder).unwrap();
        for name in names {
            std::fs::write(folder.join(name), name.as_bytes()).unwrap();
        }
    }
    let systems = Systems::parse(SYSTEMS).unwrap();
    let index = Index::read(state, &systems).map(|(index, _)| index);
    iface_with(Collection::new(systems, index), state)
}

fn listed(iface: &GameDataIface) -> Vec<(String, String, String)> {
    let text = |r: &Dict, k: &str| <&str>::try_from(&*r[k]).unwrap().to_owned();
    iface
        .manage_list_reply(&dict(&[]), 0, 500)
        .1
        .iter()
        .map(|r| (text(r, "id"), text(r, "system"), text(r, "title")))
        .collect()
}

/// RUY-1399, criterion 1 over the bus's types: FixMatch takes one key of its `a{sv}` and answers
/// the changed id for EntriesChanged; SetSystem (ADR-048 A36) moves the folders of the entries it
/// files and answers the others with their reason; Delete answers the ids it removed and their
/// folders are gone; every refusal changes nothing.
#[test]
fn fix_match_set_system_and_delete_over_the_bus_types() {
    let state = tempfile::tempdir().unwrap();
    let iface = planted(state.path());
    let roms = state.path().join("roms");
    let (ok, none) = ("ok".to_owned(), Vec::<String>::new());
    let asked = [ENTRY_B, &"0".repeat(32), ENTRY_C].map(str::to_owned);
    let (status, kept, filed) = iface.set_system_reply(&asked, "psx");
    assert_eq!(
        (status.as_str(), filed),
        ("ok", vec![ENTRY_C.to_owned()]),
        "B is there already: no id to announce"
    );
    assert_eq!(kept.len(), 1);
    assert_eq!(<&str>::try_from(&*kept[0]["id"]), Ok(asked[1].as_str()));
    assert_eq!(<&str>::try_from(&*kept[0]["reason"]), Ok("not-found"));
    assert!(roms.join("psx").join(ENTRY_C).join("Mystery.iso").exists());
    assert!(!roms.join("needs-system").join(ENTRY_C).exists());
    assert_eq!(
        iface.fix_match_reply(ENTRY_A, &dict(&[("title", Variant::from("  Racer "))])),
        (ok.clone(), vec![ENTRY_A.to_owned()])
    );
    assert_eq!(
        iface.fix_match_reply(ENTRY_A, &dict(&[("title", Variant::from("Racer"))])),
        (ok.clone(), none.clone()),
        "nothing to change: no id to announce"
    );
    let mut want = vec![
        (ENTRY_C.to_owned(), "psx".to_owned(), "Mystery".to_owned()),
        (ENTRY_B.to_owned(), "psx".to_owned(), "Plain".to_owned()),
        (ENTRY_A.to_owned(), "psx".to_owned(), "Racer".to_owned()),
    ];
    assert_eq!(listed(&iface), want, "ordered by system, then title");
    let invalid = ("invalid-argument".to_owned(), none.clone());
    for (id, fix) in [
        (ENTRY_A, dict(&[("title", Variant::from(7u32))])),
        (ENTRY_A, dict(&[])),
        (ENTRY_A, dict(&[("system", Variant::from("psx"))])),
        ("../x", dict(&[("title", Variant::from("A"))])),
    ] {
        assert_eq!(iface.fix_match_reply(id, &fix), invalid, "{id} {fix:?}");
    }
    assert_eq!(
        iface.fix_match_reply(&"0".repeat(32), &dict(&[("title", Variant::from("A"))])),
        ("not-found".to_owned(), none.clone())
    );
    for (ids, system) in [(&asked[..], "snes"), (&asked[..], ""), (&[], "psx")] {
        let (status, kept, filed) = iface.set_system_reply(ids, system);
        assert_eq!((status, filed), invalid, "{ids:?} {system:?}");
        assert!(kept.is_empty());
    }
    assert_eq!(iface.delete_reply(&[]), invalid);
    assert_eq!(listed(&iface), want, "the refusals changed nothing");
    assert_eq!(
        iface.delete_reply(&[ENTRY_A.to_owned(), "0".repeat(32), ENTRY_B.to_owned()]),
        (ok, vec![ENTRY_A.to_owned(), ENTRY_B.to_owned()])
    );
    assert!(!roms.join("psx").join(ENTRY_A).exists());
    assert!(!roms.join("psx").join(ENTRY_B).exists());
    want.retain(|(id, _, _)| id == ENTRY_C);
    assert_eq!(listed(&iface), want);
    // The index on disk is the one served: a restart reads the same collection.
    let restarted = iface_with(
        Collection::new(
            Systems::parse(SYSTEMS).unwrap(),
            Index::read(state.path(), &Systems::parse(SYSTEMS).unwrap()).map(|(i, _)| i),
        ),
        state.path(),
    );
    assert_eq!(listed(&restarted), want);
}

/// A collection folder that does not open answers Delete, FixMatch and SetSystem `failed`, never a
/// guess.
#[test]
fn a_collection_that_does_not_open_fails_the_changes() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    assert_eq!(
        iface.delete_reply(&[ENTRY_A.to_owned()]),
        ("failed".to_owned(), vec![])
    );
    assert_eq!(
        iface.fix_match_reply(ENTRY_A, &dict(&[("title", Variant::from("A"))])),
        ("failed".to_owned(), vec![])
    );
    let (status, kept, filed) = iface.set_system_reply(&[ENTRY_C.to_owned()], "psx");
    assert_eq!((status.as_str(), kept.len(), filed.len()), ("failed", 0, 0));
    assert_eq!(listed(&iface).len(), 3);
}

/// RUY-1418 over the bus's types: with psx's table kept in the state folder, Candidates answers
/// its rows, the exact row of the primary's sha1 first, each record's `match` the row's sha1;
/// FixMatch takes such a match and ManageList then serves the entry identified with that `match`,
/// the row's title and region; a match of no row is "not-found".
#[test]
fn candidates_and_fix_match_carry_the_rows_match() {
    let state = tempfile::tempdir().unwrap();
    let iface = planted(state.path());
    let row = |c: char, title: &str| ruya_romfetch_wire::table::Row {
        sha1: c.to_string().repeat(40),
        crc32: None,
        title: title.to_owned(),
        region: "Japan".to_owned(),
        serial: String::new(),
    };
    let mut t = ruya_romfetch_wire::table::Table::new();
    for r in [row('e', "Disc Two (Japan)"), row('b', "Disc (Japan)")] {
        t.insert(r).unwrap();
    }
    iface
        .tables()
        .store("psx", &ruya_romfetch_wire::table::encode(&t))
        .unwrap();
    let text = |r: &Dict, k: &str| <&str>::try_from(&*r[k]).unwrap().to_owned();
    let (status, found) = iface.candidates_reply(ENTRY_A, "");
    assert_eq!(status, "ok");
    let matches: Vec<String> = found.iter().map(|r| text(r, "match")).collect();
    assert_eq!(
        matches,
        ["b".repeat(40), "e".repeat(40)],
        "the exact row first"
    );
    assert_record_served(
        FILE,
        "Candidate",
        &[("a row", record_signatures(&found[0]))],
    );
    let (_, found) = iface.candidates_reply(ENTRY_A, "two");
    assert_eq!(found.len(), 1);
    assert_eq!(iface.candidates_reply(ENTRY_C, "").1, vec![], "no table");
    assert_eq!(
        iface.fix_match_reply(ENTRY_A, &dict(&[("match", Variant::from("f".repeat(40)))])),
        ("not-found".to_owned(), vec![])
    );
    assert_eq!(
        iface.fix_match_reply(ENTRY_A, &dict(&[("match", Variant::from("e".repeat(40)))])),
        ("ok".to_owned(), vec![ENTRY_A.to_owned()])
    );
    let (_, page) = iface.manage_list_reply(&dict(&[("ids", Variant::from(vec![ENTRY_A]))]), 0, 1);
    assert_eq!(text(&page[0], "match"), "e".repeat(40));
    assert!(bool::try_from(&*page[0]["identified"]).unwrap());
    assert_eq!(
        (text(&page[0], "title"), text(&page[0], "region")),
        ("Disc Two (Japan)".to_owned(), "Japan".to_owned())
    );
    let (_, unidentified) =
        iface.manage_list_reply(&dict(&[("state", Variant::from("unidentified"))]), 0, 10);
    assert!(unidentified.iter().all(|r| text(r, "id") != ENTRY_A));
}

/// The art folder of `state` (the interface's `Folders::art`) with `names` planted in it.
fn plant_art(state: &Path, names: &[String]) {
    let romart = state.join("romart");
    std::fs::create_dir_all(&romart).unwrap();
    for name in names {
        std::fs::write(romart.join(name), b"RIFF").unwrap();
    }
}

fn art_of(record: &Dict) -> String {
    <&str>::try_from(&*record["art"]).unwrap().to_owned()
}

/// RUY-1796: an art file planted in the art folder makes the entry's ListEntries and ManageList
/// records carry its token; an entry without art carries "", and so does one whose file name is
/// not of the art form. Stored art is still served with `artwork` off (ADR-048 A14.4).
#[test]
fn a_planted_art_file_is_the_records_art_token() {
    let state = tempfile::tempdir().unwrap();
    plant_art(
        state.path(),
        &[
            format!("{ENTRY_A}-cover-3f2a9c01.webp"),
            format!("{ENTRY_A}-snap-50a9.webp"),
            format!("{ENTRY_B}-cover-UP.webp"),
            format!("{ENTRY_B}-title-717e.webp"),
            "notes.txt".to_owned(),
        ],
    );
    let iface = planted(state.path());
    let by_id = |page: &[Dict]| -> BTreeMap<String, String> {
        page.iter()
            .map(|r| (<&str>::try_from(&*r["id"]).unwrap().to_owned(), art_of(r)))
            .collect()
    };
    let (status, page) = iface.entries_reply(&dict(&[]), 0, 10);
    assert_eq!(status, "ok");
    let want: BTreeMap<String, String> = [
        (ENTRY_A.to_owned(), "3f2a9c01".to_owned()),
        (ENTRY_B.to_owned(), String::new()),
    ]
    .into_iter()
    .collect();
    assert_eq!(by_id(&page), want);
    // ADR-048 A35 point 13: the picture behind it, a snap or a title picture.
    let behind = |id: &str, key: &str| {
        let has = |r: &&Dict| <&str>::try_from(&*r["id"]).unwrap() == id;
        let record = page.iter().find(has).unwrap();
        <&str>::try_from(&*record[key]).unwrap().to_owned()
    };
    assert_eq!(behind(ENTRY_A, "art_snap"), "50a9");
    assert_eq!(behind(ENTRY_A, "art_title"), "");
    assert_eq!(behind(ENTRY_B, "art_snap"), "");
    assert_eq!(behind(ENTRY_B, "art_title"), "717e");
    assert_record_served(
        FILE,
        "Entry",
        &[("an entry with art", record_signatures(&page[0]))],
    );
    let (_, manage) = iface.manage_list_reply(&dict(&[]), 0, 10);
    let mut manage_want = want.clone();
    manage_want.insert(ENTRY_C.to_owned(), String::new());
    assert_eq!(by_id(&manage), manage_want);
    let named = |r: &Dict| r.contains_key("art_snap") || r.contains_key("art_title");
    assert!(
        !manage.iter().any(named),
        "the manager's record has neither"
    );
    assert_eq!(
        iface.set_setting_reply("artwork", &Variant::Bool(false)),
        "ok"
    );
    let (_, page) = iface.entries_reply(&dict(&[]), 0, 10);
    assert_eq!(
        by_id(&page),
        want,
        "artwork off: stored art is still served"
    );
}

/// RUY-1796 (ADR-048 A14.4): DeleteArtwork removes every art file and nothing else: the index, the
/// entry's `match` and the identification table stay byte for byte. The entries of the index whose
/// art went are answered for EntriesChanged, one that had no cover as `behind` (an orphan's art is no entry to announce),
/// and their records' `art` is "".
#[test]
fn delete_artwork_removes_the_art_only_and_names_the_entries() {
    let state = tempfile::tempdir().unwrap();
    let iface = planted(state.path());
    let row = ruya_romfetch_wire::table::Row {
        sha1: "e".repeat(40),
        crc32: None,
        title: "Disc Two (Japan)".to_owned(),
        region: "Japan".to_owned(),
        serial: String::new(),
    };
    let mut t = ruya_romfetch_wire::table::Table::new();
    t.insert(row).unwrap();
    iface
        .tables()
        .store("psx", &ruya_romfetch_wire::table::encode(&t))
        .unwrap();
    assert_eq!(
        iface.fix_match_reply(ENTRY_A, &dict(&[("match", Variant::from("e".repeat(40)))])),
        ("ok".to_owned(), vec![ENTRY_A.to_owned()])
    );
    let orphan = "9".repeat(32);
    plant_art(
        state.path(),
        &[
            format!("{ENTRY_A}-cover-a1.webp"),
            format!("{ENTRY_C}-snap-c1.webp"),
            format!("{orphan}-title-o1.webp"),
        ],
    );
    iface.art().load();
    let files = |dir: &Path| -> BTreeMap<String, Vec<u8>> {
        std::fs::read_dir(dir)
            .unwrap()
            .map(|e| e.unwrap())
            .filter(|e| e.file_type().unwrap().is_file())
            .map(|e| {
                (
                    e.file_name().into_string().unwrap(),
                    std::fs::read(e.path()).unwrap(),
                )
            })
            .collect()
    };
    let state_before = files(state.path());
    assert!(state_before.contains_key("index.json"));
    assert!(state_before.keys().any(|k| k.starts_with("dat-psx")));
    assert_eq!(
        iface.delete_artwork_reply(),
        (
            "ok".to_owned(),
            ChangedIds {
                changed: vec![ENTRY_A.to_owned()],
                behind: vec![ENTRY_C.to_owned()],
                ..ChangedIds::default()
            }
        )
    );
    assert_eq!(
        files(state.path()),
        state_before,
        "the index and the tables stay"
    );
    assert!(files(&state.path().join("romart")).is_empty());
    let (_, manage) = iface.manage_list_reply(&dict(&[]), 0, 10);
    assert!(manage.iter().all(|r| art_of(r).is_empty()));
    let a = manage
        .iter()
        .find(|r| <&str>::try_from(&*r["id"]).unwrap() == ENTRY_A)
        .unwrap();
    assert_eq!(<&str>::try_from(&*a["match"]).unwrap(), "e".repeat(40));
    assert_eq!(
        iface.delete_artwork_reply(),
        ("ok".to_owned(), ChangedIds::default())
    );
}

/// GameData1's Job record block is the ROM Manager's job allow-list without `mine` and with `from`
/// (`ruya_jobs::record::gamedata_job_keys`, ADR-048 A12.2 point 1), key for key and signature for
/// signature; and the records ListJobs serves (a running job, a finished one) have exactly its
/// keys, never the owner.
#[test]
fn the_job_record_is_the_rom_job_keys_without_mine_and_with_from() {
    let records = parse_records(&read_contract(FILE)).expect("the contract parses");
    let block: BTreeMap<String, String> = records["Job"]
        .iter()
        .map(|(k, key)| (k.clone(), key.signature.clone()))
        .collect();
    let keys: BTreeMap<String, String> = ruya_jobs::record::gamedata_job_keys()
        .map(|(k, s)| (k.to_owned(), s.to_owned()))
        .collect();
    assert_eq!(block, keys);
    assert!(!block.contains_key("mine") && !block.contains_key("owner"));
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let jobs = iface.jobs();
    let (first, _) = jobs
        .start(
            ROM_IMPORT,
            "p1",
            Goes::to("STICK", "internal"),
            0,
            1_764_460_800,
        )
        .unwrap();
    jobs.finish(&first, "ok", "", 1_764_460_900);
    let (second, _) = jobs
        .start(ROM_MOVE, "p2", Goes::to("", "internal"), 0, 1_764_461_000)
        .unwrap();
    jobs.finish(&second, "failed", "drive-gone", 1_764_461_100);
    jobs.start(
        ROM_CHECK,
        "p1",
        Goes::to("STICK", ENTRY_A),
        0,
        1_764_461_200,
    )
    .unwrap();
    let (status, listed) = iface.list_jobs_reply();
    assert_eq!((status.as_str(), listed.len()), ("ok", 3));
    assert_eq!(
        listed
            .iter()
            .map(|(owner, _)| owner.as_str())
            .collect::<Vec<_>>(),
        ["p1", "p2", "p1"]
    );
    let samples: Vec<(&str, BTreeMap<String, String>)> = vec![
        ("a finished import", record_signatures(&listed[0].1)),
        ("a failed move", record_signatures(&listed[1].1)),
        ("a running check", record_signatures(&listed[2].1)),
    ];
    assert_record_served(FILE, "Job", &samples);
    let kinds = quoted_values(&read_contract(FILE), "Job", "kind").unwrap();
    assert_eq!(kinds.expect("the key is documented"), ROM_JOB_KINDS);
    let phases = quoted_values(&read_contract(FILE), "Job", "phase").unwrap();
    assert_eq!(phases.expect("the key is documented"), PHASES);
    for (owner, record) in &listed {
        for value in record.values() {
            if let Ok(text) = <&str>::try_from(&**value) {
                assert_ne!(text, owner.as_str(), "the owner is in the record");
            }
        }
    }
}

/// ADR-048 A21 point 4: JobProblems serves a finished job's refusals as ScanProblem records, a
/// helper's and the mover's, reason and code both; nothing for a job that runs, not-found for an id
/// no job has. ListJobs counts them and names none.
#[test]
fn job_problems_serves_scan_problem_records_and_list_jobs_only_counts() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let jobs = iface.jobs();
    let (id, _) = jobs
        .start(
            ROM_IMPORT,
            "p1",
            Goes::to("STICK", "internal"),
            0,
            1_764_460_800,
        )
        .unwrap();
    jobs.update(&id, false, |job| {
        job.added = 4;
        job.not_games = 3;
        job.refusals.add(
            ruya_gamedata::mover::Problem::Duplicate,
            "planted/Twice.nes",
            "",
        );
        job.refusals.add(
            ruya_gamedata::mover::Problem::HashMismatch,
            "planted/Pack.zip",
            "Torn.nes",
        );
    });
    assert_eq!(iface.job_problems_reply(&id), ("ok".to_owned(), vec![]));
    jobs.finish(&id, "ok", "", 1_764_460_900);
    let (status, problems) = iface.job_problems_reply(&id);
    assert_eq!(status, "ok");
    assert_record_served(
        FILE,
        "ScanProblem",
        &[
            ("a problem", record_signatures(&problems[0])),
            ("a duplicate", record_signatures(&problems[1])),
        ],
    );
    let text = |r: &Dict, k: &str| <&str>::try_from(&*r[k]).unwrap().to_owned();
    let served: Vec<[String; 4]> = problems
        .iter()
        .map(|p| ["file", "member", "reason", "code"].map(|k| text(p, k)))
        .collect();
    assert_eq!(
        served,
        [
            ["planted/Pack.zip", "Torn.nes", "damaged", "hash-mismatch"],
            ["planted/Twice.nes", "", "duplicate", "duplicate"],
        ]
        .map(|r| r.map(str::to_owned))
    );
    assert_eq!(
        iface.job_problems_reply("job-9"),
        ("not-found".to_owned(), vec![])
    );
    let (_, listed) = iface.list_jobs_reply();
    let counts = ["added", "duplicates", "not_games", "problems"]
        .map(|k| u32::try_from(&*listed[0].1[k]).unwrap());
    assert_eq!(counts, [4, 1, 3, 1]);
    let text = format!("{listed:?}");
    assert!(
        !text.contains("planted") && !text.contains("Torn"),
        "{text}"
    );
}

/// Import's checks over the bus's types, before Devices1 is asked (ADR-048 A12.2, the lead's
/// decisions of RUY-1384): an empty owner is not-allowed, a malformed owner or volume id or any
/// key of `args` invalid-argument, a corrupt index failed, a running job busy.
#[test]
fn import_refuses_what_is_not_of_its_form_a_corrupt_index_and_a_second_job() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let none = dict(&[]);
    let check = |volume: &str, owner: &str, args: &HashMap<String, OwnedVariant>| {
        iface
            .import_check(volume, owner, args)
            .err()
            .map(|s| s.as_str())
    };
    assert_eq!(
        check("/org/freedesktop/UDisks2/block_devices/sdb1", "p1", &none),
        None
    );
    assert_eq!(check("v1", "", &none), Some("not-allowed"));
    assert_eq!(check("v1", "p 1", &none), Some("invalid-argument"));
    assert_eq!(
        check("v1", &"p".repeat(33), &none),
        Some("invalid-argument")
    );
    assert_eq!(check("", "p1", &none), Some("invalid-argument"));
    assert_eq!(
        check(&"v".repeat(257), "p1", &none),
        Some("invalid-argument")
    );
    assert_eq!(check("v\u{202e}1", "p1", &none), Some("invalid-argument"));
    assert_eq!(
        check(
            "v1",
            "p1",
            &dict(&[("location", Variant::from("internal"))])
        ),
        Some("invalid-argument")
    );
    iface
        .jobs()
        .start(ROM_IMPORT, "p2", Goes::to("", "internal"), 0, 0)
        .unwrap();
    assert_eq!(check("v1", "p1", &none), Some("busy"));
    let broken = iface_with(
        Collection::new(
            Systems::parse(SYSTEMS).unwrap(),
            Err("index.json: not JSON".into()),
        ),
        state.path(),
    );
    assert_eq!(
        broken.import_check("v1", "p1", &none).err(),
        Some(Status::Failed)
    );
}

/// Move's checks over the bus's types (ADR-048 A42.8): an empty owner is not-allowed; an owner, a
/// filter or a location that is not of its form and any key of `args` invalid-argument; what the target is; a
/// corrupt index failed, a running job busy. What is at the target already is nothing to move. Its comment
/// names every code of the problems it can have.
#[test]
fn move_refuses_what_is_not_of_its_form_and_leaves_out_what_is_there() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let none = dict(&[]);
    let some = dict(&[("scan", Variant::from("s"))]);
    let check = |filter: &HashMap<String, OwnedVariant>, location: &str, owner: &str, args| {
        let asked = iface.move_check(filter, location, owner, args);
        asked.map(|asked| asked.map_or(0, |a| a.entries.len()))
    };
    assert_eq!(check(&none, "internal", "p1", &none), Ok(0));
    assert_eq!(check(&none, "internal", "", &some), Err(Status::NotAllowed));
    let sha1s = dict(&[("sha1s", Variant::from(vec!["a".repeat(40)]))]);
    let elsewhere = dict(&[("location", Variant::from("STICK"))]);
    for (filter, location, owner, args) in [
        (&none, "internal", "p 1", &none),
        (&none, "internal", "p1", &some),
        (&sha1s, "internal", "p1", &none),
        (&elsewhere, "internal", "p1", &none),
        (&none, "", "p1", &none),
        (&none, "STICK", "p1", &none),
    ] {
        let refused = check(filter, location, owner, args);
        assert_eq!(refused, Err(Status::InvalidArgument), "{location} {owner}");
    }
    assert_eq!(check(&none, ENTRY_A, "p1", &none), Err(Status::NotFound));
    iface
        .jobs()
        .start(ROM_IMPORT, "p1", Goes::to("", "internal"), 0, 0)
        .unwrap();
    assert_eq!(check(&none, "internal", "p1", &none), Err(Status::Busy));
    let systems = Systems::parse(SYSTEMS).unwrap();
    let broken = Collection::new(systems, Err("index.json: not JSON".into()));
    let broken = iface_with(broken, state.path());
    let refused = broken.move_check(&none, "internal", "p1", &none);
    assert_eq!(refused.err(), Some(Status::Failed));

    let xml = repo_file("api/dbus/org.ruyaos.GameData1.xml");
    let comment = |method: &str| {
        let method = format!("<method name=\"{method}\">");
        let (before, _) = xml.split_once(&method).unwrap();
        before.rsplit_once("<!--").unwrap().1
    };
    for problem in ruya_gamedata::relocate::Problem::ALL {
        let code = problem.code();
        assert!(comment("Move").contains(code), "{code}");
    }
    for problem in ruya_gamedata::check_job::Problem::ALL {
        let code = problem.code();
        assert!(comment("AddLocation").contains(code), "{code}");
    }
}

/// CountMove over the bus's types (RUY-2290): Move's filter, targets and refusals, the numbers 0 and `from`
/// "" with each of them; the entry that needs a system counts, and a job that runs refuses nothing.
#[test]
fn count_move_takes_moves_filter_and_refuses_as_move_does() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let none = dict(&[]);
    let from = |place: &str| dict(&[("location", Variant::from(place.to_owned()))]);
    let refused = |status: &str| (status.to_owned(), 0, 0, 0, 0, 0, String::new());
    let nothing = refused("ok");
    assert_eq!(iface.count_move_reply(&none, "internal"), nothing);
    let sha1s = dict(&[("sha1s", Variant::from(vec!["a".repeat(40)]))]);
    for (filter, location, status) in [
        (&sha1s, "internal", "invalid-argument"),
        (&from("STICK"), "internal", "invalid-argument"),
        (&none, "", "invalid-argument"),
        (&none, "STICK", "invalid-argument"),
        (&none, ENTRY_A, "not-found"),
    ] {
        let got = iface.count_move_reply(filter, location);
        assert_eq!(got, refused(status), "{location}");
        let moved = iface.move_check(filter, location, "p1", &none);
        assert_eq!(moved.err().map(|s| s.as_str()), Some(status), "{location}");
    }
    let job = iface.jobs();
    job.start(ROM_IMPORT, "p1", Goes::to("", "internal"), 0, 0)
        .unwrap();
    assert_eq!(iface.count_move_reply(&none, "internal"), nothing);
    let systems = Systems::parse(SYSTEMS).unwrap();
    let broken = Collection::new(systems, Err("index.json: not JSON".into()));
    let broken = iface_with(broken, state.path());
    let got = broken.count_move_reply(&none, "internal");
    assert_eq!(got, refused("failed"));
}

/// CancelJob over the bus's types: the owner rule on the actor given (A12.1 point 5, A12.2
/// point 1); ImportAvailable is false until Devices1 was read.
#[test]
fn cancel_job_applies_the_owner_rule_and_import_is_unavailable_at_first() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let (id, control) = iface
        .jobs()
        .start(ROM_IMPORT, "p1", Goes::to("", "internal"), 0, 0)
        .unwrap();
    assert_eq!(iface.cancel_job_reply(&id, "", true), "not-allowed");
    assert_eq!(iface.cancel_job_reply(&id, "p2", false), "not-allowed");
    assert_eq!(iface.cancel_job_reply("job-9", "p1", true), "not-found");
    assert!(!control.cancelled());
    assert_eq!(iface.cancel_job_reply(&id, "p2", true), "ok");
    assert!(control.cancelled());
    assert_eq!(iface.import_available_reply(), ("ok".to_owned(), false));
}

/// ruya-gamedata may call exactly one method of another service: Devices1.Storage.ListVolumes
/// (RUY-1384, the volume resolution of Import), a plain call with no property read.
#[test]
fn gamedata_may_call_list_volumes_only() {
    let baseline: serde_json::Value =
        serde_json::from_str(include_str!("../../../image/security-baseline.json")).unwrap();
    let methods = baseline["method_callers"]["ruya-gamedata"]["methods"]
        .as_array()
        .expect("ruya-gamedata has a method_callers entry");
    let calls: Vec<(&str, &str, &str, &str)> = methods
        .iter()
        .map(|m| {
            (
                m["destination"].as_str().unwrap(),
                m["path"].as_str().unwrap(),
                m["interface"].as_str().unwrap(),
                m["member"].as_str().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        calls,
        [(
            ruya_gamedata::devices::DEVICES_NAME,
            ruya_gamedata::devices::DEVICES_PATH,
            ruya_gamedata::devices::STORAGE_INTERFACE,
            "ListVolumes"
        )]
    );
}

/// ruya-gamedata may receive exactly two signals of Devices1 (ADR-048 A38 point 5, RUY-2196): the
/// volumes' and the argument-less `Connected`; no PropertiesChanged, which would show it the SSID and
/// the address. The bus policy's allows are these two (`lint-bus-policies.ps1`).
#[test]
fn gamedata_receives_two_signals_of_devices_only() {
    use ruya_gamedata::devices::{
        CONNECTED, DEVICES_NAME, DEVICES_PATH, NETWORK_INTERFACE, STORAGE_INTERFACE,
        VOLUMES_CHANGED,
    };
    let baseline: serde_json::Value =
        serde_json::from_str(include_str!("../../../image/security-baseline.json")).unwrap();
    let followers = baseline["signal_followers"]["followers"]
        .as_array()
        .expect("the followers' list");
    let mut received: Vec<[&str; 4]> = followers
        .iter()
        .filter(|f| f["follower"] == "ruya-gamedata")
        .map(|f| ["name", "path", "interface", "member"].map(|k| f[k].as_str().unwrap()))
        .collect();
    received.sort();
    assert_eq!(
        received,
        [
            [DEVICES_NAME, DEVICES_PATH, NETWORK_INTERFACE, CONNECTED],
            [
                DEVICES_NAME,
                DEVICES_PATH,
                STORAGE_INTERFACE,
                VOLUMES_CHANGED
            ],
        ]
    );
}

/// RUY-1745 (ADR-048 A16 point 1): Scan, ScanResult and CancelScan are the shell's (org.ruyaos.Caller
/// "shell", so the test above keeps them out of every method_callers list), and no service may
/// receive ScanFinished: no service_signals entry and no follower names it.
#[test]
fn the_scan_is_the_shells_alone() {
    let shell = shell_only();
    for member in ["Scan", "ScanResult", "CancelScan", "Import", "JobProblems"] {
        assert!(
            shell.iter().any(|m| m == member),
            "{member} is not the shell's"
        );
    }
    let baseline: serde_json::Value =
        serde_json::from_str(include_str!("../../../image/security-baseline.json")).unwrap();
    let text = baseline.to_string();
    assert!(
        !text.contains("ScanFinished"),
        "the baseline lets a service hear ScanFinished"
    );
    assert!(
        !text.contains("\"member\":\"Scan\""),
        "the baseline lets a service call Scan"
    );
}

/// A finished scan with a row per kind of group, an incomplete set and two problems (a file, an
/// archive's member).
fn found() -> Summary {
    Summary {
        status: "ok",
        reason: "",
        counts: Counts {
            files: 9,
            folders: 2,
            games: 3,
            bytes: 1234,
            duplicates: 1,
            not_games: 2,
            incomplete: 1,
            problems: 2,
        },
        to_stage: BTreeMap::new(),
        systems: vec![
            SystemRow {
                system: "psx".into(),
                games: 1,
                multi_disc: 1,
                bytes: 1000,
                unchecked: 0,
                duplicates: 2,
                room: 8192,
            },
            SystemRow {
                system: String::new(),
                games: 2,
                multi_disc: 0,
                bytes: 234,
                unchecked: 1,
                duplicates: 0,
                room: 4096,
            },
        ],
        incomplete: vec![ScanIncomplete {
            title: "Missing".into(),
            missing: vec!["Missing (Track 1).bin".into()],
        }],
        problems: vec![
            NamedProblem::new(Problem::UnsupportedArchive, "zip/Locked.zip", ""),
            NamedProblem::new(Problem::NestedArchive, "zip/Set.zip", "inner.zip"),
        ],
    }
}

/// RUY-1745 criterion 1: ScanResult's records have exactly their blocks' keys (a running scan's
/// Scan record with its counts 0 and no rows, a finished one's with its rows), and none names a
/// path, a mount or a volume. RUY-1885: the ScanProblem record, its reason the stable word and its
/// code the helper's name.
#[test]
fn the_scan_records_have_the_documented_keys() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let now = std::time::Instant::now();
    let (running, _) = iface.scans().start(&stick(), now).unwrap();
    let (status, scan, systems, incomplete, problems) = iface.scan_result_reply(&running);
    assert_eq!(status, "ok");
    assert!(systems.is_empty() && incomplete.is_empty() && problems.is_empty());
    assert_eq!(<&str>::try_from(&*scan["state"]).unwrap(), "running");
    assert_eq!(<&str>::try_from(&*scan["status"]).unwrap(), "");
    assert_eq!(u32::try_from(&*scan["games"]).unwrap(), 0);
    let running_scan = record_signatures(&scan);
    iface.scans().finish(&running, found(), now);
    let (status, scan, systems, incomplete, problems) = iface.scan_result_reply(&running);
    assert_eq!(status, "ok");
    assert_eq!(<&str>::try_from(&*scan["state"]).unwrap(), "finished");
    assert_eq!(u64::try_from(&*scan["bytes"]).unwrap(), 1234);
    assert_eq!(u32::try_from(&*scan["duplicates"]).unwrap(), 1);
    assert_record_served(
        FILE,
        "Scan",
        &[
            ("a running scan", running_scan),
            ("a finished one", record_signatures(&scan)),
        ],
    );
    assert_record_served(
        FILE,
        "ScanSystem",
        &[
            ("a system", record_signatures(&systems[0])),
            ("the entries that need one", record_signatures(&systems[1])),
        ],
    );
    assert_eq!(<&str>::try_from(&*systems[1]["system"]).unwrap(), "");
    assert_eq!(u32::try_from(&*systems[1]["unchecked"]).unwrap(), 1);
    assert_eq!(u32::try_from(&*systems[0]["duplicates"]).unwrap(), 2);
    assert_eq!(u64::try_from(&*systems[0]["room"]).unwrap(), 8192);
    assert_record_served(
        FILE,
        "ScanIncomplete",
        &[("an incomplete set", record_signatures(&incomplete[0]))],
    );
    let missing: Vec<String> =
        Vec::try_from(incomplete[0]["missing"].try_clone().unwrap()).unwrap();
    assert_eq!(missing, ["Missing (Track 1).bin"]);
    assert_record_served(
        FILE,
        "ScanProblem",
        &[
            ("a file", record_signatures(&problems[0])),
            ("an archive's member", record_signatures(&problems[1])),
        ],
    );
    let text = |r: &Dict, k: &str| <&str>::try_from(&*r[k]).unwrap().to_owned();
    let served: Vec<[String; 4]> = problems
        .iter()
        .map(|p| ["file", "member", "reason", "code"].map(|k| text(p, k)))
        .collect();
    assert_eq!(
        served,
        [
            ["zip/Locked.zip", "", "unsupported", "unsupported-archive"],
            ["zip/Set.zip", "inner.zip", "unsupported", "nested-archive"],
        ]
        .map(|r| r.map(str::to_owned))
    );
    assert_eq!(u32::try_from(&*scan["problems"]).unwrap(), 2);
    // The XML's list of the key's words is the one word list (ADR-048 A21.7 point 5).
    let words = quoted_values(&read_contract(FILE), "ScanProblem", "reason").unwrap();
    assert_eq!(words.expect("the key is documented"), REASONS);
    for record in std::iter::once(&scan)
        .chain(&systems)
        .chain(&incomplete)
        .chain(&problems)
    {
        for key in record.keys() {
            assert!(
                !(key.contains("path")
                    || key.starts_with("mount")
                    || key.starts_with("volume")
                    || key.contains("uuid")),
                "{key}"
            );
        }
    }
    let empty = ("not-found".to_owned(), Dict::new(), vec![], vec![], vec![]);
    assert_eq!(iface.scan_result_reply("scan-99"), empty);
    assert_eq!(iface.cancel_scan_reply("scan-99"), "not-found");
    assert_eq!(iface.cancel_scan_reply(&running), "ok");
    assert_eq!(iface.scan_result_reply(&running), empty);
}

/// RUY-1745 criterion 2: Scan's checks before Devices1 is asked: a volume id as Import's is
/// invalid-argument, a running import job busy, a corrupt index failed.
#[test]
fn scan_refuses_a_bad_volume_a_running_job_and_a_corrupt_index() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let check = |v: &str| iface.scan_check(v).err().map(|s| s.as_str());
    assert_eq!(check("/org/freedesktop/UDisks2/block_devices/sdb1"), None);
    for bad in ["", &"v".repeat(257), "v\u{202e}1"] {
        assert_eq!(check(bad), Some("invalid-argument"), "{bad:?}");
    }
    let (job, _) = iface
        .jobs()
        .start(ROM_IMPORT, "p1", Goes::to("", "internal"), 0, 0)
        .unwrap();
    assert_eq!(check("v1"), Some("busy"), "an import job runs");
    iface.jobs().finish(&job, "ok", "", 1);
    assert_eq!(check("v1"), None, "the job ended");
    let broken = iface_with(
        Collection::new(
            Systems::parse(SYSTEMS).unwrap(),
            Err("index.json: not JSON".into()),
        ),
        state.path(),
    );
    assert_eq!(broken.scan_check("v1").err(), Some(Status::Failed));
}

/// RUY-1745 criterion 2 (A16 point 6): Import's `args` over the bus's types: `systems` (only the
/// chosen groups, "" for the entries that need a system) needs a held `scan` of the same volume
/// that ended ok; `location` and any other key, a value of another type, `systems` without
/// `scan`, empty, longer than N+1, naming an unknown system or one twice are invalid-argument; a
/// scan that is not held, still runs, ended failed or was dropped by an unplug is not-found; one
/// of another volume invalid-argument; the check takes nothing.
#[test]
fn import_takes_a_held_scan_and_its_chosen_systems() {
    let state = tempfile::tempdir().unwrap();
    let iface = iface(state.path());
    let now = std::time::Instant::now();
    let check = |args: &HashMap<String, OwnedVariant>| iface.import_check("v1", "p1", args);
    let invalid = Err(Status::InvalidArgument);
    let (scan, _) = iface.scans().start(&stick(), now).unwrap();
    let with = |systems: Vec<&str>| {
        let systems: Vec<String> = systems.into_iter().map(str::to_owned).collect();
        dict(&[
            ("scan", Variant::from(scan.clone())),
            ("systems", Variant::from(systems)),
        ])
    };
    assert_eq!(
        check(&dict(&[("scan", Variant::from(scan.clone()))])).err(),
        Some(Status::NotFound),
        "it still runs"
    );
    iface.scans().finish(&scan, found(), now);
    let args = check(&with(vec!["psx", ""])).unwrap();
    assert_eq!(args.scan.as_deref(), Some(scan.as_str()));
    assert_eq!(args.wanted, Wanted::Only(vec!["psx".into(), String::new()]));
    let args = check(&dict(&[("scan", Variant::from(scan.clone()))])).unwrap();
    assert_eq!(args.wanted, Wanted::Every, "a scan alone: every group");
    assert_eq!(check(&dict(&[])).unwrap().wanted, Wanted::Every);
    for bad in [
        dict(&[("location", Variant::from("internal"))]),
        dict(&[("systems", Variant::from(vec!["psx"]))]),
        dict(&[("scan", Variant::from(7u32))]),
        dict(&[
            ("scan", Variant::from(scan.clone())),
            ("systems", Variant::from("psx")),
        ]),
        dict(&[
            ("scan", Variant::from(scan.clone())),
            ("location", Variant::from("internal")),
        ]),
        with(vec![]),
        with(vec!["psx", "psx"]),
        with(vec!["snes"]),
        with(vec!["PSX"]),
        with(vec!["psx", "", "nes"]),
    ] {
        assert_eq!(check(&bad), invalid, "{bad:?}");
    }
    assert_eq!(
        iface.import_check("v2", "p1", &with(vec!["psx"])).err(),
        Some(Status::InvalidArgument),
        "a scan of another volume"
    );
    assert_eq!(
        check(&dict(&[("scan", Variant::from("scan-99"))])).err(),
        Some(Status::NotFound)
    );
    // The checks took nothing; an unplug drops the scan: not-found in ScanResult and Import.
    assert_eq!(iface.scan_result_reply(&scan).0, "ok");
    iface
        .scans()
        .volumes(&[], Path::new("/run/media/ruya-shell"), now);
    assert_eq!(iface.scan_result_reply(&scan).0, "not-found");
    assert_eq!(check(&with(vec!["psx"])).err(), Some(Status::NotFound));
    // A scan that ended failed is no preview to import.
    let (failed, _) = iface.scans().start(&stick(), now).unwrap();
    iface
        .scans()
        .finish(&failed, Summary::ended("failed", "helper-failed"), now);
    assert_eq!(
        check(&dict(&[("scan", Variant::from(failed))])).err(),
        Some(Status::NotFound)
    );
}
