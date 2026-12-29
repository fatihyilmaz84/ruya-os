//! `ruya-session app-run`: the main process of every app launch unit, in both display modes
//! (ADR-048 A15.3 and its amendment d; RUY-1481).
//!
//! The unit (`spawner::launch_command_in`) is `Type=notify` with `NotifyAccess=main` and a bounded
//! `TimeoutStartSec` (`START_TIMEOUT_SECS`), so systemd counts it started only when this process
//! says `READY=1`. app-run, as the profile user:
//!   1. refuses to run without a `NOTIFY_SOCKET` (`EXIT_REFUSED`): it is the main process of such
//!      a unit and nothing else;
//!   2. in X11 mode (`--x11`) starts the app's private X server first (`x11::start_server`);
//!   3. notes which status file a `.play` app has (step 6 tells this run's from it), then runs
//!      `flatpak run --system --device=input --instance-id-fd=3 <app id> <args>`
//!      (`flatpak_command`, through `spawner::flatpak_run`: with `FLATPAK_USER_DIR` and without
//!      `NOTIFY_SOCKET`, so the manager's socket never reaches the app), the write end of a pipe as
//!      the run's descriptor 3; the rest of the unit's environment (`console_env`) is inherited;
//!   4. reads the instance id Flatpak writes there (decimal, before bwrap starts) with one bounded
//!      read (`instance_id_from`), never on to the end of the pipe, which Flatpak may hand on;
//!   5. sends one datagram, `READY=1` and `STATUS=instance=<id>` (`ready_message`), so the unit's
//!      `StatusText` names the instance (`parse_status` is the strict reader of it);
//!   6. waits for the run; when a `.play` app's run ended non-zero, not by a signal, reads what its
//!      launcher left in its status file for this run (`play_run_end`, ADR-060): the code of a
//!      launch that failed (only from a run that ended with the launcher's own status, 125), sent
//!      as `STATUS=launch_failed=<code>` (`parse_launch_failed` is its strict reader) and then `BARRIER=1`, so the manager has taken the status before the unit
//!      ends; or the exit codes its package declares a normal end (`run.exit_codes`): a run that
//!      ended with one counts as ended with 0, its real code said in the journal;
//!   7. in X11 mode, when it was asked to stop, waits until the app itself has ended
//!      (`wait_for_app`), and ends the X server (`x11::end_server`);
//!   8. ends as the run did (`x11::exit_like`), so `systemd-run`'s end line and the exit reasons are
//!      unchanged.
//!
//! **A stop in X11 mode (RUY-2491).** The app draws on app-run's X server and Xlib ends a program
//! that loses it, so the server must outlive an app that saves on its way out. The unit has
//! `KillMode=mixed`: its SIGTERM comes to app-run alone, not to the server. From READY on app-run only
//! notes it (`X11Os::hold_stop`). Before that it still ends app-run: nothing of the app has run, and
//! systemd kills the rest of the unit. The app gets its own SIGTERM with its scope; the
//! `flatpak run` front end (`bwrap`) dies of that at once, so its end does not say that the app has
//! ended: the scopes do. That SIGTERM may come before app-run's own, so a front end that died of one
//! is a stop as well. How app-run ends is not changed by the wait: as the front end did.
//!
//! No id, or one that is not an instance id: the run is stopped and app-run exits
//! `EXIT_LAUNCH_FAILED` before READY, so the start fails and the launch ends `launch-failed`. A
//! run that neither writes nor ends is ended by the unit's `TimeoutStartSec`.

use crate::session;
use crate::spawner::{flatpak_run, valid_app_arg, DisplayMode, SESSION_PROGRAM};
use crate::x11::{self, End, X11Os, EXIT_LAUNCH_FAILED, READY_POLL, STOP_GRACE};
use ruya_flatpak::scope::{valid_instance_id, MAX_INSTANCE_ID};
use ruya_flatpak::{valid_session_app_id, EnvChange, RunCommand, RUN_CONTEXT_ARGS};
use ruya_fs::FileId;
use ruya_play_format::state::{self as play_state, launch_codes, State, MAX_STATE_BYTES};
use std::io;
use std::path::Path;
use std::time::Duration;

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
/// The `x11-cleanup` subcommand (after an X11 run's end, `x11::run_cleanup`).
pub const X11_CLEANUP: &str = "x11-cleanup";

/// How long app-run waits for its manager to close the barrier pipe after the launcher's code
/// (ADR-060): then it ends anyway, and the code may be lost (the shell says what it said before).
pub const BARRIER_WAIT: Duration = Duration::from_secs(5);

const STATUS_PREFIX: &str = "instance=";
const LAUNCH_FAILED_PREFIX: &str = "launch_failed=";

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

