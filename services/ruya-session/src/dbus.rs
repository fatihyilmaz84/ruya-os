//! org.ruyaos.Session1 on D-Bus. Thin adapter: the rules live in `session.rs`. OS events arrive
//! over a channel (`forward`) and leave as signals; a timer kills apps that ignore `Stop`.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use async_channel::{Receiver, Sender};
use zbus::object_server::SignalEmitter;
use zbus::zvariant::{OwnedValue, Value};
use zbus::{interface, Connection, MatchRule, MessageStream};

use crate::directory::{profile_ids, ProfileDirectory, ProfileRow, ProfileSnapshot};
use crate::profile_scan::Trigger;
use crate::rom_play::{ask_play_with, RomLauncher};
use crate::runner_choice::{runner_args_from_library, ASK_LIMIT};
use crate::saves_runs::{Gate, Launching, STOP_WAIT};
use crate::session::{
    ExitReason, FrozenChange, Notice, RunningApp, Session, Status, StoppingNotice,
};
use crate::spawner::{all_killed, flatpak_app_version, KillOutcome, Listing, Spawner, UnitEvent};
use crate::steam_tool::STEAM_APP_ID;
use crate::usage::{DayRow, EndReason, SessionRecord, SystemZone, MAX_LIST};
use crate::usage_store::FileStore;
use crate::usage_tracker::{clear_route, may_read, Attention, ClearRoute, LiveApp, Tracker};
use ruya_bus::call::{ask_within, within};
use ruya_flatpak::installation_for;
use ruya_ids::{parse_item, valid_profile_id, ItemId};

pub const BUS_NAME: &str = "org.ruyaos.Session1";
pub const OBJECT_PATH: &str = "/org/ruyaos/Session1";

/// Chosen at runtime: the fake in `--session`, `systemd::SystemdSpawner` on the system bus.
pub type DynSpawner = Box<dyn Spawner + Send>;
pub type Shared = Arc<Mutex<Session<DynSpawner, ProfileSnapshot>>>;
/// The play ledger (T-247), shared by the interface and the event loop.
pub type SharedUsage = Arc<Mutex<Tracker<FileStore, SystemZone>>>;

/// How often (seconds) the usage data of deleted profiles is looked for.
const PURGE_EVERY_SECS: u64 = 60;

type Dict = HashMap<String, OwnedValue>;

pub(crate) fn lock(shared: &Shared) -> MutexGuard<'_, Session<DynSpawner, ProfileSnapshot>> {
    // A poisoned lock means a handler panicked; the registry is still consistent enough to serve.
    shared.lock().unwrap_or_else(|e| e.into_inner())
}

/// How long a `Launch` waits for the old instance of the same app to end after a `Stop` (T-340):
/// a game that quits, or one ended by `Kill`, and a moment for the unit to go. A stop that needs
/// the 30 s backstop (RUY-736) outlasts it: the answer is then "already-running".
pub const LAUNCH_WAIT: Duration = Duration::from_secs(8);

/// Waits (without holding the lock between looks) while `busy` holds, for at most `bound`. True
/// when it stopped holding in time.
async fn wait_while(
    session: &Shared,
    bound: Duration,
    busy: impl Fn(&Session<DynSpawner, ProfileSnapshot>) -> bool,
) -> bool {
    let start = Instant::now();
    while busy(&lock(session)) {
        if start.elapsed() >= bound {
            return false;
        }
        async_io::Timer::after(Duration::from_millis(50)).await;
    }
    true
}

/// Waits until no instance of `app_id` of `profile` is on its way out, for at most `bound`. True
/// when it is gone: the unit name is free and a launch can go on.
pub async fn wait_while_stopping(
    session: &Shared,
    app_id: &str,
    profile: &str,
    bound: Duration,
) -> bool {
    wait_while(session, bound, |s| s.is_stopping(app_id, profile)).await
}

/// No version of `app_id`'s saves is made from now on, until the answer is dropped; one that is being made is stopped
/// and waited for (`saves_runs::STOP_WAIT` at most).
async fn launching(gate: &Arc<Gate>, app_id: &str, profile: &str) -> Launching {
    let launching = gate.launching(profile, app_id);
    if !launching.wait(STOP_WAIT).await {
        eprintln!(
            "ruya-session: the version run of {app_id} is still there after {} s, the launch goes on",
            STOP_WAIT.as_secs()
        );
    }
    launching
}

/// A change of a running record to announce: it entered `stopping` (`AppStopping`, RUY-1235) or
/// its `frozen` changed (`FrozenChanged`).
#[derive(Debug, Clone, PartialEq, Eq)]
enum RecordSignal {
    Stopping(StoppingNotice),
    Frozen(FrozenChange),
}

/// What a stop (Stop, Kill, StopAll) announces, in the order it is sent: every entry into
/// `stopping` first, then the `frozen` changes (the thaws before the SIGTERMs). One connection
/// keeps that order on the bus, so the shell hears that an instance is stopping before the thaw
/// that would otherwise let it drop the instance's pads (RUY-1235, lead-53).
fn take_stop_signals(session: &mut Session<DynSpawner, ProfileSnapshot>) -> Vec<RecordSignal> {
    let stopping = session
        .take_stopping()
        .into_iter()
        .map(RecordSignal::Stopping);
    let frozen = session
        .take_frozen_changes()
        .into_iter()
        .map(RecordSignal::Frozen);
    stopping.chain(frozen).collect()
}

/// How long after its call Session1.Kill answers at the latest: before the shell's D-Bus call gives
/// up (Qt's 25 s). A kill itself is over sooner (`spawner::MANAGER_KILL_LIMIT` and the two after
/// it); this also holds when something else holds it up.
const KILL_ANSWER_LIMIT: Duration = Duration::from_secs(20);

/// What Session1.Kill answers: the core's `status`, or `Failed` when one of the `kills` it sent
/// did not work, or has not said so by `until`: something of the app may still live, and stays
/// `stopping`.
async fn kill_status(status: Status, kills: Vec<KillOutcome>, until: Instant) -> Status {
    let left = until.saturating_duration_since(Instant::now());
    match within(left, all_killed(kills)).await {
        Some(true) => status,
        Some(false) => Status::Failed,
        None => {
            eprintln!("ruya-session: a kill has not ended in time");
            Status::Failed
        }
    }
}

/// Sends `signals` in order.
async fn emit_record_signals(emitter: &SignalEmitter<'_>, signals: Vec<RecordSignal>) {
    for signal in signals {
        let (name, sent) = match signal {
            RecordSignal::Stopping(s) => (
                "AppStopping",
                SessionIface::app_stopping(emitter, s.instance, s.app_id).await,
            ),
            RecordSignal::Frozen(c) => (
                "FrozenChanged",
                SessionIface::frozen_changed(emitter, c.instance, c.frozen, c.frozen_by.to_owned())
                    .await,
            ),
        };
        if let Err(err) = sent {
            eprintln!("ruya-session: emitting {name} failed: {err}");
        }
    }
}

/// The system goes down (RUY-888, `shutdown.rs`): every app is stopped through the core's
/// `stop_all` (a frozen one thawed right before its SIGTERM), its signals are handed to `emit`
/// (`take_stop_signals`: every `AppStopping`, then the thaws' `FrozenChanged`), and this waits
/// until those apps have ended (`forward` takes their ends in), for at most `bound`. True when
/// they all ended in time.
#[cfg(any(target_os = "linux", test))]
async fn stop_all_and_wait<E, EFut>(session: &Shared, bound: Duration, emit: E) -> bool
where
    E: FnOnce(Vec<RecordSignal>) -> EFut,
    EFut: std::future::Future<Output = ()>,
{
    let (asked, signals) = {
        let mut session = lock(session);
        let asked = session.stop_all(Instant::now);
        (asked, take_stop_signals(&mut session))
    };
    emit(signals).await;
    eprintln!(
        "ruya-session: the system goes down, stopping every app first: {} running",
        asked.len()
    );
    for (unit, status) in &asked {
        if *status != Status::Ok {
            eprintln!(
                "ruya-session: stopping {unit} before the shutdown: {}",
                status.as_str()
            );
        }
    }
    let units: Vec<String> = asked.into_iter().map(|(unit, _)| unit).collect();
    let ended = wait_while(session, bound, |s| s.any_left(&units)).await;
    if ended {
        eprintln!("ruya-session: every app has ended, the shutdown may go on");
    } else {
        eprintln!(
            "ruya-session: an app is still there after {} s, the shutdown goes on",
            bound.as_secs()
        );
    }
    ended
}

/// One of logind's delay locks (`delay_lock::DelayLock`) over `delay_lock::follow_delay_lock`: it
/// subscribes to the lock's `Prepare...` signal, then takes the lock with `Inhibit(what,
/// "RuyaOS session", why, "delay")`; at `true` it runs `started` and then closes the lock's file
/// descriptor, which lets logind go on (logind waits at most `InhibitDelayMaxSec`, 40 s in the
/// image's `logind.conf.d/50-ruyaos-inhibit-delay.conf`); at `false` it runs `ended` and takes the
/// lock again. Runs until the bus closes.
#[cfg(target_os = "linux")]
async fn watch_delay_lock<S, SF, E>(
    connection: &Connection,
    kind: crate::delay_lock::DelayLock,
    started: S,
    ended: E,
) where
    S: Fn() -> SF,
    SF: std::future::Future<Output = ()>,
    E: Fn(),
{
    use crate::delay_lock::{follow_delay_lock, INHIBIT_WHO};
    const LOGIND_NAME: &str = "org.freedesktop.login1";
    const LOGIND_PATH: &str = "/org/freedesktop/login1";
    const LOGIND_MANAGER: &str = "org.freedesktop.login1.Manager";
    let rule = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(LOGIND_NAME)
        .and_then(|b| b.path(LOGIND_PATH))
        .and_then(|b| b.interface(LOGIND_MANAGER))
        .and_then(|b| b.member(kind.signal))
        .map(|b| b.build());
    // Subscribed before the lock is taken, so a shutdown or sleep that starts in between is not
    // missed.
    let stream = match rule {
        Ok(rule) => MessageStream::for_match_rule(rule, connection, None).await,
        Err(err) => Err(err),
    };
    let stream = match stream {
        Ok(s) => s,
        Err(err) => {
            return eprintln!(
                "ruya-session: cannot follow logind's {}: {err}",
                kind.signal
            );
        }
    };
    let signals = futures_lite::StreamExt::filter_map(stream, |msg| {
        match msg.and_then(|m| m.body().deserialize::<bool>()) {
            Ok(start) => Some(start),
            Err(err) => {
                eprintln!("ruya-session: unreadable {}: {err}", kind.signal);
                None
            }
        }
    });
    let take = || async {
        let reply = connection
            .call_method(
                Some(LOGIND_NAME),
                LOGIND_PATH,
                Some(LOGIND_MANAGER),
                "Inhibit",
                &(kind.what, INHIBIT_WHO, kind.why, "delay"),
            )
            .await;
        match reply.and_then(|m| m.body().deserialize::<zbus::zvariant::OwnedFd>()) {
            Ok(fd) => {
                eprintln!("ruya-session: holding logind's {} delay lock", kind.what);
                Some(fd)
            }
            Err(err) => {
                eprintln!(
                    "ruya-session: no {} delay lock from logind: {err}",
                    kind.what
                );
                None
            }
        }
    };
    follow_delay_lock(take, signals, started, ended).await;
    eprintln!(
        "ruya-session: the bus closed, logind's {} is not followed",
        kind.signal
    );
}

