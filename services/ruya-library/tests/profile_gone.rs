//! ADR-062 (RUY-971): what the library keeps of a profile goes with the profile, and only then. The
//! service follows a Profiles1 on a connected pair, as it does on the bus.

use std::path::Path;

use ruya_contract_test::profiles1::Profiles1;
use ruya_library::added::ADDED_FILE;
use ruya_library::choices::CONSOLE_FILE;
use ruya_library::dbus::{follow_profiles, Dict, LibraryIface, Sources, OBJECT_PATH};
use serde_json::Value as Json;
use zbus::object_server::InterfaceRef;
use zbus::Connection;
use zbus::Variant;

mod common;
use common::{listed, steam_read, Lister};

/// The library of a console where p1, p2 and `all-profiles` (a valid id) have a Home, a view, Steam games
/// a copy moved aside and a write that never ended, and the console its Play with layer with a copy.
struct Library {
    iface: InterfaceRef<LibraryIface>,
    connection: Connection,
    state: tempfile::TempDir,
    lister: Lister,
}

const PROFILES: [&str; 3] = ["p1", "p2", "all-profiles"];
const CONSOLE: &str = r#"{"format":2,"play_with":{}}"#;

fn serve(connection: Connection, state: tempfile::TempDir) -> Library {
    let lister = Lister::default();
    let lib = LibraryIface::new(Sources {
        lister: Box::new(lister.clone()),
        play_root: "/nonexistent".into(),
        play_runners: "/nonexistent".into(),
        choices_dir: state.path().to_path_buf(),
        systems: None,
    });
    let server = connection.object_server();
    assert!(zbus::block_on(server.at(OBJECT_PATH, lib))
        .unwrap()
        .is_none());
    let iface = zbus::block_on(server.interface(OBJECT_PATH)).unwrap();
    Library {
        iface,
        connection,
        state,
        lister,
    }
}

impl Library {
    fn new(connection: Connection) -> Library {
        let library = serve(connection, tempfile::tempdir().unwrap());
        for profile in PROFILES {
            library.with(|lib| {
                lib.put_steam(profile, steam_read(&["70"], &[], true));
                lib.put_steam(profile, steam_read(&["70", "220"], &[], true));
                assert!(lib
                    .change_home(profile, |home, _| home.set_row_hidden("continue", true))
                    .unwrap());
                let view =
                    Dict::from([("query".to_owned(), Variant::from("x").try_into().unwrap())]);
                assert_eq!(lib.set_page_view(profile, "games", &view), Ok(true));
            });
            library.write(&format!("{profile}.json.corrupt-1700000000"), "{");
            library.write(&format!("{profile}.json.tmp"), "{");
        }
        library.write(CONSOLE_FILE, CONSOLE);
        library.write(&format!("{CONSOLE_FILE}.corrupt-1700000000"), "{");
        library.write(&format!("{ADDED_FILE}.corrupt-1700000000"), "{");
        library.write(&format!("{CONSOLE_FILE}.tmp"), "{");
        library
    }

    fn with<T>(&self, ask: impl FnOnce(&LibraryIface) -> T) -> T {
        ask(&zbus::block_on(self.iface.get()))
    }

    fn write(&self, name: &str, text: &str) {
        std::fs::write(self.state.path().join(name), text).unwrap();
    }

    /// Follows Profiles1; its first read has begun when this returns.
    fn follow(&self, profiles1: &mut Profiles1) {
        let connection = self.connection.clone();
        std::thread::spawn(move || zbus::block_on(follow_profiles(&connection)));
        profiles1.calls("ListProfiles");
    }

