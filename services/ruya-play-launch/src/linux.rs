//! The real [`LaunchOs`] (Linux): file calls through ruya-fs, which walks every path below its
//! trusted base with one folder handle per step and never follows a link (RUY-911), and child
//! processes in their own process group, so a setup step that runs out of time is killed with
//! everything it started.

use crate::door::{
    DoorClient, DoorError, DoorEvent, HeldRom, RecordMember, BUS_NAME, INTERFACE, OBJECT_PATH,
    SCOPE_HASH, SCOPE_HELD,
};
use crate::os::{Command, Exit, Kind, LaunchOs, MAX_COPY_DEPTH};
use crate::supervise;
use crate::windows::Server;
use ruya_fs::Dir;
use std::collections::HashMap;
use std::future::Future;
use std::io::{self, Read};
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::net::UnixStream;
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::thread;
use std::time::{Duration, Instant};
use zbus::OwnedVariant;

/// How often a running setup step is checked.
const POLL: Duration = Duration::from_millis(100);

/// The sandbox's file system and processes.
#[derive(Debug, Default)]
pub struct LinuxOs;

/// The parts of `rel`; `.` and `..` are refused.
fn parts(rel: &str) -> io::Result<Vec<&str>> {
    let p: Vec<&str> = rel.split('/').filter(|c| !c.is_empty()).collect();
    if p.iter().any(|c| *c == "." || *c == "..") {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("{rel} is not a plain path"),
        ));
    }
    Ok(p)
}

/// `rel` as a path for ruya-fs ([`parts`]: `.` and `..` refused, empty parts dropped).
fn rel_path(rel: &str) -> io::Result<PathBuf> {
    Ok(parts(rel)?.into_iter().collect())
}

/// The trusted folder `base` (the data folder, `/app`); everything below it is walked by ruya-fs,
/// one folder handle per step, so no link below it is followed (RUY-911).
fn base_dir(base: &str) -> io::Result<Dir> {
    Dir::open(Path::new(base))
}

fn missing(e: &io::Error) -> bool {
    e.kind() == io::ErrorKind::NotFound
}

impl LaunchOs for LinuxOs {
    fn kind(&self, base: &str, rel: &str) -> io::Result<Option<Kind>> {
        match base_dir(base).and_then(|d| d.kind(&rel_path(rel)?)) {
            Err(e) if missing(&e) => Ok(None),
            other => other,
        }
    }

    fn list(&self, base: &str, rel: &str) -> io::Result<Vec<(String, Kind)>> {
        let entries = base_dir(base)?.entries(&rel_path(rel)?)?;
        Ok(entries
            .into_iter()
            .filter_map(|(name, kind)| Some((name.into_string().ok()?, kind)))
            .collect())
    }

