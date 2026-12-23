//! When ruya-session runs a profile's Steam reader, and how its result reaches Library1 (ADR-045 with the
//! lead's clarification of 2026-11-22, RUY-1056; ADR-065). Pure; the adapter (`library_feed.rs`, Linux)
//! feeds it `Trigger`s and runs the readers it asks for.
//!
//! The reader (`spawner::profile_scan_command`) runs:
//!   (a) when the active profile changes to a profile (not on a sign-out);
//!   (b) when Library1's name gets a new owner, for the active profile, so its items come back
//!       without a sign-in;
//!   (c) when a profile's Steam instance ends (it may have installed or removed games);
//!   (d) on `Library1.ProfileScanWanted(profile)`, which `Rescan` sends; a hint: only when
//!       `profile` is the active one, any other is ignored.
//! At most one reader per profile runs at a time; a trigger while it runs asks for one more run
//! after it (so a change during the run is not lost), never for a second one beside it.

use std::collections::BTreeSet;
use std::future::Future;
use std::time::Duration;

use ruya_ids::{parse_item, valid_profile_id, ItemId};

use crate::steam_tool::STEAM_APP_ID;

/// Something that happened.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Trigger {
    /// Profiles1's ActiveProfile was read as this value ("" = nobody); sent on every change.
    Active(String),
    /// Library1's bus name has this new owner ("" = it went away).
    LibraryOwner(String),
    /// An instance of this profile ended; `item` is its Library1 item id.
    Ended { profile: String, item: String },
    /// `Library1.ProfileScanWanted(profile)`.
    Wanted(String),
    /// The reader of this profile finished (its result already handed on).
    Done(String),
}

/// How long to wait before the second and the third try of a `PutProfileItems` that got no answer.
/// Library1 waits 45 s at most for a first read.
pub const PUT_RETRIES: [Duration; 2] = [Duration::from_secs(1), Duration::from_secs(2)];

/// The `data` of `PutProfileItems` for a reader's stdout; "" says that the reader failed, which ends
/// Library1's `reading` and changes no list.
pub fn put_data(out: Option<String>) -> String {
    out.unwrap_or_default()
}

/// The answer of `call`, tried again after each of `waits` while it fails; else its last error.
pub async fn retried<T, E, C, W>(
    waits: &[Duration],
    sleep: impl Fn(Duration) -> W,
    mut call: impl FnMut() -> C,
) -> Result<T, E>
where
    C: Future<Output = Result<T, E>>,
    W: Future<Output = ()>,
{
    for wait in waits {
        if let Ok(answer) = call().await {
            return Ok(answer);
        }
        sleep(*wait).await;
    }
    call().await
}

/// Is `item` the profile's Steam client itself (not one of its games, ADR-041)?
pub fn is_steam_client(item: &str) -> bool {
    parse_item(item) == Some(ItemId::Flatpak(STEAM_APP_ID))
}

#[derive(Debug, Default)]
pub struct Planner {
    /// The signed-in profile as last read; `None` until the first read.
    active: Option<String>,
    /// Profiles whose reader runs.
    running: BTreeSet<String>,
    /// Profiles asked for again while their reader ran.
    again: BTreeSet<String>,
}

impl Planner {
    pub fn new() -> Self {
        Self::default()
    }

    /// The profile whose reader is to run now, because of `trigger`: run it, `PutProfileItems` the
    /// result, then `Trigger::Done`.
    pub fn on(&mut self, trigger: Trigger) -> Option<String> {
        match trigger {
            Trigger::Active(profile) => {
                if self.active.as_ref() == Some(&profile) {
                    return None;
                }
                self.active = Some(profile);
                self.scan_active()
            }
            Trigger::LibraryOwner(owner) => {
                if owner.is_empty() {
                    return None;
                }
                self.scan_active()
            }
            Trigger::Ended { profile, item } => {
                if is_steam_client(&item) {
                    self.scan(&profile)
                } else {
                    None
                }
            }
            // A hint: only the profile this service knows is signed in is scanned, whatever
            // the signal names (a new sign-in scans itself).
            Trigger::Wanted(profile) => {
                if self.is_active(&profile) {
                    self.scan(&profile)
                } else {
                    None
                }
            }
            Trigger::Done(profile) => {
                self.running.remove(&profile);
                if self.again.remove(&profile) {
                    self.scan(&profile)
                } else {
                    None
                }
            }
        }
    }

