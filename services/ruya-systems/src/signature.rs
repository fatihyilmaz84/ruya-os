//! Disc images by signature (ADR-048 A18): the `[[system.signature]]` blocks of systems.toml, their
//! parse limits (A18 point 4) and the bounded matcher behind [`crate::Systems::group_signed`].
//!
//! A block is `media = "file" | "cd" | "xdvdfs"` with `match = [...]` (1-4 items, all must hold) or,
//! for xdvdfs, `root_file = "<name>"`:
//!
//! ```toml
//! [[system.signature]]
//! media = "file"                                   # bytes at a file offset
//! match = [{ offset = 0x1c, hex = "c2339f3d" }]
//!
//! [[system.signature]]
//! media = "cd"                                     # bytes in a data sector, three framings
//! match = [{ sector = 0, at = 0, text = "SEGA SEGASATURN " }]
//!
//! [[system.signature]]
//! media = "xdvdfs"                                 # a file in an Xbox file system's root
//! root_file = "default.xbe"
//! ```
//!
//! The table is data and the code knows one lookup per media: a `file` match is read at its offset;
//! a `cd` match in cooked 2048-byte sectors, raw 2352-byte Mode 1 sectors (sync and mode byte
//! checked) or raw Mode 2 Form 1 sectors, any one framing holding all of a block's matches; an
//! `xdvdfs` block finds `MICROSOFT*XBOX*MEDIA` at `base + 0x10000` for exactly one base of
//! [`XDVDFS_BASES`] and scans that base's root directory for `root_file`, case-insensitively.
//!
//! Bounded: the windows every block may read are expanded and merged at parse time, and a table
//! whose merged windows are more than [`MAX_READS`] reads or one longer than [`MAX_READ`] bytes is
//! refused whole, as is a window that ends past [`READ_LIMIT`]. A match reads those windows only,
//! plus at most one xdvdfs root of at most [`MAX_ROOT`] bytes into one buffer. A file a window does
//! not fit into (truncated) matches nothing there.

use std::io::{self, Read, Seek, SeekFrom};

use serde::Deserialize;

/// The most bytes one match compares.
pub const MAX_MATCH: usize = 32;
/// The most matches of one block.
pub const MAX_MATCHES: usize = 4;
/// The most blocks of one system.
pub const MAX_BLOCKS: usize = 4;
/// Every byte a table window reads ends at or below this offset (1 GiB).
pub const READ_LIMIT: u64 = 1 << 30;
/// The most reads of the whole table, after overlapping and adjacent windows are merged.
pub const MAX_READS: usize = 16;
/// The longest merged read, in bytes.
pub const MAX_READ: u64 = 64;
/// The largest xdvdfs root directory read, in bytes.
pub const MAX_ROOT: u64 = 64 * 1024;
/// Where an xdvdfs game partition starts in an image (A18 point 3): an xiso (0), and the game
/// partition of a full XGD1, XGD2 and XGD3 disc image.
pub const XDVDFS_BASES: [u64; 4] = [0, 0x1830_0000, 0x0FD9_0000, 0x0208_0000];
/// The xdvdfs volume descriptor's magic, at its start and 0x10000 bytes into the partition.
pub const XDVDFS_MAGIC: &[u8; 20] = b"MICROSOFT*XBOX*MEDIA";
/// Where the volume descriptor is in the partition (sector 32).
pub(crate) const XDVDFS_DESCRIPTOR: u64 = 0x10000;
/// The descriptor bytes read: the magic, the root directory's sector (u32 LE at 0x14) and its size
/// in bytes (u32 LE at 0x18).
const XDVDFS_WINDOW: u64 = 0x1c;
/// An xdvdfs sector, and the alignment of the directory records inside it.
pub(crate) const XDVDFS_SECTOR: usize = 2048;
/// An xdvdfs directory record's fixed part: left and right subtree (u16 each), start sector and
/// size (u32 each), attributes and name length (u8 each); the name follows.
const XDVDFS_RECORD: usize = 14;
/// A raw CD sector's sync pattern.
const CD_SYNC: [u8; 12] = [
    0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00,
];
/// A raw CD sector's sync and header (12 sync bytes, 3 address bytes, the mode byte).
const CD_HEADER: u64 = 16;
/// The user data bytes of a data sector: a cd match stays inside them.
const CD_DATA: u64 = 2048;

/// Where a byte source is read, by position: a disc image the helper or the mover opened. Every
/// `Read + Seek` (a `File`, a `Cursor`) is one.
pub trait ReadAt {
    /// The source's length in bytes.
    fn size(&mut self) -> io::Result<u64>;
    /// Fills `buf` from `offset` on and returns how many bytes it filled: fewer than `buf.len()`
    /// only where the source ends.
    fn fill_at(&mut self, offset: u64, buf: &mut [u8]) -> io::Result<usize>;
}

impl<T: Read + Seek> ReadAt for T {
    fn size(&mut self) -> io::Result<u64> {
        self.seek(SeekFrom::End(0))
    }

    fn fill_at(&mut self, offset: u64, buf: &mut [u8]) -> io::Result<usize> {
        self.seek(SeekFrom::Start(offset))?;
        let mut filled = 0;
        while filled < buf.len() {
            match self.read(&mut buf[filled..]) {
                Ok(0) => break,
                Ok(n) => filled += n,
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                Err(e) => return Err(e),
            }
        }
        Ok(filled)
    }
}

/// A [`ReadAt`] that opens its source on its first use: [`crate::Systems::group_signed`] of an
/// entry it does not read (not a disc image that needs a system, A18 point 1) opens nothing, so a
/// caller never opens a file only to learn its name was enough (A16 point 2: the scan reads no
/// other data byte). The open's error is the first use's; once an open failed, every later use
/// fails too, and the open is never tried again.
pub struct OpenOnRead<R, F> {
    open: Option<F>,
    src: Option<R>,
}

impl<R, F: FnOnce() -> io::Result<R>> OpenOnRead<R, F> {
    /// A source `open` opens when it is first read.
    pub fn new(open: F) -> OpenOnRead<R, F> {
        OpenOnRead {
            open: Some(open),
            src: None,
        }
    }

    /// Whether the source was opened (a test's question).
    pub fn opened(&self) -> bool {
        self.src.is_some()
    }

    fn source(&mut self) -> io::Result<&mut R> {
        if self.src.is_none() {
            let open = self
                .open
                .take()
                .ok_or_else(|| io::Error::other("the source did not open"))?;
            self.src = Some(open()?);
        }
        match &mut self.src {
            Some(src) => Ok(src),
            None => Err(io::Error::other("the source did not open")),
        }
    }
}

impl<R: ReadAt, F: FnOnce() -> io::Result<R>> ReadAt for OpenOnRead<R, F> {
    fn size(&mut self) -> io::Result<u64> {
        self.source()?.size()
    }

    fn fill_at(&mut self, offset: u64, buf: &mut [u8]) -> io::Result<usize> {
        self.source()?.fill_at(offset, buf)
    }
}

