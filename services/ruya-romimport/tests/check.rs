//! The check of sets that lie on a drive already (ADR-048 A42.11, RUY-2238): each set gets one answer,
//! in the request's order; a hostile one is refused by name and costs the others nothing; nothing is
//! staged and no archive is opened. That a set gives the entry its import made is
//! `mover_agrees.rs`'s test. And `leave_out`: a location's own folder is not there for a scan or an
//! import.

mod common;

use std::cell::Cell;
use std::io;
use std::sync::Mutex;
use std::time::Duration;

use common::*;
use ruya_fs::walk::{Listing, Meta, ScanSource};
use ruya_fs::{NotFollowed, OtherMount};
use ruya_ids::MAX_SET_FOLDER_NAMES;
use ruya_romimport::digest;
use ruya_romimport::import::{self, Drive, Ended, Sink};
use ruya_romimport::limits::{Limits, MAX_DESCRIPTOR};
use ruya_romimport::problem::{Failure, Problem};
use ruya_romimport::serve::{describe, Served};
use ruya_romimport::stage::MemoryStage;
use ruya_romimport::wire::{
    decode, encode, CheckProblem, CheckSet, Checked, EntryKind, Message, Request, Wanted,
    MAX_READINGS,
};

fn id(n: usize) -> String {
    format!("{n:032x}")
}

fn at(folder: &str, n: usize) -> CheckSet {
    CheckSet {
        folder: folder.to_owned(),
        id: id(n),
    }
}

/// The answers of a run: each set's `checked`, or its problem and the name in its folder.
type Answer = Result<Checked, (Problem, String)>;

/// Every set of `run` answered once and in order.
fn answers(run: &Run) -> Vec<Answer> {
    let mut out = Vec::new();
    for m in &run.messages {
        assert_eq!(decode(&encode(m)).as_ref(), Ok(m), "gamedata reads it");
        let (set, answer) = match m {
            Message::Checked(c) => (c.set, Ok(c.clone())),
            Message::CheckProblem(CheckProblem { set, problem, name }) => {
                (*set, Err((*problem, name.clone())))
            }
            Message::Progress { .. } | Message::Done(_) => continue,
            other => panic!("not a check's message: {other:?}"),
        };
        assert_eq!(usize::from(set), out.len(), "in the request's order");
        out.push(answer);
    }
    out
}

fn check_on<D: Drive>(drive: &D, sets: Vec<CheckSet>, limits: Limits) -> Run {
    let asked = sets.len();
    let run = request_with(drive, &Request::Check(sets), MemoryStage::new(), limits);
    assert_eq!(answers(&run).len(), asked, "one answer for each set");
    assert_eq!(run.stage.memory().creates, 0, "nothing is staged");
    assert!(matches!(run.messages.last(), Some(Message::Done(_))));
    run
}

fn checked_done(run: &Run) -> ruya_romimport::wire::Done {
    match run.ended {
        Ended::Checked(d) => d,
        ref other => panic!("the check did not finish: {other:?}"),
    }
}

/// `<folder>/<id n>/<name>`.
fn path(folder: &str, n: usize, name: &str) -> String {
    format!("{folder}/{}/{name}", id(n))
}

