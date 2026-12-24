//! The service's decisions against a made-up console: every run is taken and answered by hand, or by
//! [`Bench::settle`], which keeps versions as the agent does, without its files.

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

use ruya_flatpak::maker;
use ruya_saves_format::answer::{
    App, Done, End, GameLine, LeftOut, List, Made, Status as Word, Version,
};
use ruya_saves_format::manifest::Reason;
use ruya_saves_format::names::version_name;
use ruya_saves_format::request::{Asked, Request};

use crate::catalogue::{game_id, version_id};
use crate::jobs::{KEEP_FINISHED, MAX_QUEUED};
use crate::service::{Effect, Now, Outcome, RunKind, Saves, Taken, CLOCK_AGAIN, TAKEN_WITHIN};
use crate::status::Status;

const GIB: u64 = 1 << 30;
const DAY: i64 = 86_400;
const TODAY: i64 = 1_766_480_400;
const ME: &str = "p1";
const A: &str = "org.example.A";
const B: &str = "org.example.B";
const C: &str = "org.example.C";

fn id(n: u64) -> String {
    version_name(n, &"0123456789abcdef".repeat(2))
}

fn version(n: u64, reason: Reason, bytes: u64) -> Version<'static> {
    Version {
        version: id(n).into(),
        game: Some("main".into()),
        time: Some(TODAY - DAY),
        reason: Some(reason),
        bytes,
        ..Version::default()
    }
}

fn kept(n: u64, bytes: u64) -> Version<'static> {
    Version {
        kept: true,
        ..version(n, Reason::Kept, bytes)
    }
}

fn game(bytes: u64, changed: bool) -> GameLine<'static> {
    GameLine {
        game: Some("main".into()),
        title: Some("Lanternfall".into()),
        system: None,
        bytes,
        changed_at: 5,
        changed,
        too_large: false,
        unreadable: false,
        states_left_out: false,
        slots: Vec::new(),
    }
}

/// An app with one game; `versions` newest first. What stays: the kept and deleted ones, the newest automatic and the newest
/// `played` one.
fn app(id: &str, now: Option<GameLine<'static>>, versions: Vec<Version<'static>>) -> App<'static> {
    App {
        app: id.to_owned().into(),
        journal: false,
        games: now.into_iter().collect(),
        bytes: versions.iter().map(|v| v.bytes).sum(),
        stays: stays(&versions),
        versions,
        full: false,
        left_out: LeftOut::default(),
    }
}

fn is_automatic(v: &Version) -> bool {
    !v.kept && v.reason.is_some_and(|r| r != Reason::Deleted)
}

/// The versions that are never cleared.
fn staying(versions: &[Version]) -> Vec<bool> {
    let newest = versions.iter().position(is_automatic);
    let good = |v: &Version| is_automatic(v) && v.reason == Some(Reason::Played);
    let good = versions.iter().position(good);
    let stays = |(at, v)| !is_automatic(v) || Some(at) == newest || Some(at) == good;
    versions.iter().enumerate().map(stays).collect()
}

fn stays(versions: &[Version]) -> u64 {
    let stay = versions.iter().zip(staying(versions));
    stay.filter(|(_, stays)| *stays).map(|(v, _)| v.bytes).sum()
}

struct Bench {
    saves: Saves,
    at: Instant,
    limit: Option<u64>,
    apps: BTreeMap<String, App<'static>>,
    /// Every request that was taken.
    asked: Vec<Request>,
    seen: Vec<Effect>,
}

impl Bench {
    fn new(apps: Vec<App<'static>>) -> Bench {
        Bench {
            saves: Saves::new("0123456789abcdef".repeat(2)),
            at: Instant::now(),
            limit: Some(10 * GIB),
            apps: apps.into_iter().map(|a| (a.app.to_string(), a)).collect(),
            asked: Vec::new(),
            seen: Vec::new(),
        }
    }

    /// Signed in, and everything that follows done.
    fn signed_in(apps: Vec<App<'static>>) -> Bench {
        let mut bench = Bench::new(apps);
        bench.sign_in(&[]);
        bench.settle();
        bench
    }

    fn now(&self) -> Now {
        Now {
            at: self.at,
            time: TODAY,
        }
    }

    fn sign_in(&mut self, running: &[&str]) {
        let running = running.iter().map(|a| a.to_string()).collect();
        let now = self.now();
        assert_eq!(self.saves.signed_in(ME, running, Vec::new(), now), Ok(()));
    }

    fn ended(&mut self, app: &str) {
        let now = self.now();
        assert_eq!(self.saves.app_started(ME, app, now), Ok(()));
        assert_eq!(self.saves.app_ended(ME, app, true, now), Ok(()));
    }

    /// The app played: its game takes `bytes` now.
    fn played(&mut self, app_id: &str, bytes: u64) {
        let new = || app(app_id, None, Vec::new());
        let one = self.apps.entry(app_id.to_owned()).or_insert_with(new);
        one.games = vec![game(bytes, true)];
        self.ended(app_id);
    }

    /// The effects since the last call.
    fn effects(&mut self) -> Vec<Effect> {
        let new = self.saves.effects();
        self.seen.extend(new);
        std::mem::take(&mut self.seen)
    }

    /// The run that was offered last, if none was taken since.
    fn offered(&mut self) -> Option<String> {
        self.seen.extend(self.saves.effects());
        let runs = self.seen.iter().rev();
        let mut runs = runs.filter_map(|e| match e {
            Effect::RunWanted(run) => Some(run.clone()),
            _ => None,
        });
        runs.next().filter(|run| self.saves.kind_of(run).is_some())
    }

    /// Takes the run that is offered.
    fn take(&mut self) -> Option<(String, Taken, Request)> {
        let run = self.offered()?;
        let now = self.now();
        let taken = self.saves.take(&run, true, now).expect("it is offered");
        let request = Request::parse(taken.request.as_bytes()).expect("a request the agent takes");
        self.asked.push(request.clone());
        Some((run, taken, request))
    }

