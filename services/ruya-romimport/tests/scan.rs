//! The scan and the import's staging filter (ADR-048 A16 points 2, 3, 5, 6 and 11; RUY-1744): a
//! scan reads names, sizes, set descriptors and archive headers only and stages nothing; a file
//! that is not a game is never staged; an import stages only its wanted groups and opens an
//! archive only when its header lists a member of one or a descriptor. The drive is somebody
//! else's: the hostile cases (a cue that points out of its folder, a bomb's header, a huge m3u,
//! names with NUL or `..`) are refused by name and never panic.

mod common;

use common::*;
use ruya_romimport::import::Ended;
use ruya_romimport::limits::Limits;
use ruya_romimport::problem::Problem;
use ruya_romimport::stage::MemoryStage;
use ruya_romimport::wire::{Message, Request, ScanIncomplete, MAX_INCOMPLETE, MAX_MISSING};
use ruya_systems::fixture::saturn_disc;

fn request_on(drive: &Watched, request: &Request, limits: Limits) -> Run {
    request_with(drive, request, MemoryStage::new(), limits)
}

/// A player's stick: games of three kinds, sets on the drive and in archives, and what is not a
/// game (a readme, a cover, a save).
fn stick() -> FakeDrive {
    let mut d = FakeDrive::new();
    d.file("Zelda.nes", bytes("zelda", 300))
        .file("Mario.sfc", bytes("mario", 500))
        .file("README.txt", "read me")
        .file("Covers/Zelda.jpg", bytes("jpg", 40))
        .file("Saves/Zelda.srm", bytes("srm", 20))
        .file(
            "PSX/Game/Game.cue",
            cue(&[
                ("Game (Track 1).bin", "MODE1/2352"),
                ("Game (Track 2).bin", "AUDIO"),
            ]),
        )
        .file("PSX/Game/Game (Track 1).bin", bytes("t1", 2352))
        .file("PSX/Game/Game (Track 2).bin", bytes("t2", 1000))
        .file("PSX/Two/Two.m3u", "Two (Disc 1).chd\nTwo (Disc 2).chd\n")
        .file("PSX/Two/Two (Disc 1).chd", bytes("d1", 700))
        .file("PSX/Two/Two (Disc 2).chd", bytes("d2", 800))
        // A CHD container: a game that needs a system (ADR-048 A20 point 4).
        .file("PS2/Big.chd", ruya_systems::fixture::chd_container("big"))
        .file(
            "Zips/Set.zip",
            zip(&[
                Z::file("Set/Set.cue", cue(&[("Set.bin", "MODE1/2352")])),
                Z::file("Set/Set.bin", bytes("set", 600)),
                Z::file("Bonus.gb", bytes("gb", 64)),
                Z::file("manual.pdf", bytes("pdf", 99)),
            ]),
        )
        .file(
            "Zips/Solid.7z",
            seven_z(
                &[
                    (
                        "Disc/Disc.cue",
                        cue(&[("Disc.bin", "MODE1/2352")]).as_bytes(),
                    ),
                    ("Disc/Disc.bin", &bytes("disc", 1200)),
                    ("Tetris.gb", &bytes("tetris", 32)),
                ],
                true,
            ),
        )
        .file(
            "Broken/Missing.cue",
            cue(&[
                ("Missing (Track 1).bin", "MODE1/2352"),
                ("Missing (Track 2).bin", "AUDIO"),
            ]),
        );
    d
}

fn shape(group: &str, kind: &'static str, members: &[(&str, u64)]) -> ScanShape {
    (
        group.to_owned(),
        kind,
        members.iter().map(|(n, s)| (n.to_string(), *s)).collect(),
    )
}

/// A16 point 11 and criterion 1: a scan over the fake drive makes no `Stage::create` call, and
/// sends no entry, no progress and no hash.
#[test]
fn a_scan_stages_nothing() {
    let run = scan(&stick());
    assert_eq!(run.stage.memory().creates, 0, "Stage::create was called");
    assert!(run.staged().is_empty());
    assert!(
        !run.messages.iter().any(|m| matches!(
            m,
            Message::Entry(_) | Message::Progress { .. } | Message::Done(_)
        )),
        "{:?}",
        run.messages
    );
    assert!(matches!(run.messages.last(), Some(Message::ScanDone(_))));
}

