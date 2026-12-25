//! ruya-gamedata: serves org.ruyaos.GameData1 on the system bus (ADR-048). With `--session`
//! (development) it serves on the session bus. Paths: the systems file `RUYA_GAMEDATA_SYSTEMS`
//! (else /usr/share/ruyaos/systems.toml), the state folder `RUYA_GAMEDATA_STATE` (else
//! /var/lib/ruyaos/gamedata: the index and the manager's settings.json), the read-only view
//! `RUYA_GAMEDATA_VIEW` (else /run/ruya-gamedata/ro), the collection `RUYA_GAMEDATA_COLLECTION` (else
//! /var/lib/ruyaos/roms, whose free space ListLocations reads and which Delete and SetSystem write) and the import's staging
//! folder `RUYA_GAMEDATA_STAGE` (else /var/lib/ruyaos/romstage), the box art folder
//! `RUYA_GAMEDATA_ART` (else /var/lib/ruyaos/romart) and its read-only view `RUYA_GAMEDATA_ART_VIEW`
//! (else /run/ruya-gamedata/art). Without a valid systems file it does not start. It runs no
//! program. At start it sweeps what an import left (`pending::sweep`, `pending::sweep_staging`) and the
//! art folder (`ArtStore::sweep`). Its identification thread (`worker::Worker`) asks the ROM fetch
//! helper's socket `RUYA_GAMEDATA_ROMFETCH` (else /run/ruya-romfetch.sock) for the tables it needs,
//! starting with every system that has an unidentified entry, and for the box art of identified
//! entries (`covers::Covers`, RUY-1797), starting with every one that has none. An import (RUY-1384) reads a drive
//! mounted in `RUYA_GAMEDATA_MEDIA` (else /run/media/ruya-shell) through the import helper's socket
//! `RUYA_GAMEDATA_ROMIMPORT` (else /run/ruya-romimport.sock); its jobs' table is `jobs` in the state
//! folder. Three more threads: the follow of ruya-platform's restarts (`marks.rs`), the announcer of
//! `JobChanged` (`jobs::announcer`) and the follow of
//! Devices1 (`devices::follow`), which sends `ImportAvailableChanged` and drops a held scan whose
//! volume left (`scan.rs`), and tells the identification thread when the console is connected
//! (`devices::follow_connected`); each scan runs on a thread of its own, as each import job does.

use std::collections::HashSet;
use std::error::Error;
use std::path::{Path, PathBuf};

use futures_lite::future::block_on;
use futures_lite::StreamExt as _;
use ruya_bus::args::session_or_end;
use ruya_bus::Instance;
use ruya_fd_door::open::ViewOpener;
use ruya_gamedata::art;
use ruya_gamedata::collection::{Collection, Shared, Work};
use ruya_gamedata::covers::Covers;
use ruya_gamedata::dbus::{Folders, GameDataIface, ImportPlaces, BUS_NAME, OBJECT_PATH};
use ruya_gamedata::fetch::Helper;
use ruya_gamedata::fsio::{self, CollectionDir, SetFolders, StateDir, StateStore};
use ruya_gamedata::ident::Identifier;
use ruya_gamedata::index::{self, Index};
use ruya_gamedata::jobs::{self, Change};
use ruya_gamedata::layout;
use ruya_gamedata::locations::{self, MediaDrives, News};
use ruya_gamedata::marks::{follow_owner, PLATFORM_NAME};
use ruya_gamedata::open;
use ruya_gamedata::pending;
use ruya_gamedata::scan::Scans;
use ruya_gamedata::settings::{SettingsFile, SettingsStore};
use ruya_gamedata::worker::Worker;
use ruya_gamedata::{devices, volume};
use ruya_systems::{Systems, SYSTEMS_FILE};
use zbus::object_server::SignalEmitter;

const USAGE: &str =
    "usage: ruya-gamedata [--session]\n\
     Serves org.ruyaos.GameData1 on the system bus; --session: on the session bus, for development.";

fn main() {
    let session = session_or_end(USAGE);
    if let Err(err) = run(session) {
        eprintln!("ruya-gamedata: fatal: {err}");
        std::process::exit(1);
    }
}

fn path_from(var: &str, default: &str) -> PathBuf {
    std::env::var_os(var).map_or_else(|| PathBuf::from(default), PathBuf::from)
}

