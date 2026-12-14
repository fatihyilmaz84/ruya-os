//! Host fixtures of the import helper (RUY-1309): a drive in memory, zip and 7z archives built
//! here, one run of a job, and what it sent.
#![allow(dead_code)]

use std::collections::BTreeMap;
use std::io::{self, Cursor, Write};
use std::time::Duration;

use flate2::write::DeflateEncoder;
use flate2::Compression;
use ruya_fs::walk::{list_capped, Listing, Meta, ScanSource};
use ruya_fs::Kind;
use ruya_romimport::import::{self, Drive, Ended};
use ruya_romimport::problem::Problem;
use ruya_romimport::stage::MemoryStage;
use ruya_romimport::wire::{
    Done, Entry, Message, Request, ScanDone, ScanEntry, ScanIncomplete, Wanted,
};
use ruya_systems::Systems;

/// What is at a path of the fake drive.
#[derive(Debug, Clone)]
pub enum Node {
    Dir,
    File(Vec<u8>),
    Link,
    Fifo,
    /// A file the walk sees but that cannot be opened.
    Unreadable,
}

/// A drive in memory: paths from its root, `/` separated; folders above a path are made.
#[derive(Debug, Clone, Default)]
pub struct FakeDrive {
    nodes: BTreeMap<String, Node>,
}

impl FakeDrive {
    pub fn new() -> FakeDrive {
        FakeDrive::default()
    }

    fn put(&mut self, path: &str, node: Node) -> &mut Self {
        let mut at = String::new();
        let parts: Vec<&str> = path.split('/').collect();
        for p in &parts[..parts.len() - 1] {
            if !at.is_empty() {
                at.push('/');
            }
            at.push_str(p);
            self.nodes.entry(at.clone()).or_insert(Node::Dir);
        }
        self.nodes.insert(path.to_owned(), node);
        self
    }

    pub fn file(&mut self, path: &str, data: impl Into<Vec<u8>>) -> &mut Self {
        self.put(path, Node::File(data.into()))
    }

    pub fn dir(&mut self, path: &str) -> &mut Self {
        self.put(path, Node::Dir)
    }

    pub fn link(&mut self, path: &str) -> &mut Self {
        self.put(path, Node::Link)
    }

    pub fn fifo(&mut self, path: &str) -> &mut Self {
        self.put(path, Node::Fifo)
    }

    pub fn unreadable(&mut self, path: &str) -> &mut Self {
        self.put(path, Node::Unreadable)
    }
}

impl ScanSource for FakeDrive {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        let prefix = if dir.is_empty() {
            String::new()
        } else {
            format!("{dir}/")
        };
        let names: Vec<io::Result<std::ffi::OsString>> = self
            .nodes
            .keys()
            .filter_map(|k| k.strip_prefix(&prefix))
            .filter(|rest| !rest.is_empty() && !rest.contains('/'))
            .map(|n| Ok(n.into()))
            .collect();
        Ok(list_capped(names, max, stop))
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        let (kind, bytes) = match self.nodes.get(path) {
            None if path.is_empty() => (Kind::Dir, 0),
            None => return Err("no such entry".into()),
            Some(Node::Dir) => (Kind::Dir, 0),
            Some(Node::File(d)) => (Kind::File, d.len() as u64),
            Some(Node::Unreadable) => (Kind::File, 1),
            Some(Node::Link) => (Kind::Link, 0),
            Some(Node::Fifo) => (Kind::Other, 0),
        };
        let ino = self.nodes.keys().position(|k| k == path).unwrap_or(0) as u64 + 1;
        Ok(Meta {
            kind,
            bytes,
            size: bytes,
            dev: 1,
            ino,
            links: 1,
        })
    }
}

impl Drive for FakeDrive {
    type File = Cursor<Vec<u8>>;

    fn open(&self, rel: &str) -> io::Result<Cursor<Vec<u8>>> {
        match self.nodes.get(rel) {
            Some(Node::File(d)) => Ok(Cursor::new(d.clone())),
            Some(Node::Unreadable) => Err(io::ErrorKind::PermissionDenied.into()),
            _ => Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "not a regular file",
            )),
        }
    }
}