/// A16 points 2, 3 and 5: each entry once with its group, its members' names and sizes (an
/// archive's as its header declares them); a set is one entry, an m3u of two discs counts two.
#[test]
fn a_scan_tells_each_entry_with_its_group_names_and_sizes() {
    let run = scan(&stick());
    let mut shapes = run.scan_shapes();
    shapes.sort();
    let mut want = vec![
        shape("nes", "file", &[("Zelda.nes", 300)]),
        shape("snes", "file", &[("Mario.sfc", 500)]),
        shape("", "file", &[("Big.chd", 1024)]),
        shape(
            "",
            "cue",
            &[
                (
                    "Game.cue",
                    cue(&[
                        ("Game (Track 1).bin", "MODE1/2352"),
                        ("Game (Track 2).bin", "AUDIO"),
                    ])
                    .len() as u64,
                ),
                ("Game (Track 1).bin", 2352),
                ("Game (Track 2).bin", 1000),
            ],
        ),
        shape(
            "",
            "m3u",
            &[
                (
                    "Two.m3u",
                    "Two (Disc 1).chd\nTwo (Disc 2).chd\n".len() as u64,
                ),
                ("Two (Disc 1).chd", 700),
                ("Two (Disc 2).chd", 800),
            ],
        ),
        shape(
            "",
            "cue",
            &[
                ("Set.cue", cue(&[("Set.bin", "MODE1/2352")]).len() as u64),
                ("Set.bin", 600),
            ],
        ),
        shape("gb", "file", &[("Bonus.gb", 64)]),
        shape(
            "",
            "cue",
            &[
                ("Disc.cue", cue(&[("Disc.bin", "MODE1/2352")]).len() as u64),
                ("Disc.bin", 1200),
            ],
        ),
        shape("gb", "file", &[("Tetris.gb", 32)]),
    ];
    want.sort();
    assert_eq!(shapes, want);
    let two = run
        .scanned()
        .into_iter()
        .find(|e| e.members[0].name == "Two.m3u")
        .expect("the m3u");
    assert_eq!(two.discs, 2);
    let done = run.scan_done();
    // Files: 15 on the drive (the two archives among them); folders: Covers, Saves, PSX, Game,
    // Two, PS2, Zips, Broken.
    assert_eq!((done.files, done.folders), (15, 8));
    // README.txt, Zelda.jpg, Zelda.srm on the drive, manual.pdf in the zip.
    assert_eq!(done.not_games, 4);
    assert_eq!(done.incomplete, 1);
    assert_eq!(done.problems, 0, "{:?}", run.problems());
}

/// A16 point 5: a set with a missing member is no entry and no problem: it is incomplete, named by
/// its descriptor's stem and its missing members' file names (at most four), and at most sixteen
/// are named while all are counted.
#[test]
fn a_set_with_a_missing_member_is_incomplete() {
    let run = scan(&stick());
    assert_eq!(
        run.incomplete(),
        [&ScanIncomplete {
            title: "Missing".into(),
            missing: vec![
                "Missing (Track 1).bin".into(),
                "Missing (Track 2).bin".into()
            ],
        }]
    );
    assert!(!run.codes().contains(&Problem::MemberMissing));
    // The import of the same drive still names the problem.
    let run = common::run(&stick());
    assert!(run.codes().contains(&Problem::MemberMissing));
    let mut d = FakeDrive::new();
    let tracks: Vec<(String, &str)> = (1..=6)
        .map(|n| (format!("t{n}.bin"), "MODE1/2352"))
        .collect();
    let refs: Vec<(&str, &str)> = tracks.iter().map(|(t, m)| (t.as_str(), *m)).collect();
    for n in 0..MAX_INCOMPLETE + 4 {
        d.file(&format!("g{n:02}/G{n:02}.cue"), cue(&refs));
    }
    let run = scan(&d);
    assert_eq!(run.incomplete().len(), MAX_INCOMPLETE);
    assert_eq!(run.scan_done().incomplete as usize, MAX_INCOMPLETE + 4);
    assert_eq!(run.incomplete()[0].title, "G00");
    assert_eq!(
        run.incomplete()[0].missing,
        ["t1.bin", "t2.bin", "t3.bin", "t4.bin"][..MAX_MISSING]
    );
}

/// A16 point 2 (amended by A18): of the drive's files only the descriptors, the archives and the
/// disc images that are an entry's primary and need a system (their signature reads, RUY-1899) are
/// opened; no cartridge, no not-a-game file, no set member that is not its primary; of an archive
/// only its header and its descriptors are read.
#[test]
fn a_scan_opens_only_descriptors_archives_and_primary_disc_images() {
    let drive = Watched::new(stick());
    let run = request_on(&drive, &Request::Scan, Limits::A11);
    assert_eq!(run.scan_done().problems, 0);
    assert_eq!(
        drive.opened(),
        [
            "Broken/Missing.cue",
            "PS2/Big.chd",
            "PSX/Game/Game (Track 1).bin",
            "PSX/Game/Game.cue",
            "PSX/Two/Two (Disc 1).chd",
            "PSX/Two/Two.m3u",
            "Zips/Set.zip",
            "Zips/Solid.7z",
        ]
    );
}

/// ADR-048 A26 point 1: a gdi names its system, so none of its tracks is opened for a signature,
/// loose or as an m3u's first disc; a cue's primary still is.
#[test]
fn a_scan_never_opens_a_gdis_tracks() {
    let gdi = "2\n1 0 4 2352 t1.bin 0\n2 45000 4 2352 t2.bin 0\n";
    let mut d = FakeDrive::new();
    d.file("a/Game.gdi", gdi)
        .file("a/t1.bin", bytes("a1", 100))
        .file("a/t2.bin", bytes("a2", 200))
        .file("b/Game.m3u", "Disc.gdi\n")
        .file("b/Disc.gdi", gdi)
        .file("b/t1.bin", bytes("b1", 100))
        .file("b/t2.bin", bytes("b2", 200))
        .file("c/Game.cue", cue(&[("t1.bin", "MODE1/2352")]))
        .file("c/t1.bin", bytes("c1", 100));
    let drive = Watched::new(d);
    let run = request_on(&drive, &Request::Scan, Limits::A11);
    let groups: Vec<String> = run.scanned().iter().map(|e| e.group.clone()).collect();
    assert_eq!(groups, ["dreamcast", "dreamcast", ""]);
    assert_eq!(
        drive.opened(),
        [
            "a/Game.gdi",
            "b/Disc.gdi",
            "b/Game.m3u",
            "c/Game.cue",
            "c/t1.bin"
        ]
    );
}

