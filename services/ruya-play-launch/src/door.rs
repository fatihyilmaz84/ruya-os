//! The ROM door as the launcher uses it (`org.ruyaos.Platform1.Roms`, ADR-048 A10, A11, A15; the
//! launcher is the door's client inside the game's own sandbox, ADR-039 amendment 2): the calls
//! and signals [`crate::rom`] needs, behind one trait, [`DoorClient`]. The real one is
//! `linux::LinuxDoor` (blocking zbus on the system bus, Linux only); [`crate::fake::FakeDoor`]
//! answers from a script for the tests.
//!
//! The names and signatures here are the contract's (`api/dbus/org.ruyaos.Platform1.xml`);
//! `tests/door_contract.rs` holds [`CALLS`], [`SIGNALS`] and [`STATUSES`] to that file.

use std::fmt;
use std::time::Duration;

/// The door's bus name.
pub const BUS_NAME: &str = "org.ruyaos.Platform1";
/// Its object.
pub const OBJECT_PATH: &str = "/org/ruyaos/Platform1";
/// The interface every call and signal below is a member of.
pub const INTERFACE: &str = "org.ruyaos.Platform1.Roms";

/// The methods the launcher calls, with the contract's shape (the `ruya_contract_test::parse`
/// form: each argument as direction and signature, in order).
pub const CALLS: [(&str, &str); 4] = [
    ("ListRoms", "(in:s, in:u, in:u, out:s, out:aa{sv})"),
    ("RequestRomAccess", "(in:s, in:a{sv}, out:s, out:s)"),
    ("CancelRomAccess", "(in:s, out:s)"),
    ("OpenRom", "(in:s, in:u, out:s, out:a(sh))"),
];

/// The signals it waits for, with their signatures.
pub const SIGNALS: [(&str, &str); 2] = [("RomAccessResponse", "(s, s, as)"), ("HeldChanged", "()")];

/// The status words the launcher tells apart; any other word is a failure ([`crate::rom`]).
pub mod status {
    /// Success.
    pub const OK: &str = "ok";
    /// A request ended without access (RomAccessResponse).
    pub const CANCELLED: &str = "cancelled";
    /// The app's profile is not the active one, or the instance holds no grant for the id.
    pub const NOT_ALLOWED: &str = "not-allowed";
    /// A held entry was deleted.
    pub const NOT_FOUND: &str = "not-found";
    /// A held entry's drive is absent.
    pub const UNAVAILABLE: &str = "unavailable";
}

/// Every status word of [`status`], held to the contract's header list by a test.
pub const STATUSES: [&str; 5] = [
    status::OK,
    status::CANCELLED,
    status::NOT_ALLOWED,
    status::NOT_FOUND,
    status::UNAVAILABLE,
];

/// The scope of a request by hash (`RequestRomAccess("hash", {system, sha1s})`).
pub const SCOPE_HASH: &str = "hash";
/// The scope that lists what the instance holds this time (`ListRoms("held", ...)`).
pub const SCOPE_HELD: &str = "held";

/// One member of a held entry as its record lists it: its file name and its SHA-1 when the record
/// has one.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecordMember {
    /// The member's file name.
    pub name: String,
    /// Its `sha1`, lowercase hex.
    pub sha1: Option<String>,
}

/// An entry the instance holds, as `ListRoms("held")` lists it: the keys the launcher reads.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HeldRom {
    /// The entry id (32 lowercase hex).
    pub id: String,
    /// Its system id.
    pub system: String,
    /// Its primary member's SHA-1 (`hashes.sha1`).
    pub sha1: String,
    /// How many discs it has (`discs`).
    pub discs: u32,
    /// Every member in OpenRom's order.
    pub members: Vec<RecordMember>,
}

/// A signal of the door for this instance.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DoorEvent {
    /// `RomAccessResponse(request, status, roms)`.
    Response {
        /// The request it ends.
        request: String,
        /// `ok`, `cancelled` or `failed`.
        status: String,
        /// The entry ids granted (for `ok`).
        roms: Vec<String>,
    },
    /// `HeldChanged()`: what the instance holds changed (a launch ROM bound to it).
    HeldChanged,
}

/// Why a door call gave no answer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DoorError {
    /// No bus, no talk line to the door, or the door is not on the bus: the call was not answered.
    Bus(String),
    /// The door is there but gave no usable answer: a reply of another shape than its contract's,
    /// or none in time.
    Reply(String),
}

impl fmt::Display for DoorError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            DoorError::Bus(why) | DoorError::Reply(why) => f.write_str(why),
        }
    }
}

/// The door's calls and signals, in the order [`crate::rom::fetch`] uses them. Between
/// [`Self::open`] and [`Self::close`] there is one connection.
pub trait DoorClient {
    /// Connect to the system bus and subscribe to the door's signals (`RomAccessResponse` and
    /// `HeldChanged`), before any call, so no answer is missed.
    fn open(&mut self) -> Result<(), DoorError>;
    /// `ListRoms("held", 0, ruya_ids::MAX_PAGE)`: the status and the entries the instance holds.
    fn list_held(&mut self) -> Result<(String, Vec<HeldRom>), DoorError>;
    /// `RequestRomAccess("hash", {system, sha1s})`: the status and the request id.
    fn request_hash(
        &mut self,
        system: &str,
        sha1s: &[String],
    ) -> Result<(String, String), DoorError>;
    /// `CancelRomAccess(request)`: the status.
    fn cancel_request(&mut self, request: &str) -> Result<String, DoorError>;
    /// The next signal of [`Self::open`]'s subscription, waiting at most `within`; none when the
    /// time ran out.
    fn next_event(&mut self, within: Duration) -> Result<Option<DoorEvent>, DoorError>;
    /// `OpenRom(id, max_fds)` with the most members a set has (its connection takes them all in one
    /// message, zbus has no limit of its own; ADR-048 A34): the status and each member's name with the number of its read-only fd. The
    /// client keeps the fds open (close-on-exec, as the bus gave them) until the process ends or
    /// `exec`s.
    fn open_rom(&mut self, id: &str) -> Result<(String, Vec<(String, i32)>), DoorError>;
    /// Close the connection (the fds of [`Self::open_rom`] stay open). Nothing when not open.
    fn close(&mut self);
}
