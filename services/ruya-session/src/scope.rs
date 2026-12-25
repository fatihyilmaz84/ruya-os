//! The Flatpak scope of a run (T-363). Pure: time comes in as `Instant`, the OS answers through
//! the `ShowUnit`s and the manager's signals the caller got (`follow::UserWatch`, `systemd.rs`).
//!
//! Two ways to know a user manager, one rule set (`look`), RUY-1250:
//!   - **events**, while the user's watch has its one connection to the manager: after each
//!     `Subscribe` one listing over the bus (`listing`, `on_listing`) is the picture of the runs'
//!     units and scopes, then the manager's `UnitNew` (the new unit read over the bus, `on_read`),
//!     `PropertiesChanged` and `UnitRemoved` keep it (`on_manager_event`), and every change is
//!     judged at once. A read supersedes the signals of the units it covered that were sent
//!     before its reply (`follow::Serial`, `Picture::superseded`, RUY-1317): the picture never
//!     goes back to an older state, so a scope is gone only at its `UnitRemoved` or at an
//!     `inactive`/`failed` sent after it was seen alive. What has no signal is timed
//!     (`next_deadline`, `tick`): the identify window,
//!     a child's grace, the next probe of an undecided scope, and the CPU (`CPUUsageNSec` sends no
//!     change), read over the bus every `CPU_EVERY` and at once when an end is held (`cpu_due`,
//!     `on_cpu`). No process is started for it;
//!   - **looks**, only while that connection is down (`link_lost`): `plan` and `apply` with a
//!     `systemctl show`, at the pace below.
//!
//! `flatpak run <app>` moves itself into its own `app-flatpak-<app>-<n>.scope` in the user's
//! manager and starts the sandbox there, outside our `ruya-app-*` unit (the unit's accounting
//! showed 28 ms of CPU for a 45 minute game, T-355). A run is therefore two things: the unit
//! (the `flatpak run` front end, whose end the rest of the service already reports) and the
//! scope (where the game really is).
//!
//! `RunScopes` knows every run the spawner started or adopted. It
//!   - identifies the run exactly (RUY-1495, ADR-048 A15.3 and A15.6): app-run says `READY=1`
//!     with `STATUS=instance=<id>`, so the unit's `StatusText` (read with its other properties,
//!     and from the Service interface's change signal) names the instance, and the run attaches
//!     that instance's scope, `instance_scope(app, id)`, and no other (`Run::identify`). Nothing
//!     is judged before the unit is `active` (READY; the unit's `TimeoutStartSec` bounds that);
//!     the first look that sees it active starts `IDENTIFY_WINDOW`. A malformed id stops the run
//!     at once, no id or an instance scope that is not active by the end of the window stops it
//!     then (`take_stops`, `stopped`): its end, held until the stop has run, is an `ExecFailed`
//!     (`launch-failed`). Launched and adopted units go the same way; without the connection
//!     such a run is looked at every second;
//!   - reads the CPU of the unit and of every scope of the app that started after it (`cpu_nsec`;
//!     the sum is the run's usage, kept after a scope has gone);
//!   - holds the unit's end (`on_unit_event`) while the scope lives, and hands it on when the
//!     scope is gone, so a run ends when **both** are gone; a held end is handed on at the scope's
//!     `UnitRemoved` (or its `inactive`/`failed`), and without the connection the scope is looked
//!     at every second while an end is held (`ATTACH_EVERY`), so a `Stop` that needed the kill
//!     ends well inside the wait of the `Launch` after it. That held end governs Stop and Kill
//!     only, never the launch record;
//!   - reports the launch's end once (`UnitEvent::LaunchEnded`, `take_launch_ends`; ADR-048 A15
//!     amendment e, RUY-1630) at the first of the unit's end and the attached scope's end (its
//!     `UnitRemoved`, an `inactive`/`failed`, or `MAX_MISSES` failed looks): a process joined into
//!     the scope can keep the scope alive after the game has quit, and the record must not outlive
//!     the run. Only a run that attached reports it, adopted ones too; one whose record was
//!     refused does not (its `Ended` ends a record that landed late);
//!   - reports an attached scope that is gone while its unit lives (nothing held) once, as
//!     `UnitEvent::ScopeGone`, after the run's children's ends (ADR-052, RUY-1551): a frozen run
//!     ended from outside cannot end by itself, so the core thaws it. Only a look that saw the
//!     scope go reports it; `MAX_MISSES` failed looks do not (no manager to thaw anything);
//!   - names the attached scope (`scope_of`, for a freeze, T-165);
//!   - asks for the app's leftover scopes to be cleared when the run's end is handed on
//!     (`take_sweeps`, T-435). A run can have more than one scope: an Electron app's sandboxed
//!     zygote is started through the Flatpak portal (zypak, `flatpak-spawn --sandbox`), which
//!     makes a second `app-flatpak-<app>-<n>.scope` in the same second. The run attaches only its
//!     own instance's scope; the zygote's is counted (`cpu_nsec`) and named in `take_ended`, but
//!     never attached. `Stop` and the kill name every scope of the app, listed first and kept by
//!     exact name (`spawner::app_scopes`, `control_command`), and the end of a run stops what is
//!     left and clears the `failed` state of a scope systemd had to kill, so nothing stays
//!     listed.
//!
//!
//! A run whose app has `children = steam` in the image's app table (`follow_children`, ADR-041,
//! RUY-1052) has child instances, one per Steam game:
//!   - every new scope of the app other than the attached one is probed (`take_probes`; the
//!     caller runs `steam-probe` as the profile user and hands the verdict back with `probed`); a
//!     scope whose probe names game G is one of child G's, every other scope is the parent's. A
//!     scope probed before its sandbox started is undecided and probed again at the next looks,
//!     at most `MAX_PROBES` times in all, then it is the parent's; a decided scope is never probed
//!     again;
//!   - child G starts with its first scope (`UnitEvent::ChildStarted`, named by
//!     `spawner::child_name`) and keeps every later scope of G (a launcher handing over);
//!   - it ends (`UnitEvent::Exited` of the child's name, code 0) when none of its scopes has
//!     existed for `CHILD_GRACE` and no probe of the run is still out, or at once when the run's
//!     attached scope is gone: a parent's end ends its children first, before the run's own end
//!     is handed on;
//!   - a game's scope is seen at its `UnitNew` and its end at its `UnitRemoved`, the child's end
//!     `CHILD_GRACE` later; without the connection such a run is looked at every second
//!     (`ATTACH_EVERY`) while its scope lives, so a game's start is seen within a second and its
//!     end within `CHILD_GRACE` and a second; an undecided scope is probed again a second after
//!     its last probe, never at every event;
//!   - `child`, `child_of_scope` and `child_scopes` name what a Stop, Freeze, Thaw, Kill and
//!     `InstanceOfPid` of a child reach, and what the freeze of a parent's own scopes leaves out.
//!
//! One round without the connection is `plan` (what to ask the user's manager), the caller's
//! `systemctl show`, and `apply` (the answer). Nothing here starts a process or waits.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::time::{Duration, Instant};

use crate::app_run::{parse_launch_failed, parse_status};
use crate::follow::{ManagerEvent, Read, Serial, Signal};
use crate::spawner::{child_name, scope_pattern, ShowUnit, StopBy, UnitEvent};
use crate::steam_probe::Verdict;
use ruya_flatpak::scope::{instance_scope, is_app_scope};

/// How often a run without a scope is looked at (without the connection), and how long after its
/// last probe an undecided scope is probed again.
pub const ATTACH_EVERY: Duration = Duration::from_secs(1);
/// How long after its READY (the first look that saw its unit `active`) a run has to name its
/// instance in the unit's `StatusText` and for that instance's scope to be active; then it is
/// stopped (RUY-1495). `ActiveState` and `StatusText` come in two changes of the same moment, and
/// the scope's own signals and read may come a moment after them. Before READY nothing is judged:
/// the unit's `TimeoutStartSec` (`app_run::START_TIMEOUT_SECS`) bounds that phase.
pub const IDENTIFY_WINDOW: Duration = Duration::from_secs(5);
/// How often an attached scope is looked at without the connection.
pub const WATCH_EVERY: Duration = Duration::from_secs(5);
/// How often the CPU of a user's runs is read over the connection (`cpu_due`): `CPUUsageNSec`
/// sends no change signal. As often as the looks without the connection read it.
pub const CPU_EVERY: Duration = Duration::from_secs(5);
/// Failed looks in a row after which a scope is taken to be gone (its manager is gone).
pub const MAX_MISSES: u32 = 5;
/// A child instance ends when none of its scopes has existed for this long (ADR-041 point 5): a
/// launcher that hands over to the game in a new scope stays one child.
pub const CHILD_GRACE: Duration = Duration::from_secs(3);
/// How often one scope is probed while it stays undecided (its sandbox not started yet, about
/// 130 ms after the scope on the Dell); then it is the parent's. One look a second.
pub const MAX_PROBES: u32 = 5;

/// A scope of a `children` run to probe (`take_probes`): `steam-probe <scope>` as `user`, the
/// answer back through `probed`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProbeRequest {
    pub unit: String,
    pub user: String,
    pub scope: String,
}

/// What the control of a child instance reaches (`child`): its own scopes in `user`'s manager.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChildScopes {
    pub user: String,
    pub app_id: String,
    pub scopes: Vec<String>,
}

/// One child instance of a run: a Steam game.
#[derive(Debug)]
struct Kid {
    name: String,
    /// Its scopes that were alive at the last look.
    scopes: BTreeSet<String>,
    /// Since when it has had no scope.
    gone_since: Option<Instant>,
}

/// One `systemctl show` or bus listing to make: these units (names and patterns) in `user`'s
/// manager.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Query {
    pub user: String,
    pub names: Vec<String>,
    /// The apps every scope of which `names` asks for (by its pattern, `scope_pattern`): a
    /// listing covers those scopes too, the ones it did not find among them (`on_read`).
    pub apps: Vec<String>,
}

/// A run that could not be identified (RUY-1495): its stop is to run (`Due`, `take_stops`) or has
/// run (`Done`, `stopped`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Stopping {
    Due,
    Done,
}

/// What the core asks of a run's unit and scopes (`Spawner::stop`, `Spawner::kill`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ask {
    Stop(StopBy),
    Kill,
}

#[derive(Debug)]
struct Run {
    user: String,
    app_id: String,
    /// The attached scope: the instance scope, once it is active.
    scope: Option<String>,
    /// The scope of the instance the unit's `StatusText` names (`app_run::parse_status`,
    /// `instance_scope`), once read: the one scope the run attaches.
    instance: Option<String>,
    /// When the identify window ends (`IDENTIFY_WINDOW` after the first look that saw the unit
    /// active); `None` before READY.
    identify_by: Option<Instant>,
    /// A look knew `instance` while that scope was not active yet: the attach was not at READY.
    waited: bool,
    /// The run could not be identified and is stopped; its end is `ExecFailed`.
    unidentified: Option<Stopping>,
    /// The scope has gone (or never was): nothing is held for it any more.
    done: bool,
    /// Platform1 may hold the run's launch record: open from the attach (`Identified`) until
    /// its end is reported once (`close_record`, ADR-048 A15 amendment e).
    record: bool,
    unit_cpu: Option<u64>,
    /// The highest CPU reading of every scope of the app that started after the unit (the
    /// attached one, the portal's, a game's subsandbox), kept after a scope has ended.
    scope_cpu: BTreeMap<String, u64>,
    /// Every live scope of the app that started after the unit, as a look saw it (the same as
    /// `scope_cpu`'s, whether or not its CPU was readable), kept after it has gone: the scopes
    /// Platform1 is told have ended when the run's end is handed on (`take_ended`).
    seen: BTreeSet<String>,
    /// The unit's end, kept until the scope is gone and no command is out (`release`).
    held: Option<UnitEvent>,
    /// The Stops and Kills of the run that still run (`command`, `command_done`).
    commands: u32,
    /// A Stop or Kill whose listing found no scope (RUY-2097): the scope that shows up is asked the
    /// same (`ask_late`).
    late: Option<Ask>,
    /// The last Stop was the player's or the shell's (`StopBy::Player`).
    by_player: bool,
    /// See `RunScopes::has_x_server`.
    x_server: bool,
    next_at: Instant,
    misses: u32,
    /// Is a look in flight (between `plan` and `apply`)?
    queried: bool,
    /// The app has child instances (`follow_children`).
    children: bool,
    /// The live scopes of a `children` run that were probed: `Some(G)` child G's, `None` the
    /// parent's. A scope is probed once.
    sorted: BTreeMap<String, Option<String>>,
    /// The scopes whose probe is out: when each became active (unix seconds) and whether it was
    /// frozen, for the child it may start, and when the probe was asked.
    probing: BTreeMap<String, (i64, bool, Instant)>,
    /// The live scopes that were probed undecided, with how often and when they are probed again
    /// (a second after the last probe, `ATTACH_EVERY`).
    undecided: BTreeMap<String, (u32, Instant)>,
    /// The child instances, by Steam app id.
    kids: BTreeMap<String, Kid>,
    /// The code a `.play` launcher left when it could not start the game, from the unit's
    /// `StatusText` (`app_run::parse_launch_failed`, ADR-060): the run's `Exited` carries it.
    launch_failed: Option<String>,
}

impl Run {
    /// The run's own end `event` with the launcher's code the run keeps, if any (ADR-060).
    fn coded(&self, mut event: UnitEvent) -> UnitEvent {
        if let UnitEvent::Exited { launch_failed, .. } = &mut event {
            if launch_failed.is_none() {
                launch_failed.clone_from(&self.launch_failed);
            }
        }
        event
    }

    /// The run `unit` is to be stopped as a failed launch (one that could not be identified,
    /// RUY-1495, or whose launch record was refused, RUY-1455): it is done, its stop is queued
    /// for `take_stops`, and its end is handed on as `ExecFailed` once `stopped` reports it.
    fn stop_as_failed(&mut self, unit: &str, stops: &mut Vec<Stop>) {
        self.done = true;
        // A refused record is no record: its `Ended` ends one that landed late.
        self.record = false;
        self.unidentified = Some(Stopping::Due);
        stops.push(Stop {
            unit: unit.to_owned(),
            user: self.user.clone(),
            app_id: self.app_id.clone(),
        });
    }

    /// The launch's end, at the first of the run's unit ending and its scope ending (ADR-048 A15
    /// amendment e, RUY-1630): a process joined into the scope can keep the scope alive after the
    /// game quit, and a record must not outlive the run. `LaunchEnded` once per attached run;
    /// `None` when it was reported already or the run never attached.
    fn close_record(&mut self, unit: &str) -> Option<UnitEvent> {
        if !std::mem::take(&mut self.record) {
            return None;
        }
        Some(UnitEvent::LaunchEnded {
            unit: unit.to_owned(),
            scope: self.scope.clone()?,
        })
    }

