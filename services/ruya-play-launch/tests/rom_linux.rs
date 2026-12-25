//! `${rom}` on a real file system and real fds (ADR-039 amendment 2, RUY-1939): a set's folder of
//! links through `LinuxOs` and ruya-fs, the fds that pass to the game and the ones that do not,
//! and the bus socket. Linux only.
#![cfg(target_os = "linux")]

use ruya_play_format::manifest::{RomDump, RomRequirement};
use ruya_play_launch::fake::FakeOs;
use ruya_play_launch::linux::{connect_bus, LinuxDoor, LinuxOs};
use ruya_play_launch::os::LaunchOs;
use ruya_play_launch::rom::{self, codes, fd_path, materialise};
use std::fs::{self, File};
use std::os::fd::{AsRawFd, RawFd};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixListener;
use std::path::Path;
use std::sync::mpsc;
use std::thread;
use std::time::Duration;

const ID: &str = "0123456789abcdef0123456789abcdef";

fn tmp() -> (tempfile::TempDir, String) {
    let d = tempfile::tempdir().expect("a temporary folder");
    let p = d.path().to_str().expect("UTF-8 temp path").to_string();
    (d, p)
}

fn close_on_exec(fd: RawFd) -> bool {
    // SAFETY: fcntl(2) with F_GETFD takes and returns plain integers.
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFD) };
    assert!(flags >= 0, "fd {fd} is open");
    flags & libc::FD_CLOEXEC != 0
}

fn mode(path: &str) -> u32 {
    fs::symlink_metadata(path)
        .expect("meta")
        .permissions()
        .mode()
        & 0o777
}

/// A member file with `bytes`, opened read-only (std opens it close-on-exec).
fn member(dir: &str, name: &str, bytes: &[u8]) -> File {
    let path = format!("{dir}/{name}");
    fs::write(&path, bytes).expect("member written");
    File::open(&path).expect("member opened")
}

#[test]
fn a_set_links_each_member_by_name_to_its_fd() {
    let (_d, base) = tmp();
    let (rt, files) = (format!("{base}/rt"), format!("{base}/collection"));
    fs::create_dir_all(&rt).unwrap();
    fs::create_dir_all(format!("{files}/a")).unwrap();
    fs::create_dir_all(format!("{files}/b")).unwrap();
    // The members sit in different folders, as in the console's collection: only the links put
    // them side by side.
    let cue = member(
        &format!("{files}/a"),
        "x.cue",
        b"FILE \"Pong (Track 1).bin\" BINARY",
    );
    let bin = member(&format!("{files}/b"), "y.bin", b"track bytes");
    // A folder of an earlier launch, and `ruya-roms` made by someone with a wider mode.
    fs::create_dir_all(format!("{rt}/ruya-roms/{ID}")).unwrap();
    fs::write(format!("{rt}/ruya-roms/{ID}/stale.bin"), "old").unwrap();
    fs::set_permissions(format!("{rt}/ruya-roms"), fs::Permissions::from_mode(0o755)).unwrap();

    let members = vec![
        ("Pong.cue".to_string(), cue.as_raw_fd()),
        ("Pong (Track 1).bin".to_string(), bin.as_raw_fd()),
    ];
    let path = materialise(&mut LinuxOs, &rt, ID, &members).expect("the folder is made");
    let dir = format!("{rt}/ruya-roms/{ID}");
    assert_eq!(path, format!("{dir}/Pong.cue"));
    for (name, fd) in &members {
        let link = format!("{dir}/{name}");
        assert_eq!(
            fs::read_link(&link).unwrap().to_str(),
            Some(fd_path(*fd).as_str())
        );
    }
    // Opened by the path, without canonicalising it, as a core does.
    assert_eq!(
        fs::read(&path).unwrap(),
        b"FILE \"Pong (Track 1).bin\" BINARY"
    );
    assert_eq!(
        fs::read(Path::new(&dir).join("Pong (Track 1).bin")).unwrap(),
        b"track bytes"
    );
    assert!(
        !Path::new(&format!("{dir}/stale.bin")).exists(),
        "made afresh"
    );
    assert_eq!(mode(&format!("{rt}/ruya-roms")), 0o700);
    assert_eq!(mode(&dir), 0o700);
}

#[test]
fn a_member_name_that_is_no_plain_file_name_is_refused() {
    let (_d, rt) = tmp();
    let f = member(&rt, "f", b"x");
    for bad in ["../escape", "sub/x.bin", ".hidden", "", "a\nb"] {
        let members = vec![
            ("Pong.cue".to_string(), f.as_raw_fd()),
            (bad.to_string(), f.as_raw_fd()),
        ];
        assert!(
            materialise(&mut LinuxOs, &rt, ID, &members).is_err(),
            "{bad:?}"
        );
    }
    let twice = vec![
        ("Pong.cue".to_string(), f.as_raw_fd()),
        ("Pong.cue".to_string(), f.as_raw_fd()),
    ];
    assert!(materialise(&mut LinuxOs, &rt, ID, &twice).is_err());
    assert!(
        !Path::new(&format!("{rt}/ruya-roms")).exists(),
        "nothing made"
    );
    assert!(!Path::new(&format!("{rt}/escape")).exists());
}

