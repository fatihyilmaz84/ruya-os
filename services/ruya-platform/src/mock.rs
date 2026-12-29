//! The developer mock's world (RUY-158): `ruya-platform-mock` serves the service's own objects
//! (`dbus.rs`, `roms_dbus.rs`: Lifecycle, Manage and Roms over this crate's core) on the session
//! bus, and only who a caller is comes from a scenario file instead of a sandbox, and the ROM
//! collection from [`MockGameData`] instead of GameData1. [`ScenarioProcfs`] and
//! [`ScenarioUsers`] implement the recipe's reads (`identity.rs`), so every rule (statuses, the
//! buckets, the eight connections, SaveDone's states, the permissions) is the service's code, run
//! unchanged; the scenario's `entries` are the ROM collection ([`MockGameData`]) and the systems
//! are the image's `systems.toml` ([`image_systems`]). A process says which scenario app it is
//! with `RUYA_MOCK_APP=<name>` in its environment (none: the scenario's `default_app`); a name the
//! scenario lacks is an unsandboxed caller (`not-an-app`). On a bus that passes no pidfd of the caller
//! (Ubuntu 24.04's dbus-daemon) the mock opens one itself from the caller's pid
//! ([`Processes::open_pidfd`]), which the service never does. Every caller is the scenario's `profile` (the session bus has one user).
//! An app is one instance until it ends (`Fire` "ended"); its next run is a new instance
//! ([`Instances`]).
//! [`MockIface`] is the control interface, `api/dbus/org.ruyaos.Platform1Mock.xml`.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use async_executor::Executor;
use zbus::{OwnedVariant, Variant};

use ruya_flatpak::maker::{Apps, Build};
use ruya_flatpak::scope::{instance_scope, valid_instance_id};
use ruya_flatpak::valid_app_id;
use ruya_ids::{
    plain_text, user_of, valid_entry_id, valid_profile_id, valid_system_id, ArtRole,
    MemberOrderError, MAX_ENTRY_MEMBERS,
};
use ruya_looks::Looks;
use ruya_systems::Systems;
use serde::{Deserialize, Serialize};
use zbus::{interface, Connection};

use std::sync::Mutex;
use zbus::message::Header;
use zbus::object_server::SignalEmitter;

use crate::builds::AppList;
use crate::dbus::{self as door_dbus, notify_lifecycle, Checks, ManageIface, Shared};
use crate::door::{arg, with, Directory, Manager};
use crate::gamedata::{
    Actor, Cover, Entry, Filter, Fix, GameData, GameDataManage, GameDataStatus, ManageFilter,
    Setting, SystemCount,
};
use crate::identity::{FileError, OpenedPidfd, Procfs, Reply, Users};
use crate::library1::{DefaultApp, LibraryRefusal, PlayApps, PlayWith};
use crate::lifecycle::Event;
use crate::limits::{MAX_APP_ID, MAX_PROFILE_ID};
use crate::manager::{
    image_launch_extensions, image_launch_info, ManagerApps, IMAGE_LAUNCH_COMMIT,
};
use crate::players::{self, Seat, SEATS};
use crate::players_dbus::{send_players_changed, PlayersIface};
use crate::registry::{Registry, RegistryError};
use crate::roms;
use crate::roms::ArgValue;
use crate::roms_dbus::{run_lookup, send_pending, BusFd, Dict, RomsIface};
use crate::roms_manage::{self, Announced, INTERNAL};
use crate::roms_manage_dbus::{send_manage_pending, ManageRecord, RomsManageIface};
use crate::store::Store;
use crate::{Platform, Status};
use ruya_jobs::record::{
    JobRecord, RomCounts, RomJobPart, State as JobState, ROM_IMPORT, ROM_MOVE, STATUS_CANCELLED,
    STATUS_FAILED, STATUS_OK,
};
use ruya_platform_identify::serve::{files_of, InMemory, Kernel};

pub mod saves;
use crate::saves_manage_dbus::SavesManageIface;
use saves::MockSaves;

pub const MOCK_BUS_NAME: &str = "org.ruyaos.Platform1Mock";
pub const MOCK_PATH: &str = "/org/ruyaos/Platform1Mock";
/// The environment variable that names a process's scenario app.
pub const APP_ENV: &str = "RUYA_MOCK_APP";
/// The Lifecycle methods `Fault` can make answer wrongly.
pub const FAULTABLE: &[&str] = &["Register", "SaveDone"];
/// The longest `StallGameData`.
const MAX_STALL_MS: u32 = 60_000;
/// The longest status `Fault` takes (every real one is far shorter).
const MAX_STATUS: usize = 32;

/// `arg` for an argument where "" has a meaning (the default app, no fault).
fn arg_or_empty(s: &str, max: usize) -> Result<&str, Status> {
    if s.is_empty() {
        Ok(s)
    } else {
        arg(s, max)
    }
}
/// The most bytes of the text `DeliverCover` takes as a cover.
const MAX_COVER_TEXT: usize = 256;
/// The largest `/proc/<pid>/environ` read.
pub const MAX_ENVIRON: u64 = 256 * 1024;

/// One app of the scenario: what its `.flatpak-info` would name.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ScenarioApp {
    pub app_id: String,
    pub instance: String,
}

/// The scenario file (JSON): the profiles, which is active, whose user every caller is, and the
/// apps a process can be.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Scenario {
    /// Lines for the reader of the file (JSON has no comments); the mock ignores them.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub comment: Vec<String>,
    /// The profile of every caller (all of them are the developer's user).
    pub profile: String,
    /// Every profile that exists (`profile` among them).
    pub profiles: BTreeSet<String>,
    /// The signed-in profile at start; `profile` when absent.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub active: Option<String>,
    /// The app of a process without `RUYA_MOCK_APP`; absent: such a process is unsandboxed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_app: Option<String>,
    /// The admins among `profiles` (an admin-only key needs one signed in); absent: none.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    pub admins: BTreeSet<String>,
    /// The colours of `profiles`: ids of the image's looks.toml, "" for the grey of a temporary guest;
    /// a profile without one has the first colour (RUY-2362).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub colors: BTreeMap<String, String>,
    /// Who sits in the seats 2 to 4 at start; seat 1 is the signed-in profile (RUY-2362).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub players: Vec<ScenarioPlayer>,
    pub apps: BTreeMap<String, ScenarioApp>,
    /// The ROM collection, GameData1's entries (RUY-1307); absent: none.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub entries: Vec<ScenarioEntry>,
}

/// A player who sits down before the mock starts.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ScenarioPlayer {
    /// 2 to 4.
    pub slot: u32,
    /// One of the scenario's `profiles`.
    pub profile: String,
}

/// One entry of the scenario's ROM collection, as GameData1's index holds one.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ScenarioEntry {
    /// Lines for the reader, as the scenario's own.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub comment: Vec<String>,
    /// Its entry id: 32 lowercase hex characters.
    pub id: String,
    /// A system of the image's systems.toml, or "": the entry needs a system (GameData1's
    /// ListEntries, so ListRoms, never lists it; RomsManage's ListEntries does, RUY-1798).
    pub system: String,
    /// Its title; absent: the first member's name without its extension.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// Its region, as an identification database names it; absent: unknown (the record has none).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub region: Option<String>,
    /// The member whose SHA-1 is the record's (ADR-048 A10 point 6: for an m3u its first disc);
    /// 0 for a single file, more than 0 in a set (never its descriptor).
    #[serde(default, skip_serializing_if = "is_first")]
    pub primary: usize,
    /// Its discs, the record's `discs` (RUY-1590); absent: 1. More than 1 only for an m3u set, at
    /// most one per member after the playlist (`ruya_ids::check_disc_count`, the rule the real
    /// index holds).
    #[serde(default = "one_disc", skip_serializing_if = "is_one_disc")]
    pub discs: usize,
    /// 1 to 128 members, in OpenRom's order: a set's descriptor (m3u, cue or gdi) first, then the
    /// files it names (ADR-048 A11 point 7).
    pub members: Vec<ScenarioMember>,
    /// Its box art from the start (RUY-1798): the bytes OpenRomArt serves, its record's `art` a
    /// token derived from them; absent: "" until `Platform1Mock.DeliverCover`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub art: Option<ScenarioArt>,
}

/// A scenario entry's box art: its bytes, from exactly one of `file` and `text` (as a member's).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ScenarioArt {
    /// A file whose bytes it serves (a WebP image, for an app that shows it), relative to the
    /// scenario file's folder.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file: Option<String>,
    /// Or these bytes: the text, UTF-8 (no image; for a test that only counts or hashes them).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
}

fn is_first(n: &usize) -> bool {
    *n == 0
}

fn one_disc() -> usize {
    1
}

fn is_one_disc(n: &usize) -> bool {
    *n == 1
}

impl ScenarioEntry {
    /// The title the record serves.
    pub fn title(&self) -> String {
        self.title.clone().unwrap_or_else(|| {
            let first = self.members.first().map_or("", |m| m.name.as_str());
            Path::new(first)
                .file_stem()
                .map_or(first, |s| s.to_str().unwrap_or(first))
                .to_owned()
        })
    }
}

/// One member of a scenario entry: its file name and its bytes, from exactly one of `file` and
/// `text`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ScenarioMember {
    /// A plain file name (`ruya_fs::valid_file_name`, the rule GameData1 imports and serves by).
    pub name: String,
    /// A file whose bytes it serves, relative to the scenario file's folder.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file: Option<String>,
    /// Or these bytes: the text, UTF-8.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
}

/// The image's systems (`ruya_systems::IMAGE_SYSTEMS`, built in), through the one parser: the
/// systems the mock knows (`roms.<system>` keys, a scenario entry's system) are the image's.
pub fn image_systems() -> Result<Systems, String> {
    Systems::parse(ruya_systems::IMAGE_SYSTEMS)
}

/// The image's catalogue of colours (`ruya_looks::IMAGE_LOOKS`, built in), through the one parser.
pub fn image_looks() -> Result<Looks, String> {
    Looks::parse(ruya_looks::IMAGE_LOOKS)
}

/// Why the entry `e` cannot be served, given the systems the image knows. Its member names are the
/// rule GameData1 holds its own to (`ruya_fs::valid_file_name`, ruya-gamedata's layout), never a
/// copy: a scenario cannot serve a name the console never would.
fn entry_problem(e: &ScenarioEntry, systems: &Systems) -> Option<String> {
    if !valid_entry_id(&e.id) {
        return Some("its id is not an entry id (32 lowercase hex)".into());
    }
    // "" is an entry that needs a system (GameData1's index keeps it, ListEntries does not list it).
    if !e.system.is_empty() && (!valid_system_id(&e.system) || !systems.contains(&e.system)) {
        return Some(format!(
            "{:?} is not a system of systems.toml (nor \"\", one that needs a system)",
            e.system
        ));
    }
    if e.art
        .as_ref()
        .is_some_and(|a| a.file.is_some() == a.text.is_some())
    {
        return Some("its art needs exactly one of file and text".into());
    }
    for (what, text) in [("title", &e.title), ("region", &e.region)] {
        if text
            .as_deref()
            .is_some_and(|t| t.is_empty() || !plain_text(t))
        {
            return Some(format!("its {what} is empty or has a control character"));
        }
    }
    if e.members.is_empty() || e.members.len() > MAX_ENTRY_MEMBERS {
        return Some(format!(
            "{} members, not 1 to {MAX_ENTRY_MEMBERS}",
            e.members.len()
        ));
    }
    let mut names = BTreeSet::new();
    for m in &e.members {
        if !ruya_fs::valid_file_name(&m.name) {
            return Some(format!("{:?} is not a plain file name", m.name));
        }
        if !names.insert(m.name.as_str()) {
            return Some(format!("{:?} is there twice", m.name));
        }
        if m.file.is_some() == m.text.is_some() {
            return Some(format!("{:?} needs exactly one of file and text", m.name));
        }
    }
    // The order OpenRom serves (ADR-048 A11 point 7): the one rule the import helper writes, the
    // real index reads and the mover accepts (`ruya_ids::check_member_order`).
    // The error is `Copy` and shared by four callers, so it names no file; the mock says which one.
    if let Err(why) = ruya_ids::check_member_order(&e.members[0].name, e.members.len(), e.primary) {
        return Some(match why {
            MemberOrderError::PrimaryNamesNoMember(_) => why.to_string(),
            MemberOrderError::FirstIsNoDescriptor => {
                format!("member {:?}: {why}", e.members[0].name)
            }
            MemberOrderError::PrimaryIsDescriptor => {
                format!("member {:?}: {why}", e.members[e.primary].name)
            }
        });
    }
    // The disc count the real index holds its entries to (RUY-1591).
    ruya_ids::check_disc_count(&e.members[0].name, e.members.len(), e.discs)
        .err()
        .map(|why| why.to_string())
}

impl Scenario {
    /// Reads and checks a scenario; the error is a sentence for the developer.
    pub fn parse(text: &str) -> Result<Scenario, String> {
        let s: Scenario = serde_json::from_str(text).map_err(|e| format!("not a scenario: {e}"))?;
        for p in &s.profiles {
            if !valid_profile_id(p) {
                return Err(format!("profile {p:?} is not a profile id"));
            }
        }
        if !s.profiles.contains(&s.profile) {
            return Err(format!("profile {:?} is not in profiles", s.profile));
        }
        if !s.profiles.contains(s.active()) {
            return Err(format!("active {:?} is not in profiles", s.active()));
        }
        if let Some(a) = s.admins.iter().find(|a| !s.profiles.contains(*a)) {
            return Err(format!("admin {a:?} is not in profiles"));
        }
        let looks = image_looks().map_err(|e| format!("the image's looks.toml: {e}"))?;
        for (profile, color) in &s.colors {
            if !s.profiles.contains(profile) {
                return Err(format!("colors: {profile:?} is not in profiles"));
            }
            if !color.is_empty() && !looks.has_color(color) {
                return Err(format!(
                    "colors: {color:?} is not a colour of looks.toml (nor \"\", a guest's grey)"
                ));
            }
        }
        let mut seats = MockSeats::signed_in(s.active());
        for player in &s.players {
            let taken = seats.taken.contains_key(&player.slot);
            if taken || !s.profiles.contains(&player.profile) || !seats.join(player) {
                return Err(format!(
                    "player {} in slot {}: a slot is 2 to {SEATS}, taken once, by a profile that \
                     sits nowhere else (the active one has slot 1)",
                    player.profile, player.slot
                ));
            }
        }
        for (name, app) in &s.apps {
            if !valid_app_id(&app.app_id) {
                return Err(format!("app {name:?}: {:?} is not an app id", app.app_id));
            }
            if !valid_instance_id(&app.instance) {
                return Err(format!(
                    "app {name:?}: instance {:?} is not an instance id (digits)",
                    app.instance
                ));
            }
        }
        if let Some(d) = &s.default_app {
            if !s.apps.contains_key(d) {
                return Err(format!("default_app {d:?} is not in apps"));
            }
        }
        if !s.entries.is_empty() {
            let systems = image_systems().map_err(|e| format!("the image's systems.toml: {e}"))?;
            let mut ids = BTreeSet::new();
            for e in &s.entries {
                if let Some(problem) = entry_problem(e, &systems) {
                    return Err(format!("entry {:?}: {problem}", e.id));
                }
                if !ids.insert(e.id.as_str()) {
                    return Err(format!("entry {:?} is there twice", e.id));
                }
            }
        }
        Ok(s)
    }

    pub fn active(&self) -> &str {
        self.active.as_deref().unwrap_or(&self.profile)
    }

    /// The scenario's profiles as Profiles1 would list them at start: no temporary guest.
    pub fn directory(&self) -> Directory {
        self.directory_with(&self.admins)
    }

    /// The scenario's profiles with `admins` the admins, the others standard.
    fn directory_with(&self, admins: &BTreeSet<String>) -> Directory {
        let mut dir = Directory::of(
            self.profiles.iter().map(|p| {
                let role = if admins.contains(p) {
                    "admin"
                } else {
                    "standard"
                };
                (p.as_str(), role)
            }),
            [],
        );
        // As Profiles1 lists them: a colour of the catalogue, the first one when none was chosen.
        let looks = image_looks().unwrap_or_default();
        let first = || looks.color_or_first("").to_owned();
        let color = |p: &String| self.colors.get(p).cloned().unwrap_or_else(first);
        dir.colors = self
            .profiles
            .iter()
            .map(|p| (p.clone(), color(p)))
            .collect();
        dir
    }

    /// The name in `apps` that `name` names ("" the default app); `None` when there is none.
    pub fn key_of<'a>(&'a self, name: &'a str) -> Option<&'a str> {
        let key = if name.is_empty() {
            self.default_app.as_deref()?
        } else {
            name
        };
        self.apps.contains_key(key).then_some(key)
    }

    /// The app `key` (a name in `apps`) in its `run`th run: run 0 is the file's own instance, and
    /// every later run is another instance of the same app (`<instance><run>`: digits, so still an
    /// instance id), as a console's next start of an app is a new instance with a new scope.
    pub fn app_at(&self, key: &str, run: u32) -> Option<ScenarioApp> {
        let app = self.apps.get(key)?;
        let instance = match run {
            0 => app.instance.clone(),
            n => format!("{}{n}", app.instance),
        };
        Some(ScenarioApp {
            app_id: app.app_id.clone(),
            instance,
        })
    }
}

impl ScenarioApp {
    /// The scope of this app's instance; `None` when the file's ids are not ones.
    pub fn scope(&self) -> Option<String> {
        instance_scope(&self.app_id, &self.instance)
    }
}

/// Who sits where, as Input1 would say it (RUY-2362): seat 1 is the signed-in profile's.
#[derive(Clone, Default)]
struct MockSeats {
    /// By slot: the profile, and whether its controller is away.
    taken: BTreeMap<u32, (String, bool)>,
    /// Input1 does not answer (`StopInput`).
    stopped: bool,
}

impl MockSeats {
    /// `active` in seat 1, the others empty.
    fn signed_in(active: &str) -> MockSeats {
        MockSeats {
            taken: [(1, (active.to_owned(), false))].into(),
            stopped: false,
        }
    }

    /// `player` sits in its slot with a controller; whoever sat there is out, in one step, as on a
    /// console. False for a slot that is not 2 to 4 and for somebody who sits elsewhere.
    fn join(&mut self, player: &ScenarioPlayer) -> bool {
        let elsewhere = |(slot, (profile, _)): (&u32, &(String, bool))| {
            *slot != player.slot && *profile == player.profile
        };
        if !(2..=SEATS).contains(&player.slot) || self.taken.iter().any(elsewhere) {
            return false;
        }
        let seat = (player.profile.clone(), false);
        self.taken.insert(player.slot, seat);
        true
    }

    /// The seat `slot` is empty now; false for one that is not 2 to 4.
    fn leave(&mut self, slot: u32) -> bool {
        self.taken.retain(|s, _| *s == 1 || *s != slot);
        (2..=SEATS).contains(&slot)
    }

    /// The controller of the taken seat `slot` goes, or is back; false when nobody sits there.
    fn set_away(&mut self, slot: u32, away: bool) -> bool {
        let seat = self.taken.get_mut(&slot);
        seat.map(|(_, was)| *was = away).is_some()
    }

    /// What the door reads of Input1.
    fn read(&self) -> Option<Vec<Seat>> {
        let seat = |(slot, (profile, away)): (&u32, &(String, bool))| Seat {
            slot: *slot,
            profile: profile.clone(),
            away: *away,
        };
        (!self.stopped).then(|| self.taken.iter().map(seat).collect())
    }
}

/// The scenario and which run each of its apps is in. The scenario's apps are one instance each;
/// an app that ended (`Fire` "ended") starts its next run as a new instance, so a record kept for
/// the ended instance (its tombstone, ADR-048 A15 amendment k) never meets the next run. Every
/// reader of "which instance is this app" (identification, `Launch`, `EndLaunch`, `Fire`) asks
/// here, so they cannot disagree.
pub struct Instances {
    scenario: Scenario,
    /// The run of each app, by its name in `apps`; absent: run 0.
    runs: Mutex<BTreeMap<String, u32>>,
    /// The admins now: the scenario's `admins` until `SetAdmin` changes a role (RUY-1390).
    admins: Mutex<BTreeSet<String>>,
    /// The seats now: the scenario's `players` until the control interface changes them (RUY-2362).
    seats: Mutex<MockSeats>,
}

impl std::ops::Deref for Instances {
    type Target = Scenario;

    fn deref(&self) -> &Scenario {
        &self.scenario
    }
}

impl Instances {
    pub fn new(scenario: Scenario) -> Instances {
        let admins = Mutex::new(scenario.admins.clone());
        let mut seats = MockSeats::signed_in(scenario.active());
        for player in &scenario.players {
            seats.join(player);
        }
        Instances {
            scenario,
            runs: Mutex::new(BTreeMap::new()),
            admins,
            seats: Mutex::new(seats),
        }
    }

    /// Changes the seats: `invalid-argument` when `change` says that it cannot be.
    fn change_seats(&self, change: impl FnOnce(&mut MockSeats) -> bool) -> Status {
        let mut seats = self
            .seats
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if change(&mut seats) {
            Status::Ok
        } else {
            Status::InvalidArgument
        }
    }

    /// What the door reads of Input1 now; `None` while it does not answer.
    fn seats_now(&self) -> Option<Vec<Seat>> {
        self.seats
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .read()
    }

    /// The profiles as Profiles1 would list them now: the admins as `SetAdmin` left them. Every
    /// follower of the mock's profiles (its core at start, `SwitchProfile`, `SetAdmin`) reads this.
    pub fn directory_now(&self) -> Directory {
        let admins = self
            .admins
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        self.scenario.directory_with(&admins)
    }

