//! Starting and stopping app units. The trait is the only door to the OS; the fake serves tests
//! and `--session`, `systemd::SystemdSpawner` (Linux) is the real one. The pure parts of the real
//! one live here and are tested on every host: the `systemd-run` argument list
//! (`launch_command`), the reading of its output (`parse_run_line`) and the unit events made from
//! it (`RunFollower`).

use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::Read;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::steam_tool::{exec_start_pre, STEAM_APP_ID};
use async_channel::Sender;
use ruya_flatpak::scope::{is_app_scope, unit_escape};
use ruya_flatpak::{
    installation_for, run_command, run_owns, valid_session_app_id, EnvChange, RunCommand,
};
use ruya_ids::{flatpak_item, home_of, parse_item, profile_of_user, ItemId};
use ruya_play_launch::plan::PROTON_NO_HIDRAW;
use ruya_saves_format::run::RunKind;

/// What the OS tells us about a unit. The adapter drains these from a channel into the core.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UnitEvent {
    /// The unit is active: the app runs.
    Started { unit: String },
    /// The unit ended. `code` is the exit status; `signaled` means a signal ended it (then `code`
    /// is the signal number). `launch_failed`: the code a `.play` launcher left when it could not
    /// start the game, as app-run told the unit's manager (`app_run::parse_launch_failed`, kept on
    /// the run by `scope::RunScopes`, ADR-060); `None` for every other end, and for one only a
    /// look saw.
    Exited {
        unit: String,
        code: i32,
        signaled: bool,
        launch_failed: Option<String>,
    },
    /// The launch failed: the program of the unit could not be executed (exit status 203/EXEC),
    /// or the run was stopped because it could not be identified (no or a malformed instance id,
    /// or its instance scope never active: `scope::RunScopes`, RUY-1495). The core ends it
    /// `launch-failed` (a quit while it was being stopped anyway). Also a run whose launch record
    /// Platform1 refused (`Spawner::refuse`, RUY-1455).
    ExecFailed { unit: String },
    /// The run was identified (RUY-1495): its instance scope `scope` is attached
    /// (`scope::RunScopes`). The core reports the launch record of a run it started to Platform1
    /// (`Manage.GrantLaunch`, ADR-048 A15.4, RUY-1455).
    Identified { unit: String, scope: String },
    /// The launch of the attached run `unit` has ended (ADR-048 A15 amendment e, RUY-1630): the
    /// first of its unit's end and its scope `scope`'s end (`scope::RunScopes`), once per run,
    /// ahead of the run's own end. The core tells Platform1 (`Manage.EndLaunch`), for adopted
    /// runs too.
    LaunchEnded { unit: String, scope: String },
    /// The attached scope of the run `unit` is gone while its unit still lives and its manager
    /// answers (ADR-052, RUY-1551): the game was ended from outside (a SIGKILL, the OOM killer).
    /// Once per run, after its children's ends (`scope::RunScopes`). A frozen run cannot end on
    /// its own (app-run, frozen, cannot reap its child), so the core thaws it, or kills it when the
    /// thaw fails, and its `Exited` follows.
    ScopeGone { unit: String },
    /// A Steam game's first scope appeared in the run of `parent` (ADR-041, RUY-1052): its child
    /// instance `child` (`child_name`) for Steam app `appid` starts. The child's end is an
    /// `Exited` of `child` (code 0, not signalled) once none of its scopes has existed for
    /// `scope::CHILD_GRACE`, or when its parent's run ends.
    ChildStarted {
        parent: String,
        child: String,
        appid: String,
        /// When its first scope became active, in unix seconds (0 when unknown).
        started: i64,
        /// That scope is frozen (a Freeze before a restart of this service).
        frozen: bool,
    },
}

/// An app unit that was already running when the service started (see `Spawner::adopt_running`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RunningUnit {
    pub unit: String,
    /// The Unix user whose manager runs it ("ruya-p1").
    pub user: String,
    pub app_id: String,
    /// When the unit became active, in unix seconds (0 when unknown).
    pub started: i64,
    /// The unit is frozen (`FreezerState` frozen or freezing): a Freeze of the service before its
    /// restart (T-457).
    pub frozen: bool,
    /// The run's item, read back from the unit's `Description` (`adopted_item`, ADR-048 A15
    /// amendment k.5): `rom:<entry-id>` for a ROM run, else `flatpak:<app_id>`.
    pub item: String,
}

/// What one listing of the running app units saw (`Spawner::adopt_lister`).
#[derive(Debug, Clone, Default)]
pub struct Listing {
    pub found: Vec<RunningUnit>,
    /// Everything it was meant to see was seen (no `loginctl` or manager call failed or timed out).
    pub complete: bool,
}

/// A listing that can run on any thread without the session lock (RUY-621).
pub type AdoptLister = Box<dyn FnOnce() -> Listing + Send>;

/// The listing of one instance's own active Flatpak scopes (`Spawner::scope_lister`), run on any
/// thread without the session lock (RUY-1099).
pub type ScopeLister = Box<dyn FnOnce() -> Vec<String> + Send>;

/// Who asked for a stop. Only `Player`'s may end an app of which nothing runs yet without a SIGTERM
/// (`stop_setup`, RUY-2097).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StopBy {
    /// Session1's `Stop`: the player, or the shell for the player.
    Player,
    /// Anything else: a power off, an app of a deleted profile.
    System,
}

/// How a kill went (`Spawner::kill`), once it has run: an error when something of the run may still
/// live. Closed without a word, it failed too.
pub type KillOutcome = async_channel::Receiver<Result<(), String>>;

/// Did every one of `kills` work? Waits for them; each is bounded by its spawner.
pub async fn all_killed(kills: Vec<KillOutcome>) -> bool {
    let mut all = true;
    for kill in kills {
        all &= matches!(kill.recv().await, Ok(Ok(())));
    }
    all
}

pub trait Spawner {
    /// Is this Flatpak application installed?
    fn is_installed(&self, app_id: &str) -> bool;
    /// Queues the app as `user` for the run of `item` (the Library1 item id, kept on the unit:
    /// `unit_description`) and returns the unit name. `UnitEvent`s follow. `launch_args` are the
    /// arguments this launch adds after the app id, to those the image lists for the app (a
    /// `.play` game's runner choice, RUY-904).
    fn start(
        &self,
        user: &str,
        app_id: &str,
        item: &str,
        env: &[(String, String)],
        launch_args: &[String],
    ) -> Result<String, String>;
    /// Asks the unit to end (SIGTERM; `StopBy::Player` ends one of which nothing runs yet at once).
    fn stop(&self, unit: &str, by: StopBy) -> Result<(), String>;
    /// Ends the unit by force (SIGKILL), frozen or not: it thaws what is frozen first, itself
    /// (`thaw_and_kill`), so no caller has to. Returns at once; how the kill went follows.
    fn kill(&self, unit: &str) -> Result<KillOutcome, String>;
    /// Platform1 refused the launch record of the identified run `unit` with its ROM (ADR-048
    /// A15.4, RUY-1455): the run is stopped as one that could not be identified (RUY-1495,
    /// `scope::RunScopes::refuse`), so its end is `launch-failed`. Returns at once.
    fn refuse(&self, unit: &str);
    /// The app units that run already (a restart of this service does not end them), in every
    /// profile's manager. From now on their end is reported as a `UnitEvent::Exited`. Stop and
    /// kill work on them like on a unit this service started.
    fn adopt_running(&self) -> Vec<RunningUnit> {
        Vec::new()
    }
    /// Did the last `adopt_running` see everything it was meant to? False while a listing
    /// failed (the system was still starting: a profile's manager not up yet), so that the
    /// caller asks again (RUY-23). `adopt_running` can be called again: a unit it has taken over
    /// is not taken over twice.
    fn adoption_complete(&self) -> bool {
        true
    }
    /// The same listing as `adopt_running` and `adoption_complete`, as a closure that does not
    /// borrow the spawner: the caller runs it without holding the session lock, because it asks
    /// other processes (`loginctl`, a `systemctl` per profile) and may take seconds (RUY-621).
    /// The default lists at once and hands the answer back.
    fn adopt_lister(&self) -> AdoptLister {
        let found = self.adopt_running();
        let complete = self.adoption_complete();
        Box::new(move || Listing { found, complete })
    }
    /// Does the spawner still follow `unit`? False once its end was handed on (or when it never
    /// was followed). A listing that ran beside the event loop may name a unit that ended
    /// before the merge; `Session::adopt_listed` skips it, its end event having found no
    /// instance (RUY-621).
    fn tracks(&self, _unit: &str) -> bool {
        true
    }
    /// Makes sure `user`'s sound server runs (`ruya-pulse@<user>.service` in `ruya-shell`'s
    /// manager, ADR-010, T-365) before an app of `user` starts. Returns once it is started.
    fn start_sound(&self, _user: &str) -> Result<(), String> {
        Ok(())
    }
    /// Freezes the unit and every active scope of its app with the cgroup freezer (T-457) and
    /// returns once it is done. Bounded: a manager that does not answer is an error.
    fn freeze(&self, unit: &str) -> Result<(), String> {
        Err(format!("cannot freeze {unit} here"))
    }
    /// Thaws what `freeze` froze; thawing a unit that is not frozen is a no-op. Bounded.
    fn thaw(&self, unit: &str) -> Result<(), String> {
        Err(format!("cannot thaw {unit} here"))
    }
    /// The cgroup file of a process (`/proc/<pid>/cgroup`, T-459); `None` when there is no such
    /// process or it cannot be read.
    fn process_cgroup(&self, _pid: u32) -> Option<String> {
        None
    }
    /// The name of the Unix user with this uid.
    fn user_name(&self, _uid: u32) -> Option<String> {
        None
    }
    /// Parks the sound of `user`'s frozen apps and puts back the rest (T-466): `frozen` are its
    /// frozen apps, `running` all its apps that are not stopping (both sorted). Returns at once;
    /// the work is queued, in order, and only the newest request per user is carried out.
    fn app_audio(&self, _user: &str, _frozen: &[String], _running: &[String]) {}
    /// Is any swap active (T-466)? A reclaim without swap only drops clean cache.
    fn swap_active(&self) -> bool {
        false
    }
    /// Starts moving the memory of the unit's app (the unit and every active scope) out to swap
    /// with `memory.reclaim` (T-466). Returns at once; the reclaim runs on.
    fn reclaim(&self, unit: &str) -> Result<(), String> {
        Err(format!("cannot reclaim {unit} here"))
    }
    /// Ends a reclaim of the unit's app that may still run (a thaw must not be slowed by it).
    /// Returns at once.
    fn cancel_reclaim(&self, _unit: &str) {}
    /// The child instance (`UnitEvent::ChildStarted`) whose scopes include `scope` in `user`'s
    /// manager (ADR-041, `InstanceOfPid`), else `None`.
    fn child_of_scope(&self, _user: &str, _scope: &str) -> Option<String> {
        None
    }
    /// May the app's own unit and scopes be frozen? The image app table's `freeze` (ADR-042,
    /// ADR-043): false for `never`. A child instance is frozen anyway.
    fn may_freeze(&self, _app_id: &str) -> bool {
        true
    }
    /// The instance's own active Flatpak scopes, the names Platform1 knows its processes by
    /// (RUY-1099): what `freeze` reaches of it (a child: its own scopes; a parent: its app's
    /// active scopes but its children's), as a closure the caller runs without the session lock,
    /// since it may list them in the manager (bounded). Empty when the instance is not known or
    /// the listing fails.
    fn scope_lister(&self, _unit: &str) -> ScopeLister {
        Box::new(Vec::new)
    }
    /// The scopes the run of `unit` had, once its end was handed on (RUY-1154): what the core
    /// tells Platform1 has ended, since a scope that has gone cannot be listed. Taken: a second
    /// call answers none. Empty when the run had none or is not known.
    fn ended_scopes(&self, _unit: &str) -> Vec<String> {
        Vec::new()
    }
    /// Hands `steam://rungameid/<appid>` to `user`'s running Steam (ADR-041 point 3,
    /// `steam_url_command`). Returns once the forwarder is on its way; its end is not waited for
    /// (the game's scope, or the 120 s of `Session::tick`, says how it went). An error when it
    /// cannot start.
    fn forward_steam_url(&self, user: &str, appid: &str) -> Result<(), String> {
        Err(format!("cannot hand steam:{appid} of {user} to Steam here"))
    }
}

impl<T: Spawner + ?Sized> Spawner for Box<T> {
    fn start_sound(&self, user: &str) -> Result<(), String> {
        (**self).start_sound(user)
    }
    fn is_installed(&self, app_id: &str) -> bool {
        (**self).is_installed(app_id)
    }
    fn start(
        &self,
        user: &str,
        app_id: &str,
        item: &str,
        env: &[(String, String)],
        launch_args: &[String],
    ) -> Result<String, String> {
        (**self).start(user, app_id, item, env, launch_args)
    }
    fn stop(&self, unit: &str, by: StopBy) -> Result<(), String> {
        (**self).stop(unit, by)
    }
    fn kill(&self, unit: &str) -> Result<KillOutcome, String> {
        (**self).kill(unit)
    }
    fn refuse(&self, unit: &str) {
        (**self).refuse(unit)
    }
    fn adopt_running(&self) -> Vec<RunningUnit> {
        (**self).adopt_running()
    }
    fn adoption_complete(&self) -> bool {
        (**self).adoption_complete()
    }
    fn adopt_lister(&self) -> AdoptLister {
        (**self).adopt_lister()
    }
    fn tracks(&self, unit: &str) -> bool {
        (**self).tracks(unit)
    }
    fn freeze(&self, unit: &str) -> Result<(), String> {
        (**self).freeze(unit)
    }
    fn thaw(&self, unit: &str) -> Result<(), String> {
        (**self).thaw(unit)
    }
    fn process_cgroup(&self, pid: u32) -> Option<String> {
        (**self).process_cgroup(pid)
    }
    fn user_name(&self, uid: u32) -> Option<String> {
        (**self).user_name(uid)
    }
    fn app_audio(&self, user: &str, frozen: &[String], running: &[String]) {
        (**self).app_audio(user, frozen, running)
    }
    fn swap_active(&self) -> bool {
        (**self).swap_active()
    }
    fn reclaim(&self, unit: &str) -> Result<(), String> {
        (**self).reclaim(unit)
    }
    fn cancel_reclaim(&self, unit: &str) {
        (**self).cancel_reclaim(unit)
    }
    fn child_of_scope(&self, user: &str, scope: &str) -> Option<String> {
        (**self).child_of_scope(user, scope)
    }
    fn may_freeze(&self, app_id: &str) -> bool {
        (**self).may_freeze(app_id)
    }
    fn scope_lister(&self, unit: &str) -> ScopeLister {
        (**self).scope_lister(unit)
    }
    fn ended_scopes(&self, unit: &str) -> Vec<String> {
        (**self).ended_scopes(unit)
    }
    fn forward_steam_url(&self, user: &str, appid: &str) -> Result<(), String> {
        (**self).forward_steam_url(user, appid)
    }
}

/// The unit an app runs in: one per (user, app).
pub fn unit_name(user: &str, app_id: &str) -> String {
    format!("ruya-app-{user}-{app_id}.service")
}

/// The instance name of the Steam game `appid` in the run of `parent` (ADR-041): opaque to the
/// shell, unique while the parent runs (one Steam per profile user, one child per game).
pub fn child_name(parent: &str, appid: &str) -> String {
    format!("{parent}:steam-{appid}")
}

/// The pattern of the scope `flatpak run` puts the sandbox in (`app-flatpak-<id>-<number>.scope`,
/// in the user's manager). The processes of the app live there, not in our unit: `flatpak run`
/// moves itself into the scope and the sandbox starts from it, so stopping the unit alone leaves
/// the app running. `systemctl stop|kill` take this pattern next to the unit name. The id is
/// checked again: only `[A-Za-z0-9_.-]` can be in it. systemd escapes the `-` of the id in the
/// unit name (`unit_escape`: `\x2d`); a backslash would escape the next character in the glob, so
/// it is written as `?` (the names that come back are checked with `is_app_scope` anyway).
pub fn scope_pattern(app_id: &str) -> Result<String, String> {
    if !valid_session_app_id(app_id) {
        return Err(format!("not an application id: {app_id:?}"));
    }
    Ok(format!(
        "app-flatpak-{}-*.scope",
        unit_escape(app_id).replace('\\', "?")
    ))
}

/// `systemctl` in `user`'s manager, the start of every list below. The user is validated again.
fn user_systemctl(user: &str) -> Result<Vec<String>, String> {
    if profile_of_user(user).is_none() {
        return Err(format!("not a profile user: {user:?}"));
    }
    let mut args: Vec<String> = ["systemctl", "--user", "--no-pager"]
        .into_iter()
        .map(str::to_owned)
        .collect();
    args.push(format!("--machine={user}@.host"));
    Ok(args)
}

/// The `systemctl` argument list that lists the loaded scopes that may be `app_id`'s in
/// `user`'s manager (any state, so a `failed` one too): `list-units --all --plain --no-legend`
/// with `scope_pattern`. The glob also matches a sibling app whose id starts with `<app_id>-`
/// (`io.github.Foo-bar.App` for `io.github.Foo`), so the answer goes through `app_scopes`
/// before any name reaches `stop`, `kill` or `reset-failed` (T-435). Pure.
pub fn list_scopes_command(user: &str, app_id: &str) -> Result<Vec<String>, String> {
    let mut args = user_systemctl(user)?;
    args.extend(
        ["list-units", "--all", "--plain", "--no-legend"]
            .into_iter()
            .map(str::to_owned),
    );
    args.push(scope_pattern(app_id)?);
    Ok(args)
}

/// The scopes of `app_id` in what `list_scopes_command` printed: the first word of each line
/// (a leading status mark is skipped), kept only when `is_app_scope` takes it, so a sibling
/// app's `app-flatpak-<app_id>-Extra-1.scope` is never named. Sorted, no duplicates.
pub fn app_scopes(app_id: &str, listing: &str) -> Vec<String> {
    let mut names: Vec<String> = listing
        .lines()
        .filter_map(|line| {
            line.split_whitespace()
                .find(|word| word.starts_with("app-flatpak-"))
        })
        .filter(|name| is_app_scope(app_id, name))
        .map(str::to_owned)
        .collect();
    names.sort();
    names.dedup();
    names
}

/// The scopes of `app_id` in what `list_scopes_command` printed that are active (ACTIVE column
/// "active"): the ones `freeze` and `thaw` may name, since systemd refuses to freeze or thaw a unit
/// that is not active (a `failed` scope the sweep has not cleared yet). Exact names as `app_scopes`
/// takes them, so never a sibling app's. Sorted, no duplicates. Pure (T-457).
pub fn active_app_scopes(app_id: &str, listing: &str) -> Vec<String> {
    let active: String = listing
        .lines()
        .filter(|line| {
            let mut words = line
                .split_whitespace()
                .skip_while(|w| !w.starts_with("app-flatpak-"));
            // UNIT LOAD ACTIVE SUB DESCRIPTION
            words.next().is_some() && words.nth(1) == Some("active")
        })
        .map(|line| format!("{line}\n"))
        .collect();
    app_scopes(app_id, &active)
}

/// The `systemctl` argument list that applies `verb` (`stop --no-block`, `kill ...`) to the unit
/// and to `scopes`, the app's own scopes in `user`'s manager as `app_scopes` found them. Every
/// one of them, not only the scope the run has attached (T-435): an Electron app has two (the
/// browser's from `flatpak run`, its sandboxed zygote's from the Flatpak portal), entered in the
/// same second, and the run may have attached either; naming one let the other run on after
/// `Stop`. One app runs once per profile user, so the app's scopes in that manager are all this
/// run's. Exact names only, never the glob (it would reach a sibling app, see
/// `list_scopes_command`). Pure; user, app and every scope are validated again.
pub fn control_command(
    user: &str,
    verb: &[&str],
    unit: &str,
    app_id: &str,
    scopes: &[String],
) -> Result<Vec<String>, String> {
    named_command(user, verb, Some(unit), app_id, scopes)
}

/// `control_command` for a child instance (ADR-041, RUY-1052): `verb` on `scopes` alone, the
/// child's own scopes (`scope::RunScopes::child`), never the parent's unit. No scope is an error
/// (there is nothing of the child to reach). Pure; user, app and every scope are validated again.
pub fn child_command(
    user: &str,
    verb: &[&str],
    app_id: &str,
    scopes: &[String],
) -> Result<Vec<String>, String> {
    if scopes.is_empty() {
        return Err(format!("no scope of the child of {app_id} is left"));
    }
    named_command(user, verb, None, app_id, scopes)
}

/// `systemctl --user --machine=<user>@.host <verb>... [<unit>] <scope>...`, every name checked.
fn named_command(
    user: &str,
    verb: &[&str],
    unit: Option<&str>,
    app_id: &str,
    scopes: &[String],
) -> Result<Vec<String>, String> {
    let mut args = user_systemctl(user)?;
    if !valid_session_app_id(app_id) {
        return Err(format!("not an application id: {app_id:?}"));
    }
    if let Some(bad) = scopes.iter().find(|s| !is_app_scope(app_id, s)) {
        return Err(format!("not a scope of {app_id}: {bad:?}"));
    }
    args.extend(verb.iter().map(|v| (*v).to_owned()));
    args.extend(unit.map(str::to_owned));
    args.extend(scopes.iter().cloned());
    Ok(args)
}

/// The verb of a `Stop`, and of the stop of a run that could not be identified (RUY-1495).
pub const STOP_VERB: &[&str] = &["stop", "--no-block"];

/// The verb of a thaw (T-457), of the thaw before the stop of a run that could not be identified
/// (ADR-052: a frozen unit cannot handle the stop's SIGTERM), and of the one before a kill
/// (`thaw_and_kill`).
pub const THAW_VERB: &[&str] = &["thaw"];

/// The verb of the kill (the backstop of a `Stop`, and `Kill`, RUY-736).
pub const KILL_VERB: &[&str] = &["kill", "--signal=SIGKILL", "--kill-whom=all"];

/// Asks which of the units it is given are frozen (`FreezerState`, read with `parse_show`).
const FREEZER_QUERY: &[&str] = &["show", "--property=Id", "--property=FreezerState"];

/// The unit a kill of the run `unit` names besides its `scopes`. When it has ended already
/// (`unit_ended`: its end is held for a live scope, `RunScopes::unit_ended`) and scopes are
/// listed, the unit is left out: systemctl answers a unit that is not loaded with "Failed to kill
/// unit ...: not loaded" and exits non-zero (the Dell, 2026-11-15: the kill reached the scope, but
/// every kill of such a run read as a failure in the journal). With no scope listed the unit is
/// named anyway (a failed listing must not leave the kill with no target).
pub fn kill_target<'a>(unit: &'a str, scopes: &[String], unit_ended: bool) -> Option<&'a str> {
    (!unit_ended || scopes.is_empty()).then_some(unit)
}

/// How one bounded `systemctl` to a user's manager went.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Answer {
    /// It worked; its output.
    Said(String),
    /// It failed: the manager answers, and refused.
    Refused,
    /// No answer in time: the manager may be stuck.
    Silent,
}

/// What `thaw_and_kill` did.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Killed {
    /// The units and scopes it thawed first.
    pub thawed: Vec<String>,
    /// The manager says that it carried out the kill. Not when it refused it (a unit that had gone
    /// already, or a manager that cannot be reached) or gave no answer.
    pub done: bool,
}

