//! The helper's staging filter and the mover's choice agree (ADR-048 A16 point 6 and A25 point 3,
//! RUY-2060): the real helper job over one drive with loose, archived (zip and 7z) and set entries, a
//! signature conflict and CHD containers, and the real mover over what it staged, for every choice of
//! rows (`systems`) of that drive's scan, one row or several.

mod common;

use std::collections::{BTreeMap, BTreeSet};
use std::io::{self, Cursor};

use common::*;
use ruya_gamedata::collection::{Collection, Shared};
use ruya_gamedata::fsio::{CollectionDir, StagedStat, Staging, StateDir};
use ruya_gamedata::import::staged;
use ruya_gamedata::index::{Dump, Entry, Index, Member, Shape, MAX_INDEX};
use ruya_gamedata::mover::{self, Job, Outcome, Problem, StagedEntry};
use ruya_romimport::digest::hex;
use ruya_romimport::stage::{MemoryStage, Stage};
use ruya_romimport::wire::{CheckSet, Checked, Message, Request, Wanted};
use ruya_systems::fixture::{chd_container, saturn_disc, xiso};

const HELPER: u32 = 977;
/// The one entry only its bytes tell is no game: staged for the `""` row, then dropped (A20.6).
const NOT_A_GAME: &str = "boot.zip/isolinux.bin";

/// The bytes of the two sectors before `INDEX 01` in the A29 sets' tracks.
const PREGAP: usize = 2 * 2048;

/// The helper's staging folder as the mover reads it.
struct JobFolder(MemoryStage);

impl Staging for JobFolder {
    type File = Cursor<Vec<u8>>;

    fn open(&mut self, id: u32) -> io::Result<(Cursor<Vec<u8>>, StagedStat)> {
        let bytes = self.0.memory().files.get(&id).cloned();
        let bytes = bytes.ok_or_else(|| io::Error::from(io::ErrorKind::NotFound))?;
        let stat = StagedStat {
            regular: true,
            links: 1,
            uid: HELPER,
            size: bytes.len() as u64,
        };
        Ok((Cursor::new(bytes), stat))
    }

    fn share(&mut self, _: &Cursor<Vec<u8>>, _: &std::fs::File) -> io::Result<bool> {
        Ok(false)
    }

    fn remove(&mut self, id: u32) -> io::Result<()> {
        self.0.remove(id)
    }
}

