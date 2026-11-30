//! The 7z header, checked before `sevenz-rust2` reads it. The library allocates what a header's
//! counts say before it checks them against the header's length, and decodes with whatever
//! dictionary a coder names, so a few bytes could ask it for gigabytes. This module reads the same
//! header first, once ([`Pinned`]: the library then reads the checked bytes, not a second answer of
//! the device), within [`MAX_7Z_HEADER`] bytes and without allocating by any count it has not
//! bounded, and refuses:
//! - a start header whose CRC does not check out (the library would then search the last MiB of
//!   the file for a header and parse each guess), a header over [`MAX_7Z_HEADER`] bytes, outside
//!   the file, or whose CRC does not check out ([`Problem::BadArchive`]);
//! - an encoded header that is not one LZMA or LZMA2 coder unpacking to at most
//!   [`MAX_7Z_HEADER`] bytes (it is then decoded here, its dictionary checked first);
//! - more than `max_entries` (`MAX_ARCHIVE_ENTRIES`) files, folders (blocks), packed streams or substreams
//!   ([`Problem::TooManyEntries`]);
//! - a coder whose method the helper does not read ([`Problem::UnsupportedArchive`]) or an LZMA
//!   or LZMA2 dictionary over [`MAX_DICTIONARY`] ([`Problem::DictionaryTooLarge`]).
//!
//! The grammar is 7-Zip's `7zFormat.txt`; only what these checks need is kept.

use std::io::{self, Read, Seek, SeekFrom};

use sevenz_rust2::EncoderMethod;

use crate::limits::{MAX_7Z_HEADER, MAX_DICTIONARY};
use crate::problem::Problem;

/// The 7z signature.
const SIGNATURE: [u8; 6] = [b'7', b'z', 0xBC, 0xAF, 0x27, 0x1C];
const START_HEADER: u64 = 32;
const K_END: u8 = 0x00;
const K_HEADER: u8 = 0x01;
const K_ARCHIVE_PROPERTIES: u8 = 0x02;
const K_MAIN_STREAMS_INFO: u8 = 0x04;
const K_FILES_INFO: u8 = 0x05;
const K_PACK_INFO: u8 = 0x06;
const K_UNPACK_INFO: u8 = 0x07;
const K_SUBSTREAMS_INFO: u8 = 0x08;
const K_SIZE: u8 = 0x09;
const K_CRC: u8 = 0x0A;
const K_FOLDER: u8 = 0x0B;
const K_CODERS_UNPACK_SIZE: u8 = 0x0C;
const K_NUM_UNPACK_STREAM: u8 = 0x0D;
const K_ENCODED_HEADER: u8 = 0x17;
/// Coders of one folder, and their streams (7-Zip writes a few).
const MAX_CODERS: u64 = 32;

/// The methods the helper decodes: copy, LZMA, LZMA2, delta and the branch filters. Anything else
/// (AES, PPMd, bzip2, zstd, deflate, ...) is not read.
const READ_METHODS: [&[u8]; 12] = [
    EncoderMethod::ID_COPY,
    EncoderMethod::ID_LZMA,
    EncoderMethod::ID_LZMA2,
    EncoderMethod::ID_DELTA,
    EncoderMethod::ID_BCJ_X86,
    EncoderMethod::ID_BCJ_PPC,
    EncoderMethod::ID_BCJ_IA64,
    EncoderMethod::ID_BCJ_ARM,
    EncoderMethod::ID_BCJ_ARM64,
    EncoderMethod::ID_BCJ_ARM_THUMB,
    EncoderMethod::ID_BCJ_SPARC,
    EncoderMethod::ID_BCJ_RISCV,
];

/// One coder: its method id and properties.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Coder {
    id: Vec<u8>,
    props: Vec<u8>,
}

/// What a streams-info block holds that the checks need.
#[derive(Debug, Default)]
struct Streams {
    pack_pos: u64,
    pack_sizes: Vec<u64>,
    folders: Vec<Vec<Coder>>,
    unpack_sizes: Vec<u64>,
}