    /// The Stop or Kill that waits for a scope (`late`), for the live `scopes`, if any: once.
    fn ask_late(&mut self, unit: &str, scopes: Vec<String>) -> Option<Late> {
        if scopes.is_empty() {
            return None;
        }
        let ask = self.late.take()?;
        Some(Late {
            unit: unit.to_owned(),
            user: self.user.clone(),
            app_id: self.app_id.clone(),
            scopes,
            ask,
        })
    }

    /// Does a live scope keep the run alive?
    fn attached(&self) -> bool {
        self.scope.is_some() && !self.done
    }

    /// The attach of a run with no scope yet (RUY-1495), on what its manager said (`shows`): the
    /// unit's `StatusText` names the instance (`app_run::parse_status`), and the run attaches
    /// that instance's scope (`instance_scope`) and no other. Nothing is judged before the unit
    /// is `active` (a notify unit is active at app-run's READY); the first look that sees it
    /// active starts `IDENTIFY_WINDOW`. Returns why the run is to be stopped: a malformed id at
    /// once, no id or a scope that is not active only at the end of the window.
    fn identify(&mut self, unit: &str, shows: &[ShowUnit], now: Instant) -> Option<&'static str> {
        self.next_at = now + ATTACH_EVERY;
        let Some(show) = shows
            .iter()
            .find(|s| s.id == unit && s.active_state == "active")
        else {
            // Before READY, or on its way out after it (its end comes next, as it is): nothing is
            // judged, and a window that ran out is not timed again (`next_deadline`).
            self.identify_by = self.identify_by.filter(|by| now < *by);
            return None;
        };
        let by = *self.identify_by.get_or_insert(now + IDENTIFY_WINDOW);
        let name = match &self.instance {
            Some(name) => name.clone(),
            // `ActiveState` and `StatusText` come in two changes: none yet is normal for a moment.
            None if show.status_text.is_empty() => {
                return (now >= by).then_some("no instance id");
            }
            // app-run told a `.play` launcher's code (ADR-060): the run is on its way out, and its
            // end comes next, as it is.
            None if parse_launch_failed(&show.status_text).is_some() => return None,
            None => {
                let named =
                    parse_status(&show.status_text).and_then(|id| instance_scope(&self.app_id, id));
                let Some(name) = named else {
                    return Some("malformed instance id");
                };
                self.instance = Some(name.clone());
                name
            }
        };
        if shows.iter().any(|s| s.id == name && s.alive()) {
            let when = if self.waited {
                "not yet active"
            } else {
                "active"
            };
            eprintln!("ruya-session: {unit}: attached {name} ({when} at READY)");
            self.scope = Some(name);
            self.next_at = now + WATCH_EVERY;
            return None;
        }
        self.waited = true;
        (now >= by).then_some("instance scope not active")
    }

    /// Ends every child (the run's attached scope is gone, or its manager is): their `Exited`s, in
    /// the order of their app ids.
    fn end_kids(&mut self, released: &mut Vec<UnitEvent>) {
        for (_, kid) in std::mem::take(&mut self.kids) {
            released.push(child_end(&kid.name));
        }
        self.probing.clear();
        self.undecided.clear();
    }

    /// The unit's CPU and that of every scope read so far; `None` when nothing was readable.
    fn cpu(&self) -> Option<u64> {
        if self.unit_cpu.is_none() && self.scope_cpu.is_empty() {
            return None;
        }
        Some(
            self.scope_cpu
                .values()
                .fold(self.unit_cpu.unwrap_or(0), |sum, cpu| {
                    sum.saturating_add(*cpu)
                }),
        )
    }
}

/// A run has ended: every scope of `app_id` left in `user`'s manager is to be stopped and its
/// `failed` state cleared (`spawner::sweep_commands`), and what its X server left removed, before
/// the end reaches the core, so a relaunch can never be caught by it. One app runs once per profile user, so the app's scopes
/// in that manager all belong to the run that ended.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sweep {
    pub user: String,
    pub app_id: String,
    /// The run ended after a Stop of the player: a scope of which nothing runs yet is ended
    /// without a SIGTERM (`stop_setup`).
    pub by_player: bool,
    /// The run may have left the files of its private X server (`RunScopes::has_x_server`):
    /// `x11-cleanup` removes them.
    pub x_server: bool,
}

/// The scopes of a run that showed up after its Stop or Kill had listed them (RUY-2097): the same
/// is asked of them, by exact name and never of the unit, which that command reached.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Late {
    pub unit: String,
    pub user: String,
    pub app_id: String,
    pub scopes: Vec<String>,
    pub ask: Ask,
}

/// A run that could not be identified (RUY-1495): its unit and every scope of its app are to be
/// stopped (`spawner::control_command` with the stop verb, every scope listed first), by the
/// watch's own thread, before the run's end is handed on (`RunScopes::stopped`): unit names are
/// fixed per user and app, so a later stop would reach a relaunch.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Stop {
    pub unit: String,
    pub user: String,
    pub app_id: String,
}

/// Is `unit` a followed run's own unit or a scope of its app, in `user`'s manager?
fn concerns(runs: &HashMap<String, Run>, user: &str, unit: &str) -> bool {
    runs.iter()
        .any(|(u, r)| r.user == user && !r.done && (u == unit || is_app_scope(&r.app_id, unit)))
}

/// The live scopes of the run `unit` of `app_id` among `shows`.
fn own_scopes<'a>(
    unit: &str,
    app_id: &str,
    shows: impl Iterator<Item = &'a ShowUnit> + Clone,
) -> Vec<&'a ShowUnit> {
    let entered = shows
        .clone()
        .find(|s| s.id == unit)
        .map_or(0, |s| s.entered);
    shows
        .filter(|s| is_app_scope(app_id, &s.id) && s.alive())
        // A scope is made after the unit started. A second of slack: the timestamps
        // are whole seconds.
        .filter(|s| entered == 0 || s.entered + 1 >= entered)
        .collect()
}

/// The names of `scopes`, each once (an answer has a scope twice that was asked for by its name and
/// by the pattern).
fn scope_names(scopes: &[&ShowUnit]) -> Vec<String> {
    let names: BTreeSet<&String> = scopes.iter().map(|s| &s.id).collect();
    names.into_iter().cloned().collect()
}

/// The end of a child instance as the core takes it: an `Exited` of its name.
fn child_end(name: &str) -> UnitEvent {
    UnitEvent::Exited {
        unit: name.to_owned(),
        code: 0,
        signaled: false,
        launch_failed: None,
    }
}

/// What one user's manager said last about the units and scopes of that user's runs, while the
/// user's watch has its connection (RUY-1250): the listing after `Subscribe`, kept by the signals.
#[derive(Debug)]
struct Picture {
    units: BTreeMap<String, ShowUnit>,
    /// The serial of the last read that covered each unit by its name (`on_read`).
    read: BTreeMap<String, Serial>,
    /// The serial of the last read that covered every scope of each app (by its pattern).
    listed: BTreeMap<String, Serial>,
    /// The manager's connection (unique bus name) those serials are of; empty before the first.
    sender: String,
    /// When the CPU is read next (`cpu_due`).
    cpu_at: Instant,
}

impl Picture {
    /// Was this signal of `unit` sent before the reply of a read that covered the unit? Then the
    /// read said all of it already, and later (RUY-1317): a `PropertiesChanged` `inactive` queued
    /// while the read of a new scope found it active is not its end. `read` and `listed` hold
    /// serials of `sender` only, and every signal's sender is followed first (`on_sender`), so
    /// serials of two manager connections are never compared (`follow::Serial`).
    fn superseded(&self, unit: &str, signal: &Signal) -> bool {
        let serial = signal.serial;
        self.read.get(unit).is_some_and(|at| serial < *at)
            || self
                .listed
                .iter()
                .any(|(app, at)| serial < *at && is_app_scope(app, unit))
    }

    /// Messages of `sender` follow: when it is not the sender so far, what that one's reads
    /// covered is dropped. True when there was such a sender (the manager's connection changed).
    fn follow_sender(&mut self, sender: &str) -> bool {
        if self.sender == sender {
            return false;
        }
        let changed = !self.sender.is_empty();
        self.read.clear();
        self.listed.clear();
        sender.clone_into(&mut self.sender);
        changed
    }
}

#[derive(Debug, Default)]
pub struct RunScopes {
    runs: HashMap<String, Run>,
    /// The scopes of each run whose end was handed on, by unit, until the core takes them
    /// (`take_ended`); one entry per unit name, so a run of the same app replaces it.
    ended: HashMap<String, Vec<String>>,
    sweeps: Vec<Sweep>,
    stops: Vec<Stop>,
    late: Vec<Late>,
    probes: Vec<ProbeRequest>,
    /// The launch ends (`LaunchEnded`) since the last `take_launch_ends`, in order.
    launch_ends: Vec<UnitEvent>,
    /// The users whose manager is followed by its signals, and what it said.
    pictures: HashMap<String, Picture>,
}

impl RunScopes {
    pub fn new() -> Self {
        Self::default()
    }

    /// A run began (started by us, or adopted at start-up). `unit` is its `ruya-app-*` unit.
    pub fn begin(&mut self, unit: &str, user: &str, app_id: &str, now: Instant) {
        // Scopes of an earlier run of the unit that the core never took are not this run's.
        self.ended.remove(unit);
        self.runs.insert(
            unit.to_owned(),
            Run {
                user: user.to_owned(),
                app_id: app_id.to_owned(),
                scope: None,
                instance: None,
                identify_by: None,
                waited: false,
                unidentified: None,
                done: false,
                record: false,
                unit_cpu: None,
                scope_cpu: BTreeMap::new(),
                seen: BTreeSet::new(),
                held: None,
                commands: 0,
                late: None,
                by_player: false,
                x_server: false,
                next_at: now,
                misses: 0,
                queried: false,
                children: false,
                sorted: BTreeMap::new(),
                probing: BTreeMap::new(),
                undecided: BTreeMap::new(),
                kids: BTreeMap::new(),
                launch_failed: None,
            },
        );
    }

    /// The run's app has child instances (the app table's `children = steam`, ADR-041): its new
    /// scopes other than the attached one are probed from now on.
    pub fn follow_children(&mut self, unit: &str) {
        if let Some(run) = self.runs.get_mut(unit) {
            run.children = true;
        }
    }

    /// The run has a private X server (X11 mode), or may have one (an adopted run, whose mode is
    /// not known here): its sweep cleans up after it (`Sweep::x_server`, RUY-2311).
    pub fn has_x_server(&mut self, unit: &str) {
        if let Some(run) = self.runs.get_mut(unit) {
            run.x_server = true;
        }
    }

    /// The probes `apply` asked for since the last call, in order.
    pub fn take_probes(&mut self) -> Vec<ProbeRequest> {
        std::mem::take(&mut self.probes)
    }

    /// The verdict of a probe of `take_probes` (`steam_probe::parse_answer`). A scope of a new
    /// game starts its child (`ChildStarted`); one of a running child joins it; the parent's is
    /// sorted for good; an undecided one is probed again at the next look, until its
    /// `MAX_PROBES`th undecided verdict makes it the parent's. Nothing for a run whose scope has
    /// gone meanwhile.
    pub fn probed(&mut self, unit: &str, scope: &str, verdict: Verdict) -> Option<UnitEvent> {
        let run = self.runs.get_mut(unit).filter(|r| !r.done)?;
        let (started, frozen, asked) = run.probing.remove(scope)?;
        let tries = run.undecided.remove(scope).map_or(0, |(n, _)| n) + 1;
        let game = match verdict {
            Verdict::Undecided if tries < MAX_PROBES => {
                run.undecided
                    .insert(scope.to_owned(), (tries, asked + ATTACH_EVERY));
                return None;
            }
            Verdict::Undecided => {
                eprintln!(
                    "ruya-session: {unit}: {scope} still undecided after {tries} probes, Steam's"
                );
                None
            }
            Verdict::Parent => None,
            Verdict::Game(appid) => Some(appid),
        };
        run.sorted.insert(scope.to_owned(), game.clone());
        let appid = game?;
        if let Some(kid) = run.kids.get_mut(&appid) {
            kid.scopes.insert(scope.to_owned());
            kid.gone_since = None;
            return None;
        }
        let name = child_name(unit, &appid);
        eprintln!("ruya-session: {unit}: {scope} is steam:{appid}, child {name}");
        run.kids.insert(
            appid.clone(),
            Kid {
                name: name.clone(),
                scopes: BTreeSet::from([scope.to_owned()]),
                gone_since: None,
            },
        );
        Some(UnitEvent::ChildStarted {
            parent: unit.to_owned(),
            child: name,
            appid,
            started,
            frozen,
        })
    }

    /// The child instance `name`: its user, its app and the scopes it had at the last look.
    pub fn child(&self, name: &str) -> Option<ChildScopes> {
        self.runs.values().find_map(|run| {
            let kid = run.kids.values().find(|k| k.name == name)?;
            Some(ChildScopes {
                user: run.user.clone(),
                app_id: run.app_id.clone(),
                scopes: kid.scopes.iter().cloned().collect(),
            })
        })
    }

    /// The child instance one of whose scopes is `scope` in `user`'s manager.
    pub fn child_of_scope(&self, user: &str, scope: &str) -> Option<String> {
        self.runs
            .values()
            .filter(|run| run.user == user)
            .flat_map(|run| run.kids.values())
            .find(|kid| kid.scopes.contains(scope))
            .map(|kid| kid.name.clone())
    }

    /// Every scope of every child of the run `unit`: what a freeze of the parent's own scopes
    /// leaves out (ADR-041 point 7).
    pub fn child_scopes(&self, unit: &str) -> Vec<String> {
        self.runs
            .get(unit)
            .map(|run| {
                run.kids
                    .values()
                    .flat_map(|k| k.scopes.iter().cloned())
                    .collect()
            })
            .unwrap_or_default()
    }

    /// The sweeps of the runs whose end was handed on since the last call (`on_unit_event`,
    /// `apply`), in that order. The caller runs them before it hands the ends on.
    pub fn take_sweeps(&mut self) -> Vec<Sweep> {
        std::mem::take(&mut self.sweeps)
    }

    /// The launch ends since the last call (`UnitEvent::LaunchEnded`, `close_record`), in order:
    /// the caller hands them on before the ends it was given with them, so Platform1 hears
    /// `EndLaunch` ahead of the run's `ended`.
    pub fn take_launch_ends(&mut self) -> Vec<UnitEvent> {
        std::mem::take(&mut self.launch_ends)
    }

    /// The runs judged unidentified since the last call (`look`), in that order. The caller stops
    /// each (`Stop`) and then calls `stopped`.
    pub fn take_stops(&mut self) -> Vec<Stop> {
        std::mem::take(&mut self.stops)
    }

    /// The stop of the unidentified run `unit` has run (`take_stops`): its end, when the unit has
    /// ended meanwhile, is handed on now (`ExecFailed`, with a sweep); a later end passes at once.
    pub fn stopped(&mut self, unit: &str) -> Option<UnitEvent> {
        let run = self.runs.get_mut(unit)?;
        if run.unidentified != Some(Stopping::Due) {
            return None;
        }
        run.unidentified = Some(Stopping::Done);
        self.release(unit)
    }

