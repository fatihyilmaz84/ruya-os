//! The store's rules: the catalogue (remotes' app lists + AppStream + installed + updates), the
//! checks in front of every job, and the running of one job with its progress and result. All
//! side effects go through the `Flatpak` trait; the D-Bus adapter only converts and emits.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, RwLock, RwLockReadGuard, RwLockWriteGuard};

use crate::app::{valid_commit, valid_remote_name, App, JobStatus, Status};
use crate::appstream::{self, Component};
use crate::flatpak::{
    no_appstream_offered, Cancel, Deploy, Flatpak, FlatpakError, InstalledApp, Operation, Progress,
    RemoteInfo,
};
use crate::jobs::{self, JobInfo, JobKind, JobState, Reason};
use crate::last_read::{LastRead, Listed};
use crate::overrides::{self, Context, DeployError, Permissions, Refusal, HIGH_RISK};
use crate::queue::{self as jobqueue, Monotone, MoveRefused, Queue};
use crate::refused::{RefusedFor, RefusedUpdates};
use ruya_flatpak::valid_app_id;
use ruya_jobs::ledger::{self, local_day, oldest_kept, Day, Ledger, KEEP_DAYS};
use ruya_jobs::rate::{eta_s, Rate};
use ruya_jobs::table::{StateFile, TableFile};
use ruya_systems::Systems;

/// The download stats are written at most this often while bytes come in (and at every job
/// that ends or pauses), in milliseconds of the ticker's monotonic clock.
const LEDGER_WRITE_MS: u64 = 60_000;
/// The download stats' file, beside the job table (the format is `ruya_jobs::ledger`'s).
const LEDGER_FILE: &str = "downloads.json";

/// What a running job tells the outside world, in the order it must be sent.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Event {
    /// A job's whole record: on every state change, and at most once a second while it runs
    /// (`Store::tick`).
    JobChanged(Box<JobInfo>),
    /// The installed set or an update flag changed.
    InstalledChanged,
    /// The catalogue was (re)read: clients search again.
    CatalogChanged,
    Finished {
        job: String,
        status: JobStatus,
    },
}

/// Filters of `Search` (`options` of the contract).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct SearchOptions {
    /// Only apps with controller support, `full` or `partial` (unknown counts as none).
    pub gamepad_only: bool,
    /// 0 = no limit.
    pub limit: usize,
}

impl SearchOptions {
    /// From the values of the `controller` and `limit` keys; `None` if `controller` is neither
    /// "any" nor "gamepad".
    pub fn parse(controller: Option<&str>, limit: Option<u32>) -> Option<Self> {
        let gamepad_only = match controller {
            None | Some("any") => false,
            Some("gamepad") => true,
            Some(_) => return None,
        };
        Some(SearchOptions {
            gamepad_only,
            limit: limit.map_or(0, |l| l as usize),
        })
    }
}

/// The trust level shown on an app's page, from the remote it comes from (spec 03 §4.2).
pub fn trust_of(remote: &str) -> &'static str {
    match remote {
        "ruyaos" => "official",
        "flathub" => "community",
        _ => "developer",
    }
}

#[derive(Default)]
struct State {
    catalogue: Vec<App>,
    queue: Queue,
    /// Permissions by (app id, remote): metadata is read once per app, not on every refresh.
    permissions: HashMap<(String, String), Vec<String>>,
    /// The same keys, of the apps whose permissions could not be read when they were asked for: read
    /// as soon as their remote is (`read_unread`).
    unread: BTreeSet<(String, String)>,
    /// The installed set and update flags the clients were last told about (or read first).
    /// `refresh` and `sync_installed` compare against this and set it, so a change is announced
    /// once, by whichever of them sees it first.
    announced: Vec<(String, bool)>,
    /// Bumped by every `rebuild`; `sync_installed` drops a read that one overtook.
    generation: u64,
    /// Tickets for `sync_installed`: `last_ticket` is the last one handed out (taken before the
    /// read), `applied_ticket` the newest one whose read has been applied.
    last_ticket: u64,
    applied_ticket: u64,
    /// The job table (`ListJobs`): active jobs and the last finished ones, oldest first.
    jobs: Vec<JobInfo>,
    /// Jobs a previous run of the service left queued or running; `recover` settles them.
    stale: Vec<String>,
    /// The running job's controls (`run_next`).
    run: Option<RunCtl>,
    /// The app the running job is about to deploy, and the metadata of that version: from the
    /// ready hook's write to the end of the job. Changed only under the override lock.
    next: Option<(String, String)>,
    /// The updates this console refused: not offered (`rebuild`).
    refused: RefusedUpdates,
    /// Bytes and finished jobs per day (`GetDownloadStats`).
    ledger: Ledger,
    /// Why the kept ledger could not be read ("" when it could): it is then neither counted into
    /// nor written over, and `GetDownloadStats` answers `failed`.
    ledger_problem: String,
    /// The ledger has changes not written yet, and when `tick` wrote it last (monotonic ms).
    ledger_dirty: bool,
    ledger_written: Option<u64>,
}

/// What the catalogue is built from, besides the disk.
#[derive(Default)]
struct Sources {
    last: LastRead,
    /// Where `last` is kept (beside the job table); `None` keeps it in memory only.
    file: Option<StateFile>,
    /// The enabled remotes (name, address) and the version of each one's AppStream data that the
    /// catalogue in `State` was built from; `None`: `last` has news since.
    built: Option<Vec<(String, String, Option<String>)>>,
    /// Why the last read was not a good one, as the journal says it; "" after a good one.
    trouble: String,
    /// Tickets for `read_remotes`: `last_ticket` is the last one handed out (taken before a remote is
    /// asked), `applied_ticket` the newest one whose read has been applied.
    last_ticket: u64,
    applied_ticket: u64,
}

/// What came of asking the remotes (`Store::read_remotes`).
struct Read {
    /// Every remote could be read.
    good: bool,
    /// The remotes that listed their apps.
    answered: Vec<String>,
}

impl Sources {
    /// Whether the read with `ticket` counts: not when one that began later has been applied. It asked
    /// before that one did, so what it holds is older (a source added meanwhile is not in it).
    fn accept(&mut self, ticket: u64) -> bool {
        let newest = ticket > self.applied_ticket;
        self.applied_ticket = self.applied_ticket.max(ticket);
        newest
    }

    /// Notes why the read that ended was not a good one ("": it was), and the line the journal gets:
    /// one when the remotes can no longer be read and one when they can again, however often they are
    /// tried between.
    fn note_trouble(&mut self, trouble: String) -> Option<String> {
        let before = std::mem::replace(&mut self.trouble, trouble);
        match (before.is_empty(), self.trouble.is_empty()) {
            (true, false) => Some(format!(
                "not every remote can be read, their last known apps stay ({})",
                self.trouble
            )),
            (false, true) => Some("the remotes are read again".to_owned()),
            _ => None,
        }
    }
}

/// `Sources::note_trouble` into the journal. Whether there is no trouble.
fn say_trouble(sources: &mut Sources, trouble: String) -> bool {
    if let Some(line) = sources.note_trouble(trouble) {
        eprintln!("ruya-store: {line}");
    }
    sources.trouble.is_empty()
}

/// What a rebuild changed for the clients.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
struct Rebuilt {
    catalogue: bool,
    installed: bool,
}

/// What a pause or a cancel asked of the running transaction.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Stop {
    Pause,
    Cancel,
}

/// The running job, besides its record: how to stop it and how its numbers are kept.
struct RunCtl {
    id: String,
    cancel: Arc<Cancel>,
    stop: Option<Stop>,
    rate: Rate,
    /// `bytes_done` when this run started: the run's own bytes are counted from it.
    bytes_before: u64,
    /// `bytes_done` already added to the ledger.
    counted: u64,
    monotone: Monotone,
    /// The record last sent by `tick`, so an unchanged one is not sent again.
    last_sent: Option<JobInfo>,
}

/// How a run of a job ended.
enum Ending {
    Finished(JobStatus),
    Paused,
}

/// The wall clock of the job records and the ledger's local day. Injected so the tests can set it.
pub trait Clock: Send + Sync {
    /// Unix seconds now.
    fn unix(&self) -> i64;
    /// The local zone's offset east of UTC now, in seconds (the ledger's days).
    fn utc_offset_secs(&self) -> i64;
}

/// The system's clock and time zone.
pub struct SystemClock;

impl Clock for SystemClock {
    fn unix(&self) -> i64 {
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
    }

    fn utc_offset_secs(&self) -> i64 {
        ruya_calendar::system_utc_offset_secs(self.unix())
    }
}

pub struct Store<F: Flatpak> {
    flatpak: F,
    /// Held while the catalogue is rebuilt (`rebuild`), never while a remote is asked. Taken before
    /// `state`, never while holding it.
    sources: Mutex<Sources>,
    state: Mutex<State>,
    /// Where the job table is kept across restarts (`ruya_jobs::table`); `None` keeps it in
    /// memory only. Saved under the `state` lock (the table's writes are serialised).
    jobs_file: Option<TableFile>,
    /// This console's API level (`RUYA_API_LEVEL`); an app asking for more is not `compatible`.
    api_level: u32,
    /// The systems file (read once at start, `with_systems`): what an app's `x-ruya-systems` is
    /// validated against. `None` (no file, or not read): every app's `systems` is empty.
    systems: Option<Systems>,
    /// Whether this console's Flatpak has `--device=input` (read once, `flatpak --version`).
    device_input: OnceLock<bool>,
    /// Where the download stats are kept (beside the job table); `None` keeps them in memory.
    stats_file: Option<PathBuf>,
    /// Where the refused updates are kept (beside the job table); `None` keeps them in memory.
    refused_file: Option<StateFile>,
    clock: Box<dyn Clock>,
    /// Whether the system is going down (`shutdown::going_down`), asked when Flatpak failed a job.
    going_down: Box<dyn Fn() -> bool + Send + Sync>,
    /// Told when the permissions of one more app could not be read (`with_on_unread`).
    on_unread: Box<dyn Fn() + Send + Sync>,
    /// This boot's id: a job paused in another boot has lost what it fetched (`restarted`).
    boot: String,
    /// Written (held exclusively) across every read-modify-write of an override (withdraw,
    /// restore, reset, the floor before a deploy, the drop after an uninstall), from the installed
    /// check to the write: the calls run on separate threads. Read (shared) by the calls that only
    /// read overrides, so they never wait for each other and see an override before a change or
    /// after it.
    overrides_lock: RwLock<()>,
}

/// An installed app's permissions as the permission calls read them: its metadata, the same under
/// its sandbox floor, that with the override on top, and what that makes of the contract's keys.
struct Sandbox {
    app: Context,
    /// The metadata with the floor on top (`overrides::floor`): what the app keeps at most.
    base: Context,
    /// `base` with the override on top: what the app gets now.
    now: Context,
    permissions: Permissions,
    /// The installed metadata as Flatpak printed it (what the sandbox floor is computed from).
    metadata: String,
    /// The override as its file holds it ("" without one).
    over_text: String,
}

fn refused(refusal: Refusal) -> Status {
    match refusal {
        Refusal::Invalid => Status::Invalid,
        Refusal::NotWithdrawable => Status::NotWithdrawable,
    }
}

/// Why an app whose metadata reads as `metadata` is not deployed (ADR-048 A15 amendment (o) point
/// 6), both entries named; `None` when it asks for no folder together with one below it.
fn nested_refusal(id: &str, metadata: &str) -> Result<Option<String>, String> {
    let nested = ruya_flatpak::escape::nested_grants(metadata)
        .map_err(|e| format!("the metadata of {id} cannot be read: {e}"))?;
    Ok(nested.map(|(outer, inner)| {
        format!(
            "{id} asks for {outer} and for {inner} below it: the console gives an app a whole \
             folder or a private one, not both"
        )
    }))
}

impl<F: Flatpak> Store<F> {
    pub fn new(flatpak: F) -> Self {
        Store {
            flatpak,
            sources: Mutex::new(Sources::default()),
            state: Mutex::new(State::default()),
            jobs_file: None,
            api_level: crate::level::api_level(),
            systems: None,
            device_input: OnceLock::new(),
            overrides_lock: RwLock::new(()),
            stats_file: None,
            refused_file: None,
            clock: Box::new(SystemClock),
            going_down: Box::new(|| false),
            on_unread: Box::new(|| {}),
            boot: String::new(),
        }
    }

    /// Sets the clock (tests; the service uses the system's).
    pub fn with_clock(mut self, clock: Box<dyn Clock>) -> Self {
        self.clock = clock;
        self
    }

    /// Sets how the store learns that the system is going down (the service asks the service manager).
    pub fn with_going_down(mut self, going_down: Box<dyn Fn() -> bool + Send + Sync>) -> Self {
        self.going_down = going_down;
        self
    }

    /// Sets who hears that an app's permissions could not be read, once per app until they can be: the
    /// service then reads the remotes again before the day is over (`Rereads::unread`).
    pub fn with_on_unread(mut self, on_unread: Box<dyn Fn() + Send + Sync>) -> Self {
        self.on_unread = on_unread;
        self
    }

    /// Sets this boot's id (`/proc/sys/kernel/random/boot_id`). A job a previous run left paused
    /// in another boot reports `restarted` from now on: OSTree's staging directory, which held the
    /// objects it fetched, is named by the boot id.
    pub fn with_boot(mut self, boot: &str) -> Self {
        self.boot = boot.to_owned();
        let mut state = self.state();
        let mut changed = false;
        for job in state.jobs.iter_mut() {
            if job.state == JobState::Paused && job.boot != boot && job.reason != Reason::Restarted
            {
                job.reason = Reason::Restarted;
                changed = true;
            }
        }
        if changed {
            self.changed_jobs(&mut state);
        }
        drop(state);
        self
    }

    /// Sets the systems an app's `x-ruya-systems` is validated against (the service reads the
    /// systems file once at start; `None` keeps every app's `systems` empty). Before the first
    /// `refresh`: the catalogue is built with it.
    pub fn with_systems(mut self, systems: Option<Systems>) -> Self {
        self.systems = systems;
        self
    }

    /// Sets the console's version: the updates another version refused are offered again (its rules
    /// may have been others).
    pub fn with_console(self, version: &str) -> Self {
        self.state().refused.on_console(version);
        self
    }

    /// Sets the console's API level (tests; the service reads os-release).
    pub fn with_api_level(mut self, level: u32) -> Self {
        self.api_level = level;
        self
    }

