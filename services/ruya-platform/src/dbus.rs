//! org.ruyaos.Platform1 on D-Bus. Thin adapter: it asks the bus who the caller is
//! (`GetConnectionCredentials`, `GetConnectionUnixUser`), calls the core and sends the signals;
//! every rule is in `door.rs`, `lifecycle.rs` and `roms.rs`. It also follows the bus (a unique
//! name that leaves) and Profiles1 (which profiles exist, which is active). The Players interface is
//! `players_dbus.rs`; the Roms interface and the GameData1 client are `roms_dbus.rs`, the manager door `roms_manage_dbus.rs`; Manage's
//! members of both ROM doors are here.

use std::future::Future;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use async_executor::Executor;
use zbus::fdo::{ConnectionCredentials, DBusProxy};
use zbus::message::Header;
use zbus::names::{BusName, UniqueName};
use zbus::object_server::{ResponseDispatchNotifier, SignalEmitter};
use zbus::{interface, Connection, MatchRule, MessageStream};

use crate::builds::AppList;
use crate::door::{may_manage, may_notify, with, Manager};
use crate::identity::Caller;
use crate::lifecycle::{self, Event};
use crate::players_dbus::send_players_changed;
use crate::roms::Lookup;
use crate::roms_dbus::{request_record, run_lookup, send_notices, send_pending, BusGameData, Dict};
use crate::roms_manage_dbus::{manage_request_record, send_manage_notices, send_manage_pending};
use crate::{roms, roms_manage};
use crate::{Platform, Status};

/// `reply` for the caller, and `then` on `after` once that reply was sent: the one way a method of
/// this service sends what follows its reply. zbus fires when it drops the notifier, so `then` runs
/// too when the reply is never sent (a caller that asked for none, a send that failed).
pub(crate) fn after_reply<R>(
    after: &Executor<'static>,
    reply: R,
    then: impl Future<Output = ()> + Send + 'static,
) -> ResponseDispatchNotifier<R> {
    let (reply, sent) = ResponseDispatchNotifier::new(reply);
    after
        .spawn(async move {
            sent.await;
            then.await;
        })
        .detach();
    reply
}

pub const BUS_NAME: &str = "org.ruyaos.Platform1";
pub const OBJECT_PATH: &str = "/org/ruyaos/Platform1";
/// While Profiles1 does not answer it is asked again this often.
const PROFILES_RETRY: Duration = Duration::from_secs(5);
/// How long the start-up waits for the first answer of Profiles1 before it takes the name
/// anyway (`watch_profiles`): a new owner of the name gets ruya-session's launch records at once
/// (ADR-048 A15 amendment k.1, RUY-1640), and a record names a profile, which must be known by
/// then. When Profiles1 does not answer in time the name is taken without the profiles: the
/// records sent then are refused and those runs go on without one (fail closed).
pub const PROFILES_FIRST_WAIT: Duration = Duration::from_secs(5);

pub type Shared = Arc<Mutex<Platform>>;

/// How `Manage` callers are checked: by uid on the system bus; not at all with `--session`
/// (development, logged at start).
#[derive(Debug, Clone, Copy)]
pub struct Checks {
    pub enforce: bool,
    /// The uid of `ruya-shell`, `None` when it could not be found (then root only).
    pub shell_uid: Option<u32>,
}

async fn credentials(
    conn: &Connection,
    sender: &UniqueName<'_>,
) -> zbus::Result<ConnectionCredentials> {
    let bus = DBusProxy::new(conn).await?;
    Ok(bus
        .get_connection_credentials(BusName::Unique(sender.clone()))
        .await?)
}

/// The core's view of the credentials. The pidfd stays open in `creds` while the core reads it.
fn caller_of<'a>(name: &'a str, creds: &ConnectionCredentials) -> Caller<'a> {
    #[cfg(unix)]
    let pidfd = {
        use std::os::fd::AsRawFd;
        creds.process_fd().map(|fd| fd.as_raw_fd())
    };
    #[cfg(not(unix))]
    let pidfd = None;
    Caller {
        name,
        uid: creds.unix_user_id(),
        pid: creds.process_id(),
        pidfd,
    }
}

