//! The `.play.zip` reader (05 §2, §4.3). It reads the central directory only, checks every local
//! header against it, and refuses what a second reader could interpret differently: encryption,
//! links and special files, duplicate names, data before, between or after the entries, an entry
//! that expands too much, and content that does not match its declared size.
//!
//! Every structural region (the end record, the ZIP64 locator and record, the central directory,
//! each local header, each data descriptor) is read from the device once, through [`Pinned`], and
//! checked on those bytes: a device that answers a second read of a region differently is never
//! asked. A member's data is not kept; it is checked on every read against the size and CRC the
//! checked directory declares.
//!
//! The reader is written for this format rather than taken from a general zip crate, so that each
//! rule above is a line here and a test in `tests/hostile.rs`. It is the tree's one zip reader:
//! the ROM import helper (`ruya-romimport`, RUY-1309) opens a player's ROM archives with it under
//! its own [`ZipRules`] (its entry cap, and the expansion counted on the bytes it writes instead
//! of on the declared sizes, and what ROM collections' zip tools write and a package never needs:
//! an archive comment, CP437 names, deflated folder entries; RUY-1868).

use crate::limits::{expansion_exceeds, MAX_ZIP_ENTRIES};
use crate::pinned::Pinned;
use crate::problem::{codes, Problem, Problems};
use crate::source::{Entry, EntryKind, ReadFault, Source};
use flate2::read::DeflateDecoder;
use flate2::Crc;
use std::collections::{HashMap, HashSet};
use std::io::{self, Read, Seek, SeekFrom};
use std::sync::{Mutex, MutexGuard};

const EOCD_SIG: u32 = 0x0605_4b50;
const EOCD64_SIG: u32 = 0x0606_4b50;
const LOCATOR64_SIG: u32 = 0x0706_4b50;
const CD_SIG: u32 = 0x0201_4b50;
const LOCAL_SIG: u32 = 0x0403_4b50;
const EOCD_LEN: u64 = 22;
const LOCATOR64_LEN: u64 = 20;
const EOCD64_FIXED: u64 = 56;
const LOCAL_FIXED: u64 = 30;
/// A central directory bigger than this is refused before it is read (256 MiB).
const MAX_CD_BYTES: u64 = 256 * 1024 * 1024;
/// Sizes a data descriptor after an entry's data can have (with or without its signature, 32 or 64 bit).
const DESCRIPTOR_LENGTHS: [u64; 4] = [12, 16, 20, 24];

#[derive(Debug, Clone)]
struct ZipEntry {
    raw_name: Vec<u8>,
    name: String,
    kind: EntryKind,
    size: u64,
    compressed: u64,
    method: u16,
    crc: u32,
    flags: u16,
    offset: u64,
    data_start: u64,
}

/// A `.play.zip` over any seekable reader.
pub struct ZipSource<R: Read + Seek> {
    reader: Mutex<Pinned<R>>,
    entries: Vec<ZipEntry>,
    by_name: HashMap<String, usize>,
}

fn le16(b: &[u8], at: usize) -> u16 {
    u16::from_le_bytes([b[at], b[at + 1]])
}
fn le32(b: &[u8], at: usize) -> u32 {
    u32::from_le_bytes([b[at], b[at + 1], b[at + 2], b[at + 3]])
}
fn le64(b: &[u8], at: usize) -> u64 {
    let mut a = [0u8; 8];
    a.copy_from_slice(&b[at..at + 8]);
    u64::from_le_bytes(a)
}

fn malformed(what: &str) -> Vec<Problem> {
    vec![Problem::new(
        codes::ZIP_MALFORMED,
        "",
        format!("The zip file is damaged ({what})."),
    )]
}

/// `n` bytes at `pos`, read from the device once ([`Pinned::pin`]: a region read already is an
/// error here, so no structural region is asked of the device twice).
fn read_once<R: Read + Seek>(p: &mut Pinned<R>, pos: u64, n: u64) -> io::Result<Vec<u8>> {
    let pin = p.pin(pos, n)?;
    Ok(p.pinned(pin).to_vec())
}

