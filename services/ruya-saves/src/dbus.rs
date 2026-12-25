//! `org.ruyaos.Saves1` over `service.rs`: who may call, the replies, the signals in the order of what they tell, and
//! the time. The bus policy names the callers; the methods of ruya-session alone are checked here as
//! well, by the caller's uid.

use std::future::Future;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use async_io::Timer;
use async_lock::Mutex;
use event_listener::Event;
use futures_lite::future::{or, race, zip};
use ruya_flatpak::maker::{installed_apps, Apps, InstalledRow};
use ruya_flatpak::valid_session_app_id;
use ruya_ids::{valid_entry_id, MAX_PAGE};
use ruya_jobs::record::Dict;
use ruya_saves_format::answer::{read_done, read_list};
use ruya_saves_format::run::Ended;
use zbus::message::Header;
use zbus::object_server::SignalEmitter;
use zbus::zvariant::OwnedValue;
use zbus::{interface, Connection};

use crate::records;
use crate::service::{Effect, Now, Outcome, RunKind, Saves};
use crate::status::Status;

pub const BUS_NAME: &str = "org.ruyaos.Saves1";
pub const OBJECT_PATH: &str = "/org/ruyaos/Saves1";

/// How long another service is waited for before its answer counts as not known.
const ASKED: Duration = Duration::from_secs(3);
/// How long [`SavesIface::forget`] waits for a run (08 §4.1).
const FORGET: Duration = Duration::from_secs(10);

/// The state, and the news of a change of it.
pub struct Shared {
    saves: Mutex<Saves>,
    /// Something changed: the timer and Forget look again.
    changed: Event,
    left: Event,
    /// The process was asked to end.
    stopped: AtomicBool,
}

fn now() -> Now {
    let time = SystemTime::now().duration_since(UNIX_EPOCH);
    Now {
        at: Instant::now(),
        time: time.map_or(0, |t| i64::try_from(t.as_secs()).unwrap_or(i64::MAX)),
    }
}

/// `asked`, or `None` after [`ASKED`].
async fn within<T>(asked: impl Future<Output = Option<T>>) -> Option<T> {
    race(asked, async {
        Timer::after(ASKED).await;
        None
    })
    .await
}

/// The present, when systemd calls the console's clock synchronised; not known is not trusted.
async fn trusted_time(connection: &Connection) -> Option<i64> {
    const TIMEDATE: &str = "org.freedesktop.timedate1";
    let asked = async {
        let reply = connection.call_method(
            Some(TIMEDATE),
            "/org/freedesktop/timedate1",
            Some("org.freedesktop.DBus.Properties"),
            "Get",
            &(TIMEDATE, "NTPSynchronized"),
        );
        let value: OwnedValue = reply.await.ok()?.body().deserialize().ok()?;
        bool::try_from(value).ok()
    };
    within(asked).await?.then(|| now().time)
}

/// The installed apps, their commits and makers. A plain call: a proxy's cache would ask for properties, which the
/// policy does not allow.
async fn apps(connection: &Connection) -> Option<Apps> {
    const LIBRARY: &str = "org.ruyaos.Library1";
    let asked = async {
        let reply = connection.call_method(
            Some(LIBRARY),
            "/org/ruyaos/Library1",
            Some(LIBRARY),
            "InstalledApps",
            &(),
        );
        let (status, rows): (String, Vec<InstalledRow>) =
            reply.await.ok()?.body().deserialize().ok()?;
        installed_apps(&status, rows)
    };
    within(asked).await
}

impl Shared {
    /// Lets `call` change the state and sends what follows from it before anybody else changes it, so that no
    /// signal overtakes another.
    async fn act<T>(
        &self,
        emitter: &SignalEmitter<'_>,
        call: impl FnOnce(&mut Saves, Now) -> T,
    ) -> T {
        let mut saves = self.saves.lock().await;
        let answer = call(&mut saves, now());
        let mut left = false;
        for effect in saves.effects() {
            left |= effect == Effect::Exit;
            if let Err(e) = send(emitter, saves.profile(), effect).await {
                eprintln!("ruya-saves: a signal was not sent: {e}");
            }
        }
        drop(saves);
        self.changed.notify(usize::MAX);
        if left {
            self.left.notify(usize::MAX);
        }
        answer
    }

