//! The service's identification thread ([`Worker`], ADR-056: one typed channel, `collection::Work`,
//! this one thread): the systems' passes (`ident.rs`) and, between them, the pictures of identified
//! entries (`covers.rs`), one at a time. Its channel and its clock are one trait, [`Inbox`], so
//! every wait is tested without waiting.
//!
//! **One picture between two reads of the channel**, so a pass or a new import's identification
//! never waits behind a run of pictures. First come the entries a pass just matched and an entry a
//! FixMatch gave another match (`Work::Art`), then every identified entry without art, wanted at
//! the start, when artwork is turned on and after DeleteArtwork (`Work::ArtAll`); each part by
//! title (`schedule::Queue`).
//!
//! **News.** What a pass matched is told at once. An arrived picture's entry is told 1 s after the
//! first one of its group, then at most every 5 s, and when the run ends or stops
//! (`schedule::News`; a download that is under way ends first).
//!
//! **Trying again** (`schedule::Retry`). When the server cannot be reached or wants no more
//! requests now, for a picture (which stops the run) or for a table, everything wanted is tried
//! again after 15 minutes, doubled up to 4 hours. What is wanted then is worked out from the index, the
//! folder and the misses, never from a saved queue. No try is due with artwork off
//! (`Work::ArtOff`) or after a run that stopped for room: that one waits for the next wake.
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
use crate::ident::{Asked, Identifier};
use crate::schedule::{News, Queue, Retry};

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
    queue: Queue,
    news: News,
    retry: Retry,
    /// When the last picture's request started.
    asked: Option<Instant>,
}

impl<D: DatSource + ArtSource, I: Inbox> Worker<D, I> {
    pub fn new(identifier: Identifier<D>, covers: Covers, inbox: I) -> Worker<D, I> {
        Worker {
            identifier,
            covers,
            inbox,
            queue: Queue::default(),
            news: News::default(),
            retry: Retry::default(),
            asked: None,
        }
    }

    /// Work until the inbox closes. Every waiting message is taken, then the systems named are
    /// passed, each once, in order, then one picture is fetched. What a pass matched goes to
    /// `announce` (`EntriesChanged` `changed`) at once, the arrived pictures' entries in groups.
    /// The state folder `state` is opened per pass.
    pub fn run(mut self, state: &Path, announce: impl Fn(&[String])) {
        while let Some(mut systems) = self.receive() {
            if self.retry.take(self.inbox.now()) {
                systems.extend(self.everything());
            } else if !systems.is_empty() && self.retry.due().is_none() {
                // The tries were ended: this wake asks for every table.
                systems.extend(self.identifier.take_later());
            }
            self.passes(state, systems, &announce);
            let now = self.inbox.now();
            if self.news.due().is_some_and(|due| due <= now) {
                self.tell(&announce);
            }
            if self.next_picture(now).is_some_and(|at| at <= now) {
                self.picture(&announce);
            }
        }
        self.end_run(&announce);
    }

    /// When the next picture may be asked, `now` when none was before; `None` when none is wanted.
    fn next_picture(&self, now: Instant) -> Option<Instant> {
        (!self.queue.is_empty()).then(|| self.asked.map_or(now, |asked| asked + REQUEST_PACE))
    }

    /// Take every waiting message, waiting for the first until there is something else to do: the
    /// systems to pass. `None` when the inbox is closed.
    fn receive(&mut self) -> Option<BTreeSet<String>> {
        let mut systems = BTreeSet::new();
        let now = self.inbox.now();
        let next = [self.next_picture(now), self.news.due(), self.retry.due()];
        let next = next.into_iter().flatten().min();
        let mut wait = next.map(|at| at.saturating_duration_since(now));
        loop {
            match self.inbox.next(wait) {
                Next::Work(Work::Systems(s)) => systems.extend(s),
                Next::Work(Work::Art(ids)) => self.queue.put_first(self.covers.listed(&ids)),
                Next::Work(Work::ArtAll) => {
                    self.retry.clear();
                    systems.extend(self.everything());
                }
                // The run stops with the next picture, which is not asked.
                Next::Work(Work::ArtOff) => self.retry.clear(),
                Next::Nothing => return Some(systems),
                Next::Closed => return None,
            }
            wait = Some(Duration::ZERO);
        }
    }

    /// Every picture wanted now joins the queue; the systems whose table is to be asked again.
    fn everything(&mut self) -> BTreeSet<String> {
        self.queue.put_all(self.covers.wanted());
        self.identifier.take_later()
    }

