//! The wire between `ruya-gamedata` and the helper: `SOCK_SEQPACKET` messages on a connection the
//! socket unit accepted (`Accept=yes`: one helper process per import job). Numbers are
//! little-endian; a string is `len u16` and that many bytes of UTF-8.
//!
//! **Request** (exactly [`REQUEST_LEN`] bytes, with exactly two descriptors as `SCM_RIGHTS`: the
//! drive's folder first, then the job's staging folder `<job>/`): `version u8 = 1`,
//! `op u8 = 1` (import: walk, unpack, recognise, hash, stage). No path, no other argument.
//!
//! **Replies**, each one message of at most [`MAX_MESSAGE`] bytes, `version u8 = 1` then
//! `kind u8`:
//! - `1` problem: `code u8` ([`Problem`]), `path` (on the drive, as `ruya_romimport::names::shown`
//!   makes it), `inner` (in an archive, empty otherwise). Any number, as they happen.
//! - `2` archive: `path`. Sent before an archive is opened: when the connection then ends
//!   without `done` or `failed`, that archive ended the helper (its parser ran out of
//!   `MemoryMax` or the clock), and the client records it as `bad-archive`.
//! - `3` progress: `files u32` (staged so far), `bytes u64`. At most once a second.
//! - `4` entry: `kind u8` ([`EntryKind`]), `path`, `inner` (the descriptor's or the file's),
//!   `primary u16` (an index into the members), `discs u16` (the entry's discs, RUY-1591: an
//!   m3u's resolved discs, else 1; `ruya_ids::check_disc_count`), `count u16` (1 to
//!   [`MAX_MEMBERS`]), then per
//!   member `staged u32` (the file `<job>/<staged>`, decimal), `name` (the member's own file
//!   name, `ruya_fs::valid_file_name` and `ruya_ids::plain_text`), `size u64`, `sha1` (20
//!   bytes), `crc32 u32`, `md5` (16 bytes). Sent after the walk, the descriptor first.
//! - `5` done: `walked u32`, `entries u32`, `problems u32`, `bytes u64` (staged). The last
//!   message of a finished job.
//! - `6` failed: `code u8` ([`Failure`]). The last message of a job that ended early.
//! - `7` refused: `code u8` ([`Refusal`]). The only message of a connection that got no job.
//!
//! The decoder refuses an unknown version, kind or code, a string over its cap or not UTF-8, a
//! member name that is not a plain file name, a primary out of range, a disc count the members
//! cannot hold, a staged number twice in one entry and bytes after the end.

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
pub const VERSION: u8 = 1;
/// The one operation.
pub const OP_IMPORT: u8 = 1;
pub const REQUEST_LEN: usize = 2;
/// The descriptors of a request: the drive's folder, then the job's staging folder.
pub const REQUEST_FDS: usize = 2;
/// The largest message (an entry of 128 members with the longest names is about 42 KiB).
pub const MAX_MESSAGE: usize = 64 * 1024;

const K_PROBLEM: u8 = 1;
const K_ARCHIVE: u8 = 2;
const K_PROGRESS: u8 = 3;
const K_ENTRY: u8 = 4;
const K_DONE: u8 = 5;
const K_FAILED: u8 = 6;
const K_REFUSED: u8 = 7;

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
    },
    Entry(Entry),
    Done(Done),
    Failed(Failure),
    Refused(Refusal),
}

use ruya_seqpacket::Cursor;
/// A message or request that is not on the wire's grammar: the helpers' one wire error.
pub use ruya_seqpacket::WireError;

pub fn encode_request() -> [u8; REQUEST_LEN] {
    [VERSION, OP_IMPORT]
}

pub fn decode_request(bytes: &[u8]) -> Result<(), WireError> {
    match bytes {
        [VERSION, OP_IMPORT] => Ok(()),
        [VERSION, _] => Err(WireError("unknown operation")),
        [_, _] => Err(WireError("unknown version")),
        _ => Err(WireError("a request is two bytes")),
    }
}