    /// Is `profile` the signed-in profile as last read (never "" or before the first read)?
    pub fn is_active(&self, profile: &str) -> bool {
        !profile.is_empty() && self.active.as_deref() == Some(profile)
    }

    /// A scan of the active profile; none for nobody and while it has never been read.
    fn scan_active(&mut self) -> Option<String> {
        let active = self.active.clone()?;
        self.scan(&active)
    }

    /// A scan of `profile`, unless one runs (then one more after it). Not a profile id: nothing.
    fn scan(&mut self, profile: &str) -> Option<String> {
        if !valid_profile_id(profile) {
            return None;
        }
        if self.running.contains(profile) {
            self.again.insert(profile.to_owned());
            return None;
        }
        self.running.insert(profile.to_owned());
        Some(profile.to_owned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn active(p: &str) -> Trigger {
        Trigger::Active(p.into())
    }
    fn scan(p: &str) -> Option<String> {
        Some(p.into())
    }
    fn ended(p: &str, item: &str) -> Trigger {
        Trigger::Ended {
            profile: p.into(),
            item: item.into(),
        }
    }

    #[test]
    fn a_sign_in_scans_and_a_sign_out_does_not() {
        let mut p = Planner::new();
        assert_eq!(p.on(active("")), None, "nobody at start");
        assert_eq!(p.on(active("p1")), scan("p1"));
        assert_eq!(p.on(active("p1")), None, "the same value again");
        p.on(Trigger::Done("p1".into()));
        assert_eq!(p.on(active("p2")), scan("p2"), "a switch");
        assert_eq!(p.on(active("")), None);
    }

    #[test]
    fn a_new_library_owner_gets_the_active_profiles_items() {
        let mut p = Planner::new();
        let owner = |name: &str| Trigger::LibraryOwner(name.into());
        assert_eq!(p.on(owner(":1.9")), None, "nothing read yet");
        p.on(active("p1"));
        p.on(Trigger::Done("p1".into()));
        assert_eq!(p.on(owner(":1.42")), scan("p1"));
        assert_eq!(p.on(owner("")), None, "it left");
        p.on(Trigger::Done("p1".into()));
        p.on(active(""));
        assert_eq!(p.on(owner(":1.50")), None);
    }

    #[test]
    fn a_failed_reader_puts_an_empty_text() {
        assert_eq!(put_data(None), "");
        assert_eq!(put_data(Some("{}".into())), "{}");
    }

    /// What a call that fails `fails` times gives with `PUT_RETRIES` (which call answered), and the
    /// seconds slept in between.
    fn put(fails: usize) -> (Result<usize, usize>, Vec<u64>) {
        let slept = std::cell::RefCell::new(Vec::new());
        let mut calls = 0;
        let result = futures_lite::future::block_on(retried(
            &PUT_RETRIES,
            |wait| {
                slept.borrow_mut().push(wait.as_secs());
                async {}
            },
            || {
                calls += 1;
                std::future::ready(if calls > fails { Ok(calls) } else { Err(calls) })
            },
        ));
        (result, slept.into_inner())
    }

    #[test]
    fn a_put_without_an_answer_is_tried_three_times_in_all() {
        assert_eq!(put(0), (Ok(1), vec![]));
        assert_eq!(put(1), (Ok(2), vec![1]));
        assert_eq!(put(2), (Ok(3), vec![1, 2]));
        assert_eq!(put(9), (Err(3), vec![1, 2]));
    }

    #[test]
    fn the_end_of_a_profiles_steam_client_scans_that_profile() {
        let mut p = Planner::new();
        p.on(active("p1"));
        p.on(Trigger::Done("p1".into()));
        let steam = "flatpak:com.valvesoftware.Steam";
        assert_eq!(p.on(ended("p2", steam)), scan("p2"), "any profile's");
        assert_eq!(p.on(ended("p1", "steam:70")), None, "a game is not Steam");
        assert_eq!(p.on(ended("p1", "flatpak:org.example.App")), None);
        assert_eq!(p.on(ended("p1", steam)), scan("p1"));
    }

    #[test]
    fn profile_scan_wanted_scans_the_active_profile() {
        let mut p = Planner::new();
        p.on(active("p3"));
        p.on(Trigger::Done("p3".into()));
        assert_eq!(p.on(Trigger::Wanted("p3".into())), scan("p3"));
    }

    #[test]
    fn profile_scan_wanted_for_any_other_profile_is_ignored() {
        let mut p = Planner::new();
        assert_eq!(
            p.on(Trigger::Wanted("p1".into())),
            None,
            "nothing read yet: the first Active scans"
        );
        p.on(active("p1"));
        p.on(Trigger::Done("p1".into()));
        assert_eq!(p.on(Trigger::Wanted("p2".into())), None, "a valid other id");
        assert_eq!(p.on(Trigger::Wanted("../x".into())), None, "malformed");
        assert_eq!(p.on(Trigger::Wanted(String::new())), None, "empty");
        assert_eq!(p.on(Trigger::Wanted("p1".into())), scan("p1"), "the active");
    }

    #[test]
    fn profile_scan_wanted_follows_sign_out_and_switch() {
        let mut p = Planner::new();
        p.on(active("p1"));
        p.on(Trigger::Done("p1".into()));
        p.on(active(""));
        assert_eq!(p.on(Trigger::Wanted("p1".into())), None, "signed out");
        p.on(active("p1"));
        p.on(Trigger::Done("p1".into()));
        p.on(active("p2"));
        p.on(Trigger::Done("p2".into()));
        assert_eq!(p.on(Trigger::Wanted("p1".into())), None, "after a switch");
        assert_eq!(p.on(Trigger::Wanted("p2".into())), scan("p2"));
    }

    #[test]
    fn is_active_is_the_signed_in_profile_only() {
        let mut p = Planner::new();
        assert!(
            !p.is_active("p1") && !p.is_active(""),
            "before the first read"
        );
        p.on(active("p1"));
        assert!(p.is_active("p1") && !p.is_active("p2"));
        p.on(active(""));
        assert!(!p.is_active("p1") && !p.is_active(""), "signed out");
    }

    #[test]
    fn at_most_one_scan_per_profile_runs_and_a_trigger_meanwhile_runs_one_more() {
        let mut p = Planner::new();
        assert_eq!(p.on(active("p1")), scan("p1"));
        assert_eq!(p.on(Trigger::Wanted("p1".into())), None, "p1 runs");
        assert_eq!(
            p.on(Trigger::Wanted("p1".into())),
            None,
            "still one more only"
        );
        assert_eq!(
            p.on(ended("p2", "flatpak:com.valvesoftware.Steam")),
            scan("p2"),
            "another profile is not held up"
        );
        assert_eq!(p.on(Trigger::Done("p1".into())), scan("p1"), "the one more");
        assert_eq!(p.on(Trigger::Done("p1".into())), None, "and no more");
        assert_eq!(p.on(Trigger::Wanted("p1".into())), scan("p1"));
    }

    #[test]
    fn the_steam_client_is_told_apart_from_its_games() {
        assert!(is_steam_client("flatpak:com.valvesoftware.Steam"));
        assert!(!is_steam_client("steam:70"));
        assert!(!is_steam_client("flatpak:com.valvesoftware.SteamLink"));
        assert!(!is_steam_client(""));
    }
}
