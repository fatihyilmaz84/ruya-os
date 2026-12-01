//! The normalised identification table (ADR-048 A14 point 2): one row per ROM, keyed by its
//! SHA-1, with its CRC-32 when the dat knows it, the game's title, region and serial. The helper
//! builds it from a dat (`ruya-romfetch`'s `dat`); `ruya-gamedata` receives it as [`encode`]'s bytes and
//! takes it only through [`decode`], which checks every rule again, and then matches offline.
//!
//! **Rows.** `sha1` is the collection's spelling (`ruya_ids::valid_sha1`: 40 lowercase hex), one
//! row per sha1 (**the first row of a sha1 wins**: a later one is dropped, see [`Table::insert`]).
//! `title` is `ruya_systems::display_text` within [`MAX_TITLE`]; `region` and `serial` are
//! `ruya_ids::plain_text` within [`MAX_REGION`] and [`MAX_SERIAL`] and may be empty.
//!
//! **Caps.** At most [`MAX_ENTRIES`] rows and at most [`MAX_TABLE_BYTES`] encoded bytes; a table
//! that would pass either is refused whole, never cut.
//!
//! **Wire, version 1.** Little-endian; a string is `len u16` and that many bytes of UTF-8
//! (`ruya_seqpacket::Cursor`'s). `magic` 4 bytes [`MAGIC`], `version u8` = [`VERSION`],
//! `rows u32`, then per row: `sha1` (40 ASCII bytes, lowercase hex), `has_crc u8` (0 or 1),
//! `crc32 u32` (0 when `has_crc` is 0), `title`, `region`, `serial`. Nothing after the last row.
//! A reader refuses another magic or version, a count over the cap, a row off its rules, a sha1
//! written twice and bytes after the end.

use std::collections::HashMap;

use ruya_seqpacket::{Cursor, WireError};

/// The most rows of a table (checked on 2026-11-30: the No-Intro NES dat gives 13 296 rows, the
/// Redump PlayStation dat 10 111).
pub const MAX_ENTRIES: usize = 65_536;
/// The most encoded bytes of a table (those two encode to 1 195 889 and 1 046 497 bytes).
pub const MAX_TABLE_BYTES: usize = 16 * 1024 * 1024;
/// The longest title, in bytes: a thumbnail's file name is the title and `.png`, within a file
/// name's 255 bytes.
pub const MAX_TITLE: usize = 240;
/// The longest region, in bytes.
pub const MAX_REGION: usize = 64;
/// The longest serial, in bytes.
pub const MAX_SERIAL: usize = 64;
/// The first bytes of an encoded table.
pub const MAGIC: [u8; 4] = *b"RFTB";
/// The encoding's version.
pub const VERSION: u8 = 1;

/// The bytes before the first row: magic, version, count.
const HEADER_LEN: usize = 4 + 1 + 4;
/// The digits of a sha1 in hex.
const SHA1_LEN: usize = ruya_ids::SHA1_HEX;

/// One ROM of a dat.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Row {
    /// 40 lowercase hex digits.
    pub sha1: String,
    pub crc32: Option<u32>,
    pub title: String,
    /// Empty when the dat names none.
    pub region: String,
    /// Empty when the dat names none.
    pub serial: String,
}

impl Row {
    /// The rule a row breaks, if any.
    pub fn check(&self) -> Result<(), &'static str> {
        if !ruya_ids::valid_sha1(&self.sha1) {
            return Err("a sha1 that is not 40 lowercase hex digits");
        }
        if !ruya_systems::display_text(&self.title, MAX_TITLE) {
            return Err("a title that is empty, too long or not plain text");
        }
        if self.region.len() > MAX_REGION || !ruya_ids::plain_text(&self.region) {
            return Err("a region that is too long or not plain text");
        }
        if self.serial.len() > MAX_SERIAL || !ruya_ids::plain_text(&self.serial) {
            return Err("a serial that is too long or not plain text");
        }
        Ok(())
    }

    /// The row's encoded size.
    fn encoded_len(&self) -> usize {
        SHA1_LEN + 1 + 4 + 2 + self.title.len() + 2 + self.region.len() + 2 + self.serial.len()
    }
}

