//! The service's identification thread ([`Worker`], ADR-056: one typed channel, `collection::Work`,
//! this one thread): the systems' passes (`ident.rs`) and, between them, the pictures of identified
//! entries (`covers.rs`), one at a time. Its channel and its clock are one trait, [`Inbox`], so
//! every wait is tested without waiting.
//!
//! **One request between two reads of the channel**, a table or a picture, so a new import never
//! waits behind a run of pictures. A pass that needs no table from the server runs at once. The
//! order is `schedule::Queue`'s: tables, the covers of entries a pass just matched or a FixMatch
//! gave another match (`Work::Art`), then those of every identified entry without one, wanted at
//! the start, when artwork is turned on and after DeleteArtwork (`Work::ArtAll`), by title; after
//! them the pictures behind the same entries (ADR-048 A40), an entry's title picture when its snap
//! turned out not to exist.
//!
//! **News.** What a pass matched is told at once. An arrived picture's entry is told 1 s after the
//! first one of its group, then at most every 5 s, and when the run ends or stops
//! (`schedule::News`; a request or a pass that is under way ends first).
//!
//! **Trying again** (ADR-048 A38, `schedule.rs`). A request the server does not answer now, for a
//! picture or a table, is set aside, and one drawn at random tells whether the run goes on or
//! stops; a failure of the helper's socket stops it at once. When a run that set anything aside is
//! over, everything wanted is tried again after 15 minutes, doubled up to 4 hours while the tries
//! get no answer, the time the console sleeps included ([`NAP`]), or at once when the console is
//! connected again (`Work::Connected`). What is wanted then is worked out from the index, the
//! folder and the misses, never from a saved queue. No try is due with artwork off
//! (`Work::ArtOff`) or after a run that stopped for room: that one waits for the next wake. A snap or
//! title picture refused at their own quota only takes these out of the run (A40 point 3).
//!
//! **Politeness** (ADR-048 A35 points 2 and 4): the pictures share the helper's one connection, two
//! requests start at least [`REQUEST_PACE`] apart, and the connection is closed before a pass and
//! as soon as nothing is wanted or the run stops.

use std::collections::BTreeSet;
use std::path::Path;
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::Duration;

use ruya_ids::ArtRole;

use crate::changes::ChangedIds;
use crate::collection::Work;
use crate::covers::{Cover, Covers};
use crate::fetch::{ArtSource, DatSource, Later};
use crate::fsio::StateDir;
use crate::ident::{Asked, Identifier};
use crate::schedule::{Ask, News, Queue, Retry, Time, Wanted};

/// The least time between the starts of two requests.
pub const REQUEST_PACE: Duration = Duration::from_millis(200);
/// The longest the thread waits before it reads the clock again. A wait on the channel stands still
/// while the console sleeps and the clock does not, so a try that fell due in the meantime is made
/// at most this long after the console woke up.
pub const NAP: Duration = Duration::from_secs(60);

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
    fn now(&self) -> Time;
    /// The next message, waited for at most `within` (`None`: until one comes).
    fn next(&mut self, within: Option<Duration>) -> Next;
}

/// The service's: the channel `Shared::on_wake` sends to, and the time since the console started.
impl Inbox for Receiver<Work> {
    #[cfg(target_os = "linux")]
    fn now(&self) -> Time {
        use rustix::time::{clock_gettime, ClockId};
        // Unlike `Instant` this clock counts the time the console slept. It never fails and is
        // never negative.
        Time::try_from(clock_gettime(ClockId::Boottime)).unwrap_or_default()
    }

