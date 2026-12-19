//! The mover (ADR-048 A11 point 4, owner 2026-11-29 on multi-disc sets; RUY-1310): it takes the
//! entries the import helper staged in `<job>/<n>` and copies them into the collection, then
//! writes the index. It never renames a staged file into the collection: the helper's user wrote
//! it, so its owner, links and bytes are not the collection's.
//!
//! **Per entry** ([`import`]), in this order, each refusal a named [`Problem`] of that entry alone:
//! 1. its form: 1 to 128 members in the order `OpenRom` serves (`ruya_ids::check_member_order`, A11
//!    point 7: a single file is its own primary, a set has its descriptor first and a primary
//!    that is a file the descriptor names), a disc count the members hold
//!    (`ruya_ids::check_disc_count`, RUY-1591), every name `ruya_fs::valid_file_name`
//!    and `ruya_ids::plain_text`, written once, every sha1 40 lowercase hex, no staged number twice
//!    (`bad-entry`, `member-name-twice`); its system is its group (`Systems::group`, the one rule
//!    of ADR-048 A16 point 3: the system the primary member's extension names; `""`, an entry that
//!    needs a system (A11 point 6, `index.rs`), for a set, a disc image or an extension several
//!    systems list; a loose file of any other extension is `not-a-game`, which the helper should
//!    have dropped; an entry of a group the import did not choose, `Job::wanted` from `Import`'s
//!    `systems` (A16 point 6), is `not-chosen`, as the helper should have dropped it too) and its
//!    title the first member's file stem (`ruya_systems::title`; the first
//!    member is the descriptor of a set), cut to `MAX_TITLE` at a character boundary;
//! 2. a duplicate: the same system (or a new entry that needs one, or an entry that needs one is
//!    known: A18 point 7) and the same member sha1s as an entry of the index or an earlier one of this job (a set by its whole list of member sha1s,
//!    never the primary alone; a single file also when it is a member of a known set, so it is not
//!    counted twice) is `duplicate`;
//! 3. its id, from 16 bytes of `getrandom` through `ruya_ids::entry_id_from`, drawn again when an
//!    entry has it; its `added` is the job's time (`Job::added`). Before anything is copied the job's planned sets are written to `pending.json`
//!    (the service's state, beside the index): the start-up [`sweep`] removes only what it names;
//! 4. the index would stay within `MAX_INDEX` (`index-full`), and /var has the set's bytes free
//!    above `ruya_ids::ROM_RESERVE_BYTES` (`no-space`; `statvfs` before each set, A11 point 5);
//! 5. the set is copied into the hidden folder `<system>/.<id>/` (`layout::temp_set_name`), member
//!    by member: the staged file is opened by ruya-fs's confined walk (`O_NOFOLLOW`, a regular file
//!    only) and checked on its handle: a regular file (`staged-not-file`), one link
//!    (`staged-links`), owned by the helper's user (`staged-owner`), the size the helper gave
//!    (`staged-size`); it is copied into a new file (created exclusively, `fchmod` 0644 despite the
//!    unit's `UMask=0077`) and hashed while it is copied; a sha1 that is not the helper's is
//!    `hash-mismatch` (the helper's hash only previews identification); the copy is flushed and
//!    the staged file removed. Then the folder is flushed, renamed to `<system>/<id>` and its
//!    parent flushed. A set that fails at any member removes its hidden folder: no half set.
//!
//! **One change at a time** (`Shared::job`, held for the whole of `import`; Delete and FixMatch,
//! `manage.rs`, take it too; readers never take it). The change's `pending.json` ([`Plan`]) is the
//! sets an earlier change or the start-up sweep kept for the next start, then its own; when it
//! ends, the kept ones are written back. A `pending.json` that does not read refuses the change
//! (it may name folders to remove).
//!
//! **Per job** the index is written once, after every set is in place (`Shared::write`: the file
//! first, then the index in memory). A write that fails removes the job's new folders, and their
//! entries are `index-failed`; a write that reports an error after its rename is read back, and
//! when that cannot tell, the sets and the plan are left to the next start. Then `pending.json` is emptied. A crash at any point leaves hidden
//! folders, or whole set folders the index does not name; both are in `pending.json`, so the next
//! start removes them ([`sweep`]) and no half set or unlisted set stays. Locks: the index is read
//! once per job under the read lock (a snapshot for the duplicates and the cap); copying holds
//! no lock; the write lock is held for the swap only.

use std::collections::{HashMap, HashSet};
use std::io::{self, Read, Write};
use std::path::Path;

use serde::{Deserialize, Serialize};
use sha1::{Digest, Sha1};

use crate::collection::{IndexWrite, Shared};
use crate::entry_rules::{self, EntryFault, MemberRef};
use crate::index::{Change, Entry, Index, Member, Shape, INDEX_FILE, MAX_TITLE};
use crate::layout::{self, FILE_MODE, NEEDS_SYSTEM_DIR};
use crate::status::Status;
use ruya_ids::{ENTRY_ID_BYTES, ROM_RESERVE_BYTES};
use ruya_romimport_wire::wire::Wanted;
use ruya_systems::{display_text, Group, Systems};

/// The planned sets of the running job, in the service's state folder beside the index.
pub const PENDING_FILE: &str = "pending.json";
/// The largest pending file read (a job of 100 000 entries is about 7 MiB).
pub const MAX_PENDING: u64 = 16 * 1024 * 1024;
/// The import's staging folder (`tmpfiles.d/ruyaos.conf`, 2770 ruya-gamedata:ruya-romstage).
pub const STAGE_DIR: &str = "/var/lib/ruyaos/romstage";
/// How many times a new id is drawn when an entry has it already.
const ID_DRAWS: usize = 4;

/// Why one entry was not copied in (stable codes: the job's problems, RUY-1384).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Problem {
    /// Not of its form (module docs, step 1).
    BadEntry,
    /// Two members have one name.
    MemberNameTwice,
    /// A loose file whose extension no system lists and that is no disc image (ADR-048 A16 point
    /// 3, `Systems::group`): the helper never stages one, so this is a helper that broke the rule.
    NotAGame,
    /// An entry of a group the import did not choose (ADR-048 A16 point 6: `Import`'s `systems`):
    /// the helper stages only the chosen groups, so this too is a helper that broke the rule.
    NotChosen,
    /// The same system and the same member sha1s as an entry of the collection or of this job.
    Duplicate,
    /// The index file would be larger than `MAX_INDEX`.
    IndexFull,
    /// /var has not the set's bytes free above the reserve.
    NoSpace,
    /// A staged file could not be opened (missing, a link, not a regular file).
    StagedUnreadable,
    /// A staged file is not a regular file.
    StagedNotFile,
    /// A staged file has more than one link.
    StagedLinks,
    /// A staged file is not owned by the helper's user.
    StagedOwner,
    /// A staged file has another size than the helper gave.
    StagedSize,
    /// gamedata's sha1 of a staged file is not the helper's.
    HashMismatch,
    /// Writing the collection failed.
    CopyFailed,
    /// The set was copied, but the index could not be written: it was removed again.
    IndexFailed,
}

impl Problem {
    pub fn code(self) -> &'static str {
        match self {
            Problem::BadEntry => "bad-entry",
            Problem::MemberNameTwice => "member-name-twice",
            Problem::NotAGame => "not-a-game",
            Problem::NotChosen => "not-chosen",
            Problem::Duplicate => "duplicate",
            Problem::IndexFull => "index-full",
            Problem::NoSpace => "no-space",
            Problem::StagedUnreadable => "staged-unreadable",
            Problem::StagedNotFile => "staged-not-file",
            Problem::StagedLinks => "staged-links",
            Problem::StagedOwner => "staged-owner",
            Problem::StagedSize => "staged-size",
            Problem::HashMismatch => "hash-mismatch",
            Problem::CopyFailed => "copy-failed",
            Problem::IndexFailed => "index-failed",
        }
    }
}

/// One staged member as the helper described it (its wire's `Member`, RUY-1309).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StagedMember {
    /// The staged file `<job>/<staged>`.
    pub staged: u32,
    /// The member's own file name.
    pub name: String,
    pub size: u64,
    /// 40 lowercase hex digits.
    pub sha1: String,
}

/// One entry as the helper described it: a set (the descriptor first) or one file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StagedEntry {
    /// The member whose sha1 is the entry's (A10 point 6).
    pub primary: usize,
    /// Its discs, the helper's count (`index.rs`, RUY-1591).
    pub discs: usize,
    pub members: Vec<StagedMember>,
}

/// What `fstat` of an opened staged file says.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StagedStat {
    pub regular: bool,
    pub links: u64,
    pub uid: u32,
    pub size: u64,
}

/// The job's staging folder `<job>/` (`StageJob` on Linux, a fake in tests).
pub trait Staging {
    type File: Read;
    /// Open `<job>/<staged>` for reading (never through a link) and `fstat` the handle.
    fn open(&mut self, staged: u32) -> io::Result<(Self::File, StagedStat)>;
    /// Remove `<job>/<staged>`.
    fn remove(&mut self, staged: u32) -> io::Result<()>;
}

/// The collection's writes, below its root (`CollectionDir`, or a fake in tests). `dir` is a
/// system folder (`layout::system_dir`), `id` an entry id.
pub trait CollectionFs {
    /// An open hidden set folder.
    type Set;
    type File: Write;
    /// Make `<dir>/.<id>/` (0700) empty: whatever is there is removed first, never followed.
    fn start_set(&mut self, dir: &str, id: &str) -> io::Result<Self::Set>;
    /// Create the member `name` in the set folder, exclusively, with mode 0644.
    fn create(&mut self, set: &Self::Set, name: &str) -> io::Result<Self::File>;
    /// Flush a member's bytes (`fsync`).
    fn finish(&mut self, file: Self::File) -> io::Result<()>;
    /// Flush the set folder, rename `<dir>/.<id>` to `<dir>/<id>` and flush `<dir>`.
    fn commit_set(&mut self, set: Self::Set, dir: &str, id: &str) -> io::Result<()>;
    /// Remove `<dir>/<name>` (a set folder or a hidden one) and what is in it, never through a
    /// link; nothing there is not an error.
    fn remove_set(&mut self, dir: &str, name: &str) -> io::Result<()>;
    /// Rename the set folder `<from>/<id>` to `<to>/<id>` whole (FixMatch of the system; `<to>`
    /// made 0700 when missing), then flush both folders (and the root when `<to>` is new).
    /// Nothing at `<from>/<id>` is `NotFound` (a live FixMatch fails on it; the take-back and the
    /// sweep read it as "moved already", [`moved_already`]); a folder at `<to>/<id>` as well is
    /// `AlreadyExists`, and nothing moves.
    fn move_set(&mut self, from: &str, to: &str, id: &str) -> io::Result<()>;
}

/// The service's state files: the index and the pending sets (`StateDir`, or a fake in tests).
pub trait StateStore {
    /// Write `index.json` atomically (0600).
    fn write_index(&mut self, text: &str) -> io::Result<()>;
    /// Write `pending.json` atomically (0600).
    fn write_pending(&mut self, text: &str) -> io::Result<()>;
    /// `pending.json`; `None` when there is none.
    fn read_pending(&self) -> io::Result<Option<String>>;
    /// `index.json` as it is on disk (`None` when there is none): read back only when its write
    /// reported an error (`Shared::write`).
    fn read_index(&self) -> io::Result<Option<String>>;
}