/// The kill of a run (`unit`, see `kill_target`, and `scopes`) or of a child instance (`None` and
/// its own scopes): the one way anything is killed (RUY-2300, ADR-052 point 6). What is frozen is
/// thawed first: whatever systemd starts inside a unit's cgroup never gets to its exec in a frozen
/// one, and the whole manager waits for it (no launch unit has such a process of its own since
/// RUY-2311, `launch_command_in`). Only what the manager says is frozen is thawed, since it refuses
/// a unit that is stopping (the kill after a `Stop`'s grace); all of it when the manager refuses to
/// say. `run` runs one `systemctl`, bounded: the kill follows whatever was refused before it. A
/// manager that is silent gets no further call. A kill that is not `Killed::done` is PID 1's
/// (`kill_app_until`). An error is a bad name (nothing was run); user, app and every scope are validated.
pub fn thaw_and_kill(
    user: &str,
    unit: Option<&str>,
    app_id: &str,
    scopes: &[String],
    mut run: impl FnMut(&[String]) -> Answer,
) -> Result<Killed, String> {
    if unit.is_none() && scopes.is_empty() {
        return Err(format!("nothing of {app_id} is left to kill"));
    }
    let query = named_command(user, FREEZER_QUERY, unit, app_id, scopes)?;
    let kill = named_command(user, KILL_VERB, unit, app_id, scopes)?;
    let mut killed = Killed::default();
    let states = match run(&query) {
        Answer::Said(text) => Some(parse_show(&text)),
        Answer::Refused => None,
        Answer::Silent => return Ok(killed),
    };
    let frozen = |name: &str| {
        states.as_ref().is_none_or(|units| {
            units
                .iter()
                .any(|u| u.id == name && !matches!(u.freezer_state.as_str(), "" | "running"))
        })
    };
    let frozen_unit = unit.filter(|u| frozen(u));
    let frozen_scopes: Vec<String> = scopes.iter().filter(|s| frozen(s)).cloned().collect();
    if frozen_unit.is_some() || !frozen_scopes.is_empty() {
        let thaw = named_command(user, THAW_VERB, frozen_unit, app_id, &frozen_scopes)?;
        match run(&thaw) {
            Answer::Said(_) => {
                killed.thawed.extend(frozen_unit.map(str::to_owned));
                killed.thawed.extend(frozen_scopes);
            }
            Answer::Refused => {}
            Answer::Silent => return Ok(killed),
        }
    }
    killed.done = matches!(run(&kill), Answer::Said(_));
    Ok(killed)
}

/// The cgroup that holds the units of the apps in the manager of the user `uid`: the one slice a
/// user manager puts a transient service and a Flatpak scope in.
pub fn app_slice(uid: u32) -> String {
    format!("/user.slice/user-{uid}.slice/user@{uid}.service/{APP_SLICE}")
}

const APP_SLICE: &str = "app.slice";

/// What a kill of `unit` and `scopes` (as `thaw_and_kill` takes them) has to reach of `present`,
/// the cgroups there are in the user's `app_slice`, when the manager is silent and can list
/// nothing: the unit and every scope of its app, or, without a unit, the named scopes alone.
pub fn outside_targets(
    unit: Option<&str>,
    app_id: &str,
    scopes: &[String],
    present: &[String],
) -> Vec<String> {
    let named = |name: &String| match unit {
        Some(unit) => name == unit || is_app_scope(app_id, name),
        None => scopes.contains(name) && is_app_scope(app_id, name),
    };
    present.iter().filter(|n| named(n)).cloned().collect()
}

/// How long one `systemctl` of `Stop`, the kill or a sweep may take: a manager that does not
/// answer must not hold up its user's watch (a sweep runs on it) or a `Stop` for long.
pub const SYSTEMCTL_LIMIT: Duration = Duration::from_secs(5);

/// How long the calls of one kill to the user's manager may take together, the listing of the
/// scopes included. What it has not done by then is PID 1's.
pub const MANAGER_KILL_LIMIT: Duration = Duration::from_secs(10);

/// How long the calls of one kill to PID 1 may take together, however many cgroups the run has.
pub const PID1_KILL_LIMIT: Duration = Duration::from_secs(5);

/// How long the processes of the cgroups PID 1 has killed get to go, all of them together.
pub const GONE_LIMIT: Duration = Duration::from_secs(2);

/// What a kill needs of the system (`systemd.rs`; a fake with its own clock in the tests).
pub trait KillOs {
    fn now(&self) -> Instant;
    /// Runs one `systemctl` for at most `limit`.
    fn systemctl(&self, args: &[String], limit: Duration) -> Answer;
    /// The uid of `user` and the names of the cgroups in its `app_slice`, read from the kernel.
    fn app_cgroups(&self, user: &str) -> Result<(u32, Vec<String>), String>;
    /// Has the cgroup `name` in the `app_slice` of `uid` a process? One that is gone has none; one
    /// that cannot be read may.
    fn lives(&self, uid: u32, name: &str) -> bool;
    /// A moment before `lives` is asked again.
    fn pause(&self);
}

/// One `systemctl` within `SYSTEMCTL_LIMIT` and before `until`; none, and so `Silent`, after it.
fn systemctl_until(os: &dyn KillOs, args: &[String], until: Instant) -> Answer {
    let left = until.saturating_duration_since(os.now());
    if left.is_zero() {
        return Answer::Silent;
    }
    os.systemctl(args, left.min(SYSTEMCTL_LIMIT))
}

/// The kill of the run `unit` of `app_id` in `user`'s manager: lists the app's scopes, then
/// `kill_app_until`. A manager that cannot list them is asked nothing more: a kill of the unit alone
/// would leave the app, which is in its scope, so PID 1 does it all (`kill_outside`). `listed` is
/// told once whether there was a scope to name, and says whether the unit has ended already
/// (`kill_target`). An error, logged too, when something may still live. Over within
/// `MANAGER_KILL_LIMIT`, `PID1_KILL_LIMIT` and `GONE_LIMIT`.
pub fn kill_run(
    os: &dyn KillOs,
    user: &str,
    unit: &str,
    app_id: &str,
    listed: impl FnOnce(bool) -> bool,
) -> Result<(), String> {
    let until = os.now() + MANAGER_KILL_LIMIT;
    let list = list_scopes_command(user, app_id)?;
    if let Answer::Said(out) = systemctl_until(os, &list, until) {
        let scopes = app_scopes(app_id, &out);
        let ended = listed(!scopes.is_empty());
        let named = kill_target(unit, &scopes, ended);
        return kill_app_until(os, user, named, app_id, &scopes, until);
    }
    let killed = kill_outside(os, user, Some(unit), app_id, &[]);
    listed(killed.iter().flatten().any(|name| name != unit));
    killed.map(|_| ())
}

/// The kill of a child instance's `scopes`, or of the ones that came late: `kill_run` without a
/// unit and a listing, with the same bounds.
pub fn kill_scopes(
    os: &dyn KillOs,
    user: &str,
    app_id: &str,
    scopes: &[String],
) -> Result<(), String> {
    kill_app_until(
        os,
        user,
        None,
        app_id,
        scopes,
        os.now() + MANAGER_KILL_LIMIT,
    )
}

/// The kill as `thaw_and_kill` does it, before `until`; what it thawed is in the journal. Whatever
/// the manager says to it but that it is done (it refused, or gave no answer), `kill_outside`
/// follows and what still lives is the judge: a unit that had merely gone already is no error.
fn kill_app_until(
    os: &dyn KillOs,
    user: &str,
    unit: Option<&str>,
    app_id: &str,
    scopes: &[String],
    until: Instant,
) -> Result<(), String> {
    let run = |args: &[String]| systemctl_until(os, args, until);
    let killed = thaw_and_kill(user, unit, app_id, scopes, run)
        .inspect_err(|err| eprintln!("ruya-session: no kill of {app_id} of {user}: {err}"))?;
    if !killed.thawed.is_empty() {
        eprintln!(
            "ruya-session: thawed {} (before the kill)",
            killed.thawed.join(" ")
        );
    }
    if !killed.done {
        kill_outside(os, user, unit, app_id, scopes)?;
    }
    Ok(())
}

/// The kill that the user's manager did not carry out (RUY-2311): it is stuck, cannot be reached,
/// or refused. The cgroups are read from the kernel (`outside_targets`) and killed by PID 1
/// (`kill_through_pid1`), which frees a manager that waits for a process in one of them. The
/// cgroups it killed; an error, logged too, when one still has a process.
fn kill_outside(
    os: &dyn KillOs,
    user: &str,
    unit: Option<&str>,
    app_id: &str,
    scopes: &[String],
) -> Result<Vec<String>, String> {
    eprintln!("ruya-session: the manager of {user} did not kill {app_id}: PID 1 does");
    os.app_cgroups(user)
        .and_then(|(uid, present)| {
            let targets = outside_targets(unit, app_id, scopes, &present);
            kill_through_pid1(os, uid, &targets)?;
            Ok(targets)
        })
        .inspect(|done| match done.as_slice() {
            [] => eprintln!("ruya-session: nothing of {app_id} of {user} was left to kill"),
            _ => eprintln!("ruya-session: PID 1 killed {}", done.join(" ")),
        })
        .inspect_err(|err| eprintln!("ruya-session: no kill of {app_id} of {user}: {err}"))
}

/// SIGKILL to everything in `targets` (`outside_targets`) without the user's manager: PID 1 kills
/// the cgroup, which is inside its own `user@<uid>.service`, frozen or not. That also frees a
/// manager that waits for a process it started in there. What still lives `GONE_LIMIT` after it is
/// the error, not a call's own failure: PID 1 refuses a cgroup that went meanwhile.
fn kill_through_pid1(os: &dyn KillOs, uid: u32, targets: &[String]) -> Result<(), String> {
    let until = os.now() + PID1_KILL_LIMIT;
    for target in targets {
        let kill = [
            "systemctl".to_owned(),
            "--no-pager".to_owned(),
            "--no-ask-password".to_owned(),
            "kill".to_owned(),
            "--signal=SIGKILL".to_owned(),
            "--kill-whom=cgroup".to_owned(),
            format!("--kill-subgroup={APP_SLICE}/{target}"),
            format!("user@{uid}.service"),
        ];
        systemctl_until(os, &kill, until);
    }
    let gone_by = os.now() + GONE_LIMIT;
    loop {
        let left: Vec<&str> = targets
            .iter()
            .map(String::as_str)
            .filter(|t| os.lives(uid, t))
            .collect();
        if left.is_empty() {
            return Ok(());
        }
        if os.now() >= gone_by {
            return Err(format!("PID 1 did not end {}", left.join(" ")));
        }
        os.pause();
    }
}

/// The `systemctl` argument lists that clear what is left of a run of `app_id` in `user`'s
/// manager once its end is handed on (`scope::Sweep`, T-435): stop the app's scopes that are
/// still loaded (a second scope the Flatpak portal made, such as an Electron app's sandboxed
/// zygote), then clear the `failed` state of the ones systemd had to kill, so no scope of the
/// app stays listed. `scopes` is what `app_scopes` found (exact names; none: nothing to do).
/// `--no-block`: the stop is queued, so the sweep is quick and over before the end reaches the
/// core. Pure; user, app and every scope are validated again.
pub fn sweep_commands(
    user: &str,
    app_id: &str,
    scopes: &[String],
) -> Result<Vec<Vec<String>>, String> {
    let base = user_systemctl(user)?;
    if !valid_session_app_id(app_id) {
        return Err(format!("not an application id: {app_id:?}"));
    }
    if let Some(bad) = scopes.iter().find(|s| !is_app_scope(app_id, s)) {
        return Err(format!("not a scope of {app_id}: {bad:?}"));
    }
    if scopes.is_empty() {
        return Ok(Vec::new());
    }
    let command = |verb: &[&str]| {
        let mut args = base.clone();
        args.extend(verb.iter().map(|v| (*v).to_owned()));
        args.extend(scopes.iter().cloned());
        args
    };
    Ok(vec![command(STOP_VERB), command(&["reset-failed"])])
}

/// The environment every app on the console gets (`app_env` then adds its Wayland socket and
/// `with_pulse_server` its sound server). The console has no X server (no XWayland), so the
/// toolkits that would try X11 first are told this is a Wayland session:
///   - `SDL_VIDEODRIVER=wayland`: SDL 2 otherwise tries X11 first and, without the
///     xdg-decoration protocol, may never try Wayland ("No available video device").
///   - `XDG_SESSION_TYPE=wayland` (T-435): Chromium and Electron choose their Ozone platform by
///     it (`--ozone-platform-hint=auto`); without it they take X11, find no `$DISPLAY` and exit
///     ("Missing X server or $DISPLAY"). ACBR (Electron 42) on the Dell showed no window for
///     that reason. `flatpak run` passes the variable into the sandbox.
///
/// And two for the pad, which may be the player's own kind (matched pads, 06 §5.5; RUY-2338). They
/// are true of every game and every pad, so no launch asks which pad it is:
///   - `PROTON_NO_HIDRAW`: no hidraw node opens in a sandbox, and Proton gives a game no
///     controller at all for a Sony pad it means to read there.
///   - `SDL_GAMECONTROLLER_USE_BUTTON_LABELS=0`: SDL 2 names a Nintendo pad's buttons by label, so
///     the bottom one would be B; games get positional buttons (06 §7). It changes no other pad.
///
/// Never as `--env` of `flatpak run`: Flatpak records that in the instance's `extra-args`, and
/// Platform1 admits only `ruya_flatpak::RUN_CONTEXT_ARGS`.
pub fn console_env() -> Vec<(String, String)> {
    [
        ("SDL_VIDEODRIVER", "wayland"),
        ("XDG_SESSION_TYPE", "wayland"),
        PROTON_NO_HIDRAW,
        ("SDL_GAMECONTROLLER_USE_BUTTON_LABELS", "0"),
    ]
    .map(|(key, value)| (key.to_owned(), value.to_owned()))
    .to_vec()
}

/// Is the application in the Flatpak installation under `root` (the one it runs from,
/// `ruya_flatpak::installation_for(app_id).root()`)?
/// Flatpak keeps `app/<id>/current` (a link to `<arch>/<branch>`) for an installed app and
/// removes the directory on uninstall. A file check, so no process is started per launch.
pub fn flatpak_app_installed(root: &Path, app_id: &str) -> bool {
    valid_session_app_id(app_id) && root.join("app").join(app_id).join("current").exists()
}

/// The version of the installed app, from the first `<release version="...">` of its AppStream
/// file, or "" when it has none (or the app is not installed). For the play ledger (T-247); an
/// update that lands while the app runs is not noticed, so a session keeps the version it began
/// with.
pub fn flatpak_app_version(root: &Path, app_id: &str) -> String {
    if !valid_session_app_id(app_id) {
        return String::new();
    }
    let files = root
        .join("app")
        .join(app_id)
        .join("current")
        .join("active")
        .join("files");
    let candidates = [
        files
            .join("share/metainfo")
            .join(format!("{app_id}.metainfo.xml")),
        files
            .join("share/appdata")
            .join(format!("{app_id}.appdata.xml")),
    ];
    for path in candidates {
        let Ok(text) = std::fs::read_to_string(path) else {
            continue;
        };
        if let Some(i) = text.find("<release ") {
            let tag = &text[i..];
            let tag = &tag[..tag.find('>').unwrap_or(tag.len())];
            if let Some(v) = tag.split("version=\"").nth(1) {
                let version = v.split('"').next().unwrap_or("");
                if !version.is_empty() && version.len() <= 32 {
                    return version.to_owned();
                }
            }
        }
    }
    String::new()
}

/// Where the compositor (`ruya-shell`) keeps one Wayland socket per profile user (ADR-023):
/// `/run/ruya-wayland/<user>`, owned by `ruya-shell`, mode 0600 plus one ACL entry that lets only
/// that user connect. The directory is the compositor unit's `RuntimeDirectory` (0711).
pub const WAYLAND_DIR: &str = "/run/ruya-wayland";

/// The `WAYLAND_DISPLAY` an app of `user` gets: the absolute path of that user's socket in `dir`.
/// `flatpak run` binds exactly this socket into the sandbox (as `wayland-0`), never the directory,
/// so a sandboxed app never learns where the sockets of other profiles are. `None` for anything
/// that is not a profile user.
pub fn wayland_display(dir: &str, user: &str) -> Option<String> {
    profile_of_user(user).map(|_| format!("{dir}/{user}"))
}

/// Where `ruya-pulse@.service` makes each profile user's sound server socket (ADR-010, T-365):
/// `/run/ruya-pulse/<user>/native`, in a directory only that user can pass.
pub const PULSE_DIR: &str = "/run/ruya-pulse";

/// The `PULSE_SERVER` an app of `user` gets: that user's own pulse socket in `dir`. `flatpak run
/// --socket=pulseaudio` binds exactly this socket into the sandbox. `None` for anything that is
/// not a profile user.
pub fn pulse_server(dir: &str, user: &str) -> Option<String> {
    profile_of_user(user).map(|_| format!("unix:{dir}/{user}/native"))
}

/// `env` with `PULSE_SERVER` set to `user`'s own sound server (one already there is replaced).
pub fn with_pulse_server(
    mut env: Vec<(String, String)>,
    dir: &str,
    user: &str,
) -> Vec<(String, String)> {
    if let Some(server) = pulse_server(dir, user) {
        env.retain(|(key, _)| key != "PULSE_SERVER");
        env.push(("PULSE_SERVER".to_owned(), server));
    }
    env
}

/// The argument list that starts `user`'s sound server in `ruya-shell`'s manager and waits until
/// it runs. Pure; the user is validated again, so the instance name is a plain identifier.
pub fn pulse_start_command(user: &str) -> Result<Vec<String>, String> {
    if profile_of_user(user).is_none() {
        return Err(format!("not a profile user: {user:?}"));
    }
    Ok(vec![
        "systemctl".to_owned(),
        "--user".to_owned(),
        "--no-pager".to_owned(),
        "--no-ask-password".to_owned(),
        "--machine=ruya-shell@.host".to_owned(),
        "start".to_owned(),
        format!("ruya-pulse@{user}.service"),
    ])
}

/// Where `ruya-devices` is installed: `--park-audio` runs it in `ruya-shell`'s manager (T-466).
pub const DEVICES_PROGRAM: &str = "/usr/bin/ruya-devices";

fn checked_user(user: &str) -> Result<(), String> {
    if profile_of_user(user).is_some() {
        Ok(())
    } else {
        Err(format!("not a profile user: {user:?}"))
    }
}

fn checked_apps(ids: &[String]) -> Result<String, String> {
    match ids.iter().find(|id| !valid_session_app_id(id)) {
        Some(bad) => Err(format!("not an application id: {bad:?}")),
        None => Ok(ids.join(",")),
    }
}

/// The argument list that parks the sound of `user`'s frozen apps and puts back the others
/// (T-466): `ruya-devices --park-audio` as a transient unit of `ruya-shell`'s manager, the only
/// place that reaches the console's PipeWire (ADR-010; this service runs as root with no
/// capability and no access to `/run/user`). Waited for and bounded (`RuntimeMaxSec`). Pure;
/// every name is validated again.
pub fn park_audio_command(
    user: &str,
    frozen: &[String],
    running: &[String],
) -> Result<Vec<String>, String> {
    checked_user(user)?;
    let frozen = checked_apps(frozen)?;
    let running = checked_apps(running)?;
    let mut args: Vec<String> = [
        "systemd-run",
        "--machine=ruya-shell@.host",
        "--user",
        "--wait",
        "--quiet",
        "--collect",
        "--no-ask-password",
        "--property=RuntimeMaxSec=15",
        "--",
        DEVICES_PROGRAM,
        "--park-audio",
    ]
    .into_iter()
    .map(str::to_owned)
    .collect();
    args.push(user.to_owned());
    args.push(format!("--frozen={frozen}"));
    args.push(format!("--running={running}"));
    Ok(args)
}

/// One sound request (`Spawner::app_audio`, T-466): a profile user, its frozen apps, its running ones.
pub type AudioJob = (String, Vec<String>, Vec<String>);

/// How often a sound request is tried in all (a failed restore would leave a thawed game playing
/// into the null sink until its next Freeze).
pub const PARK_TRIES: u32 = 3;
/// The pause before a failed request is tried again.
pub const PARK_RETRY: Duration = Duration::from_secs(2);

/// The sound requests waiting for the worker, in order (T-466). Each request is the whole state of
/// its user, so a newer one replaces a queued one of the same user, and a failed one is tried
/// again only while no newer one of that user is queued. Pure.
#[derive(Debug, Default)]
pub struct AudioQueue {
    /// The request and how often it was tried.
    jobs: Vec<(AudioJob, u32)>,
}

impl AudioQueue {
    /// Queues `job`, replacing a queued request (or a pending retry) of the same user.
    pub fn push(&mut self, job: AudioJob) {
        self.jobs.retain(|(queued, _)| queued.0 != job.0);
        self.jobs.push((job, 0));
    }

    /// The next request to run and how often it was tried before.
    pub fn pop(&mut self) -> Option<(AudioJob, u32)> {
        (!self.jobs.is_empty()).then(|| self.jobs.remove(0))
    }

    /// `job` failed after `tries` earlier tries: queued again (true) unless it has had
    /// `PARK_TRIES` or a newer request of its user is queued.
    pub fn failed(&mut self, job: AudioJob, tries: u32) -> bool {
        if tries + 1 >= PARK_TRIES || self.jobs.iter().any(|(queued, _)| queued.0 == job.0) {
            return false;
        }
        self.jobs.push((job, tries + 1));
        true
    }

    pub fn is_empty(&self) -> bool {
        self.jobs.is_empty()
    }

    /// Is a request of `user` queued (a newer one than a retry being waited for)?
    pub fn has(&self, user: &str) -> bool {
        self.jobs.iter().any(|(queued, _)| queued.0 == user)
    }
}

/// The share of a frozen app's `memory.current` that `memory.reclaim` is asked for (T-466): the
/// kernel takes the coldest pages first, and what stays is what the game touches first when it is
/// thawed. A starting value; the Dell numbers decide (task T-466 Outcome).
pub const RECLAIM_PERCENT: u64 = 50;

/// The bytes to ask `memory.reclaim` for, for a cgroup with `current` bytes charged.
pub fn reclaim_amount(current: u64) -> u64 {
    current / 100 * RECLAIM_PERCENT
}

/// The transient unit a reclaim of `app_id` runs as, in the profile user's manager.
pub fn reclaim_unit(app_id: &str) -> String {
    format!("ruya-reclaim-{app_id}.service")
}

/// The script of the reclaim unit: writes each amount to its `memory.reclaim`. A write that the
/// kernel could not satisfy in full fails (EAGAIN) and the next one still runs.
pub const RECLAIM_SCRIPT: &str =
    "while [ \"$#\" -ge 2 ]; do echo \"$1\" > \"$2\"; shift 2; done; exit 0";

/// Where the reclaim of a frozen app stands (RUY-573, RUY-577).
#[derive(Clone, Copy, PartialEq, Eq)]
enum ReclaimState {
    /// Asked for, the thread has not started its unit yet.
    Queued,
    /// The unit was started: a thaw stops it.
    Running,
    /// Thawed before the start: the thread must not start the unit.
    Cancelled,
}

/// Why `ReclaimLedger::try_start` refused a reclaim (RUY-593).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum StartRefusal {
    /// A thaw came before the start (RUY-577).
    Cancelled,
    /// A newer reclaim of the same unit (a re-freeze) replaced this one (RUY-584).
    Replaced,
}

impl StartRefusal {
    /// The words of the journal line "ruya-session: <unit>: no reclaim, <reason>"; the VM check
    /// (`vm-session-check.sh`, freeze-then-thaw step) greps the `Cancelled` one.
    pub fn reason(self) -> &'static str {
        match self {
            StartRefusal::Cancelled => "the app was thawed before it started",
            StartRefusal::Replaced => "a newer reclaim of the app replaced it",
        }
    }
}

/// The reclaims of frozen apps: the thaw stops the `ruya-reclaim-*` unit only for one that really
/// started (RUY-573, never a unit that was not made), and a thaw before the start cancels the
/// reclaim (RUY-577). Every reclaim has its own token (RUY-584): an older thread that outlives a
/// re-freeze can neither start nor remove the newer reclaim's entry. The thread clears its entry
/// when it ends, except when its unit could not be started or timed out (`settle`): an older unit
/// may still run, so the entry stays `Running` and the next thaw stops it (RUY-593). A poisoned
/// lock is recovered (`PoisonError::into_inner`): every operation is one insert or remove, so the
/// map stays consistent and a cancel is still honoured after a panic elsewhere.
#[derive(Default)]
pub struct ReclaimLedger {
    entries: std::sync::Mutex<std::collections::HashMap<String, (u64, ReclaimState)>>,
    generation: std::sync::atomic::AtomicU64,
}

/// Which reclaim of a unit a thread belongs to.
pub type ReclaimToken = u64;

