//! The saves door's pure core (`org.ruyaos.Platform1.SavesManage`, ADR-067 point 4,
//! docs/specs/08-saves.md section 4.2; the D-Bus adapter is `saves_manage_dbus.rs`). The Saves app reads
//! the player's saves and their older versions through it and keeps a version. The interface is public
//! and first-party only: every element is tagged experimental and only the app of the image's
//! manager-apps file with this door gets in.
//!
//! - **Who gets in** is the manager doors' one gate (`manager.rs`) with this door's [`DOOR`]: never a
//!   temporary guest, whose data ends with it; a kept profile with the guest role has saves like any
//!   other. `saves.manage` is allowed while unset. No member needs an admin: a caller sees its own
//!   profile alone.
//! - **The profile** passed to Saves1 is always the one the door identified the caller as. No member
//!   takes one. Saves1's `no-profile` is `not-allowed` once another profile is the active one, and `failed`
//!   while the caller's still is: Saves1 has just started ([`forwarded`]).
//! - **Everything forwards** to Saves1 ([`Saves`]) but the apps' names, which are Library1's
//!   ([`AppNames`]): without them the answer goes out all the same.
//! - **Every record is rebuilt** ([`served`]) from its table below: a key the contract does not name, or
//!   one of another signature, is dropped. Titles and progress texts are an app's words: they pass the
//!   rule of the saves format again. Every other string is an id or a word ([`is_word`]), which cannot
//!   hold a path.
//! - **Signals**: the one [`Follower`] of Saves1 passes `GamesChanged` and `JobChanged` on, the second at
//!   most twice a second per job, each only to the instances of the profile it names that pass the
//!   gate at that moment. Saves1 leaves the bus at every switch of profile; a new owner of its name makes
//!   the door say "read everything again" and call nothing, so the door never starts ruya-saves.
//! - **The journal** hears nothing of a player's saves.

use std::collections::{HashMap, HashSet};
use std::future::Future;
use std::sync::Mutex;
use std::time::Instant;

use ruya_flatpak::valid_app_id;
use ruya_ids::{plain_text, valid_entry_id, MAX_PAGE};
use ruya_jobs::pace::Pacer;
use ruya_jobs::record::State;
use ruya_saves_format::limits::{MAX_APPS, PROGRESS_CHARS, TITLE_CHARS};
use ruya_saves_format::slot::valid_text;
use zbus::{OwnedVariant, Str, Variant};

use crate::builds::within_limit;
use crate::capabilities::SAVES_MANAGE;
use crate::door::{with, Platform};
use crate::identity::Caller;
use crate::manager::{self, Guests};
use crate::record::{served_record, RecordValue, Table};
use crate::saves::{Games, Page, Saves, SavesRecord, SavesStatus};
use crate::Status;

pub const INTERFACE: &str = "org.ruyaos.Platform1.SavesManage";

/// What this door asks of a caller.
const DOOR: manager::Door = manager::Door {
    capability: SAVES_MANAGE,
    guests: Guests::Kept,
};

// ---- the records' tables; each equals its block of Platform1.xml ----

/// SavedGame (`ListGames`).
pub const GAME_KEYS: Table = &[
    ("id", "s"),
    ("app", "s"),
    ("title", "s"),
    ("system", "s"),
    ("block", "b"),
    ("saves", "u"),
    ("states", "u"),
    ("bytes", "t"),
    ("changed", "x"),
    ("versions", "u"),
    ("versions_bytes", "t"),
    ("deleted", "b"),
    ("deleted_until", "x"),
    ("running", "b"),
    ("installed", "b"),
    ("too_large", "b"),
    ("unreadable", "b"),
    ("states_left_out", "b"),
];
/// The key the door adds to an app's record: its name in the library.
const APP_NAME: &str = "app_name";
/// SavesApp (`ListGames`); [`APP_NAME`] is the door's.
pub const APP_KEYS: Table = &[
    ("app", "s"),
    (APP_NAME, "s"),
    ("bytes", "t"),
    ("stays", "t"),
    ("full", "b"),
    ("damaged", "u"),
    ("interrupted", "b"),
    ("left_out", "b"),
    ("versions_unknown", "b"),
    ("running", "b"),
    ("installed", "b"),
];
/// SavesSummary (`ListGames`).
pub const SUMMARY_KEYS: Table = &[
    ("known", "b"),
    ("listing", "b"),
    ("bytes", "t"),
    ("limit", "t"),
    ("low_disk", "b"),
    ("left_out", "b"),
];
/// SaveSlot (`ListSlots`).
pub const SLOT_KEYS: Table = &[
    ("kind", "s"),
    ("slot", "s"),
    ("damaged", "b"),
    ("newer", "b"),
    ("title", "s"),
    ("progress", "s"),
    ("saved_at", "t"),
    ("size", "t"),
    ("play_seconds", "t"),
    ("auto", "b"),
    ("picture", "b"),
];
/// The key of a version's slots, the one nested list: each is rebuilt from [`VERSION_SLOT_KEYS`].
const SLOTS: &str = "slots";
/// SaveVersion (`ListVersions`, `ListDamaged`).
pub const VERSION_KEYS: Table = &[
    ("id", "s"),
    ("damaged", "b"),
    ("newer", "b"),
    ("reason", "s"),
    ("time", "x"),
    ("kept", "b"),
    ("all", "b"),
    ("bytes", "t"),
    ("app_version", "s"),
    ("states_left_out", "b"),
    ("slots_left_out", "u"),
    (SLOTS, "aa{sv}"),
    ("slots_not_listed", "b"),
];
/// VersionSlot (a version's `slots`).
pub const VERSION_SLOT_KEYS: Table = &[
    ("kind", "s"),
    ("slot", "s"),
    ("title", "s"),
    ("progress", "s"),
    ("saved_at", "t"),
    ("size", "t"),
    ("play_seconds", "t"),
    ("auto", "b"),
    ("previous", "b"),
];
/// SavesJob (`ListJobs`, `JobChanged`): what of Saves1's job says something here.
pub const JOB_KEYS: Table = &[
    ("id", "s"),
    ("kind", "s"),
    ("app", "s"),
    ("title", "s"),
    ("state", "s"),
    ("status", "s"),
    ("reason", "s"),
    ("percent", "u"),
    ("position", "u"),
    ("started", "x"),
    ("finished", "x"),
    ("game", "s"),
    ("version", "s"),
];
/// The job kinds the door serves. The shell starts a `delete-version`; the app sees how it goes.
pub const JOB_KINDS: &[&str] = &["keep", "set-kept", "delete-version"];

