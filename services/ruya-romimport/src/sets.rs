//! Multi-disc and multi-track sets (ADR-048 point 4, A10 points 3 and 6; owner 2026-11-29): a
//! `cue` with its tracks, a `gdi` with its tracks and an `m3u` with its discs are each **one**
//! entry, never their files one by one.
//!
//! A set is recognised among the files of one folder (on the drive or in an archive), its
//! *items*. A set names only its own folder's files: a name with a folder, `..`, `/`, `\` or a
//! drive letter is [`Problem::MemberNotSibling`], so a set split across two folders is never
//! guessed. A name is matched exactly first, then with case ignored (FAT keeps case but does not
//! compare it). A member must be a regular file: a link is [`Problem::MemberLink`], anything else
//! [`Problem::MemberNotFile`]. An m3u names discs (a cue, a gdi or a plain image), never itself or
//! another m3u ([`Problem::SetNested`]). A set has at most [`MAX_MEMBERS`] members, its
//! descriptor included ([`Problem::TooManyMembers`]).
//!
//! Every file a set names is the set's, whether the set is accepted or refused: a refused set's
//! tracks do not come back as loose files. The m3us are looked at first (they hold the cues of
//! their discs), then the cues and gdis, each in name order; a file a set already has cannot join
//! another one ([`Problem::MemberShared`]).
//!
//! The primary member (A10 point 6, whose SHA-1 is the entry's): for a cue or a gdi its
//! largest data track, the first on a tie (a cue's `FILE` whose first track is neither `AUDIO` nor
//! `CDG`, a gdi's track of type 4: A26 point 3 and A29 point 1, the one track the dats list), its first track when
//! all are audio, for an m3u its first disc's primary (a plain image is its own).
//!
//! The boot track ([`Boot`], A29 point 2), where a set's signature is read: a cue's first data track,
//! or its first one after a `REM HIGH-DENSITY AREA` line, at its `INDEX 01`; for an m3u its first
//! disc's; the primary's first byte for a gdi (never read: A26 point 1), a plain image and a cue
//! without a data track.
//!
//! The disc count (RUY-1591, [`Set::discs`]): a cue or a gdi is one disc, an m3u as many as it
//! names, each disc once whether it is a cue or gdi with tracks or a plain image (a mixed m3u of
//! `d1.cue` with `d1.bin` and `d2.chd` is 2). Only the descriptors tell a disc from a track, so
//! this is the one place in services/ that counts discs; the index keeps the count.

use std::collections::{HashMap, HashSet};

use crate::limits::MAX_MEMBERS;
use crate::problem::Problem;

/// The three descriptors and the one rule naming them, shared with Platform1's mock (ruya-ids).
pub use ruya_ids::{set_kind, SetKind};

/// What a name in the folder is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ItemKind {
    /// A regular file.
    File,
    /// A symbolic link (never followed).
    Link,
    /// A folder, a device, a FIFO, a socket.
    Other,
}

/// One name of the folder. `text` is a descriptor's bytes when they were read, else why not: one
/// over `MAX_DESCRIPTOR` is [`Problem::SetBad`], one past the job's `descriptor_text` budget
/// [`Problem::TooManySets`]. It is looked at for a descriptor only.
#[derive(Debug, Clone, Copy)]
pub struct Item<'a> {
    pub name: &'a str,
    pub kind: ItemKind,
    /// Its bytes: the walk's, an archive header's in a scan, the unpacked member's in an import.
    pub size: u64,
    pub text: Result<&'a [u8], Problem>,
}

/// A recognised set: indices into the items, the descriptor first, in the order the descriptor
/// names them (an m3u: each disc followed by its tracks).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Set {
    pub kind: SetKind,
    pub members: Vec<usize>,
    pub primary: usize,
    pub boot: Boot,
    /// Its discs, the one disc count of services/ (the index keeps it, `ruya_ids::check_disc_count`
    /// holds it to the members): a cue or a gdi is 1, an m3u the discs it resolved (a disc's cue
    /// or gdi and its tracks count once; a refused set has no count). A loose file is 1 disc too
    /// ([`LOOSE_DISCS`]).
    pub discs: usize,
}

