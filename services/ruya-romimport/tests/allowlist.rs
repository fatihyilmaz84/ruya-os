//! Only ROMs come in (ADR-048 A20, RUY-1871; the owner's report of 2026-12-17: a live USB stick's
//! boot files were imported as games that need a system). A file is a ROM candidate only when a
//! system lists its extension, it is a disc image or an archive the helper unpacks, or it is a set
//! (A20 point 1); a disc image is a game only through its bytes (point 3). Everything else is not
//! a game: never staged, only counted, one per file and per archive member (point 5); an archive
//! whose members are all not games by name is never unpacked, and an archive's disc image is the
//! `""` row whose bytes the mover reads (point 6); the drive is only read (point 7).

mod common;

use std::time::Duration;

use common::*;
use ruya_romimport::import;
use ruya_romimport::limits::Limits;
use ruya_romimport::problem::Problem;
use ruya_romimport::stage::MemoryStage;
use ruya_romimport::wire::Request;
use ruya_systems::fixture::{
    efi_boot_img, gamecube_disc, gba_rom, isolinux_bin, kernel_img, linux_iso, nes_rom,
    pxeboot_img, saturn_disc,
};
use ruya_systems::Systems;

/// A zip entry whose data does not match its CRC: reading it refuses the archive (`bad-archive`),
/// so a member that is never read leaves no problem.
fn damaged(name: &str, data: &str) -> Z {
    Z {
        deflate: false,
        crc: Some(0x1234_5678),
        ..Z::file(name, data)
    }
}

/// The documents zip: three members, none a game by name, each damaged.
fn documents_zip() -> Vec<u8> {
    zip(&[
        damaged("report.pdf", "%PDF-1.7 report"),
        damaged("budget.xlsx", "PK budget"),
        damaged("Letters/readme.txt", "read me"),
    ])
}

/// The files of the stick that are not games: the boot tree, a Linux live ISO, documents and
/// pictures, an empty cue (a descriptor of nothing), and the documents zip's three members.
const NOT_GAMES: u32 = 5 + 3 + 1 + 3;

/// The owner's live USB stick (A20 point 10): a boot tree, a Linux live ISO, notes, documents,
/// pictures, a zip of documents, and real-shaped games of four systems (NES, Game Boy Advance, a
/// Saturn cue set, a GameCube disc).
fn live_stick() -> FakeDrive {
    let mut d = FakeDrive::new();
    d.file("isolinux/isolinux.bin", isolinux_bin())
        .file("isolinux/kernel.img", kernel_img())
        .file("images/pxeboot.img", pxeboot_img())
        .file("efi/boot.img", efi_boot_img())
        .file("Fedora-Live.iso", linux_iso())
        .file("notes.md", "# Notes\n\nBuy milk.\n")
        .file("Documents/report.pdf", "%PDF-1.7 report")
        .file("Pictures/photo.jpg", [0xff, 0xd8, 0xff, 0xe0, 0, 0x10])
        .file("Pictures/screen.png", b"\x89PNG\r\n\x1a\n".to_vec())
        .file("Empty.cue", "")
        .file("Documents.zip", documents_zip())
        .file("Games/Zelda.nes", nes_rom("zelda"))
        .file("Games/Advance.gba", gba_rom("ADVANCE"))
        .file(
            "Games/Panzer/Panzer.cue",
            cue(&[("Panzer (Track 1).bin", "MODE1/2352")]),
        )
        .file("Games/Panzer/Panzer (Track 1).bin", saturn_disc("panzer"))
        .file("Games/Cube.iso", gamecube_disc("cube"));
    d
}

/// Each scanned or imported entry as (group or kind, first member), sorted.
fn firsts(run: &Run) -> Vec<(String, String)> {
    let mut got: Vec<(String, String)> = match run.ended {
        import::Ended::Scanned(_) => run
            .scan_shapes()
            .into_iter()
            .map(|(group, _, members)| (group, members[0].0.clone()))
            .collect(),
        _ => run
            .entries()
            .iter()
            .map(|e| (e.kind.as_str().to_owned(), e.members[0].name.clone()))
            .collect(),
    };
    got.sort();
    got
}

