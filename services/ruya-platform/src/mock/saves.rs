//! The mock's Saves1 for the saves door (RUY-2208): the saves of the scenario's profile, with one of
//! everything the Saves app must show: a game with a damaged slot, one the console could not date, a deleted
//! game, an app whose data is one block, an app that runs, an app with no room left, an app that is gone, a version
//! a newer console made and one whose record cannot be read. Keep and SetKept change it, as
//! jobs that end at once. What passes or is rare is switched on and off ([`STATES`]). Every other profile has nothing.

use std::collections::{BTreeSet, HashMap};
use std::sync::atomic::Ordering;
use std::sync::{Mutex, MutexGuard};

use zbus::{OwnedVariant, Variant};

use super::MockLibrary;
use crate::saves::{Games, Page, Saves, SavesRecord, SavesStatus};
use crate::saves_manage::{Announced, AppNames};
use crate::Status;

/// The app with two games, and its name in the library.
pub const RACER_APP: &str = "org.example.Racer";
/// The app that runs: Keep of its game is `running`.
pub const EMULATOR_APP: &str = "org.example.Emulator";
/// The app whose data is one block, with no room for another version and one that cannot be read.
pub const BLOCK_APP: &str = "org.example.Block";
/// The app that was removed: the library does not know its name.
pub const GONE_APP: &str = "org.example.Gone";
/// The library's names of the apps.
const NAMES: &[(&str, &str)] = &[
    (RACER_APP, "Turbo Racer"),
    (EMULATOR_APP, "Pocket Emulator"),
    (BLOCK_APP, "Block Town"),
];

/// A game of [`RACER_APP`] with three saves (one damaged) and versions.
pub const RACER: &str = "5a000000000000000000000000000001";
/// A game of [`EMULATOR_APP`].
pub const QUEST: &str = "5a000000000000000000000000000002";
/// The whole data of [`BLOCK_APP`].
pub const BLOCK: &str = "5a000000000000000000000000000003";
/// A game of [`RACER_APP`] whose saves the player deleted.
pub const DELETED: &str = "5a000000000000000000000000000004";
/// A game of [`GONE_APP`], of which only a version is left.
pub const GONE: &str = "5a000000000000000000000000000005";

/// The newest version of [`RACER`], of its last run.
pub const RACER_PLAYED: &str = "5b000000000000000000000000000001";
/// A version of [`RACER`] the player keeps.
pub const RACER_KEPT: &str = "5b000000000000000000000000000002";
/// A version of [`RACER`] a newer console made.
pub const RACER_NEWER: &str = "5b000000000000000000000000000003";
/// The version of [`BLOCK_APP`] whose record cannot be read.
pub const DAMAGED: &str = "5b000000000000000000000000000006";

/// Saves1 has just started and was not told yet who is signed in: `no-profile` to every call.
const STARTING: &str = "starting";
/// The saves were not read yet since the sign-in, and are being read: there is no game.
const LISTING: &str = "listing";
/// They could not be read, and nothing reads them now: there is no game either.
const UNREAD: &str = "unread";
/// The disk is nearly full.
const LOW_DISK: &str = "low-disk";
/// A restore or delete of [`RACER_APP`] was cut off: Keep and SetKept of it are `interrupted`.
const INTERRUPTED: &str = "interrupted";
/// Not all versions of [`RACER_APP`] could be read: a job of it fails with `too-many`.
const VERSIONS_UNKNOWN: &str = "versions-unknown";
/// The versions of [`RACER_APP`] have too many slots to be told.
const SLOTS_NOT_LISTED: &str = "slots-not-listed";
/// What [`MockSaves::set_state`] switches; everything is off at the start.
const STATES: [&str; 7] = [
    STARTING,
    LISTING,
    UNREAD,
    LOW_DISK,
    INTERRUPTED,
    VERSIONS_UNKNOWN,
    SLOTS_NOT_LISTED,
];

/// When the mock's newest save was made (Unix seconds); what is made later counts on from here.
const NOW: i64 = 1_790_000_000;
const DAY: i64 = 86_400;
/// What the versions may take together.
const LIMIT: u64 = 2 << 30;

/// A slot of a game, now or in a version.
#[derive(Clone, Default)]
struct Slot {
    kind: &'static str,
    slot: &'static str,
    title: &'static str,
    progress: &'static str,
    saved_at: u64,
    size: u64,
    play_seconds: u64,
    auto: bool,
    damaged: bool,
}

