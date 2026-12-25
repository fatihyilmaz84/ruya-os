//! The real spawner (Linux): every app is one transient service in the profile user's systemd
//! manager, started with `systemd-run --machine=<user>@.host --wait` (`spawner::launch_command`).
//! That process lives as long as the app and prints its start and end, which `RunFollower` turns
//! into `UnitEvent`s; `Stop` and the kill go to the same unit through `systemctl --machine=`.
//!
//! Why this and not the manager's D-Bus API: `--machine=<user>@.host` is the supported way for
//! root to reach another user's manager (it needs no access to `/run/user/<uid>`), and
//! `--wait` hands over the unit's end, which the manager forgets the moment a `--collect`ed unit
//! ends. The cost is one small process per running app.
//!
//! A profile user's manager has to outlive the session that `systemd-run` opens for its call
//! (logind stops an idle manager after ten seconds, taking the app with it), so the account is
//! made to linger before its first launch (`loginctl enable-linger`, idempotent). `ruya-profiles`
//! ends the manager and the linger when it deletes the profile.
//!
//! A restart of this service leaves the apps running (they belong to the users' managers), but
//! ends the `systemd-run --wait` processes that told us when they ended. `adopt_running` finds the
//! `ruya-app-*` units again and follows them over the connection of their user's watch (below,
//! `follow::Follower`, T-340): `Subscribe` and the `PropertiesChanged` / `UnitRemoved` signals give
//! the real exit status.
//!
//! **One watch per profile user's manager (RUY-1250):** a thread (`watch_user`, `Gate::watch`)
//! with one long-lived bus connection (`UserLink`), started when the user's first run is begun
//! (after `ensure_manager`) or adopted, shared by the scopes of every run and the adopted units,
//! and dropped when nothing of the user is followed any more, so an idle profile costs nothing.
//! The connection goes the way `systemctl --machine=<user>@.host --user` goes, which works under
//! this unit's hardening: zbus starts `systemd-run ... systemd-stdio-bridge --user`
//! (`follow::bridge_args`, a `unixexec:` address) and talks over its pipes; that is the one
//! process chain (and PAM session) of the connection's life. The listing after `Subscribe`
//! (`ListUnitsByPatterns`) and every later reading (`Properties.GetAll` of a unit's Unit
//! interface, `InactiveExitTimestamp` and `FreezerState`, and of its Scope or Service interface,
//! `CPUUsageNSec` and a service's `StatusText`; `Properties.Get` of `CPUUsageNSec` for the CPU
//! ticks) are bus calls on it. Only while the bridge is dead are the
//! units and scopes looked at with `systemctl show` (`follow::UserWatch`); the bridge is restarted
//! with a growing pause. Other threads poke the watch (`Gate::poke`) when a unit's end is held, a
//! probe's verdict came or a run began.
//!
//! `flatpak run` puts the game in its own `app-flatpak-<id>-<n>.scope`, outside the unit (T-363).
//! Every event goes through `Gate`: `scope::RunScopes` attaches the scope the unit's `StatusText`
//! names to its run (a run it cannot identify is stopped by the watch, `Sink::stop`, RUY-1495),
//! reads its CPU, and holds the unit's end until the scope is gone (from the watch's signals; without the
//! connection one `systemctl show` per manager and second at most); `Stop` and the kill name
//! every scope of the app.
//! When a run's end is handed on, the app's leftover scopes are stopped and their `failed` state
//! cleared first (`RunScopes::take_sweeps`, `spawner::sweep_commands`, T-435), and what an X11
//! run left is removed (`sweep_x_server`, RUY-2311).
//!
//! Steam's games are child instances (ADR-041, RUY-1052): a run whose app has `children = steam`
//! in the app table has each new scope probed (`steam-probe` as the profile user,
//! `spawner::steam_probe_command`) by a worker thread of its own (`probe_worker`), so a slow probe
//! never holds up a user's watch, and a child's name reaches only its own scopes
//! (`RunScopes::child`, `spawner::child_command`).

use std::collections::{HashMap, VecDeque};
use std::fs::File;
use std::os::unix::process::ExitStatusExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use async_channel::Sender;
use futures_lite::{future, StreamExt};
use zbus::connection::Builder;
use zbus::zvariant::{OwnedObjectPath, OwnedValue};
use zbus::{Connection, MatchRule, MessageStream};

use crate::apps::{AppTable, Children, Display, Freeze, APPS_DIR};
use crate::bounded::{run_bounded, run_bounded_status, run_capped};
use crate::follow::{
    bounded, bridge_args, deliver, drain, existence, sender_of, settle, signal_of, unit_path,
    usec_to_secs, Backoff, ManagerLink, Probe, Read, Signal, Sink, UserWatch, Wake, BRIDGE_PROGRAM,
};
use crate::scope::{Ask, ChildScopes, Late, ProbeRequest, RunScopes, Stop, Sweep};
use crate::spawner::{
    active_app_scopes, adopted_item, any_swap, app_scopes, app_slice, cancel_reclaim_command,
    child_command, control_command, control_groups_command, flatpak_app_installed,
    kill_setup_command, kill_target, kill_through_pid1, launch_command_in, list_scopes_command,
    outside_targets, park_audio_command, parse_control_groups, parse_profile_users, parse_show,
    pulse_start_command, reclaim_amount, reclaim_command, steam_probe_command, steam_url_command,
    sweep_commands, thaw_and_kill, unit_app_id, unit_name, x11_cleanup_command, Answer, LineTail,
    RunFollower, RunningUnit, ShowUnit, SHOW_PROPERTIES, STARTED_TIMESTAMP, STEAM_URL_RUNTIME_SECS,
    STOP_VERB, SWAP_COMMAND, THAW_VERB,
};
use crate::spawner::{
    AdoptLister, AudioJob, AudioQueue, DisplayMode, KillOutcome, Listing, ReclaimLedger,
    ScopeLister, Spawner, StopBy, UnitEvent, PARK_RETRY,
};
use crate::steam_probe::{parse_answer, Verdict, MAX_ANSWER};
use crate::stop_setup::KILLED_EXIT;
use crate::x11::display_mode_x11;
use ruya_flatpak::installation_for;
use std::ffi::OsString;
use zbus::address::transport::{Transport, Unixexec};
use zbus::Address;

/// `RuntimeDirectory=ruya-session` of the unit: where each app's `systemd-run` writes its status.
const LOG_DIR: &str = "/run/ruya-session";
/// How often the status file of a running `systemd-run` is read.
const POLL: Duration = Duration::from_millis(100);

type Registry = Arc<Mutex<HashMap<String, (String, String)>>>;

/// How to reach the watch thread of one profile user's manager (`watch_user`).
struct WatchHandle {
    /// Units adopted after a restart, for its `Follower`.
    adopt: std::sync::mpsc::Sender<Vec<String>>,
    /// Ends its wait early: a held end, a probe's verdict, a new run.
    poke: async_channel::Sender<()>,
}

/// The watch threads, by profile user: one while that user has a run followed (RUY-1250).
type Watchers = Arc<Mutex<HashMap<String, WatchHandle>>>;

/// The way every unit event takes to the core (T-363): the end of a unit whose Flatpak scope still
/// lives is held back by `RunScopes` until the scope is gone, and a unit leaves the registry (so
/// `Stop` and the kill stop reaching it) only when its end is handed on.
#[derive(Clone)]
struct Gate {
    events: Sender<UnitEvent>,
    /// unit -> (Unix user, app id), for the units that run: `Stop` and the kill need the user's
    /// manager and the app's scope.
    units: Registry,
    scopes: Arc<Mutex<RunScopes>>,
    watchers: Watchers,
    /// The probes of Steam's scopes, to `probe_worker`.
    probes: std::sync::mpsc::Sender<ProbeRequest>,
}

impl Sink for Gate {
    fn scopes(&self) -> &Mutex<RunScopes> {
        &self.scopes
    }

    fn sweep(&self, sweeps: Vec<Sweep>) {
        sweep(sweeps);
    }

    /// On the watch's thread and waited for (bounded): `RunScopes` hands the run's end on only
    /// after this (RUY-1495). Thawed first (ADR-052, RUY-1551): an adopted unit left frozen
    /// before a restart, whose scope is gone, is stopped here, and a frozen unit cannot handle
    /// the SIGTERM, so it would end only at systemd's stop timeout. A thaw of what is not frozen
    /// changes nothing.
    fn stop(&self, stop: &Stop) {
        let scopes = app_scopes_of(&stop.user, &stop.app_id).unwrap_or_default();
        control_app(
            &stop.user,
            &stop.unit,
            &stop.app_id,
            &scopes,
            &[THAW_VERB, STOP_VERB],
        );
    }

    /// On the thread of the watch, or of the stop whose listing missed them: a few bounded
    /// commands.
    fn late(&self, late: &Late) {
        let Late {
            unit,
            user,
            app_id,
            scopes,
            ask,
        } = late;
        eprintln!(
            "ruya-session: {unit}: {} came after its stop, stopped",
            scopes.join(" ")
        );
        match ask {
            Ask::Stop(by) => {
                if *by == StopBy::Player {
                    kill_setup(user, scopes);
                }
                match child_command(user, STOP_VERB, app_id, scopes) {
                    Ok(args) => {
                        run_bounded(&args, SYSTEMCTL_LIMIT);
                    }
                    Err(err) => eprintln!("ruya-session: stopping the scopes of {unit}: {err}"),
                }
            }
            // How it went is in the journal: nobody waits for it.
            Ask::Kill => drop(kill_app(user, None, app_id, scopes)),
        }
    }

