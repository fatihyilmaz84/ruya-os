//! RUY-403: every interface ruya-devices serves is its `<interface>` in
//! api/dbus/org.ruyaos.Devices1.xml. The objects are built with the same fakes `--session` serves,
//! and read without a bus.

use std::sync::{Arc, Mutex};

use ruya_contract_test::{
    assert_interfaces_are, assert_record_served, assert_serves, quoted_values, record_signatures,
};
use ruya_devices::audio::{Audio, FakePipeWire};
use ruya_devices::backlight::Backlight;
use ruya_devices::battery::{Batteries, FakeUPower};
use ruya_devices::blockdev::SystemUse;
use ruya_devices::bluetooth::{Bluetooth, FakeBluez};
use ruya_devices::dbus::{
    format_drive_record, format_record, output_record, pending_record, volume_record, AudioIface,
    BatteriesIface, BluetoothIface, DisplayIface, DynBluez, DynNm, DynPipeWire, DynScanSource,
    DynSource, DynThermal, DynTimedate, DynUPower, DynUdisks, NetworkIface, Shared,
    SharedBatteries, SharedBluetooth, SharedDisplay, SharedFormats, SharedInput, SharedNet,
    SharedPerformance, SharedScans, SharedStorage, SharedSystem, SharedThermal, SharedTime,
    SharedUsage, StorageIface, SystemIface, ThermalIface, TimeIface,
};
use ruya_devices::display::{Display, DynDrm, FakeDrm};
use ruya_devices::drive_scan::{FakeTree, Scans};
use ruya_devices::format::{Eraser, FormatDrive, Formats, Report, State, Status};
use ruya_devices::input::{DynInputSource, FakeInput, InputPresence};
use ruya_devices::network::{FakeNetworkManager, Network};
use ruya_devices::performance::Performance;
use ruya_devices::storage::{classify, FakeUdisks, RawVolume, Storage};
use ruya_devices::store::Store;
use ruya_devices::sysinfo::{DynInfoSource, SystemInfo};
use ruya_devices::sysusage::{FakeSource, MonotonicClock, SystemUsage};
use ruya_devices::thermal::{Config as ThermalConfig, FakeSource as FakeSensors, Monitor};
use ruya_devices::time::{FakeTimedate, Time};

const FILE: &str = "org.ruyaos.Devices1.xml";

fn batteries() -> SharedBatteries {
    Arc::new(Batteries::new(
        Box::new(FakeUPower::new(Vec::new())) as DynUPower
    ))
}

fn bluetooth() -> SharedBluetooth {
    Arc::new(Bluetooth::new(
        Box::new(FakeBluez::with_old_pad()) as DynBluez
    ))
}

#[test]
fn audio_matches_the_contract() {
    let pipewire: DynPipeWire = Box::new(FakePipeWire::new());
    let audio = Audio::new(pipewire, Store::in_memory()).expect("a fake PipeWire");
    let shared: Shared = Arc::new(Mutex::new(audio));
    assert_serves(FILE, &AudioIface::new(shared), &[]);
}

/// The keys of ListOutputs' record and of PendingOutput, against the XML.
#[test]
fn the_outputs_records_match_the_contract() {
    let pipewire: DynPipeWire = Box::new(FakePipeWire::new());
    let mut audio = Audio::new(pipewire, Store::in_memory()).expect("a fake PipeWire");
    audio.refresh().expect("reads");
    audio.set_output("analog-0");
    let view = audio.current();
    let output = record_signatures(&output_record(&view.outputs[0]));
    assert_record_served(FILE, "Output", &[("an output", output)]);
    let pending = view.pending.expect("a change waits");
    let pending = record_signatures(&pending_record(&pending, std::time::Instant::now()));
    assert_record_served(FILE, "PendingOutput", &[("a change", pending)]);
}

#[test]
fn network_matches_the_contract() {
    let nm: DynNm = Box::new(FakeNetworkManager::new("secret"));
    let net: SharedNet = Arc::new(Network::new(nm));
    assert_serves(FILE, &NetworkIface::new(net), &[]);
}

#[test]
fn batteries_matches_the_contract() {
    assert_serves(FILE, &BatteriesIface::new(batteries(), bluetooth()), &[]);
}

#[test]
fn bluetooth_matches_the_contract() {
    let input: SharedInput = Arc::new(InputPresence::new(
        Box::new(FakeInput::new(Vec::new())) as DynInputSource
    ));
    assert_serves(
        FILE,
        &BluetoothIface::new(bluetooth(), input, batteries()),
        &[],
    );
}

#[test]
fn storage_matches_the_contract() {
    let storage: SharedStorage = Arc::new(Storage::new(
        Box::new(FakeUdisks::new(Vec::new())) as DynUdisks
    ));
    let usage: SharedUsage = Arc::new(SystemUsage::new(
        Box::new(FakeSource::new(1, 1, 1, 1)) as DynSource,
        MonotonicClock::new(),
    ));
    let scans: SharedScans = Arc::new(Scans::new(
        Box::new(FakeTree::dev_stick("/media/stick")) as DynScanSource,
        MonotonicClock::new(),
    ));
    let formats: SharedFormats = Arc::new(Formats::new(
        storage.clone(),
        Box::new(|| None),
        Eraser::Missing,
    ));
    assert_serves(
        FILE,
        &StorageIface::new(storage, usage, scans, formats),
        &[],
    );
}