    /// What is on disk and in memory of `profile`: its files, its first-seen record and baseline,
    /// its Steam items.
    fn kept(&self, profile: &str) -> (usize, bool, bool, usize) {
        let own = format!("{profile}.json");
        let files = names(self.state.path());
        let files = files
            .iter()
            .filter(|n| **n == own || n.starts_with(&format!("{own}.")));
        let added = std::fs::read(self.state.path().join(ADDED_FILE)).unwrap();
        let added: Json = serde_json::from_slice(&added).unwrap();
        let baseline = format!("steam:{profile}");
        let baseline = added["baseline"]
            .as_array()
            .unwrap()
            .contains(&baseline.into());
        let steam = self.with(|lib| listed(lib, profile).len());
        let record = added["steam"].get(profile).is_some();
        (files.count(), record, baseline, steam)
    }

    fn hides_continue(&self, profile: &str) -> bool {
        let home = self.with(|lib| lib.home(profile)).unwrap();
        home.rows.iter().any(|r| r.id == "continue" && r.hidden)
    }

    /// `alive` have all they had, the others of `PROFILES` nothing, and the console its own files.
    fn check(&self, alive: &[&str], at: &str) {
        for profile in PROFILES {
            let want = if alive.contains(&profile) {
                (3, true, true, 2)
            } else {
                (0, false, false, 0)
            };
            assert_eq!(self.kept(profile), want, "{profile}, {at}");
            assert_eq!(
                self.hides_continue(profile),
                want.1,
                "{profile}'s Home, {at}"
            );
            let views = self.with(|lib| lib.views(profile)).unwrap();
            assert_eq!(!views.is_empty(), want.1, "{profile}'s views, {at}");
        }
        let console = std::fs::read_to_string(self.state.path().join(CONSOLE_FILE));
        assert_eq!(console.unwrap(), CONSOLE, "{at}");
        let files = names(self.state.path());
        for (name, end) in [
            (CONSOLE_FILE, "corrupt-1700000000"),
            (CONSOLE_FILE, "tmp"),
            (ADDED_FILE, "corrupt-1700000000"),
        ] {
            let copy = format!("{name}.{end}");
            assert!(files.contains(&copy), "{copy}, {at}: {files:?}");
        }
    }
}

fn names(dir: &Path) -> Vec<String> {
    let entries = std::fs::read_dir(dir).unwrap();
    let name = |e: std::io::Result<std::fs::DirEntry>| e.unwrap().file_name();
    entries.map(|e| name(e).into_string().unwrap()).collect()
}

#[test]
fn a_deleted_profile_and_an_ended_guest_leave_nothing() {
    // p2 is a temporary guest here.
    let (mut profiles1, service) = Profiles1::new(&["p1", "all-profiles"], &["p2"]);
    let library = Library::new(service);
    library.follow(&mut profiles1);
    profiles1.settle();
    library.check(&PROFILES, "all exist, p2 as a live guest");

    profiles1.answer(Some(&["p1", "all-profiles"]), Some(&[]));
    profiles1.settle();
    library.check(&["p1", "all-profiles"], "the guest ended");

    profiles1.answer(Some(&["p1"]), Some(&[]));
    profiles1.settle();
    library.check(&["p1"], "the profile all-profiles was deleted");
}

/// The profile went while the library was down: its first answer after the start says so.
#[test]
fn the_next_start_cleans_up_after_a_delete_it_missed() {
    let (_, before) = Profiles1::absent();
    let state = Library::new(before).state;
    let (mut profiles1, service) = Profiles1::new(&["p1"], &[]);
    let library = serve(service, state);
    library.with(|lib| lib.put_steam("p1", steam_read(&["70", "220"], &[], true)));
    library.follow(&mut profiles1);
    // The read of the start alone: a second one says that its answer is applied.
    profiles1.profiles_changed();
    profiles1.calls("ListProfiles");
    library.check(&["p1"], "after the start");
}