#[test]
fn only_the_member_fds_lose_close_on_exec() {
    let (_d, dir) = tmp();
    let a = member(&dir, "a", b"a");
    let b = member(&dir, "b", b"b");
    let other = member(&dir, "other", b"o");
    assert!(close_on_exec(a.as_raw_fd()) && close_on_exec(other.as_raw_fd()));
    LinuxOs
        .inherit(&[a.as_raw_fd(), b.as_raw_fd()])
        .expect("inherited");
    assert!(!close_on_exec(a.as_raw_fd()));
    assert!(!close_on_exec(b.as_raw_fd()));
    assert!(close_on_exec(other.as_raw_fd()), "no other fd passes");
}

#[test]
fn the_bus_socket_does_not_survive_exec_and_only_a_local_socket_is_one() {
    let (_d, dir) = tmp();
    let path = format!("{dir}/bus");
    let _listener = UnixListener::bind(&path).expect("a socket to connect to");
    let stream = connect_bus(&format!("unix:path={path}")).expect("connected");
    assert!(close_on_exec(stream.as_raw_fd()));
    // A host name to resolve, or a program to start, is never the bus: refused before anything is
    // connected, looked up or started.
    for address in [
        "tcp:host=localhost,port=4000",
        "unixexec:path=/bin/true",
        "unix:dir=/tmp",
    ] {
        let err = connect_bus(address).expect_err(address);
        assert_eq!(
            err.kind(),
            std::io::ErrorKind::Unsupported,
            "{address}: {err}"
        );
    }
}

/// The bus's own members a client connection calls.
struct Bus;

#[zbus::interface(name = "org.freedesktop.DBus")]
impl Bus {
    fn hello(&self) -> String {
        ":1.1".into()
    }
    fn add_match(&self, _rule: &str) {}
    fn get_name_owner(&self, _name: &str) -> String {
        ":1.2".into()
    }
}

/// A door that is on the bus and never answers.
struct SilentDoor;

#[zbus::interface(name = "org.ruyaos.Platform1.Roms")]
impl SilentDoor {
    async fn list_roms(&self, _scope: &str, _offset: u32, _limit: u32) -> String {
        std::future::pending().await
    }
}

/// The code a launch's ROM step ends with on the bus `listener` is, `serve` answering it; the
/// launcher opens the bus within `open` and each call is bounded by `CALL`. A step that does not end
/// is red, not a hung test.
fn code_on(open: Duration, serve: fn(std::os::unix::net::UnixStream)) -> String {
    const CALL: Duration = Duration::from_millis(500);
    let (_d, dir) = tmp();
    let path = format!("{dir}/bus");
    let listener = UnixListener::bind(&path).expect("a socket to connect to");
    thread::spawn(move || serve(listener.accept().expect("the launcher connects").0));
    let (done, ended) = mpsc::channel();
    thread::spawn(move || {
        let need = RomRequirement {
            system: "chip8".into(),
            name: [("en".to_string(), "Pong".to_string())].into(),
            dumps: vec![RomDump {
                sha1: "a".repeat(40),
                label: None,
                size: None,
            }],
        };
        let mut door = LinuxDoor::at(format!("unix:path={path}"), open, CALL);
        let got = rom::fetch(&mut FakeOs::new(), &mut door, &need, &Default::default());
        let _ = done.send(got.expect_err("no ROM from a silent door").code);
    });
    ended
        .recv_timeout(Duration::from_secs(60))
        .expect("the ROM step ends within its bound")
}

#[test]
fn a_bus_that_never_answers_is_no_bus() {
    let code = code_on(Duration::from_millis(500), |stream| {
        // Holds the connection and says nothing.
        thread::sleep(Duration::from_secs(120));
        drop(stream);
    });
    assert_eq!(code, codes::BUS);
}

#[test]
fn a_door_that_never_answers_fails_the_launch() {
    // The bus is there and may take its time to say so on a busy machine; the door is what is silent.
    let code = code_on(Duration::from_secs(30), |stream| {
        let _bus = zbus::block_on(
            zbus::connection::Builder::async_io_unix_stream(stream)
                .server(zbus::Guid::generate())
                .expect("a server")
                .p2p()
                .serve_at("/org/freedesktop/DBus", Bus)
                .expect("the bus")
                .serve_at("/org/ruyaos/Platform1", SilentDoor)
                .expect("the door")
                .build(),
        )
        .expect("the launcher's connection");
        thread::sleep(Duration::from_secs(120));
    });
    assert_eq!(code, codes::FAILED);
}