/// The status app-run sends when a `.play` launcher could not start its game (ADR-060): the code
/// it left in its status file, one of `launch_codes::ALL`.
pub fn launch_failed_message(code: &str) -> String {
    format!("STATUS={LAUNCH_FAILED_PREFIX}{code}")
}

/// The launcher's code in a launch unit's `StatusText`, read strictly (the twin of
/// `parse_status`): exactly `launch_failed=<code>` with a code of the closed list
/// (`ruya_play_format::state::launch_codes`), nothing before or after.
pub fn parse_launch_failed(status_text: &str) -> Option<&str> {
    status_text
        .strip_prefix(LAUNCH_FAILED_PREFIX)
        .filter(|code| launch_codes::known(code))
}

/// What the `.play` launcher of one run left in its status file, as app-run read it
/// (`X11Os::read_play_state`) after the run's end: only a file that is not the one read before the
/// spawn, `before` (none when there was no readable one). The launcher replaces the file before it
/// starts the game and when it fails for a reason the player can act on; a run that never reached it
/// leaves a past run's.
/// No clock decides: a console without a good one sets it back or forward during a run. Else why
/// there is none, for the one log line.
pub fn state_of_this_run(
    read: io::Result<(Vec<u8>, FileId)>,
    before: Option<FileId>,
) -> Result<State, String> {
    let (bytes, id) = read.map_err(|e| format!("its status file cannot be read: {e}"))?;
    if before == Some(id) {
        return Err("its status file is a past run's".to_owned());
    }
    State::parse(&bytes).ok_or_else(|| "its status file is not a format 1 status file".to_owned())
}

/// The characters of an unknown failure code that the journal line shows.
const UNKNOWN_CODE_SHOWN: usize = 64;

/// The code of a launch that failed in the launcher's status file: one of the closed list. Else
/// why there is none, for the one log line.
pub fn launch_failed_code(state: &State) -> Result<&str, String> {
    match state.launch_failed.as_deref() {
        None => Err("its status file names no failure".to_owned()),
        Some(code) if launch_codes::known(code) => Ok(code),
        // The file is the game's: a long name of it does not go into the journal whole.
        Some(code) => Err(format!(
            "its status file names an unknown failure {:?}",
            code.chars().take(UNKNOWN_CODE_SHOWN).collect::<String>()
        )),
    }
}

/// The status file of the `.play` app at `rel` below `home`, read without following a link at any
/// step and at most `MAX_STATE_BYTES` (`ruya_fs`), and which file it is, from the open file: what
/// `X11Os::read_play_state` does on Linux.
pub fn read_play_state(home: &Path, rel: &str) -> io::Result<(Vec<u8>, FileId)> {
    ruya_fs::Dir::open(home)?.read_identified(Path::new(rel), MAX_STATE_BYTES)
}

/// The status file of `app_id` below `home` ([`X11Os::read_play_state`]); none for an app that is no
/// `.play`, whose files are not looked at.
fn read_state_of(
    os: &dyn X11Os,
    app_id: &str,
    home: Option<&str>,
) -> Option<io::Result<(Vec<u8>, FileId)>> {
    let rel = play_state::file_in_home(app_id)?;
    Some(match home.filter(|h| h.starts_with('/')) {
        Some(home) => os.read_play_state(Path::new(home), &rel),
        None => Err(io::Error::new(
            io::ErrorKind::NotFound,
            "HOME is not set to an absolute path",
        )),
    })
}

/// Step 6 of the module comment: how the run of `app_id`, which ended with `end`, counts; `before`
/// says which status file there was before the spawn (`state_of_this_run`). For a `.play` app that
/// ended non-zero by itself, its launcher's status file of this run decides: the code of a failed
/// launch, when the run ended with the launcher's own status (`EXIT_LAUNCHER_FAILED`), is told to
/// the manager (`tell_launch_failed`) and the end stays; an exit code the package declares `ok`
/// (`run.exit_codes`) counts as 0. Any other app, end or file changes nothing: `end`,
/// with one log line for a `.play` app's.
fn play_run_end(
    os: &mut dyn X11Os,
    socket: &str,
    app_id: &str,
    home: Option<&str>,
    end: End,
    before: Option<FileId>,
) -> End {
    let End::Code(exit_code @ 1..) = end else {
        return end;
    };
    let Some(read) = read_state_of(os, app_id, home) else {
        return end;
    };
    let no_code = |why: String| format!("{app_id} ended without a launcher's code: {why}");
    let state = match state_of_this_run(read, before) {
        Ok(state) => state,
        Err(why) => {
            os.log(&no_code(why));
            return end;
        }
    };
    let declared_ok = u8::try_from(exit_code).is_ok_and(|c| state.exit_ok.contains(&c));
    let launchers = exit_code == i32::from(play_state::EXIT_LAUNCHER_FAILED);
    match launch_failed_code(&state) {
        Ok(code) if launchers => tell_launch_failed(os, socket, app_id, code),
        _ if declared_ok => {
            os.log(&format!(
                "{app_id} ended with exit code {exit_code}, which its package declares a normal end"
            ));
            return End::Code(0);
        }
        Ok(code) => os.log(&no_code(format!(
            "it ended with {exit_code}, which is not the launcher's, so {code} is not either"
        ))),
        Err(why) => os.log(&no_code(why)),
    }
    end
}