    /// Waits for the time a run has, for ever.
    pub async fn keep_time(&self, connection: &Connection) -> zbus::Result<()> {
        let emitter = SignalEmitter::new(connection, OBJECT_PATH)?;
        loop {
            // Heard before the state is read, so that no change is missed.
            let changed = self.changed.listen();
            let due = self.saves.lock().await.deadline();
            let timer = async {
                match due {
                    Some(at) => Timer::at(at).await,
                    None => std::future::pending().await,
                };
                true
            };
            let is_due = or(timer, async {
                changed.await;
                false
            });
            if !is_due.await {
                continue;
            }
            let asks = self.saves.lock().await.asks_clock(Instant::now());
            let known = match asks {
                true => trusted_time(connection).await,
                false => None,
            };
            self.act(&emitter, |saves, now| saves.tick(known, now))
                .await;
        }
    }

    /// The process shall end (SIGTERM).
    pub fn stop(&self) {
        self.stopped.store(true, Ordering::Release);
        self.left.notify(usize::MAX);
    }

    /// Ends when another profile signed in, nobody is left, or [`Self::stop`] was called.
    pub async fn wait_to_leave(&self) {
        loop {
            let left = self.left.listen();
            if self.stopped.load(Ordering::Acquire) || self.saves.lock().await.is_leaving() {
                return;
            }
            left.await;
        }
    }

    /// Ends the service in order: nothing is known any more, the name goes, so that the next call starts a new
    /// process, and every call that came before is answered; then the connection closes. systemd stops a unit of
    /// Type=dbus as soon as its name is gone: its SIGTERM is one more [`Self::stop`] and cuts nothing off.
    /// `connection` must be the last one held outside of it: a clone that lives on keeps this waiting for ever.
    pub async fn leave(&self, connection: Connection) -> zbus::Result<()> {
        let emitter = SignalEmitter::new(&connection, OBJECT_PATH)?;
        self.act(&emitter, |saves, now| {
            if !saves.is_leaving() {
                let _ = saves.signed_in("", Vec::new(), Vec::new(), now);
            }
        })
        .await;
        drop(emitter);
        connection.release_name(BUS_NAME).await?;
        connection.graceful_shutdown().await;
        Ok(())
    }
}

async fn send(emitter: &SignalEmitter<'_>, profile: &str, effect: Effect) -> zbus::Result<()> {
    match effect {
        Effect::RunWanted(run) => SavesIface::run_wanted(emitter, &run).await,
        Effect::RunUnwanted(run) => SavesIface::run_unwanted(emitter, &run).await,
        Effect::Games(games) => SavesIface::games_changed(emitter, profile, &games).await,
        Effect::Job(job) => SavesIface::job_changed(emitter, profile, &job).await,
        Effect::Full { app, full } => SavesIface::full_changed(emitter, profile, &app, full).await,
        Effect::Exit => Ok(()),
    }
}

/// One page of `all`: how many there are, and those from `offset` on.
fn page<T>(all: Vec<T>, offset: u32, limit: u32) -> (u32, impl Iterator<Item = T>) {
    let total = all.len() as u32;
    let page = all.into_iter().skip(offset as usize).take(limit as usize);
    (total, page)
}

fn valid_page(limit: u32) -> Result<(), Status> {
    match limit as usize <= MAX_PAGE {
        true => Ok(()),
        false => Err(Status::InvalidArgument),
    }
}

fn valid_id(id: &str) -> Result<(), Status> {
    match valid_entry_id(id) {
        true => Ok(()),
        false => Err(Status::InvalidArgument),
    }
}

/// A status, a total and a page of records. (An interface method spells the tuple out: zbus sees a name as one
/// argument.)
type Page = (String, u32, Vec<Dict>);

fn reply(answer: Result<(u32, Vec<Dict>), Status>) -> Page {
    let status = Status::of(&answer).to_owned();
    let (total, records) = answer.unwrap_or_default();
    (status, total, records)
}

fn job_reply(answer: Result<String, Status>) -> (String, String) {
    let status = Status::of(&answer).to_owned();
    (status, answer.unwrap_or_default())
}

/// ListGames' reply.
pub type GamesReply = (String, u32, Vec<Dict>, Vec<Dict>, Dict);

