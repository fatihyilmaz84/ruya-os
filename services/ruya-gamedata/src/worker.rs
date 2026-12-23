//! The service's identification thread ([`Worker`], ADR-056: one typed channel, `collection::Work`,
//! this one thread): the systems' passes (`ident.rs`) and, between them, the pictures of identified
//! entries (`covers.rs`), one at a time. Its channel and its clock are one trait, [`Inbox`], so
//! every wait is tested without waiting.
//!
//! **One picture between two reads of the channel**, so a pass or a new import's identification
//! never waits behind a run of pictures. Wanted are the entries a pass just matched, every
//! identified entry without art at the start, when artwork is turned on and after DeleteArtwork
//! (`Work::ArtAll`), and an entry a FixMatch gave another match (`Work::Art`).
//!
//! **Politeness** (ADR-048 A35 points 2 and 4): the pictures share the helper's one connection,
//! their requests start at least [`REQUEST_PACE`] apart, and the connection is closed before a pass
//! and as soon as no picture is wanted or the run stops.

use std::collections::BTreeSet;
use std::path::Path;
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use crate::collection::Work;
use crate::covers::{Cover, Covers};
use crate::fetch::{ArtSource, DatSource};
use crate::fsio::StateDir;
use crate::ident::Identifier;

/// The least time between the starts of two pictures' requests.
pub const REQUEST_PACE: Duration = Duration::from_millis(200);

/// What [`Inbox::next`] gave.
#[derive(Debug, PartialEq, Eq)]
pub enum Next {
    Work(Work),
    /// The time passed without any.
    Nothing,
    /// No work ever comes again.
    Closed,
}

/// The thread's work and its clock.
pub trait Inbox {
    fn now(&self) -> Instant;
    /// The next message, waited for at most `within` (`None`: until one comes).
    fn next(&mut self, within: Option<Duration>) -> Next;
}

/// The service's: the channel `Shared::on_wake` sends to, and the monotonic clock.
impl Inbox for Receiver<Work> {
    fn now(&self) -> Instant {
        Instant::now()
    }

    fn next(&mut self, within: Option<Duration>) -> Next {
        match within {
            None => self.recv().map_or(Next::Closed, Next::Work),
            Some(within) => match self.recv_timeout(within) {
                Ok(work) => Next::Work(work),
                Err(RecvTimeoutError::Timeout) => Next::Nothing,
                Err(RecvTimeoutError::Disconnected) => Next::Closed,
            },
        }
    }
}

/// The thread's work (module docs).
pub struct Worker<D: DatSource + ArtSource, I: Inbox> {
    identifier: Identifier<D>,
    covers: Covers,
    inbox: I,
    /// The entries whose picture is wanted.
    pending: BTreeSet<String>,
    /// When the last picture's request started.
    asked: Option<Instant>,
}

impl<D: DatSource + ArtSource, I: Inbox> Worker<D, I> {
    pub fn new(identifier: Identifier<D>, covers: Covers, inbox: I) -> Worker<D, I> {
        Worker {
            identifier,
            covers,
            inbox,
            pending: BTreeSet::new(),
            asked: None,
        }
    }

    /// Work until the inbox closes. Every waiting message is taken, then the systems named are
    /// passed, each once, in order, then one picture is fetched. What a pass matched and each
    /// stored picture's entry go to `announce` (`EntriesChanged` `changed`). The state folder
    /// `state` is opened per pass.
    pub fn run(mut self, state: &Path, announce: impl Fn(&[String])) {
        loop {
            let Some(systems) = self.receive() else {
                return self.end_run();
            };
            if !systems.is_empty() {
                self.identifier.source().close();
            }
            for system in systems {
                let changed = self.pass(state, &system);
                if !changed.is_empty() {
                    announce(&changed);
                    self.pending.extend(changed);
                }
            }
            if self.until_next_picture().is_some_and(|wait| wait.is_zero()) {
                self.picture(&announce);
            }
        }
    }

    /// How long until the next picture may be asked; `None` when none is wanted.
    fn until_next_picture(&self) -> Option<Duration> {
        let since = |asked| self.inbox.now().duration_since(asked);
        (!self.pending.is_empty()).then(|| {
            self.asked
                .map_or(Duration::ZERO, |at| REQUEST_PACE.saturating_sub(since(at)))
        })
    }

    /// Take every waiting message, waiting for the first until there is something else to do: the
    /// systems to pass. `None` when the inbox is closed.
    fn receive(&mut self) -> Option<BTreeSet<String>> {
        let mut systems = BTreeSet::new();
        let mut wait = self.until_next_picture();
        loop {
            match self.inbox.next(wait) {
                Next::Work(Work::Systems(s)) => systems.extend(s),
                Next::Work(Work::Art(ids)) => self.pending.extend(ids),
                Next::Work(Work::ArtAll) => self.pending.extend(self.covers.wanted()),
                Next::Nothing => return Some(systems),
                Next::Closed => return None,
            }
            wait = Some(Duration::ZERO);
        }
    }

