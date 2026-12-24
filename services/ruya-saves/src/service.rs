//! What ruya-saves decides (08 §3.3, §4.1): whose saves it holds, which run of the agent comes next, and what an
//! answer changes. Pure: the time, the clock's word and the installed apps are handed in, and what is to be
//! sent comes out as [`Effect`]s, in their order. `dbus.rs` does both.
//!
//! **One run at a time**, so that every room is worked out from what the last one left. First the list when the
//! catalogue is not sure, then the player's jobs, then the versions, then what is trimmed: a version made
//! first keeps what a trim could clear (08 §3.3, "Exception").
//!
//! **Sure** is a catalogue that nothing can have changed since it was read. A run that was lost or
//! stopped, or whose answer was refused, may have written, so the next one is a list. **Fresh** is
//! one that no app ended after: it only decides whether opening the Saves app reads again.

use std::collections::{BTreeMap, BTreeSet};
use std::time::{Duration, Instant};

use ruya_flatpak::maker::Apps;
use ruya_flatpak::valid_session_app_id;
use ruya_ids::valid_profile_id;
use ruya_jobs::record::Dict;
use ruya_saves_format::answer::{App, Done, GameLine, List, Status as Word};
use ruya_saves_format::limits::MAX_APPS;
use ruya_saves_format::manifest::{Build, Reason};
use ruya_saves_format::request::{Asked, Request};
pub use ruya_saves_format::run::RunKind;

use crate::catalogue::{can_be_kept, can_write, Catalogue, Changes, Game};
use crate::jobs::{reason, Job, Jobs, Kind};
use crate::room::over;
use crate::status::Status;

/// How long a run that is offered waits to be taken, and how often it is offered.
pub const TAKEN_WITHIN: Duration = Duration::from_secs(30);
const OFFERS: u32 = 3;
/// What a run gets on top of its own time before it counts as lost.
const GRACE: Duration = Duration::from_secs(30);
/// How long after "busy" the same work is offered again.
const BUSY_WAIT: Duration = Duration::from_secs(5);
/// How long no page asks for a list after lists that failed.
const REST: Duration = Duration::from_secs(60);
/// How often the console's clock is asked for while a deleted save waits for it to be right.
pub const CLOCK_AGAIN: Duration = Duration::from_secs(600);
/// The most ids one GamesChanged names.
pub const MAX_CHANGED: usize = ruya_ids::MAX_PAGE;

/// When something happens.
#[derive(Debug, Clone, Copy)]
pub struct Now {
    /// The clock that never goes back.
    pub at: Instant,
    /// Seconds since 1970, right or not.
    pub time: i64,
}

/// What came of a run.
#[derive(Debug)]
pub enum Outcome {
    List(Box<List>),
    Done(Box<Done<'static>>),
    /// It ended, and what it printed was refused.
    Refused,
    /// A folder of its sandbox is not there: it did not start.
    NoData,
    /// The app runs: it did not start.
    Running,
    Cancelled,
    /// Another run of the app is still there: it did not start.
    Busy,
    Failed,
}

/// What is to be sent, or done.
#[derive(Debug, PartialEq)]
pub enum Effect {
    RunWanted(String),
    RunUnwanted(String),
    /// No ids: everything.
    Games(Vec<String>),
    Job(Dict),
    Full {
        app: String,
        full: bool,
    },
    /// The process ends, and what it knows with it.
    Exit,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Work {
    List,
    /// A version of every changed game of the app.
    Version(String, Asked),
    Job(u64),
    Trim(String),
}

#[derive(Debug)]
struct Run {
    id: String,
    work: Work,
    /// "busy" once already.
    again: bool,
    offers: u32,
    taken: bool,
    /// Offered again, or lost, at this time.
    until: Instant,
}

/// A run as it is handed out.
#[derive(Debug, PartialEq, Eq)]
pub struct Taken {
    pub profile: String,
    pub app: String,
    pub kind: RunKind,
    pub request: String,
}

/// What a page tells beside its games.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Summary {
    pub known: bool,
    pub listing: bool,
    pub bytes: u64,
    pub limit: Option<u64>,
    pub low_disk: bool,
    pub left_out: bool,
}

/// What a page of games tells of an app.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppView {
    pub app: String,
    pub bytes: u64,
    pub stays: u64,
    pub full: bool,
    pub damaged: u32,
    pub interrupted: bool,
    pub left_out: bool,
    pub versions_unknown: bool,
    pub running: bool,
    pub installed: bool,
}

