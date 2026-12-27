//! The ROM door on D-Bus (`org.ruyaos.Platform1.Roms`, RUY-1357): a thin adapter over the pure
//! core (`roms.rs`). It converts the bus's types, calls the core, sends what the core's outbox
//! holds ([`send_notices`]) and is GameData1's client ([`GameDataClient`]). Three orders matter
//! here and nowhere else:
//! - `RequestRomAccess` replies with the request's id first; its notices, and the lookup of a
//!   `hash` (a stored allow's matches, or the launch ROM), run only once that reply was sent (zbus's
//!   `ResponseDispatchNotifier`, on the door's own executor), and the core keeps the request's
//!   response back until then (`roms::replied`), whoever drains it.
//! - `OpenRom` replies with the fds GameData1 gave, unchanged; each member holds its call's seat
//!   (`roms::Held`), so the fds close when the reply was sent and only then is the seat released.
//!   `OpenRomArt`'s fds hold theirs the same way. GameData1's reply message, with its own copies of
//!   the fds, is dropped right after it was read.
//! - `GrantLaunch` (`dbus.rs`) replies before the lookup that may answer a request waiting for that
//!   launch record ([`run_lookup`]).
//! - `AnswerAccess` and `AnswerManage` (`dbus.rs`) reply before what the answer queued is sent.
//!   Every "after the reply" goes through `dbus::after_reply`.
//! - Requests, and their waits for a launch record, run out ([`watch_requests`]): the timer sleeps
//!   until the next deadline.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Instant;

use async_executor::Executor;
use serde::{Serialize, Serializer};
use zbus::message::Header;
use zbus::names::BusName;
use zbus::object_server::{ResponseDispatchNotifier, SignalEmitter};
use zbus::{interface, Connection};
use zbus::{OwnedVariant, Signature, Type, Variant};

use crate::builds::AppList;
use crate::dbus::{after_reply, as_app, AppCall, ManageIface, Shared, OBJECT_PATH};
use crate::door::{with, Gate};
use crate::gamedata::{Cover, Entry, Filter, GameData, GameDataStatus, RecordValue};
use crate::identity::Identity;
use crate::limits::{DictBounds, ROM_ARGS};
#[cfg(test)]
use crate::limits::{MAX_ROM_ARG_KEY, MAX_ROM_ARG_TEXT, MAX_SHA1S};
use crate::roms::{self, ArgValue, Args, Held, Lookup, Notice, Opened, Pending};
use crate::roms_manage;
use crate::roms_manage_dbus::send_manage_pending;
use crate::Status;

/// An `a{sv}` as the bus carries it: a request's `args`, an Entry record, a Request record.
pub type Dict = HashMap<String, OwnedVariant>;

/// A member's fd as the bus carries it. zbus has no fd type off Unix: there the door serves no
/// `OpenRom` (as ruya-gamedata serves no `OpenEntry`), and the type has no value.
#[cfg(target_os = "linux")]
pub type BusFd = zbus::OwnedFd;
#[cfg(not(target_os = "linux"))]
pub type BusFd = std::convert::Infallible;

/// One cover as both ROM doors send it: (entry id, art token, fd).
#[cfg(target_os = "linux")]
pub(crate) type ArtRecord = (String, String, Held<BusFd>);

/// A GameData1 the adapter can serve from: the bus client, or the developer mock's collection.
pub trait BusGameData:
    GameData<Value = OwnedVariant, Record = Dict, Fd = BusFd> + Send + Sync + 'static
{
}
impl<T: GameData<Value = OwnedVariant, Record = Dict, Fd = BusFd> + Send + Sync + 'static>
    BusGameData for T
{
}

/// A value of a record GameData1 serves, as the bus carries it.
impl RecordValue for OwnedVariant {
    fn signature(&self) -> String {
        self.value_signature().to_string()
    }
    fn text(&self) -> Option<&str> {
        <&str>::try_from(&**self).ok()
    }
    fn boolean(b: bool) -> Self {
        OwnedVariant::from(b)
    }
    fn duplicate(&self) -> Option<Self> {
        self.try_clone().ok()
    }
}

pub const GAMEDATA_NAME: &str = "org.ruyaos.GameData1";
pub const GAMEDATA_PATH: &str = "/org/ruyaos/GameData1";