struct Game {
    id: &'static str,
    app: &'static str,
    title: &'static str,
    system: &'static str,
    block: bool,
    slots: Vec<Slot>,
    /// What it takes and when it changed: its slots' sizes and newest time, but for a block.
    bytes: u64,
    changed: i64,
}

#[derive(Clone, Default)]
struct Version {
    id: String,
    /// "" of a damaged one: nobody knows.
    game: &'static str,
    app: &'static str,
    /// "" when damaged or newer.
    reason: &'static str,
    time: i64,
    kept: bool,
    bytes: u64,
    newer: bool,
    slots: Vec<Slot>,
}

impl Version {
    fn damaged(&self) -> bool {
        self.game.is_empty()
    }
    /// Whether the console never clears it by itself.
    fn stays(&self) -> bool {
        self.kept || self.newer || self.damaged()
    }
}

#[derive(Default)]
struct State {
    games: Vec<Game>,
    /// Newest first.
    versions: Vec<Version>,
    jobs: Vec<SavesRecord>,
    /// How many versions and jobs were made since the start.
    made: u32,
    /// Those of [`STATES`] that are on.
    on: BTreeSet<&'static str>,
}

/// The mock's Saves1 (module doc).
pub struct MockSaves {
    profile: String,
    state: Mutex<State>,
    announce: async_channel::Sender<Announced>,
    announced: async_channel::Receiver<Announced>,
}

fn record(entries: Vec<(&str, Variant<'_>)>) -> SavesRecord {
    let owned = |(key, value): (&str, Variant<'_>)| {
        OwnedVariant::try_from(value)
            .ok()
            .map(|v| (key.to_owned(), v))
    };
    entries.into_iter().filter_map(owned).collect()
}

/// The keys of `texts` that say something.
fn said<'a>(texts: &[(&'static str, &'a str)]) -> Vec<(&'static str, Variant<'a>)> {
    let some = texts.iter().filter(|(_, text)| !text.is_empty());
    some.map(|(key, text)| (*key, Variant::from(*text)))
        .collect()
}

fn save(slot: &'static str, progress: &'static str, days_ago: i64, hours: u64) -> Slot {
    Slot {
        kind: "save",
        slot,
        title: "Turbo Racer",
        progress,
        saved_at: (NOW - days_ago * DAY) as u64,
        size: 24_000,
        play_seconds: hours * 3600,
        ..Slot::default()
    }
}

/// What the mock starts with.
fn start() -> State {
    let racer = vec![
        save("slot1", "Cup 3 of 8", 0, 9),
        Slot {
            auto: true,
            ..save("autosave", "Cup 3, race 2", 0, 9)
        },
        Slot {
            damaged: true,
            ..save("slot2", "", 3, 0)
        },
        Slot {
            kind: "state",
            size: 900_000,
            ..save("quick", "Race 2, lap 1", 1, 8)
        },
    ];
    let quest = vec![Slot {
        title: "Moon Quest",
        size: 8_192,
        ..save("battery", "", 2, 0)
    }];
    let game = |id, app, title, slots: Vec<Slot>, changed| Game {
        id,
        app,
        title,
        system: "",
        block: false,
        bytes: slots.iter().map(|s| s.size).sum(),
        slots,
        changed,
    };
    let version = |id: &str, game, app, reason, days: i64, slots: Vec<Slot>| Version {
        id: id.to_owned(),
        game,
        app,
        reason,
        time: NOW - days * DAY,
        bytes: slots.iter().map(|s| s.size).sum(),
        slots,
        ..Version::default()
    };
    let older = vec![save("slot1", "Cup 2 of 8", 9, 5)];
    State {
        games: vec![
            game(RACER, RACER_APP, "Turbo Racer", racer.clone(), NOW),
            Game {
                system: "snes",
                ..game(QUEST, EMULATOR_APP, "Moon Quest", quest, NOW - 2 * DAY)
            },
            Game {
                block: true,
                bytes: 700 << 20,
                ..game(BLOCK, BLOCK_APP, "Block Town", vec![], NOW - 4 * DAY)
            },
            game(
                DELETED,
                RACER_APP,
                "Turbo Racer Demo",
                vec![],
                NOW - 5 * DAY,
            ),
            game(GONE, GONE_APP, "Old Friend", vec![], NOW - 90 * DAY),
        ],
        versions: vec![
            version(
                RACER_PLAYED,
                RACER,
                RACER_APP,
                "played",
                0,
                vec![racer[0].clone()],
            ),
            Version {
                bytes: 700 << 20,
                ..version(DAMAGED, "", BLOCK_APP, "", 4, vec![])
            },
            Version {
                bytes: 690 << 20,
                ..version(
                    "5b000000000000000000000000000007",
                    BLOCK,
                    BLOCK_APP,
                    "crashed",
                    4,
                    vec![],
                )
            },
            version(
                "5b000000000000000000000000000004",
                DELETED,
                RACER_APP,
                "deleted",
                5,
                older.clone(),
            ),
            Version {
                kept: true,
                ..version(RACER_KEPT, RACER, RACER_APP, "kept", 9, older)
            },
            Version {
                newer: true,
                bytes: 24_000,
                ..version(RACER_NEWER, RACER, RACER_APP, "", 20, vec![])
            },
            version(
                "5b000000000000000000000000000005",
                GONE,
                GONE_APP,
                "played",
                90,
                vec![Slot {
                    title: "Old Friend",
                    ..save("main", "The end", 90, 40)
                }],
            ),
        ],
        ..State::default()
    }
}