/// The collection's namespace (the read-only view and the StateDirectory) leads into the ROMs:
/// the process is made non-dumpable, so `/proc/<pid>/root` is closed to every peer without
/// CAP_SYS_PTRACE, a peer that takes this uid included (as ruya-profiles, ADR-049; the private
/// state of `image/security-baseline.json`).
#[cfg(target_os = "linux")]
fn close_to_peers() -> Result<(), Box<dyn Error>> {
    use rustix::process::{set_dumpable_behavior, DumpableBehavior};
    set_dumpable_behavior(DumpableBehavior::NotDumpable)
        .map_err(|e| format!("PR_SET_DUMPABLE: {e}"))?;
    Ok(())
}

#[cfg(not(target_os = "linux"))]
fn close_to_peers() -> Result<(), Box<dyn Error>> {
    Ok(())
}

/// What an import left when the service stopped: the sets `pending.json` names (`pending::sweep`;
/// `index` only when it read cleanly) and the job folders in staging (`pending::sweep_staging`). A
/// folder that is not there (a development machine) is skipped without a word. What the sweep says of the
/// index and of what it left (`pending::Swept`).
fn sweep(folders: &Folders, stage: &Path, index: Option<&Index>) -> pending::Swept {
    let (state, collection) = (&folders.state, &folders.collection);
    let swept = match (CollectionDir::open(collection), StateDir::open(state)) {
        (Ok(mut fs), Ok(mut store)) => {
            let swept = pending::sweep(&mut fs, &mut store, index);
            if swept.named > 0 {
                eprintln!(
                    "ruya-gamedata: swept an interrupted import: {} planned sets, {} of them not in the index removed",
                    swept.named, swept.unlisted
                );
            }
            swept
        }
        (Err(e), _) | (_, Err(e)) if e.kind() != std::io::ErrorKind::NotFound => {
            eprintln!("ruya-gamedata: not swept: {e}");
            pending::Swept {
                in_doubt: true,
                ..Default::default()
            }
        }
        _ => pending::Swept::default(),
    };
    match ruya_fs::Dir::open(stage) {
        Ok(dir) => {
            let jobs = pending::sweep_staging(&dir);
            if !jobs.is_empty() {
                eprintln!(
                    "ruya-gamedata: {} interrupted import jobs' staging removed",
                    jobs.len()
                );
            }
        }
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
            eprintln!("ruya-gamedata: the staging folder is not swept: {e}");
        }
        Err(_) => {}
    }
    swept
}

/// The art folder's stale files, removed at the start (`ArtStore::sweep`; `entries`, the index's
/// ids, only when it read cleanly).
fn sweep_art(art: &art::ArtStore, entries: Option<&HashSet<String>>) {
    let swept = art.sweep(entries);
    if swept != art::Swept::default() {
        eprintln!(
            "ruya-gamedata: art swept: {} stale files, {} files of no entry",
            swept.stale, swept.unlisted
        );
    }
}

/// The announcer of `JobChanged` on its own thread (`jobs::announcer` paces the changes).
fn announce_jobs(
    connection: &zbus::Connection,
    jobs: &ruya_gamedata::jobs::Jobs,
) -> Result<(), Box<dyn Error>> {
    let (tx, rx) = std::sync::mpsc::channel::<Change>();
    jobs.on_change(Box::new(move |change| {
        // The announcer ends only with the process: a send cannot fail but at exit.
        let _ = tx.send(change);
    }));
    let emitter = SignalEmitter::new(connection, OBJECT_PATH)?.into_owned();
    std::thread::Builder::new()
        .name("job-changes".into())
        .spawn(move || {
            jobs::announcer(rx, &|change| {
                futures_lite::future::block_on(GameDataIface::announce_job(&emitter, &change));
            })
        })?;
    Ok(())
}

/// Sends what a change of the drives changed (`GameDataIface::announce_locations`) from the thread
/// that looks for them or changes the sets on one (`Shared::tell`).
fn announce_locations(connection: &zbus::Connection, news: News) {
    match SignalEmitter::new(connection, OBJECT_PATH) {
        Ok(emitter) => {
            futures_lite::future::block_on(GameDataIface::announce_locations(&emitter, news))
        }
        Err(e) => eprintln!("ruya-gamedata: LocationsChanged not sent: {e}"),
    }
}