    /// The held end of the run `unit`, when nothing keeps it any more: its scope is gone (or it
    /// never had one), and no stop or kill of it still runs. Unit names are fixed per user and app,
    /// so a command that outlived its run would reach the relaunch.
    fn release(&mut self, unit: &str) -> Option<UnitEvent> {
        let run = self.runs.get_mut(unit)?;
        if run.attached() || run.commands > 0 || run.unidentified == Some(Stopping::Due) {
            return None;
        }
        let event = run.held.take()?;
        self.end_run(unit);
        Some(event)
    }

    /// A Stop or Kill of the run `unit` begins: called before it lists the app's scopes, then
    /// `command_listed`, and `command_done` once it has run.
    pub fn command(&mut self, unit: &str, ask: Ask) {
        let Some(run) = self.runs.get_mut(unit) else {
            return;
        };
        run.commands += 1;
        if let Ask::Stop(by) = ask {
            run.by_player = by == StopBy::Player;
        }
    }

    /// The command of `command` has listed the app's scopes, and `found` one to name. When it found
    /// none, `ask` waits for the scope that is just starting (`take_late`): the one a look has seen
    /// since the listing, or the first one a look sees (RUY-2097).
    pub fn command_listed(&mut self, unit: &str, ask: Ask, found: bool) {
        let Some(run) = self.runs.get_mut(unit) else {
            return;
        };
        run.late = (!found).then_some(ask);
        let seen = match self.pictures.get(&run.user) {
            Some(p) => scope_names(&own_scopes(unit, &run.app_id, p.units.values())),
            None => run.scope.iter().filter(|_| !run.done).cloned().collect(),
        };
        self.late.extend(run.ask_late(unit, seen));
    }

    /// The command of `command` has run: the run's end, when it waited only for that.
    pub fn command_done(&mut self, unit: &str) -> Option<UnitEvent> {
        let run = self.runs.get_mut(unit)?;
        run.commands = run.commands.saturating_sub(1);
        self.release(unit)
    }

    /// The scopes that came too late for their run's Stop or Kill since the last call.
    pub fn take_late(&mut self) -> Vec<Late> {
        std::mem::take(&mut self.late)
    }

    /// Platform1 refused the launch record of the identified run `unit` (RUY-1455): it goes the
    /// way of a run that could not be identified (`take_stops`, `stopped`), so its end is
    /// `ExecFailed` (`launch-failed`) and is handed on only after the stop has run. Its scope is
    /// no longer followed (the stop names every scope of the app). A ROM run has no children.
    /// The user whose watch is to settle it now; `None` when the run is not followed, has
    /// ended, or is being stopped so already.
    pub fn refuse(&mut self, unit: &str) -> Option<String> {
        let run = self.runs.get_mut(unit)?;
        if run.done || run.unidentified.is_some() {
            return None;
        }
        eprintln!("ruya-session: {unit}: its launch record was refused, stopped");
        // A unit that ended while its scope lives: its held end is a failed launch too.
        if run.held.is_some() {
            run.held = Some(UnitEvent::ExecFailed {
                unit: unit.to_owned(),
            });
        }
        run.stop_as_failed(unit, &mut self.stops);
        Some(run.user.clone())
    }

    /// The scopes the run `unit` had, once its end was handed on (`Spawner::ended_scopes`):
    /// taken, so a second call answers none.
    pub fn take_ended(&mut self, unit: &str) -> Vec<String> {
        self.ended.remove(unit).unwrap_or_default()
    }

    /// A run's end is handed on: it is forgotten, its scopes are kept for `take_ended`, and its
    /// app's leftover scopes are to go.
    fn end_run(&mut self, unit: &str) {
        if let Some(run) = self.runs.remove(unit) {
            self.prune(&run.user);
            self.ended
                .insert(unit.to_owned(), run.seen.iter().cloned().collect());
            self.sweeps.push(Sweep {
                user: run.user,
                app_id: run.app_id,
                by_player: run.by_player,
                x_server: run.x_server,
            });
        }
    }

    /// The profile user of the followed run `unit`.
    pub fn user_of(&self, unit: &str) -> Option<String> {
        self.runs.get(unit).map(|r| r.user.clone())
    }

    /// The run is not followed any more (its start failed before anything ran).
    pub fn forget(&mut self, unit: &str) {
        if let Some(run) = self.runs.remove(unit) {
            self.prune(&run.user);
        }
    }

    /// The picture of `user` keeps only what a followed run still cares about: the scopes of a
    /// run that ended are swept, and their later signals concern nobody, so a relaunch of the
    /// app must not find them in it.
    fn prune(&mut self, user: &str) {
        let Some(picture) = self.pictures.get_mut(user) else {
            return;
        };
        picture
            .units
            .retain(|unit, _| concerns(&self.runs, user, unit));
        picture
            .read
            .retain(|unit, _| concerns(&self.runs, user, unit));
        picture.listed.retain(|app, _| {
            self.runs
                .values()
                .any(|r| r.user == user && !r.done && r.app_id == *app)
        });
    }

    /// The scope the run follows: `None` before one is attached and after it has gone. `Stop`
    /// and the kill do not use it (they name every scope of the app, T-435).
    pub fn scope_of(&self, unit: &str) -> Option<String> {
        self.runs
            .get(unit)
            .filter(|r| r.attached())
            .and_then(|r| r.scope.clone())
    }

    /// Has the run's unit ended while its scope still holds the run (its end is held)? Then the
    /// kill names the scopes only (`spawner::kill_target`, RUY-736).
    pub fn unit_ended(&self, unit: &str) -> bool {
        self.runs.get(unit).is_some_and(|r| r.held.is_some())
    }

    /// CPU time of the run so far, in nanoseconds: the unit's and every scope's together. A
    /// scope's last reading stays after it has gone. `None` when nothing was readable.
    pub fn cpu_nsec(&self, unit: &str) -> Option<u64> {
        self.runs.get(unit).and_then(Run::cpu)
    }

    /// An event of a unit on its way to the core. `Started` and the events of units without a
    /// live scope pass; the end of a unit whose scope still lives is kept (`None`) until `apply`
    /// sees the scope go, and one whose stop still runs until that has run (`release`).
    pub fn on_unit_event(&mut self, event: UnitEvent, now: Instant) -> Option<UnitEvent> {
        let unit = match &event {
            UnitEvent::Exited { unit, .. } | UnitEvent::ExecFailed { unit } => unit.clone(),
            UnitEvent::Started { .. }
            | UnitEvent::ChildStarted { .. }
            | UnitEvent::Identified { .. }
            | UnitEvent::LaunchEnded { .. }
            | UnitEvent::ScopeGone { .. } => return Some(event),
        };
        let Some(run) = self.runs.get_mut(&unit) else {
            return Some(event);
        };
        let event = if run.unidentified.is_some() {
            // The launch failed (RUY-1495): `launch-failed` for the core, whatever the stop made
            // the unit end with.
            UnitEvent::ExecFailed { unit: unit.clone() }
        } else {
            run.coded(event)
        };
        run.held.get_or_insert(event);
        if run.attached() {
            // The unit ended first: the launch has ended, whatever keeps the scope alive.
            self.launch_ends.extend(run.close_record(&unit));
            // The scope is looked at every second from now on, not every `WATCH_EVERY`: a `Stop`
            // that needed the kill (a Force quit) must end inside `LAUNCH_WAIT`, or the launch
            // after it answers "already-running". With the connection its `UnitRemoved` hands the
            // end on; the CPU is read at once, the last reading before the scope goes.
            run.next_at = run.next_at.min(now + ATTACH_EVERY);
            if let Some(picture) = self.pictures.get_mut(&run.user) {
                picture.cpu_at = picture.cpu_at.min(now);
            }
        }
        self.release(&unit)
    }

    /// The runs of `user` still followed (their scope not gone), by unit name.
    fn live_units(&self, user: &str) -> Vec<String> {
        let mut units: Vec<String> = self
            .runs
            .iter()
            .filter(|(_, r)| r.user == user && !r.done)
            .map(|(u, _)| u.clone())
            .collect();
        units.sort();
        units
    }

    /// Does `user` have a run that is followed (begun, its end not handed on yet)? While it has,
    /// its manager's watch keeps its connection.
    pub fn has_runs(&self, user: &str) -> bool {
        self.runs.values().any(|r| r.user == user)
    }

    /// The names to ask `user`'s manager about the runs `units`: each run's unit (for the CPU and
    /// its `StatusText`), its instance scope by name once the id is known (asked for even when the
    /// glob misses it) and the pattern of its app's scopes for the others (a Steam client, a
    /// game's own). A run whose app id makes no pattern is given up.
    fn query(&mut self, user: &str, units: &[String], mark: bool) -> Option<Query> {
        let mut names: Vec<String> = Vec::new();
        let mut apps: Vec<String> = Vec::new();
        for unit in units {
            let Some(run) = self.runs.get_mut(unit) else {
                continue;
            };
            let Ok(pattern) = scope_pattern(&run.app_id) else {
                run.done = true;
                continue;
            };
            run.queried |= mark;
            let mut asked = vec![unit.clone()];
            asked.extend(run.instance.clone());
            asked.push(pattern);
            for name in asked {
                if !names.contains(&name) {
                    names.push(name);
                }
            }
            if !apps.contains(&run.app_id) {
                apps.push(run.app_id.clone());
            }
        }
        (!names.is_empty()).then(|| Query {
            user: user.to_owned(),
            names,
            apps,
        })
    }

    /// What to ask `user`'s manager now without the connection (`None` while its signals follow
    /// it): for every run that is due, its unit and its scopes (`query`).
    pub fn plan(&mut self, user: &str, now: Instant) -> Option<Query> {
        if self.pictures.contains_key(user) {
            return None;
        }
        let due: Vec<String> = self
            .live_units(user)
            .into_iter()
            .filter(|u| self.runs.get(u).is_some_and(|r| r.next_at <= now))
            .collect();
        self.query(user, &due, true)
    }

    /// The answer to the `plan` of `user`: `shows` is what `systemctl show` printed, `None` when
    /// the call failed. Returns the unit ends that were held for a scope that is gone now.
    pub fn apply(
        &mut self,
        user: &str,
        shows: Option<&[ShowUnit]>,
        now: Instant,
    ) -> Vec<UnitEvent> {
        let mut released = Vec::new();
        let mut units: Vec<String> = self
            .runs
            .iter()
            .filter(|(_, r)| r.user == user && r.queried)
            .map(|(u, _)| u.clone())
            .collect();
        units.sort();
        for unit in units {
            if let Some(run) = self.runs.get_mut(&unit) {
                run.queried = false;
            }
            match shows {
                Some(shows) => self.look(&unit, shows, now, &mut released),
                None => self.missed(&unit, now, &mut released),
            }
        }
        released
    }

    /// A look at the run `unit` failed (its manager did not answer): 5 in a row count as the
    /// attached scope gone. A run not identified yet is looked at again: it is judged when its
    /// manager answers.
    fn missed(&mut self, unit: &str, now: Instant, released: &mut Vec<UnitEvent>) {
        let Some(run) = self.runs.get_mut(unit) else {
            return;
        };
        run.misses += 1;
        run.next_at = now + WATCH_EVERY.min(ATTACH_EVERY * 2);
        if run.attached() && run.misses >= MAX_MISSES {
            run.done = true;
            self.launch_ends.extend(run.close_record(unit));
        }
        if run.done {
            run.end_kids(released);
            released.extend(self.release(unit));
        }
    }

    /// The names to list over `user`'s connection right after its `Subscribe` (`on_listing`):
    /// every followed run's (`query`).
    pub fn listing(&mut self, user: &str) -> Option<Query> {
        let units = self.live_units(user);
        self.query(user, &units, false)
    }

    /// The listing after a `Subscribe` of `user`'s connection (`listing`, and its answer; `None`
    /// when no run was to be listed): from now on its signals follow the manager
    /// (`on_manager_event`), and every run is judged on it at once.
    pub fn on_listing(
        &mut self,
        user: &str,
        listed: Option<(&Query, &Read)>,
        now: Instant,
    ) -> Vec<UnitEvent> {
        self.pictures.insert(
            user.to_owned(),
            Picture {
                units: BTreeMap::new(),
                read: BTreeMap::new(),
                listed: BTreeMap::new(),
                sender: String::new(),
                cpu_at: now + CPU_EVERY,
            },
        );
        match listed {
            Some((query, read)) => self.on_read(user, query, read, now),
            None => self.judge(user, now),
        }
    }

    /// Units of `user` read over the connection for `query` (the listing, or the unit of a
    /// `UnitNew`, `read_for`): they replace what the picture had of them, and every run is judged
    /// again. The read covers every unit it named and every scope of the apps whose pattern it
    /// asked for, found or not: a signal of those sent before its reply is superseded
    /// (`Picture::superseded`), so the picture never goes back to an older state.
    pub fn on_read(
        &mut self,
        user: &str,
        query: &Query,
        read: &Read,
        now: Instant,
    ) -> Vec<UnitEvent> {
        let Some(picture) = self.pictures.get_mut(user) else {
            return Vec::new();
        };
        picture.follow_sender(&read.sender);
        let patterns: Vec<String> = query
            .apps
            .iter()
            .filter_map(|app| scope_pattern(app).ok())
            .collect();
        for name in query.names.iter().filter(|n| !patterns.contains(n)) {
            picture.units.remove(name);
            picture.read.insert(name.clone(), read.serial);
        }
        for app in &query.apps {
            picture.units.retain(|unit, _| !is_app_scope(app, unit));
            picture.listed.insert(app.clone(), read.serial);
        }
        for show in &read.shows {
            picture.units.insert(show.id.clone(), show.clone());
            picture.read.insert(show.id.clone(), read.serial);
        }
        self.judge(user, now)
    }

    /// A message of `user`'s manager came from `sender` (its unique bus name). True when that is
    /// a new connection of the manager (a `daemon-reexec`; the bridge and the subscription stay):
    /// what the reads over the old one covered is dropped, and the caller lists the runs again.
    pub fn on_sender(&mut self, user: &str, sender: &str) -> bool {
        self.pictures
            .get_mut(user)
            .is_some_and(|p| p.follow_sender(sender))
    }

    /// The read a `UnitNew` of `user`'s manager asks for (`on_read`): its unit by name, when it
    /// is one the runs care about (a run's own unit or a scope of its app) and no read since the
    /// signal was sent has covered it. The caller has followed its sender (`on_sender`) first.
    pub fn read_for(&self, user: &str, signal: &Signal) -> Option<Query> {
        let ManagerEvent::New { unit } = &signal.event else {
            return None;
        };
        if !concerns(&self.runs, user, unit)
            || self
                .pictures
                .get(user)
                .is_some_and(|p| p.superseded(unit, signal))
        {
            return None;
        }
        Some(Query {
            user: user.to_owned(),
            names: vec![unit.clone()],
            apps: Vec::new(),
        })
    }

