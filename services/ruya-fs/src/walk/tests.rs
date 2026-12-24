use super::*;
use std::cell::Cell;
use std::collections::{BTreeMap, HashSet};
use std::ffi::OsString;
use std::fs;
use std::sync::Mutex;

/// The limits the tests walk with unless one is the point.
const LIMITS: Limits = Limits {
    depth: 6,
    entries: 1000,
    time: Duration::from_secs(10),
};

fn meta(kind: Kind, dev: u64, ino: u64, links: u64) -> Meta {
    Meta {
        kind,
        bytes: 10,
        size: 10,
        dev,
        ino,
        links,
        modified: 0,
        changed: 0,
    }
}

/// An in-memory tree. Paths are relative to the root `""`, written as `a/b`.
#[derive(Default)]
struct Tree {
    nodes: BTreeMap<String, Meta>,
    unreadable: HashSet<String>,
    /// Folders whose listing ends in an error.
    cut: HashSet<String>,
    listed: Mutex<Vec<String>>,
}

impl Tree {
    fn new() -> Self {
        let mut tree = Tree::default();
        tree.nodes.insert(String::new(), meta(Kind::Dir, 1, 1, 1));
        tree
    }

    /// `path` with the folders above it that are not there yet.
    fn add(mut self, path: &str, meta: Meta) -> Self {
        let mut above = parent_of(path);
        while !above.is_empty() {
            let ino = 100 + self.nodes.len() as u64;
            self.nodes.entry(above.to_owned()).or_insert(Meta {
                kind: Kind::Dir,
                bytes: 10,
                size: 10,
                dev: 1,
                ino,
                links: 1,
                modified: 0,
                changed: 0,
            });
            above = parent_of(above);
        }
        self.nodes.insert(path.to_owned(), meta);
        self
    }

    fn dir(self, path: &str) -> Self {
        let ino = 100 + self.nodes.len() as u64;
        self.add(path, meta(Kind::Dir, 1, ino, 1))
    }

    fn file(self, path: &str) -> Self {
        let ino = 100 + self.nodes.len() as u64;
        self.add(path, meta(Kind::File, 1, ino, 1))
    }

    fn unreadable(mut self, path: &str) -> Self {
        self.unreadable.insert(path.to_owned());
        self.dir(path)
    }

    fn listed(&self) -> Vec<String> {
        self.listed.lock().expect("lock").clone()
    }
}

fn parent_of(path: &str) -> &str {
    path.rsplit_once('/').map_or("", |(parent, _)| parent)
}

impl ScanSource for Tree {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        self.listed.lock().expect("lock").push(dir.to_owned());
        if self.unreadable.contains(dir) {
            return Err("Permission denied (os error 13)".to_owned());
        }
        let names = self
            .nodes
            .keys()
            .filter(|k| !k.is_empty() && parent_of(k) == dir)
            .map(|k| Ok(OsString::from(k.rsplit('/').next().unwrap_or(k))));
        let error = self.cut.contains(dir).then(|| Err(io::Error::other("EIO")));
        Ok(list_capped(names.chain(error), max, stop))
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        self.nodes
            .get(path)
            .copied()
            .ok_or_else(|| "No such file or directory (os error 2)".to_owned())
    }
}

fn seen_with(
    tree: &Tree,
    limits: &Limits,
    now: &dyn Fn() -> Duration,
    cancel: &AtomicBool,
) -> (Result<Outcome, String>, Vec<String>) {
    let mut seen = Vec::new();
    let out = walk(tree, now, "", limits, cancel, &mut |rel, _| {
        seen.push(rel.join("/"));
    });
    seen.sort();
    (out, seen)
}

fn walked(tree: &Tree, limits: &Limits) -> (Outcome, Vec<String>) {
    let (out, seen) = seen_with(tree, limits, &|| Duration::ZERO, &AtomicBool::new(false));
    (out.expect("the root is readable"), seen)
}

