//! Host fixtures of the import helper (RUY-1309): a drive in memory, zip and 7z archives built
//! here, one run of a job, and what it sent.
#![allow(dead_code)]

use std::collections::BTreeMap;
use std::io::{self, Cursor, Write};
use std::sync::Mutex;
use std::time::Duration;

use flate2::write::DeflateEncoder;
use flate2::Compression;
use ruya_fs::walk::{list_capped, Listing, Meta, ScanSource};
use ruya_fs::Kind;
use ruya_romimport::import::{self, Drive, Ended, Sink};
use ruya_romimport::limits::Limits;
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
            modified: 0,
            changed: 0,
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

/// A drive that counts the opens of each file, and can serve another content from an open on.
pub struct Watched {
    pub drive: FakeDrive,
    pub opens: Mutex<BTreeMap<String, usize>>,
    /// From its n-th open, `path` reads as these bytes.
    pub changes: Vec<(String, usize, Vec<u8>)>,
}

impl Watched {
    pub fn new(drive: FakeDrive) -> Watched {
        Watched {
            drive,
            opens: Mutex::new(BTreeMap::new()),
            changes: Vec::new(),
        }
    }

    pub fn opened(&self) -> Vec<String> {
        self.opens
            .lock()
            .expect("the opens")
            .keys()
            .cloned()
            .collect()
    }
}

impl ScanSource for Watched {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        self.drive.list(dir, max, stop)
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        self.drive.stat(path)
    }
}

impl Drive for Watched {
    type File = Cursor<Vec<u8>>;

    fn open(&self, rel: &str) -> io::Result<Cursor<Vec<u8>>> {
        let n = {
            let mut opens = self.opens.lock().expect("the opens");
            let n = opens.entry(rel.to_owned()).or_default();
            *n += 1;
            *n
        };
        for (path, from, bytes) in &self.changes {
            if path == rel && n >= *from {
                return Ok(Cursor::new(bytes.clone()));
            }
        }
        self.drive.open(rel)
    }
}

/// What one job sent, and the staging folder it left.
pub struct Run {
    pub messages: Vec<Message>,
    pub ended: Ended,
    pub stage: MemoryStage,
    /// The job's journal lines.
    pub journal: Vec<String>,
}

/// A sink that keeps the messages and the journal lines.
#[derive(Default)]
pub struct Recorded {
    pub messages: Vec<Message>,
    pub journal: Vec<String>,
}

impl Sink for Recorded {
    fn send(&mut self, msg: &Message) -> io::Result<()> {
        self.messages.push(msg.clone());
        Ok(())
    }

