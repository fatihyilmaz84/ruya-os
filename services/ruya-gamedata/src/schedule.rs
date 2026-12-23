//! What the identification thread (`worker.rs`) asks the server for and when, when it tells of the
//! arrived pictures and when it tries again (ADR-048 A35 points 6, 7 and 9, RUY-1442, and A38,
//! RUY-2196): three small states that are given the time and never wait themselves.
//!
//! - [`Queue`]: the tables and pictures wanted, in their order, and when a run stops.
//! - [`News`]: the arrived pictures' ids, told in groups, as each `EntriesChanged` makes its
//!   readers read the collection again.
//! - [`Retry`]: the next try by itself after the server could not be reached.
//!
//! **A request that fails for now costs no wait** (A38 points 1 and 2). The server may be down, or
//! fail for that one alone, and a second request tells which: the failed one is set aside for
//! this run, and the next is drawn at random from the queue. When that one fails too, or nothing
//! is left, the run stops; else it goes on in its order. So a dead server gets two requests a try,
//! and one that fails now and then at most [`RUN_FAILURES`] failures a run. What was set aside is
//! remembered while the service runs and asked after all others, the longest waiting first.

use std::collections::{BTreeSet, HashMap};
use std::time::Duration;

use ruya_ids::ArtRole;

use crate::changes::ChangedIds;
use crate::index::Entry;

/// A moment: the time since the console started, the time it slept included.
pub type Time = Duration;

/// How long after the first picture of a group its ids are told.
pub const NEWS_AFTER: Duration = Duration::from_secs(1);
/// The least time between two groups.
pub const NEWS_EVERY: Duration = Duration::from_secs(5);
/// The first wait before a try, doubled by each one that fails.
pub const RETRY_FIRST: Duration = Duration::from_secs(15 * 60);
/// The longest wait before a try.
pub const RETRY_MOST: Duration = Duration::from_secs(4 * 60 * 60);
/// The least time between two tries that a returning network starts.
pub const CONNECTED_EVERY: Duration = Duration::from_secs(60);
/// The failure of a run that stops it, though the server answers in between.
pub const RUN_FAILURES: u64 = 8;

/// An entry's wanted picture, ordered by the entry's title as a list shows it.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Wanted {
    title: String,
    pub id: String,
    pub role: ArtRole,
    /// The picture's system and match. Two entries may want the same.
    picture: (String, String),
}

impl Wanted {
    pub fn new(entry: &Entry, role: ArtRole) -> Wanted {
        Wanted {
            title: entry.title.to_lowercase(),
            id: entry.id.clone(),
            role,
            picture: (entry.system.clone(), entry.match_id().to_owned()),
        }
    }
}

/// One request to the server.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub enum Ask {
    /// The identification table of this system.
    Table(String),
    Picture(Wanted),
}

/// What a request asks for, whichever entry wants it: a table's system, or a picture.
type Subject = (String, Option<(String, ArtRole)>);

impl Ask {
    fn subject(&self) -> Subject {
        match self {
            Ask::Table(system) => (system.clone(), None),
            Ask::Picture(w) => {
                let (system, match_id) = w.picture.clone();
                (system, Some((match_id, w.role)))
            }
        }
    }

    /// Whether it is a snap or a title picture, which comes after every cover.
    fn is_behind(&self) -> bool {
        matches!(self, Ask::Picture(w) if w.role != ArtRole::Cover)
    }
}

/// The requests wanted, in the order they are made: the tables, the covers of entries just
/// identified or fixed, the other covers, the snaps and title pictures, each by title; last those
/// set aside before, covers among them (module docs, ADR-048 A40). It is never saved: what is
/// wanted is worked out from the index, the folder and the misses. A picture that is not wanted
/// any more when its turn comes is not asked (`Cover::NotWanted`).
///
/// A run is what is asked until the queue is empty ([`Self::end_run`]) or everything is queued
/// again ([`Self::put_all`]).
#[derive(Debug, Default)]
pub struct Queue {
    tables: BTreeSet<Ask>,
    first: BTreeSet<Ask>,
    rest: BTreeSet<Ask>,
    /// The snaps and title pictures.
    behind: BTreeSet<Ask>,
    last: BTreeSet<(u64, Ask)>,
    /// The requests set aside that got no answer since, by the number of that failure.
    aside: HashMap<Subject, u64>,
    /// The failures so far, and how many of them came before this run.
    failures: u64,
    before: u64,
    /// The last request failed: the next one tells whether the server is there.
    in_doubt: bool,
}

