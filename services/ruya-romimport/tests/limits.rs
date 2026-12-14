//! One host fixture per unpack limit (ADR-048 A11 point 5; RUY-1309 criteria 1 and 2): each is
//! refused with its named problem, and what it refuses is not left staged. The sizes and counts
//! run under small `Limits` (the same code as `Limits::A11`; a 32 GiB archive is no fixture).

mod common;

use std::cell::Cell;
use std::io::{self, Read, Seek, SeekFrom};
use std::rc::Rc;

use common::*;
use ruya_romimport::archive;
use ruya_romimport::header7z;
use ruya_romimport::import;
use ruya_romimport::import::Ended;
use ruya_romimport::limits::{
    Limits, MAX_7Z_HEADER, MAX_DEPTH, MAX_DICTIONARY, MAX_NAME, MAX_PATH, RESERVE_BYTES,
    SPACE_CHECK_BYTES,
};
use ruya_romimport::problem::{Failure, Problem};
use ruya_romimport::stage::MemoryStage;
use ruya_romimport::wire::{Message, Request};
use sevenz_rust2::{Archive, Password};

fn run_limits(drive: &FakeDrive, limits: Limits) -> Run {
    request_limits(drive, &every(), limits)
}

fn request_limits(drive: &FakeDrive, request: &Request, limits: Limits) -> Run {
    let stage = MemoryStage::new();
    let mut messages = Vec::new();
    let mut s = stage.clone();
    let ended = import::run_with(
        drive,
        &systems(),
        request,
        &mut s,
        &mut messages,
        &|| std::time::Duration::ZERO,
        limits,
    )
    .expect("the sink");
    Run {
        messages,
        ended,
        stage,
    }
}

fn one_archive(name: &str, data: Vec<u8>) -> FakeDrive {
    let mut d = FakeDrive::new();
    d.file(name, data);
    d
}

/// Nothing but what an entry keeps is left in the staging folder.
fn nothing_stray(run: &Run) {
    let mut kept: Vec<u32> = run
        .entries()
        .iter()
        .flat_map(|e| e.members.iter().map(|m| m.staged))
        .collect();
    kept.sort_unstable();
    assert_eq!(run.staged(), kept);
}

fn has(run: &Run, p: Problem, path: &str, inner: &str) {
    assert!(
        run.problems()
            .contains(&(p, path.to_owned(), inner.to_owned())),
        "want {p} at {path}:{inner}, got {:?}",
        run.problems()
    );
    nothing_stray(run);
}

#[test]
fn an_archive_that_unpacks_past_its_total_is_refused_whole() {
    let z = zip(&[
        Z::file("a.nes", bytes("a", 600)),
        Z::file("b.nes", bytes("b", 600)),
    ]);
    let limits = Limits {
        archive_bytes: 1000,
        ..Limits::A11
    };
    let run = run_limits(&one_archive("x.zip", z.clone()), limits);
    has(&run, Problem::ArchiveTooLarge, "x.zip", "b.nes");
    assert!(run.entries().is_empty(), "nothing of it, a.nes neither");
    let run = run_limits(
        &one_archive("x.zip", z),
        Limits {
            archive_bytes: 1200,
            ..Limits::A11
        },
    );
    assert_eq!(run.entries().len(), 2, "at the total exactly, all of it");
    let s = seven_z(
        &[("a.nes", &bytes("a", 600)), ("b.nes", &bytes("b", 600))],
        true,
    );
    let run = run_limits(&one_archive("x.7z", s), limits);
    has(&run, Problem::ArchiveTooLarge, "x.7z", "b.nes");
    assert!(run.entries().is_empty());
}

#[test]
fn a_member_past_its_size_is_refused_alone() {
    let z = zip(&[
        Z::file("big.nes", bytes("big", 2000)),
        Z::file("ok.nes", bytes("ok", 100)),
    ]);
    let limits = Limits {
        member_bytes: 1000,
        ..Limits::A11
    };
    let run = run_limits(&one_archive("x.zip", z), limits);
    has(&run, Problem::MemberTooLarge, "x.zip", "big.nes");
    assert_eq!(run.shapes().len(), 1);
    assert_eq!(run.shapes()[0].2, "ok.nes");
    let s = seven_z(
        &[
            ("big.nes", &bytes("big", 2000)),
            ("ok.nes", &bytes("ok", 100)),
        ],
        true,
    );
    let run = run_limits(&one_archive("x.7z", s), limits);
    has(&run, Problem::MemberTooLarge, "x.7z", "big.nes");
    assert_eq!(
        run.shapes().len(),
        1,
        "the solid stream is read past the big one"
    );
    assert_eq!(run.shapes()[0].2, "ok.nes");
}