    fn send(&self, event: UnitEvent) {
        Gate::send(self, event);
    }

    fn probe(&self, probes: Vec<ProbeRequest>) {
        queue_probes(self, &self.probes, probes);
    }
}

impl Gate {
    fn runs(&self) -> std::sync::MutexGuard<'_, RunScopes> {
        self.scopes.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// A unit's event from its `systemd-run --wait` (`Job`): a held end makes the user's watch
    /// look at the scope at once (the CPU now, and every second without the connection), a run's
    /// end that passes lets a watch with nothing left close at once (`Delivered::poke`).
    fn deliver(&self, event: UnitEvent) {
        if let Some(user) = deliver(self, event, Instant::now()).poke {
            self.poke(&user);
        }
    }

    /// Has the watch of `user`'s manager running (started when it is not), hands it the
    /// `adopted` units and pokes it. Taken under the watchers' lock, which a watch that ends
    /// takes too (`watch_user`), so a run begun meanwhile is never left without one.
    fn watch(&self, user: &str, adopted: Vec<String>) -> Result<(), String> {
        let mut watchers = self.watchers.lock().unwrap_or_else(|e| e.into_inner());
        if !watchers.contains_key(user) {
            let (adopt, adopted_rx) = std::sync::mpsc::channel();
            let (poke, poked) = async_channel::bounded(1);
            let gate = self.clone();
            let who = user.to_owned();
            std::thread::Builder::new()
                .name("watch".to_owned())
                .spawn(move || watch_user(who, gate, adopted_rx, poked))
                .map_err(|err| format!("cannot watch the manager of {user}: {err}"))?;
            watchers.insert(user.to_owned(), WatchHandle { adopt, poke });
        }
        if let Some(handle) = watchers.get(user) {
            if !adopted.is_empty() {
                let _ = handle.adopt.send(adopted);
            }
            let _ = handle.poke.try_send(());
        }
        Ok(())
    }

    /// Ends the wait of `user`'s watch (a full poke queue is a poke already).
    fn poke(&self, user: &str) {
        let watchers = self.watchers.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(handle) = watchers.get(user) {
            let _ = handle.poke.try_send(());
        }
    }

    fn send(&self, event: UnitEvent) {
        if let UnitEvent::Exited { unit, .. } | UnitEvent::ExecFailed { unit } = &event {
            self.units
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .remove(unit);
        }
        let _ = self.events.send_blocking(event);
    }
}

/// How long one `steam-probe` may take (its unit has `RuntimeMaxSec=3`).
const PROBE_LIMIT: Duration = Duration::from_secs(4);

/// One `steam-probe` (bounded, its stdout capped at `MAX_ANSWER`) and its verdict. A probe that
/// fails, times out or prints nothing leaves its scope to the parent, with one journal line; an
/// undecided one is asked again by `RunScopes` (`MAX_PROBES`).
fn probe(ProbeRequest { unit, user, scope }: &ProbeRequest) -> Verdict {
    let args = match steam_probe_command(user, scope) {
        Ok(args) => args,
        Err(err) => {
            eprintln!("ruya-session: {unit}: {scope} not probed: {err}");
            return Verdict::Parent;
        }
    };
    let Some(ran) = run_capped(&args, PROBE_LIMIT, MAX_ANSWER) else {
        eprintln!("ruya-session: {unit}: no answer for {scope}, left to Steam");
        return Verdict::Parent;
    };
    let verdict = parse_answer(ran.code, &ran.text());
    if verdict == Verdict::Parent {
        eprintln!("ruya-session: {unit}: {scope} is Steam's own");
    }
    verdict
}

/// Hands a probe's verdict to `RunScopes`; a child that starts is sent on. The user's watch is
/// poked: an undecided scope is probed again a second later, and a child's end may have waited
/// for this verdict.
fn settle_probe(gate: &Gate, request: &ProbeRequest, verdict: Verdict) {
    let started = gate
        .scopes
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .probed(&request.unit, &request.scope, verdict);
    if let Some(event) = started {
        gate.send(event);
    }
    gate.poke(&request.user);
}

/// Runs the probes the users' watches queue, one after the other, so a watch never waits for
/// one (a hung probe would hold up the scope looks and child ends of every profile). The verdict
/// goes straight to `RunScopes` under its lock, as the watches' own answers do.
fn probe_worker(gate: Gate, jobs: std::sync::mpsc::Receiver<ProbeRequest>) {
    for request in jobs {
        let verdict = probe(&request);
        settle_probe(&gate, &request, verdict);
    }
}

/// Queues the probes `apply` asked for (`RunScopes::take_probes`). Without a worker (it could not
/// be started) a scope is the parent's at once, so no probe stays out and holds a child's end.
fn queue_probes(
    gate: &Gate,
    worker: &std::sync::mpsc::Sender<ProbeRequest>,
    probes: Vec<ProbeRequest>,
) {
    for request in probes {
        if let Err(std::sync::mpsc::SendError(request)) = worker.send(request) {
            eprintln!(
                "ruya-session: {}: {} not probed: no probe worker",
                request.unit, request.scope
            );
            settle_probe(gate, &request, Verdict::Parent);
        }
    }
}

/// Is `app_id` a parent of child instances (the app table's `children = steam`)?
fn has_children(table: &AppTable, app_id: &str) -> bool {
    table.children(app_id) == Some(Children::Steam)
}

/// The watch of one profile user's manager (`follow::UserWatch`), on its own thread with its own
/// connection, until nothing of that user is followed any more: then the connection (and its
/// bridge) is dropped, so an idle profile costs nothing (RUY-1250).
fn watch_user(
    user: String,
    gate: Gate,
    adopted: std::sync::mpsc::Receiver<Vec<String>>,
    poked: async_channel::Receiver<()>,
) {
    let mut link = UserLink::new(&user, poked);
    let mut watch = UserWatch::new(&user);
    loop {
        while let Ok(units) = adopted.try_recv() {
            watch.adopt(&units);
        }
        if watch.step(&mut link, &gate) {
            continue;
        }
        // Lock order: the watchers, then the scopes (`Gate::watch` takes only the first).
        let mut watchers = gate.watchers.lock().unwrap_or_else(|e| e.into_inner());
        let mut more = false;
        while let Ok(units) = adopted.try_recv() {
            watch.adopt(&units);
            more = true;
        }
        let runs = gate
            .scopes
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .has_runs(&user);
        if more || runs || watch.adopted_left() {
            continue;
        }
        watchers.remove(&user);
        return;
    }
}

/// How long one `systemctl` of `Stop`, the kill or a sweep may take: a manager that does not
/// answer must not hold up its user's watch (a sweep runs on it) or a `Stop` for long.
const SYSTEMCTL_LIMIT: Duration = Duration::from_secs(5);

/// The scopes of `app_id` loaded in `user`'s manager (any state), by exact name: the glob
/// listing filtered by `app_scopes`, so a sibling app whose id starts with `<app_id>-` is never
/// among them (T-435). `None` when the manager could not be asked.
fn app_scopes_of(user: &str, app_id: &str) -> Option<Vec<String>> {
    match ask(&list_scopes_command(user, app_id).ok()?) {
        Answer::Said(out) => Some(app_scopes(app_id, &out)),
        Answer::Refused | Answer::Silent => None,
    }
}

/// One `systemctl`, bounded (`SYSTEMCTL_LIMIT`): its output, or whether the manager refused (its
/// words are in the journal) or gave no answer at all.
fn ask(args: &[String]) -> Answer {
    match run_bounded_status(args, SYSTEMCTL_LIMIT) {
        Some((true, out)) => Answer::Said(out),
        Some((false, _)) => {
            eprintln!("ruya-session: {} failed", args.join(" "));
            Answer::Refused
        }
        None => Answer::Silent,
    }
}

/// Ends `scopes` at once when nothing but the sandbox's own set-up runs in them (`stop_setup`,
/// RUY-2097): the SIGTERM that follows would be lost. Everything else (an app process, a helper that
/// fails or gives no answer) leaves them for that SIGTERM. Only for a Stop of the player.
fn kill_setup(user: &str, scopes: &[String]) {
    if scopes.is_empty() {
        return;
    }
    match kill_setup_command(user, scopes) {
        Ok(args) => {
            if run_capped(&args, PROBE_LIMIT, MAX_ANSWER)
                .is_some_and(|r| r.code == Some(KILLED_EXIT))
            {
                eprintln!(
                    "ruya-session: {} ended before the app ran",
                    scopes.join(" ")
                );
            }
        }
        Err(err) => eprintln!("ruya-session: {err}"),
    }
}

/// `verbs`, one `systemctl` each and in order, on the run `unit` of `app_id` in `user`'s manager:
/// the unit and `scopes`, every scope of the app as just listed, named exactly (`app_scopes_of`,
/// `control_command`, T-435). Each is bounded (`SYSTEMCTL_LIMIT`); a failure is logged and the
/// next verb still runs.
fn control_app(user: &str, unit: &str, app_id: &str, scopes: &[String], verbs: &[&[&str]]) {
    for verb in verbs {
        match control_command(user, verb, unit, app_id, scopes) {
            Ok(args) => {
                run_bounded(&args, SYSTEMCTL_LIMIT);
            }
            Err(err) => eprintln!("ruya-session: systemctl {} {unit}: {err}", verb.join(" ")),
        }
    }
}

