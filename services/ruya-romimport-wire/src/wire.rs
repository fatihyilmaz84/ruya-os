//! The wire between `ruya-gamedata` and the helper: `SOCK_SEQPACKET` messages on a connection the
//! socket unit accepted (`Accept=yes`: one helper process per request). Numbers are
//! little-endian; a string is `len u16` and that many bytes of UTF-8. Version 2 (ADR-048 A16) adds
//! the scan and the import's wanted groups, version 6 (A42.11) the check and `leave_out`.
//!
//! **Request** (one message of at most [`MAX_REQUEST`] bytes), `version u8` ([`VERSION`]), then `op u8`:
//! - `1` import (walk, unpack, recognise, hash, stage), with exactly two descriptors as
//!   `SCM_RIGHTS`: the drive's folder first, then the job's staging folder `<job>/`. Then
//!   `leave_out u8` (0 or 1; 1: the drive is a location of the collection, and the walk passes over
//!   its folder `ruya_ids::LOCATION_HOME` as if it were not there: not counted, no problem), then
//!   `filter u8`: `0` every group, or `1` and `count u8` (1 to [`MAX_WANTED`]) groups, each a
//!   string: a system id (`ruya_ids::valid_system_id`) or `""` (the entries that need a system),
//!   none twice ([`Wanted`]). The helper stages only the entries of those groups and never a file
//!   that is not a game (A16 points 3 and 6).
//! - `2` scan, with exactly one descriptor: the drive's folder. Then `leave_out u8`, as an import's.
//!   The helper reads names, sizes, set descriptors and archive headers only, and copies, hashes and
//!   stages nothing (A16 point 2).
//! - `3` check, with exactly one descriptor: the folder `ruya_ids::LOCATION_HOME` of a drive. Then
//!   `count u16` (1 to [`MAX_CHECK`]) sets, none twice ([`CheckSet`]): `folder` (a system id or
//!   `ruya_ids::NEEDS_SYSTEM_DIR`) and `id` (`ruya_ids::valid_entry_id`). The helper reads and hashes
//!   the files of each set `<folder>/<id>/` where they are; it opens no archive and stages nothing.
//!
//! No path, no other argument.
//!
//! **Replies**, each one message of at most [`MAX_MESSAGE`] bytes, `version u8` ([`VERSION`]) then
//! `kind u8`:
//! - `1` problem: `code u8` ([`Problem`]), `path` (on the drive, as [`crate::names::shown`]
//!   makes it), `inner` (in an archive, empty otherwise). Any number, as they happen.
//! - `2` archive: `path`. Sent before an archive is opened: when the connection then ends
//!   without `done` or `failed`, that archive ended the helper (its parser ran out of
//!   `MemoryMax` or the clock), and the client records it as `bad-archive`.
//! - `3` progress: `files u32` (staged so far), `bytes u64` (the bytes of the import's entries that
//!   are behind it, by the sizes a scan's `scan-entry` gives them: what is written of the file being
//!   copied or unpacked now counts, and an entry that was refused counts whole). The first before
//!   anything is staged (until then the drive is only looked at), then at most once a second, also
//!   while one large file is written. Of a drive that did not change it comes to the sum of the scan's
//!   entries of the wanted groups; while an archive that holds a set is unpacked it can be ahead by
//!   the files beside the set, and is lower again once the archive is done. Then `copied u64` (version
//!   5): the bytes really written into the staging folder so far, whatever became of them; never lower
//!   than before. A rate is this one's: a refused large file moves `bytes` by its whole size at once.
//! - `4` entry: `kind u8` ([`EntryKind`]), `path`, `inner` (the descriptor's or the file's),
//!   `primary u16` (an index into the members), `boot u16` and `boot_at u64` (the member its
//!   signature is read in and the byte it is read from, ADR-048 A29 point 3: a cue's boot track at
//!   its `INDEX 01`; the offset is the cue's word and may be past the member's end), `discs u16` (the entry's discs, RUY-1591: an
//!   m3u's resolved discs, else 1; `ruya_ids::check_disc_count`), `count u16` (1 to
//!   [`MAX_MEMBERS`]), then per
//!   member `staged u32` (the file `<job>/<staged>`, decimal), `name` (the member's own file
//!   name, `ruya_fs::valid_file_name` and `ruya_ids::plain_text`), `size u64`, `sha1` (20
//!   bytes), `crc32 u32`, `md5` (16 bytes). Sent after the walk, the descriptor first.
//! - `5` done: `walked u32`, `entries u32`, `problems u32`, `bytes u64` (staged), `not_games u32`
//!   (as in scan-done: files that are not games by what the helper knows, on the drive or in an
//!   archive). The last message of a finished job.
//! - `6` failed: `code u8` ([`Failure`]). The last message of a job that ended early.
//! - `7` refused: `code u8` ([`Refusal`]). The only message of a connection that got no job.
//!
//! A scan sends `problem` and `archive` as an import does (a problem is what the import would
//! refuse and the scan can see), then:
//! - `8` scan-entry: `group` (a system id, or `""`: it needs a system), `kind u8`
//!   ([`EntryKind`]), `unchecked u8` (0 or 1; 1: its bytes decide whether it is a game and which
//!   one, and the helper did not read them: an archive member, ADR-048 A25 point 1; only a file
//!   of group `""`), `discs u16`, `count u16` (1 to [`MAX_MEMBERS`]), then per member `name`
//!   (as in `entry`) and `size u64` (the walk's, or the archive header's). One per entry the
//!   import would make, a set once, in the walk's order; never a file that is not a game.
//! - `9` scan-incomplete: `title` (the set descriptor's file stem), `count u8` (0 to
//!   [`MAX_MISSING`]), then that many `name`s of its missing members. A set with a missing member
//!   is no entry; at most [`MAX_INCOMPLETE`] are sent, the rest only counted.
//! - `10` scan-done: `files u32` (regular files the walk saw, hidden ones aside), `folders u32`
//!   (the root aside), `not_games u32` (files that are not games, on the drive or in an archive),
//!   `incomplete u32` (every set with a missing member), `problems u32`. The last message of a
//!   finished scan; a scan that ended early sends `failed`.
//!
//! A check answers each set of its request with exactly one of these two, in the request's order, so
//! a connection that ends early ended at the first set without an answer:
//! - `11` checked: `set u16` (its number in the request, from 0), `kind u8` ([`EntryKind`]),
//!   `primary u16`, `discs u16`, `count u16` (1 to [`MAX_MEMBERS`]), then per member `name` (as in
//!   `entry`, none twice), `size u64` and `sha1` (20 bytes) of the whole file; then `count u8` readings, each
//!   `header u32` and `sha1` of the bytes after that many. A single file has 1 to [`MAX_READINGS`],
//!   one per length of `ruya_systems::Systems::header_lens`, the shortest first (0: the whole file, the
//!   member's own sha1); a set has none. The members, their order and the primary are an import's.
//! - `12` check-problem: `set u16`, `code u8` ([`Problem`]), `name` (the file of the set's folder it is
//!   about as [`crate::names::shown`] makes it, empty for the folder itself). The first problem found.
//!
//! Between them `progress` comes as an import's does (at once, then at most once a second): `files`
//! the files read whole so far, `bytes` and `copied` both the bytes read, never lower than before.
//! Then `done`: `walked` the names seen, `entries` the sets checked, `problems` those refused,
//! `bytes` read, `not_games` the files beside the games. `failed` when the folder cannot be read at all.
//!
//! The decoder refuses an unknown version, kind or code, a string over its cap or not UTF-8, a
//! member name that is not a plain file name, a primary or a boot member out of range, a disc count the members
//! cannot hold, a staged number twice in one entry, a group that is no system id, more missing
//! names than [`MAX_MISSING`], a set of a check out of range, a `leave_out` that is not 0 or 1, a
//! checked set whose kind, primary, names or readings no import makes, an `unchecked` that is not 0 or 1, or is 1 for a set or for an entry
//! of a system, and bytes after the end. Of a `path` and an `inner` it checks the
//! length only, and of a check-problem's `name`: who keeps one for a record passes it through [`crate::names::shown`].

