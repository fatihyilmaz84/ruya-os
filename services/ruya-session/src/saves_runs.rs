//! When ruya-session runs the saves agent for `ruya-saves` (ADR-067, 08-saves.md §3.2 and §4.1, RUY-146). Without a bus,
//! a process or a clock of its own; `saves_feed.rs` (Linux) has those.
//!
//! - [`Gate`] is what every thread asks at once: which runs are out, which apps are being launched, who is signed in.
//!   A version of an app is never begun while the app has an instance or a launch, and a launch
//!   ([`Gate::launching`]) stops the version run of its own app and waits for its end. Neither goes through the
//!   feed's queue, so a slow `ruya-saves` holds up no launch.
//! - [`Feed`] takes everything that happened, in order, from one channel, and is alone in calling `ruya-saves`: who is
//!   signed in, which app started and ended, which run to take and what came of it.
//!
//! **One process of `ruya-saves` holds one profile**, so whatever belongs to a process is sent to its own bus address (the
//! unique name), never to the service's: a run is taken from the process that offered it, and its answer goes back to
//! that one or to nobody. No answer about one profile can reach the process of the next, nor start one.

use std::collections::{BTreeMap, VecDeque};
use std::future::Future;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use async_channel::{Receiver, Sender};
use ruya_flatpak::valid_session_app_id;
use ruya_ids::valid_profile_id;
use ruya_saves_format::request::MAX_REQUEST;
pub use ruya_saves_format::run::{Ended, RunKind};

use crate::spawner::{saves_app_unit, saves_list_unit};

/// How long a launch waits for the version run it stopped (about 70 ms, RUY-136). After that it goes on: the agent
/// looks at the files a second time and drops a version of files that changed.
pub const STOP_WAIT: Duration = Duration::from_secs(5);
/// When a sign-in that could not be told is tried again, each time after the one before. The next thing that happens
/// tries as well.
pub const RETRIES: [Duration; 5] = [
    Duration::from_secs(1),
    Duration::from_secs(2),
    Duration::from_secs(4),
    Duration::from_secs(8),
    Duration::from_secs(16),
];
/// How often "again" is taken at once: the service held another profile, and the next call starts a new process.
const AGAIN: usize = 3;
/// How many processes of the service are remembered as told already.
const KNOWN_OWNERS: usize = 16;

/// Something that happened.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Trigger {
    /// Every app that outlived a restart of this service is known now, or no longer looked for: who runs can be told.
    Adopted,
    /// This profile is signed in now ("" = nobody).
    Active(String),
    /// The bus name of `ruya-saves` went from `old` to `new` ("" = nobody).
    Owner { old: String, new: String },
    /// The first instance of `app` was started.
    Started { profile: String, app: String },
    /// The last instance of `app` ended; `clean`: by itself or by Stop.
    Ended {
        profile: String,
        app: String,
        clean: bool,
    },
    /// A launch of `app` that kept a version from being made is over; the app may not have started.
    Released { profile: String, app: String },
    /// RunWanted of the process at `from`.
    Wanted { run: String, from: String },
    /// RunUnwanted of the process at `from`.
    Unwanted { run: String, from: String },
    /// A run is over, its unit gone.
    Finished {
        run: String,
        from: String,
        ended: Ended,
        data: Vec<u8>,
    },
}

#[derive(Debug)]
struct Launch {
    n: u64,
    profile: String,
    app: String,
    /// A version run was stopped or refused for it.
    hindered: bool,
}

#[derive(Debug)]
struct Out {
    n: u64,
    run: String,
    from: String,
    profile: String,
    app: String,
    kind: RunKind,
    unit: String,
    cancelled: Arc<AtomicBool>,
}

impl Out {
    fn reads(&self, profile: &str, app: &str) -> bool {
        self.kind == RunKind::Version && self.profile == profile && self.app == app
    }

    fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
    }
}

#[derive(Debug, Default)]
struct State {
    /// "" while nobody is signed in, or it is not known yet.
    active: String,
    launches: Vec<Launch>,
    runs: Vec<Out>,
    count: u64,
}

impl State {
    fn number(&mut self) -> u64 {
        self.count += 1;
        self.count
    }
}

/// Which runs are out and which apps are being launched. Its lock is held for a look alone; whoever holds the session's
/// lock never takes it (`begin` takes the session's under it).
#[derive(Debug)]
pub struct Gate {
    state: Mutex<State>,
    triggers: Sender<Trigger>,
}

