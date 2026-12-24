//! The image starts ruya-saves on a call alone, as a user with nothing (ADR-067, 08-saves.md section 4.1).

use ruya_contract_test::unit_files::{one, repo_file, values};
use ruya_saves::dbus::BUS_NAME;
use ruya_saves_format::answer::MAX_LIST;

const UNIT: &str = "image/rootfs/usr/lib/systemd/system/ruya-saves.service";

#[test]
fn the_bus_starts_it_and_nothing_else_does() {
    let start = "image/rootfs/usr/share/dbus-1/system-services/org.ruyaos.Saves1.service";
    let start = repo_file(start);
    assert_eq!(one(&start, "Name"), BUS_NAME);
    assert_eq!(one(&start, "SystemdService"), "ruya-saves.service");
    let unit = repo_file(UNIT);
    assert_eq!(
        (one(&unit, "Type"), one(&unit, "BusName")),
        ("dbus".into(), BUS_NAME.into())
    );
    assert!(!unit.contains("\n[Install]") && !unit.contains("\nWantedBy="));
    let enabled = repo_file("image/build/enabled-units.txt");
    assert!(!enabled.contains("ruya-saves.service"));
    // It ends with every switch of the profile: that may never count as a failing start.
    assert_eq!(one(&unit, "StartLimitIntervalSec"), "0");
}

#[test]
fn it_has_no_capability_no_network_and_no_folder() {
    let unit = repo_file(UNIT);
    for (key, value) in [
        ("User", "ruya-saves"),
        ("CapabilityBoundingSet", ""),
        ("AmbientCapabilities", ""),
        ("NoNewPrivileges", "yes"),
        ("PrivateNetwork", "yes"),
        ("RestrictAddressFamilies", "AF_UNIX"),
        ("ProtectSystem", "strict"),
        ("ProtectHome", "yes"),
    ] {
        assert_eq!(one(&unit, key), value, "{key}");
    }
    for folder in [
        "StateDirectory",
        "CacheDirectory",
        "ReadWritePaths",
        "BindPaths",
    ] {
        assert!(values(&unit, folder).is_empty(), "{folder}");
    }
    let users = repo_file("image/rootfs/usr/lib/sysusers.d/ruyaos.conf");
    assert!(users.lines().any(|l| l.starts_with("u ruya-saves -")));
    assert!(
        !users.lines().any(|l| l.starts_with("m ruya-saves")),
        "in no other group"
    );
}

/// The message, its copy and what is read from it fit beside the catalogue they replace.
#[test]
fn the_largest_answer_fits_its_memory() {
    let memory = one(&repo_file(UNIT), "MemoryMax");
    let mib: usize = memory.strip_suffix('M').expect("MiB").parse().unwrap();
    assert!(mib << 20 >= 8 * MAX_LIST);
}
