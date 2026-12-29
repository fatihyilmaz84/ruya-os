//! The index of the collection's entries (ADR-048 A8, A10 points 3, 6 and 9): one JSON file in the
//! service's own state, `/var/lib/ruyaos/gamedata/index.json`, outside the collection, so the
//! collection holds nothing but `<system>/<entry-id>/<member>`. The mover (`mover.rs`, RUY-1310)
//! writes it, and so do Delete and FixMatch (RUY-1399) and SetSystem (ADR-048 A36), each through the one writer `Shared::write`
//! ([`Index::with_change`], [`Index::to_json`]); this module reads it, checks every
//! entry, and answers the pages and the filter of `ListEntries`.
//!
//! ```json
//! {"version": 1, "entries": [
//!   {"id": "<32 hex>", "system": "nes", "title": "Game", "region": "USA", "primary": 0,
//!    "discs": 1, "added": 1764460800, "match": "<40 hex>", "own_title": true,
//!    "members": [{"name": "Game (USA).nes", "size": 40976, "sha1": "<40 hex>"}]}]}
//! ```
//!
//! `discs` is the entry's disc count as the import helper resolved it (RUY-1591,
//! `ruya_romimport::sets::Set::discs`: an m3u's discs, else 1), held to its members by
//! `ruya_ids::check_disc_count`; every entry has it (not in production: an entry without it is
//! left out alone, below, owner 2026-11-27).
//!
//! `added` is when the mover copied the entry in, seconds since the epoch (the ROM Manager's
//! `added`, RUY-1366); every entry has it (not in production: no index without it is read, owner
//! 2026-11-27).
//!
//! `header` (absent: 0) is the bytes before the dump in a single file, its copier header (ADR-048
//! A23): the value the mover hashed the file with, so the member's `sha1` is of the bytes after it.
//! Only an entry of one member has one, and it is shorter than the file.
//!
//! `dumps` (absent: one reading) is the file's sha1 under every copier-header rule of systems.toml
//! when it was imported (ADR-048 A37): `[{"header": 0, "sha1": "<of the whole file>"}, {"header":
//! 512, "sha1": "<of the bytes after them>"}]`, for a file whose length some system's rule finds a
//! header in. Only an entry of one member has it: two or more readings of distinct headers, each
//! shorter than the file, 0 among them, and the entry's own `header` and `sha1` are one of them.
//! It is what [`Entry::filed`] takes the new system's hash from, so no file is read again; it is in
//! no record and no log. An entry without it (imported before A37, or a file of one reading) keeps
//! its own header and sha1 under every system.
//!
//! `match` (absent: unidentified) is the sha1 of the identification table's row the entry matched
//! (ADR-048 A14, RUY-1418, `ident.rs`): the row of its primary member's sha1, or the one FixMatch
//! chose. A match sets the entry's title and region from the row ([`Entry::matched`]), unless
//! `own_title` (absent: false) says the title is the player's (a FixMatch `title`), which every
//! later match keeps.
//!
//! An entry whose `system` is `""` needs a system (ADR-048 A11 point 6: its extension names no
//! system, or several): it is kept in the index and its files in the folder `needs-system/`
//! (`layout::NEEDS_SYSTEM_DIR`), but it is no entry of `ListEntries`, `CountEntries`
//! or `OpenEntry` (the A10 record's `system` is always a systems.toml id, and no app or Library
//! item can use it) until the player gives it one; the ROM Manager lists it (A12, `needs-system`).
//!
//! `locations` (absent: none) are the folders the console owns on drives (ADR-048 A42 point 6):
//! `{"id": "<32 hex>", "name": "<the drive's label>", "fs_uuid": "6257-3969", "size": 64000000000}` (`size`:
//! the drive's bytes when it was last there; absent or 0: not known), at most
//! [`MAX_PLACES`], each id and each file system UUID once. An entry's `location` (absent: the internal
//! collection) is the id of the one it is on; the entry is laid out there as inside. Whether a drive is
//! there now is never in this file: `locations.rs` keeps it in memory. A location that breaks a rule is
//! left out as an entry is (below), and an entry of a location this index does not have stays an entry,
//! not available: nothing says yet where it is.
//!
//! A file that is too big, is not JSON or is not version 1 makes the index unusable (`failed`; it
//! is never overwritten). An entry that breaks a rule (an id that is not an entry id or is written
//! twice, a system that is neither `""` nor in systems.toml, no member or more than `MAX_MEMBERS`,
//! a member name the layout refuses, that is not plain text or is written twice, a primary that names no member, members not
//! in the order `OpenRom` serves (a set's descriptor first and its primary a file the descriptor
//! names, ADR-048 A11 point 7: `ruya_ids::check_member_order`), no `discs` or one its members
//! cannot hold (`ruya_ids::check_disc_count`), a sha1 that
//! is not 40 lowercase hex digits, a title or region that is not plain text, a `match` that is not
//! a sha1, a `header` a set has or that is not shorter than its file, `dumps` that break their rules
//! above or are not of their shape) is left out alone, and the reason is logged; it is kept as the file wrote it and
//! written back unchanged, so no write of the index drops it (RUY-1310 review: a system
//! systems.toml stops listing comes back). The index keeps no crc32 or md5 (identification matches
//! the primary member's sha1 alone): a record's hashes hold the sha1 only.

use std::collections::{HashMap, HashSet};
use std::path::Path;

use serde::{Deserialize, Serialize};
use serde_json::value::RawValue;

use crate::entry_rules::{self, EntryFault, MemberRef};
use crate::status::Status;
use ruya_romfetch_wire::table::Row;
use ruya_systems::{display_text, Systems};

/// The index file in the service's state folder.
pub const INDEX_FILE: &str = "index.json";
/// The service's state folder (the unit's second StateDirectory).
pub const STATE_DIR: &str = "/var/lib/ruyaos/gamedata";
/// The largest index read, in bytes.
pub const MAX_INDEX: u64 = 64 * 1024 * 1024;
/// The most members an entry has (`ruya_ids::MAX_ENTRY_MEMBERS`, the one rule the door shares).
pub const MAX_MEMBERS: usize = ruya_ids::MAX_ENTRY_MEMBERS;
/// The longest title, in bytes.
pub const MAX_TITLE: usize = 256;
/// The longest region, in bytes.
pub const MAX_REGION: usize = 64;
/// The most entries one page has, and the most sha1s or ids a filter names (`ruya_ids::MAX_PAGE`,
/// the one number the door shares).
pub const MAX_PAGE: usize = ruya_ids::MAX_PAGE;
/// The location id of the internal collection, /var/lib/ruyaos/roms.
pub use ruya_ids::INTERNAL_LOCATION;
/// The most locations on drives (ADR-048 A42 point 2).
pub const MAX_PLACES: usize = 16;
/// The longest file system UUID, in bytes (ext4's is 36; vfat's 9, exfat's 9, ntfs' 16).
pub const MAX_FS_UUID: usize = 64;

/// A location on a drive as the index keeps it (module docs).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Place {
    /// 32 lowercase hex digits; the marker on the drive has it too.
    pub id: String,
    /// The drive's label when it was added; "" for one without.
    pub name: String,
    /// The UUID of its file system: which drive may be opened.
    pub fs_uuid: String,
    /// The drive's total size when it was last there, by Devices1; 0 while it is not known.
    pub size: u64,
}

impl Place {
    /// Whether the index can hold `uuid` as the UUID of a drive's file system.
    pub fn valid_uuid(uuid: &str) -> bool {
        display_text(uuid, MAX_FS_UUID)
    }
}

/// One member file of an entry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Member {
    pub name: String,
    pub size: u64,
    pub sha1: String,
}

/// The sha1 of a file's bytes after its first `header` (ADR-048 A37): one reading of it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Dump {
    pub header: u32,
    pub sha1: String,
}

/// One entry of the collection.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub id: String,
    pub system: String,
    pub title: String,
    pub region: Option<String>,
    /// Its members in OpenEntry's order (1 to `MAX_MEMBERS`).
    pub members: Vec<Member>,
    /// The member whose hashes are the record's (A10 point 6); always an index into `members`.
    primary: usize,
    /// Its discs (module docs), always one `ruya_ids::check_disc_count` accepts.
    discs: usize,
    /// The bytes before the dump in its one file (module docs), 0 for none and for a set.
    header: u32,
    /// Its one file's hash under every header rule (module docs); empty for one reading and a set.
    dumps: Vec<Dump>,
    /// When the mover copied it in, seconds since the epoch.
    pub added: u64,
    /// The sha1 of the identification table's row it matched (module docs); `None`: unidentified.
    matched: Option<String>,
    /// The title is the player's (a FixMatch `title`): a match keeps it.
    own_title: bool,
    /// The location on a drive it is at (module docs); `None`: the internal collection.
    location: Option<String>,
}

impl Entry {
    /// Where it is: [`INTERNAL_LOCATION`] or the id of a location on a drive, all of it. Whether it
    /// can be opened there now is `Collection::reach`'s.
    pub fn location(&self) -> &str {
        self.location.as_deref().unwrap_or(INTERNAL_LOCATION)
    }

    /// The location on a drive it is at; `None` in the internal collection.
    pub fn place(&self) -> Option<&str> {
        self.location.as_deref()
    }

    /// It matched a row of its system's identification table (`ident.rs`).
    pub fn identified(&self) -> bool {
        self.matched.is_some()
    }

    /// The matched row's id, its sha1 (the ManageEntry record's `match`); `""` when unidentified.
    pub fn match_id(&self) -> &str {
        self.matched.as_deref().unwrap_or("")
    }

    /// The title is the player's (a FixMatch `title`), which a match keeps.
    pub fn own_title(&self) -> bool {
        self.own_title
    }

    /// The primary member (A10 point 6: the file itself; for a cue or a gdi the largest
    /// data track (A26 point 3, A29 point 1); for an m3u the first disc's primary), whose sha1 is the
    /// record's `hashes.sha1`.
    pub fn primary(&self) -> &Member {
        &self.members[self.primary]
    }

    /// The bytes of every member: a set is one entry and its size is all of it.
    pub fn bytes(&self) -> u64 {
        self.members
            .iter()
            .fold(0, |sum, m| sum.saturating_add(m.size))
    }

    /// True for an entry that needs a system (`system` is `""`, module docs): no call but the
    /// manager's serves it.
    pub fn needs_system(&self) -> bool {
        self.system.is_empty()
    }

    /// The primary member's place in `members`.
    pub fn primary_index(&self) -> usize {
        self.primary
    }

    /// Its discs, the import helper's count (module docs).
    pub fn discs(&self) -> usize {
        self.discs
    }

    /// The bytes before the dump in its primary member, a copier header (ADR-048 A23); 0 for none.
    /// Its sha1 is of the bytes after them.
    pub fn header(&self) -> u32 {
        self.header
    }

    /// An entry from its parts, by the rules the index file is read with (`check_entry`), so the
    /// mover can only make an entry the index takes back. `Err` says which rule it breaks.
    pub fn new(
        id: String,
        system: String,
        title: String,
        shape: Shape,
        members: Vec<Member>,
        added: u64,
        systems: &Systems,
    ) -> Result<Entry, String> {
        check_entry(
            EntryDoc {
                id,
                system,
                title,
                region: None,
                primary: shape.primary,
                discs: Some(shape.discs),
                header: shape.header,
                dumps: None,
                added,
                matched: None,
                own_title: false,
                location: None,
                members: members
                    .into_iter()
                    .map(|m| MemberDoc {
                        name: m.name,
                        size: m.size,
                        sha1: m.sha1,
                    })
                    .collect(),
            },
            systems,
        )
    }