impl Queue {
    /// These are wanted now too: tables, or pictures of entries just identified or fixed. One set
    /// aside in this run, or while a try is due (`waiting`), waits for the try.
    pub fn put_new(&mut self, asks: impl IntoIterator<Item = Ask>, waiting: bool) {
        for ask in asks {
            match self.aside.get(&ask.subject()) {
                Some(failure) if waiting || *failure > self.before => {}
                _ => self.place(ask, true),
            }
        }
    }

    /// Everything wanted now, in a new run.
    pub fn put_all(&mut self, asks: impl IntoIterator<Item = Ask>) {
        self.end_run();
        self.tables.clear();
        self.rest.clear();
        self.behind.clear();
        self.last.clear();
        for ask in asks {
            self.place(ask, false);
        }
    }

    /// Puts `ask` in its place in the order; `new`: its entry was just identified or fixed.
    fn place(&mut self, ask: Ask, new: bool) {
        let part = match (self.aside.get(&ask.subject()), &ask) {
            (Some(failure), _) => {
                self.last.insert((*failure, ask));
                return;
            }
            (None, Ask::Table(_)) => &mut self.tables,
            (None, Ask::Picture(_)) if ask.is_behind() => &mut self.behind,
            (None, Ask::Picture(_)) if new => &mut self.first,
            (None, Ask::Picture(_)) => &mut self.rest,
        };
        part.insert(ask);
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    fn len(&self) -> usize {
        let parts = [&self.tables, &self.first, &self.rest, &self.behind];
        parts.map(BTreeSet::len).iter().sum::<usize>() + self.last.len()
    }

    /// The next request: the first in the order, or after a failure the one drawn. `draw(n)` is a
    /// number below `n`.
    pub fn pop(&mut self, draw: &mut dyn FnMut(usize) -> usize) -> Option<Ask> {
        if self.in_doubt && !self.is_empty() {
            let drawn = draw(self.len());
            let last = self.last.iter().map(|(_, ask)| ask);
            let all = self.tables.iter().chain(&self.first).chain(&self.rest);
            let ask = all.chain(&self.behind).chain(last).nth(drawn)?.clone();
            self.retain(|a| *a != ask);
            return Some(ask);
        }
        self.tables
            .pop_first()
            .or_else(|| self.first.pop_first())
            .or_else(|| self.rest.pop_first())
            .or_else(|| self.behind.pop_first())
            .or_else(|| self.last.pop_first().map(|(_, ask)| ask))
    }

    fn retain(&mut self, keep: impl Fn(&Ask) -> bool) {
        self.tables.retain(&keep);
        self.first.retain(&keep);
        self.rest.retain(&keep);
        self.behind.retain(&keep);
        self.last.retain(|(_, ask)| keep(ask));
    }

    /// `ask` failed for now: it is set aside, whichever entry wants it. The queue is emptied, which
    /// stops the run, when the request before it failed too or the run has its last failure.
    pub fn set_aside(&mut self, ask: &Ask) {
        self.failures += 1;
        let subject = ask.subject();
        self.retain(|a| a.subject() != subject);
        self.aside.insert(subject, self.failures);
        if self.in_doubt || self.failures - self.before >= RUN_FAILURES {
            self.clear();
        }
        self.in_doubt = true;
    }

    /// `ask` did not fail for now (it was `asked`), or is not wanted any more.
    pub fn settle(&mut self, ask: &Ask, asked: bool) {
        self.aside.remove(&ask.subject());
        self.in_doubt &= !asked;
    }

    /// No snap and no title picture is asked any more, one set aside included.
    pub fn drop_behind(&mut self) {
        self.retain(|ask| !ask.is_behind());
    }

    /// Nothing is asked any more.
    pub fn clear(&mut self) {
        self.retain(|_| false);
    }

    /// Whether this run set anything aside.
    pub fn has_set_aside(&self) -> bool {
        self.failures > self.before
    }

    /// The run is over; what is queued next is another one's.
    pub fn end_run(&mut self) {
        self.before = self.failures;
        self.in_doubt = false;
    }
}

/// The arrived pictures not told of yet.
#[derive(Debug, Default)]
pub struct News {
    /// The entries a cover arrived for (`changed`), and a picture behind (`behind`).
    ids: ChangedIds,
    due: Option<Time>,
    told: Option<Time>,
}

impl News {
    /// The `role` picture of `id` arrived.
    pub fn add(&mut self, id: String, role: ArtRole, now: Time) {
        let ids = match role {
            ArtRole::Cover => &mut self.ids.changed,
            ArtRole::Snap | ArtRole::Title => &mut self.ids.behind,
        };
        if !ids.contains(&id) {
            ids.push(id);
        }
        self.due.get_or_insert_with(|| {
            let after = now + NEWS_AFTER;
            self.told.map_or(after, |told| after.max(told + NEWS_EVERY))
        });
    }