/// Sizes and offset from a ZIP64 extra field, for the fields whose 32-bit value is saturated.
fn zip64_fields(
    extra: &[u8],
    need_usize: bool,
    need_csize: bool,
    need_off: bool,
) -> Result<[Option<u64>; 3], ()> {
    let mut out = [None, None, None];
    let mut seen64 = false;
    let mut i = 0;
    while i < extra.len() {
        if extra.len() - i < 4 {
            return Err(());
        }
        let id = le16(extra, i);
        let len = le16(extra, i + 2) as usize;
        i += 4;
        if extra.len() - i < len {
            return Err(());
        }
        if id == 1 {
            if seen64 {
                return Err(());
            }
            seen64 = true;
            let mut data = &extra[i..i + len];
            let mut take = |want: bool| -> Result<Option<u64>, ()> {
                if !want {
                    return Ok(None);
                }
                if data.len() < 8 {
                    return Err(());
                }
                let v = le64(data, 0);
                data = &data[8..];
                Ok(Some(v))
            };
            out[0] = take(need_usize)?;
            out[1] = take(need_csize)?;
            out[2] = take(need_off)?;
        }
        i += len;
    }
    Ok(out)
}

fn classify(made_by: u16, external: u32, dir_name: bool) -> Result<EntryKind, ()> {
    let host = (made_by >> 8) as u8;
    if host == 3 {
        let mode = external >> 16;
        return match mode & 0o170000 {
            0 | 0o100000 => {
                if dir_name && mode & 0o170000 != 0 {
                    Err(())
                } else if dir_name {
                    Ok(EntryKind::Dir)
                } else {
                    Ok(EntryKind::File)
                }
            }
            0o040000 => Ok(EntryKind::Dir),
            0o120000 => Ok(EntryKind::Symlink),
            0o060000 | 0o020000 => Ok(EntryKind::Device),
            _ => Ok(EntryKind::Other),
        };
    }
    if host == 10 && external & 0x400 != 0 {
        return Ok(EntryKind::Symlink);
    }
    Ok(if dir_name || external & 0x10 != 0 {
        EntryKind::Dir
    } else {
        EntryKind::File
    })
}

/// What a caller of [`ZipSource::with_rules`] sets; every other rule of the reader holds for all.
/// A `.play.zip` is [`ZipRules::PACKAGE`]; the ROM import helper's rules (`ruya-romimport`
/// `archive::rom_zip`) accept what the zip tools of ROM collections write (RUY-1868).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ZipRules {
    /// The most entries the end record may declare (`zip.too_many_entries`, before the central
    /// directory is read).
    pub max_entries: usize,
    /// Refuse an entry whose declared sizes expand too much (`zip.ratio`,
    /// [`crate::limits::expansion_exceeds`]). A caller that counts the bytes it really unpacks
    /// against what it really read sets it off.
    pub declared_ratio: bool,
    /// The longest archive comment accepted (0: none, `zip.trailing_data`). A comment is accepted
    /// only where nothing else can be read: its end record is the one record whose comment ends
    /// exactly at the end of the file, and the comment holds no end record, ZIP64 record or
    /// locator signature (`zip.malformed`). It is never read.
    pub comment_max: u16,
    /// A name without the UTF-8 flag (0x800) that is not valid UTF-8 is CP437 (the zip format's
    /// own encoding, which MS-DOS and older Windows tools write), each byte one character, the
    /// control bytes kept as they are so the caller's name rule refuses them. Off: such a name is
    /// `path.invalid_utf8`. A flagged name is always UTF-8; the Info-ZIP Unicode path field
    /// (0x7075) is never read; the local header is compared on the raw bytes, duplicates on the
    /// decoded names.
    pub legacy_names: bool,
    /// A folder entry may be stored deflated (Java's and some Windows tools' way): method 8,
    /// size 0 and at most [`MAX_EMPTY_DEFLATE`] packed bytes, which are tiled like any entry's
    /// and never read. Off: a folder with packed bytes is `zip.malformed`.
    pub deflated_dirs: bool,
    /// A zip whose every entry is in one top folder that holds `play.json` is read without that
    /// folder (05 §2, a package zipped from its folder).
    pub unwrap_folder: bool,
}

impl ZipRules {
    /// A `.play.zip` (05 §4.3).
    pub const PACKAGE: ZipRules = ZipRules {
        max_entries: MAX_ZIP_ENTRIES,
        declared_ratio: true,
        comment_max: 0,
        legacy_names: false,
        deflated_dirs: false,
        unwrap_folder: true,
    };
}

/// The most packed bytes of an empty deflate stream a folder entry may have
/// ([`ZipRules::deflated_dirs`]; the shortest is 2).
pub const MAX_EMPTY_DEFLATE: u64 = 16;

