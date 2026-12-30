use super::*;
use std::fs;

fn base() -> (tempfile::TempDir, Dir) {
    let tmp = tempfile::tempdir().expect("tmp");
    let dir = Dir::open(tmp.path()).expect("open");
    (tmp, dir)
}

#[test]
fn a_file_is_written_whole_and_replaced() {
    let (tmp, dir) = base();
    dir.write(Path::new("a/b/f.txt"), b"one").expect("write");
    dir.write(Path::new("a/b/f.txt"), b"two").expect("replace");
    assert_eq!(
        fs::read(tmp.path().join("a/b/f.txt")).expect("read"),
        b"two"
    );
    assert!(!tmp.path().join("a/b/f.txt.tmp").exists());
    assert!(dir.write(Path::new("../x"), b"x").is_err());
    assert!(dir.write(Path::new("/x"), b"x").is_err());
    assert!(dir.write(Path::new("./x"), b"x").is_err());
    assert!(dir.write(Path::new(""), b"x").is_err());
}

#[test]
fn create_new_makes_one_plain_name_exclusively() {
    let (tmp, dir) = base();
    {
        let mut f = dir.create_new("7", 0o640).expect("create");
        f.write_all(b"staged").expect("write");
    }
    assert_eq!(fs::read(tmp.path().join("7")).expect("read"), b"staged");
    let again = dir.create_new("7", 0o640).expect_err("exists");
    assert_eq!(again.kind(), io::ErrorKind::AlreadyExists);
    assert_eq!(
        fs::read(tmp.path().join("7")).expect("read"),
        b"staged",
        "left as it was"
    );
    for bad in ["a/b", "../x", "/x", "", "."] {
        assert!(dir.create_new(bad, 0o640).is_err(), "{bad}");
    }
    assert!(!tmp.path().join("a").exists());
}

#[test]
fn the_temporary_file_is_the_name_with_tmp_added() {
    assert_eq!(temp_name(OsStr::new("config.vdf")), "config.vdf.tmp");
    assert_eq!(temp_name(OsStr::new("f")), "f.tmp");
}

#[test]
fn write_atomic_writes_in_a_trusted_folder() {
    let tmp = tempfile::tempdir().expect("tmp");
    let path = tmp.path().join("state.json");
    write_atomic(&path, b"{}").expect("write");
    write_atomic(&path, b"[]").expect("replace");
    assert_eq!(fs::read(&path).expect("read"), b"[]");
    assert!(!tmp.path().join("state.json.tmp").exists());
    assert!(write_atomic(&tmp.path().join("none/f"), b"x").is_err());
}

#[test]
fn a_read_is_capped_and_a_missing_file_is_not_found() {
    let (tmp, dir) = base();
    fs::write(tmp.path().join("f"), "12345").expect("file");
    assert_eq!(dir.read(Path::new("f"), 5).expect("read"), b"12345");
    let e = dir.read(Path::new("f"), 4).expect_err("too big");
    assert_eq!(e.kind(), io::ErrorKind::InvalidData);
    assert!(e.to_string().contains("bigger than 4 bytes"), "{e}");
    let e = dir.read(Path::new("none"), 5).expect_err("missing");
    assert_eq!(e.kind(), io::ErrorKind::NotFound);
    let e = dir.read(Path::new("no/f"), 5).expect_err("missing");
    assert_eq!(e.kind(), io::ErrorKind::NotFound);
    fs::create_dir(tmp.path().join("d")).expect("dir");
    let e = dir.read(Path::new("d"), 5).expect_err("a folder");
    assert!(e.to_string().contains("not a regular file"), "{e}");
}

/// `read_identified` reads as `read` does and says which file it read: the same one while nothing
/// writes it, another after an atomic replace or a write in place (ADR-060).
#[test]
fn a_read_with_its_identity_tells_a_changed_file() {
    let (tmp, dir) = base();
    let path = tmp.path().join("f");
    fs::write(&path, "12345").expect("file");
    let at = std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_000_000);
    let set_time = || {
        fs::File::options()
            .write(true)
            .open(&path)
            .and_then(|f| f.set_modified(at))
            .expect("set the time")
    };
    set_time();
    let id = || dir.read_identified(Path::new("f"), 5).expect("read").1;
    let (bytes, first) = dir.read_identified(Path::new("f"), 5).expect("read");
    assert_eq!(bytes, b"12345");
    assert_eq!(first.modified, at);
    assert_eq!(id(), first, "nothing wrote it");
    dir.write(Path::new("f"), b"12345").expect("replace");
    assert_ne!(id(), first, "replaced");
    // A replace whose time is the old one's (the clock was set back): the inode tells it.
    set_time();
    assert_eq!(id().modified, first.modified);
    assert_ne!(id(), first, "replaced, at the old time");
    // A write in place keeps the inode: the time tells it.
    let before = id();
    fs::write(&path, "1234").expect("in place");
    assert_ne!(id(), before, "written in place");
    fs::write(&path, "12345").expect("in place");
    let e = dir.read_identified(Path::new("f"), 4).expect_err("too big");
    assert_eq!(e.kind(), io::ErrorKind::InvalidData);
    let e = dir
        .read_identified(Path::new("none"), 5)
        .expect_err("missing");
    assert_eq!(e.kind(), io::ErrorKind::NotFound);
}

#[test]
fn a_tree_is_copied_and_removed() {
    let (tmp, dir) = base();
    fs::create_dir_all(tmp.path().join("t/a/b")).expect("dirs");
    fs::write(tmp.path().join("t/a/b/f"), "x").expect("file");
    fs::write(tmp.path().join("t/g"), "y").expect("file");
    assert!(dir
        .copy(Path::new("t"), &dir, Path::new("c/d"), 8)
        .expect("copy"));
    assert_eq!(
        fs::read_to_string(tmp.path().join("c/d/a/b/f")).expect("read"),
        "x"
    );
    assert_eq!(
        fs::read_to_string(tmp.path().join("c/d/g")).expect("read"),
        "y"
    );
    // The folder itself (an empty `rel`), into another base.
    let other = tempfile::tempdir().expect("tmp");
    let t = dir.walk(Path::new("t")).expect("walk");
    let to = Dir::open(other.path()).expect("open");
    assert!(t
        .copy(Path::new(""), &to, Path::new("copy"), 8)
        .expect("copy"));
    assert!(other.path().join("copy/a/b/f").is_file());
    // Nothing at the source is no copy.
    assert!(!dir
        .copy(Path::new("none"), &dir, Path::new("x"), 8)
        .expect("copy"));
    assert!(!dir
        .copy(Path::new("no/ne"), &dir, Path::new("x"), 8)
        .expect("copy"));
    assert!(!tmp.path().join("x").exists());
    dir.remove(Path::new("c"), 8).expect("remove");
    dir.remove(Path::new("t/g"), 8).expect("remove a file");
    assert!(!tmp.path().join("c").exists());
    assert!(!tmp.path().join("t/g").exists());
    dir.remove(Path::new("none/x"), 8).expect("nothing there");
    assert!(
        dir.remove(Path::new(""), 8).is_err(),
        "never the base itself"
    );
}

