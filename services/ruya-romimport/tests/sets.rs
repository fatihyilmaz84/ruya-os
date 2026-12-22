//! Multi-disc and multi-track sets end to end (ADR-048 point 4, A10 points 3 and 6; owner
//! 2026-11-29, lead-57): each is ONE entry with its members and the primary hash, on the drive
//! and in a zip or 7z; every refusal is a named problem and leaves nothing staged.

mod common;

use common::*;
use ruya_romimport::digest;
use ruya_romimport::import::{self, Sink};
use ruya_romimport::problem::Problem;
use ruya_romimport::sets::{self, SetKind};
use ruya_romimport::stage::MemoryStage;
use ruya_romimport::wire::{EntryKind, Message, Request, Wanted};
use ruya_systems::fixture::saturn_disc;
use std::time::Duration;

fn names(v: &[&str]) -> Vec<String> {
    v.iter().map(|s| s.to_string()).collect()
}

#[test]
fn an_m3u_listing_two_discs_is_one_entry_whose_hash_is_the_first_discs_primary() {
    let d1 = bytes("disc 1", 4096);
    let d2 = bytes("disc 2", 4096);
    let mut drive = FakeDrive::new();
    drive
        .file(
            "PSX/Game/Game.m3u",
            "Game (Disc 1).cue\nGame (Disc 2).cue\n",
        )
        .file(
            "PSX/Game/Game (Disc 1).cue",
            cue(&[("Game (Disc 1).bin", "MODE2/2352")]),
        )
        .file(
            "PSX/Game/Game (Disc 2).cue",
            cue(&[("Game (Disc 2).bin", "MODE2/2352")]),
        )
        .file("PSX/Game/Game (Disc 1).bin", d1.clone())
        .file("PSX/Game/Game (Disc 2).bin", d2.clone());
    let run = run(&drive);
    assert_eq!(run.codes(), Vec::<Problem>::new());
    assert_eq!(
        run.shapes(),
        [(
            "m3u".to_string(),
            "PSX/Game/Game.m3u".to_string(),
            String::new(),
            names(&[
                "Game.m3u",
                "Game (Disc 1).cue",
                "Game (Disc 1).bin",
                "Game (Disc 2).cue",
                "Game (Disc 2).bin"
            ])
        )],
        "one entry, its discs' cues and bins its members, none an entry of its own"
    );
    let e = run.entries()[0];
    assert_eq!(
        e.sha1_hex(),
        digest::of(&d1).sha1_hex(),
        "A10.6: the first disc's primary"
    );
    assert_eq!(e.discs, 2, "RUY-1591: the helper sends the m3u's two discs");
    for m in &e.members {
        assert_eq!(
            digest::of(&run.bytes(m.staged)),
            m.hashes,
            "{} is staged as hashed",
            m.name
        );
    }
    assert_eq!(run.bytes(e.members[4].staged), d2);
    assert_eq!(run.done().entries, 1);
}

#[test]
fn a_cue_with_three_bins_is_one_entry_whose_hash_is_its_first_data_track() {
    let t2 = bytes("data", 2352);
    let mut drive = FakeDrive::new();
    drive
        .file(
            "g/Game.cue",
            cue(&[
                ("Game (Track 1).bin", "AUDIO"),
                ("Game (Track 2).bin", "MODE1/2352"),
                ("Game (Track 3).bin", "AUDIO"),
            ]),
        )
        .file("g/Game (Track 1).bin", bytes("t1", 2352))
        .file("g/Game (Track 2).bin", t2.clone())
        .file("g/Game (Track 3).bin", bytes("t3", 2352));
    let run = run(&drive);
    let entries = run.entries();
    assert_eq!(entries.len(), 1);
    assert_eq!(entries[0].kind, EntryKind::Cue);
    assert_eq!(entries[0].members.len(), 4);
    assert_eq!(entries[0].sha1_hex(), digest::of(&t2).sha1_hex());
}

#[test]
fn a_99_track_disc_and_its_cue_are_100_members_and_import() {
    let tracks: Vec<String> = (1..=99)
        .map(|n| format!("Game (Track {n:02}).bin"))
        .collect();
    let spec: Vec<(&str, &str)> = tracks.iter().map(|t| (t.as_str(), "AUDIO")).collect();
    let mut drive = FakeDrive::new();
    drive.file("g/Game.cue", cue(&spec));
    for t in &tracks {
        drive.file(&format!("g/{t}"), bytes(t, 64));
    }
    let run = run(&drive);
    assert_eq!(run.codes(), Vec::<Problem>::new());
    assert_eq!(run.entries()[0].members.len(), 100);
}