#[test]
fn every_entry_is_visited_once_with_its_path_from_the_root() {
    let tree = Tree::new().dir("a").dir("a/b").file("a/b/f").file("g");
    let (out, seen) = walked(&tree, &LIMITS);
    assert_eq!(seen, ["a", "a/b", "a/b/f", "g"]);
    assert!(!out.partial && !out.cancelled);
    assert_eq!(out.unreadable, None);
    assert_eq!(
        out.root,
        meta(Kind::Dir, 1, 1, 1),
        "the root is not visited"
    );
}

#[test]
fn the_depth_bound_is_a_parameter_and_gives_partial() {
    let tree = Tree::new().file("a/b/c/f");
    let shallow = Limits { depth: 1, ..LIMITS };
    let (out, seen) = walked(&tree, &shallow);
    // Level 0 is listed and level 1; the directory at level 2 is seen but never listed.
    assert_eq!(seen, ["a", "a/b"]);
    assert!(out.partial);
    assert!(
        !tree.listed().iter().any(|d| d == "a/b"),
        "{:?}",
        tree.listed()
    );
    let deep = Limits { depth: 3, ..LIMITS };
    let (out, seen) = walked(&tree, &deep);
    assert_eq!(seen, ["a", "a/b", "a/b/c", "a/b/c/f"]);
    assert!(!out.partial);
}

#[test]
fn the_entry_bound_is_a_parameter_and_gives_partial() {
    let mut tree = Tree::new();
    for i in 0..10 {
        tree = tree.file(&format!("f{i}"));
    }
    let five = Limits {
        entries: 5,
        ..LIMITS
    };
    let (out, seen) = walked(&tree, &five);
    assert_eq!(seen.len(), 5);
    assert!(out.partial);
    let ten = Limits {
        entries: 10,
        ..LIMITS
    };
    let (out, seen) = walked(&tree, &ten);
    assert_eq!(seen.len(), 10);
    assert!(!out.partial);
}

#[test]
fn a_directory_is_never_listed_past_the_entry_bound() {
    let mut tree = Tree::new();
    for i in 0..500 {
        tree = tree.file(&format!("f{i}"));
    }
    let limits = Limits {
        entries: 100,
        ..LIMITS
    };
    struct Counting<'a>(&'a Tree, Mutex<usize>);
    impl ScanSource for Counting<'_> {
        fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
            let listing = self.0.list(dir, max, stop)?;
            let mut most = self.1.lock().expect("lock");
            *most = (*most).max(listing.names.len());
            Ok(listing)
        }
        fn stat(&self, path: &str) -> Result<Meta, String> {
            self.0.stat(path)
        }
    }
    let counting = Counting(&tree, Mutex::new(0));
    let out = walk(
        &counting,
        &|| Duration::ZERO,
        "",
        &limits,
        &AtomicBool::new(false),
        &mut |_, _| {},
    )
    .expect("walk");
    assert!(out.partial);
    assert!(*counting.1.lock().expect("lock") <= 101);
}

#[test]
fn the_clock_bound_is_a_parameter_and_gives_partial() {
    let mut tree = Tree::new();
    for d in ["a", "b", "c", "d", "e"] {
        tree = tree.dir(d).file(&format!("{d}/x"));
    }
    // Every look at the clock is one second later.
    let ticks = Cell::new(0u64);
    let clock = || {
        ticks.set(ticks.get() + 1);
        Duration::from_secs(ticks.get())
    };
    let limits = Limits {
        time: Duration::from_secs(3),
        ..LIMITS
    };
    let (out, _) = seen_with(&tree, &limits, &clock, &AtomicBool::new(false));
    let out = out.expect("walk");
    assert!(out.partial && !out.cancelled);
    assert!(tree.listed().len() < 6, "{:?}", tree.listed());
}

#[test]
fn a_cancel_before_the_first_directory_reads_nothing() {
    let tree = Tree::new().file("a").file("b");
    let (out, seen) = seen_with(&tree, &LIMITS, &|| Duration::ZERO, &AtomicBool::new(true));
    let out = out.expect("walk");
    assert!(out.cancelled && out.partial);
    assert!(seen.is_empty());
    assert!(tree.listed().is_empty());
}

