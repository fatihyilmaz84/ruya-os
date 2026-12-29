//! RUY-403: the interfaces ruya-platform serves are the ones in api/dbus/org.ruyaos.Platform1.xml,
//! and the developer mock's control interface the one in org.ruyaos.Platform1Mock.xml (RUY-158).
//! RUY-1357: the ROM door's Roms and its Manage members, their records and their statuses.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::{Arc, Mutex};

use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, member_annotations,
    member_comments, parse, parse_records, read_contract, record_signatures, served_xml,
};
use ruya_platform::builds::AppList;
use ruya_platform::dbus::{Checks, LifecycleIface, ManageIface, Shared};
use ruya_platform::gamedata::{
    Actor, Cover, Entry, Filter, Fix, GameData, GameDataManage, GameDataStatus, ManageFilter,
    Setting, SystemCount,
};
use ruya_platform::library1::{LibraryClient, LibraryRefusal, PlayApps, PlayWith};
use ruya_platform::players::{Player, PLAYER_KEYS};
use ruya_platform::players_dbus::{player_record, PlayersIface};
use ruya_platform::procfs::{NoProcfs, SystemUsers};
use ruya_platform::record::Table;
use ruya_platform::registry::Registry;
use ruya_platform::roms::{ArgValue, Args, Pending, REQUEST_KEYS, ROM_KEYS};
use ruya_platform::roms_dbus::{request_record, BusFd, Dict, GameDataClient, RomsIface};
use ruya_platform::roms_manage::{
    ManagePending, CANDIDATE_KEYS, ENTRY_KEYS, JOB_KEYS, KEPT_KEYS, LOCATION_KEYS,
    MANAGE_REQUEST_KEYS, SETTINGS_KEYS,
};
use ruya_platform::roms_manage_dbus::{
    manage_request_record, BusManage, ManageRecord, RomsManageIface,
};
use ruya_platform::saves::{Games, Page, Saves, SavesRecord, SavesStatus};
use ruya_platform::saves_manage::{self, AppNames};
use ruya_platform::saves_manage_dbus::{SavesClient, SavesManageIface};
use ruya_platform::store::Store;
use ruya_platform::{Platform, Status};

const FILE: &str = "org.ruyaos.Platform1.xml";
#[cfg(feature = "dev-mock")]
const MOCK_FILE: &str = "org.ruyaos.Platform1Mock.xml";
const PLAYERS: &str = "org.ruyaos.Platform1.Players";
const ROMS: &str = "org.ruyaos.Platform1.Roms";
const MANAGE: &str = "org.ruyaos.Platform1.Manage";
const ROMS_MANAGE: &str = "org.ruyaos.Platform1.RomsManage";
const SAVES_MANAGE: &str = "org.ruyaos.Platform1.SavesManage";

/// What the door serves but does not build here: zbus has no fd type off Unix, so the host
/// build serves no OpenRom and no OpenRomArt (the Linux build, CI and the image, compares both).
fn roms_not_built() -> &'static [&'static str] {
    if cfg!(target_os = "linux") {
        &[]
    } else {
        &["OpenRom", "OpenRomArt"]
    }
}

/// A GameData1 that answers nothing: the interfaces' shape does not depend on it.
struct NoGameData;

impl GameData for NoGameData {
    type Value = zbus::OwnedVariant;
    type Record = Dict;
    type Fd = BusFd;

    async fn list_entries(
        &self,
        _filter: &Filter,
        _offset: u32,
        _limit: u32,
    ) -> Result<Vec<Entry<Dict>>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }

    async fn open_entry(
        &self,
        _id: &str,
        _holder: &str,
    ) -> Result<Vec<(String, BusFd)>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }

    async fn set_held(&self, _holder: &str, _ids: &[String]) -> Result<(), GameDataStatus> {
        Err(GameDataStatus::Failed)
    }

    async fn open_art(&self, _ids: &[String]) -> Result<Vec<Cover<BusFd>>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
}

fn core(dir: &tempfile::TempDir) -> Shared {
    let registry = Registry::served().expect("registers");
    let store = Store::open(&dir.path().join("platform")).expect("opens");
    Arc::new(Mutex::new(Platform::new(
        Box::new(NoProcfs),
        Box::new(SystemUsers),
        store,
        registry,
    )))
}

fn no_apps() -> Arc<AppList> {
    Arc::new(AppList::new(|| async { None }))
}

fn roms(core: Shared) -> RomsIface<NoGameData> {
    let (wake, _) = async_channel::bounded(1);
    RomsIface::new(
        core,
        Arc::new(NoGameData),
        no_apps(),
        Arc::new(async_executor::Executor::new()),
        wake,
    )
}

/// The manager door's members declared and not served: none. OpenArt is served
/// since RUY-1834, but zbus has no fd type off Unix, so the host build serves it not (the
/// Linux build, CI and the image, compares it); DeleteArtwork is served everywhere. Play is served
/// since RUY-1416, HasApp, DefaultApp and ChooseDefaultApp since RUY-1817.
fn roms_manage_not_built() -> &'static [&'static str] {
    if cfg!(target_os = "linux") {
        &[]
    } else {
        &["OpenArt"]
    }
}

/// GameData1's manager side, which answers nothing either (the manager door's OpenArt is the ROM
/// door's GameData1 OpenArt, so one fake is both).
impl GameDataManage for NoGameData {
    type Value = zbus::OwnedVariant;

    async fn manage_list(
        &self,
        _: &ManageFilter,
        _: u32,
        _: u32,
    ) -> Result<Vec<ManageRecord>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn manage_systems(&self) -> Result<Vec<SystemCount>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn candidates(&self, _: &str, _: &str) -> Result<Vec<ManageRecord>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn fix_match(&self, _: &str, _: &Fix) -> Result<(), GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn set_system(&self, _: &[String], _: &str) -> Result<Vec<ManageRecord>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn get_settings(&self) -> Result<ManageRecord, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn set_setting(&self, _: Setting) -> Result<(), GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn list_jobs(&self) -> Result<Vec<(String, ManageRecord)>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn cancel_job(&self, _: &str, _: &Actor) -> Result<(), GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn import_available(&self) -> Result<bool, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn list_locations(&self) -> Result<Vec<ManageRecord>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
    async fn delete_artwork(&self) -> Result<(), GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
}