/// The kill of a run, or of a child instance (`unit` is `None`), as `thaw_and_kill` does it: up to
/// three `systemctl`, each bounded (`SYSTEMCTL_LIMIT`), its failure logged. What it thawed is in
/// the journal. When the manager gives no answer, PID 1 kills (`kill_outside`). An error, logged
/// too, when something may still live.
fn kill_app(user: &str, unit: Option<&str>, app_id: &str, scopes: &[String]) -> Result<(), String> {
    let killed = thaw_and_kill(user, unit, app_id, scopes, ask)
        .inspect_err(|err| eprintln!("ruya-session: no kill of {app_id} of {user}: {err}"))?;
    if !killed.thawed.is_empty() {
        eprintln!(
            "ruya-session: thawed {} (before the kill)",
            killed.thawed.join(" ")
        );
    }
    if killed.silent {
        kill_outside(user, unit, app_id, scopes)?;
    }
    Ok(())
}

/// How long the processes of a cgroup PID 1 has killed get to go (`kill_outside`).
const GONE_LIMIT: Duration = Duration::from_secs(2);

/// The kill of what `kill_app` names when the user's manager gives no answer (RUY-2311): it is
/// stuck, and every call through it would be lost. The cgroups are read from the kernel and killed
/// by PID 1 (`kill_through_pid1`), which frees a manager that waits for a process in one of them.
/// The cgroups it killed; an error, logged too, when one still has a process.
fn kill_outside(
    user: &str,
    unit: Option<&str>,
    app_id: &str,
    scopes: &[String],
) -> Result<Vec<String>, String> {
    eprintln!("ruya-session: the manager of {user} gives no answer: PID 1 kills {app_id}");
    let kill = || {
        let uid = ruya_users::uid_of(user).ok_or_else(|| format!("no uid for {user}"))?;
        let slice = PathBuf::from(format!("/sys/fs/cgroup{}", app_slice(uid)));
        let present = match std::fs::read_dir(&slice) {
            Ok(entries) => entries
                .flatten()
                .filter_map(|e| e.file_name().into_string().ok())
                .collect(),
            // The manager is gone, and every app of it.
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => Vec::new(),
            Err(err) => return Err(format!("{}: {err}", slice.display())),
        };
        let targets = outside_targets(unit, app_id, scopes, &present);
        let run = |args: &[String]| drop(ask(args));
        kill_through_pid1(uid, &targets, run, |name| still_lives(&slice.join(name)))?;
        Ok(targets)
    };
    kill()
        .inspect(|done| match done.as_slice() {
            [] => eprintln!("ruya-session: nothing of {app_id} of {user} was left to kill"),
            _ => eprintln!("ruya-session: PID 1 killed {}", done.join(" ")),
        })
        .inspect_err(|err| eprintln!("ruya-session: no kill of {app_id} of {user}: {err}"))
}

