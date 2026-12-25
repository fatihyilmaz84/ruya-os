//! `Dir::open_file_on_mount` and `Dir::open_entry_on_mount`, the walk they share (ADR-048 A10 point 1,
//! RUY-1344): every case asserts the exact error.
//! These run on Linux only (CI and the lead's WSL run): the Windows host type-checks them.
//!
//! Linux before 6.8 reports no unique mount id: there every open is refused (`Unsupported`), and
//! [`checked`] asserts that instead of the case.

use super::super::*;
use super::{mkfifo, within_a_second};
use std::os::unix::fs::{symlink, FileTypeExt as _};

/// `Some(r)` on a kernel with unique mount ids; else the refusal is asserted and `None` ends the
/// case.
fn checked(r: io::Result<File>) -> Option<io::Result<File>> {
    if unique_mount_ids() {
        return Some(r);
    }
    let err = r.map(drop).expect_err("refused without unique mount ids");
    assert_eq!(err.kind(), io::ErrorKind::Unsupported, "{err}");
    None
}

fn text(mut file: File) -> String {
    let mut s = String::new();
    file.read_to_string(&mut s).expect("read");
    s
}

/// `<tmp>/view/a/b/f` ("in") and `<tmp>/outside/b/f` ("secret"), and the view opened.
fn view() -> (tempfile::TempDir, Dir) {
    let tmp = tempfile::tempdir().expect("tmp");
    fs::create_dir_all(tmp.path().join("view/a/b")).expect("dirs");
    fs::create_dir_all(tmp.path().join("outside/b")).expect("dirs");
    fs::write(tmp.path().join("view/a/b/f"), "in").expect("file");
    fs::write(tmp.path().join("outside/b/f"), "secret").expect("file");
    let dir = Dir::open(&tmp.path().join("view")).expect("open");
    (tmp, dir)
}

#[test]
fn a_file_below_the_folder_opens() {
    let (_tmp, dir) = view();
    let Some(r) = checked(dir.open_file_on_mount(Path::new("a/b/f"))) else {
        return;
    };
    assert_eq!(text(r.expect("opened")), "in");
}

/// Refused by the names alone, before any open: each would name something that does not exist,
/// so an open would have said `NotFound`.
#[test]
fn only_plain_names_are_walked() {
    let (_tmp, dir) = view();
    for rel in [
        "",
        "..",
        "../outside/b/f",
        "a/../a/b/f",
        ".",
        "./a/b/f",
        "a/./b/f",
        "a//b/f",
        "a/b/f/",
        "/etc/passwd",
        "/",
    ] {
        let err = dir
            .open_file_on_mount(Path::new(rel))
            .map(drop)
            .expect_err(rel);
        assert_eq!(err.kind(), io::ErrorKind::InvalidInput, "{rel}: {err}");
        assert!(
            err.to_string().ends_with(": not a path of plain names"),
            "{rel}: {err}"
        );
    }
}

/// A link among the folders, to a folder inside the folder and to one outside it, is not followed.
#[test]
fn a_link_in_the_middle_is_not_followed() {
    let (tmp, dir) = view();
    symlink("a", tmp.path().join("view/alias")).expect("link");
    symlink("../outside", tmp.path().join("view/out")).expect("link");
    for rel in ["alias/b/f", "out/b/f"] {
        let Some(r) = checked(dir.open_file_on_mount(Path::new(rel))) else {
            return;
        };
        let err = r.map(drop).expect_err(rel);
        assert!(NotFollowed::is(&err), "{rel}: {err}");
    }
}

#[test]
fn a_link_at_the_end_is_not_followed() {
    let (tmp, dir) = view();
    symlink("f", tmp.path().join("view/a/b/link")).expect("link");
    let Some(r) = checked(dir.open_file_on_mount(Path::new("a/b/link"))) else {
        return;
    };
    let err = r.map(drop).expect_err("a link");
    assert!(NotFollowed::is(&err), "{err}");
}