#[test]
fn a_cancel_while_a_directory_is_listed_is_still_reported() {
    let mut tree = Tree::new();
    for i in 0..1000 {
        tree = tree.file(&format!("f{i}"));
    }
    struct Raising<'a>(&'a Tree, &'a AtomicBool);
    impl ScanSource for Raising<'_> {
        fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
            self.1.store(true, Ordering::Relaxed);
            self.0.list(dir, max, stop)
        }
        fn stat(&self, path: &str) -> Result<Meta, String> {
            self.0.stat(path)
        }
    }
    let cancel = AtomicBool::new(false);
    let out = walk(
        &Raising(&tree, &cancel),
        &|| Duration::ZERO,
        "",
        &LIMITS,
        &cancel,
        &mut |_, _| {},
    )
    .expect("walk");
    assert!(out.cancelled && out.partial);
}

#[test]
fn a_link_is_visited_and_never_entered() {
    let tree = Tree::new()
        .add("shortcut", meta(Kind::Link, 1, 5, 1))
        .file("shortcut/inside");
    let (out, seen) = walked(&tree, &LIMITS);
    assert_eq!(seen, ["shortcut"]);
    assert!(!out.partial);
    assert!(
        !tree.listed().iter().any(|d| d == "shortcut"),
        "followed a link: {:?}",
        tree.listed()
    );
}

#[test]
fn another_device_is_not_entered_or_visited() {
    let tree = Tree::new()
        .dir("a")
        .add("usb", meta(Kind::Dir, 2, 7, 1))
        .add("usb/inside", meta(Kind::File, 2, 8, 1));
    let (out, seen) = walked(&tree, &LIMITS);
    assert_eq!(seen, ["a"]);
    assert!(!out.partial);
    assert!(!tree.listed().iter().any(|d| d == "usb"));
}

#[test]
fn a_hard_linked_file_is_visited_once() {
    let tree = Tree::new()
        .add("a.bin", meta(Kind::File, 1, 42, 2))
        .add("b.bin", meta(Kind::File, 1, 42, 2))
        .add("c.bin", meta(Kind::File, 1, 43, 1))
        .add("d.bin", meta(Kind::File, 1, 43, 1));
    let (_, seen) = walked(&tree, &LIMITS);
    // The two plain files are different entries even when the numbers agree.
    assert_eq!(seen.len(), 3, "{seen:?}");
}

#[test]
fn the_first_unreadable_directory_is_reported_and_gives_partial() {
    let tree = Tree::new()
        .file("ok")
        .unreadable("first")
        .unreadable("second")
        .file("other/f");
    let (out, seen) = walked(&tree, &LIMITS);
    assert!(out.partial);
    let first = out.unreadable.expect("one is reported");
    assert!(
        ["first", "second"].contains(&first.rel.join("/").as_str()),
        "{first:?}"
    );
    assert!(first.error.contains("Permission denied"), "{first:?}");
    assert!(seen.contains(&"other/f".to_owned()), "the rest is walked");
}

#[test]
fn an_unreadable_or_non_directory_root_is_the_error() {
    let tree = Tree::new().unreadable("").file("a");
    let err = walk(
        &tree,
        &|| Duration::ZERO,
        "",
        &LIMITS,
        &AtomicBool::new(false),
        &mut |_, _| {},
    )
    .expect_err("unreadable");
    assert!(err.contains("Permission denied"), "{err}");
    let gone = walk(
        &Tree::new(),
        &|| Duration::ZERO,
        "nothing",
        &LIMITS,
        &AtomicBool::new(false),
        &mut |_, _| {},
    );
    assert!(gone.is_err());
    let file = walk(
        &Tree::new().file("f"),
        &|| Duration::ZERO,
        "f",
        &LIMITS,
        &AtomicBool::new(false),
        &mut |_, _| {},
    )
    .expect_err("a file");
    assert!(file.contains("not a directory"), "{file}");
}

