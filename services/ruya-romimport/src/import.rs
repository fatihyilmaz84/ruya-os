//! One request, an import job or a scan (a check is [`crate::check`]'s), over injected I/O ([`Drive`] for the drive's folder,
//! [`Stage`] for `<job>/`, [`Sink`] for the connection, a clock), so every rule runs on every
//! host; `main.rs` has the Linux implementations. The import's groups and the scan's records are
//! ADR-048 A16; which file is a game, and of which group, is `ruya_systems::Systems::group_signed`
//! for a file on the drive and `Systems::group` for an archive member (A18 point 5).
//!
//! 1. **Walk** the drive with `ruya_fs::walk` (the one bounded walker: names and sizes only, never
//!    over a link or a mount) within `MAX_WALKED` entries, [`MAX_DEPTH`] levels and
//!    [`WALK_TIME`]. Every path passes [`names::check`]; a hidden one is skipped, a link or a
//!    device is a problem and never opened. The walk's own error text (it names paths of the
//!    drive and `/proc/self/fd/N`) is never sent or logged: an unreadable folder is the problem
//!    `unreadable` with its path as [`names::shown`] makes it. When the request says `leave_out`, the
//!    console's own folder is not there for the walk ([`Beside`]; ADR-048 A42.11): the drive is a
//!    location, and its games are the collection's already.
//! 2. **Read** each folder, in name order: a `zip` or `7z` is opened ([`crate::archive`]: its
//!    header first, and only what the request needs of its data); of the other files only the set
//!    descriptors are read (at most `MAX_DESCRIPTOR` each, and within `descriptor_text` for all the
//!    job holds at once, else `too-many-sets`), into memory.
//! 3. **Recognise** the folder's sets ([`crate::sets`]); each set and each loose file is one entry
//!    to be, of the group `Systems::group_signed` gives it on the drive: a file whose name needs its
//!    bytes (A20: a disc image or a `signed_extensions` one, and a set's boot track that needs a
//!    system) is opened and its signature read (A18 points 4 and 5, through
//!    `ruya_systems::OpenOnRead`, so no other file is opened), and one whose boot track does not open
//!    or read is the problem `unreadable`. An archive member's group is its name's
//!    (`Systems::group`, never signed: its bytes are known only once unpacked; an Unchecked member
//!    is `""` and the mover signs it, A20 point 6). A file or archive member that is not a game
//!    (outside A20 point 1's allowlist, or no signature held) is counted in `not_games`, one each,
//!    and never staged; so is a descriptor that names nothing (A20 point 5). `scan-done` and `done`
//!    both carry the count: of one drive it is the same number.
//! 4. A **scan** sends each entry as `scan-entry` (its group, its members' names and sizes, never
//!    their bytes), each set with a missing member as `scan-incomplete` (at most
//!    `MAX_INCOMPLETE`), then `scan-done`. It copies, hashes and stages nothing (A16 point 2).
//! 5. An **import** stages the members of the entries of its wanted groups only (each copied to
//!    `<job>/<n>` and hashed, at most `member_bytes`; a descriptor staged again is held to the
//!    bytes recognised, else `set-bad`; an entry with a member the walk says is larger is refused
//!    before anything of it is copied, by the rule of the scan's records). It tells its progress as
//!    it writes ([`Meter`]: before the first file, then at most once a second, inside a file too),
//!    in bytes of the entries a scan would have sent of these groups. Then every staged file no entry
//!    keeps is removed, and it sends every entry, the playlists first, then the other sets, then the
//!    files, each in the walk's order, and `done` with the totals. It compares no entry with
//!    another: what is a duplicate is `ruya-gamedata`'s mover's to decide, in this order (ADR-048
//!    A30 point 1): a disc is judged after the playlist that may hold it, and a file after the
//!    disc, wherever on the drive they are.
//!
//! A [`Failure`] ends either with `failed`; the files staged so far stay for `ruya-gamedata` to
//! remove with `<job>/`.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::io::{self, Read, Seek};
use std::sync::atomic::AtomicBool;
use std::time::Duration;

use ruya_fs::walk::{self, walk, DirSource, Listing, Meta, ScanSource};
use ruya_fs::Kind;
use ruya_ids::LOCATION_HOME;
use ruya_systems::{Boot, Group, OpenOnRead, Systems};

