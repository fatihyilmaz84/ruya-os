//! `ruya-session app-run`: the main process of every app launch unit, in both display modes
//! (ADR-048 A15.3 and its amendment d; RUY-1481).
//!
//! The unit (`spawner::launch_command_in`) is `Type=notify` with `NotifyAccess=main` and a bounded
//! `TimeoutStartSec` (`START_TIMEOUT_SECS`), so systemd counts it started only when this process
//! says `READY=1`. app-run, as the profile user:
//!   1. refuses to run without a `NOTIFY_SOCKET` (`EXIT_REFUSED`): it is the main process of such
//!      a unit and nothing else;
//!   2. in X11 mode (`--x11`) starts the app's private X server first (`x11::start_server`);
//!   3. runs `flatpak run --system --device=input --instance-id-fd=3 <app id> <args>`
//!      (`flatpak_command`, through `spawner::flatpak_run`: with `FLATPAK_USER_DIR` and without
//!      `NOTIFY_SOCKET`, so the manager's socket never reaches the app), the write end of a pipe as
//!      the run's descriptor 3; the rest of the unit's environment (`console_env`) is inherited;
//!   4. reads the instance id Flatpak writes there (decimal, before bwrap starts) with one bounded
//!      read (`instance_id_from`), never on to the end of the pipe, which Flatpak may hand on;
//!   5. sends one datagram, `READY=1` and `STATUS=instance=<id>` (`ready_message`), so the unit's
//!      `StatusText` names the instance (`parse_status` is the strict reader of it);
//!   6. waits for the run and ends as it did (`x11::exit_like`; in X11 mode after
//!      `x11::end_server`), so `systemd-run`'s end line and the exit reasons are unchanged.
//!
//! No id, or one that is not an instance id: the run is stopped and app-run exits
//! `EXIT_LAUNCH_FAILED` before READY, so the start fails and the launch ends `launch-failed`. A
//! run that neither writes nor ends is ended by the unit's `TimeoutStartSec`.

use crate::spawner::{flatpak_run, valid_app_arg, DisplayMode, SESSION_PROGRAM};
use crate::x11::{self, End, X11Os, EXIT_LAUNCH_FAILED, STOP_GRACE};
use ruya_flatpak::scope::{valid_instance_id, MAX_INSTANCE_ID};
use ruya_flatpak::{valid_session_app_id, EnvChange, RunCommand, RUN_CONTEXT_ARGS};

/// The subcommand of this binary.
pub const SUBCOMMAND: &str = "app-run";
/// Before the app id: run the app on a private X server (ADR-034).
pub const X11_FLAG: &str = "--x11";
/// The run's descriptor that Flatpak writes the instance id to.
pub const INSTANCE_ID_FD: i32 = 3;
/// The `flatpak run` option that names it.
pub const INSTANCE_ID_OPTION: &str = "--instance-id-fd=3";
/// The unit's `TimeoutStartSec`: the X server's start plus Flatpak's work before bwrap.
pub const START_TIMEOUT_SECS: u32 = 90;
/// The exit status of a call that is not app-run's to serve (a malformed command line, no
/// `NOTIFY_SOCKET`).
pub const EXIT_REFUSED: i32 = 2;
/// The read of the instance id takes at most this much: the longest id, a newline and one byte
/// more, so that a longer token is seen as one.
pub const ID_READ_MAX: usize = MAX_INSTANCE_ID + 2;
/// The `x11-cleanup` subcommand (the X11 unit's `ExecStopPost`, `x11::run_cleanup`).
pub const X11_CLEANUP: &str = "x11-cleanup";

const STATUS_PREFIX: &str = "instance=";

/// The unit's command: `/usr/bin/ruya-session app-run [--x11] <app id> [launch args]`.
pub fn unit_command(mode: DisplayMode, app_id: &str, app_args: &[String]) -> Vec<String> {
    let mut command = vec![SESSION_PROGRAM.to_owned(), SUBCOMMAND.to_owned()];
    if mode == DisplayMode::X11 {
        command.push(X11_FLAG.to_owned());
    }
    command.push(app_id.to_owned());
    command.extend(app_args.iter().cloned());
    command
}

