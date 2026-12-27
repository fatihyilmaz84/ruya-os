//! One process per bus name (RUY-2270). zbus asks for a name in a way that lets the next one who asks take it
//! (`AllowReplacement | ReplaceExisting` are among its default flags), so a second start took a running service's
//! name. Here a name is asked for without replacing its owner, without letting anybody replace us and without
//! waiting in a queue; `services/clippy.toml` keeps every other way of asking out.

use std::fmt;
use std::future::Future;

use zbus::connection::Builder;
use zbus::fdo::{DBusProxy, ObjectManager, RequestNameFlags};
use zbus::names::BusName;
use zbus::object_server::Interface;
use zbus::Connection;

/// Why a service does not serve (any more).
#[derive(Debug)]
pub enum Error {
    /// Another process has the name.
    AlreadyRunning(&'static str),
    /// The bus closed the connection, and the name went with it. The process ends with a failure, so that systemd
    /// (`Restart=on-failure`) starts it again.
    Lost(&'static str),
    Bus(zbus::Error),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::AlreadyRunning(name) => write!(f, "already running: {name} has an owner"),
            Error::Lost(name) => write!(f, "the connection to the bus is lost, and {name} with it"),
            Error::Bus(err) => write!(f, "{err}"),
        }
    }
}

impl std::error::Error for Error {}

impl From<zbus::Error> for Error {
    fn from(err: zbus::Error) -> Self {
        Error::Bus(err)
    }
}

/// The builder of a connection to the system bus, or to the session bus (`--session`).
pub fn bus(session: bool) -> Builder<'static> {
    if session {
        Builder::session()
    } else {
        Builder::system()
    }
}

/// Takes `name` for `connection`, unless somebody has it: the one place that asks for a name. A service does it
/// through [`Instance`].
pub async fn take_name(connection: &Connection, name: &'static str) -> Result<(), Error> {
    #[allow(clippy::disallowed_methods)]
    let asked = connection.request_name_with_flags(name, RequestNameFlags::DO_NOT_QUEUE);
    match asked.await {
        Ok(_) => Ok(()),
        Err(zbus::Error::NameTaken) => Err(Error::AlreadyRunning(name)),
        Err(err) => Err(Error::Bus(err)),
    }
}

/// Connects so that every call is heard from the start. zbus reads calls from the first object on. For one given to the
/// builder it is ready before it reads the socket; for one added later (`ObjectServer::at`) it starts a task and
/// does not wait for it, and a call that is there before that task ran is dropped without an answer (RUY-2309).
/// dbus-broker hands the call a service was started for over together with the name, so on a busy machine it was lost.
/// The service's own objects need the connection first, so an empty one of zbus's goes in, and out again.
async fn listening(bus: Builder<'_>) -> zbus::Result<Connection> {
    // Not at "/": zbus panics when the last object there is removed.
    const PATH: &str = "/org/ruyaos";
    let connection = bus.serve_at(PATH, ObjectManager).build().await?;
    let server = connection.object_server();
    server.remove::<ObjectManager, _>(PATH).await?;
    Ok(connection)
}

/// This process as the one that serves `name`: [`open`](Self::open) before the start-up work, then
/// [`serve_at`](Self::serve_at) for each object, [`take_name`](Self::take_name) and
/// [`until_lost`](Self::until_lost).
pub struct Instance {
    connection: Connection,
    name: &'static str,
}

impl Instance {
    /// Connects, and refuses when `name` has an owner: a second start ends here, before it touches any state. Two
    /// starts at the same moment can both pass; [`take_name`](Self::take_name) then refuses the later one.
    /// From here on every call is answered; one of an object that is not served yet with an error.
    pub async fn open(bus: Builder<'_>, name: &'static str) -> Result<Self, Error> {
        let connection = listening(bus).await?;
        let asked = BusName::try_from(name).map_err(Error::Bus)?;
        let owned = DBusProxy::new(&connection)
            .await?
            .name_has_owner(asked)
            .await
            .map_err(zbus::Error::from)?;
        if owned {
            return Err(Error::AlreadyRunning(name));
        }
        Ok(Self { connection, name })
    }

    pub fn connection(&self) -> &Connection {
        &self.connection
    }

    /// The connection given away, for a service that ends in its own order: `graceful_shutdown` waits until nobody else
    /// holds the connection, and an `Instance` that lives on holds it.
    pub fn into_connection(self) -> Connection {
        self.connection
    }

    /// Serves `iface` at `path`, beside the other interfaces there. Before the name is taken, as clients call at once.
    pub async fn serve_at(&self, path: &'static str, iface: impl Interface) -> Result<(), Error> {
        // `at` hands `iface` back when the path already has an interface of that name.
        if self
            .connection
            .object_server()
            .at(path, iface)
            .await?
            .is_none()
        {
            return Ok(());
        }
        Err(zbus::Error::Failure(format!("two interfaces of one name at {path}")).into())
    }

    /// Takes the name, unless somebody has it.
    pub async fn take_name(&self) -> Result<(), Error> {
        take_name(&self.connection, self.name).await
    }

    /// Answers when the bus closed the connection.
    pub async fn lost(&self) -> Error {
        self.connection.closed().await;
        Error::Lost(self.name)
    }

    /// Serves until the connection is lost, with `work` beside it; `work` may end before.
    pub async fn until_lost(&self, work: impl Future) -> Error {
        futures_lite::future::or(self.lost(), async {
            work.await;
            std::future::pending().await
        })
        .await
    }
}
