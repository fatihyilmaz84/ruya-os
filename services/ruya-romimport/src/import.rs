//! One import job, over injected I/O ([`Drive`] for the drive's folder, [`Stage`] for `<job>/`,
//! [`Sink`] for the connection, a clock), so every rule runs on every host; `main.rs` has the
//! Linux implementations.
//!
//! 1. **Walk** the drive with `ruya_fs::walk` (the one bounded walker: names and sizes only, never
//!    over a link or a mount) within `MAX_WALKED` entries, [`MAX_DEPTH`] levels and
//!    [`WALK_TIME`]. Every path passes [`names::check`]; a hidden one is skipped, a link or a
//!    device is a problem and never opened. The walk's own error text (it names paths of the
//!    drive and `/proc/self/fd/N`) is never sent or logged: an unreadable folder is the problem
//!    `unreadable` with its path as [`names::shown`] makes it.
//! 2. **Stage** each folder's files, in name order: a `zip` or `7z` is unpacked
//!    ([`crate::archive`]), every other regular file is copied to `<job>/<n>` and hashed (at
//!    most `member_bytes`). A set descriptor's bytes are kept (at most `MAX_DESCRIPTOR`, and
//!    within `descriptor_text` for all the job holds at once, else `too-many-sets`) until its
//!    folder's sets are recognised.
//! 3. **Recognise** the folder's sets ([`crate::sets`]); each set and each loose file is one
//!    entry to be.
//! 4. **Once** per job: an entry whose members are all another entry's (by SHA-1), and a loose
//!    file whose SHA-1 is a set member's, is the problem `duplicate`; the sets are counted first,
//!    so a set is never broken up by a loose copy of its track elsewhere. Every staged file no
//!    entry keeps is removed.
//! 5. **Send** the entries, then `done` with the totals. A [`Failure`] ends the job with
//!    `failed`; the files staged so far stay for `ruya-gamedata` to remove with `<job>/`.

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::io::{self, Read, Seek};
use std::sync::atomic::AtomicBool;
use std::time::Duration;

use ruya_fs::walk::{self, walk, DirSource, ScanSource};
use ruya_fs::Kind;

use crate::digest::Hashes;
use crate::limits::{
    Limits, MAX_DEPTH, MAX_DESCRIPTOR, PROGRESS_EVERY, SPACE_CHECK_BYTES, WALK_TIME,
};
use crate::names::{self, archive_kind, shown, Names};
use crate::problem::{Failure, Problem};
use crate::sets::{self, set_kind, Item, ItemKind, SetKind};
use crate::stage::{copy_hashed, space_left, CopyError, Halt, Stage};
use crate::wire::{Done, Entry, EntryKind, Member, Message};

/// The drive: the walk's names and sizes, and the one open of a regular file.
pub trait Drive: ScanSource {
    type File: Read + Seek;
    /// The regular file `rel` (a path the walk gave), opened without following a link.
    fn open(&self, rel: &str) -> io::Result<Self::File>;
}

/// The connection to `ruya-gamedata`.
pub trait Sink {
    fn send(&mut self, msg: &Message) -> io::Result<()>;
}

impl Sink for Vec<Message> {
    fn send(&mut self, msg: &Message) -> io::Result<()> {
        self.push(msg.clone());
        Ok(())
    }
}

/// How a job ended (the last message sent).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Ended {
    Done(Done),
    Failed(Failure),
}

/// Why a job stops early: a failure it tells, or a connection that is gone.
#[derive(Debug)]
pub(crate) enum Stop {
    Failure(Failure),
    Gone(io::Error),
}

impl From<io::Error> for Stop {
    fn from(e: io::Error) -> Stop {
        Stop::Gone(e)
    }
}

/// A file that was staged: `<job>/<id>`.
#[derive(Debug, Clone)]
pub(crate) struct Staged {
    pub id: u32,
    pub size: u64,
    pub hashes: Hashes,
    /// A set descriptor's bytes, or why they were not kept (as [`crate::sets::Item`]'s `text`);
    /// `None` for every other file.
    pub text: Option<Result<Vec<u8>, Problem>>,
}