#[test]
fn more_files_than_the_walk_takes_is_too_many_files() {
    let mut drive = FakeDrive::new();
    for n in 0..10 {
        drive.file(&format!("f{n}.nes"), bytes(&n.to_string(), 10));
    }
    let run = run_limits(
        &drive,
        Limits {
            walked: 5,
            ..Limits::A11
        },
    );
    has(&run, Problem::TooManyFiles, "", "");
    assert_eq!(run.done().walked, 5);
    let run = run_limits(
        &drive,
        Limits {
            walked: 10,
            ..Limits::A11
        },
    );
    assert!(
        !run.codes().contains(&Problem::TooManyFiles),
        "ten is the cap: no problem"
    );
}

#[test]
fn an_archive_with_too_many_entries_is_refused_before_anything_is_unpacked() {
    let files: Vec<Z> = (0..4)
        .map(|n| Z::file(&format!("{n}.nes"), bytes(&n.to_string(), 10)))
        .collect();
    let limits = Limits {
        archive_entries: 3,
        ..Limits::A11
    };
    let run = run_limits(&one_archive("x.zip", zip(&files)), limits);
    has(&run, Problem::TooManyEntries, "x.zip", "");
    assert!(run.staged().is_empty());
    let data: Vec<Vec<u8>> = (0..4).map(|n| bytes(&n.to_string(), 10)).collect();
    let names: Vec<String> = (0..4).map(|n| format!("{n}.nes")).collect();
    let files: Vec<(&str, &[u8])> = names
        .iter()
        .map(String::as_str)
        .zip(data.iter().map(Vec::as_slice))
        .collect();
    let run = run_limits(&one_archive("x.7z", seven_z(&files, false)), limits);
    has(&run, Problem::TooManyEntries, "x.7z", "");
    assert!(run.staged().is_empty());
}

#[test]
fn long_names_long_paths_and_deep_paths_are_refused() {
    let long_name = format!("{}.nes", "n".repeat(MAX_NAME));
    let long_path = format!("{}/x.nes", vec!["d".repeat(200); 6].join("/"));
    assert!(long_path.len() > MAX_PATH);
    let deep = format!("{}/x.nes", vec!["d"; MAX_DEPTH + 1].join("/"));
    let ok_deep = format!("{}/x.nes", vec!["d"; MAX_DEPTH].join("/"));
    let z = zip(&[
        Z::file(&long_name, "a"),
        Z::file(&long_path, "b"),
        Z::file(&deep, "c"),
        Z::file(&ok_deep, "d"),
    ]);
    let run = common::run(&one_archive("x.zip", z));
    has(&run, Problem::PathTooLong, "x.zip", &long_name);
    has(&run, Problem::PathTooLong, "x.zip", &long_path[..MAX_PATH]);
    has(&run, Problem::TooDeep, "x.zip", &deep);
    assert_eq!(run.shapes().len(), 1, "16 folders deep is the cap");
    // On the drive: a name over 255 bytes, and a folder below 16 levels is not read.
    let mut drive = FakeDrive::new();
    drive
        .file(&long_name, "a")
        .file(&ok_deep, "d")
        .file(&deep, "c");
    let run = common::run(&drive);
    has(&run, Problem::PathTooLong, &long_name, "");
    let too_deep = vec!["d"; MAX_DEPTH + 1].join("/");
    has(&run, Problem::TooDeep, &too_deep, "");
    assert_eq!(run.shapes().len(), 1);
}

