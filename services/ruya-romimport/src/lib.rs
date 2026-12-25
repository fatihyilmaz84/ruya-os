//! ruya-romimport: the import helper of the ROM collection (ADR-048 point 4, A5, A11 points 4
//! and 5). `ruya-gamedata` holds the collection, no capability and no network; reading a
//! player's drive and unpacking the archives on it is parsing somebody else's bytes, so this
//! helper does it, socket-activated per import job (`ruya-romimport.socket`, 0600
//! `ruya-gamedata`; the helper answers that user's uid only, root included), as its own static
//! user `ruya-romimport` with no bus, no network, no capability, `~@network-io`, and a view that
//! hides `/var/lib/ruyaos` and the drive mounts: it works only on the folder descriptors it is
//! handed (the drive's, for a check the console's folder on it, and for an import the job's staging folder `<job>/`), never on a path of
//! the drive, and it never runs a program. The one file it opens by path is the image's own
//! `systems.toml` (`ruya_systems`), which tells a game from the rest (ADR-048 A16 point 3).
//!
//! An import walks the drive ([`import`], with `ruya_fs::walk`), unpacks `zip` and `7z` within
//! the limits of A11 point 5 ([`archive`], [`header7z`], [`limits`]), recognises `cue`, `gdi` and
//! `m3u` sets as one entry each ([`sets`]), hashes every file of a wanted group (sha1, crc32, md5:
//! [`digest`]) and stages it as `<job>/<n>` (0640, [`stage`]); a file that is not a game is never
//! staged (A16 points 3 and 6). It sends the entries and every refusal, each a named
//! [`problem::Problem`], over the wire ([`wire`]). `ruya-gamedata`'s mover then checks and copies
//! the staged files into the collection (RUY-1310); the helper's hashes only preview
//! identification. A scan (A16 point 2) walks and recognises the same way but stages, copies and
//! hashes nothing: names and sizes from the walk and the archive headers, descriptors read into
//! memory, one `scan-entry` per entry with its group.
//!
//! A check ([`check`], ADR-048 A42.11) gets the console's own folder on a drive and hashes sets that
//! another console, or this one before, filed there, where they are: it stages nothing, opens no archive
//! and answers each set as an import of it would have sent it.
//!
//! Everything here is pure and tested on every host over injected I/O; the Linux socket, the
//! folder descriptors and the staging writes live in the binary (`main.rs`).

pub mod archive;
pub mod check;
pub mod digest;
pub mod header7z;
pub mod import;
pub mod limits;
pub mod names;
pub mod serve;
pub mod sets;
pub mod stage;

// The wire and the problem names live in `ruya-romimport-wire` (RUY-1475), which `ruya-gamedata`
// links without the archive crates; the helper re-exports them under their old paths.
pub use problem::{Failure, Problem, Refusal};
pub use ruya_romimport_wire::{problem, wire};
