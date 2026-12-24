//! The manager door on D-Bus (`org.ruyaos.Platform1.RomsManage`, ADR-048 A12.2, RUY-1365): a thin
//! adapter over the pure core (`roms_manage.rs`). It converts the bus's types, calls the core and
//! sends what the core's outbox holds ([`send_manage_notices`]). The interface is public and
//! first-party only (tagged experimental, open in the bus policy since RUY-1390; the core admits
//! the image's manager apps alone), and nothing of an argument is read before admission. Its
//! forwarded members go to GameData1 through the one client (`roms_dbus::GameDataClient`, its
//! `GameDataManage` here, RUY-1677), and what GameData1 announces reaches the apps through one
//! follower ([`watch_gamedata`] reads it off the bus, [`follow_gamedata`] runs
//! `roms_manage::Follower` and sends its signals). Two orders matter here and nowhere else:
//! - A request (`StartImport`, `Delete`, `Play`, `ChooseDefaultApp`) replies with its id first; the core keeps its
//!   `ManageResponse` back until that reply was sent (`roms_manage::replied`, through zbus's
//!   `ResponseDispatchNotifier`), whoever drains the outbox.
//! - A dict or a value argument is converted (bounded, then copied: `limits::MANAGE_ARGS`) only
//!   once the core admitted the caller ([`Unread`]): the order bucket, admit, cap, copy, parse.

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;
use std::time::Instant;

use async_executor::Executor;
use serde::de::DeserializeOwned;
use zbus::message::Header;
use zbus::object_server::{ResponseDispatchNotifier, SignalEmitter};
use zbus::zvariant::{OwnedValue, Type, Value};
use zbus::{interface, Connection, MatchRule, MessageStream};

use crate::dbus::{after_reply, as_app, AppCall, ManageIfaceSignals, Shared, OBJECT_PATH};
use crate::door::with;
use crate::gamedata::{
    Actor, Fix, GameDataManage, GameDataStatus, ManageFilter, Record, Setting, SystemCount,
};
use crate::library1::{DefaultApp, PlayWith};
use crate::limits::MANAGE_ARGS;
use crate::roms::{ArgValue, Args};
#[cfg(target_os = "linux")]
use crate::roms_dbus::ArtRecord;
use crate::roms_dbus::{
    answered as gamedata_answered, arg_value, args_dict, args_within, unicast, BusGameData, Dict,
    GameDataClient, GAMEDATA_NAME, GAMEDATA_PATH,
};
use crate::roms_manage::{
    self, Announced, Asked, Change, Follower, ManagePending, Notice, Signal, Unread,
};
use crate::Status;

/// A record the manager door serves, as the bus carries it (`a{sv}`).
pub type ManageRecord = Record<OwnedValue>;

/// GameData1's manager side the adapter serves from: the bus client, or the developer mock's
/// collection. It is the ROM door's GameData1 too ([`BusGameData`]): the manager's OpenArt is
/// GameData1's one OpenArt (RUY-1834).
pub trait BusManage: GameDataManage<Value = OwnedValue> + BusGameData {}
impl<T: GameDataManage<Value = OwnedValue> + BusGameData> BusManage for T {}

// ---- GameData1's manage methods on the bus (the one client, `roms_dbus::GameDataClient`) ----

/// GameData1's reply `(status, value)`: the value when "ok", else its status; a reply of another
/// shape is `failed` (fail closed).
fn reply_value<T: DeserializeOwned + Type>(
    member: &str,
    reply: &zbus::Message,
) -> Result<T, GameDataStatus> {
    let (status, value): (String, T) = reply.body().deserialize().map_err(|err| {
        eprintln!("ruya-platform: GameData1.{member}: not its shape: {err}");
        GameDataStatus::Failed
    })?;
    gamedata_answered(member, &status)?;
    Ok(value)
}

/// GameData1's reply `(status)`.
fn reply_status(member: &str, reply: &zbus::Message) -> Result<(), GameDataStatus> {
    let status: String = reply.body().deserialize().map_err(|err| {
        eprintln!("ruya-platform: GameData1.{member}: not its shape: {err}");
        GameDataStatus::Failed
    })?;
    gamedata_answered(member, &status)
}

