//! Disc images by signature (ADR-048 A18 and A19): the `[[system.signature]]` blocks of
//! systems.toml, their parse limits (A18 point 4, A19 point 1) and the bounded matcher behind
//! [`crate::Systems::group_signed`].
//!
//! A block is `media = "file" | "cd" | "xdvdfs" | "iso9660"` with `match = [...]` (1-4 items, all
//! must hold), for xdvdfs `root_file = "<name>"`, or for iso9660 `system_id` and one of
//! `root_file` and `boot_key`:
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
//!
//! [[system.signature]]
//! media = "iso9660"                                # the volume's system identifier, and
//! system_id = "PLAYSTATION"
//! boot_key = "BOOT2"                               # a key of the root's SYSTEM.CNF (or root_file)
//! ```
//!
//! The table is data and the code knows one lookup per media: a `file` match is read at its offset;
//! a `cd` match in cooked 2048-byte sectors, raw 2352-byte Mode 1 sectors (sync and mode byte
//! checked) or raw Mode 2 Form 1 sectors, any one framing holding all of a block's matches; an
//! `xdvdfs` block finds `MICROSOFT*XBOX*MEDIA` at `base + 0x10000` for exactly one base of
//! [`XDVDFS_BASES`] and scans that base's root directory for `root_file`, case-insensitively; an
//! `iso9660` block reads the primary volume descriptor at block 16 in the first framing that has
//! one, and holds when its system identifier is `system_id` and the root names `root_file` (a
//! file, case-insensitive, its version ignored) or SYSTEM.CNF has the key `boot_key`.
//!
//! Bounded: the windows every block may read are expanded and merged at parse time, and a table
//! whose merged windows are more than [`MAX_READS`] reads or one longer than [`MAX_READ`] bytes is
//! refused whole, as is a window that ends past [`READ_LIMIT`]. A match reads those windows only,
//! plus at most one xdvdfs root of at most [`MAX_ROOT`] bytes into one buffer, plus, when the table
//! has an iso9660 block, one iso9660 lookup (at most three reads of sector 16, one root of at most
//! [`MAX_ROOT`] bytes and 2048 bytes of SYSTEM.CNF; every offset and length it takes from the disc
//! is checked against the file and [`READ_LIMIT`]). A file a window does not fit into (truncated)
//! matches nothing there.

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
/// The largest root directory read (xdvdfs, A18 point 4; iso9660, A19 point 3), in bytes.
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
pub(crate) const CD_SYNC: [u8; 12] = [
    0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00,
];
/// A raw CD sector's sync and header (12 sync bytes, 3 address bytes, the mode byte).
const CD_HEADER: u64 = 16;
/// The user data bytes of a data sector: a cd match stays inside them.
const CD_DATA: u64 = 2048;
/// An iso9660 logical block, the only block size the lookup takes (ECMA-119 6.1.2; A19 point 2).
const ISO_BLOCK: usize = 2048;
/// The block that holds the primary volume descriptor (ECMA-119 6.2.1: the descriptors start at
/// logical sector 16).
const ISO_PVD_BLOCK: u64 = 16;
/// The start of a primary volume descriptor: type 1, `CD001`, version 1 (ECMA-119 8.4.1-8.4.3).
const ISO_PVD_MAGIC: &[u8; 7] = b"\x01CD001\x01";
/// Where the system identifier is in the descriptor, and its length (ECMA-119 8.4.5).
const ISO_SYSTEM_ID_AT: usize = 8;
const ISO_SYSTEM_ID_LEN: usize = 32;
/// Where the logical block size (u16 LE) is in the descriptor (ECMA-119 8.4.12).
const ISO_BLOCK_SIZE_AT: usize = 128;
/// Where the root directory record is in the descriptor (ECMA-119 8.4.18).
const ISO_ROOT_RECORD_AT: usize = 156;
/// A directory record's fixed part (ECMA-119 9.1): its length at 0, the extent's block (u32 LE)
/// at 2, the data length (u32 LE) at 10, the flags at 25, the name's length at 32; the name at 33.
const ISO_RECORD: usize = 33;
/// A record's flag that marks a directory (ECMA-119 9.1.6, bit 1).
const ISO_DIRECTORY: u8 = 0x02;
/// The most bytes of SYSTEM.CNF read (A19 point 4).
pub(crate) const MAX_SYSTEM_CNF: u64 = 2048;
/// The longest `boot_key`.
const MAX_BOOT_KEY: usize = 16;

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

/// Where an entry's signature is read (ADR-048 A29 points 2 and 3): the member's name, and the byte
/// its track starts at (a cue's `INDEX 01`; 0 for a file that is no track).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Boot<'a> {
    pub name: &'a str,
    pub at: u64,
}

impl<'a> Boot<'a> {
    /// The file `name` from its first byte.
    pub fn start(name: &'a str) -> Boot<'a> {
        Boot { name, at: 0 }
    }
}

/// `src` from byte `at` on, so that every offset and limit of the table (A18 point 4) counts from
/// there. From an `at` at or past its end it is empty, and matches nothing.
pub(crate) struct FromByte<'a> {
    pub(crate) src: &'a mut dyn ReadAt,
    pub(crate) at: u64,
}