fn runs(app: &str) -> bool {
    app == EMULATOR_APP
}

fn installed(app: &str) -> bool {
    app != GONE_APP
}

impl State {
    /// Whether `state` is on for `app`; those of an app are [`RACER_APP`]'s.
    fn is(&self, state: &str, app: &str) -> bool {
        app == RACER_APP && self.on.contains(state)
    }

    fn game_record(&self, g: &Game) -> SavesRecord {
        let of = self.versions.iter().filter(|v| v.game == g.id);
        let (versions, bytes) = of.clone().fold((0u32, 0), |(n, b), v| (n + 1, b + v.bytes));
        let count = |kind| g.slots.iter().filter(|s| s.kind == kind).count() as u32;
        let deleted = of.clone().next().filter(|v| v.reason == "deleted");
        let mut keys = said(&[("title", g.title), ("system", g.system)]);
        keys.extend([
            ("id", g.id.into()),
            ("app", g.app.into()),
            ("block", g.block.into()),
            ("saves", count("save").into()),
            ("states", count("state").into()),
            ("bytes", g.bytes.into()),
            ("changed", g.changed.into()),
            ("versions", versions.into()),
            ("versions_bytes", bytes.into()),
            ("deleted", deleted.is_some().into()),
            ("running", runs(g.app).into()),
            ("installed", installed(g.app).into()),
            ("too_large", false.into()),
            ("unreadable", false.into()),
            ("states_left_out", false.into()),
        ]);
        keys.extend(deleted.map(|v| ("deleted_until", (v.time + 30 * DAY).into())));
        record(keys)
    }

    fn app_record(&self, app: &str) -> SavesRecord {
        let of = self.versions.iter().filter(|v| v.app == app);
        let whole = of.clone().filter(|v| !v.damaged());
        record(vec![
            ("app", app.into()),
            ("bytes", whole.clone().map(|v| v.bytes).sum::<u64>().into()),
            (
                "stays",
                whole
                    .filter(|v| v.stays())
                    .map(|v| v.bytes)
                    .sum::<u64>()
                    .into(),
            ),
            ("full", (app == BLOCK_APP).into()),
            (
                "damaged",
                (of.filter(|v| v.damaged()).count() as u32).into(),
            ),
            ("interrupted", self.is(INTERRUPTED, app).into()),
            ("left_out", false.into()),
            ("versions_unknown", self.is(VERSIONS_UNKNOWN, app).into()),
            ("running", runs(app).into()),
            ("installed", installed(app).into()),
        ])
    }

    fn list(&self) -> Games {
        let mut apps: Vec<&str> = self.games.iter().map(|g| g.app).collect();
        apps.sort_unstable();
        apps.dedup();
        let whole = self.versions.iter().filter(|v| !v.damaged());
        let bytes = whole.map(|v| v.bytes).sum::<u64>();
        if !self.known() {
            return Games {
                summary: self.summary(0),
                ..Games::default()
            };
        }
        Games {
            total: self.games.len() as u32,
            games: self.games.iter().map(|g| self.game_record(g)).collect(),
            apps: apps.into_iter().map(|app| self.app_record(app)).collect(),
            summary: self.summary(bytes),
        }
    }

