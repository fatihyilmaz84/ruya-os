//! Hostile dats (ADR-048 A14 point 2, RUY-1417): a dat is untrusted bytes from the network. Each
//! cap and each refusal of `ruya_romfetch::dat::parse` is held here, on synthetic dats in the
//! shape of the real libretro-database files (no real dat content is committed).

use ruya_romfetch::dat::{parse, DatError, MAX_DAT_BYTES, MAX_LINE, MAX_ROMS_PER_GAME};
use ruya_romfetch_wire::table::{TableError, MAX_ENTRIES, MAX_TITLE};

const HEADER: &str = "clrmamepro (\n\tname \"Nintendo - Nintendo Entertainment System\"\n\tversion \"2026.11.14\"\n)\n\n";

fn sha1(n: u32) -> String {
    format!("{n:040X}")
}

/// One game with one rom, in the real files' layout.
fn game(n: u32, title: &str) -> String {
    format!(
        "game (\n\tname \"{title}\"\n\tregion \"USA\"\n\trom ( name \"r.nes\" size 16 crc {n:08X} md5 00 sha1 {} )\n)\n",
        sha1(n)
    )
}

fn dat(games: &[String]) -> String {
    format!("{HEADER}{}", games.concat())
}

#[test]
fn a_good_dat_gives_its_rows() {
    let text = format!(
        "{HEADER}game (\n\tname \"Disc Game (Japan)\"\n\tregion \"Japan\"\n\tserial \"SLPS-00001\"\n\trom ( name \"a (Track 1).bin\" size 1 crc 8ACD8FB1 sha1 {} serial \"SLPS-00002\" )\n\trom ( name \"a (Track 2).bin\" size 1 sha1 {} )\n)\n{}",
        sha1(1),
        sha1(2),
        game(3, "Pok\u{e9}mon & Friends (USA)")
    );
    let p = parse(text.as_bytes()).unwrap();
    assert_eq!((p.duplicates, p.invalid), (0, 0));
    let rows = p.table.rows();
    assert_eq!(rows.len(), 3);
    assert_eq!(rows[0].sha1, sha1(1).to_lowercase());
    assert_eq!(rows[0].crc32, Some(0x8acd_8fb1));
    assert_eq!(rows[0].title, "Disc Game (Japan)");
    assert_eq!(rows[0].region, "Japan");
    // A rom's own serial wins over its game's; a rom without one takes the game's.
    assert_eq!(rows[0].serial, "SLPS-00002");
    assert_eq!(rows[1].serial, "SLPS-00001");
    assert_eq!(rows[1].crc32, None);
    assert_eq!(rows[2].title, "Pok\u{e9}mon & Friends (USA)");
    assert_eq!(rows[2].serial, "");
    // Other blocks and keys are skipped; CRLF line ends are read.
    let other = format!(
        "resource (\n\tname \"x\"\n\tsample ( name y )\n)\n{}",
        dat(&[game(4, "T")]).replace('\n', "\r\n")
    );
    assert_eq!(parse(other.as_bytes()).unwrap().table.len(), 1);
}

#[test]
fn a_huge_line_refuses_the_dat() {
    let at_cap = format!("\tdescription \"{}\"", "d".repeat(MAX_LINE - 15));
    assert_eq!(at_cap.len(), MAX_LINE);
    let ok = format!("clrmamepro (\n{at_cap}\n)\n{}", game(1, "T"));
    assert!(parse(ok.as_bytes()).is_ok());
    let over = format!("clrmamepro (\n{at_cap}d\n)\n{}", game(1, "T"));
    assert_eq!(
        parse(over.as_bytes()),
        Err(DatError::LineTooLong { line: 2 })
    );
    // One line without any newline, as a hostile server would send it.
    let flat = dat(&[game(1, "T")]).replace('\n', " ") + &" ".repeat(MAX_LINE);
    assert_eq!(
        parse(flat.as_bytes()),
        Err(DatError::LineTooLong { line: 1 })
    );
}

/// The one rule for duplicate keys: the first wins, for a field in a block and for a sha1.
#[test]
fn duplicate_keys_keep_the_first() {
    let text = format!(
        "{HEADER}game (\n\tname \"First\"\n\tname \"Second\"\n\tregion \"USA\"\n\tregion \"Japan\"\n\trom ( crc 00000001 crc 00000002 sha1 {} sha1 {} )\n)\n{}{}",
        sha1(1),
        sha1(9),
        game(1, "Again"),
        game(2, "Other")
    );
    let p = parse(text.as_bytes()).unwrap();
    assert_eq!(p.duplicates, 1);
    let rows = p.table.rows();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].title, "First");
    assert_eq!(rows[0].region, "USA");
    assert_eq!(rows[0].crc32, Some(1));
    assert_eq!(rows[0].sha1, sha1(1).to_lowercase());
    assert!(p.table.get(&sha1(9).to_lowercase()).is_none());
    assert_eq!(rows[1].title, "Other");
    // The same sha1 in upper and lower case is one key.
    let text = dat(&[
        game(5, "A"),
        game(5, "B").replace(&sha1(5), &sha1(5).to_lowercase()),
    ]);
    let p = parse(text.as_bytes()).unwrap();
    assert_eq!((p.table.len(), p.duplicates), (1, 1));
}