use std::collections::HashSet;

use ruya_ids::SetKind;

use crate::hashes::Hashes;
use crate::limits::{MAX_MEMBERS, MAX_NAME, MAX_PATH};
use crate::problem::{Failure, Problem, Refusal};

/// Where the socket unit listens (`ruya-romimport.socket`, `ListenSequentialPacket=`).
pub const SOCKET: &str = "/run/ruya-romimport.sock";
/// The one peer the helper answers: the collection's own user (ADR-048 A11 point 4).
pub const PEER_USER: &str = "ruya-gamedata";
/// The helper's own user (its unit's `User=`): every file it stages is this user's, which
/// ruya-gamedata's mover checks on each staged file (RUY-1310, RUY-1384).
pub const HELPER_USER: &str = "ruya-romimport";
pub const VERSION: u8 = 6;
pub const OP_IMPORT: u8 = 1;
pub const OP_SCAN: u8 = 2;
pub const OP_CHECK: u8 = 3;
/// The most groups an import names (its `count u8`).
pub const MAX_WANTED: usize = u8::MAX as usize;
/// The most sets one check names (ADR-048 A42.11).
pub const MAX_CHECK: usize = 256;
/// The most readings of a single file a check answers with: one per copier-header length.
pub const MAX_READINGS: usize = 16;
/// The bytes of an entry id.
const ID_LEN: usize = 2 * ruya_ids::ENTRY_ID_BYTES;
/// The largest request: a check of [`MAX_CHECK`] sets in the longest folder (an import of
/// [`MAX_WANTED`] groups is smaller).
pub const MAX_REQUEST: usize = 4 + MAX_CHECK * (2 + ruya_ids::MAX_SYSTEM_ID + 2 + ID_LEN);
/// The most descriptors a request has (an import's: the drive's folder, then the staging folder).
pub const MAX_REQUEST_FDS: usize = 2;
/// The largest message (an entry of 128 members with the longest names is about 42 KiB).
pub const MAX_MESSAGE: usize = 64 * 1024;
/// The missing members a scan-incomplete names (ADR-048 A16 point 9).
pub const MAX_MISSING: usize = 4;
/// The scan-incomplete messages of one scan (A16 point 9); the scan-done counts them all.
pub const MAX_INCOMPLETE: usize = 16;

const K_PROBLEM: u8 = 1;
const K_ARCHIVE: u8 = 2;
const K_PROGRESS: u8 = 3;
const K_ENTRY: u8 = 4;
const K_DONE: u8 = 5;
const K_FAILED: u8 = 6;
const K_REFUSED: u8 = 7;
const K_SCAN_ENTRY: u8 = 8;
const K_SCAN_INCOMPLETE: u8 = 9;
const K_SCAN_DONE: u8 = 10;
const K_CHECKED: u8 = 11;
const K_CHECK_PROBLEM: u8 = 12;

/// The groups an import stages (ADR-048 A16 point 6).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Wanted {
    /// Every group (an import with no `systems`, as before the scan).
    Every,
    /// These groups only: system ids, and `""` for the entries that need a system.
    Only(Vec<String>),
}

impl Wanted {
    /// Whether an entry of `group` (a system id, or `""`) is staged.
    pub fn takes(&self, group: &str) -> bool {
        match self {
            Wanted::Every => true,
            Wanted::Only(groups) => groups.iter().any(|g| g == group),
        }
    }
}

/// One set of a check: the folder `<folder>/<id>/` of a location.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct CheckSet {
    /// A system id, or `ruya_ids::NEEDS_SYSTEM_DIR`.
    pub folder: String,
    pub id: String,
}

/// What a connection asks.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Request {
    /// `leave_out`: the drive is a location, its folder `ruya_ids::LOCATION_HOME` is passed over.
    Import {
        wanted: Wanted,
        leave_out: bool,
    },
    Scan {
        leave_out: bool,
    },
    Check(Vec<CheckSet>),
}

impl Request {
    /// The descriptors that come with it: the drive's folder (a check's: the location's), and an
    /// import's staging folder.
    pub fn fds(&self) -> usize {
        match self {
            Request::Import { .. } => 2,
            Request::Scan { .. } | Request::Check(_) => 1,
        }
    }
}

/// A group on the wire: a system id or `""`.
fn valid_group(group: &str) -> bool {
    group.is_empty() || ruya_ids::valid_system_id(group)
}

/// What an entry is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EntryKind {
    /// One file.
    File = 0,
    Cue = 1,
    Gdi = 2,
    M3u = 3,
}

impl EntryKind {
    const ALL: [EntryKind; 4] = [
        EntryKind::File,
        EntryKind::Cue,
        EntryKind::Gdi,
        EntryKind::M3u,
    ];

    /// What an entry is whose first member is `first`: its descriptor's kind, else a file.
    pub fn of(first: &str) -> EntryKind {
        match ruya_ids::set_kind(first) {
            None => EntryKind::File,
            Some(SetKind::Cue) => EntryKind::Cue,
            Some(SetKind::Gdi) => EntryKind::Gdi,
            Some(SetKind::M3u) => EntryKind::M3u,
        }
    }

    fn from_code(code: u8) -> Option<EntryKind> {
        EntryKind::ALL.into_iter().find(|k| *k as u8 == code)
    }

    pub fn as_str(self) -> &'static str {
        match self {
            EntryKind::File => "file",
            EntryKind::Cue => "cue",
            EntryKind::Gdi => "gdi",
            EntryKind::M3u => "m3u",
        }
    }
}

/// One staged member of an entry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Member {
    /// The staged file's number: `<job>/<staged>`.
    pub staged: u32,
    pub name: String,
    pub size: u64,
    pub hashes: Hashes,
}

/// One entry of the collection to be (ADR-048 A10 point 3: a set is one entry).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub kind: EntryKind,
    /// On the drive: the file or descriptor, or the archive it came from.
    pub path: String,
    /// In the archive: the file or descriptor; empty for a file of the drive.
    pub inner: String,
    /// The member whose SHA-1 is the entry's (A10 point 6).
    pub primary: u16,
    /// The member its signature is read in, from byte `boot_at` on (A29 point 3): the primary's
    /// first byte for a single file.
    pub boot: u16,
    pub boot_at: u64,
    /// Its discs (`ruya_romimport::sets::Set::discs`).
    pub discs: u16,
    pub members: Vec<Member>,
}

impl Entry {
    /// The entry's SHA-1 (its primary member's), 40 lowercase hex digits.
    pub fn sha1_hex(&self) -> String {
        self.members[usize::from(self.primary)].hashes.sha1_hex()
    }
}