/// The app's run: `flatpak run --system --device=input --instance-id-fd=3 <app id> <args>` with
/// `display_env` (X11: `app_env_x11`; Wayland: nothing, the unit's environment is inherited) plus
/// what every `flatpak run` gets (`spawner::flatpak_run`). Its context options are exactly
/// `ruya_flatpak::RUN_CONTEXT_ARGS`, what Platform1's manager admission compares the instance's
/// `[Instance] extra-args` with (ADR-048 A15 amendment l.1); the instance-id descriptor is no
/// context option.
pub fn flatpak_command(
    app_id: &str,
    app_args: &[String],
    display_env: &[EnvChange],
) -> Result<RunCommand, String> {
    let options: Vec<&str> = RUN_CONTEXT_ARGS
        .iter()
        .copied()
        .chain([INSTANCE_ID_OPTION])
        .collect();
    flatpak_run(app_id, &options, app_args, display_env)
}

/// The one datagram app-run sends its service manager: ready, and which instance it is.
pub fn ready_message(instance_id: &str) -> String {
    format!("READY=1\nSTATUS={STATUS_PREFIX}{instance_id}")
}

/// The instance id in a launch unit's `StatusText`, read strictly: exactly `instance=<id>` with
/// a valid instance id (`ruya_flatpak::scope::valid_instance_id`), nothing before or after.
pub fn parse_status(status_text: &str) -> Option<&str> {
    status_text
        .strip_prefix(STATUS_PREFIX)
        .filter(|id| valid_instance_id(id))
}

/// Why a read of the instance-id pipe gave no id.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IdFault {
    /// Nothing was written: the run closed the descriptor or ended first.
    Missing,
    /// Something was written that is not one instance id.
    Malformed,
}

/// The instance id in what one read of the pipe gave: an instance id, one trailing newline
/// allowed, and nothing else.
pub fn instance_id_from(bytes: &[u8]) -> Result<String, IdFault> {
    if bytes.is_empty() {
        return Err(IdFault::Missing);
    }
    let token = bytes.strip_suffix(b"\n").unwrap_or(bytes);
    match std::str::from_utf8(token) {
        Ok(id) if valid_instance_id(id) => Ok(id.to_owned()),
        _ => Err(IdFault::Malformed),
    }
}

/// A `NOTIFY_SOCKET` app-run can send to: a path, or an abstract name after `@`.
fn usable_notify_socket(socket: &str) -> bool {
    socket.len() > 1 && (socket.starts_with('/') || socket.starts_with('@'))
}

/// What this binary was asked to do, from its argv (`main.rs`): a launch unit's main process, the
/// X11 unit's cleanup, or the service itself. A malformed call is refused, never run as the
/// service.
#[derive(Debug, PartialEq, Eq)]
pub enum Subcommand {
    /// `app-run [--x11] <app id> [launch args]`
    AppRun {
        mode: DisplayMode,
        app_id: String,
        app_args: Vec<String>,
    },
    /// `x11-cleanup <app id>`
    Cleanup { app_id: String },
    /// `app-run` or `x11-cleanup` with the wrong arguments: exit with this message.
    Bad(String),
    /// Anything else: the service (`--session` and the env overrides are `run()`'s).
    Service,
}

/// Reads the argv (`args[0]` is the program).
pub fn subcommand(args: &[String]) -> Subcommand {
    match args {
        [_, verb, flag, app_id, app_args @ ..] if verb == SUBCOMMAND && flag == X11_FLAG => {
            Subcommand::AppRun {
                mode: DisplayMode::X11,
                app_id: app_id.clone(),
                app_args: app_args.to_vec(),
            }
        }
        [_, verb, app_id, app_args @ ..] if verb == SUBCOMMAND && app_id != X11_FLAG => {
            Subcommand::AppRun {
                mode: DisplayMode::Wayland,
                app_id: app_id.clone(),
                app_args: app_args.to_vec(),
            }
        }
        [_, verb, app_id] if verb == X11_CLEANUP => Subcommand::Cleanup {
            app_id: app_id.clone(),
        },
        [_, verb, ..] if verb == SUBCOMMAND || verb == X11_CLEANUP => Subcommand::Bad(format!(
            "usage: ruya-session app-run [--x11] <app id> [launch args] | x11-cleanup <app id> (got {} arguments)",
            args.len() - 1
        )),
        _ => Subcommand::Service,
    }
}

