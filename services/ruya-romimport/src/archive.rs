//! Archives on the drive (ADR-048 point 4, A11 point 5, A16 points 2 and 6): a `zip` through
//! `ruya-play-format`'s `ZipSource` (the tree's one hardened zip reader) under [`rom_zip`], a `7z`
//! through `sevenz-rust2`, single-threaded. Depth 1: an archive inside an archive is
//! [`Problem::NestedArchive`] and is not unpacked.
//!
//! The header is read first (a zip's end record and central directory, a 7z's header through
//! [`crate::header7z`]), and every entry it lists is planned before any data is read: its path
//! passes [`names::archive_parts`] and is never a path here, a link, a device, a nested archive or
//! a declared size over `MAX_MEMBER_BYTES` is refused alone, and each plain file is read or not
//! ([`crate::import::reads_member`]): a scan reads the set descriptors only, into memory; an import
//! stages every file of a folder that holds a descriptor (a set may name it) and, elsewhere, the
//! files of its wanted groups only. An archive with nothing to read is not unpacked at all: no zip
//! member is opened, no 7z block decoded. The files read are grouped by their folder in the
//! archive, and each folder's sets are recognised as on the drive ([`Job::settle`]).
//!
//! Every limit counts what is really unpacked (written, or read past in a solid stream, the
//! [`Limits`] of the job): `MAX_MEMBER_BYTES` per member, `MAX_ARCHIVE_BYTES` per archive, and
//! `MAX_RATIO` bytes unpacked per byte read from the archive file ([`Counting`] counts the reads),
//! for a zip per member, for a 7z per block (a solid block's members share one stream).
//! `MAX_ARCHIVE_ENTRIES` is checked before anything is unpacked (a zip's end record, a 7z's
//! header), and a 7z's coders and dictionaries before its stream is decoded ([`crate::header7z`],
//! which reads the header once, before `sevenz-rust2` reads those bytes). A scan also refuses an
//! archive whose header declares more than `MAX_ARCHIVE_BYTES` in all (the import counts what it
//! writes instead); damage and the ratio are found only on the bytes read.
//!
//! A zip is read under [`rom_zip`]: the `.play.zip` reader's every structural rule, plus what the
//! zip tools of ROM collections write (an archive comment, CP437 names, deflated folder entries;
//! RUY-1868). Each refusal's journal line carries what the reader refused (its code and message),
//! which `bad-archive` alone does not tell.
//!
//! An archive is refused as a whole (everything staged from it removed, one problem) when it is
//! damaged, encrypted, too big, has too many entries, a dictionary over the cap or a member that
//! expands past the ratio; an entry is refused alone (the rest imported) for its path, a link or
//! a device, a nested archive, its declared size, or (in a zip) damaged data. A parser that panics
//! refuses its archive. If a parser ever outgrew the unit's `MemoryMax=512M` the kernel would end
//! the helper; the `archive` message sent before each open then names the archive (the wire's
//! rule for `bad-archive`).

use std::cell::Cell;
use std::collections::{BTreeMap, HashSet};
use std::io::{self, Read, Seek, SeekFrom};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::rc::Rc;

use ruya_play_format::{EntryKind as ZipKind, Source, ZipRules, ZipSource};
use ruya_systems::Group;
use sevenz_rust2::{Archive, ArchiveEntry, BlockDecoder, Password};

use crate::import::{fatal, member_fits, reads_member, Drive, Found, Job, Place, Stop};
use crate::limits::{Limits, MAX_DICTIONARY, MAX_ZIP_COMMENT};
use crate::names::{self, archive_kind, ArchiveKind, Names};
use crate::problem::Problem;
use crate::sets::{set_kind, ItemKind};
use crate::stage::{drain, CopyError, Halt};
use crate::wire::{Message, Request};

/// The zip rules of a ROM archive (ADR-048 A11 point 5, RUY-1868): the job's entry cap; no ratio
/// check on the declared sizes (the ratio is counted on what is written); and what the zip tools
/// of ROM collections write, which a `.play.zip` never needs: an archive comment of at most
/// [`MAX_ZIP_COMMENT`] bytes (TorrentZip's), names that are not UTF-8 read as CP437, and folder
/// entries stored deflated. A ROM zip's entries keep their names (no `.play` folder unwrapping).
pub fn rom_zip(limits: &Limits) -> ZipRules {
    ZipRules {
        max_entries: limits.archive_entries,
        declared_ratio: false,
        comment_max: MAX_ZIP_COMMENT,
        legacy_names: true,
        deflated_dirs: true,
        unwrap_folder: false,
    }
}

