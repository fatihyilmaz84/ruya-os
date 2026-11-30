//! The image's units agree with this crate (RUY-1376). The app limits are the user manager's
//! `app.slice` drop-in: Flatpak starts the game in its own scope next to the `ruya-app-*.service`,
//! so a cap on the service holds nothing. `launch_command_in` sets none (its own unit tests); the
//! rule lives here, once. The VM check (`vm-session-check.sh check`) measures the same on a booted
//! image: the kernel's `memory.max` and `pids.max` of `app.slice`, and the scope below it.

use std::path::PathBuf;

fn repo_file(rel: &str) -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join(rel);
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

fn one(text: &str, key: &str) -> String {
    let v = values(text, key);
    assert_eq!(v.len(), 1, "{key}= must be set exactly once: {v:?}");
    v[0].clone()
}

#[test]
fn the_profile_users_app_slice_carries_the_app_limits() {
    let dropin = repo_file("image/rootfs/usr/lib/systemd/user/app.slice.d/50-ruya-app-limits.conf");
    assert_eq!(one(&dropin, "MemoryMax"), "90%");
    assert_eq!(one(&dropin, "TasksMax"), "8192");
    // They are slice settings: under any other section systemd ignores them.
    let header = dropin
        .lines()
        .map(str::trim)
        .find(|l| !l.is_empty() && !l.starts_with('#'));
    assert_eq!(header, Some("[Slice]"));
}
