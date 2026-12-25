//! A store in memory whose power can be cut before any step (`08` §10, "Power cut during a version"). It
//! keeps two states: what the running system sees, and what is surely on the disk. After a cut each
//! change that was not flushed may be there or not, so a store is safe only when everything a manifest
//! names is in both.

use std::io::{self, ErrorKind};
use std::sync::{Mutex, MutexGuard};
use std::time::Duration;

use ruya_fs::walk::{Listing, Meta, ScanSource};
use ruya_fs::{Kind, Space};
use ruya_ids::ENTRY_ID_BYTES;
use ruya_saves_format::answer::read_done;
use ruya_saves_format::files::Files;
use ruya_saves_format::fixture::{FakeFiles, Node};
use ruya_saves_format::manifest::{parse, Found, Manifest};
use ruya_saves_format::names::{version_name, version_number};
use ruya_saves_format::request::Request;

use crate::run;
use crate::store::Store;
use crate::version::Now;

pub const APP: &str = "org.example.Game";
pub const GIB: u64 = 1 << 30;
/// A room no test fills by chance.
pub const ROOM: u64 = 10 * GIB;
pub const DAY: i64 = 86_400;
/// Noon of some day.
pub const NOON: i64 = 20_000 * DAY + DAY / 2;

type Hook = Box<dyn FnMut(usize) + Send>;

struct Inner {
    /// Steps done, and after how many the power goes.
    steps: usize,
    cut_after: Option<usize>,
    copies: usize,
    /// Called after each copy with its number, from 1: what the app does meanwhile.
    after_copy: Option<Hook>,
    /// What each copy fails with.
    copy_fails: Option<ErrorKind>,
    /// A manifest's write fails after its rename, as when the flush of its folder does.
    write_fails: bool,
    /// The disk has no room for a manifest.
    full: bool,
    /// Nothing below this path can be removed.
    stuck: Option<String>,
    space: Space,
    ids: u8,
}

pub struct FakeStore {
    /// What the running system sees.
    pub seen: FakeFiles,
    /// What is surely on the disk.
    disk: Mutex<FakeFiles>,
    inner: Mutex<Inner>,
}

impl FakeStore {
    pub fn new() -> FakeStore {
        FakeStore::on(&FakeFiles::new())
    }

    /// A store that starts with what `files` holds, all of it on the disk.
    pub fn on(files: &FakeFiles) -> FakeStore {
        FakeStore {
            seen: files.snapshot(),
            disk: Mutex::new(files.snapshot()),
            inner: Mutex::new(Inner {
                steps: 0,
                cut_after: None,
                copies: 0,
                after_copy: None,
                copy_fails: None,
                write_fails: false,
                full: false,
                stuck: None,
                space: Space {
                    size: 1_000 * GIB,
                    free: 500 * GIB,
                    block: 4096,
                },
                // Ids start where the ones already there cannot be.
                ids: files.nodes().len() as u8,
            }),
        }
    }

    fn inner(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().expect("no test panics with the lock")
    }

    pub fn disk(&self) -> FakeFiles {
        self.disk
            .lock()
            .expect("no test panics with the lock")
            .clone()
    }

    pub fn cut_after(self, steps: usize) -> FakeStore {
        self.inner().cut_after = Some(steps);
        self
    }

    pub fn with_space(self, size: u64, free: u64) -> FakeStore {
        self.inner().space = Space {
            size,
            free,
            block: 4096,
        };
        self
    }

    pub fn copies_fail(self, with: ErrorKind) -> FakeStore {
        self.inner().copy_fails = Some(with);
        self
    }

    pub fn full(self) -> FakeStore {
        self.inner().full = true;
        self
    }

    pub fn stuck_at(self, path: &str) -> FakeStore {
        self.inner().stuck = Some(path.to_owned());
        self
    }

    pub fn writes_fail_late(self) -> FakeStore {
        self.inner().write_fails = true;
        self
    }

    pub fn after_copy(self, hook: impl FnMut(usize) + Send + 'static) -> FakeStore {
        self.inner().after_copy = Some(Box::new(hook));
        self
    }

    pub fn copies(&self) -> usize {
        self.inner().copies
    }