/// A cue set stays its data track's to decide when an audio track is named `.gdi` (A26 point 1: the
/// descriptor is asked, not a track).
#[test]
fn a_cues_track_named_gdi_does_not_make_it_a_dreamcast_set() {
    let mut d = FakeDrive::new();
    d.file(
        "Game.cue",
        cue(&[("a.gdi", "AUDIO"), ("b.bin", "MODE1/2048")]),
    )
    .file("a.gdi", bytes("audio", 100))
    .file("b.bin", saturn_disc("data"));
    let run = scan(&d);
    let shapes: Vec<_> = run
        .scanned()
        .iter()
        .map(|e| (e.group.clone(), e.members.len()))
        .collect();
    assert_eq!(shapes, [("saturn".to_string(), 3)]);
}

/// The other half: a gdi whose audio track is named `.cue` is still the Dreamcast's.
#[test]
fn a_gdis_track_named_cue_does_not_lose_its_system() {
    let mut d = FakeDrive::new();
    d.file(
        "Game.gdi",
        "3\n1 0 4 2352 t1.bin 0\n2 756 0 2352 t2.cue 0\n3 45000 4 2352 t3.bin 0\n",
    )
    .file("t1.bin", bytes("1", 100))
    .file("t2.cue", bytes("2", 100))
    .file("t3.bin", saturn_disc("never read"));
    let run = scan(&d);
    let shapes: Vec<_> = run
        .scanned()
        .iter()
        .map(|e| (e.group.clone(), e.members.len()))
        .collect();
    assert_eq!(shapes, [("dreamcast".to_string(), 4)]);
}

/// A16 point 2: a scan decodes no archive data but its descriptors': a damaged member that is no
/// descriptor is not seen (the import finds it), and a solid 7z block is decoded only up to its
/// last descriptor (the bomb behind it is the import's to find).
#[test]
fn a_scan_reads_no_member_data_but_a_descriptors() {
    let mut z = zip(&[
        Z {
            deflate: false,
            ..Z::file("a.nes", "aaaa")
        },
        Z::file("b.nes", "b"),
    ]);
    let at = z.windows(4).position(|w| w == b"aaaa").expect("a's data");
    z[at] = b'x';
    let mut damaged_7z = seven_z(&[("c.nes", &bytes("c", 4000))], false);
    damaged_7z[40] ^= 0xff;
    let zeros = vec![0u8; 1 << 20];
    let set = cue(&[("Bomb.bin", "MODE1/2352")]);
    let bomb = seven_z(&[("Bomb.cue", set.as_bytes()), ("Bomb.bin", &zeros)], true);
    let mut d = FakeDrive::new();
    d.file("x.zip", z)
        .file("y.7z", damaged_7z)
        .file("b/bomb.7z", bomb);
    let limits = Limits {
        ratio: 100,
        ..Limits::A11
    };
    let run = request_on(&Watched::new(d.clone()), &Request::Scan, limits);
    assert_eq!(run.codes(), Vec::<Problem>::new());
    assert_eq!(
        run.scanned().len(),
        4,
        "a.nes, b.nes, c.nes and the bomb's set"
    );
    let run = request_on(&Watched::new(d), &every(), limits);
    let codes = run.codes();
    assert!(codes.contains(&Problem::BadArchive), "{codes:?}");
    assert!(codes.contains(&Problem::RatioBomb), "{codes:?}");
}

/// A16 point 2: what an archive's header shows is a problem in a scan: too many entries, a
/// declared member or total over the caps, encryption.
#[test]
fn a_scan_counts_what_an_archive_header_shows() {
    let files: Vec<Z> = (0..4)
        .map(|n| Z::file(&format!("{n}.nes"), bytes(&n.to_string(), 10)))
        .collect();
    let mut d = FakeDrive::new();
    d.file("many.zip", zip(&files));
    let limits = Limits {
        archive_entries: 3,
        ..Limits::A11
    };
    let run = request_on(&Watched::new(d), &Request::Scan, limits);
    assert_eq!(run.codes(), [Problem::TooManyEntries]);
    assert!(run.scanned().is_empty());

    let mut d = FakeDrive::new();
    d.file(
        "big.zip",
        zip(&[Z::file("big.nes", bytes("b", 2000)), Z::file("ok.nes", "o")]),
    );
    let limits = Limits {
        member_bytes: 1000,
        ..Limits::A11
    };
    let run = request_on(&Watched::new(d.clone()), &Request::Scan, limits);
    assert_eq!(
        run.problems(),
        [(Problem::MemberTooLarge, "big.zip".into(), "big.nes".into())]
    );
    assert_eq!(run.scanned().len(), 1);
    // A header that declares more than the archive cap in all: the whole archive.
    let limits = Limits {
        archive_bytes: 1000,
        ..Limits::A11
    };
    let run = request_on(&Watched::new(d), &Request::Scan, limits);
    assert_eq!(
        run.problems(),
        [(Problem::ArchiveTooLarge, "big.zip".into(), String::new())]
    );
    assert!(run.scanned().is_empty());

    let mut d = FakeDrive::new();
    d.file("locked.zip", encrypted(zip(&[Z::file("x.nes", "secret")])));
    let run = scan(&d);
    assert_eq!(run.codes(), [Problem::UnsupportedArchive]);
}