/// Library1, which answers nothing.
struct NoLibrary;
impl PlayWith for NoLibrary {
    async fn play_apps(&self, _: &str, _: &str) -> Result<PlayApps, LibraryRefusal> {
        Err(LibraryRefusal::Failed)
    }
}

/// RomsManage over `gd` and `library`, as `main.rs` and the mock build it.
fn roms_manage<M: BusManage, L: PlayWith + 'static>(
    core: Shared,
    gd: Arc<M>,
    library: L,
) -> RomsManageIface<M, L> {
    let (wake, _) = async_channel::bounded(1);
    let after = Arc::new(async_executor::Executor::new());
    RomsManageIface::new(core, gd, Arc::new(library), after, wake)
}

/// The service's own door (`main.rs`, RUY-1677): RomsManage over the GameData1 client, the one
/// client of both ROM doors. A bus-less test cannot build the client (it holds a bus
/// connection), so this holds the type: the client is a `BusManage` and the interface over it is
/// a zbus interface. Its members are generated from the one `#[interface]` impl whatever the
/// GameData1 behind it, and `assert_serves` compares them over a fake here and over the mock's
/// collection (`the_mock_serves_the_contract_and_its_control_interface`).
#[allow(dead_code)]
fn the_services_door(core: Shared, conn: zbus::Connection) -> impl zbus::object_server::Interface {
    let library = LibraryClient::new(conn.clone());
    roms_manage(core, Arc::new(GameDataClient::new(conn)), library)
}

/// The service's own saves door over its Saves1 client, as [`the_services_door`].
#[allow(dead_code)]
fn the_services_saves_door(
    core: Shared,
    conn: zbus::Connection,
) -> impl zbus::object_server::Interface {
    let names = Arc::new(LibraryClient::new(conn.clone()));
    SavesManageIface::new(core, Arc::new(SavesClient::new(conn)), names)
}

/// A Saves1 and a Library1 that answer nothing: the interface's shape does not depend on them.
struct NoSaves;

impl Saves for NoSaves {
    async fn list_games(&self, _: &str, _: u32, _: u32) -> Result<Games, SavesStatus> {
        Err(SavesStatus::Failed)
    }
    async fn list_slots(&self, _: &str, _: &str, _: u32, _: u32) -> Result<Page, SavesStatus> {
        Err(SavesStatus::Failed)
    }
    async fn list_versions(&self, _: &str, _: &str, _: u32, _: u32) -> Result<Page, SavesStatus> {
        Err(SavesStatus::Failed)
    }
    async fn list_damaged(&self, _: &str, _: &str, _: u32, _: u32) -> Result<Page, SavesStatus> {
        Err(SavesStatus::Failed)
    }
    async fn list_jobs(&self, _: &str) -> Result<Vec<SavesRecord>, SavesStatus> {
        Err(SavesStatus::Failed)
    }
    async fn keep(&self, _: &str, _: &str) -> Result<String, SavesStatus> {
        Err(SavesStatus::Failed)
    }
    async fn set_kept(&self, _: &str, _: &str, _: bool) -> Result<String, SavesStatus> {
        Err(SavesStatus::Failed)
    }
}

impl AppNames for NoSaves {
    async fn app_names(&self, _: &[String]) -> Option<HashMap<String, String>> {
        None
    }
}

#[test]
fn platform1_matches_the_contract() {
    let dir = tempfile::tempdir().expect("temp dir");
    let core = core(&dir);
    assert_serves(FILE, &LifecycleIface::new(core.clone()), &[]);
    let checks = Checks {
        enforce: true,
        shell_uid: None,
    };
    assert_serves(
        FILE,
        &ManageIface::new(
            core.clone(),
            checks,
            Arc::new(NoGameData),
            no_apps(),
            Arc::new(async_executor::Executor::new()),
        ),
        &[],
    );
    let after = Arc::new(async_executor::Executor::new());
    assert_serves(FILE, &PlayersIface::new(core.clone(), after), &[]);
    assert_serves(FILE, &roms(core.clone()), roms_not_built());
    assert_serves(
        FILE,
        &roms_manage(core.clone(), Arc::new(NoGameData), NoLibrary),
        roms_manage_not_built(),
    );
    let saves = SavesManageIface::new(core, Arc::new(NoSaves), Arc::new(NoSaves));
    assert_serves(FILE, &saves, &[]);
    assert_interfaces_are(
        FILE,
        &[
            "org.ruyaos.Platform1.Lifecycle",
            PLAYERS,
            ROMS,
            ROMS_MANAGE,
            SAVES_MANAGE,
            MANAGE,
        ],
    );
}

/// The manager door is open (RUY-1390, ADR-048 A12.2 points 6 and 7): every element of it, the
/// declared-only ones included, is tagged org.ruyaos.Stability `experimental` and Since 0 (the
/// bus-policy lint refuses its `public_bus_doors` entry otherwise), and CancelManage is not
/// declared (A12.10 point 3).
#[test]
fn the_manager_door_is_tagged_and_declares_no_cancel_manage() {
    let xml = read_contract(FILE);
    let members = &parse(&xml).expect("the contract parses")[ROMS_MANAGE];
    let stability = member_annotations(&xml, "org.ruyaos.Stability").expect("parses");
    let since = member_annotations(&xml, "org.ruyaos.Since").expect("parses");
    assert_eq!(members.len(), 27, "the manager door's elements");
    for key in members.keys() {
        let element = format!(
            "{ROMS_MANAGE}.{}",
            key.split_once(' ').expect("kind name").1
        );
        assert_eq!(
            stability.get(&element).map(String::as_str),
            Some("experimental"),
            "{element}"
        );
        assert_eq!(
            since.get(&element).map(String::as_str),
            Some("0"),
            "{element}"
        );
    }
    assert!(
        !members.keys().any(|k| k.ends_with(" CancelManage")),
        "CancelManage is not declared"
    );
    // RUY-1817 (ADR-048 A17.4, A17.5, A31): what a manager learns of the apps that play is a title and
    // three booleans, and it never names an app itself.
    for (member, shape) in [
        ("HasApp", "(in:s, out:s, out:b)"),
        ("DefaultApp", "(in:s, out:s, out:s, out:b, out:b)"),
        ("ChooseDefaultApp", "(in:s, out:s, out:s)"),
    ] {
        assert_eq!(members[&format!("method {member}")], shape, "{member}");
    }
}

