//! RUY-1879: a profile's Home (row order and hidden flag, pins, hidden items) through the interface
//! the service serves (its rules, without a bus): what is kept over a restart, what a link does to
//! it, and that an item leaves only when it is known to be gone.

use std::path::Path;

use ruya_library::choices::Status;
use ruya_library::dbus::{LibraryIface, Sources};
use ruya_library::home::Home;

mod common;
use common::{choice_files, rom, steam_read, Lister};

const FLAT: &str = "flatpak:org.example.Racer";
const OTHER: &str = "flatpak:org.example.Other";
const ROWS: &str = "org.example.Racer\tRacer\tflathub\norg.example.Other\tOther\tflathub\n";

/// A service starting on `state` with p1 signed in: only the Flatpak list was read.
fn start(lister: &Lister, state: &Path) -> LibraryIface {
    let lib = LibraryIface::new(Sources {
        lister: Box::new(lister.clone()),
        play_root: "/nonexistent".into(),
        play_runners: "/nonexistent".into(),
        choices_dir: state.to_path_buf(),
        systems: None,
    });
    lib.activate("p1").unwrap();
    lib
}

/// `start`, and p1's Steam games steam:10 and steam:20 read.
fn library(lister: &Lister, state: &Path) -> LibraryIface {
    let lib = start(lister, state);
    lib.put_steam("p1", steam_read(&["10", "20"], &[], true));
    lib
}

fn lister() -> Lister {
    let lister = Lister::default();
    lister.set(ROWS);
    lister
}

fn pin(lib: &LibraryIface, item: &str) -> Result<bool, Status> {
    lib.change_home("p1", |home, seen| home.pin(item, seen))
}

fn hide(lib: &LibraryIface, item: &str) -> Result<bool, Status> {
    lib.change_home("p1", |home, seen| home.set_item_hidden(item, true, seen))
}

/// A change of the layout that touches no item: the lists are settled all the same.
fn touch(lib: &LibraryIface) {
    let hidden = lib.home("p1").unwrap().rows[0].hidden;
    lib.change_home("p1", |home, _| home.set_row_hidden("continue", !hidden))
        .unwrap();
}

fn rows(home: &Home) -> Vec<(&str, bool)> {
    home.rows
        .iter()
        .map(|r| (r.id.as_str(), r.hidden))
        .collect()
}

fn pinned(lib: &LibraryIface) -> Vec<String> {
    lib.home("p1").unwrap().pinned
}

#[test]
fn each_profile_has_its_own_home_and_a_restart_keeps_it() {
    let (lister, state) = (lister(), tempfile::tempdir().unwrap());
    let lib = library(&lister, state.path());
    let fresh = lib.home("p1").unwrap();
    assert_eq!(
        rows(&fresh),
        [("continue", false), ("pinned", false), ("added", false)]
    );
    assert!(fresh.pinned.is_empty() && fresh.hidden.is_empty());
    assert_eq!(choice_files(state.path()), 0, "the default is no record");

    assert_eq!(pin(&lib, FLAT), Ok(true));
    assert_eq!(pin(&lib, "steam:10"), Ok(true));
    assert_eq!(pin(&lib, FLAT), Ok(false), "pinned already: no signal");
    assert_eq!(hide(&lib, OTHER), Ok(true));
    let moved = lib.change_home("p1", |home, _| home.move_row("added", 0));
    assert_eq!(moved, Ok(true));
    let mine = lib.home("p1").unwrap();
    assert_eq!(mine.pinned, [FLAT, "steam:10"]);
    assert_eq!(mine.hidden, [OTHER]);
    assert_eq!(rows(&mine)[0], ("added", false));
    assert_eq!(lib.home("p2").unwrap(), fresh, "p2 has the default");
    lib.change_home("p2", |home, seen| home.pin(OTHER, seen))
        .unwrap();
    assert_eq!(lib.home("p1").unwrap(), mine, "p2's pin is not p1's");

    let again = library(&lister, state.path());
    assert_eq!(again.home("p1").unwrap(), mine);
    assert_eq!(again.home("p2").unwrap().pinned, [OTHER]);

    // Everything undone: the file goes with it.
    again
        .change_home("p1", |home, seen| {
            home.unpin(FLAT, seen)?;
            home.unpin("steam:10", seen)?;
            home.set_item_hidden(OTHER, false, seen)?;
            home.move_row("added", 2)
        })
        .unwrap();
    assert_eq!(again.home("p1").unwrap(), fresh);
    assert_eq!(choice_files(state.path()), 1, "p2's file only");
}

