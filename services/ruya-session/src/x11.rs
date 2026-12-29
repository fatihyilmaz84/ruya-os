//! X11 mode for apps that cannot do Wayland (ADR-034, RUY-435).
//!
//! Wayland stays the only display path: an app runs in X11 mode only when its Flatpak metadata
//! asks for X11 and not for Wayland (`needs_x11`), or when the image's app table says
//! `display=x11` for it (`apps.rs`; the image lists Steam). Then the app unit's main process,
//! `ruya-session app-run --x11` (`app_run`, the main process of every launch unit), running as
//! the profile user, starts a private X server before the run (`start_server`):
//!   1. it makes `$XDG_RUNTIME_DIR/ruya-x11/<app id>/` (0700) and writes a random
//!      MIT-MAGIC-COOKIE-1 into an Xauthority file there (0600, `xauth_record`);
//!   2. it picks the lowest free display (no `/tmp/.X11-unix/X<n>`, no `/tmp/.X<n>-lock`) and
//!      starts `xwayland-satellite :<n> -nolisten local -auth <file>` with `XDG_RUNTIME_DIR` set to
//!      that directory (so its `xwls-<n>` sockets land there) and the profile's `WAYLAND_DISPLAY`;
//!      the satellite runs Xwayland rootless and is its X window manager;
//!   3. once Xwayland is up (the satellite sent `READY=1` to the private `NOTIFY_SOCKET` it was
//!      given in the instance directory, the kernel-checked sender being the satellite itself, and
//!      the display's socket exists) the socket is made 0700; a display taken meanwhile by another launch is retried with the next
//!      number, a few times at most;
//!   4. app-run then runs the app with `DISPLAY`, `XAUTHORITY`, `SDL_VIDEODRIVER=x11` and
//!      `XDG_SESSION_TYPE=x11`, and without `WAYLAND_DISPLAY` (`app_env_x11`);
//!   5. when the app ends (`end_server`) it first checks that the satellite and Xwayland still
//!      live: if one ended under the app it logs `the X11 bridge stopped: <which>` and turns an exit
//!      0 into 1 (the app ends "crashed"); then it stops the satellite, waits for Xwayland and
//!      removes the directory and a stale X socket and lock (`cleanup`). A Stop or a kill ends the
//!      whole unit, app-run included: `x11-cleanup` (`run_cleanup`) does the same after every end,
//!      in a unit of its own that ruya-session's sweep starts (`systemd::sweep`, RUY-2311). Never
//!      as the unit's `ExecStopPost`: systemd would start it in the run's cgroup, and in a frozen
//!      one the whole user manager waits for it without end.
//!
//! app-run holds a lock of its app for as long as it lives (`lock_file`), and `x11-cleanup` does
//! nothing without it. So the kernel says whether a run lives, frozen or not, and a cleanup that
//! comes late (its manager was slow) can never take a new run's directory and socket away.
//!
//! The satellite and Xwayland live in the app unit's cgroup, so Freeze, Thaw, Close, Stop and the
//! window ↔ instance match by pid need nothing new. Isolation (ADR-034 point 5): no abstract
//! socket and no TCP (`-nolisten local`), a 0700 socket, a cookie that only the app gets (Flatpak
//! filters it into `/run/flatpak/Xauthority`).
//!
//! The steps go through `X11Os`, the OS as app-run sees it in both display modes, so the order,
//! the retry and the cleanup are tested on every host; `LinuxOs` is the real one.

use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;

use crate::apps::Display;
use ruya_flatpak::valid_session_app_id;
use ruya_fs::FileId;
use ruya_keyfile::{list_items, Keyfile};

/// The X server bridge (ADR-034 point 4; RUY-434 ships it patched for Qt's compositor).
pub const SATELLITE_PROGRAM: &str = "/usr/bin/xwayland-satellite";
/// Where X servers put their sockets (systemd's `tmpfiles.d/x11.conf` makes it, 1777).
pub const X11_SOCKET_DIR: &str = "/tmp/.X11-unix";
/// Display numbers tried, lowest first.
pub const DISPLAY_LIMIT: u32 = 100;
/// How many displays one launch tries when the chosen one is taken meanwhile.
pub const DISPLAY_TRIES: u32 = 3;
/// How long Xwayland may take to come up, in polls of `READY_POLL`.
pub const READY_POLL: Duration = Duration::from_millis(50);
pub const READY_POLLS: u32 = 200;
/// How long the satellite and Xwayland get to end after SIGTERM before SIGKILL.
pub const STOP_GRACE: Duration = Duration::from_secs(5);
/// The helper's exit status when the X server cannot be started. systemd names 203 `EXEC`, so
/// `systemd-run --wait` reports `status=203/EXEC` and the launch ends as `launch-failed`
/// (`spawner::parse_run_line`), as when the program itself cannot be executed.
pub const EXIT_LAUNCH_FAILED: i32 = 203;
/// The cookie's length (MIT-MAGIC-COOKIE-1 is 16 bytes).
pub const COOKIE_LEN: usize = 16;
/// Xauthority family "any address" (`FamilyWild`): Flatpak passes such an entry on into the
/// sandbox (`FamilyLocal` would have to name this host, network families are dropped).
pub const FAMILY_WILD: u16 = 65535;
/// The satellite as the journal line names it.
const SATELLITE_NAME: &str = "xwayland-satellite";
const COOKIE_NAME: &str = "MIT-MAGIC-COOKIE-1";
/// The files in the instance directory.
const AUTH_FILE: &str = "Xauthority";
const DISPLAY_FILE: &str = "display";
/// The satellite's pid, recorded so a later cleanup can tell a stale socket from a live one.
const SATELLITE_FILE: &str = "satellite";
/// The private datagram socket the satellite's `READY=1` (sd_notify) goes to.
const NOTIFY_FILE: &str = "notify";

/// The `[Context] sockets` list of a Flatpak metadata file (`a;b;!c;`); a `!` entry removes. Read
/// as GKeyFile (and so `flatpak run`) reads it: the last `sockets=` wins. A file that cannot be
/// parsed at all (over the cap, a broken line) is logged and counts as no sockets, so the app runs
/// on Wayland.
pub fn context_sockets(metadata: &str) -> Vec<String> {
    let mut sockets: Vec<String> = Vec::new();
    let file = match Keyfile::parse_lenient(metadata) {
        Ok(file) => file,
        Err(e) => {
            eprintln!("ruya-session: the Flatpak metadata cannot be parsed ({e}); no sockets");
            return sockets;
        }
    };
    let Some(value) = file.get("Context", "sockets") else {
        return sockets;
    };
    for entry in list_items(value) {
        if let Some(removed) = entry.strip_prefix('!') {
            sockets.retain(|s| s != removed);
        } else if !sockets.iter().any(|s| s == entry) {
            sockets.push(entry.to_owned());
        }
    }
    sockets
}

/// The rule (ADR-034 point 2): X11 mode when the metadata's sockets have `x11` or `fallback-x11`
/// and not `wayland`, unless the app table's `display` decides (`x11` is X11 mode; `wayland` and
/// `gamescope` are not, the launch refuses the latter before it gets here).
pub fn needs_x11(metadata: &str, table_display: Option<Display>) -> bool {
    if let Some(display) = table_display {
        return display == Display::X11;
    }
    let sockets = context_sockets(metadata);
    let has = |name: &str| sockets.iter().any(|s| s == name);
    (has("x11") || has("fallback-x11")) && !has("wayland")
}

/// The metadata file of an installed app in the Flatpak installation under `root`.
pub fn metadata_path(root: &Path, app_id: &str) -> PathBuf {
    root.join("app")
        .join(app_id)
        .join("current")
        .join("active")
        .join("metadata")
}

/// `needs_x11` from the files: the app's metadata under `root` and its table row's `display`. A
/// file that cannot be read counts as empty (so an app without metadata runs on Wayland).
pub fn display_mode_x11(root: &Path, app_id: &str, table_display: Option<Display>) -> bool {
    if !valid_session_app_id(app_id) {
        return false;
    }
    let metadata = std::fs::read_to_string(metadata_path(root, app_id)).unwrap_or_default();
    needs_x11(&metadata, table_display)
}

/// One Xauthority record (the layout of libXau's `XauWriteAuth`): family, then address, display
/// number, auth name and auth data, each a big-endian 16-bit length and its bytes. `FamilyWild`
/// with an empty address matches any host.
pub fn xauth_record(display: u32, cookie: &[u8; COOKIE_LEN]) -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(&FAMILY_WILD.to_be_bytes());
    let number = display.to_string();
    for field in [
        &b""[..],
        number.as_bytes(),
        COOKIE_NAME.as_bytes(),
        &cookie[..],
    ] {
        let len = u16::try_from(field.len()).expect("every field is shorter than 64 KiB");
        out.extend_from_slice(&len.to_be_bytes());
        out.extend_from_slice(field);
    }
    out
}

/// `dir/name`, with `/` on every host (these paths are Linux paths; the tests run on Windows too).
pub(crate) fn file_in(dir: &Path, name: &str) -> PathBuf {
    PathBuf::from(format!("{}/{name}", dir.display()))
}

pub fn socket_path(display: u32) -> PathBuf {
    PathBuf::from(format!("{X11_SOCKET_DIR}/X{display}"))
}

pub fn lock_path(display: u32) -> PathBuf {
    PathBuf::from(format!("/tmp/.X{display}-lock"))
}

/// The instance directory of `app_id` in the profile user's runtime directory.
pub fn instance_dir(runtime_dir: &Path, app_id: &str) -> PathBuf {
    PathBuf::from(format!("{}/ruya-x11/{app_id}", runtime_dir.display()))
}

/// The lock of `app_id`'s run: held by its app-run from before the directory is made until app-run
/// ends, however it ends. Outside the instance directory, which is removed while it is held.
pub fn lock_file(runtime_dir: &Path, app_id: &str) -> PathBuf {
    PathBuf::from(format!("{}/ruya-x11-locks/{app_id}", runtime_dir.display()))
}

