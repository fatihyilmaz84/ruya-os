//! The image's units agree with this crate and with ADR-048 A11 points 4 and 5 (RUY-1309
//! criterion 7): gamedata connects where the socket listens, the socket is gamedata's only, the
//! helper runs where the image installs it as its own static user, with no capability, no bus, no
//! network, its seccomp filter, MemoryMax and RuntimeMaxSec; the staging folder and the users are
//! made; the baseline holds the unit. `vm-roms-check.sh import` measures the same on a booted
//! image.

use std::path::PathBuf;

use ruya_romimport::stage::STAGED_MODE;
use ruya_romimport::wire::{PEER_USER, SOCKET};

const HELPER_USER: &str = "ruya-romimport";
const STAGE_GROUP: &str = "ruya-romstage";

fn repo_file(rel: &str) -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join(rel);
    std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
}

fn unit(name: &str) -> String {
    repo_file(&format!("image/rootfs/usr/lib/systemd/system/{name}"))
}

/// Every value of `key=` in a unit, in order (comments skipped).
fn values(text: &str, key: &str) -> Vec<String> {
    text.lines()
        .map(str::trim)
        .filter(|l| !l.starts_with('#'))
        .filter_map(|l| l.strip_prefix(key)?.strip_prefix('='))
        .map(|v| v.trim().to_owned())
        .collect()
}

fn one(text: &str, key: &str) -> String {
    let v = values(text, key);
    assert_eq!(v.len(), 1, "{key}= must be set exactly once: {v:?}");
    v[0].clone()
}

fn words(text: &str, key: &str) -> Vec<String> {
    values(text, key)
        .iter()
        .flat_map(|v| v.split_whitespace().map(str::to_owned).collect::<Vec<_>>())
        .collect()
}

#[test]
fn the_socket_is_gamedatas_only() {
    let socket = unit("ruya-romimport.socket");
    assert_eq!(one(&socket, "ListenSequentialPacket"), SOCKET);
    assert_eq!(one(&socket, "SocketUser"), PEER_USER);
    assert_eq!(one(&socket, "SocketGroup"), PEER_USER);
    assert_eq!(one(&socket, "SocketMode"), "0600");
    assert_eq!(one(&socket, "Accept"), "yes");
    assert_eq!(one(&socket, "WantedBy"), "sockets.target");
}

#[test]
fn the_helper_is_its_own_user_without_capability_bus_or_network() {
    let helper = unit("ruya-romimport@.service");
    assert_eq!(one(&helper, "User"), HELPER_USER);
    assert_eq!(one(&helper, "Group"), HELPER_USER);
    assert!(
        values(&helper, "DynamicUser").is_empty(),
        "a static user (A11.4)"
    );
    assert_eq!(one(&helper, "SupplementaryGroups"), STAGE_GROUP);
    assert_eq!(one(&helper, "CapabilityBoundingSet"), "");
    assert!(values(&helper, "AmbientCapabilities")
        .iter()
        .all(String::is_empty));
    assert_eq!(one(&helper, "NoNewPrivileges"), "yes");
    assert_eq!(one(&helper, "PrivateNetwork"), "yes");
    assert_eq!(one(&helper, "RestrictAddressFamilies"), "none");
    let hidden = words(&helper, "InaccessiblePaths");
    for path in [
        "/run/dbus",
        "/var/lib/ruyaos",
        "-/run/media",
        "-/media",
        "-/mnt",
    ] {
        assert!(
            hidden.contains(&path.to_owned()),
            "InaccessiblePaths= hides {path}"
        );
    }
    assert_eq!(one(&helper, "StandardInput"), "socket");
    assert_eq!(
        one(&helper, "StandardOutput"),
        "journal",
        "the socket carries the messages only"
    );
}