fn pairs(want: &[(&str, &str)]) -> Vec<(String, String)> {
    want.iter()
        .map(|(a, b)| (a.to_string(), b.to_string()))
        .collect()
}

/// A20 points 1, 3, 5 and 10: the scan of the stick previews the games of the four systems and
/// nothing that needs a system; every other file and archive member is counted in `not_games`,
/// and no problem is raised. `notes.md` is the Mega Drive's by its extension until RUY-1903 makes
/// `md` need a signature ([`with_md_signed_notes_md_is_no_game`] is that table).
#[test]
fn the_owners_boot_tree_stick_scans_as_its_games_and_a_count() {
    let run = scan(&live_stick());
    assert_eq!(run.codes(), Vec::<Problem>::new());
    assert_eq!(
        firsts(&run),
        pairs(&[
            ("gamecube", "Cube.iso"),
            ("gba", "Advance.gba"),
            ("megadrive", "notes.md"),
            ("nes", "Zelda.nes"),
            ("saturn", "Panzer.cue"),
        ])
    );
    assert!(
        !run.scan_shapes()
            .iter()
            .any(|(group, _, _)| group.is_empty()),
        "nothing needs a system"
    );
    assert_eq!(run.scan_done().not_games, NOT_GAMES);
    assert_eq!(run.stage.memory().creates, 0);
}

/// A20 point 7 and the criterion "a scan never reads a data byte of a file that is not a
/// candidate": the scan opens only the files whose names need their bytes (the disc images, the
/// set's primary), the descriptors and the archive (for its header); never a cartridge, a
/// document, a picture or the notes.
#[test]
fn a_scan_opens_no_file_that_is_not_a_candidate() {
    let drive = Watched::new(live_stick());
    let run = request_with(&drive, &Request::Scan, MemoryStage::new(), Limits::A11);
    assert_eq!(run.codes(), Vec::<Problem>::new());
    assert_eq!(
        drive.opened(),
        [
            "Documents.zip",
            "Empty.cue",
            "Fedora-Live.iso",
            "Games/Cube.iso",
            "Games/Panzer/Panzer (Track 1).bin",
            "Games/Panzer/Panzer.cue",
            "efi/boot.img",
            "images/pxeboot.img",
            "isolinux/isolinux.bin",
            "isolinux/kernel.img",
        ]
    );
}

/// A20 points 5, 6 and 10: the import of every group stages the games' members and nothing else:
/// `Stage::create` is called once per member of a game, never for the boot tree, the documents or
/// the zip of documents, which is not unpacked (its damaged members would be `bad-archive`).
#[test]
fn the_import_stages_only_the_games() {
    let run = run(&live_stick());
    assert_eq!(run.codes(), Vec::<Problem>::new());
    assert_eq!(
        firsts(&run),
        pairs(&[
            ("cue", "Panzer.cue"),
            ("file", "Advance.gba"),
            ("file", "Cube.iso"),
            ("file", "Zelda.nes"),
            ("file", "notes.md"),
        ])
    );
    let members: usize = run.entries().iter().map(|e| e.members.len()).sum();
    assert_eq!(members, 6);
    assert_eq!(
        run.stage.memory().creates as usize,
        members,
        "a create per game member only"
    );
    assert_eq!(run.staged().len(), members);
}

/// A20 point 6: an archive whose members are all not games by name is never unpacked, in a scan
/// and in an import: no member is read (their damaged data would refuse the archive), and each
/// member counts once in a scan. The same damage in a member that is a game is found, so the
/// members are only left alone because of their names.
#[test]
fn an_archive_of_documents_is_never_unpacked() {
    let mut d = FakeDrive::new();
    d.file("Documents.zip", documents_zip());
    let scanned = scan(&d);
    assert_eq!(scanned.codes(), Vec::<Problem>::new());
    assert_eq!(scanned.scan_done().not_games, 3);
    let imported = run(&d);
    assert_eq!(imported.codes(), Vec::<Problem>::new());
    assert_eq!(imported.stage.memory().creates, 0);
    let mut d = FakeDrive::new();
    d.file("Games.zip", zip(&[damaged("Zelda.nes", "zelda")]));
    assert_eq!(run(&d).codes(), [Problem::BadArchive]);
}

