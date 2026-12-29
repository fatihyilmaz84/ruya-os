//! The feed and the gate against the real core of `ruya-saves` (`ruya_saves::service::Saves`) in made-up processes: what
//! each side says is what the other one takes.

use std::cell::RefCell;
use std::rc::Rc;

use futures_lite::future::{block_on, or};
use ruya_saves::service::{Now, Outcome, Saves};
use ruya_saves_format::answer::{read_done, read_list};

use super::*;

const A: &str = "org.example.A";
const B: &str = "org.example.B";
const STEAM: &str = "com.valvesoftware.Steam";

struct World {
    triggers: Sender<Trigger>,
    /// The process of ruya-saves: its bus address and what it knows.
    process: Option<(String, Saves)>,
    started: u64,
    /// Every call that reached a process, with its answer.
    calls: Vec<String>,
    running: Vec<String>,
    /// How often the profile's manager does not answer yet.
    not_ready: usize,
    /// How many AppEnded are heard and get no answer in time.
    unanswered: usize,
    out: Vec<(Run, String)>,
    /// What TakeRun says instead of the truth.
    lies: Option<Taken>,
}

impl World {
    fn now() -> Now {
        Now {
            at: Instant::now(),
            time: 1_766_480_400,
        }
    }

    /// The bus starts the service.
    fn start(&mut self) {
        self.started += 1;
        let address = format!(":1.{}", self.started);
        let seed = format!("{:032x}", self.started);
        self.process = Some((address.clone(), Saves::new(seed)));
        self.owner("", &address);
    }

    fn owner(&self, old: &str, new: &str) {
        let (old, new) = (old.to_owned(), new.to_owned());
        self.triggers.try_send(Trigger::Owner { old, new }).unwrap();
    }

    /// The process is gone, for whatever reason.
    fn end(&mut self) {
        let (address, _) = self.process.take().expect("a process");
        self.owner(&address, "");
    }

    /// A call to the process at `to`, with the signals it makes.
    fn call<T>(&mut self, to: &str, call: impl FnOnce(&mut Saves) -> T) -> Result<T, String> {
        let there = self.process.as_mut().filter(|(address, _)| address == to);
        let (address, saves) = there.ok_or_else(|| format!("nobody at {to}"))?;
        let answer = call(saves);
        let from = address.clone();
        for effect in saves.effects() {
            use ruya_saves::service::Effect;
            let from = from.clone();
            let _ = match effect {
                Effect::RunWanted(run) => self.triggers.try_send(Trigger::Wanted { run, from }),
                Effect::RunUnwanted(run) => self.triggers.try_send(Trigger::Unwanted { run, from }),
                _ => Ok(()),
            };
        }
        if self.process.as_ref().is_some_and(|(_, s)| s.is_leaving()) {
            self.end();
        }
        Ok(answer)
    }

    fn log(&mut self, what: String, answer: Result<(), ruya_saves::status::Status>) -> String {
        let status = ruya_saves::status::Status::of(&answer).to_owned();
        self.calls.push(format!("{what}: {status}"));
        status
    }
}

#[derive(Clone)]
struct Fake(Rc<RefCell<World>>);

impl Service for Fake {
    async fn sign_in(
        &self,
        profile: &str,
        running: Vec<String>,
        skip: Vec<String>,
    ) -> Result<(String, String), String> {
        let mut world = self.0.borrow_mut();
        if world.process.is_none() {
            world.start();
        }
        let to = world.process.as_ref().expect("started").0.clone();
        let what = format!("SignedIn {profile} {running:?} {skip:?}");
        let now = World::now();
        let answer = world.call(&to, |s| s.signed_in(profile, running, skip, now))?;
        Ok((world.log(what, answer), to))
    }

    async fn sign_out(&self) -> Result<(), String> {
        let mut world = self.0.borrow_mut();
        let Some(to) = world.process.as_ref().map(|p| p.0.clone()) else {
            return Ok(());
        };
        let none = Vec::new;
        let answer = world.call(&to, |s| s.signed_in("", none(), none(), World::now()))?;
        world.log("SignedIn nobody".to_owned(), answer);
        Ok(())
    }

    async fn app_started(&self, to: &str, profile: &str, app: &str) -> Result<String, String> {
        let mut world = self.0.borrow_mut();
        let answer = world.call(to, |s| s.app_started(profile, app, World::now()))?;
        Ok(world.log(format!("AppStarted {app}"), answer))
    }