/// What one job sent, and the staging folder it left.
pub struct Run {
    pub messages: Vec<Message>,
    pub ended: Ended,
    pub stage: MemoryStage,
}

impl Run {
    /// The entries sent; each one is held to the member order and the disc count gamedata's index
    /// and mover accept (`ruya_ids::check_member_order`, ADR-048 A11 point 7;
    /// `ruya_ids::check_disc_count`, RUY-1591), so the importer and the index cannot drift: every
    /// test that reads entries asserts it.
    pub fn entries(&self) -> Vec<&Entry> {
        let entries: Vec<&Entry> = self
            .messages
            .iter()
            .filter_map(|m| match m {
                Message::Entry(e) => Some(e),
                _ => None,
            })
            .collect();
        for e in &entries {
            let first = e.members.first().map_or("", |m| m.name.as_str());
            assert_eq!(
                ruya_ids::check_member_order(first, e.members.len(), usize::from(e.primary)),
                Ok(()),
                "{} {:?} is not sent in the order the index reads",
                e.kind.as_str(),
                e.path
            );
            assert_eq!(
                ruya_ids::check_disc_count(first, e.members.len(), usize::from(e.discs)),
                Ok(()),
                "{} {:?} has a disc count the index refuses",
                e.kind.as_str(),
                e.path
            );
        }
        entries
    }

    /// Every (problem, path, inner) sent.
    pub fn problems(&self) -> Vec<(Problem, String, String)> {
        self.messages
            .iter()
            .filter_map(|m| match m {
                Message::Problem {
                    problem,
                    path,
                    inner,
                } => Some((*problem, path.clone(), inner.clone())),
                _ => None,
            })
            .collect()
    }

    pub fn codes(&self) -> Vec<Problem> {
        self.problems().into_iter().map(|(p, _, _)| p).collect()
    }

    pub fn done(&self) -> Done {
        match &self.ended {
            Ended::Done(d) => *d,
            other => panic!("the job did not finish: {other:?}"),
        }
    }

    /// Each entry as (kind, path, inner, member names).
    pub fn shapes(&self) -> Vec<(String, String, String, Vec<String>)> {
        self.entries()
            .iter()
            .map(|e| {
                (
                    e.kind.as_str().to_owned(),
                    e.path.clone(),
                    e.inner.clone(),
                    e.members.iter().map(|m| m.name.clone()).collect(),
                )
            })
            .collect()
    }

    /// A scan's entries, each held to the disc count the index accepts.
    pub fn scanned(&self) -> Vec<&ScanEntry> {
        let entries: Vec<&ScanEntry> = self
            .messages
            .iter()
            .filter_map(|m| match m {
                Message::ScanEntry(e) => Some(e),
                _ => None,
            })
            .collect();
        for e in &entries {
            let first = e.members.first().map_or("", |m| m.name.as_str());
            assert_eq!(
                ruya_ids::check_disc_count(first, e.members.len(), usize::from(e.discs)),
                Ok(()),
                "{first}: a disc count the index refuses"
            );
        }
        entries
    }

    /// A scan's entries as (group, kind, member names and sizes).
    pub fn scan_shapes(&self) -> Vec<ScanShape> {
        self.scanned()
            .iter()
            .map(|e| {
                (
                    e.group.clone(),
                    e.kind.as_str(),
                    e.members.iter().map(|m| (m.name.clone(), m.size)).collect(),
                )
            })
            .collect()
    }

    pub fn incomplete(&self) -> Vec<&ScanIncomplete> {
        self.messages
            .iter()
            .filter_map(|m| match m {
                Message::ScanIncomplete(i) => Some(i),
                _ => None,
            })
            .collect()
    }

    pub fn scan_done(&self) -> ScanDone {
        match &self.ended {
            Ended::Scanned(d) => *d,
            other => panic!("the scan did not finish: {other:?}"),
        }
    }

    /// The staged numbers that are still in the staging folder.
    pub fn staged(&self) -> Vec<u32> {
        self.stage.memory().files.keys().copied().collect()
    }

    /// The bytes staged as `<job>/<id>`.
    pub fn bytes(&self, id: u32) -> Vec<u8> {
        self.stage
            .memory()
            .files
            .get(&id)
            .cloned()
            .unwrap_or_default()
    }
}

