//! `${rom}` on a real file system and real fds (ADR-039 amendment 2, RUY-1939): a set's folder of
//! links through `LinuxOs` and ruya-fs, the fds that pass to the game and the ones that do not,
//! and the bus socket. Linux only.
#![cfg(target_os = "linux")]

use ruya_play_launch::linux::{connect_bus, LinuxOs};
use ruya_play_launch::os::LaunchOs;
use ruya_play_launch::rom::{fd_path, materialise};
use std::fs::{self, File};
use std::os::fd::{AsRawFd, RawFd};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixListener;
use std::path::Path;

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