#[test]
fn dots_and_absolute_paths_in_an_archive_are_unsafe() {
    let bad = [
        "../evil.nes",
        "a/../../evil.nes",
        "/etc/evil.nes",
        "\\evil.nes",
        "C:evil.nes",
        "a//evil.nes",
    ];
    let mut entries: Vec<Z> = bad.iter().map(|n| Z::file(n, "x")).collect();
    entries.push(Z::file("good.nes", "g"));
    let run = common::run(&one_archive("x.zip", zip(&entries)));
    for n in bad {
        has(&run, Problem::UnsafePath, "x.zip", n);
    }
    assert_eq!(run.shapes().len(), 1);
    let files: Vec<(&str, &[u8])> = vec![("../evil.nes", b"x"), ("good.nes", b"g")];
    let run = common::run(&one_archive("x.7z", seven_z(&files, true)));
    has(&run, Problem::UnsafePath, "x.7z", "../evil.nes");
    assert_eq!(run.shapes().len(), 1);
}

#[test]
fn links_and_devices_are_never_made_or_followed() {
    let z = zip(&[
        Z::file("link.nes", "/etc/shadow").mode(0o120777),
        Z::file("dev.nes", "").mode(0o020644),
        Z::file("fifo.nes", "").mode(0o010644),
        Z::file("good.nes", "g").mode(0o100644),
    ]);
    let run = common::run(&one_archive("x.zip", z));
    for n in ["link.nes", "dev.nes", "fifo.nes"] {
        has(&run, Problem::LinkOrDevice, "x.zip", n);
    }
    assert_eq!(run.shapes().len(), 1);
    let link = 0x8000 | (0o120777 << 16);
    let run = common::run(&one_archive(
        "x.7z",
        seven_z_attributes("link.nes", b"/etc/shadow", link),
    ));
    has(&run, Problem::LinkOrDevice, "x.7z", "link.nes");
    assert!(run.entries().is_empty());
    let mut drive = FakeDrive::new();
    drive
        .link("link.nes")
        .fifo("fifo.nes")
        .file("good.nes", "g");
    let run = common::run(&drive);
    has(&run, Problem::LinkOrDevice, "link.nes", "");
    has(&run, Problem::LinkOrDevice, "fifo.nes", "");
    assert_eq!(run.shapes().len(), 1);
}

#[test]
fn a_ratio_bomb_is_refused_on_the_bytes_it_writes() {
    let zeros = vec![0u8; 4 << 20];
    let z = zip(&[
        Z::file("bomb.nes", zeros.clone()),
        Z::file("ok.nes", bytes("ok", 100)),
    ]);
    // Deflate packs zeros about 1000:1; at 100:1 this one is a bomb.
    let run = run_limits(
        &one_archive("x.zip", z.clone()),
        Limits {
            ratio: 100,
            ..Limits::A11
        },
    );
    has(&run, Problem::RatioBomb, "x.zip", "bomb.nes");
    assert!(run.entries().is_empty(), "a bomb refuses its archive");
    // Its declared sizes are not what is judged: at 2000:1 it passes.
    let run = run_limits(
        &one_archive("x.zip", z),
        Limits {
            ratio: 2000,
            ..Limits::A11
        },
    );
    assert_eq!(run.entries().len(), 2);
    // LZMA2 packs zeros far past 1000:1: refused under A11's own number.
    let run = common::run(&one_archive(
        "x.7z",
        seven_z(&[("bomb.nes", &zeros)], false),
    ));
    has(&run, Problem::RatioBomb, "x.7z", "bomb.nes");
}

#[test]
fn an_archive_inside_an_archive_is_not_unpacked() {
    let inner = zip(&[Z::file("x.nes", "x")]);
    let z = zip(&[
        Z::file("inner.zip", inner),
        Z::file("deeper.7z", "7z"),
        Z::file("ok.nes", "o"),
    ]);
    let run = common::run(&one_archive("x.zip", z));
    has(&run, Problem::NestedArchive, "x.zip", "inner.zip");
    has(&run, Problem::NestedArchive, "x.zip", "deeper.7z");
    assert_eq!(run.shapes().len(), 1);
}