/// The 7z file behind the header check: what the check read of the device (the start header, the
/// header and an encoded header's packed stream) is kept, and `sevenz-rust2` reads exactly those
/// bytes where they lie, so a device that answers a second read differently is not believed. The
/// rest (the packed data) is read from the device as the library asks.
pub struct Pinned<R> {
    inner: R,
    pos: u64,
    len: u64,
    /// Where the device is, when known: it is seeked only when a read is elsewhere (a buffered
    /// device drops its buffer on every seek, and a coder may read a byte at a time).
    device_at: Option<u64>,
    /// `(offset, bytes)`, never overlapping.
    pins: Vec<(u64, Vec<u8>)>,
}

impl<R: Read + Seek> Pinned<R> {
    /// Read `n` bytes at `at` once and keep them; the index of the pin.
    fn pin(&mut self, at: u64, n: u64) -> Result<usize, Problem> {
        let end = at
            .checked_add(n)
            .filter(|&end| end <= self.len)
            .ok_or(Problem::BadArchive)?;
        if self
            .pins
            .iter()
            .any(|(a, b)| at < a + b.len() as u64 && *a < end)
        {
            return Err(Problem::BadArchive);
        }
        let mut buf = vec![0u8; n as usize];
        self.device_to(at).map_err(|_| Problem::BadArchive)?;
        self.inner
            .read_exact(&mut buf)
            .map_err(|_| Problem::BadArchive)?;
        self.device_at = Some(end);
        self.pins.push((at, buf));
        Ok(self.pins.len() - 1)
    }

    /// The device at `pos`, seeking only when it is not there already.
    fn device_to(&mut self, pos: u64) -> io::Result<()> {
        if self.device_at != Some(pos) {
            self.device_at = None;
            self.inner.seek(SeekFrom::Start(pos))?;
            self.device_at = Some(pos);
        }
        Ok(())
    }

    fn pinned(&self, pin: usize) -> &[u8] {
        &self.pins[pin].1
    }
}

impl<R: Read + Seek> Read for Pinned<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if buf.is_empty() || self.pos >= self.len {
            return Ok(0);
        }
        let pos = self.pos;
        let held = self
            .pins
            .iter()
            .find(|(at, b)| *at <= pos && pos < at + b.len() as u64);
        let n = if let Some((at, bytes)) = held {
            let from = (pos - at) as usize;
            let n = buf.len().min(bytes.len() - from);
            buf[..n].copy_from_slice(&bytes[from..from + n]);
            n
        } else {
            // Up to the next pin, so that what is read here never lies in one.
            let next = self
                .pins
                .iter()
                .map(|(at, _)| *at)
                .filter(|&at| at > pos)
                .min();
            let want = next.map_or(buf.len() as u64, |at| (buf.len() as u64).min(at - pos));
            self.device_to(pos)?;
            self.device_at = None;
            let n = self.inner.read(&mut buf[..want as usize])?;
            self.device_at = Some(pos + n as u64);
            n
        };
        self.pos += n as u64;
        Ok(n)
    }
}

impl<R: Read + Seek> Seek for Pinned<R> {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        let (base, delta) = match to {
            SeekFrom::Start(p) => (0, p as i64),
            SeekFrom::End(d) => (self.len, d),
            SeekFrom::Current(d) => (self.pos, d),
        };
        self.pos = base
            .checked_add_signed(delta)
            .ok_or_else(|| io::Error::other("seek before the start"))?;
        Ok(self.pos)
    }
}

/// The header checks, with at most `max_entries` of each count; the reader returned is at the
/// start and reads the checked header bytes (see [`Pinned`]).
pub fn check<R: Read + Seek>(mut r: R, max_entries: usize) -> Result<Pinned<R>, Problem> {
    let max = max_entries as u64;
    let len = r.seek(SeekFrom::End(0)).map_err(|_| Problem::BadArchive)?;
    let mut p = Pinned {
        inner: r,
        pos: 0,
        len,
        device_at: None,
        pins: Vec::new(),
    };
    let start = p.pin(0, START_HEADER)?;
    let (offset, size, crc) = {
        let start = p.pinned(start);
        if start[..6] != SIGNATURE || le32(&start[8..12]) != crc32fast::hash(&start[12..32]) {
            return Err(Problem::BadArchive);
        }
        (
            le64(&start[12..20]),
            le64(&start[20..28]),
            le32(&start[28..32]),
        )
    };
    if size == 0 || size > MAX_7Z_HEADER {
        return Err(Problem::BadArchive);
    }
    let at = START_HEADER
        .checked_add(offset)
        .ok_or(Problem::BadArchive)?;
    let header = p.pin(at, size)?;
    if crc32fast::hash(p.pinned(header)) != crc {
        return Err(Problem::BadArchive);
    }
    if p.pinned(header)[0] == K_ENCODED_HEADER {
        let streams = streams_info(&mut &p.pinned(header)[1..], max)?;
        let plain = decode_header(&mut p, &streams)?;
        main_header(&plain, max)?;
    } else {
        main_header(p.pinned(header), max)?;
    }
    p.pos = 0;
    Ok(p)
}