#[test]
fn invalid_utf8_refuses_the_dat() {
    let mut bytes = dat(&[game(1, "T")]).into_bytes();
    let at = bytes.iter().position(|&b| b == b'T').unwrap();
    bytes[at] = 0xff;
    assert_eq!(parse(&bytes), Err(DatError::NotUtf8));
    // An overlong encoding and a lone surrogate are not UTF-8 either.
    for bad in [&[0xc0u8, 0xaf][..], &[0xed, 0xa0, 0x80]] {
        let mut bytes = dat(&[game(1, "T")]).into_bytes();
        bytes.extend_from_slice(bad);
        assert_eq!(parse(&bytes), Err(DatError::NotUtf8));
    }
}

#[test]
fn over_the_entry_cap_refuses_the_dat() {
    let games: Vec<String> = (0..=MAX_ENTRIES as u32).map(|n| game(n, "T")).collect();
    let text = dat(&games);
    assert!(text.len() < MAX_DAT_BYTES);
    assert_eq!(
        parse(text.as_bytes()),
        Err(DatError::Table(TableError::TooManyEntries))
    );
    // At the cap it is read.
    let text = dat(&games[..MAX_ENTRIES]);
    assert_eq!(parse(text.as_bytes()).unwrap().table.len(), MAX_ENTRIES);
}

#[test]
fn over_the_byte_caps_refuses_the_dat() {
    let mut text = dat(&[game(1, "T")]);
    text.push_str(&"\n".repeat(MAX_DAT_BYTES - text.len()));
    assert!(parse(text.as_bytes()).is_ok());
    text.push('\n');
    assert_eq!(parse(text.as_bytes()), Err(DatError::TooLarge));
    // Rows with the longest titles pass the table's byte cap before its row cap.
    let long = "t".repeat(MAX_TITLE);
    let games: Vec<String> = (0..MAX_ENTRIES as u32).map(|n| game(n, &long)).collect();
    let text = dat(&games);
    assert!(text.len() < MAX_DAT_BYTES);
    assert_eq!(
        parse(text.as_bytes()),
        Err(DatError::Table(TableError::TooLarge))
    );
}

/// A dat cut anywhere never gives a row with a cut value: each prefix is refused, or (cut between
/// two games, where the bytes alone cannot tell) gives the first rows of the whole dat exactly.
/// The download's length is the HTTPS client's check (RUY-1423).
#[test]
fn truncated_input_never_gives_a_cut_row() {
    let text = format!(
        "{HEADER}game (\n\tname \"Disc Game (Japan)\"\n\tserial \"S-1\"\n\trom ( crc 8ACD8FB1 sha1 {} )\n\trom ( sha1 {} )\n)\n{}{}",
        sha1(1),
        sha1(2),
        game(3, "Second (USA)"),
        game(4, "Third (USA)")
    );
    let whole = parse(text.as_bytes()).unwrap().table;
    let mut refused = 0;
    for cut in 0..text.len() {
        match parse(&text.as_bytes()[..cut]) {
            Ok(p) => {
                let rows = p.table.rows();
                assert_eq!(rows, &whole.rows()[..rows.len()], "cut at {cut}");
                // Only a cut after the last `)` keeps every row.
                assert!(
                    rows.len() < whole.len() || cut >= text.trim_end().len(),
                    "cut at {cut}"
                );
            }
            Err(DatError::Truncated | DatError::Empty) => refused += 1,
            Err(e) => panic!("cut at {cut}: {e}"),
        }
    }
    assert!(refused > text.len() * 9 / 10, "{refused} of {}", text.len());
    // Inside a string and inside a block.
    assert_eq!(parse(b"game (\n\tname \"Cut"), Err(DatError::Truncated));
    assert_eq!(parse(b"game (\n\tname \"T\"\n"), Err(DatError::Truncated));
    assert_eq!(parse(b"game (\n\tname"), Err(DatError::Truncated));
    assert_eq!(parse(b"game"), Err(DatError::Truncated));
}

