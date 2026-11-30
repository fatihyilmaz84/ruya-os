//! The image's unit agrees with this crate (RUY-1372): one OpenRom holds up to
//! `limits::FD_COPIES` times its fds, so `ruya-platform.service` must allow
//! `limits::LIMIT_NOFILE` open files, one value (soft and hard alike). The VM check
//! (`vm-platform-check.sh`) measures the same on a booted image.

use ruya_contract_test::unit_files::{repo_file, values};
use ruya_platform::limits::LIMIT_NOFILE;

fn unit(name: &str) -> String {
    repo_file(&format!("image/rootfs/usr/lib/systemd/system/{name}"))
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