/// Characters 0x80-0xFF of code page 437.
const CP437_HIGH: [char; 128] = [
    'Ç', 'ü', 'é', 'â', 'ä', 'à', 'å', 'ç', 'ê', 'ë', 'è', 'ï', 'î', 'ì', 'Ä', 'Å', //
    'É', 'æ', 'Æ', 'ô', 'ö', 'ò', 'û', 'ù', 'ÿ', 'Ö', 'Ü', '¢', '£', '¥', '₧', 'ƒ', //
    'á', 'í', 'ó', 'ú', 'ñ', 'Ñ', 'ª', 'º', '¿', '⌐', '¬', '½', '¼', '¡', '«', '»', //
    '░', '▒', '▓', '│', '┤', '╡', '╢', '╖', '╕', '╣', '║', '╗', '╝', '╜', '╛', '┐', //
    '└', '┴', '┬', '├', '─', '┼', '╞', '╟', '╚', '╔', '╩', '╦', '╠', '═', '╬', '╧', //
    '╨', '╤', '╥', '╙', '╘', '╒', '╓', '╫', '╪', '┘', '┌', '█', '▄', '▌', '▐', '▀', //
    'α', 'ß', 'Γ', 'π', 'Σ', 'σ', 'µ', 'τ', 'Φ', 'Θ', 'Ω', 'δ', '∞', 'φ', 'ε', '∩', //
    '≡', '±', '≥', '≤', '⌠', '⌡', '÷', '≈', '°', '∙', '·', '√', 'ⁿ', '²', '■', '\u{a0}',
];

/// An entry's name: UTF-8, or (with `legacy`, no UTF-8 flag, not valid UTF-8) CP437; `None` when
/// it is neither.
fn decode_name(raw: &[u8], flags: u16, legacy: bool) -> Option<String> {
    match std::str::from_utf8(raw) {
        Ok(name) => Some(name.to_owned()),
        Err(_) if legacy && flags & 0x0800 == 0 => Some(
            raw.iter()
                .map(|&b| match b {
                    0..=0x7F => char::from(b),
                    _ => CP437_HIGH[usize::from(b - 0x80)],
                })
                .collect(),
        ),
        Err(_) => None,
    }
}

/// The end record of a file whose last bytes (`tail`, read already) are not a plain end record,
/// when [`ZipRules::comment_max`] allows a comment: `Ok(None)` when no record's comment ends at
/// the end of the file within the cap. The record is found on one read of the file's last
/// `22 + comment_max` bytes and checked again on the record and comment read once ([`read_once`]).
fn commented_end<R: Read + Seek>(
    reader: &mut Pinned<R>,
    tail: &[u8],
    comment_max: u16,
) -> Result<Option<(u64, Vec<u8>)>, Vec<Problem>> {
    let len = reader.size();
    let near = len.min(EOCD_LEN + u64::from(comment_max));
    let start = len - near;
    // Read through the pins (the tail is one): what is decided here is decided again below.
    let mut buf = vec![0u8; (near - EOCD_LEN) as usize];
    reader
        .seek(SeekFrom::Start(start))
        .and_then(|_| reader.read_exact(&mut buf))
        .map_err(|_| malformed("cannot read the end"))?;
    buf.extend_from_slice(tail);
    let ends = |b: &[u8], at: usize| {
        le32(b, at) == EOCD_SIG && at + EOCD_LEN as usize + le16(b, at + 20) as usize == b.len()
    };
    let mut found = (0..=buf.len() - EOCD_LEN as usize).filter(|&at| ends(&buf, at));
    let Some(at) = found.next() else {
        return Ok(None);
    };
    if found.next().is_some() {
        return Err(malformed("it has two end records"));
    }
    let eocd_pos = start + at as u64;
    let mut record = read_once(reader, eocd_pos, len - EOCD_LEN - eocd_pos)
        .map_err(|_| malformed("cannot read the end"))?;
    record.extend_from_slice(tail);
    if !ends(&record, 0) {
        return Err(malformed("the end record changed while it was read"));
    }
    let records = [EOCD_SIG, EOCD64_SIG, LOCATOR64_SIG].map(u32::to_le_bytes);
    if record[EOCD_LEN as usize..]
        .windows(4)
        .any(|w| records.iter().any(|r| r == w))
    {
        return Err(malformed("its comment holds a zip record"));
    }
    record.truncate(EOCD_LEN as usize);
    Ok(Some((eocd_pos, record)))
}

impl<R: Read + Seek> ZipSource<R> {
    /// Read the central directory of `reader` and check the container. Returns every structural
    /// problem found; `Ok` means the entry list can be trusted.
    pub fn new(reader: R) -> Result<Self, Vec<Problem>> {
        Self::with_rules(reader, ZipRules::PACKAGE)
    }