/// A profile that chose nothing has no file: after a restart its Steam record is all there is of it.
#[test]
fn a_profile_with_a_steam_record_only_leaves_nothing() {
    let (_, before) = Profiles1::absent();
    let library = Library::new(before);
    library.with(|lib| lib.put_steam("p9", steam_read(&["70"], &[], true)));
    library.with(|lib| lib.put_steam("p9", steam_read(&["70", "220"], &[], true)));
    let (mut profiles1, service) = Profiles1::new(&["p1"], &[]);
    let library = serve(service, library.state);
    assert_eq!(library.kept("p9"), (0, true, true, 0));
    library.follow(&mut profiles1);
    profiles1.settle();
    assert_eq!(library.kept("p9"), (0, false, false, 0));
}

#[test]
fn no_answer_an_error_or_half_an_answer_removes_nothing() {
    let (mut profiles1, service) = Profiles1::absent();
    let library = Library::new(service);
    library.follow(&mut profiles1);
    profiles1.settle();
    library.check(&PROFILES, "Profiles1 is absent");

    profiles1.answer(None, Some(&[]));
    profiles1.serve();
    profiles1.settle();
    library.check(&PROFILES, "ListProfiles fails");

    profiles1.answer(Some(&["p1"]), None);
    profiles1.settle();
    library.check(&PROFILES, "ListGuests fails after ListProfiles answered");

    profiles1.answer(Some(&["p1"]), Some(&[]));
    profiles1.settle();
    library.check(&["p1"], "a whole answer");
}

/// ruya-profiles serves an empty list only for a missing store, whose ids start again.
#[test]
fn a_good_empty_answer_removes_every_profile() {
    let (mut profiles1, service) = Profiles1::new(&[], &[]);
    let library = Library::new(service);
    library.follow(&mut profiles1);
    profiles1.settle();
    library.check(&[], "nobody exists");
}

/// A profile's games go with it, and the shell hears it.
#[test]
fn the_list_of_a_removed_profile_is_announced() {
    let (mut profiles1, service) = Profiles1::new(&["p1"], &[]);
    let library = Library::new(service);
    assert_eq!(library.with(|lib| listed(lib, "p2").len()), 2);
    library.follow(&mut profiles1);
    profiles1.signal("ItemsChanged");
    assert_eq!(library.with(|lib| listed(lib, "p2").len()), 0);
}

/// A profile made after ListProfiles answered is in neither list of that read; what it stored before
/// ListGuests answers is a living player's.
#[test]
fn what_is_stored_between_the_two_lists_stays() {
    let (mut profiles1, service) = Profiles1::new(&["p1"], &[]);
    let library = Library::new(service);
    let held_back = profiles1.hold_guests();
    library.follow(&mut profiles1);
    profiles1.calls("ListGuests"); // ListProfiles has answered, without p9
    library.with(|lib| {
        lib.put_steam("p9", steam_read(&["70"], &[], true));
        lib.change_home("p9", |home, _| home.set_row_hidden("continue", true))
            .unwrap();
    });
    profiles1.answer(Some(&["p1", "p9"]), Some(&[]));
    drop(held_back);
    profiles1.settle();
    assert_eq!(library.kept("p9"), (1, true, true, 1));
    assert!(library.hides_continue("p9"));

    profiles1.answer(Some(&["p1"]), Some(&[]));
    profiles1.settle();
    assert_eq!(library.kept("p9"), (0, false, false, 0), "it is gone later");
}

/// The links of a removed profile no longer group the console's games.
#[test]
fn the_choices_of_a_removed_profile_are_forgotten() {
    let (mut profiles1, service) = Profiles1::new(&["p1"], &[]);
    let library = Library::new(service);
    let (a, b) = ("org.example.A", "org.example.B");
    library
        .lister
        .set(&format!("{a}\tA\tflathub\n{b}\tB\tflathub\n"));
    let games = library.with(|lib| {
        lib.refresh();
        lib.link("p2", &format!("flatpak:{a}"), &format!("flatpak:{b}"))
            .unwrap();
        listed(lib, "p2").len()
    });
    assert_eq!(games, 3, "the linked game and p2's two");
    library.follow(&mut profiles1);
    profiles1.signal("ItemsChanged");
    assert_eq!(library.with(|lib| listed(lib, "p2").len()), 2);
}