/// ADR-048 A26: a gdi is the Dreamcast's by its descriptor and hashes its largest data track, loose,
/// in an archive and as the first disc of an m3u.
#[test]
fn a_gdi_is_one_dreamcast_entry_whose_hash_is_its_largest_data_track() {
    let gdi = |n: u8| {
        format!("3\n1 0 4 2352 {n}t1.bin 0\n2 756 0 2352 {n}t2.raw 0\n3 45000 4 2352 {n}t3.bin 0\n")
    };
    let large = |tag: &str| bytes(tag, 9 * 2352);
    let tracks = |n: u8, tag: &str| {
        [
            (format!("{n}t1.bin"), bytes(&format!("{tag} {n}t1"), 2352)),
            (format!("{n}t2.raw"), large(&format!("{tag} {n}t2"))),
            (format!("{n}t3.bin"), large(&format!("{tag} {n}t3"))),
        ]
    };
    let mut drive = FakeDrive::new();
    drive.file("dc/Game.gdi", gdi(1));
    for (name, data) in tracks(1, "loose") {
        drive.file(&format!("dc/{name}"), data);
    }
    let mut zipped = vec![Z::file("Zip.gdi", gdi(1))];
    zipped.extend(tracks(1, "zip").map(|(name, data)| Z::file(&name, data)));
    drive.file("dc.zip", zip(&zipped));
    drive
        .file("two/Two.m3u", "d1.gdi\nd2.gdi\n")
        .file("two/d1.gdi", gdi(1))
        .file("two/d2.gdi", gdi(2));
    for (name, data) in tracks(1, "m3u").into_iter().chain(tracks(2, "m3u")) {
        drive.file(&format!("two/{name}"), data);
    }
    let run = run(&drive);
    assert_eq!(run.codes(), Vec::<Problem>::new());
    let scanned = common::scan(&drive);
    let groups: Vec<&str> = scanned.scanned().iter().map(|e| e.group.as_str()).collect();
    assert_eq!(groups, ["dreamcast"; 3]);
    let mut got: Vec<_> = run
        .entries()
        .iter()
        .map(|e| {
            let place = if e.inner.is_empty() {
                &e.path
            } else {
                &e.inner
            };
            (place.clone(), e.sha1_hex(), e.members.len())
        })
        .collect();
    got.sort();
    let want = |place: &str, tag: &str, members| {
        let sha1 = digest::of(&large(&format!("{tag} 1t3"))).sha1_hex();
        (place.to_string(), sha1, members)
    };
    assert_eq!(
        got,
        [
            want("Zip.gdi", "zip", 4),
            want("dc/Game.gdi", "loose", 4),
            want("two/Two.m3u", "m3u", 9),
        ]
    );
}

/// RUY-1530 (ADR-048 A11 point 7): the order the importer sends (descriptor first, primary a file
/// it names, a single file its own primary) is the one `ruya_ids::check_member_order` accepts,
/// the rule gamedata's index and mover enforce; `Run::entries` asserts it for every entry.
#[test]
fn every_kind_of_entry_is_sent_in_the_order_gamedata_enforces() {
    let mut drive = FakeDrive::new();
    drive
        .file("a/Game.m3u", "Game (Disc 1).cue\nGame (Disc 2).cue\n")
        .file(
            "a/Game (Disc 1).cue",
            cue(&[("Game (Disc 1).bin", "MODE2/2352")]),
        )
        .file(
            "a/Game (Disc 2).cue",
            cue(&[("Game (Disc 2).bin", "MODE2/2352")]),
        )
        .file("a/Game (Disc 1).bin", bytes("d1", 100))
        .file("a/Game (Disc 2).bin", bytes("d2", 100))
        .file(
            "b/Game.cue",
            cue(&[("t1.bin", "AUDIO"), ("t2.bin", "MODE1/2352")]),
        )
        .file("b/t1.bin", bytes("t1", 100))
        .file("b/t2.bin", bytes("t2", 100))
        .file(
            "c/Game.gdi",
            "2\n1 0 0 2352 track01.raw 0\n2 756 4 2352 track02.bin 0\n",
        )
        .file("c/track01.raw", bytes("g1", 100))
        .file("c/track02.bin", bytes("g2", 100))
        .file("d/Cart.nes", bytes("nes", 100));
    let run = run(&drive);
    let entries = run.entries();
    let kinds: Vec<&str> = entries.iter().map(|e| e.kind.as_str()).collect();
    assert_eq!(kinds.len(), 4, "{kinds:?}");
    for e in entries {
        let more = e.members.len() > 1;
        assert_eq!(e.primary > 0, more, "{} {:?}", e.kind.as_str(), e.path);
    }
}

