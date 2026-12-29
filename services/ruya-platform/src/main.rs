//! ruya-platform: serves org.ruyaos.Platform1 on the system bus, as its own user ruya-platform
//! (ADR-047), with the player's permissions in one file per profile that only that user reads,
//! under /var/lib/ruyaos/platform/profiles. With
//! `--session` (development) it serves on the session bus, keeps its files in the temporary
//! directory and does not check who calls Manage. `RUYA_PLATFORM_DIR` overrides the directory and
//! `RUYA_PLATFORM_SYSTEMS` the systems file (`/usr/share/ruyaos/systems.toml`) that decides which
//! `roms.<system>` keys exist, `RUYA_PLATFORM_MANAGER_APPS` the admission list of the manager
//! doors (`/usr/share/ruyaos/platform/manager-apps`) and `RUYA_LOOKS_FILE` the catalogue with the
//! players' colours (`/usr/share/ruyaos/looks/looks.toml`). The image's installation
//! (`/usr/lib/ruyaos/flatpak`) and its reserved refs (`/usr/share/ruyaos/flatpak/reserved-refs`),
//! which a manager app's extensions are compared with, are read once at start; unreadable, the
//! manager door admits nobody.
//! Off Linux nobody can be identified, so every app call is refused.
//!
//! `ruya-platform --check-instance` serves nothing: it reads a `.flatpak-info` on standard input
//! (at most `ruya_keyfile::MAX_BYTES`), prints each `[Instance]` key the manager door's admission
//! reads and the door's own verdict on them against the image's installation and reserved refs
//! (`manager::check_instance`; the launch record is not asked) and exits 0 when they pass, 1 when not (vm-platform-check.sh imageinst, ADR-048 A15
//! amendment l.5).

// The feature lets a caller be found by its pid (`identity::Procfs::open_pidfd`), for the developer
// mock alone. The image builds every program of the workspace in release, so it cannot turn it on.
#[cfg(all(feature = "dev-mock", not(debug_assertions)))]
compile_error!("ruya-platform is never released with the feature dev-mock (RUY-2460)");

use std::error::Error;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_executor::Executor;
use futures_lite::future::block_on;
use ruya_bus::args::{Mode, Start, Usage};
use ruya_bus::Instance;
use ruya_flatpak::reserved::{ImageExtensions, RESERVED_REFS};
use ruya_flatpak::IMAGE_ROOT;
use ruya_looks::{Looks, LOOKS_FILE};
use ruya_platform::dbus::{
    watch_names, watch_profiles, Checks, LifecycleIface, ManageIface, Shared, BUS_NAME,
    OBJECT_PATH, PROFILES_FIRST_WAIT,
};
use ruya_platform::held;
use ruya_platform::identity::{Procfs, Users};
use ruya_platform::input1::follow_input;
use ruya_platform::library1::{app_list, follow_library, LibraryClient};
use ruya_platform::manager::{check_instance, ManagerApps, MANAGER_APPS_FILE};
use ruya_platform::players;
use ruya_platform::players_dbus::PlayersIface;
use ruya_platform::procfs::SystemUsers;
use ruya_platform::registry::Registry;
use ruya_platform::roms_dbus::{watch_requests, GameDataClient, RomsIface};
use ruya_platform::roms_manage_dbus::{follow_gamedata, watch_gamedata, RomsManageIface};
use ruya_platform::saves_manage_dbus::{follow_saves, watch_saves, SavesClient, SavesManageIface};
use ruya_platform::store::Store;
use ruya_platform::Platform;
use ruya_systems::{Systems, SYSTEMS_FILE};

const DEFAULT_DIR: &str = "/var/lib/ruyaos/platform";

/// The argument of `--check-instance`.
const CHECK_INSTANCE: &str = "--check-instance";

const USAGE: Usage = Usage {
    text: "usage: ruya-platform [--session | --check-instance]\n\
           Serves org.ruyaos.Platform1 on the system bus; --session: on the session bus, for development.\n\
           --check-instance: the manager door's verdict on a .flatpak-info on standard input.",
    modes: &[Mode::alone(CHECK_INSTANCE)],
};

