//! RUY-1880: `added`, when an item first showed up, through the interface the service serves (its
//! rules, without a bus): one first-seen store for every source with a baseline each (a first
//! scan, a first read of the collection, a profile's first list gives 0), a later item gets the
//! time of the read that found it, and a restart keeps both.

use std::path::Path;
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};

use ruya_library::catalog::{Item, Kind, Scan, Source};
use ruya_library::dbus::{Dict, LibraryIface, Sources};
use ruya_library::flatpak::AppLister;
use ruya_library::profile_items::{self, Game, SteamRead};
use ruya_library::roms::RomInfo;

/// The `flatpak list` rows, changed by the test between scans; a failing list when `broken`, no
/// image installation when `no_image`.
#[derive(Clone, Default)]
struct Lister {
    rows: Arc<Mutex<String>>,
    broken: Arc<Mutex<bool>>,
    image: Arc<Mutex<String>>,
    no_image: Arc<Mutex<bool>>,
}

impl Lister {
    fn set(&self, rows: &str) {
        *self.rows.lock().unwrap() = rows.to_owned();
    }
}

impl AppLister for Lister {
    fn list(&self, installation: ruya_flatpak::Installation) -> Result<Option<String>, String> {
        if *self.broken.lock().unwrap() {
            return Err("no flatpak".into());
        }
        Ok(match installation {
            ruya_flatpak::Installation::System => Some(self.rows.lock().unwrap().clone()),
            ruya_flatpak::Installation::Image => {
                (!*self.no_image.lock().unwrap()).then(|| self.image.lock().unwrap().clone())
            }
        })
    }
    fn desktop_entry(&self, _: ruya_flatpak::Installation, _: &str) -> Option<String> {
        None
    }
    fn metainfo(&self, _: ruya_flatpak::Installation, _: &str) -> Option<String> {
        None
    }
}

struct Run {
    lister: Lister,
    now: Arc<AtomicI64>,
}

impl Run {
    fn new(rows: &str) -> Run {
        let lister = Lister::default();
        lister.set(rows);
        Run {
            lister,
            now: Arc::new(AtomicI64::new(1000)),
        }
    }

    /// A service starting on `state`: its first scan, at the clock's time.
    fn start(&self, state: &Path) -> LibraryIface {
        let now = self.now.clone();
        let lib = LibraryIface::with_clock(
            Sources {
                lister: Box::new(self.lister.clone()),
                play_root: "/nonexistent".into(),
                play_runners: "/nonexistent".into(),
                choices_dir: state.to_path_buf(),
                systems: None,
            },
            move || now.load(Ordering::SeqCst),
        );
        lib.activate("p1").unwrap();
        lib
    }

    fn at(&self, secs: i64) {
        self.now.store(secs, Ordering::SeqCst);
    }
}

fn rom(n: u8) -> Item {
    Item {
        id: ruya_ids::rom_item(&ruya_ids::entry_id_from([n; ruya_ids::ENTRY_ID_BYTES])),
        kind: Kind::Game,
        title: format!("Set {n}"),
        source: Source::Rom,
        launch: String::new(),
        art: Vec::new(),
        last_played: 0,
        added: 0,
        play: None,
        declared: Vec::new(),
        rom: Some(RomInfo {
            system: "psx".into(),
            system_name: "PlayStation".into(),
            region: None,
            members: 1,
            discs: 1,
            available: true,
            sha1: None,
            size: 0,
            ports: Vec::new(),
        }),
        systems: Vec::new(),
        image: false,
    }
}

/// A profile's read, as PutProfileItems takes the reader's document.
fn steam(appids: &[&str]) -> Scan {
    steam_read(appids, &[], true)
}

fn steam_read(appids: &[&str], not_ready: &[&str], complete: bool) -> Scan {
    let games: Vec<Game> = appids
        .iter()
        .map(|id| Game {
            appid: (*id).into(),
            name: format!("Game {id}"),
            last_played: 0,
        })
        .collect();
    profile_items::decode(&profile_items::encode(&SteamRead {
        games,
        not_ready: not_ready.iter().map(|id| (*id).to_owned()).collect(),
        complete,
    }))
    .unwrap()
}