/// The totals of a finished job.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Done {
    pub walked: u32,
    pub entries: u32,
    pub problems: u32,
    pub bytes: u64,
    /// Files that are not games by what the helper knows ([`ScanDone::not_games`]'s meaning).
    pub not_games: u32,
}

/// One member of a scanned entry: its name and size, never its bytes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScanMember {
    pub name: String,
    pub size: u64,
}

/// One entry a scan found: what the import would make of it, unhashed (ADR-048 A16 point 4
/// predicts the duplicates by the members' names and sizes).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScanEntry {
    /// A system id, or `""`: it needs a system (`ruya_systems::Systems::group`).
    pub group: String,
    pub kind: EntryKind,
    /// Its group by names is `Unchecked` and the helper did not read its bytes (an archive member):
    /// only the import can tell what it is (ADR-048 A25 point 1). Only a file of group `""`.
    pub unchecked: bool,
    pub discs: u16,
    /// The descriptor first, in the order the import sends them.
    pub members: Vec<ScanMember>,
}

/// A set a scan found with a missing member (A16 point 5): names only, never a path.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScanIncomplete {
    /// The descriptor's file stem.
    pub title: String,
    /// The file names of its first missing members, at most [`MAX_MISSING`].
    pub missing: Vec<String>,
}

/// The totals of a finished scan (A16's Scan record, the counts gamedata cannot make itself).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct ScanDone {
    pub files: u32,
    pub folders: u32,
    pub not_games: u32,
    pub incomplete: u32,
    pub problems: u32,
}

/// One member of a checked set: its name, and the size and hash of the whole file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CheckedMember {
    pub name: String,
    pub size: u64,
    pub sha1: [u8; 20],
}

/// The hash of a file's bytes after its first `header`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Reading {
    pub header: u32,
    pub sha1: [u8; 20],
}

/// A set of a check that is one game: the members, their order and the primary as an import of the
/// same files sends them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Checked {
    /// Its number in the request.
    pub set: u16,
    pub kind: EntryKind,
    pub primary: u16,
    pub discs: u16,
    pub members: Vec<CheckedMember>,
    /// A single file's, the whole file's first; none of a set.
    pub readings: Vec<Reading>,
}

/// A set of a check that is not taken, and the first reason.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CheckProblem {
    /// Its number in the request.
    pub set: u16,
    pub problem: Problem,
    /// The file of its folder the problem is about; empty: the folder itself.
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Message {
    Problem {
        problem: Problem,
        path: String,
        inner: String,
    },
    Archive {
        path: String,
    },
    Progress {
        files: u32,
        bytes: u64,
        copied: u64,
    },
    Entry(Entry),
    Done(Done),
    Failed(Failure),
    Refused(Refusal),
    ScanEntry(ScanEntry),
    ScanIncomplete(ScanIncomplete),
    ScanDone(ScanDone),
    Checked(Checked),
    CheckProblem(CheckProblem),
}

use ruya_seqpacket::Cursor;
/// A message or request that is not on the wire's grammar: the helpers' one wire error.
pub use ruya_seqpacket::WireError;

const FILTER_EVERY: u8 = 0;
const FILTER_ONLY: u8 = 1;

pub fn encode_request(request: &Request) -> Vec<u8> {
    match request {
        Request::Scan { leave_out } => vec![VERSION, OP_SCAN, u8::from(*leave_out)],
        Request::Import { wanted, leave_out } => {
            let mut out = vec![VERSION, OP_IMPORT, u8::from(*leave_out)];
            match wanted {
                Wanted::Every => out.push(FILTER_EVERY),
                Wanted::Only(groups) => {
                    // More than MAX_WANTED is cut to a count the decoder refuses (0 is not a count).
                    let count = u8::try_from(groups.len()).unwrap_or(0);
                    out.extend([FILTER_ONLY, count]);
                    for g in groups.iter().take(usize::from(count)) {
                        put_str(&mut out, g, ruya_ids::MAX_SYSTEM_ID);
                    }
                }
            }
            out
        }
        Request::Check(sets) => {
            // More than MAX_CHECK is sent as the refused count 0, as an import's groups are.
            let count = if sets.len() > MAX_CHECK {
                0
            } else {
                sets.len()
            };
            let mut out = vec![VERSION, OP_CHECK];
            out.extend((count as u16).to_le_bytes());
            for set in sets.iter().take(count) {
                put_str(&mut out, &set.folder, ruya_ids::MAX_SYSTEM_ID);
                put_str(&mut out, &set.id, ID_LEN);
            }
            out
        }
    }
}

pub fn decode_request(bytes: &[u8]) -> Result<Request, WireError> {
    if bytes.len() > MAX_REQUEST {
        return Err(WireError("the request is too long"));
    }
    let mut c = Cursor::new(bytes);
    if c.u8()? != VERSION {
        return Err(WireError("unknown version"));
    }
    let request = match c.u8()? {
        OP_SCAN => Request::Scan {
            leave_out: decode_leave_out(&mut c)?,
        },
        OP_IMPORT => Request::Import {
            leave_out: decode_leave_out(&mut c)?,
            wanted: decode_wanted(&mut c)?,
        },
        OP_CHECK => Request::Check(decode_check(&mut c)?),
        _ => return Err(WireError("unknown operation")),
    };
    c.end()?;
    Ok(request)
}

fn decode_leave_out(c: &mut Cursor) -> Result<bool, WireError> {
    match c.u8()? {
        0 => Ok(false),
        1 => Ok(true),
        _ => Err(WireError("unknown leave_out mark")),
    }
}

fn decode_wanted(c: &mut Cursor) -> Result<Wanted, WireError> {
    match c.u8()? {
        FILTER_EVERY => Ok(Wanted::Every),
        FILTER_ONLY => {
            let count = usize::from(c.u8()?);
            if count == 0 {
                return Err(WireError("an import names 1 to 255 groups"));
            }
            let mut groups: Vec<String> = Vec::with_capacity(count);
            for _ in 0..count {
                let g = c.str(ruya_ids::MAX_SYSTEM_ID)?;
                if !valid_group(&g) {
                    return Err(WireError("a group is no system id"));
                }
                if groups.contains(&g) {
                    return Err(WireError("a group is named twice"));
                }
                groups.push(g);
            }
            Ok(Wanted::Only(groups))
        }
        _ => Err(WireError("unknown filter")),
    }
}

fn decode_check(c: &mut Cursor) -> Result<Vec<CheckSet>, WireError> {
    let count = usize::from(c.u16()?);
    if count == 0 || count > MAX_CHECK {
        return Err(WireError("a check names 1 to 256 sets"));
    }
    let mut sets: Vec<CheckSet> = Vec::with_capacity(count);
    let mut named = HashSet::with_capacity(count);
    for _ in 0..count {
        let folder = c.str(ruya_ids::MAX_SYSTEM_ID)?;
        if folder != ruya_ids::NEEDS_SYSTEM_DIR && !ruya_ids::valid_system_id(&folder) {
            return Err(WireError("a set's folder is no system's"));
        }
        let id = c.str(ID_LEN)?;
        if !ruya_ids::valid_entry_id(&id) {
            return Err(WireError("a set's id is no entry id"));
        }
        let set = CheckSet { folder, id };
        if !named.insert(set.clone()) {
            return Err(WireError("a set is named twice"));
        }
        sets.push(set);
    }
    Ok(sets)
}