    fn open(&self, base: &str, rel: &str) -> io::Result<Box<dyn Read + '_>> {
        Ok(Box::new(base_dir(base)?.open_file(&rel_path(rel)?)?))
    }

    fn make_dirs(&mut self, base: &str, rel: &str) -> io::Result<()> {
        base_dir(base)?.make_dirs(&rel_path(rel)?).map(drop)
    }

    fn copy(
        &mut self,
        src_base: &str,
        src_rel: &str,
        dst_base: &str,
        dst_rel: &str,
    ) -> io::Result<bool> {
        let src = match base_dir(src_base) {
            Err(e) if missing(&e) => return Ok(false),
            r => r?,
        };
        src.copy(
            &rel_path(src_rel)?,
            &base_dir(dst_base)?,
            &rel_path(dst_rel)?,
            MAX_COPY_DEPTH,
        )
    }

    fn remove(&mut self, base: &str, rel: &str) -> io::Result<()> {
        match base_dir(base) {
            Err(e) if missing(&e) => Ok(()),
            r => r?.remove(&rel_path(rel)?, MAX_COPY_DEPTH),
        }
    }

    fn rename(
        &mut self,
        src_base: &str,
        src_rel: &str,
        dst_base: &str,
        dst_rel: &str,
    ) -> io::Result<()> {
        base_dir(src_base)?.rename(
            &rel_path(src_rel)?,
            &base_dir(dst_base)?,
            &rel_path(dst_rel)?,
        )
    }

    fn set_mode(&mut self, base: &str, rel: &str, mode: u32) -> io::Result<()> {
        base_dir(base)?.set_mode(&rel_path(rel)?, mode)
    }

    fn read_link(&self, base: &str, rel: &str) -> io::Result<String> {
        let target = base_dir(base)?.read_link(&rel_path(rel)?)?;
        target.into_os_string().into_string().map_err(|_| {
            io::Error::new(
                io::ErrorKind::InvalidData,
                format!("the link {rel} names a path that is not UTF-8"),
            )
        })
    }

    fn symlink(&mut self, target: &str, base: &str, rel: &str) -> io::Result<()> {
        base_dir(base)?.symlink(Path::new(target), &rel_path(rel)?, MAX_COPY_DEPTH)
    }

    fn write_atomic(&mut self, base: &str, rel: &str, bytes: &[u8]) -> io::Result<()> {
        base_dir(base)?.write(&rel_path(rel)?, bytes)
    }

    fn sync(&mut self, base: &str) -> io::Result<()> {
        base_dir(base)?.sync_file_system()
    }

    fn sync_files(&mut self, base: &str, rel: &str, names: &[&str]) -> io::Result<usize> {
        let dir = match base_dir(base).and_then(|d| d.walk(&rel_path(rel)?)) {
            Err(e) if missing(&e) => return Ok(0),
            r => r?,
        };
        let (mut flushed, mut failed) = (0, None);
        for name in names {
            match dir.open_file(Path::new(name)).and_then(|f| f.sync_all()) {
                Ok(()) => flushed += 1,
                Err(e) if missing(&e) => {}
                Err(e) => failed = failed.or(Some(e)),
            }
        }
        if flushed > 0 {
            dir.sync()?;
        }
        failed.map_or(Ok(flushed), Err)
    }

    fn run(&mut self, cmds: &[Command], timeout: Duration) -> io::Result<(Exit, Duration)> {
        let start = Instant::now();
        let mut groups: Vec<libc::pid_t> = Vec::new();
        let mut last = Exit::Code(0);
        for cmd in cmds {
            let mut child = program(cmd)?
                .stdin(Stdio::null())
                .process_group(0)
                .spawn()?;
            groups.extend(libc::pid_t::try_from(child.id()).ok());
            last = loop {
                if let Some(status) = child.try_wait()? {
                    break match (status.code(), status.signal()) {
                        (Some(c), _) => Exit::Code(c),
                        (None, Some(s)) => Exit::Signal(s),
                        (None, None) => Exit::Code(-1),
                    };
                }
                if start.elapsed() >= timeout {
                    // Each command leads its own group: the kill reaches what any of them
                    // started (the step's programs while a later wait runs, too).
                    for pgid in &groups {
                        // SAFETY: kill(2) takes plain integers; a negative pid names the group.
                        unsafe { libc::kill(-pgid, libc::SIGKILL) };
                    }
                    let _ = child.wait();
                    return Ok((Exit::TimedOut, start.elapsed()));
                }
                thread::sleep(POLL);
            };
            if last != Exit::Code(0) {
                break;
            }
        }
        Ok((last, start.elapsed()))
    }

    fn run_to_server_end(
        &mut self,
        cmds: &[Command],
        server: &Server,
        timeout: Duration,
    ) -> io::Result<(Exit, Duration)> {
        let start = Instant::now();
        // Before the first program: the server leaves its parent, and only then stays below us.
        supervise::become_reaper()?;
        let ended = self.run(cmds, timeout).and_then(|(exit, _)| {
            let over = exit != Exit::Code(0) || supervise::server_gone(server, start + timeout)?;
            Ok(if over { exit } else { Exit::TimedOut })
        });
        if !matches!(ended, Ok(Exit::Code(0))) {
            supervise::end_children();
        }
        ended.map(|exit| (exit, start.elapsed()))
    }

    fn inherit(&mut self, fds: &[i32]) -> io::Result<()> {
        for &fd in fds {
            // SAFETY: fcntl(2) with F_GETFD and F_SETFD takes and returns plain integers; an fd
            // that is not open is EBADF, which is returned.
            let flags = unsafe { libc::fcntl(fd, libc::F_GETFD) };
            if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFD, flags & !libc::FD_CLOEXEC) } < 0
            {
                return Err(io::Error::last_os_error());
            }
        }
        Ok(())
    }

    fn log(&self, line: &str) {
        eprintln!("ruya-play-launch: {line}");
    }
}