#[derive(Debug)]
pub struct Saves {
    /// Another profile signed in, or nobody is left: the process ends.
    leaving: bool,
    /// Makes the ids of the runs those of this process.
    seed: String,
    runs: u64,
    profile: String,
    running: BTreeSet<String>,
    skip: BTreeSet<String>,
    installed: Option<Apps>,

    catalogue: Catalogue,
    known: bool,
    sure: bool,
    fresh: bool,
    low_disk: bool,
    /// The apps that are shown as full.
    full: BTreeSet<String>,
    /// Those the player made room in since.
    made_room: BTreeSet<String>,

    run: Option<Run>,
    /// Work that was "busy", offered again at this time.
    later: Option<(Instant, Work)>,
    want_list: bool,
    lists_failed: u32,
    /// The first good list since the sign-in is still to come.
    signing_in: bool,
    /// When a deleted save waits for a right clock: the next look at it.
    clock_due: Option<Instant>,
    jobs: Jobs,
    versions: BTreeMap<String, Asked>,
    overdue: BTreeSet<String>,
    /// While the apps above the level are trimmed: those that were.
    trimmed: Option<BTreeSet<String>>,

    /// The apps whose saves went while the run that is out worked.
    forgotten: BTreeSet<String>,
    /// The apps whose saves went: until one starts again (it was installed anew) it gets no version, and what a list
    /// still found of it, while it was being removed, is not taken in.
    gone: BTreeSet<String>,
    /// Until then no page asks for a list: the last ones failed.
    rest: Option<Instant>,

    effects: Vec<Effect>,
}

impl Saves {
    /// `seed`: 32 random hex digits.
    pub fn new(seed: String) -> Saves {
        Saves {
            leaving: false,
            seed,
            runs: 0,
            profile: String::new(),
            running: BTreeSet::new(),
            skip: BTreeSet::new(),
            installed: None,
            catalogue: Catalogue::default(),
            known: false,
            sure: false,
            fresh: false,
            low_disk: false,
            full: BTreeSet::new(),
            made_room: BTreeSet::new(),
            run: None,
            later: None,
            want_list: false,
            lists_failed: 0,
            signing_in: false,
            clock_due: None,
            jobs: Jobs::default(),
            versions: BTreeMap::new(),
            overdue: BTreeSet::new(),
            trimmed: None,
            forgotten: BTreeSet::new(),
            gone: BTreeSet::new(),
            rest: None,
            effects: Vec::new(),
        }
    }

    /// What the last calls want sent, in its order.
    pub fn effects(&mut self) -> Vec<Effect> {
        std::mem::take(&mut self.effects)
    }

    // --- ruya-session's calls

    pub fn signed_in(
        &mut self,
        profile: &str,
        running: Vec<String>,
        skip: Vec<String>,
        now: Now,
    ) -> Result<(), Status> {
        let list = Request::List { skip: skip.clone() };
        let ids = running.len() <= MAX_APPS && running.iter().all(|id| valid_session_app_id(id));
        let named = profile.is_empty() || valid_profile_id(profile);
        if !named || !ids || list.encode().is_none() {
            return Err(Status::InvalidArgument);
        }
        if self.leaving {
            return Err(Status::Again);
        }
        if profile.is_empty() || !(self.profile.is_empty() || self.profile == profile) {
            // Nothing of a profile outlives it: the process ends, whatever runs. A run that writes ends by
            // itself in its time, and the next sign-in reads what it left.
            *self = Saves::new(std::mem::take(&mut self.seed));
            self.leaving = true;
            self.effects.push(Effect::Exit);
            return match profile.is_empty() {
                true => Ok(()),
                false => Err(Status::Again),
            };
        }
        self.signing_in |= self.profile.is_empty();
        self.profile = profile.to_owned();
        self.skip = skip.into_iter().collect();
        self.running = running.into_iter().collect();
        self.versions.retain(|app, _| !self.running.contains(app));
        self.gone.retain(|app| !self.running.contains(app));
        // A run that was taken went with the ruya-session that took it.
        if let Some(run) = self.run.take_if(|run| run.taken) {
            self.lost(run, now);
        }
        // One that was offered was heard by nobody who is there now.
        let offered = self.run.as_ref().map(|run| run.id.clone());
        self.effects.extend(offered.map(Effect::RunWanted));
        (self.sure, self.want_list) = (false, true);
        self.offer(now);
        Ok(())
    }