/// `ManageList`'s filter as GameData1 takes it: the keys that are set.
fn manage_filter_dict(filter: &ManageFilter) -> HashMap<&'static str, Value<'static>> {
    let mut dict = HashMap::new();
    for (key, value) in [
        ("system", &filter.system),
        ("location", &filter.location),
        ("state", &filter.state),
    ] {
        if let Some(value) = value {
            dict.insert(key, Value::from(value.clone()));
        }
    }
    if let Some(ids) = &filter.ids {
        dict.insert("ids", Value::from(ids.clone()));
    }
    dict
}

/// `FixMatch`'s fix as GameData1 takes it: its one key.
fn fix_dict(fix: &Fix) -> HashMap<&'static str, Value<'static>> {
    let (key, value) = match fix {
        Fix::Match(m) => ("match", m),
        Fix::Title(t) => ("title", t),
    };
    HashMap::from([(key, Value::from(value.clone()))])
}

/// `CancelJob`'s arguments in GameData1's order: the job, then the actor the door identified
/// (its profile and whether Profiles1 names it an admin; A12.2 point 1), never a value of the
/// app's.
fn cancel_job_args<'a>(job: &'a str, actor: &'a Actor) -> (&'a str, &'a str, bool) {
    (job, actor.profile.as_str(), actor.admin)
}

impl GameDataManage for GameDataClient {
    type Value = OwnedValue;