    async fn app_ended(
        &self,
        to: &str,
        profile: &str,
        app: &str,
        clean: bool,
    ) -> Result<String, String> {
        let mut world = self.0.borrow_mut();
        let answer = world.call(to, |s| s.app_ended(profile, app, clean, World::now()))?;
        if world.unanswered > 0 {
            world.unanswered -= 1;
            return Err("no answer in time".to_owned());
        }
        Ok(world.log(format!("AppEnded {app} {clean}"), answer))
    }

    async fn take_run(&self, to: &str, run: &str) -> Result<Taken, String> {
        let mut world = self.0.borrow_mut();
        let answer = world.call(to, |s| s.take(run, true, World::now()))?;
        let lies = world.lies.take();
        let status = answer.as_ref().err().map_or("ok", |s| s.as_str());
        let status = status.to_owned();
        let truth = answer.map(|t| Taken {
            status: status.clone(),
            profile: t.profile,
            app: t.app,
            kind: t.kind.word().to_owned(),
            request: t.request,
        });
        Ok(lies.or(truth.ok()).unwrap_or_else(|| Taken {
            status,
            profile: String::new(),
            app: String::new(),
            kind: String::new(),
            request: String::new(),
        }))
    }

    async fn put_result(
        &self,
        to: &str,
        run: &str,
        ended: Ended,
        data: Vec<u8>,
    ) -> Result<String, String> {
        let mut world = self.0.borrow_mut();
        let outcome = match ended {
            Ended::Done => match (read_list(&data), read_done(&data)) {
                (Some(list), _) => Outcome::List(Box::new(list)),
                (_, Some(done)) => Outcome::Done(Box::new(done)),
                _ => Outcome::Refused,
            },
            Ended::NoData => Outcome::NoData,
            Ended::Running => Outcome::Running,
            Ended::Cancelled => Outcome::Cancelled,
            Ended::Busy => Outcome::Busy,
            Ended::Failed => Outcome::Failed,
        };
        let known = Some(World::now().time);
        let answer = world.call(to, |s| s.put(run, outcome, known, World::now()))?;
        Ok(world.log(format!("PutResult {} at {to}", ended.word()), answer))
    }
}

impl Host for Fake {
    fn is_ready(&self, _profile: &str) -> bool {
        let mut world = self.0.borrow_mut();
        let ready = world.not_ready == 0;
        world.not_ready = world.not_ready.saturating_sub(1);
        ready
    }

    fn running(&self, _profile: &str) -> Vec<String> {
        self.0.borrow().running.clone()
    }

    fn skip(&self) -> Vec<String> {
        vec![STEAM.to_owned()]
    }

    fn carry_out(&self, run: Run, request: String) {
        self.0.borrow_mut().out.push((run, request));
    }
}

/// The agent's list of one app, A: a game that `changed`, and room for its versions.
fn listed(changed: bool) -> Vec<u8> {
    let game = format!(
        r#"{{"game":"main","bytes":7,"changed_at":5,"changed":{changed},"too_large":false,"unreadable":false,"states_left_out":false,"slots":[]}}"#
    );
    let app = format!(
        r#"{{"app":"{A}","journal":false,"games":[{game}],"versions":[],"bytes":0,"stays":0,"full":false,"left_out":{LEFT_OUT}}}"#
    );
    format!("{app}\n{{\"end\":true,\"apps\":1,\"left_out\":false,\"limit\":100}}\n").into_bytes()
}

const LEFT_OUT: &str =
    r#"{"games":false,"slots":false,"files":false,"versions":false,"unreadable":false}"#;

/// Its answer when nothing was to be done.
fn unchanged() -> Vec<u8> {
    format!(
        r#"{{"status":"ok","made":[{{"game":"main","status":"unchanged"}}],"cleared":[],"versions":[],"bytes":0,"stays":0,"full":false,"full_new":false,"left_out":{LEFT_OUT}}}"#
    )
    .into_bytes()
}

struct Bench {
    world: Rc<RefCell<World>>,
    gate: Arc<Gate>,
    heard: Receiver<Trigger>,
    feed: Feed<Fake, Fake>,
}