    /// `profile` is an admin (`true`) or a standard profile from now on; `false` when the scenario
    /// has no such profile.
    pub fn set_admin(&self, profile: &str, admin: bool) -> bool {
        if !self.scenario.profiles.contains(profile) {
            return false;
        }
        let mut admins = self
            .admins
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if admin {
            admins.insert(profile.to_owned());
        } else {
            admins.remove(profile);
        }
        true
    }

    /// The app `key` (a name in `apps`, exactly) in its current run.
    pub fn app_named(&self, key: &str) -> Option<ScenarioApp> {
        let run = self
            .runs
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .get(key)
            .copied()
            .unwrap_or(0);
        self.scenario.app_at(key, run)
    }

    /// The app `name` names ("" the default app) in its current run.
    pub fn app(&self, name: &str) -> Option<ScenarioApp> {
        self.app_named(self.scenario.key_of(name)?)
    }

    /// The app `name` names ended: its next run is a new instance.
    pub fn end_run(&self, name: &str) {
        if let Some(key) = self.scenario.key_of(name) {
            let mut runs = self
                .runs
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let run = runs.entry(key.to_owned()).or_insert(0);
            *run = run.saturating_add(1);
        }
    }
}

/// What the mock reads of a real process (the caller's): its pidfd, environment and uid.
pub trait Processes: Send {
    /// As [`Procfs::pidfd_pid`].
    fn pidfd_pid(&self, pidfd: i32) -> Option<i32>;
    /// `/proc/<pid>/environ`, at most [`MAX_ENVIRON`] bytes.
    fn environ(&self, pid: u32) -> io::Result<Vec<u8>>;
    /// The uid that owns the process.
    fn uid(&self, pid: u32) -> io::Result<u32>;
    /// A pidfd of `pid`, opened by the mock ([`Procfs::open_pidfd`]).
    fn open_pidfd(&self, pid: u32) -> Option<Box<dyn OpenedPidfd>>;
}

/// The value of `key` in an environ block (`KEY=value` entries, each ended by a NUL).
pub fn env_value<'a>(environ: &'a [u8], key: &str) -> Option<&'a str> {
    environ
        .split(|b| *b == 0)
        .filter_map(|entry| std::str::from_utf8(entry).ok())
        .find_map(|entry| entry.strip_prefix(key)?.strip_prefix('='))
}

/// The recipe's reads as the scenario says: a process that is a scenario app shows that app's
/// `.flatpak-info` and sits in its instance's scope under its own uid's user manager; any other
/// process has no `.flatpak-info` (an unsandboxed caller). The pidfd is the real one.
pub struct ScenarioProcfs {
    scenario: Arc<Instances>,
    processes: Box<dyn Processes>,
}

impl ScenarioProcfs {
    pub fn new(scenario: Arc<Instances>, processes: Box<dyn Processes>) -> ScenarioProcfs {
        ScenarioProcfs {
            scenario,
            processes,
        }
    }

    /// The scenario app the process `pid` is (in its current run), `None` for an unsandboxed one.
    fn app_of(&self, pid: u32) -> Option<ScenarioApp> {
        let environ = self.processes.environ(pid).ok()?;
        match env_value(&environ, APP_ENV) {
            Some(name) => {
                let app = self.scenario.app_named(name);
                if app.is_none() {
                    eprintln!(
                        "ruya-platform-mock: pid {pid}: {APP_ENV}={name} is no app of the scenario: not an app"
                    );
                }
                app
            }
            None => self.scenario.app(""),
        }
    }
}

impl Procfs for ScenarioProcfs {
    fn pidfd_pid(&self, pidfd: i32) -> Option<i32> {
        self.processes.pidfd_pid(pidfd)
    }

    /// The identity helper's own rules (`serve::files_of`) on the scenario's kernel.
    fn caller_files(&self, pidfd: i32, uid: u32) -> io::Result<Reply> {
        Ok(files_of(self, pidfd, uid))
    }

    fn open_pidfd(&self, pid: u32) -> Option<Box<dyn OpenedPidfd>> {
        self.processes.open_pidfd(pid)
    }
}

/// What the helper's rules see of a process: a scenario app's `.flatpak-info` (owned by the
/// process's uid, so another uid's request is `not-owned`) and its instance's scope under that
/// uid's user manager; any other process has no `.flatpak-info`. The pidfd is the real one.
impl Kernel for ScenarioProcfs {
    type File = InMemory;

    fn pidfd_pid(&self, fd: i32) -> Option<i32> {
        self.processes.pidfd_pid(fd)
    }

    fn open_info(&self, pid: u32) -> Result<InMemory, FileError> {
        let app = self.app_of(pid).ok_or(FileError::Missing)?;
        let owner = self.processes.uid(pid).map_err(|_| FileError::Failed)?;
        let info = image_launch_info(&app.app_id, &app.instance, &[]);
        Ok(InMemory::new(owner, info.into_bytes()))
    }

    fn open_cgroup(&self, pid: u32) -> Result<InMemory, FileError> {
        let app = self.app_of(pid).ok_or(FileError::Missing)?;
        let owner = self.processes.uid(pid).map_err(|_| FileError::Failed)?;
        let scope = app.scope().ok_or(FileError::Failed)?;
        let cgroup =
            format!("0::/user.slice/user-{owner}.slice/user@{owner}.service/app.slice/{scope}\n");
        Ok(InMemory::new(owner, cgroup.into_bytes()))
    }
}

/// Every uid is the scenario profile's user (on the session bus every caller is the developer).
pub struct ScenarioUsers {
    pub profile: String,
}

impl Users for ScenarioUsers {
    fn name_of(&self, _uid: u32) -> Option<String> {
        Some(user_of(&self.profile))
    }
}

/// The kernel's `/proc` for the mock: the pidfd as the service reads it, the caller's environment
/// and owner.
#[cfg(target_os = "linux")]
#[derive(Debug, Default)]
pub struct LinuxProcesses;

#[cfg(target_os = "linux")]
impl Processes for LinuxProcesses {
    fn pidfd_pid(&self, pidfd: i32) -> Option<i32> {
        ruya_platform_identify::fdinfo::own_pidfd_pid(pidfd)
    }

    fn environ(&self, pid: u32) -> io::Result<Vec<u8>> {
        ruya_fs::Dir::open(std::path::Path::new(&format!("/proc/{pid}")))?
            .read(std::path::Path::new("environ"), MAX_ENVIRON)
    }

    fn uid(&self, pid: u32) -> io::Result<u32> {
        use std::os::unix::fs::MetadataExt;
        Ok(std::fs::metadata(format!("/proc/{pid}"))?.uid())
    }

    fn open_pidfd(&self, pid: u32) -> Option<Box<dyn OpenedPidfd>> {
        use rustix::process::{pidfd_open, Pid, PidfdFlags};
        let pid = Pid::from_raw(i32::try_from(pid).ok()?)?;
        match pidfd_open(pid, PidfdFlags::empty()) {
            Ok(fd) => Some(Box::new(fd)),
            Err(err) => {
                eprintln!("ruya-platform-mock: no pidfd of pid {pid:?}: {err}");
                None
            }
        }
    }
}

#[cfg(target_os = "linux")]
impl OpenedPidfd for std::os::fd::OwnedFd {
    fn number(&self) -> i32 {
        std::os::fd::AsRawFd::as_raw_fd(self)
    }
}

/// The image's admission list of the manager door, the one source (`manager::ManagerApps`):
/// the mock admits what the image admits.
pub const IMAGE_MANAGER_APPS: &str =
    include_str!("../../../image/rootfs/usr/share/ruyaos/platform/manager-apps");

/// The mock's core: the service's [`Platform`] with every served capability, the scenario's
/// identities, permissions in `store`, the scenario's profiles (Profiles1 is not followed), the
/// scenario's seats (Input1 is not followed) in the image's colours, the
/// image's systems and the image's manager apps, and the image extensions its launch records name
/// (`manager::image_launch_extensions`).
pub fn core(
    scenario: Arc<Instances>,
    processes: Box<dyn Processes>,
    store: Store,
) -> Result<Shared, RegistryError> {
    let users = ScenarioUsers {
        profile: scenario.profile.clone(),
    };
    let procfs = ScenarioProcfs::new(scenario.clone(), processes);
    let manager_apps = ManagerApps::parse(IMAGE_MANAGER_APPS).unwrap_or_else(|err| {
        eprintln!("ruya-platform-mock: the manager door admits nobody: {err}");
        ManagerApps::default()
    });
    let mut door = Platform::new(
        Box::new(procfs),
        Box::new(users),
        store,
        Registry::served()?,
    )
    .with_manager_apps(manager_apps)
    .with_image_extensions(image_launch_extensions());
    // Unread, every `roms.<system>` key fails closed, as on a console whose file is unreadable.
    match image_systems() {
        Ok(systems) => door = door.with_systems(systems),
        Err(err) => eprintln!("ruya-platform-mock: no systems known: {err}"),
    }
    match image_looks() {
        Ok(looks) => players::set_looks(&mut door, looks),
        Err(err) => eprintln!("ruya-platform-mock: every player is grey: {err}"),
    }
    door.follow_profiles(scenario.directory_now(), scenario.active(), Instant::now());
    players::set_seats(&mut door, scenario.seats_now());
    Ok(Arc::new(Mutex::new(door)))
}

/// Statuses that replace a Lifecycle method's real answer, by member name (`Register`,
/// `SaveDone`), set by `Fault`, so a conformance run can be shown to catch a wrong answer. Only
/// the mock has them: the service's own `LifecycleIface` carries nothing of the kind.
pub type Faults = Arc<Mutex<BTreeMap<String, String>>>;

/// The mock's Lifecycle object: the service's own interface (`dbus::lifecycle_interface!`, the
/// same method bodies and signals), each answer passed through the mock's faults. The contract
/// test holds it to `Platform1.xml` like the service's object.
pub struct MockLifecycle {
    core: Shared,
    faults: Faults,
}

impl MockLifecycle {
    pub fn new(core: Shared, faults: Faults) -> MockLifecycle {
        MockLifecycle { core, faults }
    }

    /// The reply of `member`: its fault if one is set, else `status`.
    fn reply(&self, member: &str, status: Status) -> String {
        let fault = self.faults.lock().ok().and_then(|f| f.get(member).cloned());
        fault.unwrap_or_else(|| status.as_str().to_owned())
    }
}

door_dbus::lifecycle_interface!(
    // Its signals are declared for the introspection only: they are sent through the service's
    // object (`dbus::notify_lifecycle`).
    #[allow(dead_code)]
    MockLifecycle
);

/// The mock's ROM collection (RUY-1357; from the scenario's `entries` since RUY-1307): the
/// members' bytes written into its state folder (`<id>/<name>`, each 0444) and opened read-only for
/// `OpenEntry`, each record's SHA-1s computed from the bytes served (ADR-048 A10 point 6: the
/// record's is its primary member's), a single file's from the byte after its copier header as the
/// image's systems say (A23). It answers GameData1's two calls the door makes, with the
/// Entry record of GameData1.xml, and counts every call (`Platform1Mock.GameDataCalls`), so a
/// conformance case can show which answers needed the collection; `Platform1Mock.RemoveEntry`
/// takes an entry out, as a deletion in the ROM Manager would. Its manager side (RUY-1677,
/// [`GameDataManage`]) answers the door's ten forwarded calls as GameData1 does over the same
/// entries (no identification table: an entry's one candidate is its own primary SHA-1), with
/// console-wide settings, import jobs with their owner and a drive the control interface sets, and
/// announces each change as GameData1's signals would ([`MockGameData::announced`], for the door's
/// one follower).
pub struct MockGameData {
    /// The mock's own folder: the entries' members, and its covers in [`ART_FOLDER`].
    dir: PathBuf,
    entries: Mutex<Vec<MockEntry>>,
    calls: AtomicU32,
    /// How long a ListEntries takes, in ms (`Platform1Mock.StallGameData`).
    stall_ms: AtomicU32,
    manage: Mutex<MockManage>,
    announce: async_channel::Sender<Announced<OwnedVariant>>,
    announced: async_channel::Receiver<Announced<OwnedVariant>>,
}

struct MockEntry {
    id: String,
    system: String,
    title: String,
    region: Option<String>,
    primary: usize,
    /// The scenario's count, checked at its parse (at most 128, `check_disc_count`).
    discs: u32,
    /// The bytes before the dump in its one file (`Systems::header_len`), 0 for a set.
    header: u32,
    /// (name, size, SHA-1) in OpenEntry's order.
    members: Vec<(String, u64, String)>,
    /// The candidate FixMatch matched it to (its own primary SHA-1): `None` until then.
    matched: Option<String>,
    /// Its box art's token, its file `art/<id>-<token>.webp` in the mock's folder; `None`: the
    /// record's `art` is "" (RUY-1798).
    art: Option<String>,
    /// The bytes each of its covers has: the scenario's art, else [`PLACEHOLDER_COVER`] (so a
    /// `DeliverCover` after `DeleteArtwork` brings the scenario's picture back, RUY-1834).
    cover: Vec<u8>,
    /// How many covers it was given, so each gets a token of its own.
    covers: u32,
    /// The location it is on: [`INTERNAL`] or [`DRIVE_LOCATION`].
    location: &'static str,
    /// Its location's drive is there.
    available: bool,
}

/// The id of the mock's one location on a drive (`Platform1Mock.SetDriveLocation`).
const DRIVE_LOCATION: &str = "d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0";

/// What the mock's location on a drive is (`Platform1Mock.SetDriveLocation`).
#[derive(Clone, Copy, PartialEq, Eq)]
enum MockDrive {
    None,
    Present,
    ReadOnly,
    Absent,
}

impl MockDrive {
    fn parse(state: &str) -> Option<MockDrive> {
        match state {
            "none" => Some(MockDrive::None),
            "present" => Some(MockDrive::Present),
            "read-only" => Some(MockDrive::ReadOnly),
            "absent" => Some(MockDrive::Absent),
            _ => None,
        }
    }
}

/// The mock's GameData1 state besides its entries (RUY-1677).
struct MockManage {
    /// The Settings record's `artwork` (true, as GameData1's default).
    artwork: bool,
    /// What ImportAvailable answers (false at start, as GameData1 before its first read).
    import_available: bool,
    drive: MockDrive,
    /// Every import and move job, oldest first.
    jobs: Vec<MockJob>,
    /// The number of the next job's id ("job-<n>", never reused).
    next_job: u32,
}

/// One job of the mock's GameData1: its owner (the profile the request was of) beside it.
struct MockJob {
    owner: String,
    id: String,
    /// [`ROM_IMPORT`] or [`ROM_MOVE`].
    kind: &'static str,
    /// Where its games go: [`INTERNAL`] or [`DRIVE_LOCATION`].
    location: &'static str,
    /// Where a move's games come from, as GameData1's `from`: the other of the two; "" for an import.
    from: &'static str,
    state: JobState,
    status: String,
    started: i64,
    finished: i64,
}

/// The `free` bytes each of the mock's locations reports (a fixed 64 GiB).
const MOCK_FREE: u64 = 64 << 30;

/// The name of the mock's drive.
const MOCK_DRIVE: &str = "Mock drive";

/// Its total size, also while it is away (128 GiB).
const MOCK_DRIVE_SIZE: u64 = 128 << 30;

/// What an import of the mock that ended `ok` counts, each count its own number (Platform1Mock.xml's
/// FinishJob); a job that ended otherwise counts nothing.
const MOCK_IMPORTED: RomCounts = RomCounts {
    added: 3,
    bytes_added: 5_200_000_000,
    duplicates: 1,
    not_games: 4,
    problems: 2,
    moved: 0,
    bytes_moved: 0,
};

/// What a move of the mock that ended `ok` counts.
const MOCK_MOVED: RomCounts = RomCounts {
    added: 0,
    bytes_added: 0,
    duplicates: 0,
    not_games: 0,
    problems: 2,
    moved: 3,
    bytes_moved: 6_100_000_000,
};

/// The bytes of the mock's jobs: one large file.
const MOCK_JOB_BYTES: u64 = 7_800_000_000;

/// Seconds since the epoch, now.
fn epoch_now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
}

impl MockJob {
    /// The Job record GameData1 serves (`ruya_jobs::record::JobRecord::gamedata_dict`).
    fn record(&self) -> ManageRecord {
        let done = self.state == JobState::Finished;
        let is_move = self.kind == ROM_MOVE;
        let counts = match (self.status == STATUS_OK, is_move) {
            (false, _) => RomCounts::default(),
            (true, false) => MOCK_IMPORTED,
            (true, true) => MOCK_MOVED,
        };
        JobRecord {
            id: self.id.clone(),
            source: "gamedata",
            kind: self.kind,
            app: String::new(),
            // The drive an import reads, the location a move goes to.
            title: if is_move && self.location == INTERNAL {
                String::new()
            } else {
                MOCK_DRIVE.into()
            },
            state: self.state,
            status: self.status.clone(),
            reason: String::new(),
            // One large file, a part of it copied while it runs.
            phase: if self.status == STATUS_OK && !is_move {
                "add"
            } else {
                "copy"
            },
            percent: if self.status == STATUS_OK { 100 } else { 15 },
            bytes_done: if self.status == STATUS_OK {
                MOCK_JOB_BYTES
            } else {
                MOCK_JOB_BYTES * 15 / 100
            },
            bytes_total: MOCK_JOB_BYTES,
            rate_bps: if done { 0 } else { 24_000_000 },
            eta_s: if done { 0 } else { 277 },
            position: 0,
            resumable: false,
            started: self.started,
            finished: self.finished,
            detail: None,
            path: None,
            rom: Some(RomJobPart {
                location: self.location.to_owned(),
                from: self.from.to_owned(),
                counts,
            }),
        }
        .gamedata_dict()
    }
}

impl MockEntry {
    fn sha1(&self) -> &str {
        self.members.get(self.primary).map_or("", |m| m.2.as_str())
    }

    /// The ManageEntry record (GameData1's `ManageList`): the Entry record and the manager's keys.
    fn manage_record(&self) -> ManageRecord {
        let mut record: ManageRecord = self.record().into_iter().collect();
        let extra = [
            (
                "match",
                Variant::from(self.matched.clone().unwrap_or_default()),
            ),
            ("added", Variant::from(0u64)),
            ("missing", Variant::from(Vec::<String>::new())),
        ];
        for (k, v) in extra {
            if let Ok(v) = OwnedVariant::try_from(v) {
                record.insert(k.to_owned(), v);
            }
        }
        record
    }

    /// Its members' SHA-1s in order: what makes two entries the same (ADR-048 A36 point 3).
    fn member_sha1s(&self) -> Vec<&str> {
        let mut sha1s: Vec<&str> = self.members.iter().map(|m| m.2.as_str()).collect();
        sha1s.sort_unstable();
        sha1s
    }

    /// The bytes of every member.
    fn bytes(&self) -> u64 {
        self.members.iter().map(|m| m.1).sum()
    }

    fn record(&self) -> Dict {
        let hashes = |sha1: &str| HashMap::from([("sha1".to_owned(), sha1.to_owned())]);
        let members: Vec<(String, u64, HashMap<String, String>)> = self
            .members
            .iter()
            .map(|(name, size, sha1)| (name.clone(), *size, hashes(sha1)))
            .collect();
        let entries = [
            ("id", Some(Variant::from(self.id.as_str()))),
            ("title", Some(Variant::from(self.title.as_str()))),
            ("system", Some(Variant::from(self.system.as_str()))),
            ("region", self.region.as_deref().map(Variant::from)),
            ("hashes", Some(Variant::from(hashes(self.sha1())))),
            ("header", Some(Variant::from(self.header))),
            ("members", Some(Variant::from(members))),
            ("discs", Some(Variant::from(self.discs))),
            ("available", Some(Variant::from(self.available))),
            // GameData1 has it for the console (RUY-2329); the ROM door tells no app which drive a game is on.
            ("location", Some(Variant::from(self.location))),
            ("identified", Some(Variant::from(self.matched.is_some()))),
            // Its cover's token, "" without one (RUY-1798).
            (
                "art",
                Some(Variant::from(self.art.as_deref().unwrap_or_default())),
            ),
            // The console's own pictures (ADR-048 A35 point 13): GameData1 serves them to this
            // service, no door passes them on.
            ("art_snap", Some(Variant::from("50a9"))),
            ("art_title", Some(Variant::from("71c3"))),
        ];
        entries
            .into_iter()
            .filter_map(|(k, v)| v.map(|v| (k, v)))
            .filter_map(|(k, v)| OwnedVariant::try_from(v).ok().map(|v| (k.to_owned(), v)))
            .collect()
    }
}

/// The bytes of a scenario member or cover: `file`'s (relative to `base`, the scenario's folder),
/// else `text`'s.
fn scenario_bytes(
    file: &Option<String>,
    text: &Option<String>,
    base: &Path,
) -> io::Result<Vec<u8>> {
    match (file, text) {
        (Some(file), _) => {
            let from = base.join(file);
            std::fs::read(&from).map_err(|err| at(&from, err))
        }
        (None, text) => Ok(text.clone().unwrap_or_default().into_bytes()),
    }
}

/// The folder of the mock's covers, beside the entries' folders (no entry id is "art").
const ART_FOLDER: &str = "art";

/// The bytes `DeliverCover` gives an entry the scenario gave no art: not an image.
pub const PLACEHOLDER_COVER: &[u8] = b"ruya-platform-mock placeholder cover (not an image)";

