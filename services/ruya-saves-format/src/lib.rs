//! The formats of a game's saves as the console reads them (docs/specs/08-saves.md), internal:
//! - [`slot`]: one save slot (§2.2, ADR-066), the second reader beside `samples/ruya-saves`; both run
//!   the case files of `api/saves/cases`;
//! - [`manifest`]: what a version in the profile's store says of itself (§3);
//! - [`names`]: the grammar of a game's, a slot's and a file's name;
//! - [`request`] and [`answer`]: what a run of `ruya-saves-agent` is asked and prints (§4.1), one type for the
//!   agent and for `ruya-saves`, each checked again by the one that reads it;
//! - [`run`]: the kinds of a run with their bounds, and the words for what came of one, for `ruya-saves` and for
//!   `ruya-session`, which carries it out;
//! - [`limits`]: every number of the two formats and of the store, the ones 08 gives;
//! - [`files`]: the reads both need, by name below an open folder.
//!
//! Everything read here was written by a sandboxed app, or can have been changed by code that runs
//! as the profile. No reader panics on it, follows a link or takes more than its limit.

/// The apps' folders below a profile's home.
pub const APPS: &str = ".var/app";
/// The stores of their versions below it, one folder an app (08 §3.5): where `StateDirectory=ruyaos/saves/<app-id>` of
/// the agent's unit is.
pub const STORES: &str = ".local/state/ruyaos/saves";

pub mod answer;
pub mod files;
#[cfg(any(test, feature = "fixtures"))]
pub mod fixture;
mod json;
pub mod limits;
pub mod manifest;
pub mod names;
pub mod request;
pub mod run;
pub mod slot;

#[cfg(test)]
mod cases_tests;
