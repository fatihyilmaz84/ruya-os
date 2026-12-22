//! The wire of the ROM import helper (ADR-048 A5, A11 point 5), split from `ruya-romimport`
//! (RUY-1475) so `ruya-gamedata` reads the helper's replies without linking its archive crates
//! (sevenz-rust2, lzma-rust2, the hashers): [`wire`] is the request and the reply messages,
//! [`problem`] the named refusals and the one list of their reasons, [`names`] the one form a
//! drive's name is shown in, [`hashes`] the three hashes of a staged file, [`limits`] the caps the
//! wire checks. The helper re-exports [`wire`] and [`problem`] under its own paths.

pub mod hashes;
pub mod limits;
pub mod names;
pub mod problem;
pub mod wire;

pub use hashes::Hashes;
pub use problem::{Failure, Problem, Refusal};