/// Each hostile or broken set gets its own problem and name, and the good ones around them are checked.
#[test]
fn a_bad_set_is_named_and_the_next_is_checked() {
    let game = |d: &mut FakeDrive, n: usize| {
        d.file(&path("nes", n, "Good.nes"), bytes("good", 64));
    };
    let two_tracks = cue(&[("a.bin", "MODE1/2352"), ("b.bin", "AUDIO")]);
    let long = "x".repeat(MAX_DESCRIPTOR as usize + 1);
    type Plant<'a> = Box<dyn Fn(&mut FakeDrive, usize) + 'a>;
    let file = |name: &'static str| -> Plant<'_> {
        Box::new(move |d, n| {
            d.file(&path("nes", n, name), *b"bytes");
        })
    };
    let cases: Vec<(&str, Plant, Problem, &str)> = vec![
        ("no folder", Box::new(|_, _| {}), Problem::Unreadable, ""),
        (
            "an empty folder",
            Box::new(|d, n| {
                d.dir(&format!("nes/{}", id(n)));
            }),
            Problem::NotOneGame,
            "",
        ),
        (
            "a file where the set belongs",
            Box::new(|d, n| {
                d.file(&format!("nes/{}", id(n)), *b"x");
            }),
            Problem::NotOneGame,
            "",
        ),
        (
            "a link where the set belongs",
            Box::new(|d, n| {
                d.link(&format!("nes/{}", id(n)));
            }),
            Problem::LinkOrDevice,
            "",
        ),
        ("no game", file("Save.srm"), Problem::NotOneGame, ""),
        (
            "an archive alone",
            file("Game.zip"),
            Problem::NotOneGame,
            "",
        ),
        (
            "an empty playlist",
            Box::new(|d, n| {
                d.file(&path("nes", n, "Game.m3u"), "# nothing\n");
            }),
            Problem::NotOneGame,
            "",
        ),
        (
            "two games",
            Box::new(|d, n| {
                game(d, n);
                d.file(&path("nes", n, "Other.nes"), *b"other");
            }),
            Problem::NotOneGame,
            "",
        ),
        (
            "notes that are a Mega Drive game by their name",
            Box::new(|d, n| {
                game(d, n);
                d.file(&path("nes", n, "notes.md"), "# notes\n");
            }),
            Problem::NotOneGame,
            "",
        ),
        (
            "a folder beside the game",
            Box::new(|d, n| {
                game(d, n);
                d.dir(&path("nes", n, "more"));
            }),
            Problem::NotOneGame,
            "more",
        ),
        (
            "a hidden folder",
            Box::new(|d, n| {
                game(d, n);
                d.dir(&path("nes", n, ".more"));
            }),
            Problem::NotOneGame,
            ".more",
        ),
        (
            "a link beside the game",
            Box::new(|d, n| {
                game(d, n);
                d.link(&path("nes", n, "Link.nes"));
            }),
            Problem::LinkOrDevice,
            "Link.nes",
        ),
        (
            "a FIFO",
            Box::new(|d, n| {
                d.fifo(&path("nes", n, "Game.nes"));
            }),
            Problem::LinkOrDevice,
            "Game.nes",
        ),
        (
            "a control character",
            file("Ga\u{1b}[31mme.nes"),
            Problem::BadName,
            "Ga?[31mme.nes",
        ),
        (
            "a direction override",
            file("Game\u{202e}sen.nes"),
            Problem::BadName,
            "Game?sen.nes",
        ),
        (
            "a file that does not open",
            Box::new(|d, n| {
                d.unreadable(&path("nes", n, "Game.nes"));
            }),
            Problem::Unreadable,
            "Game.nes",
        ),
        (
            "a descriptor that does not open",
            Box::new(|d, n| {
                d.unreadable(&path("nes", n, "Game.cue"));
            }),
            Problem::Unreadable,
            "Game.cue",
        ),
        (
            "a track that is gone",
            Box::new(|d, n| {
                d.file(&path("nes", n, "Game.cue"), two_tracks.clone())
                    .file(&path("nes", n, "a.bin"), *b"a");
            }),
            Problem::MemberMissing,
            "Game.cue",
        ),
        (
            "a cue that points out of its folder",
            Box::new(|d, n| {
                let out = cue(&[("../../../etc/shadow", "MODE1/2352")]);
                d.file(&path("nes", n, "Game.cue"), out);
            }),
            Problem::MemberNotSibling,
            "Game.cue",
        ),
        (
            "a playlist of an archive, which no import makes",
            Box::new(|d, n| {
                d.file(&path("nes", n, "Game.m3u"), "Disc.zip\n")
                    .file(&path("nes", n, "Disc.zip"), *b"PK");
            }),
            Problem::MemberMissing,
            "Game.m3u",
        ),
        (
            "a descriptor of 64 KiB and a byte",
            Box::new(|d, n| {
                d.file(&path("nes", n, "Game.cue"), long.clone());
            }),
            Problem::SetBad,
            "Game.cue",
        ),
        (
            "too many names",
            Box::new(|d, n| {
                for i in 0..=MAX_SET_FOLDER_NAMES {
                    d.file(&path("nes", n, &format!("{i}.txt")), *b"x");
                }
            }),
            Problem::TooManyFiles,
            "",
        ),
    ];
    let mut drive = FakeDrive::new();
    let mut sets = Vec::new();
    for (n, (_, plant, ..)) in cases.iter().enumerate() {
        plant(&mut drive, 2 * n);
        game(&mut drive, 2 * n + 1);
        sets.extend([at("nes", 2 * n), at("nes", 2 * n + 1)]);
    }
    let run = check_on(&drive, sets, Limits::A11);
    let answers = answers(&run);
    for (pair, (what, _, problem, name)) in answers.chunks(2).zip(&cases) {
        assert_eq!(pair[0], Err((*problem, (*name).to_owned())), "{what}");
        assert!(pair[1].is_ok(), "the set after {what}: {:?}", pair[1]);
    }
    let done = checked_done(&run);
    assert_eq!(done.entries as usize, cases.len());
    assert_eq!(done.problems as usize, cases.len());
    // The journal has each problem with its set's folder, in the shown form.
    let journal = run.journal.join("\n");
    let bad = cases.iter().position(|c| c.0 == "a control character");
    let shown = path("nes", 2 * bad.expect("the case"), "Ga?[31mme.nes");
    let shown = format!("problem bad-name: {shown:?}");
    assert!(journal.contains(&shown), "{journal}");
}

