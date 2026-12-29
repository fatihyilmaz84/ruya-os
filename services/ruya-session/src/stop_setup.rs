//! The Stop of an app whose sandbox is still being set up (RUY-2097).
//!
//! `flatpak run` moves into its scope, then `bwrap` builds the sandbox and starts the app in it. A
//! SIGTERM that comes in between is lost: `bwrap` goes on and starts an app that never hears of the
//! stop (Dell, Flatpak 1.18.6, about 20 ms: 59 of 88 such starts lived on, and none of 92 with an
//! app process). So every stop of an app (Close app, a power off, the service's own) asks first,
//! once: `ruya-session kill-setup <scope>...`, run as the profile user in its manager like
//! `steam-probe` (`spawner::kill_setup_command`), reads the processes of the app's scopes, and when
//! every one is **known setup** it ends the scopes with SIGKILL (`cgroup.kill`): nothing of the app
//! has run, so there is nothing it could save. In every other case it does nothing, and the SIGTERM
//! of `systemctl stop` follows as ever. A child instance's stop (a Steam game) does not ask: its
//! scope runs the runtime's own `bwrap`.
//!
//! **Known setup** (`only_setup`) is a closed list of files of the image (`SETUP_PROGRAMS`):
//! `flatpak`, `bwrap` and the sandbox's `xdg-dbus-proxy` with the shell that starts it
//! (`/usr/libexec/ruyaos/dbus-proxy`, RUY-2491), which are all that runs in a scope before the app.
//! A process is one of them when `/proc/<pid>/exe` **is** that file (device and inode), not by its
//! name or arguments, which it can set itself; the sandbox's own `/usr/bin/bwrap` is another file. A process that cannot be read, or has just ended, counts as the app's, and so does a scope
//! that cannot be read, and one with a cgroup below it: `cgroup.kill` ends what runs there too, and
//! `cgroup.procs` does not list it (RUY-2173). Any doubt is the SIGTERM.
//!
//! Reading and killing are two steps, some microseconds to a few milliseconds apart: an app process
//! that starts in between is killed in the first moments of its own code, without a SIGTERM: it has
//! nothing to save yet. Without the helper a power off right after a start would wait `STOP_GRACE`
//! for an app that never heard of it (RUY-2491).

use std::path::{Path, PathBuf};

use crate::steam_probe::{
    own_app_slice, read_capped, scope_dir, scope_pids, valid_scope, MAX_PROCS, MAX_SMALL_FILE,
};