/// Does the cgroup at `path`, just killed, still have a process after `GONE_LIMIT`? One that is
/// gone has none; one that cannot be read may.
fn still_lives(path: &Path) -> bool {
    let deadline = Instant::now() + GONE_LIMIT;
    loop {
        let lives = match std::fs::read_to_string(path.join("cgroup.events")) {
            Ok(events) => !events.lines().any(|line| line == "populated 0"),
            Err(_) => path.exists(),
        };
        if !lives || Instant::now() >= deadline {
            return lives;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// Clears what is left of the runs that ended, all of it over before their ends are handed on, so
/// the core can start no new run of the app meanwhile: the app's own scopes as listed now
/// (`spawner::sweep_commands`; each `systemctl` is bounded, and the stop is `--no-block`, so this
/// is quick), then the files of the run's X server (`sweep_x_server`), whether the scopes could be
/// listed or not.
fn sweep(sweeps: Vec<Sweep>) {
    for Sweep {
        user,
        app_id,
        by_player,
        x_server,
    } in sweeps
    {
        if let Some(scopes) = app_scopes_of(&user, &app_id) {
            sweep_scopes(&user, &app_id, &scopes, by_player);
        }
        if x_server {
            sweep_x_server(&user, &app_id);
        }
    }
}

/// Stops the scopes that a run of `app_id` left and clears their `failed` state.
fn sweep_scopes(user: &str, app_id: &str, scopes: &[String], by_player: bool) {
    if by_player {
        kill_setup(user, scopes);
    }
    match sweep_commands(user, app_id, scopes) {
        Ok(commands) => {
            for args in commands {
                run_bounded(&args, SYSTEMCTL_LIMIT);
            }
        }
        Err(err) => eprintln!("ruya-session: no sweep for {app_id} of {user}: {err}"),
    }
}

/// Removes what a run of `app_id` left of its X server (`x11::run_cleanup`, as the profile user:
/// this service sees neither `/run/user` nor `/tmp`). Bounded; one that fails leaves a directory
/// and a socket, which app-run clears at the app's next start.
fn sweep_x_server(user: &str, app_id: &str) {
    match x11_cleanup_command(user, app_id) {
        Ok(args) => {
            run_bounded(&args, PROBE_LIMIT);
        }
        Err(err) => eprintln!("ruya-session: no X cleanup for {app_id} of {user}: {err}"),
    }
}

/// How long one `ruya-devices --park-audio` run may take (its unit has `RuntimeMaxSec=15`).
const PARK_LIMIT: Duration = Duration::from_secs(20);
/// How long one reclaim may take (its unit has `RuntimeMaxSec=30`).
const RECLAIM_LIMIT: Duration = Duration::from_secs(40);
/// How often the swap state is read again (`swap_active` answers from the last reading).
const SWAP_EVERY: Duration = Duration::from_secs(60);

/// Runs the sound requests one after the other, so a Thaw's request is never overtaken by the
/// Freeze's before it; a newer request of a user replaces a queued one, and a failed one is tried
/// again `PARK_RETRY` later, up to `PARK_TRIES` in all, unless a newer one of that user came in
/// meanwhile (`AudioQueue`). Each request is the whole state of that user (`park.rs` in
/// ruya-devices), so the newest is all that matters.
fn park_audio_worker(jobs: std::sync::mpsc::Receiver<AudioJob>) {
    use std::sync::mpsc::RecvTimeoutError;
    let mut queue = AudioQueue::default();
    loop {
        if queue.is_empty() {
            match jobs.recv() {
                Ok(job) => queue.push(job),
                Err(_) => return,
            }
        }
        while let Ok(job) = jobs.try_recv() {
            queue.push(job);
        }
        let Some((job, tries)) = queue.pop() else {
            continue;
        };
        if tries > 0 {
            // The pause before a retry still takes in new requests; a newer one of this user
            // replaces the retry.
            let until = Instant::now() + PARK_RETRY;
            while let Some(left) = until.checked_duration_since(Instant::now()) {
                match jobs.recv_timeout(left) {
                    Ok(newer) => queue.push(newer),
                    Err(RecvTimeoutError::Timeout) => break,
                    Err(RecvTimeoutError::Disconnected) => return,
                }
            }
            if queue.has(&job.0) {
                continue;
            }
        }
        let (user, frozen, running) = &job;
        let args = match park_audio_command(user, frozen, running) {
            Ok(args) => args,
            Err(err) => {
                eprintln!("ruya-session: no park-audio for {user}: {err}");
                continue;
            }
        };
        let started = Instant::now();
        let done = run_bounded(&args, PARK_LIMIT).is_some();
        eprintln!(
            "ruya-session: park-audio {user} frozen=[{}] running=[{}]: {} in {} ms (try {})",
            frozen.join(","),
            running.join(","),
            if done { "done" } else { "failed" },
            started.elapsed().as_millis(),
            tries + 1
        );
        if !done && !queue.failed(job.clone(), tries) {
            eprintln!("ruya-session: park-audio {user}: given up (or a newer request is queued)");
        }
    }
}

/// Reads the swap state every `SWAP_EVERY` into `swap` (T-466), so `swap_active` never blocks the
/// core's tick (it runs under the session lock).
fn watch_swap(swap: Arc<std::sync::atomic::AtomicBool>) {
    let args: Vec<String> = SWAP_COMMAND.iter().map(|s| (*s).to_owned()).collect();
    loop {
        let on = run_bounded(&args, SYSTEMCTL_LIMIT).is_some_and(|out| any_swap(&out));
        swap.store(on, std::sync::atomic::Ordering::Relaxed);
        std::thread::sleep(SWAP_EVERY);
    }
}

/// `memory.current` of a cgroup (a path as `ControlGroup` gives it), in bytes.
fn memory_current(cgroup: &str) -> Option<u64> {
    std::fs::read_to_string(format!("/sys/fs/cgroup{cgroup}/memory.current"))
        .ok()
        .and_then(|s| s.trim().parse().ok())
}

/// The reclaim of one frozen app (T-466), on its own thread: the unit and the app's active scopes,
/// their cgroups from the manager, `reclaim_amount` of each one's `memory.current`, written by a
/// transient unit of the profile user (`reclaim_command`). Logs what it asked and what moved.
///
/// Returns false when the unit could not be started or timed out: the ledger keeps its entry then
/// (`ReclaimLedger::settle`), so the next thaw stops an older unit that may still run (RUY-593).
fn reclaim_app(
    unit: String,
    user: String,
    app_id: String,
    ledger: &ReclaimLedger,
    token: u64,
) -> bool {
    let Some(listing) = list_scopes_command(&user, &app_id)
        .ok()
        .and_then(|args| run_bounded(&args, SYSTEMCTL_LIMIT))
    else {
        eprintln!("ruya-session: {unit}: no reclaim, the scopes could not be listed");
        return true;
    };
    let mut units = vec![unit.clone()];
    units.extend(active_app_scopes(&app_id, &listing));
    let Some(text) = control_groups_command(&user, &units)
        .ok()
        .and_then(|args| run_bounded(&args, SYSTEMCTL_LIMIT))
    else {
        eprintln!("ruya-session: {unit}: no reclaim, the cgroups could not be read");
        return true;
    };
    let cgroups = parse_control_groups(&text);
    let before: Vec<(String, u64)> = cgroups
        .iter()
        .filter_map(|cg| memory_current(cg).map(|bytes| (cg.clone(), bytes)))
        .collect();
    let targets: Vec<(u64, String)> = before
        .iter()
        .map(|(cg, bytes)| (reclaim_amount(*bytes), cg.clone()))
        .filter(|(amount, _)| *amount > 0)
        .collect();
    let args = match reclaim_command(&user, &app_id, &targets) {
        Ok(args) => args,
        Err(err) => {
            eprintln!("ruya-session: {unit}: no reclaim: {err}");
            return true;
        }
    };
    if let Err(why) = ledger.try_start(&unit, token) {
        eprintln!("ruya-session: {unit}: no reclaim, {}", why.reason());
        return true;
    }
    let started = Instant::now();
    let done = run_bounded(&args, RECLAIM_LIMIT).is_some();
    let mib = |b: u64| b / (1024 * 1024);
    let was: u64 = before.iter().map(|(_, b)| b).sum();
    let now: u64 = before.iter().filter_map(|(cg, _)| memory_current(cg)).sum();
    let asked: u64 = targets.iter().map(|(a, _)| a).sum();
    eprintln!(
        "ruya-session: {unit}: memory reclaim {} in {} ms: asked {} MiB of {} cgroups, memory.current {} -> {} MiB",
        if done { "done" } else { "failed" },
        started.elapsed().as_millis(),
        mib(asked),
        targets.len(),
        mib(was),
        mib(now)
    );
    done
}

pub struct SystemdSpawner {
    log_dir: PathBuf,
    gate: Gate,
    /// The sound requests, to `park_audio_worker` (T-466).
    audio: Mutex<std::sync::mpsc::Sender<AudioJob>>,
    /// Is swap active, as `watch_swap` last read it (T-466).
    swap: Arc<std::sync::atomic::AtomicBool>,
    /// The reclaims whose unit was started, for `cancel_reclaim` (RUY-573).
    reclaims: Arc<ReclaimLedger>,
    /// Did the last `adopt_running` fail to ask loginctl or a profile's manager (RUY-23)?
    adopt_failed: Arc<std::sync::atomic::AtomicBool>,
}

impl SystemdSpawner {
    pub fn new(events: Sender<UnitEvent>) -> Self {
        let (probes, probe_jobs) = std::sync::mpsc::channel();
        let gate = Gate {
            events,
            units: Arc::new(Mutex::new(HashMap::new())),
            scopes: Arc::new(Mutex::new(RunScopes::new())),
            watchers: Arc::new(Mutex::new(HashMap::new())),
            probes,
        };
        let prober = gate.clone();
        if let Err(err) = std::thread::Builder::new()
            .name("steam-probe".to_owned())
            .spawn(move || probe_worker(prober, probe_jobs))
        {
            eprintln!("ruya-session: cannot probe Steam's scopes: its games stay Steam's: {err}");
        }
        let (audio, jobs) = std::sync::mpsc::channel();
        if let Err(err) = std::thread::Builder::new()
            .name("park-audio".to_owned())
            .spawn(move || park_audio_worker(jobs))
        {
            eprintln!("ruya-session: cannot park the sound of frozen apps: {err}");
        }
        let swap = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let watched = Arc::clone(&swap);
        if let Err(err) = std::thread::Builder::new()
            .name("swap".to_owned())
            .spawn(move || watch_swap(watched))
        {
            eprintln!("ruya-session: cannot watch the swap: no memory is reclaimed: {err}");
        }
        SystemdSpawner {
            log_dir: PathBuf::from(LOG_DIR),
            gate,
            audio: Mutex::new(audio),
            swap,
            reclaims: Arc::new(ReclaimLedger::default()),
            adopt_failed: Arc::new(std::sync::atomic::AtomicBool::new(false)),
        }
    }

    fn owner_of(&self, unit: &str) -> Result<(String, String), String> {
        self.gate
            .units
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(unit)
            .cloned()
            .ok_or_else(|| format!("no running unit {unit}"))
    }

    /// The child instance `name` (ADR-041) and the scopes it had as its user's watch saw them last.
    fn child(&self, name: &str) -> Option<ChildScopes> {
        self.gate
            .scopes
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .child(name)
    }

    /// `ask` of a child's own scopes only (`child_command`), on its own thread like `systemctl`.
    fn child_systemctl(
        &self,
        child: ChildScopes,
        name: &str,
        ask: Ask,
    ) -> Result<KillOutcome, String> {
        // Built here, so a child with nothing left is the caller's error, not only a log line.
        let stop = child_command(&child.user, STOP_VERB, &child.app_id, &child.scopes)?;
        let failed = format!("cannot start a thread for {name}");
        let (went, outcome) = async_channel::bounded(1);
        std::thread::Builder::new()
            .name("systemctl".to_owned())
            .spawn(move || match ask {
                Ask::Stop(_) => {
                    run_bounded(&stop, SYSTEMCTL_LIMIT);
                }
                Ask::Kill => {
                    let killed = kill_app(&child.user, None, &child.app_id, &child.scopes);
                    let _ = went.try_send(killed);
                }
            })
            .map(|_| outcome)
            .map_err(|err| format!("{failed}: {err}"))
    }

    /// `systemctl --user --machine=<user>@.host <verb>... <unit> <scope>...` on its own thread:
    /// it talks to the bus and must not hold up a D-Bus call. Its failure is logged; the run's end
    /// (or the kill after the grace time) is what the core acts on. The scopes are the app itself
    /// (every one of the app's, listed first and named exactly, `app_scopes_of`,
    /// `control_command`, T-435); the unit is its `flatpak run` front end. The kill
    /// (`kill_app`) thaws first what is frozen (RUY-2300), and leaves out a unit that has ended
    /// already while a scope holds the run (`kill_target`, RUY-736). The run knows of it from
    /// before the listing until it is over (`RunScopes::command`): a scope that starts meanwhile is
    /// asked the same, and the run's end is not handed on while a command could still reach a
    /// relaunch. A manager that does not even answer the listing of a kill is asked nothing more:
    /// PID 1 kills (`kill_outside`, RUY-2311). How a kill went is sent on the returned channel,
    /// before the run's end can be handed on; a stop sends nothing.
    fn systemctl(&self, unit: &str, ask: Ask) -> Result<KillOutcome, String> {
        if let Some(child) = self.child(unit) {
            return self.child_systemctl(child, unit, ask);
        }
        let (user, app_id) = self.owner_of(unit)?;
        // Checked here, so a bad name is the caller's error, not only a log line.
        control_command(&user, STOP_VERB, unit, &app_id, &[])?;
        let failed = format!("cannot start a thread for {unit}");
        let unit = unit.to_owned();
        let gate = self.gate.clone();
        gate.runs().command(&unit, ask);
        let done = {
            let (gate, unit, user) = (gate.clone(), unit.clone(), user.clone());
            move || {
                settle(&gate, |runs| runs.command_done(&unit).into_iter().collect());
                gate.poke(&user);
            }
        };
        let undone = done.clone();
        let (went, outcome) = async_channel::bounded(1);
        let spawned = std::thread::Builder::new()
            .name("systemctl".to_owned())
            .spawn(move || {
                let listed = |found: bool| {
                    settle(&gate, |runs| {
                        runs.command_listed(&unit, ask, found);
                        Vec::new()
                    });
                };
                let answer = match list_scopes_command(&user, &app_id) {
                    Ok(args) => self::ask(&args),
                    Err(_) => Answer::Refused,
                };
                let scopes = match &answer {
                    Answer::Said(out) => app_scopes(&app_id, out),
                    Answer::Refused | Answer::Silent => Vec::new(),
                };
                match ask {
                    Ask::Kill if answer == Answer::Silent => {
                        let killed = kill_outside(&user, Some(&unit), &app_id, &[]);
                        listed(killed.iter().flatten().any(|name| *name != unit));
                        let _ = went.try_send(killed.map(|_| ()));
                    }
                    Ask::Stop(by) => {
                        listed(!scopes.is_empty());
                        if by == StopBy::Player {
                            kill_setup(&user, &scopes);
                        }
                        control_app(&user, &unit, &app_id, &scopes, &[STOP_VERB]);
                    }
                    Ask::Kill => {
                        listed(!scopes.is_empty());
                        let ended = gate.runs().unit_ended(&unit);
                        let named = kill_target(&unit, &scopes, ended);
                        let _ = went.try_send(kill_app(&user, named, &app_id, &scopes));
                    }
                }
                done();
            });
        spawned.map(|_| outcome).map_err(|err| {
            undone();
            format!("{failed}: {err}")
        })
    }

    /// `systemctl --user --machine=<user>@.host freeze|thaw <unit> <scope>...` (T-457), on the
    /// caller's thread and waited for: the answer says whether it worked. The scopes are the app's
    /// active ones, listed first and named exactly (`active_app_scopes`, `control_command`), so
    /// both scopes of an Electron app are reached and a sibling app never is. Each `systemctl` is
    /// bounded (`SYSTEMCTL_LIMIT`); a listing that fails is an error (freezing the front end alone
    /// would leave the game running). A child instance is its own scopes only; a parent's own
    /// freeze leaves its children's scopes out (each child has its own `frozen`, ADR-041 point 7).
    fn freezer(&self, unit: &str, verb: &[&str]) -> Result<(), String> {
        let args = if let Some(child) = self.child(unit) {
            child_command(&child.user, verb, &child.app_id, &child.scopes)?
        } else {
            let (user, app_id) = self.owner_of(unit)?;
            let scopes = own_active_scopes(&user, &app_id, &self.child_scopes(unit))?;
            control_command(&user, verb, unit, &app_id, &scopes)?
        };
        run_bounded(&args, SYSTEMCTL_LIMIT)
            .map(|_| ())
            .ok_or_else(|| format!("systemctl {} {unit} failed", verb.join(" ")))
    }

    /// Every scope of the run `unit`'s child instances, as its user's watch saw them last.
    fn child_scopes(&self, unit: &str) -> Vec<String> {
        self.gate
            .scopes
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .child_scopes(unit)
    }
}

/// The active scopes of `app_id` in `user`'s manager but `children` (a parent's children's own
/// scopes, ADR-041 point 7): what a freeze of a parent instance reaches besides its unit, and
/// whom Platform1 knows it by (RUY-1099). Listed now and named exactly (`active_app_scopes`);
/// bounded (`SYSTEMCTL_LIMIT`); an error when the manager could not be asked.
fn own_active_scopes(user: &str, app_id: &str, children: &[String]) -> Result<Vec<String>, String> {
    let list = list_scopes_command(user, app_id)?;
    let listing = run_bounded(&list, SYSTEMCTL_LIMIT)
        .ok_or_else(|| format!("cannot list the scopes of {app_id} of {user}"))?;
    Ok(active_app_scopes(app_id, &listing)
        .into_iter()
        .filter(|s| !children.contains(s))
        .collect())
}

impl Spawner for SystemdSpawner {
    fn is_installed(&self, app_id: &str) -> bool {
        flatpak_app_installed(installation_for(app_id).root(), app_id)
    }

    /// `systemctl --machine=ruya-shell@.host --user start ruya-pulse@<user>.service`, the same
    /// path as the app units, and waits for it: the unit counts as started once its socket
    /// listens (its `ExecStartPost`), so the app never looks too early. Quick when the server
    /// already runs (every launch after the first). Runs under the session lock, so it is
    /// bounded: the unit gives up after 5 s, and the `systemctl` child is killed after 10 s.
    fn start_sound(&self, user: &str) -> Result<(), String> {
        const LIMIT: Duration = Duration::from_secs(10);
        let args = pulse_start_command(user)?;
        let what = args.join(" ");
        let mut child = Command::new(&args[0])
            .args(&args[1..])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::inherit())
            .spawn()
            .map_err(|err| format!("{what}: {err}"))?;
        let deadline = Instant::now() + LIMIT;
        loop {
            match child.try_wait() {
                Ok(Some(status)) if status.success() => return Ok(()),
                Ok(Some(status)) => return Err(format!("{what} failed: {status}")),
                Ok(None) if Instant::now() >= deadline => {
                    let _ = child.kill();
                    let _ = child.wait();
                    return Err(format!("{what}: no answer in {} s", LIMIT.as_secs()));
                }
                Ok(None) => std::thread::sleep(Duration::from_millis(20)),
                Err(err) => return Err(format!("{what}: {err}")),
            }
        }
    }

    fn start(
        &self,
        user: &str,
        app_id: &str,
        item: &str,
        env: &[(String, String)],
        launch_args: &[String],
    ) -> Result<String, String> {
        // X11-only apps get a private X server inside their unit (ADR-034, RUY-435).
        let table = AppTable::load(Path::new(APPS_DIR));
        for problem in table.problems() {
            eprintln!("ruya-session: app table {APPS_DIR}/{problem}");
        }
        if table.display(app_id) == Some(Display::Gamescope) {
            eprintln!("ruya-session: {app_id} asks for display=gamescope, which is not built yet");
            return Err(format!("{app_id}: display gamescope is not available yet"));
        }
        let mode = if display_mode_x11(
            installation_for(app_id).root(),
            app_id,
            table.display(app_id),
        ) {
            eprintln!("ruya-session: {app_id} of {user} runs in X11 mode");
            DisplayMode::X11
        } else {
            DisplayMode::Wayland
        };
        // Per-app launch arguments from the image's app table (Steam: Big Picture).
        let mut app_args = table.args(app_id);
        // What this launch adds, such as a .play game's runner choice (RUY-904).
        app_args.extend(launch_args.iter().cloned());
        let args = launch_command_in(user, app_id, item, env, mode, &app_args)?;
        let unit = unit_name(user, app_id);
        self.gate
            .units
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(unit.clone(), (user.to_owned(), app_id.to_owned()));
        {
            let mut scopes = self.gate.scopes.lock().unwrap_or_else(|e| e.into_inner());
            scopes.begin(&unit, user, app_id, Instant::now());
            if has_children(&table, app_id) {
                scopes.follow_children(&unit);
            }
            if mode == DisplayMode::X11 {
                scopes.has_x_server(&unit);
            }
        }
        let job = Job {
            args,
            user: user.to_owned(),
            unit: unit.clone(),
            log_dir: self.log_dir.clone(),
            gate: self.gate.clone(),
        };
        std::thread::Builder::new()
            .name("systemd-run".to_owned())
            .spawn(move || job.run())
            .map_err(|err| {
                self.gate
                    .units
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .remove(&unit);
                self.gate
                    .scopes
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .forget(&unit);
                format!("cannot start a thread: {err}")
            })?;
        Ok(unit)
    }

    fn stop(&self, unit: &str, by: StopBy) -> Result<(), String> {
        self.systemctl(unit, Ask::Stop(by)).map(|_| ())
    }

    fn kill(&self, unit: &str) -> Result<KillOutcome, String> {
        self.systemctl(unit, Ask::Kill)
    }

    /// The user's watch stops it, as a run it could not identify (`RunScopes::refuse`).
    fn refuse(&self, unit: &str) {
        let user = self
            .gate
            .scopes
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .refuse(unit);
        if let Some(user) = user {
            self.gate.poke(&user);
        }
    }

    fn freeze(&self, unit: &str) -> Result<(), String> {
        self.freezer(unit, &["freeze"])
    }

    fn thaw(&self, unit: &str) -> Result<(), String> {
        self.freezer(unit, THAW_VERB)
    }

    fn app_audio(&self, user: &str, frozen: &[String], running: &[String]) {
        let job = (user.to_owned(), frozen.to_vec(), running.to_vec());
        let sent = self
            .audio
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .send(job);
        if sent.is_err() {
            eprintln!(
                "ruya-session: the park-audio worker is gone: the sound of {user} stays as it is"
            );
        }
    }

    /// `systemctl list-units --type=swap --state=active` in the system manager, bounded.
    /// The last reading of `watch_swap` (at most `SWAP_EVERY` old); never blocks.
    fn swap_active(&self) -> bool {
        self.swap.load(std::sync::atomic::Ordering::Relaxed)
    }

    fn reclaim(&self, unit: &str) -> Result<(), String> {
        let (user, app_id) = self.owner_of(unit)?;
        let unit = unit.to_owned();
        let ledger = Arc::clone(&self.reclaims);
        let token = ledger.queued(&unit);
        let spawned = std::thread::Builder::new()
            .name("reclaim".to_owned())
            .spawn({
                let (unit, ledger) = (unit.clone(), Arc::clone(&ledger));
                move || {
                    let ok = reclaim_app(unit.clone(), user, app_id, &ledger, token);
                    ledger.settle(&unit, token, ok);
                }
            });
        spawned.map(|_| ()).map_err(|err| {
            ledger.finish(&unit, token);
            format!("cannot start a thread for the reclaim: {err}")
        })
    }

    /// `systemctl --user -M <user>@.host stop --no-block ruya-reclaim-<app>.service`, on its own
    /// thread (the thaw must not wait for it).
    fn cancel_reclaim(&self, unit: &str) {
        if !self.reclaims.take(unit) {
            return; // the reclaim never started its unit (RUY-573): nothing to stop
        }
        let Ok((user, app_id)) = self.owner_of(unit) else {
            return;
        };
        match cancel_reclaim_command(&user, &app_id) {
            Ok(args) => {
                let spawned = std::thread::Builder::new()
                    .name("reclaim-stop".to_owned())
                    .spawn(move || {
                        run_bounded(&args, SYSTEMCTL_LIMIT);
                    });
                if let Err(err) = spawned {
                    eprintln!("ruya-session: cannot stop the reclaim of {unit}: {err}");
                }
            }
            Err(err) => eprintln!("ruya-session: cannot stop the reclaim of {unit}: {err}"),
        }
    }

    /// `/proc/<pid>/cgroup` (T-459). Root reads it for every user's process under this unit's
    /// `ProtectProc=invisible` (checked on the Dell, 2026-11-10).
    fn process_cgroup(&self, pid: u32) -> Option<String> {
        std::fs::read_to_string(format!("/proc/{pid}/cgroup")).ok()
    }

    fn user_name(&self, uid: u32) -> Option<String> {
        ruya_users::name_of(uid)
    }

    fn child_of_scope(&self, user: &str, scope: &str) -> Option<String> {
        self.gate
            .scopes
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .child_of_scope(user, scope)
    }

    fn ended_scopes(&self, unit: &str) -> Vec<String> {
        self.gate
            .scopes
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take_ended(unit)
    }

    fn scope_lister(&self, unit: &str) -> ScopeLister {
        if let Some(child) = self.child(unit) {
            return Box::new(move || child.scopes);
        }
        let Ok((user, app_id)) = self.owner_of(unit) else {
            return Box::new(Vec::new);
        };
        let children = self.child_scopes(unit);
        Box::new(move || {
            own_active_scopes(&user, &app_id, &children).unwrap_or_else(|err| {
                eprintln!("ruya-session: {err}");
                Vec::new()
            })
        })
    }

    /// The app table read at the call (a few small files): `freeze = never` is false.
    fn may_freeze(&self, app_id: &str) -> bool {
        AppTable::load(Path::new(APPS_DIR)).freeze(app_id) != Some(Freeze::Never)
    }

    /// The forwarder (`steam_url_command`) on its own thread, bounded a little past its unit's
    /// `RuntimeMaxSec`, like `child_systemctl`: the D-Bus call does not wait for Steam. Its end is
    /// logged; the game's scope (or the core's 120 s) is what counts.
    fn forward_steam_url(&self, user: &str, appid: &str) -> Result<(), String> {
        let args = steam_url_command(user, appid)?;
        let what = format!("steam:{appid} of {user}");
        let failed = format!("cannot start a thread for {what}");
        let limit = Duration::from_secs(u64::from(STEAM_URL_RUNTIME_SECS) + 5);
        std::thread::Builder::new()
            .name("steam-url".to_owned())
            .spawn(move || {
                if run_bounded(&args, limit).is_some() {
                    eprintln!("ruya-session: handed {what} to the running Steam");
                }
            })
            .map(|_| ())
            .map_err(|err| format!("{failed}: {err}"))
    }

    fn adoption_complete(&self) -> bool {
        !self.adopt_failed.load(std::sync::atomic::Ordering::SeqCst)
    }

    fn adopt_running(&self) -> Vec<RunningUnit> {
        (self.adopt_lister())().found
    }

    fn tracks(&self, unit: &str) -> bool {
        // `Gate::send` removes a unit before it hands its end on.
        self.gate
            .units
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .contains_key(unit)
    }

    fn adopt_lister(&self) -> AdoptLister {
        let gate = self.gate.clone();
        let failed = Arc::clone(&self.adopt_failed);
        Box::new(move || list_running_apps(&gate, &failed))
    }
}

/// The app units that run in every profile user's manager, taken over (`Spawner::adopt_lister`).
/// Every external call is bounded (`SYSTEMCTL_LIMIT`); one that fails or times out makes the
/// listing incomplete, never an empty answer taken for "nothing runs" (RUY-621).
fn list_running_apps(gate: &Gate, adopt_failed: &std::sync::atomic::AtomicBool) -> Listing {
    let mut failed = false;
    let args: Vec<String> = ["loginctl", "list-users", "--no-legend", "--no-pager"]
        .iter()
        .map(|s| (*s).to_owned())
        .collect();
    let users = run_bounded(&args, SYSTEMCTL_LIMIT)
        .map(|out| parse_profile_users(&out))
        .unwrap_or_else(|| {
            eprintln!("ruya-session: loginctl list-users failed: no app is adopted");
            failed = true;
            Vec::new()
        });
    let mut found = Vec::new();
    // Read once per listing: which adopted apps have child instances.
    let table = AppTable::load(Path::new(APPS_DIR));
    for user in users {
        let Some(text) = show_units(&user, "ruya-app-*.service") else {
            eprintln!("ruya-session: cannot list the apps of {user}");
            failed = true;
            continue;
        };
        let mut mine = Vec::new();
        for show in parse_show(&text).into_iter().filter(ShowUnit::alive) {
            let Some(app_id) = unit_app_id(&user, &show.id) else {
                continue;
            };
            // Taken over (or started by us) already: a second pass skips it.
            if gate
                .units
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .contains_key(&show.id)
            {
                continue;
            }
            gate.units
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .insert(show.id.clone(), (user.clone(), app_id.clone()));
            {
                // Its game scopes are probed like at a launch, and become children again.
                let mut scopes = gate.scopes.lock().unwrap_or_else(|e| e.into_inner());
                scopes.begin(&show.id, &user, &app_id, Instant::now());
                if has_children(&table, &app_id) {
                    scopes.follow_children(&show.id);
                }
                // Its mode is not known: the app table or the app may have changed since. The
                // cleanup after a Wayland run finds nothing to do.
                scopes.has_x_server(&show.id);
            }
            mine.push(RunningUnit {
                unit: show.id,
                user: user.clone(),
                started: show.entered,
                frozen: matches!(show.freezer_state.as_str(), "frozen" | "freezing"),
                // The run's item, from the `Description` this listing read (ADR-048 A15
                // amendment k.5): a ROM run stays the ROM's.
                item: adopted_item(&show.description, &app_id),
                app_id,
            });
        }
        if mine.is_empty() {
            continue;
        }
        // One thread and one connection per manager, however many apps it runs, shared with the
        // scopes of the runs launched since (RUY-1250).
        let names: Vec<String> = mine.iter().map(|u| u.unit.clone()).collect();
        if let Err(err) = gate.watch(&user, names) {
            eprintln!("ruya-session: cannot watch the apps of {user}: {err}");
            let mut registry = gate.units.lock().unwrap_or_else(|e| e.into_inner());
            let mut scopes = gate.scopes.lock().unwrap_or_else(|e| e.into_inner());
            for u in &mine {
                registry.remove(&u.unit);
                scopes.forget(&u.unit);
            }
            continue;
        }
        for u in mine {
            eprintln!("ruya-session: adopted {}", u.unit);
            found.push(u);
        }
    }
    adopt_failed.store(failed, std::sync::atomic::Ordering::SeqCst);
    Listing {
        found,
        complete: !failed,
    }
}

/// `systemctl --user -M <user>@.host show` of the units matching `pattern`, or `None` when the
/// call failed. Times come as `@<unix seconds>`.
fn show_units(user: &str, pattern: &str) -> Option<String> {
    show_many(user, &[pattern.to_owned()])
}

/// The same for several names or patterns in one call. Bounded (`SYSTEMCTL_LIMIT`): a manager
/// that does not answer is a failed call, not a wait without end (RUY-621).
fn show_many(user: &str, names: &[String]) -> Option<String> {
    let mut args: Vec<String> = ["systemctl", "--user", "--no-pager", "--timestamp=unix"]
        .iter()
        .map(|s| (*s).to_owned())
        .collect();
    args.push(format!("--machine={user}@.host"));
    args.push("show".to_owned());
    for property in SHOW_PROPERTIES {
        args.push(format!("--property={property}"));
    }
    args.extend(names.iter().cloned());
    run_bounded(&args, SYSTEMCTL_LIMIT)
}

const SYSTEMD: &str = "org.freedesktop.systemd1";
const MANAGER_PATH: &str = "/org/freedesktop/systemd1";
const MANAGER_IFACE: &str = "org.freedesktop.systemd1.Manager";
const UNIT_IFACE: &str = "org.freedesktop.systemd1.Unit";
const PROPERTIES_IFACE: &str = "org.freedesktop.DBus.Properties";
const NO_SUCH_UNIT: &str = "org.freedesktop.systemd1.NoSuchUnit";

/// One row of `ListUnitsByPatterns`: name, description, load, active and sub state, followed
/// unit, object path, job id, job type, job path.
type ListedUnit = (
    String,
    String,
    String,
    String,
    String,
    String,
    OwnedObjectPath,
    u32,
    String,
    OwnedObjectPath,
);

/// A `CPUUsageNSec` value as a reading: `None` for systemd's "unknown" (`u64::MAX`, accounting
/// off) and a value of another type.
fn cpu_reading(value: OwnedValue) -> Option<u64> {
    u64::try_from(value).ok().filter(|n| *n != u64::MAX)
}

/// The interface that holds a unit's `CPUUsageNSec` (and a service's `StatusText`), by its type
/// (only scopes and services are asked).
fn cgroup_iface(unit: &str) -> Option<&'static str> {
    if unit.ends_with(".scope") {
        Some("org.freedesktop.systemd1.Scope")
    } else if unit.ends_with(".service") {
        Some("org.freedesktop.systemd1.Service")
    } else {
        None
    }
}

/// How many signals the connection's stream may hold unread. The watch takes them before every
/// call (`UserLink::drain`), so it fills only while one call waits (at most `SYSTEMCTL_LIMIT`);
/// zbus stops reading the socket when it is full, replies included (RUY-1250 review), so it is
/// generous. A call that still stalls behind it fails after its limit and the watch falls back.
const SIGNAL_QUEUE: usize = 4096;

/// The connection to one profile user's manager, and the means to look at a unit when it is down.
struct UserLink {
    user: String,
    backoff: Backoff,
    /// Not before this moment is the bridge started again.
    next_try: Option<Instant>,
    conn: Option<Connection>,
    stream: Option<MessageStream>,
    /// Signals taken from the stream before a call (`drain`), handed out by `wait` first.
    pending: VecDeque<Signal>,
    /// Was the failure to connect logged? Once per outage is enough.
    warned: bool,
    /// The pokes of the other threads (`Gate::poke`): they end a wait early.
    poked: async_channel::Receiver<()>,
    /// The connection was dropped under a call since the last `wait`.
    broken: bool,
}

/// What ended one wait of `UserLink::wait`.
enum Woke {
    Message(Option<zbus::Result<zbus::Message>>),
    Time,
}

impl UserLink {
    fn new(user: &str, poked: async_channel::Receiver<()>) -> Self {
        UserLink {
            user: user.to_owned(),
            backoff: Backoff::default(),
            next_try: None,
            conn: None,
            stream: None,
            pending: VecDeque::new(),
            warned: false,
            poked,
            broken: false,
        }
    }

    /// Takes the signals the stream holds into `pending`, so a full stream never stops zbus from
    /// reading the reply of the call that follows. A stream that ended drops the connection.
    fn drain(&mut self) {
        let Some(stream) = self.stream.as_mut() else {
            return;
        };
        if !drain(stream, &mut self.pending) {
            self.drop_connection();
        }
    }

    /// One method call on the connection, after `drain`, bounded to `SYSTEMCTL_LIMIT`
    /// (`follow::bounded`): a manager that does not answer is an error like a broken connection.
    fn call<B>(
        &mut self,
        path: &str,
        iface: &str,
        member: &str,
        body: &B,
    ) -> zbus::Result<zbus::Message>
    where
        B: zbus::export::serde::Serialize + zbus::zvariant::DynamicType,
    {
        self.drain();
        let Some(conn) = self.conn.clone() else {
            return Err(zbus::Error::Failure("no connection".to_owned()));
        };
        bounded(
            SYSTEMCTL_LIMIT,
            conn.call_method(Some(SYSTEMD), path, Some(iface), member, body),
        )
    }

    /// Every property of one interface of the unit at `path`. `Ok(None)` when the manager
    /// answered with an error (the unit went meanwhile); `Err` is a broken connection.
    fn get_all(
        &mut self,
        path: &str,
        iface: &str,
    ) -> Result<Option<HashMap<String, OwnedValue>>, zbus::Error> {
        match self.call(path, PROPERTIES_IFACE, "GetAll", &(iface,)) {
            Ok(reply) => Ok(Some(reply.body().deserialize()?)),
            Err(zbus::Error::MethodError(..)) => Ok(None),
            Err(err) => Err(err),
        }
    }

    /// A unit's `CPUUsageNSec`, `None` when it has no reading (accounting off, or gone).
    fn cpu_of(&mut self, unit: &str, path: &str) -> Result<Option<u64>, zbus::Error> {
        let Some(iface) = cgroup_iface(unit) else {
            return Ok(None);
        };
        let value = match self.call(path, PROPERTIES_IFACE, "Get", &(iface, "CPUUsageNSec")) {
            Ok(reply) => reply.body().deserialize::<OwnedValue>()?,
            Err(zbus::Error::MethodError(..)) => return Ok(None),
            Err(err) => return Err(err),
        };
        Ok(cpu_reading(value))
    }

    /// `ListUnitsByPatterns` and, per unit, its Unit properties (`GetAll`: timestamp, freezer
    /// state) and those of its type's interface (`GetAll` of `cgroup_iface`: the CPU, and a
    /// service's `StatusText`, RUY-1495): two calls per unit. The read stands where the listing's
    /// reply does (`follow::Serial`): the states are its.
    fn list_bus(&mut self, names: &[String]) -> Result<Read, zbus::Error> {
        let states: Vec<String> = Vec::new();
        let reply = self.call(
            MANAGER_PATH,
            MANAGER_IFACE,
            "ListUnitsByPatterns",
            &(states, names),
        )?;
        let serial = reply.primary_header().serial_num().get();
        let sender = sender_of(&reply);
        let listed: Vec<ListedUnit> = reply.body().deserialize()?;
        let mut shows = Vec::new();
        for (id, _, load_state, active_state, _, _, path, ..) in listed {
            let path = path.as_str();
            let props = self.get_all(path, UNIT_IFACE)?.unwrap_or_default();
            let entered = props
                .get(STARTED_TIMESTAMP)
                .and_then(|v| u64::try_from(v.clone()).ok())
                .map_or(0, usec_to_secs);
            let freezer_state = props
                .get("FreezerState")
                .and_then(|v| String::try_from(v.clone()).ok())
                .unwrap_or_default();
            let typed = match cgroup_iface(&id) {
                Some(iface) => self.get_all(path, iface)?.unwrap_or_default(),
                None => HashMap::new(),
            };
            let cpu_nsec = typed.get("CPUUsageNSec").cloned().and_then(cpu_reading);
            let status_text = typed
                .get("StatusText")
                .and_then(|v| String::try_from(v.clone()).ok())
                .unwrap_or_default();
            shows.push(ShowUnit {
                id,
                load_state,
                active_state,
                entered,
                cpu_nsec,
                freezer_state,
                status_text,
                ..ShowUnit::default()
            });
        }
        Ok(Read {
            sender,
            serial,
            shows,
        })
    }

    /// The bus failed under a call: the connection is dropped, the watch falls back.
    fn broke(&mut self, what: &str, err: &zbus::Error) {
        eprintln!(
            "ruya-session: the manager of {} did not answer {what}: {err}",
            self.user
        );
        self.drop_connection();
    }

    /// Drops the connection; the next `wait` says so (`Lost`) when it was up, after the signals
    /// taken before.
    fn drop_connection(&mut self) {
        if self.conn.take().is_some() {
            self.broken = true;
        }
        self.stream = None;
    }

    /// Starts the bridge, connects over it and subscribes to the manager's signals, each step
    /// bounded like a call (a bridge that never answers its handshake too).
    fn connect(&mut self) -> Result<(), String> {
        // The typed transport, not an address string (see `follow::bridge_args`).
        let args = bridge_args(&self.user)?;
        let exec = Unixexec::new(
            PathBuf::from(BRIDGE_PROGRAM),
            None,
            args.into_iter().map(OsString::from).collect(),
        );
        let address = Address::from(Transport::Unixexec(exec));
        let builder = Builder::address(address).map_err(|e| e.to_string())?;
        let conn = bounded(SYSTEMCTL_LIMIT, builder.build()).map_err(|e| e.to_string())?;
        // One rule for every signal of the manager, in the order it sent them: the exit status
        // of a unit comes in a PropertiesChanged before its UnitRemoved (`UnitWatch`), which
        // streams per member could reorder. What `signal_of` does not read is dropped at the
        // next `drain` or `wait`.
        let rule = MatchRule::builder()
            .msg_type(zbus::message::Type::Signal)
            .sender(SYSTEMD)
            .map_err(|e| e.to_string())?
            .build();
        // Open the stream first: nothing sent after `Subscribe` may be missed.
        let stream = bounded(
            SYSTEMCTL_LIMIT,
            MessageStream::for_match_rule(rule, &conn, Some(SIGNAL_QUEUE)),
        )
        .map_err(|e| e.to_string())?;
        bounded(
            SYSTEMCTL_LIMIT,
            conn.call_method(
                Some(SYSTEMD),
                MANAGER_PATH,
                Some(MANAGER_IFACE),
                "Subscribe",
                &(),
            ),
        )
        .map_err(|e| e.to_string())?;
        // What an earlier connection left is older than the listing that follows.
        self.pending.clear();
        self.conn = Some(conn);
        self.stream = Some(stream);
        Ok(())
    }

    /// A unit's state over the connection. `Err` is a broken connection.
    fn probe_bus(&mut self, unit: &str) -> Result<Probe, zbus::Error> {
        let reply = match self.call(MANAGER_PATH, MANAGER_IFACE, "GetUnit", &(unit,)) {
            Ok(reply) => reply,
            Err(zbus::Error::MethodError(name, _, _)) if name.as_str() == NO_SUCH_UNIT => {
                return Ok(Probe::Gone);
            }
            Err(err) => return Err(err),
        };
        let path: OwnedObjectPath = reply.body().deserialize()?;
        let gone = || zbus::Error::Failure(format!("{unit} went while it was read"));
        let unit_props = self.get_all(path.as_str(), UNIT_IFACE)?.ok_or_else(gone)?;
        let service_props = self
            .get_all(path.as_str(), "org.freedesktop.systemd1.Service")?
            .ok_or_else(gone)?;
        let text = |key: &str| {
            unit_props
                .get(key)
                .and_then(|v| String::try_from(v.clone()).ok())
                .unwrap_or_default()
        };
        let int = |key: &str| {
            service_props
                .get(key)
                .and_then(|v| i32::try_from(v.clone()).ok())
                .unwrap_or(0)
        };
        let status_text = service_props
            .get("StatusText")
            .and_then(|v| String::try_from(v.clone()).ok())
            .unwrap_or_default();
        let entered = unit_props
            .get(STARTED_TIMESTAMP)
            .and_then(|v| u64::try_from(v.clone()).ok())
            .map_or(0, usec_to_secs);
        let show = ShowUnit {
            id: unit.to_owned(),
            load_state: text("LoadState"),
            active_state: text("ActiveState"),
            entered,
            exec_main_status: int("ExecMainStatus"),
            exec_main_code: int("ExecMainCode"),
            cpu_nsec: None,
            freezer_state: text("FreezerState"),
            status_text,
            description: text("Description"),
        };
        Ok(if show.alive() {
            Probe::Alive(show)
        } else {
            Probe::Gone
        })
    }
}

impl ManagerLink for UserLink {
    fn now(&self) -> Instant {
        Instant::now()
    }

    fn wait(&mut self, max: Duration) -> Wake {
        let deadline = Instant::now() + max;
        loop {
            // What `drain` took before a call comes first, in the order it was sent.
            if let Some(event) = self.pending.pop_front() {
                return Wake::Event(event);
            }
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return Wake::Quiet;
            }
            // A call that broke dropped the connection (`broke`, `probe`): the watch falls back.
            if self.stream.is_none() && std::mem::take(&mut self.broken) {
                return Wake::Lost;
            }
            let poked = &self.poked;
            // A poke, or the time; a closed poke channel leaves only the time.
            let pause = future::or(
                async {
                    if poked.recv().await.is_err() {
                        future::pending::<()>().await;
                    }
                    Woke::Time
                },
                async {
                    async_io::Timer::after(left).await;
                    Woke::Time
                },
            );
            let Some(stream) = self.stream.as_mut() else {
                // No connection: only the wait.
                future::block_on(pause);
                return Wake::Quiet;
            };
            let got = future::block_on(future::or(
                async { Woke::Message(stream.next().await) },
                pause,
            ));
            match got {
                Woke::Time => return Wake::Quiet,
                Woke::Message(Some(Ok(message))) => {
                    if let Some(signal) = signal_of(&message) {
                        return Wake::Event(signal);
                    }
                }
                Woke::Message(_) => {
                    self.drop_connection();
                    self.broken = false;
                    return Wake::Lost;
                }
            }
        }
    }

    fn reconnect(&mut self) -> bool {
        if self.next_try.is_some_and(|t| Instant::now() < t) {
            return false;
        }
        self.drop_connection();
        match self.connect() {
            Ok(()) => {
                self.backoff.worked();
                self.next_try = None;
                self.warned = false;
                self.broken = false;
                true
            }
            Err(err) => {
                if !self.warned {
                    eprintln!(
                        "ruya-session: no connection to the manager of {}: {err}",
                        self.user
                    );
                    self.warned = true;
                }
                self.next_try = Some(Instant::now() + self.backoff.delay());
                self.backoff.failed();
                self.drop_connection();
                false
            }
        }
    }

    fn list(&mut self, names: &[String]) -> Option<Read> {
        match self.list_bus(names) {
            Ok(read) => Some(read),
            Err(err) => {
                self.broke("a listing", &err);
                None
            }
        }
    }

    fn cpu(&mut self, units: &[String]) -> Option<Vec<(String, u64)>> {
        self.conn.as_ref()?;
        let mut readings = Vec::new();
        for unit in units {
            match self.cpu_of(unit, &unit_path(unit)) {
                Ok(Some(cpu)) => readings.push((unit.clone(), cpu)),
                Ok(None) => {}
                Err(err) => {
                    self.broke("a CPU reading", &err);
                    return None;
                }
            }
        }
        Some(readings)
    }

    fn show(&mut self, names: &[String]) -> Option<Vec<ShowUnit>> {
        show_many(&self.user, names).map(|text| parse_show(&text))
    }

    fn probe(&mut self, unit: &str) -> Probe {
        if self.conn.is_some() {
            match self.probe_bus(unit) {
                Ok(probe) => return probe,
                Err(err) => {
                    eprintln!("ruya-session: {unit}: {err}");
                    self.drop_connection();
                }
            }
        }
        match show_units(&self.user, unit).and_then(|text| parse_show(&text).into_iter().next()) {
            Some(show) if show.alive() => Probe::Alive(show),
            Some(_) => Probe::Gone,
            None => Probe::Unknown,
        }
    }

    /// Asked step by step (`follow::existence`): is there such a user (the user database), does
    /// its manager run (`user@<uid>.service`), what does the manager say of the unit. Only a
    /// clear answer is a "no"; an error of any step keeps the unit (RUY-23).
    fn exists(&mut self, unit: &str) -> Option<bool> {
        let uid = ruya_users::lookup_uid(&self.user);
        let user_known = match uid {
            Ok(found) => Some(found.is_some()),
            Err(_) => None,
        };
        existence(
            user_known,
            || manager_running(uid.ok().flatten()?),
            || unit_state(&self.user, unit),
        )
    }
}

