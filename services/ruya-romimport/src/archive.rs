//! Archives on the drive (ADR-048 point 4, A11 point 5): a `zip` through `ruya-play-format`'s
//! `ZipSource` (the tree's one hardened zip reader) under [`rom_zip`], a `7z` through
//! `sevenz-rust2`, single-threaded. Depth 1: an archive inside an archive is
//! [`Problem::NestedArchive`] and is not unpacked.
//!
//! Every entry's path passes [`names::archive_parts`] and is never a path here: its files are
//! staged under numbers like the drive's, grouped by their folder in the archive, and each
//! folder's sets are recognised as on the drive. Every limit counts what is really unpacked
//! (written, or read past in a solid stream, the [`Limits`] of the job): `MAX_MEMBER_BYTES` per
//! member, `MAX_ARCHIVE_BYTES` per archive, and `MAX_RATIO` bytes unpacked per byte read from the
//! archive file ([`Counting`] counts the reads), for a zip per member, for a 7z per block (a
//! solid block's members share one stream). `MAX_ARCHIVE_ENTRIES` is checked before anything
//! is unpacked (a zip's end record, a 7z's header), and a 7z's coders and dictionaries before its
//! stream is decoded ([`crate::header7z`], which reads the header once, before `sevenz-rust2`
//! reads those bytes).
//!
//! An archive is refused as a whole (everything staged from it removed, one problem) when it is
//! damaged, encrypted, too big, has too many entries, a dictionary over the cap or a member that
//! expands past the ratio; an entry is refused alone (the rest imported) for its path, a link or
//! a device, a nested archive, its declared size, or (in a zip) damaged data. A parser that panics
//! refuses its archive. If a parser ever outgrew the unit's `MemoryMax=512M` the kernel would end
//! the helper; the `archive` message sent before each open then names the archive (the wire's
//! rule for `bad-archive`).

use std::cell::Cell;
use std::collections::BTreeMap;
use std::io::{self, Read, Seek, SeekFrom};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::rc::Rc;

use ruya_play_format::{EntryKind as ZipKind, Source, ZipRules, ZipSource};
use sevenz_rust2::{Archive, ArchiveEntry, BlockDecoder, Password};

use crate::import::{fatal, member_fits, Drive, Found, Job, Place, Stop};
use crate::limits::{Limits, MAX_DICTIONARY};
use crate::names::{self, archive_kind, ArchiveKind, Names};
use crate::problem::Problem;
use crate::sets::{set_kind, ItemKind};
use crate::stage::{drain, CopyError, Halt};
use crate::wire::Message;

/// The zip rules of a ROM archive: the job's entry cap, and no ratio check on the declared sizes
/// (the ratio is counted on what is written).
pub fn rom_zip(limits: &Limits) -> ZipRules {
    ZipRules {
        max_entries: limits.archive_entries,
        declared_ratio: false,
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
    /// The whole archive (with the entry it is about, when there is one).
    Archive(Problem, String),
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

/// One archive's state: what was staged, the counts its limits run on.
struct Unpacker<'p> {
    path: &'p str,
    limits: Limits,
    read: Rc<Cell<u64>>,
    /// Staged files by their folder in the archive.
    found: BTreeMap<String, Vec<Found>>,
    unpacked: u64,
    /// The current segment (a zip member, a 7z block): bytes read before it, unpacked in it.
    segment_read: u64,
    segment_unpacked: u64,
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

    /// One entry. `reader` is its data; `stream` when it stands in a stream with the entries after
    /// it (a 7z block): what is not staged is then read past, and a damaged read refuses the
    /// archive.
    fn entry(
        &mut self,
        job: &mut Job,
        name: &str,
        kind: Kind,
        declared: u64,
        reader: &mut dyn Read,
        stream: bool,
    ) -> Result<(), Refused> {
        let refusal = match names::archive_parts(name) {
            Err(p) => Some(p),
            Ok((_, Names::Hidden, _)) => None,
            Ok((_, _, true)) if kind == Kind::File => Some(Problem::BadArchive),
            Ok((parts, Names::Plain, folder)) => {
                let last = parts[parts.len() - 1];
                if folder || kind == Kind::Dir {
                    None
                } else if kind == Kind::Special {
                    Some(Problem::LinkOrDevice)
                } else if archive_kind(last).is_some() {
                    Some(Problem::NestedArchive)
                } else if declared > self.limits.member_bytes {
                    Some(Problem::MemberTooLarge)
                } else {
                    let folder = parts[..parts.len() - 1].join("/");
                    return self.stage(job, &folder, last, reader, stream);
                }
            }
        };
        if let Some(p) = refusal {
            job.problem(p, self.path, name)?;
        }
        if stream {
            drain(reader, &mut |w, n| self.budget(w, n, false))
                .map_err(|e| self.copy_error(e, name))?;
        }
        Ok(())
    }

    fn stage(
        &mut self,
        job: &mut Job,
        folder: &str,
        name: &str,
        reader: &mut dyn Read,
        stream: bool,
    ) -> Result<(), Refused> {
        let inner = ruya_fs::walk::join(folder, name);
        let keep = set_kind(name).is_some();
        match job.stage_from(reader, keep, &mut |w, n| self.budget(w, n, true)) {
            Ok(staged) => {
                job.progress()?;
                self.found
                    .entry(folder.to_owned())
                    .or_default()
                    .push(Found {
                        name: name.to_owned(),
                        kind: ItemKind::File,
                        staged: Some(staged),
                    });
                Ok(())
            }
            // A zip member's data is its own: the rest of the archive is unharmed.
            Err(CopyError::Read(_)) if !stream => {
                job.problem(Problem::BadArchive, self.path, &inner)?;
                Ok(())
            }
            Err(e) => Err(self.copy_error(e, &inner)),
        }
    }

    fn copy_error(&self, e: CopyError, inner: &str) -> Refused {
        match e {
            CopyError::Halt(Halt::Problem(p)) => Refused::Archive(p, inner.to_owned()),
            CopyError::Read(_) => Refused::Archive(Problem::BadArchive, inner.to_owned()),
            e => Refused::Job(fatal(e)),
        }
    }
}

/// Unpack the archive at `path` on the drive and collect its folders' entries.
pub(crate) fn unpack<D: Drive>(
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
    };
    // A parser's panic (a malformed archive it did not expect) refuses the archive, not the job.
    let outcome = catch_unwind(AssertUnwindSafe(|| match kind {
        ArchiveKind::Zip => zip(job, &mut u, &mut reader),
        ArchiveKind::SevenZ => seven_z(job, &mut u, &mut reader),
    }))
    .unwrap_or(Err(Refused::Archive(Problem::BadArchive, String::new())));
    let found = std::mem::take(&mut u.found);
    match outcome {
        Ok(()) => {
            for (folder, found) in found {
                job.collect(
                    &Place {
                        archive: Some(path),
                        folder: &folder,
                    },
                    found,
                )?;
            }
            Ok(())
        }
        Err(refused) => {
            for found in found.values() {
                job.release(found);
                for s in found.iter().filter_map(|f| f.staged.as_ref()) {
                    job.unstage(s.id);
                }
            }
            match refused {
                Refused::Archive(p, inner) => job.problem(p, path, &inner),
                Refused::Job(stop) => Err(stop),
            }
        }
    }
}