use crate::digest::{Digests, Hashing};
use crate::limits::{
    Limits, MAX_DEPTH, MAX_DESCRIPTOR, MAX_JOURNALLED_PROBLEMS, PROGRESS_EVERY, WALK_TIME,
};
use crate::names::{self, archive_kind, shown, Names};
use crate::problem::{Failure, Problem};
use crate::sets::{self, set_kind, Item, ItemKind, Recognised};
use crate::stage::{copy, copy_hashed, drain, space_left, CopyError, Halt, Stage};
use crate::wire::{
    Done, Entry, EntryKind, Member, Message, Request, ScanDone, ScanEntry, ScanIncomplete,
    ScanMember, MAX_INCOMPLETE, MAX_MISSING,
};

/// The drive: the walk's names and sizes, and the one open of a regular file.
pub trait Drive: ScanSource {
    type File: Read + Seek;
    /// The regular file `rel` (a path the walk gave), opened without following a link.
    fn open(&self, rel: &str) -> io::Result<Self::File>;
}

/// The drive without the console's own folder ([`LOCATION_HOME`], ASCII case ignored: exFAT, FAT and
/// NTFS keep case and do not compare it) when it is `left_out`: no listing gives the folder, so nothing
/// of it is looked at or counted.
struct Beside<'a, D> {
    drive: &'a D,
    left_out: bool,
}

impl<D: ScanSource> ScanSource for Beside<'_, D> {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        let mut listing = self.drive.list(dir, max, stop)?;
        if self.left_out {
            listing
                .names
                .retain(|name| !walk::join(dir, name).eq_ignore_ascii_case(LOCATION_HOME));
        }
        Ok(listing)
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        self.drive.stat(path)
    }
}

/// The connection to `ruya-gamedata`, and the helper's journal.
pub trait Sink {
    fn send(&mut self, msg: &Message) -> io::Result<()>;
    /// One line for the journal: a problem, with the entry it is about as [`shown`] makes it
    /// ([`Job::problem_because`]).
    fn journal(&mut self, line: &str);
    /// The names a refused set gives that are its problem ([`sets::Recognised::at_fault`], each as
    /// [`shown`] makes it), just before the set's `Message::Problem`, which has no names. For a
    /// caller in this process (`ruya-pack rom-hash`): the helper's connection does not carry them.
    fn at_fault(&mut self, _names: Vec<String>) {}
}

/// The messages alone (the journal lines are not kept).
impl Sink for Vec<Message> {
    fn send(&mut self, msg: &Message) -> io::Result<()> {
        self.push(msg.clone());
        Ok(())
    }

    fn journal(&mut self, _line: &str) {}
}

/// How a request ended (the last message sent).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Ended {
    Done(Done),
    Scanned(ScanDone),
    /// A check; its last message is `done` too.
    Checked(Done),
    Failed(Failure),
}

impl Ended {
    /// The message that ends the connection.
    pub(crate) fn message(&self) -> Message {
        match self {
            Ended::Done(d) | Ended::Checked(d) => Message::Done(*d),
            Ended::Scanned(d) => Message::ScanDone(*d),
            Ended::Failed(f) => Message::Failed(*f),
        }
    }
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
    pub digests: Digests,
}

/// A descriptor's bytes, or why they were not read (as [`crate::sets::Item`]'s `text`).
pub(crate) type Text = Result<Vec<u8>, Problem>;

/// One name of a folder for set recognition.
#[derive(Debug, Clone)]
pub(crate) struct Found {
    pub name: String,
    pub kind: ItemKind,
    /// Its size: the walk's, an archive header's, or what was staged.
    pub size: u64,
    /// A set descriptor's bytes (`None` for every other file).
    pub text: Option<Text>,
    /// The staged file, once it is.
    pub staged: Option<Staged>,
}

impl Found {
    pub(crate) fn new(name: &str, kind: ItemKind, size: u64) -> Found {
        Found {
            name: name.to_owned(),
            kind,
            size,
            text: None,
            staged: None,
        }
    }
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

/// A set or a loose file of a folder: indices into the folder's [`Found`]s, the descriptor first.
pub(crate) struct Shape {
    pub(crate) kind: EntryKind,
    pub(crate) members: Vec<usize>,
    /// The primary's position in `members`.
    pub(crate) primary: usize,
    /// The boot track's position in `members`, and the byte it is read from.
    boot: usize,
    boot_at: u64,
    pub(crate) discs: usize,
}

impl Shape {
    /// The name of the descriptor that names its primary, and the primary's: what
    /// `Systems::group` decides by.
    pub(crate) fn named<'a>(&self, found: &'a [Found]) -> (&'a str, &'a str) {
        let names = self.members.iter().map(|&i| found[i].name.as_str());
        let primary = &found[self.members[self.primary]].name;
        (ruya_ids::disc_descriptor(names), primary)
    }
}