/// Where an entry's signature is read (ADR-048 A29 points 2 and 3): the item, and the byte in it
/// where the track's `INDEX 01` is (past its end when the cue is wrong: nothing signs there).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Boot {
    pub item: usize,
    pub at: u64,
}

impl Boot {
    /// A file's first byte.
    pub fn start(item: usize) -> Boot {
        Boot { item, at: 0 }
    }
}

/// The discs of a file no set names.
pub const LOOSE_DISCS: usize = 1;

/// What one folder holds: its sets, the files that are no set's (indices), and why a descriptor
/// was refused (its index).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Recognised {
    pub sets: Vec<Set>,
    pub loose: Vec<usize>,
    pub problems: Vec<(usize, Problem)>,
    /// Of the refused sets, those refused for a name they give (`member-missing`, `member-not-file`,
    /// `member-not-sibling`, ...): the descriptor's index and every name with that problem, in its
    /// order (a scan names the missing ones, ADR-048 A16 point 5).
    pub at_fault: Vec<(usize, Vec<String>)>,
}

/// A name a descriptor gives, and whether it is a data track (cue, gdi).
#[derive(Debug, Clone, PartialEq, Eq)]
struct Ref {
    name: String,
    data: bool,
}

/// What a descriptor says: the names it gives, and a cue's boot track (the position in `refs` of the
/// file that holds it, and the byte of its `INDEX 01` there).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct Parsed {
    refs: Vec<Ref>,
    boot: Option<(usize, u64)>,
}

/// The two tracks of a disc that matter: whose hash is the entry's, and where it signs.
#[derive(Debug, Clone, Copy)]
struct Disc {
    primary: usize,
    boot: Boot,
}

impl Disc {
    /// A disc that is one file, or whose signature is read where its hash is.
    fn of(primary: usize) -> Disc {
        Disc {
            primary,
            boot: Boot::start(primary),
        }
    }
}

/// The folder's sets and loose files.
pub fn recognise(items: &[Item]) -> Recognised {
    let mut out = Recognised::default();
    let mut claimed = vec![false; items.len()];
    let index = Index::new(items);
    let mut descriptors: Vec<(usize, SetKind)> = items
        .iter()
        .enumerate()
        .filter(|(_, i)| i.kind == ItemKind::File)
        .filter_map(|(n, i)| set_kind(i.name).map(|k| (n, k)))
        .collect();
    // The m3us first, then the rest, each in name order.
    descriptors.sort_by(|(a, ka), (b, kb)| {
        (*ka != SetKind::M3u, items[*a].name).cmp(&(*kb != SetKind::M3u, items[*b].name))
    });
    for (d, kind) in descriptors {
        if claimed[d] {
            continue;
        }
        let mut build = Build {
            items,
            index: &index,
            claimed: &claimed,
            members: vec![d],
            seen: HashSet::from([d]),
            touched: Vec::new(),
            problem: None,
            faults: Vec::new(),
        };
        let found = build.set(d, kind);
        let Build {
            members,
            touched,
            problem,
            faults,
            ..
        } = build;
        match (problem, found) {
            (None, Some((Disc { primary, boot }, discs))) => {
                for &m in &members {
                    claimed[m] = true;
                }
                out.sets.push(Set {
                    kind,
                    members,
                    primary,
                    boot,
                    discs,
                });
            }
            (problem, _) => {
                // Every name resolved and none was added: nothing to be a set of.
                let problem = problem.unwrap_or(Problem::SetEmpty);
                claimed[d] = true;
                for t in touched {
                    claimed[t] = true;
                }
                let names: Vec<String> = faults
                    .into_iter()
                    .filter_map(|(p, name)| (p == problem).then_some(name))
                    .collect();
                if !names.is_empty() {
                    out.at_fault.push((d, names));
                }
                out.problems.push((d, problem));
            }
        }
    }
    out.loose = (0..items.len())
        .filter(|&n| items[n].kind == ItemKind::File && !claimed[n])
        .collect();
    out
}

