//! The Stop of an app whose sandbox is still being set up (RUY-2097).
//!
//! `flatpak run` moves into its scope, then `bwrap` builds the sandbox and starts the app in it. A
//! SIGTERM that comes in between is lost: `bwrap` goes on and starts an app that never hears of the
//! stop (Dell, Flatpak 1.18.6, about 20 ms: 59 of 88 such starts lived on, and none of 92 with an
//! app process). So the Stop asks first, once: `ruya-session kill-setup <scope>...`, run as the
//! profile user in its manager like `steam-probe` (`spawner::kill_setup_command`), reads the
//! processes of the app's scopes, and when every one is **known setup** it ends the scopes with
//! SIGKILL (`cgroup.kill`): nothing of the app has run, so there is nothing it could save. In every
//! other case it does nothing, and the SIGTERM of `systemctl stop` follows as ever.
//!
//! **Known setup** (`only_setup`) is a closed list of files of the image (`SETUP_PROGRAMS`):
//! `flatpak`, `bwrap` and the sandbox's `xdg-dbus-proxy`, which are all that runs in a scope before
//! the app. A process is one of them when `/proc/<pid>/exe` **is** that file (device and inode), not
//! by its name or arguments, which it can set itself; the sandbox's own `/usr/bin/bwrap` is another
//! file. A process that cannot be read, or has just ended, counts as the app's, and so does a scope
//! that cannot be read: any doubt is the SIGTERM.
//!
//! Reading and killing are two steps, some microseconds to a few milliseconds apart: an app process
//! that starts in between is killed in the first moments of its own code, without a SIGTERM. That is
//! why only a Stop the player or the shell asked for (`spawner::StopBy::Player`) goes this way,
//! never the end of a session, a power off, or the stop of a run the service itself gives up.

use crate::steam_probe::{own_app_slice, scope_pids, valid_scope, MAX_PROCS};

/// The subcommand of `ruya-session` that runs this.
pub const SUBCOMMAND: &str = "kill-setup";
/// The programs that run in an app's scope before the app does (the module text says why these).
pub const SETUP_PROGRAMS: &[&str] = &[
    "/usr/bin/flatpak",
    "/usr/bin/bwrap",
    "/usr/bin/xdg-dbus-proxy",
];
/// The helper's exit status when it ended the scopes; any other end: they are as they were.
pub const KILLED_EXIT: i32 = 0;
/// The exit status when something else than setup runs there, or it cannot tell.
pub const LEFT_EXIT: i32 = 3;

/// A file by its device and inode.
pub type Program = (u64, u64);

/// Is everything that runs known sandbox setup? `running` is the program of each process, `None`
/// for one that could not be read. False when nothing runs, which tells nothing, and for a list as
/// long as `scope_pids` reads at most: there may be more.
pub fn only_setup(running: &[Option<Program>], setup: &[Program]) -> bool {
    (1..MAX_PROCS).contains(&running.len())
        && running
            .iter()
            .all(|p| p.is_some_and(|p| setup.contains(&p)))
}

/// The file `path` leads to (a `/proc/<pid>/exe` leads to the program itself, whatever its mount
/// namespace calls it).
#[cfg(unix)]
fn program(path: &str) -> Option<Program> {
    use std::os::unix::fs::MetadataExt;
    let meta = std::fs::metadata(path).ok()?;
    Some((meta.dev(), meta.ino()))
}

/// Scopes and `/proc` are Linux's: elsewhere nothing is known.
#[cfg(not(unix))]
fn program(_path: &str) -> Option<Program> {
    None
}

/// The helper's main: `KILLED_EXIT` when it ended the scopes, `LEFT_EXIT` when it left them, 2 for a
/// bad call, 1 when it could not work.
pub fn main_step(scopes: &[String]) -> i32 {
    if scopes.is_empty() || !scopes.iter().all(|s| valid_scope(s)) {
        eprintln!("ruya-session {SUBCOMMAND}: usage: {SUBCOMMAND} <scope>...");
        return 2;
    }
    let Some(slice) = own_app_slice() else {
        eprintln!("ruya-session {SUBCOMMAND}: not running in a user manager");
        return 1;
    };
    let setup: Vec<Program> = SETUP_PROGRAMS.iter().filter_map(|p| program(p)).collect();
    let mut running = Vec::new();
    for scope in scopes {
        let Some(pids) = scope_pids(&slice, scope) else {
            return LEFT_EXIT;
        };
        running.extend(pids.iter().map(|pid| program(&format!("/proc/{pid}/exe"))));
    }
    if !only_setup(&running, &setup) {
        return LEFT_EXIT;
    }
    for scope in scopes {
        if let Err(err) = std::fs::write(format!("/sys/fs/cgroup{slice}/{scope}/cgroup.kill"), "1")
        {
            eprintln!("ruya-session {SUBCOMMAND}: cannot end {scope}: {err}");
            return 1;
        }
    }
    KILLED_EXIT
}

#[cfg(test)]
mod tests {
    use super::*;

    const FLATPAK: Program = (1, 10);
    const BWRAP: Program = (1, 11);
    const PROXY: Program = (1, 12);
    const SETUP: &[Program] = &[FLATPAK, BWRAP, PROXY];

    /// What the Dell's scope of a starting app held, moment by moment (RUY-2097).
    #[test]
    fn known_setup_is_every_step_before_the_app() {
        for running in [
            vec![FLATPAK],
            vec![FLATPAK, BWRAP, BWRAP],
            vec![FLATPAK, BWRAP, PROXY],
            vec![BWRAP, BWRAP, PROXY],
            vec![BWRAP, BWRAP, BWRAP, PROXY],
        ] {
            let running: Vec<_> = running.into_iter().map(Some).collect();
            assert!(only_setup(&running, SETUP), "{running:?}");
        }
    }

    #[test]
    fn any_other_process_or_doubt_is_the_app() {
        let started = [BWRAP, BWRAP, BWRAP, PROXY].map(Some);
        // The app's shell, and the runtime's own bwrap on another device: neither is on the list.
        for app in [Some((2, 77)), Some((2, 11)), None] {
            let mut running = started.to_vec();
            running.push(app);
            assert!(!only_setup(&running, SETUP), "{app:?}");
        }
        assert!(!only_setup(&[], SETUP), "nothing runs: nothing is known");
        assert!(!only_setup(&vec![Some(BWRAP); MAX_PROCS], SETUP), "cut off");
        assert!(!only_setup(&started, &[]), "the image's files unknown");
        assert!(!only_setup(&started, &[FLATPAK, BWRAP]), "one of them");
    }

    #[test]
    fn a_bad_call_ends_nothing() {
        assert_eq!(main_step(&[]), 2);
        assert_eq!(main_step(&["../x.scope".to_owned()]), 2);
        let good = "app-flatpak-org.example.App-1.scope".to_owned();
        assert_eq!(main_step(&[good, "user.slice".to_owned()]), 2);
    }
}