    pub fn was_cut(&self) -> bool {
        let inner = self.inner();
        inner.cut_after.is_some_and(|cut| inner.steps > cut)
    }

    /// One change of the disk, which a cut may keep from happening.
    fn step(&self) -> io::Result<()> {
        self.inner().steps += 1;
        if self.was_cut() {
            return Err(io::Error::other("the power is off"));
        }
        Ok(())
    }

    /// The versions a start after a cut may find, whatever was flushed. Fails when one of them does not
    /// surely have every file its manifest names.
    pub fn safe_versions(&self) -> Vec<Manifest> {
        let disk = self.disk();
        let mut found: Vec<Manifest> = Vec::new();
        for view in [&self.seen, &disk] {
            for (path, node) in view.nodes() {
                let Some(folder) = path.strip_suffix("/manifest.json") else {
                    continue;
                };
                let Node::File(file) = node else {
                    panic!("{path} is no file");
                };
                let name = folder.strip_prefix("versions/").expect("a version");
                let n = version_number(name).expect("a version's name");
                let Found::Version(manifest) = parse(&file.bytes, APP, n) else {
                    panic!("{path} is cut");
                };
                for file in &manifest.files {
                    let at = format!("{folder}/{}/{}", file.root.folder(), file.path);
                    for (on, view) in [("seen", &self.seen), ("on the disk", &disk)] {
                        let hashed = view.hash(&at, u64::MAX).ok().flatten();
                        let want = Some((file.sha256.clone(), file.size));
                        assert_eq!(hashed, want, "{at} {on}");
                    }
                }
                if !found.iter().any(|m| m.n == manifest.n) {
                    found.push(*manifest);
                }
            }
        }
        found.sort_by_key(|m| m.n);
        found
    }
}

impl ScanSource for FakeStore {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        self.seen.list(dir, max, stop)
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        self.seen.stat(path)
    }
}

impl Files for FakeStore {
    fn kind(&self, path: &str) -> io::Result<Option<Kind>> {
        self.seen.kind(path)
    }

    fn read(&self, path: &str, limit: u64) -> io::Result<Vec<u8>> {
        self.seen.read(path, limit)
    }

    fn hash(&self, path: &str, limit: u64) -> io::Result<Option<(String, u64)>> {
        self.seen.hash(path, limit)
    }
}

impl Store for FakeStore {
    type App = FakeFiles;

    fn copy(&self, app: &FakeFiles, from: &str, to: &str, _limit: u64) -> io::Result<u32> {
        self.step()?;
        if let Some(kind) = self.inner().copy_fails {
            return Err(kind.into());
        }
        // A copy may end in the middle: what is there then stays.
        let half = |_: &io::Error| {
            self.seen.file(to, b"half");
        };
        let file = app.regular(from).inspect_err(half)?;
        if self.seen.kind(to)?.is_some() {
            return Err(ErrorKind::AlreadyExists.into());
        }
        // As a reflink: all of it, whatever its size is by now.
        self.seen.big_file(to, &file.bytes, file.size);
        let mut inner = self.inner();
        inner.copies += 1;
        let copies = inner.copies;
        if let Some(hook) = &mut inner.after_copy {
            hook(copies);
        }
        Ok(0o644)
    }

    fn write(&self, path: &str, bytes: &[u8]) -> io::Result<()> {
        self.step()?;
        if self.inner().full {
            return Err(ErrorKind::StorageFull.into());
        }
        let half = format!("{path}.tmp");
        self.seen.file(&half, &bytes[..bytes.len() / 2]);
        self.step()?;
        self.seen.take_away(&half);
        self.seen.file(path, bytes);
        // The file and its name are flushed; a folder above it that was not is not there.
        let above = path.rsplit_once('/').map_or("", |(above, _)| above);
        let disk = self.disk();
        if matches!(disk.node(above), Ok(Some(Node::Folder))) {
            disk.file(path, bytes);
        }
        match self.inner().write_fails {
            true => Err(io::Error::other("the folder cannot be flushed")),
            false => Ok(()),
        }
    }

