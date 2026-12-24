//! The import's `progress` (RUY-1877): it is told while one large file is written, at most once a
//! second, and its bytes come to the sum of the scan's entries whatever became of the files. The
//! clock is the test's: each look at it lets some time pass, and the job looks at it before each
//! piece it writes.

mod common;

use std::cell::Cell;
use std::io;
use std::time::Duration;

use common::*;
use ruya_romimport::import::{self, Drive, Ended, Sink};
use ruya_romimport::limits::Limits;
use ruya_romimport::problem::Problem;
use ruya_romimport::stage::MemoryStage;
use ruya_romimport::wire::{Message, Request};

const KIB: usize = 1024;

/// A clock that goes on by `step` at each look.
struct Clock {
    at: Cell<Duration>,
    step: Duration,
}

impl Clock {
    fn new(step: Duration) -> Clock {
        Clock {
            at: Cell::new(Duration::ZERO),
            step,
        }
    }

    fn look(&self) -> Duration {
        self.at.set(self.at.get() + self.step);
        self.at.get()
    }
}

/// Every `progress`, with the clock when it came; `gone_at`: the connection is gone at that many.
struct Told<'a> {
    clock: &'a Clock,
    progress: Vec<(Duration, u32, u64)>,
    /// The bytes really copied, one for each.
    copied: Vec<u64>,
    gone_at: Option<usize>,
}

impl Sink for Told<'_> {
    fn send(&mut self, msg: &Message) -> io::Result<()> {
        if let Message::Progress {
            files,
            bytes,
            copied,
        } = msg
        {
            if self.gone_at == Some(self.progress.len()) {
                return Err(io::ErrorKind::BrokenPipe.into());
            }
            self.progress.push((self.clock.at.get(), *files, *bytes));
            self.copied.push(*copied);
        }
        Ok(())
    }

    fn journal(&mut self, _line: &str) {}
}

/// An import of `request` from `drive`: its progress messages and how it ended.
fn told<D: Drive>(
    drive: &D,
    request: &Request,
    step: Duration,
    limits: Limits,
) -> (Vec<(Duration, u32, u64)>, Ended) {
    let (progress, _, ended) = told_copied(drive, request, step, limits);
    (progress, ended)
}

/// [`told`] with the bytes really copied, one for each message.
fn told_copied<D: Drive>(
    drive: &D,
    request: &Request,
    step: Duration,
    limits: Limits,
) -> (Vec<(Duration, u32, u64)>, Vec<u64>, Ended) {
    let clock = Clock::new(step);
    let mut sink = Told {
        clock: &clock,
        progress: Vec::new(),
        copied: Vec::new(),
        gone_at: None,
    };
    let mut stage = MemoryStage::new();
    let ended = import::run_with(
        drive,
        &systems(),
        request,
        &mut stage,
        &mut sink,
        &|| clock.look(),
        limits,
    )
    .expect("the connection holds");
    (sink.progress, sink.copied, ended)
}

/// A file of several of the copy's pieces, loose or in an archive: the first message before
/// anything is written, then rising bytes while it is, never two within a second.
#[test]
fn one_large_file_tells_its_bytes_while_it_is_written() {
    let data = bytes("large", 3 * 1024 * KIB);
    let size = data.len() as u64;
    for (name, file) in [
        ("Large.nes", data.clone()),
        ("Large.zip", zip(&[Z::file("Large.nes", data.clone())])),
        ("Large.7z", seven_z(&[("Large.nes", &data)], true)),
    ] {
        let mut drive = FakeDrive::new();
        drive.file(name, file);
        let step = Duration::from_millis(400);
        let (progress, ended) = told(&drive, &every(), step, Limits::A11);
        assert!(matches!(ended, Ended::Done(d) if d.entries == 1), "{name}");
        let (_, files, first) = progress[0];
        assert_eq!((files, first), (0, 0), "{name}: before the file");
        let inside = progress
            .iter()
            .filter(|(_, files, bytes)| *files == 0 && (1..size).contains(bytes))
            .count();
        assert!(inside >= 3, "{name}: {progress:?}");
        for pair in progress.windows(2) {
            assert!(pair[1].2 > pair[0].2, "{name}: it rises: {progress:?}");
            assert!(
                pair[1].0 - pair[0].0 >= Duration::from_secs(1),
                "{name}: at most once a second: {progress:?}"
            );
        }
    }
}

/// A drive with a file of every fate, the last one a good one.
fn fates() -> FakeDrive {
    let mut damaged = Z::file("Damaged.nes", bytes("damaged", 5000));
    damaged.crc = Some(1);
    let mut drive = FakeDrive::new();
    drive
        .file("Good.nes", bytes("good", 700 * KIB))
        .file("Twin.nes", bytes("good", 700 * KIB))
        .file("Huge.nes", bytes("huge", 900 * KIB))
        .unreadable("Unreadable.nes")
        .file("readme.txt", "not a game")
        .file("PSX/Game.cue", cue(&[("Game.bin", "MODE1/2352")]))
        .file("PSX/Game.bin", bytes("track", 400 * KIB))
        .file(
            "Zips/One.zip",
            zip(&[damaged, Z::file("Whole.nes", bytes("whole", 3000))]),
        )
        .file(
            "Zips/Set.zip",
            zip(&[
                Z::file("Set.cue", cue(&[("Set.bin", "MODE1/2352")])),
                Z::file("Set.bin", bytes("set", 9000)),
            ]),
        )
        .file("zz/Last.nes", bytes("last", 10));
    drive
}