/// `entry` gets a new cover of `bytes` under a token of its own (as GameData1's cover fetch: a
/// new file, a new token, the old file removed), written 0444 into the mock's art folder in `dir`.
fn give_cover(dir: &Path, entry: &mut MockEntry, bytes: &[u8]) -> io::Result<()> {
    use sha1::{Digest, Sha1};
    entry.covers += 1;
    let mut seed = Sha1::new();
    seed.update(entry.id.as_bytes());
    seed.update(entry.covers.to_le_bytes());
    seed.update(bytes);
    let digest = seed.finalize();
    let mut random = [0u8; ruya_ids::ART_TOKEN_BYTES];
    random.copy_from_slice(&digest[..ruya_ids::ART_TOKEN_BYTES]);
    let token = ruya_ids::art_token_from(random);
    let folder = dir.join(ART_FOLDER);
    std::fs::create_dir_all(&folder).map_err(|e| at(&folder, e))?;
    let name = ruya_ids::art_file_name(&entry.id, ArtRole::Cover, &token)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "no art file name"))?;
    let path = folder.join(name);
    std::fs::write(&path, bytes).map_err(|err| at(&path, err))?;
    read_only(&path)?;
    take_cover(dir, entry)?;
    entry.art = Some(token);
    Ok(())
}

/// `entry`'s cover file goes and its `art` is "" (a new cover's old file, `DeleteArtwork`); an
/// entry without one is left as it is.
fn take_cover(dir: &Path, entry: &mut MockEntry) -> io::Result<()> {
    if let Some(old) = entry
        .art
        .as_ref()
        .and_then(|old| ruya_ids::art_file_name(&entry.id, ArtRole::Cover, old))
    {
        let old = dir.join(ART_FOLDER).join(old);
        std::fs::remove_file(&old).map_err(|err| at(&old, err))?;
    }
    entry.art = None;
    Ok(())
}

/// The header the rule of `system` finds in the file `bytes`, and the SHA-1 of what follows it
/// (ADR-048 A23).
fn reading_of(systems: &Systems, system: &str, bytes: &[u8]) -> (u32, String) {
    let header = systems.header_len(system, bytes.len() as u64);
    let dump = ruya_systems::after_header(bytes, 0, header);
    // Below `ruya_systems::MAX_HEADER_MOD`: it fits.
    (header as u32, sha1_hex(dump))
}

/// The SHA-1 of `bytes` in lowercase hex, as GameData1's records spell it.
pub fn sha1_hex(bytes: &[u8]) -> String {
    use sha1::{Digest, Sha1};
    format!("{:x}", Sha1::digest(bytes))
}

/// `err` with the path it is about.
fn at(path: &Path, err: io::Error) -> io::Error {
    io::Error::new(err.kind(), format!("{}: {err}", path.display()))
}

impl MockGameData {
    /// Each entry in a line for the developer: its id (what `answer` and `launch` take), its primary
    /// SHA-1 (what a hash request sends), its system and its title.
    pub fn listing(&self) -> Vec<String> {
        let entries = self
            .entries
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        entries
            .iter()
            .map(|e| {
                let system = match e.system.as_str() {
                    "" => "(needs a system)",
                    system => system,
                };
                format!("{} sha1 {} {system} {:?}", e.id, e.sha1(), e.title)
            })
            .collect()
    }

    /// The collection of `entries` (a parsed scenario's), its files written into `dir`, which is
    /// the mock's own: whatever it held is removed first. A member's `file` is read relative to
    /// `base`, the scenario file's folder.
    pub fn new(dir: &Path, entries: &[ScenarioEntry], base: &Path) -> io::Result<MockGameData> {
        match std::fs::remove_dir_all(dir) {
            Ok(()) => {}
            Err(err) if err.kind() == io::ErrorKind::NotFound => {}
            Err(err) => return Err(at(dir, err)),
        }
        std::fs::create_dir_all(dir).map_err(|e| at(dir, e))?;
        let systems = image_systems().map_err(io::Error::other)?;
        let mut served = Vec::with_capacity(entries.len());
        for e in entries {
            let folder = dir.join(&e.id);
            std::fs::create_dir(&folder).map_err(|err| at(&folder, err))?;
            let mut members = Vec::with_capacity(e.members.len());
            let mut header = 0;
            for m in &e.members {
                let bytes = scenario_bytes(&m.file, &m.text, base)?;
                let path = folder.join(&m.name);
                std::fs::write(&path, &bytes).map_err(|err| at(&path, err))?;
                read_only(&path)?;
                // A set's member has no header (ADR-048 A23 point 3).
                let sha1 = if e.members.len() == 1 {
                    let reading = reading_of(&systems, &e.system, &bytes);
                    header = reading.0;
                    reading.1
                } else {
                    sha1_hex(&bytes)
                };
                members.push((m.name.clone(), bytes.len() as u64, sha1));
            }
            let mut entry = MockEntry {
                id: e.id.clone(),
                system: e.system.clone(),
                title: e.title(),
                region: e.region.clone(),
                primary: e.primary,
                discs: u32::try_from(e.discs).unwrap_or(u32::MAX),
                header,
                members,
                matched: None,
                art: None,
                cover: PLACEHOLDER_COVER.to_vec(),
                covers: 0,
                location: INTERNAL,
                available: true,
            };
            if let Some(art) = &e.art {
                entry.cover = scenario_bytes(&art.file, &art.text, base)?;
                let cover = entry.cover.clone();
                give_cover(dir, &mut entry, &cover)?;
            }
            served.push(entry);
        }
        let (announce, announced) = async_channel::unbounded();
        Ok(MockGameData {
            dir: dir.to_owned(),
            entries: Mutex::new(served),
            calls: AtomicU32::new(0),
            stall_ms: AtomicU32::new(0),
            manage: Mutex::new(MockManage {
                artwork: true,
                import_available: false,
                drive: MockDrive::None,
                jobs: Vec::new(),
                next_job: 1,
            }),
            announce,
            announced,
        })
    }

    /// How many calls the ROM door made (ListEntries and OpenEntry).
    pub fn calls(&self) -> u32 {
        self.calls.load(Ordering::SeqCst)
    }

    /// What this GameData1 announces, for the door's follower (`roms_manage_dbus::follow_gamedata`).
    pub fn announced(&self) -> async_channel::Receiver<Announced<OwnedVariant>> {
        self.announced.clone()
    }

    fn tell(&self, announced: Announced<OwnedVariant>) {
        // Unbounded, and the receiver lives as long as `self`: it cannot fail.
        let _ = self.announce.try_send(announced);
    }

    /// Takes the entry `id` out of the collection (its files stay); false when it holds none.
    pub fn remove(&self, id: &str) -> bool {
        self.delete(&[id.to_owned()]) == 1
    }

    /// The system of the entry `id`, "" when it needs one; `None` when there is no such entry.
    fn system_of(&self, id: &str) -> Option<String> {
        let entries = self.entries.lock().ok()?;
        let entry = entries.iter().find(|e| e.id == id)?;
        Some(entry.system.clone())
    }

    /// The member names OpenEntry opens for `id`, as GameData1's `served` finds the entry: one
    /// that needs a system (system "") is not served and answers `not-found`, like a missing id;
    /// one on a drive that is not there is `unavailable`.
    /// Off Linux nothing is opened (no fd type), so only the tests call it there.
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    fn served_members(&self, id: &str) -> Result<Vec<String>, GameDataStatus> {
        let entries = self.entries.lock().map_err(|_| GameDataStatus::Failed)?;
        let entry = entries
            .iter()
            .find(|e| e.id == id && !e.system.is_empty())
            .ok_or(GameDataStatus::NotFound)?;
        if !entry.available {
            return Err(GameDataStatus::Unavailable);
        }
        Ok(entry.members.iter().map(|m| m.0.clone()).collect())
    }

    /// `DeliverCover`: the entry `id` gets a new cover under a new token, announced as GameData1's
    /// cover fetch is (EntriesChanged `changed`): the bytes of `text` when it is not empty (this
    /// cover only; a later one with no text is the scenario's again), else its scenario art's
    /// bytes, else a placeholder. False when the collection holds no such entry.
    pub fn deliver_cover(&self, id: &str, text: &str) -> Result<bool, io::Error> {
        let Ok(mut entries) = self.entries.lock() else {
            return Err(io::Error::other("the collection's lock is poisoned"));
        };
        let Some(entry) = entries.iter_mut().find(|e| e.id == id) else {
            return Ok(false);
        };
        let bytes = if text.is_empty() {
            entry.cover.clone()
        } else {
            text.as_bytes().to_vec()
        };
        give_cover(&self.dir, entry, &bytes)?;
        drop(entries);
        eprintln!("ruya-platform-mock: entry {id} has a new cover");
        self.tell(Announced::EntriesChanged {
            added: Vec::new(),
            removed: Vec::new(),
            changed: vec![id.to_owned()],
            behind: Vec::new(),
        });
        Ok(true)
    }

    /// Takes the entries `ids` out of the collection, as GameData1's Delete (their files stay), and
    /// announces those it held (EntriesChanged `removed`): how many it took.
    pub fn delete(&self, ids: &[String]) -> usize {
        let Ok(mut entries) = self.entries.lock() else {
            return 0;
        };
        let gone: Vec<String> = entries
            .iter()
            .filter(|e| ids.contains(&e.id))
            .map(|e| e.id.clone())
            .collect();
        entries.retain(|e| !gone.contains(&e.id));
        drop(entries);
        for id in &gone {
            eprintln!("ruya-platform-mock: entry {id} removed from the collection");
        }
        if !gone.is_empty() {
            let n = gone.len();
            self.tell(Announced::EntriesChanged {
                added: Vec::new(),
                removed: gone,
                changed: Vec::new(),
                behind: Vec::new(),
            });
            return n;
        }
        0
    }

    fn with_manage<T>(&self, f: impl FnOnce(&mut MockManage) -> T) -> Result<T, GameDataStatus> {
        let mut m = self.manage.lock().map_err(|_| GameDataStatus::Failed)?;
        Ok(f(&mut m))
    }

    /// The shell's import for the profile `owner`: a new running job, announced; its id.
    pub fn start_import(&self, owner: &str) -> String {
        self.start(owner, ROM_IMPORT, INTERNAL)
    }

    /// The shell's move to `location` for the profile `owner`: a new running job, announced; its id.
    /// `InvalidArgument` when `location` is not one's id, `NotFound` when there is no such location, "" when the
    /// jobs could not be taken.
    pub fn start_move(&self, owner: &str, location: &str) -> Result<String, Status> {
        let has_drive = self.with_manage(|m| m.drive != MockDrive::None);
        let to = match (location, has_drive) {
            (INTERNAL, _) => INTERNAL,
            (DRIVE_LOCATION, Ok(true)) => DRIVE_LOCATION,
            (DRIVE_LOCATION, Err(_)) => return Err(Status::Failed),
            (id, _) if valid_entry_id(id) => return Err(Status::NotFound),
            _ => return Err(Status::InvalidArgument),
        };
        match self.start(owner, ROM_MOVE, to) {
            job if job.is_empty() => Err(Status::Failed),
            job => Ok(job),
        }
    }

    fn start(&self, owner: &str, kind: &'static str, location: &'static str) -> String {
        let job = self.with_manage(|m| {
            let job = MockJob {
                owner: owner.to_owned(),
                id: format!("job-{}", m.next_job),
                kind,
                location,
                from: match (kind, location) {
                    (ROM_MOVE, INTERNAL) => DRIVE_LOCATION,
                    (ROM_MOVE, _) => INTERNAL,
                    _ => "",
                },
                state: JobState::Running,
                status: String::new(),
                started: epoch_now(),
                finished: 0,
            };
            m.next_job += 1;
            let told = (job.id.clone(), job.owner.clone(), job.record());
            m.jobs.push(job);
            told
        });
        let Ok((id, owner, record)) = job else {
            return String::new();
        };
        eprintln!("ruya-platform-mock: {kind} {id} started for {owner}");
        self.tell(Announced::JobChanged { owner, job: record });
        id
    }

    /// The running job `id` ends with `status`, announced (`Ok(false)`: none runs of that id).
    fn end_job(&self, id: &str, status: &str) -> Result<bool, GameDataStatus> {
        let ended = self.with_manage(|m| {
            let job = m
                .jobs
                .iter_mut()
                .find(|j| j.id == id && j.state != JobState::Finished)?;
            job.state = JobState::Finished;
            job.status = status.to_owned();
            job.finished = epoch_now();
            Some((job.owner.clone(), job.record()))
        })?;
        let Some((owner, record)) = ended else {
            return Ok(false);
        };
        eprintln!("ruya-platform-mock: job {id} finished {status}");
        self.tell(Announced::JobChanged { owner, job: record });
        Ok(true)
    }

    /// `FinishJob`: the running job `id` ends `ok`, `failed` or `cancelled`.
    pub fn finish_job(&self, id: &str, status: &str) -> Status {
        if ![STATUS_OK, STATUS_FAILED, STATUS_CANCELLED].contains(&status) {
            return Status::InvalidArgument;
        }
        match self.end_job(id, status) {
            Ok(true) => Status::Ok,
            Ok(false) => Status::NotFound,
            Err(_) => Status::Failed,
        }
    }

    /// A drive came or the last one went: what ImportAvailable answers now, announced.
    pub fn set_import_available(&self, available: bool) -> Status {
        if self
            .with_manage(|m| m.import_available = available)
            .is_err()
        {
            return Status::Failed;
        }
        self.tell(Announced::ImportAvailableChanged(available));
        Status::Ok
    }

    /// `SetDriveLocation`: the location on a drive is `state` and holds the entry `id` alone ("" with
    /// `none`, which has no such location); what changed is announced.
    pub fn set_drive_location(&self, state: &str, id: &str) -> Status {
        let Some(drive) = MockDrive::parse(state) else {
            return Status::InvalidArgument;
        };
        if (drive == MockDrive::None) != id.is_empty() {
            return Status::InvalidArgument;
        }
        let Ok(mut entries) = self.entries.lock() else {
            return Status::Failed;
        };
        if !id.is_empty() && !entries.iter().any(|e| e.id == id) {
            return Status::NotFound;
        }
        let Ok(before) = self.with_manage(|m| std::mem::replace(&mut m.drive, drive)) else {
            return Status::Failed;
        };
        let mut moved = Vec::new();
        for entry in entries.iter_mut() {
            let on_drive = entry.id == id;
            let location = if on_drive { DRIVE_LOCATION } else { INTERNAL };
            if entry.location != location {
                entry.location = location;
                moved.push(entry.id.clone());
            }
            entry.available = !on_drive || drive != MockDrive::Absent;
        }
        drop(entries);
        if !moved.is_empty() {
            self.tell(Announced::EntriesChanged {
                added: Vec::new(),
                removed: Vec::new(),
                changed: moved,
                behind: Vec::new(),
            });
        }
        if before != drive {
            self.tell(Announced::LocationsChanged);
        }
        Status::Ok
    }

    /// The shell's AddLocation: the location on a drive is there, announced; one that is there stays as it is.
    fn add_drive(&self) -> Result<(), Status> {
        let before = self
            .with_manage(|m| std::mem::replace(&mut m.drive, MockDrive::Present))
            .map_err(|_| Status::Failed)?;
        if before != MockDrive::Present {
            self.tell(Announced::LocationsChanged);
        }
        Ok(())
    }

    /// The shell's RemoveLocation of `location`: its entry leaves the collection, both announced.
    fn remove_drive(&self, location: &str) -> Result<(), Status> {
        let has_drive = self.with_manage(|m| m.drive != MockDrive::None);
        if location != DRIVE_LOCATION || has_drive != Ok(true) {
            return Err(Status::NotFound);
        }
        let on_it: Vec<String> = match self.entries.lock() {
            Ok(entries) => entries
                .iter()
                .filter(|e| e.location == DRIVE_LOCATION)
                .map(|e| e.id.clone())
                .collect(),
            Err(_) => return Err(Status::Failed),
        };
        self.delete(&on_it);
        match self.set_drive_location("none", "") {
            Status::Ok => Ok(()),
            status => Err(status),
        }
    }

    /// GameData1's name gets a new owner (its state stays): the door re-reads.
    pub fn restart(&self) {
        eprintln!("ruya-platform-mock: GameData1 has a new owner");
        self.tell(Announced::Restarted);
    }

    /// Whether an import job runs (GameData1's FixMatch and SetSystem are `busy` then).
    fn importing(&self) -> Result<bool, GameDataStatus> {
        self.with_manage(|m| m.jobs.iter().any(|j| j.state != JobState::Finished))
    }
}

