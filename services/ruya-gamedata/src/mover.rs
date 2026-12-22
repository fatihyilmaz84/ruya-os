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
//!    (`bad-entry`, `member-name-twice`); its system is its group as [`decide`] reads it before
//!    anything is planned (`Systems::group_signed`, the one rule of ADR-048 A16 point 3 refined by
//!    A18 point 6: the system the primary member's extension names; for a disc image that needs a
//!    system, the one system whose signature the staged primary holds, read from that file opened
//!    with step 5's checks (`ruya_systems::OpenOnRead`: no other file is opened, and a failed check
//!    is that check's problem, a failed read `staged-unreadable`); `""`, an entry that needs a
//!    system (A11 point 6, `index.rs`), for a set, a disc image no signature or several signatures
//!    name (several: journalled `signature-conflict <ids>`, no problem) or an extension several
//!    systems list; an archive member whose name needs a signature (`Group::Unchecked`) and whose
//!    staged bytes hold none is dropped as not a game (ADR-048 A20 point 6: its staged copy
//!    removed, journalled `not-a-game`, [`Outcome::Dropped`], no problem); any other entry that is
//!    not a game (a loose or drive-set one) is `not-a-game`, which the helper should have dropped;
//!    an entry the import did not choose, `Job::wanted` from `Import`'s `systems`
//!    (A16 point 6), is `not-chosen`, as the helper should have dropped it too: a drive's entry is
//!    chosen by its decided group, an archive's (`StagedEntry::from_archive`) by `""`, the scan's
//!    row for it, and is still filed by its signature) and its
//!    title the first member's file stem (`ruya_systems::title`; the first
//!    member is the descriptor of a set), cut to `MAX_TITLE` at a character boundary;
//! 2. a duplicate: the same system (or a new entry that needs one, or an entry that needs one is
//!    known: A18 point 7) and the same member sha1s as an entry of the index or an earlier one of
//!    this job (a set by its whole list of member sha1s, never the primary alone; a single file also when it is a
//!    member of a known set, so it is not counted twice; not one with a copier header, whose sha1
//!    is of its dump and a set member's of the whole file) is `duplicate`;
//! 3. its id, from 16 bytes of `getrandom` through `ruya_ids::entry_id_from`, drawn again when an
//!    entry has it; its `added` is the job's time (`Job::added`). Before anything is copied the job's planned sets are written to `pending.json`
//!    (the service's state, beside the index): the start-up [`sweep`](crate::pending::sweep) removes only what it names;
//! 4. the index would stay within `MAX_INDEX` (`index-full`), and /var has the set's bytes free
//!    above `ruya_ids::ROM_RESERVE_BYTES` (`no-space`; `statvfs` before each set, A11 point 5);
//! 5. the set is copied into the hidden folder `<system>/.<id>/` (`layout::temp_set_name`), member
//!    by member: the staged file is opened by ruya-fs's confined walk (`O_NOFOLLOW`, a regular file
//!    only) and checked on its handle: a regular file (`staged-not-file`), one link
//!    (`staged-links`), owned by the helper's user (`staged-owner`), the size the helper gave
//!    (`staged-size`); it is copied into a new file (created exclusively, `fchmod` 0644 despite the
//!    unit's `UMask=0077`) and hashed while it is copied, a single file from the byte after its
//!    copier header (ADR-048 A23: `Systems::header_len` of the entry's system and the file's size,
//!    kept in the entry; a set's member never has one); a sha1 that is not the helper's is
//!    `hash-mismatch` (the helper's hash only previews identification); the copy is flushed and
//!    the staged file removed. Then the primary's copy, opened again read-only in the hidden folder
//!    no other user can write (`CollectionFs::open_member`), must sign as the decided group
//!    ([`confirm`], A18 point 6; only a file the decision read is read): another group is
//!    `signature-mismatch` (the staged file changed after the decision). Then the folder is
//!    flushed, renamed to `<system>/<id>` and its parent flushed. A set that fails at any member
//!    or at the confirm removes its hidden folder: no half set.
//!
//! **One change at a time** (`Shared::job`, held for the whole of `import`; Delete and FixMatch,
//! `manage.rs`, take it too; readers never take it). The change's `pending.json` ([`Plan`](crate::pending::Plan)) is the
//! sets an earlier change or the start-up sweep kept for the next start, then its own; when it
//! ends, the kept ones are written back. A `pending.json` that does not read refuses the change
//! (it may name folders to remove).
//!
//! **Per job** the index is written once, after every set is in place (`Shared::write`: the file
//! first, then the index in memory). A write that fails removes the job's new folders, and their
//! entries are `index-failed`; a write that reports an error after its rename is read back, and
//! when that cannot tell, the sets and the plan are left to the next start. Then `pending.json` is emptied. A crash at any point leaves hidden
//! folders, or whole set folders the index does not name; both are in `pending.json`, so the next
//! start removes them ([`sweep`](crate::pending::sweep)) and no half set or unlisted set stays. Locks: the index is read
//! once per job under the read lock (a snapshot for the duplicates and the cap); copying holds
//! no lock; the write lock is held for the swap only.

