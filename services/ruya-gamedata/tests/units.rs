//! The image's units agree with ADR-048 A11.4 and A11.5 (RUY-1449, the RUY-1385 spike): gamedata
//! may write the staging folder and nothing else it did not have, and may open the shell's drive
//! mounts by path through the search ACL on /run/media/ruya-shell.

use ruya_contract_test::unit_files::{one, repo_file, values};

const STAGING: &str = "/var/lib/ruyaos/romstage";

#[test]
fn gamedata_writes_the_staging_folder_and_keeps_its_hardening() {
    let unit = repo_file("image/rootfs/usr/lib/systemd/system/ruya-gamedata.service");
    // A path, not StateDirectory= (that would make the folder 0700 and cut the helper off).
    assert_eq!(one(&unit, "ReadWritePaths"), STAGING);
    assert!(
        !one(&unit, "StateDirectory").contains("romstage"),
        "StateDirectory= would take the staging folder over as 0700"
    );
    assert_eq!(one(&unit, "ProtectSystem"), "strict");
    assert_eq!(one(&unit, "CapabilityBoundingSet"), "");
    assert_eq!(one(&unit, "PrivateNetwork"), "yes");
    assert_eq!(one(&unit, "NoNewPrivileges"), "yes");
    assert_eq!(one(&unit, "RestrictSUIDSGID"), "yes");
    assert_eq!(one(&unit, "UMask"), "0077");
    assert_eq!(one(&unit, "User"), "ruya-gamedata");
}

#[test]
fn the_mount_folder_is_made_with_both_acl_entries() {
    let tmpfiles = repo_file("image/rootfs/usr/lib/tmpfiles.d/ruyaos.conf");
    let line = |want: &[&str]| {
        tmpfiles.lines().any(|l| {
            let f: Vec<&str> = l.split_whitespace().collect();
            f.len() >= want.len() && f[..want.len()] == *want
        })
    };
    assert!(
        line(&["d", "/run/media/ruya-shell", "0750", "root", "root"]),
        "udisks2 adds no ACL to a folder that exists, so tmpfiles makes it"
    );
    assert!(
        line(&[
            "a+",
            "/run/media/ruya-shell",
            "-",
            "-",
            "-",
            "-",
            "user:ruya-shell:r-x,user:ruya-gamedata:--x"
        ]),
        "ruya-shell lists, ruya-gamedata only searches"
    );
}