fn le32(b: &[u8]) -> u32 {
    u32::from_le_bytes([b[0], b[1], b[2], b[3]])
}

fn le64(b: &[u8]) -> u64 {
    let mut a = [0u8; 8];
    a.copy_from_slice(&b[..8]);
    u64::from_le_bytes(a)
}

/// The encoded header decoded: one LZMA or LZMA2 coder (its dictionary checked first), one packed
/// stream, at most [`MAX_7Z_HEADER`] bytes each way.
fn decode_header<R: Read + Seek>(p: &mut Pinned<R>, s: &Streams) -> Result<Vec<u8>, Problem> {
    let ([folder], [packed], [size]) = (
        s.folders.as_slice(),
        s.pack_sizes.as_slice(),
        s.unpack_sizes.as_slice(),
    ) else {
        return Err(Problem::BadArchive);
    };
    let [coder] = folder.as_slice() else {
        return Err(Problem::BadArchive);
    };
    check_coder(coder)?;
    if *packed > MAX_7Z_HEADER || *size > MAX_7Z_HEADER {
        return Err(Problem::BadArchive);
    }
    let at = START_HEADER
        .checked_add(s.pack_pos)
        .ok_or(Problem::BadArchive)?;
    let data = p.pin(at, *packed)?;
    let data = p.pinned(data);
    let dict = match dictionary(&coder.id, &coder.props) {
        Some(Ok(d)) => d as u32,
        _ => return Err(Problem::BadArchive),
    };
    let bad = |_| Problem::BadArchive;
    let mut out = Vec::new();
    if coder.id == EncoderMethod::ID_LZMA {
        lzma_rust2::LzmaReader::new_with_props(data, *size, coder.props[0], dict, None)
            .map_err(|_| Problem::BadArchive)?
            .take(*size)
            .read_to_end(&mut out)
            .map_err(bad)?;
    } else if coder.id == EncoderMethod::ID_LZMA2 {
        lzma_rust2::Lzma2Reader::new(data, dict, None)
            .take(*size)
            .read_to_end(&mut out)
            .map_err(bad)?;
    } else {
        return Err(Problem::BadArchive);
    }
    if out.len() as u64 != *size {
        return Err(Problem::BadArchive);
    }
    Ok(out)
}

/// `Header`: properties (skipped), the main streams (their coders and counts checked) and the
/// files (their count checked).
fn main_header(header: &[u8], max: u64) -> Result<(), Problem> {
    let b = &mut &header[..];
    let bad = Problem::BadArchive;
    if byte(b).ok_or(bad)? != K_HEADER {
        return Err(bad);
    }
    let mut nid = byte(b).ok_or(bad)?;
    if nid == K_ARCHIVE_PROPERTIES {
        loop {
            if byte(b).ok_or(bad)? == K_END {
                break;
            }
            let n = number(b).ok_or(bad)?;
            take(b, n).ok_or(bad)?;
        }
        nid = byte(b).ok_or(bad)?;
    }
    if nid == K_MAIN_STREAMS_INFO {
        let streams = streams_info(b, max)?;
        for coder in streams.folders.iter().flatten() {
            check_coder(coder)?;
        }
        nid = byte(b).ok_or(bad)?;
    }
    if nid == K_FILES_INFO {
        counted(number(b).ok_or(bad)?, max)?;
    } else if nid != K_END {
        // Additional streams (0x03) and anything else: no 7-Zip writes them.
        return Err(bad);
    }
    Ok(())
}