    fn journal(&mut self, line: &str) {
        self.journal.push(line.to_owned());
    }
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

/// A scan of the whole drive.
pub const SCAN: Request = Request::Scan { leave_out: false };

/// An import of every group.
pub fn every() -> Request {
    Request::Import {
        wanted: Wanted::Every,
        leave_out: false,
    }
}

/// An import of these groups only (`""`: the entries that need a system).
pub fn only(groups: &[&str]) -> Request {
    Request::Import {
        wanted: Wanted::Only(groups.iter().map(|g| g.to_string()).collect()),
        leave_out: false,
    }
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
    request_with(drive, request, stage, Limits::A11)
}

/// [`request`] under `limits`.
pub fn request_with<D: Drive>(
    drive: &D,
    request: &Request,
    stage: MemoryStage,
    limits: Limits,
) -> Run {
    let mut sink = Recorded::default();
    let mut s = stage.clone();
    let ended = import::run_with(
        drive,
        &systems(),
        request,
        &mut s,
        &mut sink,
        &|| Duration::ZERO,
        limits,
    )
    .expect("the sink");
    Run {
        messages: sink.messages,
        ended,
        stage,
        journal: sink.journal,
    }
}

/// One scan over `drive`.
pub fn scan(drive: &FakeDrive) -> Run {
    request(drive, &SCAN, MemoryStage::new())
}

/// One entry of a test zip: a name, its bytes, deflated or stored, and a Unix mode (type bits
/// included) when it has one. The other fields write what zip tools in the wild write (RUY-1868),
/// or falsify one header field; `Z { flags: Some(2), ..Z::file(..) }` sets one.
#[derive(Debug, Clone)]
pub struct Z {
    pub name: String,
    pub data: Vec<u8>,
    pub deflate: bool,
    pub mode: Option<u32>,
    /// Name bytes written in both headers instead of `name` (a name that is not UTF-8).
    pub raw_name: Option<Vec<u8>>,
    /// The local header's name bytes, when they differ from the central directory's.
    pub local_name: Option<Vec<u8>>,
    /// General purpose flags (default: 0x800 for a name that is not ASCII); a descriptor adds 0x8.
    pub flags: Option<u16>,
    /// "Version made by" (default: Unix (3) with a mode, else MS-DOS (0), version 2.0).
    pub made_by: Option<u16>,
    /// External attributes (default: the mode in the high 16 bits).
    pub external: Option<u32>,
    /// The method both headers declare (default: 8 deflated, else 0); the data stays as packed.
    pub method: Option<u16>,
    /// The bytes written as the entry's data instead of what `deflate` makes of `data`.
    pub packed: Option<Vec<u8>>,
    /// The CRC both headers declare (default: the data's).
    pub crc: Option<u32>,
    /// The uncompressed size both headers declare (default: the data's).
    pub size: Option<u64>,
    pub local_extra: Vec<u8>,
    pub cd_extra: Vec<u8>,
    /// A data descriptor after the data (flag 0x8): the local header's CRC and sizes are 0.
    pub descriptor: Option<Descriptor>,
    /// Both sizes saturated in both headers, the real ones in a ZIP64 extra field.
    pub zip64: bool,
    /// MS-DOS (time, date) of both headers.
    pub dos: (u16, u16),
    /// Bytes written before the entry's local header.
    pub before: Vec<u8>,
    /// The offset the central directory gives (default: where the local header is).
    pub cd_offset: Option<u32>,
    /// Written as a second central directory entry for the entry at this index (a hard link).
    pub alias_of: Option<usize>,
}

/// How an entry's data descriptor is written.
#[derive(Debug, Clone, Copy)]
pub struct Descriptor {
    /// With its signature `PK\7\8`.
    pub signature: bool,
    /// 64-bit sizes.
    pub wide: bool,
}

impl Z {
    pub fn file(name: &str, data: impl Into<Vec<u8>>) -> Z {
        Z {
            name: name.to_owned(),
            data: data.into(),
            deflate: true,
            mode: None,
            raw_name: None,
            local_name: None,
            flags: None,
            made_by: None,
            external: None,
            method: None,
            packed: None,
            crc: None,
            size: None,
            local_extra: Vec::new(),
            cd_extra: Vec::new(),
            descriptor: None,
            zip64: false,
            dos: (0, 0x21),
            before: Vec::new(),
            cd_offset: None,
            alias_of: None,
        }
    }

    pub fn dir(name: &str) -> Z {
        Z {
            deflate: false,
            ..Z::file(&format!("{}/", name.trim_end_matches('/')), Vec::new())
        }
    }

    pub fn mode(mut self, mode: u32) -> Z {
        self.mode = Some(mode);
        self
    }