    pub fn app_started(&mut self, profile: &str, app: &str, now: Now) -> Result<(), Status> {
        self.check(profile, app)?;
        self.running.insert(app.to_owned());
        self.gone.remove(app);
        self.versions.remove(app);
        let keeps = |j: &&Job| j.app == app && j.kind == Kind::Keep;
        let kept: Vec<u64> = self.jobs.waiting().filter(keeps).map(|j| j.n).collect();
        for job in kept {
            self.end_job(job, Err("running"), now);
        }
        if self.later_is_of(app, |kind| kind == RunKind::Version) {
            self.drop_later("running", now);
        }
        self.drop_offered(app, |kind| kind == RunKind::Version);
        self.tell_games_of(app);
        self.offer(now);
        Ok(())
    }

    pub fn app_ended(
        &mut self,
        profile: &str,
        app: &str,
        clean: bool,
        now: Now,
    ) -> Result<(), Status> {
        self.check(profile, app)?;
        self.running.remove(app);
        self.tell_games_of(app);
        // One that ran while it was uninstalled, or whose end is told late, has nothing to keep.
        if !self.skip.contains(app) && !self.gone.contains(app) {
            let asked = if clean { Asked::Played } else { Asked::Crashed };
            self.versions.insert(app.to_owned(), asked);
            self.fresh = false;
            // The first app of a profile makes the folder that the disk is measured by.
            self.sure &= self.catalogue.limit.is_some();
        }
        self.offer(now);
        Ok(())
    }

    /// What a run that is offered or taken needs of the outside: its kind, `None` when `run` is no such run.
    pub fn kind_of(&self, run: &str) -> Option<RunKind> {
        let run = self.run.as_ref().filter(|r| r.id == run)?;
        Some(self.kind(&run.work))
    }

    /// Hands the run out. `trusted`: the console's clock is right.
    pub fn take(&mut self, run: &str, trusted: bool, now: Now) -> Result<Taken, Status> {
        let offered = |r: &&Run| r.id == run && !r.taken;
        let Some(work) = self.run.as_ref().filter(offered).map(|r| r.work.clone()) else {
            return Err(Status::NotFound);
        };
        let kind = self.kind(&work);
        let request = self.request(&work, trusted).and_then(|r| {
            let app = r.app().unwrap_or_default().to_owned();
            Some((app, r.encode()?))
        });
        let Some((app, request)) = request else {
            // It cannot be asked for: the numbers it needs are not known.
            self.run = None;
            self.drop_work(&work, "failed", now);
            self.offer(now);
            return Err(Status::NotFound);
        };
        if let Some(run) = &mut self.run {
            (run.taken, run.until) = (true, now.at + kind.time() + GRACE);
        }
        match work {
            Work::List => self.fresh = true,
            Work::Job(n) => {
                self.jobs.start(n, now.time);
                self.tell_job(n);
            }
            _ => {}
        }
        Ok(Taken {
            profile: self.profile.clone(),
            app,
            kind,
            request,
        })
    }

    /// `known`: the present, when the console's clock can be believed.
    pub fn put(
        &mut self,
        run: &str,
        outcome: Outcome,
        known: Option<i64>,
        now: Now,
    ) -> Result<(), Status> {
        let taken = |r: &mut Run| r.id == run && r.taken;
        let Some(run) = self.run.take_if(taken) else {
            return Err(Status::NotFound);
        };
        self.finish(run, outcome, known, now);
        self.offer(now);
        Ok(())
    }

    /// The installed apps as Library1 told them; `None`: it could not say, and the last word counts.
    pub fn set_installed(&mut self, apps: Option<Apps>) {
        self.installed = apps.or(self.installed.take());
    }

