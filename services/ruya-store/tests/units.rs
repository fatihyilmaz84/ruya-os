//! The image's units: the first app the console starts finds today's sandbox floor (RUY-2225,
//! ADR-048 A15 amendment (p)).

use ruya_contract_test::unit_files::{one, repo_file, values};

/// Whether `text` names `unit` in one of its `key=` lines.
fn names(text: &str, key: &str, unit: &str) -> bool {
    values(text, key)
        .iter()
        .any(|value| value.split_whitespace().any(|v| v == unit))
}

#[test]
fn the_store_is_started_once_the_floors_are_written() {
    let store = repo_file("image/rootfs/usr/lib/systemd/system/ruya-store.service");
    // READY=1 is sent by `main.rs` (`report_ready`), after the bus name and the floors.
    assert_eq!(one(&store, "Type"), "notify");
    assert_eq!(one(&store, "NotifyAccess"), "main");
    assert_eq!(one(&store, "BusName"), "org.ruyaos.Store1");
}

/// Ordered only: a store that does not start keeps no app from starting.
#[test]
fn the_session_service_starts_after_the_store_and_does_not_need_it() {
    let session = repo_file("image/rootfs/usr/lib/systemd/system/ruya-session.service");
    assert!(names(&session, "After", "ruya-store.service"));
    for key in ["Requires", "BindsTo", "Requisite", "PartOf"] {
        assert!(!names(&session, key, "ruya-store.service"), "{key}");
    }
}
