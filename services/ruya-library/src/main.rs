//! ruya-library: serves org.ruyaos.Library1 on the system bus. With `--session` (development) it
//! serves on the session bus and, off Linux or without Flatpak, lists a few demo apps.
//!
//! The service reads no home: the Steam items of each profile come from ruya-session
//! (`PutProfileItems`, ADR-045), which runs this binary as `ruya-library profile-scan` as the
//! profile's user. The profiles' runner choices are kept in `RUYA_LIBRARY_STATE` (else
//! /var/lib/ruyaos/library, or a folder in the temporary directory with `--session`). The ROM
//! collection's entries come from GameData1.ListEntries (RUY-144), read on its own thread; the
//! systems' names from `RUYA_LIBRARY_SYSTEMS` (else /usr/share/ruyaos/systems.toml).

use std::error::Error;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver, Sender};
use std::time::{Duration, Instant};

use futures_lite::future::block_on;
use ruya_bus::args::{Mode, Start, Usage};
use ruya_bus::Instance;
use ruya_flatpak::installation::{self, Fingerprint};
use ruya_flatpak::Installation;
use ruya_library::dbus::{
    follow_profiles, gamedata_page, library, LibraryIface, Sources, BUS_NAME, GAMEDATA_NAME,
    GAMEDATA_PATH, OBJECT_PATH,
};
use ruya_library::flatpak::{AppLister, FixtureLister};
use ruya_library::installed::Announcer;
use ruya_library::pictures::{IconWorker, CACHE_DIR};
use ruya_library::roms::{self, SystemNames};
use ruya_library::watch::Watcher;
use ruya_library::{profile_items, steam};
use ruya_systems::{Systems, SYSTEMS_FILE};
use zbus::{MatchRule, MessageStream};

/// The reader mode (ADR-045): run as the profile's user, it prints the JSON v1 document of the
/// Steam games below `$HOME` and exits 0. It has no bus and writes nothing.
const PROFILE_SCAN: &str = "profile-scan";

const USAGE: Usage = Usage {
    text: "usage: ruya-library [--session | profile-scan]\n\
           Serves org.ruyaos.Library1 on the system bus; --session: on the session bus, for development.\n\
           profile-scan: prints the Steam games below $HOME.",
    modes: &[Mode::alone(PROFILE_SCAN)],
};

fn main() {
    let session = match USAGE.read() {
        Start::Service { session } => session,
        Start::Mode { .. } => profile_scan(),
    };
    if let Err(err) = run(session) {
        eprintln!("ruya-library: fatal: {err}");
        std::process::exit(1);
    }
}

/// `ruya-library profile-scan`: the document on stdout, exit 0 (no home or no Steam is an empty
/// list); exit 1 only when there is no `HOME` or stdout cannot be written.
fn profile_scan() -> ! {
    use std::io::Write;
    let Some(home) = std::env::var_os("HOME").map(PathBuf::from) else {
        eprintln!("ruya-library: profile-scan: no HOME");
        std::process::exit(1);
    };
    let doc = profile_items::encode(&steam::scan_home(&home));
    let mut out = std::io::stdout().lock();
    if let Err(err) = out.write_all(doc.as_bytes()).and_then(|()| out.flush()) {
        eprintln!("ruya-library: profile-scan: {err}");
        std::process::exit(1);
    }
    std::process::exit(0)
}

const DEMO_FLATPAK: &str =
    "org.ruyaos.Racer\tTurbo Racer\truyaos\norg.ruyaos.Notes\tNotes\truyaos\n";

fn lister(session: bool) -> Box<dyn AppLister> {
    #[cfg(target_os = "linux")]
    if !session {
        return Box::new(ruya_library::flatpak::FlatpakCli);
    }
    let _ = session;
    Box::new(
        FixtureLister::new(DEMO_FLATPAK)
            .with_desktop(
                "org.ruyaos.Racer",
                "[Desktop Entry]\nName=Turbo Racer\nCategories=Game;ArcadeGame;\n",
            )
            .with_desktop(
                "org.ruyaos.Notes",
                "[Desktop Entry]\nName=Notes\nCategories=Utility;\n",
            ),
    )
}

