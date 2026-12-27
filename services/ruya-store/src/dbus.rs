//! org.ruyaos.Store1 on D-Bus. Thin adapter: the rules live in `service.rs`. Jobs run on their own
//! thread (flatpak blocks); their events come back over a channel and become signals here.

use std::collections::BTreeMap;
use std::sync::Arc;
use std::time::{Duration, Instant};

use async_channel::{Receiver, Sender};
use zbus::message::Header;
use zbus::object_server::SignalEmitter;
use zbus::{fdo, interface, Connection};
use zbus::{Array, OwnedVariant, Signature, Variant};

use crate::app::{App, Screenshot};
use crate::flatpak::{
    Appstream, AvailableUpdate, Cancel, Flatpak, FlatpakError, InstalledApp, Operation, Progress,
    Ready, RemoteApp, RemoteInfo,
};
use crate::jobs::JobInfo;
use crate::service::{Event, SearchOptions, Store};

pub const BUS_NAME: &str = "org.ruyaos.Store1";
pub const OBJECT_PATH: &str = "/org/ruyaos/Store1";

/// Chosen at runtime: the `flatpak` command on Linux, a fake in `--session` development.
pub type DynFlatpak = Box<dyn Flatpak>;

impl Flatpak for DynFlatpak {
    fn remote_apps(&self, remote: &str) -> Result<Vec<RemoteApp>, String> {
        (**self).remote_apps(remote)
    }
    fn installed(&self) -> Result<Vec<InstalledApp>, String> {
        (**self).installed()
    }
    fn updates(&self) -> Result<Vec<AvailableUpdate>, String> {
        (**self).updates()
    }
    fn remotes(&self) -> Result<Vec<RemoteInfo>, String> {
        (**self).remotes()
    }
    fn appstream(&self, remote: &str) -> Option<Appstream> {
        (**self).appstream(remote)
    }
    fn appstream_version(&self, remote: &str) -> Option<String> {
        (**self).appstream_version(remote)
    }
    fn metadata(&self, remote: &str, id: &str) -> Option<String> {
        (**self).metadata(remote, id)
    }
    fn installed_metadata(&self, id: &str) -> Option<String> {
        (**self).installed_metadata(id)
    }
    fn run(
        &self,
        op: &Operation,
        cancel: &Cancel,
        progress: &mut dyn FnMut(Progress),
        ready: &mut Ready<'_>,
    ) -> Result<(), FlatpakError> {
        (**self).run(op, cancel, progress, ready)
    }
    fn add_remote(&self, name: &str, url: &str) -> Result<(), FlatpakError> {
        (**self).add_remote(name, url)
    }
    fn update_appstream(&self, remote: &str) -> Result<(), String> {
        (**self).update_appstream(remote)
    }
    fn version(&self) -> Option<String> {
        (**self).version()
    }
    fn show_override(&self, id: &str) -> Result<String, String> {
        (**self).show_override(id)
    }
    fn overrides(&self) -> Result<BTreeMap<String, String>, String> {
        (**self).overrides()
    }
    fn add_override(&self, id: &str, args: &[String]) -> Result<(), String> {
        (**self).add_override(id, args)
    }
    fn reset_override(&self, id: &str) -> Result<(), String> {
        (**self).reset_override(id)
    }
    fn write_override(&self, id: &str, keyfile: &str) -> Result<(), String> {
        (**self).write_override(id, keyfile)
    }
}

pub type Shared = Arc<Store<DynFlatpak>>;

/// `Store::withdraw_permission` or `Store::restore_permission`: a change of one key of one app.
type KeyChange =
    fn(&Store<DynFlatpak>, &str, &str, bool, &mut dyn FnMut(Event)) -> crate::app::Status;

/// A job starts this long after its method returned, so the reply is on the wire before the
/// job's first `JobChanged` as running (a client maps job ids to apps from the reply).
const START_DELAY: Duration = Duration::from_millis(100);

/// `Store::install` or `Store::update`.
type Ask = fn(
    &Store<DynFlatpak>,
    &str,
    Option<&[String]>,
    &mut dyn FnMut(Event),
) -> (crate::app::Status, String);

/// How long Profiles1 may take to check a PIN.
const PIN_ANSWER: Duration = Duration::from_secs(10);

/// How often the running job's rate is sampled and its record sent (`Store::tick`).
const TICK: Duration = Duration::from_secs(1);

/// Samples the running job once a second for as long as the service runs (`JobChanged` at most
/// once a second per running job, the rate's sampling, the ledger's bytes).
pub fn spawn_ticker(store: Shared, events: Sender<Event>) {
    // The tick's clock: milliseconds since the ticker started, never going back.
    let start = Instant::now();
    std::thread::spawn(move || loop {
        std::thread::sleep(TICK);
        let now_ms = u64::try_from(start.elapsed().as_millis()).unwrap_or(u64::MAX);
        store.tick(now_ms, &mut |event| {
            let _ = events.send_blocking(event);
        });
    });
}