/// A reader that counts the bytes read through it.
pub struct Counting<R> {
    inner: R,
    read: Rc<Cell<u64>>,
}

impl<R> Counting<R> {
    pub fn new(inner: R) -> (Counting<R>, Rc<Cell<u64>>) {
        let read = Rc::new(Cell::new(0));
        (
            Counting {
                inner,
                read: Rc::clone(&read),
            },
            read,
        )
    }
}

impl<R: Read> Read for Counting<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let n = self.inner.read(buf)?;
        self.read.set(self.read.get().saturating_add(n as u64));
        Ok(n)
    }
}

impl<R: Seek> Seek for Counting<R> {
    fn seek(&mut self, pos: SeekFrom) -> io::Result<u64> {
        self.inner.seek(pos)
    }
}

/// Why the work on an archive stopped.
enum Refused {
    /// The whole archive (with the entry it is about, when there is one, and what the reader
    /// refused for the journal, [`Job::problem_because`]).
    Archive(Problem, String, String),
    /// The job.
    Job(Stop),
}

impl From<Stop> for Refused {
    fn from(s: Stop) -> Refused {
        Refused::Job(s)
    }
}

/// What an archive entry is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    File,
    Dir,
    /// A link, a device, a FIFO: never made.
    Special,
}

/// One entry as the header lists it.
struct Header {
    name: String,
    kind: Kind,
    declared: u64,
}

/// What is done with one entry.
enum Plan {
    /// Refused (its problem told), hidden, or a folder: nothing of it is read.
    Skip,
    /// A plain file in `folder` of the archive. `at` is its place in that folder's [`Found`]s
    /// when a scan listed it; `read`: its bytes are read.
    File {
        folder: String,
        name: String,
        at: Option<usize>,
        read: bool,
        /// Its size by the header.
        declared: u64,
    },
}

impl Plan {
    fn reads(&self) -> bool {
        matches!(self, Plan::File { read: true, .. })
    }

    /// The bytes it reads, by the header.
    fn to_read(&self) -> u64 {
        match self {
            Plan::File {
                read: true,
                declared,
                ..
            } => *declared,
            _ => 0,
        }
    }
}

/// One archive's state: what was read, the counts its limits run on.
struct Unpacker<'p> {
    path: &'p str,
    limits: Limits,
    read: Rc<Cell<u64>>,
    /// The files by their folder in the archive (a scan: every plain file; an import: those
    /// staged).
    found: BTreeMap<String, Vec<Found>>,
    unpacked: u64,
    /// The current segment (a zip member, a 7z block): bytes read before it, unpacked in it.
    segment_read: u64,
    segment_unpacked: u64,
    /// An import's members left unread because they are not games by name (a scan's and every read
    /// one are counted where their folder is recognised). Counted on the job only when the archive
    /// is not refused, as those are.
    not_games: u32,
    /// The declared bytes of the files planned to be read, and of those that were refused alone:
    /// what the job's [`crate::import::Meter`] has behind it when the archive is refused, or is not.
    to_read: u64,
    refused: u64,
}