/// The record of `entries` (key, value) pairs whose values could be made (a text never fails).
fn record_of(entries: impl IntoIterator<Item = (&'static str, Variant<'static>)>) -> ManageRecord {
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedVariant::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

/// Every word of `query` (runs of letters and digits, case ignored) is in `title`.
fn holds_words(title: &str, query: &str) -> bool {
    let title = title.to_lowercase();
    query
        .to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .all(|w| title.contains(w))
}

impl GameDataManage for MockGameData {
    type Value = OwnedVariant;

    async fn manage_list(
        &self,
        filter: &ManageFilter,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<ManageRecord>, GameDataStatus> {
        let entries = self.entries.lock().map_err(|_| GameDataStatus::Failed)?;
        let takes = |e: &&MockEntry| {
            filter.system.as_ref().is_none_or(|s| *s == e.system)
                && filter.ids.as_ref().is_none_or(|l| l.contains(&e.id))
                && filter.location.as_deref().is_none_or(|l| l == e.location)
                && filter.state.as_deref().is_none_or(|s| match s {
                    "unidentified" => e.matched.is_none(),
                    "needs-system" => e.system.is_empty(),
                    _ => false,
                })
        };
        let mut page: Vec<&MockEntry> = entries.iter().filter(takes).collect();
        page.sort_by(|a, b| (&a.system, &a.title, &a.id).cmp(&(&b.system, &b.title, &b.id)));
        Ok(page
            .into_iter()
            .skip(offset as usize)
            .take(limit as usize)
            .map(MockEntry::manage_record)
            .collect())
    }

    async fn manage_systems(&self) -> Result<Vec<SystemCount>, GameDataStatus> {
        let systems = image_systems().map_err(|_| GameDataStatus::Failed)?;
        let entries = self.entries.lock().map_err(|_| GameDataStatus::Failed)?;
        Ok(systems
            .list()
            .iter()
            .map(|s| {
                let of: Vec<&MockEntry> = entries.iter().filter(|e| e.system == s.id).collect();
                let count = u32::try_from(of.len()).unwrap_or(u32::MAX);
                (
                    s.id.clone(),
                    s.name.clone(),
                    count,
                    of.iter().map(|e| e.bytes()).sum(),
                )
            })
            .collect())
    }

    async fn candidates(&self, id: &str, query: &str) -> Result<Vec<ManageRecord>, GameDataStatus> {
        let entries = self.entries.lock().map_err(|_| GameDataStatus::Failed)?;
        let e = entries
            .iter()
            .find(|e| e.id == id)
            .ok_or(GameDataStatus::NotFound)?;
        if !holds_words(&e.title, query) {
            return Ok(Vec::new());
        }
        let mut row = vec![
            ("match", Variant::from(e.sha1().to_owned())),
            ("title", Variant::from(e.title.clone())),
            ("system", Variant::from(e.system.clone())),
        ];
        if let Some(region) = &e.region {
            row.push(("region", Variant::from(region.clone())));
        }
        Ok(vec![record_of(row)])
    }

    async fn fix_match(&self, id: &str, fix: &Fix) -> Result<(), GameDataStatus> {
        if self.importing()? {
            return Err(GameDataStatus::Busy);
        }
        let mut entries = self.entries.lock().map_err(|_| GameDataStatus::Failed)?;
        let e = entries
            .iter_mut()
            .find(|e| e.id == id)
            .ok_or(GameDataStatus::NotFound)?;
        let changed = match fix {
            Fix::Match(m) if m.is_empty() => return Err(GameDataStatus::InvalidArgument),
            Fix::Match(m) if *m != e.sha1() => return Err(GameDataStatus::NotFound),
            Fix::Match(m) => e.matched.replace(m.clone()).as_ref() != Some(m),
            Fix::Title(t) => std::mem::replace(&mut e.title, t.clone()) != *t,
        };
        drop(entries);
        if changed {
            self.tell(Announced::EntriesChanged {
                added: Vec::new(),
                removed: Vec::new(),
                changed: vec![id.to_owned()],
                behind: Vec::new(),
            });
        }
        Ok(())
    }

    /// GameData1's rule (ADR-048 A36): an entry it has not is `not-found`, one of the same members
    /// (by their SHA-1s, in any order) as an entry of `system` is that one's `duplicate`; the
    /// others are filed, without their match and cover, and announced together. A single file has
    /// the header and SHA-1 of the rule of `system` there (A37; GameData1 has them in its index,
    /// the mock reads its small file again).
    async fn set_system(
        &self,
        ids: &[String],
        system: &str,
    ) -> Result<Vec<ManageRecord>, GameDataStatus> {
        if self.importing()? {
            return Err(GameDataStatus::Busy);
        }
        let systems = image_systems().map_err(|_| GameDataStatus::Failed)?;
        let mut entries = self.entries.lock().map_err(|_| GameDataStatus::Failed)?;
        let (mut kept, mut changed) = (Vec::new(), Vec::new());
        for id in ids {
            let refused = |reason: &str| {
                vec![
                    ("id", Variant::from(id.clone())),
                    ("reason", Variant::from(reason.to_owned())),
                ]
            };
            let Some(at) = entries.iter().position(|e| e.id == *id) else {
                kept.push(record_of(refused("not-found")));
                continue;
            };
            if entries[at].system == system {
                continue;
            }
            let reading = match entries[at].members.as_slice() {
                [(name, ..)] => match std::fs::read(self.dir.join(id).join(name)) {
                    Ok(bytes) => Some(reading_of(&systems, system, &bytes)),
                    Err(err) => {
                        eprintln!("ruya-platform-mock: the file of {id} is not read: {err}");
                        kept.push(record_of(refused("failed")));
                        continue;
                    }
                },
                _ => None,
            };
            let members = match &reading {
                Some((_, sha1)) => vec![sha1.as_str()],
                None => entries[at].member_sha1s(),
            };
            let twin = entries
                .iter()
                .filter(|e| e.system == system && e.member_sha1s() == members)
                .min_by(|a, b| a.id.cmp(&b.id));
            if let Some(twin) = twin {
                let mut row = refused("duplicate");
                row.push(("twin", Variant::from(twin.id.clone())));
                row.push(("twin_title", Variant::from(twin.title.clone())));
                kept.push(record_of(row));
                continue;
            }
            let entry = &mut entries[at];
            if let Err(err) = take_cover(&self.dir, entry) {
                eprintln!("ruya-platform-mock: the cover of {id} stayed: {err}");
                kept.push(record_of(refused("failed")));
                continue;
            }
            entry.system = system.to_owned();
            entry.matched = None;
            if let (Some((header, sha1)), [file]) = (reading, entry.members.as_mut_slice()) {
                entry.header = header;
                file.2 = sha1;
            }
            changed.push(id.clone());
        }
        drop(entries);
        if !changed.is_empty() {
            self.tell(Announced::EntriesChanged {
                added: Vec::new(),
                removed: Vec::new(),
                changed,
                behind: Vec::new(),
            });
        }
        Ok(kept)
    }

    async fn get_settings(&self) -> Result<ManageRecord, GameDataStatus> {
        let artwork = self.with_manage(|m| m.artwork)?;
        Ok(record_of([("artwork", Variant::from(artwork))]))
    }

    async fn set_setting(&self, setting: Setting) -> Result<(), GameDataStatus> {
        match setting {
            Setting::Artwork(on) => self.with_manage(|m| m.artwork = on),
        }
    }

    async fn list_jobs(&self) -> Result<Vec<(String, ManageRecord)>, GameDataStatus> {
        self.with_manage(|m| {
            m.jobs
                .iter()
                .map(|j| (j.owner.clone(), j.record()))
                .collect()
        })
    }

    /// GameData1's owner rule on the actor the door names (A12.1 point 5, A12.2 point 1).
    async fn cancel_job(&self, id: &str, actor: &Actor) -> Result<(), GameDataStatus> {
        if actor.profile.is_empty() {
            return Err(GameDataStatus::NotAllowed);
        }
        let owner = self.with_manage(|m| {
            m.jobs
                .iter()
                .find(|j| j.id == id)
                .map(|j| (j.owner.clone(), j.state))
        })?;
        let Some((owner, state)) = owner else {
            return Err(GameDataStatus::NotFound);
        };
        if !actor.admin && owner != actor.profile {
            return Err(GameDataStatus::NotAllowed);
        }
        if state != JobState::Finished {
            self.end_job(id, STATUS_CANCELLED)?;
        }
        Ok(())
    }

    async fn import_available(&self) -> Result<bool, GameDataStatus> {
        self.with_manage(|m| m.import_available)
    }

    async fn list_locations(&self) -> Result<Vec<ManageRecord>, GameDataStatus> {
        let entries = self.entries.lock().map_err(|_| GameDataStatus::Failed)?;
        let drive = self.with_manage(|m| m.drive)?;
        let present = drive != MockDrive::Absent;
        let read_only = drive == MockDrive::ReadOnly;
        let mut rows = vec![(INTERNAL, "", INTERNAL, true, false, MOCK_FREE, 0)];
        if drive != MockDrive::None {
            // GameData1: 0 while nothing can be written there.
            let free = if present && !read_only { MOCK_FREE } else { 0 };
            rows.push((
                DRIVE_LOCATION,
                "Mock drive",
                "drive",
                present,
                read_only,
                free,
                MOCK_DRIVE_SIZE,
            ));
        }
        let record = |(id, name, kind, present, read_only, free, size)| {
            let here = || entries.iter().filter(|e| e.location == id);
            let needs_system = here().filter(|e| e.system.is_empty()).count();
            let count = u32::try_from(here().count() - needs_system).unwrap_or(u32::MAX);
            let needs_system = u32::try_from(needs_system).unwrap_or(u32::MAX);
            record_of([
                ("id", Variant::from(id)),
                ("name", Variant::from(name)),
                ("kind", Variant::from(kind)),
                ("present", Variant::from(present)),
                ("read_only", Variant::from(read_only)),
                ("entries", Variant::from(count)),
                ("needs_system", Variant::from(needs_system)),
                (
                    "bytes",
                    Variant::from(here().map(MockEntry::bytes).sum::<u64>()),
                ),
                ("size", Variant::from(size)),
                ("free", Variant::from(free)),
            ])
        };
        Ok(rows.into_iter().map(record).collect())
    }

    /// As GameData1's DeleteArtwork: every cover file goes and every token with it, entries that
    /// need a system included; the entries that had one are announced (EntriesChanged `changed`),
    /// also when a file could not be removed (`failed`: what was removed stays removed).
    async fn delete_artwork(&self) -> Result<(), GameDataStatus> {
        let mut entries = self.entries.lock().map_err(|_| GameDataStatus::Failed)?;
        let mut changed = Vec::new();
        let mut failed = false;
        for entry in entries.iter_mut().filter(|e| e.art.is_some()) {
            match take_cover(&self.dir, entry) {
                Ok(()) => changed.push(entry.id.clone()),
                Err(err) => {
                    eprintln!("ruya-platform-mock: a cover of {} stayed: {err}", entry.id);
                    failed = true;
                }
            }
        }
        drop(entries);
        eprintln!(
            "ruya-platform-mock: the art of {} entries deleted",
            changed.len()
        );
        if !changed.is_empty() {
            self.tell(Announced::EntriesChanged {
                added: Vec::new(),
                removed: Vec::new(),
                changed,
                behind: Vec::new(),
            });
        }
        if failed {
            Err(GameDataStatus::Failed)
        } else {
            Ok(())
        }
    }
}

/// The mode the mock gives a member's file: 0444, readable and never writable (GameData1 hands out
/// files of its read-only view, ADR-048 A10 point 1).
#[cfg(unix)]
fn read_only(path: &Path) -> io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o444)).map_err(|e| at(path, e))
}

/// Off Unix the mock serves nothing (it cannot read a caller's pidfd); its tests write the files
/// only, and the temporary folder must stay removable.
#[cfg(not(unix))]
fn read_only(_path: &Path) -> io::Result<()> {
    Ok(())
}

impl MockGameData {
    /// What `Platform1Mock.StallGameData` set: how long an answer waits.
    async fn stall(&self) {
        let stall = self.stall_ms.load(Ordering::SeqCst);
        if stall > 0 {
            async_io::Timer::after(Duration::from_millis(stall.into())).await;
        }
    }
}

impl GameData for MockGameData {
    type Value = OwnedVariant;
    type Record = Dict;
    type Fd = BusFd;

    async fn list_entries(
        &self,
        filter: &Filter,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<Entry<Dict>>, GameDataStatus> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        self.stall().await;
        let entries = self.entries.lock().map_err(|_| GameDataStatus::Failed)?;
        // An entry that needs a system is in no ListEntries page (GameData1.xml).
        let takes = |e: &&MockEntry| {
            !e.system.is_empty()
                && filter.system.as_ref().is_none_or(|s| *s == e.system)
                && filter
                    .sha1s
                    .as_ref()
                    .is_none_or(|l| l.iter().any(|s| s == e.sha1()))
                && filter.ids.as_ref().is_none_or(|l| l.contains(&e.id))
        };
        Ok(entries
            .iter()
            .filter(takes)
            .skip(offset as usize)
            .take(limit as usize)
            .map(|e| Entry {
                id: e.id.clone(),
                system: e.system.clone(),
                sha1: e.sha1().to_owned(),
                record: e.record(),
            })
            .collect())
    }

    #[cfg(target_os = "linux")]
    async fn open_entry(
        &self,
        id: &str,
        _holder: &str,
    ) -> Result<Vec<(String, BusFd)>, GameDataStatus> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        let names = self.served_members(id)?;
        let folder = self.dir.join(id);
        names
            .into_iter()
            .map(|name| {
                let file = std::fs::File::open(folder.join(&name)).map_err(|err| {
                    eprintln!("ruya-platform-mock: {id}/{name} not opened: {err}");
                    GameDataStatus::Failed
                })?;
                Ok((name, BusFd::from(std::os::fd::OwnedFd::from(file))))
            })
            .collect()
    }

    /// No fd type off Linux: nothing is opened.
    #[cfg(not(target_os = "linux"))]
    async fn open_entry(
        &self,
        _id: &str,
        _holder: &str,
    ) -> Result<Vec<(String, BusFd)>, GameDataStatus> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        Err(GameDataStatus::Failed)
    }

    /// No move runs here, so nothing asks what is open.
    async fn set_held(&self, _holder: &str, _ids: &[String]) -> Result<(), GameDataStatus> {
        Ok(())
    }

    /// As GameData1's OpenArt: every entry of the collection is asked about, those that need a
    /// system included; one that is not there, has no cover or whose cover does not open is left
    /// out.
    #[cfg(target_os = "linux")]
    async fn open_art(&self, ids: &[String]) -> Result<Vec<Cover<BusFd>>, GameDataStatus> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        self.stall().await;
        let entries = self.entries.lock().map_err(|_| GameDataStatus::Failed)?;
        let cover = |id: &String| {
            let token = entries.iter().find(|e| e.id == *id)?.art.clone()?;
            let name = ruya_ids::art_file_name(id, ArtRole::Cover, &token)?;
            let file = std::fs::File::open(self.dir.join(ART_FOLDER).join(&name))
                .inspect_err(|err| eprintln!("ruya-platform-mock: {name} not opened: {err}"))
                .ok()?;
            Some(Cover {
                id: id.clone(),
                token,
                fd: BusFd::from(std::os::fd::OwnedFd::from(file)),
            })
        };
        Ok(ids.iter().filter_map(cover).collect())
    }

    /// No fd type off Linux: nothing is opened.
    #[cfg(not(target_os = "linux"))]
    async fn open_art(&self, _ids: &[String]) -> Result<Vec<Cover<BusFd>>, GameDataStatus> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        self.stall().await;
        Err(GameDataStatus::Failed)
    }
}

/// The scenario's apps as Library1.InstalledApps would list them: each in the build its
/// `.flatpak-info` names (`manager::image_launch_info`), an app of the image.
fn installed_apps(scenario: &Instances) -> AppList {
    let apps: Apps = scenario
        .apps
        .values()
        .map(|app| {
            let build = Build {
                commit: IMAGE_LAUNCH_COMMIT.to_owned(),
                maker: Some("image".to_owned()),
            };
            (app.app_id.clone(), Some(build))
        })
        .collect();
    AppList::new(move || {
        let apps = apps.clone();
        async move { Some(apps) }
    })
}

/// The one app every system of the mock has until `SetPlayApps` says otherwise.
pub const MOCK_EMULATOR: &str = "Mock Emulator";
/// `SetPlayApps`: this many titles at most, each of at most this many bytes.
const MAX_PLAY_APPS: usize = 16;
const MAX_PLAY_APP: usize = 128;

/// The apps of an item, by title, and the one a player chose ("" for none).
type AppsOf = (Vec<String>, String);

/// The mock's Library1 for the manager door: which apps play what (RUY-1817). A game has its
/// system's apps and the ports made for it, as Library1 has them (ADR-048 A13.2).
pub struct MockLibrary {
    gd: Arc<MockGameData>,
    /// By item, `system:<id>` or `rom:<entry id>`; a system not in it has [`MOCK_EMULATOR`], a game
    /// not in it has no port.
    apps: Mutex<BTreeMap<String, AppsOf>>,
    stopped: std::sync::atomic::AtomicBool,
}

/// An item as the mock knows it.
enum Played {
    System(String),
    /// The entry's system.
    Game(String),
}

impl MockLibrary {
    pub fn new(gd: Arc<MockGameData>) -> MockLibrary {
        MockLibrary {
            gd,
            apps: Mutex::default(),
            stopped: false.into(),
        }
    }

    /// `item` read as Library1 reads it.
    fn played(&self, item: &str) -> Result<Played, LibraryRefusal> {
        if let Some(system) = item.strip_prefix("system:") {
            let systems = image_systems().map_err(|_| LibraryRefusal::Failed)?;
            return if systems.contains(system) {
                Ok(Played::System(system.to_owned()))
            } else {
                Err(LibraryRefusal::Invalid)
            };
        }
        match item.strip_prefix("rom:") {
            Some(id) if valid_entry_id(id) => {
                let system = self.gd.system_of(id).filter(|system| !system.is_empty());
                system.map(Played::Game).ok_or(LibraryRefusal::Unknown)
            }
            _ => Err(LibraryRefusal::Invalid),
        }
    }

    /// `SetPlayApps`: the apps of `item` from now on.
    fn set(&self, item: &str, names: Vec<String>, chosen: &str) -> Status {
        let distinct: BTreeSet<&String> = names.iter().collect();
        let known = names.iter().any(|name| name == chosen);
        if names.len() > MAX_PLAY_APPS
            || distinct.len() != names.len()
            || names.iter().any(|name| arg(name, MAX_PLAY_APP).is_err())
            || !(chosen.is_empty() || known)
        {
            return Status::InvalidArgument;
        }
        match self.played(item) {
            Ok(Played::Game(_)) if !chosen.is_empty() => return Status::InvalidArgument,
            Ok(_) => {}
            Err(LibraryRefusal::Unknown) => return Status::NotFound,
            Err(LibraryRefusal::Invalid) => return Status::InvalidArgument,
            Err(LibraryRefusal::Failed) => return Status::Failed,
        }
        let Ok(mut apps) = self.apps.lock() else {
            return Status::Failed;
        };
        apps.insert(item.to_owned(), (names, chosen.to_owned()));
        Status::Ok
    }

    fn of_system(&self, system: &str) -> Result<AppsOf, LibraryRefusal> {
        let apps = self.apps.lock().map_err(|_| LibraryRefusal::Failed)?;
        let own = apps.get(&format!("system:{system}")).cloned();
        Ok(own.unwrap_or_else(|| (vec![MOCK_EMULATOR.to_owned()], String::new())))
    }

    /// The player's choice in the shell's picker for `system`: its first app that is not chosen
    /// yet. Without an app nothing changes.
    fn choose(&self, system: &str) {
        let Ok((names, chosen)) = self.of_system(system) else {
            return;
        };
        let next = names.iter().find(|name| **name != chosen).cloned();
        if let (Some(next), Ok(mut apps)) = (next, self.apps.lock()) {
            apps.insert(format!("system:{system}"), (names, next));
        }
    }
}

impl PlayWith for MockLibrary {
    async fn play_apps(&self, _profile: &str, item: &str) -> Result<PlayApps, LibraryRefusal> {
        if self.stopped.load(Ordering::Relaxed) {
            return Err(LibraryRefusal::Failed);
        }
        let (system, ported) = match self.played(item)? {
            Played::System(system) => (system, false),
            Played::Game(system) => {
                let apps = self.apps.lock().map_err(|_| LibraryRefusal::Failed)?;
                let ported = apps.get(item).is_some_and(|(ports, _)| !ports.is_empty());
                (system, ported)
            }
        };
        let (names, chosen) = self.of_system(&system)?;
        let default = match &names[..] {
            _ if !chosen.is_empty() => Some((chosen, true)),
            [only] => Some((only.clone(), false)),
            _ => None,
        };
        Ok(PlayApps {
            installed: ported || !names.is_empty(),
            default: default.map(|(name, chosen)| DefaultApp { name, chosen }),
        })
    }
}

/// Everything the mock serves: Lifecycle (the service's bodies, with the faults the control
/// interface sets), the service's own Manage (unchecked, as its `--session`), Players over its seats, Roms and RomsManage
/// over the mock's collection and SavesManage over its saves at `/org/ruyaos/Platform1`, and the control interface at
/// [`MOCK_PATH`]. One constructor, so the contract test checks exactly what the binary serves.
/// `opened` is for `roms_dbus::watch_requests`, which the binary runs, as it runs the door's one
/// follower of GameData1 over the collection's announcements (`MockGameData::announced`) and that of Saves1 over
/// `saves` (`MockSaves::announced`).
pub struct Objects {
    pub lifecycle: MockLifecycle,
    pub manage: ManageIface<MockGameData>,
    pub players: PlayersIface,
    pub roms: RomsIface<MockGameData>,
    pub roms_manage: RomsManageIface<MockGameData, MockLibrary>,
    pub saves_manage: SavesManageIface<MockSaves, MockLibrary>,
    pub control: MockIface,
    pub saves: Arc<MockSaves>,
    pub opened: async_channel::Receiver<()>,
}

impl Objects {
    /// `after` runs the ROM door's work after a reply (the binary runs it).
    pub fn new(
        core: Shared,
        scenario: Arc<Instances>,
        gd: Arc<MockGameData>,
        after: Arc<Executor<'static>>,
    ) -> Objects {
        let faults = Faults::default();
        let checks = Checks {
            enforce: false,
            shell_uid: None,
        };
        let (wake, opened) = async_channel::bounded(1);
        let apps = Arc::new(installed_apps(&scenario));
        let library = Arc::new(MockLibrary::new(gd.clone()));
        let saves = Arc::new(MockSaves::new(&scenario.profile));
        Objects {
            lifecycle: MockLifecycle::new(core.clone(), faults.clone()),
            manage: ManageIface::new(
                core.clone(),
                checks,
                gd.clone(),
                apps.clone(),
                after.clone(),
            ),
            players: PlayersIface::new(core.clone(), after.clone()),
            roms: RomsIface::new(core.clone(), gd.clone(), apps, after.clone(), wake.clone()),
            roms_manage: RomsManageIface::new(
                core.clone(),
                gd.clone(),
                library.clone(),
                after,
                wake,
            ),
            saves_manage: SavesManageIface::new(core.clone(), saves.clone(), library.clone()),
            control: MockIface::new(core, scenario, faults, gd, library, saves.clone()),
            saves,
            opened,
        }
    }
}

/// `org.ruyaos.Platform1Mock` (module doc).
pub struct MockIface {
    core: Shared,
    scenario: Arc<Instances>,
    faults: Faults,
    gd: Arc<MockGameData>,
    library: Arc<MockLibrary>,
    saves: Arc<MockSaves>,
}

impl MockIface {
    pub fn new(
        core: Shared,
        scenario: Arc<Instances>,
        faults: Faults,
        gd: Arc<MockGameData>,
        library: Arc<MockLibrary>,
        saves: Arc<MockSaves>,
    ) -> MockIface {
        MockIface {
            core,
            scenario,
            faults,
            gd,
            library,
            saves,
        }
    }

    fn switch(&self, profile_id: &str) -> Status {
        let Ok(profile) = arg(profile_id, MAX_PROFILE_ID) else {
            return Status::InvalidArgument;
        };
        if !self.scenario.profiles.contains(profile) {
            return Status::InvalidArgument;
        }
        let Ok(mut door) = self.core.lock() else {
            return Status::Failed;
        };
        // As on a console the next one signs in on an empty table (Input1's seats); the same one again
        // changes nothing.
        if door.active() != profile {
            self.scenario.change_seats(|seats| {
                let stopped = seats.stopped;
                *seats = MockSeats::signed_in(profile);
                seats.stopped = stopped;
                true
            });
        }
        door.follow_profiles(self.scenario.directory_now(), profile, Instant::now());
        players::set_seats(&mut door, self.scenario.seats_now());
        eprintln!("ruya-platform-mock: {profile} is the active profile");
        Status::Ok
    }

    /// A change of the seats, and the door reads them as it reads Input1 after a PlayersChanged.
    fn sit(&self, change: impl FnOnce(&mut MockSeats) -> bool) -> Status {
        let status = self.scenario.change_seats(change);
        with(&self.core, |door| {
            players::set_seats(door, self.scenario.seats_now())
        });
        status
    }

    /// [`MockIface::sit`] for the control interface: who follows the players is told.
    async fn seats(
        &self,
        conn: &Connection,
        change: impl FnOnce(&mut MockSeats) -> bool,
    ) -> String {
        let status = self.sit(change);
        send_players_changed(&self.core, conn).await;
        status.as_str().to_owned()
    }

    /// `SetAdmin`: the profile's role changes and the service follows it at once, the active
    /// profile kept.
    fn change_role(&self, profile_id: &str, admin: bool) -> Status {
        let Ok(profile) = arg(profile_id, MAX_PROFILE_ID) else {
            return Status::InvalidArgument;
        };
        if !self.scenario.set_admin(profile, admin) {
            return Status::InvalidArgument;
        }
        let Ok(mut door) = self.core.lock() else {
            return Status::Failed;
        };
        let active = door.active().to_owned();
        door.follow_profiles(self.scenario.directory_now(), &active, Instant::now());
        let role = if admin {
            "an admin"
        } else {
            "a standard profile"
        };
        eprintln!("ruya-platform-mock: {profile} is {role}");
        Status::Ok
    }