/// `cmd` ready to start: its argv (no shell), exactly its environment, its working folder.
pub(crate) fn program(cmd: &Command) -> io::Result<std::process::Command> {
    let Some((program, args)) = cmd.argv.split_first() else {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, "empty command"));
    };
    let mut program = std::process::Command::new(program);
    program
        .args(args)
        .env_clear()
        .envs(&cmd.env)
        .current_dir(&cmd.cwd);
    Ok(program)
}

/// Replace this process with `cmd`. Returns only when that fails.
pub fn exec(cmd: &Command) -> io::Error {
    match program(cmd) {
        Ok(mut program) => program.exec(),
        Err(e) => e,
    }
}

// ---- the ROM door (ADR-039 amendment 2) ----

/// The socket of the system bus at `address` (a D-Bus address, `zbus::Address`'s one reading):
/// a local socket only, a path or an abstract name, opened close-on-exec (std's), so the bus is
/// never a game's. Any other transport is refused: a TCP address would resolve a host name (NSS,
/// which this static program cannot load), and `unixexec:` or `ibus` would start a program.
///
/// The same rule holds for what is done with the stream: a client connection authenticates by
/// `geteuid` alone (zbus 6 does no user or group lookup, so no NSS).
pub fn connect_bus(address: &str) -> io::Result<UnixStream> {
    use zbus::address::transport::{Transport, UnixSocket};
    let address: zbus::Address = address
        .parse()
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidInput, format!("{e}")))?;
    let refused = |what: &str| {
        io::Error::new(
            io::ErrorKind::Unsupported,
            format!("the system bus address is {what}, not a local socket"),
        )
    };
    match address.transport() {
        Transport::Unix(unix) => match unix.path() {
            UnixSocket::File(path) => UnixStream::connect(path),
            UnixSocket::Abstract(name) => {
                use std::os::linux::net::SocketAddrExt;
                use std::os::unix::ffi::OsStrExt;
                let name = std::os::unix::net::SocketAddr::from_abstract_name(name.as_bytes())?;
                UnixStream::connect_addr(&name)
            }
            _ => Err(refused("a folder to listen in")),
        },
        _ => Err(refused("another transport")),
    }
}

/// The system bus address: `DBUS_SYSTEM_BUS_ADDRESS` (Flatpak sets it to the sandbox's proxy),
/// else the default socket.
fn system_bus_address() -> String {
    std::env::var("DBUS_SYSTEM_BUS_ADDRESS")
        .unwrap_or_else(|_| "unix:path=/var/run/dbus/system_bus_socket".to_string())
}

/// How long one door call may take, and opening the connection. The door gives each of its
/// GameData1 calls 10 s and a call makes at most two (`OpenRom`); the player's own answer is a
/// signal, not a reply ([`crate::rom::ANSWER_WAIT`]).
pub const CALL_LIMIT: Duration = Duration::from_secs(30);

/// `work`'s result, or `None` when it takes longer than `limit` (zbus itself waits without end).
fn bounded<T>(limit: Duration, work: impl Future<Output = T>) -> Option<T> {
    zbus::block_on(futures_lite::future::or(
        async { Some(work.await) },
        async {
            async_io::Timer::after(limit).await;
            None
        },
    ))
}

/// The real [`DoorClient`]: one zbus connection to the system bus (blocking on zbus's own
/// runtime), opened by [`DoorClient::open`] and closed by [`DoorClient::close`]. The fds of
/// `OpenRom` are kept here until the process `exec`s or ends (a Windows game, its child, has its own copies).
pub struct LinuxDoor {
    address: String,
    /// How long opening the connection may take.
    open_limit: Duration,
    /// How long each call may take.
    call_limit: Duration,
    proxy: Option<zbus::Proxy<'static>>,
    signals: Option<zbus::proxy::SignalStream<'static>>,
    members: Vec<OwnedFd>,
}

/// A value that would not encode or decode is the door's contract broken, anything else the bus.
fn bus_error(e: zbus::Error) -> DoorError {
    use zbus::Error as E;
    match e {
        E::IncorrectType
        | E::SignatureMismatch(..)
        | E::SignatureParse(_)
        | E::Utf8(_)
        | E::PaddingNot0(_)
        | E::UnknownFd
        | E::OutOfBounds
        | E::MaxDepthExceeded(_)
        | E::EmptyStructure
        | E::InvalidObjectPath => DoorError::Reply(format!("{e}")),
        e => DoorError::Bus(format!("{e}")),
    }
}

