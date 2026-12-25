//! Whether the system is going down. The network may go before this service does: systemd stops both at once.

use std::time::Duration;

use ruya_bus::call::ask_within;
use zbus::Connection;

const SYSTEMD: &str = "org.freedesktop.systemd1";
pub const MANAGER_PATH: &str = "/org/freedesktop/systemd1";
const MANAGER: &str = "org.freedesktop.systemd1.Manager";
/// The service manager answers in milliseconds; a job that failed waits no longer than this for its end.
const LIMIT: Duration = Duration::from_secs(2);

/// Whether the service manager is stopping the system: it says so before it stops the first unit. Without an answer
/// (logged) it is not.
pub async fn going_down(bus: &Connection) -> bool {
    let state = async {
        let of = Some("org.freedesktop.DBus.Properties");
        let what = (MANAGER, "SystemState");
        let reply = bus
            .call_method(Some(SYSTEMD), MANAGER_PATH, of, "Get", &what)
            .await?;
        let state: zbus::zvariant::OwnedValue = reply.body().deserialize()?;
        Ok(String::try_from(state)?)
    };
    match ask_within(LIMIT, state).await {
        Ok(state) => state == "stopping",
        Err(err) => {
            eprintln!("ruya-store: whether the system goes down is not known: {err}");
            false
        }
    }
}
