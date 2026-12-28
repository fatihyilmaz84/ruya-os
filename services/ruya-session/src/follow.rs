//! The watch of one profile user's manager (T-290, T-340, RUY-1250): one thread and one
//! long-lived connection per user (`UserWatch`, `ManagerLink`), shared by everything the service
//! follows there, and only while it follows something (a run it started or adopted).
//!
//! - **The Flatpak scopes of the runs** (`scope::RunScopes`): after each `Subscribe` one listing
//!   over the bus, then the manager's `UnitNew`, `PropertiesChanged` (a unit's `ActiveState` and,
//!   on the Service interface, the `StatusText` app-run's READY sets) and `UnitRemoved` attach the
//!   scope a run's `StatusText` names, end it and hand on the unit end it held (a signal sent
//!   before the reply of a read that covered its unit is superseded by it, `Serial`); the CPU is
//!   read over the bus. A run that cannot be identified is stopped on this thread (`settle`,
//!   `Sink::stop`) before its end is handed on. The wait lasts until the next thing that has no
//!   signal (`RunScopes::next_deadline`), a signal, or a poke of another thread (a held end, a
//!   probe's verdict, a new run).
//! - **The app units that were already running when the service started** (`Follower`):
//!   `PropertiesChanged` of a unit (`ActiveState`, `ExecMainStatus`, `ExecMainCode`) and
//!   `UnitRemoved` keep the real exit status that a `--collect`ed unit takes with it. A unit
//!   launched since has its `systemd-run --wait` for that (`spawner::RunFollower`).
//!
//! No process is started while the connection lives. When it is lost both fall back: the scopes
//! to `systemctl show` at their own pace (`RunScopes::plan`), the adopted units to a look at each
//! every two seconds (`ManagerLink::probe`); the connection is tried again with a growing pause
//! (`Backoff`), and once it is back the scopes are listed and every unit looked at once.
//! Every call on the connection is bounded (`bounded`): a manager that does not answer is a lost
//! connection, never a watch that hangs; and the signals queued so far are taken before each
//! call (`drain`), because zbus stops reading a connection whose signal stream is full.
//!
//! A unit is never given up on a failed look: after `WATCH_MAX_MISSES` of them in a row the
//! manager is asked whether the unit still exists (`ManagerLink::exists`), and only a "no" ends
//! the watch; an Alive look in between starts the count again, and an error of logind or of
//! the user database is not a "no" (`existence`). The OS is behind `ManagerLink` and `Sink`
//! (`systemd.rs`), so all of this runs on every host against a fake manager.

use std::collections::VecDeque;
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

use futures_lite::{future, Stream, StreamExt};
use zbus::message::{Message, Type};

use crate::scope::{Late, ProbeRequest, RunScopes, Stop, Sweep};
use crate::spawner::{ShowUnit, UnitChange, UnitEvent, UnitWatch, STARTED_TIMESTAMP};
use ruya_ids::profile_of_user;

/// How often a unit is looked at while the connection is down.
pub const WATCH_POLL: Duration = Duration::from_secs(2);
/// How long one wait for a signal lasts when nothing arrives (an idle round, no work).
pub const EVENT_WAIT: Duration = Duration::from_secs(30);
/// Consecutive failed looks after which the manager is asked whether the unit still exists.
pub const WATCH_MAX_MISSES: u32 = 5;

/// What the manager's connection delivered.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ManagerEvent {
    /// `UnitNew`: the manager loaded a unit (a new scope); it says nothing of its state yet.
    New {
        unit: String,
    },
    Changed {
        unit: String,
        change: UnitChange,
    },
    Removed {
        unit: String,
    },
}

/// Where a message stands in what one user's manager sent over the connection: its D-Bus serial.
/// The manager numbers every message it sends, signals and replies alike, one after the other
/// (sd-bus), and the bridge passes them on in that order, so a signal whose serial is lower than
/// a reply's was sent before that reply (RUY-1317). Serials are compared only between messages
/// of the same sender (the manager's unique bus name, `Signal::sender`): a `daemon-reexec` gives
/// the manager a new bus connection whose serials start again at 1, so a message from a new
/// sender drops what the reads of the old one covered (`RunScopes::on_sender`). sd-bus wraps its
/// cookie from `u32::MAX` to `0x8000_0000`, where `<` would invert; that takes about 4e9 messages
/// of one manager connection, so it is left alone.
pub type Serial = u32;

/// A signal of the manager and where it stands among the replies (`Serial`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Signal {
    /// The unique bus name of the manager's connection that sent it.
    pub sender: String,
    pub serial: Serial,
    pub event: ManagerEvent,
}

/// Units read over the connection (`ManagerLink::list`): what the manager answered, and the
/// sender and serial of the reply their states came from. The read supersedes every signal of
/// the same sender of the units it covered that was sent before that reply, whenever the signal
/// is handed out (`RunScopes::on_read`).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Read {
    pub sender: String,
    pub serial: Serial,
    pub shows: Vec<ShowUnit>,
}

/// The unique bus name that sent `message` (set by the bus), empty when it has none.
pub fn sender_of(message: &Message) -> String {
    message
        .header()
        .sender()
        .map(|s| s.to_string())
        .unwrap_or_default()
}

/// The outcome of waiting for the manager.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Wake {
    Event(Signal),
    /// Nothing came within the time (or another thread poked the watch).
    Quiet,
    /// The connection is gone.
    Lost,
}

/// One look at a unit.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Probe {
    Alive(ShowUnit),
    /// The manager answered: there is no such active unit any more.
    Gone,
    /// The manager could not be asked.
    Unknown,
}

/// The manager of one profile user, as its watch needs it.
pub trait ManagerLink {
    /// The watch's clock.
    fn now(&self) -> Instant;
    /// Blocks up to `max`: for the next event of a unit while connected, `Lost` when the
    /// connection ends; without a connection it only waits. A poke ends the wait early (`Quiet`).
    fn wait(&mut self, max: Duration) -> Wake;
    /// Tries to (re)connect and subscribe, unless the pause after the last failure (`Backoff`)
    /// has not passed yet; true when it is connected now.
    fn reconnect(&mut self) -> bool;
    /// The units matching `names` (names and globs), any state, over the connection, with
    /// `STARTED_TIMESTAMP`, `FreezerState`, `CPUUsageNSec` and a service's `StatusText`, and the
    /// serial of the reply their states came from; `None` when the connection broke (it is
    /// dropped then). Starts no process.
    fn list(&mut self, names: &[String]) -> Option<Read>;
    /// `CPUUsageNSec` of each of `units` that has one, over the connection; `None` when the
    /// connection broke (it is dropped then). Starts no process.
    fn cpu(&mut self, units: &[String]) -> Option<Vec<(String, u64)>>;
    /// `systemctl show` of `names`, for the scopes while there is no connection; `None` when it
    /// failed.
    fn show(&mut self, names: &[String]) -> Option<Vec<ShowUnit>>;
    /// Looks at one unit (a bus call when connected, a `systemctl show` otherwise).
    fn probe(&mut self, unit: &str) -> Probe;
    /// Does the unit still exist? `Some(false)` only when the manager answered that it does not
    /// (`existence`: the user is unknown, its manager is stopped, or the unit is inactive);
    /// `None` when that cannot be told either, a hiccup of logind or the user database among
    /// them (then the unit is kept).
    fn exists(&mut self, unit: &str) -> Option<bool>;
}

/// The answer of `ManagerLink::exists`, from what the system said, asked step by step:
/// whether the profile user exists (`user_known`: `Some(false)` is a clear "no such user",
/// `None` is "the user database could not be asked"), whether its manager runs, and the unit's
/// state (`active`, `inactive`, ...). A step that could not be asked ends in `None`, which keeps
/// the unit: an error is never taken for a "no" (RUY-23).
pub fn existence(
    user_known: Option<bool>,
    manager_running: impl FnOnce() -> Option<bool>,
    unit_state: impl FnOnce() -> Option<String>,
) -> Option<bool> {
    if !user_known? {
        return Some(false);
    }
    if !manager_running()? {
        return Some(false);
    }
    match unit_state()?.trim() {
        "active" | "activating" | "deactivating" | "reloading" => Some(true),
        "inactive" | "failed" => Some(false),
        _ => None,
    }
}

struct Watched {
    watch: UnitWatch,
    unit: String,
    misses: u32,
}

/// The adopted units of one user's manager, until each has ended.
pub struct Follower {
    watched: Vec<Watched>,
}

impl Follower {
    pub fn new(units: &[String]) -> Self {
        let mut follower = Follower {
            watched: Vec::new(),
        };
        follower.add(units);
        follower
    }

    /// More adopted units (a late adoption); one followed already is not added twice.
    pub fn add(&mut self, units: &[String]) {
        for unit in units {
            if !self.watched.iter().any(|w| w.unit == *unit) {
                self.watched.push(Watched {
                    watch: UnitWatch::new(unit),
                    unit: unit.clone(),
                    misses: 0,
                });
            }
        }
    }

    pub fn is_done(&self) -> bool {
        self.watched.is_empty()
    }

    /// A signal of the manager: the end of a followed unit, if it says so.
    pub fn on_event(&mut self, event: &ManagerEvent) -> Option<UnitEvent> {
        let (unit, ended) = match event {
            ManagerEvent::New { .. } => return None,
            ManagerEvent::Changed { unit, change } => {
                let at = self.watched.iter_mut().find(|w| w.unit == *unit)?;
                (unit, at.watch.apply(change))
            }
            ManagerEvent::Removed { unit } => {
                let at = self.watched.iter().find(|w| w.unit == *unit)?;
                (unit, Some(at.watch.ended()))
            }
        };
        let ended = ended?;
        self.watched.retain(|w| w.unit != *unit);
        Some(ended)
    }

    /// One look at every followed unit (`ManagerLink::probe`): the ones that ended.
    pub fn look_at_all(&mut self, link: &mut dyn ManagerLink) -> Vec<UnitEvent> {
        let mut ended = Vec::new();
        let mut i = 0;
        while i < self.watched.len() {
            let w = &mut self.watched[i];
            let end = match link.probe(&w.unit) {
                Probe::Alive(show) => {
                    w.misses = 0;
                    w.watch.observe(&show)
                }
                Probe::Gone => Some(w.watch.ended()),
                Probe::Unknown => {
                    w.misses += 1;
                    if w.misses >= WATCH_MAX_MISSES {
                        w.misses = 0;
                        match link.exists(&w.unit) {
                            Some(false) => Some(w.watch.ended()),
                            Some(true) => None,
                            None => {
                                eprintln!(
                                    "ruya-session: cannot tell whether {} still exists, keeping it",
                                    w.unit
                                );
                                None
                            }
                        }
                    } else {
                        None
                    }
                }
            };
            match end {
                Some(event) => {
                    ended.push(event);
                    self.watched.remove(i);
                }
                None => i += 1,
            }
        }
        ended
    }
}

/// Where a user's watch hands on what it found (`systemd::Gate`; a recorder in the tests).
pub trait Sink {
    /// The scopes of every run, shared with the spawner and the probe worker. Never held across
    /// a call to the manager.
    fn scopes(&self) -> &Mutex<RunScopes>;
    /// Clears what is left of runs that ended, before their ends are sent (`spawner::sweep_commands`).
    fn sweep(&self, sweeps: Vec<Sweep>);
    /// Stops a run that could not be identified (RUY-1495): its unit and every scope of its app,
    /// as `Spawner::stop` does, and returns once the stop was asked (bounded).
    fn stop(&self, stop: &Stop);
    /// Asks of scopes that came after their run's Stop or Kill what that asked (RUY-2097), and
    /// returns once it was asked (bounded).
    fn late(&self, late: &Late);
    /// An event on its way to the core.
    fn send(&self, event: UnitEvent);
    /// Probes to run (`steam-probe`), on a worker of their own; each verdict comes back through
    /// `RunScopes::probed`.
    fn probe(&self, probes: Vec<ProbeRequest>);
}

fn scopes_of(sink: &dyn Sink) -> MutexGuard<'_, RunScopes> {
    sink.scopes().lock().unwrap_or_else(|e| e.into_inner())
}