/// A zip with every entry marked encrypted (general purpose bit 0, local and central).
fn encrypted(mut z: Vec<u8>) -> Vec<u8> {
    let mut at = 0;
    while at + 4 <= z.len() {
        match u32::from_le_bytes([z[at], z[at + 1], z[at + 2], z[at + 3]]) {
            0x0403_4b50 => z[at + 6] |= 1,
            0x0201_4b50 => z[at + 8] |= 1,
            _ => {}
        }
        at += 1;
    }
    z
}

/// The drive is somebody else's: a cue that names files out of its folder, an m3u past the
/// descriptor cap, a header that declares a bomb, names with NUL, `..` or a direction override,
/// on the drive and in an archive: each a named problem, no entry from it, no panic.
#[test]
fn hostile_drives_are_refused_by_name() {
    let mut huge = String::new();
    while huge.len() <= 64 << 10 {
        huge.push_str("Disc.chd\n");
    }
    let mut d = FakeDrive::new();
    d.file(
        "a/Escape.cue",
        "FILE \"../secret.bin\" BINARY\n  TRACK 01 MODE1/2352\nFILE \"/etc/shadow\" BINARY\nFILE \"C:\\x.bin\" BINARY\n",
    )
    .file("b/Huge.m3u", huge)
    .file("b/Disc.chd", ruya_systems::fixture::chd_container("disc"))
    .file("c/a\u{0}b.nes", "nul")
    .file("c/a\u{202e}b.nes", "override")
    .file(
        "d/names.zip",
        zip(&[
            Z::file("x/../y.nes", "dots"),
            Z::file("../up.nes", "up"),
            Z::file("/abs.nes", "abs"),
            Z::file("C:/drive.nes", "drive"),
            Z::file("n\u{0}ul.nes", "nul"),
            Z::file("ok.nes", "ok"),
        ]),
    );
    let mut bomb = zip(&[Z::file("bomb.nes", "tiny")]);
    // Its headers, local and central, declare about 4 GiB unpacked for a 4-byte member
    // (u32::MAX itself is zip64's marker).
    let at = |z: &[u8], sig: [u8; 4]| z.windows(4).position(|w| w == sig).expect("a header");
    let huge = (u32::MAX - 1).to_le_bytes();
    let local = at(&bomb, [0x50, 0x4b, 0x03, 0x04]);
    bomb[local + 22..local + 26].copy_from_slice(&huge);
    let central = at(&bomb, [0x50, 0x4b, 0x01, 0x02]);
    bomb[central + 24..central + 28].copy_from_slice(&huge);
    d.file("e/bomb.zip", bomb);
    let limits = Limits {
        member_bytes: 1 << 20,
        archive_bytes: 2 << 20,
        ..Limits::A11
    };
    for request in [Request::Scan, every()] {
        let run = request_on(&Watched::new(d.clone()), &request, limits);
        let problems = run.problems();
        let has = |p: Problem, path: &str, inner: &str| {
            assert!(
                problems.contains(&(p, path.to_owned(), inner.to_owned())),
                "{request:?}: no {p} for {path} {inner}: {problems:?}"
            );
        };
        has(Problem::MemberNotSibling, "a/Escape.cue", "");
        has(Problem::SetBad, "b/Huge.m3u", "");
        has(Problem::BadName, "c/a?b.nes", "");
        has(Problem::UnsafePath, "d/names.zip", "x/../y.nes");
        has(Problem::UnsafePath, "d/names.zip", "../up.nes");
        has(Problem::UnsafePath, "d/names.zip", "/abs.nes");
        has(Problem::UnsafePath, "d/names.zip", "C:/drive.nes");
        has(Problem::BadName, "d/names.zip", "n?ul.nes");
        // The declared 4 GiB: the member alone (the cap per member), in both.
        has(Problem::MemberTooLarge, "e/bomb.zip", "bomb.nes");
        // Only ok.nes and the m3u's disc (its set refused, so a loose disc image) are entries.
        let names: Vec<String> = match request {
            Request::Scan => run
                .scanned()
                .iter()
                .map(|e| e.members[0].name.clone())
                .collect(),
            _ => run
                .entries()
                .iter()
                .map(|e| e.members[0].name.clone())
                .collect(),
        };
        let mut names = names;
        names.sort();
        assert_eq!(names, ["Disc.chd", "ok.nes"], "{request:?}");
    }
}

/// A16 point 3: a loose file that is not a game is never staged (no create, not staged and
/// removed), on the drive and in an archive.
#[test]
fn a_file_that_is_no_game_is_never_staged() {
    let mut d = FakeDrive::new();
    d.file("Zelda.nes", "zelda")
        .file("README.txt", "read me")
        .file("Zelda.srm", "save")
        .file("cover.jpg", "jpg")
        .file("NoExtension", "x")
        .file(
            "a.zip",
            zip(&[
                Z::file("notes.txt", "notes"),
                Z::file("Tetris.gb", "tetris"),
            ]),
        );
    let run = common::run(&d);
    let mut names: Vec<String> = run
        .entries()
        .iter()
        .map(|e| e.members[0].name.clone())
        .collect();
    names.sort();
    assert_eq!(names, ["Tetris.gb", "Zelda.nes"]);
    assert_eq!(
        run.stage.memory().creates,
        2,
        "only the two games were ever created"
    );
    assert_eq!(
        run.codes(),
        Vec::<Problem>::new(),
        "not a game is no problem"
    );
}