/// A folder of one descriptor and the files it may name; the problem it must get, and that
/// nothing of the set is imported or left staged.
fn refused(descriptor: (&str, &str), files: &[&str], want: Problem) {
    let mut drive = FakeDrive::new();
    drive.file(&format!("s/{}", descriptor.0), descriptor.1);
    for f in files {
        drive.file(&format!("s/{f}"), bytes(f, 100));
    }
    let run = run(&drive);
    assert!(
        run.problems()
            .contains(&(want, format!("s/{}", descriptor.0), String::new())),
        "{descriptor:?}: {:?}",
        run.problems()
    );
    assert!(
        run.entries().iter().all(|e| e.kind == EntryKind::File),
        "{descriptor:?}: no set entry"
    );
    let kept: Vec<u32> = run
        .entries()
        .iter()
        .flat_map(|e| e.members.iter().map(|m| m.staged))
        .collect();
    assert_eq!(
        run.staged(),
        kept,
        "{descriptor:?}: only what entries keep stays staged"
    );
}

#[test]
fn a_missing_member_is_refused() {
    let c = cue(&[("t1.bin", "MODE1/2352"), ("t2.bin", "AUDIO")]);
    refused(("g.cue", &c), &["t1.bin"], Problem::MemberMissing);
}

#[test]
fn a_member_path_with_dots_a_slash_or_a_drive_letter_is_refused() {
    for name in [
        "../t.bin",
        "sub/t.bin",
        "sub\\t.bin",
        "C:t.bin",
        "C:\\roms\\t.bin",
        "/t.bin",
    ] {
        let c = cue(&[(name, "MODE1/2352")]);
        refused(("g.cue", &c), &["t.bin"], Problem::MemberNotSibling);
        refused(("g.m3u", name), &["t.bin"], Problem::MemberNotSibling);
    }
}

#[test]
fn a_cue_that_names_a_bin_outside_its_folder_is_refused() {
    let mut drive = FakeDrive::new();
    drive
        .file("a/g.cue", cue(&[("../b/g.bin", "MODE1/2352")]))
        // A Saturn track: a loose `.bin` is a game only through its bytes (ADR-048 A20).
        .file("b/g.bin", saturn_disc("g"));
    let run = run(&drive);
    assert!(run
        .problems()
        .contains(&(Problem::MemberNotSibling, "a/g.cue".into(), String::new())));
    assert_eq!(run.shapes().len(), 1, "b/g.bin alone, as a file");
    assert_eq!(run.shapes()[0].1, "b/g.bin");
}

#[test]
fn a_member_that_is_a_link_is_refused() {
    let mut drive = FakeDrive::new();
    drive
        .file("s/g.cue", cue(&[("t.bin", "MODE1/2352")]))
        .link("s/t.bin");
    let run = run(&drive);
    assert!(run
        .problems()
        .contains(&(Problem::MemberLink, "s/g.cue".into(), String::new())));
    assert!(run
        .problems()
        .contains(&(Problem::LinkOrDevice, "s/t.bin".into(), String::new())));
    assert!(run.entries().is_empty());
    assert!(run.staged().is_empty());
}

#[test]
fn an_m3u_that_lists_itself_or_another_m3u_is_refused() {
    refused(("g.m3u", "g.m3u\n"), &[], Problem::SetNested);
    refused(("a.m3u", "b.m3u\n"), &["b.m3u"], Problem::SetNested);
}

#[test]
fn a_duplicate_member_is_refused() {
    let c = cue(&[("t.bin", "MODE1/2352"), ("T.BIN", "AUDIO")]);
    refused(("g.cue", &c), &["t.bin"], Problem::MemberDuplicate);
}