fn put_str(out: &mut Vec<u8>, s: &str, cap: usize) {
    // The encoder's callers keep to the caps (`names::shown`, the name
    // rule); a longer string is cut at a character boundary so the message stays decodable.
    let mut end = s.len().min(cap);
    while !s.is_char_boundary(end) {
        end -= 1;
    }
    let s = &s[..end];
    out.extend_from_slice(&(s.len() as u16).to_le_bytes());
    out.extend_from_slice(s.as_bytes());
}

pub fn encode(msg: &Message) -> Vec<u8> {
    let mut out = vec![VERSION];
    match msg {
        Message::Problem {
            problem,
            path,
            inner,
        } => {
            out.extend([K_PROBLEM, problem.code()]);
            put_str(&mut out, path, MAX_PATH);
            put_str(&mut out, inner, MAX_PATH);
        }
        Message::Archive { path } => {
            out.push(K_ARCHIVE);
            put_str(&mut out, path, MAX_PATH);
        }
        Message::Progress {
            files,
            bytes,
            copied,
        } => {
            out.push(K_PROGRESS);
            out.extend(files.to_le_bytes());
            out.extend(bytes.to_le_bytes());
            out.extend(copied.to_le_bytes());
        }
        Message::Entry(e) => {
            out.extend([K_ENTRY, e.kind as u8]);
            put_str(&mut out, &e.path, MAX_PATH);
            put_str(&mut out, &e.inner, MAX_PATH);
            out.extend(e.primary.to_le_bytes());
            out.extend(e.boot.to_le_bytes());
            out.extend(e.boot_at.to_le_bytes());
            out.extend(e.discs.to_le_bytes());
            out.extend((e.members.len() as u16).to_le_bytes());
            for m in &e.members {
                out.extend(m.staged.to_le_bytes());
                put_str(&mut out, &m.name, MAX_NAME);
                out.extend(m.size.to_le_bytes());
                out.extend(m.hashes.sha1);
                out.extend(m.hashes.crc32.to_le_bytes());
                out.extend(m.hashes.md5);
            }
        }
        Message::Done(d) => {
            out.push(K_DONE);
            out.extend(d.walked.to_le_bytes());
            out.extend(d.entries.to_le_bytes());
            out.extend(d.problems.to_le_bytes());
            out.extend(d.bytes.to_le_bytes());
            out.extend(d.not_games.to_le_bytes());
        }
        Message::Failed(f) => out.extend([K_FAILED, f.code()]),
        Message::Refused(r) => out.extend([K_REFUSED, r.code()]),
        Message::ScanEntry(e) => {
            out.push(K_SCAN_ENTRY);
            put_str(&mut out, &e.group, ruya_ids::MAX_SYSTEM_ID);
            out.extend([e.kind as u8, u8::from(e.unchecked)]);
            out.extend(e.discs.to_le_bytes());
            out.extend((e.members.len() as u16).to_le_bytes());
            for m in &e.members {
                put_str(&mut out, &m.name, MAX_NAME);
                out.extend(m.size.to_le_bytes());
            }
        }
        Message::ScanIncomplete(i) => {
            out.push(K_SCAN_INCOMPLETE);
            put_str(&mut out, &i.title, MAX_NAME);
            // More than MAX_MISSING is sent as a count the decoder refuses.
            out.push(u8::try_from(i.missing.len()).unwrap_or(u8::MAX));
            for name in i.missing.iter().take(usize::from(u8::MAX)) {
                put_str(&mut out, name, MAX_NAME);
            }
        }
        Message::ScanDone(d) => {
            out.push(K_SCAN_DONE);
            for n in [d.files, d.folders, d.not_games, d.incomplete, d.problems] {
                out.extend(n.to_le_bytes());
            }
        }
        Message::Checked(checked) => {
            out.push(K_CHECKED);
            out.extend(checked.set.to_le_bytes());
            out.push(checked.kind as u8);
            out.extend(checked.primary.to_le_bytes());
            out.extend(checked.discs.to_le_bytes());
            out.extend((checked.members.len() as u16).to_le_bytes());
            for m in &checked.members {
                put_str(&mut out, &m.name, MAX_NAME);
                out.extend(m.size.to_le_bytes());
                out.extend(m.sha1);
            }
            // More than a u8 counts is sent as a count the decoder refuses.
            out.push(u8::try_from(checked.readings.len()).unwrap_or(u8::MAX));
            for r in checked.readings.iter().take(usize::from(u8::MAX)) {
                out.extend(r.header.to_le_bytes());
                out.extend(r.sha1);
            }
        }
        Message::CheckProblem(p) => {
            out.push(K_CHECK_PROBLEM);
            out.extend(p.set.to_le_bytes());
            out.push(p.problem.code());
            put_str(&mut out, &p.name, MAX_NAME);
        }
    }
    out
}

pub fn decode(bytes: &[u8]) -> Result<Message, WireError> {
    if bytes.len() > MAX_MESSAGE {
        return Err(WireError("the message is too long"));
    }
    let mut c = Cursor::new(bytes);
    if c.u8()? != VERSION {
        return Err(WireError("unknown version"));
    }
    let msg = match c.u8()? {
        K_PROBLEM => Message::Problem {
            problem: Problem::from_code(c.u8()?).ok_or(WireError("unknown problem"))?,
            path: c.str(MAX_PATH)?,
            inner: c.str(MAX_PATH)?,
        },
        K_ARCHIVE => Message::Archive {
            path: c.str(MAX_PATH)?,
        },
        K_PROGRESS => Message::Progress {
            files: c.u32()?,
            bytes: c.u64()?,
            copied: c.u64()?,
        },
        K_ENTRY => Message::Entry(decode_entry(&mut c)?),
        K_DONE => Message::Done(Done {
            walked: c.u32()?,
            entries: c.u32()?,
            problems: c.u32()?,
            bytes: c.u64()?,
            not_games: c.u32()?,
        }),
        K_FAILED => {
            Message::Failed(Failure::from_code(c.u8()?).ok_or(WireError("unknown failure"))?)
        }
        K_REFUSED => {
            Message::Refused(Refusal::from_code(c.u8()?).ok_or(WireError("unknown refusal"))?)
        }
        K_SCAN_ENTRY => Message::ScanEntry(decode_scan_entry(&mut c)?),
        K_SCAN_INCOMPLETE => {
            let title = c.str(MAX_NAME)?;
            if !plain_name(&title) {
                return Err(WireError("a title is not a plain file name"));
            }
            let count = usize::from(c.u8()?);
            if count > MAX_MISSING {
                return Err(WireError("more missing names than a scan sends"));
            }
            let mut missing = Vec::with_capacity(count);
            for _ in 0..count {
                let name = c.str(MAX_NAME)?;
                if !plain_name(&name) {
                    return Err(WireError("a missing name is not a plain file name"));
                }
                missing.push(name);
            }
            Message::ScanIncomplete(ScanIncomplete { title, missing })
        }
        K_SCAN_DONE => Message::ScanDone(ScanDone {
            files: c.u32()?,
            folders: c.u32()?,
            not_games: c.u32()?,
            incomplete: c.u32()?,
            problems: c.u32()?,
        }),
        K_CHECKED => Message::Checked(decode_checked(&mut c)?),
        K_CHECK_PROBLEM => Message::CheckProblem(CheckProblem {
            set: decode_set(&mut c)?,
            problem: Problem::from_code(c.u8()?).ok_or(WireError("unknown problem"))?,
            name: c.str(MAX_NAME)?,
        }),
        _ => return Err(WireError("unknown kind")),
    };
    c.end()?;
    Ok(msg)
}

