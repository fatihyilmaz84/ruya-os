//! The image's side of what ruya-inputd may open (RUY-2301): the devices its unit allows, the
//! modules its pads need at boot, and who else could reach `/dev/uhid`.

use ruya_contract_test::unit_files::{one, repo_file, values};

#[test]
fn the_unit_opens_the_input_nodes_uinput_and_uhid_and_no_other_device() {
    let unit = repo_file("image/rootfs/usr/lib/systemd/system/ruya-inputd.service");
    assert_eq!(one(&unit, "DevicePolicy"), "closed");
    assert_eq!(
        values(&unit, "DeviceAllow"),
        ["char-input rw", "/dev/uinput rw", "/dev/uhid rw"]
    );
    // /dev/uhid is reached through the group of the node (70-ruya-input.rules), not a capability.
    assert_eq!(one(&unit, "Group"), "ruya-input");
    assert_eq!(one(&unit, "CapabilityBoundingSet"), "");
}

#[test]
fn the_security_baseline_names_every_device_the_unit_allows() {
    let baseline: serde_json::Value =
        serde_json::from_str(&repo_file("image/security-baseline.json")).expect("JSON");
    let reason = baseline["units"]["ruya-inputd.service"]["reason"]
        .as_str()
        .expect("a reason");
    for device in ["/dev/input", "uinput", "/dev/uhid"] {
        assert!(reason.contains(device), "{device} is not in: {reason}");
    }
}

#[test]
fn the_drivers_of_the_matched_pads_load_at_boot() {
    let conf = repo_file("image/rootfs/usr/lib/modules-load.d/ruyaos-input.conf");
    let modules: Vec<&str> = conf
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .collect();
    assert_eq!(modules, ["uhid", "hid_playstation", "hid_nintendo"]);
}

#[test]
fn nobody_else_is_in_the_group_that_opens_uhid() {
    let users = repo_file("image/rootfs/usr/lib/sysusers.d/ruyaos.conf");
    let members: Vec<&str> = users
        .lines()
        .filter(|l| l.starts_with('m') && l.split_whitespace().nth(2) == Some("ruya-input"))
        .collect();
    assert!(members.is_empty(), "{members:?}");
}

/// The shell starts the game `limitMs` after Play, and Library1 may take `askMs` of that before `PreparePads` is called.
/// A DualSense that does not come up is given up early enough that the Xbox pad in its place is there too: 200 ms are left
/// for it, over twice what udev took at worst for four pads on the Dell (85 ms, 06 section 5.5).
#[test]
fn a_dualsense_is_given_up_well_inside_the_shells_wait() {
    let shell = repo_file("shell/qml/LaunchPads.qml");
    let number = |name: &str| -> u64 {
        let start = format!("readonly property int {name}: ");
        shell
            .lines()
            .find_map(|l| l.trim().strip_prefix(&start)?.parse().ok())
            .unwrap_or_else(|| panic!("{name}: <milliseconds>"))
    };
    let (limit, ask) = (number("limitMs"), number("askMs"));
    let deadline = ruya_inputd::routing::MATCH_DEADLINE.as_millis() as u64;
    assert!(
        ask + deadline + 200 <= limit,
        "{ask} ms, then {deadline} ms, of {limit} ms"
    );
}
