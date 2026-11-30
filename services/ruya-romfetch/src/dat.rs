//! The clrmamepro dat parser (ADR-048 A14 point 2): a libretro-database `metadat/` file, which is
//! untrusted bytes from the network, into a [`Table`].
//!
//! **Grammar.** Tokens are `(`, `)`, a quoted string (no escapes; it ends at the next `"` on the
//! same line) and a bare word, separated by white space. The file is a sequence of blocks,
//! `<word> ( <field>* )`, and a field is `<word> <value>` where a value is a word, a string or a
//! nested block; a block's name and a key are bare words, never strings. `game` blocks give rows;
//! every other block (`clrmamepro`, `resource`, ...) is read and skipped. In a game, `name` is the title, `region` and `serial` its own, and each
//! `rom ( ... )` block one row by its `sha1`, with its `crc` and its own `serial` (which wins over
//! the game's). Every other key is skipped. As checked on 2026-11-30 (RUY-1417):
//!
//! ```text
//! game (
//!     name "'98 Koushien - Koukou Yakyuu Simulation (Japan)"
//!     region "Japan"
//!     serial "SLPS-01204"
//!     rom ( name "... (Japan).bin" size 583415952 crc 8ACD8FB1 md5 39A9... sha1 782C... serial "SLPS-01204" )
//! )
//! ```
//!
//! **Caps** (named, each refuses the whole dat): [`MAX_DAT_BYTES`], [`MAX_LINE`], [`MAX_DEPTH`],
//! [`MAX_ROMS_PER_GAME`], and the table's `MAX_ENTRIES` and `MAX_TABLE_BYTES`.
//!
//! **The whole dat is refused** when it is over a cap, not UTF-8, cut short (it ends inside a
//! block or a string), off the grammar, or gives no row at all: a dat is all or nothing, and a
//! cut never gives a row with a cut value. A cut between two blocks leaves a shorter dat that the
//! bytes alone cannot tell from a whole one; the download's length is the HTTPS client's check
//! (RUY-1423).
//!
//! **A row is dropped** (counted in [`Parsed::invalid`]) when its rom has no sha1, its sha1 is
//! not 40 hex digits, its crc is not 8 hex digits, its game has no name, or a value is off
//! [`ruya_romfetch_wire::table::Row::check`] (a control character, over its cap).
//!
//! **Duplicate keys: the first wins, everywhere.** A field written twice in one block keeps its
//! first value, and a sha1 in a second rom keeps the first rom's row (counted in
//! [`Parsed::duplicates`]). The real Redump PlayStation dat lists 3348 roms twice under the same
//! title with another serial, so refusing duplicates would refuse a real dat.

use ruya_romfetch_wire::table::{Row, Table, TableError};

/// The largest dat read, in bytes (the largest checked on 2026-11-30, Sony - PlayStation 2, is
/// 4.2 MB).
pub const MAX_DAT_BYTES: usize = 32 * 1024 * 1024;
/// The longest line, in bytes, without its `\n` (the longest checked is 298 bytes).
pub const MAX_LINE: usize = 4096;
/// The deepest block: a `rom` block inside a `game` block.
pub const MAX_DEPTH: usize = 2;
/// The most `rom` blocks in one game (an entry has at most 128 members, ADR-048 A10 point 3).
pub const MAX_ROMS_PER_GAME: usize = 256;

/// Why a dat is refused whole.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DatError {
    /// More than [`MAX_DAT_BYTES`].
    TooLarge,
    /// A line longer than [`MAX_LINE`] (1-based).
    LineTooLong { line: usize },
    /// Not UTF-8.
    NotUtf8,
    /// It ends inside a block or a string.
    Truncated,
    /// Off the grammar at a line (1-based): the rule it breaks.
    Malformed { line: usize, what: &'static str },
    /// Its table would pass a cap.
    Table(TableError),
    /// No game gave a row.
    Empty,
}

impl std::fmt::Display for DatError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            DatError::TooLarge => write!(f, "more than {MAX_DAT_BYTES} bytes"),
            DatError::LineTooLong { line } => {
                write!(f, "line {line} is longer than {MAX_LINE} bytes")
            }
            DatError::NotUtf8 => f.write_str("not UTF-8"),
            DatError::Truncated => f.write_str("cut short"),
            DatError::Malformed { line, what } => write!(f, "line {line}: {what}"),
            DatError::Table(e) => write!(f, "its table has {e}"),
            DatError::Empty => f.write_str("no game gives a row"),
        }
    }
}

impl std::error::Error for DatError {}

/// A dat's table and what was left out of it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Parsed {
    pub table: Table,
    /// Roms whose sha1 an earlier rom had (the first wins).
    pub duplicates: usize,
    /// Roms dropped for a missing or invalid value.
    pub invalid: usize,
}