fn drive() -> FakeDrive {
    let cue = |bin: &str| format!("FILE \"{bin}\" BINARY\n  TRACK 01 MODE1/2048\n");
    let mut megadrive = vec![0u8; 0x200];
    megadrive[0x100..0x110].copy_from_slice(b"SEGA MEGA DRIVE ");
    // Sets that sign behind a pregap, in a track that is not their primary (A29).
    let two = |rem: &str| {
        format!(
            "FILE \"a.bin\" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 00 00:00:00\n    INDEX 01 00:00:02\n\
             {rem}FILE \"b.bin\" BINARY\n  TRACK 02 MODE1/2048\n    INDEX 00 00:00:00\n    INDEX 01 00:00:02\n"
        )
    };
    let gd_rom = two("REM HIGH-DENSITY AREA\n");
    let behind = |disc: &[u8], extra: usize| [&vec![0; PREGAP], disc, &vec![0; extra]].concat();
    let saturn = |tag: &str| behind(&saturn_disc(tag), 0);
    let largest = |tag: &str| behind(tag.as_bytes(), 9000);
    let katana = |tag: &str| {
        let mut disc = [b"SEGA SEGAKATANA ", tag.as_bytes()].concat();
        disc.resize(4096, 0);
        behind(&disc, 9000)
    };
    let gdi = "2\n1 0 4 2352 t1.bin 0\n2 45000 4 2352 t2.bin 0\n";
    let mut drive = FakeDrive::new();
    drive
        // GD-ROM sets: the descriptor names the system, wherever the set is (A26).
        .file("dc/Loose.gdi", gdi)
        .file("dc/t1.bin", *b"dc 1")
        .file("dc/t2.bin", *b"dc track 2")
        .file("dc2/Two.m3u", "One.gdi\n")
        .file("dc2/One.gdi", gdi)
        .file("dc2/t1.bin", *b"m3u 1")
        .file("dc2/t2.bin", *b"m3u track 2")
        .file(
            "dc.zip",
            zip(&[
                Z::file("Zipped.gdi", gdi),
                Z::file("t1.bin", *b"zip 1"),
                Z::file("t2.bin", *b"zip track 2"),
            ]),
        )
        .file("sat/Loose.cue", two(""))
        .file("sat/a.bin", saturn("loose"))
        .file("sat/b.bin", largest("loose"))
        .file("sat2/Two.m3u", "One.cue\n")
        .file("sat2/One.cue", two(""))
        .file("sat2/a.bin", saturn("m3u"))
        .file("sat2/b.bin", largest("m3u"))
        .file(
            "sat.zip",
            zip(&[
                Z::file("Zipped.cue", two("")),
                Z::file("a.bin", saturn("zip")),
                Z::file("b.bin", largest("zip")),
            ]),
        )
        .file("gd/Redump.cue", gd_rom)
        .file("gd/a.bin", saturn("not the boot track"))
        .file("gd/b.bin", katana("redump"))
        .file("Loose.nes", *b"loose nes")
        .file("Loose.sfc", *b"loose snes")
        .file("Loose.iso", xiso(&["default.xbe", "loose"]))
        .file("Both.iso", xiso(&["default.xbe", "default.xex"]))
        .file("Loose.chd", chd_container("loose"))
        .file(
            "chd.zip",
            zip(&[Z::file("Zip.chd", chd_container("zipped"))]),
        )
        .file(
            "pack.7z",
            seven_z(
                &[
                    ("Packed.sfc", b"7z snes"),
                    ("Packed.chd", &chd_container("7z")),
                ],
                true,
            ),
        )
        .file("discs/Loose.cue", cue("Loose.bin"))
        .file("discs/Loose.bin", *b"loose track")
        .file("cart.zip", zip(&[Z::file("Zelda.nes", *b"zipped nes")]))
        .file("sonic.zip", zip(&[Z::file("Sonic.md", megadrive)]))
        .file(
            "disc.zip",
            zip(&[Z::file("Halo.iso", xiso(&["default.xbe", "zipped"]))]),
        )
        .file(
            "set.zip",
            zip(&[
                Z::file("Set.cue", cue("Set.bin")),
                Z::file("Set.bin", *b"zipped track"),
            ]),
        )
        .file("boot.zip", zip(&[Z::file("isolinux.bin", *b"boot code")]));
    drive
}

/// What one helper job of `wanted` staged: each entry by its place on the drive, as the mover
/// takes it, and the staging folder.
fn helper(wanted: &Wanted) -> (BTreeMap<String, StagedEntry>, MemoryStage) {
    let (entries, stage) = helper_on(&drive(), wanted);
    (entries.into_iter().collect(), stage)
}

/// The same for any drive, in the order the helper sends.
fn helper_on(drive: &FakeDrive, wanted: &Wanted) -> (Vec<(String, StagedEntry)>, MemoryStage) {
    let run = request(
        drive,
        &ruya_romimport::wire::Request::Import {
            wanted: wanted.clone(),
            leave_out: false,
        },
        MemoryStage::new(),
    );
    assert_eq!(run.problems(), []);
    let entries = run
        .entries()
        .into_iter()
        .map(|e| {
            let place = match e.inner.as_str() {
                "" => e.path.clone(),
                inner => format!("{}/{inner}", e.path),
            };
            (place, staged(e.clone()))
        })
        .collect();
    (entries, run.stage)
}