/// What lies beside a game does not refuse it and is only counted; no archive is opened, nothing but the
/// game is read.
#[test]
fn a_save_and_what_other_systems_leave_stay_beside_the_game() {
    let mut drive = FakeDrive::new();
    let body = bytes("game", 900);
    drive
        .file(&path("snes", 1, "Game.sfc"), body.clone())
        .file(&path("snes", 1, "Game.srm"), *b"a save")
        .file(&path("snes", 1, "Game.zip"), *b"PK")
        .file(&path("snes", 1, "desktop.ini"), *b"x")
        .file(&path("snes", 1, "._Game.sfc"), *b"x");
    let watched = Watched::new(drive);
    let run = check_on(&watched, vec![at("snes", 1)], Limits::A11);
    let game = answers(&run)[0].clone().expect("the game");
    assert_eq!(game.members[0].sha1, digest::of(&body).sha1);
    assert_eq!(watched.opened(), [path("snes", 1, "Game.sfc")]);
    let done = checked_done(&run);
    assert_eq!((done.not_games, done.bytes, done.walked), (3, 900, 5));
    assert_eq!(
        describe(&Served::Job(run.ended)),
        "checked: 1 sets, 0 refused, 900 bytes read, 3 files beside them"
    );
}

/// The folder names the system: a file whose name alone does not tell (an iso, a `.md`) is taken without
/// reading its signature, in any system's folder.
#[test]
fn a_game_only_its_bytes_would_tell_is_taken() {
    let mut drive = FakeDrive::new();
    drive
        .file(&path("xbox", 1, "Game.iso"), bytes("no signature", 70_000))
        .file(&path("needs-system", 2, "Game.md"), bytes("nor here", 600));
    let sets = vec![at("xbox", 1), at("needs-system", 2)];
    let run = check_on(&drive, sets, Limits::A11);
    for answer in answers(&run) {
        assert_eq!(answer.expect("a game").kind, EntryKind::File);
    }
}