#[test]
fn what_is_off_the_grammar_refuses_the_dat() {
    let malformed = |text: &str, what: &str| match parse(text.as_bytes()) {
        Err(DatError::Malformed { what: got, .. }) => assert_eq!(got, what, "{text:?}"),
        other => panic!("{text:?}: {other:?}"),
    };
    // What a web server answers instead of a dat.
    malformed("404: Not Found", "a block name without its block");
    malformed(
        "<!DOCTYPE html>\n<html><body>x</body></html>",
        "a block name without its block",
    );
    malformed(") game ( )", "a block without its name");
    malformed("\"game\" ( )", "a block without its name");
    malformed("game ( \"name\" \"T\" )", "a string where a key belongs");
    malformed("game ( name )", "a key without its value");
    malformed("game ( ( name \"T\" ) )", "a block where a key belongs");
    malformed("game ( name \"a\nb\" )", "a string runs past its line");
    malformed(
        "game ( name \"T\" rom ( sha1 x deep ( a b ) ) )",
        "a block nested too deep",
    );
    malformed(
        "game ( name \"T\" video ( a ( b c ) ) )",
        "a block nested too deep",
    );
    malformed("clrmamepro ( a ( b ( c d ) ) )", "a block nested too deep");
    // The line of a refusal is the one it is on.
    assert_eq!(
        parse(b"clrmamepro (\n)\ngame (\n\tname )\n)"),
        Err(DatError::Malformed {
            line: 4,
            what: "a key without its value"
        })
    );
    // Too many roms in one game.
    let roms: String = (0..=MAX_ROMS_PER_GAME as u32)
        .map(|n| format!("\trom ( sha1 {} )\n", sha1(n)))
        .collect();
    malformed(
        &format!("game (\n\tname \"T\"\n{roms})\n"),
        "a game with too many roms",
    );
    let roms: String = (0..MAX_ROMS_PER_GAME as u32)
        .map(|n| format!("\trom ( sha1 {} )\n", sha1(n)))
        .collect();
    let p = parse(format!("game (\n\tname \"T\"\n{roms})\n").as_bytes()).unwrap();
    assert_eq!(p.table.len(), MAX_ROMS_PER_GAME);
}

#[test]
fn a_dat_without_a_row_is_refused() {
    assert_eq!(parse(b""), Err(DatError::Empty));
    assert_eq!(parse(HEADER.as_bytes()), Err(DatError::Empty));
    assert_eq!(
        parse(b"game ( name \"T\" rom ( crc 00000001 ) )"),
        Err(DatError::Empty)
    );
}

/// A bad value drops its row, never the dat: no sha1, a bad hash, no title, a control
/// character or a direction override, a value over its cap.
#[test]
fn a_bad_value_drops_its_row() {
    let good = game(1, "Good");
    let mut games = vec![good.clone()];
    games.push("game ( name \"No sha1\" rom ( crc 00000002 ) )\n".into());
    games.push(format!(
        "game ( name \"Short\" rom ( sha1 {} ) )\n",
        &sha1(3)[1..]
    ));
    games.push(format!(
        "game ( name \"Crc\" rom ( crc XYZ sha1 {} ) )\n",
        sha1(4)
    ));
    games.push(format!(
        "game ( region \"USA\" rom ( sha1 {} ) )\n",
        sha1(5)
    ));
    games.push(game(6, "Bell\u{7}"));
    games.push(game(7, "Esc\u{1b}[2J"));
    games.push(game(8, "Rtl\u{202e}"));
    games.push(game(9, &"t".repeat(MAX_TITLE + 1)));
    games.push(game(10, "")); // an empty title
    games.push(format!(
        "game ( name \"Region\" region \"{}\" rom ( sha1 {} ) )\n",
        "r".repeat(65),
        sha1(11)
    ));
    let p = parse(dat(&games).as_bytes()).unwrap();
    assert_eq!(p.table.len(), 1);
    assert_eq!(p.table.rows()[0].title, "Good");
    assert_eq!(p.invalid, games.len() - 1);
    // The longest title is kept.
    let p = parse(dat(&[game(1, &"t".repeat(MAX_TITLE))]).as_bytes()).unwrap();
    assert_eq!(p.table.len(), 1);
}

/// What the helper hands on round-trips through the wire `ruya-gamedata` reads.
#[test]
fn a_parsed_table_crosses_the_wire() {
    let games: Vec<String> = (0..100)
        .map(|n| game(n, &format!("Game {n} (USA)")))
        .collect();
    let p = parse(dat(&games).as_bytes()).unwrap();
    let bytes = ruya_romfetch_wire::table::encode(&p.table);
    assert_eq!(ruya_romfetch_wire::table::decode(&bytes).unwrap(), p.table);
}
