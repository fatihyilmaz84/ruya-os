//! ruya-saves: serves org.ruyaos.Saves1 on the system bus (ADR-067), as its own user. The bus starts it on a call; it
//! ends when the profile it holds signs out, so that nothing of one profile is in the memory of the
//! next one's. With `--session` (development) it serves on the session bus and refuses no caller.

use std::error::Error;

use futures_lite::future::{block_on, or};
use ruya_bus::args::session_or_end;
use ruya_bus::Instance;
use ruya_ids::{entry_id_from, ENTRY_ID_BYTES};
use ruya_saves::dbus::{SavesIface, BUS_NAME, OBJECT_PATH};
use ruya_saves::service::Saves;

const USAGE: &str = "usage: ruya-saves [--session]\n\
     Serves org.ruyaos.Saves1 on the system bus; --session: on the session bus, for development.";

fn main() {
    let session = session_or_end(USAGE);
    if let Err(err) = run(session) {
        eprintln!("ruya-saves: fatal: {err}");
        std::process::exit(1);
    }
}

fn run(session: bool) -> Result<(), Box<dyn Error>> {
    // A run's id is this process's alone: a result for the one before it is nobody's.
    let mut seed = [0; ENTRY_ID_BYTES];
    getrandom::getrandom(&mut seed).map_err(|e| e.to_string())?;
    let iface = SavesIface::new(Saves::new(entry_id_from(seed)), session);
    let shared = iface.shared();
    let stopped = iface.shared();
    // Before the bus starts its threads.
    ruya_bus::stop::on_stop(move || stopped.stop())?;
    block_on(async {
        let instance = Instance::open(ruya_bus::bus(session)?, BUS_NAME).await?;
        instance.serve_at(OBJECT_PATH, iface).await?;
        instance.take_name().await?;
        let leave = async {
            shared.wait_to_leave().await;
            Ok::<(), Box<dyn Error>>(())
        };
        let serve = async {
            shared.keep_time(instance.connection()).await?;
            Ok(())
        };
        let lost = async { Err(instance.lost().await.into()) };
        or(leave, or(serve, lost)).await?;
        eprintln!("ruya-saves: ends");
        shared.leave(instance.connection().clone()).await?;
        Ok(())
    })
}