fn run(session: bool) -> Result<(), Box<dyn Error>> {
    let instance = block_on(Instance::open(ruya_bus::bus(session)?, BUS_NAME))?;
    // Looked at before the first scan, so an install in between is seen by the watcher.
    let root = std::env::var_os("RUYA_FLATPAK_ROOT")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(FLATPAK_ROOT));
    let baseline = installation::apps(&root);
    let systems = systems();
    let names = system_names(systems.as_ref());
    let sources = Sources {
        lister: lister(session),
        play_root: root.clone(),
        play_runners: PathBuf::from(ruya_library::play::RUNNERS_DIR),
        choices_dir: std::env::var_os("RUYA_LIBRARY_STATE").map_or_else(
            || {
                if session {
                    std::env::temp_dir().join("ruya-library")
                } else {
                    PathBuf::from(STATE_DIR)
                }
            },
            PathBuf::from,
        ),
        systems,
    };
    let (rom_wanted, rom_queue) = mpsc::channel();
    let (icons_wanted, icon_queue) = mpsc::channel();
    let (reading_until, late_queue) = mpsc::channel();
    let iface = LibraryIface::new(sources)
        .with_rom_reader(rom_wanted.clone())
        .with_icon_worker(icons_wanted)
        .with_late_reads(reading_until);
    // Nothing on the session bus is root: the uid check of the root-only call is off (logged).
    let iface = if session {
        iface.without_caller_check()
    } else {
        iface
    };

    block_on(async {
        instance.serve_at(OBJECT_PATH, iface).await?;
        instance.take_name().await?;
        let connection = instance.connection();
        // `--session` lists fixed demo apps: nothing to watch.
        if !session {
            let connection = connection.clone();
            let root = root.clone();
            std::thread::spawn(move || watch_installation(&connection, &root, baseline));
        }
        {
            let connection = connection.clone();
            let icons = IconWorker::new(
                Path::new(CACHE_DIR),
                &root,
                Path::new(Installation::Image.root()),
                Box::new(ruya_artvet_wire::client::vet),
            );
            std::thread::spawn(move || find_icons(&connection, &icon_queue, icons));
        }
        {
            let connection = connection.clone();
            std::thread::spawn(move || read_roms(&connection, &rom_queue, &names));
        }
        {
            let connection = connection.clone();
            std::thread::spawn(move || end_late_reads(&connection, &late_queue));
        }
        {
            // Its own thread: it writes the library's stores.
            let connection = connection.clone();
            std::thread::spawn(move || {
                futures_lite::future::block_on(follow_profiles(&connection));
            });
        }
        let follow = follow_gamedata(connection, &rom_wanted);
        Err(instance.until_lost(follow).await.into())
    })
}

/// The systems (the one systems file, `RUYA_LIBRARY_SYSTEMS` overrides its path), read once.
/// Without a readable file (logged) every system reads as its id, so the ROM items still show, and
/// no system is known to Play with: no app is a candidate and no system key is taken.
fn systems() -> Option<Systems> {
    let path = std::env::var_os("RUYA_LIBRARY_SYSTEMS")
        .map_or_else(|| PathBuf::from(SYSTEMS_FILE), PathBuf::from);
    Systems::read(&path)
        .map_err(|err| {
            eprintln!(
                "ruya-library: no systems ({err}): ROM items show the system id, Play with knows no system"
            )
        })
        .ok()
}

/// The systems' display names; none without a systems file.
fn system_names(systems: Option<&Systems>) -> SystemNames {
    systems.map_or_else(SystemNames::default, |systems| {
        SystemNames::new(
            systems
                .list()
                .iter()
                .map(|s| (s.id.as_str(), s.name.as_str())),
        )
    })
}

/// Asks for a read of the ROM collection now, whenever GameData1's bus name gets a new owner
/// (ruya-gamedata started or restarted) and whenever it sends `EntriesChanged` (an import added
/// sets, RUY-1310; a hint: the read takes the whole collection again, and asks that queue while a
/// read runs are one read). Both matches are set up before the first ask, so a change in between
/// is not missed. Returns when the bus closes.
async fn follow_gamedata(connection: &zbus::Connection, wanted: &Sender<()>) {
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .and_then(|b| b.member("NameOwnerChanged"))
        .and_then(|b| b.arg(0, GAMEDATA_NAME))
        .map(|b| b.build());
    let changed = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(GAMEDATA_NAME)
        .and_then(|b| b.path(GAMEDATA_PATH))
        .and_then(|b| b.interface(GAMEDATA_NAME))
        .and_then(|b| b.member("EntriesChanged"))
        .map(|b| b.build());
    let owner = match owner {
        Ok(rule) => MessageStream::for_match_rule(rule, connection, None).await,
        Err(err) => Err(err),
    };
    let changed = match changed {
        Ok(rule) => MessageStream::for_match_rule(rule, connection, None).await,
        Err(err) => Err(err),
    };
    let _ = wanted.send(());
    let new_owner = async {
        let mut stream = match owner {
            Ok(stream) => stream,
            Err(err) => {
                return eprintln!(
                    "ruya-library: cannot follow GameData1's restarts, ROMs read again on Rescan only: {err}"
                )
            }
        };
        while let Some(message) = futures_lite::StreamExt::next(&mut stream).await {
            let new_owner = message.ok().and_then(|m| {
                m.body()
                    .deserialize::<(String, String, String)>()
                    .ok()
                    .map(|(_, _, new)| new)
            });
            if new_owner.is_some_and(|new| !new.is_empty()) && wanted.send(()).is_err() {
                return;
            }
        }
    };
    let entries_changed = async {
        let mut stream = match changed {
            Ok(stream) => stream,
            Err(err) => {
                return eprintln!(
                    "ruya-library: cannot follow GameData1's EntriesChanged, an import shows after a Rescan or a restart: {err}"
                )
            }
        };
        while let Some(message) = futures_lite::StreamExt::next(&mut stream).await {
            if message.is_ok() && wanted.send(()).is_err() {
                return;
            }
        }
    };
    futures_lite::future::zip(new_owner, entries_changed).await;
}

