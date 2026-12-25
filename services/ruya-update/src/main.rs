//! ruya-update: serves org.ruyaos.Update1 on the system bus (root, over the `bootc` command).
//! With `--session` (development) it serves on the session bus over a fake host with one newer
//! image waiting.

use std::error::Error;
use std::path::PathBuf;
use std::sync::Arc;

use futures_lite::future::block_on;
use ruya_bus::args::session_or_end;
use ruya_bus::Instance;
use ruya_update::bootc::{Bootc, BootcCli, Deployment, FakeBootc, HostStatus};
use ruya_update::dbus::{forward, DynBootc, UpdateIface, BUS_NAME, OBJECT_PATH};
use ruya_update::schedule::{LogReboot, Reboot, SystemClock, SystemctlReboot, TICK_SECS};
use ruya_update::service::Update;

const USAGE: &str = "usage: ruya-update [--session]\n\
     Serves org.ruyaos.Update1 on the system bus; --session: on the session bus, for development.";

fn main() {
    let session = session_or_end(USAGE);
    if let Err(err) = run(session) {
        eprintln!("ruya-update: fatal: {err}");
        std::process::exit(1);
    }
}

fn dep(tag: &str, version: &str, digest: &str) -> Deployment {
    Deployment {
        image: format!("registry.example/ruyaos:{tag}"),
        version: version.to_owned(),
        digest: digest.to_owned(),
    }
}

fn bootc(session: bool) -> DynBootc {
    if !session {
        return Box::new(BootcCli);
    }
    let b: Box<dyn Bootc> = Box::new(FakeBootc::new(HostStatus {
        tracked: "registry.example/ruyaos:stable".to_owned(),
        booted: Some(dep("stable", "0.0.18", "sha256:a")),
        staged: None,
        rollback: Some(dep("stable", "0.0.17", "sha256:z")),
        rollback_queued: false,
        cached_update: Some(dep("stable", "0.0.19", "sha256:b")),
    }));
    b
}

/// `bootc status` can be slow right after boot: the name is taken first and a client reading
/// earlier sees an empty record until the deployments are known. The same thread then runs
/// the schedule (daily check, restart at a quiet hour) once a minute.
fn keep_schedule(session: bool, update: Arc<Update<DynBootc>>, changes: async_channel::Sender<()>) {
    std::thread::spawn(move || {
        for attempt in 1..=5 {
            match update.refresh() {
                Ok(()) => break,
                Err(err) => {
                    eprintln!("ruya-update: reading bootc status failed ({attempt}/5): {err}");
                    std::thread::sleep(std::time::Duration::from_secs(5));
                }
            }
        }
        let _ = changes.send_blocking(());
        let reboot: Box<dyn Reboot> = if session {
            Box::new(LogReboot)
        } else {
            Box::new(SystemctlReboot)
        };
        loop {
            update.tick(&SystemClock, reboot.as_ref(), &mut || {
                let _ = changes.send_blocking(());
            });
            std::thread::sleep(std::time::Duration::from_secs(TICK_SECS));
        }
    });
}

fn run(session: bool) -> Result<(), Box<dyn Error>> {
    let instance = block_on(Instance::open(ruya_bus::bus(session)?, BUS_NAME))?;
    let dir = (!session).then(|| {
        PathBuf::from(
            std::env::var("RUYA_UPDATE_STATE").unwrap_or_else(|_| "/var/lib/ruya-update".into()),
        )
    });
    let update: Arc<Update<DynBootc>> = Arc::new(Update::new(bootc(session), dir));
    let (changes, receiver) = async_channel::unbounded();
    let iface = UpdateIface::new(update.clone(), changes.clone(), session);
    block_on(async {
        instance.serve_at(OBJECT_PATH, iface).await?;
        instance.take_name().await?;
        keep_schedule(session, update.clone(), changes);
        let signals = forward(instance.connection().clone(), update, receiver);
        Err(instance.until_lost(signals).await.into())
    })
}