/// An app's call as the bus delivered it: its sender and the sender's credentials (the pidfd
/// stays open in them while the core reads it).
pub(crate) struct AppCall<'h> {
    sender: UniqueName<'h>,
    creds: ConnectionCredentials,
}

impl AppCall<'_> {
    /// The message's sender and its credentials from the bus; `None` (the call is `not-an-app`)
    /// without them.
    pub(crate) async fn of<'h>(header: &'h Header<'_>, conn: &Connection) -> Option<AppCall<'h>> {
        let sender = header.sender()?;
        match credentials(conn, sender).await {
            Ok(creds) => Some(AppCall {
                sender: sender.clone(),
                creds,
            }),
            Err(err) => {
                eprintln!("ruya-platform: no credentials for {sender}: {err}");
                None
            }
        }
    }

    pub(crate) fn caller(&self) -> Caller<'_> {
        caller_of(self.sender.as_str(), &self.creds)
    }

    /// After the call was served. The name may have left while the credentials were asked for: its
    /// NameOwnerChanged was then handled before the call cached or registered it. Asked after the
    /// call, the bus settles it.
    pub(crate) async fn settle(&self, core: &Shared, conn: &Connection) {
        let has_owner = match DBusProxy::new(conn).await {
            Ok(bus) => bus
                .name_has_owner(BusName::Unique(self.sender.clone()))
                .await
                .unwrap_or(false),
            Err(_) => false,
        };
        with(core, |door| {
            door.forget_if_gone(self.sender.as_str(), has_owner, Instant::now())
        });
    }
}

