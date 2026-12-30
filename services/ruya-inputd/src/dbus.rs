//! Thin zbus adapter for `org.ruyaos.Input1` (api/dbus/org.ruyaos.Input1.xml): the Devices,
//! capabilities, button test, Routing and controller profile members. Converts types, calls the
//! core and emits what the core announces. No rules.

use std::collections::{BTreeSet, HashMap};
use std::future::Future;
use std::io;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::pin::Pin;
use std::sync::{mpsc, Arc, Mutex, MutexGuard, Weak};
use std::time::{Duration, Instant};

use futures_lite::StreamExt;
use ruya_bus::Instance;
use zbus::message::Header;
use zbus::object_server::SignalEmitter;
use zbus::{interface, Connection, MatchRule, MessageStream};
use zbus::{OwnedVariant, Variant};

use crate::book::{self, Loaded, ProfileStore, Summary};
use crate::pad::PadChoice;
use crate::routing::{pads_for, Backend, DeviceRecord, Notice, ProfileChanges, Router, Status};
use crate::seats::Player;

pub const BUS_NAME: &str = "org.ruyaos.Input1";
pub const OBJECT_PATH: &str = "/org/ruyaos/Input1";

type Dict = HashMap<String, OwnedVariant>;
/// One capability of `GetCapabilities`, `(sbbbb)`: name, hardware, driver, available, output.
type CapTuple = (String, bool, bool, bool, bool);

pub type DynBackend = Box<dyn Backend + Send>;

impl Backend for DynBackend {
    fn nav_keys(&mut self, events: &[crate::mapping::KeyEvent]) {
        (**self).nav_keys(events)
    }
    fn create_virtual(
        &mut self,
        pad: crate::routing::PadKey,
        spec: &crate::routing::VirtualSpec,
    ) -> Result<crate::routing::Created, String> {
        (**self).create_virtual(pad, spec)
    }
    fn destroy_virtual(&mut self, id: crate::routing::VirtualId) {
        (**self).destroy_virtual(id)
    }
    fn write_virtual(&mut self, id: crate::routing::VirtualId, events: &[crate::pad::OutEvent]) {
        (**self).write_virtual(id, events)
    }
    fn write_matched(
        &mut self,
        id: crate::routing::VirtualId,
        state: &crate::pad::PadState,
        sensors: &crate::sensors::Sensors,
        micros: u64,
    ) {
        (**self).write_matched(id, state, sensors, micros)
    }
    fn shows(
        &mut self,
        id: crate::routing::VirtualId,
        node: &str,
        state: &crate::pad::PadState,
    ) -> bool {
        (**self).shows(id, node, state)
    }
    fn uhid_node(&mut self, devpath: &str) -> Option<crate::routing::UhidNode> {
        (**self).uhid_node(devpath)
    }
    fn node_of(&mut self, sysname: &str) -> Option<String> {
        (**self).node_of(sysname)
    }
    fn read_acl(&mut self, node: &str) -> Option<Vec<u8>> {
        (**self).read_acl(node)
    }
    fn write_acl(&mut self, node: &str, acl: &[u8]) -> Result<(), String> {
        (**self).write_acl(node, acl)
    }
    fn is_own(&mut self, sysname: &str) -> bool {
        (**self).is_own(sysname)
    }
    fn is_nav(&mut self, sysname: &str) -> bool {
        (**self).is_nav(sysname)
    }
    fn renew_nav(&mut self) -> Result<String, String> {
        (**self).renew_nav()
    }
    fn ff_upload(
        &mut self,
        pad: crate::routing::PadKey,
        physical_id: i16,
        rumble: &crate::pad::Rumble,
    ) -> Result<i16, i32> {
        (**self).ff_upload(pad, physical_id, rumble)
    }
    fn ff_play(&mut self, pad: crate::routing::PadKey, physical_id: i16, value: i32) {
        (**self).ff_play(pad, physical_id, value)
    }
    fn ff_erase(&mut self, pad: crate::routing::PadKey, physical_id: i16) {
        (**self).ff_erase(pad, physical_id)
    }
    fn start_sensors(&mut self, pad: crate::routing::PadKey, run: u64) {
        (**self).start_sensors(pad, run)
    }
    fn stop_sensors(&mut self, pad: crate::routing::PadKey) {
        (**self).stop_sensors(pad)
    }
}

pub type SharedRouter = Router<DynBackend>;

/// Work of the profile thread.
type Job = Box<dyn FnOnce(&Shared) + Send>;

/// The router, shared by the pad threads, the udev monitor and the bus. Every call drains the
/// router's notices: journal lines are printed, the rest go to the signal task.
pub struct Shared {
    router: Mutex<SharedRouter>,
    notices: async_channel::Sender<Notice>,
    /// The `PreparePads` calls waiting for their answer (RUY-837).
    prepares: Mutex<Vec<Waiter>>,
    /// The calls waiting for a console profile's controller profiles (RUY-2480): the profile, and
    /// where to say whether the read worked.
    readers: Mutex<Vec<(String, async_channel::Sender<bool>)>>,
    /// The one queue of the profile thread: every read and write of the controller profiles' files
    /// and of the pads' owners, in the order they were asked for.
    jobs: mpsc::Sender<Job>,
}

/// A waiting `PreparePads` call: the preparation it asked for, and where to send its answer.
struct Waiter {
    app_id: String,
    profile: String,
    /// `None` for a call the router refuses.
    pads: Option<PadChoice>,
    answer: async_channel::Sender<Status>,
}

impl Shared {
    pub fn new(router: SharedRouter) -> (Arc<Shared>, async_channel::Receiver<Notice>) {
        let (tx, rx) = async_channel::unbounded();
        let (jobs, work) = mpsc::channel();
        let shared = Arc::new(Shared {
            router: Mutex::new(router),
            notices: tx,
            prepares: Mutex::new(Vec::new()),
            readers: Mutex::new(Vec::new()),
            jobs,
        });
        profile_thread(Arc::downgrade(&shared), work);
        (shared, rx)
    }

    /// `job` on the profile thread, after all that was asked before it. Nothing comes back for a job
    /// that did not end.
    fn queue<T: Send + 'static>(
        &self,
        job: impl FnOnce(&Shared) -> T + Send + 'static,
    ) -> async_channel::Receiver<T> {
        let (tx, rx) = async_channel::bounded(1);
        // A thread that is gone drops the job, and with it `tx`.
        let _ = self.jobs.send(Box::new(move |shared| {
            let _ = tx.try_send(job(shared));
        }));
        rx
    }

    /// A change of the controller profiles of `profile`: after their read, on the profile thread.
    /// The answer comes once the files are written; `None` when the change did not end.
    async fn change_profiles<T: Send + 'static>(
        &self,
        profile: &str,
        change: impl FnOnce(&Shared) -> T + Send + 'static,
    ) -> Option<T> {
        let done = self.with_profiles(profile, |_| self.queue(change)).await;
        done.recv().await.ok()
    }

    /// The same for one that answers a status alone.
    async fn change_status(
        &self,
        profile: &str,
        change: impl FnOnce(&Shared) -> Status + Send + 'static,
    ) -> Status {
        let done = self.change_profiles(profile, change).await;
        done.unwrap_or(Status::Failed)
    }

    /// Waits for what the profile thread was asked so far: a stopping service ends no write halfway.
    pub fn finish_writes(&self) {
        let _ = self.queue(|_| ()).recv_blocking();
    }

    /// `ForgetItemControls` for one console profile.
    async fn forget_item_of(&self, profile: &str, item: &str) -> Status {
        let (who, what) = (profile.to_owned(), item.to_owned());
        self.change_status(profile, move |mut s| s.forget_item_controls(&who, &what))
            .await
    }

    /// `StoredConsoleProfiles`: the directories are listed on the profile thread.
    async fn list_stored(&self) -> (Status, Vec<String>) {
        let done = self.queue(|mut s| s.stored_console_profiles()).recv().await;
        done.unwrap_or((Status::Failed, Vec::new()))
    }

    fn waiters(&self) -> MutexGuard<'_, Vec<Waiter>> {
        locked(&self.prepares)
    }

    fn readers(&self) -> MutexGuard<'_, Vec<(String, async_channel::Sender<bool>)>> {
        locked(&self.readers)
    }

    /// `PreparePads`: the status, once the router announced the end of the preparation (at once
    /// for a refusal). The router answers every preparation it accepted: its pads are ready, their
    /// udev fallback (2 s) ran, or the preparation ended; the shell waits at most 1 s anyway.
    pub async fn prepare(&self, app_id: &str, item: &str, profile: &str, pads: &str) -> Status {
        let (tx, rx) = async_channel::bounded(1);
        // Registered first: the answer may come within the call itself (no pad to wait for).
        self.waiters().push(Waiter {
            app_id: app_id.to_owned(),
            profile: profile.to_owned(),
            pads: pads_for(app_id, pads),
            answer: tx.clone(),
        });
        let status = self.with(|r| r.prepare_pads(app_id, item, profile, pads, Instant::now()));
        if status != Status::Ok {
            self.waiters().retain(|w| !w.answer.same_channel(&tx));
            return status;
        }
        rx.recv().await.unwrap_or(Status::Failed)
    }

    /// `call` once the controller profiles of `profile` are read; when they cannot be, it answers so
    /// itself. The router is free meanwhile.
    async fn with_profiles<R>(
        &self,
        profile: &str,
        call: impl FnOnce(&mut SharedRouter) -> R,
    ) -> R {
        loop {
            let (tx, rx) = async_channel::bounded(1);
            // Registered under the router's lock: the read cannot end in between.
            let waits = self.with(|r| {
                let waits = r.awaits_profiles(profile);
                if waits {
                    self.readers().push((profile.to_owned(), tx));
                }
                waits
            });
            // Read, or gone again (forgotten): looked at anew.
            if !waits || rx.recv().await != Ok(true) {
                return self.with(call);
            }
        }
    }

    /// `GetEffectiveProfile`: at once when the profiles it needs are read, with one account lookup;
    /// else after their reads.
    async fn effective_profile(
        &self,
        profile: &str,
        device_id: &str,
        app_id: &str,
        item: &str,
    ) -> (Status, String, Vec<String>) {
        let ask = |r: &mut SharedRouter| r.effective_profile(profile, device_id, app_id, item);
        let answer = self.with(ask);
        if answer.0 != Status::Failed {
            return answer;
        }
        // A guest's answer needs the signed-in profile's controls of the game too.
        let lead = self.with(|r| r.whose(profile)?.guest_of.map(str::to_owned));
        if let Some(lead) = lead {
            self.with_profiles(&lead, |_| ()).await;
        }
        self.with_profiles(profile, ask).await
    }

    /// The console profiles of the players that have a directory of controller profiles.
    async fn player_consoles(&self) -> Result<Vec<String>, Status> {
        match self.list_stored().await {
            (Status::Ok, all) => Ok(self.with(|r| r.player_consoles(all))),
            (status, _) => Err(status),
        }
    }

    /// `StoredItems`: what any player has controls for. All of it, or "failed" and nothing.
    async fn stored_items(&self) -> Result<BTreeSet<String>, Status> {
        let mut items = BTreeSet::new();
        for console in self.player_consoles().await? {
            let theirs = self
                .with_profiles(&console, |r| r.console_items(&console))
                .await?;
            items.extend(theirs);
        }
        Ok(items)
    }

    /// `ForgetItemControls` with profile "": the item's controls go for every player.
    async fn forget_for_everyone(&self, item: &str) -> Status {
        let status = self.with(|r| r.keep_engines_of(item));
        if status != Status::Ok {
            return status;
        }
        let consoles = match self.player_consoles().await {
            Ok(consoles) => consoles,
            Err(status) => return status,
        };
        let mut all = Status::Ok;
        for console in consoles {
            let status = self.forget_item_of(&console, item).await;
            // "unknown-profile": the player was deleted meanwhile, its directory goes anyway.
            if !matches!(status, Status::Ok | Status::UnknownProfile) {
                all = Status::Failed;
            }
        }
        all
    }

    fn lock(&self) -> MutexGuard<'_, SharedRouter> {
        locked(&self.router)
    }

    pub fn with<R>(&self, f: impl FnOnce(&mut SharedRouter) -> R) -> R {
        let mut router = self.lock();
        let out = f(&mut router);
        // The profile thread's work is queued under the lock: in the order the router asked.
        for notice in router.take_notices() {
            match notice {
                Notice::Journal(line) => eprintln!("ruya-inputd: {line}"),
                Notice::PadsPrepared {
                    app_id,
                    profile,
                    pads,
                    status,
                } => self.waiters().retain(|w| {
                    let this = w.app_id == app_id && w.profile == profile && w.pads == Some(pads);
                    if this {
                        let _ = w.answer.try_send(status);
                    }
                    !this
                }),
                Notice::ReadProfiles { profile } => {
                    let store = router.profile_store();
                    drop(self.queue(move |shared| shared.read_profiles(&*store, &profile)));
                }
                Notice::SaveOwners(write) => drop(self.queue(move |_| {
                    if let Err(line) = write.write() {
                        eprintln!("ruya-inputd: {line}");
                    }
                })),
                Notice::ProfilesRead { profile, ok } => self.readers().retain(|(waits, answer)| {
                    let this = *waits == profile;
                    if this {
                        let _ = answer.try_send(ok);
                    }
                    !this
                }),
                other => {
                    let _ = self.notices.try_send(other);
                }
            }
        }
        out
    }

    /// Reads the controller profiles of `profile` (on the profile thread).
    fn read_profiles(&self, store: &dyn ProfileStore, profile: &str) {
        // Whatever happens, the read ends: calls wait for it.
        let read = catch_unwind(AssertUnwindSafe(|| book::read(store, profile)))
            .unwrap_or_else(|_| Loaded::failed(io::Error::other("the read panicked")));
        self.with(|r| r.profiles_loaded(profile, read));
    }
}