/// Reads the remotes again, telling the clients (`Store::read_again`). On a thread of the blocking
/// pool: every step can wait for the network. Whether every remote could be read.
pub fn read_again(store: Shared, events: Sender<Event>) -> blocking::Task<bool> {
    blocking::unblock(move || {
        store.read_again(&mut |event| {
            let _ = events.send_blocking(event);
        })
    })
}

/// The start of the service, on its own thread: the installed apps' sandbox floors
/// (`Store::floors_at_start`), then `floors_done`, then the catalogue as the console knew it last
/// (`Store::start`), then `started`. Nothing in it waits for the network.
pub fn spawn_start(
    store: Shared,
    events: Sender<Event>,
    floors_done: impl FnOnce() + Send + 'static,
    started: impl FnOnce() + Send + 'static,
) {
    std::thread::spawn(move || {
        store.floors_at_start();
        floors_done();
        store.start(&mut |event| {
            let _ = events.send_blocking(event);
        });
        started();
    });
}

pub struct StoreIface {
    store: Shared,
    events: Sender<Event>,
    /// Development (`--session`): every caller is an admin, there is no Profiles1 to ask.
    everyone_admin: bool,
}

impl StoreIface {
    pub fn new(store: Shared, events: Sender<Event>, everyone_admin: bool) -> Self {
        StoreIface {
            store,
            events,
            everyone_admin,
        }
    }

    /// Runs queued jobs on a thread until none is left. A second call while one thread is working
    /// finds the queue busy and ends at once; the first thread picks the new job up.
    fn kick(&self) {
        let store = self.store.clone();
        let events = self.events.clone();
        std::thread::spawn(move || {
            std::thread::sleep(START_DELAY);
            while store.run_next(&mut |event| {
                let _ = events.send_blocking(event);
            }) {}
        });
    }

    /// Runs a Store call that reads Flatpak (`flatpak list` and friends block) on a thread of
    /// the `blocking` pool, so the zbus executor keeps answering other calls and sending
    /// signals. `emit` hands the signals the call wants sent (`InstalledChanged` for a
    /// correction) to `forward`, which sends them in order.
    async fn off_executor<T: Send + 'static>(
        &self,
        call: impl FnOnce(&Store<DynFlatpak>, &mut dyn FnMut(Event)) -> T + Send + 'static,
    ) -> T {
        let store = self.store.clone();
        let events = self.events.clone();
        blocking::unblock(move || {
            call(&store, &mut |event| {
                let _ = events.send_blocking(event);
            })
        })
        .await
    }

    /// A permission change (RUY-744): whether the caller is an admin, then the Store's call on the
    /// blocking pool (it runs `flatpak override`); the reply is its status.
    async fn change_permission(
        &self,
        header: &Header<'_>,
        connection: &Connection,
        change: impl FnOnce(&Store<DynFlatpak>, bool, &mut dyn FnMut(Event)) -> crate::app::Status
            + Send
            + 'static,
    ) -> String {
        let admin = self.caller_is_admin(header, connection).await;
        self.off_executor(move |store, emit| change(store, admin, emit))
            .await
            .as_str()
            .to_owned()
    }

    /// `change_permission` of one key of one app (WithdrawPermission, RestorePermission).
    async fn change_key(
        &self,
        header: &Header<'_>,
        connection: &Connection,
        app_id: &str,
        key: &str,
        change: KeyChange,
    ) -> String {
        let (id, key) = (app_id.to_owned(), key.to_owned());
        self.change_permission(header, connection, move |store, admin, emit| {
            change(store, &id, &key, admin, emit)
        })
        .await
    }

    /// Install and Update, `by` an admin's id and PIN when the caller is no admin (`approved`); `seen`:
    /// the permissions the client showed, which an approval is about.
    async fn queue_asked(
        &self,
        queue: Ask,
        id: &str,
        by: (&str, &str),
        seen: Vec<String>,
        header: &Header<'_>,
        connection: &Connection,
    ) -> (String, String) {
        let admin = self.caller_is_admin(header, connection).await;
        let approved = approved(admin, connection, by.0, by.1).await;
        let id = id.to_owned();
        self.queue_job(move |store, emit| {
            queue(store, &id, approved.then_some(seen.as_slice()), emit)
        })
        .await
    }

    /// Install, Update, Uninstall, Rollback: the Store's check and queueing on the blocking pool; the
    /// reply is its status and the job's name.
    async fn queue_job(
        &self,
        queue: impl FnOnce(&Store<DynFlatpak>, &mut dyn FnMut(Event)) -> (crate::app::Status, String)
            + Send
            + 'static,
    ) -> (String, String) {
        let (status, job) = self.off_executor(queue).await;
        if status == crate::app::Status::Ok {
            self.kick();
        }
        (status.as_str().to_owned(), job)
    }

    /// A job action (PauseJob, ResumeJob, CancelJob, MoveJob) on the blocking pool; its reply is
    /// the status. `kick`: the queue may have a job to run now.
    async fn job_action(
        &self,
        kick: bool,
        action: impl FnOnce(&Store<DynFlatpak>, &mut dyn FnMut(Event)) -> crate::app::Status
            + Send
            + 'static,
    ) -> String {
        let status = self.off_executor(action).await;
        if kick && status == crate::app::Status::Ok {
            self.kick();
        }
        status.as_str().to_owned()
    }

    /// root, or the shell while the active profile is an admin (spec 03 §4.2: adding a source is
    /// an admin's decision; §4.4: so is withdrawing an app's permissions).
    async fn caller_is_admin(&self, header: &Header<'_>, connection: &Connection) -> bool {
        if self.everyone_admin {
            return true;
        }
        let Some(sender) = header.sender() else {
            return false;
        };
        let Ok(bus) = fdo::DBusProxy::new(connection).await else {
            return false;
        };
        match bus.get_connection_unix_user(sender.clone().into()).await {
            Ok(0) => true,
            Ok(_) => active_profile_is_admin(connection).await,
            Err(_) => false,
        }
    }
}

