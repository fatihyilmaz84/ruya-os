//! `ruya-saves` (ADR-067, docs/specs/08-saves.md §3.3 and §4.1): `org.ruyaos.Saves1`, the signed-in profile's saves and
//! their older versions. It opens no file: `ruya-saves-agent` does, as the profile's user, and `ruya-session` runs that.
//!
//! - [`service`]: what is decided, pure: whose saves these are, which run comes next, what an answer changes;
//! - [`room`]: how the room for older versions is shared between the apps (§3.3), pure;
//! - [`catalogue`]: the saves as the last answers told them;
//! - [`jobs`]: what the player asked for;
//! - [`records`]: the catalogue as the `a{sv}` records of the contract;
//! - [`dbus`]: the bus: who may call, the signals in their order, the time, and the two questions to others
//!   (the clock to systemd, the installed apps to Library1).
//!
//! An answer of the agent is what code of the profile's user printed. `ruya_saves_format::answer` reads it,
//! whole or not at all; nothing else of it comes in here.

pub mod catalogue;
pub mod dbus;
pub mod jobs;
pub mod records;
pub mod room;
pub mod service;
pub mod status;

#[cfg(test)]
mod service_tests;