/// One name of a folder for set recognition; `staged` for a regular file that was staged.
#[derive(Debug, Clone)]
pub(crate) struct Found {
    pub name: String,
    pub kind: ItemKind,
    pub staged: Option<Staged>,
}

/// Where a folder is: on the drive (`archive` none, `folder` its path), or in an archive on the
/// drive (`archive` its path, `folder` the folder inside it).
pub(crate) struct Place<'a> {
    pub archive: Option<&'a str>,
    pub folder: &'a str,
}

impl Place<'_> {
    /// The (path, inner) of a name in this folder.
    pub fn of(&self, name: &str) -> (String, String) {
        let at = ruya_fs::walk::join(self.folder, name);
        match self.archive {
            None => (at, String::new()),
            Some(archive) => (archive.to_owned(), at),
        }
    }
}

pub(crate) struct Job<'a> {
    pub(crate) limits: Limits,
    stage: &'a mut dyn Stage,
    sink: &'a mut dyn Sink,
    now: &'a dyn Fn() -> Duration,
    next_id: u32,
    staged: BTreeSet<u32>,
    files: u32,
    bytes: u64,
    problems: u32,
    last_progress: Duration,
    entries: Vec<Entry>,
    /// Descriptor bytes staged and not yet released, within `limits.descriptor_text`.
    text_held: u64,
}

/// Runs one job under [`Limits::A11`] and sends every message, the last one included; the error
/// is a connection that went away (the job then ends without a word: nobody is listening).
pub fn run<D: Drive>(
    drive: &D,
    stage: &mut dyn Stage,
    sink: &mut dyn Sink,
    now: &dyn Fn() -> Duration,
) -> io::Result<Ended> {
    run_with(drive, stage, sink, now, Limits::A11)
}

/// [`run`] under other limits (the tests' small numbers).
pub fn run_with<D: Drive>(
    drive: &D,
    stage: &mut dyn Stage,
    sink: &mut dyn Sink,
    now: &dyn Fn() -> Duration,
    limits: Limits,
) -> io::Result<Ended> {
    let mut job = Job {
        limits,
        stage,
        sink,
        now,
        next_id: 1,
        staged: BTreeSet::new(),
        files: 0,
        bytes: 0,
        problems: 0,
        last_progress: now(),
        entries: Vec::new(),
        text_held: 0,
    };
    let ended = match job.import(drive) {
        Ok(done) => Ended::Done(done),
        Err(Stop::Failure(f)) => Ended::Failed(f),
        Err(Stop::Gone(e)) => return Err(e),
    };
    job.sink.send(&match &ended {
        Ended::Done(d) => Message::Done(*d),
        Ended::Failed(f) => Message::Failed(*f),
    })?;
    Ok(ended)
}

/// What the walk found: each folder's names (the root is `""`), and its problems.
#[derive(Default)]
struct Walked {
    folders: BTreeMap<String, Vec<(String, ItemKind)>>,
    problems: Vec<(Problem, String)>,
    count: usize,
}