/// Whether an admin approves of an install or an update: the caller is one (`caller_is_admin`), or
/// `admin_id` is an admin and `admin_pin` its PIN, which Profiles1 says (it counts the wrong ones; the
/// PIN is neither kept nor logged). Without an answer in time nobody approved.
async fn approved(admin: bool, connection: &Connection, admin_id: &str, admin_pin: &str) -> bool {
    if admin || admin_id.is_empty() {
        return admin;
    }
    let asked = ruya_bus::verify_admin(connection, admin_id, admin_pin);
    match ruya_bus::call::ask_within(PIN_ANSWER, asked).await {
        Ok((status, _, _)) => status == "ok",
        Err(err) => {
            eprintln!("ruya-store: Profiles1 VerifyAdmin: {err}");
            false
        }
    }
}

async fn active_profile_is_admin(connection: &Connection) -> bool {
    let Ok(proxy) = zbus::Proxy::new(
        connection,
        "org.ruyaos.Profiles1",
        "/org/ruyaos/Profiles1",
        "org.ruyaos.Profiles1",
    )
    .await
    else {
        return false;
    };
    let Ok(active) = proxy.get_property::<String>("ActiveProfile").await else {
        return false;
    };
    let Ok(profiles) = proxy
        .call::<_, _, Vec<(String, String, String, String, bool)>>("ListProfiles", &())
        .await
    else {
        return false;
    };
    profiles.iter().any(|p| p.0 == active && p.3 == "admin")
}

// Sorted keys: the replies (and busctl output, logs) read the same every time. Clients must not
// rely on it - a{sv} has no order.
type Dict = BTreeMap<String, OwnedVariant>;