/// The system goes down (RUY-888): the shutdown lock (`delay_lock::SHUTDOWN`) makes logind wait,
/// after `PrepareForShutdown(true)` and before it queues the shutdown, until this service has
/// stopped every app (`stop_all_and_wait`). Nothing has stopped yet then: the compositor, the
/// profiles' user managers and the `--machine=` bridges to them still run, and new jobs are still
/// allowed. Runs until the bus closes.
#[cfg(target_os = "linux")]
pub async fn watch_shutdown(connection: Connection, session: Shared) {
    use crate::shutdown::STOP_ALL_WAIT;
    let stop_all = || async {
        let emit = |signals: Vec<RecordSignal>| async {
            if let Ok(iface) = connection
                .object_server()
                .interface::<_, SessionIface>(OBJECT_PATH)
                .await
            {
                emit_record_signals(iface.signal_emitter(), signals).await;
            }
        };
        stop_all_and_wait(&session, STOP_ALL_WAIT, emit).await;
    };
    watch_delay_lock(&connection, crate::delay_lock::SHUTDOWN, stop_all, || ()).await;
}

/// The system sleeps (ADR-051): the sleep lock (`delay_lock::SLEEP`) makes logind wait, after
/// `PrepareForSleep(true)`, until every app is frozen (`freeze_for_sleep`, in the freezer's turn);
/// at `PrepareForSleep(false)` Thaw and the launches are served again and nothing is thawed
/// (`Session::sleep_ended`). Runs until the bus closes.
#[cfg(target_os = "linux")]
pub async fn watch_sleep(connection: Connection, session: Shared, turn: FreezerTurn) {
    let started = || async {
        let emit = |changes: Vec<FrozenChange>| async {
            if let Ok(iface) = connection
                .object_server()
                .interface::<_, SessionIface>(OBJECT_PATH)
                .await
            {
                emit_frozen(iface.signal_emitter(), changes).await;
            }
        };
        freeze_for_sleep(&session, &turn, emit).await;
    };
    let ended = || {
        lock(&session).sleep_ended();
        eprintln!("ruya-session: the system woke up, what the sleep froze stays frozen until it is resumed");
    };
    watch_delay_lock(&connection, crate::delay_lock::SLEEP, started, ended).await;
}

/// The system is going to sleep (ADR-051): in the freezer's turn (after the Freeze and Thaw calls
/// that came first), every app is frozen (`Session::sleep_started`), and the `frozen` changes are
/// handed to `emit` while the turn is still held (RUY-570), so they are on the bus before the
/// lock is released and before any Thaw served next. Logs the count and each failure.
#[cfg(any(target_os = "linux", test))]
async fn freeze_for_sleep<E, EFut>(session: &Shared, turn: &FreezerTurn, emit: E)
where
    E: FnOnce(Vec<FrozenChange>) -> EFut,
    EFut: std::future::Future<Output = ()>,
{
    let _turn = turn.lock().await;
    let (asked, changes) = {
        let mut session = lock(session);
        let asked = session.sleep_started(Instant::now());
        (asked, session.take_frozen_changes())
    };
    eprintln!(
        "ruya-session: the system sleeps, every app is frozen first: {} running",
        asked.len()
    );
    for (unit, status) in &asked {
        if *status != Status::Ok {
            eprintln!(
                "ruya-session: freezing {unit} before the sleep: {}, it runs on",
                status.as_str()
            );
        }
    }
    if !changes.is_empty() {
        emit(changes).await;
    }
}

fn unix_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
}

pub fn running_dict(app: RunningApp) -> Dict {
    [
        ("instance", Value::from(app.instance)),
        ("app_id", Value::from(app.app_id)),
        ("item", Value::from(app.item)),
        ("parent", Value::from(app.parent)),
        ("profile", Value::from(app.profile)),
        ("started", Value::from(app.started)),
        ("state", Value::from(app.state.as_str())),
        ("frozen", Value::from(app.frozen)),
        ("frozen_by", Value::from(app.frozen_by)),
    ]
    .into_iter()
    .filter_map(|(k, v)| OwnedValue::try_from(v).ok().map(|v| (k.to_owned(), v)))
    .collect()
}

/// The profile ids `Profiles1` knows. The profile store itself is root-only and holds PIN
/// hashes, so this service asks the owner of that data instead of reading it.
pub async fn fetch_profile_ids(connection: &Connection) -> zbus::Result<Vec<String>> {
    let reply = connection
        .call_method(
            Some("org.ruyaos.Profiles1"),
            "/org/ruyaos/Profiles1",
            Some("org.ruyaos.Profiles1"),
            "ListProfiles",
            &(),
        )
        .await?;
    let rows: Vec<ProfileRow> = reply.body().deserialize()?;
    Ok(profile_ids(rows))
}

/// How often a start-up adoption that did not see everything is tried again, and how many times
/// (a minute in all): the system is still starting, a profile's manager is not up yet (RUY-23).
pub const ADOPT_RETRY: Duration = Duration::from_secs(2);
pub const ADOPT_TRIES: u32 = 30;

/// Start-up, before the bus name is taken: the apps that kept running through a restart of this
/// service become instances again (T-290), and the play ledger takes their open runs over
/// instead of ending them. In system mode the profile list is asked first so that the units of
/// a profile that no longer exists can be stopped; when it cannot be read nothing is stopped.
/// True when everything was seen; false asks for `adopt_late` (a listing failed, or the profile
/// list could not be read).
pub async fn adopt_running(
    connection: &Connection,
    session: &Shared,
    usage: &SharedUsage,
    system: bool,
) -> bool {
    let (known, ids) = read_profiles(connection, system).await;
    if let Some(ids) = ids {
        lock(session).directory_mut().set(ids);
    }
    let (adopted, listed_all) = adopt_pass(session, known).await;
    let live: Vec<LiveApp> = adopted.iter().map(live_app).collect();
    if !live.is_empty() {
        eprintln!("ruya-session: {} app(s) kept running", live.len());
    }
    let settled = known && listed_all;
    // Not everything was seen: the leftover of an app that comes later stays open for it.
    let recovered = usage_lock(usage).recover_with(unix_now(), &live, Instant::now(), settled);
    if !recovered.is_empty() {
        eprintln!("ruya-session: recovered play sessions of {recovered:?}");
    }
    settled
}

fn live_app(a: &RunningApp) -> LiveApp {
    LiveApp {
        version: flatpak_app_version(installation_for(&a.app_id).root(), &a.app_id),
        instance: a.instance.clone(),
        profile: a.profile.clone(),
        app_id: a.app_id.clone(),
        item: a.item.clone(),
        started: a.started,
    }
}

/// One adoption pass: the units are listed on a thread of their own with the session unlocked
/// (`loginctl` and a `systemctl` per profile may take seconds, and a `Session1` call must not
/// wait for them), then the lock is taken to merge the answer. Returns the apps taken over by
/// this pass and whether the listing saw everything (RUY-621).
pub async fn adopt_pass(session: &Shared, profiles_known: bool) -> (Vec<RunningApp>, bool) {
    let lister = lock(session).adopt_lister();
    let (tx, rx) = async_channel::bounded(1);
    let spawned = std::thread::Builder::new()
        .name("adopt".to_owned())
        .spawn(move || {
            let _ = tx.send_blocking(lister());
        });
    let listing = match spawned {
        Ok(_) => rx.recv().await.unwrap_or_default(),
        Err(err) => {
            eprintln!("ruya-session: cannot list the running apps: {err}");
            Listing::default()
        }
    };
    let mut s = lock(session);
    let adopted = s.adopt_listed(listing, unix_now(), Instant::now(), profiles_known);
    (adopted, s.adoption_complete())
}

/// The profile ids (system mode), and whether the directory is current.
async fn read_profiles(connection: &Connection, system: bool) -> (bool, Option<Vec<String>>) {
    if !system {
        return (true, None);
    }
    match fetch_profile_ids(connection).await {
        Ok(ids) => (true, Some(ids)),
        Err(err) => {
            eprintln!("ruya-session: Profiles1 not readable, no unit is stopped: {err}");
            (false, None)
        }
    }
}

/// After a start-up adoption that did not see everything: tries again every `ADOPT_RETRY` (up to
/// `ADOPT_TRIES` times) until the profile list can be read and every manager answered, and takes
/// over what runs there now. An app found this way takes over its kept open play run (a leftover
/// heartbeat) or starts one; the leftovers nobody took end when the adoption is over. Runs beside
/// `forward`.
pub async fn adopt_late(
    connection: &Connection,
    session: &Shared,
    usage: &SharedUsage,
    system: bool,
    settled: bool,
) {
    if settled {
        return;
    }
    for _ in 0..ADOPT_TRIES {
        async_io::Timer::after(ADOPT_RETRY).await;
        let (known, ids) = read_profiles(connection, system).await;
        if let Some(ids) = ids {
            lock(session).directory_mut().set(ids);
        }
        let (late, listed_all) = adopt_pass(session, known).await;
        // The play runs first: no await (and no end of an app) comes between the merge and them.
        for app in &late {
            eprintln!("ruya-session: adopted {} late", app.instance);
            // Its leftover heartbeat, if one was kept open, goes on as one run.
            usage_lock(usage).adopt_late(&live_app(app), Instant::now());
        }
        for app in &late {
            // The shell may be connected already: it hears of the app as of one that started.
            let sent = async {
                let iface = connection
                    .object_server()
                    .interface::<_, SessionIface>(OBJECT_PATH)
                    .await?;
                SessionIface::app_started(
                    iface.signal_emitter(),
                    app.instance.clone(),
                    app.app_id.clone(),
                )
                .await
            }
            .await;
            if let Err(err) = sent {
                eprintln!("ruya-session: emitting a signal failed: {err}");
            }
        }
        if known && listed_all {
            settle_leftovers(usage);
            return;
        }
    }
    eprintln!("ruya-session: gave up looking for apps that kept running");
    settle_leftovers(usage);
}

/// The adoption is over: the runs no app came back for end as crashed at their last heartbeat.
fn settle_leftovers(usage: &SharedUsage) {
    let recovered = usage_lock(usage).settle(unix_now());
    if !recovered.is_empty() {
        eprintln!("ruya-session: recovered play sessions of {recovered:?}");
    }
}

fn usage_lock(shared: &SharedUsage) -> MutexGuard<'_, Tracker<FileStore, SystemZone>> {
    shared.lock().unwrap_or_else(|e| e.into_inner())
}

/// The active profile id (`""` when locked), asked of `Profiles1`.
async fn fetch_active_profile(connection: &Connection) -> zbus::Result<String> {
    let proxy = zbus::Proxy::new(
        connection,
        "org.ruyaos.Profiles1",
        "/org/ruyaos/Profiles1",
        "org.ruyaos.Profiles1",
    )
    .await?;
    proxy.get_property::<String>("ActiveProfile").await
}

/// How long the signed-in profile is waited for: a hung ruya-profiles must not hold up a call's
/// answer, the freezer's turn or the event pump.
const PROFILE_LIMIT: Duration = Duration::from_secs(2);
/// When `watch_active_profile` asks again after a read that failed, each time after the one before. The
/// next signal of Profiles1 begins the series again.
const PROFILE_RETRIES: [Duration; 5] = [
    Duration::from_secs(1),
    Duration::from_secs(2),
    Duration::from_secs(4),
    Duration::from_secs(8),
    Duration::from_secs(16),
];

/// `fetch_active_profile` within `PROFILE_LIMIT`; `None` when it cannot be read (logged).
async fn read_active_profile(connection: &Connection) -> Option<String> {
    ask_within(PROFILE_LIMIT, fetch_active_profile(connection))
        .await
        .map_err(|err| eprintln!("ruya-session: Profiles1 ActiveProfile not readable: {err}"))
        .ok()
}

/// `Profiles1.VerifyAdmin`: (status, attempts left, retry after seconds).
async fn verify_admin(
    connection: &Connection,
    admin_id: &str,
    admin_pin: &str,
) -> zbus::Result<(String, u32, u32)> {
    let reply = connection
        .call_method(
            Some("org.ruyaos.Profiles1"),
            "/org/ruyaos/Profiles1",
            Some("org.ruyaos.Profiles1"),
            "VerifyAdmin",
            &(admin_id, admin_pin),
        )
        .await?;
    reply.body().deserialize()
}