/// A file read shorter or longer than it was listed, and a descriptor that is another one when it is
/// hashed than when it was recognised, are no answer to file; a member over the cap is not read.
#[test]
fn a_file_that_changes_while_it_is_read_is_refused() {
    let mut drive = FakeDrive::new();
    drive
        .file(&path("nes", 1, "Short.nes"), bytes("a", 500))
        .file(&path("nes", 2, "Long.nes"), bytes("b", 500))
        .file(&path("psx", 3, "Game.cue"), cue(&[("a.bin", "MODE1/2352")]))
        .file(&path("psx", 3, "a.bin"), bytes("t", 500))
        .file(&path("nes", 4, "Large.nes"), bytes("c", 5001))
        .file(&path("nes", 5, "Good.nes"), bytes("d", 5000));
    let mut watched = Watched::new(drive);
    watched.changes = vec![
        (path("nes", 1, "Short.nes"), 1, bytes("a", 499)),
        (path("nes", 2, "Long.nes"), 1, bytes("b", 501)),
        (
            path("psx", 3, "Game.cue"),
            2,
            cue(&[("b.bin", "MODE1/2352")]).into_bytes(),
        ),
    ];
    let limits = Limits {
        member_bytes: 5000,
        ..Limits::A11
    };
    let sets = [("nes", 1), ("nes", 2), ("psx", 3), ("nes", 4), ("nes", 5)];
    let sets = sets.map(|(folder, n)| at(folder, n)).to_vec();
    let answers = answers(&check_on(&watched, sets, limits));
    let refused = |p, name: &str| Err((p, name.to_owned()));
    assert_eq!(answers[0], refused(Problem::Unreadable, "Short.nes"));
    assert_eq!(answers[1], refused(Problem::Unreadable, "Long.nes"));
    assert_eq!(answers[2], refused(Problem::SetBad, "Game.cue"));
    assert_eq!(answers[3], refused(Problem::MemberTooLarge, "Large.nes"));
    assert!(answers[4].is_ok());
    assert!(!watched.opened().contains(&path("nes", 4, "Large.nes")));
}

/// The descriptors of one set share one budget; the next set has its own.
#[test]
fn each_set_has_its_own_budget_of_descriptors() {
    let mut drive = FakeDrive::new();
    let one = cue(&[("a.bin", "MODE1/2352")]);
    for n in [1, 2] {
        drive
            .file(&path("psx", n, "Game.cue"), one.clone())
            .file(&path("psx", n, "a.bin"), bytes("t", 50));
    }
    drive.file(&path("psx", 2, "Game.m3u"), "Game.cue\n");
    let limits = Limits {
        descriptor_text: one.len() as u64,
        ..Limits::A11
    };
    let sets = vec![at("psx", 1), at("psx", 2), at("psx", 1)];
    let answers = answers(&check_on(&drive, sets, limits));
    assert!(answers[0].is_ok());
    let over = (Problem::TooManySets, "Game.m3u".to_owned());
    assert_eq!(answers[1], Err(over));
    assert!(answers[2].is_ok());
}

/// A location's folder whose parts differ from the plain drive: another device below it, a root that
/// does not open, a set whose listing is not whole.
struct Odd {
    drive: FakeDrive,
    /// This folder is on another device.
    mounted: String,
    /// The root cannot be looked at.
    away: bool,
    /// A name of this folder is not UTF-8.
    unnamed: String,
}

impl ScanSource for Odd {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        let mut listing = self.drive.list(dir, max, stop)?;
        listing.skipped = usize::from(dir == self.unnamed);
        Ok(listing)
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        if self.away {
            return Err("no medium".into());
        }
        let mut meta = self.drive.stat(path)?;
        if path == self.mounted {
            meta.dev += 1;
        }
        Ok(meta)
    }
}

impl Drive for Odd {
    type File = io::Cursor<Vec<u8>>;

    fn open(&self, rel: &str) -> io::Result<Self::File> {
        self.drive.open(rel)
    }
}

#[test]
fn another_mount_a_name_nobody_can_read_and_a_drive_that_left_are_refused() {
    let mut drive = FakeDrive::new();
    for n in [1, 2, 3] {
        drive.file(&path("nes", n, "Game.nes"), *b"game");
    }
    let mut odd = Odd {
        drive,
        mounted: format!("nes/{}", id(1)),
        away: false,
        unnamed: format!("nes/{}", id(2)),
    };
    let sets = || vec![at("nes", 1), at("nes", 2), at("nes", 3)];
    let answered = answers(&check_on(&odd, sets(), Limits::A11));
    let refused = |p| Err((p, String::new()));
    assert_eq!(answered[0], refused(Problem::LinkOrDevice));
    assert_eq!(answered[1], refused(Problem::WalkIncomplete));
    assert!(answered[2].is_ok());
    odd.away = true;
    let request = Request::Check(sets());
    let run = request_with(&odd, &request, MemoryStage::new(), Limits::A11);
    let gone = Failure::DriveUnreadable;
    assert_eq!(run.ended, Ended::Failed(gone));
    assert_eq!(run.messages, [Message::Failed(gone)]);
}

