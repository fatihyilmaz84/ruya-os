//! ruya-notifications: serves org.ruyaos.Notifications1 on the system bus, as root, with one
//! root-only file per profile under /var/lib/ruyaos/notifications (the unit's StateDirectory).
//! With `--session` (development) it serves on the session bus, keeps its files in the
//! temporary directory, lets every caller post and takes any well-formed profile id until a
//! Profiles1 answers there. `RUYA_NOTIFICATIONS_DIR` overrides the directory.

use std::error::Error;
use std::path::PathBuf;
use std::time::Duration;

use futures_lite::future::block_on;
use ruya_bus::args::session_or_end;
use ruya_bus::Instance;
use ruya_notifications::dbus::{
    follow_profiles_once, watch_profiles, DynStore, NotificationsIface, BUS_NAME, OBJECT_PATH,
};
use ruya_notifications::service::{Notifications, Profiles};
use ruya_notifications::store::FileStore;

const USAGE: &str =
    "usage: ruya-notifications [--session]\n\
     Serves org.ruyaos.Notifications1 on the system bus; --session: on the session bus, for development.";

const DEFAULT_DIR: &str = "/var/lib/ruyaos/notifications";

fn main() {
    let session = session_or_end(USAGE);
    if let Err(err) = run(session) {
        eprintln!("ruya-notifications: fatal: {err}");
        std::process::exit(1);
    }
}

fn run(session: bool) -> Result<(), Box<dyn Error>> {
    let bus = ruya_bus::bus(session)?.method_timeout(Duration::from_secs(10));
    let instance = block_on(Instance::open(bus, BUS_NAME))?;
    let dir = std::env::var_os("RUYA_NOTIFICATIONS_DIR").map_or_else(
        || {
            if session {
                std::env::temp_dir().join("ruya-notifications")
            } else {
                PathBuf::from(DEFAULT_DIR)
            }
        },
        PathBuf::from,
    );
    let store = FileStore::new(&dir);
    let loaded = store.load_all()?;
    eprintln!(
        "ruya-notifications: {} profile(s) from {}",
        loaded.len(),
        dir.display()
    );
    // Nothing is wiped and no Post is accepted before Profiles1 has said which profiles exist.
    let start = if session {
        Profiles::Any
    } else {
        Profiles::Unknown
    };
    let store: DynStore = Box::new(store);
    let iface = NotificationsIface::new(Notifications::new(store, loaded, start), session);

    block_on(async {
        instance.serve_at(OBJECT_PATH, iface).await?;
        // The profile list is read before the name is taken, so the shell's first Post can be
        // checked against it; if Profiles1 is not there yet the watcher keeps asking.
        let answering = follow_profiles_once(instance.connection()).await;
        instance.take_name().await?;
        let watch = watch_profiles(instance.connection().clone(), answering);
        Err(instance.until_lost(watch).await.into())
    })
}