/// A count of the header that the library will allocate by: at most `max`.
fn counted(n: u64, max: u64) -> Result<u64, Problem> {
    if n > max {
        Err(Problem::TooManyEntries)
    } else {
        Ok(n)
    }
}

/// `PackInfo`, `UnpackInfo`, `SubStreamsInfo`, each optional, then `kEnd`.
fn streams_info(b: &mut &[u8], max: u64) -> Result<Streams, Problem> {
    let bad = Problem::BadArchive;
    let mut s = Streams::default();
    let mut nid = byte(b).ok_or(bad)?;
    if nid == K_PACK_INFO {
        s.pack_pos = number(b).ok_or(bad)?;
        let n = counted(number(b).ok_or(bad)?, max)?;
        loop {
            match byte(b).ok_or(bad)? {
                K_END => break,
                K_SIZE => {
                    s.pack_sizes = (0..n)
                        .map(|_| number(b))
                        .collect::<Option<_>>()
                        .ok_or(bad)?;
                }
                K_CRC => {
                    digests(b, n).ok_or(bad)?;
                }
                _ => return Err(bad),
            }
        }
        nid = byte(b).ok_or(bad)?;
    }
    let mut crcs = Vec::new();
    if nid == K_UNPACK_INFO {
        if byte(b).ok_or(bad)? != K_FOLDER {
            return Err(bad);
        }
        let n = counted(number(b).ok_or(bad)?, max)?;
        // External folders (in another stream): no 7-Zip writes them.
        if byte(b).ok_or(bad)? != 0 {
            return Err(bad);
        }
        let mut outs = 0u64;
        for _ in 0..n {
            let (coders, folder_outs) = folder(b).ok_or(bad)?;
            s.folders.push(coders);
            outs += folder_outs;
        }
        if byte(b).ok_or(bad)? != K_CODERS_UNPACK_SIZE {
            return Err(bad);
        }
        s.unpack_sizes = (0..outs)
            .map(|_| number(b))
            .collect::<Option<_>>()
            .ok_or(bad)?;
        loop {
            match byte(b).ok_or(bad)? {
                K_END => break,
                K_CRC => crcs = digests(b, n).ok_or(bad)?,
                _ => return Err(bad),
            }
        }
        nid = byte(b).ok_or(bad)?;
    }
    if nid == K_SUBSTREAMS_INFO {
        let folders = s.folders.len();
        let mut counts = vec![1u64; folders];
        loop {
            match byte(b).ok_or(bad)? {
                K_END => break,
                K_NUM_UNPACK_STREAM => {
                    let mut total = 0u64;
                    for c in counts.iter_mut() {
                        *c = number(b).ok_or(bad)?;
                        total = total.saturating_add(*c);
                        counted(total, max)?;
                    }
                }
                K_SIZE => {
                    for &c in &counts {
                        for _ in 1..c {
                            number(b).ok_or(bad)?;
                        }
                    }
                }
                K_CRC => {
                    let known = |f: usize| crcs.get(f).copied().unwrap_or(false);
                    let n: u64 = (0..folders)
                        .map(|f| {
                            if counts[f] != 1 || !known(f) {
                                counts[f]
                            } else {
                                0
                            }
                        })
                        .sum();
                    digests(b, n).ok_or(bad)?;
                }
                _ => return Err(bad),
            }
        }
        nid = byte(b).ok_or(bad)?;
    }
    if nid != K_END {
        return Err(bad);
    }
    Ok(s)
}