#[test]
fn the_walker_opens_reads_and_runs_nothing() {
    // The production code of walk.rs (above the tests) never opens, reads or runs a file.
    let code = include_str!("../walk.rs");
    let production = code.split("#[cfg(test)]").next().unwrap_or("");
    for banned in [
        "File::open",
        "fs::read(",
        "read_to_string",
        "OpenOptions",
        "Command::new",
        "exec(",
    ] {
        assert!(!production.contains(banned), "walk.rs uses {banned}");
    }
}

#[test]
fn a_listing_that_ends_in_an_error_gives_partial() {
    let mut tree = Tree::new().dir("a").file("a/f").file("g");
    assert!(!walked(&tree, &LIMITS).0.partial);
    tree.cut.insert("a".to_owned());
    let (out, seen) = walked(&tree, &LIMITS);
    assert!(out.partial);
    assert_eq!(seen, ["a", "a/f", "g"]);
}

#[test]
fn a_listing_is_capped_and_stops_when_asked() {
    let names = |n: usize| (0..n).map(|i| Ok(OsString::from(format!("f{i}"))));
    let capped = list_capped(names(200), 50, &|| false);
    assert!(capped.truncated);
    assert_eq!(capped.names.len(), 50);
    assert!(!capped.is_whole());
    let whole = list_capped(names(200), 1000, &|| false);
    assert!(whole.is_whole());
    assert!(!whole.truncated);
    assert_eq!(whole.names.len(), 200);
    // `stop` is asked every CHECK_EVERY entries, the entry it is asked at is not returned.
    let stopped = list_capped(names(200), 1000, &|| true);
    assert!(stopped.truncated);
    assert_eq!(stopped.names.len(), CHECK_EVERY - 1);
    // Exactly the cap is not truncated.
    assert!(!list_capped(names(50), 50, &|| false).truncated);
}

#[test]
fn a_name_that_is_not_text_or_an_entry_that_failed_is_skipped_not_returned() {
    let entries = vec![
        Ok(OsString::from("ok")),
        Err(io::Error::other("readdir")),
        Ok(not_utf8()),
    ];
    let listing = list_capped(entries, 10, &|| false);
    assert_eq!(listing.names, ["ok"]);
    assert_eq!((listing.skipped, listing.failed), (1, 1));
    assert!(!listing.truncated);
    assert!(!listing.is_whole(), "an entry nobody read may be any name");
    let named = list_capped([Ok(not_utf8())], 10, &|| false);
    assert!(named.is_whole(), "it is there, it only has no name here");
}

#[cfg(unix)]
fn not_utf8() -> OsString {
    use std::os::unix::ffi::OsStringExt;
    OsString::from_vec(vec![b'x', 0xff, 0xfe])
}

#[cfg(windows)]
fn not_utf8() -> OsString {
    use std::os::windows::ffi::OsStringExt;
    OsString::from_wide(&[0x78, 0xd800])
}

#[test]
fn join_makes_a_path_and_an_empty_dir_is_the_root_of_a_dir_source() {
    assert_eq!(join("/m", "a"), "/m/a");
    assert_eq!(join("/m/", "a"), "/m/a");
    assert_eq!(join("", "a"), "a");
    assert_eq!(join("a", "b"), "a/b");
}

// ---- over a real folder -----------------------------------------------------------------------

fn real(root: &Path) -> DirSource {
    DirSource::new(Dir::open(root).expect("open"))
}

fn walk_real(source: &DirSource, limits: &Limits) -> (Outcome, Vec<(String, Meta)>) {
    let mut seen = Vec::new();
    let out = walk(
        source,
        &|| Duration::ZERO,
        DirSource::ROOT,
        limits,
        &AtomicBool::new(false),
        &mut |rel, meta| seen.push((rel.join("/"), *meta)),
    )
    .expect("walk");
    seen.sort_by(|a, b| a.0.cmp(&b.0));
    (out, seen)
}