/// Refused whole, with nothing removed: a folder in it, one name over the cap, a file in its place,
/// and a name that is a path.
#[test]
fn what_is_not_a_flat_folder_is_left_whole() {
    let (tmp, dir) = base();
    #[cfg(target_os = "linux")]
    if !crate::unique_mount_ids() {
        return;
    }
    fs::create_dir_all(tmp.path().join("d/sub")).expect("dirs");
    fs::write(tmp.path().join("d/a"), "x").expect("file");
    fs::create_dir(tmp.path().join("many")).expect("dir");
    for n in 0..4 {
        fs::write(tmp.path().join(format!("many/{n}")), "x").expect("file");
    }
    for (name, max) in [
        ("d", 9),
        ("many", 3),
        ("d/a", 9),
        ("d/sub", 9),
        ("", 9),
        ("..", 9),
    ] {
        assert!(dir.is_flat(name, max).is_err(), "{name}");
        assert!(dir.remove_flat(name, max).is_err(), "{name}");
    }
    assert!(tmp.path().join("d/a").exists() && tmp.path().join("d/sub").exists());
    assert_eq!(
        fs::read_dir(tmp.path().join("many")).expect("list").count(),
        4
    );
    dir.remove_flat("many", 4).expect("at the cap");
    assert!(!tmp.path().join("many").exists());
}

#[test]
fn a_tree_deeper_than_the_cap_is_refused() {
    let (tmp, dir) = base();
    let deep = ["d"; 5].join("/");
    fs::create_dir_all(tmp.path().join("t").join(&deep)).expect("dirs");
    let e = dir
        .copy(Path::new("t"), &dir, Path::new("c"), 4)
        .expect_err("too deep");
    assert!(e.to_string().contains("more than 4 folders deep"), "{e}");
    assert!(dir
        .copy(Path::new("t"), &dir, Path::new("c"), 5)
        .expect("copy"));
}

#[test]
fn make_dirs_makes_what_is_missing_and_refuses_a_file() {
    let (tmp, dir) = base();
    let made = dir.make_dirs(Path::new("a/b")).expect("make");
    assert_eq!(made.path(), tmp.path().join("a/b"));
    dir.make_dirs(Path::new("a/b/c")).expect("again");
    assert!(tmp.path().join("a/b/c").is_dir());
    fs::write(tmp.path().join("a/f"), "x").expect("file");
    let e = dir.make_dirs(Path::new("a/f/g")).expect_err("a file");
    assert!(e.to_string().contains("is not a folder"), "{e}");
}

/// A file and a folder move to another folder (made when missing), a file there is replaced,
/// and a missing source is `NotFound` (RUY-1019).
#[test]
fn rename_moves_an_entry_into_another_folder() {
    let (tmp, dir) = base();
    let other = tempfile::tempdir_in(tmp.path()).expect("tmp");
    let to = Dir::open(other.path()).expect("open");
    fs::create_dir_all(tmp.path().join("a/sub")).expect("dirs");
    fs::write(tmp.path().join("a/sub/f"), "mine").expect("file");
    fs::write(tmp.path().join("a/g"), "new").expect("file");
    dir.rename(Path::new("a/sub"), &to, Path::new("x/y/sub"))
        .expect("move a folder");
    assert_eq!(
        fs::read_to_string(other.path().join("x/y/sub/f")).expect("read"),
        "mine"
    );
    assert!(!tmp.path().join("a/sub").exists());
    fs::write(other.path().join("x/g"), "old").expect("file");
    dir.rename(Path::new("a/g"), &to, Path::new("x/g"))
        .expect("replace a file");
    assert_eq!(
        fs::read_to_string(other.path().join("x/g")).expect("read"),
        "new"
    );
    let e = dir
        .rename(Path::new("a/none"), &to, Path::new("z"))
        .expect_err("missing");
    assert_eq!(e.kind(), io::ErrorKind::NotFound);
    assert!(dir.rename(Path::new("../x"), &to, Path::new("z")).is_err());
    assert!(dir.rename(Path::new("a"), &to, Path::new("")).is_err());
}

#[test]
fn not_followed_survives_io() {
    let e = NotFollowed::error("/d/prefix");
    assert!(NotFollowed::is(&e));
    assert!(e.to_string().contains("is a link"), "{e}");
    assert!(!NotFollowed::is(&io::Error::other("x")));
}

#[test]
fn kind_and_entries_report_what_is_there() {
    let (tmp, dir) = base();
    fs::create_dir_all(tmp.path().join("a/sub")).expect("folders");
    fs::write(tmp.path().join("a/f"), "x").expect("file");
    assert_eq!(dir.kind(Path::new("a/f")).expect("kind"), Some(Kind::File));
    assert_eq!(dir.kind(Path::new("a/sub")).expect("kind"), Some(Kind::Dir));
    assert_eq!(dir.kind(Path::new("")).expect("kind"), Some(Kind::Dir));
    assert_eq!(dir.kind(Path::new("a/none")).expect("kind"), None);
    assert_eq!(dir.kind(Path::new("none/deeper")).expect("kind"), None);
    let mut found = dir.entries(Path::new("a")).expect("entries");
    found.sort_by(|a, b| a.0.cmp(&b.0));
    let name = |n: &str| OsString::from(n);
    assert_eq!(
        found,
        [(name("f"), Kind::File), (name("sub"), Kind::Dir)]
            .into_iter()
            .collect::<Vec<_>>()
    );
    assert_eq!(dir.entries(Path::new("")).expect("base").len(), 1);
    let missing = dir.entries(Path::new("none")).expect_err("missing");
    assert_eq!(missing.kind(), io::ErrorKind::NotFound);
    assert!(dir.kind(Path::new("../x")).is_err(), "a plain path only");
}

#[cfg(target_os = "linux")]
mod linux {
    use super::*;
    use std::os::unix::fs::{symlink, PermissionsExt};
    use std::sync::mpsc;
    use std::time::Duration;

