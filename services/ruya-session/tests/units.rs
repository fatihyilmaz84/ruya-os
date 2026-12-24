//! The image's units agree with this crate (RUY-1376). The app limits are the user manager's
//! `app.slice` drop-in: Flatpak starts the game in its own scope next to the `ruya-app-*.service`,
//! so a cap on the service holds nothing. `launch_command_in` sets none (its own unit tests); the
//! rule lives here, once. The VM check (`vm-session-check.sh check`) measures the same on a booted
//! image: the kernel's `memory.max` and `pids.max` of `app.slice`, and the scope below it.

use ruya_contract_test::unit_files::{one, repo_file};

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

/// The saves agent is run from where the image has it (RUY-146).
#[test]
fn the_image_installs_the_saves_agent_where_its_runs_start_it() {
    let program = ruya_session::spawner::SAVES_AGENT_PROGRAM;
    let install = format!("install -Dm755 target/release/ruya-saves-agent /out{program}");
    assert!(repo_file("image/Containerfile").contains(&install));
}