/// A name of the drive as it leaves the helper: the one file-name rule and plain text.
fn plain_name(name: &str) -> bool {
    ruya_fs::valid_file_name(name) && ruya_ids::plain_text(name)
}

fn decode_scan_entry(c: &mut Cursor) -> Result<ScanEntry, WireError> {
    let group = c.str(ruya_ids::MAX_SYSTEM_ID)?;
    if !valid_group(&group) {
        return Err(WireError("a group is no system id"));
    }
    let kind = EntryKind::from_code(c.u8()?).ok_or(WireError("unknown entry kind"))?;
    let unchecked = match c.u8()? {
        0 => false,
        1 if group.is_empty() && kind == EntryKind::File => true,
        1 => return Err(WireError("a set or a system's entry is marked unchecked")),
        _ => return Err(WireError("unknown unchecked mark")),
    };
    let discs = c.u16()?;
    let count = usize::from(c.u16()?);
    if count == 0 || count > MAX_MEMBERS {
        return Err(WireError("an entry has 1 to 128 members"));
    }
    let mut members = Vec::with_capacity(count);
    for _ in 0..count {
        let name = c.str(MAX_NAME)?;
        if !plain_name(&name) {
            return Err(WireError("a member name is not a plain file name"));
        }
        members.push(ScanMember {
            name,
            size: c.u64()?,
        });
    }
    if ruya_ids::check_disc_count(&members[0].name, count, usize::from(discs)).is_err() {
        return Err(WireError("the disc count does not fit the members"));
    }
    Ok(ScanEntry {
        group,
        kind,
        unchecked,
        discs,
        members,
    })
}

fn decode_entry(c: &mut Cursor) -> Result<Entry, WireError> {
    let kind = EntryKind::from_code(c.u8()?).ok_or(WireError("unknown entry kind"))?;
    let path = c.str(MAX_PATH)?;
    let inner = c.str(MAX_PATH)?;
    let primary = c.u16()?;
    let boot = c.u16()?;
    let boot_at = c.u64()?;
    let discs = c.u16()?;
    let count = usize::from(c.u16()?);
    if count == 0 || count > MAX_MEMBERS {
        return Err(WireError("an entry has 1 to 128 members"));
    }
    if usize::from(primary) >= count {
        return Err(WireError("the primary is not a member"));
    }
    if usize::from(boot) >= count {
        return Err(WireError("the boot track is not a member"));
    }
    let mut members: Vec<Member> = Vec::with_capacity(count);
    for _ in 0..count {
        let staged = c.u32()?;
        let name = c.str(MAX_NAME)?;
        if !plain_name(&name) {
            return Err(WireError("a member name is not a plain file name"));
        }
        if members.iter().any(|m| m.staged == staged) {
            return Err(WireError("a staged file is named twice"));
        }
        let size = c.u64()?;
        let sha1 = c.array()?;
        let crc32 = c.u32()?;
        let md5 = c.array()?;
        members.push(Member {
            staged,
            name,
            size,
            hashes: Hashes { sha1, crc32, md5 },
        });
    }
    if ruya_ids::check_disc_count(&members[0].name, count, usize::from(discs)).is_err() {
        return Err(WireError("the disc count does not fit the members"));
    }
    Ok(Entry {
        kind,
        path,
        inner,
        primary,
        boot,
        boot_at,
        discs,
        members,
    })
}

/// The number of a set in a check's request.
fn decode_set(c: &mut Cursor) -> Result<u16, WireError> {
    let set = c.u16()?;
    if usize::from(set) >= MAX_CHECK {
        return Err(WireError("no check has a set of this number"));
    }
    Ok(set)
}