fn main() {
    let session = match USAGE.read() {
        Start::Service { session } => session,
        Start::Mode { .. } => std::process::exit(run_check_instance()),
    };
    if let Err(err) = run(session) {
        eprintln!("ruya-platform: fatal: {err}");
        std::process::exit(1);
    }
}

/// `--check-instance`: the exit status (0 the keys pass, 1 they do not, 2 no input).
fn run_check_instance() -> i32 {
    use std::io::Read;
    let mut info = Vec::new();
    let limit = ruya_keyfile::MAX_BYTES as u64 + 1;
    if let Err(err) = std::io::stdin().take(limit).read_to_end(&mut info) {
        eprintln!("ruya-platform: {CHECK_INSTANCE}: standard input: {err}");
        return 2;
    }
    let image = read_image_extensions();
    let (report, admitted) = check_instance(&info, image.as_ref());
    print!("{report}");
    if admitted {
        0
    } else {
        1
    }
}

/// The image's installation and reserved refs, which a manager app's extensions are compared
/// with (ADR-048 A15 amendment (m).5). Unreadable: logged, `None`, and the manager door admits
/// nobody (fail closed).
fn read_image_extensions() -> Option<ImageExtensions> {
    ImageExtensions::read(Path::new(IMAGE_ROOT), Path::new(RESERVED_REFS))
        .map_err(|err| eprintln!("ruya-platform: the manager door admits nobody: {err}"))
        .ok()
}

fn readers() -> (Box<dyn Procfs>, Box<dyn Users>) {
    #[cfg(target_os = "linux")]
    return (
        Box::new(ruya_platform::procfs::HelperProcfs::default()),
        Box::new(SystemUsers),
    );
    #[cfg(not(target_os = "linux"))]
    return (
        Box::new(ruya_platform::procfs::NoProcfs),
        Box::new(SystemUsers),
    );
}