    /// A signal of `user`'s manager: what it says of a unit the runs care about goes into the
    /// picture, unless a read since covered the unit, and every run is judged again. Returns the
    /// ends that were handed on. A `UnitNew` only names the unit: the caller reads it
    /// (`read_for`, `on_read`). The caller has followed the signal's sender (`on_sender`) first.
    pub fn on_manager_event(
        &mut self,
        user: &str,
        signal: &Signal,
        now: Instant,
    ) -> Vec<UnitEvent> {
        let event = &signal.event;
        let unit = match event {
            ManagerEvent::New { unit }
            | ManagerEvent::Removed { unit }
            | ManagerEvent::Changed { unit, .. } => unit,
        };
        if !concerns(&self.runs, user, unit) {
            return Vec::new();
        }
        let Some(picture) = self.pictures.get_mut(user) else {
            return Vec::new();
        };
        if picture.superseded(unit, signal) {
            return Vec::new();
        }
        match event {
            ManagerEvent::New { .. } => return Vec::new(),
            ManagerEvent::Removed { unit } => {
                picture.units.remove(unit);
                picture.read.remove(unit);
            }
            ManagerEvent::Changed { unit, change } => {
                let show = picture
                    .units
                    .entry(unit.clone())
                    .or_insert_with(|| ShowUnit {
                        id: unit.clone(),
                        load_state: "loaded".to_owned(),
                        ..ShowUnit::default()
                    });
                if let Some(state) = &change.active_state {
                    show.active_state.clone_from(state);
                }
                if let Some(entered) = change.entered {
                    show.entered = entered;
                }
                if let Some(state) = &change.freezer_state {
                    show.freezer_state.clone_from(state);
                }
                if let Some(text) = &change.status_text {
                    show.status_text.clone_from(text);
                }
            }
        }
        self.judge(user, now)
    }

    /// A signal of `user`'s manager, before anything else reads it (the watch's adopted units
    /// included, whose end the same change may carry): when it says app-run told why the `.play`
    /// launcher of the run `unit` could not start its game (`StatusText` `launch_failed=<code>`,
    /// ADR-060), the run keeps the code for its `Exited`, the one it holds too. Also once its
    /// scope is gone: the launcher's sandbox ends before app-run reads the code, so it is taken
    /// whatever `concerns` says. Any other signal or text, or a unit that is no run's, is nothing.
    pub fn on_status(&mut self, user: &str, event: &ManagerEvent) {
        let ManagerEvent::Changed { unit, change } = event else {
            return;
        };
        let Some(code) = change.status_text.as_deref().and_then(parse_launch_failed) else {
            return;
        };
        let Some(run) = self.runs.get_mut(unit).filter(|r| r.user == user) else {
            return;
        };
        run.launch_failed = Some(code.to_owned());
        if let Some(held) = run.held.take() {
            run.held = Some(run.coded(held));
        }
    }

    /// The names whose CPU to read over `user`'s connection now (`on_cpu`), every `CPU_EVERY`
    /// and at once when an end is held: each followed run's unit and the live scopes of its app.
    /// Empty when nothing is due.
    pub fn cpu_due(&mut self, user: &str, now: Instant) -> Vec<String> {
        let units = self.live_units(user);
        let Some(picture) = self.pictures.get_mut(user) else {
            return Vec::new();
        };
        if units.is_empty() || now < picture.cpu_at {
            return Vec::new();
        }
        picture.cpu_at = now + CPU_EVERY;
        let mut names: Vec<String> = Vec::new();
        for unit in units {
            let Some(run) = self.runs.get(&unit) else {
                continue;
            };
            let scopes = picture
                .units
                .values()
                .filter(|s| s.alive() && is_app_scope(&run.app_id, &s.id))
                .map(|s| s.id.clone());
            for name in std::iter::once(unit.clone()).chain(scopes) {
                if picture.units.contains_key(&name) && !names.contains(&name) {
                    names.push(name);
                }
            }
        }
        names
    }

    /// The CPU readings of `cpu_due`, kept in the picture until the runs are judged next.
    pub fn on_cpu(&mut self, user: &str, readings: &[(String, u64)]) {
        let Some(picture) = self.pictures.get_mut(user) else {
            return;
        };
        for (name, cpu) in readings {
            if let Some(show) = picture.units.get_mut(name) {
                show.cpu_nsec = Some(*cpu);
            }
        }
    }

    /// The runs of `user` judged on the picture at `now`, for what has no signal: the identify
    /// window, a child's grace, the next probe of an undecided scope. Nothing without the
    /// connection (`plan` and `apply` time those).
    pub fn tick(&mut self, user: &str, now: Instant) -> Vec<UnitEvent> {
        self.judge(user, now)
    }

    /// When the watch of `user` has something to do next: without the connection, the next look
    /// (`plan`); with it, the end of a run's identify window, of a child's grace, the next probe of
    /// an undecided scope and the next CPU reading. `None`: only a signal or a poke can change
    /// anything.
    pub fn next_deadline(&self, user: &str) -> Option<Instant> {
        let picture = self.pictures.get(user);
        let runs = self.runs.values().filter(|r| r.user == user && !r.done);
        let mut times: Vec<Instant> = Vec::new();
        for run in runs {
            let Some(picture) = picture else {
                times.push(run.next_at);
                continue;
            };
            times.push(picture.cpu_at);
            if run.scope.is_none() {
                times.extend(run.identify_by);
            }
            // A scope whose probe is out is not waited for: its verdict pokes the watch.
            times.extend(
                run.undecided
                    .iter()
                    .filter(|(scope, _)| !run.probing.contains_key(*scope))
                    .map(|(_, (_, at))| *at),
            );
            if run.probing.is_empty() && run.undecided.is_empty() {
                times.extend(
                    run.kids
                        .values()
                        .filter_map(|k| k.gone_since.map(|since| since + CHILD_GRACE)),
                );
            }
        }
        times.into_iter().min()
    }

    /// `user`'s connection is gone: its runs are looked at with `systemctl show` from now on,
    /// the first time at once.
    pub fn link_lost(&mut self, user: &str, now: Instant) {
        self.pictures.remove(user);
        for run in self.runs.values_mut().filter(|r| r.user == user) {
            run.next_at = now;
            run.queried = false;
        }
    }

    /// Every followed run of `user` judged on the picture (`look`). Nothing without one.
    fn judge(&mut self, user: &str, now: Instant) -> Vec<UnitEvent> {
        let Some(picture) = self.pictures.get(user) else {
            return Vec::new();
        };
        let shows: Vec<ShowUnit> = picture.units.values().cloned().collect();
        let mut released = Vec::new();
        for unit in self.live_units(user) {
            self.look(&unit, &shows, now, &mut released);
        }
        released
    }

    /// The run `unit` judged on what its manager said (`shows`: a look's answer, or the picture):
    /// the CPU readings, the attach, the scope's end, the children; the held end is handed on
    /// (into `released`) once the scope is gone.
    fn look(
        &mut self,
        unit: &str,
        shows: &[ShowUnit],
        now: Instant,
        released: &mut Vec<UnitEvent>,
    ) {
        let Some(run) = self.runs.get_mut(unit) else {
            return;
        };
        run.misses = 0;
        // The attached scope went in this look (not a manager that stopped answering, `missed`).
        let mut gone = false;
        let unit_show = shows.iter().find(|s| s.id == unit);
        // Not seen to have ended: a unit the answer leaves out still counts as living.
        let unit_lives = unit_show.is_none_or(|s| s.alive());
        if let Some(cpu) = unit_show.and_then(|s| s.cpu_nsec) {
            run.unit_cpu = Some(run.unit_cpu.map_or(cpu, |old| old.max(cpu)));
        }
        let own = own_scopes(unit, &run.app_id, shows.iter());
        for scope in &own {
            run.seen.insert(scope.id.clone());
            if let Some(cpu) = scope.cpu_nsec {
                let seen = run.scope_cpu.entry(scope.id.clone()).or_insert(cpu);
                *seen = (*seen).max(cpu);
            }
        }
        self.late.extend(run.ask_late(unit, scope_names(&own)));
        match run.scope.clone() {
            None => {
                if let Some(why) = run.identify(unit, shows, now) {
                    // Nothing was attached, so no end is held and no child runs.
                    eprintln!("ruya-session: {unit}: {why}, stopped");
                    run.stop_as_failed(unit, &mut self.stops);
                    return;
                }
                if let Some(scope) = &run.scope {
                    // Attached just now: the core reports the launch record (RUY-1455).
                    run.record = true;
                    released.push(UnitEvent::Identified {
                        unit: unit.to_owned(),
                        scope: scope.clone(),
                    });
                }
            }
            Some(name) => {
                let live = shows.iter().any(|s| s.id == name && s.alive());
                if live {
                    run.next_at = now
                        + if run.held.is_some() {
                            ATTACH_EVERY
                        } else {
                            WATCH_EVERY
                        };
                } else {
                    eprintln!(
                        "ruya-session: {unit}: scope gone, cpu {} ms, {} scopes counted",
                        run.cpu().unwrap_or(0) / 1_000_000,
                        run.scope_cpu.len()
                    );
                    run.done = true;
                    gone = true;
                    self.launch_ends.extend(run.close_record(unit));
                }
            }
        }
        if run.children && !run.done {
            if let Some(attached) = run.scope.clone() {
                let live: BTreeSet<&str> = own.iter().map(|s| s.id.as_str()).collect();
                run.sorted.retain(|scope, _| live.contains(scope.as_str()));
                run.undecided
                    .retain(|scope, _| live.contains(scope.as_str()));
                for scope in own.iter().filter(|s| s.id != attached) {
                    if run.sorted.contains_key(&scope.id) || run.probing.contains_key(&scope.id) {
                        continue;
                    }
                    // An undecided scope is probed again a second after its last probe, not
                    // at every signal of its manager (its sandbox needs that time).
                    if run
                        .undecided
                        .get(&scope.id)
                        .is_some_and(|(_, at)| now < *at)
                    {
                        continue;
                    }
                    let frozen = matches!(scope.freezer_state.as_str(), "frozen" | "freezing");
                    run.probing
                        .insert(scope.id.clone(), (scope.entered, frozen, now));
                    self.probes.push(ProbeRequest {
                        unit: unit.to_owned(),
                        user: run.user.clone(),
                        scope: scope.id.clone(),
                    });
                }
                let mut ended = Vec::new();
                for (appid, kid) in run.kids.iter_mut() {
                    kid.scopes.retain(|scope| live.contains(scope.as_str()));
                    if !kid.scopes.is_empty() {
                        kid.gone_since = None;
                        continue;
                    }
                    let since = *kid.gone_since.get_or_insert(now);
                    // A probe still out, or an undecided scope waiting for its next one, may
                    // be this game's next scope.
                    if run.probing.is_empty()
                        && run.undecided.is_empty()
                        && now.saturating_duration_since(since) >= CHILD_GRACE
                    {
                        ended.push(appid.clone());
                    }
                }
                for appid in ended {
                    if let Some(kid) = run.kids.remove(&appid) {
                        eprintln!("ruya-session: {unit}: child {} has ended", kid.name);
                        released.push(child_end(&kid.name));
                    }
                }
                run.next_at = now + ATTACH_EVERY;
            }
        }
        if run.done {
            run.end_kids(released);
            if run.held.is_some() {
                released.extend(self.release(unit));
            } else if gone && unit_lives {
                // The unit lives on without its game (ADR-052): ended from outside. A frozen
                // app-run cannot end by itself, so the core is told, after the children's ends.
                released.push(UnitEvent::ScopeGone {
                    unit: unit.to_owned(),
                });
            }
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) const USER: &str = "ruya-p1";
    pub(crate) const APP: &str = "net.supertuxkart.SuperTuxKart";
    pub(crate) const UNIT: &str = "ruya-app-ruya-p1-net.supertuxkart.SuperTuxKart.service";
    pub(crate) const SCOPE: &str = "app-flatpak-net.supertuxkart.SuperTuxKart-4242.scope";
    /// The instance id app-run reported for the run of `UNIT`: `SCOPE`'s.
    pub(crate) const ID: &str = "4242";

    pub(crate) fn exited(code: i32) -> UnitEvent {
        UnitEvent::Exited {
            unit: UNIT.to_owned(),
            code,
            signaled: false,
            launch_failed: None,
        }
    }

    /// The run `unit` attached `scope` (RUY-1455: the core sends its launch record).
    pub(crate) fn identified(unit: &str, scope: &str) -> UnitEvent {
        UnitEvent::Identified {
            unit: unit.to_owned(),
            scope: scope.to_owned(),
        }
    }

    /// The launch of the run `unit` with the scope `scope` ended (RUY-1630: the core sends
    /// EndLaunch).
    pub(crate) fn launch_ended(unit: &str, scope: &str) -> UnitEvent {
        UnitEvent::LaunchEnded {
            unit: unit.to_owned(),
            scope: scope.to_owned(),
        }
    }

    pub(crate) fn launch_failed(unit: &str) -> UnitEvent {
        UnitEvent::ExecFailed {
            unit: unit.to_owned(),
        }
    }

    /// The attached scope of the run `unit` is gone while its unit lives (ADR-052).
    pub(crate) fn scope_gone(unit: &str) -> UnitEvent {
        UnitEvent::ScopeGone {
            unit: unit.to_owned(),
        }
    }

    /// The launch unit `unit` after app-run's READY: active, its `StatusText` naming instance
    /// `id` (RUY-1495).
    pub(crate) fn ready_unit(unit: &str, id: &str, entered: i64, cpu: Option<u64>) -> ShowUnit {
        ShowUnit {
            id: unit.to_owned(),
            load_state: "loaded".to_owned(),
            active_state: "active".to_owned(),
            entered,
            cpu_nsec: cpu,
            status_text: format!("instance={id}"),
            ..ShowUnit::default()
        }
    }

    /// `UNIT` after READY, naming `SCOPE`.
    pub(crate) fn unit_show(entered: i64, cpu: Option<u64>) -> ShowUnit {
        ready_unit(UNIT, ID, entered, cpu)
    }

    /// `UNIT` before READY: `activating`, no `StatusText` yet.
    pub(crate) fn starting_unit() -> ShowUnit {
        ShowUnit {
            active_state: "activating".to_owned(),
            status_text: String::new(),
            ..unit_show(1000, None)
        }
    }

    fn stop_of(unit: &str, app_id: &str) -> Stop {
        Stop {
            unit: unit.to_owned(),
            user: USER.to_owned(),
            app_id: app_id.to_owned(),
        }
    }

    pub(crate) fn scope_show(name: &str, entered: i64, cpu: Option<u64>) -> ShowUnit {
        ShowUnit {
            id: name.to_owned(),
            load_state: "loaded".to_owned(),
            active_state: "active".to_owned(),
            entered,
            cpu_nsec: cpu,
            ..ShowUnit::default()
        }
    }

    fn gone_scope(name: &str) -> ShowUnit {
        ShowUnit {
            id: name.to_owned(),
            load_state: "not-found".to_owned(),
            active_state: "inactive".to_owned(),
            ..ShowUnit::default()
        }
    }

    /// A user manager that holds a list of units and answers `systemctl show` for names and
    /// the one glob (`app-flatpak-<id>-*.scope`) the service asks.
    ///
    /// It also answers `steam-probe` (RUY-1052): `games` is what the probe of each scope prints
    /// (a scope not in it prints nothing), `probed` the scopes it was asked about, in order.
    pub(crate) struct FakeManager {
        pub(crate) units: Vec<ShowUnit>,
        pub(crate) down: bool,
        pub(crate) asked: Vec<Query>,
        games: HashMap<String, String>,
        /// How many undecided verdicts a scope's probe gives before its answer.
        early: HashMap<String, u32>,
        pub(crate) probed: Vec<String>,
    }

    impl FakeManager {
        pub(crate) fn new(units: Vec<ShowUnit>) -> Self {
            FakeManager {
                units,
                down: false,
                asked: Vec::new(),
                games: HashMap::new(),
                early: HashMap::new(),
                probed: Vec::new(),
            }
        }

        /// A scope whose probe prints `appid` (a Steam game's scope).
        pub(crate) fn game(&mut self, show: ShowUnit, appid: &str) {
            self.games.insert(show.id.clone(), appid.to_owned());
            self.set(show);
        }

        pub(crate) fn gone(&mut self, name: &str) {
            self.units.retain(|u| u.id != name);
        }

        /// The scope's probe is undecided `times` times first (its sandbox has not started).
        pub(crate) fn early(&mut self, scope: &str, times: u32) {
            self.early.insert(scope.to_owned(), times);
        }

        pub(crate) fn probe(&mut self, r: &ProbeRequest) -> Verdict {
            self.probed.push(r.scope.clone());
            if let Some(n) = self.early.get_mut(&r.scope).filter(|n| **n > 0) {
                *n -= 1;
                return Verdict::Undecided;
            }
            match self.games.get(&r.scope) {
                Some(appid) => Verdict::Game(appid.clone()),
                None => Verdict::Parent,
            }
        }

        pub(crate) fn set(&mut self, show: ShowUnit) {
            self.units.retain(|u| u.id != show.id);
            self.units.push(show);
        }

        pub(crate) fn show(&mut self, q: &Query) -> Option<Vec<ShowUnit>> {
            self.asked.push(q.clone());
            if self.down {
                return None;
            }
            let mut out = Vec::new();
            for name in &q.names {
                if let Some(prefix) = name.strip_suffix("-*.scope") {
                    out.extend(
                        self.units
                            .iter()
                            .filter(|u| u.id.starts_with(prefix) && u.id.ends_with(".scope"))
                            .cloned(),
                    );
                } else if let Some(u) = self.units.iter().find(|u| u.id == *name) {
                    out.push(u.clone());
                } else {
                    // An exact name that is not loaded is still answered: not-found.
                    out.push(gone_scope(name));
                }
            }
            Some(out)
        }
    }

    /// One round: plan, ask the manager, apply, and run the probes it asked for. Returns the
    /// released events and the children that started, in that order.
    fn round(scopes: &mut RunScopes, mgr: &mut FakeManager, now: Instant) -> Vec<UnitEvent> {
        let mut out = Vec::new();
        if let Some(q) = scopes.plan(USER, now) {
            let shows = mgr.show(&q);
            out.extend(scopes.apply(&q.user, shows.as_deref(), now));
            for r in scopes.take_probes() {
                let game = mgr.probe(&r);
                out.extend(scopes.probed(&r.unit, &r.scope, game));
            }
        }
        out
    }

    fn t0() -> Instant {
        Instant::now()
    }

    /// A run of `UNIT` whose first look attached `SCOPE` (its unit after READY, naming it).
    fn attached(now: Instant) -> (RunScopes, FakeManager) {
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![unit_show(1000, None), scope_show(SCOPE, 1001, None)]);
        round(&mut scopes, &mut mgr, now);
        (scopes, mgr)
    }

