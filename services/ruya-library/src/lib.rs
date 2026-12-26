//! Library service. Parsing and merging are pure and unit-tested on any host; the `flatpak`
//! command is behind `AppLister` (Linux only); the D-Bus front end is `dbus.rs`. The Steam reader
//! (`steam.rs`) runs only as `ruya-library profile-scan`, as a profile's user (ADR-045); its
//! document is `profile_items.rs`, the per-profile view `view.rs` and which first reads have ended
//! `first_reads.rs` (ADR-065); the games its installations
//! make, with the player's links (RUY-137), are `games.rs`. The ROM collection's entries (GameData1,
//! ADR-048) become items in `roms.rs`; which app plays one (Play with, ADR-048 A13) is
//! `play_with.rs`, its choices stored by `choices.rs`; a profile's Home (row order, pins, hidden
//! items, RUY-1879) is `home.rs` and how it left the library's pages (RUY-1914) `views.rs`, stored
//! there too; the link of a `.play` port that needs the
//! player's ROM to the collection's entries is `romlink.rs`. An installed Flatpak's icon is found by
//! `icons.rs` and shown by `pictures.rs`, checked by the picture helper (ADR-063). Which build of an app is
//! installed and who made it (ADR-064) is `installed.rs`. Which controller a game sees (RUY-2340) is
//! `controller.rs`, the player's choice stored by `choices.rs`.

pub mod added;
pub mod catalog;
pub mod choices;
pub mod controller;
pub mod dbus;
pub mod first_reads;
pub mod flatpak;
pub mod games;
pub mod home;
pub mod icons;
pub mod installed;
pub mod pictures;
pub mod play;
pub mod play_with;
pub mod profile_items;
pub mod romlink;
pub mod roms;
pub mod runners;
pub mod steam;
pub mod store;
pub mod view;
pub mod views;
pub mod watch;
