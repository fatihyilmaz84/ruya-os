//! One bounded walk over a tree that somebody else controls (a removable drive, a folder a
//! sandboxed app wrote), RUY-1305: the traversal that `ruya-devices` first had for
//! `ScanVolume` and the ROM import helper needs too, so there is one copy.
//!
//! The walker only **reads names and sizes**: a [`ScanSource`] offers `list(dir)` and `stat(path)`
//! and nothing else, so no code that walks a tree can open, read or run a file in it. What the
//! numbers mean (which folder is a game, which file is a backup) is the caller's: [`walk`] calls
//! a visitor once per entry and keeps no account of its own.
//!
//! The walk never follows a symlink (a source reports one as [`Kind::Link`] and the walk does not
//! enter it), never enters a directory on another device (another mount), counts a hard-linked
//! file once, and stops at the [`Limits`] it is given (depth, entries, wall clock; the callers
//! choose the numbers). A bound that was hit, a directory that could not be read, a name that is
//! not UTF-8 and a cancel all make the result `partial`. It uses an explicit stack (a deep tree
//! cannot overflow the thread's), reads no directory whole (a source stops at a cap) and looks at
//! the cancel flag and the clock at every directory and every [`CHECK_EVERY`] entries.
//!
//! Sources: [`DirSource`] walks below an open [`Dir`] (so from a folder handle such as
//! [`Dir::from_fd`]'s, every step without following a link); a caller with its own storage (a
//! fake tree, a path) implements [`ScanSource`].

use crate::{Dir, Kind};
use std::collections::HashSet;
use std::io;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

/// The cancel flag and the clock are looked at this often inside one big directory.
pub const CHECK_EVERY: usize = 64;

/// The bounds of one walk. The numbers belong to the caller; there is no default.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Limits {
    /// Directory levels below the root that are listed (the root is level 0).
    pub depth: usize,
    /// Entries (files and directories) looked at.
    pub entries: usize,
    /// Wall clock for the whole walk.
    pub time: Duration,
}

/// What `stat` (no symlink followed) says about an entry.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Meta {
    pub kind: Kind,
    /// Allocated bytes (`st_blocks * 512`).
    pub bytes: u64,
    /// The length (`st_size`): the bytes a read of the file gives (the import helper's scan
    /// reports it without opening the file, ADR-048 A16 point 2).
    pub size: u64,
    /// The device and inode: a directory on another device is another mount, a file with more
    /// than one link counts once.
    pub dev: u64,
    pub ino: u64,
    pub links: u64,
    /// The last change of the content (`st_mtime`; the file's owner may set it to anything) and of
    /// the file at all (`st_ctime`, which only the kernel sets), in nanoseconds since 1970. With
    /// `size` and `ino`: two looks that agree on all four saw the same bytes. Off Unix `changed`
    /// is 0.
    pub modified: i64,
    pub changed: i64,
}

impl Meta {
    /// What `std` knows of an entry (`symlink_metadata`, so a link is a link). Off Unix there are
    /// no blocks, inodes or change times: the apparent size, no hard-link or mount handling
    /// (development hosts only).
    pub fn from_metadata(m: &std::fs::Metadata) -> Meta {
        let kind = if m.is_dir() {
            Kind::Dir
        } else if m.file_type().is_symlink() {
            Kind::Link
        } else if m.is_file() {
            Kind::File
        } else {
            Kind::Other
        };
        let (bytes, dev, ino, links) = allocated(m);
        let (modified, changed) = times(m);
        Meta {
            kind,
            bytes,
            size: m.len(),
            dev,
            ino,
            links,
            modified,
            changed,
        }
    }
}

/// Bytes on disk, device, inode and link count.
#[cfg(unix)]
pub(crate) fn allocated(m: &std::fs::Metadata) -> (u64, u64, u64, u64) {
    use std::os::unix::fs::MetadataExt;
    (m.blocks().saturating_mul(512), m.dev(), m.ino(), m.nlink())
}

#[cfg(not(unix))]
pub(crate) fn allocated(m: &std::fs::Metadata) -> (u64, u64, u64, u64) {
    (m.len(), 0, 0, 1)
}

/// One moment in nanoseconds since 1970; one too far away for the type is the nearest it has.
#[cfg(unix)]
pub(crate) fn nanos(secs: i64, nanos: i64) -> i64 {
    secs.saturating_mul(1_000_000_000).saturating_add(nanos)
}

/// The last change of the content and of the file at all ([`Meta::modified`], [`Meta::changed`]).
#[cfg(unix)]
fn times(m: &std::fs::Metadata) -> (i64, i64) {
    use std::os::unix::fs::MetadataExt;
    (
        nanos(m.mtime(), m.mtime_nsec()),
        nanos(m.ctime(), m.ctime_nsec()),
    )
}