impl ReadAt for FromByte<'_> {
    fn size(&mut self) -> io::Result<u64> {
        Ok(self.src.size()?.saturating_sub(self.at))
    }

    fn fill_at(&mut self, offset: u64, buf: &mut [u8]) -> io::Result<usize> {
        match self.at.checked_add(offset) {
            Some(offset) => self.src.fill_at(offset, buf),
            None => Ok(0),
        }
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
#[serde(deny_unknown_fields)] // a block: media, match, root_file, system_id and boot_key only
pub(crate) struct SignatureDoc {
    media: Media,
    #[serde(default, rename = "match")]
    matches: Vec<MatchDoc>,
    #[serde(default)]
    root_file: Option<String>,
    #[serde(default)]
    system_id: Option<String>,
    #[serde(default)]
    boot_key: Option<String>,
}

#[derive(Deserialize, Clone, Copy)]
#[serde(rename_all = "lowercase")]
enum Media {
    File,
    Cd,
    Xdvdfs,
    Iso9660,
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
    /// The primary volume descriptor's system identifier is `system_id` and the root holds the
    /// probe (ADR-048 A19 point 1).
    Iso9660 { system_id: String, probe: IsoProbe },
}

/// What an iso9660 block looks for once the system identifier holds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum IsoProbe {
    /// A file (not a directory) of the root by this name, kept lowercase and compared
    /// case-insensitively, its `;<version>` ignored.
    RootFile(String),
    /// A line of the root's SYSTEM.CNF whose key is this, exactly.
    BootKey(String),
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

/// A `root_file`, lowercase: 1-`MAX_MATCH` bytes of printable ASCII without a slash, nor any of
/// `also` (the xdvdfs and iso9660 rules).
fn root_file(name: &str, also: &[char]) -> Result<String, String> {
    if name.is_empty()
        || name.len() > MAX_MATCH
        || !printable(name)
        || name.contains(['/', '\\'])
        || name.contains(also)
    {
        let also: String = also.iter().map(|c| format!(" or {c}")).collect();
        return Err(format!(
            "root_file {name:?} is not 1-{MAX_MATCH} bytes of printable ASCII without a slash{also}"
        ));
    }
    Ok(name.to_ascii_lowercase())
}

/// One parsed block of system `id`, every A18 point 4 and A19 point 1 rule of a single block
/// checked.
pub(crate) fn block(id: &str, doc: SignatureDoc) -> Result<Block, String> {
    let fail = |why: String| Err(format!("system {id}: a signature {why}"));
    if let Media::Iso9660 = doc.media {
        return iso9660_block(doc).or_else(fail);
    }
    if doc.system_id.is_some() || doc.boot_key.is_some() {
        return fail("of media file, cd or xdvdfs has no system_id or boot_key".into());
    }
    if let Media::Xdvdfs = doc.media {
        if !doc.matches.is_empty() {
            return fail("of media xdvdfs names a root_file, no match".into());
        }
        let Some(name) = doc.root_file else {
            return fail("of media xdvdfs has no root_file".into());
        };
        return root_file(&name, &[]).map(Block::Xdvdfs).or_else(fail);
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

/// An iso9660 block (ADR-048 A19 point 1): no `match`, a `system_id` of 1-32 bytes of printable
/// ASCII with no trailing space, and exactly one of `root_file` (no `;` either) and `boot_key`
/// (`[A-Z0-9_]{1,16}`).
fn iso9660_block(doc: SignatureDoc) -> Result<Block, String> {
    if !doc.matches.is_empty() {
        return Err("of media iso9660 names a system_id, no match".into());
    }
    let Some(system_id) = doc.system_id else {
        return Err("of media iso9660 has no system_id".into());
    };
    if system_id.is_empty()
        || system_id.len() > ISO_SYSTEM_ID_LEN
        || !printable(&system_id)
        || system_id.ends_with(' ')
    {
        return Err(format!(
            "system_id {system_id:?} is not 1-{ISO_SYSTEM_ID_LEN} bytes of printable ASCII without a trailing space"
        ));
    }
    let probe = match (doc.root_file, doc.boot_key) {
        (Some(name), None) => IsoProbe::RootFile(root_file(&name, &[';'])?),
        (None, Some(key)) => {
            if key.is_empty()
                || key.len() > MAX_BOOT_KEY
                || !key
                    .bytes()
                    .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit() || b == b'_')
            {
                return Err(format!(
                    "boot_key {key:?} is not [A-Z0-9_]{{1,{MAX_BOOT_KEY}}}"
                ));
            }
            IsoProbe::BootKey(key)
        }
        _ => return Err("of media iso9660 has not exactly one of root_file and boot_key".into()),
    };
    Ok(Block::Iso9660 { system_id, probe })
}

/// The windows a block reads; `None` for one whose offset overflows. An iso9660 block reads none:
/// its lookup's reads are its own, bounded apart (A19 point 6).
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
        Block::Iso9660 { .. } => Vec::new(),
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

    /// The media of system `system`'s blocks as the file writes them, each once, in its order.
    #[cfg(test)]
    pub(crate) fn media(&self, system: usize) -> Vec<&'static str> {
        let mut media = Vec::new();
        for block in self
            .signed
            .iter()
            .filter(|(s, _)| *s == system)
            .flat_map(|(_, blocks)| blocks)
        {
            let name = match block {
                Block::File(_) => "file",
                Block::Cd(_) => "cd",
                Block::Xdvdfs(_) => "xdvdfs",
                Block::Iso9660 { .. } => "iso9660",
            };
            if !media.contains(&name) {
                media.push(name);
            }
        }
        media
    }

    /// The merged windows the table reads, in file order.
    #[cfg(test)]
    pub(crate) fn windows(&self) -> &[Window] {
        &self.windows
    }

    /// The systems whose signature `src` holds, in the file's order, each with whether a disc
    /// block (cd, xdvdfs, iso9660: the media the image itself is) held, not only a file block: the
    /// table's windows read once each, then at most one xdvdfs root, then, when the table has an
    /// iso9660 block, one iso9660 lookup ([`iso9660`]).
    pub(crate) fn matching(&self, src: &mut dyn ReadAt) -> io::Result<Vec<Held>> {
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
        let iso_blocks: Vec<(&str, &IsoProbe)> = self
            .signed
            .iter()
            .flat_map(|(_, blocks)| blocks)
            .filter_map(|b| match b {
                Block::Iso9660 { system_id, probe } => Some((system_id.as_str(), probe)),
                _ => None,
            })
            .collect();
        let iso = if iso_blocks.is_empty() {
            None
        } else {
            iso9660(&iso_blocks, size, src)?
        };
        let found = Found {
            read: &read,
            xdvdfs_root: root.as_deref(),
            iso: iso.as_ref(),
        };
        Ok(self
            .signed
            .iter()
            .filter_map(|(system, blocks)| {
                let mut held = blocks.iter().filter(|b| found.holds(b)).peekable();
                held.peek()?;
                Some(Held {
                    system: *system,
                    disc: held.any(|b| !matches!(b, Block::File(_))),
                })
            })
            .collect())
    }
}

/// A system whose signature a file holds ([`Table::matching`]).
pub(crate) struct Held {
    /// The system's index.
    pub(crate) system: usize,
    /// True when one of the blocks that held is a disc block, not a file block.
    pub(crate) disc: bool,
}

/// What one file showed the table: the windows' bytes, the xdvdfs root (if one was found) and
/// what the iso9660 lookup found (if the table has an iso9660 block and the file a volume
/// descriptor).
struct Found<'a> {
    read: &'a Bytes,
    xdvdfs_root: Option<&'a [u8]>,
    iso: Option<&'a Iso9660>,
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

impl Found<'_> {
    /// Whether a block holds in what the file showed.
    fn holds(&self, block: &Block) -> bool {
        let read = self.read;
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
            Block::Xdvdfs(name) => self.xdvdfs_root.is_some_and(|root| root_names(root, name)),
            Block::Iso9660 { system_id, probe } => {
                self.iso.is_some_and(|iso| iso.holds(system_id, probe))
            }
        }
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

/// What the iso9660 lookup (ADR-048 A19 points 2-4) found in one file: the primary volume
/// descriptor's system identifier, and, only when a block names that identifier, the root
/// directory (only a well-formed one) and SYSTEM.CNF's first bytes (only when such a block names
/// a `boot_key`).
struct Iso9660 {
    system_id: Vec<u8>,
    root: Option<Vec<u8>>,
    system_cnf: Option<Vec<u8>>,
}

impl Iso9660 {
    /// Whether a block of this system identifier and probe holds.
    fn holds(&self, system_id: &str, probe: &IsoProbe) -> bool {
        self.system_id == system_id.as_bytes()
            && match probe {
                IsoProbe::RootFile(name) => self
                    .root
                    .as_deref()
                    .and_then(|root| root_file_record(root, name.as_bytes()))
                    .is_some(),
                IsoProbe::BootKey(key) => self
                    .system_cnf
                    .as_deref()
                    .is_some_and(|cnf| names_key(cnf, key.as_bytes())),
            }
    }
}

/// The iso9660 lookup of one file for the table's iso9660 `blocks` (system identifier, probe):
/// `None` when no framing has a primary volume descriptor at block 16 or its block size is not
/// 2048. Bounded (A19 point 6): at most three reads of sector 16 into one buffer (a raw framing's
/// read also takes the sector's header, to check its sync and mode), one root of at most
/// [`MAX_ROOT`] bytes (one read cooked, one per sector raw) and one read of at most
/// [`MAX_SYSTEM_CNF`] bytes; every byte read ends at or below both `size` and [`READ_LIMIT`].
/// Nothing from the disc is used as a path or followed: the root is scanned linearly and the
/// lookup never descends into a directory.
fn iso9660(
    blocks: &[(&str, &IsoProbe)],
    size: u64,
    src: &mut dyn ReadAt,
) -> io::Result<Option<Iso9660>> {
    let mut sector = vec![0u8; (FRAMINGS[2].data + CD_DATA) as usize];
    let mut framing = None;
    for f in FRAMINGS {
        let Some(start) = f.header(ISO_PVD_BLOCK) else {
            continue;
        };
        let len = (f.data + CD_DATA) as usize;
        if !within(start, len as u64, size) || src.fill_at(start, &mut sector[..len])? < len {
            continue;
        }
        let header_ok = f
            .mode
            .is_none_or(|mode| sector[..12] == CD_SYNC && sector[15] == mode);
        let data = f.data as usize;
        if header_ok && sector[data..data + ISO_PVD_MAGIC.len()] == ISO_PVD_MAGIC[..] {
            framing = Some(f);
            break;
        }
    }
    let Some(f) = framing else {
        return Ok(None);
    };
    let pvd = &sector[f.data as usize..(f.data + CD_DATA) as usize];
    if u16::from_le_bytes([pvd[ISO_BLOCK_SIZE_AT], pvd[ISO_BLOCK_SIZE_AT + 1]]) as usize
        != ISO_BLOCK
    {
        return Ok(None);
    }
    let system_id = pvd[ISO_SYSTEM_ID_AT..ISO_SYSTEM_ID_AT + ISO_SYSTEM_ID_LEN]
        .trim_ascii_end()
        .to_vec();
    let mut iso = Iso9660 {
        system_id,
        root: None,
        system_cnf: None,
    };
    let ours: Vec<&IsoProbe> = blocks
        .iter()
        .filter(|(id, _)| id.as_bytes() == iso.system_id)
        .map(|(_, probe)| *probe)
        .collect();
    if ours.is_empty() {
        return Ok(Some(iso));
    }
    let root_record = &pvd[ISO_ROOT_RECORD_AT..ISO_ROOT_RECORD_AT + ISO_RECORD];
    let (lba, len) = (u32_le(root_record, 2), u64::from(u32_le(root_record, 10)));
    if len == 0 || len > MAX_ROOT {
        return Ok(Some(iso));
    }
    let Some(root) = read_extent(f, lba, len, size, src)? else {
        return Ok(Some(iso));
    };
    if root_records(&root).any(|r| r.is_none()) {
        return Ok(Some(iso));
    }
    if ours.iter().any(|p| matches!(p, IsoProbe::BootKey(_))) {
        if let Some(cnf) = root_file_record(&root, b"system.cnf") {
            let len = u64::from(cnf.len).min(MAX_SYSTEM_CNF);
            iso.system_cnf = read_extent(f, cnf.lba, len, size, src)?;
        }
    }
    iso.root = Some(root);
    Ok(Some(iso))
}

