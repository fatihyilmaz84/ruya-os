//! A Windows game's end on real processes (RUY-2273): shell scripts stand in for the game, Wine's
//! server and its helpers. Linux only.
//!
//! **No process of this machine can be hit.** The launcher under test is this test program started
//! again ([`the_launcher`]), in a process group of its own; everything it starts stays in that group,
//! and the tests signal that group only. The launcher itself ends nothing but its own children (the
//! module text of `supervise`), and [`Launcher`]'s drop ends the group, also after a failed test.
#![cfg(target_os = "linux")]

use ruya_play_launch::linux::LinuxOs;
use ruya_play_launch::os::{Command, Exit, LaunchOs};
use ruya_play_launch::supervise::Supervisor;
use ruya_play_launch::windows::{Server, Wine};
use ruya_play_launch::Game;
use std::fs::{self, File};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Stdio};
use std::sync::{Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

/// Names the folder with the scripts, for the launcher under test; `game` in it is the game.
const SCRIPTS: &str = "RUYA_TEST_SUPERVISED";
/// Set when the stop comes before the game is started.
const STOP_FIRST: &str = "RUYA_TEST_STOP_FIRST";
/// The runner's `entry.wineserver`, when it names one.
const SERVER_ENTRY: &str = "RUYA_TEST_SERVER_ENTRY";

/// Not a test: the launcher the tests start (nothing in an ordinary run).
#[test]
fn the_launcher() {
    let Ok(dir) = std::env::var(SCRIPTS) else {
        return;
    };
    let supervisor = Supervisor::new().expect("the launcher supervises");
    if std::env::var_os(STOP_FIRST).is_some() {
        // SAFETY: raise(3) takes a plain integer; the handler is there.
        unsafe { libc::raise(libc::SIGTERM) };
    }
    let server = Server::new(std::env::var(SERVER_ENTRY).ok().as_deref());
    let env = [("PATH", "/usr/bin:/bin"), ("HOME", "/home/ruya-p1")];
    let wine = Wine {
        server,
        data: dir.clone(),
        prefix: "pfx".into(),
    };
    let game = Game {
        command: Command {
            argv: vec![format!("{dir}/game")],
            env: env.map(|(k, v)| (k.to_string(), v.to_string())).into(),
            cwd: dir,
        },
        windows: Some(wine.clone()),
        exit_ok: [3].into(),
    };
    let status = supervisor
        .run(&mut LinuxOs, &game, &wine)
        .expect("the game starts");
    std::process::exit(i32::from(status));
}

/// Names the folder with the scripts, for the launcher that makes a prefix; `game` in it is the first
/// program there.
const FIRST_PROGRAM: &str = "RUYA_TEST_FIRST_PROGRAM";

/// Not a test: a launcher that makes a prefix, with 3 s for it (nothing in an ordinary run). Its
/// status: 0 when the program and the server ended, 1 when they did not in time.
#[test]
fn the_launcher_of_a_new_prefix() {
    let Ok(dir) = std::env::var(FIRST_PROGRAM) else {
        return;
    };
    let first = Command {
        argv: vec![format!("{dir}/game")],
        env: [("PATH".to_string(), "/usr/bin:/bin".to_string())].into(),
        cwd: dir,
    };
    let (exit, _) = LinuxOs
        .run_to_server_end(&[first], &Server::new(None), Duration::from_secs(3))
        .expect("it runs");
    std::process::exit(match exit {
        Exit::Code(0) => 0,
        Exit::TimedOut => 1,
        _ => 2,
    });
}

/// Held while a script is written and while a process is started. The tests run in threads of one
/// process: a child forked in the middle of another test's write holds that script open for writing
/// until it `exec`s, and the kernel does not run such a file (ETXTBSY).
static WRITE_OR_START: Mutex<()> = Mutex::new(());

/// Start `command`, at the head of a process group of its own.
fn start(command: &mut std::process::Command) -> Launcher {
    let _lock = WRITE_OR_START
        .lock()
        .unwrap_or_else(PoisonError::into_inner);
    Launcher(command.process_group(0).spawn().expect("it starts"))
}

/// A folder of scripts: `game`, and what it starts.
struct Scripts(tempfile::TempDir);

impl Scripts {
    fn new(scripts: &[(&str, &str)]) -> Self {
        let dir = tempfile::tempdir().expect("a temporary folder");
        let _lock = WRITE_OR_START
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        for (name, text) in scripts {
            let path = dir.path().join(name);
            fs::write(&path, format!("#!/bin/sh\n{text}\n")).expect("a script");
            fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("its mode");
        }
        Scripts(dir)
    }

    fn path(&self, name: &str) -> PathBuf {
        self.0.path().join(name)
    }

    /// What the launcher said: its stderr, which is the journal on the console.
    fn journal(&self) -> Vec<String> {
        let text = fs::read_to_string(self.path("journal")).expect("the journal");
        text.lines().map(str::to_string).collect()
    }

    fn launch(&self) -> Launcher {
        self.launch_with(&[])
    }

    fn launch_with(&self, env: &[(&str, &str)]) -> Launcher {
        self.start_as("the_launcher", SCRIPTS, env)
    }

    /// The launcher `test` of this program, with this folder in `folder`.
    fn start_as(&self, test: &str, folder: &str, env: &[(&str, &str)]) -> Launcher {
        start(
            std::process::Command::new(std::env::current_exe().expect("this program"))
                .args(["--exact", test, "--nocapture"])
                .env(folder, self.0.path())
                .envs(env.iter().copied())
                .stdout(Stdio::null())
                .stderr(File::create(self.path("journal")).expect("the journal")),
        )
    }
}

/// A process that leads a group of its own, and that group.
struct Launcher(Child);

impl Launcher {
    fn signal(&self, signal: libc::c_int) {
        let group = libc::pid_t::try_from(self.0.id()).expect("a process id");
        assert!(group > 1);
        // SAFETY: kill(2) takes plain integers; the group is the one this child was made to lead.
        unsafe { libc::kill(-group, signal) };
    }

    /// What systemd does on a Stop: SIGTERM to every process of the scope.
    fn stop(&self) {
        self.signal(libc::SIGTERM);
    }

    /// How the launcher ends and how long that takes from now; red when it takes over 20 s.
    fn end(&mut self) -> (Option<i32>, Duration) {
        let start = Instant::now();
        loop {
            if let Some(status) = self.0.try_wait().expect("the launcher is ours") {
                return (status.code(), start.elapsed());
            }
            assert!(start.elapsed() < Duration::from_secs(20), "it does not end");
            thread::sleep(Duration::from_millis(20));
        }
    }
}

impl Drop for Launcher {
    fn drop(&mut self) {
        // One that has ended was waited for, and its id may be another's by now; it ends only when
        // nothing below it is left.
        if matches!(self.0.try_wait(), Ok(None)) {
            self.signal(libc::SIGKILL);
            let _ = self.0.wait();
        }
    }
}

/// Wait until `path` is there with a whole line in it, and give that line.
fn line_of(path: &Path) -> String {
    let start = Instant::now();
    loop {
        if let Some((line, _)) = fs::read_to_string(path)
            .unwrap_or_default()
            .split_once('\n')
        {
            return line.to_string();
        }
        assert!(start.elapsed() < Duration::from_secs(20), "no {path:?}");
        thread::sleep(Duration::from_millis(20));
    }
}

/// Whether the process whose id `path` holds still runs.
fn runs(path: &Path) -> bool {
    let pid = line_of(path);
    fs::read_to_string(format!("/proc/{pid}/stat")).is_ok_and(|s| !s.contains(") Z "))
}

/// The pads' `winedevice.exe` as it is on the console: it takes no notice of SIGTERM.
const HELPER: &str = "trap '' TERM; echo $$ > helper; exec sleep 60";
/// Wine's server: it ends on SIGTERM. A loop, since what it `exec`s would have another name.
const SERVER: &str = "echo $$ > server; while :; do sleep 0.1; done";
/// Wait for both, then say so.
const BOTH_UP: &str = "until [ -s helper ] && [ -s server ]; do sleep 0.05; done; echo up > up";

/// A game with a server and a helper that does `then` once both are up.
fn windows_game(first: &str, then: &str) -> Scripts {
    let game = format!("{first}\n./winedevice.exe & ./wineserver &\n{BOTH_UP}\n{then}");
    Scripts::new(&[
        ("game", &game),
        ("wineserver", SERVER),
        ("winedevice.exe", HELPER),
    ])
}

/// A new prefix's first program (RUY-2351) ends at once, as Proton's does, and leaves a server that
/// is nobody's child and writes the registry later: the launcher goes on only then.
#[test]
fn the_server_of_a_new_prefix_is_waited_for() {
    let s = Scripts::new(&[
        ("game", "(./wineserver &)"),
        ("wineserver", "sleep 1; echo registry > system.reg"),
    ]);
    let mut launcher = s.start_as("the_launcher_of_a_new_prefix", FIRST_PROGRAM, &[]);
    assert_eq!(launcher.end().0, Some(0));
    assert!(s.path("system.reg").exists(), "the launcher did not wait");
}

/// One that does not end is given up in time, and neither it nor a helper is left: they would hold
/// the sandbox, and the player would wait for a game that does not come.
#[test]
fn a_server_of_a_new_prefix_that_does_not_end_is_ended() {
    let s = Scripts::new(&[
        (
            "game",
            &format!("(./winedevice.exe &)\n(./wineserver &)\n{BOTH_UP}"),
        ),
        ("wineserver", "echo $$ > server; sleep 30; true"),
        (
            "winedevice.exe",
            "trap '' TERM; echo $$ > helper; exec sleep 30",
        ),
    ]);
    let mut launcher = s.start_as("the_launcher_of_a_new_prefix", FIRST_PROGRAM, &[]);
    let (status, took) = launcher.end();
    assert_eq!(status, Some(1), "it ran out of time");
    assert!(took >= Duration::from_secs(3), "{took:?}");
    assert!(!runs(&s.path("server")) && !runs(&s.path("helper")));
}

#[test]
fn a_stop_ends_a_helper_that_takes_no_notice() {
    let s = windows_game("", "exec sleep 60");
    // Somebody else's process that takes no notice either: it is not the launcher's to end.
    let bystander = Scripts::new(&[("game", HELPER)]);
    let mut other =
        start(std::process::Command::new(bystander.path("game")).current_dir(bystander.0.path()));
    line_of(&bystander.path("helper"));

    let mut launcher = s.launch();
    line_of(&s.path("up"));
    launcher.stop();
    let (status, took) = launcher.end();
    assert_eq!(status, Some(143), "the game's own end, by SIGTERM");
    assert!(took < Duration::from_secs(3), "{took:?}");
    assert!(!runs(&s.path("helper")));
    assert!(other.0.try_wait().expect("ours").is_none());
}

#[test]
fn a_frozen_game_ends_the_same_way() {
    let s = windows_game("", "exec sleep 60");
    let mut launcher = s.launch();
    line_of(&s.path("up"));
    // Paused for longer than the grace, then thawed for the stop, whose SIGTERM waited meanwhile.
    launcher.signal(libc::SIGSTOP);
    thread::sleep(Duration::from_millis(1500));
    launcher.stop();
    launcher.signal(libc::SIGCONT);
    let (status, took) = launcher.end();
    assert_eq!(status, Some(143));
    assert!(took < Duration::from_secs(3), "{took:?}");
    assert!(!runs(&s.path("helper")));
}

#[test]
fn a_game_that_saves_on_the_stop_keeps_its_time() {
    // The server is gone at once; the game itself takes 5 s and says how it ended.
    let s = windows_game(
        "trap 'sleep 5; echo saved > save; exit 7' TERM",
        "while :; do sleep 0.1; done",
    );
    let mut launcher = s.launch();
    line_of(&s.path("up"));
    launcher.stop();
    let (status, took) = launcher.end();
    assert_eq!(line_of(&s.path("save")), "saved");
    assert_eq!(status, Some(7), "the game's own status");
    assert!(took >= Duration::from_secs(5), "{took:?}");
    assert!(took < Duration::from_secs(8), "{took:?}");
    assert!(!runs(&s.path("helper")));
}

/// The names a server can have: its file, the script that starts it (empty: none) and the runner's
/// entry (empty: Proton, which names none).
const NAMES: [(&str, &str, &str); 4] = [
    ("wineserver", "", ""),
    ("wineserver64", "", ""),
    ("wineserver64", "start-server", "bin/start-server"),
    ("the-server-of-my-wine", "", "bin/the-server-of-my-wine"),
];

/// A stop ends the server too, but it writes the registry first, which may take longer than what is
/// left of the game gets.
#[test]
fn a_server_of_any_name_writes_the_registry_to_its_end() {
    let started = NAMES.map(|(name, script, entry)| {
        let first = if script.is_empty() { name } else { script };
        let game = format!("./winedevice.exe & ./{first} &\n{BOTH_UP}\nexec sleep 60");
        let saves = format!("trap 'sleep 3; echo saved > save; exit' TERM\n{SERVER}");
        let becomes = format!("exec ./{name}");
        let s = Scripts::new(&[
            ("game", &game),
            ("start-server", &becomes),
            (name, &saves),
            ("winedevice.exe", HELPER),
        ]);
        let env = [(SERVER_ENTRY, entry)];
        let launcher = s.launch_with(if entry.is_empty() { &[] } else { &env });
        line_of(&s.path("up"));
        launcher.stop();
        (name, s, launcher)
    });
    for (name, s, mut launcher) in started {
        let status = launcher.end().0;
        assert_eq!(status, Some(143), "{name}: {:?}", s.journal());
        assert!(s.path("save").exists(), "{name} was cut short");
        assert!(!runs(&s.path("helper")), "{name}");
    }
}

/// `wine Launcher.exe` starts the game and ends at once. The game plays to its end, whatever its
/// server is called and also while there is none.
#[test]
fn a_game_its_launcher_handed_over_to_plays_to_its_end() {
    // The end as Wine does it: the server ends the helpers, then itself.
    let end = "echo played > played; kill -9 $(cat helper); kill $(cat server)";
    let up = |name: &str| format!("./winedevice.exe & ./{name} &\n{BOTH_UP}");
    let started = [
        ("wineserver", format!("{}\nsleep 3; {end}", up("wineserver"))),
        ("wineserver64", format!("{}\nsleep 3; {end}", up("wineserver64"))),
        // A name nothing tells the launcher.
        ("srv", format!("{}\nsleep 3; {end}", up("srv"))),
        // A slow first start: no server for a while.
        ("wineserver", format!("sleep 3; {}\n{end}", up("wineserver"))),
        // The game starts itself again: its server is gone for a while.
        (
            "wineserver",
            format!(
                "{0}\nsleep 1; kill -9 $(cat helper); kill $(cat server); rm helper server; sleep 3; {0}\n{end}",
                up("wineserver")
            ),
        ),
    ]
    .map(|(name, play)| {
        let s = Scripts::new(&[
            ("game", "./play.exe & exit 0"),
            ("play.exe", &play),
            (name, SERVER),
            ("winedevice.exe", HELPER),
        ]);
        let launcher = s.launch();
        (play, s, launcher)
    });
    for (play, s, mut launcher) in started {
        let status = launcher.end().0;
        assert_eq!(status, Some(0), "{play}: {:?}", s.journal());
        assert!(s.path("played").exists(), "cut short: {play}");
    }
}

/// The game's starter has ended, then its server crashed and the game with it. Nothing tells that
/// from a game that starts itself again, so the helper stays until the player's stop.
#[test]
fn what_a_crashed_server_left_stays_until_the_stop() {
    let s = Scripts::new(&[
        ("game", "./play.exe & exit 0"),
        (
            "play.exe",
            &format!("./winedevice.exe & ./wineserver &\n{BOTH_UP}\nkill -9 $(cat server)"),
        ),
        ("wineserver", SERVER),
        ("winedevice.exe", HELPER),
    ]);
    let mut launcher = s.launch();
    line_of(&s.path("up"));
    // Longer than a stop would give it.
    thread::sleep(Duration::from_secs(3));
    assert!(!runs(&s.path("server")));
    assert!(runs(&s.path("helper")), "{:?}", s.journal());
    assert!(launcher.0.try_wait().expect("ours").is_none());
    launcher.stop();
    let (status, took) = launcher.end();
    assert_eq!(status, Some(0), "the starter's own end");
    assert!(took < Duration::from_secs(3), "{took:?}");
    assert!(!runs(&s.path("helper")));
}

#[test]
fn a_normal_end_has_the_games_own_status() {
    let s = Scripts::new(&[("game", "exit 42")]);
    assert_eq!(s.launch().end().0, Some(42));
}

#[test]
fn a_stop_while_the_game_is_being_started_reaches_it() {
    let s = Scripts::new(&[("game", "exec sleep 60")]);
    let (status, _) = s.launch_with(&[(STOP_FIRST, "1")]).end();
    assert_eq!(status, Some(143));
}

/// The server writes the registry as it ends; the flush comes after that, once, and leaves the
/// game's status alone. A registry that is no plain file is not followed.
#[test]
fn the_registry_is_flushed_once_the_server_has_ended() {
    const FLUSHED: &str = "ruya-play-launch: the registry is on disk; the flush took ";
    let writes =
        "sleep 1; for f in system user; do echo r > pfx/$f.tmp; mv pfx/$f.tmp pfx/$f.reg; done";
    let s = Scripts::new(&[
        ("game", "mkdir pfx; ./wineserver & exit 3"),
        ("wineserver", writes),
    ]);
    assert_eq!(s.launch().end().0, Some(3));
    let said = s.journal();
    assert_eq!(said.len(), 1, "{said:?}");
    assert!(said[0].starts_with(FLUSHED), "{said:?}");

    let s = Scripts::new(&[(
        "game",
        "mkdir pfx; echo r > pfx/user.reg; ln -s ../game pfx/system.reg; exit 3",
    )]);
    assert_eq!(s.launch().end().0, Some(3));
    let said = s.journal();
    assert_eq!(said.len(), 1, "{said:?}");
    assert!(said[0].contains("the registry could not be flushed"));
}

// ---- the reason of a game that died while it loaded (RUY-2272) ----

#[test]
fn a_game_that_dies_while_it_loads_leaves_its_last_lines() {
    // Far more than a pipe holds, faster than anybody reads a journal; the reason comes last, from a
    // process that outlives the first one.
    let s = Scripts::new(&[
        (
            "game",
            "yes 'err: again and again' | head -n 250000 >&2; ./late & exit 99",
        ),
        (
            "late",
            "sleep 0.3; echo 'err:module: \"/home/ruya-p1/x/DINPUT8.dll\" failed' >&2",
        ),
    ]);
    let (status, took) = s.launch().end();
    assert_eq!(status, Some(99));
    assert!(took < Duration::from_secs(10), "the reader kept up");
    let said = s.journal();
    assert_eq!(said.len(), 9, "{said:?}");
    assert!(
        said[0].starts_with("ruya-play-launch: the game ended with status 99 after "),
        "{said:?}"
    );
    assert_eq!(said[1], "ruya-play-launch: | err: again and again");
    assert_eq!(
        said[8],
        "ruya-play-launch: | err:module: \"DINPUT8.dll\" failed"
    );
}

#[test]
fn nothing_is_said_of_a_normal_end_or_a_stop() {
    for code in [0, 3] {
        let s = Scripts::new(&[("game", &format!("echo err: no >&2; exit {code}"))]);
        assert_eq!(s.launch().end().0, Some(code));
        assert!(s.journal().is_empty(), "{code}: {:?}", s.journal());
    }
    // Ended by the SIGTERM itself, and by the game's own hand because of it.
    for (then, code) in [
        ("echo up > up; exec sleep 60 2>/dev/null", 143),
        (
            "trap 'sleep 0.3; exit 1' TERM; echo up > up; while :; do sleep 0.1; done",
            1,
        ),
    ] {
        let s = Scripts::new(&[("game", &format!("echo err: no >&2; {then}"))]);
        let mut launcher = s.launch();
        line_of(&s.path("up"));
        launcher.stop();
        assert_eq!(launcher.end().0, Some(code));
        assert!(s.journal().is_empty(), "{code}: {:?}", s.journal());
    }
}