fn decode_checked(c: &mut Cursor) -> Result<Checked, WireError> {
    let set = decode_set(c)?;
    let kind = EntryKind::from_code(c.u8()?).ok_or(WireError("unknown entry kind"))?;
    let primary = c.u16()?;
    let discs = c.u16()?;
    let count = usize::from(c.u16()?);
    if count == 0 || count > MAX_MEMBERS {
        return Err(WireError("a checked set has 1 to 128 members"));
    }
    let mut members: Vec<CheckedMember> = Vec::with_capacity(count);
    for _ in 0..count {
        let name = c.str(MAX_NAME)?;
        if !plain_name(&name) {
            return Err(WireError("a member name is not a plain file name"));
        }
        if members.iter().any(|m| m.name == name) {
            return Err(WireError("a member is named twice"));
        }
        members.push(CheckedMember {
            name,
            size: c.u64()?,
            sha1: c.array()?,
        });
    }
    let first = &members[0].name;
    if EntryKind::of(first) != kind || (kind == EntryKind::File) != (count == 1) {
        return Err(WireError("the kind does not fit the members"));
    }
    if ruya_ids::check_member_order(first, count, usize::from(primary)).is_err() {
        return Err(WireError("the primary does not fit the members"));
    }
    if ruya_ids::check_disc_count(first, count, usize::from(discs)).is_err() {
        return Err(WireError("the disc count does not fit the members"));
    }
    let count = usize::from(c.u8()?);
    if count > MAX_READINGS || (kind == EntryKind::File) != (count > 0) {
        return Err(WireError("a single file has 1 to 16 readings, a set none"));
    }
    let mut readings: Vec<Reading> = Vec::with_capacity(count);
    for _ in 0..count {
        let reading = Reading {
            header: c.u32()?,
            sha1: c.array()?,
        };
        let fits = match readings.last() {
            None => reading.header == 0 && reading.sha1 == members[0].sha1,
            Some(before) => {
                reading.header > before.header && u64::from(reading.header) < members[0].size
            }
        };
        if !fits {
            return Err(WireError("the readings are not the file's"));
        }
        readings.push(reading);
    }
    Ok(Checked {
        set,
        kind,
        primary,
        discs,
        members,
        readings,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn member(staged: u32, name: &str) -> Member {
        Member {
            staged,
            name: name.to_owned(),
            size: 3,
            hashes: Hashes {
                sha1: [name.len() as u8; 20],
                crc32: name.len() as u32,
                md5: [name.len() as u8; 16],
            },
        }
    }

    fn entry(n: usize) -> Entry {
        Entry {
            kind: EntryKind::Cue,
            path: "roms/Game.cue".into(),
            inner: String::new(),
            primary: 1,
            boot: 1,
            boot_at: 150 * 2352,
            discs: 1,
            members: (0..n)
                .map(|i| {
                    member(
                        i as u32 + 1,
                        &format!("{}{i:03}.bin", "n".repeat(MAX_NAME - 7)),
                    )
                })
                .collect(),
        }
    }

    #[test]
    fn every_message_round_trips() {
        let msgs = [
            Message::Problem {
                problem: Problem::RatioBomb,
                path: "a/b.zip".into(),
                inner: "x/y.bin".into(),
            },
            Message::Archive {
                path: "a/b.7z".into(),
            },
            Message::Progress {
                files: 7,
                bytes: 1 << 40,
                copied: 3 << 30,
            },
            Message::Entry(entry(3)),
            Message::Done(Done {
                walked: 9,
                entries: 2,
                problems: 1,
                bytes: 99,
                not_games: 4,
            }),
            Message::Failed(Failure::NoSpace),
            Message::Refused(Refusal::NotThePeer),
        ];
        for m in msgs {
            assert_eq!(decode(&encode(&m)), Ok(m));
        }
    }

    #[test]
    fn every_problem_code_crosses_the_wire() {
        for &problem in Problem::ALL {
            let m = Message::Problem {
                problem,
                path: "g/g.cue".into(),
                inner: String::new(),
            };
            assert_eq!(decode(&encode(&m)), Ok(m), "{problem}");
        }
    }

    #[test]
    fn the_largest_entry_fits_one_message() {
        let mut e = entry(MAX_MEMBERS);
        e.path = "p".repeat(MAX_PATH);
        e.inner = "i".repeat(MAX_PATH);
        let bytes = encode(&Message::Entry(e.clone()));
        assert!(bytes.len() <= MAX_MESSAGE, "{} bytes", bytes.len());
        assert_eq!(decode(&bytes), Ok(Message::Entry(e)));
    }

    const SCAN: Request = Request::Scan { leave_out: false };

    fn import(wanted: Wanted) -> Request {
        Request::Import {
            wanted,
            leave_out: false,
        }
    }

    fn only(groups: &[&str]) -> Request {
        import(Wanted::Only(groups.iter().map(|g| g.to_string()).collect()))
    }

    #[test]
    fn a_request_is_an_import_with_its_groups_or_a_scan() {
        let longest = "s".repeat(ruya_ids::MAX_SYSTEM_ID);
        for r in [
            SCAN,
            Request::Scan { leave_out: true },
            import(Wanted::Every),
            Request::Import {
                wanted: Wanted::Only(vec!["nes".into()]),
                leave_out: true,
            },
            only(&["nes"]),
            only(&["", "psx", &longest]),
        ] {
            assert_eq!(decode_request(&encode_request(&r)), Ok(r));
        }
        assert_eq!(encode_request(&SCAN), [VERSION, OP_SCAN, 0]);
        assert_eq!(SCAN.fds(), 1);
        assert_eq!(import(Wanted::Every).fds(), 2);
        // The most groups there can be, each of the longest id, fit the request's cap.
        let many: Vec<String> = (0..MAX_WANTED)
            .map(|n| format!("{n:0>width$}", width = ruya_ids::MAX_SYSTEM_ID))
            .collect();
        let bytes = encode_request(&import(Wanted::Only(many.clone())));
        assert!(bytes.len() <= MAX_REQUEST, "{} bytes", bytes.len());
        assert_eq!(decode_request(&bytes), Ok(import(Wanted::Only(many))));
    }

    #[test]
    fn a_request_off_the_grammar_is_refused() {
        assert!(decode_request(&[]).is_err());
        assert!(decode_request(&[VERSION]).is_err());
        assert!(
            decode_request(&[VERSION, OP_SCAN, 0, 0]).is_err(),
            "bytes after a scan"
        );
        assert!(decode_request(&[VERSION, OP_SCAN]).is_err(), "no mark");
        for op in [OP_SCAN, OP_IMPORT] {
            assert_eq!(
                decode_request(&[VERSION, op, 2, 0]),
                Err(WireError("unknown leave_out mark"))
            );
        }
        assert!(decode_request(&[1, OP_IMPORT]).is_err(), "version 1");
        assert!(
            decode_request(&[VERSION, OP_IMPORT, 0]).is_err(),
            "no filter"
        );
        assert!(
            decode_request(&[VERSION, OP_IMPORT, 0, 2]).is_err(),
            "filter 2"
        );
        assert!(decode_request(&[VERSION, 9]).is_err(), "op 9");
        assert!(
            decode_request(&[VERSION, OP_IMPORT, 0, FILTER_ONLY, 0]).is_err(),
            "an empty list is not every group"
        );
        assert_eq!(
            encode_request(&import(Wanted::Only(Vec::new()))),
            [VERSION, OP_IMPORT, 0, FILTER_ONLY, 0],
            "an empty list goes out as the refused count, never as every group"
        );
        for bad in [
            only(&["nes", "nes"]),
            only(&["NES"]),
            only(&["all"]),
            only(&["../x"]),
            only(&["a\u{0}b"]),
        ] {
            assert!(decode_request(&encode_request(&bad)).is_err(), "{bad:?}");
        }
        let too_many: Vec<String> = (0..=MAX_WANTED).map(|n| format!("s{n}")).collect();
        assert!(decode_request(&encode_request(&import(Wanted::Only(too_many)))).is_err());
        let mut long = encode_request(&only(&["nes"]));
        long.resize(MAX_REQUEST + 1, 0);
        assert_eq!(
            decode_request(&long),
            Err(WireError("the request is too long"))
        );
        let mut trailing = encode_request(&only(&["nes"]));
        trailing.push(0);
        assert!(decode_request(&trailing).is_err());
    }

    #[test]
    fn the_wanted_groups_take_their_entries_only() {
        assert!(Wanted::Every.takes("nes"));
        assert!(Wanted::Every.takes(""));
        let w = Wanted::Only(vec!["nes".into(), String::new()]);
        assert!(w.takes("nes") && w.takes(""));
        assert!(!w.takes("snes"));
    }

    fn scan_entry(n: usize) -> ScanEntry {
        ScanEntry {
            group: "psx".into(),
            kind: EntryKind::Cue,
            unchecked: false,
            discs: 1,
            members: (0..n)
                .map(|i| ScanMember {
                    name: format!("{}{i:03}.bin", "n".repeat(MAX_NAME - 7)),
                    size: 1 << 40,
                })
                .collect(),
        }
    }

    #[test]
    fn every_scan_message_round_trips() {
        let mut needs = scan_entry(1);
        needs.group = String::new();
        needs.kind = EntryKind::File;
        let mut unchecked = needs.clone();
        unchecked.unchecked = true;
        let msgs = [
            Message::ScanEntry(unchecked),
            Message::ScanEntry(scan_entry(3)),
            Message::ScanEntry(needs),
            Message::ScanIncomplete(ScanIncomplete {
                title: "Game (Disc 1)".into(),
                missing: vec!["a.bin".into(), "b.bin".into()],
            }),
            Message::ScanIncomplete(ScanIncomplete {
                title: "Game".into(),
                missing: Vec::new(),
            }),
            Message::ScanDone(ScanDone {
                files: 1,
                folders: 2,
                not_games: 3,
                incomplete: 4,
                problems: 5,
            }),
        ];
        for m in msgs {
            assert_eq!(decode(&encode(&m)), Ok(m));
        }
        let largest = Message::ScanEntry(scan_entry(MAX_MEMBERS));
        let bytes = encode(&largest);
        assert!(bytes.len() <= MAX_MESSAGE, "{} bytes", bytes.len());
        assert_eq!(decode(&bytes), Ok(largest));
    }

    #[test]
    fn a_scan_message_off_the_grammar_is_refused() {
        let refused = |m: Message, why: &str| assert!(decode(&encode(&m)).is_err(), "{why}");
        for group in ["NES", "all", "../x", "a b"] {
            let mut e = scan_entry(2);
            e.group = group.into();
            refused(Message::ScanEntry(e), group);
        }
        for name in ["../x", ".hidden", "a/b", "a\u{202e}b", ""] {
            let mut e = scan_entry(2);
            e.members[1].name = name.into();
            refused(Message::ScanEntry(e), name);
            refused(
                Message::ScanIncomplete(ScanIncomplete {
                    title: "Game".into(),
                    missing: vec![name.into()],
                }),
                name,
            );
            refused(
                Message::ScanIncomplete(ScanIncomplete {
                    title: name.into(),
                    missing: Vec::new(),
                }),
                name,
            );
        }
        // The mark (A25 point 1) is for a file of group "" only, and 0 or 1.
        let mut marked = scan_entry(1);
        marked.group = String::new();
        marked.kind = EntryKind::File;
        marked.unchecked = true;
        let mut set = marked.clone();
        set.kind = EntryKind::Cue;
        refused(Message::ScanEntry(set), "an unchecked set");
        let mut systems = marked.clone();
        systems.group = "psx".into();
        refused(
            Message::ScanEntry(systems),
            "an unchecked entry of a system",
        );
        let mut bytes = encode(&Message::ScanEntry(marked));
        // version, kind, the empty group's length (2), the entry's kind, then the mark.
        assert_eq!(bytes[5], 1);
        bytes[5] = 2;
        assert_eq!(decode(&bytes), Err(WireError("unknown unchecked mark")));
        refused(Message::ScanEntry(scan_entry(0)), "no member");
        refused(
            Message::ScanEntry(scan_entry(MAX_MEMBERS + 1)),
            "129 members",
        );
        let mut discs = scan_entry(3);
        discs.discs = 2;
        refused(Message::ScanEntry(discs), "two discs without an m3u first");
        refused(
            Message::ScanIncomplete(ScanIncomplete {
                title: "Game".into(),
                missing: vec!["a.bin".into(); MAX_MISSING + 1],
            }),
            "five missing names",
        );
        let mut trailing = encode(&Message::ScanDone(ScanDone::default()));
        trailing.push(0);
        assert!(decode(&trailing).is_err());
    }

    #[test]
    fn what_is_off_the_grammar_is_refused() {
        let good = encode(&Message::Entry(entry(2)));
        let mut trailing = good.clone();
        trailing.push(0);
        assert_eq!(decode(&trailing), Err(WireError("bytes after the end")));
        assert!(decode(&good[..good.len() - 1]).is_err());
        assert_eq!(
            decode(&[1, K_FAILED, Failure::NoSpace.code()]),
            Err(WireError("unknown version")),
            "version 1"
        );
        assert!(decode(&[VERSION, 99]).is_err(), "kind");
        assert!(
            decode(&[VERSION, K_PROBLEM, 0, 0, 0, 0, 0]).is_err(),
            "problem 0"
        );
        assert!(
            decode(&[VERSION, K_PROBLEM, 28, 0, 0, 0, 0]).is_err(),
            "the helper's duplicate is gone (ADR-048 A30)"
        );
        assert!(decode(&[VERSION, K_FAILED, 77]).is_err());
        let mut bad = entry(2);
        bad.primary = 2;
        assert!(
            decode(&encode(&Message::Entry(bad))).is_err(),
            "primary out of range"
        );
        let mut bad = entry(2);
        bad.boot = 2;
        assert_eq!(
            decode(&encode(&Message::Entry(bad))),
            Err(WireError("the boot track is not a member"))
        );
        // Its offset is the cue's word: the wire carries any (A29 point 3).
        let mut far = entry(2);
        (far.primary, far.boot, far.boot_at) = (0, 1, u64::MAX);
        let far = Message::Entry(far);
        assert_eq!(decode(&encode(&far)), Ok(far));
        let mut twice = entry(2);
        twice.members[1].staged = twice.members[0].staged;
        assert!(decode(&encode(&Message::Entry(twice))).is_err());
        for name in ["../x", ".hidden", "a/b", "a\u{202e}b"] {
            let mut e = entry(1);
            e.primary = 0;
            e.boot = 0;
            e.members[0].name = name.into();
            assert!(decode(&encode(&Message::Entry(e))).is_err(), "{name}");
        }
        let mut none = entry(1);
        none.members.clear();
        none.primary = 0;
        none.boot = 0;
        assert!(decode(&encode(&Message::Entry(none))).is_err(), "no member");
        let mut utf8 = vec![VERSION, K_ARCHIVE, 1, 0, 0xff];
        assert!(decode(&utf8).is_err());
        utf8[4] = b'a';
        assert!(decode(&utf8).is_ok());
    }

    /// An m3u of `discs` plain images: the playlist, then one member per disc.
    fn m3u(discs: u16) -> Entry {
        let mut e = entry(usize::from(discs) + 1);
        e.kind = EntryKind::M3u;
        e.members[0].name = "Game.m3u".into();
        e.discs = discs;
        e
    }

    #[test]
    fn the_disc_count_round_trips() {
        for e in [entry(3), m3u(2), m3u(127)] {
            let m = Message::Entry(e);
            assert_eq!(decode(&encode(&m)), Ok(m));
        }
        let Ok(Message::Entry(back)) = decode(&encode(&Message::Entry(m3u(3)))) else {
            panic!("an m3u entry decodes");
        };
        assert_eq!(back.discs, 3);
    }

    #[test]
    fn a_disc_count_the_members_cannot_hold_is_refused() {
        let refused = |e: Entry, why: &str| {
            assert_eq!(
                decode(&encode(&Message::Entry(e))),
                Err(WireError("the disc count does not fit the members")),
                "{why}"
            );
        };
        let mut none = m3u(2);
        none.discs = 0;
        refused(none, "no disc");
        let mut over = m3u(2);
        over.discs = 4;
        refused(over, "more discs than members");
        let mut every = m3u(2);
        every.discs = 3;
        refused(every, "the playlist is no disc");
        let mut cue = entry(3);
        cue.discs = 2;
        refused(cue, "two discs without an m3u first");
        let mut single = entry(1);
        single.primary = 0;
        single.boot = 0;
        single.discs = 2;
        refused(single, "one member with two discs");
    }

    #[test]
    fn the_primary_hash_is_the_primary_members() {
        let e = entry(3);
        assert_eq!(e.sha1_hex(), e.members[1].hashes.sha1_hex());
    }

    fn check_set(folder: &str, n: usize) -> CheckSet {
        CheckSet {
            folder: folder.to_owned(),
            id: format!("{n:032x}"),
        }
    }

    #[test]
    fn a_check_names_its_sets() {
        let some = Request::Check(vec![
            check_set("nes", 1),
            check_set(ruya_ids::NEEDS_SYSTEM_DIR, 1),
            check_set("nes", 2),
        ]);
        assert_eq!(decode_request(&encode_request(&some)), Ok(some.clone()));
        assert_eq!(some.fds(), 1);
        // The most sets, each in the longest folder, are the largest request.
        let longest = "s".repeat(ruya_ids::MAX_SYSTEM_ID);
        let most: Vec<CheckSet> = (0..MAX_CHECK).map(|n| check_set(&longest, n)).collect();
        let most = Request::Check(most);
        let bytes = encode_request(&most);
        assert_eq!(bytes.len(), MAX_REQUEST);
        assert_eq!(decode_request(&bytes), Ok(most));
    }

    #[test]
    fn a_check_off_the_grammar_is_refused() {
        let with = |folder: &str, id: &str| {
            Request::Check(vec![CheckSet {
                folder: folder.into(),
                id: id.into(),
            }])
        };
        let id = check_set("nes", 1).id;
        let refused = |r: Request, why: &str| {
            assert!(decode_request(&encode_request(&r)).is_err(), "{why:?}");
        };
        for folder in [
            "",
            "NES",
            "all",
            "..",
            "a/b",
            ".",
            "needs-systems",
            "a\u{0}",
        ] {
            refused(with(folder, &id), folder);
        }
        for bad in [
            "",
            "..",
            &id[1..],
            &id.replace('1', "A"),
            &id.replace('1', "/"),
        ] {
            refused(with("nes", bad), bad);
        }
        let twice = vec![check_set("nes", 1), check_set("nes", 1)];
        refused(Request::Check(twice), "a set twice");
        refused(Request::Check(Vec::new()), "no set");
        let many = (0..=MAX_CHECK).map(|n| check_set("nes", n)).collect();
        assert_eq!(
            encode_request(&Request::Check(many)),
            [VERSION, OP_CHECK, 0, 0],
            "too many go out as the refused count"
        );
        // A count past the cap is refused before a set is read, one past the bytes at their end.
        assert_eq!(
            decode_request(&[VERSION, OP_CHECK, 1, 1]),
            Err(WireError("a check names 1 to 256 sets"))
        );
        let mut short = encode_request(&with("nes", &id));
        short[2] = 2;
        assert!(decode_request(&short).is_err(), "a set is missing");
        let mut long = encode_request(&with("nes", &id));
        long.push(0);
        assert!(decode_request(&long).is_err(), "bytes after the sets");
    }

    fn checked_file() -> Checked {
        Checked {
            set: 3,
            kind: EntryKind::File,
            primary: 0,
            discs: 1,
            members: vec![CheckedMember {
                name: "Game.sfc".into(),
                size: 1536,
                sha1: [7; 20],
            }],
            readings: vec![
                Reading {
                    header: 0,
                    sha1: [7; 20],
                },
                Reading {
                    header: 512,
                    sha1: [8; 20],
                },
            ],
        }
    }

    /// A cue of `n` members, its names the longest.
    fn checked_cue(n: usize) -> Checked {
        let pad = "n".repeat(MAX_NAME - 7);
        let name = |i| match i {
            0 => format!("{pad}000.cue"),
            i => format!("{pad}{i:03}.bin"),
        };
        Checked {
            set: MAX_CHECK as u16 - 1,
            kind: EntryKind::Cue,
            primary: 1,
            discs: 1,
            members: (0..n)
                .map(|i| CheckedMember {
                    name: name(i),
                    size: u64::MAX,
                    sha1: [i as u8; 20],
                })
                .collect(),
            readings: Vec::new(),
        }
    }

    #[test]
    fn every_answer_of_a_check_round_trips() {
        let mut playlist = checked_cue(3);
        playlist.members[0].name = "Game.m3u".into();
        (playlist.kind, playlist.discs) = (EntryKind::M3u, 2);
        let mut most = checked_file();
        most.readings = (0..MAX_READINGS as u32)
            .map(|header| Reading {
                header,
                sha1: [7; 20],
            })
            .collect();
        let problem = |name: &str| CheckProblem {
            set: 0,
            problem: Problem::NotOneGame,
            name: name.into(),
        };
        let largest = checked_cue(MAX_MEMBERS);
        for m in [
            Message::Checked(checked_file()),
            Message::Checked(checked_cue(2)),
            Message::Checked(playlist),
            Message::Checked(most),
            Message::Checked(largest),
            Message::CheckProblem(problem("")),
            Message::CheckProblem(problem(&"x".repeat(MAX_NAME))),
        ] {
            let bytes = encode(&m);
            assert!(bytes.len() <= MAX_MESSAGE, "{} bytes", bytes.len());
            assert_eq!(decode(&bytes), Ok(m));
        }
    }

    /// gamedata files what a check answers, and the helper that reads a hostile drive is not believed:
    /// an answer no import makes is no answer.
    #[test]
    fn an_answer_no_import_makes_is_refused() {
        type Spoil = fn(&mut Checked);
        let of_a_file: [(&str, Spoil); 14] = [
            ("the set's number", |c| c.set = MAX_CHECK as u16),
            ("no member", |c| c.members.clear()),
            ("a set's kind", |c| c.kind = EntryKind::Cue),
            ("a descriptor alone", |c| {
                c.members[0].name = "Game.cue".into();
            }),
            ("a second member", |c| {
                let mut m = c.members[0].clone();
                m.name = "b.sfc".into();
                c.members.push(m);
            }),
            ("a primary that is no member", |c| c.primary = 1),
            ("two discs", |c| c.discs = 2),
            ("no reading", |c| c.readings.clear()),
            ("too many readings", |c| {
                c.readings = vec![c.readings[0]; MAX_READINGS + 1];
            }),
            ("no reading of the whole file", |c| {
                c.readings.remove(0);
            }),
            ("another hash of the whole file", |c| {
                c.readings[0].sha1 = [9; 20];
            }),
            ("a header twice", |c| c.readings[1].header = 0),
            ("a header as long as the file", |c| {
                c.readings[1].header = 1536;
            }),
            ("a path", |c| c.members[0].name = "../Game.sfc".into()),
        ];
        let of_a_set: [(&str, Spoil); 6] = [
            ("too many members", |c| *c = checked_cue(MAX_MEMBERS + 1)),
            ("a set's readings", |c| {
                c.readings = checked_file().readings;
            }),
            ("the descriptor as primary", |c| c.primary = 0),
            ("a member twice", |c| {
                c.members[2].name = c.members[1].name.clone();
            }),
            ("a file's kind", |c| c.kind = EntryKind::File),
            ("a hidden name", |c| c.members[1].name = ".x.bin".into()),
        ];
        let cases = of_a_file.iter().map(|case| (checked_file(), case));
        for (mut checked, (why, spoil)) in
            cases.chain(of_a_set.iter().map(|case| (checked_cue(3), case)))
        {
            spoil(&mut checked);
            assert!(
                decode(&encode(&Message::Checked(checked))).is_err(),
                "{why}"
            );
        }
        let far = CheckProblem {
            set: MAX_CHECK as u16,
            problem: Problem::Unreadable,
            name: String::new(),
        };
        assert!(decode(&encode(&Message::CheckProblem(far))).is_err());
    }

    /// Every cut of an answer, and any one of its bytes changed, is refused or decodes; nothing panics.
    #[test]
    fn a_damaged_answer_or_request_never_panics() {
        let sets = Request::Check(vec![check_set("nes", 1), check_set("psx", 2)]);
        let messages = [
            encode(&Message::Checked(checked_file())),
            encode(&Message::Checked(checked_cue(3))),
        ];
        for good in &messages {
            for end in 0..good.len() {
                assert!(decode(&good[..end]).is_err(), "cut at {end}");
            }
        }
        for good in messages.iter().chain([&encode_request(&sets)]) {
            for at in 0..good.len() {
                for value in [0, 1, 0x7f, 0x80, 0xff] {
                    let mut bad = good.clone();
                    bad[at] = value;
                    let _ = (decode(&bad), decode_request(&bad));
                }
            }
        }
    }
}