    async fn manage_list(
        &self,
        filter: &ManageFilter,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<ManageRecord>, GameDataStatus> {
        let body = (manage_filter_dict(filter), offset, limit);
        reply_value("ManageList", &self.call("ManageList", &body).await?)
    }
    async fn manage_systems(&self) -> Result<Vec<SystemCount>, GameDataStatus> {
        reply_value("ManageSystems", &self.call("ManageSystems", &()).await?)
    }
    async fn candidates(&self, id: &str, query: &str) -> Result<Vec<ManageRecord>, GameDataStatus> {
        reply_value("Candidates", &self.call("Candidates", &(id, query)).await?)
    }
    async fn fix_match(&self, id: &str, fix: &Fix) -> Result<(), GameDataStatus> {
        reply_status(
            "FixMatch",
            &self.call("FixMatch", &(id, fix_dict(fix))).await?,
        )
    }
    async fn set_system(
        &self,
        ids: &[String],
        system: &str,
    ) -> Result<Vec<ManageRecord>, GameDataStatus> {
        let body = (ids, system);
        reply_value("SetSystem", &self.call("SetSystem", &body).await?)
    }
    async fn get_settings(&self) -> Result<ManageRecord, GameDataStatus> {
        reply_value("GetSettings", &self.call("GetSettings", &()).await?)
    }
    async fn set_setting(&self, setting: Setting) -> Result<(), GameDataStatus> {
        let body = match setting {
            Setting::Artwork(on) => ("artwork", Value::from(on)),
        };
        reply_status("SetSetting", &self.call("SetSetting", &body).await?)
    }
    async fn list_jobs(&self) -> Result<Vec<(String, ManageRecord)>, GameDataStatus> {
        reply_value("ListJobs", &self.call("ListJobs", &()).await?)
    }
    async fn cancel_job(&self, id: &str, actor: &Actor) -> Result<(), GameDataStatus> {
        let body = cancel_job_args(id, actor);
        reply_status("CancelJob", &self.call("CancelJob", &body).await?)
    }
    async fn import_available(&self) -> Result<bool, GameDataStatus> {
        reply_value("ImportAvailable", &self.call("ImportAvailable", &()).await?)
    }
    async fn list_locations(&self) -> Result<Vec<ManageRecord>, GameDataStatus> {
        reply_value("ListLocations", &self.call("ListLocations", &()).await?)
    }
    async fn delete_artwork(&self) -> Result<(), GameDataStatus> {
        reply_status("DeleteArtwork", &self.call("DeleteArtwork", &()).await?)
    }
}

// ---- following GameData1 (A12.2 point 5) ----

/// One of GameData1's signals as the follower takes it; `None` for another member or a body not
/// of its shape (logged).
fn announced_of(msg: &zbus::Message) -> Option<Announced<OwnedValue>> {
    let header = msg.header();
    let member = header.member()?.as_str().to_owned();
    let body = msg.body();
    let read = match member.as_str() {
        "EntriesChanged" => body
            .deserialize::<(Vec<String>, Vec<String>, Vec<String>, Vec<String>)>()
            .map(
                |(added, removed, changed, behind)| Announced::EntriesChanged {
                    added,
                    removed,
                    changed,
                    behind,
                },
            ),
        "JobChanged" => body
            .deserialize::<(String, ManageRecord)>()
            .map(|(owner, job)| Announced::JobChanged { owner, job }),
        "ImportAvailableChanged" => body
            .deserialize::<bool>()
            .map(Announced::ImportAvailableChanged),
        "LocationsChanged" => body
            .deserialize::<()>()
            .map(|()| Announced::LocationsChanged),
        _ => return None,
    };
    read.map_err(|err| eprintln!("ruya-platform: GameData1.{member}: not its shape: {err}"))
        .ok()
}

/// Reads what GameData1 announces off the bus into `to`, for as long as the bus is up: its
/// EntriesChanged, JobChanged, ImportAvailableChanged and LocationsChanged (the four the bus policy lets this user
/// receive: `signal_followers`) and a new owner of its name (`Restarted`). Both matches are set up
/// before anything is read, so nothing between them is missed.
pub async fn watch_gamedata(
    connection: Connection,
    to: async_channel::Sender<Announced<OwnedValue>>,
) {
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .and_then(|b| b.member("NameOwnerChanged"))
        .and_then(|b| b.arg(0, GAMEDATA_NAME))
        .map(|b| b.build());
    let signals = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(GAMEDATA_NAME)
        .and_then(|b| b.path(GAMEDATA_PATH))
        .and_then(|b| b.interface(GAMEDATA_NAME))
        .map(|b| b.build());
    let owner = match owner {
        Ok(rule) => MessageStream::for_match_rule(rule, &connection, None).await,
        Err(err) => Err(err),
    };
    let signals = match signals {
        Ok(rule) => MessageStream::for_match_rule(rule, &connection, None).await,
        Err(err) => Err(err),
    };
    let new_owner = async {
        let mut stream = match owner {
            Ok(stream) => stream,
            Err(err) => {
                return eprintln!(
                    "ruya-platform: cannot follow GameData1's restarts, the manager apps are not told: {err}"
                )
            }
        };
        while let Some(msg) = futures_lite::StreamExt::next(&mut stream).await {
            let new = msg.ok().and_then(|m| {
                m.body()
                    .deserialize::<(String, String, String)>()
                    .ok()
                    .map(|(_, _, new)| new)
            });
            if new.is_some_and(|new| !new.is_empty())
                && to.send(Announced::Restarted).await.is_err()
            {
                return;
            }
        }
    };
    let announced = async {
        let mut stream = match signals {
            Ok(stream) => stream,
            Err(err) => {
                return eprintln!(
                    "ruya-platform: cannot follow GameData1's signals, the manager apps are not told: {err}"
                )
            }
        };
        while let Some(msg) = futures_lite::StreamExt::next(&mut stream).await {
            let Some(announced) = msg.ok().as_ref().and_then(announced_of) else {
                continue;
            };
            if to.send(announced).await.is_err() {
                return;
            }
        }
    };
    futures_lite::future::zip(new_owner, announced).await;
}

/// Sends `signals`, each to its connections alone (unicast: the message names its destination).
pub async fn send_signals(conn: &Connection, signals: Vec<Signal<OwnedValue>>) {
    for signal in signals {
        let Ok(emitter) = SignalEmitter::new(conn, OBJECT_PATH) else {
            continue;
        };
        for (name, to) in unicast(&emitter, &signal.names) {
            let sent = match &signal.change {
                Change::Entries([added, removed, changed]) => {
                    to.entries_changed(added, removed, changed).await
                }
                Change::Job(job) => to.job_changed(job).await,
                Change::ImportAvailable(available) => to.import_available_changed(*available).await,
                Change::Locations => to.locations_changed().await,
            };
            if let Err(err) = sent {
                eprintln!("ruya-platform: a RomsManage signal not sent to {name}: {err}");
            }
        }
    }
}

/// The manager door's one follower of GameData1 (`roms_manage::Follower`), for as long as
/// `announced` is open: each announcement as it comes, a held job change when its interval is
/// over, each sent to the admitted manager apps of that moment. `gd` is asked only when
/// GameData1's name has a new owner (the re-read).
pub async fn follow_gamedata<M: BusManage>(
    conn: Connection,
    core: Shared,
    gd: Arc<M>,
    announced: async_channel::Receiver<Announced<OwnedValue>>,
) {
    let mut follower = Follower::default();
    loop {
        let next = follower.next_due();
        let came = futures_lite::future::or(async { Some(announced.recv().await) }, async {
            match next {
                Some(at) => {
                    async_io::Timer::at(at).await;
                    None
                }
                None => std::future::pending().await,
            }
        })
        .await;
        let signals = match came {
            Some(Ok(a)) => follower.take(&core, &*gd, a, Instant::now()).await,
            Some(Err(_)) => return,
            None => follower.due(&core, Instant::now()),
        };
        send_signals(&conn, signals).await;
    }
}

/// A manager door dict (`ListEntries`' filter, `StartImport`'s args, `FixMatch`'s fix), read
/// within [`MANAGE_ARGS`] once the caller is admitted.
impl Unread<Args> for Dict {
    fn read(&self) -> Result<Args, Status> {
        args_within(self, &MANAGE_ARGS)
    }
}

/// `SetSetting`'s value, read within [`MANAGE_ARGS`] once the caller is admitted.
impl Unread<ArgValue> for OwnedValue {
    fn read(&self) -> Result<ArgValue, Status> {
        arg_value(self, &MANAGE_ARGS)
    }
}

/// The ManageRequest record of `ListAccessRequests` (Platform1.xml): ManageRequested's arguments.
pub fn manage_request_record(p: &ManagePending) -> Dict {
    let entries = [
        ("request", Value::from(p.request.clone())),
        ("profile", Value::from(p.profile.clone())),
        ("app", Value::from(p.app.clone())),
        ("action", Value::from(p.action.clone())),
        ("args", Value::from(args_dict(&p.args))),
    ];
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedValue::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

/// Sends what the manager door's outbox held: each `ManageResponse` to the instance's connections
/// alone (unicast: the message names its destination), `ManageRequested` and `ManageClosed` as
/// Manage's broadcasts, which the bus policy lets only root and ruya-shell receive.
pub async fn send_manage_notices(conn: &Connection, notices: Vec<Notice>) {
    for notice in notices {
        let Ok(emitter) = SignalEmitter::new(conn, OBJECT_PATH) else {
            continue;
        };
        let sent = match &notice {
            Notice::Response {
                names,
                request,
                status,
                job,
            } => {
                for (name, to) in unicast(&emitter, names) {
                    let sent = to.manage_response(request, status.as_str(), job).await;
                    if let Err(err) = sent {
                        eprintln!("ruya-platform: ManageResponse not sent to {name}: {err}");
                    }
                }
                Ok(())
            }
            Notice::Requested(p) => {
                emitter
                    .manage_requested(
                        &p.request,
                        &p.profile,
                        &p.app,
                        &p.action,
                        &args_dict(&p.args),
                    )
                    .await
            }
            Notice::Closed { request, by } => emitter.manage_closed(request, by.as_str()).await,
        };
        if let Err(err) = sent {
            eprintln!("ruya-platform: {notice:?} not sent: {err}");
        }
    }
}

/// Drains the manager door's outbox and sends it.
pub async fn send_manage_pending(core: &Shared, conn: &Connection) {
    let notices = with(core, roms_manage::drain).unwrap_or_default();
    send_manage_notices(conn, notices).await;
}

/// `org.ruyaos.Platform1.RomsManage` over the core, `M`, GameData1's manager side, and `L`, what
/// Library1 says of the apps that play. `after` runs
/// what follows a request's reply; `opened` wakes `roms_dbus::watch_requests`, the one timer of
/// both ROM doors' requests.
pub struct RomsManageIface<M, L> {
    core: Shared,
    gd: Arc<M>,
    library: Arc<L>,
    after: Arc<Executor<'static>>,
    opened: async_channel::Sender<()>,
}

/// Runs the async `$body` for the message's sender (`$caller`, its credentials from the bus),
/// then settles its name (`AppCall::settle`); `$refused(not-an-app)` without credentials.
macro_rules! for_app {
    ($self:ident, $header:expr, $conn:expr, $refused:expr, |$caller:ident| $body:expr) => {{
        match AppCall::of($header, $conn).await {
            None => $refused(Status::NotAnApp),
            Some(app) => {
                let $caller = app.caller();
                let answer = $body.await;
                app.settle(&$self.core, $conn).await;
                answer
            }
        }
    }};
}

/// A status and a value, the shape of most members: the value's default unless `ok`.
fn answered<T: Default>(answer: Result<T, Status>) -> (String, T) {
    match answer {
        Ok(value) => (Status::Ok.as_str().to_owned(), value),
        Err(status) => (status.as_str().to_owned(), T::default()),
    }
}

impl<M: BusManage, L: PlayWith + 'static> RomsManageIface<M, L> {
    pub fn new(
        core: Shared,
        gd: Arc<M>,
        library: Arc<L>,
        after: Arc<Executor<'static>>,
        opened: async_channel::Sender<()>,
    ) -> Self {
        RomsManageIface {
            core,
            gd,
            library,
            after,
            opened,
        }
    }

    /// A request from the message's sender: its id is replied first, and only once that reply
    /// was sent may its `ManageResponse` go (`roms_manage::replied`); the shell is told then.
    async fn request(
        &self,
        asked: Asked<'_>,
        header: &Header<'_>,
        conn: &Connection,
    ) -> (String, ResponseDispatchNotifier<String>) {
        let opened = as_app(&self.core, header, conn, Err, |door, caller| {
            roms_manage::request(door, caller, asked, Instant::now())
        })
        .await;
        self.reply(opened, conn)
    }

    /// The reply of a request that `opened`, or was refused; what follows it is sent after it.
    fn reply(
        &self,
        opened: Result<String, Status>,
        conn: &Connection,
    ) -> (String, ResponseDispatchNotifier<String>) {
        let (status, id) = match opened {
            Ok(id) => (Status::Ok, id),
            Err(status) => (status, String::new()),
        };
        let reply = if status == Status::Ok {
            let _ = self.opened.try_send(());
            let (core, conn, request) = (self.core.clone(), conn.clone(), id.clone());
            after_reply(&self.after, id, async move {
                with(&core, |door| roms_manage::replied(door, &request));
                send_manage_pending(&core, &conn).await;
            })
        } else {
            ResponseDispatchNotifier::new(id).0
        };
        (status.as_str().to_owned(), reply)
    }

    /// OpenArt's covers, their fds holding the call's seat until they were sent (RUY-1834).
    #[cfg(target_os = "linux")]
    async fn art(
        &self,
        ids: Vec<String>,
        header: &Header<'_>,
        conn: &Connection,
    ) -> Result<Vec<ArtRecord>, Status> {
        let art = for_app!(self, header, conn, Err, |caller| {
            roms_manage::open_art(&self.core, &*self.gd, &caller, ids, Instant::now())
        })?;
        Ok(art.into_records())
    }
}

/// The RomsManage interface. zvariant has no fd type off Unix, so the host build serves no OpenArt
/// (as the Roms interface serves no OpenRom there); the contract test lists it as not built there.
/// One macro holds the shared methods, so both builds serve the same code.
macro_rules! roms_manage_interface {
    ($($linux_only:tt)*) => {
        #[interface(name = "org.ruyaos.Platform1.RomsManage")]
        impl<M: BusManage, L: PlayWith + 'static> RomsManageIface<M, L> {
            async fn list_entries(
                &self,
                filter: Dict,
                offset: u32,
                limit: u32,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, Vec<ManageRecord>) {
                answered(for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::list_entries(
                        &self.core,
                        &*self.gd,
                        &caller,
                        &filter,
                        offset,
                        limit,
                        Instant::now(),
                    )
                }))
            }