/// The names of `folder` a descriptor's names may resolve to (case ignored, as [`recognise`] looks
/// them up; it then decides), for a caller that shows [`recognise`] one set of a folder and not
/// the folder: `ruya-pack rom-hash`. An m3u gives its discs only, whose own descriptors the caller
/// asks for next.
pub fn named(kind: SetKind, bytes: &[u8], folder: &[String]) -> Result<Vec<String>, Problem> {
    let wanted: HashSet<String> = parse(kind, bytes)?
        .refs
        .iter()
        .map(|r| r.name.to_lowercase())
        .collect();
    Ok(folder
        .iter()
        .filter(|name| wanted.contains(&name.to_lowercase()))
        .cloned()
        .collect())
}

/// One set being put together.
struct Build<'a, 'b> {
    items: &'b [Item<'a>],
    index: &'b Index<'a>,
    claimed: &'b [bool],
    members: Vec<usize>,
    seen: HashSet<usize>,
    /// Every file a name resolved to, for the claim of a refused set.
    touched: Vec<usize>,
    /// The first problem met (the set is then refused; the rest is still resolved, so that all
    /// it names is claimed).
    problem: Option<Problem>,
    /// The names it gives that are no file of its folder, and why, in its order.
    faults: Vec<(Problem, String)>,
}

impl Build<'_, '_> {
    fn note(&mut self, p: Problem) {
        self.problem.get_or_insert(p);
    }

    /// The set of descriptor `d`: its first disc's two tracks and its discs, `None` when nothing
    /// resolved.
    fn set(&mut self, d: usize, kind: SetKind) -> Option<(Disc, usize)> {
        let parsed = match self.refs(d, kind) {
            Ok(parsed) => parsed,
            Err(p) => {
                self.note(p);
                return None;
            }
        };
        match kind {
            SetKind::Cue | SetKind::Gdi => self.tracks(&parsed).map(|disc| (disc, 1)),
            SetKind::M3u => {
                let mut first = None;
                // Each disc added once, whatever it holds (a cue or gdi with its tracks, or a
                // plain image); a disc refused here leaves the set refused.
                let mut discs = 0;
                for r in &parsed.refs {
                    let Some(disc) = self.resolve(&r.name) else {
                        continue;
                    };
                    if disc == d || set_kind(self.items[disc].name) == Some(SetKind::M3u) {
                        self.note(Problem::SetNested);
                        continue;
                    }
                    if !self.add(disc) {
                        continue;
                    }
                    discs += 1;
                    let tracks = match set_kind(self.items[disc].name) {
                        Some(k @ (SetKind::Cue | SetKind::Gdi)) => match self.refs(disc, k) {
                            Ok(parsed) => self.tracks(&parsed),
                            Err(p) => {
                                self.note(p);
                                None
                            }
                        },
                        _ => Some(Disc::of(disc)),
                    };
                    first = first.or(tracks);
                }
                first.map(|disc| (disc, discs))
            }
        }
    }

    /// What descriptor `d` says.
    fn refs(&self, d: usize, kind: SetKind) -> Result<Parsed, Problem> {
        let parsed = parse(kind, self.items[d].text?)?;
        if parsed.refs.is_empty() {
            return Err(Problem::SetEmpty);
        }
        Ok(parsed)
    }

