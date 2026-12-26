//! The image's side of "radio keys change nothing" (RUY-2328, 01-platform.md section 3): systemd
//! holds `/dev/rfkill`, `ruya-radio-keys` sets it up, and both are there before ruya-inputd.

use ruya_contract_test::unit_files::{one, repo_file, values};

const SOCKET: &str = "ruya-radio-keys.socket";
const SERVICE: &str = "ruya-radio-keys.service";

fn unit(name: &str) -> String {
    repo_file(&format!("image/rootfs/usr/lib/systemd/system/{name}"))
}

fn lists(text: &str, key: &str, unit: &str) -> bool {
    values(text, key)
        .iter()
        .any(|v| v.split_whitespace().any(|u| u == unit))
}

#[test]
fn systemd_holds_the_rfkill_file_read_only_until_the_console_is_off() {
    let socket = unit(SOCKET);
    assert_eq!(one(&socket, "ListenSpecial"), "/dev/rfkill");
    assert_eq!(one(&socket, "DefaultDependencies"), "no");
    for key in ["Writable", "Conflicts", "BindsTo", "PartOf"] {
        assert!(values(&socket, key).is_empty(), "{key}= in {SOCKET}");
    }
}

#[test]
fn the_service_sets_that_file_up_once_and_stays_active() {
    let service = unit(SERVICE);
    assert_eq!(one(&service, "ExecStart"), "/usr/libexec/ruya-radio-keys");
    assert_eq!(one(&service, "StandardInput"), "socket");
    assert_eq!(one(&service, "Type"), "oneshot");
    assert_eq!(one(&service, "RemainAfterExit"), "yes");
    assert_eq!(one(&service, "StartLimitIntervalSec"), "0");
    assert!(lists(&service, "BindsTo", SOCKET));
    assert!(lists(&service, "After", SOCKET));
    assert!(repo_file("image/Containerfile")
        .contains("target/release/ruya-radio-keys /out/usr/libexec/ruya-radio-keys "));
}

#[test]
fn a_service_that_cannot_start_is_given_up_so_ruya_inputd_starts() {
    let seconds = |text: &str, key: &str| -> u64 {
        let value = one(text, key);
        let number = value.strip_suffix('s').expect("a time in seconds");
        number.parse().expect("a number")
    };
    let socket = unit(SOCKET);
    let tries: u64 = one(&socket, "TriggerLimitBurst").parse().expect("a number");
    let window = seconds(&socket, "TriggerLimitIntervalSec");
    let one_try = seconds(&unit(SERVICE), "TimeoutStartSec");
    assert_eq!((tries, one_try), (5, 10));
    // The limit only counts tries inside its window: slower ones would go on for ever.
    assert!(
        window > tries * one_try,
        "{tries} x {one_try} s in {window} s"
    );
}

#[test]
fn the_service_can_open_no_device_itself() {
    let service = unit(SERVICE);
    assert_eq!(one(&service, "DynamicUser"), "yes");
    assert_eq!(one(&service, "CapabilityBoundingSet"), "");
    assert_eq!(one(&service, "PrivateDevices"), "yes");
    assert!(values(&service, "DeviceAllow").is_empty());
}

#[test]
fn radio_keys_are_off_before_ruya_inputd_which_starts_without_them_too() {
    let inputd = unit("ruya-inputd.service");
    assert!(lists(&inputd, "Wants", SERVICE));
    assert!(lists(&inputd, "After", SERVICE));
    for key in ["Requires", "BindsTo", "PartOf"] {
        assert!(!lists(&inputd, key, SERVICE), "{key}= in ruya-inputd");
    }
}

#[test]
fn rfkill_loads_at_boot_before_the_socket_opens_it() {
    let conf = repo_file("image/rootfs/usr/lib/modules-load.d/ruyaos-rfkill.conf");
    let modules: Vec<&str> = conf.lines().filter(|l| !l.starts_with('#')).collect();
    assert_eq!(modules, ["rfkill"]);
    assert!(lists(
        &unit(SOCKET),
        "After",
        "systemd-modules-load.service"
    ));
}