    /// `StartJob`: an import the shell started for `profile_id` from its own sheet; its job id.
    fn import_for(&self, profile_id: &str) -> (Status, String) {
        match arg(profile_id, MAX_PROFILE_ID) {
            Ok(profile) if self.scenario.profiles.contains(profile) => {
                match self.gd.start_import(profile) {
                    job if job.is_empty() => (Status::Failed, job),
                    job => (Status::Ok, job),
                }
            }
            _ => (Status::InvalidArgument, String::new()),
        }
    }

    /// `StartMove`: a move the shell started for `profile_id`; its job id.
    fn move_for(&self, profile_id: &str, location: &str) -> (Status, String) {
        let args = (
            arg(profile_id, MAX_PROFILE_ID),
            arg(location, crate::limits::MAX_ROM_ID),
        );
        match args {
            (Ok(profile), Ok(location)) if self.scenario.profiles.contains(profile) => {
                match self.gd.start_move(profile, location) {
                    Ok(job) => (Status::Ok, job),
                    Err(status) => (status, String::new()),
                }
            }
            _ => (Status::InvalidArgument, String::new()),
        }
    }

    /// `RemoveEntry`: the entry `id` leaves the collection, as a deletion would take it.
    fn remove(&self, id: &str) -> Status {
        match arg(id, crate::limits::MAX_ROM_ID) {
            Ok(id) if valid_entry_id(id) => {
                if self.gd.remove(id) {
                    Status::Ok
                } else {
                    Status::NotFound
                }
            }
            _ => Status::InvalidArgument,
        }
    }

    /// `DeliverCover`: the entry `id` gets a new cover (of the bytes of `text` when given),
    /// announced.
    fn cover(&self, id: &str, text: &str) -> Status {
        match (
            arg(id, crate::limits::MAX_ROM_ID),
            arg_or_empty(text, MAX_COVER_TEXT),
        ) {
            (Ok(id), Ok(text)) if valid_entry_id(id) => match self.gd.deliver_cover(id, text) {
                Ok(true) => Status::Ok,
                Ok(false) => Status::NotFound,
                Err(err) => {
                    eprintln!("ruya-platform-mock: no cover for {id}: {err}");
                    Status::Failed
                }
            },
            _ => Status::InvalidArgument,
        }
    }

    /// The name and the current instance scope of the scenario app `app` ("" the default app).
    fn named(&self, app: &str) -> Option<(String, ScenarioApp, String)> {
        let name = arg_or_empty(app, MAX_APP_ID).ok()?;
        let found = self.scenario.app(name)?;
        let scope = found.scope()?;
        Some((name.to_owned(), found, scope))
    }

    /// `Fire`: `notify` sends the event for the app's current scope and answers as
    /// `NotifyLifecycle` does. An "ended" it took ends the app's run: its next run is a new
    /// instance with a new scope (`Instances`), as a console's next start of an app is.
    async fn fire_with<F: std::future::Future<Output = Status>>(
        &self,
        app: &str,
        event: &str,
        value_ms: u64,
        notify: impl FnOnce(String) -> F,
    ) -> Status {
        let Some((name, _, scope)) = self.named(app) else {
            return Status::InvalidArgument;
        };
        let status = notify(scope).await;
        if status == Status::Ok && Event::parse(event, value_ms) == Ok(Event::Ended) {
            self.scenario.end_run(&name);
        }
        status
    }

    /// `Launch` without the signals: GrantLaunch for the app's current scope, and the lookup it
    /// leaves for a request that waited for the record.
    fn grant(&self, app: &str, rom_id: &str) -> (Status, Option<roms::Lookup>) {
        let Some((_, found, scope)) = self.named(app) else {
            return (Status::InvalidArgument, None);
        };
        with(&self.core, |door| {
            roms::grant_launch(door, &self.scenario.profile, &found.app_id, &scope, rom_id)
        })
        .unwrap_or((Status::Failed, None))
    }

    /// `EndLaunch` without the signals: Manage's EndLaunch for the app's current scope. The
    /// instance lives on (its Lifecycle registration stays), so its run does not end.
    fn finish(&self, app: &str) -> Status {
        let Some((_, _, scope)) = self.named(app) else {
            return Status::InvalidArgument;
        };
        with(&self.core, |door| {
            roms::end_launch(door, &self.scenario.profile, &scope)
        })
        .unwrap_or(Status::Failed)
    }

    /// `AnswerManage`: with "ok", a delete takes the request's entries out (announced), a
    /// start-import and a move start a job for the request's profile, an add-location and a
    /// remove-location change the mock's one drive, a choose-default-app chooses the
    /// system's next app and a play changes nothing (the launch is the shell's); then the door's `answer`, as
    /// Manage.AnswerManage. The answer's status and the job ("" for none); a location the mock has not is
    /// `not-found`, and the request stays open.
    fn answer(&self, request: &str, status: &str) -> (Status, String) {
        let Ok(request) = arg(request, crate::limits::MAX_REQUEST) else {
            return (Status::InvalidArgument, String::new());
        };
        let pending = with(&self.core, |door| {
            roms_manage::list_manage_requests(door).unwrap_or_default()
        })
        .unwrap_or_default();
        let Some(p) = pending.into_iter().find(|p| p.request == request) else {
            return (Status::InvalidArgument, String::new());
        };
        let mut job = String::new();
        if status == Status::Ok.as_str() {
            let location = match p.args.get("location") {
                Some(ArgValue::Str(id)) => id.as_str(),
                _ => "",
            };
            let changed = match p.action.as_str() {
                "move" => self.gd.start_move(&p.profile, location).map(|id| job = id),
                "add-location" => self.gd.add_drive(),
                "remove-location" => self.gd.remove_drive(location),
                _ => Ok(()),
            };
            if let Err(status) = changed {
                return (status, String::new());
            }
            match (p.action.as_str(), p.args.values().next()) {
                ("delete", Some(ArgValue::Strs(ids))) => {
                    self.gd.delete(ids);
                }
                ("choose-default-app", Some(ArgValue::Str(system))) => self.library.choose(system),
                ("start-import", _) => job = self.gd.start_import(&p.profile),
                // Anything else, a play included, has no GameData1 side: the shell starts the
                // game (RUY-1416), and the mock's collection and jobs stay as they are.
                _ => {}
            }
        }
        // The shell's stand-in, as Manage is unchecked on the session bus (`Manager::of(None)`).
        let answered = with(&self.core, |door| {
            roms_manage::answer(door, request, status, &job, Manager::Shell)
        })
        .unwrap_or(Status::Failed);
        (answered, job)
    }

    fn set_fault(&self, member: &str, status: &str) -> Status {
        let (Ok(member), Ok(status)) = (arg(member, MAX_STATUS), arg_or_empty(status, MAX_STATUS))
        else {
            return Status::InvalidArgument;
        };
        if !FAULTABLE.contains(&member) {
            return Status::InvalidArgument;
        }
        let Ok(mut faults) = self.faults.lock() else {
            return Status::Failed;
        };
        if status.is_empty() {
            faults.remove(member);
            eprintln!("ruya-platform-mock: {member} answers for real again");
        } else {
            faults.insert(member.to_owned(), status.to_owned());
            eprintln!("ruya-platform-mock: {member} answers {status:?} (a fault)");
        }
        Status::Ok
    }
}

#[interface(name = "org.ruyaos.Platform1Mock")]
impl MockIface {
    async fn fire(
        &self,
        app: &str,
        event: &str,
        value_ms: u64,
        #[zbus(connection)] conn: &Connection,
    ) -> String {
        self.fire_with(app, event, value_ms, |scope| async move {
            notify_lifecycle::<MockGameData>(
                &self.core,
                conn,
                &self.scenario.profile,
                &scope,
                event,
                value_ms,
            )
            .await
        })
        .await
        .as_str()
        .to_owned()
    }

    /// `Launch`: the console started the scenario app `app` with the ROM `rom_id` (Manage's
    /// GrantLaunch for that app's scope, through the same code and with the same answer).
    async fn launch(
        &self,
        app: &str,
        rom_id: &str,
        #[zbus(connection)] conn: &Connection,
    ) -> String {
        let (status, lookup) = self.grant(app, rom_id);
        send_pending::<MockGameData>(&self.core, conn).await;
        if let Some(lookup) = lookup {
            run_lookup(&self.core, &*self.gd, conn, lookup).await;
        }
        status.as_str().to_owned()
    }

    /// `EndLaunch`: the launch of the scenario app `app` ended (Manage's EndLaunch for that app's
    /// scope, through the same code and with the same answer).
    async fn end_launch(&self, app: &str, #[zbus(connection)] conn: &Connection) -> String {
        let status = self.finish(app);
        send_pending::<MockGameData>(&self.core, conn).await;
        status.as_str().to_owned()
    }

    /// The active profile changes as Profiles1's would; the ROM doors' requests of the profile that
    /// left end (their notices are sent, as the service's `watch_profiles` sends them).
    async fn switch_profile(
        &self,
        profile_id: &str,
        #[zbus(connection)] conn: &Connection,
    ) -> String {
        let status = self.switch(profile_id);
        send_pending::<MockGameData>(&self.core, conn).await;
        send_manage_pending(&self.core, conn).await;
        send_players_changed(&self.core, conn).await;
        status.as_str().to_owned()
    }

    async fn join_player(
        &self,
        slot: u32,
        profile_id: &str,
        #[zbus(connection)] conn: &Connection,
    ) -> String {
        let player = ScenarioPlayer {
            slot,
            profile: profile_id.to_owned(),
        };
        let exists = self.scenario.profiles.contains(profile_id);
        self.seats(conn, |seats| exists && seats.join(&player))
            .await
    }

    async fn leave_player(&self, slot: u32, #[zbus(connection)] conn: &Connection) -> String {
        self.seats(conn, |seats| seats.leave(slot)).await
    }

    async fn set_away(
        &self,
        slot: u32,
        away: bool,
        #[zbus(connection)] conn: &Connection,
    ) -> String {
        self.seats(conn, |seats| seats.set_away(slot, away)).await
    }

    async fn stop_input(&self, stopped: bool, #[zbus(connection)] conn: &Connection) -> String {
        self.seats(conn, |seats| {
            seats.stopped = stopped;
            true
        })
        .await
    }

    async fn set_admin(&self, profile_id: &str, admin: bool) -> String {
        self.change_role(profile_id, admin).as_str().to_owned()
    }

    async fn start_job(&self, profile_id: &str) -> (String, String) {
        let (status, job) = self.import_for(profile_id);
        (status.as_str().to_owned(), job)
    }

    async fn start_move(&self, profile_id: &str, location: &str) -> (String, String) {
        let (status, job) = self.move_for(profile_id, location);
        (status.as_str().to_owned(), job)
    }

    async fn fault(&self, member: &str, status: &str) -> String {
        self.set_fault(member, status).as_str().to_owned()
    }

    async fn game_data_calls(&self) -> (String, u32) {
        (Status::Ok.as_str().to_owned(), self.gd.calls())
    }

    async fn stall_game_data(&self, ms: u32) -> String {
        if ms > MAX_STALL_MS {
            return Status::InvalidArgument.as_str().to_owned();
        }
        self.gd.stall_ms.store(ms, Ordering::SeqCst);
        Status::Ok.as_str().to_owned()
    }

    async fn remove_entry(&self, id: &str) -> String {
        self.remove(id).as_str().to_owned()
    }

    async fn deliver_cover(&self, id: &str, text: &str) -> String {
        self.cover(id, text).as_str().to_owned()
    }

    /// The shell's answer to a manage request, its GameData1 side carried out first (the XML).
    async fn answer_manage(
        &self,
        request: &str,
        status: &str,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, String) {
        let (status, job) = self.answer(request, status);
        send_manage_pending(&self.core, conn).await;
        (status.as_str().to_owned(), job)
    }

    async fn finish_job(&self, job: &str, status: &str) -> String {
        let status = match (arg(job, crate::limits::MAX_JOB_ID), arg(status, MAX_STATUS)) {
            (Ok(job), Ok(status)) => self.gd.finish_job(job, status),
            _ => Status::InvalidArgument,
        };
        status.as_str().to_owned()
    }

    async fn set_import_available(&self, available: bool) -> String {
        self.gd.set_import_available(available).as_str().to_owned()
    }

    async fn set_drive_location(&self, state: &str, id: &str) -> String {
        let status = match (arg(state, MAX_STATUS), id) {
            (Ok(state), "") => self.gd.set_drive_location(state, ""),
            (Ok(state), id) if valid_entry_id(id) => self.gd.set_drive_location(state, id),
            _ => Status::InvalidArgument,
        };
        status.as_str().to_owned()
    }

    async fn set_play_apps(&self, item: &str, names: Vec<String>, chosen: &str) -> String {
        self.library.set(item, names, chosen).as_str().to_owned()
    }

    async fn stop_library(&self, stopped: bool) -> String {
        self.library.stopped.store(stopped, Ordering::Relaxed);
        Status::Ok.as_str().to_owned()
    }

    async fn restart_game_data(&self) -> String {
        self.gd.restart();
        Status::Ok.as_str().to_owned()
    }

    async fn restart_saves(&self) -> String {
        self.saves.restart();
        Status::Ok.as_str().to_owned()
    }

    async fn set_saves_state(&self, state: &str, on: bool) -> String {
        self.saves.set_state(state, on).as_str().to_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::identity::{identify, Caller, Identity, NotAnApp};
    use std::collections::HashMap;

    const SCENARIO: &str = r#"{
        "profile": "p1",
        "profiles": ["p1", "p2"],
        "default_app": "demo",
        "apps": {
            "demo": {"app_id": "org.ruyaos.samples.PlatformDemo", "instance": "1"},
            "other": {"app_id": "org.example.Other", "instance": "22"}
        }
    }"#;

    /// pid -> (environ, uid); every pidfd names the pid `fd - 100`.
    #[derive(Default)]
    struct FakeProcesses(HashMap<u32, (Vec<u8>, u32)>);

    struct FakePidfd(i32);

    impl OpenedPidfd for FakePidfd {
        fn number(&self) -> i32 {
            self.0
        }
    }

    impl Processes for FakeProcesses {
        fn pidfd_pid(&self, pidfd: i32) -> Option<i32> {
            Some(pidfd - 100)
        }
        fn environ(&self, pid: u32) -> io::Result<Vec<u8>> {
            self.0
                .get(&pid)
                .map(|p| p.0.clone())
                .ok_or_else(|| io::ErrorKind::NotFound.into())
        }
        fn uid(&self, pid: u32) -> io::Result<u32> {
            self.0
                .get(&pid)
                .map(|p| p.1)
                .ok_or_else(|| io::ErrorKind::NotFound.into())
        }
        fn open_pidfd(&self, pid: u32) -> Option<Box<dyn OpenedPidfd>> {
            self.0.get(&pid)?;
            Some(Box::new(FakePidfd(100 + pid as i32)))
        }
    }

    fn world() -> (ScenarioProcfs, ScenarioUsers) {
        let scenario = Arc::new(Instances::new(Scenario::parse(SCENARIO).expect("valid")));
        let mut p = FakeProcesses::default();
        p.0.insert(10, (b"HOME=/home/dev\0PATH=/usr/bin\0".to_vec(), 1000));
        p.0.insert(11, (b"RUYA_MOCK_APP=other\0".to_vec(), 1000));
        p.0.insert(12, (b"RUYA_MOCK_APP=missing\0".to_vec(), 1000));
        p.0.insert(13, (b"XRUYA_MOCK_APP=other\0".to_vec(), 1000));
        let users = ScenarioUsers {
            profile: scenario.profile.clone(),
        };
        (ScenarioProcfs::new(scenario, Box::new(p)), users)
    }

    fn who(pid: u32) -> Result<Identity, NotAnApp> {
        who_by(1000, pid, Some(100 + pid as i32))
    }

    /// Who the caller of these credentials is.
    fn who_by(uid: u32, pid: u32, pidfd: Option<i32>) -> Result<Identity, NotAnApp> {
        let (procfs, users) = world();
        let caller = Caller {
            name: ":1.7",
            uid: Some(uid),
            pid: Some(pid),
            pidfd,
        };
        identify(&procfs, &users, &caller, |p| p == "p1" || p == "p2")
    }

    #[test]
    fn on_a_bus_without_pidfds_the_mock_opens_the_callers_own() {
        for pid in [10, 11, 13] {
            assert_eq!(who_by(1000, pid, None), who(pid), "pid {pid}");
            assert!(who(pid).is_ok(), "pid {pid}");
        }
        // The rest of the recipe holds: a name the scenario lacks, a process of another user (a
        // reused pid), a process that has gone.
        assert_eq!(who_by(1000, 12, None), Err(NotAnApp::NoFlatpakInfo));
        assert_eq!(
            who_by(1001, 10, None),
            Err(NotAnApp::FlatpakInfoUnreadable(FileError::NotOwned))
        );
        assert_eq!(who_by(1000, 99, None), Err(NotAnApp::NoCredentials));
        // The bus's own pidfd is never replaced.
        assert_eq!(who_by(1000, 10, Some(111)), Err(NotAnApp::ProcessGone));
    }

    #[test]
    fn a_process_without_the_variable_is_the_default_app() {
        assert_eq!(
            who(10),
            Ok(Identity {
                app_id: "org.ruyaos.samples.PlatformDemo".into(),
                instance_id: "1".into(),
                scope: "app-flatpak-org.ruyaos.samples.PlatformDemo-1.scope".into(),
                uid: 1000,
                profile: "p1".into(),
                instance: crate::identity::parse_flatpak_info(
                    image_launch_info("org.ruyaos.samples.PlatformDemo", "1", &[]).as_bytes()
                )
                .expect("a flatpak-info")
                .instance,
            })
        );
    }

    #[test]
    fn the_variable_picks_the_app() {
        let id = who(11).expect("an app");
        assert_eq!(
            (id.app_id.as_str(), id.instance_id.as_str()),
            ("org.example.Other", "22")
        );
        // Only the exact variable name counts.
        assert_eq!(
            who(13).expect("an app").app_id,
            "org.ruyaos.samples.PlatformDemo"
        );
    }

    #[test]
    fn an_app_the_scenario_lacks_is_an_unsandboxed_caller() {
        assert_eq!(who(12), Err(NotAnApp::NoFlatpakInfo));
        // A process whose environment cannot be read is not an app either.
        assert_eq!(who(14), Err(NotAnApp::NoFlatpakInfo));
    }

    #[test]
    fn without_a_default_app_a_plain_process_is_not_an_app() {
        let mut s = Scenario::parse(SCENARIO).expect("valid");
        s.default_app = None;
        let mut p = FakeProcesses::default();
        p.0.insert(10, (Vec::new(), 1000));
        let procfs = ScenarioProcfs::new(Arc::new(Instances::new(s)), Box::new(p));
        let Ok(Reply::Files(files)) = procfs.caller_files(110, 1000) else {
            panic!("the files of pid 10");
        };
        assert_eq!(files.info, Err(FileError::Missing));
    }

    #[test]
    fn another_uids_request_is_not_owned() {
        let (procfs, _) = world();
        let Ok(Reply::Files(files)) = procfs.caller_files(110, 1001) else {
            panic!("the files of pid 10");
        };
        assert_eq!(files.info, Err(FileError::NotOwned));
    }

    #[test]
    fn the_pidfd_is_the_real_check() {
        let (procfs, users) = world();
        // A pidfd that names another process: the recipe refuses it, scenario or not.
        let caller = Caller {
            name: ":1.7",
            uid: Some(1000),
            pid: Some(10),
            pidfd: Some(111),
        };
        assert_eq!(
            identify(&procfs, &users, &caller, |_| true),
            Err(NotAnApp::ProcessGone)
        );
    }

    /// The files a developer starts with (`scenarios/`): each loads as it is, says how it is
    /// started, and needs no file beside it.
    #[test]
    fn the_ready_scenarios_load_and_say_how_they_are_started() {
        let ready = [
            ("saves.json", include_str!("../scenarios/saves.json")),
            ("roms.json", include_str!("../scenarios/roms.json")),
            ("players.json", include_str!("../scenarios/players.json")),
        ];
        for (name, text) in ready {
            let scenario = Scenario::parse(text).unwrap_or_else(|err| panic!("{name}: {err}"));
            let command = format!(" ./ruya-platform-mock --scenario scenarios/{name}");
            assert!(
                scenario.comment.iter().any(|l| l.ends_with(&command)),
                "{name}"
            );
            // One way to name the program, the one the shell finds in its folder.
            for line in &scenario.comment {
                assert_eq!(
                    line.matches("ruya-platform-mock").count(),
                    line.matches("./ruya-platform-mock").count(),
                    "{name}: {line}"
                );
            }
            let dir = tempfile::tempdir().expect("temp dir");
            let gd = MockGameData::new(&dir.path().join("roms"), &scenario.entries, dir.path())
                .unwrap_or_else(|err| panic!("{name}: {err}"));
            let ids: Vec<&str> = scenario.entries.iter().map(|e| e.id.as_str()).collect();
            let listed = gd.listing();
            assert_eq!(listed.len(), ids.len(), "{name}");
            for (line, id) in listed.iter().zip(ids) {
                assert!(line.starts_with(id), "{name}: {line}");
            }
        }
    }

    #[test]
    fn the_listing_has_each_entrys_id_and_primary_sha1() {
        let scenario = Scenario::parse(include_str!("../scenarios/roms.json")).expect("valid");
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = MockGameData::new(&dir.path().join("roms"), &scenario.entries, dir.path())
            .expect("served");
        // The SHA-1s are sha1sum's of "the bytes of One File", "the data track" and "disc one": a
        // set's is its primary's, never its descriptor's.
        assert_eq!(
            gd.listing(),
            [
                "11111111111111111111111111111111 sha1 d08e0df549ca7cf74f095aeeb6cd1b852d5fc829 nes \"One File\"",
                "22222222222222222222222222222222 sha1 11225c775054fac7b1fc291c865bd1013c9b7e2b psx \"Two Tracks\"",
                "33333333333333333333333333333333 sha1 716099804962b470a349f1b3af804b9bd20cacb4 psx \"Two Discs\"",
            ]
        );
    }