    /// An entry whose name is these bytes, without the UTF-8 flag (a CP437 name, as MS-DOS and
    /// older Windows tools write one).
    pub fn raw(name: &[u8], data: impl Into<Vec<u8>>) -> Z {
        Z {
            raw_name: Some(name.to_vec()),
            flags: Some(0),
            ..Z::file(&String::from_utf8_lossy(name), data)
        }
    }
}

/// What a test zip has after its central directory.
#[derive(Debug, Clone, Default)]
pub struct End {
    /// The archive comment.
    pub comment: Vec<u8>,
    /// Bytes after the comment (junk, or a second end record).
    pub after: Vec<u8>,
    /// The ZIP64 end record and locator, with the plain end record saturated.
    pub zip64: bool,
    /// The end record's disk numbers (a split archive's part).
    pub disk: u16,
}

pub fn deflate(data: &[u8]) -> Vec<u8> {
    let mut e = DeflateEncoder::new(Vec::new(), Compression::best());
    e.write_all(data).expect("deflate");
    e.finish().expect("deflate")
}

/// A plain zip (no data descriptors, no extra fields, no ZIP64), as most tools write one.
pub fn zip(entries: &[Z]) -> Vec<u8> {
    zip_with(entries, &End::default())
}

/// The zip of `entries` (each written as its fields say) with `end` after its central directory.
pub fn zip_with(entries: &[Z], end: &End) -> Vec<u8> {
    let w16 = |v: &mut Vec<u8>, x: u16| v.extend(x.to_le_bytes());
    let w32 = |v: &mut Vec<u8>, x: u32| v.extend(x.to_le_bytes());
    let w64 = |v: &mut Vec<u8>, x: u64| v.extend(x.to_le_bytes());
    let mut out = Vec::new();
    let mut cd = Vec::new();
    // Each written entry's (offset, crc, packed size, size, flags, method).
    let mut written: Vec<(u32, u32, u64, u64, u16, u16)> = Vec::new();
    for e in entries {
        let name = e
            .raw_name
            .clone()
            .unwrap_or_else(|| e.name.as_bytes().to_vec());
        let mut flags = e.flags.unwrap_or(if e.name.is_ascii() { 0 } else { 0x800 });
        if e.descriptor.is_some() {
            flags |= 0x8;
        }
        let (offset, crc, csize, size, method) = match e.alias_of {
            Some(i) => {
                let (o, c, cs, s, _, m) = written[i];
                (o, c, cs, s, m)
            }
            None => {
                let packed = e.packed.clone().unwrap_or_else(|| {
                    if e.deflate {
                        deflate(&e.data)
                    } else {
                        e.data.clone()
                    }
                });
                let method = e.method.unwrap_or(if e.deflate { 8 } else { 0 });
                let crc = e.crc.unwrap_or_else(|| crc32fast::hash(&e.data));
                let size = e.size.unwrap_or(e.data.len() as u64);
                let csize = packed.len() as u64;
                out.extend(&e.before);
                let offset = out.len() as u32;
                let local_name = e.local_name.clone().unwrap_or_else(|| name.clone());
                let (l_crc, l_csize, l_size) = match (e.descriptor, e.zip64) {
                    (Some(_), _) => (0, 0, 0),
                    (None, true) => (crc, u32::MAX, u32::MAX),
                    (None, false) => (crc, csize as u32, size as u32),
                };
                let mut local_extra = e.local_extra.clone();
                if e.zip64 && e.descriptor.is_none() {
                    w16(&mut local_extra, 1);
                    w16(&mut local_extra, 16);
                    w64(&mut local_extra, size);
                    w64(&mut local_extra, csize);
                }
                w32(&mut out, 0x0403_4b50);
                w16(&mut out, 20);
                w16(&mut out, flags);
                w16(&mut out, method);
                w16(&mut out, e.dos.0);
                w16(&mut out, e.dos.1);
                w32(&mut out, l_crc);
                w32(&mut out, l_csize);
                w32(&mut out, l_size);
                w16(&mut out, local_name.len() as u16);
                w16(&mut out, local_extra.len() as u16);
                out.extend(&local_name);
                out.extend(&local_extra);
                out.extend(&packed);
                if let Some(d) = e.descriptor {
                    if d.signature {
                        w32(&mut out, 0x0807_4b50);
                    }
                    w32(&mut out, crc);
                    if d.wide {
                        w64(&mut out, csize);
                        w64(&mut out, size);
                    } else {
                        w32(&mut out, csize as u32);
                        w32(&mut out, size as u32);
                    }
                }
                (offset, crc, csize, size, method)
            }
        };
        written.push((offset, crc, csize, size, flags, method));
        let made_by = e
            .made_by
            .unwrap_or(if e.mode.is_some() { (3 << 8) | 20 } else { 20 });
        let mut cd_extra = e.cd_extra.clone();
        let (c_csize, c_size) = if e.zip64 {
            w16(&mut cd_extra, 1);
            w16(&mut cd_extra, 16);
            w64(&mut cd_extra, size);
            w64(&mut cd_extra, csize);
            (u32::MAX, u32::MAX)
        } else {
            (csize as u32, size as u32)
        };
        w32(&mut cd, 0x0201_4b50);
        w16(&mut cd, made_by);
        w16(&mut cd, 20);
        w16(&mut cd, flags);
        w16(&mut cd, method);
        w16(&mut cd, e.dos.0);
        w16(&mut cd, e.dos.1);
        w32(&mut cd, crc);
        w32(&mut cd, c_csize);
        w32(&mut cd, c_size);
        w16(&mut cd, name.len() as u16);
        w16(&mut cd, cd_extra.len() as u16);
        w16(&mut cd, 0);
        w16(&mut cd, 0);
        w16(&mut cd, 0);
        w32(&mut cd, e.external.unwrap_or(e.mode.map_or(0, |m| m << 16)));
        w32(&mut cd, e.cd_offset.unwrap_or(offset));
        cd.extend(&name);
        cd.extend(&cd_extra);
    }
    let cd_off = out.len() as u64;
    out.extend(&cd);
    let count = entries.len() as u64;
    if end.zip64 {
        let rec_off = out.len() as u64;
        w32(&mut out, 0x0606_4b50);
        w64(&mut out, 44);
        w16(&mut out, 45);
        w16(&mut out, 45);
        w32(&mut out, u32::from(end.disk));
        w32(&mut out, u32::from(end.disk));
        w64(&mut out, count);
        w64(&mut out, count);
        w64(&mut out, cd.len() as u64);
        w64(&mut out, cd_off);
        w32(&mut out, 0x0706_4b50);
        w32(&mut out, 0);
        w64(&mut out, rec_off);
        w32(&mut out, 1);
    }
    w32(&mut out, 0x0605_4b50);
    w16(&mut out, end.disk);
    w16(&mut out, end.disk);
    if end.zip64 {
        w16(&mut out, u16::MAX);
        w16(&mut out, u16::MAX);
        w32(&mut out, u32::MAX);
        w32(&mut out, u32::MAX);
    } else {
        w16(&mut out, count as u16);
        w16(&mut out, count as u16);
        w32(&mut out, cd.len() as u32);
        w32(&mut out, cd_off as u32);
    }
    w16(&mut out, end.comment.len() as u16);
    out.extend(&end.comment);
    out.extend(&end.after);
    out
}

/// A zip as TorrentZip (and so No-Intro's and Redump's sets) writes one: every entry deflated
/// with flag 0x2, made by MS-DOS 0.0, the fixed date 1996-12-24 23:32, no extra fields, names in
/// lower-case order, and the comment `TORRENTZIPPED-` with the central directory's CRC-32 in
/// upper-case hex (RUY-1868: the owner's Legacy of Goku II zip is this shape).
pub fn torrentzip(files: &[(&str, &[u8])]) -> Vec<u8> {
    let mut files = files.to_vec();
    files.sort_by_key(|(n, _)| n.to_lowercase());
    let entries: Vec<Z> = files
        .iter()
        .map(|(n, d)| Z {
            flags: Some(0x2),
            made_by: Some(0),
            dos: (0xBC00, 0x2198),
            ..Z::file(n, *d)
        })
        .collect();
    // The comment names the directory's CRC: write once to find the directory, then with it.
    let plain = zip_with(&entries, &End::default());
    let count = u16::from_le_bytes([plain[plain.len() - 12], plain[plain.len() - 11]]);
    assert_eq!(count as usize, entries.len());
    let size = u32::from_le_bytes(
        plain[plain.len() - 10..plain.len() - 6]
            .try_into()
            .expect("4"),
    );
    let at = u32::from_le_bytes(
        plain[plain.len() - 6..plain.len() - 2]
            .try_into()
            .expect("4"),
    );
    let cd = &plain[at as usize..(at + size) as usize];
    let comment = format!("TORRENTZIPPED-{:08X}", crc32fast::hash(cd));
    zip_with(
        &entries,
        &End {
            comment: comment.into_bytes(),
            ..End::default()
        },
    )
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