    /// The saves were read.
    fn known(&self) -> bool {
        !self.on.contains(LISTING) && !self.on.contains(UNREAD)
    }

    /// The summary of versions that take `bytes`.
    fn summary(&self, bytes: u64) -> SavesRecord {
        let known = self.known();
        let mut keys = vec![
            ("known", Variant::from(known)),
            ("listing", self.on.contains(LISTING).into()),
            ("bytes", bytes.into()),
            ("low_disk", self.on.contains(LOW_DISK).into()),
            ("left_out", false.into()),
        ];
        if known {
            keys.push(("limit", LIMIT.into()));
        }
        record(keys)
    }

    /// The records of the versions `of`.
    fn version_records(&self, of: impl Fn(&Version) -> bool) -> Vec<SavesRecord> {
        let of = self.versions.iter().filter(|v| of(v));
        let record = |v: &Version| version_record(v, self.is(SLOTS_NOT_LISTED, v.app));
        of.map(record).collect()
    }

    /// A job of `kind` about `version` of `game`, at its place in time.
    fn job(&mut self, kind: &str, game: &str, app: &str, version: &str) -> Job {
        self.made += 1;
        let title = self.games.iter().find(|g| g.id == game);
        Job {
            id: format!("job-{}", self.made),
            kind: kind.to_owned(),
            app: app.to_owned(),
            title: title.map_or("", |g| g.title),
            game: game.to_owned(),
            version: version.to_owned(),
            at: NOW + i64::from(self.made),
        }
    }
}

/// A job, from which its record at each state is made.
struct Job {
    id: String,
    kind: String,
    app: String,
    title: &'static str,
    game: String,
    version: String,
    at: i64,
}

impl Job {
    /// Its record while it waits (`None`), or as it ended: "" for well, else why not.
    fn record(&self, ended: Option<&str>) -> SavesRecord {
        let (state, status) = match ended {
            None => ("queued", ""),
            Some("") => ("finished", "ok"),
            Some(_) => ("finished", "failed"),
        };
        let time = if ended.is_some() { self.at } else { 0 };
        let mut keys = said(&[("game", &self.game)]);
        // A new version has its id once it is made.
        if ended == Some("") || (self.kind != "keep" && !self.version.is_empty()) {
            keys.push(("version", self.version.as_str().into()));
        }
        keys.extend([
            ("id", self.id.as_str().into()),
            ("kind", self.kind.as_str().into()),
            ("app", self.app.as_str().into()),
            ("title", self.title.into()),
            ("state", state.into()),
            ("status", status.into()),
            ("reason", ended.unwrap_or_default().into()),
            (
                "percent",
                (if ended == Some("") { 100u32 } else { 0 }).into(),
            ),
            ("position", u32::from(ended.is_none()).into()),
            ("started", time.into()),
            ("finished", time.into()),
        ]);
        record(keys)
    }
}

/// What a slot says, now or in a version.
fn slot_words(s: &Slot) -> Vec<(&'static str, Variant<'static>)> {
    let mut keys = said(&[("title", s.title), ("progress", s.progress)]);
    keys.extend([
        ("saved_at", s.saved_at.into()),
        ("size", s.size.into()),
        ("play_seconds", s.play_seconds.into()),
        ("auto", s.auto.into()),
    ]);
    keys
}

fn slot_record(s: &Slot) -> SavesRecord {
    let mut keys: Vec<(&str, Variant<'_>)> = vec![
        ("kind", s.kind.into()),
        ("slot", s.slot.into()),
        ("damaged", s.damaged.into()),
        ("newer", false.into()),
        ("picture", false.into()),
    ];
    if !s.damaged {
        keys.extend(slot_words(s));
    }
    record(keys)
}

/// `v`'s record; `bare`: its slots are not told.
fn version_record(v: &Version, bare: bool) -> SavesRecord {
    let known = !v.damaged() && !v.newer;
    let bytes = if v.damaged() { 0 } else { v.bytes };
    let mut keys = said(&[("reason", v.reason)]);
    keys.extend([
        ("id", Variant::from(v.id.as_str())),
        ("damaged", v.damaged().into()),
        ("newer", v.newer.into()),
        ("kept", v.kept.into()),
        ("all", (v.reason == "deleted").into()),
        ("bytes", bytes.into()),
        ("states_left_out", false.into()),
        ("slots_left_out", 0u32.into()),
        ("slots_not_listed", (bare && !v.slots.is_empty()).into()),
    ]);
    if !v.damaged() {
        keys.push(("time", v.time.into()));
    }
    if known {
        keys.push(("app_version", "1.4.2".into()));
    }
    let slot = |s: &Slot| -> HashMap<&str, Variant<'_>> {
        let more = [
            ("kind", s.kind.into()),
            ("slot", s.slot.into()),
            ("previous", false.into()),
        ];
        slot_words(s).into_iter().chain(more).collect()
    };
    let told = v.slots.iter().filter(|_| known && !bare);
    keys.push(("slots", told.map(slot).collect::<Vec<_>>().into()));
    record(keys)
}