/// Whether `len` bytes at `start` end at or below both `size` and [`READ_LIMIT`].
fn within(start: u64, len: u64, size: u64) -> bool {
    start
        .checked_add(len)
        .is_some_and(|end| end <= size && end <= READ_LIMIT)
}

/// The u32 LE at `at` of a slice that holds it.
fn u32_le(bytes: &[u8], at: usize) -> u32 {
    u32::from_le_bytes(bytes[at..at + 4].try_into().expect("4 bytes"))
}

/// The first `len` bytes (at most [`MAX_ROOT`]) of the extent at logical block `lba` in framing
/// `f`, into one buffer: one read cooked, one read of each sector's user data raw. `None` when a
/// byte of it would end past `size` or [`READ_LIMIT`], or when the source ends short.
fn read_extent(
    f: Framing,
    lba: u32,
    len: u64,
    size: u64,
    src: &mut dyn ReadAt,
) -> io::Result<Option<Vec<u8>>> {
    debug_assert!(len <= MAX_ROOT, "the callers cap an extent at 64 KiB");
    let mut out = vec![0u8; len as usize];
    // A cooked extent is one run of bytes; a raw one is a run of 2048 user bytes per sector.
    let run = if f.mode.is_none() {
        out.len().max(1)
    } else {
        ISO_BLOCK
    };
    for (n, chunk) in out.chunks_mut(run).enumerate() {
        // lba < 2^32 and n < 32 (len <= 64 KiB), times 2352: no overflow in u64.
        let Some(start) = f.data(u64::from(lba) + n as u64, 0) else {
            return Ok(None);
        };
        if !within(start, chunk.len() as u64, size) || src.fill_at(start, chunk)? < chunk.len() {
            return Ok(None);
        }
    }
    Ok(Some(out))
}

/// One record of an iso9660 directory: its name without the `;<version>` suffix, whether it is a
/// directory, and its extent.
struct IsoRecord<'a> {
    name: &'a [u8],
    directory: bool,
    lba: u32,
    len: u32,
}

/// The records of a root directory, scanned linearly (A19 point 3): a length byte of 0 skips to
/// the next 2048-byte boundary; `None` for a record that is shorter than its fixed part and name,
/// or that crosses a block or the root's end (then the root is not trusted at all). Every record
/// moves the scan forward, so it ends.
fn root_records(root: &[u8]) -> impl Iterator<Item = Option<IsoRecord<'_>>> {
    let mut at = 0;
    std::iter::from_fn(move || loop {
        if at >= root.len() {
            return None;
        }
        let block_end = (at / ISO_BLOCK + 1) * ISO_BLOCK;
        let len = usize::from(root[at]);
        if len == 0 {
            at = block_end;
            continue;
        }
        let end = at + len;
        let record = (end <= block_end.min(root.len()) && len >= ISO_RECORD)
            .then(|| &root[at..end])
            .and_then(|r| {
                let name = r.get(ISO_RECORD..ISO_RECORD + usize::from(r[32]))?;
                Some(IsoRecord {
                    name: name.split(|b| *b == b';').next().unwrap_or(name),
                    directory: r[25] & ISO_DIRECTORY != 0,
                    lba: u32_le(r, 2),
                    len: u32_le(r, 10),
                })
            });
        // A broken record ends the scan: the caller refuses the whole root.
        at = if record.is_some() { end } else { root.len() };
        return Some(record);
    })
}

/// The root's file (not a directory) named `name` (lowercase), case-insensitively, its version
/// ignored.
fn root_file_record<'a>(root: &'a [u8], name: &[u8]) -> Option<IsoRecord<'a>> {
    root_records(root)
        .map_while(|r| r)
        .find(|r| !r.directory && r.name.eq_ignore_ascii_case(name))
}