    fn put(&mut self, run: &str, outcome: Outcome) {
        let now = self.now();
        assert_eq!(self.saves.put(run, outcome, Some(TODAY), now), Ok(()));
    }

    /// Takes the next run, whose verb is `verb`, and puts `outcome`.
    fn next(&mut self, verb: &str, outcome: Outcome) -> Request {
        let (run, taken, request) = self.take().expect("a run");
        assert_eq!(what(&request), verb);
        assert_eq!(taken.profile, ME);
        self.put(&run, outcome);
        request
    }

    fn list(&self) -> Outcome {
        let apps: Vec<_> = self.apps.values().cloned().collect();
        let end = End {
            end: true,
            apps: apps.len(),
            left_out: false,
            limit: self.limit,
        };
        Outcome::List(Box::new(List { apps, end }))
    }

    /// What the agent answers to `request`, and does.
    fn answer(&mut self, request: &Request) -> Outcome {
        let Some(id) = request.app().map(str::to_owned) else {
            return self.list();
        };
        let new = || app(&id, None, Vec::new());
        let mut one = self.apps.remove(&id).unwrap_or_else(new);
        let was = one.full;
        let mut done = done(Word::Ok, &one);
        match request {
            Request::Version { reason, room, .. } => {
                let line = one.games.first_mut().expect("a game");
                let n = one.versions.len() as u64 + 100;
                let new = version(n, (*reason).into(), line.bytes);
                let mut after = one.versions.clone();
                after.insert(0, new);
                let made = match stays(&after) <= *room {
                    true => Word::Ok,
                    false => Word::SavesFull,
                };
                if made == Word::Ok {
                    line.changed = false;
                    one.versions = after;
                }
                one.full = made == Word::SavesFull;
                done.made = vec![Made {
                    game: Some("main".to_owned()),
                    status: made,
                    version: None,
                }];
                clear(&mut one, *room);
            }
            Request::Trim { room, .. } => {
                let old = |v: &Version| {
                    v.reason == Some(Reason::Deleted) && v.time < Some(TODAY - 30 * DAY)
                };
                one.versions.retain(|v| !old(v));
                clear(&mut one, *room);
            }
            Request::DeleteVersion { version, .. } => {
                one.versions.retain(|v| v.version != *version)
            }
            Request::SetKept { version, kept, .. } => {
                let its = one.versions.iter_mut().find(|v| v.version == *version);
                its.expect("the version").kept = *kept;
            }
            Request::List { .. } => unreachable!(),
        }
        one.bytes = one.versions.iter().map(|v| v.bytes).sum();
        one.stays = stays(&one.versions);
        let done = Done {
            versions: one.versions.clone(),
            bytes: one.bytes,
            stays: one.stays,
            full: one.full,
            full_new: one.full && !was,
            ..done
        };
        self.apps.insert(id, one);
        Outcome::Done(Box::new(done))
    }

    /// Answers every run until none is offered.
    fn settle(&mut self) {
        for _ in 0..200 {
            let Some((run, _, request)) = self.take() else {
                return;
            };
            let outcome = self.answer(&request);
            self.put(&run, outcome);
        }
        panic!("it never ends: {:?}", &self.asked[190..]);
    }

    /// The verbs and apps asked for since the last call.
    fn verbs(&mut self) -> Vec<String> {
        let asked = std::mem::take(&mut self.asked);
        asked.iter().map(what).collect()
    }

    /// What FullChanged said since the last call.
    fn told(&mut self) -> Vec<(String, bool)> {
        let effects = self.effects().into_iter();
        let full = effects.filter_map(|e| match e {
            Effect::Full { app, full } => Some((app, full)),
            _ => None,
        });
        full.collect()
    }

    fn is_full(&self, app: &str) -> bool {
        let apps = self.saves.apps();
        apps.iter().any(|a| a.app == app && a.full)
    }

    /// The state, status and reason of the last job.
    fn job(&self) -> String {
        let jobs = self.saves.jobs();
        let job = jobs.last().expect("a job");
        let word = |key: &str| <&str>::try_from(&*job[key]).expect(key).to_owned();
        format!("{} {} {}", word("state"), word("status"), word("reason"))
    }
}

/// An app's oldest automatic versions go until it is in its room.
fn clear(app: &mut App<'static>, room: u64) {
    let staying = staying(&app.versions);
    let mut bytes: u64 = app.versions.iter().map(|v| v.bytes).sum();
    for at in (0..staying.len()).rev() {
        if bytes > room && !staying[at] {
            bytes -= app.versions.remove(at).bytes;
        }
    }
}