    /// The document of this entry, which `check_entry` reads back: each change below is made on it,
    /// so a change can only make an entry the index takes back.
    fn doc(&self) -> EntryDoc {
        EntryDoc {
            id: self.id.clone(),
            system: self.system.clone(),
            title: self.title.clone(),
            region: self.region.clone(),
            primary: self.primary,
            discs: Some(self.discs),
            header: self.header,
            dumps: (!self.dumps.is_empty()).then(|| {
                let doc = |d: &Dump| DumpDoc {
                    header: d.header,
                    sha1: d.sha1.clone(),
                };
                DumpsDoc::Read(self.dumps.iter().map(doc).collect())
            }),
            added: self.added,
            matched: self.matched.clone(),
            own_title: self.own_title,
            location: self.location.clone(),
            members: self
                .members
                .iter()
                .map(|m| MemberDoc {
                    name: m.name.clone(),
                    size: m.size,
                    sha1: m.sha1.clone(),
                })
                .collect(),
        }
    }

    /// This entry with the player's `title` (FixMatch `title`, RUY-1399), which every later match
    /// keeps (RUY-1418); every other part as it is. `Err` says which rule of the file it breaks.
    pub fn titled(&self, title: &str, systems: &Systems) -> Result<Entry, String> {
        let mut doc = self.doc();
        doc.title = title.to_owned();
        doc.own_title = true;
        check_entry(doc, systems)
    }

    /// This entry with the readings the mover made of its file (`dumps`, module docs): kept when
    /// there is more than one. `Err` says which rule of the file it breaks.
    pub fn with_dumps(&self, dumps: Vec<Dump>, systems: &Systems) -> Result<Entry, String> {
        let mut doc = self.doc();
        let read = |d: Dump| DumpDoc {
            header: d.header,
            sha1: d.sha1,
        };
        doc.dumps =
            (dumps.len() > 1).then(|| DumpsDoc::Read(dumps.into_iter().map(read).collect()));
        check_entry(doc, systems)
    }

    /// This entry filed under `system` (SetSystem, ADR-048 A36): its match is dropped, as it
    /// named a row of the other system's table, so the entry is unidentified there until it
    /// matches again; title and region stay. Its header and sha1 become the reading the rule of
    /// `system` names (A37 point 3), from `dumps`: no file is read. One `dumps` lacks (a rule newer
    /// than the import) is the whole file's; an entry without `dumps` keeps its own
    /// ([`Entry::read_by_rule`] is then false). `Err` says which rule of the file it breaks.
    pub fn filed(&self, system: &str, systems: &Systems) -> Result<Entry, String> {
        let mut doc = self.doc();
        doc.system = system.to_owned();
        doc.matched = None;
        let named = header_of(systems, system, &self.members);
        let reading = |header| self.dumps.iter().find(|d| d.header == header);
        if let (Some(dump), [file]) = (
            reading(named).or_else(|| reading(0)),
            doc.members.as_mut_slice(),
        ) {
            doc.header = dump.header;
            file.sha1.clone_from(&dump.sha1);
        }
        check_entry(doc, systems)
    }

    /// This entry at the location `place`, `None` for the internal collection (`relocate.rs`); every other
    /// part as it is. `Err` says which rule of the file it breaks.
    pub fn moved_to(&self, place: Option<&str>, systems: &Systems) -> Result<Entry, String> {
        let mut doc = self.doc();
        doc.location = place.map(str::to_owned);
        check_entry(doc, systems)
    }

    /// The sha1 of its whole file when its own is of the bytes after a header; `None` when its own is
    /// the whole file's, or when no such reading was made (no `dumps`).
    pub fn whole_sha1(&self) -> Option<&str> {
        let whole = self.dumps.iter().find(|d| d.header == 0)?;
        (self.header != 0).then_some(whole.sha1.as_str())
    }

    /// Its header is the one the rule of its system names for its file. False when its import made
    /// no such reading (ADR-048 A37 point 6).
    pub fn read_by_rule(&self, systems: &Systems) -> bool {
        self.header == header_of(systems, &self.system, &self.members)
    }

    /// This entry matched to `row` of its system's identification table (ADR-048 A14, RUY-1418):
    /// `match` is the row's sha1, the region the row's (absent when the row names none), and the
    /// title the row's unless it is the player's (`own_title`). A multi-disc set
    /// ([`Entry::is_multi_disc`]) matches through its first disc, whose row a dat names
    /// "Game (Region) (Disc 1)": the set is the whole game, so its title drops the `(Disc N)`
    /// group ([`without_disc_group`]). `Err` says which rule of the file it breaks (a checked row
    /// breaks none: its title and region are display text within the index's caps).
    pub fn matched(&self, row: &Row, systems: &Systems) -> Result<Entry, String> {
        let mut doc = self.doc();
        doc.matched = Some(row.sha1.clone());
        doc.region = Some(row.region.clone()).filter(|r| !r.is_empty());
        if !self.own_title {
            doc.title = if self.is_multi_disc() {
                without_disc_group(&row.title)
            } else {
                row.title.clone()
            };
        }
        check_entry(doc, systems)
    }

    /// A multi-disc set: it holds more than one disc (its `discs`, the import's count; RUY-1590).
    /// An m3u of one disc is not: it is that disc alone, so a "(Disc 1)" its row names stays.
    pub fn is_multi_disc(&self) -> bool {
        self.discs > 1
    }

    /// The bytes this new entry adds to the index file (its JSON and the comma before it) once its
    /// file is read after each of `headers` ([`Entry::with_dumps`]): known before the copy, as every
    /// sha1 is as long as the one it has.
    pub fn encoded_len(&self, headers: &[u32]) -> u64 {
        let mut out = EntryOut::of(self);
        if headers.len() > 1 {
            let sha1 = &self.primary().sha1;
            let dump = |header: &u32| DumpOut {
                header: *header,
                sha1,
            };
            out.dumps = headers.iter().map(dump).collect();
        }
        serde_json::to_vec(&out).map_or(u64::MAX, |v| v.len() as u64 + 1)
    }
}

/// The copier header of an entry of `system` with these members (ADR-048 A23): a single file's by
/// the one rule (`Systems::header_len`), none for a set (point 3).
pub(crate) fn header_of(systems: &Systems, system: &str, members: &[Member]) -> u32 {
    match members {
        // Below `ruya_systems::MAX_HEADER_MOD`: it fits.
        [one] => systems.header_len(system, one.size) as u32,
        _ => 0,
    }
}

/// `title` without its disc groups: every `(Disc N...)` group (Redump's "(Disc 1)", TOSEC's
/// "(Disc 1 of 3)") and the space before it, so "Saga (Europe) (Disc 1)" is "Saga (Europe)".
/// A title that is nothing but a disc group stays as it is (an entry needs a title).
fn without_disc_group(title: &str) -> String {
    let mut out = String::with_capacity(title.len());
    let mut rest = title;
    while let Some(open) = rest.find('(') {
        let inner = &rest[open + 1..];
        let disc = inner
            .strip_prefix("Disc ")
            .filter(|n| n.starts_with(|c: char| c.is_ascii_digit()));
        match (disc, inner.find(')')) {
            (Some(_), Some(close)) => {
                out.push_str(rest[..open].trim_end_matches(' '));
                rest = &inner[close + 1..];
            }
            _ => {
                out.push_str(&rest[..=open]);
                rest = inner;
            }
        }
    }
    out.push_str(rest);
    if out.trim().is_empty() {
        title.to_owned()
    } else {
        out
    }
}

/// Where an entry's record is among its members (`Entry::new`): the primary member (A10 point 6)
/// and the disc count (module docs), as the import helper gave them, and the copier header the
/// mover hashes the entry's file with (`Systems::header_len`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Shape {
    pub primary: usize,
    pub discs: usize,
    pub header: u32,
}

impl Shape {
    /// A single file: its own primary, one disc, no copier header.
    pub const SINGLE: Shape = Shape {
        primary: 0,
        discs: 1,
        header: 0,
    };
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // the file: version, locations and entries
struct IndexDoc {
    version: u32,
    /// As the entries: each as written.
    #[serde(default)]
    locations: Vec<Box<RawValue>>,
    /// Each entry as written, so one that is left out can be written back as it was.
    #[serde(default)]
    entries: Vec<Box<RawValue>>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)] // a location
struct PlaceDoc {
    id: String,
    name: String,
    fs_uuid: String,
    #[serde(default)]
    size: u64,
}

impl PlaceDoc {
    fn of(p: &Place) -> PlaceDoc {
        PlaceDoc {
            id: p.id.clone(),
            name: p.name.clone(),
            fs_uuid: p.fs_uuid.clone(),
            size: p.size,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // an entry
struct EntryDoc {
    id: String,
    system: String,
    title: String,
    #[serde(default)]
    region: Option<String>,
    #[serde(default)]
    primary: usize,
    /// Required: `None` (absent) leaves the entry out alone (module docs), where a missing
    /// field would make the whole file unusable.
    #[serde(default)]
    discs: Option<usize>,
    #[serde(default)]
    header: u32,
    #[serde(default)]
    dumps: Option<DumpsDoc>,
    added: u64,
    #[serde(default, rename = "match")]
    matched: Option<String>,
    #[serde(default)]
    own_title: bool,
    #[serde(default)]
    location: Option<String>,
    members: Vec<MemberDoc>,
}

/// `dumps` as written. One of another shape leaves its entry out alone (module docs), where the
/// type alone would make the whole file unusable.
#[derive(Deserialize)]
#[serde(untagged)]
enum DumpsDoc {
    Read(Vec<DumpDoc>),
    Damaged(serde::de::IgnoredAny),
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // a reading
struct DumpDoc {
    header: u32,
    sha1: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // a member
struct MemberDoc {
    name: String,
    size: u64,
    sha1: String,
}

/// The file as the mover writes it (the shape `IndexDoc` reads).
#[derive(Serialize)]
struct IndexOut<'a> {
    version: u32,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    locations: Vec<PlaceOut<'a>>,
    entries: Vec<Out<'a>>,
}

/// One location of the written file: a checked one, or a kept one as it was read.
#[derive(Serialize)]
#[serde(untagged)]
enum PlaceOut<'a> {
    Place(PlaceDoc),
    Kept(&'a RawValue),
}

/// One entry of the written file: a checked entry, or a kept one as it was read.
#[derive(Serialize)]
#[serde(untagged)]
enum Out<'a> {
    Entry(EntryOut<'a>),
    Kept(&'a RawValue),
}

#[derive(Serialize)]
struct EntryOut<'a> {
    id: &'a str,
    system: &'a str,
    title: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    region: Option<&'a str>,
    primary: usize,
    discs: usize,
    #[serde(skip_serializing_if = "is_zero")]
    header: u32,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    dumps: Vec<DumpOut<'a>>,
    added: u64,
    #[serde(rename = "match", skip_serializing_if = "Option::is_none")]
    matched: Option<&'a str>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    own_title: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    location: Option<&'a str>,
    members: Vec<MemberOut<'a>>,
}

#[derive(Serialize)]
struct DumpOut<'a> {
    header: u32,
    sha1: &'a str,
}

#[derive(Serialize)]
struct MemberOut<'a> {
    name: &'a str,
    size: u64,
    sha1: &'a str,
}

fn is_zero(n: &u32) -> bool {
    *n == 0
}

impl<'a> EntryOut<'a> {
    fn of(e: &'a Entry) -> EntryOut<'a> {
        EntryOut {
            id: &e.id,
            system: &e.system,
            title: &e.title,
            region: e.region.as_deref(),
            primary: e.primary,
            discs: e.discs,
            header: e.header,
            dumps: e
                .dumps
                .iter()
                .map(|d| DumpOut {
                    header: d.header,
                    sha1: &d.sha1,
                })
                .collect(),
            added: e.added,
            matched: e.matched.as_deref(),
            own_title: e.own_title,
            location: e.location.as_deref(),
            members: e
                .members
                .iter()
                .map(|m| MemberOut {
                    name: &m.name,
                    size: m.size,
                    sha1: &m.sha1,
                })
                .collect(),
        }
    }
}

/// What one write of the index changes (`Index::with_change`, through `Shared::write`, the one
/// writer): an import's new entries, FixMatch's corrected entry and
/// SetSystem's filed ones (the same ids), Delete's ids, and the location of an AddLocation or a
/// RemoveLocation.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Change {
    pub added: Vec<Entry>,
    pub replaced: Vec<Entry>,
    pub removed: Vec<String>,
    pub place: Option<PlaceChange>,
}

/// A change of the locations on drives.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PlaceChange {
    /// This location, new or in place of the one with its id.
    Put(Place),
    /// The location of this id goes; its entries are the change's `removed`.
    Drop(String),
}

/// The entries, ordered by system, then title, then id.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Index {
    entries: Vec<Entry>,
    /// Entry id -> its place in `entries` (40 000 entries: one lookup, not a scan).
    by_id: HashMap<String, usize>,
    /// The entries left out, as the file wrote them (RUY-1310 review): `to_json` writes them back
    /// unchanged, so a write of the index never drops a record a rule refused today (a system
    /// systems.toml no longer lists comes back when it lists it again).
    kept: Vec<String>,
    /// The ids those kept entries carry (where they have one): no new entry takes one.
    kept_ids: std::collections::HashSet<String>,
    /// The locations on drives, as the file lists them (module docs).
    places: Vec<Place>,
    /// The locations left out, as the file wrote them; written back like `kept`.
    kept_places: Vec<String>,
    /// There was no index file to read and none has been written since: what it does not hold may
    /// only be lost. A write builds a new index, which has this `false`.
    absent: bool,
}

