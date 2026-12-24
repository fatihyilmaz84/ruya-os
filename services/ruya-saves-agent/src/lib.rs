//! `ruya-saves-agent` (ADR-067, docs/specs/08-saves.md §3 and §4.1): the file work of the saves, done as
//! the profile's user in a unit that ruya-session starts, one verb per run. This half reads the apps'
//! folders and keeps the older versions; restore, delete and recovery are RUY-2210's.
//!
//! - [`request`]: the one request on standard input, untrusted: closed verbs, ids by their grammar,
//!   never a path;
//! - [`live`]: what an app has now, its games by their slots or the app's one block;
//! - [`retention`]: which versions the console clears (§3.3), pure;
//! - [`store`]: the folder `versions/` of one app, and what a run may do to it;
//! - [`version`]: one version made: reflink, a second look at the sources, the hash of the copies, a
//!   flush, the manifest last;
//! - [`answer`]: what is printed; [`run`]: the verbs;
//! - [`disk`]: the real folders, every step from an open handle and never through a link.
//!
//! What a slot and a manifest are, and every limit, is `ruya-saves-format`'s. The app's folder is
//! hostile and may change while it is read: every read is bounded and judged on the copy. **No call
//! here may open a socket**, a user or group lookup included: the unit's call filter kills the process.

pub mod answer;
pub mod disk;
pub mod live;
pub mod request;
pub mod retention;
pub mod run;
pub mod store;
pub mod version;

#[cfg(test)]
mod run_tests;
#[cfg(test)]
mod testsupport;
