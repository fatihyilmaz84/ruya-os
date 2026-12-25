//! ruya-session: serves org.ruyaos.Session1. In the image (no argument) it runs as root on the
//! system bus and starts apps through systemd (`SystemdSpawner`, Linux only); the profiles come
//! from `Profiles1` before each launch. `--session` is the development mode: the session bus,
//! a fake spawner with a few demo apps and the shell's mock profiles (T-139).

use std::error::Error;
use std::sync::{Arc, Mutex};

use async_channel::{Receiver, Sender};
use futures_lite::future::block_on;
use ruya_bus::args::{Mode, Start, Usage};
use ruya_bus::Instance;
use ruya_session::app_run::{self, Subcommand};
use ruya_session::dbus::{
    adopt_late, adopt_running, forward, watch_active_profile, DynSpawner, FreezerTurn,
    SessionIface, Shared, SharedUsage, BUS_NAME, OBJECT_PATH,
};
use ruya_session::directory::ProfileSnapshot;
use ruya_session::lifecycle::{
    platform_end, platform_grant, platform_notify, watch_platform, Link, NOTIFY_SLACK,
};
use ruya_session::profile_scan::Trigger;
use ruya_session::saves_runs::{Gate, Trigger as SavesTrigger};
use ruya_session::session::{LifecycleNotice, Session, SAVE_WAIT};
use ruya_session::spawner::{
    console_env, DisplayMode, FakeSpawner, UnitEvent, PULSE_DIR, WAYLAND_DIR,
};
use ruya_session::usage::SystemZone;
use ruya_session::usage_store::FileStore;
use ruya_session::usage_tracker::Tracker;
use ruya_session::{steam_probe, steam_tool, stop_setup};

const USAGE: Usage = Usage {
    text: "usage: ruya-session [--session]\n\
           Serves org.ruyaos.Session1 on the system bus; --session: on the session bus, for development.\n\
           Its units run, as the profile's user: app-run [--x11] <app id> [launch args] | x11-cleanup <app id>\n\
           | steam-default-tool | steam-probe <scope> | kill-setup <scope>...",
    modes: &[
        Mode::with_args(app_run::SUBCOMMAND),
        Mode::with_args(app_run::X11_CLEANUP),
        Mode::alone(steam_tool::SUBCOMMAND),
        Mode::with_args(steam_probe::SUBCOMMAND),
        Mode::with_args(stop_setup::SUBCOMMAND),
    ],
};

fn main() {
    let session = match USAGE.read() {
        Start::Service { session } => session,
        Start::Mode { word, args } => return step(word, &args),
    };
    if let Err(err) = run(session) {
        eprintln!("ruya-session: fatal: {err}");
        std::process::exit(1);
    }
}

/// The steps of the units this service makes, each as the profile's user.
fn step(word: &str, args: &[String]) {
    match word {
        // The ExecStartPre of the Steam unit (RUY-35).
        steam_tool::SUBCOMMAND => return steam_tool::main_step(),
        // Which Steam game a scope of Steam's run is (ADR-041 point 2, RUY-1052).
        steam_probe::SUBCOMMAND => std::process::exit(steam_probe::main_step(args)),
        // Ends an app that is stopped before anything of it runs (RUY-2097).
        stop_setup::SUBCOMMAND => std::process::exit(stop_setup::main_step(args)),
        _ => {}
    }
    // The main process of every app launch unit (RUY-1481), and the cleanup after an X11-mode one
    // (ADR-034, RUY-2311) (`ruya_session::app_run`).
    match app_run::subcommand(word, args) {
        Subcommand::AppRun {
            mode,
            app_id,
            app_args,
        } => app_run(mode, &app_id, &app_args),
        Subcommand::Cleanup { app_id } => x11_cleanup(&app_id),
        Subcommand::Bad(msg) => {
            eprintln!("ruya-session: {msg}");
            std::process::exit(app_run::EXIT_REFUSED);
        }
    }
}

#[cfg(target_os = "linux")]
fn app_run(mode: DisplayMode, app_id: &str, app_args: &[String]) -> ! {
    use ruya_session::x11::{exit_like, LinuxOs};
    let var = |key: &str| std::env::var(key).ok();
    let (notify, runtime, wayland, home) = (
        var("NOTIFY_SOCKET"),
        var("XDG_RUNTIME_DIR"),
        var("WAYLAND_DISPLAY"),
        var("HOME"),
    );
    let env = ruya_session::app_run::Env {
        notify_socket: notify.as_deref(),
        runtime_dir: runtime.as_deref(),
        wayland_display: wayland.as_deref(),
        home: home.as_deref(),
    };
    exit_like(ruya_session::app_run::run(
        &mut LinuxOs::default(),
        mode,
        app_id,
        app_args,
        &env,
    ))
}

