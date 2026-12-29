//! The fake OS of the `app-run` tests (`x11::X11Os`): files with their modes, an X server per
//! satellite that comes up (or does not), and the app's run with its instance id. One fake for both
//! display modes (`x11` and `app_run` tests).

use std::collections::{BTreeMap, BTreeSet};
use std::io;
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

use ruya_fs::FileId;

use crate::x11::{
    file_in, instance_dir, lock_path, satellite_env, socket_path, End, X11Os, X11_SOCKET_DIR,
};

pub(crate) const APP: &str = "io.github.divVerent.aaaaxy";
/// A `.play` app (ADR-060: its launcher's status file is read after a failed run).
pub(crate) const PLAY: &str = "play.com.example.hop";
/// The profile's home (`HOME`).
pub(crate) const HOME: &str = "/var/home/ruya-p1";
/// The status file with inode `inode`, last written `at` seconds from an arbitrary moment.
pub(crate) fn file_id(at: i64, inode: u64) -> FileId {
    let base = UNIX_EPOCH + Duration::from_secs(1_766_300_000);
    let away = Duration::from_secs(at.unsigned_abs());
    FileId {
        modified: if at < 0 { base - away } else { base + away },
        inode,
    }
}
/// A read of a `.play` app's status file: its bytes and which file it is, or the error's kind
/// (`None`: there is no file, `NotFound`).
pub(crate) type PlayState = Option<Result<(Vec<u8>, FileId), io::ErrorKind>>;
pub(crate) const RUNTIME: &str = "/run/user/1001";
pub(crate) const WAYLAND: &str = "/run/ruya-wayland/ruya-p1";
/// The unit's `NOTIFY_SOCKET` (the user manager's).
pub(crate) const SOCKET: &str = "/run/user/1001/systemd/notify";

/// The instance directory of `APP`.
pub(crate) fn dir() -> PathBuf {
    instance_dir(Path::new(RUNTIME), APP)
}

/// A fake OS: files with their modes, an X server per satellite that comes up (or does not).
#[derive(Default)]
pub(crate) struct Fake {
    pub(crate) files: BTreeMap<PathBuf, (Vec<u8>, u32)>,
    pub(crate) dirs: BTreeMap<PathBuf, u32>,
    pub(crate) procs: BTreeMap<u32, u32>, // live pid -> parent
    pub(crate) next_pid: u32,
    /// Displays a racing launch takes between our choice and our satellite's start.
    pub(crate) stolen: BTreeSet<u32>,
    /// Satellites that die without serving.
    pub(crate) broken: bool,
    /// A satellite that ends after so many more polls.
    pub(crate) dying: Option<(u32, u32)>,
    /// Satellites that never come up.
    pub(crate) hang: bool,
    /// Satellites that serve the socket but never say READY=1.
    pub(crate) mute: bool,
    /// Satellites whose READY=1 comes from another pid.
    pub(crate) spoof: bool,
    /// Satellites that say READY=1 but never make the socket.
    pub(crate) no_socket: bool,
    /// READY=1 messages waiting on the notify socket (sender pids).
    pub(crate) notes: Vec<u32>,
    /// Paths of the notify socket binds.
    pub(crate) bound: Vec<PathBuf>,
    /// Locks another process holds, each for so many more tries.
    pub(crate) locked: BTreeMap<PathBuf, u32>,
    /// The locks taken here, in order.
    pub(crate) took: Vec<PathBuf>,
    /// Files owned by another user.
    pub(crate) foreign: BTreeSet<PathBuf>,
    /// How the app ends.
    pub(crate) app_end: Option<End>,
    /// While the app runs the satellite ends this way (its Xwayland with it).
    pub(crate) sat_dies_in_run: Option<End>,
    /// While the app runs the satellite's Xwayland ends, the satellite lives.
    pub(crate) xwl_dies_in_run: bool,
    /// How the satellite ended, once it has.
    pub(crate) sat_end: Option<End>,
    /// What happened, in order.
    pub(crate) log: Vec<String>,
    pub(crate) app_env: Vec<(String, Option<String>)>,
    pub(crate) app_saw_socket_mode: Option<u32>,
    pub(crate) auth_at_run: Option<(Vec<u8>, u32)>,
    pub(crate) dir_mode_at_run: Option<u32>,
    pub(crate) sat_at_run: Option<Vec<u8>>,
    /// What the app's run writes on its instance-id descriptor before it runs on; `None`: it
    /// ends, or closes it, without writing.
    pub(crate) id_write: Option<Vec<u8>>,
    /// The read of the instance-id pipe fails.
    pub(crate) id_read_fails: bool,
    /// The datagram to the service manager cannot be sent.
    pub(crate) notify_fails: bool,
    /// The datagrams sent to the service manager: (socket, message).
    pub(crate) sent: Vec<(String, String)>,
    /// The pid of the app's run, once it started.
    pub(crate) app_pid: Option<u32>,
    /// What a read of a `.play` app's status file gives before its run ends.
    pub(crate) play_state_before: PlayState,
    /// And after it.
    pub(crate) play_state: PlayState,
    /// The wait for the app's run is over.
    pub(crate) app_ended: bool,
    /// The manager does not close the barrier pipe in time.
    pub(crate) barrier_times_out: bool,
    /// The barrier cannot be sent.
    pub(crate) barrier_fails: bool,
    /// The SIGTERM comes to app-run while it waits for the run (which dies of its own).
    pub(crate) stop_in_run: bool,
    /// app-run notes a SIGTERM (`hold_stop`) instead of ending on it.
    pub(crate) holds_stop: bool,
    /// The time since the first stop noted; `sleep` moves it.
    pub(crate) stop_age: Option<Duration>,
    /// The app in its scope ends this long after that stop; `None`: with the run.
    pub(crate) app_lives_for: Option<Duration>,
    /// `stop_age` when the satellite was stopped.
    pub(crate) age_at_server_stop: Option<Duration>,
    /// The app app-run runs (its X server's instance directory is named by it).
    pub(crate) app: &'static str,
}

