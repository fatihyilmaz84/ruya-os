//! Following another service's signals on the bus, for the manager doors (`roms_manage_dbus.rs`,
//! `saves_manage_dbus.rs`): what a service announces and each new owner of its name, in one channel. The
//! rule of the signals is built by the caller, where `scripts/lint-bus-policies.ps1` finds its sender.

use std::time::Instant;

use async_channel::{Receiver, RecvError, Sender};
use futures_lite::StreamExt;
use zbus::{Connection, MatchRule, Message, MessageStream};

/// Reads what the service `name` announces into `to`, for as long as the bus is up: each of its `signals` that
/// `read` takes, and `restarted` for each new owner of its name. Both matches are set up before anything is read,
/// so nothing between them is missed. The name is matched, never called: this starts no service.
pub(crate) async fn watch<T>(
    connection: &Connection,
    name: &'static str,
    signals: zbus::Result<MatchRule<'static>>,
    read: impl Fn(&Message) -> Option<T>,
    restarted: impl Fn() -> T,
    to: Sender<T>,
) {
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .and_then(|b| b.member("NameOwnerChanged"))
        .and_then(|b| b.arg(0, name))
        .map(|b| b.build());
    let owner = stream(connection, owner).await;
    let signals = stream(connection, signals).await;
    let new_owner = async {
        let mut stream = match owner {
            Ok(stream) => stream,
            Err(err) => {
                return eprintln!(
                    "ruya-platform: cannot follow {name}'s restarts, the manager apps are not told: {err}"
                )
            }
        };
        while let Some(msg) = stream.next().await {
            if msg.is_ok_and(|m| has_new_owner(&m)) && to.send(restarted()).await.is_err() {
                return;
            }
        }
    };
    let announced = async {
        let mut stream = match signals {
            Ok(stream) => stream,
            Err(err) => {
                return eprintln!(
                    "ruya-platform: cannot follow {name}'s signals, the manager apps are not told: {err}"
                )
            }
        };
        while let Some(msg) = stream.next().await {
            let Some(announced) = msg.ok().as_ref().and_then(&read) else {
                continue;
            };
            if to.send(announced).await.is_err() {
                return;
            }
        }
    };
    futures_lite::future::zip(new_owner, announced).await;
}

async fn stream(
    connection: &Connection,
    rule: zbus::Result<MatchRule<'static>>,
) -> zbus::Result<MessageStream> {
    MessageStream::for_match_rule(rule?, connection, None).await
}

/// Is `msg` a NameOwnerChanged that gives the name an owner (not one that only takes it away)?
fn has_new_owner(msg: &Message) -> bool {
    let body = msg.body();
    let owners = body.deserialize::<(String, String, String)>();
    owners.is_ok_and(|(_, _, new)| !new.is_empty())
}

/// The next announcement, or `None` once `due` has come: a change that was held back may go out.
pub(crate) async fn next<T>(
    announced: &Receiver<T>,
    due: Option<Instant>,
) -> Result<Option<T>, RecvError> {
    futures_lite::future::or(async { announced.recv().await.map(Some) }, async {
        match due {
            Some(at) => {
                async_io::Timer::at(at).await;
                Ok(None)
            }
            None => std::future::pending().await,
        }
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    fn owner_changed(old: &str, new: &str) -> Message {
        Message::signal(
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "NameOwnerChanged",
        )
        .expect("a message")
        .build(&("org.ruyaos.Saves1", old, new))
        .expect("built")
    }

    /// A service that leaves the bus says nothing: only the one that comes has something new to tell.
    #[test]
    fn only_a_new_owner_is_a_restart() {
        assert!(has_new_owner(&owner_changed("", ":1.5")));
        assert!(has_new_owner(&owner_changed(":1.4", ":1.5")));
        assert!(!has_new_owner(&owner_changed(":1.5", "")));
    }
}
