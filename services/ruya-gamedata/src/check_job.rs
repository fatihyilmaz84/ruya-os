//! The check of a location's folder (ADR-048 A42.11, RUY-2289): the games another console, or this one
//! before the location was removed, filed on a drive get their entries here, under the ids and systems their
//! folders have. AddLocation starts it (`location_changes.rs`) with what it found there by name alone; the
//! job (kind `rom-check`) runs on its own thread:
//!
//! 1. **Look** ([`Run::look`]): each set's folder is listed for the bytes of its files, the job's total, and
//!    an id of another entry is refused. What is in the folder is not judged: that is the helper's.
//! 2. **Ask** ([`Run::request`]) the import helper, in requests of at most [`Limits::sets`] sets or
//!    [`Limits::bytes`] (a larger set alone): its unit is ended after [`Limits::helper`].
//! 3. **Record** ([`Run::record`]) the answers, at the end of a request and every [`Limits::time`] while it
//!    runs: the entries of the sets that are games, in one write of the index, then their count in the job
//!    table, then `EntriesChanged`.
//!
//! **Nothing on the drive is changed**: this file has no call that writes there.
//!
//! **What comes back** is what the console filed there once, so only a set whose files an entry of its system
//! has exactly is a `duplicate` ([`SameEntries`], as SetSystem has it), and never a disc for the whole set that
//! holds it: that was filed before the set (A28 point 3), or here while the set is elsewhere. So the games of
//! a location that was removed all come back, in any order.
//!
//! **What ends early costs one set.** A request that ends without its last answer ended at the first set that
//! has none. That set is asked for once more alone, and is a problem when the helper ends at it again
//! ([`Problem::TookTooLong`] or `unreadable`).
//!
//! **A drive that leaves** makes the helper refuse every set after it: `unreadable`, and on FAT, where a folder
//! that does not read is an empty one, `not-one-game` too. So the drive is opened again, and must be the mount
//! that was attached, before anything of a batch is recorded, and before any set is refused for what was read
//! its device must answer too (`locations::open_answering`: the mount outlives a pull for a while). Else the
//! job ends `drive-gone`, and nothing is said of those sets.
//!
//! **Locks.** None while the drive is read. A batch takes `Shared::job` for its write, asked for again and
//! again, and judges anew what may have changed since the listing: the location is attached as it was, no
//! entry and no plan has the id, no entry has the game, and the index file is known to be what is in memory.
//!
//! **Cancel** closes the helper's connection. What was answered by then is filed, and stays; AddLocation of
//! the drive again goes on with the rest.
//!
//! Cost: a listing and a `stat` per file for each set, one `stat` per member more before it is filed, one
//! helper process per request (at most 256 sets), and one small read per batch that has a problem, per set
//! that does not list and per request that ended early. No lock is held for any of it.

use std::collections::{HashMap, HashSet, VecDeque};
use std::io;
use std::ops::ControlFlow;
use std::path::Path;
use std::time::{Duration, Instant};

use ruya_fs::{Dir, Kind};
use ruya_ids::MAX_SET_FOLDER_NAMES;
use ruya_jobs::rate::Rate;
use ruya_jobs::record::{STATUS_CANCELLED, STATUS_FAILED, STATUS_OK};
use ruya_romimport_wire::hashes::hex;
use ruya_romimport_wire::wire::{CheckSet, Checked, MAX_CHECK};
use ruya_romimport_wire::Problem as HelperProblem;
use ruya_systems::Systems;

use crate::check::{Answer, Heard, Told};
use crate::collection::{Collection, IndexWrite, Shared};
use crate::fsio::StateStore;
use crate::import::Ending;
use crate::index::{header_of, Change, Dump, Entry, Member, Shape};
use crate::jobs::{Control, Jobs, REASON_COLLECTION, REASON_HELPER};
use crate::layout::NEEDS_SYSTEM_DIR;
use crate::location_changes::Found;
use crate::locations::{
    open_answering, open_attached, plain, DriveSource, Mounted, OpenDrive, HOME,
};
use crate::mover::{problems, title_of, Problem as MoverProblem};
use crate::pending::Plan;
use crate::refusals::ProblemCode;
use crate::relocate::Problem as MoveProblem;
use crate::twins::SameEntries;

problems! {
    /// Why something in a location's folder gets no entry, beside the helper's own problems, `duplicate` and
    /// `index-full`: its stable code, then its reason.
    Problem {
        /// A set's hidden folder: a change of it was cut short, on this console or another.
        UnfinishedChange = "unfinished-change", "failed";
        /// Another entry has its id.
        IdTaken = "id-taken", "failed";
        /// In a system's folder: its name is no entry id, or it is a file.
        BadFolder = "bad-folder", "bad-name";
        /// A name in the console's folder that is no system of systems.toml.
        UnknownSystem = "unknown-system", "unsupported";
        /// The helper's time was over before the set, asked for alone, was read.
        TookTooLong = "took-too-long", "unreadable";
    }
}

/// How much is asked for, and recorded, at once.
#[derive(Debug, Clone, Copy)]
pub struct Limits {
    /// The sets of one request.
    pub sets: usize,
    /// Their bytes; a larger set is one alone.
    pub bytes: u64,
    /// How long answers wait to be recorded while the helper goes on.
    pub time: Duration,
    /// How long until a lock that somebody holds is asked for again.
    pub poll: Duration,
    /// How long the helper has for a request.
    pub helper: Duration,
}

impl Limits {
    /// The service's (ADR-048 A42.11). 8 GiB in the helper's hour is 2.4 MB/s, which the slowest stick reads.
    pub const SERVICE: Limits = Limits {
        sets: MAX_CHECK,
        bytes: 8 << 30,
        time: Duration::from_secs(30),
        poll: Duration::from_millis(250),
        // `RuntimeMaxSec` of ruya-romimport@.service (tests/units.rs of ruya-romimport holds them equal).
        helper: Duration::from_secs(3600),
    };
}

/// Asks the helper for a check of these sets in the console's folder on a drive ([`crate::check::ask`]).
pub type Ask<'a> =
    dyn FnMut(&Dir, Vec<CheckSet>, &Systems, &mut Told<'_>) -> io::Result<Heard> + 'a;

/// What is checked: a location, how its drive is attached, and what was found on it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Asked {
    pub location: String,
    pub at: Mounted,
    pub found: Found,
}

/// The job `id` of the table, which runs, and what it works with.
pub struct CheckJob<'a, S> {
    pub shared: &'a Shared,
    pub jobs: &'a Jobs,
    pub id: &'a str,
    pub control: &'a Control,
    pub drives: &'a S,
    pub store: &'a mut dyn StateStore,
    /// The entries of one batch are in the index (`EntriesChanged`'s `added`).
    pub announce: &'a dyn Fn(Vec<String>),
    pub limits: Limits,
    /// The largest index file the job may grow: `index::MAX_INDEX` (smaller in tests).
    pub index_cap: u64,
}

impl<S: DriveSource> CheckJob<'_, S> {
    /// Check what was `asked` through `ask` and end the job; `clock` is the time in Unix seconds, which every
    /// entry has as its `added`.
    pub fn run(self, ask: &mut Ask<'_>, asked: Asked, clock: &dyn Fn() -> i64) {
        let (jobs, id) = (self.jobs, self.id);
        let run = Run {
            job: self,
            location: asked.location,
            at: asked.at,
            added: u64::try_from(clock()).unwrap_or(0),
            progress: Progress::new(),
        };
        let (status, reason) = match run.steps(ask, asked.found) {
            Ok(()) => (STATUS_OK, ""),
            Err(Ended::Cancelled) => (STATUS_CANCELLED, ""),
            Err(Ended::Failed(reason)) => (STATUS_FAILED, reason),
        };
        jobs.finish(id, status, reason, clock());
    }
}

/// Why the job ends before its last set.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Ended {
    Cancelled,
    /// The job's reason. What was filed by then stays filed.
    Failed(&'static str),
}

const DRIVE_GONE: Ended = Ended::Failed(MoveProblem::DriveGone.code());
const NO_COLLECTION: Ended = Ended::Failed(REASON_COLLECTION);