/// `ListEntries`' filter as GameData1 takes it: the keys that are set.
fn filter_dict(filter: &Filter) -> HashMap<&'static str, Variant<'static>> {
    let mut dict = HashMap::new();
    if let Some(system) = &filter.system {
        dict.insert("system", Variant::from(system.clone()));
    }
    if let Some(sha1s) = &filter.sha1s {
        dict.insert("sha1s", Variant::from(sha1s.clone()));
    }
    if let Some(ids) = &filter.ids {
        dict.insert("ids", Variant::from(ids.clone()));
    }
    dict
}

/// The door's reading of an Entry record (id, system, the primary SHA-1); the record itself is
/// kept to be forwarded unchanged. `None` for a record without them.
pub fn entry_of(record: Dict) -> Option<Entry<Dict>> {
    let text = |key: &str| {
        record
            .get(key)
            .and_then(|v| <&str>::try_from(&**v).ok())
            .map(str::to_owned)
    };
    let (id, system) = (text("id")?, text("system")?);
    let hashes: HashMap<String, String> = record
        .get("hashes")
        .and_then(|v| v.try_clone().ok())
        .and_then(|v| HashMap::try_from(v).ok())?;
    let sha1 = hashes.get("sha1")?.clone();
    Some(Entry {
        id,
        system,
        sha1,
        record,
    })
}

/// GameData1 on the door's own connection, the one client of both ROM doors: the ROM door's two
/// methods ([`GameData`], here) and the manager door's ten (`GameDataManage`,
/// `roms_manage_dbus.rs`), the methods ruya-platform's `method_callers` allow-list names. A call
/// that fails on the bus, a status it does not know or a record it cannot read is `failed` (fail
/// closed).
pub struct GameDataClient {
    conn: Connection,
}

impl GameDataClient {
    pub fn new(conn: Connection) -> GameDataClient {
        GameDataClient { conn }
    }

    pub(crate) async fn call<B>(
        &self,
        member: &str,
        body: &B,
    ) -> Result<zbus::Message, GameDataStatus>
    where
        B: Serialize + zbus::DynamicType,
    {
        self.conn
            .call_method(
                Some(GAMEDATA_NAME),
                GAMEDATA_PATH,
                Some(GAMEDATA_NAME),
                member,
                body,
            )
            .await
            .map_err(|err| {
                eprintln!("ruya-platform: GameData1.{member}: {err}");
                GameDataStatus::Failed
            })
    }
}

/// GameData1's status: `Ok(())` for "ok", else its error.
pub(crate) fn answered(member: &str, status: &str) -> Result<(), GameDataStatus> {
    match GameDataStatus::parse(status) {
        GameDataStatus::Ok => Ok(()),
        other => {
            eprintln!("ruya-platform: GameData1.{member}: {status}");
            Err(other)
        }
    }
}

impl GameData for GameDataClient {
    type Value = OwnedVariant;
    type Record = Dict;
    type Fd = BusFd;

    async fn list_entries(
        &self,
        filter: &Filter,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<Entry<Dict>>, GameDataStatus> {
        let reply = self
            .call("ListEntries", &(filter_dict(filter), offset, limit))
            .await?;
        let (status, records): (String, Vec<Dict>) = reply.body().deserialize().map_err(|err| {
            eprintln!("ruya-platform: GameData1.ListEntries: not its shape: {err}");
            GameDataStatus::Failed
        })?;
        answered("ListEntries", &status)?;
        records
            .into_iter()
            .map(entry_of)
            .collect::<Option<Vec<_>>>()
            .ok_or_else(|| {
                eprintln!(
                    "ruya-platform: GameData1.ListEntries: a record without id, system or sha1"
                );
                GameDataStatus::Failed
            })
    }

    #[cfg(target_os = "linux")]
    async fn open_entry(
        &self,
        id: &str,
        holder: &str,
    ) -> Result<Vec<(String, BusFd)>, GameDataStatus> {
        let reply = self.call("OpenEntry", &(id, holder)).await?;
        // Each OwnedFd read is a copy of the message's own fd: the message is dropped right
        // here, so only the copies the reply forwards stay open.
        let read: Result<(String, Vec<(String, BusFd)>), _> = reply.body().deserialize();
        drop(reply);
        let (status, members) = read.map_err(|err| {
            eprintln!("ruya-platform: GameData1.OpenEntry: not its shape: {err}");
            GameDataStatus::Failed
        })?;
        answered("OpenEntry", &status)?;
        Ok(members)
    }

    #[cfg(not(target_os = "linux"))]
    async fn open_entry(
        &self,
        _id: &str,
        _holder: &str,
    ) -> Result<Vec<(String, BusFd)>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }

    async fn set_held(&self, holder: &str, ids: &[String]) -> Result<(), GameDataStatus> {
        let reply = self.call("SetHeld", &(holder, ids)).await?;
        let status: String = reply.body().deserialize().map_err(|err| {
            eprintln!("ruya-platform: GameData1.SetHeld: not its shape: {err}");
            GameDataStatus::Failed
        })?;
        answered("SetHeld", &status)
    }

    #[cfg(target_os = "linux")]
    async fn open_art(&self, ids: &[String]) -> Result<Vec<Cover<BusFd>>, GameDataStatus> {
        let reply = self.call("OpenArt", &(ids,)).await?;
        // As OpenEntry: each fd read is a copy of the message's own, which is dropped right here.
        let read = reply.body().deserialize::<(String, Vec<_>)>();
        drop(reply);
        let (status, art) = read.map_err(|err| {
            eprintln!("ruya-platform: GameData1.OpenArt: not its shape: {err}");
            GameDataStatus::Failed
        })?;
        answered("OpenArt", &status)?;
        Ok(art
            .into_iter()
            .map(|(id, token, fd): (String, String, BusFd)| Cover { id, token, fd })
            .collect())
    }

    #[cfg(not(target_os = "linux"))]
    async fn open_art(&self, _ids: &[String]) -> Result<Vec<Cover<BusFd>>, GameDataStatus> {
        Err(GameDataStatus::Failed)
    }
}

/// A request's `args` (a{sv}) for the core: a string, a boolean and a string array are what the
/// grammar takes; any other value is `Other` (the core answers `invalid-argument`, and nothing of
/// it is copied). The dict is bounded before any of it is copied: every length is read on the
/// borrowed dict, key, string and array, and one over its limit (`MAX_ROM_ARGS` keys, keys of
/// `MAX_ROM_ARG_KEY` bytes, strings of `MAX_ROM_ARG_TEXT`, arrays of `MAX_SHA1S`) is
/// `invalid-argument`. (zbus read the message into the dict before the method ran; the bus's
/// message limit bounds that.)
pub fn args_of(dict: &Dict) -> Result<Args, Status> {
    args_within(dict, &ROM_ARGS)
}

/// [`args_of`] within `bounds` (the manager door's are `limits::MANAGE_ARGS`).
pub fn args_within(dict: &Dict, bounds: &DictBounds) -> Result<Args, Status> {
    if dict.len() > bounds.keys {
        return Err(Status::InvalidArgument);
    }
    dict.iter()
        .map(|(key, value)| {
            if key.len() > bounds.key {
                return Err(Status::InvalidArgument);
            }
            Ok((key.clone(), arg_value(value, bounds)?))
        })
        .collect()
}

/// One value as [`args_within`] reads a dict's.
pub fn arg_value(value: &Variant<'_>, bounds: &DictBounds) -> Result<ArgValue, Status> {
    let text = |s: &str| {
        if s.len() > bounds.text {
            Err(Status::InvalidArgument)
        } else {
            Ok(s.to_owned())
        }
    };
    match value {
        Variant::Str(s) => text(s.as_str()).map(ArgValue::Str),
        Variant::Bool(b) => Ok(ArgValue::Bool(*b)),
        Variant::Array(items) if items.signature() == "as" => {
            if items.len() > bounds.array {
                return Err(Status::InvalidArgument);
            }
            items
                .inner()
                .iter()
                .map(|item| match item {
                    Variant::Str(s) => text(s.as_str()),
                    _ => Err(Status::InvalidArgument),
                })
                .collect::<Result<Vec<_>, _>>()
                .map(ArgValue::Strs)
        }
        _ => Ok(ArgValue::Other),
    }
}

/// The scope's arguments as the shell is shown them (AccessRequested, the Request record).
pub fn args_dict(args: &Args) -> Dict {
    args.iter()
        .filter_map(|(key, value)| {
            let value = match value {
                ArgValue::Str(s) => Variant::from(s.clone()),
                ArgValue::Bool(b) => Variant::from(*b),
                ArgValue::Strs(l) => Variant::from(l.clone()),
                ArgValue::Dict(d) => Variant::from(args_dict(d)),
                ArgValue::Other => return None,
            };
            OwnedVariant::try_from(value).ok().map(|v| (key.clone(), v))
        })
        .collect()
}

