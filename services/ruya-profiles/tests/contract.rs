//! RUY-403: the interface ruya-profiles serves is the one in api/dbus/org.ruyaos.Profiles1.xml, and
//! so are the records of its two lists (RUY-885).

use std::collections::HashMap;
use std::time::Instant;

use futures_lite::StreamExt;
use ruya_contract_test::pair::{served, within_a_minute};
use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, read_contract, record_lines,
    record_signatures, status_drift,
};
use ruya_looks::Looks;
use ruya_profiles::accounts::NoAccounts;
use ruya_profiles::dbus::{DynAccounts, ProfilesIface, Record, BUS_NAME, OBJECT_PATH};
use ruya_profiles::service::Fields;
use ruya_profiles::store::Store;
use ruya_profiles::{ProfileService, Status};
use zbus::message::Type;
use zbus::{MessageStream, Variant};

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

/// A store from before RUY-74: a colour where the avatar's id is now, and no colour. Neither list
/// answers what the file says.
#[test]
fn an_old_store_is_answered_with_the_catalogues_ids_only() {
    let dir = tempfile::tempdir().expect("temp dir");
    let file = dir.path().join("profiles.toml");
    let old = "next_id = 1\n\n[[profile]]\nid = \"p1\"\nname = \"Old\"\navatar = \"#3a5bd9\"\nrole = \"admin\"\n";
    std::fs::write(&file, old).expect("the old store");
    let looks = "[[color]]\nid = \"red\"\nvalue = \"#c8372b\"\n[[color]]\nid = \"blue\"\nvalue = \"#3a5bd9\"\n";
    let accounts: DynAccounts = Box::new(NoAccounts);
    let store = Store::open(file).expect("it opens");
    let svc = ProfileService::new(store, accounts, Looks::parse(looks).unwrap());
    let iface = ProfilesIface::new(svc);
    for records in [iface.profile_records(), iface.look_records()] {
        let records = lines(&records);
        assert!(
            records[0].starts_with("avatar s \"\"; color s \"red\"; "),
            "{records:?}"
        );
    }
}

/// Readers keep the lists until ProfilesChanged: an update that was made sends it before its reply,
/// a refused one does not.
#[test]
fn update_profile_says_that_the_profiles_changed() {
    within_a_minute(async {
        let (_service, client) = served(OBJECT_PATH, iface()).await;
        let mut messages = MessageStream::from(&client);
        let calls = [
            (Variant::from("Bo"), "ok", 1),
            (Variant::from(7u32), "invalid", 0),
        ];
        for (value, status, signals) in calls {
            let changes = HashMap::from([("player_name", value)]);
            let reply = client
                .call_method(
                    None::<&str>,
                    OBJECT_PATH,
                    Some(BUS_NAME),
                    "UpdateProfile",
                    &("p1", changes),
                )
                .await
                .expect("answered");
            assert_eq!(reply.body().deserialize::<String>().unwrap(), status);
            let mut heard = 0;
            loop {
                let message = messages.next().await.expect("open").expect("a message");
                if message.message_type() != Type::Signal {
                    break;
                }
                let header = message.header();
                heard += u32::from(header.member().is_some_and(|m| m == "ProfilesChanged"));
            }
            assert_eq!(heard, signals, "{status}");
        }
    });
}