    #[test]
    fn every_caller_is_the_scenario_profile() {
        let users = ScenarioUsers {
            profile: "p2".into(),
        };
        assert_eq!(users.name_of(1000).as_deref(), Some("ruya-p2"));
        assert_eq!(users.name_of(0).as_deref(), Some("ruya-p2"));
    }

    #[test]
    fn environ_values() {
        let env = b"A=1\0RUYA_MOCK_APP=x\0B=\0";
        assert_eq!(env_value(env, "RUYA_MOCK_APP"), Some("x"));
        assert_eq!(env_value(env, "B"), Some(""));
        assert_eq!(env_value(env, "C"), None);
        assert_eq!(env_value(b"", "A"), None);
    }

    #[test]
    fn a_bad_scenario_is_refused_with_its_reason() {
        let base: serde_json::Value = serde_json::from_str(SCENARIO).expect("json");
        let with = |key: &str, value: serde_json::Value| {
            let mut v = base.clone();
            v[key] = value;
            Scenario::parse(&v.to_string()).expect_err("refused")
        };
        assert!(with("profile", "p9".into()).contains("not in profiles"));
        assert!(with("active", "p9".into()).contains("not in profiles"));
        assert!(with("default_app", "nope".into()).contains("not in apps"));
        assert!(with("profiles", serde_json::json!(["p1", "bad id"])).contains("not a profile id"));
        assert!(with("admins", serde_json::json!(["p9"])).contains("not in profiles"));
        assert!(with(
            "apps",
            serde_json::json!({"a": {"app_id": "Racer", "instance": "1"}})
        )
        .contains("not an app id"));
        assert!(with(
            "apps",
            serde_json::json!({"a": {"app_id": "org.a.B", "instance": "x"}})
        )
        .contains("not an instance id"));
        assert!(with("extra", 1.into()).contains("not a scenario"));
        for colors in [
            serde_json::json!({"p9": "red"}),
            serde_json::json!({"p1": "mauve"}),
        ] {
            assert!(with("colors", colors).starts_with("colors: "));
        }
        for players in [
            serde_json::json!([{"slot": 1, "profile": "p2"}]),
            serde_json::json!([{"slot": 5, "profile": "p2"}]),
            serde_json::json!([{"slot": 2, "profile": "p1"}]),
            serde_json::json!([{"slot": 2, "profile": "p9"}]),
            serde_json::json!([{"slot": 2, "profile": "p2"}, {"slot": 3, "profile": "p2"}]),
        ] {
            let why = with("players", players);
            assert!(why.contains("a slot is 2 to 4"), "{why}");
        }
    }

    #[test]
    fn the_directory_names_the_scenarios_admins() {
        let mut s = Scenario::parse(SCENARIO).expect("valid");
        assert!(s.directory().admins.is_empty(), "none unless named");
        s.admins = ["p2".to_owned()].into();
        let dir = s.directory();
        assert_eq!(dir.ids, s.profiles);
        assert_eq!(dir.admins, s.admins);
        assert!(dir.guests.is_empty());
    }

    #[test]
    fn scopes_and_the_default_app() {
        let s = Instances::new(Scenario::parse(SCENARIO).expect("valid"));
        let scope_of = |name: &str| s.app(name).and_then(|app| app.scope());
        assert_eq!(s.active(), "p1");
        assert_eq!(
            scope_of("").as_deref(),
            Some("app-flatpak-org.ruyaos.samples.PlatformDemo-1.scope")
        );
        assert_eq!(
            scope_of("other").as_deref(),
            Some("app-flatpak-org.example.Other-22.scope")
        );
        assert_eq!(scope_of("nope"), None);
    }

    /// RUY-1652: an app that ended starts its next run as a new instance: another scope, the
    /// same app id; every other app keeps its scope; the first run's ids are the file's own.
    #[test]
    fn an_ended_app_runs_again_as_a_new_instance() {
        let s = Instances::new(Scenario::parse(SCENARIO).expect("valid"));
        let scope_of = |name: &str| s.app(name).and_then(|app| app.scope()).expect("an app");
        let (first, other) = (scope_of(""), scope_of("other"));
        assert_eq!(first, "app-flatpak-org.ruyaos.samples.PlatformDemo-1.scope");
        // "" and the default app's own name are one app.
        s.end_run("");
        let second = scope_of("");
        assert_ne!(second, first);
        assert_eq!(scope_of("demo"), second);
        assert_eq!(
            s.app("").map(|a| a.app_id),
            Some("org.ruyaos.samples.PlatformDemo".to_owned())
        );
        assert_eq!(scope_of("other"), other, "another app's run does not move");
        // Every run is its own instance, and a name the scenario lacks ends nothing.
        s.end_run("demo");
        s.end_run("nope");
        let third = scope_of("");
        assert!(third != first && third != second);
        assert_eq!(scope_of("other"), other);
        // The process-to-identity step sees the same instance as `Launch`.
        let procfs = ScenarioProcfs::new(
            Arc::new(Instances::new(Scenario::parse(SCENARIO).expect("valid"))),
            Box::new(FakeProcesses::default()),
        );
        procfs.scenario.end_run("other");
        let named = procfs.scenario.app_named("other").expect("an app");
        assert_eq!(
            named.instance, "221",
            "an app's second run: <instance><run>"
        );
        assert_eq!(procfs.scenario.app("other"), Some(named));
    }

    /// RUY-1652: chip8's session.sh step 10c through the mock's own code: the player's picks end
    /// (`Fire` "ended"), then the console starts it again with a ROM. The run that ended stays
    /// ended: a late grant for its scope is refused, a grant for the next run is `ok`.
    #[test]
    fn a_launch_after_the_app_ended_is_a_new_instance() {
        let dir = tempfile::tempdir().expect("temp dir");
        let owned = mock(&dir);
        let m = &owned;
        let fire = |event: &str, value_ms: u64| {
            futures_lite::future::block_on(m.fire_with("", event, value_ms, |scope| async move {
                with(&m.core, |door| {
                    crate::lifecycle::notify(
                        door,
                        &m.scenario.profile,
                        &scope,
                        event,
                        value_ms,
                        Instant::now(),
                    )
                    .map(|_| Status::Ok)
                    .unwrap_or_else(|status| status)
                })
                .unwrap_or(Status::Failed)
            }))
        };
        let first = m.named("").expect("the default app").2;
        assert_eq!(m.grant("", ONE).0, Status::Ok);
        assert_eq!(m.grant("", SET).0, Status::InvalidArgument, "never swapped");
        // The launch ends and the instance lives on: a Launch of it is still refused.
        assert_eq!(m.finish(""), Status::Ok);
        assert_eq!(m.grant("", ONE).0, Status::InvalidArgument);
        assert_eq!(m.named("").expect("the app").2, first);
        // An event that is not "ended" does not move the run either.
        assert_eq!(fire("background", 0), Status::NotRegistered);
        assert_eq!(m.named("").expect("the app").2, first);
        assert_eq!(fire("ended", 5), Status::InvalidArgument, "a bad ended");
        assert_eq!(m.named("").expect("the app").2, first);
        // The ended run: its next one is another instance, and the console may start it.
        assert_eq!(fire("ended", 0), Status::Ok);
        let second = m.named("").expect("the default app").2;
        assert_ne!(second, first);
        assert_eq!(
            m.grant("", ONE).0,
            Status::Ok,
            "the next run is a new instance"
        );
        // The ended run's own scope stays refused (a grant that lands late for it).
        let app = m.scenario.app("").expect("the default app");
        let late = with(&m.core, |door| {
            roms::grant_launch(door, &m.scenario.profile, &app.app_id, &first, ONE).0
        });
        assert_eq!(late, Some(Status::InvalidArgument));
        // And a scenario app the file lacks is no app.
        assert_eq!(m.grant("nope", ONE).0, Status::InvalidArgument);
    }

    /// A scenario with entries: a 3-member m3u set whose primary is its first disc, a single file
    /// read from a file beside the scenario, and a nes cartridge.
    fn with_entries() -> serde_json::Value {
        let mut v: serde_json::Value = serde_json::from_str(SCENARIO).expect("json");
        v["entries"] = serde_json::json!([
            {"id": SET, "system": "psx", "title": "Mock Disc", "region": "World", "primary": 1, "discs": 2, "members": [
                {"name": "Mock Disc.m3u", "text": "Mock Disc (Disc 1).bin\nMock Disc (Disc 2).bin\n"},
                {"name": "Mock Disc (Disc 1).bin", "text": "disc one"},
                {"name": "Mock Disc (Disc 2).bin", "text": "disc two"}
            ]},
            {"id": ONE, "system": "psx", "members": [{"name": "Solo.iso", "file": "solo.bin"}]},
            {"id": CART, "system": "nes", "members": [{"name": "Cart.nes", "text": "cart"}]}
        ]);
        v
    }

    const SET: &str = "00112233445566778899aabbccddeeff";
    const ONE: &str = "0123456789abcdef0123456789abcdef";
    const CART: &str = "fedcba9876543210fedcba9876543210";

    /// The collection of [`with_entries`], its `solo.bin` beside the scenario in `dir`.
    fn collection(dir: &tempfile::TempDir) -> MockGameData {
        let scenario = Scenario::parse(&with_entries().to_string()).expect("valid");
        std::fs::write(dir.path().join("solo.bin"), b"solo bytes").expect("written");
        MockGameData::new(&dir.path().join("roms"), &scenario.entries, dir.path()).expect("served")
    }

    fn mock(dir: &tempfile::TempDir) -> MockIface {
        let scenario = Arc::new(Instances::new(Scenario::parse(SCENARIO).expect("valid")));
        let store = Store::open(&dir.path().join("platform")).expect("opens");
        let core =
            core(scenario.clone(), Box::new(FakeProcesses::default()), store).expect("registers");
        let gd = Arc::new(collection(dir));
        let library = Arc::new(MockLibrary::new(gd.clone()));
        let saves = Arc::new(MockSaves::new(&scenario.profile));
        MockIface::new(core, scenario, Faults::default(), gd, library, saves)
    }

    /// The mock's table keeps Input1's rules: seat 1 is the signed-in profile's, a person has one seat, a
    /// taken seat changes hands in one step, and another sign-in empties the others.
    #[test]
    fn the_mocks_seats_change_as_a_consoles_do() {
        let dir = tempfile::tempdir().expect("temp dir");
        let m = mock(&dir);
        let shown = || with(&m.core, players::tests::shown).expect("the core");
        let join = |slot, profile: &str| {
            let profile = profile.to_owned();
            m.sit(|seats| seats.join(&ScenarioPlayer { slot, profile }))
        };
        assert_eq!(shown(), "1");
        assert_eq!(join(3, "p2"), Status::Ok);
        assert_eq!(shown(), "1, 3");
        for (slot, profile) in [(1, "p2"), (5, "p2"), (2, "p2"), (2, "p1")] {
            assert_eq!(
                join(slot, profile),
                Status::InvalidArgument,
                "{slot} {profile}"
            );
        }
        assert_eq!(m.sit(|s| s.set_away(3, true)), Status::Ok);
        assert_eq!(m.sit(|s| s.set_away(1, true)), Status::Ok);
        assert_eq!(m.sit(|s| s.set_away(2, true)), Status::InvalidArgument);
        assert_eq!(shown(), "1 away, 3 away");
        assert_eq!(join(3, "p2"), Status::Ok);
        assert_eq!(shown(), "1 away, 3", "with a controller again");
        assert_eq!(m.switch("p1"), Status::Ok);
        assert_eq!(shown(), "1 away, 3", "the same one signed in");
        assert_eq!(m.sit(|s| s.leave(1)), Status::InvalidArgument);
        assert_eq!(m.sit(|s| s.leave(3)), Status::Ok);
        assert_eq!(m.sit(|s| s.leave(3)), Status::Ok, "also when it is empty");
        assert_eq!(shown(), "1 away");
        assert_eq!(join(2, "p2"), Status::Ok);
        let stop = |stopped| {
            m.sit(|seats| {
                seats.stopped = stopped;
                true
            })
        };
        assert_eq!(stop(true), Status::Ok);
        assert_eq!(shown(), "1", "without Input1");
        assert_eq!(stop(false), Status::Ok);
        assert_eq!(shown(), "1 away, 2");
        assert_eq!(m.switch("p2"), Status::Ok);
        assert_eq!(shown(), "1", "another one signed in");
        assert_eq!(join(2, "p1"), Status::Ok, "on an empty table");
        assert_eq!(shown(), "1, 2");
    }

    /// A scenario's players sit there at start, each in the colour Profiles1 would list.
    #[test]
    fn a_scenarios_players_sit_there_at_start() {
        let scenario = Scenario::parse(include_str!("../scenarios/players.json")).expect("valid");
        let colors = scenario.directory().colors;
        assert_eq!([&*colors["p1"], &*colors["p3"]], ["blue", ""]);
        let plain = Scenario::parse(SCENARIO).expect("valid").directory().colors;
        assert_eq!(plain["p1"], "red", "the first colour");
        let seats = Instances::new(scenario).seats_now().expect("they answer");
        let seats: Vec<(u32, &str)> = seats.iter().map(|s| (s.slot, &*s.profile)).collect();
        assert_eq!(seats, [(1, "p1"), (2, "p2")]);
    }

    /// RUY-1817: the mock's Library1 keeps Library1's rule. A game has its system's apps and its own
    /// ports, so it may have an app that its system lacks; a system never has a port.
    #[test]
    fn the_mock_library_gives_a_game_an_app_its_system_lacks() {
        let dir = tempfile::tempdir().expect("temp dir");
        let m = mock(&dir);
        let entries = with_entries();
        let entry = &entries["entries"][0];
        let game = format!("rom:{}", entry["id"].as_str().expect("an id"));
        let system = format!("system:{}", entry["system"].as_str().expect("a system"));
        let ask = |item: &str| futures_lite::future::block_on(m.library.play_apps("p1", item));
        let names = |of: &[&str]| of.iter().map(|n| (*n).to_owned()).collect::<Vec<_>>();
        let app = |name: &str, chosen| {
            let name = name.to_owned();
            Some(DefaultApp { name, chosen })
        };
        let told = |installed, default| Ok(PlayApps { installed, default });
        assert_eq!(
            ask(&system),
            told(true, app(MOCK_EMULATOR, false)),
            "at start"
        );
        assert_eq!(m.library.set(&system, vec![], ""), Status::Ok);
        assert_eq!(ask(&system), told(false, None));
        assert_eq!(ask(&game), told(false, None));
        assert_eq!(m.library.set(&game, names(&["A Port"]), ""), Status::Ok);
        assert_eq!(ask(&game), told(true, None), "a port is no default");
        assert_eq!(ask(&system), told(false, None), "a port is no system's");

        assert_eq!(m.library.set(&system, names(&["A", "B"]), ""), Status::Ok);
        assert_eq!(ask(&system), told(true, None), "two and none chosen");
        let id = system.strip_prefix("system:").expect("a system");
        m.library.choose(id);
        assert_eq!(ask(&system), told(true, app("A", true)));
        m.library.choose(id);
        assert_eq!(ask(&system), told(true, app("B", true)));

        for (item, of, chosen, want) in [
            ("system:nonsense", vec![], "", Status::InvalidArgument),
            ("nes", vec![], "", Status::InvalidArgument),
            (&system, names(&["A", "A"]), "", Status::InvalidArgument),
            (&system, names(&[""]), "", Status::InvalidArgument),
            (&system, names(&["A"]), "B", Status::InvalidArgument),
            (&game, names(&["A"]), "A", Status::InvalidArgument),
            (
                &format!("rom:{}", "f".repeat(32)),
                vec![],
                "",
                Status::NotFound,
            ),
        ] {
            assert_eq!(m.library.set(item, of, chosen), want, "{item}");
        }
        assert_eq!(ask("system:nonsense"), Err(LibraryRefusal::Invalid));
        let gone = format!("rom:{}", "f".repeat(32));
        assert_eq!(ask(&gone), Err(LibraryRefusal::Unknown));
        futures_lite::future::block_on(m.stop_library(true));
        assert_eq!(ask(&system), Err(LibraryRefusal::Failed));
    }

    /// RUY-1390: `SetAdmin` changes a profile's role and the service follows it at once (the
    /// active profile kept, `SwitchProfile` keeping the roles); `StartJob` starts an import job
    /// owned by the profile it names.
    #[test]
    fn set_admin_is_followed_and_start_job_owns_its_job() {
        let dir = tempfile::tempdir().expect("temp dir");
        let m = mock(&dir);
        let is_admin = |p: &str| m.core.lock().expect("core").is_admin(p);
        let active = || m.core.lock().expect("core").active().to_owned();
        assert!(!is_admin("p1"), "the scenario names no admin");
        assert_eq!(m.change_role("p1", true), Status::Ok);
        assert!(is_admin("p1"));
        assert_eq!(active(), "p1", "the active profile stays");
        assert_eq!(m.change_role("p2", true), Status::Ok);
        assert_eq!(m.switch("p2"), Status::Ok);
        assert!(is_admin("p1") && is_admin("p2"), "a switch keeps the roles");
        assert_eq!(m.change_role("p1", false), Status::Ok);
        assert!(!is_admin("p1") && is_admin("p2"));
        assert_eq!(active(), "p2");
        for bad in ["p9", "", "p\u{1}"] {
            assert_eq!(m.change_role(bad, true), Status::InvalidArgument, "{bad:?}");
        }
        let (status, job) = m.import_for("p2");
        assert_eq!(status, Status::Ok);
        let jobs = futures_lite::future::block_on(m.gd.list_jobs()).expect("listed");
        assert_eq!(
            jobs.iter()
                .map(|(owner, _)| owner.as_str())
                .collect::<Vec<_>>(),
            ["p2"]
        );
        assert_eq!(jobs[0].1["id"].text(), Some(job.as_str()));
        assert_eq!(m.import_for("p9"), (Status::InvalidArgument, String::new()));
    }

    fn list(gd: &MockGameData, filter: Filter, offset: u32, limit: u32) -> Vec<String> {
        futures_lite::future::block_on(gd.list_entries(&filter, offset, limit))
            .expect("listed")
            .into_iter()
            .map(|e| e.id)
            .collect()
    }

    /// RUY-1307: the scenario's entries are the collection, in its order, found by system, record
    /// hash and id, paged; every call is counted.
    #[test]
    fn the_scenarios_entries_are_the_collection_and_its_calls_are_counted() {
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = collection(&dir);
        let some = |v: &str| Some(vec![v.to_owned()]);
        let by = |filter: Filter| list(&gd, filter, 0, 10);
        assert_eq!(by(Filter::default()), [SET, ONE, CART]);
        let psx = Filter {
            system: Some("psx".into()),
            ..Filter::default()
        };
        assert_eq!(by(psx.clone()), [SET, ONE]);
        assert_eq!(list(&gd, psx.clone(), 1, 10), [ONE], "paged");
        assert_eq!(list(&gd, psx, 0, 1), [SET]);
        let disc_one = sha1_hex(b"disc one");
        assert_eq!(
            by(Filter {
                sha1s: some(&disc_one),
                ..Filter::default()
            }),
            [SET],
            "an m3u's record hash is its primary's, the first disc"
        );
        assert!(by(Filter {
            sha1s: some(&sha1_hex(b"disc two")),
            ..Filter::default()
        })
        .is_empty());
        assert_eq!(
            by(Filter {
                ids: some(CART),
                system: Some("nes".into()),
                ..Filter::default()
            }),
            [CART]
        );
        assert_eq!(gd.calls(), 7);
    }

    /// ADR-048 A23: a single headered `.smc` is recorded and found by the SHA-1 of its dump, with its
    /// `header`; the same file in a set, and a file of another system, are hashed whole.
    #[test]
    fn a_headered_dump_is_recorded_as_the_console_does() {
        let dir = tempfile::tempdir().expect("temp dir");
        let (dump, file) = ("b".repeat(1024), "h".repeat(512) + &"b".repeat(1024));
        let mut v = with_entries();
        v["entries"] = serde_json::json!([
            {"id": ONE, "system": "snes", "members": [{"name": "Game.smc", "text": file}]},
            {"id": CART, "system": "nes", "members": [{"name": "Game.nes", "text": file}]},
            {"id": SET, "system": "snes", "primary": 1, "members": [
                {"name": "Game.m3u", "text": "Game.smc"}, {"name": "Game.smc", "text": file}
            ]}
        ]);
        let scenario = Scenario::parse(&v.to_string()).expect("valid");
        let gd = MockGameData::new(&dir.path().join("roms"), &scenario.entries, dir.path())
            .expect("served");
        let filter = |sha1: String| Filter {
            sha1s: Some(vec![sha1]),
            ..Filter::default()
        };
        let by = |sha1: String| {
            futures_lite::future::block_on(gd.list_entries(&filter(sha1), 0, 10)).expect("listed")
        };
        let header = |e: &Entry<Dict>| u32::try_from(&*e.record["header"]);
        let found = by(sha1_hex(dump.as_bytes()));
        assert_eq!(found.len(), 1);
        assert_eq!((found[0].id.as_str(), header(&found[0])), (ONE, Ok(512)));
        let whole = by(sha1_hex(file.as_bytes()));
        let ids: Vec<&str> = whole.iter().map(|e| e.id.as_str()).collect();
        assert_eq!(ids, [CART, SET]);
        assert!(whole.iter().all(|e| header(e) == Ok(0)));
    }