    /// When the group is told; `None` when there is none.
    pub fn due(&self) -> Option<Time> {
        self.due
    }

    /// The group, told now (empty when there is none), each entry once.
    pub fn take(&mut self, now: Time) -> ChangedIds {
        if self.due.take().is_some() {
            self.told = Some(now);
        }
        let mut ids = std::mem::take(&mut self.ids);
        ids.behind.retain(|id| !ids.changed.contains(id));
        ids
    }
}

/// The next try by itself. A wake may ask the server in between; its failure changes nothing
/// while a try is due.
#[derive(Debug)]
pub struct Retry {
    due: Option<Time>,
    wait: Duration,
    /// When a returning network last made a try due at once.
    connected: Option<Time>,
}

impl Default for Retry {
    fn default() -> Retry {
        Retry {
            due: None,
            wait: RETRY_FIRST,
            connected: None,
        }
    }
}

impl Retry {
    /// A run that set something aside is over.
    pub fn failed(&mut self, now: Time) {
        if self.due.is_none() {
            self.due = Some(now + self.wait);
            self.wait = (self.wait * 2).min(RETRY_MOST);
        }
    }

    /// The server answered: the waits begin again from the first, one that runs included.
    pub fn answered(&mut self, now: Time) {
        self.wait = RETRY_FIRST;
        self.due = self.due.map(|due| due.min(now + RETRY_FIRST));
    }

    /// The console is connected (A38 point 6): a waiting try is due at once, unless this made one
    /// due less than [`CONNECTED_EVERY`] ago, and the waits begin again. With none waiting it does
    /// nothing.
    pub fn connected(&mut self, now: Time) {
        if self.due.is_none() {
            return;
        }
        self.answered(now);
        if self.connected.is_none_or(|at| now >= at + CONNECTED_EVERY) {
            self.connected = Some(now);
            self.due = Some(now);
        }
    }

    /// When the next try is; `None` when none is wanted.
    pub fn due(&self) -> Option<Time> {
        self.due
    }

    /// Whether the try is due, which then is under way.
    pub fn take(&mut self, now: Time) -> bool {
        self.due.take_if(|due| *due <= now).is_some()
    }