/// What ListItems serves as `added`, by item id.
fn added(lib: &LibraryIface) -> Vec<(String, i64)> {
    let mut seen: Vec<(String, i64)> = lib
        .list()
        .iter()
        .map(|rec: &Dict| {
            let id = String::try_from(rec["id"].try_clone().unwrap()).unwrap();
            let added = i64::try_from(rec["added"].try_clone().unwrap()).unwrap();
            (id, added)
        })
        .collect();
    seen.sort();
    seen
}

fn of(lib: &LibraryIface, id: &str) -> i64 {
    added(lib)
        .into_iter()
        .find(|(i, _)| i == id)
        .unwrap_or_else(|| panic!("{id} is not served"))
        .1
}

const A: &str = "flatpak:org.example.A";
const B: &str = "flatpak:org.example.B";
const ROWS_A: &str = "org.example.A\tA\tflathub\n";
const ROWS_AB: &str = "org.example.A\tA\tflathub\norg.example.B\tB\tflathub\n";

#[test]
fn a_flatpak_of_the_first_scan_is_unknown_and_a_later_one_gets_its_time() {
    let state = tempfile::tempdir().unwrap();
    let run = Run::new(ROWS_A);
    let lib = run.start(state.path());
    assert_eq!(of(&lib, A), 0, "the first scan is the baseline");
    run.lister.set(ROWS_AB);
    run.at(2000);
    assert!(lib.refresh());
    assert_eq!(of(&lib, B), 2000);
    assert_eq!(of(&lib, A), 0);
}

#[test]
fn a_restart_keeps_the_baseline_and_the_times() {
    let state = tempfile::tempdir().unwrap();
    let run = Run::new(ROWS_A);
    let lib = run.start(state.path());
    run.lister.set(ROWS_AB);
    run.at(2000);
    lib.refresh();
    drop(lib);
    // The service starts again, later, and finds both: neither is new.
    run.at(9000);
    let lib = run.start(state.path());
    assert_eq!(of(&lib, A), 0);
    assert_eq!(of(&lib, B), 2000);
}

#[test]
fn a_removed_flatpak_that_comes_back_is_new_again() {
    let state = tempfile::tempdir().unwrap();
    let run = Run::new(ROWS_AB);
    let lib = run.start(state.path());
    run.lister.set(ROWS_A);
    lib.refresh();
    run.lister.set(ROWS_AB);
    run.at(3000);
    lib.refresh();
    assert_eq!(of(&lib, B), 3000, "a reinstall, not the old unknown");
}

#[test]
fn a_failed_scan_sets_no_baseline_and_forgets_nothing() {
    let state = tempfile::tempdir().unwrap();
    let run = Run::new(ROWS_A);
    *run.lister.broken.lock().unwrap() = true;
    let lib = run.start(state.path());
    // Flatpak was not readable at the first start: that is no baseline.
    *run.lister.broken.lock().unwrap() = false;
    run.at(2000);
    lib.refresh();
    assert_eq!(of(&lib, A), 0, "the first good scan is the baseline");
    run.lister.set(ROWS_AB);
    run.at(3000);
    lib.refresh();
    *run.lister.broken.lock().unwrap() = true;
    run.at(4000);
    lib.refresh();
    *run.lister.broken.lock().unwrap() = false;
    run.at(5000);
    lib.refresh();
    assert_eq!(of(&lib, B), 3000, "the failed scan dropped nothing");
}

#[test]
fn a_rom_of_the_first_read_is_unknown_and_a_later_one_gets_its_time() {
    let state = tempfile::tempdir().unwrap();
    let run = Run::new(ROWS_A);
    let lib = run.start(state.path());
    // The collection was not readable at start (no read, no baseline); its first read is the baseline.
    run.at(2000);
    lib.set_roms(vec![rom(1)]);
    assert_eq!(of(&lib, &rom(1).id), 0);
    run.at(3000);
    lib.set_roms(vec![rom(1), rom(2)]);
    assert_eq!(of(&lib, &rom(2).id), 3000);
    assert_eq!(of(&lib, &rom(1).id), 0);
    // A restart keeps them; an import read after it is new.
    drop(lib);
    run.at(4000);
    let lib = run.start(state.path());
    lib.set_roms(vec![rom(1), rom(2), rom(3)]);
    assert_eq!(of(&lib, &rom(2).id), 3000);
    assert_eq!(of(&lib, &rom(3).id), 4000);
    // The Flatpak scan and the ROM read keep their own records.
    lib.refresh();
    assert_eq!(of(&lib, &rom(2).id), 3000);
}