fn done(status: Word, app: &App<'static>) -> Done<'static> {
    Done {
        status,
        made: Vec::new(),
        cleared: Vec::new(),
        versions: app.versions.clone(),
        bytes: app.bytes,
        stays: app.stays,
        full: app.full,
        full_new: false,
        left_out: LeftOut::default(),
    }
}

/// "version A played", "trim B", ...
fn what(request: &Request) -> String {
    let app = request.app().map_or("", |a| &a[a.len() - 1..]);
    match request {
        Request::List { .. } => "list".to_owned(),
        Request::Version { reason, .. } => format!("version {app} {reason:?}").to_lowercase(),
        Request::SetKept { .. } => format!("set-kept {app}").to_lowercase(),
        Request::DeleteVersion { .. } => format!("delete-version {app}").to_lowercase(),
        Request::Trim { .. } => format!("trim {app}").to_lowercase(),
    }
}

fn room_in(request: &Request) -> u64 {
    match request {
        Request::Version { room, .. } | Request::Trim { room, .. } => *room,
        other => panic!("no room in {other:?}"),
    }
}

#[test]
fn a_sign_in_lists_then_keeps_what_changed_then_trims() {
    let old = Version {
        time: Some(TODAY - 31 * DAY),
        ..version(3, Reason::Deleted, 5)
    };
    let undated = Version {
        time: None,
        ..version(3, Reason::Deleted, 5)
    };
    let young = version(3, Reason::Deleted, 5);
    let mut bench = Bench::new(vec![
        app(A, Some(game(7, true)), vec![old]),
        app(B, None, vec![undated]),
        app(C, Some(game(7, false)), vec![young]),
    ]);
    bench.sign_in(&[]);
    let known = |bench: &Bench| (bench.saves.summary().known, bench.saves.summary().listing);
    assert_eq!(known(&bench), (false, true), "nothing is known yet");
    bench.settle();
    assert_eq!(known(&bench), (true, false));
    // The version goes before the trims: B's and A's deletes are overdue or undated, though nobody plays B.
    assert_eq!(
        bench.verbs(),
        ["list", "version a found", "trim a", "trim b"]
    );
    // Nothing is asked for twice, however long it runs.
    let at = bench.at + Duration::from_secs(90 * 86_400);
    bench.saves.tick(Some(TODAY), Now { at, time: TODAY });
    bench.settle();
    assert_eq!(bench.verbs(), [""; 0]);
}

#[test]
fn a_game_that_says_changed_for_ever_is_copied_once_a_sign_in() {
    let mut bench = Bench::new(vec![app(A, Some(game(7, true)), vec![])]);
    bench.sign_in(&[]);
    let list = bench.list();
    bench.next("list", list);
    // A file of a slot cannot be read: the version made without it stays the newest.
    let mut same = done(Word::Ok, &bench.apps[A]);
    same.made = vec![Made {
        game: Some("main".to_owned()),
        status: Word::Unchanged,
        version: None,
    }];
    bench.next("version a found", Outcome::Done(Box::new(same)));
    bench.settle();
    for _ in 0..3 {
        // Another app ends, the Saves app opens, and the list says "changed" again.
        bench.played(B, 1);
        bench.settle();
        let now = bench.now();
        bench.saves.opened(now);
        bench.settle();
    }
    let verbs = bench.verbs();
    assert!(!verbs[2..].iter().any(|v| v.contains(" a")), "{verbs:?}");
    // ruya-session came back: it is the same sign-in.
    bench.sign_in(&[]);
    bench.settle();
    assert_eq!(bench.verbs(), ["list"]);
}

#[test]
fn an_app_that_runs_is_left_alone_until_it_ends() {
    let mut bench = Bench::new(vec![app(A, Some(game(7, true)), vec![])]);
    bench.sign_in(&[A]);
    bench.settle();
    assert_eq!(bench.verbs(), ["list"]);
    let now = bench.now();
    let game = game_id(A, Some("main"));
    assert_eq!(bench.saves.keep(&game, now), Err(Status::Running));
    assert_eq!(bench.saves.app_ended(ME, A, false, now), Ok(()));
    bench.settle();
    assert_eq!(bench.verbs(), ["version a crashed"]);
    // It ends, and starts again before the run is taken: what was offered is offered no more.
    assert_eq!(bench.saves.app_ended(ME, A, true, now), Ok(()));
    let run = bench.offered().expect("offered");
    assert_eq!(bench.saves.app_started(ME, A, now), Ok(()));
    assert_eq!(bench.saves.take(&run, true, now), Err(Status::NotFound));
    assert_eq!(bench.offered(), None);
    // Apps whose saves the console leaves alone are never asked for.
    let skip = vec![C.to_owned()];
    assert_eq!(bench.saves.signed_in(ME, vec![], skip.clone(), now), Ok(()));
    let (run, _, request) = bench.take().expect("a list");
    assert_eq!(request, Request::List { skip });
    let list = bench.list();
    bench.put(&run, list);
    bench.verbs();
    bench.ended(C);
    bench.settle();
    assert_eq!(bench.verbs(), [""; 0]);
}

#[test]
fn an_app_that_keeps_12_gib_leaves_room_for_another() {
    let mut bench = Bench::signed_in(vec![app(
        A,
        Some(game(GIB, false)),
        vec![kept(1, 12 * GIB)],
    )]);
    bench.verbs();
    bench.played(B, GIB);
    let (run, _, request) = bench.take().expect("a run");
    assert_eq!(room_in(&request), 5 * GIB);
    let outcome = bench.answer(&request);
    bench.put(&run, outcome);
    bench.settle();
    assert_eq!(bench.apps[B].versions.len(), 1);
    // A has nothing the console may clear: it is not asked to.
    assert_eq!(bench.verbs(), ["version b played"]);
    // A itself gets no automatic version, and that is told once.
    bench.played(A, GIB);
    bench.settle();
    assert_eq!(bench.told(), [(A.to_owned(), true)]);
    bench.played(A, GIB);
    bench.settle();
    assert_eq!(bench.told(), []);
    assert!(bench.is_full(A) && !bench.is_full(B));
}

#[test]
fn above_the_limit_the_biggest_gives_way_once_after_the_new_version() {
    let versions = |n: u64| {
        (1..=n)
            .rev()
            .map(|n| version(n, Reason::Played, GIB))
            .collect()
    };
    let mut bench = Bench::signed_in(vec![
        app(A, Some(game(GIB, false)), versions(6)),
        app(B, Some(game(GIB, false)), versions(4)),
    ]);
    bench.verbs();
    bench.played(C, GIB);
    bench.settle();
    assert_eq!(bench.verbs(), ["version c played", "trim a"]);
    let count = |bench: &Bench, app: &str| bench.apps[app].versions.len();
    // 5 GiB for A beside B's 4 and C's 1.
    assert_eq!([A, B, C].map(|a| count(&bench, a)), [5, 4, 1]);
}

#[test]
fn an_agent_that_clears_nothing_is_asked_once() {
    let versions = |n: u64| {
        (1..=n)
            .rev()
            .map(|n| version(n, Reason::Played, GIB))
            .collect()
    };
    let mut bench = Bench::signed_in(vec![app(A, None, versions(9)), app(B, None, versions(8))]);
    bench.verbs();
    bench.played(C, GIB);
    for _ in 0..5 {
        let Some((run, _, request)) = bench.take() else {
            break;
        };
        let answer = match request {
            Request::Trim { .. } => {
                let same = &bench.apps[request.app().expect("an app")];
                Outcome::Done(Box::new(done(Word::Ok, same)))
            }
            _ => bench.answer(&request),
        };
        bench.put(&run, answer);
    }
    assert_eq!(bench.verbs(), ["version c played", "trim a", "trim b"]);
    assert_eq!(bench.offered(), None);
}

#[test]
fn one_run_at_a_time_and_a_list_after_an_answer_that_is_missing() {
    type Way = (&'static str, fn() -> Outcome);
    let ways: [Way; 4] = [
        ("refused", || Outcome::Refused),
        ("cancelled", || Outcome::Cancelled),
        ("failed", || Outcome::Failed),
        ("nothing of the store", || {
            let nothing = app(A, None, vec![]);
            Outcome::Done(Box::new(done(Word::NoStore, &nothing)))
        }),
    ];
    for (why, outcome) in ways {
        let mut bench = Bench::signed_in(vec![app(A, None, vec![version(1, Reason::Played, GIB)])]);
        bench.verbs();
        bench.played(A, GIB);
        bench.played(B, GIB);
        let (run, _, request) = bench.take().expect("a run");
        assert_eq!(what(&request), "version a played");
        // Nothing else is offered while it is out, whatever happens.
        bench.played(C, GIB);
        let now = bench.now();
        bench.saves.opened(now);
        assert_eq!(bench.offered(), Some(run.clone()));
        assert_eq!(
            bench.saves.take(&run, true, now),
            Err(Status::NotFound),
            "twice"
        );
        bench.put(&run, outcome());
        assert_eq!(
            bench.saves.catalogue().bytes(),
            GIB,
            "{why}: the last word stays"
        );
        bench.settle();
        let verbs = bench.verbs();
        assert_eq!(
            verbs,
            [
                "version a played",
                "list",
                "version b played",
                "version c played"
            ],
            "{why}"
        );
    }
    // Never answered: lost after its time, and a late answer is nobody's.
    let mut bench = Bench::signed_in(vec![]);
    bench.played(A, GIB);
    bench.settle();
    bench.verbs();
    bench.played(A, GIB);
    let (run, ..) = bench.take().expect("a run");
    let until = bench.saves.deadline().expect("a deadline");
    assert_eq!(until - bench.at, Duration::from_secs(150));
    bench.at = until;
    let now = bench.now();
    bench.saves.tick(None, now);
    assert_eq!(
        bench.saves.put(&run, Outcome::Failed, None, now),
        Err(Status::NotFound)
    );
    bench.settle();
    assert_eq!(bench.verbs(), ["version a played", "list"]);
}

#[test]
fn a_run_that_did_not_start_changes_nothing_that_is_known() {
    let one = || {
        app(
            A,
            Some(game(7, false)),
            vec![version(1, Reason::Played, GIB)],
        )
    };
    for outcome in [Outcome::Running, Outcome::NoData] {
        let mut bench = Bench::signed_in(vec![one()]);
        bench.verbs();
        bench.ended(A);
        bench.next("version a played", outcome);
        bench.settle();
        assert_eq!(bench.verbs(), ["version a played"]);
    }
    // Another run is still there: the same work once more, after a wait and a list.
    let mut bench = Bench::signed_in(vec![one()]);
    bench.verbs();
    bench.ended(A);
    bench.next("version a played", Outcome::Busy);
    assert_eq!(bench.offered(), None);
    bench.at = bench.saves.deadline().expect("a deadline");
    let now = bench.now();
    bench.saves.tick(None, now);
    let list = bench.list();
    bench.next("list", list);
    bench.next("version a played", Outcome::Busy);
    bench.settle();
    assert_eq!(bench.verbs().last().map(String::as_str), Some("list"));
}

#[test]
fn a_run_nobody_takes_is_given_up() {
    let mut bench = Bench::signed_in(vec![app(A, Some(game(7, false)), vec![kept(1, 7)])]);
    let version = version_id(A, &id(1));
    let now = bench.now();
    assert!(bench.saves.delete_version(&version, now).is_ok());
    let run = bench.offered();
    for offer in 1..=3 {
        assert_eq!(bench.offered(), run, "offer {offer}");
        bench.effects();
        bench.at += TAKEN_WITHIN;
        let now = bench.now();
        bench.saves.tick(None, now);
    }
    assert_eq!(bench.offered(), None);
    assert_eq!(bench.job(), "finished failed failed");
    assert_eq!(bench.saves.deadline(), None, "and nothing wakes it");
    // A page that reads again because of it does not go round; what happens next tries again.
    let now = bench.now();
    bench.saves.opened(now);
    assert_eq!(bench.offered(), None);
    bench.played(A, 7);
    bench.settle();
    assert_eq!(
        bench.verbs().last().map(String::as_str),
        Some("version a played")
    );
}

#[test]
fn lists_that_fail_do_not_go_round() {
    let mut bench = Bench::new(vec![app(A, Some(game(7, true)), vec![])]);
    bench.sign_in(&[]);
    bench.next("list", Outcome::Refused);
    bench.next("list", Outcome::Failed);
    assert_eq!(bench.offered(), None);
    let summary = bench.saves.summary();
    assert_eq!((summary.known, summary.listing), (false, false));
    assert!(
        bench.effects().contains(&Effect::Games(Vec::new())),
        "the page is told"
    );
    // After the rest a page asks again, and the sign-in's work is still done.
    bench.at += Duration::from_secs(61);
    let now = bench.now();
    bench.saves.opened(now);
    bench.settle();
    assert_eq!(bench.verbs(), ["list", "list", "list", "version a found"]);
}

#[test]
fn a_page_that_opens_reads_again_only_after_an_app_ended() {
    let mut bench = Bench::signed_in(vec![app(A, Some(game(7, false)), vec![])]);
    bench.verbs();
    let open = |bench: &mut Bench| {
        let now = bench.now();
        bench.saves.opened(now);
        bench.saves.opened(now);
        bench.settle();
        bench.verbs()
    };
    assert_eq!(open(&mut bench), [""; 0]);
    bench.played(A, 8);
    bench.settle();
    bench.verbs();
    assert_eq!(open(&mut bench), ["list"]);
    assert_eq!(open(&mut bench), [""; 0]);
    // It ended while the list was read: the list may have seen it before.
    bench.played(A, 9);
    bench.settle();
    let now = bench.now();
    bench.saves.opened(now);
    let (run, ..) = bench.take().expect("a list");
    bench.played(A, 10);
    let list = bench.list();
    bench.put(&run, list);
    bench.settle();
    bench.verbs();
    assert_eq!(open(&mut bench), ["list"]);
}

#[test]
fn a_full_app_is_asked_at_sign_in_only_when_a_version_would_fit() {
    // B keeps 9 GiB of T's 10, so A's room is 5 GiB; it keeps 4 and its game takes `bytes`.
    let sign_in = |bytes: u64, others: u64| {
        let mut full = app(A, Some(game(bytes, true)), vec![kept(1, 4 * GIB)]);
        full.full = true;
        let mut bench = Bench::new(vec![full, app(B, None, vec![kept(1, others)])]);
        bench.sign_in(&[]);
        let list = bench.list();
        bench.next("list", list);
        let full = bench.is_full(A);
        bench.settle();
        (full, bench.verbs(), bench.told())
    };
    let none = Vec::new();
    // No room, by the numbers: the agent does not copy and hash the game again only to say so.
    assert_eq!(
        sign_in(2 * GIB, 9 * GIB),
        (true, vec!["list".to_owned()], none.clone())
    );
    // The room grew, or the game is smaller: it is tried, and nothing says that a version must go.
    let tried = vec!["list".to_owned(), "version a found".to_owned()];
    assert_eq!(sign_in(2 * GIB, GIB), (false, tried.clone(), none.clone()));
    assert_eq!(sign_in(GIB, 9 * GIB), (false, tried, none));
}

/// A had no room at its last game end, and was told. Its version 1 is just what is too much.
fn one_that_is_full() -> Bench {
    let mut bench = Bench::signed_in(vec![
        app(
            A,
            Some(game(GIB, false)),
            vec![kept(2, 4 * GIB), kept(1, GIB)],
        ),
        app(B, None, vec![kept(1, 9 * GIB)]),
    ]);
    bench.played(A, GIB);
    bench.settle();
    assert_eq!(bench.told(), [(A.to_owned(), true)]);
    bench
}

#[test]
fn a_full_app_is_not_told_to_delete_after_the_player_did() {
    let mut bench = one_that_is_full();
    // It is not enough: it is still said.
    let now = bench.now();
    let set_kept = bench.saves.set_kept(&version_id(A, &id(2)), true, now);
    assert!(set_kept.is_ok());
    bench.settle();
    assert_eq!((bench.is_full(A), bench.told()), (true, vec![]));
    let delete = bench.saves.delete_version(&version_id(A, &id(1)), now);
    assert!(delete.is_ok());
    bench.settle();
    assert_eq!(bench.job(), "finished ok ");
    assert_eq!(
        (bench.is_full(A), bench.told()),
        (false, vec![(A.to_owned(), false)])
    );
    // The agent's own mark is still there. A list does not bring it back, a refusal does, and is told.
    assert!(bench.apps[A].full);
    bench.saves.opened(now);
    bench.settle();
    assert!(!bench.is_full(A));
    bench.played(A, 2 * GIB);
    bench.settle();
    assert_eq!(
        (bench.is_full(A), bench.told()),
        (true, vec![(A.to_owned(), true)])
    );
    // A smaller save fits: the notice goes.
    bench.played(A, GIB);
    bench.settle();
    assert_eq!(
        (bench.is_full(A), bench.told()),
        (false, vec![(A.to_owned(), false)])
    );
}

#[test]
fn a_low_disk_is_shown_until_a_version_is_made() {
    let mut bench = Bench::signed_in(vec![app(A, Some(game(7, false)), vec![])]);
    bench.ended(A);
    let mut refused = done(Word::Ok, &bench.apps[A]);
    refused.made = vec![Made {
        game: Some("main".to_owned()),
        status: Word::NoSpace,
        version: None,
    }];
    bench.next("version a played", Outcome::Done(Box::new(refused)));
    assert!(bench.saves.summary().low_disk);
    bench.played(A, 8);
    bench.settle();
    assert!(!bench.saves.summary().low_disk);
}

#[test]
fn a_clock_that_is_not_right_yet_is_asked_again() {
    let old = Version {
        time: Some(TODAY - 31 * DAY),
        ..version(1, Reason::Deleted, 5)
    };
    let mut bench = Bench::new(vec![app(A, None, vec![old])]);
    bench.sign_in(&[]);
    let (run, ..) = bench.take().expect("a list");
    let list = bench.list();
    let now = bench.now();
    assert_eq!(bench.saves.put(&run, list, None, now), Ok(()));
    assert_eq!(bench.offered(), None, "its age says nothing");
    for known in [None, Some(TODAY)] {
        assert_eq!(bench.saves.deadline(), Some(bench.at + CLOCK_AGAIN));
        bench.at += CLOCK_AGAIN;
        let now = bench.now();
        assert!(bench.saves.asks_clock(now.at));
        bench.saves.tick(known, now);
    }
    assert_eq!(bench.saves.deadline(), Some(bench.at + TAKEN_WITHIN));
    bench.settle();
    assert_eq!(bench.verbs(), ["list", "trim a"]);
    assert_eq!(bench.saves.deadline(), None);
}

#[test]
fn the_word_about_the_clock_and_the_build_go_into_the_request() {
    let mut bench = Bench::signed_in(vec![app(A, Some(game(7, false)), vec![])]);
    let commit = "a1".repeat(32);
    let build = |maker: &str| {
        let row = (
            A.to_owned(),
            "system".to_owned(),
            commit.clone(),
            maker.to_owned(),
        );
        maker::installed_apps("ok", vec![row])
    };
    for (trusted, maker) in [(false, "remote:flathub"), (true, "")] {
        bench.saves.set_installed(build(maker));
        // It could not say this time: the last word counts.
        bench.saves.set_installed(None);
        bench.ended(A);
        let run = bench.offered().expect("a run");
        let now = bench.now();
        let taken = bench.saves.take(&run, trusted, now).expect("offered");
        let want = Request::Version {
            app: A.to_owned(),
            game: None,
            block: false,
            reason: Asked::Played,
            room: 10 * GIB,
            clock_trusted: trusted,
            app_version: None,
            commit: Some(commit.clone()),
            maker: (!maker.is_empty()).then(|| maker.to_owned()),
        };
        assert_eq!(Request::parse(taken.request.as_bytes()), Some(want));
        assert_eq!((taken.kind, taken.app.as_str()), (RunKind::Version, A));
        bench.put(&run, Outcome::Running);
    }
    assert!(bench.saves.is_installed(A) && !bench.saves.is_installed(B));
}

#[test]
fn the_players_jobs_go_first_and_say_how_they_ended() {
    let mut bench = Bench::signed_in(vec![app(
        A,
        Some(game(7, true)),
        vec![version(2, Reason::Played, 7), version(1, Reason::Played, 7)],
    )]);
    bench.verbs();
    let now = bench.now();
    let main = game_id(A, Some("main"));
    bench.played(B, 1);
    let (run, ..) = bench.take().expect("a run");
    bench.played(B, 2);
    assert!(bench.saves.keep(&main, now).is_ok());
    assert_eq!(bench.job(), "queued  ");
    let outcome = bench.answer(&bench.asked[0].clone());
    bench.put(&run, outcome);
    let (run, taken, request) = bench.take().expect("the job");
    assert_eq!(
        (what(&request).as_str(), taken.kind),
        ("version a kept", RunKind::Version)
    );
    assert_eq!(bench.job(), "running  ");
    let made = |status, version| {
        let mut done = done(Word::Ok, &bench.apps[A]);
        let game = Some("main".to_owned());
        done.made = vec![Made {
            game,
            status,
            version,
        }];
        Outcome::Done(Box::new(done))
    };
    // Nothing changed: the newest is the one that is kept now, and the job names it.
    bench.put(&run, made(Word::Unchanged, Some(id(2))));
    assert_eq!(bench.job(), "finished ok ");
    let version = bench.saves.jobs()[0]["version"]
        .try_clone()
        .expect("a version");
    let version = String::try_from(version).expect("text");
    assert_eq!(version, version_id(A, &id(2)));
    bench.settle();
    // Each of the agent's words is one the contract has.
    for (word, reason) in [
        (Word::KeptFull, "kept-full"),
        (Word::BadRequest, "failed"),
        (Word::Empty, "not-found"),
    ] {
        assert!(bench.saves.keep(&main, now).is_ok());
        let (run, ..) = bench.take().expect("the job");
        let mut done = done(Word::Ok, &bench.apps[A]);
        let game = Some("main".to_owned());
        done.made = vec![Made {
            game,
            status: word,
            version: None,
        }];
        bench.put(&run, Outcome::Done(Box::new(done)));
        assert_eq!(bench.job(), format!("finished failed {reason}"));
    }
    // The disk cannot look at the version: it is still listed after the list that follows.
    assert!(bench.saves.delete_version(&version, now).is_ok());
    let (run, taken, _) = bench.take().expect("the job");
    assert_eq!(taken.kind, RunKind::Store);
    let failed = done(Word::Failed, &app(A, None, vec![]));
    bench.put(&run, Outcome::Done(Box::new(failed)));
    assert_eq!(bench.job(), "finished failed failed");
    assert!(bench.saves.catalogue().version(&version).is_some());
    bench.settle();
    assert!(bench.saves.catalogue().version(&version).is_some());
    // The app starts while the job waits: its files are not copied.
    assert!(bench.saves.keep(&main, now).is_ok());
    assert_eq!(bench.saves.app_started(ME, A, now), Ok(()));
    assert_eq!(bench.job(), "finished failed running");
    // What only the store has can still go.
    assert!(bench.saves.delete_version(&version, now).is_ok());
    bench.settle();
    assert_eq!(bench.job(), "finished ok ");
    assert_eq!(
        bench.saves.delete_version(&version, now),
        Err(Status::NotFound)
    );
}

#[test]
fn the_jobs_are_bounded() {
    let mut bench = Bench::signed_in(vec![app(A, Some(game(7, false)), vec![kept(1, 7)])]);
    let now = bench.now();
    let version = version_id(A, &id(1));
    for _ in 0..MAX_QUEUED {
        assert!(bench.saves.set_kept(&version, true, now).is_ok());
    }
    assert_eq!(bench.saves.set_kept(&version, true, now), Err(Status::Busy));
    bench.settle();
    assert_eq!(bench.saves.jobs().len(), KEEP_FINISHED);
}

#[test]
fn a_game_that_cannot_be_kept_says_why() {
    let with = |change: fn(&mut App<'static>)| {
        let mut one = app(A, Some(game(7, true)), vec![kept(1, 7)]);
        change(&mut one);
        let mut bench = Bench::signed_in(vec![one]);
        let verbs = bench.verbs();
        let now = bench.now();
        let kept = bench.saves.keep(&game_id(A, Some("main")), now);
        (verbs.len(), kept.map(|_| ()))
    };
    assert_eq!(with(|_| {}), (2, Ok(())));
    assert_eq!(
        with(|a| a.games[0].too_large = true),
        (1, Err(Status::TooLarge))
    );
    assert_eq!(
        with(|a| a.games[0].unreadable = true),
        (1, Err(Status::Unreadable))
    );
    assert_eq!(with(|a| a.journal = true), (1, Err(Status::Interrupted)));
    assert_eq!(with(|a| a.games.clear()), (1, Err(Status::NotFound)));
    // Not all versions are known: the console makes none by itself, and the player may still ask.
    assert_eq!(with(|a| a.left_out.versions = true), (1, Ok(())));
}

#[test]
fn damaged_versions_are_an_apps_and_can_be_deleted() {
    let damaged = Version {
        version: id(3).into(),
        damaged: true,
        ..Version::default()
    };
    let mut bench = Bench::signed_in(vec![app(
        A,
        Some(game(7, false)),
        vec![damaged, kept(1, 7)],
    )]);
    let games = bench.saves.catalogue().games();
    assert_eq!((games.len(), games[0].versions), (1, 1), "in no game");
    assert_eq!(bench.saves.apps()[0].damaged, 1);
    let now = bench.now();
    let deleted = bench.saves.delete_version(&version_id(A, &id(3)), now);
    assert!(deleted.is_ok());
    assert!(!bench.saves.jobs()[0].contains_key("game"));
    bench.settle();
    assert_eq!(bench.saves.apps()[0].damaged, 0);
    assert!(
        bench.effects().contains(&Effect::Games(Vec::new())),
        "the app's row is another"
    );
}

#[test]
fn a_change_names_the_games_it_is_about() {
    let mut bench = Bench::signed_in(vec![
        app(A, Some(game(7, false)), vec![]),
        app(B, Some(game(7, false)), vec![]),
    ]);
    bench.effects();
    let now = bench.now();
    assert_eq!(bench.saves.app_started(ME, A, now), Ok(()));
    let games = vec![game_id(A, Some("main"))];
    assert_eq!(bench.effects(), [Effect::Games(games)]);
}

#[test]
fn another_profile_ends_the_process_and_everything_it_knew() {
    let mut bench = Bench::signed_in(vec![app(A, Some(game(7, false)), vec![kept(1, 7)])]);
    bench.played(A, 8);
    let (run, ..) = bench.take().expect("a run");
    let now = bench.now();
    bench.effects();
    assert_eq!(
        bench.saves.signed_in("p2", vec![], vec![], now),
        Err(Status::Again)
    );
    assert_eq!(bench.effects(), [Effect::Exit]);
    // Nothing is left of the first, and the second is not let in: a new process takes it.
    assert_eq!(bench.saves.catalogue().games().len(), 0);
    assert_eq!(bench.saves.jobs().len(), 0);
    for profile in ["p1", "p2"] {
        assert_eq!(bench.saves.check_profile(profile), Err(Status::NoProfile));
    }
    assert_eq!(
        bench.saves.signed_in("p2", vec![], vec![], now),
        Err(Status::Again)
    );
    let late = bench.saves.put(&run, Outcome::Failed, None, now);
    assert_eq!(late, Err(Status::NotFound));
    assert_eq!(bench.effects(), []);
    // Nobody is left: the same.
    let mut bench = Bench::signed_in(vec![]);
    bench.effects();
    let now = bench.now();
    assert_eq!(bench.saves.signed_in("", vec![], vec![], now), Ok(()));
    assert_eq!(bench.effects(), [Effect::Exit]);
}

#[test]
fn a_sign_in_that_is_not_of_its_form_changes_nothing() {
    let mut bench = Bench::signed_in(vec![app(A, Some(game(7, false)), vec![])]);
    let now = bench.now();
    let long: Vec<String> = (0..40).map(|n| format!("org.a.b{n:0>113}")).collect();
    let bad = [
        ("../p2", vec![], vec![]),
        (ME, vec!["../x".to_owned()], vec![]),
        (ME, vec![], vec!["../x".to_owned()]),
        // More than the agent's request holds: the whole list would be refused at every try.
        (ME, vec![], long.clone()),
    ];
    for (profile, running, skip) in bad {
        let answer = bench.saves.signed_in(profile, running, skip, now);
        assert_eq!(answer, Err(Status::InvalidArgument));
    }
    assert_eq!(bench.saves.catalogue().games().len(), 1);
    assert_eq!(
        bench.saves.signed_in(ME, vec![], long[..30].to_vec(), now),
        Ok(())
    );
}

/// The player deleted a version and signed out before the next game end: the next process knows of it by the numbers.
#[test]
fn a_refusal_after_the_player_made_room_is_told_after_a_sign_in_too() {
    let mut bench = one_that_is_full();
    let now = bench.now();
    let delete = bench.saves.delete_version(&version_id(A, &id(1)), now);
    assert!(delete.is_ok());
    bench.settle();
    assert_eq!(bench.told(), [(A.to_owned(), false)]);
    // Nothing is made at the sign-in, so the agent's mark is still there.
    bench.apps.get_mut(A).unwrap().games = vec![game(GIB, false)];
    bench.saves = Saves::new("fedcba9876543210".repeat(2));
    bench.sign_in(&[]);
    bench.settle();
    assert!(bench.apps[A].full);
    assert_eq!((bench.is_full(A), bench.told()), (false, vec![]));
    bench.played(A, 2 * GIB);
    bench.settle();
    assert_eq!(
        (bench.is_full(A), bench.told()),
        (true, vec![(A.to_owned(), true)])
    );
}

/// Its data goes, whether it runs or not: an offered run would write in a store that is being removed.
#[test]
fn nothing_offered_for_a_forgotten_app_is_handed_out() {
    let forgets = |mut bench: Bench, runs: bool| {
        let now = bench.now();
        if runs {
            assert_eq!(bench.saves.app_started(ME, A, now), Ok(()));
        }
        let run = bench.offered().expect("a run of its store stays offered");
        assert_eq!(bench.saves.kind_of(&run), Some(RunKind::Store));
        assert_eq!(bench.saves.forget(A, now), Ok(None));
        assert!(!bench.saves.is_out(&run));
        assert_eq!(bench.saves.take(&run, true, now), Err(Status::NotFound));
    };
    for runs in [true, false] {
        // The player's delete.
        let mut bench = Bench::signed_in(vec![app(A, Some(game(7, false)), vec![kept(1, 7)])]);
        let now = bench.now();
        let delete = bench.saves.delete_version(&version_id(A, &id(1)), now);
        assert!(delete.is_ok());
        forgets(bench, runs);
        // The trim of a delete past its 30 days.
        let mut overdue = version(1, Reason::Deleted, 7);
        overdue.time = Some(TODAY - 31 * DAY);
        let mut bench = Bench::new(vec![app(A, None, vec![overdue])]);
        bench.sign_in(&[]);
        let list = bench.list();
        bench.next("list", list);
        forgets(bench, runs);
    }
}

#[test]
fn an_app_that_is_forgotten_does_not_come_back_with_a_late_answer() {
    let one = || app(A, Some(game(7, false)), vec![kept(1, 7)]);
    // While a run works on it, and while a list may have seen it.
    for work in ["version a played", "list"] {
        let mut bench = Bench::signed_in(vec![one()]);
        bench.verbs();
        let now = bench.now();
        bench.ended(A);
        if work == "list" {
            bench.settle();
            bench.saves.opened(now);
        }
        assert!(bench
            .saves
            .set_kept(&version_id(A, &id(1)), false, now)
            .is_ok());
        let (run, _, request) = bench.take().expect("a run");
        assert_eq!(what(&request), work);
        bench.effects();
        let wait = bench.saves.forget(A, now).expect("an app id");
        // Only a run that writes for the app is stopped and waited for.
        assert_eq!(wait.is_some(), work != "list");
        let stopped = bench.effects().contains(&Effect::RunUnwanted(run.clone()));
        assert_eq!(stopped, work != "list");
        assert_eq!(bench.job(), "finished failed not-found");
        assert_eq!(bench.saves.catalogue().games().len(), 0);
        assert!(bench.saves.is_out(&run));
        let answer = bench.answer(&request);
        bench.put(&run, answer);
        assert_eq!(bench.saves.catalogue().games().len(), 0, "{work}");
        bench.apps.clear();
        bench.settle();
        assert!(!bench.verbs()[1..].iter().any(|v| v.contains(" a")));
    }
    let mut bench = Bench::signed_in(vec![one()]);
    let now = bench.now();
    assert_eq!(
        bench.saves.forget("../x", now),
        Err(Status::InvalidArgument)
    );
}

/// Its files are there until ruya-store has removed them, and its end may be told late.
#[test]
fn a_forgotten_app_gets_no_version_until_it_starts_again() {
    let one = || app(A, Some(game(7, true)), vec![kept(1, 7)]);
    let forgotten = |bench: &mut Bench| {
        let now = bench.now();
        assert_eq!(bench.saves.forget(A, now), Ok(None));
        bench.verbs();
    };
    let nothing = |bench: &mut Bench| {
        bench.settle();
        assert_eq!(bench.verbs(), ["list"]);
        assert_eq!(bench.saves.catalogue().games().len(), 0);
    };
    // It ran while it was uninstalled; the page reads again before its files are gone.
    let mut bench = Bench::signed_in(vec![one()]);
    let now = bench.now();
    assert_eq!(bench.saves.app_started(ME, A, now), Ok(()));
    forgotten(&mut bench);
    assert_eq!(bench.saves.app_ended(ME, A, true, now), Ok(()));
    bench.saves.opened(now);
    nothing(&mut bench);
    // The call started the service: the sign-in that follows finds a changed game.
    let mut bench = Bench::new(vec![one()]);
    forgotten(&mut bench);
    bench.sign_in(&[]);
    nothing(&mut bench);
    // Installed anew and started, also when only a sign-in tells that it runs.
    for told in [true, false] {
        let mut bench = Bench::signed_in(vec![one()]);
        forgotten(&mut bench);
        bench.apps.clear();
        if !told {
            bench.sign_in(&[A]);
            bench.settle();
        }
        let now = bench.now();
        let new = app(A, Some(game(9, true)), Vec::new());
        bench.apps.insert(A.to_owned(), new);
        if told {
            assert_eq!(bench.saves.app_started(ME, A, now), Ok(()));
        }
        assert_eq!(bench.saves.app_ended(ME, A, true, now), Ok(()));
        bench.settle();
        assert!(bench.verbs().contains(&"version a played".to_owned()));
        assert_eq!(bench.saves.catalogue().games().len(), 1);
    }
}

#[test]
fn the_first_app_of_a_profile_gets_its_version() {
    // Neither an app's folder nor a store was there at the sign-in, so the disk was not measured.
    let mut bench = Bench::new(vec![]);
    bench.limit = None;
    bench.sign_in(&[]);
    bench.settle();
    bench.limit = Some(10 * GIB);
    bench.played(A, 7);
    bench.settle();
    assert_eq!(bench.verbs(), ["list", "list", "version a played"]);
    // When it still cannot be measured, there is no room to give: nothing is asked for, for ever.
    bench.limit = None;
    bench.sign_in(&[]);
    bench.settle();
    bench.verbs();
    bench.played(A, 8);
    bench.settle();
    assert_eq!(bench.verbs(), ["list"]);
}