/// Where a run belongs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Place {
    pub run: String,
    /// The process of `ruya-saves` that handed it out.
    pub from: String,
    pub profile: String,
    pub kind: RunKind,
    /// "" for a list.
    pub app: String,
}

impl Gate {
    /// The gate, and the triggers the [`Feed`] takes.
    pub fn new() -> (Arc<Gate>, Receiver<Trigger>) {
        let (triggers, heard) = async_channel::unbounded();
        let state = Mutex::default();
        (Arc::new(Gate { state, triggers }), heard)
    }

    /// Where the triggers go (`Session::with_saves`, the watch of the bus).
    pub fn triggers(&self) -> Sender<Trigger> {
        self.triggers.clone()
    }

    fn state(&self) -> MutexGuard<'_, State> {
        // Every change is one insert or removal, so a panic elsewhere leaves it whole.
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn tell(&self, trigger: Trigger) {
        let _ = self.triggers.try_send(trigger);
    }

    /// `profile` is signed in now ("" = nobody). What only reads for a profile that left ends; a run that writes a
    /// version or a store ends by itself (08 §4.3).
    pub fn signed_in(&self, profile: &str) {
        let mut state = self.state();
        state.active = profile.to_owned();
        let of_others = |out: &&Out| out.kind == RunKind::List && out.profile != profile;
        state.runs.iter().filter(of_others).for_each(Out::cancel);
        self.tell(Trigger::Active(profile.to_owned()));
    }

    pub fn is_active(&self, profile: &str) -> bool {
        !profile.is_empty() && self.state().active == profile
    }

    /// An app is about to be started: no version of it begins from now on, until what this returns is dropped, and one
    /// that is being made is stopped ([`Launching::wait`]). Take it before the instance exists, drop
    /// it after.
    pub fn launching(self: &Arc<Self>, profile: &str, app: &str) -> Launching {
        let mut state = self.state();
        let hindered = state.runs.iter().any(|out| out.reads(profile, app));
        if hindered {
            // Before that run can end, so that ruya-saves knows why it was stopped.
            self.tell(Trigger::Started {
                profile: profile.to_owned(),
                app: app.to_owned(),
            });
        }
        let reads = |out: &&Out| out.reads(profile, app);
        state.runs.iter().filter(reads).for_each(Out::cancel);
        let n = state.number();
        state.launches.push(Launch {
            n,
            profile: profile.to_owned(),
            app: app.to_owned(),
            hindered,
        });
        Launching {
            gate: self.clone(),
            n,
        }
    }

    /// Begins the run at `place`, or says why not. `runs`: whether the app has an instance; asked under the gate's
    /// lock, after the launches: one that is over by then has left its instance.
    pub fn begin(
        self: &Arc<Self>,
        place: Place,
        runs: impl FnOnce() -> bool,
    ) -> Result<Run, Ended> {
        let mut state = self.state();
        if state.active != place.profile {
            return Err(Ended::Cancelled);
        }
        let (profile, app) = (place.profile.as_str(), place.app.as_str());
        if place.kind == RunKind::Version {
            let launches = state.launches.iter_mut();
            let mut launches = launches
                .filter(|l| l.profile == profile && l.app == app)
                .peekable();
            if launches.peek().is_some() {
                launches.for_each(|l| l.hindered = true);
                return Err(Ended::Running);
            }
            if runs() {
                return Err(Ended::Running);
            }
        }
        let n = state.number();
        let unit = match place.kind {
            RunKind::List => saves_list_unit(n),
            RunKind::Version | RunKind::Store => saves_app_unit(app),
        };
        // The unit's name is the lock (systemd holds it for runs this process does not know, too); this spares a try.
        if (state.runs.iter()).any(|out| out.profile == profile && out.unit == unit) {
            return Err(Ended::Busy);
        }
        let cancelled = Arc::new(AtomicBool::new(false));
        state.runs.push(Out {
            n,
            run: place.run.clone(),
            from: place.from.clone(),
            profile: place.profile.clone(),
            app: place.app.clone(),
            kind: place.kind,
            unit: unit.clone(),
            cancelled: cancelled.clone(),
        });
        Ok(Run {
            gate: self.clone(),
            n,
            place,
            unit,
            cancelled,
        })
    }

    /// The run `run` of the process at `from` shall end. One that is not out is ignored.
    pub fn cancel(&self, run: &str, from: &str) {
        let state = self.state();
        let named = |out: &&Out| out.run == run && out.from == from;
        state.runs.iter().filter(named).for_each(Out::cancel);
    }

