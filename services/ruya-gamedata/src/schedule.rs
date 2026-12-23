//! When the identification thread (`worker.rs`) asks for which picture, tells of the arrived ones
//! and tries again (ADR-048 A35 points 6, 7 and 9, RUY-1442): three small states that are given
//! the time and never wait themselves.
//!
//! - [`Queue`]: the pictures wanted, those of entries just identified or fixed first, by title.
//! - [`News`]: the arrived pictures' ids, told in groups, as each `EntriesChanged` makes its
//!   readers read the collection again.
//! - [`Retry`]: the next try by itself after the server could not be reached.

use std::collections::BTreeSet;
use std::time::{Duration, Instant};

use crate::index::Entry;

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
}

impl From<&Entry> for Wanted {
    fn from(entry: &Entry) -> Wanted {
        Wanted {
            title: entry.title.to_lowercase(),
            id: entry.id.clone(),
        }
    }
}

/// The pictures wanted, in the order they are asked. It is never saved: what is wanted is worked
/// out from the index, the folder and the misses (`Covers::wanted`). One that is not wanted any
/// more when its turn comes is not asked (`Cover::NotWanted`).
#[derive(Debug, Default)]
pub struct Queue {
    first: BTreeSet<Wanted>,
    rest: BTreeSet<Wanted>,
}

impl Queue {
    /// These before all others (entries just identified or fixed).
    pub fn put_first(&mut self, wanted: Vec<Wanted>) {
        self.first.extend(wanted);
    }

    /// Every picture wanted now.
    pub fn put_all(&mut self, wanted: Vec<Wanted>) {
        self.rest = wanted.into_iter().collect();
    }

    pub fn is_empty(&self) -> bool {
        self.first.is_empty() && self.rest.is_empty()
    }

    pub fn pop(&mut self) -> Option<String> {
        let wanted = self.first.pop_first().or_else(|| self.rest.pop_first());
        wanted.map(|w| w.id)
    }

    pub fn clear(&mut self) {
        *self = Queue::default();
    }
}

/// The arrived pictures not told of yet.
#[derive(Debug, Default)]
pub struct News {
    ids: Vec<String>,
    due: Option<Instant>,
    told: Option<Instant>,
}

impl News {
    /// The picture of `id` arrived.
    pub fn add(&mut self, id: String, now: Instant) {
        self.ids.push(id);
        self.due.get_or_insert_with(|| {
            let after = now + NEWS_AFTER;
            self.told.map_or(after, |told| after.max(told + NEWS_EVERY))
        });
    }

    /// When the group is told; `None` when there is none.
    pub fn due(&self) -> Option<Instant> {
        self.due
    }

    /// The group, told now (empty when there is none).
    pub fn take(&mut self, now: Instant) -> Vec<String> {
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
    due: Option<Instant>,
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
    pub fn failed(&mut self, now: Instant) {
        if self.due.is_none() {
            self.due = Some(now + self.wait);
            self.wait = (self.wait * 2).min(RETRY_MOST);
        }
    }

    /// The server answered: the waits begin again from the first, one that runs included.
    pub fn answered(&mut self, now: Instant) {
        self.wait = RETRY_FIRST;
        self.due = self.due.map(|due| due.min(now + RETRY_FIRST));
    }

    /// When the next try is; `None` when none is wanted.
    pub fn due(&self) -> Option<Instant> {
        self.due
    }

    /// Whether the try is due, which then is under way.
    pub fn take(&mut self, now: Instant) -> bool {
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

    /// RUY-1442 criterion: the entries just identified come first, each part by title (whatever
    /// its case).
    #[test]
    fn the_first_ones_and_then_each_by_title() {
        let wanted = |titles: &[&str]| -> Vec<Wanted> {
            let one = |t: &&str| Wanted {
                title: t.to_lowercase(),
                id: format!("id {t}"),
            };
            titles.iter().map(one).collect()
        };
        let mut q = Queue::default();
        q.put_all(wanted(&["zelda", "Alpha", "beta"]));
        assert_eq!(q.pop().unwrap(), "id Alpha");
        q.put_first(wanted(&["Yoshi", "contra"]));
        let order: Vec<String> = std::iter::from_fn(|| q.pop()).collect();
        assert_eq!(order, ["id contra", "id Yoshi", "id beta", "id zelda"]);
        assert!(q.is_empty());
    }

    /// A group is told 1 s after its first picture and at least 5 s after the last group.
    #[test]
    fn news_wait_for_their_group() {
        let start = Instant::now();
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
        let start = Instant::now();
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
        let mut now = Instant::now();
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
