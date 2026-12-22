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
//! The primary member (A10 point 6, whose SHA-1 is the entry's): for a cue its first data track (the
//! first `TRACK` of a `FILE` that is not `AUDIO`; its signature is read there), for a gdi its largest
//! data track (type 4; the first on a tie: A26 point 3, the one track the dats list), for either its
//! first track when all are audio, for an m3u its first disc's primary (a plain image is its own).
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
    /// Its discs, the one disc count of services/ (the index keeps it, `ruya_ids::check_disc_count`
    /// holds it to the members): a cue or a gdi is 1, an m3u the discs it resolved (a disc's cue
    /// or gdi and its tracks count once; a refused set has no count). A loose file is 1 disc too
    /// ([`LOOSE_DISCS`]).
    pub discs: usize,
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
    /// Of the refused sets, those refused as [`Problem::MemberMissing`]: the descriptor's index and
    /// the names it gives that are not in the folder, in its order (a scan names them, ADR-048 A16
    /// point 5).
    pub incomplete: Vec<(usize, Vec<String>)>,
}

/// A name a descriptor gives, and whether it is a data track (cue, gdi).
#[derive(Debug, Clone, PartialEq, Eq)]
struct Ref {
    name: String,
    data: bool,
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
            missing: Vec::new(),
        };
        let found = build.set(d, kind);
        let Build {
            members,
            touched,
            problem,
            missing,
            ..
        } = build;
        match (problem, found) {
            (None, Some((primary, discs))) => {
                for &m in &members {
                    claimed[m] = true;
                }
                out.sets.push(Set {
                    kind,
                    members,
                    primary,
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
                if problem == Problem::MemberMissing {
                    out.incomplete.push((d, missing));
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
    /// The names it gives that are not in the folder, in its order.
    missing: Vec<String>,
}

impl Build<'_, '_> {
    fn note(&mut self, p: Problem) {
        self.problem.get_or_insert(p);
    }

    /// The set of descriptor `d`; its primary member and its discs, `None` when nothing resolved.
    fn set(&mut self, d: usize, kind: SetKind) -> Option<(usize, usize)> {
        let refs = match self.refs(d, kind) {
            Ok(refs) => refs,
            Err(p) => {
                self.note(p);
                return None;
            }
        };
        match kind {
            SetKind::Cue | SetKind::Gdi => self.tracks(kind, &refs).map(|primary| (primary, 1)),
            SetKind::M3u => {
                let mut primary = None;
                // Each disc added once, whatever it holds (a cue or gdi with its tracks, or a
                // plain image); a disc refused here leaves the set refused.
                let mut discs = 0;
                for r in &refs {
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
                    let disc_primary = match set_kind(self.items[disc].name) {
                        Some(k @ (SetKind::Cue | SetKind::Gdi)) => match self.refs(disc, k) {
                            Ok(tracks) => self.tracks(k, &tracks),
                            Err(p) => {
                                self.note(p);
                                None
                            }
                        },
                        _ => Some(disc),
                    };
                    primary = primary.or(disc_primary);
                }
                primary.map(|primary| (primary, discs))
            }
        }
    }

    /// The parsed names of descriptor `d`.
    fn refs(&self, d: usize, kind: SetKind) -> Result<Vec<Ref>, Problem> {
        let refs = parse(kind, self.items[d].text?)?;
        if refs.is_empty() {
            return Err(Problem::SetEmpty);
        }
        Ok(refs)
    }

    /// The tracks of a `kind` (cue or gdi) added; its primary: the first data track of a cue, the
    /// largest of a gdi, else the first track.
    fn tracks(&mut self, kind: SetKind, refs: &[Ref]) -> Option<usize> {
        let mut first = None;
        let mut data = Vec::new();
        for r in refs {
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
        }
        match kind {
            SetKind::Gdi => self.largest(&data),
            SetKind::Cue | SetKind::M3u => data.first().copied(),
        }
        .or(first)
    }

    /// The largest of `tracks` by size, the first on a tie (A26 point 3).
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
                if p == Problem::MemberMissing {
                    self.missing.push(name.to_owned());
                }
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

/// A descriptor's names. Not UTF-8 (after a byte-order mark) or not its format is
/// [`Problem::SetBad`].
fn parse(kind: SetKind, bytes: &[u8]) -> Result<Vec<Ref>, Problem> {
    let bytes = bytes.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(bytes);
    let text = std::str::from_utf8(bytes).map_err(|_| Problem::SetBad)?;
    match kind {
        SetKind::Cue => parse_cue(text),
        SetKind::Gdi => parse_gdi(text),
        SetKind::M3u => Ok(parse_m3u(text)),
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

/// `FILE "<name>" <type>` lines; a `TRACK <n> <mode>` line tells whether its file's first track
/// is data. Other commands are read past.
fn parse_cue(text: &str) -> Result<Vec<Ref>, Problem> {
    let mut refs: Vec<Ref> = Vec::new();
    let mut first_track = false;
    for line in text.lines() {
        let (command, rest) = word(line);
        if command.eq_ignore_ascii_case("FILE") {
            let (name, _) = name_field(rest)?;
            refs.push(Ref {
                name: name.to_owned(),
                data: false,
            });
            first_track = true;
        } else if command.eq_ignore_ascii_case("TRACK") {
            let Some(file) = refs.last_mut() else {
                return Err(Problem::SetBad);
            };
            if first_track {
                let (_, rest) = word(rest);
                let (mode, _) = word(rest);
                file.data = !mode.is_empty() && !mode.eq_ignore_ascii_case("AUDIO");
                first_track = false;
            }
        }
    }
    Ok(refs)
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
