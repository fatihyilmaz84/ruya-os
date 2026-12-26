//! RUY-403: the interface ruya-store serves is the one in api/dbus/org.ruyaos.Store1.xml.

use std::sync::Arc;

use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, quoted_values, read_contract,
    record_lines, record_signatures,
};
use ruya_store::app::{App, JobStatus, Status};
use ruya_store::appstream::Screenshot;
use ruya_store::dbus::{day_record, job_record, record, DynFlatpak, StoreIface};
use ruya_store::flatpak::{FakeFlatpak, FlatpakError, Operation, Phase};
use ruya_store::jobs::{JobInfo, JobState, Reason};
use ruya_store::overrides::HIGH_RISK;
use ruya_store::service::Store;

#[test]
fn store1_matches_the_contract() {
    let fake: FakeFlatpak = Default::default();
    let flatpak: DynFlatpak = Box::new(fake);
    let (events, _receiver) = async_channel::unbounded();
    let iface = StoreIface::new(Arc::new(Store::new(flatpak)), events, true);
    assert_serves("org.ruyaos.Store1.xml", &iface, &[]);
    assert_interfaces_are("org.ruyaos.Store1.xml", &["org.ruyaos.Store1"]);
}

/// RUY-907: the keys of the app record, with their signatures, are the ones the contract
/// documents. A bare app in a list and a fully known one from `GetApp` go through the same
/// `record()` the service serves; the second serves every optional key.
#[test]
fn store1_app_records_have_the_documented_keys() {
    let bare = App {
        id: "org.example.Bare".into(),
        name: "Bare".into(),
        ..Default::default()
    };
    let full = App {
        id: "org.example.Racer".into(),
        name: "Racer".into(),
        summary: "Fast".into(),
        description: "A racing game.".into(),
        developer: "Example".into(),
        source: "official".into(),
        controller: "full".into(),
        age_rating: "7+".into(),
        compatible: true,
        permissions: vec!["network".into()],
        new_permissions: vec!["home-files".into()],
        installed_size: 1 << 20,
        download_size: 1 << 19,
        version: "2.0".into(),
        release_date: 1_794_873_600,
        release_notes: "Faster.".into(),
        installed_version: "1.0".into(),
        license: "GPL-3.0-or-later".into(),
        categories: vec!["Game".into()],
        systems: vec!["snes".into(), "nes".into()],
        screenshots: vec![Screenshot {
            image: "https://example.org/a.png".into(),
            thumb: "https://example.org/a-thumb.png".into(),
            caption: "Race".into(),
        }],
        icon: "https://example.org/icon.png".into(),
        tile: "https://example.org/tile.png".into(),
        hero: "https://example.org/hero.png".into(),
        installed: true,
        update_available: true,
        ..Default::default()
    };
    assert_record_served(
        "org.ruyaos.Store1.xml",
        "App",
        &[
            ("a bare app", record_signatures(&record(&bare, false))),
            ("a known app", record_signatures(&record(&full, true))),
        ],
    );
}

/// RUY-28: the job record v2 (ListJobs, JobChanged) and the day record (GetDownloadStats) have the
/// documented keys, through the functions the service serves them with.
#[test]
fn store1_job_and_day_records_have_the_documented_keys() {
    let queued = JobInfo::queued(
        "job-1",
        &Operation::Install {
            id: "org.example.Racer".into(),
            remote: "ruyaos".into(),
            branch: "stable".into(),
        },
        "Racer",
    );
    let mut paused = JobInfo::queued(
        "job-2",
        &Operation::Update {
            id: "org.example.Racer".into(),
        },
        "Racer",
    );
    paused.state = JobState::Paused;
    paused.bytes_done = 1 << 20;
    assert_record_served(
        "org.ruyaos.Store1.xml",
        "Job",
        &[
            ("a queued install", record_signatures(&job_record(&queued))),
            ("a paused update", record_signatures(&job_record(&paused))),
        ],
    );
    let day = ruya_jobs::ledger::Day {
        day: "2026-11-23".to_owned(),
        bytes: 1_000,
        jobs: 2,
        failed: 1,
    };
    assert_record_served(
        "org.ruyaos.Store1.xml",
        "Day",
        &[("a day", record_signatures(&day_record(&day)))],
    );
}