/// A set that is to be asked for.
struct Wanted {
    set: CheckSet,
    /// The bytes of the files in its folder.
    bytes: u64,
    /// A request ended at it: it is asked for alone.
    alone: bool,
}

/// Why something gets no entry, and its path on the drive.
type Refused = (ProblemCode, String);

/// What the job has read (`RomJob::read`).
struct Progress {
    begun: Instant,
    rate: Rate,
    /// The bytes of the sets that are done with.
    behind: u64,
    /// The bytes read by the requests that ended.
    read: u64,
}

impl Progress {
    fn new() -> Progress {
        Progress {
            begun: Instant::now(),
            rate: Rate::default(),
            behind: 0,
            read: 0,
        }
    }
}

struct Run<'a, S> {
    job: CheckJob<'a, S>,
    location: String,
    at: Mounted,
    added: u64,
    progress: Progress,
}

/// The path on the drive of `name` in the folder of `set`, or of the folder (`""`).
fn path_of(set: &CheckSet, name: &str) -> String {
    let folder = format!("{HOME}/{}/{}", set.folder, set.id);
    match name {
        "" => folder,
        name => format!("{folder}/{name}"),
    }
}

/// The system of the sets in `folder`.
fn system_of(folder: &str) -> &str {
    match folder {
        NEEDS_SYSTEM_DIR => "",
        system => system,
    }
}

impl<S: DriveSource> Run<'_, S> {
    fn steps(mut self, ask: &mut Ask<'_>, found: Found) -> Result<(), Ended> {
        let systems = match self.job.shared.read() {
            Ok(c) => c.systems_file().clone(),
            Err(_) => return Err(NO_COLLECTION),
        };
        self.update(false, |job| job.refusals = found.refusals);
        let mut queue = self.look(found.sets)?;
        let total = queue.iter().fold(0, |sum, w| w.bytes.saturating_add(sum));
        self.update(false, |job| job.bytes_total = total);
        while !queue.is_empty() {
            let request = self.next(&mut queue);
            self.request(ask, &systems, request, &mut queue)?;
        }
        Ok(())
    }

    fn update(&self, save: bool, change: impl FnOnce(&mut crate::jobs::RomJob)) {
        self.job.jobs.update(self.job.id, save, change);
    }

    fn refuse(&self, (code, path): &Refused) {
        self.update(false, |job| job.refusals.add(*code, path, ""));
    }

    /// The console's folder on the drive, which must be mounted as it was.
    fn open(&self) -> Result<Dir, Ended> {
        self.home_on(open_attached(self.job.drives, &self.at))
    }

    /// The same before a set is refused for what was read of it: the drive must answer.
    fn open_answering(&self) -> Result<Dir, Ended> {
        self.home_on(open_answering(self.job.drives, &self.at))
    }

    fn home_on(&self, opened: Result<OpenDrive, String>) -> Result<Dir, Ended> {
        let home = opened.and_then(|drive| drive.home().map_err(|e| plain(&e.to_string())));
        home.map_err(|why| {
            eprintln!("ruya-gamedata: a check: the drive is lost: {why}");
            DRIVE_GONE
        })
    }

    /// Step 1: the sets to ask for, in the order they are asked for.
    fn look(&mut self, sets: Vec<CheckSet>) -> Result<VecDeque<Wanted>, Ended> {
        let home = self.open()?;
        let mut wanted = Vec::with_capacity(sets.len());
        for set in sets {
            if self.job.control.cancelled() {
                return Err(Ended::Cancelled);
            }
            if self.is_taken(&set)? {
                self.open()?;
                self.refuse(&(Problem::IdTaken.into(), path_of(&set, "")));
                continue;
            }
            match weigh(&home, &set) {
                Ok(bytes) => wanted.push(Wanted {
                    set,
                    bytes,
                    alone: false,
                }),
                Err(code) => {
                    self.open_answering()?;
                    self.refuse(&(code, path_of(&set, "")));
                }
            }
        }
        Ok(wanted.into())
    }

    /// Whether another entry has the id of `set`: one of another system, or one that was left out of the
    /// index. One of its own system may be the same game, which only its files tell.
    fn is_taken(&self, set: &CheckSet) -> Result<bool, Ended> {
        let c = self.job.shared.read().map_err(|_| NO_COLLECTION)?;
        let index = c.index().map_err(|_| NO_COLLECTION)?;
        Ok(match index.get(&set.id) {
            Some(e) => e.system != system_of(&set.folder),
            None => index.kept_ids().contains(&set.id),
        })
    }

    /// Step 2: the sets of the next request, at least one.
    fn next(&self, queue: &mut VecDeque<Wanted>) -> Vec<Wanted> {
        let limits = &self.job.limits;
        let mut request: Vec<Wanted> = Vec::new();
        let mut bytes = 0u64;
        while let Some(next) = queue.front() {
            bytes = bytes.saturating_add(next.bytes);
            let is_full = next.alone || request.len() >= limits.sets || bytes > limits.bytes;
            if !request.is_empty() && is_full {
                break;
            }
            let is_alone = next.alone;
            request.extend(queue.pop_front());
            if is_alone {
                break;
            }
        }
        request
    }

    /// Steps 2 and 3 of one request; the sets it did not come to go back into `queue`.
    fn request(
        &mut self,
        ask: &mut Ask<'_>,
        systems: &Systems,
        mut request: Vec<Wanted>,
        queue: &mut VecDeque<Wanted>,
    ) -> Result<(), Ended> {
        if self.job.control.cancelled() {
            return Err(Ended::Cancelled);
        }
        let home = self.open()?;
        let begun = Instant::now();
        let sets = request.iter().map(|w| w.set.clone()).collect();
        let mut recorded = 0;
        let mut recorded_at = begun;
        let mut answered = (0, 0);
        let mut read = 0;
        let mut stopped = None;
        let heard = ask(&home, sets, systems, &mut |answers, bytes| {
            read = bytes;
            if answers.len() > answered.0 {
                answered = (answers.len(), bytes);
            }
            self.go_on(
                &request,
                answered.0,
                bytes.saturating_sub(answered.1),
                bytes,
            );
            if answers.len() > recorded && recorded_at.elapsed() >= self.job.limits.time {
                let sets = &request[recorded..answers.len()];
                if let Err(ended) = self.record(sets, &answers[recorded..], systems) {
                    stopped = Some(ended);
                    return ControlFlow::Break(());
                }
                (recorded, recorded_at) = (answers.len(), Instant::now());
            }
            ControlFlow::Continue(())
        });
        drop(home);
        if let Some(ended) = stopped {
            return Err(ended);
        }
        let is_cancelled = || self.job.control.cancelled();
        let heard = heard.map_err(|e| match is_cancelled() {
            true => Ended::Cancelled,
            false => {
                eprintln!("ruya-gamedata: a check: the import helper is not reached: {e}");
                Ended::Failed(REASON_HELPER)
            }
        })?;
        let answers = heard.answers.len();
        let filed = self.record(
            &request[recorded..answers],
            &heard.answers[recorded..],
            systems,
        );
        if self.job.control.cancelled() {
            // Its connection was closed by us: how it ended says nothing of a set.
            return Err(Ended::Cancelled);
        }
        filed?;
        self.progress.read = self.progress.read.saturating_add(read);
        let rest = request.split_off(answers);
        self.is_behind(&request);
        self.after(heard.ending, begun.elapsed(), answers == 0, rest, queue)
    }

    /// What the end of a request means for the sets it did not answer, `rest`; `was_first`: it answered none.
    fn after(
        &mut self,
        ending: Ending,
        took: Duration,
        was_first: bool,
        rest: Vec<Wanted>,
        queue: &mut VecDeque<Wanted>,
    ) -> Result<(), Ended> {
        let was_alone = was_first && rest.len() == 1;
        let mut rest = rest.into_iter();
        let why = match ending {
            Ending::Done => return Ok(()),
            Ending::Refused(refusal) => {
                eprintln!("ruya-gamedata: a check: the import helper refused: {refusal}");
                return Err(Ended::Failed(REASON_HELPER));
            }
            // The one failure of a check: the console's folder does not read.
            Ending::Failed(failure) => {
                eprintln!("ruya-gamedata: a check: the import helper: {failure}");
                return Err(DRIVE_GONE);
            }
            Ending::Broken(why) | Ending::BadArchive(why) => why,
        };
        let Some(set) = rest.next() else {
            return Ok(()); // Every set has its answer.
        };
        eprintln!(
            "ruya-gamedata: a check: the import helper ended at the set {}: {}",
            set.set.id,
            plain(&why)
        );
        // Of a drive that left, nothing is said.
        self.open_answering()?;
        rest.rev().for_each(|w| queue.push_front(w));
        if was_alone {
            let code = match took >= self.job.limits.helper {
                true => Problem::TookTooLong.into(),
                false => HelperProblem::Unreadable.into(),
            };
            self.refuse(&(code, path_of(&set.set, "")));
            self.is_behind(&[set]);
        } else {
            queue.push_front(Wanted { alone: true, ..set });
        }
        Ok(())
    }

    /// The running request has `answered` its first sets and read `within` bytes of the next one, `bytes` in
    /// all.
    fn go_on(&mut self, request: &[Wanted], answered: usize, within: u64, bytes: u64) {
        let done = request.iter().take(answered);
        let done = done.fold(self.progress.behind, |sum, w| sum.saturating_add(w.bytes));
        let next = request.get(answered).map_or(0, |w| within.min(w.bytes));
        self.tell(
            done.saturating_add(next),
            self.progress.read.saturating_add(bytes),
        );
    }

    /// The job is done with `sets`.
    fn is_behind(&mut self, sets: &[Wanted]) {
        let bytes = sets.iter().fold(0u64, |sum, w| sum.saturating_add(w.bytes));
        self.progress.behind = self.progress.behind.saturating_add(bytes);
        self.tell(self.progress.behind, self.progress.read);
    }

    fn tell(&mut self, behind: u64, read: u64) {
        let now = u64::try_from(self.progress.begun.elapsed().as_millis()).unwrap_or(u64::MAX);
        let (jobs, id, rate) = (self.job.jobs, self.job.id, &mut self.progress.rate);
        jobs.update(id, false, |job| job.read(behind, read, rate, now));
    }

    /// Step 3: the `answers` to `sets`, one each, are entries, or problems of the job.
    fn record(
        &mut self,
        sets: &[Wanted],
        answers: &[Answer],
        systems: &Systems,
    ) -> Result<(), Ended> {
        if answers.is_empty() {
            return Ok(());
        }
        let home = self.open()?;
        let judged = sets.iter().zip(answers).map(|(w, answer)| match answer {
            Answer::Game(checked) => as_listed(&home, &w.set, checked).map(|()| checked),
            Answer::Refused { problem, name } => Err(((*problem).into(), path_of(&w.set, name))),
        });
        let judged: Vec<Result<&Checked, Refused>> = judged.collect();
        drop(home);
        // All of that was read from this drive, or nothing is said of it.
        match judged.iter().any(Result::is_err) {
            true => self.open_answering()?,
            false => self.open()?,
        };
        let mut done: Vec<Result<Entry, Refused>> = Vec::with_capacity(judged.len());
        if judged.iter().any(Result::is_ok) {
            let shared = self.job.shared;
            let turn = self
                .job
                .control
                .turn(self.job.limits.poll, || shared.try_job());
            let _turn = turn.ok_or(Ended::Cancelled)?;
            if !shared.index_is_sure() {
                eprintln!("ruya-gamedata: a check: nobody knows what the index file has");
                return Err(NO_COLLECTION);
            }
            let plan = Plan::read(&*self.job.store, "a check").map_err(|_| NO_COLLECTION)?;
            {
                let c = shared.read().map_err(|_| NO_COLLECTION)?;
                let mut filing = self.filing(&c, &plan)?;
                for (w, judged) in sets.iter().zip(judged) {
                    done.push(judged.and_then(|checked| {
                        let entry = filing.entry(&w.set, checked, systems);
                        entry.map_err(|code| (code, path_of(&w.set, &checked.members[0].name)))
                    }));
                }
            }
            let added: Vec<Entry> = done.iter().flatten().cloned().collect();
            if !added.is_empty() {
                let change = Change {
                    added,
                    ..Change::default()
                };
                match shared.write(change, self.job.store) {
                    IndexWrite::Written => {}
                    IndexWrite::NotWritten(why) | IndexWrite::Unknown(why) => {
                        eprintln!("ruya-gamedata: a check: {why}");
                        return Err(NO_COLLECTION);
                    }
                }
            }
        } else {
            done.extend(judged.into_iter().filter_map(Result::err).map(Err));
        }
        // Saved with the index: a job the service stops under still counts them.
        self.update(true, |job| {
            for one in &done {
                match one {
                    Ok(entry) => job.added_batch(1, entry.bytes()),
                    Err((code, path)) => job.refusals.add(*code, path, ""),
                }
            }
        });
        let ids: Vec<String> = done.iter().flatten().map(|e| e.id.clone()).collect();
        if !ids.is_empty() {
            (self.job.announce)(ids);
        }
        Ok(())
    }

    /// What the sets of a batch are judged by, under `Shared::job`.
    fn filing<'c>(&self, c: &'c Collection, plan: &'c Plan) -> Result<Filing<'c>, Ended> {
        let index = c.index().map_err(|_| NO_COLLECTION)?;
        let attached = c.presence().at(&self.location).map(|at| at.mounted());
        if attached.as_ref() != Some(&self.at) {
            eprintln!("ruya-gamedata: a check: the location is not attached as it was");
            return Err(DRIVE_GONE);
        }
        Ok(Filing {
            index,
            plan,
            same: HashMap::new(),
            planned: HashSet::new(),
            ids: HashSet::new(),
            index_len: index.to_json().len() as u64,
            index_cap: self.job.index_cap,
            location: self.location.clone(),
            added: self.added,
        })
    }
}