/// The mover's import of `entries` for `wanted` into an empty collection: each entry's outcome,
/// and the system of each it filed.
fn mover(
    entries: &BTreeMap<String, StagedEntry>,
    stage: MemoryStage,
    wanted: &Wanted,
) -> (BTreeMap<String, Outcome>, BTreeMap<String, String>) {
    let entries: Vec<_> = entries.clone().into_iter().collect();
    mover_on(&entries, stage, wanted)
}

/// The same for entries in the helper's order.
fn mover_on(
    entries: &[(String, StagedEntry)],
    stage: MemoryStage,
    wanted: &Wanted,
) -> (BTreeMap<String, Outcome>, BTreeMap<String, String>) {
    let (outcomes, filed, _) = mover_into(entries, stage, wanted);
    let filed = filed.into_iter().map(|(place, e)| (place, e.system));
    (outcomes, filed.collect())
}

/// The same with the entries of the index it wrote, and the collection's folder.
fn mover_into(
    entries: &[(String, StagedEntry)],
    stage: MemoryStage,
    wanted: &Wanted,
) -> (
    BTreeMap<String, Outcome>,
    BTreeMap<String, Entry>,
    tempfile::TempDir,
) {
    let coll = tempfile::tempdir().expect("the collection folder");
    let state = tempfile::tempdir().expect("the state folder");
    let shared = Shared::new(Collection::new(systems(), Ok(Index::default())));
    let mut n = 0u8;
    let mut random = move || {
        n += 1;
        Ok([n; ruya_ids::ENTRY_ID_BYTES])
    };
    let mut job = Job {
        fs: &mut CollectionDir::open(coll.path()).expect("the collection"),
        staging: &mut JobFolder(stage),
        store: &mut StateDir::open(state.path()).expect("the state"),
        helper_uid: HELPER,
        free_bytes: &|| Ok(u64::MAX),
        random: &mut random,
        index_cap: MAX_INDEX,
        added: 0,
        wanted,
        journal: &|_| {},
    };
    let list: Vec<StagedEntry> = entries.iter().map(|(_, e)| e.clone()).collect();
    let moved = mover::import(&shared, &mut job, &list).expect("the import");
    let outcomes: BTreeMap<String, Outcome> = entries
        .iter()
        .map(|(p, _)| p.clone())
        .zip(moved.outcomes)
        .collect();
    let collection = shared.read().expect("the collection");
    let index = collection.index().expect("its index");
    let filed = outcomes
        .iter()
        .filter_map(|(place, outcome)| match outcome {
            Outcome::Filed(id) => Some((place.clone(), index.get(id)?.clone())),
            _ => None,
        });
    let filed = filed.collect();
    (outcomes, filed, coll)
}

/// The rows the sheet shows for this drive: the groups of the helper's scan.
fn rows() -> BTreeSet<String> {
    scan(&drive())
        .scanned()
        .iter()
        .map(|e| e.group.clone())
        .collect()
}

/// The system the mover files each of the A29 sets under: loose, zipped and in an m3u, and a
/// Redump-style GD-ROM, all by the boot track the helper sent.
#[test]
fn sets_are_filed_by_the_boot_track_the_helper_sent() {
    let (all, stage) = helper(&Wanted::Every);
    let sets = [
        ("sat/Loose.cue", "saturn"),
        ("sat2/Two.m3u", "saturn"),
        ("sat.zip/Zipped.cue", "saturn"),
        ("gd/Redump.cue", "dreamcast"),
    ];
    for (place, system) in sets {
        let e = &all[place];
        assert_eq!(e.members[e.primary].name, "b.bin", "{place}: the largest");
        let boot = if system == "saturn" { "a.bin" } else { "b.bin" };
        assert_eq!((&*e.members[e.boot].name, e.boot_at), (boot, PREGAP as u64));
    }
    let (_, filed) = mover(&all, stage, &Wanted::Every);
    for (place, system) in sets {
        assert_eq!(filed[place], system, "{place}");
    }
    // The helper previews the loose ones by the same bytes; an archive's needs a system until then.
    let groups: Vec<String> = scan(&drive())
        .scanned()
        .iter()
        .filter(|e| {
            ["Loose.cue", "Two.m3u", "Zipped.cue", "Redump.cue"].contains(&&*e.members[0].name)
        })
        .map(|e| format!("{} {}", e.members[0].name, e.group))
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect();
    assert_eq!(
        groups,
        [
            "Loose.cue ",
            "Loose.cue saturn",
            "Redump.cue dreamcast",
            "Two.m3u dreamcast",
            "Two.m3u saturn",
            "Zipped.cue "
        ]
    );
}