#[test]
fn a_7z_dictionary_over_64_mib_is_refused_before_it_is_decoded() {
    let mut s = seven_z(&[("a.nes", &bytes("a", 100))], false);
    let (at, _) = header_7z(&s);
    assert_eq!(s[at], 0x01, "a small archive's header is written plain");
    let p = lzma2_dictionary_at(&s);
    s[p] = 28;
    reseal_7z(&mut s);
    let run = common::run(&one_archive("x.7z", s.clone()));
    assert_eq!(run.entries().len(), 1, "64 MiB is the cap");
    s[p] = 29;
    reseal_7z(&mut s);
    let run = common::run(&one_archive("x.7z", s));
    has(&run, Problem::DictionaryTooLarge, "x.7z", "");
    assert!(run.entries().is_empty());
}

/// Where the dictionary byte of the one LZMA2 coder of a plain 7z header is.
fn lzma2_dictionary_at(s: &[u8]) -> usize {
    let (at, size) = header_7z(s);
    // The LZMA2 coder: flags 0x21 (id size 1, properties), id 0x21, 1 property byte.
    s[at..at + size]
        .windows(3)
        .position(|w| w == [0x21, 0x21, 0x01])
        .expect("the LZMA2 coder")
        + at
        + 3
}

/// A solid 7z of 60 files whose header `sevenz-rust2` writes encoded (similar names compress).
fn encoded_7z() -> Vec<u8> {
    let data: Vec<Vec<u8>> = (0..60).map(|n| bytes(&format!("{n}"), 50)).collect();
    let names: Vec<String> = (0..60)
        .map(|n| format!("Some Long Game Title (Europe) (Rev {n}).nes"))
        .collect();
    let files: Vec<(&str, &[u8])> = names
        .iter()
        .map(String::as_str)
        .zip(data.iter().map(Vec::as_slice))
        .collect();
    seven_z(&files, true)
}

#[test]
fn the_library_refuses_a_7z_dictionary_over_the_cap_behind_the_header_check() {
    // header7z refuses these first (the test above); here they reach sevenz-rust2 directly, as if
    // the header check had let them through, and its own memory limit refuses them.
    let limit = archive::memory_limit_7z_kib() as u64;
    assert!(
        (MAX_DICTIONARY / 1024..MAX_DICTIONARY / 1024 + (8 << 10)).contains(&limit),
        "the dictionary cap plus the decoder's model: {limit} KiB"
    );
    assert!(
        limit * 1024 >= MAX_7Z_HEADER,
        "the same limit caps the header buffer"
    );
    let entries = |s: &[u8]| -> Result<usize, Problem> {
        let mut r = io::Cursor::new(s);
        let a = archive::read_7z(&mut r)?;
        let mut n = 0;
        archive::decode_7z_block(&a, 0, &mut r, |_, data| {
            n += 1;
            io::copy(data, &mut io::sink())?;
            Ok(true)
        })?;
        Ok(n)
    };
    // A block's LZMA2 coder (a plain header): 64 MiB decodes, 96 MiB is refused before an entry.
    let mut s = seven_z(&[("a.nes", &bytes("a", 100))], false);
    let p = lzma2_dictionary_at(&s);
    s[p] = 28;
    reseal_7z(&mut s);
    assert_eq!(entries(&s), Ok(1), "64 MiB is the cap");
    s[p] = 29;
    reseal_7z(&mut s);
    assert_eq!(entries(&s), Err(Problem::BadArchive));
    // The encoded header's LZMA coder: flags 0x23 (id size 3, properties), id 03 01 01, 5
    // property bytes (lc/lp/pb, then the dictionary, little-endian).
    let mut s = encoded_7z();
    let (at, size) = header_7z(&s);
    assert_eq!(s[at], 0x17, "the header is encoded");
    let d = s[at..at + size]
        .windows(5)
        .position(|w| w == [0x23, 0x03, 0x01, 0x01, 0x05])
        .expect("the encoded header's LZMA coder")
        + at
        + 6;
    s[d..d + 4].copy_from_slice(&(MAX_DICTIONARY as u32).to_le_bytes());
    reseal_7z(&mut s);
    assert!(
        archive::read_7z(&mut io::Cursor::new(&s)).is_ok(),
        "64 MiB is the cap"
    );
    s[d..d + 4].copy_from_slice(&((MAX_DICTIONARY + (32 << 20)) as u32).to_le_bytes());
    reseal_7z(&mut s);
    assert_eq!(
        archive::read_7z(&mut io::Cursor::new(&s)).err(),
        Some(Problem::BadArchive)
    );
}