/// The variables of app-run's own environment it reads.
#[derive(Debug, Clone, Copy, Default)]
pub struct Env<'a> {
    pub notify_socket: Option<&'a str>,
    /// X11 mode only: where the X server's instance directory goes.
    pub runtime_dir: Option<&'a str>,
    /// X11 mode only: the profile's Wayland socket the satellite draws on.
    pub wayland_display: Option<&'a str>,
}

/// app-run (the module comment): returns how it ends.
pub fn run(
    os: &mut dyn X11Os,
    mode: DisplayMode,
    app_id: &str,
    app_args: &[String],
    env: &Env,
) -> End {
    let fail = End::Code(EXIT_LAUNCH_FAILED);
    let Some(socket) = env.notify_socket.filter(|s| usable_notify_socket(s)) else {
        os.log("NOTIFY_SOCKET is not set: app-run runs only as the main process of a Type=notify launch unit");
        return End::Code(EXIT_REFUSED);
    };
    if !valid_session_app_id(app_id) {
        os.log(&format!("not an application id: {app_id:?}"));
        return fail;
    }
    if let Some(bad) = app_args.iter().find(|a| !valid_app_arg(a)) {
        os.log(&format!("bad launch argument: {bad:?}"));
        return fail;
    }
    match mode {
        DisplayMode::Wayland => launch(os, socket, app_id, app_args, &[]),
        DisplayMode::X11 => {
            let Some(server) = x11::start_server(os, app_id, env.runtime_dir, env.wayland_display)
            else {
                return fail;
            };
            let end = launch(os, socket, app_id, app_args, &server.app_env());
            x11::end_server(os, server, end)
        }
    }
}