/// Runs `judge` on the scopes and hands on what it released: the sweeps first, then the launch
/// ends (`RunScopes::take_launch_ends`), then the ends (a child's before its parent's, in
/// `RunScopes`' order), then the stops of the runs it could not identify (`stop_unidentified`) and
/// of the scopes that came after their run's stop (`RunScopes::take_late`), then the probes it
/// asked for.
pub fn settle(sink: &dyn Sink, judge: impl FnOnce(&mut RunScopes) -> Vec<UnitEvent>) {
    let (ended, sweeps, stops, late, probes) = {
        let mut scopes = scopes_of(sink);
        let mut ended = judge(&mut scopes);
        ended.splice(0..0, scopes.take_launch_ends());
        (
            ended,
            scopes.take_sweeps(),
            scopes.take_stops(),
            scopes.take_late(),
            scopes.take_probes(),
        )
    };
    sink.sweep(sweeps);
    for event in ended {
        sink.send(event);
    }
    stop_unidentified(sink, stops);
    for late in &late {
        sink.late(late);
    }
    sink.probe(probes);
}

/// Stops the runs `RunScopes` could not identify (RUY-1495), one after the other on the caller's
/// thread (the user's watch), outside the scopes' lock. Each run's end is held until its stop has
/// run (`RunScopes::stopped`) and handed on only then, after its sweep: the end never reaches the
/// core before the stop, so the stop can never reach a relaunch under the same unit name.
fn stop_unidentified(sink: &dyn Sink, stops: Vec<Stop>) {
    for stop in stops {
        sink.stop(&stop);
        let (ended, sweeps) = {
            let mut scopes = scopes_of(sink);
            (scopes.stopped(&stop.unit), scopes.take_sweeps())
        };
        sink.sweep(sweeps);
        if let Some(event) = ended {
            sink.send(event);
        }
    }
}

/// What `deliver` did with a unit's event.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Delivered {
    /// The end waits for the run's scope (`RunScopes::on_unit_event`).
    pub held: bool,
    /// The user whose watch is to look at once: a held end (its scope's CPU, and every second
    /// without the connection), or the end of a followed run (its watch may have nothing left
    /// and then drops its connection at once, not an `EVENT_WAIT` later).
    pub poke: Option<String>,
}

/// A unit's own event on its way to the core (T-363): the end of a unit whose scope still lives
/// is held by `RunScopes::on_unit_event` until the scope is gone.
pub fn deliver(sink: &dyn Sink, event: UnitEvent, now: Instant) -> Delivered {
    let (passed, launch_ends, sweeps, poke) = {
        let mut scopes = scopes_of(sink);
        let poke = match &event {
            UnitEvent::Exited { unit, .. } | UnitEvent::ExecFailed { unit } => scopes.user_of(unit),
            UnitEvent::Started { .. }
            | UnitEvent::ChildStarted { .. }
            | UnitEvent::Identified { .. }
            | UnitEvent::LaunchEnded { .. }
            | UnitEvent::ScopeGone { .. } => None,
        };
        let passed = scopes.on_unit_event(event, now);
        (
            passed,
            scopes.take_launch_ends(),
            scopes.take_sweeps(),
            poke,
        )
    };
    sink.sweep(sweeps);
    // The launch's end goes ahead of the run's own end (or alone, when the end is held).
    for event in launch_ends {
        sink.send(event);
    }
    let held = passed.is_none();
    if let Some(event) = passed {
        sink.send(event);
    }
    Delivered { held, poke }
}

/// `future`, but an error once `limit` has passed without its answer: every call on a user
/// manager's connection is bounded so, and a manager (or a bridge) that does not answer drops the
/// connection, and the watch falls back (RUY-1250 review).
///
/// `zbus::block_on`, never a plain one: what is built or awaited here runs on the calling thread's own runtime, not on
/// the thread all the service's handlers share, which a `Freeze` or a launch holds for seconds (RUY-2409). It panics
/// inside a handler, so only the watch's thread calls this.
pub fn bounded<T>(
    limit: Duration,
    future: impl std::future::Future<Output = zbus::Result<T>>,
) -> zbus::Result<T> {
    zbus::block_on(future::or(future, async {
        async_io::Timer::after(limit).await;
        Err(zbus::Error::Failure(format!(
            "no answer in {} ms",
            limit.as_millis()
        )))
    }))
}

/// Takes every signal `stream` holds already, without waiting, into `pending` (the ones
/// `signal_of` reads, in the order they came): a stream left full stops zbus reading the
/// connection, the reply of the next call included. False when the stream ended or failed.
pub fn drain<S>(stream: &mut S, pending: &mut VecDeque<Signal>) -> bool
where
    S: Stream<Item = zbus::Result<Message>> + Unpin,
{
    loop {
        match zbus::block_on(future::poll_once(stream.next())) {
            None => return true,
            Some(Some(Ok(message))) => pending.extend(signal_of(&message)),
            Some(_) => return false,
        }
    }
}

/// The watch of one profile user's manager: its adopted units (`Follower`) and the scopes of its
/// runs (`RunScopes`), over one connection (`ManagerLink`).
pub struct UserWatch {
    user: String,
    follower: Follower,
    /// Is the connection up, subscribed and listed?
    linked: bool,
    /// Units were adopted since the last listing: list and look again.
    fresh: bool,
    /// Without the connection, when the adopted units are looked at next (`None`: at once).
    look_at: Option<Instant>,
}

impl UserWatch {
    pub fn new(user: &str) -> Self {
        UserWatch {
            user: user.to_owned(),
            follower: Follower::new(&[]),
            linked: false,
            fresh: false,
            look_at: None,
        }
    }

    /// Units adopted after a restart of the service (their runs begun in `RunScopes` already):
    /// they are looked at once at the next round, so an end between the listing and now is seen.
    pub fn adopt(&mut self, units: &[String]) {
        self.follower.add(units);
        self.fresh = true;
        self.look_at = None;
    }

    /// Are adopted units still followed?
    pub fn adopted_left(&self) -> bool {
        !self.follower.is_done()
    }

    /// One round: waits for the manager (or, without the connection, for the next look) and hands
    /// on what it found. False, at once, when nothing of the user is followed any more: the caller
    /// then drops the connection.
    pub fn step(&mut self, link: &mut dyn ManagerLink, sink: &dyn Sink) -> bool {
        if self.follower.is_done() && !scopes_of(sink).has_runs(&self.user) {
            return false;
        }
        if self.linked {
            self.step_linked(link, sink);
        } else {
            self.step_down(link, sink);
        }
        true
    }

    fn step_linked(&mut self, link: &mut dyn ManagerLink, sink: &dyn Sink) {
        if self.fresh {
            let now = link.now();
            if !self.list_and_look(link, sink, now) {
                return;
            }
        }
        let now = link.now();
        let due = scopes_of(sink).next_deadline(&self.user);
        let max = due
            .map_or(EVENT_WAIT, |at| at.saturating_duration_since(now))
            .min(EVENT_WAIT);
        match link.wait(max) {
            Wake::Event(signal) => {
                let now = link.now();
                // A `.play` launcher's code goes on its run first: an adopted unit's end in the
                // same change carries it (ADR-060).
                scopes_of(sink).on_status(&self.user, &signal.event);
                if let Some(end) = self.follower.on_event(&signal.event) {
                    deliver(sink, end, now);
                }
                if !self.on_event(link, sink, &signal, now) {
                    return;
                }
            }
            Wake::Quiet => {}
            Wake::Lost => {
                eprintln!("ruya-session: lost a user manager, looking at its apps every 2 s");
                self.lose(sink, link.now());
                return;
            }
        }
        let now = link.now();
        let names = scopes_of(sink).cpu_due(&self.user, now);
        if !names.is_empty() {
            let Some(readings) = link.cpu(&names) else {
                self.lose(sink, now);
                return;
            };
            scopes_of(sink).on_cpu(&self.user, &readings);
        }
        settle(sink, |s| s.tick(&self.user, now));
    }

    /// A signal for the scopes: a new unit they care about is read over the connection first (a
    /// `UnitNew` names it only; `RunScopes::read_for`). False when the connection broke.
    fn on_event(
        &mut self,
        link: &mut dyn ManagerLink,
        sink: &dyn Sink,
        signal: &Signal,
        now: Instant,
    ) -> bool {
        // A new sender (the manager re-executed, its bus connection is new): what the old one's
        // reads covered is dropped, and the runs are listed again at the next round, as after a
        // reconnect. The signal itself is newer than all of that and is taken below.
        if scopes_of(sink).on_sender(&self.user, &signal.sender) {
            eprintln!(
                "ruya-session: the manager of {} has a new bus connection, listing again",
                self.user
            );
            self.fresh = true;
        }
        if let ManagerEvent::New { .. } = signal.event {
            let Some(query) = scopes_of(sink).read_for(&self.user, signal) else {
                return true;
            };
            let Some(read) = link.list(&query.names) else {
                self.lose(sink, now);
                return false;
            };
            settle(sink, |s| s.on_read(&self.user, &query, &read, now));
            return true;
        }
        settle(sink, |s| s.on_manager_event(&self.user, signal, now));
        true
    }

    fn step_down(&mut self, link: &mut dyn ManagerLink, sink: &dyn Sink) {
        let now = link.now();
        let looks = (!self.follower.is_done()).then(|| self.look_at.unwrap_or(now));
        let due = [looks, scopes_of(sink).next_deadline(&self.user)]
            .into_iter()
            .flatten()
            .min();
        // At least every `WATCH_POLL` a try to connect again (the link's backoff decides).
        let pause = due
            .map_or(WATCH_POLL, |at| at.saturating_duration_since(now))
            .min(WATCH_POLL);
        link.wait(pause);
        let now = link.now();
        if link.reconnect() {
            eprintln!(
                "ruya-session: following the manager of {} over one connection",
                self.user
            );
            self.linked = true;
            self.list_and_look(link, sink, now);
            return;
        }
        if !self.follower.is_done() && self.look_at.is_none_or(|at| now >= at) {
            for end in self.follower.look_at_all(link) {
                deliver(sink, end, now);
            }
            self.look_at = Some(now + WATCH_POLL);
        }
        let query = scopes_of(sink).plan(&self.user, now);
        if let Some(query) = query {
            let shows = link.show(&query.names);
            settle(sink, |s| s.apply(&self.user, shows.as_deref(), now));
        }
    }

    /// Right after `Subscribe` (or an adoption): the runs' units and scopes listed over the
    /// connection, so a scope made before the subscription is not missed, and every adopted
    /// unit looked at once. False when the connection broke meanwhile.
    fn list_and_look(&mut self, link: &mut dyn ManagerLink, sink: &dyn Sink, now: Instant) -> bool {
        self.fresh = false;
        let query = scopes_of(sink).listing(&self.user);
        let listed = match query {
            Some(query) => match link.list(&query.names) {
                Some(read) => Some((query, read)),
                None => {
                    self.lose(sink, now);
                    return false;
                }
            },
            None => None,
        };
        settle(sink, |s| {
            s.on_listing(&self.user, listed.as_ref().map(|(q, r)| (q, r)), now)
        });
        for end in self.follower.look_at_all(link) {
            deliver(sink, end, now);
        }
        true
    }

    /// The connection is gone: the scopes are looked at with `systemctl show` at once, the
    /// adopted units every `WATCH_POLL`.
    fn lose(&mut self, sink: &dyn Sink, now: Instant) {
        self.linked = false;
        self.look_at = Some(now + WATCH_POLL);
        scopes_of(sink).link_lost(&self.user, now);
    }
}

