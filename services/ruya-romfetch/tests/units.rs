//! The image's units agree with this crate and with ADR-048 A14 (RUY-1423 criterion 2): gamedata
//! connects where the socket listens, the socket is gamedata's only, the helper runs where the
//! image installs it as its own static user with ruya-romimport@'s hardening and network access
//! as the one difference: no capability, no bus, no view of the collection, the Internet address
//! families with the local and private ranges denied in the kernel, its seccomp filter, limits
//! and the host allow-list as its arguments; the user is made; the baseline holds the unit.
//! `vm-romfetch-check.sh unit` measures the same on a booted image.

use ruya_contract_test::unit_files::{one, repo_file, values};
use ruya_romfetch::fetch::GLOBAL_TIMEOUT;
use ruya_romfetch::url::ALLOWED_HOSTS;
use ruya_romfetch_wire::{PEER_USER, SESSION_TIME, SOCKET};
use std::time::Duration;

const HELPER_USER: &str = "ruya-romfetch";
const EXEC: &str = "/usr/libexec/ruya-romfetch";

fn unit(name: &str) -> String {
    repo_file(&format!("image/rootfs/usr/lib/systemd/system/{name}"))
}

fn helper() -> String {
    unit("ruya-romfetch@.service")
}

fn words(text: &str, key: &str) -> Vec<String> {
    values(text, key)
        .iter()
        .flat_map(|v| v.split_whitespace().map(str::to_owned).collect::<Vec<_>>())
        .collect()
}

#[test]
fn the_socket_is_gamedatas_only() {
    let socket = unit("ruya-romfetch.socket");
    assert_eq!(one(&socket, "ListenSequentialPacket"), SOCKET);
    assert_eq!(one(&socket, "SocketUser"), PEER_USER);
    assert_eq!(one(&socket, "SocketGroup"), PEER_USER);
    assert_eq!(one(&socket, "SocketMode"), "0600");
    assert_eq!(one(&socket, "Accept"), "yes");
    let max: u32 = one(&socket, "MaxConnections").parse().expect("a number");
    assert!((1..=8).contains(&max), "a small MaxConnections: {max}");
    assert_eq!(one(&socket, "WantedBy"), "sockets.target");
}

#[test]
fn the_host_allow_list_is_the_arguments() {
    let exec = one(&helper(), "ExecStart");
    let mut parts = exec.split_whitespace();
    assert_eq!(parts.next(), Some(EXEC));
    let hosts: Vec<&str> = parts.collect();
    assert_eq!(
        hosts, ALLOWED_HOSTS,
        "the unit passes exactly the URL module's hosts"
    );
}

#[test]
fn the_helper_is_its_own_user_without_capability_or_bus_and_sees_no_collection() {
    let helper = helper();
    assert_eq!(one(&helper, "User"), HELPER_USER);
    assert_eq!(one(&helper, "Group"), HELPER_USER);
    assert!(values(&helper, "DynamicUser").is_empty(), "a static user");
    assert!(
        values(&helper, "SupplementaryGroups").is_empty(),
        "in no group of the collection or the staging folder"
    );
    assert_eq!(one(&helper, "CapabilityBoundingSet"), "");
    assert!(values(&helper, "AmbientCapabilities")
        .iter()
        .all(String::is_empty));
    assert_eq!(one(&helper, "NoNewPrivileges"), "yes");
    assert_eq!(
        words(&helper, "InaccessiblePaths"),
        [
            "/run/dbus",
            "/var/lib/ruyaos",
            "-/run/media",
            "-/media",
            "-/mnt"
        ],
        "no bus, and the collection, the staging folder and the drives hidden"
    );
    for key in [
        "ReadWritePaths",
        "BindPaths",
        "BindReadOnlyPaths",
        "StateDirectory",
    ] {
        assert!(values(&helper, key).is_empty(), "{key}: it writes nothing");
    }
    assert_eq!(one(&helper, "StandardInput"), "socket");
    assert_eq!(
        one(&helper, "StandardOutput"),
        "journal",
        "the socket carries the reply only"
    );
}