fn dict_of<const N: usize>(pairs: [(&str, Value<'_>); N]) -> Dict {
    pairs
        .into_iter()
        .filter_map(|(k, v)| OwnedValue::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

pub fn session_dict(s: SessionRecord) -> Dict {
    // The local day it began on, for the shell's grouping by day.
    let day = s
        .days
        .first()
        .map_or_else(String::new, |d| crate::usage::format_day(d.0));
    dict_of([
        ("day", Value::from(day)),
        ("app_id", Value::from(s.app_id)),
        ("item", Value::from(s.item)),
        ("app_version", Value::from(s.app_version)),
        ("start", Value::from(s.start)),
        ("end", Value::from(s.end)),
        ("foreground_seconds", Value::from(s.foreground_seconds)),
        ("exit_reason", Value::from(s.reason.as_str())),
        ("open", Value::from(s.open)),
    ])
}

pub fn row_dict(r: DayRow) -> Dict {
    dict_of([
        ("app_id", Value::from(r.app_id)),
        ("item", Value::from(r.item)),
        ("day", Value::from(crate::usage::format_day(r.day))),
        ("seconds", Value::from(r.seconds)),
        ("sessions", Value::from(r.sessions)),
        ("longest", Value::from(r.longest)),
        ("first", Value::from(r.first)),
        ("last", Value::from(r.last)),
    ])
}

pub struct SessionIface {
    session: Shared,
    usage: SharedUsage,
    /// System mode: ask `Profiles1` before each launch and who is active before a read or a
    /// clear; `--session` keeps its fixed list and trusts the caller.
    system: bool,
    /// Freeze and Thaw take turns in the order they arrive (T-457): each call awaits
    /// `Profiles1` before it acts, so without this a quick Thaw could be served before the
    /// Freeze sent ahead of it and leave the game frozen. The freeze of a profile that leaves
    /// (`watch_active_profile`, T-165) takes the same turns.
    freezer_turn: FreezerTurn,
    /// Every `Launch` and `LaunchItem` (a Flatpak app, a Steam game, a ROM) takes this turn from
    /// its checks through its spawn (RUY-1414): a second launch of the same app sees the first
    /// one's run and is "already-running".
    launch_turn: LaunchTurn,
    /// Keeps the saves agent from reading an app that starts (RUY-146); none in `--session`.
    saves: Option<Arc<Gate>>,
}

/// The turns of the freezer, shared by `SessionIface` and `watch_active_profile`.
pub type FreezerTurn = Arc<async_lock::Mutex<()>>;
/// The launch turn (`SessionIface::launch_turn`).
pub type LaunchTurn = Arc<async_lock::Mutex<()>>;

impl SessionIface {
    pub fn new(session: Shared, usage: SharedUsage, system: bool) -> Self {
        SessionIface {
            session,
            usage,
            system,
            freezer_turn: Arc::new(async_lock::Mutex::new(())),
            launch_turn: Arc::new(async_lock::Mutex::new(())),
            saves: None,
        }
    }

    /// Every launch goes through `gate`: the saves agent makes no version of an app that starts.
    pub fn with_saves(mut self, gate: Arc<Gate>) -> Self {
        self.saves = Some(gate);
        self
    }

    /// The freezer's turns, for `watch_active_profile`.
    pub fn freezer_turn(&self) -> FreezerTurn {
        self.freezer_turn.clone()
    }

    /// `Ok(None)` in development mode (no check), `Ok(Some(active))` otherwise.
    async fn active(&self, connection: &Connection) -> Result<Option<String>, ()> {
        if !self.system {
            return Ok(None);
        }
        read_active_profile(connection).await.map(Some).ok_or(())
    }

    /// Freeze or Thaw (T-457): the signed-in profile is asked of `Profiles1` (system mode), then the
    /// core decides, and the `frozen` changes are announced.
    async fn freezer(
        &self,
        instance: &str,
        freeze: bool,
        connection: &Connection,
        emitter: &SignalEmitter<'_>,
    ) -> String {
        // Taken before the first await: a call that arrived first gets its turn first.
        let _turn = self.freezer_turn.lock().await;
        let Ok(active) = self.active(connection).await else {
            return "failed".to_owned();
        };
        let (status, changes) = {
            let mut session = lock(&self.session);
            let status = if freeze {
                session.freeze(instance, active.as_deref(), Instant::now())
            } else {
                session.thaw(instance, active.as_deref(), Instant::now())
            };
            (status, session.take_frozen_changes())
        };
        emit_frozen(emitter, changes).await;
        status.as_str().to_owned()
    }

    /// What every launch does before the core decides: the profiles are read again (system
    /// mode; `Err` when they cannot be, the call's "failed"), and a launch right after a `Stop` of
    /// `app_id` (the app itself, or Steam for a Steam game) waits for the old unit instead of
    /// failing on its name. The version run of its saves is stopped and waited for as well, and none
    /// begins until the answer is dropped: keep it until the core has the instance.
    async fn before_launch(
        &self,
        app_id: &str,
        profile: &str,
        connection: &Connection,
    ) -> Result<Option<Launching>, ()> {
        if self.system {
            match fetch_profile_ids(connection).await {
                Ok(ids) => lock(&self.session).directory_mut().set(ids),
                Err(err) => {
                    eprintln!("ruya-session: Profiles1 not readable: {err}");
                    return Err(());
                }
            }
        }
        wait_while_stopping(&self.session, app_id, profile, LAUNCH_WAIT).await;
        Ok(match &self.saves {
            Some(gate) => Some(launching(gate, app_id, profile).await),
            None => None,
        })
    }

    /// `before_launch`, then the launch arguments: a .play game's runner choice, asked of
    /// Library1 before the lock is taken (a slow answer holds up this call only, and never fails
    /// the launch, RUY-904). `Err` is the call's "failed".
    async fn ready_to_launch(
        &self,
        app_id: &str,
        profile: &str,
        connection: &Connection,
    ) -> Result<(Vec<String>, Option<Launching>), ()> {
        let launching = self.before_launch(app_id, profile, connection).await?;
        let args = if self.system {
            runner_args_from_library(connection, profile, app_id).await
        } else {
            Vec::new()
        };
        Ok((args, launching))
    }

    /// `Launch(app_id, profile)`, and `LaunchItem` of a Flatpak item: the one launch path
    /// (RUY-1051).
    async fn launch_app(
        &self,
        app_id: &str,
        profile: &str,
        connection: &Connection,
    ) -> (String, String) {
        let ready = self.ready_to_launch(app_id, profile, connection).await;
        let Ok((launch_args, _launching)) = ready else {
            return ("failed".to_owned(), String::new());
        };
        let _turn = self.launch_turn.lock().await;
        let (status, instance) =
            lock(&self.session).launch(app_id, profile, unix_now(), &launch_args);
        (status.as_str().to_owned(), instance)
    }

    /// `LaunchItem` of the ROM entry `entry` (ADR-048 A13.3, RUY-1414): the app the player chose in
    /// Library1, its record `rom:<entry>`; the ROM is granted with its launch record once the run
    /// is identified (`lifecycle.rs`, RUY-1455).
    async fn launch_rom(
        &self,
        entry: &str,
        profile: &str,
        connection: &Connection,
    ) -> (String, String) {
        if !valid_profile_id(profile) {
            return ("invalid".to_owned(), String::new());
        }
        // Held until the launch is over.
        let launching = Mutex::new(None);
        let launching = &launching;
        let launcher = RomLauncher {
            session: &self.session,
            turn: &self.launch_turn,
            limit: ASK_LIMIT,
        };
        let (status, instance) = launcher
            .launch(
                entry,
                profile,
                unix_now(),
                |item| async move { ask_play_with(connection, profile, &item).await },
                |app| async move {
                    let (args, starts) = self.ready_to_launch(&app, profile, connection).await?;
                    *launching.lock().unwrap_or_else(|e| e.into_inner()) = starts;
                    Ok(args)
                },
            )
            .await;
        (status.as_str().to_owned(), instance)
    }

    /// The status for a read of `profile`'s history, or `None` when it is allowed.
    async fn read_gate(&self, profile: &str, connection: &Connection) -> Option<&'static str> {
        if !valid_profile_id(profile) {
            return Some("invalid");
        }
        match self.active(connection).await {
            Err(()) => Some("failed"),
            Ok(active) if !may_read(profile, active.as_deref()) => Some("not-allowed"),
            Ok(_) => None,
        }
    }
}

#[interface(name = "org.ruyaos.Session1")]
impl SessionIface {
    async fn launch(
        &self,
        app_id: &str,
        profile: &str,
        #[zbus(connection)] connection: &Connection,
    ) -> (String, String) {
        self.launch_app(app_id, profile, connection).await
    }

    /// ADR-041 point 3: a Flatpak item is `Launch`; a Steam game is the core's
    /// `launch_steam_game` (RUY-1067), after the same preamble with Steam's app id; a ROM is
    /// played by the app the player chose for it (ADR-048 A13.3, `launch_rom`).
    async fn launch_item(
        &self,
        item: &str,
        profile: &str,
        #[zbus(connection)] connection: &Connection,
    ) -> (String, String) {
        match parse_item(item) {
            Some(ItemId::Flatpak(app_id)) => self.launch_app(app_id, profile, connection).await,
            Some(ItemId::Steam(appid)) => {
                let ready = self.before_launch(STEAM_APP_ID, profile, connection).await;
                let Ok(_launching) = ready else {
                    return ("failed".to_owned(), String::new());
                };
                let _turn = self.launch_turn.lock().await;
                let (status, instance) = lock(&self.session).launch_steam_game(
                    appid,
                    profile,
                    unix_now(),
                    Instant::now(),
                );
                (status.as_str().to_owned(), instance)
            }
            Some(ItemId::Rom(entry)) => self.launch_rom(entry, profile, connection).await,
            None => ("invalid".to_owned(), String::new()),
        }
    }

    async fn stop(
        &self,
        instance: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let (status, signals) = {
            let mut session = lock(&self.session);
            let status = session.stop(instance, Instant::now);
            (status, take_stop_signals(&mut session))
        };
        emit_record_signals(&emitter, signals).await;
        status.as_str().to_owned()
    }

    /// Force quit (RUY-736): the signed-in profile is asked of `Profiles1` (system mode), then the
    /// core sends the kill, and `AppStopping` goes out for each instance it put in `stopping`. The
    /// answer waits for the kill itself, without the session lock and until `KILL_ANSWER_LIMIT`:
    /// "ok" only when it was carried out (RUY-2311). AppExited "killed" follows when the run has
    /// ended.
    async fn kill(
        &self,
        instance: &str,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let until = Instant::now() + KILL_ANSWER_LIMIT;
        let Ok(active) = self.active(connection).await else {
            return "failed".to_owned();
        };
        let (status, signals, kills) = {
            let mut session = lock(&self.session);
            let status = session.kill(instance, active.as_deref(), Instant::now);
            (
                status,
                take_stop_signals(&mut session),
                session.take_kills(),
            )
        };
        emit_record_signals(&emitter, signals).await;
        kill_status(status, kills, until).await.as_str().to_owned()
    }

    async fn freeze(
        &self,
        instance: &str,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        self.freezer(instance, true, connection, &emitter).await
    }

    async fn thaw(
        &self,
        instance: &str,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        self.freezer(instance, false, connection, &emitter).await
    }

    fn instance_of_pid(&self, pid: u32) -> (String, String) {
        let (status, instance) = lock(&self.session).instance_of_pid(pid);
        (status.as_str().to_owned(), instance)
    }

    fn list_running(&self) -> Vec<Dict> {
        lock(&self.session)
            .list()
            .into_iter()
            .map(running_dict)
            .collect()
    }

    async fn report_presence(&self, profile: &str, instance: &str, attention: &str) -> String {
        let Some(attention) = Attention::parse(attention) else {
            return "invalid".to_owned();
        };
        if !profile.is_empty() && !valid_profile_id(profile) {
            return "invalid".to_owned();
        }
        usage_lock(&self.usage).presence(
            profile,
            Some(instance),
            attention,
            Instant::now(),
            unix_now(),
        );
        "ok".to_owned()
    }

    async fn list_sessions(
        &self,
        profile: &str,
        since: i64,
        limit: u32,
        #[zbus(connection)] connection: &Connection,
    ) -> (String, Vec<Dict>) {
        if let Some(status) = self.read_gate(profile, connection).await {
            return (status.to_owned(), Vec::new());
        }
        let limit = usize::try_from(limit).unwrap_or(MAX_LIST);
        match usage_lock(&self.usage).list(profile, since, limit, unix_now()) {
            Ok(list) => (
                "ok".to_owned(),
                list.into_iter().map(session_dict).collect(),
            ),
            Err(_) => ("failed".to_owned(), Vec::new()),
        }
    }

    async fn get_totals(
        &self,
        profile: &str,
        from: &str,
        to: &str,
        #[zbus(connection)] connection: &Connection,
    ) -> (String, String, Vec<Dict>) {
        if let Some(status) = self.read_gate(profile, connection).await {
            return (status.to_owned(), String::new(), Vec::new());
        }
        match usage_lock(&self.usage).totals(profile, from, to, unix_now()) {
            Ok((today, rows)) => (
                "ok".to_owned(),
                today,
                rows.into_iter().map(row_dict).collect(),
            ),
            Err(e) if e == "invalid" => ("invalid".to_owned(), String::new(), Vec::new()),
            Err(_) => ("failed".to_owned(), String::new(), Vec::new()),
        }
    }

    async fn get_last_played(
        &self,
        profile: &str,
        #[zbus(connection)] connection: &Connection,
    ) -> (String, HashMap<String, i64>) {
        if let Some(status) = self.read_gate(profile, connection).await {
            return (status.to_owned(), HashMap::new());
        }
        match usage_lock(&self.usage).last_played(profile, unix_now()) {
            Ok(times) => ("ok".to_owned(), times),
            Err(_) => ("failed".to_owned(), HashMap::new()),
        }
    }

    async fn clear_history(
        &self,
        profile: &str,
        admin_id: &str,
        admin_pin: &str,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> (String, u32, u32) {
        let refuse = |status: &str| (status.to_owned(), 0, 0);
        if !valid_profile_id(profile) {
            return refuse("invalid");
        }
        let Ok(active) = self.active(connection).await else {
            return refuse("failed");
        };
        match clear_route(profile, active.as_deref(), admin_id) {
            ClearRoute::NotAllowed => return refuse("not-allowed"),
            ClearRoute::Own => {}
            ClearRoute::Admin => {
                if !valid_profile_id(admin_id) {
                    return refuse("invalid");
                }
                if self.system {
                    match fetch_profile_ids(connection).await {
                        Ok(ids) => lock(&self.session).directory_mut().set(ids),
                        Err(_) => return refuse("failed"),
                    }
                }
                if lock(&self.session)
                    .directory_mut()
                    .unix_user(profile)
                    .is_none()
                {
                    return refuse("unknown-profile");
                }
                match verify_admin(connection, admin_id, admin_pin).await {
                    Ok((status, _, _)) if status == "ok" => {}
                    Ok((status, left, retry)) => {
                        return match status.as_str() {
                            "wrong-pin" | "locked-out" | "not-allowed" | "invalid" => {
                                (status, left, retry)
                            }
                            _ => refuse("failed"),
                        };
                    }
                    Err(err) => {
                        eprintln!("ruya-session: VerifyAdmin failed: {err}");
                        return refuse("failed");
                    }
                }
            }
        }
        usage_lock(&self.usage).clear(profile, unix_now());
        let _ = Self::usage_changed(&emitter, profile.to_owned()).await;
        ("ok".to_owned(), 0, 0)
    }

    #[zbus(signal)]
    async fn frozen_changed(
        emitter: &SignalEmitter<'_>,
        instance: String,
        frozen: bool,
        frozen_by: String,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn usage_changed(emitter: &SignalEmitter<'_>, profile: String) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn app_started(
        emitter: &SignalEmitter<'_>,
        instance: String,
        app_id: String,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn app_stopping(
        emitter: &SignalEmitter<'_>,
        instance: String,
        app_id: String,
    ) -> zbus::Result<()>;

    /// Why a `.play` app could not start (ADR-060): directly before its `AppExited`
    /// "launch-failed", from the same notice (`deliver`).
    #[zbus(signal)]
    async fn launch_failed(
        emitter: &SignalEmitter<'_>,
        instance: String,
        app_id: String,
        code: String,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn app_exited(
        emitter: &SignalEmitter<'_>,
        instance: String,
        app_id: String,
        exit_code: i32,
        reason: String,
    ) -> zbus::Result<()>;
}

/// Sends `FrozenChanged` for each change, in order.
async fn emit_frozen(emitter: &SignalEmitter<'_>, changes: Vec<FrozenChange>) {
    let signals = changes.into_iter().map(RecordSignal::Frozen).collect();
    emit_record_signals(emitter, signals).await;
}

const PROFILES_NAME: &str = "org.ruyaos.Profiles1";

/// The bus's `NameOwnerChanged` of the well-known name `name`: the one rule this service follows
/// another service's (re)start with (Profiles1, Library1, Platform1).
pub fn owner_rule(name: &'static str) -> zbus::Result<MatchRule<'static>> {
    MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .and_then(|b| b.member("NameOwnerChanged"))
        .and_then(|b| b.arg(0, name))
        .map(|b| b.build())
}

/// Follows the signed-in profile (T-165, ADR-004): on every `PropertiesChanged` of `Profiles1` and
/// every change of its owner (a restart of that service), `ActiveProfile` is read again and, when
/// it changed, the apps of the profile that left are frozen (`Session::profile_changed`) and
/// announced (`FrozenChanged`). This covers a switch from the Hub or the picker, a sign-out and
/// the idle lock alike. The signal is only the trigger: the value is read in the freezer's turn
/// (`follow_active`), and again after `PROFILE_RETRIES` while it cannot be, outside the turn. Every
/// change, the first value included, also goes to the Steam reader's planner (`scans`, RUY-1056) and to the
/// saves agent's gate (`saves`, RUY-146), before anything is frozen. Runs forever.
pub async fn watch_active_profile(
    connection: Connection,
    session: Shared,
    turn: FreezerTurn,
    scans: Option<Sender<Trigger>>,
    saves: Option<Arc<Gate>>,
) {
    let signals = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(PROFILES_NAME)
        .and_then(|b| b.path("/org/ruyaos/Profiles1"))
        .and_then(|b| b.interface("org.freedesktop.DBus.Properties"))
        .and_then(|b| b.member("PropertiesChanged"))
        .map(|b| b.build());
    let owner = owner_rule(PROFILES_NAME);
    let (Ok(signals), Ok(owner)) = (signals, owner) else {
        return eprintln!("ruya-session: cannot follow the signed-in profile");
    };
    let (signals, owner) = match (
        MessageStream::for_match_rule(signals, &connection, None).await,
        MessageStream::for_match_rule(owner, &connection, None).await,
    ) {
        (Ok(a), Ok(b)) => (a, b),
        (Err(err), _) | (_, Err(err)) => {
            return eprintln!("ruya-session: cannot follow the signed-in profile: {err}");
        }
    };
    let stream = futures_lite::stream::or(signals, owner);
    // The first value is read once the streams are set up, so no change is missed in between.
    let mut last: Option<String> = None;
    let scan = |active: &str| {
        if let Some(scans) = &scans {
            let _ = scans.try_send(Trigger::Active(active.to_owned()));
        }
        if let Some(gate) = &saves {
            gate.signed_in(active);
        }
    };
    // The announcement is made in the turn (`emit`), like Freeze and Thaw do.
    let emit = |changes: Vec<FrozenChange>| async {
        if let Ok(iface) = connection
            .object_server()
            .interface::<_, SessionIface>(OBJECT_PATH)
            .await
        {
            emit_frozen(iface.signal_emitter(), changes).await;
        }
    };
    let step = async || {
        let read = || read_active_profile(&connection);
        follow_active(&session, &turn, &mut last, read, scan, emit).await
    };
    let sleep = |wait| async move {
        async_io::Timer::after(wait).await;
    };
    step_on_changes(stream, &PROFILE_RETRIES, sleep, step).await;
    eprintln!("ruya-session: the bus closed, the signed-in profile is not followed");
}

/// Runs `step` now and after every item of `changes`, until they end. While it answers false (what it
/// reads cannot be read) it runs again after each of `waits`; a change begins them anew.
async fn step_on_changes<T, W>(
    mut changes: impl futures_lite::Stream<Item = T> + Unpin,
    waits: &[Duration],
    sleep: impl Fn(Duration) -> W,
    mut step: impl AsyncFnMut() -> bool,
) where
    W: std::future::Future<Output = ()>,
{
    let mut left = waits.iter();
    loop {
        let done = step().await;
        let change = async { Some(futures_lite::StreamExt::next(&mut changes).await.is_some()) };
        let woken = match left.next().filter(|_| !done) {
            None => change.await,
            Some(wait) => {
                let retry = async {
                    sleep(*wait).await;
                    None
                };
                futures_lite::future::or(change, retry).await
            }
        };
        match woken {
            Some(true) => left = waits.iter(),
            Some(false) => return,
            None => {}
        }
    }
}

/// One step of `watch_active_profile`: in the freezer's turn (after any Freeze or Thaw that came
/// first), the signed-in profile is read (`read`, `None` when it cannot be) and, when it is not
/// `last`, the apps of `last` are frozen (all but the new profile's when `last` is not known yet).
/// Reading the value in the turn, not taking it from the signal, means that a Thaw sent just before
/// the change (the Hub closing as Switch profile locks) is served first and the game ends frozen,
/// and that a profile that left and came back before its turn has nothing frozen. A new profile is told
/// to `scan` before the freeze, which can take seconds: its library waits for that. The `frozen`
/// changes are handed to `emit` while the turn is still held (RUY-570), so a Thaw served next
/// cannot be announced before the Freeze it follows. Whether the profile could be read.
async fn follow_active<F, Fut, E, EFut>(
    session: &Shared,
    turn: &FreezerTurn,
    last: &mut Option<String>,
    read: F,
    scan: impl FnOnce(&str),
    emit: E,
) -> bool
where
    F: FnOnce() -> Fut,
    Fut: std::future::Future<Output = Option<String>>,
    E: FnOnce(Vec<FrozenChange>) -> EFut,
    EFut: std::future::Future<Output = ()>,
{
    let _turn = turn.lock().await;
    let Some(active) = read().await else {
        return false;
    };
    if last.as_deref() == Some(active.as_str()) {
        return true;
    }
    scan(&active);
    let changes = {
        let mut session = lock(session);
        for (unit, status) in session.profile_changed(last.as_deref(), &active, Instant::now()) {
            if status == Status::Ok {
                eprintln!(
                    "ruya-session: froze {unit}: its profile is not signed in (now \"{active}\")"
                );
            }
        }
        *last = Some(active);
        session.take_frozen_changes()
    };
    if !changes.is_empty() {
        emit(changes).await;
    }
    true
}

/// RUY-568: an app that reached running is frozen at once when its profile is not the signed-in
/// one, so a game that was still starting when its profile left does not run on hidden. Like
/// `follow_active`, the profile is read (`read`, `None` when it cannot be) in the freezer's turn,
/// so a profile that signed in again before the turn has nothing frozen. When it cannot be read,
/// the profile the watcher saw last (`Session::last_active`) decides; with none known, nothing is
/// frozen. Returns the `frozen` changes to announce.
async fn freeze_started<F, Fut>(
    session: &Shared,
    turn: &FreezerTurn,
    instance: &str,
    read: F,
) -> Vec<FrozenChange>
where
    F: FnOnce() -> Fut,
    Fut: std::future::Future<Output = Option<String>>,
{
    let _turn = turn.lock().await;
    let read = read().await;
    let mut session = lock(session);
    let Some(active) = read.or_else(|| session.last_active().map(str::to_owned)) else {
        return Vec::new();
    };
    if session.freeze_if_away(instance, &active, Instant::now()) == Some(Status::Ok) {
        eprintln!(
            "ruya-session: froze {instance}: its profile is not signed in (now \"{active}\")"
        );
    }
    session.take_frozen_changes()
}

/// The ledger's reason for an `AppExited` reason (each is one of the ledger's, ADR-060).
fn end_reason_of(reason: ExitReason) -> EndReason {
    match reason {
        ExitReason::Quit => EndReason::Quit,
        ExitReason::Crashed => EndReason::Crashed,
        ExitReason::Killed => EndReason::Killed,
        ExitReason::LaunchFailed => EndReason::LaunchFailed,
    }
}

async fn send_usage_changed(connection: &Connection, profiles: Vec<String>) {
    if profiles.is_empty() {
        return;
    }
    let Ok(iface) = connection
        .object_server()
        .interface::<_, SessionIface>(OBJECT_PATH)
        .await
    else {
        return;
    };
    for p in profiles {
        if let Err(err) = SessionIface::usage_changed(iface.signal_emitter(), p).await {
            eprintln!("ruya-session: emitting UsageChanged failed: {err}");
        }
    }
}

/// Where the core's notices go (`deliver`): the event pump's (`on_event`) and the timer's
/// (`tick`) alike, so each takes the same way out.
struct Outlet<'a> {
    connection: &'a Connection,
    session: &'a Shared,
    usage: &'a SharedUsage,
    system: bool,
    turn: &'a FreezerTurn,
    scans: Option<&'a Sender<Trigger>>,
}

/// What a notice changes in this service: the play ledger (a run that reached `running` opens a
/// session, an end closes it; a launch that never ran writes nothing) and the Steam reader's
/// planner (`scans`: a profile's Steam client that ended may have changed its games, RUY-1056).
/// Returns the profile whose ledger changed, for `UsageChanged`.
fn record_notice(
    notice: &Notice,
    session: &Shared,
    usage: &SharedUsage,
    scans: Option<&Sender<Trigger>>,
) -> Option<String> {
    if let (Some(scans), Notice::Exited { profile, item, .. }) = (scans, notice) {
        let _ = scans.try_send(Trigger::Ended {
            profile: profile.clone(),
            item: item.clone(),
        });
    }
    match notice {
        Notice::Started { instance, .. } => {
            let app = lock(session)
                .list()
                .into_iter()
                .find(|a| &a.instance == instance);
            if let Some(app) = app {
                // The run is dated from now, when it reached `running`.
                let live = LiveApp {
                    started: unix_now(),
                    ..live_app(&app)
                };
                usage_lock(usage).app_started(&live, Instant::now());
            }
            None
        }
        Notice::Exited {
            instance, reason, ..
        } => usage_lock(usage).app_exited(
            instance,
            Some(end_reason_of(*reason)),
            Instant::now(),
            unix_now(),
        ),
    }
}

/// A Session1 signal a notice is sent as (`outgoing`).
#[derive(Debug, Clone, PartialEq, Eq)]
enum Outgoing {
    AppStarted {
        instance: String,
        app_id: String,
    },
    LaunchFailed {
        instance: String,
        app_id: String,
        code: String,
    },
    AppExited {
        instance: String,
        app_id: String,
        exit_code: i32,
        reason: String,
    },
}

/// The signals of one notice, in the order they are sent: an end with a `.play` launcher's code
/// is its `LaunchFailed` and then its `AppExited`, back to back (ADR-060), so a client keeps the
/// code for the `AppExited` that follows.
fn outgoing(notice: Notice) -> Vec<Outgoing> {
    match notice {
        Notice::Started { instance, app_id } => vec![Outgoing::AppStarted { instance, app_id }],
        Notice::Exited {
            instance,
            app_id,
            exit_code,
            reason,
            launch_failed,
            ..
        } => {
            let failed = launch_failed.map(|code| Outgoing::LaunchFailed {
                instance: instance.clone(),
                app_id: app_id.clone(),
                code,
            });
            let exited = Outgoing::AppExited {
                instance,
                app_id,
                exit_code,
                reason: reason.as_str().to_owned(),
            };
            failed.into_iter().chain([exited]).collect()
        }
    }
}

/// Sends one Session1 signal.
async fn emit(emitter: &SignalEmitter<'_>, signal: Outgoing) -> zbus::Result<()> {
    match signal {
        Outgoing::AppStarted { instance, app_id } => {
            SessionIface::app_started(emitter, instance, app_id).await
        }
        Outgoing::LaunchFailed {
            instance,
            app_id,
            code,
        } => SessionIface::launch_failed(emitter, instance, app_id, code).await,
        Outgoing::AppExited {
            instance,
            app_id,
            exit_code,
            reason,
        } => SessionIface::app_exited(emitter, instance, app_id, exit_code, reason).await,
    }
}

/// Sends each of a notice's signals in order through `emit`. A failed one is logged and the
/// next still goes out: an instance's `AppExited` reaches the shell even when the
/// `LaunchFailed` before it could not be sent.
async fn emit_each<F, Fut>(signals: Vec<Outgoing>, mut emit: F)
where
    F: FnMut(Outgoing) -> Fut,
    Fut: std::future::Future<Output = zbus::Result<()>>,
{
    for signal in signals {
        let what = format!("{signal:?}");
        if let Err(err) = emit(signal).await {
            eprintln!("ruya-session: emitting {what} failed: {err}");
        }
    }
}

/// Hands each notice on, in order: `record_notice`, its signals (`outgoing`: `AppStarted`, or a
/// `.play` launcher's `LaunchFailed` and then `AppExited`, or `AppExited`),
/// `UsageChanged`, and, in system mode, the freeze of an app that reached `running` after its
/// profile left (`freeze_started`, RUY-568).
async fn deliver(out: &Outlet<'_>, notices: Vec<Notice>) {
    for notice in notices {
        let started = match &notice {
            Notice::Started { instance, .. } => Some(instance.clone()),
            Notice::Exited { .. } => None,
        };
        let changed = record_notice(&notice, out.session, out.usage, out.scans);
        match out
            .connection
            .object_server()
            .interface::<_, SessionIface>(OBJECT_PATH)
            .await
        {
            Ok(iface) => {
                let emitter = iface.signal_emitter();
                emit_each(outgoing(notice), |signal| emit(emitter, signal)).await;
            }
            Err(err) => eprintln!("ruya-session: emitting a signal failed: {err}"),
        }
        send_usage_changed(out.connection, changed.into_iter().collect()).await;
        // System mode only: `--session` has no signed-in profile to compare with.
        if let (true, Some(instance)) = (out.system, started) {
            let connection = out.connection;
            let read = || read_active_profile(connection);
            let changes = freeze_started(out.session, out.turn, &instance, read).await;
            if !changes.is_empty() {
                if let Ok(iface) = connection
                    .object_server()
                    .interface::<_, SessionIface>(OBJECT_PATH)
                    .await
                {
                    emit_frozen(iface.signal_emitter(), changes).await;
                }
            }
        }
    }
}

/// Feeds the OS events into the core and hands the resulting notices on (`deliver`), in order;
/// once a second it lets the core kill apps that ignored `Stop` and end the Steam games that got
/// no scope (their notices take the same `deliver`), and counts play time (`usage`); once a
/// minute, in system mode, it deletes the usage data of profiles that no longer exist. Every end
/// goes to the Steam reader's planner too (`scans`, system mode on Linux; `profile_scan.rs`).
/// Runs forever.
pub async fn forward(
    connection: Connection,
    session: Shared,
    usage: SharedUsage,
    system: bool,
    turn: FreezerTurn,
    events: Receiver<UnitEvent>,
    scans: Option<Sender<Trigger>>,
) {
    let out = Outlet {
        connection: &connection,
        session: &session,
        usage: &usage,
        system,
        turn: &turn,
        scans: scans.as_ref(),
    };
    let ticks = async_io::Timer::interval(Duration::from_secs(1));
    let tick_loop = async {
        let mut ticks = ticks;
        let mut seconds = 0_u64;
        loop {
            futures_lite::StreamExt::next(&mut ticks).await;
            // Bound first: the guard must not live through `deliver`, which locks again.
            let notices = lock(&session).tick(Instant::now());
            deliver(&out, notices).await;
            let changed = usage_lock(&usage).tick(Instant::now(), unix_now());
            send_usage_changed(&connection, changed).await;
            seconds += 1;
            if system && seconds.is_multiple_of(PURGE_EVERY_SECS) {
                // A failed read must not look like "no profiles".
                if let Ok(ids) = fetch_profile_ids(&connection).await {
                    let gone = usage_lock(&usage).purge_except(&ids);
                    if !gone.is_empty() {
                        eprintln!("ruya-session: deleted the play history of {gone:?}");
                    }
                }
            }
        }
    };
    let event_loop = async {
        while let Ok(event) = events.recv().await {
            // Bound first: the guard must not live through `deliver`, which locks again.
            let notices = lock(&session).on_event(event);
            deliver(&out, notices).await;
        }
    };
    futures_lite::future::zip(tick_loop, event_loop).await;
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::session::{FrozenBy, Status};
    use crate::spawner::{
        unit_name, AdoptGate, FakeSpawner, GONE_LIMIT, MANAGER_KILL_LIMIT, PID1_KILL_LIMIT,
    };

    const APP: &str = "org.ruyaos.Racer";

    /// ADR-060: an end with a `.play` launcher's code goes out as LaunchFailed and then AppExited
    /// "launch-failed" of the same instance, back to back; any other end as AppExited alone.
    #[test]
    fn a_coded_end_is_launch_failed_directly_before_app_exited() {
        let exited = |launch_failed: Option<&str>, exit_code, reason| Notice::Exited {
            instance: "ruya-app-ruya-p1-play.x.service".to_owned(),
            app_id: "play.x".to_owned(),
            exit_code,
            reason,
            profile: "p1".to_owned(),
            item: "flatpak:play.x".to_owned(),
            launch_failed: launch_failed.map(str::to_owned),
        };
        let app_exited = |exit_code, reason: &str| Outgoing::AppExited {
            instance: "ruya-app-ruya-p1-play.x.service".to_owned(),
            app_id: "play.x".to_owned(),
            exit_code,
            reason: reason.to_owned(),
        };
        assert_eq!(
            outgoing(exited(
                Some("launch.rom_cancelled"),
                -1,
                ExitReason::LaunchFailed
            )),
            [
                Outgoing::LaunchFailed {
                    instance: "ruya-app-ruya-p1-play.x.service".to_owned(),
                    app_id: "play.x".to_owned(),
                    code: "launch.rom_cancelled".to_owned(),
                },
                app_exited(-1, "launch-failed"),
            ]
        );
        assert_eq!(
            outgoing(exited(None, 1, ExitReason::Crashed)),
            [app_exited(1, "crashed")]
        );
        assert_eq!(
            outgoing(Notice::Started {
                instance: "i".to_owned(),
                app_id: "a".to_owned()
            }),
            [Outgoing::AppStarted {
                instance: "i".to_owned(),
                app_id: "a".to_owned()
            }]
        );
    }

    /// A LaunchFailed that cannot be sent does not cost its instance the AppExited after it.
    #[test]
    fn a_failed_launch_failed_emit_still_sends_app_exited() {
        let signals = outgoing(Notice::Exited {
            instance: "i".to_owned(),
            app_id: "play.x".to_owned(),
            exit_code: -1,
            reason: ExitReason::LaunchFailed,
            profile: "p1".to_owned(),
            item: "flatpak:play.x".to_owned(),
            launch_failed: Some("launch.rom_cancelled".to_owned()),
        });
        let tried = std::cell::RefCell::new(Vec::new());
        futures_lite::future::block_on(emit_each(signals.clone(), |signal| {
            let failed = matches!(signal, Outgoing::LaunchFailed { .. });
            tried.borrow_mut().push(signal);
            async move {
                if failed {
                    Err(zbus::Error::Failure("the bus is gone".to_owned()))
                } else {
                    Ok(())
                }
            }
        }));
        assert_eq!(tried.into_inner(), signals, "each signal tried, in order");
    }

    /// Every AppExited reason is one of the ledger's: a coded run is recorded "launch-failed"
    /// (ADR-060), and the record reads it back.
    #[test]
    fn the_ledger_takes_every_exit_reason() {
        for (reason, ledger) in [
            (ExitReason::Quit, "quit"),
            (ExitReason::Crashed, "crashed"),
            (ExitReason::Killed, "killed"),
            (ExitReason::LaunchFailed, "launch-failed"),
        ] {
            assert_eq!(end_reason_of(reason).as_str(), ledger);
            assert_eq!(reason.as_str(), ledger, "the signal's word is the ledger's");
            assert_eq!(EndReason::parse(ledger), Some(end_reason_of(reason)));
        }
    }

    #[test]
    fn a_session_call_does_not_wait_for_an_adoption_listing() {
        // RUY-621: the listing (loginctl, a systemctl per profile) runs with the session unlocked.
        let gate = Arc::new(AdoptGate::default());
        let spawner: DynSpawner = Box::new(
            FakeSpawner::new()
                .with_app(APP)
                .with_app("org.ruyaos.Puzzle")
                .with_running("ruya-p1", APP, 1_000)
                .with_adopt_gate(Arc::clone(&gate)),
        );
        let dir = ProfileSnapshot::new(["p1".to_owned()]);
        let shared: Shared = Arc::new(Mutex::new(Session::new(spawner, dir, Vec::new())));
        let pass = shared.clone();
        let worker =
            std::thread::spawn(move || futures_lite::future::block_on(adopt_pass(&pass, true)));
        gate.wait_entered();
        // The listing is blocked inside the spawner: a Session1 call takes the lock at once.
        let caller = shared.clone();
        let (done, answered) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let _ = done.send(lock(&caller).launch("org.ruyaos.Puzzle", "p1", 1, &[]).0);
        });
        let answer = answered.recv_timeout(Duration::from_secs(5));
        gate.release();
        assert_eq!(answer, Ok(Status::Ok), "the call waited for the listing");
        let (adopted, complete) = worker.join().unwrap();
        assert!(complete);
        assert_eq!(adopted.len(), 1, "{adopted:?}");
    }

    /// `APP` launched for p1 at `unix`, with no extra launch arguments.
    fn launch_app(shared: &Shared, unix: i64) -> (Status, String) {
        lock(shared).launch(APP, "p1", unix, &[])
    }

    fn stopping_session() -> (Shared, String) {
        let spawner: DynSpawner = Box::new(FakeSpawner::new().with_app(APP));
        let dir = ProfileSnapshot::new(["p1".to_owned()]);
        let shared: Shared = Arc::new(Mutex::new(Session::new(spawner, dir, Vec::new())));
        let (status, unit) = launch_app(&shared, 1);
        assert_eq!(
            (status, unit.as_str()),
            (Status::Ok, unit_name("ruya-p1", APP).as_str())
        );
        lock(&shared).on_event(UnitEvent::Started { unit: unit.clone() });
        assert_eq!(lock(&shared).stop(&unit, Instant::now()), Status::Ok);
        (shared, unit)
    }

    #[test]
    fn launch_into_a_taken_unit_name_waits_or_renames() {
        // The old unit ends 200 ms after the Stop: the wait sees it go and the launch works.
        let (shared, unit) = stopping_session();
        let ender = shared.clone();
        let old = unit.clone();
        let t = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(200));
            lock(&ender).on_event(UnitEvent::Exited {
                unit: old,
                code: 0,
                signaled: false,
                launch_failed: None,
            });
        });
        let t0 = Instant::now();
        assert!(futures_lite::future::block_on(wait_while_stopping(
            &shared,
            APP,
            "p1",
            Duration::from_secs(5)
        )));
        assert!(
            t0.elapsed() < Duration::from_secs(4),
            "it did not wait the whole bound"
        );
        t.join().unwrap_or_else(|_| panic!("ender"));
        assert_eq!(launch_app(&shared, 2).0, Status::Ok);

        // The old unit never ends: the wait stops at its bound and the launch answers
        // `already-running` (the run is still there, waiting for the 30 s backstop, RUY-736), and
        // it does not start a second unit.
        let (shared, _unit) = stopping_session();
        assert!(!futures_lite::future::block_on(wait_while_stopping(
            &shared,
            APP,
            "p1",
            Duration::from_millis(120)
        )));
        let (status, instance) = launch_app(&shared, 2);
        assert_eq!((status, instance.as_str()), (Status::AlreadyRunning, ""));
    }

    #[test]
    fn a_launch_after_a_stop_of_a_starting_app_goes_through_once_its_unit_started_and_ended() {
        // RUY-1666: the Stop came before the unit existed; its `Started` arrives (the core sends
        // the stop again), then the app ends, and the waiting launch is let through.
        let spawner: DynSpawner = Box::new(FakeSpawner::new().with_app(APP));
        let dir = ProfileSnapshot::new(["p1".to_owned()]);
        let shared: Shared = Arc::new(Mutex::new(Session::new(spawner, dir, Vec::new())));
        let (_, unit) = launch_app(&shared, 1);
        assert_eq!(lock(&shared).stop(&unit, Instant::now()), Status::Ok);
        let events = shared.clone();
        let old = unit.clone();
        let t = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(100));
            lock(&events).on_event(UnitEvent::Started { unit: old.clone() });
            std::thread::sleep(Duration::from_millis(100));
            lock(&events).on_event(UnitEvent::Exited {
                unit: old,
                code: 0,
                signaled: false,
                launch_failed: None,
            });
        });
        assert!(futures_lite::future::block_on(wait_while_stopping(
            &shared,
            APP,
            "p1",
            Duration::from_secs(5)
        )));
        t.join().unwrap_or_else(|_| panic!("events"));
        assert_eq!(launch_app(&shared, 2).0, Status::Ok);
    }

    // ---- StopAll: the system goes down (RUY-888) ---------------------------------------------

    /// p1's Racer, frozen (its profile left).
    fn frozen_session() -> (Shared, String) {
        let (shared, unit, _) = signed_in_session();
        lock(&shared).profile_changed(Some("p1"), "", Instant::now());
        lock(&shared).take_frozen_changes();
        (shared, unit)
    }

    /// `stop_all_and_wait` with an `emit` that collects what would be announced.
    fn stop_all_collecting(shared: &Shared, bound: Duration) -> (bool, Vec<RecordSignal>) {
        let out = Mutex::new(Vec::new());
        let ended = futures_lite::future::block_on(stop_all_and_wait(shared, bound, |c| async {
            *out.lock().unwrap_or_else(|e| e.into_inner()) = c;
        }));
        (ended, out.into_inner().unwrap_or_else(|e| e.into_inner()))
    }

    #[test]
    fn stop_all_answers_when_the_thawed_app_has_quit() {
        let (shared, unit) = frozen_session();
        let ender = shared.clone();
        let gone = unit.clone();
        let t = std::thread::spawn(move || {
            // The app quits on the SIGTERM a moment after the thaw and the stop (never asked to
            // stop within 5 s: it ends anyway, and the asserts below say what went wrong).
            let asked = Instant::now();
            while !lock(&ender).is_stopping(APP, "p1") && asked.elapsed() < Duration::from_secs(5) {
                std::thread::sleep(Duration::from_millis(10));
            }
            std::thread::sleep(Duration::from_millis(150));
            lock(&ender).on_event(UnitEvent::Exited {
                unit: gone,
                code: 0,
                signaled: false,
                launch_failed: None,
            });
        });
        let t0 = Instant::now();
        let (ended, changes) = stop_all_collecting(&shared, Duration::from_secs(5));
        // Read before the ender is joined: the answer came after the end, not before it.
        let left_at_answer = !lock(&shared).list().is_empty();
        t.join().unwrap();
        assert!(ended, "StopAll did not see the app end");
        assert!(!left_at_answer, "it answered before the app had ended");
        assert!(
            t0.elapsed() < Duration::from_secs(4),
            "it waited the whole bound"
        );
        // Its stop is announced, then the thaw before the SIGTERM (RUY-1235: the shell must hear
        // "stopping" before the thaw that would let it drop the game's pads).
        assert_eq!(
            changes,
            [
                RecordSignal::Stopping(StoppingNotice {
                    instance: unit.clone(),
                    app_id: APP.to_owned()
                }),
                RecordSignal::Frozen(FrozenChange::thawed(&unit))
            ]
        );
        assert!(lock(&shared).list().is_empty());
    }

    fn stopping(instance: &str, app_id: &str) -> RecordSignal {
        RecordSignal::Stopping(StoppingNotice {
            instance: instance.to_owned(),
            app_id: app_id.to_owned(),
        })
    }

    fn thawed(instance: &str) -> RecordSignal {
        RecordSignal::Frozen(FrozenChange::thawed(instance))
    }

    #[test]
    fn stop_all_announces_every_app_stopping_before_any_thaw() {
        // A frozen game (behind Home) and a running one: one AppStopping each, and every one of
        // them before the FrozenChanged(false) of the frozen game's thaw (RUY-1235).
        const PUZZLE: &str = "org.ruyaos.Puzzle";
        let spawner: DynSpawner = Box::new(FakeSpawner::new().with_app(APP).with_app(PUZZLE));
        let dir = ProfileSnapshot::new(["p1".to_owned()]);
        let shared: Shared = Arc::new(Mutex::new(Session::new(spawner, dir, Vec::new())));
        let [racer, puzzle] = [APP, PUZZLE].map(|app| {
            let (status, unit) = lock(&shared).launch(app, "p1", 1, &[]);
            assert_eq!(status, Status::Ok);
            lock(&shared).on_event(UnitEvent::Started { unit: unit.clone() });
            unit
        });
        assert_eq!(
            lock(&shared).freeze(&racer, None, Instant::now()),
            Status::Ok
        );
        lock(&shared).take_frozen_changes();
        let (_, signals) = stop_all_collecting(&shared, Duration::from_millis(50));
        assert_eq!(
            signals,
            [
                stopping(&racer, APP),
                stopping(&puzzle, PUZZLE),
                thawed(&racer)
            ]
        );
        // A second StopAll (or Stop) of apps already stopping announces nothing.
        let (_, again) = stop_all_collecting(&shared, Duration::from_millis(50));
        assert!(again.is_empty(), "{again:?}");
    }

    #[test]
    fn stop_and_kill_announce_their_stopping_first_and_once() {
        // Stop of a frozen app: AppStopping, then the thaw; a second Stop and a Kill of the
        // stopping app add nothing.
        let (shared, unit) = frozen_session();
        let mut s = lock(&shared);
        assert_eq!(s.stop(&unit, Instant::now), Status::Ok);
        assert_eq!(
            take_stop_signals(&mut s),
            [stopping(&unit, APP), thawed(&unit)]
        );
        assert_eq!(s.stop(&unit, Instant::now), Status::Ok);
        assert_eq!(s.kill(&unit, None, Instant::now), Status::Ok);
        assert!(take_stop_signals(&mut s).is_empty());
        drop(s);

        // Kill of a running app: AppStopping alone (a Kill announces no thaw).
        let (shared, unit, _) = signed_in_session();
        let mut s = lock(&shared);
        assert_eq!(s.kill(&unit, None, Instant::now), Status::Ok);
        assert_eq!(take_stop_signals(&mut s), [stopping(&unit, APP)]);
    }

    #[test]
    fn kill_answers_how_the_kill_went() {
        let kill = |spawner: FakeSpawner| {
            let mut s: Session<DynSpawner, ProfileSnapshot> = Session::new(
                Box::new(spawner.with_app(APP)),
                ProfileSnapshot::new(["p1".to_owned()]),
                vec![],
            );
            let (_, unit) = s.launch(APP, "p1", 0, &[]);
            let status = s.kill(&unit, None, Instant::now);
            let kills = s.take_kills();
            assert!(s.take_kills().is_empty(), "taken once");
            let until = Instant::now() + Duration::from_secs(5);
            let answer = futures_lite::future::block_on(kill_status(status, kills, until));
            (answer, s.is_stopping(APP, "p1"))
        };
        assert_eq!(kill(FakeSpawner::new()), (Status::Ok, true));
        // RUY-2311: neither the user's manager nor PID 1 ended it. Never "ok"; it is stopping
        // still, and the next Kill tries again.
        let stuck = FakeSpawner::new().failing_kill_later(&unit_name("ruya-p1", APP));
        assert_eq!(kill(stuck), (Status::Failed, true));
        // Refused at once: nothing was sent, and it runs on.
        assert_eq!(
            kill(FakeSpawner::new().failing_kill()),
            (Status::Failed, false)
        );
    }

    #[test]
    fn kill_answers_in_time_when_the_kill_says_nothing() {
        let spawner = FakeSpawner::new().hanging_kill();
        let kills = vec![spawner.kill("u.service").expect("sent")];
        let asked = Instant::now();
        let until = asked + Duration::from_millis(100);
        let answer = futures_lite::future::block_on(kill_status(Status::Ok, kills, until));
        assert_eq!(answer, Status::Failed);
        assert!(asked.elapsed() >= Duration::from_millis(100), "waited");
        // The kill's own bounds, after the read of the profile, end before the answer's, and that
        // before the shell gives up (Qt's default for a D-Bus call).
        let kill = MANAGER_KILL_LIMIT + PID1_KILL_LIMIT + GONE_LIMIT;
        assert!(PROFILE_LIMIT + kill < KILL_ANSWER_LIMIT);
        assert!(KILL_ANSWER_LIMIT < Duration::from_secs(25));
    }

    #[test]
    fn stop_all_gives_up_at_its_bound_when_an_app_does_not_end() {
        let (shared, unit) = frozen_session();
        let (ended, _) = stop_all_collecting(&shared, Duration::from_millis(120));
        assert!(!ended);
        // It is still there, stopping: the backstop (`tick`) ends it.
        assert!(lock(&shared).any_left(&[unit]));
        assert!(lock(&shared).is_stopping(APP, "p1"));
    }

    #[test]
    fn stop_all_with_nothing_running_answers_at_once() {
        let spawner: DynSpawner = Box::new(FakeSpawner::new().with_app(APP));
        let shared: Shared = Arc::new(Mutex::new(Session::new(
            spawner,
            ProfileSnapshot::default(),
            Vec::new(),
        )));
        let (ended, changes) = stop_all_collecting(&shared, Duration::from_secs(5));
        assert!(ended && changes.is_empty());
    }

    // ---- The freeze of a profile that leaves (T-165) -----------------------------------------

    /// p1 runs Racer, and the watcher has seen p1 signed in.
    fn signed_in_session() -> (Shared, String, Option<String>) {
        let spawner: DynSpawner = Box::new(FakeSpawner::new().with_app(APP));
        let dir = ProfileSnapshot::new(["p1".to_owned(), "p2".to_owned()]);
        let shared: Shared = Arc::new(Mutex::new(Session::new(spawner, dir, Vec::new())));
        let (_, unit) = launch_app(&shared, 1);
        lock(&shared).on_event(UnitEvent::Started { unit: unit.clone() });
        (shared, unit, Some("p1".to_owned()))
    }

    /// `follow_active` with an `emit` that collects what would be announced.
    async fn follow<F, Fut>(
        shared: &Shared,
        turn: &FreezerTurn,
        last: &mut Option<String>,
        read: F,
    ) -> Vec<FrozenChange>
    where
        F: FnOnce() -> Fut,
        Fut: std::future::Future<Output = Option<String>>,
    {
        let out = Mutex::new(Vec::new());
        let emit = |c| async {
            *out.lock().unwrap_or_else(|e| e.into_inner()) = c;
        };
        follow_active(shared, turn, last, read, |_| {}, emit).await;
        out.into_inner().unwrap_or_else(|e| e.into_inner())
    }

    #[test]
    fn the_change_is_announced_while_the_freezer_turn_is_still_held() {
        // RUY-570: a Thaw served right after the watcher must not announce before the Freeze.
        let (shared, unit, mut last) = signed_in_session();
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        let held_in_emit = Mutex::new(None);
        let (turn_ref, seen) = (&turn, &held_in_emit);
        futures_lite::future::block_on(follow_active(
            &shared,
            &turn,
            &mut last,
            || async { Some("p2".to_owned()) },
            |_| {},
            |changes| async move {
                *seen.lock().unwrap_or_else(|e| e.into_inner()) =
                    Some(turn_ref.try_lock().is_none());
                assert_eq!(changes.len(), 1);
            },
        ));
        assert_eq!(
            *held_in_emit.lock().unwrap(),
            Some(true),
            "emitted inside the turn"
        );
        assert!(is_frozen(&shared, &unit));
        assert!(turn.try_lock().is_some(), "the turn is released afterwards");
    }

    /// ADR-065 point 6: the new profile's scan is asked for before the old one's games are frozen.
    #[test]
    fn a_new_profile_is_scanned_before_the_old_ones_games_are_frozen() {
        let (shared, unit, mut last) = signed_in_session();
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        let mut scans = Vec::new();
        for (read, answered) in [
            (None, false),
            (Some("p1"), true),
            (Some("p2"), true),
            (Some("p2"), true),
        ] {
            let done = futures_lite::future::block_on(follow_active(
                &shared,
                &turn,
                &mut last,
                || async { read.map(str::to_owned) },
                |active| scans.push((active.to_owned(), is_frozen(&shared, &unit))),
                |_| async {},
            ));
            assert_eq!(done, answered, "{read:?}");
        }
        assert_eq!(scans, [("p2".to_owned(), false)], "once, not frozen yet");
        assert!(is_frozen(&shared, &unit));
    }

    /// Runs `step_on_changes` with `PROFILE_RETRIES`: `step` gets the number of its run (from 1) and the
    /// sender of the changes. A sleep takes no time, and none begins when a change is there already.
    /// Returns the seconds of each sleep.
    fn slept(mut step: impl FnMut(usize, &Sender<()>) -> bool) -> Vec<u64> {
        let (send, changes) = async_channel::unbounded();
        let sleeps = std::cell::RefCell::new(Vec::new());
        let mut runs = 0;
        futures_lite::future::block_on(step_on_changes(
            Box::pin(changes),
            &PROFILE_RETRIES,
            |wait| {
                sleeps.borrow_mut().push(wait.as_secs());
                async {}
            },
            async || {
                runs += 1;
                step(runs, &send)
            },
        ));
        sleeps.into_inner()
    }

    /// ADR-065: a Profiles1 that cannot be read is asked again after 1, 2, 4, 8 and 16 s, then at its next
    /// signal only, and a signal begins the series again.
    #[test]
    fn a_failed_profile_read_is_retried_with_a_bound_and_a_signal_begins_again() {
        let read_well = slept(|_, bus| {
            bus.close();
            true
        });
        assert!(read_well.is_empty(), "nothing to try again");

        // Failures only: the sixth run is the last, the next waits for a signal (here: the end).
        let failing = slept(|run, bus| {
            if run == 6 {
                bus.close();
            }
            false
        });
        assert_eq!(failing, [1, 2, 4, 8, 16]);

        // A good second read ends the series; the signal it is woken by finds the third read failing.
        let recovered = slept(|run, bus| {
            match run {
                2 => bus.try_send(()).unwrap(),
                4 => {
                    bus.close();
                }
                _ => {}
            }
            run % 2 == 0
        });
        assert_eq!(recovered, [1, 1]);

        // A signal after two waits cuts the third short.
        let signalled = slept(|run, bus| {
            match run {
                3 => bus.try_send(()).unwrap(),
                5 => {
                    bus.close();
                }
                _ => {}
            }
            run == 5
        });
        assert_eq!(
            signalled,
            [1, 2, 1],
            "run 4 is the signal's, not the 4 s wait's"
        );
    }

    // ---- The sleep (ADR-051, RUY-1548) -------------------------------------------------------

    #[test]
    fn the_sleeps_freezes_are_announced_while_the_freezer_turn_is_still_held() {
        let (shared, unit, _) = signed_in_session();
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        let seen = Mutex::new(None);
        let (turn_ref, seen_ref) = (&turn, &seen);
        futures_lite::future::block_on(freeze_for_sleep(&shared, &turn, |changes| async move {
            *seen_ref.lock().unwrap_or_else(|e| e.into_inner()) =
                Some((turn_ref.try_lock().is_none(), changes));
        }));
        assert_eq!(
            seen.into_inner().unwrap_or_else(|e| e.into_inner()),
            Some((true, vec![FrozenChange::froze(&unit, FrozenBy::Sleep)])),
            "emitted inside the turn"
        );
        assert!(turn.try_lock().is_some(), "the turn is released afterwards");
    }

    #[test]
    fn a_thaw_queued_before_the_sleep_is_served_first_and_the_game_sleeps_frozen() {
        // Hub > Suspend before RUY-1548: the Hub closed (a Thaw) right after the suspend was asked.
        // The Thaw holds the turn when PrepareForSleep(true) comes; the sleep waits for it, then
        // freezes the game again, and a Thaw after that answers "sleeping".
        let (shared, unit, _) = signed_in_session();
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        futures_lite::future::block_on(served_after_a_hub_thaw(
            &shared,
            &turn,
            &unit,
            freeze_for_sleep(&shared, &turn, |_| async {}),
        ));
        assert!(is_frozen(&shared, &unit), "the game sleeps frozen");
        assert!(lock(&shared)
            .list()
            .iter()
            .any(|a| a.instance == unit && a.frozen_by == "sleep"));
        assert_eq!(
            lock(&shared).thaw(&unit, Some("p1"), Instant::now()),
            Status::Sleeping
        );
    }

    fn is_frozen(shared: &Shared, unit: &str) -> bool {
        lock(shared)
            .list()
            .into_iter()
            .any(|a| a.instance == unit && a.frozen)
    }

    /// The Hub froze `unit` and its Thaw holds the freezer's turn when `queued` (a profile change,
    /// the sleep) comes: `queued` waits; the Thaw is served, its changes taken (the Hub's freeze
    /// and thaw, announced by them), and once the turn is free `queued` runs and its output is
    /// returned.
    async fn served_after_a_hub_thaw<T>(
        shared: &Shared,
        turn: &FreezerTurn,
        unit: &str,
        queued: impl std::future::Future<Output = T>,
    ) -> T {
        assert_eq!(
            lock(shared).freeze(unit, Some("p1"), Instant::now()),
            Status::Ok
        );
        let thaw_turn = turn.lock().await;
        let mut queued = Box::pin(queued);
        assert!(
            futures_lite::future::poll_once(&mut queued).await.is_none(),
            "it waits for the Thaw's turn"
        );
        assert_eq!(
            lock(shared).thaw(unit, Some("p1"), Instant::now()),
            Status::Ok
        );
        lock(shared).take_frozen_changes();
        drop(thaw_turn);
        queued.await
    }

    #[test]
    fn a_change_waits_for_the_thaw_ahead_of_it_and_the_game_ends_frozen() {
        // Switch profile from the Hub: the Hub closes (a Thaw), then the profile locks. The Thaw
        // came first and holds the turn while it reads Profiles1; the change waits for it.
        let (shared, unit, mut last) = signed_in_session();
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        let changes = futures_lite::future::block_on(served_after_a_hub_thaw(
            &shared,
            &turn,
            &unit,
            follow(&shared, &turn, &mut last, || async { Some(String::new()) }),
        ));
        assert_eq!(changes, [FrozenChange::froze(&unit, FrozenBy::Profile)]);
        assert!(is_frozen(&shared, &unit), "the final state is frozen");
        assert_eq!(last.as_deref(), Some(""));
    }

    #[test]
    fn a_profile_that_left_and_came_back_before_its_turn_has_nothing_frozen() {
        // The value is read in the turn, not taken from the signal: p1 locked and signed in again
        // before the watcher's turn came, so it reads "p1" and nothing changes.
        let (shared, unit, mut last) = signed_in_session();
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        let changes = futures_lite::future::block_on(follow(&shared, &turn, &mut last, || async {
            Some("p1".to_owned())
        }));
        assert!(changes.is_empty());
        assert!(!is_frozen(&shared, &unit));
        // An unreadable Profiles1 changes nothing either, and the last value is kept.
        let changes =
            futures_lite::future::block_on(follow(&shared, &turn, &mut last, || async { None }));
        assert!(changes.is_empty());
        assert_eq!(last.as_deref(), Some("p1"));
        // Then p2 signs in: p1's game is frozen.
        let changes = futures_lite::future::block_on(follow(&shared, &turn, &mut last, || async {
            Some("p2".to_owned())
        }));
        assert_eq!(changes.len(), 1);
        assert!(is_frozen(&shared, &unit));
    }

    #[test]
    fn the_first_value_freezes_the_apps_of_every_profile_that_is_not_signed_in() {
        // After a restart of this service (`last` unknown) while the console is locked.
        let (shared, unit, _) = signed_in_session();
        let mut last = None;
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        let changes = futures_lite::future::block_on(follow(&shared, &turn, &mut last, || async {
            Some(String::new())
        }));
        assert_eq!(changes.len(), 1);
        assert!(is_frozen(&shared, &unit));
    }

    #[test]
    fn an_app_that_starts_after_its_profile_left_is_frozen_in_the_freezers_turn() {
        // RUY-568: launched for p1, still starting when p2 signs in, running afterwards.
        let spawner: DynSpawner = Box::new(FakeSpawner::new().with_app(APP));
        let dir = ProfileSnapshot::new(["p1".to_owned(), "p2".to_owned()]);
        let shared: Shared = Arc::new(Mutex::new(Session::new(spawner, dir, Vec::new())));
        let (_, unit) = launch_app(&shared, 1);
        let mut last = Some("p1".to_owned());
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        futures_lite::future::block_on(async {
            let changes = follow(&shared, &turn, &mut last, || async {
                Some("p2".to_owned())
            })
            .await;
            assert!(changes.is_empty(), "nothing runs yet");
            lock(&shared).on_event(UnitEvent::Started { unit: unit.clone() });
            // The check waits for a turn held by a Thaw or Freeze that came first.
            let held = turn.lock().await;
            let mut check = Box::pin(freeze_started(&shared, &turn, &unit, || async {
                Some("p2".to_owned())
            }));
            assert!(futures_lite::future::poll_once(&mut check).await.is_none());
            assert!(!is_frozen(&shared, &unit));
            drop(held);
            let changes = check.await;
            assert_eq!(changes, [FrozenChange::froze(&unit, FrozenBy::Profile)]);
        });
        assert!(is_frozen(&shared, &unit));
    }

    #[test]
    fn the_start_check_reads_the_profile_in_the_turn_and_keeps_a_signed_in_app_running() {
        let (shared, unit, _) = signed_in_session(); // Racer of p1 is running
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        // p1 is signed in (again): nothing is frozen.
        let changes =
            futures_lite::future::block_on(freeze_started(&shared, &turn, &unit, || async {
                Some("p1".to_owned())
            }));
        assert!(changes.is_empty());
        assert!(!is_frozen(&shared, &unit));
        // Profiles1 not readable and no value seen yet: nothing is frozen.
        let changes =
            futures_lite::future::block_on(freeze_started(&shared, &turn, &unit, || async {
                None
            }));
        assert!(changes.is_empty());
        assert!(!is_frozen(&shared, &unit));
    }

    #[test]
    fn the_start_check_reads_the_profile_after_the_turn_comes_not_before() {
        // The value is read once the turn is ours: a read made while waiting would see "p2",
        // but p1 signed in again meanwhile.
        let (shared, unit, _) = signed_in_session();
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        let cell = Arc::new(Mutex::new("p2".to_owned()));
        futures_lite::future::block_on(async {
            let held = turn.lock().await;
            let mut check = Box::pin(freeze_started(&shared, &turn, &unit, || {
                let cell = cell.clone();
                async move { Some(lock_cell(&cell)) }
            }));
            assert!(futures_lite::future::poll_once(&mut check).await.is_none());
            *cell.lock().unwrap_or_else(|e| e.into_inner()) = "p1".to_owned();
            drop(held);
            assert!(check.await.is_empty());
        });
        assert!(!is_frozen(&shared, &unit));
    }

    fn lock_cell(cell: &Arc<Mutex<String>>) -> String {
        cell.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    #[test]
    fn an_unreadable_profiles1_falls_back_to_the_profile_the_watcher_saw_last() {
        let turn: FreezerTurn = Arc::new(async_lock::Mutex::new(()));
        // The watcher saw p2 sign in while p1's app was still starting: it is frozen when it runs.
        let spawner: DynSpawner = Box::new(FakeSpawner::new().with_app(APP));
        let dir = ProfileSnapshot::new(["p1".to_owned(), "p2".to_owned()]);
        let shared: Shared = Arc::new(Mutex::new(Session::new(spawner, dir, Vec::new())));
        let (_, unit) = launch_app(&shared, 1);
        let mut last = Some("p1".to_owned());
        futures_lite::future::block_on(follow(&shared, &turn, &mut last, || async {
            Some("p2".to_owned())
        }));
        lock(&shared).on_event(UnitEvent::Started { unit: unit.clone() });
        let changes =
            futures_lite::future::block_on(freeze_started(&shared, &turn, &unit, || async {
                None
            }));
        assert_eq!(changes.len(), 1);
        assert!(is_frozen(&shared, &unit));
        // The watcher saw p1: nothing is frozen.
        let (shared, unit, mut last) = signed_in_session();
        futures_lite::future::block_on(follow(&shared, &turn, &mut last, || async {
            Some("p1".to_owned())
        }));
        let changes =
            futures_lite::future::block_on(freeze_started(&shared, &turn, &unit, || async {
                None
            }));
        assert!(changes.is_empty());
        assert!(!is_frozen(&shared, &unit));
    }

    #[test]
    fn a_steam_game_that_never_ran_is_delivered_like_any_end_and_writes_no_ledger_row() {
        // RUY-1067: the timer's notices take the event pump's way out (`deliver` ->
        // `record_notice`): the Steam reader's planner hears of the end, the ledger stays empty.
        let spawner: DynSpawner = Box::new(FakeSpawner::new().with_app(STEAM_APP_ID));
        let dir = ProfileSnapshot::new(["p1".to_owned()]);
        let shared: Shared = Arc::new(Mutex::new(Session::new(spawner, dir, Vec::new())));
        let root = std::env::temp_dir().join(format!("ruya-1067-ledger-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let usage: SharedUsage =
            Arc::new(Mutex::new(Tracker::new(FileStore::new(&root), SystemZone)));
        let t0 = Instant::now();
        let (status, child) = lock(&shared).launch_steam_game("70", "p1", unix_now(), t0);
        assert_eq!(status, Status::Ok);
        let notices = lock(&shared).tick(t0 + crate::session::CHILD_LAUNCH_WAIT);
        assert!(
            matches!(notices.as_slice(), [Notice::Exited { instance, reason: ExitReason::LaunchFailed, .. }] if *instance == child),
            "{notices:?}"
        );
        let (scans, heard) = async_channel::unbounded();
        for notice in &notices {
            assert_eq!(record_notice(notice, &shared, &usage, Some(&scans)), None);
        }
        assert_eq!(
            heard.try_recv(),
            Ok(Trigger::Ended {
                profile: "p1".to_owned(),
                item: "steam:70".to_owned()
            })
        );
        let sessions = usage_lock(&usage)
            .list("p1", 0, 100, unix_now())
            .unwrap_or_else(|e| panic!("{e}"));
        assert!(sessions.is_empty(), "{sessions:?}");
        let _ = std::fs::remove_dir_all(&root);
    }

    /// RUY-146: a Launch stops the version run of its app before anything of the app starts, and no version begins
    /// until the app has its instance.
    #[test]
    fn a_launch_goes_through_the_saves_gate() {
        use crate::saves_runs::{Ended, Place, RunKind, Trigger as SavesTrigger};
        use ruya_contract_test::pair::{served, within_a_minute};
        let (gate, heard) = Gate::new();
        gate.signed_in("p1");
        let spawner: DynSpawner = Box::new(FakeSpawner::new().with_app(APP));
        let dir = ProfileSnapshot::new(["p1".to_owned()]);
        let session = Session::new(spawner, dir, Vec::new()).with_saves(gate.triggers());
        let shared: Shared = Arc::new(Mutex::new(session));
        let root = tempfile::tempdir().expect("a folder");
        let store = FileStore::new(root.path());
        let usage: SharedUsage = Arc::new(Mutex::new(Tracker::new(store, SystemZone)));
        let iface = SessionIface::new(shared.clone(), usage, false).with_saves(gate.clone());
        let place = Place {
            run: "1".to_owned(),
            from: ":1.1".to_owned(),
            profile: "p1".to_owned(),
            kind: RunKind::Version,
            app: APP.to_owned(),
        };
        let runs = || lock(&shared).running_apps("p1").iter().any(|a| a == APP);
        let version = gate.begin(place.clone(), runs).expect("nothing runs");
        within_a_minute(async {
            let (_service, client) = served(OBJECT_PATH, iface).await;
            let call = async {
                let name = Some(BUS_NAME);
                let reply = client
                    .call_method(None::<&str>, OBJECT_PATH, name, "Launch", &(APP, "p1"))
                    .await
                    .expect("an answer");
                reply.body().deserialize::<(String, String)>().expect("two")
            };
            let agent = async {
                while !version.is_cancelled() {
                    async_io::Timer::after(Duration::from_millis(5)).await;
                }
                // Its unit still ends: nothing of the app is there before it has.
                async_io::Timer::after(Duration::from_millis(100)).await;
                assert!(!runs(), "the app started beside the agent");
                version.finish(Ended::Cancelled, Vec::new());
            };
            let (answer, ()) = futures_lite::future::zip(call, agent).await;
            assert_eq!(answer.0, "ok");
        });
        assert!(runs());
        assert_eq!(gate.begin(place, runs).err(), Some(Ended::Running));
        let app = || (("p1".to_owned()), APP.to_owned());
        let started = || {
            let (profile, app) = app();
            SavesTrigger::Started { profile, app }
        };
        let (profile, app) = app();
        let heard: Vec<_> = std::iter::from_fn(|| heard.try_recv().ok()).collect();
        // The stopped run is told with its reason before it, and the launch's end last, when the app is there.
        assert_eq!(heard[0], SavesTrigger::Active("p1".to_owned()));
        assert_eq!(heard[1], started());
        assert!(matches!(heard[2], SavesTrigger::Finished { .. }));
        assert_eq!(heard[3], started());
        assert_eq!(heard[4], SavesTrigger::Released { profile, app });
    }
}
