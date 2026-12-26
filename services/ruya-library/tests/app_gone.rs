//! ADR-064 point 6 (RUY-2147): what a profile chose about a Flatpak app goes with the app, and only
//! then. The Play with choices are in `play_with.rs`.

use ruya_contract_test::installation::{commit, unlink, Console};
use ruya_library::choices::{Choices, ProfileState};
use ruya_library::controller::Pads;
use ruya_library::dbus::{Forgot, LibraryIface, Sources};
use ruya_library::installed::Announcer;

mod common;
use common::{listed, steam_read, Lister};

const RACER: &str = "org.example.Racer";
const NOTES: &str = "org.example.Notes";
const RACER_ITEM: &str = "flatpak:org.example.Racer";
const NOTES_ITEM: &str = "flatpak:org.example.Notes";
const ROWS: &str = "org.example.Racer\tRacer\tflathub\norg.example.Notes\tNotes\tflathub\n";

/// A console with the two apps, where p1 and p2 chose something about every one of them and about
/// p1's Steam games.
struct Library {
    console: Console,
    state: tempfile::TempDir,
    lister: Lister,
    lib: LibraryIface,
}

fn start(console: &Console, state: &tempfile::TempDir, lister: &Lister) -> LibraryIface {
    LibraryIface::new(Sources {
        lister: Box::new(lister.clone()),
        play_root: console.system(),
        play_runners: "/nonexistent".into(),
        choices_dir: state.path().to_path_buf(),
        systems: None,
    })
    .with_image_root(&console.image())
}

impl Library {
    /// `None` where this host lets nobody make a link.
    fn new() -> Option<Library> {
        let console = Console::new()?;
        for app in [RACER, NOTES] {
            console.deploy(app, "flathub", &commit('a'));
        }
        let lister = Lister::default();
        lister.set(ROWS);
        let state = tempfile::tempdir().unwrap();
        let lib = start(&console, &state, &lister);
        let library = Library {
            console,
            state,
            lister,
            lib,
        };
        let lib = &library.lib;
        lib.put_steam("p1", steam_read(&["70", "220"], &[], true));
        for profile in ["p1", "p2"] {
            for app in [RACER, NOTES] {
                library.choices().set(profile, app, "bundled").unwrap();
                library
                    .choices()
                    .set_controller(profile, app, Some(Pads::Xbox))
                    .unwrap();
            }
        }
        // p1: the Racer is Steam's 70 too, and Play uses the Racer.
        lib.link("p1", RACER_ITEM, "steam:70").unwrap();
        lib.prefer("p1", RACER_ITEM, RACER_ITEM).unwrap();
        for item in [RACER_ITEM, NOTES_ITEM, "steam:220"] {
            lib.change_home("p1", |home, seen| home.pin(item, seen))
                .unwrap();
        }
        // p2: nothing linked.
        lib.change_home("p2", |home, seen| home.pin(NOTES_ITEM, seen))
            .unwrap();
        lib.change_home("p2", |home, seen| {
            home.set_item_hidden(RACER_ITEM, true, seen)
        })
        .unwrap();
        Some(library)
    }

    fn choices(&self) -> Choices {
        Choices::new(self.state.path())
    }

    fn state(&self, profile: &str) -> ProfileState {
        self.choices().state(profile).unwrap()
    }

    /// The service again: nobody signed in yet, so no Steam list is known.
    fn restart(&mut self) {
        self.lib = start(&self.console, &self.state, &self.lister);
    }

    fn kept_pins(&self, profile: &str) -> Vec<String> {
        self.state(profile).home.items().cloned().collect()
    }
}

/// The app went while the service was down, and the Steam list of p1 is not there yet.
#[test]
fn a_removed_app_takes_its_runner_controller_link_preference_pin_and_hidden_mark() {
    let Some(mut library) = Library::new() else {
        return;
    };
    // p3 chose nothing but a controller.
    let pads = Some(Pads::Match);
    library.choices().set_controller("p3", RACER, pads).unwrap();
    library.restart();
    let before = ["p1", "p2"].map(|p| library.state(p));
    assert_eq!(
        library.lib.follow_apps(&mut Announcer::default(), false),
        Some(Forgot::default()),
        "both are installed"
    );
    assert_eq!(["p1", "p2"].map(|p| library.state(p)), before);

    library.console.remove(RACER);
    library.restart();
    let forgot = library.lib.follow_apps(&mut Announcer::default(), false);
    assert!(forgot.is_some());
    let p1 = library.state("p1");
    assert_eq!(p1.runners.keys().collect::<Vec<_>>(), [NOTES]);
    assert_eq!(p1.controllers.keys().collect::<Vec<_>>(), [NOTES]);
    assert!(p1.games.is_empty(), "{:?}", p1.games);
    // The pin was the game's: the linked Steam game has it, in its place.
    assert_eq!(
        library.kept_pins("p1"),
        ["steam:70", NOTES_ITEM, "steam:220"]
    );
    let p2 = library.state("p2");
    assert_eq!(p2.runners.keys().collect::<Vec<_>>(), [NOTES]);
    assert_eq!(p2.controllers.keys().collect::<Vec<_>>(), [NOTES]);
    assert_eq!(library.kept_pins("p2"), [NOTES_ITEM], "no hidden mark");
    assert!(library.state("p3").is_empty());

    // Back again it is a new app.
    library.console.deploy(RACER, "flathub", &commit('a'));
    library.restart();
    let home = library.lib.home("p2").unwrap();
    assert!(home.hidden.is_empty());
}