            async fn list_systems(
                &self,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, Vec<SystemCount>) {
                answered(for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::list_systems(&self.core, &*self.gd, &caller, Instant::now())
                }))
            }

            async fn candidates(
                &self,
                id: &str,
                query: &str,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, Vec<ManageRecord>) {
                answered(for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::candidates(&self.core, &*self.gd, &caller, id, query, Instant::now())
                }))
            }

            async fn fix_match(
                &self,
                id: &str,
                fix: Dict,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> String {
                let status = for_app!(self, &header, conn, |s| s, |caller| {
                    roms_manage::fix_match(&self.core, &*self.gd, &caller, id, &fix, Instant::now())
                });
                status.as_str().to_owned()
            }

            async fn set_system(
                &self,
                ids: Vec<String>,
                system: &str,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, Vec<ManageRecord>) {
                answered(for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::set_system(&self.core, &*self.gd, &caller, &ids, system, Instant::now())
                }))
            }

            /// The id is replied first; everything of the request is sent after that reply.
            async fn delete(
                &self,
                ids: Vec<String>,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, ResponseDispatchNotifier<String>) {
                self.request(Asked::Delete(&ids), &header, conn).await
            }

            /// As [`Self::delete`].
            async fn start_import(
                &self,
                args: Dict,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, ResponseDispatchNotifier<String>) {
                self.request(Asked::StartImport(&args), &header, conn).await
            }

            /// As [`Self::delete`]: the door only forwards; the shell starts the game (A12.1 point 2).
            async fn play(
                &self,
                id: &str,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, ResponseDispatchNotifier<String>) {
                self.request(Asked::Play(id), &header, conn).await
            }

            async fn has_app(
                &self,
                id: &str,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, bool) {
                answered(for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::has_app(&self.core, &*self.library, &caller, id, Instant::now())
                }))
            }

            async fn default_app(
                &self,
                system: &str,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, String, bool, bool) {
                let (status, apps) = answered(for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::default_app(&self.core, &*self.library, &caller, system, Instant::now())
                }));
                let DefaultApp { name, chosen } = apps.default.unwrap_or_default();
                (status, name, chosen, apps.installed)
            }

            /// As [`Self::delete`], once Library1 said that it knows the system.
            async fn choose_default_app(
                &self,
                system: &str,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, ResponseDispatchNotifier<String>) {
                let opened = for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::request_default_app(
                        &self.core,
                        &*self.library,
                        &caller,
                        system,
                        Instant::now(),
                    )
                });
                self.reply(opened, conn)
            }

            async fn list_locations(
                &self,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, Vec<ManageRecord>) {
                answered(for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::list_locations(&self.core, &*self.gd, &caller, Instant::now())
                }))
            }

            async fn get_settings(
                &self,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, ManageRecord) {
                answered(for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::get_settings(&self.core, &*self.gd, &caller, Instant::now())
                }))
            }

            async fn set_setting(
                &self,
                key: &str,
                value: OwnedValue,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> String {
                let status = for_app!(self, &header, conn, |s| s, |caller| {
                    roms_manage::set_setting(&self.core, &*self.gd, &caller, key, &value, Instant::now())
                });
                status.as_str().to_owned()
            }

            async fn list_jobs(
                &self,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, Vec<ManageRecord>) {
                answered(for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::list_jobs(&self.core, &*self.gd, &caller, Instant::now())
                }))
            }

            async fn cancel_job(
                &self,
                job: &str,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> String {
                let status = for_app!(self, &header, conn, |s| s, |caller| {
                    roms_manage::cancel_job(&self.core, &*self.gd, &caller, job, Instant::now())
                });
                status.as_str().to_owned()
            }

            async fn import_available(
                &self,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> (String, bool) {
                answered(for_app!(self, &header, conn, Err, |caller| {
                    roms_manage::import_available(&self.core, &*self.gd, &caller, Instant::now())
                }))
            }

            async fn delete_artwork(
                &self,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> String {
                let status = for_app!(self, &header, conn, |s| s, |caller| {
                    roms_manage::delete_artwork(&self.core, &*self.gd, &caller, Instant::now())
                });
                status.as_str().to_owned()
            }

            #[zbus(signal)]
            pub async fn manage_response(
                emitter: &SignalEmitter<'_>,
                request: &str,
                status: &str,
                job: &str,
            ) -> zbus::Result<()>;

            /// GameData1's EntriesChanged passed on ([`follow_gamedata`]) through
            /// `roms_manage::entries_changed` to `roms_manage::recipients`; all three empty after a
            /// restart of GameData1 ("list again").
            #[zbus(signal)]
            pub async fn entries_changed(
                emitter: &SignalEmitter<'_>,
                added: &[String],
                removed: &[String],
                changed: &[String],
            ) -> zbus::Result<()>;

            /// GameData1's JobChanged passed on ([`follow_gamedata`]), paced by `roms_manage::JobPacer`
            /// and rebuilt per recipient's profile (`roms_manage::served_job`).
            #[zbus(signal)]
            pub async fn job_changed(
                emitter: &SignalEmitter<'_>,
                job: &BTreeMap<String, OwnedValue>,
            ) -> zbus::Result<()>;

            /// GameData1's LocationsChanged passed on ([`follow_gamedata`]): never while "internal" is
            /// the only location.
            #[zbus(signal)]
            pub async fn locations_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

            /// GameData1's ImportAvailableChanged passed on ([`follow_gamedata`]); also after a restart
            /// of GameData1, with what ImportAvailable answers then.
            #[zbus(signal)]
            pub async fn import_available_changed(
                emitter: &SignalEmitter<'_>,
                available: bool,
            ) -> zbus::Result<()>;

            $($linux_only)*
        }
    };
}