#[cfg(target_os = "linux")]
fn x11_cleanup(app_id: &str) -> ! {
    use ruya_session::x11::{exit_like, run_cleanup, End, LinuxOs};
    let runtime = std::env::var("XDG_RUNTIME_DIR").ok();
    run_cleanup(&mut LinuxOs::default(), app_id, runtime.as_deref());
    exit_like(End::Code(0))
}

#[cfg(not(target_os = "linux"))]
fn app_run(_mode: DisplayMode, _app_id: &str, _app_args: &[String]) -> ! {
    eprintln!("ruya-session: app-run needs Linux");
    std::process::exit(ruya_session::x11::EXIT_LAUNCH_FAILED)
}

#[cfg(not(target_os = "linux"))]
fn x11_cleanup(_app_id: &str) -> ! {
    eprintln!("ruya-session: x11-cleanup needs Linux");
    std::process::exit(ruya_session::x11::EXIT_LAUNCH_FAILED)
}

/// logind's two delay locks (system mode): every app quits before the system goes down (RUY-888)
/// and is frozen before it sleeps (ADR-051).
#[cfg(target_os = "linux")]
async fn follow_logind_of(
    connection: &zbus::Connection,
    session: &Shared,
    turn: FreezerTurn,
    system: bool,
) {
    if system {
        futures_lite::future::zip(
            ruya_session::dbus::watch_shutdown(connection.clone(), session.clone()),
            ruya_session::dbus::watch_sleep(connection.clone(), session.clone(), turn),
        )
        .await;
    }
}

/// logind is Linux's; off Linux only `--session` runs, where nothing goes down or sleeps under the
/// apps.
#[cfg(not(target_os = "linux"))]
async fn follow_logind_of(
    _connection: &zbus::Connection,
    _session: &Shared,
    _turn: FreezerTurn,
    _system: bool,
) {
}

/// Each profile's Steam items into Library1 (ADR-045, RUY-1056), on a thread of its own: system mode
/// only, where the reader runs in the profile's manager.
#[cfg(target_os = "linux")]
fn feed_library_of(
    connection: &zbus::Connection,
    scans: Option<(Sender<Trigger>, Receiver<Trigger>)>,
) {
    if let Some((tx, rx)) = scans {
        let feed = ruya_session::library_feed::feed_library(connection.clone(), rx, tx);
        std::thread::spawn(move || futures_lite::future::block_on(feed));
    }
}

/// The reader needs a profile's systemd manager: Linux only.
#[cfg(not(target_os = "linux"))]
fn feed_library_of(
    _connection: &zbus::Connection,
    _scans: Option<(Sender<Trigger>, Receiver<Trigger>)>,
) {
}

/// The saves agent's runs for ruya-saves (ADR-067, RUY-146), on a thread of its own as the Steam reader's: system mode
/// only, where the agent runs in the profile's manager.
#[cfg(target_os = "linux")]
fn feed_saves_of(
    connection: &zbus::Connection,
    session: &Shared,
    saves: Option<(Arc<Gate>, Receiver<SavesTrigger>)>,
) {
    if let Some((gate, heard)) = saves {
        let (connection, session) = (connection.clone(), session.clone());
        std::thread::spawn(move || {
            futures_lite::future::block_on(ruya_session::saves_feed::feed_saves(
                connection, session, gate, heard,
            ));
        });
    }
}

/// The agent needs a profile's systemd manager: Linux only.
#[cfg(not(target_os = "linux"))]
fn feed_saves_of(
    _connection: &zbus::Connection,
    _session: &Shared,
    _saves: Option<(Arc<Gate>, Receiver<SavesTrigger>)>,
) {
}

#[cfg(target_os = "linux")]
fn system_spawner(events: Sender<UnitEvent>) -> Result<DynSpawner, Box<dyn Error>> {
    Ok(Box::new(ruya_session::systemd::SystemdSpawner::new(events)))
}

#[cfg(not(target_os = "linux"))]
fn system_spawner(_events: Sender<UnitEvent>) -> Result<DynSpawner, Box<dyn Error>> {
    Err("the real spawner needs Linux and systemd; use --session for development".into())
}