    /// The app's saves are about to go. The run to wait for, when one works on it.
    pub fn forget(&mut self, app: &str, now: Now) -> Result<Option<String>, Status> {
        if !valid_session_app_id(app) {
            return Err(Status::InvalidArgument);
        }
        self.gone.insert(app.to_owned());
        self.versions.remove(app);
        self.overdue.remove(app);
        if self.later_is_of(app, |_| true) {
            self.drop_later("not-found", now);
        }
        let of_app = self.jobs.waiting().filter(|j| j.app == app);
        for job in of_app.map(|j| j.n).collect::<Vec<_>>() {
            self.end_job(job, Err("not-found"), now);
        }
        self.drop_offered(app, |_| true);
        let changes = self.catalogue.forget(app);
        self.tell(changes);
        self.show_full(app, false);
        // A list that runs may have seen the app before it went.
        self.fresh = false;
        self.offer(now);
        let busy = self.run.as_ref().filter(|r| r.taken);
        // What it answers, or lists, may still have the app.
        self.forgotten.extend(busy.map(|_| app.to_owned()));
        let busy = busy.filter(|r| self.app_of(&r.work) == Some(app));
        let busy = busy.map(|r| r.id.clone());
        self.effects
            .extend(busy.iter().cloned().map(Effect::RunUnwanted));
        Ok(busy)
    }

    /// Whether `run` still works.
    pub fn is_out(&self, run: &str) -> bool {
        self.run.as_ref().is_some_and(|r| r.id == run)
    }

    // --- time

    /// When [`Self::tick`] is due.
    pub fn deadline(&self) -> Option<Instant> {
        let run = self.run.as_ref().map(|r| r.until);
        // What is offered later waits for the run that is out as well.
        let later = self.later.as_ref().filter(|_| self.run.is_none());
        let later = later.map(|(at, _)| *at);
        [run, later, self.clock_due].into_iter().flatten().min()
    }

    /// Whether the clock is to be asked before [`Self::tick`].
    pub fn asks_clock(&self, at: Instant) -> bool {
        self.clock_due.is_some_and(|due| due <= at)
    }

    pub fn tick(&mut self, known: Option<i64>, now: Now) {
        if self.asks_clock(now.at) {
            self.look_for_overdue(known, now);
        }
        if let Some(run) = self.run.take_if(|r| r.until <= now.at) {
            if run.taken {
                self.lost(run, now);
            } else if run.offers < OFFERS {
                self.effects.push(Effect::RunWanted(run.id.clone()));
                self.run = Some(Run {
                    offers: run.offers + 1,
                    until: now.at + TAKEN_WITHIN,
                    ..run
                });
            } else {
                // Nobody takes runs. The next thing that happens tries again.
                self.give_up(now);
                self.drop_work(&run.work, "failed", now);
            }
        }
        self.offer(now);
    }

    // --- the player's calls

    fn check(&self, profile: &str, app: &str) -> Result<(), Status> {
        if !valid_session_app_id(app) {
            return Err(Status::InvalidArgument);
        }
        self.check_profile(profile)
    }

    pub fn check_profile(&self, profile: &str) -> Result<(), Status> {
        if !valid_profile_id(profile) {
            return Err(Status::InvalidArgument);
        }
        match self.profile == profile {
            true => Ok(()),
            false => Err(Status::NoProfile),
        }
    }

    /// The Saves app opens or reads again: a list when an app ended since the last one.
    pub fn opened(&mut self, now: Now) {
        let offered = self.run.as_ref().is_some_and(|r| r.work == Work::List);
        // A list that failed told the page to read again: without the rest that would go round and round.
        let rests = self.rest.is_some_and(|until| now.at < until);
        if !self.fresh && !offered && !rests && !self.profile.is_empty() {
            self.want_list = true;
            self.offer(now);
        }
    }

    pub fn keep(&mut self, game: &str, now: Now) -> Result<String, Status> {
        let game = self.catalogue.game(game).ok_or(Status::NotFound)?.clone();
        let line = self.catalogue.line(&game).ok_or(Status::NotFound)?;
        if self.running.contains(&game.app) {
            return Err(Status::Running);
        }
        if line.too_large {
            return Err(Status::TooLarge);
        }
        if line.unreadable {
            return Err(Status::Unreadable);
        }
        let app = game.app.clone();
        self.add_job(Kind::Keep, &app, Some(game), None, now)
    }

    pub fn set_kept(&mut self, version: &str, kept: bool, now: Now) -> Result<String, Status> {
        self.of_version(Kind::SetKept(kept), version, now)
    }

    pub fn delete_version(&mut self, version: &str, now: Now) -> Result<String, Status> {
        self.of_version(Kind::DeleteVersion, version, now)
    }

    fn of_version(&mut self, kind: Kind, version: &str, now: Now) -> Result<String, Status> {
        let place = self.catalogue.version(version).ok_or(Status::NotFound)?;
        self.add_job(kind, &place.app, place.game, Some(place.name), now)
    }

