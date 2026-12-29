//! `org.ruyaos.Platform1.Players` on D-Bus: a thin adapter over the pure core (`players.rs`). The
//! seats come from `input1.rs`.

use std::sync::Arc;
use std::time::Instant;

use async_executor::Executor;
use zbus::message::Header;
use zbus::object_server::{ResponseDispatchNotifier, SignalEmitter};
use zbus::{interface, Connection};
use zbus::{OwnedVariant, Variant};

use crate::dbus::{after_reply, answered, as_app, Shared, OBJECT_PATH};
use crate::door::with;
use crate::players::{self, Player};
use crate::roms_dbus::{unicast, Dict};

/// The Player record of Platform1.xml. Nobody shares who they are yet (RUY-2363).
pub fn player_record(player: &Player) -> Dict {
    let entries = [
        ("slot", Variant::from(player.slot)),
        ("away", Variant::from(player.away)),
        ("color", Variant::from(player.color)),
        ("name", Variant::from(player.name())),
        ("shared", Variant::from(false)),
        ("id", Variant::from("")),
        ("avatar", Variant::from("")),
    ];
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedVariant::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

pub struct PlayersIface {
    core: Shared,
    after: Arc<Executor<'static>>,
}

impl PlayersIface {
    /// `after` runs what follows a reply.
    pub fn new(core: Shared, after: Arc<Executor<'static>>) -> PlayersIface {
        PlayersIface { core, after }
    }
}

#[interface(name = "org.ruyaos.Platform1.Players")]
impl PlayersIface {
    async fn get_players(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, ResponseDispatchNotifier<Vec<Dict>>) {
        let answer = as_app(&self.core, &header, conn, Err, |door, caller| {
            players::get(door, caller, Instant::now()).map(|p| (caller.name.to_owned(), p))
        })
        .await;
        let follows = answer.as_ref().ok().map(|(name, _)| name.clone());
        let (status, records) =
            answered(answer.map(|(_, players)| players.iter().map(player_record).collect()));
        let (core, conn) = (self.core.clone(), conn.clone());
        let records = after_reply(&self.after, records, async move {
            if let Some(name) = follows {
                with(&core, |door| players::replied(door, &name));
                send_players_changed(&core, &conn).await;
            }
        });
        (status, records)
    }

    #[zbus(signal)]
    async fn players_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

/// Sends the PlayersChanged the core queued, each to its one connection.
pub async fn send_players_changed(core: &Shared, conn: &Connection) {
    let names = with(core, players::drain).unwrap_or_default();
    let Ok(emitter) = SignalEmitter::new(conn, OBJECT_PATH) else {
        return;
    };
    for (name, to) in unicast(&emitter, &names) {
        if let Err(err) = PlayersIface::players_changed(&to).await {
            eprintln!("ruya-platform: PlayersChanged not sent to {name}: {err}");
        }
    }
}