#[cfg(target_os = "linux")]
roms_manage_interface! {
    /// The covers on "ok", none otherwise (never a placeholder); their fds drop once the reply was
    /// sent, and only then their seat.
    async fn open_art(
        &self,
        ids: Vec<String>,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, Vec<ArtRecord>) {
        answered(self.art(ids, &header, conn).await)
    }
}

#[cfg(not(target_os = "linux"))]
roms_manage_interface! {}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::gamedata::RecordValue;
    use crate::limits::{MAX_PAGE, MAX_QUERY};

    fn owned(v: Value<'_>) -> OwnedValue {
        OwnedValue::try_from(v).expect("no fd")
    }

    fn ids(n: usize) -> OwnedValue {
        owned(Value::from(
            (0..n).map(|i| format!("{i:032x}")).collect::<Vec<_>>(),
        ))
    }

    /// The manager door's dicts are read within `MANAGE_ARGS`: a filter of 500 ids and its four
    /// keys pass, a 501st id, a fifth key and a text over 256 bytes are `invalid-argument`.
    #[test]
    fn a_manage_dict_is_read_within_its_bounds() {
        let mut filter = Dict::new();
        filter.insert("ids".into(), ids(MAX_PAGE as usize));
        for key in ["system", "location", "state"] {
            filter.insert(key.into(), owned(Value::from("x")));
        }
        let read = Unread::<Args>::read(&filter).expect("within the bounds");
        assert_eq!(read.len(), 4);
        let mut more = filter.clone();
        more.insert("fifth".into(), owned(Value::from("x")));
        assert_eq!(Unread::<Args>::read(&more), Err(Status::InvalidArgument));
        filter.insert("ids".into(), ids(MAX_PAGE as usize + 1));
        assert_eq!(Unread::<Args>::read(&filter), Err(Status::InvalidArgument));
        let title =
            |n: usize| -> Dict { [("title".to_owned(), owned(Value::from("t".repeat(n))))].into() };
        assert!(Unread::<Args>::read(&title(MAX_QUERY)).is_ok());
        assert_eq!(
            Unread::<Args>::read(&title(MAX_QUERY + 1)),
            Err(Status::InvalidArgument)
        );
        assert_eq!(
            Unread::<ArgValue>::read(&owned(Value::from(true))),
            Ok(ArgValue::Bool(true))
        );
    }

    /// A message with `body`, as GameData1's reply or signal carries it (a bus-less stand-in: the
    /// client reads only the body, and the follower the member too).
    fn message<B: serde::Serialize + zbus::zvariant::DynamicType>(
        member: &str,
        body: &B,
    ) -> zbus::Message {
        zbus::Message::signal(GAMEDATA_PATH, GAMEDATA_NAME, member)
            .expect("a message")
            .build(body)
            .expect("built")
    }

    /// RUY-1677: the client maps each of GameData1's statuses to its own (`ok` gives the value),
    /// and a status GameData1's header lacks, or a reply of another shape, is `failed` (fail
    /// closed); the door maps those on (`roms_manage::forwarded`).
    #[test]
    fn the_client_maps_gamedata1s_statuses_and_fails_closed() {
        for status in GameDataStatus::ALL {
            let jobs: Vec<(String, ManageRecord)> = vec![("p1".into(), ManageRecord::new())];
            let read: Result<Vec<(String, ManageRecord)>, _> =
                reply_value("ListJobs", &message("ListJobs", &(status.as_str(), jobs)));
            match status {
                GameDataStatus::Ok => assert_eq!(read.map(|j| j[0].0.clone()), Ok("p1".into())),
                other => assert_eq!(read.map(|_| ()), Err(other), "{other:?}"),
            }
            let only = reply_status("CancelJob", &message("CancelJob", &(status.as_str(),)));
            let want = if status == GameDataStatus::Ok {
                Ok(())
            } else {
                Err(status)
            };
            assert_eq!(only, want, "{status:?}");
        }
        assert_eq!(
            reply_status("CancelJob", &message("CancelJob", &("rate-limited",))),
            Err(GameDataStatus::Failed),
            "a status GameData1's header lacks"
        );
        let wrong: Result<bool, _> = reply_value(
            "ImportAvailable",
            &message("ImportAvailable", &("ok", 1u32)),
        );
        assert_eq!(
            wrong,
            Err(GameDataStatus::Failed),
            "a reply of another shape"
        );
        let available: Result<bool, _> = reply_value(
            "ImportAvailable",
            &message("ImportAvailable", &("ok", true)),
        );
        assert_eq!(available, Ok(true));
    }

    /// RUY-1677: CancelJob goes to GameData1 as (job, profile, admin), GameData1.xml's order and
    /// types, the actor being the door's ([`Actor`], from Profiles1), never an argument of the
    /// app's (RomsManage's CancelJob takes the job alone).
    #[test]
    fn cancel_job_sends_the_doors_actor_in_gamedata1s_order() {
        let actor = Actor {
            profile: "p2".into(),
            admin: false,
        };
        let args = cancel_job_args("job-7", &actor);
        assert_eq!(args, ("job-7", "p2", false));
        let gamedata =
            ruya_contract_test::parse(include_str!("../../../api/dbus/org.ruyaos.GameData1.xml"))
                .expect("parses");
        let want = &gamedata["org.ruyaos.GameData1"]["method CancelJob"];
        fn signature_of<T: Type>(_: &T) -> String {
            T::SIGNATURE.to_string()
        }
        let ins: Vec<String> = signature_of(&args)
            .trim_start_matches('(')
            .trim_end_matches(')')
            .chars()
            .map(|c| format!("in:{c}"))
            .collect();
        assert_eq!(*want, format!("({}, out:s)", ins.join(", ")));
        let platform =
            ruya_contract_test::parse(include_str!("../../../api/dbus/org.ruyaos.Platform1.xml"))
                .expect("parses");
        assert_eq!(
            platform["org.ruyaos.Platform1.RomsManage"]["method CancelJob"], "(in:s, out:s)",
            "the app names the job only"
        );
    }

    /// RUY-1677: the follower reads GameData1's three signals by member; another member is not
    /// announced.
    #[test]
    fn gamedata1s_signals_are_read_by_member() {
        let ids = |s: &str| vec![s.to_owned()];
        let sent = message(
            "EntriesChanged",
            &(ids("a"), ids("r"), Vec::<String>::new(), ids("b")),
        );
        let gamedata =
            ruya_contract_test::parse(include_str!("../../../api/dbus/org.ruyaos.GameData1.xml"))
                .expect("parses");
        assert_eq!(
            gamedata["org.ruyaos.GameData1"]["signal EntriesChanged"],
            "(as, as, as, as)"
        );
        match announced_of(&sent) {
            Some(Announced::EntriesChanged {
                added,
                removed,
                changed,
                behind,
            }) => assert_eq!(
                (added, removed, changed, behind),
                (ids("a"), ids("r"), vec![], ids("b"))
            ),
            other => panic!("{other:?}"),
        }
        let job: ManageRecord = [("id".to_owned(), owned(Value::from("job-1")))].into();
        match announced_of(&message("JobChanged", &("p1", job))) {
            Some(Announced::JobChanged { owner, job }) => {
                assert_eq!(owner, "p1");
                assert_eq!(job["id"].text(), Some("job-1"));
            }
            other => panic!("{other:?}"),
        }
        assert!(matches!(
            announced_of(&message("ImportAvailableChanged", &(true,))),
            Some(Announced::ImportAvailableChanged(true))
        ));
        assert!(matches!(
            announced_of(&message("LocationsChanged", &())),
            Some(Announced::LocationsChanged)
        ));
        assert!(announced_of(&message("Other", &(true,))).is_none());
        assert!(
            announced_of(&message("JobChanged", &(true,))).is_none(),
            "not its shape"
        );
    }

    /// RUY-1677: `ManageList`'s filter and `FixMatch`'s fix reach GameData1 with the keys its
    /// XML names, only the ones set.
    #[test]
    fn the_filter_and_the_fix_carry_their_keys() {
        let filter = ManageFilter {
            system: Some("snes".into()),
            ids: Some(vec!["x".into()]),
            location: None,
            state: Some("unidentified".into()),
        };
        let keys: BTreeMap<_, _> = manage_filter_dict(&filter)
            .into_iter()
            .map(|(k, v)| (k, v.value_signature().to_string()))
            .collect();
        assert_eq!(
            keys,
            BTreeMap::from([
                ("ids", "as".into()),
                ("state", "s".into()),
                ("system", "s".into())
            ])
        );
        assert!(manage_filter_dict(&ManageFilter::default()).is_empty());
        for (fix, key) in [
            (Fix::Match("m".into()), "match"),
            (Fix::Title("t".into()), "title"),
        ] {
            let dict = fix_dict(&fix);
            assert_eq!(dict.keys().copied().collect::<Vec<_>>(), [key]);
        }
    }
}