    #[test]
    fn a_flatpak_scope_is_attached_to_its_run() {
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![
            unit_show(1000, Some(28_000_000)),
            // Another app's scope, an older run of ours and an app whose id only starts like
            // ours: none of them is the scope of this run.
            scope_show("app-flatpak-org.other.Game-77.scope", 1001, None),
            scope_show(
                "app-flatpak-net.supertuxkart.SuperTuxKart-7.scope",
                900,
                None,
            ),
            scope_show(
                "app-flatpak-net.supertuxkart.SuperTuxKart-Extra-9.scope",
                1001,
                None,
            ),
        ]);
        assert!(round(&mut scopes, &mut mgr, now).is_empty());
        assert_eq!(scopes.scope_of(UNIT), None, "no scope of this run yet");
        // The question was one call: the unit and the pattern of the app's scopes.
        assert_eq!(
            mgr.asked[0],
            Query {
                user: USER.to_owned(),
                names: vec![
                    UNIT.to_owned(),
                    "app-flatpak-net.supertuxkart.SuperTuxKart-*.scope".to_owned()
                ],
                apps: vec![APP.to_owned()],
            }
        );
        // The instance scope the unit's StatusText names comes a second after READY (RUY-1495:
        // the live scopes of the app above are never this run's, whenever they entered).
        mgr.set(scope_show(SCOPE, 1001, Some(5)));
        let now = now + ATTACH_EVERY;
        // The attach is told to the core once, for its launch record (RUY-1455).
        assert_eq!(round(&mut scopes, &mut mgr, now), [identified(UNIT, SCOPE)]);
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
        assert!(scopes.take_stops().is_empty());
        // The exact scope is asked by name since the id was read, and the pattern still (the
        // app's other scopes count for the CPU).
        let now = now + WATCH_EVERY;
        round(&mut scopes, &mut mgr, now);
        assert_eq!(
            mgr.asked.last().map(|q| q.names.clone()),
            Some(vec![
                UNIT.to_owned(),
                SCOPE.to_owned(),
                "app-flatpak-net.supertuxkart.SuperTuxKart-*.scope".to_owned()
            ])
        );
    }

    /// RUY-1495: a run whose named instance scope is never active in the identify window is
    /// stopped, and never attaches another live scope of its app (before, the earliest one that
    /// entered after the unit was taken).
    #[test]
    fn a_run_whose_instance_scope_never_comes_is_stopped_at_the_end_of_the_window() {
        const OTHER: &str = "app-flatpak-net.supertuxkart.SuperTuxKart-17.scope";
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![unit_show(1000, None), scope_show(OTHER, 1001, None)]);
        let mut at = now;
        while at < now + IDENTIFY_WINDOW {
            assert!(round(&mut scopes, &mut mgr, at).is_empty());
            assert!(scopes.take_stops().is_empty(), "not before the window ends");
            assert_eq!(
                scopes.scope_of(UNIT),
                None,
                "never another scope of the app"
            );
            at += ATTACH_EVERY;
        }
        assert!(round(&mut scopes, &mut mgr, at).is_empty());
        assert_eq!(scopes.take_stops(), [stop_of(UNIT, APP)]);
        assert!(scopes.take_stops().is_empty(), "taken once");
        let asked = mgr.asked.len();
        round(&mut scopes, &mut mgr, at + WATCH_EVERY);
        assert_eq!(mgr.asked.len(), asked, "no more looks");
        // The stop ends the unit: its end waits for the stop to have run, then goes on as a
        // failed launch, with the sweep of the app's scopes.
        assert_eq!(scopes.on_unit_event(exited(143), at), None, "held");
        assert!(scopes.take_sweeps().is_empty());
        assert_eq!(scopes.stopped(UNIT), Some(launch_failed(UNIT)));
        assert_eq!(scopes.take_sweeps(), [sweep()]);
        assert_eq!(scopes.stopped(UNIT), None, "once");
        assert!(!scopes.has_runs(USER));
    }

    #[test]
    fn a_unit_with_no_instance_id_is_stopped_at_the_end_of_the_window_and_one_that_names_it_late_attaches(
    ) {
        let now = t0();
        let no_id = ShowUnit {
            status_text: String::new(),
            ..unit_show(1000, None)
        };
        // Active with no StatusText (the two come in separate changes): not stopped yet.
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![no_id.clone(), scope_show(SCOPE, 1001, None)]);
        round(&mut scopes, &mut mgr, now);
        round(&mut scopes, &mut mgr, now + ATTACH_EVERY);
        assert!(scopes.take_stops().is_empty());
        assert_eq!(scopes.scope_of(UNIT), None, "no id, no attach");
        // The StatusText comes inside the window: the scope it names is attached.
        mgr.set(unit_show(1000, None));
        round(&mut scopes, &mut mgr, now + ATTACH_EVERY * 2);
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
        assert!(scopes.take_stops().is_empty());
        // One that never names it is stopped when the window ends, not before.
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![no_id, scope_show(SCOPE, 1001, None)]);
        round(&mut scopes, &mut mgr, now);
        round(&mut scopes, &mut mgr, now + IDENTIFY_WINDOW - ATTACH_EVERY);
        assert!(scopes.take_stops().is_empty());
        round(&mut scopes, &mut mgr, now + IDENTIFY_WINDOW);
        assert_eq!(scopes.take_stops(), [stop_of(UNIT, APP)]);
        assert_eq!(scopes.scope_of(UNIT), None);
    }

    #[test]
    fn a_malformed_instance_id_is_stopped_at_once() {
        let now = t0();
        for text in [
            "instance=",
            "instance=42x",
            "instance=4242 ",
            "instance=-1",
            "instance=123456789012345678901",
            "Instance=4242",
            "ready",
        ] {
            let mut scopes = RunScopes::new();
            scopes.begin(UNIT, USER, APP, now);
            let unit = ShowUnit {
                status_text: text.to_owned(),
                ..unit_show(1000, None)
            };
            let mut mgr = FakeManager::new(vec![unit, scope_show(SCOPE, 1001, None)]);
            round(&mut scopes, &mut mgr, now);
            assert_eq!(scopes.take_stops(), [stop_of(UNIT, APP)], "{text:?}");
            assert_eq!(scopes.scope_of(UNIT), None, "{text:?}");
        }
    }

    #[test]
    fn nothing_is_judged_before_ready() {
        // The unit is `activating` until app-run's READY: no window runs, however long (the
        // unit's TimeoutStartSec bounds it), and an end then passes as it came.
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![starting_unit(), scope_show(SCOPE, 1001, None)]);
        let mut at = now;
        while at < now + Duration::from_secs(u64::from(crate::app_run::START_TIMEOUT_SECS)) {
            round(&mut scopes, &mut mgr, at);
            at += ATTACH_EVERY;
        }
        assert!(scopes.take_stops().is_empty());
        assert_eq!(scopes.scope_of(UNIT), None);
        assert_eq!(scopes.on_unit_event(exited(1), at), Some(exited(1)));
        // READY starts the window: a run that becomes active late is judged from then on.
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![starting_unit()]);
        round(&mut scopes, &mut mgr, now);
        let ready = now + Duration::from_secs(30);
        mgr.set(unit_show(1000, None));
        round(&mut scopes, &mut mgr, ready);
        round(
            &mut scopes,
            &mut mgr,
            ready + IDENTIFY_WINDOW - ATTACH_EVERY,
        );
        assert!(scopes.take_stops().is_empty());
        round(&mut scopes, &mut mgr, ready + IDENTIFY_WINDOW);
        assert_eq!(scopes.take_stops(), [stop_of(UNIT, APP)]);
    }

    /// RUY-1455: a run whose launch record Platform1 refused goes the way of an unidentified one:
    /// its stop is taken once, its end (also one already held for the live scope) is held until
    /// the stop ran and passes as a failed launch. A run not followed, or refused already, is
    /// nothing to stop.
    #[test]
    fn a_refused_launch_record_stops_the_run_as_a_failed_launch() {
        let now = t0();
        let (mut scopes, _mgr) = attached(now);
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
        assert_eq!(scopes.refuse(UNIT).as_deref(), Some(USER));
        assert_eq!(scopes.refuse(UNIT), None, "once");
        assert_eq!(scopes.refuse("ruya-app-ruya-p1-other.service"), None);
        assert_eq!(scopes.take_stops(), [stop_of(UNIT, APP)]);
        assert_eq!(
            scopes.scope_of(UNIT),
            None,
            "its scope is no longer followed"
        );
        assert_eq!(scopes.on_unit_event(exited(15), now), None, "held");
        assert_eq!(scopes.stopped(UNIT), Some(launch_failed(UNIT)));
        assert!(!scopes.has_runs(USER));
        // The unit ended first while its scope lives (its end held): refused, that end is a
        // failed launch too.
        let (mut scopes, _mgr) = attached(now);
        assert_eq!(
            scopes.on_unit_event(exited(0), now),
            None,
            "held for the scope"
        );
        assert!(scopes.refuse(UNIT).is_some());
        assert_eq!(scopes.take_stops().len(), 1);
        assert_eq!(scopes.stopped(UNIT), Some(launch_failed(UNIT)));
    }

    #[test]
    fn the_end_of_an_unidentified_run_after_its_stop_passes_at_once_as_a_failed_launch() {
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let unit = ShowUnit {
            status_text: "instance=x".to_owned(),
            ..unit_show(1000, None)
        };
        let mut mgr = FakeManager::new(vec![unit]);
        round(&mut scopes, &mut mgr, now);
        assert_eq!(scopes.take_stops().len(), 1);
        // The stop ran before the unit ended: nothing was held, the end passes when it comes.
        assert_eq!(scopes.stopped(UNIT), None);
        assert!(scopes.has_runs(USER), "followed until its end");
        assert_eq!(
            scopes.on_unit_event(exited(0), now),
            Some(launch_failed(UNIT))
        );
        assert_eq!(scopes.take_sweeps(), [sweep()]);
        assert!(!scopes.has_runs(USER));
    }

    /// AC2: a unit adopted after a restart is judged the same way: the scope its StatusText names
    /// is attached at the first look, not the earliest live scope of the app.
    #[test]
    fn an_adopted_unit_attaches_the_scope_its_status_text_names() {
        const EARLIER: &str = "app-flatpak-net.supertuxkart.SuperTuxKart-17.scope";
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![
            unit_show(1000, None),
            scope_show(EARLIER, 1000, None),
            scope_show(SCOPE, 1003, None),
        ]);
        round(&mut scopes, &mut mgr, now);
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
        assert!(scopes.take_stops().is_empty());
        // One with no StatusText (a unit of an older build) or a malformed one is stopped: no
        // compatibility case.
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let old = ShowUnit {
            status_text: String::new(),
            ..unit_show(1000, None)
        };
        let mut mgr = FakeManager::new(vec![old, scope_show(SCOPE, 1003, None)]);
        round(&mut scopes, &mut mgr, now);
        round(&mut scopes, &mut mgr, now + IDENTIFY_WINDOW);
        assert_eq!(scopes.take_stops(), [stop_of(UNIT, APP)]);
        assert_eq!(scopes.scope_of(UNIT), None);
    }

    #[test]
    fn usage_counts_the_scope_cpu() {
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        assert_eq!(scopes.cpu_nsec(UNIT), None, "nothing read yet");
        // The unit's own 28 ms, and the game in the scope: 45 minutes at 15 % of a core.
        let game = 45 * 60 * 150_000_000_u64;
        let mut mgr = FakeManager::new(vec![
            unit_show(1000, Some(28_000_000)),
            scope_show(SCOPE, 1001, Some(1_000)),
        ]);
        round(&mut scopes, &mut mgr, now);
        mgr.set(scope_show(SCOPE, 1001, Some(game)));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY);
        assert_eq!(scopes.cpu_nsec(UNIT), Some(game + 28_000_000));
        // A reading below the last one (a restarted counter) never lowers the total.
        mgr.set(scope_show(SCOPE, 1001, Some(5)));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY * 2);
        assert_eq!(scopes.cpu_nsec(UNIT), Some(game + 28_000_000));
        // The scope's last reading stays after it has gone, until the run's end (the unit lives:
        // the core hears of it, ADR-052).
        mgr.set(gone_scope(SCOPE));
        assert_eq!(
            round(&mut scopes, &mut mgr, now + WATCH_EVERY * 3),
            [scope_gone(UNIT)]
        );
        assert_eq!(scopes.scope_of(UNIT), None);
        assert_eq!(scopes.cpu_nsec(UNIT), Some(game + 28_000_000));
    }

    #[test]
    fn usage_counts_every_scope_of_the_app() {
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let second = "app-flatpak-net.supertuxkart.SuperTuxKart-5000.scope";
        let third = "app-flatpak-net.supertuxkart.SuperTuxKart-6000.scope";
        let sibling = "app-flatpak-net.supertuxkart.SuperTuxKart-Extra-9.scope";
        let older = "app-flatpak-net.supertuxkart.SuperTuxKart-7.scope";
        let mut mgr = FakeManager::new(vec![
            unit_show(1000, Some(10)),
            scope_show(SCOPE, 1001, Some(100)),
            scope_show(sibling, 1001, Some(1_000_000)),
            scope_show("app-flatpak-org.other.Game-77.scope", 1001, Some(1_000_000)),
            // Made before the unit started: an older run's.
            scope_show(older, 900, Some(1_000_000)),
        ]);
        round(&mut scopes, &mut mgr, now);
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
        assert_eq!(scopes.cpu_nsec(UNIT), Some(110));
        // The portal's scope and a game's subsandbox appear later.
        mgr.set(scope_show(second, 1010, Some(1_000)));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY);
        mgr.set(scope_show(third, 1020, Some(20_000)));
        mgr.set(scope_show(SCOPE, 1001, Some(200)));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY * 2);
        assert_eq!(scopes.cpu_nsec(UNIT), Some(10 + 200 + 1_000 + 20_000));
        // A scope that ends keeps its last reading in the sum; the others go on.
        mgr.set(gone_scope(second));
        mgr.set(scope_show(third, 1020, Some(30_000)));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY * 3);
        assert_eq!(scopes.cpu_nsec(UNIT), Some(10 + 200 + 1_000 + 30_000));
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
    }

    /// RUY-1154: once a run's end is handed on, the scopes it had (every own scope a look saw,
    /// also one whose CPU was never readable and one that went before the end) are there for
    /// the core, once; a sibling app's scope is not among them.
    #[test]
    fn the_scopes_of_an_ended_run_are_taken_once() {
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let portal = "app-flatpak-net.supertuxkart.SuperTuxKart-5000.scope";
        let sibling = "app-flatpak-net.supertuxkart.SuperTuxKart-Extra-9.scope";
        let mut mgr = FakeManager::new(vec![
            unit_show(1000, None),
            scope_show(SCOPE, 1001, None),
            scope_show(sibling, 1001, None),
        ]);
        round(&mut scopes, &mut mgr, now);
        mgr.set(scope_show(portal, 1010, Some(5)));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY);
        mgr.set(gone_scope(portal));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY * 2);
        assert!(scopes.take_ended(UNIT).is_empty(), "not ended yet");
        assert_eq!(scopes.on_unit_event(exited(0), now), None);
        mgr.set(gone_scope(UNIT));
        mgr.set(gone_scope(SCOPE));
        assert_eq!(
            round(&mut scopes, &mut mgr, now + WATCH_EVERY * 3),
            [exited(0)]
        );
        assert_eq!(scopes.take_ended(UNIT), [SCOPE, portal]);
        assert!(scopes.take_ended(UNIT).is_empty(), "taken");
        // A new run of the unit starts with nothing of the old one.
        scopes.begin(UNIT, USER, APP, now);
        assert!(scopes.take_ended(UNIT).is_empty());
    }

    fn late(ask: Ask) -> Late {
        Late {
            unit: UNIT.to_owned(),
            user: USER.to_owned(),
            app_id: APP.to_owned(),
            scopes: vec![SCOPE.to_owned()],
            ask,
        }
    }

    const PLAYER: Ask = Ask::Stop(StopBy::Player);

    /// RUY-2097: the Stop listed the app's scopes a moment before `flatpak run` made its scope, so
    /// it reached the unit alone: the scope is asked the same as soon as a look sees it.
    #[test]
    fn a_scope_that_starts_after_the_stops_listing_is_stopped_when_it_is_seen() {
        for ask in [PLAYER, Ask::Stop(StopBy::System), Ask::Kill] {
            let now = t0();
            let mut scopes = RunScopes::new();
            scopes.begin(UNIT, USER, APP, now);
            let mut mgr = FakeManager::new(vec![unit_show(1000, None)]);
            round(&mut scopes, &mut mgr, now);
            scopes.command(UNIT, ask);
            scopes.command_listed(UNIT, ask, false);
            assert_eq!(scopes.command_done(UNIT), None);
            assert!(scopes.take_late().is_empty(), "no scope yet");
            mgr.set(scope_show(SCOPE, 1001, None));
            let mut at = now + ATTACH_EVERY;
            round(&mut scopes, &mut mgr, at);
            assert_eq!(scopes.take_late(), [late(ask)]);
            // The end is the scope's own, as ever.
            assert_eq!(scopes.on_unit_event(exited(143), at), None);
            at += WATCH_EVERY;
            assert!(round(&mut scopes, &mut mgr, at).is_empty());
            assert!(scopes.take_late().is_empty(), "asked once");
            mgr.gone(SCOPE);
            at += WATCH_EVERY;
            assert_eq!(round(&mut scopes, &mut mgr, at), [exited(143)]);
        }
    }

    /// The same, when a look saw the scope before the listing (taken a moment earlier) answered.
    #[test]
    fn a_scope_seen_while_the_stop_lists_is_stopped_at_once() {
        let now = t0();
        let (mut scopes, _) = attached(now);
        scopes.command(UNIT, PLAYER);
        assert!(scopes.take_late().is_empty(), "the listing may name it");
        scopes.command_listed(UNIT, PLAYER, false);
        assert_eq!(scopes.take_late(), [late(PLAYER)]);
    }

    #[test]
    fn a_stop_that_reaches_the_scope_leaves_nothing_for_later() {
        const PORTALS: &str = "app-flatpak-net.supertuxkart.SuperTuxKart-17.scope";
        // The scope is known, or the listing found one that no look has seen yet.
        for known in [true, false] {
            let now = t0();
            let (mut scopes, mut mgr) = if known {
                attached(now)
            } else {
                let mut scopes = RunScopes::new();
                scopes.begin(UNIT, USER, APP, now);
                (scopes, FakeManager::new(vec![unit_show(1000, None)]))
            };
            scopes.command(UNIT, PLAYER);
            scopes.command_listed(UNIT, PLAYER, true);
            if !known {
                mgr.set(scope_show(SCOPE, 1001, None));
            }
            mgr.set(scope_show(PORTALS, 1002, None));
            round(&mut scopes, &mut mgr, now + WATCH_EVERY);
            assert!(scopes.take_late().is_empty(), "known: {known}");
        }
    }

    /// Stop, a quick restart, and Stop again: the end waits for the stop still on its way, so that
    /// never reaches the new run, which starts with nothing of the old one.
    #[test]
    fn a_restart_waits_for_the_stop_and_inherits_nothing_of_it() {
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![unit_show(1000, None)]);
        round(&mut scopes, &mut mgr, now);
        scopes.command(UNIT, PLAYER);
        scopes.command_listed(UNIT, PLAYER, false);
        scopes.command(UNIT, Ask::Kill);
        assert_eq!(scopes.on_unit_event(exited(143), now), None, "held");
        assert_eq!(scopes.command_done(UNIT), None, "the kill still runs");
        assert_eq!(scopes.command_done(UNIT), Some(exited(143)));
        let by_player = Sweep {
            by_player: true,
            ..sweep()
        };
        assert_eq!(scopes.take_sweeps(), [by_player]);
        // The relaunch, under the same unit name.
        scopes.begin(UNIT, USER, APP, now);
        mgr.set(unit_show(2000, None));
        mgr.set(scope_show(SCOPE, 2001, None));
        round(&mut scopes, &mut mgr, now);
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
        assert!(scopes.take_late().is_empty(), "nobody stopped this run");
        // Its own stop, at a power off.
        scopes.command(UNIT, Ask::Stop(StopBy::System));
        scopes.command_listed(UNIT, Ask::Stop(StopBy::System), true);
        assert_eq!(scopes.on_unit_event(exited(0), now), None);
        mgr.gone(SCOPE);
        let at = now + WATCH_EVERY;
        assert!(round(&mut scopes, &mut mgr, at).is_empty(), "held");
        assert_eq!(scopes.command_done(UNIT), Some(exited(0)));
        assert_eq!(scopes.take_sweeps(), [sweep()], "no player's stop");
    }

    #[test]
    fn the_run_ends_only_when_the_scope_is_gone() {
        let now = t0();
        let (mut scopes, mut mgr) = attached(now);
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
        // The `flatpak run` front end ends first; the game keeps running: nothing ends yet.
        assert_eq!(scopes.on_unit_event(exited(0), now), None);
        mgr.set(gone_scope(UNIT));
        let mut at = now;
        for _ in 0..3 {
            at += WATCH_EVERY;
            assert!(round(&mut scopes, &mut mgr, at).is_empty());
        }
        assert_eq!(
            scopes.scope_of(UNIT).as_deref(),
            Some(SCOPE),
            "Stop and the kill can still reach it"
        );
        // The game quits: the held end is handed on, once, with the unit's own status.
        mgr.set(gone_scope(SCOPE));
        at += WATCH_EVERY;
        assert_eq!(round(&mut scopes, &mut mgr, at), [exited(0)]);
        at += WATCH_EVERY;
        assert!(round(&mut scopes, &mut mgr, at).is_empty());
        assert_eq!(scopes.scope_of(UNIT), None);
        assert_eq!(scopes.cpu_nsec(UNIT), None, "the run is forgotten");
    }

    #[test]
    fn a_held_end_looks_at_the_scope_every_second_so_a_killed_stop_ends_before_the_launch_gives_up()
    {
        let now = t0();
        let (mut scopes, mut mgr) = attached(now);
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
        // `Stop` was ignored, the kill came a moment before the unit's end: the unit ends, the
        // scope goes with the kill. The scope was last looked at 2 s ago (every 5 s while the
        // app runs).
        let mut at = now + Duration::from_secs(2);
        assert_eq!(scopes.on_unit_event(exited(137), at), None);
        // The scope dies a little later than the unit ended: until then it is looked at every
        // second, not every 5 s.
        for _ in 0..2 {
            at += Duration::from_secs(1);
            let asked = mgr.asked.len();
            assert!(round(&mut scopes, &mut mgr, at).is_empty());
            assert_eq!(mgr.asked.len(), asked + 1, "looked at again a second later");
        }
        mgr.set(gone_scope(SCOPE));
        let gone_at = at;
        let released = loop {
            at += Duration::from_secs(1);
            let out = round(&mut scopes, &mut mgr, at);
            if !out.is_empty() {
                break out;
            }
            assert!(
                at - gone_at < crate::dbus::LAUNCH_WAIT,
                "the end must not outlast the wait of the Launch after the Stop"
            );
        };
        assert_eq!(released, [exited(137)]);
        assert!(
            at - gone_at <= ATTACH_EVERY * 2,
            "within a second or two, not the 5 s of WATCH_EVERY"
        );
        // The Launch that waited for it starts the new run, which attaches its own scope.
        let mut sweeps = scopes.take_sweeps();
        assert_eq!(sweeps.len(), 1);
        sweeps.clear();
        let fresh = "app-flatpak-net.supertuxkart.SuperTuxKart-4343.scope";
        scopes.begin(UNIT, USER, APP, at);
        mgr.set(ready_unit(UNIT, "4343", 2000, None));
        mgr.set(scope_show(fresh, 2001, None));
        round(&mut scopes, &mut mgr, at);
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(fresh));
    }

    #[test]
    fn a_manager_that_does_not_answer_keeps_the_end_held_for_a_while_then_gives_it() {
        let now = t0();
        let (mut scopes, mut mgr) = attached(now);
        assert_eq!(scopes.on_unit_event(exited(3), now), None);
        mgr.down = true;
        let mut at = now;
        for _ in 0..MAX_MISSES - 1 {
            at += WATCH_EVERY;
            assert!(round(&mut scopes, &mut mgr, at).is_empty());
        }
        at += WATCH_EVERY;
        assert_eq!(round(&mut scopes, &mut mgr, at), [exited(3)]);
    }

    #[test]
    fn a_unit_that_ends_with_the_scope_already_gone_is_not_held() {
        let now = t0();
        let (mut scopes, mut mgr) = attached(now);
        mgr.set(gone_scope(SCOPE));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY);
        assert_eq!(scopes.on_unit_event(exited(0), now), Some(exited(0)));
        // Events of units it does not know, and a start, pass.
        let other = UnitEvent::Started {
            unit: "ruya-app-ruya-p1-org.x.Y.service".to_owned(),
        };
        assert_eq!(scopes.on_unit_event(other.clone(), now), Some(other));
    }

    // ---- the launch's end (ADR-048 A15 amendment e, RUY-1630) ----

    /// The unit ends first while a process joined into the scope keeps the scope alive: the
    /// launch has ended at once (the record must not wait for the scope), and only once; the
    /// run's own end is still held for the scope (Stop and Kill).
    #[test]
    fn the_launch_ends_with_the_unit_while_a_joined_process_keeps_the_scope() {
        let now = t0();
        let (mut scopes, mut mgr) = attached(now);
        assert!(scopes.take_launch_ends().is_empty(), "not at the attach");
        assert_eq!(scopes.on_unit_event(exited(0), now), None, "held");
        assert_eq!(scopes.take_launch_ends(), [launch_ended(UNIT, SCOPE)]);
        let mut at = now;
        for _ in 0..3 {
            at += ATTACH_EVERY;
            assert!(round(&mut scopes, &mut mgr, at).is_empty());
        }
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
        mgr.set(gone_scope(SCOPE));
        at += ATTACH_EVERY;
        assert_eq!(round(&mut scopes, &mut mgr, at), [exited(0)]);
        assert!(scopes.take_launch_ends().is_empty(), "once");
    }

    /// The scope ends first (the game quit, its front end still finishing): the launch ends at
    /// the look that sees it, once, and the core hears that the scope is gone (ADR-052); the
    /// unit's end then passes with nothing more.
    #[test]
    fn the_launch_ends_with_the_scope_when_it_goes_first() {
        let now = t0();
        let (mut scopes, mut mgr) = attached(now);
        mgr.set(gone_scope(SCOPE));
        assert_eq!(
            round(&mut scopes, &mut mgr, now + WATCH_EVERY),
            [scope_gone(UNIT)]
        );
        assert_eq!(scopes.take_launch_ends(), [launch_ended(UNIT, SCOPE)]);
        assert_eq!(scopes.on_unit_event(exited(0), now), Some(exited(0)));
        assert!(scopes.take_launch_ends().is_empty(), "once");
    }

    /// ADR-052 (RUY-1551): a frozen game killed from outside. Its scope goes, its unit (frozen,
    /// app-run cannot reap the game) lives on: the core is told once, nothing is held, and the
    /// unit's end that follows the core's thaw passes at once. It passes `on_unit_event` too.
    #[test]
    fn a_scope_gone_while_its_unit_lives_is_reported_once_and_its_end_then_passes() {
        let now = t0();
        let (mut scopes, mut mgr) = attached(now);
        mgr.set(gone_scope(SCOPE));
        let mut at = now + WATCH_EVERY;
        assert_eq!(round(&mut scopes, &mut mgr, at), [scope_gone(UNIT)]);
        for _ in 0..3 {
            at += WATCH_EVERY;
            assert!(round(&mut scopes, &mut mgr, at).is_empty(), "once");
        }
        assert_eq!(
            scopes.on_unit_event(scope_gone(UNIT), at),
            Some(scope_gone(UNIT))
        );
        let killed = UnitEvent::Exited {
            unit: UNIT.to_owned(),
            code: 9,
            signaled: true,
            launch_failed: None,
        };
        assert_eq!(scopes.on_unit_event(killed.clone(), at), Some(killed));
        assert_eq!(scopes.cpu_nsec(UNIT), None, "the run is forgotten");
    }

    /// Both ends in one look: the unit and its scope are gone together (an adopted run's watch
    /// sees both in one listing): one launch end, ahead of the run's end.
    #[test]
    fn both_ends_in_one_look_end_the_launch_once() {
        let now = t0();
        let (mut scopes, mut mgr) = attached(now);
        mgr.set(gone_scope(SCOPE));
        mgr.set(gone_scope(UNIT));
        assert!(round(&mut scopes, &mut mgr, now + WATCH_EVERY).is_empty());
        assert_eq!(scopes.on_unit_event(exited(0), now), Some(exited(0)));
        assert_eq!(scopes.take_launch_ends(), [launch_ended(UNIT, SCOPE)]);
    }

    /// The manager answers no look `MAX_MISSES` times while the run goes on: its scope counts as
    /// gone, and so the launch ends; one miss fewer ends nothing.
    #[test]
    fn the_launch_ends_after_max_misses() {
        let now = t0();
        let (mut scopes, mut mgr) = attached(now);
        mgr.down = true;
        let mut at = now;
        for _ in 0..MAX_MISSES - 1 {
            at += WATCH_EVERY;
            assert!(round(&mut scopes, &mut mgr, at).is_empty());
            assert!(scopes.take_launch_ends().is_empty());
        }
        at += WATCH_EVERY;
        assert!(round(&mut scopes, &mut mgr, at).is_empty());
        assert_eq!(scopes.take_launch_ends(), [launch_ended(UNIT, SCOPE)]);
        assert_eq!(scopes.on_unit_event(exited(0), at), Some(exited(0)));
        assert!(scopes.take_launch_ends().is_empty());
    }

    /// A run that never attached has no record: its end reports no launch end, nor does one
    /// whose record Platform1 refused (its `Ended` ends a record that landed late).
    #[test]
    fn a_run_that_never_attached_or_was_refused_ends_no_launch() {
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![starting_unit()]);
        round(&mut scopes, &mut mgr, now);
        assert_eq!(scopes.on_unit_event(exited(1), now), Some(exited(1)));
        assert!(scopes.take_launch_ends().is_empty());
        let (mut scopes, mut mgr) = attached(now);
        assert!(scopes.refuse(UNIT).is_some());
        mgr.set(gone_scope(SCOPE));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY);
        assert_eq!(scopes.on_unit_event(exited(15), now), None, "held");
        assert!(scopes.stopped(UNIT).is_some());
        assert!(scopes.take_launch_ends().is_empty());
    }

    fn sweep() -> Sweep {
        Sweep {
            by_player: false,
            x_server: false,
            user: USER.to_owned(),
            app_id: APP.to_owned(),
        }
    }

    #[test]
    fn the_end_of_a_run_sweeps_the_other_scopes_of_its_app() {
        // T-435, ACBR on the Dell: an Electron app's sandboxed zygote runs in a second scope the
        // Flatpak portal made, in the same second. RUY-1495: the run attaches the instance scope
        // its StatusText names, never the zygote's (even one that sorts first), counts the
        // zygote's CPU, and when the run ends the zygote's scope must go too.
        const ZYGOTE: &str = "app-flatpak-net.supertuxkart.SuperTuxKart-17.scope";
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        let mut mgr = FakeManager::new(vec![
            unit_show(1000, None),
            scope_show(ZYGOTE, 1000, Some(7)),
            scope_show(SCOPE, 1000, Some(5)),
        ]);
        round(&mut scopes, &mut mgr, now);
        assert_eq!(scopes.scope_of(UNIT).as_deref(), Some(SCOPE));
        assert_eq!(scopes.cpu_nsec(UNIT), Some(12), "the zygote is counted");
        assert_eq!(scopes.on_unit_event(exited(139), now), None);
        assert!(
            scopes.take_sweeps().is_empty(),
            "nothing while the run lives"
        );
        // The browser's scope is gone, the zygote's still lives: the end is handed on with a
        // sweep of the app's scopes, once.
        mgr.set(gone_scope(SCOPE));
        assert_eq!(
            round(&mut scopes, &mut mgr, now + WATCH_EVERY),
            [exited(139)]
        );
        assert_eq!(scopes.take_sweeps(), [sweep()]);
        assert!(scopes.take_sweeps().is_empty());
        round(&mut scopes, &mut mgr, now + WATCH_EVERY * 2);
        assert!(scopes.take_sweeps().is_empty());
    }

    #[test]
    fn every_way_a_run_ends_sweeps_once() {
        let now = t0();
        // The unit ends with no scope attached (not held): swept as it passes.
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        assert_eq!(scopes.on_unit_event(exited(0), now), Some(exited(0)));
        assert_eq!(scopes.take_sweeps(), [sweep()]);
        // The scope went first; the unit's end then passes and sweeps.
        let (mut scopes, mut mgr) = attached(now);
        mgr.set(gone_scope(SCOPE));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY);
        assert!(scopes.take_sweeps().is_empty(), "the unit still runs");
        assert_eq!(scopes.on_unit_event(exited(0), now), Some(exited(0)));
        assert_eq!(scopes.take_sweeps(), [sweep()]);
        // The manager stops answering: the held end is given up with a sweep.
        let (mut scopes, mut mgr) = attached(now);
        assert_eq!(scopes.on_unit_event(exited(0), now), None);
        mgr.down = true;
        let mut at = now;
        for _ in 0..MAX_MISSES {
            at += WATCH_EVERY;
            round(&mut scopes, &mut mgr, at);
        }
        assert_eq!(scopes.take_sweeps(), [sweep()]);
        // A start that failed before anything ran, and units it does not know: no sweep.
        let mut scopes = RunScopes::new();
        scopes.begin(UNIT, USER, APP, now);
        scopes.forget(UNIT);
        let other = UnitEvent::Exited {
            unit: "ruya-app-ruya-p1-org.x.Y.service".to_owned(),
            code: 0,
            signaled: false,
            launch_failed: None,
        };
        assert_eq!(scopes.on_unit_event(other.clone(), now), Some(other));
        assert!(scopes.take_sweeps().is_empty());
    }

    #[test]
    fn a_run_with_an_x_server_is_cleaned_up_after_once_however_it_ends() {
        // RUY-2311: the cleanup is the sweep's, after the end and before the core hears of it.
        let now = t0();
        let cleaned = Sweep {
            x_server: true,
            ..sweep()
        };
        // The unit's end while the game's scope lives: nothing yet; the scope's end: once.
        let (mut scopes, mut mgr) = attached(now);
        scopes.has_x_server(UNIT);
        assert_eq!(scopes.on_unit_event(exited(9), now), None);
        assert!(scopes.take_sweeps().is_empty(), "the game lives");
        mgr.set(gone_scope(SCOPE));
        round(&mut scopes, &mut mgr, now + WATCH_EVERY);
        assert_eq!(scopes.take_sweeps(), std::slice::from_ref(&cleaned));
        assert_eq!(scopes.on_unit_event(exited(9), now), Some(exited(9)));
        assert!(scopes.take_sweeps().is_empty(), "a second end of it");
        // The manager stops answering (it crashed): the end is given up, and cleaned up after.
        let (mut scopes, mut mgr) = attached(now);
        scopes.has_x_server(UNIT);
        assert_eq!(scopes.on_unit_event(exited(1), now), None);
        mgr.down = true;
        for n in 1..=MAX_MISSES {
            round(&mut scopes, &mut mgr, now + WATCH_EVERY * n);
        }
        assert_eq!(scopes.take_sweeps(), [cleaned]);
        // The next run of the app has no X server: nothing of the last one sticks.
        scopes.begin(UNIT, USER, APP, now);
        assert_eq!(scopes.on_unit_event(exited(0), now), Some(exited(0)));
        assert_eq!(scopes.take_sweeps(), [sweep()]);
    }

    #[test]
    fn stop_also_stops_the_scope() {
        use crate::spawner::control_command;
        // Every scope of the app the manager lists, by exact name (`app_scopes`), next to the
        // unit, not only the one the run attached (T-435: an Electron app's zygote may be it).
        const ZYGOTE: &str = "app-flatpak-net.supertuxkart.SuperTuxKart-17.scope";
        let scopes = [ZYGOTE.to_owned(), SCOPE.to_owned()];
        let stop =
            control_command(USER, &["stop", "--no-block"], UNIT, APP, &scopes).expect("stop");
        assert_eq!(
            stop,
            [
                "systemctl",
                "--user",
                "--no-pager",
                "--machine=ruya-p1@.host",
                "stop",
                "--no-block",
                UNIT,
                ZYGOTE,
                SCOPE,
            ]
        );
        // The kill of an overdue Stop reaches them too; with none listed, the unit alone.
        let kill = control_command(
            USER,
            &["kill", "--signal=SIGKILL", "--kill-whom=all"],
            UNIT,
            APP,
            &scopes,
        )
        .expect("kill");
        assert_eq!(&kill[kill.len() - 3..], [UNIT, ZYGOTE, SCOPE]);
        let bare = control_command(USER, &["stop"], UNIT, APP, &[]).expect("unit only");
        assert_eq!(bare.last().map(String::as_str), Some(UNIT));
        // Nothing foreign gets through.
        assert!(control_command(USER, &["stop"], UNIT, "../x", &[]).is_err());
        assert!(control_command(USER, &["stop"], UNIT, "org.x.*", &[]).is_err());
        assert!(control_command("root", &["stop"], UNIT, APP, &[]).is_err());
        let other = ["app-flatpak-org.other.Game-1.scope".to_owned()];
        assert!(control_command(USER, &["stop"], UNIT, APP, &other).is_err());
    }

    #[test]
    fn the_kill_of_a_run_whose_unit_ended_names_only_its_scopes() {
        use crate::spawner::{kill_target, thaw_and_kill, Answer, KILL_VERB};
        // The last `systemctl` of the kill, in a manager where nothing is frozen.
        let kill_command = |scopes: &[String], unit_ended: bool| {
            let mut last = Vec::new();
            let unit = kill_target(UNIT, scopes, unit_ended);
            thaw_and_kill(USER, unit, APP, scopes, |args| {
                last = args.to_vec();
                Answer::Said(String::new())
            })
            .map(|_| last)
        };
        // The Dell (2026-11-15, ACBR and SeriousSamClassic): the unit died of the stop's SIGTERM
        // and its end was held for the live scope; the kill named the unit too and systemctl
        // answered "Unit ... not loaded" (exit 1), so every such kill read as a failure. RUY-736:
        // while the end is held, the kill names the scopes alone.
        let now = t0();
        let (mut scopes, _) = attached(now);
        assert!(!scopes.unit_ended(UNIT), "the unit still runs");
        let listed = [SCOPE.to_owned()];
        let live = kill_command(&listed, scopes.unit_ended(UNIT)).expect("kill");
        assert_eq!(
            &live[live.len() - 2..],
            [UNIT, SCOPE],
            "both while the unit lives"
        );
        assert!(live.windows(3).any(|w| w == KILL_VERB));
        // The unit ends on the SIGTERM; the scope lives on and holds the run.
        assert_eq!(scopes.on_unit_event(exited(143), now), None);
        assert!(scopes.unit_ended(UNIT));
        let held = kill_command(&listed, scopes.unit_ended(UNIT)).expect("kill");
        assert!(
            !held.iter().any(|a| a == UNIT),
            "the gone unit is not named"
        );
        assert_eq!(held.last().map(String::as_str), Some(SCOPE));
        assert!(held.windows(3).any(|w| w == KILL_VERB));
        // With no scope listed (a listing that failed) the unit is named anyway: never no target.
        let bare = kill_command(&[], true).expect("kill");
        assert_eq!(bare.last().map(String::as_str), Some(UNIT));
        // A run that is not followed (unknown unit) has not "ended".
        assert!(!scopes.unit_ended("ruya-app-ruya-p1-org.x.Y.service"));
        // Nothing foreign gets through.
        let other = ["app-flatpak-org.other.Game-1.scope".to_owned()];
        assert!(kill_command(&other, true).is_err());
    }

    #[test]
    fn only_the_scopes_of_the_app_match() {
        assert!(is_app_scope(APP, SCOPE));
        for bad in [
            "app-flatpak-net.supertuxkart.SuperTuxKart-.scope",
            "app-flatpak-net.supertuxkart.SuperTuxKart-x1.scope",
            "app-flatpak-net.supertuxkart.SuperTuxKart-Extra-1.scope",
            "app-flatpak-net.supertuxkart.SuperTuxKart-1.service",
            "flatpak-net.supertuxkart.SuperTuxKart-1.scope",
            "app-flatpak-net.supertuxkart.SuperTuxKar-1.scope",
        ] {
            assert!(!is_app_scope(APP, bad), "{bad}");
        }
        assert!(!is_app_scope("bad id", "app-flatpak-bad id-1.scope"));
    }

    #[test]
    fn a_cpu_reading_of_a_unit_is_parsed_from_show() {
        use crate::spawner::parse_show;
        let text = "Id=a.scope\nLoadState=loaded\nActiveState=active\nCPUUsageNSec=1234\n\n\
                    Id=b.scope\nLoadState=loaded\nActiveState=active\nCPUUsageNSec=[not set]\n\n\
                    Id=c.scope\nLoadState=loaded\nActiveState=active\nCPUUsageNSec=18446744073709551615\n";
        let shows = parse_show(text);
        assert_eq!(
            shows.iter().map(|s| s.cpu_nsec).collect::<Vec<_>>(),
            [Some(1234), None, None]
        );
    }

    // Steam's games as child instances (ADR-041, RUY-1052).

    pub(crate) const STEAM: &str = "com.valvesoftware.Steam";
    pub(crate) const STEAM_UNIT: &str = "ruya-app-ruya-p1-com.valvesoftware.Steam.service";
    /// Steam's own sandbox (the run attaches it), its web helper's client scope, a game's scope,
    /// the same game's next scope (a launcher handing over), and UpdatingDRM's short scope.
    pub(crate) const ATTACHED: &str = "app-flatpak-com.valvesoftware.Steam-2192235278.scope";
    pub(crate) const CLIENT: &str = "app-flatpak-com.valvesoftware.Steam-3327064059.scope";
    pub(crate) const GAME: &str = "app-flatpak-com.valvesoftware.Steam-1623993748.scope";
    const GAME_NEXT: &str = "app-flatpak-com.valvesoftware.Steam-1700000000.scope";
    const DRM: &str = "app-flatpak-com.valvesoftware.Steam-1500000000.scope";

    /// Steam's launch unit after READY, naming `ATTACHED`.
    pub(crate) fn steam_unit() -> ShowUnit {
        ready_unit(STEAM_UNIT, "2192235278", 1000, None)
    }

    pub(crate) fn child() -> String {
        child_name(STEAM_UNIT, "70")
    }

    pub(crate) fn child_started(started: i64, frozen: bool) -> UnitEvent {
        UnitEvent::ChildStarted {
            parent: STEAM_UNIT.to_owned(),
            child: child(),
            appid: "70".to_owned(),
            started,
            frozen,
        }
    }

    /// Steam's run with its sandbox attached and its client scope probed (Steam's own).
    fn steam(now: Instant) -> (RunScopes, FakeManager) {
        let mut scopes = RunScopes::new();
        scopes.begin(STEAM_UNIT, USER, STEAM, now);
        scopes.follow_children(STEAM_UNIT);
        let mut mgr = FakeManager::new(vec![
            steam_unit(),
            scope_show(ATTACHED, 1001, None),
            scope_show(CLIENT, 1005, None),
        ]);
        assert_eq!(
            round(&mut scopes, &mut mgr, now),
            [identified(STEAM_UNIT, ATTACHED)]
        );
        assert_eq!(scopes.scope_of(STEAM_UNIT).as_deref(), Some(ATTACHED));
        (scopes, mgr)
    }

    #[test]
    fn a_game_scope_becomes_a_child_and_only_new_scopes_but_the_attached_one_are_probed() {
        let now = t0();
        let (mut scopes, mut mgr) = steam(now);
        assert_eq!(mgr.probed, [CLIENT], "never the attached scope");
        mgr.game(scope_show(GAME, 1100, None), "70");
        // Looked at every second, not every WATCH_EVERY.
        let now = now + ATTACH_EVERY;
        assert_eq!(
            round(&mut scopes, &mut mgr, now),
            [child_started(1100, false)]
        );
        assert_eq!(mgr.probed, [CLIENT, GAME]);
        // Probed once: later rounds ask nothing more and start nothing.
        for i in 1..5 {
            assert!(round(&mut scopes, &mut mgr, now + ATTACH_EVERY * i).is_empty());
        }
        assert_eq!(mgr.probed, [CLIENT, GAME]);
        // What a child's control and InstanceOfPid reach: its own scope only.
        assert_eq!(
            scopes.child(&child()),
            Some(ChildScopes {
                user: USER.to_owned(),
                app_id: STEAM.to_owned(),
                scopes: vec![GAME.to_owned()]
            })
        );
        assert_eq!(scopes.child_of_scope(USER, GAME), Some(child()));
        assert_eq!(scopes.child_of_scope(USER, ATTACHED), None);
        assert_eq!(scopes.child_of_scope(USER, CLIENT), None);
        assert_eq!(scopes.child_of_scope("ruya-p2", GAME), None);
        assert_eq!(scopes.child_scopes(STEAM_UNIT), [GAME]);
    }

    #[test]
    fn steam_attaches_the_scope_its_status_text_names_and_probes_an_earlier_one() {
        // RUY-1495: a scope of Steam that entered before Steam's own sandbox (the earliest, which
        // the attach took before) is not attached: it is probed like every scope but the attached
        // one.
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(STEAM_UNIT, USER, STEAM, now);
        scopes.follow_children(STEAM_UNIT);
        let mut mgr = FakeManager::new(vec![steam_unit(), scope_show(ATTACHED, 1003, None)]);
        mgr.game(scope_show(GAME, 1000, None), "70");
        assert_eq!(
            round(&mut scopes, &mut mgr, now),
            [identified(STEAM_UNIT, ATTACHED), child_started(1000, false)]
        );
        assert_eq!(scopes.scope_of(STEAM_UNIT).as_deref(), Some(ATTACHED));
        assert_eq!(mgr.probed, [GAME], "never the attached scope");
        assert_eq!(scopes.child_of_scope(USER, GAME), Some(child()));
    }

    #[test]
    fn a_run_without_children_probes_nothing() {
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(STEAM_UNIT, USER, STEAM, now);
        let mut mgr = FakeManager::new(vec![steam_unit(), scope_show(ATTACHED, 1001, None)]);
        mgr.game(scope_show(GAME, 1100, None), "70");
        round(&mut scopes, &mut mgr, now);
        round(&mut scopes, &mut mgr, now + WATCH_EVERY);
        assert!(mgr.probed.is_empty());
        assert_eq!(scopes.child(&child()), None);
    }

    #[test]
    fn a_drm_scope_then_the_game_scope_make_one_child_and_no_early_end() {
        let now = t0();
        let (mut scopes, mut mgr) = steam(now);
        // UpdatingDRM: its probe prints nothing (SteamGameId without SteamAppId), Steam's.
        mgr.set(scope_show(DRM, 1050, None));
        let mut events = round(&mut scopes, &mut mgr, now + ATTACH_EVERY);
        mgr.gone(DRM);
        // The game about 9 s after the DRM step.
        for i in 2..11 {
            events.extend(round(&mut scopes, &mut mgr, now + ATTACH_EVERY * i));
        }
        mgr.game(scope_show(GAME, 1060, None), "70");
        for i in 11..20 {
            events.extend(round(&mut scopes, &mut mgr, now + ATTACH_EVERY * i));
        }
        assert_eq!(events, [child_started(1060, false)]);
        assert_eq!(mgr.probed, [CLIENT, DRM, GAME]);
    }

    #[test]
    fn a_child_ends_when_none_of_its_scopes_has_existed_for_three_seconds() {
        let now = t0();
        let (mut scopes, mut mgr) = steam(now);
        mgr.game(scope_show(GAME, 1100, None), "70");
        let t = now + ATTACH_EVERY;
        assert_eq!(round(&mut scopes, &mut mgr, t).len(), 1);
        // A launcher hands over: its scope goes, the game's own scope comes within the grace.
        mgr.gone(GAME);
        assert!(round(&mut scopes, &mut mgr, t + ATTACH_EVERY).is_empty());
        mgr.game(scope_show(GAME_NEXT, 1103, None), "70");
        assert!(round(&mut scopes, &mut mgr, t + ATTACH_EVERY * 3).is_empty());
        assert_eq!(scopes.child_of_scope(USER, GAME_NEXT), Some(child()));
        assert!(round(&mut scopes, &mut mgr, t + ATTACH_EVERY * 6).is_empty());
        // The game ends: its last scope gone, the child ends 3 s later and not before.
        mgr.gone(GAME_NEXT);
        let gone = t + ATTACH_EVERY * 7;
        assert!(round(&mut scopes, &mut mgr, gone).is_empty());
        assert!(round(&mut scopes, &mut mgr, gone + ATTACH_EVERY).is_empty());
        assert!(round(&mut scopes, &mut mgr, gone + ATTACH_EVERY * 2).is_empty());
        assert_eq!(
            round(&mut scopes, &mut mgr, gone + CHILD_GRACE),
            [UnitEvent::Exited {
                unit: child(),
                code: 0,
                signaled: false,
                launch_failed: None,
            }]
        );
        assert_eq!(scopes.child(&child()), None);
        // Steam runs on.
        assert_eq!(scopes.scope_of(STEAM_UNIT).as_deref(), Some(ATTACHED));
    }

    #[test]
    fn the_end_of_steam_ends_its_children_before_its_own_end_is_handed_on() {
        let now = t0();
        let (mut scopes, mut mgr) = steam(now);
        mgr.game(scope_show(GAME, 1100, None), "70");
        assert_eq!(round(&mut scopes, &mut mgr, now + ATTACH_EVERY).len(), 1);
        let end = UnitEvent::Exited {
            unit: STEAM_UNIT.to_owned(),
            code: 0,
            signaled: false,
            launch_failed: None,
        };
        assert_eq!(
            scopes.on_unit_event(end.clone(), now),
            None,
            "held for the scope"
        );
        mgr.gone(ATTACHED);
        assert_eq!(
            round(&mut scopes, &mut mgr, now + ATTACH_EVERY * 2),
            [
                UnitEvent::Exited {
                    unit: child(),
                    code: 0,
                    signaled: false,
                    launch_failed: None,
                },
                end
            ]
        );
        assert_eq!(scopes.child(&child()), None);
    }

    /// ADR-052: Steam's sandbox killed from outside while its unit lives (frozen by a profile
    /// that left): its children end first, then the core hears that Steam's scope is gone.
    #[test]
    fn a_steam_scope_killed_from_outside_ends_its_children_then_reports_the_scope_gone() {
        let now = t0();
        let (mut scopes, mut mgr) = steam(now);
        mgr.game(scope_show(GAME, 1100, None), "70");
        assert_eq!(round(&mut scopes, &mut mgr, now + ATTACH_EVERY).len(), 1);
        mgr.gone(ATTACHED);
        assert_eq!(
            round(&mut scopes, &mut mgr, now + ATTACH_EVERY * 2),
            [
                UnitEvent::Exited {
                    unit: child(),
                    code: 0,
                    signaled: false,
                    launch_failed: None,
                },
                scope_gone(STEAM_UNIT)
            ]
        );
        assert_eq!(scopes.child(&child()), None);
    }

    #[test]
    fn adoption_probes_the_game_scopes_that_run_already_and_rebuilds_the_child() {
        let now = t0();
        let mut scopes = RunScopes::new();
        scopes.begin(STEAM_UNIT, USER, STEAM, now);
        scopes.follow_children(STEAM_UNIT);
        let mut game = scope_show(GAME, 1500, None);
        game.freezer_state = "frozen".to_owned();
        let mut mgr = FakeManager::new(vec![steam_unit(), scope_show(ATTACHED, 1001, None)]);
        mgr.game(game, "70");
        // The first look after the restart attaches Steam's sandbox and probes the game's (the
        // core sends no launch record for an adopted run).
        assert_eq!(
            round(&mut scopes, &mut mgr, now),
            [identified(STEAM_UNIT, ATTACHED), child_started(1500, true)]
        );
        assert_eq!(scopes.scope_of(STEAM_UNIT).as_deref(), Some(ATTACHED));
        assert_eq!(mgr.probed, [GAME]);
    }

    #[test]
    fn a_game_scope_probed_before_its_sandbox_started_is_probed_again_and_becomes_the_child() {
        let now = t0();
        let (mut scopes, mut mgr) = steam(now);
        mgr.game(scope_show(GAME, 1100, None), "70");
        mgr.early(GAME, 2);
        let mut events = Vec::new();
        for i in 1..6 {
            events.extend(round(&mut scopes, &mut mgr, now + ATTACH_EVERY * i));
        }
        assert_eq!(
            events,
            [child_started(1100, false)],
            "one child, after two undecided looks"
        );
        assert_eq!(mgr.probed, [CLIENT, GAME, GAME, GAME]);
    }

    #[test]
    fn a_scope_that_stays_undecided_is_probed_at_most_max_probes_times_then_is_steams() {
        let now = t0();
        let (mut scopes, mut mgr) = steam(now);
        mgr.set(scope_show(DRM, 1050, None));
        mgr.early(DRM, 1000);
        for i in 1..20 {
            assert!(round(&mut scopes, &mut mgr, now + ATTACH_EVERY * i).is_empty());
        }
        let asked = mgr.probed.iter().filter(|s| *s == DRM).count();
        assert_eq!(asked, MAX_PROBES as usize);
        // A scope whose sandbox is there without the ids is Steam's at the first probe.
        mgr.set(scope_show(GAME, 1100, None));
        round(&mut scopes, &mut mgr, now + ATTACH_EVERY * 20);
        round(&mut scopes, &mut mgr, now + ATTACH_EVERY * 21);
        assert_eq!(mgr.probed.iter().filter(|s| *s == GAME).count(), 1);
    }

    #[test]
    fn an_undecided_scope_holds_the_end_of_a_child_whose_scope_went() {
        let now = t0();
        let (mut scopes, mut mgr) = steam(now);
        mgr.game(scope_show(GAME, 1100, None), "70");
        assert_eq!(round(&mut scopes, &mut mgr, now + ATTACH_EVERY).len(), 1);
        // The launcher's scope goes, the game's next scope comes and is undecided for a while.
        mgr.gone(GAME);
        mgr.game(scope_show(GAME_NEXT, 1102, None), "70");
        mgr.early(GAME_NEXT, 4);
        let mut events = Vec::new();
        for i in 2..10 {
            events.extend(round(&mut scopes, &mut mgr, now + ATTACH_EVERY * i));
        }
        assert!(
            events.is_empty(),
            "no end while the next scope is undecided: {events:?}"
        );
        assert_eq!(scopes.child_of_scope(USER, GAME_NEXT), Some(child()));
    }
}