    fn mode(path: &Path) -> u32 {
        fs::symlink_metadata(path)
            .expect("meta")
            .permissions()
            .mode()
            & 0o777
    }

    fn is_link(path: &Path) -> bool {
        fs::symlink_metadata(path)
            .expect("meta")
            .file_type()
            .is_symlink()
    }

    fn mkfifo(path: &Path) {
        use rustix::fs::{mknodat, FileType, Mode, CWD};
        mknodat(CWD, path, FileType::Fifo, Mode::from_raw_mode(0o600), 0).expect("mkfifo");
    }

    /// `f` run on its own thread; a call that blocks fails the test instead of hanging it.
    fn within_a_second<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            let _ = tx.send(f());
        });
        rx.recv_timeout(Duration::from_secs(1))
            .expect("the call blocked")
    }

    /// A FIFO planted where the file is expected is refused at once (no blocking open).
    #[test]
    fn a_planted_fifo_is_refused_without_blocking() {
        let tmp = tempfile::tempdir().expect("tmp");
        mkfifo(&tmp.path().join("config.vdf"));
        let base = tmp.path().to_path_buf();
        let err = within_a_second(move || {
            Dir::open(&base)
                .expect("open")
                .read(Path::new("config.vdf"), 1024)
                .expect_err("refused")
        });
        assert!(err.to_string().contains("not a regular file"), "{err}");
        let base = tmp.path().to_path_buf();
        let err = within_a_second(move || {
            Dir::open(&base)
                .expect("open")
                .open_file(Path::new("config.vdf"))
                .expect_err("refused")
        });
        assert!(err.to_string().contains("not a regular file"), "{err}");
    }

    fn fd_of(path: &Path) -> std::os::fd::OwnedFd {
        std::os::fd::OwnedFd::from(fs::File::open(path).expect("open"))
    }

    #[test]
    fn from_fd_takes_a_folder_descriptor() {
        let tmp = tempfile::tempdir().expect("tmp");
        fs::create_dir(tmp.path().join("d")).expect("dir");
        fs::write(tmp.path().join("d/f"), "data").expect("file");
        let dir = Dir::from_fd(fd_of(tmp.path())).expect("a folder");
        assert!(dir.path().starts_with("/proc/self/fd/"), "{:?}", dir.path());
        assert_eq!(dir.read(Path::new("d/f"), 100).expect("read"), b"data");
        assert_eq!(
            dir.kind(Path::new("d")).expect("kind"),
            Some(Kind::Dir),
            "paths below it work"
        );
        dir.write(Path::new("d/g"), b"new").expect("write");
        assert_eq!(fs::read(tmp.path().join("d/g")).expect("read"), b"new");
    }

    #[test]
    fn a_folder_descriptor_still_names_the_folder_after_it_was_moved() {
        let tmp = tempfile::tempdir().expect("tmp");
        fs::create_dir(tmp.path().join("vol")).expect("dir");
        fs::write(tmp.path().join("vol/f"), "data").expect("file");
        let dir = Dir::from_fd(fd_of(&tmp.path().join("vol"))).expect("a folder");
        fs::rename(tmp.path().join("vol"), tmp.path().join("moved")).expect("rename");
        fs::create_dir(tmp.path().join("vol")).expect("another folder at the old path");
        assert_eq!(dir.read(Path::new("f"), 100).expect("read"), b"data");
    }

    #[test]
    fn from_fd_refuses_what_is_not_a_folder() {
        let tmp = tempfile::tempdir().expect("tmp");
        fs::write(tmp.path().join("f"), "x").expect("file");
        let err = Dir::from_fd(fd_of(&tmp.path().join("f"))).expect_err("a file");
        assert_eq!(err.kind(), io::ErrorKind::InvalidInput);
        assert!(err.to_string().contains("is not a folder"), "{err}");
        // A pipe: a FIFO opened for both ends does not block.
        let fifo = tmp.path().join("pipe");
        mkfifo(&fifo);
        let flags = rustix::fs::OFlags::RDWR | rustix::fs::OFlags::NONBLOCK;
        let pipe = rustix::fs::openat(rustix::fs::CWD, &fifo, flags, rustix::fs::Mode::empty())
            .expect("open the pipe");
        let err = Dir::from_fd(pipe).expect_err("a pipe");
        assert!(err.to_string().contains("is not a folder"), "{err}");
        // A link opened as a link (O_PATH | O_NOFOLLOW) is not a folder either.
        std::os::unix::fs::symlink(tmp.path(), tmp.path().join("l")).expect("link");
        let flags = rustix::fs::OFlags::PATH | rustix::fs::OFlags::NOFOLLOW;
        let link = rustix::fs::openat(
            rustix::fs::CWD,
            tmp.path().join("l"),
            flags,
            rustix::fs::Mode::empty(),
        )
        .expect("open the link");
        assert!(Dir::from_fd(link).is_err());
    }

    #[test]
    fn a_copy_skips_a_fifo_without_blocking() {
        let tmp = tempfile::tempdir().expect("tmp");
        fs::create_dir(tmp.path().join("t")).expect("dir");
        fs::write(tmp.path().join("t/f"), "x").expect("file");
        mkfifo(&tmp.path().join("t/pipe"));
        let base = tmp.path().to_path_buf();
        within_a_second(move || {
            let dir = Dir::open(&base).expect("open");
            dir.copy(Path::new("t"), &dir, Path::new("c"), 8)
                .expect("copy")
        });
        assert!(tmp.path().join("c/f").is_file());
        assert!(fs::symlink_metadata(tmp.path().join("c/pipe")).is_err());
    }

    #[test]
    fn files_are_0600_and_made_folders_0700() {
        let (tmp, dir) = base();
        dir.write(Path::new("a/b/f.txt"), b"x").expect("write");
        assert_eq!(mode(&tmp.path().join("a/b/f.txt")), 0o600);
        assert_eq!(mode(&tmp.path().join("a")), 0o700);
        assert_eq!(mode(&tmp.path().join("a/b")), 0o700);
        dir.make_dirs(Path::new("m/n")).expect("make");
        assert_eq!(mode(&tmp.path().join("m")), 0o700);
        assert_eq!(mode(&tmp.path().join("m/n")), 0o700);
        let path = tmp.path().join("own.json");
        write_atomic(&path, b"{}").expect("write");
        assert_eq!(mode(&path), 0o600);
    }

    #[test]
    fn a_readable_write_is_0644_and_replaces_whole() {
        let tmp = tempfile::tempdir().expect("tmp");
        let path = tmp.path().join("org.example.App");
        write_atomic(&path, b"private").expect("write");
        write_atomic_readable(&path, b"[Context]").expect("replace");
        assert_eq!(fs::read(&path).expect("read"), b"[Context]");
        // 0644 less the process umask: a plain std write (0666 less the umask) shows that.
        let probe = tmp.path().join("probe");
        fs::write(&probe, b"x").expect("probe");
        assert_eq!(mode(&path), mode(&probe) & 0o644);
        assert!(!tmp.path().join("org.example.App.tmp").exists());
    }

    /// 0660 has a bit the usual umask (022) takes away.
    #[test]
    fn a_write_with_a_mode_has_it_whatever_the_umask() {
        let tmp = tempfile::tempdir().expect("tmp");
        let dir = Dir::open(tmp.path()).expect("open");
        dir.write(Path::new("f"), b"private").expect("write");
        dir.write_with_mode(Path::new("f"), b"shared", 0o660)
            .expect("replace");
        assert_eq!(fs::read(tmp.path().join("f")).expect("read"), b"shared");
        assert_eq!(mode(&tmp.path().join("f")), 0o660);
        assert!(!tmp.path().join("f.tmp").exists());
    }

    /// A link named `planted` (in `base`) to a victim file; then `f` is written. The victim
    /// is untouched and `f` is a plain file with the new bytes.
    fn writes_over_a_planted_link(planted: &str) {
        let tmp = tempfile::tempdir().expect("tmp");
        let victim = tmp.path().join("victim");
        fs::write(&victim, "keep").expect("victim");
        let base = tmp.path().join("base");
        fs::create_dir(&base).expect("base");
        symlink(&victim, base.join(planted)).expect("link");
        Dir::open(&base)
            .expect("open")
            .write(Path::new("f"), b"new")
            .expect("write");
        assert_eq!(fs::read_to_string(&victim).expect("read"), "keep");
        assert_eq!(fs::read(base.join("f")).expect("read"), b"new");
        assert!(!is_link(&base.join("f")));
        assert!(!base.join("f.tmp").exists());
    }

    #[test]
    fn a_planted_link_as_the_temporary_file_is_not_written_through() {
        writes_over_a_planted_link("f.tmp");
    }

    #[test]
    fn a_planted_link_as_the_file_is_replaced_not_followed() {
        writes_over_a_planted_link("f");
    }

    #[test]
    fn a_linked_folder_anywhere_below_the_base_is_refused() {
        let tmp = tempfile::tempdir().expect("tmp");
        let outside = tmp.path().join("elsewhere");
        fs::create_dir(&outside).expect("outside");
        let base = tmp.path().join("base");
        fs::create_dir_all(base.join("a")).expect("base");
        symlink(&outside, base.join("a/b")).expect("link");
        let dir = Dir::open(&base).expect("open");
        let err = dir.write(Path::new("a/b/c/f"), b"x").expect_err("refused");
        assert!(err.to_string().contains("is a link"), "{err}");
        assert!(NotFollowed::is(&err), "{err}");
        assert_eq!(fs::read_dir(&outside).expect("list").count(), 0);
        // A link at the first step too, and a file where a folder belongs.
        symlink(&outside, base.join("top")).expect("link");
        assert!(dir.write(Path::new("top/f"), b"x").is_err());
        fs::write(base.join("plain"), "x").expect("file");
        assert!(dir.write(Path::new("plain/f"), b"x").is_err());
        assert_eq!(fs::read_dir(&outside).expect("list").count(), 0);
    }

    /// A base holding `own` and links to a folder (`dir`) and a file (`file`) outside it.
    fn planted() -> (tempfile::TempDir, Dir) {
        let tmp = tempfile::tempdir().expect("tmp");
        let outside = tmp.path().join("elsewhere");
        fs::create_dir(&outside).expect("outside");
        fs::write(outside.join("f"), "secret").expect("file");
        let base = tmp.path().join("base");
        fs::create_dir(&base).expect("base");
        fs::write(base.join("own"), "mine").expect("own");
        symlink(&outside, base.join("dir")).expect("link");
        symlink(outside.join("f"), base.join("file")).expect("link");
        let dir = Dir::open(&base).expect("open");
        (tmp, dir)
    }

    #[test]
    fn kind_and_entries_refuse_a_link_at_a_component() {
        let (_tmp, dir) = planted();
        // A link at the end is reported as a link, never followed ...
        assert_eq!(dir.kind(Path::new("dir")).expect("kind"), Some(Kind::Link));
        assert_eq!(dir.kind(Path::new("file")).expect("kind"), Some(Kind::Link));
        assert_eq!(dir.kind(Path::new("own")).expect("kind"), Some(Kind::File));
        // ... and one among the folders is refused.
        let err = dir.kind(Path::new("dir/f")).expect_err("refused");
        assert!(NotFollowed::is(&err), "{err}");
        let err = dir.entries(Path::new("dir")).expect_err("refused");
        assert!(NotFollowed::is(&err), "{err}");
        let err = dir
            .entries(Path::new("file"))
            .expect_err("a link to a file");
        assert!(NotFollowed::is(&err), "{err}");
        // The listing shows a link as a link.
        let mut listed = dir.entries(Path::new("")).expect("entries");
        listed.sort_by(|a, b| a.0.cmp(&b.0));
        let name = |n: &str| OsString::from(n);
        assert_eq!(
            listed,
            [
                (name("dir"), Kind::Link),
                (name("file"), Kind::Link),
                (name("own"), Kind::File)
            ]
            .to_vec()
        );
    }

    #[test]
    fn open_file_by_path_refuses_a_link_and_a_fifo() {
        let tmp = tempfile::tempdir().expect("tmp");
        fs::write(tmp.path().join("f"), "x").expect("file");
        symlink(tmp.path().join("f"), tmp.path().join("l")).expect("link");
        assert!(crate::open_file(&tmp.path().join("f")).is_ok());
        let err = crate::open_file(&tmp.path().join("l")).expect_err("a link");
        assert!(NotFollowed::is(&err), "{err}");
        let err = crate::open_file(&tmp.path().join("none")).expect_err("missing");
        assert_eq!(err.kind(), io::ErrorKind::NotFound);
        let fifo = tmp.path().join("fifo");
        mkfifo(&fifo);
        let err = within_a_second(move || crate::open_file(&fifo)).expect_err("a FIFO");
        assert_eq!(err.kind(), io::ErrorKind::InvalidInput, "{err}");
        assert!(!NotFollowed::is(&err), "{err}");
    }

    #[test]
    fn reading_refuses_a_link_at_any_step() {
        let (_tmp, dir) = planted();
        assert_eq!(dir.read(Path::new("own"), 64).expect("read"), b"mine");
        assert!(NotFollowed::is(
            &dir.read(Path::new("dir/f"), 64).expect_err("refused")
        ));
        assert!(NotFollowed::is(
            &dir.read(Path::new("file"), 64).expect_err("refused")
        ));
        let missing = dir.read(Path::new("none"), 64).expect_err("missing");
        assert_eq!(missing.kind(), io::ErrorKind::NotFound);
    }

    #[test]
    fn a_folder_as_the_temporary_file_is_an_error() {
        let (tmp, dir) = base();
        fs::create_dir(tmp.path().join("f.tmp")).expect("dir");
        assert!(dir.write(Path::new("f"), b"x").is_err());
    }

    /// A base with `a/b/f` and a folder `outside` with a secret, for the link tests below.
    struct Planted {
        tmp: tempfile::TempDir,
        dir: Dir,
    }

    impl Planted {
        fn new() -> Self {
            let tmp = tempfile::tempdir().expect("tmp");
            let outside = tmp.path().join("outside");
            fs::create_dir_all(outside.join("b")).expect("outside");
            fs::write(outside.join("b/f"), "secret").expect("secret");
            fs::write(outside.join("f"), "secret").expect("secret");
            fs::set_permissions(outside.join("b"), fs::Permissions::from_mode(0o751)).expect("m");
            let base = tmp.path().join("base");
            fs::create_dir(&base).expect("base");
            let dir = Dir::open(&base).expect("open");
            Planted { tmp, dir }
        }

        fn outside(&self) -> PathBuf {
            self.tmp.path().join("outside")
        }

        /// Make `rel` (below the base) a link to the outside folder; its folders are made.
        fn link(&self, rel: &str) {
            let at = self.tmp.path().join("base").join(rel);
            fs::create_dir_all(at.parent().expect("parent")).expect("dirs");
            symlink(self.outside(), at).expect("link");
        }

        /// The outside folder is as it was made.
        fn untouched(&self) {
            let out = self.outside();
            let mut names: Vec<_> = fs::read_dir(&out)
                .expect("list")
                .map(|e| e.expect("entry").file_name())
                .collect();
            names.sort();
            assert_eq!(names, ["b", "f"]);
            assert_eq!(fs::read_dir(out.join("b")).expect("list").count(), 1);
            assert_eq!(fs::read_to_string(out.join("b/f")).expect("read"), "secret");
            assert_eq!(fs::read_to_string(out.join("f")).expect("read"), "secret");
            assert_eq!(mode(&out.join("b")), 0o751, "no mode set through a link");
        }
    }

    /// Each call meets a link at the first component and at a middle one, and refuses it
    /// ([`NotFollowed`]) without reaching what it points at.
    #[test]
    fn a_link_at_any_component_is_refused_by_every_call() {
        for at in ["l", "m/l"] {
            let p = Planted::new();
            p.link(at);
            let rel = |rest: &str| PathBuf::from(format!("{at}/{rest}"));
            let d = &p.dir;
            let refused = |r: io::Result<()>, what: &str| {
                let e = r.expect_err(what);
                assert!(NotFollowed::is(&e), "{what} at {at}: {e}");
            };
            refused(d.read(&rel("b/f"), 64).map(drop), "read");
            refused(d.open_file(&rel("f")).map(drop), "open");
            refused(d.write(&rel("b/f"), b"x"), "write");
            refused(d.write(&rel("new/f"), b"x"), "write into a new folder");
            refused(d.make_dirs(&rel("b/c")).map(drop), "make_dirs");
            refused(d.remove(&rel("b"), 8), "remove");
            refused(
                d.copy(&rel("b"), d, Path::new("copy"), 8).map(drop),
                "copy from",
            );
            fs::create_dir_all(p.tmp.path().join("base/src")).expect("src");
            fs::write(p.tmp.path().join("base/src/f"), "mine").expect("src");
            refused(
                d.copy(Path::new("src"), d, &rel("b"), 8).map(drop),
                "copy to",
            );
            refused(d.symlink(Path::new("/"), &rel("b/z"), 8), "symlink");
            p.untouched();
            assert!(!p.tmp.path().join("base/copy").exists());
        }
    }

    /// The race the handles close: the folder is opened, then swapped for a link to somewhere
    /// else. A write through the open folder lands in the folder that was opened (now moved
    /// aside), never behind the link; a new walk refuses the link.
    #[test]
    fn a_folder_swapped_for_a_link_cannot_redirect_a_write() {
        let p = Planted::new();
        let base = p.tmp.path().join("base");
        let held = p.dir.make_dirs(Path::new("saves/slot")).expect("make");
        // Swapped between the walk and the write.
        fs::rename(base.join("saves"), base.join("moved")).expect("move aside");
        symlink(p.outside(), base.join("saves")).expect("link");
        held.write(Path::new("f"), b"mine").expect("write");
        held.write(Path::new("b/f"), b"mine").expect("write below");
        assert_eq!(
            fs::read_to_string(base.join("moved/slot/f")).expect("read"),
            "mine"
        );
        assert_eq!(
            fs::read_to_string(base.join("moved/slot/b/f")).expect("read"),
            "mine"
        );
        p.untouched();
        let e = p
            .dir
            .write(Path::new("saves/slot/f"), b"x")
            .expect_err("a new walk refuses");
        assert!(NotFollowed::is(&e), "{e}");
        // The removal of a held folder is not redirected either.
        let held = p.dir.walk(Path::new("moved")).expect("walk");
        fs::rename(base.join("moved"), base.join("moved2")).expect("move aside");
        symlink(p.outside(), base.join("moved")).expect("link");
        held.remove(Path::new("slot"), 8).expect("remove");
        assert!(!base.join("moved2/slot").exists());
        p.untouched();
    }

    /// A link inside a removed tree is removed, its target kept; a read-only folder is emptied.
    #[test]
    fn remove_takes_a_link_away_not_its_target() {
        let p = Planted::new();
        let base = p.tmp.path().join("base");
        fs::create_dir_all(base.join("t/ro")).expect("dirs");
        fs::write(base.join("t/ro/f"), "x").expect("file");
        symlink(p.outside(), base.join("t/l")).expect("link");
        symlink(p.outside().join("f"), base.join("t/ro/fl")).expect("link");
        fs::set_permissions(base.join("t/ro"), fs::Permissions::from_mode(0o555)).expect("ro");
        p.dir.remove(Path::new("t"), 8).expect("remove");
        assert!(!base.join("t").exists());
        p.untouched();
        // A link as the thing removed: the link goes, not the target.
        symlink(p.outside(), base.join("top")).expect("link");
        p.dir.remove(Path::new("top"), 8).expect("remove");
        assert!(fs::symlink_metadata(base.join("top")).is_err());
        p.untouched();
    }

    /// A folder the game closed to itself (any mode) is removed with what is in it; a link to
    /// one outside is removed and the folder it pointed to is left as it was.
    #[test]
    fn remove_opens_up_a_closed_folder_and_never_follows() {
        let p = Planted::new();
        let base = p.tmp.path().join("base");
        fs::create_dir_all(base.join("t/a/b")).expect("dirs");
        fs::write(base.join("t/a/b/f"), "x").expect("file");
        fs::create_dir(base.join("t/c")).expect("dir");
        for (d, bits) in [("t/a/b", 0o000), ("t/a", 0o000), ("t/c", 0o100)] {
            fs::set_permissions(base.join(d), fs::Permissions::from_mode(bits)).expect("close");
        }
        let closed = p.tmp.path().join("closed");
        fs::create_dir(&closed).expect("dir");
        fs::set_permissions(&closed, fs::Permissions::from_mode(0o000)).expect("close");
        symlink(&closed, base.join("t/l")).expect("link");
        p.dir.remove(Path::new("t"), 8).expect("remove");
        assert!(!base.join("t").exists());
        assert_eq!(mode(&closed), 0o000);
        // So the temporary folder can be cleaned up.
        fs::set_permissions(&closed, fs::Permissions::from_mode(0o700)).expect("open");
        p.untouched();
    }

    /// [`Dir::remove_flat`]: the folder and the files in it go with no mode changed, so one that is closed
    /// to writes is refused where [`Dir::remove`] opens it up; a link goes and what it leads to stays, be
    /// it in the folder or in its place.
    #[test]
    fn a_flat_folder_is_removed_without_a_chmod() {
        let p = Planted::new();
        if !crate::unique_mount_ids() {
            return;
        }
        let base = p.tmp.path().join("base");
        for name in ["t", "u"] {
            fs::create_dir(base.join(name)).expect("dir");
            fs::write(base.join(name).join("f"), "x").expect("file");
        }
        symlink(p.outside(), base.join("t/l")).expect("link");
        symlink(p.outside(), base.join("top")).expect("link");
        assert!(p.dir.is_flat("t", 2).expect("flat"));
        p.dir.remove_flat("t", 2).expect("remove");
        assert!(!base.join("t").exists());
        assert!(!p.dir.is_flat("t", 2).expect("nothing there"));
        p.dir.remove_flat("t", 2).expect("nothing there");
        assert!(p.dir.remove_flat("top", 9).is_err(), "a link in its place");
        p.untouched();
        fs::set_permissions(base.join("u"), fs::Permissions::from_mode(0o500)).expect("close");
        let removed = p.dir.remove_flat("u", 9);
        // Root may write to it all the same.
        assert!(removed.is_ok() || mode(&base.join("u")) == 0o500);
        if removed.is_err() {
            fs::set_permissions(base.join("u"), fs::Permissions::from_mode(0o700)).expect("open");
        }
    }

    /// A tree one folder over the cap is refused with `too_deep`; the folders emptied before the
    /// refusal are gone, the ones below it are still there.
    #[test]
    fn remove_refuses_a_tree_over_the_cap() {
        let (tmp, dir) = base();
        let deep = tmp.path().join("d/1/2/3");
        fs::create_dir_all(&deep).expect("dirs");
        fs::write(deep.join("f"), "x").expect("file");
        // d is level 0, "3" level 3, "f" level 4.
        let e = dir.remove(Path::new("d"), 3).expect_err("too deep");
        assert!(e.to_string().contains("3 folders deep"), "{e}");
        assert!(deep.join("f").exists(), "nothing below the cap is touched");
        dir.remove(Path::new("d"), 4).expect("at the cap");
        assert!(!tmp.path().join("d").exists());
    }

    /// Modes are kept (a read-only folder too), a link is made again as a link with the same
    /// target, and replacing a link at the destination never follows it.
    #[test]
    fn a_copy_keeps_modes_and_links_as_links() {
        let p = Planted::new();
        let base = p.tmp.path().join("base");
        fs::create_dir_all(base.join("t/ro")).expect("dirs");
        fs::write(base.join("t/ro/f"), "x").expect("file");
        fs::set_permissions(base.join("t/ro/f"), fs::Permissions::from_mode(0o640)).expect("m");
        symlink("../drive_c", base.join("t/c:")).expect("link");
        symlink(p.outside(), base.join("t/out")).expect("link");
        fs::set_permissions(base.join("t/ro"), fs::Permissions::from_mode(0o555)).expect("ro");
        // A link where the copy goes (and where a file of it goes): replaced, not followed.
        fs::create_dir_all(base.join("c")).expect("dst");
        symlink(p.outside(), base.join("c/ro")).expect("link");
        assert!(p
            .dir
            .copy(Path::new("t"), &p.dir, Path::new("c"), 8)
            .expect("copy"));
        assert_eq!(fs::read_to_string(base.join("c/ro/f")).expect("read"), "x");
        assert_eq!(mode(&base.join("c/ro")), 0o555);
        assert_eq!(mode(&base.join("c/ro/f")), 0o640);
        assert!(is_link(&base.join("c/c:")));
        assert_eq!(
            fs::read_link(base.join("c/c:")).expect("link"),
            Path::new("../drive_c")
        );
        assert_eq!(
            fs::read_link(base.join("c/out")).expect("link"),
            p.outside()
        );
        p.untouched();
        p.dir.remove(Path::new("c"), 8).expect("remove");
        p.dir.remove(Path::new("t"), 8).expect("remove");
        p.untouched();
    }

    /// A link moves as the link (its target untouched); a link among the folders of either path
    /// is refused, and nothing behind it is touched (RUY-1019).
    #[test]
    fn rename_moves_a_link_as_a_link_and_never_passes_one() {
        let p = Planted::new();
        let base = p.tmp.path().join("base");
        symlink(p.outside(), base.join("l")).expect("link");
        p.dir
            .rename(Path::new("l"), &p.dir, Path::new("kept/l"))
            .expect("move the link");
        assert!(is_link(&base.join("kept/l")));
        assert_eq!(
            fs::read_link(base.join("kept/l")).expect("link"),
            p.outside()
        );
        p.untouched();
        p.link("via");
        fs::create_dir_all(base.join("src")).expect("src");
        fs::write(base.join("src/f"), "mine").expect("file");
        let e = p
            .dir
            .rename(Path::new("via/f"), &p.dir, Path::new("x"))
            .expect_err("a link before the source");
        assert!(NotFollowed::is(&e), "{e}");
        let e = p
            .dir
            .rename(Path::new("src/f"), &p.dir, Path::new("via/b/f"))
            .expect_err("a link before the destination");
        assert!(NotFollowed::is(&e), "{e}");
        assert!(base.join("src/f").exists(), "the source stays");
        p.untouched();
    }

    /// A folder's and a file's mode are set on the entry itself; a folder closed to its owner is
    /// opened up first; a link is refused and its target keeps its mode (RUY-1019).
    #[test]
    fn set_mode_sets_a_folder_or_a_file_and_refuses_a_link() {
        let p = Planted::new();
        let base = p.tmp.path().join("base");
        fs::create_dir_all(base.join("d/e")).expect("dirs");
        fs::write(base.join("d/f"), "x").expect("file");
        p.dir.set_mode(Path::new("d/f"), 0o700).expect("file");
        assert_eq!(mode(&base.join("d/f")), 0o700);
        p.dir.set_mode(Path::new("d/e"), 0o500).expect("folder");
        assert_eq!(mode(&base.join("d/e")), 0o500);
        fs::set_permissions(base.join("d/e"), fs::Permissions::from_mode(0o000)).expect("close");
        p.dir
            .set_mode(Path::new("d/e"), 0o700)
            .expect("a closed folder");
        assert_eq!(mode(&base.join("d/e")), 0o700);
        p.dir.set_mode(Path::new(""), 0o700).expect("the base");
        symlink(p.outside().join("b"), base.join("d/l")).expect("link");
        let e = p.dir.set_mode(Path::new("d/l"), 0o777).expect_err("a link");
        assert!(NotFollowed::is(&e), "{e}");
        p.link("m");
        let e = p
            .dir
            .set_mode(Path::new("m/b"), 0o777)
            .expect_err("a link on the way");
        assert!(NotFollowed::is(&e), "{e}");
        assert_eq!(
            p.dir
                .set_mode(Path::new("none"), 0o700)
                .expect_err("missing")
                .kind(),
            io::ErrorKind::NotFound
        );
        p.untouched();
    }

    /// A link's target is read as written; a file is not a link; a link on the way is refused.
    #[test]
    fn read_link_reads_the_target_and_never_follows() {
        let p = Planted::new();
        let base = p.tmp.path().join("base");
        fs::create_dir(base.join("d")).expect("dir");
        symlink("/app/payload/x", base.join("d/l")).expect("link");
        fs::write(base.join("d/f"), "x").expect("file");
        assert_eq!(
            p.dir.read_link(Path::new("d/l")).expect("link"),
            Path::new("/app/payload/x")
        );
        assert!(p.dir.read_link(Path::new("d/f")).is_err(), "a file");
        p.link("m");
        let e = p
            .dir
            .read_link(Path::new("m/b"))
            .expect_err("a link on the way");
        assert!(NotFollowed::is(&e), "{e}");
    }

    /// A file bigger than one read buffer is copied whole with its mode, whether the file system
    /// shares it with a reflink (btrfs, XFS) or the copy falls back to bytes (ext4, tmpfs).
    #[test]
    fn a_copied_file_has_every_byte_by_reflink_or_by_copy() {
        let (tmp, dir) = base();
        let bytes: Vec<u8> = (0..3 * 1024 * 1024 + 7).map(|i| (i % 251) as u8).collect();
        fs::write(tmp.path().join("big"), &bytes).expect("file");
        fs::set_permissions(tmp.path().join("big"), fs::Permissions::from_mode(0o750)).expect("m");
        assert!(dir
            .copy(Path::new("big"), &dir, Path::new("c/big"), 8)
            .expect("copy"));
        assert_eq!(fs::read(tmp.path().join("c/big")).expect("read"), bytes);
        assert_eq!(mode(&tmp.path().join("c/big")), 0o750);
        // Another file system where there is one (tmpfs at /dev/shm): `FICLONE` answers `EXDEV`
        // and the byte copy brings the same bytes.
        if !Path::new("/dev/shm").is_dir() {
            return;
        }
        let here = tempfile::tempdir_in("/dev/shm").expect("tmp");
        let to = Dir::open(here.path()).expect("open");
        assert!(dir
            .copy(Path::new("big"), &to, Path::new("big"), 8)
            .expect("copy"));
        assert_eq!(fs::read(here.path().join("big")).expect("read"), bytes);
    }

    /// `Dir::open_file_on_mount` and the fd door's `Dir::open_entry_on_mount` (RUY-1344).
    mod on_mount;
}