/// The most characters of an app's version and of its name in the library.
const MAX_LABEL: usize = 120;
/// The most bytes of an id or a word ([`is_word`]); an app id is the longest.
const MAX_WORD: usize = 255;

/// An id or a word of the contract: letters, digits, `.`, `_` and `-`. No path is one.
fn is_word(text: &str) -> bool {
    let plain = |b: u8| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-');
    text.len() <= MAX_WORD && text.bytes().all(plain)
}

/// A name or a version somebody else gave, as it may be shown.
fn is_label(text: &str) -> bool {
    !text.is_empty() && text.chars().count() <= MAX_LABEL && plain_text(text)
}

/// Whether the string `text` may be served as `key`. The rule is written for the key, not for who said it:
/// what an app wrote into its save reaches the door through two services.
fn may_say(key: &str, text: &str) -> bool {
    match key {
        "title" => valid_text(text, TITLE_CHARS),
        "progress" => valid_text(text, PROGRESS_CHARS),
        APP_NAME | "app_version" => is_label(text),
        _ => is_word(text),
    }
}

/// `record` as the door serves it: rebuilt from `table` ([`served_record`]), without a string that breaks
/// its rule ([`may_say`]).
fn served(table: Table, record: impl IntoIterator<Item = (String, OwnedVariant)>) -> SavesRecord {
    let mut record: SavesRecord = served_record(table, record);
    record.retain(|key, value| value.text().is_none_or(|text| may_say(key, text)));
    record
}

fn served_all(table: Table, records: Vec<SavesRecord>) -> Vec<SavesRecord> {
    records.into_iter().map(|r| served(table, r)).collect()
}

/// A version's record with each of its slots rebuilt too; slots that cannot be read are left out.
fn served_version(version: SavesRecord) -> SavesRecord {
    let mut version = served(VERSION_KEYS, version);
    if let Some(slots) = version.remove(SLOTS) {
        // zbus reads and makes a value of a hash map only.
        let rebuilt = Vec::<HashMap<String, OwnedVariant>>::try_from(slots)
            .ok()
            .and_then(|slots| {
                let slots = slots.into_iter().map(|s| served(VERSION_SLOT_KEYS, s));
                let slots: Vec<HashMap<_, _>> = slots.map(|s| s.into_iter().collect()).collect();
                OwnedVariant::try_from(Variant::from(slots)).ok()
            });
        version.extend(rebuilt.map(|slots| (SLOTS.to_owned(), slots)));
    }
    version
}

/// A job as the door serves it; `None` for one of a kind it does not serve.
fn served_job(job: SavesRecord) -> Option<SavesRecord> {
    let kind = job.get("kind")?.text()?;
    JOB_KINDS.contains(&kind).then(|| served(JOB_KEYS, job))
}

// ---- the calls ----

/// Saves1's refusal of a call for `profile` as the door's status. Its `no-profile` says that it holds the saves
/// of somebody else or of nobody: a switch of profile came in between, or it has just started and was not told yet
/// who is signed in. The door's own active profile tells which; the second passes, so it is `failed`.
fn forwarded(core: &Mutex<Platform>, profile: &str, status: SavesStatus) -> Status {
    match status {
        SavesStatus::NoProfile => match with(core, |door| door.active() == profile) {
            Some(false) => Status::NotAllowed,
            Some(true) | None => Status::Failed,
        },
        SavesStatus::InvalidArgument => Status::InvalidArgument,
        SavesStatus::NotFound => Status::NotFound,
        SavesStatus::Running => Status::Running,
        SavesStatus::TooLarge => Status::TooLarge,
        SavesStatus::Unreadable => Status::Unreadable,
        SavesStatus::Interrupted => Status::Interrupted,
        SavesStatus::Busy => Status::Busy,
        // `not-allowed` and `again` are of methods no member here calls.
        SavesStatus::Ok | SavesStatus::NotAllowed | SavesStatus::Again | SavesStatus::Failed => {
            Status::Failed
        }
    }
}

/// The gate, then `check` of the arguments: the caller's profile. Nothing is said of an argument to a
/// caller that is not admitted, and the core's lock is not held across the call that follows.
fn begin(
    core: &Mutex<Platform>,
    caller: &Caller<'_>,
    now: Instant,
    check: impl FnOnce() -> bool,
) -> Result<String, Status> {
    manager::begin(core, caller, &DOOR, false, now, |_, who| {
        check()
            .then(|| who.profile.clone())
            .ok_or(Status::InvalidArgument)
    })
}

fn is_page(limit: u32) -> bool {
    limit as usize <= MAX_PAGE
}

/// The names of apps in the player's library, as Library1 has them (`AppNames`).
pub trait AppNames: Send + Sync {
    /// The names of those of `apps` it knows; `None` when it did not answer.
    fn app_names(
        &self,
        apps: &[String],
    ) -> impl Future<Output = Option<HashMap<String, String>>> + Send;
}

