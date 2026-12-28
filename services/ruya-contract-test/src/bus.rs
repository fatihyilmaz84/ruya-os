//! A bus of a test's own (RUY-2270), on every host: programs connect to its address as to a message bus. It keeps who
//! owns which name by the rules of the D-Bus specification (`RequestName`) and carries the programs' signals: one with
//! a destination to that connection alone, one without to every other (it knows no match rules). It carries no call
//! from one program to another, so a call to a service gets an error at once. One call it makes itself,
//! [`Bus::hold_call`], and one message it writes by hand, [`Bus::ping_with_unknown_field`].

use std::collections::HashMap;
use std::io::Write;
use std::net::{TcpListener, TcpStream};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex, MutexGuard};

use futures_lite::{future::block_on, StreamExt};
use zbus::connection::Builder;
use zbus::message::Type;
use zbus::{fdo, interface, Connection, Message, MessageStream};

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
    /// The connections, each with its number (`:1.<n>`).
    open: Vec<(usize, Connection)>,
    /// The sockets of the programs, for what zbus would not send.
    sockets: Vec<TcpStream>,
    hides_owners: bool,
    stopped: bool,
    held: Option<Held>,
}

/// The call a program was started for, and where its answer goes: the text, or the error's name.
struct Held {
    path: &'static str,
    interface: &'static str,
    method: &'static str,
    answer: Sender<Result<String, String>>,
}

impl Held {
    /// Sends the call to the program `id`, and hands its answer on when it comes.
    async fn hand_over(self, connection: &Connection, id: usize) -> zbus::Result<()> {
        let call = Message::method_call(self.path, self.method)
            .destination(format!(":1.{id}"))
            .interface(self.interface)
            .build(&"held")?;
        let serial = call.primary_header().serial_num();
        let mut answers = MessageStream::from(connection);
        connection.send(&call).await?;
        std::thread::spawn(move || {
            while let Some(Ok(msg)) = block_on(answers.next()) {
                let header = msg.header();
                if header.reply_serial() != Some(serial) {
                    continue;
                }
                let answer = match header.error_name() {
                    Some(error) => Err(error.to_string()),
                    None => Ok(msg.body().deserialize().expect("a text")),
                };
                let _ = self.answer.send(answer);
                return;
            }
        });
        Ok(())
    }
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

    /// Calls `Peer.Ping` of every connected program with one header field more than the specification knows, as any
    /// user of a system bus can, and dbus-broker passes it on. A program has to ignore the field (RUY-2409:
    /// RUSTSEC-2026-0724, zbus before 6.9 stopped reading there). Call it while no program waits for an answer of
    /// this bus: the bytes are written beside zbus.
    pub fn ping_with_unknown_field(&self) {
        let message = ping_with_unknown_field();
        let state = lock(&self.state);
        assert!(!state.sockets.is_empty(), "no program is connected");
        for mut socket in &state.sockets {
            socket.write_all(&message).expect("the message is written");
        }
    }

    /// From now on `NameHasOwner` answers no: what a program sees that looked before the owner took the name.
    pub fn hide_owners(&self) {
        lock(&self.state).hides_owners = true;
    }