    /// A cue's or a gdi's tracks added; its primary is the largest data track, else the first
    /// track, and its boot track the one the cue gives, else the primary.
    fn tracks(&mut self, parsed: &Parsed) -> Option<Disc> {
        let mut first = None;
        let mut data = Vec::new();
        let mut boot = None;
        for (n, r) in parsed.refs.iter().enumerate() {
            let Some(t) = self.resolve(&r.name) else {
                continue;
            };
            if !self.add(t) {
                continue;
            }
            first = first.or(Some(t));
            if r.data {
                data.push(t);
            }
            if let Some((_, at)) = parsed.boot.filter(|(file, _)| *file == n) {
                boot = Some(Boot { item: t, at });
            }
        }
        let primary = self.largest(&data).or(first)?;
        Some(Disc {
            primary,
            boot: boot.unwrap_or(Boot::start(primary)),
        })
    }

    /// The largest of `tracks` by size, the first on a tie (A26 point 3, A29 point 1).
    fn largest(&self, tracks: &[usize]) -> Option<usize> {
        tracks
            .iter()
            .copied()
            .reduce(|best, t| match self.items[t].size > self.items[best].size {
                true => t,
                false => best,
            })
    }

    /// The item a name gives, or the problem noted.
    fn resolve(&mut self, name: &str) -> Option<usize> {
        match resolve(self.items, self.index, name) {
            Ok(i) => {
                self.touched.push(i);
                Some(i)
            }
            Err(p) => {
                self.faults.push((p, name.to_owned()));
                self.note(p);
                None
            }
        }
    }

    /// `i` becomes a member; false (and the problem noted) when it is one already or another
    /// set's.
    fn add(&mut self, i: usize) -> bool {
        if !self.seen.insert(i) {
            self.note(Problem::MemberDuplicate);
            return false;
        }
        if self.claimed[i] {
            self.note(Problem::MemberShared);
            return false;
        }
        self.members.push(i);
        if self.members.len() > MAX_MEMBERS {
            self.note(Problem::TooManyMembers);
        }
        true
    }
}

/// The folder's names, looked up exactly and with case ignored; built once per folder, so a
/// lookup does not scan the folder.
struct Index<'a> {
    exact: HashMap<&'a str, usize>,
    /// Each lower-case name: its first item, and whether a second one has it too.
    lower: HashMap<String, (usize, bool)>,
}