/// Whether a line of SYSTEM.CNF has the key `key` (A19 point 4): lines split on LF with a CR
/// trimmed, the key the text before the line's first `=` with spaces and tabs trimmed, compared
/// exactly. The value is never looked at.
fn names_key(cnf: &[u8], key: &[u8]) -> bool {
    let blank = |b: &u8| *b == b' ' || *b == b'\t';
    cnf.split(|b| *b == b'\n').any(|line| {
        let line = line.strip_suffix(b"\r").unwrap_or(line);
        line.iter().position(|b| *b == b'=').is_some_and(|eq| {
            let k = &line[..eq];
            let from = k.iter().position(|b| !blank(b)).unwrap_or(k.len());
            let to = k.iter().rposition(|b| !blank(b)).map_or(from, |n| n + 1);
            &k[from..to] == key
        })
    })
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
        s.group_signed("Game.iso", "Game.iso", Boot::start("Game.iso"), src)
            .unwrap()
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

    /// ADR-048 A29: a set signs in its boot track from its `INDEX 01` on, in every kind of match;
    /// at 0, or at or past the member's end, the same bytes match nothing.
    #[test]
    fn a_set_signs_in_its_boot_track_from_its_index_01() {
        let s = image();
        let at = 150 * 2352;
        let signs = |disc: Vec<u8>, at: u64| {
            let mut bytes = vec![0xffu8; 150 * 2352];
            bytes.extend(disc);
            let boot = Boot {
                name: "Game (Track 2).bin",
                at,
            };
            let got = s.group_signed(
                "Game.cue",
                "Game (Track 3).bin",
                boot,
                &mut Cursor::new(bytes),
            );
            got.unwrap().group
        };
        let raw = |text| raw(1, 16, text).into_inner();
        assert_eq!(signs(raw(SATURN), at), Group::System("saturn"));
        assert_eq!(
            signs(raw(b"SEGA SEGAKATANA "), at),
            Group::System("dreamcast")
        );
        assert_eq!(
            signs(fx::ps1_disc("behind a pregap").to_vec(), at),
            Group::System("psx")
        );
        let end = at + 2 * 2352;
        for off in [0, 2352, at - 1, at + 1, end - 1, end, end + 1, u64::MAX] {
            assert_eq!(signs(raw(SATURN), off), Group::NeedsSystem, "at {off}");
        }
        // Past any offset a file has: empty, whoever asks.
        let mut past = FromByte {
            src: &mut file(64, &[]),
            at: u64::MAX,
        };
        assert_eq!(past.size().unwrap(), 0);
        assert_eq!(past.fill_at(5, &mut [0; 4]).unwrap(), 0);
        // Whether a set needs a signature is its boot track's name's to say, not its primary's.
        let track = Boot::start("Game (Track 1).bin");
        let got = s.group_signed(
            "Game.cue",
            "Game (Track 2).wav",
            track,
            &mut file(4096, &[(0, SATURN)]),
        );
        assert_eq!(got.unwrap().group, Group::System("saturn"));
    }

    // Dreamcast: the IP.BIN's hardware identifier `SEGA SEGAKATANA ` at the start of the first data
    // track of a GD-ROM's high-density area, and of its first data track. Source: M. Comstedt,
    // "Dreamcast Programming", IP0000.BIN (mc.pp.se/dc/ip0000.bin.html).
    #[test]
    fn a_dreamcast_hardware_id_signs_as_dreamcast() {
        let s = image();
        const KATANA: &[u8] = b"SEGA SEGAKATANA ";
        signed_as(&s, &mut file(4096, &[(0, KATANA)]), "dreamcast");
        signed_as(&s, &mut raw(1, 16, KATANA), "dreamcast");
        unsigned(&s, &mut file(4096, &[(16, KATANA)]), "not at the start");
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

    /// Whether a read is one of the iso9660 lookup's three reads of sector 16 (ADR-048 A19 point
    /// 6): cooked 2048 bytes; raw Mode 1 and Mode 2 Form 1, the header and the 2048 data bytes.
    fn pvd_read((at, len): (u64, usize)) -> bool {
        [(16 * 2048, 2048), (16 * 2352, 2064), (16 * 2352, 2072)].contains(&(at, len))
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
        // Beside the iso9660 lookup's three sector-16 reads (no volume descriptor here).
        let long: Vec<_> = at_cap
            .reads
            .iter()
            .filter(|r| r.1 as u64 > MAX_READ && !pvd_read(**r))
            .collect();
        assert_eq!(long, [&(0x108 * 2048, MAX_ROOT as usize)]);
    }

    #[test]
    fn only_a_disc_image_that_needs_a_system_is_read() {
        let s = image();
        for name in ["Game.gcm", "Game.pbp", "Game.txt", "Game.nes"] {
            let mut src = Sparse::new(0x440).put(0x18, WII.1);
            let got = s
                .group_signed(name, name, Boot::start(name), &mut src)
                .unwrap();
            assert_eq!(
                (got.group, got.by),
                (s.group(name, name), Decided::Extension),
                "{name}"
            );
            assert!(src.reads.is_empty(), "{name}: {:?}", src.reads);
        }
        // A gdi names the Dreamcast itself (A26 point 1): even a signed track is not read.
        let mut src = Sparse::new(0x440).put(0x18, WII.1);
        for track in ["track03.bin", "track03.raw"] {
            let got = s
                .group_signed("Game.gdi", track, Boot::start(track), &mut src)
                .unwrap();
            assert_eq!(
                (got.group, got.by),
                (Group::System("dreamcast"), Decided::Extension)
            );
        }
        assert!(src.reads.is_empty(), "{:?}", src.reads);
        // A cue set whose primary is a bin is a disc image: its signature decides.
        let mut src = file(4096, &[(0, SATURN)]);
        let got = s
            .group_signed(
                "Game.cue",
                "Game (Track 1).bin",
                Boot::start("Game (Track 1).bin"),
                &mut src,
            )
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
        let got = s
            .group_signed(first, primary, Boot::start(primary), src)
            .unwrap();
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
        // Both a cartridge and a disc block hold: the disc block outranks (A20 point 3,
        // RUY-1903), so this is no conflict.
        assert_eq!(
            decided(&s, "Both.bin", "Both.bin", &mut md().put(0, SATURN)),
            (Group::System("saturn"), Decided::Signature, vec![])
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
            let got = s
                .group_signed(name, name, Boot::start(name), &mut Cursor::new(bytes))
                .unwrap();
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
                .group_signed(
                    first,
                    primary,
                    Boot::start(primary),
                    &mut Cursor::new(bytes),
                )
                .unwrap();
            assert_eq!(got.group, want, "{first}");
        }
    }

    /// The image's table: the five signed systems of RUY-1886, the three iso9660 ones of
    /// RUY-1900, the six of RUY-1903 (the Mega Drive, 3DS, 32X, Sega CD, Wii's WAD and C64's
    /// CRT blocks) and the four CD families of RUY-1901, under the limits (the iso9660 blocks
    /// add no window: A19 point 6).
    #[test]
    fn the_image_table_signs_its_systems_under_the_limits() {
        let s = image();
        let signed: Vec<&str> = s
            .signatures
            .signed
            .iter()
            .map(|(n, _)| s.list()[*n].id.as_str())
            .collect();
        assert_eq!(
            signed,
            [
                "megadrive",
                "saturn",
                "dreamcast",
                "psx",
                "ps2",
                "psp",
                "gamecube",
                "wii",
                "n3ds",
                "sega32x",
                "segacd",
                "xbox",
                "xbox360",
                "pcenginecd",
                "pcfx",
                "c64",
                "threedo",
                "cdi"
            ]
        );
        // The cost of one disc image: one read of 56 bytes at 0 (the GameCube and Wii words, the
        // Wii WAD's header and every sector 0 identifier in its three framings, the PC Engine
        // CD's 32 bytes reaching furthest), one of 8 bytes at 0x100 (the Mega Drive, 32X and 3DS
        // words at 0x100 and 0x101), four for CD-i's sector 16 (cooked, the raw header, Mode 1
        // and Mode 2 Form 1) and one 28-byte descriptor read per xdvdfs base. The C64's CRT
        // header lies inside the first read.
        let windows = s.signatures.windows();
        assert_eq!(windows.len(), 10, "{windows:?}");
        assert_eq!(windows[0], Window { start: 0, len: 56 });
        assert!(windows
            .iter()
            .all(|w| w.len <= MAX_READ && w.end() <= READ_LIMIT));
    }

    /// The group an entry gets: `first` its first member, `primary` the member that is read.
    fn group_of<'a>(
        s: &'a Systems,
        first: &str,
        primary: &str,
        bytes: Vec<u8>,
    ) -> crate::Signed<'a> {
        s.group_signed(
            first,
            primary,
            Boot::start(primary),
            &mut Cursor::new(bytes),
        )
        .unwrap()
    }

    fn is_system(s: &Systems, first: &str, primary: &str, bytes: Vec<u8>, id: &str) {
        let got = group_of(s, first, primary, bytes);
        assert_eq!(
            (got.group, got.by, got.conflict.as_slice()),
            (Group::System(id), Decided::Signature, &[][..]),
            "{primary} is {id}"
        );
    }

    fn no_game(s: &Systems, name: &str, bytes: Vec<u8>) {
        let got = group_of(s, name, name, bytes);
        assert_eq!(got.group, Group::NotAGame, "{name}");
    }

    // Mega Drive: the cartridge header (Sega Genesis Technical Overview, "ROM header"; Plutiedev,
    // "Mega Drive ROM header") starts at 0x100 with the system type, `SEGA MEGA DRIVE ` or
    // `SEGA GENESIS    ` (TMSS checks the first four bytes), and some cartridges write
    // ` SEGA MEGA DRIVE` / ` SEGA` with a leading space, so TMSS also accepts `SEGA` at 0x101.
    // A 32X cartridge reads `SEGA 32X        ` at 0x100 (Plutiedev, "32X"), so the Mega Drive's
    // `SEGA` holds for it too: no "not" form exists, a 32X `.bin` is a conflict.
    // Sega CD: the first sector of a disc's data track holds the disc system ID `SEGADISCSYSTEM  `
    // at 0 (Sega CD Technical Bulletin; Plutiedev, "Sega CD"), followed by an MD-style header.
    #[test]
    fn a_mega_drive_cartridge_is_found_by_its_header_and_text_is_no_game() {
        let s = image();
        let at_100 = file(0x200, &[(0x100, b"SEGA MEGA DRIVE ")]).into_inner();
        let at_101 = file(0x200, &[(0x100, b" SEGA MEGA DRIV")]).into_inner();
        for name in ["Sonic.bin", "Sonic.md"] {
            is_system(&s, name, name, at_100.clone(), "megadrive");
            is_system(&s, name, name, at_101.clone(), "megadrive");
            // Neither header: no game (a bin of any other kind, a text file named .md).
            no_game(&s, name, vec![0x4d; 0x200]);
            no_game(&s, name, b"# Notes\n\nBuy milk.\n".to_vec());
            // A header cut before its fourth byte matches nothing.
            no_game(&s, name, at_100[..0x103].to_vec());
        }
        // `.gen` and `.smd` stay the system's by extension, signed or not.
        let got = group_of(&s, "A.gen", "A.gen", b"x".to_vec());
        assert_eq!(
            (got.group, got.by),
            (Group::System("megadrive"), Decided::Extension)
        );
        // An archive member `.md` is Unchecked by name, the mover signs it.
        assert_eq!(s.group("Sonic.md", "Sonic.md"), Group::Unchecked);
        assert_eq!(s.group("Sonic.bin", "Sonic.bin"), Group::Unchecked);
    }

    #[test]
    fn a_32x_cartridge_is_a_conflict_of_the_mega_drive_and_the_32x() {
        let s = image();
        let c32x = file(0x200, &[(0x100, b"SEGA 32X        ")]).into_inner();
        let got = group_of(&s, "Doom.bin", "Doom.bin", c32x.clone());
        assert_eq!(
            (got.group, got.conflict.as_slice()),
            (Group::NeedsSystem, &["megadrive", "sega32x"][..])
        );
        // `.md` lists only the Mega Drive: its candidates never include the 32X.
        is_system(&s, "Doom.md", "Doom.md", c32x, "megadrive");
        // A 32X `.32x` is the 32X's by extension.
        let got = group_of(&s, "Doom.32x", "Doom.32x", vec![0; 4]);
        assert_eq!(got.group, Group::System("sega32x"));
    }

    /// A20 point 3's precedence (clarified in RUY-1903): a held disc block outranks a held file
    /// block. A cooked Sega CD data track carries `SEGADISCSYSTEM  ` at 0 and the MD header at
    /// 0x100, so its `.iso` and `.bin` are the Sega CD's, never a conflict with the Mega Drive; a
    /// raw one is too. A cooked Sega CD `.bin` inside a cue set is `segacd` only because of it.
    #[test]
    fn a_held_disc_block_outranks_a_cartridge_block() {
        let s = image();
        let cooked = file(
            4096,
            &[(0, b"SEGADISCSYSTEM  "), (0x100, b"SEGA MEGA DRIVE ")],
        )
        .into_inner();
        for (first, primary) in [
            ("Game.iso", "Game.iso"),
            ("Game.bin", "Game.bin"),
            ("Game.cue", "Game (Track 1).bin"),
        ] {
            is_system(&s, first, primary, cooked.clone(), "segacd");
        }
        // Without the disc block the same header is the cartridge's: the table decides.
        let mut cart = cooked.clone();
        cart[..16].fill(0);
        is_system(&s, "Game.iso", "Game.iso", cart, "megadrive");
        // Raw 2352-byte Mode 1 and Mode 2 Form 1 sectors.
        for (mode, data) in [(1, 16), (2, 24)] {
            let sector = raw(mode, data, b"SEGADISCSYSTEM  ").into_inner();
            is_system(&s, "Game.bin", "Game.bin", sector, "segacd");
        }
    }

    // Saturn: IP.BIN starts `SEGA SEGASATURN ` (ST-040-R4-051795) and its header is 0x100 bytes
    // (hardware ID, maker, product number, ..., area symbols, peripherals, title), so the Mega
    // Drive's `SEGA` at 0x100 is not a Saturn marker. The Saturn stays saturn alone either way:
    // its cd block outranks a file block, shown here with `SEGA` planted at 0x100.
    #[test]
    fn a_saturn_disc_stays_saturn_with_or_without_sega_at_0x100() {
        let s = image();
        for plant in [false, true] {
            let mut cooked = crate::fixture::saturn_disc("t");
            let mut raw1 = raw(1, 16, SATURN).into_inner();
            if plant {
                cooked[0x100..0x104].copy_from_slice(b"SEGA");
                raw1[0x100..0x104].copy_from_slice(b"SEGA");
            }
            for (name, bytes) in [("S.iso", cooked), ("S.bin", raw1)] {
                is_system(&s, name, name, bytes, "saturn");
            }
        }
    }

    // 3DS: a cartridge dump (`.3ds`) is an NCSD image whose header has `NCSD` at 0x100 (3dbrew,
    // "NCSD"). C64: a cartridge image (`.crt`) starts `C64 CARTRIDGE   ` (VICE manual, "CRT image
    // file format"). Wii: a WAD starts with the header size 0x20 (u32 BE), the type `Is` and
    // version 0 (WiiBrew, "WAD files"; `ib` is boot2's, no game). Each is signed by its extension
    // only; any other bytes are no game.
    #[test]
    fn restored_extensions_are_signed_by_their_headers() {
        let s = image();
        let ncsd = file(0x200, &[(0x100, b"NCSD")]).into_inner();
        let crt = file(0x40, &[(0, b"C64 CARTRIDGE   ")]).into_inner();
        let wad = file(0x40, &[(0, &[0, 0, 0, 0x20, b'I', b's', 0, 0])]).into_inner();
        for (name, good, id) in [
            ("Zelda.3ds", ncsd.clone(), "n3ds"),
            ("Ultima.crt", crt.clone(), "c64"),
            ("Game.wad", wad.clone(), "wii"),
        ] {
            is_system(&s, name, name, good.clone(), id);
            no_game(&s, name, b"# Notes\n".to_vec());
            no_game(&s, name, vec![0; 0x200]);
            assert_eq!(s.group(name, name), Group::Unchecked, "{name}");
        }
        // A Doom WAD (`IWAD`) is no Wii WAD; each header on the wrong extension is no game.
        no_game(&s, "Doom.wad", file(0x40, &[(0, b"IWAD")]).into_inner());
        no_game(&s, "Doom.crt", ncsd);
        no_game(&s, "Doom.3ds", crt);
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
    fn a_systems_media_are_named_once_each_in_the_files_order() {
        let file = "media = \"file\"\nmatch = [{ offset = 0, hex = \"00ff\" }]";
        let cd = "media = \"cd\"\nmatch = [{ sector = 16, at = 1, text = \"CD001\" }]";
        let systems = table(&[file, cd, file]).unwrap();
        assert_eq!(systems.signatures.media(0), ["file", "cd"]);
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
        refused(&["media = \"udf\"\nroot_file = \"a\""], "unknown variant");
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
            let _ = s
                .group_signed("Game.iso", "Game.iso", Boot::start("Game.iso"), &mut src)
                .unwrap();
            let mut roots = 0;
            for (at, len) in &src.reads {
                if pvd_read((*at, *len)) {
                    continue;
                }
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
                src.reads.len() <= MAX_READS + 1 + 3,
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
        let got = s
            .group_signed("Game.nes", "Game.nes", Boot::start("Game.nes"), &mut src)
            .unwrap();
        assert_eq!(got.group, Group::System("nes"));
        assert!(!src.opened());
        let mut src = OpenOnRead::new(open);
        assert_eq!(
            s.group_signed("Game.iso", "Game.iso", Boot::start("Game.iso"), &mut src)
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
        let _ = bare
            .group_signed("Game.iso", "Game.iso", Boot::start("Game.iso"), &mut src)
            .unwrap();
        assert!(!src.opened(), "no blocks: nothing to read");
        let tries = std::cell::Cell::new(0);
        let mut failing = OpenOnRead::new(|| -> io::Result<Cursor<Vec<u8>>> {
            tries.set(tries.get() + 1);
            Err(io::ErrorKind::PermissionDenied.into())
        });
        let err = s
            .group_signed(
                "Game.iso",
                "Game.iso",
                Boot::start("Game.iso"),
                &mut failing,
            )
            .unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::PermissionDenied);
        assert!(failing.size().is_err(), "a failed open stays failed");
        assert_eq!(tries.get(), 1);
    }

    // PlayStation, PlayStation 2 and PSP discs (ADR-048 A19, RUY-1900). Sources: ECMA-119 (the
    // volume descriptor, 8.4, and directory records, 9.1); psx-spx, "CDROM Disk Format", ISO
    // volume descriptors (a PlayStation disc's system identifier is `PLAYSTATION`) and "CDROM
    // File Formats", PlayStation EXE and SYSTEM.CNF (`BOOT = cdrom:\...`; `PSX.EXE` is the boot
    // file when SYSTEM.CNF does not exist); PCSX2, `pcsx2/CDVD/CDVD.cpp`, `GetPS2ElfName` (a
    // SYSTEM.CNF key `BOOT2` is a PS2 disc, `BOOT` a PS1 disc); PPSSPP, `Core/Loaders.cpp`,
    // `Identify_File` (the system identifier `PSP GAME` is a PSP game) and `DetectUmdDiscType`
    // (a pressed UMD carries `UMD_DATA.BIN` in its root).

    use crate::fixture::{self as fx, Framing as Fr};

    /// A source of exactly these bytes that records its reads.
    fn sparse(bytes: &[u8]) -> Sparse {
        Sparse::new(bytes.len() as u64).put(0, bytes)
    }

    // The four CD families of RUY-1901, each at its own disc's first data sector but CD-i:
    // 3DO: the Opera volume header at sector 0: record type 1, five sync bytes 0x5A, structure
    // version 1 (trapexit/3dt, docs/disc-format.md, "Disc Label Structure", "Block Layout":
    // https://github.com/trapexit/3dt/blob/master/docs/disc-format.md; libcdio
    // lib/driver/cd_types.c, `_cdio_is_3do`, the same seven bytes).
    // PC-FX: `PC-FX:Hu_CD-ROM` at byte 0 of a data track's first sector (Mednafen
    // src/pcfx/pcfx.cpp, `TestMagicCD`:
    // https://github.com/libretro-mirrors/mednafen-git/blob/master/src/pcfx/pcfx.cpp).
    // PC Engine CD: 32 bytes of Shift-JIS text at byte 0 of the first data track's first sector
    // (Mednafen src/pce/pce.cpp, `TestMagicCD`:
    // https://github.com/libretro-mirrors/mednafen-git/blob/master/src/pce/pce.cpp).
    // CD-i: `CD-I` as the standard identifier of the volume descriptor, byte 1 of sector 16, where
    // an iso9660 disc has `CD001` (libcdio lib/driver/cd_types.c, the `CD-I` entry of `sigs`:
    // https://github.com/libcdio/libcdio/blob/master/lib/driver/cd_types.c).
    // The 3DO and CD-i rows are looser than libcdio, which also wants `CD-ROM` at byte 40 for 3DO,
    // and `CD-RTOS` at byte 8 and no bridge or XA mark for CD-i.
    const CD_FAMILIES: [(&str, u32, usize, &[u8]); 4] = [
        ("threedo", 0, 0, b"\x01ZZZZZ\x01"),
        ("pcfx", 0, 0, b"PC-FX:Hu_CD-ROM"),
        (
            "pcenginecd",
            0,
            0,
            b"\x82\xb1\x82\xcc\x83\x76\x83\x8d\x83\x4f\x83\x89\x83\x80\x82\xcc\
              \x92\x98\x8d\xec\x8c\xa0\x82\xcd\x8a\x94\x8e\xae\x89\xef\x8e\xd0",
        ),
        ("cdi", 16, 1, b"CD-I"),
    ];

    /// A disc image of `framing` with `payload` at byte `at` of sector `sector`.
    fn headed(framing: Fr, sector: u32, at: usize, payload: &[u8]) -> Vec<u8> {
        let mut image = vec![0; (sector as usize + 2) * framing.sector()];
        if framing != Fr::Cooked {
            let start = sector as usize * framing.sector();
            image[start..start + CD_SYNC.len()].copy_from_slice(&CD_SYNC);
            image[start + 15] = if framing == Fr::Mode1 { 1 } else { 2 };
        }
        let from = framing.at(sector, at);
        image[from..from + payload.len()].copy_from_slice(payload);
        image
    }

    #[test]
    fn the_3do_cdi_pc_engine_cd_and_pc_fx_headers_sign_in_each_framing() {
        let s = image();
        for (id, sector, at, payload) in CD_FAMILIES {
            for framing in Fr::ALL {
                let disc = headed(framing, sector, at, payload);
                for (first, primary) in [("G.iso", "G.iso"), ("G.cue", "G (Track 2).bin")] {
                    is_system(&s, first, primary, disc.clone(), id);
                }
                for byte in 0..payload.len() {
                    let mut other = disc.clone();
                    other[framing.at(sector, at + byte)] ^= 1;
                    let got = group_of(&s, "G.iso", "G.iso", other);
                    assert_eq!(got.group, Group::NotAGame, "{id} byte {byte} {framing:?}");
                }
            }
            // Only the primary's own start is read: a data track that does not begin the file
            // (one file for the whole disc, or a pregap before the header) leaves the set
            // needing a system.
            let mut later = vec![0; 150 * 2352];
            later.extend(headed(Fr::Mode1, sector, at, payload));
            let got = group_of(&s, "G.cue", "G.bin", later);
            assert_eq!(got.group, Group::NeedsSystem, "{id}");
        }
        // A Video CD or Photo CD is an iso9660 disc whose system identifier names CD-RTOS and
        // CD-BRIDGE: its standard identifier is `CD001`, so it is no CD-i game.
        for framing in Fr::ALL {
            let bridge = fx::iso9660(framing, "CD-RTOS CD-BRIDGE", &[]);
            let got = group_of(&s, "V.iso", "V.iso", bridge);
            assert_eq!(got.group, Group::NotAGame, "{framing:?}");
        }
    }

    /// A PlayStation disc whose root holds `entries` (besides `.` and `..`).
    fn ps(framing: Fr, entries: &[(&str, &[u8])]) -> Vec<u8> {
        fx::iso9660(framing, "PLAYSTATION", entries)
    }

    const BOOT: &[u8] = b"BOOT = cdrom:\\SLUS_000.01;1\r\nTCB = 4\r\n";
    const BOOT2: &[u8] = b"BOOT2 = cdrom0:\\SLUS_200.01;1\r\nVER = 1.00\r\n";

    /// Where the primary volume descriptor's byte `at` is in an image of `framing`.
    fn pvd_at(framing: Fr, at: usize) -> usize {
        framing.at(16, at)
    }

    fn put_u32(image: &mut [u8], at: usize, v: u32) {
        image[at..at + 4].copy_from_slice(&v.to_le_bytes());
    }

    /// A19 points 1, 2 and 5, in each framing: psx by its SYSTEM.CNF's BOOT and by PSX.EXE (any
    /// case, any version), ps2 by BOOT2, psp by UMD_DATA.BIN; the fixtures' discs are theirs.
    #[test]
    fn an_iso9660_disc_is_psx_ps2_or_psp_in_each_framing() {
        let s = image();
        for f in Fr::ALL {
            let why = format!("{f:?}");
            signed_as(&s, &mut sparse(&ps(f, &[("SYSTEM.CNF;1", BOOT)])), "psx");
            signed_as(
                &s,
                &mut sparse(&ps(f, &[("PSX.EXE;1", b"PS-X EXE")])),
                "psx",
            );
            signed_as(&s, &mut sparse(&ps(f, &[("psx.exe", b"PS-X EXE")])), "psx");
            signed_as(&s, &mut sparse(&ps(f, &[("SYSTEM.CNF;1", BOOT2)])), "ps2");
            let umd = fx::iso9660(f, "PSP GAME", &[("UMD_DATA.BIN;1", b"ULUS-10041|0|0001|G")]);
            signed_as(&s, &mut sparse(&umd), "psp");
            // Keys: spaces and tabs around the key, a CR, a last line without LF.
            let spaced = b"VMODE = NTSC\r\n \tBOOT2\t = cdrom0:\\X;1";
            signed_as(&s, &mut sparse(&ps(f, &[("system.cnf", spaced)])), "ps2");
            unsigned(&s, &mut sparse(&ps(f, &[])), &why);
        }
        signed_as(&s, &mut sparse(&fx::ps1_disc("ridge")), "psx");
        signed_as(&s, &mut sparse(&fx::ps2_disc("gt3")), "ps2");
        signed_as(&s, &mut sparse(&fx::psp_umd("loco")), "psp");
        // The same disc in a cue set (its track the primary) and as a .bin.
        let got = s
            .group_signed(
                "Ridge.cue",
                "Ridge (Track 1).bin",
                Boot::start("Ridge (Track 1).bin"),
                &mut sparse(&fx::ps1_disc("r")),
            )
            .unwrap();
        assert_eq!(
            (got.group, got.by),
            (Group::System("psx"), Decided::Signature)
        );
    }

    /// A19 points 1 and 5: what does not hold. A PC or Linux ISO, another system identifier (a
    /// prefix, a suffix, another case, the PSP's identifier on a PlayStation root), a key only in
    /// a value or of another case or a longer name, a PSX.EXE that is a directory, no SYSTEM.CNF;
    /// BOOT and BOOT2 together are a conflict.
    #[test]
    fn an_iso9660_disc_that_names_no_row_is_not_a_game() {
        let s = image();
        unsigned(&s, &mut sparse(&fx::linux_iso()), "a Linux live ISO");
        let pc = fx::iso9660(
            Fr::Cooked,
            "Win32",
            &[("SETUP.EXE;1", b"MZ"), ("PSX.EXE;1", b"x")],
        );
        unsigned(&s, &mut sparse(&pc), "a PC ISO");
        for id in ["PLAYSTATIO", "PLAYSTATION2", "playstation", " PLAYSTATION"] {
            let disc = fx::iso9660(Fr::Cooked, id, &[("SYSTEM.CNF;1", BOOT2)]);
            unsigned(&s, &mut sparse(&disc), id);
        }
        let swapped = fx::iso9660(Fr::Cooked, "PSP GAME", &[("SYSTEM.CNF;1", BOOT2)]);
        unsigned(&s, &mut sparse(&swapped), "PSP GAME with a PS2 SYSTEM.CNF");
        let psp_on_ps = ps(Fr::Cooked, &[("UMD_DATA.BIN;1", b"ULUS-10041|0|0001|G")]);
        unsigned(
            &s,
            &mut sparse(&psp_on_ps),
            "UMD_DATA.BIN on a PLAYSTATION disc",
        );
        for cnf in [
            b"VER = BOOT2\r\n".as_slice(),
            b"boot2 = cdrom0:\\X;1\r\n",
            b"BOOT20 = cdrom0:\\X;1\r\n",
            b"BOOT2 cdrom0:\\X;1\r\n",
            b"",
        ] {
            let disc = ps(Fr::Cooked, &[("SYSTEM.CNF;1", cnf)]);
            unsigned(&s, &mut sparse(&disc), &String::from_utf8_lossy(cnf));
        }
        let dir = ps(Fr::Cooked, &[("PSX.EXE/", b"")]);
        unsigned(&s, &mut sparse(&dir), "a directory PSX.EXE");
        let other = ps(Fr::Cooked, &[("PSX.EXE.BAK;1", b"x"), ("XPSX.EXE;1", b"x")]);
        unsigned(&s, &mut sparse(&other), "no exact name");
        let both = ps(Fr::Cooked, &[("SYSTEM.CNF;1", b"BOOT = a\nBOOT2 = b\n")]);
        conflict(&s, &mut sparse(&both), &["psx", "ps2"]);
    }

    /// A19 points 2-4's bounds: a root of 64 KiB + 1, an extent past the end of the file or at
    /// the largest block number, a block size of 512, a record across a block, a directory named
    /// SYSTEM.CNF, a raw sector of the wrong mode and a cut image match nothing; a root of exactly
    /// 64 KiB is read into one buffer, a length byte of 0 skips to the next block, and only 2 KiB
    /// of a 4 KiB SYSTEM.CNF is read.
    #[test]
    fn an_iso9660_disc_that_breaks_a_bound_matches_nothing() {
        let s = image();
        for f in Fr::ALL {
            let good = ps(f, &[("SYSTEM.CNF;1", BOOT2)]);
            signed_as(&s, &mut sparse(&good), "ps2");
            let root_len = pvd_at(f, 156 + 10);
            let root_lba = pvd_at(f, 156 + 2);
            let mut big = good.clone();
            put_u32(&mut big, root_len, MAX_ROOT as u32 + 1);
            unsigned(&s, &mut sparse(&big), "a root of 64 KiB + 1");
            let mut zero = good.clone();
            put_u32(&mut zero, root_len, 0);
            unsigned(&s, &mut sparse(&zero), "a root of 0 bytes");
            let blocks = (good.len() / f.sector()) as u32;
            for lba in [blocks, u32::MAX] {
                let mut past = good.clone();
                put_u32(&mut past, root_lba, lba);
                unsigned(&s, &mut sparse(&past), "a root past the end");
            }
            let mut small = good.clone();
            small[pvd_at(f, 128)..pvd_at(f, 130)].copy_from_slice(&512u16.to_le_bytes());
            unsigned(&s, &mut sparse(&small), "a block size of 512");
            // The SYSTEM.CNF record's extent past the end of the file.
            let mut cnf_past = good.clone();
            let cnf_record = f.at(fx::ISO_ROOT_LBA, 68);
            put_u32(&mut cnf_past, cnf_record + 2, blocks);
            unsigned(&s, &mut sparse(&cnf_past), "SYSTEM.CNF past the end");
            // Cut inside SYSTEM.CNF's sector.
            let mut cut = good.clone();
            cut.truncate(f.at(fx::ISO_ROOT_LBA + 1, 4));
            unsigned(&s, &mut sparse(&cut), "cut inside SYSTEM.CNF");
            let dir = ps(f, &[("SYSTEM.CNF;1/", BOOT2)]);
            unsigned(&s, &mut sparse(&dir), "a directory SYSTEM.CNF");
        }
        // A raw sector 16 of the wrong mode: neither raw framing holds.
        let mut mode = ps(Fr::Mode2Form1, &[("SYSTEM.CNF;1", BOOT)]);
        signed_as(&s, &mut sparse(&mode), "psx");
        mode[16 * 2352 + 15] = 1;
        unsigned(&s, &mut sparse(&mode), "mode 1 header on Mode 2 data");
        let mut sync = ps(Fr::Mode1, &[("SYSTEM.CNF;1", BOOT)]);
        sync[16 * 2352 + 3] = 0;
        unsigned(&s, &mut sparse(&sync), "no sync");
    }

    /// A record of exactly `len` bytes (even, 34-254) named with `len - 33` letters.
    fn filler(len: usize) -> Vec<u8> {
        let rec = fx::iso_record("F".repeat(len - 33).as_bytes(), false, 0, 0);
        assert_eq!(rec.len(), len);
        rec
    }

    /// A PlayStation disc in `framing` whose root is `root` (blocks of records, laid out by the
    /// caller), the image `blocks` long.
    fn ps_root(framing: Fr, root: &[u8], blocks: u32) -> Vec<u8> {
        fx::iso9660_image(framing, "PLAYSTATION", root, &[], blocks)
    }

    /// A19 point 3: the root's records are scanned linearly, never across a block, and a broken
    /// record (across a block, a name past its record, shorter than the fixed part) refuses the
    /// whole root; a root of exactly 64 KiB is read into one buffer.
    #[test]
    fn an_iso9660_root_is_scanned_linearly_within_its_blocks() {
        let s = image();
        let lba = fx::ISO_ROOT_LBA;
        let dots = [
            fx::iso_record(&[0], true, lba, 4096),
            fx::iso_record(&[1], true, lba, 4096),
        ]
        .concat();
        let exe = fx::iso_record(b"PSX.EXE;1", false, lba, 8);
        for f in Fr::ALL {
            // A record that crosses the first block's end: the root is refused whole.
            let mut across = dots.clone();
            for _ in 0..7 {
                across.extend(filler(246));
            }
            across.extend(filler(250));
            assert_eq!(across.len(), 2040);
            across.extend(&exe);
            assert!(across.len() > 2048);
            across.resize(4096, 0);
            unsigned(
                &s,
                &mut sparse(&ps_root(f, &across, lba + 2)),
                "a record across a block",
            );
            // The same record at the start of the next block, after a 0 length byte: found.
            let mut next = dots.clone();
            next.resize(2048, 0);
            next.extend(&exe);
            next.resize(4096, 0);
            signed_as(&s, &mut sparse(&ps_root(f, &next, lba + 2)), "psx");
            // A record whose name runs past its own length.
            let mut long_name = dots.clone();
            let mut bad = exe.clone();
            bad[32] = 40;
            long_name.extend(&bad);
            long_name.extend(&exe);
            long_name.resize(2048, 0);
            unsigned(
                &s,
                &mut sparse(&ps_root(f, &long_name, lba + 1)),
                "a name past its record",
            );
            // A record shorter than its fixed part.
            let mut short = dots.clone();
            short.extend([20u8; 20]);
            short.extend(&exe);
            short.resize(2048, 0);
            unsigned(
                &s,
                &mut sparse(&ps_root(f, &short, lba + 1)),
                "a record of 20 bytes",
            );
        }
        // A root of exactly 64 KiB, PSX.EXE in its last block: read once into one buffer cooked.
        let mut full = dots.clone();
        full.resize(MAX_ROOT as usize - 2048, 0);
        full.extend(&exe);
        full.resize(MAX_ROOT as usize, 0);
        let blocks = lba + (MAX_ROOT as u32) / 2048;
        let mut cooked = sparse(&ps_root(Fr::Cooked, &full, blocks));
        signed_as(&s, &mut cooked, "psx");
        let root_reads: Vec<_> = cooked
            .reads
            .iter()
            .filter(|r| r.0 == u64::from(lba) * 2048)
            .collect();
        assert_eq!(root_reads, [&(u64::from(lba) * 2048, MAX_ROOT as usize)]);
        // Raw: one read of each sector's 2048 user bytes, 32 of them.
        let mut raw = sparse(&ps_root(Fr::Mode2Form1, &full, blocks));
        signed_as(&s, &mut raw, "psx");
        let user: Vec<_> = raw
            .reads
            .iter()
            .filter(|r| r.0 > 16 * 2352 && r.1 == 2048)
            .collect();
        assert_eq!(user.len(), 32);
        assert!(user.iter().all(|r| (r.0 - 24) % 2352 == 0));
    }

    /// A19 point 4: SYSTEM.CNF is read only when a block of the disc's identifier names a key, at
    /// most 2 KiB of it, from its extent: a BOOT2 line past 2 KiB is not seen.
    #[test]
    fn only_two_kib_of_system_cnf_are_read() {
        let s = image();
        let mut late = b"VER = 1.00\r\n".to_vec();
        late.resize(2048, b' ');
        late.extend(b"\nBOOT2 = cdrom0:\\X;1\r\n");
        late.resize(4096, b' ');
        let mut src = sparse(&ps(Fr::Cooked, &[("SYSTEM.CNF;1", &late)]));
        unsigned(&s, &mut src, "BOOT2 past 2 KiB");
        let cnf_at = u64::from(fx::ISO_ROOT_LBA + 1) * 2048;
        assert_eq!(
            src.reads
                .iter()
                .filter(|r| r.0 == cnf_at)
                .collect::<Vec<_>>(),
            [&(cnf_at, 2048)]
        );
        let mut early = BOOT2.to_vec();
        early.resize(4096, b' ');
        signed_as(
            &s,
            &mut sparse(&ps(Fr::Cooked, &[("SYSTEM.CNF;1", &early)])),
            "ps2",
        );
    }

    /// The cost of one disc with the image's table (A19 point 6): the five windows, then one read
    /// of sector 16 per framing tried, then, only for a disc whose identifier a row names, one
    /// root read (one per sector raw) and one SYSTEM.CNF read.
    #[test]
    fn an_iso9660_lookup_reads_what_its_disc_needs() {
        let s = image();
        let not_windows = |src: &Sparse| -> Vec<(u64, usize)> {
            src.reads
                .iter()
                .copied()
                // A window is its start and its length: the lookup's reads of sector 16 start
                // where CD-i's windows do.
                .filter(|&(start, len)| {
                    !s.signatures
                        .windows()
                        .iter()
                        .any(|w| w.start == start && w.len == len as u64)
                })
                .collect()
        };
        let mut ps2 = sparse(&fx::ps2_disc("cost"));
        signed_as(&s, &mut ps2, "ps2");
        let (root, cnf) = (18 * 2048, 19 * 2048);
        assert_eq!(
            not_windows(&ps2),
            [(16 * 2048, 2048), (root, 2048), (cnf, 57)]
        );
        let mut ps1 = sparse(&fx::ps1_disc("cost"));
        signed_as(&s, &mut ps1, "psx");
        assert_eq!(
            not_windows(&ps1),
            [
                (16 * 2048, 2048),
                (16 * 2352, 2064),
                (16 * 2352, 2072),
                (18 * 2352 + 24, 2048),
                (19 * 2352 + 24, 68),
            ]
        );
        // A Linux ISO, or one whose identifier only starts like a row's, names no row's
        // identifier: its root is never read.
        let mut linux = sparse(&fx::linux_iso());
        unsigned(&s, &mut linux, "linux");
        assert_eq!(not_windows(&linux), [(16 * 2048, 2048)]);
        let longer = fx::iso9660(Fr::Cooked, "PLAYSTATION2", &[("SYSTEM.CNF;1", BOOT2)]);
        let mut longer = sparse(&longer);
        unsigned(&s, &mut longer, "PLAYSTATION2");
        assert_eq!(not_windows(&longer), [(16 * 2048, 2048)]);
        // A PSP disc: no row of its identifier names a key, so no SYSTEM.CNF is read.
        let mut psp = sparse(&fx::psp_umd("cost"));
        signed_as(&s, &mut psp, "psp");
        assert_eq!(not_windows(&psp), [(16 * 2048, 2048), (18 * 2048, 2048)]);
    }

    /// The iso9660 grammar (A19 point 1) and its refusals.
    #[test]
    fn each_iso9660_grammar_rule_is_refused() {
        let iso = |rest: &str| format!("media = \"iso9660\"\n{rest}");
        assert!(table(&[&iso("system_id = \"PLAYSTATION\"\nboot_key = \"BOOT2\"")]).is_ok());
        assert!(table(&[&iso(
            "system_id = \"PSP GAME\"\nroot_file = \"UMD_DATA.BIN\""
        )])
        .is_ok());
        assert!(table(&[&iso(&format!(
            "system_id = \"{}\"\nboot_key = \"{}\"",
            "X".repeat(32),
            "A_9".repeat(5) + "Z"
        ))])
        .is_ok());
        refused(&[&iso("boot_key = \"BOOT\"")], "has no system_id");
        refused(
            &[&iso("system_id = \"P\"")],
            "not exactly one of root_file and boot_key",
        );
        refused(
            &[&iso(
                "system_id = \"P\"\nroot_file = \"A\"\nboot_key = \"B\"",
            )],
            "not exactly one of root_file and boot_key",
        );
        refused(
            &[&iso("system_id = \"P\"\nboot_key = \"B\"\nmatch = [{ sector = 16, at = 1, text = \"CD001\" }]")],
            "no match",
        );
        for id in ["", "PLAYSTATION ", "PL\u{e9}Y"] {
            refused(
                &[&iso(&format!("system_id = \"{id}\"\nboot_key = \"B\""))],
                "without a trailing space",
            );
        }
        refused(
            &[&iso(&format!(
                "system_id = \"{}\"\nboot_key = \"B\"",
                "X".repeat(33)
            ))],
            "not 1-32 bytes",
        );
        for key in ["", "boot", "BOOT-2", "BOOT 2", &"B".repeat(17)] {
            refused(
                &[&iso(&format!("system_id = \"P\"\nboot_key = \"{key}\""))],
                "is not [A-Z0-9_]{1,16}",
            );
        }
        for name in ["", "PSX.EXE;1", "A/B", "A\\\\B", &"x".repeat(33)] {
            refused(
                &[&iso(&format!("system_id = \"P\"\nroot_file = \"{name}\""))],
                "without a slash or ;",
            );
        }
        // system_id and boot_key belong to iso9660 only.
        refused(
            &["media = \"xdvdfs\"\nroot_file = \"a\"\nsystem_id = \"P\""],
            "has no system_id or boot_key",
        );
        refused(
            &["media = \"cd\"\nmatch = [{ sector = 0, at = 0, text = \"x\" }]\nboot_key = \"B\""],
            "has no system_id or boot_key",
        );
        // Equal blocks on two systems (a root_file in another case is the same one).
        let a = iso("system_id = \"P\"\nroot_file = \"psx.exe\"");
        let b = iso("system_id = \"P\"\nroot_file = \"PSX.EXE\"");
        let err = two_tables(&[&a], &[&b]).unwrap_err();
        assert!(err.contains("carry the same signature"), "{err}");
        assert!(two_tables(&[&a], &[&iso("system_id = \"Q\"\nroot_file = \"psx.exe\"")]).is_ok());
        // The iso9660 blocks add no window.
        let t = table(&[&a, &iso("system_id = \"P\"\nboot_key = \"BOOT\"")]).unwrap();
        assert!(t.signatures.windows().is_empty());
    }

    /// Garbled and cut PlayStation, PS2 and PSP discs in each framing, and random u32s in the
    /// root's and SYSTEM.CNF's records, never panic, and the reads outside the table's windows are
    /// at most sector 16's three and then at most 33 more (a raw root's 32 sectors and SYSTEM.CNF)
    /// of at most 64 KiB + 2 KiB in all, each ending inside the file.
    #[test]
    fn random_iso9660_discs_never_panic_or_read_past_the_caps() {
        let s = image();
        let windows = s.signatures.windows().to_vec();
        let mut rng = Rng(0x2545_f491_4f6c_dd1d);
        let mut deep = 0;
        for round in 0..600 {
            let f = Fr::ALL[round % 3];
            let mut disc = match round / 3 % 4 {
                0 => ps(f, &[("SYSTEM.CNF;1", BOOT2), ("PSX.EXE;1", b"x")]),
                1 => ps(f, &[("SYSTEM.CNF;1", BOOT)]),
                2 => fx::iso9660(f, "PSP GAME", &[("UMD_DATA.BIN;1", b"G")]),
                _ => ps(f, &[("SYSTEM.CNF;1", &[b'='; 4096])]),
            };
            // Random u32s into the root record's extent and length, and the second root record's.
            let root_record = pvd_at(f, 156);
            let first = f.at(fx::ISO_ROOT_LBA, 68);
            for at in [root_record + 2, root_record + 10, first + 2, first + 10] {
                if rng.next().is_multiple_of(3) {
                    let v = match rng.next() % 3 {
                        0 => rng.next() as u32,
                        1 => (rng.next() % (MAX_ROOT + 4096)) as u32,
                        _ => (rng.next() % 64) as u32,
                    };
                    put_u32(&mut disc, at, v);
                }
            }
            // Random bytes over the descriptor's head, the root, or anywhere.
            for _ in 0..rng.next() % 8 {
                let at = match rng.next() % 3 {
                    0 => pvd_at(f, (rng.next() % 200) as usize),
                    1 => f.at(fx::ISO_ROOT_LBA, (rng.next() % 2048) as usize),
                    _ => (rng.next() % disc.len() as u64) as usize,
                };
                disc[at] = rng.next() as u8;
            }
            if rng.next().is_multiple_of(4) {
                disc.truncate((rng.next() % disc.len() as u64) as usize);
            }
            let mut src = sparse(&disc);
            let _ = s
                .group_signed("Game.iso", "Game.iso", Boot::start("Game.iso"), &mut src)
                .unwrap();
            let (mut pvd, mut other, mut bytes) = (0, 0, 0u64);
            for (at, len) in &src.reads {
                if windows
                    .iter()
                    .any(|w| w.start == *at && *len as u64 <= w.len)
                {
                    continue;
                }
                if pvd_read((*at, *len)) {
                    pvd += 1;
                    continue;
                }
                assert!(
                    *at + *len as u64 <= src.size,
                    "round {round}: read {len} at {at:#x}"
                );
                other += 1;
                bytes += *len as u64;
            }
            // A19 point 6: three sector-16 reads, then the root (one read cooked, one per sector
            // raw, 64 KiB at most) and one SYSTEM.CNF read of at most 2 KiB.
            assert!(
                pvd <= 3 && other <= 32 + 1 && bytes <= MAX_ROOT + MAX_SYSTEM_CNF,
                "round {round}: {:?}",
                src.reads
            );
            if other > 0 {
                deep += 1;
            }
        }
        assert!(deep >= 100, "{deep}");
    }
}
