//! ADR-065 over the interface the service serves (a connected pair, no bus): `ListItems` answers for the
//! profile it is asked about and says `reading` until its first Steam read and the first read of the ROM
//! collection have ended, and `ItemsChanged` follows every such end.

use std::time::{Duration, Instant};

use ruya_library::choices::Status;
use ruya_library::dbus::{Dict, LibraryIface, Sources, OBJECT_PATH};
use ruya_library::first_reads::LIMIT;
use ruya_library::profile_items::{self, Game, SteamRead};
use zbus::{Connection, MessageStream};

mod common;
use common::{listed, rom, served, Lister};

const INTERFACE: &str = "org.ruyaos.Library1";
const APPS: &str = "org.example.A\tA\tflathub\norg.example.B\tB\tflathub\n";
const A: &str = "flatpak:org.example.A";
const B: &str = "flatpak:org.example.B";

struct Bus {
    server: Connection,
    client: Connection,
    messages: MessageStream,
    _state: tempfile::TempDir,
}

/// The document of a profile with these Steam games.
fn document(appids: &[&str]) -> String {
    let game = |id: &&str| Game {
        appid: (*id).into(),
        name: format!("Game {id}"),
        last_played: 0,
    };
    profile_items::encode(&SteamRead {
        games: appids.iter().map(game).collect(),
        ..SteamRead::new()
    })
}

impl Bus {
    /// A service that has just started: the Flatpak apps A and B are listed, nothing else is read.
    async fn new() -> Bus {
        let state = tempfile::tempdir().unwrap();
        let lister = Lister::default();
        lister.set(APPS);
        let lib = LibraryIface::new(Sources {
            lister: Box::new(lister),
            play_root: "/nonexistent".into(),
            play_runners: "/nonexistent".into(),
            choices_dir: state.path().to_path_buf(),
            systems: None,
        });
        let (server, client) = served(lib.without_caller_check()).await;
        Bus {
            messages: MessageStream::from(&client),
            server,
            client,
            _state: state,
        }
    }

    /// Whether `ItemsChanged` came since the last look: before the answer of a call sent now.
    async fn changed(&mut self) -> bool {
        let call = self.client.call_method(
            None::<&str>,
            OBJECT_PATH,
            Some("org.freedesktop.DBus.Peer"),
            "Ping",
            &(),
        );
        let answer = call.await.unwrap().header().reply_serial();
        let mut seen = false;
        while let Some(message) = futures_lite::StreamExt::next(&mut self.messages).await {
            let message = message.unwrap();
            let header = message.header();
            if header.reply_serial() == answer && answer.is_some() {
                break;
            }
            seen |= header.member().is_some_and(|m| m == "ItemsChanged");
        }
        seen
    }

    /// `ListItems`: the status and the ids.
    async fn list(&self, profile: &str) -> (String, Vec<String>) {
        let args = &(profile,);
        let call = self.client.call_method(
            None::<&str>,
            OBJECT_PATH,
            Some(INTERFACE),
            "ListItems",
            args,
        );
        let body = call.await.unwrap();
        let (status, items): (String, Vec<Dict>) = body.body().deserialize().unwrap();
        let id = |rec: &Dict| String::try_from(rec["id"].try_clone().unwrap()).unwrap();
        (status, items.iter().map(id).collect())
    }

    async fn status(&self, profile: &str) -> String {
        self.list(profile).await.0
    }

    async fn put(&self, profile: &str, data: &str) -> String {
        let args = &(profile, data);
        let call = self.client.call_method(
            None::<&str>,
            OBJECT_PATH,
            Some(INTERFACE),
            "PutProfileItems",
            args,
        );
        call.await.unwrap().body().deserialize().unwrap()
    }

    /// What `main.rs` does with a change the service makes by itself.
    async fn change(&self, change: impl FnOnce(&LibraryIface) -> bool) {
        let iface = ruya_library::dbus::library(&self.server).await.unwrap();
        let changed = change(&*iface.get().await);
        if changed {
            LibraryIface::announce(iface.signal_emitter()).await;
        }
    }
}

fn run(test: impl std::future::Future<Output = ()>) {
    zbus::block_on(test);
}

#[test]
fn the_first_put_ends_reading() {
    run(async {
        let mut bus = Bus::new().await;
        bus.change(|lib| lib.set_roms(Vec::new())).await;
        assert!(bus.changed().await);
        let known = vec![A.to_owned(), B.to_owned()];
        assert_eq!(
            bus.list("p1").await,
            ("reading".into(), known),
            "what is known"
        );
        assert!(!bus.changed().await, "an answer is no change");
        assert_eq!(bus.put("p1", &document(&["10"])).await, "ok");
        assert!(bus.changed().await);
        let (status, ids) = bus.list("p1").await;
        assert_eq!(status, "ok");
        assert!(ids.contains(&"steam:10".to_owned()), "{ids:?}");
        assert_eq!(bus.put("p1", &document(&["10"])).await, "ok");
        assert!(!bus.changed().await, "the same list again");
    });
}

