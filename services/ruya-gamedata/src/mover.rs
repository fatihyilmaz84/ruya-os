//! The mover (ADR-048 A11 point 4, owner 2026-11-29 on multi-disc sets; RUY-1310): it takes the
//! entries the import helper staged in `<job>/<n>` and files a copy of each in the collection, then
//! writes the index. It never renames a staged file into the collection: the helper's user wrote
//! it, so its owner, links and bytes are not the collection's. The copy is a file of its own that
//! shares the staged one's blocks (a reflink) where the file system can, so /var does not hold the
//! bytes twice (RUY-2204); elsewhere they are written again.
//!
//! **Per entry** ([`import`]), in this order, each refusal a named [`Problem`] of that entry alone:
//! 1. its form: 1 to 128 members in the order `OpenRom` serves (`ruya_ids::check_member_order`, A11
//!    point 7: a single file is its own primary, a set has its descriptor first and a primary
//!    that is a file the descriptor names), a disc count the members hold
//!    (`ruya_ids::check_disc_count`, RUY-1591), every name `ruya_fs::valid_file_name`
//!    and `ruya_ids::plain_text`, written once, every sha1 40 lowercase hex, no staged number twice
//!    (`bad-entry`, `member-name-twice`); its system is its group as [`decide`] reads it before
//!    anything is planned (`Systems::group_signed`, the one rule of ADR-048 A16 point 3 refined by
//!    A18 point 6 and A26: the system a set's descriptor names (a gdi's), else the one the primary
//!    member's extension names; for a disc image that needs a
//!    system, the one system whose signature the staged boot track holds (A29: a cue's at its
//!    `INDEX 01`, any other entry's its primary), read from that file opened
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
//!    chosen by its decided group, an archive's (`StagedEntry::from_archive`) by the row the scan
//!    showed for it, its group by names (`Systems::group`; `""` when only its bytes can tell or it
//!    needs a system, A25 point 3), and is still filed under its decided group) and its
//!    title the first member's file stem (`ruya_systems::title`; the first
//!    member is the descriptor of a set), cut to `MAX_TITLE` at a character boundary;
//! 2. a duplicate (`twins.rs`; the only place that decides one, ADR-048 A30: the helper sends every
//!    entry it staged, the playlists first, then the other sets, then the files): the
//!    same system (or a new entry that needs one, or an entry that needs one is known: A18 point 7)
//!    and every one of its member sha1s in one entry of the index or one this job planned earlier
//!    (A28 point 3: the same set, a disc of it, a file of it; never the primary alone, and a set is
//!    none of its own disc's; not a file with a copier header, whose sha1 is of its dump and a set
//!    member's of the whole file, but an entry of the index is also known by its whole file's, A37
//!    point 7) is `duplicate`, and its staged files are removed at once, before anything is copied. An entry
//!    refused or dropped before this is not known, so its second copy is judged on its own. When
//!    the job is done, a duplicate of entries of this job alone, none of which was filed, gets the
//!    first one's refusal instead: `duplicate` always means that the game is in the collection.
//!    A duplicate is judged by the sha1s the helper gave, as it is never copied and the mover
//!    hashes what it copies only: a wrong one leaves out the helper's own entry, no more;
//! 3. its id, from 16 bytes of `getrandom` through `ruya_ids::entry_id_from`, drawn again when an
//!    entry has it; its `added` is the job's time (`Job::added`). Before anything is copied the
//!    job's planned sets are written to `pending.json` (the service's state, beside the index): the
//!    start-up [`sweep`](crate::pending::sweep) removes only what it names;
//! 4. the index would stay within `MAX_INDEX` (`index-full`);
//! 5. the set is copied into the hidden folder `<system>/.<id>/` (`layout::temp_set_name`), member
//!    by member: the staged file is opened by ruya-fs's confined walk (`O_NOFOLLOW`, a regular file
//!    only) and checked on its handle: a regular file (`staged-not-file`), one link
//!    (`staged-links`), owned by the helper's user (`staged-owner`), the size the helper gave
//!    (`staged-size`); a new file is made (created exclusively, `fchmod` 0644 despite the unit's
//!    `UMask=0077`) and gets the staged file's bytes as a reflink; then it is read back from the
//!    hidden folder and its size and hash are those of the bytes filed. Its blocks are its own from
//!    the reflink on, so a writer that still holds the staged file open changes nothing filed, and
//!    what it changed between the checks and the reflink ends as `staged-size` or `hash-mismatch`.
//!    Where the file system has no reflink the bytes are copied and hashed in one pass, when /var
//!    has those the set still needs free above `ruya_ids::ROM_RESERVE_BYTES` (`no-space`; one
//!    `statvfs` a member, A11 point 5); a reflink takes no room, so nothing is asked for it.
//!    The hash is, of a single file, from the byte after its
//!    copier header (ADR-048 A23: `Systems::header_len` of the entry's system and the file's size,
//!    kept in the entry; a set's member never has one) and, in the same pass, after each other
//!    header a system's rule finds for its size (A37: `Systems::header_lens`, for most files none;
//!    `index.rs`, `dumps`); a sha1 of its dump that is not the helper's is
//!    `hash-mismatch` (the helper's hash only previews identification); the copy is flushed and
//!    the staged file removed. Then the boot track's copy, opened again read-only in the hidden folder
//!    no other user can write (`CollectionFs::open_member`), must sign as the decided group
//!    ([`confirm`], A18 point 6; only a file the decision read is read): another group is
//!    `signature-mismatch` (the staged file changed after the decision). Then the folder is
//!    flushed, renamed to `<system>/<id>` and its parent flushed. A set that fails at any member
//!    or at the confirm removes its hidden folder: no half set.
//!
//! **One change at a time** (`Shared::job`, held for the whole of `import`; Delete, FixMatch and
//! SetSystem, `manage.rs`, take it too; readers never take it). The change's `pending.json`
//! ([`Plan`](crate::pending::Plan)) is the sets an earlier change or the start-up sweep kept for
//! a look or the next start, then its own; when it ends, the kept ones are written back. A `pending.json`
//! that does not read refuses the change (it may name folders to remove).
//!
//! **Per job** the index is written once, after every set is in place (`Shared::write`: the file
//! first, then the index in memory). A write that fails removes the job's new folders, and their
//! entries are `index-failed`; after one that reports an error and may have been done all the same
//! (`IndexWrite::Unknown`) the sets and the plan are left until a later write succeeds, or to the
//! next start. Then `pending.json` is emptied. A crash at any point leaves hidden folders, or whole set folders the index does not
//! name; both are in `pending.json`, so the next start removes them
//! ([`sweep`](crate::pending::sweep)) and no half set or unlisted set stays. Locks: the index is
//! read once per job under the read lock (a snapshot for the duplicates and the cap); copying holds
//! no lock; the write lock is held for the swap only.
//!
//! Games that go between the console and a drive are `relocate.rs`'s.

use sha1::{Digest, Sha1};
use std::collections::{BTreeSet, HashSet};
use std::io::{self, Read, Write};

use crate::collection::{IndexWrite, Shared};
use crate::entry_rules::{self, EntryFault, MemberRef};
use crate::fsio::{CollectionFs, Staging, StateStore, PENDING_FILE};
use crate::index::{header_of, Change, Dump, Entry, Member, Shape, MAX_TITLE};
use crate::layout;
use crate::pending::{PendingSet, Plan};
use crate::status::Status;
use crate::twins::Known;
use ruya_ids::{ENTRY_ID_BYTES, ROM_RESERVE_BYTES};
use ruya_romimport_wire::wire::Wanted;
use ruya_systems::{after_header, display_text, Boot, Group, OpenOnRead, ReadAt, Signed, Systems};

/// How many times a new id is drawn when an entry has it already.
const ID_DRAWS: usize = 4;

