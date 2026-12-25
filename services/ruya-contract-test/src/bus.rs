//! A bus of a test's own (RUY-2270), on every host: programs connect to its address as to a message bus. It keeps who
//! owns which name by the rules of the D-Bus specification (`RequestName`) and carries no message from one program to
//! another, so a call to a service gets an error at once.

use std::collections::HashMap;
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex, MutexGuard};

use futures_lite::future::block_on;
use zbus::connection::Builder;
use zbus::{fdo, interface, Connection};

/// The flags of `RequestName`, as the specification numbers them.
const ALLOW_REPLACEMENT: u32 = 1;
const REPLACE_EXISTING: u32 = 2;
pub const DO_NOT_QUEUE: u32 = 4;

/// One owner of a name: the connection, and the flags it asked with.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Owner {
    pub connection: usize,
    pub flags: u32,
}

#[derive(Default)]
struct State {
    owners: HashMap<String, Owner>,
    /// How often a name was asked for.
    asked: usize,
    /// How many programs' connections there were.
    connected: usize,
    open: Vec<Connection>,
    hides_owners: bool,
    stopped: bool,
}

type Shared = Arc<Mutex<State>>;

fn lock(state: &Shared) -> MutexGuard<'_, State> {
    state.lock().expect("the bus's state")
}

/// The bus. It ends with the test's process.
pub struct Bus {
    port: u16,
    state: Shared,
    silence: Arc<Mutex<()>>,
}

impl Bus {
    pub fn start() -> Self {
        let listener = TcpListener::bind(("127.0.0.1", 0)).expect("a port");
        let port = listener.local_addr().expect("its address").port();
        let state = Shared::default();
        let accepted = state.clone();
        let silence = Arc::<Mutex<()>>::default();
        let silent = silence.clone();
        std::thread::spawn(move || {
            for stream in listener.incoming().map_while(Result::ok) {
                drop(silent.lock());
                accept(stream, &accepted);
            }
        });
        Self {
            port,
            state,
            silence,
        }
    }

    /// For `DBUS_SESSION_BUS_ADDRESS` and `DBUS_SYSTEM_BUS_ADDRESS`.
    pub fn address(&self) -> String {
        format!("tcp:host=127.0.0.1,port={}", self.port)
    }

    pub fn owner(&self, name: &str) -> Option<Owner> {
        lock(&self.state).owners.get(name).copied()
    }

    /// How often a program asked for a name, and how many connections there were.
    pub fn asked_and_connected(&self) -> (usize, usize) {
        let state = lock(&self.state);
        (state.asked, state.connected)
    }

    /// From now on `NameHasOwner` answers no: what a program sees that looked before the owner took the name.
    pub fn hide_owners(&self) {
        lock(&self.state).hides_owners = true;
    }

    /// As long as the answer is held, a program that connects is let in (by the kernel) and gets no answer; then it
    /// gets a late one. Whoever is connected already notices nothing.
    pub fn silence(&self) -> MutexGuard<'_, ()> {
        self.silence.lock().expect("one silence")
    }

    /// The bus goes away: every connection is closed and none is taken any more.
    pub fn stop(&self) {
        let open = {
            let mut state = lock(&self.state);
            state.stopped = true;
            std::mem::take(&mut state.open)
        };
        for connection in open {
            let _ = block_on(connection.close());
        }
    }
}

fn accept(stream: TcpStream, state: &Shared) {
    let id = {
        let mut state = lock(state);
        if state.stopped {
            return;
        }
        state.connected += 1;
        state.connected
    };
    let peer = Peer {
        id,
        state: state.clone(),
    };
    let served = Builder::async_io_tcp_stream(stream)
        .server(zbus::Guid::generate())
        .and_then(|b| b.p2p().serve_at("/org/freedesktop/DBus", peer))
        .map(|b| block_on(b.build()));
    // A program that ended while it connected is no fault of the bus.
    let Ok(Ok(connection)) = served else { return };
    lock(state).open.push(connection.clone());
    let state = state.clone();
    std::thread::spawn(move || {
        block_on(connection.closed());
        lock(&state).owners.retain(|_, o| o.connection != id);
    });
}

/// The bus as one connection sees it.
struct Peer {
    id: usize,
    state: Shared,
}

#[interface(name = "org.freedesktop.DBus")]
impl Peer {
    fn hello(&self) -> String {
        format!(":1.{}", self.id)
    }

    /// 1: the caller owns the name now; 3: somebody else does; 4: the caller did before. Nobody waits in a queue here.
    fn request_name(&self, name: String, flags: u32) -> u32 {
        let mut state = lock(&self.state);
        state.asked += 1;
        if let Some(owner) = state.owners.get(&name) {
            if owner.connection == self.id {
                return 4;
            }
            if owner.flags & ALLOW_REPLACEMENT == 0 || flags & REPLACE_EXISTING == 0 {
                return 3;
            }
        }
        let connection = self.id;
        state.owners.insert(name, Owner { connection, flags });
        1
    }

    fn release_name(&self, name: String) -> u32 {
        let mut state = lock(&self.state);
        match state.owners.get(&name) {
            None => 2,
            Some(owner) if owner.connection != self.id => 3,
            Some(_) => {
                state.owners.remove(&name);
                1
            }
        }
    }

    fn name_has_owner(&self, name: String) -> bool {
        let state = lock(&self.state);
        !state.hides_owners && state.owners.contains_key(&name)
    }

    fn get_name_owner(&self, name: String) -> fdo::Result<String> {
        match lock(&self.state).owners.get(&name) {
            Some(owner) => Ok(format!(":1.{}", owner.connection)),
            None => Err(fdo::Error::NameHasNoOwner(name)),
        }
    }

    fn add_match(&self, _rule: String) {}

    fn remove_match(&self, _rule: String) {}
}
