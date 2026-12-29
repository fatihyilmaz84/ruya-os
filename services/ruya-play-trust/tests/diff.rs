//! What an update changes in the requests (RUY-851, 05 §8): added, removed and the high-risk ones
//! added.

use ruya_play_format::manifest::Permissions;
use ruya_play_trust::{assess, diff, words, Asks, Risk, Tier};

fn keys(rs: &[ruya_play_trust::Request]) -> Vec<String> {
    rs.iter()
        .map(|r| {
            if r.value == "true" || r.value.is_empty() {
                r.key.clone()
            } else {
                format!("{}:{}", r.key, r.value)
            }
        })
        .collect()
}

fn installed() -> Permissions {
    Permissions {
        input: "controllers".into(),
        multiarch: true,
        ..Permissions::default()
    }
}

#[test]
fn the_same_requests_change_nothing() {
    let a = assess(Tier::Developer, Asks::permissions_only(&installed()));
    let d = diff(&a, &a);
    assert!(d.added.is_empty() && d.removed.is_empty() && d.high_risk_added.is_empty());
}

#[test]
fn adding_network_shows_it() {
    let old = assess(Tier::Developer, Asks::permissions_only(&installed()));
    let new = assess(
        Tier::Developer,
        Asks::permissions_only(&Permissions {
            network: true,
            ..installed()
        }),
    );
    let d = diff(&old, &new);
    assert_eq!(keys(&d.added), ["network"]);
    assert_eq!(d.added[0].risk, Risk::Medium);
    assert_eq!(
        words(&d.added[0].key, &d.added[0].value),
        "Uses the network"
    );
    assert!(d.removed.is_empty());
    assert!(d.high_risk_added.is_empty(), "network alone is medium");
}

#[test]
fn adding_devel_is_high_risk() {
    let old = assess(Tier::Developer, Asks::permissions_only(&installed()));
    let new = assess(
        Tier::Developer,
        Asks::permissions_only(&Permissions {
            devel: true,
            ..installed()
        }),
    );
    let d = diff(&old, &new);
    assert_eq!(keys(&d.added), ["devel"]);
    assert_eq!(keys(&d.high_risk_added), ["devel"]);
}

#[test]
fn removing_and_changing_a_mode_are_listed() {
    let old = assess(Tier::Developer, Asks::permissions_only(&installed()));
    let new = assess(
        Tier::Developer,
        Asks::permissions_only(&Permissions {
            input: "all-devices".into(),
            ..Permissions::default()
        }),
    );
    let d = diff(&old, &new);
    assert_eq!(keys(&d.added), ["input:all-devices"]);
    assert_eq!(keys(&d.high_risk_added), ["input:all-devices"]);
    assert_eq!(keys(&d.removed), ["input:controllers", "multiarch"]);
}

#[test]
fn a_pair_that_becomes_complete_is_a_high_risk_addition() {
    let old = assess(
        Tier::Developer,
        Asks::permissions_only(&Permissions {
            network: true,
            ..Permissions::default()
        }),
    );
    let new = assess(
        Tier::Developer,
        Asks::permissions_only(&Permissions {
            network: true,
            removable_media: "read".into(),
            ..Permissions::default()
        }),
    );
    let d = diff(&old, &new);
    assert_eq!(
        keys(&d.added),
        ["removable_media:read", "network+removable_media"]
    );
    assert_eq!(keys(&d.high_risk_added), ["network+removable_media"]);
    assert_eq!(
        words("network+removable_media", ""),
        "Uses the network and reaches USB drives"
    );
}

#[test]
fn an_update_that_asks_for_a_platform_word_adds_one_low_risk_request() {
    let p = installed();
    let mut with = installed();
    with.platform = vec!["lifecycle".to_string()];
    let old = assess(Tier::Developer, Asks::permissions_only(&p));
    let new = assess(Tier::Developer, Asks::permissions_only(&with));
    let d = diff(&old, &new);
    assert_eq!(keys(&d.added), ["platform:lifecycle"]);
    assert_eq!(d.added[0].risk, Risk::Low);
    assert!(d.high_risk_added.is_empty() && d.removed.is_empty());
    assert_eq!(
        words(&d.added[0].key, &d.added[0].value),
        "Is told when it is paused or closed"
    );
    assert_eq!(keys(&diff(&new, &old).removed), ["platform:lifecycle"]);
}

#[test]
fn an_update_that_needs_a_rom_adds_the_door_at_low_risk() {
    // ADR-039 amendment (RUY-1937): "The update adds: Asks for your own copy of a game", no PIN.
    let p = installed();
    let old = assess(Tier::Developer, Asks::permissions_only(&p));
    let new = assess(
        Tier::Developer,
        Asks {
            permissions: &p,
            rom: true,
        },
    );
    let d = diff(&old, &new);
    assert_eq!(keys(&d.added), ["requires.rom"]);
    assert_eq!(d.added[0].risk, Risk::Low);
    assert!(d.high_risk_added.is_empty() && d.removed.is_empty());
    assert_eq!(
        words(&d.added[0].key, &d.added[0].value),
        "Asks for your own copy of a game"
    );
    // A build that no longer needs it drops it.
    assert_eq!(keys(&diff(&new, &old).removed), ["requires.rom"]);
}