impl Unpacker<'_> {
    fn begin_segment(&mut self) {
        self.segment_read = self.read.get();
        self.segment_unpacked = 0;
    }

    /// The limits, before `next` more bytes of a member that has `written` so far; `staged` when
    /// they are written (the member cap is for what is staged, the archive's total and the ratio
    /// for everything unpacked, read-past bytes too).
    fn budget(&mut self, written: u64, next: u64, staged: bool) -> Result<(), Halt> {
        if staged {
            member_fits(&self.limits, written, next)?;
        }
        self.unpacked = self.unpacked.saturating_add(next);
        self.segment_unpacked = self.segment_unpacked.saturating_add(next);
        if self.unpacked > self.limits.archive_bytes {
            return Err(Halt::Problem(Problem::ArchiveTooLarge));
        }
        let read = self.read.get().saturating_sub(self.segment_read);
        if self.segment_unpacked > self.limits.ratio.saturating_mul(read) {
            return Err(Halt::Problem(Problem::RatioBomb));
        }
        Ok(())
    }

    /// Every entry the header lists planned, its refusal told: see the module docs.
    fn plan(&mut self, job: &mut Job, headers: &[Header]) -> Result<Vec<Plan>, Refused> {
        let scanning = matches!(job.request, Request::Scan { .. });
        let mut plans = Vec::with_capacity(headers.len());
        for h in headers {
            let refusal = match names::archive_parts(&h.name) {
                Err(p) => Some(p),
                Ok((_, Names::Hidden, _)) => None,
                Ok((_, _, true)) if h.kind == Kind::File => Some(Problem::BadArchive),
                Ok((parts, Names::Plain, folder)) => {
                    let last = parts[parts.len() - 1];
                    if folder || h.kind == Kind::Dir {
                        None
                    } else if h.kind == Kind::Special {
                        Some(Problem::LinkOrDevice)
                    } else if archive_kind(last).is_some() {
                        Some(Problem::NestedArchive)
                    } else if h.declared > self.limits.member_bytes {
                        Some(Problem::MemberTooLarge)
                    } else {
                        plans.push(Plan::File {
                            folder: parts[..parts.len() - 1].join("/"),
                            name: last.to_owned(),
                            at: None,
                            read: false,
                            declared: h.declared,
                        });
                        continue;
                    }
                }
            };
            if let Some(p) = refusal {
                job.problem(p, self.path, &h.name)?;
            }
            plans.push(Plan::Skip);
        }
        if scanning {
            // What the import would unpack, as the header declares it.
            let declared = plans
                .iter()
                .zip(headers)
                .filter(|(p, _)| matches!(p, Plan::File { .. }))
                .fold(0u64, |sum, (_, h)| sum.saturating_add(h.declared));
            if declared > self.limits.archive_bytes {
                return Err(Refused::Archive(
                    Problem::ArchiveTooLarge,
                    String::new(),
                    String::new(),
                ));
            }
        }
        let descriptor_folders: HashSet<String> = plans
            .iter()
            .filter_map(|p| match p {
                Plan::File { folder, name, .. } if set_kind(name).is_some() => Some(folder.clone()),
                _ => None,
            })
            .collect();
        for (plan, h) in plans.iter_mut().zip(headers) {
            if let Plan::File {
                folder,
                name,
                at,
                read,
                ..
            } = plan
            {
                *read = reads_member(
                    job.request,
                    job.systems,
                    name,
                    descriptor_folders.contains(folder.as_str()),
                );
                if scanning {
                    let list = self.found.entry(folder.clone()).or_default();
                    *at = Some(list.len());
                    list.push(Found::new(name, ItemKind::File, h.declared));
                } else if !*read && job.systems.group(name, name) == Group::NotAGame {
                    self.not_games += 1;
                }
            }
        }
        self.to_read = plans
            .iter()
            .fold(0, |sum, p| sum.saturating_add(p.to_read()));
        Ok(plans)
    }

    /// A planned file is refused alone: `why` for the journal ([`Job::problem_because`]).
    fn refuse_alone(
        &mut self,
        job: &mut Job,
        plan: &Plan,
        inner: &str,
        why: &str,
    ) -> Result<(), Refused> {
        self.refused = self.refused.saturating_add(plan.to_read());
        Ok(job.problem_because(Problem::BadArchive, self.path, inner, why)?)
    }

    /// The bytes of a planned entry: a scan keeps a descriptor's in memory, an import stages the
    /// file. `stream` when it stands in a stream with the entries after it (a 7z block): what is
    /// not read is then read past, and a damaged read refuses the archive.
    fn take(
        &mut self,
        job: &mut Job,
        plan: &Plan,
        reader: &mut dyn Read,
        stream: bool,
    ) -> Result<(), Refused> {
        let Plan::File {
            folder, name, at, ..
        } = plan
        else {
            return Ok(());
        };
        let inner = ruya_fs::walk::join(folder, name);
        let outcome = match at {
            Some(at) => self.keep_text(job, folder, *at, reader, stream),
            None => {
                let keep = set_kind(name).is_some();
                let staged =
                    job.stage_from(reader, name, keep, &mut |w, n| self.budget(w, n, true));
                staged.map(|(staged, text)| {
                    let mut f = Found::new(name, ItemKind::File, staged.size);
                    f.text = text;
                    f.staged = Some(staged);
                    self.found.entry(folder.clone()).or_default().push(f);
                })
            }
        };
        match outcome {
            Ok(()) => Ok(()),
            // A zip member's data is its own: the rest of the archive is unharmed.
            Err(CopyError::Read(e)) if !stream => {
                self.refuse_alone(job, plan, &inner, &read_fault(&e))
            }
            Err(e) => Err(self.copy_error(e, &inner)),
        }
    }

    /// A scan's descriptor: its bytes kept in memory for the `at`-th file of `folder` (the rest of
    /// a stream read past).
    fn keep_text(
        &mut self,
        job: &mut Job,
        folder: &str,
        at: usize,
        reader: &mut dyn Read,
        stream: bool,
    ) -> Result<(), CopyError> {
        let text = job.read_text(reader, &mut |w, n| self.budget(w, n, false))?;
        // Kept before the rest is read past, so a refusal of the archive gives it back too.
        if let Some(f) = self.found.get_mut(folder).and_then(|l| l.get_mut(at)) {
            f.text = Some(text);
        }
        if stream {
            drain(reader, &mut |w, n| self.budget(w, n, false))?;
        }
        Ok(())
    }

    /// An entry of a stream that is not read: read past, within the limits (its bytes are none of
    /// the job's; the progress is told all the same, so the client hears that the job goes on).
    fn pass(&mut self, job: &mut Job, reader: &mut dyn Read, name: &str) -> Result<(), Refused> {
        drain(reader, &mut |w, n| {
            self.budget(w, n, false)?;
            job.tick()
        })
        .map(|_| ())
        .map_err(|e| self.copy_error(e, name))
    }

    fn copy_error(&self, e: CopyError, inner: &str) -> Refused {
        match e {
            CopyError::Halt(Halt::Problem(p)) => {
                Refused::Archive(p, inner.to_owned(), String::new())
            }
            CopyError::Read(e) => {
                Refused::Archive(Problem::BadArchive, inner.to_owned(), read_fault(&e))
            }
            e => Refused::Job(fatal(e)),
        }
    }
}