/// `ListGames(offset, limit)`: a page of games with every app and the summary, one call of Saves1 and one of
/// Library1 whatever their number.
pub async fn list_games<S: Saves, N: AppNames>(
    core: &Mutex<Platform>,
    saves: &S,
    names: &N,
    caller: &Caller<'_>,
    (offset, limit): (u32, u32),
    now: Instant,
) -> Result<Games, Status> {
    let profile = begin(core, caller, now, || is_page(limit))?;
    let answer = saves.list_games(&profile, offset, limit).await;
    let answer = answer.map_err(|status| forwarded(core, &profile, status))?;
    let mut apps = served_all(APP_KEYS, answer.apps);
    let ids: HashSet<&str> = apps.iter().filter_map(|a| a.get("app")?.text()).collect();
    let mut ids: Vec<String> = ids.into_iter().map(str::to_owned).collect();
    ids.sort();
    ids.truncate(MAX_APPS);
    let known = match ids.is_empty() {
        true => None,
        false => within_limit(names.app_names(&ids)).await.flatten(),
    };
    let known = known.unwrap_or_default();
    for app in &mut apps {
        // The name is Library1's to say, never Saves1's.
        app.remove(APP_NAME);
        let name = app.get("app").and_then(|v| known.get(v.text()?));
        if let Some(name) = name.filter(|name| may_say(APP_NAME, name)) {
            let name = OwnedVariant::from(Str::from(name.clone()));
            app.insert(APP_NAME.to_owned(), name);
        }
    }
    Ok(Games {
        total: answer.total,
        games: served_all(GAME_KEYS, answer.games),
        apps,
        summary: served(SUMMARY_KEYS, answer.summary),
    })
}