    fn add_job(
        &mut self,
        kind: Kind,
        app: &str,
        game: Option<Game>,
        version: Option<String>,
        now: Now,
    ) -> Result<String, Status> {
        if self.catalogue.app(app).is_some_and(|a| a.journal) {
            return Err(Status::Interrupted);
        }
        let job = self.jobs.add(kind, app, game, version);
        let job = job.ok_or(Status::Busy)?;
        self.tell_job(job);
        self.offer(now);
        Ok(format!("job-{job}"))
    }

    // --- what the bus reads

    /// The profile whose saves these are, "" for none.
    pub fn profile(&self) -> &str {
        &self.profile
    }

    pub fn is_leaving(&self) -> bool {
        self.leaving
    }

    pub fn catalogue(&self) -> &Catalogue {
        &self.catalogue
    }

    pub fn jobs(&self) -> Vec<Dict> {
        self.jobs.dicts()
    }

    pub fn is_running(&self, app: &str) -> bool {
        self.running.contains(app)
    }

    /// Whether the app is installed, or Library1 has not said.
    pub fn is_installed(&self, app: &str) -> bool {
        (self.installed.as_ref()).is_none_or(|apps| apps.contains_key(app))
    }

    pub fn summary(&self) -> Summary {
        let lists = self.run.as_ref().is_some_and(|r| r.work == Work::List);
        Summary {
            known: self.known,
            listing: self.want_list || lists,
            bytes: self.catalogue.bytes(),
            limit: self.catalogue.limit,
            low_disk: self.low_disk,
            left_out: self.catalogue.left_out,
        }
    }

    pub fn apps(&self) -> Vec<AppView> {
        let view = |a: &App| {
            let left_out = a.left_out;
            AppView {
                app: a.app.to_string(),
                bytes: a.bytes,
                stays: a.stays,
                full: self.full.contains(a.app.as_ref()),
                damaged: a.versions.iter().filter(|v| v.damaged).count() as u32,
                interrupted: a.journal,
                left_out: left_out.games || left_out.slots || left_out.files || left_out.unreadable,
                versions_unknown: left_out.versions,
                running: self.is_running(&a.app),
                installed: self.is_installed(&a.app),
            }
        };
        self.catalogue.apps().map(view).collect()
    }

    // --- the queue

    fn kind(&self, work: &Work) -> RunKind {
        match work {
            Work::List => RunKind::List,
            Work::Version(..) => RunKind::Version,
            Work::Trim(_) => RunKind::Store,
            Work::Job(n) => match self.jobs.get(*n).map(|j| j.kind) {
                Some(Kind::Keep) => RunKind::Version,
                _ => RunKind::Store,
            },
        }
    }

    fn app_of<'a>(&'a self, work: &'a Work) -> Option<&'a str> {
        match work {
            Work::List => None,
            Work::Version(app, _) | Work::Trim(app) => Some(app),
            Work::Job(n) => self.jobs.get(*n).map(|j| j.app.as_str()),
        }
    }

    fn request(&self, work: &Work, trusted: bool) -> Option<Request> {
        let version = |app: &str, name: Option<&Game>, reason| {
            let build = self.build(app);
            Some(Request::Version {
                app: app.to_owned(),
                game: name.and_then(|g| g.name.clone()),
                block: name.is_some_and(|g| g.name.is_none()),
                reason,
                room: self.catalogue.room(app)?,
                clock_trusted: trusted,
                app_version: None,
                commit: build.commit,
                maker: build.maker,
            })
        };
        match work {
            Work::List => Some(Request::List {
                skip: self.skip.iter().cloned().collect(),
            }),
            Work::Version(app, reason) => version(app, None, *reason),
            Work::Trim(app) => Some(Request::Trim {
                app: app.clone(),
                room: self.catalogue.room(app)?,
                clock_trusted: trusted,
            }),
            Work::Job(n) => {
                let job = self.jobs.get(*n)?;
                let app = job.app.clone();
                match job.kind {
                    Kind::Keep => version(&app, job.game.as_ref(), Asked::Kept),
                    Kind::SetKept(kept) => Some(Request::SetKept {
                        app,
                        version: job.version.clone()?,
                        kept,
                        clock_trusted: trusted,
                    }),
                    Kind::DeleteVersion => Some(Request::DeleteVersion {
                        app,
                        version: job.version.clone()?,
                        clock_trusted: trusted,
                    }),
                }
            }
        }
    }