#[cfg(not(unix))]
fn times(m: &std::fs::Metadata) -> (i64, i64) {
    let since = m.modified().ok().and_then(|t| {
        let since = t.duration_since(std::time::UNIX_EPOCH).ok()?;
        i64::try_from(since.as_nanos()).ok()
    });
    (since.unwrap_or(0), 0)
}

/// The names in a directory. `skipped` counts those that cannot be represented (not UTF-8): they are
/// there. `failed` counts the entries that could not be read: whatever is there may be missing in
/// `names`. `truncated` is set when the listing stopped early (more entries than the cap, or `stop`).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Listing {
    pub names: Vec<String>,
    pub skipped: usize,
    pub failed: usize,
    pub truncated: bool,
}

impl Listing {
    /// Whether every entry of the directory was looked at: a name that is not in it is not there.
    pub fn is_whole(&self) -> bool {
        self.failed == 0 && !self.truncated
    }
}

/// A [`Listing`] of `entries` (not `.` and `..`), at most `max` of them (skipped and failed ones
/// count),
/// looking at `stop` every [`CHECK_EVERY`] entries. The one cap every source uses: a directory
/// with millions of entries is never read whole.
pub fn list_capped(
    entries: impl IntoIterator<Item = io::Result<std::ffi::OsString>>,
    max: usize,
    stop: &dyn Fn() -> bool,
) -> Listing {
    let mut listing = Listing::default();
    let mut seen = 0usize;
    for entry in entries {
        if seen >= max {
            listing.truncated = true;
            break;
        }
        seen += 1;
        if seen.is_multiple_of(CHECK_EVERY) && stop() {
            listing.truncated = true;
            break;
        }
        match entry.map(std::ffi::OsString::into_string) {
            Ok(Ok(name)) => listing.names.push(name),
            Ok(Err(_)) => listing.skipped += 1,
            Err(_) => listing.failed += 1,
        }
    }
    listing
}

/// What the walk reads from. **Only names and sizes**: there is no method that opens or reads a
/// file, so nothing that walks a tree can. Adding one needs a decision, not a drive-by.
pub trait ScanSource: Send + Sync {
    /// The entries of a directory (not `.` and `..`), at most `max` of them (skipped names
    /// count): a directory with millions of entries must never be read whole, so a source
    /// stops iterating at the cap and sets `truncated`. It also looks at `stop` every
    /// [`CHECK_EVERY`] entries (cancel, clock) and stops, truncated, when it says so
    /// ([`list_capped`] does both).
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String>;
    /// `lstat`: the entry itself, a symlink is not followed.
    fn stat(&self, path: &str) -> Result<Meta, String>;
}

impl<T: ScanSource + ?Sized> ScanSource for Box<T> {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        (**self).list(dir, max, stop)
    }
    fn stat(&self, path: &str) -> Result<Meta, String> {
        (**self).stat(path)
    }
}

/// A source below an open [`Dir`]: its paths are relative to the folder, [`DirSource::ROOT`] is
/// the folder itself. Every call walks from the folder handle without following a link, so a
/// folder swapped for a link while the walk runs is an error (a `partial` result), not a way out.
pub struct DirSource {
    root: Dir,
}

impl DirSource {
    /// The path of the folder itself: give it to [`walk`] as the root.
    pub const ROOT: &'static str = "";

    pub fn new(root: Dir) -> Self {
        DirSource { root }
    }
}

impl ScanSource for DirSource {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        ScanSource::list(&self.root, dir, max, stop)
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        ScanSource::stat(&self.root, path)
    }
}

/// The folder itself as a source, for a caller that also reads files below it (the saves agent):
/// [`DirSource`] is the one for code that must not be able to.
impl ScanSource for Dir {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        Dir::list(self, Path::new(dir), max, stop).map_err(|e| e.to_string())
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        Dir::stat(self, Path::new(path)).map_err(|e| e.to_string())
    }
}

/// `dir` and `name` as one path. An empty `dir` is the root of a [`DirSource`].
pub fn join(dir: &str, name: &str) -> String {
    if dir.is_empty() || dir.ends_with('/') {
        format!("{dir}{name}")
    } else {
        format!("{dir}/{name}")
    }
}

/// The first directory the walk could not read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unreadable {
    /// The names from the root to it.
    pub rel: Vec<String>,
    pub error: String,
}

/// How a walk ended.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Outcome {
    /// The root itself (the visitor is called for what is below it).
    pub root: Meta,
    /// What was seen is at least this much: a bound was hit, something could not be read, or the
    /// walk was cancelled.
    pub partial: bool,
    pub cancelled: bool,
    /// The first unreadable directory below the root, for one log line; the root itself
    /// unreadable is the walk's error.
    pub unreadable: Option<Unreadable>,
    /// The path of the first entry that was listed but could not be looked at: gone since then, most
    /// often.
    pub unstated: Option<String>,
}

