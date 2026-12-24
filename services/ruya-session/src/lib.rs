//! ruya-session: launches installed apps as a profile (`org.ruyaos.Session1`).
//!
//! In the image (T-162) it runs as root on the system bus over `systemd::SystemdSpawner`; on a
//! development host `--session` serves the session bus over a fake spawner (T-139).
//!
//! The rules (registry, state machine, exit reasons) are in `session.rs` and need no OS; the OS
//! sits behind `Spawner` (`spawner.rs`) and `ProfileDirectory` (`directory.rs`); `dbus.rs` is the
//! thin adapter.

pub mod app_run;
pub mod apps;
#[cfg(any(target_os = "linux", test))]
pub mod bounded;
pub mod dbus;
pub mod delay_lock;
pub mod directory;
#[cfg(test)]
mod fake_os;
pub mod follow;
#[cfg(target_os = "linux")]
pub mod library_feed;
pub mod lifecycle;
pub mod profile_scan;
pub mod rom_play;
pub mod runner_choice;
#[cfg(any(target_os = "linux", test))]
pub mod saves_feed;
pub mod saves_runs;
pub mod scope;
pub mod session;
pub mod shutdown;
pub mod spawner;
pub mod steam_probe;
pub mod steam_tool;
pub mod stop_setup;
#[cfg(target_os = "linux")]
pub mod systemd;
pub mod usage;
pub mod usage_store;
pub mod usage_tracker;
pub mod x11;