#[test]
fn an_entry_over_128_members_is_refused() {
    let tracks: Vec<String> = (1..=128).map(|n| format!("t{n:03}.bin")).collect();
    let spec: Vec<(&str, &str)> = tracks.iter().map(|t| (t.as_str(), "AUDIO")).collect();
    let c = cue(&spec);
    let files: Vec<&str> = tracks.iter().map(String::as_str).collect();
    refused(("g.cue", &c), &files, Problem::TooManyMembers);
}

#[test]
fn a_set_split_across_two_folders_is_not_guessed() {
    let mut drive = FakeDrive::new();
    drive
        .file("a/Game.cue", cue(&[("Game.bin", "MODE1/2352")]))
        .file("b/Game.bin", saturn_disc("g"));
    let run = run(&drive);
    assert!(run
        .problems()
        .contains(&(Problem::MemberMissing, "a/Game.cue".into(), String::new())));
    assert_eq!(
        run.shapes(),
        [(
            "file".to_string(),
            "b/Game.bin".to_string(),
            String::new(),
            names(&["Game.bin"])
        )]
    );
}

/// ADR-048 A30 point 1: every entry staged is sent, the playlists first, then the other sets, then
/// the files, each in the walk's order, whatever bytes they share: what is a duplicate is the
/// mover's to decide.
#[test]
fn the_playlists_then_the_sets_are_sent_first_and_no_copy_is_left_out() {
    let bin = saturn_disc("the bin");
    let mut drive = FakeDrive::new();
    drive
        // Walked first ("Backup" < "a" < "b"), sent after the sets.
        .file("Backup/Game.bin", bin.clone())
        .file("z/Game.bin", bin.clone());
    for f in ["a", "b"] {
        drive
            .file(&format!("{f}/Game.cue"), cue(&[("Game.bin", "MODE1/2352")]))
            .file(&format!("{f}/Game.bin"), bin.clone());
    }
    drive
        .file("c/Game.m3u", "Game.cue\n")
        .file("c/Game.cue", cue(&[("Game.bin", "MODE1/2352")]))
        .file("c/Game.bin", bin.clone());
    let run = run(&drive);
    assert_eq!(run.codes(), Vec::<Problem>::new());
    let paths: Vec<&str> = run.entries().iter().map(|e| e.path.as_str()).collect();
    assert_eq!(
        paths,
        [
            "c/Game.m3u",
            "a/Game.cue",
            "b/Game.cue",
            "Backup/Game.bin",
            "z/Game.bin"
        ]
    );
    assert_eq!(run.staged().len(), 3 + 2 + 2 + 1 + 1);
}

#[test]
fn a_zip_holding_a_set_imports_it_as_one_entry() {
    let t1 = bytes("zip t1", 3000);
    let z = zip(&[
        Z::dir("Game"),
        Z::file(
            "Game/Game.cue",
            cue(&[
                ("Game (Track 1).bin", "MODE1/2352"),
                ("Game (Track 2).bin", "AUDIO"),
            ]),
        ),
        Z::file("Game/Game (Track 1).bin", t1.clone()),
        Z::file("Game/Game (Track 2).bin", bytes("zip t2", 3000)),
        Z::file("Bonus.nes", "nes"),
        // Not a game (ADR-048 A16 point 3): never an entry.
        Z::file("readme.txt", "hello"),
    ]);
    let mut drive = FakeDrive::new();
    drive.file("roms/Game.zip", z);
    let run = run(&drive);
    assert_eq!(run.codes(), Vec::<Problem>::new());
    let mut shapes = run.shapes();
    shapes.sort();
    assert_eq!(
        shapes,
        [
            (
                "cue".to_string(),
                "roms/Game.zip".to_string(),
                "Game/Game.cue".to_string(),
                names(&["Game.cue", "Game (Track 1).bin", "Game (Track 2).bin"])
            ),
            (
                "file".to_string(),
                "roms/Game.zip".to_string(),
                "Bonus.nes".to_string(),
                names(&["Bonus.nes"])
            ),
        ]
    );
    assert_eq!(run.staged().len(), 4, "the readme is not staged");
    let set = run
        .entries()
        .into_iter()
        .find(|e| e.kind == EntryKind::Cue)
        .expect("the set");
    assert_eq!(set.sha1_hex(), digest::of(&t1).sha1_hex());
    assert_eq!(run.bytes(set.members[1].staged), t1);
}