impl Job<'_> {
    fn import<D: Drive>(&mut self, drive: &D) -> Result<Done, Stop> {
        let walked = self.walk(drive)?;
        for (folder, mut names) in walked.folders {
            names.sort_by(|a, b| a.0.cmp(&b.0));
            let mut found = Vec::new();
            for (name, kind) in names {
                let path = ruya_fs::walk::join(&folder, &name);
                if kind != ItemKind::File {
                    found.push(Found {
                        name,
                        kind,
                        staged: None,
                    });
                    continue;
                }
                if let Some(archive) = archive_kind(&name) {
                    crate::archive::unpack(self, drive, &path, archive)?;
                    continue;
                }
                if let Some(staged) = self.stage_drive_file(drive, &path, &name)? {
                    found.push(Found {
                        name,
                        kind,
                        staged: Some(staged),
                    });
                }
            }
            self.collect(
                &Place {
                    archive: None,
                    folder: &folder,
                },
                found,
            )?;
        }
        self.finish(walked.count)
    }

    /// Step 1.
    fn walk<D: Drive>(&mut self, drive: &D) -> Result<Walked, Stop> {
        let limits = walk::Limits {
            depth: MAX_DEPTH,
            entries: self.limits.walked,
            time: WALK_TIME,
        };
        let mut w = Walked::default();
        // Folders whose names were refused or hidden: nothing below them is looked at.
        let mut refused: HashSet<String> = HashSet::new();
        let mut too_deep = false;
        let outcome = walk(
            drive,
            self.now,
            DirSource::ROOT,
            &limits,
            &AtomicBool::new(false),
            &mut |rel, meta| {
                w.count += 1;
                let Some((name, parents)) = rel.split_last() else {
                    return;
                };
                let parent = parents.join("/");
                let path = rel.join("/");
                let dir = meta.kind == Kind::Dir;
                if refused.contains(&parent) {
                    if dir {
                        refused.insert(path);
                    }
                    return;
                }
                let checked = names::check(rel);
                if let Err(p) = checked {
                    w.problems.push((p, shown(&path)));
                }
                if checked != Ok(Names::Plain) {
                    if dir {
                        refused.insert(path);
                    }
                    return;
                }
                let kind = match meta.kind {
                    Kind::File => ItemKind::File,
                    Kind::Dir => {
                        // The walk does not list a folder this deep.
                        if rel.len() > MAX_DEPTH {
                            w.problems.push((Problem::TooDeep, shown(&path)));
                            too_deep = true;
                        }
                        ItemKind::Other
                    }
                    Kind::Link | Kind::Other => {
                        w.problems.push((Problem::LinkOrDevice, shown(&path)));
                        if meta.kind == Kind::Link {
                            ItemKind::Link
                        } else {
                            ItemKind::Other
                        }
                    }
                };
                w.folders
                    .entry(parent)
                    .or_default()
                    .push(((*name).to_owned(), kind));
            },
        )
        .map_err(|_| Stop::Failure(Failure::DriveUnreadable))?;
        let too_many = outcome.partial && w.count >= self.limits.walked;
        if too_many {
            w.problems.push((Problem::TooManyFiles, String::new()));
        }
        if let Some(u) = &outcome.unreadable {
            w.problems
                .push((Problem::Unreadable, shown(&u.rel.join("/"))));
        }
        if outcome.partial && !too_many && !too_deep && outcome.unreadable.is_none() {
            w.problems.push((Problem::WalkIncomplete, String::new()));
        }
        for (p, path) in std::mem::take(&mut w.problems) {
            self.problem(p, &path, "")?;
        }
        Ok(w)
    }

    /// A regular file of the drive staged; `None` (and the problem sent) when it cannot be read.
    fn stage_drive_file<D: Drive>(
        &mut self,
        drive: &D,
        path: &str,
        name: &str,
    ) -> Result<Option<Staged>, Stop> {
        let Ok(mut file) = drive.open(path) else {
            self.problem(Problem::Unreadable, &shown(path), "")?;
            return Ok(None);
        };
        let limits = self.limits;
        let mut cap = |written, next| member_fits(&limits, written, next);
        match self.stage_from(&mut file, set_kind(name).is_some(), &mut cap) {
            Ok(staged) => {
                self.progress()?;
                Ok(Some(staged))
            }
            Err(CopyError::Read(_)) => {
                self.problem(Problem::Unreadable, &shown(path), "")?;
                Ok(None)
            }
            Err(CopyError::Halt(Halt::Problem(p))) => {
                self.problem(p, &shown(path), "")?;
                Ok(None)
            }
            Err(e) => Err(fatal(e)),
        }
    }

    pub(crate) fn send(&mut self, msg: &Message) -> Result<(), Stop> {
        self.sink.send(msg).map_err(Stop::Gone)
    }

    /// A problem told (`path` and `inner` already as [`shown`] makes them).
    pub(crate) fn problem(
        &mut self,
        problem: Problem,
        path: &str,
        inner: &str,
    ) -> Result<(), Stop> {
        self.problems += 1;
        self.send(&Message::Problem {
            problem,
            path: shown(path),
            inner: shown(inner),
        })
    }

    /// Copy `src` to the next `<job>/<n>`, hashing it; `check` as for [`copy_hashed`], with the
    /// free-space rule added. A copy that stops leaves no staged file.
    pub(crate) fn stage_from(
        &mut self,
        src: &mut dyn Read,
        keep_text: bool,
        check: &mut dyn FnMut(u64, u64) -> Result<(), Halt>,
    ) -> Result<Staged, CopyError> {
        space_left(&*self.stage, SPACE_CHECK_BYTES).map_err(CopyError::Halt)?;
        let id = self.next_id;
        self.next_id += 1;
        let file = self.stage.create(id).map_err(CopyError::Write)?;
        // One byte past the cap is enough to tell that a descriptor is too big; the job's budget
        // may leave less room than that.
        let room =
            (MAX_DESCRIPTOR + 1).min(self.limits.descriptor_text.saturating_sub(self.text_held));
        let mut out = Keep {
            file,
            text: keep_text.then(Vec::new),
            room: room as usize,
        };
        let stage = &*self.stage;
        // Written bytes the last look at the free space allowed for.
        let mut allowed = SPACE_CHECK_BYTES;
        let copied = copy_hashed(src, &mut out, &mut |written, next| {
            if written.saturating_add(next) > allowed {
                space_left(stage, SPACE_CHECK_BYTES)?;
                allowed = written.saturating_add(SPACE_CHECK_BYTES);
            }
            check(written, next)
        });
        drop(out.file);
        let (size, hashes) = match copied {
            Ok(done) => done,
            Err(e) => {
                let _ = self.stage.remove(id);
                return Err(e);
            }
        };
        self.staged.insert(id);
        self.files += 1;
        self.bytes += size;
        let text = out.text.map(|t| {
            let kept = t.len() as u64;
            if kept > MAX_DESCRIPTOR {
                Err(Problem::SetBad)
            } else if kept < size {
                // Cut short by the budget, not by its own size.
                Err(Problem::TooManySets)
            } else {
                self.text_held += kept;
                Ok(t)
            }
        });
        Ok(Staged {
            id,
            size,
            hashes,
            text,
        })
    }

    /// The descriptor bytes of `found` given back to the budget (their sets are recognised, or
    /// their archive refused).
    pub(crate) fn release(&mut self, found: &[Found]) {
        let held: u64 = found
            .iter()
            .filter_map(|f| match &f.staged.as_ref()?.text {
                Some(Ok(t)) => Some(t.len() as u64),
                _ => None,
            })
            .sum();
        self.text_held = self.text_held.saturating_sub(held);
    }

    /// `progress` when a second has passed since the last one (after each staged file).
    pub(crate) fn progress(&mut self) -> Result<(), Stop> {
        let now = (self.now)();
        if now.saturating_sub(self.last_progress) < PROGRESS_EVERY {
            return Ok(());
        }
        self.last_progress = now;
        self.send(&Message::Progress {
            files: self.files,
            bytes: self.bytes,
        })
    }

    /// A staged file no entry will keep.
    pub(crate) fn unstage(&mut self, id: u32) {
        if self.staged.remove(&id) {
            let _ = self.stage.remove(id);
        }
    }

    /// Step 3 for one folder: its sets and loose files become entries to be, its refused
    /// descriptors problems.
    pub(crate) fn collect(&mut self, place: &Place, found: Vec<Found>) -> Result<(), Stop> {
        let items: Vec<Item> = found
            .iter()
            .map(|f| Item {
                name: &f.name,
                kind: f.kind,
                text: match f.staged.as_ref().and_then(|s| s.text.as_ref()) {
                    Some(Ok(t)) => Ok(t),
                    Some(Err(p)) => Err(*p),
                    // Not a descriptor (never looked at).
                    None => Err(Problem::SetBad),
                },
            })
            .collect();
        let recognised = sets::recognise(&items);
        drop(items);
        self.release(&found);
        for (i, p) in recognised.problems {
            let (path, inner) = place.of(&found[i].name);
            self.problem(p, &path, &inner)?;
        }
        let member = |i: usize| {
            let f = &found[i];
            f.staged.as_ref().map(|s| Member {
                staged: s.id,
                name: f.name.clone(),
                size: s.size,
                hashes: s.hashes,
            })
        };
        for set in recognised.sets {
            let members: Option<Vec<Member>> = set.members.iter().map(|&i| member(i)).collect();
            let primary = set.members.iter().position(|&i| i == set.primary);
            if let (Some(members), Some(primary)) = (members, primary) {
                let (path, inner) = place.of(&found[set.members[0]].name);
                self.entries.push(Entry {
                    kind: match set.kind {
                        SetKind::Cue => EntryKind::Cue,
                        SetKind::Gdi => EntryKind::Gdi,
                        SetKind::M3u => EntryKind::M3u,
                    },
                    path,
                    inner,
                    primary: primary as u16,
                    // At most MAX_MEMBERS (a set has no more members, each disc one of them).
                    discs: set.discs as u16,
                    members,
                });
            }
        }
        for i in recognised.loose {
            if let Some(m) = member(i) {
                let (path, inner) = place.of(&found[i].name);
                self.entries.push(Entry {
                    kind: EntryKind::File,
                    path,
                    inner,
                    primary: 0,
                    discs: sets::LOOSE_DISCS as u16,
                    members: vec![m],
                });
            }
        }
        Ok(())
    }

    /// Steps 4 and 5 (`done` itself is sent by [`run`]).
    fn finish(&mut self, walked: usize) -> Result<Done, Stop> {
        let entries = std::mem::take(&mut self.entries);
        let (sets, loose): (Vec<Entry>, Vec<Entry>) =
            entries.into_iter().partition(|e| e.kind != EntryKind::File);
        let mut kept = Vec::new();
        let mut dropped = Vec::new();
        let mut set_keys: HashSet<Vec<[u8; 20]>> = HashSet::new();
        let mut member_hashes: HashSet<[u8; 20]> = HashSet::new();
        for e in sets {
            let mut key: Vec<[u8; 20]> = e.members.iter().map(|m| m.hashes.sha1).collect();
            key.sort_unstable();
            if set_keys.insert(key) {
                member_hashes.extend(e.members.iter().map(|m| m.hashes.sha1));
                kept.push(e);
            } else {
                dropped.push(e);
            }
        }
        let mut loose_hashes: HashSet<[u8; 20]> = HashSet::new();
        for e in loose {
            let sha1 = e.members[0].hashes.sha1;
            if member_hashes.contains(&sha1) || !loose_hashes.insert(sha1) {
                dropped.push(e);
            } else {
                kept.push(e);
            }
        }
        for e in &dropped {
            self.problem(Problem::Duplicate, &e.path, &e.inner)?;
        }
        let keep: BTreeSet<u32> = kept
            .iter()
            .flat_map(|e| e.members.iter().map(|m| m.staged))
            .collect();
        let unkept: Vec<u32> = self.staged.difference(&keep).copied().collect();
        for id in unkept {
            self.unstage(id);
        }
        for e in &kept {
            self.send(&Message::Entry(e.clone()))?;
        }
        Ok(Done {
            walked: u32::try_from(walked).unwrap_or(u32::MAX),
            entries: kept.len() as u32,
            problems: self.problems,
            bytes: kept
                .iter()
                .flat_map(|e| e.members.iter().map(|m| m.size))
                .sum(),
        })
    }
}