/// The Request record of `ListAccessRequests` (Platform1.xml): AccessRequested's arguments.
pub fn request_record(p: &Pending) -> Dict {
    let entries = [
        ("request", Variant::from(p.request.clone())),
        ("profile", Variant::from(p.profile.clone())),
        ("app", Variant::from(p.app.clone())),
        ("scope", Variant::from(p.scope.clone())),
        ("args", Variant::from(args_dict(&p.args))),
    ];
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedVariant::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

/// An fd goes on the bus as the fd itself (`h`); its share of the seat is not sent.
impl<F: Serialize> Serialize for Held<F> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        self.fd().serialize(serializer)
    }
}

impl<F: Type> Type for Held<F> {
    const SIGNATURE: &'static Signature = F::SIGNATURE;
}

/// `emitter` aimed at each of `names` (a name that is no bus name is skipped): a signal for one
/// instance's connections alone.
pub(crate) fn unicast<'a, 'n>(
    emitter: &'a SignalEmitter<'a>,
    names: &'n [String],
) -> impl Iterator<Item = (&'n str, SignalEmitter<'a>)> + 'a
where
    'n: 'a,
{
    names.iter().filter_map(move |name| {
        let dest = BusName::try_from(name.as_str()).ok()?;
        Some((name.as_str(), emitter.clone().set_destination(dest)))
    })
}

/// Sends what the core's outbox held: each `RomAccessResponse` and `HeldChanged` to the
/// instance's connections alone (unicast: the message names its destination), `AccessRequested`
/// and `AccessClosed` as Manage's broadcasts, which the bus policy lets only root and ruya-shell
/// receive.
pub async fn send_notices<G: BusGameData>(conn: &Connection, notices: Vec<Notice>) {
    for notice in notices {
        let Ok(emitter) = SignalEmitter::new(conn, OBJECT_PATH) else {
            continue;
        };
        let sent = match &notice {
            Notice::Response {
                names,
                request,
                status,
                roms,
            } => {
                for (name, to) in unicast(&emitter, names) {
                    let sent =
                        RomsIface::<G>::rom_access_response(&to, request, status.as_str(), roms)
                            .await;
                    if let Err(err) = sent {
                        eprintln!("ruya-platform: RomAccessResponse not sent to {name}: {err}");
                    }
                }
                Ok(())
            }
            Notice::HeldChanged { names } => {
                for (name, to) in unicast(&emitter, names) {
                    if let Err(err) = RomsIface::<G>::held_changed(&to).await {
                        eprintln!("ruya-platform: HeldChanged not sent to {name}: {err}");
                    }
                }
                Ok(())
            }
            Notice::Requested(p) => {
                ManageIface::<G>::access_requested(
                    &emitter,
                    &p.request,
                    &p.profile,
                    &p.app,
                    &p.scope,
                    &args_dict(&p.args),
                )
                .await
            }
            Notice::Closed { request, by } => {
                ManageIface::<G>::access_closed(&emitter, request, by.as_str()).await
            }
        };
        if let Err(err) = sent {
            eprintln!("ruya-platform: {notice:?} not sent: {err}");
        }
    }
}

/// Drains the core's outbox and sends it.
pub async fn send_pending<G: BusGameData>(core: &Shared, conn: &Connection) {
    let notices = with(core, roms::drain).unwrap_or_default();
    send_notices::<G>(conn, notices).await;
}

/// Runs a request's lookup (`roms::finish_lookup`) and sends its outcome.
pub(crate) async fn run_lookup<G: BusGameData>(
    core: &Shared,
    gd: &G,
    conn: &Connection,
    lookup: Lookup,
) {
    roms::finish_lookup(core, gd, lookup).await;
    send_pending::<G>(core, conn).await;
}

/// [`run_lookup`] on `after`, the door's own executor.
fn spawn_lookup<G: BusGameData>(
    after: &Executor<'static>,
    core: &Shared,
    gd: &Arc<G>,
    conn: &Connection,
    lookup: Lookup,
) {
    let (core, gd, conn) = (core.clone(), gd.clone(), conn.clone());
    after
        .spawn(async move { run_lookup(&core, &*gd, &conn, lookup).await })
        .detach();
}

