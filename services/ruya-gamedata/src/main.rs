//! ruya-gamedata: serves org.ruyaos.GameData1 on the system bus (ADR-048). With `--session`
//! (development) it serves on the session bus. Paths: the systems file `RUYA_GAMEDATA_SYSTEMS`
//! (else /usr/share/ruyaos/systems.toml), the index folder `RUYA_GAMEDATA_STATE` (else
//! /var/lib/ruyaos/gamedata), the read-only view `RUYA_GAMEDATA_VIEW` (else /run/ruya-gamedata/ro).
//! Without a valid systems file it does not start. It runs no program.

use std::error::Error;
use std::path::PathBuf;

use ruya_gamedata::collection::Collection;
use ruya_gamedata::dbus::{GameDataIface, BUS_NAME, OBJECT_PATH};
use ruya_gamedata::index::{self, Index};
use ruya_gamedata::open::{self, ViewOpener};
use ruya_gamedata::systems::{self, Systems};

fn main() {
    if let Err(err) = run() {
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

fn run() -> Result<(), Box<dyn Error>> {
    close_to_peers()?;
    let session = std::env::args().any(|a| a == "--session");
    let systems = Systems::read(&path_from("RUYA_GAMEDATA_SYSTEMS", systems::SYSTEMS_FILE))?;
    let state = path_from("RUYA_GAMEDATA_STATE", index::STATE_DIR);
    let index = match Index::read(&state, &systems) {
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
            Ok(index)
        }
        Err(why) => {
            eprintln!("ruya-gamedata: the index is not usable (it is left as it is): {why}");
            Err(why)
        }
    };
    let opener = ViewOpener::new(&path_from("RUYA_GAMEDATA_VIEW", open::VIEW_DIR));
    let iface = GameDataIface::new(Collection::new(systems, index), opener);

    futures_lite::future::block_on(async {
        let builder = if session {
            zbus::connection::Builder::session()?
        } else {
            zbus::connection::Builder::system()?
        };
        let _connection = builder
            .name(BUS_NAME)?
            .serve_at(OBJECT_PATH, iface)?
            .build()
            .await?;
        std::future::pending::<()>().await;
        Ok::<(), Box<dyn Error>>(())
    })
}
