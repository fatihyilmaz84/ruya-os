//! A stand-in for Profiles1 on a connected pair, no bus: what a service that follows it
//! (`ruya-profiles-client`) reads, does and leaves alone (ADR-062). The test sets the answers and
//! sends the signals; [`Profiles1::calls`] says what the service asked.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use futures_lite::{future, StreamExt};
use zbus::connection::{socket::Channel, Builder};
use zbus::message::Type;
use zbus::object_server::SignalEmitter;
use zbus::zvariant::DynamicType;
use zbus::{fdo, interface, Connection, MessageStream};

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
}

/// ListProfiles' record: id, name, avatar colour, role, has PIN.
type Profile = (String, String, String, String, bool);

struct Served(Arc<Mutex<Answers>>);

#[interface(name = "org.ruyaos.Profiles1")]
impl Served {
    fn list_profiles(&self) -> fdo::Result<Vec<Profile>> {
        let ids = {
            let mut answers = self.0.lock().unwrap();
            answers.guests_of_read = answers.guests.clone();
            answers.profiles.clone()
        };
        let ids = ids.ok_or_else(|| fdo::Error::Failed("the store is unreadable".into()))?;
        let text = str::to_owned;
        Ok(ids
            .into_iter()
            .map(|id| (id, text("Player"), text("#5b8def"), text("standard"), false))
            .collect())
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
        let end = |socket| {
            let end = Builder::authenticated_socket(socket, guid.clone()).unwrap();
            end.p2p()
        };
        // Something served from the start: only then is every call answered, one to Profiles1 with
        // an error while it is absent, as a bus answers for a name nobody owns.
        let here = end(here).serve_at("/", Nothing).unwrap();
        let connection = zbus::block_on(here.build()).unwrap();
        let profiles1 = Profiles1 {
            messages: MessageStream::from(&connection),
            connection,
            answers: Arc::default(),
        };
        (profiles1, zbus::block_on(end(there).build()).unwrap())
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
        assert!(added.unwrap(), "served twice");
    }

    /// What ListProfiles and ListGuests answer from now on; `None` is an error.
    pub fn answer(&self, profiles: Option<&[&str]>, guests: Option<&[&str]>) {
        let own = |ids: Option<&[&str]>| ids.map(|ids| ids.iter().map(|&i| i.into()).collect());
        let mut answers = self.answers.lock().unwrap();
        answers.profiles = own(profiles);
        answers.guests = own(guests);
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
            zbus::zvariant::Value::from(self.answers.lock().unwrap().active.clone()),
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
            .and_then(|signal| signal.sender(bus))
            .and_then(|signal| signal.build(&(NAME, "", ":1.42")))
            .unwrap();
        zbus::block_on(self.connection.send(&signal)).unwrap();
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
            "RenameProfile",
            "DeleteProfile",
            "VerifyAdmin",
        ];
        let served = Served(Arc::default());
        crate::assert_serves("org.ruyaos.Profiles1.xml", &served, &not_served);
    }
}