/// Each table the doors rebuild their records from equals its XML record block, key for key and
/// signature for signature (ADR-048 A12.2 point 2); ManageEntry holds every Entry key with the
/// same signature.
#[test]
fn every_served_table_equals_its_record_block() {
    for (name, table) in [
        ("ManageEntry", ENTRY_KEYS),
        ("Location", LOCATION_KEYS),
        ("Candidate", CANDIDATE_KEYS),
        ("Settings", SETTINGS_KEYS),
        ("KeptEntry", KEPT_KEYS),
        ("ManageJob", JOB_KEYS),
        ("Entry", ROM_KEYS),
        ("SavedGame", saves_manage::GAME_KEYS),
        ("SavesApp", saves_manage::APP_KEYS),
        ("SavesSummary", saves_manage::SUMMARY_KEYS),
        ("SaveSlot", saves_manage::SLOT_KEYS),
        ("SaveVersion", saves_manage::VERSION_KEYS),
        ("VersionSlot", saves_manage::VERSION_SLOT_KEYS),
        ("SavesJob", saves_manage::JOB_KEYS),
    ] {
        assert_eq!(block(FILE, name), pairs(table), "{name}");
    }
    assert!(
        block(FILE, "Entry").is_subset(&block(FILE, "ManageEntry")),
        "ManageEntry holds every Entry key with its signature"
    );
    // GameData1 serves the manager's records with these blocks (RUY-1366): the door's tables
    // equal them too, so what GameData1 serves is what the door keeps, but a drive's `size`, which is
    // the shell's (RUY-2329).
    for (name, table, own) in [
        ("ManageEntry", ENTRY_KEYS, None),
        ("Location", LOCATION_KEYS, Some(("size", "t"))),
        ("Candidate", CANDIDATE_KEYS, None),
        ("KeptEntry", KEPT_KEYS, None),
        ("Settings", SETTINGS_KEYS, None),
    ] {
        let mut kept = pairs(table);
        if let Some((key, signature)) = own {
            assert!(
                kept.insert((key.to_owned(), signature.to_owned())),
                "the door's {name} has {key}"
            );
        }
        assert_eq!(
            block("org.ruyaos.GameData1.xml", name),
            kept,
            "GameData1 {name}"
        );
    }
    // Nor does a job say where a move's games come from.
    let jobs = block("org.ruyaos.GameData1.xml", "Job");
    let from = ("from".to_owned(), "s".to_owned());
    assert!(jobs.contains(&from), "GameData1's Job has from");
    assert!(!pairs(JOB_KEYS).contains(&from), "the door's has from");
}

/// What Saves1 serves is what the saves door keeps: each of its tables is Saves1's block, but for the app's name,
/// which the door adds, and the keys of a job that always say the same.
#[test]
fn the_saves_doors_tables_are_saves1s_records() {
    for (name, table) in [
        ("Game", saves_manage::GAME_KEYS),
        ("App", saves_manage::APP_KEYS),
        ("Summary", saves_manage::SUMMARY_KEYS),
        ("Slot", saves_manage::SLOT_KEYS),
        ("Version", saves_manage::VERSION_KEYS),
        ("VersionSlot", saves_manage::VERSION_SLOT_KEYS),
        ("Job", saves_manage::JOB_KEYS),
    ] {
        let (theirs, ours) = (block("org.ruyaos.Saves1.xml", name), pairs(table));
        let keys = |a: &BTreeSet<(String, String)>, b| -> Vec<String> {
            a.difference(b).map(|(key, _)| key.clone()).collect()
        };
        let added: &[&str] = if name == "App" { &["app_name"] } else { &[] };
        assert_eq!(keys(&ours, &theirs), added, "{name}");
        let left: &[&str] = if name == "Job" {
            &[
                "bytes_done",
                "bytes_total",
                "eta_s",
                "phase",
                "rate_bps",
                "resumable",
                "source",
            ]
        } else {
            &[]
        };
        assert_eq!(keys(&theirs, &ours), left, "{name}");
    }
}

/// Every element of the saves door is tagged, it has the members the door serves today and no other, and none
/// takes or tells a profile.
#[test]
fn the_saves_door_is_tagged_and_names_no_profile() {
    let xml = read_contract(FILE);
    let members = &parse(&xml).expect("the contract parses")[SAVES_MANAGE];
    let names: Vec<&str> = members.keys().map(String::as_str).collect();
    assert_eq!(
        names,
        [
            "method Keep",
            "method ListDamaged",
            "method ListGames",
            "method ListJobs",
            "method ListSlots",
            "method ListVersions",
            "method SetKept",
            "signal GamesChanged",
            "signal JobChanged",
        ]
    );
    assert_experimental(&xml, SAVES_MANAGE, &names);
    let door = xml
        .split(&format!("<interface name=\"{SAVES_MANAGE}\">"))
        .nth(1);
    let door = door
        .and_then(|d| d.split("</interface>").next())
        .expect("the door");
    assert!(!door.contains("<arg name=\"profile\""));
}

/// Every one of `names` ("<kind> <member>") of `interface` is tagged experimental, Since 0.
fn assert_experimental(xml: &str, interface: &str, names: &[&str]) {
    for (tag, value) in [("Stability", "experimental"), ("Since", "0")] {
        let tags = member_annotations(xml, &format!("org.ruyaos.{tag}")).expect("parses");
        for name in names {
            let member = name.split_once(' ').expect("kind name").1;
            let element = format!("{interface}.{member}");
            assert_eq!(
                tags.get(&element).map(String::as_str),
                Some(value),
                "{element}"
            );
        }
    }
}