    /// No try by itself: everything is asked now, or nothing may be.
    pub fn clear(&mut self) {
        self.due = None;
        self.wait = RETRY_FIRST;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testsupport::changed;

    const SECOND: Duration = Duration::from_secs(1);
    const MINUTE: Duration = Duration::from_secs(60);
    const HOUR: Duration = Duration::from_secs(60 * 60);

    fn picture(title: &str) -> Ask {
        Ask::Picture(Wanted {
            title: title.to_lowercase(),
            id: format!("id {title}"),
            role: ArtRole::Cover,
            picture: ("nes".into(), title.into()),
        })
    }

    fn snap(title: &str) -> Ask {
        match picture(title) {
            Ask::Picture(w) => Ask::Picture(Wanted {
                role: ArtRole::Snap,
                ..w
            }),
            table => table,
        }
    }

    fn pictures(titles: &[&str]) -> Vec<Ask> {
        titles.iter().map(|t| picture(t)).collect()
    }

    /// The next request in the order: no draw is wanted.
    fn next(q: &mut Queue) -> Option<Ask> {
        q.pop(&mut |_| unreachable!("a draw without a failure before it"))
    }

    fn all_of(q: &mut Queue) -> Vec<Ask> {
        std::iter::from_fn(|| next(q)).collect()
    }

    /// RUY-1442 criterion: the entries just identified come first, each part by title (whatever
    /// its case).
    #[test]
    fn the_first_ones_and_then_each_by_title() {
        let mut q = Queue::default();
        q.put_all(pictures(&["zelda", "Alpha", "beta"]));
        assert_eq!(next(&mut q), Some(picture("Alpha")));
        q.put_new(pictures(&["Yoshi", "contra"]), false);
        q.put_new([Ask::Table("nes".into())], false);
        let mut want = pictures(&["contra", "Yoshi", "beta", "zelda"]);
        want.insert(0, Ask::Table("nes".into()));
        assert_eq!(all_of(&mut q), want);
        assert!(q.is_empty());
    }

    /// RUY-1952 (A40 points 1 to 3): the snaps come after every cover, a new one too, and before
    /// what was set aside, a cover among it; the request after a failure is drawn from all. A
    /// picture set aside is one of its role.
    #[test]
    fn the_snaps_come_after_the_covers_and_before_what_was_set_aside() {
        let mut q = Queue::default();
        q.set_aside(&picture("a"));
        q.end_run();
        let all = [snap("a"), picture("a"), snap("b"), picture("b")];
        q.put_all(all.clone());
        q.put_new([snap("0"), picture("c")], false);
        let mut want = vec![picture("c"), picture("b"), snap("0"), snap("a"), snap("b")];
        want.push(picture("a"));
        assert_eq!(all_of(&mut q), want);
        q.put_all(all.clone());
        q.set_aside(&picture("b"));
        let drawn = q.pop(&mut |n| {
            assert_eq!(n, 3, "both snaps and a's cover");
            0
        });
        assert_eq!(drawn, Some(snap("a")));
        q.end_run();
        q.set_aside(&snap("a"));
        q.end_run();
        q.put_all(all);
        q.drop_behind();
        assert_eq!(all_of(&mut q), pictures(&["a", "b"]));
    }

    /// RUY-1442 review: what was set aside comes after all others, a table as well as a picture,
    /// the one that waited longest first; an answer ends that.
    #[test]
    fn what_was_set_aside_comes_last() {
        let table = Ask::Table("nes".into());
        let everything = || {
            let mut all = pictures(&["a", "b", "c"]);
            all.push(Ask::Table("nes".into()));
            all
        };
        let mut q = Queue::default();
        for ask in [&table, &picture("b"), &table, &picture("a")] {
            q.set_aside(ask);
            q.end_run();
        }
        q.put_new([picture("b")], true);
        assert!(q.is_empty(), "it waits for the try that is due");
        q.put_all(everything());
        let want = [picture("c"), picture("b"), table.clone(), picture("a")];
        assert_eq!(all_of(&mut q), want);
        q.settle(&picture("b"), true);
        q.put_all(everything());
        assert_eq!(all_of(&mut q)[..2], pictures(&["b", "c"]));
        q.put_new([picture("a")], false);
        assert_eq!(all_of(&mut q), pictures(&["a"]), "no try is due");
    }

    /// RUY-2196 (A38 point 1): after a failure the next request is drawn from all that is queued.
    /// Unless it fails too, the run goes on in its order, without what it set aside, whichever entry
    /// wants it.
    #[test]
    fn after_a_failure_one_is_drawn_and_tells() {
        let mut q = Queue::default();
        q.set_aside(&picture("e"));
        q.end_run();
        q.put_all(pictures(&["a", "b", "c", "d", "e"]));
        let same = |id: &str| {
            let Ask::Picture(w) = picture("a") else {
                unreachable!()
            };
            Ask::Picture(Wanted { id: id.into(), ..w })
        };
        q.put_new([same("a twin")], false);
        assert_eq!(next(&mut q), Some(same("a twin")));
        q.set_aside(&same("a twin"));
        assert!(q.has_set_aside());
        q.put_new([same("another")], false);
        let drawn = q.pop(&mut |n| {
            assert_eq!(n, 4, "b, c, d and e");
            2
        });
        assert_eq!(drawn, Some(picture("d")));
        // It was not wanted any more: another one tells.
        q.settle(&picture("d"), false);
        assert_eq!(q.pop(&mut |n| n - 1), Some(picture("e")));
        q.settle(&picture("e"), true);
        assert_eq!(all_of(&mut q), pictures(&["b", "c"]));
    }

    /// RUY-2196 (A38 points 1 and 2): the second failure in a row stops the run, and so does the
    /// eighth with answers in between.
    #[test]
    fn two_failures_in_a_row_or_eight_stop_the_run() {
        let many: Vec<Ask> = (10..40).map(|n| picture(&format!("{n}"))).collect();
        let mut q = Queue::default();
        q.put_all(many.clone());
        for left in [true, false] {
            let ask = q.pop(&mut |_| 0).unwrap();
            q.set_aside(&ask);
            assert_eq!(!q.is_empty(), left);
        }
        q.put_all(many);
        for failures in 1..=8 {
            let ask = q.pop(&mut |_| 0).unwrap();
            q.set_aside(&ask);
            assert_eq!(q.is_empty(), failures == 8, "{failures}");
            if let Some(ask) = q.pop(&mut |_| 0) {
                q.settle(&ask, true);
            }
        }
    }

    /// A group is told 1 s after its first picture and at least 5 s after the last group.
    #[test]
    fn news_wait_for_their_group() {
        let start = Time::ZERO;
        let mut news = News::default();
        assert_eq!(news.due(), None);
        news.add("a".into(), ArtRole::Cover, start);
        news.add("b".into(), ArtRole::Snap, start + SECOND / 2);
        assert_eq!(news.due(), Some(start + SECOND));
        news.add("a".into(), ArtRole::Snap, start + SECOND / 2);
        let told = ChangedIds {
            behind: vec!["b".into()],
            ..changed(&["a"])
        };
        assert_eq!(news.take(start + SECOND), told, "a once");
        assert_eq!(news.due(), None);
        news.add("c".into(), ArtRole::Title, start + 2 * SECOND);
        assert_eq!(news.due(), Some(start + 6 * SECOND));
        news.take(start + 6 * SECOND);
        news.add("d".into(), ArtRole::Cover, start + 60 * SECOND);
        assert_eq!(news.due(), Some(start + 61 * SECOND));
    }

    /// RUY-1442 criterion: 100 arrivals within 20 s are at most 6 groups, every id in one.
    #[test]
    fn a_hundred_arrivals_are_at_most_six_groups() {
        let start = Time::ZERO;
        let mut news = News::default();
        let mut groups = Vec::new();
        for n in 0..100 {
            let now = start + n * SECOND / 5;
            news.add(format!("{n}"), ArtRole::Cover, now);
            if news.due().is_some_and(|due| due <= now) {
                groups.push(news.take(now).changed);
            }
        }
        groups.push(news.take(start + 20 * SECOND).changed);
        assert!(groups.len() <= 6, "{} groups", groups.len());
        let ids: Vec<String> = (0..100).map(|n| format!("{n}")).collect();
        assert_eq!(groups.concat(), ids);
    }

    /// RUY-1442 criterion: 15 min, 30 min, up to 4 h; an answer begins again from 15 min.
    #[test]
    fn each_failed_try_doubles_the_wait_up_to_four_hours() {
        let mut now = Time::ZERO;
        let mut retry = Retry::default();
        assert!(!retry.take(now));
        for minutes in [15, 30, 60, 120, 240, 240] {
            retry.failed(now);
            // A wake that fails meanwhile neither moves the try nor doubles the next wait.
            retry.failed(now + MINUTE);
            assert_eq!(retry.due(), Some(now + minutes * MINUTE));
            assert!(!retry.take(now + (minutes - 1) * MINUTE));
            now += minutes * MINUTE;
            assert!(retry.take(now));
            assert_eq!(retry.due(), None);
        }
        retry.failed(now);
        retry.answered(now);
        assert_eq!(retry.due(), Some(now + 15 * MINUTE), "a wait that runs too");
        now += 15 * MINUTE;
        assert!(retry.take(now));
        retry.failed(now);
        assert_eq!(retry.due(), Some(now + 15 * MINUTE));
    }

    /// RUY-2196 (A38 point 6): the network's return makes a waiting try due and the waits begin
    /// again, at most once a minute; without one it does nothing.
    #[test]
    fn the_networks_return_makes_a_waiting_try_due() {
        let mut now = HOUR;
        let mut retry = Retry::default();
        retry.connected(now);
        assert_eq!(retry.due(), None, "none waits");
        for _ in 0..3 {
            retry.failed(now);
            assert!(retry.take(now + RETRY_MOST));
        }
        retry.failed(now);
        assert_eq!(retry.due(), Some(now + 120 * MINUTE));
        retry.connected(now);
        assert!(retry.take(now), "due at once");
        retry.failed(now);
        assert_eq!(retry.due(), Some(now + 15 * MINUTE), "and 15 min again");
        now += 59 * SECOND;
        retry.connected(now);
        assert!(!retry.take(now), "less than a minute later");
        now += SECOND;
        retry.connected(now);
        assert!(retry.take(now));
        retry.failed(now);
        retry.clear();
        retry.connected(now + HOUR);
        assert_eq!(retry.due(), None, "artwork off, or no room");
    }
}
