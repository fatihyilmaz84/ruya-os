//! ADR-048 A23 at the helper: an entry's hashes are of its dump, the bytes after the copier header
//! its system's rule finds; the staged file is the drive's, byte for byte.

mod common;

use common::*;
use ruya_romimport::digest;
use ruya_romimport::problem::Problem;
use ruya_romimport::wire::EntryKind;

/// A 1024-byte dump, and the same behind a 512-byte header.
fn dump_and_headered() -> (Vec<u8>, Vec<u8>) {
    let dump = bytes("a snes dump", 1024);
    let file = [vec![0xaa; 512], dump.clone()].concat();
    (dump, file)
}

/// Loose, and unpacked from a zip and a 7z: all three hashes are the dump's.
#[test]
fn a_headered_smc_has_its_dumps_hashes() {
    let (dump, file) = dump_and_headered();
    let mut loose = FakeDrive::new();
    loose.file("snes/Game.smc", file.clone());
    let mut zipped = FakeDrive::new();
    zipped.file("Game.zip", zip(&[Z::file("Game.smc", file.clone())]));
    let mut seven = FakeDrive::new();
    seven.file("Game.7z", seven_z(&[("Game.smc", &file)], true));
    for drive in [loose, zipped, seven] {
        let run = run(&drive);
        assert_eq!(run.codes(), Vec::<Problem>::new());
        let entries = run.entries();
        assert_eq!(entries.len(), 1);
        let member = &entries[0].members[0];
        assert_eq!(member.hashes, digest::of(&dump), "{:?}", entries[0].path);
        assert_eq!(member.size, 1536);
        assert_eq!(run.bytes(member.staged), file, "nothing is stripped");
    }
}

/// A headered copy and the clean dump on one drive are both sent, with the same hash: the mover
/// files the first as the entry and the second is the duplicate (`a_headered_smc_is_its_dump`; ADR-048 A30).
#[test]
fn a_headered_and_a_clean_copy_are_sent_with_one_hash() {
    let (dump, file) = dump_and_headered();
    let mut drive = FakeDrive::new();
    drive.file("Game.sfc", dump).file("Game.smc", file);
    let run = run(&drive);
    assert_eq!(run.codes(), Vec::<Problem>::new());
    let sha1s: Vec<String> = run.entries().iter().map(|e| e.sha1_hex()).collect();
    assert_eq!(sha1s.len(), 2);
    assert_eq!(sha1s[0], sha1s[1]);
}

/// A set's member is hashed whole (point 3), on the drive and in an archive, where it is staged
/// before its set is known.
#[test]
fn a_sets_member_is_hashed_whole() {
    let (_, file) = dump_and_headered();
    let m3u: &[u8] = b"Game.sfc\n";
    let mut loose = FakeDrive::new();
    loose
        .file("g/Game.m3u", m3u)
        .file("g/Game.sfc", file.clone());
    let mut zipped = FakeDrive::new();
    zipped.file(
        "Game.zip",
        zip(&[Z::file("Game.m3u", m3u), Z::file("Game.sfc", file.clone())]),
    );
    for drive in [loose, zipped] {
        let run = run(&drive);
        let entries = run.entries();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].kind, EntryKind::M3u);
        assert_eq!(entries[0].members[1].hashes, digest::of(&file));
    }
}