    /// Like `new`, with the job table kept in `path`: what a previous run wrote is loaded (its
    /// unfinished jobs are settled by `recover`) and job names continue after its last one.
    /// A table that cannot be read as a whole is moved to `jobs.corrupt` and the service starts
    /// empty (`ruya_jobs::table`). The download stats are kept beside it (`downloads.json`,
    /// `ruya_jobs::ledger`). A job left paused waits for its ResumeJob, as before the restart
    /// (`with_boot` says whether its objects survived). The folder is made when missing (the
    /// atomic writes do not make it).
    pub fn with_jobs_file(flatpak: F, path: PathBuf) -> Self {
        if let Some(folder) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
            if let Err(err) = std::fs::create_dir_all(folder) {
                eprintln!("ruya-store: cannot make {}: {err}", folder.display());
            }
        }
        let mut table = jobs::table_file(&path);
        let loaded = table.load::<JobInfo>();
        let (counter, jobs) = (loaded.counter, loaded.jobs);
        let stale = jobs
            .iter()
            .filter(|j| matches!(j.state, JobState::Queued | JobState::Running))
            .map(|j| j.id.clone())
            .collect();
        let mut queue = Queue::starting_at(counter);
        for job in jobs.iter().filter(|j| j.state == JobState::Paused) {
            if let Some(op) = job.operation() {
                queue.restore_paused(jobqueue::Job {
                    id: job.id.clone(),
                    op,
                });
            }
        }
        let stats_file = path.with_file_name(LEDGER_FILE);
        let (ledger, ledger_problem) = match ledger::load(&stats_file) {
            Ok(ledger) => (ledger, String::new()),
            Err(problem) => {
                eprintln!("ruya-store: the download stats are left as they are: {problem}");
                (Ledger::default(), problem)
            }
        };
        let (refused_file, refused) = RefusedUpdates::beside(&path);
        let (last_file, last) = LastRead::beside(&path);
        Store {
            flatpak,
            sources: Mutex::new(Sources {
                last,
                file: Some(last_file),
                ..Sources::default()
            }),
            state: Mutex::new(State {
                refused,
                queue,
                jobs,
                stale,
                ledger,
                ledger_problem,
                ..State::default()
            }),
            jobs_file: Some(table),
            api_level: crate::level::api_level(),
            systems: None,
            device_input: OnceLock::new(),
            overrides_lock: RwLock::new(()),
            stats_file: Some(stats_file),
            refused_file: Some(refused_file),
            clock: Box::new(SystemClock),
            going_down: Box::new(|| false),
            on_unread: Box::new(|| {}),
            boot: String::new(),
        }
    }

    fn state(&self) -> MutexGuard<'_, State> {
        // A poisoned lock only means another call panicked; the state is plain data.
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// The override lock (`overrides_lock`) for a change. Taken before `state`, never while
    /// holding it.
    fn overrides_held(&self) -> RwLockWriteGuard<'_, ()> {
        self.overrides_lock
            .write()
            .unwrap_or_else(|e| e.into_inner())
    }

    /// The override lock (`overrides_lock`) for a read: shared with every other read, waiting only
    /// for a change under way. Taken before `state`, never while holding it.
    fn overrides_read(&self) -> RwLockReadGuard<'_, ()> {
        self.overrides_lock
            .read()
            .unwrap_or_else(|e| e.into_inner())
    }

    fn sources(&self) -> MutexGuard<'_, Sources> {
        self.sources.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Reads the remotes and Flatpak again and brings the catalogue up to date. Returns whether the
    /// installed set or an update flag changed. What cannot be read stays as it was.
    pub fn refresh(&self) -> Result<bool, String> {
        self.read_remotes(false);
        Ok(self.rebuild()?.installed)
    }

    /// The enabled remotes, in Flatpak's order.
    fn enabled_remotes(&self) -> Result<Vec<RemoteInfo>, String> {
        let remotes = self.flatpak.remotes()?.into_iter();
        Ok(remotes
            .filter(|r| r.enabled && valid_remote_name(&r.name))
            .collect())
    }

    /// Asks every enabled remote for its apps, for the updates of the installed ones and, with
    /// `appstream`, for its AppStream data. What a remote that cannot be read said last stays
    /// (`LastRead`). The journal hears when they cannot be read and when they can again, not every time.
    /// Reads overlap (the daily one, a job's, AddRemote's) and no lock is held while a remote is asked:
    /// one that a later one overtook is dropped.
    fn read_remotes(&self, appstream: bool) -> Read {
        let ticket = {
            let mut sources = self.sources();
            sources.last_ticket += 1;
            sources.last_ticket
        };
        // What was refused before the updates are read; a refusal that comes meanwhile is newer than them.
        let refused = self.state().refused.clone();
        // Before the updates, which are newer than these commits.
        let local = self
            .enabled_remotes()
            .and_then(|remotes| Ok((remotes, self.flatpak.installed()?)));
        let (remotes, installed) = match local {
            Ok(local) => local,
            Err(err) => {
                return Read {
                    good: say_trouble(&mut self.sources(), err),
                    answered: Vec::new(),
                }
            }
        };
        let mut trouble = Vec::new();
        let mut listings = Vec::new();
        for remote in &remotes {
            let name = &remote.name;
            let listing = self.flatpak.remote_apps(name);
            let described = if appstream {
                self.flatpak.update_appstream(name)
            } else {
                Ok(())
            };
            match (listing, described) {
                (Err(err), _) => trouble.push(format!("{name}: {err}")),
                (Ok(apps), described) => {
                    listings.push((remote, apps));
                    // Not every remote describes its apps; Flatpak says the same of one it cannot
                    // reach, but this one has just answered.
                    if let Err(err) = described.or_else(no_appstream_offered) {
                        trouble.push(format!("{name}: {err}"));
                    }
                }
            }
        }
        let updates = self.flatpak.updates();
        let answered = listings.iter().map(|(r, _)| r.name.clone()).collect();

        let mut sources = self.sources();
        if !sources.accept(ticket) {
            let good = sources.trouble.is_empty();
            return Read { good, answered };
        }
        // Another source under a name that was there: what the old one's apps ask for is not its.
        let replaced = sources.last.not_of(&remotes);
        if !replaced.is_empty() {
            let mut state = self.state();
            state.permissions.retain(|(_, r), _| !replaced.contains(r));
            state.unread.retain(|(_, r)| !replaced.contains(r));
        }
        let mut news = sources.last.keep_remotes(&remotes);
        for (remote, apps) in listings {
            news |= sources.last.listed(remote, apps);
        }
        if news {
            sources.built = None;
        }
        match updates {
            Ok(updates) => {
                news |= sources.last.updates_read(updates, &installed);
                // The remote has another commit than the refused one now. Only a read says so, never the
                // record of an earlier one, which may be older than the refusal.
                self.keep_refused(&mut self.state(), |id, commit| {
                    !refused.names(id, commit) || sources.last.may_be_newest(id, commit)
                });
            }
            Err(err) if trouble.is_empty() => trouble.push(format!("updates: {err}")),
            Err(_) => {}
        }
        if let (true, Some(file)) = (news, &sources.file) {
            if let Err(err) = sources.last.save(file) {
                eprintln!(
                    "ruya-store: writing {} failed: {err}",
                    file.path().display()
                );
            }
        }
        let good = say_trouble(&mut sources, trouble.join("; "));
        Read { good, answered }
    }

    /// Brings the catalogue up to date with what the remotes said last and what Flatpak has on the
    /// disk; asks no remote. The remotes' apps are read anew only when a remote's list or its
    /// AppStream data is another one than the catalogue was built from.
    fn rebuild(&self) -> Result<Rebuilt, String> {
        let mut sources = self.sources();
        let remotes = self.enabled_remotes()?;
        let versions: Vec<_> = remotes
            .into_iter()
            .map(|remote| {
                let version = self.flatpak.appstream_version(&remote.name);
                (remote.name, remote.url, version)
            })
            .collect();
        let offered = (sources.built.as_ref() != Some(&versions)).then(|| {
            let of_remote =
                |(name, url, _): &(String, String, _)| self.offered_apps(name, url, &sources.last);
            versions.iter().flat_map(of_remote).collect::<Vec<App>>()
        });
        // Read last, so a job that ended meanwhile is in it.
        let installed = self.flatpak.installed()?;

        let mut state = self.state();
        let catalogue = offered.is_some();
        if let Some(offered) = offered {
            state.catalogue = offered;
        }
        // A refusal does not outlast the installation; `read_remotes` ends the others.
        self.keep_refused(&mut state, |id, _| installed.iter().any(|i| i.id == id));
        let by_id = self.mark_all(&mut state, &installed, |app, i| {
            app.update_available = sources.last.offers_update(i);
        });
        // An app that is neither offered nor installed any more is gone.
        state
            .catalogue
            .retain(|app| app.offered || by_id.contains(app.id.as_str()));
        if catalogue {
            let State {
                catalogue,
                permissions,
                ..
            } = &mut *state;
            for app in catalogue {
                if let Some(known) = permissions.get(&app.permissions_key()) {
                    app.permissions.clone_from(known);
                    app.permissions_known = true;
                }
            }
        }
        state.generation += 1;
        let installed = announce_installed(&mut state);
        drop(state);
        sources.built = Some(versions);
        Ok(Rebuilt {
            catalogue,
            installed,
        })
    }

    /// The apps of the remote `remote` at `url` as it listed them last, described by its AppStream data.
    /// Of a remote that was never read the AppStream data alone says what it offers: without a branch, so
    /// nothing is installed from it (`install`), and without sizes. One that took the name of another
    /// offers nothing until it was read: the AppStream data on the disk may still be the other's.
    fn offered_apps(&self, remote: &str, url: &str, last: &LastRead) -> Vec<App> {
        let listed = match last.apps_of(remote, url) {
            Listed::Apps(apps) => Some(apps),
            Listed::Never => None,
            Listed::OfAnother => return Vec::new(),
        };
        let mut places: HashMap<&str, usize> = HashMap::new();
        let mut apps: Vec<App> = Vec::new();
        for entry in listed.into_iter().flatten() {
            places.insert(&entry.id, apps.len());
            let mut app = self.app_from(&entry.id, None);
            app.branch = entry.branch.clone();
            app.installed_size = entry.installed_size;
            app.download_size = entry.download_size;
            apps.push(app);
        }
        if let Some(source) = self.flatpak.appstream(remote) {
            appstream::read(source.xml, &source.icon_base, |c| {
                // The first description of an app counts.
                if let Some(at) = places.remove(c.id.as_str()) {
                    let app = self.app_from(&c.id, Some(&c));
                    let entry = std::mem::replace(&mut apps[at], app);
                    apps[at].branch = entry.branch;
                    apps[at].installed_size = entry.installed_size;
                    apps[at].download_size = entry.download_size;
                } else if listed.is_none() && valid_app_id(&c.id) {
                    apps.push(self.app_from(&c.id, Some(&c)));
                }
            });
        }
        for app in &mut apps {
            app.offered = true;
            app.remote = remote.to_owned();
            app.source = trust_of(remote).to_owned();
        }
        apps
    }

    fn app_from(&self, id: &str, component: Option<&Component>) -> App {
        app_from(id, component, self.api_level, self.systems.as_ref())
    }

    /// Brings every app's installed flags in line with `installed` (`update` sets the update flag of
    /// an installed one), lists the installed apps no remote offers (a removed source, a `.play` app)
    /// and puts the catalogue in the order of its names. The ids of the installed apps.
    fn mark_all<'a>(
        &self,
        state: &mut State,
        installed: &'a [InstalledApp],
        update: impl Fn(&mut App, &InstalledApp),
    ) -> HashSet<&'a str> {
        let State {
            catalogue, refused, ..
        } = state;
        // Of an app installed in several branches the first counts.
        let mut by_id: HashMap<&str, &InstalledApp> = HashMap::new();
        for i in installed {
            by_id.entry(&i.id).or_insert(i);
        }
        let listed: HashSet<&str> = catalogue.iter().map(|a| a.id.as_str()).collect();
        let unlisted: Vec<App> = by_id
            .values()
            .filter(|i| !listed.contains(i.id.as_str()))
            .map(|i| unoffered_app(i, self.api_level))
            .collect();
        catalogue.extend(unlisted);
        for app in catalogue.iter_mut() {
            match by_id.get(app.id.as_str()) {
                Some(i) => {
                    update(app, i);
                    mark_installed(app, i, refused);
                }
                None => {
                    app.installed = false;
                    app.update_available = false;
                    app.installed_version.clear();
                    app.origin.clear();
                }
            }
        }
        catalogue.sort_by_cached_key(|a| a.name.to_lowercase());
        by_id.into_keys().collect()
    }

    pub fn search(&self, query: &str, options: &SearchOptions) -> Vec<App> {
        let limit = if options.limit == 0 {
            usize::MAX
        } else {
            options.limit
        };
        self.state()
            .catalogue
            .iter()
            .filter(|a| a.matches(query))
            .filter(|a| {
                !options.gamepad_only || matches!(a.controller.as_str(), "full" | "partial")
            })
            .take(limit)
            .cloned()
            .collect()
    }

    /// The start of the service: settles the last run's jobs, then the catalogue as the console knew
    /// it last. Asks no remote, so it does not wait for the network.
    pub fn start(&self, emit: &mut dyn FnMut(Event)) {
        self.recover();
        self.rebuild_and_tell(false, emit);
    }

    /// Reads the remotes with their AppStream data and brings the catalogue up to date. Whether every
    /// remote could be read.
    pub fn read_again(&self, emit: &mut dyn FnMut(Event)) -> bool {
        let read = self.read_remotes(true);
        let known = self.read_unread(&read.answered);
        self.rebuild_and_tell(known, emit);
        read.good
    }

    /// Reads the permissions nobody could read when they were asked for, of the remotes that answer now
    /// (`answered`). Whether one is known now: a page that asked for it has to ask again.
    fn read_unread(&self, answered: &[String]) -> bool {
        let of_them = |key: &&(String, String)| answered.contains(&key.1);
        let unread: Vec<_> = self
            .state()
            .unread
            .iter()
            .filter(of_them)
            .cloned()
            .collect();
        let mut known = false;
        for key in unread {
            if let Some(list) = self.remote_permissions(&key) {
                self.remember_permissions(&key, &list);
                known = true;
            }
        }
        known
    }

    /// `rebuild`, telling the clients: `CatalogChanged` when the remotes' apps are others or permissions
    /// that could not be read are `known` now, `InstalledChanged` when the installed set or an update
    /// flag is another (an install does not re-send the catalogue, a refresh does not re-send the
    /// installed list).
    fn rebuild_and_tell(&self, known: bool, emit: &mut dyn FnMut(Event)) {
        let rebuilt = self.rebuild().unwrap_or_else(|err| {
            eprintln!("ruya-store: reading Flatpak failed: {err}");
            Rebuilt::default()
        });
        if rebuilt.installed {
            emit(Event::InstalledChanged);
        }
        if rebuilt.catalogue || known {
            emit(Event::CatalogChanged);
        }
    }

    /// One app with its permissions, read from Flatpak the first time they are asked for (the
    /// lists carry the ones already read). Blocks while it does.
    ///
    /// For an app with an update the remote is asked each time, not the cache: what the update would
    /// grant is what a Standard profile's PIN is about. An installed version that cannot be read counts
    /// as having no permissions, so everything the update asks for is reported. When the remote cannot
    /// be read, nobody knows what an install or an update grants, and the app says so
    /// (`permissions_known`); an installed app without an update may do what the version there does, which
    /// is not kept: it says nothing about the version an install gets once this one is gone.
    pub fn get_app(&self, id: &str) -> (Status, App) {
        let found = self.state().catalogue.iter().find(|a| a.id == id).cloned();
        let Some(mut app) = found else {
            return (Status::UnknownApp, App::default());
        };
        let key = app.permissions_key();
        let update = app.installed && app.update_available;
        let cached = self.state().permissions.get(&key).cloned();
        if let Some(known) = cached.filter(|_| !update) {
            app.permissions = known;
            app.permissions_known = true;
            return (Status::Ok, app);
        }
        let running = self.running_permissions(&app);
        match (self.remote_permissions(&key), running) {
            (Some(newest), running) => {
                app.permissions_known = true;
                self.remember_permissions(&key, &newest);
                if update {
                    let running = running.unwrap_or_default();
                    app.new_permissions = appstream::added_permissions(&running, &newest);
                }
                app.permissions = newest;
            }
            (None, Some(running)) if !update => {
                app.permissions_known = true;
                app.permissions = running;
            }
            (None, running) => {
                self.permissions_unread(&key);
                app.permissions_known = false;
                app.permissions = running.unwrap_or_default();
            }
        }
        (Status::Ok, app)
    }

    /// What the version its remote offers asks for (`App::permissions_key`), asked now; `None` when the
    /// remote does not answer or its metadata is no valid keyfile.
    fn remote_permissions(&self, key: &(String, String)) -> Option<Vec<String>> {
        let metadata = self.flatpak.metadata(&key.1, &key.0)?;
        appstream::permissions(&metadata)
    }

    /// What the installed version of `app` asks for; `None` without one, or when it cannot be read.
    fn running_permissions(&self, app: &App) -> Option<Vec<String>> {
        if !app.installed {
            return None;
        }
        let metadata = self.flatpak.installed_metadata(&app.id)?;
        appstream::permissions(&metadata)
    }

    /// Keeps an app's permissions for the lists and the next `get_app`.
    fn remember_permissions(&self, key: &(String, String), list: &[String]) {
        let mut state = self.state();
        state.unread.remove(key);
        state.permissions.insert(key.clone(), list.to_vec());
        if let Some(entry) = state.catalogue.iter_mut().find(|a| a.id == key.0) {
            entry.permissions = list.to_vec();
            entry.permissions_known = true;
        }
    }

    /// The remote did not say what the app asks for now: what it said earlier does not count, and the
    /// next read asks again (`read_unread`).
    fn permissions_unread(&self, key: &(String, String)) {
        let mut state = self.state();
        state.permissions.remove(key);
        if let Some(entry) = state.catalogue.iter_mut().find(|a| a.id == key.0) {
            entry.permissions_known = false;
        }
        let new = state.unread.insert(key.clone());
        drop(state);
        if new {
            (self.on_unread)();
        }
    }

    /// Why a caller without an admin's approval may not install or update `app` (03 §4.4): what it asks
    /// for, read from its remote now, holds a high-risk permission the installed version has not, or
    /// cannot be read. What a page showed does not count. The version that is deployed in the end may
    /// be a newer one: `floor_before_deploy` looks once more.
    fn needs_admin(&self, app: &App) -> Option<Status> {
        let key = app.permissions_key();
        let Some(newest) = self.remote_permissions(&key) else {
            self.permissions_unread(&key);
            return Some(Status::PermissionsUnknown);
        };
        self.remember_permissions(&key, &newest);
        let running = self.running_permissions(app).unwrap_or_default();
        let added = appstream::high_risk_added(&running, &newest);
        (!added.is_empty()).then_some(Status::Forbidden)
    }

    /// Reads which apps Flatpak has installed now and corrects the catalogue's flags, so an app
    /// removed or added outside the Store (`flatpak uninstall`; `ruya-play` installing a `.play`
    /// app) is not answered from a stale cache. Chosen over a time-based or event-based invalidation because
    /// it is correct at the moment that matters and costs one `flatpak list`, which is fast
    /// next to the transactions and the remote reads the same calls lead to. A failing read
    /// keeps what the catalogue says.
    ///
    /// Returns whether the correction changed the installed set or an update flag, i.e. whether
    /// the clients have to be told (`InstalledChanged`). The change is recorded as announced, so
    /// the next `refresh` does not report it a second time.
    fn sync_installed(&self) -> bool {
        let (generation, ticket) = {
            let mut state = self.state();
            state.last_ticket += 1;
            (state.generation, state.last_ticket)
        };
        let Ok(installed) = self.flatpak.installed() else {
            return false;
        };
        let mut state = self.state();
        if state.generation != generation {
            // A refresh finished while `flatpak list` ran: its catalogue is newer than this read.
            return false;
        }
        if state.applied_ticket > ticket {
            // Reads overlap (the calls run on separate threads): one that started later has
            // already applied its answer, which is newer than this one.
            return false;
        }
        state.applied_ticket = ticket;
        // An app installed outside the Store since the last refresh (`ruya-play` installs a `.play`
        // app, an admin runs `flatpak install`) is listed like the ones `rebuild` finds installed
        // that no remote offers, so its permissions can be asked for and withdrawn.
        self.keep_refused(&mut state, |id, _| installed.iter().any(|i| i.id == id));
        self.mark_all(&mut state, &installed, |_, _| {});
        announce_installed(&mut state)
    }

    /// Drops the refusals `keep` does not name (app id, refused commit) and writes the rest down.
    fn keep_refused(&self, state: &mut State, keep: impl FnMut(&str, &str) -> bool) {
        if state.refused.retain(keep) {
            self.write_refused(state);
        }
    }

    /// A failing write is logged: after a restart the update is offered, and refused, once more.
    fn write_refused(&self, state: &State) {
        let Some(file) = &self.refused_file else {
            return;
        };
        if let Err(err) = state.refused.save(file) {
            eprintln!(
                "ruya-store: writing {} failed: {err}",
                file.path().display()
            );
        }
    }

    /// The update job of `id` ended without its update: when the hook refused it, and no restore or
    /// reset made room since, it is no longer offered.
    fn withdraw_refused(&self, id: &str, emit: &mut dyn FnMut(Event)) {
        let state = self.state();
        if state.refused.contains(id) {
            self.offer_update(state, id, false, emit);
        }
    }

    /// The override of `id` was written anew and may be shorter: an update refused for its length
    /// is offered again.
    fn room_made(&self, id: &str, emit: &mut dyn FnMut(Event)) {
        let mut state = self.state();
        if state.refused.room_made(id) {
            self.write_refused(&state);
            self.offer_update(state, id, true, emit);
        }
    }

    /// Sets the update flag of the installed app `id`, telling the clients when it changed.
    fn offer_update(
        &self,
        mut state: MutexGuard<'_, State>,
        id: &str,
        offered: bool,
        emit: &mut dyn FnMut(Event),
    ) {
        for app in state.catalogue.iter_mut().filter(|a| a.id == id) {
            app.update_available = offered && app.installed;
        }
        let changed = announce_installed(&mut state);
        drop(state);
        if changed {
            emit(Event::InstalledChanged);
        }
    }

    /// `sync_installed`, telling the clients through `emit` when it corrected something.
    fn sync_and_announce(&self, emit: &mut dyn FnMut(Event)) {
        if self.sync_installed() {
            emit(Event::InstalledChanged);
        }
    }

    /// The installed apps as Flatpak has them now. A correction of the catalogue (an app changed
    /// outside the Store) is announced through `emit`.
    pub fn list_installed(&self, emit: &mut dyn FnMut(Event)) -> Vec<App> {
        self.sync_and_announce(emit);
        self.state()
            .catalogue
            .iter()
            .filter(|a| a.installed)
            .cloned()
            .collect()
    }

    /// Checks the request against the catalogue and queues it. `job` is "" unless `Ok`. `approved`: what
    /// the admin was shown who asks, or whose PIN came with the request; the job keeps the high-risk ones
    /// (`floor_before_deploy`). Without an admin (`None`) an install or an update also passes
    /// `needs_admin`, which asks the remote (no lock is held meanwhile, so the checks run again after it).
    fn queue(
        &self,
        id: &str,
        approved: Option<&[String]>,
        emit: &mut dyn FnMut(Event),
        check: impl Fn(&App) -> Option<Status>,
        op: impl FnOnce(&App) -> Operation,
    ) -> (Status, String) {
        let refuse = |status: Status| (status, String::new());
        if !valid_app_id(id) {
            return refuse(Status::Invalid);
        }
        let checked = |state: &State| {
            let found = state.catalogue.iter().find(|a| a.id == id);
            let app = found.ok_or(Status::UnknownApp)?;
            // The one place every mutation passes: Play1 owns a `.play` app (RUY-1244), so the Store
            // runs nothing on it, whatever the method.
            if app.is_play_managed() {
                return Err(Status::PlayManaged);
            }
            check(app).map_or_else(|| Ok(app.clone()), Err)
        };
        // Flatpak decides what is installed, not the cache of the last refresh.
        self.sync_and_announce(emit);
        let first = checked(&self.state());
        let app = match first {
            Ok(app) => app,
            Err(status) => return refuse(status),
        };
        let op = op(&app);
        let asks_more = matches!(op, Operation::Install { .. } | Operation::Update { .. });
        if asks_more && approved.is_none() {
            if let Some(status) = self.needs_admin(&app) {
                return refuse(status);
            }
        }
        let mut state = self.state();
        if let Err(status) = checked(&state) {
            return refuse(status);
        }
        let record = op.clone();
        match state.queue.enqueue(op) {
            Some(job) => {
                let mut info = JobInfo::queued(&job, &record, &app.name);
                let seen = approved.unwrap_or_default();
                let mut risks = HIGH_RISK.map(str::to_owned).to_vec();
                risks.retain(|key| seen.contains(key));
                info.approved = risks;
                state.jobs.push(info);
                let mut changed = renumber(&mut state);
                changed.insert(0, job.clone());
                self.changed_jobs(&mut state);
                send_jobs(&state, &changed, emit);
                (Status::Ok, job)
            }
            None => refuse(Status::Busy),
        }
    }

    /// `approved` as for `queue`.
    pub fn install(
        &self,
        id: &str,
        approved: Option<&[String]>,
        emit: &mut dyn FnMut(Event),
    ) -> (Status, String) {
        self.queue(
            id,
            approved,
            emit,
            |app| {
                if app.installed {
                    Some(Status::AlreadyInstalled)
                } else if app.branch.is_empty() {
                    // No remote has listed it: there is no ref to ask for.
                    Some(Status::UnknownApp)
                } else {
                    (!app.compatible).then_some(Status::Incompatible)
                }
            },
            |app| Operation::Install {
                id: app.id.clone(),
                remote: app.remote.clone(),
                branch: app.branch.clone(),
            },
        )
    }

    pub fn uninstall(
        &self,
        id: &str,
        delete_data: bool,
        emit: &mut dyn FnMut(Event),
    ) -> (Status, String) {
        self.queue(
            id,
            None,
            emit,
            |app| (!app.installed).then_some(Status::NotInstalled),
            |app| Operation::Uninstall {
                id: app.id.clone(),
                delete_data,
            },
        )
    }

    /// `approved` as for `queue`.
    pub fn update(
        &self,
        id: &str,
        approved: Option<&[String]>,
        emit: &mut dyn FnMut(Event),
    ) -> (Status, String) {
        self.queue(
            id,
            approved,
            emit,
            |app| {
                if !app.installed {
                    Some(Status::NotInstalled)
                } else if !app.update_available {
                    Some(Status::NoUpdate)
                } else {
                    (!app.compatible).then_some(Status::Incompatible)
                }
            },
            |app| Operation::Update { id: app.id.clone() },
        )
    }

    /// `approved`: an admin asks. It covers all that `commit` asks for, which no later version can change;
    /// without it `floor_before_deploy` decides, since only Flatpak knows what the older version asks for.
    pub fn rollback(
        &self,
        id: &str,
        commit: &str,
        approved: bool,
        emit: &mut dyn FnMut(Event),
    ) -> (Status, String) {
        if !valid_commit(commit) {
            return (Status::Invalid, String::new());
        }
        let all = HIGH_RISK.map(str::to_owned);
        self.queue(
            id,
            approved.then_some(all.as_slice()),
            emit,
            |app| (!app.installed).then_some(Status::NotInstalled),
            |app| Operation::Rollback {
                id: app.id.clone(),
                commit: commit.to_owned(),
            },
        )
    }

    pub fn list_remotes(&self) -> Vec<(RemoteInfo, &'static str)> {
        self.flatpak
            .remotes()
            .unwrap_or_default()
            .into_iter()
            .map(|r| {
                let trust = trust_of(&r.name);
                (r, trust)
            })
            .collect()
    }

    /// Adds a software source. Only for an admin (`is_admin`, decided by the caller); a remote
    /// without signature verification is never added, and neither is one named like the remote
    /// `ruya-play` installs every `.play` app from (compared exactly, as flatpak does: an admin
    /// remote added first would be kept by ruya-play's `remote-add --if-not-exists`).
    pub fn add_remote(&self, name: &str, url: &str, is_admin: bool) -> Status {
        if !is_admin {
            return Status::Forbidden;
        }
        if !valid_remote_name(name) || name == ruya_flatpak::PLAY_REMOTE || !valid_remote_url(url) {
            return Status::Invalid;
        }
        match self.flatpak.add_remote(name, url) {
            Ok(()) => Status::Ok,
            // No usable key is the same as unsigned: refused as the contract says.
            Err(FlatpakError::Signature(_)) => Status::Invalid,
            Err(_) => Status::Failed,
        }
    }

    // ---- Permissions (RUY-744, 03 §4.4): the override withdraws, it never grants ----

    /// Whether this console's Flatpak can keep the controllers of an app whose devices are
    /// withdrawn (`--device=input`). Asked once.
    fn device_input(&self) -> bool {
        *self.device_input.get_or_init(|| {
            self.flatpak
                .version()
                .is_some_and(|v| overrides::device_input_supported(&v))
        })
    }

    /// Checks that `id` names an app installed now (Flatpak is read first, a correction is
    /// announced through `emit`).
    fn installed_app(&self, id: &str, emit: &mut dyn FnMut(Event)) -> Result<(), Status> {
        if !valid_app_id(id) {
            return Err(Status::Invalid);
        }
        self.sync_and_announce(emit);
        let installed = self
            .state()
            .catalogue
            .iter()
            .any(|a| a.id == id && a.installed);
        if installed {
            Ok(())
        } else {
            Err(Status::UnknownApp)
        }
    }

    /// The installed app's metadata and its override, read now (the override is the only record:
    /// what someone wrote by hand is read the same way).
    fn sandbox(&self, id: &str) -> Result<Sandbox, Status> {
        let Some(metadata) = self.flatpak.installed_metadata(id) else {
            eprintln!("ruya-store: the metadata of {id} cannot be read");
            return Err(Status::Failed);
        };
        let over = self.flatpak.show_override(id).map_err(|err| {
            eprintln!("ruya-store: the override of {id} cannot be read: {err}");
            Status::Failed
        })?;
        self.sandbox_of(id, metadata, over)
    }

    /// An app's sandbox from its metadata and its override text: the one rule of what the floor
    /// and the override withdraw (`overrides::permissions`), for `GetPermissions` and
    /// `GetWithdrawnCounts` alike. Metadata whose floor cannot be read is `failed` (logged): the
    /// console's withdrawals are not guessed.
    fn sandbox_of(&self, id: &str, metadata: String, over: String) -> Result<Sandbox, Status> {
        let app = Context::parse(&metadata);
        let floor = overrides::floor(&metadata).map_err(|err| {
            eprintln!("ruya-store: the sandbox floor of {id} cannot be read: {err}");
            Status::Failed
        })?;
        let parsed = overrides::read(&over).map_err(|err| {
            eprintln!("ruya-store: {id}: {err}");
            Status::Failed
        })?;
        let base = app.merged(&floor);
        Ok(Sandbox {
            permissions: overrides::permissions(&app, &floor, &parsed, self.device_input()),
            now: base.merged(&parsed),
            base,
            app,
            metadata,
            over_text: over,
        })
    }

    /// `GetPermissions`: open to every caller (a Standard profile sees them read-only). The
    /// override is read under the shared lock: reads do not wait for each other, only for a change
    /// under way, which they see whole (before or after it).
    pub fn get_permissions(&self, id: &str, emit: &mut dyn FnMut(Event)) -> (Status, Permissions) {
        let result = self.installed_app(id, emit).and_then(|()| {
            let _reading = self.overrides_read();
            self.sandbox(id)
        });
        match result {
            Ok(sandbox) => (Status::Ok, sandbox.permissions),
            Err(status) => (status, Permissions::default()),
        }
    }

    /// `GetWithdrawnCounts`: for every installed app with at least one withdrawn key, how many
    /// (the length of its `withdrawn` in `get_permissions`, from the same rule). One read of
    /// Flatpak's installed set and one pass over the overrides; only an app that has an override
    /// is read further (its metadata), the others cannot have a key withdrawn. An app whose
    /// metadata cannot be read is left out, logged.
    pub fn withdrawn_counts(&self, emit: &mut dyn FnMut(Event)) -> (Status, BTreeMap<String, u32>) {
        self.sync_and_announce(emit);
        let installed: Vec<String> = self
            .state()
            .catalogue
            .iter()
            .filter(|a| a.installed)
            .map(|a| a.id.clone())
            .collect();
        let _reading = self.overrides_read();
        let overrides = match self.flatpak.overrides() {
            Ok(overrides) => overrides,
            Err(err) => {
                eprintln!("ruya-store: the overrides cannot be read: {err}");
                return (Status::Failed, BTreeMap::new());
            }
        };
        let mut counts = BTreeMap::new();
        for id in installed {
            let Some(over) = overrides.get(&id).filter(|o| !o.trim().is_empty()) else {
                continue;
            };
            let Some(metadata) = self.flatpak.installed_metadata(&id) else {
                eprintln!("ruya-store: the metadata of {id} cannot be read");
                continue;
            };
            let Ok(sandbox) = self.sandbox_of(&id, metadata, over.clone()) else {
                continue;
            };
            let withdrawn = sandbox.permissions.withdrawn;
            if !withdrawn.is_empty() {
                counts.insert(id, withdrawn.len() as u32);
            }
        }
        (Status::Ok, counts)
    }

    /// A change of one key the app asks for and the console withdraws (an admin's): `change` runs
    /// on the sandbox read under the override lock, which is held until it returns. Otherwise why
    /// not: `forbidden` first, then the installed check, the reading, and the key (one the app
    /// does not ask for, one the sandbox floor takes, one the console leaves alone).
    fn change_key(
        &self,
        id: &str,
        key: &str,
        is_admin: bool,
        emit: &mut dyn FnMut(Event),
        change: impl FnOnce(Sandbox) -> Status,
    ) -> Status {
        if !is_admin {
            return Status::Forbidden;
        }
        let _held = self.overrides_held();
        let read = self.installed_app(id, emit).and_then(|()| self.sandbox(id));
        let sandbox = match read {
            Ok(sandbox) => sandbox,
            Err(status) => return status,
        };
        if !sandbox.app.keys().iter().any(|k| k == key) {
            // An unknown key, or one the app does not ask for: an override never grants.
            return Status::Invalid;
        }
        if sandbox.permissions.console.iter().any(|k| k == key) {
            // The floor's: no override of an admin's gives it back or takes it.
            return Status::ConsoleWithdrawn;
        }
        if let Err(refusal) = overrides::withdraw_args(&sandbox.app, key, self.device_input()) {
            return refused(refusal);
        }
        change(sandbox)
    }

    /// `WithdrawPermission` (admin): adds the key's withdrawal to the app's override. A key that
    /// is withdrawn already is `ok` with nothing run.
    pub fn withdraw_permission(
        &self,
        id: &str,
        key: &str,
        is_admin: bool,
        emit: &mut dyn FnMut(Event),
    ) -> Status {
        self.change_key(id, key, is_admin, emit, |sandbox| {
            if !sandbox.permissions.effective.iter().any(|k| k == key) {
                return Status::Ok;
            }
            // From what the app has now, so a path an earlier override added goes as well.
            let args = match overrides::withdraw_args(&sandbox.now, key, self.device_input()) {
                Ok(args) => args,
                Err(refusal) => return refused(refusal),
            };
            match self.flatpak.add_override(id, &args) {
                Ok(()) => Status::Ok,
                Err(err) => {
                    eprintln!("ruya-store: withdrawing {key} from {id} failed: {err}");
                    Status::Failed
                }
            }
        })
    }

    /// `RestorePermission` (admin): gives the key back. `flatpak override` cannot take back one
    /// option, so the whole override is written again in one write (`write_whole`): the sandbox
    /// floor and the keys that stay withdrawn; what else an override written outside the Store
    /// held goes with it. A key that is not withdrawn is `ok` with nothing run. A failed write
    /// leaves the override as it was (`failed`).
    pub fn restore_permission(
        &self,
        id: &str,
        key: &str,
        is_admin: bool,
        emit: &mut dyn FnMut(Event),
    ) -> Status {
        let status = self.change_key(id, key, is_admin, emit, |sandbox| {
            self.restore_in(id, key, sandbox)
        });
        if status == Status::Ok {
            self.room_made(id, emit);
        }
        status
    }

    /// `restore_permission`'s change, under the override lock.
    fn restore_in(&self, id: &str, key: &str, sandbox: Sandbox) -> Status {
        if !sandbox.permissions.withdrawn.iter().any(|k| k == key) {
            return Status::Ok;
        }
        let rest: Vec<String> = sandbox
            .permissions
            .withdrawn
            .iter()
            .filter(|k| *k != key)
            .cloned()
            .collect();
        let args = overrides::rewithdraw_args(&sandbox.base, &rest, self.device_input());
        match self.write_whole(id, &sandbox.metadata, &sandbox.over_text, &args) {
            Ok(()) => Status::Ok,
            Err(err) => {
                eprintln!("ruya-store: restoring {key} of {id} failed: {err}");
                Status::Failed
            }
        }
    }

    /// `ResetPermissions` (admin): takes every withdrawal back, ours or one written by hand, and
    /// keeps the sandbox floor: the override is written again as the floor alone (`write_whole`).
    /// Under the override lock, like the other changes. Installed metadata that cannot be read
    /// fails the call (`failed`) with the override left as it was.
    pub fn reset_permissions(
        &self,
        id: &str,
        is_admin: bool,
        emit: &mut dyn FnMut(Event),
    ) -> Status {
        if !is_admin {
            return Status::Forbidden;
        }
        let _held = self.overrides_held();
        let sandbox = match self.installed_app(id, emit).and_then(|()| self.sandbox(id)) {
            Ok(sandbox) => sandbox,
            Err(status) => return status,
        };
        match self.write_whole(id, &sandbox.metadata, &sandbox.over_text, &[]) {
            Ok(()) => {
                self.room_made(id, emit);
                Status::Ok
            }
            Err(err) => {
                eprintln!("ruya-store: resetting the permissions of {id} failed: {err}");
                Status::Failed
            }
        }
    }

    /// Writes the app's whole override in one write (`overrides::render`): the sandbox floor of
    /// `metadata` and of the grants in `over` (the override there now), and `withdrawals`.
    /// Nothing is written when that is the override there already. The caller holds the override
    /// lock. The one writer of restore and reset. While a job is about to deploy
    /// another version of the app (`State::next`), what that version needs is written too
    /// (`overrides::render_installed`): the hook that wrote it does not run again before the deploy.
    fn write_whole(
        &self,
        id: &str,
        metadata: &str,
        over: &str,
        withdrawals: &[String],
    ) -> Result<(), String> {
        let next = self.pending_version(id);
        let keyfile = overrides::render_installed(metadata, next.as_deref(), over, withdrawals)?;
        self.write_rendered(id, over, keyfile)
    }

    /// The metadata of the version the running job is about to deploy over `id` (`State::next`).
    fn pending_version(&self, id: &str) -> Option<String> {
        let next = self.state().next.clone();
        next.filter(|(app, _)| app == id)
            .map(|(_, metadata)| metadata)
    }

    /// Writes `keyfile` as the app's override, unless it is the one there already (`over`).
    fn write_rendered(&self, id: &str, over: &str, keyfile: String) -> Result<(), String> {
        if keyfile == over {
            return Ok(());
        }
        self.flatpak.write_override(id, &keyfile)
    }

    /// The ready hook of an install, update or rollback of `id` (`Flatpak::run`): before Flatpak
    /// deploys `metadata`, the app's override becomes that metadata's sandbox floor plus the
    /// withdrawals the override holds now (ADR-048 A15 amendment (b)). Under the override lock.
    /// An error stops the transaction, and its text is the job's failure. Every negation of the
    /// override is kept, an earlier metadata's floor included: the hook runs before the deploy, and
    /// a deploy that fails leaves that metadata running under this override. They never show as an
    /// admin's withdrawals: `GetPermissions` tells the floor's from an admin's by its key rule
    /// (`overrides::permissions`, RUY-1504), not from this list. `running` is the metadata of the
    /// version there now ("" for none), whose private folders stay as well (`render_beside`). An
    /// override that would grow over its cap stops it too (`overrides::DEPLOY_MAX`).
    ///
    /// An app that asks for a folder it keeps and for something below it is refused, both entries
    /// named (amendment (o) point 6): what it writes below would be lost without an error.
    ///
    /// A refused update is remembered here, still under the lock: a restore or reset that makes
    /// room comes after it and takes it back (`room_made`), however long the job takes to end.
    ///
    /// A version with a high-risk permission more than `running` that no admin approved (`approved`) is
    /// not deployed: a job may wait, or be paused for days, and Flatpak takes the version that is the
    /// newest then, not the one an admin was shown or `needs_admin` read.
    fn floor_before_deploy(
        &self,
        op: &Operation,
        approved: &[String],
        deploy: &Deploy,
        running: &str,
    ) -> Result<(), FlatpakError> {
        let Some(next) = appstream::permissions(&deploy.metadata) else {
            return Err(FlatpakError::Other(format!(
                "the metadata of {} is no valid keyfile",
                op.app()
            )));
        };
        let before = appstream::permissions(running).unwrap_or_default();
        let mut added = appstream::high_risk_added(&before, &next);
        added.retain(|key| !approved.contains(key));
        if !added.is_empty() {
            if let Operation::Install { id, remote, .. } = op {
                self.remember_permissions(&(id.clone(), remote.clone()), &next);
            }
            return Err(FlatpakError::Unapproved(format!(
                "{} asks for {} and no admin approved it",
                op.app(),
                added.join(", ")
            )));
        }
        let _held = self.overrides_held();
        let written = self.write_floor(op.app(), &deploy.metadata, running);
        if let (Operation::Update { id }, Err(FlatpakError::Refused(why, _))) = (op, &written) {
            let mut state = self.state();
            state.refused.add(id, &deploy.commit, *why);
            self.write_refused(&state);
        }
        written
    }

    /// `floor_before_deploy`'s check and write, under the override lock.
    fn write_floor(&self, id: &str, metadata: &str, running: &str) -> Result<(), FlatpakError> {
        if !valid_app_id(id) {
            return Err(FlatpakError::Other(format!("refused app id {id:?}")));
        }
        if let Some(why) = nested_refusal(id, metadata).map_err(FlatpakError::Other)? {
            return Err(FlatpakError::Refused(RefusedFor::Folders, why));
        }
        let over = self.flatpak.show_override(id).map_err(|e| {
            FlatpakError::Other(format!("the override of {id} cannot be read: {e}"))
        })?;
        let not_written =
            |e: &dyn std::fmt::Display| format!("the sandbox floor of {id} cannot be written: {e}");
        let keyfile =
            overrides::render_for_deploy(metadata, running, &over).map_err(|e| match e {
                DeployError::TooLong(_) => {
                    FlatpakError::Refused(RefusedFor::Length, not_written(&e))
                }
                DeployError::Unreadable(_) => FlatpakError::Other(not_written(&e)),
            })?;
        self.write_rendered(id, &over, keyfile)
            .map_err(|e| FlatpakError::Other(not_written(&e)))?;
        // Still under the override lock: no change comes between the write and this.
        self.state().next = Some((id.to_owned(), metadata.to_owned()));
        Ok(())
    }

    /// Brings the override of the installed app `id` to today's sandbox floor (`overrides::bring_up`):
    /// at the start of the service (`floors_at_start`) and at the end of every install, update and
    /// rollback, however it ended, since the hook wrote the override for a version that may or may
    /// not be there. What the installed version needs is added, and what only another version
    /// needed and this one would lose data by goes. An app that is not installed, or whose metadata
    /// or override cannot be read, keeps the override it has. A failure is logged: what Flatpak did
    /// stands. The caller holds the override lock.
    fn settle_floor(&self, id: &str) {
        let Some(metadata) = self.flatpak.installed_metadata(id) else {
            eprintln!("ruya-store: {id} has no installed metadata: its override stays as it is");
            return;
        };
        let next = self.pending_version(id);
        let settled = self.flatpak.show_override(id).and_then(|over| {
            match overrides::bring_up(&metadata, next.as_deref(), &over)? {
                Some(keyfile) => self.flatpak.write_override(id, &keyfile).map(|()| true),
                None => Ok(false),
            }
        });
        match settled {
            Ok(true) => eprintln!("ruya-store: the override of {id} now holds its sandbox floor"),
            Ok(false) => {}
            Err(err) => eprintln!("ruya-store: settling the sandbox floor of {id} failed: {err}"),
        }
    }

    /// The start of the service: brings the override of every installed app to today's sandbox
    /// floor (ADR-048 A15 amendment (p)), since the floor may be a newer one than the app's last
    /// install wrote, and the service may have been cut off between a deploy and the write after
    /// it. Everything is read once, in one pass and without the override lock; only an app whose
    /// override is not right then is read again and written, under the lock (`settle_floor`). So a
    /// job or a permission change that comes meanwhile is before or after an app's write, and both
    /// end in the same floor. One app's failure is logged and the others go on.
    pub fn floors_at_start(&self) {
        let read = self
            .flatpak
            .installed()
            .and_then(|apps| Ok((apps, self.flatpak.overrides()?)));
        let (apps, overrides) = match read {
            Ok(read) => read,
            Err(err) => {
                eprintln!("ruya-store: the installed apps' sandbox floors are not checked: {err}");
                return;
            }
        };
        // Each id once: an app may be installed in two branches.
        let ids: BTreeSet<String> = apps.into_iter().map(|a| a.id).collect();
        for id in ids {
            let Some(metadata) = self.flatpak.installed_metadata(&id) else {
                eprintln!("ruya-store: the metadata of {id} cannot be read: its override stays");
                continue;
            };
            match nested_refusal(&id, &metadata) {
                Ok(None) => {}
                Ok(Some(why)) => eprintln!("ruya-store: {why}; it stays installed, floor and all"),
                Err(err) => {
                    eprintln!("ruya-store: {err}: its override stays");
                    continue;
                }
            }
            let over = overrides.get(&id).map_or("", String::as_str);
            if overrides::bring_up(&metadata, None, over) != Ok(None) {
                let _held = self.overrides_held();
                self.settle_floor(&id);
            }
        }
    }

    /// Drops the override of an app that was uninstalled. Every uninstall of the Store ends here
    /// (`run_next`); a withdrawal must not wait for an app installed again under the same id. A
    /// failure is logged: the app is gone either way.
    /// Under the override lock, so a change that saw the app installed writes before the drop. After
    /// a crash (`recover`) the drop comes late: an override that an app installed again since, or
    /// the version a job is about to deploy, already runs under stays.
    fn drop_override(&self, id: &str) {
        let _held = self.overrides_held();
        if self.pending_version(id).is_some() || self.flatpak.installed_metadata(id).is_some() {
            return;
        }
        if let Err(err) = self.flatpak.reset_override(id) {
            eprintln!("ruya-store: dropping the override of {id} failed: {err}");
        }
    }

    /// The job table for `ListJobs`, oldest first. A job a previous run left unfinished is settled
    /// first (`recover`), so a reply never claims the service is working on something it is not.
    pub fn list_jobs(&self) -> Vec<JobInfo> {
        self.recover();
        self.state().jobs.clone()
    }

    /// Settles the jobs a previous run of the service left queued or running (once). The service
    /// cannot resume Flatpak's transaction, so each becomes `failed` with the reason `interrupted`,
    /// except a running job whose result Flatpak shows (`done_in_flatpak`): that is `ok`. If
    /// Flatpak cannot be read, nothing is assumed done. A paused job is left paused. An uninstall
    /// that was done ends as in `run_next`: the app's override is dropped. The installed apps'
    /// overrides are `floors_at_start`'s.
    pub fn recover(&self) {
        if self.state().stale.is_empty() {
            return;
        }
        let installed = self.flatpak.installed().ok();
        let done = |job: &JobInfo| {
            job.state == JobState::Running
                && done_in_flatpak(job.kind, &job.app, installed.as_deref(), None)
        };
        // Before the jobs are stored as finished: a service cut off in between finds them again. The
        // override lock is never taken while `state` is held.
        let removed: Vec<String> = {
            let state = self.state();
            let stale = state.jobs.iter().filter(|j| state.stale.contains(&j.id));
            stale
                .filter(|j| j.kind == JobKind::Remove && done(j))
                .map(|j| j.app.clone())
                .collect()
        };
        for id in &removed {
            self.drop_override(id);
        }
        let now = self.clock.unix();
        let mut state = self.state();
        let stale = std::mem::take(&mut state.stale);
        for job in state.jobs.iter_mut().filter(|j| stale.contains(&j.id)) {
            if done(job) {
                job.finish(JobStatus::Ok, now);
            } else {
                job.reason = Reason::Interrupted;
                job.finish(JobStatus::Failed, now);
            }
        }
        self.changed_jobs(&mut state);
    }

    /// PauseJob: a queued job is paused at once; a running one is asked to stop and becomes
    /// paused when its transaction has (`run_next`; the objects fetched so far stay in the system
    /// repository for this boot).
    pub fn pause_job(&self, id: &str, emit: &mut dyn FnMut(Event)) -> Status {
        let mut state = self.state();
        let Some(job) = state.jobs.iter().find(|j| j.id == id) else {
            return Status::UnknownJob;
        };
        if !matches!(job.state, JobState::Queued | JobState::Running) {
            return Status::WrongState;
        }
        if !job.resumable() {
            return Status::Unsupported;
        }
        if job.state == JobState::Running {
            let cancel = state.run.as_mut().filter(|r| r.id == id).map(|run| {
                // A cancel asked for first stays a cancel.
                run.stop.get_or_insert(Stop::Pause);
                run.cancel.clone()
            });
            // Outside the lock: libflatpak runs the cancellable's handlers in this call, and the
            // transaction thread may wait in `g_cancellable_disconnect` for them meanwhile.
            drop(state);
            if let Some(cancel) = cancel {
                cancel.cancel();
            }
            return Status::Ok;
        }
        state.queue.pause_queued(id);
        let boot = self.boot.clone();
        if let Some(job) = state.jobs.iter_mut().find(|j| j.id == id) {
            job.state = JobState::Paused;
            job.reason = Reason::None;
            job.boot = boot;
        }
        let mut changed = renumber(&mut state);
        changed.insert(0, id.to_owned());
        self.changed_jobs(&mut state);
        send_jobs(&state, &changed, emit);
        Status::Ok
    }

    /// ResumeJob: the paused job is queued first; the caller starts the queue (`run_next`).
    pub fn resume_job(&self, id: &str, emit: &mut dyn FnMut(Event)) -> Status {
        let mut state = self.state();
        let Some(job) = state.jobs.iter().find(|j| j.id == id) else {
            return Status::UnknownJob;
        };
        if job.state != JobState::Paused {
            return Status::WrongState;
        }
        if !state.queue.resume(id) {
            // The table and the queue disagree: never happens, the two change together.
            return Status::Failed;
        }
        if let Some(job) = state.jobs.iter_mut().find(|j| j.id == id) {
            job.state = JobState::Queued;
            job.reason = Reason::None;
            job.boot.clear();
        }
        let mut changed = renumber(&mut state);
        if !changed.iter().any(|c| c == id) {
            changed.insert(0, id.to_owned());
        }
        self.changed_jobs(&mut state);
        send_jobs(&state, &changed, emit);
        Status::Ok
    }

    /// CancelJob: a queued or paused job finishes `cancelled` at once; a running one is asked to
    /// stop and finishes with what Flatpak left (`run_next`).
    pub fn cancel_job(&self, id: &str, emit: &mut dyn FnMut(Event)) -> Status {
        let now = self.clock.unix();
        let mut state = self.state();
        let Some(job) = state.jobs.iter().find(|j| j.id == id) else {
            return Status::UnknownJob;
        };
        match job.state {
            JobState::Finished => return Status::WrongState,
            JobState::Running => {
                let cancel = state.run.as_mut().filter(|r| r.id == id).map(|run| {
                    run.stop = Some(Stop::Cancel);
                    run.cancel.clone()
                });
                // Outside the lock, as in `pause_job`.
                drop(state);
                if let Some(cancel) = cancel {
                    cancel.cancel();
                }
                return Status::Ok;
            }
            JobState::Queued | JobState::Paused => {}
        }
        state.queue.remove(id);
        if let Some(job) = state.jobs.iter_mut().find(|j| j.id == id) {
            job.finish(JobStatus::Cancelled, now);
        }
        self.count(&mut state, 0, Some(false));
        let mut changed = renumber(&mut state);
        changed.insert(0, id.to_owned());
        self.changed_jobs(&mut state);
        self.write_ledger(&mut state, None);
        send_jobs(&state, &changed, emit);
        drop(state);
        emit(Event::Finished {
            job: id.to_owned(),
            status: JobStatus::Cancelled,
        });
        Status::Ok
    }

    /// MoveJob: a queued job moves to `position` (1-based among the queued jobs).
    pub fn move_job(&self, id: &str, position: u32, emit: &mut dyn FnMut(Event)) -> Status {
        let mut state = self.state();
        if !state.jobs.iter().any(|j| j.id == id) {
            return Status::UnknownJob;
        }
        match state.queue.move_to(id, position) {
            Err(MoveRefused::NotQueued) => Status::WrongState,
            Err(MoveRefused::Invalid) => Status::Invalid,
            Ok(()) => {
                let changed = renumber(&mut state);
                self.changed_jobs(&mut state);
                send_jobs(&state, &changed, emit);
                Status::Ok
            }
        }
    }

    /// GetDownloadStats: the local days of the last `days` (1..=90) with bytes, newest first;
    /// `failed` when the kept ledger could not be read.
    pub fn download_stats(&self, days: u32) -> (Status, Vec<Day>) {
        if days == 0 || i64::from(days) > KEEP_DAYS {
            return (Status::Invalid, Vec::new());
        }
        let state = self.state();
        if !state.ledger_problem.is_empty() {
            return (Status::Failed, Vec::new());
        }
        let oldest = oldest_kept(self.clock.unix(), self.clock.utc_offset_secs(), KEEP_DAYS);
        (Status::Ok, state.ledger.stats(days, &oldest))
    }

    /// Once a second while the service runs: the running job's rate and ETA from its bytes, its
    /// bytes into the ledger, and its record sent when it changed (`JobChanged` at most once a
    /// second per running job). `now_ms`: milliseconds on a clock that never goes back.
    pub fn tick(&self, now_ms: u64, emit: &mut dyn FnMut(Event)) {
        let mut state = self.state();
        let State { run, jobs, .. } = &mut *state;
        let Some(run) = run.as_mut() else {
            return;
        };
        let Some(job) = jobs.iter_mut().find(|j| j.id == run.id) else {
            return;
        };
        run.rate
            .sample(now_ms, job.bytes_done.saturating_sub(run.bytes_before));
        job.rate_bps = run.rate.bps(now_ms);
        job.eta_s = eta_s(bytes_left(job.bytes_total, job.percent), job.rate_bps);
        let fetched = job.bytes_done.saturating_sub(run.counted);
        run.counted = job.bytes_done;
        if run.last_sent.as_ref() != Some(job) {
            run.last_sent = Some(job.clone());
            emit(Event::JobChanged(Box::new(job.clone())));
        }
        self.count(&mut state, fetched, None);
        self.write_ledger(&mut state, Some(now_ms));
    }

    /// What a running transaction reports: kept in its record, sent by the next `tick`. Neither
    /// `percent` nor `bytes_done` ever decreases within a job.
    fn note_progress(&self, id: &str, progress: Progress) {
        let mut state = self.state();
        let State { run, jobs, .. } = &mut *state;
        let Some(run) = run.as_mut().filter(|r| r.id == id) else {
            return;
        };
        let Some(job) = jobs.iter_mut().find(|j| j.id == id) else {
            return;
        };
        if let Some(percent) = run.monotone.next(progress.percent) {
            job.percent = percent;
        }
        job.phase = progress.phase;
        job.bytes_done = job
            .bytes_done
            .max(run.bytes_before.saturating_add(progress.bytes));
        if progress.total > 0 {
            job.bytes_total = progress.total;
        }
    }

    /// Counts `bytes` and a finished job (`Some(failed)`) on today's local day, dropping the days
    /// no longer kept; written by `write_ledger`. Nothing is counted into a ledger that could not be
    /// read (it stays as it is).
    fn count(&self, state: &mut State, bytes: u64, finished: Option<bool>) {
        if !state.ledger_problem.is_empty() || (bytes == 0 && finished.is_none()) {
            return;
        }
        let (now, offset) = (self.clock.unix(), self.clock.utc_offset_secs());
        state.ledger.add(&local_day(now, offset), bytes, finished);
        state.ledger.prune(&oldest_kept(now, offset, KEEP_DAYS));
        state.ledger_dirty = true;
    }

    /// Writes the ledger when it changed: at once without `now_ms` (a job ended or paused), else
    /// at most every `LEDGER_WRITE_MS` (`tick`). A failing write is logged.
    fn write_ledger(&self, state: &mut State, now_ms: Option<u64>) {
        if !state.ledger_dirty {
            return;
        }
        if let Some(now) = now_ms {
            if state
                .ledger_written
                .is_some_and(|at| now.saturating_sub(at) < LEDGER_WRITE_MS)
            {
                return;
            }
            state.ledger_written = Some(now);
        }
        state.ledger_dirty = false;
        let Some(path) = &self.stats_file else {
            return;
        };
        if let Err(err) = ruya_fs::write_atomic(path, state.ledger.to_json().as_bytes()) {
            eprintln!("ruya-store: writing {} failed: {err}", path.display());
        }
    }

    /// Trims the table and writes it down. A failing write is logged: the job still runs, only
    /// its trace after a restart is lost.
    fn changed_jobs(&self, state: &mut State) {
        jobs::trim(&mut state.jobs);
        let Some(table) = &self.jobs_file else {
            return;
        };
        if let Err(err) = table.save(state.queue.counter(), &state.jobs) {
            eprintln!(
                "ruya-store: writing {} failed: {err}",
                table.path().display()
            );
        }
    }

    /// The commit Flatpak has deployed for `app`; `None` when it is not installed, its commit is
    /// not known, or Flatpak cannot be read.
    fn deployed_commit(&self, app: &str) -> Option<String> {
        let installed = self.flatpak.installed().ok()?;
        installed
            .into_iter()
            .find(|a| a.id == app)
            .map(|a| a.commit)
            .filter(|c| !c.is_empty())
    }

    /// Runs the first queued job until its transaction stops (blocking) unless one is already
    /// running, sending its events in order. A paused job gives the queue back; a finished one
    /// sends `JobFinished`. Returns whether a job ran.
    pub fn run_next(&self, emit: &mut dyn FnMut(Event)) -> bool {
        let now = self.clock.unix();
        let (job, approved, cancel) = {
            let mut state = self.state();
            let Some(job) = state.queue.take_next() else {
                return false;
            };
            let cancel = Cancel::new();
            let (before, reached, approved) = match state.jobs.iter_mut().find(|j| j.id == job.id) {
                Some(info) => {
                    info.state = JobState::Running;
                    info.phase = job.op.phase();
                    if info.started == 0 {
                        info.started = now;
                    }
                    (info.bytes_done, info.percent, info.approved.clone())
                }
                None => (0, 0, Vec::new()),
            };
            state.run = Some(RunCtl {
                id: job.id.clone(),
                cancel: cancel.clone(),
                stop: None,
                rate: Rate::default(),
                bytes_before: before,
                counted: before,
                monotone: Monotone::from_reached(reached),
                last_sent: None,
            });
            let mut changed = renumber(&mut state);
            changed.insert(0, job.id.clone());
            self.changed_jobs(&mut state);
            send_jobs(&state, &changed, emit);
            (job, approved, cancel)
        };

        let kind = JobKind::of(&job.op);
        // An update or a rollback shows in the installation only as another deployed commit: the
        // one before the run is what a cancel that came late is compared with.
        let commit_before = match kind {
            JobKind::Update | JobKind::Rollback => self.deployed_commit(job.op.app()),
            JobKind::Install | JobKind::Remove => None,
        };
        // The version there until the deploy is over: its private folders stay until then.
        let running = match kind {
            JobKind::Update | JobKind::Rollback => self
                .flatpak
                .installed_metadata(job.op.app())
                .unwrap_or_default(),
            JobKind::Install | JobKind::Remove => String::new(),
        };
        // No lock is held while Flatpak runs: the ready hook takes the override lock itself.
        let result = self.flatpak.run(
            &job.op,
            &cancel,
            &mut |p| self.note_progress(&job.id, p),
            &mut |deploy| self.floor_before_deploy(&job.op, &approved, deploy, &running),
        );
        // The network may have gone first. The job stays the running one, which holds the queue: at the next start
        // `recover` finds what the end of the service would have left a moment later.
        if let Err(err) = &result {
            if err.may_be_cut_off() && (self.going_down)() {
                eprintln!(
                    "ruya-store: {} was cut off, the system is going down: {}",
                    job.id,
                    err.detail()
                );
                return false;
            }
        }
        // `None`: the transaction stopped before Flatpak did the job; whether that is a pause or a
        // cancel is decided under the final lock, since a CancelJob may still come in meanwhile.
        let done = match &result {
            Ok(()) => Some(JobStatus::Ok),
            // What Flatpak left decides, read back as after a restart: a deploy that happened
            // before the cancel took effect is a finished job.
            Err(FlatpakError::Cancelled) => {
                let installed = self.flatpak.installed().ok();
                let before = commit_before.as_deref();
                done_in_flatpak(kind, job.op.app(), installed.as_deref(), before)
                    .then_some(JobStatus::Ok)
            }
            Err(err) => {
                eprintln!(
                    "ruya-store: {} failed ({}): {}",
                    job.id,
                    err.job_status().as_str(),
                    err.detail()
                );
                Some(err.job_status())
            }
        };
        // The failure the job's record names, in Flatpak's words (RUY-1316); not a cancel.
        let failure = match &result {
            Err(FlatpakError::Cancelled) | Ok(()) => None,
            Err(err) => Some(err),
        };
        match &job.op {
            Operation::Uninstall { id, .. } => {
                if done == Some(JobStatus::Ok) {
                    self.drop_override(id);
                }
            }
            Operation::Install { id, .. }
            | Operation::Update { id }
            | Operation::Rollback { id, .. } => {
                let _held = self.overrides_held();
                self.state().next = None;
                self.settle_floor(id);
            }
        }

        // Free the app before the catalogue is rebuilt, so a client reacting to the signals can
        // queue the next job for it at once. The job's last record is sent under the lock (the
        // events go to an unbounded channel), as every other state change is: a ResumeJob right
        // after a pause can then never be overtaken by the "paused" record.
        let now = self.clock.unix();
        let ending = {
            let mut state = self.state();
            let run = state.run.take();
            let counted = run.as_ref().map_or(0, |r| r.counted);
            // The last stop asked for counts: a CancelJob after a PauseJob makes it a cancel.
            let ending = match (done, run.and_then(|r| r.stop)) {
                (Some(status), _) => Ending::Finished(status),
                (None, Some(Stop::Pause)) => Ending::Paused,
                (None, _) => Ending::Finished(JobStatus::Cancelled),
            };
            let boot = self.boot.clone();
            let mut fetched = 0;
            match ending {
                Ending::Paused => state.queue.park(&job.id),
                Ending::Finished(_) => state.queue.finish(&job.id),
            }
            if let Some(info) = state.jobs.iter_mut().find(|j| j.id == job.id) {
                fetched = info.bytes_done.saturating_sub(counted);
                match ending {
                    Ending::Paused => {
                        info.state = JobState::Paused;
                        info.rate_bps = 0;
                        info.eta_s = 0;
                        info.boot = boot;
                    }
                    Ending::Finished(status) => match failure {
                        Some(err) => info.fail(err, now),
                        None => info.finish(status, now),
                    },
                }
            }
            // A cancelled job is a finished job that did not fail.
            let finished = match ending {
                Ending::Paused => None,
                Ending::Finished(status) => {
                    Some(!matches!(status, JobStatus::Ok | JobStatus::Cancelled))
                }
            };
            self.count(&mut state, fetched, finished);
            self.changed_jobs(&mut state);
            self.write_ledger(&mut state, None);
            send_jobs(&state, std::slice::from_ref(&job.id), emit);
            ending
        };
        // A finished job is final: nothing can follow its record, so the catalogue is read (and
        // InstalledChanged sent before JobFinished) without the lock.
        if let Ending::Finished(JobStatus::Ok) = ending {
            match self.refresh() {
                Ok(true) => emit(Event::InstalledChanged),
                Ok(false) => {}
                Err(err) => eprintln!("ruya-store: reading Flatpak failed: {err}"),
            }
        }
        if let Operation::Update { id } = &job.op {
            self.withdraw_refused(id, emit);
        }
        if let Ending::Finished(status) = ending {
            emit(Event::Finished {
                job: job.id,
                status,
            });
        }
        true
    }
}

