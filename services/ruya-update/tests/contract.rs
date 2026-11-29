//! RUY-403: the interface ruya-update serves is the one in api/dbus/org.ruyaos.Update1.xml; RUY-885
//! and RUY-29: so are the keys of its records (status, image job, download day).

use std::sync::Arc;

use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, record_lines, record_signatures,
};
use ruya_jobs::ledger::Day;
use ruya_update::bootc::{Bootc, Deployment, FakeBootc, FakeEnd, FakeRun, HostStatus, Progress};
use ruya_update::dbus::{day_dict, job_dict, record, DynBootc, UpdateIface};
use ruya_update::job::Job;
use ruya_update::schedule::FakeClock;
use ruya_update::service::Update;

#[test]
fn update1_matches_the_contract() {
    let bootc: DynBootc = Box::new(FakeBootc::new(HostStatus::default()));
    let (changes, _receiver) = async_channel::unbounded();
    let iface = UpdateIface::new(Arc::new(Update::new(bootc, None)), changes, true);
    assert_serves("org.ruyaos.Update1.xml", &iface, &[]);
    assert_interfaces_are("org.ruyaos.Update1.xml", &["org.ruyaos.Update1"]);
}

fn host() -> HostStatus {
    let dep = |version: &str, digest: &str| Deployment {
        image: "reg:5000/ruyaos:stable".to_owned(),
        version: version.to_owned(),
        digest: digest.to_owned(),
    };
    HostStatus {
        tracked: "reg:5000/ruyaos:stable".to_owned(),
        booted: Some(dep("0.0.19", "sha256:a")),
        cached_update: Some(dep("0.0.20", "sha256:b")),
        ..HostStatus::default()
    }
}

#[test]
fn the_records_have_the_documented_keys() {
    let fake = FakeBootc::new(host());
    fake.script_pulls(vec![FakeRun {
        events: vec![Progress::Bytes {
            bytes: 10,
            bytes_total: 100,
            bytes_cached: 0,
            steps: 0,
            steps_total: 1,
            steps_cached: 0,
        }],
        end: FakeEnd::Done,
    }]);
    let bootc: Box<dyn Bootc> = Box::new(fake);
    let u = Update::new(bootc, None);
    u.refresh().expect("refresh");
    let clock = FakeClock::new(1000, 0);
    assert_eq!(u.begin_check().as_str(), "ok");
    u.run_check(1000, &mut || {});
    assert_eq!(u.begin_download(1000).as_str(), "ok");
    let running = u.job_record(0).expect("a job");
    u.run_download(&clock, &mut || {});
    let finished = u.job_record(0).expect("a job");
    assert_eq!(finished.status, "ok");
    let samples = [
        ("running", record_signatures(&job_dict(&running))),
        ("finished", record_signatures(&job_dict(&finished))),
    ];
    assert_record_served("org.ruyaos.Update1.xml", "Job", &samples);
    assert_record_served(
        "org.ruyaos.Update1.xml",
        "Status",
        &[("staged", record_signatures(&record(&u.record())))],
    );
    let day = Day {
        day: "2026-11-23".to_owned(),
        bytes: 10,
        jobs: 1,
        failed: 0,
    };
    assert_record_served(
        "org.ruyaos.Update1.xml",
        "Day",
        &[("day", record_signatures(&day_dict(&day)))],
    );
}

fn bytes(bytes: u64, bytes_total: u64) -> Progress {
    Progress::Bytes {
        bytes,
        bytes_total,
        bytes_cached: 0,
        steps: 0,
        steps_total: 1,
        steps_cached: 0,
    }
}

/// RUY-1312: the whole served Job record (every key, its signature and its value) of a running
/// job with a rate, a paused one and a finished one. The signatures-only test above misses a
/// changed value; this one holds the wire still while the record moves into `ruya_jobs`.
#[test]
fn the_job_record_is_served_unchanged() {
    let mut running = Job::new("os-1", "0.0.20", 100);
    running.progress(&bytes(0, 100_000_000), 0);
    running.progress(&bytes(10_000_000, 100_000_000), 1000);
    assert_eq!(
        record_lines(&job_dict(&running.to_record(1000))),
        [
            "app s \"\"",
            "bytes_done t uint64 10000000",
            "bytes_total t uint64 100000000",
            "eta_s u uint32 9",
            "finished x int64 0",
            "id s \"os-1\"",
            "kind s \"os\"",
            "percent u uint32 9",
            "phase s \"download\"",
            "position u uint32 0",
            "rate_bps t uint64 10000000",
            "reason s \"\"",
            "resumable b true",
            "source s \"update\"",
            "started x int64 100",
            "state s \"running\"",
            "status s \"\"",
            "title s \"RuyaOS 0.0.20\"",
        ]
    );
    let mut paused = Job::new("os-2", "0.0.21", 200);
    paused.progress(&bytes(400, 1000), 0);
    paused.pause("playing");
    assert_eq!(
        record_lines(&job_dict(&paused.to_record(5000))),
        [
            "app s \"\"",
            "bytes_done t uint64 400",
            "bytes_total t uint64 1000",
            "eta_s u uint32 0",
            "finished x int64 0",
            "id s \"os-2\"",
            "kind s \"os\"",
            "percent u uint32 36",
            "phase s \"download\"",
            "position u uint32 0",
            "rate_bps t uint64 0",
            "reason s \"playing\"",
            "resumable b true",
            "source s \"update\"",
            "started x int64 200",
            "state s \"paused\"",
            "status s \"\"",
            "title s \"RuyaOS 0.0.21\"",
        ]
    );
    let mut finished = Job::new("os-3", "0.0.22", 300);
    finished.progress(&bytes(1000, 1000), 0);
    finished.progress(
        &Progress::Steps {
            task: "importing".to_owned(),
            steps: 1,
            steps_total: 1,
        },
        500,
    );
    finished.finish("ok", 400);
    assert_eq!(
        record_lines(&job_dict(&finished.to_record(1000))),
        [
            "app s \"\"",
            "bytes_done t uint64 1000",
            "bytes_total t uint64 1000",
            "eta_s u uint32 0",
            "finished x int64 400",
            "id s \"os-3\"",
            "kind s \"os\"",
            "percent u uint32 100",
            "phase s \"install\"",
            "position u uint32 0",
            "rate_bps t uint64 0",
            "reason s \"\"",
            "resumable b false",
            "source s \"update\"",
            "started x int64 300",
            "state s \"finished\"",
            "status s \"ok\"",
            "title s \"RuyaOS 0.0.22\"",
        ]
    );
}