    /// The commit and maker of `app` that Library1 told, as far as a manifest takes them. It has no version text.
    fn build(&self, app: &str) -> Build {
        let known = self.installed.as_ref().and_then(|apps| apps.get(app));
        let build = known.and_then(|b| b.as_ref()).map(|b| Build {
            app_version: None,
            commit: Some(b.commit.clone()),
            maker: b.maker.clone(),
        });
        build.filter(Build::is_valid).unwrap_or_default()
    }

    /// Offers the next run, when none is out.
    fn offer(&mut self, now: Now) {
        if self.run.is_some() || self.profile.is_empty() {
            return;
        }
        let (work, again) = match self.later.take_if(|(at, _)| *at <= now.at) {
            // What was busy may have written meanwhile: the list goes first.
            Some((_, work)) if self.sure => (Some(work), true),
            Some((at, work)) => {
                self.later = Some((at, work));
                (Some(Work::List), false)
            }
            // Nothing passes what waits for another run to end.
            None if self.later.is_some() => return,
            None => (self.next(), false),
        };
        let Some(work) = work else {
            return;
        };
        self.runs += 1;
        let id = format!("{}-{}", self.runs, self.seed);
        self.effects.push(Effect::RunWanted(id.clone()));
        self.run = Some(Run {
            id,
            work,
            again,
            offers: 1,
            taken: false,
            until: now.at + TAKEN_WITHIN,
        });
    }

    fn next(&mut self) -> Option<Work> {
        let job = self.jobs.waiting().next().map(|j| j.n);
        let work = job.is_some()
            || !self.versions.is_empty()
            || !self.overdue.is_empty()
            || self.trimmed.is_some();
        if !self.sure && (work || self.want_list) {
            self.want_list = false;
            return Some(Work::List);
        }
        if let Some(job) = job {
            return Some(Work::Job(job));
        }
        if let Some((app, reason)) = self.versions.pop_first() {
            return Some(Work::Version(app, reason));
        }
        if let Some(app) = self.overdue.pop_first() {
            return Some(Work::Trim(app));
        }
        if let (Some(trimmed), Some(limit)) = (&mut self.trimmed, self.catalogue.limit) {
            if let Some((app, _)) = over(limit, &self.catalogue.uses(), trimmed) {
                trimmed.insert(app.to_owned());
                return Some(Work::Trim(app.to_owned()));
            }
        }
        self.trimmed = None;
        std::mem::take(&mut self.want_list).then_some(Work::List)
    }

    /// An offered run of `app`, of such a kind, is offered no more.
    fn drop_offered(&mut self, app: &str, is: impl Fn(RunKind) -> bool) {
        let gone = self.run.as_ref().is_some_and(|r| {
            !r.taken && self.app_of(&r.work) == Some(app) && is(self.kind(&r.work))
        });
        if gone {
            // A job of it has ended already; nothing else is told.
            self.run = None;
        }
    }

    /// Whether what is offered later is of `app`, and a run of such a kind.
    fn later_is_of(&self, app: &str, is: impl Fn(RunKind) -> bool) -> bool {
        let work = self.later.as_ref().map(|(_, work)| work);
        work.is_some_and(|w| self.app_of(w) == Some(app) && is(self.kind(w)))
    }

    fn drop_later(&mut self, reason: &str, now: Now) {
        if let Some((_, work)) = self.later.take() {
            self.drop_work(&work, reason, now);
        }
    }

    /// Work that will not be done.
    fn drop_work(&mut self, work: &Work, reason: &str, now: Now) {
        if let Work::Job(n) = work {
            self.end_job(*n, Err(reason), now);
        }
    }

    /// Nothing can be read or written now: what waits is dropped, the player's jobs fail. The sign-in's own work is
    /// done after the next good list.
    fn give_up(&mut self, now: Now) {
        self.lists_failed = 0;
        (self.sure, self.fresh, self.want_list) = (false, false, false);
        self.versions.clear();
        self.overdue.clear();
        self.trimmed = None;
        self.drop_later("failed", now);
        self.rest = Some(now.at + REST);
        let waiting: Vec<u64> = self.jobs.waiting().map(|j| j.n).collect();
        for job in waiting {
            self.end_job(job, Err("failed"), now);
        }
        // The page stops waiting for the list.
        self.effects.push(Effect::Games(Vec::new()));
    }

    fn lost(&mut self, run: Run, now: Now) {
        self.finish(run, Outcome::Failed, None, now);
    }