    fn remove(&self, path: &str) -> io::Result<()> {
        let below = format!("{path}/");
        // What is in a folder goes before it, one by one.
        for (at, _) in self.seen.nodes().iter().rev() {
            if at == path || at.starts_with(&below) {
                self.step()?;
                let stuck = self.inner().stuck.clone();
                if stuck.is_some_and(|stuck| at.starts_with(&stuck)) {
                    return Err(io::Error::other("an I/O error"));
                }
                self.seen.take_away(at);
            }
        }
        Ok(())
    }

    fn flush_folder(&self, path: &str) -> io::Result<()> {
        self.step()?;
        let disk = self.disk();
        for (at, _) in disk.nodes() {
            let direct = at.rsplit_once('/').is_some_and(|(above, _)| above == path);
            if direct && self.seen.kind(&at)?.is_none() {
                disk.take_away(&at);
            }
        }
        Ok(())
    }

    fn flush(&self) -> io::Result<()> {
        self.step()?;
        *self.disk.lock().expect("no test panics with the lock") = self.seen.snapshot();
        Ok(())
    }

    fn space(&self) -> io::Result<Space> {
        Ok(self.inner().space)
    }

    fn random(&self) -> io::Result<[u8; ENTRY_ID_BYTES]> {
        let mut inner = self.inner();
        inner.ids = inner.ids.wrapping_add(1);
        Ok([inner.ids; ENTRY_ID_BYTES])
    }
}

/// The name of a version that no test's store makes, with `c` for its random part.
pub fn a_version(n: u64, c: &str) -> String {
    version_name(n, &c.repeat(32 / c.len()))
}

/// Runs `request` at `time` by a synchronised clock and gives its answer.
pub fn ask(store: &FakeStore, app: &FakeFiles, request: &str, time: i64) -> serde_json::Value {
    ask_by(store, app, request, time, true)
}

/// Runs `request` when the clock shows `time`, which is `trusted` or not.
pub fn ask_by(
    store: &FakeStore,
    app: &FakeFiles,
    request: &str,
    time: i64,
    trusted: bool,
) -> serde_json::Value {
    let mut request: serde_json::Value = serde_json::from_str(request).expect("JSON");
    request["clock_trusted"] = trusted.into();
    let request = request.to_string();
    let parsed = Request::parse(request.as_bytes());
    let request = parsed.unwrap_or_else(|| panic!("a bad request: {request}"));
    let now = Now {
        time,
        trusted: request.clock_trusted(),
        day: &|time| time.div_euclid(DAY),
        clock: &|| Duration::ZERO,
    };
    let mut lines = Vec::new();
    let mut out = |line: &str| {
        lines.push(line.to_owned());
        Ok(())
    };
    run::write(&request, store, Some(app), &now, &mut out).expect("an answer");
    assert_eq!(lines.len(), 1, "one line: {lines:?}");
    // Whatever a run says, `ruya-saves` takes it.
    assert!(read_done(lines[0].as_bytes()).is_some(), "{}", lines[0]);
    serde_json::from_str(&lines[0]).expect("JSON")
}

/// Puts a whole slot into an app's folder, its last write `n` with the bytes `data`.
pub fn save(app: &FakeFiles, kind: &str, game: &str, slot: &str, n: u64, data: &str) {
    let at = format!("data/{kind}s/{game}/{slot}");
    let write = |n: u64, data: &str| {
        serde_json::json!({
            "n": n, "saved_at": 1_766_480_400u64 + n, "size": data.len(),
            "sha256": ruya_play_format::sha256_hex(data.as_bytes()),
            "title": format!("Part {n}"), "compat": "core-1",
        })
    };
    let mut json = serde_json::json!({
        "format": 1, "game": {"title": "Lanternfall", "system": "snes"}, "current": write(n, data),
    });
    if let Ok(before) = app.read(&format!("{at}/data-{}", n - 1), 1 << 20) {
        let before = String::from_utf8(before).expect("text");
        json["previous"] = write(n - 1, &before);
    }
    app.file(&format!("{at}/data-{n}"), data.as_bytes());
    app.file(&format!("{at}/slot.json"), json.to_string().as_bytes());
}

/// A fixed row of random numbers.
pub fn dice() -> impl FnMut(u64) -> u64 {
    let mut seed = 0x9e37_79b9_7f4a_7c15u64;
    move |below| {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        seed % below
    }
}