/// The bytes of the files in the folder of `set`.
fn weigh(home: &Dir, set: &CheckSet) -> Result<u64, ProblemCode> {
    let unread = |e: io::Error| -> ProblemCode {
        eprintln!("ruya-gamedata: a check: {}: {:?}", set.id, e.kind());
        HelperProblem::Unreadable.into()
    };
    let rel = Path::new(&set.folder).join(&set.id);
    match home.kind(&rel).map_err(unread)? {
        Some(Kind::Dir) => {}
        Some(Kind::File) => return Err(Problem::BadFolder.into()),
        Some(Kind::Link | Kind::Other) => return Err(HelperProblem::LinkOrDevice.into()),
        None => return Err(HelperProblem::Unreadable.into()),
    }
    let folder = match home.walk_on_mount(&rel) {
        Ok(folder) => folder,
        Err(e) if ruya_fs::OtherMount::of(&e).is_some() => {
            return Err(HelperProblem::LinkOrDevice.into())
        }
        Err(e) => return Err(unread(e)),
    };
    let names = folder.list(Path::new(""), MAX_SET_FOLDER_NAMES, &|| false);
    let names = names.map_err(unread)?;
    if names.truncated {
        return Err(HelperProblem::TooManyFiles.into());
    }
    let mut bytes = 0u64;
    for name in names.names.iter().filter(|name| !name.starts_with('.')) {
        let is = folder.stat(Path::new(name)).map_err(unread)?;
        if is.kind == Kind::File {
            bytes = bytes.saturating_add(is.size);
        }
    }
    Ok(bytes)
}

/// The helper's word on the names and the sizes of the files of `set` is what is on the drive; what differs
/// is `unreadable`, as a file that changes under the helper is to it.
fn as_listed(home: &Dir, set: &CheckSet, checked: &Checked) -> Result<(), Refused> {
    let refused = |name: &str| (HelperProblem::Unreadable.into(), path_of(set, name));
    let folder = home.walk_on_mount(&Path::new(&set.folder).join(&set.id));
    let folder = folder.map_err(|_| refused(""))?;
    for m in &checked.members {
        let is_it = ruya_fs::valid_file_name(&m.name)
            && folder
                .stat(Path::new(&m.name))
                .is_ok_and(|is| is.kind == Kind::File && is.size == m.size);
        if !is_it {
            return Err(refused(&m.name));
        }
    }
    Ok(())
}