impl Bench {
    fn new() -> Bench {
        let (gate, heard) = Gate::new();
        let world = Rc::new(RefCell::new(World {
            triggers: gate.triggers(),
            process: None,
            started: 0,
            calls: Vec::new(),
            running: Vec::new(),
            not_ready: 0,
            unanswered: 0,
            out: Vec::new(),
            lies: None,
        }));
        let fake = Fake(world.clone());
        Bench {
            feed: Feed::new(gate.clone(), fake.clone(), fake),
            world,
            gate,
            heard,
        }
    }

    /// p1 is signed in and its saves are listed; nothing is out.
    fn signed_in() -> Bench {
        let mut bench = Bench::new();
        bench.gate.signed_in("p1");
        bench.send(Trigger::Adopted);
        bench.list(false);
        assert_eq!(bench.outs(), Vec::<String>::new());
        bench.calls();
        bench
    }

    fn send(&mut self, trigger: Trigger) {
        self.gate.tell(trigger);
        self.settle();
    }

    /// Another `ruya-session` takes the place of this one, while the process of ruya-saves and the apps live on.
    fn restart(&mut self) {
        let world = self.world.clone();
        let (gate, heard) = Gate::new();
        {
            let mut world = world.borrow_mut();
            world.triggers = gate.triggers();
            world.out.clear();
        }
        let fake = Fake(world.clone());
        *self = Bench {
            feed: Feed::new(gate.clone(), fake.clone(), fake),
            world,
            gate,
            heard,
        };
    }

    /// The process of ruya-saves offers again what nobody took in its time.
    fn offer_again(&mut self) {
        let mut world = self.world.borrow_mut();
        let to = world.process.as_ref().expect("a process").0.clone();
        let mut now = World::now();
        now.at += Duration::from_secs(31);
        world.call(&to, |s| s.tick(None, now)).unwrap();
        drop(world);
        let waits = self.heard.len();
        assert_eq!(waits, 1, "it is offered again");
        self.settle();
    }

    /// Takes every trigger that waits, and those they make.
    fn settle(&mut self) {
        while let Ok(trigger) = self.heard.try_recv() {
            block_on(self.feed.on(trigger));
        }
    }

    /// The calls since the last look.
    fn calls(&self) -> Vec<String> {
        std::mem::take(&mut self.world.borrow_mut().calls)
    }

    /// The runs that are out: kind and app.
    fn outs(&self) -> Vec<String> {
        let world = self.world.borrow();
        let outs = world.out.iter().map(|(run, _)| &run.place);
        outs.map(|p| format!("{} {}", p.kind.word(), p.app).trim_end().to_owned())
            .collect()
    }

    fn is_cancelled(&self, at: usize) -> bool {
        self.world.borrow().out[at].0.is_cancelled()
    }

    /// The oldest run that is out ends; its request.
    fn finish(&mut self, ended: Ended, data: Vec<u8>) -> String {
        let (run, request) = self.world.borrow_mut().out.remove(0);
        run.finish(ended, data);
        self.settle();
        request
    }

    fn list(&mut self, changed: bool) {
        assert_eq!(self.outs(), ["list"]);
        self.finish(Ended::Done, listed(changed));
    }

    fn start(&mut self, app: &str) {
        self.world.borrow_mut().running.push(app.to_owned());
        self.send(Trigger::Started {
            profile: "p1".into(),
            app: app.into(),
        });
    }

    fn end(&mut self, app: &str, clean: bool) {
        self.world.borrow_mut().running.retain(|a| a != app);
        self.send(Trigger::Ended {
            profile: "p1".into(),
            app: app.into(),
            clean,
        });
    }

    fn place(&self, kind: RunKind, app: &str) -> Place {
        Place {
            run: format!("{}-{app}", kind.word()),
            from: ":1.1".into(),
            profile: "p1".into(),
            kind,
            app: app.into(),
        }
    }
}

const SIGNED_IN: &str = r#"SignedIn p1 [] ["com.valvesoftware.Steam"]: ok"#;