    /// The record's SHA-1s are those of the bytes served, inline or from a file beside the
    /// scenario; each file is written 0444 under `<state>/roms/<id>/<name>`.
    #[test]
    fn a_record_hashes_the_bytes_it_serves() {
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = collection(&dir);
        let page = futures_lite::future::block_on(gd.list_entries(&Filter::default(), 0, 10))
            .expect("listed");
        let members = |n: usize| -> Vec<(String, u64, HashMap<String, String>)> {
            Vec::try_from(page[n].record["members"].try_clone().expect("no fd"))
                .expect("a(sta{ss})")
        };
        let set = members(0);
        let names: Vec<&str> = set.iter().map(|m| m.0.as_str()).collect();
        assert_eq!(
            names,
            [
                "Mock Disc.m3u",
                "Mock Disc (Disc 1).bin",
                "Mock Disc (Disc 2).bin"
            ]
        );
        assert_eq!(set[1].1, 8);
        // SHA-1 itself (FIPS 180's "abc" vector), so the record is held to the real digest.
        assert_eq!(sha1_hex(b"abc"), "a9993e364706816aba3e25717850c26c9cd0d89d");
        assert_eq!(set[2].2["sha1"], sha1_hex(b"disc two"));
        assert_eq!(page[0].sha1, sha1_hex(b"disc one"));
        let solo = members(1);
        assert_eq!(
            (solo[0].1, solo[0].2["sha1"].as_str()),
            (10, sha1_hex(b"solo bytes").as_str())
        );
        assert_eq!(page[1].sha1, sha1_hex(b"solo bytes"));
        let title_of = |e: &Entry<Dict>, k: &str| <&str>::try_from(&e.record[k]).map(str::to_owned);
        let title = |n: usize| title_of(&page[n], "title");
        assert_eq!(title(0).as_deref(), Ok("Mock Disc"));
        assert_eq!(title(1).as_deref(), Ok("Solo"), "the first member's stem");
        assert_eq!(title_of(&page[0], "region").as_deref(), Ok("World"));
        assert!(!page[1].record.contains_key("region"), "unknown: absent");
        // RUY-1590: the scenario's disc count: the m3u set's 2, a single file's 1 (absent: 1).
        let discs = |n: usize| u32::try_from(&*page[n].record["discs"]);
        assert_eq!((discs(0), discs(1), discs(2)), (Ok(2), Ok(1), Ok(1)));
        let file = dir.path().join("roms").join(ONE).join("Solo.iso");
        assert_eq!(std::fs::read(&file).expect("written"), b"solo bytes");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&file)
                .expect("there")
                .permissions()
                .mode();
            assert_eq!(mode & 0o777, 0o444);
        }
        // A second start over the same state folder writes the collection afresh.
        let again = MockGameData::new(&dir.path().join("roms"), &[], dir.path()).expect("served");
        assert!(list(&again, Filter::default(), 0, 10).is_empty());
        assert!(!file.exists());
    }

    /// RUY-1307: an entry the console could not serve is refused with its reason: a member name
    /// that is not plain (the rule GameData1 imports and serves by, `ruya_fs::valid_file_name`;
    /// its own tests are ruya-gamedata's layout and index tests), more than 128 members, a system
    /// the image does not know, a bad id, a primary that names no member, no bytes or two sources.
    #[test]
    fn an_entry_the_console_could_not_serve_is_refused() {
        let base = with_entries();
        let with = |path: &[&str], value: serde_json::Value| {
            let mut v = base.clone();
            let mut at = &mut v["entries"][0];
            for k in path {
                at = match k.parse::<usize>() {
                    Ok(n) => &mut at[n],
                    Err(_) => &mut at[*k],
                };
            }
            *at = value;
            Scenario::parse(&v.to_string()).expect_err("refused")
        };
        for name in [
            "../up.bin",
            "a/b.bin",
            "/etc/passwd",
            ".hidden",
            "",
            "c:\\x.bin",
        ] {
            assert!(
                with(&["members", "0", "name"], name.into()).contains("not a plain file name"),
                "{name:?}"
            );
        }
        assert!(with(&["members", "1", "name"], "Mock Disc.m3u".into()).contains("twice"));
        let many: Vec<serde_json::Value> = (0..=MAX_ENTRY_MEMBERS)
            .map(|n| serde_json::json!({"name": format!("t{n}.bin"), "text": "x"}))
            .collect();
        assert!(with(&["members"], many.into()).contains("129 members, not 1 to 128"));
        assert!(with(&["members"], serde_json::json!([])).contains("0 members"));
        assert!(with(&["system"], "zz".into()).contains("not a system of systems.toml"));
        assert!(with(&["system"], "all".into()).contains("not a system of systems.toml"));
        assert!(with(&["id"], "SET".into()).contains("not an entry id"));
        assert!(with(&["primary"], 3.into()).contains("names no member"));
        assert!(with(&["title"], "a\u{7}".into()).contains("control character"));
        assert!(with(&["region"], "".into()).contains("region is empty"));
        assert!(with(&["members", "0", "text"], serde_json::Value::Null)
            .contains("exactly one of file and text"));
        assert!(with(&["members", "0", "file"], "x.bin".into())
            .contains("exactly one of file and text"));
        let mut twice = base.clone();
        twice["entries"][1]["id"] = SET.into();
        assert!(Scenario::parse(&twice.to_string())
            .expect_err("refused")
            .contains("twice"));
        // The largest entry passes: a cue and 127 tracks, its primary the first track.
        let most: Vec<serde_json::Value> = (0..MAX_ENTRY_MEMBERS)
            .map(|n| match n {
                0 => serde_json::json!({"name": "t.cue", "text": "x"}),
                n => serde_json::json!({"name": format!("t{n}.bin"), "text": "x"}),
            })
            .collect();
        let mut v = base.clone();
        v["entries"][0]["members"] = most.into();
        v["entries"][0]["discs"] = 1.into();
        assert!(Scenario::parse(&v.to_string()).is_ok());
    }

    /// RUY-1308 (ADR-048 A11 point 7): OpenRom's first member is the one an app opens, so a set
    /// the scenario serves starts with its descriptor and its primary is a file the descriptor
    /// names; a single file is its own primary.
    #[test]
    fn a_set_is_served_descriptor_first() {
        let base = with_entries();
        let parse = |v: &serde_json::Value| Scenario::parse(&v.to_string());
        // A bin first: refused, whatever the primary.
        let mut bin_first = base.clone();
        let members = bin_first["entries"][0]["members"]
            .as_array_mut()
            .expect("members");
        members.swap(0, 1);
        // The refusal names the member that is wrong, so the author sees which file to fix.
        let first = bin_first["entries"][0]["members"][0]["name"]
            .as_str()
            .expect("name")
            .to_owned();
        for primary in [0, 1, 2] {
            bin_first["entries"][0]["primary"] = primary.into();
            let why = parse(&bin_first).expect_err("refused");
            assert!(
                why.contains("first member is its descriptor"),
                "primary {primary}"
            );
            assert!(why.contains(&format!("{first:?}")), "{why}");
        }
        // The descriptor as the primary: refused, naming the descriptor.
        let mut descriptor_primary = base.clone();
        descriptor_primary["entries"][0]["primary"] = 0.into();
        let why = parse(&descriptor_primary).expect_err("refused");
        assert!(why.contains("never the descriptor"));
        assert!(why.contains("\"Mock Disc.m3u\""), "{why}");
        // Every descriptor kind, any case, leads a set.
        for name in ["Mock Disc.cue", "Mock Disc.GDI", "Mock Disc.m3u"] {
            let mut v = base.clone();
            v["entries"][0]["members"][0]["name"] = name.into();
            // A cue or a gdi is one disc (RUY-1591); the m3u keeps its two.
            if !name.ends_with(".m3u") {
                v["entries"][0]["discs"] = 1.into();
            }
            assert!(parse(&v).is_ok(), "{name}");
        }
        // A single file is its only member, whatever its name; its primary 1 names no member.
        let mut single = base.clone();
        single["entries"][1]["members"][0]["name"] = "Solo.cue".into();
        assert!(parse(&single).is_ok());
        single["entries"][1]["primary"] = 1.into();
        let why = parse(&single).expect_err("refused");
        assert!(why.contains("names no member"));
        assert!(why.contains("primary 1"), "{why}");
        let mut two_files = base;
        two_files["entries"][2]["members"] = serde_json::json!([{"name": "Cart.nes", "text": "a"}, {"name": "Cart.sav", "text": "b"}]);
        two_files["entries"][2]["primary"] = 1.into();
        let why = parse(&two_files).expect_err("refused");
        assert!(why.contains("first member is its descriptor"));
        assert!(why.contains("\"Cart.nes\""), "{why}");
    }

    /// RUY-1591: a scenario entry's `discs` (absent: 1) is held to the rule the real index holds
    /// (`ruya_ids::check_disc_count`).
    #[test]
    fn a_scenario_disc_count_keeps_the_index_rule() {
        let base = with_entries();
        let parse = |v: &serde_json::Value| Scenario::parse(&v.to_string());
        let s = parse(&base).expect("valid");
        assert_eq!(s.entries[0].discs, 2);
        assert_eq!(s.entries[1].discs, 1, "absent: one disc");
        for (entry, discs, why) in [
            (0, 0, "its 0 discs"),
            (0, 3, "its 3 discs"),
            (1, 2, "its 2 discs"),
        ] {
            let mut v = base.clone();
            v["entries"][entry]["discs"] = discs.into();
            let err = parse(&v).expect_err("refused");
            assert!(err.contains(why), "{err}");
        }
        let mut cue = base.clone();
        cue["entries"][0]["members"][0]["name"] = "Mock Disc.cue".into();
        let err = parse(&cue).expect_err("refused");
        assert!(err.contains("need an m3u"), "{err}");
        // RUY-1590, the abuse rows: a hostile `discs` (served now) is refused at the parse, never
        // served: negative, a string, a fraction, null, past u32 and past u64.
        let huge: serde_json::Value = serde_json::from_str("18446744073709551616").expect("json");
        for hostile in [
            serde_json::json!(-1),
            serde_json::json!("2"),
            serde_json::json!(1.5),
            serde_json::Value::Null,
            serde_json::json!(u64::from(u32::MAX) + 1),
            huge,
        ] {
            let mut v = base.clone();
            v["entries"][0]["discs"] = hostile.clone();
            assert!(parse(&v).is_err(), "{hostile}");
        }
    }

    /// The mock knows the image's systems: one source with the console's `roms.<system>` keys.
    #[test]
    fn the_mock_knows_the_images_systems() {
        let systems = image_systems().expect("the image's file parses");
        for id in ["nes", "snes", "psx", "ps2"] {
            assert!(systems.contains(id), "{id}");
        }
        let dir = tempfile::tempdir().expect("temp dir");
        let m = mock(&dir);
        let door = m.core.lock().expect("core");
        assert!(door.systems().is_some_and(|s| s.contains("ps2")));
    }

    #[test]
    fn remove_entry_takes_one_out() {
        let dir = tempfile::tempdir().expect("temp dir");
        let m = mock(&dir);
        assert_eq!(m.remove(CART), Status::Ok);
        assert_eq!(list(&m.gd, Filter::default(), 0, 10), [SET, ONE]);
        assert_eq!(m.remove(CART), Status::NotFound);
        assert_eq!(m.remove("nope"), Status::InvalidArgument);
        assert_eq!(m.remove(&format!("{CART}\n")), Status::InvalidArgument);
    }

    #[test]
    fn switch_profile_takes_only_a_scenario_profile() {
        let dir = tempfile::tempdir().expect("temp dir");
        let m = mock(&dir);
        assert_eq!(m.switch("p2"), Status::Ok);
        assert_eq!(m.switch("p3"), Status::InvalidArgument);
        assert_eq!(m.switch("p1\n"), Status::InvalidArgument);
    }

    #[test]
    fn faults_are_set_and_cleared_for_lifecycle_methods_only() {
        let dir = tempfile::tempdir().expect("temp dir");
        let m = mock(&dir);
        assert_eq!(m.set_fault("Register", "not-allowed"), Status::Ok);
        assert_eq!(
            m.faults
                .lock()
                .expect("lock")
                .get("Register")
                .map(String::as_str),
            Some("not-allowed")
        );
        assert_eq!(m.set_fault("Register", ""), Status::Ok);
        assert!(m.faults.lock().expect("lock").is_empty());
        assert_eq!(m.set_fault("Stopping", "ok"), Status::InvalidArgument);
        assert_eq!(m.set_fault("SaveDone", "bad\u{7}"), Status::InvalidArgument);
    }

    #[test]
    fn a_fault_replaces_the_served_lifecycle_answer() {
        let dir = tempfile::tempdir().expect("temp dir");
        let m = mock(&dir);
        let lifecycle = MockLifecycle::new(m.core.clone(), m.faults.clone());
        assert_eq!(lifecycle.reply("Register", Status::Ok), "ok");
        assert_eq!(m.set_fault("Register", "rate-limited"), Status::Ok);
        assert_eq!(lifecycle.reply("Register", Status::Ok), "rate-limited");
        assert_eq!(lifecycle.reply("SaveDone", Status::Ok), "ok");
    }

    use crate::gamedata::RecordValue;

    /// What the collection announced since the last look.
    fn told(gd: &MockGameData) -> Vec<String> {
        let rx = gd.announced();
        std::iter::from_fn(|| rx.try_recv().ok())
            .map(|a| match a {
                Announced::EntriesChanged {
                    added,
                    removed,
                    changed,
                    behind,
                } => {
                    assert!(behind.is_empty(), "this collection has no such picture");
                    format!("entries {added:?} {removed:?} {changed:?}")
                }
                Announced::JobChanged { owner, job } => format!(
                    "job {owner} {} {} {}",
                    job["id"].text().unwrap_or_default(),
                    job["state"].text().unwrap_or_default(),
                    job["status"].text().unwrap_or_default()
                ),
                Announced::ImportAvailableChanged(b) => format!("import {b}"),
                Announced::LocationsChanged => "locations".into(),
                Announced::Restarted => "restarted".into(),
            })
            .collect()
    }

    /// RUY-1677: the mock's GameData1 jobs: an import runs for its request's profile, the owner
    /// rule holds on the actor the door names (empty: nobody; another profile's: admins only), a
    /// finished job's cancel is `ok` and changes nothing, and every change is announced.
    #[test]
    fn the_mocks_jobs_keep_gamedata1s_owner_rule_and_are_announced() {
        use futures_lite::future::block_on;
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = collection(&dir);
        let actor = |profile: &str, admin: bool| Actor {
            profile: profile.into(),
            admin,
        };
        let one = gd.start_import("p1");
        let two = gd.start_import("p1");
        assert_eq!((one.as_str(), two.as_str()), ("job-1", "job-2"));
        assert_eq!(
            block_on(gd.cancel_job(&one, &actor("", true))),
            Err(GameDataStatus::NotAllowed)
        );
        assert_eq!(
            block_on(gd.cancel_job(&one, &actor("p2", false))),
            Err(GameDataStatus::NotAllowed)
        );
        assert_eq!(
            block_on(gd.cancel_job("job-9", &actor("p1", false))),
            Err(GameDataStatus::NotFound)
        );
        assert_eq!(block_on(gd.cancel_job(&one, &actor("p2", true))), Ok(()));
        assert_eq!(block_on(gd.cancel_job(&one, &actor("p1", false))), Ok(()));
        assert_eq!(gd.finish_job(&two, "done"), Status::InvalidArgument);
        assert_eq!(gd.finish_job(&two, STATUS_OK), Status::Ok);
        assert_eq!(
            gd.finish_job(&two, STATUS_OK),
            Status::NotFound,
            "no longer runs"
        );
        let jobs = block_on(gd.list_jobs()).expect("listed");
        assert_eq!(jobs.len(), 2);
        let counts = |record: &ManageRecord| {
            ["added", "duplicates", "not_games", "problems"]
                .map(|k| u32::try_from(&*record[k]).expect("a count"))
        };
        assert_eq!(counts(&jobs[0].1), [0; 4], "a cancelled one");
        assert_eq!(
            counts(&jobs[1].1),
            [3, 1, 4, 2],
            "as Platform1Mock.xml says"
        );
        assert!(jobs.iter().all(|(owner, _)| owner == "p1"));
        assert_eq!(
            told(&gd),
            [
                "job p1 job-1 running ",
                "job p1 job-2 running ",
                "job p1 job-1 finished cancelled",
                "job p1 job-2 finished ok",
            ]
        );
    }

    /// RUY-1767: both the Entry record and the manager's serve `identified`: false until FixMatch
    /// takes a row's match, then true (the same value in both, one `matched` behind them).
    #[test]
    fn the_mock_serves_identified_in_both_records() {
        use futures_lite::future::block_on;
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = collection(&dir);
        let nes = Filter {
            system: Some("nes".into()),
            ..Filter::default()
        };
        let identified = || {
            let entry = block_on(gd.list_entries(&nes, 0, 10)).expect("listed");
            let manage = block_on(gd.manage_list(&ManageFilter::default(), 0, 10))
                .expect("listed")
                .into_iter()
                .find(|r| r["id"].text() == Some(CART))
                .expect("the cart");
            (
                bool::try_from(&*entry[0].record["identified"]),
                bool::try_from(&*manage["identified"]),
            )
        };
        assert_eq!(identified(), (Ok(false), Ok(false)));
        let found = block_on(gd.candidates(CART, "")).expect("found");
        let m = found[0]["match"].text().expect("a match").to_owned();
        assert_eq!(block_on(gd.fix_match(CART, &Fix::Match(m))), Ok(()));
        assert_eq!(identified(), (Ok(true), Ok(true)));
    }

    /// [`with_entries`] with box art (RUY-1798): the cart has a cover from its text, and an entry
    /// that needs a system (system "") one from a file beside the scenario.
    fn with_art() -> serde_json::Value {
        let mut v = with_entries();
        v["entries"][2]["art"] = serde_json::json!({"text": "cart cover"});
        v["entries"]
            .as_array_mut()
            .expect("entries")
            .push(serde_json::json!(
                {"id": ADRIFT, "system": "", "members": [{"name": "Adrift.bin", "text": "adrift"}],
                 "art": {"file": "adrift.webp"}}
            ));
        v
    }

    const ADRIFT: &str = "5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e";

    /// The art token of `id` in a record, "" for none.
    fn token_of<'a>(records: impl IntoIterator<Item = &'a Dict>, id: &str) -> Option<String> {
        records
            .into_iter()
            .find(|r| r.get("id").and_then(|v| <&str>::try_from(&**v).ok()) == Some(id))
            .and_then(|r| r.get("art").and_then(|v| <&str>::try_from(&**v).ok()))
            .map(str::to_owned)
    }

    /// RUY-1796 and RUY-1798: both records serve `art` of signature s, the same token in each:
    /// "" without a cover, a valid token with one (the scenario's `art`); an entry that needs a
    /// system is in ManageList only, never in ListEntries; DeliverCover gives an entry a new cover
    /// under a new token (its old file removed), announced as EntriesChanged `changed`; a scenario
    /// art needs exactly one of file and text.
    #[test]
    fn the_mock_serves_covers_and_entries_that_need_a_system() {
        use futures_lite::future::block_on;
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = with_art_served(dir.path());
        let listed = || -> Vec<Dict> {
            block_on(gd.list_entries(&Filter::default(), 0, 10))
                .expect("listed")
                .into_iter()
                .map(|e| e.record)
                .collect()
        };
        let managed = || managed_records(&gd);
        let entries = listed();
        assert_eq!(
            entries.len(),
            3,
            "the entry that needs a system is not listed"
        );
        assert_eq!(managed().len(), 4, "ManageList lists it");
        // OpenEntry serves it no more than ListEntries lists it (GameData1's `served`).
        assert_eq!(gd.served_members(ADRIFT), Err(GameDataStatus::NotFound));
        assert_eq!(
            gd.served_members("ffffffffffffffffffffffffffffffff"),
            Err(GameDataStatus::NotFound)
        );
        assert_eq!(gd.served_members(CART).map(|m| m.len()), Ok(1));
        assert_eq!(token_of(&entries, SET).as_deref(), Some(""));
        let cart = token_of(&entries, CART).expect("an art of signature s");
        assert!(ruya_ids::valid_art_token(&cart), "{cart}");
        assert_eq!(token_of(&managed(), CART), Some(cart.clone()), "one token");
        assert!(ruya_ids::valid_art_token(
            &token_of(&managed(), ADRIFT).expect("served")
        ));
        assert_eq!(token_of(&listed(), CART), Some(cart.clone()), "stable");
        let art_files = || -> Vec<String> {
            let mut names: Vec<String> = std::fs::read_dir(dir.path().join("roms").join("art"))
                .expect("the art folder")
                .map(|e| {
                    e.expect("an entry")
                        .file_name()
                        .into_string()
                        .expect("utf-8")
                })
                .collect();
            names.sort();
            names
        };
        assert_eq!(art_files().len(), 2);
        let _ = told(&gd);

        assert_eq!(gd.deliver_cover(SET, "").ok(), Some(true));
        let set = token_of(&listed(), SET).expect("served");
        assert!(ruya_ids::valid_art_token(&set), "{set:?}");
        assert_eq!(gd.deliver_cover(CART, "").ok(), Some(true));
        let new_cart = token_of(&listed(), CART).expect("served");
        assert!(ruya_ids::valid_art_token(&new_cart) && new_cart != cart);
        assert_eq!(
            told(&gd),
            [
                format!("entries [] [] [{SET:?}]"),
                format!("entries [] [] [{CART:?}]")
            ]
        );
        let files = art_files();
        assert_eq!(
            files.len(),
            3,
            "the old cover's file was removed: {files:?}"
        );
        assert!(files
            .contains(&ruya_ids::art_file_name(CART, ArtRole::Cover, &new_cart).expect("a name")));
        assert_eq!(gd.deliver_cover(&"9".repeat(32), "").ok(), Some(false));

        #[cfg(target_os = "linux")]
        {
            let read = |id: &str| art_bytes(&gd, id);
            assert_eq!(read(CART), Some(b"cart cover".to_vec()));
            assert_eq!(
                read(ADRIFT),
                Some(b"adrift cover".to_vec()),
                "OpenArt finds it"
            );
            assert_eq!(read(SET), Some(PLACEHOLDER_COVER.to_vec()));
            assert_eq!(read(ONE), None, "no art");
            assert_eq!(read(&"9".repeat(32)), None, "no such entry");
        }

        // A cover needs exactly one of file and text; "" is the only system outside the image's.
        for art in [
            serde_json::json!({}),
            serde_json::json!({"file": "a", "text": "b"}),
        ] {
            let mut v = with_art();
            v["entries"][0]["art"] = art;
            let why = Scenario::parse(&v.to_string()).expect_err("refused");
            assert!(why.contains("art needs exactly one"), "{why}");
        }
        let mut v = with_art();
        v["entries"][0]["system"] = serde_json::json!("nosuch");
        assert!(Scenario::parse(&v.to_string()).is_err());
    }

    /// RUY-1834: DeleteArtwork, as GameData1's: every cover file goes and every token is "" in
    /// both records, the entry that needs a system included; the entries that had one are
    /// announced in EntriesChanged `changed` (none when none had art); the entries stay. A
    /// DeliverCover after it brings the scenario's picture back under a new token.
    #[test]
    fn delete_artwork_clears_every_cover_and_announces_the_entries() {
        use futures_lite::future::block_on;
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = with_art_served(dir.path());
        let managed = || managed_records(&gd);
        let old_cart = token_of(&managed(), CART).expect("served");
        let art_folder = dir.path().join("roms").join("art");
        let files = || std::fs::read_dir(&art_folder).expect("the folder").count();
        assert_eq!(files(), 2);
        let _ = told(&gd);

        assert_eq!(block_on(gd.delete_artwork()), Ok(()));
        assert_eq!(files(), 0, "every cover file went");
        let after = managed();
        assert_eq!(after.len(), 4, "the entries stay");
        for id in [CART, ADRIFT, SET, ONE] {
            assert_eq!(token_of(&after, id).as_deref(), Some(""), "{id}");
        }
        assert_eq!(told(&gd), [format!("entries [] [] [{CART:?}, {ADRIFT:?}]")]);
        assert_eq!(block_on(gd.delete_artwork()), Ok(()));
        assert!(told(&gd).is_empty(), "nothing had art: nothing announced");

        assert_eq!(gd.deliver_cover(CART, "").ok(), Some(true));
        let cart = token_of(&managed(), CART).expect("served");
        assert!(ruya_ids::valid_art_token(&cart) && cart != old_cart);
        #[cfg(target_os = "linux")]
        {
            assert_eq!(
                art_bytes(&gd, CART),
                Some(b"cart cover".to_vec()),
                "the scenario's picture, not the placeholder"
            );
            assert_eq!(art_bytes(&gd, ADRIFT), None);
        }
    }

    /// The mock over [`with_art`]'s scenario, its files in `dir`.
    fn with_art_served(dir: &std::path::Path) -> MockGameData {
        std::fs::write(dir.join("solo.bin"), b"solo bytes").expect("written");
        std::fs::write(dir.join("adrift.webp"), b"adrift cover").expect("written");
        let scenario = Scenario::parse(&with_art().to_string()).expect("valid");
        MockGameData::new(&dir.join("roms"), &scenario.entries, dir).expect("served")
    }

    /// The mock's ManageList, its first 10 records.
    fn managed_records(gd: &MockGameData) -> Vec<Dict> {
        futures_lite::future::block_on(gd.manage_list(&ManageFilter::default(), 0, 10))
            .expect("listed")
            .into_iter()
            .map(|r| r.into_iter().collect())
            .collect()
    }

    /// ADR-048 A36: the mock's SetSystem files what it can in one announcement, drops the match and
    /// the cover of what it filed, and answers the others with their reason in the order asked; of
    /// two same entries in one call the second is the first's copy; `busy` while an import runs.
    #[test]
    fn set_system_files_entries_and_answers_the_kept_ones() {
        use futures_lite::future::block_on;
        let dir = tempfile::tempdir().expect("temp dir");
        let mut v = with_entries();
        let more = [
            ("a", "", "Copy.nes", "cart"),
            ("b", "", "New.nes", "new"),
            ("c", "", "Same.nes", "new"),
        ];
        for (digit, system, name, text) in more {
            v["entries"].as_array_mut().expect("entries").push(serde_json::json!(
                {"id": digit.repeat(32), "system": system, "members": [{"name": name, "text": text}],
                 "art": {"text": "a cover"}}
            ));
        }
        let scenario = Scenario::parse(&v.to_string()).expect("valid");
        std::fs::write(dir.path().join("solo.bin"), b"solo bytes").expect("written");
        let gd = MockGameData::new(&dir.path().join("roms"), &scenario.entries, dir.path())
            .expect("served");
        let [copy, new, same] = ["a", "b", "c"].map(|d| d.repeat(32));
        let gone = "f".repeat(32);
        let m = block_on(gd.candidates(&new, "")).expect("found")[0]["match"]
            .text()
            .expect("a match")
            .to_owned();
        assert_eq!(block_on(gd.fix_match(&new, &Fix::Match(m))), Ok(()));
        let ids = [
            gone.clone(),
            new.clone(),
            same.clone(),
            CART.to_owned(),
            copy.clone(),
        ];
        let job = gd.start_import("p1");
        assert_eq!(
            block_on(gd.set_system(&ids, "nes")).err(),
            Some(GameDataStatus::Busy)
        );
        assert_eq!(gd.finish_job(&job, STATUS_FAILED), Status::Ok);
        let _ = told(&gd);
        let kept = block_on(gd.set_system(&ids, "nes")).expect("answered");
        let words: Vec<[&str; 4]> = kept
            .iter()
            .map(|k| {
                ["id", "reason", "twin", "twin_title"]
                    .map(|key| k.get(key).and_then(RecordValue::text).unwrap_or("-"))
            })
            .collect();
        assert_eq!(
            words,
            [
                [gone.as_str(), "not-found", "-", "-"],
                [same.as_str(), "duplicate", new.as_str(), "New"],
                [copy.as_str(), "duplicate", CART, "Cart"],
            ]
        );
        assert_eq!(told(&gd), [format!("entries [] [] {:?}", [&new])]);
        let records = managed_records(&gd);
        assert_eq!(token_of(&records, &new).as_deref(), Some(""));
        assert_ne!(token_of(&records, &same).as_deref(), Some(""));
        let filed = records
            .iter()
            .find(|r| r["id"].text() == Some(new.as_str()))
            .expect("served");
        assert_eq!(
            (filed["system"].text(), filed["match"].text()),
            (Some("nes"), Some(""))
        );
        // All are there already or kept: nothing is announced.
        assert_eq!(block_on(gd.set_system(&[new], "nes")), Ok(vec![]));
        assert_eq!(told(&gd), [""; 0]);
    }

    /// ADR-048 A37: a headered file has the header and SHA-1 of the system it is filed under, and
    /// is the duplicate of its clean dump there.
    #[test]
    fn set_system_takes_the_reading_of_the_new_system() {
        use futures_lite::future::block_on;
        let dir = tempfile::tempdir().expect("temp dir");
        let file: Vec<u8> = (0..1536u32).map(|i| (i % 251) as u8).collect();
        let [headered, clean] = ["a", "b"].map(|d| d.repeat(32));
        let mut v = with_entries();
        for (id, system, name, bytes) in [
            (&headered, "", "Game.dsk", &file[..]),
            (&clean, "snes", "Game.sfc", &file[512..]),
        ] {
            std::fs::write(dir.path().join(name), bytes).expect("written");
            v["entries"]
                .as_array_mut()
                .expect("entries")
                .push(serde_json::json!(
                    {"id": id, "system": system, "members": [{"name": name, "file": name}]}
                ));
        }
        std::fs::write(dir.path().join("solo.bin"), b"solo bytes").expect("written");
        let scenario = Scenario::parse(&v.to_string()).expect("valid");
        let gd = MockGameData::new(&dir.path().join("roms"), &scenario.entries, dir.path())
            .expect("served");
        let served = |gd: &MockGameData| {
            let entries = gd.entries.lock().expect("the entries");
            let e = entries.iter().find(|e| e.id == headered).expect("there");
            (e.header, e.members[0].2.clone())
        };
        let ids = std::slice::from_ref(&headered);
        let kept = block_on(gd.set_system(ids, "snes")).expect("answered");
        assert_eq!(
            kept[0].get("twin").and_then(RecordValue::text),
            Some(clean.as_str())
        );
        assert_eq!(served(&gd), (0, sha1_hex(&file)));
        assert_eq!(block_on(gd.set_system(&[clean], "gb")), Ok(vec![]));
        assert_eq!(block_on(gd.set_system(ids, "snes")), Ok(vec![]));
        assert_eq!(served(&gd), (512, sha1_hex(&file[512..])));
        assert_eq!(block_on(gd.set_system(ids, "psx")), Ok(vec![]));
        assert_eq!(served(&gd), (0, sha1_hex(&file)));
    }

    /// The bytes of `id`'s cover through the mock's OpenArt, under the token its record has; `None`
    /// when the answer leaves it out.
    #[cfg(target_os = "linux")]
    fn art_bytes(gd: &MockGameData, id: &str) -> Option<Vec<u8>> {
        use std::io::Read;
        let mut covers =
            futures_lite::future::block_on(gd.open_art(&[id.to_owned()])).expect("answers");
        assert!(covers.len() < 2);
        let Cover { id: of, token, fd } = covers.pop()?;
        assert_eq!(of, id);
        assert_eq!(token_of(&managed_records(gd), id), Some(token));
        let mut bytes = Vec::new();
        std::fs::File::from(std::os::fd::OwnedFd::from(fd))
            .read_to_end(&mut bytes)
            .expect("reads");
        Some(bytes)
    }

    /// `DeliverCover`'s answers: an id that is no entry id is "invalid-argument", one the
    /// collection lacks "not-found"; so is a text with a control character or over the bound.
    #[test]
    fn deliver_cover_checks_its_id_and_text() {
        let dir = tempfile::tempdir().expect("temp dir");
        let m = mock(&dir);
        assert_eq!(m.cover("xyz", ""), Status::InvalidArgument);
        assert_eq!(m.cover(&"9".repeat(32), ""), Status::NotFound);
        assert_eq!(m.cover(CART, ""), Status::Ok);
        assert_eq!(m.cover(CART, "a new picture"), Status::Ok);
        assert_eq!(m.cover(CART, "a\u{1}b"), Status::InvalidArgument);
        assert_eq!(
            m.cover(CART, &"x".repeat(MAX_COVER_TEXT + 1)),
            Status::InvalidArgument
        );
    }

    /// RUY-1841: DeliverCover with a text gives the entry a cover of those bytes (not the
    /// scenario's) under a new token, for this delivery only: a fd kept before reads the OLD
    /// bytes, a new OpenArt the NEW, and a later delivery without text is the scenario's picture
    /// again.
    #[test]
    fn deliver_cover_with_a_text_gives_those_bytes() {
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = with_art_served(dir.path());
        let token = || token_of(&managed_records(&gd), CART).expect("served");
        // The cover file the token names (the mock's art folder), read off any host.
        let bytes_of = |token: &str| {
            let name = ruya_ids::art_file_name(CART, ArtRole::Cover, token).expect("a name");
            std::fs::read(dir.path().join("roms").join("art").join(name)).expect("the cover file")
        };
        let old = token();
        assert_eq!(bytes_of(&old), b"cart cover");
        assert_eq!(gd.deliver_cover(CART, "a new picture").ok(), Some(true));
        let new = token();
        assert!(ruya_ids::valid_art_token(&new) && new != old);
        assert_eq!(bytes_of(&new), b"a new picture");
        #[cfg(target_os = "linux")]
        {
            assert_eq!(art_bytes(&gd, CART), Some(b"a new picture".to_vec()));
        }
        assert_eq!(gd.deliver_cover(CART, "").ok(), Some(true));
        let again = token();
        assert_ne!(again, new);
        assert_eq!(
            bytes_of(&again),
            b"cart cover",
            "the scenario's picture again"
        );
    }

    /// RUY-2277: a move of the mock as the door serves it, running and finished, to a drive without its name
    /// saying so and to the console: where it goes is `location`, and what it did its own two counts.
    #[test]
    fn a_move_reaches_a_manager_with_where_it_goes_and_what_it_moved() {
        use futures_lite::future::block_on;
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = collection(&dir);
        assert_eq!(gd.start_move("p1", DRIVE_LOCATION), Err(Status::NotFound));
        assert_eq!(gd.start_move("p1", "/x"), Err(Status::InvalidArgument));
        assert_eq!(gd.set_drive_location("present", CART), Status::Ok);
        let there = gd.start_move("p1", DRIVE_LOCATION).expect("started");
        let back = gd.start_move("p2", INTERNAL).expect("started");
        let import = gd.start_import("p1");
        for job in [&there, &import] {
            assert_eq!(gd.finish_job(job, STATUS_OK), Status::Ok);
        }
        let served = |id: &str| {
            let jobs = block_on(gd.list_jobs()).expect("listed");
            let is_it = |(_, r): &(String, ManageRecord)| r["id"].text() == Some(id);
            let (owner, record) = jobs.into_iter().find(is_it).expect("the job");
            let record = roms_manage::served_job(&owner, record, "p1").expect("a ROM job");
            let text = |key: &str| record[key].text().expect("text").to_owned();
            let moved = u32::try_from(&*record["moved"]).expect("a count");
            let bytes = u64::try_from(&*record["bytes_moved"]).expect("bytes");
            let problems = u32::try_from(&*record["problems"]).expect("a count");
            let words = ["kind", "state", "phase", "title", "location"].map(text);
            (words.join(" "), moved, bytes, problems)
        };
        let to_drive = format!("rom-move finished copy {MOCK_DRIVE} {DRIVE_LOCATION}");
        assert_eq!(served(&there), (to_drive, 3, 6_100_000_000, 2));
        let to_console = "rom-move running copy  internal".to_owned();
        assert_eq!(served(&back), (to_console, 0, 0, 0));
        let imported = format!("rom-import finished add {MOCK_DRIVE} internal");
        assert_eq!(served(&import), (imported, 0, 0, 2));
    }

    /// RUY-2290: the shell's part of an add-location and a remove-location in the mock: the one drive comes
    /// without a game, and goes with the games on it.
    #[test]
    fn the_mocks_drive_is_added_and_removed_with_its_games() {
        use futures_lite::future::block_on;
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = collection(&dir);
        let places = || block_on(gd.list_locations()).expect("listed").len();
        let games = || {
            let all = ManageFilter::default();
            block_on(gd.manage_list(&all, 0, 10)).expect("listed").len()
        };
        assert_eq!(gd.remove_drive(DRIVE_LOCATION), Err(Status::NotFound));
        assert_eq!((gd.add_drive(), places(), games()), (Ok(()), 2, 3));
        assert_eq!(gd.set_drive_location("present", CART), Status::Ok);
        assert_eq!(gd.remove_drive(INTERNAL), Err(Status::NotFound));
        assert_eq!((places(), games()), (2, 3));
        let removed = gd.remove_drive(DRIVE_LOCATION);
        assert_eq!((removed, places(), games()), (Ok(()), 1, 2));
    }

    /// RUY-1677: the mock's manager side over the collection: its entries as ManageEntry records,
    /// one candidate each (its primary SHA-1), FixMatch (busy while an import runs; a change
    /// announced), the drive and a delete announced, and the settings kept.
    #[test]
    fn the_mocks_manager_side_answers_and_announces() {
        use futures_lite::future::block_on;
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = collection(&dir);
        let page = block_on(gd.manage_list(&ManageFilter::default(), 0, 10)).expect("listed");
        assert_eq!(page.len(), 3);
        assert!(page.iter().all(|r| r["location"].text() == Some(INTERNAL)));
        let nes = ManageFilter {
            system: Some("nes".into()),
            ..ManageFilter::default()
        };
        let only = block_on(gd.manage_list(&nes, 0, 10)).expect("listed");
        assert_eq!(only.len(), 1);
        assert_eq!(only[0]["id"].text(), Some(CART));
        let found = block_on(gd.candidates(CART, "")).expect("found");
        let m = found[0]["match"].text().expect("a match").to_owned();
        assert!(block_on(gd.candidates(CART, "zelda"))
            .expect("searched")
            .is_empty());
        let job = gd.start_import("p1");
        assert_eq!(
            block_on(gd.fix_match(CART, &Fix::Match(m.clone()))),
            Err(GameDataStatus::Busy)
        );
        assert_eq!(gd.finish_job(&job, STATUS_FAILED), Status::Ok);
        assert_eq!(block_on(gd.fix_match(CART, &Fix::Match(m.clone()))), Ok(()));
        assert_eq!(
            block_on(gd.fix_match(CART, &Fix::Match(m))),
            Ok(()),
            "again: no change"
        );
        assert_eq!(
            block_on(gd.fix_match(CART, &Fix::Match("x".into()))),
            Err(GameDataStatus::NotFound)
        );
        assert_eq!(block_on(gd.import_available()), Ok(false));
        assert_eq!(gd.set_import_available(true), Status::Ok);
        assert_eq!(block_on(gd.import_available()), Ok(true));
        assert_eq!(block_on(gd.set_setting(Setting::Artwork(false))), Ok(()));
        assert_eq!(
            block_on(gd.get_settings()).expect("read")["artwork"],
            OwnedVariant::from(false)
        );
        assert_eq!(gd.delete(&[CART.to_owned(), "gone".to_owned()]), 1);
        gd.restart();
        let locations = block_on(gd.list_locations()).expect("listed");
        assert_eq!(locations[0]["entries"], OwnedVariant::from(2u32));
        assert_eq!(
            told(&gd),
            [
                "job p1 job-1 running ".to_owned(),
                "job p1 job-1 finished failed".to_owned(),
                format!("entries [] [] [{CART:?}]"),
                "import true".to_owned(),
                format!("entries [] [{CART:?}] []"),
                "restarted".to_owned(),
            ]
        );
    }

    /// RUY-2235: the mock's location on a drive: there, read-only and absent with its entry, what
    /// each change announces, and none again.
    #[test]
    fn the_mocks_drive_location_comes_and_goes() {
        use futures_lite::future::block_on;
        let dir = tempfile::tempdir().expect("temp dir");
        let gd = collection(&dir);
        let shown = || -> Vec<String> {
            let rows = block_on(gd.list_locations()).expect("listed");
            rows.iter()
                .map(|r| {
                    let flag = |key: &str| bool::try_from(&*r[key]).expect("a flag");
                    let count = |key: &str| u32::try_from(&*r[key]).expect("a count");
                    let free = u64::try_from(&*r["free"]).expect("bytes");
                    assert!(free == 0 || free == MOCK_FREE, "{free}");
                    format!(
                        "{} {} {} {} {}",
                        r["kind"].text().expect("a kind"),
                        flag("present"),
                        flag("read_only"),
                        count("entries") + count("needs_system"),
                        if free > 0 { "free" } else { "none" }
                    )
                })
                .collect()
        };
        let on_drive = ManageFilter {
            location: Some(DRIVE_LOCATION.into()),
            ..ManageFilter::default()
        };
        let there = || {
            let page = block_on(gd.manage_list(&on_drive, 0, 10)).expect("listed");
            page.iter()
                .map(|r| r["available"] == OwnedVariant::from(true))
                .collect::<Vec<bool>>()
        };
        assert_eq!(shown(), ["internal true false 3 free"]);
        for (state, id, want) in [
            ("gone", CART, Status::InvalidArgument),
            ("none", CART, Status::InvalidArgument),
            ("present", "", Status::InvalidArgument),
            ("present", &"0".repeat(32), Status::NotFound),
        ] {
            assert_eq!(gd.set_drive_location(state, id), want, "{state} {id}");
        }
        assert!(told(&gd).is_empty());
        for (state, drive, available) in [
            ("present", "drive true false 1 free", true),
            ("read-only", "drive true true 1 none", true),
            ("absent", "drive false false 1 none", false),
        ] {
            assert_eq!(gd.set_drive_location(state, CART), Status::Ok);
            assert_eq!(shown(), ["internal true false 2 free", drive]);
            assert_eq!(there(), [available], "{state}");
            assert_eq!(gd.served_members(CART).is_ok(), available, "{state}");
        }
        assert_eq!(gd.served_members(CART), Err(GameDataStatus::Unavailable));
        assert_eq!(gd.set_drive_location("absent", CART), Status::Ok);
        assert_eq!(gd.set_drive_location("none", ""), Status::Ok);
        assert_eq!(shown(), ["internal true false 3 free"]);
        assert!(gd.served_members(CART).is_ok());
        let moved = format!("entries [] [] [{CART:?}]");
        let changed = "locations".to_owned();
        assert_eq!(
            told(&gd),
            [&moved, &changed, &changed, &changed, &moved, &changed].map(String::clone)
        );
    }
}