#[test]
fn a_dir_source_walks_a_real_folder_from_its_handle() {
    let tmp = tempfile::tempdir().expect("tmp");
    fs::create_dir_all(tmp.path().join("RuyaOS/ROMs/snes")).expect("dirs");
    fs::write(tmp.path().join("RuyaOS/ROMs/snes/a.bin"), vec![1u8; 3000]).expect("file");
    fs::write(tmp.path().join("stray.bin"), vec![1u8; 100]).expect("file");
    let (out, seen) = walk_real(&real(tmp.path()), &LIMITS);
    assert!(!out.partial, "{out:?}");
    let names: Vec<&str> = seen.iter().map(|(n, _)| n.as_str()).collect();
    assert_eq!(
        names,
        [
            "RuyaOS",
            "RuyaOS/ROMs",
            "RuyaOS/ROMs/snes",
            "RuyaOS/ROMs/snes/a.bin",
            "stray.bin"
        ]
    );
    let file = &seen[3].1;
    assert_eq!(file.kind, Kind::File);
    assert!(file.bytes >= 3000, "{}", file.bytes);
    assert_eq!(seen[2].1.kind, Kind::Dir);
}

#[test]
fn a_dir_source_walks_below_a_folder_not_the_whole_disk() {
    let tmp = tempfile::tempdir().expect("tmp");
    fs::create_dir_all(tmp.path().join("inner/deep")).expect("dirs");
    fs::write(tmp.path().join("outer.bin"), b"x").expect("file");
    fs::write(tmp.path().join("inner/deep/f"), b"x").expect("file");
    let below = Dir::open(tmp.path())
        .expect("open")
        .walk(Path::new("inner"))
        .expect("walk");
    let (_, seen) = walk_real(&DirSource::new(below), &LIMITS);
    let names: Vec<&str> = seen.iter().map(|(n, _)| n.as_str()).collect();
    assert_eq!(names, ["deep", "deep/f"]);
}

#[test]
fn dir_list_is_capped_and_stops_on_a_real_folder() {
    let tmp = tempfile::tempdir().expect("tmp");
    for i in 0..200 {
        fs::write(tmp.path().join(format!("f{i}")), b"x").expect("file");
    }
    let dir = Dir::open(tmp.path()).expect("open");
    let capped = dir.list(Path::new(""), 50, &|| false).expect("list");
    assert!(capped.truncated);
    assert_eq!(capped.names.len(), 50);
    let whole = dir.list(Path::new(""), 1000, &|| false).expect("list");
    assert!(!whole.truncated);
    assert_eq!(whole.names.len(), 200);
    let stopped = dir.list(Path::new(""), 1000, &|| true).expect("list");
    assert!(stopped.truncated);
    assert_eq!(stopped.names.len(), CHECK_EVERY - 1);
    let missing = dir
        .list(Path::new("none"), 10, &|| false)
        .expect_err("missing");
    assert_eq!(missing.kind(), io::ErrorKind::NotFound);
    assert!(dir.list(Path::new("../x"), 10, &|| false).is_err());
}

#[test]
fn dir_stat_says_what_an_entry_is_and_weighs() {
    let tmp = tempfile::tempdir().expect("tmp");
    fs::create_dir(tmp.path().join("d")).expect("dir");
    fs::write(tmp.path().join("d/f"), vec![1u8; 5000]).expect("file");
    let dir = Dir::open(tmp.path()).expect("open");
    assert_eq!(dir.stat(Path::new("")).expect("self").kind, Kind::Dir);
    assert_eq!(dir.stat(Path::new("d")).expect("dir").kind, Kind::Dir);
    let file = dir.stat(Path::new("d/f")).expect("file");
    assert_eq!(file.kind, Kind::File);
    assert!(file.bytes >= 5000, "{}", file.bytes);
    assert_eq!(file.links, 1);
    let missing = dir.stat(Path::new("d/none")).expect_err("missing");
    assert_eq!(missing.kind(), io::ErrorKind::NotFound);
    let above = dir.stat(Path::new("none/f")).expect_err("missing");
    assert_eq!(above.kind(), io::ErrorKind::NotFound);
    assert!(dir.stat(Path::new("../x")).is_err(), "a plain path only");
}