use sha1::{Digest, Sha1};
use std::collections::{HashMap, HashSet};
use std::io::{self, Read, Seek, Write};

use crate::collection::{IndexWrite, Shared};
use crate::entry_rules::{self, EntryFault, MemberRef};
use crate::index::{Change, Entry, Index, Member, Shape, MAX_TITLE};
use crate::layout;
use crate::pending::{PendingSet, Plan, PENDING_FILE};
use crate::status::Status;
use ruya_ids::{ENTRY_ID_BYTES, ROM_RESERVE_BYTES};
use ruya_romimport_wire::wire::Wanted;
use ruya_systems::{after_header, display_text, Group, OpenOnRead, ReadAt, Signed, Systems};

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
    /// A loose or drive-set entry that is not a game (ADR-048 A16 point 3 and A20: outside the
    /// allowlist, or an extension that needs a signature none holds): the helper never stages
    /// one, so the helper and the mover disagree (A20 point 6). An archive member only its bytes
    /// tell is dropped instead ([`Outcome::Dropped`]).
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
    /// The primary member's copy in the collection signs as another group than the staged file
    /// did when the mover decided (ADR-048 A18 point 6): the file changed between the two reads.
    SignatureMismatch,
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
            Problem::SignatureMismatch => "signature-mismatch",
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
    /// Unpacked from an archive (the wire's `inner` is not empty): the helper never read its
    /// signature, so it was chosen as `""` and is filed by the mover's (ADR-048 A18 point 6).
    pub from_archive: bool,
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
    type File: Read + Seek;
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
    /// A member of an open set folder, opened again for reading.
    type Member: Read + Seek;
    /// Make `<dir>/.<id>/` (0700) empty: whatever is there is removed first, never followed.
    fn start_set(&mut self, dir: &str, id: &str) -> io::Result<Self::Set>;
    /// Create the member `name` in the set folder, exclusively, with mode 0644.
    fn create(&mut self, set: &Self::Set, name: &str) -> io::Result<Self::File>;
    /// Flush a member's bytes (`fsync`).
    fn finish(&mut self, file: Self::File) -> io::Result<()>;
    /// Open the member `name` of the set folder for reading, never through a link (the mover's
    /// confirm read of its own copy, ADR-048 A18 point 6).
    fn open_member(&mut self, set: &Self::Set, name: &str) -> io::Result<Self::Member>;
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
    /// One line for the journal (`eprintln!` in the service; the tests keep them).
    pub journal: &'a dyn Fn(&str),
}

/// What the mover did with one entry (ADR-048 A20 point 6; A21 point 1 names the three).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// Filed in the collection under this new entry id.
    Filed(String),
    /// Refused: one of the job's problems.
    Refused(Problem),
    /// Dropped, not a problem: an archive member whose name needs a signature (Unchecked) and whose
    /// bytes hold none, so it is not a game. Its staged copy is removed and the journal says
    /// `not-a-game`; it counts as a file that is not a game.
    Dropped,
}

/// What a job did: per entry given, its outcome, in order; and the new ids (the `added` of
/// `EntriesChanged`, each set once).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Moved {
    pub outcomes: Vec<Outcome>,
    pub added: Vec<String>,
}

/// The one duplicate rule (module docs, step 2), over any key of a member: the mover's is its
/// sha1, the scan's prediction its (name, size) (ADR-048 A16 point 4, `scan.rs`). A set is a
/// duplicate by the sorted keys of all its members, never one alone; a single file also when it is
/// a member of a known set (by the mover's key never one with a copier header: its sha1 is of its
/// dump, a set member's of the whole file); and only within its group: a known entry of the same system, or of any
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

/// Step 1 of the module docs: the entry's form and its title (its group is [`decide`]'s).
fn check_form(e: &StagedEntry) -> Result<String, Problem> {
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
    let title = cut(ruya_systems::title(&e.members[0].name), MAX_TITLE);
    if !display_text(title, MAX_TITLE) {
        return Err(Problem::BadEntry);
    }
    Ok(title.to_owned())
}

/// The group the mover files an entry under (ADR-048 A18 point 6), and the group the import's
/// `systems` must take for it to be chosen.
struct Decision<'s> {
    /// A system id, or `""` (it needs one).
    system: &'s str,
    /// `system`, or `""` for an entry unpacked from an archive: the row the player saw (the
    /// helper never signs an archive member).
    chosen_by: &'s str,
    /// The systems whose signatures all held (a conflict: `system` is then `""`).
    conflict: Vec<&'s str>,
}

/// The entry's group by its primary member's signature: `Systems::group_signed` over `src`, the
/// one call the decision and the confirm share.
fn sign<'s>(systems: &'s Systems, e: &StagedEntry, src: &mut dyn ReadAt) -> io::Result<Signed<'s>> {
    systems.group_signed(&e.members[0].name, &e.members[e.primary].name, src)
}