/// RUY-2362: the whole of Players is one call and one signal that carries nothing, and a player is
/// these seven keys: a place, a colour and what nobody shares yet.
#[test]
fn a_player_is_seven_keys_and_the_signal_carries_nothing() {
    let xml = read_contract(FILE);
    let members = &parse(&xml).expect("the contract parses")[PLAYERS];
    let shapes: Vec<(&str, &str)> = members
        .iter()
        .map(|(k, v)| (k.as_str(), v.as_str()))
        .collect();
    assert_eq!(
        shapes,
        [
            ("method GetPlayers", "(out:s, out:aa{sv})"),
            ("signal PlayersChanged", "()"),
        ]
    );
    let names: Vec<&str> = members.keys().map(String::as_str).collect();
    assert_experimental(&xml, PLAYERS, &names);

    assert_eq!(block(FILE, "Player"), pairs(PLAYER_KEYS));
    let record = player_record(&Player {
        slot: 3,
        away: true,
        color: 0x5a_64_78,
    });
    let served = ("a player", record_signatures(&record));
    assert_record_served(FILE, "Player", &[served]);
    assert_eq!(record.len(), 7);
    let text = |key: &str| {
        <&str>::try_from(&*record[key])
            .expect("a string")
            .to_owned()
    };
    assert_eq!(text("name"), "Player 3");
    assert_eq!((text("id"), text("avatar")), (String::new(), String::new()));
    assert_eq!(bool::try_from(&*record["shared"]), Ok(false));
}

/// No record key either contract documents names a path, a mount, a volume, a directory or a drive's
/// UUID (`path`, `mount*`, `volume*`, `dir*`, `uuid`; ADR-048 A12 point 11, A12.1 point 6, A42.1), and no
/// RomsManage job record names `detail`, `app`, `source` or a profile. One key does: the `volume` of
/// GameData1's LocationDrive, what the shell gives AddLocation (A42.1); its one call is the shell's alone.
#[test]
fn no_documented_record_key_names_a_path_a_mount_a_volume_or_a_dir() {
    let names_a_place = |key: &str| {
        let k = key.to_ascii_lowercase();
        k.contains("path")
            || k.starts_with("mount")
            || k.starts_with("volume")
            || k.starts_with("dir")
            || k.contains("uuid")
    };
    for (file, served) in [
        // RUY-1390: the open door's records are among those read, so the check is never vacuous.
        (
            FILE,
            &[
                "Entry",
                "ManageEntry",
                "Location",
                "Candidate",
                "Settings",
                "ManageJob",
            ][..],
        ),
        (
            "org.ruyaos.GameData1.xml",
            &["ManageEntry", "Location", "Candidate", "Settings"][..],
        ),
    ] {
        let records = parse_records(&read_contract(file)).expect("the contract parses");
        for name in served {
            assert!(records.contains_key(*name), "{file} documents {name}");
        }
        for (name, keys) in records {
            for key in keys.keys() {
                let the_shells = file != FILE && name == "LocationDrive" && key == "volume";
                assert!(the_shells || !names_a_place(key), "{file} {name}: {key}");
            }
        }
    }
    let callers = member_annotations(
        &read_contract("org.ruyaos.GameData1.xml"),
        "org.ruyaos.Caller",
    )
    .expect("the contract parses");
    let caller = callers
        .iter()
        .find(|(member, _)| member.ends_with(".LocationDrives"));
    assert!(caller.is_some_and(|(_, who)| who == "shell"), "{caller:?}");
    // Nor does an argument of the manager door, in or out, of a method or a signal (RUY-1390).
    let xml = read_contract(FILE);
    let start = xml
        .find("<interface name=\"org.ruyaos.Platform1.RomsManage\">")
        .expect("declared");
    let body = &xml[start..];
    let body = &body[..body.find("</interface>").expect("closed")];
    let args: Vec<&str> = body
        .split("<arg name=\"")
        .skip(1)
        .filter_map(|rest| rest.split('"').next())
        .collect();
    assert!(args.len() > 30, "the door's arguments are read: {args:?}");
    for arg in args {
        assert!(!names_a_place(arg), "RomsManage argument {arg}");
    }
    let job = block(FILE, "ManageJob");
    for never in ["detail", "app", "source", "profile", "owner"] {
        assert!(job.iter().all(|(k, _)| k != never), "ManageJob: {never}");
    }
}

/// The ManageRequest record of ListAccessRequests is what the adapter builds
/// (`manage_request_record`), for every action's arguments.
#[test]
fn the_manage_request_record_has_the_documented_keys() {
    let pending = |action: &str, args: Args| ManagePending {
        seq: 1,
        request: "0".repeat(32),
        profile: "p1".into(),
        app: "org.ruyaos.RomManager".into(),
        action: action.into(),
        args,
    };
    let import: Args = [("location".to_owned(), ArgValue::Str("internal".into()))].into();
    let delete: Args = [("ids".to_owned(), ArgValue::Strs(vec!["0".repeat(32)]))].into();
    let choose: Args = [("system".to_owned(), ArgValue::Str("nes".into()))].into();
    let to: Args = [
        ("filter".to_owned(), ArgValue::Dict(delete.clone())),
        ("location".to_owned(), ArgValue::Str("internal".into())),
    ]
    .into();
    let moved = manage_request_record(&pending("move", to));
    let args: Dict = moved["args"].try_clone().unwrap().try_into().unwrap();
    let signatures = record_signatures(&args);
    let want = [("filter", "a{sv}"), ("location", "s")].map(|(k, v)| (k.into(), v.into()));
    assert_eq!(signatures, BTreeMap::from(want), "a move's args");
    let filter: Dict = args["filter"].try_clone().unwrap().try_into().unwrap();
    let ids = [("ids".to_owned(), "as".to_owned())];
    assert_eq!(record_signatures(&filter), BTreeMap::from(ids));
    let records = [
        manage_request_record(&pending("start-import", import)),
        manage_request_record(&pending("delete", delete)),
        manage_request_record(&pending("choose-default-app", choose)),
    ];
    let samples: Vec<(&str, BTreeMap<String, String>)> = vec![
        ("an import", record_signatures(&records[0])),
        ("a delete", record_signatures(&records[1])),
        ("a default app", record_signatures(&records[2])),
        ("a move", record_signatures(&moved)),
    ];
    assert_record_served(FILE, "ManageRequest", &samples);
    let served: BTreeSet<&str> = samples[0].1.keys().map(String::as_str).collect();
    assert_eq!(
        served,
        MANAGE_REQUEST_KEYS.iter().copied().collect(),
        "roms_manage::MANAGE_REQUEST_KEYS"
    );
}

