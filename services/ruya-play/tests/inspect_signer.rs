//! RUY-914: Play1's Inspect record serves `signer_name` (the manifest's developer name, only for a
//! package with a verified developer key) and `age_label` (the label of the manifest's OARS
//! answers, `ruya_flatpak::oars::age_label`, the Store's mapping); RUY-2009: `play_rom_*`, the ROM a
//! port needs.

mod common;

use common::*;
use ruya_play::dbus::inspect_record;
use ruya_play::MethodStatus;
use ruya_play_trust::TrustRecord;
use serde_json::json;
use std::collections::BTreeMap;
use zbus::{OwnedVariant, Variant};

fn record_of(pkg: Pkg) -> BTreeMap<String, OwnedVariant> {
    // Developer mode, so an unsigned package is inspected too.
    let h = Setup {
        developer_mode: true,
        ..Setup::with(pkg)
    }
    .build();
    let (status, report) = h.importer.inspect(&pkg_path("game.play"));
    assert_eq!(status, MethodStatus::Ok);
    inspect_record(&report.unwrap())
}

fn with_developer(name: &str) -> Fx {
    let mut fx = game();
    fx.manifest["developer"] = json!({ "name": name });
    fx
}

#[test]
fn a_signed_package_with_a_developer_serves_its_name_beside_the_key() {
    let r = record_of(Pkg::signed(&with_developer("Example Games")));
    assert_eq!(&*r["signer_name"], &Variant::from("Example Games"));
    assert!(r.contains_key("signer_key_id"), "the name comes with a key");
    assert_eq!(&*r["developer"], &Variant::from("Example Games"));
}

#[test]
fn a_signed_package_without_a_developer_serves_no_name() {
    let r = record_of(Pkg::signed(&game()));
    assert!(r.contains_key("signer_key_id"));
    assert!(!r.contains_key("signer_name"), "{:?}", r.keys());
    assert!(!r.contains_key("developer"));
}

#[test]
fn an_unsigned_package_serves_no_name_even_with_a_developer() {
    let r = record_of(Pkg::Mem(with_developer("Example Games").mem()));
    assert_eq!(&*r["tier"], &Variant::from("unverified"));
    assert!(!r.contains_key("signer_key_id"));
    assert!(!r.contains_key("signer_name"), "{:?}", r.keys());
    // The developer line is still the manifest's own claim, unrelated to a signature.
    assert_eq!(&*r["developer"], &Variant::from("Example Games"));
}

/// The name Inspect shows is the one the commit writes into `trust.json` (one rule).
#[test]
fn the_name_is_the_one_the_trust_record_will_carry() {
    let h = Setup::with(Pkg::signed(&with_developer("Example Games"))).build();
    let (_, report) = h.importer.inspect(&pkg_path("game.play"));
    let report = report.unwrap();
    let insp = report.inspection.as_ref().unwrap();
    let record = TrustRecord::of(
        insp.tier.tier,
        &insp.signatures,
        &insp.package.manifest,
        None,
    );
    assert_eq!(
        record.signer_name.as_deref(),
        Some("Example Games"),
        "trust.json"
    );
    assert_eq!(
        &*inspect_record(&report)["signer_name"],
        &Variant::from("Example Games")
    );
}

fn rated(content: serde_json::Value) -> Fx {
    let mut fx = game();
    fx.manifest["age_rating"] = json!({ "scheme": "oars-1.1", "content": content });
    fx
}

#[test]
fn the_age_label_is_the_label_of_the_oars_answers() {
    for (content, label) in [
        (json!({ "violence-cartoon": "none" }), "all"),
        (
            json!({ "violence-cartoon": "mild", "social-chat": "none" }),
            "7+",
        ),
        (json!({ "violence-fantasy": "moderate" }), "12+"),
        (json!({ "violence-fantasy": "intense" }), "16+"),
        (
            json!({ "sex-nudity": "intense", "social-chat": "mild" }),
            "18+",
        ),
    ] {
        let r = record_of(Pkg::signed(&rated(content.clone())));
        assert_eq!(&*r["age_label"], &Variant::from(label), "{content}");
    }
}

#[test]
fn a_package_that_declares_no_answer_is_not_rated() {
    let r = record_of(Pkg::signed(&game()));
    assert!(!r.contains_key("age_label"), "{:?}", r.keys());
    let r = record_of(Pkg::signed(&rated(json!({}))));
    assert!(!r.contains_key("age_label"), "an empty answer is not 'all'");
}

/// RUY-2009: what the package page says before an install of a port that needs the player's copy of
/// a game: the need as `play.json` declares it, and nothing of it for any other package.
#[test]
fn a_port_that_needs_a_rom_names_it() {
    const KEYS: [&str; 5] = [
        "play_rom_system",
        "play_rom_system_name",
        "play_rom_name",
        "play_rom_size",
        "play_rom_sha1s",
    ];
    let r = record_of(Pkg::signed(&game()));
    assert!(KEYS.iter().all(|k| !r.contains_key(*k)), "{:?}", r.keys());

    let mut fx = game();
    fx.manifest["requires"] = common::fx::rom_requires();
    let r = record_of(Pkg::signed(&fx));
    let dumps = &fx.manifest["requires"]["rom"][0]["dumps"];
    let sha1s: Vec<String> = (0..2)
        .map(|n| dumps[n]["sha1"].as_str().unwrap().to_owned())
        .collect();
    assert_eq!(&*r["play_rom_system"], &Variant::from("chip8"));
    assert_eq!(&*r["play_rom_system_name"], &Variant::from("CHIP-8"));
    assert_eq!(&*r["play_rom_name"], &Variant::from("Test Game"));
    assert_eq!(&*r["play_rom_size"], &Variant::from(418u64));
    assert_eq!(&*r["play_rom_sha1s"], &Variant::from(sha1s));

    // The preferred dump names no size: no other dump's stands in for it.
    let dumps = fx.manifest["requires"]["rom"][0]["dumps"].as_array_mut();
    dumps.unwrap().reverse();
    let r = record_of(Pkg::signed(&fx));
    assert!(!r.contains_key("play_rom_size"));
    assert!(r.contains_key("play_rom_sha1s"));
}