#[test]
fn steam_has_a_baseline_per_profile() {
    let state = tempfile::tempdir().unwrap();
    let run = Run::new(ROWS_A);
    let lib = run.start(state.path());
    lib.put_steam("p1", steam(&["10"]));
    assert_eq!(of(&lib, "steam:10"), 0, "p1's first list");
    run.at(2000);
    lib.put_steam("p1", steam(&["10", "11"]));
    assert_eq!(of(&lib, "steam:11"), 2000);
    // Another profile's first list is its own baseline, whatever p1 knows.
    run.at(3000);
    lib.put_steam("p2", steam(&["11", "12"]));
    lib.activate("p2").unwrap();
    assert_eq!(of(&lib, "steam:11"), 0);
    run.at(4000);
    lib.put_steam("p2", steam(&["11", "12", "13"]));
    assert_eq!(of(&lib, "steam:13"), 4000);
    // A restart keeps p1's.
    drop(lib);
    run.at(5000);
    let lib = run.start(state.path());
    lib.put_steam("p1", steam(&["10", "11"]));
    assert_eq!(of(&lib, "steam:11"), 2000);
    assert_eq!(of(&lib, "steam:10"), 0);
}

#[test]
fn a_game_takes_the_latest_added_of_its_installations() {
    let state = tempfile::tempdir().unwrap();
    let run = Run::new(ROWS_A);
    let lib = run.start(state.path());
    lib.put_steam("p1", steam(&[]));
    run.at(2000);
    lib.put_steam("p1", steam(&["10"]));
    // The player links the unknown Flatpak and the new Steam game: the game is as new as its newest.
    lib.link("p1", A, "steam:10").unwrap();
    assert_eq!(of(&lib, A), 2000, "the game's id is its anchor's");
}

/// An incomplete list (a library drive not mounted) is served, sets no baseline and forgets
/// nothing; a game being updated keeps its time.
#[test]
fn an_incomplete_or_updating_steam_read_keeps_what_is_known() {
    let state = tempfile::tempdir().unwrap();
    let run = Run::new(ROWS_A);
    let lib = run.start(state.path());
    // The first list is incomplete: no baseline, so the next whole one is it.
    lib.put_steam("p1", steam_read(&["10"], &[], false));
    run.at(2000);
    lib.put_steam("p1", steam(&["10", "20"]));
    assert_eq!(of(&lib, "steam:20"), 0, "the first whole list");
    run.at(3000);
    lib.put_steam("p1", steam(&["10", "20", "30"]));
    // The drive with 30 is gone, then back.
    run.at(4000);
    lib.put_steam("p1", steam_read(&["10", "20"], &[], false));
    lib.put_steam("p1", steam(&["10", "20", "30"]));
    assert_eq!(of(&lib, "steam:30"), 3000);
    // An update: 4 to 1026 (there, not ready) and back to 4.
    run.at(5000);
    lib.put_steam("p1", steam_read(&["10", "20"], &["30"], true));
    lib.put_steam("p1", steam(&["10", "20", "30"]));
    assert_eq!(of(&lib, "steam:30"), 3000);
}

/// RUY-1855's case: the image installation is gone and comes back; its apps are not new.
#[test]
fn a_missing_image_installation_forgets_nothing() {
    const NOTES: &str = "flatpak:org.ruyaos.Notes";
    let state = tempfile::tempdir().unwrap();
    let run = Run::new(ROWS_A);
    *run.lister.image.lock().unwrap() = "org.ruyaos.Notes\tNotes\truyaos\n".into();
    *run.lister.no_image.lock().unwrap() = true;
    let lib = run.start(state.path());
    // Missing at the first start: no baseline yet.
    *run.lister.no_image.lock().unwrap() = false;
    run.at(2000);
    lib.refresh();
    assert_eq!(of(&lib, NOTES), 0, "the first whole scan");
    *run.lister.no_image.lock().unwrap() = true;
    run.at(3000);
    lib.refresh();
    *run.lister.no_image.lock().unwrap() = false;
    run.at(4000);
    lib.refresh();
    assert_eq!(of(&lib, NOTES), 0, "not new");
}