/// A `[[system.signature]]` block as the file writes it.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // a block: media, match and root_file only
pub(crate) struct SignatureDoc {
    media: Media,
    #[serde(default, rename = "match")]
    matches: Vec<MatchDoc>,
    #[serde(default)]
    root_file: Option<String>,
}

#[derive(Deserialize, Clone, Copy)]
#[serde(rename_all = "lowercase")]
enum Media {
    File,
    Cd,
    Xdvdfs,
}

/// One `match` item: `{offset, hex}` for a file, `{sector, at, text|hex}` for a cd.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct MatchDoc {
    offset: Option<u64>,
    sector: Option<u64>,
    at: Option<u64>,
    hex: Option<String>,
    text: Option<String>,
}

/// One parsed block.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Block {
    /// Every `(offset, bytes)` holds in the file.
    File(Vec<(u64, Vec<u8>)>),
    /// Every match holds in one framing.
    Cd(Vec<CdMatch>),
    /// The root directory names this file (kept lowercase, compared case-insensitively).
    Xdvdfs(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct CdMatch {
    sector: u64,
    at: u64,
    bytes: Vec<u8>,
}

/// A CD sector framing (A18 point 3): its sector size, where its user data starts and the mode
/// byte its header carries (`None`: cooked, no header).
#[derive(Clone, Copy)]
struct Framing {
    sector: u64,
    data: u64,
    mode: Option<u8>,
}

/// Cooked 2048, raw 2352 Mode 1, raw 2352 Mode 2 Form 1.
const FRAMINGS: [Framing; 3] = [
    Framing {
        sector: 2048,
        data: 0,
        mode: None,
    },
    Framing {
        sector: 2352,
        data: 16,
        mode: Some(1),
    },
    Framing {
        sector: 2352,
        data: 24,
        mode: Some(2),
    },
];

impl Framing {
    /// Where the sector's header starts (raw framings only); `None` on an overflow.
    fn header(self, sector: u64) -> Option<u64> {
        sector.checked_mul(self.sector)
    }

    /// Where a match's bytes start; `None` on an overflow.
    fn data(self, sector: u64, at: u64) -> Option<u64> {
        self.header(sector)?.checked_add(self.data)?.checked_add(at)
    }
}

/// A byte range `[start, start + len)` read from the source.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Window {
    pub(crate) start: u64,
    pub(crate) len: u64,
}

impl Window {
    fn end(self) -> u64 {
        self.start + self.len
    }
}

/// The signature table: the blocks of each signed system (by its index in the file) and the merged
/// windows any of them reads.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub(crate) struct Table {
    signed: Vec<(usize, Vec<Block>)>,
    windows: Vec<Window>,
}

/// The bytes of a hex string: lowercase, even-length.
fn hex_bytes(hex: &str) -> Option<Vec<u8>> {
    let digit = |b: u8| match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        _ => None,
    };
    if !hex.len().is_multiple_of(2) {
        return None;
    }
    hex.as_bytes()
        .chunks(2)
        .map(|pair| Some(digit(pair[0])? << 4 | digit(pair[1])?))
        .collect()
}

/// Printable ASCII, a space included.
fn printable(text: &str) -> bool {
    text.bytes().all(|b| (0x20..=0x7e).contains(&b))
}

/// One parsed block of system `id`, every A18 point 4 rule of a single block checked.
pub(crate) fn block(id: &str, doc: SignatureDoc) -> Result<Block, String> {
    let fail = |why: String| Err(format!("system {id}: a signature {why}"));
    if let Media::Xdvdfs = doc.media {
        if !doc.matches.is_empty() {
            return fail("of media xdvdfs names a root_file, no match".into());
        }
        let Some(name) = doc.root_file else {
            return fail("of media xdvdfs has no root_file".into());
        };
        if name.is_empty()
            || name.len() > MAX_MATCH
            || !printable(&name)
            || name.contains(['/', '\\'])
        {
            return fail(format!(
                "root_file {name:?} is not 1-{MAX_MATCH} bytes of printable ASCII without a slash"
            ));
        }
        return Ok(Block::Xdvdfs(name.to_ascii_lowercase()));
    }
    if doc.root_file.is_some() {
        return fail("of media file or cd has no root_file".into());
    }
    if doc.matches.is_empty() || doc.matches.len() > MAX_MATCHES {
        return fail(format!(
            "has {} matches, not 1-{MAX_MATCHES}",
            doc.matches.len()
        ));
    }
    let mut file = Vec::new();
    let mut cd = Vec::new();
    for m in doc.matches {
        let bytes = match (&m.hex, &m.text) {
            (Some(hex), None) => match hex_bytes(hex) {
                Some(bytes) => bytes,
                None => return fail(format!("hex {hex:?} is not lowercase even-length hex")),
            },
            (None, Some(text)) if printable(text) => text.as_bytes().to_vec(),
            (None, Some(text)) => return fail(format!("text {text:?} is not printable ASCII")),
            _ => return fail("match has not exactly one of hex and text".into()),
        };
        if bytes.is_empty() || bytes.len() > MAX_MATCH {
            return fail(format!("match is {} bytes, not 1-{MAX_MATCH}", bytes.len()));
        }
        match (doc.media, m.offset, m.sector, m.at, &m.text) {
            (Media::File, Some(offset), None, None, None) => file.push((offset, bytes)),
            (Media::File, ..) => return fail("file match is {offset, hex} only".into()),
            (Media::Cd, None, Some(sector), Some(at), _) => {
                if at
                    .checked_add(bytes.len() as u64)
                    .is_none_or(|end| end > CD_DATA)
                {
                    return fail(format!(
                        "cd match at {at} ends past the sector's {CD_DATA} data bytes"
                    ));
                }
                cd.push(CdMatch { sector, at, bytes });
            }
            // A cd match of another form (an xdvdfs block returned above).
            _ => return fail("cd match is {sector, at, text|hex} only".into()),
        }
    }
    let block = match doc.media {
        Media::File => Block::File(file),
        _ => Block::Cd(cd),
    };
    // Every window of the block ends at or below READ_LIMIT (an overflow is past it too).
    for w in windows(&block) {
        if w.is_none_or(|w| {
            w.start
                .checked_add(w.len)
                .is_none_or(|end| end > READ_LIMIT)
        }) {
            return fail(format!("reads past {READ_LIMIT} bytes (1 GiB)"));
        }
    }
    Ok(block)
}

/// The windows a block reads; `None` for one whose offset overflows.
fn windows(block: &Block) -> Vec<Option<Window>> {
    let window = |start: Option<u64>, len: u64| start.map(|start| Window { start, len });
    match block {
        Block::File(matches) => matches
            .iter()
            .map(|(offset, bytes)| window(Some(*offset), bytes.len() as u64))
            .collect(),
        Block::Cd(matches) => matches
            .iter()
            .flat_map(|m| {
                FRAMINGS.iter().flat_map(move |f| {
                    let header = f.mode.map(|_| window(f.header(m.sector), CD_HEADER));
                    header
                        .into_iter()
                        .chain([window(f.data(m.sector, m.at), m.bytes.len() as u64)])
                })
            })
            .collect(),
        Block::Xdvdfs(_) => XDVDFS_BASES
            .iter()
            .map(|base| window(Some(base + XDVDFS_DESCRIPTOR), XDVDFS_WINDOW))
            .collect(),
    }
}