#[test]
fn a_refused_call_stores_nothing() {
    let (lister, state) = (lister(), tempfile::tempdir().unwrap());
    let lib = library(&lister, state.path());
    for (item, status) in [
        ("steam:99", Status::Unknown),
        ("flatpak:org.example.Gone", Status::Unknown),
        ("steam:x", Status::Invalid),
        ("", Status::Invalid),
    ] {
        assert_eq!(pin(&lib, item), Err(status), "{item}");
        assert_eq!(hide(&lib, item), Err(status), "{item}");
        let calls = [
            lib.change_home("p1", |home, seen| home.unpin(item, seen)),
            lib.change_home("p1", |home, seen| home.move_pin(item, 0, seen)),
            lib.change_home("p1", |home, seen| home.set_item_hidden(item, false, seen)),
        ];
        assert_eq!(calls, [Err(status); 3], "{item}");
    }
    assert_eq!(
        lib.change_home("p1", |home, seen| home.set_item_hidden(FLAT, false, seen)),
        Ok(false),
        "a listed item that is not hidden"
    );
    assert_eq!(lib.home("../x"), Err(Status::Invalid));
    assert_eq!(
        lib.change_home("../x", |home, seen| home.pin(FLAT, seen)),
        Err(Status::Invalid)
    );
    assert_eq!(choice_files(state.path()), 0);
}

/// The game is named by any of its installations and served by its id, so a link keeps a pin and a
/// hidden flag of either, and shows a game that was pinned twice once.
#[test]
fn linking_two_installations_keeps_the_pin_and_the_hidden_flag() {
    let (lister, state) = (lister(), tempfile::tempdir().unwrap());
    let lib = library(&lister, state.path());
    pin(&lib, "steam:10").unwrap();
    pin(&lib, OTHER).unwrap();
    pin(&lib, FLAT).unwrap();
    hide(&lib, "steam:10").unwrap();
    lib.link("p1", FLAT, "steam:10").unwrap();
    let home = lib.home("p1").unwrap();
    assert_eq!(home.pinned, [FLAT, OTHER], "one card, in the first place");
    assert_eq!(home.hidden, [FLAT]);
    let served = lib.change_home("p1", |home, seen| home.unpin(FLAT, seen));
    assert_eq!(served, Ok(true));
    assert_eq!(pinned(&lib), [OTHER], "both pins of the game went");
}

#[test]
fn a_gone_item_is_ignored_on_read_and_dropped_by_the_next_change() {
    let (lister, state) = (lister(), tempfile::tempdir().unwrap());
    let lib = library(&lister, state.path());
    pin(&lib, FLAT).unwrap();
    pin(&lib, OTHER).unwrap();
    hide(&lib, FLAT).unwrap();
    lister.set("org.example.Other\tOther\tflathub\n");
    lib.refresh();
    let file = || std::fs::read_to_string(state.path().join("p1.json")).unwrap();
    let home = lib.home("p1").unwrap();
    assert_eq!((home.pinned, home.hidden.len()), (vec![OTHER.into()], 0));
    assert!(file().contains(FLAT), "a read changes nothing");
    touch(&lib);
    assert!(!file().contains(FLAT));
    lister.set(ROWS);
    lib.refresh();
    assert_eq!(pinned(&lib), [OTHER], "installed again: not pinned");
}