/// What one job needs besides its entries.
pub struct Job<'a, C: CollectionFs, S: Staging> {
    pub fs: &'a mut C,
    pub staging: &'a mut S,
    pub store: &'a mut dyn StateStore,
    /// The uid of `ruya-romimport`: every staged file must be its.
    pub helper_uid: u32,
    /// The bytes free on /var for this user (`statvfs`).
    pub free_bytes: &'a dyn Fn() -> io::Result<u64>,
    /// `ENTRY_ID_BYTES` random bytes (`getrandom`).
    pub random: &'a mut dyn FnMut() -> io::Result<[u8; ENTRY_ID_BYTES]>,
    /// The largest index file the job may grow: `MAX_INDEX` (smaller in tests).
    pub index_cap: u64,
    /// When the job runs, seconds since the epoch: every entry it adds has this `added` (the
    /// caller reads the clock; RUY-1366).
    pub added: u64,
    /// The groups the import chose (`Import`'s `systems`, ADR-048 A16 point 6): an entry of
    /// another is `not-chosen`.
    pub wanted: &'a Wanted,
}

/// What a job did: per entry given, its new id or its problem, in order; and the new ids (the
/// `added` of `EntriesChanged`, each set once).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Moved {
    pub outcomes: Vec<Result<String, Problem>>,
    pub added: Vec<String>,
}

/// One planned set of `pending.json`: a set an import fills or a Delete removes is at `<dir>/<id>`
/// (the sweep removes it when the index does not name it); a set FixMatch moves (`from`) goes from
/// `<from>/<id>` to `<dir>/<id>` (the sweep puts it where the index says).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PendingSet {
    pub dir: String,
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct PendingDoc {
    version: u32,
    sets: Vec<PendingSet>,
}

fn pending_text(sets: &[PendingSet]) -> String {
    let doc = PendingDoc {
        version: 1,
        sets: sets.to_vec(),
    };
    // Strings only: serialising cannot fail.
    serde_json::to_string(&doc).expect("the pending sets serialise")
}

/// The pending sets of `text`; the whole file is refused when one set is not a system folder and
/// an entry id, or moves from a folder that is not a system folder (it is never acted on in part).
fn parse_pending(text: &str) -> Result<Vec<PendingSet>, String> {
    let doc: PendingDoc = serde_json::from_str(text).map_err(|e| e.to_string())?;
    if doc.version != 1 {
        return Err(format!("version {}, not 1", doc.version));
    }
    let folder = |dir: &str| dir == NEEDS_SYSTEM_DIR || ruya_ids::valid_system_id(dir);
    for s in &doc.sets {
        if !folder(&s.dir)
            || !ruya_ids::valid_entry_id(&s.id)
            || s.from.as_deref().is_some_and(|from| !folder(from))
        {
            return Err(format!("{:?}/{:?} is not a set folder", s.dir, s.id));
        }
    }
    Ok(doc.sets)
}

/// The plan of the running change (an import job, a Delete, a FixMatch), in `pending.json`: the
/// sets an earlier change or the sweep kept for the next start, which every write keeps.
pub(crate) struct Plan {
    kept: Vec<PendingSet>,
}

impl Plan {
    /// The kept sets of `pending.json`. `Failed` (logged with `what`) when it does not read: it
    /// may name folders to remove, so it is never overwritten (fail closed).
    pub(crate) fn read(store: &dyn StateStore, what: &str) -> Result<Plan, Status> {
        match store
            .read_pending()
            .map_err(|e| e.to_string())
            .and_then(|t| t.map_or(Ok(Vec::new()), |t| parse_pending(&t)))
        {
            Ok(kept) => Ok(Plan { kept }),
            Err(why) => {
                eprintln!(
                    "ruya-gamedata: {what}: {PENDING_FILE} is not usable, nothing changed: {why}"
                );
                Err(Status::Failed)
            }
        }
    }

    /// Write the kept sets and `own`, before anything of `own` is touched.
    pub(crate) fn write(&self, store: &mut dyn StateStore, own: &[PendingSet]) -> io::Result<()> {
        let pending: Vec<PendingSet> = self.kept.iter().chain(own).cloned().collect();
        store.write_pending(&pending_text(&pending))
    }

    /// The change is done (or wholly taken back): `pending.json` back to the kept sets.
    pub(crate) fn end(&self, store: &mut dyn StateStore) {
        clear_pending(store, &self.kept);
    }
}

/// The one duplicate rule (module docs, step 2), over any key of a member: the mover's is its
/// sha1, the scan's prediction its (name, size) (ADR-048 A16 point 4, `scan.rs`). A set is a
/// duplicate by the sorted keys of all its members, never one alone; a single file also when it is
/// a member of a known set; and only within its group: a known entry of the same system, or of any
/// system for a new entry that needs one (`""`), as that entry could be filed under any; and a
/// known entry that needs one (`""`) is a twin of a new entry of any system (A18 point 7).
pub(crate) struct Twins<K> {
    /// A set's sorted member keys -> the systems of the entries that have them.
    sets: HashMap<Vec<K>, Vec<String>>,
    /// Any member's key -> the systems of the entries that have it.
    files: HashMap<K, Vec<String>>,
}

impl<K: Clone + Eq + Ord + std::hash::Hash> Twins<K> {
    pub(crate) fn new() -> Twins<K> {
        Twins {
            sets: HashMap::new(),
            files: HashMap::new(),
        }
    }

    /// The members' keys, sorted: a set's key, whatever the order of its members.
    fn set_key(keys: &[K]) -> Vec<K> {
        let mut key = keys.to_vec();
        key.sort();
        key
    }

    /// An entry of `system` with members of `keys` is known from now on.
    pub(crate) fn remember(&mut self, system: &str, keys: &[K]) {
        let push = |list: &mut Vec<String>| {
            if !list.iter().any(|s| s == system) {
                list.push(system.to_owned());
            }
        };
        if keys.len() > 1 {
            push(self.sets.entry(Self::set_key(keys)).or_default());
        }
        for k in keys {
            push(self.files.entry(k.clone()).or_default());
        }
    }

    /// An entry of `system` (`""`: a new one that needs a system) with members of `keys` would be
    /// a duplicate. A known entry of `""` is a twin of a new entry of any system (ADR-048 A18
    /// point 7: the same disc imported once as `""` and once signed is one disc).
    pub(crate) fn duplicate(&self, system: &str, keys: &[K]) -> bool {
        let same = |systems: &Vec<String>| {
            system.is_empty() || systems.iter().any(|s| s.is_empty() || s == system)
        };
        match keys {
            [one] => self.files.get(one).is_some_and(same),
            _ => self.sets.get(&Self::set_key(keys)).is_some_and(same),
        }
    }
}

/// What the collection and the job so far hold, for the duplicate rule (an import's and
/// FixMatch's, `manage.rs`): the members' sha1s, and the ids taken.
pub(crate) struct Known {
    twins: Twins<String>,
    ids: HashSet<String>,
}

fn sha1s(members: &[Member]) -> Vec<String> {
    members.iter().map(|m| m.sha1.clone()).collect()
}

impl Known {
    pub(crate) fn of(index: &Index) -> Known {
        Known::build(index, None)
    }

    /// As [`Self::of`], but entry `id` does not count as a twin: FixMatch's fix of that entry is
    /// not a duplicate of itself (a needs-a-system entry is a twin of any system, A18 point 7).
    /// Its id stays taken.
    pub(crate) fn of_except(index: &Index, id: &str) -> Known {
        Known::build(index, Some(id))
    }

    fn build(index: &Index, except: Option<&str>) -> Known {
        let mut known = Known {
            twins: Twins::new(),
            ids: HashSet::new(),
        };
        for e in index.all() {
            if except == Some(e.id.as_str()) {
                known.ids.insert(e.id.clone());
            } else {
                known.remember(&e.system, &e.id, &e.members);
            }
        }
        // A left-out entry's id stays its own: it is written back and may be read again.
        known.ids.extend(index.kept_ids().iter().cloned());
        known
    }

    fn remember(&mut self, system: &str, id: &str, members: &[Member]) {
        self.twins.remember(system, &sha1s(members));
        self.ids.insert(id.to_owned());
    }

    /// Module docs, step 2: an entry of `system` (`""`: a new one that needs a system) with these
    /// members would be a duplicate.
    pub(crate) fn duplicate(&self, system: &str, members: &[Member]) -> bool {
        self.twins.duplicate(system, &sha1s(members))
    }
}

/// Step 1 of the module docs: the entry's form, then its system and title.
fn check_form(systems: &Systems, e: &StagedEntry) -> Result<(String, String), Problem> {
    // The shape rules the index is read with (`entry_rules.rs`, RUY-1532); the mover adds its
    // own: a staged file is one member.
    let refs: Vec<MemberRef<'_>> = e
        .members
        .iter()
        .map(|m| (m.name.as_str(), m.sha1.as_str()))
        .collect();
    entry_rules::check_shape(&refs, e.primary, e.discs).map_err(|_| Problem::BadEntry)?;
    entry_rules::check_members(&refs).map_err(|fault| match fault {
        EntryFault::NameTwice(_) => Problem::MemberNameTwice,
        _ => Problem::BadEntry,
    })?;
    let mut staged = HashSet::new();
    if !e.members.iter().all(|m| staged.insert(m.staged)) {
        return Err(Problem::BadEntry);
    }
    let first = &e.members[0].name;
    let system = match systems.group(first, &e.members[e.primary].name) {
        Group::System(id) => id.to_owned(),
        Group::NeedsSystem => String::new(),
        Group::NotAGame => return Err(Problem::NotAGame),
    };
    let title = cut(ruya_systems::title(first), MAX_TITLE);
    if !display_text(title, MAX_TITLE) {
        return Err(Problem::BadEntry);
    }
    Ok((system, title.to_owned()))
}

/// `text` cut to at most `max` bytes at a character boundary.
fn cut(text: &str, max: usize) -> &str {
    let mut end = text.len().min(max);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    &text[..end]
}

/// A planned set: where it goes and the entry it becomes.
struct Planned {
    at: usize,
    dir: String,
    entry: Entry,
}

/// Copy `src` (at most `size + 1` bytes of it) to `dst`, hashing what is copied: the bytes copied
/// and their sha1.
fn copy_hashing(src: &mut dyn Read, dst: &mut dyn Write, size: u64) -> io::Result<(u64, String)> {
    let mut src = src.take(size.saturating_add(1));
    let mut buf = vec![0u8; 256 * 1024];
    let mut sha = Sha1::new();
    let mut copied = 0u64;
    loop {
        let n = match src.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        };
        dst.write_all(&buf[..n])?;
        sha.update(&buf[..n]);
        copied += n as u64;
    }
    dst.flush()?;
    let hex = sha.finalize().iter().fold(String::new(), |mut s, b| {
        use std::fmt::Write as _;
        let _ = write!(s, "{b:02x}");
        s
    });
    Ok((copied, hex))
}

fn copy_failed(what: &str, e: &io::Error) -> Problem {
    eprintln!("ruya-gamedata: import: {what}: {e}");
    Problem::CopyFailed
}

/// One member into the open set folder (module docs, step 5).
fn copy_member<C: CollectionFs, S: Staging>(
    job: &mut Job<'_, C, S>,
    set: &C::Set,
    m: &StagedMember,
) -> Result<(), Problem> {
    let (mut file, stat) = job.staging.open(m.staged).map_err(|e| {
        eprintln!("ruya-gamedata: import: staged file {}: {e}", m.staged);
        Problem::StagedUnreadable
    })?;
    if !stat.regular {
        return Err(Problem::StagedNotFile);
    }
    if stat.links != 1 {
        return Err(Problem::StagedLinks);
    }
    if stat.uid != job.helper_uid {
        return Err(Problem::StagedOwner);
    }
    if stat.size != m.size {
        return Err(Problem::StagedSize);
    }
    let mut out = job
        .fs
        .create(set, &m.name)
        .map_err(|e| copy_failed(&m.name, &e))?;
    let (copied, sha1) = match copy_hashing(&mut file, &mut out, m.size) {
        Ok(done) => done,
        Err(e) => return Err(copy_failed(&m.name, &e)),
    };
    if copied != m.size {
        return Err(Problem::StagedSize);
    }
    if sha1 != m.sha1 {
        return Err(Problem::HashMismatch);
    }
    job.fs.finish(out).map_err(|e| copy_failed(&m.name, &e))?;
    if let Err(e) = job.staging.remove(m.staged) {
        // The job's folder goes when the job ends; a file left there is only space until then.
        eprintln!(
            "ruya-gamedata: import: staged file {} not removed: {e}",
            m.staged
        );
    }
    Ok(())
}