#[test]
fn plain_file_names() {
    for ok in [
        "a",
        "Game (USA).nes",
        "a..b",
        "my controls.JSON",
        &"x".repeat(MAX_FILE_NAME),
    ] {
        assert!(valid_file_name(ok), "{ok:?}");
    }
    let long = "x".repeat(MAX_FILE_NAME + 1);
    for bad in [
        "", ".", "..", ".hidden", "../x", "a/b", "a\\b", "a\0b", "a\nb", "a\u{7f}b", &long,
    ] {
        assert!(!valid_file_name(bad), "{bad:?}");
    }
}

/// A folder opened for search only is the start of a walk to the folders below it (RUY-1384:
/// ruya-gamedata on /run/media/ruya-shell, which it may search but not list).
#[test]
fn a_search_only_folder_walks_to_a_child() {
    let tmp = tempfile::tempdir().expect("tmp");
    fs::create_dir_all(tmp.path().join("STICK/roms")).expect("mkdir");
    let media = Dir::open_search(tmp.path()).expect("open for search");
    let stick = media.walk(Path::new("STICK")).expect("walk");
    assert_eq!(
        stick.kind(Path::new("roms")).expect("kind"),
        Some(Kind::Dir)
    );
    assert!(media.walk(Path::new("../STICK")).is_err());
    assert!(media.walk(Path::new("missing")).is_err());
}