/// Ends the `reading` of `ListItems` at its limit when nobody reported its first reads (ADR-065): each
/// `due` in the queue is one profile's, in order. Runs on its own thread: it sleeps.
fn end_late_reads(connection: &zbus::Connection, queue: &Receiver<Instant>) {
    while let Ok(due) = queue.recv() {
        std::thread::sleep(due.saturating_duration_since(Instant::now()));
        futures_lite::future::block_on(async {
            let Some(iface) = library(connection).await else {
                return;
            };
            if iface.get().await.end_late_reads(Instant::now()) {
                eprintln!("ruya-library: a first read did not end in time, the list goes as it is");
                LibraryIface::announce(iface.signal_emitter()).await;
            }
        });
    }
}

/// Reads the ROM collection each time it is asked to (asks that queued meanwhile are one read):
/// every page of GameData1.ListEntries, then the items into the view and `ItemsChanged` when the
/// list changed or a `reading` ended with the read. A read that fails keeps the list it had (logged once
/// each way). Runs on its own thread: the calls block.
fn read_roms(connection: &zbus::Connection, queue: &Receiver<()>, names: &SystemNames) {
    let mut answering = true;
    while queue.recv().is_ok() {
        while queue.try_recv().is_ok() {}
        let read = roms::read_all(|offset, limit| {
            futures_lite::future::block_on(gamedata_page(connection, offset, limit))
        });
        let items = match read {
            Ok(records) => {
                if !answering {
                    eprintln!("ruya-library: the ROM collection answers again");
                }
                answering = true;
                let (items, left_out) = roms::items(&records, names);
                eprintln!(
                    "ruya-library: {} ROM entries ({left_out} left out)",
                    items.len()
                );
                Some(items)
            }
            Err(err) => {
                if answering {
                    eprintln!("ruya-library: the ROM collection is not readable, list kept: {err}");
                }
                answering = false;
                None
            }
        };
        futures_lite::future::block_on(async {
            let Some(iface) = library(connection).await else {
                return;
            };
            let changed = {
                let library = iface.get().await;
                items.map_or_else(|| library.roms_failed(), |items| library.set_roms(items))
            };
            if changed {
                LibraryIface::announce(iface.signal_emitter()).await;
            }
        });
    }
}

/// Runs a pass of the icon worker each time it is asked to (asks that queued meanwhile are one
/// pass): the icons it finds go into the view, with `ItemsChanged` when the list changed. Runs on
/// its own thread, the only one that waits for the picture helper (ADR-063 point 7).
fn find_icons(connection: &zbus::Connection, queue: &Receiver<()>, mut worker: IconWorker) {
    while queue.recv().is_ok() {
        while queue.try_recv().is_ok() {}
        let Some(iface) = futures_lite::future::block_on(library(connection)) else {
            continue;
        };
        let (apps, complete) =
            futures_lite::future::block_on(async { iface.get().await.icons_wanted() });
        worker.pass(&apps, complete, &mut |icons| {
            futures_lite::future::block_on(async {
                if iface.get().await.set_icons(icons) {
                    LibraryIface::announce(iface.signal_emitter()).await;
                }
            });
        });
    }
}

/// Each profile's runner choices (the unit's StateDirectory, RUY-959).
const STATE_DIR: &str = "/var/lib/ruyaos/library";
/// The system Flatpak installation the image serves (spec 03 §5).
const FLATPAK_ROOT: &str = "/var/lib/flatpak";
const POLL: Duration = Duration::from_secs(2);

/// Looks at the installation every `POLL`; when apps were installed or removed, scans again and
/// sends `ItemsChanged` if the list differs (T-163). The stored choices follow the installed apps
/// first and `InstalledAppsChanged` goes next: neither needs `flatpak`, and who waits for the signal
/// asks a player (ADR-064). Runs on its own thread: the scan runs `flatpak`, and the stores are
/// written. The change detection is `ruya_flatpak::installation::apps` and `ruya_library::watch`.
fn watch_installation(connection: &zbus::Connection, root: &Path, baseline: Fingerprint) {
    let mut watcher = Watcher::new();
    watcher.changed(baseline);
    let mut announcer = Announcer::default();
    loop {
        std::thread::sleep(POLL);
        let moved = watcher.changed(installation::apps(root));
        futures_lite::future::block_on(async {
            let Some(iface) = library(connection).await else {
                return;
            };
            let news = iface.get().await.follow_apps(&mut announcer, moved);
            if news.is_some() {
                LibraryIface::announce_installed(iface.signal_emitter()).await;
            }
            let forgot = news.unwrap_or_default();
            let listed = moved && iface.get().await.refresh();
            if listed || forgot.items {
                LibraryIface::announce(iface.signal_emitter()).await;
            }
            LibraryIface::announce_homes(&forgot.homes, iface.signal_emitter()).await;
        });
    }
}