/// The sentence of the left-out list for a fault of the shared entry rules.
fn fault_sentence(fault: &EntryFault, members: &[MemberRef<'_>]) -> String {
    match *fault {
        EntryFault::Count(n) => format!("{n} members, not 1 to {MAX_MEMBERS}"),
        EntryFault::Order(why) => why.to_string(),
        EntryFault::Discs(why) => why.to_string(),
        EntryFault::NotFileName(at) | EntryFault::NotPlainText(at) => {
            format!(
                "the member name {:?} is not a plain file name",
                members[at].0
            )
        }
        EntryFault::NameTwice(at) => format!("the member {:?} is written twice", members[at].0),
        EntryFault::BadSha1(at) => format!("the member {:?} has no valid sha1", members[at].0),
    }
}

/// The checked `dumps` of an entry of these members and this `header` (module docs), or which of
/// their rules they break.
fn check_dumps(
    dumps: Option<DumpsDoc>,
    header: u32,
    members: &[MemberDoc],
) -> Result<Vec<Dump>, String> {
    let dumps = match dumps {
        None => return Ok(Vec::new()),
        Some(DumpsDoc::Read(dumps)) => dumps,
        Some(DumpsDoc::Damaged(_)) => return Err("its dumps are not a list of readings".into()),
    };
    let [file] = members else {
        return Err("it is a set and has dumps".into());
    };
    let mut headers = std::collections::HashSet::new();
    for d in &dumps {
        if !ruya_ids::valid_sha1(&d.sha1) {
            return Err("one of its dumps has no valid sha1".into());
        }
        if d.header > 0 && u64::from(d.header) >= file.size {
            return Err("one of its dumps has a header not shorter than its file".into());
        }
        if !headers.insert(d.header) {
            return Err("two of its dumps have one header".into());
        }
    }
    if dumps.len() < 2 || !headers.contains(&0) {
        return Err("its dumps are not the whole file's and another".into());
    }
    if !dumps
        .iter()
        .any(|d| d.header == header && d.sha1 == file.sha1)
    {
        return Err("its header and sha1 are none of its dumps".into());
    }
    let dump = |d: DumpDoc| Dump {
        header: d.header,
        sha1: d.sha1,
    };
    Ok(dumps.into_iter().map(dump).collect())
}

/// The checked location `doc`, `before` the ones above it, or why it is left out (module docs).
fn check_place(doc: PlaceDoc, before: &[Place]) -> Result<Place, String> {
    if !ruya_ids::valid_entry_id(&doc.id) {
        return Err("its id is not 32 lowercase hex digits".into());
    }
    if !(doc.name.is_empty() || display_text(&doc.name, crate::volume::MAX_LABEL)) {
        return Err("its name is too long or not plain text".into());
    }
    if !Place::valid_uuid(&doc.fs_uuid) {
        return Err("its file system UUID is empty, too long or not plain text".into());
    }
    if before.iter().any(|p| p.id == doc.id) {
        return Err("its id is written twice".into());
    }
    if before.iter().any(|p| p.fs_uuid == doc.fs_uuid) {
        return Err("its drive has a location already".into());
    }
    if before.len() >= MAX_PLACES {
        return Err(format!("more than {MAX_PLACES} locations"));
    }
    Ok(Place {
        id: doc.id,
        name: doc.name,
        fs_uuid: doc.fs_uuid,
        size: doc.size,
    })
}

/// The kept texts as they are written back. Each was one valid JSON value of the file read.
fn kept_json(kept: &[String]) -> Vec<Box<RawValue>> {
    kept.iter()
        .map(|raw| RawValue::from_string(raw.clone()).expect("a kept value is JSON"))
        .collect()
}

/// Why one entry of the file is left out.
fn check_entry(doc: EntryDoc, systems: &Systems) -> Result<Entry, String> {
    if !ruya_ids::valid_entry_id(&doc.id) {
        return Err("its id is not 32 lowercase hex digits".into());
    }
    // "" is an entry that needs a system (module docs).
    if !doc.system.is_empty() && !systems.contains(&doc.system) {
        return Err(format!(
            "its system {:?} is not in systems.toml",
            doc.system
        ));
    }
    let discs = doc.discs.ok_or("it has no disc count")?;
    // The shape rules the mover writes an entry with (`entry_rules.rs`, RUY-1532).
    let refs: Vec<MemberRef<'_>> = doc
        .members
        .iter()
        .map(|m| (m.name.as_str(), m.sha1.as_str()))
        .collect();
    entry_rules::check_shape(&refs, doc.primary, discs)
        .map_err(|fault| fault_sentence(&fault, &refs))?;
    if !display_text(&doc.title, MAX_TITLE) {
        return Err("its title is empty, too long or not plain text".into());
    }
    if let Some(region) = &doc.region {
        if !display_text(region, MAX_REGION) {
            return Err("its region is empty, too long or not plain text".into());
        }
    }
    if doc
        .matched
        .as_deref()
        .is_some_and(|m| !ruya_ids::valid_sha1(m))
    {
        return Err("its match is not 40 lowercase hex digits".into());
    }
    if doc
        .location
        .as_deref()
        .is_some_and(|l| !ruya_ids::valid_entry_id(l))
    {
        return Err("its location is not 32 lowercase hex digits".into());
    }
    entry_rules::check_members(&refs).map_err(|fault| fault_sentence(&fault, &refs))?;
    if doc.header > 0 {
        match doc.members.as_slice() {
            [one] if u64::from(doc.header) < one.size => {}
            [_] => return Err("its header is not shorter than its file".into()),
            _ => return Err("it is a set and has a header".into()),
        }
    }
    let dumps = check_dumps(doc.dumps, doc.header, &doc.members)?;
    let members: Vec<Member> = doc
        .members
        .into_iter()
        .map(|m| Member {
            name: m.name,
            size: m.size,
            sha1: m.sha1,
        })
        .collect();
    Ok(Entry {
        id: doc.id,
        system: doc.system,
        title: doc.title,
        region: doc.region,
        members,
        primary: doc.primary,
        discs,
        header: doc.header,
        dumps,
        added: doc.added,
        matched: doc.matched,
        own_title: doc.own_title,
        location: doc.location,
    })
}

impl Index {
    /// The index of the text of an index file, and one line per entry left out (module docs).
    pub fn parse(text: &str, systems: &Systems) -> Result<(Index, Vec<String>), String> {
        if text.len() as u64 > MAX_INDEX {
            return Err(format!("{} bytes, more than {MAX_INDEX}", text.len()));
        }
        let doc: IndexDoc = serde_json::from_str(text).map_err(|e| e.to_string())?;
        if doc.version != 1 {
            return Err(format!("version {}, not 1", doc.version));
        }
        let mut entries: Vec<Entry> = Vec::with_capacity(doc.entries.len());
        let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
        let mut left_out = Vec::new();
        let (mut places, mut kept_places) = (Vec::new(), Vec::new());
        for (n, raw) in doc.locations.into_iter().enumerate() {
            let p: PlaceDoc = serde_json::from_str(raw.get()).map_err(|e| e.to_string())?;
            let id = p.id.clone();
            match check_place(p, &places) {
                Ok(place) => places.push(place),
                Err(why) => {
                    left_out.push(format!("location {n} ({id:?}): {why}"));
                    kept_places.push(raw.get().to_owned());
                }
            }
        }
        let (mut kept, mut kept_ids) = (Vec::new(), std::collections::HashSet::new());
        for (n, raw) in doc.entries.into_iter().enumerate() {
            // An entry that is not of the file's shape makes the file unusable, as before.
            let e: EntryDoc = serde_json::from_str(raw.get()).map_err(|e| e.to_string())?;
            let id = e.id.clone();
            let why = match check_entry(e, systems) {
                Ok(entry) if !seen.insert(entry.id.clone()) => "its id is written twice".to_owned(),
                Ok(entry) => {
                    entries.push(entry);
                    continue;
                }
                Err(why) => why,
            };
            left_out.push(format!("entry {n} ({id:?}): {why}"));
            kept_ids.insert(id);
            kept.push(raw.get().to_owned());
        }
        let mut index = Index::of(entries);
        index.kept = kept;
        index.kept_ids = kept_ids;
        index.places = places;
        index.kept_places = kept_places;
        Ok((index, left_out))
    }

    /// The index of these entries (ids unique), in its order; nothing kept.
    fn of(mut entries: Vec<Entry>) -> Index {
        entries.sort_by(|a, b| (&a.system, &a.title, &a.id).cmp(&(&b.system, &b.title, &b.id)));
        let by_id = entries
            .iter()
            .enumerate()
            .map(|(i, e)| (e.id.clone(), i))
            .collect();
        Index {
            entries,
            by_id,
            ..Index::default()
        }
    }

    /// The locations on drives, in the file's order.
    pub fn places(&self) -> &[Place] {
        &self.places
    }

    /// The location on the drive whose file system has this UUID.
    pub fn place_on(&self, fs_uuid: &str) -> Option<&Place> {
        self.places.iter().find(|p| p.fs_uuid == fs_uuid)
    }

    /// The ids of the kept (left-out) entries that carry one.
    pub fn kept_ids(&self) -> &std::collections::HashSet<String> {
        &self.kept_ids
    }

    /// Whether an entry or a location of the file was left out (kept as the file has it).
    pub fn has_left_out(&self) -> bool {
        !self.kept.is_empty() || !self.kept_places.is_empty()
    }

    /// True when an entry has `id`, a kept (left-out) one included: the mover draws another.
    pub fn has_id(&self, id: &str) -> bool {
        self.by_id.contains_key(id) || self.kept_ids.contains(id)
    }

    /// This index with `change` made (`Shared::write`): its removed ids gone, its replaced entries
    /// in place of the ones with their ids, its added entries in. A broken invariant of the writer
    /// is logged and that part dropped: an added id an entry has already (the mover draws ids no
    /// entry has), a replaced id no entry has, a location that breaks a rule of the file
    /// ([`check_place`]). What was left out stays as it was.
    pub fn with_change(&self, change: Change) -> Index {
        let removed: std::collections::HashSet<&str> =
            change.removed.iter().map(String::as_str).collect();
        let mut replaced: HashMap<String, Entry> = change
            .replaced
            .into_iter()
            .map(|e| (e.id.clone(), e))
            .collect();
        let mut entries: Vec<Entry> = self
            .entries
            .iter()
            .filter(|e| !removed.contains(e.id.as_str()))
            .map(|e| replaced.remove(&e.id).unwrap_or_else(|| e.clone()))
            .collect();
        for id in replaced.keys() {
            eprintln!("ruya-gamedata: index: the changed entry {id} is not there; left out");
        }
        let mut new_ids = std::collections::HashSet::new();
        for e in change.added {
            if self.has_id(&e.id) || !new_ids.insert(e.id.clone()) {
                eprintln!(
                    "ruya-gamedata: index: the new entry {} is there already; left out",
                    e.id
                );
                continue;
            }
            entries.push(e);
        }
        let mut next = Index::of(entries);
        next.kept = self.kept.clone();
        next.kept_ids = self.kept_ids.clone();
        next.places = self.places_with(change.place);
        next.kept_places = self.kept_places.clone();
        next
    }

    fn places_with(&self, change: Option<PlaceChange>) -> Vec<Place> {
        let mut places = self.places.clone();
        match change {
            None => {}
            Some(PlaceChange::Drop(id)) => places.retain(|p| p.id != id),
            Some(PlaceChange::Put(place)) => {
                let at = places.iter().position(|p| p.id == place.id);
                let others: Vec<Place> = places
                    .iter()
                    .filter(|p| p.id != place.id)
                    .cloned()
                    .collect();
                match (check_place(PlaceDoc::of(&place), &others), at) {
                    (Ok(place), Some(at)) => places[at] = place,
                    (Ok(place), None) => places.push(place),
                    (Err(why), _) => eprintln!(
                        "ruya-gamedata: index: the location {} is left out: {why}",
                        place.id
                    ),
                }
            }
        }
        places
    }

    /// The text of the index file of this index (version 1, compact): its locations and its
    /// entries, each followed by the left-out ones exactly as they were read.
    pub fn to_json(&self) -> String {
        let (kept, kept_places) = (kept_json(&self.kept), kept_json(&self.kept_places));
        let doc = IndexOut {
            version: 1,
            locations: self
                .places
                .iter()
                .map(|p| PlaceOut::Place(PlaceDoc::of(p)))
                .chain(kept_places.iter().map(|raw| PlaceOut::Kept(raw)))
                .collect(),
            entries: self
                .entries
                .iter()
                .map(|e| Out::Entry(EntryOut::of(e)))
                .chain(kept.iter().map(|raw| Out::Kept(raw)))
                .collect(),
        };
        // Strings, numbers, lists and JSON already checked: serialising cannot fail.
        serde_json::to_string(&doc).expect("the index serialises")
    }

    /// Whether a page of `filter` could wrongly say that an entry it names by id is gone
    /// (RUY-2455): `ids` asks and there was no index file, or one of them was left out of it.
    pub fn may_miss(&self, filter: &ManageFilter) -> bool {
        filter
            .keys
            .ids
            .as_ref()
            .is_some_and(|ids| !ids.is_empty() && (self.absent || !ids.is_disjoint(&self.kept_ids)))
    }

    /// Every entry, those that need a system included, in the index's order.
    pub fn all(&self) -> &[Entry] {
        &self.entries
    }

    /// The index file in `state` (no file: an empty index, which cannot say that an id is gone,
    /// [`Self::may_miss`]; a link or anything but a regular file is refused).
    pub fn read(state: &Path, systems: &Systems) -> Result<(Index, Vec<String>), String> {
        let shown = state.join(INDEX_FILE).display().to_string();
        let dir = ruya_fs::Dir::open(state).map_err(|e| format!("{}: {e}", state.display()))?;
        let bytes = match dir.read(Path::new(INDEX_FILE), MAX_INDEX) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                let absent = Index {
                    absent: true,
                    ..Index::default()
                };
                return Ok((absent, Vec::new()));
            }
            Err(e) => return Err(format!("{shown}: {e}")),
        };
        let text = String::from_utf8(bytes).map_err(|_| format!("{shown}: not UTF-8"))?;
        Index::parse(&text, systems).map_err(|e| format!("{shown}: {e}"))
    }

    /// The entry `id`, one that needs a system included.
    pub fn get(&self, id: &str) -> Option<&Entry> {
        self.by_id.get(id).map(|&i| &self.entries[i])
    }

    /// The entry `id` when the GameData1 calls serve it: not one that needs a system.
    pub fn served(&self, id: &str) -> Option<&Entry> {
        self.get(id).filter(|e| !e.needs_system())
    }

    /// One page of the entries `filter` takes: `offset` of them skipped, at most `limit` (capped
    /// at `MAX_PAGE`) returned.
    pub fn page(&self, filter: &Filter, offset: u32, limit: u32) -> Vec<&Entry> {
        self.page_of(|e| filter.takes(e), offset, limit)
    }

    /// One page of the manager's entries (`ManageList`): those that need a system included.
    /// `available` says whether an entry can be opened now (`Collection::reach`).
    pub fn manage_page(
        &self,
        filter: &ManageFilter,
        available: impl Fn(&Entry) -> bool,
        offset: u32,
        limit: u32,
    ) -> Vec<&Entry> {
        self.page_of(|e| filter.takes(e, &available), offset, limit)
    }

    fn page_of(&self, takes: impl Fn(&Entry) -> bool, offset: u32, limit: u32) -> Vec<&Entry> {
        let limit = (limit as usize).min(MAX_PAGE);
        self.entries
            .iter()
            .filter(|e| takes(e))
            .skip(offset as usize)
            .take(limit)
            .collect()
    }

    /// How many entries `filter` takes and the bytes of all their members (a set counts once).
    pub fn count(&self, filter: &Filter) -> (u64, u64) {
        count_of(self.entries.iter().filter(|e| filter.takes(e)))
    }

    /// How many entries each system has and the bytes of all their members, in one pass (a set
    /// counts once; an entry that needs a system is under `""`).
    pub fn per_system(&self) -> HashMap<&str, (u64, u64)> {
        let mut counts: HashMap<&str, (u64, u64)> = HashMap::new();
        for e in &self.entries {
            let (n, bytes) = counts.entry(e.system.as_str()).or_default();
            *n += 1;
            *bytes = bytes.saturating_add(e.bytes());
        }
        counts
    }

    /// What each location holds, in one pass: its games (entries with a system), the entries that
    /// need one, and the bytes of every member of both (a set counts once; ADR-048 A20 point 8). A
    /// location that holds nothing is not in it.
    pub fn by_location(&self) -> HashMap<&str, Held> {
        let mut all: HashMap<&str, Held> = HashMap::new();
        for e in &self.entries {
            let held = all.entry(e.location()).or_default();
            if e.needs_system() {
                held.needs_system += 1;
            } else {
                held.games += 1;
            }
            held.bytes = held.bytes.saturating_add(e.bytes());
        }
        all
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }
}

