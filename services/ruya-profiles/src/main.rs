//! ruya-profiles: serves org.ruyaos.Profiles1 on the system bus, as its own user `ruya-profiles`
//! with no capability (ADR-049). With `--session` (development) it serves on the session bus
//! instead and creates no Unix users. It never runs a program.

use std::error::Error;
use std::path::{Path, PathBuf};

use futures_lite::future::block_on;
use ruya_bus::args::session_or_end;
use ruya_bus::Instance;
use ruya_looks::{Looks, LOOKS_FILE};
use ruya_profiles::accounts::NoAccounts;
use ruya_profiles::dbus::{DynAccounts, ProfilesIface, BUS_NAME, OBJECT_PATH};
use ruya_profiles::service::ProfileService;
use ruya_profiles::store::{file_in, Store};

const USAGE: &str =
    "usage: ruya-profiles [--session]\n\
     Serves org.ruyaos.Profiles1 on the system bus; --session: on the session bus, for development.";

/// The state directory: the store is `profiles/profiles.toml` in it (`store::file_in`, RUY-1130).
const STATE_DIR: &str = "/var/lib/ruyaos";

fn main() {
    let session = session_or_end(USAGE);
    if let Err(err) = run(session) {
        eprintln!("ruya-profiles: fatal: {err}");
        std::process::exit(1);
    }
}

fn system_accounts(session: bool) -> DynAccounts {
    #[cfg(target_os = "linux")]
    if !session {
        return Box::new(ruya_profiles::accounts::HelperAccounts::default());
    }
    let _ = session;
    Box::new(NoAccounts)
}

/// The image's catalogue of avatars and colours; RUYA_LOOKS_FILE (development) names another. Without
/// one everybody still signs in: nothing can be chosen, and what is stored stays as it is.
fn looks() -> Looks {
    let path = std::env::var_os("RUYA_LOOKS_FILE").unwrap_or_else(|| LOOKS_FILE.into());
    Looks::read(Path::new(&path)).unwrap_or_else(|err| {
        eprintln!("ruya-profiles: no avatars or colours to choose from: {err}");
        Looks::default()
    })
}

fn run(session: bool) -> Result<(), Box<dyn Error>> {
    // Before the store is read: no peer reaches it through /proc/<pid>/root (RUY-1130).
    ruya_profiles::process::refuse_peer_access()?;
    let instance = block_on(Instance::open(ruya_bus::bus(session), BUS_NAME))?;
    // RUYA_PROFILES_FILE (development) names the store file itself. In the image the directory is
    // the unit's StateDirectory, owned by ruya-profiles; a store this user cannot read (an older
    // image wrote it as root) stops the service (`Store::open`): it never starts empty.
    let path = match std::env::var_os("RUYA_PROFILES_FILE") {
        Some(file) => PathBuf::from(file),
        None => file_in(Path::new(STATE_DIR)),
    };
    let store = Store::open(path)?;
    eprintln!(
        "ruya-profiles: {} profile(s) from {}",
        store.profiles().len(),
        store.path().display()
    );
    let iface = ProfilesIface::new(ProfileService::new(
        store,
        system_accounts(session),
        looks(),
    ));

    block_on(async {
        instance.serve_at(OBJECT_PATH, iface).await?;
        instance.take_name().await?;
        Err(instance.lost().await.into())
    })
}