/// Does the system manager run `user@<uid>.service`, the user's manager? `None` when
/// `systemctl` could not be run or said something else.
fn manager_running(uid: u32) -> Option<bool> {
    // `is-active` exits non-zero for "inactive", so the status is not checked, only the answer.
    // A timeout is `None`: the unit is kept (`follow::existence`), never ended on a guess.
    let args = [
        "systemctl".to_owned(),
        "is-active".to_owned(),
        format!("user@{uid}.service"),
    ];
    let (_, out) = run_bounded_status(&args, SYSTEMCTL_LIMIT)?;
    match out.trim() {
        "active" | "reloading" => Some(true),
        "inactive" | "failed" => Some(false),
        _ => None,
    }
}

/// `systemctl is-active` of the unit in the user's manager (only asked when that runs).
/// A timeout is `None`: the caller keeps what it knew and asks again on its next pass.
fn unit_state(user: &str, unit: &str) -> Option<String> {
    let args = [
        "systemctl".to_owned(),
        "--user".to_owned(),
        "--no-pager".to_owned(),
        format!("--machine={user}@.host"),
        "is-active".to_owned(),
        unit.to_owned(),
    ];
    // `is-active` exits non-zero for an inactive unit; the word on stdout is the answer.
    let (_, out) = run_bounded_status(&args, SYSTEMCTL_LIMIT)?;
    Some(out.trim().to_owned())
}