/// Steam says that its games are gone, or says nothing: the watch of the Flatpaks forgets none.
#[test]
fn a_steam_game_whose_drive_is_out_loses_nothing() {
    let Some(library) = Library::new() else {
        return;
    };
    let before = library.state("p1");
    library.lib.put_steam("p1", steam_read(&[], &[], true));
    let mut announcer = Announcer::default();
    assert!(library.lib.follow_apps(&mut announcer, true).is_some());
    assert_eq!(library.state("p1"), before);
    library.console.remove(NOTES);
    assert!(library.lib.follow_apps(&mut announcer, true).is_some());
    let after = library.state("p1");
    assert_eq!(after.games, before.games, "the link and its preference");
    assert_eq!(library.kept_pins("p1"), [RACER_ITEM, "steam:220"]);
}

#[test]
fn no_whole_list_and_a_half_changed_app_take_nothing() {
    let Some(library) = Library::new() else {
        return;
    };
    let before = ["p1", "p2"].map(|p| library.state(p));
    let kept = |at: &str| assert_eq!(["p1", "p2"].map(|p| library.state(p)), before, "{at}");
    let mut announcer = Announcer::default();
    unlink(&library.console.app(RACER).join("current"));
    assert!(library.lib.follow_apps(&mut announcer, true).is_some());
    kept("its build cannot be told");
    std::fs::rename(
        library.console.image(),
        library.console.system().join("away"),
    )
    .unwrap();
    library.console.remove(RACER);
    assert_eq!(library.lib.follow_apps(&mut announcer, true), None);
    kept("an installation cannot be read");
}

/// A pin of an app that was installed after the list was asked for.
#[test]
fn what_is_chosen_while_the_list_is_read_stays() {
    let Some(library) = Library::new() else {
        return;
    };
    let lib = &library.lib;
    let unpin = |item: &str| {
        lib.change_home("p1", |home, seen| home.unpin(item, seen))
            .unwrap()
    };
    unpin(NOTES_ITEM);
    library.choices().set("p1", NOTES, "package").unwrap();
    library.choices().set_controller("p1", NOTES, None).unwrap();
    // Neither app was installed when the list was read.
    let read = || {
        lib.change_home("p1", |home, seen| home.pin(NOTES_ITEM, seen))
            .unwrap();
        Some(Vec::new())
    };
    lib.follow_list(&mut Announcer::default(), true, read);
    assert_eq!(
        library.kept_pins("p1"),
        ["steam:70", "steam:220", NOTES_ITEM]
    );
}

/// Who shows the list and the Homes hears what a removal changed: here the look comes before the
/// scan, so both still have the app.
#[test]
fn the_changed_list_and_homes_are_told() {
    let Some(library) = Library::new() else {
        return;
    };
    let lib = &library.lib;
    let mut announcer = Announcer::default();
    let nothing = Some(Forgot::default());
    assert_eq!(lib.follow_apps(&mut announcer, true), nothing);
    assert_eq!(
        lib.follow_apps(&mut announcer, false),
        None,
        "nothing to look at"
    );
    library.console.remove(NOTES);
    let homes = |items, profiles: &[&str]| {
        let homes = profiles.iter().map(|p| p.to_string()).collect();
        Some(Forgot { items, homes })
    };
    assert_eq!(
        lib.follow_apps(&mut announcer, true),
        homes(false, &["p1", "p2"])
    );
    library.console.remove(RACER);
    assert_eq!(listed(lib, "p1").len(), 3);
    assert_eq!(
        lib.follow_apps(&mut announcer, true),
        homes(true, &["p1", "p2"])
    );
    assert_eq!(listed(lib, "p1").len(), 4, "the link is gone");
}