/// The archive at `path` on the drive: its header, then what the request needs of its data, and
/// its folders' entries settled.
pub(crate) fn open<D: Drive>(
    job: &mut Job,
    drive: &D,
    path: &str,
    kind: ArchiveKind,
) -> Result<(), Stop> {
    job.send(&Message::Archive {
        path: names::shown(path),
    })?;
    let Ok(file) = drive.open(path) else {
        return job.problem(Problem::Unreadable, path, "");
    };
    let (mut reader, read) = Counting::new(file);
    let mut u = Unpacker {
        path,
        limits: job.limits,
        read,
        found: BTreeMap::new(),
        unpacked: 0,
        segment_read: 0,
        segment_unpacked: 0,
        not_games: 0,
        to_read: 0,
        refused: 0,
    };
    // A parser's panic (a malformed archive it did not expect) refuses the archive, not the job.
    let outcome = catch_unwind(AssertUnwindSafe(|| match kind {
        ArchiveKind::Zip => zip(job, &mut u, &mut reader),
        ArchiveKind::SevenZ => seven_z(job, &mut u, &mut reader),
    }))
    .unwrap_or(Err(Refused::Archive(
        Problem::BadArchive,
        String::new(),
        "the parser panicked".to_owned(),
    )));
    let found = std::mem::take(&mut u.found);
    match outcome {
        Ok(()) => {
            job.not_games += u.not_games;
            // The files that were read are counted as their entries settle.
            job.meter.settle(u.refused);
            for (folder, found) in found {
                job.settle(
                    &Place {
                        archive: Some(path),
                        folder: &folder,
                    },
                    found,
                    None::<&D>,
                )?;
            }
            Ok(())
        }
        Err(refused) => {
            job.meter.settle(u.to_read);
            for found in found.values() {
                job.release(found);
                for s in found.iter().filter_map(|f| f.staged.as_ref()) {
                    job.unstage(s.id);
                }
            }
            match refused {
                Refused::Archive(p, inner, why) => job.problem_because(p, path, &inner, &why),
                Refused::Job(stop) => Err(stop),
            }
        }
    }
}