impl ReclaimLedger {
    fn next_token(&self) -> ReclaimToken {
        self.generation
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed)
            + 1
    }

    fn map(
        &self,
    ) -> std::sync::MutexGuard<'_, std::collections::HashMap<String, (u64, ReclaimState)>> {
        self.entries
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// A reclaim of `unit` was asked for; its thread has not started the unit yet. The token goes
    /// to that thread; the entry replaces an older reclaim's.
    pub fn queued(&self, unit: &str) -> ReclaimToken {
        let token = self.next_token();
        self.map()
            .insert(unit.to_owned(), (token, ReclaimState::Queued));
        token
    }

    /// The unit of `unit`'s reclaim is started.
    pub fn started(&self, unit: &str) {
        let token = self.next_token();
        self.map()
            .insert(unit.to_owned(), (token, ReclaimState::Running));
    }

    /// Right before the thread starts the unit: refused when a thaw cancelled this reclaim
    /// meanwhile (its entry goes) or a newer reclaim replaced it; otherwise the reclaim counts as
    /// started.
    pub fn try_start(&self, unit: &str, token: ReclaimToken) -> Result<(), StartRefusal> {
        let mut map = self.map();
        match map.get(unit).copied() {
            Some((t, ReclaimState::Cancelled)) if t == token => {
                map.remove(unit);
                Err(StartRefusal::Cancelled)
            }
            Some((t, _)) if t == token => {
                map.insert(unit.to_owned(), (token, ReclaimState::Running));
                Ok(())
            }
            _ => Err(StartRefusal::Replaced),
        }
    }

    /// The reclaim thread ends (done, failed or bailed): its own entry goes, a cancelled one too;
    /// a newer reclaim's entry stays.
    pub fn finish(&self, unit: &str, token: ReclaimToken) {
        let mut map = self.map();
        if map.get(unit).is_some_and(|(t, _)| *t == token) {
            map.remove(unit);
        }
    }

    /// The thread ends after `try_start`: `unit_ok` false (the `systemd-run` failed or timed out)
    /// keeps the entry `Running`, since an older `ruya-reclaim-*` unit may still run and only the
    /// next thaw's stop ends it (a stop of a missing unit is harmless); otherwise as `finish`.
    pub fn settle(&self, unit: &str, token: ReclaimToken, unit_ok: bool) {
        if unit_ok {
            self.finish(unit, token);
        }
    }

    /// The thaw: true when the reclaim's unit was started (stop it). A reclaim not yet started is
    /// marked cancelled; one that is not there is left alone.
    pub fn take(&self, unit: &str) -> bool {
        let mut map = self.map();
        match map.get(unit).copied() {
            Some((_, ReclaimState::Running)) => {
                map.remove(unit);
                true
            }
            Some((token, ReclaimState::Queued)) => {
                map.insert(unit.to_owned(), (token, ReclaimState::Cancelled));
                false
            }
            _ => false,
        }
    }
}

/// A cgroup of a profile user's manager, as `systemctl show -p ControlGroup` gives it: absolute,
/// under `/user.slice/`, no `..`, only the characters unit names use.
pub fn valid_user_cgroup(path: &str) -> bool {
    path.starts_with("/user.slice/user-")
        && !path.split('/').any(|part| part == "..")
        && path
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '/' | '.' | '-' | '_' | '@' | '\\'))
}

/// The argument list that reclaims `targets` (bytes, cgroup path as `ControlGroup` gives it) as
/// `user`, in that user's manager (T-466): the user owns the cgroups of its own apps (systemd
/// delegates the manager's subtree to it), while this service may not write the cgroup tree at
/// all (`ProtectControlGroups=`, no capability). Waited for; bounded by `RuntimeMaxSec`. Pure;
/// every name and path is validated again.
pub fn reclaim_command(
    user: &str,
    app_id: &str,
    targets: &[(u64, String)],
) -> Result<Vec<String>, String> {
    checked_user(user)?;
    if !valid_session_app_id(app_id) {
        return Err(format!("not an application id: {app_id:?}"));
    }
    if targets.is_empty() {
        return Err(format!("nothing of {app_id} to reclaim"));
    }
    let mut args: Vec<String> = vec![
        "systemd-run".to_owned(),
        format!("--machine={user}@.host"),
        "--user".to_owned(),
        "--wait".to_owned(),
        "--quiet".to_owned(),
        "--collect".to_owned(),
        "--no-ask-password".to_owned(),
        format!("--unit={}", reclaim_unit(app_id)),
        "--property=RuntimeMaxSec=30".to_owned(),
        "--".to_owned(),
        "/usr/bin/sh".to_owned(),
        "-c".to_owned(),
        RECLAIM_SCRIPT.to_owned(),
        "ruya-reclaim".to_owned(),
    ];
    for (bytes, cgroup) in targets {
        if !valid_user_cgroup(cgroup) {
            return Err(format!("not a cgroup of a user's manager: {cgroup:?}"));
        }
        args.push(bytes.to_string());
        args.push(format!("/sys/fs/cgroup{cgroup}/memory.reclaim"));
    }
    Ok(args)
}

/// `systemctl --user -M <user>@.host stop --no-block ruya-reclaim-<app>.service`: a running
/// reclaim ends (its write is interrupted by the signal). Pure.
pub fn cancel_reclaim_command(user: &str, app_id: &str) -> Result<Vec<String>, String> {
    let mut args = user_systemctl(user)?;
    if !valid_session_app_id(app_id) {
        return Err(format!("not an application id: {app_id:?}"));
    }
    args.extend([
        "stop".to_owned(),
        "--no-block".to_owned(),
        reclaim_unit(app_id),
    ]);
    Ok(args)
}

/// `systemctl --user -M <user>@.host show -p ControlGroup --value <unit>...`. Pure.
pub fn control_groups_command(user: &str, units: &[String]) -> Result<Vec<String>, String> {
    let mut args = user_systemctl(user)?;
    if units.is_empty()
        || units.iter().any(|u| {
            u.is_empty()
                || !u
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || "._-@\\".contains(c))
        })
    {
        return Err(format!("not unit names: {units:?}"));
    }
    args.extend(["show", "-p", "ControlGroup", "--value"].map(str::to_owned));
    args.extend(units.iter().cloned());
    Ok(args)
}

/// The cgroups `control_groups_command` printed: one per unit, blank lines between units. Only
/// valid user cgroups (`valid_user_cgroup`); no duplicates.
pub fn parse_control_groups(text: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for line in text.lines().map(str::trim) {
        if valid_user_cgroup(line) && !out.iter().any(|o| o == line) {
            out.push(line.to_owned());
        }
    }
    out
}

/// The active swap devices, in the system manager (systemd follows every swap in /proc/swaps
/// as a `.swap` unit; this service's `ProcSubset=pid` hides /proc/swaps itself).
pub const SWAP_COMMAND: [&str; 7] = [
    "systemctl",
    "list-units",
    "--type=swap",
    "--state=active",
    "--plain",
    "--no-legend",
    "--no-pager",
];

/// Does the listing of `SWAP_COMMAND` name an active swap unit?
pub fn any_swap(listing: &str) -> bool {
    listing.lines().any(|line| {
        line.split_whitespace()
            .next()
            .is_some_and(|unit| unit.ends_with(".swap"))
    })
}

/// The environment of one app of `user`: `base`, with `WAYLAND_DISPLAY` set to the user's own
/// socket when there is a socket directory (one in `base` is replaced).
pub fn app_env(
    base: &[(String, String)],
    wayland_dir: Option<&str>,
    user: &str,
) -> Vec<(String, String)> {
    let mut env = base.to_vec();
    if let Some(display) = wayland_dir.and_then(|dir| wayland_display(dir, user)) {
        env.retain(|(key, _)| key != "WAYLAND_DISPLAY");
        env.push(("WAYLAND_DISPLAY".to_owned(), display));
    }
    env
}

/// The argument list that starts `ruya-session app-run <app_id>` (which runs `flatpak run
/// --system --device=input --instance-id-fd=3 <app_id>`, `app_run`) as `user` in that user's
/// systemd manager and waits for it (`--wait`: the process lives as long as the app does, and
/// prints the start and the end on stderr, see `parse_run_line`). `Type=notify` makes the start
/// line mean "app-run said READY with the instance id": the X server (X11 mode) is up and Flatpak
/// has made the sandbox's instance. Pure: nothing is executed. Every value is validated again here
/// (the core has checked them already), so the list holds only plain identifiers, and the
/// application id comes after `--` so it can never be read as an option.
pub fn launch_command(
    user: &str,
    app_id: &str,
    env: &[(String, String)],
) -> Result<Vec<String>, String> {
    launch_command_in(
        user,
        app_id,
        &flatpak_item(app_id),
        env,
        DisplayMode::Wayland,
        &[],
    )
}

/// What a launch unit's `Description` starts with; the run's item follows (ADR-048 A15
/// amendment k.5, RUY-1640).
pub const ITEM_DESCRIPTION: &str = "ruya-item ";

/// The `Description` of the launch unit of a run of `item` (`launch_command_in`): the one place
/// it is built, so an adoption after a restart of this service reads the item back
/// (`adopted_item`). The value lives exactly as long as the unit.
pub fn unit_description(item: &str) -> String {
    format!("{ITEM_DESCRIPTION}{item}")
}

/// The item of an adopted run of `app_id`, from its unit's `description` (ADR-048 A15 amendment
/// k.5): what follows the exact `ITEM_DESCRIPTION` prefix when LaunchItem's parser
/// (`ruya_ids::parse_item`) takes it and a unit can carry it: a ROM entry, or the unit's own app
/// (`flatpak:<app_id>`; a Steam game has no unit of its own). Anything else is `flatpak:<app_id>`,
/// what adoption gave before RUY-1640.
pub fn adopted_item(description: &str, app_id: &str) -> String {
    let own = flatpak_item(app_id);
    let item = description.strip_prefix(ITEM_DESCRIPTION);
    match item.and_then(parse_item) {
        Some(ItemId::Rom(_)) => item.unwrap_or_default().to_owned(),
        _ => own,
    }
}

/// A launch argument is one plain word (it reaches `systemd-run` and the app's argv as one
/// entry): ASCII letters, digits and `-_.=:/`, at most 64 characters.
pub fn valid_app_arg(arg: &str) -> bool {
    !arg.is_empty()
        && arg.len() <= 64
        && arg
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.' | '=' | ':' | '/'))
}

/// How an app reaches the screen (ADR-034): on the profile's Wayland socket, or through a private
/// X server that the unit's app-run starts first (`x11::needs_x11`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DisplayMode {
    Wayland,
    X11,
}

/// This binary in the image: the main process of every launch unit (`app-run`) and the short
/// helpers around it.
pub const SESSION_PROGRAM: &str = "/usr/bin/ruya-session";

/// The `steam-probe` helper of a new scope of Steam's run (ADR-041 point 2, RUY-1052): this binary
/// as `user`, in that user's manager, with its stdout piped back (`--pipe`, the shape of the
/// manager bridge in `follow.rs`), waited for and bounded by `RuntimeMaxSec`. The caller bounds
/// the call too (`bounded::run_bounded`) and checks the answer (`steam_probe::parse_answer`).
/// Pure; user and scope are validated again.
pub fn steam_probe_command(user: &str, scope: &str) -> Result<Vec<String>, String> {
    if !crate::steam_probe::valid_scope(scope) {
        return Err(format!("not a Flatpak scope: {scope:?}"));
    }
    helper_command(
        user,
        Output::Piped,
        3,
        None,
        &[],
        &[],
        &[SESSION_PROGRAM, crate::steam_probe::SUBCOMMAND, scope],
    )
}

/// The `kill-setup` helper of a Stop (RUY-2097, `stop_setup`): this binary as `user`, in that
/// user's manager, over all of the app's `scopes`. Waited for and bounded as `steam-probe` is; its
/// exit status is the answer (`stop_setup::KILLED_EXIT`). Pure; user and scopes are validated again.
pub fn kill_setup_command(user: &str, scopes: &[String]) -> Result<Vec<String>, String> {
    if scopes.is_empty() {
        return Err("no scope to end".to_owned());
    }
    if let Some(bad) = scopes.iter().find(|s| !crate::steam_probe::valid_scope(s)) {
        return Err(format!("not a Flatpak scope: {bad:?}"));
    }
    let mut command = vec![SESSION_PROGRAM, crate::stop_setup::SUBCOMMAND];
    command.extend(scopes.iter().map(String::as_str));
    helper_command(user, Output::Journal, 3, None, &[], &[], &command)
}

/// The `x11-cleanup` helper after the end of an X11-mode run (`systemd::sweep`, RUY-2311): this
/// binary as `user`, in a short unit of its own in that user's manager, so nothing has to start in
/// the run's cgroup. Waited for and bounded as `steam-probe` is; the same program as the same user
/// as the `ExecStopPost` it replaces. Pure; user and app are validated again.
pub fn x11_cleanup_command(user: &str, app_id: &str) -> Result<Vec<String>, String> {
    if !valid_session_app_id(app_id) {
        return Err(format!("not an application id: {app_id:?}"));
    }
    let command = [SESSION_PROGRAM, crate::app_run::X11_CLEANUP, app_id];
    helper_command(user, Output::Journal, 3, None, &[], &[], &command)
}

/// Where a helper's stdout goes (`helper_command`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Output {
    /// Back to the caller (`--pipe`): the helper answers there.
    Piped,
    /// To the user's journal, like any unit's: the caller only waits for the end.
    Journal,
}

/// The shape of every short helper that runs as a profile user (`steam-probe` and `profile-scan`,
/// which answer on stdout, and the Steam URL forwarder): `systemd-run` in `user`'s manager,
/// waited for, collected, bounded by `RuntimeMaxSec=<runtime_max_sec>`, with the unit
/// `properties` and the environment `env` (`unit_env_args`) after it, then `command`. Its unit
/// is named `unit`, or gets the manager's own name (`run-p<pid>-i<n>`); never an app unit's
/// (`ruya-app-*`, which adoption takes). Pure; the user is validated again.
fn helper_command(
    user: &str,
    output: Output,
    runtime_max_sec: u32,
    unit: Option<&str>,
    properties: &[&str],
    env: &[EnvChange],
    command: &[&str],
) -> Result<Vec<String>, String> {
    checked_user(user)?;
    let mut args: Vec<String> = [
        "systemd-run",
        "--user",
        "--wait",
        "--quiet",
        "--collect",
        "--no-ask-password",
    ]
    .map(str::to_owned)
    .to_vec();
    args.insert(1, format!("--machine={user}@.host"));
    if output == Output::Piped {
        args.insert(3, "--pipe".to_owned());
    }
    args.extend(unit.map(|unit| format!("--unit={unit}")));
    args.push(format!("--property=RuntimeMaxSec={runtime_max_sec}"));
    args.extend(properties.iter().map(|p| format!("--property={p}")));
    args.extend(unit_env_args(env)?);
    args.push("--".to_owned());
    args.extend(command.iter().map(|&c| c.to_owned()));
    Ok(args)
}

/// Where `ruya-library` is installed: its `profile-scan` mode is the per-profile Steam reader.
pub const LIBRARY_PROGRAM: &str = "/usr/bin/ruya-library";
/// The reader mode of `ruya-library` (ADR-045).
pub const PROFILE_SCAN: &str = "profile-scan";
/// How long the reader's unit may run (`RuntimeMaxSec`); the caller waits a little longer.
pub const PROFILE_SCAN_RUNTIME_SECS: u32 = 20;
/// The reader's sandbox (RUY-1056, RUY-1102): it is a native helper, not a Flatpak app, so it
/// gets the hardening of a system service here. It reads the home and writes only to stdout and
/// its own private `/tmp`: no network or socket, no new privileges, capabilities or namespaces,
/// no writable code. Every entry is one a transient unit accepts (no `%h` specifier, no
/// `RestrictAddressFamilies=none`: both are refused over D-Bus, RUY-1102). `ProtectSystem=strict`
/// leaves `/home`, `/run/user` and `/root` writable, as systemd leaves those to `ProtectHome=`;
/// `ProtectHome=read-only` closes them. A `ReadOnlyPaths=` of the home does not: systemd drops it
/// as a no-op (its nearest listed parent, `/`, is read-only already) and the strict table's
/// writable `/home` then lands on `/var/home`, as `/home` is a link there (bootc). Sockets of every
/// family: `socket()` is out of the system-call allow-list (`~@network-io`, kept right after
/// `@system-service`, which it narrows), so a call ends the reader. What the read-only tree does
/// not close (RUY-2219): the profile's other processes, which it could signal (`PrivatePIDs`), a
/// running app's `cgroup.freeze`, which it could open for writing (`ProtectControlGroups`), and
/// the shared `/dev/shm` (one of its own). `KillSignal=`: `PrivatePIDs=` makes the program the first
/// process of its namespace, which the kernel sends no SIGTERM it has no handler for, so ending the
/// unit (a cancel, `RuntimeMaxSec=`) would take `TimeoutStopSec=` (90 s) more (RUY-146). The reader
/// writes only to stdout, so a kill leaves nothing half done.
pub const PROFILE_SCAN_PROPERTIES: [&str; 17] = [
    "MemoryMax=512M",
    "TasksMax=16",
    "NoNewPrivileges=yes",
    "PrivateNetwork=yes",
    "ProtectSystem=strict",
    "ProtectHome=read-only",
    "PrivateTmp=yes",
    "SystemCallFilter=@system-service",
    "SystemCallFilter=~@network-io",
    "MemoryDenyWriteExecute=yes",
    "LockPersonality=yes",
    "RestrictNamespaces=yes",
    "CapabilityBoundingSet=",
    "PrivatePIDs=yes",
    "ProtectControlGroups=yes",
    "TemporaryFileSystem=/dev/shm",
    "KillSignal=SIGKILL",
];

/// The per-profile Steam reader (ADR-045): `ruya-library profile-scan` as `user`, in that user's
/// manager, with the hardening of `PROFILE_SCAN_PROPERTIES`, its JSON piped back. The caller
/// bounds the run too (`bounded::run_capped`) and hands the output unchanged to
/// `Library1.PutProfileItems`, which checks it. Pure; root and any non-profile user are refused.
pub fn profile_scan_command(user: &str) -> Result<Vec<String>, String> {
    helper_command(
        user,
        Output::Piped,
        PROFILE_SCAN_RUNTIME_SECS,
        None,
        &PROFILE_SCAN_PROPERTIES,
        &[],
        &[LIBRARY_PROGRAM, PROFILE_SCAN],
    )
}

/// Where `ruya-saves-agent` is installed (ADR-067).
pub const SAVES_AGENT_PROGRAM: &str = "/usr/libexec/ruya-saves-agent";
/// How the unit of every run of the saves agent is called; nothing else in a profile's manager is.
const SAVES_UNIT_PREFIX: &str = "ruya-saves-";
const SAVES_UNIT_SUFFIX: &str = ".service";

/// The unit of every run that may write the store of `app_id`: one name, so that systemd refuses a second one
/// beside it (ADR-067 point 7e).
pub fn saves_app_unit(app_id: &str) -> String {
    format!("{SAVES_UNIT_PREFIX}app-{app_id}{SAVES_UNIT_SUFFIX}")
}

/// The unit of a run that lists: one of its own for each (`n`, the count of this process), as two readers do not
/// disturb each other and the one of a profile that left may still be ending.
pub fn saves_list_unit(n: u64) -> String {
    let pid = std::process::id();
    format!("{SAVES_UNIT_PREFIX}list-{pid}-{n}{SAVES_UNIT_SUFFIX}")
}

fn valid_saves_unit(unit: &str) -> bool {
    let name = unit.strip_prefix(SAVES_UNIT_PREFIX);
    let name = name.and_then(|n| n.strip_suffix(SAVES_UNIT_SUFFIX));
    name.is_some_and(|n| {
        !n.is_empty()
            && n.chars()
                .all(|c| c.is_ascii_alphanumeric() || "._-".contains(c))
    })
}

/// What every run of the saves agent has beside the reader's hardening (`PROFILE_SCAN_PROPERTIES`, without its
/// `ProtectHome=`): the home is empty but for what the run's row binds, and read-only (08 §4.1; measured by
/// RUY-136). The agent holds its answer (32 MiB at most) and one app's records, which the reader's `MemoryMax=512M`
/// leaves room for. The reader's `KillSignal=SIGKILL` suits the agent too: it has nothing to put away, and what it
/// leaves half done is what a power cut leaves.
pub const SAVES_PROPERTIES: [&str; 2] = ["ProtectHome=tmpfs", "InaccessiblePaths=/var/lib/ruyaos"];
/// The rows of 08 §4.1's table; `{home}` and `{app}` are filled in by `saves_run_command`. A list: every app and
/// every store, to read; a new profile has neither.
pub const SAVES_LIST_PROPERTIES: [&str; 2] = [
    "BindReadOnlyPaths=-{home}/.var/app",
    "BindReadOnlyPaths=-{home}/.local/state/ruyaos/saves",
];
/// A version: the one app, to read, and its store. Without the app's folder the run ends with
/// `EXIT_NAMESPACE` before the agent starts.
pub const SAVES_VERSION_PROPERTIES: [&str; 3] = [
    "BindReadOnlyPaths={home}/.var/app/{app}",
    "StateDirectory=ruyaos/saves/{app}",
    "StateDirectoryMode=0700",
];
/// A run that works in the store alone.
pub const SAVES_STORE_PROPERTIES: [&str; 2] = [
    "StateDirectory=ruyaos/saves/{app}",
    "StateDirectoryMode=0700",
];
/// systemd's exit status of a unit whose file system view could not be made: a folder to bind is not there.
pub const EXIT_NAMESPACE: i32 = 226;

/// A run of the saves agent (ADR-067): as `user`, in that user's manager, under the name `unit`, with the sandbox of
/// `kind`, its request on standard input and its answer piped back. `app_id` is "" for a list and for no other
/// kind. Pure; user, unit and app are validated again.
pub fn saves_run_command(
    user: &str,
    unit: &str,
    kind: RunKind,
    app_id: &str,
) -> Result<Vec<String>, String> {
    let profile = profile_of_user(user).ok_or_else(|| format!("not a profile user: {user:?}"))?;
    if !valid_saves_unit(unit) {
        return Err(format!("not a unit of the saves agent: {unit:?}"));
    }
    let app_ok = match kind {
        RunKind::List => app_id.is_empty(),
        RunKind::Version | RunKind::Store => valid_session_app_id(app_id),
    };
    if !app_ok {
        return Err(format!("not the app of a {} run: {app_id:?}", kind.word()));
    }
    let row: &[&str] = match kind {
        RunKind::List => &SAVES_LIST_PROPERTIES,
        RunKind::Version => &SAVES_VERSION_PROPERTIES,
        RunKind::Store => &SAVES_STORE_PROPERTIES,
    };
    let home = home_of(profile);
    let row: Vec<String> = row
        .iter()
        .map(|p| p.replace("{home}", &home).replace("{app}", app_id))
        .collect();
    let hardening = PROFILE_SCAN_PROPERTIES.into_iter();
    let hardening = hardening.filter(|p| !p.starts_with("ProtectHome="));
    let properties: Vec<&str> = hardening
        .chain(SAVES_PROPERTIES)
        .chain(row.iter().map(String::as_str))
        .collect();
    helper_command(
        user,
        Output::Piped,
        kind.time().as_secs() as u32,
        Some(unit),
        &properties,
        &[],
        &[SAVES_AGENT_PROGRAM],
    )
}

/// The units of the saves agent that `user`'s manager has. An answer, also an empty one, says that the manager is up.
pub fn list_saves_units_command(user: &str) -> Result<Vec<String>, String> {
    let mut args = user_systemctl(user)?;
    args.extend(["list-units", "--all", "--plain", "--no-legend"].map(str::to_owned));
    args.push(format!("{SAVES_UNIT_PREFIX}*{SAVES_UNIT_SUFFIX}"));
    Ok(args)
}

/// The units `list_saves_units_command` printed.
pub fn saves_units(listing: &str) -> Vec<String> {
    let names = listing.lines().filter_map(|l| l.split_whitespace().next());
    let names = names.filter(|n| valid_saves_unit(n));
    names.map(str::to_owned).collect()
}

/// Stops runs of the saves agent and waits until they are gone. The unit is what is stopped: without its `systemd-run`
/// it would work on (RUY-136).
pub fn stop_saves_command(user: &str, units: &[String]) -> Result<Vec<String>, String> {
    let mut args = user_systemctl(user)?;
    if units.is_empty() || !units.iter().all(|u| valid_saves_unit(u)) {
        return Err(format!("not units of the saves agent: {units:?}"));
    }
    args.push("stop".to_owned());
    args.extend(units.iter().cloned());
    Ok(args)
}

/// Asks what a unit of the saves agent does (`saves_unit_works`).
pub fn saves_state_command(user: &str, unit: &str) -> Result<Vec<String>, String> {
    let mut args = user_systemctl(user)?;
    if !valid_saves_unit(unit) {
        return Err(format!("not a unit of the saves agent: {unit:?}"));
    }
    args.extend(["show", "--property=ActiveState", "--value", unit].map(str::to_owned));
    Ok(args)
}

/// Whether the `ActiveState` that `saves_state_command` printed is that of a unit that works.
pub fn saves_unit_works(state: &str) -> bool {
    !matches!(state.trim(), "" | "inactive" | "failed")
}

