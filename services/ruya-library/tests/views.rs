//! RUY-1914: how a profile left the pages of the library, through the service: the calls over D-Bus
//! on a connected pair without a bus, by the cases (`api/cases/library-views.json`) the shell's mock
//! is tested with too, and what a restart keeps.

use std::collections::HashMap;
use std::path::Path;

use ruya_library::choices::Status;
use ruya_library::dbus::{Dict, LibraryIface, Sources, OBJECT_PATH};
use ruya_library::views::{MAX_SYSTEMS, PAGES, SIZES, SORTS};
use serde_json::{json, Value as Json};
use zbus::export::serde::Serialize;
use zbus::zvariant::{DynamicType, OwnedValue, Value};
use zbus::{Connection, MessageStream};

mod common;
use common::{choice_files, served, signalled, Lister};

const CASES: &str = include_str!("../../../api/cases/library-views.json");

fn library(state: &Path) -> LibraryIface {
    LibraryIface::new(Sources {
        lister: Box::new(Lister::default()),
        play_root: "/nonexistent".into(),
        play_runners: "/nonexistent".into(),
        choices_dir: state.to_path_buf(),
        systems: None,
    })
}

fn owned(value: impl Into<Value<'static>>) -> OwnedValue {
    OwnedValue::try_from(value.into()).unwrap()
}

/// The View record that `view` is in a case.
fn record(view: &Json) -> Dict {
    let entries = view.as_object().unwrap().iter();
    let value = |v: &Json| match v.as_str() {
        Some(text) => owned(text.to_owned()),
        None => owned(serde_json::from_value::<Vec<String>>(v.clone()).unwrap()),
    };
    entries.map(|(k, v)| (k.clone(), value(v))).collect()
}

async fn call(
    client: &Connection,
    method: &str,
    body: &(impl Serialize + DynamicType),
) -> zbus::Message {
    let interface = Some("org.ruyaos.Library1");
    let reply = client.call_method(None::<&str>, OBJECT_PATH, interface, method, body);
    reply.await.unwrap()
}

/// `GetViews`' answer as a case writes it.
async fn views(client: &Connection, profile: &str) -> (String, Json) {
    let reply = call(client, "GetViews", &(profile,)).await;
    let (status, views): (String, HashMap<String, Dict>) = reply.body().deserialize().unwrap();
    let json = |(key, value): (String, OwnedValue)| match String::try_from(value.clone()) {
        Ok(text) => (key, json!(text)),
        Err(_) => (key, json!(Vec::<String>::try_from(value).unwrap())),
    };
    let page = |(page, view): (String, Dict)| (page, view.into_iter().map(json).collect());
    (status, Json::Object(views.into_iter().map(page).collect()))
}

async fn set(client: &Connection, profile: &str, page: &str, view: &Dict) -> String {
    let reply = call(client, "SetView", &(profile, page, view)).await;
    reply.body().deserialize().unwrap()
}

#[test]
fn the_shared_cases_hold_over_d_bus() {
    let table: Json = serde_json::from_str(CASES).unwrap();
    let cases = table["cases"].as_array().unwrap();
    assert!(!cases.is_empty());
    for case in cases {
        zbus::block_on(run(case));
    }
}