    #[cfg(not(target_os = "linux"))]
    fn now(&self) -> Time {
        use std::{sync::LazyLock, time::Instant};
        static START: LazyLock<Instant> = LazyLock::new(Instant::now);
        START.elapsed()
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

/// A number below the one given (never 0), at random; a fake in tests.
pub type Draw = Box<dyn FnMut(usize) -> usize + Send>;

/// The service's [`Draw`] (0 when there are no random bytes).
fn draw(below: usize) -> usize {
    let bytes = crate::fsio::random_bytes::<4>().unwrap_or_default();
    u32::from_le_bytes(bytes) as usize % below
}

/// What a request got.
enum Got {
    /// An answer of the server: the table, a picture, or that there is none.
    Answer,
    /// Nothing usable, or no request was needed any more.
    Nothing { asked: bool },
    /// No answer now.
    Later(Later),
    /// Nothing may be asked until the next wake: artwork is off, or there is no room.
    Ended,
}

/// The thread's work (module docs).
pub struct Worker<D: DatSource + ArtSource, I: Inbox> {
    identifier: Identifier<D>,
    covers: Covers,
    inbox: I,
    draw: Draw,
    queue: Queue,
    news: News,
    retry: Retry,
    /// When the last request started.
    asked: Option<Time>,
}

impl<D: DatSource + ArtSource, I: Inbox> Worker<D, I> {
    pub fn new(identifier: Identifier<D>, covers: Covers, inbox: I) -> Worker<D, I> {
        Worker {
            identifier,
            covers,
            inbox,
            draw: Box::new(draw),
            queue: Queue::default(),
            news: News::default(),
            retry: Retry::default(),
            asked: None,
        }
    }

    /// This worker with another draw (tests).
    pub fn with_draw(mut self, draw: Draw) -> Worker<D, I> {
        self.draw = draw;
        self
    }

    /// Work until the inbox closes. Every waiting message is taken, then the systems that need no
    /// table from the server are passed, each once, in order, then one request is made. What a pass
    /// matched goes to `announce` (`EntriesChanged` `changed`) at once, the arrived pictures'
    /// entries in groups. The state folder `state` is opened per pass.
    pub fn run(mut self, state: &Path, announce: impl Fn(ChangedIds)) {
        while let Some(systems) = self.receive() {
            if self.retry.take(self.inbox.now()) {
                self.everything();
            }
            for system in systems {
                // A pass may wait for an import to end.
                self.tell_due(&announce);
                let started = self.inbox.now();
                let got = self.pass(state, &system, &announce);
                // It asked after all when an entry came in since `receive`.
                self.settle(&Ask::Table(system), started, got, &announce);
            }
            self.tell_due(&announce);
            let now = self.inbox.now();
            if self.next_request(now).is_some_and(|at| at <= now) {
                self.request(state, &announce);
            }
        }
        self.end_run(&announce);
    }

    /// When the next request may be made, `now` when none was before; `None` when none is wanted.
    fn next_request(&self, now: Time) -> Option<Time> {
        (!self.queue.is_empty()).then(|| self.asked.map_or(now, |asked| asked + REQUEST_PACE))
    }

    /// Take every waiting message, waiting for the first until there is something else to do: the
    /// systems to pass now, as no table is to be asked for them. `None` when the inbox is closed.
    fn receive(&mut self) -> Option<BTreeSet<String>> {
        let mut systems = BTreeSet::new();
        let now = self.inbox.now();
        let next = [self.next_request(now), self.news.due(), self.retry.due()];
        let next = next.into_iter().flatten().min();
        let mut wait = next.map(|at| at.saturating_sub(now).min(NAP));
        loop {
            match self.inbox.next(wait) {
                Next::Work(Work::Systems(s)) => {
                    let mut wanted = self.identifier.wanted();
                    systems.extend(s.iter().filter(|s| !wanted.contains(s)).cloned());
                    if self.retry.due().is_some() {
                        wanted.retain(|w| s.contains(w));
                    }
                    // Else no try is due, which would ask for the tables that failed: this wake does.
                    self.wanted_now(wanted.into_iter().map(Ask::Table));
                }
                Next::Work(Work::Art(ids)) => self.pictures_now(&ids),
                Next::Work(Work::ArtAll) => {
                    self.retry.clear();
                    self.everything();
                }
                // The run stops with the next request, which is not made.
                Next::Work(Work::ArtOff) => self.no_try(),
                Next::Work(Work::Connected) => {
                    let now = self.inbox.now();
                    // What this run set aside failed before the console was connected.
                    if self.queue.has_set_aside() {
                        self.retry.failed(now);
                    }
                    self.retry.connected(now);
                }
                Next::Nothing => return Some(systems),
                Next::Closed => return None,
            }
            wait = Some(Duration::ZERO);
        }
    }

    /// Everything wanted now is the queue.
    fn everything(&mut self) {
        let tables = self.identifier.wanted().into_iter().map(Ask::Table);
        let pictures = self.covers.wanted().into_iter().map(Ask::Picture);
        self.queue.put_all(tables.chain(pictures));
    }

    /// Nothing is tried again by itself, what this run set aside included.
    fn no_try(&mut self) {
        self.queue.end_run();
        self.retry.clear();
    }

    /// A wake's or a pass's own requests join the queue.
    fn wanted_now(&mut self, asks: impl IntoIterator<Item = Ask>) {
        self.queue.put_new(asks, self.retry.due().is_some());
    }

    fn pictures_now(&mut self, ids: &[String]) {
        let pictures = self.covers.listed(ids);
        self.wanted_now(pictures.into_iter().map(Ask::Picture));
    }

    /// Make one request; the run is over when none is left.
    fn request(&mut self, state: &Path, announce: &impl Fn(ChangedIds)) {
        let Some(ask) = self.queue.pop(&mut self.draw) else {
            return;
        };
        let started = self.inbox.now();
        let got = match &ask {
            Ask::Table(system) => self.pass(state, system, announce),
            Ask::Picture(wanted) => self.picture(wanted),
        };
        self.settle(&ask, started, got, announce);
    }

    /// What `ask`, begun at `started`, got decides what is asked next, and when.
    fn settle(&mut self, ask: &Ask, started: Time, got: Got, announce: &impl Fn(ChangedIds)) {
        let now = self.inbox.now();
        if !matches!(got, Got::Nothing { asked: false }) {
            self.asked = Some(started);
        }
        match got {
            Got::Answer => {
                self.queue.settle(ask, true);
                self.retry.answered(now);
            }
            Got::Nothing { asked } => self.queue.settle(ask, asked),
            Got::Later(who) => {
                self.queue.set_aside(ask);
                if who == Later::Helper {
                    self.queue.clear();
                }
            }
            Got::Ended => {
                self.queue.clear();
                self.no_try();
            }
        }
        if self.queue.is_empty() {
            self.end_run(announce);
        }
    }

    fn picture(&mut self, wanted: &Wanted) -> Got {
        let source = self.identifier.source();
        let got = self.covers.fetch(&wanted.id, wanted.role, source);
        // The snap does not exist, as this request or another entry's told.
        if wanted.role == ArtRole::Snap && matches!(got, Cover::Missed | Cover::NotWanted) {
            let mut now = self.covers.listed(std::slice::from_ref(&wanted.id));
            now.retain(|w| w.role == ArtRole::Title);
            self.wanted_now(now.into_iter().map(Ask::Picture));
        }
        match got {
            Cover::Stored => {
                self.news
                    .add(wanted.id.clone(), wanted.role, self.inbox.now());
                Got::Answer
            }
            Cover::Missed => Got::Answer,
            Cover::Skipped => Got::Nothing { asked: true },
            Cover::NotWanted => Got::Nothing { asked: false },
            Cover::Later(who) => Got::Later(who),
            Cover::FullBehind => {
                self.queue.drop_behind();
                Got::Answer
            }
            Cover::Off | Cover::Full => Got::Ended,
        }
    }

    /// Pass `system` with the state folder `state` opened for it (logged when it does not open);
    /// what the request for its table got, if one was made.
    fn pass(&mut self, state: &Path, system: &str, announce: &impl Fn(ChangedIds)) -> Got {
        self.identifier.source().close();
        let mut store = match StateDir::open(state) {
            Ok(store) => store,
            Err(e) => {
                eprintln!(
                    "ruya-gamedata: identification: {system}: the state folder does not open: {e}"
                );
                return Got::Nothing { asked: false };
            }
        };
        let changed = self.identifier.pass(system, &mut store);
        if !changed.is_empty() {
            self.pictures_now(&changed);
            announce(ChangedIds {
                changed,
                ..ChangedIds::default()
            });
        }
        match self.identifier.take_asked() {
            Some(Asked::Answered) => Got::Answer,
            Some(Asked::Later(who)) => Got::Later(who),
            Some(Asked::Failed) => Got::Nothing { asked: true },
            None => Got::Nothing { asked: false },
        }
    }

    /// Nothing is wanted now: a try is due when the run set anything aside, the connection is
    /// closed, what the run learned is on disk and what arrived is told.
    fn end_run(&mut self, announce: &impl Fn(ChangedIds)) {
        if self.queue.has_set_aside() {
            self.retry.failed(self.inbox.now());
        }
        self.queue.end_run();
        self.identifier.source().close();
        self.covers.end_run();
        self.tell(announce);
    }

    fn tell_due(&mut self, announce: &impl Fn(ChangedIds)) {
        let now = self.inbox.now();
        if self.news.due().is_some_and(|due| due <= now) {
            self.tell(announce);
        }
    }

    /// Tell of the arrived pictures' entries, without one that was deleted since.
    fn tell(&mut self, announce: &impl Fn(ChangedIds)) {
        let arrived = self.news.take(self.inbox.now());
        let there = self.covers.there(arrived);
        if !there.is_empty() {
            announce(there);
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::art::{tests::store_with, ART_QUOTA};
    use crate::covers::tests::{identified, with_snaps};
    use crate::fetch::tests::webp;
    use crate::ident::tests::{encode, row, FakeSource, Ident};
    use crate::index::Change;
    use crate::testsupport::changed;
    use ruya_romfetch_wire::reply::Refusal;
    use std::collections::VecDeque;
    use std::sync::{Arc, Mutex};

    /// An inbox whose time passes only when it is waited for, or when a fake takes time
    /// ([`Self::pass`]). It closes when nothing is left to wait for, or when a wait would pass the
    /// end of the service's time ([`Self::run_for`], else a minute from each start).
    #[derive(Clone)]
    pub(crate) struct FakeTime(Arc<Mutex<State>>);

    struct State {
        now: Time,
        /// How long the service runs after each start, and when this run ends.
        runs: Duration,
        end: Time,
        /// How much time passes with each reading of the clock.
        tick: Duration,
        /// When the console falls asleep, and for how long.
        sleep: Option<(Time, Duration)>,
        /// What comes when, in order.
        work: VecDeque<(Time, Work)>,
    }

    impl FakeTime {
        pub(crate) fn new() -> FakeTime {
            let now = Time::ZERO;
            FakeTime(Arc::new(Mutex::new(State {
                now,
                runs: MINUTE,
                end: now,
                tick: Duration::ZERO,
                sleep: None,
                work: VecDeque::new(),
            })))
        }

        /// The service runs for `time` after each start from now on.
        pub(crate) fn run_for(&self, time: Duration) {
            self.0.lock().unwrap().runs = time;
        }

        /// The service starts.
        pub(crate) fn start(&self) {
            let mut s = self.0.lock().unwrap();
            s.end = s.now + s.runs;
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

        /// The console falls asleep `after` from now, for `time`.
        pub(crate) fn sleep_after(&self, after: Duration, time: Duration) {
            let mut s = self.0.lock().unwrap();
            s.sleep = Some((s.now + after, time));
        }

        pub(crate) fn pass(&self, time: Duration) {
            self.0.lock().unwrap().now += time;
        }
    }

    impl Inbox for FakeTime {
        fn now(&self) -> Time {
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
                    // The wait stood still meanwhile, the clock did not.
                    if let Some((_, slept)) = s.sleep.take_if(|(at, _)| *at <= until) {
                        s.now += slept;
                    }
                    Next::Nothing
                }
                _ => Next::Closed,
            }
        }
    }

    /// The service's own draw: always below the number given, and not always the same.
    #[test]
    fn the_real_draw_is_below_its_number_and_varies() {
        for below in 1..=60 {
            assert!((0..50).all(|_| draw(below) < below), "{below}");
        }
        let drawn: BTreeSet<usize> = (0..200).map(|_| draw(60)).collect();
        assert!(drawn.len() > 1, "{drawn:?}");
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
        at.iter().map(|t| t.saturating_sub(at[0])).collect()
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
        assert_eq!(verbs(&source)[..3], ["art", "art", "close"]);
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
        std::thread::spawn(move || worker.run(&state, |c| told.send(c).unwrap()));
        // The limit is a failure's only: a thread that never asks would run on.
        assert_eq!(
            tell.recv_timeout(Duration::from_secs(60)),
            Ok(changed(&ids))
        );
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
            .map(|at| at.saturating_sub(start).as_secs() / 60)
            .collect()
    }

    /// RUY-1442 and RUY-2196 criterion: unreachable, then tried again after 15 min, 30 min, up to
    /// 4 h, with two requests each; no picture wanted, no try.
    #[test]
    fn an_unreachable_server_is_tried_again_ever_later() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 3);
        source.art_error = Some(Refusal::Unreachable);
        let at = asked_in(&t, &mut source, 1000, vec![Work::ArtAll]);
        let tries = [0, 15, 45, 105, 225, 465, 705, 945];
        assert_eq!(at, tries.map(|at| [at; 2]).concat());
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
        let (ids, mut source) = identified(&mut t, 9);
        // The tries at 0, 15, 45 and 105 min fail (the next would be at 225), as all after the
        // ninth request do. The fixed entry's is none of those eight.
        source.unreachable = Some(Box::new(|n| n != 9));
        t.time
            .send_after(MINUTE * 110, Work::Art(vec![ids[8].clone()]));
        let at = asked_in(&t, &mut source, 200, vec![Work::ArtAll]);
        let tries = |at: &[u64]| at.iter().flat_map(|at| [*at; 2]).collect::<Vec<_>>();
        assert_eq!(at[..8], tries(&[0, 15, 45, 105]));
        assert_eq!(at[8], 110);
        assert_eq!(at[9..], tries(&[125, 140, 170]));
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
        // The tries were ended: the next wake asks, whatever it names.
        t.time.send_after(MINUTE, Work::ArtOff);
        let psx = Work::Systems(vec!["psx".into()]);
        t.time.send_after(MINUTE * 3, psx);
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
        assert_eq!(at, [0, 0], "turned off before the first try");
        // The next request succeeds, and its picture has no room.
        source.art_error = None;
        source.calls.lock().unwrap().clear();
        source.unreachable = Some(Box::new(|n| n == 1));
        let none_free = Box::new(|| Ok(ruya_ids::ROM_RESERVE_BYTES));
        t.w.art = Arc::new(store_with(t.w.art_dir.path(), ART_QUOTA, none_free));
        t.w.art.load();
        t.time.send_after(MINUTE, Work::Art(vec![ids[1].clone()]));
        let at = asked_in(&t, &mut source, 1000, vec![Work::ArtAll]);
        let why = "no room: the next wake is waited for, though the first was set aside";
        assert_eq!(at, [0, 0, 1], "{why}");
    }

    /// RUY-1442 criterion: the arrivals of a run are told in groups, every id once, the last ones
    /// at its end (100 of them in `schedule.rs`; each here is a file on disk).
    #[test]
    fn arrivals_are_told_in_groups() {
        let mut t = Ident::new();
        let (mut ids, source) = identified(&mut t, 16);
        let start = t.time.now();
        let told = t.run(&source, vec![Work::ArtAll]);
        let took = t.time.now().saturating_sub(start);
        assert_eq!(
            took,
            REQUEST_PACE * 15,
            "nothing waited for after the last one"
        );
        assert_eq!(told.len(), 2, "after 1 s and at the end");
        let mut all: Vec<String> = told.into_iter().flat_map(|c| c.changed).collect();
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
        assert_eq!(told, [changed(&ids[1..])]);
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

    const HOUR: Duration = Duration::from_secs(60 * 60);
    const DAY: Duration = Duration::from_secs(24 * 60 * 60);

    /// The request for "Game `n`"'s picture.
    fn game(n: usize) -> String {
        format!("art nes Game {n} (USA)")
    }

    /// RUY-2196: a picture the server always refuses for now costs the others no wait. It is tried
    /// again alone, ever later. Seven days.
    #[test]
    fn a_picture_that_always_fails_holds_up_no_other() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 6);
        source.bad = vec!["Game 1 (USA)".into()];
        t.time.run_for(DAY * 7);
        t.run(&source, vec![Work::ArtAll]);
        let calls = source.art_calls();
        assert_eq!(calls[..6], [0, 1, 2, 3, 4, 5].map(game));
        assert!(calls[6..].iter().all(|c| *c == game(1)));
        // 15 min after the run, then 30 min, 1 h and 2 h later, and every 4 h.
        assert_eq!(calls[6..].len(), 4 + 41);
    }