impl Fake {
    pub(crate) fn new() -> Self {
        let mut f = Fake {
            next_pid: 100,
            app_end: Some(End::Code(0)),
            id_write: Some(b"2468".to_vec()),
            app: APP,
            ..Fake::default()
        };
        f.dirs.insert(PathBuf::from(X11_SOCKET_DIR), 0o1777);
        f
    }
    /// Another server already holds `n`.
    pub(crate) fn occupy(&mut self, n: u32) {
        self.next_pid += 1;
        let pid = self.next_pid;
        self.procs.insert(pid, 1);
        self.files
            .insert(lock_path(n), (format!("{pid:>10}\n").into_bytes(), 0o444));
        self.files.insert(socket_path(n), (Vec::new(), 0o777));
    }
    /// The instance directory of the app this fake runs.
    pub(crate) fn app_dir(&self) -> PathBuf {
        instance_dir(Path::new(RUNTIME), self.app)
    }
    pub(crate) fn events(&self, prefix: &str) -> Vec<String> {
        self.log
            .iter()
            .filter(|l| l.starts_with(prefix))
            .cloned()
            .collect()
    }
}

impl X11Os for Fake {
    fn exists(&self, path: &Path) -> bool {
        self.files.contains_key(path) || self.dirs.contains_key(path)
    }
    fn read(&self, path: &Path) -> Option<String> {
        self.files
            .get(path)
            .map(|(b, _)| String::from_utf8_lossy(b).into_owned())
    }
    fn make_private_dir(&mut self, path: &Path) -> io::Result<()> {
        self.dirs.insert(path.to_path_buf(), 0o700);
        Ok(())
    }
    fn write_private(&mut self, path: &Path, bytes: &[u8]) -> io::Result<()> {
        self.files
            .insert(path.to_path_buf(), (bytes.to_vec(), 0o600));
        Ok(())
    }
    fn set_private(&mut self, path: &Path) -> io::Result<()> {
        let file = self
            .files
            .get_mut(path)
            .ok_or_else(|| io::Error::from(io::ErrorKind::NotFound))?;
        file.1 = 0o700;
        Ok(())
    }
    fn lock(&mut self, path: &Path) -> io::Result<bool> {
        if let Some(tries) = self.locked.get_mut(path).filter(|n| **n > 0) {
            *tries -= 1;
            return Ok(false);
        }
        self.took.push(path.to_path_buf());
        self.files.insert(path.to_path_buf(), (Vec::new(), 0o600));
        Ok(true)
    }
    fn remove_file(&mut self, path: &Path) {
        if self.files.remove(path).is_some() {
            self.log.push(format!("rm {}", path.display()));
        }
    }
    fn remove_dir_all(&mut self, path: &Path) {
        self.files.retain(|p, _| !p.starts_with(path));
        self.dirs.retain(|p, _| !p.starts_with(path));
        self.log.push(format!("rmdir {}", path.display()));
    }
    fn random(&mut self, buf: &mut [u8]) -> io::Result<()> {
        buf.fill(0xab);
        Ok(())
    }
    fn spawn(&mut self, argv: &[String], env: &[(String, Option<String>)]) -> io::Result<u32> {
        self.log.push(format!("spawn {}", argv.join(" ")));
        assert_eq!(env, satellite_env(&self.app_dir()));
        self.next_pid += 1;
        let sat = self.next_pid;
        let n: u32 = argv[1][1..].parse().expect("display");
        if self.stolen.remove(&n) {
            // The racing launch wins: its server holds n, ours fails on the lock, and our
            // satellite lives on a few polls before it ends (its Xwayland exited early).
            self.occupy(n);
            self.procs.insert(sat, 1);
            self.dying = Some((sat, 3));
            return Ok(sat);
        }
        self.procs.insert(sat, 1);
        if self.broken || self.hang {
            return Ok(sat);
        }
        self.next_pid += 1;
        let xwl = self.next_pid;
        self.procs.insert(xwl, sat);
        // The satellite writes no lock file; it makes the socket itself and says READY=1.
        if !self.no_socket {
            self.files.insert(socket_path(n), (Vec::new(), 0o777));
        }
        if self.spoof {
            self.notes.push(9999);
        } else if !self.mute {
            self.notes.push(sat);
        }
        // The xwls sockets of the satellite land in its runtime directory.
        self.files.insert(
            file_in(&self.app_dir(), &format!("xwls-{n}")),
            (Vec::new(), 0o755),
        );
        Ok(sat)
    }
    fn child_end(&mut self, pid: u32) -> Option<End> {
        if let Some((sat, polls)) = self.dying {
            if sat == pid {
                if polls == 0 {
                    self.procs.remove(&pid);
                    self.dying = None;
                } else {
                    self.dying = Some((sat, polls - 1));
                }
            }
        }
        if self.broken {
            self.procs.remove(&pid);
        }
        if self.procs.contains_key(&pid) {
            None
        } else {
            Some(self.sat_end.unwrap_or(End::Code(0)))
        }
    }
    fn stop_child(&mut self, pid: u32, _grace: Duration) {
        if self.procs.remove(&pid).is_some() {
            self.age_at_server_stop = self.stop_age;
            self.log.push(format!("stop {pid}"));
        }
        // Xwayland ends with its satellite (EOF on its Wayland connection), without removing
        // its socket and lock when it is killed.
        let orphans: Vec<u32> = self
            .procs
            .iter()
            .filter(|(_, &p)| p == pid)
            .map(|(&c, _)| c)
            .collect();
        for c in orphans {
            self.procs.remove(&c);
        }
    }
    fn spawn_app(&mut self, argv: &[String], env: &[(String, Option<String>)]) -> io::Result<u32> {
        self.log.push(format!("run {}", argv.join(" ")));
        self.app_env = env.to_vec();
        let display = env
            .iter()
            .find(|(k, _)| k == "DISPLAY")
            .and_then(|(_, v)| v.as_ref())
            .and_then(|v| v[1..].parse::<u32>().ok());
        if let Some(display) = display {
            self.app_saw_socket_mode = self.files.get(&socket_path(display)).map(|f| f.1);
        }
        self.auth_at_run = self
            .files
            .get(&file_in(&self.app_dir(), "Xauthority"))
            .cloned();
        self.dir_mode_at_run = self.dirs.get(&self.app_dir()).copied();
        self.sat_at_run = self
            .files
            .get(&file_in(&self.app_dir(), "satellite"))
            .map(|f| f.0.clone());
        if self.app_end.is_none() {
            return Err(io::Error::from(io::ErrorKind::NotFound));
        }
        self.next_pid += 1;
        let pid = self.next_pid;
        // The run is app-run's own child (parent 0 here), never taken for the satellite (1).
        self.procs.insert(pid, 0);
        self.app_pid = Some(pid);
        Ok(pid)
    }
    fn read_instance_id(&mut self, max: usize) -> io::Result<Vec<u8>> {
        self.log.push("read id".to_owned());
        if self.id_read_fails {
            return Err(io::Error::from(io::ErrorKind::BrokenPipe));
        }
        let mut bytes = self.id_write.clone().unwrap_or_default();
        bytes.truncate(max);
        Ok(bytes)
    }
    fn wait_child(&mut self, pid: u32) -> io::Result<End> {
        self.log.push(format!("wait {pid}"));
        if let Some(end) = self.sat_dies_in_run {
            let sat = *self
                .procs
                .iter()
                .find(|(_, &p)| p == 1)
                .expect("satellite")
                .0;
            self.procs.retain(|&c, &mut p| c != sat && p != sat);
            self.sat_end = Some(end);
        }
        if self.xwl_dies_in_run {
            self.procs.retain(|_, &mut p| p == 1 || p == 0);
        }
        self.procs.remove(&pid);
        self.app_ended = true;
        if self.stop_in_run {
            assert!(self.holds_stop, "the SIGTERM ends app-run");
            self.note_stop();
        }
        self.app_end
            .ok_or_else(|| io::Error::from(io::ErrorKind::NotFound))
    }
    fn hold_stop(&mut self) {
        self.log.push("hold stop".to_owned());
        self.holds_stop = true;
    }
    fn note_stop(&mut self) {
        self.stop_age.get_or_insert(Duration::ZERO);
    }
    fn stop_age(&self) -> Option<Duration> {
        self.stop_age
    }
    fn app_lives(&self, app_id: &str) -> bool {
        assert_eq!(app_id, self.app);
        self.app_lives_for > self.stop_age
    }
    fn notify_manager(&mut self, socket: &str, message: &str) -> io::Result<()> {
        self.log.push(format!("notify {socket}"));
        if self.notify_fails {
            return Err(io::Error::from(io::ErrorKind::ConnectionRefused));
        }
        self.sent.push((socket.to_owned(), message.to_owned()));
        Ok(())
    }
    fn notify_barrier(&mut self, socket: &str, max: Duration) -> io::Result<bool> {
        self.log
            .push(format!("barrier {socket} {} ms", max.as_millis()));
        if self.barrier_fails {
            return Err(io::Error::from(io::ErrorKind::ConnectionRefused));
        }
        Ok(!self.barrier_times_out)
    }
    fn read_play_state(&self, home: &Path, rel: &str) -> io::Result<(Vec<u8>, FileId)> {
        assert_eq!(home, Path::new(HOME), "the profile's home");
        assert_eq!(
            Some(rel.to_owned()),
            ruya_play_format::state::file_in_home(PLAY),
            "the .play app's status file"
        );
        let state = if self.app_ended {
            &self.play_state
        } else {
            &self.play_state_before
        };
        match state.clone() {
            None => Err(io::Error::from(io::ErrorKind::NotFound)),
            Some(Ok(read)) => Ok(read),
            Some(Err(kind)) => Err(io::Error::from(kind)),
        }
    }
    fn alive(&self, pid: u32) -> bool {
        self.procs.contains_key(&pid)
    }
    fn notify_bind(&mut self, path: &Path) -> io::Result<()> {
        self.bound.push(path.to_path_buf());
        self.notes.clear();
        Ok(())
    }
    fn notify_ready(&mut self, sender: u32) -> bool {
        let got = self.notes.contains(&sender);
        self.notes.clear();
        got
    }
    fn children_of(&self, pid: u32) -> Vec<u32> {
        self.procs
            .iter()
            .filter(|(_, &p)| p == pid)
            .map(|(&c, _)| c)
            .collect()
    }
    fn is_own(&self, path: &Path) -> bool {
        !self.foreign.contains(path)
    }
    fn parent_of(&self, pid: u32) -> Option<u32> {
        self.procs.get(&pid).copied()
    }
    fn signal(&mut self, pid: u32, hard: bool) {
        self.log.push(format!("signal {pid} {hard}"));
        self.procs.remove(&pid);
    }
    fn sleep(&mut self, d: Duration) {
        if let Some(age) = &mut self.stop_age {
            *age += d;
        }
    }
    fn log(&mut self, line: &str) {
        self.log.push(format!("log {line}"));
    }
}