/// How long the Steam URL forwarder's unit may run (`RuntimeMaxSec`): Steam's own command line
/// hands the URL to the running client and ends within seconds; the caller waits a little longer.
pub const STEAM_URL_RUNTIME_SECS: u32 = 30;

/// The forwarder of a Steam game's URL to the profile's running Steam (ADR-041 point 3,
/// RUY-1067): `flatpak run com.valvesoftware.Steam steam://rungameid/<appid>` (built by
/// `ruya_flatpak::run_command`, with its environment) as `user`, in that user's manager, waited
/// for and bounded by `RuntimeMaxSec`. Steam's own command line passes the URL to the client that
/// runs and ends; root never writes into the profile's home (ADR-045) and never touches Steam's
/// pipe. None of the app table's arguments: it is not Steam's run. Pure; root, any non-profile
/// user and an `appid` that is not digits are refused.
pub fn steam_url_command(user: &str, appid: &str) -> Result<Vec<String>, String> {
    let url = crate::steam_tool::steam_run_url(appid)
        .ok_or_else(|| format!("not a Steam app id: {appid:?}"))?;
    let run = flatpak_run(STEAM_APP_ID, &[], &[url], &[])?;
    let argv: Vec<&str> = run.argv.iter().map(String::as_str).collect();
    helper_command(
        user,
        Output::Journal,
        STEAM_URL_RUNTIME_SECS,
        None,
        &[],
        &run.env,
        &argv,
    )
}

/// `ruya_flatpak::run_command` for `app_id` from its installation (`installation_for`), the one
/// way this service builds a `flatpak run` (ADR-048 A15 amendment c).
pub fn flatpak_run(
    app_id: &str,
    options: &[&str],
    args: &[String],
    env: &[EnvChange],
) -> Result<RunCommand, String> {
    run_command(app_id, installation_for(app_id), options, args, env)
        .map_err(|fault| format!("not an application id: {app_id:?} ({fault:?})"))
}

/// The `systemd-run` arguments that give a unit the environment changes `env`:
/// `--setenv=<key>=<value>` for a value, `--property=UnsetEnvironment=<key>` for a removal (it
/// also removes what the manager itself would set, such as `NOTIFY_SOCKET`). Each key and value
/// is one plain argument: a key of upper-case letters, digits and `_`, a value of letters, digits
/// and `_-./:`; anything else is refused.
fn unit_env_args(env: &[EnvChange]) -> Result<Vec<String>, String> {
    let mut args = Vec::with_capacity(env.len());
    for (key, value) in env {
        let key_ok = !key.is_empty()
            && !key.starts_with(|c: char| c.is_ascii_digit())
            && key
                .chars()
                .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit() || c == '_');
        if !key_ok {
            return Err(format!("bad environment entry: {key:?}"));
        }
        match value {
            Some(value) => {
                let value_ok = !value.is_empty()
                    && value
                        .chars()
                        // `:` for `PULSE_SERVER=unix:/...` (T-365); still one plain argv entry.
                        .all(|c| {
                            c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.' | '/' | ':')
                        });
                if !value_ok {
                    return Err(format!("bad environment entry: {key:?}"));
                }
                args.push(format!("--setenv={key}={value}"));
            }
            None => args.push(format!("--property=UnsetEnvironment={key}")),
        }
    }
    Ok(args)
}

/// `launch_command` for either display mode. The unit's main process is `ruya-session app-run
/// [--x11] <app_id> [app_args]` (`app_run`, ADR-048 A15.3): a `Type=notify` unit with
/// `NotifyAccess=main` and `TimeoutStartSec=90`, started when app-run says `READY=1` with the
/// run's instance id. app-run builds the `flatpak run` (`app_run::flatpak_command`) and gives it
/// the run's environment (`FLATPAK_USER_DIR`, no `NOTIFY_SOCKET`), so the unit carries only the
/// caller's `env`, without the variables the run decides (`ruya_flatpak::run_owns`): the unit's
/// `NOTIFY_SOCKET` is its manager's, which app-run needs. In X11 mode app-run starts the X server
/// first; what a killed one leaves is cleared after the end by a unit of its own
/// (`x11_cleanup_command`). The unit has no process that systemd starts at its end (`ExecStop`,
/// `ExecStopPost`): it would start in the run's cgroup, and when that is frozen (the memory killer
/// ended a paused game) the user's whole manager waits for it without end (RUY-2311). `app_args`
/// (from the app table, `apps::AppTable::args`) follow the app id in both modes; app-run hands them
/// to `flatpak run`.
pub fn launch_command_in(
    user: &str,
    app_id: &str,
    item: &str,
    env: &[(String, String)],
    mode: DisplayMode,
    app_args: &[String],
) -> Result<Vec<String>, String> {
    if profile_of_user(user).is_none() {
        return Err(format!("not a profile user: {user:?}"));
    }
    if !valid_session_app_id(app_id) {
        return Err(format!("not an application id: {app_id:?}"));
    }
    if parse_item(item).is_none() {
        return Err(format!("not an item: {item:?}"));
    }
    if let Some(bad) = app_args.iter().find(|a| !valid_app_arg(a)) {
        return Err(format!("bad launch argument for {app_id}: {bad:?}"));
    }
    let mut args: Vec<String> = [
        "systemd-run",
        "--user",
        "--wait",
        "--collect",
        "--property=Type=notify",
        "--property=NotifyAccess=main",
    ]
    .into_iter()
    .map(str::to_owned)
    .collect();
    args.push(format!(
        "--property=TimeoutStartSec={}",
        crate::app_run::START_TIMEOUT_SECS
    ));
    args.push("--property=KillMode=control-group".to_owned());
    args.push(format!("--machine={user}@.host"));
    args.push(format!("--unit={}", unit_name(user, app_id)));
    args.push(format!("--description={}", unit_description(item)));
    let env: Vec<EnvChange> = env
        .iter()
        .filter(|(key, _)| !run_owns(key))
        .map(|(key, value)| (key.clone(), Some(value.clone())))
        .collect();
    args.extend(unit_env_args(&env)?);
    if app_id == STEAM_APP_ID {
        // Steam's default compatibility tool, once per profile (RUY-35); never blocks the start.
        args.push(exec_start_pre(SESSION_PROGRAM));
    }
    args.push("--".to_owned());
    args.extend(crate::app_run::unit_command(mode, app_id, app_args));
    Ok(args)
}

/// What one line of `systemd-run --wait` says (it writes them to stderr):
///   `Running as unit: <unit>[; invocation ID: ...]`                 the program was executed
///   `Main processes terminated with: code=exited, status=3/NOTIMPLEMENTED`   (or `code=killed,
///   status=15/TERM`; `status` is the exit status, or the signal number after `killed`/`dumped`)
/// Other lines (result, runtime, CPU) say nothing we need.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RunLine {
    Running,
    Ended {
        code: i32,
        signaled: bool,
    },
    /// `status=203/EXEC`: systemd could not execute the program.
    ExecFailed,
}

/// The exit status systemd gives a service whose program it could not execute.
const EXIT_EXEC: i32 = 203;

pub fn parse_run_line(line: &str) -> Option<RunLine> {
    let line = line.trim();
    if line.starts_with("Running as unit:") {
        return Some(RunLine::Running);
    }
    let rest = line.strip_prefix("Main process")?;
    let rest = rest.split_once("terminated with:")?.1;
    let mut code_kind = None;
    let mut status = None;
    let mut status_name = "";
    for part in rest.split(',') {
        let part = part.trim();
        if let Some(kind) = part.strip_prefix("code=") {
            code_kind = Some(kind.trim());
        } else if let Some(num) = part.strip_prefix("status=") {
            // "3/NOTIMPLEMENTED": the number comes first.
            status = num.split('/').next().and_then(|n| n.trim().parse().ok());
            status_name = num.split('/').nth(1).map_or("", str::trim);
        }
    }
    let code = status?;
    match code_kind? {
        "exited" if code == EXIT_EXEC && status_name == "EXEC" => Some(RunLine::ExecFailed),
        "exited" => Some(RunLine::Ended {
            code,
            signaled: false,
        }),
        "killed" | "dumped" => Some(RunLine::Ended {
            code,
            signaled: true,
        }),
        _ => None,
    }
}

/// Turns the lines of one `systemd-run --wait` process, and its own end, into `UnitEvent`s: one
/// `Started` at most, and exactly one `Exited`. The end the unit reported wins over the exit
/// status of `systemd-run` itself (which is only a copy of it, and the only thing there is when
/// the start failed before a unit existed).
pub struct RunFollower {
    unit: String,
    started: bool,
    ended: Option<(i32, bool)>,
    exec_failed: bool,
}

impl RunFollower {
    pub fn new(unit: &str) -> Self {
        RunFollower {
            unit: unit.to_owned(),
            started: false,
            ended: None,
            exec_failed: false,
        }
    }

    pub fn line(&mut self, line: &str) -> Option<UnitEvent> {
        match parse_run_line(line)? {
            RunLine::Running if !self.started => {
                self.started = true;
                Some(UnitEvent::Started {
                    unit: self.unit.clone(),
                })
            }
            RunLine::Running => None,
            RunLine::Ended { code, signaled } => {
                self.ended.get_or_insert((code, signaled));
                None
            }
            RunLine::ExecFailed => {
                if self.ended.is_none() {
                    self.ended = Some((EXIT_EXEC, false));
                    self.exec_failed = true;
                }
                None
            }
        }
    }

    /// `systemd-run` ended: with this exit code, or (`signaled`) killed by this signal.
    pub fn finish(self, code: i32, signaled: bool) -> UnitEvent {
        if self.exec_failed {
            return UnitEvent::ExecFailed { unit: self.unit };
        }
        let (code, signaled) = self.ended.unwrap_or((code, signaled));
        UnitEvent::Exited {
            unit: self.unit,
            code,
            signaled,
            launch_failed: None,
        }
    }
}

/// Reads the lines a process appends to a file, a bit at a time: `poll` returns the complete
/// lines that came since the last call and keeps a half-written one for the next.
pub struct LineTail {
    file: File,
    partial: Vec<u8>,
}

impl LineTail {
    pub fn open(path: &Path) -> std::io::Result<Self> {
        Ok(LineTail {
            file: File::open(path)?,
            partial: Vec::new(),
        })
    }

    pub fn poll(&mut self) -> Vec<String> {
        let mut chunk = [0u8; 4096];
        loop {
            match self.file.read(&mut chunk) {
                Ok(0) | Err(_) => break,
                Ok(n) => self.partial.extend_from_slice(&chunk[..n]),
            }
        }
        let mut lines = Vec::new();
        while let Some(end) = self.partial.iter().position(|&b| b == b'\n') {
            let line: Vec<u8> = self.partial.drain(..=end).collect();
            lines.push(String::from_utf8_lossy(&line[..end]).into_owned());
        }
        lines
    }
}

/// The application id of a unit this service named (`unit_name`), given the user whose manager
/// runs it. The user is known from the manager that was asked, so the split is never a guess (a
/// profile id and the first element of an app id may both contain `-`).
pub fn unit_app_id(user: &str, unit: &str) -> Option<String> {
    let app = unit
        .strip_prefix("ruya-app-")?
        .strip_prefix(user)?
        .strip_prefix('-')?
        .strip_suffix(".service")?;
    valid_session_app_id(app).then(|| app.to_owned())
}

/// The profile users out of `loginctl list-users --no-legend` (`UID USER LINGER STATE` per
/// line): the names `ruya-<id>`. `ruya-shell` is a name of that shape too; whether it is a
/// profile is for the directory to say, not for this parser.
pub fn parse_profile_users(output: &str) -> Vec<String> {
    output
        .lines()
        .filter_map(|line| line.split_whitespace().nth(1))
        .filter(|name| profile_of_user(name).is_some())
        .map(str::to_owned)
        .collect()
}

/// What `systemctl show` says about one unit (the properties `SHOW_PROPERTIES` asks for).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ShowUnit {
    pub id: String,
    pub load_state: String,
    pub active_state: String,
    /// When the unit's start began (`STARTED_TIMESTAMP`), in unix seconds (`--timestamp=unix`
    /// prints `@<seconds>`), 0 if none.
    pub entered: i64,
    /// `ExecMainStatus`: the exit status, or the signal number when `exec_main_code` is 2 or 3.
    pub exec_main_status: i32,
    /// `ExecMainCode`: 1 exited, 2 killed, 3 dumped (the `CLD_*` codes), 0 not ended yet.
    pub exec_main_code: i32,
    /// `CPUUsageNSec`: CPU time used so far, in nanoseconds; `None` for `[not set]` (accounting
    /// off) or a unit that was not asked.
    pub cpu_nsec: Option<u64>,
    /// `FreezerState`: "running", "freezing", "frozen", "thawing" ("" when not asked), T-457.
    pub freezer_state: String,
    /// `StatusText` of a service: a launch unit's is `instance=<id>` once app-run said READY
    /// (`app_run::parse_status`, RUY-1495); "" when not set, not asked, or not a service.
    pub status_text: String,
    /// `Description`: a launch unit's is `ruya-item <item>` (`unit_description`, read back by
    /// `adopted_item`, ADR-048 A15 amendment k.5); "" when not asked.
    pub description: String,
}

impl ShowUnit {
    /// Is it still a unit with a running (or starting, or stopping) program?
    pub fn alive(&self) -> bool {
        self.load_state != "not-found"
            && !matches!(self.active_state.as_str(), "inactive" | "failed" | "")
    }
}

/// The unit property that says when a unit's start began: `InactiveExitTimestamp`, not
/// `ActiveEnterTimestamp`. A launch unit is `Type=notify` (RUY-1481): it is active only once
/// app-run said READY, so the scopes a run counts (`scope.rs`, "made after the unit started")
/// are compared with the start. A scope is active as it starts, so for a scope both are the
/// same. The attach itself is by the instance id (`StatusText`, RUY-1495).
pub const STARTED_TIMESTAMP: &str = "InactiveExitTimestamp";

/// The `-p` arguments of the `systemctl show` call that `parse_show` reads.
pub const SHOW_PROPERTIES: [&str; 10] = [
    "Id",
    "LoadState",
    "ActiveState",
    STARTED_TIMESTAMP,
    "ExecMainStatus",
    "ExecMainCode",
    "CPUUsageNSec",
    "FreezerState",
    "StatusText",
    "Description",
];

/// The units of a `systemctl show` output: `Key=Value` lines, a blank line between units.
pub fn parse_show(output: &str) -> Vec<ShowUnit> {
    let mut units = Vec::new();
    let mut cur = ShowUnit::default();
    let mut any = false;
    for line in output.lines().chain(std::iter::once("")) {
        let line = line.trim_end();
        if line.is_empty() {
            if any && !cur.id.is_empty() {
                units.push(std::mem::take(&mut cur));
            }
            cur = ShowUnit::default();
            any = false;
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        any = true;
        match key {
            "Id" => cur.id = value.to_owned(),
            "LoadState" => cur.load_state = value.to_owned(),
            "ActiveState" => cur.active_state = value.to_owned(),
            STARTED_TIMESTAMP => {
                cur.entered = value
                    .strip_prefix('@')
                    .and_then(|n| n.trim().parse().ok())
                    .unwrap_or(0);
            }
            "ExecMainStatus" => cur.exec_main_status = value.trim().parse().unwrap_or(0),
            "ExecMainCode" => cur.exec_main_code = value.trim().parse().unwrap_or(0),
            // "[not set]" (accounting off) and "18446744073709551615" (systemd's "unknown") are
            // no reading.
            "CPUUsageNSec" => {
                cur.cpu_nsec = value.trim().parse().ok().filter(|n| *n != u64::MAX);
            }
            "FreezerState" => cur.freezer_state = value.trim().to_owned(),
            // Split at the first `=` only: `StatusText=instance=4242` is `instance=4242`.
            "StatusText" => cur.status_text = value.to_owned(),
            "Description" => cur.description = value.to_owned(),
            _ => {}
        }
    }
    units
}

/// What the manager says changed about a unit (a `PropertiesChanged`): only the properties that
/// were in the signal.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct UnitChange {
    pub active_state: Option<String>,
    pub exec_main_status: Option<i32>,
    pub exec_main_code: Option<i32>,
    /// `STARTED_TIMESTAMP` in unix seconds (0: never started), for a scope's attach (RUY-1250).
    pub entered: Option<i64>,
    /// `FreezerState`, for the frozen flag of a child a probe starts (RUY-1250).
    pub freezer_state: Option<String>,
    /// `StatusText` (the Service interface's change): app-run's `instance=<id>` comes in the
    /// change of its READY, after the unit was read at its `UnitNew` (RUY-1495).
    pub status_text: Option<String>,
}

/// Follows a unit this service did not start (it has no `systemd-run --wait` to tell its end):
/// fed with what the manager says about it (`apply` for a change signal, `observe` for a full
/// `show`), it reports the end once. The exit status is the last one seen while the unit was
/// alive or on its way out: the manager forgets a `--collect`ed unit the moment it ends, so only
/// the change signals that come before `UnitRemoved` carry the real status.
pub struct UnitWatch {
    unit: String,
    status: i32,
    main_code: i32,
}

impl UnitWatch {
    pub fn new(unit: &str) -> Self {
        UnitWatch {
            unit: unit.to_owned(),
            status: 0,
            main_code: 0,
        }
    }

    /// A full look at the unit.
    pub fn observe(&mut self, show: &ShowUnit) -> Option<UnitEvent> {
        if !show.alive() {
            // A dead (or never loaded) unit says nothing about how its program ended.
            return self.apply(&UnitChange {
                active_state: Some("inactive".to_owned()),
                ..UnitChange::default()
            });
        }
        self.apply(&UnitChange {
            active_state: Some(show.active_state.clone()),
            exec_main_status: Some(show.exec_main_status),
            exec_main_code: Some(show.exec_main_code),
            ..UnitChange::default()
        })
    }

    /// A change of some properties. `Some` once the unit is no longer active.
    pub fn apply(&mut self, change: &UnitChange) -> Option<UnitEvent> {
        // `ExecMainCode` 0 means "the program has not ended": its status says nothing yet.
        if change.exec_main_code != Some(0) {
            if let Some(status) = change.exec_main_status {
                self.status = status;
            }
        }
        if let Some(code) = change.exec_main_code.filter(|c| *c != 0) {
            self.main_code = code;
        }
        match change.active_state.as_deref() {
            Some("inactive" | "failed") => Some(self.ended()),
            _ => None,
        }
    }

    /// The exit as far as it is known. The signal number counts when the main process was
    /// killed (`ExecMainCode` 2 or 3).
    pub fn ended(&self) -> UnitEvent {
        UnitEvent::Exited {
            unit: self.unit.clone(),
            code: self.status,
            signaled: matches!(self.main_code, 2 | 3),
            launch_failed: None,
        }
    }
}

/// For tests and `--session`. Records the calls; with an event channel it behaves like a quick
/// OS: `start` is followed by `Started`, `stop` by a normal exit, `kill` by a signal exit.
#[derive(Default)]
pub struct FakeSpawner {
    state: Arc<Mutex<FakeState>>,
    events: Option<Sender<UnitEvent>>,
}

#[derive(Default)]
struct FakeState {
    installed: HashSet<String>,
    fail_start: bool,
    fail_sound: bool,
    fail_freeze: bool,
    fail_thaw: bool,
    fail_kill: bool,
    /// The units whose kill starts, and then does not end them.
    unkillable: HashSet<String>,
    /// The kills that never say how they went.
    silent_kills: Vec<Sender<Result<(), String>>>,
    hang_kills: bool,
    fail_forward: bool,
    calls: Vec<String>,
    /// Who asked for each `stop`, in order.
    stops_by: Vec<StopBy>,
    /// `app_audio` requests, as "user frozen=a,b running=a,b,c" (T-466).
    audio: Vec<String>,
    /// `swap_active` answers this.
    swap: bool,
    running: Vec<RunningUnit>,
    /// The next `adopt_running` calls that fail (list nothing, report an incomplete adoption).
    adopt_failures: u32,
    /// Did the last `adopt_running` fail?
    adopt_failed: bool,
    /// Units whose end came before the listing was merged: `tracks` says no (RUY-621).
    ended: HashSet<String>,
    /// Holds every listing of `adopt_lister` until released (RUY-621).
    adopt_gate: Option<Arc<AdoptGate>>,
    last_env: Vec<(String, String)>,
    last_launch_args: Vec<String>,
    last_item: String,
    /// pid -> cgroup file (`process_cgroup`, T-459).
    processes: HashMap<u32, String>,
    /// uid -> user name (`user_name`).
    users: HashMap<u32, String>,
    /// (user, scope) -> child instance (`child_of_scope`, RUY-1052).
    child_scopes: HashMap<(String, String), String>,
    /// Apps whose table says `freeze = never` (`may_freeze`).
    never_freeze: HashSet<String>,
    /// unit -> its own scopes (`scope_lister`, RUY-1099).
    own_scopes: HashMap<String, Vec<String>>,
    /// How long a `scope_lister` listing takes (a slow manager).
    scope_delay: Duration,
}

/// A listing that blocks, to show that nothing else waits for it: the listing says it is inside
/// (`wait_entered`) and goes on when `release` is called.
#[derive(Default)]
pub struct AdoptGate {
    state: Mutex<(bool, bool)>,
    changed: std::sync::Condvar,
}

impl AdoptGate {
    fn pass(&self) {
        let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        s.0 = true;
        self.changed.notify_all();
        while !s.1 {
            s = self.changed.wait(s).unwrap_or_else(|e| e.into_inner());
        }
    }

    pub fn wait_entered(&self) {
        let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        while !s.0 {
            s = self.changed.wait(s).unwrap_or_else(|e| e.into_inner());
        }
    }

    pub fn release(&self) {
        self.state.lock().unwrap_or_else(|e| e.into_inner()).1 = true;
        self.changed.notify_all();
    }
}

impl FakeSpawner {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn with_events(mut self, events: Sender<UnitEvent>) -> Self {
        self.events = Some(events);
        self
    }

    pub fn with_app(self, app_id: &str) -> Self {
        self.lock().installed.insert(app_id.to_owned());
        self
    }

    /// The first `times` calls of `adopt_running` fail, as when the system is still starting
    /// (RUY-23).
    pub fn with_adopt_failures(self, times: u32) -> Self {
        self.lock().adopt_failures = times;
        self
    }

    /// The unit ended after it was listed and before the listing was merged (RUY-621).
    pub fn with_ended_unit(self, unit: &str) -> Self {
        self.lock().ended.insert(unit.to_owned());
        self
    }

    /// Every listing of `adopt_lister` blocks on this gate until it is released (RUY-621).
    pub fn with_adopt_gate(self, gate: Arc<AdoptGate>) -> Self {
        self.lock().adopt_gate = Some(gate);
        self
    }

    /// A unit that runs already when the service starts (`adopt_running`).
    pub fn with_running(self, user: &str, app_id: &str, started: i64) -> Self {
        self.lock().running.push(RunningUnit {
            unit: unit_name(user, app_id),
            user: user.to_owned(),
            app_id: app_id.to_owned(),
            started,
            frozen: false,
            item: flatpak_item(app_id),
        });
        self
    }

    /// Like `with_running`, with the item its unit's `Description` gave back (`adopted_item`).
    pub fn with_running_item(self, user: &str, app_id: &str, item: &str) -> Self {
        self.lock().running.push(RunningUnit {
            unit: unit_name(user, app_id),
            user: user.to_owned(),
            app_id: app_id.to_owned(),
            started: 0,
            frozen: false,
            item: item.to_owned(),
        });
        self
    }

    /// Like `with_running`, but the unit was left frozen (T-457).
    pub fn with_frozen_running(self, user: &str, app_id: &str, started: i64) -> Self {
        self.lock().running.push(RunningUnit {
            unit: unit_name(user, app_id),
            user: user.to_owned(),
            app_id: app_id.to_owned(),
            started,
            frozen: true,
            item: flatpak_item(app_id),
        });
        self
    }

    /// A process whose `/proc/<pid>/cgroup` reads `cgroup` (T-459).
    pub fn with_process(self, pid: u32, cgroup: &str) -> Self {
        self.lock().processes.insert(pid, cgroup.to_owned());
        self
    }

    /// A Unix user `name` with this uid.
    pub fn with_user(self, uid: u32, name: &str) -> Self {
        self.lock().users.insert(uid, name.to_owned());
        self
    }

