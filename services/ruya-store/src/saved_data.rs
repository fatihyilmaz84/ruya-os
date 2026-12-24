//! "Also delete saved data" of an uninstall (08 section 4.1 "Removing data"): the app's folder and the older versions
//! of its saves go, in every profile's home. Without the switch nothing here does anything.
//!
//! The order counts. `Saves1.Forget` comes first: a run that makes a version of the app is stopped and waited for,
//! and none begins again. In each home the app's folder goes before its store: a run that Forget cannot reach (of a
//! profile that signed out a moment ago) looks at the app's files a second time before it keeps a version, and finds none.

use std::future::Future;
use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;

use ruya_bus::call::ask_within;
use ruya_flatpak::valid_app_id;
use ruya_saves_format::{APPS, STORES};

use crate::flatpak::Operation;

const SAVES_NAME: &str = "org.ruyaos.Saves1";
const SAVES_PATH: &str = "/org/ruyaos/Saves1";
/// How long `Forget` may take: it waits 10 s for a run, and may have to be started first.
const FORGET_LIMIT: Duration = Duration::from_secs(15);

/// A profile's home and whose it is.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Home {
    pub path: PathBuf,
    pub uid: u32,
    pub gid: u32,
}

/// The console around it.
pub trait Console {
    /// `Saves1.Forget(id)`: its status, or why there is none.
    fn forget(&self, id: &str) -> Result<String, String>;
    /// Every profile's home, signed in or not.
    fn homes(&self) -> Vec<Home>;
    /// Removes `path` and what is below it, as the owner of `home`: a link that a profile planted leads only to what
    /// that profile may delete anyway.
    fn remove(&self, path: &Path, home: &Home);
}

/// What is left to do after `op` is done. A `Forget` that fails is logged and stops nothing: the player was told that
/// the saves go.
pub fn finish(op: &Operation, console: &impl Console) {
    let Operation::Uninstall {
        id,
        delete_data: true,
    } = op
    else {
        return;
    };
    // It becomes the last part of a path that is removed.
    if !valid_app_id(id) {
        return eprintln!("ruya-store: the saved data of {id:?} stays: not an app id");
    }
    match console.forget(id).as_deref() {
        Ok("ok") => {}
        Ok(status) => eprintln!("ruya-store: Forget of {id}: {status}; its saved data goes anyway"),
        Err(err) => eprintln!("ruya-store: Forget of {id}: {err}; its saved data goes anyway"),
    }
    for home in console.homes() {
        let store = home.path.join(STORES).join(id);
        for path in [home.path.join(APPS).join(id), store.clone()] {
            if is_there(&path) {
                console.remove(&path, &home);
            }
        }
        // A run that Forget did not end can have written one more file while its store was being emptied. Without
        // the app's folder it writes no other, and none in a store that is gone.
        if is_there(&store) {
            console.remove(&store, &home);
        }
    }
}

/// Also what cannot be looked at: the removal then says why in the log.
fn is_there(path: &Path) -> bool {
    !matches!(path.symlink_metadata(), Err(e) if e.kind() == io::ErrorKind::NotFound)
}

/// `Saves1.Forget(id)` over the connection that `connect` makes, answered within [`FORGET_LIMIT`].
pub async fn forget(
    connect: impl Future<Output = zbus::Result<zbus::Connection>>,
    id: &str,
) -> Result<String, String> {
    let call = async {
        let (to, member) = (Some(SAVES_NAME), "Forget");
        let bus = connect.await?;
        let reply = bus.call_method(to, SAVES_PATH, to, member, &id).await?;
        reply.body().deserialize()
    };
    ask_within(FORGET_LIMIT, call).await
}