/// The index as a batch finds it, and what of the batch is planned.
struct Filing<'c> {
    index: &'c crate::index::Index,
    plan: &'c Plan,
    /// The entries of the index by their exact files, for each system that was asked for.
    same: HashMap<String, SameEntries<'c>>,
    /// The entries of the batch that are planned: their system and [`SameEntries::key`], and their ids.
    planned: HashSet<(String, Vec<String>)>,
    ids: HashSet<String>,
    index_len: u64,
    index_cap: u64,
    location: String,
    added: u64,
}

impl Filing<'_> {
    /// The entry of `set`, which is planned from here on, or why it gets none. It is the entry an import makes
    /// of the same files, at the location.
    fn entry(
        &mut self,
        set: &CheckSet,
        checked: &Checked,
        systems: &Systems,
    ) -> Result<Entry, ProblemCode> {
        let system = system_of(&set.folder);
        let mut members: Vec<Member> = checked
            .members
            .iter()
            .map(|m| Member {
                name: m.name.clone(),
                size: m.size,
                sha1: hex(&m.sha1),
            })
            .collect();
        let dumps: Vec<Dump> = checked
            .readings
            .iter()
            .map(|r| Dump {
                header: r.header,
                sha1: hex(&r.sha1),
            })
            .collect();
        // A single file's sha1 is of what follows the header its system names; a set has no reading.
        let header = header_of(systems, system, &members);
        if let ([file], Some(dump)) = (
            members.as_mut_slice(),
            dumps.iter().find(|d| d.header == header),
        ) {
            file.sha1.clone_from(&dump.sha1);
        }
        if self.plan.names(&set.id) {
            return Err(Problem::UnfinishedChange.into());
        }
        if let Some(e) = self.index.get(&set.id) {
            let is_it = e.system == system && e.members == members;
            return Err(match is_it {
                true => MoverProblem::Duplicate.into(),
                false => Problem::IdTaken.into(),
            });
        }
        if self.index.kept_ids().contains(&set.id) || self.ids.contains(&set.id) {
            return Err(Problem::IdTaken.into());
        }
        let key = SameEntries::key(&members);
        let index = self.index;
        let there = self.same.entry(system.to_owned());
        let there = there.or_insert_with(|| SameEntries::of(index, system));
        let is_there = there.get(&key).is_some();
        let key = key.into_iter().map(str::to_owned).collect();
        let key: (String, Vec<String>) = (system.to_owned(), key);
        if is_there || self.planned.contains(&key) {
            return Err(MoverProblem::Duplicate.into());
        }
        let title = title_of(&members[0].name).ok_or(HelperProblem::BadName)?;
        let shape = Shape {
            primary: usize::from(checked.primary),
            discs: usize::from(checked.discs),
            header,
        };
        let (id, system) = (set.id.clone(), system.to_owned());
        let entry = Entry::new(id, system, title, shape, members, self.added, systems)
            .and_then(|e| e.with_dumps(dumps, systems))
            .and_then(|e| e.moved_to(Some(&self.location), systems))
            .map_err(|why| {
                // The wire and the lines above hold it to the rules: a broken invariant.
                eprintln!("ruya-gamedata: a check: {}: {}", set.id, plain(&why));
                MoverProblem::BadEntry
            })?;
        let len = entry.encoded_len(&[]);
        if self.index_len.saturating_add(len) > self.index_cap {
            return Err(MoverProblem::IndexFull.into());
        }
        self.index_len += len;
        self.planned.insert(key);
        self.ids.insert(entry.id.clone());
        Ok(entry)
    }
}

#[cfg(test)]
mod tests {
    use std::cell::{Cell, RefCell};
    use std::collections::BTreeMap;
    use std::path::PathBuf;
    use std::sync::Arc;

    use super::*;
    use crate::index::{Index, MAX_INDEX};
    use crate::jobs::tests::{recorded, NOW};
    use crate::jobs::{Change as JobChange, Goes, RomJob, PHASE_SCAN};
    use crate::locations::tests::{see, Drives, OTHER_UUID};
    use crate::locations::{marker_text, Attached, Seen};
    use crate::pending::{pending_text, PendingSet};
    use crate::status::Status;
    use crate::testsupport::{id, sha1_of, volume, write, World, PLACE};
    use ruya_jobs::record::ROM_CHECK;
    use ruya_romimport_wire::wire::{CheckedMember, EntryKind, Reading};
    use ruya_romimport_wire::Refusal;

    fn systems() -> Systems {
        Systems::parse(
            "[[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\nextensions = [\"nes\"]\n\
             [[system]]\nid = \"psx\"\nname = \"P\"\nlibretro = \"L\"\n",
        )
        .unwrap()
    }