#[test]
fn every_other_end_is_told_though_no_item_differs() {
    run(async {
        let mut bus = Bus::new().await;
        bus.change(|lib| lib.set_roms(Vec::new())).await;
        bus.changed().await;
        for (profile, data, answer) in [
            ("p1", String::new(), "ok"),
            ("p2", "{".to_owned(), "invalid"),
            ("p3", document(&[]), "ok"),
        ] {
            assert_eq!(bus.status(profile).await, "reading");
            assert_eq!(bus.put(profile, &data).await, answer);
            assert!(bus.changed().await, "{profile}");
            assert_eq!(bus.status(profile).await, "ok", "{profile}");
        }
        assert_eq!(bus.put("../x", "").await, "invalid");
        assert!(!bus.changed().await);
    });
}

/// A failure after a good read leaves the list and brings `reading` back for nobody.
#[test]
fn a_later_failure_changes_nothing() {
    run(async {
        let mut bus = Bus::new().await;
        bus.change(|lib| lib.set_roms(vec![rom(1)])).await;
        bus.put("p1", &document(&["10"])).await;
        let before = bus.list("p1").await;
        bus.changed().await;
        assert_eq!(bus.put("p1", "").await, "ok");
        assert_eq!(bus.put("p1", "[]").await, "invalid");
        bus.change(LibraryIface::roms_failed).await;
        assert!(!bus.changed().await);
        assert_eq!(bus.list("p1").await, before);
        assert_eq!(before.0, "ok");
        assert_eq!(before.1.len(), 4);
    });
}

#[test]
fn the_collection_is_waited_for_and_a_failed_read_ends_it() {
    run(async {
        let mut bus = Bus::new().await;
        bus.put("p1", &document(&["10"])).await;
        bus.changed().await;
        assert_eq!(bus.status("p1").await, "reading", "its games are here");
        assert_eq!(bus.status("").await, "reading");
        bus.change(LibraryIface::roms_failed).await;
        assert!(bus.changed().await);
        assert_eq!(bus.status("p1").await, "ok");
        assert_eq!(bus.status("").await, "ok");
        assert_eq!(
            bus.status("p2").await,
            "reading",
            "its Steam read has not ended"
        );
    });
}

#[test]
fn a_read_nobody_reports_on_ends_after_45_seconds() {
    run(async {
        let mut bus = Bus::new().await;
        let asked = Instant::now();
        let early = LIMIT - Duration::from_secs(1);
        assert_eq!(bus.status("p1").await, "reading");
        bus.change(|lib| lib.end_late_reads(asked + early)).await;
        assert!(!bus.changed().await);
        assert_eq!(bus.status("p1").await, "reading");
        let over = Instant::now() + LIMIT;
        bus.change(|lib| lib.end_late_reads(over)).await;
        assert!(bus.changed().await);
        assert_eq!(bus.status("p1").await, "ok", "neither read has ended");
        bus.change(|lib| lib.end_late_reads(over)).await;
        assert!(!bus.changed().await, "once");
        assert_eq!(bus.put("p1", &document(&["10"])).await, "ok");
        assert!(
            bus.changed().await,
            "late items are a change like any other"
        );
        assert_eq!(bus.list("p1").await.1.len(), 3);
    });
}

/// The end at the limit is asked for once per profile, 45 s after its first `reading`.
#[test]
fn the_limit_is_set_by_the_first_answer() {
    let (sent, due) = std::sync::mpsc::channel();
    let state = tempfile::tempdir().unwrap();
    let lib = LibraryIface::new(Sources {
        lister: Box::new(Lister::default()),
        play_root: "/nonexistent".into(),
        play_runners: "/nonexistent".into(),
        choices_dir: state.path().to_path_buf(),
        systems: None,
    })
    .with_late_reads(sent);
    let now = Instant::now();
    for (profile, after) in [("p1", 0), ("p1", 5), ("p2", 7), ("", 8), ("../x", 9)] {
        lib.list(profile, now + Duration::from_secs(after));
    }
    let due: Vec<Duration> = due.try_iter().map(|due| due - now).collect();
    let after = |secs| LIMIT + Duration::from_secs(secs);
    assert_eq!(due, [after(0), after(7), after(8)]);
    assert_eq!(lib.list("../x", now).0, Status::Invalid);
}

#[test]
fn no_profile_sees_anothers_steam_games_or_links() {
    run(async {
        let bus = Bus::new().await;
        bus.change(|lib| lib.set_roms(Vec::new())).await;
        bus.put("p1", &document(&["10"])).await;
        bus.put("p2", &document(&["20"])).await;
        bus.change(|lib| lib.link("p1", A, B).unwrap()).await;
        let list = |profile| {
            let bus = &bus;
            async move { bus.list(profile).await.1 }
        };
        assert_eq!(list("p1").await, [A, "steam:10"], "A and B are one game");
        assert_eq!(list("p2").await, [A, B, "steam:20"]);
        assert_eq!(list("").await, [A, B]);
        let iface = ruya_library::dbus::library(&bus.server).await.unwrap();
        assert_eq!(listed(&*iface.get().await, "p3").len(), 2);
    });
}