/// An entry to be.
struct Candidate {
    shape: Shape,
    /// A system id, or `""`.
    group: String,
    /// The wire's mark (`ScanEntry::unchecked`).
    unchecked: bool,
}

/// What the wire's `progress` tells of an import: how many of the bytes of its entries, by the sizes
/// a scan gives them (`ScanEntry`), are behind it. An entry that is refused or not kept is behind it
/// as a staged one is, so the count comes to a scan's sum whatever became of the files.
#[derive(Debug, Default)]
pub(crate) struct Meter {
    /// Files staged; a check's, read whole.
    pub(crate) files: u32,
    /// The bytes of the entries that are done with.
    settled: u64,
    /// Bytes written for what is not done with yet: a drive's entry, an archive's files. A check
    /// settles nothing: all it has read.
    pub(crate) open: u64,
    /// Bytes written into the staging folder, whatever became of them; a check's, read.
    pub(crate) copied: u64,
    /// When the last message went out (`None`: none did, so the first goes out at once).
    told: Option<Duration>,
}

impl Meter {
    /// `bytes` of entries are done with, and what was open was theirs.
    pub(crate) fn settle(&mut self, bytes: u64) {
        self.open = 0;
        self.settled = self.settled.saturating_add(bytes);
    }

    /// The message, when none went out in the last [`PROGRESS_EVERY`].
    pub(crate) fn tell(&mut self, sink: &mut dyn Sink, now: Duration) -> io::Result<()> {
        if self
            .told
            .is_some_and(|told| now.saturating_sub(told) < PROGRESS_EVERY)
        {
            return Ok(());
        }
        self.told = Some(now);
        sink.send(&Message::Progress {
            files: self.files,
            bytes: self.settled.saturating_add(self.open),
            copied: self.copied,
        })
    }
}

pub(crate) struct Job<'a> {
    pub(crate) limits: Limits,
    pub(crate) request: &'a Request,
    pub(crate) systems: &'a Systems,
    stage: &'a mut dyn Stage,
    sink: &'a mut dyn Sink,
    now: &'a dyn Fn() -> Duration,
    next_id: u32,
    staged: BTreeSet<u32>,
    pub(crate) meter: Meter,
    problems: u32,
    entries: Vec<Entry>,
    /// Descriptor bytes read and not yet released, within `limits.descriptor_text`.
    text_held: u64,
    /// Files that are not games: what [`Job::recognise`] finds, and for an import the archive
    /// members it never reads ([`crate::archive`]), so a scan and an import of a drive agree.
    pub(crate) not_games: u32,
    incomplete: u32,
}

/// Runs one request under [`Limits::A11`] and sends every message, the last one included; the
/// error is a connection that went away (the job then ends without a word: nobody is listening).
/// A scan and a check are given a [`Stage`] too (`main.rs`: [`crate::stage::NoStage`]) and never call it.
pub fn run<D: Drive>(
    drive: &D,
    systems: &Systems,
    request: &Request,
    stage: &mut dyn Stage,
    sink: &mut dyn Sink,
    now: &dyn Fn() -> Duration,
) -> io::Result<Ended> {
    run_with(drive, systems, request, stage, sink, now, Limits::A11)
}

/// [`run`] under other limits (the tests' small numbers).
pub fn run_with<D: Drive>(
    drive: &D,
    systems: &Systems,
    request: &Request,
    stage: &mut dyn Stage,
    sink: &mut dyn Sink,
    now: &dyn Fn() -> Duration,
    limits: Limits,
) -> io::Result<Ended> {
    if let Request::Check(sets) = request {
        return crate::check::run(drive, systems, sets, sink, now, limits);
    }
    let mut job = Job {
        limits,
        request,
        systems,
        stage,
        sink,
        now,
        next_id: 1,
        staged: BTreeSet::new(),
        meter: Meter::default(),
        problems: 0,
        entries: Vec::new(),
        text_held: 0,
        not_games: 0,
        incomplete: 0,
    };
    let ended = match job.job(drive) {
        Ok(ended) => ended,
        Err(Stop::Failure(f)) => Ended::Failed(f),
        Err(Stop::Gone(e)) => return Err(e),
    };
    job.sink.send(&ended.message())?;
    Ok(ended)
}