/// Identity is never an argument (ADR-022): no Lifecycle method takes one, so an app cannot name
/// another app, instance or profile.
#[test]
fn no_lifecycle_method_takes_an_argument() {
    let dir = tempfile::tempdir().expect("temp dir");
    let served = served_xml(&LifecycleIface::new(core(&dir)));
    let interfaces = parse(&served).expect("the served XML parses");
    let lifecycle = &interfaces["org.ruyaos.Platform1.Lifecycle"];
    let methods: Vec<_> = lifecycle
        .iter()
        .filter(|(key, _)| key.starts_with("method "))
        .collect();
    assert_eq!(methods.len(), 2, "{methods:?}");
    for (key, shape) in methods {
        assert!(!shape.contains("in:"), "{key} takes an argument: {shape}");
    }
}

/// Manage broadcasts nothing of the lifecycle (RUY-1098 round 2): which app of which profile is
/// saving or stopping is the caller's answer, not a signal every listener could hear. Its only
/// signals are the two ROM doors' requests to the shell (RUY-1357, ADR-048 A11 point 3, A12
/// point 9): the card or sheet to show and its closing. The bus policy lets only root and
/// ruya-shell receive them; an app learns its own outcome from the unicast RomAccessResponse or
/// ManageResponse alone.
#[test]
fn manages_only_signals_are_the_rom_doors_requests_and_closings() {
    let contract = parse(&read_contract(FILE)).expect("the contract parses");
    let manage = &contract[MANAGE];
    let signals: Vec<&str> = manage
        .keys()
        .filter_map(|k| k.strip_prefix("signal "))
        .collect();
    assert_eq!(
        signals,
        [
            "AccessClosed",
            "AccessRequested",
            "ManageClosed",
            "ManageRequested"
        ]
    );
}

/// RUY-1455 (ADR-048 A15.4): the launch record's door. GrantLaunch takes the instance's scope
/// (profile, app, scope, ROM) and is root only; Roms.HeldChanged is an argument-less public
/// signal (experimental), so an app learns that it holds more, never what another holds.
#[test]
fn grant_launch_names_the_scope_and_held_changed_carries_nothing() {
    let dir = tempfile::tempdir().expect("temp dir");
    let served = served_xml(&roms(core(&dir)));
    let interfaces = parse(&served).expect("the served XML parses");
    assert_eq!(interfaces[ROMS]["signal HeldChanged"], "()", "no arguments");
    let contract = parse(&read_contract(FILE)).expect("the contract parses");
    assert_eq!(
        contract[MANAGE]["method GrantLaunch"],
        "(in:s, in:s, in:s, in:s, out:s)"
    );
    let xml = read_contract(FILE);
    let element = |tag: &str, name: &str| {
        let start = xml
            .find(&format!("<{tag} name=\"{name}\""))
            .expect("declared");
        let body = &xml[start..];
        body[..body.find(&format!("</{tag}>")).expect("closed")].to_owned()
    };
    let held = element("signal", "HeldChanged");
    assert!(
        held.contains("\"org.ruyaos.Stability\" value=\"experimental\""),
        "{held}"
    );
    let grant = element("method", "GrantLaunch");
    let names: Vec<&str> = grant
        .split("<arg name=\"")
        .skip(1)
        .filter_map(|a| a.split('"').next())
        .collect();
    assert_eq!(names, ["profile_id", "app_id", "scope", "rom_id", "status"]);
    assert!(
        grant.contains("\"org.ruyaos.Caller\" value=\"root\""),
        "{grant}"
    );
    assert!(
        !grant.contains("org.ruyaos.Stability"),
        "Manage stays internal"
    );
}

/// RUY-1630 (ADR-048 A15 amendment e): the record's end names the instance as NotifyLifecycle
/// does, (profile, scope), and is root only and internal like GrantLaunch.
#[test]
fn end_launch_names_the_instance_and_is_root_only() {
    let contract = parse(&read_contract(FILE)).expect("the contract parses");
    assert_eq!(contract[MANAGE]["method EndLaunch"], "(in:s, in:s, out:s)");
    let xml = read_contract(FILE);
    let start = xml.find("<method name=\"EndLaunch\"").expect("declared");
    let body = &xml[start..];
    let end = &body[..body.find("</method>").expect("closed")];
    let names: Vec<&str> = end
        .split("<arg name=\"")
        .skip(1)
        .filter_map(|a| a.split('"').next())
        .collect();
    assert_eq!(names, ["profile_id", "scope", "status"]);
    assert!(
        end.contains("\"org.ruyaos.Caller\" value=\"root\""),
        "{end}"
    );
    assert!(
        !end.contains("org.ruyaos.Stability"),
        "Manage stays internal"
    );
}

/// The (key, signature) pairs of the record block `name` of `file`.
fn block(file: &str, name: &str) -> BTreeSet<(String, String)> {
    let records = parse_records(&read_contract(file)).expect("the contract parses");
    let block = records
        .get(name)
        .unwrap_or_else(|| panic!("{file} has no {name} record block"));
    block
        .iter()
        .map(|(key, k)| (key.clone(), k.signature.clone()))
        .collect()
}

/// A table of the door (`record::Table`) as (key, signature) pairs.
fn pairs(table: Table) -> BTreeSet<(String, String)> {
    table
        .iter()
        .map(|(k, s)| ((*k).to_owned(), (*s).to_owned()))
        .collect()
}