    /// [`Self::new`] under `rules` instead of a package's.
    pub fn with_rules(reader: R, rules: ZipRules) -> Result<Self, Vec<Problem>> {
        let mut reader = Pinned::new(reader).map_err(|_| malformed("cannot measure it"))?;
        let len = reader.size();
        if len < EOCD_LEN {
            return Err(vec![Problem::new(
                codes::ZIP_NOT_A_ZIP,
                "",
                "This is not a zip file.",
            )]);
        }
        let tail = read_once(&mut reader, len - EOCD_LEN, EOCD_LEN)
            .map_err(|_| malformed("cannot read the end"))?;
        let end = if le32(&tail, 0) == EOCD_SIG && le16(&tail, 20) == 0 {
            Some((len - EOCD_LEN, tail.clone()))
        } else if rules.comment_max > 0 {
            commented_end(&mut reader, &tail, rules.comment_max)?
        } else {
            None
        };
        let Some((eocd_pos, tail)) = end else {
            // Look for a record further back to tell "a comment or junk after the archive" from "not a zip".
            // The window's last bytes are the tail already read: only the rest is read now.
            let window = len.min(EOCD_LEN + 65_535 + 16);
            let mut buf = read_once(&mut reader, len - window, window - EOCD_LEN)
                .map_err(|_| malformed("cannot read the end"))?;
            buf.extend_from_slice(&tail);
            let found = buf.windows(4).any(|w| w == EOCD_SIG.to_le_bytes());
            return Err(vec![if found {
                Problem::new(
                    codes::ZIP_TRAILING_DATA,
                    "",
                    "The zip file has a comment or other data after its end; save it again without one.",
                )
            } else {
                Problem::new(codes::ZIP_NOT_A_ZIP, "", "This is not a zip file.")
            }]);
        };
        let (disk, cd_disk) = (le16(&tail, 4), le16(&tail, 6));
        let mut count = le16(&tail, 10) as u64;
        let mut cd_size = le32(&tail, 12) as u64;
        let mut cd_off = le32(&tail, 16) as u64;
        let mut cd_end_limit = eocd_pos;
        let saturated =
            le16(&tail, 10) == 0xFFFF || le32(&tail, 12) == u32::MAX || le32(&tail, 16) == u32::MAX;
        // A plain end record whose directory ends where the record begins has no ZIP64 locator
        // between them: those 20 bytes are the directory's last, read with it, once.
        let plain = !saturated && cd_off.checked_add(cd_size) == Some(eocd_pos);
        let locator = if plain || eocd_pos < LOCATOR64_LEN {
            None
        } else {
            let loc = read_once(&mut reader, eocd_pos - LOCATOR64_LEN, LOCATOR64_LEN)
                .map_err(|_| malformed("cannot read the end"))?;
            (le32(&loc, 0) == LOCATOR64_SIG).then_some(loc)
        };
        let (mut disk, mut cd_disk) = (disk as u32, cd_disk as u32);
        if locator.is_some() || saturated {
            let Some(loc) = locator else {
                return Err(malformed("a ZIP64 value without its locator"));
            };
            let (loc_disk, rec_off, total_disks) = (le32(&loc, 4), le64(&loc, 8), le32(&loc, 16));
            if loc_disk != 0 || total_disks != 1 {
                return Err(vec![Problem::new(
                    codes::ZIP_MULTI_DISK,
                    "",
                    "Zip files split over several parts are not accepted.",
                )]);
            }
            let locator_pos = eocd_pos - LOCATOR64_LEN;
            if rec_off
                .checked_add(EOCD64_FIXED)
                .is_none_or(|e| e > locator_pos)
            {
                return Err(malformed("the ZIP64 record is out of place"));
            }
            let rec = read_once(&mut reader, rec_off, EOCD64_FIXED)
                .map_err(|_| malformed("cannot read the ZIP64 record"))?;
            if le32(&rec, 0) != EOCD64_SIG {
                return Err(malformed("the ZIP64 record is missing"));
            }
            let rest = le64(&rec, 4);
            if rec_off.checked_add(12).and_then(|x| x.checked_add(rest)) != Some(locator_pos) {
                return Err(malformed(
                    "there is data between the ZIP64 record and its locator",
                ));
            }
            disk = le32(&rec, 16);
            cd_disk = le32(&rec, 20);
            let (n_here, n_total) = (le64(&rec, 24), le64(&rec, 32));
            if n_here != n_total {
                return Err(vec![Problem::new(
                    codes::ZIP_MULTI_DISK,
                    "",
                    "Zip files split over several parts are not accepted.",
                )]);
            }
            count = n_total;
            cd_size = le64(&rec, 40);
            cd_off = le64(&rec, 48);
            cd_end_limit = rec_off;
        }
        if disk != 0 || cd_disk != 0 {
            return Err(vec![Problem::new(
                codes::ZIP_MULTI_DISK,
                "",
                "Zip files split over several parts are not accepted.",
            )]);
        }
        if count > rules.max_entries as u64 {
            return Err(vec![Problem::new(
                codes::ZIP_TOO_MANY_ENTRIES,
                "",
                format!(
                    "The zip file has {count} entries; at most {}.",
                    rules.max_entries
                ),
            )]);
        }
        if cd_off.checked_add(cd_size) != Some(cd_end_limit) {
            return Err(malformed(
                "the central directory does not end where the archive's end record begins",
            ));
        }
        if cd_size > MAX_CD_BYTES {
            return Err(malformed("the central directory is too large"));
        }
        // The directory stays pinned (not copied) while it is parsed.
        let cd_pin = reader
            .pin(cd_off, cd_size)
            .map_err(|_| malformed("cannot read the central directory"))?;
        let cd = reader.pinned(cd_pin);

        let mut problems = Problems::new();
        let mut entries: Vec<ZipEntry> = Vec::with_capacity(count as usize);
        let mut pos = 0usize;
        for _ in 0..count {
            if cd.len() - pos < 46 || le32(cd, pos) != CD_SIG {
                return Err(malformed("the central directory is cut short"));
            }
            let made_by = le16(cd, pos + 4);
            let flags = le16(cd, pos + 8);
            let method = le16(cd, pos + 10);
            let crc = le32(cd, pos + 16);
            let (c32, u32v) = (le32(cd, pos + 20), le32(cd, pos + 24));
            let (nlen, elen, clen) = (
                le16(cd, pos + 28) as usize,
                le16(cd, pos + 30) as usize,
                le16(cd, pos + 32) as usize,
            );
            let disk_start = le16(cd, pos + 34);
            let external = le32(cd, pos + 38);
            let off32 = le32(cd, pos + 42);
            let next = pos + 46 + nlen + elen + clen;
            if next > cd.len() {
                return Err(malformed("the central directory is cut short"));
            }
            let raw_name = cd[pos + 46..pos + 46 + nlen].to_vec();
            let extra = &cd[pos + 46 + nlen..pos + 46 + nlen + elen];
            pos = next;

            let name = match decode_name(&raw_name, flags, rules.legacy_names) {
                Some(n) => n,
                None => {
                    problems.add(
                        codes::PATH_INVALID_UTF8,
                        String::from_utf8_lossy(&raw_name).into_owned(),
                        "The name is not valid UTF-8; store names as UTF-8.",
                    );
                    continue;
                }
            };
            let (mut size, mut compressed, mut offset) = (u32v as u64, c32 as u64, off32 as u64);
            let sat = (u32v == u32::MAX, c32 == u32::MAX, off32 == u32::MAX);
            match zip64_fields(extra, sat.0, sat.1, sat.2) {
                Ok(f) => {
                    if sat.0 {
                        size = f[0].unwrap_or(size);
                    }
                    if sat.1 {
                        compressed = f[1].unwrap_or(compressed);
                    }
                    if sat.2 {
                        offset = f[2].unwrap_or(offset);
                    }
                }
                Err(()) => {
                    problems.add(
                        codes::ZIP_MALFORMED,
                        name,
                        "The entry's extra data is damaged.",
                    );
                    continue;
                }
            }
            if flags & (0x0001 | 0x0040 | 0x2000) != 0 || method == 99 {
                problems.add(
                    codes::ZIP_ENCRYPTED,
                    name,
                    "The entry is encrypted; packages are never encrypted.",
                );
                continue;
            }
            if method != 0 && method != 8 {
                problems.add(
                    codes::ZIP_METHOD,
                    name,
                    format!("Compression method {method} is not accepted; use stored or deflate."),
                );
                continue;
            }
            if disk_start != 0 {
                problems.add(
                    codes::ZIP_MULTI_DISK,
                    name,
                    "The entry is on another disk of a split archive.",
                );
                continue;
            }
            let dir_name = name.ends_with('/');
            let kind = match classify(made_by, external, dir_name) {
                Ok(k) => k,
                Err(()) => {
                    problems.add(
                        codes::ZIP_MALFORMED,
                        name,
                        "The entry's name and type disagree.",
                    );
                    continue;
                }
            };
            if method == 0 && compressed != size {
                problems.add(
                    codes::ZIP_MALFORMED,
                    name,
                    "A stored entry has different compressed and real sizes.",
                );
                continue;
            }
            let empty_deflate =
                rules.deflated_dirs && method == 8 && size == 0 && compressed <= MAX_EMPTY_DEFLATE;
            if kind == EntryKind::Dir && (size != 0 || compressed != 0) && !empty_deflate {
                problems.add(codes::ZIP_MALFORMED, name, "A directory entry has content.");
                continue;
            }
            if rules.declared_ratio && expansion_exceeds(size, compressed) {
                problems.add(
                    codes::ZIP_RATIO,
                    name,
                    "The entry expands far more than any real file does (a zip bomb); store the file uncompressed.",
                );
                continue;
            }
            entries.push(ZipEntry {
                raw_name,
                name,
                kind,
                size,
                compressed,
                method,
                crc,
                flags,
                offset,
                data_start: 0,
            });
        }
        if pos != cd.len() {
            return Err(malformed(
                "there is data after the last central directory entry",
            ));
        }

        // Names: no duplicates, also not between "x" and "x/".
        let mut seen: HashSet<&str> = HashSet::new();
        for e in &entries {
            if !seen.insert(e.name.trim_end_matches('/')) {
                problems.add(
                    codes::ZIP_DUPLICATE_ENTRY,
                    e.name.trim_end_matches('/'),
                    "The zip file has two entries with this name.",
                );
            }
        }
        // A second name for the same stored content is a hard link.
        let mut offsets: HashSet<u64> = HashSet::new();
        for e in entries.iter_mut() {
            if !offsets.insert(e.offset) {
                e.kind = EntryKind::HardLink;
            }
        }
        if !problems.is_empty() {
            return Err(problems.finish());
        }

        // Local headers must agree with the directory, and entries must tile the file exactly.
        let mut order: Vec<usize> = (0..entries.len())
            .filter(|&i| entries[i].kind != EntryKind::HardLink)
            .collect();
        order.sort_by_key(|&i| entries[i].offset);
        let mut expected = 0u64;
        let mut prev_descriptor = false;
        // The entry whose data descriptor is checked once the next region's start is known: the
        // descriptor is what lies between its data and that start, read as exactly those bytes.
        let mut pending: Option<(usize, u64)> = None;
        for (n, &i) in order.iter().enumerate() {
            let off = entries[i].offset;
            let gap_ok = |want: u64, got: u64, desc: bool| {
                got == want || (desc && DESCRIPTOR_LENGTHS.contains(&(got - want)) && got > want)
            };
            if n == 0 && off != 0 {
                problems.add(
                    codes::ZIP_LEADING_DATA,
                    "",
                    "There is data before the first entry; a zip file starts with its first entry.",
                );
                break;
            }
            if off < expected {
                problems.add(
                    codes::ZIP_OVERLAP,
                    entries[i].name.clone(),
                    "Entries overlap in the file.",
                );
                break;
            }
            if !gap_ok(expected, off, prev_descriptor) {
                problems.add(
                    codes::ZIP_GAP,
                    entries[i].name.clone(),
                    "There is unaccounted data between entries.",
                );
                break;
            }
            if let Some((prev, data_end)) = pending.take() {
                if !descriptor_ok(&mut reader, &entries[prev], data_end, off) {
                    problems.add(
                        codes::ZIP_LOCAL_MISMATCH,
                        entries[prev].name.clone(),
                        "The entry's data descriptor disagrees with the central directory.",
                    );
                    break;
                }
            }
            let hdr = match read_once(&mut reader, off, LOCAL_FIXED) {
                Ok(h) if le32(&h, 0) == LOCAL_SIG => h,
                _ => {
                    problems.add(
                        codes::ZIP_LOCAL_MISMATCH,
                        entries[i].name.clone(),
                        "The entry's local header is missing or damaged.",
                    );
                    break;
                }
            };
            let (nlen, elen) = (le16(&hdr, 26) as u64, le16(&hdr, 28) as u64);
            let data_start = off + LOCAL_FIXED + nlen + elen;
            if data_start > cd_off {
                problems.add(
                    codes::ZIP_MALFORMED,
                    entries[i].name.clone(),
                    "The entry's data runs past the central directory.",
                );
                break;
            }
            let body = match read_once(&mut reader, off + LOCAL_FIXED, nlen + elen) {
                Ok(b) => b,
                Err(_) => {
                    problems.add(
                        codes::ZIP_LOCAL_MISMATCH,
                        entries[i].name.clone(),
                        "The entry's local header is cut short.",
                    );
                    break;
                }
            };
            let e = &entries[i];
            let descriptor = e.flags & 0x0008 != 0;
            let mut same = le16(&hdr, 6) == e.flags
                && le16(&hdr, 8) == e.method
                && body[..nlen as usize] == e.raw_name[..];
            if same && !descriptor {
                let (lc, lu) = (le32(&hdr, 18), le32(&hdr, 22));
                let (mut csize, mut usize_) = (lc as u64, lu as u64);
                if lc == u32::MAX || lu == u32::MAX {
                    match zip64_fields(
                        &body[nlen as usize..],
                        lu == u32::MAX,
                        lc == u32::MAX,
                        false,
                    ) {
                        Ok(f) => {
                            if lu == u32::MAX {
                                usize_ = f[0].unwrap_or(usize_);
                            }
                            if lc == u32::MAX {
                                csize = f[1].unwrap_or(csize);
                            }
                        }
                        Err(()) => same = false,
                    }
                }
                same = same && le32(&hdr, 14) == e.crc && csize == e.compressed && usize_ == e.size;
            }
            if !same {
                problems.add(
                    codes::ZIP_LOCAL_MISMATCH,
                    entries[i].name.clone(),
                    "The entry's local header disagrees with the central directory.",
                );
                break;
            }
            let data_end = match data_start.checked_add(e.compressed) {
                Some(d) if d <= cd_off => d,
                _ => {
                    problems.add(
                        codes::ZIP_MALFORMED,
                        entries[i].name.clone(),
                        "The entry's data runs past the central directory.",
                    );
                    break;
                }
            };
            if descriptor {
                pending = Some((i, data_end));
            }
            entries[i].data_start = data_start;
            expected = data_end;
            prev_descriptor = descriptor;
        }
        if problems.is_empty() {
            if !gap_to_cd_ok(expected, cd_off, prev_descriptor) {
                problems.add(
                    codes::ZIP_GAP,
                    "",
                    "There is unaccounted data between the last entry and the central directory.",
                );
            } else if let Some((last, data_end)) = pending {
                if !descriptor_ok(&mut reader, &entries[last], data_end, cd_off) {
                    problems.add(
                        codes::ZIP_LOCAL_MISMATCH,
                        entries[last].name.clone(),
                        "The entry's data descriptor disagrees with the central directory.",
                    );
                }
            }
        }
        if !problems.is_empty() {
            return Err(problems.finish());
        }
        // Hard links share their target's data.
        let starts: HashMap<u64, u64> = entries
            .iter()
            .filter(|e| e.kind != EntryKind::HardLink)
            .map(|e| (e.offset, e.data_start))
            .collect();
        for e in entries.iter_mut() {
            if e.kind == EntryKind::HardLink {
                e.data_start = starts.get(&e.offset).copied().unwrap_or(0);
            }
        }

        if rules.unwrap_folder {
            unwrap_single_folder(&mut entries);
        }
        let by_name = entries
            .iter()
            .enumerate()
            .map(|(i, e)| (e.name.clone(), i))
            .collect();
        // Nothing reads the structure again: only the members' data is read from here on.
        reader.forget_pins();
        Ok(ZipSource {
            reader: Mutex::new(reader),
            entries,
            by_name,
        })
    }
}