fn reply_error(e: impl std::fmt::Display) -> DoorError {
    DoorError::Reply(format!("{e}"))
}

/// A record's value `key` as `T`; a missing key or another type is the door breaking its contract.
fn field<T>(r: &mut HashMap<String, OwnedVariant>, key: &str) -> Result<T, DoorError>
where
    T: TryFrom<OwnedVariant>,
    T::Error: std::fmt::Display,
{
    let v = r
        .remove(key)
        .ok_or_else(|| reply_error(format!("a ROM record has no {key}")))?;
    T::try_from(v).map_err(|e| reply_error(format!("a ROM record's {key}: {e}")))
}

/// The keys of a `ListRoms` record the launcher reads (the Entry record of the contract).
fn held_rom(mut r: HashMap<String, OwnedVariant>) -> Result<HeldRom, DoorError> {
    let id: String = field(&mut r, "id")?;
    let system: String = field(&mut r, "system")?;
    let hashes: HashMap<String, String> = field(&mut r, "hashes")?;
    let discs: u32 = field(&mut r, "discs")?;
    let members: Vec<(String, u64, HashMap<String, String>)> = field(&mut r, "members")?;
    let sha1 = hashes
        .get("sha1")
        .cloned()
        .ok_or_else(|| reply_error("a ROM record has no sha1"))?;
    Ok(HeldRom {
        id,
        system,
        sha1,
        discs,
        members: members
            .into_iter()
            .map(|(name, _size, hashes)| RecordMember {
                name,
                sha1: hashes.get("sha1").cloned(),
            })
            .collect(),
    })
}

impl LinuxDoor {
    /// The door on the system bus, not yet opened, each call bounded by [`CALL_LIMIT`].
    pub fn new() -> Self {
        Self::at(system_bus_address(), CALL_LIMIT, CALL_LIMIT)
    }

    /// The door on the bus at `address`: opening it is bounded by `open_limit`, each call by
    /// `call_limit`.
    pub fn at(address: String, open_limit: Duration, call_limit: Duration) -> Self {
        LinuxDoor {
            address,
            open_limit,
            call_limit,
            proxy: None,
            signals: None,
            members: Vec::new(),
        }
    }

    fn proxy(&self) -> Result<&zbus::Proxy<'static>, DoorError> {
        self.proxy
            .as_ref()
            .ok_or_else(|| DoorError::Bus("the door is not open".into()))
    }

    fn call<B, R>(&self, method: &str, body: &B) -> Result<R, DoorError>
    where
        B: serde::Serialize + zbus::DynamicType,
        R: serde::de::DeserializeOwned + zbus::Type,
    {
        let proxy = self.proxy()?;
        let msg = bounded(self.call_limit, proxy.call_method(method, body))
            .ok_or_else(|| {
                reply_error(format!(
                    "{method} was not answered within {} s",
                    self.call_limit.as_secs()
                ))
            })?
            .map_err(bus_error)?;
        msg.body().deserialize::<R>().map_err(reply_error)
    }
}

impl Default for LinuxDoor {
    fn default() -> Self {
        Self::new()
    }
}

impl DoorClient for LinuxDoor {
    fn open(&mut self) -> Result<(), DoorError> {
        let stream = connect_bus(&self.address)
            .map_err(|e| DoorError::Bus(format!("the system bus: {e}")))?;
        bounded(self.open_limit, async {
            let conn = zbus::connection::Builder::unix_stream(stream)
                .build()
                .await
                .map_err(bus_error)?;
            let proxy: zbus::Proxy<'static> = zbus::proxy::Builder::new(&conn)
                .destination(BUS_NAME)
                .path(OBJECT_PATH)
                .interface(INTERFACE)
                .cache_properties(zbus::proxy::CacheProperties::No)
                .build()
                .await
                .map_err(bus_error)?;
            // Subscribed (the bus has the match) before any call: no answer is missed.
            let signals = proxy.receive_all_signals().await.map_err(bus_error)?;
            self.proxy = Some(proxy);
            self.signals = Some(signals);
            Ok(())
        })
        .unwrap_or_else(|| {
            Err(DoorError::Bus(format!(
                "the system bus did not answer within {} s",
                self.open_limit.as_secs()
            )))
        })
    }