/// The keys of ListVolumes' record, against the XML (services/CLAUDE.md, RUY-885).
#[test]
fn a_volumes_record_matches_the_contract() {
    let volume = classify(&RawVolume {
        id: "/b/sdb1".to_owned(),
        drive: "/d/sdb".to_owned(),
        label: "STICK".to_owned(),
        model: String::new(),
        id_type: "exfat".to_owned(),
        fs_uuid: "6257-3969".to_owned(),
        size_bytes: 8_000_000_000,
        free_bytes: 0,
        hint_system: false,
        hint_ignore: false,
        drive_removable: true,
        bus: "usb".to_owned(),
        mount_points: Vec::new(),
        read_only: false,
        system: SystemUse::No,
    })
    .expect("listed");
    let keys = record_signatures(&volume_record(&volume));
    assert_record_served(FILE, "Volume", &[("a stick", keys)]);
}

/// The keys of ListFormatDrives' and GetFormat's records, and every status the service can say (RUY-56).
#[test]
fn a_formats_records_and_statuses_match_the_contract() {
    let drive = FormatDrive {
        drive: "/d/sdb".to_owned(),
        token: "0f".to_owned(),
        name: "Stick".to_owned(),
        size_bytes: 8_000_000_000,
        volumes: vec!["/b/sdb1".to_owned()],
        other_partitions: 1,
        exfat: true,
        refused: None,
    };
    let keys = record_signatures(&format_drive_record(&drive));
    assert_record_served(FILE, "FormatDrive", &[("a stick", keys)]);
    let keys = record_signatures(&format_record(&Report::default()));
    assert_record_served(FILE, "FormatState", &[("idle", keys)]);

    let xml = std::fs::read_to_string(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../api/dbus/org.ruyaos.Devices1.xml"
    ))
    .expect("the contract");
    let from = xml
        .find("Storage.Format status strings")
        .expect("the block");
    let block = &xml[from..];
    let block = &block[..block
        .find("status strings (systemd-timedated")
        .expect("its end")];
    let written: Vec<&str> = block
        .lines()
        .filter_map(|l| {
            l.strip_prefix("    \"")?
                .split_once('"')
                .map(|(word, _)| word)
        })
        .collect();
    assert_eq!(written, Status::ALL.map(Status::as_str));
    let states = quoted_values(&xml, "FormatState", "state").expect("records");
    let own = [State::Idle, State::Working, State::Ok, State::Failed].map(State::as_str);
    assert_eq!(states.expect("the key"), own);
}

#[test]
fn thermal_matches_the_contract() {
    let monitor: SharedThermal = Arc::new(Monitor::new(
        Box::new(FakeSensors::new(Vec::new())) as DynThermal,
        ThermalConfig::default(),
    ));
    assert_serves(FILE, &ThermalIface::new(monitor), &[]);
}

#[test]
fn time_matches_the_contract() {
    let time: SharedTime = Arc::new(Time::new(
        Box::new(FakeTimedate::with_zones()) as DynTimedate
    ));
    assert_serves(FILE, &TimeIface::new(time, true), &[]);
}

#[test]
fn display_matches_the_contract() {
    let dir = tempfile::tempdir().expect("temp dir");
    let display: SharedDisplay = Arc::new(Display::new(
        Box::new(FakeDrm(Vec::new())) as DynDrm,
        Some(dir.path().to_owned()),
    ));
    let backlight = Arc::new(Backlight::new(dir.path().join("backlight"), true));
    assert_serves(FILE, &DisplayIface::new(display, backlight), &[]);
}

#[test]
fn system_matches_the_contract() {
    let source = || -> DynInfoSource {
        Box::new(ruya_sysinfo::FakeSource::from_dump(
            ruya_sysinfo::SAMPLE_MACHINE,
        ))
    };
    let system: SharedSystem = Arc::new(SystemInfo::new(source()));
    let performance: SharedPerformance = Arc::new(Performance::new(source(), false));
    assert_serves(FILE, &SystemIface::new(system, performance), &[]);
}

/// The test file covers every interface of Devices1.xml: a tenth one added to the contract fails
/// here until it has a test above.
#[test]
fn every_devices1_interface_has_a_test() {
    assert_interfaces_are(
        FILE,
        &[
            "org.ruyaos.Devices1.Audio",
            "org.ruyaos.Devices1.Network",
            "org.ruyaos.Devices1.Batteries",
            "org.ruyaos.Devices1.Bluetooth",
            "org.ruyaos.Devices1.Storage",
            "org.ruyaos.Devices1.Thermal",
            "org.ruyaos.Devices1.Time",
            "org.ruyaos.Devices1.Display",
            "org.ruyaos.Devices1.System",
        ],
    );
}