fn run(session: bool) -> Result<(), Box<dyn Error>> {
    let bus = ruya_bus::bus(session).method_timeout(Duration::from_secs(10));
    let instance = block_on(Instance::open(bus, BUS_NAME))?;
    let dir = std::env::var_os("RUYA_PLATFORM_DIR").map_or_else(
        || {
            if session {
                std::env::temp_dir().join("ruya-platform")
            } else {
                PathBuf::from(DEFAULT_DIR)
            }
        },
        PathBuf::from,
    );
    let store = Store::open(&dir)?;
    let registry = Registry::served()?;
    let (procfs, users) = readers();
    let mut platform = Platform::new(procfs, users, store, registry);
    // The systems file decides the `roms.<system>` keys. Unreadable: log it once and go on, those
    // keys are refused (fail closed) and nothing else needs the file.
    let systems_file = std::env::var_os("RUYA_PLATFORM_SYSTEMS")
        .map_or_else(|| PathBuf::from(SYSTEMS_FILE), PathBuf::from);
    match Systems::read(&systems_file) {
        Ok(systems) => platform = platform.with_systems(systems),
        Err(err) => eprintln!("ruya-platform: roms.<system> keys are refused: {err}"),
    }
    // The manager door admits the apps of its list. Unreadable or invalid: log it once, the door
    // admits nobody (fail closed).
    let manager_apps = std::env::var_os("RUYA_PLATFORM_MANAGER_APPS")
        .map_or_else(|| PathBuf::from(MANAGER_APPS_FILE), PathBuf::from);
    match ManagerApps::read(&manager_apps) {
        Ok(apps) => platform = platform.with_manager_apps(apps),
        Err(err) => eprintln!("ruya-platform: the manager door admits nobody: {err}"),
    }
    if let Some(image) = read_image_extensions() {
        platform = platform.with_image_extensions(image);
    }
    // The players' colours. Unreadable: log it once, every player is grey.
    let looks = std::env::var_os("RUYA_LOOKS_FILE")
        .map_or_else(|| PathBuf::from(LOOKS_FILE), PathBuf::from);
    match Looks::read(&looks) {
        Ok(looks) => players::set_looks(&mut platform, looks),
        Err(err) => eprintln!("ruya-platform: every player is shown in grey: {err}"),
    }
    let core: Shared = Arc::new(Mutex::new(platform));
    let checks = Checks {
        enforce: !session,
        shell_uid: ruya_users::uid_of(ruya_users::SHELL_USER),
    };
    if session {
        eprintln!("ruya-platform: --session: Manage callers are not checked");
    }
    eprintln!("ruya-platform: permissions in {}", dir.display());

    // What a door sends after a reply runs here, beside the watchers.
    let after = Arc::new(Executor::new());
    block_on(after.run(async {
        // GameData1 is called on this same connection, so the objects are served once it exists.
        let connection = instance.connection();
        let gd = Arc::new(GameDataClient::new(connection.clone()));
        let library = Arc::new(LibraryClient::new(connection.clone()));
        // The builds the stored permissions are compared with (ADR-064).
        let apps = Arc::new(app_list(connection.clone()));
        let (opened, wake) = async_channel::bounded(1);
        instance
            .serve_at(OBJECT_PATH, LifecycleIface::new(core.clone()))
            .await?;
        instance
            .serve_at(OBJECT_PATH, PlayersIface::new(core.clone(), after.clone()))
            .await?;
        instance
            .serve_at(
                OBJECT_PATH,
                ManageIface::new(
                    core.clone(),
                    checks,
                    gd.clone(),
                    apps.clone(),
                    after.clone(),
                ),
            )
            .await?;
        instance
            .serve_at(
                OBJECT_PATH,
                RomsIface::new(
                    core.clone(),
                    gd.clone(),
                    apps.clone(),
                    after.clone(),
                    opened.clone(),
                ),
            )
            .await?;
        // The manager door, open to the image's manager apps (RUY-1390): its forwarded
        // members go to GameData1 through the same client, and GameData1's signals reach the
        // admitted manager apps through its one follower (ADR-048 A12.2 point 5, RUY-1677).
        instance
            .serve_at(
                OBJECT_PATH,
                RomsManageIface::new(
                    core.clone(),
                    gd.clone(),
                    library.clone(),
                    after.clone(),
                    opened,
                ),
            )
            .await?;
        // The saves door, open to the image's Saves app, and its one follower of Saves1 (ADR-067 point 4, RUY-2208).
        let saves = Arc::new(SavesClient::new(connection.clone()));
        instance
            .serve_at(
                OBJECT_PATH,
                SavesManageIface::new(core.clone(), saves, library),
            )
            .await?;
        let (announce, announced) = async_channel::unbounded();
        after
            .spawn(watch_saves(connection.clone(), announce))
            .detach();
        after
            .spawn(follow_saves(connection.clone(), core.clone(), announced))
            .detach();
        let (announce, announced) = async_channel::unbounded();
        after
            .spawn(watch_gamedata(connection.clone(), announce))
            .detach();
        after
            .spawn(follow_gamedata(
                connection.clone(),
                core.clone(),
                gd.clone(),
                announced,
            ))
            .detach();
        // What GameData1 is told of the games that are open (RUY-2307).
        let (door, client) = (core.clone(), gd.clone());
        after
            .spawn(async move { held::run(&door, &*client).await })
            .detach();
        after
            .spawn(follow_library(connection.clone(), core.clone(), apps))
            .detach();
        // Who is seated (RUY-2362). Not waited for: until Input1 answers there is seat 1 alone.
        after
            .spawn(follow_input(connection.clone(), core.clone()))
            .detach();
        // The name is taken once the profiles are known (or PROFILES_FIRST_WAIT passed): its new
        // owner gets ruya-session's launch records at once, and each names a profile (RUY-1640).
        let (read, first_read) = async_channel::bounded(1);
        after
            .spawn(watch_names(connection.clone(), core.clone()))
            .detach();
        after
            .spawn(watch_profiles::<GameDataClient>(
                connection.clone(),
                core.clone(),
                read,
            ))
            .detach();
        let known = futures_lite::future::or(async { first_read.recv().await.is_ok() }, async {
            async_io::Timer::after(PROFILES_FIRST_WAIT).await;
            false
        })
        .await;
        if !known {
            eprintln!(
                "ruya-platform: Profiles1 did not answer in {} s: the name is taken without the profiles",
                PROFILES_FIRST_WAIT.as_secs()
            );
        }
        instance.take_name().await?;
        let requests = watch_requests(connection.clone(), core, gd, after.clone(), wake);
        Err(instance.until_lost(requests).await.into())
    }))
}