/// The bytes of a scan's entries that `request` takes.
fn scanned(drive: &FakeDrive, request: &Request, limits: Limits) -> u64 {
    let Request::Import(wanted) = request else {
        panic!("an import");
    };
    let run = request_with(drive, &Request::Scan, MemoryStage::new(), limits);
    run.scanned()
        .iter()
        .filter(|e| wanted.takes(&e.group))
        .flat_map(|e| e.members.iter().map(|m| m.size))
        .sum()
}

/// Files that cannot be read, are damaged, are too large or are not wanted, and a refused archive:
/// the last message says the scan's sum, neither short of it nor past it.
#[test]
fn the_bytes_come_to_the_scans_sum_whatever_became_of_the_files() {
    let limits = Limits {
        member_bytes: 800 * KIB as u64,
        ..Limits::A11
    };
    let mut refused = fates();
    refused.file(
        "Zips/Refused.7z",
        broken_7z(&[("Lost.nes", &bytes("lost", 20_000))]),
    );
    for (name, drive, bad) in [("fates", fates(), 1), ("a refused archive", refused, 2)] {
        let codes = request_with(&drive, &every(), MemoryStage::new(), limits).codes();
        let count = |p| codes.iter().filter(|c| **c == p).count();
        assert_eq!(count(Problem::BadArchive), bad, "{name}: {codes:?}");
        assert_eq!(count(Problem::Unreadable), 1, "{name}: {codes:?}");
        assert_eq!(count(Problem::MemberTooLarge), 1, "{name}: {codes:?}");
        for request in [every(), only(&["nes"]), only(&[""])] {
            let (progress, ended) = told(&drive, &request, Duration::from_secs(2), limits);
            assert!(matches!(ended, Ended::Done(_)));
            let sum = scanned(&drive, &request, limits);
            let last = progress.last().expect("progress was told").2;
            assert_eq!(last, sum, "{name}: {request:?}: {progress:?}");
        }
    }
}

/// A refused archive between two good files is behind the import whole, and what it copied is what was
/// written: a rate made of `copied` does not see the jump of `bytes`.
#[test]
fn a_refused_archive_moves_the_bytes_and_copies_nothing() {
    let good = 300 * KIB as u64;
    let lost = 2 * 1024 * KIB;
    let mut drive = FakeDrive::new();
    drive
        .file("A.nes", bytes("a", 300 * KIB))
        .file("B.7z", broken_7z(&[("Lost.nes", &bytes("lost", lost))]))
        .file("C.nes", bytes("c", 300 * KIB));
    let step = Duration::from_secs(2);
    let (progress, copied, ended) = told_copied(&drive, &every(), step, Limits::A11);
    assert!(matches!(ended, Ended::Done(d) if d.entries == 2));
    let last = progress.last().expect("progress was told").2;
    assert_eq!(last, 2 * good + lost as u64);
    assert!(copied.is_sorted(), "{copied:?}");
    // At most the piece the decoder gave before it met the damage.
    let copied = *copied.last().expect("one for each");
    assert!(
        (2 * good..2 * good + 64 * KIB as u64).contains(&copied),
        "{copied}"
    );
}

/// A 7z whose packed data is damaged (its header is whole): refused when it is unpacked.
fn broken_7z(files: &[(&str, &[u8])]) -> Vec<u8> {
    let mut archive = seven_z(files, true);
    let (header, _) = header_7z(&archive);
    for byte in &mut archive[40..header] {
        *byte ^= 0x5a;
    }
    archive
}

/// A file the walk says is over the cap is refused before a byte of it is copied, as the scan
/// refuses it: 16 GiB would be copied for nothing.
#[test]
fn a_file_over_the_cap_is_never_opened() {
    let mut drive = FakeDrive::new();
    drive
        .file("Huge.nes", bytes("huge", 2000))
        .file("Small.nes", bytes("small", 10));
    let limits = Limits {
        member_bytes: 1000,
        ..Limits::A11
    };
    let drive = Watched::new(drive);
    let run = request_with(&drive, &every(), MemoryStage::new(), limits);
    assert_eq!(run.codes(), [Problem::MemberTooLarge]);
    assert_eq!(drive.opened(), ["Small.nes"]);
}

/// A client that is gone (a cancel closes the connection) ends the job at its next message, inside
/// the file it writes, and leaves no part of it.
#[test]
fn a_connection_that_is_gone_ends_the_copy_of_a_file() {
    let mut drive = FakeDrive::new();
    drive.file("Large.nes", bytes("large", 3 * 1024 * KIB));
    let clock = Clock::new(Duration::from_secs(1));
    let mut sink = Told {
        clock: &clock,
        progress: Vec::new(),
        copied: Vec::new(),
        gone_at: Some(3),
    };
    let stage = MemoryStage::new();
    let ended = import::run(
        &drive,
        &systems(),
        &every(),
        &mut stage.clone(),
        &mut sink,
        &|| clock.look(),
    );
    assert_eq!(
        ended.expect_err("the connection is gone").kind(),
        io::ErrorKind::BrokenPipe
    );
    assert_eq!(sink.progress.last().map(|p| p.1), Some(0), "in the file");
    assert!(stage.memory().files.is_empty());
}