    /// A call with one text, "held", that waits for the next program that takes a name, as a message bus holds the
    /// call it starts a program for. The program gets it before it is told that the name is its own, as from dbus-broker.
    /// The answer: the text, or the error's name; nothing as long as the program does not answer.
    pub fn hold_call(
        &self,
        path: &'static str,
        interface: &'static str,
        method: &'static str,
    ) -> Receiver<Result<String, String>> {
        let (answer, answered) = channel();
        lock(&self.state).held = Some(Held {
            path,
            interface,
            method,
            answer,
        });
        answered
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
        for (_, connection) in open {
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
    let socket = stream.try_clone().expect("the socket again");
    lock(state).sockets.push(socket);
    let peer = Peer {
        id,
        state: state.clone(),
    };
    let served = Builder::tcp_stream(stream)
        .server(zbus::Guid::generate())
        .p2p()
        .serve_at("/org/freedesktop/DBus", peer);
    // A program that ended while it connected is no fault of the bus.
    let Ok(connection) = block_on(served.build()) else {
        return;
    };
    lock(state).open.push((id, connection.clone()));
    let messages = MessageStream::from(&connection);
    let carried = state.clone();
    std::thread::spawn(move || carry(messages, id, &carried));
    let state = state.clone();
    std::thread::spawn(move || {
        block_on(connection.closed());
        lock(&state).owners.retain(|_, o| o.connection != id);
    });
}

/// Carries the signals of the connection `from` on, as a message bus does.
fn carry(mut messages: MessageStream, from: usize, state: &Shared) {
    while let Some(Ok(message)) = block_on(messages.next()) {
        if message.message_type() != Type::Signal {
            continue;
        }
        let destination = message.header().destination().map(ToString::to_string);
        let receivers: Vec<Connection> = lock(state)
            .open
            .iter()
            .filter(|(id, _)| {
                *id != from
                    && destination
                        .as_ref()
                        .is_none_or(|name| *name == format!(":1.{id}"))
            })
            .map(|(_, connection)| connection.clone())
            .collect();
        for receiver in receivers {
            // One that just went takes nothing.
            let _ = block_on(receiver.send(&message));
        }
    }
}

/// The bytes of a method call without a body, little-endian, as the D-Bus specification lays a message out.
fn ping_with_unknown_field() -> Vec<u8> {
    fn pad(bytes: &mut Vec<u8>) {
        bytes.resize(bytes.len().next_multiple_of(8), 0);
    }
    let mut message = vec![b'l', 1, 0, 1]; // byte order, METHOD_CALL, no flags, protocol 1
    message.extend(0u32.to_le_bytes()); // the body's length
    message.extend(0x7fff_0000u32.to_le_bytes()); // the serial
    message.extend([0; 4]); // the header fields' length, filled in below
    let fields = message.len();
    // PATH, INTERFACE, MEMBER, and one with a code that is not defined.
    for (code, signature, value) in [
        (1u8, b'o', "/"),
        (2, b's', "org.freedesktop.DBus.Peer"),
        (3, b's', "Ping"),
        (200, b's', "unknown"),
    ] {
        pad(&mut message);
        message.extend([code, 1, signature, 0]);
        message.extend(u32::try_from(value.len()).expect("short").to_le_bytes());
        message.extend(value.as_bytes());
        message.push(0);
    }
    let length = u32::try_from(message.len() - fields).expect("short");
    message[fields - 4..fields].copy_from_slice(&length.to_le_bytes());
    pad(&mut message);
    message
}

/// The bus as one connection sees it.
struct Peer {
    id: usize,
    state: Shared,
}

impl Peer {
    /// `RequestName`'s answer, and with the name the call that waited for it.
    fn give_name(&self, name: String, flags: u32) -> (u32, Option<Held>) {
        let mut state = lock(&self.state);
        state.asked += 1;
        if let Some(owner) = state.owners.get(&name) {
            if owner.connection == self.id {
                return (4, None);
            }
            if owner.flags & ALLOW_REPLACEMENT == 0 || flags & REPLACE_EXISTING == 0 {
                return (3, None);
            }
        }
        let connection = self.id;
        state.owners.insert(name, Owner { connection, flags });
        (1, state.held.take())
    }
}

#[interface(name = "org.freedesktop.DBus")]
impl Peer {
    fn hello(&self) -> String {
        format!(":1.{}", self.id)
    }

    /// 1: the caller owns the name now; 3: somebody else does; 4: the caller did before. Nobody waits in a queue here.
    async fn request_name(
        &self,
        name: String,
        flags: u32,
        #[zbus(connection)] connection: &Connection,
    ) -> u32 {
        let (answer, held) = self.give_name(name, flags);
        if let Some(held) = held {
            let sent = held.hand_over(connection, self.id).await;
            sent.expect("the held call is sent");
        }
        answer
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