/// The descriptor of `e`: the bytes from the end of its data (`at`) to where the next region begins
/// (`next`), read once, are one of the descriptor shapes and give what the directory gives.
fn descriptor_ok<R: Read + Seek>(p: &mut Pinned<R>, e: &ZipEntry, at: u64, next: u64) -> bool {
    let n = next.saturating_sub(at);
    DESCRIPTOR_LENGTHS.contains(&n)
        && read_once(p, at, n).is_ok_and(|b| descriptor_matches(&b, e.crc, e.compressed, e.size))
}

/// The data descriptor after an entry's data (with or without its signature, 32 or 64 bit sizes)
/// gives the CRC and sizes the central directory gives.
fn descriptor_matches(buf: &[u8], crc: u32, csize: u64, size: u64) -> bool {
    let b = if buf.len() >= 4 && le32(buf, 0) == 0x0807_4b50 {
        &buf[4..]
    } else {
        buf
    };
    let ok32 = b.len() >= 12
        && le32(b, 0) == crc
        && le32(b, 4) as u64 == csize
        && le32(b, 8) as u64 == size;
    let ok64 = b.len() >= 20 && le32(b, 0) == crc && le64(b, 4) == csize && le64(b, 12) == size;
    ok32 || ok64
}

fn gap_to_cd_ok(expected: u64, cd_off: u64, descriptor: bool) -> bool {
    cd_off == expected
        || (descriptor && cd_off > expected && DESCRIPTOR_LENGTHS.contains(&(cd_off - expected)))
}