#[test]
fn the_helper_and_the_mover_choose_the_same_entries_for_every_choice_of_rows() {
    let rows = rows();
    assert_eq!(
        rows.iter().map(String::as_str).collect::<Vec<_>>(),
        ["", "dreamcast", "nes", "saturn", "snes", "xbox"],
        "the drive covers these rows"
    );
    let rows: Vec<String> = rows.into_iter().collect();
    // Every choice of the sheet: each set of one row or more.
    for choice in 1..1usize << rows.len() {
        let chosen_rows: Vec<String> = rows
            .iter()
            .enumerate()
            .filter(|(n, _)| choice >> n & 1 == 1)
            .map(|(_, r)| r.clone())
            .collect();
        let wanted = Wanted::Only(chosen_rows.clone());
        // What the helper staged for the row, the mover takes: nothing is `not-chosen`.
        let (chosen, stage) = helper(&wanted);
        assert!(!chosen.is_empty(), "{chosen_rows:?}");
        for (place, outcome) in mover(&chosen, stage, &wanted).0 {
            match outcome {
                Outcome::Filed(_) => {}
                Outcome::Dropped => assert_eq!(place, NOT_A_GAME, "{chosen_rows:?}"),
                Outcome::Refused(p) => panic!("{chosen_rows:?}: {place} refused: {}", p.code()),
            }
        }
        // And of everything on the drive the mover takes no more than that.
        let (all, stage) = helper(&Wanted::Every);
        for (place, outcome) in mover(&all, stage, &wanted).0 {
            match outcome {
                Outcome::Filed(_) => {
                    assert!(chosen.contains_key(&place), "{chosen_rows:?}: {place}")
                }
                Outcome::Dropped => assert_eq!(place, NOT_A_GAME, "{chosen_rows:?}"),
                Outcome::Refused(p) => {
                    assert_eq!(p, Problem::NotChosen, "{chosen_rows:?}: {place}");
                    assert!(!chosen.contains_key(&place), "{chosen_rows:?}: {place}");
                }
            }
        }
    }
}

/// Each entry of `drive`, imported whole: its place, and the system it is filed under or what
/// became of it.
fn imported(drive: &FakeDrive) -> Vec<(String, String)> {
    let (entries, stage) = helper_on(drive, &Wanted::Every);
    let (outcomes, filed) = mover_on(&entries, stage, &Wanted::Every);
    outcomes
        .into_iter()
        .map(|(place, outcome)| {
            let what = match outcome {
                Outcome::Filed(_) => format!("filed {}", filed[&place]),
                Outcome::Dropped => "not a game".to_owned(),
                Outcome::Refused(p) => p.code().to_owned(),
            };
            (place, what)
        })
        .collect()
}

fn want(outcomes: &[(&str, &str)]) -> Vec<(String, String)> {
    let mut want: Vec<_> = outcomes
        .iter()
        .map(|(p, o)| (p.to_string(), o.to_string()))
        .collect();
    want.sort();
    want
}

