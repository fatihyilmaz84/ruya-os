//! A game under Wine or Proton, run and waited for (RUY-2273; the rules are [`crate::windows`]'s).
//!
//! The launcher stays as the game's parent instead of becoming it. It is the reaper of everything
//! below it (`PR_SET_CHILD_SUBREAPER`), so a process whose parent ended becomes the launcher's child,
//! and "nothing is left" is the kernel's own answer to `waitpid`.
//!
//! It takes that part earlier when it makes a prefix: the registry is on disk only once Wine's server
//! has ended ([`server_gone`], RUY-2351).
//!
//! **What it may end.** Only its own children, and only between two reaps: the id of a child that has
//! not been waited for cannot be another process's. What a child leaves behind is the launcher's child
//! at the next look. So no signal of it can reach a process it did not start (the sandbox's pid 1, its
//! bus proxy, or, run by hand, anything of the machine), whatever `/proc` says.
//!
//! **A stop** reaches the game without it: systemd sends SIGTERM to every process of the scope. The
//! launcher does not send a second one, which many programs take as "end now, never mind the save".
//! The one exception is a stop that comes while the game is being started, which the game may have
//! missed.
//!
//! **Its stderr** goes through a pipe that a thread of the launcher empties as fast as it fills, so
//! the game never waits for it. [`crate::tail`] says what is kept and what is told of it.

use crate::os::LaunchOs;
use crate::tail::{worth_telling, Tail, WINDOW};
use crate::windows::{exit_status, flush_registry, server_runs, Proc, Rest, Server, Wine};
use crate::Game;
use std::io::{self, PipeReader, Read};
use std::os::unix::process::ExitStatusExt;
use std::process::ExitStatus;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

/// How often what is left is looked at after a stop.
const LOOK: Duration = Duration::from_millis(100);
/// How often it is asked without one whether anything is left (a launcher that handed over to its
/// game: hours).
const LOOK_HANDED_OVER: Duration = Duration::from_millis(500);

/// How long the end of the game's stderr is waited for once the game has ended: it is there already,
/// unless a process outside the sandbox was given the pipe.
const DRAIN: Duration = Duration::from_secs(1);

/// How long [`end_children`] tries.
const END: Duration = Duration::from_secs(5);

/// A SIGTERM came.
static STOPPED: AtomicBool = AtomicBool::new(false);

extern "C" fn stopped(_signal: libc::c_int) {
    STOPPED.store(true, Ordering::Relaxed);
}

/// Become the reaper of every process below, whatever its own parent does.
pub(crate) fn become_reaper() -> io::Result<()> {
    // SAFETY: prctl(2) with PR_SET_CHILD_SUBREAPER takes plain integers.
    match unsafe { libc::prctl(libc::PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) } {
        0 => Ok(()),
        _ => Err(io::Error::last_os_error()),
    }
}

/// The launcher as the parent of a game. Made right before the game starts: from then on a SIGTERM
/// no longer ends the launcher.
#[derive(Debug)]
pub struct Supervisor(());

impl Supervisor {
    /// Take the part: catch SIGTERM and become the reaper of every process below.
    pub fn new() -> io::Result<Self> {
        become_reaper()?;
        // A handler, not SIG_IGN: an ignored signal stays ignored in the game, a caught one does not.
        // SAFETY: the zeroed sigaction is a valid one (no flags, an empty mask); the handler only
        // stores to an atomic, which a signal handler may.
        let caught = unsafe {
            let mut action: libc::sigaction = std::mem::zeroed();
            action.sa_sigaction = stopped as extern "C" fn(libc::c_int) as libc::sighandler_t;
            action.sa_flags = libc::SA_RESTART;
            libc::sigaction(libc::SIGTERM, &action, std::ptr::null_mut())
        };
        if caught != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(Supervisor(()))
    }