/// One set into `<dir>/<id>`, all of it or nothing (module docs, step 5). A hidden folder that
/// cannot be removed after a failure sets `left`: `pending.json` is then kept for the next start.
fn copy_set<C: CollectionFs, S: Staging>(
    job: &mut Job<'_, C, S>,
    dir: &str,
    id: &str,
    staged: &StagedEntry,
    left: &mut bool,
) -> Result<(), Problem> {
    let set = job
        .fs
        .start_set(dir, id)
        .map_err(|e| copy_failed(&format!("{dir}/{id}"), &e))?;
    let mut copied = Ok(());
    for m in &staged.members {
        copied = copy_member(job, &set, m);
        if copied.is_err() {
            break;
        }
    }
    let done = copied.and_then(|()| {
        job.fs
            .commit_set(set, dir, id)
            .map_err(|e| copy_failed(&format!("{dir}/{id}"), &e))
    });
    if done.is_err() {
        if let Err(e) = job.fs.remove_set(dir, &layout::temp_set_name(id)) {
            // The next start removes it (pending.json names it).
            eprintln!("ruya-gamedata: import: {dir}/.{id} not removed: {e}");
            *left = true;
        }
    }
    done
}

/// Draw an id no entry has (`ID_DRAWS` tries).
fn new_id(
    random: &mut dyn FnMut() -> io::Result<[u8; ENTRY_ID_BYTES]>,
    known: &Known,
) -> Result<String, Status> {
    for _ in 0..ID_DRAWS {
        let bytes = random().map_err(|e| {
            eprintln!("ruya-gamedata: import: no random bytes for an entry id: {e}");
            Status::Failed
        })?;
        let id = ruya_ids::entry_id_from(bytes);
        if !known.ids.contains(&id) {
            return Ok(id);
        }
    }
    eprintln!("ruya-gamedata: import: {ID_DRAWS} entry ids drawn were all taken");
    Err(Status::Failed)
}

/// A poisoned lock (a thread panicked holding it): the call fails, the service goes on.
pub(crate) fn poisoned<T>(_: T) -> Status {
    eprintln!("ruya-gamedata: the collection's lock is poisoned");
    Status::Failed
}

/// Copy a job's staged entries into the collection and add them to its index (module docs).
/// `Failed` before anything is written when the index could not be read (a corrupt index is
/// never overwritten), when no id can be drawn, or when `pending.json` cannot be written.
pub fn import<C: CollectionFs, S: Staging>(
    collection: &Shared,
    job: &mut Job<'_, C, S>,
    entries: &[StagedEntry],
) -> Result<Moved, Status> {
    // One job at a time, from the first read to the last write (readers never take it).
    let _job = collection.job()?;
    // The sets an earlier job or the start-up sweep kept for the next start stay named.
    let plan = Plan::read(&*job.store, "import")?;
    let (systems, mut known, mut index_len) = {
        let c = collection.read()?;
        let index = c.index()?;
        (
            c.systems_file().clone(),
            Known::of(index),
            index.to_json().len() as u64,
        )
    };
    let mut outcomes: Vec<Result<String, Problem>> = vec![Err(Problem::BadEntry); entries.len()];
    let mut planned = Vec::new();
    for (at, e) in entries.iter().enumerate() {
        let entry = check_form(&systems, e).and_then(|(system, title)| {
            if !job.wanted.takes(&system) {
                return Err(Problem::NotChosen);
            }
            let members: Vec<Member> = e
                .members
                .iter()
                .map(|m| Member {
                    name: m.name.clone(),
                    size: m.size,
                    sha1: m.sha1.clone(),
                })
                .collect();
            if known.duplicate(&system, &members) {
                return Err(Problem::Duplicate);
            }
            Ok((system, title, members))
        });
        let (system, title, members) = match entry {
            Ok(parts) => parts,
            Err(problem) => {
                outcomes[at] = Err(problem);
                continue;
            }
        };
        let id = new_id(job.random, &known)?;
        let shape = Shape {
            primary: e.primary,
            discs: e.discs,
        };
        let entry = match Entry::new(id, system, title, shape, members, job.added, &systems) {
            Ok(entry) => entry,
            Err(why) => {
                eprintln!("ruya-gamedata: import: entry {at}: {why}");
                outcomes[at] = Err(Problem::BadEntry);
                continue;
            }
        };
        known.remember(&entry.system, &entry.id, &entry.members);
        let dir = layout::system_dir(&systems, &entry.system)
            .map_err(|_| Status::Failed)?
            .to_owned();
        planned.push(Planned { at, dir, entry });
    }
    let own: Vec<PendingSet> = planned
        .iter()
        .map(|p| PendingSet {
            dir: p.dir.clone(),
            id: p.entry.id.clone(),
            from: None,
        })
        .collect();
    if !own.is_empty() {
        plan.write(&mut *job.store, &own).map_err(|e| {
            eprintln!("ruya-gamedata: import: {PENDING_FILE} not written, nothing copied: {e}");
            Status::Failed
        })?;
    }
    let mut placed: Vec<Planned> = Vec::new();
    let mut left = false;
    for p in planned {
        let staged = &entries[p.at];
        let len = p.entry.encoded_len();
        let bytes = staged
            .members
            .iter()
            .fold(0u64, |sum, m| sum.saturating_add(m.size));
        let need = bytes.saturating_add(ROM_RESERVE_BYTES);
        let room = match (job.free_bytes)() {
            Ok(free) => free >= need,
            Err(e) => {
                eprintln!("ruya-gamedata: import: statvfs: {e}");
                false
            }
        };
        let done = if index_len.saturating_add(len) > job.index_cap {
            Err(Problem::IndexFull)
        } else if !room {
            Err(Problem::NoSpace)
        } else {
            copy_set(job, &p.dir, &p.entry.id, staged, &mut left)
        };
        match done {
            Ok(()) => {
                index_len += len;
                placed.push(p);
            }
            Err(problem) => outcomes[p.at] = Err(problem),
        }
    }
    let added: Vec<String> = placed.iter().map(|p| p.entry.id.clone()).collect();
    if !placed.is_empty() {
        let change = Change {
            added: placed.iter().map(|p| p.entry.clone()).collect(),
            ..Change::default()
        };
        let wrote = collection.write(change, &mut *job.store);
        if let IndexWrite::Unknown(why) = &wrote {
            // index.json may name the sets: nothing is removed and pending.json keeps them, so
            // the next start keeps the listed ones and removes the others.
            eprintln!("ruya-gamedata: import: {why}; the job's sets are left to the next start");
            for p in &placed {
                outcomes[p.at] = Err(Problem::IndexFailed);
            }
            return Ok(Moved {
                outcomes,
                added: Vec::new(),
            });
        }
        if let IndexWrite::NotWritten(why) = wrote {
            eprintln!("ruya-gamedata: import: {why}; the job's sets are removed");
            for p in &placed {
                outcomes[p.at] = Err(Problem::IndexFailed);
                if let Err(e) = job.fs.remove_set(&p.dir, &p.entry.id) {
                    eprintln!(
                        "ruya-gamedata: import: {}/{} not removed: {e}",
                        p.dir, p.entry.id
                    );
                    left = true;
                }
            }
            if !left {
                plan.end(&mut *job.store);
            }
            return Ok(Moved {
                outcomes,
                added: Vec::new(),
            });
        }
        for p in &placed {
            outcomes[p.at] = Ok(p.entry.id.clone());
        }
    }
    // A folder a failure left stays named in pending.json: the next start removes it.
    if !own.is_empty() && !left {
        plan.end(&mut *job.store);
    }
    Ok(Moved { outcomes, added })
}

/// Write `pending.json` back to `kept` (the sets an earlier change or the sweep left for the next
/// start; empty when there are none). A failure is logged: the next start finds every set it
/// names in the index, or removes it, and empties it then.
fn clear_pending(store: &mut dyn StateStore, kept: &[PendingSet]) {
    if let Err(e) = store.write_pending(&pending_text(kept)) {
        eprintln!("ruya-gamedata: {PENDING_FILE} not emptied: {e}");
    }
}

/// What the start-up sweep did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Swept {
    /// The sets `pending.json` named whose hidden folders are gone now.
    pub named: usize,
    /// Of those, the ones the index does not name, whose set folders are gone now too.
    pub unlisted: usize,
    /// The sets a FixMatch moved whose folder is now where the index says (`PendingSet::from`).
    pub moved: usize,
    /// `pending.json` was kept for the next start (why, logged).
    pub kept: bool,
}

/// The start-up sweep of the sets a change left (module docs): every set `pending.json` names loses
/// its hidden folder `<dir>/.<id>` (never in the index), and its folder `<dir>/<id>` when `index`
/// does not name it (an import's set the index never got, a Delete's set the index no longer
/// names). A set a FixMatch moved is put where `index` says: its folder renamed back to `<from>`
/// or on to `<dir>` (`CollectionFs::move_set`); when `index` no longer names it (a Delete after a
/// move the plan kept), both `<from>/<id>` and `<dir>/<id>` are removed, as for any set the index
/// does not name. `index` is `Some` only when the
/// index read cleanly (the file read, and no entry left out): with a corrupt or partly read index
/// nothing but hidden folders is removed or moved and `pending.json` is kept, so a sweep can never
/// take a listed entry. A `pending.json` that does not read is kept and nothing is removed.
/// Nothing outside what it names is ever looked at.
pub fn sweep<C: CollectionFs>(
    fs: &mut C,
    store: &mut dyn StateStore,
    index: Option<&Index>,
) -> Swept {
    let mut swept = Swept::default();
    let sets = match store
        .read_pending()
        .map_err(|e| e.to_string())
        .and_then(|text| text.map_or(Ok(Vec::new()), |text| parse_pending(&text)))
    {
        Ok(sets) => sets,
        Err(why) => {
            eprintln!("ruya-gamedata: {PENDING_FILE} is not usable, kept, nothing swept: {why}");
            swept.kept = true;
            return swept;
        }
    };
    if sets.is_empty() {
        return swept;
    }
    let mut all_done = true;
    for s in &sets {
        if let Some(from) = &s.from {
            let Some(index) = index else { continue };
            match sweep_move(fs, index, from, s) {
                Ok(Settled::Moved) => swept.moved += 1,
                Ok(Settled::Removed) => swept.unlisted += 1,
                Err(why) => {
                    eprintln!("ruya-gamedata: sweep: {}/{}: {why}", s.dir, s.id);
                    all_done = false;
                }
            }
            continue;
        }
        match fs.remove_set(&s.dir, &layout::temp_set_name(&s.id)) {
            Ok(()) => swept.named += 1,
            Err(e) => {
                eprintln!("ruya-gamedata: sweep: {}/.{} not removed: {e}", s.dir, s.id);
                all_done = false;
            }
        }
        let Some(index) = index else { continue };
        if index.get(&s.id).is_some() {
            continue;
        }
        match fs.remove_set(&s.dir, &s.id) {
            Ok(()) => swept.unlisted += 1,
            Err(e) => {
                eprintln!("ruya-gamedata: sweep: {}/{} not removed: {e}", s.dir, s.id);
                all_done = false;
            }
        }
    }
    if index.is_none() {
        eprintln!(
            "ruya-gamedata: the index did not read cleanly: {PENDING_FILE} is kept, no set folder is removed"
        );
        swept.kept = true;
    } else if all_done {
        clear_pending(store, &[]);
    } else {
        swept.kept = true;
    }
    swept
}