/// The one table of the problems of the mover, of a move (`relocate.rs`) and of a check (`check_job.rs`): the enum, its list and both words of each value are made
/// from it, so a value without a reason does not build and none is missing from `ALL`. (The
/// helper's `codes!` also gives each value its number on the wire; these never go over it.)
macro_rules! problems {
    ($(#[$meta:meta])* $name:ident { $($(#[$vmeta:meta])* $variant:ident = $code:literal, $reason:literal;)+ }) => {
        $(#[$meta])*
        #[derive(Debug, Clone, Copy, PartialEq, Eq)]
        pub enum $name {
            $($(#[$vmeta])* $variant,)+
        }

        impl $name {
            /// Every value, in the order of the table.
            pub const ALL: &'static [$name] = &[$($name::$variant),+];

            /// The exact name, in the job's record and the journal.
            pub const fn code(self) -> &'static str {
                match self {
                    $($name::$variant => $code,)+
                }
            }

            /// The stable word a player-facing list shows for it: one of
            /// `ruya_romimport_wire::problem::REASONS` (ADR-048 A21 point 2, A21.7 points 4 and 5).
            /// A code the helper has too has the helper's reason.
            pub fn reason(self) -> &'static str {
                match self {
                    $($name::$variant => $reason,)+
                }
            }
        }
    };
}

pub(crate) use problems;

problems! {
    /// Why one entry was not copied in: its stable code (the job's problems, RUY-1384), then its
    /// reason.
    Problem {
        /// Not of its form (module docs, step 1).
        BadEntry = "bad-entry", "failed";
        /// Two members have one name.
        MemberNameTwice = "member-name-twice", "failed";
        /// A loose or drive-set entry that is not a game (ADR-048 A16 point 3 and A20: outside the
        /// allowlist, or an extension that needs a signature none holds): the helper never stages
        /// one, so the helper and the mover disagree (A20 point 6). An archive member only its bytes
        /// tell is dropped instead ([`Outcome::Dropped`]).
        NotAGame = "not-a-game", "failed";
        /// An entry of a group the import did not choose (ADR-048 A16 point 6: `Import`'s `systems`):
        /// the helper stages only the chosen groups, so this too is a helper that broke the rule.
        NotChosen = "not-chosen", "failed";
        /// The same system and the same member sha1s as an entry of the collection or of this job.
        Duplicate = "duplicate", "duplicate";
        /// The index file would be larger than `MAX_INDEX`.
        IndexFull = "index-full", "no-space";
        /// /var has not the set's bytes free above the reserve.
        NoSpace = "no-space", "no-space";
        /// A staged file could not be opened (missing, a link, not a regular file).
        StagedUnreadable = "staged-unreadable", "failed";
        /// A staged file is not a regular file.
        StagedNotFile = "staged-not-file", "failed";
        /// A staged file has more than one link.
        StagedLinks = "staged-links", "failed";
        /// A staged file is not owned by the helper's user.
        StagedOwner = "staged-owner", "failed";
        /// A staged file has another size than the helper gave.
        StagedSize = "staged-size", "damaged";
        /// gamedata's sha1 of a staged file is not the helper's.
        HashMismatch = "hash-mismatch", "damaged";
        /// The boot track's copy in the collection signs as another group than the staged file
        /// did when the mover decided (ADR-048 A18 point 6): the file changed between the two reads.
        SignatureMismatch = "signature-mismatch", "damaged";
        /// Writing the collection failed.
        CopyFailed = "copy-failed", "failed";
        /// The set was copied, but the index could not be written: it was removed again.
        IndexFailed = "index-failed", "failed";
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
    /// On the drive: the file or descriptor, or the archive it came from. For the list of a job's
    /// problems only (ADR-048 A21 point 4): it is never journalled or written to a file. Both names
    /// are in the one shown form (`ruya_romimport_wire::names::shown`, `import::staged`).
    pub path: String,
    /// In the archive: the file or descriptor; empty for a file of the drive.
    pub inner: String,
    /// The member whose sha1 is the entry's (A10 point 6).
    pub primary: usize,
    /// The member its signature is read in, from byte `boot_at` on (ADR-048 A29 point 3): the
    /// drive's cue gives both, through the helper.
    pub boot: usize,
    pub boot_at: u64,
    /// Its discs, the helper's count (`index.rs`, RUY-1591).
    pub discs: usize,
    pub members: Vec<StagedMember>,
}

impl StagedEntry {
    /// Unpacked from an archive: the helper never read its signature, so it was chosen by its group
    /// by names (ADR-048 A25 point 3) and is filed by the mover's (A18 point 6).
    pub fn from_archive(&self) -> bool {
        !self.inner.is_empty()
    }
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

impl From<Problem> for Outcome {
    fn from(problem: Problem) -> Outcome {
        Outcome::Refused(problem)
    }
}

/// What a job did: per entry given, its outcome, in order; and the new ids (the `added` of
/// `EntriesChanged`, each set once).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Moved {
    pub outcomes: Vec<Outcome>,
    pub added: Vec<String>,
}

/// Step 1 of the module docs: the entry's form and its title (its group is [`decide`]'s). It,
/// [`decide`] and [`copy_set`] fail with what becomes of the entry.
fn check_form(e: &StagedEntry) -> Result<String, Outcome> {
    // The shape rules the index is read with (`entry_rules.rs`, RUY-1532); the mover adds its
    // own: a staged file is one member.
    let refs: Vec<MemberRef<'_>> = e
        .members
        .iter()
        .map(|m| (m.name.as_str(), m.sha1.as_str()))
        .collect();
    entry_rules::check_shape(&refs, e.primary, e.discs).map_err(|_| Problem::BadEntry)?;
    // The boot track is a file the descriptor names, as the primary is.
    entry_rules::check_shape(&refs, e.boot, e.discs).map_err(|_| Problem::BadEntry)?;
    entry_rules::check_members(&refs).map_err(|fault| match fault {
        EntryFault::NameTwice(_) => Problem::MemberNameTwice,
        _ => Problem::BadEntry,
    })?;
    let mut staged = HashSet::new();
    if !e.members.iter().all(|m| staged.insert(m.staged)) {
        return Err(Problem::BadEntry.into());
    }
    Ok(title_of(&e.members[0].name).ok_or(Problem::BadEntry)?)
}

/// The title of a new entry whose first member (a set's descriptor) is the file `first`: its stem, cut;
/// `None` when that is not fit to show.
pub(crate) fn title_of(first: &str) -> Option<String> {
    let title = cut(ruya_systems::title(first), MAX_TITLE);
    display_text(title, MAX_TITLE).then(|| title.to_owned())
}

/// The group the mover files an entry under (ADR-048 A18 point 6), and the group the import's
/// `systems` must take for it to be chosen.
struct Decision<'s> {
    /// A system id, or `""` (it needs one).
    system: &'s str,
    /// The row the player saw: `system`, or for an entry unpacked from an archive its group by
    /// names, `""` when only its bytes can tell or it needs a system (the helper never signs an
    /// archive member; ADR-048 A25 point 3).
    chosen_by: &'s str,
    /// The systems whose signatures all held (a conflict: `system` is then `""`).
    conflict: Vec<&'s str>,
}

/// The names an entry's group is decided by, the helper's rule (ADR-048 A26 point 2): the
/// descriptor that names its primary member, and that member's.
fn names(e: &StagedEntry) -> (&str, &str) {
    let all = e.members.iter().map(|m| m.name.as_str());
    let primary = &e.members[e.primary].name;
    (ruya_ids::disc_descriptor(all), primary)
}

/// The entry's group by its boot track's signature: `Systems::group_signed` over `src`, that member
/// (ADR-048 A29), the one call the decision and the confirm share.
fn sign<'s>(systems: &'s Systems, e: &StagedEntry, src: &mut dyn ReadAt) -> io::Result<Signed<'s>> {
    let (descriptor, primary) = names(e);
    let boot = Boot {
        name: &e.members[e.boot].name,
        at: e.boot_at,
    };
    systems.group_signed(descriptor, primary, boot, src)
}

/// Step 1's group (ADR-048 A16 point 3, A18 point 6 and A20 point 6): the staged boot track, opened
/// with the staged-file checks ([`open_staged`]) only when its signature is read, decides the
/// entry's system. An archive member whose name is Unchecked and whose bytes hold no signature is
/// [`Outcome::Dropped`] as not a game. Any other entry that is not a game is `not-a-game` (the
/// helper should have dropped it); a boot track that fails a check is that check's problem, one that
/// does not read `staged-unreadable`.
fn decide<'s, S: Staging>(
    systems: &'s Systems,
    e: &StagedEntry,
    staging: &mut S,
    helper_uid: u32,
    journal: &dyn Fn(&str),
) -> Result<Decision<'s>, Outcome> {
    let boot = &e.members[e.boot];
    let refused = std::cell::Cell::new(None);
    let mut src = OpenOnRead::new(|| {
        open_staged(staging, journal, boot, helper_uid).map_err(|p| {
            refused.set(Some(p));
            io::Error::other(p.code())
        })
    });
    let signed = sign(systems, e, &mut src);
    drop(src);
    // The group the helper gave an archive member, which it never reads.
    let (descriptor, primary) = names(e);
    let by_name = systems.group(descriptor, primary);
    let signed = signed.map_err(|err| {
        journal(&format!(
            "ruya-gamedata: import: staged file {} not read for its signature: {err}",
            boot.staged
        ));
        refused.get().unwrap_or(Problem::StagedUnreadable)
    })?;
    let system = match signed.group {
        Group::System(id) => id,
        Group::NeedsSystem => "",
        // `group_signed` never returns Unchecked; were it to, the entry is undecided, so no game.
        Group::NotAGame | Group::Unchecked => {
            return Err(if e.from_archive() && by_name == Group::Unchecked {
                Outcome::Dropped
            } else {
                Problem::NotAGame.into()
            });
        }
    };
    Ok(Decision {
        system,
        chosen_by: if e.from_archive() {
            by_name.id().unwrap_or_default()
        } else {
            system
        },
        conflict: signed.conflict,
    })
}

/// The staged files of an entry that will not be copied, removed.
fn unstage<S: Staging>(staging: &mut S, journal: &dyn Fn(&str), e: &StagedEntry) {
    for m in &e.members {
        remove_staged(staging, journal, m.staged);
    }
}

