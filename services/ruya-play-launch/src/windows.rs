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
//! started has ended and no `wineserver` is left, no Windows program can still run**, and after a Stop
//! what is left is ended with SIGKILL, [`AFTER_STOP`] later. While a server runs, nothing is touched: it
//! may still write the registry.
//!
//! **Without a Stop nothing is ended.** A server that is not there may still come, and no time says
//! that it will not: a start script that is slow, a game that starts itself again, either of them
//! paused meanwhile. A server whose last program ends by itself ends its helpers too, so only one that
//! crashed leaves them; the game then counts as running until the player stops it.
//!
//! **Then the registry is flushed** ([`flush_registry`], RUY-2375). The server writes it as it ends, by
//! a rename without a flush, so a power cut soon after could leave it empty, and settings and saves
//! with it. The flush delays the end the shell sees, so it is of these files alone: a flush of the
//! whole disk (`LaunchOs::sync`) would wait for every download that is being written.
//!
//! A native game, an emulator and an engine have no such sign: a process that is left there may be
//! the game itself, started by a script, or be saving. They are `exec`ed as before and end when their
//! last process does.

use crate::os::LaunchOs;
use std::collections::BTreeSet;
use std::time::{Duration, Instant};

/// After a stop: how long what is left may take to end by itself, once the program and the server
/// have ended.
pub const AFTER_STOP: Duration = Duration::from_secs(1);

/// What the names of Wine's own server programs start with (`wineserver`, `wineserver64`).
const SERVER: &str = "wineserver";
/// The most bytes of a process's name that the kernel keeps (`TASK_COMM_LEN` without its NUL).
const NAME_BYTES: usize = 15;

/// How the server of a game's Wine is known among the processes: by its program's file name.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Server {
    /// The name of the runner's own `entry.wineserver`, as the kernel cuts it.
    own: Option<String>,
}

impl Server {
    /// The server of a runner whose `entry.wineserver` is `path`; Proton names none.
    pub fn new(path: Option<&str>) -> Self {
        let own = path.and_then(|p| p.rsplit('/').next()).map(|name| {
            let bytes = name.as_bytes();
            // As `/proc` is read: a character that the cut splits is a replacement character.
            String::from_utf8_lossy(&bytes[..bytes.len().min(NAME_BYTES)]).into_owned()
        });
        Server { own }
    }

    /// Whether a process called `name` counts as the server. The runner's entry may be a script that
    /// becomes `wineserver64`, so both names count. One too many only makes the launcher wait.
    fn is(&self, name: &str) -> bool {
        name.starts_with(SERVER) || self.own.as_deref() == Some(name)
    }
}

/// The Wine under a game.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Wine {
    /// How its server is known.
    pub server: Server,
    /// `${data}`.
    pub data: String,
    /// The prefix, below it.
    pub prefix: String,
}

/// The files Wine's server keeps the registry in, in the prefix.
pub const REGISTRY: [&str; 3] = ["system.reg", "user.reg", "userdef.reg"];

/// Flush the registry of the game that has just ended with its server. The journal says how long it
/// took; one that fails changes nothing for the player, and the game's own status stands.
pub fn flush_registry(os: &mut dyn LaunchOs, wine: &Wine) {
    let start = Instant::now();
    match os.sync_files(&wine.data, &wine.prefix, &REGISTRY) {
        Ok(0) => {}
        Ok(_) => os.log(&format!(
            "the registry is on disk; the flush took {:.3} s",
            start.elapsed().as_secs_f64()
        )),
        Err(e) => os.log(&format!("the registry could not be flushed ({e})")),
    }
}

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

/// Whether the `server` runs among the processes `me` started, at any depth. One that somebody
/// else runs is not ours to wait for.
pub fn server_runs(server: &Server, me: i32, procs: &[Proc]) -> bool {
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
        .any(|p| p.pid != me && ours.contains(&p.pid) && server.is(&p.name))
}

/// What is left of the game once the program the launcher started has ended.
#[derive(Debug, Default)]
pub struct Rest {
    /// Since when the game has been stopped and no server has run.
    since: Option<Instant>,
}

