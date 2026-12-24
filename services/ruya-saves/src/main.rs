//! ruya-saves: serves org.ruyaos.Saves1 on the system bus (ADR-067), as its own user. The bus starts it on a call; it
//! ends when the profile it holds signs out, so that nothing of one profile is in the memory of the
//! next one's. With `--session` (development) it serves on the session bus and refuses no caller.

use std::error::Error;

use futures_lite::future::{block_on, or};
use ruya_ids::{entry_id_from, ENTRY_ID_BYTES};
use ruya_saves::dbus::{SavesIface, BUS_NAME, OBJECT_PATH};
use ruya_saves::service::Saves;

fn main() {
    if let Err(err) = run() {
        eprintln!("ruya-saves: fatal: {err}");
        std::process::exit(1);
    }
}

fn run() -> Result<(), Box<dyn Error>> {
    let session = std::env::args().any(|a| a == "--session");
    // A run's id is this process's alone: a result for the one before it is nobody's.
    let mut seed = [0; ENTRY_ID_BYTES];
    getrandom::getrandom(&mut seed).map_err(|e| e.to_string())?;
    let iface = SavesIface::new(Saves::new(entry_id_from(seed)), session);
    let shared = iface.shared();
    let stopped = iface.shared();
    // Before the bus starts its threads.
    ruya_bus::stop::on_stop(move || stopped.stop())?;
    let connection = ruya_bus::serve(session, BUS_NAME, OBJECT_PATH, iface)?;
    block_on(async {
        let leave = async {
            shared.wait_to_leave().await;
            Ok(())
        };
        or(leave, shared.keep_time(&connection)).await?;
        eprintln!("ruya-saves: ends");
        shared.leave(connection).await?;
        Ok(())
    })
}
