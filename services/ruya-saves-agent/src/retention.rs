//! Which versions the console clears by itself (08 §3.3), pure: from what the manifests say, the time
//! and the local day of a time. The order of versions is their number `n`, never a clock; no time an
//! app wrote is looked at.
//!
//! The console's own clock is wrong until it is synchronised (a flat battery, no network yet). So the age
//! of a version counts only in a run that knows the present, and only for a delete whose time can be
//! right ([`undated`]).

use std::collections::{BTreeMap, BTreeSet, HashMap};

use ruya_saves_format::limits::{DELETED_SECS, EARLIER_DAYS, NEWEST, NEWEST_WITHOUT_CLOCK};
use ruya_saves_format::manifest::{Reason, SlotName, SlotRecord};
use ruya_saves_format::slot::SlotKind;

/// One version, as far as the rules need it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry<'a> {
    pub id: String,
    /// `None`: the app's block.
    pub game: Option<String>,
    pub n: u64,
    /// `None`: a delete of an unknown time.
    pub time: Option<i64>,
    /// `None`: of a newer manifest format. It is never cleared.
    pub reason: Option<Reason>,
    pub kept: bool,
    /// The player deleted all of the game with it.
    pub all: bool,
    pub bytes: u64,
    pub slots: &'a [SlotRecord],
    /// The slots the game had that are not in it.
    pub left_out: &'a [SlotName],
}

impl Entry<'_> {
    /// One the console counts, and clears when there are too many.
    fn is_automatic(&self) -> bool {
        !self.kept && !matches!(self.reason, None | Some(Reason::Deleted))
    }

    /// Whether 30 days have passed since its time.
    fn is_old(&self, now: i64) -> bool {
        let age = self.time.map(|time| now.saturating_sub(time));
        age.is_some_and(|age| age >= DELETED_SECS)
    }
}

/// The deletes whose time is not known at the present `now`: they have none, one that is still to come, or
/// one before the time of an earlier version. (An earlier version's time that is still to come says
/// nothing.) With `now` as its time none of them is undated any more.
pub fn undated(versions: &[Entry], now: i64) -> Vec<String> {
    let mut by_number: Vec<&Entry> = versions.iter().collect();
    by_number.sort_by_key(|v| v.n);
    let mut latest = i64::MIN;
    let mut found = Vec::new();
    for version in by_number {
        let time = version.time.filter(|time| *time <= now);
        let known = time.is_some_and(|time| time >= latest);
        if version.reason == Some(Reason::Deleted) && !known {
            found.push(version.id.clone());
        }
        latest = latest.max(time.unwrap_or(latest));
    }
    found
}

/// How far the search for a slot in ever older versions is.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Search {
    /// A newer version left it out, and none so far holds it.
    Any,
    /// The newest that holds it has the write before the last one: one with the last write is looked for.
    LastWrite,
    Over,
}

/// Of the versions of one game, newest first, the ones that hold a slot which a later version left out: for
/// each such slot the newest that holds it, and the newest that has its last write of then. What the version
/// with the number `unread` left out nobody knows: it may be any slot of those before it. The game's newest
/// is needed as well when it misses the last write of a slot: without it nothing would say so.
fn needed<'a>(game: &[&'a Entry], unread: Option<u64>) -> BTreeSet<&'a str> {
    let of_newer_format = game.iter().find(|v| v.reason.is_none()).map(|v| v.n);
    let unread = unread.max(of_newer_format);
    let mut slots: HashMap<(SlotKind, &str), Search> = HashMap::new();
    let mut needed = BTreeSet::new();
    // A deleted version goes after 30 days, so it stands in for no other.
    let versions = game.iter().filter(|v| v.reason != Some(Reason::Deleted));
    let newest = versions.clone().next();
    let says_so = newest.filter(|v| !v.left_out.is_empty() || v.slots.iter().any(|s| s.previous));
    needed.extend(says_so.map(|v| v.id.as_str()));
    for version in versions {
        for held in version.slots {
            let search = slots.get(&(held.kind, held.slot.as_str())).copied();
            let search = search.or((unread > Some(version.n)).then_some(Search::Any));
            let wanted = match search {
                Some(Search::Any) => true,
                Some(Search::LastWrite) => !held.previous,
                Some(Search::Over) | None => false,
            };
            if wanted {
                needed.insert(version.id.as_str());
            }
            let next = match held.previous {
                true if search != Some(Search::Over) => Search::LastWrite,
                _ => Search::Over,
            };
            slots.insert((held.kind, &held.slot), next);
        }
        for slot in version.left_out {
            let search = slots.entry((slot.kind, slot.slot.as_str()));
            search.or_insert(Search::Any);
        }
    }
    needed
}