async fn run(case: &Json) {
    let state = tempfile::tempdir().unwrap();
    let (_server, client) = served(library(state.path())).await;
    let mut messages = MessageStream::from(&client);
    for (n, step) in case["steps"].as_array().unwrap().iter().enumerate() {
        let at = format!("{}, step {}: {step}", case["name"], n + 1);
        if step.get("views").is_some() {
            let want = ("ok".to_owned(), step["views"].clone());
            assert_eq!(views(&client, "p1").await, want, "{at}");
            continue;
        }
        let mut view = step["set"].clone();
        if let Some(times) = step["times"].as_u64() {
            view["query"] = json!(view["query"].as_str().unwrap().repeat(times as usize));
        }
        if let Some(count) = step["systems"].as_u64() {
            view["system"] = json!((0..count).map(|n| format!("s{n}")).collect::<Vec<_>>());
        }
        let page = step["page"].as_str().unwrap();
        let status = set(&client, "p1", page, &record(&view)).await;
        assert_eq!(status, step["status"], "{at}");
        let want: &[&str] = if step["changed"] == true {
            &["p1"]
        } else {
            &[]
        };
        let heard = signalled(&mut messages, "ViewsChanged").await;
        assert_eq!(heard, want, "ViewsChanged, {at}");
    }
    assert_eq!(views(&client, "p2").await.1, json!({}), "another profile's");
}

/// Every system the image names can be chosen at once, and "pc" with them.
#[test]
fn every_system_of_the_image_can_be_chosen() {
    let file = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
    let named = ruya_systems::Systems::parse(file).unwrap().list().len();
    assert!(
        MAX_SYSTEMS > named,
        "{named} systems and pc, at most {MAX_SYSTEMS}"
    );
}

/// What the cases do not say: a key or a type that is not the record's, and a malformed profile.
#[test]
fn a_record_that_is_no_view_is_invalid() {
    let state = tempfile::tempdir().unwrap();
    let lib = library(state.path());
    for (key, value) in [
        ("colour", owned("red")),
        ("query", owned(7u32)),
        ("source", owned("rom")),
        ("system", owned(vec![7u32])),
        ("sort", owned(vec!["name"])),
    ] {
        let view = Dict::from([(key.to_owned(), value)]);
        let set = lib.set_page_view("p1", "games", &view);
        assert_eq!(set, Err(Status::Invalid), "{key}");
    }
    let many: Vec<String> = (0..=MAX_SYSTEMS).map(|n| format!("s{n}")).collect();
    let system = |systems: &[String]| record(&json!({ "system": systems }));
    let over = lib.set_page_view("p1", "games", &system(&many));
    assert_eq!(over, Err(Status::Invalid));
    let bad = lib.set_page_view("../x", "games", &Dict::new());
    assert_eq!(bad, Err(Status::Invalid));
    assert_eq!(lib.views("../x"), Err(Status::Invalid));
    assert_eq!(choice_files(state.path()), 0);
    let full = lib.set_page_view("p1", "games", &system(&many[1..]));
    assert_eq!(full, Ok(true));
}

#[test]
fn a_restart_keeps_each_profiles_views_and_the_defaults_leave_no_file() {
    let state = tempfile::tempdir().unwrap();
    let lib = library(state.path());
    let sort = |sort: &str| record(&json!({ "sort": sort }));
    assert_eq!(lib.set_page_view("p1", "games", &sort("name")), Ok(true));
    assert_eq!(lib.set_page_view("p2", "games", &sort("added")), Ok(true));
    let mine = lib.views("p1").unwrap();
    assert_ne!(lib.views("p2").unwrap(), mine);

    let again = library(state.path());
    assert_eq!(again.views("p1").unwrap(), mine);
    let back = again.set_page_view("p1", "games", &sort("played"));
    assert_eq!(back, Ok(true));
    assert!(again.views("p1").unwrap().is_empty());
    assert_eq!(choice_files(state.path()), 1, "p2's file only");
}

/// The words the contract lists are the service's, the default first.
#[test]
fn the_pages_sorts_and_sizes_are_the_contracts() {
    let xml = ruya_contract_test::read_contract("org.ruyaos.Library1.xml");
    let listed = |key: &str| {
        let words = ruya_contract_test::quoted_values(&xml, "View", key);
        words.unwrap().unwrap()
    };
    assert_eq!(listed("sort"), SORTS);
    assert_eq!(listed("size"), SIZES);
    let pages = PAGES.map(|page| format!("{page:?}")).join(" or ");
    assert!(xml.contains(&format!("A page is {pages};")));
}