    fn finish(&mut self, run: Run, outcome: Outcome, known: Option<i64>, now: Now) {
        self.take_over(run, outcome, known, now);
        let mut gone = std::mem::take(&mut self.forgotten);
        gone.extend(self.gone.iter().cloned());
        for app in gone {
            self.versions.remove(&app);
            self.overdue.remove(&app);
            let changes = self.catalogue.forget(&app);
            self.tell(changes);
            self.show_full(&app, false);
        }
    }

    fn take_over(&mut self, run: Run, outcome: Outcome, known: Option<i64>, now: Now) {
        if run.work == Work::List {
            return match outcome {
                Outcome::List(list) => self.take_list(*list, known, now),
                _ => self.list_failed(now),
            };
        }
        let why = match outcome {
            Outcome::Done(done) => return self.take_done(&run.work, *done, now),
            Outcome::NoData => "not-found",
            Outcome::Running => "running",
            Outcome::Busy if !run.again => {
                // Whoever writes there changes what is known.
                self.unsure();
                self.later = Some((now.at + BUSY_WAIT, run.work));
                return;
            }
            _ => {
                self.unsure();
                // An app that starts stops the run that reads its files.
                let started = self
                    .app_of(&run.work)
                    .is_some_and(|a| self.running.contains(a));
                let stopped = matches!(outcome, Outcome::Cancelled);
                if started && stopped {
                    "running"
                } else {
                    "failed"
                }
            }
        };
        self.drop_work(&run.work, why, now);
    }

    fn unsure(&mut self) {
        (self.sure, self.want_list) = (false, true);
    }

    fn list_failed(&mut self, now: Now) {
        self.lists_failed += 1;
        self.unsure();
        self.fresh = false;
        if self.lists_failed >= 2 {
            self.give_up(now);
        }
    }

    fn take_list(&mut self, list: List, known: Option<i64>, now: Now) {
        let first = !self.known;
        let mut changes = self.catalogue.take_list(list);
        // Ends the page's wait, also when nothing is another now.
        changes.more = true;
        (self.known, self.sure, self.lists_failed) = (true, true, 0);
        if first {
            // What the last sign-in left. Nobody is told again; when a version would fit by now, the app
            // is not shown as full either (the player deleted one).
            let said = self.catalogue.apps().filter(|a| a.full);
            let said = said.map(|a| a.app.to_string());
            // A refusal after that is news again.
            (self.made_room, self.full) = said.partition(|app| self.fits(app));
        } else {
            // A list alone never says that there is no room: only a run finds out.
            let gone = |app: &String| self.catalogue.app(app).is_none_or(|a| !a.full);
            let gone: Vec<_> = self.full.iter().filter(|a| gone(a)).cloned().collect();
            for app in gone {
                self.show_full(&app, false);
            }
        }
        self.tell(changes);
        if std::mem::take(&mut self.signing_in) {
            self.find_changed();
            self.look_for_overdue(known, now);
        }
        if self.catalogue.limit.is_none() {
            // No app has a folder, or the disk could not be measured: no room can be worked out.
            self.versions.clear();
            self.overdue.clear();
            self.trimmed = None;
        }
    }

    /// The games that changed while nobody saw how they ended (08 §3.2): once a sign-in, so that a game that
    /// says "changed" for ever is not copied for ever. An app that is full is left out while, by the
    /// numbers, there is still no room: the agent would copy and hash the game only to refuse it.
    fn find_changed(&mut self) {
        for app in self.catalogue.apps() {
            let id = app.app.as_ref();
            let wants = |g: &&GameLine| g.changed && can_be_kept(g);
            let changed: Vec<_> = app.games.iter().filter(wants).collect();
            let fits = !app.full
                || (changed.iter()).any(|g| self.catalogue.fits(id, Reason::Found, |o| o == *g));
            let idle = !self.running.contains(id) && !self.skip.contains(id);
            if idle && can_write(app) && !changed.is_empty() && fits {
                let entry = self.versions.entry(id.to_owned());
                // What ended meanwhile was seen to end.
                entry.or_insert(Asked::Found);
            }
        }
    }

    fn look_for_overdue(&mut self, known: Option<i64>, now: Now) {
        self.clock_due = match known {
            Some(time) => {
                self.overdue.extend(self.catalogue.overdue(time));
                None
            }
            None => (self.catalogue.has_deleted()).then(|| now.at + CLOCK_AGAIN),
        };
    }

