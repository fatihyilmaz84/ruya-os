//! One import job (ADR-048 A11 points 4-5, A12.2; RUY-1384): what `Import` started, on its own
//! thread. [`run`] is the order of its steps over an injected [`ImportIo`], so every step and every
//! way it ends is tested on any host; [`HelperRun`] is the Linux one.
//!
//! 1. **Room:** /var must hold more than the 2 GiB reserve (`ruya_ids::ROM_RESERVE_BYTES`, the
//!    mover's `statvfs`), else the job ends `failed`, `no-space`, before the drive is read.
//! 2. **The helper** (phase `scan`, then `copy` from its first `progress` on): the job's staging folder `<stage>/<job>/` is made (`mkdir`, then
//!    `fchmod` 0770: its group comes from the staging folder's setgid bit, and a setgid mode is
//!    never asked for, which the unit's `RestrictSUIDSGID` refuses, A11 point 4), a connection to
//!    `ruya-romimport`'s socket is made and the request (wire version 6: an import of the groups
//!    `Import`'s `systems` chose, every group without it: [`run`]'s `wanted`; ADR-048 A16 point
//!    6; without the console's folder when the drive is a location, `locations::is_left_out`) sent
//!    with two descriptors, the drive's folder and the job's
//!    (`ruya_seqpacket::send_with_fds`). Then [`hear`] reads its messages until `done` or
//!    `failed`: each `problem` kept for the job (counted, the first ones named), `progress` its `bytes_done` and rate
//!    ([`RomJob::copied`](crate::jobs::RomJob::copied)), each `entry` a set
//!    for the mover. A connection that ends after an `archive` message without `done` or `failed`
//!    is `bad-archive`, a problem naming that archive; one that ends otherwise, breaks the wire (another request's message included),
//!    refuses (`no-systems` too: the helper cannot read systems.toml, an image fault the player
//!    cannot mend) or stops answering for [`WAIT`] is `helper-failed`.
//! 3. **The mover** (phase `add`): `mover::import` clones or copies the sets in under the changes' lock and
//!    writes the index once (an entry of a group not chosen, the same `wanted`, is its `not-chosen`); each refused set's problem goes to the job after the helper's, a set
//!    dropped as no game to its `not_games` beside those `done` counted, the added ids go
//!    out in `EntriesChanged`.
//! 4. The job's staging folder is removed, whatever happened; the job ends `ok` (also when some
//!    sets were refused: their problems are on it) or as above.
//!
//! **Cancel** (`CancelJob`): checked before the helper is asked and before the mover; while the job
//! waits for the helper, the connection is shut down at once (`ruya_seqpacket::shutdown`), so the
//! helper's walk stops too. Once the mover runs the job is not cancelled: it ends as it would.
//!
//! Cost of one job: one `statvfs`, one `mkdirat` and one `fchmod`, one connection and one `sendmsg`;
//! per message of the helper one `recvmsg` (problems and progress update the job in memory; a
//! `JobChanged` at most twice a second); then the mover's (`mover.rs`), one table write per phase,
//! one after the mover and one at the end, and one removal of the job's folder. No spawn, no bus call.

use std::collections::HashSet;
use std::io;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use ruya_jobs::rate::Rate;
use ruya_jobs::record::{STATUS_CANCELLED, STATUS_FAILED, STATUS_OK};
use ruya_romimport_wire::names::shown;
use ruya_romimport_wire::wire::{self, Message, Wanted, MAX_MESSAGE};
use ruya_romimport_wire::{Failure, Problem, Refusal};

use crate::collection::Shared;
use crate::jobs::{
    Control, Jobs, PHASE_SCAN, REASON_BAD_ARCHIVE, REASON_COLLECTION, REASON_HELPER,
    REASON_NO_SPACE,
};
use crate::locations::is_left_out;
use crate::mover::{Moved, Outcome, StagedEntry, StagedMember};
use crate::refusals::Refusals;
use crate::status::Status;
use ruya_seqpacket::client::{Client, Exchange};
use ruya_systems::Systems;

/// How long one receive from the helper may wait: its walk sends nothing for up to its
/// `WALK_TIME` (600 s); after that it sends progress at least while it writes. The helper's unit
/// ends it after `RuntimeMaxSec=1h`, which closes the connection.
pub const WAIT: Duration = Duration::from_secs(660);

/// How the helper's side of a job ended.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Ending {
    /// `done`: every entry was sent.
    Done,
    /// `failed`: the job ended early (the helper's word).
    Failed(Failure),
    /// `refused`: the request was not taken.
    Refused(Refusal),
    /// The connection ended after an `archive` message without `done` or `failed`: the archive it
    /// named.
    BadArchive(String),
    /// The connection ended, broke the wire or failed (why, for the journal).
    Broken(String),
}

/// What the helper said in one job.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Heard {
    pub entries: Vec<StagedEntry>,
    /// Its problems.
    pub refusals: Refusals,
    /// The files that are not games, of its `done` (0 when none came).
    pub not_games: u32,
    pub ending: Ending,
}

/// `Import`'s `args` (ADR-048 A16 point 6) once their values were read off the bus.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImportArgs {
    /// A held scan of the volume that ended `ok`, which the import consumes.
    pub scan: Option<String>,
    /// The groups staged and copied.
    pub wanted: Wanted,
}

impl ImportArgs {
    /// The rules of `scan` and `systems`: `systems` needs `scan`, and is 1 to N+1 distinct ids of
    /// `systems` or `""` (N: its count); no `systems` is every group. Anything else is
    /// `InvalidArgument` (whether the scan is held is `Scans::claim`'s).
    pub fn new(
        scan: Option<String>,
        chosen: Option<Vec<String>>,
        systems: &Systems,
    ) -> Result<ImportArgs, Status> {
        let wanted = match chosen {
            None => Wanted::Every,
            Some(_) if scan.is_none() => return Err(Status::InvalidArgument),
            Some(groups) => {
                // Distinct ids of systems.toml or "": so at most N+1 of them.
                let known = groups.iter().all(|g| g.is_empty() || systems.contains(g));
                let once = groups
                    .iter()
                    .enumerate()
                    .all(|(n, g)| !groups[..n].contains(g));
                if groups.is_empty() || !known || !once {
                    return Err(Status::InvalidArgument);
                }
                Wanted::Only(groups)
            }
        };
        Ok(ImportArgs { scan, wanted })
    }
}