impl<'a> Index<'a> {
    fn new(items: &[Item<'a>]) -> Index<'a> {
        let mut exact = HashMap::with_capacity(items.len());
        let mut lower: HashMap<String, (usize, bool)> = HashMap::with_capacity(items.len());
        for (n, i) in items.iter().enumerate() {
            exact.entry(i.name).or_insert(n);
            lower
                .entry(i.name.to_lowercase())
                .and_modify(|(_, twice)| *twice = true)
                .or_insert((n, false));
        }
        Index { exact, lower }
    }
}

/// The folder's file a descriptor's name gives: a plain sibling name, matched exactly, else with
/// case ignored, and a regular file.
fn resolve(items: &[Item], index: &Index, name: &str) -> Result<usize, Problem> {
    if name.contains(['/', '\\', ':']) || !ruya_fs::valid_file_name(name) {
        return Err(Problem::MemberNotSibling);
    }
    let found = match index.exact.get(name) {
        Some(&i) => i,
        None => match index.lower.get(&name.to_lowercase()) {
            None => return Err(Problem::MemberMissing),
            Some(&(i, false)) => i,
            Some(&(_, true)) => return Err(Problem::MemberAmbiguous),
        },
    };
    match items[found].kind {
        ItemKind::File => Ok(found),
        ItemKind::Link => Err(Problem::MemberLink),
        ItemKind::Other => Err(Problem::MemberNotFile),
    }
}

/// What a descriptor says. Not UTF-8 (after a byte-order mark) or not its format is
/// [`Problem::SetBad`].
fn parse(kind: SetKind, bytes: &[u8]) -> Result<Parsed, Problem> {
    let bytes = bytes.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(bytes);
    let text = std::str::from_utf8(bytes).map_err(|_| Problem::SetBad)?;
    let names = |refs| Parsed { refs, boot: None };
    match kind {
        SetKind::Cue => parse_cue(text),
        SetKind::Gdi => parse_gdi(text).map(names),
        SetKind::M3u => Ok(names(parse_m3u(text))),
    }
}

/// The first word of `s` and what follows it.
fn word(s: &str) -> (&str, &str) {
    let s = s.trim_start();
    match s.find(char::is_whitespace) {
        Some(n) => (&s[..n], &s[n..]),
        None => (s, ""),
    }
}

/// A name, in double quotes (spaces allowed) or one word, and what follows it.
fn name_field(s: &str) -> Result<(&str, &str), Problem> {
    let s = s.trim_start();
    let (name, rest) = match s.strip_prefix('"') {
        Some(q) => {
            let end = q.find('"').ok_or(Problem::SetBad)?;
            (&q[..end], &q[end + 1..])
        }
        None => word(s),
    };
    if name.is_empty() {
        return Err(Problem::SetBad);
    }
    Ok((name, rest))
}

/// The frames (sectors) of a second of a CD, the last field of an `INDEX` time.
const FRAMES: u64 = 75;
/// The bytes of a raw sector: an audio track's, and a data mode's that names no size.
const RAW_SECTOR: u64 = 2352;

/// One `TRACK` of a cue, and where it is in its file.
struct Track {
    /// The file it is in, by its position in the cue.
    file: usize,
    data: bool,
    /// After the `REM HIGH-DENSITY AREA` line.
    high: bool,
    /// The bytes of one of its sectors.
    sector: u64,
    /// Its first `INDEX` in the file (its pregap's when the file holds one): the frame and the byte.
    start: Option<(u64, u64)>,
    /// The byte of its `INDEX 01`.
    index_01: Option<u64>,
}

/// `FILE "<name>" <type>` lines; `TRACK <n> <mode>` lines, whose first in a file tells whether the
/// file is data (not `AUDIO`, nor `CDG`, audio with graphics), and their `INDEX <n> <mm:ss:ff>`
/// lines, where they are in the file; `REM HIGH-DENSITY AREA` starts the area a GD-ROM boots from.
/// A track is in the file its `INDEX 01` is in: a tool that appends each gap to the file before
/// writes a track's `TRACK` and `INDEX 00` under that file, then the next `FILE`, then its
/// `INDEX 01`. Other commands are read past, and so is an `INDEX` that is no time.
fn parse_cue(text: &str) -> Result<Parsed, Problem> {
    let mut refs: Vec<Ref> = Vec::new();
    let mut tracks: Vec<Track> = Vec::new();
    let mut high = false;
    for line in text.lines() {
        let (command, rest) = word(line);
        if command.eq_ignore_ascii_case("FILE") {
            let (name, _) = name_field(rest)?;
            refs.push(Ref {
                name: name.to_owned(),
                data: false,
            });
        } else if command.eq_ignore_ascii_case("REM") {
            high |= rest.trim().eq_ignore_ascii_case("HIGH-DENSITY AREA");
        } else if command.eq_ignore_ascii_case("TRACK") {
            let file = refs.len().checked_sub(1).ok_or(Problem::SetBad)?;
            let (_, rest) = word(rest);
            let (mode, _) = word(rest);
            tracks.push(Track {
                file,
                data: !["", "AUDIO", "CDG"]
                    .iter()
                    .any(|m| mode.eq_ignore_ascii_case(m)),
                high,
                sector: sector_of(mode),
                start: None,
                index_01: None,
            });
        } else if command.eq_ignore_ascii_case("INDEX") {
            let (number, rest) = word(rest);
            if let (Ok(number), Some(frame)) = (number.parse(), frame_of(word(rest).0)) {
                if let Some(file) = refs.len().checked_sub(1) {
                    index(&mut tracks, number, frame, (file, high));
                }
            }
        }
    }
    // The first track in a file is the last one written here.
    for t in tracks.iter().rev() {
        refs[t.file].data = t.data;
    }
    let first = |high: bool| tracks.iter().find(|t| t.data && t.high == high);
    let boot = first(true).or(first(false));
    let boot = boot.map(|t| {
        let start = t.start.map_or(0, |(_, byte)| byte);
        (t.file, t.index_01.unwrap_or(start))
    });
    Ok(Parsed { refs, boot })
}

/// The last track's `INDEX <number>` at `frame` of the cue's last file (its position, and whether it
/// is in the high-density area). The tracks before it in the file are counted in their own sector
/// sizes. A cue is the drive's: numbers that make no sense saturate, and the worst they give is a
/// byte where nothing signs. The first `INDEX 01` of a track counts.
fn index(tracks: &mut [Track], number: u32, frame: u64, (file, high): (usize, bool)) {
    let Some((track, before)) = tracks.split_last_mut() else {
        return;
    };
    if track.index_01.is_some() {
        return;
    }
    if track.file != file {
        // A `FILE` since its `TRACK`: only its `INDEX 01` tells that the track is in it.
        if number != 1 {
            return;
        }
        (track.file, track.high, track.start) = (file, high, None);
    }
    let bytes = |from: u64, sector: u64| frame.saturating_sub(from).saturating_mul(sector);
    let (start, byte) = *track.start.get_or_insert_with(|| {
        let earlier = before.iter().rev().take_while(|t| t.file == file);
        let byte = match earlier.filter_map(|t| Some((t.start?, t.sector))).next() {
            Some(((start, byte), sector)) => byte.saturating_add(bytes(start, sector)),
            None => bytes(0, track.sector),
        };
        (frame, byte)
    });
    if number == 1 {
        track.index_01 = Some(byte.saturating_add(bytes(start, track.sector)));
    }
}

/// The bytes of a sector of a cue's track mode: the number after its slash (`MODE1/2048`), else a
/// raw sector's; a `CDG` (audio with graphics) sector holds 96 bytes of subcode more.
fn sector_of(mode: &str) -> u64 {
    if mode.eq_ignore_ascii_case("CDG") {
        return RAW_SECTOR + 96;
    }
    mode.split_once('/')
        .and_then(|(_, size)| size.parse::<u32>().ok())
        .map_or(RAW_SECTOR, u64::from)
}

/// The frame of an `INDEX` time, `<minutes>:<seconds>:<frames>`.
fn frame_of(time: &str) -> Option<u64> {
    let mut fields = time
        .split(':')
        .map(|f| f.parse::<u32>().ok().map(u64::from));
    let (minutes, seconds, frames) = (fields.next()??, fields.next()??, fields.next()??);
    fields
        .next()
        .is_none()
        .then_some((minutes * 60 + seconds) * FRAMES + frames)
}

/// The track count, then one line per track: `<n> <lba> <type> <sector size> <name> <offset>`
/// (type 4 is data, 0 audio; the name quoted when it has spaces). A count that does not match
/// the lines is [`Problem::SetBad`].
fn parse_gdi(text: &str) -> Result<Vec<Ref>, Problem> {
    let mut lines = text.lines().map(str::trim).filter(|l| !l.is_empty());
    let count: usize = lines
        .next()
        .and_then(|l| l.parse().ok())
        .ok_or(Problem::SetBad)?;
    let mut refs = Vec::new();
    for line in lines {
        let (_, rest) = word(line);
        let (_, rest) = word(rest);
        let (kind, rest) = word(rest);
        let (_, rest) = word(rest);
        let kind: u32 = kind.parse().map_err(|_| Problem::SetBad)?;
        let (name, rest) = name_field(rest)?;
        if word(rest).0.is_empty() {
            return Err(Problem::SetBad);
        }
        refs.push(Ref {
            name: name.to_owned(),
            data: kind == 4,
        });
    }
    if refs.len() != count {
        return Err(Problem::SetBad);
    }
    Ok(refs)
}

/// One disc per line; empty lines and `#` comments are read past.
fn parse_m3u(text: &str) -> Vec<Ref> {
    text.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .map(|l| Ref {
            name: l.to_owned(),
            data: true,
        })
        .collect()
}

#[cfg(test)]
mod tests;