/// The page of `all` the call asked for.
fn page(all: Vec<SavesRecord>, offset: u32, limit: u32) -> Page {
    let total = all.len() as u32;
    let records = all.into_iter().skip(offset as usize);
    Page {
        total,
        records: records.take(limit as usize).collect(),
    }
}

impl MockSaves {
    /// The saves of `profile`, the scenario's.
    pub fn new(profile: &str) -> MockSaves {
        let (announce, announced) = async_channel::unbounded();
        MockSaves {
            profile: profile.to_owned(),
            state: Mutex::new(start()),
            announce,
            announced,
        }
    }

    /// What this Saves1 announces, for the door's follower (`saves_manage_dbus::follow_saves`).
    pub fn announced(&self) -> async_channel::Receiver<Announced> {
        self.announced.clone()
    }

    fn tell(&self, announced: Announced) {
        // Unbounded, and the receiver lives as long as `self`: it cannot fail.
        let _ = self.announce.try_send(announced);
    }

    /// Saves1's name gets a new owner (its state stays).
    pub fn restart(&self) {
        eprintln!("ruya-platform-mock: Saves1 has a new owner");
        self.tell(Announced::Restarted);
    }

    /// Switches `state`, one of [`STATES`], on or off. A change is told as "read everything again".
    pub fn set_state(&self, state: &str, on: bool) -> Status {
        let Some(state) = STATES.into_iter().find(|s| *s == state) else {
            return Status::InvalidArgument;
        };
        let Ok(mut now) = self.state.lock() else {
            return Status::Failed;
        };
        let changed = match on {
            true => now.on.insert(state),
            false => now.on.remove(state),
        };
        drop(now);
        if changed {
            let (profile, games) = (self.profile.clone(), Vec::new());
            self.tell(Announced::GamesChanged { profile, games });
        }
        Status::Ok
    }

    /// The state, for the profile that has saves; another one has none.
    fn of(&self, profile: &str) -> Result<Option<MutexGuard<'_, State>>, SavesStatus> {
        let state = self.state.lock().map_err(|_| SavesStatus::Failed)?;
        if state.on.contains(STARTING) {
            return Err(SavesStatus::NoProfile);
        }
        Ok((profile == self.profile).then_some(state))
    }

    /// As [`Self::of`], of a game or a version, which a profile without saves has not, nor one whose saves were not
    /// read yet.
    fn having(&self, profile: &str) -> Result<MutexGuard<'_, State>, SavesStatus> {
        let state = self.of(profile)?.filter(|s| s.known());
        state.ok_or(SavesStatus::NotFound)
    }

    /// The job waited and ended (`why` "" for well); its id.
    fn ran(&self, state: &mut State, job: Job, why: &str) -> String {
        let profile = &self.profile;
        let ended = || job.record(Some(why));
        for job in [job.record(None), ended()] {
            let profile = profile.clone();
            self.tell(Announced::JobChanged { profile, job });
        }
        state.jobs.push(ended());
        if why.is_empty() {
            let games = vec![job.game.clone()];
            let profile = profile.clone();
            self.tell(Announced::GamesChanged { profile, games });
        }
        job.id
    }
}

impl Saves for MockSaves {
    async fn list_games(
        &self,
        profile: &str,
        offset: u32,
        limit: u32,
    ) -> Result<Games, SavesStatus> {
        let state = self.of(profile)?;
        let all = state.map_or_else(|| State::default().list(), |state| state.list());
        let Page { total, records } = page(all.games, offset, limit);
        Ok(Games {
            total,
            games: records,
            ..all
        })
    }

    async fn list_slots(
        &self,
        profile: &str,
        game: &str,
        offset: u32,
        limit: u32,
    ) -> Result<Page, SavesStatus> {
        let state = self.having(profile)?;
        let game = state.games.iter().find(|g| g.id == game);
        let slots = &game.ok_or(SavesStatus::NotFound)?.slots;
        Ok(page(slots.iter().map(slot_record).collect(), offset, limit))
    }