/// ListRoms serves GameData1's Entry records rebuilt from its table (ADR-048 A10 point 9, A12.2
/// point 2): both files document the same Entry record, key for key, but `art_snap` and `art_title`,
/// which are the console's own (A35 point 13): no door's record names them, and `location`, which
/// only a manager sees (RUY-2329). The table is that block, each key with its signature.
#[test]
fn list_roms_documents_gamedata1s_entry_record() {
    let ours = parse_records(&read_contract(FILE)).expect("Platform1 parses");
    let theirs =
        parse_records(&read_contract("org.ruyaos.GameData1.xml")).expect("GameData1 parses");
    let mut shared = theirs["Entry"].clone();
    for own in ["art_snap", "art_title"] {
        assert!(shared.remove(own).is_some(), "GameData1's Entry has {own}");
        for (name, record) in &ours {
            assert!(!record.contains_key(own), "{name} has {own}");
        }
        for (name, table) in [("ROM_KEYS", ROM_KEYS), ("ENTRY_KEYS", ENTRY_KEYS)] {
            assert!(!table.iter().any(|(key, _)| *key == own), "{name}: {own}");
        }
    }
    assert!(shared.remove("location").is_some(), "GameData1's location");
    assert_eq!(ours["Entry"], shared);
    assert_eq!(
        block(FILE, "Entry"),
        pairs(ROM_KEYS),
        "roms::ROM_KEYS, the table ListRoms serves and the no-path key test reads"
    );
}

/// The Request record of ListAccessRequests is what the adapter builds (`request_record`), for
/// every scope's arguments.
#[test]
fn the_request_record_has_the_documented_keys() {
    let pending = |scope: &str, args: Args| Pending {
        seq: 1,
        request: "0".repeat(32),
        profile: "p1".into(),
        app: "org.example.Racer".into(),
        scope: scope.into(),
        args,
    };
    let s = |v: &str| ArgValue::Str(v.into());
    let pick: Args = [
        ("system".to_owned(), s("snes")),
        ("several".to_owned(), ArgValue::Bool(false)),
    ]
    .into();
    let all = Args::new();
    let records = [
        request_record(&pending("pick", pick)),
        request_record(&pending("all", all)),
    ];
    let samples: Vec<(&str, BTreeMap<String, String>)> = vec![
        ("a pick", record_signatures(&records[0])),
        ("all", record_signatures(&records[1])),
    ];
    assert_record_served(FILE, "Request", &samples);
    let served: BTreeSet<&str> = samples[0].1.keys().map(String::as_str).collect();
    assert_eq!(
        served,
        REQUEST_KEYS.iter().copied().collect(),
        "roms::REQUEST_KEYS"
    );
}

/// Every Roms member and every ROM member of Manage documents exactly the statuses the door
/// answers it with (the strings are `Status`'s, the one list `status.rs` checks against the
/// header), in argument order as `platform1_matches_the_contract` checks.
#[test]
fn every_rom_member_documents_its_statuses() {
    use Status::*;
    let table: &[(&str, &str, &[Status])] = &[
        (
            ROMS,
            "RequestRomAccess",
            &[
                Ok,
                NotAnApp,
                InvalidArgument,
                NotAllowed,
                Busy,
                RateLimited,
                Failed,
            ],
        ),
        (
            ROMS,
            "CancelRomAccess",
            &[
                Ok,
                NotAnApp,
                InvalidArgument,
                NotAllowed,
                RateLimited,
                Failed,
            ],
        ),
        (ROMS, "RomAccessResponse", &[Ok, Cancelled, Failed]),
        (
            ROMS,
            "ListRoms",
            &[
                Ok,
                NotAnApp,
                InvalidArgument,
                NotAllowed,
                RateLimited,
                Failed,
            ],
        ),
        (
            ROMS,
            "OpenRom",
            &[
                Ok,
                NotAnApp,
                InvalidArgument,
                NotAllowed,
                NotFound,
                TooManyFds,
                Unavailable,
                Busy,
                RateLimited,
                Failed,
            ],
        ),
        (
            ROMS,
            "OpenRomArt",
            &[
                Ok,
                NotAnApp,
                InvalidArgument,
                NotAllowed,
                Busy,
                RateLimited,
                Failed,
            ],
        ),
        (
            MANAGE,
            "AnswerAccess",
            &[
                Ok,
                InvalidArgument,
                NotAllowed,
                LimitReached,
                TooManyHeld,
                Failed,
            ],
        ),
        (MANAGE, "ListAccessRequests", &[Ok, NotAllowed, Failed]),
        (MANAGE, "HeldOpen", &[Ok, NotAllowed, Failed]),
        // RUY-1455: the launch record; a live record's scope is "invalid-argument", no swap.
        (MANAGE, "GrantLaunch", &[Ok, InvalidArgument, NotAllowed]),
        // RUY-1630: the record's end; idempotent "ok", an unknown profile "invalid-argument".
        (MANAGE, "EndLaunch", &[Ok, InvalidArgument, NotAllowed]),
        (
            MANAGE,
            "AnswerManage",
            &[Ok, InvalidArgument, NotAllowed, Failed],
        ),
    ];
    // RomsManage (ADR-048 A12 point 7, A12.2): the gate's answers on every member, and what each
    // adds.
    let gate: &[Status] = &[Ok, NotAnApp, NotAllowed, RateLimited, Failed];
    let with = |more: &[Status]| -> Vec<Status> { gate.iter().chain(more).copied().collect() };
    let manage: Vec<(&str, Vec<Status>)> = vec![
        ("ListEntries", with(&[InvalidArgument])),
        ("ListSystems", with(&[])),
        ("Candidates", with(&[InvalidArgument, NotFound])),
        ("FixMatch", with(&[InvalidArgument, NotFound, Busy])),
        // Its "not-found" and "unavailable" are reasons of `kept`, never its status.
        (
            "SetSystem",
            with(&[InvalidArgument, NotFound, Unavailable, Busy]),
        ),
        ("Delete", with(&[InvalidArgument, Busy])),
        ("StartImport", with(&[InvalidArgument, Busy])),
        // The last ones are how ManageResponse ends the request, never the call's own.
        (
            "Move",
            with(&[
                InvalidArgument,
                Busy,
                Cancelled,
                NotFound,
                Unavailable,
                ReadOnly,
            ]),
        ),
        ("AddLocation", with(&[InvalidArgument, Busy, Cancelled])),
        (
            "RemoveLocation",
            with(&[InvalidArgument, Busy, Cancelled, NotFound]),
        ),
        ("ListLocations", with(&[])),
        ("GetSettings", with(&[])),
        ("SetSetting", with(&[InvalidArgument])),
        // Its "running" is a state of a job, never its status.
        ("ListJobs", with(&[Running])),
        ("CancelJob", with(&[InvalidArgument, NotFound])),
        ("ImportAvailable", with(&[])),
        ("OpenArt", with(&[InvalidArgument, Busy])),
        (
            "ManageResponse",
            vec![
                Ok,
                Cancelled,
                NotAllowed,
                InvalidArgument,
                NotFound,
                Busy,
                NoApp,
                Unavailable,
                ReadOnly,
                Failed,
            ],
        ),
    ];
    // SavesManage (docs/specs/08-saves.md section 4.2): the same gate. The last statuses of ListJobs are reasons
    // of a job, never its own.
    let of_a_game = || with(&[InvalidArgument, NotFound]);
    let saves: Vec<(&str, Vec<Status>)> = vec![
        ("ListGames", with(&[InvalidArgument])),
        ("ListSlots", of_a_game()),
        ("ListVersions", of_a_game()),
        ("ListDamaged", of_a_game()),
        (
            "ListJobs",
            with(&[NotFound, Running, TooLarge, Unreadable, Interrupted]),
        ),
        (
            "Keep",
            with(&[
                InvalidArgument,
                NotFound,
                Running,
                TooLarge,
                Unreadable,
                Interrupted,
                Busy,
            ]),
        ),
        (
            "SetKept",
            with(&[InvalidArgument, NotFound, Interrupted, Busy]),
        ),
    ];
    let table: Vec<(&str, &str, &[Status])> = table
        .iter()
        .copied()
        .chain(
            manage
                .iter()
                .map(|(member, want)| (ROMS_MANAGE, *member, want.as_slice())),
        )
        .chain(
            saves
                .iter()
                .map(|(member, want)| (SAVES_MANAGE, *member, want.as_slice())),
        )
        .collect();
    let comments = member_comments(&read_contract(FILE)).expect("the contract parses");
    for (iface, member, want) in table {
        let comment = &comments[&format!("{iface}.{member}")];
        let named: BTreeSet<&str> = Status::ALL
            .iter()
            .map(|s| s.as_str())
            .filter(|s| comment.contains(&format!("\"{s}\"")))
            .collect();
        let want: BTreeSet<&str> = want.iter().map(|s| s.as_str()).collect();
        assert_eq!(named, want, "{member}");
    }
}

