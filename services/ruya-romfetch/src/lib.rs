//! The ROM fetch helper (ADR-048 A14, RUY-1417 and RUY-1423). `ruya-romfetch` is the one process
//! of the ROM collection with network access and no view of the collection: it downloads whole
//! per-system libretro-database dat files (so nothing about the player's collection is sent) and
//! libretro-thumbnails images by a matched game's title, for `ruya-gamedata` only, one dat
//! or a session of images per connection of `ruya-romfetch.socket` (ADR-048 A35). Every rule is here, testable on any host:
//!
//! - [`url`]: the one host and the two URL schemes, built from the system's libretro name;
//! - [`fetch`]: the HTTPS client (ADR-048 A14.6): HTTPS only, to the unit's host allow-list, no
//!   redirect, no proxy, no Content-Encoding, a body within its cap and exactly as long as
//!   declared, under named timeouts;
//! - [`dat`]: the clrmamepro dat parser, untrusted bytes into a bounded table;
//! - [`serve`]: one connection's requests, each from the peer check to the reply.
//!
//! The request, the table and the reply are `ruya-romfetch-wire`'s, which `ruya-gamedata` uses
//! without linking this crate's HTTPS stack.

pub mod dat;
pub mod fetch;
pub mod serve;
pub mod url;
