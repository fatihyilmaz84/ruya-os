//! RUY-403 / RUY-829: the interface ruya-play serves is the one in api/dbus/org.ruyaos.Play1.xml.

mod common;

use common::*;
use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, quoted_values, read_contract,
    record_lines, record_signatures,
};
use ruya_play::dbus::{inspect_record, job_record, PlayIface};
use ruya_play::service::Environment;
use std::sync::Arc;

struct NoSystem;

impl Environment for NoSystem {
    fn mountinfo(&self) -> Vec<u8> {
        Vec::new()
    }
    fn shell_uid(&self) -> Option<u32> {
        None
    }
    fn shell_gid(&self) -> Option<u32> {
        None
    }
}

#[test]
fn play1_matches_the_contract() {
    let Harness { root, importer, .. } = Setup::default().build();
    let (events, _receiver) = async_channel::unbounded();
    let iface = PlayIface::new(Arc::new(importer), Arc::new(NoSystem), events, false);
    assert_serves("org.ruyaos.Play1.xml", &iface, &[]);
    assert_interfaces_are("org.ruyaos.Play1.xml", &["org.ruyaos.Play1"]);
    drop(root);
}

/// RUY-907: the keys of the Inspect record, with their signatures, are the ones the contract
/// documents. A first install, an update that adds and drops permissions, and a package the
/// inspection refuses go through the same `inspect_record()` the service serves; between them they
/// serve every documented key.
#[test]
fn play1_inspect_records_have_the_documented_keys() {
    let sample = |h: &Harness| {
        let (_, report) = h.importer.inspect(&pkg_path("game.play"));
        record_signatures(&inspect_record(&report.unwrap()))
    };
    // A manifest that declares the optional facts, so the first sample serves them all.
    let mut declared = game();
    declared.manifest["summary"] = serde_json::json!({"en": "A small game."});
    declared.manifest["developer"] = serde_json::json!({"name": "Example Games"});
    declared.manifest["players"] = serde_json::json!({"min": 1, "max": 2});
    declared.manifest["controller"] = serde_json::json!("full");
    declared.manifest["age_rating"] =
        serde_json::json!({"scheme": "oars-1.1", "content": {"violence-cartoon": "mild"}});
    declared.manifest["requires"] = common::fx::rom_requires();
    let first = Setup::with(Pkg::signed(&declared)).build();
    let update = installed_with(
        serde_json::json!({"multiarch": true}),
        asking(serde_json::json!({"network": true}), 2),
    );
    let samples = [
        ("a first install", sample(&first)),
        ("an update", sample(&update)),
    ];
    assert_record_served("org.ruyaos.Play1.xml", "Inspect", &samples);
}

/// RUY-816: the keys of the ListJobs record are the ones the contract documents, for an install
/// (with its name once the manifest was read) and for a remove; since RUY-28 the job record v2.
#[test]
fn play1_job_records_have_the_documented_keys() {
    let mut h = Setup::with(Pkg::signed(&game())).build();
    assert_eq!(h.install().status, ruya_play::JobStatus::Ok);
    deploy(&h, "com.example.mini", &game());
    let (status, _) = h.importer.queue_remove("com.example.mini");
    assert_eq!(status, ruya_play::MethodStatus::Ok);
    h.importer.run_next(&mut |_| {});
    let samples: Vec<_> = h
        .importer
        .list_jobs()
        .iter()
        .map(|j| (j.kind.as_str(), record_signatures(&job_record(j, 0))))
        .collect();
    assert_eq!(samples.len(), 2);
    assert_record_served("org.ruyaos.Play1.xml", "Job", &samples);
}

/// RUY-2255: the phases a job reports are the ones the record lists (the shell has words for each),
/// then a queued job's "".
#[test]
fn play1_lists_every_job_phase() {
    let listed = quoted_values(&read_contract("org.ruyaos.Play1.xml"), "Job", "phase").unwrap();
    let mut served = ruya_play::Phase::ALL.map(|p| p.as_str()).to_vec();
    served.push(ruya_play::Phase::None.as_str());
    assert_eq!(listed.expect("the key is documented"), served);
}