/// What becomes of one app's versions.
pub struct Plan<'a> {
    /// Deletes whose days are over, and what goes with them: these go, also when the disk is low.
    over: Vec<&'a Entry<'a>>,
    /// These are above the count and go, whatever room there is.
    uncounted: Vec<&'a Entry<'a>>,
    /// These go for room, in this order.
    clearable: Vec<&'a Entry<'a>>,
    /// These the console never clears.
    stays: Vec<&'a Entry<'a>>,
}

/// The bytes of `versions`.
pub fn sum<'a>(versions: impl IntoIterator<Item = &'a Entry<'a>>) -> u64 {
    let bytes = versions.into_iter().map(|v| v.bytes);
    bytes.fold(0, u64::saturating_add)
}

impl Plan<'_> {
    /// The bytes that are never cleared.
    pub fn stays(&self) -> u64 {
        sum(self.stays.iter().copied())
    }

    /// Those of them that also no newer version replaces: kept, deleted or of a newer format.
    pub fn stays_beside_any(&self) -> u64 {
        let others = self.stays.iter().filter(|v| !v.is_automatic());
        sum(others.copied())
    }

    /// The ids to clear, oldest first, so that a run cut in the middle leaves the delete that takes the others with
    /// it: the deletes that are over, what is above the count, then for a room of `room` bytes the oldest
    /// automatic versions of all games until the rest fits. Without a `room` (a low disk) the first alone.
    pub fn clear(&self, room: Option<u64>) -> Vec<String> {
        let mut gone = self.over.clone();
        if let Some(room) = room {
            gone.extend(&self.uncounted);
            let mut left = self
                .stays()
                .saturating_add(sum(self.clearable.iter().copied()));
            for version in &self.clearable {
                if left <= room {
                    break;
                }
                left -= version.bytes;
                gone.push(version);
            }
        }
        gone.sort_by_key(|v| v.n);
        gone.into_iter().map(|v| v.id.clone()).collect()
    }
}

/// What becomes of one app's `versions`, `day` giving the local day of a time. With the present `now`:
///
/// - of each game's automatic versions all but five: the [`NEWEST`], the newest of each of the
///   [`EARLIER_DAYS`] days before those that have one, and in the place of a day that is missing the
///   newest of the others, so that a wrong clock never leaves fewer;
/// - deleted saves after 30 days, never one that is [`undated`]; when the game has nothing newer than a
///   delete of all it had, its automatic versions go with it.
///
/// Without it (a clock that is not synchronised) no time and no day counts: of each game's automatic versions
/// all but the [`NEWEST_WITHOUT_CLOCK`] newest go, and no deleted save. In either case the rest of the
/// automatic versions may go for room ([`Plan::clear`]).
///
/// Never cleared, but for the delete of all: a kept version, a game's newest version from a normal end or
/// its newest automatic one when it has none, and the newest that holds a slot which a later one left out,
/// with the game's newest when that one left out a slot.
/// They stay beside the counted ones. Nor does one in `made` go, which this run made.
///
/// `unread` is the highest number of a version whose manifest cannot be read, of whichever game. It counts as
/// if it had left out every slot that a version before it holds, and as played after a delete of all before
/// it: that delete and what goes with it wait until it can be read or is deleted.
pub fn plan<'a>(
    versions: &'a [Entry<'a>],
    unread: Option<u64>,
    now: Option<i64>,
    day: &dyn Fn(i64) -> i64,
    made: &BTreeSet<String>,
) -> Plan<'a> {
    let mut games: BTreeMap<&Option<String>, Vec<&Entry>> = BTreeMap::new();
    for version in versions {
        games.entry(&version.game).or_default().push(version);
    }
    let undated = now.map_or(Vec::new(), |now| undated(versions, now));
    let is_over = |v: &Entry| {
        !v.kept
            && v.reason == Some(Reason::Deleted)
            && now.is_some_and(|now| v.is_old(now))
            && !undated.contains(&v.id)
    };
    let (mut over, mut uncounted, mut clearable) = (Vec::new(), Vec::new(), Vec::new());
    for game in games.values_mut() {
        game.sort_by(|a, b| (b.n, &b.id).cmp(&(a.n, &a.id)));
        let automatic: Vec<&Entry> = game.iter().copied().filter(|v| v.is_automatic()).collect();
        let of_all = game.first().filter(|v| v.all && is_over(v));
        let waits = of_all.filter(|v| unread > Some(v.n)).map(|v| v.n);
        let its_days_are_over = |v: &&Entry| is_over(v) && waits != Some(v.n);
        over.extend(game.iter().copied().filter(its_days_are_over));
        if of_all.is_some() && waits.is_none() {
            over.extend(automatic);
            continue;
        }
        let mut stay = needed(game, unread);
        let good = game.iter().find(|v| v.reason == Some(Reason::Played));
        let good = good.or(automatic.first());
        stay.extend(good.map(|v| v.id.as_str()));
        stay.extend(made.iter().map(String::as_str));
        let counted = match now {
            Some(_) => counted(&automatic, day),
            None => {
                let newest = automatic.iter().take(NEWEST_WITHOUT_CLOCK);
                newest.map(|v| v.id.as_str()).collect()
            }
        };
        for version in automatic {
            let id = version.id.as_str();
            if stay.contains(id) {
                continue;
            }
            if counted.contains(id) {
                clearable.push(version);
            } else {
                uncounted.push(version);
            }
        }
    }
    clearable.sort_by(|a, b| (a.n, &a.id).cmp(&(b.n, &b.id)));
    let may_go = over.iter().chain(&uncounted).chain(&clearable);
    let may_go: BTreeSet<&str> = may_go.map(|v| v.id.as_str()).collect();
    let stays = versions.iter().filter(|v| !may_go.contains(v.id.as_str()));
    Plan {
        stays: stays.collect(),
        over,
        uncounted,
        clearable,
    }
}