    /// `scope` in `user`'s manager is one of `child`'s (`child_of_scope`, RUY-1052).
    pub fn with_child_scope(self, user: &str, scope: &str, child: &str) -> Self {
        self.lock()
            .child_scopes
            .insert((user.to_owned(), scope.to_owned()), child.to_owned());
        self
    }

    /// The app table says `freeze = never` for `app_id` (`may_freeze`, ADR-042).
    pub fn with_freeze_never(self, app_id: &str) -> Self {
        self.lock().never_freeze.insert(app_id.to_owned());
        self
    }

    /// Each `scope_lister` listing takes `delay` (RUY-1099: a manager slow to answer).
    pub fn with_scope_delay(self, delay: Duration) -> Self {
        self.lock().scope_delay = delay;
        self
    }

    /// `unit`'s own active scopes are `scopes` (`scope_lister`, RUY-1099).
    pub fn with_scopes(self, unit: &str, scopes: &[&str]) -> Self {
        self.lock().own_scopes.insert(
            unit.to_owned(),
            scopes.iter().map(|s| (*s).to_owned()).collect(),
        );
        self
    }

    pub fn failing_start(self) -> Self {
        self.lock().fail_start = true;
        self
    }

    /// `start_sound` fails (the profile's sound server cannot start).
    pub fn failing_sound(self) -> Self {
        self.lock().fail_sound = true;
        self
    }

    /// `freeze` fails (and the thaw that undoes it works), T-457.
    pub fn failing_freeze(self) -> Self {
        self.lock().fail_freeze = true;
        self
    }

    /// `thaw` fails (a manager that does not answer, ADR-052).
    pub fn failing_thaw(self) -> Self {
        self.lock().fail_thaw = true;
        self
    }

    /// `kill` fails (RUY-736).
    pub fn failing_kill(self) -> Self {
        self.lock().fail_kill = true;
        self
    }

    /// The kill of `unit` starts, but does not end it: neither the manager nor PID 1 does (RUY-2311).
    pub fn failing_kill_later(self, unit: &str) -> Self {
        self.lock().unkillable.insert(unit.to_owned());
        self
    }

    /// `kill` starts and never says how it went.
    pub fn hanging_kill(self) -> Self {
        self.lock().hang_kills = true;
        self
    }

    /// `forward_steam_url` fails (the forwarder cannot start), RUY-1067.
    pub fn failing_forward(self) -> Self {
        self.lock().fail_forward = true;
        self
    }

    /// Swap is active (T-466).
    pub fn with_swap(self) -> Self {
        self.lock().swap = true;
        self
    }

    /// The same fake (its calls and its state), without the events: for a test that looks at the
    /// calls from inside a call (a clock, T-466).
    pub fn observer(&self) -> FakeSpawner {
        FakeSpawner {
            state: Arc::clone(&self.state),
            events: None,
        }
    }

    /// "sound user", "start user app", "stop unit", "kill unit", "freeze unit", "thaw unit",
    /// "reclaim unit", "cancel-reclaim unit", "forward user appid", in order.
    pub fn calls(&self) -> Vec<String> {
        self.lock().calls.clone()
    }

    /// Who asked for each `stop` of `calls`, in order.
    pub fn stops_by(&self) -> Vec<StopBy> {
        self.lock().stops_by.clone()
    }

    /// The `app_audio` requests, in order: "user frozen=a,b running=a,b,c" (T-466).
    pub fn audio_calls(&self) -> Vec<String> {
        self.lock().audio.clone()
    }

    /// The environment the last `start` was given.
    pub fn last_env(&self) -> Vec<(String, String)> {
        self.lock().last_env.clone()
    }

    /// The launch arguments the last `start` was given.
    pub fn last_launch_args(&self) -> Vec<String> {
        self.lock().last_launch_args.clone()
    }