#[cfg(target_os = "linux")]
mod linux {
    use super::*;
    use std::os::unix::fs::symlink;

    #[test]
    fn a_link_is_reported_as_a_link_and_not_followed() {
        let tmp = tempfile::tempdir().expect("tmp");
        let outside = tempfile::tempdir().expect("tmp");
        fs::write(outside.path().join("big.bin"), vec![1u8; 8 << 20]).expect("file");
        fs::write(tmp.path().join("own.bin"), b"x").expect("file");
        symlink(outside.path(), tmp.path().join("link")).expect("link");
        let (out, seen) = walk_real(&real(tmp.path()), &LIMITS);
        assert!(!out.partial, "{out:?}");
        let names: Vec<&str> = seen.iter().map(|(n, _)| n.as_str()).collect();
        assert_eq!(names, ["link", "own.bin"]);
        assert_eq!(seen[0].1.kind, Kind::Link);
        // A path through the link is refused, on the folder handle and through the source.
        let dir = Dir::open(tmp.path()).expect("open");
        assert!(crate::NotFollowed::is(
            &dir.stat(Path::new("link/big.bin"))
                .expect_err("through a link")
        ));
        assert!(real(tmp.path()).list("link", 10, &|| false).is_err());
    }

    #[test]
    fn a_hard_link_is_visited_once() {
        let tmp = tempfile::tempdir().expect("tmp");
        fs::write(tmp.path().join("a.bin"), vec![1u8; 4096]).expect("file");
        fs::hard_link(tmp.path().join("a.bin"), tmp.path().join("b.bin")).expect("hard link");
        let (_, seen) = walk_real(&real(tmp.path()), &LIMITS);
        assert_eq!(seen.len(), 1, "{seen:?}");
        assert_eq!(seen[0].1.links, 2);
        // For a copy of the tree each name is a file (RUY-2207).
        let mut names = Vec::new();
        walk_every_name(
            &real(tmp.path()),
            &|| Duration::ZERO,
            DirSource::ROOT,
            &LIMITS,
            &AtomicBool::new(false),
            &mut |rel, _| names.push(rel.join("/")),
        )
        .expect("walk");
        names.sort();
        assert_eq!(names, ["a.bin", "b.bin"]);
    }

    #[test]
    fn a_walk_can_start_from_a_descriptor() {
        let tmp = tempfile::tempdir().expect("tmp");
        fs::create_dir(tmp.path().join("d")).expect("dir");
        fs::write(tmp.path().join("d/f"), b"x").expect("file");
        let fd = std::os::fd::OwnedFd::from(fs::File::open(tmp.path()).expect("open"));
        let source = DirSource::new(Dir::from_fd(fd).expect("a folder"));
        let (out, seen) = walk_real(&source, &LIMITS);
        assert!(!out.partial, "{out:?}");
        let names: Vec<&str> = seen.iter().map(|(n, _)| n.as_str()).collect();
        assert_eq!(names, ["d", "d/f"]);
    }
}

/// Size, times and inode tell a file that was written or replaced from one that was not
/// (RUY-2207).
#[test]
fn a_written_file_has_another_time_or_size() {
    let tmp = tempfile::tempdir().expect("tmp");
    let path = tmp.path().join("f");
    fs::write(&path, "one").expect("file");
    let dir = Dir::open(tmp.path()).expect("open");
    let look = || ScanSource::stat(&dir, "f").expect("stat");
    let first = look();
    assert!(first.modified > 1_700_000_000_000_000_000, "{first:?}");
    assert_eq!(first, look());
    let back = fs::File::options().write(true).open(&path).expect("open");
    back.set_modified(std::time::UNIX_EPOCH + Duration::new(5, 7))
        .expect("set");
    let second = look();
    assert_eq!(
        second.modified,
        5_000_000_000 + if cfg!(unix) { 7 } else { 0 }
    );
    // The owner can set the first time back, never the second.
    #[cfg(unix)]
    assert!(second.changed >= first.changed && second.changed > second.modified);
}
