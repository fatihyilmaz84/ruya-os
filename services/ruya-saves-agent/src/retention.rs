//! Which versions the console clears by itself (08 §3.3), pure: from what the manifests say, the time
//! and the local day of a time. The order of versions is their number `n`, never a clock; no time an
//! app wrote is looked at.

use std::collections::{BTreeMap, BTreeSet};

use ruya_saves_format::limits::{DELETED_SECS, EARLIER_DAYS, NEWEST};
use ruya_saves_format::manifest::Reason;

/// One version, as far as the rules need it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub id: String,
    /// `None`: the app's block.
    pub game: Option<String>,
    pub n: u64,
    pub time: i64,
    /// `None`: of a newer manifest format. It is never cleared.
    pub reason: Option<Reason>,
    pub kept: bool,
    /// The player deleted all of the game with it.
    pub all: bool,
    pub bytes: u64,
}

impl Entry {
    /// One the console counts, and clears when there are too many.
    fn is_automatic(&self) -> bool {
        !self.kept && !matches!(self.reason, None | Some(Reason::Deleted))
    }

    /// A deleted save whose 30 days are over.
    fn is_over(&self, now: i64) -> bool {
        !self.kept
            && self.reason == Some(Reason::Deleted)
            && now.saturating_sub(self.time) >= DELETED_SECS
    }
}