/// The image's systems file, as the helper reads it (ADR-048 A16 point 3: what is a game).
pub fn systems() -> Systems {
    Systems::parse(ruya_systems::IMAGE_SYSTEMS).expect("the image's systems file")
}

/// An import of every group.
pub fn every() -> Request {
    Request::Import(Wanted::Every)
}

/// An import of these groups only (`""`: the entries that need a system).
pub fn only(groups: &[&str]) -> Request {
    Request::Import(Wanted::Only(groups.iter().map(|g| g.to_string()).collect()))
}

/// A scan's entry as (group, kind, member names and sizes).
pub type ScanShape = (String, &'static str, Vec<(String, u64)>);

/// One import of every group over `drive` with a fresh staging folder.
pub fn run(drive: &FakeDrive) -> Run {
    run_with(drive, MemoryStage::new())
}

pub fn run_with(drive: &FakeDrive, stage: MemoryStage) -> Run {
    request(drive, &every(), stage)
}

/// One request over `drive` with the image's systems; a scan gets the staging folder too, and
/// must leave it untouched.
pub fn request(drive: &FakeDrive, request: &Request, stage: MemoryStage) -> Run {
    let mut messages = Vec::new();
    let mut s = stage.clone();
    let ended = import::run(drive, &systems(), request, &mut s, &mut messages, &|| {
        Duration::ZERO
    })
    .expect("the sink");
    Run {
        messages,
        ended,
        stage,
    }
}

/// One scan over `drive`.
pub fn scan(drive: &FakeDrive) -> Run {
    request(drive, &Request::Scan, MemoryStage::new())
}

/// One entry of a test zip: a name, its bytes, deflated or stored, and a Unix mode (type bits
/// included) when it has one.
#[derive(Debug, Clone)]
pub struct Z {
    pub name: String,
    pub data: Vec<u8>,
    pub deflate: bool,
    pub mode: Option<u32>,
}

impl Z {
    pub fn file(name: &str, data: impl Into<Vec<u8>>) -> Z {
        Z {
            name: name.to_owned(),
            data: data.into(),
            deflate: true,
            mode: None,
        }
    }

    pub fn dir(name: &str) -> Z {
        Z {
            name: format!("{}/", name.trim_end_matches('/')),
            data: Vec::new(),
            deflate: false,
            mode: None,
        }
    }

    pub fn mode(mut self, mode: u32) -> Z {
        self.mode = Some(mode);
        self
    }
}

pub fn deflate(data: &[u8]) -> Vec<u8> {
    let mut e = DeflateEncoder::new(Vec::new(), Compression::best());
    e.write_all(data).expect("deflate");
    e.finish().expect("deflate")
}

/// A plain zip (no data descriptors, no extra fields, no ZIP64), as most tools write one.
pub fn zip(entries: &[Z]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut cd = Vec::new();
    for e in entries {
        let crc = crc32fast::hash(&e.data);
        let packed = if e.deflate {
            deflate(&e.data)
        } else {
            e.data.clone()
        };
        let method: u16 = if e.deflate { 8 } else { 0 };
        let flags: u16 = if e.name.is_ascii() { 0 } else { 0x800 };
        let offset = out.len() as u32;
        let name = e.name.as_bytes();
        let w16 = |v: &mut Vec<u8>, x: u16| v.extend(x.to_le_bytes());
        let w32 = |v: &mut Vec<u8>, x: u32| v.extend(x.to_le_bytes());
        w32(&mut out, 0x0403_4b50);
        w16(&mut out, 20);
        w16(&mut out, flags);
        w16(&mut out, method);
        w16(&mut out, 0);
        w16(&mut out, 0x21);
        w32(&mut out, crc);
        w32(&mut out, packed.len() as u32);
        w32(&mut out, e.data.len() as u32);
        w16(&mut out, name.len() as u16);
        w16(&mut out, 0);
        out.extend(name);
        out.extend(&packed);
        w32(&mut cd, 0x0201_4b50);
        w16(&mut cd, if e.mode.is_some() { (3 << 8) | 20 } else { 20 });
        w16(&mut cd, 20);
        w16(&mut cd, flags);
        w16(&mut cd, method);
        w16(&mut cd, 0);
        w16(&mut cd, 0x21);
        w32(&mut cd, crc);
        w32(&mut cd, packed.len() as u32);
        w32(&mut cd, e.data.len() as u32);
        w16(&mut cd, name.len() as u16);
        w16(&mut cd, 0);
        w16(&mut cd, 0);
        w16(&mut cd, 0);
        w16(&mut cd, 0);
        w32(&mut cd, e.mode.map_or(0, |m| m << 16));
        w32(&mut cd, offset);
        cd.extend(name);
    }
    let cd_off = out.len() as u32;
    out.extend(&cd);
    out.extend(0x0605_4b50u32.to_le_bytes());
    out.extend([0u8; 4]);
    out.extend((entries.len() as u16).to_le_bytes());
    out.extend((entries.len() as u16).to_le_bytes());
    out.extend((cd.len() as u32).to_le_bytes());
    out.extend(cd_off.to_le_bytes());
    out.extend([0u8; 2]);
    out
}

/// A 7z of `(name, bytes)` written by `sevenz-rust2`'s own writer (LZMA2), solid when asked.
pub fn seven_z(files: &[(&str, &[u8])], solid: bool) -> Vec<u8> {
    use sevenz_rust2::{ArchiveEntry, ArchiveWriter, SourceReader};
    let mut w = ArchiveWriter::new(Cursor::new(Vec::new())).expect("writer");
    if solid {
        let entries = files
            .iter()
            .map(|(n, _)| ArchiveEntry::new_file(n))
            .collect();
        let readers = files.iter().map(|(_, d)| SourceReader::new(*d)).collect();
        w.push_archive_entries(entries, readers).expect("solid");
    } else {
        for (n, d) in files {
            w.push_archive_entry(ArchiveEntry::new_file(n), Some(*d))
                .expect("entry");
        }
    }
    w.finish().expect("finish").into_inner()
}

/// A 7z of one entry with Windows attributes (a Unix type in the high bits).
pub fn seven_z_attributes(name: &str, data: &[u8], attributes: u32) -> Vec<u8> {
    use sevenz_rust2::{ArchiveEntry, ArchiveWriter};
    let mut w = ArchiveWriter::new(Cursor::new(Vec::new())).expect("writer");
    let mut e = ArchiveEntry::new_file(name);
    e.has_windows_attributes = true;
    e.windows_attributes = attributes;
    w.push_archive_entry(e, Some(data)).expect("entry");
    w.finish().expect("finish").into_inner()
}

/// The CRCs of a 7z's start header and header set again after a byte of the header was changed.
pub fn reseal_7z(archive: &mut [u8]) {
    let offset = u64::from_le_bytes(archive[12..20].try_into().expect("8 bytes")) as usize;
    let size = u64::from_le_bytes(archive[20..28].try_into().expect("8 bytes")) as usize;
    let crc = crc32fast::hash(&archive[32 + offset..32 + offset + size]);
    archive[28..32].copy_from_slice(&crc.to_le_bytes());
    let start = crc32fast::hash(&archive[12..32]);
    archive[8..12].copy_from_slice(&start.to_le_bytes());
}

/// The header of a 7z (plain or encoded) and where it is.
pub fn header_7z(archive: &[u8]) -> (usize, usize) {
    let offset = u64::from_le_bytes(archive[12..20].try_into().expect("8 bytes")) as usize;
    let size = u64::from_le_bytes(archive[20..28].try_into().expect("8 bytes")) as usize;
    (32 + offset, size)
}

/// A cue of tracks (name, mode).
pub fn cue(tracks: &[(&str, &str)]) -> String {
    tracks
        .iter()
        .enumerate()
        .map(|(n, (f, mode))| {
            format!(
                "FILE \"{f}\" BINARY\n  TRACK {:02} {mode}\n    INDEX 01 00:00:00\n",
                n + 1
            )
        })
        .collect()
}

/// Distinct bytes for a fixture file.
pub fn bytes(seed: &str, len: usize) -> Vec<u8> {
    let mut out = Vec::with_capacity(len);
    let mut x: u32 = seed
        .bytes()
        .fold(2166136261, |h, b| (h ^ u32::from(b)).wrapping_mul(16777619));
    while out.len() < len {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        out.push(x as u8);
    }
    out
}