/// The D-Bus address of the bridge to one profile user's manager, the same `unixexec:` route
/// `systemctl --user --machine=<user>@.host` takes: `systemd-run` starts `systemd-stdio-bridge`
/// inside that user's manager and its stdin/stdout are the bus connection. Built from a
/// validated `ruya-<profile id>` user only. These are the arguments of `systemd-run` (the
/// program, `BRIDGE_PROGRAM`); the caller builds zbus's typed `Unixexec` address from them. Not
/// an address string: zbus 5.19 did not percent-decode `unixexec` arguments, so an escaped
/// `--machine%3d...` reached `systemd-run` literally and the bridge ended at once ("Unexpected
/// EOF during handshake", VM 0.0.59, lead-7).
pub fn bridge_args(user: &str) -> Result<Vec<String>, String> {
    if profile_of_user(user).is_none() {
        return Err(format!("not a profile user: {user:?}"));
    }
    Ok(vec![
        format!("--machine={user}@.host"),
        "--user".to_owned(),
        "--pipe".to_owned(),
        "--quiet".to_owned(),
        "--collect".to_owned(),
        "systemd-stdio-bridge".to_owned(),
        "--user".to_owned(),
    ])
}

/// The program `bridge_args` belongs to.
pub const BRIDGE_PROGRAM: &str = "systemd-run";

/// How long to wait before the next try to start the bridge again: 2 s, doubling, at most 60 s.
#[derive(Debug, Default)]
pub struct Backoff {
    failures: u32,
}

impl Backoff {
    pub fn delay(&self) -> Duration {
        Duration::from_secs((2_u64 << self.failures.min(5)).min(60))
    }
    pub fn failed(&mut self) {
        self.failures = self.failures.saturating_add(1);
    }
    pub fn worked(&mut self) {
        self.failures = 0;
    }
}

const UNIT_PATH: &str = "/org/freedesktop/systemd1/unit/";

/// The object path of a unit (`sd_bus_path_encode`): the characters that are not `[A-Za-z0-9]`
/// become `_` and two hex digits.
pub fn unit_path(unit: &str) -> String {
    let mut path = String::from(UNIT_PATH);
    for b in unit.bytes() {
        if b.is_ascii_alphanumeric() {
            path.push(char::from(b));
        } else {
            path.push_str(&format!("_{b:02x}"));
        }
    }
    path
}