    fn passes(&mut self, state: &Path, systems: BTreeSet<String>, announce: &impl Fn(&[String])) {
        if !systems.is_empty() {
            self.identifier.source().close();
        }
        for system in systems {
            let changed = self.pass(state, &system);
            match self.identifier.take_asked() {
                Some(Asked::Answered) => self.retry.answered(self.inbox.now()),
                Some(Asked::Later) => self.retry.failed(self.inbox.now()),
                Some(Asked::Failed) | None => {}
            }
            if !changed.is_empty() {
                announce(&changed);
                self.queue.put_first(self.covers.listed(&changed));
            }
        }
    }

    /// Fetch one picture; the run ends when none is left and stops when it says so.
    fn picture(&mut self, announce: &impl Fn(&[String])) {
        let Some(id) = self.queue.pop() else {
            return;
        };
        let started = self.inbox.now();
        let cover = self.covers.fetch(&id, self.identifier.source());
        let now = self.inbox.now();
        if !matches!(cover, Cover::NotWanted | Cover::Off) {
            self.asked = Some(started);
        }
        match cover {
            Cover::Stored => {
                self.news.add(id, now);
                self.retry.answered(now);
            }
            Cover::Missed => self.retry.answered(now),
            Cover::NotWanted | Cover::Skipped => {}
            Cover::Later => {
                self.queue.clear();
                self.retry.failed(now);
            }
            Cover::Off | Cover::Full => {
                self.queue.clear();
                self.retry.clear();
            }
        }
        if self.queue.is_empty() {
            self.end_run(announce);
        }
    }

    /// No picture is wanted now: the connection is closed, what the run learned is on disk and
    /// what arrived is told.
    fn end_run(&mut self, announce: &impl Fn(&[String])) {
        self.identifier.source().close();
        self.covers.end_run();
        self.tell(announce);
    }

    /// Tell of the arrived pictures' entries, without one that was deleted since.
    fn tell(&mut self, announce: &impl Fn(&[String])) {
        let arrived = self.news.take(self.inbox.now());
        let there: Vec<String> = self
            .covers
            .listed(&arrived)
            .into_iter()
            .map(|w| w.id)
            .collect();
        if !there.is_empty() {
            announce(&there);
        }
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
    use crate::art::{tests::store_with, ART_QUOTA};
    use crate::covers::tests::identified;
    use crate::ident::tests::{FakeSource, Ident};
    use crate::index::Change;
    use ruya_romfetch_wire::reply::Refusal;
    use std::collections::VecDeque;
    use std::sync::{Arc, Mutex};

    /// An inbox whose time passes only when it is waited for, or when a fake takes time
    /// ([`Self::pass`]). It closes when nothing is left to wait for, or when a wait would pass the
    /// end of the service's time ([`Self::run_for`], else a minute).
    #[derive(Clone)]
    pub(crate) struct FakeTime(Arc<Mutex<State>>);

    struct State {
        now: Instant,
        /// How long the service runs.
        end: Instant,
        /// How much time passes with each reading of the clock.
        tick: Duration,
        /// What comes when, in order.
        work: VecDeque<(Instant, Work)>,
    }

    impl FakeTime {
        pub(crate) fn new() -> FakeTime {
            let now = Instant::now();
            FakeTime(Arc::new(Mutex::new(State {
                now,
                end: now + Duration::from_secs(60),
                tick: Duration::ZERO,
                work: VecDeque::new(),
            })))
        }

        /// The service runs for `time` from now on.
        pub(crate) fn run_for(&self, time: Duration) {
            let mut s = self.0.lock().unwrap();
            s.end = s.now + time;
        }

        /// From now on time passes between two readings, as a real clock's does.
        pub(crate) fn tick(&self, tick: Duration) {
            self.0.lock().unwrap().tick = tick;
        }

        /// Send `work` now.
        pub(crate) fn send(&self, work: Work) {
            self.send_after(Duration::ZERO, work);
        }

        pub(crate) fn send_after(&self, time: Duration, work: Work) {
            let mut s = self.0.lock().unwrap();
            let at = s.now + time;
            s.work.push_back((at, work));
            s.work.make_contiguous().sort_by_key(|(at, _)| *at);
        }

        pub(crate) fn pass(&self, time: Duration) {
            self.0.lock().unwrap().now += time;
        }
    }

    impl Inbox for FakeTime {
        fn now(&self) -> Instant {
            let mut s = self.0.lock().unwrap();
            let tick = s.tick;
            s.now += tick;
            s.now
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
                (_, Some(until)) if until <= s.end => {
                    s.now = until;
                    Next::Nothing
                }
                _ => Next::Closed,
            }
        }
    }

