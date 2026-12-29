//! A stand-in for Profiles1 on a connected pair, no bus: what a service that follows it
//! (`ruya-profiles-follow`) reads, does and leaves alone (ADR-062). The test sets the answers and
//! sends the signals; [`Profiles1::calls`] says what the service asked. [`Profiles1::shell_calls`]
//! calls the service as the shell does.

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use futures_lite::{future, StreamExt};
use zbus::connection::{socket::Channel, Builder};
use zbus::message::Type;
use zbus::object_server::SignalEmitter;
use zbus::{fdo, interface, Connection, Message, MessageStream};
use zbus::{DynamicType, OwnedVariant, Variant};

const NAME: &str = "org.ruyaos.Profiles1";
const PATH: &str = "/org/ruyaos/Profiles1";
/// Far above any read of the pair; only a service that does not read ends here.
const DEADLINE: Duration = Duration::from_secs(20);

/// The ids of a list, or `None` for an error.
type List = Option<Vec<String>>;

#[derive(Default)]
struct Answers {
    active: String,
    profiles: List,
    guests: List,
    /// `guests` as it was at the last ListProfiles: what ListGuests answers, so a change by the
    /// test never falls between the two calls of one read.
    guests_of_read: List,
    /// ListGuests answers while it can take this.
    guests_gate: Arc<async_lock::Mutex<()>>,
    /// The one admin and its PIN, for VerifyAdmin.
    admin: Option<(String, String)>,
    /// The colour ids set by [`Profiles1::paint`]; the others are "blue".
    colors: BTreeMap<String, String>,
}

/// A record of ListProfiles or ListLooks.
type Record = BTreeMap<String, OwnedVariant>;