/// What the walk found: each folder's names with their kinds and sizes (the root is `""`), its
/// problems, and what it saw.
#[derive(Default)]
struct Walked {
    folders: BTreeMap<String, Vec<(String, ItemKind, u64)>>,
    problems: Vec<(Problem, String)>,
    count: usize,
    /// Regular files and folders it saw (hidden ones and the root aside).
    files: u32,
    folders_seen: u32,
}

impl Job<'_> {
    fn scanning(&self) -> bool {
        matches!(self.request, Request::Scan { .. })
    }

    fn job<D: Drive>(&mut self, drive: &D) -> Result<Ended, Stop> {
        let walked = self.walk(drive)?;
        let (count, files, folders) = (walked.count, walked.files, walked.folders_seen);
        for (folder, mut names) in walked.folders {
            names.sort_by(|a, b| a.0.cmp(&b.0));
            let mut found = Vec::new();
            for (name, kind, size) in names {
                if kind == ItemKind::File {
                    if let Some(archive) = archive_kind(&name) {
                        let path = ruya_fs::walk::join(&folder, &name);
                        crate::archive::open(self, drive, &path, archive)?;
                        continue;
                    }
                }
                found.push(Found::new(&name, kind, size));
            }
            let place = Place {
                archive: None,
                folder: &folder,
            };
            self.read_descriptors(drive, &place, &mut found)?;
            self.settle(&place, found, Some(drive))?;
        }
        if self.scanning() {
            return Ok(Ended::Scanned(ScanDone {
                files,
                folders,
                not_games: self.not_games,
                incomplete: self.incomplete,
                problems: self.problems,
            }));
        }
        self.finish(count).map(Ended::Done)
    }

    /// Step 1.
    fn walk<D: Drive>(&mut self, drive: &D) -> Result<Walked, Stop> {
        let limits = walk::Limits {
            depth: MAX_DEPTH,
            entries: self.limits.walked,
            time: WALK_TIME,
        };
        let beside = Beside {
            drive,
            left_out: match self.request {
                Request::Import { leave_out, .. } | Request::Scan { leave_out } => *leave_out,
                Request::Check(_) => false,
            },
        };
        let mut w = Walked::default();
        // Folders whose names were refused or hidden: nothing below them is looked at.
        let mut refused: HashSet<String> = HashSet::new();
        let mut too_deep = false;
        let outcome = walk(
            &beside,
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
                if checked != Ok(Names::Hidden) {
                    match meta.kind {
                        Kind::File => w.files += 1,
                        Kind::Dir => w.folders_seen += 1,
                        Kind::Link | Kind::Other => {}
                    }
                }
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
                    .push(((*name).to_owned(), kind, meta.size));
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

    /// Step 2 for a folder of the drive: each descriptor's bytes read into memory. One that cannot
    /// be opened or read is the problem `unreadable` and leaves the folder (its tracks are then
    /// loose files, as when it is not there).
    fn read_descriptors<D: Drive>(
        &mut self,
        drive: &D,
        place: &Place,
        found: &mut Vec<Found>,
    ) -> Result<(), Stop> {
        let mut unreadable = Vec::new();
        for (i, f) in found.iter_mut().enumerate() {
            if f.kind != ItemKind::File || set_kind(&f.name).is_none() {
                continue;
            }
            let (path, _) = place.of(&f.name);
            let read = match drive.open(&path) {
                Ok(mut file) => self.read_text(&mut file, &mut |_, _| Ok(())),
                Err(e) => Err(CopyError::Read(e)),
            };
            match read {
                Ok(text) => f.text = Some(text),
                Err(CopyError::Read(_)) => unreadable.push((i, path)),
                Err(e) => return Err(fatal(e)),
            }
        }
        for (i, path) in unreadable.into_iter().rev() {
            found.remove(i);
            self.problem(Problem::Unreadable, &path, "")?;
        }
        Ok(())
    }

    /// A descriptor's bytes, read from `src` into memory: at most `MAX_DESCRIPTOR` (one byte past
    /// it is [`Problem::SetBad`]) and within what the job's `descriptor_text` leaves (past it,
    /// [`Problem::TooManySets`]); `check` as for [`copy`] (an archive's limits). The bytes
    /// kept count against the budget until [`Job::release`]. `src` is read no further than one
    /// byte past what is kept.
    pub(crate) fn read_text(
        &mut self,
        src: &mut dyn Read,
        check: &mut dyn FnMut(u64, u64) -> Result<(), Halt>,
    ) -> Result<Text, CopyError> {
        let left = self.limits.descriptor_text.saturating_sub(self.text_held);
        let text = descriptor_text(src, left, check)?;
        self.text_held += text.as_ref().map_or(0, |t| t.len() as u64);
        Ok(text)
    }

    /// The regular file `path` of the drive, named `name`, staged; `None` (and the problem sent) when it cannot be read.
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
        match self.stage_from(&mut file, name, false, &mut cap) {
            Ok((staged, _)) => Ok(Some(staged)),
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
        self.problem_because(problem, path, inner, "")
    }

    /// [`Self::problem`], and `why` in its journal line (what the reader refused, when the wire's
    /// name says less: the zip reader's code and message behind a `bad-archive`). The first
    /// [`MAX_JOURNALLED_PROBLEMS`] of a request are journalled with their entry (RUY-1868).
    pub(crate) fn problem_because(
        &mut self,
        problem: Problem,
        path: &str,
        inner: &str,
        why: &str,
    ) -> Result<(), Stop> {
        self.problems += 1;
        let (path, inner) = (shown(path), shown(inner));
        journal_problem(
            &mut *self.sink,
            self.problems,
            problem,
            (&path, &inner),
            why,
        );
        self.send(&Message::Problem {
            problem,
            path,
            inner,
        })
    }

    /// Copy `src`, a file named `name`, to the next `<job>/<n>`, hashing it under the copier-header
    /// rule of the system its name gives it (ADR-048 A23; whether the file is a set's member, which
    /// has no header, is not known yet for an archive's: [`Job::entry`] takes the hashes it
    /// needs); `check` as for [`copy`], with the free-space rule added. With `keep_text` the bytes are also kept as a descriptor's, as
    /// [`Job::read_text`] keeps them. The progress is told before the first piece, before each piece
    /// and after the last ([`Meter`]). A copy that stops leaves no staged file.
    pub(crate) fn stage_from(
        &mut self,
        src: &mut dyn Read,
        name: &str,
        keep_text: bool,
        check: &mut dyn FnMut(u64, u64) -> Result<(), Halt>,
    ) -> Result<(Staged, Option<Text>), CopyError> {
        self.tick().map_err(CopyError::Halt)?;
        // Written bytes the last look at the free space allowed for.
        let mut allowed = space_left(&*self.stage, 0).map_err(CopyError::Halt)?;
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
        let (meter, sink, now) = (&mut self.meter, &mut *self.sink, self.now);
        let (before, wrote) = (meter.open, meter.copied);
        let system = self.systems.group(name, name).id().unwrap_or("");
        let hashing = Hashing::new(self.systems, system);
        let copied = copy_hashed(src, &mut out, hashing, &mut |written, next| {
            if written.saturating_add(next) > allowed {
                allowed = written.saturating_add(space_left(stage, next)?);
            }
            check(written, next)?;
            meter.open = before.saturating_add(written);
            meter.copied = wrote.saturating_add(written);
            meter.tell(sink, now()).map_err(Halt::Gone)
        });
        drop(out.file);
        let (size, digests) = match copied {
            Ok(done) => done,
            Err(e) => {
                self.meter.open = before;
                let _ = self.stage.remove(id);
                return Err(e);
            }
        };
        self.staged.insert(id);
        self.meter.files += 1;
        self.meter.open = before.saturating_add(size);
        self.meter.copied = wrote.saturating_add(size);
        self.tick().map_err(CopyError::Halt)?;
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
        Ok((Staged { id, size, digests }, text))
    }

    /// The descriptor bytes of `found` given back to the budget (their sets are recognised, or
    /// their archive refused).
    pub(crate) fn release(&mut self, found: &[Found]) {
        let held: u64 = found
            .iter()
            .filter_map(|f| match &f.text {
                Some(Ok(t)) => Some(t.len() as u64),
                _ => None,
            })
            .sum();
        self.text_held = self.text_held.saturating_sub(held);
    }

    /// An import's `progress`, when it is time for one ([`Meter::tell`]); a scan has none.
    pub(crate) fn tick(&mut self) -> Result<(), Halt> {
        if self.scanning() {
            return Ok(());
        }
        self.meter
            .tell(&mut *self.sink, (self.now)())
            .map_err(Halt::Gone)
    }

    /// A staged file no entry will keep.
    pub(crate) fn unstage(&mut self, id: u32) {
        if self.staged.remove(&id) {
            let _ = self.stage.remove(id);
        }
    }

    /// Steps 3 to 5 for one folder: its sets and loose files become entries to be (a scan's
    /// records, or an import's entries of the wanted groups), its refused descriptors problems
    /// (a scan's sets with a missing member `scan-incomplete`). `drive` is the drive a folder of it
    /// is staged from; `None` for a folder of an archive, whose files were staged as it was
    /// unpacked: those no entry keeps are removed here.
    pub(crate) fn settle<D: Drive>(
        &mut self,
        place: &Place,
        found: Vec<Found>,
        drive: Option<&D>,
    ) -> Result<(), Stop> {
        let candidates = self.recognise(place, &found, drive)?;
        if self.scanning() {
            for c in candidates {
                self.scan_entry(place, &found, c)?;
            }
        } else {
            let mut kept = HashSet::new();
            for c in candidates {
                if let Some(entry) = self.entry(place, &found, c, drive)? {
                    kept.extend(entry.members.iter().map(|m| m.staged));
                    self.entries.push(entry);
                }
            }
            for s in found.iter().filter_map(|f| f.staged.as_ref()) {
                if !kept.contains(&s.id) {
                    self.unstage(s.id);
                }
            }
        }
        self.release(&found);
        Ok(())
    }

    /// Step 3: the folder's entries to be, each with its group; the refused descriptors told. An
    /// entry of a folder on the drive (`drive` given) gets `Systems::group_signed`'s group, its
    /// boot track opened only when the matcher reads it (A18 point 5 and A29, never a gdi's: A26; one that does not open
    /// or read is `unreadable`, and no entry); one of an archive's folder (`drive` none) its
    /// name's, `Systems::group`: its bytes are known only once unpacked, and the mover signs it.
    fn recognise<D: Drive>(
        &mut self,
        place: &Place,
        found: &[Found],
        drive: Option<&D>,
    ) -> Result<Vec<Candidate>, Stop> {
        let mut recognised = recognised(found);
        let scanning = self.scanning();
        let at_fault = std::mem::take(&mut recognised.at_fault);
        let mut at_fault: HashMap<usize, Vec<String>> = at_fault.into_iter().collect();
        let mut incomplete = Vec::new();
        for (i, p) in std::mem::take(&mut recognised.problems) {
            let names = at_fault.remove(&i).unwrap_or_default();
            if scanning && p == Problem::MemberMissing {
                incomplete.push((i, names));
                continue;
            }
            if p == Problem::SetEmpty {
                // A descriptor of nothing is not a game (A20 point 5), never a problem.
                self.not_games += 1;
                continue;
            }
            let (path, inner) = place.of(&found[i].name);
            if !names.is_empty() {
                self.sink.at_fault(names.iter().map(|n| shown(n)).collect());
            }
            self.problem(p, &path, &inner)?;
        }
        for (d, missing) in incomplete {
            self.incomplete_set(&found[d].name, &missing)?;
        }
        let shapes = shapes(recognised, found);
        let mut candidates = Vec::with_capacity(shapes.len());
        for shape in shapes {
            let (descriptor, name) = shape.named(found);
            let group = match drive {
                Some(drive) => {
                    let boot = Boot {
                        name: &found[shape.members[shape.boot]].name,
                        at: shape.boot_at,
                    };
                    let (path, _) = place.of(boot.name);
                    let mut src = OpenOnRead::new(|| drive.open(&path));
                    match self.systems.group_signed(descriptor, name, boot, &mut src) {
                        Ok(signed) => signed.group,
                        Err(_) => {
                            self.problem(Problem::Unreadable, &path, "")?;
                            continue;
                        }
                    }
                }
                None => self.systems.group(descriptor, name),
            };
            // An Unchecked archive member is "" (A20 point 6): the mover signs it once unpacked,
            // and a scan marks it (A25 point 1). `group_signed` never answers Unchecked.
            let unchecked = group == Group::Unchecked;
            let group = match group {
                Group::System(id) => id.to_owned(),
                Group::NeedsSystem | Group::Unchecked => String::new(),
                Group::NotAGame => {
                    self.not_games += 1;
                    continue;
                }
            };
            candidates.push(Candidate {
                shape,
                group,
                unchecked,
            });
        }
        Ok(candidates)
    }

    /// A scan's set with a missing member (A16 point 5): counted, and named while fewer than
    /// `MAX_INCOMPLETE` were.
    fn incomplete_set(&mut self, descriptor: &str, missing: &[String]) -> Result<(), Stop> {
        self.incomplete += 1;
        if self.incomplete as usize > MAX_INCOMPLETE {
            return Ok(());
        }
        self.send(&Message::ScanIncomplete(ScanIncomplete {
            title: shown(ruya_systems::title(descriptor)),
            missing: missing.iter().take(MAX_MISSING).map(|m| shown(m)).collect(),
        }))
    }

    /// Whether every member of an entry is within the size cap, by the size the walk or the archive
    /// gave it: `member-too-large` told for each that is not. Such an entry is none, in a scan and
    /// in an import alike.
    fn fits(&mut self, place: &Place, found: &[Found], c: &Candidate) -> Result<bool, Stop> {
        let mut fits = true;
        for &i in &c.shape.members {
            if found[i].size > self.limits.member_bytes {
                fits = false;
                let (path, inner) = place.of(&found[i].name);
                self.problem(Problem::MemberTooLarge, &path, &inner)?;
            }
        }
        Ok(fits)
    }

    /// Step 4 for one entry: its record, when it fits.
    fn scan_entry(&mut self, place: &Place, found: &[Found], c: Candidate) -> Result<(), Stop> {
        if !self.fits(place, found, &c)? {
            return Ok(());
        }
        self.send(&Message::ScanEntry(ScanEntry {
            group: c.group,
            kind: c.shape.kind,
            unchecked: c.unchecked,
            // At most MAX_MEMBERS (a set has no more members, each disc one of them).
            discs: c.shape.discs as u16,
            members: c
                .shape
                .members
                .iter()
                .map(|&i| ScanMember {
                    name: found[i].name.clone(),
                    size: found[i].size,
                })
                .collect(),
        }))
    }

    /// Step 5 for one entry of an import: `None` when its group is not wanted, a member is too large
    /// or a member could not be staged (its problem told; what was staged for it is removed).
    fn entry<D: Drive>(
        &mut self,
        place: &Place,
        found: &[Found],
        c: Candidate,
        drive: Option<&D>,
    ) -> Result<Option<Entry>, Stop> {
        let wanted = match self.request {
            Request::Import { wanted, .. } => wanted.takes(&c.group),
            Request::Scan { .. } | Request::Check(_) => false,
        };
        if !wanted || !self.fits(place, found, &c)? {
            return Ok(None);
        }
        let c = c.shape;
        let mut members = Vec::with_capacity(c.members.len());
        let mut fresh = Vec::new();
        let mut whole = true;
        for &i in &c.members {
            let f = &found[i];
            let staged = match (&f.staged, drive) {
                (Some(s), _) => Some(s.clone()),
                (None, Some(drive)) => {
                    let (path, _) = place.of(&f.name);
                    let staged = self.stage_drive_file(drive, &path, &f.name)?;
                    if let Some(s) = &staged {
                        fresh.push(s.id);
                        if !same_text(f, s) {
                            // The descriptor changed between its read and its copy.
                            self.problem(Problem::SetBad, &path, "")?;
                            whole = false;
                            break;
                        }
                    }
                    staged
                }
                (None, None) => None,
            };
            let Some(s) = staged else {
                whole = false;
                break;
            };
            members.push(Member {
                staged: s.id,
                name: f.name.clone(),
                size: s.size,
                // A set's member is hashed whole, whatever its size (ADR-048 A23 point 3).
                hashes: match c.kind {
                    EntryKind::File => s.digests.dump(),
                    EntryKind::Cue | EntryKind::Gdi | EntryKind::M3u => s.digests.whole,
                },
            });
        }
        self.meter.settle(
            c.members
                .iter()
                .fold(0, |sum: u64, &i| sum.saturating_add(found[i].size)),
        );
        if !whole {
            for id in fresh {
                self.unstage(id);
            }
            return Ok(None);
        }
        let (path, inner) = place.of(&found[c.members[0]].name);
        Ok(Some(Entry {
            kind: c.kind,
            path,
            inner,
            primary: c.primary as u16,
            boot: c.boot as u16,
            boot_at: c.boot_at,
            // At most MAX_MEMBERS (a set has no more members, each disc one of them).
            discs: c.discs as u16,
            members,
        }))
    }

    /// Step 5's end (`done` itself is sent by [`run`]).
    fn finish(&mut self, walked: usize) -> Result<Done, Stop> {
        let mut kept = std::mem::take(&mut self.entries);
        // A stable sort: each kind stays in the walk's order.
        kept.sort_by_key(|e| match e.kind {
            EntryKind::M3u => 0,
            EntryKind::Cue | EntryKind::Gdi => 1,
            EntryKind::File => 2,
        });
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
            not_games: self.not_games,
        })
    }
}