/// The three requests of the games on drives have A42.1's signatures while nothing serves them (RUY-2290),
/// and what the shell calls for a move has the same filter. No argument is a volume: the player names the
/// drive to the shell, never the app.
#[test]
fn the_drive_requests_are_declared_as_the_design_has_them() {
    let ours = parse(&read_contract(FILE)).expect("Platform1 parses");
    let ours = &ours[ROMS_MANAGE];
    let request = "out:s, out:s";
    for (member, takes) in [
        ("Move", "in:a{sv}, in:s, in:a{sv}"),
        ("AddLocation", "in:a{sv}"),
        ("RemoveLocation", "in:s, in:a{sv}"),
    ] {
        let want = format!("({takes}, {request})");
        assert_eq!(ours[&format!("method {member}")], want, "{member}");
    }
    let theirs = parse(&read_contract("org.ruyaos.GameData1.xml")).expect("GameData1 parses");
    assert_eq!(
        theirs["org.ruyaos.GameData1"]["method CountMove"],
        "(in:a{sv}, in:s, out:s, out:u, out:t, out:t, out:u, out:u, out:s)"
    );
}

/// Box art in batches (ADR-048 A33 point 1): the two doors and the GameData1 member behind them
/// have one signature.
#[test]
fn the_three_art_members_have_one_signature() {
    let shape = |file: &str, interface: &str, member: &str| {
        let contract =
            ruya_contract_test::parse(&read_contract(file)).expect("the contract parses");
        contract[interface][&format!("method {member}")].clone()
    };
    for (file, interface, member) in [
        (
            "org.ruyaos.GameData1.xml",
            "org.ruyaos.GameData1",
            "OpenArt",
        ),
        (FILE, ROMS_MANAGE, "OpenArt"),
        (FILE, ROMS, "OpenRomArt"),
    ] {
        assert_eq!(
            shape(file, interface, member),
            "(in:as, out:s, out:a(ssh))",
            "{interface}.{member}"
        );
    }
}