/// The table of a dat's bytes, or why the whole dat is refused.
pub fn parse(bytes: &[u8]) -> Result<Parsed, DatError> {
    if bytes.len() > MAX_DAT_BYTES {
        return Err(DatError::TooLarge);
    }
    for (n, line) in bytes.split(|&b| b == b'\n').enumerate() {
        if line.len() > MAX_LINE {
            return Err(DatError::LineTooLong { line: n + 1 });
        }
    }
    let text = std::str::from_utf8(bytes).map_err(|_| DatError::NotUtf8)?;
    let mut p = Parser {
        lexer: Lexer {
            rest: text,
            line: 1,
        },
        out: Parsed {
            table: Table::new(),
            duplicates: 0,
            invalid: 0,
        },
    };
    p.file()?;
    if p.out.table.is_empty() {
        return Err(DatError::Empty);
    }
    Ok(p.out)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Token<'a> {
    Open,
    Close,
    /// A bare word.
    Word(&'a str),
    /// The inside of a quoted string.
    Str(&'a str),
}

struct Lexer<'a> {
    rest: &'a str,
    line: usize,
}

impl<'a> Lexer<'a> {
    fn malformed(&self, what: &'static str) -> DatError {
        DatError::Malformed {
            line: self.line,
            what,
        }
    }

    /// The next token, `None` at the end.
    fn next(&mut self) -> Result<Option<Token<'a>>, DatError> {
        let skipped = self
            .rest
            .find(|c: char| !matches!(c, ' ' | '\t' | '\r' | '\n'))
            .unwrap_or(self.rest.len());
        self.line += self.rest[..skipped].matches('\n').count();
        self.rest = &self.rest[skipped..];
        let Some(first) = self.rest.chars().next() else {
            return Ok(None);
        };
        let (token, len) = match first {
            '(' => (Token::Open, 1),
            ')' => (Token::Close, 1),
            '"' => {
                let inner = &self.rest[1..];
                let Some(end) = inner.find(['"', '\n']) else {
                    return Err(DatError::Truncated);
                };
                if inner.as_bytes()[end] == b'\n' {
                    return Err(self.malformed("a string runs past its line"));
                }
                (Token::Str(&inner[..end]), end + 2)
            }
            _ => {
                let end = self
                    .rest
                    .find([' ', '\t', '\r', '\n', '(', ')', '"'])
                    .unwrap_or(self.rest.len());
                (Token::Word(&self.rest[..end]), end)
            }
        };
        self.rest = &self.rest[len..];
        Ok(Some(token))
    }

    /// The next token; the end of the file here is a dat cut short.
    fn expect(&mut self) -> Result<Token<'a>, DatError> {
        self.next()?.ok_or(DatError::Truncated)
    }
}

/// One rom block's fields (the first of each wins).
#[derive(Default)]
struct Rom<'a> {
    sha1: Option<&'a str>,
    crc: Option<&'a str>,
    serial: Option<&'a str>,
}

/// Sets `slot` unless a value is there already: the first wins.
fn first<'a>(slot: &mut Option<&'a str>, value: &'a str) {
    slot.get_or_insert(value);
}

struct Parser<'a> {
    lexer: Lexer<'a>,
    out: Parsed,
}

/// What a field's value is.
enum Value<'a> {
    Text(&'a str),
    /// A nested block whose `(` has been read.
    Block,
}

impl<'a> Parser<'a> {
    /// The next field of the block being read (`None` at its `)`): its key and value.
    fn field(&mut self) -> Result<Option<(&'a str, Value<'a>)>, DatError> {
        let key = match self.lexer.expect()? {
            Token::Close => return Ok(None),
            Token::Word(key) => key,
            Token::Open => return Err(self.lexer.malformed("a block where a key belongs")),
            Token::Str(_) => return Err(self.lexer.malformed("a string where a key belongs")),
        };
        let value = match self.lexer.expect()? {
            Token::Word(v) | Token::Str(v) => Value::Text(v),
            Token::Open => Value::Block,
            Token::Close => return Err(self.lexer.malformed("a key without its value")),
        };
        Ok(Some((key, value)))
    }

    /// The file: blocks to its end.
    fn file(&mut self) -> Result<(), DatError> {
        while let Some(token) = self.lexer.next()? {
            let Token::Word(name) = token else {
                return Err(self.lexer.malformed("a block without its name"));
            };
            if self.lexer.expect()? != Token::Open {
                return Err(self.lexer.malformed("a block name without its block"));
            }
            if name == "game" {
                self.game()?;
            } else {
                self.skip(1)?;
            }
        }
        Ok(())
    }