/// The outcomes of the job's copies of known entries, now that every other entry has its own
/// (ADR-048 A30 point 3): `duplicate` when a twin is in the collection, else the refusal of the
/// first twin.
fn judge_copies(outcomes: &mut [Outcome], known: &Known) {
    for (copies, twins) in known.copies() {
        let mut outcome = None;
        for twin in twins {
            match twin.map(|at| &outcomes[at]) {
                None | Some(Outcome::Filed(_)) => {
                    outcome = None;
                    break;
                }
                Some(refused) => outcome = outcome.or(Some(refused)),
            }
        }
        let outcome = outcome
            .cloned()
            .unwrap_or(Outcome::Refused(Problem::Duplicate));
        for at in copies {
            outcomes[*at] = outcome.clone();
        }
    }
}

/// Remove `<job>/<staged>`; a failure is only logged: the job's folder goes when the job ends, and
/// a file left there is only space until then.
fn remove_staged<S: Staging>(staging: &mut S, journal: &dyn Fn(&str), staged: u32) {
    if let Err(e) = staging.remove(staged) {
        journal(&format!(
            "ruya-gamedata: import: staged file {staged} not removed: {e}"
        ));
    }
}

/// Step 5's confirm (ADR-048 A18 point 6): the boot track's copy in the set folder, which no other
/// user can write, signs as the decided `system` again; another group is `signature-mismatch`.
fn confirm<C: CollectionFs>(
    fs: &mut C,
    set: &C::Set,
    systems: &Systems,
    e: &StagedEntry,
    system: &str,
    journal: &dyn Fn(&str),
) -> Result<(), Problem> {
    let name = &e.members[e.boot].name;
    let mut src = OpenOnRead::new(|| fs.open_member(set, name));
    let again = sign(systems, e, &mut src).map_err(|err| copy_failed(journal, name, &err))?;
    if again.group.id() == Some(system) {
        Ok(())
    } else {
        journal(&format!(
            "ruya-gamedata: import: the copy of staged file {} signs as {:?}, not {system:?}",
            e.members[e.boot].staged,
            again.group.id()
        ));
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

/// The headers a member of a new entry is hashed after (ADR-048 A37 point 1): a single file's under
/// every system's rule ([`header_of`]'s answer always among them), none for a set's.
fn headers_of(systems: &Systems, members: &[Member]) -> Vec<u32> {
    match members {
        // Below `ruya_systems::MAX_HEADER_MOD`: each fits.
        [one] => {
            let lens = systems.header_lens(one.size);
            lens.into_iter().map(|len| len as u32).collect()
        }
        _ => vec![0],
    }
}

/// A planned set: where it goes, the entry it becomes and the headers its members are hashed after.
/// The sizes both go by are the helper's, and [`open_staged`] and [`copy_member`] refuse a file of
/// any other.
struct Planned {
    at: usize,
    dir: String,
    entry: Entry,
    headers: Vec<u32>,
}

/// Copy `src` (at most `size + 1` bytes of it) to `dst`, hashing what is copied after the first
/// bytes each of `headers` counts, all in the one pass: the bytes copied and those readings, in the
/// order of `headers`.
pub(crate) fn copy_hashing(
    src: &mut dyn Read,
    dst: &mut dyn Write,
    size: u64,
    headers: &[u32],
) -> io::Result<(u64, Vec<Dump>)> {
    let mut src = src.take(size.saturating_add(1));
    let mut buf = vec![0u8; 256 * 1024];
    let mut shas: Vec<(u32, Sha1)> = headers.iter().map(|h| (*h, Sha1::new())).collect();
    let mut copied = 0u64;
    loop {
        let n = match src.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        };
        dst.write_all(&buf[..n])?;
        for (header, sha) in &mut shas {
            sha.update(after_header(&buf[..n], copied, u64::from(*header)));
        }
        copied += n as u64;
    }
    dst.flush()?;
    let hex = |sha: Sha1| {
        sha.finalize().iter().fold(String::new(), |mut s, b| {
            use std::fmt::Write as _;
            let _ = write!(s, "{b:02x}");
            s
        })
    };
    let dump = |(header, sha)| Dump {
        header,
        sha1: hex(sha),
    };
    Ok((copied, shas.into_iter().map(dump).collect()))
}

/// Why a step of the filing failed: /var is full, or anything else (the journal has it).
fn copy_failed(journal: &dyn Fn(&str), what: &str, e: &io::Error) -> Problem {
    journal(&format!("ruya-gamedata: import: {what}: {e}"));
    match e.kind() {
        io::ErrorKind::StorageFull => Problem::NoSpace,
        _ => Problem::CopyFailed,
    }
}

/// A staged member opened by the confined walk and checked on its handle (module docs, step 5):
/// a regular file, one link, the helper's user's, the size the helper gave. The decision's read
/// ([`decide`]) and the copy ([`copy_member`]) both open it here.
fn open_staged<S: Staging>(
    staging: &mut S,
    journal: &dyn Fn(&str),
    m: &StagedMember,
    helper_uid: u32,
) -> Result<S::File, Problem> {
    let (file, stat) = staging.open(m.staged).map_err(|e| {
        journal(&format!(
            "ruya-gamedata: import: staged file {}: {e}",
            m.staged
        ));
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

/// /var has `bytes` free above the reserve (module docs, step 5: the copy that writes them).
fn room_for<C: CollectionFs, S: Staging>(job: &Job<'_, C, S>, bytes: u64) -> bool {
    match (job.free_bytes)() {
        Ok(free) => free >= bytes.saturating_add(ROM_RESERVE_BYTES),
        Err(e) => {
            (job.journal)(&format!("ruya-gamedata: import: statvfs: {e}"));
            false
        }
    }
}

/// The first of `members`, those of the entry `p` not filed yet, into the open set folder, hashed
/// after each of its headers (module docs, step 5): those readings, the one after the entry's own
/// header checked against the helper's.
fn copy_member<C: CollectionFs, S: Staging>(
    job: &mut Job<'_, C, S>,
    set: &C::Set,
    (m, later): (&StagedMember, &[StagedMember]),
    p: &Planned,
) -> Result<Vec<Dump>, Problem> {
    let journal = job.journal;
    let mut file = open_staged(job.staging, journal, m, job.helper_uid)?;
    let mut out = job
        .fs
        .create(set, &m.name)
        .map_err(|e| copy_failed(journal, &m.name, &e))?;
    let shared = job
        .staging
        .share(&file, &out)
        .map_err(|e| copy_failed(journal, &m.name, &e))?;
    let copy = if shared {
        // The bytes filed, never the staged ones: those may change while they are read.
        job.fs
            .open_member(set, &m.name)
            .and_then(|mut filed| copy_hashing(&mut filed, &mut io::sink(), m.size, &p.headers))
    } else {
        let bytes = later
            .iter()
            .fold(m.size, |sum, m| sum.saturating_add(m.size));
        if !room_for(job, bytes) {
            return Err(Problem::NoSpace);
        }
        copy_hashing(&mut file, &mut out, m.size, &p.headers)
    };
    let (copied, dumps) = copy.map_err(|e| copy_failed(journal, &m.name, &e))?;
    if copied != m.size {
        return Err(Problem::StagedSize);
    }
    if !dumps
        .iter()
        .any(|d| d.header == p.entry.header() && d.sha1 == m.sha1)
    {
        return Err(Problem::HashMismatch);
    }
    job.fs
        .finish(out)
        .map_err(|e| copy_failed(journal, &m.name, &e))?;
    remove_staged(job.staging, journal, m.staged);
    Ok(dumps)
}

/// One set, planned as `p`, into `<dir>/<id>`, all of it or nothing, its boot track's copy signing as
/// its system before the folder is renamed in (module docs, step 5): its entry, a single file's with
/// the readings of the copy. After a failure nothing of it stays ([`clear_set`]).
fn copy_set<C: CollectionFs, S: Staging>(
    job: &mut Job<'_, C, S>,
    systems: &Systems,
    p: &Planned,
    staged: &StagedEntry,
    cleared: &mut Cleared,
) -> Result<Entry, Outcome> {
    let (dir, id) = (p.dir.as_str(), p.entry.id.as_str());
    let journal = job.journal;
    let set = match job.fs.start_set(dir, id) {
        Ok(set) => set,
        Err(e) => {
            clear_set(job, p, cleared);
            return Err(copy_failed(journal, &format!("{dir}/{id}"), &e).into());
        }
    };
    let mut copied = Ok(Vec::new());
    let mut members = staged.members.as_slice();
    while let [m, later @ ..] = members {
        members = later;
        copied = copy_member(job, &set, (m, later), p);
        if copied.is_err() {
            break;
        }
    }
    let done = copied
        .and_then(|dumps| {
            // A set's member has one reading, so a set gets no dumps.
            p.entry.with_dumps(dumps, systems).map_err(|why| {
                // The mover made them by the file's rules: a broken invariant.
                journal(&format!("ruya-gamedata: import: {dir}/{id}: {why}"));
                Problem::CopyFailed
            })
        })
        .and_then(|entry| {
            confirm(job.fs, &set, systems, staged, &entry.system, journal)?;
            job.fs
                .commit_set(set, dir, id)
                .map_err(|e| copy_failed(journal, &format!("{dir}/{id}"), &e))?;
            Ok(entry)
        });
    if done.is_err() {
        clear_set(job, p, cleared);
    }
    Ok(done?)
}

/// What became of the folders of the sets an import does not file.
#[derive(Default)]
struct Cleared {
    /// The system folders some were removed from: to be flushed before the plan forgets the sets.
    dirs: BTreeSet<String>,
    /// One is still there, or the removals are not flushed: `pending.json` is kept for a look or the next start.
    left: bool,
}

/// Remove whatever there is of the set planned as `p`, which the index does not name: its hidden folder, and its
/// folder, where it is once it was renamed, also when the flush after that failed.
fn clear_set<C: CollectionFs, S: Staging>(
    job: &mut Job<'_, C, S>,
    p: &Planned,
    cleared: &mut Cleared,
) {
    let (dir, id) = (p.dir.as_str(), p.entry.id.as_str());
    cleared.dirs.insert(dir.to_owned());
    for name in [&layout::temp_set_name(id), id] {
        if let Err(e) = job.fs.remove_set(dir, name) {
            (job.journal)(&format!(
                "ruya-gamedata: import: {dir}/{name} not removed: {e}"
            ));
            cleared.left = true;
        }
    }
}

/// Draw an id no entry has (`ID_DRAWS` tries).
fn new_id(
    random: &mut dyn FnMut() -> io::Result<[u8; ENTRY_ID_BYTES]>,
    known: &Known,
    journal: &dyn Fn(&str),
) -> Result<String, Status> {
    for _ in 0..ID_DRAWS {
        let bytes = random().map_err(|e| {
            journal(&format!(
                "ruya-gamedata: import: no random bytes for an entry id: {e}"
            ));
            Status::Failed
        })?;
        let id = ruya_ids::entry_id_from(bytes);
        if !known.has_id(&id) {
            return Ok(id);
        }
    }
    journal(&format!(
        "ruya-gamedata: import: {ID_DRAWS} entry ids drawn were all taken"
    ));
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
    // The sets an earlier job or the start-up sweep kept for a look or the next start stay named.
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
            let decision = decide(&systems, e, job.staging, job.helper_uid, job.journal)?;
            if !job.wanted.takes(decision.chosen_by) {
                return Err(Problem::NotChosen.into());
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
            Ok((system, title, members, decision.conflict))
        });
        let (system, title, members, conflict) = match entry {
            Ok(parts) => parts,
            Err(outcome) => {
                if outcome == Outcome::Dropped {
                    // ADR-048 A20 point 6: the journal is told; no problem.
                    unstage(job.staging, job.journal, e);
                    (job.journal)(&format!("ruya-gamedata: import: entry {at}: not-a-game"));
                }
                outcomes[at] = outcome;
                continue;
            }
        };
        if known.is_copy(&system, &members, at) {
            // Removed before anything is copied: staging and collection share the disk (A30.4).
            // Its outcome is judged once its twins have theirs (`judge_copies`).
            unstage(job.staging, job.journal, e);
            continue;
        }
        let id = new_id(job.random, &known, job.journal)?;
        let headers = headers_of(&systems, &members);
        let shape = Shape {
            primary: e.primary,
            discs: e.discs,
            header: header_of(&systems, &system, &members),
        };
        let entry = match Entry::new(id, system, title, shape, members, job.added, &systems) {
            Ok(entry) => entry,
            Err(why) => {
                (job.journal)(&format!("ruya-gamedata: import: entry {at}: {why}"));
                outcomes[at] = Outcome::Refused(Problem::BadEntry);
                continue;
            }
        };
        if !conflict.is_empty() {
            // ADR-048 A18 point 2: no problem, no refusal; the entry stays "". Journalled only for
            // an entry that goes on, never for one refused above.
            (job.journal)(&format!(
                "ruya-gamedata: import: entry {at}: signature-conflict {}",
                conflict.join(" ")
            ));
        }
        known.plan(&entry, at);
        let dir = layout::system_dir(&systems, &entry.system)
            .map_err(|_| Status::Failed)?
            .to_owned();
        planned.push(Planned {
            at,
            dir,
            entry,
            headers,
        });
    }
    let own: Vec<PendingSet> = planned
        .iter()
        .map(|p| PendingSet {
            dir: p.dir.clone(),
            id: p.entry.id.clone(),
            from: None,
            location: None,
        })
        .collect();
    if !own.is_empty() {
        plan.write(collection, &mut *job.store, &own).map_err(|e| {
            (job.journal)(&format!(
                "ruya-gamedata: import: {PENDING_FILE} not written, nothing copied: {e}"
            ));
            Status::Failed
        })?;
    }
    let mut placed: Vec<Planned> = Vec::new();
    let mut cleared = Cleared::default();
    for mut p in planned {
        let staged = &entries[p.at];
        let len = p.entry.encoded_len(&p.headers);
        let done = if index_len.saturating_add(len) > job.index_cap {
            Err(Problem::IndexFull.into())
        } else {
            copy_set(job, &systems, &p, staged, &mut cleared)
        };
        match done {
            Ok(entry) => {
                index_len += len;
                p.entry = entry;
                placed.push(p);
            }
            Err(outcome) => outcomes[p.at] = outcome,
        }
    }
    let mut added = Vec::new();
    if !placed.is_empty() {
        let change = Change {
            added: placed.iter().map(|p| p.entry.clone()).collect(),
            ..Change::default()
        };
        match collection.write(change, &mut *job.store) {
            IndexWrite::Written => {
                for p in &placed {
                    outcomes[p.at] = Outcome::Filed(p.entry.id.clone());
                    added.push(p.entry.id.clone());
                }
            }
            IndexWrite::Unknown(why) => {
                // index.json may name the sets: nothing is removed and pending.json keeps them, so
                // the look after the next good write, or the next start, keeps the listed ones and
                // removes the others.
                (job.journal)(&format!(
                    "ruya-gamedata: import: {why}; the job's sets are left as they are for now"
                ));
                for p in &placed {
                    outcomes[p.at] = Outcome::Refused(Problem::IndexFailed);
                }
                cleared.left = true;
            }
            IndexWrite::NotWritten(why) => {
                (job.journal)(&format!(
                    "ruya-gamedata: import: {why}; the job's sets are removed"
                ));
                for p in &placed {
                    outcomes[p.at] = Outcome::Refused(Problem::IndexFailed);
                    clear_set(job, p, &mut cleared);
                }
            }
        }
    }
    judge_copies(&mut outcomes, &known);
    // A folder a failure left stays named in pending.json: a look, or the next start, removes it. So does a
    // removal that is not flushed, or a folder a power cut brought back would stay for ever.
    if !cleared.dirs.is_empty() && !cleared.left {
        let dirs = cleared.dirs.iter().map(String::as_str).collect();
        if let Err(e) = job.fs.flush_moves(&dirs) {
            (job.journal)(&format!(
                "ruya-gamedata: import: not flushed, the plan stays: {e}"
            ));
            cleared.left = true;
        }
    }
    if cleared.left {
        collection.settle_inside_soon();
    } else if !own.is_empty() {
        plan.end(collection, &mut *job.store);
    }
    Ok(Moved { outcomes, added })
}

/// The mover's tests; their fakes are in `testsupport.rs`.
#[cfg(test)]
mod tests {
    use super::*;
    use crate::collection::Collection;
    use crate::fsio::{free_bytes, CollectionDir, StagedStat, StateDir};
    use crate::index::{Index, INDEX_FILE, MAX_INDEX, MAX_MEMBERS};
    use crate::layout::NEEDS_SYSTEM_DIR;
    use crate::pending::{pending_text, sweep, sweep_staging, Swept};
    use crate::testsupport::{
        chd, id, image_systems, ok, problems, sha1_of, systems, FakeStage, Share, World, ADDED,
        HELPER,
    };
    #[cfg(target_os = "linux")]
    use std::path::PathBuf;

    /// ADR-048 A21 point 2, A21.7 points 2, 4 and 5: every code of the mover has its reason, the
    /// helper's reasons and the mover's together are the one word list, and a code both have
    /// (a job's record keeps the code alone) would mean the same reason from either; since A30 none is.
    #[test]
    fn the_helpers_and_the_movers_reasons_are_the_one_list() {
        use ruya_romimport_wire::problem::{Problem as HelperProblem, REASONS};
        let of = |reason: &str| -> Vec<&str> {
            Problem::ALL
                .iter()
                .filter(|p| p.reason() == reason)
                .map(|p| p.code())
                .collect()
        };
        assert_eq!(of("duplicate"), ["duplicate"]);
        assert_eq!(of("no-space"), ["index-full", "no-space"]);
        assert_eq!(
            of("damaged"),
            ["staged-size", "hash-mismatch", "signature-mismatch"]
        );
        assert_eq!(
            of("failed"),
            [
                "bad-entry",
                "member-name-twice",
                "not-a-game",
                "not-chosen",
                "staged-unreadable",
                "staged-not-file",
                "staged-links",
                "staged-owner",
                "copy-failed",
                "index-failed"
            ]
        );
        let codes: HashSet<&str> = Problem::ALL.iter().map(|p| p.code()).collect();
        assert_eq!(codes.len(), Problem::ALL.len(), "a code is written twice");

        let helpers = HelperProblem::ALL.iter().map(|p| p.reason());
        let given: HashSet<&str> = helpers
            .chain(Problem::ALL.iter().map(|p| p.reason()))
            .collect();
        assert_eq!(given, REASONS.iter().copied().collect());

        let mut both = Vec::new();
        for p in Problem::ALL {
            if let Some(h) = HelperProblem::ALL.iter().find(|h| h.as_str() == p.code()) {
                assert_eq!(h.reason(), p.reason(), "{}", p.code());
                both.push(p.code());
            }
        }
        assert!(both.is_empty(), "{both:?}");
    }

    /// ADR-048 A21 point 4: where an entry was on the drive is for the list of a job's problems
    /// only. Filed, refused or dropped, no journal line, not the index and not `pending.json`
    /// name it.
    #[test]
    fn an_entrys_place_on_the_drive_is_never_journalled_or_written() {
        let mut w = World::with_systems(image_systems());
        let filed = w.stage.packed("Game.nes", b"rom");
        let dropped = w.stage.packed("boot.bin", b"no signature");
        let gone = w.stage.packed("Gone.nes", b"gone");
        w.stage.files.remove(&gone.members[0].staged);
        let entries = [filed, dropped, gone].map(|e| StagedEntry {
            path: "secret-folder/Pack.zip".into(),
            inner: format!("secret-folder/{}", e.inner),
            ..e
        });
        let moved = w.run(&entries).unwrap();
        assert_eq!(problems(&moved), ["ok", "dropped", "staged-unreadable"]);
        let journal = w.journal.lock().unwrap().join("\n");
        assert!(journal.contains("not-a-game"), "{journal}");
        assert!(!journal.contains("secret-folder"), "{journal}");
        let index = std::fs::read_to_string(w.state.path().join(INDEX_FILE)).unwrap();
        assert!(index.contains("Game.nes"), "{index}");
        assert!(!index.contains("secret-folder"), "{index}");
        let plans = w.store.pending_writes.join("\n");
        assert!(
            plans.contains(&moved.added[0]),
            "the plan was written: {plans}"
        );
        assert!(!plans.contains("secret-folder"), "{plans}");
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

    /// A set that is in its place when its flush fails is not filed, and its folder goes too. The removal is
    /// flushed before the plan forgets it; when that fails the plan stays, and a look is asked for that ends it.
    #[test]
    fn a_set_whose_flush_fails_leaves_nothing() {
        for is_flushed in [true, false] {
            let mut w = World::new();
            let set = w.stage.entry(0, &[("A.nes", b"one")]);
            w.fs.commit_fails = true;
            if !is_flushed {
                w.fs.fail_next_flush(1);
            }
            assert_eq!(problems(&w.run(&[set]).unwrap()), ["copy-failed"]);
            assert_eq!(w.tree(), ["nes"]);
            assert_eq!(w.fs.flushes, 1);
            assert_eq!(w.pending().is_empty(), is_flushed);
            let shared = std::sync::Arc::clone(&w.collection);
            crate::pending::settle_left(&shared, &mut w.fs, &mut w.store);
            assert!(w.pending().is_empty());
        }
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
            location: None,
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
        assert_eq!(
            *w.journal.lock().unwrap(),
            ["ruya-gamedata: import: staged file 1: entity not found"]
        );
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
        World::with_systems(image_systems())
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

    /// ADR-048 A27: the header's bytes are outside the check (the changed dump byte is the test
    /// above): a file with one changed header byte is imported, and copied as staged.
    #[test]
    fn a_headered_smc_whose_header_changed_is_imported() {
        let (body, file) = dump_and_headered();
        let mut w = image_world();
        let e = staged_as(&mut w, "Game.smc", &file, &body);
        w.stage.files.get_mut(&1).unwrap().0[0] ^= 1;
        let moved = w.run(&[e]).unwrap();
        assert_eq!(problems(&moved), ["ok"]);
        let copied = std::fs::read(w.path(&format!("snes/{}/Game.smc", moved.added[0]))).unwrap();
        assert_eq!(copied[0], file[0] ^ 1);
    }

    /// The `dumps` of the one entry of the written index, as (header, sha1); `None` without.
    fn dumps_written(w: &World) -> Option<Vec<(u64, String)>> {
        let text = std::fs::read_to_string(w.state.path().join(INDEX_FILE)).unwrap();
        let doc: serde_json::Value = serde_json::from_str(&text).unwrap();
        let entries = doc["entries"].as_array().unwrap();
        assert_eq!(entries.len(), 1);
        let dump = |d: &serde_json::Value| {
            let sha1 = d["sha1"].as_str().unwrap().to_owned();
            (d["header"].as_u64().unwrap(), sha1)
        };
        let dumps = entries[0].get("dumps")?.as_array().unwrap();
        Some(dumps.iter().map(dump).collect())
    }

    /// ADR-048 A37 points 1 and 2: the one copy pass hashes a file after every header a system's
    /// rule finds for its size, whichever its own system is; a file on no grid and a set have one
    /// reading and no `dumps`. No record and no journal line has them.
    #[test]
    fn a_file_is_hashed_under_every_header_rule_in_the_one_copy() {
        let (_, file) = dump_and_headered();
        let read = |header: usize| (header as u64, sha1_of(&file[header..]));
        let mut w = image_world();
        let smc = staged_as(&mut w, "Game.smc", &file, &file[512..]);
        let moved = w.run(std::slice::from_ref(&smc)).unwrap();
        assert_eq!(problems(&moved), ["ok"]);
        assert_eq!(dumps_written(&w), Some(vec![read(0), read(512)]));
        assert_eq!(w.stage.opens[&smc.members[0].staged], 1, "one pass");
        assert_eq!(w.fs.opens, 0);
        {
            let c = w.collection.read().unwrap();
            let e = c.index().unwrap().get(&moved.added[0]).unwrap();
            let served = format!(
                "{:?} {:?}",
                crate::dbus::entry_record(
                    e,
                    &crate::art::Tokens::default(),
                    crate::locations::Reach::Here,
                ),
                crate::dbus::manage_record(
                    e,
                    &crate::art::Tokens::default(),
                    crate::locations::Reach::Here,
                )
            );
            assert!(served.contains(&read(512).1), "{served}");
            assert!(!served.contains(&read(0).1), "{served}");
            assert!(!served.contains("dumps"), "{served}");
        }
        assert!(!w.journal.lock().unwrap().join("").contains(&read(0).1));

        // A file of a system without a rule has them too: it may be filed under another later.
        let mut w = image_world();
        let gb = w.stage.entry(0, &[("Game.gb", &file)]);
        assert_eq!(problems(&w.run(&[gb]).unwrap()), ["ok"]);
        assert_eq!(dumps_written(&w), Some(vec![read(0), read(512)]));

        for (name, len) in [("Game.gb", 1024), ("Game.sfc", 1024), ("Game.nes", 1000)] {
            let mut w = image_world();
            let off = w.stage.entry(0, &[(name, &file[..len])]);
            assert_eq!(problems(&w.run(&[off]).unwrap()), ["ok"]);
            assert_eq!(dumps_written(&w), None, "{name} of {len} bytes");
        }
        let mut w = image_world();
        let set = w
            .stage
            .entry(1, &[("Game.m3u", b"Game.sfc\n"), ("Game.sfc", &file)]);
        assert_eq!(problems(&w.run(&[set]).unwrap()), ["ok"]);
        assert_eq!(dumps_written(&w), None, "a set");
    }

    /// The cap is checked before the copy with the readings the copy will add (A37 point 2).
    #[test]
    fn the_index_cap_counts_the_readings() {
        let (_, file) = dump_and_headered();
        let run = |cap: Option<u64>| {
            let mut w = image_world();
            w.index_cap = cap.unwrap_or(w.index_cap);
            let smc = staged_as(&mut w, "Game.smc", &file, &file[512..]);
            let moved = w.run(&[smc]).unwrap();
            let len = std::fs::metadata(w.state.path().join(INDEX_FILE)).map(|m| m.len());
            (problems(&moved), len.unwrap_or(0), w.stage.opens.len())
        };
        let (_, len, _) = run(None);
        // The comma counted for an entry that is the first.
        assert_eq!(run(Some(len + 1)), (vec!["ok"], len, 1));
        assert_eq!(run(Some(len)), (vec!["index-full"], 0, 0));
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
        let systems = image_systems();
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
            let (_, dumps) =
                copy_hashing(&mut &file[..], &mut io::sink(), len as u64, &[at]).unwrap();
            let sha1 = dumps[0].sha1.clone();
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

    /// ADR-048 A42 point 6: a set on a drive that is away is known: the same dump is a duplicate, not
    /// a second copy, and an import leaves the entry at its location.
    #[test]
    fn a_game_on_an_absent_drive_is_a_duplicate() {
        let (mut w, set, one) = crate::testsupport::planted();
        w.on_a_drive(&[&set, &one]);
        let again = w.stage.entry(0, &[("Game.nes", b"rom")]);
        let new = w.stage.entry(0, &[("New.nes", b"new")]);
        w.draws = vec![[9; ENTRY_ID_BYTES]];
        assert_eq!(
            problems(&w.run(&[again, new]).unwrap()),
            ["duplicate", "ok"]
        );
        let index = w.reread();
        assert_eq!(index.all().len(), 3);
        assert_eq!(index.places().len(), 1);
        for (id, place) in [(&set, true), (&one, true), (&id(9), false)] {
            assert_eq!(index.get(id).unwrap().place().is_some(), place, "{id}");
        }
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

    /// ADR-048 A30 point 4: a duplicate's staged files are gone before the first copy starts, of the
    /// collection's twin and of this job's.
    #[test]
    fn a_duplicates_staged_files_are_removed_before_anything_is_copied() {
        let mut w = World::new();
        let old = w.stage.entry(0, &[("Old.nes", b"old")]);
        assert_eq!(problems(&w.run(&[old]).unwrap()), ["ok"]);
        let game = w.stage.entry(0, &[("Game.nes", b"rom")]);
        let set: [(&str, &[u8]); 2] = [("A.cue", b"cue"), ("A.bin", b"bin")];
        let first = w.stage.entry(1, &set);
        let copies = [
            w.stage.entry(1, &set),
            w.stage.entry(0, &[("Copy.nes", b"rom")]),
            w.stage.entry(0, &[("Old copy.nes", b"old")]),
        ];
        let staged: Vec<u32> = copies
            .iter()
            .flat_map(|e| e.members.iter().map(|m| m.staged))
            .collect();
        // The process dies at the first member the job copies.
        w.fs.die_at = Some(2);
        let [a, b, c] = copies;
        let entries = [first, game, a, b, c];
        let died = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| w.run(&entries)));
        assert!(died.is_err());
        assert_eq!(w.stage.removed[1..], staged, "after the first job's one");
        assert_eq!(w.stage.files.len(), 3, "the set's two and the game");
    }

    /// ADR-048 A28 point 3: a disc of a known set is a duplicate, as a CHD and as a cue or gdi with
    /// its tracks. The whole set after its disc 1 is not: both stay. And two games that share one
    /// track are two games.
    #[test]
    fn a_disc_of_a_known_set_is_a_duplicate_and_a_set_after_its_disc_is_not() {
        let (one, two) = (chd(b"one"), chd(b"two"));
        type Disc<'a> = &'a [(&'a str, &'a [u8])];
        let chds: [Disc; 2] = [&[("1.chd", &one)], &[("2.chd", &two)]];
        let cues: [Disc; 2] = [
            &[("1.cue", b"cue 1"), ("1.bin", b"data 1"), ("1b.bin", b"cd")],
            &[("2.cue", b"cue 2"), ("2.bin", b"data 2"), ("2b.bin", b"cd")],
        ];
        let gdis: [Disc; 2] = [
            &[("1.gdi", b"gdi 1"), ("1-3.bin", b"data 1")],
            &[("2.gdi", b"gdi 2"), ("2-3.bin", b"data 2")],
        ];
        for discs in [chds, cues, gdis] {
            let playlist: Disc = &[("Game.m3u", b"the discs")];
            let full = [playlist, discs[0], discs[1]].concat();
            // A disc's primary: a CHD itself, a cue's or gdi's first track.
            let primary = usize::from(discs[0].len() > 1);
            let set = |w: &mut World| {
                let mut e = w.stage.entry(1 + primary, &full);
                e.discs = 2;
                e
            };
            let disc = |w: &mut World, n: usize| w.stage.entry(primary, discs[n]);
            let what = discs[0][0].0;

            let mut w = World::new();
            let known = set(&mut w);
            assert_eq!(problems(&w.run(&[known]).unwrap()), ["ok"], "{what}");
            let loose = [disc(&mut w, 0), disc(&mut w, 1)];
            assert_eq!(
                problems(&w.run(&loose).unwrap()),
                ["duplicate"; 2],
                "{what}"
            );
            assert_eq!(w.reread().len(), 1, "{what}");

            let mut w = World::new();
            let first = disc(&mut w, 0);
            assert_eq!(problems(&w.run(&[first]).unwrap()), ["ok"], "{what}");
            let full = set(&mut w);
            assert_eq!(problems(&w.run(&[full]).unwrap()), ["ok"], "{what}");
            assert_eq!(w.reread().len(), 2, "{what}: both stay");
        }
        // The cues' second track is the same: without a set that has both, they are two games.
        let mut w = World::new();
        let games = cues.map(|d| w.stage.entry(1, d));
        assert_eq!(problems(&w.run(&games).unwrap()), ["ok"; 2]);
    }

    /// A30 point 3: `duplicate` is said only of a game that is in the collection when the job ends.
    /// A copy of an entry this job could not file has that entry's refusal.
    #[test]
    fn a_copy_of_an_entry_that_failed_has_its_refusal() {
        let twice = |w: &mut World| {
            [
                w.stage.entry(0, &[("Game.nes", b"rom")]),
                w.stage.entry(0, &[("Again.nes", b"rom")]),
                w.stage.entry(0, &[("Other.nes", b"other")]),
            ]
        };
        let mut w = World::new();
        let entries = twice(&mut w);
        w.free = ROM_RESERVE_BYTES;
        let moved = w.run(&entries).unwrap();
        assert_eq!(problems(&moved), ["no-space"; 3]);

        let mut w = World::new();
        let entries = twice(&mut w);
        w.fs.fail_at = Some(1);
        let moved = w.run(&entries).unwrap();
        assert_eq!(problems(&moved), ["copy-failed", "copy-failed", "ok"]);

        for unknown in [false, true] {
            let mut w = World::new();
            let entries = twice(&mut w);
            w.store.index_fails = !unknown;
            w.store.index_flush_fails = unknown;
            w.store.index_unreadable = unknown;
            let moved = w.run(&entries).unwrap();
            assert_eq!(problems(&moved), ["index-failed"; 3], "unknown: {unknown}");
            assert_eq!(moved.added, Vec::<String>::new());
        }

        // In the collection already: a duplicate whatever becomes of the job.
        let mut w = World::new();
        let [game, again, other] = twice(&mut w);
        assert_eq!(problems(&w.run(&[game]).unwrap()), ["ok"]);
        w.free = ROM_RESERVE_BYTES;
        assert_eq!(
            problems(&w.run(&[other, again]).unwrap()),
            ["no-space", "duplicate"]
        );
    }

    /// A copy with several twins in the job is a duplicate when any of them is filed, else it has
    /// the first one's refusal.
    #[test]
    fn a_copy_with_one_filed_twin_is_a_duplicate() {
        for (two_is_filed, outcomes) in [
            (true, ["copy-failed", "ok", "duplicate"]),
            (false, ["copy-failed", "staged-links", "copy-failed"]),
        ] {
            let mut w = World::new();
            let one = w
                .stage
                .entry(1, &[("One.cue", b"1"), ("One.bin", b"track")]);
            let two = w
                .stage
                .entry(1, &[("Two.cue", b"2"), ("Two.bin", b"track")]);
            // Both sets need a system, so either is a twin of a file of any system they hold.
            let loose = w.stage.entry(0, &[("Loose.nes", b"track")]);
            w.fs.fail_at = Some(1);
            if !two_is_filed {
                let cue = two.members[0].staged;
                w.stage.files.get_mut(&cue).unwrap().1.links = 2;
            }
            let moved = w.run(&[one, two, loose]).unwrap();
            assert_eq!(problems(&moved), outcomes);
        }
    }

    /// A30 point 2: an entry refused while planning is not known, so its copy is judged on its own.
    #[test]
    fn a_copy_of_an_entry_refused_while_planning_is_judged_on_its_own() {
        let mut w = World::new();
        let mut bad = w.stage.entry(0, &[("Game.nes", b"rom")]);
        bad.discs = 2;
        let good = w.stage.entry(0, &[("Again.nes", b"rom")]);
        assert_eq!(problems(&w.run(&[bad, good]).unwrap()), ["bad-entry", "ok"]);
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

    /// A11 point 5: /var keeps 2 GiB free; where the file system shares no blocks, a set is copied
    /// only when its bytes fit above it.
    #[test]
    fn the_reserve_on_var_is_kept() {
        let mut w = World::new();
        let set = w.stage.entry(1, &[("A.cue", b"cue"), ("A.bin", b"bin!")]);
        w.free = ROM_RESERVE_BYTES + 7 - 1;
        let set = [set];
        assert_eq!(problems(&w.run(&set).unwrap()), ["no-space"]);
        assert_eq!(w.tree(), [NEEDS_SYSTEM_DIR], "no half set");
        w.free = ROM_RESERVE_BYTES + 7;
        assert_eq!(problems(&w.run(&set).unwrap()), ["ok"]);
    }

    /// RUY-2204: a file system with reflinks files a set without room for a second copy; the hash and
    /// the readings are those of the filed file.
    #[test]
    fn a_shared_copy_needs_no_room() {
        let mut w = World::new();
        w.stage.shares = Some(<[u8]>::to_vec);
        w.free = 0;
        let set = w.stage.entry(1, &[("A.cue", b"cue"), ("A.bin", b"bin!")]);
        let moved = w.run(&[set]).unwrap();
        let id = &ok(&moved)[0];
        let index = w.reread();
        assert_eq!(index.get(id).unwrap().primary().sha1, sha1_of(b"bin!"));
        let file = w.path(&format!("{NEEDS_SYSTEM_DIR}/{id}/A.bin"));
        assert_eq!(std::fs::read(file).unwrap(), b"bin!");
        assert!(w.stage.files.is_empty(), "the staged files are gone");
    }

    /// A clone takes a little room too (its own metadata): a full disk is named, as for a copy, and
    /// nothing of the set stays.
    #[test]
    fn a_clone_that_finds_the_disk_full_is_no_space() {
        for (kind, code) in [
            (io::ErrorKind::StorageFull, "no-space"),
            (io::ErrorKind::PermissionDenied, "copy-failed"),
        ] {
            let mut w = World::new();
            w.stage.share_fails = Some(kind);
            let set = w.stage.entry(0, &[("A.nes", b"rom")]);
            assert_eq!(problems(&w.run(&[set]).unwrap()), [code]);
            assert_eq!(w.tree(), ["nes"]);
        }
    }

    /// The room a copy needs is asked again for what is left of the set, never for the whole.
    #[test]
    fn a_written_copy_needs_room_for_what_is_left_of_the_set() {
        let mut w = World::new();
        let set = w.stage.entry(1, &[("A.cue", b"cue"), ("A.bin", b"bin!")]);
        // 7 bytes before the first member, 4 before the second.
        let asked = std::cell::RefCell::new(vec![4u64, 7]);
        let free = || Ok(ROM_RESERVE_BYTES + asked.borrow_mut().pop().unwrap());
        assert_eq!(problems(&w.run_with_free(&[set], &free).unwrap()), ["ok"]);
        assert!(asked.borrow().is_empty(), "one statvfs a member");
    }

    /// What a shared copy got is what is judged: a staged file that changed between the checks and
    /// the reflink ends as it does when its bytes are read.
    #[test]
    fn a_staged_file_that_changed_before_it_was_shared_is_refused() {
        let cases: [(&str, Share); 3] = [
            ("staged-size", |b| [b, b"!"].concat()),
            ("staged-size", |b| b[1..].to_vec()),
            ("hash-mismatch", |b| b.iter().rev().copied().collect()),
        ];
        for (want, share) in cases {
            let mut w = World::new();
            w.stage.shares = Some(share);
            let game = w.stage.entry(0, &[("A.nes", b"rom")]);
            assert_eq!(problems(&w.run(&[game]).unwrap()), [want]);
            assert_eq!(w.tree(), ["nes"], "{want}: no half set");
        }
    }

    /// A staging folder on the disk whose writer still holds each file open, and writes over it just
    /// before or just after the mover shares it.
    struct HeldOpen {
        dir: std::path::PathBuf,
        /// The handle the file was written with, never closed.
        writer: std::fs::File,
        before: bool,
        shared: Option<bool>,
    }

    impl Staging for HeldOpen {
        type File = std::fs::File;
        fn open(&mut self, staged: u32) -> io::Result<(std::fs::File, StagedStat)> {
            let file = std::fs::File::open(self.dir.join(staged.to_string()))?;
            let size = file.metadata()?.len();
            let stat = StagedStat {
                regular: true,
                links: 1,
                uid: HELPER,
                size,
            };
            Ok((file, stat))
        }
        fn share(&mut self, from: &std::fs::File, to: &std::fs::File) -> io::Result<bool> {
            if self.before {
                self.writer.write_all(b"NEW")?;
            }
            let shared = ruya_fs::share_bytes(from, to)?;
            if !self.before {
                self.writer.write_all(b"NEW")?;
            }
            self.shared = Some(shared);
            Ok(shared)
        }
        fn remove(&mut self, staged: u32) -> io::Result<()> {
            std::fs::remove_file(self.dir.join(staged.to_string()))
        }
    }

    /// A writer that kept its handle open cannot change what is filed (ADR-048 A11 point 4): after
    /// the reflink the filed bytes and their hash are the old ones; before it, or where the bytes are
    /// written after it, the set is refused. On a file system with reflinks (`TMPDIR` on one; then
    /// `RUYA_TEST_REFLINK=1` says that it must be) this is the proof of the first.
    #[test]
    fn a_writer_with_the_staged_file_open_changes_nothing_filed() {
        for before in [true, false] {
            let w = World::new();
            let staging = tempfile::tempdir().unwrap();
            let bytes = [b"rom".as_slice(), &[7; 300_000]].concat();
            let mut writer = std::fs::File::create(staging.path().join("1")).unwrap();
            writer.write_all(&bytes).unwrap();
            io::Seek::rewind(&mut writer).unwrap();
            let mut held = HeldOpen {
                dir: staging.path().to_owned(),
                writer,
                before,
                shared: None,
            };
            let game = FakeStage::default().entry(0, &[("A.nes", &bytes)]);
            let mut job = Job {
                fs: &mut CollectionDir::open(w.coll.path()).unwrap(),
                staging: &mut held,
                store: &mut StateDir::open(w.state.path()).unwrap(),
                helper_uid: HELPER,
                free_bytes: &|| Ok(u64::MAX),
                random: &mut || Ok([1; ENTRY_ID_BYTES]),
                index_cap: MAX_INDEX,
                added: ADDED,
                wanted: &Wanted::Every,
                journal: &|_| {},
            };
            let moved = import(&w.collection, &mut job, &[game]).unwrap();
            let shared = held.shared.unwrap();
            if std::env::var_os("RUYA_TEST_REFLINK").is_some() {
                assert!(shared, "TMPDIR is on a file system with reflinks");
            }
            if before || !shared {
                assert_eq!(problems(&moved), ["hash-mismatch"], "before: {before}");
                assert_eq!(w.tree(), ["nes"]);
                continue;
            }
            assert_eq!(problems(&moved), ["ok"]);
            let filed = std::fs::read(w.path(&format!("nes/{}/A.nes", id(1)))).unwrap();
            assert!(filed == bytes, "the filed bytes are the old ones");
            let index = w.reread();
            assert_eq!(index.get(&id(1)).unwrap().primary().sha1, sha1_of(&bytes));
        }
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
        assert_eq!(
            *w.journal.lock().unwrap(),
            ["ruya-gamedata: import: the index was not written: read-only; the job's sets are removed"]
        );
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
            location: None,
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
        fn share(&mut self, from: &Self::File, to: &std::fs::File) -> io::Result<bool> {
            self.inner.share(from, to)
        }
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

    /// Review r1: an index write that reports an error after its rename is read back. The new index
    /// in place, which may not outlast a power cut (RUY-2237), and no answer both leave the sets and the plan to
    /// the next start, which keeps every set the file names and removes the others.
    #[test]
    fn an_index_write_that_errs_after_its_rename_is_read_back() {
        for (unreadable, lost) in [(false, false), (false, true), (true, false)] {
            let what = format!("unreadable: {unreadable}, lost: {lost}");
            let mut w = World::new();
            let a = w.stage.entry(0, &[("A.nes", b"a")]);
            assert_eq!(problems(&w.run(&[a]).unwrap()), ["ok"]);
            let old = w.store.read_index().unwrap().unwrap();
            w.store.index_flush_fails = true;
            w.store.index_unreadable = unreadable;
            let b = w.stage.entry(0, &[("B.nes", b"b")]);
            let moved = w.run(&[b]).unwrap();
            assert_eq!(problems(&moved), ["index-failed"], "{what}");
            assert!(moved.added.is_empty());
            let b_dir = format!("nes/{}", id(2));
            assert!(
                w.tree().contains(&b_dir),
                "not removed while the file may name it"
            );
            assert_eq!(w.pending().len(), 1);
            w.store.index_flush_fails = false;
            w.store.index_unreadable = false;
            if lost {
                w.store.write_index(&old).unwrap();
            }
            let swept = w.restart();
            assert_eq!((swept.named, swept.unlisted), (1, usize::from(lost)));
            assert_eq!(w.tree().contains(&b_dir), !lost, "{what}");
            assert_eq!(w.reread().len(), if lost { 1 } else { 2 });
            assert!(w.pending().is_empty());
        }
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
        let mut w = World::with_systems(image_systems());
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
        let mut w = World::with_systems(image_systems());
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

    /// A18 point 6 and A25 point 3: a disc image unpacked from an archive was the scan's `""` row
    /// (the helper never signs an archive member), so `""` chooses it, and it is filed under its
    /// signature; `xbox` does not choose it.
    #[test]
    fn an_archive_entry_is_chosen_as_empty_and_filed_by_its_signature() {
        let mut w = World::with_systems(image_systems());
        w.wanted = Wanted::Only(vec!["xbox".into()]);
        let packed = w.stage.packed("Packed.iso", &xbox_disc("packed"));
        assert_eq!(problems(&w.run(&[packed]).unwrap()), ["not-chosen"]);
        w.wanted = Wanted::Only(vec![String::new()]);
        let packed = w.stage.packed("Packed.iso", &xbox_disc("packed"));
        let plain = w.stage.packed("Plain.chd", &chd(b"no signature"));
        assert_eq!(problems(&w.run(&[packed, plain]).unwrap()), ["ok", "ok"]);
        assert_eq!(
            filed(&w),
            pairs(&[("", "Plain.chd"), ("xbox", "Packed.iso")])
        );
    }

    /// ADR-048 A25 point 3 (RUY-2060): an archive's entry is chosen by the row the player saw, its
    /// group by names: a zipped cartridge by its system, not by the `""` row.
    #[test]
    fn an_archive_cartridge_is_chosen_by_the_system_its_name_gives() {
        let mut w = World::new();
        w.wanted = Wanted::Only(vec![String::new()]);
        let packed = w.stage.packed("Zelda.nes", b"rom");
        assert_eq!(problems(&w.run(&[packed]).unwrap()), ["not-chosen"]);
        w.wanted = Wanted::Only(vec!["nes".into()]);
        let packed = w.stage.packed("Zelda.nes", b"rom");
        assert_eq!(problems(&w.run(&[packed]).unwrap()), ["ok"]);
        assert_eq!(filed(&w), pairs(&[("nes", "Zelda.nes")]));
    }

    /// A18 point 6: the staged primary changed after the decision (an xbox disc at the decision's
    /// read, other bytes of the same size at the copy, whose sha1 the helper gave): the copy signs
    /// as `""`, so the entry is `signature-mismatch`, its hidden folder is removed, the index and
    /// pending.json name nothing of it, and the job's other entries are in.
    #[test]
    fn a_primary_changed_after_the_decision_is_signature_mismatch() {
        let mut w = World::with_systems(image_systems());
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
        assert_eq!(
            *w.journal.lock().unwrap(),
            [format!(
                "ruya-gamedata: import: the copy of staged file {at} signs as None, not \"xbox\""
            )]
        );
        assert_eq!(filed(&w), pairs(&[("nes", "Zelda.nes")]));
        assert!(
            w.tree().iter().all(|p| !p.starts_with("xbox/")),
            "nothing of the set is left: {:?}",
            w.tree()
        );
        assert!(w.pending().is_empty());
        assert_eq!(w.reread().len(), 1);
    }

    /// A cue set whose first data track (the smaller) is behind a pregap of 150 sectors, `disc` its
    /// contents, and whose largest is the primary.
    fn pregap_set(w: &mut World, disc: &[u8]) -> StagedEntry {
        let boot = [&[0u8; 150 * 2048][..], disc].concat();
        let mut e = w.stage.entry(
            2,
            &[
                ("Game.cue", b"FILE"),
                ("Game (Track 1).bin", &boot),
                ("Game (Track 2).bin", &[7u8; 200 * 2048]),
            ],
        );
        (e.boot, e.boot_at) = (1, 150 * 2048);
        e
    }

    /// ADR-048 A29: the decision and the confirmation read the boot track at its `INDEX 01`, not the
    /// primary, and at 0 or past its end there is no signature.
    #[test]
    fn a_set_is_filed_by_its_boot_tracks_signature_at_index_01() {
        let disc = ruya_systems::fixture::saturn_disc("panzer");
        for (at, system) in [
            (150 * 2048, "saturn"),
            (0, ""),
            (1 << 40, ""),
            (u64::MAX, ""),
        ] {
            let mut w = World::with_systems(image_systems());
            let mut set = pregap_set(&mut w, &disc);
            set.boot_at = at;
            assert_eq!(problems(&w.run(&[set]).unwrap()), ["ok"], "at {at}");
            assert_eq!(filed(&w), pairs(&[(system, "Game.cue")]), "at {at}");
        }
    }

    /// The boot track's copy is the one confirmed: changed after the decision it is refused.
    #[test]
    fn a_boot_track_changed_after_the_decision_is_signature_mismatch() {
        let mut w = World::with_systems(image_systems());
        let mut set = pregap_set(&mut w, &[0u8; 4096]);
        let at = set.members[1].staged;
        let first = [
            &[0u8; 150 * 2048][..],
            &ruya_systems::fixture::saturn_disc("p"),
        ]
        .concat();
        let later = std::mem::replace(&mut w.stage.files.get_mut(&at).unwrap().0, first);
        w.stage.rewritten.insert(at, later);
        set.boot_at = 150 * 2048;
        assert_eq!(problems(&w.run(&[set]).unwrap()), ["signature-mismatch"]);
        assert!(w.journal.lock().unwrap()[0].contains(&format!("staged file {at} signs as")));
        assert!(filed(&w).is_empty());
    }

    /// The boot track is a file of the entry that is not its descriptor, as the primary is.
    #[test]
    fn a_boot_track_that_is_no_track_is_a_bad_entry() {
        for boot in [0, 3, usize::MAX] {
            let mut w = World::with_systems(image_systems());
            let mut set = pregap_set(&mut w, &[0u8; 4096]);
            set.boot = boot;
            assert_eq!(problems(&w.run(&[set]).unwrap()), ["bad-entry"], "{boot}");
        }
    }

    /// A18 point 2: a disc whose root holds both executables matches two systems: a conflict is no
    /// problem and no refusal; the entry stays `""` and the journal names the systems.
    #[test]
    fn a_signature_conflict_stays_empty_and_is_journalled() {
        let mut w = World::with_systems(image_systems());
        let both = ruya_systems::fixture::xiso(&["default.xbe", "default.xex"]);
        let entry = w.stage.entry(0, &[("Both.iso", &both)]);
        assert_eq!(problems(&w.run(&[entry]).unwrap()), ["ok"]);
        assert_eq!(filed(&w), pairs(&[("", "Both.iso")]));
        let line = ["ruya-gamedata: import: entry 0: signature-conflict xbox xbox360"];
        assert_eq!(*w.journal.lock().unwrap(), line);
        // Imported again it is a duplicate, which journals no conflict (RUY-1944).
        let again = w.stage.entry(0, &[("Both.iso", &both)]);
        assert_eq!(problems(&w.run(&[again]).unwrap()), ["duplicate"]);
        assert_eq!(*w.journal.lock().unwrap(), line);
    }

    /// RUY-1943: `reread` and `restart` read with the World's own systems, so an entry filed under
    /// a system only they know is read back and not left out.
    #[test]
    fn a_reread_and_a_restart_know_the_worlds_systems() {
        let mut w = World::with_systems(image_systems());
        let halo = w.stage.entry(0, &[("Halo.iso", &xbox_disc("halo"))]);
        let added = ok(&w.run(&[halo]).unwrap());
        assert_eq!(w.reread().get(&added[0]).map(|e| &*e.system), Some("xbox"));
        // `restart` asserts that nothing was left out.
        assert_eq!(w.restart(), Swept::default());
        assert_eq!(filed(&w), pairs(&[("xbox", "Halo.iso")]));
    }

    /// A18 point 6: the decision's read is the copy's: a staged primary that fails a check on its
    /// handle is refused by that check's name before anything is planned, one that is gone is
    /// `staged-unreadable`.
    #[test]
    fn a_staged_primary_that_fails_its_checks_is_refused_at_the_decision() {
        let mut w = World::with_systems(image_systems());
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
        let mut w = World::with_systems(image_systems());
        w.wanted = Wanted::Only(vec![String::new()]);
        let mut md = vec![0u8; 0x200];
        md[0x100..0x110].copy_from_slice(b"SEGA MEGA DRIVE ");
        let mut md2 = md.clone();
        md2[0x1ff] = 1;
        let mut cd = md.clone();
        cd[..16].copy_from_slice(b"SEGADISCSYSTEM  ");
        let mut entries = Vec::new();
        for (name, bytes) in [("Sonic.bin", &md), ("Sonic.md", &md2), ("Disc.bin", &cd)] {
            entries.push(w.stage.packed(name, bytes));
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
        let mut w = World::with_systems(image_systems());
        let packed = w.stage.packed("isolinux.bin", b"\xfa boot code");
        let staged = packed.members[0].staged;
        let loose = w.stage.entry(0, &[("kernel.img", b"MZ kernel")]);
        let container = w.stage.packed("Disc.chd", &chd(b"disc"));
        let notes = w.stage.packed("notes.txt", b"notes");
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
