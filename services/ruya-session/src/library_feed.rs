//! The Steam items of each profile, into Library1 (ADR-045, RUY-1056; ADR-065): the adapter of the pure
//! planner in `profile_scan.rs`. Linux and system mode only (the reader runs in a profile's
//! manager).
//!
//! Triggers arrive on one channel: `dbus::watch_active_profile` sends every change of the
//! signed-in profile, `dbus::forward` every end of an instance, `watch_library` here Library1's new
//! owners and its `ProfileScanWanted`, and each scan its own end. A scan runs on a thread of its own
//! (`spawner::profile_scan_command` through `bounded::run_capped`, then the put), so a slow reader or
//! library holds up nothing; its stdout goes unchanged to `PutProfileItems`, which checks it.

use std::time::Duration;

use async_channel::{Receiver, Sender};
use zbus::{Connection, MatchRule, MessageStream};

use crate::bounded::run_capped;
use crate::dbus::owner_rule;
use crate::profile_scan::{put_data, retried, Planner, Trigger, PUT_RETRIES};
use crate::runner_choice::{LIBRARY_IFACE, LIBRARY_NAME, LIBRARY_PATH};
use crate::spawner::profile_scan_command;
use ruya_bus::call::ask_within;

/// How long one reader may take: its unit's `RuntimeMaxSec` (20 s) and a little more.
const SCAN_LIMIT: Duration = Duration::from_secs(25);
/// The most output a reader may give: the 32 MiB a Library1 profile items document may have.
const MAX_DOCUMENT: usize = 32 * 1024 * 1024;
/// How long a call to Library1 may take (a put of a large document is decoded off its executor).
const CALL_LIMIT: Duration = Duration::from_secs(10);

/// Runs forever: follows Library1 and runs the readers the planner asks for. `triggers` is the
/// receiving end of the channel whose sender went to the watchers. Run it on a thread of its own: the
/// service's main executor stands still while a game is frozen (`systemctl`), and the scan of the
/// profile that signs in must not wait for that.
pub async fn feed_library(
    connection: Connection,
    triggers: Receiver<Trigger>,
    own: Sender<Trigger>,
) {
    futures_lite::future::zip(
        watch_library(connection.clone(), own.clone()),
        drive(connection, triggers, own),
    )
    .await;
}

async fn drive(connection: Connection, triggers: Receiver<Trigger>, own: Sender<Trigger>) {
    let mut planner = Planner::new();
    while let Ok(trigger) = triggers.recv().await {
        if let Trigger::Wanted(profile) = &trigger {
            if !planner.is_active(profile) {
                eprintln!(
                    "ruya-session: ProfileScanWanted for {profile:?}, which is not the active profile: ignored"
                );
            }
        }
        if let Some(profile) = planner.on(trigger) {
            start_scan(connection.clone(), profile, own.clone());
        }
    }
    eprintln!("ruya-session: the Steam reader's triggers are gone");
}

/// `Library1.PutProfileItems(profile, data)`: the reader's output unchanged, "" when it failed.
async fn put(connection: &Connection, profile: &str, data: &str) {
    let call = || async {
        let call = async {
            connection
                .call_method(
                    Some(LIBRARY_NAME),
                    LIBRARY_PATH,
                    Some(LIBRARY_IFACE),
                    "PutProfileItems",
                    &(profile, data),
                )
                .await?
                .body()
                .deserialize::<String>()
        };
        let answer = ask_within(CALL_LIMIT, call).await;
        answer.inspect_err(|why| {
            eprintln!("ruya-session: Library1 PutProfileItems for {profile}: {why}");
        })
    };
    let sleep = |wait| async move {
        async_io::Timer::after(wait).await;
    };
    match retried(&PUT_RETRIES, sleep, call).await {
        Ok(status) if status == "ok" => {
            let bytes = data.len();
            eprintln!("ruya-session: the Steam items of {profile} put ({bytes} bytes)")
        }
        Ok(status) => {
            eprintln!("ruya-session: Library1 PutProfileItems for {profile} answered {status:?}")
        }
        Err(_) => eprintln!("ruya-session: the Steam items of {profile} are not put"),
    }
}

/// The reader of `profile` and the put of its result, on a thread of its own; then `Trigger::Done`.
fn start_scan(connection: Connection, profile: String, own: Sender<Trigger>) {
    std::thread::spawn(move || {
        let data = put_data(scan(&profile));
        futures_lite::future::block_on(put(&connection, &profile, &data));
        let _ = own.send_blocking(Trigger::Done(profile));
    });
}

/// One reader run: its stdout when it exited 0, else `None` (logged).
fn scan(profile: &str) -> Option<String> {
    let args = match profile_scan_command(&ruya_ids::user_of(profile)) {
        Ok(args) => args,
        Err(err) => {
            eprintln!("ruya-session: no Steam reader for {profile}: {err}");
            return None;
        }
    };
    let started = std::time::Instant::now();
    let ran = run_capped(&args, SCAN_LIMIT, MAX_DOCUMENT)?;
    if ran.code != Some(0) {
        eprintln!(
            "ruya-session: the Steam reader of {profile} failed after {} ms ({:?})",
            started.elapsed().as_millis(),
            ran.code
        );
        return None;
    }
    eprintln!(
        "ruya-session: the Steam reader of {profile} took {} ms",
        started.elapsed().as_millis()
    );
    Some(ran.text())
}

/// Library1's new owners (`NameOwnerChanged`) and its `ProfileScanWanted`, as triggers.
async fn watch_library(connection: Connection, triggers: Sender<Trigger>) {
    let owner = owner_rule(LIBRARY_NAME);
    let wanted = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(LIBRARY_NAME)
        .and_then(|b| b.path(LIBRARY_PATH))
        .and_then(|b| b.interface(LIBRARY_IFACE))
        .and_then(|b| b.member("ProfileScanWanted"))
        .map(|b| b.build());
    let (Ok(owner), Ok(wanted)) = (owner, wanted) else {
        return eprintln!("ruya-session: cannot follow Library1");
    };
    let (owner, wanted) = match (
        MessageStream::for_match_rule(owner, &connection, None).await,
        MessageStream::for_match_rule(wanted, &connection, None).await,
    ) {
        (Ok(a), Ok(b)) => (a, b),
        (Err(err), _) | (_, Err(err)) => {
            return eprintln!("ruya-session: cannot follow Library1: {err}");
        }
    };
    let owners = futures_lite::StreamExt::filter_map(owner, |msg| {
        let (_, _, new): (String, String, String) = msg.ok()?.body().deserialize().ok()?;
        Some(Trigger::LibraryOwner(new))
    });
    let wants = futures_lite::StreamExt::filter_map(wanted, |msg| {
        let profile: String = msg.ok()?.body().deserialize().ok()?;
        Some(Trigger::Wanted(profile))
    });
    let mut stream = futures_lite::stream::or(owners, wants);
    while let Some(trigger) = futures_lite::StreamExt::next(&mut stream).await {
        if triggers.send(trigger).await.is_err() {
            return;
        }
    }
    eprintln!("ruya-session: the bus closed, Library1 is not followed");
}
