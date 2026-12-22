//! The image's units agree with this crate and with ADR-063 points 1 and 2 (RUY-2108): the library
//! connects where the socket listens, the socket is the library's only, and the helper runs as its
//! own static user with ruya-romimport@'s hardening, line for line, but for the differences named
//! here. `vm-artvet-check.sh` measures the same on a booted image.

use std::collections::BTreeSet;

use ruya_artvet_wire::client::{TOTAL, WAIT};
use ruya_artvet_wire::{PEER_USER, SOCKET};
use ruya_contract_test::unit_files::{one, repo_file, values};

const HELPER_USER: &str = "ruya-artvet";
const EXEC: &str = "/usr/libexec/ruya-artvet";

fn unit(name: &str) -> String {
    repo_file(&format!("image/rootfs/usr/lib/systemd/system/{name}"))
}

/// The directives of the unit's `[Service]` section.
fn service(text: &str) -> BTreeSet<&str> {
    text.lines()
        .map(str::trim)
        .skip_while(|l| *l != "[Service]")
        .skip(1)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .collect()
}

#[test]
fn the_socket_is_the_librarys_only_and_gives_one_process_per_picture() {
    let socket = unit("ruya-artvet.socket");
    assert_eq!(one(&socket, "ListenSequentialPacket"), SOCKET);
    assert_eq!(one(&socket, "SocketUser"), PEER_USER);
    assert_eq!(one(&socket, "SocketGroup"), PEER_USER);
    assert_eq!(one(&socket, "SocketMode"), "0600");
    assert_eq!(one(&socket, "Accept"), "yes");
    assert_eq!(one(&socket, "MaxConnections"), "2");
    assert_eq!(one(&socket, "WantedBy"), "sockets.target");
    assert_eq!(
        one(&unit("ruya-library.service"), "User"),
        PEER_USER,
        "the peer is who the library runs as"
    );
}

/// The whole of both units is compared, so a line lost here, or added to romimport's alone, fails.
#[test]
fn the_helper_has_the_import_helpers_hardening_but_for_what_is_named_here() {
    let (mine, theirs) = (
        unit("ruya-artvet@.service"),
        unit("ruya-romimport@.service"),
    );
    let (mine, theirs) = (service(&mine), service(&theirs));
    let only_mine: Vec<&str> = mine.difference(&theirs).copied().collect();
    let only_theirs: Vec<&str> = theirs.difference(&mine).copied().collect();
    assert_eq!(
        only_mine,
        [
            "ExecPaths=/usr/libexec/ruya-artvet /usr/lib64 /usr/lib",
            "ExecStart=/usr/libexec/ruya-artvet",
            "Group=ruya-artvet",
            "InaccessiblePaths=/run/dbus /var/lib/ruyaos /var/cache/ruyaos -/run/media -/media -/mnt",
            "RuntimeMaxSec=30s",
            "TasksMax=4",
            "UMask=0077",
            "User=ruya-artvet",
        ]
    );
    assert_eq!(
        only_theirs,
        [
            "ExecPaths=/usr/libexec/ruya-romimport /usr/lib64 /usr/lib",
            "ExecStart=/usr/libexec/ruya-romimport",
            "Group=ruya-romstage",
            "InaccessiblePaths=/run/dbus /var/lib/ruyaos -/run/media -/media -/mnt",
            "RuntimeMaxSec=1h",
            "TasksMax=1",
            "UMask=0027",
            "User=ruya-romimport",
        ]
    );
}

/// What ADR-063 point 2 asks for by name, so it holds here even if romimport's unit changes too.
#[test]
fn the_helper_has_no_capability_bus_network_or_writable_place() {
    let helper = unit("ruya-artvet@.service");
    for (key, value) in [
        ("StandardInput", "socket"),
        ("StandardOutput", "journal"),
        ("CapabilityBoundingSet", ""),
        ("AmbientCapabilities", ""),
        ("NoNewPrivileges", "yes"),
        ("PrivateNetwork", "yes"),
        ("RestrictAddressFamilies", "none"),
        ("SystemCallArchitectures", "native"),
        ("NoExecPaths", "/"),
        ("MemoryMax", "512M"),
        ("ProtectSystem", "strict"),
        ("ProtectHome", "yes"),
        ("PrivateTmp", "yes"),
        ("PrivateDevices", "yes"),
        ("RestrictNamespaces", "yes"),
        ("MemoryDenyWriteExecute", "yes"),
    ] {
        assert_eq!(one(&helper, key), value, "{key}");
    }
    assert_eq!(
        values(&helper, "SystemCallFilter"),
        [
            "@system-service",
            "~@network-io",
            "getsockopt recvmsg sendto"
        ]
    );
    for key in [
        "ReadWritePaths",
        "BindPaths",
        "BindReadOnlyPaths",
        "StateDirectory",
        "CacheDirectory",
        "RuntimeDirectory",
        "SupplementaryGroups",
        "DynamicUser",
    ] {
        assert!(values(&helper, key).is_empty(), "{key}");
    }
}

/// The client gives up on a silent helper before the unit is ended, and on the exchange after it.
#[test]
fn the_clients_waits_fit_the_units_end() {
    let end: u64 = one(&unit("ruya-artvet@.service"), "RuntimeMaxSec")
        .strip_suffix('s')
        .and_then(|n| n.parse().ok())
        .expect("seconds");
    assert!(WAIT.as_secs() < end && end < TOTAL.as_secs());
}

#[test]
fn the_image_installs_and_enables_the_helper_and_makes_its_user_and_the_hidden_folder() {
    let containerfile = repo_file("image/Containerfile");
    assert!(containerfile.contains(&format!(
        "install -Dm755 target/release/ruya-artvet /out{EXEC} "
    )));
    assert!(containerfile.contains(" ruya-artvet.socket "));
    assert!(repo_file("image/build/enabled-units.txt")
        .lines()
        .any(|l| l.split_whitespace().next() == Some("ruya-artvet.socket")));
    let sysusers = repo_file("image/rootfs/usr/lib/sysusers.d/ruyaos.conf");
    let starts = |a, b| {
        sysusers
            .lines()
            .any(|l| l.split_whitespace().take(2).eq([a, b]))
    };
    assert!(starts("u", HELPER_USER));
    assert!(!starts("m", HELPER_USER), "the helper is in no other group");
    // InaccessiblePaths= of a missing path fails the unit.
    assert!(repo_file("image/rootfs/usr/lib/tmpfiles.d/ruyaos.conf")
        .lines()
        .any(|l| l == "d /var/cache/ruyaos 0755 root root -"));
}

#[test]
fn the_security_baseline_holds_the_unit_and_its_source() {
    let baseline: serde_json::Value =
        serde_json::from_str(&repo_file("image/security-baseline.json"))
            .expect("the baseline is JSON");
    let units = &baseline["units"];
    let row = &units["ruya-artvet@.service"];
    assert_eq!(row["user"], HELPER_USER);
    assert_eq!(
        row["max_exposure"], units["ruya-romimport@.service"]["max_exposure"],
        "no more than the helper it is modelled on"
    );
    let no_exec = baseline["no_exec"].as_array().expect("no_exec");
    assert!(no_exec
        .iter()
        .any(|e| e["unit"] == "ruya-artvet@.service" && e["source"] == "services/ruya-artvet/src"));
}
