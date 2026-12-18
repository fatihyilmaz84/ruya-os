//! The ROM zip profile (RUY-1868; ADR-048 A11 points 4 and 5): what zip tools of ROM
//! collections write is read, what a second reader could read differently is still refused.
//!
//! The owner's stick held a TorrentZip zip (an end-record comment `TORRENTZIPPED-83ADAD2A`, one
//! member deflated with flag 0x2, made by MS-DOS) that the scan listed as one problem and the
//! import never staged: `rom_zip()` was the `.play.zip` rules, which refuse any comment. Each
//! fixture here runs as a scan and as an import over the same drive (the parity: what the scan
//! lists, the import stages; what the import refuses for its structure, the scan refuses too),
//! and each one a ROM-only rule accepts is still refused under `ZipRules::PACKAGE`.

mod common;

use std::io::Cursor;

use common::*;
use ruya_play_format::{Source, ZipRules, ZipSource};
use ruya_romimport::limits::{Limits, MAX_JOURNALLED_PROBLEMS, MAX_ZIP_COMMENT};
use ruya_romimport::problem::Problem;

const AT: &str = "Games/fx.zip";

/// One zip on a drive and what the helper must make of it.
struct Fx {
    what: &'static str,
    zip: Vec<u8>,
    /// Every entry the import stages, by its path in the zip, with its bytes.
    games: Vec<(&'static str, Vec<u8>)>,
    /// The import's problems: (problem, entry in the zip, what the journal line says after it).
    problems: Vec<(Problem, &'static str, &'static str)>,
    /// Listed by the scan, refused by the import on the data (a scan reads headers: A16 point
    /// 2); a problem about one of them is the import's alone.
    on_data: Vec<&'static str>,
    /// What `ZipRules::PACKAGE` (a `.play.zip`) makes of the same bytes: `Ok`, or the code.
    package: Result<(), &'static str>,
}

fn rom(seed: &str) -> Vec<u8> {
    bytes(seed, 70_000)
}

fn fx(what: &'static str, zip: Vec<u8>) -> Fx {
    Fx {
        what,
        zip,
        games: Vec::new(),
        problems: Vec::new(),
        on_data: Vec::new(),
        package: Ok(()),
    }
}

impl Fx {
    fn game(mut self, inner: &'static str, data: Vec<u8>) -> Fx {
        self.games.push((inner, data));
        self
    }

    fn problem(mut self, p: Problem, inner: &'static str, why: &'static str) -> Fx {
        self.problems.push((p, inner, why));
        self
    }

    fn on_data(mut self, inner: &'static str) -> Fx {
        self.on_data.push(inner);
        self
    }

