//! RUY-1665: `Session1.LaunchItem("rom:<entry-id>")` over the served interface goes the ROM's way:
//! Library1 is asked which app plays it, and that app starts with the ROM as its item. A connected
//! pair without a bus: one end serves ruya-session, the other calls it and answers as Library1.

use std::sync::{Arc, Mutex};

use ruya_session::dbus::{DynSpawner, SessionIface, Shared, SharedUsage};
use ruya_session::directory::ProfileSnapshot;
use ruya_session::runner_choice::LIBRARY_PATH;
use ruya_session::session::Session;
use ruya_session::spawner::FakeSpawner;
use ruya_session::usage::SystemZone;
use ruya_session::usage_store::FileStore;
use ruya_session::usage_tracker::Tracker;
use zbus::connection::{socket::Channel, Builder};

const EMU: &str = "org.example.Emu";
const ENTRY: &str = "0123456789abcdef0123456789abcdef";
const PATH: &str = "/org/ruyaos/Session1";

/// The (profile, item) of every `PlayWith` asked.
type Asked = Arc<Mutex<Vec<(String, String)>>>;

/// Library1 as far as Play of a ROM goes: the player chose [`EMU`] for the game.
struct Library1(Asked);

#[zbus::interface(name = "org.ruyaos.Library1")]
impl Library1 {
    fn play_with(&self, profile: &str, item: &str) -> (String, String, String) {
        self.0.lock().unwrap().push((profile.into(), item.into()));
        ("ok".into(), EMU.into(), "item".into())
    }
}

#[test]
fn launch_item_of_a_rom_asks_library1_and_starts_the_chosen_app_with_it() {
    let dir = tempfile::tempdir().expect("temp dir");
    let fake = FakeSpawner::new().with_app(EMU);
    let spawns = fake.observer();
    let spawner: DynSpawner = Box::new(fake);
    let profiles = ProfileSnapshot::new(["p1".to_owned()]);
    let session: Shared = Arc::new(Mutex::new(Session::new(spawner, profiles, Vec::new())));
    let usage: SharedUsage = Arc::new(Mutex::new(Tracker::new(
        FileStore::new(dir.path()),
        SystemZone,
    )));
    // Development mode: no Profiles1 to ask.
    let iface = SessionIface::new(session.clone(), usage, false);

    let asked = Asked::default();
    let (served, called) = Channel::pair();
    let guid = zbus::Guid::generate();
    let end = |socket| {
        Builder::authenticated_socket(socket, guid.clone())
            .unwrap()
            .p2p()
    };
    let item = format!("rom:{ENTRY}");
    let (status, instance) = zbus::block_on(async {
        let _server = end(served)
            .serve_at(PATH, iface)
            .unwrap()
            .build()
            .await
            .unwrap();
        let caller = end(called)
            .serve_at(LIBRARY_PATH, Library1(asked.clone()))
            .unwrap()
            .build()
            .await
            .unwrap();
        let reply: (String, String) = caller
            .call_method(
                None::<&str>,
                PATH,
                Some("org.ruyaos.Session1"),
                "LaunchItem",
                &(item.as_str(), "p1"),
            )
            .await
            .unwrap()
            .body()
            .deserialize()
            .unwrap();
        reply
    });

    assert_eq!(*asked.lock().unwrap(), [("p1".to_owned(), item.clone())]);
    assert_eq!(status, "ok");
    let starts: Vec<_> = spawns
        .calls()
        .into_iter()
        .filter(|c| c.starts_with("start "))
        .collect();
    assert_eq!(starts, [format!("start ruya-p1 {EMU}")]);
    let running = session.lock().unwrap().list();
    assert_eq!(running.len(), 1);
    assert_eq!(
        (running[0].instance.as_str(), running[0].item.as_str()),
        (instance.as_str(), item.as_str())
    );
}