/// One app's `systemd-run --wait`, on its own thread.
struct Job {
    args: Vec<String>,
    user: String,
    unit: String,
    log_dir: PathBuf,
    gate: Gate,
}

impl Job {
    fn run(self) {
        ensure_manager(&self.user);
        // Its scope is followed by the user's watch, started once the manager runs (a
        // `--machine=` call during the manager's start would hold that start up, T-162).
        if let Err(err) = self.gate.watch(&self.user, Vec::new()) {
            eprintln!(
                "ruya-session: {}: its Flatpak scope is not followed: {err}",
                self.unit
            );
        }
        let (code, signaled, follower) = self.follow();
        let event = follower.finish(code, signaled);
        // The gate forgets the unit's user when it hands the end on (after the scope is gone).
        self.gate.deliver(event);
    }

    /// Runs `systemd-run`, forwards the events its lines make, returns how it ended.
    ///
    /// Its stderr is a file in the service's runtime directory, not a pipe: `systemd-run
    /// --machine=` hands its stderr on to PID 1 (for the helper it starts in the user's login),
    /// and SELinux does not let PID 1 write to a pipe of this service, which ends the call with
    /// "Connection reset by peer" (VM, T-162). A file in `/run` is fine. Stdout and stdin are
    /// /dev/null. The file is read about ten times a second until the process has ended.
    fn follow(&self) -> (i32, bool, RunFollower) {
        let mut follower = RunFollower::new(&self.unit);
        let Some((program, rest)) = self.args.split_first() else {
            return (1, false, follower);
        };
        let log_path = self.log_dir.join(format!("{}.log", self.unit));
        let opened = std::fs::create_dir_all(&self.log_dir)
            .and_then(|()| File::create(&log_path))
            .and_then(|log| LineTail::open(&log_path).map(|tail| (log, tail)));
        let (log, mut tail) = match opened {
            Ok(pair) => pair,
            Err(err) => {
                eprintln!("ruya-session: {}: no status file: {err}", self.unit);
                return (1, false, follower);
            }
        };
        let spawned = Command::new(program)
            .args(rest)
            .env("LC_ALL", "C")
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::from(log))
            .spawn();
        let mut child = match spawned {
            Ok(child) => child,
            Err(err) => {
                eprintln!("ruya-session: {}: cannot run {program}: {err}", self.unit);
                let _ = std::fs::remove_file(&log_path);
                return (1, false, follower);
            }
        };
        let status = loop {
            let done = match child.try_wait() {
                Ok(done) => done,
                Err(err) => {
                    eprintln!("ruya-session: {}: waiting failed: {err}", self.unit);
                    break None;
                }
            };
            // Read after the exit was seen: what it wrote last is still in the file.
            for line in tail.poll() {
                eprintln!("ruya-session: {}: {line}", self.unit);
                if let Some(event) = follower.line(&line) {
                    self.gate.deliver(event);
                }
            }
            if done.is_some() {
                break done;
            }
            std::thread::sleep(POLL);
        };
        let _ = std::fs::remove_file(&log_path);
        match status {
            Some(status) => match status.signal() {
                Some(signal) => (signal, true, follower),
                None => (status.code().unwrap_or(1), false, follower),
            },
            None => (1, false, follower),
        }
    }
}