#[test]
fn a_7z_with_an_encoded_header_reads_and_a_broken_start_header_does_not() {
    let s = encoded_7z();
    let (at, _) = header_7z(&s);
    assert_eq!(
        s[at], 0x17,
        "60 similar names compress: the header is encoded"
    );
    let run = common::run(&one_archive("x.7z", s.clone()));
    assert_eq!(run.entries().len(), 60);
    let mut broken = s;
    broken[9] ^= 1;
    let run = common::run(&one_archive("x.7z", broken));
    has(&run, Problem::BadArchive, "x.7z", "");
}

#[test]
fn a_damaged_or_foreign_archive_is_bad() {
    let mut drive = FakeDrive::new();
    drive
        .file("not.zip", "this is no zip")
        .file("not.7z", "nor a 7z");
    let run = common::run(&drive);
    has(&run, Problem::BadArchive, "not.zip", "");
    has(&run, Problem::BadArchive, "not.7z", "");
    // A zip member whose data does not match its CRC: that member alone.
    let mut z = zip(&[
        Z {
            deflate: false,
            ..Z::file("a.nes", "aaaa")
        },
        Z::file("b.nes", "b"),
    ]);
    let at = z.windows(4).position(|w| w == b"aaaa").expect("a's data");
    z[at] = b'x';
    let run = common::run(&one_archive("x.zip", z));
    has(&run, Problem::BadArchive, "x.zip", "a.nes");
    assert_eq!(run.shapes().len(), 1);
}

#[test]
fn names_that_are_not_plain_are_bad_and_hidden_ones_skipped() {
    let mut drive = FakeDrive::new();
    drive
        .file("evil\u{202e}sen.nes", "e")
        .file("bell\u{7}.nes", "b")
        .file(".hidden.nes", "h")
        .file("._Game.nes", "h")
        .file(".Trashes/x.nes", "h")
        .file("good.nes", "g");
    let run = common::run(&drive);
    has(&run, Problem::BadName, "evil?sen.nes", "");
    has(&run, Problem::BadName, "bell?.nes", "");
    assert_eq!(
        run.codes().len(),
        2,
        "hidden names are no problem: {:?}",
        run.problems()
    );
    assert_eq!(run.shapes().len(), 1);
}

#[test]
fn a_file_that_cannot_be_read_is_unreadable() {
    let mut drive = FakeDrive::new();
    drive.unreadable("locked.nes").file("good.nes", "g");
    let run = common::run(&drive);
    has(&run, Problem::Unreadable, "locked.nes", "");
    assert_eq!(run.shapes().len(), 1);
}

#[test]
fn a_descriptor_too_big_to_read_is_a_bad_set() {
    let mut big = cue(&[("t.bin", "MODE1/2352")]);
    big.push_str(&format!("REM {}\n", "x".repeat(64 << 10)));
    let mut drive = FakeDrive::new();
    drive.file("g/g.cue", big).file("g/t.bin", "t");
    let run = common::run(&drive);
    has(&run, Problem::SetBad, "g/g.cue", "");
}