/// A16 point 6: an import of some groups stages their entries only; `""` is the entries that need
/// a system (a set, a disc image).
#[test]
fn an_import_stages_its_wanted_groups_only() {
    let d = stick();
    let run = request(&d, &only(&["nes"]), MemoryStage::new());
    let names: Vec<String> = run
        .entries()
        .iter()
        .map(|e| e.members[0].name.clone())
        .collect();
    assert_eq!(names, ["Zelda.nes"]);
    // The archives hold descriptors, so their sets' folders are staged and then removed; nothing
    // of the drive but Zelda.nes is.
    assert_eq!(run.staged().len(), 1);
    let run = request(&d, &only(&["", "gb"]), MemoryStage::new());
    let mut names: Vec<String> = run
        .entries()
        .iter()
        .map(|e| e.members[0].name.clone())
        .collect();
    names.sort();
    assert_eq!(
        names,
        [
            "Big.chd",
            "Bonus.gb",
            "Disc.cue",
            "Game.cue",
            "Set.cue",
            "Tetris.gb",
            "Two.m3u"
        ]
    );
    let kept: usize = run.entries().iter().map(|e| e.members.len()).sum();
    assert_eq!(run.staged().len(), kept, "nothing else is left staged");
}

/// A16 point 6: an archive is opened only when its header lists a member of a wanted group or a
/// descriptor: a damaged one that holds neither is never decoded.
#[test]
fn an_archive_is_opened_only_for_a_wanted_member_or_a_descriptor() {
    let mut damaged_zip = zip(&[Z {
        deflate: false,
        ..Z::file("Mario.sfc", "mmmm")
    }]);
    let at = damaged_zip
        .windows(4)
        .position(|w| w == b"mmmm")
        .expect("the data");
    damaged_zip[at] = b'x';
    let mut damaged_7z = seven_z(&[("Mario.sfc", &bytes("m", 4000))], false);
    damaged_7z[40] ^= 0xff;
    let mut d = FakeDrive::new();
    d.file("m.zip", damaged_zip)
        .file("m.7z", damaged_7z)
        .file("Zelda.nes", "z");
    let run = request(&d, &only(&["nes"]), MemoryStage::new());
    assert_eq!(
        run.codes(),
        Vec::<Problem>::new(),
        "neither archive was opened"
    );
    assert_eq!(run.entries().len(), 1);
    let run = request(&d, &only(&["snes"]), MemoryStage::new());
    let problems = run.problems();
    assert!(
        problems.contains(&(Problem::BadArchive, "m.zip".into(), "Mario.sfc".into())),
        "{problems:?}"
    );
    assert!(
        problems
            .iter()
            .any(|(p, path, _)| *p == Problem::BadArchive && path == "m.7z"),
        "{problems:?}"
    );
}

/// A16 points 2 and 6: a descriptor is read for recognition, then copied; one that changed between
/// the two (somebody wrote the drive) is `set-bad` and its set is not imported.
#[test]
fn a_descriptor_that_changed_after_its_read_refuses_its_set() {
    let mut d = FakeDrive::new();
    d.file("g/G.cue", cue(&[("G.bin", "MODE1/2352")]))
        .file("g/G.bin", "track")
        .file("h/H.cue", cue(&[("H.bin", "MODE1/2352")]))
        .file("h/H.bin", "track");
    let mut drive = Watched::new(d);
    drive.changes.push((
        "g/G.cue".into(),
        2,
        cue(&[("Other.bin", "MODE1/2352")]).into_bytes(),
    ));
    let run = request_on(&drive, &every(), Limits::A11);
    assert_eq!(
        run.problems(),
        [(Problem::SetBad, "g/G.cue".into(), String::new())]
    );
    let names: Vec<String> = run
        .entries()
        .iter()
        .map(|e| e.members[0].name.clone())
        .collect();
    assert_eq!(names, ["H.cue"]);
    let kept: usize = run.entries().iter().map(|e| e.members.len()).sum();
    assert_eq!(
        run.staged().len(),
        kept,
        "the refused set left nothing staged"
    );
}

/// A16 point 2: the scan ends with its own totals and the journal line names counts only.
#[test]
fn a_scan_ends_with_scan_done() {
    let run = scan(&FakeDrive::new());
    assert_eq!(
        run.ended,
        Ended::Scanned(ruya_romimport::wire::ScanDone::default())
    );
}