/// A set as the mover takes it, from the helper's entry; its `path` and `inner` in the one shown
/// form (the wire checks only their length).
pub fn staged(entry: wire::Entry) -> StagedEntry {
    StagedEntry {
        path: shown(&entry.path),
        inner: shown(&entry.inner),
        primary: usize::from(entry.primary),
        boot: usize::from(entry.boot),
        boot_at: entry.boot_at,
        discs: usize::from(entry.discs),
        members: entry
            .members
            .into_iter()
            .map(|m| StagedMember {
                staged: m.staged,
                name: m.name,
                size: m.size,
                sha1: m.hashes.sha1_hex(),
            })
            .collect(),
    }
}

/// Read the helper's messages until its side ends, whatever was asked: `archive` is
/// remembered (the end after one is `bad-archive`), `failed` and `refused` end it, a message off the
/// wire or a receive error breaks it, and every other message goes to `on`, which may end it.
pub(crate) fn converse(
    conn: &mut dyn Exchange,
    mut on: impl FnMut(Message) -> Option<Ending>,
) -> Ending {
    let mut archive = None;
    loop {
        let bytes = match conn.receive(MAX_MESSAGE) {
            Ok(bytes) => bytes,
            Err(e) => return Ending::Broken(e.to_string()),
        };
        if bytes.is_empty() {
            return match archive {
                Some(path) => Ending::BadArchive(path),
                None => Ending::Broken("the connection ended without done or failed".to_owned()),
            };
        }
        match wire::decode(&bytes) {
            Ok(Message::Archive { path }) => archive = Some(path),
            Ok(Message::Failed(failure)) => return Ending::Failed(failure),
            Ok(Message::Refused(refusal)) => return Ending::Refused(refusal),
            Ok(msg) => {
                if let Some(end) = on(msg) {
                    return end;
                }
            }
            Err(e) => return Ending::Broken(format!("the reply broke the wire: {}", e.0)),
        }
    }
}

/// Read the helper's messages until the job ends (module docs, step 2); `progress` is told the
/// bytes it has staged so far. A staged file is of one entry: the mover removes an entry's files
/// when it is done with them, so a helper that names one in two entries breaks the wire.
pub fn hear(conn: &mut dyn Exchange, progress: &mut dyn FnMut(u64, u64)) -> Heard {
    let mut entries = Vec::new();
    let mut named = HashSet::new();
    let mut refusals = Refusals::default();
    let mut not_games = 0;
    let ending = converse(conn, |msg| match msg {
        Message::Problem {
            problem,
            path,
            inner,
        } => {
            refusals.add(problem, &path, &inner);
            None
        }
        Message::Progress { bytes, copied, .. } => {
            progress(bytes, copied);
            None
        }
        Message::Entry(entry) => {
            if !entry.members.iter().all(|m| named.insert(m.staged)) {
                let why = "the reply broke the wire: a staged file is named by two entries";
                return Some(Ending::Broken(why.to_owned()));
            }
            entries.push(staged(entry));
            None
        }
        Message::Done(done) => {
            not_games = done.not_games;
            Some(Ending::Done)
        }
        _ => Some(Ending::Broken(
            "another request's message in an import".to_owned(),
        )),
    });
    Heard {
        entries,
        refusals,
        not_games,
        ending,
    }
}

/// What a job or a scan meets off Linux, where there is no helper to ask.
#[cfg(not(target_os = "linux"))]
pub(crate) fn no_helper(socket: &std::path::Path) -> io::Error {
    io::Error::new(
        io::ErrorKind::Unsupported,
        format!("{}: no import helper off Linux", socket.display()),
    )
}