/// A20 points 5 and 6: an archive member whose name needs a signature (a disc image) is the `""`
/// row in the scan and passes the staging filter of `""`, unread by the helper (the mover signs
/// it, and drops it when no signature holds); a member outside the allowlist is counted and
/// never staged; an empty descriptor counts as one not-a-game file, not a problem.
#[test]
fn an_archives_disc_image_is_the_empty_row_and_its_junk_a_count() {
    let mut d = FakeDrive::new();
    d.file(
        "Boot.zip",
        zip(&[
            Z::file("isolinux.bin", isolinux_bin()),
            Z::file("Cube.iso", gamecube_disc("cube")),
            Z::file("notes.txt", "notes"),
            Z::file("Empty.m3u", ""),
        ]),
    );
    let scanned = scan(&d);
    assert_eq!(scanned.codes(), Vec::<Problem>::new());
    assert_eq!(
        firsts(&scanned),
        pairs(&[("", "Cube.iso"), ("", "isolinux.bin")])
    );
    assert_eq!(scanned.scan_done().not_games, 2, "notes.txt and Empty.m3u");
    let imported = request(&d, &only(&[""]), MemoryStage::new());
    assert_eq!(imported.codes(), Vec::<Problem>::new());
    assert_eq!(
        firsts(&imported),
        pairs(&[("file", "Cube.iso"), ("file", "isolinux.bin")])
    );
    let kept: Vec<(String, String)> = imported
        .entries()
        .iter()
        .map(|e| (e.path.clone(), e.inner.clone()))
        .collect();
    assert!(kept.iter().all(|(path, _)| path == "Boot.zip"), "{kept:?}");
}

/// A20 points 2 and 3 with RUY-1903's row (`md` in `signed_extensions`, the Mega Drive's `SEGA` at
/// 0x100, written here over the image's table): `notes.md` is not a game and is never staged,
/// while a cartridge with the header is the Mega Drive's.
#[test]
fn with_md_signed_notes_md_is_no_game() {
    let text = ruya_systems::IMAGE_SYSTEMS
        .replacen("signed_extensions = []", "signed_extensions = [\"md\"]", 1)
        .replacen(
            "extensions = [\"md\", \"gen\", \"smd\"]\n",
            "extensions = [\"md\", \"gen\", \"smd\"]\n[[system.signature]]\nmedia = \"file\"\nmatch = [{ offset = 256, hex = \"53454741\" }]\n",
            1,
        );
    let systems = Systems::parse(&text).expect("the table with md signed");
    let mut sonic = vec![0u8; 0x200];
    sonic[0x100..0x104].copy_from_slice(b"SEGA");
    let mut d = FakeDrive::new();
    d.file("notes.md", "# Notes\n").file("Sonic.md", sonic);
    for request in [Request::Scan, every()] {
        let mut sink = Recorded::default();
        let mut stage = MemoryStage::new();
        let ended = import::run_with(
            &d,
            &systems,
            &request,
            &mut stage,
            &mut sink,
            &|| Duration::ZERO,
            Limits::A11,
        )
        .expect("the sink");
        let run = Run {
            messages: sink.messages,
            ended,
            stage,
            journal: sink.journal,
        };
        match request {
            Request::Scan => {
                assert_eq!(firsts(&run), pairs(&[("megadrive", "Sonic.md")]));
                assert_eq!(run.scan_done().not_games, 1);
            }
            _ => {
                assert_eq!(firsts(&run), pairs(&[("file", "Sonic.md")]));
                assert_eq!(run.stage.memory().creates, 1);
            }
        }
    }
}