/// Step 1's group (ADR-048 A16 point 3, A18 point 6 and A20 point 6): the staged primary, opened
/// with the staged-file checks ([`open_staged`]) only when its signature is read, decides the
/// entry's system. `None`: an archive member whose name is Unchecked and whose bytes hold no
/// signature, dropped as not a game. Any other entry that is not a game is `not-a-game` (the
/// helper should have dropped it); a primary that fails a check is that check's problem, one that
/// does not read `staged-unreadable`.
fn decide<'s, S: Staging>(
    systems: &'s Systems,
    e: &StagedEntry,
    staging: &mut S,
    helper_uid: u32,
) -> Result<Option<Decision<'s>>, Problem> {
    let primary = &e.members[e.primary];
    let refused = std::cell::Cell::new(None);
    let mut src = OpenOnRead::new(|| {
        open_staged(staging, primary, helper_uid).map_err(|p| {
            refused.set(Some(p));
            io::Error::other(p.code())
        })
    });
    let signed = sign(systems, e, &mut src);
    drop(src);
    let signed = signed.map_err(|err| {
        eprintln!(
            "ruya-gamedata: import: staged file {} not read for its signature: {err}",
            primary.staged
        );
        refused.get().unwrap_or(Problem::StagedUnreadable)
    })?;
    let system = match signed.group {
        Group::System(id) => id,
        Group::NeedsSystem => "",
        // `group_signed` never returns Unchecked; were it to, the entry is undecided, so no game.
        Group::NotAGame | Group::Unchecked => {
            let by_name = systems.group(&e.members[0].name, &primary.name);
            return if e.from_archive && by_name == Group::Unchecked {
                Ok(None)
            } else {
                Err(Problem::NotAGame)
            };
        }
    };
    Ok(Some(Decision {
        system,
        chosen_by: if e.from_archive { "" } else { system },
        conflict: signed.conflict,
    }))
}

/// An entry dropped as not a game (ADR-048 A20 point 6): its staged files removed and the journal
/// told; no problem.
fn drop_not_a_game<S: Staging>(
    staging: &mut S,
    journal: &dyn Fn(&str),
    at: usize,
    e: &StagedEntry,
) {
    for m in &e.members {
        remove_staged(staging, m.staged);
    }
    journal(&format!("ruya-gamedata: import: entry {at}: not-a-game"));
}

/// Remove `<job>/<staged>`; a failure is only logged: the job's folder goes when the job ends, and
/// a file left there is only space until then.
fn remove_staged<S: Staging>(staging: &mut S, staged: u32) {
    if let Err(e) = staging.remove(staged) {
        eprintln!("ruya-gamedata: import: staged file {staged} not removed: {e}");
    }
}

/// Step 5's confirm (ADR-048 A18 point 6): the primary's copy in the set folder, which no other
/// user can write, signs as the decided `system` again; another group is `signature-mismatch`.
fn confirm<C: CollectionFs>(
    fs: &mut C,
    set: &C::Set,
    systems: &Systems,
    e: &StagedEntry,
    system: &str,
) -> Result<(), Problem> {
    let name = &e.members[e.primary].name;
    let mut src = OpenOnRead::new(|| fs.open_member(set, name));
    let again = sign(systems, e, &mut src).map_err(|err| copy_failed(name, &err))?;
    if again.group.id() == Some(system) {
        Ok(())
    } else {
        eprintln!(
            "ruya-gamedata: import: the copy of staged file {} signs as {:?}, not {system:?}",
            e.members[e.primary].staged,
            again.group.id()
        );
        Err(Problem::SignatureMismatch)
    }
}

/// `text` cut to at most `max` bytes at a character boundary.
fn cut(text: &str, max: usize) -> &str {
    let mut end = text.len().min(max);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    &text[..end]
}

/// The copier header of a new entry of `system` (ADR-048 A23): a single file's by the one rule, none
/// for a set (point 3). The file's size is the helper's, and [`open_staged`] and [`copy_member`]
/// refuse a file of any other.
fn header_of(systems: &Systems, system: &str, members: &[Member]) -> u32 {
    match members {
        // Below `ruya_systems::MAX_HEADER_MOD`: it fits.
        [one] => systems.header_len(system, one.size) as u32,
        _ => 0,
    }
}

/// A planned set: where it goes and the entry it becomes.
struct Planned {
    at: usize,
    dir: String,
    entry: Entry,
}