/// Connect to the helper's `socket` and send `request` with `fds` (the drive's folder first); a
/// cancel of `control` shuts the connection down from then on, so a receive blocked on it returns.
#[cfg(target_os = "linux")]
pub(crate) fn ask_helper(
    socket: &std::path::Path,
    control: &Control,
    request: &wire::Request,
    fds: &[std::os::fd::BorrowedFd<'_>],
) -> io::Result<Client> {
    use std::os::fd::AsFd as _;
    let sock = ruya_seqpacket::connect(socket, WAIT)?;
    let stop = sock.try_clone()?;
    control.on_cancel(Some(Box::new(move || {
        // A receive blocked on the connection returns at once; an error means it ended already.
        let _ = ruya_seqpacket::shutdown(stop.as_fd());
    })));
    ruya_seqpacket::send_with_fds(sock.as_fd(), &wire::encode_request(request), fds)?;
    Ok(Client(sock))
}

/// What one job does outside its own logic (module docs): [`HelperRun`] on Linux, a fake in tests.
pub trait ImportIo {
    type Conn: Exchange;
    /// A monotonic clock in milliseconds (the rate of the copy is read against it).
    fn millis(&self) -> u64;
    /// The bytes free on /var for the service (`fsio::free_bytes` of the collection).
    fn free_bytes(&self) -> io::Result<u64>;
    /// Make the job's staging folder, connect to the helper and send `request` with the drive's
    /// and the folder's descriptors; `control` gets what ends the wait for the helper.
    fn open(&mut self, control: &Control, request: &wire::Request) -> io::Result<Self::Conn>;
    /// `mover::import` of `entries` for the groups of `wanted`, every added entry's `added` being
    /// `added`.
    fn copy_in(
        &mut self,
        shared: &Shared,
        entries: &[StagedEntry],
        added: u64,
        wanted: &Wanted,
    ) -> Result<Moved, Status>;
    /// `EntriesChanged` for the ids an import added.
    fn announce_added(&self, added: &[String]);
    /// Remove the job's staging folder (nothing there is not an error).
    fn clean_up(&mut self);
}

/// Run the job `id` (module docs) on the drive whose file system UUID is `fs_uuid`, for the groups of
/// `wanted`: the one value both the helper's request and the mover take, so neither can import a group
/// the other was not asked for.
/// `clock` is the time in Unix seconds.
pub fn run<I: ImportIo>(
    io: &mut I,
    shared: &Shared,
    jobs: &Jobs,
    job: (&str, &Control),
    fs_uuid: &str,
    wanted: &Wanted,
    clock: &dyn Fn() -> i64,
) {
    let (id, control) = job;
    let (status, reason) = steps(io, shared, jobs, job, fs_uuid, wanted, clock);
    io.clean_up();
    control.on_cancel(None);
    jobs.finish(id, status, reason, clock());
}

fn steps<I: ImportIo>(
    io: &mut I,
    shared: &Shared,
    jobs: &Jobs,
    (id, control): (&str, &Control),
    fs_uuid: &str,
    wanted: &Wanted,
    clock: &dyn Fn() -> i64,
) -> (&'static str, &'static str) {
    match io.free_bytes() {
        Ok(free) if free > ruya_ids::ROM_RESERVE_BYTES => {}
        Ok(_) => return (STATUS_FAILED, REASON_NO_SPACE),
        Err(e) => {
            eprintln!("ruya-gamedata: import {id}: the collection's free space is not read: {e}");
            return (STATUS_FAILED, REASON_COLLECTION);
        }
    }
    if control.cancelled() {
        return (STATUS_CANCELLED, "");
    }
    let request = wire::Request::Import {
        wanted: wanted.clone(),
        leave_out: is_left_out(shared, fs_uuid),
    };
    let mut conn = match io.open(control, &request) {
        Ok(conn) => conn,
        Err(e) => {
            eprintln!("ruya-gamedata: import {id}: the import helper is not reached: {e}");
            return (STATUS_FAILED, REASON_HELPER);
        }
    };
    let mut rate = Rate::default();
    let mut phase = PHASE_SCAN;
    let mut heard = hear(&mut conn, &mut |bytes, copied| {
        let now = io.millis();
        // The first one starts the copy, which is written to the table as every phase is.
        let first = phase == PHASE_SCAN;
        jobs.update(id, first, |job| {
            job.copied(bytes, copied, &mut rate, now);
            phase = job.phase;
        });
    });
    drop(conn);
    control.on_cancel(None);
    // A cancel shuts the connection down: its end then names no archive.
    let cancelled = control.cancelled();
    if let (Ending::BadArchive(path), false) = (&heard.ending, cancelled) {
        heard.refusals.add(Problem::BadArchive, path, "");
    }
    jobs.update(id, false, |job| {
        job.refusals = heard.refusals;
        job.not_games = heard.not_games;
    });
    if cancelled {
        return (STATUS_CANCELLED, "");
    }
    match &heard.ending {
        Ending::Done => {}
        Ending::Failed(failure) => return (STATUS_FAILED, failure.as_str()),
        Ending::BadArchive(_) => return (STATUS_FAILED, REASON_BAD_ARCHIVE),
        Ending::Refused(refusal) => {
            eprintln!("ruya-gamedata: import {id}: the import helper refused: {refusal}");
            return (STATUS_FAILED, REASON_HELPER);
        }
        Ending::Broken(why) => {
            eprintln!("ruya-gamedata: import {id}: the import helper: {why}");
            return (STATUS_FAILED, REASON_HELPER);
        }
    }
    let size = |entry: &StagedEntry| {
        let members = entry.members.iter();
        members.fold(0u64, |sum, m| sum.saturating_add(m.size))
    };
    let total = heard
        .entries
        .iter()
        .fold(0u64, |sum, e| sum.saturating_add(size(e)));
    jobs.update(id, true, |job| job.adding(total));
    let added = u64::try_from(clock()).unwrap_or(0);
    let moved = match io.copy_in(shared, &heard.entries, added, wanted) {
        Ok(moved) => moved,
        Err(_) => return (STATUS_FAILED, REASON_COLLECTION),
    };
    // Saved at once: the sets are filed, and a crash before the job ends must not lose their count.
    jobs.update(id, true, |job| {
        job.added = u32::try_from(moved.added.len()).unwrap_or(u32::MAX);
        for (entry, outcome) in heard.entries.iter().zip(&moved.outcomes) {
            match outcome {
                Outcome::Filed(_) => job.bytes_added = job.bytes_added.saturating_add(size(entry)),
                Outcome::Refused(problem) => job.refusals.add(*problem, &entry.path, &entry.inner),
                Outcome::Dropped => job.not_games = job.not_games.saturating_add(1),
            }
        }
    });
    io.announce_added(&moved.added);
    (STATUS_OK, "")
}

/// The Linux job (module docs): the drive's opened folder, the staging folder, the helper's
/// socket, the collection's folders and how `EntriesChanged` goes out.
pub struct HelperRun {
    pub drive: ruya_fs::Dir,
    /// The staging folder (`/var/lib/ruyaos/romstage`).
    pub stage: PathBuf,
    /// The job's id, its folder's name there.
    pub job: String,
    /// The helper's socket (`/run/ruya-romimport.sock`).
    pub socket: PathBuf,
    pub folders: crate::dbus::Folders,
    /// The helper's uid: every staged file must be its.
    pub helper_uid: u32,
    /// When the job started: `millis` counts from here.
    pub since: Instant,
    pub added: Added,
}

/// What `announce_added` calls with the ids the mover added (`EntriesChanged`, in `dbus.rs`).
pub type Added = Box<dyn Fn(&[String]) + Send>;

impl ImportIo for HelperRun {
    type Conn = Client;

    fn millis(&self) -> u64 {
        u64::try_from(self.since.elapsed().as_millis()).unwrap_or(u64::MAX)
    }

    fn free_bytes(&self) -> io::Result<u64> {
        crate::fsio::free_bytes(&self.folders.collection)
    }

    #[cfg(target_os = "linux")]
    fn open(&mut self, control: &Control, request: &wire::Request) -> io::Result<Self::Conn> {
        use std::os::fd::AsFd as _;
        use std::path::Path;
        let stage = ruya_fs::Dir::open(&self.stage)?;
        let rel = Path::new(&self.job);
        let folder = stage.make_dirs(rel)?;
        // The group came from the staging folder's setgid bit; 0770 lets the helper's group write.
        stage.set_mode(rel, 0o770)?;
        ask_helper(
            &self.socket,
            control,
            request,
            &[self.drive.as_fd(), folder.as_fd()],
        )
    }

    #[cfg(not(target_os = "linux"))]
    fn open(&mut self, _control: &Control, _request: &wire::Request) -> io::Result<Self::Conn> {
        Err(no_helper(&self.socket))
    }

    #[cfg(target_os = "linux")]
    fn copy_in(
        &mut self,
        shared: &Shared,
        entries: &[StagedEntry],
        added: u64,
        wanted: &Wanted,
    ) -> Result<Moved, Status> {
        use crate::fsio::{self, CollectionDir, StageJob, StateDir};
        use crate::mover::{self, Job};
        let opened = CollectionDir::open(&self.folders.collection).and_then(|fs| {
            let store = StateDir::open(&self.folders.state)?;
            let staging = StageJob::open(&self.stage, &self.job)?;
            Ok((fs, store, staging))
        });
        let (mut fs, mut store, mut staging) = opened.map_err(|e| {
            eprintln!("ruya-gamedata: import {}: the collection, its state or the staging folder does not open: {e}", self.job);
            Status::Failed
        })?;
        let collection = self.folders.collection.clone();
        let mut job = Job {
            fs: &mut fs,
            staging: &mut staging,
            store: &mut store,
            helper_uid: self.helper_uid,
            free_bytes: &move || fsio::free_bytes(&collection),
            random: &mut fsio::random_id_bytes,
            index_cap: crate::index::MAX_INDEX,
            added,
            wanted,
            journal: &|line| eprintln!("{line}"),
        };
        mover::import(shared, &mut job, entries)
    }

    #[cfg(not(target_os = "linux"))]
    fn copy_in(
        &mut self,
        _: &Shared,
        _: &[StagedEntry],
        _: u64,
        _: &Wanted,
    ) -> Result<Moved, Status> {
        Err(Status::Failed)
    }

    fn announce_added(&self, added: &[String]) {
        (self.added)(added);
    }

    fn clean_up(&mut self) {
        let removed = ruya_fs::Dir::open(&self.stage)
            .and_then(|stage| stage.remove(std::path::Path::new(&self.job), 1));
        if let Err(e) = removed {
            if e.kind() != io::ErrorKind::NotFound {
                eprintln!(
                    "ruya-gamedata: import {}: its staging folder is not removed (the next start does): {e}",
                    self.job
                );
            }
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::collection::Collection;
    use crate::index::Index;
    use crate::jobs::{Change, Goes, RomJob, PHASE_ADD, PHASE_COPY};
    use crate::mover::Problem;
    use crate::refusals::NamedProblem;
    use ruya_jobs::record::{REASON_INTERRUPTED, ROM_IMPORT};
    use ruya_romimport_wire::wire::{Done, Entry, EntryKind, Member};
    use ruya_romimport_wire::{Hashes, Problem as HelperProblem};
    use std::collections::VecDeque;
    use std::sync::atomic::{AtomicU32, Ordering};
    use std::sync::{Arc, Mutex};
    use zbus::{OwnedVariant, Variant};

    use crate::jobs::tests::NOW;

    /// The helper's side of one connection: the messages it sends (an empty one: it closed).
    /// The scan's tests use it too.
    #[derive(Default)]
    pub(crate) struct FakeConn(pub(crate) VecDeque<io::Result<Vec<u8>>>);

    impl Exchange for FakeConn {
        fn send(&mut self, _: &[u8]) -> io::Result<()> {
            Ok(())
        }
        fn receive(&mut self, _: usize) -> io::Result<Vec<u8>> {
            self.0.pop_front().unwrap_or(Ok(Vec::new()))
        }
    }

    fn msg(m: &Message) -> io::Result<Vec<u8>> {
        Ok(wire::encode(m))
    }

    /// An entry of staged files no other one names.
    fn entry(kind: EntryKind, names: &[&str], primary: u16, discs: u16) -> Entry {
        static STAGED: AtomicU32 = AtomicU32::new(0);
        Entry {
            kind,
            path: "roms/x".into(),
            inner: String::new(),
            primary,
            boot: primary,
            boot_at: 0,
            discs,
            members: names
                .iter()
                .enumerate()
                .map(|(n, name)| Member {
                    staged: STAGED.fetch_add(1, Ordering::Relaxed),
                    name: (*name).to_owned(),
                    size: 10,
                    hashes: Hashes {
                        sha1: [n as u8 + 1; 20],
                        crc32: 0,
                        md5: [0; 16],
                    },
                })
                .collect(),
        }
    }

    fn done(entries: u32) -> io::Result<Vec<u8>> {
        msg(&Message::Done(Done {
            walked: 9,
            entries,
            problems: 1,
            bytes: 99,
            not_games: 7,
        }))
    }

    /// The wire checks only a path's length (the helper is an unprivileged process), so gamedata
    /// makes the names of an entry plain itself: a control character and a direction override are
    /// `?` in the entry the mover gets, which is an archive's when `inner` is not empty.
    #[test]
    fn the_names_of_a_heard_entry_are_made_plain() {
        let mut packed = entry(EntryKind::File, &["Game.nes"], 0, 1);
        packed.path = "ro\u{1b}ms/\u{202e}Pack.zip".into();
        packed.inner = "in\u{7}ner/\u{2066}Game.nes".into();
        let loose = entry(EntryKind::File, &["Game.nes"], 0, 1);
        let mut conn = FakeConn(VecDeque::from([
            msg(&Message::Entry(packed)),
            msg(&Message::Entry(loose)),
            done(2),
        ]));
        let heard = hear(&mut conn, &mut |_, _| {});
        assert_eq!(heard.ending, Ending::Done);
        let names: Vec<_> = heard
            .entries
            .iter()
            .map(|e| (e.path.as_str(), e.inner.as_str(), e.from_archive()))
            .collect();
        assert_eq!(
            names,
            [
                ("ro?ms/?Pack.zip", "in?ner/?Game.nes", true),
                ("roms/x", "", false)
            ]
        );
    }

    /// A staged file named by two entries would go with the first of them: the job ends instead.
    #[test]
    fn a_staged_file_of_two_entries_breaks_the_wire() {
        let one = entry(EntryKind::File, &["a.nes"], 0, 1);
        let mut two = entry(EntryKind::Cue, &["b.cue", "b.bin"], 1, 1);
        two.members[1].staged = one.members[0].staged;
        let messages = [
            msg(&Message::Entry(one)),
            msg(&Message::Entry(two)),
            done(2),
        ];
        let heard = hear(&mut FakeConn(messages.into()), &mut |_, _| {});
        assert!(
            matches!(&heard.ending, Ending::Broken(why) if why.contains("two entries")),
            "{:?}",
            heard.ending
        );
    }

    /// The helper's messages: a problem counted, progress told, each entry a set (the three
    /// fixtures of vm-roms-check import: a zip's cue, an m3u of two discs, a cue of three
    /// tracks), then done.
    #[test]
    fn the_helper_is_heard_until_done() {
        let mut conn = FakeConn(VecDeque::from([
            msg(&Message::Problem {
                problem: HelperProblem::LinkOrDevice,
                path: "l".into(),
                inner: String::new(),
            }),
            msg(&Message::Archive {
                path: "z.zip".into(),
            }),
            msg(&Message::Progress {
                files: 2,
                bytes: 40,
                copied: 30,
            }),
            msg(&Message::Entry(entry(
                EntryKind::Cue,
                &["Set.cue", "Set.bin"],
                1,
                1,
            ))),
            msg(&Message::Entry(entry(
                EntryKind::M3u,
                &[
                    "G.m3u",
                    "G (Disc 1).cue",
                    "G (Disc 1).bin",
                    "G (Disc 2).cue",
                    "G (Disc 2).bin",
                ],
                2,
                2,
            ))),
            msg(&Message::Entry(entry(
                EntryKind::Cue,
                &[
                    "G.cue",
                    "G (Track 1).bin",
                    "G (Track 2).bin",
                    "G (Track 3).bin",
                ],
                1,
                1,
            ))),
            done(3),
        ]));
        let mut told = Vec::new();
        let heard = hear(&mut conn, &mut |b, c| told.push((b, c)));
        assert_eq!(heard.ending, Ending::Done);
        assert_eq!(told, [(40, 30)]);
        assert_eq!(
            heard.refusals.named(),
            [NamedProblem::new(HelperProblem::LinkOrDevice, "l", "")]
        );
        assert_eq!(heard.not_games, 7);
        assert_eq!(heard.entries.len(), 3);
        assert_eq!(heard.entries[1].members.len(), 5);
        assert_eq!(heard.entries[1].primary, 2);
        assert_eq!(
            heard.entries[1].discs, 2,
            "the helper's disc count reaches the mover"
        );
        assert_eq!(heard.entries[2].discs, 1);
        assert_eq!(heard.entries[1].members[2].sha1, "03".repeat(20));
    }

    /// The end after an `archive` without done or failed is `bad-archive`; the end otherwise, a
    /// message off the wire and a receive error (a timeout) are broken; failed and refused are the
    /// helper's words.
    #[test]
    fn every_way_the_helper_ends_is_named() {
        let archive = || {
            msg(&Message::Archive {
                path: "a.7z".into(),
            })
        };
        let cases: Vec<(Vec<io::Result<Vec<u8>>>, Ending)> = vec![
            (
                vec![archive(), Ok(Vec::new())],
                Ending::BadArchive("a.7z".into()),
            ),
            (
                vec![Ok(Vec::new())],
                Ending::Broken("the connection ended without done or failed".into()),
            ),
            (
                vec![msg(&Message::Failed(Failure::NoSpace))],
                Ending::Failed(Failure::NoSpace),
            ),
            (
                vec![msg(&Message::Refused(Refusal::NotThePeer))],
                Ending::Refused(Refusal::NotThePeer),
            ),
            (
                vec![Ok(vec![wire::VERSION, 99])],
                Ending::Broken("the reply broke the wire: unknown kind".into()),
            ),
            (
                vec![msg(&Message::ScanDone(wire::ScanDone::default()))],
                Ending::Broken("another request's message in an import".into()),
            ),
            (
                vec![Err(io::Error::new(io::ErrorKind::WouldBlock, "timed out"))],
                Ending::Broken("timed out".into()),
            ),
        ];
        for (messages, want) in cases {
            let mut conn = FakeConn(messages.into());
            let heard = hear(&mut conn, &mut |_, _| {});
            assert_eq!(heard.ending, want);
        }
    }

    /// A job's world: what the helper says, the free bytes, what the mover answers.
    struct Fake {
        messages: Vec<io::Result<Vec<u8>>>,
        free: io::Result<u64>,
        open_fails: bool,
        moved: Result<Moved, Status>,
        /// Cancel the job while it waits for the helper (as `CancelJob` from the bus).
        cancel_in_helper: bool,
        /// Cancel the job while the mover runs.
        cancel_in_mover: bool,
        on_copy: Option<Box<dyn Fn()>>,
        opened: bool,
        /// What the helper was asked.
        asked: Option<wire::Request>,
        copied: Option<usize>,
        announced: Mutex<Vec<String>>,
        cleaned: bool,
        /// The job table's folder.
        table: std::path::PathBuf,
        /// The job as the next start would find it when the service died in `clean_up`.
        after_a_crash: Option<Dict>,
        /// The job after the run.
        job: Option<RomJob>,
        /// The job's bytes as its scan found them (0: no scan).
        total: u64,
        /// The clock: a second later at each look.
        millis: std::cell::Cell<u64>,
    }

    impl Fake {
        fn new(messages: Vec<io::Result<Vec<u8>>>) -> Fake {
            Fake {
                messages,
                free: Ok(10 << 30),
                open_fails: false,
                moved: Ok(Moved {
                    outcomes: vec![
                        Outcome::Filed("a".repeat(32)),
                        Outcome::Refused(Problem::Duplicate),
                    ],
                    added: vec!["a".repeat(32)],
                }),
                cancel_in_helper: false,
                cancel_in_mover: false,
                on_copy: None,
                opened: false,
                asked: None,
                copied: None,
                announced: Mutex::default(),
                cleaned: false,
                table: std::path::PathBuf::new(),
                after_a_crash: None,
                job: None,
                total: 0,
                millis: std::cell::Cell::default(),
            }
        }
    }

    impl ImportIo for Fake {
        type Conn = FakeConn;
        fn millis(&self) -> u64 {
            self.millis.set(self.millis.get() + 1000);
            self.millis.get()
        }
        fn free_bytes(&self) -> io::Result<u64> {
            match &self.free {
                Ok(n) => Ok(*n),
                Err(e) => Err(io::Error::new(e.kind(), "statvfs")),
            }
        }
        fn open(&mut self, control: &Control, request: &wire::Request) -> io::Result<FakeConn> {
            self.asked = Some(request.clone());
            self.opened = true;
            if self.open_fails {
                return Err(io::ErrorKind::ConnectionRefused.into());
            }
            let messages: VecDeque<_> = std::mem::take(&mut self.messages).into();
            if self.cancel_in_helper {
                // The interrupt ends the wait: here, by dropping what the helper would still say.
                let shut = Arc::new(Mutex::new(false));
                let flag = Arc::clone(&shut);
                control.on_cancel(Some(Box::new(move || *flag.lock().unwrap() = true)));
                control.cancel();
                assert!(*shut.lock().unwrap(), "the cancel reached the connection");
                // What the helper said before the shutdown, then the end of the connection.
                return Ok(FakeConn(messages));
            }
            Ok(FakeConn(messages))
        }
        fn copy_in(
            &mut self,
            _: &Shared,
            entries: &[StagedEntry],
            added: u64,
            wanted: &Wanted,
        ) -> Result<Moved, Status> {
            assert_eq!(added, NOW as u64);
            assert_eq!(wanted, &Wanted::Every);
            self.copied = Some(entries.len());
            if let Some(cancel) = &self.on_copy {
                cancel();
            }
            self.moved.clone()
        }
        fn announce_added(&self, added: &[String]) {
            self.announced.lock().unwrap().extend_from_slice(added);
        }
        fn clean_up(&mut self) {
            self.cleaned = true;
            // The table as it is on the disk now, read as a start reads it.
            let copy = tempfile::tempdir().unwrap();
            for file in std::fs::read_dir(&self.table).unwrap() {
                let file = file.unwrap();
                std::fs::copy(file.path(), copy.path().join(file.file_name())).unwrap();
            }
            let (jobs, _) = crate::jobs::tests::recorded(copy.path());
            self.after_a_crash = jobs.list().unwrap().pop().map(|(_, record)| record);
        }
    }

    fn shared() -> Shared {
        let systems = crate::testsupport::systems();
        Shared::new(Collection::new(systems, Ok(Index::default())))
    }

    /// Run one job over `fake`: its final record and every change announced.
    fn run_job(fake: &mut Fake) -> (Dict, Vec<Change>) {
        run_job_on(fake, &shared(), "6257-3969")
    }

    /// The same with the collection `shared`, for the drive `fs_uuid`.
    fn run_job_on(fake: &mut Fake, shared: &Shared, fs_uuid: &str) -> (Dict, Vec<Change>) {
        let dir = tempfile::tempdir().unwrap();
        fake.table = dir.path().to_owned();
        let (jobs, seen) = crate::jobs::tests::recorded(dir.path());
        let (id, control) = jobs
            .start(
                ROM_IMPORT,
                "p1",
                Goes::to("STICK", crate::index::INTERNAL_LOCATION),
                fake.total,
                NOW,
            )
            .unwrap();
        if fake.cancel_in_mover {
            let control = Arc::clone(&control);
            fake.on_copy = Some(Box::new(move || control.cancel()));
        }
        run(
            fake,
            shared,
            &jobs,
            (&id, &control),
            fs_uuid,
            &Wanted::Every,
            &|| NOW,
        );
        assert!(
            fake.cleaned,
            "the staging folder is removed whatever happened"
        );
        fake.job = jobs.table().unwrap().get(&id).cloned();
        let list = jobs.list().unwrap();
        let (owner, record) = list.into_iter().last().unwrap();
        assert_eq!(owner, "p1");
        let seen = seen.lock().unwrap().clone();
        (record, seen)
    }

    type Dict = ruya_jobs::record::Dict;

    fn word(d: &Dict, key: &str) -> String {
        <&str>::try_from(&*d[key]).unwrap().to_owned()
    }

    /// A helper that told once of `bytes` behind it, `copied` of them, and then of two files.
    fn two_files(bytes: u64, copied: u64) -> Fake {
        Fake::new(vec![
            msg(&Message::Progress {
                files: 1,
                bytes,
                copied,
            }),
            msg(&Message::Entry(entry(EntryKind::File, &["a.nes"], 0, 1))),
            msg(&Message::Entry(entry(EntryKind::File, &["b.nes"], 0, 1))),
            done(2),
        ])
    }

    /// A job the helper finished: the mover copies the sets in, the refused one is a problem of
    /// the job, it ends ok with its final state announced last; phases scan, copy, add. Without a
    /// scan its total is 0 until the helper is done, then what the sets hold.
    #[test]
    fn a_job_scans_copies_and_ends_ok() {
        let mut fake = two_files(10, 10);
        let (record, seen) = run_job(&mut fake);
        assert_eq!(fake.copied, Some(2));
        assert_eq!(word(&record, "status"), "ok");
        assert_eq!(word(&record, "reason"), "");
        assert_eq!(word(&record, "phase"), PHASE_ADD);
        assert_eq!(&*record["bytes_total"], &Variant::from(20u64));
        assert_eq!(&*record["bytes_done"], &Variant::from(20u64));
        assert_eq!(
            &*record["bytes_added"],
            &Variant::from(10u64),
            "one is filed"
        );
        let mut phases: Vec<String> = seen.iter().map(|c| word(&c.record, "phase")).collect();
        phases.dedup();
        assert_eq!(phases, [PHASE_SCAN, PHASE_COPY, PHASE_ADD]);
        let copy = &seen
            .iter()
            .find(|c| word(&c.record, "phase") == PHASE_COPY)
            .expect("it copied")
            .record;
        assert_eq!(figures(copy), [0, 10, 0, 0, 0], "the total is not known");
        assert!(seen.last().unwrap().last);
        assert_eq!(seen.iter().filter(|c| c.last).count(), 1);
        assert_eq!(*fake.announced.lock().unwrap(), ["a".repeat(32)]);
        assert_eq!(&*record["percent"], &Variant::from(100u32));
    }

    /// ADR-048 A42.11: the helper leaves the console's folder out on a drive that is a location of this
    /// console, and on no other.
    #[test]
    fn a_locations_drive_is_imported_without_its_folder() {
        use crate::testsupport::{with_a_place, PLACE_UUID};
        for (shared, fs_uuid, leave_out) in [
            (with_a_place(), PLACE_UUID, true),
            (with_a_place(), "D3F0-0001", false),
            (with_a_place(), "", false),
            (shared(), PLACE_UUID, false),
        ] {
            let mut fake = two_files(10, 10);
            let (record, _) = run_job_on(&mut fake, &shared, fs_uuid);
            assert_eq!(word(&record, "status"), "ok");
            let wanted = Wanted::Every;
            assert_eq!(
                fake.asked,
                Some(wire::Request::Import { wanted, leave_out }),
                "{fs_uuid:?}"
            );
        }
    }

    /// percent, bytes_done, bytes_total, rate_bps, eta_s.
    fn figures(d: &Dict) -> [u64; 5] {
        let small = |v: &OwnedVariant| u64::from(u32::try_from(&**v).expect("a u"));
        let large = |v: &OwnedVariant| u64::try_from(&**v).expect("a t");
        [
            small(&d["percent"]),
            large(&d["bytes_done"]),
            large(&d["bytes_total"]),
            large(&d["rate_bps"]),
            small(&d["eta_s"]),
        ]
    }

    /// RUY-1877: a job of one large file whose scan found 1 GB, told of ten times at 100 MB a second:
    /// its total is there from the start, its share, rate and time left follow the copy, the rate
    /// 0 until there is one; a helper that says more than the total (an archive's files beside a
    /// set) or less than before moves nothing past it or back; `add` has no copy left, and only the
    /// job that ended ok says 100.
    #[test]
    fn one_large_file_shows_how_far_it_is() {
        const MB: u64 = 1_000_000;
        let progress = |bytes| {
            msg(&Message::Progress {
                files: 0,
                bytes: bytes * MB,
                copied: bytes * MB,
            })
        };
        let mut messages: Vec<_> = (0..10).map(|n| progress(n * 100)).collect();
        messages.extend([progress(1200), progress(700)]);
        messages.push(msg(&Message::Entry(entry(
            EntryKind::File,
            &["a.nes"],
            0,
            1,
        ))));
        messages.push(done(1));
        let mut fake = Fake::new(messages);
        fake.total = 1000 * MB;
        let (record, seen) = run_job(&mut fake);
        let of = |phase: &str| -> Vec<[u64; 5]> {
            seen.iter()
                .filter(|c| !c.last && word(&c.record, "phase") == phase)
                .map(|c| figures(&c.record))
                .collect()
        };
        assert_eq!(of(PHASE_SCAN), [[0, 0, 1000 * MB, 0, 0]]);
        let mut want = vec![[0, 0, 1000 * MB, 0, 0]];
        want.extend((1..10).map(|n| [n * 10, n * 100 * MB, 1000 * MB, 100 * MB, 10 - n]));
        let copy = of(PHASE_COPY);
        assert_eq!(copy[..10], want);
        for after in &copy[10..] {
            assert_eq!(after[..3], [99, 1000 * MB, 1000 * MB]);
            assert_eq!(after[4], 0, "nothing is left");
        }
        for add in of(PHASE_ADD) {
            assert_eq!(add, [99, 1000 * MB, 1000 * MB, 0, 0]);
        }
        assert_eq!(figures(&record), [100, 1000 * MB, 1000 * MB, 0, 0]);
    }

    /// RUY-1877: a file of 780 MB of a job of 2 GB is refused after 100 MB of it: it is behind the job
    /// at once, the rate stays that of the copy and the time left is what the rest takes.
    #[test]
    fn a_refused_large_file_is_no_speed() {
        const MB: u64 = 1_000_000;
        const TOTAL: u64 = 2000;
        // 100 MB a second: the first good file, a part of the bad one, its settling, the second good one.
        let bytes = [0, 100, 200, 300, 400, 1180, 1280, 1380, 1480];
        let mut messages: Vec<_> = (0u64..)
            .zip(bytes)
            .map(|(n, bytes)| {
                msg(&Message::Progress {
                    files: 0,
                    bytes: bytes * MB,
                    copied: n * 100 * MB,
                })
            })
            .collect();
        messages.push(done(0));
        let mut fake = Fake::new(messages);
        fake.total = TOTAL * MB;
        let (_, seen) = run_job(&mut fake);
        let told: Vec<[u64; 5]> = seen
            .iter()
            .filter(|c| word(&c.record, "phase") == PHASE_COPY)
            .map(|c| figures(&c.record))
            .collect();
        assert!(told.len() >= bytes.len());
        for (figures, bytes) in told.iter().zip(bytes).skip(1) {
            let [_, done, _, rate, eta] = *figures;
            assert_eq!(done, bytes * MB);
            assert_eq!(rate, 100 * MB, "at {bytes} MB");
            assert_eq!(eta, (TOTAL - bytes).div_ceil(100), "at {bytes} MB");
        }
    }

    /// RUY-1877: without a scan the total comes with `add`; what the job said before is not taken
    /// back when most of it was refused (1000 bytes behind it, 20 of them in its sets).
    #[test]
    fn a_job_without_a_scan_never_takes_bytes_back() {
        let mut fake = two_files(1000, 20);
        let (record, seen) = run_job(&mut fake);
        let done: Vec<u64> = seen.iter().map(|c| figures(&c.record)[1]).collect();
        assert!(done.is_sorted(), "{done:?}");
        assert_eq!(figures(&record), [100, 1000, 1000, 0, 0]);
    }

    /// A job cancelled, or whose drive is pulled, while a file is copied ends as it did before it
    /// told its bytes: with what it had reached, no rate and never 100.
    #[test]
    fn a_job_that_ends_inside_a_file_keeps_what_it_reached() {
        let half = || {
            msg(&Message::Progress {
                files: 0,
                bytes: 500,
                copied: 500,
            })
        };
        let failed = msg(&Message::Failed(Failure::DriveUnreadable));
        for (cancel, end, status, reason) in [
            (true, None, "cancelled", ""),
            (false, Some(failed), "failed", "drive-unreadable"),
        ] {
            let mut fake = Fake::new(
                [Some(half()), Some(half()), end]
                    .into_iter()
                    .flatten()
                    .collect(),
            );
            fake.total = 1000;
            fake.cancel_in_helper = cancel;
            let (record, _) = run_job(&mut fake);
            assert_eq!(word(&record, "status"), status);
            assert_eq!(word(&record, "reason"), reason);
            assert_eq!(word(&record, "phase"), PHASE_COPY);
            assert_eq!(figures(&record), [50, 500, 1000, 0, 0]);
            assert_eq!(fake.copied, None, "the mover is not run");
        }
    }

    /// What the finished job names: (code, file, member).
    fn refused(fake: &Fake) -> Vec<(String, String, String)> {
        let job = fake.job.as_ref().expect("the job ran");
        job.problems()
            .iter()
            .map(|p| (p.code.name().to_owned(), p.file.clone(), p.member.clone()))
            .collect()
    }

    /// The record's added, duplicates, not_games and problems.
    fn counts(record: &Dict) -> [u32; 4] {
        ["added", "duplicates", "not_games", "problems"]
            .map(|k| u32::try_from(&*record[k]).expect("a count"))
    }

    /// ADR-048 A21.7: the helper's refusals and the mover's are one count and one list, the
    /// problems before the duplicates; a mover's refusal names its entry's archive and member; an
    /// entry the mover drops as no game adds to `not_games` and is no problem; and no announced
    /// change of the job holds a name of the drive.
    #[test]
    fn a_job_tells_what_the_helper_and_the_mover_refused() {
        let problem = |problem, path: &str| {
            msg(&Message::Problem {
                problem,
                path: path.into(),
                inner: String::new(),
            })
        };
        let packed = |inner: &str| {
            let mut e = entry(EntryKind::File, &["x.iso"], 0, 1);
            e.path = "planted/Pack.zip".into();
            e.inner = inner.into();
            msg(&Message::Entry(e))
        };
        let mut fake = Fake::new(vec![
            packed("Twice.iso"),
            packed("New.iso"),
            packed("Known.iso"),
            problem(HelperProblem::LinkOrDevice, "planted/link"),
            packed("boot.bin"),
            packed("Torn.iso"),
            done(5),
        ]);
        fake.moved = Ok(Moved {
            outcomes: vec![
                Outcome::Refused(Problem::Duplicate),
                Outcome::Filed("a".repeat(32)),
                Outcome::Refused(Problem::Duplicate),
                Outcome::Dropped,
                Outcome::Refused(Problem::HashMismatch),
            ],
            added: vec!["a".repeat(32)],
        });
        let (record, seen) = run_job(&mut fake);
        assert_eq!(counts(&record), [1, 2, 7 + 1, 2]);
        // The sets are filed: a crash before the job ends keeps what it did.
        let crashed = fake
            .after_a_crash
            .as_ref()
            .expect("the job is in the table");
        assert_eq!(word(crashed, "reason"), REASON_INTERRUPTED);
        assert_eq!(counts(crashed), counts(&record));
        let want = [
            ("link-or-device", "planted/link", ""),
            ("hash-mismatch", "planted/Pack.zip", "Torn.iso"),
            ("duplicate", "planted/Pack.zip", "Twice.iso"),
            ("duplicate", "planted/Pack.zip", "Known.iso"),
        ]
        .map(|(c, f, m)| (c.to_owned(), f.to_owned(), m.to_owned()));
        assert_eq!(refused(&fake), want);
        for change in &seen {
            let served = format!("{:?}", change.record);
            for name in ["planted", "Pack", "Known", "Torn"] {
                assert!(!served.contains(name), "{name}: {served}");
            }
            if !change.last {
                assert_eq!(counts(&change.record), [0; 4], "while it runs");
            }
        }
    }

    /// Criterion 1: /var at or below the reserve ends the job `no-space` before the helper is
    /// asked; free space that cannot be read ends it `collection-failed`, also before.
    #[test]
    fn below_the_reserve_the_job_fails_no_space_before_the_drive_is_read() {
        for (free, reason) in [
            (Ok(ruya_ids::ROM_RESERVE_BYTES), "no-space"),
            (Ok(0), "no-space"),
            (Err(io::Error::other("x")), "collection-failed"),
        ] {
            let mut fake = Fake::new(vec![done(0)]);
            fake.free = free;
            let (record, _) = run_job(&mut fake);
            assert!(!fake.opened, "the helper is not asked");
            assert_eq!(word(&record, "status"), "failed");
            assert_eq!(word(&record, "reason"), reason);
        }
    }

    /// Every way the helper's side ends that is not `done` ends the job failed with its reason,
    /// and the mover is never run.
    #[test]
    fn a_helper_that_does_not_finish_fails_the_job() {
        let archive = || {
            msg(&Message::Archive {
                path: "a.7z".into(),
            })
        };
        for (messages, open_fails, reason) in [
            (vec![archive(), Ok(Vec::new())], false, "bad-archive"),
            (
                vec![msg(&Message::Failed(Failure::DriveUnreadable))],
                false,
                "drive-unreadable",
            ),
            (
                vec![msg(&Message::Failed(Failure::NoSpace))],
                false,
                "no-space",
            ),
            (
                vec![msg(&Message::Refused(Refusal::NotThePeer))],
                false,
                "helper-failed",
            ),
            (vec![Ok(Vec::new())], false, "helper-failed"),
            (vec![], true, "helper-failed"),
        ] {
            let mut fake = Fake::new(messages);
            fake.open_fails = open_fails;
            let (record, _) = run_job(&mut fake);
            assert_eq!(fake.copied, None, "{reason}");
            assert_eq!(word(&record, "status"), "failed", "{reason}");
            assert_eq!(word(&record, "reason"), reason);
        }
    }

    /// The mover's failure (an unreadable index, a plan not written) is `collection-failed`.
    #[test]
    fn a_mover_that_fails_fails_the_job() {
        let mut fake = Fake::new(vec![done(0)]);
        fake.moved = Err(Status::Failed);
        let (record, _) = run_job(&mut fake);
        assert_eq!(word(&record, "reason"), "collection-failed");
    }

    /// A cancel while the job waits for the helper ends the wait at once (the interrupt) and the
    /// job `cancelled`, without the mover.
    #[test]
    fn a_cancel_ends_the_wait_for_the_helper() {
        let mut fake = Fake::new(vec![done(1)]);
        fake.cancel_in_helper = true;
        let (record, _) = run_job(&mut fake);
        assert_eq!(fake.copied, None);
        assert_eq!(word(&record, "status"), "cancelled");
        assert_eq!(word(&record, "reason"), "");
    }

    /// A cancel while the mover copies the sets in does not stop it: the job ends as it would, and
    /// what it added stays (the ROM Manager's cancel card says so, RUY-1593).
    #[test]
    fn a_cancel_while_the_mover_runs_changes_nothing() {
        let mut fake = Fake::new(vec![
            msg(&Message::Entry(entry(EntryKind::File, &["a.nes"], 0, 1))),
            msg(&Message::Entry(entry(EntryKind::File, &["b.nes"], 0, 1))),
            done(2),
        ]);
        fake.cancel_in_mover = true;
        let (record, _) = run_job(&mut fake);
        assert_eq!(word(&record, "status"), "ok");
        assert_eq!(*fake.announced.lock().unwrap(), ["a".repeat(32)]);
    }

    /// The connection ending after an `archive` message names that archive (`bad-archive`, a
    /// problem of the job), unless a cancel shut it down: then the job ends `cancelled` and no
    /// archive is blamed.
    #[test]
    fn only_an_end_that_was_not_a_cancel_blames_the_archive() {
        let archive = || {
            msg(&Message::Archive {
                path: "zips/a.7z".into(),
            })
        };
        let mut fake = Fake::new(vec![archive(), Ok(Vec::new())]);
        let (record, _) = run_job(&mut fake);
        assert_eq!(word(&record, "reason"), "bad-archive");
        assert_eq!(
            refused(&fake),
            [(
                "bad-archive".to_owned(),
                "zips/a.7z".to_owned(),
                String::new()
            )]
        );
        assert_eq!(counts(&record), [0, 0, 0, 1], "counted and named alike");
        let mut fake = Fake::new(vec![archive()]);
        fake.cancel_in_helper = true;
        let (record, _) = run_job(&mut fake);
        assert_eq!(word(&record, "status"), "cancelled");
        assert_eq!(refused(&fake), []);
        assert_eq!(counts(&record), [0; 4]);
    }
}
