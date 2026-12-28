//! RUY-403: the interface ruya-profiles serves is the one in api/dbus/org.ruyaos.Profiles1.xml, and
//! so are the records of its two lists (RUY-885).

use std::time::Instant;

use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, read_contract, record_lines,
    record_signatures, status_drift,
};
use ruya_looks::Looks;
use ruya_profiles::accounts::NoAccounts;
use ruya_profiles::dbus::{DynAccounts, ProfilesIface, Record};
use ruya_profiles::service::Fields;
use ruya_profiles::store::Store;
use ruya_profiles::{ProfileService, Status};

const FILE: &str = "org.ruyaos.Profiles1.xml";
/// What no reader of ListLooks may see.
const CONSOLE_NAME: &str = "Planted Console Name";
const PIN: &str = "739164";

/// An admin with every choice made, signed in, and a temporary guest.
fn iface() -> ProfilesIface {
    let dir = tempfile::tempdir().expect("temp dir");
    let store = Store::open(dir.path().join("profiles.toml")).expect("an empty store opens");
    let accounts: DynAccounts = Box::new(NoAccounts);
    let looks = "[[color]]\nid = \"blue\"\nvalue = \"#3a5bd9\"\n[[avatar]]\nid = \"robot\"\n";
    let mut svc = ProfileService::new(store, accounts, Looks::parse(looks).unwrap());
    let profile: Fields = [
        ("name", CONSOLE_NAME),
        ("role", "admin"),
        ("player_name", "Ace"),
        ("avatar", "robot"),
        ("color", "blue"),
    ]
    .map(|(k, v)| (k.to_owned(), Some(v.to_owned())))
    .into();
    let now = Instant::now();
    let (made, _) = svc.create_profile("", "", &profile, PIN, now);
    assert_eq!(made.status, Status::Ok);
    assert_eq!(svc.switch_to("p1", PIN, now).status, Status::Ok);
    assert_eq!(svc.create_guest().status, Status::Ok);
    ProfilesIface::new(svc)
}

fn lines(records: &[Record]) -> Vec<String> {
    records.iter().map(|r| record_lines(r).join("; ")).collect()
}

#[test]
fn profiles1_matches_the_contract() {
    let iface = iface();
    assert_serves(FILE, &iface, &[]);
    assert_interfaces_are(FILE, &["org.ruyaos.Profiles1"]);
    let served = |records: Vec<Record>| records.iter().map(record_signatures).collect::<Vec<_>>();
    for (name, records) in [
        ("Profile", served(iface.profile_records())),
        ("Look", served(iface.look_records())),
    ] {
        for record in records {
            assert_record_served(FILE, name, &[("served", record)]);
        }
    }
}

#[test]
fn the_statuses_are_the_contracts() {
    let all: Vec<&str> = Status::ALL.iter().map(|s| s.as_str()).collect();
    assert_eq!(
        status_drift(&read_contract(FILE), &all),
        Vec::<String>::new()
    );
}

#[test]
fn list_profiles_answers_the_whole_record_and_no_guest() {
    assert_eq!(
        lines(&iface().profile_records()),
        [format!(
            "avatar s \"robot\"; color s \"blue\"; has_pin b true; id s \"p1\"; \
             name s \"{CONSOLE_NAME}\"; player_name s \"Ace\"; role s \"admin\""
        )]
    );
}

/// Exactly these keys and values: no name of the console and no word about a PIN.
#[test]
fn list_looks_never_has_the_console_name_or_the_pin() {
    let looks = lines(&iface().look_records());
    assert_eq!(
        looks,
        [
            "avatar s \"robot\"; color s \"blue\"; guest b false; id s \"p1\"; \
             player_name s \"Ace\"; role s \"admin\"",
            "avatar s \"\"; color s \"\"; guest b true; id s \"p2\"; \
             player_name s \"\"; role s \"guest\"",
        ]
    );
    for planted in [CONSOLE_NAME, PIN, "pin", "argon2"] {
        assert!(!looks.concat().contains(planted), "{planted}");
    }
    let profiles = lines(&iface().profile_records()).concat();
    for secret in [PIN, "argon2"] {
        assert!(!profiles.contains(secret), "{secret}");
    }
}