/// The ids to clear of one app's `versions` at `now`, `day` giving the local day of a time:
///
/// - of each game's automatic versions all but the [`NEWEST`] and the newest of each of the
///   [`EARLIER_DAYS`] days before those that have one;
/// - deleted saves after 30 days; when the game has nothing newer than a delete of all it had, its
///   automatic versions go with it;
/// - then, until `need` bytes in all are free, the automatic versions of every game, oldest first.
///
/// Never cleared: a kept version, and a game's newest version from a normal end (but for the delete of
/// all), which stays beside the others when it is not one of them.
pub fn clear(versions: &[Entry], now: i64, day: &dyn Fn(i64) -> i64, need: u64) -> Vec<String> {
    let mut games: BTreeMap<&Option<String>, Vec<&Entry>> = BTreeMap::new();
    for version in versions {
        games.entry(&version.game).or_default().push(version);
    }
    let mut gone: BTreeSet<&str> = BTreeSet::new();
    let mut clearable: Vec<&Entry> = Vec::new();
    for game in games.values_mut() {
        game.sort_by(|a, b| (b.n, &b.id).cmp(&(a.n, &a.id)));
        gone.extend(
            game.iter()
                .filter(|v| v.is_over(now))
                .map(|v| v.id.as_str()),
        );
        let automatic = game.iter().copied().filter(|v| v.is_automatic());
        if game.first().is_some_and(|v| v.all && v.is_over(now)) {
            gone.extend(automatic.map(|v| v.id.as_str()));
            continue;
        }
        let good = game.iter().find(|v| v.reason == Some(Reason::Played));
        let good = good.map(|v| v.id.as_str());
        let (mut days, mut earlier) = (BTreeSet::new(), 0);
        for (at, version) in automatic.enumerate() {
            let its_day = day(version.time);
            let first_of_a_day = at >= NEWEST && earlier < EARLIER_DAYS && !days.contains(&its_day);
            earlier += usize::from(first_of_a_day);
            let stays = at < NEWEST || first_of_a_day;
            if stays {
                days.insert(its_day);
            }
            if good == Some(version.id.as_str()) {
                continue;
            }
            if stays {
                clearable.push(version);
            } else {
                gone.insert(&version.id);
            }
        }
    }
    let freed = versions.iter().filter(|v| gone.contains(v.id.as_str()));
    let mut freed = freed.fold(0u64, |sum, v| sum.saturating_add(v.bytes));
    clearable.sort_by(|a, b| (a.n, &a.id).cmp(&(b.n, &b.id)));
    for version in clearable {
        if freed >= need {
            break;
        }
        freed = freed.saturating_add(version.bytes);
        gone.insert(&version.id);
    }
    gone.into_iter().map(str::to_owned).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const DAY: i64 = 86_400;
    const NOW: i64 = 20_000 * DAY + 80_000;

    fn day(time: i64) -> i64 {
        time.div_euclid(DAY)
    }

    fn entry(n: u64, days_ago: i64, reason: Reason) -> Entry {
        Entry {
            id: format!("v{n:03}"),
            game: Some("main".to_owned()),
            n,
            time: NOW - days_ago * DAY,
            reason: Some(reason),
            kept: reason == Reason::Kept,
            all: false,
            bytes: 10,
        }
    }

    /// The numbers of the versions that stay.
    fn stay(versions: &[Entry], need: u64) -> Vec<u64> {
        let gone = clear(versions, NOW, &day, need);
        let stays = versions.iter().filter(|v| !gone.contains(&v.id));
        stays.map(|v| v.n).collect()
    }

    fn played(days_ago: &[i64]) -> Vec<Entry> {
        let numbered = (1..).zip(days_ago);
        numbered
            .map(|(n, d)| entry(n, *d, Reason::Played))
            .collect()
    }

    #[test]
    fn five_sessions_tonight_do_not_push_out_yesterday() {
        assert_eq!(stay(&played(&[2, 1, 1, 0, 0, 0, 0, 0]), 0), [1, 3, 6, 7, 8]);
        // The newest three are of three days: two more days before them.
        assert_eq!(stay(&played(&[5, 4, 3, 2, 1, 0]), 0), [2, 3, 4, 5, 6]);
        // An older version of a day that has one already is no day of its own.
        assert_eq!(stay(&played(&[1, 1, 1, 0, 0]), 0), [3, 4, 5]);
        assert_eq!(stay(&played(&[0, 0]), 0), [1, 2]);
    }

    #[test]
    fn a_crash_never_clears_the_last_good_version() {
        let mut versions = vec![entry(1, 9, Reason::Played), entry(2, 9, Reason::Played)];
        versions.extend((3..12).map(|n| entry(n, 11 - n as i64, Reason::Crashed)));
        assert_eq!(stay(&versions, 0), [2, 7, 8, 9, 10, 11]);
        // Nor does a limit that is reached.
        assert_eq!(stay(&versions, u64::MAX), [2]);
    }

    #[test]
    fn a_kept_version_is_not_counted_and_never_cleared() {
        let mut versions = played(&[9, 8, 0, 0, 0, 0]);
        versions[0].kept = true;
        assert_eq!(stay(&versions, 0), [1, 2, 4, 5, 6]);
        assert_eq!(stay(&versions, u64::MAX), [1, 6]);
        // One the player no longer keeps is an automatic one.
        let mut copy = entry(1, 9, Reason::Kept);
        copy.kept = false;
        let mut versions = played(&[8, 7, 0, 0, 0, 0]);
        versions.iter_mut().for_each(|v| v.n += 1);
        versions.iter_mut().for_each(|v| v.id.push('b'));
        versions.push(copy);
        assert!(!stay(&versions, 0).contains(&1));
    }

    #[test]
    fn a_deleted_save_stays_30_days_beside_the_others() {
        let mut versions = played(&[31, 31, 31, 31, 0]);
        versions.push(entry(6, 30, Reason::Deleted));
        versions.push(entry(7, 29, Reason::Deleted));
        versions[5].time -= 1;
        assert_eq!(stay(&versions, 0), [3, 4, 5, 7]);
        assert_eq!(stay(&versions, u64::MAX), [5, 7]);
        // A clock that was set back ends nothing early.
        versions[6].time = NOW + 99 * DAY;
        assert!(stay(&versions, 0).contains(&7));
        versions[5].kept = true;
        assert!(stay(&versions, 0).contains(&6));
    }

    #[test]
    fn after_a_delete_of_all_everything_goes_together() {
        let mut versions = played(&[40, 40]);
        versions[0].kept = true;
        versions.push(entry(3, 29, Reason::Deleted));
        versions[2].all = true;
        assert_eq!(stay(&versions, 0), [1, 2, 3]);
        versions[2].time = NOW - 30 * DAY;
        assert_eq!(stay(&versions, 0), [1]);
        // Played again since: only the deleted one goes.
        versions.push(entry(4, 20, Reason::Played));
        assert_eq!(stay(&versions, 0), [1, 2, 4]);
        // A delete of one slot takes no version with it.
        versions.pop();
        versions[2].all = false;
        assert_eq!(stay(&versions, 0), [1, 2]);
    }

    #[test]
    fn a_reached_limit_clears_the_oldest_of_every_game_first_and_no_more_than_needed() {
        let mut versions = played(&[4, 3, 2, 1]);
        versions[1].game = None;
        versions[2].game = Some("other".to_owned());
        versions.push(entry(5, 0, Reason::Crashed));
        // 2 and 3 are the only good ones of their games, 4 of `main`.
        assert_eq!(stay(&versions, 1), [2, 3, 4, 5]);
        assert_eq!(stay(&versions, 10), [2, 3, 4, 5]);
        assert_eq!(stay(&versions, 11), [2, 3, 4]);
        assert_eq!(stay(&versions, u64::MAX), [2, 3, 4]);
    }

    #[test]
    fn a_version_of_a_newer_format_is_never_cleared() {
        let mut versions = played(&[9, 8, 7, 6, 5, 4]);
        versions[0].reason = None;
        assert!(stay(&versions, u64::MAX).contains(&1));
    }

    /// The table's rules on many random stores (a fixed seed, so a failure comes back).
    #[test]
    fn the_rules_hold_for_any_store() {
        let mut seed = 0x9e37_79b9_7f4a_7c15u64;
        let mut roll = move |below: u64| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed % below
        };
        let reasons = [
            Reason::Played,
            Reason::Crashed,
            Reason::Kept,
            Reason::BeforeRestore,
            Reason::BeforeFresh,
            Reason::Deleted,
        ];
        for round in 0..3_000 {
            let mut versions = Vec::new();
            for n in 1..=roll(25) {
                let mut one = entry(n, roll(45) as i64, reasons[roll(6) as usize]);
                one.game = [None, Some("main".to_owned())][roll(2) as usize].clone();
                one.kept = roll(5) == 0;
                one.all = one.reason == Some(Reason::Deleted) && roll(2) == 0;
                one.bytes = roll(50);
                if roll(15) == 0 {
                    one.reason = None;
                }
                versions.push(one);
            }
            let need = [0, roll(400)][roll(2) as usize];
            let gone = clear(&versions, NOW, &day, need);
            let left: Vec<&Entry> = versions.iter().filter(|v| !gone.contains(&v.id)).collect();
            for game in [None, Some("main".to_owned())] {
                let of = |v: &&&Entry| v.game == game;
                let before: Vec<&Entry> = versions.iter().filter(|v| v.game == game).collect();
                let deleted_all = before.last().is_some_and(|v| v.all && v.is_over(NOW));
                let good = before.iter().rfind(|v| v.reason == Some(Reason::Played));
                if let Some(good) = good {
                    let stays = left.iter().any(|v| v.id == good.id);
                    assert!(stays || deleted_all && !good.kept, "{round}: {before:?}");
                }
                let automatic = left.iter().filter(of).filter(|v| v.is_automatic());
                let good = good.map(|v| v.id.as_str());
                let beside = automatic.clone().any(|v| good == Some(&v.id));
                assert!(automatic.count() <= 5 + usize::from(beside), "{round}");
                if need == 0 && !deleted_all {
                    let newest = before.iter().rev().filter(|v| v.is_automatic()).take(3);
                    let mut newest = newest.map(|v| &v.id);
                    assert!(newest.all(|id| !gone.contains(id)), "{round}: {before:?}");
                }
            }
            for v in versions.iter().filter(|v| gone.contains(&v.id)) {
                assert!(!v.kept && v.reason.is_some(), "{round}: {v:?}");
                let young = v.reason == Some(Reason::Deleted) && NOW - v.time < 30 * DAY;
                assert!(!young, "{round}: {v:?}");
            }
            assert!(!left.iter().any(|v| v.is_over(NOW)), "{round}");
        }
    }
}