/// Runs a helper to its end, at most `limit` (then it is killed), stderr in the journal; a
/// failure or a timeout is logged and returned as `false`.
fn run_quiet(args: &[&str], limit: Duration) -> bool {
    let args: Vec<String> = args.iter().map(|a| (*a).to_owned()).collect();
    run_bounded(&args, limit).is_some()
}

/// Longest `ensure_manager` waits for one helper: `systemctl start user@N.service` may take up to
/// the 45 s start timeout.
const MANAGER_LIMIT: Duration = Duration::from_secs(50);

/// Keeps the profile user's manager alive without a login session, and has it running when this
/// returns. Idempotent and cheap; a failure is logged and the launch goes on.
///
/// The order matters (VM, T-162): `enable-linger` makes logind start the manager in the
/// background, and a `systemd-run --machine=` call that arrives meanwhile opens a session of its
/// own for the same manager; the two starts then wait for each other until the 45 s start
/// timeout. `systemctl start` joins the start that is under way and returns once it is done.
fn ensure_manager(user: &str) {
    // A timeout is a logged failure and the launch goes on (the unit then fails or starts later).
    run_quiet(&["loginctl", "enable-linger", user], MANAGER_LIMIT);
    let uid = run_bounded(
        &["id".to_owned(), "-u".to_owned(), user.to_owned()],
        SYSTEMCTL_LIMIT,
    )
    .map(|s| s.trim().to_owned())
    .filter(|s| !s.is_empty() && s.chars().all(|c| c.is_ascii_digit()));
    match uid {
        Some(uid) => {
            run_quiet(
                &["systemctl", "start", &format!("user@{uid}.service")],
                MANAGER_LIMIT,
            );
        }
        None => eprintln!("ruya-session: no uid for {user}"),
    }
}