    /// The item the last `start` was given.
    pub fn last_item(&self) -> String {
        self.lock().last_item.clone()
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, FakeState> {
        // A poisoned lock only means another thread panicked; the data is still usable.
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn emit(&self, event: UnitEvent) {
        if let Some(tx) = &self.events {
            let _ = tx.try_send(event);
        }
    }
}

/// One listing of the fake: the failures are used up one per call.
fn fake_listing(state: &Mutex<FakeState>) -> Listing {
    let mut state = state.lock().unwrap_or_else(|e| e.into_inner());
    state.calls.push("adopt".to_owned());
    if state.adopt_failures > 0 {
        state.adopt_failures -= 1;
        state.adopt_failed = true;
        return Listing::default();
    }
    state.adopt_failed = false;
    Listing {
        found: state.running.clone(),
        complete: true,
    }
}

impl Spawner for FakeSpawner {
    fn is_installed(&self, app_id: &str) -> bool {
        self.lock().installed.contains(app_id)
    }

    fn start_sound(&self, user: &str) -> Result<(), String> {
        let mut state = self.lock();
        state.calls.push(format!("sound {user}"));
        if state.fail_sound {
            return Err("fake sound failure".to_owned());
        }
        Ok(())
    }

    fn start(
        &self,
        user: &str,
        app_id: &str,
        item: &str,
        env: &[(String, String)],
        launch_args: &[String],
    ) -> Result<String, String> {
        let mut state = self.lock();
        state.calls.push(format!("start {user} {app_id}"));
        state.last_item = item.to_owned();
        state.last_env = env.to_vec();
        state.last_launch_args = launch_args.to_vec();
        if state.fail_start {
            return Err("fake start failure".to_owned());
        }
        drop(state);
        let unit = unit_name(user, app_id);
        self.emit(UnitEvent::Started { unit: unit.clone() });
        Ok(unit)
    }

    fn stop(&self, unit: &str, by: StopBy) -> Result<(), String> {
        let mut state = self.lock();
        state.calls.push(format!("stop {unit}"));
        state.stops_by.push(by);
        drop(state);
        self.emit(UnitEvent::Exited {
            unit: unit.to_owned(),
            code: 0,
            signaled: false,
            launch_failed: None,
        });
        Ok(())
    }

    fn kill(&self, unit: &str) -> Result<KillOutcome, String> {
        let mut state = self.lock();
        state.calls.push(format!("kill {unit}"));
        if state.fail_kill {
            return Err("fake kill failure".to_owned());
        }
        let (went, outcome) = async_channel::bounded(1);
        if state.hang_kills {
            state.silent_kills.push(went);
            return Ok(outcome);
        }
        if state.unkillable.contains(unit) {
            let _ = went.try_send(Err("fake: it still lives".to_owned()));
            return Ok(outcome);
        }
        drop(state);
        let _ = went.try_send(Ok(()));
        self.emit(UnitEvent::Exited {
            unit: unit.to_owned(),
            code: 9,
            signaled: true,
            launch_failed: None,
        });
        Ok(outcome)
    }

    /// As the real one ends it: stopped, its end `ExecFailed`.
    fn refuse(&self, unit: &str) {
        self.lock().calls.push(format!("refuse {unit}"));
        self.emit(UnitEvent::ExecFailed {
            unit: unit.to_owned(),
        });
    }

    fn adopt_running(&self) -> Vec<RunningUnit> {
        fake_listing(&self.state).found
    }

    fn tracks(&self, unit: &str) -> bool {
        !self.lock().ended.contains(unit)
    }

    fn adopt_lister(&self) -> AdoptLister {
        let state = Arc::clone(&self.state);
        let gate = self.lock().adopt_gate.clone();
        Box::new(move || {
            if let Some(gate) = gate {
                gate.pass();
            }
            fake_listing(&state)
        })
    }

    fn adoption_complete(&self) -> bool {
        !self.lock().adopt_failed
    }

    fn freeze(&self, unit: &str) -> Result<(), String> {
        let mut state = self.lock();
        state.calls.push(format!("freeze {unit}"));
        if state.fail_freeze {
            return Err("fake freeze failure".to_owned());
        }
        Ok(())
    }

    fn thaw(&self, unit: &str) -> Result<(), String> {
        let mut state = self.lock();
        state.calls.push(format!("thaw {unit}"));
        if state.fail_thaw {
            return Err("fake thaw failure".to_owned());
        }
        Ok(())
    }

    fn process_cgroup(&self, pid: u32) -> Option<String> {
        self.lock().processes.get(&pid).cloned()
    }

    fn user_name(&self, uid: u32) -> Option<String> {
        self.lock().users.get(&uid).cloned()
    }

    fn app_audio(&self, user: &str, frozen: &[String], running: &[String]) {
        self.lock().audio.push(format!(
            "{user} frozen={} running={}",
            frozen.join(","),
            running.join(",")
        ));
    }

    fn swap_active(&self) -> bool {
        self.lock().swap
    }

    fn reclaim(&self, unit: &str) -> Result<(), String> {
        self.lock().calls.push(format!("reclaim {unit}"));
        Ok(())
    }

    fn cancel_reclaim(&self, unit: &str) {
        self.lock().calls.push(format!("cancel-reclaim {unit}"));
    }

    fn child_of_scope(&self, user: &str, scope: &str) -> Option<String> {
        self.lock()
            .child_scopes
            .get(&(user.to_owned(), scope.to_owned()))
            .cloned()
    }

    fn may_freeze(&self, app_id: &str) -> bool {
        !self.lock().never_freeze.contains(app_id)
    }

    fn scope_lister(&self, unit: &str) -> ScopeLister {
        let state = self.lock();
        let scopes = state.own_scopes.get(unit).cloned().unwrap_or_default();
        let delay = state.scope_delay;
        Box::new(move || {
            std::thread::sleep(delay);
            scopes
        })
    }

    /// The scopes `with_scopes` gave the unit, once.
    fn ended_scopes(&self, unit: &str) -> Vec<String> {
        self.lock().own_scopes.remove(unit).unwrap_or_default()
    }

    fn forward_steam_url(&self, user: &str, appid: &str) -> Result<(), String> {
        let mut state = self.lock();
        state.calls.push(format!("forward {user} {appid}"));
        if state.fail_forward {
            return Err("fake forward failure".to_owned());
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_cgroup_file_names_the_user_manager_and_the_units_deepest_first() {
        use ruya_flatpak::scope::{parse_cgroup, ProcessPlace};
        let flatpak = "0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-flatpak-io.github.x.Game-12345.scope\n";
        assert_eq!(
            parse_cgroup(flatpak),
            Some(ProcessPlace {
                uid: 1000,
                units: vec![
                    "app-flatpak-io.github.x.Game-12345.scope".to_owned(),
                    "app.slice".to_owned()
                ],
            })
        );
        // A hybrid hierarchy has other lines first; only the v2 line counts.
        let hybrid = "12:pids:/user.slice\n0::/user.slice/user-1001.slice/user@1001.service/app.slice/ruya-app-ruya-p2-org.x.App.service";
        assert_eq!(parse_cgroup(hybrid).map(|p| p.uid), Some(1001));
        // Outside every user manager, or not a cgroup file at all.
        assert_eq!(
            parse_cgroup("0::/system.slice/ruya-session.service\n"),
            None
        );
        assert_eq!(
            parse_cgroup("0::/user.slice/user-1000.slice/user@.service/x.scope"),
            None
        );
        assert_eq!(parse_cgroup("garbage"), None);
        assert_eq!(parse_cgroup(""), None);
    }

    #[test]
    fn the_version_comes_from_the_first_release_of_the_appstream_file() {
        let root = std::env::temp_dir().join(format!("ruya-ver-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let dir = root.join("app/org.ruyaos.Racer/current/active/files/share/metainfo");
        std::fs::create_dir_all(&dir).unwrap_or_else(|e| panic!("{e}"));
        let file = dir.join("org.ruyaos.Racer.metainfo.xml");
        std::fs::write(
            &file,
            "<component><releases><release version=\"1.4.2\" date=\"2026-01-01\"/><release version=\"1.0\"/></releases></component>",
        )
        .unwrap_or_else(|e| panic!("{e}"));
        assert_eq!(flatpak_app_version(&root, "org.ruyaos.Racer"), "1.4.2");
        std::fs::write(&file, "<component/>").unwrap_or_else(|e| panic!("{e}"));
        assert_eq!(flatpak_app_version(&root, "org.ruyaos.Racer"), "");
        assert_eq!(flatpak_app_version(&root, "org.ruyaos.Other"), "");
        assert_eq!(flatpak_app_version(&root, "../x"), "");
        let _ = std::fs::remove_dir_all(&root);
    }

    use super::*;
    use ruya_flatpak::MAX_SESSION_APP_ID;
    use ruya_ids::rom_item;

    fn env() -> Vec<(String, String)> {
        vec![("WAYLAND_DISPLAY".to_owned(), "wayland-0".to_owned())]
    }

    #[test]
    fn app_id_grammar() {
        for ok in [
            "org.ruyaos.Racer",
            "org.mozilla.firefox",
            "com.valvesoftware.Steam",
            "a.b.c_d-e",
        ] {
            assert!(valid_session_app_id(ok), "{ok}");
        }
        for bad in [
            "",
            "Racer",
            "org.Racer",
            "org..Racer",
            ".org.ruyaos.Racer",
            "org.ruyaos.Racer.",
            "org.ruyaos.Rac er",
            "org.ruyaos.Racer;rm",
            "org.ruyaos.\"Racer\"",
            "org.ruyaos.Racer\n",
            "org.1x.Racer",
            "--help",
            "org.ruyaos.Racer --root",
        ] {
            assert!(!valid_session_app_id(bad), "{bad:?}");
        }
        assert!(!valid_session_app_id(&format!(
            "org.a.{}",
            "x".repeat(MAX_SESSION_APP_ID)
        )));
    }

    #[test]
    fn launch_command_exact_arguments() {
        let args = launch_command("ruya-p1", "org.ruyaos.Racer", &env()).expect("valid");
        assert_eq!(
            args,
            [
                "systemd-run",
                "--user",
                "--wait",
                "--collect",
                "--property=Type=notify",
                "--property=NotifyAccess=main",
                "--property=TimeoutStartSec=90",
                "--property=KillMode=control-group",
                "--machine=ruya-p1@.host",
                "--unit=ruya-app-ruya-p1-org.ruyaos.Racer.service",
                "--description=ruya-item flatpak:org.ruyaos.Racer",
                "--setenv=WAYLAND_DISPLAY=wayland-0",
                "--",
                "/usr/bin/ruya-session",
                "app-run",
                "org.ruyaos.Racer",
            ]
        );
    }

    #[test]
    fn every_flatpak_run_gets_the_empty_user_dir_and_no_notify_socket() {
        // ADR-048 A15 amendment c: every `flatpak run` this service starts, whatever the caller's
        // environment says. A launch's run is app-run's child (RUY-1481): its environment has the
        // user dir and no NOTIFY_SOCKET, and a caller's NOTIFY_SOCKET or FLATPAK_USER_DIR never
        // reaches the unit, whose NOTIFY_SOCKET is its manager's (no UnsetEnvironment of it: app-run
        // would have nothing to say READY to).
        let user_dir = (
            "FLATPAK_USER_DIR".to_owned(),
            Some("/usr/share/ruyaos/flatpak/no-user".to_owned()),
        );
        let no_notify = ("NOTIFY_SOCKET".to_owned(), None);
        let mut hostile = env();
        hostile.push(("NOTIFY_SOCKET".to_owned(), "/run/x/notify".to_owned()));
        hostile.push(("FLATPAK_USER_DIR".to_owned(), "/home/x".to_owned()));
        let hostile_changes: Vec<EnvChange> = hostile
            .iter()
            .map(|(k, v)| (k.clone(), Some(v.clone())))
            .collect();
        for app in [
            "org.ruyaos.Racer",
            "com.valvesoftware.Steam",
            "play.com.example.hop",
        ] {
            for mode in [DisplayMode::Wayland, DisplayMode::X11] {
                for base in [env(), hostile.clone()] {
                    let unit =
                        launch_command_in("ruya-p1", app, &flatpak_item(app), &base, mode, &[])
                            .expect("valid");
                    assert!(
                        !unit
                            .iter()
                            .any(|a| a.contains("NOTIFY_SOCKET") || a.contains("FLATPAK_USER_DIR")),
                        "{unit:?}"
                    );
                    assert!(!unit.iter().any(|a| a == "flatpak"), "{unit:?}");
                }
            }
            // The run app-run starts, with no display changes (Wayland) or hostile ones.
            for display_env in [Vec::new(), hostile_changes.clone()] {
                let run = crate::app_run::flatpak_command(app, &[], &display_env).expect("valid");
                assert_eq!(run.argv[0], "flatpak", "{run:?}");
                assert_eq!(
                    run.env.iter().filter(|e| e.0 == "FLATPAK_USER_DIR").count(),
                    1,
                    "{run:?}"
                );
                assert!(run.env.contains(&user_dir), "{run:?}");
                assert!(run.env.contains(&no_notify), "{run:?}");
                assert!(
                    !run.env
                        .iter()
                        .any(|(k, v)| k == "NOTIFY_SOCKET" && v.is_some()),
                    "{run:?}"
                );
            }
        }
        // The Steam URL forwarder is no launch: its unit runs `flatpak run` itself, with the env.
        let forwarder = steam_url_command("ruya-p1", "7670").expect("forwarder");
        assert!(forwarder.iter().any(|a| a == "flatpak"), "{forwarder:?}");
        assert_eq!(
            forwarder
                .iter()
                .filter(|a| *a == "--setenv=FLATPAK_USER_DIR=/usr/share/ruyaos/flatpak/no-user")
                .count(),
            1
        );
        assert!(forwarder.contains(&"--property=UnsetEnvironment=NOTIFY_SOCKET".to_owned()));
    }

    #[test]
    fn a_run_names_the_installation_its_app_comes_from() {
        // ADR-048 A15.6: `--installation=ruyaos` exactly for the ids under the image's namespace,
        // `--system` for every other id, and never both options.
        for (app, option) in [
            ("org.ruyaos.Racer", "--installation=ruyaos"),
            ("org.ruyaos.RomManager", "--installation=ruyaos"),
            ("com.valvesoftware.Steam", "--system"),
            ("play.com.example.hop", "--system"),
            ("test.ruyaos.fixture.Racer", "--system"),
        ] {
            let args = crate::app_run::flatpak_command(app, &[], &[])
                .expect("valid")
                .argv;
            let run = args.iter().position(|a| a == "run").expect("flatpak run");
            assert_eq!(args[run + 1], installation_for(app).option(), "{app}");
            assert_eq!(args[run + 1], option, "{app}");
            assert_eq!(
                args.iter()
                    .filter(|a| *a == "--system" || a.starts_with("--installation"))
                    .count(),
                1,
                "{app}: {args:?}"
            );
        }
    }

    #[test]
    fn the_app_unit_carries_no_limit_of_its_own_in_either_display_mode() {
        // RUY-1376: the game lives in Flatpak's own scope, not in this service, so a cap on the
        // service holds nothing. The limits are the image's `app.slice` drop-in (tests/units.rs).
        for mode in [DisplayMode::Wayland, DisplayMode::X11] {
            let args = launch_command_in(
                "ruya-p1",
                "org.ruyaos.Racer",
                &flatpak_item("org.ruyaos.Racer"),
                &env(),
                mode,
                &[],
            )
            .expect("valid");
            assert!(
                !args
                    .iter()
                    .any(|a| a.contains("MemoryMax") || a.contains("TasksMax")),
                "{mode:?}: {args:?}"
            );
        }
    }

    #[test]
    fn an_x11_launch_runs_the_helper_and_cleans_up_after_it() {
        let app = "io.github.divVerent.aaaaxy";
        let args = launch_command_in(
            "ruya-p1",
            app,
            &flatpak_item(app),
            &env(),
            DisplayMode::X11,
            &[],
        )
        .expect("valid");
        assert_eq!(
            args,
            [
                "systemd-run",
                "--user",
                "--wait",
                "--collect",
                "--property=Type=notify",
                "--property=NotifyAccess=main",
                "--property=TimeoutStartSec=90",
                "--property=KillMode=control-group",
                "--machine=ruya-p1@.host",
                "--unit=ruya-app-ruya-p1-io.github.divVerent.aaaaxy.service",
                "--description=ruya-item flatpak:io.github.divVerent.aaaaxy",
                "--setenv=WAYLAND_DISPLAY=wayland-0",
                "--",
                "/usr/bin/ruya-session",
                "app-run",
                "--x11",
                "io.github.divVerent.aaaaxy",
            ]
        );
        // No PrivateTmp: Flatpak binds the host's /tmp/.X11-unix/X<n> into the sandbox.
        assert!(!args.iter().any(|a| a.contains("PrivateTmp")));
        assert_eq!(
            launch_command_in(
                "ruya-p1",
                app,
                &flatpak_item(app),
                &env(),
                DisplayMode::Wayland,
                &[]
            ),
            launch_command("ruya-p1", app, &env())
        );
        assert!(launch_command_in(
            "ruya-p1",
            "../x",
            &flatpak_item("../x"),
            &env(),
            DisplayMode::X11,
            &[]
        )
        .is_err());
    }

    #[test]
    fn systemd_starts_nothing_in_a_run_at_its_end() {
        // RUY-2311: a process systemd starts in a frozen cgroup never gets to its exec, and the
        // user's manager waits for it. Only the main process and what runs before it are allowed.
        for app in ["io.github.divVerent.aaaaxy", "com.valvesoftware.Steam"] {
            for mode in [DisplayMode::X11, DisplayMode::Wayland] {
                let args = launch_command_in("ruya-p1", app, &flatpak_item(app), &env(), mode, &[])
                    .expect("valid");
                let exec: Vec<&str> = args
                    .iter()
                    .filter_map(|a| a.strip_prefix("--property=Exec"))
                    .filter_map(|a| a.split_once('=').map(|(key, _)| key))
                    .collect();
                assert!(
                    exec.iter().all(|key| *key == "StartPre"),
                    "{app} {mode:?}: {exec:?}"
                );
                assert!(!args.iter().any(|a| a.contains("x11-cleanup")));
            }
        }
    }

    #[test]
    fn the_x11_cleanup_runs_as_the_profile_user_in_its_own_unit() {
        use super::x11_cleanup_command;
        let app = "io.github.divVerent.aaaaxy";
        assert_eq!(
            x11_cleanup_command("ruya-p1", app).expect("cleanup"),
            [
                "systemd-run",
                "--machine=ruya-p1@.host",
                "--user",
                "--wait",
                "--quiet",
                "--collect",
                "--no-ask-password",
                "--property=RuntimeMaxSec=3",
                "--",
                "/usr/bin/ruya-session",
                "x11-cleanup",
                app,
            ]
        );
        assert!(x11_cleanup_command("root", app).is_err());
        assert!(x11_cleanup_command("ruya-p1", "../x").is_err());
    }

    #[test]
    fn launch_arguments_follow_the_app_id_in_both_modes() {
        let steam = "com.valvesoftware.Steam";
        let gamepadui = vec!["-gamepadui".to_owned()];
        let x11 = launch_command_in(
            "ruya-p1",
            steam,
            &flatpak_item(steam),
            &env(),
            DisplayMode::X11,
            &gamepadui,
        )
        .expect("valid");
        assert_eq!(
            x11[x11.len() - 5..],
            [
                "/usr/bin/ruya-session",
                "app-run",
                "--x11",
                steam,
                "-gamepadui"
            ]
        );
        let wayland = launch_command_in(
            "ruya-p1",
            steam,
            &flatpak_item(steam),
            &env(),
            DisplayMode::Wayland,
            &gamepadui,
        )
        .expect("valid");
        assert_eq!(
            wayland[wayland.len() - 5..],
            [
                "--",
                "/usr/bin/ruya-session",
                "app-run",
                steam,
                "-gamepadui"
            ]
        );
        // app-run hands them on to `flatpak run`, after the app id.
        assert_eq!(
            crate::app_run::flatpak_command(steam, &gamepadui, &[])
                .expect("valid")
                .argv[5..],
            [steam, "-gamepadui"]
        );
        for bad in ["", "-a b", "--x;rm", "$(x)", "a\nb", &"x".repeat(65)] {
            assert!(
                launch_command_in(
                    "ruya-p1",
                    steam,
                    &flatpak_item(steam),
                    &env(),
                    DisplayMode::X11,
                    &[bad.to_owned()]
                )
                .is_err(),
                "{bad:?}"
            );
        }
    }

    #[test]
    fn only_steam_runs_the_default_tool_step_before_it_starts() {
        let step = "--property=ExecStartPre=-/usr/bin/ruya-session steam-default-tool";
        for mode in [DisplayMode::Wayland, DisplayMode::X11] {
            let steam = launch_command_in(
                "ruya-p1",
                "com.valvesoftware.Steam",
                &flatpak_item("com.valvesoftware.Steam"),
                &env(),
                mode,
                &[],
            )
            .expect("valid");
            assert!(steam.contains(&step.to_owned()), "{mode:?}");
            let other = launch_command_in(
                "ruya-p1",
                "org.other.App",
                &flatpak_item("org.other.App"),
                &env(),
                mode,
                &[],
            )
            .expect("valid");
            assert!(
                !other.iter().any(|a| a.contains("ExecStartPre")),
                "{mode:?}"
            );
        }
    }

    #[test]
    fn each_profile_user_gets_its_own_wayland_socket() {
        assert_eq!(
            wayland_display(WAYLAND_DIR, "ruya-p1").as_deref(),
            Some("/run/ruya-wayland/ruya-p1")
        );
        for bad in ["ruya-shell;x", "root", "ruya-", "ruya-../p1", "p1", ""] {
            assert_eq!(wayland_display(WAYLAND_DIR, bad), None, "{bad:?}");
        }
        let base = vec![
            ("SDL_VIDEODRIVER".to_owned(), "wayland".to_owned()),
            ("WAYLAND_DISPLAY".to_owned(), "wayland-0".to_owned()),
        ];
        let p1 = app_env(&base, Some(WAYLAND_DIR), "ruya-p1");
        assert_eq!(
            p1,
            [
                ("SDL_VIDEODRIVER".to_owned(), "wayland".to_owned()),
                (
                    "WAYLAND_DISPLAY".to_owned(),
                    "/run/ruya-wayland/ruya-p1".to_owned()
                ),
            ]
        );
        assert!(app_env(&base, Some(WAYLAND_DIR), "ruya-p2").contains(&(
            "WAYLAND_DISPLAY".to_owned(),
            "/run/ruya-wayland/ruya-p2".to_owned()
        )));
        // No socket directory (the development mode): the base is used as it is.
        assert_eq!(app_env(&base, None, "ruya-p1"), base);
        // The absolute path passes the argument check of the launch command.
        let args = launch_command("ruya-p1", "org.ruyaos.Racer", &p1).expect("valid");
        assert!(args.contains(&"--setenv=WAYLAND_DISPLAY=/run/ruya-wayland/ruya-p1".to_owned()));
    }

    #[test]
    fn an_app_gets_its_profiles_pulse_server() {
        assert_eq!(
            pulse_server(PULSE_DIR, "ruya-p1").as_deref(),
            Some("unix:/run/ruya-pulse/ruya-p1/native")
        );
        for bad in ["root", "ruya-", "ruya-p1/../p2", "p1", "ruya-P 1"] {
            assert_eq!(pulse_server(PULSE_DIR, bad), None, "{bad:?}");
        }
        let base = vec![("PULSE_SERVER".to_owned(), "unix:/tmp/other".to_owned())];
        let env = with_pulse_server(base, PULSE_DIR, "ruya-p2");
        assert_eq!(
            env,
            vec![(
                "PULSE_SERVER".to_owned(),
                "unix:/run/ruya-pulse/ruya-p2/native".to_owned()
            )]
        );
        // It passes the argument check of the launch command.
        let args = launch_command("ruya-p2", "org.ruyaos.Racer", &env).expect("valid");
        assert!(
            args.contains(&"--setenv=PULSE_SERVER=unix:/run/ruya-pulse/ruya-p2/native".to_owned())
        );
    }

    #[test]
    fn the_pulse_start_command_names_only_a_profile_users_instance() {
        let args = pulse_start_command("ruya-p1").expect("valid");
        assert_eq!(
            args.last().map(String::as_str),
            Some("ruya-pulse@ruya-p1.service")
        );
        assert!(args.contains(&"--machine=ruya-shell@.host".to_owned()));
        assert!(args.contains(&"start".to_owned()));
        for bad in ["root", "ruya-", "ruya-p1;x", "ruya-p1 x", "../ruya-p1"] {
            assert!(pulse_start_command(bad).is_err(), "{bad:?}");
        }
    }

    fn ids(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| (*s).to_owned()).collect()
    }

    #[test]
    fn park_audio_runs_ruya_devices_in_the_shells_manager_with_the_whole_state() {
        let args = park_audio_command(
            "ruya-p1",
            &ids(&["org.x.Game"]),
            &ids(&["org.x.Game", "org.y.Other"]),
        )
        .expect("valid");
        assert_eq!(args[0], "systemd-run");
        assert!(args.contains(&"--machine=ruya-shell@.host".to_owned()));
        assert!(args.contains(&"--wait".to_owned()));
        assert!(args
            .iter()
            .any(|a| a.starts_with("--property=RuntimeMaxSec=")));
        let tail = &args[args.iter().position(|a| a == "--").expect("--") + 1..];
        assert_eq!(
            tail,
            ids(&[
                DEVICES_PROGRAM,
                "--park-audio",
                "ruya-p1",
                "--frozen=org.x.Game",
                "--running=org.x.Game,org.y.Other"
            ])
        );
        let none = park_audio_command("ruya-p1", &[], &[]).expect("valid");
        assert!(none.ends_with(&ids(&["--frozen=", "--running="])));
        assert!(park_audio_command("root", &[], &[]).is_err());
        assert!(park_audio_command("ruya-p1", &ids(&["a;b"]), &[]).is_err());
        assert!(park_audio_command("ruya-p1", &[], &ids(&["--x"])).is_err());
    }

    #[test]
    fn a_reclaim_writes_each_cgroup_as_the_profile_user_and_names_only_its_cgroups() {
        let cg = "/user.slice/user-1001.slice/user@1001.service/app.slice/ruya-app-ruya-p1-org.x.Game.service";
        let scope = "/user.slice/user-1001.slice/user@1001.service/app.slice/app-flatpak-org.x.Game-42.scope";
        let args = reclaim_command(
            "ruya-p1",
            "org.x.Game",
            &[(100, cg.to_owned()), (2048, scope.to_owned())],
        )
        .expect("valid");
        assert!(args.contains(&"--machine=ruya-p1@.host".to_owned()));
        assert!(args.contains(&"--unit=ruya-reclaim-org.x.Game.service".to_owned()));
        let tail = &args[args.iter().position(|a| a == "--").expect("--") + 1..];
        assert_eq!(
            tail,
            [
                "/usr/bin/sh".to_owned(),
                "-c".to_owned(),
                RECLAIM_SCRIPT.to_owned(),
                "ruya-reclaim".to_owned(),
                "100".to_owned(),
                format!("/sys/fs/cgroup{cg}/memory.reclaim"),
                "2048".to_owned(),
                format!("/sys/fs/cgroup{scope}/memory.reclaim"),
            ]
        );
        for bad in [
            "/system.slice/ruya-session.service",
            "/user.slice/user-1001.slice/../../system.slice",
            "/user.slice/user-1001.slice/x;y",
            "user.slice/user-1001.slice/x",
        ] {
            assert!(
                reclaim_command("ruya-p1", "org.x.Game", &[(1, bad.to_owned())]).is_err(),
                "{bad:?}"
            );
        }
        assert!(reclaim_command("ruya-p1", "org.x.Game", &[]).is_err());
        assert!(reclaim_command("root", "org.x.Game", &[(1, cg.to_owned())]).is_err());
        assert!(cancel_reclaim_command("ruya-p1", "org.x.Game")
            .expect("valid")
            .ends_with(&ids(&[
                "stop",
                "--no-block",
                "ruya-reclaim-org.x.Game.service"
            ])));
    }

    #[test]
    fn half_of_the_charged_memory_is_asked_for() {
        assert_eq!(reclaim_amount(0), 0);
        assert_eq!(reclaim_amount(1_000_000_000), 500_000_000);
    }

    #[test]
    fn the_cgroups_of_the_units_are_read_from_systemctl_show() {
        let args = control_groups_command("ruya-p1", &ids(&["a.service", "app-flatpak-x-1.scope"]))
            .expect("valid");
        assert!(args.ends_with(&ids(&[
            "show",
            "-p",
            "ControlGroup",
            "--value",
            "a.service",
            "app-flatpak-x-1.scope"
        ])));
        assert!(control_groups_command("ruya-p1", &[]).is_err());
        assert!(control_groups_command("ruya-p1", &ids(&["a b"])).is_err());
        // A dash in the id is escaped in the scope's name (RUY-546): the backslash passes.
        let scopes = active_app_scopes(
            "org.x.Dash-App",
            "app-flatpak-org.x.Dash\\x2dApp-12.scope loaded active running x\n",
        );
        let mut units = ids(&["a.service"]);
        units.extend(scopes);
        let args = control_groups_command("ruya-p1", &units).expect("escaped scope name");
        assert!(args.ends_with(&ids(&[
            "a.service",
            "app-flatpak-org.x.Dash\\x2dApp-12.scope"
        ])));
        let text = "/user.slice/user-1001.slice/user@1001.service/app.slice/a.service\n\n\
                    /user.slice/user-1001.slice/user@1001.service/app.slice/b.scope\n\n\n\
                    /user.slice/user-1001.slice/user@1001.service/app.slice/a.service\n";
        assert_eq!(parse_control_groups(text).len(), 2);
        // A unit that is gone has an empty ControlGroup: nothing.
        assert!(parse_control_groups("\n\n").is_empty());
    }

    #[test]
    fn only_a_started_reclaim_is_stopped_by_the_thaw() {
        let ledger = ReclaimLedger::default();
        assert!(
            !ledger.take("app-a.service"),
            "never started: nothing to stop"
        );
        ledger.started("app-a.service");
        assert!(!ledger.take("app-b.service"));
        assert!(ledger.take("app-a.service"));
        assert!(!ledger.take("app-a.service"), "taken once");
    }

    #[test]
    fn a_finished_reclaim_is_not_stopped_by_a_later_thaw() {
        let ledger = ReclaimLedger::default();
        let t = ledger.queued("app-a.service");
        assert!(ledger.try_start("app-a.service", t).is_ok());
        ledger.finish("app-a.service", t);
        assert!(!ledger.take("app-a.service"), "collected unit: no stop");
    }

    #[test]
    fn a_thaw_before_the_start_means_no_reclaim_runs() {
        let ledger = ReclaimLedger::default();
        let t = ledger.queued("app-a.service");
        assert!(!ledger.take("app-a.service"), "nothing running to stop");
        assert!(
            ledger.try_start("app-a.service", t).is_err(),
            "cancelled: no systemd-run"
        );
        ledger.finish("app-a.service", t);
        // The next freeze reclaims again.
        let t = ledger.queued("app-a.service");
        assert!(ledger.try_start("app-a.service", t).is_ok());
        // A thaw without any reclaim marks nothing, and nothing starts without an entry.
        assert!(!ledger.take("app-b.service"));
        assert!(ledger.try_start("app-b.service", t).is_err());
    }

    #[test]
    fn an_older_reclaims_late_finish_leaves_the_newer_entry() {
        let ledger = ReclaimLedger::default();
        let old = ledger.queued("app-a.service");
        assert!(ledger.try_start("app-a.service", old).is_ok());
        let new = ledger.queued("app-a.service");
        ledger.finish("app-a.service", old);
        assert!(
            ledger.try_start("app-a.service", new).is_ok(),
            "newer entry kept"
        );
        assert!(ledger.take("app-a.service"), "the thaw still stops it");
        // Queued instead of started: the thaw still cancels the newer reclaim.
        let newest = ledger.queued("app-a.service");
        ledger.finish("app-a.service", old);
        assert!(!ledger.take("app-a.service"));
        assert!(
            ledger.try_start("app-a.service", newest).is_err(),
            "cancelled"
        );
    }

    #[test]
    fn an_older_threads_stale_token_does_not_start() {
        let ledger = ReclaimLedger::default();
        let old = ledger.queued("app-a.service");
        let new = ledger.queued("app-a.service");
        assert!(ledger.try_start("app-a.service", old).is_err());
        assert!(ledger.try_start("app-a.service", new).is_ok());
    }

    #[test]
    fn finish_removes_a_cancelled_entry() {
        let ledger = ReclaimLedger::default();
        let t = ledger.queued("app-a.service");
        assert!(!ledger.take("app-a.service"));
        ledger.finish("app-a.service", t);
        assert!(ledger
            .entries
            .lock()
            .unwrap()
            .get("app-a.service")
            .is_none());
    }

    #[test]
    fn try_start_says_why_it_refused() {
        let ledger = ReclaimLedger::default();
        let t = ledger.queued("app-a.service");
        ledger.take("app-a.service");
        assert_eq!(
            ledger.try_start("app-a.service", t),
            Err(StartRefusal::Cancelled)
        );
        let old = ledger.queued("app-a.service");
        let _new = ledger.queued("app-a.service");
        assert_eq!(
            ledger.try_start("app-a.service", old),
            Err(StartRefusal::Replaced)
        );
        assert_ne!(
            StartRefusal::Cancelled.reason(),
            StartRefusal::Replaced.reason()
        );
    }

    #[test]
    fn a_poisoned_lock_still_honours_a_cancel() {
        let ledger = std::sync::Arc::new(ReclaimLedger::default());
        let l = std::sync::Arc::clone(&ledger);
        let _ = std::thread::spawn(move || {
            let _guard = l.entries.lock().unwrap();
            panic!("poison the ledger");
        })
        .join();
        assert!(ledger.entries.lock().is_err(), "the lock is poisoned");
        let t = ledger.queued("app-a.service");
        assert!(!ledger.take("app-a.service"));
        assert_eq!(
            ledger.try_start("app-a.service", t),
            Err(StartRefusal::Cancelled)
        );
    }

    #[test]
    fn a_reclaim_whose_unit_did_not_start_keeps_the_entry_for_the_thaw() {
        let ledger = ReclaimLedger::default();
        // An older unit still runs; the newer reclaim's systemd-run fails.
        let old = ledger.queued("app-a.service");
        assert!(ledger.try_start("app-a.service", old).is_ok());
        let new = ledger.queued("app-a.service");
        assert!(ledger.try_start("app-a.service", new).is_ok());
        ledger.settle("app-a.service", new, false);
        assert!(
            ledger.take("app-a.service"),
            "the thaw still stops the unit"
        );
        // A unit that ran fine is collected: no stop.
        let t = ledger.queued("app-a.service");
        assert!(ledger.try_start("app-a.service", t).is_ok());
        ledger.settle("app-a.service", t, true);
        assert!(!ledger.take("app-a.service"));
    }

    fn job(user: &str, frozen: &[&str]) -> AudioJob {
        (user.to_owned(), ids(frozen), ids(&["org.x.Game"]))
    }

    #[test]
    fn a_newer_sound_request_of_a_user_replaces_the_queued_one() {
        let mut q = AudioQueue::default();
        q.push(job("ruya-p1", &["org.x.Game"]));
        q.push(job("ruya-p2", &["org.x.Game"]));
        q.push(job("ruya-p1", &[]));
        assert_eq!(q.pop(), Some((job("ruya-p2", &["org.x.Game"]), 0)));
        assert_eq!(q.pop(), Some((job("ruya-p1", &[]), 0)));
        assert_eq!(q.pop(), None);
    }

    #[test]
    fn a_failed_sound_request_is_tried_three_times_in_all() {
        let mut q = AudioQueue::default();
        q.push(job("ruya-p1", &[]));
        let (first, tries) = q.pop().expect("queued");
        assert!(q.failed(first, tries));
        let (second, tries) = q.pop().expect("retry");
        assert_eq!(tries, 1);
        assert!(q.failed(second, tries));
        let (third, tries) = q.pop().expect("retry");
        assert_eq!(tries, 2);
        // The third failure is the last.
        assert!(!q.failed(third, tries));
        assert!(q.is_empty());
        assert_eq!(PARK_TRIES, 3);
    }

    #[test]
    fn a_retry_gives_way_to_a_newer_request_of_its_user() {
        // A newer request queued before the failure: no retry.
        let mut q = AudioQueue::default();
        q.push(job("ruya-p1", &[]));
        let (old, tries) = q.pop().expect("queued");
        q.push(job("ruya-p1", &["org.x.Game"]));
        assert!(!q.failed(old, tries));
        assert_eq!(q.pop(), Some((job("ruya-p1", &["org.x.Game"]), 0)));
        // A newer request after the retry was queued replaces it (and starts from try 0); another
        // user's request does not.
        q.push(job("ruya-p1", &[]));
        let (old, tries) = q.pop().expect("queued");
        assert!(q.failed(old.clone(), tries));
        q.push(job("ruya-p2", &[]));
        assert!(q.has("ruya-p1"));
        q.push(job("ruya-p1", &["org.x.Game"]));
        assert_eq!(q.pop(), Some((job("ruya-p2", &[]), 0)));
        assert_eq!(q.pop(), Some((job("ruya-p1", &["org.x.Game"]), 0)));
        assert!(!q.has("ruya-p1"));
    }

    #[test]
    fn swap_is_an_active_swap_unit() {
        assert!(any_swap(
            "dev-zram0.swap loaded active active Compressed Swap on /dev/zram0\n"
        ));
        assert!(!any_swap(""));
        assert!(!any_swap("\n"));
    }

    #[test]
    fn launch_command_refuses_anything_but_identifiers() {
        for app in [
            "org.ruyaos.Rac er",
            "x;y.z.w",
            "--help",
            "org.ruyaos.\"A\"",
            "",
        ] {
            assert!(launch_command("ruya-p1", app, &env()).is_err(), "{app:?}");
        }
        // Only the grammar is enforced here: the directory is what refuses "ruya-shell".
        for user in ["root", "ruya-", "ruya-p 1", "ruya-p1;id", "p1", ""] {
            assert!(
                launch_command(user, "org.ruyaos.Racer", &env()).is_err(),
                "{user:?}"
            );
        }
        for (k, v) in [
            ("wayland", "x"),
            ("A B", "x"),
            ("A", "x y"),
            ("A", "x;y"),
            ("A", "$HOME"),
            ("A", ""),
            ("1A", "x"),
        ] {
            let bad = vec![(k.to_owned(), v.to_owned())];
            assert!(
                launch_command("ruya-p1", "org.ruyaos.Racer", &bad).is_err(),
                "{k:?}={v:?}"
            );
        }
    }

    #[test]
    fn run_lines_as_systemd_run_prints_them() {
        let ended = |code, signaled| Some(RunLine::Ended { code, signaled });
        assert_eq!(
            parse_run_line(
                "Running as unit: a.service; invocation ID: 565dbc8a2c7b4b568f99fdbe17b4469f"
            ),
            Some(RunLine::Running)
        );
        assert_eq!(
            parse_run_line("Running as unit: a.service"),
            Some(RunLine::Running)
        );
        assert_eq!(
            parse_run_line("Main processes terminated with: code=exited, status=3/NOTIMPLEMENTED"),
            ended(3, false)
        );
        assert_eq!(
            parse_run_line("Main processes terminated with: code=exited, status=0/SUCCESS"),
            ended(0, false)
        );
        assert_eq!(
            parse_run_line("Main processes terminated with: code=killed, status=15/TERM"),
            ended(15, true)
        );
        assert_eq!(
            parse_run_line("Main processes terminated with: code=dumped, status=11/SEGV"),
            ended(11, true)
        );
        // The padding systemd-run puts in front, and a single process.
        assert_eq!(
            parse_run_line("  Main process terminated with: code=exited, status=1/FAILURE "),
            ended(1, false)
        );
        // 203 is the exec failure only under its own name; a bare 203 is an exit code like any.
        assert_eq!(
            parse_run_line("  Main process terminated with: code=exited, status=203/EXEC "),
            Some(RunLine::ExecFailed)
        );
        assert_eq!(
            parse_run_line("Main processes terminated with: code=exited, status=203/EXEC"),
            Some(RunLine::ExecFailed)
        );
        assert_eq!(
            parse_run_line("Main process terminated with: code=exited, status=203"),
            ended(203, false)
        );
        assert_eq!(
            parse_run_line("Main process terminated with: code=killed, status=203/EXEC"),
            ended(203, true)
        );
        for other in [
            "",
            "          Finished with result: exit-code",
            "            Service runtime: 1.034s",
            "Failed to start transient service unit: Remote peer disconnected",
            "Main processes terminated with: code=exited",
            "Main processes terminated with: code=weird, status=1/X",
            "Main processes terminated with: code=exited, status=x/FAIL",
        ] {
            assert_eq!(parse_run_line(other), None, "{other:?}");
        }
    }

    fn follow(lines: &[&str], code: i32, signaled: bool) -> Vec<UnitEvent> {
        let mut follower = RunFollower::new("u.service");
        let mut events: Vec<UnitEvent> = lines.iter().filter_map(|l| follower.line(l)).collect();
        events.push(follower.finish(code, signaled));
        events
    }

    fn started() -> UnitEvent {
        UnitEvent::Started {
            unit: "u.service".to_owned(),
        }
    }

    fn exited(code: i32, signaled: bool) -> UnitEvent {
        UnitEvent::Exited {
            unit: "u.service".to_owned(),
            code,
            signaled,
            launch_failed: None,
        }
    }

    #[test]
    fn follower_reports_the_exit_code_of_the_app() {
        let lines = [
            "Running as unit: u.service",
            "          Finished with result: exit-code",
            "Main processes terminated with: code=exited, status=3/NOTIMPLEMENTED",
        ];
        // systemd-run's own status (3 too, here) is not what decides.
        assert_eq!(follow(&lines, 99, false), [started(), exited(3, false)]);
    }

    #[test]
    fn follower_reports_a_signal() {
        let lines = [
            "Running as unit: u.service; invocation ID: 1",
            "Main processes terminated with: code=killed, status=9/KILL",
        ];
        assert_eq!(follow(&lines, 255, false), [started(), exited(9, true)]);
    }

    #[test]
    fn follower_never_started() {
        // The bus hop failed: no start line, systemd-run exits 1.
        let lines = ["Failed to start transient service unit: Remote peer disconnected"];
        assert_eq!(follow(&lines, 1, false), [exited(1, false)]);
        assert_eq!(follow(&[], 1, true), [exited(1, true)]);
    }

    #[test]
    fn follower_without_the_end_line_uses_the_exit_of_systemd_run() {
        let lines = ["Running as unit: u.service"];
        assert_eq!(follow(&lines, 15, true), [started(), exited(15, true)]);
    }

    #[test]
    fn follower_starts_once_and_keeps_the_first_end() {
        let lines = [
            "Running as unit: u.service",
            "Running as unit: u.service",
            "Main processes terminated with: code=exited, status=1/FAILURE",
            "Main processes terminated with: code=exited, status=2/INVALIDARGUMENT",
        ];
        assert_eq!(follow(&lines, 0, false), [started(), exited(1, false)]);
    }

    #[test]
    fn follower_reports_an_exec_failure_as_its_own_event() {
        let lines = [
            "Running as unit: u.service",
            "Main process terminated with: code=exited, status=203/EXEC",
        ];
        assert_eq!(
            follow(&lines, 203, false),
            [
                started(),
                UnitEvent::ExecFailed {
                    unit: "u.service".to_owned()
                }
            ]
        );
        // Any other non-zero status stays an exit code (the core calls it `crashed`).
        let lines = [
            "Running as unit: u.service",
            "Main process terminated with: code=exited, status=1/FAILURE",
        ];
        assert_eq!(follow(&lines, 1, false), [started(), exited(1, false)]);
    }

    #[test]
    fn the_app_id_comes_back_out_of_a_unit_name() {
        let unit = unit_name("ruya-p-1", "my-org.ruyaos.Racer");
        // The profile id and the app id both contain a dash: the user decides the split.
        assert_eq!(
            unit_app_id("ruya-p-1", &unit).as_deref(),
            Some("my-org.ruyaos.Racer")
        );
        assert_eq!(unit_app_id("ruya-p", &unit), None);
        for bad in [
            "ruya-app-ruya-p1-Racer.service",
            "ruya-app-ruya-p1-org.ruyaos.Racer.scope",
            "other-ruya-p1-org.ruyaos.Racer.service",
            "ruya-app-ruya-p1-org.ruyaos.Racer",
            "",
        ] {
            assert_eq!(unit_app_id("ruya-p1", bad), None, "{bad:?}");
        }
    }

    #[test]
    fn profile_users_out_of_loginctl() {
        let out = "  1000 ruya-shell yes active
  1002 ruya-p1    yes lingering
                   1003 ruya-guest no  active
    0 root      no  active
  1004 someone   no active

";
        assert_eq!(
            parse_profile_users(out),
            ["ruya-shell", "ruya-p1", "ruya-guest"]
        );
        assert!(parse_profile_users("").is_empty());
    }

    const SHOW_TWO: &str = "Id=ruya-app-ruya-p1-org.ruyaos.Racer.service
LoadState=loaded
ActiveState=active
ActiveEnterTimestamp=@1731000009
InactiveExitTimestamp=@1731000000
ExecMainStatus=0
ExecMainCode=0
FreezerState=frozen
StatusText=instance=4242
Description=ruya-item rom:0123456789abcdef0123456789abcdef

Id=ruya-app-ruya-p1-org.ruyaos.Puzzle.service
LoadState=loaded
ActiveState=deactivating
InactiveExitTimestamp=
ExecMainStatus=15
ExecMainCode=2
";

    /// ADR-048 A15 amendment k.5 (RUY-1458, RUY-1640): the unit carries the run's item as its
    /// `Description`, built in one place, and the adoption reads it back: the exact prefix and an
    /// item LaunchItem's parser takes that a unit can carry (a ROM, or its own app), else the
    /// app's `flatpak:` item.
    #[test]
    fn the_run_item_goes_on_the_unit_and_comes_back_at_the_adoption() {
        const APP: &str = "org.ruyaos.Racer";
        let rom = rom_item("0123456789abcdef0123456789abcdef");
        let env = [("WAYLAND_DISPLAY".to_owned(), "wayland-0".to_owned())];
        let argv = launch_command_in("ruya-p1", APP, &rom, &env, DisplayMode::Wayland, &[])
            .expect("valid");
        let description = format!("--description={}", unit_description(&rom));
        assert!(argv.contains(&description), "{argv:?}");
        assert_eq!(adopted_item(&unit_description(&rom), APP), rom);
        let own = flatpak_item(APP);
        assert_eq!(adopted_item(&unit_description(&own), APP), own);
        for bad in [
            String::new(),
            format!("ruya-item  {rom}"),
            format!("ruya-item{rom}"),
            format!("Ruya-item {rom}"),
            format!(" {}", unit_description(&rom)),
            format!("{} ", unit_description(&rom)),
            unit_description("rom:0123"),
            unit_description("rom:0123456789ABCDEF0123456789ABCDEF"),
            unit_description("steam:70"),
            unit_description("flatpak:org.other.App"),
            unit_description("nonsense"),
            "ruya-app-ruya-p1-org.ruyaos.Racer.service".to_owned(),
            "/usr/bin/ruya-session app-run org.ruyaos.Racer".to_owned(),
        ] {
            assert_eq!(adopted_item(&bad, APP), own, "{bad:?}");
        }
        // The unit only ever carries an item LaunchItem would take.
        for bad in ["", "nonsense", "rom:0123", "steam:x"] {
            assert!(
                launch_command_in("ruya-p1", APP, bad, &env, DisplayMode::Wayland, &[]).is_err(),
                "{bad:?}"
            );
        }
    }

    #[test]
    fn systemctl_show_blocks_are_parsed() {
        let units = parse_show(SHOW_TWO);
        assert_eq!(units.len(), 2);
        assert_eq!(units[0].id, "ruya-app-ruya-p1-org.ruyaos.Racer.service");
        assert_eq!(units[0].entered, 1_731_000_000);
        assert_eq!(units[0].freezer_state, "frozen");
        assert_eq!(units[1].freezer_state, "");
        // RUY-1495: the value after the first `=`, the whole of app-run's STATUS.
        assert_eq!(units[0].status_text, "instance=4242");
        assert_eq!(units[1].status_text, "");
        assert!(SHOW_PROPERTIES.contains(&"StatusText"));
        // RUY-1640: the run's item on its unit, read in the same call.
        assert!(SHOW_PROPERTIES.contains(&"Description"));
        assert_eq!(
            units[0].description,
            "ruya-item rom:0123456789abcdef0123456789abcdef"
        );
        assert_eq!(units[1].description, "");
        assert!(units[0].alive());
        assert_eq!(
            (
                units[1].entered,
                units[1].exec_main_status,
                units[1].exec_main_code
            ),
            (0, 15, 2)
        );
        assert!(units[1].alive(), "deactivating still runs");
        assert!(parse_show("").is_empty());
        assert!(parse_show(
            "

"
        )
        .is_empty());
        let gone = parse_show(
            "Id=x.service
LoadState=not-found
ActiveState=inactive
",
        );
        assert!(!gone[0].alive());
        let failed = parse_show(
            "Id=x.service
LoadState=loaded
ActiveState=failed
",
        );
        assert!(!failed[0].alive());
    }

    fn show(state: &str, status: i32, code: i32) -> ShowUnit {
        ShowUnit {
            id: "u.service".to_owned(),
            load_state: "loaded".to_owned(),
            active_state: state.to_owned(),
            entered: 0,
            exec_main_status: status,
            exec_main_code: code,
            cpu_nsec: None,
            freezer_state: String::new(),
            status_text: String::new(),
            description: String::new(),
        }
    }

    #[test]
    fn a_watched_unit_reports_its_end_once_with_the_last_status_seen() {
        let mut w = UnitWatch::new("u.service");
        assert_eq!(w.observe(&show("active", 0, 0)), None);
        assert_eq!(w.observe(&show("deactivating", 15, 2)), None);
        assert_eq!(w.observe(&show("inactive", 0, 0)), Some(exited(15, true)));
        let mut w = UnitWatch::new("u.service");
        w.observe(&show("active", 0, 0));
        assert_eq!(w.observe(&show("failed", 0, 0)), Some(exited(0, false)));
        let mut w = UnitWatch::new("u.service");
        w.observe(&show("active", 3, 1));
        assert_eq!(
            w.observe(&ShowUnit {
                load_state: "not-found".to_owned(),
                ..show("inactive", 0, 0)
            }),
            Some(exited(3, false))
        );
    }

    #[test]
    fn the_fake_lists_the_units_that_run_already() {
        let fake = FakeSpawner::new().with_running("ruya-p1", "org.ruyaos.Racer", 77);
        let found = fake.adopt_running();
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].unit, unit_name("ruya-p1", "org.ruyaos.Racer"));
        assert_eq!((found[0].user.as_str(), found[0].started), ("ruya-p1", 77));
    }

    #[test]
    fn installed_means_a_current_link_in_the_system_installation() {
        let root = std::env::temp_dir().join(format!("ruya-session-fp-{}", std::process::id()));
        let app = "org.ruyaos.Racer";
        let _ = std::fs::remove_dir_all(&root);
        assert!(!flatpak_app_installed(&root, app));
        // Half-removed: the directory without its `current`.
        std::fs::create_dir_all(root.join("app").join(app)).expect("mkdir");
        assert!(!flatpak_app_installed(&root, app));
        std::fs::create_dir_all(root.join("app").join(app).join("current")).expect("mkdir");
        assert!(flatpak_app_installed(&root, app));
        assert!(!flatpak_app_installed(&root, "org.ruyaos.Puzzle"));
        // Never a path out of the installation, whatever the caller passes.
        assert!(!flatpak_app_installed(&root, "../../x"));
        assert!(!flatpak_app_installed(&root, "org.ruyaos.Racer/../.."));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn scope_pattern_for_flatpak_runs() {
        assert_eq!(
            scope_pattern("org.ruyaos.Racer").as_deref(),
            Ok("app-flatpak-org.ruyaos.Racer-*.scope")
        );
        for bad in [
            "",
            "x",
            "org.ruyaos.*",
            "org.ruyaos.[a]",
            "a.b.c?",
            "a.b.c d",
        ] {
            assert!(scope_pattern(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn scope_names_use_systemd_escaping_for_a_dash_in_the_id() {
        let id = "page.codeberg.jaerrib.attack-vector-alpha";
        let scope =
            "app-flatpak-page.codeberg.jaerrib.attack\\x2dvector\\x2dalpha-2797448864.scope";
        assert_eq!(
            unit_escape(id),
            "page.codeberg.jaerrib.attack\\x2dvector\\x2dalpha"
        );
        assert!(is_app_scope(id, scope));
        // The unescaped form is not what systemd writes; near misses stay false.
        assert!(!is_app_scope(
            id,
            "app-flatpak-page.codeberg.jaerrib.attack-vector-alpha-1.scope"
        ));
        assert!(!is_app_scope(
            id,
            "app-flatpak-page.codeberg.jaerrib.attack\\x2dvector-1.scope"
        ));
        assert!(!is_app_scope(
            id,
            "app-flatpak-page.codeberg.jaerrib.attack\\x2dvector\\x2dalpha\\x2dextra-1.scope"
        ));
        assert!(!is_app_scope("page.codeberg.jaerrib.attack", scope));
        assert_eq!(
            scope_pattern(id).as_deref(),
            Ok("app-flatpak-page.codeberg.jaerrib.attack?x2dvector?x2dalpha-*.scope")
        );
    }

    #[test]
    fn sweep_stops_every_scope_of_the_app_and_clears_failed_ones() {
        let base = [
            "systemctl",
            "--user",
            "--no-pager",
            "--machine=ruya-p1@.host",
        ];
        let app = "com.binarynonsense.acbr";
        let scopes = [
            "app-flatpak-com.binarynonsense.acbr-1808253546.scope".to_owned(),
            "app-flatpak-com.binarynonsense.acbr-2927365367.scope".to_owned(),
        ];
        let commands = sweep_commands("ruya-p1", app, &scopes).expect("sweep");
        let mut stop: Vec<&str> = base.to_vec();
        stop.extend(["stop", "--no-block", &scopes[0], &scopes[1]]);
        let mut reset: Vec<&str> = base.to_vec();
        reset.extend(["reset-failed", &scopes[0], &scopes[1]]);
        assert_eq!(commands, [stop, reset]);
        // Nothing left: nothing to run.
        assert!(sweep_commands("ruya-p1", app, &[])
            .expect("empty")
            .is_empty());
        assert!(sweep_commands("root", app, &scopes).is_err());
        assert!(sweep_commands("ruya-p1", "org.ruyaos.*", &[]).is_err());
        // Never a glob or another app's scope.
        let glob = ["app-flatpak-com.binarynonsense.acbr-*.scope".to_owned()];
        assert!(sweep_commands("ruya-p1", app, &glob).is_err());
    }

    #[test]
    fn a_sibling_app_whose_id_extends_ours_is_never_named() {
        // T-435 review: the glob app-flatpak-io.github.Foo-*.scope also matches the scopes of
        // io.github.Foo-bar.App; Stop, the kill and the sweep of io.github.Foo must not reach it.
        let app = "io.github.Foo";
        let listing = "app-flatpak-io.github.Foo-12.scope loaded active running app-flatpak-io.github.Foo-12.scope
app-flatpak-io.github.Foo-bar.App-34.scope loaded active running app-flatpak-io.github.Foo-bar.App-34.scope
app-flatpak-io.github.Foo-Extra-56.scope loaded failed failed app-flatpak-io.github.Foo-Extra-56.scope
* app-flatpak-io.github.Foo-78.scope loaded failed failed app-flatpak-io.github.Foo-78.scope
";
        let list = list_scopes_command("ruya-p1", app).expect("list");
        assert_eq!(
            list,
            [
                "systemctl",
                "--user",
                "--no-pager",
                "--machine=ruya-p1@.host",
                "list-units",
                "--all",
                "--plain",
                "--no-legend",
                "app-flatpak-io.github.Foo-*.scope",
            ]
        );
        let ours = app_scopes(app, listing);
        assert_eq!(
            ours,
            [
                "app-flatpak-io.github.Foo-12.scope",
                "app-flatpak-io.github.Foo-78.scope"
            ]
        );
        let unit = unit_name("ruya-p1", app);
        let stop =
            control_command("ruya-p1", &["stop", "--no-block"], &unit, app, &ours).expect("stop");
        let sweep = sweep_commands("ruya-p1", app, &ours).expect("sweep");
        for args in std::iter::once(&stop).chain(sweep.iter()) {
            assert!(
                !args
                    .iter()
                    .any(|a| a.contains("Foo-bar") || a.contains("Foo-Extra") || a.contains('*')),
                "{args:?}"
            );
        }
        assert_eq!(&stop[stop.len() - 3..], [unit.as_str(), &ours[0], &ours[1]]);
        // The sibling's scope is refused if it is handed in anyway.
        let sibling = ["app-flatpak-io.github.Foo-bar.App-34.scope".to_owned()];
        assert!(control_command("ruya-p1", &["stop"], &unit, app, &sibling).is_err());
        assert!(sweep_commands("ruya-p1", app, &sibling).is_err());
    }

    #[test]
    fn freeze_and_thaw_name_every_active_scope_of_the_app_and_no_sibling() {
        // T-457: an Electron app has two scopes (T-435), both are frozen; a sibling app whose id
        // extends ours, and a failed scope of ours (systemd refuses to freeze an inactive unit),
        // are never named.
        let app = "io.github.Foo";
        let listing = "app-flatpak-io.github.Foo-12.scope loaded active running app-flatpak-io.github.Foo-12.scope
app-flatpak-io.github.Foo-bar.App-34.scope loaded active running app-flatpak-io.github.Foo-bar.App-34.scope
app-flatpak-io.github.Foo-56.scope loaded active running app-flatpak-io.github.Foo-56.scope
* app-flatpak-io.github.Foo-78.scope loaded failed failed app-flatpak-io.github.Foo-78.scope
\u{25cf} app-flatpak-io.github.Foo-90.scope loaded active running app-flatpak-io.github.Foo-90.scope
";
        let ours = active_app_scopes(app, listing);
        assert_eq!(
            ours,
            [
                "app-flatpak-io.github.Foo-12.scope",
                "app-flatpak-io.github.Foo-56.scope",
                "app-flatpak-io.github.Foo-90.scope"
            ]
        );
        let unit = unit_name("ruya-p1", app);
        for verb in ["freeze", "thaw"] {
            let args = control_command("ruya-p1", &[verb], &unit, app, &ours).expect(verb);
            assert_eq!(
                args,
                [
                    "systemctl",
                    "--user",
                    "--no-pager",
                    "--machine=ruya-p1@.host",
                    verb,
                    unit.as_str(),
                    &ours[0],
                    &ours[1],
                    &ours[2],
                ]
            );
            assert!(
                !args
                    .iter()
                    .any(|a| a.contains("Foo-bar") || a.contains("Foo-78") || a.contains('*')),
                "{args:?}"
            );
        }
        // Nothing active: only the unit itself.
        assert!(active_app_scopes(app, "").is_empty());
    }

    #[test]
    fn console_apps_are_told_it_is_a_wayland_session() {
        // T-435: Electron (ACBR) picks X11 without XDG_SESSION_TYPE and exits ("Missing X
        // server or $DISPLAY"); there is no X server on the console.
        let env = console_env();
        for (key, value) in [
            ("SDL_VIDEODRIVER", "wayland"),
            ("XDG_SESSION_TYPE", "wayland"),
        ] {
            assert!(
                env.contains(&(key.to_owned(), value.to_owned())),
                "{key}={value} missing"
            );
        }
        let args = launch_command("ruya-p1", "com.binarynonsense.acbr", &env).expect("launch");
        assert!(args.contains(&"--setenv=XDG_SESSION_TYPE=wayland".to_owned()));
    }

    #[test]
    fn every_launch_is_kept_off_hidraw_and_gets_positional_buttons() {
        // RUY-2338: in the unit's environment, for every kind of app and both display modes, and
        // never an `--env` of `flatpak run`: Flatpak records that in extra-args, and Platform1
        // admits a run only with RUN_CONTEXT_ARGS.
        let env = console_env();
        let set = [
            "PROTON_DISABLE_HIDRAW=1",
            "SDL_GAMECONTROLLER_USE_BUTTON_LABELS=0",
        ];
        for app in [
            "net.supertuxkart.SuperTuxKart",
            "org.libretro.RetroArch",
            "play.com.example.hop",
            "com.valvesoftware.Steam",
            "com.heroicgameslauncher.hgl",
            "org.ruyaos.Racer",
        ] {
            for mode in [DisplayMode::Wayland, DisplayMode::X11] {
                let unit = launch_command_in("ruya-p1", app, &flatpak_item(app), &env, mode, &[])
                    .expect("valid");
                for var in set {
                    let given = unit
                        .iter()
                        .filter(|a| **a == format!("--setenv={var}"))
                        .count();
                    assert_eq!(given, 1, "{var}: {unit:?}");
                }
            }
            let display = crate::x11::app_env_x11(0, Path::new("/x/Xauthority"));
            for changes in [Vec::new(), display] {
                let run = crate::app_run::flatpak_command(app, &[], &changes).expect("valid");
                let context: Vec<&str> = run
                    .argv
                    .iter()
                    .map(String::as_str)
                    .filter(|a| a.starts_with("--"))
                    .filter(|a| *a != crate::app_run::INSTANCE_ID_OPTION)
                    .filter(|a| *a != installation_for(app).option())
                    .collect();
                assert_eq!(context, ruya_flatpak::RUN_CONTEXT_ARGS, "{run:?}");
                // Nor does the run's own environment change what the unit gives it.
                for var in set {
                    let name = var.split('=').next().expect("a name");
                    assert!(!run.env.iter().any(|(k, _)| k == name), "{run:?}");
                }
            }
        }
    }

    #[test]
    fn line_tail_returns_complete_lines_only() {
        use std::io::Write;
        let path = std::env::temp_dir().join(format!("ruya-session-tail-{}", std::process::id()));
        let mut out = File::create(&path).expect("create");
        let mut tail = LineTail::open(&path).expect("open");
        assert!(tail.poll().is_empty());
        write!(out, "Running as unit: a\nMain proc").expect("write");
        assert_eq!(tail.poll(), ["Running as unit: a"]);
        assert!(tail.poll().is_empty());
        writeln!(out, "esses terminated with: code=exited, status=0/SUCCESS").expect("write");
        write!(out, "\nlast").expect("write");
        assert_eq!(
            tail.poll(),
            [
                "Main processes terminated with: code=exited, status=0/SUCCESS",
                ""
            ]
        );
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn fake_emits_events_and_records_calls() {
        let (tx, rx) = async_channel::unbounded();
        let fake = FakeSpawner::new()
            .with_app("org.ruyaos.Racer")
            .with_events(tx);
        assert!(fake.is_installed("org.ruyaos.Racer"));
        assert!(!fake.is_installed("org.ruyaos.Puzzle"));
        let unit = fake
            .start(
                "ruya-p1",
                "org.ruyaos.Racer",
                "flatpak:org.ruyaos.Racer",
                &[],
                &[],
            )
            .expect("start");
        fake.stop(&unit, StopBy::Player).expect("stop");
        assert_eq!(
            rx.try_recv().ok(),
            Some(UnitEvent::Started { unit: unit.clone() })
        );
        assert_eq!(
            rx.try_recv().ok(),
            Some(UnitEvent::Exited {
                unit,
                code: 0,
                signaled: false,
                launch_failed: None,
            })
        );
        assert_eq!(fake.calls().len(), 2);
    }

    /// The kill of `unit` and `scopes` in a manager whose units have the `FreezerState`s
    /// `states` (`None`: it refuses the question); a thaw works when `thaws`. The verb and the
    /// names of each `systemctl`, in order, and what `thaw_and_kill` says it thawed.
    fn kill_calls(
        unit: Option<&str>,
        scopes: &[String],
        states: Option<&[(&str, &str)]>,
        thaws: bool,
    ) -> (Vec<String>, Vec<String>) {
        let (calls, killed) = kill_answered(unit, scopes, |verb| match verb {
            "show" => states.map_or(Answer::Refused, |states| {
                Answer::Said(
                    states
                        .iter()
                        .map(|(id, state)| format!("Id={id}\nFreezerState={state}\n\n"))
                        .collect(),
                )
            }),
            "thaw" if !thaws => Answer::Refused,
            _ => Answer::Said(String::new()),
        });
        assert!(killed.done);
        (calls, killed.thawed)
    }

    /// The kill of `unit` and `scopes` in a manager that answers each verb as `answer` says.
    fn kill_answered(
        unit: Option<&str>,
        scopes: &[String],
        answer: impl Fn(&str) -> Answer,
    ) -> (Vec<String>, Killed) {
        let mut calls = Vec::new();
        let killed = super::thaw_and_kill("ruya-p1", unit, KILL_APP, scopes, |args| {
            assert_eq!(args[3], "--machine=ruya-p1@.host");
            let names = args[5..].iter().filter(|a| !a.starts_with("--"));
            calls.push(format!(
                "{} {}",
                args[4],
                names.cloned().collect::<Vec<_>>().join(" ")
            ));
            answer(&args[4])
        });
        (calls, killed.expect("good names"))
    }

    const KILL_APP: &str = "org.ruyaos.Racer";
    const KILL_UNIT: &str = "ruya-app-ruya-p1-org.ruyaos.Racer.service";
    const KILL_SCOPE: &str = "app-flatpak-org.ruyaos.Racer-1.scope";
    const KILL_SCOPE_2: &str = "app-flatpak-org.ruyaos.Racer-2.scope";

    #[test]
    fn a_kill_thaws_what_is_frozen_first() {
        // RUY-2300 (the Dell, 2026-12-25): SIGKILL to a frozen X11 run, the ExecStopPost it then
        // had started in the frozen cgroup, and the profile's whole manager waited for it.
        let scopes = [KILL_SCOPE.to_owned(), KILL_SCOPE_2.to_owned()];
        let all = format!("{KILL_UNIT} {KILL_SCOPE} {KILL_SCOPE_2}");
        let states = [
            (KILL_UNIT, "frozen"),
            (KILL_SCOPE, "freezing"),
            (KILL_SCOPE_2, "running"),
        ];
        let (calls, thawed) = kill_calls(Some(KILL_UNIT), &scopes, Some(&states), true);
        assert_eq!(
            calls,
            [
                format!("show {all}"),
                format!("thaw {KILL_UNIT} {KILL_SCOPE}"),
                format!("kill {all}"),
            ]
        );
        assert_eq!(thawed, [KILL_UNIT, KILL_SCOPE]);
        // A child instance: its own scopes, never its parent's unit.
        let (calls, thawed) = kill_calls(None, &scopes[..1], Some(&states), true);
        assert_eq!(
            calls,
            [
                format!("show {KILL_SCOPE}"),
                format!("thaw {KILL_SCOPE}"),
                format!("kill {KILL_SCOPE}"),
            ]
        );
        assert_eq!(thawed, [KILL_SCOPE]);
    }

    #[test]
    fn a_kill_of_what_is_not_frozen_asks_for_no_thaw() {
        // systemd refuses the thaw of a unit that is stopping ("Unit has a pending job"): the kill
        // after a Stop's grace would read as a failure in the journal every time.
        let scopes = [KILL_SCOPE.to_owned()];
        let states = [(KILL_UNIT, "running"), (KILL_SCOPE, "running")];
        let (calls, thawed) = kill_calls(Some(KILL_UNIT), &scopes, Some(&states), true);
        let all = format!("{KILL_UNIT} {KILL_SCOPE}");
        assert_eq!(calls, [format!("show {all}"), format!("kill {all}")]);
        assert!(thawed.is_empty());
    }

    #[test]
    fn a_thaw_that_is_refused_never_holds_the_kill_back() {
        let scopes = [KILL_SCOPE.to_owned()];
        let all = format!("{KILL_UNIT} {KILL_SCOPE}");
        let want = ["show", "thaw", "kill"].map(|verb| format!("{verb} {all}"));
        let states = [(KILL_UNIT, "frozen"), (KILL_SCOPE, "frozen")];
        let (calls, thawed) = kill_calls(Some(KILL_UNIT), &scopes, Some(&states), false);
        assert_eq!(calls, want);
        assert!(thawed.is_empty(), "nothing says it was thawed");
        // The manager refuses to say what is frozen: everything is thawed, then killed.
        for thaws in [true, false] {
            let (calls, _) = kill_calls(Some(KILL_UNIT), &scopes, None, thaws);
            assert_eq!(calls, want, "thaw works: {thaws}");
        }
    }

    #[test]
    fn a_manager_that_is_silent_is_asked_nothing_more() {
        // RUY-2311: each further call would take its whole bound, and none can work. The kill is
        // PID 1's then, whichever call it was that got no answer.
        let scopes = [KILL_SCOPE.to_owned()];
        for (silent, asked) in [("show", 1), ("thaw", 2), ("kill", 3)] {
            let (calls, killed) = kill_answered(Some(KILL_UNIT), &scopes, |verb| match verb {
                v if v == silent => Answer::Silent,
                "show" => Answer::Said(format!("Id={KILL_UNIT}\nFreezerState=frozen\n")),
                _ => Answer::Said(String::new()),
            });
            assert!(!killed.done, "{silent}");
            assert_eq!(calls.len(), asked, "{silent}: {calls:?}");
        }
    }

    #[test]
    fn the_kill_from_outside_reaches_the_run_and_nothing_else() {
        use super::{app_slice, outside_targets};
        assert_eq!(
            app_slice(1001),
            "/user.slice/user-1001.slice/user@1001.service/app.slice"
        );
        let present = [
            KILL_UNIT,
            KILL_SCOPE,
            KILL_SCOPE_2,
            "app-flatpak-org.ruyaos.Racer.Two-1.scope",
            "ruya-app-ruya-p1-org.ruyaos.Puzzle.service",
            "run-p7-i8.service",
        ]
        .map(str::to_owned);
        // A run: its unit and every scope of its app, whether anybody could list them or not.
        assert_eq!(
            outside_targets(Some(KILL_UNIT), KILL_APP, &[], &present),
            [KILL_UNIT, KILL_SCOPE, KILL_SCOPE_2]
        );
        // A child instance, or scopes that came late: those alone, and only while they are there.
        let own = [
            KILL_SCOPE_2.to_owned(),
            "app-flatpak-org.ruyaos.Racer-9.scope".to_owned(),
        ];
        assert_eq!(
            outside_targets(None, KILL_APP, &own, &present),
            [KILL_SCOPE_2]
        );
        let foreign = [present[3].clone(), present[5].clone()];
        assert!(outside_targets(None, KILL_APP, &foreign, &present).is_empty());
    }

    use super::{
        kill_run, kill_scopes, kill_through_pid1, KillOs, GONE_LIMIT, MANAGER_KILL_LIMIT,
        PID1_KILL_LIMIT,
    };
    use std::cell::{Cell, RefCell};
    use std::time::Instant;

    /// A user's manager, PID 1 and the kernel for a whole kill, with a clock of their own.
    struct FakeKillOs {
        start: Instant,
        /// What has passed since `start`.
        passed: Cell<Duration>,
        /// What the manager answers to each verb; a silent one takes the call's whole bound.
        answer: fn(&str) -> Answer,
        /// What a call takes that is answered.
        takes: Duration,
        /// The cgroups there are, each with a process.
        alive: RefCell<Vec<String>>,
        /// PID 1's kill ends what it names.
        pid1_works: bool,
        /// The verb of every call, and for PID 1's the cgroup.
        calls: RefCell<Vec<String>>,
    }

    impl FakeKillOs {
        fn new(answer: fn(&str) -> Answer, alive: &[&str]) -> Self {
            FakeKillOs {
                start: Instant::now(),
                passed: Cell::default(),
                answer,
                takes: Duration::from_millis(10),
                alive: RefCell::new(alive.iter().map(|a| (*a).to_owned()).collect()),
                pid1_works: true,
                calls: RefCell::default(),
            }
        }
        fn pass(&self, time: Duration) {
            self.passed.set(self.passed.get() + time);
        }
        /// The kill of the run of `KILL_UNIT`, whose unit has not ended.
        fn kill_run(&self) -> Result<(), String> {
            super::kill_run(self, "ruya-p1", KILL_UNIT, KILL_APP, |_| false)
        }
    }

    impl KillOs for FakeKillOs {
        fn now(&self) -> Instant {
            self.start + self.passed.get()
        }
        fn systemctl(&self, args: &[String], limit: Duration) -> Answer {
            assert!(!limit.is_zero(), "a call with no time left: {args:?}");
            if let Some(name) = args
                .iter()
                .find_map(|a| a.strip_prefix("--kill-subgroup=app.slice/"))
            {
                self.calls.borrow_mut().push(format!("pid1 {name}"));
                self.pass(self.takes.min(limit));
                if self.pid1_works {
                    self.alive.borrow_mut().retain(|a| a != name);
                }
                return Answer::Said(String::new());
            }
            self.calls.borrow_mut().push(args[4].clone());
            let answer = (self.answer)(&args[4]);
            let silent = answer == Answer::Silent || self.takes > limit;
            self.pass(if silent { limit } else { self.takes });
            if silent {
                Answer::Silent
            } else {
                answer
            }
        }
        fn app_cgroups(&self, user: &str) -> Result<(u32, Vec<String>), String> {
            assert_eq!(user, "ruya-p1");
            Ok((1001, self.alive.borrow().clone()))
        }
        fn lives(&self, uid: u32, name: &str) -> bool {
            assert_eq!(uid, 1001);
            self.alive.borrow().iter().any(|a| a == name)
        }
        fn pause(&self) {
            self.pass(Duration::from_millis(20));
        }
    }

    /// A manager that answers everything but refuses the kill; its one scope is `KILL_SCOPE`.
    fn refuses_the_kill(verb: &str) -> Answer {
        match verb {
            "list-units" => Answer::Said(format!("{KILL_SCOPE} loaded active running x\n")),
            "kill" => Answer::Refused,
            _ => Answer::Said(String::new()),
        }
    }

    #[test]
    fn a_refused_kill_is_judged_by_what_still_lives() {
        // Review of RUY-2311: the user's bus was gone, systemctl's kill exited 1, the app lived on
        // and Kill said "ok". PID 1 kills then.
        let asked = ["list-units", "show", "kill"];
        let outside = [format!("pid1 {KILL_UNIT}"), format!("pid1 {KILL_SCOPE}")];
        let os = FakeKillOs::new(refuses_the_kill, &[KILL_UNIT, KILL_SCOPE]);
        assert_eq!(os.kill_run(), Ok(()));
        assert_eq!(os.calls.borrow()[..3], asked);
        assert_eq!(os.calls.borrow()[3..], outside);
        assert!(os.alive.borrow().is_empty());
        // PID 1 does not end it either: never "ok".
        let mut os = FakeKillOs::new(refuses_the_kill, &[KILL_UNIT, KILL_SCOPE]);
        os.pid1_works = false;
        let left = format!("PID 1 did not end {KILL_UNIT} {KILL_SCOPE}");
        assert_eq!(os.kill_run(), Err(left));
        // Refused because it had gone already: that is no failure, and there is nothing to kill.
        let os = FakeKillOs::new(refuses_the_kill, &[]);
        assert_eq!(os.kill_run(), Ok(()));
        assert_eq!(*os.calls.borrow(), asked);
        // The scopes of a child instance go the same way, and no other cgroup with them.
        let os = FakeKillOs::new(refuses_the_kill, &[KILL_UNIT, KILL_SCOPE, KILL_SCOPE_2]);
        let child = [KILL_SCOPE_2.to_owned()];
        assert_eq!(kill_scopes(&os, "ruya-p1", KILL_APP, &child), Ok(()));
        assert_eq!(*os.alive.borrow(), [KILL_UNIT, KILL_SCOPE]);
        // A kill that the manager carried out is not repeated.
        let os = FakeKillOs::new(|_| Answer::Said(String::new()), &[KILL_UNIT]);
        assert_eq!(os.kill_run(), Ok(()));
        assert_eq!(*os.calls.borrow(), asked);
    }

    #[test]
    fn a_kill_whose_scopes_cannot_be_listed_reaches_them_all_the_same() {
        // The app is in its scope: a kill of the unit alone would leave it.
        for answer in [|_: &str| Answer::Refused, |_: &str| Answer::Silent] {
            let os = FakeKillOs::new(answer, &[KILL_UNIT, KILL_SCOPE]);
            let mut found = None;
            let killed = kill_run(&os, "ruya-p1", KILL_UNIT, KILL_APP, |any| {
                found = Some(any);
                false
            });
            assert_eq!(killed, Ok(()));
            assert_eq!(found, Some(true), "a scope was reached");
            assert_eq!(os.calls.borrow()[0], "list-units");
            assert_eq!(os.calls.borrow().len(), 3, "asked nothing more");
            assert!(os.alive.borrow().is_empty());
        }
    }

    #[test]
    fn a_kill_is_over_in_time_however_slow_its_calls_and_many_its_cgroups() {
        let scopes: Vec<String> = (1..40)
            .map(|n| format!("app-flatpak-{KILL_APP}-{n}.scope"))
            .collect();
        let alive: Vec<&str> = scopes.iter().map(String::as_str).collect();
        let most = MANAGER_KILL_LIMIT + PID1_KILL_LIMIT + GONE_LIMIT + Duration::from_millis(20);
        for takes in [100, 2_600, 4_900, 60_000].map(Duration::from_millis) {
            let mut os = FakeKillOs::new(refuses_the_kill, &alive);
            os.takes = takes;
            os.pid1_works = false;
            assert!(os.kill_run().is_err());
            assert!(os.passed.get() <= most, "{takes:?}: {:?}", os.passed.get());
        }
    }

    #[test]
    fn the_kill_from_outside_names_each_cgroup_to_pid_1() {
        struct Named(RefCell<Vec<String>>);
        impl KillOs for Named {
            fn now(&self) -> Instant {
                Instant::now()
            }
            fn systemctl(&self, args: &[String], _: Duration) -> Answer {
                self.0.borrow_mut().push(args.join(" "));
                Answer::Refused
            }
            fn app_cgroups(&self, _: &str) -> Result<(u32, Vec<String>), String> {
                Err("not asked".to_owned())
            }
            fn lives(&self, _: u32, _: &str) -> bool {
                false
            }
            fn pause(&self) {}
        }
        let targets = [KILL_UNIT.to_owned(), KILL_SCOPE.to_owned()];
        let os = Named(RefCell::default());
        // Refused, and nothing lives: PID 1 refuses a cgroup that has just gone.
        assert_eq!(kill_through_pid1(&os, 1001, &targets), Ok(()));
        assert_eq!(
            *os.0.borrow(),
            [KILL_UNIT, KILL_SCOPE].map(|name| format!(
                "systemctl --no-pager --no-ask-password kill --signal=SIGKILL --kill-whom=cgroup \
                 --kill-subgroup=app.slice/{name} user@1001.service"
            ))
        );
    }

    #[test]
    fn a_kill_that_says_nothing_has_failed() {
        use super::all_killed;
        use futures_lite::future::block_on;
        let outcome = |said: Option<Result<(), String>>| {
            let (tx, rx) = async_channel::bounded(1);
            if let Some(said) = said {
                tx.try_send(said).expect("room");
            }
            rx
        };
        assert!(block_on(all_killed(Vec::new())));
        assert!(block_on(all_killed(vec![outcome(Some(Ok(())))])));
        let mixed = vec![
            outcome(Some(Err("lives".to_owned()))),
            outcome(Some(Ok(()))),
        ];
        assert!(!block_on(all_killed(mixed)));
        // Its thread went without a word.
        assert!(!block_on(all_killed(vec![outcome(None)])));
    }

    #[test]
    fn a_kill_with_no_target_or_a_foreign_name_runs_nothing() {
        let other = ["app-flatpak-org.other.Game-1.scope".to_owned()];
        for (user, unit, scopes) in [
            ("ruya-p1", None, &[][..]),
            ("ruya-p1", Some(KILL_UNIT), &other[..]),
            ("root", Some(KILL_UNIT), &[][..]),
        ] {
            let ran =
                super::thaw_and_kill(user, unit, KILL_APP, scopes, |args| panic!("ran {args:?}"));
            assert!(ran.is_err(), "{user} {unit:?} {scopes:?}");
        }
    }

    #[test]
    fn a_childs_command_names_only_its_scopes_never_the_parents_unit() {
        use super::{child_command, child_name, unit_name};
        let app = "com.valvesoftware.Steam";
        let game = vec!["app-flatpak-com.valvesoftware.Steam-1623993748.scope".to_owned()];
        for verb in [&["stop", "--no-block"][..], &["freeze"], &["thaw"]] {
            let args = child_command("ruya-p1", verb, app, &game).expect("child");
            let mut want: Vec<String> = [
                "systemctl",
                "--user",
                "--no-pager",
                "--machine=ruya-p1@.host",
            ]
            .map(str::to_owned)
            .to_vec();
            want.extend(verb.iter().map(|v| (*v).to_owned()));
            want.extend(game.iter().cloned());
            assert_eq!(args, want);
        }
        // No scope left: nothing of the child to reach, never the bare verb.
        assert!(child_command("ruya-p1", &["freeze"], app, &[]).is_err());
        // Never another app's scope.
        let other = vec!["app-flatpak-org.other.Game-1.scope".to_owned()];
        assert!(child_command("ruya-p1", &["stop"], app, &other).is_err());
        // The child's name is its parent's and the game's.
        let parent = unit_name("ruya-p1", app);
        assert_eq!(
            child_name(&parent, "70"),
            "ruya-app-ruya-p1-com.valvesoftware.Steam.service:steam-70"
        );
    }

    #[test]
    fn the_probe_runs_as_the_profile_user_with_its_answer_piped_back() {
        use super::steam_probe_command;
        let scope = "app-flatpak-com.valvesoftware.Steam-1623993748.scope";
        assert_eq!(
            steam_probe_command("ruya-p1", scope).expect("probe"),
            [
                "systemd-run",
                "--machine=ruya-p1@.host",
                "--user",
                "--pipe",
                "--wait",
                "--quiet",
                "--collect",
                "--no-ask-password",
                "--property=RuntimeMaxSec=3",
                "--",
                "/usr/bin/ruya-session",
                "steam-probe",
                scope,
            ]
        );
        assert!(steam_probe_command("root", scope).is_err());
        assert!(steam_probe_command("ruya-p1", "../x.scope").is_err());
    }

    #[test]
    fn the_kill_setup_helper_runs_as_the_profile_user_over_every_scope() {
        use super::kill_setup_command;
        let scopes = [
            "app-flatpak-org.example.App-1.scope".to_owned(),
            "app-flatpak-org.example.App-2.scope".to_owned(),
        ];
        assert_eq!(
            kill_setup_command("ruya-p1", &scopes).expect("kill-setup"),
            [
                "systemd-run",
                "--machine=ruya-p1@.host",
                "--user",
                "--wait",
                "--quiet",
                "--collect",
                "--no-ask-password",
                "--property=RuntimeMaxSec=3",
                "--",
                "/usr/bin/ruya-session",
                "kill-setup",
                &scopes[0],
                &scopes[1],
            ]
        );
        assert!(kill_setup_command("root", &scopes).is_err());
        assert!(kill_setup_command("ruya-p1", &[]).is_err());
        let bad = [scopes[0].clone(), "user.slice".to_owned()];
        assert!(kill_setup_command("ruya-p1", &bad).is_err());
    }

    #[test]
    fn the_steam_url_forwarder_is_steams_own_command_line_as_the_profile_user() {
        use super::steam_url_command;
        assert_eq!(
            steam_url_command("ruya-p1", "7670").expect("forwarder"),
            [
                "systemd-run",
                "--machine=ruya-p1@.host",
                "--user",
                "--wait",
                "--quiet",
                "--collect",
                "--no-ask-password",
                "--property=RuntimeMaxSec=30",
                "--setenv=FLATPAK_USER_DIR=/usr/share/ruyaos/flatpak/no-user",
                "--property=UnsetEnvironment=NOTIFY_SOCKET",
                "--",
                "flatpak",
                "run",
                "--system",
                "com.valvesoftware.Steam",
                "steam://rungameid/7670",
            ]
        );
        for user in ["root", "ruya-", "p1", "ruya-p1;x"] {
            assert!(steam_url_command(user, "70").is_err(), "{user}");
        }
        for appid in ["", "7a", "70 -x", "../70", "12345678901"] {
            assert!(steam_url_command("ruya-p1", appid).is_err(), "{appid}");
        }
    }

    #[test]
    fn the_profile_scan_runs_as_the_profile_user_hardened_and_bounded() {
        use super::profile_scan_command;
        let args = profile_scan_command("ruya-p2").expect("scan");
        let mut want: Vec<String> = [
            "systemd-run",
            "--machine=ruya-p2@.host",
            "--user",
            "--pipe",
            "--wait",
            "--quiet",
            "--collect",
            "--no-ask-password",
            "--property=RuntimeMaxSec=20",
        ]
        .map(str::to_owned)
        .to_vec();
        for p in [
            "MemoryMax=512M",
            "TasksMax=16",
            "NoNewPrivileges=yes",
            "PrivateNetwork=yes",
            "ProtectSystem=strict",
            "ProtectHome=read-only",
            "PrivateTmp=yes",
            "SystemCallFilter=@system-service",
            "SystemCallFilter=~@network-io",
            "MemoryDenyWriteExecute=yes",
            "LockPersonality=yes",
            "RestrictNamespaces=yes",
            "CapabilityBoundingSet=",
            "PrivatePIDs=yes",
            "ProtectControlGroups=yes",
            "TemporaryFileSystem=/dev/shm",
            "KillSignal=SIGKILL",
        ] {
            want.push(format!("--property={p}"));
        }
        want.extend(["--", "/usr/bin/ruya-library", "profile-scan"].map(str::to_owned));
        assert_eq!(args, want);
        for user in ["root", "ruya-", "p1", "ruya-p1;x"] {
            assert!(profile_scan_command(user).is_err(), "{user}");
        }
    }

    /// What the user manager on hardware taught (RUY-1102): a transient unit expands no
    /// specifier and refuses `RestrictAddressFamilies=none`, `ProtectSystem=strict` leaves the
    /// home writable without `ProtectHome=read-only`, and `~@network-io` narrows only an
    /// allow-list set before it.
    #[test]
    fn the_profile_scan_properties_are_ones_a_transient_unit_takes_and_holds() {
        use super::PROFILE_SCAN_PROPERTIES as P;
        for p in P {
            assert!(
                !p.contains('%'),
                "a specifier is not expanded in a transient unit: {p}"
            );
            assert!(
                !p.starts_with("RestrictAddressFamilies="),
                "refused or ambiguous over D-Bus: {p}"
            );
        }
        assert!(
            P.contains(&"ProtectHome=read-only"),
            "the home and /run/user stay writable"
        );
        let at = |want: &str| P.iter().position(|p| *p == want).expect(want);
        assert!(at("SystemCallFilter=@system-service") < at("SystemCallFilter=~@network-io"));
    }

    const SAVED: &str = "org.example.Racer";

    fn saves_run(kind: RunKind) -> Vec<String> {
        let (unit, app) = match kind {
            RunKind::List => (saves_list_unit(7), ""),
            _ => (saves_app_unit(SAVED), SAVED),
        };
        saves_run_command("ruya-p2", &unit, kind, app).expect("a run")
    }

    /// RUY-146: the property rows of 08 §4.1, whole and in order, for each kind of run.
    #[test]
    fn a_saves_run_has_exactly_the_sandbox_of_its_kind() {
        let home = "/var/home/ruya-p2";
        let state = [
            "StateDirectory=ruyaos/saves/org.example.Racer".to_owned(),
            "StateDirectoryMode=0700".to_owned(),
        ];
        let list = vec![
            // Where ruya-store removes them, too.
            format!("BindReadOnlyPaths=-{home}/{}", ruya_saves_format::APPS),
            format!("BindReadOnlyPaths=-{home}/{}", ruya_saves_format::STORES),
        ];
        let app = format!("BindReadOnlyPaths={home}/.var/app/org.example.Racer");
        let version = [vec![app], state.to_vec()].concat();
        let app_unit = "ruya-saves-app-org.example.Racer.service".to_owned();
        for (kind, unit, secs, row) in [
            (RunKind::List, saves_list_unit(7), 60, list),
            (RunKind::Version, app_unit.clone(), 120, version),
            (RunKind::Store, app_unit, 30, state.to_vec()),
        ] {
            let mut want: Vec<String> = [
                "systemd-run",
                "--machine=ruya-p2@.host",
                "--user",
                "--pipe",
                "--wait",
                "--quiet",
                "--collect",
                "--no-ask-password",
            ]
            .map(str::to_owned)
            .to_vec();
            want.push(format!("--unit={unit}"));
            want.push(format!("--property=RuntimeMaxSec={secs}"));
            for p in [
                "MemoryMax=512M",
                "TasksMax=16",
                "NoNewPrivileges=yes",
                "PrivateNetwork=yes",
                "ProtectSystem=strict",
                "PrivateTmp=yes",
                "SystemCallFilter=@system-service",
                "SystemCallFilter=~@network-io",
                "MemoryDenyWriteExecute=yes",
                "LockPersonality=yes",
                "RestrictNamespaces=yes",
                "CapabilityBoundingSet=",
                "PrivatePIDs=yes",
                "ProtectControlGroups=yes",
                "TemporaryFileSystem=/dev/shm",
                "KillSignal=SIGKILL",
                "ProtectHome=tmpfs",
                "InaccessiblePaths=/var/lib/ruyaos",
            ] {
                want.push(format!("--property={p}"));
            }
            want.extend(row.iter().map(|p| format!("--property={p}")));
            want.extend(["--", "/usr/libexec/ruya-saves-agent"].map(str::to_owned));
            assert_eq!(saves_run(kind), want, "{kind:?}");
        }
    }

    /// RUY-136: `ReadOnlyPaths=` of the home does nothing in a user manager, without a word; and nothing of a run may be
    /// written but its own store.
    #[test]
    fn a_saves_run_never_relies_on_read_only_paths_and_writes_its_store_alone() {
        for kind in [RunKind::List, RunKind::Version, RunKind::Store] {
            for arg in saves_run(kind) {
                for refused in ["ReadOnlyPaths=", "ReadWritePaths=", "BindPaths="] {
                    let property = arg.strip_prefix("--property=").unwrap_or_default();
                    assert!(!property.starts_with(refused), "{kind:?}: {arg}");
                }
                assert!(!arg.contains(['%', '{', '}']), "{kind:?}: {arg}");
            }
        }
        let writes = |kind| (saves_run(kind).iter()).any(|a| a.contains("StateDirectory="));
        assert!(!writes(RunKind::List));
    }

    #[test]
    fn a_saves_run_is_refused_for_anything_but_a_profile_and_an_app() {
        let unit = saves_app_unit(SAVED);
        for user in ["root", "ruya-", "p1", "ruya-p1;x", "ruya-p1 "] {
            assert!(saves_run_command(user, &unit, RunKind::Store, SAVED).is_err());
            assert!(list_saves_units_command(user).is_err(), "{user}");
            assert!(stop_saves_command(user, std::slice::from_ref(&unit)).is_err());
            assert!(saves_state_command(user, &unit).is_err(), "{user}");
        }
        for app in ["", "../x", "org.example.Racer /etc", "org.example.Racer:x"] {
            assert!(saves_run_command("ruya-p1", &unit, RunKind::Version, app).is_err());
            assert!(saves_run_command("ruya-p1", &unit, RunKind::Store, app).is_err());
        }
        assert!(saves_run_command("ruya-p1", &unit, RunKind::List, SAVED).is_err());
        for unit in [
            "",
            "ruya-saves-.service",
            "ruya-app-x.service",
            "ruya-saves-a b.service",
        ] {
            assert!(saves_run_command("ruya-p1", unit, RunKind::Store, SAVED).is_err());
            assert!(stop_saves_command("ruya-p1", &[unit.to_owned()]).is_err());
            assert!(saves_state_command("ruya-p1", unit).is_err(), "{unit}");
        }
        assert!(
            stop_saves_command("ruya-p1", &[]).is_err(),
            "never everything"
        );
    }

    #[test]
    fn the_saves_units_of_a_manager_are_listed_stopped_and_looked_at_by_name() {
        let machine = "--machine=ruya-p1@.host";
        assert_eq!(
            list_saves_units_command("ruya-p1").expect("list"),
            [
                "systemctl",
                "--user",
                "--no-pager",
                machine,
                "list-units",
                "--all",
                "--plain",
                "--no-legend",
                "ruya-saves-*.service"
            ]
        );
        let listing = "ruya-saves-app-org.a.B.service loaded active running x\n\
                       ruya-saves-list-12-3.service loaded active running x\nother.service loaded active running\n\n";
        let units = saves_units(listing);
        assert_eq!(
            units,
            [
                "ruya-saves-app-org.a.B.service",
                "ruya-saves-list-12-3.service"
            ]
        );
        let stop = stop_saves_command("ruya-p1", &units).expect("stop");
        assert_eq!(
            stop[..5],
            ["systemctl", "--user", "--no-pager", machine, "stop"]
        );
        assert_eq!(stop[5..], units);
        let state = saves_state_command("ruya-p1", &units[0]).expect("state");
        assert_eq!(
            state[4..],
            [
                "show",
                "--property=ActiveState",
                "--value",
                units[0].as_str()
            ]
        );
        for (state, works) in [
            ("active\n", true),
            ("activating", true),
            ("deactivating", true),
            ("inactive\n", false),
            ("failed", false),
            ("", false),
        ] {
            assert_eq!(saves_unit_works(state), works, "{state:?}");
        }
    }
}