fn run(dev: bool) -> Result<(), Box<dyn Error>> {
    let instance = block_on(Instance::open(ruya_bus::bus(dev)?, BUS_NAME))?;
    let (tx, rx): (Sender<UnitEvent>, Receiver<UnitEvent>) = async_channel::unbounded();
    type Setup = (
        DynSpawner,
        ProfileSnapshot,
        Vec<(String, String)>,
        Option<&'static str>,
    );
    let (spawner, profiles, env, wayland_dir): Setup = if dev {
        let fake = FakeSpawner::new()
            .with_app("org.ruyaos.Racer")
            .with_app("org.ruyaos.Puzzle")
            .with_events(tx);
        // The shell's mock profiles; `unix_user` is what the fake spawner is told to run as.
        (
            Box::new(fake),
            ProfileSnapshot::new(["p1", "p2", "guest"].map(str::to_owned)),
            vec![("WAYLAND_DISPLAY".to_owned(), "wayland-0".to_owned())],
            None,
        )
    } else {
        // Each app gets its profile's own Wayland socket (ADR-023, T-164). The console has no X
        // server, so SDL, Electron and the rest are told to use Wayland (`console_env`, T-435).
        (
            system_spawner(tx)?,
            ProfileSnapshot::default(),
            console_env(),
            Some(WAYLAND_DIR),
        )
    };
    // The apps' lifecycle goes to Platform1 (RUY-1099), from the thread `lifecycle::run` starts.
    let (outbox, notices): (Sender<LifecycleNotice>, Receiver<LifecycleNotice>) =
        async_channel::unbounded();
    let mut session = Session::new(spawner, profiles, env).with_lifecycle(outbox, SAVE_WAIT);
    if let Some(dir) = wayland_dir {
        // On the console each app also gets its profile's own sound server (ADR-010, T-365).
        session = session.with_wayland_dir(dir).with_pulse_dir(PULSE_DIR);
    }
    // The saves agent's runs (`saves_runs.rs`): system mode only.
    let saves = (!dev).then(Gate::new);
    let gate = saves.as_ref().map(|(gate, _)| gate.clone());
    if let Some(gate) = &gate {
        session = session.with_saves(gate.triggers());
    }
    let session = Arc::new(Mutex::new(session));
    // The play ledger (T-247): root-only files under /var/lib/ruya-session/usage (the unit's
    // StateDirectory); `--session` keeps them in the temporary directory.
    let usage_dir = std::env::var_os("RUYA_USAGE_DIR").map_or_else(
        || {
            if dev {
                std::env::temp_dir().join("ruya-session-usage")
            } else {
                std::path::PathBuf::from("/var/lib/ruya-session/usage")
            }
        },
        std::path::PathBuf::from,
    );
    let tracker = Tracker::new(FileStore::new(usage_dir), SystemZone);
    // The Steam reader's triggers (`profile_scan.rs`): system mode only.
    let scans: Option<(Sender<Trigger>, Receiver<Trigger>)> = (!dev).then(async_channel::unbounded);
    let scan_tx = scans.as_ref().map(|(tx, _)| tx.clone());
    let usage: SharedUsage = Arc::new(Mutex::new(tracker));

    block_on(async {
        let mut iface = SessionIface::new(session.clone(), usage.clone(), !dev);
        if let Some(gate) = &gate {
            iface = iface.with_saves(gate.clone());
        }
        let turn = iface.freezer_turn();
        instance.serve_at(OBJECT_PATH, iface).await?;
        let connection = instance.connection();
        ruya_session::lifecycle::run(
            session.clone(),
            notices,
            Link::new(
                platform_notify(connection.clone()),
                platform_grant(connection.clone()),
                platform_end(connection.clone()),
                NOTIFY_SLACK,
            ),
        );
        // Apps that kept running through a restart are taken over, and play runs that never
        // ended (crash, power cut) end at their last heartbeat, before the name is taken: the
        // first `ListRunning` of the shell already sees them.
        let settled = adopt_running(connection, &session, &usage, !dev).await;
        instance.take_name().await?;
        feed_library_of(connection, scans);
        feed_saves_of(connection, &session, saves);
        let adopt = async {
            adopt_late(connection, &session, &usage, !dev, settled).await;
            // Who runs is known now: ruya-saves may be told (`saves_runs::Trigger::Adopted`).
            if let Some(gate) = &gate {
                let _ = gate.triggers().try_send(SavesTrigger::Adopted);
            }
        };
        // A profile that leaves has its apps frozen (T-165): the watcher follows Profiles1.
        let work = futures_lite::future::zip(
            futures_lite::future::zip(
                forward(
                    connection.clone(),
                    session.clone(),
                    usage.clone(),
                    !dev,
                    turn.clone(),
                    rx,
                    scan_tx.clone(),
                ),
                adopt,
            ),
            futures_lite::future::zip(
                watch_active_profile(
                    connection.clone(),
                    session.clone(),
                    turn.clone(),
                    scan_tx,
                    gate.clone(),
                ),
                futures_lite::future::zip(
                    // Before the system goes down, every app quits (RUY-888), and before it sleeps
                    // every app is frozen (ADR-051; logind, system mode).
                    follow_logind_of(connection, &session, turn, !dev),
                    // A new owner of Platform1 gets the open launch records again (ADR-048
                    // A15 amendment k.1).
                    watch_platform(connection.clone(), session.clone()),
                ),
            ),
        );
        Err(instance.until_lost(work).await.into())
    })
}