/// Tells the manager a `.play` launcher's code, `STATUS=launch_failed=<code>` and then `BARRIER=1`,
/// waiting at most `BARRIER_WAIT` for the manager to have taken it. One that cannot be sent is one
/// log line: app-run ends as the run did either way.
fn tell_launch_failed(os: &mut dyn X11Os, socket: &str, app_id: &str, code: &str) {
    if let Err(err) = os.notify_manager(socket, &launch_failed_message(code)) {
        os.log(&format!(
            "{app_id} could not start ({code}); the service manager was not told: {err}"
        ));
        return;
    }
    match os.notify_barrier(socket, BARRIER_WAIT) {
        Ok(true) => os.log(&format!("{app_id} could not start: {code}")),
        Ok(false) => os.log(&format!(
            "{app_id} could not start ({code}); the service manager did not take it within {} s",
            BARRIER_WAIT.as_secs()
        )),
        Err(err) => os.log(&format!(
            "{app_id} could not start ({code}); the barrier failed: {err}"
        )),
    }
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
    /// Anything else: exit with this message.
    Bad(String),
}

/// Reads the program's first argument, `verb`, and what follows it.
pub fn subcommand(verb: &str, args: &[String]) -> Subcommand {
    match args {
        [flag, app_id, app_args @ ..] if verb == SUBCOMMAND && flag == X11_FLAG => {
            Subcommand::AppRun {
                mode: DisplayMode::X11,
                app_id: app_id.clone(),
                app_args: app_args.to_vec(),
            }
        }
        [app_id, app_args @ ..] if verb == SUBCOMMAND && app_id != X11_FLAG => {
            Subcommand::AppRun {
                mode: DisplayMode::Wayland,
                app_id: app_id.clone(),
                app_args: app_args.to_vec(),
            }
        }
        [app_id] if verb == X11_CLEANUP => Subcommand::Cleanup {
            app_id: app_id.clone(),
        },
        _ => Subcommand::Bad(format!(
            "usage: ruya-session app-run [--x11] <app id> [launch args] | x11-cleanup <app id> (got {} arguments)",
            args.len() + 1
        )),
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
    /// The profile's home, where a `.play` app's status file is (`play_run_end`).
    pub home: Option<&'a str>,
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
        DisplayMode::Wayland => launch(os, mode, socket, app_id, app_args, &[], env.home),
        DisplayMode::X11 => {
            let Some(server) = x11::start_server(os, app_id, env.runtime_dir, env.wayland_display)
            else {
                return fail;
            };
            let end = launch(
                os,
                mode,
                socket,
                app_id,
                app_args,
                &server.app_env(),
                env.home,
            );
            wait_for_app(os, app_id, end);
            x11::end_server(os, server, end)
        }
    }
}

/// Step 7 of the module comment: after a stop, waits until no scope of the app has a process. At
/// most until `session::STOP_GRACE` after the stop was noted, when `ruya-session` kills what is left;
/// the bound is for a stop without it (systemd's own). An app that has ended is not waited for.
///
/// The scope's SIGTERM may come before ours, and nothing orders them: a run that ended (`end`) by
/// SIGTERM is a stop too. So is a front end that something else ended that way: its app is on our
/// server as well, and the wait is over when its scopes are empty.
fn wait_for_app(os: &mut dyn X11Os, app_id: &str, end: End) {
    if end == End::Signal(libc::SIGTERM) {
        os.note_stop();
    }
    while let Some(age) = os.stop_age() {
        if !os.app_lives(app_id) {
            return;
        }
        if age >= session::STOP_GRACE {
            os.log(&format!(
                "{app_id} still runs {} s after the stop: its X server ends",
                age.as_secs()
            ));
            return;
        }
        os.sleep(READY_POLL);
    }
}