#[test]
fn a_file_where_a_folder_belongs_is_not_a_folder() {
    let (_tmp, dir) = view();
    let Some(r) = checked(dir.open_file_on_mount(Path::new("a/b/f/g"))) else {
        return;
    };
    let err = r.map(drop).expect_err("not a folder");
    assert!(err.to_string().ends_with("f is not a folder"), "{err}");
}

/// The file open refuses what is no regular file, and a FIFO without blocking.
#[test]
fn a_fifo_or_a_folder_at_the_end_is_no_file() {
    let (tmp, _dir) = view();
    mkfifo(&tmp.path().join("view/a/b/fifo"));
    for rel in ["a/b/fifo", "a/b"] {
        let base = tmp.path().join("view");
        let r = within_a_second(move || {
            Dir::open(&base)
                .expect("open")
                .open_file_on_mount(Path::new(rel))
        });
        let Some(r) = checked(r) else {
            return;
        };
        let err = r.map(drop).expect_err(rel);
        assert_eq!(err.kind(), io::ErrorKind::InvalidInput, "{rel}: {err}");
        let what = format!("{rel} is not a regular file");
        assert!(err.to_string().ends_with(&what), "{err}");
    }
}

/// `open_entry_on_mount` opens the last name whatever it is: a FIFO without blocking, a folder
/// read-only. What may leave is the caller's rule on the handle.
#[test]
fn a_fifo_or_a_folder_at_the_end_opens_for_the_callers_rule() {
    let (tmp, _dir) = view();
    mkfifo(&tmp.path().join("view/a/b/fifo"));
    let base = tmp.path().join("view");
    let r = within_a_second(move || {
        Dir::open(&base)
            .expect("open")
            .open_entry_on_mount(Path::new("a/b/fifo"))
    });
    let Some(r) = checked(r) else {
        return;
    };
    let fifo = r.expect("a FIFO opens");
    assert!(fifo.metadata().expect("meta").file_type().is_fifo());
    let (_tmp2, dir) = view();
    let folder = dir
        .open_entry_on_mount(Path::new("a/b"))
        .expect("a folder opens");
    assert!(folder.metadata().expect("meta").is_dir());
}

/// A hard link is a file on this mount and opens: the open does not prevent hard links (the
/// caller's rule decides on its owner and mode; `fs.protected_hardlinks` and the 0700 folders keep
/// others from making one).
#[test]
fn a_hard_link_opens_as_the_file() {
    let (tmp, dir) = view();
    fs::hard_link(
        tmp.path().join("outside/b/f"),
        tmp.path().join("view/a/b/h"),
    )
    .expect("link");
    let Some(r) = checked(dir.open_file_on_mount(Path::new("a/b/h"))) else {
        return;
    };
    assert_eq!(text(r.expect("opened")), "secret");
}

/// `/proc` is its own mount below `/`: a folder on it is refused, and so is a last name that is
/// on it (the member's own descriptor is checked too).
#[test]
fn another_mount_is_not_crossed() {
    let root = Dir::open(Path::new("/")).expect("open /");
    for (rel, at) in [("proc/version", "proc"), ("proc", "proc")] {
        let Some(r) = checked(root.open_file_on_mount(Path::new(rel))) else {
            return;
        };
        let err = r.map(drop).expect_err(rel);
        let other = OtherMount::of(&err).unwrap_or_else(|| panic!("{rel}: {err}"));
        assert_eq!(other.rel, Path::new(at), "{rel}");
        assert_ne!(other.mount, other.root, "{rel}");
        assert!(
            err.to_string().contains("proc is on another mount"),
            "{err}"
        );
    }
}

/// A folder not opened yet that is swapped for a link (here between the first and the second
/// step) is a link when its turn comes: refused, nothing outside opened.
#[test]
fn a_folder_swapped_for_a_link_before_its_step_is_refused() {
    let (tmp, dir) = view();
    let view = tmp.path().join("view");
    let mut swapped = false;
    let r = dir.open_on_mount(Path::new("a/b/f"), &mut |at| {
        if at == Path::new("a") {
            fs::rename(view.join("a/b"), view.join("a/b-old")).expect("move");
            symlink("../../outside/b", view.join("a/b")).expect("link");
            swapped = true;
        }
    });
    let Some(r) = checked(r) else {
        return;
    };
    assert!(swapped, "the hook ran after the first step");
    let err = r.map(drop).expect_err("swapped");
    assert!(NotFollowed::is(&err), "{err}");
}

