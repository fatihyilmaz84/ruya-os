//! What the identification thread (`worker.rs`) asks the server for and when, when it tells of the
//! arrived pictures and when it tries again (ADR-048 A35 points 6, 7 and 9, RUY-1442): three small
//! states that are given the time and never wait themselves.
//!
//! - [`Queue`]: the tables and pictures wanted, in their order.
//! - [`News`]: the arrived pictures' ids, told in groups, as each `EntriesChanged` makes its
//!   readers read the collection again.
//! - [`Retry`]: the next try by itself after the server could not be reached.
//!
//! **No request holds up the others for ever.** One that fails for now stops everything, as the
//! server may be down; but the server may also fail for that one alone. So the queue remembers
//! which requests stopped a run, and asks them after all others, the one that waited longest
//! first: however many there are, each try gets past those before it. That memory ends with the
//! service, and the waits grow, so a service that never runs for long could meet the same ones at
//! the front each time: therefore, whenever everything is queued, one request drawn at random goes
//! before the others.

use std::collections::{BTreeSet, HashMap};
use std::time::Duration;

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

/// An entry whose picture is wanted, ordered by its title as a list shows it.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Wanted {
    title: String,
    pub id: String,
    /// The picture: its system and match. Two entries may want the same.
    picture: (String, String),
}