fn put_str(out: &mut Vec<u8>, s: &str, cap: usize) {
    // The encoder's callers keep to the caps (`ruya_romimport::names::shown`, the name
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
        Message::Progress { files, bytes } => {
            out.push(K_PROGRESS);
            out.extend(files.to_le_bytes());
            out.extend(bytes.to_le_bytes());
        }
        Message::Entry(e) => {
            out.extend([K_ENTRY, e.kind as u8]);
            put_str(&mut out, &e.path, MAX_PATH);
            put_str(&mut out, &e.inner, MAX_PATH);
            out.extend(e.primary.to_le_bytes());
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
        }
        Message::Failed(f) => out.extend([K_FAILED, f.code()]),
        Message::Refused(r) => out.extend([K_REFUSED, r.code()]),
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
        },
        K_ENTRY => Message::Entry(decode_entry(&mut c)?),
        K_DONE => Message::Done(Done {
            walked: c.u32()?,
            entries: c.u32()?,
            problems: c.u32()?,
            bytes: c.u64()?,
        }),
        K_FAILED => {
            Message::Failed(Failure::from_code(c.u8()?).ok_or(WireError("unknown failure"))?)
        }
        K_REFUSED => {
            Message::Refused(Refusal::from_code(c.u8()?).ok_or(WireError("unknown refusal"))?)
        }
        _ => return Err(WireError("unknown kind")),
    };
    c.end()?;
    Ok(msg)
}

fn decode_entry(c: &mut Cursor) -> Result<Entry, WireError> {
    let kind = EntryKind::from_code(c.u8()?).ok_or(WireError("unknown entry kind"))?;
    let path = c.str(MAX_PATH)?;
    let inner = c.str(MAX_PATH)?;
    let primary = c.u16()?;
    let discs = c.u16()?;
    let count = usize::from(c.u16()?);
    if count == 0 || count > MAX_MEMBERS {
        return Err(WireError("an entry has 1 to 128 members"));
    }
    if usize::from(primary) >= count {
        return Err(WireError("the primary is not a member"));
    }
    let mut members: Vec<Member> = Vec::with_capacity(count);
    for _ in 0..count {
        let staged = c.u32()?;
        let name = c.str(MAX_NAME)?;
        if !ruya_fs::valid_file_name(&name) || !ruya_ids::plain_text(&name) {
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
            },
            Message::Entry(entry(3)),
            Message::Done(Done {
                walked: 9,
                entries: 2,
                problems: 1,
                bytes: 99,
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

    #[test]
    fn a_request_is_two_bytes() {
        assert_eq!(decode_request(&encode_request()), Ok(()));
        assert!(decode_request(&[VERSION]).is_err());
        assert!(decode_request(&[VERSION, OP_IMPORT, 0]).is_err());
        assert!(decode_request(&[2, OP_IMPORT]).is_err());
        assert!(decode_request(&[VERSION, 9]).is_err());
    }

    #[test]
    fn what_is_off_the_grammar_is_refused() {
        let good = encode(&Message::Entry(entry(2)));
        let mut trailing = good.clone();
        trailing.push(0);
        assert_eq!(decode(&trailing), Err(WireError("bytes after the end")));
        assert!(decode(&good[..good.len() - 1]).is_err());
        assert!(decode(&[2, K_DONE]).is_err(), "version");
        assert!(decode(&[VERSION, 99]).is_err(), "kind");
        assert!(
            decode(&[VERSION, K_PROBLEM, 0, 0, 0, 0, 0]).is_err(),
            "problem 0"
        );
        assert!(decode(&[VERSION, K_FAILED, 77]).is_err());
        let mut bad = entry(2);
        bad.primary = 2;
        assert!(
            decode(&encode(&Message::Entry(bad))).is_err(),
            "primary out of range"
        );
        let mut twice = entry(2);
        twice.members[1].staged = twice.members[0].staged;
        assert!(decode(&encode(&Message::Entry(twice))).is_err());
        for name in ["../x", ".hidden", "a/b", "a\u{202e}b"] {
            let mut e = entry(1);
            e.primary = 0;
            e.members[0].name = name.into();
            assert!(decode(&encode(&Message::Entry(e))).is_err(), "{name}");
        }
        let mut none = entry(1);
        none.members.clear();
        none.primary = 0;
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
        single.discs = 2;
        refused(single, "one member with two discs");
    }

    #[test]
    fn the_primary_hash_is_the_primary_members() {
        let e = entry(3);
        assert_eq!(e.sha1_hex(), e.members[1].hashes.sha1_hex());
    }
}
