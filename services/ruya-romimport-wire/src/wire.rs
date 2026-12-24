//! The wire between `ruya-gamedata` and the helper: `SOCK_SEQPACKET` messages on a connection the
//! socket unit accepted (`Accept=yes`: one helper process per request). Numbers are
//! little-endian; a string is `len u16` and that many bytes of UTF-8. Version 2 (ADR-048 A16) adds
//! the scan and the import's wanted groups.
//!
//! **Request** (one message of at most [`MAX_REQUEST`] bytes), `version u8` ([`VERSION`]), then `op u8`:
//! - `1` import (walk, unpack, recognise, hash, stage), with exactly two descriptors as
//!   `SCM_RIGHTS`: the drive's folder first, then the job's staging folder `<job>/`. Then
//!   `filter u8`: `0` every group, or `1` and `count u8` (1 to [`MAX_WANTED`]) groups, each a
//!   string: a system id (`ruya_ids::valid_system_id`) or `""` (the entries that need a system),
//!   none twice ([`Wanted`]). The helper stages only the entries of those groups and never a file
//!   that is not a game (A16 points 3 and 6).
//! - `2` scan, with exactly one descriptor: the drive's folder. Nothing follows. The helper reads
//!   names, sizes, set descriptors and archive headers only, and copies, hashes and stages nothing
//!   (A16 point 2).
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
//! The decoder refuses an unknown version, kind or code, a string over its cap or not UTF-8, a
//! member name that is not a plain file name, a primary or a boot member out of range, a disc count the members
//! cannot hold, a staged number twice in one entry, a group that is no system id, more missing
//! names than [`MAX_MISSING`], an `unchecked` that is not 0 or 1, or is 1 for a set or for an entry
//! of a system, and bytes after the end. Of a `path` and an `inner` it checks the
//! length only: who keeps one for a record passes it through [`crate::names::shown`].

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
pub const VERSION: u8 = 5;
pub const OP_IMPORT: u8 = 1;
pub const OP_SCAN: u8 = 2;
/// The most groups an import names (its `count u8`).
pub const MAX_WANTED: usize = u8::MAX as usize;
/// The largest request: an import of [`MAX_WANTED`] groups of the longest system id.
pub const MAX_REQUEST: usize = 4 + MAX_WANTED * (2 + ruya_ids::MAX_SYSTEM_ID);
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

/// What a connection asks.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Request {
    Import(Wanted),
    Scan,
}

impl Request {
    /// The descriptors that come with it: the drive's folder, and an import's staging folder.
    pub fn fds(&self) -> usize {
        match self {
            Request::Import(_) => 2,
            Request::Scan => 1,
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
}

use ruya_seqpacket::Cursor;
/// A message or request that is not on the wire's grammar: the helpers' one wire error.
pub use ruya_seqpacket::WireError;

const FILTER_EVERY: u8 = 0;
const FILTER_ONLY: u8 = 1;

pub fn encode_request(request: &Request) -> Vec<u8> {
    match request {
        Request::Scan => vec![VERSION, OP_SCAN],
        Request::Import(Wanted::Every) => vec![VERSION, OP_IMPORT, FILTER_EVERY],
        Request::Import(Wanted::Only(groups)) => {
            // More than MAX_WANTED is cut to a count the decoder refuses (0 is not a count).
            let count = u8::try_from(groups.len()).unwrap_or(0);
            let mut out = vec![VERSION, OP_IMPORT, FILTER_ONLY, count];
            for g in groups.iter().take(usize::from(count)) {
                put_str(&mut out, g, ruya_ids::MAX_SYSTEM_ID);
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
        OP_SCAN => Request::Scan,
        OP_IMPORT => match c.u8()? {
            FILTER_EVERY => Request::Import(Wanted::Every),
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
                Request::Import(Wanted::Only(groups))
            }
            _ => return Err(WireError("unknown filter")),
        },
        _ => return Err(WireError("unknown operation")),
    };
    c.end()?;
    Ok(request)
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

    fn only(groups: &[&str]) -> Request {
        Request::Import(Wanted::Only(groups.iter().map(|g| g.to_string()).collect()))
    }

    #[test]
    fn a_request_is_an_import_with_its_groups_or_a_scan() {
        let longest = "s".repeat(ruya_ids::MAX_SYSTEM_ID);
        for r in [
            Request::Scan,
            Request::Import(Wanted::Every),
            only(&["nes"]),
            only(&["", "psx", &longest]),
        ] {
            assert_eq!(decode_request(&encode_request(&r)), Ok(r));
        }
        assert_eq!(encode_request(&Request::Scan), [VERSION, OP_SCAN]);
        assert_eq!(Request::Scan.fds(), 1);
        assert_eq!(Request::Import(Wanted::Every).fds(), 2);
        // The most groups there can be, each of the longest id, fit the request's cap.
        let many: Vec<String> = (0..MAX_WANTED)
            .map(|n| format!("{n:0>width$}", width = ruya_ids::MAX_SYSTEM_ID))
            .collect();
        let bytes = encode_request(&Request::Import(Wanted::Only(many.clone())));
        assert!(bytes.len() <= MAX_REQUEST, "{} bytes", bytes.len());
        assert_eq!(
            decode_request(&bytes),
            Ok(Request::Import(Wanted::Only(many)))
        );
    }

    #[test]
    fn a_request_off_the_grammar_is_refused() {
        assert!(decode_request(&[]).is_err());
        assert!(decode_request(&[VERSION]).is_err());
        assert!(
            decode_request(&[VERSION, OP_SCAN, 0]).is_err(),
            "bytes after a scan"
        );
        assert!(decode_request(&[1, OP_IMPORT]).is_err(), "version 1");
        assert!(decode_request(&[VERSION, OP_IMPORT]).is_err(), "no filter");
        assert!(
            decode_request(&[VERSION, OP_IMPORT, 2]).is_err(),
            "filter 2"
        );
        assert!(decode_request(&[VERSION, 9]).is_err(), "op 9");
        assert!(
            decode_request(&[VERSION, OP_IMPORT, FILTER_ONLY, 0]).is_err(),
            "an empty list is not every group"
        );
        assert_eq!(
            encode_request(&Request::Import(Wanted::Only(Vec::new()))),
            [VERSION, OP_IMPORT, FILTER_ONLY, 0],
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
        assert!(decode_request(&encode_request(&Request::Import(Wanted::Only(too_many)))).is_err());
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
}