    /// Of `units`, the ones no run of this process has: left by one that is gone.
    pub fn leftovers(&self, profile: &str, units: Vec<String>) -> Vec<String> {
        let state = self.state();
        let known = |unit: &String| {
            (state.runs.iter()).any(|out| out.profile == profile && out.unit == *unit)
        };
        units.into_iter().filter(|unit| !known(unit)).collect()
    }
}

/// An app that is being started ([`Gate::launching`]).
#[derive(Debug)]
pub struct Launching {
    gate: Arc<Gate>,
    n: u64,
}

impl Launching {
    fn waits(&self) -> bool {
        let state = self.gate.state();
        let own = state.launches.iter().find(|l| l.n == self.n);
        own.is_some_and(|l| state.runs.iter().any(|out| out.reads(&l.profile, &l.app)))
    }

    /// Waits until the version run it stopped is gone, for at most `limit`. True when it is.
    pub async fn wait(&self, limit: Duration) -> bool {
        let start = Instant::now();
        while self.waits() {
            if start.elapsed() >= limit {
                return false;
            }
            async_io::Timer::after(Duration::from_millis(10)).await;
        }
        true
    }
}

impl Drop for Launching {
    fn drop(&mut self) {
        let mut state = self.gate.state();
        let Some(at) = state.launches.iter().position(|l| l.n == self.n) else {
            return;
        };
        let launch = state.launches.remove(at);
        drop(state);
        if launch.hindered {
            self.gate.tell(Trigger::Released {
                profile: launch.profile,
                app: launch.app,
            });
        }
    }
}

/// A run that is out ([`Gate::begin`]).
#[derive(Debug)]
pub struct Run {
    gate: Arc<Gate>,
    n: u64,
    pub place: Place,
    pub unit: String,
    cancelled: Arc<AtomicBool>,
}

impl Run {
    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }

    /// Its unit is gone, or never was. The gate knows it no longer when the feed hears of it.
    pub fn finish(self, ended: Ended, data: Vec<u8>) {
        let (gate, place) = (self.gate.clone(), self.place.clone());
        // Under one lock: a launch that waits for this run goes on, and tells what it did, only after this.
        let mut state = gate.state();
        state.runs.retain(|out| out.n != self.n);
        gate.tell(Trigger::Finished {
            run: place.run,
            from: place.from,
            ended,
            data,
        });
        drop(state);
    }
}

impl Drop for Run {
    fn drop(&mut self) {
        self.gate.state().runs.retain(|out| out.n != self.n);
    }
}

/// `TakeRun`'s reply.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Taken {
    pub status: String,
    pub profile: String,
    pub app: String,
    pub kind: String,
    pub request: String,
}

/// `org.ruyaos.Saves1` as the feed calls it. `to` is the bus address of one process; an error is any call without an
/// answer.
pub trait Service {
    /// `SignedIn` of a profile, which starts the service: the status and the address of the process that answered.
    fn sign_in(
        &self,
        profile: &str,
        running: Vec<String>,
        skip: Vec<String>,
    ) -> impl Future<Output = Result<(String, String), String>>;
    /// `SignedIn("")`, only to a process that is there.
    fn sign_out(&self) -> impl Future<Output = Result<(), String>>;
    fn app_started(
        &self,
        to: &str,
        profile: &str,
        app: &str,
    ) -> impl Future<Output = Result<String, String>>;
    fn app_ended(
        &self,
        to: &str,
        profile: &str,
        app: &str,
        clean: bool,
    ) -> impl Future<Output = Result<String, String>>;
    fn take_run(&self, to: &str, run: &str) -> impl Future<Output = Result<Taken, String>>;
    fn put_result(
        &self,
        to: &str,
        run: &str,
        ended: Ended,
        data: Vec<u8>,
    ) -> impl Future<Output = Result<String, String>>;
}