/// A hostile folder of thousands of cues would hold their text past `MemoryMax`: the job holds
/// at most `descriptor_text` bytes of descriptors at once, and one past it is `too-many-sets`
/// (its track then a loose file). What a folder (or an archive) held is given back once its sets
/// are recognised, so the next folder has the whole budget again.
#[test]
fn descriptors_past_the_text_budget_are_too_many_sets() {
    let text = |t: &str| cue(&[(t, "MODE1/2352")]);
    let one = text("a.bin").len() as u64;
    let limits = Limits {
        descriptor_text: 2 * one + one / 2,
        ..Limits::A11
    };
    let mut drive = FakeDrive::new();
    drive
        .file(
            "z.zip",
            zip(&[Z::file("z.cue", text("z.bin")), Z::file("z.bin", "z")]),
        )
        .file("g/a.cue", text("a.bin"))
        .file("g/a.bin", "a")
        .file("g/b.cue", text("b.bin"))
        .file("g/b.bin", "b")
        .file("g/c.cue", text("c.bin"))
        .file("g/c.bin", "c")
        .file("h/h.cue", text("h.bin"))
        .file("h/h.bin", "h");
    let run = run_limits(&drive, limits);
    has(&run, Problem::TooManySets, "g/c.cue", "");
    assert_eq!(run.codes(), [Problem::TooManySets], "nothing else refused");
    let mut shapes: Vec<(String, String, String)> = run
        .shapes()
        .into_iter()
        .map(|(kind, path, inner, _)| (kind, path, inner))
        .collect();
    shapes.sort();
    let want = |k: &str, p: &str, i: &str| (k.to_owned(), p.to_owned(), i.to_owned());
    assert_eq!(
        shapes,
        [
            want("cue", "g/a.cue", ""),
            want("cue", "g/b.cue", ""),
            want("cue", "h/h.cue", ""),
            want("cue", "z.zip", "z.cue"),
            want("file", "g/c.bin", ""),
        ]
    );
}

#[test]
fn a_loose_file_over_the_member_cap_is_member_too_large() {
    let mut drive = FakeDrive::new();
    drive
        .file("big.iso", bytes("b", 2000))
        .file("ok.nes", bytes("o", 1000));
    let limits = Limits {
        member_bytes: 1000,
        ..Limits::A11
    };
    let run = run_limits(&drive, limits);
    has(&run, Problem::MemberTooLarge, "big.iso", "");
    assert_eq!(run.entries().len(), 1, "ok.nes, at the cap, is staged");
}

#[test]
fn the_job_ends_when_the_staging_folder_runs_out_of_space_or_fails() {
    let mut drive = FakeDrive::new();
    drive
        .file("a.nes", bytes("a", 100))
        .file("b.nes", bytes("b", 100));
    let stage = MemoryStage::new();
    stage.memory().free = RESERVE_BYTES - 1;
    let run = run_with(&drive, stage);
    assert_eq!(run.ended, Ended::Failed(Failure::NoSpace));
    assert_eq!(
        run.messages.last(),
        Some(&Message::Failed(Failure::NoSpace))
    );
    // A file may write `SPACE_CHECK_BYTES` before the next look, so that much more is asked.
    let stage = MemoryStage::new();
    stage.memory().free = RESERVE_BYTES + SPACE_CHECK_BYTES - 1;
    let run = run_with(&drive, stage);
    assert_eq!(run.ended, Ended::Failed(Failure::NoSpace));
    let stage = MemoryStage::new();
    stage.memory().fail_at = Some(2);
    let run = run_with(&drive, stage);
    assert_eq!(run.ended, Ended::Failed(Failure::StageFailed));
    assert!(run.entries().is_empty(), "no entry of a job that failed");
}

#[test]
fn a_finished_job_ends_with_done_and_its_totals() {
    let mut drive = FakeDrive::new();
    drive
        .file("a.nes", bytes("a", 100))
        .file("b/c.nes", bytes("c", 50));
    let run = common::run(&drive);
    assert!(matches!(run.messages.last(), Some(Message::Done(_))));
    let done = run.done();
    assert_eq!(
        (done.walked, done.entries, done.problems, done.bytes),
        (3, 2, 0, 150)
    );
}

/// A device that serves one image until `swapped` is set, then another of the same size.
struct Swapping {
    images: [Vec<u8>; 2],
    swapped: Rc<Cell<bool>>,
    pos: u64,
}

impl Read for Swapping {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let image = &self.images[usize::from(self.swapped.get())];
        let from = (self.pos as usize).min(image.len());
        let n = buf.len().min(image.len() - from);
        buf[..n].copy_from_slice(&image[from..from + n]);
        self.pos += n as u64;
        Ok(n)
    }
}

impl Seek for Swapping {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        let len = self.images[0].len() as i64;
        let (base, delta) = match to {
            SeekFrom::Start(p) => (0, p as i64),
            SeekFrom::End(d) => (len, d),
            SeekFrom::Current(d) => (self.pos as i64, d),
        };
        self.pos = (base + delta) as u64;
        Ok(self.pos)
    }
}