/// A `ZipSource` refusal: the entry cap, a feature the helper does not read, else damage; and
/// the reader's own problems for the journal (the first, and how many more).
fn zip_problem(problems: &[ruya_play_format::Problem]) -> Refused {
    let has = |code: &str| problems.iter().any(|p| p.code == code);
    let problem = if has("zip.too_many_entries") {
        Problem::TooManyEntries
    } else if has("zip.encrypted") || has("zip.method") || has("zip.multi_disk") {
        Problem::UnsupportedArchive
    } else {
        Problem::BadArchive
    };
    let mut why = problems.first().map(|p| p.to_string()).unwrap_or_default();
    if problems.len() > 1 {
        why.push_str(&format!(" (and {} more)", problems.len() - 1));
    }
    Refused::Archive(problem, String::new(), why)
}

/// What the zip reader found wrong with a member's data (its code and message), for the journal.
fn read_fault(e: &io::Error) -> String {
    ruya_play_format::ReadFault::from_io(e)
        .map_or_else(|| format!("{:?}", e.kind()), |p| p.to_string())
}

fn zip<R: Read + Seek>(job: &mut Job, u: &mut Unpacker, reader: R) -> Result<(), Refused> {
    let zip = ZipSource::with_rules(reader, rom_zip(&u.limits)).map_err(|p| zip_problem(&p))?;
    let entries = zip.entries().map_err(|p| zip_problem(&p))?;
    let headers: Vec<Header> = entries
        .iter()
        .map(|e| Header {
            name: e.path.clone(),
            kind: match e.kind {
                ZipKind::File => Kind::File,
                ZipKind::Dir => Kind::Dir,
                ZipKind::Symlink | ZipKind::HardLink | ZipKind::Device | ZipKind::Other => {
                    Kind::Special
                }
            },
            declared: e.size,
        })
        .collect();
    let plans = u.plan(job, &headers)?;
    for (h, plan) in headers.iter().zip(&plans) {
        if !plan.reads() {
            continue;
        }
        u.begin_segment();
        match zip.open(&h.name) {
            Ok(mut r) => u.take(job, plan, &mut r, false)?,
            Err(_) => u.refuse_alone(job, plan, &h.name, "")?,
        }
    }
    Ok(())
}

/// What a 7z entry is: its Unix type when the attributes carry one (`0x8000`, the type in the
/// high 16 bits), a Windows reparse point (`0x400`) a link.
fn kind_7z(e: &ArchiveEntry) -> Kind {
    if e.is_directory {
        return Kind::Dir;
    }
    if e.is_anti_item {
        return Kind::Special;
    }
    if e.has_windows_attributes {
        let a = e.windows_attributes;
        if a & 0x400 != 0 {
            return Kind::Special;
        }
        if a & 0x8000 != 0 {
            match (a >> 16) & 0o170000 {
                0 | 0o100000 => {}
                0o040000 => return Kind::Dir,
                _ => return Kind::Special,
            }
        }
    }
    Kind::File
}

/// The memory limit, in KiB, `sevenz-rust2` checks each decoder against (sevenz-rust2 0.27
/// decoder.rs:124-158): the larger of an LZMA decoder with the largest probability model (lc 8,
/// lp 4) and an LZMA2 decoder, each of a [`MAX_DICTIONARY`] dictionary, by lzma-rust2's own
/// formulas (lzma_reader.rs:29, lzma2_reader.rs:53). [`crate::header7z`] refuses a larger
/// dictionary first, to the byte, as [`Problem::DictionaryTooLarge`]; this is the library's
/// refusal behind it, to the KiB. The same value caps the library's header buffer
/// (reader.rs:650), far above the [`crate::limits::MAX_7Z_HEADER`] the header check allows.
pub fn memory_limit_7z_kib() -> usize {
    const DICTIONARY: u32 = MAX_DICTIONARY as u32;
    const _: () = assert!(MAX_DICTIONARY == DICTIONARY as u64);
    // Both inputs are valid (lc <= 8, lp <= 4, the dictionary under 4 GiB), so the call cannot
    // fail; were it to, `unwrap_or(0)` makes the LZMA figure 0 and the limit is the LZMA2 one.
    let lzma = lzma_rust2::lzma_get_memory_usage(DICTIONARY, 8, 4).unwrap_or(0);
    lzma.max(lzma_rust2::lzma2_get_memory_usage(DICTIONARY)) as usize
}

