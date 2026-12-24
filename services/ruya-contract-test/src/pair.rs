//! An interface over a connected pair, without a bus (RUY-146): the method calls and signals of a test are real
//! messages, on every host. Nobody has a bus address there, so a message names no sender.

use std::future::Future;
use std::time::Duration;

use zbus::connection::{socket::Channel, Builder};
use zbus::object_server::Interface;
use zbus::Connection;

/// `iface` served at `path`: the connection that serves it (keep it) and the one to call it on.
pub async fn served(path: &str, iface: impl Interface) -> (Connection, Connection) {
    let (here, there) = Channel::pair();
    let guid = zbus::Guid::generate();
    let end = |socket| {
        let end = Builder::authenticated_socket(socket, guid.clone());
        end.expect("a socket").p2p()
    };
    let service = end(here).serve_at(path, iface).expect("served");
    let both = futures_lite::future::zip(service.build(), end(there).build());
    let (service, client) = both.await;
    (service.expect("serves"), client.expect("connected"))
}

/// Runs `test`, which fails after a minute: one that waits for what never comes would hang the whole run.
pub fn within_a_minute<T>(test: impl Future<Output = T>) -> T {
    let late = async {
        async_io::Timer::after(Duration::from_secs(60)).await;
        panic!("it waits for ever");
    };
    futures_lite::future::block_on(futures_lite::future::or(test, late))
}