/// Why a table is refused whole.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TableError {
    /// It would hold more than [`MAX_ENTRIES`] rows.
    TooManyEntries,
    /// It would encode to more than [`MAX_TABLE_BYTES`].
    TooLarge,
}

impl std::fmt::Display for TableError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            TableError::TooManyEntries => write!(f, "more than {MAX_ENTRIES} rows"),
            TableError::TooLarge => write!(f, "more than {MAX_TABLE_BYTES} encoded bytes"),
        }
    }
}

impl std::error::Error for TableError {}

/// Rows with distinct sha1s, in the order they were inserted, within the caps.
#[derive(Debug, Clone, Default)]
pub struct Table {
    rows: Vec<Row>,
    /// Each row's index in `rows`, by sha1.
    index: HashMap<String, usize>,
    bytes: usize,
}

impl PartialEq for Table {
    fn eq(&self, other: &Table) -> bool {
        self.rows == other.rows
    }
}

impl Eq for Table {}

impl Table {
    pub fn new() -> Table {
        Table {
            rows: Vec::new(),
            index: HashMap::new(),
            bytes: HEADER_LEN,
        }
    }

    pub fn rows(&self) -> &[Row] {
        &self.rows
    }

    pub fn len(&self) -> usize {
        self.rows.len()
    }

    pub fn is_empty(&self) -> bool {
        self.rows.is_empty()
    }

    /// The row of `sha1` (lowercase hex), if any.
    pub fn get(&self, sha1: &str) -> Option<&Row> {
        self.index.get(sha1).map(|&i| &self.rows[i])
    }

    /// Adds a row that passes [`Row::check`] (the caller has checked it). **The first row of a
    /// sha1 wins:** a row whose sha1 is already in the table changes nothing and answers
    /// `Ok(false)`. A row that would pass a cap is the error and the table is unchanged.
    pub fn insert(&mut self, row: Row) -> Result<bool, TableError> {
        if self.index.contains_key(&row.sha1) {
            return Ok(false);
        }
        if self.rows.len() == MAX_ENTRIES {
            return Err(TableError::TooManyEntries);
        }
        let bytes = self.bytes + row.encoded_len();
        if bytes > MAX_TABLE_BYTES {
            return Err(TableError::TooLarge);
        }
        self.bytes = bytes;
        self.index.insert(row.sha1.clone(), self.rows.len());
        self.rows.push(row);
        Ok(true)
    }

    /// The encoded size, at most [`MAX_TABLE_BYTES`].
    pub fn encoded_len(&self) -> usize {
        self.bytes
    }
}

fn put_str(out: &mut Vec<u8>, s: &str) {
    // Every string of a table is within its cap (Row::check), far below u16::MAX.
    out.extend_from_slice(&(s.len() as u16).to_le_bytes());
    out.extend_from_slice(s.as_bytes());
}

/// The table's bytes, exactly [`Table::encoded_len`] of them.
pub fn encode(table: &Table) -> Vec<u8> {
    let mut out = Vec::with_capacity(table.encoded_len());
    out.extend_from_slice(&MAGIC);
    out.push(VERSION);
    // At most MAX_ENTRIES rows (Table::insert), which fits a u32.
    out.extend_from_slice(&(table.rows.len() as u32).to_le_bytes());
    for row in &table.rows {
        out.extend_from_slice(row.sha1.as_bytes());
        out.push(u8::from(row.crc32.is_some()));
        out.extend_from_slice(&row.crc32.unwrap_or(0).to_le_bytes());
        put_str(&mut out, &row.title);
        put_str(&mut out, &row.region);
        put_str(&mut out, &row.serial);
    }
    out
}