    async fn list_versions(
        &self,
        profile: &str,
        game: &str,
        offset: u32,
        limit: u32,
    ) -> Result<Page, SavesStatus> {
        let state = self.having(profile)?;
        if !state.games.iter().any(|g| g.id == game) {
            return Err(SavesStatus::NotFound);
        }
        let of = state.version_records(|v| v.game == game);
        Ok(page(of, offset, limit))
    }

    async fn list_damaged(
        &self,
        profile: &str,
        app: &str,
        offset: u32,
        limit: u32,
    ) -> Result<Page, SavesStatus> {
        let state = self.having(profile)?;
        if !state.games.iter().any(|g| g.app == app) {
            return Err(SavesStatus::NotFound);
        }
        let of = state.version_records(|v| v.app == app && v.damaged());
        Ok(page(of, offset, limit))
    }

    async fn list_jobs(&self, profile: &str) -> Result<Vec<SavesRecord>, SavesStatus> {
        let state = self.of(profile)?;
        Ok(state.map_or_else(Vec::new, |s| {
            s.jobs.iter().map(crate::record::copy_of).collect()
        }))
    }

    async fn keep(&self, profile: &str, game: &str) -> Result<String, SavesStatus> {
        let mut state = self.having(profile)?;
        let found = state.games.iter().find(|g| g.id == game);
        let g = found.ok_or(SavesStatus::NotFound)?;
        if runs(g.app) {
            return Err(SavesStatus::Running);
        }
        let (game, app) = (g.id, g.app);
        if state.is(INTERRUPTED, app) {
            return Err(SavesStatus::Interrupted);
        }
        let bytes = g.bytes;
        let slots: Vec<Slot> = g.slots.iter().filter(|s| !s.damaged).cloned().collect();
        let mut version = format!("5c{:030x}", state.made + 1);
        let why = match app {
            _ if state.is(VERSIONS_UNKNOWN, app) => "too-many",
            BLOCK_APP => "no-space",
            _ => "",
        };
        if why.is_empty() {
            let newest = state.versions.iter_mut().find(|v| v.game == game);
            match newest.filter(|v| bytes == 0 || v.reason == "kept") {
                // Nothing changed since its newest version: that one is kept.
                Some(same) => {
                    same.kept = true;
                    version = same.id.clone();
                }
                None => {
                    let made = Version {
                        id: version.clone(),
                        game,
                        app,
                        reason: "kept",
                        time: NOW + i64::from(state.made + 1),
                        kept: true,
                        bytes,
                        newer: false,
                        slots,
                    };
                    state.versions.insert(0, made);
                }
            }
        }
        let job = state.job("keep", game, app, &version);
        Ok(self.ran(&mut state, job, why))
    }

    async fn set_kept(
        &self,
        profile: &str,
        version: &str,
        kept: bool,
    ) -> Result<String, SavesStatus> {
        let mut state = self.having(profile)?;
        let found = state.versions.iter().position(|v| v.id == version);
        let at = found.ok_or(SavesStatus::NotFound)?;
        let app = state.versions[at].app;
        if state.is(INTERRUPTED, app) {
            return Err(SavesStatus::Interrupted);
        }
        let unknown = state.is(VERSIONS_UNKNOWN, app);
        let v = &mut state.versions[at];
        let why = match (unknown, v.newer, v.damaged()) {
            (true, _, _) => "too-many",
            (_, true, _) => "unsupported",
            (_, _, true) => "damaged",
            _ => {
                v.kept = kept;
                ""
            }
        };
        let game = v.game;
        let job = state.job("set-kept", game, app, version);
        Ok(self.ran(&mut state, job, why))
    }
}

