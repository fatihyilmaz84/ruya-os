//! The one way a service that does nothing but answer calls serves its interface (RUY-1153): on the
//! system bus, or on the session bus in development (`--session`), its object at one path, then
//! its well-known name, and then it waits for ever. A service that also follows another service or
//! runs a watcher builds its own connection (ruya-library, ruya-notifications); one that only
//! serves calls this. A service whose own worker thread sends the served interface's signals takes
//! the connection from [`serve`] (ruya-gamedata's identification, RUY-1418).

pub mod call;
pub mod notify;
pub mod stop;

use std::error::Error;

use zbus::message::Header;
use zbus::object_server::Interface;

/// Serves `iface` at `path` under the name `name` on the system bus (the session bus when
/// `session`), and never returns but with the error that kept it from serving.
pub fn serve_forever<I: Interface>(
    session: bool,
    name: &'static str,
    path: &'static str,
    iface: I,
) -> Result<(), Box<dyn Error>> {
    let _connection = serve(session, name, path, iface)?;
    futures_lite::future::block_on(std::future::pending::<()>());
    Ok(())
}

/// Serves `iface` as [`serve_forever`] does and answers its connection at once; the caller keeps
/// the connection (dropping it stops serving) and the process alive.
pub fn serve<I: Interface>(
    session: bool,
    name: &'static str,
    path: &'static str,
    iface: I,
) -> Result<zbus::Connection, Box<dyn Error>> {
    futures_lite::future::block_on(async {
        let builder = if session {
            zbus::connection::Builder::session()?
        } else {
            zbus::connection::Builder::system()?
        };
        Ok(builder.name(name)?.serve_at(path, iface)?.build().await?)
    })
}

/// The uid of who sent the message with `header`, as the bus knows it (`GetConnectionUnixUser`): what a service
/// checks a root-only method by, beside the bus policy. `None` when the bus cannot say: the caller is refused.
pub async fn sender_uid(connection: &zbus::Connection, header: &Header<'_>) -> Option<u32> {
    let sender = header.sender()?.to_owned();
    let bus = zbus::fdo::DBusProxy::new(connection).await.ok()?;
    bus.get_connection_unix_user(sender.into()).await.ok()
}
