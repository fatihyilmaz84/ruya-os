//! The service's client of Devices1.Storage (RUY-1384): `ListVolumes` as a plain method call (no
//! proxy, so no property is ever read: the allow-list of `image/security-baseline.json`
//! `method_callers` holds this one method), and the follow of its `VolumesChanged` and of the
//! name's owner; and the follow of Devices1.Network's `Connected`, which has no arguments
//! ([`follow_connected`], ADR-048 A38, RUY-2196). These two signals are all this service may
//! receive of Devices1 (`signal_followers`). Devices1 is a user unit of ruya-shell that starts after this service, and may
//! restart: while it has no owner nothing is importable (fail closed). What a volume is and whether
//! it may be read is `volume.rs`'s.

use std::collections::HashMap;
use std::future::Future;

use futures_lite::StreamExt as _;
use zbus::zvariant::OwnedValue;
use zbus::{Connection, MatchRule, MessageStream};

use crate::volume::{self, Volume};

/// Devices1's bus name.
pub const DEVICES_NAME: &str = "org.ruyaos.Devices1";
/// Its object.
pub const DEVICES_PATH: &str = "/org/ruyaos/Devices1";
/// The interface of its volumes.
pub const STORAGE_INTERFACE: &str = "org.ruyaos.Devices1.Storage";
/// The signal of its volumes.
pub const VOLUMES_CHANGED: &str = "VolumesChanged";
/// The interface of the network.
pub const NETWORK_INTERFACE: &str = "org.ruyaos.Devices1.Network";
/// The signal that the console is connected.
pub const CONNECTED: &str = "Connected";

/// Devices1's volumes (`ListVolumes`), or why not (no owner, a bus error, an answer of another
/// type).
pub async fn list_volumes(connection: &Connection) -> Result<Vec<Volume>, String> {
    let reply = connection
        .call_method(
            Some(DEVICES_NAME),
            DEVICES_PATH,
            Some(STORAGE_INTERFACE),
            "ListVolumes",
            &(),
        )
        .await
        .map_err(|e| e.to_string())?;
    let records: Vec<HashMap<String, OwnedValue>> =
        reply.body().deserialize().map_err(|e| e.to_string())?;
    Ok(volume::volumes_of(&records))
}

/// Devices1's volumes now; none when it cannot be asked (fail closed: nothing is importable and a
/// held scan is dropped).
pub async fn volumes_now(connection: &Connection) -> Vec<Volume> {
    list_volumes(connection).await.unwrap_or_default()
}

/// The bus's word on each change of the owner of `name`: (name, old, new).
pub(crate) async fn owner_changes(
    connection: &Connection,
    name: &'static str,
) -> zbus::Result<MessageStream> {
    let rule = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")?
        .member("NameOwnerChanged")?
        .arg(0, name)?
        .build();
    MessageStream::for_match_rule(rule, connection, None).await
}

/// Devices1's signal `member` of `interface`.
async fn signals(
    connection: &Connection,
    interface: &'static str,
    member: &'static str,
) -> zbus::Result<MessageStream> {
    let rule = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(DEVICES_NAME)?
        .path(DEVICES_PATH)?
        .interface(interface)?
        .member(member)?
        .build();
    MessageStream::for_match_rule(rule, connection, None).await
}

/// Call `connected` each time Devices1 says that the console is connected. A signal that is lost
/// costs time only: the waiting try has its own timer. Runs as long as the connection does.
pub async fn follow_connected(connection: &Connection, connected: impl Fn()) {
    let mut stream = match signals(connection, NETWORK_INTERFACE, CONNECTED).await {
        Ok(stream) => stream,
        Err(e) => {
            return eprintln!(
                "ruya-gamedata: cannot follow Devices1's Connected, the box art is tried again by its timer only: {e}"
            );
        }
    };
    while let Some(message) = stream.next().await {
        if message.is_ok() {
            connected();
        }
    }
}

/// Follow Devices1: `changed` is called (and awaited) with its volumes at the start, on every
/// `VolumesChanged` and whenever the name gets a new owner or loses it (none: no volume). The
/// caller makes of them whether a volume is importable (`volume::available`) and whether the
/// held scan's volume is still there (`Scans::volumes`). Runs as long as the connection does.
pub async fn follow<F: Future<Output = ()>>(
    connection: &Connection,
    changed: impl Fn(Vec<Volume>) -> F,
) {
    let owner = owner_changes(connection, DEVICES_NAME).await;
    let volumes = signals(connection, STORAGE_INTERFACE, VOLUMES_CHANGED).await;
    changed(volumes_now(connection).await).await;
    let new_owner = async {
        let mut stream = match owner {
            Ok(stream) => stream,
            Err(e) => {
                return eprintln!("ruya-gamedata: cannot follow Devices1's restarts: {e}");
            }
        };
        while let Some(message) = stream.next().await {
            let gone = message.ok().and_then(|m| {
                m.body()
                    .deserialize::<(String, String, String)>()
                    .ok()
                    .map(|(_, _, new)| new.is_empty())
            });
            match gone {
                Some(true) => changed(Vec::new()).await,
                Some(false) => changed(volumes_now(connection).await).await,
                None => {}
            }
        }
    };
    let volumes_changed = async {
        let mut stream = match volumes {
            Ok(stream) => stream,
            Err(e) => {
                return eprintln!(
                    "ruya-gamedata: cannot follow Devices1's VolumesChanged, ImportAvailable stays as it was read: {e}"
                );
            }
        };
        while let Some(message) = stream.next().await {
            if message.is_ok() {
                changed(volumes_now(connection).await).await;
            }
        }
    };
    futures_lite::future::zip(new_owner, volumes_changed).await;
}