/// `Dir::copy_file` (RUY-2207): one file into a new one, never over something, at most `limit` bytes
/// where they are copied one by one.
#[test]
fn copy_file_makes_a_new_file_and_never_replaces_one() {
    let (tmp, dir) = base();
    fs::write(tmp.path().join("a"), "bytes").expect("file");
    dir.copy_file(Path::new("a"), &dir, Path::new("x/y/b"), 5)
        .expect("copy");
    assert_eq!(fs::read(tmp.path().join("x/y/b")).expect("read"), b"bytes");
    let again = dir.copy_file(Path::new("a"), &dir, Path::new("x/y/b"), 5);
    assert_eq!(
        again.expect_err("there").kind(),
        io::ErrorKind::AlreadyExists
    );
    let missing = dir.copy_file(Path::new("none"), &dir, Path::new("c"), 5);
    assert_eq!(missing.expect_err("none").kind(), io::ErrorKind::NotFound);
    assert!(!tmp.path().join("c").exists());
    fs::create_dir(tmp.path().join("folder")).expect("mkdir");
    assert!(dir
        .copy_file(Path::new("folder"), &dir, Path::new("d"), 5)
        .is_err());
}

#[test]
fn a_byte_copy_ends_at_the_limit() {
    let (tmp, dir) = base();
    fs::write(tmp.path().join("a"), "bytes").expect("file");
    // Another file system, so that no reflink answers first: /dev/shm on Linux, none elsewhere.
    let shm = Path::new("/dev/shm");
    let other = if cfg!(target_os = "linux") && shm.is_dir() {
        tempfile::tempdir_in(shm).expect("tmp")
    } else {
        tempfile::tempdir().expect("tmp")
    };
    let to = Dir::open(other.path()).expect("open");
    let err = dir
        .copy_file(Path::new("a"), &to, Path::new("b"), 4)
        .expect_err("5 bytes are over 4");
    assert_eq!(err.kind(), io::ErrorKind::InvalidData);
    dir.copy_file(Path::new("a"), &to, Path::new("c"), 5)
        .expect("5 bytes are 5");
}