/// Steps 3 to 6 of the module comment.
fn launch(
    os: &mut dyn X11Os,
    mode: DisplayMode,
    socket: &str,
    app_id: &str,
    app_args: &[String],
    display_env: &[EnvChange],
    home: Option<&str>,
) -> End {
    let fail = End::Code(EXIT_LAUNCH_FAILED);
    // Before the spawn: the launcher of this run leaves another file than this one.
    let before = read_state_of(os, app_id, home)
        .and_then(Result::ok)
        .map(|(_, id)| id);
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
        Ok(id) => {
            if mode == DisplayMode::X11 {
                os.hold_stop();
            }
            os.log(&format!("{app_id} is instance {id}"));
        }
        Err(why) => {
            os.log(&format!("{app_id}: {why}; the start fails"));
            os.stop_child(pid, STOP_GRACE);
            return fail;
        }
    }
    match os.wait_child(pid) {
        Ok(end) => play_run_end(os, socket, app_id, home, end, before),
        Err(err) => {
            os.log(&format!("cannot wait for flatpak: {err}"));
            fail
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake_os::{
        dir, file_id, Fake, PlayState, APP, HOME, PLAY, RUNTIME, SOCKET, WAYLAND,
    };

    fn argv(a: &[&str]) -> Vec<String> {
        a.iter().map(|s| s.to_string()).collect()
    }

    fn env() -> Env<'static> {
        Env {
            notify_socket: Some(SOCKET),
            runtime_dir: Some(RUNTIME),
            wayland_display: Some(WAYLAND),
            home: Some(HOME),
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
                subcommand(&args[1], &args[2..]),
                Subcommand::AppRun {
                    mode,
                    app_id: APP.to_owned(),
                    app_args
                }
            );
        }
        assert_eq!(
            subcommand("x11-cleanup", &argv(&[APP])),
            Subcommand::Cleanup {
                app_id: APP.to_owned()
            }
        );
        // A malformed call is refused (RUY-801 review), and so is the X11 helper of before.
        for (verb, bad) in [
            ("x11-cleanup", &[APP, "x"][..]),
            ("app-run", &[]),
            ("app-run", &["--x11"]),
            ("x11-run", &[APP]),
        ] {
            assert!(
                matches!(subcommand(verb, &argv(bad)), Subcommand::Bad(_)),
                "{verb} {bad:?}"
            );
        }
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

    /// RUY-2491: the scope's SIGTERM came first, or nobody stopped the run and something else ended
    /// its front end: the app is waited for as after our own SIGTERM, and app-run ends as the run did.
    #[test]
    fn a_run_that_died_of_sigterm_before_ours_is_a_stop() {
        let secs = Duration::from_secs;
        for (lives, waits) in [
            (None, secs(0)),
            (Some(secs(2)), secs(2)),
            (Some(secs(3600)), session::STOP_GRACE),
        ] {
            let mut os = Fake::new();
            os.app_end = Some(End::Signal(libc::SIGTERM));
            os.app_lives_for = lives;
            assert_eq!(
                app_run(&mut os, DisplayMode::X11),
                End::Signal(libc::SIGTERM)
            );
            assert_eq!(os.age_at_server_stop, Some(waits), "{lives:?}");
        }
        // Another signal or an exit code is not one.
        for end in [End::Signal(9), End::Code(143)] {
            let mut os = Fake::new();
            os.app_end = Some(end);
            os.app_lives_for = Some(secs(3600));
            assert_eq!(app_run(&mut os, DisplayMode::X11), end);
            assert_eq!(os.age_at_server_stop, None, "{end:?}");
        }
    }

    /// RUY-2491: after a stop the X server ends once the app itself has, not with its front end, and
    /// at the latest `session::STOP_GRACE` after the SIGTERM.
    #[test]
    fn the_x_server_outlives_a_stopped_app_that_saves() {
        let secs = Duration::from_secs;
        // How long the app lives on after the SIGTERM, and how long app-run waits for it.
        for (lives, waits) in [
            (None, secs(0)),
            (Some(secs(2)), secs(2)),
            (Some(secs(3600)), session::STOP_GRACE),
        ] {
            let mut os = Fake::new();
            os.app_end = Some(End::Signal(15));
            os.stop_in_run = true;
            os.app_lives_for = lives;
            assert_eq!(app_run(&mut os, DisplayMode::X11), End::Signal(15));
            assert_eq!(os.age_at_server_stop, Some(waits), "{lives:?}");
            assert!(!os.exists(&dir()), "the X server is gone after");
            let gave_up = os.log.iter().any(|l| l.contains("still runs 30 s after"));
            assert_eq!(gave_up, waits == session::STOP_GRACE, "{lives:?}");
        }
        // No stop: nothing is waited for, whatever still runs.
        let mut os = Fake::new();
        os.app_lives_for = Some(secs(3600));
        assert_eq!(app_run(&mut os, DisplayMode::X11), End::Code(0));
        assert_eq!(os.age_at_server_stop, None);
    }

    /// A SIGTERM ends app-run as long as nothing of the app has run (it is held after READY), and in
    /// Wayland mode always: there is no server to keep.
    #[test]
    fn a_stop_is_held_from_ready_on_and_in_x11_mode_only() {
        let mut os = Fake::new();
        app_run(&mut os, DisplayMode::X11);
        let at = |what: &str| os.log.iter().position(|l| l.starts_with(what));
        assert!(at("notify ") < at("hold stop") && at("hold stop") < at("wait "));
        assert!(at("notify ").is_some());
        let mut os = Fake::new();
        app_run(&mut os, DisplayMode::Wayland);
        assert!(!os.holds_stop);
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

    // ---- a .play launcher's code (ADR-060, RUY-1972) -------------------------------------------

    /// The status file before the spawn: a past run's.
    fn past() -> FileId {
        file_id(-86_400, 1)
    }
    /// The one the launcher of this run replaced it with.
    fn fresh() -> FileId {
        file_id(2, 2)
    }

    /// A status file as the launcher writes it, naming `code`, being the file `id`.
    fn status_file(code: Option<&str>, id: FileId) -> PlayState {
        let state = State {
            launch_failed: code.map(str::to_owned),
            ..State::default()
        };
        Some(Ok((state.to_bytes(), id)))
    }

    /// The `.play` app's run ends with `end`; its status file is a past run's before the spawn and
    /// reads as `file` after the end.
    fn play_run(mode: DisplayMode, end: End, file: PlayState) -> (Fake, End) {
        play_run_after(mode, end, status_file(None, past()), file)
    }

    /// `play_run` with the status file read before the spawn, `before`.
    fn play_run_after(
        mode: DisplayMode,
        end: End,
        before: PlayState,
        file: PlayState,
    ) -> (Fake, End) {
        let mut os = Fake::new();
        os.app = PLAY;
        os.app_end = Some(end);
        os.play_state_before = before;
        os.play_state = file;
        let got = run(&mut os, mode, PLAY, &[], &env());
        (os, got)
    }

    const READY: &str = "READY=1\nSTATUS=instance=2468";

    #[test]
    fn the_launchers_code_is_read_back_strictly() {
        for code in launch_codes::ALL {
            let message = launch_failed_message(code);
            let text = message.strip_prefix("STATUS=");
            assert_eq!(text.and_then(parse_launch_failed), Some(code));
        }
        for bad in [
            "",
            "launch_failed=",
            "launch_failed=launch.rom_other",
            "launch_failed=launch.rom_cancelled ",
            " launch_failed=launch.rom_cancelled",
            "launch_failed=launch.rom_cancelled\n",
            "Launch_failed=launch.rom_cancelled",
            "instance=2468",
            "launch.rom_cancelled",
        ] {
            assert_eq!(parse_launch_failed(bad), None, "{bad:?}");
        }
        // The two forms never read as each other.
        assert_eq!(
            parse_status(&launch_failed_message(launch_codes::BUS)[7..]),
            None
        );
    }

    /// Each code: after the run's end, its STATUS, then the barrier, then app-run ends as the run
    /// did, in both modes; the first launch of a game (no file before) counts too.
    #[test]
    fn each_code_is_sent_then_the_barrier_then_the_run_ends_as_it_did() {
        for mode in MODES {
            for code in launch_codes::ALL {
                for before in [None, status_file(None, past())] {
                    let file = status_file(Some(code), fresh());
                    let (os, end) = play_run_after(mode, End::Code(125), before, file);
                    assert_eq!(end, End::Code(125), "{mode:?} {code}");
                    let status = format!("STATUS=launch_failed={code}");
                    assert_eq!(
                        os.sent,
                        [
                            (SOCKET.to_owned(), READY.to_owned()),
                            (SOCKET.to_owned(), status)
                        ],
                        "{mode:?} {code}"
                    );
                    let pid = os.app_pid.expect("the run started");
                    let order: Vec<&String> = os
                        .log
                        .iter()
                        .filter(|l| {
                            l.starts_with("wait ")
                                || l.starts_with("notify ")
                                || l.starts_with("barrier ")
                        })
                        .collect();
                    assert_eq!(
                        order,
                        [
                            &format!("notify {SOCKET}"),
                            &format!("wait {pid}"),
                            &format!("notify {SOCKET}"),
                            &format!("barrier {SOCKET} 5000 ms"),
                        ],
                        "{mode:?} {code}"
                    );
                    assert!(
                        os.log
                            .contains(&format!("log {PLAY} could not start: {code}")),
                        "{mode:?} {code}: {:?}",
                        os.log
                    );
                    if mode == DisplayMode::X11 {
                        assert!(
                            !os.exists(&os.app_dir()),
                            "{code}: the X server is cleaned up"
                        );
                    }
                }
            }
        }
    }

    /// No code, nothing sent: an exit 0 or a signal (whatever the file says), the file of
    /// before the spawn (a past run's), an unknown code, no failure, a damaged file, a missing or unreadable one (too big,
    /// a link: `read_play_state`'s errors), no home. The run's end is app-run's either way.
    #[test]
    fn without_a_code_of_this_run_nothing_is_sent() {
        let code = Some(launch_codes::CANCELLED);
        let damaged = Some(Ok((b"{\"format\":1".to_vec(), fresh())));
        let cases: Vec<(&str, End, PlayState)> = vec![
            ("exit 0", End::Code(0), status_file(code, fresh())),
            ("a signal", End::Signal(9), status_file(code, fresh())),
            ("a past run's", End::Code(125), status_file(code, past())),
            (
                "an unknown code",
                End::Code(125),
                status_file(Some("launch.rom_other"), fresh()),
            ),
            ("status 1", End::Code(1), status_file(code, fresh())),
            ("status 124", End::Code(124), status_file(code, fresh())),
            ("status 126", End::Code(126), status_file(code, fresh())),
            ("no failure", End::Code(125), status_file(None, fresh())),
            ("a damaged file", End::Code(125), damaged),
            ("no file", End::Code(125), None),
            (
                "too big",
                End::Code(125),
                Some(Err(io::ErrorKind::InvalidData)),
            ),
            ("a link", End::Code(125), Some(Err(io::ErrorKind::Other))),
        ];
        for mode in MODES {
            for (case, run_end, file) in cases.iter().cloned() {
                let (os, end) = play_run(mode, run_end, file);
                assert_eq!(end, run_end, "{mode:?} {case}");
                assert_eq!(
                    os.sent,
                    [(SOCKET.to_owned(), READY.to_owned())],
                    "{mode:?} {case}"
                );
                assert!(os.events("barrier").is_empty(), "{mode:?} {case}");
                let explained = os.log.iter().any(|l| {
                    l.starts_with(&format!("log {PLAY} ended without a launcher's code: "))
                });
                let ran_ok = matches!(run_end, End::Code(1..));
                assert_eq!(explained, ran_ok, "{mode:?} {case}: {:?}", os.log);
            }
        }
        // Another app's failed run is not read at all (the fake fails a read of any other file).
        let mut os = Fake::new();
        os.app_end = Some(End::Code(125));
        os.play_state = status_file(code, fresh());
        assert_eq!(app_run(&mut os, DisplayMode::Wayland), End::Code(125));
        assert_eq!(os.sent.len(), 1);
        // No home: nothing read, one line.
        let mut os = Fake::new();
        os.app_end = Some(End::Code(125));
        os.play_state = status_file(code, fresh());
        let e = Env {
            home: None,
            ..env()
        };
        assert_eq!(
            run(&mut os, DisplayMode::Wayland, PLAY, &[], &e),
            End::Code(125)
        );
        assert_eq!(os.sent.len(), 1);
        assert!(
            os.log.iter().any(|l| l.contains("HOME is not set")),
            "{:?}",
            os.log
        );
    }

    /// A barrier the manager does not close in time, or one that cannot be sent: app-run still
    /// ends as the run did (the code may be lost; the shell then says what it said before).
    #[test]
    fn a_barrier_that_runs_out_still_ends_as_the_run_did() {
        for mode in MODES {
            for times_out in [true, false] {
                let mut os = Fake::new();
                os.app = PLAY;
                os.app_end = Some(End::Code(125));
                os.play_state = status_file(Some(launch_codes::BUS), fresh());
                os.barrier_times_out = times_out;
                os.barrier_fails = !times_out;
                assert_eq!(
                    run(&mut os, mode, PLAY, &[], &env()),
                    End::Code(125),
                    "{mode:?}"
                );
                assert_eq!(os.sent.len(), 2, "{mode:?}");
                assert_eq!(os.events("barrier").len(), 1, "{mode:?}");
                let said = if times_out {
                    "the service manager did not take it within 5 s"
                } else {
                    "the barrier failed"
                };
                assert!(
                    os.log.iter().any(|l| l.contains(said)),
                    "{mode:?}: {:?}",
                    os.log
                );
            }
        }
    }

    // ---- the exit codes a package declares (ADR-060 amendment 1, RUY-2022) --------------------

    /// A status file as the launcher leaves it when it starts a game that declares `ok`.
    fn started_file(ok: &[u8], id: FileId) -> PlayState {
        let state = State {
            exit_ok: ok.iter().copied().collect(),
            ..State::default()
        };
        Some(Ok((state.to_bytes(), id)))
    }

    /// A game that ends by itself with a code its package declares: app-run ends 0 in both modes
    /// and the journal names the real code; the manager is told nothing more than READY.
    #[test]
    fn a_declared_exit_code_is_a_normal_end() {
        for mode in MODES {
            for code in [1, 42, 124] {
                let file = started_file(&[1, 42, 124], fresh());
                let (os, end) = play_run(mode, End::Code(code), file);
                assert_eq!(end, End::Code(0), "{mode:?} {code}");
                let line = format!(
                    "log {PLAY} ended with exit code {code}, which its package declares a normal end"
                );
                assert!(os.log.contains(&line), "{mode:?}: {:?}", os.log);
                assert_eq!(os.sent, [(SOCKET.to_owned(), READY.to_owned())]);
                assert!(os.events("barrier").is_empty(), "{mode:?} {code}");
            }
        }
    }

    /// Today's result for everything else: another code, a signal, the launcher's own failure
    /// (125, whatever the file says), a file of another run and a damaged one. The old file with
    /// status 1 is a Flatpak failure before the launcher ran, for a game that declares 1.
    #[test]
    fn an_exit_code_is_not_ok_without_this_runs_word_for_it() {
        let all: Vec<u8> = (1..=16).collect();
        let forged = br#"{"format":1,"epoch":0,"exit_ok":[1,125]}"#.to_vec();
        let cases: Vec<(&str, End, PlayState)> = vec![
            ("unlisted", End::Code(17), started_file(&all, fresh())),
            ("none declared", End::Code(1), started_file(&[], fresh())),
            ("a signal", End::Signal(1), started_file(&all, fresh())),
            (
                "the launcher's",
                End::Code(125),
                started_file(&all, fresh()),
            ),
            ("a forged 125", End::Code(125), Some(Ok((forged, fresh())))),
            ("over a byte", End::Code(257), started_file(&all, fresh())),
            (
                "a past run's file",
                End::Code(1),
                started_file(&all, past()),
            ),
            (
                "damaged",
                End::Code(1),
                Some(Ok((b"{\"exit_ok\":[1]".to_vec(), fresh()))),
            ),
            ("no file", End::Code(1), None),
        ];
        for mode in MODES {
            for (case, run_end, file) in cases.iter().cloned() {
                let (os, end) = play_run(mode, run_end, file);
                assert_eq!(end, run_end, "{mode:?} {case}");
                assert_eq!(os.sent.len(), 1, "{mode:?} {case}: only READY");
            }
        }
    }

    /// Which run a status file is of, whatever the clock did meanwhile: this one's exactly when it is
    /// not the file of before the spawn. A clock set during the run (a console without a good one,
    /// once the network is up) gives a file of this run any time at all.
    #[test]
    fn a_status_file_is_this_runs_when_it_is_not_the_one_of_before() {
        type Before = Option<Result<FileId, io::ErrorKind>>;
        let before = Some(Ok(past()));
        let cases: Vec<(&str, Before, FileId, bool)> = vec![
            ("replaced", before, fresh(), true),
            (
                "the clock set back an hour after the launcher wrote it",
                before,
                file_id(3_600, 2),
                true,
            ),
            (
                "the clock set back before the launcher wrote it: older than the past run's",
                before,
                file_id(-90_000, 2),
                true,
            ),
            (
                "the launcher never ran, the clock set forward past the old file's time",
                Some(Ok(file_id(1_800, 1))),
                file_id(1_800, 1),
                false,
            ),
            ("the launcher never ran", before, past(), false),
            ("the first launch", None, fresh(), true),
            (
                "unreadable before",
                Some(Err(io::ErrorKind::InvalidData)),
                fresh(),
                true,
            ),
            (
                "replaced at the old file's very time",
                before,
                file_id(-86_400, 2),
                true,
            ),
            (
                "the inode used again after two saves",
                before,
                file_id(2, 1),
                true,
            ),
            (
                "rewritten in place by the game",
                before,
                file_id(500, 2),
                true,
            ),
        ];
        for mode in MODES {
            for (case, before, after, this_run) in cases.iter().cloned() {
                let before: PlayState = before.map(|r| r.map(|id| (b"{}".to_vec(), id)));
                // A declared code, and the code of a failed launch: one rule for both.
                let (_, end) = play_run_after(
                    mode,
                    End::Code(42),
                    before.clone(),
                    started_file(&[42], after),
                );
                let want = if this_run { 0 } else { 42 };
                assert_eq!(end, End::Code(want), "{mode:?} {case}");
                let failed = status_file(Some(launch_codes::CANCELLED), after);
                let (os, end) = play_run_after(mode, End::Code(125), before, failed);
                assert_eq!(end, End::Code(125), "{mode:?} {case}");
                assert_eq!(os.sent.len(), 1 + usize::from(this_run), "{mode:?} {case}");
            }
        }
    }

    /// A code is the launcher's only from a run that ended with its status (125, which no package
    /// can declare): in a file the game wrote beside a declared status, the declared one counts.
    #[test]
    fn a_code_beside_a_declared_status_is_not_a_failed_launch() {
        let state = State {
            launch_failed: Some(launch_codes::BUS.to_owned()),
            exit_ok: [1].into(),
            ..State::default()
        };
        for mode in MODES {
            let file = Some(Ok((state.to_bytes(), fresh())));
            let (os, end) = play_run(mode, End::Code(1), file);
            assert_eq!(end, End::Code(0), "{mode:?}");
            assert_eq!(os.sent.len(), 1, "{mode:?}: only READY");
        }
    }

    /// The X server that stopped under the game is still a crash: a declared code there is one of
    /// a game that lost its display.
    #[test]
    fn a_declared_code_does_not_hide_a_stopped_x_server() {
        let mut os = Fake::new();
        os.app = PLAY;
        os.app_end = Some(End::Code(42));
        os.play_state = started_file(&[42], fresh());
        os.xwl_dies_in_run = true;
        assert_eq!(
            run(&mut os, DisplayMode::X11, PLAY, &[], &env()),
            End::Code(1)
        );
    }

    #[test]
    fn an_unknown_code_is_cut_short_in_the_log_line() {
        let long = "é".repeat(UNKNOWN_CODE_SHOWN + 1);
        let read = status_file(Some(&long), fresh()).expect("a file");
        let state = state_of_this_run(read.map_err(io::Error::from), None).expect("this run's");
        let why = launch_failed_code(&state).expect_err("unknown");
        let shown = format!("{:?}", "é".repeat(UNKNOWN_CODE_SHOWN));
        assert!(why.ends_with(&shown), "{why}");
    }

    /// The real reader (`read_play_state`): the file's bytes and which file it is; a file over
    /// `MAX_STATE_BYTES` and a missing one are errors.
    #[test]
    fn the_status_file_is_read_capped_with_its_identity() {
        let tmp = tempfile::tempdir().expect("tmp");
        let rel = ruya_play_format::state::file_in_home(PLAY).expect("a .play id");
        let path = tmp.path().join(&rel);
        assert_eq!(
            read_play_state(tmp.path(), &rel).map_err(|e| e.kind()),
            Err(io::ErrorKind::NotFound)
        );
        std::fs::create_dir_all(path.parent().expect("folder")).expect("folders");
        let bytes = status_file(Some(launch_codes::MISMATCH), fresh())
            .and_then(Result::ok)
            .expect("bytes")
            .0;
        std::fs::write(&path, &bytes).expect("file");
        let read = || read_play_state(tmp.path(), &rel);
        let state = state_of_this_run(read(), None).expect("the first run's file");
        assert_eq!(launch_failed_code(&state), Ok(launch_codes::MISMATCH));
        let before = read().expect("read").1;
        assert!(
            state_of_this_run(read(), Some(before)).is_err(),
            "untouched since"
        );
        // Replaced as the launcher does it, with the same bytes.
        ruya_fs::Dir::open(tmp.path())
            .and_then(|home| home.write(Path::new(&rel), &bytes))
            .expect("replaced");
        assert!(state_of_this_run(read(), Some(before)).is_ok());
        std::fs::write(&path, vec![b' '; MAX_STATE_BYTES as usize + 1]).expect("big");
        assert_eq!(
            read_play_state(tmp.path(), &rel).map_err(|e| e.kind()),
            Err(io::ErrorKind::InvalidData)
        );
    }

    /// A link anywhere below the home, the file or a folder on the way, is not followed.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_link_to_a_status_file_is_not_followed() {
        let tmp = tempfile::tempdir().expect("tmp");
        let rel = ruya_play_format::state::file_in_home(PLAY).expect("a .play id");
        let home = tmp.path().join("home");
        let elsewhere = tmp.path().join("elsewhere");
        std::fs::create_dir_all(&elsewhere).expect("folder");
        let real = elsewhere.join("state.json");
        let bytes = status_file(Some(launch_codes::BUS), fresh())
            .and_then(Result::ok)
            .expect("bytes")
            .0;
        std::fs::write(&real, bytes).expect("file");
        let path = home.join(&rel);
        std::fs::create_dir_all(path.parent().expect("folder")).expect("folders");
        std::os::unix::fs::symlink(&real, &path).expect("link");
        assert!(read_play_state(&home, &rel).is_err(), "the file is a link");
        std::fs::remove_file(&path).expect("unlink");
        // The app's data folder a link to another folder holding a status file.
        let data = home.join(format!(".var/app/{PLAY}/data"));
        std::fs::remove_dir_all(&data).expect("data");
        std::fs::create_dir_all(elsewhere.join(".ruya-play")).expect("folder");
        std::fs::rename(&real, elsewhere.join(".ruya-play/state.json")).expect("move");
        std::os::unix::fs::symlink(&elsewhere, &data).expect("link");
        assert!(
            read_play_state(&home, &rel).is_err(),
            "a folder on the way is a link"
        );
    }
}