/// A folder already open that is swapped for a link redirects nothing: the walk goes on from
/// the handle, so the file opened is the one in the folder that was opened.
#[test]
fn a_folder_swapped_after_its_step_redirects_nothing() {
    let (tmp, dir) = view();
    let view = tmp.path().join("view");
    let r = dir.open_on_mount(Path::new("a/b/f"), &mut |at| {
        if at == Path::new("a/b") {
            fs::rename(view.join("a"), view.join("a-old")).expect("move");
            symlink("../outside", view.join("a")).expect("link");
        }
    });
    let Some(r) = checked(r) else {
        return;
    };
    assert_eq!(text(r.expect("opened")), "in");
}

#[test]
fn the_read_flags_are_the_adrs() {
    use rustix::fs::OFlags;
    assert_eq!(
        crate::imp::read_flags(),
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::NOCTTY | OFlags::CLOEXEC
    );
}

/// [`Dir::walk_on_mount`]: a folder on another mount is refused at the first step (`/proc`) and at a
/// later one (`/sys/fs/cgroup`, `/sys/fs` being on the mount it starts from); below neither is walked.
#[test]
fn a_walk_does_not_cross_into_another_mount() {
    let (_tmp, dir) = view();
    if !unique_mount_ids() {
        let err = dir.walk_on_mount(Path::new("a")).map(drop).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::Unsupported, "{err}");
        return;
    }
    let there = dir.walk_on_mount(Path::new("a/b")).expect("on the mount");
    assert_eq!(there.read(Path::new("f"), 9).expect("read"), b"in");
    for (base, rel, at) in [
        ("/", "proc/self", "proc"),
        ("/sys", "fs/cgroup", "fs/cgroup"),
    ] {
        let base = Dir::open(Path::new(base)).expect("open");
        assert!(base.walk(Path::new(rel)).is_ok() || rel == "proc/self");
        let err = base.walk_on_mount(Path::new(rel)).map(drop).expect_err(rel);
        let other = OtherMount::of(&err).expect(rel);
        assert_eq!(other.rel, Path::new(at), "{err}");
    }
}

/// [`Dir::make_dirs_on_mount`]: the missing folders are made, and none is asked for in a folder that
/// is another mount (`/proc` takes none: its own error would be another one).
#[test]
fn folders_are_not_made_on_another_mount() {
    let (_tmp, dir) = view();
    if !unique_mount_ids() {
        return;
    }
    let made = dir.make_dirs_on_mount(Path::new("a/new/er")).expect("made");
    made.write(Path::new("f"), b"x").expect("written");
    let read = dir.read(Path::new("a/new/er/f"), 9).expect("read");
    assert_eq!(read, b"x");
    let root = Dir::open(Path::new("/")).expect("open");
    let err = root
        .make_dirs_on_mount(Path::new("proc/ruya-none"))
        .map(drop)
        .expect_err("another mount");
    let other = OtherMount::of(&err).expect("another mount");
    assert_eq!(other.rel, Path::new("proc"), "{err}");
}

/// [`Dir::remove_flat`] and [`Dir::is_flat`]: a folder that is another mount is refused.
#[test]
fn a_flat_folder_on_another_mount_is_refused() {
    if !unique_mount_ids() {
        return;
    }
    let root = Dir::open(Path::new("/")).expect("open");
    // Asked alone: a removal of /proc must not even be tried here.
    let err = root.is_flat("proc", usize::MAX).expect_err("another mount");
    let other = OtherMount::of(&err).expect("another mount");
    assert_eq!(other.rel, Path::new("proc"), "{err}");
}