/// A drive whose files do not open: those of `linked` are behind a link, the others on another mount
/// of the same device (a bind mount), which only the open can tell.
struct Bound {
    drive: FakeDrive,
    linked: String,
}

impl ScanSource for Bound {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        self.drive.list(dir, max, stop)
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        self.drive.stat(path)
    }
}

impl Drive for Bound {
    type File = io::Cursor<Vec<u8>>;

    fn open(&self, rel: &str) -> io::Result<Self::File> {
        if rel.starts_with(&self.linked) {
            return Err(NotFollowed::error(rel));
        }
        Err(OtherMount {
            rel: rel.into(),
            mount: 2,
            root: 1,
        }
        .error())
    }
}

/// What the listing cannot tell, the open does: a bind mount of the drive itself, and a link put there
/// since. And a system's folder that is no folder is named so, not as a set that cannot be read.
#[test]
fn a_bind_mount_and_a_link_above_the_set_are_link_or_device() {
    let mut drive = FakeDrive::new();
    drive
        .file(&path("nes", 1, "Game.nes"), *b"game")
        .file(&path("nes", 2, "Game.cue"), cue(&[("a.bin", "AUDIO")]))
        .file(&path("nes", 2, "a.bin"), *b"a")
        .file(&path("nes", 3, "Game.nes"), *b"game")
        .link("snes")
        .fifo("gb");
    let bound = Bound {
        drive,
        linked: format!("nes/{}", id(3)),
    };
    let sets = vec![
        at("nes", 1),
        at("nes", 2),
        at("nes", 3),
        at("snes", 4),
        at("gb", 5),
        at("gba", 6),
    ];
    let refused = |p, name: &str| Err((p, name.to_owned()));
    let wanted = [
        refused(Problem::LinkOrDevice, "Game.nes"),
        refused(Problem::LinkOrDevice, "Game.cue"),
        refused(Problem::LinkOrDevice, "Game.nes"),
        refused(Problem::LinkOrDevice, ""),
        refused(Problem::LinkOrDevice, ""),
        refused(Problem::Unreadable, ""),
    ];
    assert_eq!(answers(&check_on(&bound, sets, Limits::A11)), wanted);
}

/// A sink that ends the connection after `left` messages.
struct Leaves(Cell<usize>, Mutex<Vec<Message>>);

impl Sink for Leaves {
    fn send(&mut self, msg: &Message) -> io::Result<()> {
        if self.0.get() == 0 {
            return Err(io::ErrorKind::BrokenPipe.into());
        }
        self.0.set(self.0.get() - 1);
        self.1.lock().unwrap().push(msg.clone());
        Ok(())
    }

    fn journal(&mut self, _line: &str) {}
}