#[test]
fn a_sign_in_is_told_once_to_each_process_and_steam_is_skipped() {
    let mut bench = Bench::new();
    bench.gate.signed_in("p1");
    bench.settle();
    // An app that outlived a restart of ruya-session may not be known yet.
    assert_eq!(bench.calls(), Vec::<String>::new());
    bench.send(Trigger::Adopted);
    // The start of the service, which that call made, is no reason for another.
    assert_eq!(bench.calls(), [SIGNED_IN]);
    let request = bench.finish(Ended::Done, listed(true));
    assert_eq!(
        request,
        r#"{"verb":"list","skip":["com.valvesoftware.Steam"]}"#
    );
    assert_eq!(bench.outs(), [format!("version {A}")]);
    let request = bench.finish(Ended::Done, unchanged());
    assert!(request.contains(r#""reason":"found""#), "{request}");
    assert_eq!(bench.outs(), Vec::<String>::new());
    let puts = ["PutResult done at :1.1: ok"; 2];
    assert_eq!(bench.calls(), puts);
}

#[test]
fn a_process_started_by_somebody_else_is_told_who_is_signed_in() {
    let mut bench = Bench::signed_in();
    bench.start(B);
    bench.world.borrow_mut().end();
    bench.settle();
    assert_eq!(bench.calls(), [format!("AppStarted {B}: ok")]);
    // The Saves app opens.
    bench.world.borrow_mut().start();
    bench.settle();
    let told = format!(r#"SignedIn p1 ["{B}"] ["{STEAM}"]: ok"#);
    assert_eq!(bench.calls(), [told]);
    assert_eq!(bench.outs(), ["list"]);
}

#[test]
fn a_version_on_offer_outlives_a_restart_and_is_taken_after_the_sign_in() {
    for known in [false, true] {
        let mut bench = Bench::signed_in();
        bench.start(A);
        // It ended, and ruya-session restarts before it takes the version.
        let ended = |s: &mut Saves| s.app_ended("p1", A, true, World::now());
        let told = bench.world.borrow_mut().call(":1.1", ended);
        told.unwrap().expect("taken");
        bench.world.borrow_mut().running.clear();
        bench.restart();
        bench.calls();
        if known {
            bench.gate.signed_in("p1");
            bench.settle();
        }
        bench.offer_again();
        assert_eq!(bench.calls(), Vec::<String>::new(), "known: {known}");
        assert_eq!(bench.outs(), Vec::<String>::new(), "known: {known}");

        if !known {
            bench.gate.signed_in("p1");
        }
        bench.send(Trigger::Adopted);
        assert_eq!(bench.calls(), [SIGNED_IN], "known: {known}");
        assert_eq!(bench.outs(), [format!("version {A}")], "known: {known}");
        let request = bench.finish(Ended::Done, unchanged());
        assert!(request.contains(r#""reason":"played""#), "{request}");
        assert_eq!(bench.calls(), ["PutResult done at :1.1: ok"]);
    }
}

#[test]
fn a_process_that_answered_nothing_is_signed_in_to_again_when_it_offers_a_run() {
    let mut bench = Bench::signed_in();
    bench.start(A);
    bench.calls();
    bench.world.borrow_mut().unanswered = 2;
    bench.end(A, true);
    // Between the two tries, and once more for the run it offers.
    assert_eq!(bench.calls(), [SIGNED_IN, SIGNED_IN]);
    assert_eq!(bench.outs(), [format!("version {A}")]);
    bench.finish(Ended::Done, unchanged());
    assert_eq!(bench.calls(), ["PutResult done at :1.1: ok"]);
}

#[test]
fn an_end_that_finds_no_process_is_told_to_the_next_one_as_it_was() {
    let mut bench = Bench::signed_in();
    bench.start(A);
    // It crashed, and that news is still on its way when the app ends.
    bench.world.borrow_mut().process = None;
    bench.calls();
    bench.end(A, true);
    assert_eq!(
        bench.calls(),
        [SIGNED_IN, &format!("AppEnded {A} true: ok")]
    );
    bench.list(true);
    assert_eq!(bench.outs(), [format!("version {A}")]);
    let request = bench.finish(Ended::Done, unchanged());
    assert!(request.contains(r#""reason":"played""#), "{request}");
}

#[test]
fn a_switch_there_and_back_ends_the_readers_and_no_answer_crosses_it() {
    let mut bench = Bench::signed_in();
    bench.start(A);
    bench.end(A, true);
    assert_eq!(bench.outs(), [format!("version {A}")]);
    bench.calls();

    bench.gate.signed_in("p2");
    bench.settle();
    let p2 = SIGNED_IN.replace("p1", "p2");
    // The service that held p1 ends, and the next call starts another.
    assert_eq!(bench.calls(), [p2.replace(": ok", ": again"), p2]);
    assert_eq!(bench.outs(), [format!("version {A}"), "list".to_owned()]);
    assert!(!bench.is_cancelled(0), "a run that writes ends by itself");
    assert!(!bench.is_cancelled(1));

    bench.gate.signed_in("p1");
    assert!(bench.is_cancelled(1), "a list of p2 is of no use to p1");
    assert!(!bench.is_cancelled(0));
    bench.settle();
    assert_eq!(bench.outs().len(), 3);
    bench.calls();
    // The list of p2: its process is gone, and nobody else hears of it.
    let (of_p2, _) = bench.world.borrow_mut().out.remove(1);
    of_p2.finish(Ended::Done, listed(true));
    bench.settle();
    assert_eq!(bench.calls(), Vec::<String>::new());

    // The first version run of p1 is still at work: the same unit is not started beside it.
    let (old, _) = bench.world.borrow_mut().out.remove(0);
    bench.finish(Ended::Done, listed(true));
    assert_eq!(
        bench.calls(),
        ["PutResult done at :1.3: ok", "PutResult busy at :1.3: ok"]
    );
    // Its late answer was for a process that is gone.
    old.finish(Ended::Done, unchanged());
    bench.settle();
    assert_eq!(bench.calls(), Vec::<String>::new());
}

#[test]
fn a_quick_switch_tells_only_who_is_there_now() {
    let mut bench = Bench::new();
    bench.gate.tell(Trigger::Adopted);
    bench.gate.signed_in("p1");
    bench.gate.signed_in("p2");
    bench.settle();
    assert_eq!(bench.calls(), [SIGNED_IN.replace("p1", "p2")]);
}

#[test]
fn nobody_signed_in_ends_the_service_and_never_starts_it() {
    let mut bench = Bench::new();
    bench.gate.tell(Trigger::Adopted);
    bench.gate.signed_in("");
    bench.settle();
    assert_eq!(bench.world.borrow().started, 0);
    bench.gate.signed_in("p1");
    bench.settle();
    bench.calls();
    bench.gate.signed_in("");
    bench.settle();
    assert_eq!(bench.calls(), ["SignedIn nobody: ok"]);
    assert!(bench.is_cancelled(0));
    assert!(bench.world.borrow().process.is_none());
    // The end of an app of the profile that left starts nothing either.
    bench.end(A, true);
    assert_eq!(bench.world.borrow().started, 1);
}

#[test]
fn a_launch_stops_the_version_of_its_own_app_at_once_and_waits_for_it() {
    let mut bench = Bench::signed_in();
    bench.start(A);
    bench.end(A, true);
    assert_eq!(bench.outs(), [format!("version {A}")]);
    bench.calls();
    let other = bench.gate.launching("p1", B);
    let same_app_of_another = bench.gate.launching("p2", A);
    assert!(!bench.is_cancelled(0), "only its own app and profile");
    assert!(block_on(other.wait(Duration::ZERO)));
    drop((other, same_app_of_another));

    let launch = bench.gate.launching("p1", A);
    assert!(bench.is_cancelled(0), "before anything else happens");
    assert!(!block_on(launch.wait(Duration::from_millis(30))));
    let (run, _) = bench.world.borrow_mut().out.remove(0);
    run.finish(Ended::Cancelled, Vec::new());
    assert!(block_on(launch.wait(Duration::ZERO)));
    bench.world.borrow_mut().running.push(A.into());
    drop(launch);
    bench.settle();
    // Told why before the end of the run; the app runs, so its end is what brings the version.
    assert_eq!(
        bench.calls(),
        [
            format!("AppStarted {A}: ok"),
            "PutResult cancelled at :1.1: ok".to_owned()
        ]
    );
    bench.list(true);
    assert_eq!(bench.outs(), Vec::<String>::new(), "it runs");
    bench.end(A, false);
    let request = bench.finish(Ended::Done, unchanged());
    assert!(request.contains(r#""reason":"crashed""#), "{request}");
}

#[test]
fn a_launch_that_fails_gives_the_version_back() {
    for clean in [true, false] {
        let mut bench = Bench::signed_in();
        bench.start(A);
        bench.end(A, clean);
        // Stopped by the launch, or refused during it: either way it is due again.
        let launch = bench.gate.launching("p1", A);
        bench.finish(Ended::Cancelled, Vec::new());
        bench.calls();
        drop(launch);
        bench.settle();
        assert_eq!(bench.calls(), [format!("AppEnded {A} {clean}: ok")]);
        bench.list(true);
        let launch = bench.gate.launching("p1", A);
        bench.finish(Ended::Cancelled, Vec::new());
        bench.list(true);
        drop(launch);
        bench.settle();
        let request = bench.finish(Ended::Done, unchanged());
        let reason = if clean { "played" } else { "crashed" };
        assert!(request.contains(reason), "{request}");
    }
}

#[test]
fn an_app_that_ends_and_is_launched_at_once_gets_no_version_in_between() {
    let mut bench = Bench::signed_in();
    bench.start(A);
    bench.calls();
    // Its end is told and the version offered, but the launch comes before the run is taken.
    bench.world.borrow_mut().running.clear();
    let ended = Trigger::Ended {
        profile: "p1".into(),
        app: A.into(),
        clean: true,
    };
    block_on(bench.feed.on(ended));
    let launch = bench.gate.launching("p1", A);
    bench.settle();
    assert_eq!(bench.outs(), Vec::<String>::new());
    let ended = format!("AppEnded {A} true: ok");
    assert_eq!(bench.calls(), [&ended, "PutResult running at :1.1: ok"]);
    // Refused for that launch: when it fails the version comes after all.
    drop(launch);
    bench.settle();
    assert_eq!(bench.calls(), [ended]);
    assert_eq!(bench.outs(), [format!("version {A}")]);
}

#[test]
fn no_version_begins_while_the_app_is_there_and_the_store_alone_may_change() {
    let bench = Bench::signed_in();
    let version = |app| bench.place(RunKind::Version, app);
    let begin = |place, runs| bench.gate.begin(place, || runs).map(|run| run.unit.clone());
    // Paused and starting are instances as well (`Session::running_apps`).
    assert_eq!(begin(version(A), true), Err(Ended::Running));
    let launch = bench.gate.launching("p1", A);
    assert_eq!(begin(version(A), false), Err(Ended::Running));
    assert_eq!(begin(version(B), false), Ok(saves_app_unit(B)));
    // Nothing of the app's own folder is in a store run's sandbox.
    let store = bench.gate.begin(bench.place(RunKind::Store, A), || true);
    let store = store.expect("the app may run");
    drop(launch);
    let launch = bench.gate.launching("p1", A);
    assert!(!store.is_cancelled());
    assert!(block_on(launch.wait(Duration::ZERO)));
    drop(launch);
    // One name for whatever writes that store.
    assert_eq!(begin(version(A), false), Err(Ended::Busy));
    drop(store);
    assert_eq!(begin(version(A), false), Ok(saves_app_unit(A)));
    let mut of_p2 = version(A);
    of_p2.profile = "p2".into();
    assert_eq!(begin(of_p2, false), Err(Ended::Cancelled), "not signed in");
}

#[test]
fn an_unwanted_run_is_stopped_and_no_other() {
    let bench = Bench::signed_in();
    let begin = |kind, app| bench.gate.begin(bench.place(kind, app), || false).unwrap();
    let (a, b) = (begin(RunKind::Version, A), begin(RunKind::Store, B));
    bench.gate.cancel(&a.place.run, ":1.9");
    bench.gate.cancel("version", ":1.1");
    assert!(!a.is_cancelled() && !b.is_cancelled());
    bench.gate.cancel(&b.place.run, ":1.1");
    assert!(b.is_cancelled() && !a.is_cancelled());
}

#[test]
fn forgetting_an_app_reaches_its_run() {
    let mut bench = Bench::signed_in();
    bench.start(A);
    bench.end(A, true);
    let mut world = bench.world.borrow_mut();
    let forgotten = world.call(":1.1", |s| s.forget(A, World::now()));
    assert!(matches!(forgotten, Ok(Ok(Some(_)))), "{forgotten:?}");
    drop(world);
    bench.settle();
    assert!(bench.is_cancelled(0));
}

#[test]
fn what_is_no_run_is_answered_and_never_started() {
    let honest = Taken {
        status: "ok".into(),
        profile: "p1".into(),
        app: A.into(),
        kind: "version".into(),
        request: "{}".into(),
    };
    let lies = [
        Taken {
            kind: "change".into(),
            ..honest.clone()
        },
        Taken {
            app: "../../root".into(),
            ..honest.clone()
        },
        Taken {
            app: String::new(),
            ..honest.clone()
        },
        Taken {
            kind: "list".into(),
            ..honest.clone()
        },
        Taken {
            profile: "../p1".into(),
            ..honest.clone()
        },
        Taken {
            request: "x".repeat(4097),
            ..honest.clone()
        },
    ];
    for lie in lies {
        let mut bench = Bench::signed_in();
        bench.world.borrow_mut().lies = Some(lie.clone());
        bench.end(A, true);
        let put = "PutResult failed at :1.1: ok".to_owned();
        assert!(bench.calls().contains(&put), "{lie:?}");
        assert!(!bench.outs().contains(&format!("version {A}")), "{lie:?}");
    }
    // A profile that is not signed in.
    let mut bench = Bench::signed_in();
    let profile = "p2".into();
    bench.world.borrow_mut().lies = Some(Taken { profile, ..honest });
    bench.end(A, true);
    let put = "PutResult cancelled at :1.1: ok".to_owned();
    assert!(bench.calls().contains(&put));
}

#[test]
fn a_manager_that_is_not_up_yet_is_asked_again() {
    let bench = Bench::new();
    bench.world.borrow_mut().not_ready = 1;
    bench.gate.tell(Trigger::Adopted);
    bench.gate.signed_in("p1");
    let world = bench.world.clone();
    let told = async {
        while world.borrow().calls.is_empty() {
            async_io::Timer::after(Duration::from_millis(20)).await;
        }
    };
    let late = async {
        async_io::Timer::after(Duration::from_secs(30)).await;
        panic!("nobody was told");
    };
    block_on(or(or(bench.feed.follow(bench.heard), told), late));
    assert_eq!(world.borrow().calls, [SIGNED_IN]);
    assert_eq!(world.borrow().not_ready, 0);
}

#[test]
fn what_an_earlier_process_left_is_told_from_what_is_out() {
    let bench = Bench::signed_in();
    let run = bench.gate.begin(bench.place(RunKind::Version, A), || false);
    let run = run.expect("begins");
    let units = vec![run.unit.clone(), saves_app_unit(B)];
    assert_eq!(bench.gate.leftovers("p1", units.clone()), units[1..]);
    // The same name in another profile's manager is another unit.
    assert_eq!(bench.gate.leftovers("p2", units.clone()), units);
    // One list never takes the name of another.
    let list = || bench.gate.begin(bench.place(RunKind::List, ""), || false);
    let (one, two) = (list().unwrap(), list().unwrap());
    assert_ne!(one.unit, two.unit);
}

/// Woken by the gate's word itself, in the thread that says it: could a launch look at the gate at that moment?
struct AtTheWord {
    gate: Arc<Gate>,
    open: Mutex<Vec<bool>>,
}

impl std::task::Wake for AtTheWord {
    fn wake(self: Arc<Self>) {
        let open = self.gate.state.try_lock().is_ok();
        self.open.lock().unwrap().push(open);
    }
}

/// RUY-2491: a launch that waits for a run sees it gone only once the feed was told so. Seen before, the launch could
/// tell its own `Started` and `Released` first. The channel wakes its reader inside `try_send`, so no thread's luck is
/// in this: at the word the gate is still locked, and at its next opening the run is out of it.
#[test]
fn a_run_leaves_the_gate_and_is_told_in_one_step() {
    let (gate, heard) = Gate::new();
    gate.signed_in("p1");
    assert_eq!(heard.try_recv(), Ok(Trigger::Active("p1".to_owned())));
    let place = Place {
        run: "1".to_owned(),
        from: ":1.1".to_owned(),
        profile: "p1".to_owned(),
        kind: RunKind::Version,
        app: A.to_owned(),
    };
    let run = gate.begin(place, || false).expect("begins");
    let at_the_word = Arc::new(AtTheWord {
        gate: gate.clone(),
        open: Mutex::default(),
    });
    let waker = std::task::Waker::from(at_the_word.clone());
    let mut reader = Box::pin(heard.recv());
    let mut poll = || {
        reader
            .as_mut()
            .poll(&mut std::task::Context::from_waker(&waker))
    };
    assert!(poll().is_pending());
    run.finish(Ended::Cancelled, Vec::new());
    assert_eq!(*at_the_word.open.lock().unwrap(), [false]);
    assert!(matches!(
        poll(),
        std::task::Poll::Ready(Ok(Trigger::Finished { .. }))
    ));
    assert!(gate.state().runs.is_empty());
}