/// What the walk does with the second name of a file that has several (hard links).
#[derive(Clone, Copy, PartialEq, Eq)]
enum Links {
    /// Leaves it out: the bytes are on the disk once.
    Once,
    /// Visits it like the first.
    Each,
}

struct Pending {
    path: String,
    rel: Vec<String>,
}

/// Walks the tree under `root`, calling `visit(rel, meta)` for every entry below it that counts:
/// `rel` is the path from the root, the entry's own name last. An entry on another device (a
/// directory), a second link to a file and an entry that cannot be read are not visited.
/// `now` is the clock (time since some fixed start; only differences matter). The only error is
/// a root that cannot be read at all.
pub fn walk<S: ScanSource>(
    source: &S,
    now: &dyn Fn() -> Duration,
    root: &str,
    limits: &Limits,
    cancel: &AtomicBool,
    visit: &mut dyn FnMut(&[&str], &Meta),
) -> Result<Outcome, String> {
    walk_links(source, now, root, limits, cancel, Links::Once, visit)
}

/// [`walk`] that visits every name of a hard-linked file: for a caller that copies the tree (a
/// version of a game's data), where a name left out is a file lost.
pub fn walk_every_name<S: ScanSource>(
    source: &S,
    now: &dyn Fn() -> Duration,
    root: &str,
    limits: &Limits,
    cancel: &AtomicBool,
    visit: &mut dyn FnMut(&[&str], &Meta),
) -> Result<Outcome, String> {
    walk_links(source, now, root, limits, cancel, Links::Each, visit)
}

fn walk_links<S: ScanSource>(
    source: &S,
    now: &dyn Fn() -> Duration,
    root: &str,
    limits: &Limits,
    cancel: &AtomicBool,
    links: Links,
    visit: &mut dyn FnMut(&[&str], &Meta),
) -> Result<Outcome, String> {
    let started = now();
    let root_meta = source.stat(root)?;
    if root_meta.kind != Kind::Dir {
        return Err("the root is not a directory".to_owned());
    }
    let mut out = Outcome {
        root: root_meta,
        partial: false,
        cancelled: false,
        unreadable: None,
        unstated: None,
    };
    let mut entries = 0usize;
    let mut seen: HashSet<(u64, u64)> = HashSet::new();
    let mut pending = vec![Pending {
        path: root.to_owned(),
        rel: Vec::new(),
    }];
    let cancelled_now = || cancel.load(Ordering::Relaxed);
    let out_of_time = || now().saturating_sub(started) >= limits.time;
    let stopped = |out: &mut Outcome| {
        if cancelled_now() {
            out.cancelled = true;
            out.partial = true;
            return true;
        }
        if out_of_time() {
            out.partial = true;
            return true;
        }
        false
    };
    // What a source checks inside one big directory.
    let stop_listing = || cancelled_now() || out_of_time();
    'dirs: while let Some(dir) = pending.pop() {
        if stopped(&mut out) {
            break;
        }
        // At most what the entry bound still allows, plus one to tell that there was more.
        let room = limits.entries.saturating_sub(entries).saturating_add(1);
        let listing = match source.list(&dir.path, room, &stop_listing) {
            Ok(listing) => listing,
            // The root itself is the one failure that is an error.
            Err(err) if dir.rel.is_empty() => return Err(err),
            Err(error) => {
                out.partial = true;
                if out.unreadable.is_none() {
                    out.unreadable = Some(Unreadable {
                        rel: dir.rel,
                        error,
                    });
                }
                continue;
            }
        };
        if listing.skipped > 0 || !listing.is_whole() {
            out.partial = true;
        }
        // A listing cut short by cancel or the clock ends the walk (one that hit the cap ends at
        // the entry bound below).
        if listing.truncated && stopped(&mut out) {
            break;
        }
        for name in &listing.names {
            if entries >= limits.entries {
                out.partial = true;
                break 'dirs;
            }
            entries += 1;
            if entries.is_multiple_of(CHECK_EVERY) && stopped(&mut out) {
                break 'dirs;
            }
            let path = join(&dir.path, name);
            let Ok(meta) = source.stat(&path) else {
                out.partial = true;
                out.unstated.get_or_insert(path);
                continue;
            };
            let mut rel: Vec<&str> = dir.rel.iter().map(String::as_str).collect();
            rel.push(name);
            let is_dir = meta.kind == Kind::Dir;
            if is_dir && meta.dev != root_meta.dev {
                // Another mount is not this tree's content.
                continue;
            }
            let again = links == Links::Once && !is_dir && meta.links > 1;
            if again && !seen.insert((meta.dev, meta.ino)) {
                continue;
            }
            visit(&rel, &meta);
            if is_dir {
                if dir.rel.len() >= limits.depth {
                    // Not listed: what is below is unknown.
                    out.partial = true;
                } else {
                    let mut below = dir.rel.clone();
                    below.push(name.clone());
                    pending.push(Pending { path, rel: below });
                }
            }
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests;