    /// By the numbers, whether the app's changed games would get a version after the next normal end; of all its
    /// games when none changed.
    fn fits(&self, app: &str) -> bool {
        let changed = |g: &GameLine| g.changed && can_be_kept(g);
        let games = self.catalogue.app(app).map_or(&[][..], |a| &a.games);
        let some = games.iter().any(changed);
        let wants = |g: &GameLine| !some || changed(g);
        self.catalogue.fits(app, Reason::Played, wants)
    }

    fn take_done(&mut self, work: &Work, done: Done<'static>, now: Now) {
        let Some(app) = self.app_of(work).map(str::to_owned) else {
            return;
        };
        let kind = self.kind(work);
        let (status, full, full_new) = (done.status, done.full, done.full_new);
        let made = done.made.clone();
        // These say nothing of the store, or nothing that can be relied on.
        if matches!(status, Word::NoStore | Word::BadRequest | Word::Failed) {
            self.unsure();
        } else {
            let changes = self.catalogue.take_done(&app, done);
            self.tell(changes);
        }
        let any = |word| made.iter().any(|m| m.status == word);
        if any(Word::Ok) {
            // All together may be above the limit now.
            self.trimmed = Some(BTreeSet::new());
        }
        match work {
            Work::Version(..) => {
                if any(Word::NoSpace) || any(Word::Ok) {
                    self.show_low_disk(any(Word::NoSpace));
                }
                if any(Word::SavesFull) {
                    let told = !full_new && !self.made_room.contains(&app);
                    self.show_full_as(&app, true, !told);
                } else if !full {
                    self.show_full(&app, false);
                }
            }
            Work::Job(n) => {
                let word = match made.first() {
                    Some(one) if status == Word::Ok => one.status,
                    _ => status,
                };
                let how = match word {
                    Word::Ok => Ok(()),
                    // Nothing changed since the newest version, and that one is kept now.
                    Word::Unchanged if kind == RunKind::Version => Ok(()),
                    other => Err(reason(other)),
                };
                let version = made.first().and_then(|m| m.version.clone());
                let kind = self.jobs.get(*n).map(|j| j.kind);
                self.end_job(*n, how.map(|()| version), now);
                let freed = matches!(kind, Some(Kind::DeleteVersion | Kind::SetKept(false)));
                if freed && how.is_ok() {
                    self.player_made_room();
                }
            }
            Work::List | Work::Trim(_) => {}
        }
    }

    /// The player deleted a version or keeps one no longer: an app for which that is enough, by the numbers, is not shown
    /// as full any more. No run is asked for: its next game end or sign-in makes the version.
    fn player_made_room(&mut self) {
        let full: Vec<_> = self.full.iter().cloned().collect();
        for app in full {
            if self.fits(&app) {
                self.show_full(&app, false);
                self.made_room.insert(app);
            }
        }
    }

    // --- what is told

    fn show_full(&mut self, app: &str, full: bool) {
        self.show_full_as(app, full, true);
    }

    /// `loud`: the player hears of it.
    fn show_full_as(&mut self, app: &str, full: bool, loud: bool) {
        self.made_room.remove(app);
        let changed = match full {
            true => self.full.insert(app.to_owned()),
            false => self.full.remove(app),
        };
        if changed {
            if loud {
                self.effects.push(Effect::Full {
                    app: app.to_owned(),
                    full,
                });
            }
            self.effects.push(Effect::Games(Vec::new()));
        }
    }

    fn show_low_disk(&mut self, low: bool) {
        if std::mem::replace(&mut self.low_disk, low) != low {
            self.effects.push(Effect::Games(Vec::new()));
        }
    }

    fn tell(&mut self, changes: Changes) {
        if changes.any() {
            let all = changes.more || changes.games.len() > MAX_CHANGED;
            let games = if all { Vec::new() } else { changes.games };
            self.effects.push(Effect::Games(games));
        }
    }

    fn tell_games_of(&mut self, app: &str) {
        let games = self.catalogue.games_of(app).iter();
        let games = games.map(|g| g.id.clone()).collect();
        self.tell(Changes { games, more: false });
    }

    fn tell_job(&mut self, n: u64) {
        self.effects.extend(self.jobs.dict(n).map(Effect::Job));
    }

    fn end_job(&mut self, n: u64, how: Result<Option<String>, &str>, now: Now) {
        self.jobs.finish(n, how, now.time);
        self.tell_job(n);
    }
}