pub fn games_reply(
    saves: &mut Saves,
    profile: &str,
    offset: u32,
    limit: u32,
    now: Now,
) -> GamesReply {
    let checked = saves.check_profile(profile).and(valid_page(limit));
    if checked.is_err() {
        let status = Status::of(&checked).to_owned();
        return (status, 0, Vec::new(), Vec::new(), Dict::new());
    }
    saves.opened(now);
    let (total, games) = page(saves.catalogue().games(), offset, limit);
    let games = games.map(|g| {
        let (running, installed) = (saves.is_running(&g.app), saves.is_installed(&g.app));
        records::game(g, running, installed)
    });
    let games = games.collect();
    let apps = saves.apps().iter().map(records::app).collect();
    let summary = records::summary(&saves.summary());
    (Status::Ok.as_str().to_owned(), total, games, apps, summary)
}

fn slots(
    saves: &Saves,
    profile: &str,
    game: &str,
    offset: u32,
    limit: u32,
) -> Result<(u32, Vec<Dict>), Status> {
    saves.check_profile(profile)?;
    valid_id(game).and(valid_page(limit))?;
    let catalogue = saves.catalogue();
    let game = catalogue.game(game).ok_or(Status::NotFound)?;
    let line = catalogue.line(game);
    let mut slots: Vec<_> = line.iter().flat_map(|l| &l.slots).collect();
    let time = |s: &ruya_saves_format::answer::Slot| s.save.as_ref().map(|s| s.saved_at);
    // The newest first; one of which nothing is known last.
    slots.sort_by(|a, b| (time(b), a.kind, &a.slot).cmp(&(time(a), b.kind, &b.slot)));
    let (total, slots) = page(slots, offset, limit);
    Ok((total, slots.map(records::slot).collect()))
}

/// The versions of `game`, or of no game the damaged ones of `app`.
fn versions(
    saves: &Saves,
    profile: &str,
    of: Of<'_>,
    offset: u32,
    limit: u32,
) -> Result<(u32, Vec<Dict>), Status> {
    saves.check_profile(profile)?;
    valid_page(limit)?;
    let catalogue = saves.catalogue();
    let (app, versions): (&str, Vec<_>) = match of {
        Of::Game(id) => {
            valid_id(id)?;
            let game = catalogue.game(id).ok_or(Status::NotFound)?;
            (&game.app, catalogue.versions(game).collect())
        }
        Of::Damaged(app) => {
            if !valid_session_app_id(app) {
                return Err(Status::InvalidArgument);
            }
            let line = catalogue.app(app).ok_or(Status::NotFound)?;
            (app, line.versions.iter().filter(|v| v.damaged).collect())
        }
    };
    let (total, versions) = page(versions, offset, limit);
    let versions = versions.map(|v| records::version(app, v).ok_or(Status::Failed));
    Ok((total, versions.collect::<Result<_, _>>()?))
}

