//! The image's units agree with ADR-048 A11.4 and A11.5 (RUY-1449, the RUY-1385 spike): gamedata
//! may write the staging folder and, since A42.3 (RUY-2233), the shell's drives, whose folders the
//! group ruya-media may change, and may open the shell's drive mounts by path through the search
//! ACL on /run/media/ruya-shell. The box art folder (RUY-1796):
//! written by gamedata, read by the shell, seen by gamedata's fd door through a read-only view.

use ruya_contract_test::unit_files::{one, repo_file, values};
use ruya_gamedata::art::{ART_DIR, ART_VIEW_DIR};
use ruya_gamedata::open::{LIMIT_NOFILE, VIEW_DIR};

use ruya_gamedata::volume::MEDIA_DIR;

const STAGING: &str = "/var/lib/ruyaos/romstage";

/// Whether a line of `text` starts with the fields `want`.
fn has_line(text: &str, want: &[&str]) -> bool {
    text.lines().any(|l| {
        let f: Vec<&str> = l.split_whitespace().collect();
        f.len() >= want.len() && f[..want.len()] == *want
    })
}

#[test]
fn gamedata_writes_the_staging_folder_and_keeps_its_hardening() {
    let unit = repo_file("image/rootfs/usr/lib/systemd/system/ruya-gamedata.service");
    // Paths, not StateDirectory= (that would make a folder 0700 and cut the helper, or the
    // shell, off): the staging folder, the box art folder (RUY-1796) and the drives (RUY-2233, "-":
    // the service also starts without the folder), nothing else.
    assert_eq!(
        one(&unit, "ReadWritePaths"),
        format!("{STAGING} {ART_DIR} -{MEDIA_DIR}")
    );
    let state = one(&unit, "StateDirectory");
    assert!(
        !state.contains("romstage") && !state.contains("romart"),
        "StateDirectory= would take the staging or the art folder over as 0700"
    );
    assert_eq!(one(&unit, "ProtectSystem"), "strict");
    assert_eq!(one(&unit, "CapabilityBoundingSet"), "");
    assert_eq!(one(&unit, "PrivateNetwork"), "yes");
    assert_eq!(one(&unit, "NoNewPrivileges"), "yes");
    assert_eq!(one(&unit, "RestrictSUIDSGID"), "yes");
    assert_eq!(one(&unit, "UMask"), "0077");
    assert_eq!(one(&unit, "User"), "ruya-gamedata");
}

/// ADR-048 A33: the fds of the ROM doors are opened here, so the unit allows their peak.
#[test]
fn gamedata_may_hold_the_fds_of_the_doors_peak() {
    let unit = repo_file("image/rootfs/usr/lib/systemd/system/ruya-gamedata.service");
    assert_eq!(
        values(&unit, "LimitNOFILE"),
        [LIMIT_NOFILE.to_string()],
        "LimitNOFILE= is set exactly once, as one value, to open::LIMIT_NOFILE"
    );
}

/// RUY-1796: the collection and the art folder are each bound read-only to the view the fd door
/// opens through (`open::VIEW_DIR`, `art::ART_VIEW_DIR`), so an art fd is EROFS on write like a
/// ROM's; and tmpfiles makes the art folder 2750 ruya-gamedata:ruya-shell (the setgid folder gives
/// each 0640 file the group the shell reads with; never a setgid file mode).
#[test]
fn the_art_folder_is_writable_viewed_read_only_and_made_setgid_for_the_shell() {
    let unit = repo_file("image/rootfs/usr/lib/systemd/system/ruya-gamedata.service");
    assert_eq!(
        one(&unit, "BindReadOnlyPaths"),
        format!("/var/lib/ruyaos/roms:{VIEW_DIR} {ART_DIR}:{ART_VIEW_DIR}")
    );
    let tmpfiles = repo_file("image/rootfs/usr/lib/tmpfiles.d/ruyaos.conf");
    assert!(
        has_line(
            &tmpfiles,
            &["d", ART_DIR, "2750", "ruya-gamedata", "ruya-shell", "-"]
        ),
        "the art folder: 2750 ruya-gamedata:ruya-shell"
    );
    assert_eq!(ruya_gamedata::art::ART_FILE_MODE, 0o640);
}

/// ADR-048 A42.3: whoever is in ruya-media may change the folders of a player's drive, so the group
/// has the drive's mounter and the collection's service, and no unit takes it on.
#[test]
fn the_group_of_the_drives_has_the_shell_and_gamedata_alone() {
    let sysusers = repo_file("image/rootfs/usr/lib/sysusers.d/ruyaos.conf");
    let lines: Vec<&str> = sysusers
        .lines()
        .filter(|l| !l.starts_with('#') && l.contains("ruya-media"))
        .collect();
    assert_eq!(
        lines,
        [
            "g ruya-media -",
            "m ruya-shell ruya-media",
            "m ruya-gamedata ruya-media"
        ]
    );
    let units = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../image/rootfs/usr/lib/systemd/system");
    let mut read = 0;
    for file in std::fs::read_dir(units).unwrap() {
        let path = file.unwrap().path();
        if path.extension().is_none_or(|e| e != "service") {
            continue;
        }
        let unit = std::fs::read_to_string(&path).unwrap();
        for key in ["Group", "SupplementaryGroups"] {
            let groups = values(&unit, key).join(" ");
            assert!(!groups.contains("ruya-media"), "{}", path.display());
        }
        read += 1;
    }
    assert!(read > 10, "the image's units were read");
}

#[test]
fn the_mount_folder_is_made_with_both_acl_entries() {
    let tmpfiles = repo_file("image/rootfs/usr/lib/tmpfiles.d/ruyaos.conf");
    let line = |want: &[&str]| has_line(&tmpfiles, want);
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