/// The table of [`encode`]'s bytes, with every rule checked again.
pub fn decode(bytes: &[u8]) -> Result<Table, WireError> {
    if bytes.len() > MAX_TABLE_BYTES {
        return Err(WireError("the table is over its byte cap"));
    }
    let mut c = Cursor::new(bytes);
    if c.array::<4>()? != MAGIC {
        return Err(WireError("not a table"));
    }
    if c.u8()? != VERSION {
        return Err(WireError("unknown version"));
    }
    let count = c.u32()? as usize;
    if count > MAX_ENTRIES {
        return Err(WireError("the table is over its row cap"));
    }
    let mut table = Table::new();
    for _ in 0..count {
        let sha1 = std::str::from_utf8(c.take(SHA1_LEN)?)
            .map_err(|_| WireError("a sha1 is not hex"))?
            .to_owned();
        let crc32 = match (c.u8()?, c.u32()?) {
            (0, 0) => None,
            (0, _) => return Err(WireError("a crc32 without its flag")),
            (1, crc) => Some(crc),
            _ => return Err(WireError("unknown crc32 flag")),
        };
        let row = Row {
            sha1,
            crc32,
            title: c.str(MAX_TITLE)?,
            region: c.str(MAX_REGION)?,
            serial: c.str(MAX_SERIAL)?,
        };
        row.check().map_err(WireError)?;
        // Within the caps by construction: the count and the byte cap are checked above.
        if !table
            .insert(row)
            .map_err(|_| WireError("the table is over a cap"))?
        {
            return Err(WireError("a sha1 is written twice"));
        }
    }
    c.end()?;
    Ok(table)
}

#[cfg(test)]
mod tests {
    use super::*;

    pub(crate) fn row(n: u32, title: &str) -> Row {
        Row {
            sha1: format!("{n:040x}"),
            crc32: Some(n),
            title: title.into(),
            region: "USA".into(),
            serial: String::new(),
        }
    }

    fn table(rows: &[Row]) -> Table {
        let mut t = Table::new();
        for r in rows {
            assert!(t.insert(r.clone()).unwrap());
        }
        t
    }

    #[test]
    fn a_table_round_trips_and_its_length_is_exact() {
        let mut no_crc = row(3, "Pok\u{e9}mon (Japan)");
        no_crc.crc32 = None;
        no_crc.serial = "SLPS-01204".into();
        no_crc.region = String::new();
        let t = table(&[row(1, "Super Game (USA)"), row(2, "B"), no_crc]);
        let bytes = encode(&t);
        assert_eq!(bytes.len(), t.encoded_len());
        assert_eq!(&bytes[..5], b"RFTB\x01");
        let back = decode(&bytes).unwrap();
        assert_eq!(back, t);
        assert_eq!(back.get(&format!("{:040x}", 3)).unwrap().crc32, None);
        assert_eq!(decode(&encode(&Table::new())).unwrap().len(), 0);
    }

    #[test]
    fn the_first_row_of_a_sha1_wins() {
        let mut t = Table::new();
        assert_eq!(t.insert(row(1, "First")), Ok(true));
        assert_eq!(t.insert(row(1, "Second")), Ok(false));
        assert_eq!(t.len(), 1);
        assert_eq!(t.get(&format!("{:040x}", 1)).unwrap().title, "First");
        assert_eq!(t.encoded_len(), encode(&t).len());
    }

    #[test]
    fn the_row_cap_refuses_the_next_row() {
        let mut t = Table::new();
        for n in 0..MAX_ENTRIES as u32 {
            assert_eq!(t.insert(row(n, "T")), Ok(true));
        }
        assert_eq!(
            t.insert(row(u32::MAX, "T")),
            Err(TableError::TooManyEntries)
        );
        // A duplicate is still no error at the cap: it changes nothing.
        assert_eq!(t.insert(row(0, "T")), Ok(false));
        assert_eq!(decode(&encode(&t)).unwrap().len(), MAX_ENTRIES);
    }