#[test]
fn the_7z_header_is_read_from_the_device_once() {
    let good = seven_z(&[("a.nes", &bytes("a", 100))], false);
    let (at, size) = header_7z(&good);
    assert_eq!(good[at], 0x01, "a small archive's header is written plain");
    // The same archive with the entry named `b.nes` (its UTF-16 name), sealed again: a header
    // that checks out too, so only reading it twice can tell the two apart.
    let mut other = good.clone();
    let name = [b'a', 0, b'.', 0];
    let p = other[at..at + size]
        .windows(4)
        .position(|w| w == name)
        .expect("the name")
        + at;
    other[p] = b'b';
    reseal_7z(&mut other);
    let swapped = Rc::new(Cell::new(false));
    let device = Swapping {
        images: [good, other],
        swapped: Rc::clone(&swapped),
        pos: 0,
    };
    let mut seen = header7z::check(device, 4096).expect("the header checks out");
    swapped.set(true);
    let archive = Archive::read(&mut seen, &Password::empty()).expect("the checked header");
    let names: Vec<&str> = archive.files.iter().map(|f| f.name.as_str()).collect();
    assert_eq!(names, ["a.nes"], "the parser saw what was checked");
}

/// An archive refused after it staged a cue gives that cue's bytes back to the job's budget: the
/// folder's own cues after it are still recognised (without it they are `too-many-sets`).
#[test]
fn a_refused_archive_gives_its_descriptor_bytes_back() {
    let text = |t: &str| cue(&[(t, "MODE1/2352")]);
    let one = text("a.bin").len() as u64;
    let limits = Limits {
        descriptor_text: 2 * one + one / 2,
        archive_bytes: one + 50,
        ..Limits::A11
    };
    let mut drive = FakeDrive::new();
    // The cue is staged, then the second member passes the archive's total.
    drive
        .file(
            "g/a.zip",
            zip(&[
                Z::file("z.cue", text("z.bin")),
                Z::file("z.bin", bytes("z", 100)),
            ]),
        )
        .file("g/b.cue", text("b.bin"))
        .file("g/b.bin", "b")
        .file("g/c.cue", text("c.bin"))
        .file("g/c.bin", "c");
    let run = run_limits(&drive, limits);
    has(&run, Problem::ArchiveTooLarge, "g/a.zip", "z.bin");
    assert_eq!(run.codes(), [Problem::ArchiveTooLarge], "no too-many-sets");
    let mut cues: Vec<String> = run
        .shapes()
        .into_iter()
        .filter(|s| s.0 == "cue")
        .map(|s| s.1)
        .collect();
    cues.sort();
    assert_eq!(cues, ["g/b.cue", "g/c.cue"]);
}

/// A device that counts its seeks.
struct Counted {
    data: io::Cursor<Vec<u8>>,
    seeks: Rc<Cell<u32>>,
}

impl Read for Counted {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.data.read(buf)
    }
}

impl Seek for Counted {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        self.seeks.set(self.seeks.get() + 1);
        self.data.seek(to)
    }
}

/// The helper's device is a `BufReader`, which drops its buffer on every seek, and an LZMA coder
/// reads its packed bytes one at a time: sequential reads of the packed data must not seek again.
#[test]
fn the_packed_data_of_a_7z_is_read_without_a_seek_per_read() {
    let s = seven_z(&[("a.nes", &bytes("a", 400))], false);
    let (at, _) = header_7z(&s);
    assert!(at > 100, "the packed data lies before the header");
    let seeks = Rc::new(Cell::new(0));
    let device = Counted {
        data: io::Cursor::new(s.clone()),
        seeks: Rc::clone(&seeks),
    };
    let mut p = header7z::check(device, 4096).expect("the header checks out");
    seeks.set(0);
    p.seek(SeekFrom::Start(32)).expect("seek");
    let mut got = Vec::new();
    let mut one = [0u8; 1];
    while got.len() < at - 32 {
        p.read_exact(&mut one).expect("one byte");
        got.push(one[0]);
    }
    assert_eq!(got, &s[32..at], "the packed bytes");
    assert!(
        seeks.get() <= 1,
        "{} seeks for {} one-byte reads",
        seeks.get(),
        got.len()
    );
}