/// Steps 3 to 6 of the module comment.
fn launch(
    os: &mut dyn X11Os,
    socket: &str,
    app_id: &str,
    app_args: &[String],
    display_env: &[EnvChange],
) -> End {
    let fail = End::Code(EXIT_LAUNCH_FAILED);
    let started = flatpak_command(app_id, app_args, display_env)
        .and_then(|run| os.spawn_app(&run.argv, &run.env).map_err(|e| e.to_string()));
    let pid = match started {
        Ok(pid) => pid,
        Err(err) => {
            os.log(&format!("cannot run flatpak: {err}"));
            return fail;
        }
    };
    let id = match os.read_instance_id(ID_READ_MAX) {
        Ok(bytes) => instance_id_from(&bytes).map_err(|fault| match fault {
            IdFault::Missing => "flatpak gave no instance id".to_owned(),
            IdFault::Malformed => format!(
                "flatpak gave no valid instance id: {:?}",
                String::from_utf8_lossy(&bytes)
            ),
        }),
        Err(err) => Err(format!("cannot read the instance id: {err}")),
    };
    let ready = id.and_then(|id| {
        os.notify_manager(socket, &ready_message(&id))
            .map(|()| id)
            .map_err(|err| format!("cannot tell the service manager it is ready: {err}"))
    });
    match ready {
        Ok(id) => os.log(&format!("{app_id} is instance {id}")),
        Err(why) => {
            os.log(&format!("{app_id}: {why}; the start fails"));
            os.stop_child(pid, STOP_GRACE);
            return fail;
        }
    }
    match os.wait_child(pid) {
        Ok(end) => end,
        Err(err) => {
            os.log(&format!("cannot wait for flatpak: {err}"));
            fail
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake_os::{dir, Fake, APP, RUNTIME, SOCKET, WAYLAND};

    fn argv(a: &[&str]) -> Vec<String> {
        a.iter().map(|s| s.to_string()).collect()
    }

    fn env() -> Env<'static> {
        Env {
            notify_socket: Some(SOCKET),
            runtime_dir: Some(RUNTIME),
            wayland_display: Some(WAYLAND),
        }
    }

    fn app_run(os: &mut Fake, mode: DisplayMode) -> End {
        run(os, mode, APP, &[], &env())
    }

    const MODES: [DisplayMode; 2] = [DisplayMode::Wayland, DisplayMode::X11];

    #[test]
    fn the_status_names_the_instance_and_is_read_back_strictly() {
        assert_eq!(ready_message("2468"), "READY=1\nSTATUS=instance=2468");
        let status = ready_message("2468");
        let text = status
            .lines()
            .nth(1)
            .and_then(|l| l.strip_prefix("STATUS="));
        assert_eq!(text.and_then(parse_status), Some("2468"));
        let longest = "9".repeat(MAX_INSTANCE_ID);
        assert_eq!(
            parse_status(&format!("instance={longest}")),
            Some(longest.as_str())
        );
        for bad in [
            "",
            "instance=",
            "instance=24x",
            "instance=2468 ",
            " instance=2468",
            "instance=2468\n",
            "instance=-1",
            "Instance=2468",
            "instance:2468",
            "app=2468",
            &format!("instance={longest}9"),
        ] {
            assert_eq!(parse_status(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn the_instance_id_is_one_token_of_digits() {
        assert_eq!(instance_id_from(b"2468"), Ok("2468".to_owned()));
        assert_eq!(instance_id_from(b"2468\n"), Ok("2468".to_owned()));
        assert_eq!(instance_id_from(b""), Err(IdFault::Missing));
        let longest = "1".repeat(MAX_INSTANCE_ID);
        assert_eq!(instance_id_from(longest.as_bytes()), Ok(longest.clone()));
        for bad in [
            &b"24x"[..],
            b"\n",
            b" 2468",
            b"2468\n\n",
            b"2468 1",
            b"-2468",
            b"\xff\xfe",
            format!("{longest}1").as_bytes(),
        ] {
            assert_eq!(instance_id_from(bad), Err(IdFault::Malformed), "{bad:?}");
        }
        // The read's room holds the longest id with a newline, and shows a longer one as such.
        assert_eq!(ID_READ_MAX, MAX_INSTANCE_ID + 2);
    }

    #[test]
    fn the_unit_command_names_the_mode_and_the_arguments_are_read_back() {
        let gamepadui = vec!["-gamepadui".to_owned()];
        let wayland = unit_command(DisplayMode::Wayland, APP, &gamepadui);
        assert_eq!(
            wayland,
            ["/usr/bin/ruya-session", "app-run", APP, "-gamepadui"]
        );
        let x11 = unit_command(DisplayMode::X11, APP, &[]);
        assert_eq!(x11, ["/usr/bin/ruya-session", "app-run", "--x11", APP]);
        // What the unit runs is what main reads.
        for (mode, args) in [(DisplayMode::Wayland, &wayland), (DisplayMode::X11, &x11)] {
            let app_args = if mode == DisplayMode::Wayland {
                gamepadui.clone()
            } else {
                Vec::new()
            };
            assert_eq!(
                subcommand(args),
                Subcommand::AppRun {
                    mode,
                    app_id: APP.to_owned(),
                    app_args
                }
            );
        }
        assert_eq!(
            subcommand(&argv(&["rs", "x11-cleanup", APP])),
            Subcommand::Cleanup {
                app_id: APP.to_owned()
            }
        );
        // A malformed call is refused, never the service (RUY-801 review).
        for bad in [
            &["rs", "x11-cleanup", APP, "x"][..],
            &["rs", "app-run"],
            &["rs", "app-run", "--x11"],
        ] {
            assert!(
                matches!(subcommand(&argv(bad)), Subcommand::Bad(_)),
                "{bad:?}"
            );
        }
        // The X11 helper of before is gone: its name is the service's (which refuses it).
        assert_eq!(
            subcommand(&argv(&["rs", "x11-run", APP])),
            Subcommand::Service
        );
        assert_eq!(subcommand(&argv(&["rs"])), Subcommand::Service);
        assert_eq!(subcommand(&argv(&["rs", "--session"])), Subcommand::Service);
    }

    #[test]
    fn the_run_names_the_instance_id_descriptor_and_carries_the_run_environment() {
        let run = flatpak_command(APP, &["-gamepadui".to_owned()], &[]).expect("valid");
        assert_eq!(
            run.argv,
            [
                "flatpak",
                "run",
                "--system",
                "--device=input",
                "--instance-id-fd=3",
                APP,
                "-gamepadui"
            ]
        );
        assert_eq!(
            run.env,
            [
                (
                    "FLATPAK_USER_DIR".to_owned(),
                    Some(ruya_flatpak::NO_USER_DIR.to_owned())
                ),
                ("NOTIFY_SOCKET".to_owned(), None),
            ]
        );
        assert!(flatpak_command("--command=sh", &[], &[]).is_err());
    }

    /// ADR-048 A15 amendment l.1: the run's context options (everything between the
    /// installation's option and the app id but the instance-id descriptor) are exactly
    /// `ruya_flatpak::RUN_CONTEXT_ARGS`, the list Platform1's manager admission compares the
    /// instance's `[Instance] extra-args` with. Another option here would refuse every manager
    /// app's launch; one missing would take the pads from every app.
    #[test]
    fn the_runs_context_options_are_ruya_flatpaks_one_list() {
        let run = flatpak_command(APP, &["-x".to_owned()], &[]).expect("valid");
        assert_eq!(run.argv[..3], ["flatpak", "run", "--system"]);
        let app_at = run.argv.iter().position(|a| a == APP).expect("the app id");
        let options = &run.argv[3..app_at];
        assert!(options.contains(&INSTANCE_ID_OPTION.to_owned()));
        let context: Vec<&str> = options
            .iter()
            .map(String::as_str)
            .filter(|a| *a != INSTANCE_ID_OPTION)
            .collect();
        assert_eq!(context, RUN_CONTEXT_ARGS);
    }

    #[test]
    fn with_an_id_both_modes_say_ready_with_the_instance_and_end_as_the_run_did() {
        for mode in MODES {
            for app_end in [End::Code(0), End::Code(7), End::Signal(11)] {
                let mut os = Fake::new();
                os.app_end = Some(app_end);
                assert_eq!(app_run(&mut os, mode), app_end, "{mode:?}");
                assert_eq!(
                    os.sent,
                    [(
                        SOCKET.to_owned(),
                        "READY=1\nSTATUS=instance=2468".to_owned()
                    )],
                    "{mode:?}"
                );
                // The run, its id, READY, then the wait for its end: in that order.
                let pid = os.app_pid.expect("the run started");
                let order: Vec<&String> = os
                    .log
                    .iter()
                    .filter(|l| {
                        l.starts_with("run ")
                            || *l == "read id"
                            || l.starts_with("notify ")
                            || l.starts_with("wait ")
                    })
                    .collect();
                assert_eq!(
                    order,
                    [
                        &format!(
                            "run flatpak run --system --device=input --instance-id-fd=3 {APP}"
                        ),
                        "read id",
                        &format!("notify {SOCKET}"),
                        &format!("wait {pid}"),
                    ],
                    "{mode:?}"
                );
                assert!(os.log.contains(&format!("log {APP} is instance 2468")));
                // Every flatpak run's environment: the user dir, no notify socket (the manager's
                // socket is app-run's, never the app's).
                let tail = &os.app_env[os.app_env.len() - 2..];
                assert_eq!(
                    tail,
                    [
                        (
                            "FLATPAK_USER_DIR".to_owned(),
                            Some(ruya_flatpak::NO_USER_DIR.to_owned())
                        ),
                        ("NOTIFY_SOCKET".to_owned(), None),
                    ],
                    "{mode:?}"
                );
                match mode {
                    // Wayland: nothing else; the unit's own environment is inherited.
                    DisplayMode::Wayland => {
                        assert_eq!(os.app_env.len(), 2);
                        assert!(os.events("spawn").is_empty(), "no X server");
                    }
                    // X11: the display's environment first, and the server is gone after.
                    DisplayMode::X11 => {
                        let auth = crate::x11::file_in(&dir(), "Xauthority");
                        assert_eq!(
                            os.app_env[..5],
                            crate::x11::app_env_x11(0, &auth)[..],
                            "{mode:?}"
                        );
                        assert_eq!(os.events("spawn").len(), 1);
                        assert!(!os.exists(&dir()));
                    }
                }
                assert!(os.procs.is_empty(), "{mode:?}: {:?}", os.procs);
            }
        }
    }

    #[test]
    fn without_an_id_the_start_fails_and_the_run_is_stopped() {
        // Nothing written (the run ended or closed the descriptor), the read failing, or a token
        // that is not an instance id: no READY, the run stopped, the launch failed.
        type Case = (&'static str, fn(&mut Fake));
        let cases: [Case; 6] = [
            ("none", |os| os.id_write = None),
            ("read error", |os| os.id_read_fails = true),
            ("letters", |os| os.id_write = Some(b"24x".to_vec())),
            ("blank", |os| os.id_write = Some(b" ".to_vec())),
            ("too long", |os| {
                os.id_write = Some("1".repeat(MAX_INSTANCE_ID + 1).into_bytes())
            }),
            ("two lines", |os| os.id_write = Some(b"2468\n1".to_vec())),
        ];
        for mode in MODES {
            for (case, set) in cases {
                let mut os = Fake::new();
                set(&mut os);
                assert_eq!(
                    app_run(&mut os, mode),
                    End::Code(EXIT_LAUNCH_FAILED),
                    "{mode:?} {case}"
                );
                assert!(os.sent.is_empty(), "{mode:?} {case}: no READY");
                let pid = os.app_pid.expect("the run started");
                assert!(
                    os.log.contains(&format!("stop {pid}")),
                    "{mode:?} {case}: {:?}",
                    os.log
                );
                assert!(os.events("wait").is_empty(), "{mode:?} {case}");
                assert!(
                    os.log.iter().any(|l| l.starts_with(&format!("log {APP}: "))
                        && l.ends_with("; the start fails")),
                    "{mode:?} {case}: {:?}",
                    os.log
                );
                assert!(os.procs.is_empty(), "{mode:?} {case}: {:?}", os.procs);
                if mode == DisplayMode::X11 {
                    assert!(!os.exists(&dir()), "{case}: the X server is cleaned up");
                }
            }
        }
    }

    #[test]
    fn a_ready_that_cannot_be_sent_fails_the_start() {
        for mode in MODES {
            let mut os = Fake::new();
            os.notify_fails = true;
            assert_eq!(app_run(&mut os, mode), End::Code(EXIT_LAUNCH_FAILED));
            let pid = os.app_pid.expect("the run started");
            assert!(os.log.contains(&format!("stop {pid}")), "{mode:?}");
            assert!(os.events("wait").is_empty(), "{mode:?}");
        }
    }

    #[test]
    fn without_a_notify_socket_app_run_refuses_and_starts_nothing() {
        for mode in MODES {
            for socket in [None, Some(""), Some("notify"), Some("@"), Some("/")] {
                let mut os = Fake::new();
                let e = Env {
                    notify_socket: socket,
                    ..env()
                };
                assert_eq!(
                    run(&mut os, mode, APP, &[], &e),
                    End::Code(EXIT_REFUSED),
                    "{mode:?} {socket:?}"
                );
                assert_eq!(
                    os.log,
                    ["log NOTIFY_SOCKET is not set: app-run runs only as the main process of a Type=notify launch unit"],
                    "{mode:?} {socket:?}: nothing started"
                );
            }
        }
        // An abstract socket is one.
        let mut os = Fake::new();
        let e = Env {
            notify_socket: Some("@/org/freedesktop/systemd1/notify"),
            ..env()
        };
        assert_eq!(
            run(&mut os, DisplayMode::Wayland, APP, &[], &e),
            End::Code(0)
        );
        assert_eq!(os.sent.len(), 1);
    }

    #[test]
    fn a_bad_id_or_argument_runs_nothing_in_either_mode() {
        for mode in MODES {
            let mut os = Fake::new();
            assert_eq!(
                run(&mut os, mode, "../x", &[], &env()),
                End::Code(EXIT_LAUNCH_FAILED)
            );
            assert_eq!(
                run(&mut os, mode, APP, &["a;b".to_owned()], &env()),
                End::Code(EXIT_LAUNCH_FAILED)
            );
            assert!(os.events("run").is_empty() && os.events("spawn").is_empty());
        }
    }

    #[test]
    fn a_run_that_cannot_start_fails_the_launch() {
        for mode in MODES {
            let mut os = Fake::new();
            os.app_end = None; // the fake's spawn of the run fails
            assert_eq!(app_run(&mut os, mode), End::Code(EXIT_LAUNCH_FAILED));
            assert!(os.sent.is_empty());
            assert!(os
                .log
                .iter()
                .any(|l| l.starts_with("log cannot run flatpak")));
        }
    }
}