/// The staged file, and a descriptor's first `room` bytes kept while it is written.
struct Keep {
    file: Box<dyn io::Write>,
    text: Option<Vec<u8>>,
    room: usize,
}

impl io::Write for Keep {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        let n = self.file.write(buf)?;
        if let Some(text) = &mut self.text {
            let room = self.room.saturating_sub(text.len());
            text.extend_from_slice(&buf[..n.min(room)]);
        }
        Ok(n)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.file.flush()
    }
}

/// The size cap of every staged file, loose or unpacked: `next` more bytes of one that has
/// `written` must stay within `limits.member_bytes`.
pub(crate) fn member_fits(limits: &Limits, written: u64, next: u64) -> Result<(), Halt> {
    if written.saturating_add(next) > limits.member_bytes {
        Err(Halt::Problem(Problem::MemberTooLarge))
    } else {
        Ok(())
    }
}

/// A copy error that ends the job.
pub(crate) fn fatal(e: CopyError) -> Stop {
    match e {
        CopyError::Halt(Halt::Failure(f)) => Stop::Failure(f),
        // A problem is never fatal; the caller handles it first.
        CopyError::Halt(Halt::Problem(_)) | CopyError::Write(_) | CopyError::Read(_) => {
            Stop::Failure(Failure::StageFailed)
        }
    }
}