#[test]
fn the_file_system_is_flushed_and_its_space_is_told_or_unknown() {
    let (_tmp, dir) = base();
    dir.sync_file_system().expect("syncfs");
    let space = dir.space();
    assert_eq!(space.is_ok(), cfg!(target_os = "linux"), "{space:?}");
    if let Ok(space) = space {
        assert!(space.size >= space.free && space.size > 0, "{space:?}");
        assert!(
            space.block >= 512 && space.size % space.block == 0,
            "{space:?}"
        );
    }
}

/// What was flushed and dropped is read again whole. That it comes from the disk is a VM's to see.
#[test]
fn a_dropped_file_reads_the_same() {
    let (tmp, _dir) = base();
    let path = tmp.path().join("a");
    fs::write(&path, "bytes").expect("file");
    let file = fs::OpenOptions::new()
        .write(true)
        .open(&path)
        .expect("open");
    file.sync_all().expect("sync");
    crate::drop_cached(&file).expect("drop");
    assert_eq!(fs::read(&path).expect("read"), b"bytes");
}

#[test]
fn a_text_is_read_whole_or_the_error_names_the_file() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("list.toml");
    assert!(read_text(&path, 8).unwrap_err().contains("list.toml"));
    std::fs::write(&path, "a = \"é\"").unwrap();
    assert_eq!(read_text(&path, 8).unwrap(), "a = \"é\"");
    assert!(read_text(&path, 7).unwrap_err().contains("list.toml"));
    std::fs::write(&path, b"\xff").unwrap();
    assert!(read_text(&path, 8).unwrap_err().ends_with("not UTF-8"));
}