#[test]
fn the_network_is_the_internet_only() {
    let helper = helper();
    assert!(
        values(&helper, "PrivateNetwork").is_empty(),
        "the one difference from ruya-romimport@"
    );
    assert_eq!(
        one(&helper, "RestrictAddressFamilies"),
        "AF_UNIX AF_INET AF_INET6"
    );
    // SSRF and DNS rebinding: whatever a name resolves to, nothing local or private is reached.
    assert_eq!(
        words(&helper, "IPAddressDeny"),
        [
            "localhost",
            "link-local",
            "multicast",
            "10.0.0.0/8",
            "172.16.0.0/12",
            "192.168.0.0/16",
            "fc00::/7",
            "0.0.0.0/8",
            "100.64.0.0/10",
            "192.0.0.0/24",
            "198.18.0.0/15",
            "240.0.0.0/4",
            "fe80::/10",
            "2002::/16"
        ]
    );
    assert!(
        values(&helper, "IPAddressAllow").is_empty(),
        "no allow undoes the deny"
    );
}

#[test]
fn the_helper_has_its_seccomp_filter_and_its_limits() {
    let helper = helper();
    assert_eq!(values(&helper, "SystemCallFilter"), ["@system-service"]);
    assert_eq!(one(&helper, "SystemCallArchitectures"), "native");
    assert_eq!(one(&helper, "MemoryMax"), "512M");
    // The last request a session takes, its whole budget, and 30 s for its vetting.
    let longest = SESSION_TIME + GLOBAL_TIMEOUT + Duration::from_secs(30);
    assert_eq!(one(&helper, "RuntimeMaxSec"), "3min");
    assert_eq!(longest, Duration::from_secs(3 * 60));
    let tasks: u32 = one(&helper, "TasksMax").parse().expect("a number");
    assert!(
        (2..=8).contains(&tasks),
        "the resolver's thread and a margin: {tasks}"
    );
    assert_eq!(one(&helper, "ProtectSystem"), "strict");
    for key in [
        "ProtectHome",
        "PrivateTmp",
        "PrivateDevices",
        "PrivateIPC",
        "RestrictNamespaces",
        "RestrictSUIDSGID",
        "RestrictRealtime",
        "MemoryDenyWriteExecute",
        "LockPersonality",
        "ProtectKernelTunables",
        "ProtectKernelModules",
        "ProtectControlGroups",
    ] {
        assert_eq!(one(&helper, key), "yes", "{key}");
    }
    // Nothing is executed: only the helper and its libraries may be mapped executable.
    assert_eq!(one(&helper, "NoExecPaths"), "/");
    assert!(words(&helper, "ExecPaths").contains(&EXEC.to_owned()));
}

#[test]
fn the_image_installs_and_enables_the_helper_and_makes_its_user() {
    let containerfile = repo_file("image/Containerfile");
    assert!(
        containerfile.contains(&format!(
            "install -Dm755 target/release/ruya-romfetch /out{EXEC} "
        )),
        "the Containerfile installs the helper at {EXEC}"
    );
    assert!(
        containerfile.contains(" ruya-romfetch.socket "),
        "the Containerfile enables the socket"
    );
    assert!(repo_file("image/build/enabled-units.txt")
        .lines()
        .any(|l| l.split_whitespace().next() == Some("ruya-romfetch.socket")));
    let sysusers = repo_file("image/rootfs/usr/lib/sysusers.d/ruyaos.conf");
    assert!(sysusers
        .lines()
        .any(|l| l.split_whitespace().take(2).eq(["u", HELPER_USER])));
    assert!(
        !sysusers
            .lines()
            .any(|l| l.split_whitespace().take(2).eq(["m", HELPER_USER])),
        "the helper is in no other group"
    );
}

#[test]
fn the_security_baseline_holds_the_unit_and_its_source() {
    let baseline: serde_json::Value =
        serde_json::from_str(&repo_file("image/security-baseline.json"))
            .expect("the baseline is JSON");
    let row = &baseline["units"]["ruya-romfetch@.service"];
    assert_eq!(row["user"], HELPER_USER);
    let mine = row["max_exposure"].as_f64().expect("an exposure");
    let romimport = baseline["units"]["ruya-romimport@.service"]["max_exposure"]
        .as_f64()
        .expect("romimport's");
    assert!(
        mine > romimport,
        "the network costs exposure: {mine} > {romimport}"
    );
    let no_exec = baseline["no_exec"].as_array().expect("no_exec");
    assert!(
        no_exec.iter().any(|e| e["unit"] == "ruya-romfetch@.service"
            && e["source"] == "services/ruya-romfetch/src"),
        "lint-private-state.ps1 rule 7 scans the helper's source"
    );
    let ports = serde_json::to_string(&baseline["ports"]).unwrap();
    assert!(!ports.contains("romfetch"), "it listens on no port");
}