/// The bytes a job still has to fetch: the share of its total its percent has not reached (the
/// percent is weighted by download size, `flatpak::Tally`); 0 when the total is unknown.
fn bytes_left(total: u64, percent: u32) -> u64 {
    let left = u128::from(total) * u128::from(100 - percent.min(100)) / 100;
    u64::try_from(left).unwrap_or(u64::MAX)
}

/// Whether Flatpak shows the result of a job of this kind for `app`: an install whose app is
/// installed, a remove whose app is gone, an update or a rollback whose app now runs another
/// commit than `commit_before` (the one deployed when the job started; without it, as after a
/// restart, nothing is assumed). Nothing either when Flatpak could not be read. The one rule of
/// `recover` and of a cancel that came late.
fn done_in_flatpak(
    kind: JobKind,
    app: &str,
    installed: Option<&[InstalledApp]>,
    commit_before: Option<&str>,
) -> bool {
    let Some(installed) = installed else {
        return false;
    };
    let now = installed.iter().find(|a| a.id == app);
    match kind {
        JobKind::Install => now.is_some(),
        JobKind::Remove => now.is_none(),
        JobKind::Update | JobKind::Rollback => match (now, commit_before) {
            (Some(now), Some(before)) => !now.commit.is_empty() && now.commit != before,
            _ => false,
        },
    }
}

/// Sets every active job's `position` from the queue; returns the ids whose position changed.
fn renumber(state: &mut State) -> Vec<String> {
    let State { queue, jobs, .. } = state;
    let mut changed = Vec::new();
    for job in jobs.iter_mut().filter(|j| j.is_active()) {
        let position = queue.position(&job.id);
        if job.position != position {
            job.position = position;
            changed.push(job.id.clone());
        }
    }
    changed
}

/// `JobChanged` for each of these jobs, in this order (each once).
fn send_jobs(state: &State, ids: &[String], emit: &mut dyn FnMut(Event)) {
    let mut sent: Vec<&str> = Vec::new();
    for id in ids {
        if sent.contains(&id.as_str()) {
            continue;
        }
        sent.push(id);
        if let Some(job) = state.jobs.iter().find(|j| j.id == *id) {
            emit(Event::JobChanged(Box::new(job.clone())));
        }
    }
}

/// The override of the app `id` in Flatpak's overrides directory `dir`, as its file holds it; ""
/// without one. The caller has checked `id` (`valid_app_id`).
pub(crate) fn read_override(dir: &Path, id: &str) -> Result<String, String> {
    let file = dir.join(id);
    match std::fs::read_to_string(&file) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
        read => read.map_err(|e| format!("{}: {e}", file.display())),
    }
}

/// Every app's override keyfile in Flatpak's overrides directory, by app id (`Flatpak::overrides`):
/// the files `flatpak_cli::write_override` (`ruya_fs::write_atomic_readable`) and `flatpak
/// override` write, read whole. No directory is no override. A name that is not an app id is not
/// an override. The `<id>.tmp` a cut write leaves is read under its own name, never as `<id>`'s
/// override (no app of that name is installed; the next write of `<id>` removes it). A file
/// that cannot be read is left out and logged: one broken file does not hide the others. Only
/// the Linux `flatpak_cli` calls it; it lives here so the Windows tests run it.
#[cfg_attr(not(target_os = "linux"), allow(dead_code))]
pub(crate) fn read_overrides(dir: &Path) -> Result<BTreeMap<String, String>, String> {
    let entries = match std::fs::read_dir(dir) {
        Ok(entries) => entries,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(BTreeMap::new()),
        Err(e) => return Err(format!("{}: {e}", dir.display())),
    };
    let mut found = BTreeMap::new();
    for entry in entries.flatten() {
        let Some(id) = entry.file_name().to_str().map(str::to_owned) else {
            continue;
        };
        if !valid_app_id(&id) {
            continue;
        }
        match read_override(dir, &id) {
            Ok(keyfile) => {
                found.insert(id, keyfile);
            }
            Err(e) => eprintln!("ruya-store: the override of {id} cannot be read: {e}"),
        }
    }
    Ok(found)
}

/// `https://` or `file://`; nothing that could be read as an option or a different scheme.
fn valid_remote_url(url: &str) -> bool {
    (url.starts_with("https://") || url.starts_with("file:///"))
        && url.len() <= 2048
        && !url.chars().any(|c| c.is_control() || c.is_whitespace())
}

/// The record of `id` from its AppStream component (`None`: no remote describes it). Its
/// `systems` are the component's `x-ruya-systems` through the one validator,
/// `Systems::declared`; none without a systems file.
fn app_from(
    id: &str,
    component: Option<&Component>,
    api_level: u32,
    systems: Option<&Systems>,
) -> App {
    match component {
        Some(c) => App {
            id: id.to_owned(),
            name: if c.name.is_empty() {
                fallback_name(id)
            } else {
                c.name.clone()
            },
            summary: c.summary.clone(),
            description: c.description.clone(),
            developer: c.developer.clone(),
            controller: c.controller.clone(),
            age_rating: c.age_rating.clone(),
            min_api_level: c.min_api_level,
            compatible: c.min_api_level <= api_level,
            icon: c.icon.clone(),
            tile: c.tile.clone(),
            hero: c.hero.clone(),
            version: c.version.clone(),
            release_date: c.release_date,
            release_notes: c.release_notes.clone(),
            license: c.license.clone(),
            categories: c.categories.clone(),
            systems: systems.map_or_else(Vec::new, |s| s.declared(&c.systems)),
            screenshots: c.screenshots.clone(),
            ..App::default()
        },
        None => App {
            id: id.to_owned(),
            name: fallback_name(id),
            controller: "none".to_owned(),
            compatible: true,
            ..App::default()
        },
    }
}

/// An installed app no remote offers: the record the catalogue lists it with (the installed
/// flags are set by the caller's pass over the whole catalogue).
fn unoffered_app(installed: &InstalledApp, api_level: u32) -> App {
    let mut app = app_from(installed.id.as_str(), None, api_level, None);
    app.remote = installed.remote.clone();
    app.source = trust_of(&installed.remote).to_owned();
    app.installed_size = installed.installed_size;
    app
}

/// What `flatpak list` says of an installed app: the installed flag, its size, version and origin
/// (`rebuild` and `sync_installed` both apply it, so the origin is never older than the flag).
/// The app comes with the update flag of the remote's list; a refused update is taken out of the
/// offer, but the installed version is then still not the newest one.
fn mark_installed(app: &mut App, installed: &InstalledApp, refused: &RefusedUpdates) {
    let refused = refused.contains(&app.id);
    let newer = app.update_available || refused;
    app.update_available &= !refused;
    app.installed = true;
    app.installed_size = app.installed_size.max(installed.installed_size);
    app.origin = installed.remote.clone();
    set_installed_version(app, &installed.version, newer);
}

/// What flatpak says is installed; an app with no update is at the catalogue's newest release
/// when flatpak names no version.
fn set_installed_version(app: &mut App, flatpak_version: &str, newer: bool) {
    app.installed_version = if !flatpak_version.is_empty() {
        flatpak_version.to_owned()
    } else if !newer {
        app.version.clone()
    } else {
        String::new()
    };
}

/// "org.example.TurboRacer" -> "TurboRacer" for an app AppStream does not describe.
fn fallback_name(id: &str) -> String {
    id.rsplit('.').next().unwrap_or(id).to_owned()
}

/// Records what the clients are told about the installed apps now; whether it differs from what they
/// were told last (`InstalledChanged` is due).
fn announce_installed(state: &mut State) -> bool {
    let now = owned_signature(&state.catalogue);
    let changed = state.announced != now;
    state.announced = now;
    changed
}