fn dict(entries: Vec<(&str, Variant<'_>)>) -> Dict {
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedVariant::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

pub fn record(app: &App, detail: bool) -> Dict {
    let mut entries = vec![
        ("id", Variant::from(app.id.clone())),
        ("name", Variant::from(app.name.clone())),
        ("summary", Variant::from(app.summary.clone())),
        ("description", Variant::from(app.description.clone())),
        ("developer", Variant::from(app.developer.clone())),
        ("source", Variant::from(app.source.clone())),
        ("controller", Variant::from(app.controller.clone())),
        (
            "permissions",
            Variant::Array(Array::from(app.permissions.clone())),
        ),
        ("permissions_known", Variant::from(app.permissions_known)),
        (
            "new_permissions",
            Variant::Array(Array::from(app.new_permissions.clone())),
        ),
        ("installed_size", Variant::from(app.installed_size)),
        ("icon", Variant::from(app.icon.clone())),
        ("tile", Variant::from(app.tile.clone())),
        ("hero", Variant::from(app.hero.clone())),
        ("installed", Variant::from(app.installed)),
        ("update_available", Variant::from(app.update_available)),
        ("compatible", Variant::from(app.compatible)),
        ("min_api_level", Variant::from(app.min_api_level)),
        // Always present, empty for an app that plays no system (RUY-1685).
        ("systems", Variant::Array(Array::from(app.systems.clone()))),
    ];
    // An unknown rating is left out: the client keeps its own default.
    if !app.age_rating.is_empty() {
        entries.push(("age_rating", Variant::from(app.age_rating.clone())));
    }
    if app.download_size > 0 {
        entries.push(("download_size", Variant::from(app.download_size)));
    }
    if !app.version.is_empty() {
        entries.push(("version", Variant::from(app.version.clone())));
    }
    if app.release_date > 0 {
        entries.push(("release_date", Variant::from(app.release_date)));
    }
    if !app.installed_version.is_empty() {
        entries.push((
            "installed_version",
            Variant::from(app.installed_version.clone()),
        ));
    }
    if !app.license.is_empty() {
        entries.push(("license", Variant::from(app.license.clone())));
    }
    if !app.categories.is_empty() {
        entries.push((
            "categories",
            Variant::Array(Array::from(app.categories.clone())),
        ));
    }
    // Only GetApp: the lists stay small.
    if detail {
        if !app.release_notes.is_empty() {
            entries.push(("release_notes", Variant::from(app.release_notes.clone())));
        }
        if !app.screenshots.is_empty() {
            entries.push(("screenshots", screenshots(&app.screenshots)));
        }
    }
    dict(entries)
}

/// `aa{sv}` of {image, thumb, caption}.
fn screenshots(list: &[Screenshot]) -> Variant<'static> {
    let element = Signature::try_from("a{sv}").unwrap_or(Signature::Str);
    let mut out = Array::new(&element);
    for s in list {
        let mut d = zbus::Dict::new(&Signature::Str, &Signature::Variant);
        for (k, v) in [
            ("image", &s.image),
            ("thumb", &s.thumb),
            ("caption", &s.caption),
        ] {
            let _ = d.append(
                Variant::from(k),
                Variant::Variant(Box::new(Variant::from(v.clone()))),
            );
        }
        let _ = out.append(Variant::Dict(d));
    }
    Variant::Array(out)
}

/// The job record v2 (ListJobs, JobChanged): every key, always (`ruya_jobs::record`).
pub fn job_record(job: &JobInfo) -> Dict {
    job.to_record().dict()
}

/// One day of GetDownloadStats.
pub fn day_record(day: &ruya_jobs::ledger::Day) -> Dict {
    dict(vec![
        ("day", Variant::from(day.day.clone())),
        ("bytes", Variant::from(day.bytes)),
        ("jobs", Variant::from(day.jobs)),
        ("failed", Variant::from(day.failed)),
    ])
}

#[interface(name = "org.ruyaos.Store1")]
impl StoreIface {
    fn search(&self, query: &str, options: Dict) -> fdo::Result<Vec<Dict>> {
        let controller = match options.get("controller") {
            Some(v) => Some(
                <&str>::try_from(v)
                    .map_err(|_| fdo::Error::InvalidArgs("controller must be a string".into()))?,
            ),
            None => None,
        };
        let limit = match options.get("limit") {
            Some(v) => Some(
                u32::try_from(v)
                    .map_err(|_| fdo::Error::InvalidArgs("limit must be a uint32".into()))?,
            ),
            None => None,
        };
        let options = SearchOptions::parse(controller, limit)
            .ok_or_else(|| fdo::Error::InvalidArgs("controller: any or gamepad".into()))?;
        Ok(self
            .store
            .search(query, &options)
            .iter()
            .map(|a| record(a, false))
            .collect())
    }

    async fn get_app(&self, id: &str) -> (String, Dict) {
        let store = self.store.clone();
        let id = id.to_owned();
        // The first call for an app reads its permissions with flatpak: not on the executor.
        let (status, app) = blocking::unblock(move || store.get_app(&id)).await;
        let app = if status == crate::app::Status::Ok {
            record(&app, true)
        } else {
            Dict::new()
        };
        (status.as_str().to_owned(), app)
    }

    async fn list_installed(&self) -> Vec<Dict> {
        // `flatpak list` runs here, and a correction it finds is announced.
        let apps = self
            .off_executor(|store, emit| store.list_installed(emit))
            .await;
        apps.iter().map(|a| record(a, false)).collect()
    }

    async fn list_jobs(&self) -> Vec<Dict> {
        let store = self.store.clone();
        // The first call after a restart settles the jobs of the last run with `flatpak list`.
        let jobs = blocking::unblock(move || store.list_jobs()).await;
        jobs.iter().map(job_record).collect()
    }

    async fn install(
        &self,
        id: &str,
        admin_id: &str,
        admin_pin: &str,
        seen: Vec<String>,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> (String, String) {
        let by = (admin_id, admin_pin);
        self.queue_asked(Store::install, id, by, seen, &header, connection)
            .await
    }

    async fn uninstall(&self, id: &str, delete_data: bool) -> (String, String) {
        let id = id.to_owned();
        self.queue_job(move |store, emit| store.uninstall(&id, delete_data, emit))
            .await
    }

    async fn update(
        &self,
        id: &str,
        admin_id: &str,
        admin_pin: &str,
        seen: Vec<String>,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> (String, String) {
        let by = (admin_id, admin_pin);
        self.queue_asked(Store::update, id, by, seen, &header, connection)
            .await
    }

    async fn rollback(
        &self,
        id: &str,
        commit: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> (String, String) {
        let admin = self.caller_is_admin(&header, connection).await;
        let (id, commit) = (id.to_owned(), commit.to_owned());
        self.queue_job(move |store, emit| store.rollback(&id, &commit, admin, emit))
            .await
    }

    async fn pause_job(&self, job: &str) -> String {
        let job = job.to_owned();
        // A paused job gives the queue back: the next one may start.
        self.job_action(true, move |store, emit| store.pause_job(&job, emit))
            .await
    }

    async fn resume_job(&self, job: &str) -> String {
        let job = job.to_owned();
        self.job_action(true, move |store, emit| store.resume_job(&job, emit))
            .await
    }

    async fn cancel_job(&self, job: &str) -> String {
        let job = job.to_owned();
        self.job_action(false, move |store, emit| store.cancel_job(&job, emit))
            .await
    }

    async fn move_job(&self, job: &str, position: u32) -> String {
        let job = job.to_owned();
        self.job_action(false, move |store, emit| {
            store.move_job(&job, position, emit)
        })
        .await
    }

    async fn get_download_stats(&self, days: u32) -> (String, Vec<Dict>) {
        // The store's lock can be held by a writer that syncs a file: wait for it off the executor.
        let (status, list) = self
            .off_executor(move |store, _| store.download_stats(days))
            .await;
        (
            status.as_str().to_owned(),
            list.iter().map(day_record).collect(),
        )
    }

    async fn list_remotes(&self) -> Vec<Dict> {
        let remotes = self.off_executor(|store, _| store.list_remotes()).await;
        remotes
            .into_iter()
            .map(|(remote, trust)| {
                dict(vec![
                    ("name", Variant::from(remote.name)),
                    ("title", Variant::from(remote.title)),
                    ("trust", Variant::from(trust)),
                    ("enabled", Variant::from(remote.enabled)),
                ])
            })
            .collect()
    }

    async fn add_remote(
        &self,
        name: &str,
        url: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> String {
        let admin = self.caller_is_admin(&header, connection).await;
        let store = self.store.clone();
        let (name, url) = (name.to_owned(), url.to_owned());
        // flatpak fetches the remote's description: not on the executor.
        let status = blocking::unblock(move || store.add_remote(&name, &url, admin)).await;
        if status == crate::app::Status::Ok {
            // The catalogue gets the new source's apps: read again (remotes can be slow, the
            // reply does not wait) and tell the clients.
            read_again(self.store.clone(), self.events.clone()).detach();
        }
        status.as_str().to_owned()
    }

    async fn get_permissions(
        &self,
        app_id: &str,
    ) -> (String, Vec<String>, Vec<String>, Vec<String>, Vec<String>) {
        let id = app_id.to_owned();
        let (status, p) = self
            .off_executor(move |store, emit| store.get_permissions(&id, emit))
            .await;
        (
            status.as_str().to_owned(),
            p.effective,
            p.withdrawn,
            p.withdrawable,
            p.console,
        )
    }

    async fn get_withdrawn_counts(&self) -> (String, BTreeMap<String, u32>) {
        let (status, counts) = self
            .off_executor(|store, emit| store.withdrawn_counts(emit))
            .await;
        (status.as_str().to_owned(), counts)
    }

    async fn withdraw_permission(
        &self,
        app_id: &str,
        key: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> String {
        let change: KeyChange = Store::withdraw_permission;
        self.change_key(&header, connection, app_id, key, change)
            .await
    }

    async fn restore_permission(
        &self,
        app_id: &str,
        key: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> String {
        let change: KeyChange = Store::restore_permission;
        self.change_key(&header, connection, app_id, key, change)
            .await
    }

    async fn reset_permissions(
        &self,
        app_id: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
    ) -> String {
        let id = app_id.to_owned();
        self.change_permission(&header, connection, move |store, admin, emit| {
            store.reset_permissions(&id, admin, emit)
        })
        .await
    }

    #[zbus(signal)]
    async fn job_changed(emitter: &SignalEmitter<'_>, job: Dict) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn job_finished(
        emitter: &SignalEmitter<'_>,
        job: String,
        status: String,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn installed_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn catalog_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}

/// Turns the events of the job thread into signals, in the order they happened. Runs forever.
pub async fn forward(connection: Connection, events: Receiver<Event>) {
    while let Ok(event) = events.recv().await {
        let sent = async {
            let iface = connection
                .object_server()
                .interface::<_, StoreIface>(OBJECT_PATH)
                .await?;
            let emitter = iface.signal_emitter();
            match event {
                Event::JobChanged(job) => StoreIface::job_changed(emitter, job_record(&job)).await,
                Event::InstalledChanged => StoreIface::installed_changed(emitter).await,
                Event::CatalogChanged => StoreIface::catalog_changed(emitter).await,
                Event::Finished { job, status } => {
                    StoreIface::job_finished(emitter, job, status.as_str().to_owned()).await
                }
            }
        }
        .await;
        if let Err(err) = sent {
            eprintln!("ruya-store: emitting a signal failed: {err}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flatpak::FakeFlatpak;
    use futures_lite::future::{block_on, poll_once};
    use std::sync::mpsc;

    /// The test keeps a handle on the fake (to block it, to change what it lists) while the
    /// Store owns a boxed one.
    struct Handle(Arc<FakeFlatpak>);

    impl Flatpak for Handle {
        fn remote_apps(&self, remote: &str) -> Result<Vec<RemoteApp>, String> {
            self.0.remote_apps(remote)
        }
        fn installed(&self) -> Result<Vec<InstalledApp>, String> {
            self.0.installed()
        }
        fn updates(&self) -> Result<Vec<AvailableUpdate>, String> {
            self.0.updates()
        }
        fn remotes(&self) -> Result<Vec<RemoteInfo>, String> {
            self.0.remotes()
        }
        fn appstream(&self, remote: &str) -> Option<Appstream> {
            self.0.appstream(remote)
        }
        fn appstream_version(&self, remote: &str) -> Option<String> {
            self.0.appstream_version(remote)
        }
        fn metadata(&self, remote: &str, id: &str) -> Option<String> {
            self.0.metadata(remote, id)
        }
        fn installed_metadata(&self, id: &str) -> Option<String> {
            self.0.installed_metadata(id)
        }
        fn run(
            &self,
            op: &Operation,
            cancel: &Cancel,
            progress: &mut dyn FnMut(Progress),
            ready: &mut Ready<'_>,
        ) -> Result<(), FlatpakError> {
            self.0.run(op, cancel, progress, ready)
        }
        fn add_remote(&self, name: &str, url: &str) -> Result<(), FlatpakError> {
            self.0.add_remote(name, url)
        }
        fn update_appstream(&self, remote: &str) -> Result<(), String> {
            self.0.update_appstream(remote)
        }
        fn version(&self) -> Option<String> {
            self.0.version()
        }
        fn show_override(&self, id: &str) -> Result<String, String> {
            self.0.show_override(id)
        }
        fn overrides(&self) -> Result<BTreeMap<String, String>, String> {
            self.0.overrides()
        }
        fn add_override(&self, id: &str, args: &[String]) -> Result<(), String> {
            self.0.add_override(id, args)
        }
        fn reset_override(&self, id: &str) -> Result<(), String> {
            self.0.reset_override(id)
        }
        fn write_override(&self, id: &str, keyfile: &str) -> Result<(), String> {
            self.0.write_override(id, keyfile)
        }
    }

    const RACER: &str = "org.ruya.Racer";

    fn setup() -> (Arc<FakeFlatpak>, StoreIface, Receiver<Event>) {
        let fake = Arc::new(
            FakeFlatpak::default()
                .with_remote("ruyaos", "RuyaOS", true)
                .with_app("ruyaos", RACER, 5_000_000)
                .with_installed("ruyaos", RACER, 5_000_000),
        );
        let boxed: DynFlatpak = Box::new(Handle(fake.clone()));
        let store: Shared = Arc::new(Store::new(boxed));
        store.refresh().unwrap();
        let (events, receiver) = async_channel::unbounded();
        (fake.clone(), StoreIface::new(store, events, true), receiver)
    }

    /// The handler path of the blocking calls: a `flatpak list` that does not return must leave
    /// the executor free for other calls (it is what every client and every signal waits on).
    #[test]
    fn a_flatpak_call_that_blocks_does_not_stop_another_call_from_being_answered() {
        let (fake, iface, events) = setup();
        let (reached_tx, reached_rx) = mpsc::channel::<()>();
        let (release_tx, release_rx) = mpsc::channel::<()>();
        // `flatpak list` hangs until the test lets it go (a safety timeout ends a broken run).
        fake.remove_installed(RACER);
        fake.after_next_installed(move || {
            let _ = reached_tx.send(());
            let _ = release_rx.recv_timeout(Duration::from_secs(3));
        });

        // One thread plays the executor. The slow call must give it back at its first poll.
        let mut slow = Box::pin(iface.list_installed());
        assert!(
            block_on(poll_once(&mut slow)).is_none(),
            "the call is still waiting for flatpak, the executor is free"
        );
        reached_rx
            .recv_timeout(Duration::from_secs(3))
            .expect("flatpak is being read now");

        // Other calls are answered while it hangs.
        let (status, app) = block_on(iface.get_app(RACER));
        assert_eq!(status, "ok");
        assert!(app.contains_key("name"));
        assert_eq!(block_on(iface.list_remotes()).len(), 1);
        assert!(events.try_recv().is_err(), "nothing was announced yet");

        // Released, the slow call ends with its answer, and the correction it found is announced.
        release_tx.send(()).unwrap();
        assert!(block_on(slow).is_empty());
        assert_eq!(events.try_recv(), Ok(Event::InstalledChanged));
        assert!(events.try_recv().is_err(), "once");
    }

    #[test]
    fn install_does_not_hold_the_executor_and_a_correction_reaches_the_signals() {
        let (fake, iface, events) = setup();
        let (reached_tx, reached_rx) = mpsc::channel::<()>();
        let (release_tx, release_rx) = mpsc::channel::<()>();
        fake.remove_installed(RACER);
        fake.after_next_installed(move || {
            let _ = reached_tx.send(());
            let _ = release_rx.recv_timeout(Duration::from_secs(3));
        });
        let mut slow =
            Box::pin(iface.queue_job(|store, emit| store.install(RACER, Some(&[]), emit)));
        assert!(block_on(poll_once(&mut slow)).is_none());
        reached_rx.recv_timeout(Duration::from_secs(3)).unwrap();
        assert_eq!(block_on(iface.list_remotes()).len(), 1);
        release_tx.send(()).unwrap();
        let (status, job) = block_on(slow);
        assert_eq!((status.as_str(), job.is_empty()), ("ok", false));
        // The removal was corrected before the request was checked: announced, once.
        // (The job thread starts 100 ms later; its progress events follow, so only the first
        // event is looked at.)
        assert_eq!(events.try_recv(), Ok(Event::InstalledChanged));
    }

    /// The PIN of an admin approves, as Profiles1 says; nobody's word for it does, nor silence.
    #[test]
    fn an_admin_or_an_admins_pin_approves() {
        let (profiles1, bus) = ruya_contract_test::profiles1::Profiles1::new(&["p1", "p2"], &[]);
        profiles1.admin("p1", "1234");
        let ask = |admin, id, pin| block_on(approved(admin, &bus, id, pin));
        assert!(ask(true, "", ""));
        assert!(ask(false, "p1", "1234"));
        assert!(!ask(false, "", ""));
        assert!(!ask(false, "", "1234"));
        assert!(!ask(false, "p1", "0000"));
        assert!(!ask(false, "p1", ""));
        assert!(!ask(false, "p2", "1234"), "a Standard profile");
        let (_absent, bus) = ruya_contract_test::profiles1::Profiles1::absent();
        assert!(!block_on(approved(false, &bus, "p1", "1234")));
    }

    /// The Store as the shell calls it, with nobody but an admin (`p1`, 1234) who may approve; RACER is
    /// installed and harmless, and each app's remote brings a version that asks for all devices.
    struct Gate {
        profiles1: ruya_contract_test::profiles1::Profiles1,
        events: Receiver<Event>,
        _service: Connection,
    }

    impl Gate {
        const PUZZLE: &'static str = "org.ruya.Puzzle";

        /// `active` is the active profile: `p1`, or `p2`, a Standard one.
        fn new(active: &str) -> Gate {
            const DEVICES: &str = "[Context]\ndevices=all;\n";
            let fake = FakeFlatpak::default()
                .with_remote("ruyaos", "RuyaOS", true)
                .with_app("ruyaos", Self::PUZZLE, 1)
                .with_metadata(Self::PUZZLE, DEVICES)
                .with_app("ruyaos", RACER, 1)
                .with_metadata(RACER, DEVICES)
                .with_installed("ruyaos", RACER, 1)
                .with_installed_metadata(RACER, "[Context]\n")
                .with_update(RACER);
            let store: Shared = Arc::new(Store::new(Box::new(fake) as DynFlatpak));
            store.refresh().unwrap();
            let (sender, events) = async_channel::unbounded();
            let (profiles1, service) =
                ruya_contract_test::profiles1::Profiles1::new(&["p1", "p2"], &[]);
            profiles1.admin("p1", "1234");
            profiles1.activate(active);
            let iface = StoreIface::new(store, sender, false);
            let added = block_on(service.object_server().at(OBJECT_PATH, iface)).unwrap();
            assert!(added.is_none());
            Gate {
                profiles1,
                events,
                _service: service,
            }
        }

        /// The status of the method's reply; of a job it queued, the one the job ended with.
        fn ends<B>(&mut self, method: &str, body: &B) -> String
        where
            B: zbus::export::serde::Serialize + zbus::DynamicType,
        {
            let reply = self
                .profiles1
                .shell_calls(OBJECT_PATH, BUS_NAME, method, body);
            let (status, job): (String, String) = reply.body().deserialize().unwrap();
            if status != "ok" {
                assert_eq!(job, "");
                return status;
            }
            let ended = async {
                loop {
                    match self.events.recv().await.unwrap() {
                        Event::Finished { job: id, status } if id == job => {
                            return format!("job {}", status.as_str());
                        }
                        _ => {}
                    }
                }
            };
            let late = async {
                async_io::Timer::after(Duration::from_secs(20)).await;
                panic!("{method}: the job never ended")
            };
            block_on(futures_lite::future::or(ended, late))
        }
    }

    /// The whole way of a call: who the caller is, whose PIN came along, what the admin was shown.
    #[test]
    fn a_standard_profile_gets_a_high_risk_version_with_an_admins_pin_only() {
        let mut gate = Gate::new("p2");
        let commit = "abcdef123456";
        let devices = ["all-devices"];
        assert_eq!(gate.ends("Rollback", &(RACER, commit)), "job forbidden");
        for (method, id) in [("Install", Gate::PUZZLE), ("Update", RACER)] {
            for (admin, pin) in [("", ""), ("p1", ""), ("p1", "0000"), ("p2", "1234")] {
                let said = gate.ends(method, &(id, admin, pin, &devices[..]));
                assert_eq!(said, "forbidden", "{method} by {admin:?} with {pin:?}");
            }
            // The right PIN, for a page that did not show what the app asks for, then for one that did.
            let unseen = gate.ends(method, &(id, "p1", "1234", &["network"][..]));
            assert_eq!(unseen, "job forbidden", "{method}");
            let seen = gate.ends(method, &(id, "p1", "1234", &devices[..]));
            assert_eq!(seen, "job ok", "{method}");
        }
    }

    #[test]
    fn an_active_admin_needs_no_pin() {
        let mut gate = Gate::new("p1");
        let seen = &["all-devices"][..];
        assert_eq!(gate.ends("Rollback", &(RACER, "abcdef123456")), "job ok");
        assert_eq!(
            gate.ends("Install", &(Gate::PUZZLE, "", "", seen)),
            "job ok"
        );
        let mut gate = Gate::new("p1");
        assert_eq!(gate.ends("Update", &(RACER, "", "", seen)), "job ok");
    }

    #[test]
    fn lists_carry_no_screenshots_or_notes_but_get_app_does() {
        let app = App {
            id: "org.a.B".into(),
            version: "1.5.0".into(),
            release_date: 1_709_251_200,
            release_notes: "New.".into(),
            license: "MIT".into(),
            categories: vec!["Game".into()],
            download_size: 7,
            installed_version: "1.4.2".into(),
            screenshots: vec![Screenshot {
                image: "https://x/i.png".into(),
                thumb: "https://x/t.png".into(),
                caption: "Cap".into(),
            }],
            ..App::default()
        };
        let list = record(&app, false);
        assert!(!list.contains_key("screenshots"));
        assert!(!list.contains_key("release_notes"));
        assert_eq!(<&str>::try_from(&list["version"]).unwrap(), "1.5.0");
        assert_eq!(
            <i64>::try_from(&list["release_date"]).unwrap(),
            1_709_251_200
        );
        assert_eq!(<u64>::try_from(&list["download_size"]).unwrap(), 7);
        assert_eq!(
            <&str>::try_from(&list["installed_version"]).unwrap(),
            "1.4.2"
        );
        assert_eq!(<&str>::try_from(&list["license"]).unwrap(), "MIT");
        assert!(list.contains_key("categories"));

        let full = record(&app, true);
        assert_eq!(<&str>::try_from(&full["release_notes"]).unwrap(), "New.");
        let shots = &full["screenshots"];
        assert_eq!(shots.value_signature().to_string(), "aa{sv}");
        let Variant::Array(arr) = &**shots else {
            panic!("not an array")
        };
        assert_eq!(arr.len(), 1);
        let Variant::Dict(d) = &arr[0] else {
            panic!("not a dict")
        };
        assert_eq!(d.iter().count(), 3, "image, thumb and caption all landed");
    }

    #[test]
    fn unknown_keys_are_left_out() {
        let r = record(&App::default(), true);
        for key in [
            "version",
            "release_date",
            "release_notes",
            "installed_version",
            "download_size",
            "license",
            "categories",
            "screenshots",
        ] {
            assert!(!r.contains_key(key), "{key}");
        }
    }
}
