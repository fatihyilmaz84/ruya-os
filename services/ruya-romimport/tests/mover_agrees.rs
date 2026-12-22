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
use ruya_gamedata::index::{Index, MAX_INDEX};
use ruya_gamedata::mover::{self, Job, Outcome, Problem, StagedEntry};
use ruya_romimport::stage::{MemoryStage, Stage};
use ruya_romimport::wire::Wanted;
use ruya_systems::fixture::{chd_container, xiso};

const HELPER: u32 = 977;
/// The one entry only its bytes tell is no game: staged for the `""` row, then dropped (A20.6).
const NOT_A_GAME: &str = "boot.zip/isolinux.bin";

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

    fn remove(&mut self, id: u32) -> io::Result<()> {
        self.0.remove(id)
    }
}

fn drive() -> FakeDrive {
    let cue = |bin: &str| format!("FILE \"{bin}\" BINARY\n  TRACK 01 MODE1/2048\n");
    let mut megadrive = vec![0u8; 0x200];
    megadrive[0x100..0x110].copy_from_slice(b"SEGA MEGA DRIVE ");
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
    let run = request(
        &drive(),
        &ruya_romimport::wire::Request::Import(wanted.clone()),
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

/// The mover's import of `entries` for `wanted` into an empty collection: each entry's outcome.
fn mover(
    entries: &BTreeMap<String, StagedEntry>,
    stage: MemoryStage,
    wanted: &Wanted,
) -> BTreeMap<String, Outcome> {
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
    let list: Vec<StagedEntry> = entries.values().cloned().collect();
    let moved = mover::import(&shared, &mut job, &list).expect("the import");
    entries.keys().cloned().zip(moved.outcomes).collect()
}

/// The rows the sheet shows for this drive: the groups of the helper's scan.
fn rows() -> BTreeSet<String> {
    scan(&drive())
        .scanned()
        .iter()
        .map(|e| e.group.clone())
        .collect()
}

#[test]
fn the_helper_and_the_mover_choose_the_same_entries_for_every_choice_of_rows() {
    let rows = rows();
    assert_eq!(
        rows.iter().map(String::as_str).collect::<Vec<_>>(),
        ["", "dreamcast", "nes", "snes", "xbox"],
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
        for (place, outcome) in mover(&chosen, stage, &wanted) {
            match outcome {
                Outcome::Filed(_) => {}
                Outcome::Dropped => assert_eq!(place, NOT_A_GAME, "{chosen_rows:?}"),
                Outcome::Refused(p) => panic!("{chosen_rows:?}: {place} refused: {}", p.code()),
            }
        }
        // And of everything on the drive the mover takes no more than that.
        let (all, stage) = helper(&Wanted::Every);
        for (place, outcome) in mover(&all, stage, &wanted) {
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