fn record<const N: usize>(entries: [(&str, Variant<'_>); N]) -> Record {
    entries
        .map(|(k, v)| (k.to_owned(), v.try_into().unwrap()))
        .into()
}

impl Answers {
    fn role(&self, id: &str) -> &'static str {
        match &self.admin {
            Some((admin, _)) if admin == id => "admin",
            _ => "standard",
        }
    }

    fn color(&self, id: &str) -> &str {
        self.colors.get(id).map_or("blue", String::as_str)
    }
}

struct Served(Arc<Mutex<Answers>>);

/// The shell's bus name and uid (no root).
const SHELL: &str = ":1.7";
const SHELL_UID: u32 = 960;

/// The one method of the bus a service checks its caller with.
struct Bus;

#[interface(name = "org.freedesktop.DBus")]
impl Bus {
    #[zbus(name = "GetConnectionUnixUser")]
    fn get_connection_unix_user(&self, name: &str) -> fdo::Result<u32> {
        if name == SHELL {
            Ok(SHELL_UID)
        } else {
            Err(fdo::Error::NameHasNoOwner(name.into()))
        }
    }
}

#[interface(name = "org.ruyaos.Profiles1")]
impl Served {
    fn list_profiles(&self) -> fdo::Result<Vec<Record>> {
        let mut answers = self.0.lock().unwrap();
        answers.guests_of_read = answers.guests.clone();
        let unreadable = || fdo::Error::Failed("the store is unreadable".into());
        let ids = answers.profiles.as_ref().ok_or_else(unreadable)?;
        let profile = |id: &String| {
            let has_pin =
                matches!(&answers.admin, Some((admin, pin)) if admin == id && !pin.is_empty());
            record([
                ("id", id.as_str().into()),
                ("name", "Player".into()),
                ("player_name", "".into()),
                ("avatar", "".into()),
                ("color", answers.color(id).into()),
                ("role", answers.role(id).into()),
                ("has_pin", has_pin.into()),
            ])
        };
        Ok(ids.iter().map(profile).collect())
    }

    /// Both lists in one answer; an error when either is one.
    fn list_looks(&self) -> fdo::Result<Vec<Record>> {
        let answers = self.0.lock().unwrap();
        let (Some(profiles), Some(guests)) = (&answers.profiles, &answers.guests) else {
            return Err(fdo::Error::Failed("the store is unreadable".into()));
        };
        let look = |id: &str, role: &str, guest: bool| {
            record([
                ("id", id.into()),
                ("role", role.into()),
                ("guest", guest.into()),
                ("player_name", "".into()),
                ("avatar", "".into()),
                ("color", if guest { "" } else { answers.color(id) }.into()),
            ])
        };
        let kept = profiles.iter().map(|id| look(id, answers.role(id), false));
        let guests = guests.iter().map(|id| look(id, "guest", true));
        Ok(kept.chain(guests).collect())
    }

    async fn list_guests(&self) -> fdo::Result<Vec<(String, String, u32)>> {
        let gate = self.0.lock().unwrap().guests_gate.clone();
        gate.lock().await;
        let ids = self.0.lock().unwrap().guests_of_read.clone();
        let ids = ids.ok_or_else(|| fdo::Error::Failed("no guests".into()))?;
        Ok(ids
            .into_iter()
            .map(|id| (id, "#5b8def".into(), 1))
            .collect())
    }

    /// As Profiles1: `not-allowed` for one that is no admin, `wrong-pin` for another PIN.
    fn verify_admin(&self, admin_id: &str, admin_pin: &str) -> (String, u32, u32) {
        let answers = self.0.lock().unwrap();
        let answer = |status: &str, left| (status.to_owned(), left, 0);
        match &answers.admin {
            Some((id, pin)) if id == admin_id && pin == admin_pin => answer("ok", 0),
            Some((id, _)) if id == admin_id => answer("wrong-pin", 4),
            _ => answer("not-allowed", 0),
        }
    }

    #[zbus(property)]
    fn active_profile(&self) -> String {
        self.0.lock().unwrap().active.clone()
    }

    #[zbus(signal)]
    async fn profiles_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

struct Nothing;

#[interface(name = "test.Nothing")]
impl Nothing {}

/// The stand-in's end of the pair.
pub struct Profiles1 {
    connection: Connection,
    answers: Arc<Mutex<Answers>>,
    messages: MessageStream,
}

impl Profiles1 {
    /// The stand-in, not serving yet (every call is an error), and the service's connection.
    pub fn absent() -> (Profiles1, Connection) {
        let (here, there) = Channel::pair();
        let guid = zbus::Guid::generate();
        let end = |socket| Builder::authenticated_socket(socket, guid.clone()).p2p();
        // Something served from the start, at both ends: a connection answers calls only from the first
        // object on, and loses what came before. One to Profiles1 is answered with an error while it is
        // absent, as a bus answers for a name nobody owns.
        let here = end(here).serve_at("/", Nothing);
        let there = end(there).serve_at("/", Nothing);
        let here = here.serve_at("/org/freedesktop/DBus", Bus);
        let connection = zbus::block_on(here.build()).unwrap();
        let profiles1 = Profiles1 {
            messages: MessageStream::from(&connection),
            connection,
            answers: Arc::default(),
        };
        (profiles1, zbus::block_on(there.build()).unwrap())
    }

    /// The stand-in with these kept profiles and temporary guests.
    pub fn new(profiles: &[&str], guests: &[&str]) -> (Profiles1, Connection) {
        let (profiles1, service) = Self::absent();
        profiles1.answer(Some(profiles), Some(guests));
        profiles1.serve();
        (profiles1, service)
    }

    /// Serves from now on.
    pub fn serve(&self) {
        let served = Served(self.answers.clone());
        let added = zbus::block_on(self.connection.object_server().at(PATH, served));
        assert!(added.unwrap().is_none(), "served twice");
    }

    /// Who ListProfiles, ListGuests and ListLooks answer from now on; `None` is an error.
    pub fn answer(&self, profiles: Option<&[&str]>, guests: Option<&[&str]>) {
        let own = |ids: Option<&[&str]>| ids.map(|ids| ids.iter().map(|&i| i.into()).collect());
        let mut answers = self.answers.lock().unwrap();
        answers.profiles = own(profiles);
        answers.guests = own(guests);
    }

    /// `id` is an admin with this PIN from now on, "" for none.
    pub fn admin(&self, id: &str, pin: &str) {
        self.answers.lock().unwrap().admin = Some((id.into(), pin.into()));
    }

    /// The kept profile `id` has this colour from now on (no signal).
    pub fn paint(&self, id: &str, color: &str) {
        let mut answers = self.answers.lock().unwrap();
        answers.colors.insert(id.into(), color.into());
    }

    /// ListGuests gets no answer until the guard is dropped: the test acts between the two lists.
    pub fn hold_guests(&self) -> async_lock::MutexGuardArc<()> {
        let gate = self.answers.lock().unwrap().guests_gate.clone();
        gate.lock_arc_blocking()
    }

    /// Who is active from now on (no signal).
    pub fn activate(&self, profile: &str) {
        self.answers.lock().unwrap().active = profile.into();
    }

    fn emit<B>(&self, path: &str, interface: &str, member: &str, body: &B)
    where
        B: zbus::export::serde::Serialize + DynamicType,
    {
        let sent = self
            .connection
            .emit_signal(None::<&str>, path, interface, member, body);
        zbus::block_on(sent).unwrap();
    }

    /// ProfilesChanged.
    pub fn profiles_changed(&self) {
        self.emit(PATH, NAME, "ProfilesChanged", &());
    }

    /// PropertiesChanged of ActiveProfile.
    pub fn active_changed(&self) {
        let changed = std::collections::HashMap::from([(
            "ActiveProfile",
            zbus::Variant::from(self.answers.lock().unwrap().active.clone()),
        )]);
        let body = (NAME, changed, Vec::<&str>::new());
        let properties = "org.freedesktop.DBus.Properties";
        self.emit(PATH, properties, "PropertiesChanged", &body);
    }

    /// The bus says that Profiles1's name has a new owner. The bus signs its signals, and a match
    /// rule on it reads that sender.
    pub fn name_is_back(&self) {
        let bus = "org.freedesktop.DBus";
        let signal = zbus::Message::signal("/org/freedesktop/DBus", bus, "NameOwnerChanged")
            .sender(bus)
            .build(&(NAME, "", ":1.42"))
            .unwrap();
        zbus::block_on(self.connection.send(&signal)).unwrap();
    }

    /// Calls a method the service serves, as the shell, and returns the reply (an error reply too). What
    /// the service sent up to it is read, as by [`Profiles1::calls`].
    pub fn shell_calls<B>(&mut self, path: &str, interface: &str, method: &str, body: &B) -> Message
    where
        B: zbus::export::serde::Serialize + DynamicType,
    {
        let call = Message::method_call(path, method)
            .interface(interface)
            .sender(SHELL)
            .build(body)
            .unwrap();
        let serial = call.primary_header().serial_num();
        let (connection, messages) = (&self.connection, &mut self.messages);
        let reply = async {
            connection.send(&call).await.unwrap();
            while let Some(message) = messages.next().await {
                let message = message.unwrap();
                if message.header().reply_serial() == Some(serial) {
                    return message;
                }
            }
            panic!("the pair closed before {method} was answered")
        };
        let late = async {
            async_io::Timer::after(DEADLINE).await;
            panic!("the service never answered {method}")
        };
        zbus::block_on(future::or(reply, late))
    }

    /// The names of the messages of `kind` from the service up to and with its next `last`.
    fn until(&mut self, kind: Type, last: &str) -> Vec<String> {
        let messages = &mut self.messages;
        let read = async {
            let mut names = Vec::new();
            while let Some(message) = messages.next().await {
                let message = message.unwrap();
                if message.message_type() == kind {
                    names.push(message.header().member().unwrap().to_string());
                    if names.last().is_some_and(|name| name == last) {
                        return names;
                    }
                }
            }
            panic!("the pair closed before {last}: {names:?}")
        };
        let late = async {
            async_io::Timer::after(DEADLINE).await;
            panic!("the service never sent {last}")
        };
        zbus::block_on(future::or(read, late))
    }

    /// The methods the service called up to and with its next `last`, in order.
    pub fn calls(&mut self, last: &str) -> Vec<String> {
        self.until(Type::MethodCall, last)
    }

    /// Waits for the service's own signal `member`.
    pub fn signal(&mut self, member: &str) {
        self.until(Type::Signal, member);
    }

    /// ProfilesChanged, and the service has read the lists again and done all it does with the
    /// answer: the follower takes one answer after the other, so its next read says so. The read of
    /// its start must have been seen (`calls`) before.
    pub fn settle(&mut self) {
        for _ in 0..2 {
            self.profiles_changed();
            self.calls("ListProfiles");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Whatever the service has served by then: one that has served nothing yet refuses the call.
    #[test]
    fn a_call_sent_at_once_is_answered() {
        let (mut profiles1, _service) = Profiles1::absent();
        let reply =
            profiles1.shell_calls("/org/ruyaos/Store1", "org.ruyaos.Store1", "Rollback", &());
        assert_eq!(reply.message_type(), Type::Error);
    }

    #[test]
    fn the_stand_in_serves_the_contract_s_members() {
        let not_served = [
            "SwitchTo",
            "VerifyPin",
            "Lock",
            "CreateGuest",
            "RemoveGuest",
            "CreateProfile",
            "SetPin",
            "UpdateProfile",
            "DeleteProfile",
        ];
        let served = Served(Arc::default());
        crate::assert_serves("org.ruyaos.Profiles1.xml", &served, &not_served);
    }
}