/// A descriptor's bytes, as [`Job::read_text`] reads them, with `left` of the budget.
pub(crate) fn descriptor_text(
    src: &mut dyn Read,
    left: u64,
    check: &mut dyn FnMut(u64, u64) -> Result<(), Halt>,
) -> Result<Text, CopyError> {
    let room = (MAX_DESCRIPTOR + 1).min(left);
    let mut text = Vec::new();
    let kept = copy(&mut (&mut *src).take(room), &mut text, &mut |_| {}, check)?;
    if kept > MAX_DESCRIPTOR {
        return Ok(Err(Problem::SetBad));
    }
    if kept == room {
        // Cut by the budget, unless the file ends here.
        let more = drain(&mut (&mut *src).take(1), check)?;
        if more > 0 {
            return Ok(Err(Problem::TooManySets));
        }
    }
    Ok(Ok(text))
}

/// The journal line of a request's `nth` problem (the first is 1), when it gets one; `file` is its
/// path and its entry in an archive, both as [`shown`] makes them.
pub(crate) fn journal_problem(
    sink: &mut dyn Sink,
    nth: u32,
    problem: Problem,
    (path, inner): (&str, &str),
    why: &str,
) {
    if nth <= MAX_JOURNALLED_PROBLEMS {
        let mut line = format!("problem {problem}: {path:?}");
        if !inner.is_empty() {
            line.push_str(&format!(" entry {inner:?}"));
        }
        if !why.is_empty() {
            line.push_str(&format!(" ({})", shown(why)));
        }
        sink.journal(&line);
    } else if nth == MAX_JOURNALLED_PROBLEMS + 1 {
        sink.journal("further problems are counted, not journalled");
    }
}