#[test]
fn a_file_moved_aside_is_kept_whole_under_a_name_that_says_what_it_was() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("p1.json");
    assert!(crate::move_aside(&path).is_err(), "not there");
    std::fs::write(&path, "garbled").unwrap();
    let aside = crate::move_aside(&path).unwrap();
    assert!(!path.exists());
    assert_eq!(std::fs::read(&aside).unwrap(), b"garbled");
    let name = aside.file_name().unwrap().to_str().unwrap();
    let time = name.strip_prefix("p1.json.corrupt-").expect(name);
    assert!(time.parse::<u64>().is_ok(), "{name}");
}

/// The copies kept of `ledger.tsv` in `dir` with their texts, by name.
fn copies(dir: &Path) -> Vec<(String, String)> {
    let mut found: Vec<(String, String)> = std::fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap())
        .map(|e| (e.file_name().into_string().unwrap(), e.path()))
        .filter_map(|(name, path)| {
            let time = name.strip_prefix("ledger.tsv.corrupt-")?;
            Some((time.to_owned(), std::fs::read_to_string(path).unwrap()))
        })
        .collect();
    found.sort();
    found
}

fn copy(time: &str, text: &str) -> (String, String) {
    (time.to_owned(), text.to_owned())
}

#[test]
fn the_newest_copies_of_a_file_are_kept_and_none_replaces_another() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("ledger.tsv");
    let other = dir.path().join("open.tsv.corrupt-1");
    std::fs::write(&other, "another file's").unwrap();
    let set_aside = |text: &str, secs| {
        std::fs::write(&path, text).unwrap();
        crate::move_aside_at(&path, secs).unwrap();
    };
    set_aside("1", 100);
    set_aside("2", 100);
    assert_eq!(copies(dir.path()), [copy("100", "1"), copy("100-1", "2")]);
    set_aside("3", 200);
    set_aside("4", 300);
    assert_eq!(
        copies(dir.path()),
        [copy("100-1", "2"), copy("200", "3"), copy("300", "4")],
        "the newest MAX_ASIDE"
    );
    // A clock before NTP: what was just moved is still the newest.
    set_aside("5", 50);
    set_aside("6", 40);
    assert_eq!(
        copies(dir.path()),
        [copy("300", "4"), copy("300-1", "5"), copy("300-2", "6")]
    );
    assert!(other.exists());
}

#[test]
fn a_temporary_file_that_cannot_be_filled_is_removed() {
    let tmp = tempfile::tempdir().expect("dir");
    let dir = Dir::open(tmp.path()).expect("open");
    let name = std::ffi::OsStr::new("state.tmp");
    let full = dir.write_temp(name, 0o600, |f| {
        std::io::Write::write_all(f, b"half")?;
        Err(std::io::Error::other("full"))
    });
    assert!(full.is_err());
    assert!(!tmp.path().join("state.tmp").exists());
}