/// The satellite's argument list for `display` with the cookie file `auth`. No `-terminate`:
/// `bridge_stopped` relies on Xwayland outliving the app's end, so a normal quit never looks like a
/// dead bridge.
pub fn satellite_argv(display: u32, auth: &Path) -> Vec<String> {
    vec![
        SATELLITE_PROGRAM.to_owned(),
        format!(":{display}"),
        "-nolisten".to_owned(),
        "local".to_owned(),
        "-auth".to_owned(),
        auth.to_string_lossy().into_owned(),
    ]
}

/// What changes in app-run's environment for the satellite: its runtime directory is the
/// instance directory (its `xwls-<n>` sockets land there), its `NOTIFY_SOCKET` is our private
/// datagram socket there. `WAYLAND_DISPLAY` stays the profile's.
pub fn satellite_env(dir: &Path) -> Vec<(String, Option<String>)> {
    vec![
        (
            "XDG_RUNTIME_DIR".to_owned(),
            Some(dir.to_string_lossy().into_owned()),
        ),
        (
            "NOTIFY_SOCKET".to_owned(),
            Some(file_in(dir, NOTIFY_FILE).to_string_lossy().into_owned()),
        ),
    ]
}

/// What changes in app-run's environment for the app: the X display and its cookie, SDL and
/// the session type say X11 (`console_env` says Wayland), and there is no Wayland socket, so a
/// toolkit that would try Wayland first does not.
pub fn app_env_x11(display: u32, auth: &Path) -> Vec<(String, Option<String>)> {
    vec![
        ("DISPLAY".to_owned(), Some(format!(":{display}"))),
        (
            "XAUTHORITY".to_owned(),
            Some(auth.to_string_lossy().into_owned()),
        ),
        ("SDL_VIDEODRIVER".to_owned(), Some("x11".to_owned())),
        ("XDG_SESSION_TYPE".to_owned(), Some("x11".to_owned())),
        ("WAYLAND_DISPLAY".to_owned(), None),
    ]
}

/// How a process ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum End {
    Code(i32),
    Signal(i32),
}

/// The OS as `app-run` sees it (`app_run::run`), in both display modes: the X server's steps and
/// the app's run.
pub trait X11Os {
    fn exists(&self, path: &Path) -> bool;
    fn read(&self, path: &Path) -> Option<String>;
    /// Creates the directory with mode 0700, also when it exists. Its parent must be there and is
    /// left as it is (`/run/user/<uid>` is not ours).
    fn make_private_dir(&mut self, path: &Path) -> io::Result<()>;
    /// Writes the file with mode 0600.
    fn write_private(&mut self, path: &Path, bytes: &[u8]) -> io::Result<()>;
    fn set_private(&mut self, path: &Path) -> io::Result<()>;
    /// Takes the lock on the file `path` (made when it is not there) without waiting, and keeps it
    /// until this process ends; no child inherits it. False when another process has it.
    fn lock(&mut self, path: &Path) -> io::Result<bool>;
    fn remove_file(&mut self, path: &Path);
    fn remove_dir_all(&mut self, path: &Path);
    fn random(&mut self, buf: &mut [u8]) -> io::Result<()>;
    /// Starts a child with these changes to app-run's environment (`None` removes); its pid.
    fn spawn(&mut self, argv: &[String], env: &[(String, Option<String>)]) -> io::Result<u32>;
    /// How the child ended (it is reaped then), `None` while it runs.
    fn child_end(&mut self, pid: u32) -> Option<End>;
    /// SIGTERM to the child, SIGKILL after `grace`, and reaps it.
    fn stop_child(&mut self, pid: u32, grace: Duration);
    /// Starts the app's run with these changes to the environment and the write end of a fresh
    /// pipe as its descriptor 3 (`app_run::INSTANCE_ID_FD`, named by `--instance-id-fd=3`); our
    /// own write end is closed once it runs. Its pid.
    fn spawn_app(&mut self, argv: &[String], env: &[(String, Option<String>)]) -> io::Result<u32>;
    /// One read of that pipe, at most `max` bytes: it waits until the run writes or every write
    /// end is closed, and never reads on to the end (Flatpak may hand the descriptor on into the
    /// sandbox). Empty when the run closed it, or ended, without writing.
    fn read_instance_id(&mut self, max: usize) -> io::Result<Vec<u8>>;
    /// Waits for the child to end (it is reaped then).
    fn wait_child(&mut self, pid: u32) -> io::Result<End>;
    /// From now on a SIGTERM to app-run is noted (`stop_age`) and does not end it. A child started
    /// later has the default action again (a handler does not survive an exec).
    fn hold_stop(&mut self);
    /// How long ago the first SIGTERM came since `hold_stop`; `None`: none did.
    fn stop_age(&self) -> Option<Duration>;
    /// Has a scope of the app `app_id` in our user manager a process
    /// (`ruya_flatpak::scope::is_app_scope`: its children's scopes too, they use our server)?
    fn app_lives(&self, app_id: &str) -> bool;
    /// Sends `message` as one datagram to the service manager's notify socket (`NOTIFY_SOCKET`: a
    /// path, or an abstract name after `@`).
    fn notify_manager(&mut self, socket: &str, message: &str) -> io::Result<()>;
    /// Sends `BARRIER=1` to that socket with the write end of a fresh pipe and waits at most `max`
    /// for the manager to close it, which it does once it has taken every message sent before
    /// (`sd_notify_barrier`): true when it did in time (ADR-060).
    fn notify_barrier(&mut self, socket: &str, max: Duration) -> io::Result<bool>;
    /// A `.play` app's status file, `rel` below the profile's home `home`, and which file that is
    /// (`app_run::read_play_state`: no link followed, at most `MAX_STATE_BYTES`).
    fn read_play_state(&self, home: &Path, rel: &str) -> io::Result<(Vec<u8>, FileId)>;
    fn alive(&self, pid: u32) -> bool;
    /// Binds the private datagram socket the satellite notifies (replacing an older one).
    fn notify_bind(&mut self, path: &Path) -> io::Result<()>;
    /// Reads what has arrived on that socket; true once a `READY=1` came whose sender (the
    /// kernel's credentials, not the message) is `sender`. A message from another pid is dropped.
    fn notify_ready(&mut self, sender: u32) -> bool;
    /// The live children of `pid`.
    fn children_of(&self, pid: u32) -> Vec<u32>;
    /// Is the file owned by the user this helper runs as?
    fn is_own(&self, path: &Path) -> bool;
    fn parent_of(&self, pid: u32) -> Option<u32>;
    /// SIGTERM (or SIGKILL with `hard`) to a process that is not our child.
    fn signal(&mut self, pid: u32, hard: bool);
    fn sleep(&mut self, d: Duration);
    fn log(&mut self, line: &str);
}

/// The pid in an X lock file (`%10d\n`); the satellite's Xwayland does not write one, another
/// X server might.
fn lock_pid(os: &dyn X11Os, display: u32) -> Option<u32> {
    os.read(&lock_path(display))?.trim().parse().ok()
}

fn taken(os: &dyn X11Os, display: u32) -> bool {
    os.exists(&socket_path(display)) || os.exists(&lock_path(display))
}

/// The lowest display from `from` with neither a socket nor a lock.
pub fn free_display(os: &dyn X11Os, from: u32) -> Option<u32> {
    (from..DISPLAY_LIMIT).find(|&n| !taken(os, n))
}

enum Start {
    /// Up; the live children of the satellite (Xwayland).
    Ready(Vec<u32>),
    Failed,
}

/// Waits until the satellite `sat` has said `READY=1` on the notify socket and `display`'s socket
/// exists. The satellite is our own child, so its word is the proof; a socket or lock file that
/// another server could write is not.
fn wait_ready(os: &mut dyn X11Os, sat: u32, display: u32) -> Start {
    let mut said_ready = false;
    for _ in 0..READY_POLLS {
        if os.child_end(sat).is_some() {
            return Start::Failed;
        }
        said_ready = os.notify_ready(sat) || said_ready;
        if said_ready && os.exists(&socket_path(display)) {
            return Start::Ready(os.children_of(sat));
        }
        os.sleep(READY_POLL);
    }
    os.log(&format!("display :{display} did not come up in time"));
    os.stop_child(sat, STOP_GRACE);
    Start::Failed
}

/// Removes the instance directory and, when the display it recorded has no live server any more,
/// that display's socket and lock. A display that another server holds now is left alone.
pub fn cleanup(os: &mut dyn X11Os, dir: &Path) {
    let recorded = |os: &dyn X11Os, name: &str| {
        os.read(&file_in(dir, name))
            .and_then(|s| s.trim().parse::<u32>().ok())
    };
    let display = recorded(os, DISPLAY_FILE);
    let satellite = recorded(os, SATELLITE_FILE);
    if let Some(n) = display {
        clear_display(os, n, satellite);
    }
    os.remove_dir_all(dir);
}

/// Clears display `n` unless a server holds it: the satellite recorded in our instance directory
/// is still alive, or the lock names a live pid. A socket or lock goes only when it is ours (a
/// file of another user is never removed).
fn clear_display(os: &mut dyn X11Os, n: u32, satellite: Option<u32>) {
    let live = satellite.is_some_and(|pid| os.alive(pid))
        || lock_pid(os, n).is_some_and(|pid| os.alive(pid));
    if live {
        return;
    }
    for path in [socket_path(n), lock_path(n)] {
        if os.is_own(&path) {
            os.remove_file(&path);
        }
    }
}