/// Ends every request of both ROM doors whose 600 s ran out, and every wait for a launch record
/// that did, for as long as the door runs: it sleeps until the next deadline, or until `opened` says
/// a request was opened (none may have been waiting). A lookup such a request goes on with runs on
/// `after`, so no other deadline waits for GameData1.
pub async fn watch_requests<G: BusGameData>(
    conn: Connection,
    core: Shared,
    gd: Arc<G>,
    after: Arc<Executor<'static>>,
    opened: async_channel::Receiver<()>,
) {
    let next = |door: &mut crate::Platform| {
        [roms::next_deadline(door), roms_manage::next_deadline(door)]
            .into_iter()
            .flatten()
            .min()
    };
    loop {
        match with(&core, next).flatten() {
            Some(at) => {
                futures_lite::future::or(
                    async {
                        async_io::Timer::at(at).await;
                    },
                    async {
                        let _ = opened.recv().await;
                    },
                )
                .await
            }
            None => {
                if opened.recv().await.is_err() {
                    return;
                }
            }
        }
        let lookups = with(&core, |door| {
            let now = Instant::now();
            roms_manage::expire(door, now);
            roms::expire(door, now)
        });
        for lookup in lookups.unwrap_or_default() {
            spawn_lookup(&after, &core, &gd, &conn, lookup);
        }
        send_pending::<G>(&core, &conn).await;
        send_manage_pending(&core, &conn).await;
    }
}

/// `org.ruyaos.Platform1.Roms` over the core and `G`, its GameData1. `after` runs what follows a
/// reply (zbus `ResponseDispatchNotifier`); `opened` wakes [`watch_requests`].
pub struct RomsIface<G> {
    core: Shared,
    gd: Arc<G>,
    apps: Arc<AppList>,
    after: Arc<Executor<'static>>,
    opened: async_channel::Sender<()>,
}

impl<G: BusGameData> RomsIface<G> {
    pub fn new(
        core: Shared,
        gd: Arc<G>,
        apps: Arc<AppList>,
        after: Arc<Executor<'static>>,
        opened: async_channel::Sender<()>,
    ) -> Self {
        RomsIface {
            core,
            gd,
            apps,
            after,
            opened,
        }
    }

    /// `reply`, and once it was sent: the request's response may go (`replied`), the outbox is
    /// sent, then the request's lookup runs and its outcome is sent.
    fn then_send<R>(
        &self,
        conn: &Connection,
        reply: R,
        request: Option<String>,
        lookup: Option<Lookup>,
    ) -> ResponseDispatchNotifier<R> {
        let (core, gd, conn) = (self.core.clone(), self.gd.clone(), conn.clone());
        after_reply(&self.after, reply, async move {
            if let Some(request) = request {
                with(&core, |door| roms::replied(door, &request));
            }
            send_pending::<G>(&core, &conn).await;
            if let Some(lookup) = lookup {
                run_lookup(&core, &*gd, &conn, lookup).await;
            }
        })
    }

    /// Who makes the call `app`, for a call that a stored permission may answer.
    async fn enter(&self, app: &AppCall<'_>) -> Result<Identity, Status> {
        let caller = app.caller();
        self.apps
            .enter(&self.core, &caller, Gate::ActiveProfile, Instant::now())
            .await
    }

    async fn request(
        &self,
        scope: &str,
        args: &Dict,
        header: &Header<'_>,
        conn: &Connection,
    ) -> Opened {
        let Some(app) = AppCall::of(header, conn).await else {
            return Opened::refused(Status::NotAnApp);
        };
        let opened = match self.enter(&app).await {
            Ok(who) => with(&self.core, |door| {
                roms::request_access(door, &who, scope, || args_of(args), Instant::now())
            })
            .unwrap_or_else(|| Opened::refused(Status::Failed)),
            Err(status) => Opened::refused(status),
        };
        app.settle(&self.core, conn).await;
        opened
    }

    async fn list(
        &self,
        scope: &str,
        offset: u32,
        limit: u32,
        header: &Header<'_>,
        conn: &Connection,
    ) -> Result<Vec<Dict>, Status> {
        let app = AppCall::of(header, conn).await.ok_or(Status::NotAnApp)?;
        let page = async {
            let who = self.enter(&app).await?;
            roms::list_roms(&self.core, &*self.gd, &who, scope, offset, limit).await
        }
        .await;
        app.settle(&self.core, conn).await;
        page
    }