/// What `InstalledChanged` is about: which apps are installed and which have an update.
fn owned_signature(catalogue: &[App]) -> Vec<(String, bool)> {
    let mut sig: Vec<_> = catalogue
        .iter()
        .filter(|a| a.installed)
        .map(|a| (a.id.clone(), a.update_available))
        .collect();
    sig.sort_unstable();
    sig
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::flatpak::FakeFlatpak;
    use crate::jobs::JobInfo;

    const XML: &str = r#"<components origin="ruyaos">
      <component type="desktop-application"><id>org.ruya.Racer.desktop</id><name>Turbo Racer</name>
        <summary>Drive fast</summary></component>
      <component type="desktop-application"><id>org.ruya.Puzzle</id><name>Block Puzzle</name>
        <summary>Fit the blocks</summary></component>
    </components>"#;

    /// An admin asks, who was shown every high-risk permission.
    fn admin() -> Option<&'static [String]> {
        static ALL: OnceLock<Vec<String>> = OnceLock::new();
        Some(ALL.get_or_init(|| HIGH_RISK.map(str::to_owned).to_vec()))
    }

    const ANY: SearchOptions = SearchOptions {
        gamepad_only: false,
        limit: 0,
    };

    fn fake() -> FakeFlatpak {
        FakeFlatpak::default()
            .with_remote("ruyaos", "RuyaOS", true)
            .with_remote("flathub", "Flathub", true)
            .with_app("ruyaos", "org.ruya.Racer", 5_000_000)
            .with_app("ruyaos", "org.ruya.Puzzle", 2_000_000)
            .with_app("flathub", "org.other.Tool", 1_000)
            .with_appstream("ruyaos", XML)
            .with_metadata(
                "org.ruya.Racer",
                "[Context]\nshared=network;\nsockets=pulseaudio;\n",
            )
    }

    fn store(f: FakeFlatpak) -> Store<FakeFlatpak> {
        let s = Store::new(f);
        s.refresh().unwrap();
        s
    }

    fn drain(s: &Store<FakeFlatpak>) -> Vec<Event> {
        let mut events = Vec::new();
        while s.run_next(&mut |e| events.push(e)) {}
        events
    }

    #[test]
    fn the_catalogue_joins_remotes_appstream_and_permissions() {
        let s = store(fake());
        let all = s.search("", &ANY);
        let names: Vec<_> = all.iter().map(|a| a.name.as_str()).collect();
        assert_eq!(
            names,
            ["Block Puzzle", "Tool", "Turbo Racer"],
            "sorted, id tail for unknown"
        );
        assert!(
            s.search("racer", &ANY)[0].permissions.is_empty(),
            "not read yet"
        );
        let racer = s.get_app("org.ruya.Racer").1;
        assert_eq!(racer.summary, "Drive fast");
        assert_eq!(racer.source, "official");
        assert_eq!(racer.installed_size, 5_000_000);
        assert_eq!(racer.permissions, ["network", "audio"]);
        assert_eq!(
            s.search("racer", &ANY)[0].permissions,
            ["network", "audio"],
            "kept after GetApp"
        );
        s.refresh().unwrap();
        assert_eq!(
            s.search("racer", &ANY)[0].permissions,
            ["network", "audio"],
            "and across a refresh"
        );
        assert_eq!(s.get_app("org.other.Tool").1.source, "community");
        assert_eq!(s.get_app("org.nope.Missing").0, Status::UnknownApp);
    }

    #[test]
    fn search_matches_name_summary_and_id() {
        let s = store(fake());
        assert_eq!(s.search("racer", &ANY).len(), 1);
        assert_eq!(s.search("FIT THE", &ANY).len(), 1);
        assert_eq!(s.search("org.other", &ANY).len(), 1);
        assert!(s.search("zzz", &ANY).is_empty());
    }

    #[test]
    fn install_runs_a_job_and_reports_in_order() {
        let s = store(fake());
        let (status, job) = s.install("org.ruya.Racer", admin(), &mut |_| {});
        assert_eq!((status, job.as_str()), (Status::Ok, "job-1"));
        assert_eq!(
            s.install("org.ruya.Racer", admin(), &mut |_| {}).0,
            Status::Busy
        );
        let events = drain(&s);
        let last_three = &events[events.len() - 3..];
        assert_eq!(last_three[1], Event::InstalledChanged, "before JobFinished");
        assert_eq!(
            last_three[2],
            Event::Finished {
                job: "job-1".into(),
                status: JobStatus::Ok
            }
        );
        let changed = |e: &Event| match e {
            Event::JobChanged(job) => Some((job.state, job.percent)),
            _ => None,
        };
        assert_eq!(
            changed(&events[0]),
            Some((JobState::Running, 0)),
            "it starts"
        );
        assert_eq!(
            changed(&last_three[0]),
            Some((JobState::Finished, 100)),
            "its record ends finished, sent with the change (under the lock), then the catalogue"
        );
        assert!(s.get_app("org.ruya.Racer").1.installed);
        assert_eq!(s.list_installed(&mut |_| {}).len(), 1);
        assert_eq!(
            s.install("org.ruya.Racer", admin(), &mut |_| {}).0,
            Status::AlreadyInstalled
        );
    }

    #[test]
    fn an_app_removed_outside_the_store_can_be_installed_again() {
        let s = store(fake());
        s.install("org.ruya.Racer", admin(), &mut |_| {});
        drain(&s);
        assert_eq!(
            s.install("org.ruya.Racer", admin(), &mut |_| {}).0,
            Status::AlreadyInstalled
        );
        // `flatpak uninstall` by hand: the Store is not told.
        s.flatpak.remove_installed("org.ruya.Racer");
        assert!(
            s.list_installed(&mut |_| {}).is_empty(),
            "the installed list follows Flatpak"
        );
        let (status, job) = s.install("org.ruya.Racer", admin(), &mut |_| {});
        assert_eq!((status, job.is_empty()), (Status::Ok, false));
        drain(&s);
        assert_eq!(s.list_installed(&mut |_| {}).len(), 1);
        // And the other way round: removed outside, Uninstall says so.
        s.flatpak.remove_installed("org.ruya.Racer");
        assert_eq!(
            s.uninstall("org.ruya.Racer", false, &mut |_| {}).0,
            Status::NotInstalled
        );
    }

    #[test]
    fn install_is_accepted_after_an_outside_removal_even_without_a_list_call() {
        let s = store(fake().with_installed("ruyaos", "org.ruya.Racer", 5_000_000));
        assert!(s.get_app("org.ruya.Racer").1.installed);
        s.flatpak.remove_installed("org.ruya.Racer");
        assert_eq!(
            s.install("org.ruya.Racer", admin(), &mut |_| {}).0,
            Status::Ok
        );
    }

    #[test]
    fn a_job_that_ends_during_a_query_is_announced_once() {
        let s = store(fake());
        // The job's `flatpak install` has returned; its refresh has not run yet.
        s.flatpak
            .run(
                &Operation::Install {
                    id: "org.ruya.Racer".into(),
                    remote: "ruyaos".into(),
                    branch: "stable".into(),
                },
                &Cancel::default(),
                &mut |_| {},
                &mut |_| Ok(()),
            )
            .unwrap();
        // A query in that window corrects the catalogue and tells the clients ...
        let mut events = Vec::new();
        assert_eq!(s.list_installed(&mut |e| events.push(e)).len(), 1);
        assert_eq!(events, [Event::InstalledChanged]);
        // ... so the job's refresh has nothing left to announce: once, not twice.
        assert_eq!(s.refresh(), Ok(false));
    }

    #[test]
    fn a_correction_after_an_outside_removal_is_announced_exactly_once() {
        let s = store(fake().with_installed("ruyaos", "org.ruya.Racer", 5_000_000));
        let mut events = Vec::new();
        // Nothing changed: nothing to tell.
        assert_eq!(s.list_installed(&mut |e| events.push(e)).len(), 1);
        assert!(events.is_empty());
        // `flatpak uninstall` by hand: the first call that looks corrects and announces ...
        s.flatpak.remove_installed("org.ruya.Racer");
        assert!(s.list_installed(&mut |e| events.push(e)).is_empty());
        assert_eq!(events, [Event::InstalledChanged]);
        // ... the next one finds nothing to correct, and neither does the next refresh.
        assert!(s.list_installed(&mut |e| events.push(e)).is_empty());
        assert_eq!(events.len(), 1);
        assert_eq!(s.refresh(), Ok(false));
    }

    #[test]
    fn every_call_that_reads_the_installed_set_announces_its_correction() {
        fn announces<R>(
            call: impl FnOnce(&Store<FakeFlatpak>, &mut dyn FnMut(Event)) -> R,
        ) -> Vec<Event> {
            let s = store(fake().with_installed("ruyaos", "org.ruya.Racer", 5_000_000));
            s.flatpak.remove_installed("org.ruya.Racer");
            let mut events = Vec::new();
            call(&s, &mut |e| events.push(e));
            // A job that was queued is announced too (JobChanged): not what this is about.
            events.retain(|e| !matches!(e, Event::JobChanged(_)));
            events
        }
        let once = [Event::InstalledChanged];
        assert_eq!(
            announces(|s, e| s.install("org.ruya.Racer", admin(), e)),
            once
        );
        assert_eq!(
            announces(|s, e| s.uninstall("org.ruya.Racer", false, e)),
            once
        );
        assert_eq!(
            announces(|s, e| s.update("org.ruya.Racer", admin(), e)),
            once
        );
        assert_eq!(
            announces(|s, e| s.rollback("org.ruya.Racer", "abcdef123456", true, e)),
            once
        );
    }

    #[test]
    fn a_failing_flatpak_list_keeps_the_installed_flags() {
        let s = store(fake().with_installed("ruyaos", "org.ruya.Racer", 5_000_000));
        s.flatpak.set_installed_fails(true);
        assert_eq!(s.list_installed(&mut |_| {}).len(), 1);
        assert_eq!(
            s.install("org.ruya.Racer", admin(), &mut |_| {}).0,
            Status::AlreadyInstalled
        );
        s.flatpak.set_installed_fails(false);
        s.flatpak.remove_installed("org.ruya.Racer");
        assert_eq!(
            s.install("org.ruya.Racer", admin(), &mut |_| {}).0,
            Status::Ok
        );
    }

    #[test]
    fn a_list_read_overtaken_by_a_refresh_is_dropped() {
        let s = std::sync::Arc::new(store(fake().with_installed(
            "ruyaos",
            "org.ruya.Racer",
            5_000_000,
        )));
        assert!(s.get_app("org.ruya.Racer").1.installed);
        // While `flatpak list` runs (it has already answered "installed"), the app is removed
        // and a job's refresh rebuilds the catalogue. The older read must not undo that.
        let later = std::sync::Arc::downgrade(&s);
        s.flatpak.after_next_installed(move || {
            let s = later.upgrade().unwrap();
            s.flatpak.remove_installed("org.ruya.Racer");
            s.refresh().unwrap();
        });
        assert!(s.list_installed(&mut |_| {}).is_empty());
        assert!(!s.get_app("org.ruya.Racer").1.installed);
    }

    #[test]
    fn a_slow_list_read_does_not_undo_a_newer_one() {
        let s = std::sync::Arc::new(store(fake().with_installed(
            "ruyaos",
            "org.ruya.Racer",
            5_000_000,
        )));
        assert!(s.get_app("org.ruya.Racer").1.installed);
        // The first read is slow: it has already answered "installed" when the app is removed
        // and a second, fast read (started later) corrects the catalogue. The first read
        // finishing afterwards must not mark the app installed again.
        let later = std::sync::Arc::downgrade(&s);
        s.flatpak.after_next_installed(move || {
            let s = later.upgrade().unwrap();
            s.flatpak.remove_installed("org.ruya.Racer");
            let mut events = Vec::new();
            s.sync_and_announce(&mut |e| events.push(e));
            assert_eq!(
                events,
                [Event::InstalledChanged],
                "the newer read announces"
            );
        });
        let mut events = Vec::new();
        assert!(s.list_installed(&mut |e| events.push(e)).is_empty());
        assert!(events.is_empty(), "the stale read says nothing");
        assert!(!s.get_app("org.ruya.Racer").1.installed);
        // The ticket does not block later reads.
        s.flatpak
            .add_installed("ruyaos", "org.ruya.Racer", 5_000_000);
        assert_eq!(s.list_installed(&mut |_| {}).len(), 1);
    }

    #[test]
    fn an_app_installed_outside_the_store_is_listed_once_with_the_correction_announced() {
        // RUY-854: Flatpak decides what is installed. `ruya-play` installs a `.play` app while the
        // service runs, an admin may run `flatpak install`: the app is in the next list, as it is
        // in the one the start-up refresh reads, and the clients are told once.
        let s = store(fake());
        s.flatpak
            .add_installed("elsewhere", "org.foreign.Gadget", 1_000);
        let mut events = Vec::new();
        let listed = s.list_installed(&mut |e| events.push(e));
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].id, "org.foreign.Gadget");
        assert_eq!(listed[0].name, "Gadget");
        assert_eq!(listed[0].remote, "elsewhere");
        assert_eq!(listed[0].source, "developer");
        assert_eq!(listed[0].installed_size, 1_000);
        assert!(listed[0].installed);
        assert_eq!(events, [Event::InstalledChanged]);
        events.clear();
        assert_eq!(s.list_installed(&mut |e| events.push(e)).len(), 1);
        assert!(events.is_empty(), "announced exactly once");
        assert_eq!(s.get_app("org.foreign.Gadget").0, Status::Ok);
        // The catalogue keeps its order (by name) with the newcomer in it.
        let names: Vec<_> = s.search("", &ANY).into_iter().map(|a| a.name).collect();
        assert_eq!(names, ["Block Puzzle", "Gadget", "Tool", "Turbo Racer"]);
    }

    #[test]
    fn progress_and_bytes_never_decrease_whatever_flatpak_reports() {
        let f = fake().with_transfer(
            1000,
            &[
                (10, 100),
                (60, 600),
                (30, 300),
                (60, 650),
                (100, 900),
                (90, 800),
            ],
        );
        let s = Arc::new(store(f));
        s.install("org.ruya.Racer", admin(), &mut |_| {});
        let seen = tick_at_steps(&s, 6);
        drain(&s);
        let mut numbers: Vec<(u32, u64)> = seen
            .lock()
            .unwrap()
            .iter()
            .map(|j| (j.percent, j.bytes_done))
            .collect();
        // A record is sent again when only its rate moved: the numbers repeat, never go back.
        numbers.dedup();
        assert_eq!(
            numbers,
            [(10, 100), (60, 600), (60, 650), (100, 900)],
            "a step back is never reported"
        );
    }

    #[test]
    fn jobs_run_one_at_a_time_in_order() {
        let s = store(fake());
        let (_, a) = s.install("org.ruya.Racer", admin(), &mut |_| {});
        let (_, b) = s.install("org.ruya.Puzzle", admin(), &mut |_| {});
        let finished: Vec<_> = drain(&s)
            .into_iter()
            .filter_map(|e| match e {
                Event::Finished { job, .. } => Some(job),
                _ => None,
            })
            .collect();
        assert_eq!(finished, [a, b]);
    }

    #[test]
    fn each_failure_is_its_job_status_and_leaves_the_app_alone() {
        for (error, want) in [
            (
                FlatpakError::Network("Unable to connect".into()),
                JobStatus::Network,
            ),
            (
                FlatpakError::Signature("GPG verification".into()),
                JobStatus::Signature,
            ),
            (
                FlatpakError::MissingRuntime("runtime not found".into()),
                JobStatus::MissingRuntime,
            ),
            (
                FlatpakError::DiskFull("no space".into()),
                JobStatus::DiskFull,
            ),
            (
                FlatpakError::Refused(RefusedFor::Folders, "two folders".into()),
                JobStatus::Refused,
            ),
            (FlatpakError::Other("boom".into()), JobStatus::Failed),
            (FlatpakError::Other(" \n".into()), JobStatus::Failed),
        ] {
            let said = error.detail().to_owned();
            let f = fake();
            f.fail_next(error);
            let s = store(f);
            s.install("org.ruya.Racer", admin(), &mut |_| {});
            let events = drain(&s);
            assert_eq!(
                events.last(),
                Some(&Event::Finished {
                    job: "job-1".into(),
                    status: want
                })
            );
            // RUY-1316: a failed job says why, in Flatpak's words.
            let job = &s.list_jobs()[0];
            assert!(!job.detail.is_empty(), "{want:?}");
            assert_eq!(job.detail, said, "{want:?}");
            assert!(!events.contains(&Event::InstalledChanged), "{want:?}");
            assert!(!s.get_app("org.ruya.Racer").1.installed);
            assert_eq!(
                s.install("org.ruya.Racer", admin(), &mut |_| {}).0,
                Status::Ok,
                "free again after {want:?}"
            );
        }
    }

    #[test]
    fn uninstall_update_and_rollback_need_an_installed_app() {
        let s = store(fake());
        assert_eq!(
            s.uninstall("org.ruya.Racer", false, &mut |_| {}).0,
            Status::NotInstalled
        );
        assert_eq!(
            s.update("org.ruya.Racer", admin(), &mut |_| {}).0,
            Status::NotInstalled
        );
        assert_eq!(
            s.rollback("org.ruya.Racer", "abcdef123456", true, &mut |_| {})
                .0,
            Status::NotInstalled
        );
        assert_eq!(
            s.install("org.nope.Missing", admin(), &mut |_| {}).0,
            Status::UnknownApp
        );
        assert_eq!(
            s.install("not an id", admin(), &mut |_| {}).0,
            Status::Invalid
        );
        assert_eq!(
            s.rollback("org.ruya.Racer", "--user", true, &mut |_| {}).0,
            Status::Invalid
        );
    }

    #[test]
    fn a_remove_finds_the_app_on_its_own_branch() {
        // RUY-1316 (image 0.0.110): the remove of a `stable` app looked up `master` and failed with
        // an empty reason. Each app here is on one branch, `master` too: each remove goes through.
        for branch in ["stable", "master", "beta"] {
            let f = fake().with_installed_branch("ruyaos", "org.ruya.Racer", branch);
            let s = store(f);
            assert_eq!(
                s.uninstall("org.ruya.Racer", false, &mut |_| {}).0,
                Status::Ok
            );
            assert_eq!(
                finished(&drain(&s)),
                [("job-1".to_owned(), JobStatus::Ok)],
                "{branch}"
            );
            assert!(!s.get_app("org.ruya.Racer").1.installed, "{branch}");
            assert_eq!(s.list_jobs()[0].detail, "", "{branch}: no failure");
        }
    }

    #[test]
    fn a_remove_flatpak_cannot_do_fails_in_its_words() {
        // Installed on two branches: Flatpak would have to ask which one; the job says so.
        let f = fake()
            .with_installed_branch("ruyaos", "org.ruya.Racer", "stable")
            .with_installed_branch("ruyaos", "org.ruya.Racer", "beta");
        let s = store(f);
        s.uninstall("org.ruya.Racer", false, &mut |_| {});
        assert_eq!(
            finished(&drain(&s)),
            [("job-1".to_owned(), JobStatus::Failed)]
        );
        assert_eq!(
            s.list_jobs()[0].detail,
            "app org.ruya.Racer is installed more than once: \
             app/org.ruya.Racer/x86_64/stable, app/org.ruya.Racer/x86_64/beta"
        );
        assert!(s.get_app("org.ruya.Racer").1.installed, "left as it was");
    }

    #[test]
    fn update_needs_an_update_and_clears_the_flag() {
        let f = fake()
            .with_installed("ruyaos", "org.ruya.Racer", 5_000_000)
            .with_update("org.ruya.Racer");
        let s = store(f);
        assert!(s.get_app("org.ruya.Racer").1.update_available);
        assert_eq!(
            s.update("org.ruya.Puzzle", admin(), &mut |_| {}).0,
            Status::NotInstalled
        );
        let (status, _) = s.update("org.ruya.Racer", admin(), &mut |_| {});
        assert_eq!(status, Status::Ok);
        let events = drain(&s);
        assert!(
            events.contains(&Event::InstalledChanged),
            "the update flag changed"
        );
        assert!(!s.get_app("org.ruya.Racer").1.update_available);
        assert_eq!(
            s.update("org.ruya.Racer", admin(), &mut |_| {}).0,
            Status::NoUpdate
        );
    }

    #[test]
    fn get_app_reports_the_permissions_an_update_adds() {
        let f = fake()
            .with_installed("ruyaos", "org.ruya.Racer", 5_000_000)
            .with_update("org.ruya.Racer")
            .with_metadata(
                "org.ruya.Racer",
                "[Context]\nshared=network;\nsockets=pulseaudio;\ndevices=all;input;\n",
            )
            .with_installed_metadata(
                "org.ruya.Racer",
                "[Context]\nshared=network;\nsockets=pulseaudio;\n",
            );
        let s = store(f);
        let racer = s.get_app("org.ruya.Racer").1;
        assert_eq!(racer.new_permissions, ["all-devices", "gamepad"]);
        assert_eq!(
            racer.permissions,
            ["network", "all-devices", "audio", "gamepad"],
            "the page lists the update's permissions"
        );
    }

    #[test]
    fn get_app_reports_nothing_new_without_an_update_or_a_change() {
        // Installed, no update: nothing is compared.
        let s = store(fake().with_installed("ruyaos", "org.ruya.Racer", 1));
        let racer = s.get_app("org.ruya.Racer").1;
        assert!(racer.new_permissions.is_empty());
        assert_eq!(racer.permissions, ["network", "audio"]);
        // Not installed: no installed version to compare with.
        let s = store(fake());
        assert!(s.get_app("org.ruya.Racer").1.new_permissions.is_empty());
        // An update with the same permissions.
        let s = store(
            fake()
                .with_installed("ruyaos", "org.ruya.Racer", 1)
                .with_update("org.ruya.Racer"),
        );
        assert!(s.get_app("org.ruya.Racer").1.new_permissions.is_empty());
    }

    #[test]
    fn an_unreadable_installed_version_counts_as_having_no_permissions() {
        let f = fake()
            .with_installed("ruyaos", "org.ruya.Racer", 1)
            .with_update("org.ruya.Racer")
            .with_installed_metadata("org.ruya.Racer", "");
        let s = store(f);
        assert_eq!(
            s.get_app("org.ruya.Racer").1.new_permissions,
            ["network", "audio"]
        );
    }

    #[test]
    fn the_update_diff_reads_the_remote_again() {
        let f = fake()
            .with_installed("ruyaos", "org.ruya.Racer", 1)
            .with_update("org.ruya.Racer")
            .with_installed_metadata(
                "org.ruya.Racer",
                "[Context]\nshared=network;\nsockets=pulseaudio;\n",
            );
        let s = store(f);
        // Cached by an earlier call; the remote then publishes a version asking for more.
        assert!(s.get_app("org.ruya.Racer").1.new_permissions.is_empty());
        s.flatpak.set_metadata(
            "org.ruya.Racer",
            "[Context]\nshared=network;\nsockets=pulseaudio;\nfilesystems=host;\n",
        );
        assert_eq!(
            s.get_app("org.ruya.Racer").1.new_permissions,
            ["host-files"]
        );
    }

    #[test]
    fn uninstall_and_rollback_are_queued_with_their_arguments() {
        let f = fake().with_installed("ruyaos", "org.ruya.Racer", 1);
        let s = store(f);
        s.uninstall("org.ruya.Racer", true, &mut |_| {});
        drain(&s);
        assert_eq!(
            s.flatpak.ran(),
            [Operation::Uninstall {
                id: "org.ruya.Racer".into(),
                delete_data: true
            }]
        );
        assert!(s.list_installed(&mut |_| {}).is_empty());
    }

    #[test]
    fn rollback_passes_the_commit() {
        let s = store(fake().with_installed("ruyaos", "org.ruya.Racer", 1));
        assert_eq!(
            s.rollback("org.ruya.Racer", "abcdef123456", true, &mut |_| {})
                .0,
            Status::Ok
        );
        drain(&s);
        assert_eq!(
            s.flatpak.ran(),
            [Operation::Rollback {
                id: "org.ruya.Racer".into(),
                commit: "abcdef123456".into()
            }]
        );
    }

    const FRESH: &str = r#"<components origin="flathub">
      <component type="desktop-application"><id>org.other.Tool</id><name>Other Tool</name>
        <summary>Does things</summary></component>
    </components>"#;

    #[test]
    fn appstream_refresh_gives_names_to_the_remotes_apps() {
        let s = store(
            fake()
                .with_remote("flathub", "Flathub", true)
                .with_fresh_appstream("flathub", FRESH),
        );
        assert_eq!(s.get_app("org.other.Tool").1.name, "Tool");
        assert!(s.read_again(&mut |_| {}));
        let app = s.get_app("org.other.Tool").1;
        assert_eq!(
            (app.name.as_str(), app.summary.as_str()),
            ("Other Tool", "Does things")
        );
        assert_eq!(s.flatpak.appstream_updates(), ["ruyaos", "flathub"]);
    }

    #[test]
    fn appstream_refresh_failure_keeps_the_catalogue() {
        let s = store(
            fake()
                .with_remote("flathub", "Flathub", true)
                .with_fresh_appstream("flathub", FRESH)
                .offline(),
        );
        let before: Vec<_> = s
            .search("", &ANY)
            .into_iter()
            .map(|a| (a.id, a.name))
            .collect();
        assert!(!s.read_again(&mut |_| {}));
        let after: Vec<_> = s
            .search("", &ANY)
            .into_iter()
            .map(|a| (a.id, a.name))
            .collect();
        assert_eq!(before, after);
        assert!(before
            .iter()
            .any(|(id, name)| id == "org.ruya.Racer" && name == "Turbo Racer"));
    }

    #[test]
    fn add_remote_is_for_admins_and_refuses_unsigned() {
        let s = store(fake());
        assert_eq!(
            s.add_remote("beta", "https://example.org/beta.flatpakrepo", false),
            Status::Forbidden
        );
        assert_eq!(
            s.add_remote("-x", "https://example.org/a.flatpakrepo", true),
            Status::Invalid
        );
        assert_eq!(
            s.add_remote("beta", "http://example.org/a.flatpakrepo", true),
            Status::Invalid
        );
        assert_eq!(
            s.add_remote("beta", "https://example.org/a b", true),
            Status::Invalid
        );
        assert_eq!(
            s.add_remote("beta", "https://example.org/unsigned.flatpakrepo", true),
            Status::Invalid
        );
        assert!(s.flatpak.added().is_empty());
        // The reserved name (RUY-1270), with a valid signed URL: refused, nothing added.
        assert_eq!(
            s.add_remote(
                ruya_flatpak::PLAY_REMOTE,
                "https://example.org/beta.flatpakrepo",
                true
            ),
            Status::Invalid
        );
        assert!(s.flatpak.added().is_empty());
        assert_eq!(
            s.add_remote("beta", "https://example.org/beta.flatpakrepo", true),
            Status::Ok
        );
        let names: Vec<_> = s
            .list_remotes()
            .into_iter()
            .map(|(r, t)| (r.name, t))
            .collect();
        assert_eq!(
            names,
            [
                ("ruyaos".to_owned(), "official"),
                ("flathub".to_owned(), "community"),
                ("beta".to_owned(), "developer")
            ]
        );
    }

    #[test]
    fn an_installed_app_no_remote_offers_is_still_listed() {
        let f = FakeFlatpak::default()
            .with_remote("ruyaos", "RuyaOS", true)
            .with_installed("old", "org.gone.Game", 10);
        let s = store(f);
        let gone = s.get_app("org.gone.Game").1;
        assert!(gone.installed);
        assert_eq!(gone.name, "Game");
        assert_eq!(gone.source, "developer");
    }

    const GAMES: &str = r#"<components origin="ruyaos">
      <component type="desktop-application"><id>org.ruya.Racer</id><name>Turbo Racer</name>
        <custom><value key="x-ruya-controller">full</value></custom></component>
      <component type="desktop-application"><id>org.ruya.Puzzle</id><name>Block Puzzle</name>
        <custom><value key="x-ruya-controller">partial</value></custom></component>
      <component type="desktop-application"><id>org.ruya.Editor</id><name>Text Editor</name>
        <custom><value key="x-ruya-controller">none</value></custom></component>
    </components>"#;

    #[test]
    fn search_options_are_parsed() {
        assert_eq!(SearchOptions::parse(None, None), Some(ANY));
        assert_eq!(SearchOptions::parse(Some("any"), Some(0)), Some(ANY));
        assert_eq!(
            SearchOptions::parse(Some("gamepad"), Some(5)),
            Some(SearchOptions {
                gamepad_only: true,
                limit: 5
            })
        );
        assert_eq!(SearchOptions::parse(Some("keyboard"), None), None);
    }

    #[test]
    fn the_controller_filter_keeps_full_and_partial_and_counts_unknown_as_none() {
        let f = FakeFlatpak::default()
            .with_remote("ruyaos", "RuyaOS", true)
            .with_app("ruyaos", "org.ruya.Racer", 1)
            .with_app("ruyaos", "org.ruya.Puzzle", 1)
            .with_app("ruyaos", "org.ruya.Editor", 1)
            .with_app("ruyaos", "org.ruya.NoMetadata", 1)
            .with_appstream("ruyaos", GAMES);
        let s = store(f);
        let gamepad = SearchOptions::parse(Some("gamepad"), None).unwrap();
        let mut ids: Vec<_> = s.search("", &gamepad).into_iter().map(|a| a.id).collect();
        ids.sort();
        assert_eq!(ids, ["org.ruya.Puzzle", "org.ruya.Racer"]);
        assert_eq!(s.search("", &ANY).len(), 4);
        assert_eq!(
            s.search("editor", &gamepad).len(),
            0,
            "the query still applies"
        );
    }

    const LEVELS: &str = r#"<components origin="ruyaos">
      <component type="desktop-application"><id>org.ruya.Racer</id><name>Turbo Racer</name>
        <custom><value key="x-ruya-min-api-level">2</value></custom></component>
      <component type="desktop-application"><id>org.ruya.Puzzle</id><name>Block Puzzle</name>
        <custom><value key="x-ruya-min-api-level">99</value></custom></component>
      <component type="desktop-application"><id>org.ruya.Editor</id><name>Text Editor</name></component>
    </components>"#;

    #[test]
    fn compatible_follows_the_console_level() {
        let build = |level: u32| {
            let f = FakeFlatpak::default()
                .with_remote("ruyaos", "RuyaOS", true)
                .with_app("ruyaos", "org.ruya.Racer", 1)
                .with_app("ruyaos", "org.ruya.Puzzle", 1)
                .with_app("ruyaos", "org.ruya.Editor", 1)
                .with_app("ruyaos", "org.ruya.NoMetadata", 1)
                .with_appstream("ruyaos", LEVELS);
            let s = Store::new(f).with_api_level(level);
            s.refresh().unwrap();
            s
        };
        let compatible = |s: &Store<FakeFlatpak>, id: &str| s.get_app(id).1.compatible;
        let s = build(2);
        assert!(
            compatible(&s, "org.ruya.Racer"),
            "the minimum equals the level"
        );
        assert!(!compatible(&s, "org.ruya.Puzzle"), "99 is above 2");
        assert!(compatible(&s, "org.ruya.Editor"), "no key means 0");
        assert!(compatible(&s, "org.ruya.NoMetadata"), "no metadata at all");
        let s = build(1);
        assert!(!compatible(&s, "org.ruya.Racer"));
        assert!(compatible(&build(99), "org.ruya.Puzzle"));
    }

    #[test]
    fn install_of_an_incompatible_app_is_refused() {
        let f = FakeFlatpak::default()
            .with_remote("ruyaos", "RuyaOS", true)
            .with_app("ruyaos", "org.ruya.Racer", 1)
            .with_app("ruyaos", "org.ruya.Puzzle", 1)
            .with_appstream("ruyaos", LEVELS);
        let s = Store::new(f).with_api_level(2);
        s.refresh().unwrap();
        let (status, job) = s.install("org.ruya.Puzzle", admin(), &mut |_| {});
        assert_eq!(status, Status::Incompatible);
        assert_eq!(status.as_str(), "incompatible");
        assert_eq!(job, "");
        assert!(s.list_jobs().is_empty(), "nothing was queued");
        assert_eq!(
            s.install("org.ruya.Racer", admin(), &mut |_| {}).0,
            Status::Ok,
            "a compatible app installs as before"
        );
    }

    #[test]
    fn update_of_an_incompatible_app_is_refused() {
        let f = FakeFlatpak::default()
            .with_remote("ruyaos", "RuyaOS", true)
            .with_app("ruyaos", "org.ruya.Racer", 1)
            .with_app("ruyaos", "org.ruya.Puzzle", 1)
            .with_installed("ruyaos", "org.ruya.Racer", 1)
            .with_installed("ruyaos", "org.ruya.Puzzle", 1)
            .with_update("org.ruya.Racer")
            .with_update("org.ruya.Puzzle")
            .with_appstream("ruyaos", LEVELS);
        let s = Store::new(f).with_api_level(2);
        s.refresh().unwrap();
        let (status, job) = s.update("org.ruya.Puzzle", admin(), &mut |_| {});
        assert_eq!(status, Status::Incompatible);
        assert_eq!(job, "");
        assert!(s.list_jobs().is_empty(), "nothing was queued");
        assert_eq!(
            s.update("org.ruya.Racer", admin(), &mut |_| {}).0,
            Status::Ok,
            "a compatible update runs as before"
        );
        // Removing an app that no longer fits is not gated.
        assert_eq!(
            s.uninstall("org.ruya.Puzzle", false, &mut |_| {}).0,
            Status::Ok
        );
    }
    #[test]
    fn the_limit_caps_the_result() {
        let s = store(fake());
        let two = SearchOptions::parse(None, Some(2)).unwrap();
        assert_eq!(s.search("", &two).len(), 2);
        assert_eq!(s.search("", &ANY).len(), 3, "0 means no limit");
    }

    #[test]
    fn a_job_sends_installed_changed_and_never_catalog_changed() {
        let s = store(fake());
        s.install("org.ruya.Racer", admin(), &mut |_| {});
        let events = drain(&s);
        assert!(events.contains(&Event::InstalledChanged));
        assert!(!events.contains(&Event::CatalogChanged));
    }

    #[test]
    fn a_read_tells_the_clients_only_what_changed() {
        let s = Store::new(fake().with_installed("ruyaos", "org.ruya.Racer", 1));
        let mut events = Vec::new();
        s.start(&mut |e| events.push(e));
        assert_eq!(events, [Event::InstalledChanged, Event::CatalogChanged]);
        // The remotes are read for the first time: their lists are news, the installed set is not.
        events.clear();
        assert!(s.read_again(&mut |e| events.push(e)));
        assert_eq!(events, [Event::CatalogChanged]);
        events.clear();
        assert!(s.read_again(&mut |e| events.push(e)));
        assert_eq!(events, [], "the remotes say what they said");
    }

    // ---- The catalogue without a network (RUY-2312) ----

    const TOOL: &str = "org.other.Tool";

    /// (id, name, branch, download size) of the whole catalogue.
    fn listed(s: &Store<FakeFlatpak>) -> Vec<(String, String, String, u64)> {
        let apps = s.search("", &ANY).into_iter();
        apps.map(|a| (a.id, a.name, a.branch, a.download_size))
            .collect()
    }

    /// A console that has read its remotes and starts again without a network has the same catalogue:
    /// names, sizes, installed apps and their updates.
    #[test]
    fn a_start_without_the_network_has_the_catalogue_of_the_last_good_read() {
        let dir = tempfile::tempdir().unwrap();
        let jobs = dir.path().join("jobs");
        let console = || {
            fake()
                .with_download_size(PUZZLE, 700)
                .with_installed("ruyaos", RACER, 1)
                .with_update(RACER)
        };
        let before = Store::with_jobs_file(console(), jobs.clone());
        before.start(&mut none);
        assert!(before.read_again(&mut none));
        let known = listed(&before);
        assert_eq!(known.len(), 3);

        let s = Store::with_jobs_file(console().offline(), jobs);
        let mut events = Vec::new();
        s.start(&mut |e| events.push(e));
        assert_eq!(s.flatpak.catalogue_reads().0, 0, "no remote was asked");
        assert_eq!(events, [Event::InstalledChanged, Event::CatalogChanged]);
        assert_eq!(listed(&s), known);
        assert!(!s.read_again(&mut none));
        assert_eq!(listed(&s), known);
        let racer = s.get_app(RACER).1;
        assert!(racer.installed && racer.update_available);
        // A ref that is known may be asked for: the job says what comes of it.
        assert_eq!(s.install(PUZZLE, admin(), &mut none).0, Status::Ok);
    }

    /// A damaged record of the last read costs what only the remotes know, and the next read heals it.
    #[test]
    fn a_damaged_last_read_leaves_what_the_disk_says() {
        let dir = tempfile::tempdir().unwrap();
        let jobs = dir.path().join("jobs");
        Store::with_jobs_file(fake(), jobs.clone()).read_again(&mut none);
        std::fs::write(
            dir.path().join(crate::last_read::LAST_READ_FILE),
            "{\"format\":1",
        )
        .unwrap();
        let s = Store::with_jobs_file(fake().offline(), jobs.clone());
        s.start(&mut none);
        let puzzle = s.get_app(PUZZLE).1;
        assert_eq!(
            (puzzle.name.as_str(), puzzle.branch.as_str()),
            ("Block Puzzle", "")
        );
        s.flatpak.set_online(true);
        assert!(s.read_again(&mut none));
        let again = Store::with_jobs_file(fake().offline(), jobs);
        again.start(&mut none);
        assert_eq!(listed(&again), listed(&s));
    }

    /// Before the first good read AppStream alone says what there is: enough to show, not to install.
    #[test]
    fn a_remote_that_was_never_read_shows_what_its_appstream_describes() {
        let s = Store::new(fake().with_installed("ruyaos", RACER, 1).offline());
        s.start(&mut none);
        assert!(!s.read_again(&mut none));
        let (status, puzzle) = s.get_app(PUZZLE);
        assert_eq!(status, Status::Ok);
        assert_eq!(
            (puzzle.name.as_str(), puzzle.summary.as_str()),
            ("Block Puzzle", "Fit the blocks")
        );
        assert_eq!((puzzle.installed_size, puzzle.download_size), (0, 0));
        assert_eq!(s.install(PUZZLE, admin(), &mut none).0, Status::UnknownApp);
        assert!(!s.run_next(&mut none), "nothing is queued");
        let racer = s.get_app(RACER).1;
        assert!(racer.installed);
        assert_eq!(racer.name, "Turbo Racer");

        s.flatpak.set_online(true);
        let mut events = Vec::new();
        assert!(s.read_again(&mut |e| events.push(e)));
        assert_eq!(events, [Event::CatalogChanged]);
        assert_eq!(s.install(PUZZLE, admin(), &mut none).0, Status::Ok);
    }

    #[test]
    fn a_remote_that_cannot_be_read_keeps_its_apps_beside_the_others_news() {
        let s = store(fake());
        s.flatpak.lose_remote("flathub");
        s.flatpak.offer("ruyaos", "org.ruya.New", 1);
        s.flatpak.offer("flathub", "org.other.New", 1);
        assert!(!s.read_again(&mut none));
        assert_eq!(s.get_app(TOOL).0, Status::Ok);
        assert_eq!(s.get_app("org.ruya.New").0, Status::Ok);
        assert_eq!(s.get_app("org.other.New").0, Status::UnknownApp);
        s.flatpak.set_online(true);
        assert!(s.read_again(&mut none));
        assert_eq!(s.get_app("org.other.New").0, Status::Ok);
    }

    /// A known update stays while the remotes are away, and goes when the app is another version.
    #[test]
    fn an_update_is_known_for_the_commit_it_was_read_for() {
        let s = store(
            fake()
                .with_installed("ruyaos", RACER, 1)
                .with_update(RACER)
                .with_installed("ruyaos", PUZZLE, 1)
                .with_update(PUZZLE),
        );
        s.flatpak.set_online(false);
        assert_eq!(s.refresh(), Ok(false), "no update is gone");
        // The network goes right after the update went through.
        let job = s.update(RACER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        assert!(!s.get_app(RACER).1.update_available);
        assert!(s.get_app(PUZZLE).1.update_available);
    }

    /// Flathub's AppStream data is 54 MB: it is opened again only when there is news in it.
    #[test]
    fn a_read_without_news_opens_no_appstream_data() {
        let s = store(fake().with_fresh_appstream("flathub", FRESH));
        let opened = |s: &Store<FakeFlatpak>| s.flatpak.catalogue_reads().1;
        let before = opened(&s);
        s.flatpak.set_online(false);
        s.read_again(&mut none);
        let job = s.install(RACER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        assert!(s.get_app(RACER).1.installed);
        assert_eq!(opened(&s), before);
        s.flatpak.set_online(true);
        assert!(s.read_again(&mut none));
        assert_eq!(opened(&s), before + 2, "flathub describes its app now");
        assert_eq!(s.get_app(TOOL).1.name, "Other Tool");
    }

    /// The page asks again when the network is there; "no permissions" would skip the admin's PIN.
    #[test]
    fn permissions_that_could_not_be_read_are_asked_for_again() {
        let s = store(fake());
        assert!(s.get_app(PUZZLE).1.permissions.is_empty());
        s.flatpak
            .set_metadata(PUZZLE, "[Context]\nshared=network;\n");
        assert_eq!(s.get_app(PUZZLE).1.permissions, ["network"]);
    }

    // ---- What needs an admin (03 §4.4, RUY-2315) ----

    const HARMLESS: &str = "[Context]\nshared=network;\n";
    const DEVICES: &str = "[Context]\nshared=network;\ndevices=all;\n";

    fn known(s: &Store<FakeFlatpak>, id: &str) -> (bool, Vec<String>, Vec<String>) {
        let app = s.get_app(id).1;
        (app.permissions_known, app.permissions, app.new_permissions)
    }

    /// Read, none and unreadable are three answers; the page is told when the last one ends, though the
    /// remotes list what they listed.
    #[test]
    fn permissions_nobody_could_read_are_not_none_and_the_page_is_told_when_they_are_known() {
        let asked = Arc::new(Mutex::new(0));
        let count = asked.clone();
        let s = store(
            fake()
                .with_metadata(PUZZLE, "[Context]\n")
                .with_metadata(TOOL, DEVICES),
        )
        .with_on_unread(Box::new(move || *count.lock().unwrap() += 1));
        assert!(!s.search("racer", &ANY)[0].permissions_known, "a list");
        assert_eq!(known(&s, PUZZLE), (true, vec![], vec![]));
        s.flatpak.set_online(false);
        s.read_again(&mut none);
        assert_eq!(known(&s, TOOL), (false, vec![], vec![]));
        assert_eq!(known(&s, RACER), (false, vec![], vec![]));
        assert_eq!(known(&s, TOOL), (false, vec![], vec![]));
        assert_eq!(*asked.lock().unwrap(), 2, "once for each app");
        assert!(known(&s, PUZZLE).0, "read before");

        // Only one remote is back: its app is known now.
        s.flatpak.set_online(true);
        s.flatpak.lose_remote("ruyaos");
        let mut events = Vec::new();
        assert!(!s.read_again(&mut |e| events.push(e)));
        assert_eq!(events, [Event::CatalogChanged]);
        assert!(s.search("tool", &ANY)[0].permissions_known);
        assert_eq!(
            known(&s, TOOL).1,
            ["network", "all-devices"],
            "without asking again"
        );
        events.clear();
        s.read_again(&mut |e| events.push(e));
        assert_eq!(events, [], "told once");
        s.flatpak.set_online(true);
        assert!(s.read_again(&mut |e| events.push(e)));
        assert_eq!(events, [Event::CatalogChanged]);
        assert_eq!(known(&s, RACER).1, ["network", "audio"]);
    }

    /// Offline the installed version's permissions are no answer to what its update asks for.
    #[test]
    fn an_update_nobody_could_read_is_not_one_that_adds_nothing() {
        let s = store(
            fake()
                .with_installed("ruyaos", RACER, 1)
                .with_update(RACER)
                .with_metadata(RACER, DEVICES)
                .with_installed_metadata(RACER, HARMLESS)
                .with_installed("ruyaos", PUZZLE, 1)
                .with_installed_metadata(PUZZLE, HARMLESS),
        );
        let adds = (true, vec!["all-devices".to_owned()]);
        let (is_known, _, new) = known(&s, RACER);
        assert_eq!((is_known, new), adds);
        s.flatpak.set_online(false);
        assert_eq!(known(&s, RACER), (false, vec!["network".into()], vec![]));
        assert_eq!(
            s.update(RACER, None, &mut none).0,
            Status::PermissionsUnknown
        );
        assert_eq!(
            known(&s, PUZZLE),
            (true, vec!["network".into()], vec![]),
            "no update: what is there is what runs"
        );
        s.flatpak.set_online(true);
        s.read_again(&mut none);
        let (is_known, _, new) = known(&s, RACER);
        assert_eq!((is_known, new), adds);
        assert_eq!(s.update(RACER, None, &mut none).0, Status::Forbidden);
        assert!(s.list_jobs().is_empty());
        // An admin's PIN approves what it adds.
        let job = s.update(RACER, Some(&adds.1), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
    }

    /// Metadata Flatpak could start nothing from says as little as no answer.
    #[test]
    fn metadata_that_is_no_keyfile_is_unread_not_none() {
        const BROKEN: &str = "[Context]\nshared=network;\nthis is no key\n";
        let s = store(
            fake()
                .with_metadata(PUZZLE, BROKEN)
                .with_installed("ruyaos", RACER, 1)
                .with_update(RACER)
                .with_metadata(RACER, BROKEN)
                .with_installed_metadata(RACER, HARMLESS),
        );
        assert_eq!(known(&s, PUZZLE), (false, vec![], vec![]));
        assert_eq!(known(&s, RACER), (false, vec!["network".into()], vec![]));
        for (status, _) in [
            s.install(PUZZLE, None, &mut none),
            s.update(RACER, None, &mut none),
        ] {
            assert_eq!(status, Status::PermissionsUnknown);
        }
        // Whoever approves, no version is deployed that nobody can read.
        let job = s.install(PUZZLE, admin(), &mut none);
        let (status, detail) = job_end(&s, job);
        assert_eq!(status, Some(JobStatus::Failed));
        assert!(detail.contains("no valid keyfile"), "{detail}");
        assert!(!s.get_app(PUZZLE).1.installed);
        // The next read asks again, as for a remote that did not answer.
        assert!(s.read_again(&mut none));
        assert!(!known(&s, PUZZLE).0);
        s.flatpak.set_metadata(PUZZLE, DEVICES);
        s.read_again(&mut none);
        assert_eq!(known(&s, PUZZLE).1, ["network", "all-devices"]);
    }

    /// What the installed version may do is no word about the one an install would bring.
    #[test]
    fn the_permissions_of_an_uninstalled_version_are_not_known_any_more() {
        let s = store(
            fake()
                .with_installed("ruyaos", PUZZLE, 1)
                .with_metadata(PUZZLE, DEVICES)
                .with_installed_metadata(PUZZLE, HARMLESS),
        );
        s.flatpak.set_online(false);
        assert_eq!(known(&s, PUZZLE), (true, vec!["network".into()], vec![]));
        let job = s.uninstall(PUZZLE, false, &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        assert!(!s.search("puzzle", &ANY)[0].permissions_known, "the lists");
        assert_eq!(known(&s, PUZZLE), (false, vec![], vec![]));
        s.flatpak.set_online(true);
        s.read_again(&mut none);
        assert_eq!(known(&s, PUZZLE).1, ["network", "all-devices"]);
    }

    /// The service decides by what the remote says at the call, whatever a page was told before.
    #[test]
    fn an_install_without_an_admin_is_decided_by_a_fresh_read() {
        let s = store(fake().with_metadata(PUZZLE, HARMLESS));
        assert_eq!(known(&s, PUZZLE).1, ["network"]);
        s.flatpak.set_metadata(PUZZLE, DEVICES);
        assert_eq!(s.install(PUZZLE, None, &mut none).0, Status::Forbidden);
        assert_eq!(
            known(&s, PUZZLE).1,
            ["network", "all-devices"],
            "the page learns why"
        );
        s.flatpak.set_online(false);
        assert_eq!(
            s.install(PUZZLE, None, &mut none).0,
            Status::PermissionsUnknown
        );
        assert!(!known(&s, PUZZLE).0, "an earlier answer does not count");
        assert!(s.list_jobs().is_empty());
        // The other answers come first, and need no remote.
        assert_eq!(
            s.install("org.nope.Missing", None, &mut none).0,
            Status::UnknownApp
        );
        // With an admin's approval nothing is asked at the call: the job says what comes of it.
        assert_eq!(s.install(PUZZLE, admin(), &mut none).0, Status::Ok);
        s.flatpak.set_online(true);
        let harmless = s.install(RACER, None, &mut none);
        assert_eq!(job_end(&s, harmless).0, Some(JobStatus::Ok));
    }

    /// Between the call and the deploy (a queue, a pause of days) a newer version may come out. An admin's
    /// yes was to what the admin saw.
    #[test]
    fn a_job_does_not_deploy_a_version_that_asks_for_more_than_was_approved() {
        let seen = |list: &[&str]| list.iter().map(|&k| k.to_owned()).collect::<Vec<_>>();
        let (nothing, devices) = (seen(&["network"]), seen(&["network", "all-devices"]));
        for approved in [None, Some(&nothing[..]), Some(&devices[..])] {
            let s = store(fake().with_metadata(PUZZLE, HARMLESS));
            assert_eq!(known(&s, PUZZLE).1, ["network"]);
            let job = s.install(PUZZLE, approved, &mut none);
            assert_eq!(job.0, Status::Ok);
            s.flatpak.set_metadata(PUZZLE, DEVICES);
            let (status, detail) = job_end(&s, job);
            if approved == Some(&devices[..]) {
                assert_eq!(status, Some(JobStatus::Ok));
                continue;
            }
            assert_eq!(status, Some(JobStatus::Forbidden));
            assert!(detail.contains("all-devices"), "{detail}");
            assert!(!s.get_app(PUZZLE).1.installed);
            assert_eq!(s.flatpak.override_of(PUZZLE), "", "nothing was written");
            assert_eq!(known(&s, PUZZLE).1, ["network", "all-devices"]);
        }
    }

    /// A paused job keeps what was approved, over a restart too, whoever resumes it.
    #[test]
    fn an_approval_outlasts_a_restart_and_covers_what_was_seen_only() {
        const BUS: &str = "[Context]\nshared=network;\ndevices=all;\nsockets=session-bus;\n";
        let seen = ["network", "all-devices", "all-devices"].map(str::to_owned); // told twice, kept once
        for (published, end) in [(DEVICES, JobStatus::Ok), (BUS, JobStatus::Forbidden)] {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("jobs");
            let start = |metadata: &str| {
                let fake = fake().with_metadata(PUZZLE, metadata);
                let s = Store::with_jobs_file(fake, path.clone());
                s.refresh().unwrap();
                s
            };
            let first = start(DEVICES);
            let job = first.install(PUZZLE, Some(&seen), &mut none);
            assert_eq!(first.pause_job(&job.1, &mut none), Status::Ok);
            drop(first);
            let s = start(published);
            assert_eq!(s.list_jobs()[0].approved, ["all-devices"]);
            assert_eq!(s.resume_job(&job.1, &mut none), Status::Ok);
            let (status, detail) = job_end(&s, job);
            assert_eq!(status, Some(end), "{detail}");
            assert_eq!(s.get_app(PUZZLE).1.installed, end == JobStatus::Ok);
            if end == JobStatus::Forbidden {
                assert!(detail.contains("session-bus") && !detail.contains("all-devices"));
            }
        }
    }

    #[test]
    fn an_update_or_a_rollback_nobody_approved_may_not_add_a_high_risk_permission() {
        let running = |metadata: &str| {
            store(
                fake()
                    .with_installed("ruyaos", RACER, 1)
                    .with_metadata(RACER, DEVICES)
                    .with_installed_metadata(RACER, metadata),
            )
        };
        let commit = "abcdef123456";
        let s = running(HARMLESS);
        let job = s.rollback(RACER, commit, false, &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Forbidden));
        let job = s.rollback(RACER, commit, true, &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        // What the running version has already is nothing new.
        let s = running(DEVICES);
        s.flatpak.publish_update(RACER, NEXT_COMMIT);
        s.refresh().unwrap();
        let job = s.update(RACER, None, &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
    }

    /// The remote an installed app came from brings its update, whoever else offers the same id.
    #[test]
    fn an_update_is_read_from_the_apps_own_remote() {
        let s = store(
            fake()
                .with_installed("flathub", RACER, 1)
                .with_update(RACER)
                .with_metadata(RACER, DEVICES)
                .with_installed_metadata(RACER, HARMLESS),
        );
        assert_eq!(s.get_app(RACER).1.remote, "ruyaos", "listed there");
        s.flatpak.lose_remote("flathub");
        assert!(!known(&s, RACER).0);
        s.flatpak.set_online(true);
        s.flatpak.lose_remote("ruyaos");
        assert_eq!(known(&s, RACER).2, ["all-devices"]);
    }

    /// The catalogue is made anew when a remote has news; what was read of its apps stays.
    #[test]
    fn permissions_already_read_outlast_a_new_catalogue() {
        let s = store(fake());
        assert_eq!(known(&s, RACER).1, ["network", "audio"]);
        s.flatpak.offer("ruyaos", "org.ruya.New", 1);
        let mut events = Vec::new();
        s.read_again(&mut |e| events.push(e));
        assert_eq!(events, [Event::CatalogChanged]);
        let racer = s.search("racer", &ANY).remove(0);
        assert!(racer.permissions_known);
        assert_eq!(racer.permissions, ["network", "audio"]);
    }

    // ---- The record of the last read ----

    /// A source added while a slow read runs (a download of 54 MB of AppStream data) is not in that
    /// read's list of sources: the slow one ends last and must not take it away.
    #[test]
    fn a_read_that_a_later_one_overtook_is_dropped() {
        let dir = tempfile::tempdir().unwrap();
        let jobs = dir.path().join("jobs");
        let s = Arc::new(Store::with_jobs_file(fake(), jobs.clone()));
        let other = s.clone();
        s.flatpak.after_next_updates(move || {
            let url = "https://example.org/beta.flatpakrepo";
            assert_eq!(other.add_remote("beta", url, true), Status::Ok);
            other.flatpak.offer("beta", "org.beta.App", 1);
            assert!(other.read_again(&mut none), "no lock is held meanwhile");
        });
        assert!(s.read_again(&mut none));
        assert_eq!(s.get_app("org.beta.App").1.branch, "stable");
        let last = LastRead::beside(&jobs).1;
        let beta = last.apps_of("beta", "https://example.org/beta.flatpakrepo");
        assert!(matches!(beta, Listed::Apps(apps) if apps.len() == 1));
        s.flatpak.offer("beta", "org.beta.Next", 1);
        assert!(s.read_again(&mut none));
        assert_eq!(s.get_app("org.beta.Next").0, Status::Ok, "the next counts");
    }

    #[test]
    fn a_source_that_is_gone_or_off_leaves_with_its_apps() {
        let dir = tempfile::tempdir().unwrap();
        let jobs = dir.path().join("jobs");
        let s = Store::with_jobs_file(fake().with_appstream("flathub", FRESH), jobs.clone());
        s.read_again(&mut none);
        let url = "https://example.org/flathub";
        let listed = |of: &Listed<'_>| matches!(of, Listed::Apps(_));
        assert!(listed(&LastRead::beside(&jobs).1.apps_of("flathub", url)));

        s.flatpak.enable_remote("flathub", false);
        s.read_again(&mut none);
        assert_eq!(s.get_app(TOOL).0, Status::UnknownApp);
        s.flatpak.enable_remote("flathub", true);
        s.read_again(&mut none);
        assert_eq!(s.get_app(TOOL).0, Status::Ok);

        s.flatpak.delete_remote("flathub");
        s.read_again(&mut none);
        assert_eq!(s.get_app(TOOL).0, Status::UnknownApp);
        let last = LastRead::beside(&jobs).1;
        assert_eq!(last.apps_of("flathub", url), Listed::Never);
    }

    /// Another source under the name of one that was read: nothing of the old one is shown, not from the
    /// record, not from the AppStream data on the disk, nor what its apps asked for.
    #[test]
    fn a_source_replaced_under_its_name_shows_none_of_the_old_apps() {
        let s = store(
            fake()
                .with_appstream("flathub", FRESH)
                .with_metadata(TOOL, DEVICES),
        );
        assert_eq!(known(&s, TOOL).1, ["network", "all-devices"]);
        s.flatpak
            .replace_remote("flathub", "https://else.example/repo");
        s.flatpak.set_online(false);
        s.read_again(&mut none);
        assert_eq!(s.get_app(TOOL).0, Status::UnknownApp);
        s.flatpak.set_online(true);
        s.flatpak.offer("flathub", TOOL, 1);
        s.flatpak.set_metadata(TOOL, HARMLESS);
        assert!(s.read_again(&mut none));
        assert_eq!(s.get_app(TOOL).1.branch, "stable");
        assert_eq!(known(&s, TOOL).1, ["network"], "asked of the new one");
    }

    #[test]
    fn a_read_whose_only_news_is_an_update_is_kept() {
        let dir = tempfile::tempdir().unwrap();
        let jobs = dir.path().join("jobs");
        let console = || fake().with_installed("ruyaos", RACER, 1);
        let s = Store::with_jobs_file(console(), jobs.clone());
        s.read_again(&mut none);
        s.flatpak.publish_update(RACER, NEXT_COMMIT);
        s.read_again(&mut none);
        let s = Store::with_jobs_file(console().offline(), jobs);
        s.start(&mut none);
        assert!(s.get_app(RACER).1.update_available);
    }

    #[test]
    fn an_id_only_appstream_names_is_checked() {
        let xml = r#"<components origin="ruyaos">
          <component type="desktop-application"><id>--user</id><name>Option</name></component>
          <component type="desktop-application"><id>org.ruya.Puzzle</id><name>P</name></component>
        </components>"#;
        let s = Store::new(fake().with_appstream("ruyaos", xml).offline());
        s.start(&mut none);
        let ids: Vec<_> = listed(&s).into_iter().map(|a| a.0).collect();
        assert_eq!(ids, [PUZZLE]);
    }

    #[test]
    fn an_app_neither_offered_nor_installed_any_more_leaves_the_catalogue() {
        let s = store(fake().with_installed("gone", "org.gone.App", 1));
        assert!(s.get_app("org.gone.App").1.installed);
        s.flatpak.remove_installed("org.gone.App");
        s.refresh().unwrap();
        assert_eq!(s.get_app("org.gone.App").0, Status::UnknownApp);
    }

    /// The journal hears of trouble when it begins and when it ends.
    #[test]
    fn trouble_with_the_remotes_is_told_once() {
        let s = store(fake());
        assert_eq!(s.sources().trouble, "");
        s.flatpak.lose_remote("flathub");
        assert!(!s.read_again(&mut none));
        let trouble = s.sources().trouble.clone();
        assert!(trouble.starts_with("flathub: "), "{trouble}");
        let mut sources = s.sources();
        assert_eq!(sources.note_trouble(trouble), None, "said already");
        let over = sources.note_trouble(String::new());
        assert!(over.is_some_and(|line| line.contains("read again")));
    }

    #[test]
    fn a_remote_without_appstream_data_is_no_trouble() {
        assert!(
            store(fake()).read_again(&mut none),
            "flathub describes nothing"
        );
        let said = "Error updating appstream2: No such ref 'appstream2/x86_64' in remote x";
        assert_eq!(no_appstream_offered(said.to_owned()), Ok(()));
        assert!(no_appstream_offered("Could not connect".to_owned()).is_err());
    }

    // --- Job record v2: pause, resume, cancel, move, rate, stats (RUY-28) ---

    const RACER: &str = "org.ruya.Racer";
    const PUZZLE: &str = "org.ruya.Puzzle";
    const BOOT: &str = "1f2e3d4c-0000-4000-8000-00000000000a";

    /// A wall clock the test sets, in UTC.
    struct FakeClock(Arc<std::sync::atomic::AtomicI64>);

    impl Clock for FakeClock {
        fn unix(&self) -> i64 {
            self.0.load(std::sync::atomic::Ordering::SeqCst)
        }
        fn utc_offset_secs(&self) -> i64 {
            0
        }
    }

    /// 2026-11-23 12:00 UTC.
    const NOON: i64 = 1_795_435_200;

    fn clocked(s: Store<FakeFlatpak>) -> (Store<FakeFlatpak>, Arc<std::sync::atomic::AtomicI64>) {
        let now = Arc::new(std::sync::atomic::AtomicI64::new(NOON));
        (s.with_clock(Box::new(FakeClock(now.clone()))), now)
    }

    fn job_of(s: &Store<FakeFlatpak>, id: &str) -> JobInfo {
        s.list_jobs()
            .into_iter()
            .find(|j| j.id == id)
            .expect("the job is in the table")
    }

    /// The JobChanged records `tick` sends when it runs right after each of the next transaction's
    /// first `steps` steps, one second apart.
    fn tick_at_steps(s: &Arc<Store<FakeFlatpak>>, steps: usize) -> Arc<Mutex<Vec<JobInfo>>> {
        let seen = Arc::new(Mutex::new(Vec::new()));
        for i in 0..steps {
            let (store, seen) = (s.clone(), seen.clone());
            s.flatpak.at_step(i, move || {
                store.tick((i as u64 + 1) * 1000, &mut |e| {
                    if let Event::JobChanged(job) = e {
                        seen.lock().unwrap().push(*job);
                    }
                })
            });
        }
        seen
    }

    fn changed_ids(events: &[Event]) -> Vec<String> {
        events
            .iter()
            .filter_map(|e| match e {
                Event::JobChanged(job) => Some(job.id.clone()),
                _ => None,
            })
            .collect()
    }

    fn finished(events: &[Event]) -> Vec<(String, JobStatus)> {
        events
            .iter()
            .filter_map(|e| match e {
                Event::Finished { job, status } => Some((job.clone(), *status)),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn a_new_job_is_announced_queued_with_its_place_and_title() {
        let s = store(fake());
        let mut events = Vec::new();
        let (_, a) = s.install(RACER, admin(), &mut |e| events.push(e));
        let (_, b) = s.install(PUZZLE, admin(), &mut |e| events.push(e));
        assert_eq!(changed_ids(&events), [a.clone(), b.clone()]);
        let Event::JobChanged(record) = &events[1] else {
            panic!("{events:?}")
        };
        assert_eq!(
            (record.state, record.position, record.title.as_str()),
            (JobState::Queued, 2, "Block Puzzle")
        );
        assert!(record.resumable());
        assert_eq!((record.started, record.finished), (0, 0));
    }

    #[test]
    fn a_queued_job_pauses_where_it_is_and_resumes_first() {
        let s = store(fake());
        let (_, a) = s.install(RACER, admin(), &mut |_| {});
        let (_, b) = s.install(PUZZLE, admin(), &mut |_| {});
        let mut events = Vec::new();
        assert_eq!(s.pause_job(&b, &mut |e| events.push(e)), Status::Ok);
        assert_eq!(changed_ids(&events), std::slice::from_ref(&b));
        let paused = job_of(&s, &b);
        assert_eq!((paused.state, paused.position), (JobState::Paused, 0));
        assert_eq!(
            s.install(PUZZLE, admin(), &mut |_| {}).0,
            Status::Busy,
            "a paused job holds its app"
        );

        events.clear();
        assert_eq!(s.resume_job(&b, &mut |e| events.push(e)), Status::Ok);
        let mut moved = changed_ids(&events);
        moved.sort();
        assert_eq!(
            moved,
            [a.clone(), b.clone()],
            "the resumed job and the one it moved down"
        );
        assert_eq!(job_of(&s, &b).position, 1);
        assert_eq!(job_of(&s, &a).position, 2);
        let order: Vec<String> = finished(&drain(&s)).into_iter().map(|f| f.0).collect();
        assert_eq!(order, [b, a]);
    }

    #[test]
    fn every_refusal_has_its_status() {
        let s = store(fake().with_installed("ruyaos", PUZZLE, 1));
        let none = &mut |_: Event| {};
        assert_eq!(s.pause_job("job-9", none), Status::UnknownJob);
        assert_eq!(s.resume_job("job-9", none), Status::UnknownJob);
        assert_eq!(s.cancel_job("job-9", none), Status::UnknownJob);
        assert_eq!(s.move_job("job-9", 1, none), Status::UnknownJob);

        let (_, install) = s.install(RACER, admin(), none);
        let (_, remove) = s.uninstall(PUZZLE, false, none);
        assert_eq!(
            s.resume_job(&install, none),
            Status::WrongState,
            "not paused"
        );
        assert_eq!(
            s.pause_job(&remove, none),
            Status::Unsupported,
            "a remove downloads nothing"
        );
        assert_eq!(s.move_job(&install, 0, none), Status::Invalid);
        assert_eq!(
            s.move_job(&install, 3, none),
            Status::Invalid,
            "two are queued"
        );
        assert_eq!(s.pause_job(&install, none), Status::Ok);
        assert_eq!(
            s.pause_job(&install, none),
            Status::WrongState,
            "paused already"
        );
        assert_eq!(
            s.move_job(&install, 1, none),
            Status::WrongState,
            "a paused job is not queued"
        );
        drain(&s);
        assert_eq!(s.cancel_job(&remove, none), Status::WrongState, "finished");
        assert_eq!(s.pause_job(&remove, none), Status::WrongState, "finished");
        assert_eq!(s.move_job(&remove, 1, none), Status::WrongState, "finished");
        assert_eq!(s.resume_job(&remove, none), Status::WrongState, "finished");

        let s = store(fake().with_installed("ruyaos", RACER, 1));
        let (_, rollback) = s.rollback(RACER, "abcdef1", true, none);
        assert_eq!(
            s.pause_job(&rollback, none),
            Status::Unsupported,
            "a rollback downloads nothing"
        );
    }

    #[test]
    fn a_running_job_pauses_when_its_transaction_stops_and_the_queue_goes_on() {
        let f = fake().with_transfer(1000, &[(10, 100), (40, 400), (70, 700), (100, 1000)]);
        let s = Arc::new(store(f).with_boot(BOOT));
        let (_, a) = s.install(RACER, admin(), &mut |_| {});
        let (_, b) = s.install(PUZZLE, admin(), &mut |_| {});
        let during = Arc::new(Mutex::new(None));
        {
            let (store, a, during) = (s.clone(), a.clone(), during.clone());
            s.flatpak.at_step(1, move || {
                let status = store.pause_job(&a, &mut |_| {});
                *during.lock().unwrap() = Some((status, job_of(&store, &a).state));
            });
        }
        let events = drain(&s);
        assert_eq!(
            *during.lock().unwrap(),
            Some((Status::Ok, JobState::Running)),
            "paused once the transaction has stopped, not before"
        );
        let paused = job_of(&s, &a);
        assert_eq!(
            (
                paused.state,
                paused.status,
                paused.percent,
                paused.bytes_done
            ),
            (JobState::Paused, None, 40, 400)
        );
        assert_eq!(
            (paused.rate_bps, paused.eta_s, paused.boot.as_str()),
            (0, 0, BOOT)
        );
        assert!(!s.get_app(RACER).1.installed);
        assert_eq!(
            finished(&events),
            [(b.clone(), JobStatus::Ok)],
            "no JobFinished for a pause; the next job ran"
        );

        // Resumed, it runs again: its bytes add up over both runs, its percent never goes back.
        let seen = tick_at_steps(&s, 1);
        assert_eq!(s.resume_job(&a, &mut |_| {}), Status::Ok);
        let events = drain(&s);
        assert_eq!(finished(&events), [(a.clone(), JobStatus::Ok)]);
        assert_eq!(
            seen.lock()
                .unwrap()
                .first()
                .map(|j| (j.percent, j.bytes_done)),
            Some((40, 500)),
            "the second run starts at 10 %: the job stays at 40"
        );
        let done = job_of(&s, &a);
        assert_eq!(
            (done.percent, done.bytes_done, done.reason),
            (100, 1400, Reason::None)
        );
        assert!(done.finished >= done.started && done.started > 0);
        assert!(s.get_app(RACER).1.installed);
    }

    /// A job action of the Store (`pause_job`, `cancel_job`).
    type Action = fn(&Store<FakeFlatpak>, &str, &mut dyn FnMut(Event)) -> Status;

    /// Runs `action` on `job` right after the next transaction reported step `step`, as a client
    /// would while it runs; the action must be accepted.
    fn act_at_step(s: &Arc<Store<FakeFlatpak>>, step: usize, job: &str, action: Action) {
        let (store, job) = (Arc::downgrade(s), job.to_owned());
        s.flatpak.at_step(step, move || {
            let store = store.upgrade().expect("the store outlives its transaction");
            assert_eq!(action(&store, &job, &mut |_| {}), Status::Ok);
        });
    }

    #[test]
    fn a_cancel_while_downloading_installs_nothing_and_frees_the_queue() {
        let f = fake().with_transfer(1000, &[(10, 100), (40, 400), (100, 1000)]);
        let s = Arc::new(store(f));
        let (_, a) = s.install(RACER, admin(), &mut |_| {});
        let (_, b) = s.install(PUZZLE, admin(), &mut |_| {});
        act_at_step(&s, 0, &a, Store::cancel_job);
        let events = drain(&s);
        assert_eq!(
            finished(&events),
            [(a.clone(), JobStatus::Cancelled), (b, JobStatus::Ok)]
        );
        assert_eq!(job_of(&s, &a).status, Some(JobStatus::Cancelled));
        assert!(!s.get_app(RACER).1.installed, "nothing installed");
    }

    #[test]
    fn a_cancel_during_the_install_phase_reports_what_flatpak_left() {
        // The download is done and Flatpak deploys: the cancel, or a pause, comes too late. What
        // Flatpak left is read back: a finished job, not a cancelled or a paused one.
        let late: [(&str, Action); 2] =
            [("cancel", Store::cancel_job), ("pause", Store::pause_job)];
        for (what, action) in late {
            let f = fake().with_transfer(1000, &[(50, 1000), (100, 1000)]);
            f.deploys_before_cancel();
            let s = Arc::new(store(f));
            let (_, a) = s.install(RACER, admin(), &mut |_| {});
            act_at_step(&s, 1, &a, action);
            let events = drain(&s);
            assert_eq!(finished(&events), [(a.clone(), JobStatus::Ok)], "{what}");
            assert!(events.contains(&Event::InstalledChanged), "{what}");
            assert!(s.get_app(RACER).1.installed, "{what}");
            assert_eq!(job_of(&s, &a).state, JobState::Finished, "{what}");
        }
    }

    /// An update or a rollback shows in Flatpak as another deployed commit: one deployed before
    /// the cancel took effect is a finished job, one cancelled while downloading is cancelled and
    /// leaves the commit as it was (round 2: they were always "cancelled").
    #[test]
    fn a_late_cancel_of_an_update_or_a_rollback_is_read_back_from_the_deployed_commit() {
        for deployed in [true, false] {
            for kind in ["update", "rollback"] {
                let f = fake()
                    .with_installed("ruyaos", PUZZLE, 1)
                    .with_update(PUZZLE)
                    .with_transfer(1000, &[(50, 1000), (100, 1000)]);
                if deployed {
                    f.deploys_before_cancel();
                }
                let s = Arc::new(store(f));
                let (status, a) = if kind == "update" {
                    s.update(PUZZLE, admin(), &mut |_| {})
                } else {
                    s.rollback(PUZZLE, "abcdef123456", true, &mut |_| {})
                };
                assert_eq!(status, Status::Ok, "{kind}");
                act_at_step(&s, usize::from(deployed), &a, Store::cancel_job);
                let events = drain(&s);
                let want = if deployed {
                    JobStatus::Ok
                } else {
                    JobStatus::Cancelled
                };
                assert_eq!(
                    finished(&events),
                    [(a.clone(), want)],
                    "{kind}, deployed: {deployed}"
                );
                assert_eq!(
                    s.flatpak.commit_of(PUZZLE) != "c1",
                    deployed,
                    "{kind}, deployed: {deployed}"
                );
            }
        }
    }

    /// PauseJob and CancelJob, the two ways to stop a running transaction.
    fn stops() -> [(&'static str, Action); 2] {
        [("pause", Store::pause_job), ("cancel", Store::cancel_job)]
    }

    /// A store with an install queued whose transaction reports three steps, and the job's id.
    fn transferring() -> (Arc<Store<FakeFlatpak>>, String) {
        let f = fake().with_transfer(1000, &[(10, 100), (40, 400), (100, 1000)]);
        let s = Arc::new(store(f));
        let (_, a) = s.install(RACER, admin(), &mut |_| {});
        (s, a)
    }

    /// libflatpak runs the cancellable's handlers inside the cancel, and its transaction thread
    /// may wait for them: PauseJob and CancelJob stop a running transaction with the store's lock
    /// released.
    #[test]
    fn a_pause_or_a_cancel_stops_the_transaction_outside_the_stores_lock() {
        use std::sync::atomic::{AtomicBool, Ordering};
        for (what, action) in stops() {
            let (s, a) = transferring();
            let free = Arc::new(AtomicBool::new(false));
            let (weak, flag) = (Arc::downgrade(&s), free.clone());
            s.flatpak.on_cancel(move || {
                if let Some(s) = weak.upgrade() {
                    flag.store(s.state.try_lock().is_ok(), Ordering::SeqCst);
                }
            });
            act_at_step(&s, 0, &a, action);
            drain(&s);
            assert!(free.load(Ordering::SeqCst), "{what}");
        }
    }

    /// A CancelJob that comes after a PauseJob while the stopped transaction is read back (Flatpak's
    /// installed list) answers ok, so the job ends cancelled, not paused.
    #[test]
    fn a_cancel_after_a_pause_while_the_run_ends_cancels_the_job() {
        let (s, a) = transferring();
        let (weak, job) = (Arc::downgrade(&s), a.clone());
        let answer = Arc::new(Mutex::new(None));
        let got = answer.clone();
        act_at_step(&s, 0, &a, Store::pause_job);
        s.flatpak.after_next_installed(move || {
            let s = weak.upgrade().expect("the store outlives its run");
            *got.lock().unwrap() = Some(s.cancel_job(&job, &mut |_| {}));
        });
        let events = drain(&s);
        assert_eq!(*answer.lock().unwrap(), Some(Status::Ok));
        assert_eq!(finished(&events), [(a.clone(), JobStatus::Cancelled)]);
        assert_eq!(job_of(&s, &a).state, JobState::Finished);
        assert!(s.state().queue.is_idle());
    }

    /// The last record of a run (paused, or finished) is sent while the store's lock is held, as
    /// every other change: a ResumeJob right after a pause can never be overtaken by it.
    #[test]
    fn the_last_record_of_a_run_is_sent_under_the_lock() {
        for (what, action) in stops() {
            let (s, a) = transferring();
            act_at_step(&s, 0, &a, action);
            let mut held = Vec::new();
            s.run_next(&mut |e| {
                if let Event::JobChanged(job) = &e {
                    if matches!(job.state, JobState::Paused | JobState::Finished) {
                        held.push(s.state.try_lock().is_err());
                    }
                }
            });
            assert_eq!(held, [true], "{what}");
        }
    }

    #[test]
    fn a_queued_or_paused_job_is_cancelled_at_once_and_never_runs() {
        let s = store(fake());
        let (_, a) = s.install(RACER, admin(), &mut |_| {});
        let (_, b) = s.install(PUZZLE, admin(), &mut |_| {});
        assert_eq!(s.pause_job(&b, &mut |_| {}), Status::Ok);
        for id in [&a, &b] {
            let mut events = Vec::new();
            assert_eq!(s.cancel_job(id, &mut |e| events.push(e)), Status::Ok);
            assert_eq!(finished(&events), [(id.clone(), JobStatus::Cancelled)]);
            let job = job_of(&s, id);
            assert_eq!((job.state, job.position), (JobState::Finished, 0));
        }
        assert!(drain(&s).is_empty(), "nothing left to run");
        assert!(s.flatpak.ran().is_empty());
        assert_eq!(
            s.install(RACER, admin(), &mut |_| {}).0,
            Status::Ok,
            "the app is free again"
        );
    }

    #[test]
    fn move_job_sets_the_order_the_queue_runs_in() {
        let s = store(fake().with_app("ruyaos", "org.ruya.Third", 1));
        let (_, a) = s.install(RACER, admin(), &mut |_| {});
        let (_, b) = s.install(PUZZLE, admin(), &mut |_| {});
        let (_, c) = s.install("org.ruya.Third", admin(), &mut |_| {});
        let mut events = Vec::new();
        assert_eq!(s.move_job(&c, 1, &mut |e| events.push(e)), Status::Ok);
        let mut moved = changed_ids(&events);
        moved.sort();
        assert_eq!(
            moved,
            [a.clone(), b.clone(), c.clone()],
            "every place changed"
        );
        let places: Vec<u32> = [&c, &a, &b]
            .iter()
            .map(|id| job_of(&s, id).position)
            .collect();
        assert_eq!(places, [1, 2, 3]);
        assert_eq!(s.move_job(&a, 3, &mut |_| {}), Status::Ok);
        let order: Vec<String> = finished(&drain(&s)).into_iter().map(|f| f.0).collect();
        assert_eq!(order, [c, b, a]);
    }

    #[test]
    fn the_rate_is_smoothed_and_zero_after_ten_seconds_without_a_byte() {
        let f = fake().with_transfer(
            10_000_000,
            &[
                (10, 1_000_000),
                (20, 2_000_000),
                (30, 3_000_000),
                (30, 3_000_000),
                (100, 10_000_000),
            ],
        );
        let s = Arc::new(store(f));
        s.install(RACER, admin(), &mut |_| {});
        let seen = Arc::new(Mutex::new(Vec::new()));
        for (step, secs) in [(0, 1), (1, 2), (2, 3), (3, 14)] {
            let (store, seen) = (s.clone(), seen.clone());
            s.flatpak.at_step(step, move || {
                store.tick(secs * 1000, &mut |e| {
                    if let Event::JobChanged(job) = e {
                        seen.lock().unwrap().push((job.rate_bps, job.eta_s));
                    }
                })
            });
        }
        drain(&s);
        assert_eq!(
            *seen.lock().unwrap(),
            [
                (0, 0),         // one sample: no rate yet
                (1_000_000, 8), // 8 MB left at 1 MB/s
                (1_000_000, 7),
                (0, 0), // 11 s without a byte
            ]
        );
    }

    #[test]
    fn without_a_total_the_eta_is_unknown() {
        let f = fake().with_transfer(0, &[(10, 1_000_000), (20, 2_000_000)]);
        let s = Arc::new(store(f));
        s.install(RACER, admin(), &mut |_| {});
        let seen = tick_at_steps(&s, 2);
        drain(&s);
        let last = seen.lock().unwrap().last().cloned().unwrap();
        assert_eq!(
            (last.rate_bps, last.eta_s, last.bytes_total),
            (1_000_000, 0, 0)
        );
    }

    #[test]
    fn a_paused_job_is_still_paused_after_a_restart_and_restarted_after_a_reboot() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        let f = fake().with_transfer(1000, &[(10, 100), (40, 400), (100, 1000)]);
        let first = Arc::new(file_store(f, &file).with_boot(BOOT));
        let (_, a) = first.install(RACER, admin(), &mut |_| {});
        act_at_step(&first, 1, &a, Store::pause_job);
        drain(&first);
        drop(first);

        // The service restarts in the same boot: paused, not interrupted, and it still holds the app.
        let again = file_store(fake(), &file).with_boot(BOOT);
        let job = job_of(&again, &a);
        assert_eq!(
            (job.state, job.reason, job.bytes_done, job.percent),
            (JobState::Paused, Reason::None, 400, 40)
        );
        assert_eq!(again.install(RACER, admin(), &mut |_| {}).0, Status::Busy);
        drop(again);

        // After a reboot its objects are gone: it says so, and Resume runs it from the start.
        let rebooted = file_store(fake(), &file).with_boot("2a2a2a2a-0000-4000-8000-00000000000b");
        let job = job_of(&rebooted, &a);
        assert_eq!(
            (job.state, job.reason),
            (JobState::Paused, Reason::Restarted)
        );
        assert_eq!(rebooted.resume_job(&a, &mut |_| {}), Status::Ok);
        assert_eq!(
            job_of(&rebooted, &a).reason,
            Reason::None,
            "Resume clears it"
        );
        assert_eq!(finished(&drain(&rebooted)), [(a.clone(), JobStatus::Ok)]);
        assert_eq!(
            rebooted.flatpak.ran(),
            [Operation::Install {
                id: RACER.into(),
                remote: "ruyaos".into(),
                branch: "stable".into(),
            }],
            "the same transaction, from the file"
        );
    }

    #[test]
    fn a_job_whose_app_went_away_while_paused_fails_on_resume_and_frees_the_queue() {
        let s = store(
            fake()
                .with_installed("ruyaos", PUZZLE, 1)
                .with_update(PUZZLE),
        );
        let (_, install) = s.install(RACER, admin(), &mut |_| {});
        let (_, update) = s.update(PUZZLE, admin(), &mut |_| {});
        assert_eq!(s.pause_job(&install, &mut |_| {}), Status::Ok);
        assert_eq!(s.pause_job(&update, &mut |_| {}), Status::Ok);
        // The remote dropped the app; the other was uninstalled by hand.
        s.flatpak.remove_available(RACER);
        s.flatpak.remove_installed(PUZZLE);
        assert_eq!(s.resume_job(&install, &mut |_| {}), Status::Ok);
        assert_eq!(s.resume_job(&update, &mut |_| {}), Status::Ok);
        assert_eq!(
            finished(&drain(&s)),
            [(update, JobStatus::Failed), (install, JobStatus::Failed)]
        );
        assert!(s.state().queue.is_idle());
    }

    #[test]
    fn the_stats_count_bytes_and_jobs_per_day_and_survive_a_restart() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        let f = fake().with_transfer(1000, &[(50, 600), (100, 1000)]);
        let (s, _) = clocked(file_store(f, &file));
        s.install(RACER, admin(), &mut |_| {});
        drain(&s);
        s.flatpak
            .fail_next(FlatpakError::Network("Unable to connect".into()));
        s.install(PUZZLE, admin(), &mut |_| {});
        drain(&s);
        let (_, queued) = s.install(PUZZLE, admin(), &mut |_| {});
        s.cancel_job(&queued, &mut |_| {});
        // Two jobs fetched 1000 bytes each; the cancelled one fetched nothing and did not fail.
        let want = vec![Day {
            day: "2026-11-23".into(),
            bytes: 2000,
            jobs: 3,
            failed: 1,
        }];
        assert_eq!(s.download_stats(1), (Status::Ok, want.clone()));
        assert_eq!(s.download_stats(0).0, Status::Invalid);
        assert_eq!(s.download_stats(91).0, Status::Invalid);
        drop(s);

        let (again, later) = clocked(file_store(fake(), &file));
        later.store(NOON + 86_400, std::sync::atomic::Ordering::SeqCst);
        assert_eq!(
            again.download_stats(90),
            (Status::Ok, want.clone()),
            "read back from the ledger file the next day"
        );
        later.store(NOON + 90 * 86_400, std::sync::atomic::Ordering::SeqCst);
        assert_eq!(
            again.download_stats(90),
            (Status::Ok, vec![]),
            "90 days later the day is no longer kept"
        );
    }

    /// A ledger file that cannot be read is left as it is: GetDownloadStats says so, and nothing
    /// is counted into it or written over it (as Update1's).
    #[test]
    fn a_corrupt_ledger_is_left_alone_and_the_stats_fail() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        let ledger_file = dir.path().join(LEDGER_FILE);
        std::fs::write(&ledger_file, "garbage").unwrap();
        let f = fake().with_transfer(1000, &[(100, 1000)]);
        let (s, _) = clocked(file_store(f, &file));
        s.install(RACER, admin(), &mut |_| {});
        assert_eq!(finished(&drain(&s)).len(), 1, "the job itself runs");
        assert_eq!(s.download_stats(1), (Status::Failed, vec![]));
        assert_eq!(std::fs::read_to_string(&ledger_file).unwrap(), "garbage");
    }

    #[test]
    fn the_ledger_is_written_once_a_minute_while_bytes_come_in() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        let stats = dir.path().join(LEDGER_FILE);
        let f = fake().with_transfer(10_000, &[(10, 1000), (20, 2000), (30, 3000), (100, 10_000)]);
        let (s, _) = clocked(file_store(f, &file));
        let s = Arc::new(s);
        s.install(RACER, admin(), &mut |_| {});
        // The bytes and finished jobs of the one day the file holds (0, 0 without a file).
        let kept = |path: &std::path::Path| {
            ledger::load(path)
                .expect("a readable ledger")
                .stats(90, "0000-01-01")
                .first()
                .map_or((0, 0), |d| (d.bytes, d.jobs))
        };
        let written = Arc::new(Mutex::new(Vec::new()));
        for (step, secs) in [(0, 1), (1, 2), (2, 70)] {
            let (store, written, stats) = (s.clone(), written.clone(), stats.clone());
            s.flatpak.at_step(step, move || {
                store.tick(secs * 1000, &mut |_| {});
                written.lock().unwrap().push(kept(&stats).0);
            });
        }
        drain(&s);
        assert_eq!(
            *written.lock().unwrap(),
            [1000, 1000, 3000],
            "first bytes, a second later nothing new, a minute later"
        );
        assert_eq!(
            kept(&stats),
            (10_000, 1),
            "the end of the job is written at once"
        );
    }

    // --- ListJobs and the restart (T-188) ---

    fn file_store(f: FakeFlatpak, file: &std::path::Path) -> Store<FakeFlatpak> {
        let s = Store::with_jobs_file(f, file.to_path_buf());
        s.refresh().unwrap();
        s
    }

    /// A jobs file as a service that died mid-job leaves it.
    fn left_behind(file: &std::path::Path, kind: JobKind, state: JobState, app: &str) {
        let op = match kind {
            JobKind::Install => Operation::Install {
                id: app.into(),
                remote: "ruyaos".into(),
                branch: "stable".into(),
            },
            JobKind::Remove => Operation::Uninstall {
                id: app.into(),
                delete_data: false,
            },
            JobKind::Update => Operation::Update { id: app.into() },
            JobKind::Rollback => Operation::Rollback {
                id: app.into(),
                commit: "abcdef".into(),
            },
        };
        let mut job = JobInfo::queued("job-7", &op, "");
        job.state = state;
        job.percent = 40;
        jobs::table_file(file).save(7, &[job]).unwrap();
    }

    #[test]
    fn a_job_table_that_cannot_be_read_is_moved_aside_and_the_service_starts_empty() {
        let good = {
            let dir = tempfile::tempdir().unwrap();
            let file = dir.path().join("jobs");
            left_behind(&file, JobKind::Install, JobState::Queued, "org.ruya.Racer");
            std::fs::read(&file).unwrap()
        };
        let cases: [(&str, Option<Vec<u8>>); 4] = [
            ("truncated", Some(good[..good.len().min(12)].to_vec())),
            (
                "a header of another format",
                Some(b"ruya-store-jobs 3\ncounter\t7\n".to_vec()),
            ),
            ("binary", Some(vec![0xff, 0xfe, 0x00, 0x9c, 0x01])),
            ("a folder", None),
        ];
        for (what, bytes) in cases {
            let dir = tempfile::tempdir().unwrap();
            let file = dir.path().join("jobs");
            match &bytes {
                Some(b) => std::fs::write(&file, b).unwrap(),
                None => {
                    std::fs::create_dir(&file).unwrap();
                    std::fs::write(file.join("inside"), b"kept").unwrap();
                }
            }
            let s = file_store(fake(), &file);
            assert!(s.list_jobs().is_empty(), "{what}: an empty start");
            let corrupt = dir.path().join("jobs.corrupt");
            match &bytes {
                Some(b) => assert_eq!(&std::fs::read(&corrupt).unwrap(), b, "{what}: kept aside"),
                None => assert_eq!(
                    std::fs::read(corrupt.join("inside")).unwrap(),
                    b"kept",
                    "{what}"
                ),
            }
            // The service goes on: names start over and the table is written fresh.
            let (status, id) = s.install("org.ruya.Racer", admin(), &mut |_| {});
            assert_eq!((status, id.as_str()), (Status::Ok, "job-1"), "{what}");
            let loaded = jobs::table_file(&file).load::<JobInfo>();
            assert_eq!(loaded.jobs.len(), 1, "{what}: a fresh table");
            assert!(!loaded.quarantined, "{what}");
        }
    }

    #[test]
    fn the_state_folder_is_made_and_the_job_table_and_the_ledger_are_0600() {
        let dir = tempfile::tempdir().unwrap();
        // The atomic writes make no folder: the service makes it at start.
        let file = dir.path().join("state").join("jobs");
        let f = fake().with_transfer(1000, &[(100, 1000)]);
        let (s, _) = clocked(file_store(f, &file));
        s.install(RACER, admin(), &mut |_| {});
        assert_eq!(finished(&drain(&s)).len(), 1);
        for path in [file.clone(), file.with_file_name(LEDGER_FILE)] {
            assert!(path.is_file(), "{}", path.display());
            #[cfg(target_os = "linux")]
            {
                use std::os::unix::fs::PermissionsExt;
                let mode = std::fs::metadata(&path).unwrap().permissions().mode() & 0o777;
                assert_eq!(mode, 0o600, "{}", path.display());
            }
        }
    }

    #[test]
    fn list_jobs_follows_a_job_from_queued_to_finished() {
        let s = store(fake());
        assert!(s.list_jobs().is_empty());
        let (_, id) = s.install("org.ruya.Racer", admin(), &mut |_| {});
        let queued = s.list_jobs();
        assert_eq!(queued.len(), 1);
        assert_eq!(
            (
                queued[0].id.as_str(),
                queued[0].app.as_str(),
                queued[0].kind
            ),
            (id.as_str(), "org.ruya.Racer", JobKind::Install)
        );
        assert_eq!(
            (queued[0].state, queued[0].status),
            (JobState::Queued, None)
        );
        drain(&s);
        let done = s.list_jobs();
        assert_eq!(done.len(), 1, "a finished job stays listed");
        assert_eq!(done[0].state, JobState::Finished);
        assert_eq!(done[0].status, Some(JobStatus::Ok));
        assert_eq!((done[0].percent, done[0].reason), (100, Reason::None));
        s.uninstall("org.ruya.Racer", false, &mut |_| {});
        drain(&s);
        let kinds: Vec<_> = s.list_jobs().iter().map(|j| j.kind).collect();
        assert_eq!(kinds, [JobKind::Install, JobKind::Remove], "oldest first");
    }

    #[test]
    fn a_failed_job_is_listed_with_its_status() {
        let f = fake();
        f.fail_next(FlatpakError::DiskFull("No space left on device".into()));
        let s = store(f);
        s.install("org.ruya.Racer", admin(), &mut |_| {});
        drain(&s);
        let jobs = s.list_jobs();
        assert_eq!(jobs[0].status, Some(JobStatus::DiskFull));
        assert_eq!(
            jobs[0].reason,
            Reason::None,
            "it failed, it was not interrupted"
        );
    }

    #[test]
    fn a_restart_keeps_finished_jobs_and_never_reuses_a_name() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        let first = file_store(fake(), &file);
        let (_, id) = first.install("org.ruya.Racer", admin(), &mut |_| {});
        drain(&first);
        drop(first);

        let second = file_store(fake(), &file);
        let jobs = second.list_jobs();
        assert_eq!(jobs.len(), 1);
        assert_eq!(
            (jobs[0].id.as_str(), jobs[0].status),
            (id.as_str(), Some(JobStatus::Ok))
        );
        let (status, next) = second.install("org.ruya.Puzzle", admin(), &mut |_| {});
        assert_eq!(status, Status::Ok);
        assert_ne!(next, id, "job-1 would be mistaken for the old job");
        assert_eq!(next, "job-2");
    }

    #[test]
    fn a_job_that_was_only_queued_is_interrupted_after_a_restart() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        let first = file_store(fake(), &file);
        first.install("org.ruya.Racer", admin(), &mut |_| {}); // never ran: the service died first
        drop(first);

        // Even if the app is there by now, a job that never started was not what installed it.
        let second = file_store(fake().with_installed("ruyaos", "org.ruya.Racer", 1), &file);
        let jobs = second.list_jobs();
        assert_eq!(jobs.len(), 1);
        assert_eq!(jobs[0].state, JobState::Finished);
        assert_eq!(jobs[0].status, Some(JobStatus::Failed));
        assert_eq!(jobs[0].reason, Reason::Interrupted);
    }

    #[test]
    fn a_job_that_fails_while_the_system_goes_down_is_interrupted_and_so_is_the_queue() {
        for error in [
            FlatpakError::Network("Could not connect to server".into()),
            FlatpakError::Other("No such ref".into()),
            FlatpakError::MissingRuntime("the runtime was not found".into()),
        ] {
            let what = format!("{error:?}");
            let dir = tempfile::tempdir().unwrap();
            let file = dir.path().join("jobs");
            let f = fake();
            f.fail_next(error);
            let first = file_store(f, &file).with_going_down(Box::new(|| true));
            first.install(RACER, admin(), &mut |_| {});
            first.install(PUZZLE, admin(), &mut |_| {});
            let events = drain(&first);
            assert_eq!(finished(&events), [], "{what}: nothing is told as failed");
            assert_eq!(drain(&first), [], "{what}: the next one is not started");
            drop(first);

            let jobs = file_store(fake(), &file).list_jobs();
            assert_eq!(jobs.len(), 2, "{what}");
            for job in jobs {
                assert_eq!(job.status, Some(JobStatus::Failed), "{what}: {}", job.app);
                assert_eq!(job.reason, Reason::Interrupted, "{what}: {}", job.app);
            }
        }
    }

    #[test]
    fn an_error_the_network_cannot_cause_stays_itself_while_the_system_goes_down() {
        for (error, status, reason) in [
            (
                FlatpakError::DiskFull("no space".into()),
                JobStatus::DiskFull,
                Reason::None,
            ),
            (
                FlatpakError::Refused(RefusedFor::Length, "too long".into()),
                JobStatus::Refused,
                Reason::OverrideFull,
            ),
            (
                FlatpakError::Signature("bad signature".into()),
                JobStatus::Signature,
                Reason::None,
            ),
        ] {
            let said = error.detail().to_owned();
            let dir = tempfile::tempdir().unwrap();
            let file = dir.path().join("jobs");
            let f = fake();
            f.fail_next(error);
            let first = file_store(f, &file).with_going_down(Box::new(|| true));
            let (_, id) = first.install(RACER, admin(), &mut |_| {});
            assert_eq!(finished(&drain(&first)), [(id.clone(), status)]);
            drop(first);

            let job = job_of(&file_store(fake(), &file), &id);
            assert_eq!(
                (job.status, job.reason, job.detail),
                (Some(status), reason, said)
            );
        }
    }

    #[test]
    fn a_job_the_player_stopped_stays_stopped_while_the_system_goes_down() {
        for pause in [true, false] {
            let dir = tempfile::tempdir().unwrap();
            let file = dir.path().join("jobs");
            let f = fake().with_transfer(1000, &[(10, 100), (40, 400), (100, 1000)]);
            let first = Arc::new(file_store(f, &file).with_going_down(Box::new(|| true)));
            let (_, id) = first.install(RACER, admin(), &mut |_| {});
            {
                let (store, id) = (Arc::downgrade(&first), id.clone());
                first.flatpak.at_step(1, move || {
                    let store = store.upgrade().expect("the store that runs the job");
                    let status = if pause {
                        store.pause_job(&id, &mut |_| {})
                    } else {
                        store.cancel_job(&id, &mut |_| {})
                    };
                    assert_eq!(status, Status::Ok);
                });
            }
            drain(&first);
            drop(first);

            let job = job_of(&file_store(fake(), &file), &id);
            let want = if pause {
                (JobState::Paused, None)
            } else {
                (JobState::Finished, Some(JobStatus::Cancelled))
            };
            assert_eq!((job.state, job.status), want);
            assert_ne!(job.reason, Reason::Interrupted);
        }
    }

    #[test]
    fn a_running_job_is_interrupted_unless_flatpak_finished_it() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        let racer = "org.ruya.Racer";
        // (kind, the app is installed when the service is back, expected status, interrupted)
        let cases = [
            (JobKind::Install, false, JobStatus::Failed, true),
            (JobKind::Install, true, JobStatus::Ok, false),
            (JobKind::Remove, true, JobStatus::Failed, true),
            (JobKind::Remove, false, JobStatus::Ok, false),
            // Nothing in the installed set tells an update or a rollback from its absence.
            (JobKind::Update, true, JobStatus::Failed, true),
            (JobKind::Rollback, true, JobStatus::Failed, true),
        ];
        for (kind, installed, status, interrupted) in cases {
            left_behind(&file, kind, JobState::Running, racer);
            let f = if installed {
                fake().with_installed("ruyaos", racer, 1)
            } else {
                fake()
            };
            let s = file_store(f, &file);
            let jobs = s.list_jobs();
            let what = format!("{kind:?} with the app installed: {installed}");
            assert_eq!(jobs.len(), 1, "{what}");
            assert_eq!(jobs[0].state, JobState::Finished, "{what}");
            assert_eq!(jobs[0].status, Some(status), "{what}");
            assert_eq!(
                jobs[0].reason.as_str(),
                if interrupted { "interrupted" } else { "" },
                "{what}"
            );
        }
    }

    #[test]
    fn an_unreadable_installed_set_assumes_nothing_was_finished() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        left_behind(&file, JobKind::Install, JobState::Running, "org.ruya.Racer");
        let f = fake().with_installed("ruyaos", "org.ruya.Racer", 1);
        f.set_installed_fails(true);
        let s = Store::with_jobs_file(f, file.clone());
        let jobs = s.list_jobs();
        assert_eq!(jobs[0].status, Some(JobStatus::Failed));
        assert_eq!(jobs[0].reason, Reason::Interrupted);
    }

    #[test]
    fn the_settled_state_is_written_so_a_second_restart_agrees() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        left_behind(&file, JobKind::Install, JobState::Running, "org.ruya.Racer");
        let first = file_store(fake(), &file);
        let settled = first.list_jobs();
        drop(first);
        // The app appearing later does not turn the old interruption into a success.
        let second = file_store(fake().with_installed("ruyaos", "org.ruya.Racer", 1), &file);
        assert_eq!(second.list_jobs(), settled);
    }

    #[test]
    fn recovery_leaves_the_jobs_of_this_run_alone() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        left_behind(
            &file,
            JobKind::Install,
            JobState::Running,
            "org.ruya.Puzzle",
        );
        let s = file_store(fake(), &file);
        // The shell is faster than the first ListJobs: a new job is queued before it.
        let (status, id) = s.install("org.ruya.Racer", admin(), &mut |_| {});
        assert_eq!((status, id.as_str()), (Status::Ok, "job-8"));
        let jobs = s.list_jobs();
        assert_eq!(jobs.len(), 2);
        assert_eq!(
            jobs[0].status,
            Some(JobStatus::Failed),
            "the old job is settled"
        );
        assert_eq!(
            jobs[1].state,
            JobState::Queued,
            "the new one is still ahead"
        );
        assert_eq!(jobs[1].reason, Reason::None);
        drain(&s);
        assert_eq!(s.list_jobs()[1].status, Some(JobStatus::Ok));
    }

    #[test]
    fn the_start_settles_the_jobs_of_the_last_run_without_a_client_asking() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        left_behind(&file, JobKind::Install, JobState::Running, "org.ruya.Racer");
        let f = fake().with_installed("ruyaos", "org.ruya.Racer", 1);
        let s = Store::with_jobs_file(f, file.clone());
        s.start(&mut |_| {});
        let on_disk = jobs::table_file(&file).load::<JobInfo>().jobs;
        assert_eq!(on_disk[0].status, Some(JobStatus::Ok));
    }

    #[test]
    fn only_the_newest_finished_jobs_are_listed() {
        let s = store(fake());
        for _ in 0..(jobs::FINISHED_KEPT + 5) {
            s.install("org.ruya.Racer", admin(), &mut |_| {});
            drain(&s);
            s.uninstall("org.ruya.Racer", false, &mut |_| {});
            drain(&s);
        }
        let list = s.list_jobs();
        assert_eq!(list.len(), jobs::FINISHED_KEPT);
        let last = list.last().unwrap();
        assert_eq!(last.id, format!("job-{}", 2 * (jobs::FINISHED_KEPT + 5)));
    }

    const RICH: &str = r#"<components origin="ruyaos"><component type="desktop-application">
      <id>org.ruya.Racer</id><name>Turbo Racer</name>
      <project_license>MIT</project_license>
      <categories><category>Game</category></categories>
      <screenshots><screenshot type="default"><image type="source" width="800">https://x/1.png</image></screenshot></screenshots>
      <releases><release version="1.5.0" timestamp="1709251200"><description><p>New.</p></description></release></releases>
    </component></components>"#;

    #[test]
    fn the_record_carries_version_sizes_licence_and_categories() {
        let s = store(
            FakeFlatpak::default()
                .with_remote("ruyaos", "RuyaOS", true)
                .with_app("ruyaos", "org.ruya.Racer", 5_000_000)
                .with_download_size("org.ruya.Racer", 1_500_000)
                .with_appstream("ruyaos", RICH),
        );
        let racer = &s.search("racer", &ANY)[0];
        assert_eq!(racer.download_size, 1_500_000);
        assert_eq!(racer.version, "1.5.0");
        assert_eq!(racer.release_date, 1_709_251_200);
        assert_eq!(racer.license, "MIT");
        assert_eq!(racer.categories, ["Game"]);
        assert_eq!(racer.installed_version, "", "not installed");
        let got = s.get_app("org.ruya.Racer").1;
        assert_eq!(got.release_notes, "New.");
        assert_eq!(got.screenshots[0].image, "https://x/1.png");
    }

    /// RUY-1685: four apps of one remote: one plays two known systems and names an unknown one, one
    /// writes a malformed value, one names nothing, and an installed app no remote offers.
    const EMULATORS: &str = r#"<components origin="ruyaos">
      <component type="desktop-application"><id>org.ruya.Emu</id><name>Emu</name>
        <custom><value key="x-ruya-systems">snes, n64 ,nes,snes</value></custom></component>
      <component type="desktop-application"><id>org.ruya.Bad</id><name>Bad</name>
        <custom><value key="x-ruya-systems">nes,,snes</value></custom></component>
      <component type="desktop-application"><id>org.ruya.Plain</id><name>Plain</name></component>
    </components>"#;

    const TWO_SYSTEMS: &str = "[[system]]\nid = \"nes\"\nname = \"NES\"\nlibretro = \"Nintendo - Nintendo Entertainment System\"\n\
         [[system]]\nid = \"snes\"\nname = \"SNES\"\nlibretro = \"Nintendo - Super Nintendo Entertainment System\"\n";

    fn emulators(systems: Option<Systems>) -> Store<FakeFlatpak> {
        let s = Store::new(
            FakeFlatpak::default()
                .with_remote("ruyaos", "RuyaOS", true)
                .with_app("ruyaos", "org.ruya.Emu", 1)
                .with_app("ruyaos", "org.ruya.Bad", 1)
                .with_app("ruyaos", "org.ruya.Plain", 1)
                .with_installed("gone", "org.ruya.Unoffered", 1)
                .with_appstream("ruyaos", EMULATORS),
        )
        .with_systems(systems);
        s.refresh().unwrap();
        s
    }

    #[test]
    fn an_apps_systems_are_its_declared_known_ids_through_the_one_validator() {
        let s = emulators(Some(Systems::parse(TWO_SYSTEMS).unwrap()));
        let systems = |id: &str| s.get_app(id).1.systems;
        assert_eq!(
            systems("org.ruya.Emu"),
            ["snes", "nes"],
            "the value's order, an unknown id dropped, each once"
        );
        assert!(
            systems("org.ruya.Bad").is_empty(),
            "malformed: refused whole"
        );
        assert!(systems("org.ruya.Plain").is_empty(), "no value");
        assert!(
            systems("org.ruya.Unoffered").is_empty(),
            "no remote offers it"
        );
        let listed = s.search("", &ANY);
        let emu = listed.iter().find(|a| a.id == "org.ruya.Emu").unwrap();
        assert_eq!(emu.systems, ["snes", "nes"], "the lists carry it too");
    }

    #[test]
    fn without_a_systems_file_no_app_plays_a_system() {
        let s = emulators(None);
        assert!(s.search("", &ANY).iter().all(|a| a.systems.is_empty()));
    }

    #[test]
    fn the_installed_version_is_flatpaks_or_the_catalogues_when_up_to_date() {
        let flat = || {
            FakeFlatpak::default()
                .with_remote("ruyaos", "RuyaOS", true)
                .with_app("ruyaos", "org.ruya.Racer", 5_000_000)
                .with_installed("ruyaos", "org.ruya.Racer", 5_000_000)
                .with_appstream("ruyaos", RICH)
        };
        let s = store(flat().with_installed_version("org.ruya.Racer", "1.4.2"));
        assert_eq!(s.get_app("org.ruya.Racer").1.installed_version, "1.4.2");
        let s = store(flat());
        assert_eq!(s.get_app("org.ruya.Racer").1.installed_version, "1.5.0");
        let s = store(flat().with_update("org.ruya.Racer"));
        assert_eq!(
            s.get_app("org.ruya.Racer").1.installed_version,
            "",
            "an update is waiting: the catalogue's version is not the installed one"
        );
    }

    #[test]
    fn an_outside_removal_clears_the_installed_version() {
        let s = store(
            FakeFlatpak::default()
                .with_remote("ruyaos", "RuyaOS", true)
                .with_app("ruyaos", "org.ruya.Racer", 5_000_000)
                .with_installed("ruyaos", "org.ruya.Racer", 5_000_000)
                .with_installed_version("org.ruya.Racer", "1.4.2")
                .with_appstream("ruyaos", RICH),
        );
        assert_eq!(s.get_app("org.ruya.Racer").1.installed_version, "1.4.2");
        s.flatpak.remove_installed("org.ruya.Racer");
        assert!(s.list_installed(&mut |_| {}).is_empty());
        let app = s.get_app("org.ruya.Racer").1;
        assert!(!app.installed);
        assert_eq!(
            app.installed_version, "",
            "no stale version after an outside removal"
        );
    }

    // ---- Permissions (RUY-744) ----

    const STREAM: &str = "org.ruya.Stream";
    /// Its home files in part: `home` is the global's (the floor takes it), `xdg-download` stays,
    /// so the key is the app's and an admin's withdrawal of it negates `xdg-download` alone.
    const STREAM_META: &str = "[Application]\nname=org.ruya.Stream\n\n[Context]\nshared=network;\nsockets=wayland;pulseaudio;\ndevices=all;\nfilesystems=home;xdg-download;\n";

    fn perm_store(f: FakeFlatpak) -> Store<FakeFlatpak> {
        store(
            f.with_app("ruyaos", STREAM, 1)
                .with_installed("ruyaos", STREAM, 1)
                .with_metadata(STREAM, STREAM_META),
        )
    }

    fn strings(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| (*s).to_owned()).collect()
    }

    fn none(_: Event) {}

    #[test]
    fn get_permissions_without_and_with_an_override() {
        let s = perm_store(fake());
        let (status, p) = s.get_permissions(STREAM, &mut none);
        assert_eq!(status, Status::Ok);
        assert_eq!(
            p.effective,
            strings(&["network", "home-files", "all-devices", "audio"])
        );
        assert!(p.withdrawn.is_empty());
        assert_eq!(
            p.withdrawable,
            strings(&["network", "home-files", "all-devices"])
        );

        assert_eq!(
            s.withdraw_permission(STREAM, "network", true, &mut none),
            Status::Ok
        );
        // Re-read from the override flatpak wrote.
        assert_eq!(
            s.flatpak.override_of(STREAM),
            "[Context]\nshared=!network;\n"
        );
        let (_, p) = s.get_permissions(STREAM, &mut none);
        assert_eq!(
            p.effective,
            strings(&["home-files", "all-devices", "audio"])
        );
        assert_eq!(p.withdrawn, strings(&["network"]));
    }

    // ---- A `.play` app (RUY-854): a normal system-installation app from the console's own remote ----

    const PLAY: &str = "play.com.example.game";
    const PLAY_REMOTE: &str = ruya_flatpak::PLAY_REMOTE;
    /// What the importer's generated metadata holds for a package that asks for the network, all
    /// devices and USB drives (05 section 8): the always-granted lines and the three requests.
    const PLAY_META: &str = "[Application]