/// Waits for a process that is not our child to end; SIGTERM, then SIGKILL after `STOP_GRACE`.
fn end_process(os: &mut dyn X11Os, pid: u32) {
    let polls = (STOP_GRACE.as_millis() / READY_POLL.as_millis()) as u32;
    for hard in [false, true] {
        if !os.alive(pid) {
            return;
        }
        os.signal(pid, hard);
        for _ in 0..polls {
            if !os.alive(pid) {
                return;
            }
            os.sleep(READY_POLL);
        }
    }
}

/// Did the bridge end while the app ran? The satellite is our child, so its status is known; its
/// Xwayland is not, we only see that it is gone. The line for the journal, `None` when both live.
fn bridge_stopped(os: &mut dyn X11Os, sat: u32, xwayland: &[u32]) -> Option<String> {
    if let Some(end) = os.child_end(sat) {
        let how = match end {
            End::Code(code) => format!("exited with status {code}"),
            End::Signal(sig) => format!("was killed by signal {sig}"),
        };
        return Some(format!("{SATELLITE_NAME} {how}"));
    }
    xwayland
        .iter()
        .any(|&pid| !os.alive(pid))
        .then(|| "Xwayland ended".to_owned())
}

/// A private X server that `start_server` brought up for one app: its display, the cookie file
/// the app gets, the satellite and its Xwayland, and the instance directory.
#[derive(Debug)]
pub struct XServer {
    pub display: u32,
    pub auth: PathBuf,
    sat: u32,
    xwayland: Vec<u32>,
    dir: PathBuf,
}

impl XServer {
    /// What changes in app-run's environment for the app on this server (`app_env_x11`).
    pub fn app_env(&self) -> Vec<(String, Option<String>)> {
        app_env_x11(self.display, &self.auth)
    }
}

/// Takes the lock of a new run (`lock_file`), waiting for a cleanup of the run before that is still
/// at it (a few files, `STOP_GRACE` at most). False, with the reason logged, without it.
fn lock_run(os: &mut dyn X11Os, runtime: &Path, app_id: &str) -> bool {
    let path = lock_file(runtime, app_id);
    let polls = (STOP_GRACE.as_millis() / READY_POLL.as_millis()) as u32;
    let mut taken = path
        .parent()
        .map_or(Ok(()), |dir| os.make_private_dir(dir))
        .and_then(|()| os.lock(&path));
    for _ in 0..polls {
        if !matches!(taken, Ok(false)) {
            break;
        }
        os.sleep(READY_POLL);
        taken = os.lock(&path);
    }
    match taken {
        Ok(true) => return true,
        Ok(false) => os.log(&format!("{} is held by another run", path.display())),
        Err(err) => os.log(&format!("cannot lock {}: {err}", path.display())),
    }
    false
}

/// Starts the private X server of `app_id` (a valid id, checked by the caller): steps 1 to 3 of
/// the module comment. `None`, with the reason logged and everything it made removed, when no
/// server came up.
pub fn start_server(
    os: &mut dyn X11Os,
    app_id: &str,
    runtime_dir: Option<&str>,
    wayland: Option<&str>,
) -> Option<XServer> {
    let Some(runtime) = runtime_dir.filter(|d| d.starts_with('/')) else {
        os.log("XDG_RUNTIME_DIR is not set");
        return None;
    };
    if wayland.is_none_or(|w| w.is_empty()) {
        os.log("WAYLAND_DISPLAY is not set");
        return None;
    }
    if !os.exists(Path::new(X11_SOCKET_DIR)) {
        os.log(&format!("{X11_SOCKET_DIR} does not exist"));
        return None;
    }
    if !lock_run(os, Path::new(runtime), app_id) {
        return None;
    }
    let dir = instance_dir(Path::new(runtime), app_id);
    let parent = dir.parent().unwrap_or(&dir);
    // A directory left by a run whose cleanup never ran (ruya-session was not there to see its
    // end) goes first.
    if os.exists(&dir) {
        cleanup(os, &dir);
    }
    let made = os
        .make_private_dir(parent)
        .and_then(|()| os.make_private_dir(&dir));
    if let Err(err) = made {
        os.log(&format!("cannot make {}: {err}", dir.display()));
        return None;
    }
    let mut cookie = [0u8; COOKIE_LEN];
    if let Err(err) = os.random(&mut cookie) {
        os.log(&format!("no random cookie: {err}"));
        os.remove_dir_all(&dir);
        return None;
    }
    let auth = file_in(&dir, AUTH_FILE);
    let mut from = 0;
    let mut started = None;
    for _ in 0..DISPLAY_TRIES {
        let Some(n) = free_display(os, from) else {
            os.log("no free X display");
            break;
        };
        let written = os
            .write_private(&auth, &xauth_record(n, &cookie))
            .and_then(|()| {
                os.write_private(&file_in(&dir, DISPLAY_FILE), format!("{n}\n").as_bytes())
            });
        if let Err(err) = written {
            os.log(&format!("cannot write the X cookie: {err}"));
            break;
        }
        if let Err(err) = os.notify_bind(&file_in(&dir, NOTIFY_FILE)) {
            os.log(&format!("cannot bind the notify socket: {err}"));
            break;
        }
        let sat = match os.spawn(&satellite_argv(n, &auth), &satellite_env(&dir)) {
            Ok(pid) => pid,
            Err(err) => {
                os.log(&format!("cannot start {SATELLITE_PROGRAM}: {err}"));
                break;
            }
        };
        if let Err(err) = os.write_private(
            &file_in(&dir, SATELLITE_FILE),
            format!("{sat}\n").as_bytes(),
        ) {
            os.log(&format!("cannot record the satellite: {err}"));
            os.stop_child(sat, STOP_GRACE);
            break;
        }
        match wait_ready(os, sat, n) {
            Start::Ready(xwayland) => {
                started = Some((n, sat, xwayland));
                break;
            }
            Start::Failed if taken(os, n) => {
                os.log(&format!(
                    "display :{n} was taken meanwhile, trying the next one"
                ));
                from = n + 1;
            }
            Start::Failed => {
                os.log(&format!("the X server for display :{n} did not start"));
                break;
            }
        }
    }
    let Some((n, sat, xwayland)) = started else {
        os.log(&format!("{app_id}: launch failed, no X server"));
        cleanup(os, &dir);
        return None;
    };
    let server = XServer {
        display: n,
        auth,
        sat,
        xwayland,
        dir,
    };
    if let Err(err) = os.set_private(&socket_path(n)) {
        os.log(&format!("cannot make the X socket private: {err}"));
        stop_server(os, server);
        return None;
    }
    os.log(&format!("{app_id} runs on display :{n}"));
    Some(server)
}

/// Stops the satellite, waits for its Xwayland and removes what the server left.
fn stop_server(os: &mut dyn X11Os, server: XServer) {
    os.stop_child(server.sat, STOP_GRACE);
    for pid in server.xwayland {
        end_process(os, pid);
    }
    cleanup(os, &server.dir);
}

/// Step 5 of the module comment, after the app ended as `end`: the bridge check, the stop and the
/// cleanup. Returns how app-run ends: `end`, or 1 for an exit 0 when the bridge stopped under the
/// app.
pub fn end_server(os: &mut dyn X11Os, server: XServer, end: End) -> End {
    // Looked at before the stop below, so only a bridge that ended by itself counts. An app that
    // lost its X server ends by itself, nonzero or not; the end is "crashed" either way.
    let stopped = bridge_stopped(os, server.sat, &server.xwayland);
    stop_server(os, server);
    match stopped {
        Some(which) => {
            os.log(&format!("the X11 bridge stopped: {which}"));
            match end {
                End::Code(0) => End::Code(1),
                other => other,
            }
        }
        None => end,
    }
}

/// The `x11-cleanup` subcommand: removes what a run that has ended left, as `end_server` does.
/// Nothing when it left nothing, and nothing while a run of the app lives (`lock_file`).
pub fn run_cleanup(os: &mut dyn X11Os, app_id: &str, runtime_dir: Option<&str>) {
    if !valid_session_app_id(app_id) {
        return;
    }
    if let Some(runtime) = runtime_dir.filter(|d| d.starts_with('/')) {
        let dir = instance_dir(Path::new(runtime), app_id);
        if !os.exists(&dir) {
            return;
        }
        match os.lock(&lock_file(Path::new(runtime), app_id)) {
            Ok(true) => cleanup(os, &dir),
            Ok(false) => os.log(&format!("{app_id} runs: its X server is left alone")),
            Err(err) => os.log(&format!("{app_id}: no lock, nothing cleaned: {err}")),
        }
    }
}

#[cfg(target_os = "linux")]
pub use linux::LinuxOs;