/// The console around the feed.
pub trait Host {
    /// Whether the profile's manager answers. Runs of the agent that a process before this one left there are stopped:
    /// nobody waits for them, and a launch would not know them.
    fn is_ready(&self, profile: &str) -> bool;
    /// The profile's apps that run, are paused or start.
    fn running(&self, profile: &str) -> Vec<String>;
    /// The apps whose saves are left alone.
    fn skip(&self) -> Vec<String>;
    /// Carries the run out without waiting for it, then [`Run::finish`].
    fn carry_out(&self, run: Run, request: String);
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum AppEvent {
    Started,
    Ended { clean: bool },
}

/// Tells `ruya-saves` what happens and takes its runs ([module](self)).
pub struct Feed<S, H> {
    gate: Arc<Gate>,
    service: S,
    host: H,
    adopted: bool,
    /// Who is signed in, as far as the triggers were taken; `None` before the first.
    active: Option<String>,
    /// The process that knows who is signed in.
    told: Option<String>,
    /// The last processes that answered a sign-in: their name's change of owner is no news.
    known: VecDeque<String>,
    /// How each app of the profile ended last.
    ends: BTreeMap<String, bool>,
    /// The next try of a sign-in, and how many there were.
    due: Option<Instant>,
    tries: usize,
}

impl<S: Service, H: Host> Feed<S, H> {
    pub fn new(gate: Arc<Gate>, service: S, host: H) -> Self {
        Feed {
            gate,
            service,
            host,
            adopted: false,
            active: None,
            told: None,
            known: VecDeque::new(),
            ends: BTreeMap::new(),
            due: None,
            tries: 0,
        }
    }

    /// Runs until the triggers end.
    pub async fn follow(mut self, triggers: Receiver<Trigger>) {
        loop {
            let next = async { Some(triggers.recv().await.ok()) };
            let due = self.due;
            let retry = async {
                match due {
                    Some(at) => async_io::Timer::at(at).await,
                    None => std::future::pending().await,
                };
                None
            };
            match futures_lite::future::or(next, retry).await {
                Some(Some(trigger)) => self.on(trigger).await,
                Some(None) => return,
                None => self.sign_in().await,
            }
        }
    }

    pub async fn on(&mut self, trigger: Trigger) {
        match trigger {
            Trigger::Adopted => {
                self.adopted = true;
                self.sign_in_anew().await;
            }
            Trigger::Active(profile) => {
                self.active = Some(profile);
                self.ends.clear();
                self.sign_in_anew().await;
            }
            Trigger::Owner { old, new } => {
                if self.told.as_ref() == Some(&old) {
                    self.told = None;
                }
                if !new.is_empty() && !self.known.contains(&new) {
                    self.sign_in_anew().await;
                }
            }
            Trigger::Started { profile, app } => {
                self.tell(&profile, &app, AppEvent::Started).await;
            }
            Trigger::Ended {
                profile,
                app,
                clean,
            } => {
                if self.active.as_ref() == Some(&profile) {
                    self.ends.insert(app.clone(), clean);
                }
                self.tell(&profile, &app, AppEvent::Ended { clean }).await;
            }
            Trigger::Released { profile, app } => {
                // It runs: its end brings the version. It does not: the version that gave way for it is still due.
                // How the app ended is what it was; when that is not known, nobody saw a normal end.
                if !self.host.running(&profile).contains(&app) {
                    let clean = self.ends.get(&app).copied().unwrap_or(false);
                    self.tell(&profile, &app, AppEvent::Ended { clean }).await;
                }
            }
            Trigger::Wanted { run, from } => self.take(run, from).await,
            Trigger::Unwanted { run, from } => self.gate.cancel(&run, &from),
            Trigger::Finished {
                run,
                from,
                ended,
                data,
            } => self.put(&from, &run, ended, data).await,
        }
    }

    async fn sign_in_anew(&mut self) {
        self.tries = 0;
        self.sign_in().await;
    }

    /// Tells the service who is signed in and what runs; a try that fails is made again later.
    async fn sign_in(&mut self) {
        (self.due, self.told) = (None, None);
        let Some(profile) = self.active.clone().filter(|_| self.adopted) else {
            return;
        };
        if profile.is_empty() {
            if let Err(why) = self.service.sign_out().await {
                eprintln!("ruya-session: Saves1 SignedIn of nobody: {why}");
            }
            return;
        }
        if !self.gate.is_active(&profile) {
            // It left already; that trigger is still to come.
            return;
        }
        if self.host.is_ready(&profile) {
            for _ in 0..AGAIN {
                let (running, skip) = (self.host.running(&profile), self.host.skip());
                match self.service.sign_in(&profile, running, skip).await {
                    Ok((status, from)) if status == "ok" => {
                        self.know(from);
                        self.tries = 0;
                        return;
                    }
                    Ok((status, _)) if status == "again" => {}
                    Ok((status, _)) => {
                        // It would be the same the next time.
                        eprintln!("ruya-session: Saves1 SignedIn of {profile} answered {status:?}");
                        return;
                    }
                    Err(why) => {
                        eprintln!("ruya-session: Saves1 SignedIn of {profile}: {why}");
                        break;
                    }
                }
            }
        } else {
            eprintln!("ruya-session: the manager of {profile} does not answer yet");
        }
        self.due = RETRIES.get(self.tries).map(|wait| Instant::now() + *wait);
        self.tries += 1;
    }