/// The subcommand of `ruya-session` that runs this.
pub const SUBCOMMAND: &str = "kill-setup";
/// The programs that run in an app's scope before the app does (the module text says why these).
pub const SETUP_PROGRAMS: &[&str] = &[
    "/usr/bin/flatpak",
    "/usr/bin/bwrap",
    "/usr/bin/xdg-dbus-proxy",
    // The shell of `/usr/libexec/ruyaos/dbus-proxy`, until its exec.
    "/usr/bin/sh",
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

/// Has the scope with this folder no cgroup below it? By `nr_descendants` in its `cgroup.stat`; false
/// when that cannot be read.
fn no_cgroup_below(dir: &Path) -> bool {
    read_capped(dir.join("cgroup.stat"), MAX_SMALL_FILE)
        .and_then(|stat| String::from_utf8(stat).ok())
        .is_some_and(|stat| stat.lines().any(|line| line == "nr_descendants 0"))
}

/// Does known setup, and nothing else, run in the scopes with these folders? `program_of` is the
/// program of a process. The cgroups below are looked for after the list of processes: one that left
/// the scope for a cgroup of its own before the list is then seen by that cgroup.
fn setup_alone(
    dirs: &[PathBuf],
    setup: &[Program],
    program_of: impl Fn(u32) -> Option<Program>,
) -> bool {
    let mut running = Vec::new();
    for dir in dirs {
        let Some(pids) = scope_pids(dir) else {
            return false;
        };
        running.extend(pids.into_iter().map(&program_of));
    }
    only_setup(&running, setup) && dirs.iter().all(|dir| no_cgroup_below(dir))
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
    let dirs: Vec<PathBuf> = scopes.iter().map(|s| scope_dir(&slice, s)).collect();
    if !setup_alone(&dirs, &setup, |pid| program(&format!("/proc/{pid}/exe"))) {
        return LEFT_EXIT;
    }
    for dir in &dirs {
        if let Err(err) = std::fs::write(dir.join("cgroup.kill"), "1") {
            eprintln!(
                "ruya-session {SUBCOMMAND}: cannot end {}: {err}",
                dir.display()
            );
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
    const SHELL: Program = (1, 13);
    const SETUP: &[Program] = &[FLATPAK, BWRAP, PROXY, SHELL];

    /// What the Dell's scope of a starting app held, moment by moment (RUY-2097).
    #[test]
    fn known_setup_is_every_step_before_the_app() {
        for running in [
            vec![FLATPAK],
            vec![FLATPAK, BWRAP, BWRAP],
            vec![FLATPAK, BWRAP, SHELL],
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

    /// The bus proxy's start script (RUY-2491) runs in the scope before the app does: its shell and the
    /// program it becomes are both on the list, or a stop in that moment would be taken for the app's.
    #[test]
    fn what_starts_the_bus_proxy_is_known_setup() {
        let script = include_str!("../../../image/rootfs/usr/libexec/ruyaos/dbus-proxy");
        let shell = script.lines().next().and_then(|l| l.strip_prefix("#!"));
        let proxy = script.lines().find_map(|l| l.strip_prefix("exec "));
        for program in [shell, proxy.and_then(|l| l.split(' ').next())] {
            let program = program.expect("the script names it");
            assert!(SETUP_PROGRAMS.contains(&program), "{program}");
        }
    }

    /// Two scopes in set-up, as the kernel shows them, then each doubt about the second one.
    #[test]
    fn a_scope_with_a_cgroup_below_it_is_left() {
        const ALONE: &str = "nr_descendants 0\nnr_dying_descendants 2\n";
        let tmp = tempfile::tempdir().expect("tmp");
        let dirs = [tmp.path().join("one.scope"), tmp.path().join("two.scope")];
        let write = |dir: &Path, file: &str, text: &str| {
            std::fs::write(dir.join(file), text).expect("write");
        };
        for (dir, pids) in dirs.iter().zip(["100\n101\n", "102\n"]) {
            std::fs::create_dir(dir).expect("scope");
            write(dir, "cgroup.procs", pids);
            write(dir, "cgroup.stat", ALONE);
        }
        let alone = || {
            setup_alone(&dirs, SETUP, |pid| match pid {
                100 => Some(FLATPAK),
                101 | 102 => Some(BWRAP),
                _ => None,
            })
        };
        assert!(alone(), "set-up in both");

        for stat in [
            "nr_descendants 1\nnr_dying_descendants 0\n",
            "nr_dying_descendants 0\n",
            "",
        ] {
            write(&dirs[1], "cgroup.stat", stat);
            assert!(!alone(), "{stat:?}");
        }
        std::fs::remove_file(dirs[1].join("cgroup.stat")).expect("remove");
        assert!(!alone(), "cgroup.stat cannot be read");
        write(&dirs[1], "cgroup.stat", ALONE);
        assert!(alone(), "set-up in both again");

        write(&dirs[1], "cgroup.procs", "102\n103\n");
        assert!(!alone(), "an app process in the second scope");
        std::fs::remove_file(dirs[1].join("cgroup.procs")).expect("remove");
        assert!(!alone(), "its processes cannot be read");
    }

    #[test]
    fn a_bad_call_ends_nothing() {
        assert_eq!(main_step(&[]), 2);
        assert_eq!(main_step(&["../x.scope".to_owned()]), 2);
        let good = "app-flatpak-org.example.App-1.scope".to_owned();
        assert_eq!(main_step(&[good, "user.slice".to_owned()]), 2);
    }
}