/// One folder: its coders and its output streams.
fn folder(b: &mut &[u8]) -> Option<(Vec<Coder>, u64)> {
    let n = number(b)?;
    if n == 0 || n > MAX_CODERS {
        return None;
    }
    let (mut ins, mut outs) = (0u64, 0u64);
    let mut coders = Vec::new();
    for _ in 0..n {
        let flag = byte(b)?;
        // 0x80 (alternative methods) and 0x40 are reserved.
        if flag & 0xC0 != 0 {
            return None;
        }
        let id = take(b, u64::from(flag & 0x0F))?.to_vec();
        let (i, o) = if flag & 0x10 != 0 {
            (number(b)?, number(b)?)
        } else {
            (1, 1)
        };
        if i > MAX_CODERS || o > MAX_CODERS {
            return None;
        }
        ins += i;
        outs += o;
        let props = if flag & 0x20 != 0 {
            let len = number(b)?;
            take(b, len)?.to_vec()
        } else {
            Vec::new()
        };
        coders.push(Coder { id, props });
    }
    let pairs = outs.checked_sub(1)?;
    for _ in 0..pairs * 2 {
        number(b)?;
    }
    let packed = ins.checked_sub(pairs)?;
    if packed > 1 {
        for _ in 0..packed {
            number(b)?;
        }
    }
    Some((coders, outs))
}

/// The CRC list of `n` items: which are defined (all, or a bit field), then 4 bytes each.
fn digests(b: &mut &[u8], n: u64) -> Option<Vec<bool>> {
    let defined: Vec<bool> = if byte(b)? != 0 {
        vec![true; n as usize]
    } else {
        let bits = take(b, n.div_ceil(8))?;
        (0..n)
            .map(|i| bits[(i / 8) as usize] & (0x80 >> (i % 8)) != 0)
            .collect()
    };
    let count = defined.iter().filter(|d| **d).count() as u64;
    take(b, count * 4)?;
    Some(defined)
}

/// A 7z NUMBER: the first byte's high bits say how many little-endian bytes follow.
fn number(b: &mut &[u8]) -> Option<u64> {
    let first = byte(b)?;
    let mut mask = 0x80u8;
    let mut value = 0u64;
    for i in 0..8 {
        if first & mask == 0 {
            let high = u64::from(first & mask.wrapping_sub(1));
            return Some(value | (high << (8 * i)));
        }
        value |= u64::from(byte(b)?) << (8 * i);
        mask >>= 1;
    }
    Some(value)
}

fn byte(b: &mut &[u8]) -> Option<u8> {
    let (&first, rest) = b.split_first()?;
    *b = rest;
    Some(first)
}

fn take<'a>(b: &mut &'a [u8], n: u64) -> Option<&'a [u8]> {
    let n = usize::try_from(n).ok().filter(|&n| n <= b.len())?;
    let (head, rest) = b.split_at(n);
    *b = rest;
    Some(head)
}

/// An LZMA or LZMA2 dictionary in bytes; `None` for another method.
fn dictionary(id: &[u8], props: &[u8]) -> Option<Result<u64, Problem>> {
    if id == EncoderMethod::ID_LZMA {
        return Some(match props.get(1..5) {
            Some(p) => Ok(u64::from(le32(p))),
            None => Err(Problem::BadArchive),
        });
    }
    if id == EncoderMethod::ID_LZMA2 {
        return Some(match props.first() {
            Some(&bits) if bits > 40 => Err(Problem::BadArchive),
            Some(40) => Ok(u64::from(u32::MAX)),
            Some(&bits) => Ok((2 | u64::from(bits & 1)) << (bits / 2 + 11)),
            None => Err(Problem::BadArchive),
        });
    }
    None
}