    /// When each picture of a run over `t`'s wanted ones was asked, from the first; request `n`
    /// takes `took(n)`.
    fn asked_at(t: &Ident, source: &mut FakeSource, took: fn(usize) -> Duration) -> Vec<Duration> {
        let at = Arc::new(Mutex::new(Vec::new()));
        let (time, times) = (t.time.clone(), Arc::clone(&at));
        source.during = Some(Box::new(move |_| {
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
        source.during = Some(Box::new(move |n| {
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

    /// A picture that may be asked now is asked in the same round, though the clock moved on since
    /// the round began (else it would be due a moment later for ever).
    #[test]
    fn a_picture_is_asked_on_a_clock_that_moves() {
        let mut t = Ident::new();
        let (_, source) = identified(&mut t, 2);
        t.time.tick(Duration::from_millis(1));
        t.run(&source, vec![Work::ArtAll]);
        assert_eq!(source.art_calls().len(), 2);
    }

    /// Over the service's own inbox, its channel and the real clock.
    #[test]
    fn the_real_channel_and_clock_ask_for_the_picture() {
        let mut t = Ident::new();
        let (ids, mut source) = identified(&mut t, 1);
        let (wake, wakes) = std::sync::mpsc::channel();
        wake.send(Work::ArtAll).unwrap();
        let wake = Mutex::new(Some(wake));
        source.during = Some(Box::new(move |_| drop(wake.lock().unwrap().take())));
        let source: &'static FakeSource = Box::leak(Box::new(source));
        let (told, tell) = std::sync::mpsc::channel();
        let worker = Worker::new(t.identifier(source), t.covers(), wakes);
        let state = t.w.state.path().to_path_buf();
        std::thread::spawn(move || worker.run(&state, |c| told.send(c.to_vec()).unwrap()));
        // The limit is a failure's only: a thread that never asks would run on.
        assert_eq!(tell.recv_timeout(Duration::from_secs(60)), Ok(ids));
    }

    const MINUTE: Duration = Duration::from_secs(60);

    /// How many minutes after its start the service sent each request, over `minutes`.
    fn asked_in(t: &Ident, source: &mut FakeSource, minutes: u32, work: Vec<Work>) -> Vec<u64> {
        let at = Arc::new(Mutex::new(Vec::new()));
        let (time, times) = (t.time.clone(), Arc::clone(&at));
        source.during = Some(Box::new(move |_| times.lock().unwrap().push(time.now())));
        let start = t.time.now();
        t.time.run_for(MINUTE * minutes);
        t.run(source, work);
        source.during = None;
        let at = at.lock().unwrap();
        at.iter()
            .map(|at| at.duration_since(start).as_secs() / 60)
            .collect()
    }

    /// RUY-1442 criterion: unreachable, then tried again after 15 min, 30 min, up to 4 h, with one
    /// request each; no picture wanted, no try.
    #[test]
    fn an_unreachable_server_is_tried_again_ever_later() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 3);
        source.art_error = Some(Refusal::Unreachable);
        let at = asked_in(&t, &mut source, 1000, vec![Work::ArtAll]);
        assert_eq!(at, [0, 15, 45, 105, 225, 465, 705, 945]);
        // It answers again: all three at the next try, then nothing more is asked.
        source.art_error = None;
        let at = asked_in(&t, &mut source, 1000, vec![Work::ArtAll]);
        assert_eq!(at, [0, 0, 0]);
    }

    /// RUY-1442 criterion: a success begins the waits again from 15 minutes: here a fixed entry's
    /// cover arrives while the next try is two hours away.
    #[test]
    fn a_success_resets_the_waits() {
        let mut t = Ident::new();
        let (ids, mut source) = identified(&mut t, 3);
        // The tries at 0, 15, 45 and 105 min fail (the next would be at 225), as all after the
        // fifth request do.
        source.unreachable = Some(Box::new(|n| n != 5));
        t.time
            .send_after(MINUTE * 110, Work::Art(vec![ids[2].clone()]));
        let at = asked_in(&t, &mut source, 200, vec![Work::ArtAll]);
        assert_eq!(at, [0, 15, 45, 105, 110, 125, 140, 170]);
    }

    /// RUY-1442 criterion: a table that failed as the server could not be reached is asked again
    /// at the next try, and its entries' covers follow; one that was refused is not.
    #[test]
    fn a_table_is_tried_again_too() {
        let mut t = Ident::new();
        let (_, mut source) = t.one_known_nes_entry();
        let nes = || Work::Systems(vec!["nes".into()]);
        source.dat_error = Some(Refusal::Unreachable);
        t.time.send_after(MINUTE, nes());
        let at = asked_in(&t, &mut source, 50, vec![nes()]);
        assert_eq!(at, [0, 15, 45], "the wake in between asks nothing");
        source.dat_error = Some(Refusal::BadDat);
        assert_eq!(asked_in(&t, &mut source, 1000, vec![nes()]), [0]);
        source.calls.lock().unwrap().clear();
        source.dat_error = Some(Refusal::TryLater);
        // Artwork turned on again meanwhile asks at once.
        t.time.send_after(MINUTE, Work::ArtAll);
        let at = asked_in(&t, &mut source, 10, vec![nes()]);
        assert_eq!(at, [0, 1]);
        // The tries were ended: the next wake asks.
        t.time.send_after(MINUTE, Work::ArtOff);
        t.time.send_after(MINUTE * 3, nes());
        let at = asked_in(&t, &mut source, 10, vec![nes()]);
        assert_eq!(at, [0, 3]);
        source.dat_error = None;
        source.calls.lock().unwrap().clear();
        t.run(&source, vec![nes()]);
        assert_eq!(source.calls(), ["dat nes", "art nes A (USA)"]);
    }

    /// RUY-1442 criterion: no try is due with artwork off or after "no room".
    #[test]
    fn no_try_with_artwork_off_or_without_room() {
        let mut t = Ident::new();
        let (ids, mut source) = identified(&mut t, 2);
        source.art_error = Some(Refusal::Timeout);
        t.time.send_after(MINUTE, Work::ArtOff);
        let at = asked_in(&t, &mut source, 1000, vec![Work::ArtAll]);
        assert_eq!(at, [0], "turned off before the first try");
        // The next request succeeds, and its picture has no room.
        source.art_error = None;
        source.calls.lock().unwrap().clear();
        source.unreachable = Some(Box::new(|n| n == 1));
        let none_free = Box::new(|| Ok(ruya_ids::ROM_RESERVE_BYTES));
        t.w.art = Arc::new(store_with(t.w.art_dir.path(), ART_QUOTA, none_free));
        t.w.art.load();
        t.time.send_after(MINUTE, Work::Art(vec![ids[1].clone()]));
        let at = asked_in(&t, &mut source, 1000, vec![Work::ArtAll]);
        assert_eq!(at, [0, 1], "no room: the next wake is waited for");
    }

    /// RUY-1442 criterion: the arrivals of a run are told in groups, every id once, the last ones
    /// at its end (100 of them in `schedule.rs`; each here is a file on disk).
    #[test]
    fn arrivals_are_told_in_groups() {
        let mut t = Ident::new();
        let (mut ids, source) = identified(&mut t, 16);
        let start = t.time.now();
        let told = t.run(&source, vec![Work::ArtAll]);
        let took = t.time.now().duration_since(start);
        assert_eq!(
            took,
            REQUEST_PACE * 15,
            "nothing waited for after the last one"
        );
        assert_eq!(told.len(), 2, "after 1 s and at the end");
        let mut all = told.concat();
        all.sort();
        ids.sort();
        assert_eq!(all, ids);
    }

    /// An entry deleted after its picture arrived is not told as changed.
    #[test]
    fn a_deleted_entry_is_not_told() {
        let mut t = Ident::new();
        let (ids, mut source) = identified(&mut t, 2);
        let (shared, state) = (Arc::clone(&t.shared), t.w.state.path().to_path_buf());
        let gone = ids[0].clone();
        source.during = Some(Box::new(move |n| {
            if n == 2 {
                let change = Change {
                    removed: vec![gone.clone()],
                    ..Change::default()
                };
                shared.write(change, &mut StateDir::open(&state).unwrap());
            }
        }));
        let told = t.run(&source, vec![Work::ArtAll]);
        assert_eq!(told, [vec![ids[1].clone()]]);
    }

    /// RUY-1442 criterion: an import during a run comes first, then the rest by title.
    #[test]
    fn an_import_during_a_run_comes_first() {
        let mut t = Ident::new();
        let (ids, mut source) = identified(&mut t, 4);
        let (time, last) = (t.time.clone(), ids[3].clone());
        source.during = Some(Box::new(move |n| {
            if n == 1 {
                time.send(Work::Art(vec![last.clone()]));
            }
        }));
        t.run(&source, vec![Work::ArtAll]);
        let asked: Vec<String> = source.art_calls();
        let games: Vec<&str> = asked.iter().map(|c| &c[8..14]).collect();
        assert_eq!(games, ["Game 0", "Game 3", "Game 1", "Game 2"]);
    }
}