    /// What a hook can use while the helper reads or a batch is written.
    struct Meanwhile<'b> {
        shared: &'b Arc<Shared>,
        drives: &'b Drives,
        control: &'b Control,
    }

    /// How the test's helper meets the request.
    type Script<'a> = dyn FnMut(&Meanwhile<'_>, &[CheckSet], &mut Heard) + 'a;

    /// A console, and a drive that is its location [`PLACE`] with these files below `RuyaOS/ROMs`.
    struct Bench {
        w: World,
        drives: Drives,
        control: Arc<Control>,
        limits: Limits,
        index_cap: u64,
    }

    /// What a job did.
    struct Did {
        job: RomJob,
        batches: Vec<Vec<String>>,
        changes: Vec<JobChange>,
        /// The sets of each request.
        requests: Vec<Vec<String>>,
    }

    impl Did {
        fn named(&self) -> Vec<(&str, &str)> {
            let named = self.job.refusals.named().iter();
            named
                .map(|p| (p.code.name(), p.file.strip_prefix("RuyaOS/ROMs/").unwrap()))
                .collect()
        }

        fn ended(&self) -> (&str, &str) {
            (&self.job.status, &self.job.reason)
        }
    }

    fn set(folder: &str, id: &str) -> CheckSet {
        CheckSet {
            folder: folder.into(),
            id: id.into(),
        }
    }

    fn raw_sha1(bytes: &[u8]) -> [u8; 20] {
        let hex = sha1_of(bytes);
        std::array::from_fn(|n| u8::from_str_radix(&hex[2 * n..2 * n + 2], 16).unwrap())
    }

    /// The real helper's answer to a folder of plain files: one file, or a cue and its tracks.
    fn answer(home: &Path, n: usize, set: &CheckSet) -> Answer {
        let folder = home.join(&set.folder).join(&set.id);
        let Ok(listed) = std::fs::read_dir(&folder) else {
            return Answer::Refused {
                problem: HelperProblem::Unreadable,
                name: String::new(),
            };
        };
        let mut names: Vec<String> = listed
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .filter(|name| !name.starts_with('.'))
            .collect();
        names.sort_by_key(|name| (!name.ends_with(".cue"), name.clone()));
        if names.is_empty() {
            return Answer::Refused {
                problem: HelperProblem::NotOneGame,
                name: String::new(),
            };
        }
        let members: Vec<CheckedMember> = names
            .iter()
            .map(|name| {
                let bytes = std::fs::read(folder.join(name)).unwrap();
                CheckedMember {
                    name: name.clone(),
                    size: bytes.len() as u64,
                    sha1: raw_sha1(&bytes),
                }
            })
            .collect();
        let is_file = members.len() == 1;
        Answer::Game(Checked {
            set: n as u16,
            kind: if is_file {
                EntryKind::File
            } else {
                EntryKind::Cue
            },
            primary: u16::from(!is_file),
            discs: 1,
            readings: is_file
                .then(|| Reading {
                    header: 0,
                    sha1: members[0].sha1,
                })
                .into_iter()
                .collect(),
            members,
        })
    }

    impl Bench {
        fn new(files: &[(&str, &str)]) -> Bench {
            let mut w = World::with_systems(systems());
            w.store.write_index(&Index::default().to_json()).unwrap();
            w.edit_index(|doc| {
                doc["locations"] = serde_json::json!([
                    {"id": PLACE, "name": "STICK", "fs_uuid": OTHER_UUID}
                ]);
            });
            let drives = Drives::new();
            drives.mount("STICK", 7, &marker_text(PLACE), &[]);
            let b = Bench {
                w,
                drives,
                control: Arc::default(),
                limits: Limits {
                    poll: Duration::from_millis(1),
                    ..Limits::SERVICE
                },
                index_cap: MAX_INDEX,
            };
            for (path, text) in files {
                write(&b.home().join(path), text.as_bytes());
            }
            b.attach();
            b
        }

        /// Two games of one file, a third in two, in this order of asking.
        fn three() -> Bench {
            Bench::new(&[
                (&format!("nes/{}/A.nes", id(1)), "game a"),
                (&format!("nes/{}/B.nes", id(2)), "game b"),
                (&format!("psx/{}/C.cue", id(3)), "cue c"),
                (&format!("psx/{}/C.bin", id(3)), "track c"),
            ])
        }

        fn home(&self) -> PathBuf {
            self.drives.home("STICK")
        }

        fn at(&self) -> Mounted {
            Mounted {
                folder: "STICK".into(),
                mount: 7,
            }
        }

        fn attach(&self) {
            let at = Self::attached(7);
            see(&self.w.collection, &[volume("v", OTHER_UUID, "STICK")]);
            let attach = |p: &mut crate::locations::Presence| p.attach(PLACE, at);
            self.w.collection.change_presence(attach).unwrap();
        }

        fn attached(mount: u64) -> Attached {
            Attached {
                seen: Seen {
                    volume: "v".into(),
                    fs_uuid: OTHER_UUID.into(),
                    size: 0,
                    folder: "STICK".into(),
                },
                mount,
                read_only: false,
                disk: crate::locations::tests::DISK,
                gone: Default::default(),
                in_doubt: false,
            }
        }

        /// The sets on the drive that the index does not have there, as AddLocation finds them.
        fn unknown(&self) -> Vec<CheckSet> {
            let mut sets = Vec::new();
            let c = self.w.collection.read().unwrap();
            for folder in ["needs-system", "nes", "psx"] {
                let Ok(listed) = std::fs::read_dir(self.home().join(folder)) else {
                    continue;
                };
                let names = listed.map(|e| e.unwrap().file_name().into_string().unwrap());
                let mut names: Vec<String> = names.collect();
                names.sort();
                names.retain(|id| {
                    let e = c.index().unwrap().get(id);
                    !e.is_some_and(|e| e.system == system_of(folder) && e.place() == Some(PLACE))
                });
                sets.extend(names.iter().map(|id| set(folder, id)));
            }
            sets
        }

        /// The job over what is on the drive; the helper answers each set truly, then `script` changes what is
        /// heard. The listener hears of the first answer, and of all.
        fn run_with(&mut self, script: &mut Script<'_>) -> Did {
            let found = Found {
                sets: self.unknown(),
                ..Found::default()
            };
            self.run_found(found, script)
        }

        fn run(&mut self) -> Did {
            self.run_with(&mut |_, _, _| ())
        }

        fn run_found(&mut self, found: Found, script: &mut Script<'_>) -> Did {
            let table = tempfile::tempdir().unwrap();
            let (jobs, seen) = recorded(table.path());
            let (job, control) = jobs
                .start(ROM_CHECK, "p1", Goes::to("STICK", PLACE), 0, NOW)
                .unwrap();
            self.control = control;
            let before = self.tree();
            let shared = Arc::clone(&self.w.collection);
            let batches = RefCell::new(Vec::new());
            let mut requests = Vec::new();
            let (home, asked) = (self.home(), self.at());
            let run = CheckJob {
                shared: &shared,
                jobs: &jobs,
                id: &job,
                control: &self.control,
                drives: &self.drives,
                store: &mut self.w.store,
                announce: &|ids| batches.borrow_mut().push(ids),
                limits: self.limits,
                index_cap: self.index_cap,
            };
            let with = Meanwhile {
                shared: &shared,
                drives: &self.drives,
                control: &self.control,
            };
            let mut ask = |_: &Dir, sets: Vec<CheckSet>, _: &Systems, told: &mut Told<'_>| {
                requests.push(sets.iter().map(|s| s.id.clone()).collect());
                let answers = sets.iter().enumerate().map(|(n, s)| answer(&home, n, s));
                let mut heard = Heard {
                    answers: answers.collect(),
                    ending: Ending::Done,
                };
                script(&with, &sets, &mut heard);
                let mut upto = [1, heard.answers.len()];
                upto[0] = upto[0].min(heard.answers.len());
                for (n, answers) in upto.into_iter().enumerate() {
                    if told(&heard.answers[..answers], 5 * (n as u64 + 1)).is_break() {
                        heard.answers.truncate(answers);
                        heard.ending = Ending::Broken("the job ended it".into());
                        break;
                    }
                }
                Ok(heard)
            };
            let what = Asked {
                location: PLACE.into(),
                at: asked,
                found,
            };
            run.run(&mut ask, what, &|| NOW + 9);
            assert_eq!(self.tree(), before, "nothing on the drive changed");
            let job = jobs.table().unwrap().get(&job).unwrap().clone();
            assert!(!job.running() && job.phase == PHASE_SCAN);
            let changes = seen.lock().unwrap().clone();
            let did = Did {
                job,
                batches: batches.into_inner(),
                changes,
                requests,
            };
            assert_eq!(did.batches.concat().len(), did.job.added as usize);
            did
        }

        /// Every file of the drive.
        fn tree(&self) -> BTreeMap<PathBuf, Vec<u8>> {
            let mut files = BTreeMap::new();
            let mut todo = vec![self.drives.dir.path().join("STICK")];
            while let Some(dir) = todo.pop() {
                for e in std::fs::read_dir(dir).unwrap() {
                    let path = e.unwrap().path();
                    if path.is_dir() {
                        files.insert(path.clone(), Vec::new());
                        todo.push(path);
                    } else {
                        files.insert(path.clone(), std::fs::read(path).unwrap());
                    }
                }
            }
            files
        }

        /// The entries of the index, which memory and the file agree on: `<system>/<id>` at the location.
        fn filed(&self) -> Vec<String> {
            let on_disk = self.w.reread();
            assert_eq!(self.w.collection.read().unwrap().index().unwrap(), &on_disk);
            let at = on_disk.all().iter().filter(|e| e.place() == Some(PLACE));
            let mut filed: Vec<String> = at.map(|e| format!("{}/{}", e.system, e.id)).collect();
            filed.sort();
            filed
        }
    }

    fn all_three() -> Vec<String> {
        vec![
            format!("nes/{}", id(1)),
            format!("nes/{}", id(2)),
            format!("psx/{}", id(3)),
        ]
    }

    /// Every set becomes an entry of its folder's id and system, in one write, that is announced; the counts
    /// and the bytes are whole, and the job is in `scan` with a total from its first request on.
    #[test]
    fn the_sets_of_a_drive_are_filed_under_their_own_ids() {
        let mut b = Bench::three();
        let writes = b.w.store.index_writes;
        let did = b.run();
        assert_eq!(did.ended(), (STATUS_OK, ""));
        assert_eq!(b.filed(), all_three());
        assert_eq!(b.w.store.index_writes, writes + 1);
        assert_eq!(did.batches, [vec![id(1), id(2), id(3)]]);
        let job = &did.job;
        assert_eq!(
            (job.kind, &*job.title, &*job.location),
            (ROM_CHECK, "STICK", PLACE)
        );
        assert_eq!((job.added, job.bytes_added), (3, 24));
        assert_eq!((job.bytes_done, job.bytes_total), (24, 24));
        assert_eq!((job.moved, job.not_games, did.named().len()), (0, 0, 0));
        let index = b.w.reread();
        let c = index.get(&id(3)).unwrap();
        assert_eq!((c.title.as_str(), c.discs()), ("C", 1));
        assert_eq!(
            (c.primary().name.as_str(), c.added),
            ("C.bin", NOW as u64 + 9)
        );
        assert!(b.w.collection.read().unwrap().reach(c).is_here());
        let mut done = 0;
        for change in did.changes.iter().filter(|c| !c.last) {
            let of = |key: &str| u64::try_from(&*change.record[key]).unwrap();
            assert_eq!(<&str>::try_from(&*change.record["phase"]), Ok("scan"));
            assert!(of("bytes_done") >= done && of("bytes_done") <= 24);
            done = of("bytes_done");
        }
    }

    /// Requests of at most so many sets, or so many bytes, with a larger set alone.
    #[test]
    fn a_request_is_bounded_and_a_large_set_is_alone() {
        let mut b = Bench::three();
        b.limits.sets = 2;
        assert_eq!(b.run().requests, [vec![id(1), id(2)], vec![id(3)]]);
        let mut b = Bench::three();
        b.limits.bytes = 11;
        let did = b.run();
        assert_eq!(did.requests, [vec![id(1)], vec![id(2)], vec![id(3)]]);
        assert_eq!(did.batches.len(), 3);
        assert_eq!((did.job.added, did.job.bytes_done), (3, 24));
    }

    /// Answers are recorded while the helper goes on, so what a long request read is not lost.
    #[test]
    fn answers_are_filed_while_the_request_runs() {
        let mut b = Bench::three();
        b.limits.time = Duration::ZERO;
        let did = b.run();
        assert_eq!(did.requests.len(), 1);
        assert_eq!(did.batches, [vec![id(1)], vec![id(2), id(3)]]);
        assert_eq!(did.job.added, 3);
    }

    /// Risk 5: the helper ends at a set. That one is asked for once more alone, and is `unreadable` when it ends
    /// there again, or `took-too-long` when its time was over; the sets before and after it are filed.
    #[test]
    fn a_set_the_helper_ends_at_costs_that_set_alone() {
        for (again, helper, code) in [
            (false, Duration::MAX, None),
            (true, Duration::MAX, Some("unreadable")),
            (true, Duration::ZERO, Some("took-too-long")),
        ] {
            let mut b = Bench::three();
            b.limits.helper = helper;
            let bad = id(2);
            let did = b.run_with(&mut |_, sets, heard| {
                let at = sets.iter().position(|s| s.id == bad);
                if let Some(at) = at.filter(|_| again || sets.len() > 1) {
                    heard.answers.truncate(at);
                    heard.ending = Ending::Broken("it died".into());
                }
            });
            assert_eq!(did.ended(), (STATUS_OK, ""));
            let requests = [vec![id(1), id(2), id(3)], vec![id(2)], vec![id(3)]];
            assert_eq!(did.requests, requests);
            let path = format!("nes/{}", id(2));
            let want: Vec<(&str, &str)> = code.map(|c| (c, &*path)).into_iter().collect();
            assert_eq!(did.named(), want);
            let mut filed = all_three();
            filed.retain(|f| code.is_none() || *f != path);
            assert_eq!(b.filed(), filed);
            assert_eq!(did.job.bytes_done, 24, "it is behind the job");
        }
    }

    /// A connection that ends after its last answer costs nothing.
    #[test]
    fn an_end_after_the_last_answer_is_none() {
        let mut b = Bench::three();
        let did = b.run_with(&mut |_, _, heard| heard.ending = Ending::Broken("early".into()));
        assert_eq!((did.ended(), did.requests.len()), ((STATUS_OK, ""), 1));
        assert_eq!(b.filed(), all_three());
    }

    /// A helper that takes no request, and a folder it cannot read, end the job; so does one that is not there.
    #[test]
    fn a_helper_that_does_not_check_ends_the_job() {
        use ruya_romimport_wire::Failure;
        for (ending, reason) in [
            (Ending::Refused(Refusal::NoSystems), REASON_HELPER),
            (Ending::Failed(Failure::DriveUnreadable), "drive-gone"),
        ] {
            let mut b = Bench::three();
            let did = b.run_with(&mut |_, _, heard| {
                heard.answers.clear();
                heard.ending = ending.clone();
            });
            assert_eq!(did.ended(), (STATUS_FAILED, reason));
            assert!(did.named().is_empty() && b.filed().is_empty());
        }
    }

    /// Risk 3: whatever drive is there instead when the answers come, or none, or Devices1 no longer lists it:
    /// nothing is filed, and the `unreadable` the helper said of a drive that left is said of no set.
    #[test]
    fn nothing_of_a_drive_that_left_is_recorded() {
        for how in ["pulled", "swapped", "unlisted"] {
            for late in [false, true] {
                let mut b = Bench::three();
                let did = b.run_with(&mut |with, _, heard| {
                    if how != "unlisted" {
                        heard.answers[1..].fill(Answer::Refused {
                            problem: HelperProblem::Unreadable,
                            name: String::new(),
                        });
                    }
                    let leave = move |drives: &Drives| {
                        let mut mounts = drives.mounts.borrow_mut();
                        match how {
                            "pulled" => mounts.remove("STICK"),
                            _ => mounts.insert("STICK".into(), 8),
                        };
                    };
                    match (how, late) {
                        ("unlisted", _) => drop(see(with.shared, &[])),
                        (_, false) => leave(with.drives),
                        // Between the first look at what was answered and the write.
                        (_, true) => with.drives.on_open(move |drives, n| {
                            if n == 2 {
                                leave(drives);
                            }
                        }),
                    }
                });
                assert_eq!(did.ended(), (STATUS_FAILED, "drive-gone"), "{how} {late}");
                assert!(did.named().is_empty(), "{how} {late}: {:?}", did.named());
                assert!(b.filed().is_empty(), "{how} {late}");
            }
        }
        // A request that ends at a set, asked for alone or not, says nothing of it when the drive is gone,
        // nor when it was cancelled.
        for sets in [1, 256] {
            for (is_pull, ended) in [
                (true, (STATUS_FAILED, "drive-gone")),
                (false, (STATUS_CANCELLED, "")),
            ] {
                let mut b = Bench::three();
                b.limits.sets = sets;
                let did = b.run_with(&mut |with, _, heard| {
                    heard.answers.clear();
                    heard.ending = Ending::Broken("it died".into());
                    match is_pull {
                        true => with.drives.mounts.borrow_mut().clear(),
                        false => with.control.cancel(),
                    }
                });
                assert_eq!((did.ended(), did.requests.len()), (ended, 1));
                assert!(did.named().is_empty(), "{sets}: {:?}", did.named());
            }
        }
    }

    /// A drive that was pulled and whose mount is still there: the helper cannot read a set, or finds an empty
    /// folder (FAT), or ends; a folder does not list. With the device gone the job ends and names none of them;
    /// while it answers, that set is the problem.
    #[test]
    fn a_dead_device_under_a_live_mount_is_a_drive_that_left() {
        let refused = |problem| Answer::Refused {
            problem,
            name: String::new(),
        };
        for how in ["unreadable", "not-one-game", "ended", "unlisted"] {
            for is_dead in [false, true] {
                let what = format!("{how}, {is_dead}");
                let mut b = Bench::three();
                b.limits.time = Duration::ZERO;
                let mut found = Found {
                    sets: b.unknown(),
                    ..Found::default()
                };
                if how == "unlisted" {
                    found.sets.insert(0, set("nes", &id(8)));
                    if is_dead {
                        b.drives.dead.borrow_mut().insert(7);
                    }
                }
                let did = b.run_found(found, &mut |with, sets, heard| {
                    let from = sets.iter().position(|s| s.id == id(2));
                    let Some(from) = from.filter(|_| how != "unlisted") else {
                        return;
                    };
                    match how {
                        "unreadable" => {
                            heard.answers[from..].fill(refused(HelperProblem::Unreadable))
                        }
                        "not-one-game" => {
                            heard.answers[from..].fill(refused(HelperProblem::NotOneGame))
                        }
                        _ => {
                            heard.answers.truncate(from);
                            heard.ending = Ending::Broken("it died".into());
                        }
                    }
                    if is_dead {
                        with.drives.dead.borrow_mut().insert(7);
                    }
                });
                let named = did.named();
                if is_dead {
                    assert_eq!(did.ended(), (STATUS_FAILED, "drive-gone"), "{what}");
                    assert!(named.is_empty(), "{what}: {named:?}");
                    let was_read = how != "unlisted";
                    assert_eq!(b.filed(), all_three()[..usize::from(was_read)], "{what}");
                } else {
                    assert_eq!(did.ended(), (STATUS_OK, ""), "{what}");
                    let code = if how == "not-one-game" {
                        how
                    } else {
                        "unreadable"
                    };
                    let bad = id(if how == "unlisted" { 8 } else { 2 });
                    assert_eq!(named[0], (code, &*format!("nes/{bad}")), "{what}");
                }
            }
        }
    }

    /// The location is attached as another mount by the time of the write, while the one that was checked still
    /// opens: nothing is filed.
    #[test]
    fn a_location_that_was_attached_anew_is_not_written_to() {
        let mut b = Bench::three();
        let did = b.run_with(&mut |with, _, _| {
            let shared = with.shared.clone();
            // The last open before the write.
            with.drives.on_open(move |_, n| {
                if n == 2 {
                    let at = Bench::attached(8);
                    let attach = |p: &mut crate::locations::Presence| p.attach(PLACE, at);
                    shared.change_presence(attach).unwrap();
                }
            });
        });
        assert_eq!(did.ended(), (STATUS_FAILED, "drive-gone"));
        assert!(b.filed().is_empty() && did.named().is_empty());
    }

    /// Criterion 3: after a cancel, a pull or a crash the next check goes on with what is not filed, and all
    /// of it is there in the end under its ids.
    #[test]
    fn a_check_that_was_cut_short_goes_on_at_the_next() {
        for how in ["cancel", "pull"] {
            let mut b = Bench::three();
            b.limits.sets = 1;
            let n = Cell::new(0);
            let did = b.run_with(&mut |with, _, _| {
                n.set(n.get() + 1);
                match (how, n.get()) {
                    ("cancel", 2) => with.control.cancel(),
                    ("pull", 2) => with.drives.mounts.borrow_mut().clear(),
                    _ => {}
                }
            });
            let (ended, filed) = match how {
                // What was answered when the cancel came is filed too.
                "cancel" => ((STATUS_CANCELLED, ""), 2),
                _ => ((STATUS_FAILED, "drive-gone"), 1),
            };
            assert_eq!(did.ended(), ended);
            assert_eq!(b.filed(), all_three()[..filed], "{how}");
            assert_eq!(did.job.added as usize, filed);
            b.drives.mounts.borrow_mut().insert("STICK".into(), 7);
            b.attach();
            let did = b.run();
            assert_eq!(
                did.requests.concat().len(),
                3 - filed,
                "{how}: the rest alone"
            );
            assert_eq!(b.filed(), all_three());
        }
    }

    /// A cancel while another change holds the collection ends the job at once.
    #[test]
    fn a_cancel_does_not_wait_for_a_change() {
        let mut b = Bench::three();
        let shared = Arc::clone(&b.w.collection);
        let held = RefCell::new(None);
        let did = b.run_with(&mut |with, _, _| {
            *held.borrow_mut() = Some(shared.try_job().unwrap());
            with.control.cancel();
        });
        assert_eq!(did.ended(), (STATUS_CANCELLED, ""));
        drop(held);
        assert!(b.filed().is_empty());
    }

    /// The write waits for another change of the collection, and judges by what that left: risk 4. Here the
    /// console's copy of a game is deleted, and a game is filed that a set on the drive is a copy of.
    #[test]
    fn a_change_between_the_listing_and_the_write_is_seen() {
        let mut b = Bench::three();
        let a = b.w.stage.entry(0, &[("A.nes", b"game a")]);
        let of_a = crate::testsupport::ok(&b.w.run(&[a]).unwrap());
        let copy = b.w.stage.entry(0, &[("B copy.nes", b"game b")]);
        b.w.fs = crate::testsupport::Faulty::new(b.w.coll.path());
        let state = b.w.state.path().to_owned();
        let shared = Arc::clone(&b.w.collection);
        let copy = std::sync::Mutex::new(Some(copy));
        let done = std::thread::scope(|threads| {
            let (began, begin) = std::sync::mpsc::channel();
            let (shared, copy, of_a) = (&shared, &copy, &of_a);
            threads.spawn(move || {
                let turn = shared.try_job().unwrap();
                began.send(()).unwrap();
                // Longer than the first try of the check.
                std::thread::sleep(Duration::from_millis(30));
                let copy = copy.lock().unwrap().take().unwrap();
                let m = &copy.members[0];
                let member = Member {
                    name: m.name.clone(),
                    size: m.size,
                    sha1: m.sha1.clone(),
                };
                let shape = Shape {
                    primary: 0,
                    discs: 1,
                    header: 0,
                };
                let new = Entry::new(
                    id(50),
                    "nes".into(),
                    "B".into(),
                    shape,
                    vec![member],
                    1,
                    &systems(),
                );
                let change = Change {
                    added: vec![new.unwrap()],
                    removed: of_a.clone(),
                    ..Change::default()
                };
                let mut store = crate::fsio::StateDir::open(&state).unwrap();
                assert_eq!(shared.write(change, &mut store), IndexWrite::Written);
                drop(turn);
            });
            begin.recv().unwrap();
            b.run()
        });
        assert_eq!(done.ended(), (STATUS_OK, ""));
        let of_b = format!("nes/{}/B.nes", id(2));
        assert_eq!(done.named(), [("duplicate", &*of_b)]);
        assert_eq!(b.filed(), [&all_three()[0][..], &all_three()[2]]);
    }

    /// Taken ids are told apart: the game of that id itself is a duplicate, any other `id-taken`; the same id in
    /// two systems is the first's. A game the console has, or a second copy on the drive, is a duplicate. None of them stops the rest.
    #[test]
    fn a_taken_id_and_a_known_game_are_told_apart() {
        let mut b = Bench::three();
        // Two games of the console, moved to the ids of A and of C.
        let staged = [
            b.w.stage.entry(0, &[("A.nes", b"game a")]),
            b.w.stage.entry(0, &[("Other.nes", b"another")]),
        ];
        let ids = crate::testsupport::ok(&b.w.run(&staged).unwrap());
        b.w.edit_index(|doc| {
            for e in doc["entries"].as_array_mut().unwrap() {
                let is_a = e["id"] == ids[0].as_str();
                e["id"] = id(if is_a { 1 } else { 3 }).into();
            }
        });
        for (path, text) in [
            (format!("nes/{}/B again.nes", id(4)), "game b"),
            (format!("psx/{}/D.bin", id(5)), "game d"),
            (format!("nes/{}/D.nes", id(5)), "game d too"),
        ] {
            write(&b.home().join(path), text.as_bytes());
        }
        b.attach();
        let did = b.run();
        assert_eq!(did.ended(), (STATUS_OK, ""));
        let mut named: Vec<String> = did
            .named()
            .iter()
            .map(|(c, f)| format!("{c} {f}"))
            .collect();
        named.sort();
        let want = [
            format!("duplicate nes/{}/A.nes", id(1)),
            format!("duplicate nes/{}/B again.nes", id(4)),
            // Of another system: not even read.
            format!("id-taken psx/{}", id(3)),
            format!("id-taken psx/{}/D.bin", id(5)),
        ];
        assert_eq!(named, want);
        assert!(!did.requests.concat().contains(&id(3)));
        assert_eq!(
            b.filed(),
            [format!("nes/{}", id(2)), format!("nes/{}", id(5))]
        );
        assert_eq!(
            (did.job.refusals.duplicates(), did.job.refusals.problems()),
            (2, 2)
        );

        // The same id and system with other files.
        let mut b = Bench::three();
        let other = b.w.stage.entry(0, &[("A.nes", b"game z")]);
        b.w.run(&[other]).unwrap();
        b.w.edit_index(|doc| doc["entries"][0]["id"] = id(1).into());
        b.attach();
        let of_a = format!("nes/{}/A.nes", id(1));
        assert_eq!(b.run().named(), [("id-taken", &*of_a)]);
    }

    /// A disc was filed here once although its whole set is beside it, or in the console, so it comes back,
    /// whatever is checked first and whatever a PC left in its folder. The same files again are a duplicate.
    #[test]
    fn a_disc_comes_back_whatever_holds_it() {
        for (whole, disc) in [(id(11), id(12)), (id(12), id(11))] {
            for in_console in [false, true] {
                let set = [
                    ("Game.cue", "both"),
                    ("One.bin", "disc 1"),
                    ("Two.bin", "disc 2"),
                ];
                let disc_of = |id: &str| (format!("psx/{id}/One.bin"), "disc 1");
                let mut files = vec![disc_of(&disc), disc_of(&id(13))];
                files.push((format!("psx/{disc}/.One.srm"), "a save"));
                if !in_console {
                    files.extend(set.map(|(name, text)| (format!("psx/{whole}/{name}"), text)));
                }
                let files: Vec<(&str, &str)> = files.iter().map(|(p, t)| (&**p, *t)).collect();
                let mut b = Bench::new(&files);
                if in_console {
                    let members = set.map(|(name, text)| (name, text.as_bytes()));
                    let staged = b.w.stage.entry(1, &members);
                    crate::testsupport::ok(&b.w.run(&[staged]).unwrap());
                    b.w.edit_index(|doc| doc["entries"][0]["system"] = "psx".into());
                    b.attach();
                }
                let did = b.run();
                let copy = format!("psx/{}/One.bin", id(13));
                assert_eq!(did.named(), [("duplicate", &*copy)], "{in_console}");
                let mut want = vec![format!("psx/{disc}")];
                if !in_console {
                    want.push(format!("psx/{whole}"));
                }
                want.sort();
                assert_eq!(b.filed(), want, "{in_console}");
            }
        }
    }

    /// Risk 7: the index is full: that set is a problem, the smaller ones before and after it are filed.
    #[test]
    fn a_full_index_keeps_what_was_filed() {
        let mut b = Bench::three();
        let mut probe = Bench::three();
        probe.run();
        let whole = probe.w.reread().to_json().len() as u64;
        b.index_cap = whole - 1;
        let did = b.run();
        assert_eq!(did.ended(), (STATUS_OK, ""));
        let of_c = format!("psx/{}/C.cue", id(3));
        assert_eq!(did.named(), [("index-full", &*of_c)]);
        assert_eq!(b.filed(), all_three()[..2]);
        b.index_cap = whole;
        b.run();
        assert_eq!(b.filed(), all_three(), "by its last byte");
    }

    /// The helper's word is not taken for what lies on the drive: another size, a name that is not there or
    /// leads elsewhere files nothing.
    #[test]
    fn an_answer_that_is_not_what_is_there_is_refused() {
        let lies: [fn(&mut CheckedMember); 4] = [
            |m| m.size += 1,
            |m| m.name = "Z.nes".into(),
            |m| m.name = format!("../{}/B.nes", id(2)),
            |m| m.name = ".hidden".into(),
        ];
        for lie in lies {
            let mut b = Bench::three();
            write(&b.home().join(format!("nes/{}/.hidden", id(1))), b"game a");
            let did = b.run_with(&mut |_, _, heard| {
                if let Answer::Game(checked) = &mut heard.answers[0] {
                    lie(&mut checked.members[0]);
                }
            });
            assert_eq!(did.job.refusals.named()[0].code.name(), "unreadable");
            assert_eq!(b.filed(), all_three()[1..]);
        }
    }

    /// What the helper refuses is a problem by its path, and a folder in a set's place that is none is told
    /// without it; what AddLocation found by name is named first.
    #[test]
    fn each_refusal_is_named_by_its_path() {
        let mut b = Bench::three();
        write(&b.home().join(format!("nes/{}", id(6))), b"a file");
        std::fs::create_dir_all(b.home().join(format!("nes/{}", id(7)))).unwrap();
        let mut found = Found {
            sets: b.unknown(),
            ..Found::default()
        };
        found.sets.push(set("nes", &id(8)));
        found
            .refusals
            .add(Problem::UnknownSystem, "RuyaOS/ROMs/Photos", "");
        let did = b.run_found(found, &mut |_, _, heard| {
            let last = heard.answers.last_mut().unwrap();
            *last = Answer::Refused {
                problem: HelperProblem::MemberMissing,
                name: "C.cue".into(),
            };
        });
        let paths = [6, 8, 7].map(|n| format!("nes/{}", id(n)));
        let of_c = format!("psx/{}/C.cue", id(3));
        assert_eq!(
            did.named(),
            [
                ("unknown-system", "Photos"),
                ("bad-folder", &*paths[0]),
                ("unreadable", &*paths[1]),
                ("not-one-game", &*paths[2]),
                ("member-missing", &*of_c),
            ]
        );
        assert_eq!(b.filed(), all_three()[..2]);
    }

    /// A set a plan names is a change that is not finished; a plan nobody can read, an index in doubt and one
    /// that is not written end the job, and nothing of the batch is filed.
    #[test]
    fn an_unfinished_change_keeps_its_set() {
        let mut b = Bench::three();
        let planned = PendingSet {
            dir: "nes".into(),
            id: id(1),
            from: None,
            location: Some(PLACE.into()),
        };
        b.w.store
            .write_pending(&pending_text(std::slice::from_ref(&planned)))
            .unwrap();
        let of_a = format!("nes/{}/A.nes", id(1));
        assert_eq!(b.run().named(), [("unfinished-change", &*of_a)]);
        assert_eq!(b.filed(), all_three()[1..]);

        type Break = fn(&mut Bench);
        let ends: [(&str, Break); 3] = [
            ("the plan", |b| b.w.store.write_pending("garbled").unwrap()),
            ("the write", |b| b.w.store.index_fails = true),
            ("in doubt", |b| b.w.collection.doubt_index()),
        ];
        for (what, break_it) in ends {
            let mut b = Bench::three();
            break_it(&mut b);
            let did = b.run();
            assert_eq!(did.ended(), (STATUS_FAILED, REASON_COLLECTION), "{what}");
            assert!(b.filed().is_empty() && did.named().is_empty(), "{what}");
        }
    }

    /// A helper that is not reached: the reason says so, unless the player cancelled meanwhile.
    #[test]
    fn a_helper_that_is_not_there_ends_the_job() {
        let b = Bench::three();
        for cancelled in [false, true] {
            let table = tempfile::tempdir().unwrap();
            let (jobs, _) = recorded(table.path());
            let (job, control) = jobs
                .start(ROM_CHECK, "p1", Goes::to("STICK", PLACE), 0, NOW)
                .unwrap();
            let run = CheckJob {
                shared: &b.w.collection,
                jobs: &jobs,
                id: &job,
                control: &control,
                drives: &b.drives,
                store: &mut crate::fsio::StateDir::open(b.w.state.path()).unwrap(),
                announce: &|_| panic!("nothing is filed"),
                limits: b.limits,
                index_cap: MAX_INDEX,
            };
            let what = Asked {
                location: PLACE.into(),
                at: b.at(),
                found: Found {
                    sets: b.unknown(),
                    ..Found::default()
                },
            };
            let mut ask = |_: &Dir, _, _: &Systems, _: &mut Told<'_>| {
                if cancelled {
                    control.cancel();
                }
                Err(io::ErrorKind::NotFound.into())
            };
            run.run(&mut ask, what, &|| NOW);
            let job = jobs.table().unwrap().get(&job).unwrap().clone();
            let want = match cancelled {
                true => (STATUS_CANCELLED, ""),
                false => (STATUS_FAILED, REASON_HELPER),
            };
            assert_eq!((job.status.as_str(), job.reason.as_str()), want);
        }
        assert_eq!(b.w.collection.try_job().err(), None::<Status>);
    }
}
