//! Fixtures shared by the test files of ruya-library: `.play` deployments (RUY-852, RUY-885), a
//! Flatpak list that changes, a ROM entry and a Steam read (RUY-1880, RUY-1879).
#![allow(dead_code)] // each test crate uses some of these

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use futures_lite::{future, StreamExt};
use ruya_library::catalog::{scan, Item, Kind, Scan, Source};
use ruya_library::dbus::{Dict, LibraryIface, OBJECT_PATH};
use ruya_library::flatpak::{AppLister, FixtureLister};
use ruya_library::profile_items::{self, Game, SteamRead};
use ruya_library::roms::RomInfo;
use zbus::connection::{socket::Channel, Builder};
use zbus::{Connection, MessageStream};

pub const PLAY_JSON: &str = r#"{
  "format": 1, "id": "com.example.starhopper", "version": "1.4.2", "build": 3,
  "name": { "tr": "Yildiz Atlayici", "en": "Star Hopper" },
  "genres": ["platformer", "adventure"],
  "players": { "min": 1, "max": 2, "modes": ["single", "local"] },
  "controller": "full",
  "age_rating": { "scheme": "oars-1.1", "content": { "violence-cartoon": "mild", "social-chat": "none" } },
  "art": { "icon": "a.png", "logo": { "en": "l.png", "de": "d.png" } }
}"#;

pub const TRUST_JSON: &str = r#"{ "format": 1, "tier": "developer", "signer_id": "0123456789abcdef0123456789abcdef",
  "signer_name": "Example Games", "store_signed": false }"#;

/// The `files` folder of the deployment of `play.<id>` under `root`, with its art folder.
pub fn files(root: &Path, id: &str) -> PathBuf {
    let f = root
        .join("app")
        .join(format!("play.{id}"))
        .join("current/active/files");
    std::fs::create_dir_all(f.join("share/ruyaos/play/art")).unwrap();
    f
}

pub fn put(path: &Path, bytes: &[u8]) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, bytes).unwrap();
}

/// What `scan` finds in `root` for the `flatpak list` rows, by item id.
pub fn list(root: &Path, rows: &str) -> HashMap<String, Item> {
    scan(&FixtureLister::new(rows), root, &root.join("runners"), None)
        .into_iter()
        .map(|i| (i.id.clone(), i))
        .collect()
}

/// The records ListItems serves `profile` now.
pub fn listed(lib: &LibraryIface, profile: &str) -> Vec<Dict> {
    lib.list(profile, Instant::now()).1
}

/// `lib` served at one end of a connected pair without a bus, and the connection of its caller.
pub async fn served(lib: LibraryIface) -> (Connection, Connection) {
    let (served, called) = Channel::pair();
    let guid = zbus::Guid::generate();
    let end = |socket| {
        Builder::authenticated_socket(socket, guid.clone())
            .unwrap()
            .p2p()
    };
    let server = end(served)
        .serve_at(OBJECT_PATH, lib)
        .unwrap()
        .build()
        .await
        .unwrap();
    (server, end(called).build().await.unwrap())
}

/// The profiles that the signal `member` named since the last look. A signal is sent before its call's
/// answer, so after an answer every one of them is here.
pub async fn signalled(messages: &mut MessageStream, member: &str) -> Vec<String> {
    let mut profiles = Vec::new();
    while let Some(Some(message)) = future::poll_once(messages.next()).await {
        let message = message.unwrap();
        if message.header().member().is_some_and(|m| m == member) {
            profiles.push(message.body().deserialize().unwrap());
        }
    }
    profiles
}

/// How many files of the library's state folder are a player's choices: all but the first-seen
/// store (`added.console.json`, RUY-1880), which the first scan writes.
pub fn choice_files(state: &Path) -> usize {
    std::fs::read_dir(state)
        .unwrap()
        .flatten()
        .filter(|e| e.file_name() != ruya_library::added::ADDED_FILE)
        .count()
}

/// The flatpak row of the app `full_deployment` writes.
pub const FULL_ROW: &str = "play.com.example.starhopper\tstarhopper\truyaos-play-local\n";

/// A `.play` app with every field and every art role: play.json, trust.json and the art files.
pub fn full_deployment(root: &Path) {
    let f = files(root, "com.example.starhopper");
    put(&f.join("play.json"), PLAY_JSON.as_bytes());
    put(
        &f.join("share/ruyaos/play/trust.json"),
        TRUST_JSON.as_bytes(),
    );
    let art = f.join("share/ruyaos/play/art");
    for name in [
        "icon-512.webp",
        "icon-128.webp",
        "hero-2160.webp",
        "card-540.webp",
        "cover-900.webp",
        "trailer-poster-1080.webp",
        "screenshot-0-1080.webp",
        "screenshot-2-1080.webp",
        "screenshot-1-1080.webp",
        "screenshot-0-thumb.webp",
        "trailer.webm",
        "preview.webm",
        "logo-0/logo.webp",
        "logo-1/logo.webp",
    ] {
        put(&art.join(name), b"x");
    }
}

/// The `flatpak list` rows, changed by the test between scans; a failing list when `broken`, no
/// image installation when `no_image`.
#[derive(Clone, Default)]
pub struct Lister {
    pub rows: Arc<Mutex<String>>,
    pub broken: Arc<Mutex<bool>>,
    pub image: Arc<Mutex<String>>,
    pub no_image: Arc<Mutex<bool>>,
}

impl Lister {
    pub fn set(&self, rows: &str) {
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

/// A ROM entry of the collection.
pub fn rom(n: u8) -> Item {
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
            location: Some(ruya_ids::INTERNAL_LOCATION.into()),
            sha1: None,
            size: 0,
            ports: Vec::new(),
        }),
        systems: Vec::new(),
        image: false,
        emulator: false,
        remote: String::new(),
    }
}

/// A profile's Steam read, as PutProfileItems takes the reader's document.
pub fn steam_read(appids: &[&str], not_ready: &[&str], complete: bool) -> Scan {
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