/// Runs an app's call for the message's sender under the core's lock: its credentials from the
/// bus, then `call`.
pub(crate) async fn as_app<R>(
    core: &Shared,
    header: &Header<'_>,
    conn: &Connection,
    refused: impl Fn(Status) -> R,
    call: impl FnOnce(&mut Platform, &Caller<'_>) -> R,
) -> R {
    let Some(app) = AppCall::of(header, conn).await else {
        return refused(Status::NotAnApp);
    };
    let answer =
        with(core, |door| call(door, &app.caller())).unwrap_or_else(|| refused(Status::Failed));
    app.settle(core, conn).await;
    answer
}

/// `Lifecycle.Register` for the message's sender: the served method's whole body (also the
/// developer mock's, RUY-158, which wraps the answer).
pub async fn register(core: &Shared, header: &Header<'_>, conn: &Connection) -> Status {
    as_app(
        core,
        header,
        conn,
        |s| s,
        |door, caller| lifecycle::register(door, caller, Instant::now()),
    )
    .await
}

/// `Lifecycle.SaveDone` for the message's sender (as [`register`]).
pub async fn save_done(core: &Shared, header: &Header<'_>, conn: &Connection) -> Status {
    as_app(
        core,
        header,
        conn,
        |s| s,
        |door, caller| lifecycle::save_done(door, caller, Instant::now()),
    )
    .await
}

pub struct LifecycleIface {
    core: Shared,
}

impl LifecycleIface {
    pub fn new(core: Shared) -> Self {
        LifecycleIface { core }
    }

    /// The answer of a Lifecycle method: its status.
    fn reply(&self, _member: &str, status: Status) -> String {
        status.as_str().to_owned()
    }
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

pub(crate) use for_app;

/// A status and a value, the shape of most members: the value's default unless `ok`.
pub(crate) fn answered<T: Default>(answer: Result<T, Status>) -> (String, T) {
    match answer {
        Ok(value) => (Status::Ok.as_str().to_owned(), value),
        Err(status) => (status.as_str().to_owned(), T::default()),
    }
}

/// Declares `org.ruyaos.Platform1.Lifecycle` on `$ty`, the one copy of the interface: a struct
/// with a `core: Shared` field and a `fn reply(&self, member: &str, status: Status) -> String`
/// that turns each method's status into its answer. The service's [`LifecycleIface`] answers the
/// status itself; the developer mock's object (`mock::MockLifecycle`, dev-mock feature) passes it
/// through the faults of its control interface. The signals are sent by [`notify_lifecycle`]
/// through the service's object. The user's module imports `interface`, `Header`, `Connection`
/// and `SignalEmitter`.
macro_rules! lifecycle_interface {
    ($(#[$attr:meta])* $ty:ident) => {
        #[interface(name = "org.ruyaos.Platform1.Lifecycle")]
        $(#[$attr])*
        impl $ty {
            async fn register(
                &self,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> String {
                let status = $crate::dbus::register(&self.core, &header, conn).await;
                self.reply("Register", status)
            }

            async fn save_done(
                &self,
                #[zbus(header)] header: Header<'_>,
                #[zbus(connection)] conn: &Connection,
            ) -> String {
                let status = $crate::dbus::save_done(&self.core, &header, conn).await;
                self.reply("SaveDone", status)
            }

            #[zbus(signal)]
            async fn background(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

            #[zbus(signal)]
            async fn resume(emitter: &SignalEmitter<'_>, frozen_ms: u64) -> zbus::Result<()>;

            #[zbus(signal)]
            async fn stopping(emitter: &SignalEmitter<'_>, deadline_ms: u32) -> zbus::Result<()>;
        }
    };
}
#[cfg(feature = "dev-mock")]
pub(crate) use lifecycle_interface;

lifecycle_interface!(LifecycleIface);

/// Sends `event` to each of `names` alone (a unicast signal: the message carries the destination,
/// so the bus delivers it to that connection only).
async fn send_unicast(conn: &Connection, names: &[String], event: Event) {
    for name in names {
        let Ok(dest) = BusName::try_from(name.as_str()) else {
            continue;
        };
        let Ok(emitter) = SignalEmitter::new(conn, OBJECT_PATH) else {
            continue;
        };
        let emitter = emitter.set_destination(dest);
        let sent = match event {
            Event::Background => LifecycleIface::background(&emitter).await,
            Event::Resume { frozen_ms } => LifecycleIface::resume(&emitter, frozen_ms).await,
            Event::Stopping { deadline_ms } => {
                LifecycleIface::stopping(&emitter, deadline_ms).await
            }
            // No signal: the instance has gone (`lifecycle::notify` names nobody for it).
            Event::Ended => Ok(()),
        };
        if let Err(err) = sent {
            eprintln!("ruya-platform: {event:?} not sent to {name}: {err}");
        }
    }
}

/// `org.ruyaos.Platform1.Manage` over the core, with the GameData1 the ROM door checks the
/// player's answers with (`G`: the bus client, or the developer mock's collection). `after` runs
/// what follows a reply (zbus `ResponseDispatchNotifier`), as `RomsIface`'s does.
pub struct ManageIface<G> {
    core: Shared,
    checks: Checks,
    gd: Arc<G>,
    apps: Arc<AppList>,
    after: Arc<Executor<'static>>,
}

impl<G: BusGameData> ManageIface<G> {
    pub fn new(
        core: Shared,
        checks: Checks,
        gd: Arc<G>,
        apps: Arc<AppList>,
        after: Arc<Executor<'static>>,
    ) -> Self {
        ManageIface {
            core,
            checks,
            gd,
            apps,
            after,
        }
    }

    /// The message's sender, when `rule` allows its uid (from the bus): `Some(Some(uid))`;
    /// `Some(None)` with `--session`, where nobody is checked; `None` when it is refused.
    async fn caller(
        &self,
        header: &Header<'_>,
        conn: &Connection,
        rule: impl Fn(u32) -> bool,
    ) -> Option<Option<u32>> {
        if !self.checks.enforce {
            return Some(None);
        }
        let sender = header.sender()?;
        let uid = match DBusProxy::new(conn).await {
            Ok(bus) => bus
                .get_connection_unix_user(BusName::Unique(sender.clone()))
                .await
                .ok(),
            Err(_) => None,
        };
        uid.filter(|uid| rule(*uid)).map(Some)
    }

    /// `caller` for the methods root and the shell may call.
    async fn manager(&self, header: &Header<'_>, conn: &Connection) -> Option<Manager> {
        let shell = self.checks.shell_uid;
        self.caller(header, conn, |uid| may_manage(uid, shell))
            .await
            .map(Manager::of)
    }

    /// A list for root or the shell: `list` on the core, with its status (`failed` when the
    /// core's lock is poisoned).
    async fn list<T>(
        &self,
        header: &Header<'_>,
        conn: &Connection,
        list: impl FnOnce(&mut Platform) -> Result<Vec<T>, Status>,
    ) -> (String, Vec<T>) {
        if self.manager(header, conn).await.is_none() {
            return (Status::NotAllowed.as_str().to_owned(), Vec::new());
        }
        match with(&self.core, list).unwrap_or(Err(Status::Failed)) {
            Ok(list) => (Status::Ok.as_str().to_owned(), list),
            Err(status) => (status.as_str().to_owned(), Vec::new()),
        }
    }

    /// A change by root or the shell: `change` on the core with who asked. A deny of
    /// `roms.manage` ends that app's manager door requests: their notices are sent.
    async fn change(
        &self,
        header: &Header<'_>,
        conn: &Connection,
        change: impl FnOnce(&mut Platform, Manager) -> Status,
    ) -> String {
        match self.manager(header, conn).await {
            Some(by) => self.changed(by, conn, change).await,
            None => Status::NotAllowed.as_str().to_owned(),
        }
    }

    /// [`ManageIface::change`] by `by`, who may manage.
    async fn changed(
        &self,
        by: Manager,
        conn: &Connection,
        change: impl FnOnce(&mut Platform, Manager) -> Status,
    ) -> String {
        let status = answer(with(&self.core, |door| change(door, by)));
        send_manage_pending(&self.core, conn).await;
        status
    }

    /// The reply of a door's answer, and once it was sent what the answer queued on either door.
    fn then_send_queued(
        &self,
        conn: &Connection,
        reply: String,
    ) -> ResponseDispatchNotifier<String> {
        let (core, conn) = (self.core.clone(), conn.clone());
        after_reply(&self.after, reply, async move {
            send_pending::<G>(&core, &conn).await;
            send_manage_pending(&core, &conn).await;
        })
    }

    /// A launch record call, root only (`GrantLaunch`, `EndLaunch`): `call` on the core; the
    /// `HeldChanged` it queued (a bind that grew, an end that shrank what an instance holds) goes
    /// out through the ROM door's outbox. The lookup a `GrantLaunch` leaves (a request that waited
    /// for the record) runs once the reply was sent, so ruya-session never waits for GameData1.
    async fn launch_record(
        &self,
        header: &Header<'_>,
        conn: &Connection,
        call: impl FnOnce(&mut Platform) -> (Status, Option<Lookup>),
    ) -> ResponseDispatchNotifier<String> {
        if self.caller(header, conn, may_notify).await.is_none() {
            return refused();
        }
        let (status, lookup) = with(&self.core, call).unwrap_or((Status::Failed, None));
        send_pending::<G>(&self.core, conn).await;
        let (core, gd, conn) = (self.core.clone(), self.gd.clone(), conn.clone());
        after_reply(&self.after, status.as_str().to_owned(), async move {
            if let Some(lookup) = lookup {
                run_lookup(&core, &*gd, &conn, lookup).await;
            }
        })
    }
}

/// The reply of a caller that may not: nothing follows it.
fn refused() -> ResponseDispatchNotifier<String> {
    ResponseDispatchNotifier::new(Status::NotAllowed.as_str().to_owned()).0
}

/// A `Manage` method's status, `failed` when the core's lock is poisoned.
fn answer(status: Option<Status>) -> String {
    status.unwrap_or(Status::Failed).as_str().to_owned()
}

#[interface(name = "org.ruyaos.Platform1.Manage")]
impl<G: BusGameData> ManageIface<G> {
    async fn list_capabilities(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, Vec<(String, String, bool)>) {
        self.list(&header, conn, |door| Ok(door.list_capabilities()))
            .await
    }

    async fn list_permissions(
        &self,
        profile_id: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, Vec<(String, String, bool)>) {
        self.list(&header, conn, |door| door.list_permissions(profile_id))
            .await
    }

    async fn set_permission(
        &self,
        profile_id: &str,
        app_id: &str,
        capability: &str,
        allowed: bool,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> String {
        let Some(by) = self.manager(&header, conn).await else {
            return Status::NotAllowed.as_str().to_owned();
        };
        if allowed {
            self.apps.know(&self.core, app_id).await;
        }
        self.changed(by, conn, |door, by| {
            door.set_permission(profile_id, app_id, capability, allowed, by)
        })
        .await
    }

    async fn clear_permission(
        &self,
        profile_id: &str,
        app_id: &str,
        capability: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> String {
        self.change(&header, conn, |door, by| {
            door.clear_permission(profile_id, app_id, capability, by)
        })
        .await
    }

    /// The launch record (`launch_record`).
    async fn grant_launch(
        &self,
        profile_id: &str,
        app_id: &str,
        scope: &str,
        rom_id: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> ResponseDispatchNotifier<String> {
        self.launch_record(&header, conn, |door| {
            roms::grant_launch(door, profile_id, app_id, scope, rom_id)
        })
        .await
    }

    /// The launch record's end (`launch_record`).
    async fn end_launch(
        &self,
        profile_id: &str,
        scope: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> ResponseDispatchNotifier<String> {
        self.launch_record(&header, conn, |door| {
            (roms::end_launch(door, profile_id, scope), None)
        })
        .await
    }

    async fn notify_lifecycle(
        &self,
        profile_id: &str,
        scope: &str,
        event: &str,
        value_ms: u64,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> String {
        if self.caller(&header, conn, may_notify).await.is_none() {
            return Status::NotAllowed.as_str().to_owned();
        }
        notify_lifecycle::<G>(&self.core, conn, profile_id, scope, event, value_ms)
            .await
            .as_str()
            .to_owned()
    }

    /// The player's answer. The reply goes first, then what the answer ended and queued, as after
    /// a Request or a Cancel.
    async fn answer_access(
        &self,
        request: &str,
        choice: &str,
        ids: Vec<String>,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> ResponseDispatchNotifier<String> {
        let Some(by) = self.manager(&header, conn).await else {
            return refused();
        };
        let status = roms::answer_access(&self.core, &*self.gd, request, choice, &ids, by).await;
        self.then_send_queued(conn, status.as_str().to_owned())
    }

    /// Both ROM doors' open requests, oldest first: a Request record for a ROM request, a
    /// ManageRequest record (its key `action`) for a manager door request.
    async fn list_access_requests(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, Vec<Dict>) {
        self.list(&header, conn, |door| {
            let mut open: Vec<(u64, Dict)> = roms::list_access_requests(door)?
                .iter()
                .map(|p| (p.seq, request_record(p)))
                .collect();
            open.extend(
                roms_manage::list_manage_requests(door)?
                    .iter()
                    .map(|p| (p.seq, manage_request_record(p))),
            );
            open.sort_by_key(|(seq, _)| *seq);
            Ok(open.into_iter().map(|(_, record)| record).collect())
        })
        .await
    }

    /// The shell's (or root's) answer to a manager door request; after the reply the app hears
    /// ManageResponse, and the shell ManageClosed "root" when root answered.
    async fn answer_manage(
        &self,
        request: &str,
        status: &str,
        job: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> ResponseDispatchNotifier<String> {
        let Some(by) = self.manager(&header, conn).await else {
            return refused();
        };
        let result = answer(with(&self.core, |door| {
            roms_manage::answer(door, request, status, job, by)
        }));
        self.then_send_queued(conn, result)
    }

    async fn held_open(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, Vec<(String, String, String, Vec<String>)>) {
        self.list(&header, conn, |door| {
            Ok(roms::held_open(door)?
                .into_iter()
                .map(|h| (h.profile, h.app, h.instance, h.ids))
                .collect())
        })
        .await
    }

    #[zbus(signal)]
    pub async fn access_requested(
        emitter: &SignalEmitter<'_>,
        request: &str,
        profile: &str,
        app: &str,
        scope: &str,
        args: &Dict,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    pub async fn access_closed(
        emitter: &SignalEmitter<'_>,
        request: &str,
        reason: &str,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    pub async fn manage_requested(
        emitter: &SignalEmitter<'_>,
        request: &str,
        profile: &str,
        app: &str,
        action: &str,
        args: &Dict,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    pub async fn manage_closed(
        emitter: &SignalEmitter<'_>,
        request: &str,
        reason: &str,
    ) -> zbus::Result<()>;
}

/// `NotifyLifecycle` once its caller was checked (also the developer mock's `Fire`): the signal to
/// the instance's registered connections and, for a "stopping", its settled answer. What the
/// event ended of the ROM door (an "ended" instance's request: `RomAccessResponse` and
/// `AccessClosed`) is sent first.
pub async fn notify_lifecycle<G: BusGameData>(
    core: &Shared,
    conn: &Connection,
    profile_id: &str,
    scope: &str,
    event: &str,
    value_ms: u64,
) -> Status {
    let (notice, ended, managed) = with(core, |door| {
        let notice = lifecycle::notify(door, profile_id, scope, event, value_ms, Instant::now());
        (notice, roms::drain(door), roms_manage::drain(door))
    })
    .unwrap_or((Err(Status::Failed), Vec::new(), Vec::new()));
    send_notices::<G>(conn, ended).await;
    send_manage_notices(conn, managed).await;
    let notice = match notice {
        Ok(notice) => notice,
        Err(status) => return status,
    };
    send_unicast(conn, &notice.names, notice.event).await;
    let Some(wait) = notice.wait else {
        return Status::Ok;
    };
    // The core's lock is not held while this waits: SaveDone, a name leaving or a withdrawal
    // answers through the channel.
    let answered = futures_lite::future::or(async { wait.answer.recv().await.ok() }, async {
        async_io::Timer::at(wait.deadline).await;
        None
    })
    .await;
    let status = match answered {
        Some(status) => status,
        None => {
            with(core, |door| {
                lifecycle::expire(door, profile_id, scope, Instant::now())
            });
            wait.settled()
        }
    };
    eprintln!(
        "ruya-platform: {profile_id} {scope} stopping: {}",
        status.as_str()
    );
    status
}

/// Forgets every unique name that leaves the bus (NameOwnerChanged with no new owner), for as long
/// as the bus is up.
pub async fn watch_names(connection: Connection, core: Shared) {
    let rule = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .interface("org.freedesktop.DBus")
        .member("NameOwnerChanged")
        .build();
    let Ok(rule) = rule else {
        return eprintln!("ruya-platform: cannot follow the bus's names");
    };
    let Ok(mut stream) = MessageStream::for_match_rule(rule, &connection, None).await else {
        return eprintln!("ruya-platform: cannot follow the bus's names");
    };
    while let Some(msg) = futures_lite::StreamExt::next(&mut stream).await {
        let Ok(msg) = msg else { continue };
        let Ok((name, _old, new)) = msg.body().deserialize::<(String, String, String)>() else {
            continue;
        };
        if name.starts_with(':') && new.is_empty() {
            with(&core, |door| door.name_gone(&name, Instant::now()));
        }
    }
    eprintln!("ruya-platform: the bus closed, names are not followed");
}

/// Follows Profiles1 for as long as the bus is up (`ruya_profiles_follow::follow`): every answer
/// goes to the core, which drops what a removed profile had. Until it first answered nobody is a
/// profile (every caller is refused). A change of the active profile is logged, as
/// ruya-notifications does (`vm-profiles-check.sh follow` reads it: nothing on the bus shows it).
/// The ROM doors' requests of a profile that was removed or is no longer the active one (a switch,
/// a lock) end: their notices are sent (the app hears cancelled, the shell the closing), and whoever
/// follows the players and sees others now hears it (`players.rs`). `read` gets a message
/// after each answer (the start-up waits for the first one before it takes the name:
/// [`PROFILES_FIRST_WAIT`]).
pub async fn watch_profiles<G: BusGameData>(
    connection: Connection,
    core: Shared,
    read: async_channel::Sender<()>,
) {
    ruya_profiles_follow::follow(
        &connection,
        "ruya-platform",
        PROFILES_RETRY,
        true,
        |active, dir| {
            let _ = read.try_send(());
            let (removed, switched, ended, managed) = with(&core, |door| {
                let switched = door.active() != active;
                let removed = door.follow_profiles(dir, &active, Instant::now());
                (
                    removed,
                    switched,
                    roms::drain(door),
                    roms_manage::drain(door),
                )
            })
            .unwrap_or_default();
            if switched {
                eprintln!("ruya-platform: the active profile is now \"{active}\"");
            }
            for profile in removed {
                eprintln!("ruya-platform: permissions of {profile} removed with the profile");
            }
            let (connection, core) = (connection.clone(), core.clone());
            async move {
                send_notices::<G>(&connection, ended).await;
                send_manage_notices(&connection, managed).await;
                send_players_changed(&core, &connection).await;
            }
        },
    )
    .await;
}

/// The order on the wire of a shell's (or root's) answer: its reply, then what the answer queued.
/// `ManageIface` over a connected pair without a bus (as ruya-library's interface tests).
#[cfg(test)]
mod tests {
    use super::*;
    use crate::players;
    use crate::players::tests::{answer, followed};
    use crate::roms::tests::{setup, sys};
    use crate::roms_manage;
    use crate::roms_manage::tests::{import, setup as manage_setup, MANAGER};
    use futures_lite::{future, StreamExt};
    use ruya_contract_test::profiles1::Profiles1;
    use std::sync::atomic::{AtomicBool, Ordering};
    use zbus::connection::socket::Channel;
    use zbus::connection::Builder;
    use zbus::message::{Flags, Message, Type};

    const MANAGE: &str = "org.ruyaos.Platform1.Manage";

    /// Calls `Manage.<member>(body)` with `flags` and reads what the caller gets until the signal
    /// `until` is there: every message's type and member, in the order they arrived.
    fn call<B>(core: &Shared, member: &str, flags: &[Flags], body: &B, until: &str) -> Vec<String>
    where
        B: serde::Serialize + zbus::DynamicType,
    {
        let after = Arc::new(Executor::new());
        let read = async {
            let (served, called) = Channel::pair();
            let guid = zbus::Guid::generate();
            let end = |socket| Builder::authenticated_socket(socket, guid.clone()).p2p();
            let caller = end(called).build().await.expect("the caller's end");
            let checks = Checks {
                enforce: false,
                shell_uid: None,
            };
            // The answers here name no ROM, so GameData1 is never asked.
            let gd = Arc::new(crate::roms_dbus::GameDataClient::new(caller.clone()));
            let apps = Arc::new(AppList::new(|| async { None }));
            let iface = ManageIface::new(core.clone(), checks, gd, apps, after.clone());
            let _served = end(served)
                .serve_at(OBJECT_PATH, iface)
                .build()
                .await
                .expect("the service's end");
            let mut messages = MessageStream::from(&caller);
            let mut message = Message::method_call(OBJECT_PATH, member).interface(MANAGE);
            for flag in flags {
                message = message.with_flags(*flag);
            }
            let message = message.build(body).expect("builds");
            caller.send(&message).await.expect("sends");
            let mut got = Vec::new();
            while let Some(message) = messages.next().await {
                let message = message.expect("a message");
                let header = message.header();
                let name = header.member().map(|m| m.to_string()).unwrap_or_default();
                if message.message_type() == Type::MethodReturn {
                    got.push("reply".to_owned());
                } else {
                    got.push(name);
                }
                if got.iter().any(|g| g == until) {
                    break;
                }
            }
            got
        };
        let late = async {
            async_io::Timer::after(Duration::from_secs(10)).await;
            panic!("no {until} within 10 s");
        };
        zbus::block_on(after.run(future::or(read, late)))
    }

    #[test]
    fn after_reply_runs_only_once_the_reply_is_gone() {
        let after = Executor::new();
        let ran = Arc::new(AtomicBool::new(false));
        let then = ran.clone();
        let reply = after_reply(
            &after,
            (),
            async move { then.store(true, Ordering::SeqCst) },
        );
        while after.try_tick() {}
        assert!(
            !ran.load(Ordering::SeqCst),
            "ran while the reply was still unsent"
        );
        drop(reply);
        while after.try_tick() {}
        assert!(
            ran.load(Ordering::SeqCst),
            "did not run after the reply was dropped"
        );
    }

    #[test]
    fn answer_access_replies_before_its_notices() {
        for flags in [&[][..], &[Flags::NO_REPLY_EXPECTED][..]] {
            let (t, apps) = setup(&[(1, crate::door::tests::APP, "1")]);
            let opened = t.request(&apps[0], "system", &sys("snes"));
            t.notices();
            let body = (opened.request.as_str(), "once", Vec::<String>::new());
            let got = call(&t.core, "AnswerAccess", flags, &body, "RomAccessResponse");
            // A reply nobody asked for is never sent; the app still hears its answer.
            if flags.is_empty() {
                assert_eq!(got.first().map(String::as_str), Some("reply"), "{got:?}");
            } else {
                assert!(!got.iter().any(|g| g == "reply"), "{got:?}");
            }
        }
    }

    /// The service's own follower of Profiles1 sends the PlayersChanged of what it read: a colour that
    /// changed, and a profile that is back.
    #[test]
    fn what_profiles1_changes_is_told_to_who_follows_the_players() {
        let (door, app) = followed();
        let core: Shared = Arc::new(Mutex::new(door));
        let ask = || {
            let answer = |door: &mut Platform| {
                let words = answer(door, &app, Instant::now());
                players::replied(door, &app.name);
                words
            };
            with(&core, answer).expect("the core").expect("answered")
        };
        let (mut profiles1, service) = Profiles1::new(&["p1", "p2"], &[]);
        for id in ["p1", "p2"] {
            profiles1.paint(id, "red");
        }
        profiles1.activate("p1");
        let follower = core.clone();
        std::thread::spawn(move || {
            let (read, _first) = async_channel::bounded(1);
            type Bus = crate::roms_dbus::GameDataClient;
            zbus::block_on(watch_profiles::<Bus>(service, follower, read))
        });
        profiles1.calls("ListLooks");

        profiles1.paint("p1", "green");
        profiles1.profiles_changed();
        profiles1.signal("PlayersChanged");
        assert_eq!(ask(), "1 00aa00");

        // p2 signs in. The follower takes one answer after the other, so its next read says that this one
        // is with the core.
        profiles1.activate("p2");
        profiles1.active_changed();
        profiles1.calls("ListLooks");
        profiles1.profiles_changed();
        profiles1.calls("ListLooks");
        let active = with(&core, |door| door.active().to_owned());
        assert_eq!(active.as_deref(), Some("p2"));
        profiles1.paint("p1", "blue");
        profiles1.activate("p1");
        profiles1.active_changed();
        profiles1.signal("PlayersChanged");
        assert_eq!(ask(), "1 0000aa");
    }

    #[test]
    fn answer_manage_replies_before_its_notices() {
        let (t, apps) = manage_setup(&[(1, MANAGER, "1")]);
        let request = t
            .ask(&apps[0], roms_manage::Asked::StartImport(&import()))
            .expect("asked");
        t.notices();
        let body = (request.as_str(), "cancelled", "");
        let got = call(&t.core, "AnswerManage", &[], &body, "ManageResponse");
        assert_eq!(got.first().map(String::as_str), Some("reply"), "{got:?}");
    }
}