/// A zip made by zipping a folder has one top-level folder around `play.json` (05 §2): drop it.
fn unwrap_single_folder(entries: &mut Vec<ZipEntry>) {
    if entries.iter().any(|e| e.name == "play.json") {
        return;
    }
    let Some(top) = entries
        .iter()
        .find_map(|e| e.name.split_once('/').map(|(t, _)| t.to_string()))
    else {
        return;
    };
    if crate::path::check_path(&top).is_err() {
        return;
    }
    let prefix = format!("{top}/");
    if !entries.iter().all(|e| e.name.starts_with(&prefix))
        || !entries
            .iter()
            .any(|e| e.name == format!("{prefix}play.json"))
    {
        return;
    }
    entries.retain(|e| e.name != prefix);
    for e in entries.iter_mut() {
        e.name = e.name[prefix.len()..].to_string();
    }
}

struct Limited<'a, R> {
    guard: MutexGuard<'a, Pinned<R>>,
    left: u64,
}

impl<R: Read + Seek> Read for Limited<'_, R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.left == 0 || buf.is_empty() {
            return Ok(0);
        }
        let n = (buf.len() as u64).min(self.left) as usize;
        let got = self.guard.read(&mut buf[..n])?;
        self.left -= got as u64;
        Ok(got)
    }
}