/// The sets and loose files of a folder's names ([`sets::recognise`]).
pub(crate) fn recognised(found: &[Found]) -> Recognised {
    let items: Vec<Item> = found
        .iter()
        .map(|f| Item {
            name: &f.name,
            kind: f.kind,
            size: f.size,
            text: match &f.text {
                Some(Ok(t)) => Ok(t),
                Some(Err(p)) => Err(*p),
                // Not a descriptor (never looked at).
                None => Err(Problem::SetBad),
            },
        })
        .collect();
    sets::recognise(&items)
}

/// What was `recognised` among `found`, the sets first, each as an entry has it.
pub(crate) fn shapes(recognised: Recognised, found: &[Found]) -> Vec<Shape> {
    let mut out = Vec::with_capacity(recognised.sets.len() + recognised.loose.len());
    for set in recognised.sets {
        let place_of = |item| set.members.iter().position(|&i| i == item);
        let (Some(primary), Some(boot)) = (place_of(set.primary), place_of(set.boot.item)) else {
            continue;
        };
        out.push(Shape {
            kind: EntryKind::of(&found[set.members[0]].name),
            members: set.members,
            primary,
            boot,
            boot_at: set.boot.at,
            discs: set.discs,
        });
    }
    out.extend(recognised.loose.into_iter().map(|i| Shape {
        kind: EntryKind::File,
        members: vec![i],
        primary: 0,
        boot: 0,
        boot_at: 0,
        discs: sets::LOOSE_DISCS,
    }));
    out
}