#[test]
fn the_helper_has_its_seccomp_filter_and_its_limits() {
    let helper = unit("ruya-romimport@.service");
    assert_eq!(
        values(&helper, "SystemCallFilter"),
        [
            "@system-service",
            "~@network-io",
            "getsockopt recvmsg sendto"
        ],
        "~@network-io, the three calls of its own connection put back"
    );
    assert_eq!(one(&helper, "SystemCallArchitectures"), "native");
    assert_eq!(one(&helper, "MemoryMax"), "512M");
    assert_eq!(one(&helper, "RuntimeMaxSec"), "1h");
    assert_eq!(one(&helper, "TasksMax"), "1");
    assert_eq!(one(&helper, "ProtectSystem"), "strict");
    for key in [
        "ProtectHome",
        "PrivateTmp",
        "PrivateDevices",
        "RestrictNamespaces",
        "RestrictSUIDSGID",
        "MemoryDenyWriteExecute",
        "LockPersonality",
    ] {
        assert_eq!(one(&helper, key), "yes", "{key}");
    }
    // Nothing is executed: only the helper and its libraries may be mapped executable.
    assert_eq!(one(&helper, "NoExecPaths"), "/");
    let exec = one(&helper, "ExecStart");
    assert!(words(&helper, "ExecPaths").contains(&exec));
}

#[test]
fn staged_files_are_0640_under_the_units_umask() {
    let umask =
        u32::from_str_radix(&one(&unit("ruya-romimport@.service"), "UMask"), 8).expect("octal");
    assert_eq!(umask, 0o027);
    assert_eq!(STAGED_MODE & !umask, 0o640, "A11.4: the helper writes 0640");
}

#[test]
fn the_image_installs_and_enables_the_helper() {
    let exec = one(&unit("ruya-romimport@.service"), "ExecStart");
    assert_eq!(exec, "/usr/libexec/ruya-romimport");
    let containerfile = repo_file("image/Containerfile");
    assert!(
        containerfile.contains(&format!(
            "install -Dm755 target/release/ruya-romimport /out{exec} "
        )),
        "the Containerfile installs the helper at {exec}"
    );
    assert!(
        containerfile.contains(" ruya-romimport.socket "),
        "the Containerfile enables the socket"
    );
    assert!(repo_file("image/build/enabled-units.txt")
        .lines()
        .any(|l| l.split_whitespace().next() == Some("ruya-romimport.socket")));
}

#[test]
fn the_users_the_group_and_the_staging_folder_are_made() {
    let sysusers = repo_file("image/rootfs/usr/lib/sysusers.d/ruyaos.conf");
    let line = |want: &[&str]| {
        sysusers.lines().any(|l| {
            l.split_whitespace()
                .take(want.len())
                .eq(want.iter().copied())
        })
    };
    assert!(line(&["u", HELPER_USER]), "the user {HELPER_USER}");
    assert!(line(&["g", STAGE_GROUP]), "the group {STAGE_GROUP}");
    assert!(line(&["m", HELPER_USER, STAGE_GROUP]));
    assert!(
        line(&["m", PEER_USER, STAGE_GROUP]),
        "gamedata reads the staged files through the group"
    );
    let tmpfiles = repo_file("image/rootfs/usr/lib/tmpfiles.d/ruyaos.conf");
    assert!(
        tmpfiles.lines().any(|l| l.split_whitespace().take(5).eq([
            "d",
            "/var/lib/ruyaos/romstage",
            "2770",
            PEER_USER,
            STAGE_GROUP
        ])),
        "A11.4: /var/lib/ruyaos/romstage 2770 ruya-gamedata:ruya-romstage"
    );
}

#[test]
fn the_security_baseline_holds_the_unit_and_its_source() {
    let baseline: serde_json::Value =
        serde_json::from_str(&repo_file("image/security-baseline.json"))
            .expect("the baseline is JSON");
    let row = &baseline["units"]["ruya-romimport@.service"];
    assert_eq!(
        row["user"], HELPER_USER,
        "vm-security-check.sh holds the unit to its user"
    );
    assert!(
        row["max_exposure"].as_f64().is_some_and(|e| e <= 1.6),
        "below the identity helper's"
    );
    let no_exec = baseline["no_exec"].as_array().expect("no_exec");
    assert!(
        no_exec
            .iter()
            .any(|e| e["unit"] == "ruya-romimport@.service"
                && e["source"] == "services/ruya-romimport/src"),
        "lint-private-state.ps1 rule 7 scans the helper's source"
    );
}
