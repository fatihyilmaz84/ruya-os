//! ruya-gamedata: the console's one shared ROM collection (ADR-048, RUY-1153). The rules are pure
//! and tested on any host: the systems (`ruya-systems`, the data file
//! `/usr/share/ruyaos/systems.toml`), the layout of the collection (`layout.rs`), the index of its
//! entries and its pages (`index.rs`; the shape rules of an entry's members, which the mover
//! shares, are `entry_rules.rs`) and the calls (`collection.rs`), and the mover that copies an
//! import's staged sets in and writes the index (`mover.rs`, RUY-1310; its plan and sweep
//! `pending.rs`, the storage traits and their folders `fsio.rs`, RUY-1809; the duplicate rule
//! `twins.rs`, RUY-1930), the ROM Manager's settings file (`settings.rs`, RUY-1366) and its
//! changes, Delete and FixMatch (`manage.rs`, RUY-1399) and SetSystem (`set_system.rs`, ADR-048
//! A36), through the mover's plan and the one index writer, and the identification of the entries
//! against each system's table, fetched through the helper ruya-romfetch (`ident.rs`, its client
//! `fetch.rs`; RUY-1418) on the thread that also fetches the box art (`worker.rs`, its order and
//! its waits `schedule.rs`, RUY-1442), and the import jobs (RUY-1384): the job table and who may
//! cancel (`jobs.rs`), one job's steps through the import helper ruya-romimport and the mover
//! (`import.rs`), the import preview, a scan of a drive held in memory (`scan.rs`, ADR-048 A16),
//! which Devices1 volume may be read (`volume.rs`), the collection's locations on drives, which
//! come and go (`locations.rs`, ADR-048 A42), are added and removed (`location_changes.rs`) and
//! have their sets changed (`drive_sets.rs`), the games that move between the console and a drive
//! (`relocate.rs`), the room they need there (`room.rs`), which games are open (`marks.rs`), what the import helper says of sets that lie on a drive already (`check.rs`, A42.11)
//! and the client of Devices1 (`devices.rs`); both helpers' connection is
//! `ruya_seqpacket::client`. The box art store (`art.rs`, RUY-1796): the art folder's writes and
//! removals, and OpenArt's lookup, over what the folder holds in memory (`art_folder.rs`,
//! RUY-1442); the cover fetch of identified entries (`covers.rs`, RUY-1797) and the pictures
//! refused for good (`missed.rs`). Every fd the service hands out comes from the crate
//! `ruya-fd-door` (the rule, and the open through the read-only view; `open.rs` holds the view's
//! path and the service's descriptor limit); the D-Bus front end is `dbus.rs`.

pub mod art;
pub mod art_folder;
pub mod changes;
pub mod check;
pub mod check_job;
pub mod collection;
pub mod covers;
pub mod dbus;
pub mod devices;
pub mod drive_sets;
pub mod entry_rules;
pub mod fetch;
pub mod fsio;
pub mod ident;
pub mod import;
pub mod index;
pub mod jobs;
pub mod layout;
pub mod location_changes;
pub mod locations;
pub mod manage;
pub mod marks;
pub mod missed;
pub mod move_job;
pub mod mover;
pub mod open;
pub mod pending;
pub mod refusals;
pub mod relocate;
pub mod room;
pub mod scan;
pub mod schedule;
pub mod set_system;
pub mod settings;
pub mod status;
#[cfg(test)]
pub(crate) mod testsupport;
mod twins;
#[cfg(test)]
mod two_faults;
pub mod volume;
pub mod worker;