    #[cfg(target_os = "linux")]
    async fn open(
        &self,
        id: &str,
        max_fds: u32,
        header: &Header<'_>,
        conn: &Connection,
    ) -> Result<Vec<(String, Held<BusFd>)>, Status> {
        let app = AppCall::of(header, conn).await.ok_or(Status::NotAnApp)?;
        let set = async {
            let who = self.enter(&app).await?;
            roms::open_rom(&self.core, &*self.gd, &who, id, max_fds).await
        }
        .await;
        app.settle(&self.core, conn).await;
        Ok(set?.into_members())
    }

    #[cfg(target_os = "linux")]
    async fn open_art(
        &self,
        ids: Vec<String>,
        header: &Header<'_>,
        conn: &Connection,
    ) -> Result<Vec<ArtRecord>, Status> {
        let app = AppCall::of(header, conn).await.ok_or(Status::NotAnApp)?;
        let art = async {
            let who = self.enter(&app).await?;
            roms::open_rom_art(&self.core, &*self.gd, &who, ids).await
        }
        .await;
        app.settle(&self.core, conn).await;
        Ok(art?.into_records())
    }
}

/// A status and a list, the shape of ListRoms, OpenRom and OpenRomArt.
fn listed<T>(answer: Result<Vec<T>, Status>) -> (String, Vec<T>) {
    match answer {
        Ok(list) => (Status::Ok.as_str().to_owned(), list),
        Err(status) => (status.as_str().to_owned(), Vec::new()),
    }
}