#[cfg(target_os = "linux")]
mod linux {
    use super::{End, FileId, X11Os};
    use crate::steam_probe::own_app_slice;
    use ruya_flatpak::scope::is_app_scope;
    use std::collections::HashMap;
    use std::fs::{DirBuilder, File, OpenOptions, Permissions, TryLockError};
    use std::io::{self, Read, Write};
    use std::os::fd::{AsFd, FromRawFd, OwnedFd};
    use std::os::linux::net::SocketAddrExt;
    use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt};
    use std::os::unix::io::AsRawFd;
    use std::os::unix::net::{SocketAddr, UnixDatagram};
    use std::os::unix::process::{CommandExt, ExitStatusExt};
    use std::path::{Path, PathBuf};
    use std::process::{Child, Command, ExitStatus, Stdio};
    use std::sync::atomic::{AtomicI64, Ordering};
    use std::time::{Duration, Instant};

    /// When the first SIGTERM came, on the monotonic clock in milliseconds; 0: none did.
    static STOPPED_AT: AtomicI64 = AtomicI64::new(0);

    fn monotonic_ms() -> i64 {
        // SAFETY: an all-zero timespec is a valid one.
        let mut now: libc::timespec = unsafe { std::mem::zeroed() };
        // SAFETY: clock_gettime(2) writes only `now`; it is async-signal-safe.
        unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut now) };
        now.tv_sec * 1000 + now.tv_nsec / 1_000_000
    }

    extern "C" fn note_stop(_signal: libc::c_int) {
        let _ =
            STOPPED_AT.compare_exchange(0, monotonic_ms(), Ordering::Relaxed, Ordering::Relaxed);
    }

    /// `X11Os::app_lives` in the user manager's `slice` folder. A scope that cannot be read counts
    /// as gone when it is not there, and as alive otherwise (the caller's wait is bounded).
    fn app_lives_in(slice: &Path, app_id: &str) -> bool {
        let Ok(entries) = std::fs::read_dir(slice) else {
            return false;
        };
        entries
            .flatten()
            .filter(|e| {
                e.file_name()
                    .to_str()
                    .is_some_and(|name| is_app_scope(app_id, name))
            })
            .any(|e| {
                match std::fs::read_to_string(e.path().join("cgroup.events")) {
                    Ok(events) => events.lines().any(|line| line == "populated 1"),
                    // ENODEV: the cgroup went between the open and the read.
                    Err(err) => {
                        err.kind() != io::ErrorKind::NotFound
                            && err.raw_os_error() != Some(libc::ENODEV)
                    }
                }
            })
    }

    #[derive(Default)]
    pub struct LinuxOs {
        children: HashMap<u32, Child>,
        notify: Option<UnixDatagram>,
        /// The lock of this run (`lock_file`): open, and so held, until this process ends. Rust
        /// opens it close-on-exec, so no child holds it on.
        lock: Option<File>,
        /// The read end of the app's instance-id pipe, until it is read once.
        id_pipe: Option<File>,
    }

    /// A pipe whose two ends close on exec (`pipe2(O_CLOEXEC)`): (read end, write end).
    fn cloexec_pipe() -> io::Result<(File, OwnedFd)> {
        let mut fds: [libc::c_int; 2] = [-1; 2];
        // SAFETY: pipe2(2) writes two new descriptors into the array when it succeeds.
        if unsafe { libc::pipe2(fds.as_mut_ptr(), libc::O_CLOEXEC) } != 0 {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: both descriptors were just opened by pipe2 and nothing else owns them.
        Ok(unsafe { (File::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1])) })
    }

    /// A datagram socket connected to the service manager's notify socket (`NOTIFY_SOCKET`: a
    /// path, or an abstract name after `@`).
    fn manager_socket(socket: &str) -> io::Result<UnixDatagram> {
        let sock = UnixDatagram::unbound()?;
        match socket.strip_prefix('@') {
            Some(name) => sock.connect_addr(&SocketAddr::from_abstract_name(name.as_bytes())?)?,
            None => sock.connect(socket)?,
        }
        Ok(sock)
    }

    /// Waits at most `max` for every write end of the pipe `read` to be closed: true when they
    /// were (`POLLHUP`).
    fn wait_hangup(read: &File, max: Duration) -> io::Result<bool> {
        let deadline = Instant::now() + max;
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            let mut pfd = libc::pollfd {
                fd: read.as_raw_fd(),
                events: 0,
                revents: 0,
            };
            let ms = libc::c_int::try_from(left.as_millis()).unwrap_or(libc::c_int::MAX);
            // SAFETY: poll(2) on one pollfd that lives through the call.
            let n = unsafe { libc::poll(&mut pfd, 1, ms) };
            if n < 0 {
                let err = io::Error::last_os_error();
                if err.kind() == io::ErrorKind::Interrupted {
                    continue;
                }
                return Err(err);
            }
            if pfd.revents & libc::POLLHUP != 0 {
                return Ok(true);
            }
            if left.is_zero() {
                return Ok(false);
            }
        }
    }

    fn command(argv: &[String], env: &[(String, Option<String>)]) -> Command {
        let mut cmd = Command::new(&argv[0]);
        cmd.args(&argv[1..]).stdin(Stdio::null());
        for (key, value) in env {
            match value {
                Some(v) => cmd.env(key, v),
                None => cmd.env_remove(key),
            };
        }
        cmd
    }

    fn end_of(status: ExitStatus) -> End {
        match (status.code(), status.signal()) {
            (Some(code), _) => End::Code(code),
            (None, Some(sig)) => End::Signal(sig),
            (None, None) => End::Code(1),
        }
    }

    impl X11Os for LinuxOs {
        fn exists(&self, path: &Path) -> bool {
            // The socket and the lock count even when they are dangling or unreadable.
            std::fs::symlink_metadata(path).is_ok()
        }
        fn read(&self, path: &Path) -> Option<String> {
            let mut text = String::new();
            std::fs::File::open(path)
                .ok()?
                .take(64)
                .read_to_string(&mut text)
                .ok()?;
            Some(text)
        }
        fn make_private_dir(&mut self, path: &Path) -> io::Result<()> {
            DirBuilder::new()
                .mode(0o700)
                .create(path)
                .or_else(|err| match err.kind() {
                    io::ErrorKind::AlreadyExists => Ok(()),
                    _ => Err(err),
                })?;
            std::fs::set_permissions(path, Permissions::from_mode(0o700))
        }
        fn write_private(&mut self, path: &Path, bytes: &[u8]) -> io::Result<()> {
            let mut file = OpenOptions::new()
                .write(true)
                .create(true)
                .truncate(true)
                .mode(0o600)
                .open(path)?;
            file.set_permissions(Permissions::from_mode(0o600))?;
            file.write_all(bytes)?;
            file.sync_all()
        }
        fn set_private(&mut self, path: &Path) -> io::Result<()> {
            std::fs::set_permissions(path, Permissions::from_mode(0o700))
        }
        fn lock(&mut self, path: &Path) -> io::Result<bool> {
            let file = OpenOptions::new()
                .write(true)
                .create(true)
                .truncate(false)
                .mode(0o600)
                .open(path)?;
            match file.try_lock() {
                Ok(()) => {
                    self.lock = Some(file);
                    Ok(true)
                }
                Err(TryLockError::WouldBlock) => Ok(false),
                Err(TryLockError::Error(err)) => Err(err),
            }
        }
        fn remove_file(&mut self, path: &Path) {
            let _ = std::fs::remove_file(path);
        }
        fn remove_dir_all(&mut self, path: &Path) {
            let _ = std::fs::remove_dir_all(path);
        }
        fn random(&mut self, buf: &mut [u8]) -> io::Result<()> {
            std::fs::File::open("/dev/urandom")?.read_exact(buf)
        }
        fn spawn(&mut self, argv: &[String], env: &[(String, Option<String>)]) -> io::Result<u32> {
            let child = command(argv, env).spawn()?;
            let pid = child.id();
            self.children.insert(pid, child);
            Ok(pid)
        }
        fn child_end(&mut self, pid: u32) -> Option<End> {
            // A child that is not ours (never spawned, or stopped already) has no status to give.
            let Some(child) = self.children.get_mut(&pid) else {
                return Some(End::Code(-1));
            };
            match child.try_wait() {
                Ok(None) => None,
                Ok(Some(status)) => Some(end_of(status)),
                Err(_) => Some(End::Code(-1)),
            }
        }
        fn stop_child(&mut self, pid: u32, grace: Duration) {
            let Some(mut child) = self.children.remove(&pid) else {
                return;
            };
            if matches!(child.try_wait(), Ok(Some(_))) {
                return;
            }
            // SAFETY: plain kill(2) on our own unreaped child.
            unsafe {
                libc::kill(pid as libc::pid_t, libc::SIGTERM);
            }
            let deadline = Instant::now() + grace;
            while Instant::now() < deadline {
                if !matches!(child.try_wait(), Ok(None)) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            let _ = child.kill();
            let _ = child.wait();
        }
        fn spawn_app(
            &mut self,
            argv: &[String],
            env: &[(String, Option<String>)],
        ) -> io::Result<u32> {
            let (read, write) = cloexec_pipe()?;
            let wfd = write.as_raw_fd();
            let target = crate::app_run::INSTANCE_ID_FD;
            let mut cmd = command(argv, env);
            // SAFETY: the closure runs in the child between fork and exec and calls only dup2(2)
            // and fcntl(2), which are async-signal-safe.
            unsafe {
                cmd.pre_exec(move || {
                    // The copy dup2 makes does not close on exec; a write end that already has the
                    // number keeps its flag, which is cleared instead.
                    let rc = if wfd == target {
                        libc::fcntl(wfd, libc::F_SETFD, 0)
                    } else {
                        libc::dup2(wfd, target)
                    };
                    if rc < 0 {
                        return Err(io::Error::last_os_error());
                    }
                    Ok(())
                });
            }
            let child = cmd.spawn()?;
            // Only the run holds a write end now, so its end without an id reads as end of file.
            drop(write);
            let pid = child.id();
            self.children.insert(pid, child);
            self.id_pipe = Some(read);
            Ok(pid)
        }
        fn read_instance_id(&mut self, max: usize) -> io::Result<Vec<u8>> {
            // Read once and closed after: Flatpak writes the id with one write of a few bytes,
            // which a pipe delivers whole (POSIX: a write of at most PIPE_BUF bytes is atomic).
            let Some(mut pipe) = self.id_pipe.take() else {
                return Ok(Vec::new());
            };
            let mut buf = vec![0u8; max];
            loop {
                match pipe.read(&mut buf) {
                    Ok(n) => {
                        buf.truncate(n);
                        return Ok(buf);
                    }
                    Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                    Err(e) => return Err(e),
                }
            }
        }
        fn wait_child(&mut self, pid: u32) -> io::Result<End> {
            let Some(mut child) = self.children.remove(&pid) else {
                return Err(io::Error::from(io::ErrorKind::NotFound));
            };
            Ok(end_of(child.wait()?))
        }
        fn hold_stop(&mut self) {
            // SAFETY: the zeroed sigaction is a valid one (no flags, an empty mask); the handler
            // reads a clock and stores to an atomic, both async-signal-safe.
            unsafe {
                let mut action: libc::sigaction = std::mem::zeroed();
                action.sa_sigaction = note_stop as extern "C" fn(libc::c_int) as libc::sighandler_t;
                action.sa_flags = libc::SA_RESTART;
                libc::sigaction(libc::SIGTERM, &action, std::ptr::null_mut());
            }
        }
        fn stop_age(&self) -> Option<Duration> {
            let at = STOPPED_AT.load(Ordering::Relaxed);
            (at != 0).then(|| {
                Duration::from_millis(u64::try_from(monotonic_ms() - at).unwrap_or_default())
            })
        }
        fn app_lives(&self, app_id: &str) -> bool {
            own_app_slice().is_some_and(|slice| {
                app_lives_in(&PathBuf::from(format!("/sys/fs/cgroup{slice}")), app_id)
            })
        }
        fn notify_manager(&mut self, socket: &str, message: &str) -> io::Result<()> {
            manager_socket(socket)?.send(message.as_bytes())?;
            Ok(())
        }
        fn notify_barrier(&mut self, socket: &str, max: Duration) -> io::Result<bool> {
            let sock = manager_socket(socket)?;
            let (read, write) = cloexec_pipe()?;
            // The one SCM_RIGHTS send (ruya-seqpacket); it takes any connected socket.
            ruya_seqpacket::send_with_fds(sock.as_fd(), b"BARRIER=1", &[write.as_fd()])?;
            // The manager holds the only other write end now: its close is the answer.
            drop(write);
            wait_hangup(&read, max)
        }
        fn read_play_state(&self, home: &Path, rel: &str) -> io::Result<(Vec<u8>, FileId)> {
            crate::app_run::read_play_state(home, rel)
        }
        fn alive(&self, pid: u32) -> bool {
            // Only a process that is not a zombie counts.
            let Ok(stat) = std::fs::read_to_string(format!("/proc/{pid}/stat")) else {
                return false;
            };
            let state = stat.rsplit_once(')').map(|(_, rest)| rest.trim_start());
            !state.is_some_and(|s| s.starts_with('Z') || s.starts_with('X'))
        }
        fn notify_bind(&mut self, path: &Path) -> io::Result<()> {
            let _ = std::fs::remove_file(path);
            let sock = UnixDatagram::bind(path)?;
            sock.set_nonblocking(true)?;
            let on: libc::c_int = 1;
            // SAFETY: setsockopt(2) on our own open socket with a c_int that outlives the call.
            let rc = unsafe {
                libc::setsockopt(
                    sock.as_raw_fd(),
                    libc::SOL_SOCKET,
                    libc::SO_PASSCRED,
                    &on as *const libc::c_int as *const libc::c_void,
                    std::mem::size_of::<libc::c_int>() as libc::socklen_t,
                )
            };
            if rc != 0 {
                return Err(io::Error::last_os_error());
            }
            self.notify = Some(sock);
            Ok(())
        }
        fn notify_ready(&mut self, sender: u32) -> bool {
            let Some(sock) = &self.notify else {
                return false;
            };
            let fd = sock.as_raw_fd();
            let mut ready = false;
            loop {
                let mut data = [0u8; 512];
                // 8-byte aligned room for one SCM_CREDENTIALS message.
                let mut control = [0u64; 8];
                let mut iov = libc::iovec {
                    iov_base: data.as_mut_ptr() as *mut libc::c_void,
                    iov_len: data.len(),
                };
                // SAFETY: an all-zero msghdr is a valid empty one.
                let mut msg: libc::msghdr = unsafe { std::mem::zeroed() };
                msg.msg_iov = &mut iov;
                msg.msg_iovlen = 1;
                msg.msg_control = control.as_mut_ptr() as *mut libc::c_void;
                msg.msg_controllen = std::mem::size_of_val(&control) as _;
                // SAFETY: msg points at buffers that live through the call.
                let n = unsafe { libc::recvmsg(fd, &mut msg, libc::MSG_DONTWAIT) };
                if n < 0 {
                    break;
                }
                let mut from: Option<u32> = None;
                // SAFETY: the cmsg walk stays inside `control`, as filled in by the kernel.
                unsafe {
                    let mut c = libc::CMSG_FIRSTHDR(&msg);
                    while !c.is_null() {
                        if (*c).cmsg_level == libc::SOL_SOCKET
                            && (*c).cmsg_type == libc::SCM_CREDENTIALS
                        {
                            let cred =
                                std::ptr::read_unaligned(libc::CMSG_DATA(c) as *const libc::ucred);
                            from = Some(cred.pid as u32);
                        }
                        c = libc::CMSG_NXTHDR(&msg, c);
                    }
                }
                let text = String::from_utf8_lossy(&data[..n as usize]).into_owned();
                if from == Some(sender) && text.lines().any(|l| l == "READY=1") {
                    ready = true;
                }
            }
            ready
        }
        fn children_of(&self, pid: u32) -> Vec<u32> {
            let Ok(entries) = std::fs::read_dir("/proc") else {
                return Vec::new();
            };
            entries
                .flatten()
                .filter_map(|e| e.file_name().to_str()?.parse::<u32>().ok())
                .filter(|&c| self.parent_of(c) == Some(pid) && self.alive(c))
                .collect()
        }
        fn is_own(&self, path: &Path) -> bool {
            // SAFETY: geteuid(2) cannot fail.
            let me = unsafe { libc::geteuid() };
            std::fs::symlink_metadata(path).is_ok_and(|m| m.uid() == me)
        }
        fn parent_of(&self, pid: u32) -> Option<u32> {
            let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
            // "pid (comm) state ppid ...": comm may hold spaces and parentheses.
            let (_, rest) = stat.rsplit_once(')')?;
            rest.split_whitespace().nth(1)?.parse().ok()
        }
        fn signal(&mut self, pid: u32, hard: bool) {
            let sig = if hard { libc::SIGKILL } else { libc::SIGTERM };
            // SAFETY: plain kill(2); a pid that is gone gives ESRCH, which is ignored.
            unsafe {
                libc::kill(pid as libc::pid_t, sig);
            }
        }
        fn sleep(&mut self, d: Duration) {
            std::thread::sleep(d);
        }
        fn log(&mut self, line: &str) {
            eprintln!("ruya-session app-run: {line}");
        }
    }

    /// Ends this process the way the app ended: its exit code, or the same signal.
    pub fn exit_like(end: End) -> ! {
        match end {
            End::Code(code) => std::process::exit(code),
            End::Signal(sig) => {
                // SAFETY: restores the default action and raises the signal on ourselves.
                unsafe {
                    libc::signal(sig, libc::SIG_DFL);
                    libc::raise(sig);
                }
                std::process::exit(128 + sig)
            }
        }
    }

    /// The real pipe, descriptor and socket of `app-run` (Linux hosts only: CI's tests).
    #[cfg(test)]
    mod tests {
        use super::*;

        fn sh(script: &str) -> Vec<String> {
            ["sh", "-c", script].map(str::to_owned).to_vec()
        }

        #[test]
        fn the_run_writes_its_id_on_descriptor_3_and_one_read_takes_it() {
            let mut os = LinuxOs::default();
            let pid = os
                .spawn_app(&sh("printf 2468 >&3; exec 3>&-; exit 7"), &[])
                .expect("spawn");
            assert_eq!(os.read_instance_id(22).expect("read"), b"2468");
            assert_eq!(os.wait_child(pid).expect("wait"), End::Code(7));
            // The id stays the one read while the run keeps the descriptor open (bwrap might).
            let pid = os
                .spawn_app(&sh("printf 13 >&3; exec sleep 30"), &[])
                .expect("spawn");
            let t0 = Instant::now();
            assert_eq!(os.read_instance_id(22).expect("read"), b"13");
            assert!(
                t0.elapsed() < Duration::from_secs(10),
                "one read, not to EOF"
            );
            os.stop_child(pid, Duration::from_secs(1));
            // A run that ends without writing: an empty read, at its end.
            let pid = os.spawn_app(&sh("exit 0"), &[]).expect("spawn");
            assert!(os.read_instance_id(22).expect("read").is_empty());
            assert_eq!(os.wait_child(pid).expect("wait"), End::Code(0));
            // The run's environment changes reach it.
            let pid = os
                .spawn_app(
                    &sh("printf %s \"$RUYA_X\" >&3"),
                    &[("RUYA_X".to_owned(), Some("42".to_owned()))],
                )
                .expect("spawn");
            assert_eq!(os.read_instance_id(22).expect("read"), b"42");
            os.wait_child(pid).expect("wait");
        }

        #[test]
        fn a_held_stop_is_noted_and_does_not_reach_a_child() {
            let mut os = LinuxOs::default();
            assert_eq!(os.stop_age(), None);
            os.hold_stop();
            // SAFETY: the handler `hold_stop` set only stores to an atomic.
            unsafe { libc::raise(libc::SIGTERM) };
            assert!(os
                .stop_age()
                .is_some_and(|age| age < Duration::from_secs(60)));
            let pid = os
                .spawn_app(&sh("kill -TERM $$; exit 0"), &[])
                .expect("spawn");
            assert_eq!(
                os.wait_child(pid).expect("wait"),
                End::Signal(libc::SIGTERM)
            );
        }

        #[test]
        fn an_app_lives_while_one_of_its_own_scopes_has_a_process() {
            let slice = tempfile::tempdir().expect("tempdir");
            let scope = |name: &str, events: &str| {
                let dir = slice.path().join(name);
                std::fs::create_dir_all(&dir).expect("scope");
                std::fs::write(dir.join("cgroup.events"), events).expect("events");
            };
            let lives = || app_lives_in(slice.path(), "org.x.App");
            assert!(!lives(), "no scope");
            scope("app-flatpak-org.x.App-1.scope", "populated 0\nfrozen 0\n");
            scope("app-flatpak-org.x.Apple-2.scope", "populated 1\nfrozen 0\n");
            scope(
                "ruya-app-ruya-p1-org.x.App.service",
                "populated 1\nfrozen 0\n",
            );
            assert!(
                !lives(),
                "its scope is empty, the others are not its scopes"
            );
            scope("app-flatpak-org.x.App-3.scope", "populated 1\nfrozen 0\n");
            assert!(lives(), "a second scope of the app (a portal's child)");
        }

        #[test]
        fn a_private_directory_leaves_the_one_it_is_in_alone() {
            let dir = tempfile::tempdir().expect("tempdir");
            let mode =
                |path: &Path| std::fs::metadata(path).expect("stat").permissions().mode() & 0o777;
            let set = |path: &Path, mode| {
                std::fs::set_permissions(path, Permissions::from_mode(mode)).expect("chmod");
            };
            set(dir.path(), 0o755);
            let own = dir.path().join("ruya-x11-locks");
            let mut os = LinuxOs::default();
            os.make_private_dir(&own).expect("made");
            assert_eq!((mode(dir.path()), mode(&own)), (0o755, 0o700));
            // One that is there already, too open, is made private.
            set(&own, 0o755);
            os.make_private_dir(&own).expect("there");
            assert_eq!((mode(dir.path()), mode(&own)), (0o755, 0o700));
        }

        #[test]
        fn the_lock_of_a_run_is_its_alone_and_no_child_keeps_it() {
            let dir = tempfile::tempdir().expect("tempdir");
            let path = dir.path().join("lock");
            let mut run = LinuxOs::default();
            assert!(run.lock(&path).expect("lock"));
            let child = run.spawn(&sh("exec sleep 30"), &[]).expect("spawn");
            let mut cleanup = LinuxOs::default();
            assert!(!cleanup.lock(&path).expect("held"), "the run lives");
            // app-run dies while its satellite lives on for a moment. A child that another test of
            // this process is starting has every descriptor until its exec, so not at once: but
            // long before our own child ends.
            run.lock = None;
            let t0 = Instant::now();
            while !cleanup.lock(&path).expect("free") {
                assert!(t0.elapsed() < Duration::from_secs(10), "the child kept it");
                std::thread::sleep(Duration::from_millis(10));
            }
            run.stop_child(child, Duration::from_secs(1));
        }

        #[test]
        fn ready_reaches_the_managers_socket_as_one_datagram() {
            let dir = tempfile::tempdir().expect("tempdir");
            let path = dir.path().join("notify");
            let sock = UnixDatagram::bind(&path).expect("bind");
            let mut os = LinuxOs::default();
            let message = crate::app_run::ready_message("2468");
            os.notify_manager(path.to_str().expect("utf-8"), &message)
                .expect("send");
            let mut buf = [0u8; 128];
            let n = sock.recv(&mut buf).expect("recv");
            assert_eq!(&buf[..n], message.as_bytes());
            assert!(os
                .notify_manager(&format!("{}/none", dir.path().display()), &message)
                .is_err());
        }

        #[test]
        fn the_barrier_carries_its_pipe_and_the_managers_close_answers_it() {
            let dir = tempfile::tempdir().expect("tempdir");
            let path = dir.path().join("notify");
            let sock = UnixDatagram::bind(&path).expect("bind");
            let socket = path.to_str().expect("utf-8").to_owned();
            // The manager: takes the datagram and its one descriptor, then closes it.
            let manager = std::thread::spawn(move || {
                let got = ruya_seqpacket::receive(sock.as_fd(), 64, 2).expect("receive");
                assert_eq!(got.data, b"BARRIER=1");
                assert_eq!(got.fds.len(), 1, "one pipe end");
                assert!(!got.truncated);
                sock
            });
            let mut os = LinuxOs::default();
            assert!(os
                .notify_barrier(&socket, Duration::from_secs(5))
                .expect("barrier"));
            // A manager that keeps the pipe open: the wait runs out.
            let sock = manager.join().expect("manager");
            let kept = std::thread::spawn(move || {
                ruya_seqpacket::receive(sock.as_fd(), 64, 2).expect("receive")
            });
            assert!(!os
                .notify_barrier(&socket, Duration::from_millis(200))
                .expect("barrier"));
            drop(kept.join().expect("kept"));
        }
    }
}