impl From<&Entry> for Wanted {
    fn from(entry: &Entry) -> Wanted {
        Wanted {
            title: entry.title.to_lowercase(),
            id: entry.id.clone(),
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
type Subject = (String, Option<String>);

impl Ask {
    fn subject(&self) -> Subject {
        match self {
            Ask::Table(system) => (system.clone(), None),
            Ask::Picture(w) => (w.picture.0.clone(), Some(w.picture.1.clone())),
        }
    }
}

/// The requests wanted, in the order they are made: the tables, the pictures of entries just
/// identified or fixed, the other pictures, each by title; last those that stopped a run (module
/// docs). It is never saved: what is wanted is worked out from the index, the folder and the
/// misses. A picture that is not wanted any more when its turn comes is not asked
/// (`Cover::NotWanted`).
#[derive(Debug, Default)]
pub struct Queue {
    drawn: Option<Ask>,
    tables: BTreeSet<Ask>,
    first: BTreeSet<Ask>,
    rest: BTreeSet<Ask>,
    last: BTreeSet<(u64, Ask)>,
    /// The requests that stopped a run and got no answer since, by the number of that stop.
    stopped: HashMap<Subject, u64>,
    stops: u64,
}

impl Queue {
    /// These are wanted now too: tables, or pictures of entries just identified or fixed. While a
    /// try is due (`waiting`), one that stopped a run waits for it.
    pub fn put_new(&mut self, asks: impl IntoIterator<Item = Ask>, waiting: bool) {
        for ask in asks {
            match (self.stopped.get(&ask.subject()), &ask) {
                (Some(_), _) if waiting => {}
                (Some(stop), _) => drop(self.last.insert((*stop, ask))),
                (None, Ask::Table(_)) => drop(self.tables.insert(ask)),
                (None, Ask::Picture(_)) => drop(self.first.insert(ask)),
            }
        }
    }

    /// Everything wanted now. `draw(n)` is a number below `n`: which of them goes first.
    pub fn put_all(
        &mut self,
        asks: impl IntoIterator<Item = Ask>,
        draw: &mut dyn FnMut(usize) -> usize,
    ) {
        self.drawn = None;
        self.tables.clear();
        self.rest.clear();
        self.last.clear();
        for ask in asks {
            match (self.stopped.get(&ask.subject()), &ask) {
                (Some(stop), _) => drop(self.last.insert((*stop, ask))),
                (None, Ask::Table(_)) => drop(self.tables.insert(ask)),
                (None, Ask::Picture(_)) => drop(self.rest.insert(ask)),
            }
        }
        let all = self.tables.len() + self.rest.len();
        if all > 0 {
            self.drawn = self.tables.iter().chain(&self.rest).nth(draw(all)).cloned();
        }
        if let Some(drawn) = &self.drawn {
            self.tables.remove(drawn);
            self.rest.remove(drawn);
        }
    }

    pub fn is_empty(&self) -> bool {
        self.drawn.is_none()
            && self.last.is_empty()
            && [&self.tables, &self.first, &self.rest]
                .iter()
                .all(|part| part.is_empty())
    }

    pub fn pop(&mut self) -> Option<Ask> {
        self.drawn
            .take()
            .or_else(|| self.tables.pop_first())
            .or_else(|| self.first.pop_first())
            .or_else(|| self.rest.pop_first())
            .or_else(|| self.last.pop_first().map(|(_, ask)| ask))
    }

    /// `ask` stopped the run: nothing else is asked now, and it comes last from here on.
    pub fn stop(&mut self, ask: &Ask) {
        self.clear();
        self.stops += 1;
        self.stopped.insert(ask.subject(), self.stops);
    }

    /// `ask` did not stop the run, or is not wanted any more.
    pub fn settle(&mut self, ask: &Ask) {
        self.stopped.remove(&ask.subject());
    }

    /// Nothing is wanted now.
    pub fn clear(&mut self) {
        *self = Queue {
            stopped: std::mem::take(&mut self.stopped),
            stops: self.stops,
            ..Queue::default()
        };
    }
}

/// The arrived pictures not told of yet.
#[derive(Debug, Default)]
pub struct News {
    ids: Vec<String>,
    due: Option<Time>,
    told: Option<Time>,
}

impl News {
    /// The picture of `id` arrived.
    pub fn add(&mut self, id: String, now: Time) {
        self.ids.push(id);
        self.due.get_or_insert_with(|| {
            let after = now + NEWS_AFTER;
            self.told.map_or(after, |told| after.max(told + NEWS_EVERY))
        });
    }

    /// When the group is told; `None` when there is none.
    pub fn due(&self) -> Option<Time> {
        self.due
    }

    /// The group, told now (empty when there is none).
    pub fn take(&mut self, now: Time) -> Vec<String> {
        if self.due.take().is_some() {
            self.told = Some(now);
        }
        std::mem::take(&mut self.ids)
    }
}

/// The next try by itself. A wake may ask the server in between; its failure changes nothing
/// while a try is due.
#[derive(Debug)]
pub struct Retry {
    due: Option<Time>,
    wait: Duration,
}

impl Default for Retry {
    fn default() -> Retry {
        Retry {
            due: None,
            wait: RETRY_FIRST,
        }
    }
}

impl Retry {
    /// The server could not be reached, or wants no more requests now.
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
        *self = Retry::default();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SECOND: Duration = Duration::from_secs(1);
    const MINUTE: Duration = Duration::from_secs(60);

    fn picture(title: &str) -> Ask {
        Ask::Picture(Wanted {
            title: title.to_lowercase(),
            id: format!("id {title}"),
            picture: ("nes".into(), title.into()),
        })
    }

    fn pictures(titles: &[&str]) -> Vec<Ask> {
        titles.iter().map(|t| picture(t)).collect()
    }

    fn all_of(q: &mut Queue) -> Vec<Ask> {
        std::iter::from_fn(|| q.pop()).collect()
    }

    /// RUY-1442 criterion: the entries just identified come first, each part by title (whatever
    /// its case).
    #[test]
    fn the_first_ones_and_then_each_by_title() {
        let mut q = Queue::default();
        q.put_all(pictures(&["zelda", "Alpha", "beta"]), &mut |_| 0);
        assert_eq!(q.pop(), Some(picture("Alpha")));
        q.put_new(pictures(&["Yoshi", "contra"]), false);
        q.put_new([Ask::Table("nes".into())], false);
        let mut want = pictures(&["contra", "Yoshi", "beta", "zelda"]);
        want.insert(0, Ask::Table("nes".into()));
        assert_eq!(all_of(&mut q), want);
        assert!(q.is_empty());
    }

    /// RUY-1442 review: what stopped a run comes after all others, a table as well as a picture,
    /// the one that waited longest first; an answer ends that.
    #[test]
    fn what_stopped_a_run_comes_last() {
        let table = Ask::Table("nes".into());
        let everything = || {
            let mut all = pictures(&["a", "b", "c"]);
            all.push(Ask::Table("nes".into()));
            all
        };
        let mut q = Queue::default();
        q.put_all(everything(), &mut |_| 0);
        for ask in [&table, &picture("b"), &table, &picture("a")] {
            q.stop(ask);
            assert!(q.is_empty(), "nothing else is asked");
        }
        q.put_new([picture("b")], true);
        assert!(q.is_empty(), "it waits for the try that is due");
        q.put_all(everything(), &mut |_| 0);
        let want = [picture("c"), picture("b"), table.clone(), picture("a")];
        assert_eq!(all_of(&mut q), want);
        q.settle(&picture("b"));
        q.put_all(everything(), &mut |_| 0);
        assert_eq!(all_of(&mut q)[..2], pictures(&["b", "c"]));
    }

    /// One of them is drawn to go first, never one that stopped a run while there are others.
    #[test]
    fn one_request_is_drawn_to_go_first() {
        let mut q = Queue::default();
        q.stop(&picture("d"));
        q.put_all(pictures(&["a", "b", "c", "d"]), &mut |n| n - 1);
        assert_eq!(all_of(&mut q), pictures(&["c", "a", "b", "d"]));
        q.put_all(pictures(&["d"]), &mut |_| {
            unreachable!("nothing to draw from")
        });
        assert_eq!(all_of(&mut q), pictures(&["d"]));
    }

    /// A group is told 1 s after its first picture and at least 5 s after the last group.
    #[test]
    fn news_wait_for_their_group() {
        let start = Time::ZERO;
        let mut news = News::default();
        assert_eq!(news.due(), None);
        news.add("a".into(), start);
        news.add("b".into(), start + SECOND / 2);
        assert_eq!(news.due(), Some(start + SECOND));
        assert_eq!(news.take(start + SECOND), ["a", "b"]);
        assert_eq!(news.due(), None);
        news.add("c".into(), start + 2 * SECOND);
        assert_eq!(news.due(), Some(start + 6 * SECOND));
        news.take(start + 6 * SECOND);
        news.add("d".into(), start + 60 * SECOND);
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
            news.add(format!("{n}"), now);
            if news.due().is_some_and(|due| due <= now) {
                groups.push(news.take(now));
            }
        }
        groups.push(news.take(start + 20 * SECOND));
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
}