#[test]
fn a_7z_holding_a_multi_disc_set_imports_it_as_one_entry() {
    let d1 = bytes("7z d1", 5000);
    let m3u = "Game (Disc 1).cue\nGame (Disc 2).cue\n".to_string();
    let c1 = cue(&[("Game (Disc 1).bin", "MODE2/2352")]);
    let c2 = cue(&[("Game (Disc 2).bin", "MODE2/2352")]);
    let d2 = bytes("7z d2", 5000);
    let files: [(&str, &[u8]); 5] = [
        ("Game/Game.m3u", m3u.as_bytes()),
        ("Game/Game (Disc 1).cue", c1.as_bytes()),
        ("Game/Game (Disc 2).cue", c2.as_bytes()),
        ("Game/Game (Disc 1).bin", &d1),
        ("Game/Game (Disc 2).bin", &d2),
    ];
    for solid in [false, true] {
        let mut drive = FakeDrive::new();
        drive.file("Game.7z", seven_z(&files, solid));
        let run = run(&drive);
        assert_eq!(run.codes(), Vec::<Problem>::new(), "solid {solid}");
        let entries = run.entries();
        assert_eq!(entries.len(), 1, "solid {solid}");
        assert_eq!(entries[0].kind, EntryKind::M3u);
        assert_eq!(
            (entries[0].path.as_str(), entries[0].inner.as_str()),
            ("Game.7z", "Game/Game.m3u")
        );
        assert_eq!(entries[0].members.len(), 5);
        assert_eq!(entries[0].sha1_hex(), digest::of(&d1).sha1_hex());
        assert_eq!(run.bytes(entries[0].members[4].staged), d2, "solid {solid}");
    }
}

/// The files of a folder one descriptor names, case ignored: what `ruya-pack rom-hash` shows the
/// import of the folder. Two that differ by case are both told, so `recognise` refuses them.
#[test]
fn the_files_a_descriptor_names_are_told_whatever_their_case() {
    let folder: Vec<String> = ["d1.bin", "D1.bin", "d2.bin", "Game.cue"]
        .map(String::from)
        .to_vec();
    let cue = b"FILE \"D1.BIN\" BINARY\n  TRACK 01 MODE1/2048\n";
    assert_eq!(
        sets::named(SetKind::Cue, cue, &folder),
        Ok(vec!["d1.bin".to_owned(), "D1.bin".to_owned()])
    );
    assert_eq!(
        sets::named(SetKind::Cue, b"\xff", &folder),
        Err(Problem::SetBad)
    );
}

/// The names at fault of a refused set go to a sink of this process only ([`Sink::at_fault`]): no
/// message to ruya-gamedata and no journal line holds one, on the drive and in an archive.
#[test]
fn the_names_at_fault_are_not_sent_and_not_journalled() {
    #[derive(Default)]
    struct Told {
        recorded: Recorded,
        at_fault: Vec<Vec<String>>,
    }
    impl Sink for Told {
        fn send(&mut self, msg: &Message) -> std::io::Result<()> {
            self.recorded.send(msg)
        }
        fn journal(&mut self, line: &str) {
            self.recorded.journal(line);
        }
        fn at_fault(&mut self, names: Vec<String>) {
            self.at_fault.push(names);
        }
    }
    let missing = b"FILE \"secret 1.bin\" BINARY\n  TRACK 01 MODE1/2048\n";
    let outside = b"FILE \"../secret 2.bin\" BINARY\n  TRACK 01 MODE1/2048\n";
    let mut drive = FakeDrive::new();
    drive
        .file("a/Game.cue", missing.to_vec())
        .file("b/Game.cue", outside.to_vec())
        .file("Game.zip", zip(&[Z::file("Game.cue", missing.to_vec())]));
    let mut told = Told::default();
    import::run(
        &drive,
        &systems(),
        &Request::Import(Wanted::Every),
        &mut MemoryStage::new(),
        &mut told,
        &|| Duration::ZERO,
    )
    .expect("the job runs");
    let mut names = told.at_fault.concat();
    names.sort_unstable();
    assert_eq!(names, ["../secret 2.bin", "secret 1.bin", "secret 1.bin"]);
    let Recorded { messages, journal } = told.recorded;
    let refused = |m: &&Message| matches!(m, Message::Problem { .. });
    assert_eq!(messages.iter().filter(refused).count(), 3);
    assert_eq!(journal.len(), 3, "{journal:?}");
    let said = format!("{messages:?} {journal:?}");
    assert!(!said.contains("secret"), "{said}");
}
