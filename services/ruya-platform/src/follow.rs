//! Following another service's signals on the bus, for the manager doors (`roms_manage_dbus.rs`,
//! `saves_manage_dbus.rs`): what a service announces and each new owner of its name, in one channel. The
//! rule of the signals is built by the caller, where `scripts/lint-bus-policies.ps1` finds its sender.

use std::time::Instant;

use async_channel::{Receiver, RecvError, Sender};
use futures_lite::{Stream, StreamExt};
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
    let owner = stream(connection, owner, &format!("{name}'s restarts")).await;
    let signals = stream(connection, signals, &format!("{name}'s signals")).await;
    futures_lite::future::zip(
        forward(owner, |msg| new_owner(msg).map(|()| restarted()), &to),
        forward(signals, read, &to),
    )
    .await;
}

/// The messages of `rule`; `None`, and the journal says that `what` is not followed, when the bus refuses it.
async fn stream(
    connection: &Connection,
    rule: zbus::Result<MatchRule<'static>>,
    what: &str,
) -> Option<MessageStream> {
    let stream = async { MessageStream::for_match_rule(rule?, connection, None).await };
    let refused = |err| {
        eprintln!("ruya-platform: cannot follow {what}, the manager apps are not told: {err}");
    };
    stream.await.map_err(refused).ok()
}

/// Sends what `read` takes of `stream`'s messages to `to`, until either ends.
async fn forward<T>(
    stream: Option<impl Stream<Item = zbus::Result<Message>> + Unpin>,
    read: impl Fn(&Message) -> Option<T>,
    to: &Sender<T>,
) {
    let Some(mut stream) = stream else {
        return;
    };
    while let Some(msg) = stream.next().await {
        let Some(announced) = msg.ok().as_ref().and_then(&read) else {
            continue;
        };
        if to.send(announced).await.is_err() {
            return;
        }
    }
}

/// `Some` when `msg` is a NameOwnerChanged that gives the name an owner; `None` when it only takes it away.
fn new_owner(msg: &Message) -> Option<()> {
    let body = msg.body();
    let (_, _, new) = body.deserialize::<(String, String, String)>().ok()?;
    (!new.is_empty()).then_some(())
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

    /// A service that leaves the bus says nothing: only the one that comes has something new to tell. What cannot be
    /// read ends nothing.
    #[test]
    fn only_a_new_owner_is_forwarded() {
        let messages = [
            Ok(owner_changed("", ":1.4")),
            Ok(owner_changed(":1.4", "")),
            Err(zbus::Error::InvalidReply),
            Ok(owner_changed("", ":1.5")),
            Ok(owner_changed(":1.5", ":1.6")),
        ];
        let (to, told) = async_channel::unbounded();
        let read = |msg: &Message| {
            let (_, _, new) = msg.body().deserialize::<(String, String, String)>().ok()?;
            new_owner(msg).map(|()| new)
        };
        let stream = Some(futures_lite::stream::iter(messages));
        futures_lite::future::block_on(forward(stream, read, &to));
        drop(to);
        let told: Vec<String> = std::iter::from_fn(|| told.try_recv().ok()).collect();
        assert_eq!(told, [":1.4", ":1.5", ":1.6"]);
    }
}