name=play.com.example.game

[Context]
shared=ipc;network;
sockets=wayland;pulseaudio;
devices=dri;all;
filesystems=/run/media:ro;
";

    /// A store that started before the `.play` app was installed (by `ruya-play`, not the Store).
    fn play_store() -> Store<FakeFlatpak> {
        let s = perm_store(fake().with_installed_metadata(PLAY, PLAY_META));
        s.flatpak.add_installed(PLAY_REMOTE, PLAY, 9_000_000);
        s
    }

    // ---- Play1 owns a `.play` app's mutations (RUY-1244) ----

    /// Every method that queues a transaction answers `play-managed` for `id` and queues nothing:
    /// no job, no Flatpak command.
    fn assert_play_managed(s: &Store<FakeFlatpak>, id: &str) {
        for (method, (status, job)) in [
            ("install", s.install(id, admin(), &mut none)),
            ("update", s.update(id, admin(), &mut none)),
            ("uninstall", s.uninstall(id, true, &mut none)),
            ("rollback", s.rollback(id, "abcdef123456", true, &mut none)),
        ] {
            assert_eq!(status, Status::PlayManaged, "{method}");
            assert_eq!(job, "", "{method}: no job");
        }
        assert!(!s.run_next(&mut none), "nothing is queued");
        assert!(s.flatpak.ran().is_empty(), "no Flatpak command ran");
        assert_eq!(Status::PlayManaged.as_str(), "play-managed");
    }

    #[test]
    fn a_play_app_the_catalogue_read_is_refused_by_every_mutation() {
        let s = store(
            fake()
                .with_installed(PLAY_REMOTE, PLAY, 9_000_000)
                .with_update(PLAY),
        );
        assert_play_managed(&s, PLAY);
    }

    #[test]
    fn a_play_app_installed_behind_the_stores_back_is_refused_too() {
        let s = play_store();
        assert_play_managed(&s, PLAY);
    }

    #[test]
    fn a_play_app_is_refused_before_the_other_checks() {
        // No update is available: still `play-managed`, not `no-update`.
        let s = store(fake().with_installed(PLAY_REMOTE, PLAY, 9_000_000));
        assert!(!s.get_app(PLAY).1.update_available);
        assert_play_managed(&s, PLAY);
    }

    #[test]
    fn an_app_of_another_origin_or_with_none_read_is_not_a_play_app() {
        // `.play` is a real top-level domain: Flathub may ship a `play.*` app, and an origin the
        // listing did not give is not proof of anything.
        const HUB: &str = "play.org.example.hub";
        const UNREAD: &str = "play.org.example.unread";
        let s = store(
            fake()
                .with_installed("flathub", HUB, 1)
                .with_installed("", UNREAD, 1)
                .with_installed(PLAY_REMOTE, PLAY, 1)
                .with_update(HUB)
                .with_update(UNREAD),
        );
        for id in [HUB, UNREAD] {
            assert_eq!(
                s.update(id, admin(), &mut none).0,
                Status::Ok,
                "{id}: update"
            );
            drain(&s);
            assert_eq!(
                s.rollback(id, "abcdef123456", true, &mut none).0,
                Status::Ok,
                "{id}: rollback"
            );
            drain(&s);
            assert_eq!(
                s.uninstall(id, false, &mut none).0,
                Status::Ok,
                "{id}: uninstall"
            );
            drain(&s);
        }
        assert_eq!(s.flatpak.ran().len(), 6);
        // The `.play` app next to them is still refused.
        assert_eq!(s.uninstall(PLAY, false, &mut none).0, Status::PlayManaged);
    }

    #[test]
    fn a_play_app_play1_removed_is_still_play1s_to_install() {
        // `Play1.Remove` only runs `flatpak uninstall`: the commit stays in the local remote, which
        // the catalogue still lists, so the app is offered with no origin to read. Installing it
        // through the Store would bypass installed.json and the trust record (first version of
        // this test took the Store's own `not-installed` for it, which left that door open).
        let local = fake().with_remote(PLAY_REMOTE, "Installed from packages", true);
        let s = store(local.with_app(PLAY_REMOTE, PLAY, 1));
        assert!(!s.get_app(PLAY).1.installed);
        assert_play_managed(&s, PLAY);
        // Installed, then removed behind the Store's back (what Play1.Remove does): the same.
        s.flatpak.add_installed(PLAY_REMOTE, PLAY, 1);
        assert_play_managed(&s, PLAY);
        s.flatpak.remove_installed(PLAY);
        assert_play_managed(&s, PLAY);
        // An app the local remote does not offer at all stays unknown, and a `play.*` app offered
        // by another remote is the Store's.
        assert_eq!(
            s.install("play.org.example.nope", admin(), &mut none).0,
            Status::UnknownApp
        );
        let hub = store(fake().with_app("flathub", "play.org.example.hub", 1));
        assert_eq!(
            hub.install("play.org.example.hub", admin(), &mut none).0,
            Status::Ok
        );
    }

    fn writes(s: &Store<FakeFlatpak>) -> Vec<Vec<String>> {
        s.flatpak.override_runs()
    }

    #[test]
    fn a_play_app_installed_while_the_service_runs_has_its_permissions_listed() {
        let s = play_store();
        let mut events = Vec::new();
        let (status, p) = s.get_permissions(PLAY, &mut |e| events.push(e));
        assert_eq!(status, Status::Ok);
        assert_eq!(
            p.effective,
            strings(&["network", "host-files", "all-devices", "audio"])
        );
        assert!(p.withdrawn.is_empty());
        assert_eq!(
            p.withdrawable,
            strings(&["network", "host-files", "all-devices"])
        );
        assert_eq!(
            events,
            [Event::InstalledChanged],
            "the list the shell holds changed"
        );
        let ids: Vec<_> = s
            .list_installed(&mut none)
            .into_iter()
            .map(|a| a.id)
            .collect();
        assert!(ids.iter().any(|i| i == PLAY), "{ids:?}");
        // A Standard profile reads them, as for any app.
        assert_eq!(s.get_permissions(PLAY, &mut none).0, Status::Ok);
    }

    #[test]
    fn withdrawing_from_a_play_app_runs_the_override_of_each_key() {
        let s = play_store();
        for key in ["network", "all-devices", "host-files"] {
            assert_eq!(
                s.withdraw_permission(PLAY, key, true, &mut none),
                Status::Ok,
                "{key}"
            );
        }
        assert_eq!(
            writes(&s),
            [
                strings(&["override", "--system", "--unshare=network", PLAY]),
                // The metadata names the GPU already: only the controllers are put back.
                strings(&[
                    "override",
                    "--system",
                    "--nodevice=all",
                    "--device=input",
                    PLAY
                ]),
                strings(&["override", "--system", "--nofilesystem=/run/media", PLAY]),
            ]
        );
        let (_, p) = s.get_permissions(PLAY, &mut none);
        assert_eq!(p.effective, strings(&["audio", "gamepad"]));
        assert_eq!(
            p.withdrawn,
            strings(&["network", "host-files", "all-devices"])
        );
        // Only an admin changes them, here as for every app.
        assert_eq!(
            s.withdraw_permission(PLAY, "audio", true, &mut none),
            Status::NotWithdrawable
        );
        assert_eq!(
            s.restore_permission(PLAY, "network", false, &mut none),
            Status::Forbidden
        );
    }

    #[test]
    fn a_play_apps_withdrawal_survives_its_metadata_being_written_again() {
        // A re-commit (ADR-038) writes the generated metadata again; the override is a file of
        // its own that Flatpak keeps across the update, so the withdrawal stays.
        let s = play_store();
        s.withdraw_permission(PLAY, "network", true, &mut none);
        s.flatpak.set_installed_metadata(
            PLAY,
            &format!(
                "{PLAY_META}features=multiarch;
[Extension org.ruyaos.Play.Launcher]
directory=launcher
"
            ),
        );
        let (status, p) = s.get_permissions(PLAY, &mut none);
        assert_eq!(status, Status::Ok);
        assert_eq!(p.withdrawn, strings(&["network"]));
        assert!(!p.effective.iter().any(|k| k == "network"));
        // The key still comes back with a restore, from the metadata as it is now.
        assert_eq!(
            s.restore_permission(PLAY, "network", true, &mut none),
            Status::Ok
        );
        assert!(s
            .get_permissions(PLAY, &mut none)
            .1
            .effective
            .iter()
            .any(|k| k == "network"));
    }

    #[test]
    fn each_withdrawal_runs_its_argument_list() {
        let s = perm_store(fake());
        for key in ["network", "all-devices", "home-files"] {
            assert_eq!(
                s.withdraw_permission(STREAM, key, true, &mut none),
                Status::Ok,
                "{key}"
            );
        }
        let writes = writes(&s);
        assert_eq!(
            writes,
            [
                strings(&["override", "--system", "--unshare=network", STREAM]),
                strings(&[
                    "override",
                    "--system",
                    "--nodevice=all",
                    "--device=input",
                    "--device=dri",
                    STREAM
                ]),
                strings(&[
                    "override",
                    "--system",
                    "--nofilesystem=xdg-download",
                    STREAM
                ]),
            ]
        );
        let (_, p) = s.get_permissions(STREAM, &mut none);
        // The controllers stay with the app.
        assert_eq!(p.effective, strings(&["audio", "gamepad"]));
        assert_eq!(
            p.withdrawn,
            strings(&["network", "home-files", "all-devices"])
        );
        // Withdrawn already: nothing runs again.
        let before = s.flatpak.override_runs().len();
        assert_eq!(
            s.withdraw_permission(STREAM, "network", true, &mut none),
            Status::Ok
        );
        assert_eq!(s.flatpak.override_runs().len(), before);
    }

    #[test]
    fn a_withdrawal_never_grants() {
        let s = perm_store(fake());
        // The app does not ask for these: an override could only add them.
        for key in ["host-files", "session-bus", "gamepad"] {
            assert_eq!(
                s.withdraw_permission(STREAM, key, true, &mut none),
                Status::Invalid,
                "{key}"
            );
            assert_eq!(
                s.restore_permission(STREAM, key, true, &mut none),
                Status::Invalid,
                "{key}"
            );
        }
        assert_eq!(
            s.withdraw_permission(STREAM, "camera", true, &mut none),
            Status::Invalid
        );
        assert_eq!(s.flatpak.override_of(STREAM), "", "nothing was written");
    }

    #[test]
    fn audio_and_gamepad_are_not_withdrawable_and_the_session_bus_is_the_consoles() {
        let id = "org.ruya.Everything";
        let s = store(
            fake()
                .with_app("ruyaos", id, 1)
                .with_installed("ruyaos", id, 1)
                .with_metadata(
                    id,
                    "[Context]\nsockets=pulseaudio;session-bus;\ndevices=input;\n",
                ),
        );
        for key in ["audio", "gamepad"] {
            assert_eq!(
                s.withdraw_permission(id, key, true, &mut none),
                Status::NotWithdrawable,
                "{key}"
            );
        }
        // The session bus is no fixed refusal any more: the sandbox floor takes it (RUY-1504).
        assert_eq!(
            s.withdraw_permission(id, "session-bus", true, &mut none),
            Status::ConsoleWithdrawn
        );
        assert_eq!(
            s.restore_permission(id, "session-bus", true, &mut none),
            Status::ConsoleWithdrawn
        );
        let (status, p) = s.get_permissions(id, &mut none);
        assert_eq!(status, Status::Ok);
        assert!(p.withdrawable.is_empty());
        assert_eq!(p.console, strings(&["session-bus"]));
        assert!(p.withdrawn.is_empty());
        assert_eq!(p.effective, strings(&["audio", "gamepad"]));
        assert_eq!(s.flatpak.override_of(id), "");
    }

    #[test]
    fn all_devices_is_not_withdrawable_without_device_input() {
        let s = perm_store(fake().with_version(Some("Flatpak 1.14.10")));
        assert_eq!(
            s.withdraw_permission(STREAM, "all-devices", true, &mut none),
            Status::NotWithdrawable
        );
        assert!(!s
            .get_permissions(STREAM, &mut none)
            .1
            .withdrawable
            .contains(&"all-devices".to_owned()));
        let unknown = perm_store(fake().with_version(None));
        assert_eq!(
            unknown.withdraw_permission(STREAM, "all-devices", true, &mut none),
            Status::NotWithdrawable
        );
    }

    #[test]
    fn changes_are_for_admins_and_reading_is_for_everyone() {
        let s = perm_store(fake());
        assert_eq!(
            s.withdraw_permission(STREAM, "network", false, &mut none),
            Status::Forbidden
        );
        assert_eq!(
            s.restore_permission(STREAM, "network", false, &mut none),
            Status::Forbidden
        );
        assert_eq!(
            s.reset_permissions(STREAM, false, &mut none),
            Status::Forbidden
        );
        assert_eq!(s.flatpak.override_of(STREAM), "");
        assert!(s.flatpak.override_runs().is_empty());
        assert_eq!(s.get_permissions(STREAM, &mut none).0, Status::Ok);
    }

    #[test]
    fn only_installed_apps_with_valid_ids() {
        let s = perm_store(fake());
        // In the catalogue, not installed.
        assert_eq!(
            s.get_permissions("org.ruya.Puzzle", &mut none).0,
            Status::UnknownApp
        );
        assert_eq!(
            s.withdraw_permission("org.ruya.Puzzle", "network", true, &mut none),
            Status::UnknownApp
        );
        assert_eq!(
            s.reset_permissions("org.nope.Missing", true, &mut none),
            Status::UnknownApp
        );
        assert_eq!(s.get_permissions("--user", &mut none).0, Status::Invalid);
        // Removed outside the Store: Flatpak is read first, and the correction is announced.
        s.flatpak.remove_installed(STREAM);
        let mut events = Vec::new();
        assert_eq!(
            s.get_permissions(STREAM, &mut |e| events.push(e)).0,
            Status::UnknownApp
        );
        assert_eq!(events, [Event::InstalledChanged]);
    }

    #[test]
    fn restore_gives_one_key_back_and_keeps_the_others() {
        let s = perm_store(fake());
        s.withdraw_permission(STREAM, "network", true, &mut none);
        s.withdraw_permission(STREAM, "all-devices", true, &mut none);
        assert_eq!(
            s.restore_permission(STREAM, "network", true, &mut none),
            Status::Ok
        );
        let (_, p) = s.get_permissions(STREAM, &mut none);
        assert_eq!(p.withdrawn, strings(&["all-devices"]));
        assert!(p.effective.contains(&"network".to_owned()));
        // The override holds the remaining withdrawal only: nothing positive was written for network.
        assert_eq!(
            s.flatpak.override_of(STREAM),
            "[Context]\ndevices=!all;input;dri;\n"
        );
        // Not withdrawn: ok, and nothing is written.
        let before = s.flatpak.override_of(STREAM);
        assert_eq!(
            s.restore_permission(STREAM, "home-files", true, &mut none),
            Status::Ok
        );
        assert_eq!(s.flatpak.override_of(STREAM), before);
        // The last one: no override left.
        s.restore_permission(STREAM, "all-devices", true, &mut none);
        assert_eq!(s.flatpak.override_of(STREAM), "");
        assert!(s.get_permissions(STREAM, &mut none).1.withdrawn.is_empty());
    }

    /// Runs `call` on a thread of its own and gives it up to half a second: long enough for an
    /// unlocked call to finish, so a missing lock shows. Returns the thread, to be joined.
    fn meanwhile<T: Send + 'static>(
        call: impl FnOnce() -> T + Send + 'static,
    ) -> std::thread::JoinHandle<T> {
        let (done, finished) = std::sync::mpsc::channel();
        let thread = std::thread::spawn(move || {
            let result = call();
            let _ = done.send(());
            result
        });
        let _ = finished.recv_timeout(std::time::Duration::from_millis(500));
        thread
    }

    /// A restore of the network of `STREAM`, whose override withdraws the network and the home
    /// files, with `call` run on a thread of its own at the moment `at` hooks into the fake
    /// (`after_next_show_override`: the restore has read the override and not written it yet).
    /// The restore finishes; returns the store and what `call` answered.
    fn restore_with_a_call_meanwhile<T: Send + 'static>(
        at: impl FnOnce(&FakeFlatpak, Box<dyn FnOnce() + Send>),
        call: impl FnOnce(std::sync::Arc<Store<FakeFlatpak>>) -> T + Send + 'static,
    ) -> (std::sync::Arc<Store<FakeFlatpak>>, T) {
        let s = std::sync::Arc::new(perm_store(fake()));
        s.withdraw_permission(STREAM, "network", true, &mut none);
        s.withdraw_permission(STREAM, "home-files", true, &mut none);
        let (other, (send, receive)) = (s.clone(), std::sync::mpsc::channel());
        at(
            &s.flatpak,
            Box::new(move || {
                let _ = send.send(meanwhile(move || call(other)));
            }),
        );
        assert_eq!(
            s.restore_permission(STREAM, "network", true, &mut none),
            Status::Ok
        );
        let answer = receive.recv().unwrap().join().unwrap();
        (s, answer)
    }

    #[test]
    fn a_change_that_comes_during_a_restore_waits_for_it() {
        // Between the restore's read of the override and its reset, the devices are withdrawn
        // from another thread (a second page, or root).
        let (s, withdrawal) = restore_with_a_call_meanwhile(
            |flatpak, hook| flatpak.after_next_show_override(hook),
            |other| other.withdraw_permission(STREAM, "all-devices", true, &mut none),
        );
        assert_eq!(withdrawal, Status::Ok);
        // Both answered ok, so both hold: the reset did not take the devices' withdrawal away.
        let (_, p) = s.get_permissions(STREAM, &mut none);
        assert_eq!(p.withdrawn, strings(&["home-files", "all-devices"]));
        assert!(p.effective.contains(&"network".to_owned()));
    }

    #[test]
    fn two_reads_do_not_wait_for_each_other() {
        // Each read of the override waits inside the fake until the other is inside too: a read
        // that queued behind the other (a lock held across the reads) never meets it.
        let s = std::sync::Arc::new(perm_store(fake()));
        let meeting = s.flatpak.readers_meet(2, std::time::Duration::from_secs(5));
        let reads: Vec<_> = (0..2)
            .map(|_| {
                let s = s.clone();
                std::thread::spawn(move || s.get_permissions(STREAM, &mut none).0)
            })
            .collect();
        for read in reads {
            assert_eq!(read.join().unwrap(), Status::Ok);
        }
        assert!(
            meeting.met(),
            "both reads were reading the override at once"
        );
    }

    /// Runs `read` after a restore of the network has read the override of `STREAM` and has not
    /// written it yet, and returns its answer once the restore is done. Before the restore the
    /// override withdraws the network and the home files; after it only the home files.
    fn read_between_a_restores_steps<T: Send + 'static>(
        read: impl FnOnce(std::sync::Arc<Store<FakeFlatpak>>) -> T + Send + 'static,
    ) -> T {
        restore_with_a_call_meanwhile(|flatpak, hook| flatpak.after_next_show_override(hook), read)
            .1
    }

    #[test]
    fn a_read_that_comes_during_a_restore_never_sees_it_half_done() {
        let (status, p) = read_between_a_restores_steps(|s| s.get_permissions(STREAM, &mut none));
        assert_eq!(status, Status::Ok);
        assert_eq!(
            p.withdrawn,
            strings(&["home-files"]),
            "the override after the restore, not the one before it (the network withdrawn too)"
        );
    }

    #[test]
    fn a_batch_that_comes_during_a_restore_never_sees_it_half_done() {
        let (status, counts) = read_between_a_restores_steps(|s| s.withdrawn_counts(&mut none));
        assert_eq!(status, Status::Ok);
        assert_eq!(counts, BTreeMap::from([(STREAM.to_owned(), 1)]));
    }

    // ---- GetWithdrawnCounts (RUY-1190) ----

    const ROCKET: &str = "org.ruya.Rocket";
    const BROKEN: &str = "org.ruya.Broken";

    /// Five apps installed: `STREAM` with the network and the devices withdrawn, `Racer` (network)
    /// and `ROCKET` (network, with an override that withdraws nothing), no override on the first;
    /// `BROKEN` has an override and no readable metadata; `Puzzle` is not installed.
    fn counted_store() -> Store<FakeFlatpak> {
        let s = store(
            fake()
                .with_app("ruyaos", STREAM, 1)
                .with_installed("ruyaos", STREAM, 1)
                .with_metadata(STREAM, STREAM_META)
                .with_installed("ruyaos", "org.ruya.Racer", 1)
                .with_installed("ruyaos", ROCKET, 1)
                .with_installed_metadata(ROCKET, "[Context]\nshared=network;\n")
                .with_override(ROCKET, "[Environment]\nFOO=bar\n")
                .with_installed("ruyaos", BROKEN, 1)
                .with_override(BROKEN, "[Context]\nshared=!network;\n"),
        );
        s.withdraw_permission(STREAM, "network", true, &mut none);
        s.withdraw_permission(STREAM, "all-devices", true, &mut none);
        s
    }

    #[test]
    fn the_batch_counts_the_withdrawn_keys_of_each_app_by_the_rule_of_get_permissions() {
        let s = counted_store();
        let (shows, lists, metadata) = (
            s.flatpak.override_reads().len(),
            s.flatpak.installed_reads(),
            s.flatpak.installed_metadata_reads().len(),
        );
        let (status, counts) = s.withdrawn_counts(&mut none);
        assert_eq!(status, Status::Ok);
        // Only the app with withdrawn keys; the one whose override withdraws nothing and the one
        // whose metadata cannot be read are left out.
        assert_eq!(counts, BTreeMap::from([(STREAM.to_owned(), 2)]));
        // The cost of the batch: one `flatpak list`, no override read on its own for any app,
        // the metadata of the apps that have an override only (not Racer's).
        assert_eq!(s.flatpak.installed_reads() - lists, 1);
        assert_eq!(s.flatpak.override_reads().len(), shows);
        let mut asked = s.flatpak.installed_metadata_reads()[metadata..].to_vec();
        asked.sort();
        assert_eq!(asked, [BROKEN, ROCKET, STREAM]);
        // One rule: each count is the length of what GetPermissions calls withdrawn.
        for id in [STREAM, "org.ruya.Racer", ROCKET] {
            let (_, p) = s.get_permissions(id, &mut none);
            assert_eq!(
                counts.get(id).copied().unwrap_or(0) as usize,
                p.withdrawn.len(),
                "{id}"
            );
        }
    }

    #[test]
    fn the_batch_reads_the_installed_set_first_and_announces_a_correction() {
        let s = counted_store();
        s.flatpak.remove_installed(STREAM);
        let mut events = Vec::new();
        let (status, counts) = s.withdrawn_counts(&mut |e| events.push(e));
        assert_eq!(status, Status::Ok);
        assert!(
            counts.is_empty(),
            "an app that is gone has no count: {counts:?}"
        );
        assert_eq!(events, [Event::InstalledChanged]);
    }

    #[test]
    fn a_batch_that_cannot_read_the_overrides_fails() {
        let s = counted_store();
        s.flatpak.set_override_fails(true);
        assert_eq!(
            s.withdrawn_counts(&mut none),
            (Status::Failed, BTreeMap::new())
        );
    }

    #[test]
    fn the_overrides_are_read_from_their_directory_in_one_pass() {
        let dir = tempfile::tempdir().unwrap();
        // Written by Flatpak or `write_override`; a hidden file, a stray file and a folder are no
        // app's override, and the half-written `<id>.tmp` of a cut write is not `<id>`'s.
        std::fs::write(
            dir.path().join("org.ruya.Stream"),
            "[Context]\nshared=!network;\n",
        )
        .unwrap();
        std::fs::write(dir.path().join("org.ruya.Racer"), "").unwrap();
        std::fs::write(dir.path().join(".org.ruya.Puzzle.tmp"), "[Context]\n").unwrap();
        std::fs::write(dir.path().join("org.ruya.Chess.tmp"), "[Cont").unwrap();
        std::fs::write(dir.path().join("notes.txt"), "x").unwrap();
        std::fs::create_dir(dir.path().join("org.ruya.Folder")).unwrap();
        assert_eq!(
            read_overrides(dir.path()).unwrap(),
            BTreeMap::from([
                (
                    "org.ruya.Stream".to_owned(),
                    "[Context]\nshared=!network;\n".to_owned()
                ),
                ("org.ruya.Racer".to_owned(), String::new()),
                // Under its own name: no installed app is looked up by it.
                ("org.ruya.Chess.tmp".to_owned(), "[Cont".to_owned()),
            ])
        );
        // No override was ever written: no directory yet.
        assert_eq!(
            read_overrides(&dir.path().join("none")).unwrap(),
            BTreeMap::new()
        );
    }

    #[test]
    fn one_override_is_read_from_its_file_and_a_missing_one_is_empty() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join(STREAM), NESTED_FLOOR).unwrap();
        std::fs::write(dir.path().join(ESCAPER), b"\xff\xfe").unwrap();
        assert_eq!(read_override(dir.path(), STREAM).unwrap(), NESTED_FLOOR);
        assert_eq!(read_override(dir.path(), "org.ruya.Gone").unwrap(), "");
        assert!(read_override(dir.path(), ESCAPER).is_err());
    }

    /// Flatpak starts no app from an override that is no keyfile, so nothing is claimed about it.
    #[test]
    fn an_override_that_is_no_keyfile_fails_the_read_and_is_left_out_of_the_counts() {
        let s = perm_store(fake().with_override(STREAM, "no keyfile"));
        assert_eq!(s.get_permissions(STREAM, &mut none).0, Status::Failed);
        assert_eq!(s.withdrawn_counts(&mut none), (Status::Ok, BTreeMap::new()));
    }

    #[test]
    fn a_withdrawal_that_saw_the_app_installed_goes_with_its_uninstall() {
        let s = std::sync::Arc::new(perm_store(fake()));
        assert_eq!(s.uninstall(STREAM, false, &mut none).0, Status::Ok);
        // The withdrawal has read the app and its override; the uninstall runs to its end now.
        let (jobs, (send, receive)) = (s.clone(), std::sync::mpsc::channel());
        s.flatpak.after_next_show_override(move || {
            let _ = send.send(meanwhile(move || jobs.run_next(&mut none)));
        });
        assert_eq!(
            s.withdraw_permission(STREAM, "network", true, &mut none),
            Status::Ok
        );
        assert!(receive.recv().unwrap().join().unwrap(), "the uninstall ran");
        assert_eq!(
            s.flatpak.override_of(STREAM),
            "",
            "no withdrawal outlives the app"
        );
    }

    #[test]
    fn a_restore_whose_write_fails_leaves_the_override_as_it_was() {
        // With an entry written by hand, so "as it was" means the very text.
        let before =
            "[Context]\nshared=!network;\ndevices=!all;input;dri;\n[Environment]\nFOO=bar\n";
        let s = perm_store(fake().with_override(STREAM, before));
        s.flatpak.fail_next_write_override();
        assert_eq!(
            s.restore_permission(STREAM, "network", true, &mut none),
            Status::Failed
        );
        // One write was tried, nothing was reset or added first: no moment without the override.
        assert_eq!(s.flatpak.override_writes().len(), 1);
        assert_eq!(s.flatpak.override_reads(), [STREAM]);
        assert!(s.flatpak.override_runs().is_empty());
        assert_eq!(s.flatpak.override_of(STREAM), before, "nothing is widened");
        assert_eq!(
            s.get_permissions(STREAM, &mut none).1.withdrawn,
            strings(&["network", "all-devices"])
        );
    }

    #[test]
    fn reset_removes_any_override() {
        let s = perm_store(fake());
        s.withdraw_permission(STREAM, "network", true, &mut none);
        s.withdraw_permission(STREAM, "home-files", true, &mut none);
        let runs = s.flatpak.override_runs().len();
        let reads = s.flatpak.override_reads().len();
        assert_eq!(s.reset_permissions(STREAM, true, &mut none), Status::Ok);
        assert_eq!(s.flatpak.override_of(STREAM), "");
        // One read of the override and one write of the whole file (empty: STREAM has no floor).
        assert_eq!(s.flatpak.override_reads()[reads..], [STREAM]);
        assert_eq!(s.flatpak.override_runs().len(), runs);
        assert_eq!(
            s.flatpak.override_writes(),
            vec![(STREAM.to_owned(), String::new())]
        );
        let (_, p) = s.get_permissions(STREAM, &mut none);
        assert!(p.withdrawn.is_empty());
        assert_eq!(
            p.effective,
            strings(&["network", "home-files", "all-devices", "audio"])
        );
        // Without an override: ok all the same, and nothing to write.
        assert_eq!(s.reset_permissions(STREAM, true, &mut none), Status::Ok);
        assert_eq!(s.flatpak.override_writes().len(), 1);
    }

    // ---- The sandbox floor, per app (RUY-1482, ADR-048 A15 amendment (b), (g)) ----

    const ESCAPER: &str = "org.ruya.Escaper";
    /// Asks for one entry of each per-app class, the kept ones and the global's own tokens.
    const ESCAPER_META: &str = "[Application]\nname=org.ruya.Escaper\n\n[Context]\n\
        shared=network;\nsockets=wayland;session-bus;\ndevices=all;\n\
        filesystems=xdg-run/dbus-1;/run/user/1000:ro;/var/run/dbus;~/.config/autostart;\
        xdg-config/systemd;xdg-data/:ro;/var/home/ruya-p1;/var/home:ro;~/.var/app:ro;home;/run/media:ro;/run/ruya-ui:ro;\
        xdg-run/pipewire-0;/run/udev:ro;xdg-download;\n\n\
        [Session Bus Policy]\norg.freedesktop.*=talk\norg.freedesktop.Flatpak=talk\n";
    /// What `ESCAPER`'s floor negates.
    const ESCAPER_FLOOR: &str =
        "[Context]\nfilesystems=!/run/user/1000;!/var/home/ruya-p1;!/var/run/dbus;\
        !xdg-config/systemd;!xdg-data/;!xdg-run/dbus-1;!~/.config/autostart;!~/.var/app;\n\n\
        [Session Bus Policy]\norg.freedesktop.*=none\n";

    fn floor_store(f: FakeFlatpak) -> Store<FakeFlatpak> {
        store(
            f.with_app("ruyaos", ESCAPER, 1)
                .with_metadata(ESCAPER, ESCAPER_META),
        )
    }

    /// The job `queued` named finished with `status`, and the job record's failure text.
    fn job_end(s: &Store<FakeFlatpak>, queued: (Status, String)) -> (Option<JobStatus>, String) {
        assert_eq!(queued.0, Status::Ok);
        drain(s);
        let job = s
            .list_jobs()
            .into_iter()
            .find(|j| j.id == queued.1)
            .expect("the job is listed");
        (job.status, job.detail)
    }

    #[test]
    fn an_install_writes_the_floor_before_it_deploys() {
        let s = std::sync::Arc::new(floor_store(fake().with_progress(&[50, 100])));
        // The override as the deploy finds it: read at the first progress report, after `ready`.
        let (seen, saw) = std::sync::mpsc::channel();
        let flatpak = s.clone();
        s.flatpak.at_step(0, move || {
            let installed = flatpak.flatpak.installed().unwrap();
            let _ = seen.send((
                flatpak.flatpak.override_of(ESCAPER),
                installed.iter().any(|a| a.id == ESCAPER),
            ));
        });
        let job = s.install(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job), (Some(JobStatus::Ok), String::new()));
        assert_eq!(
            saw.recv().unwrap(),
            (ESCAPER_FLOOR.to_owned(), false),
            "the floor is there before the app is"
        );
        assert_eq!(s.flatpak.override_of(ESCAPER), ESCAPER_FLOOR);
        assert_eq!(
            s.flatpak.override_writes(),
            vec![(ESCAPER.to_owned(), ESCAPER_FLOOR.to_owned())]
        );
    }

    #[test]
    fn an_update_and_a_rollback_write_the_floor_of_what_they_deploy_and_keep_the_withdrawals() {
        let s = floor_store(
            fake()
                .with_installed("ruyaos", ESCAPER, 1)
                .with_update(ESCAPER)
                .with_installed_metadata(ESCAPER, "[Context]\nshared=network;\n"),
        );
        assert_eq!(
            s.withdraw_permission(ESCAPER, "network", true, &mut none),
            Status::Ok
        );
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        let with_network = format!(
            "[Context]\nshared=!network;\n{}",
            ESCAPER_FLOOR.trim_start_matches("[Context]\n")
        );
        assert_eq!(s.flatpak.override_of(ESCAPER), with_network);
        // A rollback is an update to a commit: the same hook, from the metadata it deploys.
        s.flatpak.set_metadata(
            ESCAPER,
            "[Context]\nshared=network;\nfilesystems=xdg-run/gvfs;\n",
        );
        let job = s.rollback(ESCAPER, "abcdef123456", true, &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        let over = s.flatpak.override_of(ESCAPER);
        assert!(over.contains("shared=!network;"), "{over}");
        assert!(over.contains("!xdg-run/gvfs;"), "{over}");
        // The earlier floor's negations stay: an override never loses a negation to a deploy.
        assert!(over.contains("!xdg-run/dbus-1;"), "{over}");
    }

    // ---- A grant is a root (RUY-2223, ADR-048 A15 amendment (o)) ----

    const NESTED: &str =
        "[Context]\nshared=network;\nfilesystems=~/Games/Heroic;xdg-documents/x:ro;\n";
    const NESTED_FLOOR: &str =
        "[Context]\nfilesystems=!xdg-documents/x;!~/Games/Heroic;\npersistent=Games;\n";
    const WHOLE: &str = "[Context]\nshared=network;\nfilesystems=~/Games;\n";

    /// `ESCAPER` installed with the metadata `installed` and its floor, an update to `next` there.
    fn nested_store(installed: &str, over: &str, next: &str) -> std::sync::Arc<Store<FakeFlatpak>> {
        std::sync::Arc::new(store(
            fake()
                .with_app("ruyaos", ESCAPER, 1)
                .with_installed("ruyaos", ESCAPER, 1)
                .with_update(ESCAPER)
                .with_installed_metadata(ESCAPER, installed)
                .with_metadata(ESCAPER, next)
                .with_override(ESCAPER, over)
                .with_progress(&[50, 100]),
        ))
    }

    /// Runs the update; the deploy shows as `next` in the installed metadata. Returns the job's
    /// end and the override as the deploy found it.
    fn deploy(
        s: &std::sync::Arc<Store<FakeFlatpak>>,
        next: &'static str,
    ) -> (Option<JobStatus>, String) {
        deploy_with(s, next, |s| s.update(ESCAPER, admin(), &mut none))
    }

    /// The same by the job `queue` queues.
    fn deploy_with(
        s: &std::sync::Arc<Store<FakeFlatpak>>,
        next: &'static str,
        queue: impl FnOnce(&Store<FakeFlatpak>) -> (Status, String),
    ) -> (Option<JobStatus>, String) {
        let (seen, saw) = std::sync::mpsc::channel();
        let flatpak = s.clone();
        s.flatpak.at_step(1, move || {
            let _ = seen.send(flatpak.flatpak.override_of(ESCAPER));
            flatpak.flatpak.set_installed_metadata(ESCAPER, next);
        });
        let job = queue(s);
        (job_end(s, job).0, saw.recv().unwrap())
    }

    #[test]
    fn a_withdrawn_folder_is_the_apps_own_and_outlives_withdraw_restore_and_reset() {
        let s = store(
            fake()
                .with_app("ruyaos", ESCAPER, 1)
                .with_metadata(ESCAPER, NESTED),
        );
        let job = s.install(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR);
        // The private folder is no permission: the home files are the console's withdrawal.
        let p = s.get_permissions(ESCAPER, &mut none).1;
        assert_eq!(p.console, strings(&["home-files"]));
        assert_eq!(p.effective, strings(&["network"]));
        assert!(p.withdrawn.is_empty());
        let private = "persistent=Games;";
        assert_eq!(
            s.withdraw_permission(ESCAPER, "network", true, &mut none),
            Status::Ok
        );
        assert!(s.flatpak.override_of(ESCAPER).contains(private));
        assert_eq!(
            s.restore_permission(ESCAPER, "network", true, &mut none),
            Status::Ok
        );
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR);
        assert_eq!(s.reset_permissions(ESCAPER, true, &mut none), Status::Ok);
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR);
    }

    #[test]
    fn a_folder_the_new_version_keeps_whole_is_private_until_it_is_deployed() {
        let s = nested_store(NESTED, NESTED_FLOOR, WHOLE);
        assert_eq!(
            deploy(&s, WHOLE),
            (Some(JobStatus::Ok), NESTED_FLOOR.to_owned()),
            "a deploy that fails would leave the old version under this override"
        );
        // Deployed: nothing hides a part of ~/Games; the other negation stays, as ever.
        assert_eq!(
            s.flatpak.override_of(ESCAPER),
            "[Context]\nfilesystems=!xdg-documents/x;\n"
        );
    }

    #[test]
    fn a_private_folder_outlives_an_update_that_fails() {
        let s = nested_store(NESTED, NESTED_FLOOR, WHOLE);
        s.flatpak
            .fail_next(FlatpakError::Other("no space left".to_owned()));
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Failed));
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR);
    }

    const NEITHER: &str = "[Context]\nshared=network;\n";
    const WHOLE_FLOOR: &str = "[Context]\nfilesystems=!xdg-documents/x;\n";

    /// v1 asks below `~/Games`, v2 for nothing, v3 for all of it: v1's negation is gone by then.
    #[test]
    fn a_negation_of_an_older_version_does_not_outlive_a_kept_folder() {
        let s = nested_store(NESTED, NESTED_FLOOR, NEITHER);
        assert_eq!(deploy(&s, NEITHER).0, Some(JobStatus::Ok));
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR, "harmless yet");
        s.flatpak.set_metadata(ESCAPER, WHOLE);
        let job = deploy_with(&s, WHOLE, |s| {
            s.rollback(ESCAPER, "abcdef123456", true, &mut none)
        });
        assert_eq!(job.0, Some(JobStatus::Ok));
        assert_eq!(s.flatpak.override_of(ESCAPER), WHOLE_FLOOR);
    }

    /// The settling write failed: the next job of the app, of any kind, heals it.
    #[test]
    fn a_settling_write_that_failed_is_made_up_by_the_next_job() {
        let s = nested_store(NESTED, NESTED_FLOOR, WHOLE);
        // The hook writes nothing here (the override is what it wants), so this is the settling one.
        s.flatpak.fail_next_write_override();
        assert_eq!(deploy(&s, WHOLE).0, Some(JobStatus::Ok));
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR);
        let job = deploy_with(&s, WHOLE, |s| {
            s.rollback(ESCAPER, "abcdef123456", true, &mut none)
        });
        assert_eq!(job.0, Some(JobStatus::Ok));
        assert_eq!(s.flatpak.override_of(ESCAPER), WHOLE_FLOOR);
    }

    /// The other direction: the hook has written the floor of a version below `~/Games`, and the
    /// version that keeps all of it stays.
    #[test]
    fn an_update_that_does_not_deploy_leaves_the_kept_folder_whole() {
        for stop in ["fail", "cancel", "pause"] {
            let s = nested_store(WHOLE, "", NESTED);
            let (seen, saw) = std::sync::mpsc::channel();
            let hook = s.clone();
            let end = s.update(ESCAPER, admin(), &mut none);
            let id = end.1.clone();
            s.flatpak.at_step(0, move || {
                let _ = seen.send(hook.flatpak.override_of(ESCAPER));
                match stop {
                    "cancel" => assert_eq!(hook.cancel_job(&id, &mut none), Status::Ok),
                    "pause" => assert_eq!(hook.pause_job(&id, &mut none), Status::Ok),
                    _ => {}
                }
            });
            if stop == "fail" {
                s.flatpak
                    .fail_next(FlatpakError::Other("no space left".to_owned()));
            }
            drain(&s);
            assert_eq!(
                saw.recv().unwrap(),
                NESTED_FLOOR,
                "{stop}: before the deploy"
            );
            let job = s.list_jobs().into_iter().find(|j| j.id == end.1).unwrap();
            assert_ne!(job.status, Some(JobStatus::Ok), "{stop}");
            assert_eq!(s.flatpak.override_of(ESCAPER), WHOLE_FLOOR, "{stop}");
        }
    }

    /// A restore and a reset, at every point of an update and of a rollback: what the installed and
    /// the pending version need stays, and the key is given back.
    #[test]
    fn a_change_during_a_job_keeps_what_both_versions_need() {
        const OLD: &str = "[Context]\nshared=network;\nfilesystems=~/Mods/a;\n";
        const OLD_FLOOR: &str = "[Context]\nfilesystems=!~/Mods/a;\npersistent=Mods;\n";
        const BOTH: &str = "[Context]\nfilesystems=!~/Mods/a;!xdg-documents/x;!~/Games/Heroic;\n\
                            persistent=Games;Mods;\n";
        let held = OLD_FLOOR.replace("[Context]\n", "[Context]\nshared=!network;\n");
        let change = |s: &Store<FakeFlatpak>, reset: bool| {
            let status = if reset {
                s.reset_permissions(ESCAPER, true, &mut none)
            } else {
                s.restore_permission(ESCAPER, "network", true, &mut none)
            };
            assert_eq!(status, Status::Ok);
            assert!(s.get_permissions(ESCAPER, &mut none).1.withdrawn.is_empty());
            s.flatpak.override_of(ESCAPER)
        };
        for reset in [false, true] {
            for rollback in [false, true] {
                for phase in [
                    "queued", "download", "before", "deployed", "failing", "over",
                ] {
                    let name = format!("reset {reset}, rollback {rollback}, {phase}");
                    let s = nested_store(OLD, &held, NESTED);
                    let job = if rollback {
                        s.rollback(ESCAPER, "abcdef123456", true, &mut none)
                    } else {
                        s.update(ESCAPER, admin(), &mut none)
                    };
                    assert_eq!(job.0, Status::Ok, "{name}");
                    if phase == "queued" {
                        assert_eq!(change(&s, reset), OLD_FLOOR, "{name}");
                    }
                    if phase == "failing" {
                        s.flatpak
                            .fail_next(FlatpakError::Other("no space left".to_owned()));
                    }
                    let (seen, saw) = std::sync::mpsc::channel();
                    let hook = s.clone();
                    s.flatpak
                        .at_step(usize::from(phase != "download"), move || {
                            if phase == "deployed" {
                                hook.flatpak.set_installed_metadata(ESCAPER, NESTED);
                            }
                            if !["queued", "over"].contains(&phase) {
                                let _ = seen.send(change(&hook, reset));
                            }
                            if phase != "failing" {
                                hook.flatpak.set_installed_metadata(ESCAPER, NESTED);
                            }
                        });
                    drain(&s);
                    let during = if phase == "deployed" {
                        NESTED_FLOOR
                    } else {
                        BOTH
                    };
                    if let Ok(over) = saw.try_recv() {
                        assert_eq!(over, during, "{name}");
                    } else {
                        assert!(["queued", "over"].contains(&phase), "{name}");
                    }
                    if phase == "over" {
                        // The job is over: the installed version alone counts again.
                        assert_eq!(change(&s, reset), NESTED_FLOOR, "{name}");
                    } else {
                        assert_eq!(s.flatpak.override_of(ESCAPER), during, "{name}");
                    }
                }
            }
        }
    }

    /// The pending version is the running job's: another app's change does not see it, and it is
    /// forgotten when the job ends without a deploy.
    #[test]
    fn a_pending_version_counts_for_its_app_and_its_job_only() {
        const OTHER: &str = "org.ruya.Puzzle";
        const OTHER_META: &str = "[Context]\nshared=network;\nfilesystems=~/Mods/a;\n";
        for stop in ["fail", "cancel", "pause", "refuse"] {
            let s = std::sync::Arc::new(store(
                fake()
                    .with_app("ruyaos", ESCAPER, 1)
                    .with_installed("ruyaos", ESCAPER, 1)
                    .with_update(ESCAPER)
                    .with_installed_metadata(ESCAPER, NEITHER)
                    .with_metadata(ESCAPER, NESTED)
                    .with_installed("ruyaos", OTHER, 1)
                    .with_installed_metadata(OTHER, OTHER_META)
                    .with_override(OTHER, "[Context]\nshared=!network;\n")
                    .with_progress(&[50, 100]),
            ));
            let end = s.update(ESCAPER, admin(), &mut none);
            let id = end.1.clone();
            if stop == "refuse" {
                s.flatpak
                    .set_metadata(ESCAPER, "[Context]\nfilesystems=~/Games;~/Games/Heroic;\n");
            } else {
                let hook = s.clone();
                s.flatpak.at_step(0, move || {
                    assert_eq!(
                        hook.restore_permission(OTHER, "network", true, &mut none),
                        Status::Ok
                    );
                    match stop {
                        "cancel" => assert_eq!(hook.cancel_job(&id, &mut none), Status::Ok),
                        "pause" => assert_eq!(hook.pause_job(&id, &mut none), Status::Ok),
                        _ => {}
                    }
                });
            }
            if stop == "fail" {
                s.flatpak
                    .fail_next(FlatpakError::Other("no space left".to_owned()));
            }
            drain(&s);
            if stop != "refuse" {
                assert_eq!(
                    s.flatpak.override_of(OTHER),
                    "[Context]\nfilesystems=!~/Mods/a;\npersistent=Mods;\n",
                    "{stop}"
                );
            }
            assert_eq!(s.state().next, None, "{stop}");
            assert_eq!(s.reset_permissions(ESCAPER, true, &mut none), Status::Ok);
            assert_eq!(s.flatpak.override_of(ESCAPER), "", "{stop}");
        }
    }

    /// The service was cut off in the job, on either side of the deploy.
    #[test]
    fn an_interrupted_job_is_settled_by_the_version_that_is_there() {
        for (installed, want) in [(WHOLE, WHOLE_FLOOR), (NESTED, NESTED_FLOOR)] {
            for kind in [JobKind::Install, JobKind::Update, JobKind::Rollback] {
                let dir = tempfile::tempdir().unwrap();
                let file = dir.path().join("jobs");
                left_behind(&file, kind, JobState::Running, ESCAPER);
                let f = fake()
                    .with_app("ruyaos", ESCAPER, 1)
                    .with_installed("ruyaos", ESCAPER, 1)
                    .with_installed_metadata(ESCAPER, installed)
                    .with_override(ESCAPER, NESTED_FLOOR);
                let s = file_store(f, &file);
                s.floors_at_start();
                assert_eq!(s.flatpak.override_of(ESCAPER), want, "{kind:?}");
            }
        }
    }

    /// The start's pass comes while an update of the app is between its hook and its deploy: the
    /// floor of the version about to be deployed stays.
    #[test]
    fn the_start_leaves_the_floor_of_a_running_job_alone() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        left_behind(&file, JobKind::Update, JobState::Running, ESCAPER);
        let f = fake()
            .with_app("ruyaos", ESCAPER, 1)
            .with_installed("ruyaos", ESCAPER, 1)
            .with_update(ESCAPER)
            .with_installed_metadata(ESCAPER, WHOLE)
            .with_metadata(ESCAPER, NESTED)
            .with_progress(&[50, 100]);
        let s = std::sync::Arc::new(file_store(f, &file));
        let (seen, saw) = std::sync::mpsc::channel();
        let hook = s.clone();
        s.flatpak.at_step(1, move || {
            hook.floors_at_start();
            let _ = seen.send(hook.flatpak.override_of(ESCAPER));
            hook.flatpak.set_installed_metadata(ESCAPER, NESTED);
        });
        s.update(ESCAPER, admin(), &mut none);
        drain(&s);
        assert_eq!(saw.recv().unwrap(), NESTED_FLOOR);
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR);
    }

    // ---- Today's floor for every installed app at the start (RUY-2225, amendment (p)) ----

    const PLAIN: &str = "org.ruya.Puzzle";
    /// What an earlier console wrote for `NESTED`, with an admin's withdrawal of the network.
    const OLD_FLOOR_AND_NETWORK: &str = "[Context]\nshared=!network;\n";

    /// `ESCAPER` (`metadata`, `over`) and `PLAIN`, which needs no floor, installed.
    fn started(metadata: &str, over: &str) -> std::sync::Arc<Store<FakeFlatpak>> {
        std::sync::Arc::new(store(
            fake()
                .with_app("ruyaos", ESCAPER, 1)
                .with_installed("ruyaos", ESCAPER, 1)
                .with_update(ESCAPER)
                .with_installed_metadata(ESCAPER, metadata)
                .with_override(ESCAPER, over)
                .with_installed("ruyaos", PLAIN, 1)
                .with_installed_metadata(PLAIN, NEITHER)
                .with_progress(&[50, 100]),
        ))
    }

    fn nested_floor_and_network() -> String {
        NESTED_FLOOR.replace("[Context]\n", "[Context]\nshared=!network;\n")
    }

    #[test]
    fn the_start_brings_an_old_floor_up_and_keeps_the_admins_withdrawals() {
        let s = started(NESTED, OLD_FLOOR_AND_NETWORK);
        s.floors_at_start();
        assert_eq!(s.flatpak.override_of(ESCAPER), nested_floor_and_network());
        assert_eq!(s.flatpak.override_writes().len(), 1);
        assert_eq!(
            s.get_permissions(ESCAPER, &mut none).1.withdrawn,
            strings(&["network"])
        );
        // All devices withdrawn: the controllers and the GPU kept beside it stay.
        let s = started(
            "[Context]\ndevices=all;\nfilesystems=~/Mods/a;\n",
            "[Context]\ndevices=!all;input;dri;\n",
        );
        s.floors_at_start();
        let over = s.flatpak.override_of(ESCAPER);
        assert!(over.contains("!~/Mods/a;"), "{over}");
        let devices = Context::parse(&over).withdrawal_args();
        for kept in ["--nodevice=all", "--device=input", "--device=dri"] {
            assert!(devices.iter().any(|a| a == kept), "{kept}: {over}");
        }
    }

    /// One read of the installed set, one pass over the overrides, one metadata per app; no
    /// process and no write for an app whose override is right, in whatever order and with
    /// whatever harmless entry of someone's own it is written.
    #[test]
    fn the_start_writes_nothing_when_nothing_changed() {
        let by_hand = "[Context]\npersistent=Games;\nfilesystems=!~/Games/Heroic;xdg-music;!xdg-documents/x;\n\n\
                       [Environment]\nFOO=bar\n";
        for over in [NESTED_FLOOR, &nested_floor_and_network(), by_hand] {
            let s = started(NESTED, over);
            let lists = s.flatpak.installed_reads();
            s.floors_at_start();
            assert_eq!(s.flatpak.override_of(ESCAPER), over);
            assert!(s.flatpak.override_writes().is_empty(), "{over}");
            assert!(s.flatpak.override_reads().is_empty(), "{over}");
            assert!(s.flatpak.override_runs().is_empty(), "{over}");
            assert_eq!(s.flatpak.installed_reads(), lists + 1);
            assert_eq!(s.flatpak.installed_metadata_reads().len(), 2);
        }
        // And what it writes it does not write again.
        let s = started(NESTED, OLD_FLOOR_AND_NETWORK);
        s.floors_at_start();
        s.floors_at_start();
        assert_eq!(s.flatpak.override_writes().len(), 1);
    }

    /// A grant of an escape in the app's own override wins over the global one, so it goes, also
    /// one the renderer leaves to the global.
    #[test]
    fn the_start_takes_an_escape_out_of_an_override_written_by_hand() {
        for (grant, want) in [
            ("home", ""),
            ("xdg-run/x", "[Context]\nfilesystems=!xdg-run/x;\n"),
        ] {
            let s = started(NEITHER, &format!("[Context]\nfilesystems={grant};\n"));
            s.floors_at_start();
            assert_eq!(s.flatpak.override_of(ESCAPER), want, "{grant}");
        }
    }

    #[test]
    fn an_app_that_fails_at_the_start_keeps_its_override_and_the_others_go_on() {
        const BROKEN: &str = "org.ruya.Broken";
        const NO_KEYFILE: &str = "no keyfile";
        // `BROKEN` comes first in the pass: no metadata, metadata or an override that is no keyfile.
        for (metadata, over) in [
            (None, OLD_FLOOR_AND_NETWORK),
            (Some(NO_KEYFILE), OLD_FLOOR_AND_NETWORK),
            (Some(NESTED), NO_KEYFILE),
        ] {
            let mut f = fake()
                .with_installed("ruyaos", BROKEN, 1)
                .with_override(BROKEN, over)
                .with_installed("ruyaos", ESCAPER, 1)
                .with_installed_metadata(ESCAPER, NESTED);
            if let Some(metadata) = metadata {
                f = f.with_installed_metadata(BROKEN, metadata);
            }
            let s = store(f);
            s.floors_at_start();
            assert_eq!(s.flatpak.override_of(BROKEN), over, "{metadata:?}");
            assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR, "{metadata:?}");
        }
        // A write that fails leaves that app's override; the next one is written.
        let s = store(
            fake()
                .with_installed("ruyaos", BROKEN, 1)
                .with_installed_metadata(BROKEN, NESTED)
                .with_override(BROKEN, OLD_FLOOR_AND_NETWORK)
                .with_installed("ruyaos", ESCAPER, 1)
                .with_installed_metadata(ESCAPER, NESTED),
        );
        s.flatpak.fail_next_write_override();
        s.floors_at_start();
        assert_eq!(s.flatpak.override_of(BROKEN), OLD_FLOOR_AND_NETWORK);
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR);
    }

    /// An app that would be refused today stays installed, with the floor of both its entries.
    #[test]
    fn an_installed_app_with_a_folder_and_one_below_it_gets_its_floor_once() {
        let s = started("[Context]\nfilesystems=~/Games;~/Games/Heroic;\n", "");
        s.floors_at_start();
        s.floors_at_start();
        assert_eq!(
            s.flatpak.override_writes(),
            vec![(
                ESCAPER.to_owned(),
                "[Context]\nfilesystems=!~/Games/Heroic;\n".to_owned()
            )]
        );
    }

    /// An update that fails, from a version the start's pass had not reached: the installed
    /// version has today's floor afterwards.
    #[test]
    fn a_job_that_fails_before_the_start_reached_the_app_leaves_todays_floor() {
        let s = started(NESTED, OLD_FLOOR_AND_NETWORK);
        s.flatpak.set_metadata(ESCAPER, NEITHER);
        s.flatpak
            .fail_next(FlatpakError::Other("no space left".to_owned()));
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Failed));
        assert_eq!(s.flatpak.override_of(ESCAPER), nested_floor_and_network());
    }

    /// A change of permissions between the pass's read of an app and its write waits for the
    /// write or is seen by it: neither is lost.
    #[test]
    fn a_change_during_the_start_is_not_lost() {
        let s = started(NESTED, "");
        let hook = s.clone();
        // Right after the pass read the installed set, before it writes anything.
        s.flatpak.after_next_installed(move || {
            assert_eq!(
                hook.withdraw_permission(ESCAPER, "network", true, &mut none),
                Status::Ok
            );
        });
        s.floors_at_start();
        assert_eq!(s.flatpak.override_of(ESCAPER), nested_floor_and_network());
        // While it writes: the call waits for the override lock.
        let s = started(NESTED, OLD_FLOOR_AND_NETWORK);
        let (hook, (send, receive)) = (s.clone(), std::sync::mpsc::channel());
        s.flatpak.after_next_show_override(move || {
            let _ = send.send(meanwhile(move || {
                hook.restore_permission(ESCAPER, "network", true, &mut none)
            }));
        });
        s.floors_at_start();
        assert_eq!(receive.recv().unwrap().join().unwrap(), Status::Ok);
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR);
    }

    /// A restore and a reset during a first install: before the deploy there is no app to change,
    /// just after it the floor stays.
    #[test]
    fn a_change_during_a_first_install_keeps_the_floor() {
        for reset in [false, true] {
            for (deployed, want) in [(false, Status::UnknownApp), (true, Status::Ok)] {
                let s = std::sync::Arc::new(store(
                    fake()
                        .with_app("ruyaos", ESCAPER, 1)
                        .with_metadata(ESCAPER, NESTED)
                        .with_progress(&[50, 100]),
                ));
                let (seen, saw) = std::sync::mpsc::channel();
                let hook = s.clone();
                s.flatpak.at_step(1, move || {
                    if deployed {
                        hook.flatpak.add_installed("ruyaos", ESCAPER, 1);
                    }
                    let writes = hook.flatpak.override_writes().len();
                    let status = if reset {
                        hook.reset_permissions(ESCAPER, true, &mut none)
                    } else {
                        hook.restore_permission(ESCAPER, "network", true, &mut none)
                    };
                    let written = hook.flatpak.override_writes().len() - writes;
                    let _ = seen.send((status, written, hook.flatpak.override_of(ESCAPER)));
                });
                let job = s.install(ESCAPER, admin(), &mut none);
                assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
                let name = format!("reset {reset}, deployed {deployed}");
                assert_eq!(
                    saw.recv().unwrap(),
                    (want, 0, NESTED_FLOOR.to_owned()),
                    "{name}"
                );
                assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR, "{name}");
            }
        }
    }

    #[test]
    fn a_folder_with_something_below_it_is_refused_and_the_old_version_stays() {
        let pair = "[Context]\nfilesystems=~/Games:ro;home/Games/Heroic;\n";
        let s = store(
            fake()
                .with_app("ruyaos", ESCAPER, 1)
                .with_metadata(ESCAPER, pair),
        );
        let job = s.install(ESCAPER, admin(), &mut none);
        let (status, detail) = job_end(&s, job);
        assert_eq!(status, Some(JobStatus::Refused));
        assert!(
            detail.contains("~/Games:ro") && detail.contains("home/Games/Heroic"),
            "both entries: {detail}"
        );
        assert!(!s.get_app(ESCAPER).1.installed);
        assert!(s.flatpak.override_writes().is_empty());

        let s = nested_store(NESTED, NESTED_FLOOR, pair);
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Refused));
        assert!(s.get_app(ESCAPER).1.installed);
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR);
        assert!(s.flatpak.override_writes().is_empty());
    }

    // ---- A refused update is not offered again (RUY-2227) ----

    /// What the detail of a refusal for the length says: a restore makes room as well, and the other
    /// withdrawals stay.
    #[test]
    fn a_restore_makes_room_for_a_long_update_and_keeps_the_other_withdrawals() {
        let old: String = (0..overrides::DEPLOY_MAX / 12)
            .map(|i| format!("!~/.old{i:06};"))
            .collect();
        let asks = "[Context]\nshared=network;\ndevices=all;\nfilesystems=~/Games/Heroic;\n";
        let over = format!("[Context]\nshared=!network;\ndevices=!all;\nfilesystems={old}\n");
        let s = nested_store(asks, &over, asks);
        let job = s.update(ESCAPER, admin(), &mut none);
        let named = job.1.clone();
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Refused));
        let jobs = s.list_jobs();
        let ended = jobs.iter().find(|j| j.id == named).unwrap();
        assert_eq!(ended.reason, Reason::OverrideFull);
        assert!(!offered(&s));
        let restored = s.restore_permission(ESCAPER, "network", true, &mut none);
        assert_eq!(restored, Status::Ok);
        assert!(offered(&s));
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        let (_, p) = s.get_permissions(ESCAPER, &mut none);
        assert_eq!(p.withdrawn, strings(&["all-devices"]));
    }

    /// A restore between the refusal and the job's end: the update stays offered.
    #[test]
    fn a_restore_before_the_refused_job_ends_is_not_missed() {
        let old: String = (0..overrides::DEPLOY_MAX / 12)
            .map(|i| format!("!~/.old{i:06};"))
            .collect();
        let asks = "[Context]\nshared=network;\nfilesystems=~/Games/Heroic;\n";
        let over = format!("[Context]\nshared=!network;\nfilesystems={old}\n");
        let s = nested_store(asks, &over, asks);
        let during = s.clone();
        s.flatpak.after_refusal(move || {
            let restored = during.restore_permission(ESCAPER, "network", true, &mut none);
            assert_eq!(restored, Status::Ok);
        });
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Refused));
        assert!(offered(&s));
        s.refresh().unwrap();
        assert!(offered(&s));
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
    }

    /// `~/Games` and a folder below it: refused.
    const PAIR: &str = "[Context]\nfilesystems=~/Games;~/Games/Heroic;\n";
    const NEXT_COMMIT: &str = "2222222222222222222222222222222222222222222222222222222222222222";

    /// ESCAPER installed, with an update to a version that asks for PAIR.
    fn pair_fake() -> FakeFlatpak {
        fake()
            .with_app("ruyaos", ESCAPER, 1)
            .with_installed("ruyaos", ESCAPER, 1)
            .with_update(ESCAPER)
            .with_installed_metadata(ESCAPER, NESTED)
            .with_metadata(ESCAPER, PAIR)
            .with_override(ESCAPER, NESTED_FLOOR)
    }

    /// `pair_fake` with its remotes read and its job table in `file`.
    fn pair_store(file: &std::path::Path) -> Store<FakeFlatpak> {
        file_store(pair_fake(), file)
    }

    fn offered(s: &Store<FakeFlatpak>) -> bool {
        let list = s.list_installed(&mut none);
        list.iter().any(|a| a.id == ESCAPER && a.update_available)
    }

    #[test]
    fn a_refused_update_is_not_offered_until_the_app_has_another_commit() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        let s = pair_store(&file);
        assert!(offered(&s));
        assert_eq!(s.update(ESCAPER, admin(), &mut none).0, Status::Ok);
        // The clients hear that the update is gone, then how the job ended.
        let events = drain(&s);
        let ends: Vec<&Event> = events.iter().rev().take(2).collect();
        assert!(
            matches!(
                ends[..],
                [
                    Event::Finished {
                        status: JobStatus::Refused,
                        ..
                    },
                    Event::InstalledChanged
                ]
            ),
            "{ends:?}"
        );
        assert!(!offered(&s));
        assert_eq!(s.update(ESCAPER, admin(), &mut none).0, Status::NoUpdate);
        assert!(!s.refresh().unwrap(), "still that commit: nothing changed");
        assert!(!offered(&s));
        // A remote that cannot be read says nothing about the commit.
        s.flatpak.set_updates_fail(true);
        s.refresh().unwrap();
        s.flatpak.set_updates_fail(false);
        s.refresh().unwrap();
        assert!(!offered(&s));

        // After a restart too.
        let s = pair_store(&file);
        assert!(!offered(&s));
        s.flatpak.publish_update(ESCAPER, NEXT_COMMIT);
        assert!(s.refresh().unwrap());
        assert!(offered(&s), "another commit is offered");
        s.flatpak.set_metadata(ESCAPER, NESTED);
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
    }

    /// The record of an earlier read names an older commit than the refused one: it says nothing about
    /// the refusal, at a start and after a read that failed alike.
    #[test]
    fn a_refusal_outlasts_a_start_with_an_older_record() {
        const LATER: &str = "3333333333333333333333333333333333333333333333333333333333333333";
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        let s = pair_store(&file);
        s.read_again(&mut none);
        s.flatpak.publish_update(ESCAPER, NEXT_COMMIT);
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Refused));

        let s = Store::with_jobs_file(pair_fake().offline(), file);
        s.flatpak.publish_update(ESCAPER, NEXT_COMMIT);
        s.start(&mut none);
        assert!(!offered(&s));
        s.read_again(&mut none);
        assert!(!offered(&s));
        s.flatpak.set_online(true);
        s.read_again(&mut none);
        assert!(!offered(&s), "that commit is the newest still");
        s.flatpak.publish_update(ESCAPER, LATER);
        s.read_again(&mut none);
        assert!(offered(&s));
    }

    /// A read that asked for the updates before the refusal knows nothing of the refused commit.
    #[test]
    fn a_refusal_that_comes_during_a_read_stays() {
        let dir = tempfile::tempdir().unwrap();
        let s = Arc::new(pair_store(&dir.path().join("jobs")));
        s.refresh().unwrap();
        let other = s.clone();
        s.flatpak.after_next_updates(move || {
            other.flatpak.publish_update(ESCAPER, NEXT_COMMIT);
            let job = other.update(ESCAPER, admin(), &mut none);
            assert_eq!(job_end(&other, job).0, Some(JobStatus::Refused));
        });
        s.refresh().unwrap();
        assert!(!offered(&s));
    }

    #[test]
    fn the_queue_goes_on_past_a_refused_update() {
        const NEXT: &str = "org.ruya.Next";
        let s = store(
            fake()
                .with_app("ruyaos", ESCAPER, 1)
                .with_installed("ruyaos", ESCAPER, 1)
                .with_update(ESCAPER)
                .with_metadata(ESCAPER, PAIR)
                .with_app("ruyaos", NEXT, 1)
                .with_installed("ruyaos", NEXT, 1)
                .with_update(NEXT)
                .with_metadata(NEXT, "[Context]\n"),
        );
        s.update(ESCAPER, admin(), &mut none);
        s.update(NEXT, admin(), &mut none);
        drain(&s);
        let ends: Vec<_> = s
            .list_jobs()
            .iter()
            .map(|j| (j.app.clone(), j.status))
            .collect();
        assert!(
            ends.contains(&(ESCAPER.to_owned(), Some(JobStatus::Refused))),
            "{ends:?}"
        );
        assert!(
            ends.contains(&(NEXT.to_owned(), Some(JobStatus::Ok))),
            "{ends:?}"
        );
    }

    #[test]
    fn another_version_of_the_console_offers_a_refused_update_again() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("jobs");
        let s = pair_store(&file).with_console("0.0.70");
        s.update(ESCAPER, admin(), &mut none);
        drain(&s);
        let again = |version: &str| {
            let s = pair_store(&file).with_console(version);
            s.refresh().unwrap();
            offered(&s)
        };
        assert!(!again("0.0.70"));
        assert!(again("0.0.71"));
    }

    /// Only the maker can change what the app asks for: an admin's change of its permissions does not
    /// bring that update back. A new installation of the app starts with none refused.
    #[test]
    fn a_refused_pair_outlasts_a_reset_but_not_the_installation() {
        let dir = tempfile::tempdir().unwrap();
        let s = pair_store(&dir.path().join("jobs"));
        s.update(ESCAPER, admin(), &mut none);
        drain(&s);
        assert_eq!(s.reset_permissions(ESCAPER, true, &mut none), Status::Ok);
        assert!(!offered(&s));
        s.flatpak.remove_installed(ESCAPER);
        s.list_installed(&mut none);
        s.flatpak.add_installed("ruyaos", ESCAPER, 1);
        s.flatpak.publish_update(ESCAPER, NEXT_COMMIT);
        s.refresh().unwrap();
        assert!(offered(&s));
    }

    /// The newest release is not what is installed, though no update is offered.
    #[test]
    fn a_refused_update_never_passes_for_the_installed_version() {
        let xml = format!(
            r#"<components origin="ruyaos"><component type="desktop-application"><id>{ESCAPER}</id>
               <name>E</name><releases><release version="2.0"/></releases></component></components>"#
        );
        let s = store(
            fake()
                .with_app("ruyaos", ESCAPER, 1)
                .with_installed("ruyaos", ESCAPER, 1)
                .with_installed_version(ESCAPER, "")
                .with_update(ESCAPER)
                .with_metadata(ESCAPER, PAIR)
                .with_appstream("ruyaos", &xml),
        );
        s.update(ESCAPER, admin(), &mut none);
        drain(&s);
        for _ in 0..2 {
            let app = s.list_installed(&mut none).remove(0);
            assert_eq!(
                (app.version.as_str(), app.installed_version.as_str()),
                ("2.0", "")
            );
            s.refresh().unwrap();
        }
        // Nor while the remote cannot be read.
        s.flatpak.set_updates_fail(true);
        s.refresh().unwrap();
        assert_eq!(s.get_app(ESCAPER).1.installed_version, "");
    }

    #[test]
    fn unreadable_metadata_fails_the_transaction_with_its_reason() {
        let s = floor_store(fake());
        s.flatpak.resolve_without_metadata(ESCAPER);
        let job = s.install(ESCAPER, admin(), &mut none);
        let (status, detail) = job_end(&s, job);
        assert_eq!(status, Some(JobStatus::Failed));
        assert!(
            detail.contains("metadata") && detail.contains(ESCAPER),
            "the reason, not Flatpak's 'Aborted': {detail}"
        );
        assert!(!s.get_app(ESCAPER).1.installed, "nothing was deployed");
        assert_eq!(s.flatpak.override_of(ESCAPER), "");
    }

    #[test]
    fn a_floor_that_cannot_be_written_fails_the_transaction() {
        let s = floor_store(fake());
        s.flatpak.fail_next_write_override();
        let job = s.install(ESCAPER, admin(), &mut none);
        let (status, detail) = job_end(&s, job);
        assert_eq!(status, Some(JobStatus::Failed));
        assert!(detail.contains("sandbox floor"), "{detail}");
        assert!(!s.get_app(ESCAPER).1.installed);
    }

    /// The app's author chooses how long the metadata is; the permissions stay in the admin's hands
    /// and the floor in the console's.
    #[test]
    fn an_app_with_metadata_at_its_cap_has_its_permissions_managed_like_any_other() {
        let mut long = "[Context]\nshared=network;\nfilesystems=xdg-music;".to_owned();
        for i in 0.. {
            let item = format!("~/{i:x}/a;");
            if long.len() + item.len() > ruya_keyfile::MAX_BYTES {
                break;
            }
            long += &item;
        }
        let s = store(
            fake()
                .with_app("ruyaos", ESCAPER, 1)
                .with_metadata(ESCAPER, &long),
        );
        let job = s.install(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        let floor = s.flatpak.override_of(ESCAPER);
        assert!(floor.len() > ruya_keyfile::MAX_BYTES, "{}", floor.len());

        for key in ["network", "home-files"] {
            let withdrawn = s.withdraw_permission(ESCAPER, key, true, &mut none);
            assert_eq!(withdrawn, Status::Ok, "{key}");
        }
        let (status, p) = s.get_permissions(ESCAPER, &mut none);
        assert_eq!(status, Status::Ok);
        assert_eq!(p.withdrawn, strings(&["network", "home-files"]));
        s.floors_at_start();
        assert_eq!(s.get_permissions(ESCAPER, &mut none).1.withdrawn.len(), 2);
        assert_eq!(
            s.restore_permission(ESCAPER, "network", true, &mut none),
            Status::Ok
        );
        let (_, p) = s.get_permissions(ESCAPER, &mut none);
        assert_eq!(p.withdrawn, strings(&["home-files"]));
        assert_eq!(s.reset_permissions(ESCAPER, true, &mut none), Status::Ok);
        assert_eq!(s.flatpak.override_of(ESCAPER), floor);
    }

    /// What earlier versions left behind has grown up to the deploy's cap: the update is refused,
    /// the installed version keeps running under its floor, and a reset makes room.
    #[test]
    fn an_update_whose_override_would_grow_over_its_cap_is_refused_until_a_reset() {
        let old: String = (0..overrides::DEPLOY_MAX / 12)
            .map(|i| format!("!~/.old{i:06};"))
            .collect();
        let over = format!("[Context]\nfilesystems={old}\n");
        assert!(over.len() > overrides::DEPLOY_MAX && over.len() < overrides::OVERRIDE_MAX);
        let s = nested_store(NESTED, &over, NESTED);
        let job = s.update(ESCAPER, admin(), &mut none);
        let (status, detail) = job_end(&s, job);
        assert_eq!(status, Some(JobStatus::Refused));
        assert!(
            detail.contains("before a deploy") && detail.contains("restoring one withdrawn"),
            "{detail}"
        );
        assert_eq!(s.update(ESCAPER, admin(), &mut none).0, Status::NoUpdate);
        assert!(s.get_app(ESCAPER).1.installed);
        let kept = s.flatpak.override_of(ESCAPER);
        assert!(kept.contains("!~/.old000000;"), "nothing is taken back");
        assert_eq!(overrides::bring_up(NESTED, None, &kept), Ok(None));

        // The reset makes room, so the update is offered again, and the clients hear it.
        let mut events = Vec::new();
        let reset = s.reset_permissions(ESCAPER, true, &mut |e| events.push(e));
        assert_eq!(reset, Status::Ok);
        assert!(
            matches!(events[..], [Event::InstalledChanged]),
            "{events:?}"
        );
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        assert_eq!(s.flatpak.override_of(ESCAPER), NESTED_FLOOR);
    }

    #[test]
    fn a_skipped_operation_passes_with_nothing_written() {
        // Skipped: that very version is installed already, with its floor.
        let s = floor_store(fake().with_override(ESCAPER, ESCAPER_FLOOR));
        s.flatpak.resolve_skipped(ESCAPER);
        let job = s.install(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        assert!(s.flatpak.override_writes().is_empty());
    }

    // ---- The image's reserved refs (RUY-1668, ADR-048 A15 amendment (l).6 and (m)) ----

    /// The reserved refs as the image build writes them: the image's refs and owned points, and
    /// the shared GL point from Flathub only.
    const RESERVED: &str = "flathub org.freedesktop.Platform.GL.\n\
                            name org.fedoraproject.KDE6Platform\n\
                            name org.fedoraproject.Platform.GL\n\
                            name org.ruyaos.Platform\n\
                            prefix org.fedoraproject.Platform.GL.\n\
                            prefix org.ruyaos.Platform.\n";

    /// The job of `queued` failed naming `reference`, and nothing of it was deployed or written.
    fn refused(s: &Store<FakeFlatpak>, queued: (Status, String), reference: &str) {
        let (status, detail) = job_end(s, queued);
        assert_eq!(status, Some(JobStatus::Failed), "{detail}");
        assert!(
            detail.contains(reference),
            "the refused ref is named: {detail}"
        );
        assert!(
            s.flatpak.override_writes().is_empty(),
            "no floor before the refusal"
        );
    }

    #[test]
    fn an_install_that_pulls_a_reserved_extension_is_refused() {
        // Name form: the runtime dependency is the image's org.ruyaos.Platform.
        let dep = "runtime/org.ruyaos.Platform/x86_64/0";
        let s = floor_store(
            fake()
                .with_reserved(RESERVED)
                .with_related(ESCAPER, dep, "ruyaos"),
        );
        let job = s.install(ESCAPER, admin(), &mut none);
        refused(&s, job, dep);
        assert!(!s.get_app(ESCAPER).1.installed, "nothing was deployed");
        // Prefix form: a related extension mounted at an owned point.
        let ext = "runtime/org.fedoraproject.Platform.GL.default/x86_64/f44";
        let s = floor_store(
            fake()
                .with_reserved(RESERVED)
                .with_related(ESCAPER, ext, "ruyaos"),
        );
        let job = s.install(ESCAPER, admin(), &mut none);
        refused(&s, job, ext);
        assert!(!s.get_app(ESCAPER).1.installed);
    }

    #[test]
    fn an_install_of_a_reserved_app_id_is_refused() {
        let s = store(
            fake()
                .with_app("ruyaos", "org.ruyaos.Platform.Tools", 1)
                .with_reserved(RESERVED),
        );
        let job = s.install("org.ruyaos.Platform.Tools", admin(), &mut none);
        refused(&s, job, "app/org.ruyaos.Platform.Tools/x86_64/stable");
        assert!(!s.get_app("org.ruyaos.Platform.Tools").1.installed);
    }

    #[test]
    fn an_update_that_pulls_a_reserved_runtime_is_refused() {
        let rt = "runtime/org.fedoraproject.KDE6Platform/x86_64/f44";
        let s = floor_store(
            fake()
                .with_installed("ruyaos", ESCAPER, 1)
                // It needs no floor of its own: one written here would be the refused version's.
                .with_installed_metadata(ESCAPER, NEITHER)
                .with_update(ESCAPER)
                .with_reserved(RESERVED)
                .with_related(ESCAPER, rt, "ruyaos"),
        );
        let before = s.flatpak.commit_of(ESCAPER);
        let job = s.update(ESCAPER, admin(), &mut none);
        refused(&s, job, rt);
        assert_eq!(
            s.flatpak.commit_of(ESCAPER),
            before,
            "the update deployed nothing"
        );
        // A rollback is an update too: the same refusal.
        let job = s.rollback(ESCAPER, "abcdef123456", true, &mut none);
        refused(&s, job, rt);
    }

    #[test]
    fn a_shared_points_driver_comes_from_flathub_only() {
        let nvidia = "runtime/org.freedesktop.Platform.GL.nvidia-x/x86_64/1.4";
        let s = store(
            fake()
                .with_reserved(RESERVED)
                .with_related("org.other.Tool", nvidia, "flathub")
                .with_related("org.ruya.Racer", nvidia, "ruyaos"),
        );
        let job = s.install("org.other.Tool", admin(), &mut none);
        assert_eq!(job_end(&s, job), (Some(JobStatus::Ok), String::new()));
        let job = s.install("org.ruya.Racer", admin(), &mut none);
        let (status, detail) = job_end(&s, job);
        assert_eq!(status, Some(JobStatus::Failed));
        assert!(
            detail.contains(nvidia)
                && detail.contains("from ruyaos")
                && detail.contains("flathub only"),
            "{detail}"
        );
        assert!(!s.get_app("org.ruya.Racer").1.installed);
    }

    #[test]
    fn an_unrelated_install_passes_the_reserved_refs() {
        let s = floor_store(fake().with_reserved(RESERVED).with_related(
            ESCAPER,
            "runtime/org.freedesktop.Platform/x86_64/24.08",
            "ruyaos",
        ));
        let job = s.install(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job), (Some(JobStatus::Ok), String::new()));
        assert!(s.get_app(ESCAPER).1.installed);
    }

    #[test]
    fn without_the_reserved_refs_nothing_deploys_but_an_uninstall_runs() {
        let s = floor_store(
            fake()
                .with_installed("ruyaos", STREAM, 1)
                .with_reserved_unreadable(),
        );
        let job = s.install(ESCAPER, admin(), &mut none);
        let (status, detail) = job_end(&s, job);
        assert_eq!(status, Some(JobStatus::Failed));
        assert!(detail.contains("reserved refs cannot be read"), "{detail}");
        assert!(!s.get_app(ESCAPER).1.installed);
        let job = s.uninstall(STREAM, false, &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
    }

    #[test]
    fn an_app_without_escapes_gets_no_override_written() {
        let s = store(
            fake()
                .with_app("ruyaos", STREAM, 1)
                .with_metadata(STREAM, STREAM_META),
        );
        let job = s.install(STREAM, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        assert!(s.flatpak.override_writes().is_empty());
        assert_eq!(s.flatpak.override_of(STREAM), "");
    }

    #[test]
    fn a_positive_escape_in_the_override_is_negated_and_its_grants_go() {
        // Written by hand: a grant of an escape the metadata does not ask for, a plain grant and
        // a withdrawal of the Store's.
        let by_hand = "[Context]\nshared=!network;\nfilesystems=xdg-run/x;/srv;\n\n\
                       [Session Bus Policy]\norg.freedesktop.systemd1=talk\n";
        let s = floor_store(fake().with_override(ESCAPER, by_hand));
        let job = s.install(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        let over = s.flatpak.override_of(ESCAPER);
        assert!(
            over.contains("shared=!network;"),
            "the withdrawal stays: {over}"
        );
        assert!(over.contains("!xdg-run/x;"), "negated: {over}");
        assert!(!over.contains("/srv"), "a hand-written grant goes: {over}");
        assert!(
            !over.contains("systemd1=talk"),
            "the global's own name is never granted per app: {over}"
        );
    }

    #[test]
    fn restore_and_reset_keep_the_floor_in_one_write() {
        let s = floor_store(fake().with_installed("ruyaos", ESCAPER, 1));
        assert_eq!(
            s.withdraw_permission(ESCAPER, "network", true, &mut none),
            Status::Ok
        );
        assert_eq!(
            s.withdraw_permission(ESCAPER, "all-devices", true, &mut none),
            Status::Ok
        );
        assert_eq!(
            s.restore_permission(ESCAPER, "network", true, &mut none),
            Status::Ok
        );
        let rest = "[Context]\ndevices=!all;input;dri;\nfilesystems=!/run/user/1000;!/var/home/ruya-p1;\
            !/var/run/dbus;!xdg-config/systemd;!xdg-data/;!xdg-run/dbus-1;!~/.config/autostart;!~/.var/app;\n\n\
            [Session Bus Policy]\norg.freedesktop.*=none\n";
        assert_eq!(s.flatpak.override_of(ESCAPER), rest);
        assert_eq!(s.reset_permissions(ESCAPER, true, &mut none), Status::Ok);
        assert_eq!(s.flatpak.override_of(ESCAPER), ESCAPER_FLOOR);
        // Each change was one write of the whole file; no reset and no add came between.
        assert_eq!(s.flatpak.override_writes().len(), 2);
        assert!(!s
            .flatpak
            .override_runs()
            .contains(&ruya_flatpak::reset_command(ESCAPER)));
    }

    // ---- The console's withdrawals in GetPermissions (RUY-1504) ----

    const WALLED: &str = "org.ruya.Walled";
    /// Asks for the network, all files through the global's own token (`host`: the global
    /// override takes it, the app's own override holds nothing for it) and its home files through
    /// a per-app escape only, which the ready hook negated in its override.
    const WALLED_META: &str = "[Context]\nshared=network;\nfilesystems=host;xdg-run/x;\n";

    fn walled_store() -> Store<FakeFlatpak> {
        store(
            fake()
                .with_app("ruyaos", WALLED, 1)
                .with_installed("ruyaos", WALLED, 1)
                .with_metadata(WALLED, WALLED_META)
                .with_override(WALLED, "[Context]\nfilesystems=!xdg-run/x;\n"),
        )
    }

    #[test]
    fn the_console_keys_come_from_the_floor_the_globals_tokens_included() {
        let s = walled_store();
        let (status, p) = s.get_permissions(WALLED, &mut none);
        assert_eq!(status, Status::Ok);
        // `host` is gone though no file the Store reads negates it: the floor knows the global's.
        assert_eq!(p.console, strings(&["home-files", "host-files"]));
        assert_eq!(p.effective, strings(&["network"]));
        assert!(
            p.withdrawn.is_empty(),
            "the floor's negation in the app's override is no withdrawal: {:?}",
            p.withdrawn
        );
        assert_eq!(p.withdrawable, strings(&["network"]));
    }

    #[test]
    fn a_console_key_is_refused_both_ways_and_nothing_is_written() {
        let s = walled_store();
        for key in ["host-files", "home-files"] {
            assert_eq!(
                s.withdraw_permission(WALLED, key, true, &mut none),
                Status::ConsoleWithdrawn,
                "{key}"
            );
            assert_eq!(
                s.restore_permission(WALLED, key, true, &mut none),
                Status::ConsoleWithdrawn,
                "{key}"
            );
        }
        // Still an admin's call first, and still invalid for a key the app does not ask for.
        assert_eq!(
            s.restore_permission(WALLED, "host-files", false, &mut none),
            Status::Forbidden
        );
        assert_eq!(
            s.withdraw_permission(WALLED, "all-devices", true, &mut none),
            Status::Invalid
        );
        assert!(s.flatpak.override_writes().is_empty());
        assert!(writes(&s).is_empty(), "{:?}", writes(&s));
        assert_eq!(
            s.flatpak.override_of(WALLED),
            "[Context]\nfilesystems=!xdg-run/x;\n"
        );
    }

    #[test]
    fn the_counts_hold_the_admins_withdrawals_only() {
        let s = walled_store();
        assert_eq!(s.withdrawn_counts(&mut none).1, BTreeMap::new());
        assert_eq!(
            s.withdraw_permission(WALLED, "network", true, &mut none),
            Status::Ok
        );
        let (status, counts) = s.withdrawn_counts(&mut none);
        assert_eq!(status, Status::Ok);
        assert_eq!(counts, BTreeMap::from([(WALLED.to_owned(), 1)]));
        let p = s.get_permissions(WALLED, &mut none).1;
        assert_eq!(p.withdrawn, strings(&["network"]));
        assert_eq!(p.console, strings(&["home-files", "host-files"]));
        // A reset takes the admin's withdrawal back and keeps the floor: the console keys stay.
        assert_eq!(s.reset_permissions(WALLED, true, &mut none), Status::Ok);
        let p = s.get_permissions(WALLED, &mut none).1;
        assert!(p.withdrawn.is_empty());
        assert_eq!(p.console, strings(&["home-files", "host-files"]));
        assert_eq!(p.effective, strings(&["network"]));
    }

    #[test]
    fn unreadable_metadata_fails_the_read_rather_than_guess_the_floor() {
        let s = perm_store(fake().with_override(STREAM, "[Context]\nshared=!network;\n"));
        s.flatpak
            .set_installed_metadata(STREAM, "this is no keyfile");
        assert_eq!(s.get_permissions(STREAM, &mut none).0, Status::Failed);
        assert_eq!(
            s.withdrawn_counts(&mut none),
            (Status::Ok, BTreeMap::new()),
            "left out of the batch"
        );
    }

    #[test]
    fn reset_with_unreadable_metadata_fails_and_keeps_the_override() {
        // No metadata at all.
        let broken = "org.ruya.Broken";
        let s = store(
            fake()
                .with_installed("ruyaos", broken, 1)
                .with_override(broken, "[Context]\nshared=!network;\n"),
        );
        assert_eq!(s.reset_permissions(broken, true, &mut none), Status::Failed);
        assert_eq!(
            s.flatpak.override_of(broken),
            "[Context]\nshared=!network;\n"
        );
        // Metadata the keyfile reader cannot read.
        let s = perm_store(fake().with_override(STREAM, "[Context]\nshared=!network;\n"));
        s.flatpak
            .set_installed_metadata(STREAM, "this is no keyfile");
        assert_eq!(s.reset_permissions(STREAM, true, &mut none), Status::Failed);
        assert_eq!(
            s.flatpak.override_of(STREAM),
            "[Context]\nshared=!network;\n"
        );
        assert!(s.flatpak.override_writes().is_empty());
    }

    #[test]
    fn the_global_and_an_empty_id_are_refused() {
        let s = perm_store(fake());
        for id in ["global", ""] {
            assert_eq!(
                s.reset_permissions(id, true, &mut none),
                Status::Invalid,
                "{id:?}"
            );
            assert_eq!(
                s.withdraw_permission(id, "network", true, &mut none),
                Status::Invalid
            );
            assert_eq!(
                s.restore_permission(id, "network", true, &mut none),
                Status::Invalid
            );
            assert!(s.write_floor(id, ESCAPER_META, "").is_err());
        }
        assert!(s.flatpak.override_writes().is_empty());
        assert!(s.flatpak.override_runs().is_empty());
    }

    /// Every override the Store writes or adds to, across install, update, withdraw, restore and
    /// reset of an app that asks for every escape: an escape the classifier names, or a token of
    /// the global deny list, is only ever negated.
    #[test]
    fn no_positive_escape_is_ever_written() {
        let s = floor_store(fake().with_update(ESCAPER).with_override(
            ESCAPER,
            "[Context]\nfilesystems=xdg-run/x;host;\nsockets=session-bus;\n",
        ));
        let job = s.install(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));
        for key in ["network", "home-files", "host-files", "all-devices"] {
            s.withdraw_permission(ESCAPER, key, true, &mut none);
        }
        for key in ["home-files", "network"] {
            s.restore_permission(ESCAPER, key, true, &mut none);
        }
        s.reset_permissions(ESCAPER, true, &mut none);
        let job = s.update(ESCAPER, admin(), &mut none);
        assert_eq!(job_end(&s, job).0, Some(JobStatus::Ok));

        let global = |option: &str, name: &str| {
            ruya_flatpak::escape::GLOBAL_DENIES.contains(&format!("{option}={name}").as_str())
        };
        // `flatpak override` arguments: only negations, and the kept devices.
        for run in s.flatpak.override_runs() {
            for arg in run.iter().filter(|a| a.starts_with("--")) {
                assert!(
                    arg.starts_with("--no")
                        || arg.starts_with("--unshare=")
                        || matches!(arg.as_str(), "--system" | "--reset")
                        || matches!(arg.as_str(), "--device=input" | "--device=dri"),
                    "{run:?}"
                );
            }
        }
        // Whole keyfiles: no granted escape, no granted global token.
        let writes = s.flatpak.override_writes();
        assert!(writes.len() >= 3, "{writes:?}");
        let granted = |value: Option<&str>| -> Vec<String> {
            ruya_keyfile::list_items(value.unwrap_or(""))
                .into_iter()
                .filter(|e| !e.starts_with('!'))
                .map(str::to_owned)
                .collect()
        };
        for (_, keyfile) in writes {
            let file = ruya_keyfile::Keyfile::parse_lenient(&keyfile).unwrap();
            if let Some(context) = file.group("Context") {
                for entry in granted(context.get("filesystems")) {
                    let path = ruya_flatpak::escape::split_mode(&entry).0;
                    assert!(
                        !ruya_flatpak::escape::filesystem_escapes(&entry)
                            && !global("--nofilesystem", path),
                        "granted: {entry} in {keyfile}"
                    );
                }
                for entry in granted(context.get("sockets")) {
                    assert!(!global("--nosocket", &entry), "{keyfile}");
                }
                for entry in granted(context.get("devices")) {
                    assert!(["input", "dri"].contains(&entry.as_str()), "{keyfile}");
                }
                assert!(granted(context.get("shared")).is_empty(), "{keyfile}");
            }
            if let Some(bus) = file.group("Session Bus Policy") {
                for name in bus.keys() {
                    assert_eq!(bus.get(name), Some("none"), "{keyfile}");
                }
            }
        }
    }

    #[test]
    fn a_foreign_override_is_reported_and_reset() {
        // Written by hand: sound taken, an extra folder, the network given back explicitly.
        let foreign =
            "[Context]\nsockets=!pulseaudio;\nfilesystems=/srv;\n[Environment]\nFOO=bar\n";
        let s = perm_store(fake().with_override(STREAM, foreign));
        let (status, p) = s.get_permissions(STREAM, &mut none);
        assert_eq!(status, Status::Ok);
        assert_eq!(p.withdrawn, strings(&["audio"]));
        assert!(
            p.effective.contains(&"host-files".to_owned()),
            "an added key is reported as it is: {:?}",
            p.effective
        );
        // A withdrawal adds to it, the rest stays.
        s.withdraw_permission(STREAM, "network", true, &mut none);
        assert!(s.flatpak.override_of(STREAM).contains("FOO=bar"));
        assert_eq!(
            s.get_permissions(STREAM, &mut none).1.withdrawn,
            strings(&["network", "audio"])
        );
        assert_eq!(s.reset_permissions(STREAM, true, &mut none), Status::Ok);
        assert_eq!(s.flatpak.override_of(STREAM), "");
    }

    #[test]
    fn a_failing_override_is_failed() {
        let s = perm_store(fake());
        s.flatpak.set_override_fails(true);
        assert_eq!(s.get_permissions(STREAM, &mut none).0, Status::Failed);
        assert_eq!(
            s.withdraw_permission(STREAM, "network", true, &mut none),
            Status::Failed
        );
        assert_eq!(s.reset_permissions(STREAM, true, &mut none), Status::Failed);
    }

    #[test]
    fn uninstall_drops_the_override() {
        let s = perm_store(fake());
        s.withdraw_permission(STREAM, "network", true, &mut none);
        assert_ne!(s.flatpak.override_of(STREAM), "");
        let (status, _) = s.uninstall(STREAM, false, &mut none);
        assert_eq!(status, Status::Ok);
        drain(&s);
        assert_eq!(
            s.flatpak.override_of(STREAM),
            "",
            "no withdrawal outlives the app"
        );
        assert_eq!(
            s.flatpak.override_runs().last(),
            Some(&ruya_flatpak::reset_command(STREAM))
        );
    }

    /// The service was cut off after Flatpak removed the app and before the override was dropped.
    #[test]
    fn an_uninstall_that_was_cut_off_drops_the_override_at_the_next_start() {
        for (state, there, want) in [
            (JobState::Running, false, ""),
            // Still there, or never begun: the uninstall did not happen.
            (JobState::Running, true, NESTED_FLOOR),
            (JobState::Queued, false, NESTED_FLOOR),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let file = dir.path().join("jobs");
            left_behind(&file, JobKind::Remove, state, ESCAPER);
            let mut f = fake()
                .with_app("ruyaos", ESCAPER, 1)
                .with_metadata(ESCAPER, NESTED)
                .with_override(ESCAPER, NESTED_FLOOR);
            if there {
                f = f.with_installed("ruyaos", ESCAPER, 1);
            }
            let s = file_store(f, &file);
            s.recover();
            assert_eq!(s.flatpak.override_of(ESCAPER), want, "{state:?}, {there}");
        }
    }

    /// The service is cut off a second time while it drops the override: the job is not stored as
    /// finished yet, so the start after that drops it.
    #[test]
    fn a_second_cut_while_the_override_is_dropped_leaves_the_job_to_the_next_start() {
        let dir = tempfile::tempdir().unwrap();
        let (file, cut) = (dir.path().join("jobs"), dir.path().join("cut"));
        left_behind(&file, JobKind::Remove, JobState::Running, ESCAPER);
        let fake = || {
            fake()
                .with_app("ruyaos", ESCAPER, 1)
                .with_metadata(ESCAPER, NESTED)
                .with_override(ESCAPER, NESTED_FLOOR)
        };
        let s = file_store(fake(), &file);
        let (from, to) = (file.clone(), cut.clone());
        // The job table as it is on disk at that moment is what the next start finds.
        s.flatpak.at_next_reset_override(move || {
            std::fs::copy(from, to).unwrap();
        });
        s.recover();
        assert_eq!(s.list_jobs()[0].status, Some(JobStatus::Ok));

        let s = file_store(fake(), &cut);
        s.recover();
        assert_eq!(s.flatpak.override_of(ESCAPER), "");
        assert_eq!(s.list_jobs()[0].status, Some(JobStatus::Ok));
    }

    /// The app is being installed again when the uninstall of the last run is settled: the floor its
    /// ready hook wrote stays, before the deploy and after it.
    #[test]
    fn a_late_drop_leaves_the_floor_of_an_app_installed_again() {
        for deployed in [false, true] {
            let dir = tempfile::tempdir().unwrap();
            let file = dir.path().join("jobs");
            left_behind(&file, JobKind::Remove, JobState::Running, ESCAPER);
            let s = std::sync::Arc::new(file_store(
                fake()
                    .with_app("ruyaos", ESCAPER, 1)
                    .with_metadata(ESCAPER, NESTED)
                    .with_progress(&[50, 100]),
                &file,
            ));
            let (seen, saw) = std::sync::mpsc::channel();
            let hook = s.clone();
            s.flatpak.at_step(1, move || {
                // `recover` reads the installed set first; the app may be deployed right after.
                if deployed {
                    let flatpak = hook.clone();
                    hook.flatpak.after_next_installed(move || {
                        flatpak.flatpak.add_installed("ruyaos", ESCAPER, 1);
                        flatpak.state().next = None;
                    });
                }
                hook.recover();
                let _ = seen.send(hook.flatpak.override_of(ESCAPER));
            });
            let job = s.install(ESCAPER, admin(), &mut none);
            assert_eq!(job.0, Status::Ok);
            drain(&s);
            assert_eq!(saw.recv().unwrap(), NESTED_FLOOR, "deployed {deployed}");
        }
    }

    #[test]
    fn a_failed_uninstall_keeps_the_override() {
        let s = perm_store(fake());
        s.withdraw_permission(STREAM, "network", true, &mut none);
        s.uninstall(STREAM, false, &mut none);
        s.flatpak.fail_next(FlatpakError::Other("busy".into()));
        drain(&s);
        assert_eq!(
            s.flatpak.override_of(STREAM),
            "[Context]\nshared=!network;\n"
        );
    }
}