impl Table {
    /// The table of the file's systems' blocks (`signed`: a system's index and its blocks), with the
    /// whole-table limits of A18 point 4 checked: no block under two systems, at most `MAX_READS`
    /// merged windows of at most `MAX_READ` bytes. `ids` are the systems' ids, for the errors.
    pub(crate) fn new(signed: Vec<(usize, Vec<Block>)>, ids: &[&str]) -> Result<Table, String> {
        for (n, (system, blocks)) in signed.iter().enumerate() {
            for block in blocks {
                if let Some((other, _)) = signed[..n].iter().find(|(_, b)| b.contains(block)) {
                    return Err(format!(
                        "systems {} and {} carry the same signature",
                        ids[*other], ids[*system]
                    ));
                }
            }
        }
        let mut all: Vec<Window> = signed
            .iter()
            .flat_map(|(_, blocks)| blocks.iter().flat_map(windows))
            .map(|w| w.expect("block() refused an overflowing window"))
            .collect();
        all.sort_by_key(|w| w.start);
        let mut merged: Vec<Window> = Vec::new();
        for w in all {
            match merged.last_mut() {
                Some(last) if w.start <= last.end() => {
                    last.len = last.len.max(w.end() - last.start);
                }
                _ => merged.push(w),
            }
        }
        if merged.len() > MAX_READS {
            return Err(format!(
                "the signatures read {} windows, more than {MAX_READS}",
                merged.len()
            ));
        }
        if let Some(w) = merged.iter().find(|w| w.len > MAX_READ) {
            return Err(format!(
                "the signatures read {} bytes at {:#x} in one window, more than {MAX_READ}",
                w.len, w.start
            ));
        }
        Ok(Table {
            signed,
            windows: merged,
        })
    }

    /// Whether the system of index `system` carries a block.
    pub(crate) fn signs(&self, system: usize) -> bool {
        self.signed.iter().any(|(s, _)| *s == system)
    }

    /// The merged windows the table reads, in file order.
    #[cfg(test)]
    pub(crate) fn windows(&self) -> &[Window] {
        &self.windows
    }

    /// The indexes of the systems whose signature `src` holds, in the file's order: the table's
    /// windows read once each, then at most one xdvdfs root.
    pub(crate) fn matching(&self, src: &mut dyn ReadAt) -> io::Result<Vec<usize>> {
        let size = src.size()?;
        let mut read = Bytes(Vec::with_capacity(self.windows.len()));
        for w in &self.windows {
            if w.start >= size {
                continue;
            }
            let mut buf = vec![0; (w.end().min(size) - w.start) as usize];
            let n = src.fill_at(w.start, &mut buf)?;
            buf.truncate(n);
            read.0.push((w.start, buf));
        }
        let xdvdfs = self
            .signed
            .iter()
            .any(|(_, b)| b.iter().any(|b| matches!(b, Block::Xdvdfs(_))));
        let root = if xdvdfs {
            xdvdfs_root(&read, size, src)?
        } else {
            None
        };
        Ok(self
            .signed
            .iter()
            .filter(|(_, blocks)| blocks.iter().any(|b| holds(b, &read, root.as_deref())))
            .map(|(system, _)| *system)
            .collect())
    }
}

/// The bytes the windows read: `(start, bytes)`, a window cut short where the source ends.
struct Bytes(Vec<(u64, Vec<u8>)>);

impl Bytes {
    /// The `len` bytes at `offset`, when one read holds all of them.
    fn at(&self, offset: u64, len: usize) -> Option<&[u8]> {
        self.0.iter().find_map(|(start, bytes)| {
            let from = usize::try_from(offset.checked_sub(*start)?).ok()?;
            bytes.get(from..from.checked_add(len)?)
        })
    }
}

/// Whether a block holds in the bytes read and the xdvdfs root (if one was found).
fn holds(block: &Block, read: &Bytes, root: Option<&[u8]>) -> bool {
    match block {
        Block::File(matches) => matches
            .iter()
            .all(|(offset, bytes)| read.at(*offset, bytes.len()) == Some(bytes)),
        Block::Cd(matches) => FRAMINGS.iter().any(|f| {
            matches.iter().all(|m| {
                let header_ok = match f.mode {
                    None => true,
                    Some(mode) => f
                        .header(m.sector)
                        .and_then(|h| read.at(h, CD_HEADER as usize))
                        .is_some_and(|h| h[..12] == CD_SYNC && h[15] == mode),
                };
                header_ok
                    && f.data(m.sector, m.at)
                        .and_then(|d| read.at(d, m.bytes.len()))
                        == Some(&m.bytes)
            })
        }),
        Block::Xdvdfs(name) => root.is_some_and(|root| root_names(root, name)),
    }
}

/// The root directory of the one base whose descriptor carries the magic: `None` when no base or
/// several do, or when the root is empty, over `MAX_ROOT`, past the end of the source or cut short.
/// Its one buffer is the root.
fn xdvdfs_root(read: &Bytes, size: u64, src: &mut dyn ReadAt) -> io::Result<Option<Vec<u8>>> {
    let mut found = XDVDFS_BASES.iter().filter_map(|base| {
        let descriptor = read.at(base + XDVDFS_DESCRIPTOR, XDVDFS_WINDOW as usize)?;
        (descriptor[..20] == XDVDFS_MAGIC[..]).then_some((*base, descriptor))
    });
    let (Some((base, descriptor)), None) = (found.next(), found.next()) else {
        return Ok(None);
    };
    let u32_at = |at: usize| {
        u64::from(u32::from_le_bytes(
            descriptor[at..at + 4].try_into().expect("4 bytes"),
        ))
    };
    let (sector, len) = (u32_at(0x14), u32_at(0x18));
    let start = base + sector * XDVDFS_SECTOR as u64; // u32 * 2048 + a base below 1 GiB: no overflow
    if len == 0 || len > MAX_ROOT || start + len > size {
        return Ok(None);
    }
    let mut root = vec![0; len as usize];
    if src.fill_at(start, &mut root)? < root.len() {
        return Ok(None);
    }
    Ok(Some(root))
}