/// Enforces the declared size and CRC while the content is read.
struct Checked<'a> {
    inner: Box<dyn Read + 'a>,
    path: String,
    declared: u64,
    seen: u64,
    crc: Crc,
    expected_crc: u32,
    done: bool,
}

impl Read for Checked<'_> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.done || buf.is_empty() {
            return Ok(0);
        }
        let lies = |path: &str| {
            ReadFault::into_io(Problem::new(
                codes::ZIP_DECLARED_SIZE_LIES,
                path,
                "The entry's real size is not the size the zip file declares for it.",
            ))
        };
        // Ask for one byte more than is left, so extra content is noticed.
        let want = (buf.len() as u64).min((self.declared - self.seen).saturating_add(1)) as usize;
        let n = match self.inner.read(&mut buf[..want]) {
            Ok(n) => n,
            Err(e)
                if e.kind() == io::ErrorKind::InvalidInput
                    || e.kind() == io::ErrorKind::InvalidData
                    || e.kind() == io::ErrorKind::UnexpectedEof =>
            {
                return Err(ReadFault::into_io(Problem::new(
                    codes::ZIP_MALFORMED,
                    self.path.clone(),
                    "The entry's compressed data is damaged.",
                )));
            }
            Err(e) => return Err(e),
        };
        if n == 0 {
            self.done = true;
            if self.seen != self.declared {
                return Err(lies(&self.path));
            }
            if self.crc.sum() != self.expected_crc {
                return Err(ReadFault::into_io(Problem::new(
                    codes::ZIP_CRC_MISMATCH,
                    self.path.clone(),
                    "The entry's content does not match its checksum.",
                )));
            }
            return Ok(0);
        }
        self.seen += n as u64;
        if self.seen > self.declared {
            self.done = true;
            return Err(lies(&self.path));
        }
        self.crc.update(&buf[..n]);
        Ok(n)
    }
}

impl<R: Read + Seek> Source for ZipSource<R> {
    fn entries(&self) -> Result<Vec<Entry>, Vec<Problem>> {
        Ok(self
            .entries
            .iter()
            .map(|e| Entry {
                path: e.name.trim_end_matches('/').to_string(),
                kind: e.kind,
                size: e.size,
            })
            .collect())
    }

    fn open(&self, path: &str) -> io::Result<Box<dyn Read + '_>> {
        let e = self
            .by_name
            .get(path)
            .map(|&i| &self.entries[i])
            .filter(|e| e.kind == EntryKind::File)
            .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "no such file in the zip"))?;
        let mut guard = self
            .reader
            .lock()
            .map_err(|_| io::Error::other("zip reader poisoned"))?;
        guard.seek(SeekFrom::Start(e.data_start))?;
        let limited = Limited {
            guard,
            left: e.compressed,
        };
        let inner: Box<dyn Read + '_> = if e.method == 8 {
            Box::new(DeflateDecoder::new(limited))
        } else {
            Box::new(limited)
        };
        Ok(Box::new(Checked {
            inner,
            path: path.to_string(),
            declared: e.size,
            seen: 0,
            crc: Crc::new(),
            expected_crc: e.crc,
            done: false,
        }))
    }
}