/// Whether a file staged from the drive is the bytes recognised: a descriptor's text read before
/// (by its size and its three hashes); any other file has nothing to compare.
fn same_text(f: &Found, s: &Staged) -> bool {
    match &f.text {
        Some(Ok(text)) => text.len() as u64 == s.size && crate::digest::of(text) == s.digests.whole,
        _ => true,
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
        CopyError::Halt(Halt::Gone(e)) => Stop::Gone(e),
        // A problem is never fatal; the caller handles it first.
        CopyError::Halt(Halt::Problem(_)) | CopyError::Write(_) | CopyError::Read(_) => {
            Stop::Failure(Failure::StageFailed)
        }
    }
}

/// Whether an archive member the header lists is read (ADR-048 A16 points 2 and 6, A20 point 6):
/// a scan reads the set descriptors only; an import every member a set of its folder may name
/// (the folder holds a descriptor), and else a file of a wanted group by its name (an Unchecked
/// one is `""`). A member that is not a game by its name is never read, so an archive of such
/// members only is never unpacked.
pub(crate) fn reads_member(
    request: &Request,
    systems: &Systems,
    name: &str,
    folder_has_descriptor: bool,
) -> bool {
    if set_kind(name).is_some() {
        return true;
    }
    match request {
        Request::Scan { .. } | Request::Check(_) => false,
        Request::Import { wanted, .. } => {
            folder_has_descriptor
                || systems
                    .group(name, name)
                    .id()
                    .is_some_and(|g| wanted.takes(g))
        }
    }
}