/// The pinned installation of a linked game goes: the pin and the hidden flag go on under the one
/// that is left, in their place; they go when nothing of the game is left.
#[test]
fn the_pin_of_a_linked_game_moves_to_the_installation_that_is_left() {
    let (lister, state) = (lister(), tempfile::tempdir().unwrap());
    let lib = library(&lister, state.path());
    for id in ["steam:20", "steam:10", OTHER] {
        pin(&lib, id).unwrap();
    }
    hide(&lib, "steam:10").unwrap();
    lib.link("p1", "steam:10", FLAT).unwrap();
    lib.put_steam("p1", steam_read(&["20"], &[], true));
    assert_eq!(
        pinned(&lib),
        ["steam:20", FLAT, OTHER],
        "read before a write"
    );
    // The unlink would lose the only trace of the game the pin was for: the pin has moved before.
    lib.unlink("p1", FLAT).unwrap();
    let home = lib.home("p1").unwrap();
    assert_eq!(home.pinned, ["steam:20", FLAT, OTHER]);
    assert_eq!(home.hidden, [FLAT]);
    lister.set("org.example.Other\tOther\tflathub\n");
    lib.refresh();
    touch(&lib);
    lister.set(ROWS);
    lib.refresh();
    let home = lib.home("p1").unwrap();
    assert_eq!(home.pinned, ["steam:20", OTHER]);
    assert!(home.hidden.is_empty());
}

/// A pin that moves onto the installation another pin of its game names is stored once, in the first
/// one's place; pins of one game that name different installations all stay.
#[test]
fn a_pin_that_moves_onto_another_of_its_game_is_stored_once() {
    let (lister, state) = (lister(), tempfile::tempdir().unwrap());
    let lib = library(&lister, state.path());
    for id in ["steam:10", OTHER, FLAT, "steam:20"] {
        pin(&lib, id).unwrap();
    }
    lib.link("p1", FLAT, "steam:10").unwrap();
    lib.link("p1", FLAT, "steam:20").unwrap();
    let stored = || {
        let file = std::fs::read(state.path().join("p1.json")).unwrap();
        let file: serde_json::Value = serde_json::from_slice(&file).unwrap();
        file["home"]["pinned"].clone()
    };
    touch(&lib);
    assert_eq!(
        stored(),
        serde_json::json!(["steam:10", OTHER, FLAT, "steam:20"])
    );
    lib.put_steam("p1", steam_read(&["20"], &[], true));
    touch(&lib);
    assert_eq!(stored(), serde_json::json!([FLAT, OTHER, "steam:20"]));
}

/// Nothing is dropped while it is not known to be gone.
#[test]
fn what_is_only_missing_keeps_its_pin() {
    let (lister, state) = (lister(), tempfile::tempdir().unwrap());
    *lister.image.lock().unwrap() = "org.example.Image\tImage\tflathub\n".into();
    let image = "flatpak:org.example.Image";
    let set = rom(1);
    let lib = library(&lister, state.path());
    lib.set_roms(vec![set.clone()]);
    for id in [image, "steam:10", set.id.as_str()] {
        pin(&lib, id).unwrap();
    }
    let all = [image.to_owned(), "steam:10".into(), set.id.clone()];

    // A game being updated.
    lib.put_steam("p1", steam_read(&["20"], &["10"], true));
    touch(&lib);
    assert_eq!(pinned(&lib), [image, set.id.as_str()]);
    lib.put_steam("p1", steam_read(&["10", "20"], &[], true));
    assert_eq!(pinned(&lib), all);
    // An unplugged Steam library.
    lib.put_steam("p1", steam_read(&[], &[], false));
    touch(&lib);
    lib.put_steam("p1", steam_read(&["10", "20"], &[], true));
    assert_eq!(pinned(&lib), all);
    // The image's installation is not there.
    *lister.no_image.lock().unwrap() = true;
    lib.refresh();
    touch(&lib);
    assert_eq!(pinned(&lib), ["steam:10", set.id.as_str()]);
    *lister.no_image.lock().unwrap() = false;
    lib.refresh();
    assert_eq!(pinned(&lib), all);

    // A new start: no Steam list and no collection was read yet when the first call comes.
    let again = start(&lister, state.path());
    touch(&again);
    assert_eq!(pinned(&again), [image]);
    again.put_steam("p1", steam_read(&["10", "20"], &[], true));
    again.set_roms(vec![set]);
    assert_eq!(pinned(&again), all);
}