/// The five of a game's `automatic` versions, newest first, that the count leaves.
fn counted<'a>(automatic: &[&'a Entry], day: &dyn Fn(i64) -> i64) -> BTreeSet<&'a str> {
    let (newest, older) = automatic.split_at(automatic.len().min(NEWEST));
    let its_day = |v: &Entry| v.time.map(day);
    let mut days: BTreeSet<Option<i64>> = newest.iter().map(|v| its_day(v)).collect();
    let (first, others): (Vec<&Entry>, Vec<&Entry>) =
        older.iter().copied().partition(|v| days.insert(its_day(v)));
    let earlier = first.into_iter().chain(others).take(EARLIER_DAYS);
    let all = newest.iter().copied().chain(earlier);
    all.map(|v| v.id.as_str()).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const DAY: i64 = 86_400;
    const NOW: i64 = 20_000 * DAY + 80_000;

    fn day(time: i64) -> i64 {
        time.div_euclid(DAY)
    }

    fn entry(n: u64, days_ago: i64, reason: Reason) -> Entry<'static> {
        Entry {
            id: format!("v{n:03}"),
            game: Some("main".to_owned()),
            n,
            time: Some(NOW - days_ago * DAY),
            reason: Some(reason),
            kept: reason == Reason::Kept,
            all: false,
            bytes: 10,
            slots: &[],
            left_out: &[],
        }
    }

    /// The ids that go when `need` bytes in all have to.
    fn clear(
        versions: &[Entry],
        now: Option<i64>,
        day: &dyn Fn(i64) -> i64,
        need: u64,
    ) -> Vec<String> {
        let room = sum(versions).saturating_sub(need);
        plan(versions, None, now, day, &BTreeSet::new()).clear(Some(room))
    }

    /// The numbers of the versions that stay.
    fn stay(versions: &[Entry], need: u64) -> Vec<u64> {
        let gone = clear(versions, Some(NOW), &day, need);
        let stays = versions.iter().filter(|v| !gone.contains(&v.id));
        stays.map(|v| v.n).collect()
    }

    /// A fixed row of random numbers.
    fn dice() -> impl FnMut(u64) -> u64 {
        let mut seed = 0x9e37_79b9_7f4a_7c15u64;
        move |below| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed % below
        }
    }

    fn played(days_ago: &[i64]) -> Vec<Entry<'static>> {
        let numbered = (1..).zip(days_ago);
        numbered
            .map(|(n, d)| entry(n, *d, Reason::Played))
            .collect()
    }

    #[test]
    fn five_sessions_tonight_do_not_push_out_yesterday() {
        assert_eq!(stay(&played(&[2, 1, 1, 0, 0, 0, 0, 0]), 0), [1, 3, 6, 7, 8]);
        // No earlier day is there: five all the same.
        assert_eq!(stay(&played(&[0, 0, 0, 0, 0, 0, 0, 0]), 0), [4, 5, 6, 7, 8]);
        assert_eq!(stay(&played(&[1, 1, 1, 0, 0, 0]), 0), [2, 3, 4, 5, 6]);
        // The newest three are of three days: two more days before them.
        assert_eq!(stay(&played(&[5, 4, 3, 2, 1, 0]), 0), [2, 3, 4, 5, 6]);
        // An older version of a day that has one already is no day of its own.
        assert_eq!(stay(&played(&[2, 1, 1, 1, 0, 0]), 0), [1, 3, 4, 5, 6]);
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
        assert_eq!(stay(&versions, 0), [1, 2, 3, 4, 5, 6]);
        versions.push(entry(7, 0, Reason::Played));
        assert_eq!(stay(&versions, 0), [1, 2, 4, 5, 6, 7]);
        versions.pop();
        assert_eq!(stay(&versions, u64::MAX), [1, 6]);
        // One the player no longer keeps is an automatic one.
        let mut copy = entry(1, 9, Reason::Kept);
        copy.kept = false;
        let mut versions = played(&[8, 7, 0, 0, 0]);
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
        versions[4].time = Some(NOW - 30 * DAY);
        assert_eq!(stay(&versions, 0), [1, 2, 3, 4, 5, 7]);
        assert_eq!(stay(&versions, u64::MAX), [5, 7]);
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
        versions[2].time = Some(NOW - 30 * DAY);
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

    fn name(slot: &str) -> SlotName {
        SlotName {
            kind: SlotKind::Save,
            slot: slot.to_owned(),
        }
    }

    fn held(slot: &str, previous: bool) -> SlotRecord {
        SlotRecord {
            kind: SlotKind::Save,
            slot: slot.to_owned(),
            title: None,
            progress: None,
            saved_at: 0,
            size: 1,
            play_seconds: 0,
            auto: false,
            compat: None,
            format_id: None,
            previous,
        }
    }

    #[test]
    fn a_slot_that_later_versions_left_out_keeps_its_newest_version() {
        let (whole, before) = ([held("a", false)], [held("a", true)]);
        let (other, lost) = ([held("b", false)], [name("a")]);
        let mut versions = played(&[12, 11, 10, 9, 8, 7, 6, 5, 4]);
        for version in &mut versions {
            (version.slots, version.left_out) = (&other, &lost);
        }
        (versions[0].slots, versions[0].left_out) = (&whole, &[]);
        (versions[1].slots, versions[1].left_out) = (&whole, &[]);
        assert_eq!(stay(&versions, 0), [2, 5, 6, 7, 8, 9]);
        assert_eq!(stay(&versions, u64::MAX), [2, 9]);
        // The third has the write before the last: the last one stays as well.
        (versions[2].slots, versions[2].left_out) = (&before, &[]);
        assert_eq!(stay(&versions, u64::MAX), [2, 3, 9]);
        // The newest version itself took the write before.
        for version in &mut versions[2..] {
            (version.slots, version.left_out) = (&before, &[]);
        }
        assert_eq!(stay(&versions, u64::MAX), [2, 9]);
        // It is whole again: nothing older is needed.
        versions[8].slots = &whole;
        assert_eq!(stay(&versions, u64::MAX), [9]);
        // A slot the player removed was not left out.
        for version in &mut versions[2..] {
            (version.slots, version.left_out) = (&other, &[]);
        }
        assert_eq!(stay(&versions, u64::MAX), [9]);
    }

    /// The first has slot a, the second a and b, the third left b out: with a third that cannot be read
    /// nobody knows that, nor of which game it is.
    #[test]
    fn what_cannot_be_read_may_have_left_out_any_slot() {
        let (a, both) = ([held("a", false)], [held("a", false), held("b", false)]);
        let lost = [name("b")];
        let mut versions = vec![
            entry(1, 2, Reason::Played),
            entry(2, 1, Reason::Crashed),
            entry(3, 0, Reason::Played),
        ];
        versions[0].slots = &a;
        versions[1].slots = &both;
        (versions[2].slots, versions[2].left_out) = (&a, &lost);
        let gone = |versions: &[Entry], unread| {
            plan(versions, unread, Some(NOW), &day, &BTreeSet::new()).clear(Some(0))
        };
        assert_eq!(gone(&versions, None), ["v001"]);
        assert_eq!(gone(&versions[..2], None), ["v002"], "the good one stays");
        assert_eq!(gone(&versions[..2], Some(3)), Vec::<String>::new());
        // One before it says nothing of it.
        assert_eq!(gone(&versions[..2], Some(1)), ["v002"]);
        // One of a newer format is of a game that is known.
        let mut newer = versions.clone();
        (newer[2].reason, newer[2].slots, newer[2].left_out) = (None, &[], &[]);
        assert_eq!(gone(&newer, None), Vec::<String>::new());
        newer[2].game = Some("other".to_owned());
        assert_eq!(gone(&newer, None), ["v002"]);
    }

    /// The newest version says that slot b is damaged, and nothing else does: were it cleared for room, the next
    /// run would clear the only copy of b.
    #[test]
    fn the_version_that_says_a_slot_is_damaged_stays_with_its_copy() {
        let (a, b) = ([held("a", false)], [held("b", false)]);
        let (before, lost) = ([held("b", true)], [name("b")]);
        for (slots, left_out) in [(&a, &lost[..]), (&before, &[])] {
            let mut versions = vec![
                entry(1, 2, Reason::Played),
                entry(2, 1, Reason::Crashed),
                entry(3, 0, Reason::Crashed),
            ];
            versions[0].slots = &a;
            versions[1].slots = &b;
            (versions[2].slots, versions[2].left_out) = (slots, left_out);
            assert_eq!(stay(&versions, u64::MAX), [1, 2, 3]);
            // What the player deleted since says nothing of what is there.
            versions.push(entry(4, 0, Reason::Deleted));
            assert_eq!(stay(&versions, u64::MAX), [1, 2, 3, 4]);
            // With all of its slots whole it is one of many.
            (versions[2].slots, versions[2].left_out) = (&b, &[]);
            assert_eq!(stay(&versions, u64::MAX), [1, 4]);
        }
    }

    /// Played again after a delete of all, by a version that cannot be read: what would stay then waits.
    #[test]
    fn a_delete_of_all_waits_for_what_cannot_be_read() {
        let mut versions = played(&[40, 40]);
        versions.push(entry(3, 30, Reason::Deleted));
        versions[2].all = true;
        let gone = |versions: &[Entry], unread, room| {
            plan(versions, unread, Some(NOW), &day, &BTreeSet::new()).clear(room)
        };
        for room in [None, Some(u64::MAX)] {
            assert_eq!(gone(&versions, Some(4), room), Vec::<String>::new());
            assert_eq!(gone(&versions, Some(2), room), ["v001", "v002", "v003"]);
        }
        // The delete of one slot takes nothing with it, so it need not wait.
        versions[2].all = false;
        assert_eq!(gone(&versions, Some(4), None), ["v003"]);
    }

    /// Oldest first by the number and not by the name, so that a run cut in the middle leaves the delete
    /// which takes the others with it. Without a room it is the only thing that goes.
    #[test]
    fn a_delete_of_all_goes_last() {
        let mut versions = played(&[40, 40, 40]);
        versions.push(entry(11, 30, Reason::Deleted));
        versions[3].all = true;
        (versions[1].n, versions[2].n) = (9, 10);
        versions
            .iter_mut()
            .for_each(|v| v.id = format!("{}-a", v.n));
        let mut other = played(&[47, 46, 45, 44, 43, 42, 41]);
        for v in &mut other {
            (v.game, v.id) = (None, format!("{}-b", v.n));
        }
        versions.extend(other);
        let gone = |now, room| plan(&versions, None, now, &day, &BTreeSet::new()).clear(room);
        assert_eq!(gone(Some(NOW), None), ["1-a", "9-a", "10-a", "11-a"]);
        assert_eq!(gone(Some(NOW), Some(0)).len(), 4 + 6);
        assert_eq!(gone(None, None), Vec::<String>::new());
    }

    #[test]
    fn a_run_that_does_not_know_the_time_clears_no_age() {
        let mut versions = played(&[90, 80, 70, 60, 50, 45, 44, 43]);
        versions.push(entry(9, 40, Reason::Deleted));
        versions[8].all = true;
        assert_eq!(clear(&versions, None, &day, 0), Vec::<String>::new());
        assert_eq!(clear(&versions, None, &day, 11), ["v001", "v002"]);
        assert_eq!(clear(&versions, None, &day, u64::MAX).len(), 7);
    }

    #[test]
    fn a_delete_of_an_impossible_time_is_undated() {
        let mut versions = played(&[5, 4]);
        versions.push(entry(3, 3, Reason::Deleted));
        assert_eq!(undated(&versions, NOW), Vec::<String>::new());
        for time in [None, Some(NOW + 1), Some(NOW - 4 * DAY - 1), Some(0)] {
            versions[2].time = time;
            assert_eq!(undated(&versions, NOW), ["v003"], "{time:?}");
            assert!(stay(&versions, 0).contains(&3), "{time:?}");
        }
        // An earlier version from a clock that was ahead says nothing of a delete that has its time.
        versions[2].time = Some(NOW);
        versions[1].time = Some(NOW + 400 * DAY);
        assert_eq!(undated(&versions, NOW), Vec::<String>::new());
    }

    /// A console that is never online: the clock starts anywhere at every run. Then it goes online.
    #[test]
    fn without_a_clock_the_newest_fifty_stay_and_then_the_trusted_rules_hold() {
        let mut roll = dice();
        let slots = [held("a", false)];
        let lost = [name("a")];
        for round in 0..60 {
            let mut versions: Vec<Entry> = Vec::new();
            // Any day, or a clock that starts on the same one or two each time.
            let days = [40_000, 1, 2][round % 3];
            for n in 1..=200 {
                let reason = match roll(40) {
                    0 => Reason::Deleted,
                    1..=9 => Reason::Played,
                    _ => Reason::Crashed,
                };
                let mut one = entry(n, 0, reason);
                one.time = (reason != Reason::Deleted).then(|| roll(days) as i64 * DAY);
                one.game = [None, Some("main".to_owned())][roll(2) as usize].clone();
                one.kept = roll(40) == 0;
                one.all = reason == Reason::Deleted && roll(2) == 0;
                if one.game.is_some() {
                    match roll(30) {
                        0 => one.slots = &slots,
                        _ => one.left_out = &lost,
                    }
                }
                versions.push(one);
                let gone = clear(&versions, None, &day, 0);
                for game in [None, Some("main".to_owned())] {
                    let of_game = versions.iter().rev().filter(|v| v.game == game);
                    let of_game: Vec<&Entry> = of_game.collect();
                    let good = of_game.iter().find(|v| v.reason == Some(Reason::Played));
                    let holds =
                        |v: &&&Entry| !v.slots.is_empty() && v.reason != Some(Reason::Deleted);
                    let holder = of_game.iter().find(holds);
                    let mut newest = of_game.iter().filter(|v| v.is_automatic()).take(50);
                    let fifty: Vec<&String> = newest.by_ref().map(|v| &v.id).collect();
                    for v in &of_game {
                        let always = !v.is_automatic()
                            || good.is_some_and(|g| g.id == v.id)
                            || holder.is_some_and(|h| h.id == v.id);
                        let stays = always || fifty.contains(&&v.id);
                        assert_eq!(!gone.contains(&v.id), stays, "{round}: {v:?}");
                    }
                }
                versions.retain(|v| !gone.contains(&v.id));
            }
            // Online: the deletes get their time, and no more goes than after any other session.
            for id in undated(&versions, NOW) {
                let one = versions.iter_mut().find(|v| v.id == id);
                one.expect("a version").time = Some(NOW);
            }
            let gone = clear(&versions, Some(NOW), &day, 0);
            for v in versions.iter().filter(|v| gone.contains(&v.id)) {
                assert!(v.is_automatic(), "{round}: {v:?}");
                let newer = versions.iter().filter(|o| o.game == v.game && o.n > v.n);
                assert!(newer.filter(|o| o.is_automatic()).count() >= 3, "{round}");
            }
            for game in [None, Some("main".to_owned())] {
                let automatic = versions
                    .iter()
                    .filter(|v| v.game == game && v.is_automatic());
                let left = automatic.clone().filter(|v| !gone.contains(&v.id)).count();
                assert!(left >= automatic.count().min(5), "{round}");
            }
        }
    }

    /// The table's rules on many random stores (a fixed seed, so a failure comes back).
    #[test]
    fn the_rules_hold_for_any_store() {
        let mut roll = dice();
        let reasons = [
            Reason::Played,
            Reason::Crashed,
            Reason::Found,
            Reason::Kept,
            Reason::BeforeRestore,
            Reason::BeforeFresh,
            Reason::Deleted,
        ];
        for round in 0..3_000 {
            let mut versions = Vec::new();
            for n in 1..=roll(25) {
                let mut one = entry(n, roll(45) as i64, reasons[roll(7) as usize]);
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
            let gone = clear(&versions, Some(NOW), &day, need);
            let left: Vec<&Entry> = versions.iter().filter(|v| !gone.contains(&v.id)).collect();
            for game in [None, Some("main".to_owned())] {
                let of = |v: &&&Entry| v.game == game;
                let before: Vec<&Entry> = versions.iter().filter(|v| v.game == game).collect();
                let deleted_all = before
                    .last()
                    .is_some_and(|v| v.all && is_over(&versions, v));
                let good = before.iter().rfind(|v| v.reason == Some(Reason::Played));
                // Nobody saw it end well: the newest there is.
                let good = good.or(before.iter().rfind(|v| v.is_automatic()));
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
                let young = v.reason == Some(Reason::Deleted)
                    && v.time.is_none_or(|time| NOW - time < 30 * DAY);
                assert!(!young, "{round}: {v:?}");
            }
            assert!(!left.iter().any(|v| is_over(&versions, v)), "{round}");
        }
    }

    fn is_over(versions: &[Entry], v: &Entry) -> bool {
        v.reason == Some(Reason::Deleted)
            && !v.kept
            && v.is_old(NOW)
            && !undated(versions, NOW).contains(&v.id)
    }

    /// One game over many runs. The true time goes on; the clock shows it when it is trusted, and anything
    /// else when it is not. No delete goes before 30 days have passed since the first trusted run that saw
    /// it, and no wrong clock leaves fewer versions than the count.
    #[test]
    fn a_clock_that_jumps_clears_nothing_early() {
        let mut roll = dice();
        let (mut deletes_cleared, mut counted_away) = (0, 0);
        for round in 0..1_500 {
            let mut versions: Vec<Entry> = Vec::new();
            // When a trusted run first saw each delete.
            let mut seen: BTreeMap<String, i64> = BTreeMap::new();
            let mut time = NOW;
            for n in 1..=40 {
                time += roll(6 * DAY as u64) as i64;
                let trusted = roll(3) > 0;
                let clock = match (trusted, roll(4)) {
                    (true, _) => time,
                    (_, 0) => roll(9 * DAY as u64) as i64,
                    (_, 1) => time + roll(4_000) as i64 * DAY,
                    (_, 2) => time - roll(4_000) as i64 * DAY,
                    _ => time - roll(DAY as u64) as i64,
                };
                let now = trusted.then_some(clock);
                if let Some(now) = now {
                    for id in undated(&versions, now) {
                        let one = versions.iter_mut().find(|v| v.id == id);
                        one.expect("a version").time = Some(now);
                    }
                    assert!(undated(&versions, now).is_empty(), "{round}");
                }
                let deleted = roll(5) == 0;
                let reason = [Reason::Played, Reason::Crashed, Reason::Deleted];
                let reason = reason[if deleted { 2 } else { roll(2) as usize }];
                let mut one = entry(n, 0, reason);
                one.time = now.or((!deleted).then_some(clock));
                one.all = deleted && roll(3) == 0;
                versions.push(one);
                if trusted {
                    for v in versions
                        .iter()
                        .filter(|v| v.reason == Some(Reason::Deleted))
                    {
                        seen.entry(v.id.clone()).or_insert(time);
                    }
                }
                let gone = clear(&versions, now, &day, 0);
                assert!(trusted || gone.is_empty(), "{round}");
                let old = |id: &String| seen.get(id).is_some_and(|t| time - t >= 30 * DAY);
                let last = versions.last().expect("a version");
                let all_gone = gone.contains(&last.id);
                assert!(!all_gone || old(&last.id));
                let is_gone = |v: &&Entry| gone.contains(&v.id);
                for v in versions.iter().filter(is_gone) {
                    if v.reason == Some(Reason::Deleted) {
                        assert!(old(&v.id), "{round}: {v:?} at {time}");
                        deletes_cleared += 1;
                    } else {
                        counted_away += 1;
                    }
                }
                let automatic = versions.iter().rev().filter(|v| v.is_automatic());
                let (go, stay): (Vec<_>, Vec<_>) = automatic.clone().partition(is_gone);
                assert!(go.is_empty() || stay.len() >= 5, "{round}: {versions:?}");
                assert!(automatic.take(3).all(|v| !gone.contains(&v.id)), "{round}");
                let good = versions.iter().rfind(|v| v.reason == Some(Reason::Played));
                assert!(good.is_none_or(|v| !gone.contains(&v.id)), "{round}");
                versions.retain(|v| !gone.contains(&v.id));
            }
        }
        assert!(deletes_cleared > 1_000 && counted_away > 1_000);
    }

    /// One game with slots that break, get well, are played and removed, whatever the clock says: a slot
    /// that is damaged now is in the versions as the newest write that was ever copied. In some runs one or two
    /// manifests cannot be read, or are of a newer format.
    #[test]
    fn a_damaged_slot_is_never_cleared_from_every_version() {
        const NAMES: [&str; 3] = ["a", "b", "c"];
        #[derive(Clone, Copy, PartialEq)]
        enum State {
            Absent,
            Whole,
            Before,
            Damaged,
        }
        let mut roll = dice();
        let mut only_the_unread_said_so = 0;
        for round in 0..3_000 {
            let mut slots = [State::Absent; NAMES.len()];
            // The newest version with each slot's last write, and with any write of it, since it was there.
            let mut last = [None; NAMES.len()];
            let mut any = [None; NAMES.len()];
            type Contents = (Vec<SlotRecord>, Vec<SlotName>);
            let mut contents: BTreeMap<u64, Contents> = BTreeMap::new();
            let mut ends: BTreeMap<u64, (i64, Reason)> = BTreeMap::new();
            for n in 1..=30u64 {
                let changed = roll(NAMES.len() as u64) as usize;
                // Seldom whole, so that the versions which hold it get old.
                slots[changed] = match roll(12) {
                    0 => State::Absent,
                    1..=3 => State::Whole,
                    4 => State::Before,
                    _ => State::Damaged,
                };
                let (mut holds, mut lost) = (Vec::new(), Vec::new());
                for (i, slot) in NAMES.iter().enumerate() {
                    match slots[i] {
                        State::Absent => (last[i], any[i]) = (None, None),
                        State::Whole => {
                            holds.push(held(slot, false));
                            (last[i], any[i]) = (Some(n), Some(n));
                        }
                        State::Before => {
                            holds.push(held(slot, true));
                            any[i] = Some(n);
                        }
                        State::Damaged => lost.push(name(slot)),
                    }
                }
                contents.insert(n, (holds, lost));
                // A crash is no good version, so nothing but its slots keeps it.
                let reason = [Reason::Played, Reason::Crashed][roll(2) as usize];
                ends.insert(n, (roll(60) as i64, reason));
                // The run that made it, and a `trim`.
                for made in [BTreeSet::from([format!("v{n:03}")]), BTreeSet::new()] {
                    let mut versions: Vec<Entry> = contents
                        .iter()
                        .map(|(n, (holds, lost))| Entry {
                            slots: holds,
                            left_out: lost,
                            ..entry(*n, ends[n].0, ends[n].1)
                        })
                        .collect();
                    // The newest ones more often: their slots are the ones that count now.
                    let mut hidden: Vec<Entry> = Vec::new();
                    for _ in 0..[0, 0, 1, 2][roll(4) as usize] {
                        let last = versions.len() as u64;
                        if last > 0 {
                            let back = roll(last).min(roll(last));
                            hidden.push(versions.remove((last - 1 - back) as usize));
                        }
                    }
                    let mut unread = hidden.iter().map(|v| v.n).max();
                    if roll(3) == 0 {
                        for v in hidden.drain(..) {
                            versions.push(Entry {
                                reason: None,
                                slots: &[],
                                left_out: &[],
                                ..v
                            });
                        }
                        unread = None;
                    }
                    let now = (roll(4) > 0).then_some(NOW);
                    let need = [0, 0, roll(200), u64::MAX][roll(4) as usize];
                    let room = Some(sum(&versions).saturating_sub(need));
                    let of = |unread| plan(&versions, unread, now, &day, &made).clear(room);
                    let gone = of(unread);
                    only_the_unread_said_so += usize::from(gone != of(None));
                    let gone: Vec<u64> = versions
                        .iter()
                        .filter(|v| gone.contains(&v.id))
                        .map(|v| v.n)
                        .collect();
                    for (i, slot) in NAMES.iter().enumerate() {
                        let needed = match slots[i] {
                            State::Damaged | State::Before => [last[i], any[i]],
                            _ => [None, None],
                        };
                        for n in needed.into_iter().flatten() {
                            assert!(!gone.contains(&n), "{round}: {slot} in {n}: {versions:?}");
                        }
                    }
                    contents.retain(|n, _| !gone.contains(n));
                }
            }
        }
        assert!(only_the_unread_said_so > 500, "{only_the_unread_said_so}");
    }
}