/// ADR-048 A30, the loss it fixes: an archive's `.bin` without a signature is no game, and never
/// hides the same bytes as a cartridge, whichever is walked first.
#[test]
fn a_copy_that_is_no_game_hides_no_game() {
    for (zipped, loose) in [("A.zip", "B.a26"), ("B.zip", "A.a26")] {
        let mut d = FakeDrive::new();
        d.file(zipped, zip(&[Z::file("Combat.bin", *b"cartridge")]))
            .file(loose, *b"cartridge");
        let bin = format!("{zipped}/Combat.bin");
        assert_eq!(
            imported(&d),
            want(&[(&bin, "not a game"), (loose, "filed atari2600")])
        );
    }
    // Two of them are two files that are not games, and no problem.
    let mut d = FakeDrive::new();
    d.file("A.zip", zip(&[Z::file("Combat.bin", *b"cartridge")]))
        .file("B.zip", zip(&[Z::file("Combat.bin", *b"cartridge")]));
    assert_eq!(
        imported(&d),
        want(&[
            ("A.zip/Combat.bin", "not a game"),
            ("B.zip/Combat.bin", "not a game")
        ])
    );
}

/// A30 points 1 and 2: the sets come first, so a set is filed whole and the loose copy of its
/// track, walked before or after it, is the duplicate; so is the same set in a second folder.
#[test]
fn a_set_is_filed_and_the_copies_of_it_are_duplicates() {
    let cue = "FILE \"Game.bin\" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\n";
    let mut d = FakeDrive::new();
    d.file("Backup/Game.bin", saturn_disc("game"))
        .file("m/Game.cue", cue)
        .file("m/Game.bin", saturn_disc("game"))
        .file("n/Game.cue", cue)
        .file("n/Game.bin", saturn_disc("game"))
        .file("z/Game.bin", saturn_disc("game"));
    assert_eq!(
        imported(&d),
        want(&[
            ("m/Game.cue", "filed saturn"),
            ("Backup/Game.bin", "duplicate"),
            ("n/Game.cue", "duplicate"),
            ("z/Game.bin", "duplicate"),
        ])
    );
}

/// ADR-048 A28 point 3 inside one job: the discs of a playlist's set, alone in folders walked
/// before and after it, are duplicates of the whole set, which is the one entry filed.
#[test]
fn a_disc_beside_its_whole_set_is_a_duplicate_whichever_is_walked_first() {
    let cue = |n: u8| {
        format!("FILE \"Disc {n}.bin\" BINARY\n  TRACK 01 MODE1/2048\n    INDEX 01 00:00:00\n")
    };
    let mut d = FakeDrive::new();
    d.file("m/Game.m3u", "Disc 1.cue\nDisc 2.cue\n");
    for (folder, n) in [("a", 1), ("m", 1), ("m", 2), ("z", 2)] {
        d.file(&format!("{folder}/Disc {n}.cue"), cue(n)).file(
            &format!("{folder}/Disc {n}.bin"),
            saturn_disc(&format!("disc {n}")),
        );
    }
    assert_eq!(
        imported(&d),
        want(&[
            ("m/Game.m3u", "filed saturn"),
            ("a/Disc 1.cue", "duplicate"),
            ("z/Disc 2.cue", "duplicate"),
        ])
    );
}

/// The entry `ruya-gamedata` can make of a checked set filed as `like` says (its id, system, title and
/// time are not the helper's).
fn entry_of(checked: &Checked, like: &Entry) -> Entry {
    let systems = systems();
    let dumps: Vec<Dump> = checked
        .readings
        .iter()
        .map(|r| Dump {
            header: r.header,
            sha1: hex(&r.sha1),
        })
        .collect();
    let header = match checked.members.as_slice() {
        [file] => systems.header_len(&like.system, file.size) as u32,
        _ => 0,
    };
    let of_the_dump = dumps.iter().find(|d| d.header == header);
    let members = checked.members.iter().map(|m| Member {
        name: m.name.clone(),
        size: m.size,
        sha1: of_the_dump.map_or_else(|| hex(&m.sha1), |d| d.sha1.clone()),
    });
    let shape = Shape {
        primary: usize::from(checked.primary),
        discs: usize::from(checked.discs),
        header,
    };
    Entry::new(
        like.id.clone(),
        like.system.clone(),
        like.title.clone(),
        shape,
        members.collect(),
        like.added,
        &systems,
    )
    .and_then(|e| e.with_dumps(dumps, &systems))
    .expect("an entry of the index")
}