/// The thread that looks for the locations' drives (`locations::run`, ADR-048 A42), each time
/// `shared` is asked to; it carries out what the plan in the folder `state` names on them, and in the
/// collection once an index that was in doubt is sure again.
fn look_for_locations(
    connection: &zbus::Connection,
    shared: std::sync::Arc<Shared>,
    drives: MediaDrives,
    state: &Path,
) -> Result<(), Box<dyn Error>> {
    let folders = CollectionDir::open(&drives.collection)
        .and_then(|fs| StateDir::open(state).map(|store| (fs, store)));
    let (mut fs, mut store) = match folders {
        Ok(folders) => folders,
        Err(e) => {
            // Without them there is no index, and so no location to look for.
            eprintln!("ruya-gamedata: no drive is looked for: the collection or its state does not open: {e}");
            return Ok(());
        }
    };
    let (ask, asked) = std::sync::mpsc::channel::<()>();
    shared.on_look(Box::new(move || {
        // The thread ends only with the process: a send cannot fail but at exit.
        let _ = ask.send(());
    }));
    let connection = connection.clone();
    shared.on_news(Box::new(move |news| announce_locations(&connection, news)));
    std::thread::Builder::new()
        .name("locations".into())
        .spawn(move || {
            let announce = |news| shared.tell(news);
            let retry_after = &locations::RETRY_AFTER;
            let left = (
                &mut fs as &mut dyn SetFolders,
                &mut store as &mut dyn StateStore,
            );
            locations::run(&asked, &shared, &drives, left, retry_after, &announce);
        })?;
    Ok(())
}

/// The follow of Devices1 on its own thread: whether a volume is importable, at the start and on
/// every change, `ImportAvailableChanged` when that changed; the held scan dropped when its
/// volume left (ADR-048 A16 point 7); the locations whose drive left away at once, and a look asked
/// for the others (A42); and `shared` told when the console is connected (A38).
fn follow_devices(
    connection: &zbus::Connection,
    shared: std::sync::Arc<Shared>,
    importable: std::sync::Arc<std::sync::atomic::AtomicBool>,
    scans: std::sync::Arc<Scans>,
    media: PathBuf,
) -> Result<(), Box<dyn Error>> {
    let emitter = SignalEmitter::new(connection, OBJECT_PATH)?.into_owned();
    let connection = connection.clone();
    std::thread::Builder::new()
        .name("devices".into())
        .spawn(move || {
            let volumes = devices::follow(&connection, |volumes| {
                scans.volumes(&volumes, &media, std::time::Instant::now());
                let available = volume::available(&volumes, &media);
                let changed =
                    importable.swap(available, std::sync::atomic::Ordering::SeqCst) != available;
                let left = shared
                    .change_presence(|presence| presence.see(&volumes, &media))
                    .unwrap_or_default();
                shared.look_again();
                let emitter = emitter.clone();
                async move {
                    if changed {
                        GameDataIface::announce_import_available(&emitter, available).await;
                    }
                    GameDataIface::announce_locations(&emitter, left).await;
                }
            });
            let connected = devices::follow_connected(&connection, || shared.wake_connected());
            futures_lite::future::block_on(futures_lite::future::zip(volumes, connected));
        })?;
    Ok(())
}