/// What one location holds (`Index::by_location`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Held {
    /// The entries that have a system.
    pub games: u64,
    /// The entries that need one (A11.6, A20 point 4).
    pub needs_system: u64,
    /// The bytes of every member of both.
    pub bytes: u64,
}

/// The filter of `ListEntries`: every key given must hold.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Filter {
    system: Option<String>,
    // Sets: every entry of the index is looked up in them.
    sha1s: Option<HashSet<String>>,
    ids: Option<HashSet<String>>,
}

impl Filter {
    /// A filter from the values of its keys (`None` = the key is not given); `InvalidArgument` for
    /// a system id outside the grammar, a sha1 or an entry id that is not one, or more than
    /// `MAX_PAGE` sha1s or ids. A valid system that is not in systems.toml takes nothing.
    pub fn new(
        system: Option<String>,
        sha1s: Option<Vec<String>>,
        ids: Option<Vec<String>>,
    ) -> Result<Filter, Status> {
        if system
            .as_deref()
            .is_some_and(|s| !ruya_ids::valid_system_id(s))
        {
            return Err(Status::InvalidArgument);
        }
        for (list, valid) in [
            (&sha1s, ruya_ids::valid_sha1 as fn(&str) -> bool),
            (&ids, ruya_ids::valid_entry_id),
        ] {
            if let Some(list) = list {
                if list.len() > MAX_PAGE || !list.iter().all(|s| valid(s)) {
                    return Err(Status::InvalidArgument);
                }
            }
        }
        let set = |list: Option<Vec<String>>| list.map(HashSet::from_iter);
        Ok(Filter {
            system,
            sha1s: set(sha1s),
            ids: set(ids),
        })
    }

    /// An entry that needs a system is taken by no filter (module docs).
    fn takes(&self, e: &Entry) -> bool {
        !e.needs_system() && self.matches(e)
    }

    /// Every key given holds for `e` (the needs-system rule aside: the manager's filter lists
    /// those entries too).
    fn matches(&self, e: &Entry) -> bool {
        self.system.as_ref().is_none_or(|s| *s == e.system)
            && self
                .sha1s
                .as_ref()
                .is_none_or(|l| l.contains(&e.primary().sha1))
            && self.ids.as_ref().is_none_or(|l| l.contains(&e.id))
    }
}

/// The entry count and the member bytes of `entries` (a set counts once; the bytes saturate).
fn count_of<'a>(entries: impl Iterator<Item = &'a Entry>) -> (u64, u64) {
    entries.fold((0, 0), |(n, bytes), e| {
        (n + 1, bytes.saturating_add(e.bytes()))
    })
}

/// `ManageList`'s `state` filter (ADR-048 A12.8).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EntryState {
    /// No row of its system's identification table matched it (`Entry::identified`).
    Unidentified,
    /// Its system is `""`.
    NeedsSystem,
    /// It cannot be opened now (`Collection::reach`).
    Unavailable,
}

impl EntryState {
    /// The state of its word; `None` for any other word.
    pub fn parse(word: &str) -> Option<EntryState> {
        match word {
            "unidentified" => Some(EntryState::Unidentified),
            "needs-system" => Some(EntryState::NeedsSystem),
            "unavailable" => Some(EntryState::Unavailable),
            _ => None,
        }
    }

    fn holds(self, e: &Entry, available: &impl Fn(&Entry) -> bool) -> bool {
        match self {
            EntryState::Unidentified => !e.identified(),
            EntryState::NeedsSystem => e.needs_system(),
            EntryState::Unavailable => !available(e),
        }
    }
}

/// The filter of `ManageList` (ADR-048 A12.8): `ListEntries`' `system` and `ids` with their
/// rules, plus `location` and `state`; every key given must hold. Unlike [`Filter`] it takes the
/// entries that need a system.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ManageFilter {
    keys: Filter,
    location: Option<String>,
    state: Option<EntryState>,
}

impl ManageFilter {
    /// `InvalidArgument` for what `Filter::new` refuses, and for a location that is not one's id
    /// (`ruya_ids::valid_location_id`; one that names no location takes nothing).
    pub fn new(
        system: Option<String>,
        ids: Option<Vec<String>>,
        location: Option<String>,
        state: Option<EntryState>,
    ) -> Result<ManageFilter, Status> {
        let is_id = ruya_ids::valid_location_id;
        if location.as_deref().is_some_and(|l| !is_id(l)) {
            return Err(Status::InvalidArgument);
        }
        Ok(ManageFilter {
            keys: Filter::new(system, None, ids)?,
            location,
            state,
        })
    }