/// RUY-1312: the whole served Job record (every key, its signature and its value) of a queued
/// install (no phase yet, its package path), a remove the service stopped under (settled
/// `interrupted`; a percent past 100 is served clamped) and a finished rollback. The
/// signatures-only test above misses a changed value; this one holds the wire still while the
/// record moves into `ruya_jobs`.
#[test]
fn play1_job_record_is_served_unchanged() {
    use ruya_play::{JobKind, JobRecord, JobState, Phase};
    let queued = JobRecord::queued("job-1", JobKind::Install, "/run/media/ada/USB/mini.play");
    assert_eq!(
        record_lines(&job_record(&queued, 1)),
        [
            "app s \"\"",
            "bytes_done t uint64 0",
            "bytes_total t uint64 0",
            "eta_s u uint32 0",
            "finished x int64 0",
            "id s \"job-1\"",
            "kind s \"install\"",
            "path s \"/run/media/ada/USB/mini.play\"",
            "percent u uint32 0",
            "phase s \"\"",
            "position u uint32 1",
            "rate_bps t uint64 0",
            "reason s \"\"",
            "resumable b false",
            "source s \"play\"",
            "started x int64 0",
            "state s \"queued\"",
            "status s \"\"",
            "title s \"\"",
        ]
    );
    let mut remove = JobRecord::queued("job-2", JobKind::Remove, "");
    remove.app = "play.com.example.mini".to_owned();
    remove.set_name("Mini Game");
    remove.state = JobState::Running;
    remove.phase = Phase::Removing;
    remove.percent = 130;
    remove.bytes_done = 7;
    remove.bytes_total = 9;
    remove.started = 1_700_000_000;
    let mut table = [remove];
    assert_eq!(ruya_play::core::jobs::settle(&mut table, 1_700_000_050), 1);
    assert_eq!(
        record_lines(&job_record(&table[0], 0)),
        [
            "app s \"play.com.example.mini\"",
            "bytes_done t uint64 7",
            "bytes_total t uint64 9",
            "eta_s u uint32 0",
            "finished x int64 1700000050",
            "id s \"job-2\"",
            "kind s \"remove\"",
            "path s \"\"",
            "percent u uint32 100",
            "phase s \"removing\"",
            "position u uint32 0",
            "rate_bps t uint64 0",
            "reason s \"interrupted\"",
            "resumable b false",
            "source s \"play\"",
            "started x int64 1700000000",
            "state s \"finished\"",
            "status s \"failed\"",
            "title s \"Mini Game\"",
        ]
    );
    let mut rollback = JobRecord::queued("job-3", JobKind::Rollback, "");
    rollback.app = "play.com.example.mini".to_owned();
    rollback.set_name("Mini Game");
    rollback.state = JobState::Running;
    rollback.phase = Phase::Committing;
    rollback.started = 1_700_000_100;
    rollback.finish(ruya_play::JobStatus::Ok, "", 1_700_000_160);
    assert_eq!(
        record_lines(&job_record(&rollback, 0)),
        [
            "app s \"play.com.example.mini\"",
            "bytes_done t uint64 0",
            "bytes_total t uint64 0",
            "eta_s u uint32 0",
            "finished x int64 1700000160",
            "id s \"job-3\"",
            "kind s \"rollback\"",
            "path s \"\"",
            "percent u uint32 100",
            "phase s \"committing\"",
            "position u uint32 0",
            "rate_bps t uint64 0",
            "reason s \"\"",
            "resumable b false",
            "source s \"play\"",
            "started x int64 1700000100",
            "state s \"finished\"",
            "status s \"ok\"",
            "title s \"Mini Game\"",
        ]
    );
}