    /// RUY-1442 review: several of them hold up no other for ever, though the draw always takes the
    /// next of them: each try gets past two more, and they then take turns.
    #[test]
    fn several_that_always_fail_hold_up_no_other() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 7);
        source.bad = (0..5).map(|n| format!("Game {n} (USA)")).collect();
        t.time.run_for(DAY);
        t.run(&source, vec![Work::ArtAll]);
        let calls = source.art_calls();
        assert_eq!(calls[..7], [0, 1, 2, 3, 4, 5, 6].map(game));
        assert_eq!(calls[7..13], [0, 1, 2, 3, 4, 0].map(game), "in turns");
        assert_eq!(calls[13..15], [1, 2].map(game));
        assert_eq!(t.covers().wanted().len(), 5);
    }

    /// A draw that differs with `seed`.
    fn seeded(mut seed: usize) -> Arc<Mutex<Draw>> {
        Arc::new(Mutex::new(Box::new(move |n| {
            seed = (seed * 1_103_515_245 + 12_345) % (1 << 31);
            (seed >> 16) % n
        })))
    }

    /// RUY-2196 criterion: of 60 games the first five by title always fail, and the service, which
    /// forgets them, runs for 5 or 20 minutes at a time: every good picture is stored within the
    /// first few starts, whatever is drawn.
    #[test]
    fn five_that_always_fail_cost_short_runs_nothing() {
        for (minutes, seed) in [(5, 1), (5, 2), (5, 3), (20, 4), (20, 5), (20, 6)] {
            let mut t = Ident::new();
            let (_, mut source) = identified(&mut t, 60);
            let bad = [0, 1, 10, 11, 12].map(|n| format!("Game {n} (USA)"));
            source.bad = bad.to_vec();
            t.draw = seeded(seed);
            let mut starts = 0;
            while t.covers().wanted().len() > 5 {
                starts += 1;
                let left = t.covers().wanted().len();
                assert!(starts <= 4, "{minutes} min: {left} are left");
                t.time.run_for(MINUTE * minutes);
                t.run(&source, vec![Work::ArtAll]);
            }
        }
    }

    /// RUY-1952 (A40 point 1): four covers that always fail keep the snaps from no short run: each
    /// is stored within the first few starts, whatever is drawn.
    #[test]
    fn four_covers_that_always_fail_cost_the_snaps_nothing() {
        for (minutes, seed) in [(5, 1), (5, 2), (5, 3), (20, 4), (20, 5), (20, 6)] {
            let mut t = Ident::new();
            let (_, mut source) = with_snaps(&mut t, 8);
            source.bad = (0..4).map(|n| format!("Game {n} (USA)")).collect();
            t.draw = seeded(seed);
            for _ in 0..4 {
                t.time.run_for(MINUTE * minutes);
                t.run(&source, vec![Work::ArtAll]);
            }
            let wanted = t.covers().wanted();
            assert_eq!(wanted.len(), 4, "{minutes} min: the four covers");
            assert!(wanted.iter().all(|w| w.role == ArtRole::Cover));
        }
    }

    /// RUY-1952 (A38 point 2 for the snaps): with every cover stored and every second request for a
    /// snap failing, the eighth failure ends the run; the next try is 15 minutes later.
    #[test]
    fn eight_failed_snaps_end_a_run() {
        let mut t = Ident::new();
        let (_, mut source) = with_snaps(&mut t, 20);
        // The requests are counted from 1; the first 20 are the covers'.
        source.unreachable = Some(Box::new(|n| n > 20 && n % 2 == 1));
        let at = asked_in(&t, &mut source, 20, vec![Work::ArtAll]);
        let calls = source.art_calls();
        assert!(calls[..20].iter().all(|c| !c.contains("snap")));
        assert!(calls[20..].iter().all(|c| c.contains("snap")));
        assert_eq!(at[..35], [0; 35], "8 failures and the 7 answers between");
        assert_eq!(at[35..], [15; 13], "the snaps that are left, once each");
    }

    /// RUY-1952 (A40 point 4): an entry is told as `changed` when its cover arrived, as `behind`
    /// when only a snap or a title picture did, and never as both at once.
    #[test]
    fn a_picture_behind_is_told_apart() {
        let mut t = Ident::new();
        let (ids, mut source) = with_snaps(&mut t, 2);
        source.covers.remove("Game 0 (USA)");
        source.covers.remove("snap Game 0 (USA)");
        source.covers.insert("title Game 0 (USA)".into(), webp(9));
        let told = t.run(&source, vec![Work::ArtAll]);
        let first = ChangedIds {
            behind: ids[..1].to_vec(),
            ..changed(&ids[1..])
        };
        assert_eq!(told, [first]);
    }

    /// RUY-2196: a table that always fails for now holds up no other table and no picture.
    #[test]
    fn a_table_that_always_fails_holds_up_nothing() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 1);
        let staged = [
            t.w.stage.entry(0, &[("p.bin", b"psx a")]),
            t.w.stage.entry(0, &[("d.gdi", b"dc a")]),
        ];
        t.import(&staged);
        let systems: Vec<String> = t.identifier(&source).wanted();
        assert_eq!(systems.len(), 2, "both need a table");
        source.bad = vec![systems[0].clone()];
        source
            .dats
            .insert(systems[1].clone(), b"RFTB garbage".to_vec());
        t.time.run_for(MINUTE * 25);
        // It is not asked again in the same run either, whatever a wake names.
        let (time, named) = (t.time.clone(), systems.clone());
        source.during = Some(Box::new(move |_| {
            time.send(Work::Systems(named.clone()));
        }));
        t.run(&source, vec![Work::Systems(systems.clone()), Work::ArtAll]);
        let bad = format!("dat {}", systems[0]);
        let other = format!("dat {}", systems[1]);
        assert_eq!(source.calls(), [bad.clone(), other, game(0), bad]);
    }

    /// RUY-1442 review: news that is due does not wait for a pass, which may wait for an import.
    #[test]
    fn due_news_is_told_before_a_pass() {
        let mut t = Ident::new();
        let (ids, mut source) = identified(&mut t, 3);
        let late = t.w.stage.entry(0, &[("late.nes", b"late")]);
        let new = t.import(&[late]);
        // The kept table knows it too.
        let game = |i| {
            row(
                format!("nes {i}").as_bytes(),
                &format!("Game {i} (USA)"),
                "USA",
            )
        };
        let mut rows: Vec<_> = (0..3).map(game).collect();
        rows.push(row(b"late", "Late (USA)", "USA"));
        t.tables.store("nes", &encode(&rows)).unwrap();
        let time = t.time.clone();
        source.during = Some(Box::new(move |n| {
            if n == 2 {
                // The second download takes long: the first one's news falls due meanwhile.
                time.pass(Duration::from_secs(3));
                time.send(Work::Systems(vec!["nes".into()]));
            }
        }));
        // The third picture keeps the run from ending with the second.
        let told = t.run(&source, vec![Work::Art(ids.clone())]);
        assert_eq!(told[..2], [changed(&ids[..2]), changed(&new)]);
    }

    /// The time the console sleeps counts: a try that fell due meanwhile is made when it wakes up.
    #[test]
    fn a_try_that_fell_due_in_sleep_is_made_after_it() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 2);
        source.unreachable = Some(Box::new(|n| n == 1));
        t.time.sleep_after(MINUTE * 5, HOUR * 8);
        let at = asked_in(&t, &mut source, 1000, vec![Work::ArtAll]);
        assert_eq!(at, [0, 0, 485], "not 10 minutes later");
    }

    /// RUY-2196 criterion: a server that fails every second request gets at most 8 failures a run.
    #[test]
    fn a_server_that_fails_every_second_request_is_not_pressed() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 30);
        source.unreachable = Some(Box::new(|n| n % 2 == 1));
        let at = asked_in(&t, &mut source, 20, vec![Work::ArtAll]);
        assert_eq!(at.iter().filter(|at| **at == 0).count(), 15, "8 fail");
        assert_eq!(at.iter().filter(|at| **at == 15).count(), 16, "8 more");
        assert_eq!(at.len(), 31);
    }

    /// RUY-2196 criterion: a failure of the helper's socket makes no second request, for a table
    /// neither.
    #[test]
    fn a_failure_of_the_helpers_socket_stops_the_run_at_once() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 5);
        source.no_helper = true;
        let at = asked_in(&t, &mut source, 20, vec![Work::ArtAll]);
        assert_eq!(at, [0, 15]);

        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 1);
        let staged = t.w.stage.entry(0, &[("p.bin", b"psx a")]);
        t.import(&[staged]);
        source.no_helper = true;
        t.run(&source, vec![Work::ArtAll]);
        assert_eq!(source.calls(), ["dat psx"]);
    }

    /// RUY-2196 criterion: going offline in a run and coming back stores the rest without a restart
    /// and without the wait, and leaves the missed file as it was.
    #[test]
    fn an_outage_in_a_run_costs_no_wait_and_no_miss() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 12);
        // A miss from before.
        source.covers.remove("Game 0 (USA)");
        t.run(&source, vec![Work::ArtAll]);
        assert!(t.covers().wanted().is_empty());
        t.w.art.delete_all().1.unwrap();
        let file = t.w.state.path().join(crate::missed::MISSED_FILE);
        let missed = std::fs::read(&file).unwrap();

        let (time, gone) = (t.time.clone(), t.time.now() + Duration::from_millis(900));
        source.unreachable = Some(Box::new(move |_| {
            (gone..gone + MINUTE * 3).contains(&time.now())
        }));
        t.time.send_after(MINUTE * 4, Work::Connected);
        let at = asked_in(&t, &mut source, 10, vec![Work::ArtAll]);
        assert_eq!(at, [[0; 7].as_slice(), &[4; 6]].concat());
        assert!(t.covers().wanted().is_empty());
        assert_eq!(std::fs::read(&file).unwrap(), missed);
    }

    /// RUY-2196 criterion: `Connected` during a request that then fails makes the try due at once,
    /// whether that request was the last one or the run would go on.
    #[test]
    fn connected_during_a_request_that_fails_makes_the_try_due() {
        for games in [1, 3] {
            let mut t = Ident::new();
            let (_, mut source) = identified(&mut t, games);
            source.unreachable = Some(Box::new(|n| n == 1));
            let time = t.time.clone();
            source.during = Some(Box::new(move |n| {
                if n == 1 {
                    time.pass(Duration::from_secs(20));
                    time.send(Work::Connected);
                }
            }));
            t.run(&source, vec![Work::ArtAll]);
            assert!(t.covers().wanted().is_empty(), "{games}: within the minute");
            assert_eq!(source.art_calls().len(), games + 1);
        }
    }

    /// RUY-2196 criterion: ten signals in a minute start one try; with artwork off, none, nor when
    /// nothing failed.
    #[test]
    fn many_signals_start_one_try() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 1);
        source.art_error = Some(Refusal::Unreachable);
        let signals = |t: &Ident| {
            for n in 0..10 {
                let at = MINUTE * 5 + Duration::from_secs(n * 6);
                t.time.send_after(at, Work::Connected);
            }
        };
        signals(&t);
        let at = asked_in(&t, &mut source, 19, vec![Work::ArtAll]);
        assert_eq!(at, [0, 5]);

        signals(&t);
        t.time.send_after(MINUTE, Work::ArtOff);
        t.settings
            .set(crate::settings::Setting::Artwork(false))
            .unwrap();
        let at = asked_in(&t, &mut source, 1000, vec![]);
        assert!(at.is_empty());

        t.settings
            .set(crate::settings::Setting::Artwork(true))
            .unwrap();
        source.art_error = None;
        signals(&t);
        let at = asked_in(&t, &mut source, 1000, vec![Work::ArtAll]);
        assert_eq!(at, [0]);
    }

    /// Artwork turned off in a run ends its try too, whatever it had set aside.
    #[test]
    fn artwork_off_in_a_run_ends_its_try() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 3);
        source.unreachable = Some(Box::new(|n| n == 1));
        let (time, settings) = (t.time.clone(), Arc::clone(&t.settings));
        let asked = Arc::new(Mutex::new(0));
        let count = Arc::clone(&asked);
        source.during = Some(Box::new(move |n| {
            *count.lock().unwrap() = n;
            if n == 2 {
                settings
                    .set(crate::settings::Setting::Artwork(false))
                    .unwrap();
                time.send(Work::ArtOff);
            }
        }));
        t.time.run_for(DAY);
        let start = t.time.now();
        t.run(&source, vec![Work::ArtAll]);
        assert_eq!(*asked.lock().unwrap(), 2);
        let ran = t.time.now().saturating_sub(start);
        assert!(ran < MINUTE, "nothing was waited for: {ran:?}");
    }
}