fn run(session: bool) -> Result<(), Box<dyn Error>> {
    close_to_peers()?;
    let instance = block_on(Instance::open(ruya_bus::bus(session)?, BUS_NAME))?;
    let systems = Systems::read(&path_from("RUYA_GAMEDATA_SYSTEMS", SYSTEMS_FILE))?;
    let state = path_from("RUYA_GAMEDATA_STATE", index::STATE_DIR);
    let (index, clean) = match Index::read(&state, &systems) {
        Ok((index, left_out)) => {
            for line in &left_out {
                eprintln!("ruya-gamedata: index: left out {line}");
            }
            eprintln!(
                "ruya-gamedata: {} systems, {} entries ({} left out)",
                systems.list().len(),
                index.len(),
                left_out.len()
            );
            (Ok(index), left_out.is_empty())
        }
        Err(why) => {
            eprintln!("ruya-gamedata: the index is not usable (it is left as it is): {why}");
            (Err(why), false)
        }
    };
    let state_folder = state.clone();
    let collection = path_from("RUYA_GAMEDATA_COLLECTION", layout::COLLECTION_DIR);
    let folders = Folders {
        collection: collection.clone(),
        state: state.clone(),
        art: path_from("RUYA_GAMEDATA_ART", art::ART_DIR),
        art_view: path_from("RUYA_GAMEDATA_ART_VIEW", art::ART_VIEW_DIR),
    };
    let swept = sweep(
        &folders,
        &path_from("RUYA_GAMEDATA_STAGE", fsio::STAGE_DIR),
        index.as_ref().ok().filter(|_| clean),
    );
    let entries: Option<HashSet<String>> = index
        .as_ref()
        .ok()
        .filter(|_| clean)
        .map(|index| index.all().iter().map(|e| e.id.clone()).collect());
    let opener = ViewOpener::new(&path_from("RUYA_GAMEDATA_VIEW", open::VIEW_DIR));
    let settings = SettingsStore::load(SettingsFile::in_state(&state));
    let free_bytes = Box::new(move || fsio::free_bytes(&collection));
    let places = ImportPlaces {
        media: path_from("RUYA_GAMEDATA_MEDIA", volume::MEDIA_DIR),
        stage: path_from("RUYA_GAMEDATA_STAGE", fsio::STAGE_DIR),
        socket: path_from("RUYA_GAMEDATA_ROMIMPORT", ruya_romimport_wire::wire::SOCKET),
    };
    let iface = GameDataIface::new(
        Collection::new(systems, index),
        opener,
        settings,
        free_bytes,
        folders,
    )
    .with_places(places);
    if swept.in_doubt {
        iface.shared().doubt_index();
    }
    if swept.again {
        // For the first look at the drives, which is asked for once Devices1 is followed.
        iface.shared().settle_inside_later();
    }
    sweep_art(&iface.art(), entries.as_ref());
    let covers = Covers::new(
        iface.shared(),
        iface.tables(),
        iface.settings(),
        iface.art(),
        iface.missed(),
    );
    let identifier = Identifier::new(
        iface.shared(),
        iface.tables(),
        iface.settings(),
        Helper::new(path_from(
            "RUYA_GAMEDATA_ROMFETCH",
            ruya_romfetch_wire::SOCKET,
        )),
    );
    let shared = iface.shared();
    let drives = iface.drives();
    let (jobs, importable, scans, media) = (
        iface.jobs(),
        iface.importable(),
        iface.scans(),
        iface.places().media.clone(),
    );

    let platforms = block_on(async {
        instance.serve_at(OBJECT_PATH, iface).await?;
        // Before the name is taken: nobody can mark a game before that, so no mark outlives who made it.
        let platforms = follow_owner(instance.connection(), PLATFORM_NAME).await;
        instance.take_name().await?;
        Ok::<_, ruya_bus::Error>(platforms)
    })?;
    if let Some(mut platforms) = platforms {
        let shared = shared.clone();
        std::thread::Builder::new()
            .name("marks".into())
            .spawn(move || {
                block_on(async {
                    while let Some(left) = platforms.next().await {
                        shared.marks().left(&left);
                    }
                });
            })?;
    }
    let connection = instance.connection();
    announce_jobs(connection, &jobs)?;
    look_for_locations(connection, shared.clone(), drives, &state_folder)?;
    follow_devices(connection, shared.clone(), importable, scans, media)?;
    let (wake, wakes) = std::sync::mpsc::channel::<Work>();
    shared.on_wake(Box::new(move |work| {
        // The thread ends only with the process: a send cannot fail but at exit.
        let _ = wake.send(work);
    }));
    let signals = connection.clone();
    std::thread::Builder::new()
        .name("identification".into())
        .spawn(move || {
            Worker::new(identifier, covers, wakes).run(&state, |ids| {
                match zbus::object_server::SignalEmitter::new(&signals, OBJECT_PATH) {
                    Ok(emitter) => {
                        futures_lite::future::block_on(GameDataIface::announce(&emitter, ids))
                    }
                    Err(e) => eprintln!("ruya-gamedata: EntriesChanged not sent: {e}"),
                }
            })
        })?;
    shared.wake_unidentified();
    shared.wake_art_all();
    Err(block_on(instance.lost()).into())
}