fn install(id: &str) -> JobInfo {
    JobInfo::queued(
        id,
        &Operation::Install {
            id: "org.example.Racer".into(),
            remote: "ruyaos".into(),
            branch: "stable".into(),
        },
        "Racer\tDeluxe",
    )
}

/// RUY-1312: the whole served Job record (every key, its signature and its value) of a queued
/// install, an update the download policy paused, a failed install with Flatpak's words and a
/// finished one. The signatures-only test above misses a changed value; this one holds the wire
/// still while the record moves into `ruya_jobs`.
#[test]
fn store1_job_record_is_served_unchanged() {
    let mut queued = install("job-1");
    queued.position = 1;
    assert_eq!(
        record_lines(&job_record(&queued)),
        [
            "app s \"org.example.Racer\"",
            "bytes_done t uint64 0",
            "bytes_total t uint64 0",
            "detail s \"\"",
            "eta_s u uint32 0",
            "finished x int64 0",
            "id s \"job-1\"",
            "kind s \"install\"",
            "percent u uint32 0",
            "phase s \"install\"",
            "position u uint32 1",
            "rate_bps t uint64 0",
            "reason s \"\"",
            "resumable b true",
            "source s \"store\"",
            "started x int64 0",
            "state s \"queued\"",
            "status s \"\"",
            "title s \"Racer Deluxe\"",
        ]
    );
    let mut paused = JobInfo::queued(
        "job-2",
        &Operation::Update {
            id: "org.example.Racer".into(),
        },
        "",
    );
    paused.state = JobState::Paused;
    paused.reason = Reason::Playing;
    paused.phase = Phase::Download;
    paused.percent = 40;
    paused.bytes_done = 1 << 20;
    paused.bytes_total = 1 << 22;
    paused.started = 1_700_000_000;
    assert_eq!(
        record_lines(&job_record(&paused)),
        [
            "app s \"org.example.Racer\"",
            "bytes_done t uint64 1048576",
            "bytes_total t uint64 4194304",
            "detail s \"\"",
            "eta_s u uint32 0",
            "finished x int64 0",
            "id s \"job-2\"",
            "kind s \"update\"",
            "percent u uint32 40",
            "phase s \"download\"",
            "position u uint32 0",
            "rate_bps t uint64 0",
            "reason s \"playing\"",
            "resumable b true",
            "source s \"store\"",
            "started x int64 1700000000",
            "state s \"paused\"",
            "status s \"\"",
            "title s \"org.example.Racer\"",
        ]
    );
    let mut failed = install("job-3");
    failed.state = JobState::Running;
    failed.started = 1_700_000_100;
    failed.percent = 12;
    failed.rate_bps = 5_000;
    failed.eta_s = 30;
    failed.fail(
        &FlatpakError::Network("Could not connect\nto ruyaos".into()),
        1_700_000_200,
    );
    assert_eq!(
        record_lines(&job_record(&failed)),
        [
            "app s \"org.example.Racer\"",
            "bytes_done t uint64 0",
            "bytes_total t uint64 0",
            "detail s \"Could not connect to ruyaos\"",
            "eta_s u uint32 0",
            "finished x int64 1700000200",
            "id s \"job-3\"",
            "kind s \"install\"",
            "percent u uint32 12",
            "phase s \"install\"",
            "position u uint32 0",
            "rate_bps t uint64 0",
            "reason s \"\"",
            "resumable b true",
            "source s \"store\"",
            "started x int64 1700000100",
            "state s \"finished\"",
            "status s \"network\"",
            "title s \"Racer Deluxe\"",
        ]
    );
    let mut done = install("job-4");
    done.started = 1_700_000_300;
    done.bytes_done = 2_000;
    done.bytes_total = 2_000;
    done.finish(JobStatus::Ok, 1_700_000_400);
    assert_eq!(
        record_lines(&job_record(&done)),
        [
            "app s \"org.example.Racer\"",
            "bytes_done t uint64 2000",
            "bytes_total t uint64 2000",
            "detail s \"\"",
            "eta_s u uint32 0",
            "finished x int64 1700000400",
            "id s \"job-4\"",
            "kind s \"install\"",
            "percent u uint32 100",
            "phase s \"install\"",
            "position u uint32 0",
            "rate_bps t uint64 0",
            "reason s \"\"",
            "resumable b true",
            "source s \"store\"",
            "started x int64 1700000300",
            "state s \"finished\"",
            "status s \"ok\"",
            "title s \"Racer Deluxe\"",
        ]
    );
}