impl Rest {
    /// Whether what is left is ended now: `server` says whether a server runs at `now`, `stopped`
    /// whether the game was told to stop. Never without a stop.
    pub fn over(&mut self, now: Instant, server: bool, stopped: bool) -> bool {
        if server || !stopped {
            self.since = None;
            return false;
        }
        now.duration_since(*self.since.get_or_insert(now)) >= AFTER_STOP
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
        let s = Server::default();
        let below = [
            proc(2, 1, "ruya-play-launc"),
            proc(9, 7, "wineserver"),
            proc(7, 2, "python3"),
        ];
        assert!(server_runs(&s, 2, &below));
        let elsewhere = [
            proc(2, 1, "ruya-play-launc"),
            proc(7, 2, "winedevice.exe"),
            proc(9, 1, "wineserver"),
        ];
        assert!(!server_runs(&s, 2, &elsewhere));
        let itself = [proc(2, 1, "wineserver")];
        assert!(!server_runs(&s, 2, &itself), "not itself");
    }

    #[test]
    fn a_server_is_known_by_every_name_it_can_have() {
        let proton = Server::new(None);
        let own = Server::new(Some("/app/components/wine/lib/my-wine-server-11"));
        for s in [&proton, &own] {
            assert!(s.is("wineserver"));
            assert!(s.is("wineserver64"), "what a script became");
            assert!(!s.is("winedevice.exe"));
            assert!(!s.is(""));
        }
        assert!(own.is("my-wine-server-"), "cut to 15 bytes");
        assert!(!own.is("my-wine-server-11"), "/proc never shows more");
        assert!(!proton.is("my-wine-server-"));
        // The cut splits the last character, which `/proc` then shows as this.
        assert!(Server::new(Some("bin/serveur-de-win\u{e9}")).is("serveur-de-win\u{fffd}"));
    }

    #[test]
    fn after_a_stop_the_rest_ends_one_grace_after_the_server() {
        let t = Instant::now();
        let at = |ms: u64| t + Duration::from_millis(ms);
        let mut rest = Rest::default();
        assert!(
            !rest.over(at(0), true, true),
            "it still writes the registry"
        );
        assert!(!rest.over(at(100), false, true));
        assert!(!rest.over(at(1_099), false, true));
        assert!(rest.over(at(1_100), false, true));
        // A server that is there again: the grace starts afresh.
        assert!(!rest.over(at(1_200), true, true));
        assert!(!rest.over(at(1_300), false, true));
        assert!(rest.over(at(2_300), false, true));
        // One that never was: there is nothing to wait for either.
        let mut rest = Rest::default();
        assert!(!rest.over(at(0), false, true));
        assert!(rest.over(at(1_000), false, true));
    }

    #[test]
    fn without_a_stop_nothing_is_ever_ended() {
        let t = Instant::now();
        let at = |s: u64| t + Duration::from_secs(s);
        let mut rest = Rest::default();
        // No server yet, or one whose name says nothing.
        assert!(!rest.over(at(0), false, false));
        assert!(!rest.over(at(7_200), false, false));
        // The game starts itself again and is paused for an hour before the new server is there.
        assert!(!rest.over(at(7_201), true, false));
        assert!(!rest.over(at(7_202), false, false));
        assert!(!rest.over(at(10_802), false, false), "just thawed");
        assert!(!rest.over(at(10_803), false, false));
        assert!(!rest.over(at(10_804), true, false));
        // The server crashed: what it left stays, until the stop.
        assert!(!rest.over(at(10_805), false, false));
        assert!(!rest.over(at(18_000), false, false));
        assert!(!rest.over(at(18_001), false, true));
        assert!(rest.over(at(18_002), false, true));
    }

    #[test]
    fn a_stop_while_no_server_runs_still_gives_its_grace() {
        let t = Instant::now();
        let at = |ms: u64| t + Duration::from_millis(ms);
        let mut rest = Rest::default();
        assert!(!rest.over(at(0), true, false));
        assert!(!rest.over(at(1_000), false, false));
        assert!(!rest.over(at(6_000), false, true), "told just now");
        assert!(!rest.over(at(6_999), false, true));
        assert!(rest.over(at(7_000), false, true));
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