/// A16 point 5 with point 6: a set in an archive is read whole, whatever its members' names say.
/// A gdi's `.raw` track and a cue's `.wav` track are no game by name, but a folder that holds a
/// descriptor has every member read, so each set is ONE complete entry, in a zip and a 7z, for an
/// import of every group and of its own alone. Without a descriptor a `.raw` is not read: the archive
/// is never opened (its damaged data would be `bad-archive`).
#[test]
fn a_sets_tracks_in_an_archive_are_read_whatever_their_names() {
    let gdi =
        "3\n1 0 4 2352 track01.bin 0\n2 756 0 2352 track02.raw 0\n3 45000 4 2352 track03.bin 0\n";
    let wav = cue(&[
        ("Game (Track 1).bin", "MODE1/2352"),
        ("Game (Track 2).wav", "AUDIO"),
    ]);
    let files = |tag: &str| -> Vec<(&'static str, Vec<u8>)> {
        vec![
            ("Dc/Dc.gdi", gdi.as_bytes().to_vec()),
            ("Dc/track01.bin", bytes(&format!("{tag} t1"), 2352)),
            ("Dc/track02.raw", bytes(&format!("{tag} t2"), 1000)),
            ("Dc/track03.bin", bytes(&format!("{tag} t3"), 2352)),
            ("Cd/Game.cue", wav.clone().into_bytes()),
            ("Cd/Game (Track 1).bin", bytes(&format!("{tag} c1"), 2352)),
            ("Cd/Game (Track 2).wav", bytes(&format!("{tag} c2"), 900)),
        ]
    };
    let in_zip = files("zip");
    let z = zip(&in_zip
        .iter()
        .map(|(n, d)| Z::file(n, d.clone()))
        .collect::<Vec<_>>());
    let in_7z = files("7z");
    let refs: Vec<(&str, &[u8])> = in_7z.iter().map(|(n, d)| (*n, d.as_slice())).collect();
    let mut d = FakeDrive::new();
    d.file("sets.zip", z).file("sets.7z", seven_z(&refs, true));
    let want = |archive: &str| {
        vec![
            (
                "cue".to_string(),
                archive.to_string(),
                "Cd/Game.cue".to_string(),
                vec![
                    "Game.cue".to_string(),
                    "Game (Track 1).bin".into(),
                    "Game (Track 2).wav".into(),
                ],
            ),
            (
                "gdi".to_string(),
                archive.to_string(),
                "Dc/Dc.gdi".to_string(),
                vec![
                    "Dc.gdi".to_string(),
                    "track01.bin".into(),
                    "track02.raw".into(),
                    "track03.bin".into(),
                ],
            ),
        ]
    };
    for request in [every(), only(&[""]), only(&["", "dreamcast"])] {
        let run = common::request(&d, &request, MemoryStage::new());
        assert_eq!(run.codes(), Vec::<Problem>::new(), "{request:?}");
        let mut shapes = run.shapes();
        shapes.sort();
        let mut all = want("sets.7z");
        all.extend(want("sets.zip"));
        // The gdi is the Dreamcast's (A26 point 1): an import of `""` alone leaves it.
        all.retain(|(kind, ..)| request != only(&[""]) || kind == "cue");
        all.sort();
        assert_eq!(shapes, all, "{request:?}");
        let kept: usize = run.entries().iter().map(|e| e.members.len()).sum();
        assert_eq!(run.staged().len(), kept, "{request:?}: nothing else staged");
    }
    let mut lone = zip(&[
        Z {
            deflate: false,
            ..Z::file("Lone/track02.raw", "rrrr")
        },
        Z::file("Lone/README.txt", "read me"),
    ]);
    let at = lone
        .windows(4)
        .position(|w| w == b"rrrr")
        .expect("the data");
    lone[at] = b'x';
    let mut d = FakeDrive::new();
    d.file("lone.zip", lone);
    let run = common::run(&d);
    assert_eq!(run.codes(), Vec::<Problem>::new(), "the archive was opened");
    assert!(run.entries().is_empty());
    assert_eq!(run.stage.memory().creates, 0);
}