    fn know(&mut self, from: String) {
        if self.known.len() == KNOWN_OWNERS {
            self.known.pop_front();
        }
        self.known.push_back(from.clone());
        self.told = Some(from);
    }

    /// Tells an app's start or end to the process that holds its profile. When there is none any more, the next one is
    /// told who is signed in first, so that it can take it.
    async fn tell(&mut self, profile: &str, app: &str, event: AppEvent) {
        if self.active.as_deref() != Some(profile) {
            return;
        }
        for _ in 0..2 {
            if self.told.is_none() {
                self.sign_in().await;
            }
            let Some(to) = self.told.clone() else {
                return;
            };
            let answer = match event {
                AppEvent::Started => self.service.app_started(&to, profile, app).await,
                AppEvent::Ended { clean } => self.service.app_ended(&to, profile, app, clean).await,
            };
            match answer {
                Ok(status) => {
                    if status != "ok" {
                        eprintln!("ruya-session: Saves1 answered {status:?} to {event:?} of {app}");
                    }
                    return;
                }
                Err(why) => {
                    eprintln!("ruya-session: Saves1 was not told {event:?} of {app}: {why}");
                    self.told = None;
                }
            }
        }
    }

    async fn take(&mut self, run: String, from: String) {
        if self.told.as_ref() != Some(&from) {
            // It holds what a ruya-session before this one told it. `SignedIn` counts every taken run as lost, and offers
            // one that nobody took again: that is the one to take. After a call without an answer nobody is told and no
            // try is due, though the process lives: its offer is the sign to sign in again.
            if self.told.is_none() && self.due.is_none() {
                self.sign_in_anew().await;
            }
            return;
        }
        let taken = match self.service.take_run(&from, &run).await {
            Ok(taken) if taken.status == "ok" => taken,
            // It is offered no more, which is no fault.
            Ok(taken) if taken.status == "not-found" => return,
            Ok(taken) => {
                return eprintln!("ruya-session: Saves1 TakeRun answered {:?}", taken.status);
            }
            Err(why) => return eprintln!("ruya-session: Saves1 TakeRun: {why}"),
        };
        let place = place_of(&taken, &run, &from);
        let began = place.ok_or(Ended::Failed).and_then(|place| {
            let (profile, app) = (place.profile.clone(), place.app.clone());
            let runs = || self.host.running(&profile).contains(&app);
            self.gate.begin(place, runs)
        });
        match began {
            Ok(run) => self.host.carry_out(run, taken.request),
            Err(ended) => self.put(&from, &run, ended, Vec::new()).await,
        }
    }

    async fn put(&self, to: &str, run: &str, ended: Ended, data: Vec<u8>) {
        match self.service.put_result(to, run, ended, data).await {
            Ok(status) if status == "ok" => {}
            Ok(status) => {
                let word = ended.word();
                eprintln!("ruya-session: Saves1 PutResult ({word}) answered {status:?}");
            }
            // Its process ended with its profile: the answer is nobody's.
            Err(why) => eprintln!("ruya-session: Saves1 PutResult ({}): {why}", ended.word()),
        }
    }
}

/// The run that was taken, `None` when what the service says of it is not of its form.
fn place_of(taken: &Taken, run: &str, from: &str) -> Option<Place> {
    let kind = RunKind::from_word(&taken.kind)?;
    let app = match kind {
        RunKind::List => taken.app.is_empty(),
        RunKind::Version | RunKind::Store => valid_session_app_id(&taken.app),
    };
    let fits = taken.request.len() as u64 <= MAX_REQUEST;
    (app && fits && valid_profile_id(&taken.profile)).then(|| Place {
        run: run.to_owned(),
        from: from.to_owned(),
        profile: taken.profile.clone(),
        kind,
        app: taken.app.clone(),
    })
}

#[cfg(test)]
#[path = "saves_runs_tests.rs"]
mod tests;