    #[test]
    fn the_byte_cap_refuses_the_next_row() {
        let long = "t".repeat(MAX_TITLE);
        let mut t = Table::new();
        let mut n = 0;
        let err = loop {
            match t.insert(row(n, &long)) {
                Ok(true) => n += 1,
                other => break other,
            }
        };
        assert_eq!(err, Err(TableError::TooLarge));
        assert!(t.encoded_len() <= MAX_TABLE_BYTES);
        assert!(t.encoded_len() + row(n, &long).encoded_len() > MAX_TABLE_BYTES);
    }

    #[test]
    fn a_row_off_its_rules_is_named() {
        let good = row(1, "T");
        assert_eq!(good.check(), Ok(()));
        let mut bad = good.clone();
        bad.sha1 = bad.sha1.to_uppercase().replace('0', "A");
        assert!(bad.check().unwrap_err().contains("sha1"));
        for title in ["", "a\u{7}b", "a\u{202e}b", &"t".repeat(MAX_TITLE + 1)] {
            let mut bad = good.clone();
            bad.title = title.into();
            assert!(bad.check().unwrap_err().contains("title"), "{title:?}");
        }
        let mut bad = good.clone();
        bad.region = "r".repeat(MAX_REGION + 1);
        assert!(bad.check().unwrap_err().contains("region"));
        let mut bad = good.clone();
        bad.serial = "a\nb".into();
        assert!(bad.check().unwrap_err().contains("serial"));
    }

    #[test]
    fn a_decoder_refuses_what_is_off_the_encoding() {
        let good = encode(&table(&[row(1, "A"), row(2, "B")]));
        assert!(decode(&good).is_ok());
        let refuse = |bytes: &[u8], why: &'static str| {
            assert_eq!(decode(bytes), Err(WireError(why)), "{why}");
        };
        let mut b = good.clone();
        b[0] = b'X';
        refuse(&b, "not a table");
        let mut b = good.clone();
        b[4] = 2;
        refuse(&b, "unknown version");
        let mut b = good.clone();
        b[5..9].copy_from_slice(&(MAX_ENTRIES as u32 + 1).to_le_bytes());
        refuse(&b, "the table is over its row cap");
        refuse(&good[..good.len() - 1], "the message is cut short");
        refuse(&good[..3], "the message is cut short");
        let mut b = good.clone();
        b.push(0);
        refuse(&b, "bytes after the end");
        // The count says three rows, two follow.
        let mut b = good.clone();
        b[5] = 3;
        refuse(&b, "the message is cut short");
        // Row 2 carries row 1's sha1.
        let mut b = good.clone();
        let second = HEADER_LEN + row(1, "A").encoded_len();
        b[second..second + SHA1_LEN].copy_from_slice(format!("{:040x}", 1).as_bytes());
        refuse(&b, "a sha1 is written twice");
        // A flag that is neither 0 nor 1, and a crc32 under flag 0.
        let mut b = good.clone();
        b[HEADER_LEN + SHA1_LEN] = 2;
        refuse(&b, "unknown crc32 flag");
        let mut b = good.clone();
        b[HEADER_LEN + SHA1_LEN] = 0;
        refuse(&b, "a crc32 without its flag");
        // An uppercase sha1 and a title with a control character are off the row rules.
        let mut b = good.clone();
        b[HEADER_LEN] = b'A';
        refuse(&b, "a sha1 that is not 40 lowercase hex digits");
        let mut b = good.clone();
        b[HEADER_LEN + SHA1_LEN + 5 + 2] = 0x07;
        refuse(&b, "a title that is empty, too long or not plain text");
        refuse(
            &vec![0u8; MAX_TABLE_BYTES + 1],
            "the table is over its byte cap",
        );
        refuse(&[], "the message is cut short");
    }
}