/// Whose versions are asked for.
enum Of<'a> {
    Game(&'a str),
    Damaged(&'a str),
}

/// What came of a run, by ruya-session's word and what the agent printed; `None` for a word that is none, or data that
/// goes with no other word than "done". The data is read off the bus's executor: it may be 32 MiB.
async fn read_outcome(word: &str, kind: RunKind, data: Vec<u8>) -> Option<Outcome> {
    let ended = Ended::from_word(word)?;
    if ended != Ended::Done && !data.is_empty() {
        return None;
    }
    Some(match ended {
        Ended::Done => {
            let read = move || match kind {
                RunKind::List => read_list(&data).map(|list| Outcome::List(Box::new(list))),
                _ => read_done(&data).map(|done| Outcome::Done(Box::new(done))),
            };
            let read = blocking::unblock(read).await;
            read.unwrap_or_else(|| {
                eprintln!(
                    "ruya-saves: the answer of a {} run was refused",
                    kind.word()
                );
                Outcome::Refused
            })
        }
        Ended::NoData => Outcome::NoData,
        Ended::Running => Outcome::Running,
        Ended::Cancelled => Outcome::Cancelled,
        Ended::Busy => Outcome::Busy,
        Ended::Failed => Outcome::Failed,
    })
}

pub struct SavesIface {
    shared: Arc<Shared>,
    /// Development (`--session`): no caller is refused.
    everyone: bool,
}

impl SavesIface {
    pub fn new(saves: Saves, everyone: bool) -> SavesIface {
        let shared = Shared {
            saves: Mutex::new(saves),
            changed: Event::new(),
            left: Event::new(),
            stopped: AtomicBool::new(false),
        };
        SavesIface {
            shared: Arc::new(shared),
            everyone,
        }
    }

    pub fn shared(&self) -> Arc<Shared> {
        self.shared.clone()
    }

    /// Whether root called, which is ruya-session, ruya-store and ruya-play.
    async fn by_root(&self, header: &Header<'_>, connection: &Connection) -> Result<(), Status> {
        if self.everyone {
            return Ok(());
        }
        match ruya_bus::sender_uid(connection, header).await {
            Some(0) => Ok(()),
            uid => {
                eprintln!("ruya-saves: refused a root-only call from uid {uid:?}");
                Err(Status::NotAllowed)
            }
        }
    }

    /// Lets `call` change the state when root called; the status it answers.
    async fn root_acts(
        &self,
        header: &Header<'_>,
        connection: &Connection,
        emitter: &SignalEmitter<'_>,
        call: impl FnOnce(&mut Saves, Now) -> Result<(), Status>,
    ) -> String {
        let answer = match self.by_root(header, connection).await {
            Ok(()) => self.shared.act(emitter, call).await,
            refused => refused,
        };
        Status::of(&answer).to_owned()
    }
}

#[interface(name = "org.ruyaos.Saves1")]
impl SavesIface {
    #[zbus(out_args("status", "total", "games", "apps", "summary"))]
    async fn list_games(
        &self,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        profile: String,
        offset: u32,
        limit: u32,
    ) -> (String, u32, Vec<Dict>, Vec<Dict>, Dict) {
        let games = |saves: &mut Saves, now| games_reply(saves, &profile, offset, limit, now);
        self.shared.act(&emitter, games).await
    }

    #[zbus(out_args("status", "total", "slots"))]
    async fn list_slots(
        &self,
        profile: String,
        game: String,
        offset: u32,
        limit: u32,
    ) -> (String, u32, Vec<Dict>) {
        let saves = self.shared.saves.lock().await;
        reply(slots(&saves, &profile, &game, offset, limit))
    }

    #[zbus(out_args("status", "total", "versions"))]
    async fn list_versions(
        &self,
        profile: String,
        game: String,
        offset: u32,
        limit: u32,
    ) -> (String, u32, Vec<Dict>) {
        let saves = self.shared.saves.lock().await;
        reply(versions(&saves, &profile, Of::Game(&game), offset, limit))
    }

    #[zbus(out_args("status", "total", "versions"))]
    async fn list_damaged(
        &self,
        profile: String,
        app: String,
        offset: u32,
        limit: u32,
    ) -> (String, u32, Vec<Dict>) {
        let saves = self.shared.saves.lock().await;
        reply(versions(&saves, &profile, Of::Damaged(&app), offset, limit))
    }

    #[zbus(out_args("status", "job"))]
    async fn keep(
        &self,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        profile: String,
        game: String,
    ) -> (String, String) {
        let keep = |saves: &mut Saves, now| {
            saves.check_profile(&profile).and(valid_id(&game))?;
            saves.keep(&game, now)
        };
        job_reply(self.shared.act(&emitter, keep).await)
    }

    #[zbus(out_args("status", "job"))]
    async fn set_kept(
        &self,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        profile: String,
        version: String,
        kept: bool,
    ) -> (String, String) {
        let set = |saves: &mut Saves, now| {
            saves.check_profile(&profile).and(valid_id(&version))?;
            saves.set_kept(&version, kept, now)
        };
        job_reply(self.shared.act(&emitter, set).await)
    }

    #[zbus(out_args("status", "job"))]
    async fn delete_version(
        &self,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        profile: String,
        version: String,
    ) -> (String, String) {
        let delete = |saves: &mut Saves, now| {
            saves.check_profile(&profile).and(valid_id(&version))?;
            saves.delete_version(&version, now)
        };
        job_reply(self.shared.act(&emitter, delete).await)
    }

    #[zbus(out_args("status", "jobs"))]
    async fn list_jobs(&self, profile: String) -> (String, Vec<Dict>) {
        let saves = self.shared.saves.lock().await;
        let checked = saves.check_profile(&profile);
        let jobs = checked.is_ok().then(|| saves.jobs());
        (Status::of(&checked).to_owned(), jobs.unwrap_or_default())
    }

    #[zbus(out_args("status"))]
    async fn signed_in(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        profile: String,
        running: Vec<String>,
        skip: Vec<String>,
    ) -> String {
        let sign_in = |saves: &mut Saves, now| saves.signed_in(&profile, running, skip, now);
        let status = self.root_acts(&header, connection, &emitter, sign_in).await;
        // The name goes before the answer does: the caller's next call starts a new process and never meets this one.
        if self.shared.saves.lock().await.is_leaving() {
            if let Err(e) = connection.release_name(BUS_NAME).await {
                eprintln!("ruya-saves: the bus name was not released: {e}");
            }
        }
        status
    }

    #[zbus(out_args("status"))]
    async fn app_started(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        profile: String,
        app: String,
    ) -> String {
        let started = |saves: &mut Saves, now| saves.app_started(&profile, &app, now);
        self.root_acts(&header, connection, &emitter, started).await
    }

    #[zbus(out_args("status"))]
    async fn app_ended(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        profile: String,
        app: String,
        clean: bool,
    ) -> String {
        let ended = |saves: &mut Saves, now| saves.app_ended(&profile, &app, clean, now);
        self.root_acts(&header, connection, &emitter, ended).await
    }

    #[zbus(out_args("status", "profile", "app", "kind", "request"))]
    async fn take_run(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        run: String,
    ) -> (String, String, String, String, String) {
        let none = |status: Status| {
            let empty = String::new;
            (
                status.as_str().to_owned(),
                empty(),
                empty(),
                empty(),
                empty(),
            )
        };
        if let Err(refused) = self.by_root(&header, connection).await {
            return none(refused);
        }
        // What others say is asked for before the state is held.
        let kind = self.shared.saves.lock().await.kind_of(&run);
        let trusted = async {
            match kind {
                Some(RunKind::Version | RunKind::Store) => trusted_time(connection).await,
                _ => None,
            }
        };
        let installed = async {
            match kind {
                Some(RunKind::Version) => apps(connection).await,
                _ => None,
            }
        };
        let (trusted, installed) = zip(trusted, installed).await;
        let take = |saves: &mut Saves, now| {
            saves.set_installed(installed);
            saves.take(&run, trusted.is_some(), now)
        };
        match self.shared.act(&emitter, take).await {
            Ok(taken) => (
                Status::Ok.as_str().to_owned(),
                taken.profile,
                taken.app,
                taken.kind.word().to_owned(),
                taken.request,
            ),
            Err(status) => none(status),
        }
    }

    #[zbus(out_args("status"))]
    async fn put_result(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        run: String,
        outcome: String,
        data: Vec<u8>,
    ) -> String {
        if let Err(refused) = self.by_root(&header, connection).await {
            return refused.as_str().to_owned();
        }
        let Some(kind) = self.shared.saves.lock().await.kind_of(&run) else {
            return Status::NotFound.as_str().to_owned();
        };
        let Some(outcome) = read_outcome(&outcome, kind, data).await else {
            return Status::InvalidArgument.as_str().to_owned();
        };
        let (known, installed) = match kind {
            RunKind::List => zip(trusted_time(connection), apps(connection)).await,
            _ => (None, None),
        };
        let put = |saves: &mut Saves, now| {
            saves.set_installed(installed);
            saves.put(&run, outcome, known, now)
        };
        Status::of(&self.shared.act(&emitter, put).await).to_owned()
    }

    #[zbus(out_args("status"))]
    async fn forget(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
        app: String,
    ) -> String {
        if let Err(refused) = self.by_root(&header, connection).await {
            return refused.as_str().to_owned();
        }
        let forget = |saves: &mut Saves, now| saves.forget(&app, now);
        let run = match self.shared.act(&emitter, forget).await {
            Ok(Some(run)) => run,
            answer => return Status::of(&answer).to_owned(),
        };
        let ended = async {
            loop {
                let changed = self.shared.changed.listen();
                if !self.shared.saves.lock().await.is_out(&run) {
                    return Status::Ok;
                }
                changed.await;
            }
        };
        let too_long = async {
            Timer::after(FORGET).await;
            Status::Busy
        };
        or(ended, too_long).await.as_str().to_owned()
    }

    #[zbus(signal)]
    async fn run_wanted(emitter: &SignalEmitter<'_>, run: &str) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn run_unwanted(emitter: &SignalEmitter<'_>, run: &str) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn games_changed(
        emitter: &SignalEmitter<'_>,
        profile: &str,
        games: &[String],
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn job_changed(
        emitter: &SignalEmitter<'_>,
        profile: &str,
        job: &Dict,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn full_changed(
        emitter: &SignalEmitter<'_>,
        profile: &str,
        app: &str,
        full: bool,
    ) -> zbus::Result<()>;
}
