//! Which first reads of this run have ended (ADR-065). The Steam lists and the ROM collection are kept
//! in memory only, so after a start the library is incomplete until each profile's first Steam read and
//! the first read of the collection have ended: until then `ListItems` answers `reading`. An end is a
//! result or a failure, and what ended never begins again. Pure: time is passed in.

use std::collections::{BTreeMap, BTreeSet};
use std::time::{Duration, Instant};

/// How long a profile is answered `reading` at most, from its first such answer: the reader's 25 s, the
/// put's 10 s and some slack (ruya-session, `library_feed.rs`). It ends a read nobody reports on: a dead
/// ruya-session, a GameData1 that hangs.
pub const LIMIT: Duration = Duration::from_secs(45);

/// What a `ListItems` for a profile is answered with (`FirstReads::ask`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Asked {
    /// The profile's first reads have ended: `ok`.
    Ended,
    /// `reading`. With `Some`, this is the first such answer for the profile, and `FirstReads::end_late`
    /// is due then.
    Reading(Option<Instant>),
}

#[derive(Debug, Default)]
pub struct FirstReads {
    /// The first read of the ROM collection has ended.
    roms: bool,
    /// The profiles whose first Steam read has ended.
    steam: BTreeSet<String>,
    /// The profiles answered `reading` and not yet over, and when that ends at the latest.
    due: BTreeMap<String, Instant>,
    /// The profiles whose `reading` ended at its limit.
    late: BTreeSet<String>,
}

impl FirstReads {
    /// `profile` "" is nobody: it has no Steam read to wait for.
    fn reading(&self, profile: &str) -> bool {
        let steam = profile.is_empty() || self.steam.contains(profile);
        let ended = steam && self.roms;
        !ended && !self.late.contains(profile)
    }

    /// `ListItems` for `profile`, now.
    pub fn ask(&mut self, profile: &str, now: Instant) -> Asked {
        if !self.reading(profile) {
            return Asked::Ended;
        }
        if self.due.contains_key(profile) {
            return Asked::Reading(None);
        }
        let due = now + LIMIT;
        self.due.insert(profile.to_owned(), due);
        Asked::Reading(Some(due))
    }

    /// A Steam read of `profile` ended. True when that ended its `reading`.
    pub fn steam_ended(&mut self, profile: &str) -> bool {
        let before = self.reading(profile);
        self.steam.insert(profile.to_owned());
        self.settle();
        before && !self.reading(profile)
    }

    /// A read of the ROM collection ended. True for the first: nobody's `reading` ended with it, and so
    /// did that of every profile whose Steam read had.
    pub fn roms_ended(&mut self) -> bool {
        let first = !std::mem::replace(&mut self.roms, true);
        self.settle();
        first
    }

    /// Ends every `reading` that is at its limit. True when there was one.
    pub fn end_late(&mut self, now: Instant) -> bool {
        let before = self.due.len();
        let late = &mut self.late;
        self.due.retain(|profile, due| {
            let over = *due <= now;
            if over {
                late.insert(profile.clone());
            }
            !over
        });
        self.due.len() != before
    }

    /// The profiles something is known of here.
    pub fn profiles(&self) -> impl Iterator<Item = &String> {
        let all = self.steam.iter().chain(self.due.keys()).chain(&self.late);
        all.filter(|profile| !profile.is_empty())
    }

    /// Forgets `profile`, which is gone. True when it was `reading`: whoever was told so hears the end.
    pub fn forget(&mut self, profile: &str) -> bool {
        self.steam.remove(profile);
        self.late.remove(profile);
        self.due.remove(profile).is_some()
    }

    /// Takes the profiles that are no longer `reading` off the clock.
    fn settle(&mut self) {
        let mut due = std::mem::take(&mut self.due);
        due.retain(|profile, _| self.reading(profile));
        self.due = due;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SEC: Duration = Duration::from_secs(1);

    #[test]
    fn a_profile_waits_for_its_steam_read_and_for_the_collection() {
        let now = Instant::now();
        let mut first = FirstReads::default();
        assert_eq!(first.ask("p1", now), Asked::Reading(Some(now + LIMIT)));
        assert_eq!(first.ask("p1", now + SEC), Asked::Reading(None), "one end");
        assert!(!first.steam_ended("p1"), "the collection is not read");
        assert_eq!(first.ask("p1", now), Asked::Reading(None));
        assert!(first.roms_ended());
        assert_eq!(first.ask("p1", now), Asked::Ended);
        assert!(matches!(first.ask("p2", now), Asked::Reading(Some(_))));
        assert!(first.steam_ended("p2"));
        assert!(!first.steam_ended("p2"), "a later read ends nothing");
        assert!(!first.roms_ended());
        assert_eq!(first.ask("p2", now), Asked::Ended);
        assert!(!first.end_late(now + LIMIT), "nobody waits any more");
    }

    #[test]
    fn nobody_waits_for_the_collection_only() {
        let now = Instant::now();
        let mut first = FirstReads::default();
        assert!(matches!(first.ask("", now), Asked::Reading(_)));
        assert!(first.roms_ended());
        assert_eq!(first.ask("", now), Asked::Ended);
    }

    #[test]
    fn the_wait_ends_45_seconds_after_its_first_answer_and_never_begins_again() {
        let now = Instant::now();
        let mut first = FirstReads::default();
        first.ask("p1", now);
        first.ask("p2", now + SEC);
        first.ask("p1", now + 44 * SEC);
        assert!(!first.end_late(now + 44 * SEC));
        assert!(first.end_late(now + 45 * SEC));
        assert_eq!(
            first.ask("p1", now),
            Asked::Ended,
            "its Steam read never came"
        );
        assert_eq!(first.ask("p2", now), Asked::Reading(None));
        assert!(!first.end_late(now + 45 * SEC), "p2 has a second left");
        assert!(first.end_late(now + 46 * SEC));
        assert!(!first.steam_ended("p1"), "it had ended");
    }

    #[test]
    fn a_profile_that_is_gone_is_forgotten() {
        let now = Instant::now();
        let mut first = FirstReads::default();
        first.ask("", now);
        first.ask("p1", now);
        first.steam_ended("p2");
        let known: Vec<_> = first.profiles().cloned().collect();
        assert_eq!(known, ["p2", "p1"], "nobody is no profile");
        assert!(first.forget("p1"), "it was told reading");
        assert!(!first.forget("p2"));
        assert_eq!(first.profiles().count(), 0);
    }
}