/// ADR-048 A42.11: every entry an import filed, checked where it lies in a location's folder, gives the
/// same entry again: the members in their order, the primary, the discs, the header and every reading;
/// also a set that the player filed under another system, and with what other systems and players leave
/// beside the files.
#[test]
fn a_check_of_a_filed_set_gives_the_entry_the_import_made() {
    let mut drive = drive();
    let headered = |magic: &[u8], header: usize, body: usize| {
        let mut file = magic.to_vec();
        file.resize(header, 0);
        file.extend(bytes("a dump", body));
        file
    };
    drive
        .file("Headered.nes", headered(b"NES\x1a", 16, 24 * 1024))
        .file("Headered.sfc", headered(b"", 512, 4096))
        .file("Headered.lnx", headered(b"LYNX", 64, 128 * 1024))
        .file("Many.m3u", "D1.cue\nD2.cue\nd3.gdi\n")
        .file(
            "D1.cue",
            cue(&[("D1 a.bin", "MODE1/2352"), ("D1 b.bin", "AUDIO")]),
        )
        .file("D1 a.bin", bytes("d1a", 2352))
        .file("D1 b.bin", bytes("d1b", 9000))
        .file("D2.cue", cue(&[("D2.bin", "MODE1/2352")]))
        .file("D2.bin", bytes("d2", 4704))
        .file("D3.gdi", "1\n1 0 4 2352 D3.bin 0\n")
        .file("D3.bin", bytes("d3", 2352));
    let (staged, stage) = helper_on(&drive, &Wanted::Every);
    let (_, filed, collection) = mover_into(&staged, stage, &Wanted::Every);
    let kinds: BTreeSet<&str> = filed.values().map(|e| e.system.as_str()).collect();
    assert!(kinds.contains("") && kinds.len() > 5, "{kinds:?}");
    assert!(filed.values().any(|e| e.discs() == 3));
    assert_eq!(filed.values().filter(|e| e.header() > 0).count(), 3);

    let mut home = FakeDrive::new();
    let mut sets = Vec::new();
    for (n, e) in filed.values().enumerate() {
        let from = match e.system.as_str() {
            "" => ruya_ids::NEEDS_SYSTEM_DIR,
            system => system,
        };
        // Every second one is filed elsewhere, which moves its folder.
        let folder = if n % 2 == 0 { from } else { "psx" };
        let at = format!("{folder}/{}", e.id);
        for m in &e.members {
            let file = collection.path().join(from).join(&e.id).join(&m.name);
            home.file(&format!("{at}/{}", m.name), std::fs::read(file).unwrap());
        }
        for beside in ["Game.srm", "._Game.nes", ".DS_Store", "Thumbs.db", "x.zip"] {
            home.file(&format!("{at}/{beside}"), *b"beside");
        }
        sets.push(CheckSet {
            folder: folder.to_owned(),
            id: e.id.clone(),
        });
    }
    let run = request(&home, &Request::Check(sets), MemoryStage::new());
    let checked: Vec<Entry> = run
        .messages
        .iter()
        .filter_map(|m| match m {
            Message::Checked(c) => Some(c),
            Message::CheckProblem(p) => panic!("{p:?}"),
            _ => None,
        })
        .zip(filed.values())
        .map(|(c, e)| entry_of(c, e))
        .collect();
    assert_eq!(checked, filed.into_values().collect::<Vec<_>>());
}
