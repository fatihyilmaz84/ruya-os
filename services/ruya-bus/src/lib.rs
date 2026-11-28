//! The one way a service that does nothing but answer calls serves its interface (RUY-1153): on the
//! system bus, or on the session bus in development (`--session`), its object at one path, then
//! its well-known name, and then it waits for ever. A service that also follows another service or
//! runs a watcher builds its own connection (ruya-library, ruya-notifications); one that only
//! serves calls this.

use std::error::Error;

use zbus::object_server::Interface;

/// Serves `iface` at `path` under the name `name` on the system bus (the session bus when
/// `session`), and never returns but with the error that kept it from serving.
pub fn serve_forever<I: Interface>(
    session: bool,
    name: &'static str,
    path: &'static str,
    iface: I,
) -> Result<(), Box<dyn Error>> {
    futures_lite::future::block_on(async {
        let builder = if session {
            zbus::connection::Builder::session()?
        } else {
            zbus::connection::Builder::system()?
        };
        let _connection = builder.name(name)?.serve_at(path, iface)?.build().await?;
        std::future::pending::<()>().await;
        Ok::<(), Box<dyn Error>>(())
    })
}