/// What a `ZipSource` refusal is: the entry cap, a feature the helper does not read, else damage.
fn zip_problem(problems: &[ruya_play_format::Problem]) -> Problem {
    let has = |code: &str| problems.iter().any(|p| p.code == code);
    if has("zip.too_many_entries") {
        Problem::TooManyEntries
    } else if has("zip.encrypted") || has("zip.method") || has("zip.multi_disk") {
        Problem::UnsupportedArchive
    } else {
        Problem::BadArchive
    }
}

fn zip<R: Read + Seek>(job: &mut Job, u: &mut Unpacker, reader: R) -> Result<(), Refused> {
    let zip = ZipSource::with_rules(reader, rom_zip(&u.limits))
        .map_err(|p| Refused::Archive(zip_problem(&p), String::new()))?;
    let entries = zip
        .entries()
        .map_err(|p| Refused::Archive(zip_problem(&p), String::new()))?;
    for e in entries {
        let kind = match e.kind {
            ZipKind::File => Kind::File,
            ZipKind::Dir => Kind::Dir,
            ZipKind::Symlink | ZipKind::HardLink | ZipKind::Device | ZipKind::Other => {
                Kind::Special
            }
        };
        u.begin_segment();
        if kind != Kind::File {
            u.entry(job, &e.path, kind, e.size, &mut io::empty(), false)?;
            continue;
        }
        match zip.open(&e.path) {
            Ok(mut r) => u.entry(job, &e.path, kind, e.size, &mut r, false)?,
            Err(_) => job.problem(Problem::BadArchive, u.path, &e.path)?,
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
    let refuse = |p| Refused::Archive(p, String::new());
    // The header is read from the device once; the library reads the checked bytes.
    let mut reader = crate::header7z::check(reader, u.limits.archive_entries).map_err(refuse)?;
    let archive = read_7z(&mut reader).map_err(refuse)?;
    // The header check counted the files already; the library's own count is checked again.
    if archive.files.len() > u.limits.archive_entries {
        return Err(refuse(Problem::TooManyEntries));
    }
    for b in 0..archive.blocks.len() {
        u.begin_segment();
        let mut stopped = None;
        // `Ok(false)` makes the library skip the rest of the block (since 0.25) without decoding
        // it; the archive is then refused whole on `stopped`, so nothing of it is read again.
        let decoded = decode_7z_block(&archive, b, &mut reader, |entry, r| {
            match u.entry(job, &entry.name, kind_7z(entry), entry.size, r, true) {
                Ok(()) => Ok(true),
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
    for (i, entry) in archive.files.iter().enumerate() {
        if archive
            .stream_map
            .file_block_index
            .get(i)
            .copied()
            .flatten()
            .is_none()
        {
            u.begin_segment();
            u.entry(job, &entry.name, kind_7z(entry), 0, &mut io::empty(), false)?;
        }
    }
    Ok(())
}