/// What a page is a list of, and which one's.
pub enum ListOf<'a> {
    /// `ListSlots`: what a game has now.
    Slots(&'a str),
    /// `ListVersions`: a game's older versions.
    Versions(&'a str),
    /// `ListDamaged`: an app's versions whose record cannot be read.
    Damaged(&'a str),
}

/// `ListSlots`, `ListVersions` and `ListDamaged`: a page of `of`.
pub async fn list_page<S: Saves>(
    core: &Mutex<Platform>,
    saves: &S,
    caller: &Caller<'_>,
    of: ListOf<'_>,
    (offset, limit): (u32, u32),
    now: Instant,
) -> Result<Page, Status> {
    let is_id = || match of {
        ListOf::Slots(game) | ListOf::Versions(game) => valid_entry_id(game),
        ListOf::Damaged(app) => valid_app_id(app),
    };
    let profile = begin(core, caller, now, || is_id() && is_page(limit))?;
    let page = match of {
        ListOf::Slots(game) => saves.list_slots(&profile, game, offset, limit).await,
        ListOf::Versions(game) => saves.list_versions(&profile, game, offset, limit).await,
        ListOf::Damaged(app) => saves.list_damaged(&profile, app, offset, limit).await,
    };
    let page = page.map_err(|status| forwarded(core, &profile, status));
    let Page { total, records } = page?;
    let records = match of {
        ListOf::Slots(_) => served_all(SLOT_KEYS, records),
        _ => records.into_iter().map(served_version).collect(),
    };
    Ok(Page { total, records })
}

/// `ListJobs()`.
pub async fn list_jobs<S: Saves>(
    core: &Mutex<Platform>,
    saves: &S,
    caller: &Caller<'_>,
    now: Instant,
) -> Result<Vec<SavesRecord>, Status> {
    let profile = begin(core, caller, now, || true)?;
    let jobs = saves.list_jobs(&profile).await;
    let jobs = jobs.map_err(|status| forwarded(core, &profile, status))?;
    Ok(jobs.into_iter().filter_map(served_job).collect())
}

/// `Keep(game)`: the job's id.
pub async fn keep<S: Saves>(
    core: &Mutex<Platform>,
    saves: &S,
    caller: &Caller<'_>,
    game: &str,
    now: Instant,
) -> Result<String, Status> {
    let profile = begin(core, caller, now, || valid_entry_id(game))?;
    let job = saves.keep(&profile, game).await;
    job.map_err(|status| forwarded(core, &profile, status))
}

/// `SetKept(version, kept)`: the job's id.
pub async fn set_kept<S: Saves>(
    core: &Mutex<Platform>,
    saves: &S,
    caller: &Caller<'_>,
    version: &str,
    kept: bool,
    now: Instant,
) -> Result<String, Status> {
    let profile = begin(core, caller, now, || valid_entry_id(version))?;
    let job = saves.set_kept(&profile, version, kept).await;
    job.map_err(|status| forwarded(core, &profile, status))
}

// ---- following Saves1 ----

/// What Saves1 announced: its two signals, and a new owner of its bus name.
#[derive(Debug)]
pub enum Announced {
    GamesChanged { profile: String, games: Vec<String> },
    JobChanged { profile: String, job: SavesRecord },
    Restarted,
}

/// One SavesManage signal as the door sends it.
#[derive(Debug, PartialEq)]
pub enum Change {
    /// `GamesChanged(games)`: none means "read everything again".
    Games(Vec<String>),
    /// `JobChanged(job)`.
    Job(SavesRecord),
}

/// A signal to the connections `names`, each its own unicast copy: a SavesManage signal is never broadcast.
#[derive(Debug, PartialEq)]
pub struct Signal {
    pub names: Vec<String>,
    pub change: Change,
}

/// `change` to who hears of `profile` now (of `None`: whoever is signed in); nothing when nobody does.
fn to(door: &mut Platform, profile: Option<&str>, change: Change) -> Option<Signal> {
    let names: Vec<String> = manager::recipients(door, &DOOR)
        .into_iter()
        .filter(|r| profile.is_none_or(|p| p == r.profile))
        .map(|r| r.name)
        .collect();
    (!names.is_empty()).then_some(Signal { names, change })
}

/// The door's one follower of Saves1. Its state is the follower task's own; the core's lock is taken only to
/// find who hears a change, at the moment it is sent.
#[derive(Default)]
pub struct Follower {
    /// The jobs' changes held back, by the profile and Saves1's id of the job.
    jobs: Pacer<(String, String), (String, SavesRecord)>,
}

impl Follower {
    /// What `announced` makes the door send now.
    pub fn take(
        &mut self,
        core: &Mutex<Platform>,
        announced: Announced,
        now: Instant,
    ) -> Option<Signal> {
        let (profile, change) = match announced {
            Announced::GamesChanged { profile, mut games } => {
                if games.len() > MAX_PAGE || !games.iter().all(|id| valid_entry_id(id)) {
                    games.clear();
                }
                (Some(profile), Change::Games(games))
            }
            Announced::JobChanged { profile, job } => {
                let job = served_job(job)?;
                let text = |key: &str| job.get(key).and_then(|v| v.text());
                let key = (profile.clone(), text("id")?.to_owned());
                let last = text("state") == Some(State::Finished.as_str());
                let (profile, job) = self.jobs.offer(key, (profile, job), last, now)?;
                (Some(profile), Change::Job(job))
            }
            Announced::Restarted => {
                self.jobs = Pacer::default();
                (None, Change::Games(Vec::new()))
            }
        };
        with(core, |door| to(door, profile.as_deref(), change)).flatten()
    }

    /// The held job changes whose interval is over at `now`.
    pub fn due(&mut self, core: &Mutex<Platform>, now: Instant) -> Vec<Signal> {
        let due = self.jobs.due(now);
        let send = |door: &mut Platform| {
            due.into_iter()
                .filter_map(|(profile, job)| to(door, Some(&profile), Change::Job(job)))
                .collect()
        };
        with(core, send).unwrap_or_default()
    }

    /// When the next held change is due, for the follower's timer.
    pub fn next_due(&self) -> Option<Instant> {
        self.jobs.next_due()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::door::tests::{App, APP};
    use crate::door::Manager;
    use crate::lifecycle;
    use crate::roms_manage::tests::{setup, sign_in, MANAGER, T};
    use futures_lite::future::block_on;
    use ruya_jobs::pace::JOB_INTERVAL;
    use std::sync::Arc;
    use zbus::Signature;

    const SAVES: &str = "org.ruyaos.Saves";

    fn id(n: u32) -> String {
        format!("{n:032x}")
    }

    fn rec(entries: &[(&str, Variant<'_>)]) -> SavesRecord {
        let owned = |v: &Variant<'_>| v.try_to_owned().expect("no fd");
        let entries = entries.iter().map(|(k, v)| ((*k).to_owned(), owned(v)));
        entries.collect()
    }

    /// A Saves1 that answers what it is given and writes down each call with its profile.
    #[derive(Default)]
    struct Fake {
        calls: Mutex<Vec<String>>,
        refuse: Option<SavesStatus>,
        records: Vec<SavesRecord>,
        apps: Vec<SavesRecord>,
        /// The door on which p2 signs in while a call waits.
        switches: Option<Arc<Mutex<Platform>>>,
    }

    impl Fake {
        fn of(records: Vec<SavesRecord>) -> Fake {
            Fake {
                records,
                ..Fake::default()
            }
        }
        fn refusing(status: SavesStatus) -> Fake {
            Fake {
                refuse: Some(status),
                ..Fake::default()
            }
        }
        fn called<T>(&self, call: String, value: T) -> Result<T, SavesStatus> {
            self.calls.lock().expect("calls").push(call);
            if let Some(core) = &self.switches {
                sign_in(core, "p2", Instant::now());
            }
            self.refuse.map_or(Ok(value), Err)
        }
        fn copies(records: &[SavesRecord]) -> Vec<SavesRecord> {
            records.iter().map(crate::record::copy_of).collect()
        }
        fn page(&self, call: String) -> Result<Page, SavesStatus> {
            let records = Self::copies(&self.records);
            let total = records.len() as u32;
            self.called(call, Page { total, records })
        }
        fn calls(&self) -> Vec<String> {
            std::mem::take(&mut *self.calls.lock().expect("calls"))
        }
    }

    impl Saves for Fake {
        async fn list_games(&self, p: &str, offset: u32, limit: u32) -> Result<Games, SavesStatus> {
            let games = Games {
                total: self.records.len() as u32,
                games: Self::copies(&self.records),
                apps: Self::copies(&self.apps),
                summary: rec(&[("known", true.into()), ("home", "/var/home/x".into())]),
            };
            self.called(format!("ListGames {p} {offset} {limit}"), games)
        }
        async fn list_slots(
            &self,
            p: &str,
            game: &str,
            offset: u32,
            limit: u32,
        ) -> Result<Page, SavesStatus> {
            self.page(format!("ListSlots {p} {game} {offset} {limit}"))
        }
        async fn list_versions(
            &self,
            p: &str,
            game: &str,
            offset: u32,
            limit: u32,
        ) -> Result<Page, SavesStatus> {
            self.page(format!("ListVersions {p} {game} {offset} {limit}"))
        }
        async fn list_damaged(
            &self,
            p: &str,
            app: &str,
            offset: u32,
            limit: u32,
        ) -> Result<Page, SavesStatus> {
            self.page(format!("ListDamaged {p} {app} {offset} {limit}"))
        }
        async fn list_jobs(&self, p: &str) -> Result<Vec<SavesRecord>, SavesStatus> {
            self.called(format!("ListJobs {p}"), Self::copies(&self.records))
        }
        async fn keep(&self, p: &str, game: &str) -> Result<String, SavesStatus> {
            self.called(format!("Keep {p} {game}"), id(90))
        }
        async fn set_kept(
            &self,
            p: &str,
            version: &str,
            kept: bool,
        ) -> Result<String, SavesStatus> {
            self.called(format!("SetKept {p} {version} {kept}"), id(91))
        }
    }

    /// A Library1 that knows `names`, or does not answer.
    #[derive(Default)]
    struct Names {
        names: Option<HashMap<String, String>>,
        calls: Mutex<Vec<Vec<String>>>,
    }

    impl AppNames for Names {
        async fn app_names(&self, apps: &[String]) -> Option<HashMap<String, String>> {
            self.calls.lock().expect("calls").push(apps.to_vec());
            self.names.clone()
        }
    }

    /// A second later than the last one of this test, so that the rate has room for the next call.
    fn later(t: &T) -> Instant {
        thread_local!(static SECONDS: std::cell::Cell<u64> = const { std::cell::Cell::new(0) });
        SECONDS.set(SECONDS.get() + 1);
        t.now + std::time::Duration::from_secs(SECONDS.get())
    }

    /// Each member's answer to `a` with the ids `game` and `version` and the app id `app`, a page of `limit`.
    fn every_member(
        t: &T,
        saves: &Fake,
        a: &App,
        (game, app): (&str, &str),
        limit: u32,
    ) -> Vec<(&'static str, Result<(), Status>)> {
        let (core, caller, names) = (&t.core, a.caller(), Names::default());
        let page = (0, limit);
        let at = || later(t);
        block_on(async {
            vec![
                (
                    "ListGames",
                    list_games(core, saves, &names, &caller, page, at())
                        .await
                        .map(drop),
                ),
                (
                    "ListSlots",
                    list_page(core, saves, &caller, ListOf::Slots(game), page, at())
                        .await
                        .map(drop),
                ),
                (
                    "ListVersions",
                    list_page(core, saves, &caller, ListOf::Versions(game), page, at())
                        .await
                        .map(drop),
                ),
                (
                    "ListDamaged",
                    list_page(core, saves, &caller, ListOf::Damaged(app), page, at())
                        .await
                        .map(drop),
                ),
                (
                    "ListJobs",
                    list_jobs(core, saves, &caller, at()).await.map(drop),
                ),
                (
                    "Keep",
                    keep(core, saves, &caller, game, at()).await.map(drop),
                ),
                (
                    "SetKept",
                    set_kept(core, saves, &caller, game, true, at())
                        .await
                        .map(drop),
                ),
            ]
        })
    }

    /// Asserts that every member answers `a` "not-allowed", whatever it sends, and that Saves1 hears nothing.
    fn assert_shut(t: &T, a: &App, why: &str) {
        let saves = Fake::default();
        for (ids, limit) in [((&*id(1), APP), 10), (("../x", "/etc"), 501)] {
            for (member, answer) in every_member(t, &saves, a, ids, limit) {
                assert_eq!(answer, Err(Status::NotAllowed), "{why}: {member}");
            }
        }
        assert!(saves.calls().is_empty(), "{why}: Saves1 was asked");
    }

    fn assert_open(t: &T, a: &App, why: &str) {
        for (member, answer) in every_member(t, &Fake::default(), a, (&id(1), APP), 10) {
            assert_eq!(answer, Ok(()), "{why}: {member}");
        }
    }

    // ---- who gets in ----

    #[test]
    fn the_saves_app_alone_is_admitted_and_others_learn_nothing_of_their_arguments() {
        let (t, apps) = setup(&[(1, SAVES, "1"), (1, MANAGER, "2"), (1, APP, "3")]);
        assert_open(&t, &apps[0], "the Saves app");
        assert_shut(&t, &apps[1], "the ROM Manager");
        assert_shut(&t, &apps[2], "a third-party app");
    }

    /// The ROM door does not know the Saves app: a door per line of the admission list.
    #[test]
    fn the_saves_app_is_not_admitted_to_the_rom_door() {
        let (t, apps) = setup(&[(1, SAVES, "1")]);
        let asked = crate::roms_manage::Asked::Delete(&[]);
        assert_eq!(t.ask(&apps[0], asked), Err(Status::NotAllowed));
    }

    #[test]
    fn a_temporary_guest_is_refused_and_a_kept_guest_profile_is_not() {
        let (t, apps) = setup(&[(3, SAVES, "1"), (4, SAVES, "2")]);
        t.active("p3");
        assert_open(&t, &apps[0], "a kept profile with the guest role");
        t.active("g1");
        assert_shut(&t, &apps[1], "a temporary guest");
    }

    #[test]
    fn another_active_profile_a_deny_and_an_ended_launch_shut_the_door() {
        let (t, apps) = setup(&[(2, SAVES, "1")]);
        assert_shut(&t, &apps[0], "p1 is signed in");
        t.active("p2");
        assert_open(&t, &apps[0], "a standard profile, signed in");
        let set = |on| {
            let mut door = t.core.lock().expect("core");
            door.set_permission("p2", SAVES, SAVES_MANAGE, on, Manager::Root)
        };
        assert_eq!(set(false), Status::Ok);
        assert_shut(&t, &apps[0], "denied");
        assert_eq!(set(true), Status::Ok);
        assert_open(&t, &apps[0], "allowed again");
        t.end_launch(2, SAVES, "1");
        assert_shut(&t, &apps[0], "its launch ended");
    }

    #[test]
    fn an_admitted_apps_arguments_are_checked_before_saves1_is_asked() {
        let (t, apps) = setup(&[(1, SAVES, "1")]);
        let saves = Fake::default();
        for (ids, limit) in [
            (("../x", "/etc"), 10),
            ((&*"A".repeat(32), "one"), 10),
            ((&*id(1), APP), 501),
        ] {
            for (member, answer) in every_member(&t, &saves, &apps[0], ids, limit) {
                let takes_ids = !matches!(member, "ListGames" | "ListJobs");
                let paged = matches!(
                    member,
                    "ListGames" | "ListSlots" | "ListVersions" | "ListDamaged"
                );
                let bad = if limit > 500 { paged } else { takes_ids };
                let want = if bad {
                    Err(Status::InvalidArgument)
                } else {
                    Ok(())
                };
                assert_eq!(answer, want, "{member} {ids:?} {limit}");
            }
        }
        assert_open(&t, &apps[0], "good arguments");
    }

    /// The profile of every call is the caller's own; no member lets the app name one.
    #[test]
    fn saves1_is_asked_for_the_callers_profile() {
        let (t, apps) = setup(&[(1, SAVES, "1"), (2, SAVES, "2")]);
        let game = id(1);
        for (app, profile) in [(&apps[0], "p1"), (&apps[1], "p2")] {
            t.active(profile);
            let saves = Fake::default();
            every_member(&t, &saves, app, (&game, APP), 10);
            assert_eq!(
                saves.calls(),
                [
                    format!("ListGames {profile} 0 10"),
                    format!("ListSlots {profile} {game} 0 10"),
                    format!("ListVersions {profile} {game} 0 10"),
                    format!("ListDamaged {profile} {APP} 0 10"),
                    format!("ListJobs {profile}"),
                    format!("Keep {profile} {game}"),
                    format!("SetKept {profile} {game} true"),
                ]
            );
        }
    }

    #[test]
    fn saves1s_refusals_are_the_doors() {
        let (t, apps) = setup(&[(1, SAVES, "1")]);
        for status in SavesStatus::ALL {
            let want = match status {
                SavesStatus::Ok => continue,
                SavesStatus::NotAllowed | SavesStatus::Again | SavesStatus::NoProfile => {
                    Status::Failed
                }
                same => {
                    let same = same.as_str();
                    let found = Status::ALL.into_iter().find(|s| s.as_str() == same);
                    found.expect("the door has it")
                }
            };
            let saves = Fake::refusing(status);
            for (member, answer) in every_member(&t, &saves, &apps[0], (&id(1), APP), 10) {
                assert_eq!(answer, Err(want), "{member}: {status:?}");
            }
        }
    }

    /// Saves1's `no-profile`: with the caller's profile still signed in it has just started, and the app tries again
    /// (`failed`); with another one signed in while the call waited, or nobody, the caller is shut out.
    #[test]
    fn no_profile_is_a_switch_only_when_the_profile_left() {
        for (switches, want) in [(false, Status::Failed), (true, Status::NotAllowed)] {
            let (t, apps) = setup(&[(1, SAVES, "1")]);
            let mut saves = Fake::refusing(SavesStatus::NoProfile);
            saves.switches = switches.then(|| t.core.clone());
            let (core, caller, names) = (&t.core, apps[0].caller(), Names::default());
            let game = id(1);
            let page = (0, 10);
            for member in 0..5 {
                t.active("p1");
                let at = later(&t);
                let answer = block_on(async {
                    match member {
                        0 => list_games(core, &saves, &names, &caller, page, at)
                            .await
                            .map(drop),
                        1 => list_page(core, &saves, &caller, ListOf::Slots(&game), page, at)
                            .await
                            .map(drop),
                        2 => list_jobs(core, &saves, &caller, at).await.map(drop),
                        3 => keep(core, &saves, &caller, &game, at).await.map(drop),
                        _ => set_kept(core, &saves, &caller, &game, true, at)
                            .await
                            .map(drop),
                    }
                });
                assert_eq!(answer, Err(want), "call {member}, a switch: {switches}");
            }
            assert_eq!(saves.calls().len(), 5, "each passed the gate");
        }
    }

    // ---- the records ----

    /// A value of the signature `sig`, whose text passes the rule of every string key.
    fn sample(sig: &str) -> Variant<'static> {
        match sig {
            "s" => "word".into(),
            "b" => true.into(),
            "u" => 7u32.into(),
            "t" => 7u64.into(),
            "x" => 7i64.into(),
            "aa{sv}" => Variant::from(vec![HashMap::from([("kind", Variant::from("save"))])]),
            other => panic!("no sample of {other}"),
        }
    }

    fn full(table: Table) -> SavesRecord {
        let entries: Vec<_> = table.iter().map(|(k, sig)| (*k, sample(sig))).collect();
        rec(&entries)
    }

    /// Every record: each key of its table comes through; a key the contract lacks, a path under it, and a key of
    /// another type do not.
    #[test]
    fn every_record_is_rebuilt_from_its_table() {
        for (name, table) in [
            ("SavedGame", GAME_KEYS),
            ("SavesApp", APP_KEYS),
            ("SavesSummary", SUMMARY_KEYS),
            ("SaveSlot", SLOT_KEYS),
            ("SaveVersion", VERSION_KEYS),
            ("VersionSlot", VERSION_SLOT_KEYS),
            ("SavesJob", JOB_KEYS),
        ] {
            let whole = full(table);
            assert_eq!(whole.len(), table.len(), "{name}");
            let mut more = full(table);
            more.extend(rec(&[
                ("folder", "/var/home/ruya-p1".into()),
                ("profile", "p1".into()),
            ]));
            assert_eq!(served(table, more), whole, "{name}: a key it lacks");
            for (key, sig) in table {
                let other = if *sig == "s" {
                    Variant::from(1u32)
                } else {
                    "/x".into()
                };
                let mut wrong = full(table);
                wrong.extend(rec(&[(*key, other)]));
                let got = served(table, wrong);
                assert!(
                    !got.contains_key(*key),
                    "{name}.{key}: another type is served"
                );
                assert_eq!(got.len(), table.len() - 1, "{name}.{key}");
            }
        }
    }

    /// No string of any record can carry a path but the two that show an app's words, and no key names one.
    #[test]
    fn a_path_and_a_broken_text_are_left_out() {
        let path = "/var/home/ruya-p1/saves";
        for table in [
            GAME_KEYS,
            APP_KEYS,
            SLOT_KEYS,
            VERSION_KEYS,
            VERSION_SLOT_KEYS,
            JOB_KEYS,
        ] {
            for (key, _) in table.iter().filter(|(_, sig)| *sig == "s") {
                assert!(!key.contains("path") && !key.contains("dir"), "{key}");
                // The words of a game may hold a slash; a label too.
                let words = matches!(*key, "title" | "progress" | APP_NAME | "app_version");
                let got = served(table, rec(&[(*key, path.into())]));
                assert_eq!(got.contains_key(*key), words, "{key}");
                for broken in ["two\nlines", "bell\u{7}", "\u{202e}turned"] {
                    let got = served(table, rec(&[(*key, broken.into())]));
                    assert!(got.is_empty(), "{key}: {broken:?}");
                }
            }
        }
        let long = |key: &str, n: usize| served(SLOT_KEYS, rec(&[(key, "x".repeat(n).into())]));
        assert_eq!(long("title", 80).len(), 1);
        assert_eq!(long("title", 81).len(), 0);
        assert_eq!(long("progress", 120).len(), 1);
        assert_eq!(long("progress", 121).len(), 0);
    }

    #[test]
    fn a_versions_slots_are_rebuilt_too() {
        let (t, apps) = setup(&[(1, SAVES, "1")]);
        let slot = HashMap::from([
            ("kind", Variant::from("save")),
            ("title", Variant::from("Two\nlines")),
            ("size", Variant::from(7u64)),
            ("file", Variant::from("/var/home/ruya-p1/x")),
        ]);
        let version = rec(&[("id", id(5).into()), ("slots", Variant::from(vec![slot]))]);
        let damaged = rec(&[("id", id(6).into()), ("damaged", true.into())]);
        let saves = Fake::of(vec![version, damaged]);
        let (caller, game) = (apps[0].caller(), id(1));
        let page = list_page(
            &t.core,
            &saves,
            &caller,
            ListOf::Versions(&game),
            (0, 10),
            t.now,
        );
        let page = block_on(page).expect("listed");
        let kept = HashMap::from([
            ("kind", Variant::from("save")),
            ("size", Variant::from(7u64)),
        ]);
        assert_eq!(
            page.records,
            [
                rec(&[("id", id(5).into()), ("slots", Variant::from(vec![kept]))]),
                rec(&[("id", id(6).into()), ("damaged", true.into())])
            ]
        );
        let sig = page.records[0]["slots"].value_signature();
        assert_eq!(*sig, Signature::try_from("aa{sv}").expect("a signature"));
    }

    /// Opening the app: one call of Saves1 and one of Library1 for 40 games of 40 apps, and a library that does
    /// not answer, does not know an app or gives an unfit name costs the name alone.
    #[test]
    fn forty_games_are_one_call_and_names_are_the_librarys() {
        let (t, apps) = setup(&[(1, SAVES, "1")]);
        let app = |n: u32| format!("org.example.A{n}");
        let game = |n: u32| rec(&[("id", id(n).into()), ("app", app(n).into())]);
        // What Saves1 says of a name is not taken.
        let row = |n: u32| rec(&[("app", app(n).into()), ("app_name", "Not mine".into())]);
        let saves = Fake {
            records: (0..40).map(game).collect(),
            apps: (0..40).map(row).collect(),
            ..Fake::default()
        };
        let ask = |names: &Names| {
            let c = apps[0].caller();
            let games = list_games(&t.core, &saves, names, &c, (0, 500), t.now);
            block_on(games).expect("listed")
        };
        let names = Names {
            names: Some(HashMap::from([
                (app(0), "Racer".to_owned()),
                (app(1), "Two\nlines".to_owned()),
                (app(2), "x".repeat(121)),
                ("org.example.Other".to_owned(), "Other".to_owned()),
            ])),
            ..Names::default()
        };
        let got = ask(&names);
        assert_eq!(saves.calls(), ["ListGames p1 0 500"]);
        let asked = names.calls.lock().expect("calls");
        assert_eq!(asked.iter().map(Vec::len).collect::<Vec<_>>(), [40]);
        assert_eq!((got.total, got.games.len(), got.apps.len()), (40, 40, 40));
        let named = |g: &Games| -> Vec<String> {
            let name = |a: &SavesRecord| a.get(APP_NAME)?.text().map(str::to_owned);
            g.apps.iter().filter_map(name).collect()
        };
        assert_eq!(named(&got), ["Racer"]);
        assert_eq!(got.summary, rec(&[("known", true.into())]));
        let silent = ask(&Names::default());
        assert_eq!((silent.games.len(), named(&silent).len()), (40, 0));
        // Without an app there is nothing to ask the library.
        let names = Names::default();
        let c = apps[0].caller();
        let empty = Fake::default();
        block_on(list_games(&t.core, &empty, &names, &c, (0, 0), t.now)).expect("listed");
        assert!(names.calls.lock().expect("calls").is_empty());
    }

    #[test]
    fn a_job_of_a_kind_the_door_does_not_serve_is_left_out() {
        let (t, apps) = setup(&[(1, SAVES, "1")]);
        let job = |n: u32, kind: &str| rec(&[("id", id(n).into()), ("kind", kind.into())]);
        let kinds = ["keep", "forget", "set-kept", "delete-version", "agent"];
        let saves = Fake::of((0..).zip(kinds).map(|(n, k)| job(n, k)).collect());
        let caller = apps[0].caller();
        let jobs = list_jobs(&t.core, &saves, &caller, t.now);
        let jobs = block_on(jobs).expect("listed");
        assert_eq!(
            jobs,
            [job(0, "keep"), job(2, "set-kept"), job(3, "delete-version")]
        );
    }

    // ---- the signals ----

    fn register(t: &T, a: &App) {
        let mut door = t.core.lock().expect("core");
        assert_eq!(
            lifecycle::register(&mut door, &a.caller(), t.now),
            Status::Ok
        );
    }

    fn games_changed(profile: &str, games: &[String]) -> Announced {
        Announced::GamesChanged {
            profile: profile.to_owned(),
            games: games.to_vec(),
        }
    }

    fn job_changed(profile: &str, state: &str, percent: u32) -> Announced {
        let job = rec(&[
            ("id", id(9).into()),
            ("kind", "keep".into()),
            ("state", state.into()),
            ("percent", percent.into()),
            ("run", "/run/x".into()),
        ]);
        let profile = profile.to_owned();
        Announced::JobChanged { profile, job }
    }

    fn job_sent(state: &str, percent: u32) -> Change {
        Change::Job(rec(&[
            ("id", id(9).into()),
            ("kind", "keep".into()),
            ("state", state.into()),
            ("percent", percent.into()),
        ]))
    }

    /// Only a registered instance that passes the gate when the signal is sent hears of its own profile.
    #[test]
    fn signals_go_to_the_registered_saves_app_of_their_profile_at_send_time() {
        let (t, apps) = setup(&[
            (1, SAVES, "1"),
            (1, SAVES, "2"),
            (1, MANAGER, "3"),
            (1, APP, "4"),
            (4, SAVES, "5"),
            (2, SAVES, "6"),
        ]);
        for a in [&apps[0], &apps[2], &apps[3]] {
            register(&t, a);
        }
        let mut f = Follower::default();
        let games = vec![id(1)];
        let mut hear = |profile: &str| -> Vec<String> {
            let sent = f.take(&t.core, games_changed(profile, &games), t.now);
            sent.map(|s| {
                assert_eq!(s.change, Change::Games(games.clone()));
                s.names
            })
            .unwrap_or_default()
        };
        assert_eq!(hear("p1"), [apps[0].name.clone()]);
        assert!(hear("p2").is_empty(), "another profile's saves");
        t.active("p2");
        register(&t, &apps[5]);
        assert!(hear("p1").is_empty(), "p1 is no longer signed in");
        assert_eq!(hear("p2"), [apps[5].name.clone()]);
        t.active("g1");
        register(&t, &apps[4]);
        assert!(hear("g1").is_empty(), "a temporary guest");
        t.active("p1");
        t.end_launch(1, SAVES, "1");
        assert!(hear("p1").is_empty(), "its launch ended");
    }

    #[test]
    fn too_many_games_or_a_bad_id_mean_read_everything_again() {
        let (t, apps) = setup(&[(1, SAVES, "1")]);
        register(&t, &apps[0]);
        let mut f = Follower::default();
        let mut sent = |games: &[String]| {
            let s = f.take(&t.core, games_changed("p1", games), t.now);
            s.expect("sent").change
        };
        let ids: Vec<String> = (0..501).map(id).collect();
        assert_eq!(sent(&ids[..500]), Change::Games(ids[..500].to_vec()));
        assert_eq!(sent(&ids), Change::Games(vec![]));
        let bad = [id(1), "/var/home/x".to_owned()];
        assert_eq!(sent(&bad), Change::Games(vec![]));
    }

    /// A job goes out rebuilt, at most once in the interval; what was held goes when it is due, to who may hear it
    /// then, and the final state at once.
    #[test]
    fn job_changes_are_paced_and_the_final_state_always_goes_out() {
        let (t, apps) = setup(&[(1, SAVES, "1"), (2, SAVES, "2")]);
        register(&t, &apps[0]);
        let mut f = Follower::default();
        let sent = |s: Option<Signal>| s.map(|s| s.change);
        let first = f.take(&t.core, job_changed("p1", "queued", 0), t.now);
        assert_eq!(sent(first), Some(job_sent("queued", 0)));
        for percent in [1, 2] {
            let held = f.take(&t.core, job_changed("p1", "running", percent), t.now);
            assert_eq!(held, None);
        }
        let due = f.next_due().expect("one is held");
        assert_eq!(due, t.now + JOB_INTERVAL);
        let out = f.due(&t.core, due);
        let out: Vec<Change> = out.into_iter().map(|s| s.change).collect();
        assert_eq!(out, [job_sent("running", 2)]);
        let last = f.take(&t.core, job_changed("p1", "finished", 100), due);
        assert_eq!(sent(last), Some(job_sent("finished", 100)));
        // Held for p1, due when p2 is signed in, whose own Saves app listens: it does not hear it.
        f.take(&t.core, job_changed("p1", "queued", 0), due);
        f.take(&t.core, job_changed("p1", "running", 1), due);
        t.active("p2");
        register(&t, &apps[1]);
        assert_eq!(f.next_due(), Some(due + JOB_INTERVAL), "one is held");
        assert_eq!(f.due(&t.core, due + JOB_INTERVAL), []);
    }

    /// A restart of Saves1: whoever is signed in reads everything again, and what was held of the old one is gone.
    #[test]
    fn a_restart_of_saves1_says_read_again() {
        let (t, apps) = setup(&[(1, SAVES, "1")]);
        register(&t, &apps[0]);
        let mut f = Follower::default();
        f.take(&t.core, job_changed("p1", "queued", 0), t.now);
        f.take(&t.core, job_changed("p1", "running", 1), t.now);
        let again = f.take(&t.core, Announced::Restarted, t.now);
        assert_eq!(
            again,
            Some(Signal {
                names: vec![apps[0].name.clone()],
                change: Change::Games(vec![])
            })
        );
        assert_eq!(f.next_due(), None);
    }
}
