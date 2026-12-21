//! Library service. Parsing and merging are pure and unit-tested on any host; the `flatpak`
//! command is behind `AppLister` (Linux only); the D-Bus front end is `dbus.rs`. The Steam reader
//! (`steam.rs`) runs only as `ruya-library profile-scan`, as a profile's user (ADR-045); its
//! document is `profile_items.rs` and the per-profile view `view.rs`; the games its installations
//! make, with the player's links (RUY-137), are `games.rs`. The ROM collection's entries (GameData1,
//! ADR-048) become items in `roms.rs`; which app plays one (Play with, ADR-048 A13) is
//! `play_with.rs`, its choices stored by `choices.rs`; the link of a `.play` port that needs the
//! player's ROM to the collection's entries is `romlink.rs`.

pub mod added;
pub mod catalog;
pub mod choices;
pub mod dbus;
pub mod flatpak;
pub mod games;
pub mod play;
pub mod play_with;
pub mod profile_items;
pub mod romlink;
pub mod roms;
pub mod runners;
pub mod steam;
pub mod store;
pub mod view;
pub mod watch;