    fn package(mut self, code: &'static str) -> Fx {
        self.package = Err(code);
        self
    }
}

fn file_name(inner: &str) -> String {
    inner.rsplit('/').next().unwrap_or(inner).to_owned()
}

/// The fixture's scan and import, held to what it says, and to each other.
fn check(fx: &Fx) {
    let mut drive = FakeDrive::new();
    drive.file(AT, fx.zip.clone());
    let what = fx.what;

    let import = run(&drive);
    let mut staged: Vec<(String, Vec<u8>)> = import
        .entries()
        .iter()
        .map(|e| {
            assert_eq!(e.path, AT, "{what}: an entry from elsewhere");
            assert_eq!(e.members.len(), 1, "{what}: one member each");
            (e.inner.clone(), import.bytes(e.members[0].staged))
        })
        .collect();
    staged.sort();
    let mut want: Vec<(String, Vec<u8>)> = fx
        .games
        .iter()
        .map(|(n, d)| (n.to_string(), d.clone()))
        .collect();
    want.sort();
    assert_eq!(
        staged.iter().map(|(n, _)| n).collect::<Vec<_>>(),
        want.iter().map(|(n, _)| n).collect::<Vec<_>>(),
        "{what}: the entries imported"
    );
    assert!(staged == want, "{what}: the bytes staged");
    let problems: Vec<(Problem, String, String)> = fx
        .problems
        .iter()
        .map(|(p, inner, _)| (*p, AT.to_owned(), inner.to_string()))
        .collect();
    assert_eq!(import.problems(), problems, "{what}: the import's problems");
    // Each problem's journal line names it, the zip and the entry, and why.
    assert_eq!(
        import.journal.len(),
        fx.problems.len(),
        "{what}: {:?}",
        import.journal
    );
    for ((p, inner, why), line) in fx.problems.iter().zip(&import.journal) {
        let head = format!("problem {p}: {AT:?}");
        assert!(line.starts_with(&head), "{what}: {line}");
        if !inner.is_empty() {
            assert!(line.contains(&format!("entry {inner:?}")), "{what}: {line}");
        }
        assert!(line.contains(why), "{what}: {line} does not say {why}");
    }

    let scan = scan(&drive);
    let mut listed: Vec<String> = scan
        .scanned()
        .iter()
        .flat_map(|e| e.members.iter().map(|m| m.name.clone()))
        .collect();
    listed.sort();
    let mut expected: Vec<String> = fx
        .games
        .iter()
        .map(|(n, _)| *n)
        .chain(fx.on_data.iter().copied())
        .map(file_name)
        .collect();
    expected.sort();
    assert_eq!(
        listed, expected,
        "{what}: the scan lists what the import stages"
    );
    let scan_problems: Vec<(Problem, String, String)> = problems
        .iter()
        .filter(|(_, _, inner)| !fx.on_data.contains(&inner.as_str()))
        .cloned()
        .collect();
    assert_eq!(
        scan.problems(),
        scan_problems,
        "{what}: the scan refuses what the import refuses for the structure"
    );
    assert!(scan.staged().is_empty(), "{what}: the scan staged");

    let package = ZipSource::new(Cursor::new(fx.zip.clone()))
        .map(|_| ())
        .map_err(|p| p[0].code.clone());
    assert_eq!(
        package,
        fx.package.map_err(str::to_owned),
        "{what}: under the package rules"
    );
}

/// The owner's zip (Dell 0.0.123): a TorrentZip with one deflated member. It failed before
/// RUY-1868 (`zip.trailing_data` behind `bad-archive`, in the scan and the import alike).
#[test]
fn a_torrentzip_zip_is_scanned_and_imported() {
    let goku = rom("goku");
    let z = torrentzip(&[("Dragon Ball Z - The Legacy of Goku II (USA).gba", &goku)]);
    // The shape of the owner's file: a 22-byte comment after the end record, nothing after it;
    // the member deflated with flag 0x2, made by MS-DOS 0.0, no extra field.
    let comment = &z[z.len() - 22..];
    assert!(comment.starts_with(b"TORRENTZIPPED-"), "{comment:?}");
    assert_eq!(&z[z.len() - 24..z.len() - 22], &22u16.to_le_bytes());
    assert_eq!(&z[6..10], &[2, 0, 8, 0], "flag 0x2, method 8");
    check(
        &fx("torrentzip", z)
            .game("Dragon Ball Z - The Legacy of Goku II (USA).gba", goku)
            .package("zip.trailing_data"),
    );
}

fn descriptor(signature: bool, wide: bool) -> Option<Descriptor> {
    Some(Descriptor { signature, wide })
}

/// What zip tools of ROM collections write: each is scanned and imported.
#[test]
fn what_rom_zip_tools_write_is_read() {
    let g = rom("game");
    let mut fixtures = vec![
        fx(
            "stored",
            zip(&[Z {
                deflate: false,
                ..Z::file("Game.gb", g.clone())
            }]),
        )
        .game("Game.gb", g.clone()),
        fx("deflated", zip(&[Z::file("Game.gb", g.clone())])).game("Game.gb", g.clone()),
        fx(
            "zip64 sizes and end",
            zip_with(
                &[Z {
                    zip64: true,
                    ..Z::file("Game.gb", g.clone())
                }],
                &End {
                    zip64: true,
                    ..End::default()
                },
            ),
        )
        .game("Game.gb", g.clone()),
        fx(
            "a comment",
            zip_with(
                &[Z::file("Game.gb", g.clone())],
                &End {
                    comment: b"Made by a ROM manager".to_vec(),
                    ..End::default()
                },
            ),
        )
        .game("Game.gb", g.clone())
        .package("zip.trailing_data"),
        fx(
            "a comment at the cap",
            zip_with(
                &[Z::file("Game.gb", g.clone())],
                &End {
                    comment: vec![b'c'; usize::from(MAX_ZIP_COMMENT)],
                    ..End::default()
                },
            ),
        )
        .game("Game.gb", g.clone())
        .package("zip.trailing_data"),
        fx(
            "a comment after a ZIP64 end",
            zip_with(
                &[Z::file("Game.gb", g.clone())],
                &End {
                    comment: b"TORRENTZIPPED-0123ABCD".to_vec(),
                    zip64: true,
                    ..End::default()
                },
            ),
        )
        .game("Game.gb", g.clone())
        .package("zip.trailing_data"),
        fx(
            "torrentzip of two, sorted",
            torrentzip(&[("b.gb", &g), ("A.gbc", b"another game")]),
        )
        .game("A.gbc", b"another game".to_vec())
        .game("b.gb", g.clone())
        .package("zip.trailing_data"),
        fx("a CP437 name", zip(&[Z::raw(b"Pok\x82mon.gb", g.clone())]))
            .game("Pok\u{e9}mon.gb", g.clone())
            .package("path.invalid_utf8"),
        fx(
            "a CP437 name beside an Info-ZIP Unicode path, which is not read",
            zip(&[Z {
                cd_extra: unicode_path_extra(b"Pok\x82mon.gb", "Other.gb"),
                ..Z::raw(b"Pok\x82mon.gb", g.clone())
            }]),
        )
        .game("Pok\u{e9}mon.gb", g.clone())
        .package("path.invalid_utf8"),
        fx(
            "UTF-8 without the flag",
            zip(&[Z {
                flags: Some(0),
                ..Z::file("Pok\u{e9}mon.gb", g.clone())
            }]),
        )
        .game("Pok\u{e9}mon.gb", g.clone()),
        fx(
            "a Java-style folder entry (deflated, with a descriptor)",
            zip(&[
                Z {
                    method: Some(8),
                    packed: Some(deflate(b"")),
                    descriptor: descriptor(true, false),
                    ..Z::dir("Roms")
                },
                Z {
                    descriptor: descriptor(true, false),
                    ..Z::file("Roms/Game.gb", g.clone())
                },
            ]),
        )
        .game("Roms/Game.gb", g.clone())
        .package("zip.malformed"),
        fx(
            "extra fields that differ between the headers",
            zip(&[Z {
                local_extra: ut_extra(true),
                cd_extra: ut_extra(false),
                ..Z::file("Game.gb", g.clone())
            }]),
        )
        .game("Game.gb", g.clone()),
        fx(
            "a .play-shaped folder keeps its name",
            zip(&[
                Z::file("Top/play.json", "{}"),
                Z::file("Top/Game.gb", g.clone()),
            ]),
        )
        .game("Top/Game.gb", g.clone()),
    ];
    for (signature, wide) in [(true, false), (false, false), (true, true), (false, true)] {
        fixtures.push(
            fx(
                "a data descriptor",
                zip(&[Z {
                    descriptor: descriptor(signature, wide),
                    ..Z::file("Game.gb", g.clone())
                }]),
            )
            .game("Game.gb", g.clone()),
        );
    }
    for f in &fixtures {
        check(f);
    }
}

/// An Info-ZIP Unicode path extra field (0x7075) for `raw`, naming `name`.
fn unicode_path_extra(raw: &[u8], name: &str) -> Vec<u8> {
    let mut data = vec![1u8];
    data.extend(crc32fast::hash(raw).to_le_bytes());
    data.extend(name.as_bytes());
    let mut out = 0x7075u16.to_le_bytes().to_vec();
    out.extend((data.len() as u16).to_le_bytes());
    out.extend(data);
    out
}

/// An extended timestamp field (0x5455): three times in the local header, one in the directory,
/// as Info-ZIP writes it.
fn ut_extra(local: bool) -> Vec<u8> {
    let times: &[u32] = if local {
        &[1_600_000_000, 1_600_000_001, 1_600_000_002]
    } else {
        &[1_600_000_000]
    };
    let mut out = 0x5455u16.to_le_bytes().to_vec();
    out.extend((1 + 4 * times.len() as u16).to_le_bytes());
    // Flags: the three times (the directory's field carries the first only).
    out.push(7);
    for t in times {
        out.extend(t.to_le_bytes());
    }
    out
}

/// What a second reader could read differently is refused, by the scan and the import alike,
/// each with its reason in the journal.
#[test]
fn what_could_be_read_two_ways_is_refused() {
    let g = rom("game");
    let one = || vec![Z::file("Game.gb", g.clone())];
    let commented = |comment: &[u8], after: &[u8]| {
        zip_with(
            &one(),
            &End {
                comment: comment.to_vec(),
                after: after.to_vec(),
                ..End::default()
            },
        )
    };
    let whole = |what, zip, p, why| fx(what, zip).problem(p, "", why);
    let mut fixtures = Vec::new();
    for record in [b"PK\x05\x06", b"PK\x06\x06", b"PK\x06\x07"] {
        let mut comment = b"see ".to_vec();
        comment.extend(record);
        comment.extend(b" here");
        fixtures.push(
            whole(
                "a comment holding a zip record",
                commented(&comment, b""),
                Problem::BadArchive,
                "zip.malformed",
            )
            .package("zip.trailing_data"),
        );
    }
    // A second end record at the end of the comment, whose own (2-byte) comment ends the file.
    let mut second = b"PK\x05\x06".to_vec();
    second.extend([0u8; 16]);
    second.extend(2u16.to_le_bytes());
    second.extend(b"zz");
    let mut fixtures2 = vec![
        whole(
            "two end records",
            commented(&second, b""),
            Problem::BadArchive,
            "two end records",
        )
        .package("zip.trailing_data"),
        whole(
            "a comment over the cap",
            commented(&vec![b'c'; usize::from(MAX_ZIP_COMMENT) + 1], b""),
            Problem::BadArchive,
            "zip.trailing_data",
        )
        .package("zip.trailing_data"),
        whole(
            "junk after the comment",
            commented(b"TORRENTZIPPED-0123ABCD", b"junk"),
            Problem::BadArchive,
            "zip.trailing_data",
        )
        .package("zip.trailing_data"),
        whole(
            "a CP437 name that decodes to a UTF-8 one",
            zip(&[
                Z::file("Pok\u{e9}mon.gb", g.clone()),
                Z::raw(b"Pok\x82mon.gb", b"other".to_vec()),
            ]),
            Problem::BadArchive,
            "zip.duplicate_entry",
        )
        .package("path.invalid_utf8"),
        whole(
            "a folder with content",
            zip(&[Z {
                data: b"x".to_vec(),
                deflate: true,
                ..Z::dir("Roms")
            }]),
            Problem::BadArchive,
            "zip.malformed",
        )
        .package("zip.malformed"),
        whole(
            "a folder with more packed bytes than an empty stream",
            zip(&[Z {
                method: Some(8),
                packed: Some(vec![0u8; 17]),
                ..Z::dir("Roms")
            }]),
            Problem::BadArchive,
            "zip.malformed",
        )
        .package("zip.malformed"),
        whole(
            "encrypted",
            zip(&[Z {
                flags: Some(1),
                ..Z::file("Game.gb", g.clone())
            }]),
            Problem::UnsupportedArchive,
            "zip.encrypted",
        )
        .package("zip.encrypted"),
        whole(
            "split",
            zip_with(
                &one(),
                &End {
                    disk: 1,
                    ..End::default()
                },
            ),
            Problem::UnsupportedArchive,
            "zip.multi_disk",
        )
        .package("zip.multi_disk"),
        whole(
            "two entries over the same bytes",
            zip(&[
                Z::file("Game.gb", g.clone()),
                Z {
                    cd_offset: Some(10),
                    ..Z::file("Other.gb", b"other".to_vec())
                },
            ]),
            Problem::BadArchive,
            "zip.overlap",
        )
        .package("zip.overlap"),
        whole(
            "a gap between entries",
            zip(&[
                Z::file("Game.gb", g.clone()),
                Z {
                    before: b"gap!".to_vec(),
                    ..Z::file("Other.gb", b"other".to_vec())
                },
            ]),
            Problem::BadArchive,
            "zip.gap",
        )
        .package("zip.gap"),
        whole(
            "data before the first entry",
            zip(&[Z {
                before: b"MZ a self-extractor".to_vec(),
                ..Z::file("Game.gb", g.clone())
            }]),
            Problem::BadArchive,
            "zip.leading_data",
        )
        .package("zip.leading_data"),
        whole(
            "a local header that names another file",
            zip(&[Z {
                local_name: Some(b"Other.gb".to_vec()),
                ..Z::file("Game.gb", g.clone())
            }]),
            Problem::BadArchive,
            "zip.local_mismatch",
        )
        .package("zip.local_mismatch"),
        whole(
            "a stored entry with two sizes",
            zip(&[Z {
                deflate: false,
                size: Some(5),
                ..Z::file("Game.gb", g.clone())
            }]),
            Problem::BadArchive,
            "zip.malformed",
        )
        .package("zip.malformed"),
        // Entry by entry: the rest of the zip is imported.
        fx(
            "a CP437 name with a control byte",
            zip(&[
                Z::raw(b"Bad\x01\x82.gb", b"bad".to_vec()),
                Z::file("Game.gb", g.clone()),
            ]),
        )
        .game("Game.gb", g.clone())
        .problem(Problem::BadName, "Bad?\u{e9}.gb", "")
        .package("path.invalid_utf8"),
        fx(
            "a CP437 name that leaves its folder",
            zip(&[
                Z::raw(b"../\x82.gb", b"out".to_vec()),
                Z::file("Game.gb", g.clone()),
            ]),
        )
        .game("Game.gb", g.clone())
        .problem(Problem::UnsafePath, "../\u{e9}.gb", "")
        .package("path.invalid_utf8"),
        fx(
            "a symbolic link",
            zip(&[
                Z::file("Link.gb", "Game.gb").mode(0o120_777),
                Z::file("Game.gb", g.clone()),
            ]),
        )
        .game("Game.gb", g.clone())
        .problem(Problem::LinkOrDevice, "Link.gb", ""),
        fx(
            "a hard link",
            zip(&[
                Z::file("Game.gb", g.clone()),
                Z {
                    alias_of: Some(0),
                    ..Z::file("Copy.gb", g.clone())
                },
            ]),
        )
        .game("Game.gb", g.clone())
        .problem(Problem::LinkOrDevice, "Copy.gb", ""),
        fx(
            "a member whose data is not its CRC",
            zip(&[
                Z {
                    crc: Some(0x1234_5678),
                    ..Z::file("Bad.gb", b"bad data".to_vec())
                },
                Z::file("Game.gb", g.clone()),
            ]),
        )
        .game("Game.gb", g.clone())
        .problem(Problem::BadArchive, "Bad.gb", "zip.crc_mismatch")
        .on_data("Bad.gb"),
    ];
    for method in [9u16, 12, 14, 93] {
        fixtures.push(
            whole(
                "a compression method the reader has not",
                zip(&[Z {
                    method: Some(method),
                    ..Z::file("Game.gb", g.clone())
                }]),
                Problem::UnsupportedArchive,
                "zip.method",
            )
            .package("zip.method"),
        );
    }
    fixtures.append(&mut fixtures2);
    for f in &fixtures {
        check(f);
    }
}

/// A member that unpacks to just over 1000 bytes per byte read is a ratio bomb (A11 point 5), on
/// the bytes the import writes, and refuses its archive; the scan reads the header only and lists
/// both members.
#[test]
fn a_member_just_over_the_ratio_is_refused_by_the_import() {
    let zeros = vec![0u8; 8 << 20];
    let z = zip(&[Z::file("Zeros.gb", zeros), Z::file("Game.gb", rom("game"))]);
    let packed = deflate(&vec![0u8; 8 << 20]).len() as u64;
    assert!(
        (8u64 << 20) > Limits::A11.ratio * packed
            && (8u64 << 20) < (Limits::A11.ratio + 100) * packed,
        "the fixture is just over the ratio: {packed} packed"
    );
    check(
        &fx("a member just over the ratio", z)
            .problem(Problem::RatioBomb, "Zeros.gb", "")
            .on_data("Zeros.gb")
            .on_data("Game.gb")
            .package("zip.ratio"),
    );
}

/// A set's members are matched on their decoded names, case ignored: two CP437 names that differ
/// in case only are `member-ambiguous`.
#[test]
fn cp437_members_that_differ_in_case_are_ambiguous() {
    let mut drive = FakeDrive::new();
    drive.file(
        AT,
        zip(&[
            Z::file("Disc.cue", cue(&[("g\u{e9}.bin", "MODE1/2352")])),
            Z::raw(b"G\x82.bin", rom("one")),
            Z::raw(b"G\x90.BIN", rom("two")),
        ]),
    );
    for run in [run(&drive), scan(&drive)] {
        assert!(
            run.codes().contains(&Problem::MemberAmbiguous),
            "{:?}",
            run.problems()
        );
    }
}

/// The package rules are what they were: a ROM fixture that needs a ROM rule is refused there,
/// and a `.play`-shaped folder is still unwrapped for a package (never for a ROM zip, above).
#[test]
fn the_package_rules_keep_a_play_folder_unwrapped() {
    let z = zip(&[Z::file("Top/play.json", "{}"), Z::file("Top/Game.gb", "g")]);
    let names = |rules: ZipRules| -> Vec<String> {
        let src = ZipSource::with_rules(Cursor::new(z.clone()), rules).expect("a zip");
        let mut n: Vec<String> = src
            .entries()
            .expect("entries")
            .into_iter()
            .map(|e| e.path)
            .collect();
        n.sort();
        n
    };
    assert_eq!(names(ZipRules::PACKAGE), ["Game.gb", "play.json"]);
    let rom = ruya_romimport::archive::rom_zip(&Limits::A11);
    assert_eq!(names(rom), ["Top/Game.gb", "Top/play.json"]);
}

/// A duplicate the job drops is journalled with its entry (RUY-1868).
#[test]
fn a_duplicate_is_journalled_with_its_entry() {
    let g = rom("game");
    let mut drive = FakeDrive::new();
    drive
        .file("Game.gb", g.clone())
        .file(AT, zip(&[Z::file("Again.gb", g)]));
    let run = run(&drive);
    assert_eq!(run.codes(), [Problem::Duplicate]);
    assert_eq!(run.journal.len(), 1, "{:?}", run.journal);
    assert!(
        run.journal[0].starts_with("problem duplicate: ") && run.journal[0].contains("Again.gb"),
        "{:?}",
        run.journal
    );
}

/// A drive of many broken names cannot flood the journal: the first problems are journalled,
/// then one line says the rest are counted only.
#[test]
fn the_journal_holds_the_first_problems_only() {
    let mut drive = FakeDrive::new();
    let over = MAX_JOURNALLED_PROBLEMS as usize + 10;
    for i in 0..over {
        drive.file(&format!("bad\u{1}{i:04}.gb"), "x");
    }
    let run = run(&drive);
    assert_eq!(run.codes().len(), over, "every problem is still sent");
    assert_eq!(run.journal.len(), MAX_JOURNALLED_PROBLEMS as usize + 1);
    assert!(
        run.journal[0].starts_with("problem bad-name: \"bad?0000.gb\""),
        "{}",
        run.journal[0]
    );
    assert_eq!(
        run.journal.last().map(String::as_str),
        Some("further problems are counted, not journalled")
    );
}
