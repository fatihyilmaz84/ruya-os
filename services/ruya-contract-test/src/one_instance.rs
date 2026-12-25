//! The check that a service runs once (RUY-2270), on its real program and a [`Bus`] of the test's own. Every crate that
//! serves a bus name has it in `tests/one_instance.rs` (`tests/registry.rs`).

use std::fs::File;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

use crate::bus::{Bus, DO_NOT_QUEUE};

/// How long a step may take at most; each one waits for what it needs, not for the time.
const LIMIT: Duration = Duration::from_secs(60);

/// A service's program.
pub struct Service {
    /// `env!("CARGO_BIN_EXE_<name>")`.
    pub program: &'static str,
    pub bus_name: &'static str,
    /// The variables that keep the state of a run in the folder given; `STATE_DIRECTORY` and the temporary directory
    /// are that folder already.
    pub env: fn(&Path) -> Vec<(&'static str, PathBuf)>,
}

/// One start of the program, in a folder of its own. Dropping it ends the process.
struct Run {
    child: Child,
    folder: tempfile::TempDir,
    output: tempfile::TempDir,
}

struct Ended {
    code: Option<i32>,
    stdout: String,
    stderr: String,
    /// Whether the program left its state folder as empty as it was.
    untouched: bool,
}

impl Run {
    fn start(service: &Service, bus: &Bus, args: &[&str]) -> Self {
        let folder = tempfile::tempdir().expect("a folder");
        let output = tempfile::tempdir().expect("a folder");
        let file = |name: &str| File::create(output.path().join(name)).expect("a file");
        let state = folder.path();
        let mut command = Command::new(service.program);
        // Both addresses: whatever the program does, it finds no real bus.
        command
            .args(args)
            // A relative path is in the folder too: never in the crate, and `untouched` sees it.
            .current_dir(state)
            .env("DBUS_SESSION_BUS_ADDRESS", bus.address())
            .env("DBUS_SYSTEM_BUS_ADDRESS", bus.address())
            .envs(["HOME", "TMP", "TEMP", "TMPDIR", "STATE_DIRECTORY"].map(|key| (key, state)))
            .envs((service.env)(state))
            .stdin(Stdio::null())
            .stdout(file("stdout"))
            .stderr(file("stderr"));
        let child = command.spawn().expect("the program starts");
        Self {
            child,
            folder,
            output,
        }
    }

    fn read(&self, name: &str) -> String {
        std::fs::read_to_string(self.output.path().join(name)).expect("its output")
    }

    fn wait_for_name(&mut self, service: &Service, bus: &Bus) {
        wait_until("it has the name", || {
            assert!(self.is_running(), "it ended: {}", self.read("stderr"));
            bus.owner(service.bus_name).is_some()
        });
    }

    fn is_running(&mut self) -> bool {
        self.child.try_wait().expect("its state").is_none()
    }

    fn end(mut self) -> Ended {
        wait_until("the program ends", || !self.is_running());
        let state = std::fs::read_dir(self.folder.path());
        Ended {
            code: self.child.wait().expect("its state").code(),
            stdout: self.read("stdout"),
            stderr: self.read("stderr"),
            untouched: state.expect("its folder").next().is_none(),
        }
    }
}

impl Drop for Run {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn wait_until(what: &str, mut done: impl FnMut() -> bool) {
    let started = Instant::now();
    while !done() {
        assert!(started.elapsed() < LIMIT, "not in time: {what}");
        std::thread::sleep(Duration::from_millis(10));
    }
}

/// A service that ends in its own order (`ruya_bus::stop`): SIGTERM ends it with exit 0, its name given back, well
/// before systemd kills it.
#[cfg(target_os = "linux")]
pub fn assert_ends_on_sigterm(service: &Service) {
    /// The shortest `TimeoutStopSec=` of such a unit (ruya-saves).
    const STOP_LIMIT: Duration = Duration::from_secs(10);
    let bus = Bus::start();
    let mut run = Run::start(service, &bus, &["--session"]);
    run.wait_for_name(service, &bus);
    let pid = run.child.id() as libc::pid_t;
    let asked = Instant::now();
    // SAFETY: a plain call; the child is not waited for yet, so the pid is still its own.
    assert_eq!(unsafe { libc::kill(pid, libc::SIGTERM) }, 0);
    wait_until("it ends", || {
        let took = asked.elapsed();
        assert!(took < STOP_LIMIT, "runs on: {}", run.read("stderr"));
        !run.is_running()
    });
    assert_eq!(bus.owner(service.bus_name), None, "it kept the name");
    let ended = run.end();
    assert_eq!(ended.code, Some(0), "{}", ended.stderr);
}

/// As its unit starts it, on a bus that takes the connection and never answers: it says `says` and goes on.
#[cfg(target_os = "linux")]
pub fn assert_goes_on_without_the_bus(service: &Service, says: &str) {
    let bus = Bus::start();
    let _silence = bus.silence();
    let run = Run::start(service, &bus, &[]);
    wait_until(says, || run.read("stderr").contains(says));
}

/// `--help` and an unknown argument end before the bus and any state; a second start ends as "already running" before
/// its start-up work, also when it looked before the first one had the name; and the service ends with a failure when
/// the bus is lost, so that systemd starts it again.
pub fn assert_one_instance(service: &Service) {
    let bus = Bus::start();
    let start = |args: &[&str]| Run::start(service, &bus, args);

    let help = start(&["--help"]).end();
    assert_eq!(help.code, Some(0), "--help: {}", help.stderr);
    assert!(help.stdout.starts_with("usage: "), "{}", help.stdout);
    let unknown = start(&["--session", "--no-such-argument"]).end();
    assert_eq!(unknown.code, Some(2), "{}", unknown.stderr);
    let said = &unknown.stderr;
    assert!(said.contains("--no-such-argument\nusage: "), "{said}");
    assert!(help.untouched && unknown.untouched, "the state is touched");
    assert_eq!(bus.asked_and_connected().1, 0, "the bus is touched");

    let mut first = start(&["--session"]);
    first.wait_for_name(service, &bus);
    let owner = bus.owner(service.bus_name);
    // Nobody may replace it, and it replaces nobody.
    assert_eq!(owner.map(|o| o.flags), Some(DO_NOT_QUEUE));

    let asked = bus.asked_and_connected().0;
    let refused = |second: &Ended| {
        assert_eq!(second.code, Some(1), "{}", second.stderr);
        let says = format!("already running: {} has an owner\n", service.bus_name);
        assert!(second.stderr.ends_with(&says), "{}", second.stderr);
        assert_eq!(bus.owner(service.bus_name), owner, "the owner changed");
    };
    // On Linux as the unit starts it, which is how the running service was replaced.
    let as_the_unit: &[&str] = if cfg!(target_os = "linux") {
        &[]
    } else {
        &["--session"]
    };
    let second = start(as_the_unit).end();
    refused(&second);
    // It said nothing else, wrote nothing and did not even ask for the name.
    assert_eq!(second.stderr.lines().count(), 1, "{}", second.stderr);
    assert!(second.untouched, "the second start touched its state");
    assert_eq!(bus.asked_and_connected().0, asked);

    bus.hide_owners();
    refused(&start(&["--session"]).end());
    assert_eq!(bus.asked_and_connected().0, asked + 1);
    assert!(first.is_running(), "it ended: {}", first.read("stderr"));

    bus.stop();
    let lost = first.end();
    assert_eq!(lost.code, Some(1), "{}", lost.stderr);
    let why = "the connection to the bus is lost";
    assert!(lost.stderr.contains(why), "{}", lost.stderr);
}