    fn list_held(&mut self) -> Result<(String, Vec<HeldRom>), DoorError> {
        let page = u32::try_from(ruya_ids::MAX_PAGE).unwrap_or(u32::MAX);
        let (word, roms): (String, Vec<HashMap<String, OwnedVariant>>) =
            self.call("ListRoms", &(SCOPE_HELD, 0u32, page))?;
        let roms = roms.into_iter().map(held_rom).collect::<Result<_, _>>()?;
        Ok((word, roms))
    }

    fn request_hash(
        &mut self,
        system: &str,
        sha1s: &[String],
    ) -> Result<(String, String), DoorError> {
        let mut args: HashMap<&str, zbus::Variant<'_>> = HashMap::new();
        args.insert("system", system.into());
        args.insert("sha1s", sha1s.to_vec().into());
        self.call("RequestRomAccess", &(SCOPE_HASH, args))
    }

    fn cancel_request(&mut self, request: &str) -> Result<String, DoorError> {
        self.call("CancelRomAccess", &(request,))
    }

    fn next_event(&mut self, within: Duration) -> Result<Option<DoorEvent>, DoorError> {
        use futures_lite::StreamExt as _;
        let signals = self
            .signals
            .as_mut()
            .ok_or_else(|| DoorError::Bus("the door is not open".into()))?;
        let deadline = Instant::now() + within;
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            let msg = match bounded(left, signals.next()) {
                None => return Ok(None),
                Some(None) => return Err(DoorError::Bus("the bus connection ended".into())),
                Some(Some(msg)) => msg,
            };
            let header = msg.header();
            match header.member().map(|m| m.as_str()) {
                Some("RomAccessResponse") => {
                    let (request, status, roms): (String, String, Vec<String>) =
                        msg.body().deserialize().map_err(reply_error)?;
                    return Ok(Some(DoorEvent::Response {
                        request,
                        status,
                        roms,
                    }));
                }
                Some("HeldChanged") => return Ok(Some(DoorEvent::HeldChanged)),
                _ => {} // another member of the interface: not the launcher's
            }
        }
    }

    fn open_rom(&mut self, id: &str) -> Result<(String, Vec<(String, i32)>), DoorError> {
        let (word, members): (String, Vec<(String, zbus::OwnedFd)>) =
            self.call("OpenRom", &(id, ruya_ids::MAX_ENTRY_MEMBERS as u32))?;
        let mut out = Vec::with_capacity(members.len());
        for (name, fd) in members {
            let fd = OwnedFd::from(fd);
            out.push((name, fd.as_raw_fd()));
            self.members.push(fd);
        }
        Ok((word, out))
    }

    fn close(&mut self) {
        self.signals = None;
        if let Some(proxy) = self.proxy.take() {
            let conn = proxy.connection().clone();
            drop(proxy);
            let _ = zbus::block_on(conn.close());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::os::{AppSource, NotFollowed};
    use ruya_play_format::Source;
    use std::fs;
    use std::os::unix::fs::{MetadataExt, PermissionsExt};

    fn tmp() -> (tempfile::TempDir, String) {
        let d = tempfile::tempdir().expect("a temporary folder");
        let p = d.path().to_str().expect("UTF-8 temp path").to_string();
        (d, p)
    }

    #[test]
    fn a_read_only_folder_is_copied_with_its_mode() {
        let (_d, base) = tmp();
        let mut os = LinuxOs;
        fs::create_dir_all(format!("{base}/t/ro")).unwrap();
        fs::write(format!("{base}/t/ro/f"), "x").unwrap();
        fs::set_permissions(format!("{base}/t/ro"), fs::Permissions::from_mode(0o555)).unwrap();
        assert!(os.copy(&base, "t", &base, "c").unwrap());
        assert_eq!(fs::read_to_string(format!("{base}/c/ro/f")).unwrap(), "x");
        let mode = fs::metadata(format!("{base}/c/ro")).unwrap().mode() & 0o777;
        assert_eq!(mode, 0o555);
        // A later rebuild removes the copy, read-only folder and all; so does the source.
        os.remove(&base, "c").unwrap();
        os.remove(&base, "t").unwrap();
        assert!(!Path::new(&format!("{base}/c")).exists());
        assert!(!Path::new(&format!("{base}/t")).exists());
    }

    #[test]
    fn remove_takes_a_link_away_not_its_target() {
        let (_d, base) = tmp();
        let mut os = LinuxOs;
        fs::create_dir_all(format!("{base}/keep/ro")).unwrap();
        fs::write(format!("{base}/keep/ro/f"), "x").unwrap();
        fs::set_permissions(format!("{base}/keep/ro"), fs::Permissions::from_mode(0o555)).unwrap();
        fs::create_dir_all(format!("{base}/p")).unwrap();
        std::os::unix::fs::symlink(format!("{base}/keep"), format!("{base}/p/l")).unwrap();
        os.remove(&base, "p").unwrap();
        assert!(!Path::new(&format!("{base}/p")).exists());
        assert_eq!(
            fs::read_to_string(format!("{base}/keep/ro/f")).unwrap(),
            "x"
        );
        let mode = fs::metadata(format!("{base}/keep/ro")).unwrap().mode() & 0o777;
        assert_eq!(mode, 0o555, "the target's mode is untouched");
        fs::set_permissions(format!("{base}/keep/ro"), fs::Permissions::from_mode(0o755)).unwrap();
    }

    #[test]
    fn a_tree_deeper_than_the_cap_is_refused() {
        let (_d, base) = tmp();
        let mut os = LinuxOs;
        let deep = vec!["d"; MAX_COPY_DEPTH + 1].join("/");
        fs::create_dir_all(format!("{base}/t/{deep}")).unwrap();
        let e = os.copy(&base, "t", &base, "c").unwrap_err();
        assert!(e.to_string().contains("folders deep"), "{e}");
        let ok = vec!["d"; MAX_COPY_DEPTH].join("/");
        fs::create_dir_all(format!("{base}/u/{ok}")).unwrap();
        assert!(os.copy(&base, "u", &base, "v").unwrap());
    }

    #[test]
    fn reads_and_writes_refuse_a_linked_folder() {
        let (_d, base) = tmp();
        let mut os = LinuxOs;
        fs::create_dir_all(format!("{base}/elsewhere")).unwrap();
        fs::write(format!("{base}/elsewhere/state.json"), "{}").unwrap();
        std::os::unix::fs::symlink(format!("{base}/elsewhere"), format!("{base}/.ruya-play"))
            .unwrap();
        let e = AppSource::new(&os, &base)
            .open(".ruya-play/state.json")
            .err()
            .expect("refused");
        assert!(NotFollowed::is(&e), "{e}");
        let e = os
            .write_atomic(&base, ".ruya-play/state.json", b"x")
            .unwrap_err();
        assert!(NotFollowed::is(&e), "{e}");
        // A link at the end is refused too.
        std::os::unix::fs::symlink(format!("{base}/elsewhere/state.json"), format!("{base}/s"))
            .unwrap();
        let e = os.open(&base, "s").err().expect("refused");
        assert!(NotFollowed::is(&e), "{e}");
        assert_eq!(
            fs::read_to_string(format!("{base}/elsewhere/state.json")).unwrap(),
            "{}"
        );
    }

    #[test]
    fn a_timed_out_wait_kills_the_steps_group_too() {
        let (_d, base) = tmp();
        let mut os = LinuxOs;
        let pidfile = format!("{base}/pid");
        let env: std::collections::BTreeMap<String, String> =
            [("PATH".to_string(), "/usr/bin:/bin".to_string())].into();
        let sh = |script: &str| Command {
            argv: vec!["/bin/sh".into(), "-c".into(), script.into()],
            env: env.clone(),
            cwd: base.clone(),
        };
        // The step leaves a child behind in its group and exits 0; the wait hangs. On a busy machine
        // the step may not have got so far when the time is over: then it is given more.
        let step = sh(&format!("sleep 300 & echo $! > {pidfile}"));
        let wait = sh("sleep 300");
        let run = [step, wait];
        let pid = [500, 2_000, 8_000, 32_000]
            .into_iter()
            .map(Duration::from_millis)
            .find_map(|limit| {
                let (exit, took) = os.run(&run, limit).unwrap();
                assert_eq!(exit, Exit::TimedOut);
                assert!(took >= limit);
                let pid = fs::read_to_string(&pidfile).unwrap_or_default();
                Some(pid.trim().to_string()).filter(|p| !p.is_empty())
            })
            .expect("the step starts");
        // Killed, it goes when its new parent has waited for it: not at a time we can name.
        let since = Instant::now();
        while fs::read_to_string(format!("/proc/{pid}/stat")).is_ok_and(|s| !s.contains(") Z ")) {
            assert!(
                since.elapsed() < Duration::from_secs(30),
                "the step's child {pid} still runs"
            );
            thread::sleep(Duration::from_millis(20));
        }
    }
}