/// Whether the root directory's records name `name` (lowercase), case-insensitively: a linear scan
/// of the records (the 14-byte header, the name, 4-byte alignment, 0xff padding to the next sector),
/// never following the tree's pointers.
fn root_names(root: &[u8], name: &str) -> bool {
    let mut at = 0;
    while at + XDVDFS_RECORD <= root.len() {
        let sector_end = (at / XDVDFS_SECTOR + 1) * XDVDFS_SECTOR;
        // 0xffff as the left subtree is the padding to the sector's end; no record crosses one.
        if root[at] == 0xff && root[at + 1] == 0xff || at + XDVDFS_RECORD > sector_end {
            at = sector_end;
            continue;
        }
        let name_end = at + XDVDFS_RECORD + usize::from(root[at + 13]);
        if name_end > sector_end.min(root.len()) {
            at = sector_end;
            continue;
        }
        if root[at + XDVDFS_RECORD..name_end].eq_ignore_ascii_case(name.as_bytes()) {
            return true;
        }
        at = name_end.next_multiple_of(4);
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fixture::{xdvdfs_descriptor, xdvdfs_root as root};
    use crate::{Decided, Group, Systems};
    use std::io::Cursor;

    /// A source of `size` bytes, zero but for `pieces`, that records every read (offset, length
    /// asked) so a test can hold the matcher to its caps.
    struct Sparse {
        size: u64,
        pieces: Vec<(u64, Vec<u8>)>,
        pos: u64,
        reads: Vec<(u64, usize)>,
    }

    impl Sparse {
        fn new(size: u64) -> Sparse {
            Sparse {
                size,
                pieces: Vec::new(),
                pos: 0,
                reads: Vec::new(),
            }
        }

        fn put(mut self, at: u64, bytes: &[u8]) -> Sparse {
            self.pieces.push((at, bytes.to_vec()));
            self
        }
    }

    impl Read for Sparse {
        fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
            self.reads.push((self.pos, buf.len()));
            if self.pos >= self.size {
                return Ok(0);
            }
            let n = (buf.len() as u64).min(self.size - self.pos) as usize;
            let out = &mut buf[..n];
            out.fill(0);
            let end = self.pos + n as u64;
            for (at, bytes) in &self.pieces {
                let from = (*at).max(self.pos);
                let to = (at + bytes.len() as u64).min(end);
                if from < to {
                    out[(from - self.pos) as usize..(to - self.pos) as usize]
                        .copy_from_slice(&bytes[(from - at) as usize..(to - at) as usize]);
                }
            }
            self.pos += n as u64;
            Ok(n)
        }
    }

    impl Seek for Sparse {
        fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
            self.pos = match to {
                SeekFrom::Start(p) => p,
                SeekFrom::End(d) => self.size.saturating_add_signed(d),
                SeekFrom::Current(d) => self.pos.saturating_add_signed(d),
            };
            Ok(self.pos)
        }
    }

    fn image() -> Systems {
        Systems::parse(include_str!(
            "../../../image/rootfs/usr/share/ruyaos/systems.toml"
        ))
        .unwrap()
    }

    /// The group a loose disc image `Game.iso` with these bytes gets.
    fn iso<'a>(s: &'a Systems, src: &mut dyn ReadAt) -> crate::Signed<'a> {
        s.group_signed("Game.iso", "Game.iso", src).unwrap()
    }

    fn signed_as(s: &Systems, src: &mut dyn ReadAt, id: &str) {
        let got = iso(s, src);
        assert_eq!(
            (got.group, got.by, got.conflict.as_slice()),
            (Group::System(id), Decided::Signature, &[][..]),
            "{id}"
        );
    }

    /// No signature holds: a loose disc image is not a game (ADR-048 A20 point 3).
    fn unsigned(s: &Systems, src: &mut dyn ReadAt, why: &str) {
        let got = iso(s, src);
        assert_eq!(
            (got.group, got.by, got.conflict.as_slice()),
            (Group::NotAGame, Decided::Extension, &[][..]),
            "{why}"
        );
    }

    fn conflict(s: &Systems, src: &mut dyn ReadAt, ids: &[&str]) {
        let got = iso(s, src);
        assert_eq!(
            (got.group, got.by, got.conflict.as_slice()),
            (Group::NeedsSystem, Decided::Extension, ids),
        );
    }

    fn file(len: usize, pieces: &[(usize, &[u8])]) -> Cursor<Vec<u8>> {
        let mut bytes = vec![0; len];
        for (at, piece) in pieces {
            bytes[*at..*at + piece.len()].copy_from_slice(piece);
        }
        Cursor::new(bytes)
    }

    // GameCube and Wii: the disc header (boot.bin) carries a magic word, big-endian: 0xc2339f3d at
    // 0x1c on a GameCube disc, 0x5d1c9ea3 at 0x18 on a Wii disc. Sources: "Yet Another GameCube
    // Documentation" (YAGCD), section 13 "Disc header" (0x001c: DVD magic word 0xc2339f3d), and
    // WiiBrew, "Wii disc", Header (0x18: Wii magic word 0x5d1c9ea3; 0x1c: GameCube magic word).
    const GC: (usize, &[u8]) = (0x1c, &[0xc2, 0x33, 0x9f, 0x3d]);
    const WII: (usize, &[u8]) = (0x18, &[0x5d, 0x1c, 0x9e, 0xa3]);

    #[test]
    fn a_gamecube_or_wii_header_names_its_system_and_both_are_a_conflict() {
        let s = image();
        signed_as(&s, &mut file(0x440, &[GC]), "gamecube");
        signed_as(&s, &mut file(0x440, &[WII]), "wii");
        conflict(&s, &mut file(0x440, &[GC, WII]), &["gamecube", "wii"]);
        unsigned(&s, &mut file(0x440, &[]), "no magic");
        // Truncated: the magic word's last byte is missing.
        let mut cut = file(0x440, &[GC]).into_inner();
        cut.truncate(0x1f);
        unsigned(&s, &mut Cursor::new(cut), "truncated gamecube header");
        unsigned(&s, &mut Cursor::new(Vec::new()), "empty file");
    }

    // Sega Saturn: the System ID at the start of the disc's system area (logical sector 0) begins
    // with the hardware identifier "SEGA SEGASATURN " (16 bytes). Source: Sega, "Disc Format
    // Standards Specification Sheet" (ST-040-R4-051795), System ID, "Hardware Identifier".
    // The framings: ECMA-130 (CD-ROM), section 14: a raw 2352-byte sector starts with the 12-byte sync
    // 00 ff*10 00 and a 4-byte header whose last byte is the mode; Mode 1 user data follows at 16;
    // Mode 2 Form 1 (CD-ROM XA, the "System Description CD-ROM XA") has an 8-byte subheader first,
    // so its data is at 24.
    const SATURN: &[u8] = b"SEGA SEGASATURN ";

    fn raw(mode: u8, data_at: usize, payload: &[u8]) -> Cursor<Vec<u8>> {
        let mut header = CD_SYNC.to_vec();
        header.extend([0x00, 0x02, 0x00, mode]);
        file(2352 * 2, &[(0, &header), (data_at, payload)])
    }

    #[test]
    fn a_saturn_system_id_is_found_in_each_cd_framing() {
        let s = image();
        signed_as(&s, &mut file(4096, &[(0, SATURN)]), "saturn");
        signed_as(&s, &mut raw(1, 16, SATURN), "saturn");
        signed_as(&s, &mut raw(2, 24, SATURN), "saturn");
        // A raw sector's mode must match its framing, and its sync must be there.
        unsigned(&s, &mut raw(2, 16, SATURN), "mode 2 with mode 1 data");
        unsigned(&s, &mut raw(1, 24, SATURN), "mode 1 with mode 2 data");
        let mut broken = raw(1, 16, SATURN).into_inner();
        broken[5] = 0;
        unsigned(&s, &mut Cursor::new(broken), "no sync");
        // Truncated inside the identifier.
        let mut cut = file(4096, &[(0, SATURN)]).into_inner();
        cut.truncate(SATURN.len() - 1);
        unsigned(&s, &mut Cursor::new(cut), "truncated saturn header");
    }

    // Xbox and Xbox 360: the game partition is an XDVDFS file system. Source: xboxdevwiki, "XDVDFS":
    // the volume descriptor at sector 32 (0x10000) starts with "MICROSOFT*XBOX*MEDIA", its root
    // directory table's sector (u32 LE) at 0x14 and size (u32 LE) at 0x18; a directory entry is
    // left and right subtree offsets (u16 LE), start sector and size (u32 LE), attributes and name
    // length (u8), the name, padded to 4 bytes, no entry across a sector, 0xff to the sector's end.
    // An Xbox game boots default.xbe (xboxdevwiki, "Xbe"), an Xbox 360 game default.xex (Free60,
    // "XEX"). The partition bases (0 for an xiso, XGD1/XGD2/XGD3 of a full disc image) are A18
    // point 3's fixed list.

    /// An image with an xdvdfs partition at `base` whose root (at `sector`) is `dir`; the source
    /// ends right after the root.
    fn xdvdfs(base: u64, sector: u32, dir: &[u8]) -> Sparse {
        xdvdfs_sized(base, sector, dir.len() as u32, dir)
    }

    fn xdvdfs_sized(base: u64, sector: u32, root_len: u32, dir: &[u8]) -> Sparse {
        let descriptor = xdvdfs_descriptor(sector, root_len);
        let start = base + u64::from(sector) * 2048;
        Sparse::new(start + dir.len() as u64)
            .put(base + XDVDFS_DESCRIPTOR, &descriptor)
            .put(start, dir)
    }

    #[test]
    fn an_xdvdfs_root_names_xbox_or_xbox360_at_every_base() {
        let s = image();
        let xbe = root(&[&["Media", "DEFAULT.XBE", "music"]]);
        let xex = root(&[&["default.xex"]]);
        for base in XDVDFS_BASES {
            // The owner's xiso has its root at sector 0x108.
            signed_as(&s, &mut xdvdfs(base, 0x108, &xbe), "xbox");
            signed_as(&s, &mut xdvdfs(base, 0x108, &xex), "xbox360");
        }
        // A name past the first sector's padding is found; one inside another name is not.
        let later = root(&[&["a", "b"], &["Default.Xbe"]]);
        signed_as(&s, &mut xdvdfs(0, 0x108, &later), "xbox");
        unsigned(
            &s,
            &mut xdvdfs(0, 0x108, &root(&[&["default.xbe.bak", "xdefault.xbe"]])),
            "no exact name",
        );
        // Both executables: a conflict.
        let both = root(&[&["default.xbe", "default.xex"]]);
        conflict(&s, &mut xdvdfs(0, 0x108, &both), &["xbox", "xbox360"]);
    }

    #[test]
    fn an_xdvdfs_image_that_breaks_a_bound_matches_nothing() {
        let s = image();
        let xbe = root(&[&["default.xbe"]]);
        // The magic at two bases.
        let two = xdvdfs(0, 0x108, &xbe).put(0x0208_0000 + XDVDFS_DESCRIPTOR, XDVDFS_MAGIC);
        let mut two = Sparse {
            size: 0x0208_0000 + 0x20000,
            ..two
        };
        unsigned(&s, &mut two, "magic at two bases");
        // A root over 64 KiB, a root past the end, an empty root, a cut descriptor.
        let xbe_sector: &[&str] = &["default.xbe"];
        let big = root(&[xbe_sector; 33]);
        assert!(big.len() as u64 > MAX_ROOT);
        unsigned(&s, &mut xdvdfs(0, 0x108, &big), "root over 64 KiB");
        let mut past = xdvdfs(0, 0x108, &xbe);
        past.size -= 1;
        unsigned(&s, &mut past, "root past the end");
        unsigned(&s, &mut xdvdfs_sized(0, 0x108, 0, &xbe), "empty root");
        let mut cut = xdvdfs(0, 0x108, &xbe);
        cut.size = XDVDFS_DESCRIPTOR + XDVDFS_WINDOW - 1;
        unsigned(&s, &mut cut, "truncated descriptor");
        // A root of exactly 64 KiB is read, once, into one buffer.
        let x_sector: &[&str] = &["x"];
        let mut full = root(&[x_sector; 31]);
        full.extend(root(&[xbe_sector]));
        assert_eq!(full.len() as u64, MAX_ROOT);
        let mut at_cap = xdvdfs(0, 0x108, &full);
        signed_as(&s, &mut at_cap, "xbox");
        assert_eq!(
            at_cap
                .reads
                .iter()
                .filter(|r| r.1 as u64 > MAX_READ)
                .count(),
            1
        );
    }

    #[test]
    fn only_a_disc_image_that_needs_a_system_is_read() {
        let s = image();
        for name in ["Game.gcm", "Game.pbp", "Game.txt", "Game.nes"] {
            let mut src = Sparse::new(0x440).put(0x18, WII.1);
            let got = s.group_signed(name, name, &mut src).unwrap();
            assert_eq!(
                (got.group, got.by),
                (s.group(name, name), Decided::Extension),
                "{name}"
            );
            assert!(src.reads.is_empty(), "{name}: {:?}", src.reads);
        }
        // A cue set whose primary is a bin is a disc image: its signature decides.
        let mut src = file(4096, &[(0, SATURN)]);
        let got = s
            .group_signed("Game.cue", "Game (Track 1).bin", &mut src)
            .unwrap();
        assert_eq!(
            (got.group, got.by),
            (Group::System("saturn"), Decided::Signature)
        );
        assert_eq!(Decided::Signature.as_str(), "signature");
        assert_eq!(Decided::Extension.as_str(), "extension");
    }

    /// ADR-048 A20 point 3's table: `md` needs a signature (megadrive's `SEGA` at 0x100), the
    /// disc images bin, iso and chd, and a Saturn row; nes signs nothing.
    fn a20_table() -> Systems {
        Systems::parse(
            "disc_images = [\"bin\", \"iso\", \"chd\"]
signed_extensions = [\"md\"]
[[system]]
id = \"megadrive\"
name = \"M\"
libretro = \"L\"
extensions = [\"md\", \"gen\"]
[[system.signature]]
media = \"file\"
match = [{ offset = 256, hex = \"53454741\" }]
[[system]]
id = \"saturn\"
name = \"S\"
libretro = \"L\"
[[system.signature]]
media = \"cd\"
match = [{ sector = 0, at = 0, text = \"SEGA SEGASATURN \" }]
[[system]]
id = \"nes\"
name = \"N\"
libretro = \"L\"
extensions = [\"nes\"]
",
        )
        .unwrap()
    }

    /// `(group, by, conflict)` of a loose file or a set (`first`, `primary`) over `src`.
    fn decided<'a>(
        s: &'a Systems,
        first: &str,
        primary: &str,
        src: &mut dyn ReadAt,
    ) -> (Group<'a>, Decided, Vec<&'a str>) {
        let got = s.group_signed(first, primary, src).unwrap();
        (got.group, got.by, got.conflict)
    }

    const MD: (u64, &[u8]) = (0x100, b"SEGA");

    /// ADR-048 A20 point 3: an Unchecked file is the one candidate whose signature holds; a
    /// `signed_extensions` file's candidates are the systems that list it (a Saturn id does not
    /// make a `.md` a game), a disc image's every signed system; several are a conflict; none is
    /// not a game. `group_signed` never returns Unchecked.
    #[test]
    fn an_unchecked_file_is_its_one_candidate_or_not_a_game() {
        let s = a20_table();
        let sig = (Group::System("megadrive"), Decided::Signature, vec![]);
        let none = (Group::NotAGame, Decided::Extension, vec![]);
        let md = || Sparse::new(0x200).put(MD.0, MD.1);
        assert_eq!(decided(&s, "Sonic.md", "Sonic.md", &mut md()), sig);
        assert_eq!(
            decided(&s, "notes.md", "notes.md", &mut Sparse::new(0x200)),
            none
        );
        let saturn_only = || Sparse::new(0x200).put(0, SATURN);
        assert_eq!(decided(&s, "x.md", "x.md", &mut saturn_only()), none);
        // A disc image: every signed system is a candidate.
        assert_eq!(decided(&s, "Sonic.bin", "Sonic.bin", &mut md()), sig);
        assert_eq!(
            decided(&s, "Both.bin", "Both.bin", &mut md().put(0, SATURN)),
            (
                Group::NeedsSystem,
                Decided::Extension,
                vec!["megadrive", "saturn"]
            )
        );
        assert_eq!(
            decided(&s, "boot.img", "boot.img", &mut md()),
            (Group::NotAGame, Decided::Extension, vec![]),
            "img is no disc image of this table"
        );
        assert_eq!(
            decided(&s, "Linux.iso", "Linux.iso", &mut Sparse::new(0x9000)),
            none
        );
        // A truncated or empty file holds nothing.
        assert_eq!(
            decided(
                &s,
                "Cut.md",
                "Cut.md",
                &mut Sparse::new(0x102).put(0x100, b"SE")
            ),
            none
        );
        assert_eq!(
            decided(&s, "Empty.iso", "Empty.iso", &mut Sparse::new(0)),
            none
        );
    }

    /// ADR-048 A20 points 3 and 4: a `.chd` no signature names needs a system only when it starts
    /// with `MComprHD` (MAME chd.h); with no candidate at all it is read for those 8 bytes alone,
    /// and any other disc image of no candidate is not read.
    #[test]
    fn a_chd_container_needs_a_system_and_other_unsigned_chds_are_no_game() {
        let s = a20_table();
        let chd = |len| Sparse::new(len).put(0, crate::CHD_MAGIC);
        let needs = (Group::NeedsSystem, Decided::Extension, vec![]);
        let none = (Group::NotAGame, Decided::Extension, vec![]);
        assert_eq!(decided(&s, "Game.chd", "Game.chd", &mut chd(1024)), needs);
        assert_eq!(decided(&s, "Game.CHD", "Game.CHD", &mut chd(1024)), needs);
        assert_eq!(
            decided(&s, "Game.chd", "Game.chd", &mut Sparse::new(1024)),
            none
        );
        assert_eq!(
            decided(&s, "Game.chd", "Game.chd", &mut chd(7)),
            none,
            "cut short"
        );
        // The magic makes only a .chd a container.
        assert_eq!(decided(&s, "Game.iso", "Game.iso", &mut chd(1024)), none);
        // A table that signs nothing: a disc image is not read, a chd is read for 8 bytes.
        let bare = Systems::parse(
            "disc_images = [\"iso\", \"chd\"]\n[[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\n",
        )
        .unwrap();
        let mut iso = Sparse::new(1024);
        assert_eq!(decided(&bare, "Game.iso", "Game.iso", &mut iso), none);
        assert!(iso.reads.is_empty(), "{:?}", iso.reads);
        let mut container = chd(1024);
        assert_eq!(
            decided(&bare, "Game.chd", "Game.chd", &mut container),
            needs
        );
        assert_eq!(container.reads, [(0, 8)]);
    }

    /// ADR-048 A20 point 3: a set is always a game. Its primary is signed when the set needs a
    /// system and the primary's extension needs a signature; when nothing holds it keeps its
    /// names' group. A set whose primary's extension names one system is not read.
    #[test]
    fn a_set_is_signed_when_it_needs_a_system_and_never_no_game() {
        let s = a20_table();
        assert_eq!(
            decided(&s, "Game.cue", "Game (Track 1).bin", &mut Sparse::new(4096)),
            (Group::NeedsSystem, Decided::Extension, vec![])
        );
        assert_eq!(
            decided(
                &s,
                "Game.cue",
                "Game (Track 1).bin",
                &mut Sparse::new(4096).put(0, SATURN)
            ),
            (Group::System("saturn"), Decided::Signature, vec![])
        );
        let mut md = Sparse::new(0x200);
        assert_eq!(
            decided(&s, "Sonic.m3u", "Sonic (Disc 1).md", &mut md),
            (Group::System("megadrive"), Decided::Extension, vec![])
        );
        assert!(md.reads.is_empty(), "{:?}", md.reads);
        // An unsigned set's primary of no known kind is still a game.
        assert_eq!(
            decided(&s, "Game.cue", "Game.txt", &mut Sparse::new(16)),
            (Group::NeedsSystem, Decided::Extension, vec![])
        );
    }

    /// ADR-048 A20 point 10, the owner's live USB stick over the image's table: the boot tree
    /// (isolinux.bin, kernel.img, pxeboot.img, efi/boot.img) and a Linux live ISO hold no
    /// signature, so none is a game; the real-shaped games of four systems are theirs, and a CHD
    /// container needs a system.
    #[test]
    fn the_boot_tree_is_no_game_and_real_games_are_their_systems() {
        use crate::fixture::*;
        let s = image();
        for (name, bytes) in [
            ("isolinux.bin", isolinux_bin()),
            ("kernel.img", kernel_img()),
            ("pxeboot.img", pxeboot_img()),
            ("boot.img", efi_boot_img()),
            ("Fedora-Live.iso", linux_iso()),
        ] {
            let got = s.group_signed(name, name, &mut Cursor::new(bytes)).unwrap();
            assert_eq!(
                (got.group, got.by),
                (Group::NotAGame, Decided::Extension),
                "{name}"
            );
        }
        for (first, primary, bytes, want) in [
            (
                "Zelda.nes",
                "Zelda.nes",
                nes_rom("zelda"),
                Group::System("nes"),
            ),
            (
                "Advance.gba",
                "Advance.gba",
                gba_rom("ADVANCE"),
                Group::System("gba"),
            ),
            (
                "Panzer.cue",
                "Panzer (Track 1).bin",
                saturn_disc("panzer"),
                Group::System("saturn"),
            ),
            (
                "Cube.iso",
                "Cube.iso",
                gamecube_disc("cube"),
                Group::System("gamecube"),
            ),
            (
                "Halo.iso",
                "Halo.iso",
                xiso(&["default.xbe"]),
                Group::System("xbox"),
            ),
            (
                "Ps2.chd",
                "Ps2.chd",
                chd_container("ps2"),
                Group::NeedsSystem,
            ),
        ] {
            let got = s
                .group_signed(first, primary, &mut Cursor::new(bytes))
                .unwrap();
            assert_eq!(got.group, want, "{first}");
        }
    }

    /// The image's table: exactly the five signed systems of RUY-1886, under the limits.
    #[test]
    fn the_image_table_signs_five_systems_under_the_limits() {
        let s = image();
        let signed: Vec<&str> = s
            .signatures
            .signed
            .iter()
            .map(|(n, _)| s.list()[*n].id.as_str())
            .collect();
        assert_eq!(signed, ["saturn", "gamecube", "wii", "xbox", "xbox360"]);
        // The cost of one disc image: one read of 40 bytes at 0 (the GameCube and Wii words, the
        // Saturn identifier in its three framings) and one 28-byte descriptor read per xdvdfs base.
        let windows = s.signatures.windows();
        assert_eq!(windows.len(), 5, "{windows:?}");
        assert_eq!(windows[0], Window { start: 0, len: 40 });
        assert!(windows
            .iter()
            .all(|w| w.len <= MAX_READ && w.end() <= READ_LIMIT));
    }

    /// A one-system table with these signature blocks (TOML, each a `[[system.signature]]` body).
    fn table(blocks: &[&str]) -> Result<Systems, String> {
        two_tables(blocks, &[])
    }

    fn two_tables(a: &[&str], b: &[&str]) -> Result<Systems, String> {
        let mut text = String::from("disc_images = [\"iso\"]\n");
        for (id, blocks) in [("a", a), ("b", b)] {
            text.push_str(&format!(
                "[[system]]\nid = \"{id}\"\nname = \"N\"\nlibretro = \"L\"\n"
            ));
            for block in blocks {
                text.push_str(&format!("[[system.signature]]\n{block}\n"));
            }
        }
        Systems::parse(&text)
    }

    fn refused(blocks: &[&str], why: &str) {
        let err = table(blocks).unwrap_err();
        assert!(err.contains(why), "{blocks:?}: {err}");
    }

    #[test]
    fn each_parse_limit_is_refused() {
        // The good forms first.
        assert!(table(&["media = \"file\"\nmatch = [{ offset = 0, hex = \"00ff\" }]"]).is_ok());
        assert!(
            table(&["media = \"cd\"\nmatch = [{ sector = 16, at = 1, text = \"CD001\" }]"]).is_ok()
        );
        assert!(table(&["media = \"xdvdfs\"\nroot_file = \"default.xbe\""]).is_ok());
        let file = |m: &str| format!("media = \"file\"\nmatch = [{m}]");
        // hex lowercase and even; text printable ASCII; 1-32 bytes.
        refused(
            &[&file("{ offset = 0, hex = \"C2\" }")],
            "not lowercase even-length hex",
        );
        refused(
            &[&file("{ offset = 0, hex = \"c23\" }")],
            "not lowercase even-length hex",
        );
        refused(
            &[&file("{ offset = 0, hex = \"zz\" }")],
            "not lowercase even-length hex",
        );
        refused(&[&file("{ offset = 0, hex = \"\" }")], "0 bytes");
        refused(
            &[&file(&format!(
                "{{ offset = 0, hex = \"{}\" }}",
                "ab".repeat(33)
            ))],
            "33 bytes",
        );
        assert!(table(&[&file(&format!(
            "{{ offset = 0, hex = \"{}\" }}",
            "ab".repeat(32)
        ))])
        .is_ok());
        let cd = |m: &str| format!("media = \"cd\"\nmatch = [{m}]");
        refused(
            &[&cd("{ sector = 0, at = 0, text = \"a\\u0007b\" }")],
            "not printable ASCII",
        );
        refused(
            &[&cd("{ sector = 0, at = 0, text = \"\u{e9}\" }")],
            "not printable ASCII",
        );
        refused(
            &[&cd(&format!(
                "{{ sector = 0, at = 0, text = \"{}\" }}",
                "x".repeat(33)
            ))],
            "33 bytes",
        );
        refused(
            &[&cd("{ sector = 0, at = 0, text = \"a\", hex = \"00\" }")],
            "exactly one of hex and text",
        );
        refused(
            &[&cd("{ sector = 0, at = 2047, text = \"ab\" }")],
            "past the sector",
        );
        // 1-4 matches, at most 4 blocks.
        let m = "{ offset = 0, hex = \"00\" }";
        refused(&["media = \"file\"\nmatch = []"], "0 matches");
        refused(&[&file(&[m; 5].join(", "))], "5 matches");
        let block = |n: u64| file(&format!("{{ offset = {}, hex = \"00\" }}", n * 100));
        let five: Vec<String> = (0..5).map(block).collect();
        let five: Vec<&str> = five.iter().map(String::as_str).collect();
        refused(&five, "5 signature blocks");
        assert!(table(&five[..4]).is_ok());
        // Every read ends below 1 GiB, an overflow included.
        refused(
            &[&file("{ offset = 0x3fffffff, hex = \"0000\" }")],
            "past 1073741824",
        );
        assert!(table(&[&file("{ offset = 0x3ffffffe, hex = \"0000\" }")]).is_ok());
        // 456530 * 2352 is past 1 GiB, 456530 * 2048 is not: the raw framings count.
        refused(
            &[&cd("{ sector = 456530, at = 0, text = \"x\" }")],
            "past 1073741824",
        );
        refused(
            &[&cd(
                "{ sector = 9223372036854775807, at = 0, text = \"x\" }",
            )],
            "past 1073741824",
        );
        // At most 16 merged reads of at most 64 bytes for the whole table.
        let spread = |from: u64, n: u64| -> Vec<String> {
            (0..n)
                .map(|b| {
                    let ms: Vec<String> = (0..4)
                        .map(|i| {
                            format!("{{ offset = {}, hex = \"00\" }}", (from + b * 4 + i) * 100)
                        })
                        .collect();
                    file(&ms.join(", "))
                })
                .collect()
        };
        let sixteen = spread(0, 4);
        let sixteen: Vec<&str> = sixteen.iter().map(String::as_str).collect();
        assert_eq!(table(&sixteen).unwrap().signatures.windows().len(), 16);
        let one_more = file("{ offset = 99999, hex = \"00\" }");
        let err = two_tables(&sixteen, &[&one_more]).unwrap_err();
        assert!(err.contains("17 windows, more than 16"), "{err}");
        // Adjacent windows merge: 32 + 32 bytes is one read of 64, a third adjacent one is 96.
        let wide = |at: u64| format!("{{ offset = {at}, hex = \"{}\" }}", "ab".repeat(32));
        assert!(table(&[&file(&[wide(0), wide(32)].join(", "))]).is_ok());
        refused(
            &[&file(&[wide(0), wide(32), wide(64)].join(", "))],
            "96 bytes at 0x0 in one window",
        );
        // Two systems may not carry the same block (a root_file in another case is the same one).
        let err = two_tables(&[&file(m)], &[&file(m)]).unwrap_err();
        assert!(
            err.contains("systems a and b carry the same signature"),
            "{err}"
        );
        let err = two_tables(
            &["media = \"xdvdfs\"\nroot_file = \"default.xbe\""],
            &["media = \"xdvdfs\"\nroot_file = \"DEFAULT.XBE\""],
        )
        .unwrap_err();
        assert!(err.contains("same signature"), "{err}");
        // The grammar of each media.
        refused(
            &[&file("{ sector = 0, at = 0, hex = \"00\" }")],
            "{offset, hex} only",
        );
        refused(
            &[&file("{ offset = 0, text = \"x\" }")],
            "{offset, hex} only",
        );
        refused(
            &[&cd("{ offset = 0, hex = \"00\" }")],
            "{sector, at, text|hex} only",
        );
        refused(
            &[&cd("{ sector = 0, hex = \"00\" }")],
            "{sector, at, text|hex} only",
        );
        refused(&["media = \"xdvdfs\""], "has no root_file");
        refused(
            &["media = \"xdvdfs\"\nroot_file = \"a\"\nmatch = [{ offset = 0, hex = \"00\" }]"],
            "no match",
        );
        refused(
            &["media = \"file\"\nroot_file = \"a\"\nmatch = [{ offset = 0, hex = \"00\" }]"],
            "has no root_file",
        );
        refused(&["media = \"xdvdfs\"\nroot_file = \"\""], "not 1-32 bytes");
        refused(
            &["media = \"xdvdfs\"\nroot_file = \"a/b\""],
            "without a slash",
        );
        refused(
            &["media = \"iso9660\"\nroot_file = \"a\""],
            "unknown variant",
        );
        refused(
            &["media = \"file\"\nmatch = [{ offset = 0, hex = \"00\" }]\nmask = \"ff\""],
            "unknown field",
        );
        refused(
            &[&file("{ offset = 0, hex = \"00\", mask = \"ff\" }")],
            "unknown field",
        );
    }

    /// A small xorshift generator: the fuzz test needs no crate.
    struct Rng(u64);

    impl Rng {
        fn next(&mut self) -> u64 {
            self.0 ^= self.0 << 13;
            self.0 ^= self.0 >> 7;
            self.0 ^= self.0 << 17;
            self.0
        }

        fn bytes(&mut self, n: usize) -> Vec<u8> {
            (0..n).map(|_| self.next() as u8).collect()
        }
    }

    /// Random headers, random descriptors and random 64 KiB roots never panic, and the reads stay
    /// inside the table's windows plus one root of at most 64 KiB.
    #[test]
    fn random_images_never_panic_or_read_past_the_caps() {
        let s = image();
        let windows = s.signatures.windows().to_vec();
        let mut rng = Rng(0x9e37_79b9_7f4a_7c15);
        let mut roots_read = 0;
        for round in 0..400 {
            let base = XDVDFS_BASES[round % 4];
            let mut src = Sparse::new(rng.next() % (base + 0x40000))
                .put(0, &rng.bytes(64))
                .put(2352, &rng.bytes(64));
            if round.is_multiple_of(2) {
                // A descriptor with the magic, a random root position and size, a random root.
                let mut descriptor = XDVDFS_MAGIC.to_vec();
                let sector = if rng.next().is_multiple_of(2) {
                    0x108
                } else {
                    rng.next() as u32
                };
                // The cap, a size under it, any u32.
                let len = match rng.next() % 3 {
                    0 => MAX_ROOT as u32,
                    1 => (rng.next() % (MAX_ROOT + 1)) as u32,
                    _ => rng.next() as u32,
                };
                descriptor.extend(sector.to_le_bytes());
                descriptor.extend(len.to_le_bytes());
                let start = base + 0x108 * 2048;
                src = src
                    .put(base + XDVDFS_DESCRIPTOR, &descriptor)
                    .put(start, &rng.bytes(MAX_ROOT as usize));
                // The image ends anywhere from the root's start to half a root past the cap, so
                // many roots run past its end.
                src.size = start + rng.next() % (MAX_ROOT * 3 / 2);
            } else {
                src = src.put(base + XDVDFS_DESCRIPTOR, &rng.bytes(32));
            }
            let _ = s.group_signed("Game.iso", "Game.iso", &mut src).unwrap();
            let mut roots = 0;
            for (at, len) in &src.reads {
                let len = *len as u64;
                if windows.iter().any(|w| w.start == *at && len <= w.len) {
                    continue;
                }
                roots += 1;
                assert!(
                    len <= MAX_ROOT && at + len <= src.size,
                    "round {round}: read {len} at {at:#x}"
                );
            }
            assert!(roots <= 1, "round {round}: {:?}", src.reads);
            assert!(
                src.reads.len() <= MAX_READS + 1,
                "round {round}: {:?}",
                src.reads
            );
            roots_read += roots;
        }
        // The random descriptors did reach the root scan, 64 KiB roots of random records included.
        assert!(roots_read >= 10, "{roots_read}");
    }

    /// RUY-1899: the lazy source opens only when the matcher reads it: a cartridge, a set's track
    /// of a system or a disc image of a table without blocks never opens; a disc image opens once;
    /// an open that fails is the matcher's error and is not tried again.
    #[test]
    fn open_on_read_opens_only_what_the_matcher_reads() {
        let s = image();
        let opens = std::cell::Cell::new(0);
        let open = || {
            opens.set(opens.get() + 1);
            Ok(Cursor::new(crate::fixture::xiso(&["default.xbe"])))
        };
        let mut src = OpenOnRead::new(open);
        let got = s.group_signed("Game.nes", "Game.nes", &mut src).unwrap();
        assert_eq!(got.group, Group::System("nes"));
        assert!(!src.opened());
        let mut src = OpenOnRead::new(open);
        assert_eq!(
            s.group_signed("Game.iso", "Game.iso", &mut src)
                .unwrap()
                .group,
            Group::System("xbox"),
            "the fixture's xiso is an Xbox disc"
        );
        assert!(src.opened());
        assert_eq!(opens.get(), 1, "one open for all the reads of one file");
        let bare = Systems::parse(
            "disc_images = [\"iso\"]\n[[system]]\nid = \"psx\"\nname = \"P\"\nlibretro = \"L\"\n",
        )
        .unwrap();
        let mut src = OpenOnRead::new(open);
        let _ = bare.group_signed("Game.iso", "Game.iso", &mut src).unwrap();
        assert!(!src.opened(), "no blocks: nothing to read");
        let tries = std::cell::Cell::new(0);
        let mut failing = OpenOnRead::new(|| -> io::Result<Cursor<Vec<u8>>> {
            tries.set(tries.get() + 1);
            Err(io::ErrorKind::PermissionDenied.into())
        });
        let err = s
            .group_signed("Game.iso", "Game.iso", &mut failing)
            .unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::PermissionDenied);
        assert!(failing.size().is_err(), "a failed open stays failed");
        assert_eq!(tries.get(), 1);
    }
}