/// A FixMatch's move between `<from>/<id>` and `<dir>/<id>` made to agree with `index`: the
/// folder renamed to the system the index names (from wherever of the two it is); both folders
/// removed when the index no longer names the entry. An entry the index names under a third
/// folder is left as it is (an error: the plan is kept, nothing is guessed).
fn sweep_move<C: CollectionFs>(
    fs: &mut C,
    index: &Index,
    from: &str,
    s: &PendingSet,
) -> Result<Settled, String> {
    let Some(entry) = index.get(&s.id) else {
        // No entry names it any more (a Delete after the move): neither folder is a set.
        for dir in [from, s.dir.as_str()] {
            fs.remove_set(dir, &s.id)
                .map_err(|e| format!("{dir}/{} not removed: {e}", s.id))?;
        }
        return Ok(Settled::Removed);
    };
    let want = layout::folder_of(&entry.system);
    let other = if want == s.dir {
        from
    } else if want == from {
        s.dir.as_str()
    } else {
        return Err(format!("the index files it under {want:?}: left as it is"));
    };
    moved_already(fs.move_set(other, want, &s.id))
        .map(|()| Settled::Moved)
        .map_err(|e| format!("not moved to {want}: {e}"))
}

/// What the sweep did with a planned move.
enum Settled {
    /// The folder is where the index says.
    Moved,
    /// The index no longer names the entry: both folders are gone.
    Removed,
}

/// A move whose source is not there is one that happened already (the take-back and the sweep,
/// which may run after the rename): `Ok`. Any other answer as it is.
pub(crate) fn moved_already(moved: io::Result<()>) -> io::Result<()> {
    match moved {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        other => other,
    }
}

/// The folders a job left in the staging folder, removed at start (no job runs then); their
/// names, for the job table to mark those jobs interrupted (RUY-1384). A folder that cannot be
/// removed is logged and left.
pub fn sweep_staging(stage: &ruya_fs::Dir) -> Vec<String> {
    let entries = match stage.entries(Path::new("")) {
        Ok(entries) => entries,
        Err(e) => {
            eprintln!("ruya-gamedata: the staging folder is not readable, not swept: {e}");
            return Vec::new();
        }
    };
    let mut removed = Vec::new();
    for (name, _) in entries {
        let shown = name.to_string_lossy().into_owned();
        // `<job>/<n>`: the job's folder and its files, one level.
        match stage.remove(Path::new(&name), 1) {
            Ok(()) => removed.push(shown),
            Err(e) => eprintln!("ruya-gamedata: staging: a stale job folder is not removed: {e}"),
        }
    }
    removed
}

/// A hidden set folder `CollectionDir` filled, and whether its system folder is new.
pub struct OpenSet {
    dir: ruya_fs::Dir,
    new_system: bool,
}

/// `CollectionFs` on the collection folder, through `ruya-fs` (every folder below it opened
/// without following a link; new folders 0700).
pub struct CollectionDir {
    root: ruya_fs::Dir,
}

impl CollectionDir {
    pub fn open(root: &Path) -> io::Result<CollectionDir> {
        Ok(CollectionDir {
            root: ruya_fs::Dir::open(root)?,
        })
    }
}

impl CollectionFs for CollectionDir {
    type Set = OpenSet;
    type File = std::fs::File;

    fn start_set(&mut self, dir: &str, id: &str) -> io::Result<OpenSet> {
        let new_system = self.root.kind(Path::new(dir))?.is_none();
        let rel = Path::new(dir).join(layout::temp_set_name(id));
        self.root.remove(&rel, 1)?;
        // ruya-fs makes every folder 0700 (`ruya_fs::PRIVATE_DIR`), the collection's mode.
        Ok(OpenSet {
            dir: self.root.make_dirs(&rel)?,
            new_system,
        })
    }

    fn create(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
        let file = set.dir.create_new(name, FILE_MODE)?;
        // On the handle: the unit's UMask=0077 made it 0600.
        ruya_fs::set_file_mode(&file, FILE_MODE)?;
        Ok(file)
    }

    fn finish(&mut self, file: std::fs::File) -> io::Result<()> {
        file.sync_all()
    }

    fn commit_set(&mut self, set: OpenSet, dir: &str, id: &str) -> io::Result<()> {
        set.dir.sync()?;
        let new_system = set.new_system;
        drop(set);
        let parent = self.root.walk(Path::new(dir))?;
        parent.rename(
            Path::new(&layout::temp_set_name(id)),
            &parent,
            Path::new(id),
        )?;
        parent.sync()?;
        // A system folder this set made is an entry of the collection root: flushed too, so the
        // index never names a set under a folder a power cut took back.
        if new_system {
            self.root.sync()?;
        }
        Ok(())
    }

    fn remove_set(&mut self, dir: &str, name: &str) -> io::Result<()> {
        self.root.remove(&Path::new(dir).join(name), 1)
    }

    fn move_set(&mut self, from: &str, to: &str, id: &str) -> io::Result<()> {
        let (src, dst) = (Path::new(from).join(id), Path::new(to).join(id));
        if self.root.kind(&src)?.is_none() {
            return Err(io::Error::new(
                io::ErrorKind::NotFound,
                format!("{from}/{id} is not there"),
            ));
        }
        if self.root.kind(&dst)?.is_some() {
            return Err(io::Error::new(
                io::ErrorKind::AlreadyExists,
                format!("{to}/{id} is there already"),
            ));
        }
        let new_system = self.root.kind(Path::new(to))?.is_none();
        self.root.rename(&src, &self.root, &dst)?;
        self.root.walk(Path::new(to))?.sync()?;
        self.root.walk(Path::new(from))?.sync()?;
        // A system folder the move made is an entry of the collection root: flushed too.
        if new_system {
            self.root.sync()?;
        }
        Ok(())
    }
}

/// `StateStore` on the service's state folder (`/var/lib/ruyaos/gamedata`).
pub struct StateDir {
    dir: ruya_fs::Dir,
}

impl StateDir {
    pub fn open(state: &Path) -> io::Result<StateDir> {
        Ok(StateDir {
            dir: ruya_fs::Dir::open(state)?,
        })
    }
}

impl StateStore for StateDir {
    fn write_index(&mut self, text: &str) -> io::Result<()> {
        self.dir.write(Path::new(INDEX_FILE), text.as_bytes())
    }

    fn write_pending(&mut self, text: &str) -> io::Result<()> {
        self.dir.write(Path::new(PENDING_FILE), text.as_bytes())
    }

    fn read_pending(&self) -> io::Result<Option<String>> {
        read_text(&self.dir, PENDING_FILE, MAX_PENDING)
    }

    fn read_index(&self) -> io::Result<Option<String>> {
        read_text(&self.dir, INDEX_FILE, crate::index::MAX_INDEX)
    }
}

/// A state file's text (`None` when there is none).
fn read_text(dir: &ruya_fs::Dir, name: &str, limit: u64) -> io::Result<Option<String>> {
    match dir.read(Path::new(name), limit) {
        Ok(bytes) => String::from_utf8(bytes)
            .map(Some)
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "not UTF-8")),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    }
}

/// `ENTRY_ID_BYTES` bytes of the system's random source, for `Job::random`.
pub fn random_id_bytes() -> io::Result<[u8; ENTRY_ID_BYTES]> {
    random_bytes()
}

/// [`free_bytes`] of one folder as a shared function (a fake in tests): ListLocations' `free`
/// (the collection, `dbus.rs`) and the art store's reserve check (the art folder, `art.rs`).
pub type FreeBytes = Box<dyn Fn() -> io::Result<u64> + Send + Sync>;

/// `N` bytes of the system's random source (`getrandom`): an entry id's ([`random_id_bytes`]) and
/// an art token's (`ruya_ids::art_token_from`, `covers.rs`).
pub fn random_bytes<const N: usize>() -> io::Result<[u8; N]> {
    let mut bytes = [0u8; N];
    getrandom::getrandom(&mut bytes).map_err(|e| io::Error::other(e.to_string()))?;
    Ok(bytes)
}

/// The bytes free for this user on the file system of `path` (`statvfs`: available blocks times
/// the fragment size), for `Job::free_bytes` with the collection folder. Off Linux there is no
/// statvfs: an error, which the mover answers with `no-space` (it never guesses room).
pub fn free_bytes(path: &Path) -> io::Result<u64> {
    #[cfg(target_os = "linux")]
    {
        let st = rustix::fs::statvfs(path)?;
        Ok(st.f_bavail.saturating_mul(st.f_frsize))
    }
    #[cfg(not(target_os = "linux"))]
    {
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            format!("{}: no statvfs off Linux", path.display()),
        ))
    }
}

/// The job's staging folder on Linux: each staged file opened by ruya-fs's confined walk
/// (`O_NOFOLLOW`, a regular file only, `O_NONBLOCK`) and `fstat` on that handle.
#[cfg(target_os = "linux")]
pub struct StageJob {
    dir: ruya_fs::Dir,
}

#[cfg(target_os = "linux")]
impl StageJob {
    /// `<stage>/<job>/`.
    pub fn open(stage: &Path, job: &str) -> io::Result<StageJob> {
        Ok(StageJob {
            dir: ruya_fs::Dir::open(stage)?.walk(Path::new(job))?,
        })
    }
}

#[cfg(target_os = "linux")]
impl Staging for StageJob {
    type File = std::fs::File;

    fn open(&mut self, staged: u32) -> io::Result<(std::fs::File, StagedStat)> {
        use std::os::unix::fs::MetadataExt as _;
        let file = self.dir.open_file(Path::new(&staged.to_string()))?;
        // `File::metadata` is fstat of the handle, never a look at the path.
        let st = file.metadata()?;
        let stat = StagedStat {
            regular: st.file_type().is_file(),
            links: st.nlink(),
            uid: st.uid(),
            size: st.len(),
        };
        Ok((file, stat))
    }

    fn remove(&mut self, staged: u32) -> io::Result<()> {
        self.dir.remove(Path::new(&staged.to_string()), 0)
    }
}