/// Copy `src` (at most `size + 1` bytes of it) to `dst`, hashing what is copied after the first
/// `header` bytes (its copier header): the bytes copied and that sha1.
pub(crate) fn copy_hashing(
    src: &mut dyn Read,
    dst: &mut dyn Write,
    size: u64,
    header: u32,
) -> io::Result<(u64, String)> {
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
        sha.update(after_header(&buf[..n], copied, u64::from(header)));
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

/// A staged member opened by the confined walk and checked on its handle (module docs, step 5):
/// a regular file, one link, the helper's user's, the size the helper gave. The decision's read
/// ([`decide`]) and the copy ([`copy_member`]) both open it here.
fn open_staged<S: Staging>(
    staging: &mut S,
    m: &StagedMember,
    helper_uid: u32,
) -> Result<S::File, Problem> {
    let (file, stat) = staging.open(m.staged).map_err(|e| {
        eprintln!("ruya-gamedata: import: staged file {}: {e}", m.staged);
        Problem::StagedUnreadable
    })?;
    if !stat.regular {
        return Err(Problem::StagedNotFile);
    }
    if stat.links != 1 {
        return Err(Problem::StagedLinks);
    }
    if stat.uid != helper_uid {
        return Err(Problem::StagedOwner);
    }
    if stat.size != m.size {
        return Err(Problem::StagedSize);
    }
    Ok(file)
}

/// One member into the open set folder, hashed after its `header` (module docs, step 5).
fn copy_member<C: CollectionFs, S: Staging>(
    job: &mut Job<'_, C, S>,
    set: &C::Set,
    m: &StagedMember,
    header: u32,
) -> Result<(), Problem> {
    let mut file = open_staged(job.staging, m, job.helper_uid)?;
    let mut out = job
        .fs
        .create(set, &m.name)
        .map_err(|e| copy_failed(&m.name, &e))?;
    let (copied, sha1) = match copy_hashing(&mut file, &mut out, m.size, header) {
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
    remove_staged(job.staging, m.staged);
    Ok(())
}

/// One set, planned as `p`, into `<dir>/<id>`, all of it or nothing, its primary's copy signing as
/// its system before the folder is renamed in (module docs, step 5). A hidden folder that cannot be removed after a
/// failure sets `left`: `pending.json` is then kept for the next start.
fn copy_set<C: CollectionFs, S: Staging>(
    job: &mut Job<'_, C, S>,
    systems: &Systems,
    p: &Planned,
    staged: &StagedEntry,
    left: &mut bool,
) -> Result<(), Problem> {
    let (dir, id) = (p.dir.as_str(), p.entry.id.as_str());
    let set = job
        .fs
        .start_set(dir, id)
        .map_err(|e| copy_failed(&format!("{dir}/{id}"), &e))?;
    let mut copied = Ok(());
    for m in &staged.members {
        copied = copy_member(job, &set, m, p.entry.header());
        if copied.is_err() {
            break;
        }
    }
    let done = copied
        .and_then(|()| confirm(job.fs, &set, systems, staged, &p.entry.system))
        .and_then(|()| {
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
    let mut outcomes: Vec<Outcome> = vec![Outcome::Refused(Problem::BadEntry); entries.len()];
    let mut planned = Vec::new();
    for (at, e) in entries.iter().enumerate() {
        let entry = check_form(e).and_then(|title| {
            let Some(decision) = decide(&systems, e, job.staging, job.helper_uid)? else {
                return Ok(None);
            };
            if !job.wanted.takes(decision.chosen_by) {
                return Err(Problem::NotChosen);
            }
            if !decision.conflict.is_empty() {
                // ADR-048 A18 point 2: no problem, no refusal; the entry stays "".
                (job.journal)(&format!(
                    "ruya-gamedata: import: entry {at}: signature-conflict {}",
                    decision.conflict.join(" ")
                ));
            }
            let system = decision.system.to_owned();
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
            Ok(Some((system, title, members)))
        });
        let (system, title, members) = match entry {
            Ok(Some(parts)) => parts,
            Ok(None) => {
                drop_not_a_game(job.staging, job.journal, at, e);
                outcomes[at] = Outcome::Dropped;
                continue;
            }
            Err(problem) => {
                outcomes[at] = Outcome::Refused(problem);
                continue;
            }
        };
        let id = new_id(job.random, &known)?;
        let shape = Shape {
            primary: e.primary,
            discs: e.discs,
            header: header_of(&systems, &system, &members),
        };
        let entry = match Entry::new(id, system, title, shape, members, job.added, &systems) {
            Ok(entry) => entry,
            Err(why) => {
                eprintln!("ruya-gamedata: import: entry {at}: {why}");
                outcomes[at] = Outcome::Refused(Problem::BadEntry);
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
            copy_set(job, &systems, &p, staged, &mut left)
        };
        match done {
            Ok(()) => {
                index_len += len;
                placed.push(p);
            }
            Err(problem) => outcomes[p.at] = Outcome::Refused(problem),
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
                outcomes[p.at] = Outcome::Refused(Problem::IndexFailed);
            }
            return Ok(Moved {
                outcomes,
                added: Vec::new(),
            });
        }
        if let IndexWrite::NotWritten(why) = wrote {
            eprintln!("ruya-gamedata: import: {why}; the job's sets are removed");
            for p in &placed {
                outcomes[p.at] = Outcome::Refused(Problem::IndexFailed);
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
            outcomes[p.at] = Outcome::Filed(p.entry.id.clone());
        }
    }
    // A folder a failure left stays named in pending.json: the next start removes it.
    if !own.is_empty() && !left {
        plan.end(&mut *job.store);
    }
    Ok(Moved { outcomes, added })
}

/// The mover's tests; their fakes are in `testsupport.rs`.
#[cfg(test)]
mod tests {
    use super::*;
    use crate::collection::Collection;
    use crate::fsio::{free_bytes, CollectionDir, StateDir};
    use crate::index::{INDEX_FILE, MAX_INDEX, MAX_MEMBERS};
    use crate::layout::NEEDS_SYSTEM_DIR;
    use crate::pending::{pending_text, sweep, sweep_staging, Swept};
    use crate::testsupport::{
        chd, id, ok, problems, sha1_of, signed_systems, systems, FakeStage, World, ADDED, HELPER,
    };
    #[cfg(target_os = "linux")]
    use std::path::PathBuf;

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

    /// A world of the image's systems (`snes` has the copier-header rule).
    fn image_world() -> World {
        World::with_systems(Systems::parse(ruya_systems::IMAGE_SYSTEMS).unwrap())
    }

    /// A 1024-byte dump, and the same behind a 512-byte copier header.
    fn dump_and_headered() -> (Vec<u8>, Vec<u8>) {
        let body: Vec<u8> = (0..1024u32).map(|i| (i % 251) as u8).collect();
        let file = [vec![0xaa; 512], body.clone()].concat();
        (body, file)
    }

    /// The one-file entry the helper describes for `file`, hashed as `dump`.
    fn staged_as(w: &mut World, name: &str, file: &[u8], dump: &[u8]) -> StagedEntry {
        let mut e = w.stage.entry(0, &[(name, file)]);
        e.members[0].sha1 = sha1_of(dump);
        e
    }

    /// ADR-048 A23: a headered `.smc` is hashed after its header, which the entry keeps; the file
    /// goes in byte for byte. Its headerless twin has the same sha1 and is a duplicate, and an app's
    /// `hash` filter and the identification table match the body's sha1.
    #[test]
    fn a_headered_smc_is_its_dump() {
        let mut w = image_world();
        let (body, file) = dump_and_headered();
        let smc = staged_as(&mut w, "Game.smc", &file, &body);
        let sfc = staged_as(&mut w, "Game.sfc", &body, &body);
        let moved = w.run(&[smc, sfc.clone()]).unwrap();
        assert_eq!(problems(&moved), ["ok", "duplicate"]);
        let id = &moved.added[0];
        let stored = std::fs::read(w.path(&format!("snes/{id}/Game.smc"))).unwrap();
        assert_eq!(stored, file, "nothing is stripped");
        {
            let c = w.collection.read().unwrap();
            let e = c.index().unwrap().get(id).unwrap();
            assert_eq!((e.header(), e.system.as_str()), (512, "snes"));
            assert_eq!(
                (e.primary().size, &e.primary().sha1),
                (1536, &sha1_of(&body))
            );
            let filter =
                crate::index::Filter::new(Some("snes".into()), Some(vec![sha1_of(&body)]), None)
                    .unwrap();
            assert_eq!(c.entries(&filter, 0, 10).unwrap().len(), 1);
            let mut table = ruya_romfetch_wire::table::Table::new();
            table
                .insert(crate::ident::tests::row(&body, "Game (USA)", "USA"))
                .unwrap();
            let entries = c.index().unwrap().all();
            let found = crate::ident::identify(entries, c.systems_file(), "snes", &table);
            assert_eq!(found[0].title, "Game (USA)");
            assert_eq!(found[0].header(), 512);
        }
        // The other way round, in a later job: the clean dump first, then the headered copy.
        let mut w = image_world();
        let sfc = staged_as(&mut w, "Game.sfc", &body, &body);
        assert_eq!(problems(&w.run(&[sfc]).unwrap()), ["ok"]);
        let smc = staged_as(&mut w, "Game.smc", &file, &body);
        assert_eq!(problems(&w.run(&[smc]).unwrap()), ["duplicate"]);
    }

    /// The integrity check is of the dump: a changed body, or the whole file's sha1, is refused.
    #[test]
    fn a_headered_smc_whose_body_changed_is_a_hash_mismatch() {
        let (body, file) = dump_and_headered();
        let mut w = image_world();
        let e = staged_as(&mut w, "Game.smc", &file, &body);
        w.stage.files.get_mut(&1).unwrap().0[1535] ^= 1;
        assert_eq!(problems(&w.run(&[e]).unwrap()), ["hash-mismatch"]);
        let whole = staged_as(&mut w, "Game.smc", &file, &file);
        assert_eq!(problems(&w.run(&[whole]).unwrap()), ["hash-mismatch"]);
    }

    /// ADR-048 A23 point 3: a member of a set has no header, whatever its size.
    #[test]
    fn a_sets_member_is_hashed_whole() {
        let (_, file) = dump_and_headered();
        let mut w = image_world();
        let set = w
            .stage
            .entry(1, &[("Game.m3u", b"Game.sfc\n"), ("Game.sfc", &file)]);
        let moved = w.run(&[set]).unwrap();
        assert_eq!(problems(&moved), ["ok"]);
        let c = w.collection.read().unwrap();
        let e = c.index().unwrap().get(&moved.added[0]).unwrap();
        assert_eq!((e.system.as_str(), e.header()), ("snes", 0));
        assert_eq!(e.primary().sha1, sha1_of(&file));
    }

    /// ADR-048 A23 point 4: the helper's staging digest and the mover's hash of the same bytes agree
    /// for every size around the rule.
    #[test]
    fn the_helpers_digest_is_the_movers_hash() {
        use ruya_romimport::{digest::Hashing, stage};
        let systems = Systems::parse(ruya_systems::IMAGE_SYSTEMS).unwrap();
        let bytes: Vec<u8> = (0..600 * 1024u32).map(|i| (i % 249) as u8).collect();
        for (system, len, header) in [
            ("snes", 512, 0),
            ("snes", 1000, 0),
            ("snes", 1024, 0),
            ("snes", 1536, 512),
            ("snes", 512 * 1024 + 512, 512),
            ("nes", 1536, 0),
            ("", 1536, 0),
        ] {
            let file = &bytes[..len];
            let hashing = Hashing::new(&systems, system);
            let copied =
                stage::copy_hashed(&mut &file[..], &mut io::sink(), hashing, &mut |_, _| Ok(()));
            let (_, digests) = copied.unwrap();
            let member = Member {
                name: "Game".into(),
                size: len as u64,
                sha1: String::new(),
            };
            let at = header_of(&systems, system, &[member]);
            assert_eq!(at, header, "{system:?} {len}");
            let (_, sha1) = copy_hashing(&mut &file[..], &mut io::sink(), len as u64, at).unwrap();
            assert_eq!(digests.dump().sha1_hex(), sha1, "{system:?} {len}");
            assert_eq!(sha1, sha1_of(&file[header as usize..]), "{system:?} {len}");
        }
    }

    /// Duplicates (lead-58): by gamedata's own hashes, a set by its whole member list in the same
    /// system; a re-import is a duplicate; a loose file that is a known set's member is too.
    #[test]
    fn a_reimport_is_a_duplicate() {
        let mut w = World::new();
        // An m3u of a CHD: a loose CHD container needs a system too (A20 point 3).
        let disc = chd(b"disc");
        let members: [(&str, &[u8]); 2] = [("A.m3u", b"m3u"), ("A.chd", &disc)];
        let set = w.stage.entry(1, &members);
        let again_in_job = w.stage.entry(1, &members);
        let moved = w.run(&[set, again_in_job]).unwrap();
        assert_eq!(problems(&moved), ["ok", "duplicate"]);
        assert_eq!(moved.added.len(), 1);
        let again = w.stage.entry(1, &members);
        let member_alone = w.stage.entry(0, &[("A.chd", &disc)]);
        // The same primary with another descriptor is another set: not a duplicate.
        let other = w
            .stage
            .entry(1, &[("B.m3u", b"other m3u"), ("A.chd", &disc)]);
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
        let rom = chd(b"rom");
        let loose = w.stage.entry(0, &[("Game.chd", &rom)]);
        assert_eq!(problems(&w.run(&[loose]).unwrap()), ["ok"]);
        assert_eq!(w.reread().all()[0].system, "");
        let signed = w.stage.entry(0, &[("Game.nes", &rom)]);
        let other = w.stage.entry(0, &[("Other.nes", b"other")]);
        assert_eq!(
            problems(&w.run(&[signed, other]).unwrap()),
            ["duplicate", "ok"]
        );
        // The same inside one job.
        let two = chd(b"two");
        let first = w.stage.entry(0, &[("Two.chd", &two)]);
        let second = w.stage.entry(0, &[("Two.nes", &two)]);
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
                    journal: &|_| {},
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

    /// ADR-048 A18 (RUY-1899): an xiso whose root holds `default.xbe`.
    fn xbox_disc(tag: &str) -> Vec<u8> {
        ruya_systems::fixture::xiso(&["default.xbe", tag])
    }

    /// The (system, first member) of every entry of the collection's index, sorted.
    fn filed(w: &World) -> Vec<(String, String)> {
        let c = w.collection.read().unwrap();
        let mut out: Vec<(String, String)> = c
            .index()
            .unwrap()
            .all()
            .iter()
            .map(|e| (e.system.clone(), e.members[0].name.clone()))
            .collect();
        out.sort();
        out
    }

    fn pairs(want: &[(&str, &str)]) -> Vec<(String, String)> {
        want.iter()
            .map(|(a, b)| (a.to_string(), b.to_string()))
            .collect()
    }

    /// A18 point 6: the mover decides a disc image's group by its staged primary's signature: the
    /// xiso is filed under `xbox/` (chosen as `xbox`), the cue whose track is an xiso too; an
    /// unsigned set stays `""`. The decision opens the staged primary of a disc image only (one
    /// open more than its copy), never a cartridge's.
    #[test]
    fn a_disc_image_is_filed_by_its_staged_signature() {
        let mut w = World::with_systems(signed_systems());
        w.wanted = Wanted::Only(vec!["xbox".into(), "nes".into(), String::new()]);
        let halo = w.stage.entry(0, &[("Halo.iso", &xbox_disc("halo"))]);
        let set = w
            .stage
            .entry(1, &[("Set.cue", b"cue"), ("Set.bin", &xbox_disc("set"))]);
        let plain = w
            .stage
            .entry(1, &[("Plain.cue", b"cue"), ("Plain.bin", b"data")]);
        let nes = w.stage.entry(0, &[("Zelda.nes", b"rom")]);
        let (halo_at, nes_at) = (halo.members[0].staged, nes.members[0].staged);
        let moved = w.run(&[halo, set, plain, nes]).unwrap();
        assert_eq!(problems(&moved), ["ok", "ok", "ok", "ok"]);
        assert_eq!(
            filed(&w),
            pairs(&[
                ("", "Plain.cue"),
                ("nes", "Zelda.nes"),
                ("xbox", "Halo.iso"),
                ("xbox", "Set.cue"),
            ])
        );
        assert!(w
            .tree()
            .contains(&format!("xbox/{}/Halo.iso", moved.added[0])));
        assert_eq!(
            w.stage.opens[&halo_at], 2,
            "the decision's open and the copy's"
        );
        assert_eq!(
            w.stage.opens[&nes_at], 1,
            "a cartridge is opened for its copy only"
        );
        assert!(w.journal.lock().unwrap().is_empty());
    }

    /// A18 point 6, A16 point 6 and A20 point 6: a loose entry is chosen by its decided group. The
    /// helper read the drive file as an Xbox disc, but the bytes it staged are not one (the drive
    /// changed between its read and its copy): the mover finds no game where the helper saw one,
    /// so the helper and the mover disagree, `not-a-game`. An Xbox disc is not the `""` row's.
    #[test]
    fn staged_bytes_that_lost_their_signature_are_no_game_and_an_xbox_disc_is_not_the_empty_rows() {
        let mut w = World::with_systems(signed_systems());
        w.wanted = Wanted::Only(vec!["xbox".into()]);
        let changed = w
            .stage
            .entry(0, &[("Halo.iso", b"not an xbox disc any more")]);
        let halo = w.stage.entry(0, &[("Real.iso", &xbox_disc("real"))]);
        assert_eq!(
            problems(&w.run(&[changed, halo]).unwrap()),
            ["not-a-game", "ok"]
        );
        // And the other way round: an xbox disc is not the "" row's.
        w.wanted = Wanted::Only(vec![String::new()]);
        let halo = w.stage.entry(0, &[("Other.iso", &xbox_disc("other"))]);
        assert_eq!(problems(&w.run(&[halo]).unwrap()), ["not-chosen"]);
        assert_eq!(filed(&w), pairs(&[("xbox", "Real.iso")]));
    }

    /// A18 point 6: an entry unpacked from an archive was the scan's `""` row (the helper never
    /// signs an archive member), so `""` chooses it, and it is filed under its signature; `xbox`
    /// does not choose it.
    #[test]
    fn an_archive_entry_is_chosen_as_empty_and_filed_by_its_signature() {
        let mut w = World::with_systems(signed_systems());
        w.wanted = Wanted::Only(vec!["xbox".into()]);
        let mut packed = w.stage.entry(0, &[("Packed.iso", &xbox_disc("packed"))]);
        packed.from_archive = true;
        assert_eq!(problems(&w.run(&[packed.clone()]).unwrap()), ["not-chosen"]);
        w.wanted = Wanted::Only(vec![String::new()]);
        let mut packed = w.stage.entry(0, &[("Packed.iso", &xbox_disc("packed"))]);
        packed.from_archive = true;
        let mut plain = w.stage.entry(0, &[("Plain.chd", &chd(b"no signature"))]);
        plain.from_archive = true;
        assert_eq!(problems(&w.run(&[packed, plain]).unwrap()), ["ok", "ok"]);
        assert_eq!(
            filed(&w),
            pairs(&[("", "Plain.chd"), ("xbox", "Packed.iso")])
        );
    }

    /// A18 point 6: the staged primary changed after the decision (an xbox disc at the decision's
    /// read, other bytes of the same size at the copy, whose sha1 the helper gave): the copy signs
    /// as `""`, so the entry is `signature-mismatch`, its hidden folder is removed, the index and
    /// pending.json name nothing of it, and the job's other entries are in.
    #[test]
    fn a_primary_changed_after_the_decision_is_signature_mismatch() {
        let mut w = World::with_systems(signed_systems());
        let first = xbox_disc("halo");
        let mut later = first.clone();
        // The magic gone: the same size, no signature.
        later[0x1_0000] = b'X';
        let halo = w.stage.entry(0, &[("Halo.iso", &later)]);
        let at = halo.members[0].staged;
        w.stage.files.get_mut(&at).unwrap().0 = first;
        w.stage.rewritten.insert(at, later);
        let nes = w.stage.entry(0, &[("Zelda.nes", b"rom")]);
        let moved = w.run(&[halo, nes]).unwrap();
        assert_eq!(problems(&moved), ["signature-mismatch", "ok"]);
        assert_eq!(filed(&w), pairs(&[("nes", "Zelda.nes")]));
        assert!(
            w.tree().iter().all(|p| !p.starts_with("xbox/")),
            "nothing of the set is left: {:?}",
            w.tree()
        );
        assert!(w.pending().is_empty());
        assert_eq!(w.reread().len(), 1);
    }

    /// A18 point 2: a disc whose root holds both executables matches two systems: a conflict is no
    /// problem and no refusal; the entry stays `""` and the journal names the systems.
    #[test]
    fn a_signature_conflict_stays_empty_and_is_journalled() {
        let mut w = World::with_systems(signed_systems());
        let both = ruya_systems::fixture::xiso(&["default.xbe", "default.xex"]);
        let entry = w.stage.entry(0, &[("Both.iso", &both)]);
        assert_eq!(problems(&w.run(&[entry]).unwrap()), ["ok"]);
        assert_eq!(filed(&w), pairs(&[("", "Both.iso")]));
        assert_eq!(
            *w.journal.lock().unwrap(),
            ["ruya-gamedata: import: entry 0: signature-conflict xbox xbox360"]
        );
    }

    /// A18 point 6: the decision's read is the copy's: a staged primary that fails a check on its
    /// handle is refused by that check's name before anything is planned, one that is gone is
    /// `staged-unreadable`.
    #[test]
    fn a_staged_primary_that_fails_its_checks_is_refused_at_the_decision() {
        let mut w = World::with_systems(signed_systems());
        let theirs = w.stage.entry(0, &[("Theirs.iso", &xbox_disc("theirs"))]);
        w.stage
            .files
            .get_mut(&theirs.members[0].staged)
            .unwrap()
            .1
            .uid = HELPER + 1;
        let gone = w.stage.entry(0, &[("Gone.iso", &xbox_disc("gone"))]);
        w.stage.files.remove(&gone.members[0].staged);
        let moved = w.run(&[theirs, gone]).unwrap();
        assert_eq!(problems(&moved), ["staged-owner", "staged-unreadable"]);
        assert!(w.tree().is_empty(), "{:?}", w.tree());
    }

    /// A20 point 6 with RUY-1903's rows (the image's table): an archive's `.bin` that carries the
    /// Mega Drive header (`SEGA` at 0x100) is filed as `megadrive`, as a `.md` is; a Sega CD
    /// `.bin` that also shows that header is `segacd`.
    #[test]
    fn a_signed_archive_bin_is_filed_by_its_signature() {
        let image = Systems::parse(ruya_systems::IMAGE_SYSTEMS).unwrap();
        let mut w = World::with_systems(image);
        w.wanted = Wanted::Only(vec![String::new()]);
        let mut md = vec![0u8; 0x200];
        md[0x100..0x110].copy_from_slice(b"SEGA MEGA DRIVE ");
        let mut md2 = md.clone();
        md2[0x1ff] = 1;
        let mut cd = md.clone();
        cd[..16].copy_from_slice(b"SEGADISCSYSTEM  ");
        let mut entries = Vec::new();
        for (name, bytes) in [("Sonic.bin", &md), ("Sonic.md", &md2), ("Disc.bin", &cd)] {
            let mut e = w.stage.entry(0, &[(name, bytes)]);
            e.from_archive = true;
            entries.push(e);
        }
        assert_eq!(problems(&w.run(&entries).unwrap()), ["ok", "ok", "ok"]);
        assert_eq!(
            filed(&w),
            pairs(&[
                ("megadrive", "Sonic.bin"),
                ("megadrive", "Sonic.md"),
                ("segacd", "Disc.bin")
            ])
        );
    }

    /// ADR-048 A20 point 6 (and 10): an archive's `.bin` the scan showed as `""` whose bytes hold no
    /// signature is not a game: dropped, not refused (no problem), its staged copy removed, the
    /// journal says `not-a-game`, nothing filed. The same bytes loose on the drive are the helper
    /// and the mover disagreeing: refused `not-a-game`. A CHD container from the archive stays
    /// `""`, and an archive member outside the allowlist the helper should never have staged is
    /// refused too.
    #[test]
    fn an_unsigned_archive_bin_is_dropped_and_a_loose_one_refused() {
        let mut w = World::with_systems(signed_systems());
        let mut packed = w.stage.entry(0, &[("isolinux.bin", b"\xfa boot code")]);
        packed.from_archive = true;
        let staged = packed.members[0].staged;
        let loose = w.stage.entry(0, &[("kernel.img", b"MZ kernel")]);
        let mut container = w.stage.entry(0, &[("Disc.chd", &chd(b"disc"))]);
        container.from_archive = true;
        let mut notes = w.stage.entry(0, &[("notes.txt", b"notes")]);
        notes.from_archive = true;
        let moved = w.run(&[packed, loose, container, notes]).unwrap();
        assert_eq!(moved.outcomes[0], Outcome::Dropped, "a drop, not a problem");
        assert_eq!(
            problems(&moved),
            ["dropped", "not-a-game", "ok", "not-a-game"]
        );
        assert!(w.stage.removed.contains(&staged), "{:?}", w.stage.removed);
        assert_eq!(filed(&w), pairs(&[("", "Disc.chd")]));
        assert_eq!(
            *w.journal.lock().unwrap(),
            ["ruya-gamedata: import: entry 0: not-a-game"]
        );
    }
}