/// RUY-1876: a header-less file renamed to a system's own extension lands in that system, one group
/// of the table at a time; an extension two systems share needs a system; a file that is not a game
/// (a text file, a cover, a save, an executable) is never an entry. No signature is read yet (a text
/// file renamed to `.32x` is a Sega 32X game by its name: RUY-1886 and the allowlist are the check),
/// so what is refused here is what no system names.
#[test]
fn a_renamed_file_lands_in_the_system_its_extension_names_group_by_group() {
    // (file, the system it lands in, "" when it needs one) per group of the table.
    let groups: [(&str, &[(&str, &str)]); 7] = [
        (
            "Nintendo",
            &[
                ("Game.fds", "fds"),
                ("Game.bs", "satellaview"),
                ("Game.ndd", "n64dd"),
                ("Game.vboy", "virtualboy"),
                ("Game.min", "pokemini"),
                ("Game.cci", "n3ds"),
                ("Game.wbfs", "wii"),
                ("Game.gcm", "gamecube"),
                ("Game.nsp", "switch"),
                ("Game.rvz", ""),
            ],
        ),
        ("Sega", &[("Sonic.32x", "sega32x"), ("Game.sg", "sg1000")]),
        ("Sony and Microsoft", &[("Game.xiso", "xbox")]),
        (
            "NEC and SNK",
            &[
                ("Game.sgx", "supergrafx"),
                ("Game.neo", "neogeo"),
                ("Game.ngp", "ngp"),
                ("Game.ngc", "ngpc"),
                ("Game.hdi", "pc98"),
            ],
        ),
        (
            "Atari and Bandai",
            &[
                ("Game.a52", "atari5200"),
                ("Game.a78", "atari7800"),
                ("Game.lnx", "lynx"),
                ("Game.j64", "jaguar"),
                ("Game.xex", "atari8bit"),
                ("Game.ws", "wonderswan"),
                ("Game.wsc", "wonderswancolor"),
                ("Game.st", ""),
            ],
        ),
        (
            "computers",
            &[
                ("Game.adf", "amiga"),
                ("Game.t64", "c64"),
                ("Game.tzx", "zxspectrum"),
                ("Game.mx2", "msx2"),
                ("Game.dim", "x68000"),
                ("Game.woz", "apple2"),
                ("Game.d64", ""),
                ("Game.dsk", ""),
                ("Game.cas", ""),
            ],
        ),
        (
            "other",
            &[
                ("Game.col", "colecovision"),
                ("Game.int", "intellivision"),
                ("Game.vec", "vectrex"),
                ("Game.chf", "channelf"),
                ("Game.sv", "supervision"),
                ("Game.mgw", "handheld"),
                ("Game.k7", "thomson"),
                ("Game.cpr", "gx4000"),
                ("Game.d88", ""),
            ],
        ),
    ];
    for (group, files) in groups {
        let mut d = FakeDrive::new();
        for (name, _) in files {
            d.file(name, bytes(name, 64));
        }
        let run = scan(&d);
        let mut got: Vec<(String, String)> = run
            .scan_shapes()
            .into_iter()
            .map(|(system, _, members)| (members[0].0.clone(), system))
            .collect();
        got.sort();
        let mut want: Vec<(String, String)> = files
            .iter()
            .map(|(name, system)| (name.to_string(), system.to_string()))
            .collect();
        want.sort();
        assert_eq!(got, want, "{group}");
        assert_eq!(run.scan_done().not_games, 0, "{group}");
    }
    // What no system names is not a game, whatever it was renamed from.
    let mut d = FakeDrive::new();
    for name in [
        "notes.txt",
        "notes.rtf",
        "Game.32x.txt",
        "Game.32x.bak",
        "Setup.exe",
        "cover.png",
        "Game.sav",
        "NoExtension",
        // RUY-1876 round 2: extensions real files carry (Doom WADs, Valve packages, 3D Studio models, VB.NET
        // source, Java programs, certificates, Quake data, gettext, e-books) are no system's until RUY-1886.
        "Game.wad",
        "Game.vpk",
        "Game.3ds",
        "Game.vb",
        "Game.jar",
        "Game.crt",
        "Game.pak",
        "Game.po",
        "Game.prc",
    ] {
        d.file(name, "just text");
    }
    let run = scan(&d);
    assert!(run.scan_shapes().is_empty(), "{:?}", run.scan_shapes());
    assert_eq!(run.scan_done().not_games, 17);
}

/// The image's xiso fixture: an Xbox disc by its signature (`default.xbe` in its xdvdfs root).
fn xbox_disc() -> Vec<u8> {
    ruya_systems::fixture::xiso(&["default.xbe", "media"])
}

/// A drive of disc images: an xiso, an xiso in a cue set (its primary), one whose root holds both
/// executables (a conflict), an unsigned cue set, a cartridge, and a zip holding an xiso.
fn discs() -> FakeDrive {
    let mut d = FakeDrive::new();
    d.file("Halo.iso", xbox_disc())
        .file("Set/Set.cue", cue(&[("Set.bin", "MODE1/2352")]))
        .file(
            "Set/Set.bin",
            ruya_systems::fixture::xiso(&["DEFAULT.XBE", "set"]),
        )
        .file(
            "Both.iso",
            ruya_systems::fixture::xiso(&["default.xbe", "default.xex"]),
        )
        .file("Plain/Plain.cue", cue(&[("Plain.bin", "MODE1/2352")]))
        .file("Plain/Plain.bin", bytes("plain", 4096))
        .file("Zelda.nes", bytes("zelda", 300))
        .file(
            "Zips/Packed.zip",
            zip(&[Z::file(
                "Packed.iso",
                ruya_systems::fixture::xiso(&["default.xbe", "packed"]),
            )]),
        );
    d
}

/// The scan's (first member, group) pairs, sorted.
fn groups(run: &Run) -> Vec<(String, String)> {
    let mut got: Vec<(String, String)> = run
        .scan_shapes()
        .into_iter()
        .map(|(group, _, members)| (members[0].0.clone(), group))
        .collect();
    got.sort();
    got
}

fn pairs(want: &[(&str, &str)]) -> Vec<(String, String)> {
    want.iter()
        .map(|(n, g)| (n.to_string(), g.to_string()))
        .collect()
}

/// A18 point 5 (RUY-1899): the scan gives a loose disc image and a set's primary on the drive
/// their signed group: the xiso and the cue whose track is one are `xbox`; a disc that holds two
/// systems' signatures (a conflict), an unsigned set and an archive member stay `""` (the member's
/// bytes are known only once unpacked).
#[test]
fn a_scan_files_a_disc_image_on_the_drive_by_its_signature() {
    let run = scan(&discs());
    assert_eq!(
        groups(&run),
        pairs(&[
            ("Both.iso", ""),
            ("Halo.iso", "xbox"),
            ("Packed.iso", ""),
            ("Plain.cue", ""),
            ("Set.cue", "xbox"),
            ("Zelda.nes", "nes"),
        ])
    );
    assert_eq!(run.scan_done().problems, 0, "{:?}", run.problems());
}