fn check_coder(c: &Coder) -> Result<(), Problem> {
    if !READ_METHODS.contains(&c.id.as_slice()) {
        return Err(Problem::UnsupportedArchive);
    }
    match dictionary(&c.id, &c.props) {
        Some(Ok(d)) if d > MAX_DICTIONARY => Err(Problem::DictionaryTooLarge),
        Some(Err(p)) => Err(p),
        _ => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_read_as_7zip_writes_them() {
        assert_eq!(number(&mut &[0x05][..]), Some(5));
        assert_eq!(number(&mut &[0x81, 0x02][..]), Some(0x102));
        assert_eq!(number(&mut &[0xC0, 0x34, 0x12][..]), Some(0x1234));
        assert_eq!(number(&mut &[0xFF, 1, 0, 0, 0, 0, 0, 0, 0][..]), Some(1));
        assert_eq!(number(&mut &[0x81][..]), None, "cut short");
    }

    /// A main header with one folder of `coder` (flag, id) and `substreams` files in it.
    fn header(coder: &[u8], substreams: &[u8], files: &[u8]) -> Vec<u8> {
        let mut h = vec![K_HEADER, K_MAIN_STREAMS_INFO];
        h.extend([K_PACK_INFO, 0, 1, K_SIZE, 5, K_END]);
        h.extend([K_UNPACK_INFO, K_FOLDER, 1, 0, 1]);
        h.extend(coder);
        h.extend([K_CODERS_UNPACK_SIZE, 5, K_END]);
        h.extend([K_SUBSTREAMS_INFO, K_NUM_UNPACK_STREAM]);
        h.extend(substreams);
        h.extend([K_END, K_END, K_FILES_INFO]);
        h.extend(files);
        h.push(K_END);
        h
    }

    const COPY: [u8; 2] = [0x01, 0x00];
    /// 4096 and 5000 as 7z NUMBERs.
    const N4096: [u8; 2] = [0x90, 0x00];
    const N5000: [u8; 2] = [0x93, 0x88];

    #[test]
    fn counts_the_library_would_allocate_by_are_capped() {
        assert_eq!(number(&mut &N5000[..]), Some(5000));
        assert_eq!(main_header(&header(&COPY, &N4096, &N4096), 4096), Ok(()));
        assert_eq!(
            main_header(&header(&COPY, &N4096, &N5000), 4096),
            Err(Problem::TooManyEntries),
            "files"
        );
        assert_eq!(
            main_header(&header(&COPY, &N5000, &N4096), 4096),
            Err(Problem::TooManyEntries),
            "substreams"
        );
        let mut folders = header(&COPY, &[1], &[1]);
        // The folder count (after kUnpackInfo, kFolder).
        let at = folders
            .windows(2)
            .position(|w| w == [K_UNPACK_INFO, K_FOLDER])
            .expect("folders")
            + 2;
        folders.splice(at..at + 1, N5000);
        assert_eq!(main_header(&folders, 4096), Err(Problem::TooManyEntries));
    }

    #[test]
    fn a_coder_the_helper_does_not_read_and_additional_streams_are_refused() {
        let bzip2 = [0x03, 0x04, 0x02, 0x02];
        assert_eq!(
            main_header(&header(&bzip2, &[1], &[1]), 4096),
            Err(Problem::UnsupportedArchive)
        );
        assert_eq!(
            main_header(&[K_HEADER, 0x03], 4096),
            Err(Problem::BadArchive)
        );
        assert_eq!(main_header(&[0x42], 4096), Err(Problem::BadArchive));
        assert_eq!(
            main_header(&header(&COPY, &[1], &[1])[..12], 4096),
            Err(Problem::BadArchive),
            "cut short"
        );
    }

    #[test]
    fn dictionaries_of_lzma_and_lzma2() {
        assert_eq!(
            dictionary(EncoderMethod::ID_LZMA2, &[24]),
            Some(Ok(16 << 20))
        );
        assert_eq!(
            dictionary(EncoderMethod::ID_LZMA2, &[28]),
            Some(Ok(64 << 20))
        );
        assert_eq!(
            dictionary(EncoderMethod::ID_LZMA2, &[29]),
            Some(Ok(96 << 20))
        );
        assert_eq!(
            dictionary(EncoderMethod::ID_LZMA2, &[41]),
            Some(Err(Problem::BadArchive))
        );
        let lzma = [0x5d, 0, 0, 0, 4];
        assert_eq!(
            dictionary(EncoderMethod::ID_LZMA, &lzma),
            Some(Ok(64 << 20))
        );
        assert_eq!(dictionary(EncoderMethod::ID_COPY, &[]), None);
        let at = |props: &[u8]| {
            check_coder(&Coder {
                id: EncoderMethod::ID_LZMA2.to_vec(),
                props: props.to_vec(),
            })
        };
        assert_eq!(at(&[28]), Ok(()), "64 MiB is the cap");
        assert_eq!(at(&[29]), Err(Problem::DictionaryTooLarge));
        let aes = Coder {
            id: EncoderMethod::ID_AES256_SHA256.to_vec(),
            props: vec![],
        };
        assert_eq!(check_coder(&aes), Err(Problem::UnsupportedArchive));
    }
}