    /// Run `game` under `wine` to its end, and what it leaves behind to its end, then flush its
    /// registry; the exit status is the game's ([`exit_status`]). An error is a game that could not be
    /// started.
    pub fn run(self, os: &mut dyn LaunchOs, game: &Game, wine: &Wine) -> io::Result<u8> {
        let start = Instant::now();
        let (errors, stderr) = io::pipe()?;
        let errors = Errors::read(errors, start)?;
        // The command holds the pipe's other end: it is gone after this line, and the reader sees the
        // end of the stream when the game's processes are.
        let child = crate::linux::program(&game.command)?
            .stderr(stderr)
            .spawn()?;
        let pid = libc::pid_t::try_from(child.id()).map_err(io::Error::other)?;
        if STOPPED.load(Ordering::Relaxed) {
            // Sent before the game was there to get it.
            // SAFETY: kill(2) takes plain integers; `pid` is a child not waited for yet.
            unsafe { libc::kill(pid, libc::SIGTERM) };
        }
        let mut end = None;
        while end.is_none() {
            match reap(0)? {
                Reaped::Child(ended, status) if ended == pid => end = Some(status),
                Reaped::Child(..) => {}
                Reaped::Running | Reaped::NoneLeft => break,
            }
        }
        end_the_rest(os, &wine.server);
        let status = end.map_or(exit_status(None, None), |s| {
            exit_status(s.code(), s.signal())
        });
        let took = start.elapsed();
        flush_registry(os, wine);
        if worth_telling(status, &game.exit_ok, STOPPED.load(Ordering::Relaxed), took) {
            let home = game.command.env.get("HOME").map(String::as_str);
            let lines = errors.told(home);
            if !lines.is_empty() {
                os.log(&format!(
                    "the game ended with status {status} after {} s; the last it said:",
                    took.as_secs()
                ));
            }
            for line in lines {
                os.log(&format!("| {line}"));
            }
        }
        Ok(status)
    }
}

/// The game's stderr, read by a thread of its own until its last writer has ended.
struct Errors {
    tail: Arc<Mutex<Tail>>,
    reader: thread::JoinHandle<()>,
}

impl Errors {
    /// Start to read `from`; what comes later than [`WINDOW`] after `start` is thrown away.
    fn read(mut from: PipeReader, start: Instant) -> io::Result<Self> {
        let tail = Arc::new(Mutex::new(Tail::default()));
        let kept = Arc::clone(&tail);
        let reader = thread::Builder::new().spawn(move || {
            let mut buf = [0; 16 * 1024];
            loop {
                match from.read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) if start.elapsed() <= WINDOW => {
                        kept.lock()
                            .unwrap_or_else(PoisonError::into_inner)
                            .push(&buf[..n]);
                    }
                    Ok(_) => {}
                    Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                    Err(_) => break,
                }
            }
        })?;
        Ok(Errors { tail, reader })
    }

    /// The last lines ([`Tail::told`]), after everything that was written has been read.
    fn told(&self, home: Option<&str>) -> Vec<String> {
        let since = Instant::now();
        while !self.reader.is_finished() && since.elapsed() < DRAIN {
            thread::sleep(Duration::from_millis(5));
        }
        self.tail
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .told(home)
    }
}

/// What [`reap`] found.
enum Reaped {
    /// This child ended.
    Child(libc::pid_t, ExitStatus),
    /// Children are left, none has ended (only with `WNOHANG`).
    Running,
    /// No child is left, so nothing below the launcher is.
    NoneLeft,
}

/// Wait for any child with `flags` (waitpid(2)).
fn reap(flags: libc::c_int) -> io::Result<Reaped> {
    loop {
        let mut status = 0;
        // SAFETY: waitpid(2) writes the status to the integer it is given.
        let pid = unsafe { libc::waitpid(-1, &mut status, flags) };
        if pid > 0 {
            return Ok(Reaped::Child(pid, ExitStatus::from_raw(status)));
        }
        if pid == 0 {
            return Ok(Reaped::Running);
        }
        let e = io::Error::last_os_error();
        match e.raw_os_error() {
            Some(libc::EINTR) => {}
            Some(libc::ECHILD) => return Ok(Reaped::NoneLeft),
            _ => return Err(e),
        }
    }
}

/// Take every child that has ended; whether any is left.
fn reap_ended() -> io::Result<bool> {
    loop {
        match reap(libc::WNOHANG)? {
            Reaped::Child(..) => {}
            Reaped::Running => return Ok(true),
            Reaped::NoneLeft => return Ok(false),
        }
    }
}

/// The launcher's own id.
fn me() -> i32 {
    // SAFETY: getpid(2) takes nothing and cannot fail.
    unsafe { libc::getpid() }
}