/// The mover's fakes around a real collection and state folder (`World`), shared with the tests of
/// Delete and FixMatch (`manage.rs`).
#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::collection::Collection;
    use crate::index::{MAX_INDEX, MAX_MEMBERS};
    use std::collections::BTreeMap;
    use std::path::PathBuf;

    /// ruya-romimport's uid in these tests.
    const HELPER: u32 = 977;
    /// The clock of the jobs in these tests: every entry they add has it as `added`.
    const ADDED: u64 = 1_764_460_800;

    pub(crate) fn systems() -> Systems {
        // The image's disc images (ADR-048 A16 point 3): a loose `.bin` is a game that needs a
        // system.
        Systems::parse(
            "disc_images = [\"bin\", \"iso\", \"img\", \"chd\"]\n\
             [[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\nextensions = [\"nes\"]\n\
             [[system]]\nid = \"psx\"\nname = \"P\"\nlibretro = \"L\"\n",
        )
        .unwrap()
    }

    fn sha1_of(bytes: &[u8]) -> String {
        let mut sink = Vec::new();
        copy_hashing(&mut &bytes[..], &mut sink, bytes.len() as u64)
            .unwrap()
            .1
    }

    /// The staged files of one job, in memory: number -> bytes and what fstat says.
    #[derive(Default)]
    pub(crate) struct FakeStage {
        files: BTreeMap<u32, (Vec<u8>, StagedStat)>,
        removed: Vec<u32>,
        next: u32,
    }

    impl FakeStage {
        /// Stage `bytes` as the helper does; the member it describes.
        pub(crate) fn put(&mut self, name: &str, bytes: &[u8]) -> StagedMember {
            self.next += 1;
            let stat = StagedStat {
                regular: true,
                links: 1,
                uid: HELPER,
                size: bytes.len() as u64,
            };
            self.files.insert(self.next, (bytes.to_vec(), stat));
            StagedMember {
                staged: self.next,
                name: name.to_owned(),
                size: bytes.len() as u64,
                sha1: sha1_of(bytes),
            }
        }

        /// A staged entry of one disc (a test of an m3u sets its own count).
        pub(crate) fn entry(&mut self, primary: usize, members: &[(&str, &[u8])]) -> StagedEntry {
            StagedEntry {
                primary,
                discs: 1,
                members: members.iter().map(|(n, b)| self.put(n, b)).collect(),
            }
        }
    }

    impl Staging for FakeStage {
        type File = io::Cursor<Vec<u8>>;
        fn open(&mut self, staged: u32) -> io::Result<(io::Cursor<Vec<u8>>, StagedStat)> {
            let (bytes, stat) = self
                .files
                .get(&staged)
                .cloned()
                .ok_or_else(|| io::Error::from(io::ErrorKind::NotFound))?;
            Ok((io::Cursor::new(bytes), stat))
        }
        fn remove(&mut self, staged: u32) -> io::Result<()> {
            self.files.remove(&staged);
            self.removed.push(staged);
            Ok(())
        }
    }

    /// What can go wrong around the real collection folder: a create that fails, or a panic (the
    /// process dies) at the n-th member create, a cleanup that cannot remove; a panic at the n-th
    /// set removal (a Delete), before or after a set's move (a FixMatch), a move that fails (once).
    pub(crate) struct Faulty {
        inner: CollectionDir,
        creates: usize,
        pub(crate) fail_at: Option<usize>,
        pub(crate) die_at: Option<usize>,
        pub(crate) cleanup_fails: bool,
        removes: usize,
        pub(crate) die_at_remove: Option<usize>,
        pub(crate) die_before_move: bool,
        pub(crate) die_after_move: bool,
        pub(crate) move_fails: bool,
        moves: usize,
        fail_move_at: Option<usize>,
    }

    impl Faulty {
        fn new(root: &Path) -> Faulty {
            Faulty {
                inner: CollectionDir::open(root).unwrap(),
                creates: 0,
                fail_at: None,
                die_at: None,
                cleanup_fails: false,
                removes: 0,
                die_at_remove: None,
                die_before_move: false,
                die_after_move: false,
                move_fails: false,
                moves: 0,
                fail_move_at: None,
            }
        }

        /// The n-th move from now fails (1: the next), and only that one.
        pub(crate) fn fail_next_move(&mut self, n: usize) {
            self.fail_move_at = Some(self.moves + n);
        }

        /// The process dies at the n-th set removal from now (1: the next).
        pub(crate) fn die_at_next_remove(&mut self, n: usize) {
            self.die_at_remove = Some(self.removes + n);
        }
    }

    impl CollectionFs for Faulty {
        type Set = OpenSet;
        type File = std::fs::File;
        fn start_set(&mut self, dir: &str, id: &str) -> io::Result<OpenSet> {
            self.inner.start_set(dir, id)
        }
        fn create(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
            self.creates += 1;
            if self.die_at == Some(self.creates) {
                panic!("the process dies at member {}", self.creates);
            }
            if self.fail_at == Some(self.creates) {
                return Err(io::Error::other("disk error"));
            }
            self.inner.create(set, name)
        }
        fn finish(&mut self, file: std::fs::File) -> io::Result<()> {
            self.inner.finish(file)
        }
        fn commit_set(&mut self, set: OpenSet, dir: &str, id: &str) -> io::Result<()> {
            self.inner.commit_set(set, dir, id)
        }
        fn remove_set(&mut self, dir: &str, name: &str) -> io::Result<()> {
            self.removes += 1;
            if self.die_at_remove == Some(self.removes) {
                panic!("the process dies at set removal {}", self.removes);
            }
            if self.cleanup_fails {
                return Err(io::Error::other("cannot remove"));
            }
            self.inner.remove_set(dir, name)
        }
        fn move_set(&mut self, from: &str, to: &str, id: &str) -> io::Result<()> {
            if self.die_before_move {
                panic!("the process dies before the move");
            }
            self.moves += 1;
            if self.move_fails || self.fail_move_at == Some(self.moves) {
                // Once: the take-back after it renames.
                self.move_fails = false;
                return Err(io::Error::other("cannot rename"));
            }
            self.inner.move_set(from, to, id)?;
            if self.die_after_move {
                panic!("the process dies after the move");
            }
            Ok(())
        }
    }

    /// The state folder, with an index write that fails or kills the process, and a pending write
    /// that kills it.
    pub(crate) struct Store {
        inner: StateDir,
        pub(crate) index_fails: bool,
        pub(crate) index_dies: bool,
        /// The index is written, then its flush reports an error.
        pub(crate) index_flush_fails: bool,
        /// Reading the index back fails too.
        pub(crate) index_unreadable: bool,
        pending_writes: usize,
        /// The process dies at the n-th write of pending.json (before it is written).
        pub(crate) pending_dies_at: Option<usize>,
    }

    impl Store {
        /// The process dies at the n-th write of pending.json from now (1: the next).
        pub(crate) fn die_at_next_pending_write(&mut self, n: usize) {
            self.pending_dies_at = Some(self.pending_writes + n);
        }
    }

    impl StateStore for Store {
        fn write_index(&mut self, text: &str) -> io::Result<()> {
            if self.index_dies {
                panic!("the process dies before the index is written");
            }
            if self.index_fails {
                return Err(io::Error::other("read-only"));
            }
            self.inner.write_index(text)?;
            if self.index_flush_fails {
                return Err(io::Error::other("fsync of the folder failed"));
            }
            Ok(())
        }
        fn read_index(&self) -> io::Result<Option<String>> {
            if self.index_unreadable {
                return Err(io::Error::other("I/O error"));
            }
            self.inner.read_index()
        }
        fn write_pending(&mut self, text: &str) -> io::Result<()> {
            self.pending_writes += 1;
            if self.pending_dies_at == Some(self.pending_writes) {
                panic!("the process dies at pending write {}", self.pending_writes);
            }
            self.inner.write_pending(text)
        }
        fn read_pending(&self) -> io::Result<Option<String>> {
            self.inner.read_pending()
        }
    }

    /// A collection folder, a state folder and the service's collection over them.
    pub(crate) struct World {
        pub(crate) coll: tempfile::TempDir,
        pub(crate) state: tempfile::TempDir,
        pub(crate) collection: std::sync::Arc<Shared>,
        pub(crate) stage: FakeStage,
        pub(crate) fs: Faulty,
        pub(crate) store: Store,
        free: u64,
        draws: Vec<[u8; ENTRY_ID_BYTES]>,
        index_cap: u64,
        /// The import's groups (`Wanted::Every` unless a test chooses).
        pub(crate) wanted: Wanted,
        /// The box art folder and its store (Delete's and FixMatch's removals, `manage.rs`).
        pub(crate) art_dir: tempfile::TempDir,
        pub(crate) art: std::sync::Arc<crate::art::ArtStore>,
    }

    impl World {
        pub(crate) fn new() -> World {
            World::with_systems(systems())
        }

        /// A world whose collection has `systems` (`reread` reads with this module's).
        pub(crate) fn with_systems(systems: Systems) -> World {
            let coll = tempfile::tempdir().unwrap();
            let state = tempfile::tempdir().unwrap();
            let fs = Faulty::new(coll.path());
            let art_dir = tempfile::tempdir().unwrap();
            let art = std::sync::Arc::new(crate::art::tests::store_in(art_dir.path()));
            let store = Store {
                inner: StateDir::open(state.path()).unwrap(),
                index_fails: false,
                index_dies: false,
                index_flush_fails: false,
                index_unreadable: false,
                pending_writes: 0,
                pending_dies_at: None,
            };
            World {
                collection: std::sync::Arc::new(Shared::new(Collection::new(
                    systems,
                    Ok(Index::default()),
                ))),
                coll,
                state,
                stage: FakeStage::default(),
                fs,
                store,
                free: u64::MAX,
                draws: Vec::new(),
                index_cap: MAX_INDEX,
                wanted: Wanted::Every,
                art_dir,
                art,
            }
        }

        pub(crate) fn run(&mut self, entries: &[StagedEntry]) -> Result<Moved, Status> {
            let free = self.free;
            let mut draws = std::mem::take(&mut self.draws).into_iter();
            let mut n = 0u8;
            let mut random = move || -> io::Result<[u8; ENTRY_ID_BYTES]> {
                n = n.wrapping_add(1);
                Ok(draws.next().unwrap_or([n; ENTRY_ID_BYTES]))
            };
            let mut job = Job {
                fs: &mut self.fs,
                staging: &mut self.stage,
                store: &mut self.store,
                helper_uid: HELPER,
                free_bytes: &move || Ok(free),
                random: &mut random,
                index_cap: self.index_cap,
                added: ADDED,
                wanted: &self.wanted,
            };
            import(&self.collection, &mut job, entries)
        }

        pub(crate) fn path(&self, rel: &str) -> PathBuf {
            self.coll.path().join(rel)
        }

        /// Every path below the collection folder, `/`-separated, sorted.
        pub(crate) fn tree(&self) -> Vec<String> {
            fn walk(base: &Path, at: &Path, out: &mut Vec<String>) {
                for e in std::fs::read_dir(at).unwrap() {
                    let p = e.unwrap().path();
                    let rel = p
                        .strip_prefix(base)
                        .unwrap()
                        .to_string_lossy()
                        .replace('\\', "/");
                    out.push(rel);
                    if p.is_dir() {
                        walk(base, &p, out);
                    }
                }
            }
            let mut out = Vec::new();
            walk(self.coll.path(), self.coll.path(), &mut out);
            out.sort();
            out
        }

        /// The index file as a restarted service reads it.
        pub(crate) fn reread(&self) -> Index {
            Index::read(self.state.path(), &systems()).unwrap().0
        }

        pub(crate) fn pending(&self) -> Vec<PendingSet> {
            self.store
                .read_pending()
                .unwrap()
                .map(|t| parse_pending(&t).unwrap())
                .unwrap_or_default()
        }

        /// A restart: the index read again, then the sweep.
        pub(crate) fn restart(&mut self) -> Swept {
            let (index, left_out) = Index::read(self.state.path(), &systems()).unwrap();
            assert!(left_out.is_empty(), "{left_out:?}");
            let mut fs = CollectionDir::open(self.coll.path()).unwrap();
            let swept = sweep(&mut fs, &mut self.store, Some(&index));
            // A new process: a lock the crash poisoned is a new one, and so are the fakes.
            self.collection =
                std::sync::Arc::new(Shared::new(Collection::new(systems(), Ok(index))));
            self.fs = Faulty::new(self.coll.path());
            self.store.pending_dies_at = None;
            self.store.index_dies = false;
            swept
        }
    }

    fn id(n: u8) -> String {
        ruya_ids::entry_id_from([n; ENTRY_ID_BYTES])
    }

    pub(crate) fn ok(moved: &Moved) -> Vec<String> {
        moved
            .outcomes
            .iter()
            .map(|o| {
                o.clone()
                    .unwrap_or_else(|p| panic!("refused: {}", p.code()))
            })
            .collect()
    }

    fn problems(moved: &Moved) -> Vec<&'static str> {
        moved
            .outcomes
            .iter()
            .map(|o| o.as_ref().err().map_or("ok", |p| p.code()))
            .collect()
    }

    /// The owner's criterion (2026-11-29) and the ticket's: an m3u of two discs (each a cue and
    /// its bin) and a cue of three members are ONE entry each, one id each in `added`, with every
    /// member in its folder, 0644 in 0700 folders; a single file goes under its extension's system.
    #[test]
    fn a_two_disc_m3u_a_three_member_cue_and_a_file_are_one_entry_each() {
        let mut w = World::new();
        let mut m3u = w.stage.entry(
            2,
            &[
                ("Game.m3u", b"Game (Disc 1).cue\nGame (Disc 2).cue\n"),
                ("Game (Disc 1).cue", b"FILE \"Game (Disc 1).bin\" BINARY"),
                ("Game (Disc 1).bin", b"disc one"),
                ("Game (Disc 2).cue", b"FILE \"Game (Disc 2).bin\" BINARY"),
                ("Game (Disc 2).bin", b"disc two"),
            ],
        );
        m3u.discs = 2;
        let cue = w.stage.entry(
            1,
            &[
                ("Other.cue", b"FILE \"Other (Track 1).bin\" BINARY..."),
                ("Other (Track 1).bin", b"data track"),
                ("Other (Track 2).bin", b"audio track"),
            ],
        );
        let file = w.stage.entry(0, &[("Plain (USA).nes", b"NES\x1a rom")]);
        let m3u_copy = m3u.clone();
        let moved = w.run(&[m3u, cue, file]).unwrap();
        let ids = ok(&moved);
        assert_eq!(moved.added, ids, "each entry's id once, in order");
        assert_eq!(ids.len(), 3);
        let index = w.reread();
        assert_eq!(index.len(), 3);
        let set = index.get(&ids[0]).unwrap();
        assert_eq!((set.system.as_str(), set.title.as_str()), ("", "Game"));
        assert_eq!(set.members.len(), 5);
        assert_eq!(set.primary().name, "Game (Disc 1).bin");
        assert_eq!(set.primary().sha1, sha1_of(b"disc one"));
        assert_eq!(set.discs(), 2, "the helper's disc count is kept");
        let staged_bytes = |e: &StagedEntry| e.members.iter().map(|m| m.size).sum::<u64>();
        assert_eq!(set.bytes(), staged_bytes(&m3u_copy));
        let cue = index.get(&ids[1]).unwrap();
        assert_eq!((cue.system.as_str(), cue.title.as_str()), ("", "Other"));
        assert_eq!(cue.members.len(), 3);
        let one = index.get(&ids[2]).unwrap();
        assert_eq!(
            (one.system.as_str(), one.title.as_str()),
            ("nes", "Plain (USA)")
        );
        // Every entry the job added has the job's time as `added`, read back from the file.
        assert!([set, cue, one].iter().all(|e| e.added == ADDED));
        // On disk: the sets under needs-system/, the file under nes/, nothing hidden left.
        let mut want = vec![
            "needs-system".to_owned(),
            "nes".to_owned(),
            format!("nes/{}", ids[2]),
            format!("nes/{}/Plain (USA).nes", ids[2]),
        ];
        for (n, names) in [
            (
                0,
                &[
                    "Game (Disc 1).bin",
                    "Game (Disc 1).cue",
                    "Game (Disc 2).bin",
                    "Game (Disc 2).cue",
                    "Game.m3u",
                ][..],
            ),
            (
                1,
                &["Other (Track 1).bin", "Other (Track 2).bin", "Other.cue"][..],
            ),
        ] {
            want.push(format!("needs-system/{}", ids[n]));
            for name in names {
                want.push(format!("needs-system/{}/{name}", ids[n]));
            }
        }
        want.sort();
        assert_eq!(w.tree(), want);
        assert_eq!(
            std::fs::read(w.path(&format!("needs-system/{}/Game (Disc 2).bin", ids[0]))).unwrap(),
            b"disc two"
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = |p: PathBuf| std::fs::metadata(p).unwrap().permissions().mode() & 0o7777;
            assert_eq!(mode(w.path("nes")), 0o700);
            assert_eq!(mode(w.path(&format!("nes/{}", ids[2]))), 0o700);
            assert_eq!(
                mode(w.path(&format!("nes/{}/Plain (USA).nes", ids[2]))),
                0o644
            );
        }
        // Every staged file was removed after its copy; the job's plan is emptied.
        assert!(w.stage.files.is_empty());
        assert_eq!(w.stage.removed.len(), 9);
        assert!(w.pending().is_empty());
        // The index in memory is the one on disk, and only the file is served.
        let c = w.collection.read().unwrap();
        assert_eq!(c.index().unwrap(), &index);
        assert_eq!(
            c.count(&crate::index::Filter::default()),
            Ok((1, b"NES\x1a rom".len() as u64))
        );
    }

    /// The owner's crash test (2026-11-29): a failure at member 2 of 3 leaves no entry and no
    /// folder, hidden or not, and the index is not written.
    #[test]
    fn a_failure_at_member_two_of_three_leaves_no_entry_and_no_folder() {
        let mut w = World::new();
        w.fs.fail_at = Some(2);
        let set = w.stage.entry(
            1,
            &[
                ("A.cue", b"cue"),
                ("A (Track 1).bin", b"one"),
                ("A (Track 2).bin", b"two"),
            ],
        );
        let moved = w.run(&[set]).unwrap();
        assert_eq!(problems(&moved), ["copy-failed"]);
        assert!(moved.added.is_empty());
        assert_eq!(w.tree(), ["needs-system"]);
        assert!(
            !w.state.path().join(INDEX_FILE).exists(),
            "no index written"
        );
        assert!(w.pending().is_empty());
        assert!(w.collection.read().unwrap().index().unwrap().is_empty());
    }

    /// The same failure as a crash: the process dies at member 2 of 3 and nothing cleans up.
    /// The next start's sweep removes the hidden half set; no entry is there.
    #[test]
    fn a_crash_at_member_two_of_three_is_swept_at_the_next_start() {
        let mut w = World::new();
        w.fs.die_at = Some(2);
        let set = w.stage.entry(
            1,
            &[
                ("A.cue", b"cue"),
                ("A (Track 1).bin", b"one"),
                ("A (Track 2).bin", b"two"),
            ],
        );
        let crashed = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| w.run(&[set])));
        assert!(crashed.is_err());
        let hidden = format!("needs-system/.{}", id(1));
        assert!(
            w.tree().contains(&hidden),
            "the half set is there: {:?}",
            w.tree()
        );
        assert_eq!(w.pending().len(), 1);
        let swept = w.restart();
        assert_eq!((swept.named, swept.unlisted, swept.kept), (1, 1, false));
        assert_eq!(w.tree(), ["needs-system"]);
        assert!(w.reread().is_empty());
        assert!(w.pending().is_empty());
    }

    /// A crash after the set was renamed into place but before the index was written: the next
    /// start removes the folder the index does not name.
    #[test]
    fn a_crash_before_the_index_is_written_is_swept_at_the_next_start() {
        let mut w = World::new();
        let kept = w.stage.entry(0, &[("Kept.nes", b"kept")]);
        let first = w.run(&[kept]).unwrap();
        w.store.index_dies = true;
        let set = w.stage.entry(0, &[("Lost.nes", b"lost")]);
        let crashed = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| w.run(&[set])));
        assert!(crashed.is_err());
        // Each run's id source starts again at id(1), which the kept entry has: drawn again.
        let lost = format!("nes/{}", id(2));
        assert!(w.tree().contains(&lost), "{:?}", w.tree());
        w.store.index_dies = false;
        let swept = w.restart();
        assert_eq!((swept.named, swept.unlisted), (1, 1));
        let left: Vec<String> = w.tree();
        assert!(!left.contains(&lost), "{left:?}");
        assert!(
            left.contains(&format!("nes/{}", first.added[0])),
            "the listed entry stays"
        );
        assert_eq!(w.reread().len(), 1);
        // A crash after the index was written but before pending.json was emptied: the set is
        // listed, so the sweep leaves it.
        let listed = PendingSet {
            dir: "nes".into(),
            id: first.added[0].clone(),
            from: None,
        };
        w.store
            .write_pending(&pending_text(std::slice::from_ref(&listed)))
            .unwrap();
        let swept = w.restart();
        assert_eq!((swept.named, swept.unlisted), (1, 0));
        assert!(w
            .tree()
            .contains(&format!("nes/{}/Kept.nes", first.added[0])));
        assert!(w.pending().is_empty());
    }

    /// A11's guard (lead-58): the sweep never runs on an index that did not read cleanly. Only
    /// the hidden folders go (never in any index), the set folders stay, pending.json is kept.
    #[test]
    fn the_sweep_removes_no_set_folder_when_the_index_did_not_read_cleanly() {
        let mut w = World::new();
        w.store.index_dies = true;
        let set = w.stage.entry(0, &[("A.nes", b"a")]);
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| w.run(&[set])));
        std::fs::create_dir(w.path(&format!("nes/.{}", id(1)))).unwrap();
        let mut fs = CollectionDir::open(w.coll.path()).unwrap();
        let swept = sweep(&mut fs, &mut w.store, None);
        assert_eq!((swept.named, swept.unlisted, swept.kept), (1, 0, true));
        assert_eq!(
            w.tree(),
            [
                "nes".to_owned(),
                format!("nes/{}", id(1)),
                format!("nes/{}/A.nes", id(1))
            ]
        );
        assert_eq!(w.pending().len(), 1, "kept for a start with a clean index");
        // A pending file that does not read removes nothing at all.
        w.store
            .write_pending("{\"version\": 1, \"sets\": [{\"dir\": \"..\", \"id\": \"x\"}]}")
            .unwrap();
        let swept = sweep(&mut fs, &mut w.store, Some(&Index::default()));
        assert_eq!((swept.named, swept.unlisted, swept.kept), (0, 0, true));
        assert_eq!(w.tree().len(), 3);
        // No pending file: nothing to do.
        let empty = tempfile::tempdir().unwrap();
        let mut none = StateDir::open(empty.path()).unwrap();
        assert_eq!(
            sweep(&mut fs, &mut none, Some(&Index::default())),
            Swept::default()
        );
    }

    /// A11 point 4: each staged file is checked on its handle; one that is not what the helper
    /// said refuses its whole entry, and nothing of it is in the collection.
    #[test]
    fn a_staged_file_that_is_not_the_helpers_is_refused() {
        type Spoil = fn(&mut StagedStat);
        let cases: [(&str, Spoil); 4] = [
            ("staged-links", |s| s.links = 2),
            ("staged-owner", |s| s.uid = 1000),
            ("staged-size", |s| s.size += 1),
            ("staged-not-file", |s| s.regular = false),
        ];
        for (code, spoil) in cases {
            let mut w = World::new();
            let set = w.stage.entry(1, &[("A.cue", b"cue"), ("A.bin", b"bin")]);
            spoil(&mut w.stage.files.get_mut(&2).unwrap().1);
            let moved = w.run(&[set]).unwrap();
            assert_eq!(problems(&moved), [code]);
            assert_eq!(w.tree(), ["needs-system"], "{code}");
            assert!(w.reread().is_empty(), "{code}");
        }
        // A staged file that is gone (a link the confined open refused, a missing file).
        let mut w = World::new();
        let set = w.stage.entry(0, &[("A.nes", b"a")]);
        w.stage.files.clear();
        assert_eq!(problems(&w.run(&[set]).unwrap()), ["staged-unreadable"]);
        // Bytes that are not what the helper staged: the size it said, then fewer.
        let mut w = World::new();
        let set = w.stage.entry(0, &[("A.nes", b"abc")]);
        w.stage.files.get_mut(&1).unwrap().0 = b"ab".to_vec();
        assert_eq!(problems(&w.run(&[set]).unwrap()), ["staged-size"]);
    }

    /// Criterion 4: gamedata hashes again while it copies; a helper hash that disagrees is refused.
    #[test]
    fn a_helper_hash_that_disagrees_is_refused() {
        let mut w = World::new();
        let mut set = w.stage.entry(0, &[("A.nes", b"a")]);
        set.members[0].sha1 = sha1_of(b"b");
        let moved = w.run(&[set]).unwrap();
        assert_eq!(problems(&moved), ["hash-mismatch"]);
        assert_eq!(w.tree(), ["nes"]);
        // The same bytes with the right hash go in.
        let good = w.stage.entry(0, &[("A.nes", b"a")]);
        assert_eq!(problems(&w.run(&[good]).unwrap()), ["ok"]);
    }

    /// Duplicates (lead-58): by gamedata's own hashes, a set by its whole member list in the same
    /// system; a re-import is a duplicate; a loose file that is a known set's member is too.
    #[test]
    fn a_reimport_is_a_duplicate() {
        let mut w = World::new();
        let members: [(&str, &[u8]); 2] = [("A.cue", b"cue"), ("A.bin", b"bin")];
        let set = w.stage.entry(1, &members);
        let again_in_job = w.stage.entry(1, &members);
        let moved = w.run(&[set, again_in_job]).unwrap();
        assert_eq!(problems(&moved), ["ok", "duplicate"]);
        assert_eq!(moved.added.len(), 1);
        let again = w.stage.entry(1, &members);
        let member_alone = w.stage.entry(0, &[("A.bin", b"bin")]);
        // The same primary with another descriptor is another set: not a duplicate.
        let other = w
            .stage
            .entry(1, &[("B.cue", b"other cue"), ("A.bin", b"bin")]);
        assert_eq!(
            problems(&w.run(&[again, member_alone, other]).unwrap()),
            ["duplicate", "duplicate", "ok"]
        );
        // A single file: the same bytes under the same system are one entry.
        let nes = w.stage.entry(0, &[("Game.nes", b"rom")]);
        let renamed = w.stage.entry(0, &[("Other name.nes", b"rom")]);
        assert_eq!(
            problems(&w.run(&[nes, renamed]).unwrap()),
            ["ok", "duplicate"]
        );
        assert_eq!(w.reread().len(), 3);
    }

    /// RUY-1911 (A18 point 7): the same disc imported once as `""` (needs a system) and once under
    /// a system is one disc, whichever came first: a known `""` entry is a twin of a new entry of
    /// any system. A different disc under another system still imports.
    #[test]
    fn a_known_needs_system_entry_is_a_twin_of_a_new_entry_of_any_system() {
        let mut w = World::new();
        let loose = w.stage.entry(0, &[("Game.bin", b"rom")]);
        assert_eq!(problems(&w.run(&[loose]).unwrap()), ["ok"]);
        assert_eq!(w.reread().all()[0].system, "");
        let signed = w.stage.entry(0, &[("Game.nes", b"rom")]);
        let other = w.stage.entry(0, &[("Other.nes", b"other")]);
        assert_eq!(
            problems(&w.run(&[signed, other]).unwrap()),
            ["duplicate", "ok"]
        );
        // The same inside one job.
        let first = w.stage.entry(0, &[("Two.bin", b"two")]);
        let second = w.stage.entry(0, &[("Two.nes", b"two")]);
        assert_eq!(
            problems(&w.run(&[first, second]).unwrap()),
            ["ok", "duplicate"]
        );
        assert_eq!(w.reread().len(), 3);
    }

    /// RUY-1530 (A11 point 7): the order is part of the entry's form, refused before the duplicate
    /// check: the members of a known set with its descriptor as the primary are `bad-entry`, not a
    /// duplicate (the index's `Entry::new` would refuse it too, later).
    #[test]
    fn a_wrong_member_order_is_bad_entry_even_for_a_known_set() {
        let mut w = World::new();
        let members: [(&str, &[u8]); 2] = [("A.cue", b"cue"), ("A.bin", b"bin")];
        let set = w.stage.entry(1, &members);
        assert_eq!(problems(&w.run(&[set]).unwrap()), ["ok"]);
        let again = w.stage.entry(1, &members);
        assert_eq!(problems(&w.run(&[again]).unwrap()), ["duplicate"]);
        let descriptor_primary = w.stage.entry(0, &members);
        assert_eq!(
            problems(&w.run(&[descriptor_primary]).unwrap()),
            ["bad-entry"]
        );
        let mut bin_first = w.stage.entry(1, &members);
        bin_first.members.swap(0, 1);
        assert_eq!(problems(&w.run(&[bin_first]).unwrap()), ["bad-entry"]);
    }

    /// A11 point 5: /var keeps 2 GiB free; a set is copied only when its bytes fit above it.
    #[test]
    fn the_reserve_on_var_is_kept() {
        let mut w = World::new();
        let set = w.stage.entry(1, &[("A.cue", b"cue"), ("A.bin", b"bin!")]);
        w.free = ROM_RESERVE_BYTES + 7 - 1;
        let set = [set];
        assert_eq!(problems(&w.run(&set).unwrap()), ["no-space"]);
        assert_eq!(w.tree(), Vec::<String>::new());
        w.free = ROM_RESERVE_BYTES + 7;
        assert_eq!(problems(&w.run(&set).unwrap()), ["ok"]);
    }

    /// The free space comes from statvfs on Linux; off Linux there is none, and no guess.
    #[test]
    fn free_bytes_reads_the_file_system_or_refuses() {
        let dir = tempfile::tempdir().unwrap();
        let free = free_bytes(dir.path());
        if cfg!(target_os = "linux") {
            assert!(free.unwrap() > 0);
        } else {
            assert_eq!(free.unwrap_err().kind(), io::ErrorKind::Unsupported);
        }
    }

    /// The index stops before it would pass its cap, with a named problem; smaller entries after
    /// it still fit.
    #[test]
    fn an_index_that_would_pass_its_cap_is_index_full() {
        let mut w = World::new();
        let base = Index::default().to_json().len() as u64;
        let first = w.stage.entry(0, &[("A.nes", b"a")]);
        let big = w
            .stage
            .entry(0, &[(&format!("{}.nes", "b".repeat(200)), b"b")]);
        let small = w.stage.entry(0, &[("C.nes", b"c")]);
        // Room for two small entries (about 180 bytes each), not for the long name.
        w.index_cap = base + 400;
        let moved = w.run(&[first, big, small]).unwrap();
        assert_eq!(problems(&moved), ["ok", "index-full", "ok"]);
        assert!(w.state.path().join(INDEX_FILE).metadata().unwrap().len() <= base + 400);
    }

    /// A corrupt index is never overwritten: the import is refused before anything is written.
    #[test]
    fn a_corrupt_index_refuses_the_import_and_is_never_overwritten() {
        let mut w = World::new();
        w.collection = std::sync::Arc::new(Shared::new(Collection::new(
            systems(),
            Err("garbled".into()),
        )));
        let set = w.stage.entry(0, &[("A.nes", b"a")]);
        assert_eq!(w.run(&[set]), Err(Status::Failed));
        assert_eq!(w.tree(), Vec::<String>::new());
        assert!(std::fs::read_dir(w.state.path()).unwrap().next().is_none());
        assert_eq!(w.stage.files.len(), 1, "the staged file is not touched");
    }

    /// Criterion 3: ids come from the random source through `ruya_ids::entry_id_from`; a drawn id
    /// an entry has is drawn again; nothing is written when no id can be drawn.
    #[test]
    fn entry_ids_come_from_the_random_source() {
        let mut w = World::new();
        w.draws = vec![[0xab; ENTRY_ID_BYTES]];
        let a = w.stage.entry(0, &[("A.nes", b"a")]);
        assert_eq!(
            ok(&w.run(&[a]).unwrap()),
            [ruya_ids::entry_id_from([0xab; ENTRY_ID_BYTES])]
        );
        w.draws = vec![[0xab; ENTRY_ID_BYTES], [0xcd; ENTRY_ID_BYTES]];
        let b = w.stage.entry(0, &[("B.nes", b"b")]);
        assert_eq!(
            ok(&w.run(&[b]).unwrap()),
            [ruya_ids::entry_id_from([0xcd; ENTRY_ID_BYTES])]
        );
        w.draws = vec![[0xab; ENTRY_ID_BYTES]; ID_DRAWS];
        let c = w.stage.entry(0, &[("C.nes", b"c")]);
        assert_eq!(w.run(&[c]), Err(Status::Failed));
        assert!(w.pending().is_empty());
        assert_eq!(w.reread().len(), 2);
    }

    /// Hostile entries are refused before anything is planned or written: a name that is not a
    /// plain file name or not plain text, a name twice, a staged file twice, a primary that is no
    /// member, too many members, a sha1 that is not one.
    #[test]
    fn an_entry_not_of_its_form_is_refused() {
        let mut w = World::new();
        let good = w.stage.entry(1, &[("A.cue", b"cue"), ("A.bin", b"bin")]);
        let spoil = |f: fn(&mut StagedEntry)| {
            let mut e = good.clone();
            f(&mut e);
            e
        };
        let cases = [
            (
                "bad-entry",
                spoil(|e| e.members[1].name = "a\u{202e}nib.exe".into()),
            ),
            ("bad-entry", spoil(|e| e.members[1].name = ".hidden".into())),
            (
                "bad-entry",
                spoil(|e| e.members[1].name = "../A.bin".into()),
            ),
            ("bad-entry", spoil(|e| e.members[1].name = "a\u{7}b".into())),
            (
                "member-name-twice",
                spoil(|e| e.members[1].name = "A.cue".into()),
            ),
            (
                "bad-entry",
                spoil(|e| e.members[1].staged = e.members[0].staged),
            ),
            ("bad-entry", spoil(|e| e.primary = 2)),
            // ADR-048 A11 point 7 (RUY-1530): a set's descriptor first and its primary a file the
            // descriptor names (`ruya_ids::check_member_order`).
            ("bad-entry", spoil(|e| e.primary = 0)),
            ("bad-entry", spoil(|e| e.members.swap(0, 1))),
            // RUY-1591: a disc count the members cannot hold (`ruya_ids::check_disc_count`).
            ("bad-entry", spoil(|e| e.discs = 0)),
            ("bad-entry", spoil(|e| e.discs = 2)),
            ("bad-entry", spoil(|e| e.members[0].name = "A.nes".into())),
            ("bad-entry", spoil(|e| e.members[0].sha1 = "A".repeat(40))),
            ("bad-entry", spoil(|e| e.members.clear())),
            (
                "bad-entry",
                spoil(|e| {
                    let m = e.members[1].clone();
                    e.members = (0..=MAX_MEMBERS as u32)
                        .map(|n| StagedMember {
                            staged: n,
                            name: format!("{n}.bin"),
                            ..m.clone()
                        })
                        .collect();
                }),
            ),
        ];
        for (code, e) in cases {
            let moved = w.run(std::slice::from_ref(&e)).unwrap();
            assert_eq!(problems(&moved), [code], "{e:?}");
        }
        assert_eq!(w.tree(), Vec::<String>::new());
        assert!(
            !w.state.path().join(PENDING_FILE).exists(),
            "nothing was planned"
        );
        // At the cap: 128 members (a descriptor and 127 files) are one entry.
        let at_cap: Vec<(String, Vec<u8>)> = (0..MAX_MEMBERS)
            .map(|n| match n {
                0 => ("000.cue".to_owned(), vec![0]),
                n => (format!("{n:03}.bin"), vec![n as u8]),
            })
            .collect();
        let refs: Vec<(&str, &[u8])> = at_cap.iter().map(|(n, b)| (n.as_str(), &b[..])).collect();
        let full = w.stage.entry(1, &refs);
        assert_eq!(problems(&w.run(&[full]).unwrap()), ["ok"]);
    }

    /// ADR-048 A16 point 3: a loose file `Systems::group` says is no game (an extension no system
    /// lists, none at all) is what the helper should have dropped: `not-a-game`, nothing copied.
    /// A set is a game whatever its primary is called, and a loose file of a system is one.
    #[test]
    fn a_loose_file_that_is_no_game_is_refused() {
        let mut w = World::new();
        let readme = w.stage.entry(0, &[("README.txt", b"hello")]);
        let bare = w.stage.entry(0, &[("Game", b"bare")]);
        let moved = w.run(&[readme, bare]).unwrap();
        assert_eq!(problems(&moved), ["not-a-game", "not-a-game"]);
        assert_eq!(w.tree(), Vec::<String>::new());
        let set = w.stage.entry(1, &[("A.cue", b"cue"), ("A.txt", b"track")]);
        let nes = w.stage.entry(0, &[("A.nes", b"rom")]);
        assert_eq!(problems(&w.run(&[set, nes]).unwrap()), ["ok", "ok"]);
    }

    /// ADR-048 A16 point 6 (RUY-1745): an import of chosen groups copies only their entries; an
    /// entry of another group (one the helper should not have staged) is `not-chosen`, nothing of
    /// it copied, and `""` chooses the entries that need a system.
    #[test]
    fn an_entry_of_a_group_not_chosen_is_refused() {
        let mut w = World::new();
        w.wanted = Wanted::Only(vec!["nes".into()]);
        let nes = w.stage.entry(0, &[("A.nes", b"rom")]);
        let set = w.stage.entry(1, &[("B.cue", b"cue"), ("B.bin", b"track")]);
        let moved = w.run(&[nes, set]).unwrap();
        assert_eq!(problems(&moved), ["ok", "not-chosen"]);
        assert_eq!(w.reread().len(), 1);
        assert!(
            w.tree().iter().all(|p| !p.starts_with(NEEDS_SYSTEM_DIR)),
            "{:?}",
            w.tree()
        );
        w.wanted = Wanted::Only(vec![String::new()]);
        let set = w.stage.entry(1, &[("B.cue", b"cue"), ("B.bin", b"track")]);
        let other = w.stage.entry(0, &[("C.nes", b"other")]);
        assert_eq!(
            problems(&w.run(&[set, other]).unwrap()),
            ["ok", "not-chosen"]
        );
    }

    /// A title is the first member's stem, cut at a character boundary (never mid-character).
    #[test]
    fn a_title_is_cut_at_a_character_boundary() {
        assert_eq!(cut("abc", 2), "ab");
        assert_eq!(cut("a\u{e9}b", 2), "a", "\u{e9} is two bytes: not split");
        assert_eq!(cut("a\u{e9}b", 3), "a\u{e9}");
        assert_eq!(cut("abc", 10), "abc");
    }

    /// An index that cannot be written: the job's new set folders are removed again, their
    /// entries are index-failed, and the index in memory stays the old one.
    #[test]
    fn an_index_that_cannot_be_written_takes_the_jobs_sets_back() {
        let mut w = World::new();
        w.store.index_fails = true;
        let a = w.stage.entry(0, &[("A.nes", b"a")]);
        let moved = w.run(&[a]).unwrap();
        assert_eq!(problems(&moved), ["index-failed"]);
        assert!(moved.added.is_empty());
        assert_eq!(w.tree(), ["nes"]);
        assert!(w.collection.read().unwrap().index().unwrap().is_empty());
        assert!(w.pending().is_empty());
        // A cleanup that cannot remove keeps the plan for the next start, which removes it.
        let mut w = World::new();
        w.fs.fail_at = Some(1);
        w.fs.cleanup_fails = true;
        let b = w.stage.entry(0, &[("B.nes", b"b")]);
        assert_eq!(problems(&w.run(&[b]).unwrap()), ["copy-failed"]);
        assert_eq!(w.pending().len(), 1);
        assert_eq!(w.restart().named, 1);
        assert_eq!(w.tree(), ["nes"]);
    }

    /// The staging folder at start: every job folder a stopped service left is removed, and its
    /// name is returned for the job table.
    #[test]
    fn the_staging_folder_is_emptied_at_start() {
        let stage = tempfile::tempdir().unwrap();
        for job in ["job-1", "job-2"] {
            std::fs::create_dir(stage.path().join(job)).unwrap();
            std::fs::write(stage.path().join(job).join("1"), b"staged").unwrap();
        }
        let dir = ruya_fs::Dir::open(stage.path()).unwrap();
        let mut removed = sweep_staging(&dir);
        removed.sort();
        assert_eq!(removed, ["job-1", "job-2"]);
        assert!(std::fs::read_dir(stage.path()).unwrap().next().is_none());
    }

    /// Review r1, blocking 1: an entry the index leaves out (its system is not in systems.toml
    /// today) is written back exactly as it was, and its id is never drawn for a new entry.
    #[test]
    fn a_left_out_entry_survives_an_import_byte_for_byte() {
        let mut w = World::new();
        let kept = format!(
            r#"{{"id": "{}", "system": "snes", "title": "Kept", "added": 5, "discs": 1, "members": [{{"name": "k.sfc", "size": 3, "sha1": "{}"}}]}}"#,
            id(1),
            "a".repeat(40)
        );
        std::fs::write(
            w.state.path().join(INDEX_FILE),
            format!(r#"{{"version": 1, "entries": [{kept}]}}"#),
        )
        .unwrap();
        let (index, left_out) = Index::read(w.state.path(), &systems()).unwrap();
        assert_eq!(left_out.len(), 1, "{left_out:?}");
        w.collection = std::sync::Arc::new(Shared::new(Collection::new(systems(), Ok(index))));
        let a = w.stage.entry(0, &[("A.nes", b"a")]);
        let moved = w.run(&[a]).unwrap();
        // The id source's first draw is the kept entry's id: drawn again.
        assert_eq!(ok(&moved), [id(2)]);
        let text = std::fs::read_to_string(w.state.path().join(INDEX_FILE)).unwrap();
        assert!(text.contains(&kept), "the kept entry is gone: {text}");
        let (again, left_out) = Index::read(w.state.path(), &systems()).unwrap();
        assert_eq!((again.len(), left_out.len()), (1, 1));
        // With its system listed again, the record is back as it was.
        let with_snes = Systems::parse(
            "[[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\nextensions = [\"nes\"]\n\
             [[system]]\nid = \"snes\"\nname = \"S\"\nlibretro = \"L\"\n",
        )
        .unwrap();
        let (back, left_out) = Index::read(w.state.path(), &with_snes).unwrap();
        assert!(left_out.is_empty(), "{left_out:?}");
        assert_eq!(back.get(&id(1)).unwrap().title, "Kept");
    }

    /// Review r1, blocking 2: a set the sweep or an earlier job kept in pending.json for the next
    /// start stays named after the next import, and is still removed at that start.
    #[test]
    fn a_kept_pending_set_survives_the_next_import() {
        let mut w = World::new();
        let orphan = PendingSet {
            dir: "nes".into(),
            id: id(9),
            from: None,
        };
        std::fs::create_dir_all(w.path(&format!("nes/{}", id(9)))).unwrap();
        w.store
            .write_pending(&pending_text(std::slice::from_ref(&orphan)))
            .unwrap();
        let a = w.stage.entry(0, &[("A.nes", b"a")]);
        assert_eq!(problems(&w.run(&[a]).unwrap()), ["ok"]);
        assert_eq!(w.pending(), std::slice::from_ref(&orphan));
        let swept = w.restart();
        assert_eq!((swept.named, swept.unlisted), (1, 1));
        assert!(!w.tree().contains(&format!("nes/{}", id(9))));
        assert!(w.pending().is_empty());
        assert_eq!(w.reread().len(), 1);
        // A pending.json that does not read is never overwritten: the import is refused.
        w.store.write_pending("garbled").unwrap();
        let b = w.stage.entry(0, &[("B.nes", b"b")]);
        assert_eq!(w.run(&[b]), Err(Status::Failed));
        assert_eq!(w.store.read_pending().unwrap().as_deref(), Some("garbled"));
    }

    /// A staging folder that tells when its first file is opened and then waits to be let go.
    struct Gated {
        inner: FakeStage,
        started: Option<std::sync::mpsc::Sender<()>>,
        release: Option<std::sync::mpsc::Receiver<()>>,
    }

    impl Staging for Gated {
        type File = io::Cursor<Vec<u8>>;
        fn open(&mut self, staged: u32) -> io::Result<(io::Cursor<Vec<u8>>, StagedStat)> {
            if let Some(started) = self.started.take() {
                let _ = started.send(());
            }
            if let Some(release) = self.release.take() {
                let _ = release.recv_timeout(std::time::Duration::from_secs(10));
            }
            self.inner.open(staged)
        }
        fn remove(&mut self, staged: u32) -> io::Result<()> {
            self.inner.remove(staged)
        }
    }

    /// Review r1, blocking 2: two imports of the same set at once are one job after the other:
    /// one entry and one duplicate, never two entries.
    #[test]
    fn two_imports_of_one_set_at_once_give_one_entry() {
        use std::sync::{mpsc, Arc};
        let coll = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let shared = Arc::new(Shared::new(Collection::new(
            systems(),
            Ok(Index::default()),
        )));
        let (a_started, a_started_rx) = mpsc::channel();
        let (b_started, b_started_rx) = mpsc::channel();
        let (release_a, release_a_rx) = mpsc::channel();
        let spawn = |n: u8, started: mpsc::Sender<()>, release: Option<mpsc::Receiver<()>>| {
            let shared = Arc::clone(&shared);
            let (coll, state) = (coll.path().to_owned(), state.path().to_owned());
            std::thread::spawn(move || {
                let mut stage = Gated {
                    inner: FakeStage::default(),
                    started: Some(started),
                    release,
                };
                let set = stage
                    .inner
                    .entry(1, &[("A.cue", b"cue"), ("A.bin", b"bin")]);
                let mut fs = CollectionDir::open(&coll).unwrap();
                let mut store = StateDir::open(&state).unwrap();
                let mut random =
                    move || -> io::Result<[u8; ENTRY_ID_BYTES]> { Ok([n; ENTRY_ID_BYTES]) };
                let mut job = Job {
                    fs: &mut fs,
                    staging: &mut stage,
                    store: &mut store,
                    helper_uid: HELPER,
                    free_bytes: &|| Ok(u64::MAX),
                    random: &mut random,
                    index_cap: MAX_INDEX,
                    added: ADDED,
                    wanted: &Wanted::Every,
                };
                import(&shared, &mut job, &[set]).unwrap()
            })
        };
        let a = spawn(1, a_started, Some(release_a_rx));
        a_started_rx
            .recv_timeout(std::time::Duration::from_secs(10))
            .unwrap();
        // A is copying. B must not get as far as its own copy while A runs.
        let b = spawn(2, b_started, None);
        let b_ran_alongside = b_started_rx
            .recv_timeout(std::time::Duration::from_millis(500))
            .is_ok();
        release_a.send(()).unwrap();
        let (a, b) = (a.join().unwrap(), b.join().unwrap());
        assert!(
            !b_ran_alongside,
            "the second job copied while the first ran"
        );
        assert_eq!(problems(&a), ["ok"]);
        assert_eq!(problems(&b), ["duplicate"]);
        assert_eq!(Index::read(state.path(), &systems()).unwrap().0.len(), 1);
    }

    /// Review r1: an index write that reports an error after its rename is read back. The new
    /// index in place counts as written; no answer leaves the sets and the plan to the next start,
    /// which keeps every set the file names.
    #[test]
    fn an_index_write_that_errs_after_its_rename_is_read_back() {
        let mut w = World::new();
        w.store.index_flush_fails = true;
        let a = w.stage.entry(0, &[("A.nes", b"a")]);
        let moved = w.run(&[a]).unwrap();
        assert_eq!(problems(&moved), ["ok"]);
        assert_eq!(w.reread().len(), 1);
        assert!(w.pending().is_empty());
        w.store.index_unreadable = true;
        let b = w.stage.entry(0, &[("B.nes", b"b")]);
        let moved = w.run(&[b]).unwrap();
        assert_eq!(problems(&moved), ["index-failed"]);
        assert!(moved.added.is_empty());
        let b_dir = format!("nes/{}", id(2));
        assert!(
            w.tree().contains(&b_dir),
            "not removed while the file may name it"
        );
        assert_eq!(w.pending().len(), 1);
        w.store.index_flush_fails = false;
        w.store.index_unreadable = false;
        let swept = w.restart();
        assert_eq!(
            (swept.named, swept.unlisted),
            (1, 0),
            "the file names it: kept"
        );
        assert!(w.tree().contains(&b_dir));
        assert_eq!(w.reread().len(), 2);
    }
}