#[cfg(target_os = "linux")]
pub use linux::exit_like;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::app_run::{self, Env};
    use crate::apps::AppTable;
    use crate::fake_os::{dir, Fake, APP, RUNTIME, SOCKET, WAYLAND};
    use crate::spawner::DisplayMode;

    #[test]
    fn x11_mode_follows_the_metadata_sockets_and_the_override_list() {
        let meta = |sockets: &str| {
            format!("[Application]\nname={APP}\n\n[Context]\nshared=network;ipc;\nsockets={sockets}\ndevices=all;\n")
        };
        // x11 only, fallback-x11 only: X11 mode.
        assert!(needs_x11(&meta("x11;pulseaudio;"), None));
        assert!(needs_x11(&meta("fallback-x11;pulseaudio;"), None));
        // Wayland offered: Wayland, also next to x11 or fallback-x11.
        assert!(!needs_x11(&meta("wayland;x11;pulseaudio;"), None));
        assert!(!needs_x11(&meta("wayland;fallback-x11;"), None));
        assert!(!needs_x11(&meta("wayland;pulseaudio;"), None));
        // No display socket at all, or no metadata: Wayland (the default).
        assert!(!needs_x11(&meta("pulseaudio;"), None));
        assert!(!needs_x11("", None));
        // An entry with a blank is another entry, as Flatpak reads it.
        assert!(!needs_x11(&meta("x11 ;pulseaudio;"), None));
        assert!(needs_x11(&meta("x11;wayland ;"), None));
        // A removed entry does not count.
        assert!(!needs_x11(&meta("x11;!x11;"), None));
        assert!(needs_x11(&meta("wayland;!wayland;x11;"), None));
        // `sockets` outside [Context] does not count.
        assert!(!needs_x11("[Application]\nsockets=x11;\n", None));
        // The app table's display decides over the sockets, both ways.
        assert!(needs_x11(&meta("wayland;"), Some(Display::X11)));
        assert!(!needs_x11(&meta("x11;"), Some(Display::Wayland)));
        assert!(!needs_x11(&meta("x11;"), Some(Display::Gamescope)));
        // Read as GKeyFile reads it: the last `sockets=` wins, a repeated group merges.
        assert!(needs_x11(
            "[Context]\nsockets=wayland;\nsockets=x11;\n",
            None
        ));
        assert!(!needs_x11(
            "[Context]\nsockets=x11;\nsockets=wayland;\n",
            None
        ));
        assert!(needs_x11(
            "[Context]\nshared=ipc;\n[Application]\nname=a\n[Context]\nsockets=x11;\n",
            None
        ));
        // Metadata that cannot be parsed at all (a broken line, over the cap) counts as no sockets.
        assert!(!needs_x11("[Context]\nsockets=x11;\nnonsense\n", None));
        let huge = format!("[Context]\nsockets={}\n", "x11;".repeat(20_000));
        assert!(context_sockets(&huge).is_empty());
    }

    #[test]
    fn the_image_runs_steam_in_x11_mode() {
        // The shipped table, against the Steam Flatpak's real sockets (Flathub, 2026-11-17): it
        // lists wayland too, so without the table's display Steam would start without a DISPLAY.
        let table = AppTable::load(&crate::apps::tests::image_dir());
        let steam = "[Context]\nshared=ipc;network;\nsockets=pulseaudio;wayland;x11;\n";
        let id = "com.valvesoftware.Steam";
        assert!(!needs_x11(steam, None));
        assert!(needs_x11(steam, table.display(id)));
        assert!(!needs_x11(
            "[Context]\nsockets=wayland;\n",
            table.display(APP)
        ));
    }

    #[test]
    fn the_mode_is_read_from_the_installed_metadata() {
        let root = std::env::temp_dir().join(format!("ruya-x11-meta-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let meta = metadata_path(&root, APP);
        std::fs::create_dir_all(meta.parent().expect("parent")).expect("dirs");
        std::fs::write(&meta, "[Context]\nsockets=x11;\n").expect("write");
        assert!(display_mode_x11(&root, APP, None));
        std::fs::write(&meta, "[Context]\nsockets=wayland;\n").expect("write");
        assert!(!display_mode_x11(&root, APP, None));
        assert!(display_mode_x11(&root, APP, Some(Display::X11)));
        assert!(!display_mode_x11(&root, "org.ruyaos.Racer", None));
        assert!(!display_mode_x11(&root, "../x", Some(Display::X11)));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn the_cookie_record_has_the_libxau_layout() {
        let cookie: [u8; 16] = std::array::from_fn(|i| i as u8 + 1);
        let record = xauth_record(12, &cookie);
        let mut want = vec![0xff, 0xff]; // FamilyWild
        want.extend([0, 0]); // empty address
        want.extend([0, 2, b'1', b'2']); // display number "12"
        want.extend([0, 18]);
        want.extend(b"MIT-MAGIC-COOKIE-1");
        want.extend([0, 16]);
        want.extend(1..=16u8);
        assert_eq!(record, want);
        assert_eq!(xauth_record(0, &cookie)[4..7], [0, 1, b'0']);
    }

    #[test]
    fn the_satellite_and_the_app_get_their_arguments_and_environment() {
        let auth = file_in(&dir(), "Xauthority");
        assert_eq!(
            satellite_argv(3, &auth),
            [
                "/usr/bin/xwayland-satellite",
                ":3",
                "-nolisten",
                "local",
                "-auth",
                "/run/user/1001/ruya-x11/io.github.divVerent.aaaaxy/Xauthority",
            ]
        );
        assert_eq!(
            satellite_env(&dir()),
            [
                (
                    "XDG_RUNTIME_DIR".to_owned(),
                    Some("/run/user/1001/ruya-x11/io.github.divVerent.aaaaxy".to_owned())
                ),
                (
                    "NOTIFY_SOCKET".to_owned(),
                    Some("/run/user/1001/ruya-x11/io.github.divVerent.aaaaxy/notify".to_owned())
                ),
            ]
        );
        let s = |v: &str| Some(v.to_owned());
        assert_eq!(
            app_env_x11(3, &auth),
            [
                ("DISPLAY".to_owned(), s(":3")),
                (
                    "XAUTHORITY".to_owned(),
                    s("/run/user/1001/ruya-x11/io.github.divVerent.aaaaxy/Xauthority")
                ),
                ("SDL_VIDEODRIVER".to_owned(), s("x11")),
                ("XDG_SESSION_TYPE".to_owned(), s("x11")),
                ("WAYLAND_DISPLAY".to_owned(), None),
            ]
        );
        // The app's run on display :3: the display's environment, then what every `flatpak run`
        // gets (ADR-048 A15 amendment c), as app-run builds it.
        let server = XServer {
            display: 3,
            auth: auth.clone(),
            sat: 0,
            xwayland: Vec::new(),
            dir: dir(),
        };
        let run = crate::app_run::flatpak_command(APP, &[], &server.app_env()).expect("valid");
        assert_eq!(
            run.argv,
            [
                "flatpak",
                "run",
                "--system",
                "--device=input",
                "--instance-id-fd=3",
                APP
            ]
        );
        let mut env = app_env_x11(3, &auth);
        env.push((
            "FLATPAK_USER_DIR".to_owned(),
            s("/usr/share/ruyaos/flatpak/no-user"),
        ));
        env.push(("NOTIFY_SOCKET".to_owned(), None));
        assert_eq!(run.env, env);
        assert_eq!(socket_path(3), Path::new("/tmp/.X11-unix/X3"));
        assert_eq!(lock_path(3), Path::new("/tmp/.X3-lock"));
    }

    /// app-run in X11 mode with this runtime directory and Wayland socket.
    fn run_helper(
        os: &mut Fake,
        app_id: &str,
        runtime_dir: Option<&str>,
        wayland_display: Option<&str>,
        app_args: &[String],
    ) -> End {
        let env = Env {
            notify_socket: Some(SOCKET),
            runtime_dir,
            wayland_display,
            home: None,
        };
        app_run::run(os, DisplayMode::X11, app_id, app_args, &env)
    }

    fn helper(os: &mut Fake) -> End {
        run_helper(os, APP, Some(RUNTIME), Some(WAYLAND), &[])
    }

    #[test]
    fn the_helper_starts_a_private_server_runs_the_app_and_cleans_up() {
        let mut os = Fake::new();
        os.occupy(0); // another instance runs on :0
        os.app_end = Some(End::Code(7));
        assert_eq!(helper(&mut os), End::Code(7));
        // The lowest free display, with the cookie file.
        assert_eq!(
            os.events("spawn"),
            [format!(
                "spawn /usr/bin/xwayland-satellite :1 -nolisten local -auth {}",
                file_in(&dir(), "Xauthority").display()
            )]
        );
        assert_eq!(
            os.events("run"),
            [format!(
                "run flatpak run --system --device=input --instance-id-fd=3 {APP}"
            )]
        );
        assert!(os.log.contains(&format!("log {APP} runs on display :1")));
        // The display's environment, with the user directory set and no notify socket.
        let auth = file_in(&dir(), "Xauthority");
        assert_eq!(os.app_env[..5], app_env_x11(1, &auth)[..]);
        assert_eq!(
            os.app_env[5..],
            [
                (
                    "FLATPAK_USER_DIR".to_owned(),
                    Some(ruya_flatpak::NO_USER_DIR.to_owned())
                ),
                ("NOTIFY_SOCKET".to_owned(), None),
            ]
        );
        // The socket was made 0700 before the app started.
        assert_eq!(os.app_saw_socket_mode, Some(0o700));
        // Cleanup: the directory (cookie, xwls sockets), our socket and lock; not :0's.
        assert!(!os.exists(&dir()));
        assert!(!os.exists(&socket_path(1)) && !os.exists(&lock_path(1)));
        assert!(os.exists(&socket_path(0)) && os.exists(&lock_path(0)));
        assert_eq!(
            os.dirs.get(&dir().parent().expect("p").to_path_buf()),
            Some(&0o700)
        );
    }

    #[test]
    fn the_cookie_file_is_private_and_holds_the_record_of_the_display() {
        let mut os = Fake::new();
        assert_eq!(helper(&mut os), End::Code(0));
        // While the app ran: the 0700 directory and the 0600 cookie for :0.
        assert_eq!(os.dir_mode_at_run, Some(0o700));
        assert_eq!(
            os.auth_at_run,
            Some((xauth_record(0, &[0xab; COOKIE_LEN]), 0o600))
        );
        assert!(!os.exists(&file_in(&dir(), "Xauthority")));
    }

    #[test]
    fn a_display_taken_meanwhile_is_retried_with_the_next_one() {
        let mut os = Fake::new();
        os.stolen.insert(0);
        assert_eq!(helper(&mut os), End::Code(0));
        let spawns = os.events("spawn");
        assert_eq!(spawns.len(), 2, "{:?}", os.log);
        assert!(spawns[0].contains(" :0 ") && spawns[1].contains(" :1 "));
        assert!(os
            .log
            .contains(&"log display :0 was taken meanwhile, trying the next one".to_owned()));
        assert_eq!(os.app_env[0], ("DISPLAY".to_owned(), Some(":1".to_owned())));
        // The cookie was rewritten for :1 before the second satellite.
        assert_eq!(
            os.auth_at_run.as_ref().map(|a| a.0.clone()),
            Some(xauth_record(1, &[0xab; COOKIE_LEN]))
        );
        // The winner's :0 stays.
        assert!(os.exists(&socket_path(0)));
    }

    #[test]
    fn the_launch_fails_after_a_few_taken_displays() {
        let mut os = Fake::new();
        os.stolen.extend(0..DISPLAY_TRIES + 2);
        assert_eq!(helper(&mut os), End::Code(EXIT_LAUNCH_FAILED));
        assert_eq!(os.events("spawn").len(), DISPLAY_TRIES as usize);
        assert!(os.events("run").is_empty());
        assert!(os
            .log
            .contains(&format!("log {APP}: launch failed, no X server")));
        assert!(!os.exists(&dir()));
    }

    #[test]
    fn a_satellite_that_dies_or_hangs_fails_the_launch_without_retry() {
        for (broken, hang) in [(true, false), (false, true)] {
            let mut os = Fake::new();
            os.broken = broken;
            os.hang = hang;
            assert_eq!(helper(&mut os), End::Code(EXIT_LAUNCH_FAILED));
            assert_eq!(os.events("spawn").len(), 1, "{:?}", os.log);
            assert!(os.events("run").is_empty());
            assert!(!os.exists(&dir()));
            if hang {
                assert!(os
                    .log
                    .contains(&"log display :0 did not come up in time".to_owned()));
                assert!(os.procs.is_empty(), "the hanging satellite is stopped");
            }
        }
    }

    #[test]
    fn ready_needs_the_satellites_own_ready_and_the_socket() {
        // The socket without READY, READY from another pid, READY without the socket: none counts.
        for mode in ["mute", "spoof", "no_socket"] {
            let mut os = Fake::new();
            match mode {
                "mute" => os.mute = true,
                "spoof" => os.spoof = true,
                _ => os.no_socket = true,
            }
            assert_eq!(helper(&mut os), End::Code(EXIT_LAUNCH_FAILED), "{mode}");
            assert!(os.events("run").is_empty(), "{mode}");
            assert!(
                os.log
                    .contains(&"log display :0 did not come up in time".to_owned()),
                "{mode}"
            );
            assert!(os.procs.is_empty(), "{mode}: the satellite is stopped");
        }
        // READY from the satellite plus the socket: up, no lock file needed.
        let mut os = Fake::new();
        assert_eq!(helper(&mut os), End::Code(0));
        assert_eq!(os.events("run").len(), 1);
        assert_eq!(os.bound, [file_in(&dir(), "notify")]);
    }

    #[test]
    fn a_satellite_that_ends_before_ready_fails_the_launch() {
        let mut os = Fake::new();
        os.broken = true;
        assert_eq!(helper(&mut os), End::Code(EXIT_LAUNCH_FAILED));
        assert!(os.events("run").is_empty());
    }

    #[test]
    fn a_bridge_that_ends_while_the_app_runs_is_logged_once() {
        let line = |os: &Fake| os.events("log the X11 bridge stopped");
        // The satellite exits mid-run; the app ends with an error of its own.
        let mut os = Fake::new();
        os.sat_dies_in_run = Some(End::Code(3));
        os.app_end = Some(End::Code(1));
        assert_eq!(helper(&mut os), End::Code(1));
        assert_eq!(
            line(&os),
            ["log the X11 bridge stopped: xwayland-satellite exited with status 3"]
        );
        // Killed by a signal.
        let mut os = Fake::new();
        os.sat_dies_in_run = Some(End::Signal(9));
        os.app_end = Some(End::Code(1));
        helper(&mut os);
        assert_eq!(
            line(&os),
            ["log the X11 bridge stopped: xwayland-satellite was killed by signal 9"]
        );
        // Xwayland exits, the satellite lives on; an app that ends 0 anyway is not a clean end.
        let mut os = Fake::new();
        os.xwl_dies_in_run = true;
        assert_eq!(helper(&mut os), End::Code(1));
        assert_eq!(line(&os), ["log the X11 bridge stopped: Xwayland ended"]);
        assert!(!os.exists(&dir()), "the cleanup still runs");
    }

    #[test]
    fn a_normal_app_end_logs_no_bridge_line() {
        for app_end in [End::Code(0), End::Code(7), End::Signal(15)] {
            let mut os = Fake::new();
            os.app_end = Some(app_end);
            assert_eq!(helper(&mut os), app_end);
            assert!(os.events("log the X11 bridge").is_empty(), "{:?}", os.log);
        }
    }

    #[test]
    fn the_satellite_is_recorded_while_the_app_runs() {
        let mut os = Fake::new();
        assert_eq!(helper(&mut os), End::Code(0));
        assert_eq!(os.events("spawn").len(), 1);
        // The first pid the fake hands out is 101.
        assert_eq!(os.sat_at_run, Some(b"101\n".to_vec()));
    }

    #[test]
    fn cleanup_removes_only_our_own_stale_socket() {
        let d = dir();
        let leftover = |os: &mut Fake, sat: &[u8]| {
            os.make_private_dir(&d).expect("dir");
            os.write_private(&file_in(&d, "display"), b"4\n")
                .expect("w");
            os.write_private(&file_in(&d, "satellite"), sat).expect("w");
            os.files.insert(socket_path(4), (Vec::new(), 0o700));
        };
        // A dead satellite of ours, a socket and no lock at all: the socket goes.
        let mut os = Fake::new();
        leftover(&mut os, b"555\n");
        cleanup(&mut os, &d);
        assert!(!os.exists(&socket_path(4)) && !os.exists(&d));
        // The socket belongs to another user: it stays, our directory goes.
        let mut os = Fake::new();
        leftover(&mut os, b"555\n");
        os.foreign.insert(socket_path(4));
        cleanup(&mut os, &d);
        assert!(os.exists(&socket_path(4)) && !os.exists(&d));
        // The satellite is alive: nothing of :4 is touched.
        let mut os = Fake::new();
        leftover(&mut os, b"555\n");
        os.procs.insert(555, 1);
        cleanup(&mut os, &d);
        assert!(os.exists(&socket_path(4)) && !os.exists(&d));
        // Another display's socket is never touched.
        let mut os = Fake::new();
        leftover(&mut os, b"555\n");
        os.occupy(5);
        cleanup(&mut os, &d);
        assert!(os.exists(&socket_path(5)) && os.exists(&lock_path(5)));
    }

    #[test]
    fn a_socket_without_a_lock_is_a_taken_display() {
        let mut os = Fake::new();
        os.files.insert(socket_path(0), (Vec::new(), 0o777));
        os.files.insert(socket_path(1), (Vec::new(), 0o777));
        assert_eq!(free_display(&os, 0), Some(2));
        assert_eq!(helper(&mut os), End::Code(0));
        assert!(os.events("spawn")[0].contains(" :2 "));
        assert!(os.exists(&socket_path(0)) && os.exists(&socket_path(1)));
    }

    #[test]
    fn the_helper_refuses_a_broken_environment() {
        let mut os = Fake::new();
        assert_eq!(
            run_helper(&mut os, "../x", Some(RUNTIME), Some(WAYLAND), &[]),
            End::Code(EXIT_LAUNCH_FAILED)
        );
        assert_eq!(
            run_helper(
                &mut os,
                APP,
                Some(RUNTIME),
                Some(WAYLAND),
                &["a;b".to_owned()]
            ),
            End::Code(EXIT_LAUNCH_FAILED)
        );
        assert_eq!(
            run_helper(&mut os, APP, None, Some(WAYLAND), &[]),
            End::Code(EXIT_LAUNCH_FAILED)
        );
        assert_eq!(
            run_helper(&mut os, APP, Some("run/user"), Some(WAYLAND), &[]),
            End::Code(EXIT_LAUNCH_FAILED)
        );
        assert_eq!(
            run_helper(&mut os, APP, Some(RUNTIME), None, &[]),
            End::Code(EXIT_LAUNCH_FAILED)
        );
        os.dirs.remove(Path::new(X11_SOCKET_DIR));
        assert_eq!(helper(&mut os), End::Code(EXIT_LAUNCH_FAILED));
        assert!(os
            .log
            .contains(&"log /tmp/.X11-unix does not exist".to_owned()));
        assert!(os.events("spawn").is_empty());
    }

    #[test]
    fn a_signal_that_ended_the_app_is_handed_on_after_the_cleanup() {
        let mut os = Fake::new();
        os.app_end = Some(End::Signal(11));
        assert_eq!(helper(&mut os), End::Signal(11));
        assert!(!os.exists(&dir()));
        assert!(os.procs.is_empty());
    }

    #[test]
    fn the_cleanup_after_the_end_removes_what_a_killed_run_left() {
        // A Stop killed the unit: the files of :2 are left (Xwayland died by SIGKILL).
        let mut os = Fake::new();
        let d = dir();
        os.make_private_dir(&d).expect("dir");
        os.write_private(&file_in(&d, "display"), b"2\n")
            .expect("w");
        os.write_private(&file_in(&d, "Xauthority"), b"x")
            .expect("w");
        os.files.insert(file_in(&d, "xwls-2"), (Vec::new(), 0o755));
        os.files
            .insert(lock_path(2), (b"      4242\n".to_vec(), 0o444));
        os.files.insert(socket_path(2), (Vec::new(), 0o700));
        os.occupy(3);
        run_cleanup(&mut os, APP, Some(RUNTIME));
        assert!(!os.exists(&d));
        assert!(!os.exists(&socket_path(2)) && !os.exists(&lock_path(2)));
        assert!(os.exists(&socket_path(3)));

        // The display was taken by a live server since: its files stay, the directory goes.
        let mut os = Fake::new();
        os.make_private_dir(&d).expect("dir");
        os.write_private(&file_in(&d, "display"), b"3\n")
            .expect("w");
        os.occupy(3);
        run_cleanup(&mut os, APP, Some(RUNTIME));
        assert!(!os.exists(&d));
        assert!(os.exists(&socket_path(3)) && os.exists(&lock_path(3)));

        // Nothing to do, or a bad id: nothing happens.
        let mut os = Fake::new();
        run_cleanup(&mut os, APP, Some(RUNTIME));
        run_cleanup(&mut os, "../..", Some(RUNTIME));
        run_cleanup(&mut os, APP, None);
        assert!(os.log.is_empty());
    }

    #[test]
    fn the_cleanup_leaves_a_run_that_lives_alone() {
        // RUY-2311: the cleanup is a unit of its own, so it can come while a run of the same app
        // lives (a slow manager, a relaunch): also before that run has recorded its satellite.
        let lock = lock_file(Path::new(RUNTIME), APP);
        let mut os = Fake::new();
        let d = dir();
        os.make_private_dir(&d).expect("dir");
        os.write_private(&file_in(&d, "display"), b"2\n")
            .expect("w");
        os.files.insert(socket_path(2), (Vec::new(), 0o700));
        os.locked.insert(lock.clone(), u32::MAX);
        run_cleanup(&mut os, APP, Some(RUNTIME));
        assert!(os.exists(&d) && os.exists(&socket_path(2)));
        assert!(os.events("rm").is_empty());
        // That run has ended: the next cleanup takes both.
        os.locked.clear();
        run_cleanup(&mut os, APP, Some(RUNTIME));
        assert!(!os.exists(&d) && !os.exists(&socket_path(2)));
        assert!(os.exists(&lock), "the lock it holds is not removed");
    }

    #[test]
    fn a_run_holds_its_lock_before_it_makes_anything() {
        // A cleanup of the run before is still at it: the new run waits, then starts.
        let lock = lock_file(Path::new(RUNTIME), APP);
        let mut os = Fake::new();
        os.locked.insert(lock.clone(), 3);
        assert_eq!(helper(&mut os), End::Code(0));
        assert_eq!(os.took, std::slice::from_ref(&lock));
        // The end of the run removed its directory, not the lock: a new file under that name would
        // be free while this one is still held.
        assert!(!os.exists(&dir()) && os.exists(&lock));
        // Only our own folders were made or changed, never the runtime directory itself.
        let ours = Path::new(RUNTIME);
        assert!(!os.exists(ours));
        assert_eq!(os.dirs.get(&ours.join("ruya-x11-locks")), Some(&0o700));
        // It never gets it: no server, no app, and nothing of the other's is touched.
        let mut os = Fake::new();
        os.make_private_dir(&dir()).expect("dir");
        os.locked.insert(lock.clone(), u32::MAX);
        assert_eq!(helper(&mut os), End::Code(EXIT_LAUNCH_FAILED));
        assert!(os.exists(&dir()));
        assert!(os.events("spawn").is_empty() && os.events("run").is_empty());
        assert_eq!(
            os.events("log"),
            [format!("log {} is held by another run", lock.display())]
        );
    }

    #[test]
    fn a_directory_left_by_an_earlier_run_is_cleaned_first() {
        let mut os = Fake::new();
        let d = dir();
        os.make_private_dir(&d).expect("dir");
        os.write_private(&file_in(&d, "display"), b"0\n")
            .expect("w");
        os.files.insert(socket_path(0), (Vec::new(), 0o700));
        assert_eq!(helper(&mut os), End::Code(0));
        // The stale :0 was removed, so the new server got :0 again.
        assert!(os.events("spawn")[0].contains(" :0 "));
    }

    #[test]
    fn the_free_display_is_the_lowest_without_socket_or_lock() {
        let mut os = Fake::new();
        assert_eq!(free_display(&os, 0), Some(0));
        os.occupy(0);
        os.files.insert(lock_path(1), (b"1\n".to_vec(), 0o444));
        os.files.insert(socket_path(2), (Vec::new(), 0o777));
        assert_eq!(free_display(&os, 0), Some(3));
        assert_eq!(free_display(&os, 5), Some(5));
        assert_eq!(free_display(&os, DISPLAY_LIMIT), None);
    }
}