/// The unit of an object path made by `unit_path`.
pub fn unit_of_path(path: &str) -> Option<String> {
    let rest = path.strip_prefix(UNIT_PATH)?;
    let bytes = rest.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'_' {
            let hex = rest.get(i + 1..i + 3)?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok().filter(|u| !u.is_empty())
}

/// A systemd timestamp (microseconds since the epoch) in whole seconds, as `ShowUnit::entered`.
pub fn usec_to_secs(usec: u64) -> i64 {
    i64::try_from(usec / 1_000_000).unwrap_or(0)
}

/// The signal `message` is (`parse_signal`), with its serial, or `None` for any other message.
pub fn signal_of(message: &Message) -> Option<Signal> {
    Some(Signal {
        sender: sender_of(message),
        serial: message.primary_header().serial_num().get(),
        event: parse_signal(message)?,
    })
}

/// The event a signal from the manager means for the units we follow, or `None` for any other
/// message.
pub fn parse_signal(message: &Message) -> Option<ManagerEvent> {
    let header = message.header();
    if header.message_type() != Type::Signal {
        return None;
    }
    let member = header.member()?.as_str();
    match member {
        "UnitNew" | "UnitRemoved" => {
            let (unit, _path): (String, zbus::OwnedObjectPath) =
                message.body().deserialize().ok()?;
            Some(if member == "UnitNew" {
                ManagerEvent::New { unit }
            } else {
                ManagerEvent::Removed { unit }
            })
        }
        "PropertiesChanged" => {
            let unit = unit_of_path(header.path()?.as_str())?;
            let (interface, changed, _invalidated): (
                String,
                std::collections::HashMap<String, zbus::OwnedVariant>,
                Vec<String>,
            ) = message.body().deserialize().ok()?;
            if interface != "org.freedesktop.systemd1.Unit"
                && interface != "org.freedesktop.systemd1.Service"
            {
                return None;
            }
            let int = |name: &str| {
                changed
                    .get(name)
                    .and_then(|v| i32::try_from(v.clone()).ok())
            };
            let text = |name: &str| {
                changed
                    .get(name)
                    .and_then(|v| String::try_from(v.clone()).ok())
            };
            let change = UnitChange {
                active_state: text("ActiveState"),
                exec_main_status: int("ExecMainStatus"),
                exec_main_code: int("ExecMainCode"),
                // Microseconds in the signal, whole seconds like `systemctl show --timestamp=unix`.
                entered: changed
                    .get(STARTED_TIMESTAMP)
                    .and_then(|v| u64::try_from(v.clone()).ok())
                    .map(usec_to_secs),
                freezer_state: text("FreezerState"),
                // The Service interface's: app-run's `instance=<id>`, sent with its READY.
                status_text: text("StatusText"),
            };
            Some(ManagerEvent::Changed { unit, change })
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::scope::tests::{FakeManager, USER};
    use crate::scope::Query;
    use std::cell::RefCell;
    use std::collections::{HashMap, VecDeque};

    const A: &str = "ruya-app-ruya-p1-org.ruyaos.Racer.service";
    const B: &str = "ruya-app-ruya-p1-org.ruyaos.Puzzle.service";
    const C: &str = "ruya-app-ruya-p1-org.ruyaos.Chess.service";

    fn units(names: &[&str]) -> Vec<String> {
        names.iter().map(|n| (*n).to_owned()).collect()
    }

    fn exited(unit: &str, code: i32, signaled: bool) -> UnitEvent {
        UnitEvent::Exited {
            unit: unit.to_owned(),
            code,
            signaled,
            launch_failed: None,
        }
    }

    fn changed(
        unit: &str,
        state: Option<&str>,
        status: Option<i32>,
        code: Option<i32>,
    ) -> ManagerEvent {
        ManagerEvent::Changed {
            unit: unit.to_owned(),
            change: UnitChange {
                active_state: state.map(str::to_owned),
                exec_main_status: status,
                exec_main_code: code,
                ..UnitChange::default()
            },
        }
    }

    fn alive(unit: &str) -> Probe {
        Probe::Alive(ShowUnit {
            id: unit.to_owned(),
            load_state: "loaded".to_owned(),
            active_state: "active".to_owned(),
            ..ShowUnit::default()
        })
    }

    /// A manager that says what it is told, with a clock that only moves when the watch waits,
    /// and counts the `systemctl` processes a real one would have started (`spawns`: a look at a
    /// unit or a `show` without the connection) and the bus calls (`lists`, `cpu_reads`).
    struct FakeLink {
        epoch: Instant,
        /// What `wait` returns while connected, in order; `Quiet` when empty (the whole time
        /// passes). Without the connection the whole time passes. Signals go in with `signal`.
        wakes: VecDeque<Wake>,
        /// The serial of the manager's last message: every signal queued (`signal`) was sent
        /// before the reply of a read made after it, as when it waits in the connection's queue
        /// while the watch reads (RUY-1317).
        serial: Serial,
        /// The unique bus name of the manager's connection: a `daemon-reexec` makes a new one
        /// whose serials start again (RUY-1317 review).
        sender: String,
        /// Does `reconnect` work?
        can_connect: bool,
        connected: bool,
        /// The answers of `probe` per unit, in order; the last one repeats.
        probes: HashMap<String, VecDeque<Probe>>,
        exists: Option<bool>,
        seconds: u64,
        spawns: u32,
        exists_asked: u32,
        /// The units and scopes `list`, `cpu` and `show` answer from (RUY-1250).
        mgr: FakeManager,
        connects: u32,
        lists: u32,
        cpu_reads: u32,
        /// Every call on the connection gets no answer: it fails at its limit (`bounded`) and the
        /// link drops the connection, as `UserLink` does.
        stuck: bool,
    }

    impl Default for FakeLink {
        fn default() -> Self {
            FakeLink {
                epoch: Instant::now(),
                wakes: VecDeque::new(),
                serial: 0,
                sender: ":1.1".to_owned(),
                can_connect: false,
                connected: false,
                probes: HashMap::new(),
                exists: None,
                seconds: 0,
                spawns: 0,
                exists_asked: 0,
                mgr: FakeManager::new(Vec::new()),
                connects: 0,
                lists: 0,
                cpu_reads: 0,
                stuck: false,
            }
        }
    }

    fn query(names: &[String]) -> Query {
        Query {
            user: USER.to_owned(),
            names: names.to_vec(),
            apps: Vec::new(),
        }
    }

    impl FakeLink {
        /// The manager sends `event`: it waits for the watch, behind what was sent before it.
        fn signal(&mut self, event: ManagerEvent) {
            self.serial += 1;
            self.wakes.push_back(Wake::Event(Signal {
                sender: self.sender.clone(),
                serial: self.serial,
                event,
            }));
        }
    }

    impl ManagerLink for FakeLink {
        fn now(&self) -> Instant {
            self.epoch + Duration::from_secs(self.seconds)
        }

        fn wait(&mut self, max: Duration) -> Wake {
            if !self.connected {
                self.seconds += max.as_secs();
                return Wake::Quiet;
            }
            match self.wakes.pop_front() {
                Some(Wake::Lost) => {
                    self.connected = false;
                    Wake::Lost
                }
                Some(wake) => wake,
                None => {
                    self.seconds += max.as_secs();
                    Wake::Quiet
                }
            }
        }

        fn reconnect(&mut self) -> bool {
            if self.can_connect && !self.connected {
                self.connects += 1;
            }
            self.connected = self.can_connect;
            self.connected
        }

        fn list(&mut self, names: &[String]) -> Option<Read> {
            assert!(self.connected, "a bus listing needs the connection");
            self.lists += 1;
            if self.stuck {
                self.connected = false;
                return None;
            }
            let shows = self.mgr.show(&query(names))?;
            self.serial += 1;
            Some(Read {
                sender: self.sender.clone(),
                serial: self.serial,
                shows,
            })
        }

        fn cpu(&mut self, units: &[String]) -> Option<Vec<(String, u64)>> {
            assert!(self.connected, "a bus read needs the connection");
            self.cpu_reads += 1;
            if self.stuck {
                self.connected = false;
                return None;
            }
            Some(
                units
                    .iter()
                    .filter_map(|u| {
                        let show = self.mgr.units.iter().find(|s| s.id == *u)?;
                        Some((u.clone(), show.cpu_nsec?))
                    })
                    .collect(),
            )
        }

        fn show(&mut self, names: &[String]) -> Option<Vec<ShowUnit>> {
            assert!(
                !self.connected,
                "systemctl show only without the connection"
            );
            self.spawns += 1;
            self.mgr.show(&query(names))
        }

        fn probe(&mut self, unit: &str) -> Probe {
            if !self.connected {
                self.spawns += 1;
            }
            let queue = self.probes.entry(unit.to_owned()).or_default();
            if queue.len() > 1 {
                queue.pop_front().unwrap_or(Probe::Unknown)
            } else {
                queue.front().cloned().unwrap_or_else(|| alive(unit))
            }
        }

        fn exists(&mut self, _unit: &str) -> Option<bool> {
            self.exists_asked += 1;
            self.exists
        }
    }

    fn connected_link() -> FakeLink {
        FakeLink {
            can_connect: true,
            ..FakeLink::default()
        }
    }

    /// What the watch handed on, in order.
    #[derive(Default)]
    struct Recorder {
        scopes: Mutex<RunScopes>,
        sent: RefCell<Vec<UnitEvent>>,
        sweeps: RefCell<Vec<Sweep>>,
        /// How many events had been sent when each sweep of a run ran.
        sent_at_sweep: RefCell<Vec<usize>>,
        stops: RefCell<Vec<Stop>>,
        late: RefCell<Vec<Late>>,
        probes: RefCell<Vec<ProbeRequest>>,
        /// The unit's end that comes (`deliver`, as from its `systemd-run --wait` thread) while
        /// its stop runs, and whether `deliver` held it.
        end_in_stop: RefCell<Option<UnitEvent>>,
        held_in_stop: RefCell<Option<bool>>,
    }

    impl Sink for Recorder {
        fn scopes(&self) -> &Mutex<RunScopes> {
            &self.scopes
        }
        fn sweep(&self, sweeps: Vec<Sweep>) {
            let sent = self.sent.borrow().len();
            self.sent_at_sweep
                .borrow_mut()
                .extend(sweeps.iter().map(|_| sent));
            self.sweeps.borrow_mut().extend(sweeps);
        }
        fn stop(&self, stop: &Stop) {
            self.stops.borrow_mut().push(stop.clone());
            if let Some(end) = self.end_in_stop.borrow_mut().take() {
                let held = deliver(self, end, Instant::now()).held;
                *self.held_in_stop.borrow_mut() = Some(held);
            }
        }
        fn late(&self, late: &Late) {
            self.late.borrow_mut().push(late.clone());
        }
        fn send(&self, event: UnitEvent) {
            self.sent.borrow_mut().push(event);
        }
        fn probe(&self, probes: Vec<ProbeRequest>) {
            self.probes.borrow_mut().extend(probes);
        }
    }

    impl Recorder {
        fn runs(&self) -> MutexGuard<'_, RunScopes> {
            self.scopes.lock().unwrap_or_else(|e| e.into_inner())
        }
    }

    /// One round of the watch; returns what it sent in that round.
    fn step(w: &mut UserWatch, link: &mut FakeLink, sink: &Recorder) -> Vec<UnitEvent> {
        let before = sink.sent.borrow().len();
        assert!(w.step(link, sink), "the watch still follows something");
        sink.sent.borrow()[before..].to_vec()
    }

    /// A watch of `USER` that follows the adopted units `names`.
    fn adopted(names: &[&str]) -> UserWatch {
        let mut w = UserWatch::new(USER);
        w.adopt(&units(names));
        w
    }

    /// A watch of the adopted unit A whose manager cannot be asked (every look fails), and that
    /// answers `exists` when asked whether A still exists.
    fn unreachable(exists: Option<bool>) -> (UserWatch, FakeLink, Recorder) {
        let mut link = FakeLink {
            exists,
            ..FakeLink::default()
        };
        link.probes
            .insert(A.to_owned(), VecDeque::from([Probe::Unknown]));
        (adopted(&[A]), link, Recorder::default())
    }

    #[test]
    fn adopted_unit_exit_is_seen_without_polling() {
        let mut link = connected_link();
        let mut f = adopted(&[A, B]);
        let sink = Recorder::default();
        assert!(
            step(&mut f, &mut link, &sink).is_empty(),
            "the first round connects"
        );
        // A non-zero status of a normal exit: the app crashed.
        link.signal(changed(A, Some("deactivating"), Some(3), Some(1)));
        link.signal(changed(A, Some("inactive"), None, None));
        // A clean exit, then the manager forgets the unit.
        link.signal(changed(B, None, Some(0), Some(1)));
        link.signal(ManagerEvent::Removed { unit: B.to_owned() });
        let mut ended = Vec::new();
        for _ in 0..4 {
            ended.extend(step(&mut f, &mut link, &sink));
        }
        assert_eq!(ended, [exited(A, 3, false), exited(B, 0, false)]);
        assert!(!f.adopted_left());
        assert_eq!(link.spawns, 0);
    }

    #[test]
    fn a_signal_kill_keeps_the_signal_number() {
        let mut link = connected_link();
        let mut f = adopted(&[A]);
        let sink = Recorder::default();
        step(&mut f, &mut link, &sink);
        link.signal(changed(A, None, Some(9), Some(2)));
        link.signal(changed(A, Some("failed"), None, None));
        step(&mut f, &mut link, &sink);
        assert_eq!(step(&mut f, &mut link, &sink), [exited(A, 9, true)]);
    }

    #[test]
    fn no_process_is_started_while_following_three_units_for_ten_seconds() {
        let mut link = connected_link();
        let mut f = adopted(&[A, B, C]);
        let sink = Recorder::default();
        while link.seconds < 10 {
            assert!(step(&mut f, &mut link, &sink).is_empty());
        }
        assert_eq!(link.spawns, 0, "events, not systemctl show");
        assert!(link.connected && f.adopted_left());
    }

    #[test]
    fn a_lost_connection_falls_back_to_polling_and_recovers() {
        let mut link = connected_link();
        let mut f = adopted(&[A, B]);
        let sink = Recorder::default();
        step(&mut f, &mut link, &sink);
        assert_eq!(link.spawns, 0);
        // The connection drops; the manager cannot be reached again for a while.
        link.can_connect = false;
        link.wakes.push_back(Wake::Lost);
        assert!(step(&mut f, &mut link, &sink).is_empty());
        // Polling: one `show` per unit per round, 2 s apart; A ends meanwhile.
        link.probes.insert(
            A.to_owned(),
            VecDeque::from([
                alive(A),
                Probe::Alive(ShowUnit {
                    active_state: "inactive".to_owned(),
                    ..ShowUnit::default()
                }),
            ]),
        );
        let t = link.seconds;
        assert!(step(&mut f, &mut link, &sink).is_empty());
        assert_eq!(link.spawns, 2);
        assert_eq!(step(&mut f, &mut link, &sink), [exited(A, 0, false)]);
        assert_eq!(link.seconds - t, 4, "two rounds, two seconds each");
        // The manager is back: connect, look once at what is left, then no more processes.
        link.can_connect = true;
        assert!(step(&mut f, &mut link, &sink).is_empty());
        let spawned = link.spawns;
        link.signal(changed(B, Some("inactive"), Some(7), Some(1)));
        assert_eq!(step(&mut f, &mut link, &sink), [exited(B, 7, false)]);
        assert_eq!(link.spawns, spawned);
    }

    #[test]
    fn an_adopted_unit_is_kept_when_polls_fail_but_the_unit_exists() {
        let (mut f, mut link, sink) = unreachable(Some(true));
        for _ in 0..WATCH_MAX_MISSES * 3 {
            assert!(step(&mut f, &mut link, &sink).is_empty());
        }
        assert!(
            f.adopted_left(),
            "the unit still exists, so it is still followed"
        );
        assert!(link.exists_asked >= 3);
        // It ends for real later.
        link.probes
            .insert(A.to_owned(), VecDeque::from([Probe::Gone]));
        assert_eq!(step(&mut f, &mut link, &sink), [exited(A, 0, false)]);
    }

    #[test]
    fn a_dropped_unit_is_checked_before_it_is_forgotten() {
        let (mut f, mut link, sink) = unreachable(Some(false));
        for _ in 0..WATCH_MAX_MISSES - 1 {
            assert!(step(&mut f, &mut link, &sink).is_empty());
        }
        assert_eq!(link.exists_asked, 0);
        assert_eq!(step(&mut f, &mut link, &sink), [exited(A, 0, false)]);
        assert_eq!(link.exists_asked, 1, "asked once, then forgotten");
        // A manager that cannot tell either keeps the unit.
        let (mut f, mut link, sink) = unreachable(None);
        for _ in 0..WATCH_MAX_MISSES * 2 {
            assert!(step(&mut f, &mut link, &sink).is_empty());
        }
        assert!(f.adopted_left());
    }

    #[test]
    fn alive_between_unknowns_resets_misses() {
        // One failed look short of the threshold, a good one, again: eight failed looks in all,
        // but never WATCH_MAX_MISSES in a row, so the manager is not even asked and the unit
        // stays.
        let mut link = FakeLink {
            exists: Some(false),
            ..FakeLink::default()
        };
        let streak = || (0..WATCH_MAX_MISSES - 1).map(|_| Probe::Unknown);
        let looks: VecDeque<Probe> = streak()
            .chain([alive(A)])
            .chain(streak())
            .chain([alive(A)])
            .collect();
        let rounds = looks.len();
        link.probes.insert(A.to_owned(), looks);
        let mut f = adopted(&[A]);
        let sink = Recorder::default();
        for _ in 0..rounds {
            assert!(step(&mut f, &mut link, &sink).is_empty());
        }
        assert_eq!(
            link.exists_asked, 0,
            "the count started again at each Alive"
        );
        assert!(f.adopted_left());
        // The same looks without the Alive in between reach the threshold.
        let (mut f, mut link, sink) = unreachable(Some(false));
        for _ in 0..WATCH_MAX_MISSES - 1 {
            assert!(step(&mut f, &mut link, &sink).is_empty());
        }
        assert_eq!(step(&mut f, &mut link, &sink), [exited(A, 0, false)]);
    }

    #[test]
    fn user_link_error_is_not_user_unknown() {
        let never = || -> Option<bool> { panic!("not asked") };
        let no_state = || -> Option<String> { panic!("not asked") };
        // The user database could not be asked: the unit is kept, nothing else is asked.
        assert_eq!(existence(None, never, no_state), None);
        // A clear "no such user" ends the watch, without asking more.
        assert_eq!(existence(Some(false), never, no_state), Some(false));
        // The user exists, its manager is stopped: the unit is gone with it.
        assert_eq!(existence(Some(true), || Some(false), no_state), Some(false));
        // The user exists but logind (the manager's state) could not be asked: kept.
        assert_eq!(existence(Some(true), || None, no_state), None);
        // The manager runs: the unit's own state decides, and an unreadable one keeps it.
        let state = |s: &'static str| move || Some(s.to_owned());
        for (said, kept) in [
            ("active", Some(true)),
            ("deactivating", Some(true)),
            ("inactive", Some(false)),
            ("failed", Some(false)),
            ("", None),
            ("unknown", None),
        ] {
            assert_eq!(existence(Some(true), || Some(true), state(said)), kept);
        }
        assert_eq!(existence(Some(true), || Some(true), || None), None);
    }

    #[test]
    fn events_for_other_units_change_nothing() {
        let mut link = connected_link();
        let mut f = adopted(&[A]);
        let sink = Recorder::default();
        step(&mut f, &mut link, &sink);
        link.signal(changed(B, Some("inactive"), Some(1), Some(1)));
        link.signal(ManagerEvent::Removed { unit: B.to_owned() });
        assert!(step(&mut f, &mut link, &sink).is_empty());
        assert!(step(&mut f, &mut link, &sink).is_empty());
        assert!(f.adopted_left());
    }

    #[test]
    fn the_bridge_argv_is_built_from_validated_values_only() {
        // Plain values, never percent-escaped: zbus passes unixexec arguments through as given.
        assert_eq!(
            bridge_args("ruya-p1").expect("valid"),
            [
                "--machine=ruya-p1@.host",
                "--user",
                "--pipe",
                "--quiet",
                "--collect",
                "systemd-stdio-bridge",
                "--user"
            ]
        );
        assert_eq!(BRIDGE_PROGRAM, "systemd-run");
        for bad in [
            "",
            "ruya-",
            "root",
            "ruya-p1,argv9=x",
            "ruya-a b",
            "ruya-p1@.host",
            "ruya-../x",
            "ruya-p1;",
        ] {
            assert!(bridge_args(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn a_dead_bridge_is_restarted_with_a_growing_pause() {
        let mut b = Backoff::default();
        let secs: Vec<u64> = (0..8)
            .map(|_| {
                let d = b.delay().as_secs();
                b.failed();
                d
            })
            .collect();
        assert_eq!(secs, [2, 4, 8, 16, 32, 60, 60, 60]);
        b.worked();
        assert_eq!(b.delay().as_secs(), 2);
    }

    #[test]
    fn unit_paths_round_trip() {
        assert_eq!(
            unit_path("ruya-app-ruya-p1-org.ruyaos.Racer.service"),
            "/org/freedesktop/systemd1/unit/ruya_2dapp_2druya_2dp1_2dorg_2eruyaos_2eRacer_2eservice"
        );
        for unit in [A, B, "a:b.service", "x_y.service"] {
            assert_eq!(unit_of_path(&unit_path(unit)).as_deref(), Some(unit));
        }
        assert_eq!(unit_of_path("/org/freedesktop/systemd1"), None);
        assert_eq!(unit_of_path("/org/freedesktop/systemd1/unit/a_zz"), None);
        assert_eq!(unit_of_path("/org/freedesktop/systemd1/unit/"), None);
    }

    fn props_signal(
        unit: &str,
        interface: &str,
        props: HashMap<&str, zbus::Variant<'_>>,
    ) -> Message {
        Message::signal(
            unit_path(unit),
            "org.freedesktop.DBus.Properties",
            "PropertiesChanged",
        )
        .build(&(interface, props, Vec::<&str>::new()))
        .unwrap_or_else(|e| panic!("{e}"))
    }

    #[test]
    fn the_signals_of_the_manager_are_read() {
        use zbus::Variant;
        let m = props_signal(
            A,
            "org.freedesktop.systemd1.Service",
            HashMap::from([
                ("ExecMainStatus", Variant::from(3_i32)),
                ("ExecMainCode", Variant::from(1_i32)),
            ]),
        );
        assert_eq!(
            parse_signal(&m),
            Some(ManagerEvent::Changed {
                unit: A.to_owned(),
                change: UnitChange {
                    active_state: None,
                    exec_main_status: Some(3),
                    exec_main_code: Some(1),
                    ..UnitChange::default()
                }
            })
        );
        let m = props_signal(
            A,
            "org.freedesktop.systemd1.Unit",
            HashMap::from([("ActiveState", Variant::from("inactive"))]),
        );
        assert_eq!(
            parse_signal(&m),
            Some(ManagerEvent::Changed {
                unit: A.to_owned(),
                change: UnitChange {
                    active_state: Some("inactive".to_owned()),
                    ..UnitChange::default()
                }
            })
        );
        // RUY-1495: app-run's READY sets the Service interface's StatusText, in its own change.
        let m = props_signal(
            A,
            "org.freedesktop.systemd1.Service",
            HashMap::from([("StatusText", Variant::from("instance=4242"))]),
        );
        assert_eq!(
            parse_signal(&m),
            Some(ManagerEvent::Changed {
                unit: A.to_owned(),
                change: UnitChange {
                    status_text: Some("instance=4242".to_owned()),
                    ..UnitChange::default()
                }
            })
        );
        // Some other interface's change is not ours.
        let m = props_signal(A, "org.freedesktop.systemd1.Scope", HashMap::new());
        assert_eq!(parse_signal(&m), None);
        let m = Message::signal(
            "/org/freedesktop/systemd1",
            "org.freedesktop.systemd1.Manager",
            "UnitRemoved",
        )
        .build(&(
            A,
            zbus::ObjectPath::try_from(unit_path(A).as_str()).unwrap_or_else(|e| panic!("{e}")),
        ))
        .unwrap_or_else(|e| panic!("{e}"));
        assert_eq!(
            parse_signal(&m),
            Some(ManagerEvent::Removed { unit: A.to_owned() })
        );
        let m = Message::signal("/org/freedesktop/systemd1", "x.Y", "UnitNew")
            .build(&())
            .unwrap_or_else(|e| panic!("{e}"));
        assert_eq!(parse_signal(&m), None);
    }

    #[test]
    fn a_new_unit_and_its_timestamps_are_read_from_the_signals() {
        use zbus::{ObjectPath, Variant};
        // UnitNew names the new unit (RUY-1250: a Flatpak scope is attached from it).
        let path = unit_path(SCOPE_A);
        let m = Message::signal("/org/freedesktop/systemd1", MANAGER, "UnitNew")
            .build(&(
                SCOPE_A,
                ObjectPath::try_from(path.as_str()).unwrap_or_else(|e| panic!("{e}")),
            ))
            .unwrap_or_else(|e| panic!("{e}"));
        assert_eq!(
            parse_signal(&m),
            Some(ManagerEvent::New {
                unit: SCOPE_A.to_owned()
            })
        );
        // The Unit interface's change carries when it became active (microseconds) and its
        // freezer state.
        let m = props_signal(
            SCOPE_A,
            "org.freedesktop.systemd1.Unit",
            HashMap::from([
                ("ActiveState", Variant::from("active")),
                // The start, not the activation (RUY-1481: a notify unit is active at READY).
                (
                    "InactiveExitTimestamp",
                    Variant::from(1_700_000_001_250_000_u64),
                ),
                (
                    "ActiveEnterTimestamp",
                    Variant::from(1_700_000_009_000_000_u64),
                ),
                ("FreezerState", Variant::from("frozen")),
            ]),
        );
        assert_eq!(
            parse_signal(&m),
            Some(ManagerEvent::Changed {
                unit: SCOPE_A.to_owned(),
                change: UnitChange {
                    active_state: Some("active".to_owned()),
                    entered: Some(1_700_000_001),
                    freezer_state: Some("frozen".to_owned()),
                    ..UnitChange::default()
                }
            })
        );
    }

    const MANAGER: &str = "org.freedesktop.systemd1.Manager";
    const SCOPE_A: &str = "app-flatpak-org.ruyaos.Racer-77.scope";

    // RUY-1250: the scopes of launched runs follow the same connection's signals.

    use crate::scope::tests::{
        child, child_started, exited as run_exited, identified, launch_ended, launch_failed,
        scope_gone, scope_show, starting_unit, steam_unit, unit_show, APP, ATTACHED, GAME, ID,
        SCOPE, STEAM, STEAM_UNIT, UNIT,
    };
    use crate::scope::{Ask, CHILD_GRACE, CPU_EVERY, IDENTIFY_WINDOW};
    use crate::spawner::StopBy;

    /// The manager makes `show` (it loads it and it becomes active): its `UnitNew`, then its
    /// `PropertiesChanged`.
    fn up(link: &mut FakeLink, show: ShowUnit) {
        link.mgr.set(show.clone());
        link.signal(ManagerEvent::New {
            unit: show.id.clone(),
        });
        link.signal(ManagerEvent::Changed {
            unit: show.id.clone(),
            change: UnitChange {
                active_state: Some(show.active_state.clone()),
                entered: Some(show.entered),
                freezer_state: Some(show.freezer_state.clone()),
                ..UnitChange::default()
            },
        });
    }

    /// app-run's READY for `UNIT`: the unit becomes active (the Unit interface's change), and its
    /// StatusText names `SCOPE` (the Service interface's, a second change of the same moment), when
    /// `id` says so (RUY-1495).
    fn ready(link: &mut FakeLink, id: bool) {
        let mut show = unit_show(1000, None);
        if !id {
            show.status_text.clear();
        }
        link.mgr.set(show);
        link.signal(ManagerEvent::Changed {
            unit: UNIT.to_owned(),
            change: UnitChange {
                active_state: Some("active".to_owned()),
                entered: Some(1000),
                ..UnitChange::default()
            },
        });
        if id {
            link.signal(ManagerEvent::Changed {
                unit: UNIT.to_owned(),
                change: UnitChange {
                    status_text: Some(format!("instance={ID}")),
                    ..UnitChange::default()
                },
            });
        }
    }

    /// The manager drops `name`: its `UnitRemoved`.
    fn removed(link: &mut FakeLink, name: &str) {
        link.mgr.gone(name);
        link.signal(ManagerEvent::Removed {
            unit: name.to_owned(),
        });
    }

    /// Rounds until the signals queued so far are taken.
    fn drain(w: &mut UserWatch, link: &mut FakeLink, sink: &Recorder) -> Vec<UnitEvent> {
        let mut sent = Vec::new();
        while !link.wakes.is_empty() {
            sent.extend(step(w, link, sink));
        }
        sent
    }

    /// The probes the watch asked for, run and handed back as `systemd::settle_probe` does.
    fn answer_probes(link: &mut FakeLink, sink: &Recorder) {
        let asked: Vec<ProbeRequest> = sink.probes.borrow_mut().drain(..).collect();
        for r in asked {
            let verdict = link.mgr.probe(&r);
            let started = sink.runs().probed(&r.unit, &r.scope, verdict);
            if let Some(event) = started {
                sink.send(event);
            }
        }
    }

    #[test]
    fn a_launched_scope_is_attached_and_its_end_released_from_events_without_a_look() {
        let mut link = connected_link();
        let sink = Recorder::default();
        let mut w = UserWatch::new(USER);
        sink.runs().begin(UNIT, USER, APP, link.now());
        assert!(
            step(&mut w, &mut link, &sink).is_empty(),
            "connects and lists"
        );
        assert_eq!((link.connects, link.lists), (1, 1));
        assert_eq!(sink.runs().scope_of(UNIT), None, "no scope yet");
        // The unit says READY and names its instance (two changes), then the instance's scope
        // comes (RUY-1495: from the signals alone, the unit was read before READY).
        ready(&mut link, true);
        up(&mut link, scope_show(SCOPE, 1001, None));
        assert_eq!(drain(&mut w, &mut link, &sink), [identified(UNIT, SCOPE)]);
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        // The front end ends first: its end is held while the game runs.
        assert!(
            deliver(&sink, run_exited(0), link.now()).held,
            "held for the scope"
        );
        assert_eq!(
            *sink.sent.borrow(),
            [identified(UNIT, SCOPE), launch_ended(UNIT, SCOPE)],
            "the attach and the launch's end (RUY-1630): the run's end is held"
        );
        // The game quits: the scope's UnitRemoved hands the end on, once, with a sweep.
        removed(&mut link, SCOPE);
        assert_eq!(drain(&mut w, &mut link, &sink), [run_exited(0)]);
        assert_eq!(sink.sweeps.borrow().len(), 1);
        // The attach and the launch's end alone had been sent: the core, which may start the app
        // again at its end, hears of that only after the sweep (RUY-2311).
        assert_eq!(*sink.sent_at_sweep.borrow(), [2]);
        assert_eq!(link.spawns, 0, "no systemctl show");
        assert_eq!(link.connects, 1);
        // The listing after Subscribe and the read of the new scope: nothing else was looked at.
        assert_eq!(link.lists, 2);
        assert!(!w.step(&mut link, &sink), "nothing is left to follow");
    }

    #[test]
    fn a_run_with_no_instance_id_is_stopped_by_its_watch_and_ends_launch_failed() {
        // RUY-1495: READY came without a StatusText. The window runs out on the watch's own
        // timer (no signal), the stop runs on the watch's thread, and the unit's end that comes
        // while it runs is held until it has run, then handed on as a failed launch.
        let (mut w, mut link, sink) = launched(vec![starting_unit()]);
        ready(&mut link, false);
        up(&mut link, scope_show(SCOPE, 1001, None));
        drain(&mut w, &mut link, &sink);
        assert!(sink.stops.borrow().is_empty(), "not before the window ends");
        let at = link.now();
        *sink.end_in_stop.borrow_mut() = Some(run_exited(15));
        for round in 0.. {
            if !sink.stops.borrow().is_empty() {
                break;
            }
            step(&mut w, &mut link, &sink);
            assert!(
                link.now() - at <= IDENTIFY_WINDOW && round < 10,
                "the window never ended"
            );
        }
        assert_eq!(
            *sink.stops.borrow(),
            [Stop {
                unit: UNIT.to_owned(),
                user: USER.to_owned(),
                app_id: APP.to_owned(),
            }]
        );
        assert_eq!(
            *sink.held_in_stop.borrow(),
            Some(true),
            "held while stopping"
        );
        assert_eq!(*sink.sent.borrow(), [launch_failed(UNIT)]);
        assert_eq!(sink.sweeps.borrow().len(), 1);
        assert_eq!(*sink.sent_at_sweep.borrow(), [0], "swept before its end");
        assert_eq!(sink.runs().scope_of(UNIT), None, "never attached");
        assert_eq!(link.spawns, 0);
        assert!(!w.step(&mut link, &sink), "nothing is left to follow");
    }

    #[test]
    fn a_unit_that_ends_after_ready_before_its_scope_came_is_not_stopped_and_not_waited_for() {
        // The game quit (or crashed) a moment after READY: the unit is on its way out when the
        // window ends. Nothing is stopped, the watch does not spin on the window that ran out,
        // and the unit's own end passes as it is.
        let (mut w, mut link, sink) = launched(vec![starting_unit()]);
        ready(&mut link, false);
        drain(&mut w, &mut link, &sink);
        link.signal(changed(UNIT, Some("deactivating"), None, None));
        drain(&mut w, &mut link, &sink);
        let at = link.now();
        for _ in 0..3 {
            step(&mut w, &mut link, &sink);
        }
        assert!(
            link.now() - at > IDENTIFY_WINDOW,
            "the watch waited, it did not spin"
        );
        assert!(sink.stops.borrow().is_empty());
        assert!(!deliver(&sink, run_exited(3), link.now()).held);
        let before = sink.sent.borrow().len() - 1;
        assert_eq!(
            *sink.sent_at_sweep.borrow(),
            [before],
            "swept before its end"
        );
        assert_eq!(*sink.sent.borrow(), [run_exited(3)]);
    }

    #[test]
    fn a_malformed_instance_id_from_the_signals_is_stopped_at_once() {
        let (mut w, mut link, sink) = launched(vec![starting_unit()]);
        ready(&mut link, false);
        link.signal(ManagerEvent::Changed {
            unit: UNIT.to_owned(),
            change: UnitChange {
                status_text: Some(
                    "instance=4242
READY=1"
                        .to_owned(),
                ),
                ..UnitChange::default()
            },
        });
        let at = link.now();
        drain(&mut w, &mut link, &sink);
        assert_eq!(sink.stops.borrow().len(), 1);
        assert_eq!(link.now(), at, "no window");
        // The stop ran first; the unit's end then passes at once.
        assert_eq!(
            deliver(&sink, run_exited(15), link.now()),
            Delivered {
                held: false,
                poke: Some(USER.to_owned())
            }
        );
        assert_eq!(*sink.sent.borrow(), [launch_failed(UNIT)]);
    }

    #[test]
    fn a_scope_that_existed_before_subscribe_is_found_by_the_listing() {
        // No signal will come for a scope made before the subscription.
        let (_, link, sink) = launched(vec![unit_show(1000, None), scope_show(SCOPE, 1001, None)]);
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        assert_eq!((link.lists, link.spawns), (1, 0));
    }

    /// A watch of `USER` with the run `UNIT` of `APP` begun and its manager holding `shows`, after
    /// its first round (connected and listed).
    fn launched(shows: Vec<ShowUnit>) -> (UserWatch, FakeLink, Recorder) {
        let mut link = connected_link();
        for show in shows {
            link.mgr.set(show);
        }
        let sink = Recorder::default();
        let mut w = UserWatch::new(USER);
        sink.runs().begin(UNIT, USER, APP, link.now());
        step(&mut w, &mut link, &sink);
        (w, link, sink)
    }

    /// Steam's run with its sandbox attached by the listing.
    fn steam_watch() -> (UserWatch, FakeLink, Recorder) {
        let mut link = connected_link();
        link.mgr.set(steam_unit());
        link.mgr.set(scope_show(ATTACHED, 1001, None));
        let sink = Recorder::default();
        let mut w = UserWatch::new(USER);
        sink.runs().begin(STEAM_UNIT, USER, STEAM, link.now());
        sink.runs().follow_children(STEAM_UNIT);
        step(&mut w, &mut link, &sink);
        assert_eq!(sink.runs().scope_of(STEAM_UNIT).as_deref(), Some(ATTACHED));
        (w, link, sink)
    }

    #[test]
    fn a_children_run_starts_and_ends_a_child_from_events() {
        let (mut w, mut link, sink) = steam_watch();
        // A game's scope comes: it is probed and starts the child.
        link.mgr.game(scope_show(GAME, 1100, None), "70");
        up(&mut link, scope_show(GAME, 1100, None));
        drain(&mut w, &mut link, &sink);
        assert_eq!(
            sink.probes
                .borrow()
                .iter()
                .map(|r| r.scope.as_str())
                .collect::<Vec<_>>(),
            [GAME]
        );
        answer_probes(&mut link, &sink);
        assert_eq!(
            *sink.sent.borrow(),
            [identified(STEAM_UNIT, ATTACHED), child_started(1100, false)]
        );
        // The game quits: the child ends CHILD_GRACE after its last scope went, not before and
        // with no look in between.
        removed(&mut link, GAME);
        let gone = link.now();
        assert!(drain(&mut w, &mut link, &sink).is_empty());
        let end = loop {
            let sent = step(&mut w, &mut link, &sink);
            if !sent.is_empty() {
                break sent;
            }
            assert!(link.now() - gone < CHILD_GRACE * 2, "the child never ended");
        };
        assert_eq!(
            end,
            [UnitEvent::Exited {
                unit: child(),
                code: 0,
                signaled: false,
                launch_failed: None,
            }]
        );
        assert_eq!(link.now() - gone, CHILD_GRACE);
        assert_eq!(sink.runs().scope_of(STEAM_UNIT).as_deref(), Some(ATTACHED));
        assert_eq!(link.spawns, 0);
    }

    #[test]
    fn an_undecided_scope_is_probed_again_a_second_later_not_at_every_signal() {
        let (mut w, mut link, sink) = steam_watch();
        link.mgr.game(scope_show(GAME, 1100, None), "70");
        link.mgr.early(GAME, 1);
        up(&mut link, scope_show(GAME, 1100, None));
        drain(&mut w, &mut link, &sink);
        answer_probes(&mut link, &sink);
        assert_eq!(link.mgr.probed, [GAME], "undecided once");
        // More signals in the same second (the sandbox starting): no second probe yet.
        let asked = link.now();
        for _ in 0..3 {
            link.signal(ManagerEvent::Changed {
                unit: GAME.to_owned(),
                change: UnitChange::default(),
            });
        }
        drain(&mut w, &mut link, &sink);
        assert!(
            sink.probes.borrow().is_empty(),
            "not probed at every signal"
        );
        // A second after the first probe it is probed again, and the child starts.
        while sink.probes.borrow().is_empty() {
            step(&mut w, &mut link, &sink);
            assert!(
                link.now() - asked <= Duration::from_secs(1),
                "no probe again"
            );
        }
        answer_probes(&mut link, &sink);
        assert_eq!(link.mgr.probed, [GAME, GAME]);
        assert_eq!(
            *sink.sent.borrow(),
            [identified(STEAM_UNIT, ATTACHED), child_started(1100, false)]
        );
    }

    /// Without the connection the scope ends, which no signal tells: what the next look (within
    /// two seconds) hands on.
    fn gone_without_a_signal(
        w: &mut UserWatch,
        link: &mut FakeLink,
        sink: &Recorder,
    ) -> Vec<UnitEvent> {
        link.mgr.gone(SCOPE);
        let gone = link.now();
        loop {
            let sent = step(w, link, sink);
            if !sent.is_empty() {
                return sent;
            }
            assert!(
                link.now() - gone <= Duration::from_secs(2),
                "the look came late"
            );
        }
    }

    #[test]
    fn a_lost_link_falls_back_and_recovers_with_no_lost_end() {
        let (mut w, mut link, sink) =
            launched(vec![unit_show(1000, None), scope_show(SCOPE, 1001, None)]);
        assert!(
            deliver(&sink, run_exited(3), link.now()).held,
            "held for the scope"
        );
        // The connection drops and cannot be made again for a while: `systemctl show` looks.
        link.can_connect = false;
        link.wakes.push_back(Wake::Lost);
        assert!(step(&mut w, &mut link, &sink).is_empty());
        assert!(step(&mut w, &mut link, &sink).is_empty());
        assert_eq!(link.spawns, 1, "looked at once the connection was gone");
        // The scope ends while nothing signals it: the next look hands the held end on.
        let sent = gone_without_a_signal(&mut w, &mut link, &sink);
        assert_eq!(sent, [run_exited(3)]);
        // A second run, and the connection is back before its scope's end is looked at: the
        // listing after the new Subscribe hands it on.
        sink.runs().begin(UNIT, USER, APP, link.now());
        link.mgr.set(scope_show(SCOPE, 1001, None));
        while sink.runs().scope_of(UNIT).is_none() {
            step(&mut w, &mut link, &sink);
        }
        assert!(deliver(&sink, run_exited(0), link.now()).held);
        link.mgr.gone(SCOPE);
        link.can_connect = true;
        let looks = link.spawns;
        assert_eq!(step(&mut w, &mut link, &sink), [run_exited(0)]);
        assert_eq!(link.connects, 2);
        assert_eq!(link.spawns, looks, "no look once connected");
        assert_eq!(
            *sink.sent.borrow(),
            [
                identified(UNIT, SCOPE),
                launch_ended(UNIT, SCOPE),
                run_exited(3),
                identified(UNIT, SCOPE),
                launch_ended(UNIT, SCOPE),
                run_exited(0)
            ],
            "no end lost or doubled"
        );
    }

    #[test]
    fn a_held_end_is_released_at_the_scopes_unit_removed_inside_launch_wait() {
        let (mut w, mut link, sink) = launched(vec![
            unit_show(1000, Some(10)),
            scope_show(SCOPE, 1001, Some(100)),
        ]);
        // A Force quit: the kill ends the unit, its end is held for the scope.
        let held = link.now();
        assert!(deliver(&sink, run_exited(137), held).held);
        // The hold reads the CPU at once (the last reading before the scope goes), no wait.
        link.mgr.set(scope_show(SCOPE, 1001, Some(900)));
        step(&mut w, &mut link, &sink);
        assert_eq!(link.cpu_reads, 1);
        assert_eq!(link.now(), held, "the watch did not wait for the CPU tick");
        assert_eq!(sink.runs().cpu_nsec(UNIT), Some(910));
        // The scope goes with the kill a moment later.
        removed(&mut link, SCOPE);
        assert_eq!(drain(&mut w, &mut link, &sink), [run_exited(137)]);
        assert!(link.now() - held < crate::dbus::LAUNCH_WAIT);
        assert_eq!(link.spawns, 0);
    }

    /// RUY-2097: the scope that shows up after the Stop's listing is stopped on its own `UnitNew`,
    /// with no wait, and the held end follows its `UnitRemoved`.
    #[test]
    fn a_scope_that_starts_after_the_stops_listing_is_stopped_on_its_signal() {
        let sink = Recorder::default();
        let mut link = connected_link();
        let mut w = UserWatch::new(USER);
        sink.runs().begin(UNIT, USER, APP, link.now());
        link.mgr.set(unit_show(1000, None));
        step(&mut w, &mut link, &sink);
        let ask = Ask::Stop(StopBy::Player);
        sink.runs().command(UNIT, ask);
        sink.runs().command_listed(UNIT, ask, false);
        settle(&sink, |runs| runs.command_done(UNIT).into_iter().collect());
        let asked = link.now();
        link.mgr.set(scope_show(SCOPE, 1001, None));
        link.signal(ManagerEvent::New {
            unit: SCOPE.to_owned(),
        });
        step(&mut w, &mut link, &sink);
        let late = sink.late.borrow().clone();
        assert_eq!(late.len(), 1);
        assert_eq!(
            (late[0].scopes.as_slice(), late[0].ask),
            (&[SCOPE.to_owned()][..], ask)
        );
        assert_eq!(link.now(), asked, "on the signal, not on a timer");
        assert!(deliver(&sink, run_exited(143), link.now()).held);
        removed(&mut link, SCOPE);
        assert_eq!(drain(&mut w, &mut link, &sink), [run_exited(143)]);
        assert_eq!(sink.late.borrow().len(), 1, "once");
    }

    // ADR-060: a `.play` launcher's code, which app-run puts in the unit's StatusText before the
    // unit ends, rides on the run's `Exited`.

    /// app-run's `STATUS=launch_failed=<code>`: the Service interface's change of `UNIT`.
    fn launcher_code(link: &mut FakeLink, code: &str) {
        link.signal(ManagerEvent::Changed {
            unit: UNIT.to_owned(),
            change: UnitChange {
                status_text: Some(format!("launch_failed={code}")),
                ..UnitChange::default()
            },
        });
    }

    /// `UNIT`'s end with exit status 1 and the launcher's `code`.
    fn coded_end(code: Option<&str>) -> UnitEvent {
        UnitEvent::Exited {
            unit: UNIT.to_owned(),
            code: 1,
            signaled: false,
            launch_failed: code.map(str::to_owned),
        }
    }

    #[test]
    fn an_end_held_for_its_scope_keeps_the_launchers_code() {
        use ruya_play_format::state::launch_codes;
        // The code before the end, and after it (the end held for the scope): both keep it.
        for code_first in [true, false] {
            let (mut w, mut link, sink) = launched(vec![
                unit_show(1000, Some(10)),
                scope_show(SCOPE, 1001, Some(100)),
            ]);
            if code_first {
                launcher_code(&mut link, launch_codes::CANCELLED);
                drain(&mut w, &mut link, &sink);
            }
            assert!(deliver(&sink, coded_end(None), link.now()).held);
            if !code_first {
                launcher_code(&mut link, launch_codes::CANCELLED);
            }
            removed(&mut link, SCOPE);
            let sent = drain(&mut w, &mut link, &sink);
            assert_eq!(
                sent.last(),
                Some(&coded_end(Some(launch_codes::CANCELLED))),
                "code first: {code_first}: {sent:?}"
            );
        }
    }

    #[test]
    fn a_code_after_the_scope_went_rides_on_the_end_that_follows() {
        use ruya_play_format::state::launch_codes;
        // The launcher's sandbox ends first, then app-run tells the code, then the unit ends.
        let (mut w, mut link, sink) = launched(vec![
            unit_show(1000, Some(10)),
            scope_show(SCOPE, 1001, Some(100)),
        ]);
        removed(&mut link, SCOPE);
        drain(&mut w, &mut link, &sink);
        launcher_code(&mut link, launch_codes::BUS);
        drain(&mut w, &mut link, &sink);
        let before = sink.sent.borrow().len();
        assert!(!deliver(&sink, coded_end(None), link.now()).held);
        assert_eq!(
            sink.sent.borrow()[before..],
            [coded_end(Some(launch_codes::BUS))]
        );
        // A text that is not one of the codes is no code.
        let (mut w, mut link, sink) = launched(vec![
            unit_show(1000, Some(10)),
            scope_show(SCOPE, 1001, Some(100)),
        ]);
        removed(&mut link, SCOPE);
        launcher_code(&mut link, "launch.rom_other");
        drain(&mut w, &mut link, &sink);
        let before = sink.sent.borrow().len();
        deliver(&sink, coded_end(None), link.now());
        assert_eq!(sink.sent.borrow()[before..], [coded_end(None)]);
    }

    /// A launcher that fails before the run was identified (its READY and its code read together, in
    /// one listing): the code is no malformed instance id, so the run is not stopped and its end is
    /// its own `Exited`, not an `ExecFailed`. (A listing is no signal: the code rides only on
    /// `on_status`.)
    #[test]
    fn a_code_before_the_run_was_identified_does_not_stop_it() {
        use ruya_play_format::state::launch_codes;
        let mut unit = unit_show(1000, Some(10));
        unit.status_text = format!("launch_failed={}", launch_codes::BUS);
        let (_w, link, sink) = launched(vec![unit]);
        assert!(sink.stops.borrow().is_empty(), "{:?}", sink.stops.borrow());
        let before = sink.sent.borrow().len();
        assert!(!deliver(&sink, coded_end(None), link.now()).held);
        assert_eq!(sink.sent.borrow()[before..], [coded_end(None)]);
    }

    /// An adopted run's end comes from the manager's change; the StatusText in the same change is
    /// taken first, so the end carries the code.
    #[test]
    fn a_status_text_and_the_end_in_one_change_keep_the_code() {
        use ruya_play_format::state::launch_codes;
        let (mut w, mut link, sink) = launched(vec![
            unit_show(1000, Some(10)),
            scope_show(SCOPE, 1001, Some(100)),
        ]);
        w.adopt(&units(&[UNIT]));
        drain(&mut w, &mut link, &sink);
        removed(&mut link, SCOPE);
        drain(&mut w, &mut link, &sink);
        link.signal(ManagerEvent::Changed {
            unit: UNIT.to_owned(),
            change: UnitChange {
                active_state: Some("inactive".to_owned()),
                exec_main_status: Some(1),
                exec_main_code: Some(1),
                status_text: Some(format!("launch_failed={}", launch_codes::UNAVAILABLE)),
                ..UnitChange::default()
            },
        });
        let sent = drain(&mut w, &mut link, &sink);
        assert_eq!(
            sent,
            [coded_end(Some(launch_codes::UNAVAILABLE))],
            "{sent:?}"
        );
    }

    #[test]
    fn cpu_is_still_summed_over_every_scope_on_the_event_path() {
        let second = "app-flatpak-net.supertuxkart.SuperTuxKart-5000.scope";
        let sibling = "app-flatpak-net.supertuxkart.SuperTuxKart-Extra-9.scope";
        let older = "app-flatpak-net.supertuxkart.SuperTuxKart-7.scope";
        let (mut w, mut link, sink) = launched(vec![
            unit_show(1000, Some(10)),
            scope_show(SCOPE, 1001, Some(100)),
            scope_show(sibling, 1001, Some(1_000_000)),
            scope_show(older, 900, Some(1_000_000)),
        ]);
        assert_eq!(
            sink.runs().cpu_nsec(UNIT),
            Some(110),
            "the listing's readings"
        );
        // The portal's scope appears; the game's CPU grows, which no signal tells.
        up(&mut link, scope_show(second, 1010, Some(1_000)));
        drain(&mut w, &mut link, &sink);
        link.mgr.set(scope_show(SCOPE, 1001, Some(200)));
        let t = link.now();
        while link.now() - t < CPU_EVERY {
            step(&mut w, &mut link, &sink);
        }
        assert_eq!(sink.runs().cpu_nsec(UNIT), Some(10 + 200 + 1_000));
        assert!(link.cpu_reads >= 1);
        // A scope that ends keeps its last reading in the sum.
        removed(&mut link, second);
        drain(&mut w, &mut link, &sink);
        assert_eq!(sink.runs().cpu_nsec(UNIT), Some(10 + 200 + 1_000));
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        assert_eq!(link.spawns, 0);
    }

    #[test]
    fn one_connection_follows_adopted_units_and_scopes_and_closes_when_nothing_is_left() {
        let mut link = connected_link();
        link.mgr.set(unit_show(1000, None));
        link.mgr.set(scope_show(SCOPE, 1001, None));
        let sink = Recorder::default();
        // A unit adopted after a restart (no scope of its app runs), and a launched run.
        sink.runs().begin(A, USER, "org.ruyaos.Racer", link.now());
        sink.runs().begin(UNIT, USER, APP, link.now());
        let mut w = adopted(&[A]);
        step(&mut w, &mut link, &sink);
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        link.signal(changed(A, Some("inactive"), Some(0), Some(1)));
        assert_eq!(drain(&mut w, &mut link, &sink), [exited(A, 0, false)]);
        assert!(deliver(&sink, run_exited(0), link.now()).held);
        removed(&mut link, SCOPE);
        assert_eq!(drain(&mut w, &mut link, &sink), [run_exited(0)]);
        assert_eq!(link.connects, 1, "one connection for both");
        assert!(
            !w.step(&mut link, &sink),
            "nothing left: the caller drops the connection"
        );
    }

    /// RUY-1630: the scope ends before the unit: its `UnitRemoved` hands the launch's end on from
    /// the watch (`settle`), then that the scope is gone while the unit lives (ADR-052, RUY-1551:
    /// the core thaws a frozen run so it can end), and the unit's end after it passes alone.
    #[test]
    fn a_scope_that_ends_first_hands_the_launch_end_on_from_the_watch() {
        let (mut w, mut link, sink) =
            launched(vec![unit_show(1000, None), scope_show(SCOPE, 1001, None)]);
        removed(&mut link, SCOPE);
        assert_eq!(
            drain(&mut w, &mut link, &sink),
            [launch_ended(UNIT, SCOPE), scope_gone(UNIT)]
        );
        let delivered = deliver(&sink, run_exited(0), link.now());
        assert!(!delivered.held);
        assert_eq!(
            *sink.sent.borrow(),
            [
                identified(UNIT, SCOPE),
                launch_ended(UNIT, SCOPE),
                scope_gone(UNIT),
                run_exited(0)
            ]
        );
    }

    #[test]
    fn a_relaunch_never_attaches_a_scope_left_by_the_run_before() {
        // T-435: an Electron app's zygote scope outlives the scope the run followed; the end of
        // the run sweeps it, and its UnitRemoved comes when nothing follows the app any more.
        const ZYGOTE: &str = "app-flatpak-net.supertuxkart.SuperTuxKart-17.scope";
        let (mut w, mut link, sink) = launched(vec![
            unit_show(1000, None),
            scope_show(SCOPE, 1000, None),
            scope_show(ZYGOTE, 1001, None),
        ]);
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        assert!(deliver(&sink, run_exited(0), link.now()).held);
        removed(&mut link, SCOPE);
        assert_eq!(drain(&mut w, &mut link, &sink), [run_exited(0)]);
        // The relaunch: its unit's first signal, before any scope of its own exists.
        sink.runs().begin(UNIT, USER, APP, link.now());
        link.signal(ManagerEvent::Changed {
            unit: UNIT.to_owned(),
            change: UnitChange {
                active_state: Some("activating".to_owned()),
                ..UnitChange::default()
            },
        });
        drain(&mut w, &mut link, &sink);
        assert_eq!(
            sink.runs().scope_of(UNIT),
            None,
            "the old zygote is not the new run's"
        );
    }

    #[test]
    fn a_new_scope_is_read_at_its_unit_new_so_a_change_without_its_timestamp_still_attaches() {
        let (mut w, mut link, sink) = launched(vec![starting_unit()]);
        // The scope's UnitNew, and a change that names its state only: what the read over the
        // bus said of it (when it became active) is what places it after the unit.
        link.mgr.set(scope_show(SCOPE, 1001, None));
        link.signal(ManagerEvent::New {
            unit: SCOPE.to_owned(),
        });
        link.signal(ManagerEvent::Changed {
            unit: SCOPE.to_owned(),
            change: UnitChange {
                active_state: Some("active".to_owned()),
                ..UnitChange::default()
            },
        });
        ready(&mut link, true);
        drain(&mut w, &mut link, &sink);
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        assert_eq!((link.lists, link.spawns), (2, 0));
    }

    #[test]
    fn signals_sent_before_a_read_never_overwrite_it() {
        // RUY-1317 (VM 0.0.110): a new scope's UnitNew, PropertiesChanged inactive and active
        // came 4 ms apart; the read at the UnitNew answered active, the queued inactive was
        // applied after it, and the run counted its scope gone at once.
        let (mut w, mut link, sink) = launched(vec![starting_unit()]);
        link.mgr.set(scope_show(SCOPE, 1001, None));
        link.signal(ManagerEvent::New {
            unit: SCOPE.to_owned(),
        });
        link.signal(changed(SCOPE, Some("inactive"), None, None));
        link.signal(changed(SCOPE, Some("active"), None, None));
        ready(&mut link, true);
        assert_eq!(drain(&mut w, &mut link, &sink), [identified(UNIT, SCOPE)]);
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        // The Stop: the unit ends first, its end is held while the scope is stopped.
        assert!(deliver(&sink, run_exited(15), link.now()).held);
        link.signal(changed(SCOPE, Some("deactivating"), None, None));
        link.signal(changed(UNIT, Some("inactive"), Some(15), Some(2)));
        removed(&mut link, UNIT);
        assert!(drain(&mut w, &mut link, &sink).is_empty(), "still held");
        assert!(sink.runs().unit_ended(UNIT));
        // Only the scope's UnitRemoved hands the end on.
        removed(&mut link, SCOPE);
        assert_eq!(drain(&mut w, &mut link, &sink), [run_exited(15)]);
        assert_eq!(link.spawns, 0);
    }

    #[test]
    fn a_new_manager_connection_drops_what_the_old_ones_reads_covered_and_lists_again() {
        // RUY-1317 review: `systemctl --user daemon-reexec` gives the manager a new bus
        // connection whose serials start at 1; the bridge and the subscription stay, so nothing
        // is lost. A serial of the new one says nothing against a read of the old one.
        let mut link = connected_link();
        link.serial = 99;
        link.mgr.set(unit_show(1000, None));
        link.mgr.set(scope_show(SCOPE, 1001, None));
        let sink = Recorder::default();
        let mut w = UserWatch::new(USER);
        sink.runs().begin(UNIT, USER, APP, link.now());
        step(&mut w, &mut link, &sink);
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        assert_eq!((link.lists, link.serial), (1, 100), "listed at serial 100");
        assert!(deliver(&sink, run_exited(15), link.now()).held);
        // The re-executed manager stops the scope: its first signal is serial 2.
        link.sender = ":1.42".to_owned();
        link.serial = 1;
        link.signal(changed(SCOPE, Some("deactivating"), None, None));
        assert!(drain(&mut w, &mut link, &sink).is_empty(), "still held");
        step(&mut w, &mut link, &sink);
        assert_eq!(link.lists, 2, "listed again as after a reconnect");
        // Its UnitRemoved, a low serial of the new sender, hands the end on.
        removed(&mut link, SCOPE);
        assert_eq!(drain(&mut w, &mut link, &sink), [run_exited(15)]);
        assert_eq!((link.connects, link.spawns), (1, 0));
    }

    #[test]
    fn signals_sent_after_a_read_still_change_the_picture() {
        // The read of the new scope came between its inactive and its active: it found it not
        // started yet, and the active sent after the read attaches it.
        let (mut w, mut link, sink) = launched(vec![starting_unit()]);
        let mut starting = scope_show(SCOPE, 0, None);
        starting.active_state = "inactive".to_owned();
        link.mgr.set(starting);
        link.signal(ManagerEvent::New {
            unit: SCOPE.to_owned(),
        });
        link.signal(changed(SCOPE, Some("inactive"), None, None));
        step(&mut w, &mut link, &sink);
        assert_eq!(link.lists, 2, "the UnitNew was read");
        drain(&mut w, &mut link, &sink);
        assert_eq!(sink.runs().scope_of(UNIT), None, "not started yet");
        link.mgr.set(scope_show(SCOPE, 1001, None));
        link.signal(ManagerEvent::Changed {
            unit: SCOPE.to_owned(),
            change: UnitChange {
                active_state: Some("active".to_owned()),
                entered: Some(1001),
                ..UnitChange::default()
            },
        });
        ready(&mut link, true);
        drain(&mut w, &mut link, &sink);
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        // A failed seen after the scope was alive is its end: the held end goes on at once.
        assert!(deliver(&sink, run_exited(15), link.now()).held);
        link.signal(changed(SCOPE, Some("failed"), None, None));
        assert_eq!(drain(&mut w, &mut link, &sink), [run_exited(15)]);
        assert_eq!((link.lists, link.spawns), (2, 0));
    }

    #[test]
    fn the_listing_supersedes_the_signals_of_a_scope_gone_before_it() {
        // A scope of the app came and went between Subscribe and the listing's reply: its
        // signals, taken after the listing, are older than it; the run waits for its own scope,
        // and the stale UnitNew is not read again.
        let mut link = connected_link();
        link.mgr.set(unit_show(1000, None));
        let sink = Recorder::default();
        let mut w = UserWatch::new(USER);
        sink.runs().begin(UNIT, USER, APP, link.now());
        let early = "app-flatpak-net.supertuxkart.SuperTuxKart-17.scope";
        link.signal(ManagerEvent::New {
            unit: early.to_owned(),
        });
        link.signal(ManagerEvent::Changed {
            unit: early.to_owned(),
            change: UnitChange {
                active_state: Some("active".to_owned()),
                entered: Some(1001),
                ..UnitChange::default()
            },
        });
        link.signal(ManagerEvent::Removed {
            unit: early.to_owned(),
        });
        // The first round connects and lists: the scope is gone by then.
        step(&mut w, &mut link, &sink);
        assert!(drain(&mut w, &mut link, &sink).is_empty());
        assert_eq!(sink.runs().scope_of(UNIT), None);
        assert_eq!(link.lists, 1, "the stale UnitNew was not read");
        // The run's own scope is attached, and its end held as before.
        up(&mut link, scope_show(SCOPE, 1001, None));
        drain(&mut w, &mut link, &sink);
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        assert!(deliver(&sink, run_exited(0), link.now()).held);
    }

    #[test]
    fn without_the_link_a_deactivating_scope_holds_the_end_until_it_is_gone() {
        let (mut w, mut link, sink) =
            launched(vec![unit_show(1000, None), scope_show(SCOPE, 1001, None)]);
        link.can_connect = false;
        link.wakes.push_back(Wake::Lost);
        step(&mut w, &mut link, &sink);
        // The Stop: the unit ends and is gone, the scope is being stopped.
        assert!(deliver(&sink, run_exited(15), link.now()).held);
        link.mgr.gone(UNIT);
        let mut stopping = scope_show(SCOPE, 1001, None);
        stopping.active_state = "deactivating".to_owned();
        link.mgr.set(stopping);
        let looks = link.spawns;
        for _ in 0..5 {
            assert!(step(&mut w, &mut link, &sink).is_empty(), "still held");
        }
        assert!(link.spawns > looks, "looked at meanwhile");
        assert!(sink.runs().unit_ended(UNIT));
        let sent = gone_without_a_signal(&mut w, &mut link, &sink);
        assert_eq!(sent, [run_exited(15)]);
    }

    #[test]
    fn a_bus_call_that_never_answers_fails_at_its_limit() {
        // RUY-1250 review: a manager (or a bridge) that does not answer must not hold a user's
        // watch, and every held end with it, for good.
        let (done, result) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let answer = bounded(
                Duration::from_millis(50),
                future::pending::<zbus::Result<()>>(),
            );
            let _ = done.send(answer.is_err());
        });
        let failed = result
            .recv_timeout(Duration::from_secs(5))
            .unwrap_or_else(|_| panic!("the call never came back"));
        assert!(failed, "a call with no answer is an error");
        // An answer in time is the answer.
        assert_eq!(
            bounded(Duration::from_secs(5), async { Ok(7) }).ok(),
            Some(7)
        );
    }

    /// A handler that holds the service's shared thread until the test opens the gate, as `Freeze` does on
    /// `systemctl`.
    struct Held {
        entered: std::sync::mpsc::Sender<()>,
        gate: std::sync::Mutex<std::sync::mpsc::Receiver<()>>,
    }

    #[zbus::interface(name = "org.example.Held1")]
    impl Held {
        fn hold(&self) {
            let _ = self.entered.send(());
            let gate = self.gate.lock().unwrap_or_else(|e| e.into_inner());
            let _ = gate.recv_timeout(Duration::from_secs(30));
        }
    }

    /// The far end of the watch's connection: `Peer.Ping` is all it is asked.
    struct Manager;

    #[zbus::interface(name = "org.example.Manager1")]
    impl Manager {}

    #[test]
    fn a_handler_that_blocks_does_not_stop_the_watch_s_connection() {
        // RUY-2409: zbus 6 runs every connection built outside `zbus::block_on` on one thread.
        use ruya_contract_test::pair::served;
        const PATH: &str = "/org/example/Held1";
        const NAME: &str = "org.example.Held1";
        let limit = Duration::from_secs(5);
        let (entered, is_held) = std::sync::mpsc::channel();
        let (open, gate) = std::sync::mpsc::channel();
        let gate = std::sync::Mutex::new(gate);
        // The service's own connection, built as `main` builds it.
        let (_service, shell) = future::block_on(served(PATH, Held { entered, gate }));
        // The manager's, built as `UserLink::connect` builds it (its far end too: another process).
        let (_manager, link) =
            bounded(limit, async { Ok(served("/manager", Manager).await) }).unwrap();
        let holding = std::thread::spawn(move || {
            future::block_on(shell.call_method(None::<&str>, PATH, Some(NAME), "Hold", &()))
        });
        is_held.recv_timeout(limit).expect("the handler runs");
        let answer = bounded(
            limit,
            link.call_method(
                None::<&str>,
                "/manager",
                Some("org.freedesktop.DBus.Peer"),
                "Ping",
                &(),
            ),
        );
        open.send(()).expect("the handler waits");
        holding.join().expect("no panic").expect("answered");
        answer.expect("answered while the handler was held");
    }

    #[test]
    fn a_call_that_never_answers_drops_the_link_and_the_fallback_still_releases_the_held_end() {
        let (mut w, mut link, sink) =
            launched(vec![unit_show(1000, None), scope_show(SCOPE, 1001, None)]);
        assert_eq!(sink.runs().scope_of(UNIT).as_deref(), Some(SCOPE));
        // The manager stops answering; the hold reads the CPU at once and that call fails.
        link.stuck = true;
        link.can_connect = false;
        assert!(deliver(&sink, run_exited(0), link.now()).held);
        assert!(step(&mut w, &mut link, &sink).is_empty());
        assert_eq!(link.cpu_reads, 1);
        // The watch fell back: `systemctl show` looks, and the scope's end hands the end on.
        assert!(step(&mut w, &mut link, &sink).is_empty());
        assert_eq!(link.spawns, 1, "looked at without the connection");
        let sent = gone_without_a_signal(&mut w, &mut link, &sink);
        assert_eq!(sent, [run_exited(0)]);
    }

    #[test]
    fn drain_takes_every_queued_signal_in_order_without_waiting() {
        use futures_lite::stream;
        use zbus::Variant;
        // More than zbus's 64 a stream holds by default, and signals the watch does not read
        // (a job's) between them.
        let mut queued = Vec::new();
        for n in 0..200 {
            let unit = format!("app-flatpak-org.ruyaos.Racer-{n}.scope");
            queued.push(Ok(props_signal(
                &unit,
                "org.freedesktop.systemd1.Unit",
                HashMap::from([("ActiveState", Variant::from("active"))]),
            )));
            let job = Message::signal("/org/freedesktop/systemd1", MANAGER, "JobNew")
                .build(&())
                .unwrap_or_else(|e| panic!("{e}"));
            queued.push(Ok(job));
        }
        let mut open = stream::iter(queued.clone()).chain(stream::pending());
        let mut pending = VecDeque::new();
        assert!(
            super::drain(&mut open, &mut pending),
            "nothing more ready: the stream is open"
        );
        assert_eq!(pending.len(), 200);
        let first = |s: Option<&Signal>| match s.map(|s| &s.event) {
            Some(ManagerEvent::Changed { unit, .. }) => unit.clone(),
            other => panic!("{other:?}"),
        };
        // Each keeps the serial its message was sent with (RUY-1317).
        let serial_of = |m: &zbus::Result<Message>| match m {
            Ok(m) => m.primary_header().serial_num().get(),
            Err(e) => panic!("{e}"),
        };
        assert_eq!(
            pending.front().map(|s| s.serial),
            Some(serial_of(&queued[0]))
        );
        assert_eq!(
            pending.back().map(|s| s.serial),
            Some(serial_of(&queued[398]))
        );
        assert_eq!(
            first(pending.front()),
            "app-flatpak-org.ruyaos.Racer-0.scope"
        );
        assert_eq!(
            first(pending.back()),
            "app-flatpak-org.ruyaos.Racer-199.scope"
        );
        // A stream that ended is a lost connection, after what it held.
        let mut ended = stream::iter(queued);
        let mut pending = VecDeque::new();
        assert!(!super::drain(&mut ended, &mut pending));
        assert_eq!(pending.len(), 200);
    }

    #[test]
    fn the_end_of_a_run_pokes_its_watch_so_the_connection_closes_at_once() {
        // A run that ends before READY: its end passes at once, and nothing is left to follow.
        let (mut w, mut link, sink) = launched(vec![starting_unit()]);
        let started = UnitEvent::Started {
            unit: UNIT.to_owned(),
        };
        assert_eq!(
            deliver(&sink, started, link.now()),
            Delivered {
                held: false,
                poke: None
            }
        );
        assert_eq!(
            deliver(&sink, run_exited(0), link.now()),
            Delivered {
                held: false,
                poke: Some(USER.to_owned())
            }
        );
        assert!(!w.step(&mut link, &sink), "the poked watch ends at once");
        // An end of a unit nobody follows pokes nobody.
        assert_eq!(deliver(&sink, run_exited(0), link.now()).poke, None);
    }
}
