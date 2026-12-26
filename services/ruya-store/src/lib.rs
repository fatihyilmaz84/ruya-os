//! Store service. Everything here is platform-independent and unit-tested on any host, except
//! Flatpak itself (Linux: the `flatpak` command in `flatpak_cli.rs`, libflatpak's transactions in
//! `transaction.rs`); the D-Bus front end is `dbus.rs`.

pub mod app;
pub mod appstream;
pub mod dbus;
pub mod flatpak;
#[cfg(target_os = "linux")]
pub mod flatpak_cli;
pub mod follow;
pub mod jobs;
pub mod last_read;
pub mod level;
pub mod overrides;
pub mod queue;
pub mod refused;
pub mod reread;
pub mod saved_data;
pub mod service;
pub mod shutdown;
pub mod state;
#[cfg(target_os = "linux")]
pub mod transaction;
