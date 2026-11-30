//! The image's unit agrees with this crate (RUY-1372): one OpenRom holds up to
//! `limits::FD_COPIES` times its fds, so `ruya-platform.service` must allow
//! `limits::LIMIT_NOFILE` open files, one value (soft and hard alike). The VM check
//! (`vm-platform-check.sh`) measures the same on a booted image.

use std::path::PathBuf;

use ruya_platform::limits::LIMIT_NOFILE;

fn unit(name: &str) -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../image/rootfs/usr/lib/systemd/system")
        .join(name);
    std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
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

#[test]
fn the_door_may_hold_the_fds_of_its_peak() {
    let door = unit("ruya-platform.service");
    assert_eq!(
        values(&door, "LimitNOFILE"),
        [LIMIT_NOFILE.to_string()],
        "LimitNOFILE= is set exactly once, as one value, to limits::LIMIT_NOFILE"
    );
}
