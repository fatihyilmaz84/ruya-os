//! The one way a service starts and serves on the bus: [`args`] reads what it was started for, [`Instance`] makes it
//! the only process of its name (RUY-2270), on the system bus or on the session bus in development (`--session`), and
//! tells it when the bus is lost. Besides, the limit of a call ([`call`]), a stop taken in order ([`stop`]) and
//! `sd_notify` ([`notify`]).

pub mod args;
pub mod call;
mod instance;
pub mod notify;
pub mod stop;

pub use instance::{bus, take_name, Error, Instance};

use zbus::message::Header;

const PROFILES1: &str = "org.ruyaos.Profiles1";

/// Profiles1.VerifyAdmin: whether `admin_id` is an admin and `admin_pin` its PIN, as (status, attempts left, retry
/// after seconds); "ok" is the only yes. For a service that does what needs an admin. Not in `ruya-profiles-client`:
/// that one follows Profiles1's signals, and who only asks this must not be a follower (`signal_followers`).
pub async fn verify_admin(
    connection: &zbus::Connection,
    admin_id: &str,
    admin_pin: &str,
) -> zbus::Result<(String, u32, u32)> {
    let (path, asked) = ("/org/ruyaos/Profiles1", (admin_id, admin_pin));
    let reply = connection
        .call_method(
            Some(PROFILES1),
            path,
            Some(PROFILES1),
            "VerifyAdmin",
            &asked,
        )
        .await?;
    reply.body().deserialize()
}

/// The uid of who sent the message with `header`, as the bus knows it (`GetConnectionUnixUser`): what a service
/// checks a root-only method by, beside the bus policy. `None` when the bus cannot say: the caller is refused.
pub async fn sender_uid(connection: &zbus::Connection, header: &Header<'_>) -> Option<u32> {
    let sender = header.sender()?.to_owned();
    let bus = zbus::fdo::DBusProxy::new(connection).await.ok()?;
    bus.get_connection_unix_user(sender.into()).await.ok()
}
