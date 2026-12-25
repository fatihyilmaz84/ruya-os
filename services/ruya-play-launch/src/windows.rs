//! The end of a Windows game (RUY-2273), the rules without the system: [`crate::supervise`] is
//! their one user.
//!
//! A game under Wine or Proton is a tree of processes around one `wineserver`. When the game ends by
//! itself the server ends the rest. A Stop is another matter: systemd sends SIGTERM to every
//! process of the game's scope, and the server ends on it at once; every Windows process dies then,
//! by that signal or at its next call to the server. One can stay: the `winedevice.exe` that has
//! loaded SDL for the pads catches SIGTERM (SDL's own handler) and waits for ever for work nobody
//! can send. The sandbox ends with its last process, so that one held it for the 30 s of systemd's
//! stop timeout.
//!
//! So the rule is about the server, not about names of helpers: **once the program the launcher
//! started has ended and no `wineserver` is left, no Windows program can still run**, and what is left
//! after [`GRACE`] is ended with SIGKILL. While a server runs, nothing is touched: a launcher that
//! handed over to the game and ended is a game that still runs, and so is one that takes its time to
//! save.
//!
//! A native game, an emulator and an engine have no such sign: a process that is left there may be
//! the game itself, started by a script, or be saving. They are `exec`ed as before and end when their
//! last process does.

use std::collections::BTreeSet;
use std::time::{Duration, Instant};

/// How long what is left may take to end by itself, after the program and the server have ended.
pub const GRACE: Duration = Duration::from_secs(1);

/// The name of Wine's server process: its program's file name, which a Windows process has never
/// (Wine names those after their `.exe`).
const SERVER: &str = "wineserver";

/// A process as `/proc/<pid>/stat` shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Proc {
    /// Its id.
    pub pid: i32,
    /// Its parent's id.
    pub parent: i32,
    /// Its name, as the kernel cut it (15 bytes). The game's text: compared or cleaned, never trusted.
    pub name: String,
}

impl Proc {
    /// The process of one `/proc/<pid>/stat` line: `pid (name) state parent ...`. The name may hold
    /// spaces and brackets itself, so it ends at the last bracket.
    pub fn parse(stat: &str) -> Option<Proc> {
        let (pid, rest) = stat.split_once(" (")?;
        let (name, rest) = rest.rsplit_once(") ")?;
        Some(Proc {
            pid: pid.parse().ok()?,
            parent: rest.split_ascii_whitespace().nth(1)?.parse().ok()?,
            name: name.to_string(),
        })
    }
}

/// Whether a `wineserver` runs among the processes `me` started, at any depth. One that somebody
/// else runs is not ours to wait for.
pub fn server_runs(me: i32, procs: &[Proc]) -> bool {
    let mut ours = BTreeSet::from([me]);
    loop {
        let before = ours.len();
        ours.extend(
            procs
                .iter()
                .filter(|p| ours.contains(&p.parent))
                .map(|p| p.pid)
                .collect::<Vec<_>>(),
        );
        if ours.len() == before {
            break;
        }
    }
    procs
        .iter()
        .any(|p| p.pid != me && ours.contains(&p.pid) && p.name == SERVER)
}

/// What is left of the game once the program the launcher started has ended.
#[derive(Debug)]
pub struct Rest {
    grace: Duration,
    /// Since when no server has run.
    since: Option<Instant>,
}

impl Rest {
    /// Nothing seen yet; `grace` as [`GRACE`].
    pub fn new(grace: Duration) -> Self {
        Rest { grace, since: None }
    }

    /// Whether what is left is ended now, `server` saying whether a server runs at `now`.
    pub fn over(&mut self, now: Instant, server: bool) -> bool {
        if server {
            self.since = None;
            return false;
        }
        now.duration_since(*self.since.get_or_insert(now)) >= self.grace
    }
}

/// The launcher's own exit status for a game that ended with `code`, or by `signal`: the status
/// the sandbox reports for a game that replaced the launcher (bubblewrap's `128 + signal`), so
/// nobody outside sees which of the two it was.
pub fn exit_status(code: Option<i32>, signal: Option<i32>) -> u8 {
    let status = match (code, signal) {
        (Some(code), _) => code,
        (None, Some(signal)) => 128 + signal,
        (None, None) => 255,
    };
    u8::try_from(status & 0xff).unwrap_or(255)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn proc(pid: i32, parent: i32, name: &str) -> Proc {
        Proc {
            pid,
            parent,
            name: name.into(),
        }
    }

    #[test]
    fn a_stat_line_gives_the_process_whatever_its_name_holds() {
        assert_eq!(
            Proc::parse("137 (winedevice.exe) S 2 137 137 0 -1 4194560"),
            Some(proc(137, 2, "winedevice.exe"))
        );
        assert_eq!(
            Proc::parse("9 (a) S 1 (b) R 4 9 9"),
            Some(proc(9, 4, "a) S 1 (b"))
        );
        for bad in ["", "7", "7 (x", "7 (x) S", "x (x) S 1", "7 (x) S y"] {
            assert_eq!(Proc::parse(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn a_server_counts_at_any_depth_below_the_launcher_and_nowhere_else() {
        let below = [
            proc(2, 1, "ruya-play-launc"),
            proc(9, 7, "wineserver"),
            proc(7, 2, "python3"),
        ];
        assert!(server_runs(2, &below));
        let elsewhere = [
            proc(2, 1, "ruya-play-launc"),
            proc(7, 2, "winedevice.exe"),
            proc(9, 1, "wineserver"),
        ];
        assert!(!server_runs(2, &elsewhere));
        assert!(!server_runs(2, &[proc(2, 1, "wineserver")]), "not itself");
        assert!(!server_runs(2, &[proc(7, 2, "wineserver.exe")]));
    }

    #[test]
    fn the_rest_ends_one_grace_after_the_server() {
        let t = Instant::now();
        let at = |ms: u64| t + Duration::from_millis(ms);
        let mut rest = Rest::new(Duration::from_secs(1));
        assert!(!rest.over(at(0), true));
        assert!(!rest.over(at(60_000), true), "a game that was handed over");
        assert!(!rest.over(at(60_100), false));
        assert!(!rest.over(at(61_099), false));
        assert!(rest.over(at(61_100), false));
        // A server that is there again is a game that runs again: the grace starts afresh.
        assert!(!rest.over(at(61_200), true));
        assert!(!rest.over(at(61_300), false));
        assert!(rest.over(at(62_300), false));
    }

    #[test]
    fn the_status_is_the_one_the_sandbox_gives_the_game_itself() {
        assert_eq!(exit_status(Some(0), None), 0);
        assert_eq!(exit_status(Some(99), None), 99);
        assert_eq!(exit_status(None, Some(15)), 143);
        assert_eq!(exit_status(None, Some(9)), 137);
        assert_eq!(exit_status(None, None), 255);
    }
}