    /// Fetch one picture; the run ends when none is left and stops when it says so.
    fn picture(&mut self, announce: &impl Fn(&[String])) {
        let Some(id) = self.pending.pop_first() else {
            return;
        };
        let started = self.inbox.now();
        let cover = self.covers.fetch(&id, self.identifier.source());
        if cover != Cover::NotWanted {
            self.asked = Some(started);
        }
        match cover {
            Cover::Stored => announce(std::slice::from_ref(&id)),
            Cover::Stop => self.pending.clear(),
            Cover::NotWanted | Cover::Skipped | Cover::Missed => {}
        }
        if self.pending.is_empty() {
            self.end_run();
        }
    }

    /// No picture is wanted now: the connection is closed and what the run learned is on disk.
    fn end_run(&mut self) {
        self.identifier.source().close();
        self.covers.end_run();
    }

    /// Pass `system` with the state folder `state` opened for it (logged when it does not open).
    fn pass(&mut self, state: &Path, system: &str) -> Vec<String> {
        match StateDir::open(state) {
            Ok(mut store) => self.identifier.pass(system, &mut store),
            Err(e) => {
                eprintln!(
                    "ruya-gamedata: identification: {system}: the state folder does not open: {e}"
                );
                Vec::new()
            }
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::covers::tests::identified;
    use crate::ident::tests::{FakeSource, Ident};
    use ruya_romfetch_wire::reply::Refusal;
    use std::collections::VecDeque;
    use std::sync::{Arc, Mutex};

    /// An inbox whose time passes only when it is waited for, or when a fake takes time
    /// ([`Self::pass`]). It closes when nothing is left to wait for.
    #[derive(Clone)]
    pub(crate) struct FakeTime(Arc<Mutex<State>>);

    struct State {
        now: Instant,
        /// What comes when, in order.
        work: VecDeque<(Instant, Work)>,
    }

    impl FakeTime {
        pub(crate) fn new() -> FakeTime {
            FakeTime(Arc::new(Mutex::new(State {
                now: Instant::now(),
                work: VecDeque::new(),
            })))
        }

        /// Send `work` now.
        pub(crate) fn send(&self, work: Work) {
            let mut s = self.0.lock().unwrap();
            let now = s.now;
            s.work.push_back((now, work));
            s.work.make_contiguous().sort_by_key(|(at, _)| *at);
        }

        pub(crate) fn pass(&self, time: Duration) {
            self.0.lock().unwrap().now += time;
        }
    }

    impl Inbox for FakeTime {
        fn now(&self) -> Instant {
            self.0.lock().unwrap().now
        }

        fn next(&mut self, within: Option<Duration>) -> Next {
            let mut s = self.0.lock().unwrap();
            let until = within.map(|w| s.now + w);
            match (s.work.front().map(|(at, _)| *at), until) {
                (Some(at), until) if until.is_none_or(|until| at <= until) => {
                    s.now = s.now.max(at);
                    let (_, work) = s.work.pop_front().unwrap();
                    Next::Work(work)
                }
                (_, Some(until)) => {
                    s.now = until;
                    Next::Nothing
                }
                (_, None) => Next::Closed,
            }
        }
    }

    /// When each picture of a run over `t`'s wanted ones was asked, from the first; request `n`
    /// takes `took(n)`.
    fn asked_at(t: &Ident, source: &mut FakeSource, took: fn(usize) -> Duration) -> Vec<Duration> {
        let at = Arc::new(Mutex::new(Vec::new()));
        let (time, times) = (t.time.clone(), Arc::clone(&at));
        source.during_art = Some(Box::new(move |_| {
            let mut times = times.lock().unwrap();
            times.push(time.now());
            time.pass(took(times.len()));
        }));
        t.run(source, vec![Work::ArtAll]);
        let at = at.lock().unwrap();
        at.iter().map(|t| t.duration_since(at[0])).collect()
    }

    /// RUY-1442 (A35 point 4): two requests start at least 200 ms apart, and one that took longer
    /// is followed at once.
    #[test]
    fn requests_start_a_pace_apart() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 4);
        let took = |n| Duration::from_millis(if n == 2 { 900 } else { 50 });
        let at = asked_at(&t, &mut source, took);
        assert_eq!(at, [0, 200, 1100, 1300].map(Duration::from_millis));
    }

    /// RUY-1442 (A35 point 2): the pictures' connection is closed once none is wanted, before a
    /// table is asked, and when the run stops.
    #[test]
    fn the_connection_is_closed_when_no_picture_follows() {
        let verbs = |source: &FakeSource| -> Vec<String> {
            let calls = source.all_calls();
            let verb = |c: &String| c.split(' ').next().unwrap().to_owned();
            calls.iter().map(verb).collect()
        };
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 3);
        let time = t.time.clone();
        source.during_art = Some(Box::new(move |n| {
            if n == 1 {
                time.send(Work::Systems(vec!["psx".into()]));
            }
        }));
        t.run(&source, vec![Work::ArtAll]);
        let seen = verbs(&source);
        assert_eq!(
            seen[..3],
            ["art", "close", "art"],
            "psx has no entry: no dat"
        );
        assert_eq!(seen[3..5], ["art", "close"]);

        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 3);
        source.art_error = Some(Refusal::Unreachable);
        t.run(&source, vec![Work::ArtAll]);
        assert_eq!(verbs(&source)[..2], ["art", "close"]);
    }
}
