//! ruya-store: serves org.ruyaos.Store1 on the system bus (root, over Flatpak: the `flatpak`
//! command for the listings, libflatpak for the transactions).
//! With `--session` (development) it serves on the session bus over a fake Flatpak with a few
//! apps.

use std::error::Error;
use std::path::PathBuf;
use std::sync::{mpsc, Arc};
use std::time::Duration;

use ruya_bus::notify::Notifier;
use ruya_store::dbus::{
    forward, spawn_start, spawn_ticker, DynFlatpak, StoreIface, BUS_NAME, OBJECT_PATH,
};
use ruya_store::flatpak::FakeFlatpak;
use ruya_store::service::Store;
use ruya_systems::{Systems, SYSTEMS_FILE};

/// How long the service manager waits for the installed apps' floors at most: a Flatpak that hangs
/// must not keep the console from starting (`ruya-compositor` is ordered after this service).
const FLOORS_WAIT: Duration = Duration::from_secs(30);

fn main() {
    if let Err(err) = run() {
        eprintln!("ruya-store: fatal: {err}");
        std::process::exit(1);
    }
}

const DEMO_APPSTREAM: &str = r#"<components origin="ruyaos">
  <component type="desktop-application"><id>org.ruyaos.Racer</id><name>Turbo Racer</name>
    <summary>Race on a closed course</summary>
    <recommends><control>gamepad</control></recommends></component>
  <component type="desktop-application"><id>org.ruyaos.Puzzle</id><name>Block Puzzle</name>
    <summary>Fit the falling blocks</summary></component>
</components>"#;

fn flatpak(session: bool) -> DynFlatpak {
    #[cfg(target_os = "linux")]
    if !session {
        return Box::new(ruya_store::flatpak_cli::FlatpakCli::system());
    }
    let _ = session;
    Box::new(
        FakeFlatpak::default()
            .with_remote("ruyaos", "RuyaOS", true)
            .with_app("ruyaos", "org.ruyaos.Racer", 40_000_000)
            .with_app("ruyaos", "org.ruyaos.Puzzle", 8_000_000)
            .with_appstream("ruyaos", DEMO_APPSTREAM)
            .with_transfer(
                40_000_000,
                &[(20, 8_000_000), (60, 24_000_000), (100, 40_000_000)],
            ),
    )
}

/// `RUYA_STORE_JOBS_FILE`, else `jobs` in `$STATE_DIRECTORY` (systemd's StateDirectory=, the first
/// of a colon-separated list), else none: the job table is then kept in memory only.
fn jobs_file() -> Option<PathBuf> {
    if let Some(path) = std::env::var_os("RUYA_STORE_JOBS_FILE") {
        return Some(PathBuf::from(path));
    }
    let dirs = std::env::var_os("STATE_DIRECTORY")?;
    let dir = std::env::split_paths(&dirs).next()?;
    Some(dir.join("jobs"))
}

/// This boot's id ("" where there is none): a job paused in another boot lost its fetched objects.
fn boot_id() -> String {
    std::fs::read_to_string("/proc/sys/kernel/random/boot_id")
        .map(|id| id.trim().to_owned())
        .unwrap_or_default()
}

/// The image's version ("" where there is none): the updates another version refused are offered again.
fn console_version() -> String {
    std::fs::read_to_string("/usr/lib/ruyaos/version")
        .map(|version| version.trim().to_owned())
        .unwrap_or_default()
}

/// The systems (the one systems file, `RUYA_STORE_SYSTEMS` overrides its path), read once. Without
/// a readable file (logged) no app's `systems` names one: the Store's filter by system finds none.
fn systems() -> Option<Systems> {
    let path = std::env::var_os("RUYA_STORE_SYSTEMS")
        .map_or_else(|| PathBuf::from(SYSTEMS_FILE), PathBuf::from);
    Systems::read(&path)
        .map_err(|err| eprintln!("ruya-store: no systems ({err}): no app names a system it plays"))
        .ok()
}

/// `READY=1` once the installed apps' floors are written, or after `FLOORS_WAIT`: ruya-session is
/// ordered after this service, so the first app the console starts finds today's floor. On its own
/// thread, and after the bus name is taken: calls are answered meanwhile.
fn report_ready(floors: mpsc::Receiver<()>) {
    std::thread::spawn(move || {
        if floors.recv_timeout(FLOORS_WAIT).is_err() {
            eprintln!("ruya-store: the apps' sandbox floors are not done: ready without them");
        }
        Notifier::from_env().send("READY=1");
    });
}

fn run() -> Result<(), Box<dyn Error>> {
    let session = std::env::args().any(|a| a == "--session");
    let store = match jobs_file() {
        Some(path) => Store::with_jobs_file(flatpak(session), path),
        None => Store::new(flatpak(session)),
    };
    let store: Arc<Store<DynFlatpak>> = Arc::new(
        store
            .with_systems(systems())
            .with_boot(&boot_id())
            .with_console(&console_version()),
    );
    let (events, receiver) = async_channel::unbounded();
    spawn_ticker(store.clone(), events.clone());
    // The first read of the catalogue can take a while (remotes are asked over the network):
    // the name is taken first and clients are told when the lists are ready. A failing flatpak
    // leaves an empty store, not a dead service.
    let (floors_done, floors) = mpsc::channel();
    spawn_start(store.clone(), events.clone(), move || {
        let _ = floors_done.send(());
    });

    futures_lite::future::block_on(async {
        let builder = if session {
            zbus::connection::Builder::session()?
        } else {
            zbus::connection::Builder::system()?
        };
        let connection = builder
            .name(BUS_NAME)?
            .serve_at(OBJECT_PATH, StoreIface::new(store, events, session))?
            .build()
            .await?;
        report_ready(floors);
        forward(connection, receiver).await;
        Ok::<(), Box<dyn Error>>(())
    })
}