impl AppNames for MockLibrary {
    async fn app_names(&self, apps: &[String]) -> Option<HashMap<String, String>> {
        if self.stopped.load(Ordering::Relaxed) {
            return None;
        }
        let known = NAMES
            .iter()
            .filter(|(app, _)| apps.iter().any(|a| a == app));
        Some(
            known
                .map(|(app, name)| ((*app).to_owned(), (*name).to_owned()))
                .collect(),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::record::{served_record, RecordValue, Table};
    use crate::saves_manage as door;
    use futures_lite::future::block_on;

    fn text(r: &SavesRecord, key: &str) -> String {
        let value = r.get(key).and_then(RecordValue::text);
        value.unwrap_or_default().to_owned()
    }

    /// `r` comes through the door's `table` whole and has each key of it but `absent`.
    fn assert_whole(table: Table, r: &SavesRecord, absent: &[&str]) {
        let served: SavesRecord = served_record(table, crate::record::copy_of(r));
        assert_eq!(&served, r, "a key or a type the door does not serve");
        for (key, _) in table {
            assert_eq!(
                r.contains_key(*key),
                !absent.contains(key),
                "{key} of {r:?}"
            );
        }
    }

    fn flag(r: &SavesRecord, key: &str) -> bool {
        bool::try_from(&*r[key]).expect("a boolean")
    }

    /// How many slots a version's record tells.
    fn slots_of(r: &SavesRecord) -> usize {
        let slots = r["slots"].try_clone().expect("no fd");
        let slots = Vec::<HashMap<String, OwnedVariant>>::try_from(slots);
        slots.expect("a list of records").len()
    }

    #[test]
    fn the_records_are_the_contracts() {
        let m = MockSaves::new("p1");
        let all = block_on(m.list_games("p1", 0, 500)).expect("listed");
        let ids: Vec<String> = all.games.iter().map(|g| text(g, "id")).collect();
        assert_eq!(ids, [RACER, QUEST, BLOCK, DELETED, GONE]);
        assert_whole(door::GAME_KEYS, &all.games[0], &["system", "deleted_until"]);
        assert_whole(door::GAME_KEYS, &all.games[1], &["deleted_until"]);
        assert_whole(door::GAME_KEYS, &all.games[3], &["system"]);
        for app in &all.apps {
            assert_whole(door::APP_KEYS, app, &["app_name"]);
        }
        assert_whole(door::SUMMARY_KEYS, &all.summary, &[]);
        let slots = block_on(m.list_slots("p1", RACER, 0, 500)).expect("listed");
        assert_whole(door::SLOT_KEYS, &slots.records[0], &[]);
        let unknown = [
            "title",
            "progress",
            "saved_at",
            "size",
            "play_seconds",
            "auto",
        ];
        assert_whole(door::SLOT_KEYS, &slots.records[2], &unknown);
        let versions = block_on(m.list_versions("p1", RACER, 0, 500)).expect("listed");
        assert_whole(door::VERSION_KEYS, &versions.records[0], &[]);
        let unknown = ["reason", "app_version"];
        assert_whole(door::VERSION_KEYS, &versions.records[2], &unknown);
        assert_eq!(slots_of(&versions.records[2]), 0);
        let damaged = block_on(m.list_damaged("p1", BLOCK_APP, 0, 500)).expect("listed");
        assert_eq!(text(&damaged.records[0], "id"), DAMAGED);
        let unknown = ["reason", "time", "app_version"];
        assert_whole(door::VERSION_KEYS, &damaged.records[0], &unknown);
        let page = block_on(m.list_games("p1", 1, 2)).expect("listed");
        assert_eq!((page.total, page.games.len(), page.apps.len()), (5, 2, 4));
        let other = block_on(m.list_games("p2", 0, 500)).expect("listed");
        assert_eq!((other.total, other.apps.len()), (0, 0));
    }

    /// Keep makes a kept version, its job tells it, and SetKept undoes it; an app that runs or has no room says so.
    #[test]
    fn keep_and_set_kept_are_jobs_that_change_the_list() {
        let m = MockSaves::new("p1");
        let heard = m.announced();
        let job = block_on(m.keep("p1", RACER)).expect("a job");
        let versions = || block_on(m.list_versions("p1", RACER, 0, 500)).expect("listed");
        let made = text(&versions().records[0], "id");
        assert_eq!(versions().total, 4);
        let jobs = block_on(m.list_jobs("p1")).expect("listed");
        assert_eq!(
            (text(&jobs[0], "id"), text(&jobs[0], "version")),
            (job, made.clone())
        );
        assert_whole(door::JOB_KEYS, &jobs[0], &[]);
        let mut told = Vec::new();
        while let Ok(a) = heard.try_recv() {
            told.push(match a {
                Announced::JobChanged { job, .. } => text(&job, "state"),
                Announced::GamesChanged { games, .. } => games.concat(),
                Announced::Restarted => "restarted".into(),
            });
        }
        assert_eq!(told, ["queued", "finished", RACER]);
        // Again with nothing new: the same version.
        block_on(m.keep("p1", RACER)).expect("a job");
        assert_eq!(versions().total, 4);
        block_on(m.set_kept("p1", &made, false)).expect("a job");
        assert!(!flag(&versions().records[0], "kept"));
        assert_eq!(block_on(m.keep("p1", QUEST)), Err(SavesStatus::Running));
        assert_eq!(block_on(m.keep("p2", RACER)), Err(SavesStatus::NotFound));
        let last = |m: &MockSaves| {
            let jobs = block_on(m.list_jobs("p1")).expect("listed");
            text(jobs.last().expect("a job"), "reason")
        };
        block_on(m.keep("p1", BLOCK)).expect("a job");
        assert_eq!(last(&m), "no-space");
        block_on(m.set_kept("p1", RACER_NEWER, true)).expect("a job");
        assert_eq!(last(&m), "unsupported");
        block_on(m.set_kept("p1", DAMAGED, true)).expect("a job");
        assert_eq!(last(&m), "damaged");
    }

    /// Each state shows where the contract says, is told as "read everything again" and leaves nothing behind.
    #[test]
    fn the_states_show_and_go() {
        let m = MockSaves::new("p1");
        let heard = m.announced();
        let games = || block_on(m.list_games("p1", 0, 500));
        let racer = |key: &str| {
            let apps = games().expect("listed").apps;
            let app = apps.iter().find(|a| text(a, "app") == RACER_APP);
            flag(app.expect("the app"), key)
        };
        let summary = |key: &str| flag(&games().expect("listed").summary, key);
        let versions = || block_on(m.list_versions("p1", RACER, 0, 500)).expect("listed");
        let keep = || block_on(m.keep("p1", RACER));
        let let_go = || block_on(m.set_kept("p1", RACER_KEPT, false));
        let switch = |state: &str, on: bool| {
            assert_eq!(m.set_state(state, on), Status::Ok);
            assert_eq!(m.set_state(state, on), Status::Ok, "again");
            match heard.try_recv() {
                Ok(Announced::GamesChanged { games, .. }) => assert!(games.is_empty()),
                other => panic!("{state} {on}: {other:?}"),
            }
            assert!(heard.is_empty(), "{state} {on}: told once");
        };
        let before = games().expect("listed");

        switch(STARTING, true);
        assert_eq!(games(), Err(SavesStatus::NoProfile));
        assert_eq!(keep(), Err(SavesStatus::NoProfile));
        switch(STARTING, false);

        for (state, listing) in [(LISTING, true), (UNREAD, false)] {
            switch(state, true);
            let all = games().expect("listed");
            assert_eq!((all.total, all.games.len(), all.apps.len()), (0, 0, 0));
            assert_whole(door::SUMMARY_KEYS, &all.summary, &["limit"]);
            assert_eq!((summary("known"), summary("listing")), (false, listing));
            assert_eq!(keep(), Err(SavesStatus::NotFound));
            switch(state, false);
        }

        switch(LOW_DISK, true);
        assert!(summary("low_disk") && summary("known"));
        switch(LOW_DISK, false);

        switch(INTERRUPTED, true);
        assert!(racer("interrupted"));
        assert_eq!(keep(), Err(SavesStatus::Interrupted));
        assert_eq!(let_go(), Err(SavesStatus::Interrupted));
        switch(INTERRUPTED, false);

        switch(SLOTS_NOT_LISTED, true);
        let told = versions().records;
        assert_eq!(
            (slots_of(&told[0]), flag(&told[0], "slots_not_listed")),
            (0, true)
        );
        assert!(
            !flag(&told[2], "slots_not_listed"),
            "nobody knows its slots"
        );
        switch(SLOTS_NOT_LISTED, false);
        assert_eq!(slots_of(&versions().records[0]), 1);

        switch(VERSIONS_UNKNOWN, true);
        assert!(racer("versions_unknown"));
        for job in [keep(), let_go()] {
            job.expect("a job");
            let jobs = block_on(m.list_jobs("p1")).expect("listed");
            assert_eq!(text(jobs.last().expect("a job"), "reason"), "too-many");
        }
        while heard.try_recv().is_ok() {}
        switch(VERSIONS_UNKNOWN, false);

        assert_eq!(games().expect("listed"), before);
        assert_eq!(m.set_state("nonsense", true), Status::InvalidArgument);
    }
}