    /// Reads to the end of a block at `depth` whose `(` has been read, keeping nothing.
    fn skip(&mut self, depth: usize) -> Result<(), DatError> {
        while let Some((_, value)) = self.field()? {
            if let Value::Block = value {
                if depth == MAX_DEPTH {
                    return Err(self.lexer.malformed("a block nested too deep"));
                }
                self.skip(depth + 1)?;
            }
        }
        Ok(())
    }

    /// A game block whose `(` has been read: its rows into the table.
    fn game(&mut self) -> Result<(), DatError> {
        let (mut name, mut region, mut serial) = (None, None, None);
        let mut roms: Vec<Rom<'a>> = Vec::new();
        while let Some((key, value)) = self.field()? {
            match (key, value) {
                ("rom", Value::Block) => {
                    if roms.len() == MAX_ROMS_PER_GAME {
                        return Err(self.lexer.malformed("a game with too many roms"));
                    }
                    roms.push(self.rom()?);
                }
                (_, Value::Block) => self.skip(MAX_DEPTH)?,
                ("name", Value::Text(v)) => first(&mut name, v),
                ("region", Value::Text(v)) => first(&mut region, v),
                ("serial", Value::Text(v)) => first(&mut serial, v),
                (_, Value::Text(_)) => {}
            }
        }
        for rom in roms {
            let row = name.and_then(|title| row(title, region, serial, &rom));
            let Some(row) = row.filter(|r| r.check().is_ok()) else {
                self.out.invalid += 1;
                continue;
            };
            if !self.out.table.insert(row).map_err(DatError::Table)? {
                self.out.duplicates += 1;
            }
        }
        Ok(())
    }

    /// A rom block whose `(` has been read.
    fn rom(&mut self) -> Result<Rom<'a>, DatError> {
        let mut rom = Rom::default();
        while let Some((key, value)) = self.field()? {
            match (key, value) {
                (_, Value::Block) => {
                    return Err(self.lexer.malformed("a block nested too deep"));
                }
                ("sha1", Value::Text(v)) => first(&mut rom.sha1, v),
                ("crc", Value::Text(v)) => first(&mut rom.crc, v),
                ("serial", Value::Text(v)) => first(&mut rom.serial, v),
                (_, Value::Text(_)) => {}
            }
        }
        Ok(rom)
    }
}

/// The row of one rom of a game, `None` when its sha1 is missing or not 40 hex digits or its crc
/// is not 8 hex digits. The rest is [`Row::check`]'s.
fn row(title: &str, region: Option<&str>, serial: Option<&str>, rom: &Rom) -> Option<Row> {
    let hex = |s: &str, len: usize| s.len() == len && s.bytes().all(|b| b.is_ascii_hexdigit());
    let sha1 = rom.sha1.filter(|s| hex(s, ruya_ids::SHA1_HEX))?;
    let crc32 = match rom.crc {
        Some(crc) if hex(crc, 8) => Some(u32::from_str_radix(crc, 16).ok()?),
        Some(_) => return None,
        None => None,
    };
    Some(Row {
        sha1: sha1.to_ascii_lowercase(),
        crc32,
        title: title.to_owned(),
        region: region.unwrap_or("").to_owned(),
        serial: rom.serial.or(serial).unwrap_or("").to_owned(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_rom_row_takes_its_own_serial_over_the_games() {
        let rom = Rom {
            sha1: Some("782C50827BF4CF8FE5530B64B188A2D43C75B0E0"),
            crc: Some("8acd8fb1"),
            serial: Some("SLPS-1"),
        };
        let r = row("T", Some("Japan"), Some("SLPS-0"), &rom).unwrap();
        assert_eq!(r.sha1, "782c50827bf4cf8fe5530b64b188a2d43c75b0e0");
        assert_eq!(r.crc32, Some(0x8acd_8fb1));
        assert_eq!(r.serial, "SLPS-1");
        let rom = Rom {
            serial: None,
            crc: None,
            ..rom
        };
        let r = row("T", None, Some("SLPS-0"), &rom).unwrap();
        assert_eq!(
            (r.serial.as_str(), r.region.as_str(), r.crc32),
            ("SLPS-0", "", None)
        );
    }

    #[test]
    fn a_bad_hash_drops_the_row() {
        let ok = "782C50827BF4CF8FE5530B64B188A2D43C75B0E0";
        for (sha1, crc) in [
            (None, Some("8ACD8FB1")),
            (Some(&ok[1..]), Some("8ACD8FB1")),
            (Some("782C50827BF4CF8FE5530B64B188A2D43C75B0EG"), None),
            (Some(ok), Some("8ACD8FB")),
            (Some(ok), Some("+ACD8FB1")),
            (Some(ok), Some("8ACD8FBX")),
        ] {
            let rom = Rom {
                sha1,
                crc,
                serial: None,
            };
            assert_eq!(row("T", None, None, &rom), None, "{sha1:?} {crc:?}");
        }
    }
}