/// What the developer mock serves (RUY-158): the service's own Lifecycle, Manage, Roms and
/// RomsManage, so the mock cannot offer an element Platform1.xml lacks or miss one it has, and its control
/// interface, which is in a file of its own and never in Platform1.xml. Its collection's record
/// is GameData1's Entry record.
#[cfg(feature = "dev-mock")]
#[test]
fn the_mock_serves_the_contract_and_its_control_interface() {
    use ruya_platform::mock::{self, Instances, MockGameData, Objects, Processes, Scenario};
    struct NoProcesses;
    impl Processes for NoProcesses {
        fn pidfd_pid(&self, _pidfd: i32) -> Option<i32> {
            None
        }
        fn environ(&self, _pid: u32) -> std::io::Result<Vec<u8>> {
            Err(std::io::ErrorKind::Unsupported.into())
        }
        fn uid(&self, _pid: u32) -> std::io::Result<u32> {
            Err(std::io::ErrorKind::Unsupported.into())
        }
        fn open_pidfd(&self, _pid: u32) -> Option<Box<dyn ruya_platform::identity::OpenedPidfd>> {
            None
        }
    }
    let dir = tempfile::tempdir().expect("temp dir");
    let scenario = Arc::new(Instances::new(
        Scenario::parse(
            r#"{"profile": "p1", "profiles": ["p1"], "apps": {}, "entries": [
                {"id": "00112233445566778899aabbccddeeff", "system": "psx", "region": "World", "primary": 1, "members": [
                    {"name": "a.cue", "text": "FILE \"a.bin\" BINARY"}, {"name": "a.bin", "text": "a"}
                ]}
            ]}"#,
        )
        .expect("valid"),
    ));
    let store = Store::open(&dir.path().join("platform")).expect("opens");
    let core = mock::core(scenario.clone(), Box::new(NoProcesses), store).expect("registers");
    let gd = Arc::new(
        MockGameData::new(&dir.path().join("roms"), &scenario.entries, dir.path())
            .expect("written"),
    );
    let after = Arc::new(async_executor::Executor::new());
    let objects = Objects::new(core, scenario, gd.clone(), after);
    assert_serves(FILE, &objects.lifecycle, &[]);
    assert_serves(FILE, &objects.manage, &[]);
    assert_serves(FILE, &objects.players, &[]);
    assert_serves(FILE, &objects.roms, roms_not_built());
    assert_serves(FILE, &objects.roms_manage, roms_manage_not_built());
    assert_serves(FILE, &objects.saves_manage, &[]);
    assert_serves(MOCK_FILE, &objects.control, &[]);
    assert_interfaces_are(MOCK_FILE, &["org.ruyaos.Platform1Mock"]);

    let page = futures_lite::future::block_on(gd.list_entries(&Filter::default(), 0, 10))
        .expect("the mock's collection");
    assert_eq!(page.len(), 1);
    assert_eq!(page[0].record["members"].value_signature(), "a(sta{ss})");
    // A cue set is one disc (RUY-1590; the scenario's absent `discs`).
    assert_eq!(u32::try_from(&*page[0].record["discs"]), Ok(1));
    assert_record_served(
        "org.ruyaos.GameData1.xml",
        "Entry",
        &[("the mock's set", record_signatures(&page[0].record))],
    );
}

/// The rows of the baseline table `rows` whose `of` is `service` (and, of `signal_followers`, whose follower is
/// ruya-platform): their members.
fn members(rows: &serde_json::Value, of: &str, service: &str) -> Vec<String> {
    let rows = rows.as_array().expect("a table").iter();
    rows.filter(|row| row[of] == service && (of != "name" || row["follower"] == "ruya-platform"))
        .map(|row| row["member"].as_str().expect("a member").to_owned())
        .collect()
}

fn baseline() -> serde_json::Value {
    serde_json::from_str(include_str!("../../../image/security-baseline.json")).unwrap()
}

/// ADR-067 point 4: of Saves1 the door calls the seven methods it forwards and hears two signals. Not
/// DeleteVersion, which cannot be undone, nor what only root or the shell may call.
#[test]
fn of_the_saves_the_door_calls_what_it_forwards_and_never_deletes() {
    const SAVES1: &str = "org.ruyaos.Saves1";
    let baseline = baseline();
    let methods = &baseline["method_callers"]["ruya-platform"]["methods"];
    let methods = members(methods, "destination", SAVES1);
    assert_eq!(
        methods,
        [
            "ListGames",
            "ListSlots",
            "ListVersions",
            "ListDamaged",
            "ListJobs",
            "Keep",
            "SetKept"
        ]
    );
    let marked =
        member_annotations(&read_contract("org.ruyaos.Saves1.xml"), "org.ruyaos.Caller").unwrap();
    for member in methods {
        assert!(
            !marked.contains_key(&format!("{SAVES1}.{member}")),
            "{member}"
        );
    }
    let followers = &baseline["signal_followers"]["followers"];
    assert_eq!(
        members(followers, "name", SAVES1),
        ["GamesChanged", "JobChanged"]
    );
}

/// RUY-2362: of Input1 the door reads who is seated and hears that it changed: it seats nobody and moves
/// no route. Of Profiles1 it never asks for the console's names or who has a PIN.
#[test]
fn of_the_people_the_door_reads_their_seats_and_their_looks_only() {
    let baseline = baseline();
    let methods = &baseline["method_callers"]["ruya-platform"]["methods"];
    let followers = &baseline["signal_followers"]["followers"];
    const INPUT1: &str = "org.ruyaos.Input1";
    assert_eq!(members(methods, "destination", INPUT1), ["ListPlayers"]);
    assert_eq!(members(followers, "name", INPUT1), ["PlayersChanged"]);
    let doors = baseline["public_bus_doors"]["org.ruyaos.Platform1"].as_array();
    assert!(doors.expect("the doors").iter().any(|door| door == PLAYERS));
    const PROFILES1: &str = "org.ruyaos.Profiles1";
    assert_eq!(
        members(methods, "destination", PROFILES1),
        ["ListLooks", "Get", "GetAll"]
    );
    assert_eq!(
        members(followers, "name", PROFILES1),
        ["ProfilesChanged", "PropertiesChanged"]
    );
}

/// ADR-064 point 3 and ADR-048 A17.3: of Library1 the door every sandbox talks to calls these
/// methods and hears this signal, and nothing else (`lint-bus-policies.ps1` holds the bus policy to
/// the two tables, this holds the tables).
#[test]
fn of_the_library_the_door_reads_the_apps_who_plays_and_their_names_only() {
    const LIBRARY1: &str = "org.ruyaos.Library1";
    let baseline = baseline();
    let methods = &baseline["method_callers"]["ruya-platform"]["methods"];
    assert_eq!(
        members(methods, "destination", LIBRARY1),
        ["InstalledApps", "PlayWithCandidates", "AppNames"]
    );
    // Launching and storing a choice stay the shell's (ADR-048 A12.1, A17.3).
    let all = methods.as_array().expect("a table");
    assert!(all
        .iter()
        .all(|row| row["destination"] != "org.ruyaos.Session1"));
    let followers = &baseline["signal_followers"]["followers"];
    assert_eq!(
        members(followers, "name", LIBRARY1),
        ["InstalledAppsChanged"]
    );
}