/// RUY-2255: the phases a job reports are the ones the contract lists (the shell has words for each).
#[test]
fn store1_lists_every_job_phase() {
    let listed = quoted_values(&read_contract("org.ruyaos.Store1.xml"), "Job", "phase").unwrap();
    let served = Phase::ALL.map(Phase::as_str);
    assert_eq!(listed.expect("the key is documented"), served);
}

/// RUY-2227: the statuses a job can end with are the ones the contract lists.
#[test]
fn store1_lists_every_job_status() {
    let xml = ruya_contract_test::read_contract("org.ruyaos.Store1.xml");
    let listed: Vec<&str> = xml
        .split_once("JobFinished statuses")
        .and_then(|(_, rest)| rest.split_once("\n\n"))
        .expect("Store1.xml lists the JobFinished statuses")
        .0
        .lines()
        .filter_map(|l| l.strip_prefix("    \"")?.split_once('"'))
        .map(|(status, _)| status)
        .collect();
    let served = [
        JobStatus::Ok,
        JobStatus::Failed,
        JobStatus::Network,
        JobStatus::Signature,
        JobStatus::MissingRuntime,
        JobStatus::DiskFull,
        JobStatus::Refused,
        JobStatus::Forbidden,
        JobStatus::Cancelled,
    ];
    assert_eq!(listed, served.map(JobStatus::as_str));
    for status in served {
        assert_eq!(JobStatus::parse(status.as_str()), Some(status));
    }
}

/// RUY-1504: GetPermissions answers its four lists in this order (`assert_serves` checks the
/// signature, not the names, so a swap of two `as` lists would pass it), and the header lists the
/// status the permission calls answer for a console key under the service's own spelling.
#[test]
fn store1_get_permissions_names_its_four_lists_in_order() {
    let xml = ruya_contract_test::read_contract("org.ruyaos.Store1.xml");
    let method = xml
        .split_once("<method name=\"GetPermissions\">")
        .and_then(|(_, rest)| rest.split_once("</method>"))
        .expect("Store1.xml has GetPermissions")
        .0;
    let out: Vec<&str> = method
        .lines()
        .filter(|l| l.contains("direction=\"out\""))
        .filter_map(|l| l.split_once("name=\"")?.1.split_once('"'))
        .map(|(name, _)| name)
        .collect();
    assert_eq!(
        out,
        [
            "status",
            "effective",
            "withdrawn",
            "withdrawable",
            "console"
        ]
    );
    let header = xml.split_once("-->").expect("Store1.xml has a header").0;
    for status in [Status::ConsoleWithdrawn, Status::PermissionsUnknown] {
        let status = format!("\"{}\"", status.as_str());
        assert!(
            header.lines().any(|l| l.trim_start().starts_with(&status)),
            "the header lists {status}"
        );
    }
}

/// RUY-2315: what needs an admin's approval is one list: the service's, the contract's and the one the
/// shell asks for the PIN by.
#[test]
fn the_shell_the_contract_and_the_service_agree_on_what_is_high_risk() {
    let quoted = |text: &str| -> Vec<String> {
        let words = text.split('"').skip(1).step_by(2);
        words.map(str::to_owned).collect()
    };
    let after = |text: &str, mark: &str, end: &str| {
        let (_, rest) = text.split_once(mark).expect(mark);
        quoted(rest.split_once(end).expect(end).0)
    };
    let xml = read_contract("org.ruyaos.Store1.xml");
    let qml = ruya_contract_test::unit_files::repo_file("shell/qml/PermissionText.qml");
    assert_eq!(after(&xml, "High-risk permissions:", "."), HIGH_RISK);
    assert_eq!(after(&qml, "property var highRisk: [", "]"), HIGH_RISK);
}