/// A19 (RUY-1900): a loose PlayStation `.bin` (raw Mode 2), a PS2 `.iso`, a PSP `.iso` and a cue
/// set whose track is a PlayStation disc are filed by their iso9660 lookup; a Linux live ISO and a
/// PlayStation disc whose root names neither key nor PSX.EXE are not games. These are the discs
/// `vm-roms-check.sh signature` writes onto the stick (`ps1_disc("ridge")`, `ps2_disc("gt3")`).
#[test]
fn a_scan_files_playstation_discs_by_their_iso9660_lookup() {
    use ruya_systems::fixture::{iso9660, linux_iso, ps1_disc, ps2_disc, psp_umd, Framing};
    let mut d = FakeDrive::new();
    d.file("Ps1.bin", ps1_disc("ridge"))
        .file("Ps2.iso", ps2_disc("gt3"))
        .file("Psp.iso", psp_umd("loco"))
        .file("Cue/Ridge.cue", cue(&[("Ridge.bin", "MODE2/2352")]))
        .file("Cue/Ridge.bin", ps1_disc("cue"))
        .file("Fedora-Live.iso", linux_iso())
        .file(
            "Blank.iso",
            iso9660(Framing::Cooked, "PLAYSTATION", &[("README.TXT;1", b"x")]),
        );
    let run = scan(&d);
    assert_eq!(
        groups(&run),
        pairs(&[
            ("Ps1.bin", "psx"),
            ("Ps2.iso", "ps2"),
            ("Psp.iso", "psp"),
            ("Ridge.cue", "psx"),
        ])
    );
    assert_eq!(run.scan_done().not_games, 2);
    assert_eq!(run.scan_done().problems, 0, "{:?}", run.problems());
}

/// A18 points 5 and 6: the import's staging filter takes the signed group of a drive's disc image
/// and the name's group of an archive member: `xbox` stages the xiso and the signed set only;
/// `""` stages the conflict, the unsigned set and the zip's xiso (which the mover files by its
/// signature), never the signed ones.
#[test]
fn the_staging_filter_takes_the_signed_group_and_an_archive_members_name() {
    let d = discs();
    let firsts = |run: &Run| {
        let mut names: Vec<String> = run
            .entries()
            .iter()
            .map(|e| e.members[0].name.clone())
            .collect();
        names.sort();
        names
    };
    let run = request(&d, &only(&["xbox"]), MemoryStage::new());
    assert_eq!(firsts(&run), ["Halo.iso", "Set.cue"]);
    let run = request(&d, &only(&[""]), MemoryStage::new());
    assert_eq!(firsts(&run), ["Both.iso", "Packed.iso", "Plain.cue"]);
    let packed = run
        .entries()
        .into_iter()
        .find(|e| e.members[0].name == "Packed.iso")
        .expect("the zip's xiso");
    assert_eq!(
        (packed.path.as_str(), packed.inner.as_str()),
        ("Zips/Packed.zip", "Packed.iso")
    );
    let kept: usize = run.entries().iter().map(|e| e.members.len()).sum();
    assert_eq!(run.staged().len(), kept, "nothing else is left staged");
}

/// A18 point 5 and A20 point 3: a disc image whose bytes cannot be read for its signature is
/// `unreadable` and no entry; a truncated or garbage xiso (the root past the end, a root over 64
/// KiB, random bytes) holds no signature, so it is not a game (counted, no entry) and never a
/// panic.
#[test]
fn a_disc_image_that_cannot_be_signed_is_unreadable_or_unsigned() {
    let mut d = FakeDrive::new();
    d.unreadable("Locked.iso");
    let mut past = xbox_disc();
    past.truncate(past.len() - 1);
    d.file("Past.iso", past);
    let mut huge = ruya_systems::fixture::xiso(&[]);
    // The descriptor's root size (u32 LE at 0x10018) over 64 KiB, the file long enough for it.
    huge[0x1_0018..0x1_001c].copy_from_slice(&(70_000u32).to_le_bytes());
    huge.resize(huge.len() + 70_000, 0xff);
    d.file("Huge.iso", huge);
    d.file("Garbage.iso", bytes("garbage", 0x1_0040));
    let cut = &xbox_disc()[..0x1_0010];
    d.file("Cut.iso", cut.to_vec());
    let run = scan(&d);
    assert_eq!(
        run.problems(),
        [(Problem::Unreadable, "Locked.iso".into(), String::new())]
    );
    assert_eq!(groups(&run), pairs(&[]));
    assert_eq!(run.scan_done().not_games, 4);
}

/// A18 point 5: the scan's signature read and the import's copy are two opens; a disc image
/// rewritten between them is staged for the group the scan read (the mover decides again on
/// the staged bytes and refuses it `not-chosen` when its group is not the one chosen, RUY-1899).
#[test]
fn the_import_signs_the_drive_file_before_it_stages_it() {
    let mut d = FakeDrive::new();
    d.file("Halo.iso", xbox_disc());
    let mut drive = Watched::new(d);
    drive
        .changes
        .push(("Halo.iso".into(), 2, bytes("other", 4096)));
    let run = request_on(&drive, &only(&["xbox"]), Limits::A11);
    let entries = run.entries();
    assert_eq!(entries.len(), 1);
    assert_eq!(
        entries[0].members[0].size, 4096,
        "the bytes of the second open"
    );
    assert_eq!(drive.opens.lock().expect("the opens")["Halo.iso"], 2);
}