impl ProfileChanges<DynBackend> for &Shared {
    fn router<T>(&mut self, f: impl FnOnce(&mut SharedRouter) -> T) -> T {
        self.with(f)
    }
}

/// The profile thread: storage may take its time, and only the calls about these files wait for it.
/// It ends with its `Shared`.
fn profile_thread(shared: Weak<Shared>, work: mpsc::Receiver<Job>) {
    std::thread::Builder::new()
        .name("profiles".to_owned())
        .spawn(move || {
            for job in work {
                let Some(shared) = shared.upgrade() else {
                    break;
                };
                if catch_unwind(AssertUnwindSafe(|| job(&shared))).is_err() {
                    eprintln!("ruya-inputd: a read or a write of the profiles panicked");
                }
            }
        })
        .expect("the profile thread, at the start of the service");
}

/// A poisoned lock (a thread panicked) must not stop the others from releasing keys.
fn locked<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// A device record of `ListDevices` and the device signals (the keys of the XML header).
pub fn record(d: &DeviceRecord) -> Dict {
    let entries = vec![
        ("id", Variant::from(d.id.clone())),
        ("instance", Variant::from(d.instance.clone())),
        ("name", Variant::from(d.name.clone())),
        ("family", Variant::from(d.family.clone())),
        ("connection", Variant::from(d.connection.clone())),
        ("model", Variant::from(d.model.clone())),
        ("layout", Variant::from(d.layout.clone())),
        ("battery", Variant::from(d.battery)),
        ("charging", Variant::from(d.charging)),
        ("slot", Variant::from(d.slot)),
        ("profile", Variant::from(d.profile.clone())),
        ("owner", Variant::from(d.owner.clone())),
        ("routed", Variant::from(d.routed)),
    ];
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedVariant::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

/// A player record of `ListPlayers` and `PlayersChanged` (the keys of the XML); `held_secs` is
/// what the hold has left at `now` (RUY-627).
pub fn player(p: &Player, now: Instant) -> Dict {
    let entries = vec![
        ("slot", Variant::from(p.slot)),
        ("profile", Variant::from(p.profile.clone())),
        ("device_id", Variant::from(p.device_id.clone())),
        ("held", Variant::from(p.held_until.is_some())),
        ("held_secs", Variant::from(p.held_secs(now))),
    ];
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedVariant::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

/// A profile summary of `ListProfiles` (the keys of the XML header).
fn summary(s: &Summary) -> Dict {
    let entries = vec![
        ("id", Variant::from(s.id.clone())),
        ("name", Variant::from(s.name.clone())),
        ("scope", Variant::from(s.scope.clone())),
        ("scope_id", Variant::from(s.scope_id.clone())),
        ("inherits", Variant::from(s.inherits.clone())),
        ("builtin", Variant::from(s.builtin)),
        ("assigned", Variant::from(s.assigned)),
        ("slot", Variant::from(s.slot.clone())),
        ("match_family", Variant::from(s.match_family.clone())),
        ("match_device", Variant::from(s.match_device.clone())),
        ("layout", Variant::from(s.layout.clone())),
        ("remapped", Variant::from(s.remapped)),
        ("left_stick_changed", Variant::from(s.left_stick_changed)),
        ("right_stick_changed", Variant::from(s.right_stick_changed)),
        ("changed", Variant::from(s.changed)),
    ];
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedVariant::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

/// Whether `name` still has an owner on the bus. Only a definite "no owner" answer counts as
/// gone; any other error keeps the route (the NameOwnerChanged follower still covers it).
async fn caller_present(connection: &Connection, name: &str) -> bool {
    let Ok(bus) = zbus::fdo::DBusProxy::new(connection).await else {
        return true;
    };
    let Ok(bus_name) = zbus::names::BusName::try_from(name) else {
        return false;
    };
    !matches!(
        bus.get_name_owner(bus_name).await,
        Err(zbus::fdo::Error::NameHasNoOwner(_))
    )
}

pub struct InputIface {
    shared: Arc<Shared>,
}

impl InputIface {
    pub fn new(shared: Arc<Shared>) -> Self {
        InputIface { shared }
    }
}

#[interface(name = "org.ruyaos.Input1")]
impl InputIface {
    fn list_devices(&self) -> Vec<Dict> {
        self.shared
            .with(|r| r.devices().iter().map(record).collect())
    }

    fn get_capabilities(&self, device_id: &str) -> (String, Vec<CapTuple>) {
        let (status, caps) = self.shared.with(|r| r.capabilities(device_id));
        let caps = caps
            .iter()
            .map(|c| {
                (
                    c.name.to_owned(),
                    c.hardware,
                    c.driver,
                    c.available,
                    c.output,
                )
            })
            .collect();
        (status.as_str().to_owned(), caps)
    }

    async fn start_test(
        &self,
        device_id: &str,
        hold_left_stick: bool,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> String {
        let caller = header.sender().map(|s| s.to_string()).unwrap_or_default();
        let status = self
            .shared
            .with(|r| r.start_test(device_id, hold_left_stick, &caller, Instant::now()));
        if status == Status::Ok && !caller_present(connection, &caller).await {
            self.shared.with(|r| r.caller_left(&caller, Instant::now()));
        }
        status.as_str().to_owned()
    }

    fn stop_test(&self, device_id: &str) -> String {
        self.shared
            .with(|r| r.stop_test(device_id))
            .as_str()
            .to_owned()
    }

    #[zbus(signal)]
    async fn test_input(
        emitter: &SignalEmitter<'_>,
        device_id: &str,
        input: &str,
        value: i32,
        source: &str,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn test_ended(
        emitter: &SignalEmitter<'_>,
        device_id: &str,
        reason: &str,
    ) -> zbus::Result<()>;

    #[allow(clippy::too_many_arguments)] // the contract's argument list
    async fn set_route(
        &self,
        route: &str,
        instance: &str,
        app_id: &str,
        item: &str,
        profile: &str,
        pads: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> String {
        let caller = header.sender().map(|s| s.to_string()).unwrap_or_default();
        let now = Instant::now();
        let status = self
            .shared
            .with(|r| r.set_route(route, instance, app_id, item, profile, pads, &caller, now));
        // The caller may have left the bus before we followed it (its NameOwnerChanged came
        // first): ask the bus, and lock the route if it is gone.
        if status == Status::Ok && !caller_present(connection, &caller).await {
            self.shared.with(|r| r.caller_left(&caller, Instant::now()));
        }
        status.as_str().to_owned()
    }

    /// `PreparePads` (RUY-837): answered once the pads are ready (the XML).
    async fn prepare_pads(&self, app_id: &str, item: &str, profile: &str, pads: &str) -> String {
        self.shared
            .prepare(app_id, item, profile, pads)
            .await
            .as_str()
            .to_owned()
    }

    #[zbus(out_args("status", "profiles"))]
    async fn list_profiles(&self, profile: &str) -> (String, Vec<Dict>) {
        let (status, list) = self
            .shared
            .with_profiles(profile, |r| r.list_profiles(profile))
            .await;
        (
            status.as_str().to_owned(),
            list.iter().map(summary).collect(),
        )
    }

    #[zbus(out_args("status", "json"))]
    async fn get_profile(&self, profile: &str, profile_id: &str) -> (String, String) {
        let (status, json) = self
            .shared
            .with_profiles(profile, |r| r.get_profile(profile, profile_id))
            .await;
        (status.as_str().to_owned(), json)
    }

    #[zbus(out_args("status", "profile_id", "errors"))]
    async fn save_profile(&self, profile: &str, json: &str) -> (String, String, Vec<String>) {
        let (who, text) = (profile.to_owned(), json.to_owned());
        let done = self
            .shared
            .change_profiles(profile, move |mut s| s.save_profile(&who, &text))
            .await;
        let (status, id, errors) = done.unwrap_or((Status::Failed, String::new(), Vec::new()));
        (status.as_str().to_owned(), id, errors)
    }

    #[zbus(out_args("status", "errors"))]
    fn validate_profile(&self, json: &str) -> (String, Vec<String>) {
        let (status, errors) = SharedRouter::validate_profile(json);
        (status.as_str().to_owned(), errors)
    }

    async fn delete_profile(&self, profile: &str, profile_id: &str) -> String {
        let (who, id) = (profile.to_owned(), profile_id.to_owned());
        self.shared
            .change_status(profile, move |mut s| s.delete_profile(&who, &id))
            .await
            .as_str()
            .to_owned()
    }

    /// The console profile's controller profiles go with it (RUY-468).
    async fn forget_console_profile(&self, profile: &str) -> String {
        let who = profile.to_owned();
        let done = self
            .shared
            .queue(move |mut s| s.forget_console_profile(&who));
        let status = done.recv().await.unwrap_or(Status::Failed);
        status.as_str().to_owned()
    }

    #[zbus(out_args("status", "profiles"))]
    async fn stored_console_profiles(&self) -> (String, Vec<String>) {
        let (status, list) = self.shared.list_stored().await;
        (status.as_str().to_owned(), list)
    }

    async fn assign_profile(
        &self,
        profile: &str,
        scope: &str,
        scope_id: &str,
        profile_id: &str,
    ) -> String {
        let [who, scope, slot, id] = [profile, scope, scope_id, profile_id].map(str::to_owned);
        self.shared
            .change_status(profile, move |mut s| {
                s.assign_profile(&who, &scope, &slot, &id)
            })
            .await
            .as_str()
            .to_owned()
    }

    async fn forget_item_controls(&self, profile: &str, item: &str) -> String {
        let status = if profile.is_empty() {
            self.shared.forget_for_everyone(item).await
        } else {
            self.shared.forget_item_of(profile, item).await
        };
        status.as_str().to_owned()
    }

    #[zbus(out_args("status", "items"))]
    async fn stored_items(&self) -> (String, Vec<String>) {
        match self.shared.stored_items().await {
            Ok(items) => (Status::Ok.as_str().to_owned(), items.into_iter().collect()),
            Err(status) => (status.as_str().to_owned(), Vec::new()),
        }
    }

    #[zbus(out_args("status", "json", "chain"))]
    async fn get_effective_profile(
        &self,
        profile: &str,
        device_id: &str,
        app_id: &str,
        item: &str,
    ) -> (String, String, Vec<String>) {
        let (status, json, chain) = self
            .shared
            .effective_profile(profile, device_id, app_id, item)
            .await;
        (status.as_str().to_owned(), json, chain)
    }

    #[zbus(signal)]
    async fn profiles_changed(emitter: &SignalEmitter<'_>, profile: &str) -> zbus::Result<()>;

    /// Seats a profile on a pad (RUY-121): the status and the seat taken.
    #[zbus(out_args("status", "slot"))]
    fn join_player(&self, device_id: &str, profile: &str) -> (String, u32) {
        let (status, slot) = self
            .shared
            .with(|r| r.join_player(device_id, profile, Instant::now()));
        (status.as_str().to_owned(), slot)
    }

    fn leave_player(&self, slot: u32) -> String {
        self.shared
            .with(|r| r.leave_player(slot, Instant::now()))
            .as_str()
            .to_owned()
    }

    fn list_players(&self) -> Vec<Dict> {
        self.shared.with(|r| {
            let now = Instant::now();
            r.players().iter().map(|p| player(p, now)).collect()
        })
    }

    #[zbus(signal)]
    async fn players_changed(emitter: &SignalEmitter<'_>, players: Vec<Dict>) -> zbus::Result<()>;

    /// Only this pad navigates the shell until it is cleared (RUY-38, 06 §11.3).
    async fn set_navigator(
        &self,
        device_id: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> String {
        let caller = header.sender().map(|s| s.to_string()).unwrap_or_default();
        let status = self.shared.with(|r| r.set_navigator(device_id, &caller));
        // As for the route: a caller already gone takes its navigator with it.
        if status == Status::Ok
            && !device_id.is_empty()
            && !caller_present(connection, &caller).await
        {
            self.shared.with(|r| r.caller_left(&caller, Instant::now()));
        }
        status.as_str().to_owned()
    }

    /// A pad that does not navigate pressed a button or Guide (RUY-38).
    #[zbus(signal)]
    async fn foreign_input(
        emitter: &SignalEmitter<'_>,
        device_id: &str,
        kind: &str,
    ) -> zbus::Result<()>;

    #[zbus(property)]
    fn route(&self) -> String {
        self.shared.with(|r| r.route().as_str().to_owned())
    }

    async fn set_confirm_button(&self, profile: &str, device: &str, mode: &str) -> String {
        let [who, device, mode] = [profile, device, mode].map(str::to_owned);
        self.shared
            .change_status(profile, move |mut s| {
                s.set_confirm_button(&who, &device, &mode)
            })
            .await
            .as_str()
            .to_owned()
    }

    /// The console profile's Confirm button per controller (RUY-603): device id -> mode.
    #[zbus(out_args("status", "buttons"))]
    async fn get_confirm_buttons(&self, profile: &str) -> (String, HashMap<String, String>) {
        let (status, map) = self
            .shared
            .with_profiles(profile, |r| r.confirm_buttons(profile))
            .await;
        (status.as_str().to_owned(), map.into_iter().collect())
    }

    /// The active controller's Confirm button for the signed-in profile: "family" | "south" | "east".
    #[zbus(property)]
    fn confirm_button(&self) -> String {
        self.shared.with(|r| r.confirm_button().to_owned())
    }

    #[zbus(signal)]
    async fn active_input_changed(
        emitter: &SignalEmitter<'_>,
        device_id: &str,
        family: &str,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn device_added(emitter: &SignalEmitter<'_>, device: Dict) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn device_changed(emitter: &SignalEmitter<'_>, device: Dict) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn device_removed(
        emitter: &SignalEmitter<'_>,
        device_id: &str,
        instance: &str,
    ) -> zbus::Result<()>;

    /// Someone is playing (RUY-588): rate-limited by the core, carries nothing.
    #[zbus(signal)]
    async fn user_active(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    /// `RouteChanged` (named apart from the `Route` property's own change helper).
    #[zbus(signal, name = "RouteChanged")]
    async fn route_switched(
        emitter: &SignalEmitter<'_>,
        route: &str,
        instance: &str,
    ) -> zbus::Result<()>;
}

/// `emitter` aimed at `name` alone: a unicast signal, which the bus delivers to that connection
/// only. `None` for what is no bus name, so a test's stream is never broadcast.
fn only<'a>(emitter: &'a SignalEmitter<'a>, name: &'a str) -> Option<SignalEmitter<'a>> {
    let destination = zbus::names::BusName::try_from(name).ok()?;
    Some(emitter.clone().set_destination(destination))
}

/// Emits what the router announced, in order.
pub async fn announce(connection: Connection, notices: async_channel::Receiver<Notice>) {
    let iface = match connection
        .object_server()
        .interface::<_, InputIface>(OBJECT_PATH)
        .await
    {
        Ok(iface) => iface,
        Err(err) => return eprintln!("ruya-inputd: no Input1 object to signal from: {err}"),
    };
    while let Ok(notice) = notices.recv().await {
        let emitter = iface.signal_emitter();
        let result = match &notice {
            Notice::DeviceAdded(d) => InputIface::device_added(emitter, record(d)).await,
            Notice::DeviceChanged(d) => InputIface::device_changed(emitter, record(d)).await,
            Notice::DeviceRemoved { id, instance } => {
                InputIface::device_removed(emitter, id, instance).await
            }
            Notice::RouteChanged { route, instance } => {
                let props = iface.get().await.route_changed(emitter).await;
                let sig = InputIface::route_switched(emitter, route, instance).await;
                props.and(sig)
            }
            Notice::TestInput {
                caller,
                device_id,
                input,
                value,
                source,
            } => match only(emitter, caller) {
                Some(to) => InputIface::test_input(&to, device_id, input, *value, source).await,
                None => Ok(()),
            },
            Notice::TestEnded {
                caller,
                device_id,
                reason,
            } => match only(emitter, caller) {
                Some(to) => InputIface::test_ended(&to, device_id, reason).await,
                None => Ok(()),
            },
            Notice::ProfilesChanged { profile } => {
                InputIface::profiles_changed(emitter, profile).await
            }
            Notice::ConfirmButtonChanged => iface.get().await.confirm_button_changed(emitter).await,
            Notice::ActiveInput { device_id, family } => {
                InputIface::active_input_changed(emitter, device_id, family).await
            }
            Notice::UserActive => InputIface::user_active(emitter).await,
            Notice::PlayersChanged(players) => {
                let now = Instant::now();
                let list = players.iter().map(|p| player(p, now)).collect();
                InputIface::players_changed(emitter, list).await
            }
            Notice::ForeignInput { device_id, kind } => {
                InputIface::foreign_input(emitter, device_id, kind).await
            }
            Notice::Journal(_)
            | Notice::PadsPrepared { .. }
            | Notice::SaveOwners(_)
            | Notice::ReadProfiles { .. }
            | Notice::ProfilesRead { .. } => Ok(()),
        };
        if let Err(err) = result {
            eprintln!("ruya-inputd: emitting {notice:?} failed: {err}");
        }
    }
}

/// The one process of the name, before it touches any device or state. `session`: on the session bus.
pub async fn instance(session: bool) -> Result<Instance, ruya_bus::Error> {
    Instance::open(ruya_bus::bus(session), BUS_NAME).await
}

/// What a look for another process of the name found.
pub type Opened = Result<Instance, ruya_bus::Error>;

/// A look that goes on for as long as the bus takes to answer.
pub type Look = Pin<Box<dyn Future<Output = Opened> + Send>>;

/// What `look` finds within `limit`, or `look` itself when the bus has not answered yet: the navigation keys start
/// without the bus, and whoever ends the look learns of another process then.
pub async fn first_look(mut look: Look, limit: Duration) -> Result<Opened, Look> {
    let found = ruya_bus::call::within(limit, &mut look).await;
    found.ok_or(look)
}

/// Serves the object, takes the name and runs the signal and caller tasks until the connection
/// ends; answers why it does not serve (any more).
pub async fn serve(
    instance: &Instance,
    shared: Arc<Shared>,
    notices: async_channel::Receiver<Notice>,
) -> ruya_bus::Error {
    let iface = InputIface::new(shared.clone());
    if let Err(err) = instance.serve_at(OBJECT_PATH, iface).await {
        return err;
    }
    if let Err(err) = instance.take_name().await {
        return err;
    }
    eprintln!("ruya-inputd: serving {BUS_NAME}");
    let connection = instance.connection();
    let work = futures_lite::future::zip(
        announce(connection.clone(), notices),
        follow_callers(connection.clone(), shared),
    );
    instance.until_lost(work).await
}

/// Follows `NameOwnerChanged`: a unique name that leaves the bus may be the route's caller.
pub async fn follow_callers(connection: Connection, shared: Arc<Shared>) {
    let rule = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .member("NameOwnerChanged")
        .build();
    let Ok(rule) = rule else {
        return eprintln!("ruya-inputd: cannot follow callers");
    };
    let mut stream = match MessageStream::for_match_rule(rule, &connection, None).await {
        Ok(s) => s,
        Err(err) => return eprintln!("ruya-inputd: cannot follow callers: {err}"),
    };
    while let Some(Ok(message)) = stream.next().await {
        let Ok((name, _old, new)) = message.body().deserialize::<(String, String, String)>() else {
            continue;
        };
        if new.is_empty() && name.starts_with(':') {
            shared.with(|r| r.caller_left(&name, Instant::now()));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zbus::Variant;

    #[test]
    fn a_device_record_has_the_model_key_next_to_the_family() {
        let d = DeviceRecord {
            id: "bluetooth-054c-0ce6-0123456789ab".into(),
            instance: "bluetooth-054c-0ce6-0123456789ab#1".into(),
            name: "DualSense Wireless Controller".into(),
            family: "playstation".into(),
            connection: "bluetooth".into(),
            model: "dualsense".into(),
            layout: String::new(),
            battery: -1,
            charging: false,
            slot: 0,
            profile: String::new(),
            owner: String::new(),
            routed: false,
        };
        let dict = record(&d);
        let text = |key: &str| match dict.get(key).map(|v| &**v) {
            Some(Variant::Str(s)) => s.as_str().to_owned(),
            other => panic!("{key}: {other:?}"),
        };
        assert_eq!(text("family"), "playstation");
        assert_eq!(text("model"), "dualsense");
        assert_eq!(dict.len(), 13, "the contract's keys, no more");
    }

    #[test]
    fn a_player_record_has_the_contract_keys() {
        let now = Instant::now();
        let mut p = Player {
            slot: 2,
            profile: "p2".into(),
            device_id: "usb-045e-028e-0123456789ab".into(),
            held_until: None,
        };
        let dict = player(&p, now);
        assert_eq!(dict.get("slot").map(|v| &**v), Some(&Variant::U32(2)));
        assert_eq!(dict.get("held").map(|v| &**v), Some(&Variant::Bool(false)));
        assert_eq!(dict.get("held_secs").map(|v| &**v), Some(&Variant::U32(0)));
        // A held seat (RUY-627): held, and the seconds left, rounded up.
        p.held_until = Some(now + std::time::Duration::from_millis(41_500));
        let held = player(&p, now);
        assert_eq!(held.get("held").map(|v| &**v), Some(&Variant::Bool(true)));
        assert_eq!(held.get("held_secs").map(|v| &**v), Some(&Variant::U32(42)));
        match dict.get("device_id").map(|v| &**v) {
            Some(Variant::Str(s)) => assert_eq!(s.as_str(), "usb-045e-028e-0123456789ab"),
            other => panic!("device_id: {other:?}"),
        }
        assert_eq!(dict.len(), 5, "the contract's keys, no more");
    }
}

#[cfg(test)]
mod prepare_tests {
    //! PreparePads over the adapter (RUY-837): the call waits for the router's answer.
    use super::*;
    use crate::accounts::FixedAccounts;
    use crate::pad::{PadButton, PadInput};
    use crate::routing::{Created, NullBackend, PadInfo, PadKey, VirtualId, VirtualSpec};
    use crate::udev::UdevEvent;

    /// A uinput and filesystem that always work.
    struct Works;

    impl Backend for Works {
        fn nav_keys(&mut self, _: &[crate::mapping::KeyEvent]) {}
        fn create_virtual(&mut self, _: PadKey, _: &VirtualSpec) -> Result<Created, String> {
            Ok(Created {
                id: 1,
                sysname: Some("input101".into()),
            })
        }
        fn destroy_virtual(&mut self, _: VirtualId) {}
        fn write_virtual(&mut self, _: VirtualId, _: &[crate::pad::OutEvent]) {}
        fn write_matched(
            &mut self,
            _: VirtualId,
            _: &crate::pad::PadState,
            _: &crate::sensors::Sensors,
            _: u64,
        ) {
        }
        fn start_sensors(&mut self, _: PadKey, _: u64) {}
        fn stop_sensors(&mut self, _: PadKey) {}
        fn shows(&mut self, _: VirtualId, _: &str, _: &crate::pad::PadState) -> bool {
            true
        }
        fn uhid_node(&mut self, _: &str) -> Option<crate::routing::UhidNode> {
            None
        }
        fn node_of(&mut self, _: &str) -> Option<String> {
            Some("/dev/input/event21".into())
        }
        fn read_acl(&mut self, _: &str) -> Option<Vec<u8>> {
            None
        }
        fn write_acl(&mut self, _: &str, _: &[u8]) -> Result<(), String> {
            Ok(())
        }
        fn is_own(&mut self, sysname: &str) -> bool {
            sysname == "input101"
        }
        fn is_nav(&mut self, _: &str) -> bool {
            false
        }
        fn renew_nav(&mut self) -> Result<String, String> {
            Err("no navigation keyboard here".into())
        }
        fn ff_upload(&mut self, _: PadKey, _: i16, _: &crate::pad::Rumble) -> Result<i16, i32> {
            Err(0)
        }
        fn ff_play(&mut self, _: PadKey, _: i16, _: i32) {}
        fn ff_erase(&mut self, _: PadKey, _: i16) {}
    }

    const STK: &str = "net.supertuxkart.SuperTuxKart";
    const STK_ITEM: &str = "flatpak:net.supertuxkart.SuperTuxKart";

    fn shared(backend: DynBackend) -> Arc<Shared> {
        let router = Router::new(backend, Box::new(FixedAccounts(vec![("p1".into(), 1001)])));
        Shared::new(router).0
    }

    /// p1 is signed in by the pad `a`, on devices that always work.
    fn seated() -> Arc<Shared> {
        let shared = shared(Box::new(Works));
        let now = Instant::now();
        // The pad signs p1 in (its press, then the route), so it is seat 1.
        shared.with(|r| {
            let info = PadInfo {
                id: "a".into(),
                ..PadInfo::default()
            };
            let key = r.add_pad(info, now);
            r.input(key, &[PadInput::Button(PadButton::South, true)]);
            r.input(key, &[PadInput::Button(PadButton::South, false)]);
            r.route_app("shell", "", "", "p1", "", ":1.5", now)
        });
        shared
    }

    /// udev has processed the virtual pad's node.
    fn node_appears(shared: &Shared) {
        shared.with(|r| {
            r.udev_event(&UdevEvent {
                action: "add".into(),
                subsystem: "input".into(),
                devpath: "/devices/virtual/input/input101/event21".into(),
                devname: "/dev/input/event21".into(),
                ..UdevEvent::default()
            })
        });
    }

    #[test]
    fn prepare_pads_answers_once_the_pad_is_ready() {
        let shared = seated();
        let mut call = Box::pin(shared.prepare(STK, STK_ITEM, "p1", "xbox"));
        // The pad is made, its ACL is not set: no answer yet.
        assert_eq!(
            futures_lite::future::block_on(futures_lite::future::poll_once(&mut call)),
            None
        );
        node_appears(&shared);
        assert_eq!(futures_lite::future::block_on(call), Status::Ok);
        assert!(shared.waiters().is_empty());
    }

    #[test]
    fn prepare_pads_answers_a_refusal_and_a_preparation_with_no_pad_at_once() {
        let shared = shared(Box::new(NullBackend));
        let block = |f| futures_lite::future::block_on(f);
        assert_eq!(
            block(shared.prepare(STK, STK_ITEM, "p1", "xbox")),
            Status::NotAllowed
        );
        assert!(shared.waiters().is_empty(), "a refusal leaves no waiter");
        shared.with(|r| r.route_app("shell", "", "", "p1", "", ":1.5", Instant::now()));
        assert_eq!(
            block(shared.prepare(STK, STK_ITEM, "p1", "xbox")),
            Status::Ok
        );
        assert!(shared.waiters().is_empty());
    }

    #[test]
    fn a_preparation_with_other_pads_ends_the_one_before_and_not_itself() {
        let shared = seated();
        // A call's answer, `None` while it has none.
        fn answer(call: &mut (impl Future<Output = Status> + Unpin)) -> Option<Status> {
            futures_lite::future::block_on(futures_lite::future::poll_once(call))
        }
        let mut first = Box::pin(shared.prepare(STK, STK_ITEM, "p1", "xbox"));
        assert_eq!(answer(&mut first), None);
        let mut second = Box::pin(shared.prepare(STK, STK_ITEM, "p1", "match"));
        assert_eq!(answer(&mut second), None);
        assert_eq!(answer(&mut first), Some(Status::NotAllowed));
        node_appears(&shared);
        assert_eq!(answer(&mut second), Some(Status::Ok));
        // An app that gets Xbox pads whatever it says has its answer too.
        let mut kit = Box::pin(shared.prepare(
            "org.ruyaos.RomManager",
            "flatpak:org.ruyaos.RomManager",
            "p1",
            "match",
        ));
        assert_eq!(answer(&mut kit), None);
        node_appears(&shared);
        assert_eq!(answer(&mut kit), Some(Status::Ok));
        let mut other = Box::pin(shared.prepare(STK, STK_ITEM, "p1", "auto"));
        assert_eq!(answer(&mut other), Some(Status::Invalid));
        assert!(shared.waiters().is_empty());
    }
}

#[cfg(test)]
mod reading_tests {
    //! The controller profiles are read and written on a thread of their own (RUY-2480, RUY-2486),
    //! over storage that answers when the test says so.
    use super::*;
    use crate::accounts::{Account, Accounts};
    use crate::book::{Book, Files, MemStore, ASSIGNMENTS, SETTINGS};
    use crate::owners::Owners;
    use crate::pad::{PadButton, PadInput};
    use crate::routing::{NullBackend, PadInfo, PadKey};
    use futures_lite::future::{block_on, poll_once};
    use ruya_contract_test::pair::within_a_minute;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::mpsc;
    use std::thread;

    const STK: &str = "net.supertuxkart.SuperTuxKart";
    const STK_ITEM: &str = "flatpak:net.supertuxkart.SuperTuxKart";
    const MINE: &str =
        r#"{"schema_version":1,"id":"mine","name":"Mine","scope":{"type":"global"}}"#;

    /// Storage that has looked at the files and then waits for a word with each read, and, while
    /// `hold` is set, with each call that writes, removes or lists.
    struct Slow {
        files: MemStore,
        go: Mutex<mpsc::Receiver<io::Result<()>>>,
        reads: AtomicUsize,
        hold: AtomicBool,
        /// Every call but the reads, as it was made.
        log: Mutex<Vec<String>>,
    }

    impl Slow {
        fn disk(&self, what: String) -> io::Result<()> {
            locked(&self.log).push(what);
            if !self.hold.load(Ordering::SeqCst) {
                return Ok(());
            }
            match locked(&self.go).recv() {
                Ok(word) => word,
                Err(_) => panic!("no word: the test is over"),
            }
        }
    }

    impl ProfileStore for Slow {
        fn read_all(&self, console: &str) -> io::Result<Files> {
            let files = self.files.read_all(console);
            self.reads.fetch_add(1, Ordering::SeqCst);
            match locked(&self.go).recv() {
                Ok(word) => word.and(files),
                Err(_) => panic!("no word: the test is over"),
            }
        }
        fn write(&self, console: &str, name: &str, text: &str) -> io::Result<()> {
            match self.disk(format!("write {console}/{name}")) {
                // The new file is in place, its directory is not flushed.
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {
                    self.files.write(console, name, text)?;
                    Err(e)
                }
                word => word.and_then(|()| self.files.write(console, name, text)),
            }
        }
        fn remove(&self, console: &str, name: &str) -> io::Result<()> {
            self.disk(format!("remove {console}/{name}"))?;
            self.files.remove(console, name)
        }
        fn sync(&self, console: &str) -> io::Result<()> {
            self.disk(format!("sync {console}"))?;
            self.files.sync(console)
        }
        fn remove_all(&self, console: &str) -> io::Result<()> {
            self.disk(format!("remove_all {console}"))?;
            self.files.remove_all(console)
        }
        fn set_aside(&self, console: &str, name: &str) -> io::Result<String> {
            self.files.set_aside(console, name)
        }
        fn list_consoles(&self) -> io::Result<Vec<String>> {
            self.disk("list".to_owned())?;
            self.files.list_consoles()
        }
    }

    /// What the disk does with a call.
    #[derive(Clone, Copy)]
    enum Word {
        Ok,
        Fails,
        /// A write whose file is in place and whose flush failed.
        NotFlushed,
    }

    /// The player p1 and the guest g1, and how often anybody asked for one.
    struct Counted(Arc<AtomicUsize>);

    impl Accounts for Counted {
        fn account(&self, profile: &str) -> Option<Account> {
            self.0.fetch_add(1, Ordering::SeqCst);
            let (uid, guest) = match profile {
                "p1" => (1001, false),
                "g1" => (1002, true),
                _ => return None,
            };
            Some(Account { uid, guest })
        }
    }

    /// The service on slow storage where p1 has the profile "mine" for every pad and Confirm on East
    /// for the pad a, which is connected.
    struct Rig {
        shared: Arc<Shared>,
        notices: async_channel::Receiver<Notice>,
        store: Arc<Slow>,
        go: mpsc::Sender<io::Result<()>>,
        lookups: Arc<AtomicUsize>,
        pad: PadKey,
    }

    /// What `f` answers, on a thread of its own: a test that would wait for ever fails.
    fn in_time<R: Send + 'static>(f: impl FnOnce() -> R + Send + 'static) -> R {
        answer(&started(f))
    }

    fn started<R: Send + 'static>(f: impl FnOnce() -> R + Send + 'static) -> mpsc::Receiver<R> {
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || tx.send(f()));
        rx
    }

    fn answer<R>(rx: &mpsc::Receiver<R>) -> R {
        rx.recv_timeout(Duration::from_secs(30)).expect("in time")
    }

    impl Rig {
        fn new() -> Rig {
            let (go, wait) = mpsc::channel();
            let store = Arc::new(Slow {
                files: MemStore::default()
                    .with("p1", "mine.json", MINE)
                    .with("p1", ASSIGNMENTS, r#"{"global":{"all":"mine"}}"#)
                    .with("p1", SETTINGS, r#"{"confirm_buttons":{"a":"east"}}"#),
                go: Mutex::new(wait),
                reads: AtomicUsize::new(0),
                hold: AtomicBool::new(false),
                log: Mutex::new(Vec::new()),
            });
            Rig::over(store, go)
        }

        /// The service started on the files of `store`.
        fn over(store: Arc<Slow>, go: mpsc::Sender<io::Result<()>>) -> Rig {
            let lookups = Arc::new(AtomicUsize::new(0));
            let mut router = Router::new(
                Box::new(NullBackend) as DynBackend,
                Box::new(Counted(lookups.clone())),
            );
            router.set_book(Book::new(store.clone()));
            let (shared, notices) = Shared::new(router);
            let info = PadInfo {
                id: "a".into(),
                ..PadInfo::default()
            };
            let pad = shared.with(|r| r.add_pad(info, Instant::now()));
            Rig {
                shared,
                notices,
                store,
                go,
                lookups,
                pad,
            }
        }

        fn tap(&self) {
            let (shared, pad) = (self.shared.clone(), self.pad);
            in_time(move || {
                shared.with(|r| r.input(pad, &[PadInput::Button(PadButton::South, true)]));
                shared.with(|r| r.input(pad, &[PadInput::Button(PadButton::South, false)]));
            });
        }

        fn sign_in(&self) -> Status {
            let shared = self.shared.clone();
            in_time(move || {
                shared.with(|r| r.route_app("shell", "", "", "p1", "", ":1.5", Instant::now()))
            })
        }

        /// `ListProfiles` as the bus has it: the status and the ids, once it answers.
        fn list(&self) -> mpsc::Receiver<(String, usize)> {
            let iface = InputIface::new(self.shared.clone());
            started(move || {
                let (status, list) = futures_lite::future::block_on(iface.list_profiles("p1"));
                (status, list.len())
            })
        }

        fn wait_for(&self, what: impl Fn(&Rig) -> bool) {
            let end = Instant::now() + Duration::from_secs(30);
            while !what(self) {
                assert!(Instant::now() < end, "in time");
                thread::yield_now();
            }
        }

        /// The service with p1's profiles read and nothing announced yet to look at.
        fn read() -> Rig {
            let rig = Rig::new();
            let list = rig.list();
            rig.go.send(Ok(())).expect("sent");
            assert_eq!(answer(&list), ("ok".to_owned(), 3));
            rig.announced();
            rig
        }

        fn restarted(&self) -> Rig {
            let rig = Rig::over(self.store.clone(), self.go.clone());
            let list = rig.list();
            rig.go.send(Ok(())).expect("sent");
            assert_eq!(answer(&list).0, "ok");
            rig.announced();
            rig
        }

        /// The disk's words for the calls that come, while it is held.
        fn words(&self, words: &[Word]) {
            for word in words {
                let word = match word {
                    Word::Ok => Ok(()),
                    Word::Fails => Err(io::Error::other("no")),
                    Word::NotFlushed => Err(io::ErrorKind::Interrupted.into()),
                };
                self.go.send(word).expect("sent");
            }
        }

        /// The chain of what applies to p1 on any pad with no game.
        fn chain(&self) -> Vec<String> {
            let iface = self.iface();
            within_a_minute(iface.get_effective_profile("p1", "", "", "")).2
        }

        fn iface(&self) -> InputIface {
            InputIface::new(self.shared.clone())
        }

        fn hold(&self) {
            self.store.hold.store(true, Ordering::SeqCst);
        }

        /// The disk answers: the call that waits, and all after it.
        fn release(&self) {
            self.store.hold.store(false, Ordering::SeqCst);
            self.go.send(Ok(())).expect("a call waits");
        }

        fn log(&self) -> Vec<String> {
            locked(&self.store.log).clone()
        }

        /// The files of p1: (name, text).
        fn files(&self) -> Vec<(String, String)> {
            let files = self.store.files.read_all("p1").expect("p1");
            let control = files.assignments.map(|t| (ASSIGNMENTS.to_owned(), t));
            files.profiles.into_iter().chain(control).collect()
        }

        fn reads(&self) -> usize {
            self.store.reads.load(Ordering::SeqCst)
        }

        /// What was announced since the last look: `ProfilesChanged`, the Confirm button.
        fn announced(&self) -> (usize, usize) {
            let mut said = (0, 0);
            while let Ok(notice) = self.notices.try_recv() {
                match notice {
                    Notice::ProfilesChanged { .. } => said.0 += 1,
                    Notice::ConfirmButtonChanged => said.1 += 1,
                    _ => {}
                }
            }
            said
        }
    }

    #[test]
    fn slow_storage_holds_up_no_pad_no_route_and_no_preparation() {
        let rig = Rig::new();
        rig.tap();
        assert_eq!(rig.sign_in(), Status::Ok);
        rig.wait_for(|rig| rig.reads() == 1);
        let calls = [rig.list(), rig.list()];
        rig.wait_for(|rig| rig.shared.readers().len() == 2);
        assert_eq!(rig.announced(), (0, 1), "the sign-in's");
        let shared = rig.shared.clone();
        let prepare =
            move || futures_lite::future::block_on(shared.prepare(STK, STK_ITEM, "p1", "xbox"));
        // The null backend makes no pad, so there is none to wait for.
        assert_eq!(in_time(prepare), Status::Ok);
        rig.tap();
        let shared = rig.shared.clone();
        let game = move || {
            shared.with(|r| r.route_app("app", "i1", STK, "p1", "xbox", ":1.5", Instant::now()))
        };
        assert_eq!(in_time(game), Status::Ok);
        rig.tap();
        assert_eq!(rig.shared.with(|r| r.confirm_button()), "family");
        for call in &calls {
            assert_eq!(call.try_recv(), Err(mpsc::TryRecvError::Empty), "waits");
        }
        assert_eq!(rig.reads(), 1, "one read for all of them");
        rig.go.send(Ok(())).expect("the read waits");
        for call in &calls {
            assert_eq!(answer(call), ("ok".to_owned(), 3), "both built-ins, mine");
        }
        assert_eq!(rig.announced(), (1, 1));
        assert_eq!(rig.shared.with(|r| r.confirm_button()), "east");
        assert_eq!(answer(&rig.list()).0, "ok", "read once");
        assert_eq!((rig.reads(), rig.announced()), (1, (0, 0)));
        assert!(rig.shared.readers().is_empty());
    }

    #[test]
    fn a_failed_read_answers_failed_writes_nothing_and_is_tried_again_by_the_next_call() {
        let rig = Rig::new();
        let iface = InputIface::new(rig.shared.clone());
        let assign = started(move || {
            futures_lite::future::block_on(iface.assign_profile("p1", "global", "", "nintendo"))
        });
        rig.go.send(Err(io::Error::other("no"))).expect("sent");
        assert_eq!(answer(&assign), "failed");
        assert_eq!(rig.log(), Vec::<String>::new());
        assert_eq!((rig.reads(), rig.announced()), (1, (0, 0)), "no signal");
        let list = rig.list();
        rig.go.send(Ok(())).expect("sent");
        assert_eq!(answer(&list), ("ok".to_owned(), 3));
        assert_eq!((rig.reads(), rig.announced()), (2, (1, 0)));
    }

    #[test]
    fn a_forget_during_a_read_comes_after_it_and_the_next_list_finds_nothing() {
        let rig = Rig::new();
        assert_eq!(rig.sign_in(), Status::Ok);
        rig.wait_for(|rig| rig.reads() == 1);
        let iface = rig.iface();
        let mut forget = Box::pin(iface.forget_console_profile("p1"));
        assert_eq!(block_on(poll_once(&mut forget)), None);
        rig.tap();
        assert_eq!(rig.log(), Vec::<String>::new(), "the read first");
        rig.go.send(Ok(())).expect("the read");
        assert_eq!(within_a_minute(forget), "ok");
        assert_eq!(rig.shared.with(|r| r.confirm_button()), "family");
        let list = rig.list();
        rig.go.send(Ok(())).expect("read anew");
        assert_eq!(answer(&list), ("ok".to_owned(), 2), "the built-ins alone");
    }

    #[test]
    fn what_applies_to_a_guest_waits_for_both_reads_and_then_takes_one_account_lookup() {
        let rig = Rig::new();
        assert_eq!(rig.sign_in(), Status::Ok);
        let effective = || {
            let iface = InputIface::new(rig.shared.clone());
            started(move || {
                futures_lite::future::block_on(iface.get_effective_profile("g1", "", STK, STK_ITEM))
            })
        };
        let call = effective();
        rig.wait_for(|rig| rig.shared.readers().iter().any(|(who, _)| who == "p1"));
        rig.go.send(Ok(())).expect("p1's read");
        rig.wait_for(|rig| rig.reads() == 2);
        assert_eq!(call.try_recv(), Err(mpsc::TryRecvError::Empty), "g1's too");
        rig.go.send(Ok(())).expect("g1's read");
        let (status, _, chain) = answer(&call);
        assert_eq!((status.as_str(), chain), ("ok", vec!["default".to_owned()]));

        let before = rig.lookups.load(Ordering::SeqCst);
        assert_eq!(answer(&effective()).0, "ok");
        assert_eq!(rig.lookups.load(Ordering::SeqCst), before + 1);
    }

    fn profile(id: &str, name: &str) -> String {
        format!(r#"{{"schema_version":1,"id":"{id}","name":"{name}","scope":{{"type":"global"}}}}"#)
    }

    /// Polls a call once: it has asked for its write, and has no answer yet.
    fn pending<T: std::fmt::Debug>(call: &mut Pin<Box<impl Future<Output = T> + ?Sized>>) {
        if let Some(answer) = block_on(poll_once(call)) {
            panic!("answered before the disk did: {answer:?}");
        }
    }

    #[test]
    fn a_disk_that_does_not_answer_a_write_holds_up_no_pad_no_route_and_no_preparation() {
        let rig = Rig::read();
        let dir = tempfile::tempdir().expect("dir");
        rig.shared
            .with(|r| r.set_owners(Owners::load(dir.path().to_path_buf())));
        rig.hold();
        let iface = rig.iface();
        let new = profile("new", "New");
        let mut save = Box::pin(iface.save_profile("p1", &new));
        pending(&mut save);
        rig.wait_for(|rig| rig.log().len() == 1);
        rig.tap();
        assert_eq!(rig.sign_in(), Status::Ok);
        rig.tap();
        let shared = rig.shared.clone();
        let prepare = move || block_on(shared.prepare(STK, STK_ITEM, "p1", "xbox"));
        assert_eq!(in_time(prepare), Status::Ok);
        let shared = rig.shared.clone();
        let game = move || {
            shared.with(|r| r.route_app("app", "i1", STK, "p1", "xbox", ":1.5", Instant::now()))
        };
        assert_eq!(in_time(game), Status::Ok);
        rig.tap();
        assert_eq!(answer(&rig.list()), ("ok".to_owned(), 3), "not saved yet");
        let owners = dir.path().join("owners.json");
        assert!(!owners.exists(), "the sign-in's owner waits its turn");
        pending(&mut save);
        rig.release();
        assert_eq!(within_a_minute(save).0, "ok");
        assert_eq!(answer(&rig.list()), ("ok".to_owned(), 4));
        rig.shared.finish_writes();
        let text = std::fs::read_to_string(owners).expect("written");
        assert!(text.contains(r#""profile":"p1""#), "{text}");
    }

    #[test]
    fn every_call_that_writes_answers_once_the_disk_has_and_holds_no_lock_meanwhile() {
        let rig = Rig::read();
        let iface = rig.iface();
        let new = profile("new", "New");
        let once = |mut call: Pin<Box<dyn Future<Output = String> + '_>>, last: &str| {
            let before = rig.log().len();
            rig.hold();
            pending(&mut call);
            rig.wait_for(|rig| rig.log().len() > before);
            rig.tap();
            pending(&mut call);
            rig.release();
            assert_eq!(within_a_minute(call), "ok", "{last}");
            assert_eq!(rig.log().last().map(String::as_str), Some(last));
        };
        once(
            Box::pin(async { iface.save_profile("p1", &new).await.0 }),
            "write p1/new.json",
        );
        once(
            Box::pin(iface.assign_profile("p1", "global", "", "nintendo")),
            "write p1/_assignments.json",
        );
        once(
            Box::pin(iface.set_confirm_button("p1", "a", "south")),
            "write p1/_settings.json",
        );
        once(Box::pin(iface.delete_profile("p1", "mine")), "sync p1");
        once(
            Box::pin(async { iface.stored_console_profiles().await.0 }),
            "list",
        );
        once(
            Box::pin(iface.forget_console_profile("p1")),
            "remove_all p1",
        );
    }

    #[test]
    fn two_calls_in_a_row_keep_what_both_wrote() {
        let rig = Rig::read();
        let iface = rig.iface();
        for family in ["xbox", "nintendo"] {
            let id = format!("own-{family}");
            let text = format!(
                r#"{{"schema_version":1,"id":"{id}","name":"N","scope":{{"type":"global"}},"match":{{"family":"{family}"}}}}"#
            );
            assert_eq!(within_a_minute(iface.save_profile("p1", &text)).0, "ok");
        }
        rig.hold();
        let mut first = Box::pin(iface.assign_profile("p1", "global", "family:xbox", "own-xbox"));
        let mut second =
            Box::pin(iface.assign_profile("p1", "global", "family:nintendo", "own-nintendo"));
        pending(&mut first);
        pending(&mut second);
        rig.release();
        assert_eq!(within_a_minute(first), "ok");
        assert_eq!(within_a_minute(second), "ok");
        let files = rig.files();
        let (_, text) = files.iter().find(|(n, _)| n == ASSIGNMENTS).expect("file");
        for slot in ["all", "family:xbox", "family:nintendo"] {
            assert!(text.contains(&format!("\"{slot}\"")), "{text}");
        }
        let (one, two) = (profile("one", "One"), profile("two", "Two"));
        rig.hold();
        let mut first = Box::pin(iface.save_profile("p1", &one));
        let mut second = Box::pin(iface.save_profile("p1", &two));
        pending(&mut first);
        pending(&mut second);
        rig.release();
        assert_eq!(within_a_minute(first).0, "ok");
        assert_eq!(within_a_minute(second).0, "ok");
        assert_eq!(answer(&rig.list()), ("ok".to_owned(), 7));
    }

    #[test]
    fn a_write_that_fails_leaves_memory_and_file_as_they_were() {
        let rig = Rig::read();
        let before = rig.files();
        rig.hold();
        let iface = rig.iface();
        let changed = profile("mine", "Changed");
        let mut save = Box::pin(iface.save_profile("p1", &changed));
        pending(&mut save);
        rig.words(&[Word::Fails, Word::Ok]); // the write, then the look at the files
        assert_eq!(within_a_minute(save).0, "failed");
        assert_eq!(rig.files(), before);
        let (status, json) = block_on(iface.get_profile("p1", "mine"));
        assert_eq!(status, "ok");
        assert!(json.contains("\"Mine\""), "{json}");
        assert_eq!(rig.announced(), (0, 0));
    }

    #[test]
    fn a_profile_forgotten_or_deleted_while_its_write_waits_does_not_come_back() {
        let changed = profile("mine", "Changed");
        // Forgotten or deleted after the write was asked for.
        let rig = Rig::read();
        rig.hold();
        let iface = rig.iface();
        let mut save = Box::pin(iface.save_profile("p1", &changed));
        let mut delete = Box::pin(iface.delete_profile("p1", "mine"));
        pending(&mut save);
        pending(&mut delete);
        rig.release();
        assert_eq!(within_a_minute(save).0, "ok");
        assert_eq!(within_a_minute(delete), "ok");
        assert_eq!(answer(&rig.list()), ("ok".to_owned(), 2));
        assert!(rig.files().iter().all(|(name, _)| name != "mine.json"));

        // A write asked for while the forget was still at the disk.
        let rig = Rig::read();
        rig.hold();
        let iface = rig.iface();
        let mut forget = Box::pin(iface.forget_console_profile("p1"));
        pending(&mut forget);
        let mut save = Box::pin(iface.save_profile("p1", &changed));
        pending(&mut save);
        rig.release();
        assert_eq!(within_a_minute(forget), "ok");
        assert_eq!(within_a_minute(save).0, "failed");
        assert_eq!(rig.files(), Vec::new());
        assert_eq!(rig.log(), ["remove_all p1"]);
    }

    #[test]
    fn the_removals_of_a_forget_are_flushed_once_at_their_end() {
        let rig = Rig::new();
        let item = |id: &str| {
            format!(
                r#"{{"schema_version":1,"id":"{id}","name":"N","scope":{{"type":"game","game_id":"{STK_ITEM}"}}}}"#
            )
        };
        for id in ["x", "y", "z"] {
            let (name, text) = (format!("{id}.json"), item(id));
            rig.store.files.write("p1", &name, &text).expect("set up");
        }
        let iface = rig.iface();
        let forgotten = started(move || block_on(iface.forget_item_controls("p1", STK_ITEM)));
        rig.go.send(Ok(())).expect("the read");
        assert_eq!(answer(&forgotten), "ok");
        let done = [
            "remove p1/x.json",
            "remove p1/y.json",
            "remove p1/z.json",
            "sync p1",
        ];
        assert_eq!(rig.log(), done);
    }

    #[test]
    fn a_forget_whose_flush_fails_says_so_and_a_repeat_flushes_again() {
        let rig = Rig::new();
        let game = format!(
            r#"{{"schema_version":1,"id":"x","name":"N","scope":{{"type":"game","game_id":"{STK_ITEM}"}}}}"#
        );
        rig.store
            .files
            .write("p1", "x.json", &game)
            .expect("set up");
        let list = rig.list();
        rig.go.send(Ok(())).expect("the read");
        assert_eq!(answer(&list), ("ok".to_owned(), 4));
        rig.announced();
        rig.hold();
        let iface = rig.iface();
        let mut forget = Box::pin(iface.forget_item_controls("p1", STK_ITEM));
        pending(&mut forget);
        rig.words(&[Word::Ok, Word::Fails, Word::Ok]); // the file, the flush, the look
        assert_eq!(within_a_minute(forget), "failed");
        assert_eq!(rig.announced(), (1, 0), "the file is gone all the same");
        rig.store.hold.store(false, Ordering::SeqCst);
        assert_eq!(
            within_a_minute(iface.forget_item_controls("p1", STK_ITEM)),
            "ok"
        );
        assert_eq!(rig.log().last().map(String::as_str), Some("sync p1"));
        assert_eq!(rig.announced(), (0, 0));
    }

    #[test]
    fn a_delete_that_fails_half_way_is_announced() {
        // The file stays, unassigned by then.
        let rig = Rig::read();
        assert_eq!(rig.chain(), ["mine", "default"]);
        rig.hold();
        let iface = rig.iface();
        let mut delete = Box::pin(iface.delete_profile("p1", "mine"));
        pending(&mut delete);
        rig.words(&[Word::Ok, Word::Fails, Word::Ok]);
        assert_eq!(within_a_minute(delete), "failed");
        assert_eq!(rig.announced(), (1, 0));
        assert_eq!(rig.chain(), ["default"]);
        assert_eq!(answer(&rig.list()), ("ok".to_owned(), 3));

        // The file is gone, the flush of that fails.
        let rig = Rig::read();
        rig.hold();
        let iface = rig.iface();
        let mut delete = Box::pin(iface.delete_profile("p1", "mine"));
        pending(&mut delete);
        rig.words(&[Word::Ok, Word::Ok, Word::Fails, Word::Ok]);
        assert_eq!(within_a_minute(delete), "failed");
        assert_eq!(rig.announced(), (1, 0));
        assert_eq!(answer(&rig.list()), ("ok".to_owned(), 2));
        rig.store.hold.store(false, Ordering::SeqCst);
        let retry = within_a_minute(iface.delete_profile("p1", "mine"));
        assert_eq!(retry, "unknown-profile");
    }

    /// "mine" as a game's profile: a save of it leaves the place "all games".
    fn mine_for_the_game() -> String {
        format!(
            r#"{{"schema_version":1,"id":"mine","name":"Mine","scope":{{"type":"game","game_id":"{STK_ITEM}"}}}}"#
        )
    }

    /// The save that moves "mine", with the disk saying `words`; "failed".
    fn failed_move(rig: &Rig, words: &[Word]) {
        rig.hold();
        let iface = rig.iface();
        let moved = mine_for_the_game();
        let mut save = Box::pin(iface.save_profile("p1", &moved));
        pending(&mut save);
        rig.words(words);
        assert_eq!(within_a_minute(save).0, "failed");
        rig.store.hold.store(false, Ordering::SeqCst);
    }

    fn save_back(rig: &Rig) {
        let iface = rig.iface();
        assert_eq!(within_a_minute(iface.save_profile("p1", MINE)).0, "ok");
    }

    #[test]
    fn what_the_files_say_after_a_later_failure_is_announced() {
        // The save's file is in place, unflushed, and cannot be read: memory keeps the old one.
        let rig = Rig::read();
        failed_move(&rig, &[Word::Ok, Word::NotFlushed, Word::Fails]);
        assert_eq!(rig.announced(), (1, 0), "out of its place");
        rig.hold();
        let iface = rig.iface();
        let mut set = Box::pin(iface.set_confirm_button("p1", "a", "south"));
        pending(&mut set);
        rig.words(&[Word::Fails, Word::Ok]); // the choice, then the look that works
        assert_eq!(within_a_minute(set), "failed");
        assert_eq!(rig.announced(), (1, 0), "the profile the files have");

        // And the other way: a choice that was not read back, found by a failed save.
        let rig = Rig::read();
        rig.tap();
        assert_eq!(rig.sign_in(), Status::Ok);
        rig.tap();
        rig.announced();
        rig.hold();
        let iface = rig.iface();
        let mut set = Box::pin(iface.set_confirm_button("p1", "a", "south"));
        pending(&mut set);
        rig.words(&[Word::NotFlushed, Word::Fails]);
        assert_eq!(within_a_minute(set), "failed");
        assert_eq!(rig.shared.with(|r| r.confirm_button()), "east");
        let changed = profile("mine", "Changed");
        let mut save = Box::pin(iface.save_profile("p1", &changed));
        pending(&mut save);
        rig.words(&[Word::Fails, Word::Ok]);
        assert_eq!(within_a_minute(save).0, "failed");
        assert_eq!(rig.shared.with(|r| r.confirm_button()), "south");
        assert_eq!(rig.announced(), (0, 1));
    }

    #[test]
    fn a_save_that_cannot_take_the_profile_out_of_its_place_changes_nothing() {
        let rig = Rig::read();
        let before = rig.files();
        failed_move(&rig, &[Word::Fails, Word::Ok]);
        assert_eq!(rig.files(), before);
        assert_eq!(rig.announced(), (0, 0));
        assert_eq!(rig.chain(), ["mine", "default"]);
    }

    #[test]
    fn a_half_done_save_leaves_no_assignment_that_comes_back() {
        for restart in [false, true] {
            let mut rig = Rig::read();
            failed_move(&rig, &[Word::Ok, Word::Fails, Word::Ok]);
            assert_eq!(rig.announced(), (1, 0), "it is assigned nowhere now");
            assert_eq!(rig.chain(), ["default"]);
            if restart {
                rig = rig.restarted();
                assert_eq!(rig.chain(), ["default"]);
            }
            save_back(&rig);
            assert_eq!(rig.chain(), ["default"]);
            assert_eq!(rig.restarted().chain(), ["default"]);
        }
    }

    #[test]
    fn a_write_whose_flush_failed_is_in_memory_as_a_restart_reads_it() {
        let rig = Rig::read();
        failed_move(&rig, &[Word::Ok, Word::NotFlushed, Word::Ok]);
        let get = |rig: &Rig| within_a_minute(rig.iface().get_profile("p1", "mine")).1;
        let now = get(&rig);
        assert!(now.contains(STK_ITEM), "{now}");
        assert_eq!(get(&rig.restarted()), now);

        // The Confirm choice too, and the property follows.
        let rig = Rig::read();
        rig.tap(); // the pad that signs p1 in is seat 1
        assert_eq!(rig.sign_in(), Status::Ok);
        rig.tap();
        assert_eq!(rig.shared.with(|r| r.confirm_button()), "east");
        rig.announced();
        rig.hold();
        let iface = rig.iface();
        let mut set = Box::pin(iface.set_confirm_button("p1", "a", "south"));
        pending(&mut set);
        rig.words(&[Word::NotFlushed, Word::Ok]);
        assert_eq!(within_a_minute(set), "failed");
        assert_eq!(rig.shared.with(|r| r.confirm_button()), "south");
        assert_eq!(rig.announced(), (0, 1));
    }

    #[test]
    fn a_stop_waits_for_the_writes_asked_for() {
        let rig = Rig::read();
        rig.hold();
        let iface = rig.iface();
        let (one, two) = (profile("one", "One"), profile("two", "Two"));
        let mut first = Box::pin(iface.save_profile("p1", &one));
        let mut second = Box::pin(iface.save_profile("p1", &two));
        pending(&mut first);
        pending(&mut second);
        let shared = rig.shared.clone();
        let stopped = started(move || shared.finish_writes());
        rig.wait_for(|rig| rig.log().len() == 1);
        assert_eq!(stopped.try_recv(), Err(mpsc::TryRecvError::Empty));
        rig.release();
        answer(&stopped);
        let names: Vec<String> = rig.files().into_iter().map(|(name, _)| name).collect();
        assert!(names.contains(&"two.json".to_owned()), "{names:?}");
    }

    #[test]
    fn a_write_that_panics_answers_failed_and_the_next_one_is_made() {
        let mut rig = Rig::read();
        rig.hold();
        let iface = rig.iface();
        let new = profile("new", "New");
        let mut save = Box::pin(iface.save_profile("p1", &new));
        pending(&mut save);
        rig.go = mpsc::channel().0; // hangs up: the storage panics
        assert_eq!(within_a_minute(save).0, "failed");
        rig.store.hold.store(false, Ordering::SeqCst);
        assert_eq!(within_a_minute(iface.save_profile("p1", &new)).0, "ok");
    }

    #[test]
    fn a_read_that_panics_ends_too() {
        let mut rig = Rig::new();
        let list = rig.list();
        rig.wait_for(|rig| rig.reads() == 1);
        rig.go = mpsc::channel().0; // hangs up: the storage panics
        assert_eq!(answer(&list), ("failed".to_owned(), 0));
    }
}

#[cfg(test)]
mod removed_games_tests {
    //! `StoredItems` and `ForgetItemControls` for every player (RUY-2455): nobody is signed in.
    use super::*;
    use crate::accounts::FixedAccounts;
    use crate::book::{Book, MemStore, ASSIGNMENTS};
    use crate::routing::NullBackend;
    use futures_lite::future::block_on;

    const EMU: &str = "flatpak:org.example.Emu";
    const ROM: &str = "rom:0123456789abcdef0123456789abcdef";
    const OTHER: &str = "rom:00000000000000000000000000000001";

    fn profile_of(id: &str, item: &str) -> String {
        format!(
            r#"{{"schema_version":1,"id":"{id}","name":"N","scope":{{"type":"game","game_id":"{item}"}}}}"#
        )
    }

    fn assigned(item: &str, id: &str) -> String {
        format!(r#"{{"global":{{}},"items":{{"{item}":{{"all":"{id}"}}}}}}"#)
    }

    /// p1 has a profile of the ROM (in force) and one of another ROM (not), p2 one of the
    /// emulator, and "gone" (no account any more) a profile of its own.
    fn served() -> (InputIface, Arc<MemStore>) {
        let files = MemStore::default()
            .with("p1", "a.json", &profile_of("a", ROM))
            .with("p1", "b.json", &profile_of("b", OTHER))
            .with("p1", ASSIGNMENTS, &assigned(ROM, "a"))
            .with("p2", "d.json", &profile_of("d", EMU))
            .with(
                "gone",
                "c.json",
                &profile_of("c", "flatpak:org.example.Gone"),
            );
        let store = Arc::new(files);
        let accounts = vec![("p1".into(), 1001), ("p2".into(), 1002)];
        let mut router = Router::new(
            Box::new(NullBackend) as DynBackend,
            Box::new(FixedAccounts(accounts)),
        );
        router.set_book(Book::new(store.clone()));
        let (shared, _notices) = Shared::new(router);
        (InputIface::new(shared), store)
    }

    fn stored(iface: &InputIface) -> (String, Vec<String>) {
        block_on(iface.stored_items())
    }

    fn forget(iface: &InputIface, item: &str) -> String {
        block_on(iface.forget_item_controls("", item))
    }

    fn ok(items: &[&str]) -> (String, Vec<String>) {
        (
            "ok".to_owned(),
            items.iter().map(|i| i.to_string()).collect(),
        )
    }

    #[test]
    fn every_players_items_are_listed_signed_in_or_not() {
        let (iface, _) = served();
        assert_eq!(stored(&iface), ok(&[EMU, OTHER, ROM]));
    }

    #[test]
    fn a_removed_games_controls_go_for_every_player() {
        let (iface, store) = served();
        assert_eq!(forget(&iface, "quake"), "invalid");
        assert_eq!(forget(&iface, ROM), "ok");
        assert_eq!(forget(&iface, EMU), "ok");
        assert_eq!(stored(&iface), ok(&[OTHER]));
        let p1 = store.read_all("p1").expect("p1");
        let names: Vec<_> = p1.profiles.iter().map(|(name, _)| name.as_str()).collect();
        assert_eq!(names, ["b.json"]);
        let gone = store.read_all("gone").expect("gone");
        assert_eq!(gone.profiles.len(), 1, "no account: not this call's");
    }

    #[test]
    fn a_directory_that_is_not_read_lists_nothing_and_the_others_are_still_forgotten() {
        let (iface, store) = served();
        store.refuse_reads_of("p2");
        assert_eq!(stored(&iface), ("failed".to_owned(), Vec::new()));
        assert_eq!(forget(&iface, ROM), "failed");
        let p1 = store.read_all("p1").expect("p1");
        assert_eq!(p1.profiles.len(), 1, "what could be read went");
        store.refuse_reads_of("");
        assert_eq!(stored(&iface), ok(&[EMU, OTHER]));
    }

    #[test]
    fn a_write_that_fails_is_told() {
        let (iface, store) = served();
        store.refuse_writes();
        assert_eq!(forget(&iface, ROM), "failed");
    }
}

#[cfg(test)]
mod button_test_tests {
    //! `TestInput` and `TestEnded` go to the test's caller alone (RUY-463), over a bus with two
    //! clients.
    use super::*;
    use crate::accounts::FixedAccounts;
    use crate::pad::{test_events, PadButton, PadInput};
    use crate::routing::{NullBackend, PadInfo, Router};
    use ruya_contract_test::bus::Bus;
    use ruya_contract_test::pair::within_a_minute;
    use zbus::connection::Builder;

    /// The members a client hears, up to the broadcast `RouteChanged` that ends the test's story.
    fn heard(messages: &mut MessageStream) -> Vec<String> {
        let mut members = Vec::new();
        within_a_minute(async {
            while let Some(Ok(message)) = messages.next().await {
                let header = message.header();
                let Some(member) = header.member() else {
                    continue;
                };
                if header.interface().map(|i| i.as_str()) != Some(BUS_NAME) {
                    continue;
                }
                members.push(member.to_string());
                if member.as_str() == "RouteChanged" {
                    break;
                }
            }
        });
        members
    }

    #[test]
    fn a_tests_stream_reaches_its_caller_and_no_other_client() {
        let bus = Bus::start();
        let address = bus.address();
        let router = Router::new(
            Box::new(NullBackend) as DynBackend,
            Box::new(FixedAccounts(vec![("p1".into(), 1001)])),
        );
        let (shared, notices) = Shared::new(router);
        let instance =
            within_a_minute(Instance::open(Builder::address(address.as_str()), BUS_NAME))
                .expect("the service's connection");
        let served = shared.clone();
        std::thread::spawn(move || {
            futures_lite::future::block_on(serve(&instance, served, notices))
        });
        let client = || {
            within_a_minute(async {
                let builder = Builder::address(address.as_str());
                builder.build().await.expect("a client")
            })
        };
        let (caller, other) = (client(), client());
        let mut to_caller = MessageStream::from(&caller);
        let mut to_other = MessageStream::from(&other);
        while bus.owner(BUS_NAME).is_none() {
            std::thread::yield_now();
        }

        let name = caller.unique_name().expect("its name").to_string();
        let now = Instant::now();
        shared.with(|r| {
            let info = PadInfo {
                id: "a".into(),
                ..PadInfo::default()
            };
            let pad = r.add_pad(info, now);
            assert_eq!(r.start_test("a", false, &name, now), Status::Ok);
            let press = PadInput::Button(PadButton::South, true);
            r.test_input(pad, &test_events(1, 304, 1, &[press]), now);
            assert_eq!(r.stop_test("a"), Status::Ok);
            r.route_app("overlay", "", "", "p1", "", &name, now);
        });

        let mine = heard(&mut to_caller);
        assert!(mine.contains(&"TestInput".to_owned()), "{mine:?}");
        assert!(mine.contains(&"TestEnded".to_owned()), "{mine:?}");
        let theirs = heard(&mut to_other);
        assert!(theirs.contains(&"DeviceAdded".to_owned()), "{theirs:?}");
        assert!(
            !theirs.iter().any(|m| m.starts_with("Test")),
            "the other client heard the test: {theirs:?}"
        );
    }
}