/// The progress is told before anything is read, then at most once a second, also inside a file; it never
/// goes back. A connection that ends (a cancel) ends the check, in a file too.
#[test]
fn the_progress_is_told_once_a_second_and_a_cancel_ends_the_check() {
    let mut drive = FakeDrive::new();
    // Three pieces of the copy loop, and a set refused after one of them was read.
    drive
        .file(&path("nes", 1, "Large.nes"), bytes("l", 700 * 1024))
        .file(&path("nes", 2, "Game.nes"), bytes("s", 100));
    let request = Request::Check(vec![at("nes", 1), at("nes", 2)]);
    let told = |step: Duration, left: usize| {
        let clock = Cell::new(Duration::ZERO);
        let mut sink = Leaves(Cell::new(left), Mutex::default());
        let ended = import::run(
            &drive,
            &systems(),
            &request,
            &mut MemoryStage::new(),
            &mut sink,
            &|| {
                clock.set(clock.get() + step);
                clock.get()
            },
        );
        (ended.is_ok(), sink.1.into_inner().unwrap())
    };
    let bytes_of = |messages: &[Message]| -> Vec<(u32, u64)> {
        let of = |m: &Message| match m {
            Message::Progress {
                files,
                bytes,
                copied,
            } => {
                assert_eq!(bytes, copied);
                Some((*files, *bytes))
            }
            _ => None,
        };
        messages.iter().filter_map(of).collect()
    };
    let (ended, messages) = told(Duration::from_secs(1), usize::MAX);
    assert!(ended);
    let kib = |n: u64| n * 1024;
    let all = [
        (0, 0),
        (0, kib(256)),
        (0, kib(512)),
        (0, kib(700)),
        (1, kib(700)),
        (1, kib(700) + 100),
    ];
    assert_eq!(bytes_of(&messages), all);
    let (_, messages) = told(Duration::from_millis(1), usize::MAX);
    assert_eq!(bytes_of(&messages), [(0, 0)], "one in the first second");
    let (ended, messages) = told(Duration::from_secs(1), 2);
    assert!(!ended, "the connection is gone inside the first file");
    assert_eq!(messages.len(), 2);
}

/// The image's systems give no file more readings than an answer carries.
#[test]
fn every_file_has_few_enough_readings() {
    let systems = systems();
    let rules = systems.list().iter().filter(|s| s.header.is_some()).count();
    assert!(rules < MAX_READINGS, "{rules} header rules");
}

/// A drive that is a location (ADR-048 A42.11): its own folder, in any case, is not there for a scan or an
/// import when the request says so, nothing of it is opened, counted or a problem; what is beside it is
/// the player's. Without `leave_out` (another console's drive) its games are imported.
#[test]
fn a_locations_folder_is_left_out_when_the_request_says_so() {
    for home in ["RuyaOS/ROMs", "ruyaos/roms", "RUYAOS/Roms"] {
        let mut drive = FakeDrive::new();
        let top = home.split('/').next().unwrap();
        drive
            .file("Mine.nes", bytes("mine", 30))
            .file(&format!("{top}/Captures/Beside.nes"), bytes("beside", 30))
            .file(&format!("backup/{home}/Old.nes"), bytes("old", 30))
            .file(&format!("{home}/ruyaos-location.json"), "{}")
            .file(&format!("{home}/nes/{}/Theirs.nes", id(1)), *b"theirs")
            .link(&format!("{home}/nes/link.nes"));
        let run_of = |leave_out: bool, scan: bool, limits: Limits| {
            let watched = Watched::new(drive.clone());
            let request = match scan {
                true => Request::Scan { leave_out },
                false => Request::Import {
                    wanted: Wanted::Every,
                    leave_out,
                },
            };
            let run = request_with(&watched, &request, MemoryStage::new(), limits);
            (run, watched.opened())
        };
        // As many entries as there are beside the folder: it does not take from the walk's cap either.
        let beside = 8;
        let few = Limits {
            walked: beside,
            ..Limits::A11
        };
        let (scan, _) = run_of(true, true, few);
        assert_eq!(scan.codes(), Vec::<Problem>::new(), "{home}");
        assert_eq!(scan.scanned().len(), 3, "{home}");
        let done = scan.scan_done();
        assert_eq!((done.files, done.folders, done.not_games), (3, 5, 0));
        let (import, opened) = run_of(true, false, few);
        assert_eq!(import.entries().len(), 3, "{home}");
        assert_eq!(import.done().walked as usize, beside);
        assert_eq!(opened.len(), 3, "{opened:?}");

        let (scan, _) = run_of(false, true, Limits::A11);
        assert_eq!(scan.scanned().len(), 4, "{home}");
        assert_eq!(scan.codes(), [Problem::LinkOrDevice]);
        let (import, _) = run_of(false, false, Limits::A11);
        assert_eq!(import.entries().len(), 4, "{home}");
    }
}