    pub(crate) fn takes(&self, e: &Entry, available: &impl Fn(&Entry) -> bool) -> bool {
        self.keys.matches(e)
            && self.location.as_ref().is_none_or(|l| l == e.location())
            && self.state.is_none_or(|s| s.holds(e, available))
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) fn systems() -> Systems {
        Systems::parse(
            "[[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\n\
             [[system]]\nid = \"psx\"\nname = \"P\"\nlibretro = \"L\"\n",
        )
        .unwrap()
    }

    pub(crate) fn id(n: u8) -> String {
        ruya_ids::entry_id_from([n; ruya_ids::ENTRY_ID_BYTES])
    }

    /// A sha1 that does not contain `id(n)`, so a test can replace one and not the other.
    pub(crate) fn sha(n: u8) -> String {
        format!("{n:02x}{}", "e".repeat(38))
    }

    /// The JSON of one entry with `members` members (sha1 of n + i each): one file m0.bin, or a
    /// set in the order `OpenRom` serves (ADR-048 A11 point 7): the descriptor m0.cue first, the
    /// files m1.bin, m2.bin, ... after it, the first of them the primary (`"primary": 1`); one disc
    /// (`"discs": 1`).
    pub(crate) fn entry_json(n: u8, system: &str, title: &str, members: usize) -> String {
        let members_json: Vec<String> = (0..members)
            .map(|i| {
                let name = if members > 1 && i == 0 {
                    "m0.cue".to_owned()
                } else {
                    format!("m{i}.bin")
                };
                format!(
                    r#"{{"name": "{name}", "size": {}, "sha1": "{}"}}"#,
                    i * 10,
                    sha(n.wrapping_add(i as u8))
                )
            })
            .collect();
        let primary = if members > 1 { r#""primary": 1, "# } else { "" };
        format!(
            r#"{{"id": "{}", "system": "{system}", "title": "{title}", "added": {}, {primary}"discs": 1, "members": [{}]}}"#,
            id(n),
            added_at(n),
            members_json.join(", ")
        )
    }

    /// The `added` time of `entry_json(n, ..)`.
    pub(crate) fn added_at(n: u8) -> u64 {
        1_700_000_000 + u64::from(n)
    }

    pub(crate) fn doc(entries: &[String]) -> String {
        format!(r#"{{"version": 1, "entries": [{}]}}"#, entries.join(", "))
    }

    fn parse(text: &str) -> (Index, Vec<String>) {
        Index::parse(text, &systems()).unwrap()
    }

    #[test]
    fn entries_are_ordered_by_system_title_id() {
        let (index, left_out) = parse(&doc(&[
            entry_json(3, "psx", "A", 1),
            entry_json(2, "nes", "B", 1),
            entry_json(1, "nes", "B", 1),
            entry_json(4, "nes", "A", 1),
        ]));
        assert!(left_out.is_empty(), "{left_out:?}");
        let ids: Vec<&str> = index.entries.iter().map(|e| e.id.as_str()).collect();
        assert_eq!(ids, [id(4), id(1), id(2), id(3)]);
    }

    #[test]
    fn the_primary_member_holds_the_record_hash() {
        let text =
            doc(&[entry_json(1, "nes", "Set", 3).replace(r#""primary": 1"#, r#""primary": 2"#)]);
        let (index, _) = parse(&text);
        assert_eq!(index.get(&id(1)).unwrap().primary().name, "m2.bin");
        assert_eq!(index.get(&id(1)).unwrap().primary().sha1, sha(3));
        let text =
            doc(&[entry_json(1, "nes", "Set", 3).replace(r#""primary": 1"#, r#""primary": 3"#)]);
        let (index, left_out) = parse(&text);
        assert!(index.is_empty());
        assert!(
            left_out[0].contains("primary 3 names no member"),
            "{left_out:?}"
        );
    }

    #[test]
    fn an_entry_over_the_member_cap_is_left_out() {
        let (index, left_out) = parse(&doc(&[
            entry_json(1, "nes", "Max", MAX_MEMBERS),
            entry_json(2, "nes", "Over", MAX_MEMBERS + 1),
        ]));
        assert_eq!(index.len(), 1);
        assert_eq!(index.get(&id(1)).unwrap().members.len(), 128);
        assert!(
            left_out[0].contains("129 members, not 1 to 128"),
            "{left_out:?}"
        );
        let (index, left_out) = parse(&doc(&[entry_json(3, "nes", "None", 0)]));
        assert!(
            index.is_empty() && left_out[0].contains("0 members"),
            "{left_out:?}"
        );
    }

    #[test]
    fn a_bad_entry_is_left_out_alone() {
        let good = entry_json(1, "nes", "Good", 1);
        for (bad, why) in [
            (entry_json(2, "snes", "S", 1), "not in systems.toml"),
            (
                entry_json(2, "nes", "S", 1).replace(&id(2), "abc"),
                "not 32 lowercase hex",
            ),
            (
                entry_json(2, "nes", "S", 1).replace("m0.bin", "../m0.bin"),
                "not a plain file name",
            ),
            (
                entry_json(2, "nes", "S", 1).replace("m0.bin", ".hidden"),
                "not a plain file name",
            ),
            // A direction override in a name is a file name for the layout, not plain text
            // (RUY-1532: the mover refused it, the index read it).
            (
                entry_json(2, "nes", "S", 1).replace("m0.bin", "a\\u202eb.bin"),
                "not a plain file name",
            ),
            (
                entry_json(2, "nes", "S", 2).replace("m1.bin", "m0.cue"),
                "written twice",
            ),
            // ADR-048 A11 point 7 (RUY-1530): a set is served descriptor first, its primary a file
            // the descriptor names, as `ruya_ids::check_member_order` says; every wrong order is
            // left out alone, like any other entry that breaks a rule.
            (
                entry_json(2, "nes", "S", 2).replace(r#""primary": 1, "#, ""),
                "never the descriptor",
            ),
            (
                entry_json(2, "nes", "S", 2).replace("m0.cue", "m0.bin"),
                "first member is its descriptor",
            ),
            (
                entry_json(2, "nes", "S", 3)
                    .replace("m0.cue", "m9.bin")
                    .replace(r#""primary": 1"#, r#""primary": 0"#),
                "first member is its descriptor",
            ),
            (
                entry_json(2, "nes", "S", 1).replace(&sha(2), &sha(2).to_uppercase()),
                "no valid sha1",
            ),
            (entry_json(2, "nes", "", 1), "its title"),
            (entry_json(2, "nes", "a\\u0001b", 1), "its title"),
            // A direction override would reorder the title around it in the shell.
            (entry_json(2, "nes", "a\\u202eb", 1), "its title"),
            (
                entry_json(2, "nes", "S", 1).replace(r#""members""#, r#""region": "", "members""#),
                "its region",
            ),
            (entry_json(1, "nes", "Again", 1), "its id is written twice"),
            // The disc count (RUY-1591, `ruya_ids::check_disc_count`): required, 1 to what the
            // members hold, more than 1 only with an m3u first.
            (
                entry_json(2, "nes", "S", 1).replace(r#""discs": 1, "#, ""),
                "it has no disc count",
            ),
            (
                entry_json(2, "nes", "S", 1).replace(r#""discs": 1"#, r#""discs": 0"#),
                "its 0 discs",
            ),
            (
                entry_json(2, "nes", "S", 1).replace(r#""discs": 1"#, r#""discs": 2"#),
                "its 2 discs",
            ),
            (
                entry_json(2, "nes", "S", 3).replace(r#""discs": 1"#, r#""discs": 4"#),
                "its 4 discs",
            ),
            (
                entry_json(2, "nes", "S", 3).replace(r#""discs": 1"#, r#""discs": 2"#),
                "need an m3u",
            ),
            // The copier header (ADR-048 A23): a set has none, and it leaves some of the file.
            (
                entry_json(2, "nes", "S", 3).replace(r#""discs": 1"#, r#""discs": 1, "header": 1"#),
                "it is a set and has a header",
            ),
            (
                entry_json(2, "nes", "S", 1)
                    .replace(r#""discs": 1"#, r#""discs": 1, "header": 4000000000"#),
                "its header is not shorter than its file",
            ),
        ] {
            let (index, left_out) = parse(&doc(&[good.clone(), bad.clone()]));
            assert_eq!(index.len(), 1, "{bad}");
            assert_eq!(index.get(&id(1)).unwrap().title, "Good", "{bad}");
            assert_eq!(left_out.len(), 1, "{bad}");
            assert!(left_out[0].contains(why), "{bad}: {left_out:?}");
        }
    }

    #[test]
    fn a_file_that_is_not_an_index_is_an_error() {
        let s = systems();
        for bad in
            [
                "".to_owned(),
                "not json".to_owned(),
                r#"{"version": 2, "entries": []}"#.to_owned(),
                r#"{"version": 1, "entries": [], "extra": 1}"#.to_owned(),
                doc(&[entry_json(1, "nes", "A", 1)
                    .replace(r#""members""#, r#""bios": [], "members""#)]),
                // Every entry has its `added` (module docs).
                doc(&[entry_json(1, "nes", "A", 1)
                    .replace(&format!(r#""added": {}, "#, added_at(1)), "")]),
            ]
        {
            assert!(Index::parse(&bad, &s).is_err(), "{bad}");
        }
        let mut big = doc(&[]);
        big.push_str(&" ".repeat(MAX_INDEX as usize));
        assert!(Index::parse(&big, &s).unwrap_err().contains("more than"));
    }

    #[test]
    fn a_missing_file_is_an_empty_index() {
        let dir = tempfile::tempdir().unwrap();
        let (index, _) = Index::read(dir.path(), &systems()).unwrap();
        assert!(index.is_empty());
        std::fs::write(
            dir.path().join(INDEX_FILE),
            doc(&[entry_json(1, "nes", "A", 1)]),
        )
        .unwrap();
        assert_eq!(Index::read(dir.path(), &systems()).unwrap().0.len(), 1);
        std::fs::write(dir.path().join(INDEX_FILE), "garbled").unwrap();
        assert!(Index::read(dir.path(), &systems()).is_err());
    }

    /// A11 point 6 (RUY-1310): system "" needs a system. It is read and kept, but no filter takes
    /// it and `served` does not give it.
    #[test]
    fn an_entry_that_needs_a_system_is_kept_but_not_served() {
        let (index, left_out) = parse(&doc(&[
            entry_json(1, "", "Disc", 3),
            entry_json(2, "nes", "Game", 1),
        ]));
        assert!(left_out.is_empty(), "{left_out:?}");
        assert_eq!(index.len(), 2);
        assert!(index.get(&id(1)).unwrap().needs_system());
        assert!(index.served(&id(1)).is_none());
        assert_eq!(index.served(&id(2)).unwrap().title, "Game");
        assert_eq!(ids_of(index.page(&Filter::default(), 0, 10)), [id(2)]);
        assert_eq!(index.count(&Filter::default()), (1, 0));
        let by_sha = Filter::new(None, Some(vec![sha(1)]), None).unwrap();
        assert!(index.page(&by_sha, 0, 10).is_empty());
        let by_id = Filter::new(None, None, Some(vec![id(1)])).unwrap();
        assert!(index.page(&by_id, 0, 10).is_empty());
    }

    /// What the mover writes reads back the same, and an added entry takes its place in the order.
    #[test]
    fn the_written_index_reads_back_and_added_entries_are_ordered() {
        let s = systems();
        let (index, _) = parse(&doc(&[
            entry_json(2, "nes", "B", 1)
                .replace(r#""members""#, r#""region": "Europe", "members""#),
            entry_json(3, "", "Needs", 2),
        ]));
        let added = Entry::new(
            id(1),
            "nes".into(),
            "A".into(),
            Shape::SINGLE,
            vec![Member {
                name: "a.nes".into(),
                size: 7,
                sha1: sha(9),
            }],
            1_764_460_800,
            &s,
        )
        .unwrap();
        let len = added.encoded_len(&[0]);
        let grown = index.with_change(Change {
            added: vec![added.clone()],
            ..Change::default()
        });
        let text = grown.to_json();
        assert_eq!(
            text.len() as u64,
            index.to_json().len() as u64 + len,
            "encoded_len is the bytes the entry adds"
        );
        let (back, left_out) = Index::parse(&text, &s).unwrap();
        assert!(left_out.is_empty(), "{left_out:?}");
        assert_eq!(back, grown);
        assert_eq!(
            back.all().iter().map(|e| e.id.clone()).collect::<Vec<_>>(),
            [id(3), id(1), id(2)],
            "system, then title: \"\" first"
        );
        assert_eq!(back.get(&id(2)).unwrap().region.as_deref(), Some("Europe"));
        assert_eq!(back.get(&id(3)).unwrap().primary_index(), 1);
        assert_eq!(back.get(&id(1)).unwrap().added, 1_764_460_800);
        assert_eq!(back.get(&id(2)).unwrap().added, added_at(2));
        // An id that is there already is not added twice.
        let again = Change {
            added: vec![added],
            ..Change::default()
        };
        assert_eq!(grown.with_change(again).len(), 3);
    }

    /// RUY-1399: a change removes ids and replaces entries by id in one new index, in the index's
    /// order; an id no entry has is neither removed nor replaced, and a kept (left-out) entry is
    /// written back as it was.
    #[test]
    fn a_change_removes_and_replaces_by_id() {
        let s = systems();
        let kept = entry_json(9, "snes", "Kept", 1);
        let (index, left_out) = parse(&doc(&[
            entry_json(1, "nes", "A", 1),
            entry_json(2, "", "Needs", 2),
            entry_json(3, "psx", "C", 3),
            kept.clone(),
        ]));
        assert_eq!(left_out.len(), 1);
        let fixed = index
            .get(&id(2))
            .unwrap()
            .filed("nes", &s)
            .and_then(|e| e.titled("Zelda", &s))
            .unwrap();
        let mut ghost = index.get(&id(1)).unwrap().filed("psx", &s).unwrap();
        ghost.id = id(7);
        let next = index.with_change(Change {
            replaced: vec![fixed.clone(), ghost],
            removed: vec![id(3), id(8)],
            ..Change::default()
        });
        let ids: Vec<&str> = next.all().iter().map(|e| e.id.as_str()).collect();
        assert_eq!(ids, [id(1), id(2)], "nes A, then nes Zelda; C removed");
        assert_eq!(next.get(&id(2)), Some(&fixed));
        assert_eq!(next.get(&id(2)).unwrap().members.len(), 2);
        assert!(next.get(&id(7)).is_none(), "a replaced id no entry has");
        assert!(
            next.to_json().contains(&kept),
            "the kept entry is written back"
        );
        assert_eq!(index.len(), 3, "the old index is untouched");
    }

    /// RUY-1591: an m3u's disc count is read, kept through a change and written back; an entry
    /// without one (an index written before the count) is left out alone and written back as the
    /// file had it.
    #[test]
    fn the_disc_count_is_kept_and_an_entry_without_one_is_left_out_alone() {
        let s = systems();
        let m3u = entry_json(1, "nes", "Saga", 3)
            .replace("m0.cue", "m0.m3u")
            .replace(r#""discs": 1"#, r#""discs": 2"#);
        let old = entry_json(2, "nes", "Old", 1).replace(r#""discs": 1, "#, "");
        let (index, left_out) = parse(&doc(&[m3u, old.clone()]));
        assert_eq!(index.len(), 1);
        assert_eq!(left_out.len(), 1);
        assert!(left_out[0].contains("it has no disc count"), "{left_out:?}");
        let saga = index.get(&id(1)).unwrap();
        assert_eq!(saga.discs(), 2);
        assert_eq!(saga.titled("Saga!", &s).unwrap().discs(), 2);
        let text = index.to_json();
        assert!(
            text.contains(&old),
            "the entry without a count is written back as it was"
        );
        let (back, _) = Index::parse(&text, &s).unwrap();
        assert_eq!(back.get(&id(1)).unwrap().discs(), 2);
        assert!(back.get(&id(2)).is_none());
    }

    /// A correction keeps every part but the title or the system, by the file's rules: a title
    /// that is not display text or a system that is not listed is refused. A title becomes the
    /// player's; a new system drops the match.
    #[test]
    fn a_correction_keeps_the_rules_of_the_file() {
        let s = systems();
        let (index, _) = parse(&doc(&[entry_json(1, "nes", "A", 3).replace(
            r#""primary": 1, "discs": 1, "members""#,
            &format!(
                r#""region": "Europe", "primary": 2, "discs": 1, "match": "{}", "members""#,
                sha(3)
            ),
        )]));
        let e = index.get(&id(1)).unwrap();
        assert!(e.identified() && !e.own_title());
        let same = |f: &Entry| {
            (
                f.id.clone(),
                f.region.clone(),
                f.primary_index(),
                f.discs(),
                f.added,
                f.members.clone(),
            )
        };
        let titled = e.titled("B", &s).unwrap();
        assert_eq!(
            (titled.title.as_str(), titled.system.as_str()),
            ("B", "nes")
        );
        assert!(titled.own_title() && titled.match_id() == sha(3));
        assert_eq!(same(&titled), same(e));
        let filed = e.filed("psx", &s).unwrap();
        assert_eq!((filed.title.as_str(), filed.system.as_str()), ("A", "psx"));
        assert!(
            !filed.identified(),
            "its match named the other system's row"
        );
        assert_eq!(same(&filed), same(e));
        for title in ["", "a\u{7}b", &"t".repeat(MAX_TITLE + 1)] {
            assert!(e.titled(title, &s).is_err(), "{title:?}");
        }
        assert!(e.filed("snes", &s).is_err());
        assert!(e.filed("", &s).is_ok(), "an entry that needs a system");
    }

    /// RUY-1418: a match sets `match`, the title and the region from the row (no region when the
    /// row names none), but keeps the player's title; both read back from the file. A `match`
    /// that is not a sha1 leaves the entry out.
    #[test]
    fn a_match_sets_title_and_region_unless_the_title_is_the_players() {
        let s = systems();
        let (index, _) = parse(&doc(&[entry_json(1, "nes", "game (usa)", 1)]));
        let e = index.get(&id(1)).unwrap();
        assert!(!e.identified() && e.match_id().is_empty());
        let row = Row {
            sha1: sha(7),
            crc32: None,
            title: "Game (USA)".into(),
            region: "USA".into(),
            serial: String::new(),
        };
        let m = e.matched(&row, &s).unwrap();
        assert_eq!(
            (m.title.as_str(), m.region.as_deref(), m.match_id()),
            ("Game (USA)", Some("USA"), sha(7).as_str())
        );
        assert!(m.identified());
        let no_region = Row {
            region: String::new(),
            ..row.clone()
        };
        assert_eq!(m.matched(&no_region, &s).unwrap().region, None);
        let own = e.titled("My Game", &s).unwrap().matched(&row, &s).unwrap();
        assert_eq!(
            (own.title.as_str(), own.region.as_deref(), own.match_id()),
            ("My Game", Some("USA"), sha(7).as_str()),
            "the player's title wins over a later match"
        );
        let next = index.with_change(Change {
            replaced: vec![own.clone()],
            ..Change::default()
        });
        let text = next.to_json();
        assert!(text.contains(&format!(r#""match":"{}""#, sha(7))), "{text}");
        assert!(text.contains(r#""own_title":true"#), "{text}");
        let (back, left_out) = Index::parse(&text, &s).unwrap();
        assert!(left_out.is_empty(), "{left_out:?}");
        assert_eq!(back.get(&id(1)), Some(&own));
        // An unmatched entry writes neither key.
        assert!(!index.to_json().contains("match") && !index.to_json().contains("own_title"));
        let (_, left_out) =
            parse(&doc(&[entry_json(2, "nes", "B", 1)
                .replace(r#""members""#, r#""match": "m-1", "members""#)]));
        assert!(left_out[0].contains("its match"), "{left_out:?}");
    }

    /// Criterion (review round 2): a set of more than one disc matched through its first disc is
    /// the whole game, so its title drops the dat's `(Disc N)` group; a lone disc keeps it.
    #[test]
    fn a_disc_group_is_dropped_only_from_a_multi_disc_set() {
        for (title, want) in [
            ("Saga (Europe) (Disc 1)", "Saga (Europe)"),
            ("Saga (Disc 2) (Europe)", "Saga (Europe)"),
            ("Saga (Europe) (Disc 1 of 3)", "Saga (Europe)"),
            (
                "Saga (Europe) (Discworld) (Disc 1)",
                "Saga (Europe) (Discworld)",
            ),
            ("Saga (Europe)", "Saga (Europe)"),
            ("(Disc 1)", "(Disc 1)"),
            ("Saga (Disc 1", "Saga (Disc 1"),
        ] {
            assert_eq!(without_disc_group(title), want, "{title}");
        }
        let s = systems();
        let m = |name: &str, sha1: String| Member {
            name: name.into(),
            size: 1,
            sha1,
        };
        let row = Row {
            sha1: sha(7),
            crc32: None,
            title: "Saga (Europe) (Disc 1)".into(),
            region: "Europe".into(),
            serial: String::new(),
        };
        let new = |members: Vec<Member>, shape| {
            Entry::new(id(1), "nes".into(), "Saga".into(), shape, members, 0, &s).unwrap()
        };
        let set = new(
            vec![
                m("Saga.M3U", sha(1)),
                m("Saga (Disc 1).bin", sha(7)),
                m("Saga (Disc 2).bin", sha(8)),
            ],
            Shape {
                primary: 1,
                discs: 2,
                header: 0,
            },
        );
        assert!(set.is_multi_disc());
        assert_eq!(set.matched(&row, &s).unwrap().title, "Saga (Europe)");
        let disc = new(vec![m("Saga (Disc 1).bin", sha(7))], Shape::SINGLE);
        assert!(!disc.is_multi_disc());
        assert_eq!(
            disc.matched(&row, &s).unwrap().title,
            "Saga (Europe) (Disc 1)"
        );
        // RUY-1590: an m3u of one disc is that disc alone (its `discs`, not its playlist), so
        // its title keeps the group too.
        let one_disc_list = new(
            vec![m("Saga.m3u", sha(1)), m("Saga (Disc 1).bin", sha(7))],
            Shape {
                primary: 1,
                discs: 1,
                header: 0,
            },
        );
        assert!(!one_disc_list.is_multi_disc());
        assert_eq!(
            one_disc_list.matched(&row, &s).unwrap().title,
            "Saga (Europe) (Disc 1)"
        );
    }

    #[test]
    fn a_new_entry_keeps_the_rules_of_the_file() {
        let s = systems();
        let m = |name: &str| Member {
            name: name.into(),
            size: 1,
            sha1: sha(1),
        };
        let one = Shape::SINGLE;
        let new = |id: String, system: &str, title: &str, shape, members| {
            Entry::new(id, system.into(), title.into(), shape, members, 0, &s)
        };
        assert!(new(id(1), "snes", "T", one, vec![m("a")]).is_err());
        assert!(new(id(1), "nes", "a\u{202e}b", one, vec![m("a")]).is_err());
        let primary_1 = Shape {
            primary: 1,
            discs: 1,
            header: 0,
        };
        assert!(new(id(1), "nes", "T", primary_1, vec![m("a")]).is_err());
        // The disc rule (RUY-1591): one file with two discs.
        let two_discs = Shape {
            primary: 0,
            discs: 2,
            header: 0,
        };
        assert!(new(id(1), "nes", "T", two_discs, vec![m("a")])
            .unwrap_err()
            .contains("2 discs"));
        assert!(new(id(1), "nes", "T", one, vec![m("a"), m("a")]).is_err());
        assert!(new("x".into(), "nes", "T", one, vec![m("a")]).is_err());
        assert!(new(id(1), "", "T", one, vec![m("a")]).is_ok());
    }

    /// ADR-048 A23: an entry's header is written and read back, absent when it has none, and every
    /// change of the entry keeps it.
    #[test]
    fn a_header_is_kept_by_the_file_and_by_every_change() {
        let s = systems();
        let m = Member {
            name: "a.nes".into(),
            size: 1536,
            sha1: sha(1),
        };
        let headered = Shape {
            header: 512,
            ..Shape::SINGLE
        };
        let entry = |n, shape| {
            let members = vec![m.clone()];
            Entry::new(id(n), "nes".into(), "T".into(), shape, members, 0, &s).unwrap()
        };
        let change = Change {
            added: vec![entry(1, headered), entry(2, Shape::SINGLE)],
            ..Change::default()
        };
        let text = Index::default().with_change(change).to_json();
        assert_eq!(text.matches("\"header\"").count(), 1, "{text}");
        let (index, left_out) = parse(&text);
        assert!(left_out.is_empty(), "{left_out:?}");
        let e = index.get(&id(1)).unwrap();
        assert_eq!(e.header(), 512);
        assert_eq!(index.get(&id(2)).unwrap().header(), 0);
        assert_eq!(e.titled("U", &s).unwrap().header(), 512);
        // No `dumps` (imported before A37): the only hash there is goes along.
        let filed = e.filed("psx", &s).unwrap();
        assert_eq!((filed.header(), &filed.primary().sha1), (512, &sha(1)));
        assert!(!filed.read_by_rule(&s));
    }

    fn dump(header: u32, sha1: String) -> Dump {
        Dump { header, sha1 }
    }

    /// An entry of `system` of one file of `size` bytes, its header and sha1 the last of `dumps`.
    fn dumped(system: &str, size: u64, dumps: Vec<Dump>, systems: &Systems) -> Entry {
        let own = dumps.last().unwrap();
        let shape = Shape {
            header: own.header,
            ..Shape::SINGLE
        };
        let members = vec![Member {
            name: "a.bin".into(),
            size,
            sha1: own.sha1.clone(),
        }];
        Entry::new(id(1), system.into(), "T".into(), shape, members, 0, systems)
            .and_then(|e| e.with_dumps(dumps, systems))
            .unwrap()
    }

    /// ADR-048 A37: the readings are written and read back, every change of the entry keeps them,
    /// and one reading is none.
    #[test]
    fn the_dumps_are_kept_by_the_file_and_by_every_change() {
        let s = crate::testsupport::image_systems();
        let readings = vec![dump(0, sha(1)), dump(512, sha(2))];
        let e = dumped("snes", 1536, readings.clone(), &s);
        let len = e.encoded_len(&[0, 512]);
        let index = Index::default().with_change(Change {
            added: vec![e.clone()],
            ..Change::default()
        });
        let text = index.to_json();
        assert_eq!(
            text.len() as u64 + 1,
            Index::default().to_json().len() as u64 + len
        );
        let (back, left_out) = Index::parse(&text, &s).unwrap();
        assert!(left_out.is_empty(), "{left_out:?}");
        assert_eq!(back.get(&id(1)), Some(&e));
        let row = Row {
            sha1: sha(2),
            crc32: None,
            title: "Saga (Europe)".into(),
            region: "Europe".into(),
            serial: String::new(),
        };
        for changed in [
            e.titled("U", &s),
            e.matched(&row, &s),
            e.filed("nes", &s),
            e.filed("", &s),
        ] {
            assert_eq!(changed.unwrap().dumps, readings);
        }
        let one = dumped("snes", 1024, vec![dump(0, sha(1))], &s);
        assert!(one.dumps.is_empty());
        assert!(one.read_by_rule(&s));
    }

    /// A37 point 7: the whole file's reading is the one of header 0, among several others too; an
    /// entry whose own it is, or that has no `dumps`, names none.
    #[test]
    fn the_whole_files_sha1_is_the_reading_of_header_0() {
        let s = crate::testsupport::image_systems();
        let three = vec![dump(16, sha(3)), dump(0, sha(1)), dump(512, sha(2))];
        let e = dumped("snes", 1536, three, &s);
        assert_eq!(e.whole_sha1(), Some(sha(1).as_str()));
        assert_eq!(e.filed("psx", &s).unwrap().whole_sha1(), None);
        let one = dumped("snes", 1536, vec![dump(512, sha(2))], &s);
        assert_eq!(one.whole_sha1(), None);
    }

    /// A37 point 6: a reading the new system's rule names and the import did not make is the whole
    /// file's, whatever the entry's own is.
    #[test]
    fn a_reading_the_import_did_not_make_is_the_whole_files() {
        let s = crate::testsupport::image_systems();
        // 1536 bytes: snes finds 512; the import knew a rule of 16 alone.
        let e = dumped("nes", 1536, vec![dump(0, sha(1)), dump(16, sha(2))], &s);
        let filed = e.filed("snes", &s).unwrap();
        assert_eq!((filed.header(), &filed.primary().sha1), (0, &sha(1)));
        assert!(!filed.read_by_rule(&s));
    }

    /// A37 point 2: `dumps` that break a rule or are not of their shape leave out their entry alone,
    /// which is written back as it was.
    #[test]
    fn damaged_dumps_leave_out_their_entry_alone() {
        let s = systems();
        let (a, b) = (sha(1), sha(9));
        let whole = format!(r#"{{"header": 0, "sha1": "{a}"}}"#);
        let body = format!(r#"{{"header": 4, "sha1": "{b}"}}"#);
        // One file of 9 bytes, whose own reading is the whole file's.
        let entry = |dumps: &str| {
            entry_json(1, "nes", "A", 1)
                .replace(r#""size": 0"#, r#""size": 9"#)
                .replace(r#""discs""#, &format!(r#""dumps": {dumps}, "discs""#))
        };
        let (index, left_out) = parse(&doc(&[entry(&format!("[{whole}, {body}]"))]));
        assert!(left_out.is_empty(), "{left_out:?}");
        assert_eq!(index.get(&id(1)).unwrap().dumps.len(), 2);
        let set = entry_json(1, "nes", "A", 2).replace(
            r#""discs""#,
            &format!(r#""dumps": [{whole}, {body}], "discs""#),
        );
        for (damaged, why) in [
            (entry("7"), "not a list"),
            (entry(r#"{"0": 1}"#), "not a list"),
            (entry(r#"[{"header": 0}]"#), "not a list"),
            (
                entry(&format!("[{whole}, {{\"header\": -4, \"sha1\": \"{b}\"}}]")),
                "not a list",
            ),
            (
                entry(&format!("[{whole}, {}]", body.replace(&b, "xyz"))),
                "no valid sha1",
            ),
            (
                entry(&format!("[{whole}, {}]", body.replace('4', "9"))),
                "not shorter",
            ),
            (entry(&format!("[{whole}, {body}, {body}]")), "one header"),
            (entry("[]"), "and another"),
            (entry(&format!("[{whole}]")), "and another"),
            (
                entry(&format!("[{body}, {}]", body.replace('4', "5"))),
                "and another",
            ),
            (
                entry(&format!("[{}, {body}]", whole.replace(&a, &b))),
                "none of its dumps",
            ),
            (set, "it is a set"),
        ] {
            let text = doc(&[damaged.clone(), entry_json(2, "nes", "B", 1)]);
            let (index, left_out) = parse(&text);
            assert_eq!(left_out.len(), 1, "{damaged}");
            assert!(left_out[0].contains(why), "{damaged}: {left_out:?}");
            assert!(index.get(&id(2)).is_some());
            assert!(index.to_json().contains(&damaged), "kept as written");
            let again = Index::parse(&index.to_json(), &s).unwrap();
            assert_eq!(again.0, index);
        }
    }

    fn sample() -> Index {
        let entries: Vec<String> = (1..=40)
            .map(|n| {
                entry_json(
                    n,
                    if n % 2 == 0 { "nes" } else { "psx" },
                    &format!("T{n:02}"),
                    1,
                )
            })
            .collect();
        parse(&doc(&entries)).0
    }

    fn ids_of(page: Vec<&Entry>) -> Vec<String> {
        page.into_iter().map(|e| e.id.clone()).collect()
    }

    #[test]
    fn pages_follow_offset_and_limit() {
        let index = sample();
        let all = Filter::default();
        assert_eq!(index.page(&all, 0, 1000).len(), 40);
        let first = ids_of(index.page(&all, 0, 15));
        let second = ids_of(index.page(&all, 15, 15));
        let third = ids_of(index.page(&all, 30, 15));
        assert_eq!((first.len(), second.len(), third.len()), (15, 15, 10));
        let mut joined = [first, second, third].concat();
        joined.dedup();
        assert_eq!(joined, ids_of(index.page(&all, 0, 40)));
        assert!(index.page(&all, 40, 10).is_empty());
        assert!(index.page(&all, u32::MAX, 10).is_empty());
        assert!(index.page(&all, 0, 0).is_empty());
    }

    #[test]
    fn the_page_cap_is_the_one_the_door_shares() {
        assert_eq!(MAX_PAGE, ruya_ids::MAX_PAGE);
    }

    #[test]
    fn a_page_is_at_most_500() {
        let entries: Vec<String> = (0..512u32)
            .map(|i| entry_json(0x11, "nes", "A", 1).replace(&id(0x11), &format!("{i:032x}")))
            .collect();
        let (index, left_out) = parse(&doc(&entries));
        assert!(left_out.is_empty(), "{left_out:?}");
        assert_eq!(index.len(), 512);
        assert_eq!(index.page(&Filter::default(), 0, u32::MAX).len(), MAX_PAGE);
        assert_eq!(index.page(&Filter::default(), 500, u32::MAX).len(), 12);
    }

    #[test]
    fn the_filter_keys_narrow_together() {
        let index = sample();
        let nes = Filter::new(Some("nes".into()), None, None).unwrap();
        assert!(index.page(&nes, 0, 500).iter().all(|e| e.system == "nes"));
        assert_eq!(index.page(&nes, 0, 500).len(), 20);
        let by_sha = Filter::new(None, Some(vec![sha(4), sha(5)]), None).unwrap();
        assert_eq!(ids_of(index.page(&by_sha, 0, 500)), [id(4), id(5)]);
        let both = Filter::new(Some("nes".into()), Some(vec![sha(4), sha(5)]), None).unwrap();
        assert_eq!(ids_of(index.page(&both, 0, 500)), [id(4)]);
        let by_id = Filter::new(None, None, Some(vec![id(7), id(9)])).unwrap();
        assert_eq!(ids_of(index.page(&by_id, 0, 500)), [id(7), id(9)]);
        let none = Filter::new(None, Some(Vec::new()), None).unwrap();
        assert!(index.page(&none, 0, 500).is_empty());
        let unknown = Filter::new(Some("n64".into()), None, None).unwrap();
        assert!(index.page(&unknown, 0, 500).is_empty());
    }

    #[test]
    fn a_bad_filter_value_is_invalid() {
        let bad = Err(Status::InvalidArgument);
        assert_eq!(Filter::new(Some("NES".into()), None, None), bad);
        assert_eq!(Filter::new(Some("all".into()), None, None), bad);
        assert_eq!(Filter::new(None, Some(vec!["abc".into()]), None), bad);
        assert_eq!(Filter::new(None, None, Some(vec![sha(1)])), bad);
        assert_eq!(
            Filter::new(None, Some(vec![sha(1); MAX_PAGE + 1]), None),
            bad
        );
        assert_eq!(
            Filter::new(None, None, Some(vec![id(1); MAX_PAGE + 1])),
            bad
        );
        assert!(Filter::new(
            None,
            Some(vec![sha(1); MAX_PAGE]),
            Some(vec![id(1); MAX_PAGE])
        )
        .is_ok());
    }

    fn manage(
        system: Option<&str>,
        ids: Option<Vec<String>>,
        location: Option<&str>,
        state: Option<EntryState>,
    ) -> Result<ManageFilter, Status> {
        ManageFilter::new(
            system.map(str::to_owned),
            ids,
            location.map(str::to_owned),
            state,
        )
    }

    /// ADR-048 A12.8: the manager's list holds the entries that need a system (system ""), and
    /// its four keys narrow together; v1 has one location and no identification.
    #[test]
    fn the_manage_filter_lists_every_entry_and_narrows_by_its_keys() {
        let (index, _) = parse(&doc(&[
            entry_json(1, "", "Needs", 2),
            entry_json(2, "nes", "B", 1),
            entry_json(3, "psx", "C", 1),
        ]));
        let page = |f: ManageFilter| ids_of(index.manage_page(&f, |_| true, 0, 500));
        let all = [id(1), id(2), id(3)];
        assert_eq!(page(ManageFilter::default()), all);
        assert_eq!(
            page(manage(Some("nes"), None, None, None).unwrap()),
            [id(2)]
        );
        assert_eq!(
            page(manage(None, Some(vec![id(1), id(3)]), None, None).unwrap()),
            [id(1), id(3)]
        );
        assert_eq!(
            page(manage(None, None, Some(INTERNAL_LOCATION), None).unwrap()),
            all
        );
        assert!(page(manage(None, None, Some(&id(9)), None).unwrap()).is_empty());
        let state = |s: &str| manage(None, None, None, EntryState::parse(s)).unwrap();
        assert_eq!(page(state("needs-system")), [id(1)]);
        assert_eq!(page(state("unidentified")), all);
        assert!(page(state("unavailable")).is_empty());
        let away = |e: &Entry| e.id != id(2);
        assert_eq!(
            ids_of(index.manage_page(&state("unavailable"), away, 0, 500)),
            [id(2)]
        );
        // Keys narrow together: a needs-system entry is no nes entry.
        assert!(
            page(manage(Some("nes"), None, None, Some(EntryState::NeedsSystem)).unwrap())
                .is_empty()
        );
        // Pages follow offset and limit as ListEntries' do.
        assert_eq!(
            ids_of(index.manage_page(&ManageFilter::default(), |_| true, 1, 1)),
            [id(2)]
        );
        // ListEntries' filter still leaves the entry that needs a system out.
        assert_eq!(
            ids_of(index.page(&Filter::default(), 0, 500)),
            [id(2), id(3)]
        );
    }

    /// Each entry of the index is looked up in a filter's ids and sha1s: they are sets, whatever the order and
    /// the repeats of the call.
    #[test]
    fn a_filters_ids_and_sha1s_are_sets() {
        let list = |of: &[String]| Some(of.to_vec());
        let ids = |of: &[String]| ManageFilter::new(None, list(of), None, None).unwrap();
        let sha1s = |of: &[String]| Filter::new(None, list(of), None).unwrap();
        assert_eq!(ids(&[id(1), id(2)]), ids(&[id(2), id(1), id(2)]));
        assert_ne!(ids(&[id(1), id(2)]), ids(&[id(1)]));
        assert_eq!(sha1s(&[sha(1), sha(2)]), sha1s(&[sha(2), sha(1), sha(1)]));
    }

    #[test]
    fn a_bad_manage_filter_value_is_invalid() {
        let bad = Err(Status::InvalidArgument);
        assert_eq!(manage(Some("NES"), None, None, None), bad);
        assert_eq!(manage(None, Some(vec!["../x".into()]), None, None), bad);
        assert_eq!(
            manage(None, Some(vec![id(1); MAX_PAGE + 1]), None, None),
            bad
        );
        for location in [
            "",
            "Internal",
            "/var/lib/ruyaos/roms",
            "usb",
            &"A".repeat(32),
        ] {
            assert_eq!(manage(None, None, Some(location), None), bad, "{location}");
        }
        for word in ["", "missing", "Unidentified", "needs_system"] {
            assert_eq!(EntryState::parse(word), None, "{word}");
        }
        assert!(manage(None, Some(vec![id(1); MAX_PAGE]), Some(&id(1)), None).is_ok());
    }

    /// One pass gives every system's count and bytes; the location's games and the entries that
    /// need a system are counted apart.
    #[test]
    fn per_system_and_location_counts_take_each_set_once() {
        // Members are 0, 10 and 20 bytes (`entry_json`).
        let (index, _) = parse(&doc(&[
            entry_json(1, "psx", "Set", 3),
            entry_json(2, "psx", "One", 2),
            entry_json(3, "", "Needs", 2),
        ]));
        let counts = index.per_system();
        assert_eq!(counts.get("psx"), Some(&(2, 30 + 10)));
        assert_eq!(counts.get(""), Some(&(1, 10)));
        assert_eq!(counts.get("nes"), None);
        let held = index.by_location();
        assert_eq!(
            held.get(INTERNAL_LOCATION),
            Some(&Held {
                games: 2,
                needs_system: 1,
                bytes: 50
            })
        );
        assert_eq!(held.get(id(9).as_str()), None);
    }

    /// `entry` at the location `place`.
    pub(crate) fn placed(entry: &str, place: &str) -> String {
        entry.replacen('{', &format!(r#"{{"location": "{place}", "#), 1)
    }

    /// An index file with these locations.
    pub(crate) fn doc_with(places: &[String], entries: &[String]) -> String {
        doc(entries).replacen(
            '{',
            &format!(r#"{{"locations": [{}], "#, places.join(", ")),
            1,
        )
    }

    pub(crate) fn place_json(id: &str, name: &str, fs_uuid: &str) -> String {
        format!(r#"{{"id": "{id}", "name": "{name}", "fs_uuid": "{fs_uuid}"}}"#)
    }

    /// ADR-048 A42 point 6: an index without locations is as before, all internal, and is written
    /// without them; one with them keeps them, and each entry's, through a write.
    #[test]
    fn the_locations_are_kept_through_a_write() {
        let old = doc(&[entry_json(1, "nes", "A", 1)]);
        let (index, _) = parse(&old);
        assert!(index.places().is_empty());
        assert_eq!(index.all()[0].location(), INTERNAL_LOCATION);
        assert!(!index.to_json().contains("location"), "{}", index.to_json());

        let (index, left_out) = parse(&doc_with(
            &[place_json(&id(0xa), "STICK", "6257-3969")],
            &[
                placed(&entry_json(1, "nes", "A", 1), &id(0xa)),
                entry_json(2, "nes", "B", 1),
            ],
        ));
        assert!(left_out.is_empty(), "{left_out:?}");
        let change = Change {
            removed: vec![id(2)],
            replaced: vec![index.all()[0].titled("New", &systems()).unwrap()],
            ..Change::default()
        };
        let next = index.with_change(change);
        assert_eq!(next.places(), index.places());
        assert_eq!(next.all().len(), 1);
        assert_eq!(next.all()[0].location(), id(0xa));
        let (again, left_out) = parse(&next.to_json());
        assert!(left_out.is_empty(), "{left_out:?}");
        assert_eq!(again, next);
    }

    /// A location is added, changed in its place, and dropped with the entries the change names; one
    /// the next start would leave out is not taken.
    #[test]
    fn a_change_adds_moves_and_drops_a_location() {
        // A place the file gives no size has none.
        let place = |n: u8, name: &str, uuid: &str| Place {
            id: id(n),
            name: name.into(),
            fs_uuid: uuid.into(),
            size: if n == 0xc { 64_000_000_000 } else { 0 },
        };
        let change = |place| Change {
            place: Some(place),
            ..Change::default()
        };
        let put = |index: &Index, p: Place| index.with_change(change(PlaceChange::Put(p)));
        let (index, _) = parse(&doc_with(
            &[
                place_json(&id(0xa), "A", "1"),
                place_json(&id(0xb), "B", "2"),
            ],
            &[placed(&entry_json(1, "nes", "A", 1), &id(0xa))],
        ));
        let moved = put(&index, place(0xa, "A", "3"));
        assert_eq!(moved.places(), [place(0xa, "A", "3"), place(0xb, "B", "2")]);
        assert_eq!(moved.all(), index.all());
        let added = put(&moved, place(0xc, "", "1"));
        assert_eq!(added.places().len(), 3);
        for bad in [
            place(0xd, "", "2"),
            place(0xb, "", "3"),
            place(0xd, "a\u{7}", "9"),
            place(0xd, "", ""),
        ] {
            assert_eq!(put(&added, bad), added);
        }
        let dropped = added.with_change(Change {
            removed: vec![id(1)],
            ..change(PlaceChange::Drop(id(0xa)))
        });
        assert_eq!(
            dropped.places(),
            [place(0xb, "B", "2"), place(0xc, "", "1")]
        );
        assert!(dropped.is_empty());
        let (again, left_out) = parse(&dropped.to_json());
        assert!(left_out.is_empty(), "{left_out:?}");
        assert_eq!(again, dropped);
    }

    /// A location that breaks a rule is left out alone and written back as it was; an entry of a
    /// location the index does not have, for that reason or any other, stays an entry.
    #[test]
    fn a_bad_location_is_left_out_and_its_entries_stay() {
        let good = place_json(&id(0xa), "", "6257-3969");
        let full: Vec<String> = (0..MAX_PLACES as u8)
            .map(|n| place_json(&id(0x40 + n), "", &format!("u{n}")))
            .collect();
        let too_long = "u".repeat(MAX_FS_UUID + 1);
        for (what, first, bad) in [
            ("no id", vec![], place_json("usb", "S", "1")),
            (
                "control character",
                vec![],
                place_json(&id(0xb), "a\\u0007", "1"),
            ),
            ("no UUID", vec![], place_json(&id(0xb), "S", "")),
            ("a long UUID", vec![], place_json(&id(0xb), "S", &too_long)),
            (
                "its id twice",
                vec![good.clone()],
                place_json(&id(0xa), "S", "2"),
            ),
            (
                "its drive twice",
                vec![good],
                place_json(&id(0xb), "S", "6257-3969"),
            ),
            ("one too many", full, place_json(&id(0xb), "S", "9")),
        ] {
            let mut places = first.clone();
            places.push(bad.clone());
            let entry = placed(&entry_json(1, "nes", "A", 1), &id(0xb));
            let (index, left_out) = parse(&doc_with(&places, &[entry]));
            assert_eq!(left_out.len(), 1, "{what}: {left_out:?}");
            assert_eq!(index.places().len(), first.len(), "{what}");
            assert_eq!(index.all().len(), 1, "{what}: the entry stays");
            assert!(
                index.to_json().contains(&bad),
                "{what}: written back as it was"
            );
        }
        let nowhere = placed(&entry_json(1, "nes", "A", 1), "internal");
        let (index, left_out) = parse(&doc(&[nowhere]));
        assert!(index.is_empty() && left_out.len() == 1, "{left_out:?}");
    }
}