/// The Roms interface. zbus has no fd type off Unix, so the host build serves no OpenRom and no
/// OpenRomArt; the contract test lists them as not built there. One macro holds the shared
/// methods, so both builds serve the same code (as ruya-gamedata's interface).
macro_rules! roms_interface {
    ($($linux_only:tt)*) => {
        #[interface(name = "org.ruyaos.Platform1.Roms")]
        impl<G: BusGameData> RomsIface<G> {
            /// The id is replied first; everything of the request is sent after that reply.
            async fn request_rom_access(
                &self,
                scope: &str,
                args: Dict,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, ResponseDispatchNotifier<String>) {
                let opened = self.request(scope, &args, &header, conn).await;
                let id = opened.request.clone();
                let request = if opened.status == Status::Ok {
                    let _ = self.opened.try_send(());
                    self.then_send(conn, id, Some(opened.request), opened.lookup)
                } else {
                    ResponseDispatchNotifier::new(id).0
                };
                (opened.status.as_str().to_owned(), request)
            }

            async fn cancel_rom_access(
                &self,
                request: &str,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> ResponseDispatchNotifier<String> {
                let status = as_app(&self.core, &header, conn, |s| s, |door, caller| {
                    roms::cancel_access(door, caller, request, Instant::now())
                })
                .await;
                self.then_send(conn, status.as_str().to_owned(), None, None)
            }

            async fn list_roms(
                &self,
                scope: &str,
                offset: u32,
                limit: u32,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, Vec<Dict>) {
                listed(self.list(scope, offset, limit, &header, conn).await)
            }

            #[zbus(signal)]
            pub async fn rom_access_response(
                emitter: &SignalEmitter<'_>,
                request: &str,
                status: &str,
                roms: &[String],
            ) -> zbus::Result<()>;

            #[zbus(signal)]
            pub async fn held_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

            $($linux_only)*
        }
    };
}

#[cfg(target_os = "linux")]
roms_interface! {
    /// The members' fds drop once the reply was sent, and only then their seat.
    async fn open_rom(
        &self,
        id: &str,
        max_fds: u32,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, Vec<(String, Held<BusFd>)>) {
        listed(self.open(id, max_fds, &header, conn).await)
    }

    /// The covers on "ok", none otherwise (never a placeholder); their fds drop once the reply was
    /// sent, and only then their seat.
    async fn open_rom_art(
        &self,
        ids: Vec<String>,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, Vec<ArtRecord>) {
        listed(self.open_art(ids, &header, conn).await)
    }
}

#[cfg(not(target_os = "linux"))]
roms_interface! {}

#[cfg(test)]
mod tests {
    use super::*;

    fn owned(v: Variant<'_>) -> OwnedVariant {
        OwnedVariant::try_from(v).expect("no fd")
    }

    #[test]
    fn args_are_read_by_type() {
        let mut dict = Dict::new();
        dict.insert("system".into(), owned(Variant::from("snes")));
        dict.insert("sha1s".into(), owned(Variant::from(vec!["a".to_owned()])));
        let args = args_of(&dict).expect("within the limits");
        assert_eq!(args["system"], ArgValue::Str("snes".into()));
        assert_eq!(args["sha1s"], ArgValue::Strs(vec!["a".into()]));
        // What the shell is shown reads back the same.
        assert_eq!(args_of(&args_dict(&args)), Ok(args));
        // A boolean is read; a value of another type is `Other` and copies nothing.
        let args = args_of(&one("several", Variant::from(true))).expect("a boolean");
        assert_eq!(args["several"], ArgValue::Bool(true));
        let args = args_of(&one("other", Variant::from(7u32))).expect("another type");
        assert_eq!(args["other"], ArgValue::Other);
    }

    fn one(key: &str, value: Variant<'_>) -> Dict {
        let mut dict = Dict::new();
        dict.insert(key.to_owned(), owned(value));
        dict
    }

    fn strings(n: usize, len: usize) -> Variant<'static> {
        Variant::from(vec!["a".repeat(len); n])
    }

    /// RUY-1369: `args` is bounded on the borrowed dict, key, string and array before any of it is
    /// copied; each over its limit is `invalid-argument`, each exactly at it passes.
    #[test]
    fn oversized_args_are_refused_before_they_are_copied() {
        const MIB: usize = 1 << 20;
        let refused = |dict: Dict| assert_eq!(args_of(&dict), Err(Status::InvalidArgument));

        let mut keys = Dict::new();
        for key in ["system", "several", "extra"] {
            keys.insert(key.to_owned(), owned(Variant::from("x")));
        }
        refused(keys);
        refused(one("sha1s", strings(MAX_SHA1S + 1, 40)));
        refused(one("sha1s", strings(100_000, 1)));
        refused(one(&"k".repeat(MIB), Variant::from("x")));
        refused(one("system", Variant::from("s".repeat(MIB))));
        refused(one("sha1s", strings(MAX_SHA1S, MIB)));

        // The boundaries still pass: two keys, sixteen SHA-1s, a key and a text at their limits.
        let mut two = one("system", Variant::from("s".repeat(MAX_ROM_ARG_TEXT)));
        two.insert("several".to_owned(), owned(Variant::from(false)));
        assert_eq!(args_of(&two).expect("two keys").len(), 2);
        let sha1s = args_of(&one("sha1s", strings(MAX_SHA1S, 40))).expect("sixteen");
        assert_eq!(sha1s["sha1s"], ArgValue::Strs(vec!["a".repeat(40); 16]));
        let key = "k".repeat(MAX_ROM_ARG_KEY);
        assert!(args_of(&one(&key, strings(1, MAX_ROM_ARG_TEXT))).is_ok());
    }

    /// RUY-1357 criterion 4 (Linux, CI): the fds of an OpenRom round trip, counted in
    /// /proc/self/fd, are all closed once the reply (a real zbus message with its own copies) is
    /// gone, on success and on every error path; the door keeps none. Only fds of this test's
    /// files are counted, so other tests running beside it do not disturb the count.
    #[cfg(target_os = "linux")]
    #[test]
    fn the_door_keeps_no_fd_after_an_open_rom() {
        use crate::door::tests::{World, APP};
        use crate::gamedata::fake::entry;
        use crate::roms::{open_rom, Roms, INTERFACE};
        use std::sync::atomic::{AtomicBool, Ordering};
        use std::sync::Mutex;

        struct Files {
            dir: tempfile::TempDir,
            fail: AtomicBool,
        }
        impl GameData for Files {
            type Value = OwnedVariant;
            type Record = Dict;
            type Fd = BusFd;
            async fn list_entries(
                &self,
                _: &Filter,
                _: u32,
                _: u32,
            ) -> Result<Vec<Entry<Dict>>, GameDataStatus> {
                Ok(Vec::new())
            }
            async fn set_held(&self, _: &str, _: &[String]) -> Result<(), GameDataStatus> {
                Ok(())
            }
            async fn open_entry(
                &self,
                _: &str,
                _: &str,
            ) -> Result<Vec<(String, BusFd)>, GameDataStatus> {
                let opened: Vec<(String, BusFd)> = ["a.cue", "a (1).bin", "a (2).bin"]
                    .iter()
                    .map(|name| {
                        let file = std::fs::File::open(self.dir.path().join(name)).expect("opens");
                        (
                            (*name).to_owned(),
                            BusFd::from(std::os::fd::OwnedFd::from(file)),
                        )
                    })
                    .collect();
                if self.fail.load(Ordering::SeqCst) {
                    return Err(GameDataStatus::Failed);
                }
                Ok(opened)
            }
            async fn open_art(&self, _: &[String]) -> Result<Vec<Cover<BusFd>>, GameDataStatus> {
                Ok(Vec::new())
            }
        }
        let files = Files {
            dir: tempfile::tempdir().expect("temp dir"),
            fail: AtomicBool::new(false),
        };
        for name in ["a.cue", "a (1).bin", "a (2).bin"] {
            std::fs::write(files.dir.path().join(name), name).expect("written");
        }
        let open_here = || {
            std::fs::read_dir("/proc/self/fd")
                .expect("/proc/self/fd")
                .filter_map(|e| std::fs::read_link(e.ok()?.path()).ok())
                .filter(|target| target.starts_with(files.dir.path()))
                .count()
        };

        let mut w = World::new();
        let (app, other) = (w.app(1, APP, "1"), w.app(1, APP, "2"));
        let mut f = w.door();
        f.door
            .registry_mut()
            .register_hooks(INTERFACE, Box::<Roms>::default())
            .expect("registers");
        assert_eq!(
            roms::grant_launch(
                &mut f.door,
                "p1",
                APP,
                &crate::door::tests::scope_of(APP, "1"),
                &entry(2),
            ),
            (Status::Ok, None)
        );
        let mut enter = |app: &crate::door::tests::App| {
            let who = f
                .door
                .identify_caller(&app.caller(), Gate::ActiveProfile, f.now);
            who.expect("an app")
        };
        let (app, other) = (enter(&app), enter(&other));
        let core = Mutex::new(f.door);
        let before = open_here();

        let open = |app: &crate::identity::Identity, max_fds: u32| {
            futures_lite::future::block_on(open_rom(&core, &files, app, &entry(2), max_fds))
        };
        let set = open(&app, 3).expect("its launch rom");
        let members = set.into_members();
        assert_eq!(open_here(), before + 3, "the reply's fds");
        let reply = zbus::Message::signal("/org/ruyaos/Platform1", "org.ruyaos.Test", "Reply")
            .build(&("ok", &members))
            .expect("built with its fds");
        // The peak of one call is 2N (limits::FD_COPIES): the members the door holds and the
        // message's own copies, until the reply is sent.
        assert_eq!(
            open_here(),
            before + 2 * 3,
            "the held members and the message's copies together"
        );
        drop(members);
        assert_eq!(
            open_here(),
            before + 3,
            "the message's copies until it was sent"
        );
        drop(reply);
        assert_eq!(open_here(), before, "success: the door keeps none");

        // Errors: GameData1 failed after opening; the instance holds none; a set over the app's bound.
        files.fail.store(true, Ordering::SeqCst);
        assert_eq!(open(&app, 3).err(), Some(Status::Failed));
        assert_eq!(open_here(), before, "failed: nothing kept");
        files.fail.store(false, Ordering::SeqCst);
        assert_eq!(open(&other, 3).err(), Some(Status::NotAllowed));
        assert_eq!(open_here(), before, "not-allowed: nothing kept");
        assert_eq!(open(&app, 2).err(), Some(Status::TooManyFds));
        assert_eq!(open_here(), before, "too-many-fds: nothing kept");
    }

    #[test]
    fn a_record_without_its_keys_is_not_an_entry() {
        let mut record = Dict::new();
        record.insert("id".into(), owned(Variant::from("0".repeat(32))));
        record.insert("system".into(), owned(Variant::from("snes")));
        assert!(entry_of(record.clone()).is_none(), "no hashes");
        let hashes: HashMap<String, String> = [("sha1".to_owned(), "ab".repeat(20))].into();
        record.insert("hashes".into(), owned(Variant::from(hashes)));
        let entry = entry_of(record).expect("an entry");
        assert_eq!(
            (
                entry.id.as_str(),
                entry.system.as_str(),
                entry.sha1.as_str()
            ),
            ("0".repeat(32).as_str(), "snes", "ab".repeat(20).as_str())
        );
    }
}
