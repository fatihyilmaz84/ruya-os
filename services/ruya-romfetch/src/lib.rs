//! The ROM fetch helper's pure core (ADR-048 A14 points 1-3, RUY-1417). `ruya-romfetch` is the one
//! process of the ROM collection with network access and no view of the collection: it downloads
//! whole per-system libretro-database dat files (so nothing about the player's collection is
//! sent) and libretro-thumbnails images by a matched game's title. This lib holds every rule of
//! that work that needs no socket:
//!
//! - [`request`]: the one-line request grammar, `dat <system-id>` or
//!   `art <system-id> boxart|snap|title <title>`;
//! - [`url`]: the one host and the two URL schemes, built from the system's libretro name;
//! - [`dat`]: the clrmamepro dat parser, untrusted bytes into a bounded [`table::Table`];
//! - [`table`]: the normalised table (sha1 to crc32, title, region, serial) and its versioned,
//!   bounded wire encoding, which `ruya-gamedata` decodes and validates again.
//!
//! The connection, the HTTPS client and the unit are RUY-1423's.

pub mod dat;
pub mod request;
pub mod table;
pub mod url;