/// SIGKILL to those of `procs` that are the launcher's own children; how many. They were listed
/// since the last [`reap`], so none of their ids can be another's.
fn kill_children(procs: &[Proc]) -> usize {
    let me = me();
    let children: Vec<&Proc> = procs.iter().filter(|p| p.parent == me).collect();
    for p in &children {
        // SAFETY: kill(2) takes plain integers; `p` is a child not waited for, so the id is its own.
        unsafe { libc::kill(p.pid, libc::SIGKILL) };
    }
    children.len()
}

/// Wait until the `server` no longer runs below the launcher, which is the reaper
/// ([`become_reaper`]); false when it still does at `until`.
pub(crate) fn server_gone(server: &Server, until: Instant) -> io::Result<bool> {
    // One that has ended is in the list until it is reaped.
    while reap_ended()? && server_runs(server, me(), &processes()?) {
        if Instant::now() >= until {
            return Ok(false);
        }
        thread::sleep(LOOK);
    }
    Ok(true)
}

/// End everything below the launcher, which is the reaper: a child's children become its own when
/// the child is gone. Given up after [`END`], for what the kernel itself does not let go.
pub(crate) fn end_children() {
    let start = Instant::now();
    while start.elapsed() < END && reap_ended().unwrap_or(false) {
        kill_children(&processes().unwrap_or_default());
        thread::sleep(Duration::from_millis(20));
    }
}

/// Every process of the sandbox's `/proc`; an error when it cannot be listed.
fn processes() -> io::Result<Vec<Proc>> {
    Ok(std::fs::read_dir("/proc")?
        .filter_map(|e| e.ok()?.file_name().into_string().ok())
        .filter(|name| name.bytes().all(|b| b.is_ascii_digit()))
        // One that is gone by now has no file; its name need not be UTF-8.
        .filter_map(|pid| std::fs::read(format!("/proc/{pid}/stat")).ok())
        .filter_map(|stat| Proc::parse(&String::from_utf8_lossy(&stat)))
        .collect())
}

/// Wait until nothing below the launcher is left, ending what [`Rest`] says is over.
fn end_the_rest(os: &dyn LaunchOs, server: &Server) {
    let mut rest = Rest::default();
    let mut told = false;
    loop {
        match reap_ended() {
            Ok(true) => {}
            Ok(false) => return,
            Err(e) => {
                os.log(&format!("what the game left cannot be waited for ({e})"));
                return;
            }
        }
        let stopped = STOPPED.load(Ordering::Relaxed);
        // Only a stop lets anything be ended, so only then is the list read. Nothing is ended blind:
        // without the list a server may be running.
        let procs = stopped.then(processes).and_then(Result::ok);
        let runs = procs.as_ref().is_none_or(|p| server_runs(server, me(), p));
        if rest.over(Instant::now(), runs, stopped) {
            let left = kill_children(procs.as_deref().unwrap_or_default());
            if !told && left > 0 {
                told = true;
                os.log(&format!(
                    "ended what the game left behind: {left} process(es)"
                ));
            }
        }
        thread::sleep(if stopped { LOOK } else { LOOK_HANDED_OVER });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    /// The reader may be behind when the game has ended, as on a busy console.
    #[test]
    fn the_last_lines_are_waited_for() {
        let (from, mut to) = io::pipe().expect("a pipe");
        let errors = Errors::read(from, Instant::now()).expect("a reader");
        let writer = thread::spawn(move || {
            thread::sleep(Duration::from_millis(200));
            to.write_all(b"err: the reason\n").expect("written");
        });
        assert_eq!(errors.told(None), ["err: the reason"]);
        writer.join().expect("the writer ends");
    }

    /// Somebody who keeps the pipe open does not keep the launcher.
    #[test]
    fn the_wait_for_the_last_lines_ends() {
        let (from, mut to) = io::pipe().expect("a pipe");
        let errors = Errors::read(from, Instant::now()).expect("a reader");
        to.write_all(b"err: the reason\n").expect("written");
        let start = Instant::now();
        assert_eq!(errors.told(None), ["err: the reason"]);
        assert!(start.elapsed() >= DRAIN);
        assert!(start.elapsed() < DRAIN * 10);
        drop(to);
    }
}