/// `sevenz-rust2`'s read of a 7z's header, its encoded header decoded under
/// [`memory_limit_7z_kib`]; any refusal is [`Problem::BadArchive`].
pub fn read_7z<R: Read + Seek>(reader: &mut R) -> Result<Archive, Problem> {
    Archive::read_with_memory_limit(reader, &Password::empty(), memory_limit_7z_kib())
        .map_err(|_| Problem::BadArchive)
}

/// Decodes block `b` of `archive`, single-threaded, each coder under [`memory_limit_7z_kib`],
/// and hands every entry of it to `each` (`Ok(false)` skips the rest of the block); a refusal or
/// damaged data is [`Problem::BadArchive`].
pub fn decode_7z_block<R, F>(
    archive: &Archive,
    b: usize,
    reader: &mut R,
    mut each: F,
) -> Result<(), Problem>
where
    R: Read + Seek,
    F: FnMut(&ArchiveEntry, &mut dyn Read) -> Result<bool, sevenz_rust2::Error>,
{
    let password = Password::empty();
    BlockDecoder::new_with_memory_limit(1, memory_limit_7z_kib(), b, archive, &password, reader)
        .for_each_entries(&mut each)
        .map(|_| ())
        .map_err(|_| Problem::BadArchive)
}

fn seven_z<R: Read + Seek>(job: &mut Job, u: &mut Unpacker, reader: &mut R) -> Result<(), Refused> {
    let refuse = |p| Refused::Archive(p, String::new(), String::new());
    // The header is read from the device once; the library reads the checked bytes.
    let mut reader = crate::header7z::check(reader, u.limits.archive_entries).map_err(refuse)?;
    let archive = read_7z(&mut reader).map_err(refuse)?;
    // The header check counted the files already; the library's own count is checked again.
    if archive.files.len() > u.limits.archive_entries {
        return Err(refuse(Problem::TooManyEntries));
    }
    let headers: Vec<Header> = archive
        .files
        .iter()
        .map(|e| Header {
            name: e.name.clone(),
            kind: kind_7z(e),
            declared: e.size,
        })
        .collect();
    let plans = u.plan(job, &headers)?;
    let map = &archive.stream_map;
    for b in 0..archive.blocks.len() {
        // The block's entries, in the order the decoder hands them over (sevenz-rust2 0.27
        // reader.rs, BlockDecoder::for_each_entries_with_decision: the files the stream map gives
        // the block, a run from its first, each once).
        let Some(&first) = map.block_first_file_index.get(b) else {
            return Err(refuse(Problem::BadArchive));
        };
        let in_block =
            (first..map.file_block_index.len()).take_while(|&i| map.file_block_index[i] == Some(b));
        // A block with nothing to read is never decoded; one is decoded up to its last entry read.
        let Some(last) = in_block
            .filter(|&i| plans.get(i).is_some_and(Plan::reads))
            .last()
        else {
            continue;
        };
        u.begin_segment();
        let mut next = first;
        let mut stopped = None;
        // `Ok(false)` makes the library skip the rest of the block (since 0.25) without decoding
        // it: after the last entry read, or when the archive is refused on `stopped`, so nothing
        // of it is read again.
        let decoded = decode_7z_block(&archive, b, &mut reader, |entry, r| {
            let i = next;
            next += 1;
            let step = match (plans.get(i), headers.get(i)) {
                (Some(plan), Some(h)) if h.name == entry.name => {
                    if plan.reads() {
                        u.take(job, plan, r, true)
                    } else {
                        u.pass(job, r, &entry.name)
                    }
                }
                // Not the entry the header listed there: the archive is not what it says.
                _ => Err(Refused::Archive(
                    Problem::BadArchive,
                    String::new(),
                    "the stream is not what the header lists".to_owned(),
                )),
            };
            match step {
                Ok(()) => Ok(i < last),
                Err(e) => {
                    stopped = Some(e);
                    Ok(false)
                }
            }
        });
        if let Some(e) = stopped {
            return Err(e);
        }
        decoded.map_err(refuse)?;
    }
    // Entries without data (empty files, folders) are in no block.
    for (i, plan) in plans.iter().enumerate() {
        if plan.reads() && map.file_block_index.get(i).copied().flatten().is_none() {
            u.begin_segment();
            u.take(job, plan, &mut io::empty(), false)?;
        }
    }
    Ok(())
}
