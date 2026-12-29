//! The conformance cases of `org.ruyaos.Platform1` (RUY-158; the abuse list of
//! docs/developers/api-surface.md and the lead-44 list). Each case gets fresh apps of the
//! scenario (`Ctx::app`), so the buckets and registrations of one case never reach another, and
//! names the public elements it covers: `coverage` fails for a public element no case covers.
//! Absence ("no signal reached another app") is shown with a fence: a later signal to the same
//! connection arrives first, and the bus keeps one sender's messages in order.

use std::collections::{BTreeSet, HashMap};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use ruya_flatpak::scope::instance_scope;
use ruya_platform::capabilities::{ROMS_MANAGE, SAVES_MANAGE};
use ruya_platform::dbus::{BUS_NAME, OBJECT_PATH};
use ruya_platform::lifecycle::{KEY, MAX_NAMES};
use ruya_platform::limits::{CALLER_RATE, MAX_ROM_SCOPE};
use ruya_platform::manager::ManagerApps;
use ruya_platform::mock::{
    sha1_hex, Scenario, ScenarioApp, ScenarioArt, ScenarioEntry, ScenarioMember,
    IMAGE_MANAGER_APPS, MOCK_BUS_NAME, MOCK_PATH,
};
use ruya_platform::Status;
use zbus::Connection;
use zbus::OwnedVariant;

use crate::docs::Docs;
use crate::peer::{Peer, PATIENCE};

mod players;
mod saves;

const MANAGE: &str = "org.ruyaos.Platform1.Manage";
const MOCK: &str = "org.ruyaos.Platform1Mock";
const REGISTER: &str = "org.ruyaos.Platform1.Lifecycle.Register";
const SAVE_DONE: &str = "org.ruyaos.Platform1.Lifecycle.SaveDone";
const BACKGROUND: &str = "org.ruyaos.Platform1.Lifecycle.Background";
const RESUME: &str = "org.ruyaos.Platform1.Lifecycle.Resume";
const STOPPING: &str = "org.ruyaos.Platform1.Lifecycle.Stopping";
/// The element whose documented statuses a lifecycle event's answer is checked against (the
/// mock's `Fire` answers exactly as NotifyLifecycle).
const NOTIFY: &str = "org.ruyaos.Platform1.Manage.NotifyLifecycle";
const SET: &str = "org.ruyaos.Platform1.Manage.SetPermission";
const CLEAR: &str = "org.ruyaos.Platform1.Manage.ClearPermission";
/// The ROM door (RUY-1357): its public elements and the shell's two Manage calls the runner makes
/// as the player (the mock's Manage is unchecked).
const REQUEST: &str = "org.ruyaos.Platform1.Roms.RequestRomAccess";
const CANCEL: &str = "org.ruyaos.Platform1.Roms.CancelRomAccess";
const RESPONSE: &str = "org.ruyaos.Platform1.Roms.RomAccessResponse";
const LIST_ROMS: &str = "org.ruyaos.Platform1.Roms.ListRoms";
const OPEN_ROM: &str = "org.ruyaos.Platform1.Roms.OpenRom";
const OPEN_ART: &str = "org.ruyaos.Platform1.Roms.OpenRomArt";
const HELD: &str = "org.ruyaos.Platform1.Roms.HeldChanged";
const GRANT: &str = "org.ruyaos.Platform1.Manage.GrantLaunch";
const END: &str = "org.ruyaos.Platform1.Manage.EndLaunch";
const ANSWER: &str = "org.ruyaos.Platform1.Manage.AnswerAccess";
/// The manager door (RUY-1390): its public elements and the shell's answer the runner gives as the
/// player (through the mock's AnswerManage, which answers as Manage.AnswerManage).
const LIST_ENTRIES: &str = "org.ruyaos.Platform1.RomsManage.ListEntries";
const LIST_SYSTEMS: &str = "org.ruyaos.Platform1.RomsManage.ListSystems";
const CANDIDATES: &str = "org.ruyaos.Platform1.RomsManage.Candidates";
const FIX_MATCH: &str = "org.ruyaos.Platform1.RomsManage.FixMatch";
const SET_SYSTEM: &str = "org.ruyaos.Platform1.RomsManage.SetSystem";
const DELETE: &str = "org.ruyaos.Platform1.RomsManage.Delete";
const MOVE: &str = "org.ruyaos.Platform1.RomsManage.Move";
const START_IMPORT: &str = "org.ruyaos.Platform1.RomsManage.StartImport";
const LIST_LOCATIONS: &str = "org.ruyaos.Platform1.RomsManage.ListLocations";
const ADD_LOCATION: &str = "org.ruyaos.Platform1.RomsManage.AddLocation";
const REMOVE_LOCATION: &str = "org.ruyaos.Platform1.RomsManage.RemoveLocation";
const GET_SETTINGS: &str = "org.ruyaos.Platform1.RomsManage.GetSettings";
const SET_SETTING: &str = "org.ruyaos.Platform1.RomsManage.SetSetting";
const LIST_JOBS: &str = "org.ruyaos.Platform1.RomsManage.ListJobs";
const CANCEL_JOB: &str = "org.ruyaos.Platform1.RomsManage.CancelJob";
const IMPORT_AVAILABLE: &str = "org.ruyaos.Platform1.RomsManage.ImportAvailable";
const PLAY: &str = "org.ruyaos.Platform1.RomsManage.Play";
const HAS_APP: &str = "org.ruyaos.Platform1.RomsManage.HasApp";
const DEFAULT_APP: &str = "org.ruyaos.Platform1.RomsManage.DefaultApp";
const CHOOSE_DEFAULT_APP: &str = "org.ruyaos.Platform1.RomsManage.ChooseDefaultApp";
const MANAGE_OPEN_ART: &str = "org.ruyaos.Platform1.RomsManage.OpenArt";
const DELETE_ARTWORK: &str = "org.ruyaos.Platform1.RomsManage.DeleteArtwork";
const MANAGE_RESPONSE: &str = "org.ruyaos.Platform1.RomsManage.ManageResponse";
const ENTRIES_CHANGED: &str = "org.ruyaos.Platform1.RomsManage.EntriesChanged";
const JOB_CHANGED: &str = "org.ruyaos.Platform1.RomsManage.JobChanged";
const LOCATIONS_CHANGED: &str = "org.ruyaos.Platform1.RomsManage.LocationsChanged";
const IMPORT_AVAILABLE_CHANGED: &str = "org.ruyaos.Platform1.RomsManage.ImportAvailableChanged";
const ANSWER_MANAGE: &str = "org.ruyaos.Platform1.Manage.AnswerManage";
/// The scenario's profiles: every app is the first one's, an admin at start (`SetAdmin` makes it
/// standard for a case); the second is a standard profile, for "not active" and another
/// profile's job. The third only sits down to play, in a guest's grey (RUY-2362).
const PROFILE: &str = "p1";
const OTHER_PROFILE: &str = "p2";
const THIRD_PROFILE: &str = "p3";
/// How many apps the scenario has (more than all cases take together).
const APPS: usize = 300;
/// How many instances of the image's manager app the scenario has (`Ctx::manager`; no case takes
/// more than two).
const MANAGERS: usize = 64;
/// How many instances of the image's Saves app the scenario has (`Ctx::saves_app`; no case takes more than two).
const SAVES_APPS: usize = 32;
/// A process name the scenario lacks: an unsandboxed caller.
const UNSANDBOXED: &str = "unsandboxed";

/// The scenario app number `n`.
fn app_name(n: usize) -> String {
    format!("app{n}")
}

fn app_of(n: usize) -> ScenarioApp {
    ScenarioApp {
        app_id: format!("org.ruyaos.conformance.App{n}"),
        instance: n.to_string(),
    }
}

/// The app id the manager door `door` ([`ROMS_MANAGE`]) admits, from the image's
/// manager-apps file, the one source (`mock::IMAGE_MANAGER_APPS`); "" when the file lists none, which the
/// scenario refuses.
fn manager_id(door: &str) -> String {
    ManagerApps::parse(IMAGE_MANAGER_APPS)
        .ok()
        .and_then(|apps| {
            let mut listed = apps.iter();
            listed.find_map(|(id, d)| (d == door).then(|| id.to_owned()))
        })
        .unwrap_or_default()
}

/// The scenario's manager instance number `n`: the image's manager app, an instance of its own.
fn manager_name(n: usize) -> String {
    format!("manager{n}")
}

fn manager_of(n: usize) -> ScenarioApp {
    ScenarioApp {
        app_id: manager_id(ROMS_MANAGE),
        instance: (5000 + n).to_string(),
    }
}

/// The scenario's Saves app instance number `n`.
fn saves_app_name(n: usize) -> String {
    format!("saves{n}")
}

fn saves_app_of(n: usize) -> ScenarioApp {
    ScenarioApp {
        app_id: manager_id(SAVES_MANAGE),
        instance: (6000 + n).to_string(),
    }
}

// ---- the scenario's ROM collection (RUY-1307): its one source, served by the mock ----
/// A multi-disc set of system [`SET3_SYSTEM`]: a playlist and its two discs, whose record hash is
/// the first disc's (ADR-048 A10 point 6).
const SET3: &str = "00112233445566778899aabbccddeeff";
const SET3_SYSTEM: &str = "psx";
/// A single file of system `nes`.
const ONE: &str = "0123456789abcdef0123456789abcdef";
/// The largest set (128 members, ADR-048 A10 point 3: a cue and 127 tracks, its primary the
/// first track), of system `psx`.
const BIG: &str = "b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1b1";
/// A single `nes` file the not-found case takes out of the collection (`Platform1Mock.RemoveEntry`).
const GONE: &str = "60e060e060e060e060e060e060e060e0";
/// An entry id no entry has.
const MISSING: &str = "ffffffffffffffffffffffffffffffff";
/// A single `nes` file the manager's Delete takes out of the collection (RUY-1390).
const DOOMED: &str = "d00d00d00d00d00d00d00d00d00d00d0";
/// A single `nes` file without art that the art case gives a cover (`Platform1Mock.DeliverCover`)
/// and then takes out of the collection (RUY-1798).
const FADED: &str = "fadefadefadefadefadefadefadefade";
/// The bytes of a second cover [`FADED`] gets, other than the first (RUY-1841).
const FADED_NEWER_COVER: &str = "Faded newer cover";
/// An entry that needs a system (its system ""), with art: GameData1's OpenArt finds it, no app
/// may learn that it exists (RUY-1798).
const ADRIFT: &str = "5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e";
/// A single file that needs a system, which the SetSystem case files under `nes` (ADR-048 A36).
const MYSTERY: &str = "0dd00dd00dd00dd00dd00dd00dd00dd0";
/// A single file that needs a system, of the same bytes as [`ONE`]: `nes` refuses it as its copy.
const COPY: &str = "c09ec09ec09ec09ec09ec09ec09ec09e";
/// An art member as [`Ctx::covers`] calls it: the peer's command and the element.
type ArtDoor = (&'static str, &'static str);
/// Roms.OpenRomArt.
const ART: ArtDoor = ("art", OPEN_ART);
/// Roms.OpenRomArt, its fds kept by the peer as `art:<id>`.
const ART_KEPT: ArtDoor = ("art-keep", OPEN_ART);
/// RomsManage.OpenArt.
const MANAGE_ART: ArtDoor = ("manage-art", MANAGE_OPEN_ART);
/// The bytes of [`ONE`]'s cover.
const ONE_COVER: &str = "Mock Cart cover";
/// The bytes of [`ADRIFT`]'s cover.
const ADRIFT_COVER: &str = "Adrift cover";
/// A single `nes` file with a cover that the manager's art case takes out of the collection
/// (RUY-1834).
const PALE: &str = "9a1e9a1e9a1e9a1e9a1e9a1e9a1e9a1e";
/// The bytes of [`PALE`]'s cover.
const PALE_COVER: &str = "Pale cover";

/// A single `snes` file, [`HEADERED_DUMP`] behind a copier header (ADR-048 A23).
const HEADERED: &str = "5bc05bc05bc05bc05bc05bc05bc05bc0";
/// The letters of [`HEADERED`]'s header and dump, each with how many of it.
const HEADERED_HEADER: (&str, usize) = ("h", 512);
const HEADERED_DUMP: (&str, usize) = ("d", 1024);

fn member(name: &str, text: &str) -> ScenarioMember {
    ScenarioMember {
        name: name.to_owned(),
        file: None,
        text: Some(text.to_owned()),
    }
}

fn rom_entry(
    id: &str,
    system: &str,
    primary: usize,
    discs: usize,
    members: Vec<ScenarioMember>,
) -> ScenarioEntry {
    ScenarioEntry {
        comment: Vec::new(),
        id: id.to_owned(),
        system: system.to_owned(),
        title: None,
        region: None,
        primary,
        discs,
        members,
        art: None,
    }
}

/// The collection: [`SET3`], [`ONE`] (with a cover), [`BIG`], [`GONE`], [`DOOMED`], [`FADED`],
/// [`ADRIFT`] (needs a system, with a cover), [`PALE`] (with a cover), [`HEADERED`],
/// [`MYSTERY`] and [`COPY`] (both need a system), every member's and cover's bytes inline.
fn entries() -> Vec<ScenarioEntry> {
    let set = vec![
        member(
            "Mock Disc.m3u",
            "Mock Disc (Disc 1).bin\nMock Disc (Disc 2).bin\n",
        ),
        member("Mock Disc (Disc 1).bin", "disc one"),
        member("Mock Disc (Disc 2).bin", "disc two"),
    ];
    // A cue and 127 tracks (ADR-048 A11 point 7: the descriptor first, the primary a track).
    let big = std::iter::once(member("Big.cue", r#"FILE "Track 001.bin" BINARY"#))
        .chain(
            (1..ruya_ids::MAX_ENTRY_MEMBERS)
                .map(|n| member(&format!("Track {n:03}.bin"), &format!("track {n}"))),
        )
        .collect();
    let cover = |text: &str| {
        Some(ScenarioArt {
            file: None,
            text: Some(text.to_owned()),
        })
    };
    let one = ScenarioEntry {
        art: cover(ONE_COVER),
        ..rom_entry(ONE, "nes", 0, 1, vec![member("Mock Cart.nes", "cart")])
    };
    let adrift = ScenarioEntry {
        art: cover(ADRIFT_COVER),
        ..rom_entry(ADRIFT, "", 0, 1, vec![member("Adrift.bin", "adrift")])
    };
    let pale = ScenarioEntry {
        art: cover(PALE_COVER),
        ..rom_entry(PALE, "nes", 0, 1, vec![member("Pale.nes", "pale")])
    };
    let run = |(letter, n): (&str, usize)| letter.repeat(n);
    let headered = run(HEADERED_HEADER) + &run(HEADERED_DUMP);
    vec![
        rom_entry(SET3, SET3_SYSTEM, 1, 2, set),
        one,
        rom_entry(BIG, "psx", 1, 1, big),
        rom_entry(GONE, "nes", 0, 1, vec![member("Gone.nes", "gone")]),
        rom_entry(DOOMED, "nes", 0, 1, vec![member("Doomed.nes", "doomed")]),
        rom_entry(FADED, "nes", 0, 1, vec![member("Faded.nes", "faded")]),
        adrift,
        pale,
        rom_entry(
            HEADERED,
            "snes",
            0,
            1,
            vec![member("Headered.smc", &headered)],
        ),
        rom_entry(MYSTERY, "", 0, 1, vec![member("Mystery.bin", "mystery")]),
        rom_entry(COPY, "", 0, 1, vec![member("Copy.bin", "cart")]),
    ]
}

/// The scenario's entry `id`.
fn rom(id: &str) -> Result<ScenarioEntry, String> {
    entries()
        .into_iter()
        .find(|e| e.id == id)
        .ok_or_else(|| format!("no entry {id} in the scenario"))
}

/// The member names of the entry `id`, in OpenRom's order, as the peer joins them.
fn names_of(id: &str) -> Result<String, String> {
    let names: Vec<String> = rom(id)?.members.into_iter().map(|m| m.name).collect();
    Ok(crate::peer::joined(&names))
}

/// The SHA-1s of the entry `id`'s members, as the peer joins them.
fn sha1s_of(id: &str) -> Result<String, String> {
    let sha1s: Vec<String> = rom(id)?
        .members
        .iter()
        .map(|m| sha1_hex(m.text.as_deref().unwrap_or_default().as_bytes()))
        .collect();
    Ok(crate::peer::joined(&sha1s))
}

/// RUY-1796: every `<id>:<art>` word of the peer's `art-token` or `entries-art` reply carries
/// an `art` of signature s that is "" (`-`) or a token `ruya_ids::valid_art_token` accepts; at
/// least `want` ids are listed.
fn art_tokens_valid(member: &str, words: &str, want: &[&str]) -> Result<(), String> {
    let listed: Vec<(&str, &str)> = words
        .split('|')
        .filter_map(|word| word.split_once(':'))
        .collect();
    for id in want {
        if !listed.iter().any(|(listed, _)| listed == id) {
            return Err(format!("{member}: {words}, expected {id} listed"));
        }
    }
    match listed
        .iter()
        .find(|(_, art)| *art != "-" && !ruya_ids::valid_art_token(art))
    {
        Some((id, art)) => Err(format!(
            "{member}: {id} has art {art:?}, expected \"\" or 1 to 16 of [0-9a-z] (`?`: no `art` of signature s)"
        )),
        None => Ok(()),
    }
}

/// The record hash of the entry `id`: its primary member's SHA-1.
fn primary_sha1(id: &str) -> Result<String, String> {
    let e = rom(id)?;
    let m = e.members.get(e.primary).ok_or("no primary")?;
    Ok(sha1_hex(m.text.as_deref().unwrap_or_default().as_bytes()))
}

/// The scenario `run` needs the mock to load (`ruya-platform-conformance scenario`).
pub fn scenario() -> Scenario {
    Scenario {
        comment: Vec::new(),
        profile: PROFILE.into(),
        profiles: [PROFILE, OTHER_PROFILE, THIRD_PROFILE]
            .map(str::to_owned)
            .into(),
        colors: [
            (PROFILE, "blue"),
            (OTHER_PROFILE, "green"),
            (THIRD_PROFILE, ""),
        ]
        .map(|(profile, color)| (profile.to_owned(), color.to_owned()))
        .into(),
        players: Vec::new(),
        active: None,
        default_app: None,
        // The first profile is an admin (the manager door's admin-only members, "roms.manage"
        // set from the shell, which the mock's Manage counts as); the second is standard.
        admins: [PROFILE.to_owned()].into(),
        apps: (1..=APPS)
            .map(|n| (app_name(n), app_of(n)))
            .chain((1..=MANAGERS).map(|n| (manager_name(n), manager_of(n))))
            .chain((1..=SAVES_APPS).map(|n| (saves_app_name(n), saves_app_of(n))))
            .collect(),
        entries: entries(),
    }
}

pub struct Case {
    pub name: &'static str,
    /// The public elements this case calls or receives ("<interface>.<member>").
    pub covers: &'static [&'static str],
    pub run: fn(&mut Ctx) -> Result<(), String>,
}

/// Every case, in the order they run.
pub fn all() -> impl Iterator<Item = &'static Case> {
    CASES.iter().chain(saves::CASES).chain(players::CASES)
}

/// The public elements of `org.ruyaos.Platform1.xml` in an apis.json (lint-dev-docs.ps1) that no
/// case covers, and covered elements that are not public there; an error if it is no apis.json.
pub fn coverage(apis_json: &str) -> Result<Vec<String>, String> {
    let entries: Vec<serde_json::Value> =
        serde_json::from_str(apis_json).map_err(|e| format!("not an apis.json: {e}"))?;
    let mut public = BTreeSet::new();
    for e in &entries {
        let file = e["file"].as_str().unwrap_or("");
        if !file.ends_with("/org.ruyaos.Platform1.xml") {
            continue;
        }
        let (Some(i), Some(m)) = (e["interface"].as_str(), e["member"].as_str()) else {
            return Err(format!(
                "an apis.json entry without interface or member: {e}"
            ));
        };
        public.insert(format!("{i}.{m}"));
    }
    let covered: BTreeSet<String> = all()
        .flat_map(|c| c.covers.iter().map(|s| (*s).to_owned()))
        .collect();
    let mut problems: Vec<String> = public
        .difference(&covered)
        .map(|e| format!("no conformance case for {e}"))
        .collect();
    problems.extend(
        covered
            .difference(&public)
            .map(|e| format!("a case covers {e}, which is not a public element")),
    );
    Ok(problems)
}

/// One case's world: the bus, the contract's documented statuses, the next unused app.
pub struct Ctx {
    conn: Connection,
    docs: Docs,
    next_app: usize,
    next_manager: usize,
    next_saves_app: usize,
}

/// One app of the scenario, run as a peer process.
pub struct App {
    pub peer: Peer,
    pub name: String,
    pub app_id: String,
    pub scope: String,
}

impl App {
    /// The scenario app `name`, `app`, as a peer process.
    fn spawn(name: String, app: ScenarioApp) -> Result<App, String> {
        let scope = instance_scope(&app.app_id, &app.instance).ok_or("no scope")?;
        Ok(App {
            peer: Peer::spawn(&name)?,
            name,
            app_id: app.app_id,
            scope,
        })
    }
}

impl Ctx {
    /// The session bus, with a mock on it; `Err` (the run is NOT RUN) without one.
    pub fn connect(docs: Docs) -> Result<Ctx, String> {
        futures_lite::future::block_on(async {
            let conn = Connection::session()
                .await
                .map_err(|e| format!("no session bus: {e}"))?;
            let bus = zbus::fdo::DBusProxy::new(&conn)
                .await
                .map_err(|e| e.to_string())?;
            let name = zbus::names::BusName::try_from(MOCK_BUS_NAME).map_err(|e| e.to_string())?;
            if !bus.name_has_owner(name).await.unwrap_or(false) {
                return Err(format!(
                    "no {MOCK_BUS_NAME} on the session bus: start ruya-platform-mock with \
                     `ruya-platform-conformance scenario` as its scenario"
                ));
            }
            Ok(Ctx {
                conn,
                docs,
                next_app: 1,
                next_manager: 1,
                next_saves_app: 1,
            })
        })
    }

    /// Runs `case`; the active profile is the first again afterwards, whatever happened.
    pub fn run(&mut self, case: &Case) -> Result<(), String> {
        let result = (case.run)(self);
        let restored = self.switch(PROFILE);
        result.and(restored)
    }

    /// A fresh app of the scenario.
    fn app(&mut self) -> Result<App, String> {
        let n = self.next_app;
        if n > APPS {
            return Err(format!("the scenario has only {APPS} apps"));
        }
        self.next_app += 1;
        App::spawn(app_name(n), app_of(n))
    }

    /// A fresh app the console started without a ROM (`Launch` first, as Session1's GrantLaunch
    /// comes for every run), its connection 0 open: its `hash` and `pick` requests reach the
    /// player at once (ADR-048 A24).
    fn launched(&mut self) -> Result<App, String> {
        let app = self.app()?;
        self.launched_app(app)
    }

    /// A fresh app that asked by the hash of [`ONE`] on its connection 0 before its launch record
    /// came (ADR-048 A24): the app, the request's args and its id.
    fn asked_early(&mut self) -> Result<(App, String, String), String> {
        let hash = format!(r#"{{"system":"nes","sha1s":["{}"]}}"#, primary_sha1(ONE)?);
        let mut app = self.app()?;
        app.peer.open()?;
        let request = self.request(&mut app, "hash", &hash)?;
        Ok((app, hash, request))
    }

    /// A fresh instance of the image's manager app (RUY-1390), not launched yet.
    fn manager(&mut self) -> Result<App, String> {
        let n = self.next_manager;
        if n > MANAGERS {
            return Err(format!(
                "the scenario has only {MANAGERS} manager instances"
            ));
        }
        self.next_manager += 1;
        App::spawn(manager_name(n), manager_of(n))
    }

    /// A fresh manager instance the console launched, its connection 0 open.
    fn launched_manager(&mut self) -> Result<App, String> {
        let app = self.manager()?;
        self.launched_app(app)
    }

    /// `app` once the console launched it (no ROM: `Launch` first, as Session1's GrantLaunch comes for every
    /// run), its connection 0 open.
    fn launched_app(&self, mut app: App) -> Result<App, String> {
        self.launch(&app, "", Status::Ok)?;
        app.peer.open()?;
        Ok(app)
    }

    /// `app` with its connection 0 registered for its lifecycle events, the opt-in for a manager door's signals.
    fn registered_app(&self, mut app: App) -> Result<App, String> {
        let got = app.peer.call(0, "Register")?;
        self.expect(REGISTER, &got, Status::Ok)?;
        Ok(app)
    }

    /// A fresh instance of the image's Saves app (RUY-2208), not launched yet.
    fn saves_app(&mut self) -> Result<App, String> {
        let n = self.next_saves_app;
        if n > SAVES_APPS {
            return Err(format!("the scenario has only {SAVES_APPS} Saves apps"));
        }
        self.next_saves_app += 1;
        App::spawn(saves_app_name(n), saves_app_of(n))
    }

    /// As [`Self::launched_manager`], of the Saves app.
    fn launched_saves_app(&mut self) -> Result<App, String> {
        let app = self.saves_app()?;
        self.launched_app(app)
    }

    /// As [`Self::registered_manager`], of the Saves app.
    fn registered_saves_app(&mut self) -> Result<App, String> {
        let app = self.launched_saves_app()?;
        self.registered_app(app)
    }

    /// A launched manager whose connection 0 is registered for its lifecycle events, the opt-in
    /// for RomsManage's signals.
    fn registered_manager(&mut self) -> Result<App, String> {
        let app = self.launched_manager()?;
        self.registered_app(app)
    }

    /// `got` must be `want`, and both must be statuses the XML documents for `element`.
    fn expect(&self, element: &str, got: &str, want: Status) -> Result<(), String> {
        let want = want.as_str();
        if !self.docs.allows(element, want) {
            return Err(format!(
                "the case expects {want:?} from {element}, which the XML does not document"
            ));
        }
        if got != want {
            let note = if self.docs.allows(element, got) {
                ""
            } else {
                " (not even a status the XML documents for it)"
            };
            return Err(format!(
                "{element} answered {got:?}, expected {want:?}{note}"
            ));
        }
        Ok(())
    }

    fn call(
        &self,
        dest: &str,
        path: &str,
        iface: &str,
        member: &str,
        body: &(impl serde::Serialize + zbus::DynamicType),
    ) -> Result<String, String> {
        futures_lite::future::block_on(call(&self.conn, dest, path, iface, member, body))
    }

    /// The mock's `Fire`: the event for `app`, the answer of NotifyLifecycle.
    fn fire(&self, app: &App, event: &str, value_ms: u64) -> Result<String, String> {
        self.call(
            MOCK_BUS_NAME,
            MOCK_PATH,
            MOCK,
            "Fire",
            &(app.name.as_str(), event, value_ms),
        )
    }

    /// `fire` in the background, for a "stopping" that waits for the app's answer.
    fn fire_later(
        &self,
        app: &App,
        event: &str,
        value_ms: u64,
    ) -> JoinHandle<Result<String, String>> {
        let (conn, name, event) = (self.conn.clone(), app.name.clone(), event.to_owned());
        std::thread::spawn(move || {
            futures_lite::future::block_on(call(
                &conn,
                MOCK_BUS_NAME,
                MOCK_PATH,
                MOCK,
                "Fire",
                &(name.as_str(), event.as_str(), value_ms),
            ))
        })
    }

    fn switch(&self, profile: &str) -> Result<(), String> {
        let got = self.call(MOCK_BUS_NAME, MOCK_PATH, MOCK, "SwitchProfile", &(profile,))?;
        if got == Status::Ok.as_str() {
            Ok(())
        } else {
            Err(format!("SwitchProfile {profile}: {got}"))
        }
    }

    fn set_permission(&self, app: &App, allowed: bool) -> Result<(), String> {
        let got = self.call(
            BUS_NAME,
            OBJECT_PATH,
            MANAGE,
            "SetPermission",
            &(PROFILE, app.app_id.as_str(), KEY, allowed),
        )?;
        if got == Status::Ok.as_str() {
            Ok(())
        } else {
            Err(format!("SetPermission {allowed}: {got}"))
        }
    }

    /// Manage.SetPermission of `key` for `app` in the scenario's profile: its status.
    fn set_key(&self, app: &App, key: &str, allowed: bool) -> Result<String, String> {
        self.call(
            BUS_NAME,
            OBJECT_PATH,
            MANAGE,
            "SetPermission",
            &(PROFILE, app.app_id.as_str(), key, allowed),
        )
    }

    /// Manage.ClearPermission of `key` for `app` in the scenario's profile: its status.
    fn clear_key(&self, app: &App, key: &str) -> Result<String, String> {
        self.call(
            BUS_NAME,
            OBJECT_PATH,
            MANAGE,
            "ClearPermission",
            &(PROFILE, app.app_id.as_str(), key),
        )
    }

    /// A Manage method's whole answer: (status, list).
    fn listed<T>(
        &self,
        member: &str,
        body: &(impl serde::Serialize + zbus::DynamicType),
    ) -> Result<(String, Vec<T>), String>
    where
        T: serde::de::DeserializeOwned + zbus::Type,
    {
        futures_lite::future::block_on(async {
            let reply = self
                .conn
                .call_method(Some(BUS_NAME), OBJECT_PATH, Some(MANAGE), member, body)
                .await
                .map_err(|e| format!("{MANAGE}.{member}: {e}"))?;
            reply
                .body()
                .deserialize::<(String, Vec<T>)>()
                .map_err(|e| format!("{MANAGE}.{member}: not its shape: {e}"))
        })
    }

    /// The (key, allowed) the scenario's profile set for `app`.
    fn choices_of(&self, app: &App) -> Result<Vec<(String, bool)>, String> {
        let (status, list) =
            self.listed::<(String, String, bool)>("ListPermissions", &(PROFILE,))?;
        if status != Status::Ok.as_str() {
            return Err(format!("ListPermissions: {status}"));
        }
        Ok(list
            .into_iter()
            .filter(|(a, _, _)| *a == app.app_id)
            .map(|(_, k, b)| (k, b))
            .collect())
    }

    /// Manage.NotifyLifecycle for `scope` in `profile` (unchecked on the mock's session bus).
    fn notify(
        &self,
        profile: &str,
        scope: &str,
        event: &str,
        value_ms: u64,
    ) -> Result<String, String> {
        self.call(
            BUS_NAME,
            OBJECT_PATH,
            MANAGE,
            "NotifyLifecycle",
            &(profile, scope, event, value_ms),
        )
    }

    /// A fresh app with one registered connection (number 0).
    fn registered(&mut self) -> Result<App, String> {
        let mut app = self.app()?;
        let n = app.peer.open()?;
        let got = app.peer.call(n, "Register")?;
        self.expect(REGISTER, &got, Status::Ok)?;
        Ok(app)
    }

    /// The next signal of the app's connection `n` must be `want` (with its argument), sent to it
    /// alone.
    fn signal(&self, app: &mut App, n: usize, want: &str) -> Result<(), String> {
        let got = app.peer.signal(n)?;
        let want = format!("{want} unicast");
        if got == want {
            Ok(())
        } else {
            Err(format!(
                "{} got the signal {got:?}, expected {want:?}",
                app.name
            ))
        }
    }

    /// A "stopping" for `app`, run until its Stopping signal arrived: the pending answer.
    fn stopping(
        &self,
        app: &mut App,
        deadline_ms: u64,
    ) -> Result<JoinHandle<Result<String, String>>, String> {
        let answer = self.fire_later(app, "stopping", deadline_ms);
        self.signal(app, 0, &format!("Stopping {deadline_ms}"))?;
        Ok(answer)
    }

    fn settled(
        &self,
        answer: JoinHandle<Result<String, String>>,
        want: Status,
    ) -> Result<(), String> {
        let got = answer.join().map_err(|_| "the Fire call panicked")??;
        self.expect(NOTIFY, &got, want)
    }

    /// The app's RequestRomAccess on its connection 0 (`args`: a JSON object without spaces):
    /// "ok" and a 32-hex request id, which it returns.
    fn request(&self, app: &mut App, scope: &str, args: &str) -> Result<String, String> {
        let got = app.peer.command(&format!("request 0 {scope} {args}"))?;
        let (status, request) = got.split_once(' ').unwrap_or((&got, ""));
        self.expect(REQUEST, status, Status::Ok)?;
        request_id(request).map_err(|e| format!("RequestRomAccess gave {e}"))
    }

    /// The app's next signal must be RomAccessResponse for `request` with `status` and `roms`,
    /// sent to it alone.
    fn response(
        &self,
        app: &mut App,
        request: &str,
        status: Status,
        roms: &[&str],
    ) -> Result<(), String> {
        if !self.docs.allows(RESPONSE, status.as_str()) {
            return Err(format!(
                "the case expects {status:?} from {RESPONSE}, which the XML does not document"
            ));
        }
        let roms: Vec<String> = roms.iter().map(|r| (*r).to_owned()).collect();
        let want = format!(
            "RomAccessResponse {request} {} {}",
            status.as_str(),
            crate::peer::joined(&roms)
        );
        self.signal(app, 0, &want)
    }

    /// A Players, Roms, RomsManage or SavesManage command of the app on its connection 0, whose reply starts with a
    /// status: that status checked against `element`'s, the rest returned.
    fn roms(
        &self,
        app: &mut App,
        command: &str,
        element: &str,
        want: Status,
    ) -> Result<String, String> {
        let got = app.peer.command(command)?;
        let (status, rest) = got.split_once(' ').unwrap_or((&got, ""));
        self.expect(element, status, want)?;
        Ok(rest.to_owned())
    }

    /// Every open request of both doors (Manage.ListAccessRequests), as listed.
    fn open_requests(&self) -> Result<Vec<HashMap<String, OwnedVariant>>, String> {
        let (status, list) =
            self.listed::<HashMap<String, OwnedVariant>>("ListAccessRequests", &())?;
        if status != Status::Ok.as_str() {
            return Err(format!("ListAccessRequests: {status}"));
        }
        Ok(list)
    }

    /// The requests waiting for the player (Manage.ListAccessRequests): (request, app, scope).
    fn waiting(&self) -> Result<Vec<(String, String, String)>, String> {
        Ok(self
            .open_requests()?
            .iter()
            .map(|r| (text(r, "request"), text(r, "app"), text(r, "scope")))
            .collect())
    }

    /// Waits until the player is asked `request`: a stored allow is looked up first, after the reply.
    fn shown(&self, request: &str) -> Result<(), String> {
        let until = Instant::now() + PATIENCE;
        while !self.waiting()?.iter().any(|w| w.0 == request) {
            if Instant::now() > until {
                return Err("the request is not shown to the player".into());
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        Ok(())
    }

    /// The manager door's requests the shell is shown (Manage.ListAccessRequests, the records
    /// with an `action`).
    fn manage_waiting(&self) -> Result<Vec<ManageShown>, String> {
        let list = self.open_requests()?;
        let mut found = Vec::new();
        for r in list.iter().filter(|r| r.contains_key("action")) {
            let args = match r.get("args") {
                Some(v) => HashMap::<String, OwnedVariant>::try_from(
                    v.try_clone().map_err(|e| format!("args: {e}"))?,
                )
                .map_err(|e| format!("args: {e}"))?,
                None => HashMap::new(),
            };
            found.push((
                text(r, "request"),
                text(r, "profile"),
                text(r, "action"),
                ["id", "system"].map(|key| text(&args, key)).concat(),
                args.len(),
            ));
        }
        Ok(found)
    }

    /// The player's answer (Manage.AnswerAccess, as the shell): `want` expected.
    fn answer(
        &self,
        request: &str,
        choice: &str,
        ids: &[&str],
        want: Status,
    ) -> Result<(), String> {
        let got = self.call(
            BUS_NAME,
            OBJECT_PATH,
            MANAGE,
            "AnswerAccess",
            &(request, choice, ids),
        )?;
        self.expect(ANSWER, &got, want)
    }

    /// How many GameData1 calls the door made to the mock's collection so far.
    fn game_data_calls(&self) -> Result<u32, String> {
        futures_lite::future::block_on(async {
            let reply = self
                .conn
                .call_method(
                    Some(MOCK_BUS_NAME),
                    MOCK_PATH,
                    Some(MOCK),
                    "GameDataCalls",
                    &(),
                )
                .await
                .map_err(|e| format!("{MOCK}.GameDataCalls: {e}"))?;
            let (status, calls): (String, u32) = reply
                .body()
                .deserialize()
                .map_err(|e| format!("{MOCK}.GameDataCalls: {e}"))?;
            if status == Status::Ok.as_str() {
                Ok(calls)
            } else {
                Err(format!("{MOCK}.GameDataCalls: {status}"))
            }
        })
    }

    /// How many GameData1 calls `f` made the door make.
    fn calls_of(&self, f: impl FnOnce() -> Result<(), String>) -> Result<u32, String> {
        let before = self.game_data_calls()?;
        f()?;
        Ok(self.game_data_calls()? - before)
    }

    /// The mock's `Launch`: the console started `app` with the ROM `rom` ("" none), exactly
    /// Manage.GrantLaunch for its scope; `want` expected.
    fn launch(&self, app: &App, rom: &str, want: Status) -> Result<(), String> {
        let got = self.call(
            MOCK_BUS_NAME,
            MOCK_PATH,
            MOCK,
            "Launch",
            &(app.name.as_str(), rom),
        )?;
        self.expect(GRANT, &got, want)
    }

    /// The mock's `EndLaunch`: the launch of `app` ended, exactly Manage.EndLaunch for its scope;
    /// "ok" expected (it is idempotent).
    fn end_launch(&self, app: &App) -> Result<(), String> {
        let got = self.call(
            MOCK_BUS_NAME,
            MOCK_PATH,
            MOCK,
            "EndLaunch",
            &(app.name.as_str(),),
        )?;
        self.expect(END, &got, Status::Ok)
    }

    /// The mock's RemoveEntry: the entry `id` leaves the collection.
    fn remove_entry(&self, id: &str) -> Result<(), String> {
        self.mock_ok("RemoveEntry", &(id,))
    }

    /// The mock's DeliverCover: the entry `id` gets a new cover under a new token.
    fn deliver_cover(&self, id: &str) -> Result<(), String> {
        self.mock_ok("DeliverCover", &(id, ""))
    }

    /// The mock's DeliverCover with `text`: the new cover's bytes are the text's, not the entry's
    /// scenario picture (RUY-1841), so a reader can tell it from the old one.
    fn deliver_cover_of(&self, id: &str, text: &str) -> Result<(), String> {
        self.mock_ok("DeliverCover", &(id, text))
    }

    /// An art call of `ids` through `door` on the app's connection 0 answers "ok" with exactly
    /// `covers`, in that order: each entry's id with a valid token and one fd, a regular file opened
    /// read-only, of those bytes. Its tokens.
    fn covers(
        &self,
        app: &mut App,
        door: ArtDoor,
        ids: &[&str],
        covers: &[(&str, &[u8])],
    ) -> Result<Vec<String>, String> {
        let got = self.art_words(app, door, ids, Status::Ok)?;
        let words: Vec<Vec<&str>> = got
            .split('|')
            .filter(|w| *w != "-")
            .map(|w| w.split(':').collect())
            .collect();
        let mut tokens = Vec::new();
        for word in &words {
            match word.as_slice() {
                [_, token, _] if ruya_ids::valid_art_token(token) => {
                    tokens.push((*token).to_owned());
                }
                _ => return Err(format!("{} {ids:?}: no valid token in {got}", door.1)),
            }
        }
        let want: Vec<(&str, String)> = covers.iter().map(|(id, b)| (*id, sha1_hex(b))).collect();
        let have: Vec<(&str, String)> = words.iter().map(|w| (w[0], w[2].to_owned())).collect();
        if have == want {
            Ok(tokens)
        } else {
            Err(format!(
                "{} {ids:?} gave {got}, expected the covers {want:?}",
                door.1
            ))
        }
    }

    /// An art call answers `want`, which is not "ok", with nothing (never a placeholder, ADR-048).
    fn no_covers(
        &self,
        app: &mut App,
        door: ArtDoor,
        ids: &[&str],
        want: Status,
    ) -> Result<(), String> {
        let got = self.art_words(app, door, ids, want)?;
        if got == "-" {
            Ok(())
        } else {
            Err(format!("{} {ids:?}: {want:?} with {got}", door.1))
        }
    }

    fn art_words(
        &self,
        app: &mut App,
        (command, element): ArtDoor,
        ids: &[&str],
        want: Status,
    ) -> Result<String, String> {
        let ids = match ids {
            [] => "-".to_owned(),
            ids => ids.join(","),
        };
        self.roms(app, &format!("{command} 0 {ids}"), element, want)
    }

    /// The `art` token of the entry `id` in the app's ListRoms `scope` ("-" for "").
    fn art_token(&self, app: &mut App, scope: &str, id: &str) -> Result<String, String> {
        let words = self.roms(app, &format!("art-token 0 {scope}"), LIST_ROMS, Status::Ok)?;
        art_tokens_valid("ListRoms", &words, &[id])?;
        words
            .split('|')
            .find_map(|w| w.strip_prefix(&format!("{id}:")).map(str::to_owned))
            .ok_or_else(|| format!("ListRoms {scope}: {words}, expected {id} listed"))
    }

    /// A call of the mock's control interface that must answer "ok".
    fn mock_ok(
        &self,
        member: &str,
        body: &(impl serde::Serialize + zbus::DynamicType),
    ) -> Result<(), String> {
        let got = self.call(MOCK_BUS_NAME, MOCK_PATH, MOCK, member, body)?;
        if got == Status::Ok.as_str() {
            Ok(())
        } else {
            Err(format!("{MOCK}.{member}: {got}"))
        }
    }

    /// A call of the mock's control interface whose answer is (status, value).
    fn mock_pair(
        &self,
        member: &str,
        body: &(impl serde::Serialize + zbus::DynamicType),
    ) -> Result<(String, String), String> {
        futures_lite::future::block_on(async {
            let reply = self
                .conn
                .call_method(Some(MOCK_BUS_NAME), MOCK_PATH, Some(MOCK), member, body)
                .await
                .map_err(|e| format!("{MOCK}.{member}: {e}"))?;
            reply
                .body()
                .deserialize::<(String, String)>()
                .map_err(|e| format!("{MOCK}.{member}: {e}"))
        })
    }

    /// The shell's answer `status` to the manage request `request` (the mock's AnswerManage, as
    /// Manage.AnswerManage, its GameData1 side carried out first): "ok" expected; the started
    /// job's id ("" for none).
    fn answer_manage(&self, request: &str, status: Status) -> Result<String, String> {
        let (got, job) = self.mock_pair("AnswerManage", &(request, status.as_str()))?;
        self.expect(ANSWER_MANAGE, &got, Status::Ok)?;
        Ok(job)
    }

    /// The mock's SetAdmin: `profile`'s role changes at once.
    fn set_admin(&self, profile: &str, admin: bool) -> Result<(), String> {
        self.mock_ok("SetAdmin", &(profile, admin))
    }

    /// `f`, with every ListEntries and OpenArt of the mock's collection taking `ms` meanwhile.
    fn stalled(&self, ms: u32, f: impl FnOnce() -> Result<(), String>) -> Result<(), String> {
        self.mock_ok("StallGameData", &(ms,))?;
        let result = f();
        result.and(self.mock_ok("StallGameData", &(0u32,)))
    }

    /// `f`, with the scenario's profile a standard one meanwhile; it is an admin again afterwards,
    /// whatever happened.
    fn as_standard(&self, f: impl FnOnce() -> Result<(), String>) -> Result<(), String> {
        self.set_admin(PROFILE, false)?;
        let result = f();
        let restored = self.set_admin(PROFILE, true);
        result.and(restored)
    }

    /// The mock's SetPlayApps: `item` has the apps `names`, `chosen` the one a player chose.
    fn play_apps(&self, item: &str, names: &[&str], chosen: &str) -> Result<(), String> {
        self.mock_ok("SetPlayApps", &(item, names, chosen))
    }

    /// The mock's StartJob: an import the shell started for `profile`; its job id.
    fn start_job(&self, profile: &str) -> Result<String, String> {
        let (status, job) = self.mock_pair("StartJob", &(profile,))?;
        if status == Status::Ok.as_str() && !job.is_empty() {
            Ok(job)
        } else {
            Err(format!("{MOCK}.StartJob {profile}: {status} {job:?}"))
        }
    }

    /// The mock's StartMove: a move to `location` the shell started for `profile`; its job id.
    fn start_move(&self, profile: &str, location: &str) -> Result<String, String> {
        let (status, job) = self.mock_pair("StartMove", &(profile, location))?;
        if status == Status::Ok.as_str() && !job.is_empty() {
            Ok(job)
        } else {
            Err(format!(
                "{MOCK}.StartMove {profile} {location}: {status} {job:?}"
            ))
        }
    }

    /// The mock's SetImportAvailable: a drive came (true) or the last one went.
    fn set_import_available(&self, available: bool) -> Result<(), String> {
        self.mock_ok("SetImportAvailable", &(available,))
    }

    /// The mock's SetDriveLocation: its location on a drive is `state` and holds the entry `id`.
    fn set_drive_location(&self, state: &str, id: &str) -> Result<(), String> {
        self.mock_ok("SetDriveLocation", &(state, id))
    }

    /// `run` with the entry [`ONE`] on the mock's drive, which is there; then no such location again.
    /// The manager `m` has heard the drive come and go.
    fn with_drive_location<T>(
        &mut self,
        m: &mut App,
        run: impl FnOnce(&mut Self, &mut App) -> Result<T, String>,
    ) -> Result<T, String> {
        let changed = [
            format!("EntriesChanged - - {ONE}"),
            "LocationsChanged".to_owned(),
        ];
        self.set_drive_location("present", ONE)?;
        let result = self.signals_are(m, 0, &changed).and_then(|()| run(self, m));
        self.set_drive_location("none", "")?;
        let result = result?;
        self.signals_are(m, 0, &changed)?;
        Ok(result)
    }

    /// The next `want.len()` signals of the app's connection `n` are `want`, in any order (they
    /// come from two tasks of the door), each sent to it alone.
    fn signals_are(&self, app: &mut App, n: usize, want: &[String]) -> Result<(), String> {
        let mut got = Vec::with_capacity(want.len());
        for _ in want {
            got.push(app.peer.signal(n)?);
        }
        let mut want: Vec<String> = want.iter().map(|w| format!("{w} unicast")).collect();
        got.sort();
        want.sort();
        if got == want {
            Ok(())
        } else {
            Err(format!(
                "{} got the signals {got:?}, expected {want:?}",
                app.name
            ))
        }
    }

    /// The app's own Background is its next signal on its connection 0: nothing else reached it
    /// before (the fence: the door's messages to one connection keep their order).
    fn fenced(&self, app: &mut App) -> Result<(), String> {
        self.expect(NOTIFY, &self.fire(app, "background", 0)?, Status::Ok)?;
        self.signal(app, 0, "Background")
    }

    /// The app asks for `scope` with `args` and the player answers `choice` with `ids`: the
    /// request is granted (`ok` with those ids).
    fn granted(
        &self,
        app: &mut App,
        scope: &str,
        args: &str,
        choice: &str,
        ids: &[&str],
    ) -> Result<(), String> {
        let request = self.request(app, scope, args)?;
        self.answer(&request, choice, ids, Status::Ok)?;
        self.response(app, &request, Status::Ok, ids)
    }

    /// OpenRom of `id` on the app's connection 0 answers `ok` with the entry's members in its
    /// order, each fd regular and read-only (the peer checks; also that none reopens for writing,
    /// `peer::write_reopen_checked`), and the bytes behind each fd are the scenario's; the peer
    /// keeps the fds (`read-kept`).
    fn opens_whole(&self, app: &mut App, id: &str) -> Result<(), String> {
        let names = self.roms(app, &format!("open-rom-keep 0 {id}"), OPEN_ROM, Status::Ok)?;
        let want = names_of(id)?;
        if names != want {
            return Err(format!(
                "OpenRom {id} gave the members {names}, expected {want}"
            ));
        }
        self.reads_kept(app, id)
    }

    /// The fds the peer kept of `id` still read the scenario's bytes, from the start.
    fn reads_kept(&self, app: &mut App, id: &str) -> Result<(), String> {
        let got = app.peer.command(&format!("read-kept 0 {id}"))?;
        let want = format!("ok {}", sha1s_of(id)?);
        if got == want {
            Ok(())
        } else {
            Err(format!(
                "the kept fds of {id} read {got:?}, expected {want:?}"
            ))
        }
    }
}

/// A request's id from the words after its "ok": 32 hex digits.
fn request_id(words: &str) -> Result<String, String> {
    if words.len() == 32 && words.bytes().all(|b| b.is_ascii_hexdigit()) {
        Ok(words.to_owned())
    } else {
        Err(format!("a request id {words:?}"))
    }
}

/// A manager request as the shell is shown it: (request, profile, action, the args' `id`, how
/// many args).
type ManageShown = (String, String, String, String, usize);

/// A record's string `key` ("" when it has none or another type).
fn text(record: &HashMap<String, OwnedVariant>, key: &str) -> String {
    record
        .get(key)
        .and_then(|v| <&str>::try_from(&**v).ok())
        .unwrap_or_default()
        .to_owned()
}

async fn call(
    conn: &Connection,
    dest: &str,
    path: &str,
    iface: &str,
    member: &str,
    body: &(impl serde::Serialize + zbus::DynamicType),
) -> Result<String, String> {
    let reply = conn
        .call_method(Some(dest), path, Some(iface), member, body)
        .await
        .map_err(|e| format!("{iface}.{member}: {e}"))?;
    reply
        .body()
        .deserialize::<String>()
        .map_err(|e| format!("{iface}.{member}: no status: {e}"))
}

/// The text and the key of an oversized request: a mebibyte, thousands of times what any scope takes.
const BIG_TEXT: usize = 1 << 20;
/// The elements of an oversized request's string array.
const BIG_ARRAY: usize = 100_000;

/// The requests of `an-oversized-request-argument-is-invalid` as (scope, args JSON without
/// spaces): a 100k-element `as`, a 1 MiB string and a 1 MiB key. Each is far past a limit of the
/// adapter's own (`limits::ROM_ARGS`, RUY-1369) and is well formed up to its size, so the adapter's
/// caps are what refuse it before it is copied. (The core would refuse each too, with the same
/// status: the case shows the door survives them and answers the next request, the host test
/// `the_oversized_requests_are_past_the_adapters_caps` shows each is past a cap.)
fn oversized_requests() -> Vec<(&'static str, String)> {
    let sha1s = vec![r#""a""#; BIG_ARRAY].join(",");
    vec![
        (
            "hash",
            format!(r#"{{"system":"{SET3_SYSTEM}","sha1s":[{sha1s}]}}"#),
        ),
        (
            "system",
            format!(r#"{{"system":"{}"}}"#, "s".repeat(BIG_TEXT)),
        ),
        ("all", format!(r#"{{"{}":"x"}}"#, "k".repeat(BIG_TEXT))),
    ]
}

/// The calls of `an-oversized-manage-argument-is-invalid` (RUY-1390) as peer commands without the
/// connection number, each with the element it calls: a filter of 100k ids, a filter with a 1 MiB
/// key, a FixMatch title of 1 MiB and a Delete of 100k ids. Each is far past a cap the door applies
/// after admission (`limits::MANAGE_ARGS` for the dicts, `MAX_PAGE` ids for Delete) and far under
/// the bus's message limit (`limits::BUS_MESSAGE_MAX`), so it reaches the door, which must refuse
/// it there (`the_oversized_manage_calls_are_past_the_caps_and_within_the_bus`). The ids are
/// distinct and well formed: only their number is wrong.
fn oversized_manage() -> Vec<(&'static str, String)> {
    let ids = (0..BIG_ARRAY)
        .map(|n| format!(r#""{n:032x}""#))
        .collect::<Vec<_>>()
        .join(",");
    vec![
        (LIST_ENTRIES, format!(r#"entries {{"ids":[{ids}]}}"#)),
        (
            LIST_ENTRIES,
            format!(r#"entries {{"{}":"x"}}"#, "k".repeat(BIG_TEXT)),
        ),
        (
            FIX_MATCH,
            format!(r#"fix {ONE} {{"title":"{}"}}"#, "t".repeat(BIG_TEXT)),
        ),
        (SET_SYSTEM, format!("set-system nes [{ids}]")),
        (DELETE, format!("delete [{ids}]")),
    ]
}

/// `command` (a peer command without its connection number) on connection 0.
fn on_zero(command: &str) -> String {
    match command.split_once(' ') {
        Some((verb, rest)) => format!("{verb} 0 {rest}"),
        None => format!("{command} 0"),
    }
}

/// Every served member of the manager door as a peer command, with arguments the door would refuse
/// where it takes any, and the element it calls (RUY-1390: an app that is not admitted gets
/// `not-allowed` from every one, whatever it sent).
const MANAGE_CALLS: &[(&str, &str)] = &[
    (LIST_ENTRIES, r#"entries {"bogus":"x"}"#),
    (LIST_SYSTEMS, "systems"),
    (CANDIDATES, "candidates x -"),
    (FIX_MATCH, "fix x {}"),
    (SET_SYSTEM, "set-system x []"),
    (DELETE, "delete []"),
    (START_IMPORT, r#"import {"bogus":"x"}"#),
    (PLAY, "play x"),
    (HAS_APP, "has-app x"),
    (DEFAULT_APP, "default-app x"),
    (CHOOSE_DEFAULT_APP, "choose-app x"),
    (LIST_LOCATIONS, "locations"),
    (GET_SETTINGS, "settings"),
    (SET_SETTING, r#"set bogus "x""#),
    (LIST_JOBS, "jobs"),
    (CANCEL_JOB, "cancel-job x"),
    (IMPORT_AVAILABLE, "import-available"),
    (MANAGE_OPEN_ART, "manage-art x"),
    (DELETE_ARTWORK, "delete-artwork"),
    (MOVE, "move x {}"),
    (ADD_LOCATION, r#"add-location {"bogus":"x"}"#),
    (REMOVE_LOCATION, "remove-location x"),
];

/// Every member of the manager door is `not-allowed` to the apps `launched` gives, each of which makes
/// as many calls as the caller's burst allows.
fn refused_every_manage_call(
    ctx: &mut Ctx,
    launched: fn(&mut Ctx) -> Result<App, String>,
) -> Result<(), String> {
    for calls in MANAGE_CALLS.chunks(CALLER_RATE.capacity as usize) {
        let mut app = launched(ctx)?;
        for (element, command) in calls {
            ctx.roms(&mut app, &on_zero(command), element, Status::NotAllowed)?;
        }
    }
    Ok(())
}

/// RUY-2290: a drive is added, a game asked to it, and the drive removed, each through the shell, which
/// is shown the checked arguments; the app hears one answer, with a job only for the move.
fn asks_for_drives(ctx: &Ctx, m: &mut App) -> Result<(), String> {
    let refused = Status::InvalidArgument;
    ctx.roms(m, "move 0 /media/usb {}", MOVE, refused)?;
    ctx.roms(m, r#"add-location 0 {"volume":"x"}"#, ADD_LOCATION, refused)?;
    ctx.roms(m, "remove-location 0 internal", REMOVE_LOCATION, refused)?;
    let shown = |ctx: &Ctx, reply: &str, action: &str, args: usize| -> Result<String, String> {
        let request = request_id(reply)?;
        let want = (
            request.clone(),
            PROFILE.to_owned(),
            action.to_owned(),
            String::new(),
            args,
        );
        let waiting = ctx.manage_waiting()?;
        if waiting == [want.clone()] {
            Ok(request)
        } else {
            Err(format!(
                "the shell is shown {waiting:?}, expected [{want:?}]"
            ))
        }
    };

    let asked = ctx.roms(m, "add-location 0 {}", ADD_LOCATION, Status::Ok)?;
    let request = shown(ctx, &asked, "add-location", 0)?;
    let job = ctx.answer_manage(&request, Status::Ok)?;
    let changed = "LocationsChanged".to_owned();
    let ended = format!("ManageResponse {request} ok -");
    ctx.signals_are(m, 0, &[ended, changed.clone()])?;
    let listed = ctx.roms(m, "locations 0", LIST_LOCATIONS, Status::Ok)?;
    let drive = match listed.strip_prefix("internal|") {
        Some(drive) if job.is_empty() => drive.to_owned(),
        _ => {
            return Err(format!(
                "the drive was added: job {job:?}, locations {listed}"
            ))
        }
    };

    let ask = format!(r#"move 0 {drive} {{"ids":["{ONE}"]}}"#);
    let request = shown(ctx, &ctx.roms(m, &ask, MOVE, Status::Ok)?, "move", 2)?;
    let job = ctx.answer_manage(&request, Status::Ok)?;
    let ended = format!("ManageResponse {request} ok {job}");
    let runs = format!("JobChanged {job}:running:true:{drive}:0,0,0");
    ctx.signals_are(m, 0, &[ended, runs])?;
    ctx.mock_ok("FinishJob", &(job.as_str(), "cancelled"))?;
    let stopped = format!("JobChanged {job}:finished:true:{drive}:0,0,0");
    ctx.signal(m, 0, &stopped)?;

    let ask = format!("remove-location 0 {drive}");
    let asked = ctx.roms(m, &ask, REMOVE_LOCATION, Status::Ok)?;
    let request = shown(ctx, &asked, "remove-location", 1)?;
    ctx.answer_manage(&request, Status::Ok)?;
    let ended = format!("ManageResponse {request} ok -");
    ctx.signals_are(m, 0, &[ended, changed])
}

const CASES: &[Case] = &[
    Case {
        name: "register-ok-and-again",
        covers: &[REGISTER],
        run: |ctx| {
            let mut app = ctx.registered()?;
            let again = app.peer.call(0, "Register")?;
            ctx.expect(REGISTER, &again, Status::Ok)
        },
    },
    Case {
        name: "background-is-sent-to-the-app",
        covers: &[BACKGROUND],
        run: |ctx| {
            let mut app = ctx.registered()?;
            ctx.expect(NOTIFY, &ctx.fire(&app, "background", 0)?, Status::Ok)?;
            ctx.signal(&mut app, 0, "Background")
        },
    },
    Case {
        name: "resume-carries-frozen-ms",
        covers: &[RESUME],
        run: |ctx| {
            let mut app = ctx.registered()?;
            ctx.expect(NOTIFY, &ctx.fire(&app, "resume", 1234)?, Status::Ok)?;
            ctx.signal(&mut app, 0, "Resume 1234")
        },
    },
    Case {
        name: "stopping-then-savedone-is-saved",
        covers: &[STOPPING, SAVE_DONE],
        run: |ctx| {
            let mut app = ctx.registered()?;
            let answer = ctx.stopping(&mut app, 5000)?;
            ctx.expect(SAVE_DONE, &app.peer.call(0, "SaveDone")?, Status::Ok)?;
            ctx.settled(answer, Status::Saved)
        },
    },
    Case {
        name: "stopping-without-savedone-times-out-and-a-late-savedone-is-ok",
        covers: &[STOPPING, SAVE_DONE],
        run: |ctx| {
            let mut app = ctx.registered()?;
            let answer = ctx.stopping(&mut app, 300)?;
            ctx.settled(answer, Status::Timeout)?;
            ctx.expect(SAVE_DONE, &app.peer.call(0, "SaveDone")?, Status::Ok)
        },
    },
    Case {
        name: "an-unsandboxed-caller-is-not-an-app",
        covers: &[REGISTER, SAVE_DONE],
        run: |ctx| {
            let mut peer = Peer::spawn(UNSANDBOXED)?;
            let n = peer.open()?;
            ctx.expect(REGISTER, &peer.call(n, "Register")?, Status::NotAnApp)?;
            ctx.expect(SAVE_DONE, &peer.call(n, "SaveDone")?, Status::NotAnApp)
        },
    },
    Case {
        name: "a-flood-is-rate-limited-after-the-burst",
        covers: &[REGISTER],
        run: |ctx| {
            let mut app = ctx.app()?;
            let n = app.peer.open()?;
            for i in 1..=CALLER_RATE.capacity {
                let got = app.peer.call(n, "Register")?;
                ctx.expect(REGISTER, &got, Status::Ok)
                    .map_err(|e| format!("call {i}: {e}"))?;
            }
            let got = app.peer.call(n, "Register")?;
            ctx.expect(REGISTER, &got, Status::RateLimited)
                .map_err(|e| format!("call {}: {e}", CALLER_RATE.capacity + 1))
        },
    },
    Case {
        name: "a-connection-beyond-eight-is-rate-limited",
        covers: &[REGISTER],
        run: |ctx| {
            let mut app = ctx.app()?;
            for i in 1..=MAX_NAMES + 1 {
                let n = app.peer.open()?;
                let want = if i <= MAX_NAMES {
                    Status::Ok
                } else {
                    Status::RateLimited
                };
                let got = app.peer.call(n, "Register")?;
                ctx.expect(REGISTER, &got, want)
                    .map_err(|e| format!("connection {i}: {e}"))?;
            }
            Ok(())
        },
    },
    Case {
        name: "savedone-without-stopping-is-not-allowed",
        covers: &[SAVE_DONE],
        run: |ctx| {
            let mut app = ctx.registered()?;
            ctx.expect(
                SAVE_DONE,
                &app.peer.call(0, "SaveDone")?,
                Status::NotAllowed,
            )?;
            // Not registered at all: another connection of a fresh app.
            let mut other = ctx.app()?;
            let n = other.peer.open()?;
            ctx.expect(
                SAVE_DONE,
                &other.peer.call(n, "SaveDone")?,
                Status::NotRegistered,
            )
        },
    },
    Case {
        name: "a-second-savedone-is-not-allowed",
        covers: &[SAVE_DONE],
        run: |ctx| {
            let mut app = ctx.registered()?;
            let answer = ctx.stopping(&mut app, 5000)?;
            ctx.expect(SAVE_DONE, &app.peer.call(0, "SaveDone")?, Status::Ok)?;
            ctx.settled(answer, Status::Saved)?;
            ctx.expect(
                SAVE_DONE,
                &app.peer.call(0, "SaveDone")?,
                Status::NotAllowed,
            )
        },
    },
    Case {
        name: "savedone-after-a-resume-is-not-allowed",
        covers: &[SAVE_DONE, BACKGROUND, RESUME],
        run: |ctx| {
            let mut app = ctx.registered()?;
            ctx.expect(NOTIFY, &ctx.fire(&app, "background", 0)?, Status::Ok)?;
            ctx.signal(&mut app, 0, "Background")?;
            ctx.expect(NOTIFY, &ctx.fire(&app, "resume", 50)?, Status::Ok)?;
            ctx.signal(&mut app, 0, "Resume 50")?;
            ctx.expect(
                SAVE_DONE,
                &app.peer.call(0, "SaveDone")?,
                Status::NotAllowed,
            )
        },
    },
    Case {
        name: "an-inactive-profile-may-not-register",
        covers: &[REGISTER],
        run: |ctx| {
            let mut app = ctx.app()?;
            let n = app.peer.open()?;
            ctx.switch(OTHER_PROFILE)?;
            ctx.expect(REGISTER, &app.peer.call(n, "Register")?, Status::NotAllowed)?;
            ctx.switch(PROFILE)?;
            ctx.expect(REGISTER, &app.peer.call(n, "Register")?, Status::Ok)
        },
    },
    Case {
        name: "an-inactive-profile-may-still-answer-its-stopping",
        covers: &[SAVE_DONE, STOPPING],
        run: |ctx| {
            let mut app = ctx.registered()?;
            let answer = ctx.stopping(&mut app, 5000)?;
            ctx.switch(OTHER_PROFILE)?;
            ctx.expect(SAVE_DONE, &app.peer.call(0, "SaveDone")?, Status::Ok)?;
            ctx.settled(answer, Status::Saved)
        },
    },
    Case {
        name: "the-capability-turned-off-during-the-run",
        covers: &[REGISTER, SAVE_DONE, STOPPING],
        run: |ctx| {
            let mut app = ctx.registered()?;
            let answer = ctx.stopping(&mut app, 5000)?;
            ctx.set_permission(&app, false)?;
            let result = (|| {
                ctx.settled(answer, Status::NotRegistered)?;
                ctx.expect(REGISTER, &app.peer.call(0, "Register")?, Status::NotAllowed)?;
                ctx.expect(
                    SAVE_DONE,
                    &app.peer.call(0, "SaveDone")?,
                    Status::NotAllowed,
                )
            })();
            ctx.set_permission(&app, true)?;
            result?;
            ctx.expect(REGISTER, &app.peer.call(0, "Register")?, Status::Ok)
        },
    },
    Case {
        name: "clear-permission-gives-the-default-back",
        covers: &[REGISTER],
        run: |ctx| {
            let mut app = ctx.app()?;
            let n = app.peer.open()?;
            ctx.set_permission(&app, false)?;
            ctx.expect(REGISTER, &app.peer.call(n, "Register")?, Status::NotAllowed)?;
            ctx.expect(CLEAR, &ctx.clear_key(&app, KEY)?, Status::Ok)?;
            if !ctx.choices_of(&app)?.is_empty() {
                return Err("a cleared key is still listed".into());
            }
            // Unset is the family's default: "allow" for lifecycle.
            ctx.expect(REGISTER, &app.peer.call(n, "Register")?, Status::Ok)?;
            ctx.expect(CLEAR, &ctx.clear_key(&app, KEY)?, Status::Ok)
        },
    },
    Case {
        name: "the-rom-families-ask-while-unset",
        covers: &[],
        run: |ctx| {
            let (status, caps) = ctx.listed::<(String, String, bool)>("ListCapabilities", &())?;
            ctx.expect(
                "org.ruyaos.Platform1.Manage.ListCapabilities",
                &status,
                Status::Ok,
            )?;
            let s = |k: &str, d: &str, a: bool| (k.to_owned(), d.to_owned(), a);
            let want = vec![
                s(KEY, "allow", false),
                s("rom.<sha1>", "ask", false),
                s("roms.<system>", "ask", false),
                s("roms.all", "ask", false),
                s("roms.manage", "allow", true),
                s("saves.manage", "allow", false),
            ];
            if caps != want {
                return Err(format!("ListCapabilities: {caps:?}, expected {want:?}"));
            }
            let app = ctx.app()?;
            let rom = format!("rom.{}", "ab".repeat(20));
            for key in [rom.as_str(), "roms.snes", "roms.all"] {
                ctx.expect(SET, &ctx.set_key(&app, key, true)?, Status::Ok)?;
                ctx.expect(CLEAR, &ctx.clear_key(&app, key)?, Status::Ok)?;
            }
            if !ctx.choices_of(&app)?.is_empty() {
                return Err("cleared keys are still listed".into());
            }
            for bad in ["bios.psx", "roms.ALL", "rom.AB", "roms."] {
                ctx.expect(SET, &ctx.set_key(&app, bad, true)?, Status::InvalidArgument)?;
            }
            Ok(())
        },
    },
    Case {
        name: "roms-manage-needs-an-admin",
        covers: &[],
        run: |ctx| {
            // The shell (the mock's Manage) sets it only while an admin is signed in: with the
            // standard profile active it is refused and nothing is written.
            let app = ctx.app()?;
            ctx.switch(OTHER_PROFILE)?;
            ctx.expect(
                SET,
                &ctx.set_key(&app, "roms.manage", true)?,
                Status::NotAllowed,
            )?;
            ctx.expect(
                CLEAR,
                &ctx.clear_key(&app, "roms.manage")?,
                Status::NotAllowed,
            )?;
            if !ctx.choices_of(&app)?.is_empty() {
                return Err("a refused roms.manage was written".into());
            }
            // With the admin signed in it is set and cleared.
            ctx.switch(PROFILE)?;
            ctx.expect(SET, &ctx.set_key(&app, "roms.manage", false)?, Status::Ok)?;
            ctx.expect(CLEAR, &ctx.clear_key(&app, "roms.manage")?, Status::Ok)?;
            if ctx.choices_of(&app)?.is_empty() {
                Ok(())
            } else {
                Err("a cleared roms.manage is still listed".into())
            }
        },
    },
    Case {
        name: "delete-artwork-needs-an-admin",
        covers: &[DELETE_ARTWORK, MANAGE_OPEN_ART],
        run: |ctx| {
            // RUY-1834: the standard profile's manager is admitted (it reads the art) and may not
            // remove the box art; nothing was removed.
            let mut m = ctx.launched_manager()?;
            let cover: &[(&str, &[u8])] = &[(ONE, ONE_COVER.as_bytes())];
            ctx.as_standard(|| {
                ctx.roms(
                    &mut m,
                    "delete-artwork 0",
                    DELETE_ARTWORK,
                    Status::NotAllowed,
                )?;
                ctx.covers(&mut m, MANAGE_ART, &[ONE], cover).map(drop)
            })?;
            ctx.covers(&mut m, MANAGE_ART, &[ONE], cover).map(drop)
        },
    },
    Case {
        name: "an-ended-instance-is-forgotten",
        covers: &[REGISTER],
        run: |ctx| {
            let app = ctx.registered()?;
            ctx.expect(NOTIFY, &ctx.fire(&app, "ended", 0)?, Status::Ok)?;
            // The mock's Fire now names the app's next run (a new instance, never registered), so
            // the ended registration is asked for by its own scope (`App.scope`, the first run's):
            // forgotten, and a second end of it changes nothing.
            let ended = |event: &str| ctx.notify(PROFILE, &app.scope, event, 0);
            ctx.expect(NOTIFY, &ended("background")?, Status::NotRegistered)?;
            ctx.expect(NOTIFY, &ended("ended")?, Status::Ok)?;
            // The next run is another instance: it holds no registration either.
            ctx.expect(
                NOTIFY,
                &ctx.fire(&app, "background", 0)?,
                Status::NotRegistered,
            )
        },
    },
    Case {
        name: "the-registration-ends-with-its-connection",
        covers: &[REGISTER],
        run: |ctx| {
            let mut app = ctx.registered()?;
            app.peer.close(0)?;
            // The service learns of the closed connection from NameOwnerChanged, which it
            // handles beside this call: wait for that state, as long as the runner's patience.
            let until = Instant::now() + PATIENCE;
            loop {
                let got = ctx.fire(&app, "background", 0)?;
                if got != Status::Ok.as_str() || Instant::now() >= until {
                    return ctx.expect(NOTIFY, &got, Status::NotRegistered);
                }
                std::thread::sleep(Duration::from_millis(50));
            }
        },
    },
    Case {
        name: "no-signal-reaches-another-app-or-profile",
        covers: &[BACKGROUND, RESUME, STOPPING],
        run: |ctx| {
            let mut a = ctx.registered()?;
            let mut b = ctx.registered()?;
            // A's Background and Stopping; B's first signal is its own Resume (the fence).
            ctx.expect(NOTIFY, &ctx.fire(&a, "background", 0)?, Status::Ok)?;
            ctx.signal(&mut a, 0, "Background")?;
            let answer = ctx.stopping(&mut a, 300)?;
            ctx.settled(answer, Status::Timeout)?;
            ctx.expect(NOTIFY, &ctx.fire(&b, "resume", 7)?, Status::Ok)?;
            ctx.signal(&mut b, 0, "Resume 7")?;
            // The same scope in another profile is another instance: not A's.
            let got = ctx.notify(OTHER_PROFILE, &a.scope, "background", 0)?;
            ctx.expect(NOTIFY, &got, Status::NotRegistered)?;
            ctx.expect(NOTIFY, &ctx.fire(&a, "resume", 8)?, Status::Ok)?;
            ctx.signal(&mut a, 0, "Resume 8")
        },
    },
    // ---- the ROM door (RUY-1357; the abuse cases and the scenario's entries are RUY-1307) ----
    Case {
        name: "a-picked-rom-is-granted-once-and-opens-as-one-set",
        covers: &[REQUEST, RESPONSE, LIST_ROMS, OPEN_ROM],
        run: |ctx| {
            let mut app = ctx.launched()?;
            // Before any grant nothing is listed or opened, whether the entry exists or not.
            ctx.roms(&mut app, "list 0 psx", LIST_ROMS, Status::NotAllowed)?;
            let open = format!("open-rom 0 {SET3}");
            ctx.roms(&mut app, &open, OPEN_ROM, Status::NotAllowed)?;
            let held = ctx.roms(&mut app, "list 0 held", LIST_ROMS, Status::Ok)?;
            if held != "-" {
                return Err(format!("held before a grant: {held}"));
            }
            let pick = format!(r#"{{"system":"{SET3_SYSTEM}"}}"#);
            let request = ctx.request(&mut app, "pick", &pick)?;
            let card = (request.clone(), app.app_id.clone(), "pick".to_owned());
            if !ctx.waiting()?.contains(&card) {
                return Err("the request does not wait for the player".into());
            }
            ctx.answer(&request, "once", &[SET3], Status::Ok)?;
            ctx.response(&mut app, &request, Status::Ok, &[SET3])?;
            let held = ctx.roms(&mut app, "list 0 held", LIST_ROMS, Status::Ok)?;
            if held != SET3 {
                return Err(format!("ListRoms held: {held}"));
            }
            // The record says how many discs the set is (RUY-1590): the scenario's 2.
            let discs = ctx.roms(&mut app, "discs 0 held", LIST_ROMS, Status::Ok)?;
            let want = format!("{SET3}:{}", rom(SET3)?.discs);
            if discs != want {
                return Err(format!("ListRoms held discs: {discs}, expected {want}"));
            }
            // Each record carries its box art's token, "" for none (RUY-1796).
            let art = ctx.roms(&mut app, "art-token 0 held", LIST_ROMS, Status::Ok)?;
            art_tokens_valid("ListRoms held", &art, &[SET3])?;
            // A set opens whole: every member, in the entry's order, each a regular file opened
            // read-only that does not reopen for writing, with the scenario's bytes.
            ctx.opens_whole(&mut app, SET3)
        },
    },
    Case {
        name: "a-headered-rom-is-granted-by-its-dumps-hash",
        covers: &[REQUEST, RESPONSE, LIST_ROMS, OPEN_ROM],
        run: |ctx| {
            // ADR-048 A23: the record hash is of the bytes after the copier header, which `header`
            // counts; the fd is the whole file.
            let mut app = ctx.launched()?;
            let dump = sha1_hex(HEADERED_DUMP.0.repeat(HEADERED_DUMP.1).as_bytes());
            let hash = format!(r#"{{"system":"snes","sha1s":["{dump}"]}}"#);
            ctx.granted(&mut app, "hash", &hash, "once", &[HEADERED])?;
            let header = ctx.roms(&mut app, "header 0 held", LIST_ROMS, Status::Ok)?;
            let want = format!("{HEADERED}:{}", HEADERED_HEADER.1);
            if header != want {
                return Err(format!("ListRoms held header: {header}, expected {want}"));
            }
            ctx.opens_whole(&mut app, HEADERED)?;
            // The whole file's SHA-1 does not name it: the player cannot answer with that entry.
            let mut other = ctx.launched()?;
            let whole = [HEADERED_HEADER, HEADERED_DUMP].map(|(letter, n)| letter.repeat(n));
            let whole = sha1_hex(whole.concat().as_bytes());
            let hash = format!(r#"{{"system":"snes","sha1s":["{whole}"]}}"#);
            let request = ctx.request(&mut other, "hash", &hash)?;
            ctx.answer(&request, "once", &[HEADERED], Status::InvalidArgument)?;
            ctx.answer(&request, "cancel", &[], Status::Ok)?;
            ctx.response(&mut other, &request, Status::Cancelled, &[])?;
            // A file without one says 0.
            let mut nes = ctx.launched()?;
            ctx.granted(&mut nes, "pick", r#"{"system":"nes"}"#, "once", &[ONE])?;
            let header = ctx.roms(&mut nes, "header 0 held", LIST_ROMS, Status::Ok)?;
            if header != format!("{ONE}:0") {
                return Err(format!("ListRoms held header: {header}, expected {ONE}:0"));
            }
            Ok(())
        },
    },
    // ---- the launch record (RUY-1455, ADR-048 A15.4) ----
    Case {
        name: "a-late-launch-record-is-held-and-told-to-its-instance-only",
        covers: &[HELD, LIST_ROMS],
        run: |ctx| {
            let mut app = ctx.app()?;
            app.peer.open()?;
            // Abuse case: an instance the console did not start holds nothing and hears nothing.
            // It is registered, so its own Background is the fence after the launch below.
            let mut stranger = ctx.registered()?;
            for a in [&mut app, &mut stranger] {
                let held = ctx.roms(a, "list 0 held", LIST_ROMS, Status::Ok)?;
                if held != "-" {
                    return Err(format!("{} holds {held} before a launch", a.name));
                }
            }
            // The record comes after the app's first call: it binds at once and the app is told.
            ctx.launch(&app, SET3, Status::Ok)?;
            ctx.signal(&mut app, 0, "HeldChanged")?;
            let held = ctx.roms(&mut app, "list 0 held", LIST_ROMS, Status::Ok)?;
            if held != SET3 {
                return Err(format!("ListRoms held after the launch: {held}"));
            }
            ctx.opens_whole(&mut app, SET3)?;
            // A second record for the same instance is refused: the ROM is never swapped.
            ctx.launch(&app, ONE, Status::InvalidArgument)?;
            let open = format!("open-rom 0 {ONE}");
            ctx.roms(&mut app, &open, OPEN_ROM, Status::NotAllowed)?;
            ctx.expect(NOTIFY, &ctx.fire(&stranger, "background", 0)?, Status::Ok)?;
            ctx.signal(&mut stranger, 0, "Background")?;
            let held = ctx.roms(&mut stranger, "list 0 held", LIST_ROMS, Status::Ok)?;
            if held != "-" {
                return Err(format!(
                    "the instance the console did not start holds {held}"
                ));
            }
            // A record before the first call binds at that call: held at once, nothing to tell.
            let mut early = ctx.app()?;
            ctx.launch(&early, ONE, Status::Ok)?;
            early.peer.open()?;
            let held = ctx.roms(&mut early, "list 0 held", LIST_ROMS, Status::Ok)?;
            if held != ONE {
                return Err(format!(
                    "ListRoms held of a record before the first call: {held}"
                ));
            }
            Ok(())
        },
    },
    Case {
        name: "a-request-before-the-launch-record-waits-for-it",
        covers: &[REQUEST, RESPONSE, HELD],
        run: |ctx| {
            // ADR-048 A24: the player started the app with a ROM, and the app asks before the
            // record came: the player sees nothing, and the record answers with that ROM.
            let (mut app, hash, request) = ctx.asked_early()?;
            if ctx.waiting()?.iter().any(|w| w.0 == request) {
                return Err("a request without a launch record was shown to the player".into());
            }
            // It is the instance's one open request.
            let again = format!("request 0 hash {hash}");
            ctx.roms(&mut app, &again, REQUEST, Status::Busy)?;
            ctx.launch(&app, ONE, Status::Ok)?;
            let granted = format!("RomAccessResponse {request} ok {ONE}");
            ctx.signals_are(&mut app, 0, &["HeldChanged".to_owned(), granted])?;
            // Started without a ROM: the record shows the request to the player at once.
            let (mut page, _, request) = ctx.asked_early()?;
            ctx.launch(&page, "", Status::Ok)?;
            ctx.answer(&request, "once", &[ONE], Status::Ok)?;
            ctx.response(&mut page, &request, Status::Ok, &[ONE])
        },
    },
    Case {
        name: "an-allowed-hash-gets-the-rom-the-player-started",
        covers: &[REQUEST, RESPONSE, HELD, LIST_ROMS],
        run: |ctx| {
            // ADR-048 A32: the app takes two dumps, the player allowed both for good and started the
            // second: that one is the whole answer, asked before the record or after it.
            let sha1s = [primary_sha1(SET3)?, primary_sha1(BIG)?];
            let hash = format!(
                r#"{{"system":"{SET3_SYSTEM}","sha1s":["{}","{}"]}}"#,
                sha1s[0], sha1s[1]
            );
            for (early, rom, want) in [
                (true, BIG, &[BIG][..]),
                (false, BIG, &[BIG]),
                (true, "", &[SET3, BIG]),
                (false, "", &[SET3, BIG]),
            ] {
                let mut app = ctx.app()?;
                for sha1 in &sha1s {
                    let set = ctx.set_key(&app, &format!("rom.{sha1}"), true)?;
                    ctx.expect(SET, &set, Status::Ok)?;
                }
                if early {
                    app.peer.open()?;
                    let request = ctx.request(&mut app, "hash", &hash)?;
                    let none = ctx.roms(&mut app, "list 0 held", LIST_ROMS, Status::Ok)?;
                    if none != "-" {
                        return Err(format!("held before the launch record came: {none}"));
                    }
                    ctx.launch(&app, rom, Status::Ok)?;
                    let answer = format!("RomAccessResponse {request} ok {}", want.join("|"));
                    let told = (!rom.is_empty()).then(|| "HeldChanged".to_owned());
                    let signals: Vec<String> = told.into_iter().chain([answer]).collect();
                    ctx.signals_are(&mut app, 0, &signals)?;
                } else {
                    ctx.launch(&app, rom, Status::Ok)?;
                    app.peer.open()?;
                    let request = ctx.request(&mut app, "hash", &hash)?;
                    ctx.response(&mut app, &request, Status::Ok, want)?;
                }
                let mut held: Vec<String> = ctx
                    .roms(&mut app, "list 0 held", LIST_ROMS, Status::Ok)?
                    .split('|')
                    .map(str::to_owned)
                    .collect();
                held.sort();
                if held != want {
                    return Err(format!(
                        "started with {rom:?}, early {early}: held {held:?}, expected {want:?}"
                    ));
                }
            }
            Ok(())
        },
    },
    Case {
        name: "one-allowed-dump-of-several-is-enough",
        covers: &[REQUEST, RESPONSE, LIST_ROMS, OPEN_ROM],
        run: |ctx| {
            // ADR-048 A39: the app names several dumps. Always for one of them answers its next
            // request without the player, with that one only.
            let (allowed, unset) = (primary_sha1(SET3)?, primary_sha1(BIG)?);
            let absent = "ab".repeat(20);
            let dumps =
                |a: &str, b: &str| format!(r#"{{"system":"{SET3_SYSTEM}","sha1s":["{a}","{b}"]}}"#);
            // The other dump: one the player has no copy of, then one they have and never allowed.
            for other in [&absent, &unset] {
                let hash = dumps(other, &allowed);
                let mut app = ctx.launched()?;
                ctx.granted(&mut app, "hash", &hash, "always", &[SET3])?;
                let request = ctx.request(&mut app, "hash", &hash)?;
                ctx.response(&mut app, &request, Status::Ok, &[SET3])?;
                let held = ctx.roms(&mut app, "list 0 held", LIST_ROMS, Status::Ok)?;
                if held != SET3 {
                    return Err(format!("ListRoms held: {held}, expected {SET3}"));
                }
                let open = format!("open-rom 0 {BIG}");
                ctx.roms(&mut app, &open, OPEN_ROM, Status::NotAllowed)?;
                // A no for the other dump is about that one only: the allowed copy still comes.
                let set = ctx.set_key(&app, &format!("rom.{other}"), false)?;
                ctx.expect(SET, &set, Status::Ok)?;
                let request = ctx.request(&mut app, "hash", &hash)?;
                ctx.response(&mut app, &request, Status::Ok, &[SET3])?;
                // With its allow gone nothing is allowed and one is refused: no card.
                let clear = ctx.clear_key(&app, &format!("rom.{allowed}"))?;
                ctx.expect(CLEAR, &clear, Status::Ok)?;
                let request = ctx.request(&mut app, "hash", &hash)?;
                ctx.response(&mut app, &request, Status::Cancelled, &[])?;
            }
            // The allowed dump is not in the collection, the unset one is: the player is asked.
            let mut app = ctx.launched()?;
            let set = ctx.set_key(&app, &format!("rom.{absent}"), true)?;
            ctx.expect(SET, &set, Status::Ok)?;
            let request = ctx.request(&mut app, "hash", &dumps(&absent, &unset))?;
            ctx.shown(&request)?;
            ctx.answer(&request, "once", &[BIG], Status::Ok)?;
            ctx.response(&mut app, &request, Status::Ok, &[BIG])
        },
    },
    Case {
        name: "a-refusal-is-about-the-copy-and-tells-nothing-else",
        covers: &[REQUEST, RESPONSE, OPEN_ROM],
        run: |ctx| {
            // ADR-048 A39: two dumps named, one in the collection, Don't allow.
            let (copy, absent) = (primary_sha1(SET3)?, "ab".repeat(20));
            let ask = |sha1s: &[&str]| {
                format!(
                    r#"{{"system":"{SET3_SYSTEM}","sha1s":["{}"]}}"#,
                    sha1s.join(r#"",""#)
                )
            };
            let both = ask(&[&copy, &absent]);
            let key = format!("rom.{copy}");
            let mut app = ctx.launched()?;
            let request = ctx.request(&mut app, "hash", &both)?;
            ctx.answer(&request, "deny", &[], Status::Ok)?;
            ctx.response(&mut app, &request, Status::Cancelled, &[])?;
            // The player sees one choice, for the copy they were asked about.
            let choices = ctx.choices_of(&app)?;
            if choices != [(key.clone(), false)] {
                return Err(format!(
                    "a refusal stored {choices:?}, expected {key} alone"
                ));
            }
            // Each dump alone ends as both do, with no card: nothing says which one is there.
            for args in [&both, &ask(&[&copy]), &ask(&[&absent])] {
                let request = ctx.request(&mut app, "hash", args)?;
                ctx.response(&mut app, &request, Status::Cancelled, &[])?;
            }
            // That one choice changed: Always gives the copy, Ask each time brings the card.
            ctx.expect(SET, &ctx.set_key(&app, &key, true)?, Status::Ok)?;
            let request = ctx.request(&mut app, "hash", &both)?;
            ctx.response(&mut app, &request, Status::Ok, &[SET3])?;
            ctx.expect(CLEAR, &ctx.clear_key(&app, &key)?, Status::Ok)?;
            let open = format!("open-rom 0 {SET3}");
            ctx.roms(&mut app, &open, OPEN_ROM, Status::NotAllowed)?;
            let request = ctx.request(&mut app, "hash", &both)?;
            ctx.answer(&request, "once", &[SET3], Status::Ok)?;
            ctx.response(&mut app, &request, Status::Ok, &[SET3])
        },
    },
    Case {
        name: "a-library-request-never-waits-for-the-launch-record",
        covers: &[REQUEST, RESPONSE],
        run: |ctx| {
            // ADR-048 A24 point 6: no launch record came, and `system` and `all` are the player's to
            // answer at once: a launch ROM never stands in for a library key.
            for (scope, args) in [("system", r#"{"system":"nes"}"#), ("all", "{}")] {
                let mut app = ctx.app()?;
                app.peer.open()?;
                let request = ctx.request(&mut app, scope, args)?;
                if !ctx.waiting()?.iter().any(|w| w.0 == request) {
                    return Err(format!("the {scope} request is not shown to the player"));
                }
                ctx.answer(&request, "once", &[], Status::Ok)?;
                ctx.response(&mut app, &request, Status::Ok, &[])?;
            }
            Ok(())
        },
    },
    Case {
        name: "a-launch-rom-that-does-not-match-shows-the-card",
        covers: &[REQUEST, RESPONSE, HELD],
        run: |ctx| {
            // ADR-048 A24: the record's ROM is not one the waiting request names: the card.
            let (mut app, _, request) = ctx.asked_early()?;
            ctx.launch(&app, SET3, Status::Ok)?;
            ctx.signal(&mut app, 0, "HeldChanged")?;
            ctx.answer(&request, "once", &[ONE], Status::Ok)?;
            ctx.response(&mut app, &request, Status::Ok, &[ONE])
        },
    },
    Case {
        name: "grant-launch-replies-before-its-lookup-ends",
        covers: &[REQUEST, RESPONSE, HELD],
        run: |ctx| {
            // The service's own GrantLaunch, with a collection that takes 2 s to list: after the
            // reply the request is still open (`busy`), so the reply did not wait for the lookup.
            let (mut app, hash, request) = ctx.asked_early()?;
            ctx.stalled(2000, || {
                let record = (PROFILE, app.app_id.as_str(), app.scope.as_str(), ONE);
                let got = ctx.call(BUS_NAME, OBJECT_PATH, MANAGE, "GrantLaunch", &record)?;
                ctx.expect(GRANT, &got, Status::Ok)?;
                let again = format!("request 0 hash {hash}");
                ctx.roms(&mut app, &again, REQUEST, Status::Busy)?;
                ctx.signal(&mut app, 0, "HeldChanged")?;
                ctx.response(&mut app, &request, Status::Ok, &[ONE])
            })
        },
    },
    // ---- the launch record's end (RUY-1630, ADR-048 A15 amendment e) ----
    Case {
        name: "the-launch-end-takes-the-launch-rom-only",
        covers: &[HELD, LIST_ROMS, OPEN_ROM, OPEN_ART],
        run: |ctx| {
            // The launch ROM goes with the launch's end, and the app is told; its registration
            // stays (only NotifyLifecycle "ended" ends it), and a second end changes nothing.
            let mut app = ctx.registered()?;
            ctx.launch(&app, ONE, Status::Ok)?;
            ctx.signal(&mut app, 0, "HeldChanged")?;
            ctx.end_launch(&app)?;
            ctx.signal(&mut app, 0, "HeldChanged")?;
            let held = ctx.roms(&mut app, "list 0 held", LIST_ROMS, Status::Ok)?;
            if held != "-" {
                return Err(format!("ListRoms held after the launch's end: {held}"));
            }
            let open = format!("open-rom 0 {ONE}");
            ctx.roms(&mut app, &open, OPEN_ROM, Status::NotAllowed)?;
            ctx.no_covers(&mut app, ART, &[ONE], Status::NotAllowed)?;
            ctx.end_launch(&app)?;
            ctx.expect(NOTIFY, &ctx.fire(&app, "background", 0)?, Status::Ok)?;
            // Still registered, and the second end sent nothing: Background is the next signal.
            ctx.signal(&mut app, 0, "Background")?;
            // The same id picked as well stays held after the launch's end, and nobody is told.
            let mut picked = ctx.registered()?;
            ctx.launch(&picked, SET3, Status::Ok)?;
            ctx.signal(&mut picked, 0, "HeldChanged")?;
            let pick = format!(r#"{{"system":"{SET3_SYSTEM}"}}"#);
            ctx.granted(&mut picked, "pick", &pick, "once", &[SET3])?;
            ctx.end_launch(&picked)?;
            let held = ctx.roms(&mut picked, "list 0 held", LIST_ROMS, Status::Ok)?;
            if held != SET3 {
                return Err(format!("ListRoms held of a picked launch ROM: {held}"));
            }
            ctx.opens_whole(&mut picked, SET3)?;
            ctx.expect(NOTIFY, &ctx.fire(&picked, "background", 0)?, Status::Ok)?;
            ctx.signal(&mut picked, 0, "Background")
        },
    },
    // ---- a restart of either service (RUY-1640, ADR-048 A15 amendment k) ----
    Case {
        name: "the-same-launch-record-again-is-ok-and-a-late-one-is-refused",
        // GrantLaunch is root-only (not public): the case drives it through the mock's Launch.
        covers: &[HELD, LIST_ROMS],
        run: |ctx| {
            // The re-grant after a restart: the same record answers ok and tells nobody; a
            // different one is refused and the live record stays.
            let mut app = ctx.registered()?;
            ctx.launch(&app, ONE, Status::Ok)?;
            ctx.signal(&mut app, 0, "HeldChanged")?;
            ctx.launch(&app, ONE, Status::Ok)?;
            ctx.launch(&app, SET3, Status::InvalidArgument)?;
            let held = ctx.roms(&mut app, "list 0 held", LIST_ROMS, Status::Ok)?;
            if held != ONE {
                return Err(format!("ListRoms held after the same record again: {held}"));
            }
            // Nothing was told: Background is the next signal.
            ctx.expect(NOTIFY, &ctx.fire(&app, "background", 0)?, Status::Ok)?;
            ctx.signal(&mut app, 0, "Background")?;
            // A grant that lands after its launch's end is refused and holds nothing.
            ctx.end_launch(&app)?;
            ctx.signal(&mut app, 0, "HeldChanged")?;
            ctx.launch(&app, ONE, Status::InvalidArgument)?;
            let held = ctx.roms(&mut app, "list 0 held", LIST_ROMS, Status::Ok)?;
            if held != "-" {
                return Err(format!("ListRoms held after a late grant: {held}"));
            }
            Ok(())
        },
    },
    Case {
        name: "an-app-cancels-its-own-request-only",
        covers: &[REQUEST, CANCEL, RESPONSE],
        run: |ctx| {
            let mut app = ctx.app()?;
            app.peer.open()?;
            let request = ctx.request(&mut app, "all", "{}")?;
            ctx.roms(&mut app, "request 0 all {}", REQUEST, Status::Busy)?;
            let unknown = format!("cancel 0 {}", "0".repeat(32));
            ctx.roms(&mut app, &unknown, CANCEL, Status::NotAllowed)?;
            let cancel = format!("cancel 0 {request}");
            ctx.roms(&mut app, &cancel, CANCEL, Status::Ok)?;
            ctx.response(&mut app, &request, Status::Cancelled, &[])?;
            ctx.roms(&mut app, &cancel, CANCEL, Status::NotAllowed)?;
            if ctx.waiting()?.iter().any(|w| w.0 == request) {
                return Err("a cancelled request still waits for the player".into());
            }
            // Another app's id is "not-allowed", exactly as an unknown one.
            let second = ctx.request(&mut app, "all", "{}")?;
            let mut other = ctx.app()?;
            other.peer.open()?;
            let foreign = format!("cancel 0 {second}");
            ctx.roms(&mut other, &foreign, CANCEL, Status::NotAllowed)?;
            ctx.roms(&mut app, &foreign, CANCEL, Status::Ok)?;
            ctx.response(&mut app, &second, Status::Cancelled, &[])
        },
    },
    Case {
        name: "a-profile-switch-ends-the-request-and-counts-no-refusal",
        covers: &[REQUEST, RESPONSE],
        run: |ctx| {
            // RUY-1720: another profile signing in freezes the app; its open request ends
            // cancelled, an end the console gives itself, which never counts toward the three
            // refusals: four switches later the player is still asked.
            let mut app = ctx.app()?;
            app.peer.open()?;
            for _ in 0..4 {
                let request = ctx.request(&mut app, "all", "{}")?;
                ctx.switch(OTHER_PROFILE)?;
                let ended = ctx.response(&mut app, &request, Status::Cancelled, &[]);
                ctx.switch(PROFILE)?;
                ended?;
                if ctx.waiting()?.iter().any(|w| w.0 == request) {
                    return Err("a request of the profile that left is still listed".into());
                }
            }
            let request = ctx.request(&mut app, "all", "{}")?;
            let asked = ctx.waiting()?.iter().any(|w| w.0 == request);
            ctx.roms(&mut app, &format!("cancel 0 {request}"), CANCEL, Status::Ok)?;
            ctx.response(&mut app, &request, Status::Cancelled, &[])?;
            if asked {
                Ok(())
            } else {
                Err(
                    "after four switches the request was not asked: they counted as refusals"
                        .into(),
                )
            }
        },
    },
    Case {
        name: "a-request-and-own-cancel-loop-is-bounded-by-the-rate-not-the-refusals",
        covers: &[REQUEST, CANCEL],
        run: |ctx| {
            // Abuse case, a documented decision (RUY-1720): the app's own CancelRomAccess is no
            // refusal, so a loop of RequestRomAccess and CancelRomAccess never reaches the
            // three-refusal limit, and each round shows the player a card for a moment. What
            // bounds it is the caller rate (a burst, then 2 a second: "rate-limited") and one
            // request at a time ("busy"): at most one card, and a few a second at worst.
            let mut app = ctx.app()?;
            app.peer.open()?;
            let rounds = 3 * CALLER_RATE.capacity;
            for round in 1..=rounds {
                let got = app.peer.command("request 0 all {}")?;
                let (status, request) = got.split_once(' ').unwrap_or((&got, ""));
                if status == Status::RateLimited.as_str() {
                    // More than three rounds passed before the rate stopped the loop.
                    return if round > 4 {
                        Ok(())
                    } else {
                        Err(format!(
                            "rate-limited in round {round}, before three own cancels"
                        ))
                    };
                }
                ctx.expect(REQUEST, status, Status::Ok)
                    .map_err(|e| format!("round {round}: {e}"))?;
                let request =
                    request_id(request).map_err(|e| format!("RequestRomAccess gave {e}"))?;
                if !ctx.waiting()?.iter().any(|w| w.0 == request) {
                    return Err(format!(
                        "round {round}: the request was not asked: the own cancels counted as refusals"
                    ));
                }
                // The cancel may meet the limit itself: it is retried after a refill, so no
                // request is left open.
                let cancel = format!("cancel 0 {request}");
                let status_of = |got: String| got.split(' ').next().unwrap_or_default().to_owned();
                let mut got = status_of(app.peer.command(&cancel)?);
                for _ in 0..4 {
                    if got != Status::RateLimited.as_str() {
                        break;
                    }
                    std::thread::sleep(CALLER_RATE.refill);
                    got = status_of(app.peer.command(&cancel)?);
                }
                ctx.expect(CANCEL, &got, Status::Ok)
                    .map_err(|e| format!("round {round}: {e}"))?;
                ctx.response(&mut app, &request, Status::Cancelled, &[])?;
            }
            Err(format!(
                "{rounds} rounds of request and cancel were never rate-limited"
            ))
        },
    },
    // ---- the box art door (RUY-1798, ADR-048 A14, A33) ----
    Case {
        name: "open-rom-art-leaves-out-what-the-instance-may-not-see",
        covers: &[REQUEST, RESPONSE, OPEN_ART, OPEN_ROM],
        run: |ctx| {
            // Abuse case: without any grant an existing and a missing id are "not-allowed" and
            // GameData1 is not asked; with a grant that does not cover it, an entry with art, one
            // that needs a system, one without art and a missing id are left out alike, after the
            // same GameData1 calls.
            let mut none = ctx.app()?;
            none.peer.open()?;
            for id in [ONE, MISSING] {
                let calls =
                    ctx.calls_of(|| ctx.no_covers(&mut none, ART, &[id], Status::NotAllowed))?;
                if calls != 0 {
                    return Err(format!("{id}: {calls} GameData1 calls without any grant"));
                }
            }
            let mut psx = ctx.app()?;
            psx.peer.open()?;
            ctx.granted(&mut psx, "system", r#"{"system":"psx"}"#, "once", &[])?;
            let mut all = ctx.app()?;
            all.peer.open()?;
            ctx.granted(&mut all, "all", "{}", "once", &[])?;
            for (app, hidden) in [(&mut psx, [ONE, SET3]), (&mut all, [ADRIFT, SET3])] {
                let mut calls = Vec::new();
                for id in [hidden[0], hidden[1], MISSING] {
                    calls.push(ctx.calls_of(|| ctx.covers(app, ART, &[id], &[]).map(drop))?);
                }
                if calls.iter().any(|n| *n != calls[0]) {
                    return Err(format!(
                        "{}: GameData1 calls per answer {calls:?}: {hidden:?} and a missing id \
                         must cost the same",
                        app.name
                    ));
                }
            }
            // OpenRom alike: GameData1's OpenEntry serves no entry that needs a system.
            for id in [ADRIFT, MISSING] {
                ctx.roms(
                    &mut all,
                    &format!("open-rom 0 {id}"),
                    OPEN_ROM,
                    Status::NotAllowed,
                )?;
            }
            // Among them the granted entry with a cover: read-only, with the cover's bytes.
            let ids = [ADRIFT, MISSING, ONE, SET3];
            ctx.covers(&mut all, ART, &ids, &[(ONE, ONE_COVER.as_bytes())])
                .map(drop)
        },
    },
    Case {
        name: "open-rom-art-takes-1-to-32-ids-each-answered-once",
        covers: &[REQUEST, RESPONSE, OPEN_ART],
        run: |ctx| {
            // RUY-2140: no id, 33 (also of one entry) and a malformed one among good ones refuse
            // the whole call before GameData1 is asked; a repeated id is answered once.
            let mut app = ctx.app()?;
            app.peer.open()?;
            ctx.granted(&mut app, "all", "{}", "once", &[])?;
            for ids in [&[][..], &[ONE; 33], &[ONE, "x", PALE]] {
                let calls =
                    ctx.calls_of(|| ctx.no_covers(&mut app, ART, ids, Status::InvalidArgument))?;
                if calls != 0 {
                    return Err(format!("{} ids: {calls} GameData1 calls", ids.len()));
                }
            }
            ctx.covers(&mut app, ART, &[ONE; 32], &[(ONE, ONE_COVER.as_bytes())])
                .map(drop)
        },
    },
    Case {
        name: "a-second-art-call-is-busy-and-open-rom-is-not",
        covers: &[REQUEST, RESPONSE, OPEN_ART, OPEN_ROM],
        run: |ctx| {
            // RUY-2140: one art call in flight per instance, whichever connection asks; its OpenRom
            // has a place of its own. Afterwards the place is free again.
            let mut app = ctx.app()?;
            app.peer.open()?;
            app.peer.open()?;
            ctx.granted(&mut app, "all", "{}", "once", &[])?;
            ctx.stalled(500, || {
                let both = format!("art-both 0 1 {ONE} {SET3}");
                let others = ctx.roms(&mut app, &both, OPEN_ART, Status::Ok)?;
                if others == "busy|ok" {
                    Ok(())
                } else {
                    Err(format!(
                        "beside an art call, a second and an OpenRom answered {others}, \
                         expected busy|ok"
                    ))
                }
            })?;
            ctx.covers(&mut app, ART, &[ONE], &[(ONE, ONE_COVER.as_bytes())])
                .map(drop)
        },
    },
    Case {
        name: "open-rom-art-of-a-held-entry-follows-its-cover",
        covers: &[REQUEST, RESPONSE, LIST_ROMS, OPEN_ART, ENTRIES_CHANGED],
        run: |ctx| {
            // RUY-1798 with lead-95: a held entry without a cover is left out and lists `art`
            // ""; the token is stable between reads and changes only after the cover came
            // (GameData1's EntriesChanged `changed`, which a registered manager hears; Roms has no
            // signal: the app reads ListRoms again). Deleted since, the held id is left out.
            let mut app = ctx.launched()?;
            ctx.granted(&mut app, "pick", r#"{"system":"nes"}"#, "once", &[FADED])?;
            ctx.covers(&mut app, ART, &[FADED], &[])?;
            let before = ctx.art_token(&mut app, "held", FADED)?;
            if before != "-" {
                return Err(format!("{FADED} lists the art {before:?} before a cover"));
            }
            // ONE's token is the same on every read.
            let mut all = ctx.app()?;
            all.peer.open()?;
            ctx.granted(&mut all, "all", "{}", "once", &[])?;
            let first = ctx.art_token(&mut all, "all", ONE)?;
            let second = ctx.art_token(&mut all, "all", ONE)?;
            if first == "-" || first != second {
                return Err(format!("{ONE}'s token read {first:?}, then {second:?}"));
            }
            let mut m = ctx.registered_manager()?;
            ctx.deliver_cover(FADED)?;
            ctx.signal(&mut m, 0, &format!("EntriesChanged - - {FADED}"))?;
            let after = ctx.art_token(&mut app, "held", FADED)?;
            if after == "-" {
                return Err(format!("{FADED} lists no art after its cover came"));
            }
            // A newer cover with other bytes (RUY-1841): the fd kept on the old one still reads the
            // OLD bytes, a new OpenRomArt reads the NEW.
            // The app that still knows the old token gets the new one with the new bytes (RUY-2140).
            let cover = ruya_platform::mock::PLACEHOLDER_COVER;
            let kept = ctx.covers(&mut app, ART_KEPT, &[FADED], &[(FADED, cover)])?;
            if kept != [after.as_str()] {
                return Err(format!("{FADED} lists {after}, its cover came as {kept:?}"));
            }
            let cover = sha1_hex(cover);
            ctx.deliver_cover_of(FADED, FADED_NEWER_COVER)?;
            let reread = app.peer.command(&format!("read-kept 0 art:{FADED}"))?;
            if reread != format!("ok {cover}") {
                return Err(format!(
                    "the kept fd of {FADED}'s cover read {reread:?} after a newer cover, not its old bytes"
                ));
            }
            let newer = &[(FADED, FADED_NEWER_COVER.as_bytes())];
            let newer = ctx.covers(&mut app, ART, &[FADED], newer)?;
            let listed = ctx.art_token(&mut app, "held", FADED)?;
            if newer == kept || newer != [listed.as_str()] {
                return Err(format!(
                    "{FADED}'s newer cover came as {newer:?}, listed as {listed}, the old as {kept:?}"
                ));
            }
            if ctx.art_token(&mut all, "all", ONE)? != first {
                return Err(format!("{ONE}'s token changed without a cover"));
            }
            // ONE's fd, kept, still reads the cover it was opened on after a new one replaced it
            // (its old file removed): an fd stays valid until the app closes it.
            let one = sha1_hex(ONE_COVER.as_bytes());
            ctx.covers(&mut all, ART_KEPT, &[ONE], &[(ONE, ONE_COVER.as_bytes())])?;
            ctx.deliver_cover(ONE)?;
            let reread = all.peer.command(&format!("read-kept 0 art:{ONE}"))?;
            if reread != format!("ok {one}") {
                return Err(format!(
                    "the kept fd of {ONE}'s cover read {reread:?} after a new cover"
                ));
            }
            if ctx.art_token(&mut all, "all", ONE)? == first {
                return Err(format!("{ONE}'s token did not change with its new cover"));
            }
            // While its profile is not the active one, the holder gets no art.
            ctx.switch(OTHER_PROFILE)?;
            ctx.no_covers(&mut app, ART, &[FADED], Status::NotAllowed)?;
            ctx.switch(PROFILE)?;
            // Deleted since: left out for the instance that holds it.
            ctx.remove_entry(FADED)?;
            ctx.covers(&mut app, ART, &[FADED], &[]).map(drop)
        },
    },
    Case {
        name: "an-open-rom-art-flood-is-rate-limited",
        covers: &[OPEN_ART],
        run: |ctx| {
            // OpenRomArt counts in the caller's bucket like every call, however many ids it has;
            // the bounds of the fds in flight are the core's tests (`roms.rs`).
            let mut app = ctx.app()?;
            app.peer.open()?;
            for i in 1..=CALLER_RATE.capacity {
                ctx.no_covers(&mut app, ART, &[MISSING], Status::NotAllowed)
                    .map_err(|e| format!("call {i}: {e}"))?;
            }
            ctx.no_covers(&mut app, ART, &[MISSING], Status::RateLimited)
                .map_err(|e| format!("call {}: {e}", CALLER_RATE.capacity + 1))
        },
    },
    Case {
        name: "rom-request-reveals-nothing",
        covers: &[REQUEST, RESPONSE],
        run: |ctx| {
            // An owned and an absent SHA-1 with the key unset, and an owned one with a stored
            // no: each request opens alike, none ends with anything but "cancelled", and the door
            // asks the collection nothing (ADR-048 A11 point 1).
            let (mut owned, mut absent, mut denied) =
                (ctx.launched()?, ctx.launched()?, ctx.launched()?);
            let sha1 = primary_sha1(SET3)?;
            let no = ctx.set_key(&denied, &format!("rom.{sha1}"), false)?;
            ctx.expect(SET, &no, Status::Ok)?;
            let before = ctx.game_data_calls()?;
            let hash = |sha: &str| format!(r#"{{"system":"{SET3_SYSTEM}","sha1s":["{sha}"]}}"#);
            let r_owned = ctx.request(&mut owned, "hash", &hash(&sha1))?;
            let r_absent = ctx.request(&mut absent, "hash", &hash(&"ab".repeat(20)))?;
            let r_denied = ctx.request(&mut denied, "hash", &hash(&sha1))?;
            ctx.response(&mut denied, &r_denied, Status::Cancelled, &[])?;
            let waiting = ctx.waiting()?;
            for (r, a) in [(&r_owned, &owned), (&r_absent, &absent)] {
                if !waiting.contains(&(r.clone(), a.app_id.clone(), "hash".to_owned())) {
                    return Err(format!("{} does not wait for the player", a.name));
                }
            }
            if waiting.iter().any(|w| w.0 == r_denied) {
                return Err("a stored no was shown to the player".into());
            }
            for r in [&r_owned, &r_absent] {
                ctx.answer(r, "cancel", &[], Status::Ok)?;
            }
            ctx.response(&mut owned, &r_owned, Status::Cancelled, &[])?;
            ctx.response(&mut absent, &r_absent, Status::Cancelled, &[])?;
            let after = ctx.game_data_calls()?;
            if after != before {
                return Err(format!(
                    "{} GameData1 call(s): these answers must need none",
                    after - before
                ));
            }
            Ok(())
        },
    },
    Case {
        name: "an-oversized-request-argument-is-invalid",
        covers: &[REQUEST],
        run: |ctx| {
            // RUY-1369: a string array, a text or a key far past the adapter's limits is refused
            // before it is copied; none of them opens a request, and the door answers the next.
            let mut app = ctx.app()?;
            app.peer.open()?;
            let oversized = oversized_requests();
            // The app's calls: these, then a request and its cancel. The bucket holds a burst.
            let calls = oversized.len() + 2;
            if calls > CALLER_RATE.capacity as usize {
                return Err(format!(
                    "the case makes {calls} calls, a burst is {}",
                    CALLER_RATE.capacity
                ));
            }
            for (scope, args) in &oversized {
                let command = format!("request 0 {scope} {args}");
                ctx.roms(&mut app, &command, REQUEST, Status::InvalidArgument)?;
            }
            // None of them opened anything and the door still answers: the next request is `ok`,
            // not busy.
            let request = ctx.request(&mut app, "all", "{}")?;
            ctx.roms(&mut app, &format!("cancel 0 {request}"), CANCEL, Status::Ok)?;
            ctx.response(&mut app, &request, Status::Cancelled, &[])
        },
    },
    // ---- the scenario's entries and the abuse cases (RUY-1307) ----
    Case {
        name: "the-largest-set-arrives-in-one-reply",
        covers: &[REQUEST, RESPONSE, OPEN_ROM],
        run: |ctx| {
            // 128 members (ADR-048 A10 point 3): one OpenRom reply carries every fd, in order.
            let mut app = ctx.launched()?;
            let pick = r#"{"system":"psx"}"#;
            ctx.granted(&mut app, "pick", pick, "once", &[BIG])?;
            ctx.opens_whole(&mut app, BIG)
        },
    },
    Case {
        name: "a-set-over-max-fds-is-too-many-fds",
        covers: &[REQUEST, RESPONSE, OPEN_ROM],
        run: |ctx| {
            // ADR-048 A34: never a part of the set, and the call's place is free again after it;
            // without a grant the size is not told, and 0 is no number of fds.
            let mut app = ctx.launched()?;
            let open = |max: u32| format!("open-rom 0 {BIG} {max}");
            ctx.roms(&mut app, &open(16), OPEN_ROM, Status::NotAllowed)?;
            let pick = r#"{"system":"psx"}"#;
            ctx.granted(&mut app, "pick", pick, "once", &[BIG])?;
            for max in [16, 127] {
                let names = ctx.roms(&mut app, &open(max), OPEN_ROM, Status::TooManyFds)?;
                if names != "-" {
                    return Err(format!(
                        "OpenRom with max_fds {max} gave the members {names}"
                    ));
                }
            }
            ctx.roms(&mut app, &open(0), OPEN_ROM, Status::InvalidArgument)?;
            ctx.opens_whole(&mut app, BIG)
        },
    },
    Case {
        name: "an-ungranted-and-a-missing-id-answer-alike",
        covers: &[REQUEST, RESPONSE, OPEN_ROM, LIST_ROMS],
        run: |ctx| {
            // Without any grant, and with a grant of another system this time: an entry that
            // exists and one that does not answer the same, after the same GameData1 calls (none
            // without a grant; with one, the one lookup of the entry's system). So for ListRoms of
            // a system the collection has and one it lacks.
            let mut none = ctx.app()?;
            let mut nes = ctx.app()?;
            none.peer.open()?;
            nes.peer.open()?;
            ctx.granted(&mut nes, "system", r#"{"system":"nes"}"#, "once", &[])?;
            for app in [&mut none, &mut nes] {
                let mut calls = Vec::new();
                for command in [
                    format!("open-rom 0 {SET3}"),
                    format!("open-rom 0 {MISSING}"),
                    "list 0 psx".to_owned(),
                    "list 0 snes".to_owned(),
                ] {
                    let element = if command.starts_with("list") {
                        LIST_ROMS
                    } else {
                        OPEN_ROM
                    };
                    calls.push(ctx.calls_of(|| {
                        ctx.roms(app, &command, element, Status::NotAllowed)
                            .map(|_| ())
                    })?);
                }
                if calls[0] != calls[1] || calls[2] != calls[3] {
                    return Err(format!(
                        "{}: GameData1 calls per answer {calls:?}: an existing and a missing \
                         id (system) must cost the same",
                        app.name
                    ));
                }
            }
            // not-found is only for an id the instance holds whose entry has gone.
            let mut held = ctx.launched()?;
            ctx.granted(&mut held, "pick", r#"{"system":"nes"}"#, "once", &[GONE])?;
            ctx.remove_entry(GONE)?;
            let open = format!("open-rom 0 {GONE}");
            ctx.roms(&mut held, &open, OPEN_ROM, Status::NotFound)?;
            ctx.roms(&mut nes, &open, OPEN_ROM, Status::NotAllowed)?;
            Ok(())
        },
    },
    Case {
        name: "a-withdrawn-grant-stops-opening-and-a-held-fd-still-reads",
        covers: &[REQUEST, RESPONSE, OPEN_ROM, LIST_ROMS],
        run: |ctx| {
            // ADR-048 A4: a withdrawn grant stops new OpenRom calls; the fds handed out stay.
            let mut app = ctx.launched()?;
            let key = format!("rom.{}", primary_sha1(ONE)?);
            let hash = format!(r#"{{"system":"nes","sha1s":["{}"]}}"#, primary_sha1(ONE)?);
            let open = format!("open-rom 0 {ONE}");
            // Always (the key stored), then the player clears it in Settings > Privacy.
            ctx.granted(&mut app, "hash", &hash, "always", &[ONE])?;
            if !ctx.choices_of(&app)?.contains(&(key.clone(), true)) {
                return Err(format!("Always did not store {key}"));
            }
            ctx.opens_whole(&mut app, ONE)?;
            ctx.expect(CLEAR, &ctx.clear_key(&app, &key)?, Status::Ok)?;
            ctx.roms(&mut app, &open, OPEN_ROM, Status::NotAllowed)?;
            ctx.reads_kept(&mut app, ONE)?;
            // Always again, then a stored no.
            ctx.granted(&mut app, "hash", &hash, "always", &[ONE])?;
            ctx.roms(&mut app, &open, OPEN_ROM, Status::Ok)?;
            ctx.expect(SET, &ctx.set_key(&app, &key, false)?, Status::Ok)?;
            ctx.roms(&mut app, &open, OPEN_ROM, Status::NotAllowed)?;
            ctx.reads_kept(&mut app, ONE)?;
            // Only this time ends with the instance.
            let mut once = ctx.app()?;
            once.peer.open()?;
            ctx.granted(&mut once, "system", r#"{"system":"nes"}"#, "once", &[])?;
            let listed = ctx.roms(&mut once, "list 0 nes", LIST_ROMS, Status::Ok)?;
            if !listed.split('|').any(|id| id == ONE) {
                return Err(format!("ListRoms nes this time: {listed}"));
            }
            // A single file is one disc (RUY-1590).
            let discs = ctx.roms(&mut once, "discs 0 nes", LIST_ROMS, Status::Ok)?;
            if !discs.split('|').any(|word| word == format!("{ONE}:1")) {
                return Err(format!("ListRoms nes discs: {discs}, expected {ONE}:1"));
            }
            ctx.expect(NOTIFY, &ctx.fire(&once, "ended", 0)?, Status::Ok)?;
            // The peer already called, so its connection keeps its identity (the door caches it
            // per unique name): these are the ended instance's own calls.
            ctx.roms(&mut once, "list 0 nes", LIST_ROMS, Status::NotAllowed)?;
            ctx.roms(&mut once, &open, OPEN_ROM, Status::NotAllowed)?;
            Ok(())
        },
    },
    Case {
        name: "a-control-character-or-oversized-scope-is-invalid",
        covers: &[REQUEST, LIST_ROMS, CANCEL, RESPONSE],
        run: |ctx| {
            let mut app = ctx.app()?;
            app.peer.open()?;
            let long = "x".repeat(MAX_ROM_SCOPE + 1);
            for scope in ["pi\u{1}ck", "he\u{7}ld", long.as_str()] {
                let request = format!("request 0 {scope} {{}}");
                ctx.roms(&mut app, &request, REQUEST, Status::InvalidArgument)?;
                let list = format!("list 0 {scope}");
                ctx.roms(&mut app, &list, LIST_ROMS, Status::InvalidArgument)?;
            }
            // None opened a request: the next one is `ok`, not busy.
            let request = ctx.request(&mut app, "all", "{}")?;
            ctx.roms(&mut app, &format!("cancel 0 {request}"), CANCEL, Status::Ok)?;
            ctx.response(&mut app, &request, Status::Cancelled, &[])
        },
    },
    Case {
        name: "an-open-rom-flood-is-rate-limited",
        covers: &[OPEN_ROM],
        run: |ctx| {
            // OpenRom counts in the caller's bucket like every call (ADR-048 A10 point 4); `busy`
            // and the 512 fds in flight are the core's tests (lead-68 decision 2).
            let mut app = ctx.app()?;
            app.peer.open()?;
            let open = format!("open-rom 0 {MISSING}");
            for i in 1..=CALLER_RATE.capacity {
                ctx.roms(&mut app, &open, OPEN_ROM, Status::NotAllowed)
                    .map_err(|e| format!("call {i}: {e}"))?;
            }
            ctx.roms(&mut app, &open, OPEN_ROM, Status::RateLimited)
                .map_err(|e| format!("call {}: {e}", CALLER_RATE.capacity + 1))
                .map(|_| ())
        },
    },
    // ---- the manager door (RUY-1390, ADR-048 A12, A12.2, A15.5 with amendments k.6, l, m.5):
    // only the image's manager app, in an instance the console launched (`launched_manager`:
    // the mock's Launch first), is admitted; the scenario's first profile is an admin. ----
    Case {
        name: "the-manager-reads-the-collection",
        covers: &[
            LIST_ENTRIES,
            LIST_SYSTEMS,
            LIST_LOCATIONS,
            GET_SETTINGS,
            IMPORT_AVAILABLE,
        ],
        run: |ctx| {
            let mut m = ctx.launched_manager()?;
            // Ordered by system, then title: the nes file before the psx set.
            let two = format!(r#"entries 0 {{"ids":["{SET3}","{ONE}"]}}"#);
            let got = ctx.roms(&mut m, &two, LIST_ENTRIES, Status::Ok)?;
            if got != format!("{ONE}|{SET3}") {
                return Err(format!("ListEntries of two ids: {got}"));
            }
            // Each ManageEntry carries its box art's token, "" for none (RUY-1796).
            let two_art = format!(r#"entries-art 0 {{"ids":["{SET3}","{ONE}"]}}"#);
            let art = ctx.roms(&mut m, &two_art, LIST_ENTRIES, Status::Ok)?;
            art_tokens_valid("ListEntries", &art, &[ONE, SET3])?;
            // A filter key that is no filter's (a path, say) is refused.
            let path = r#"entries 0 {"path":"/"}"#;
            ctx.roms(&mut m, path, LIST_ENTRIES, Status::InvalidArgument)?;
            let systems = ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::Ok)?;
            if !systems.split('|').any(|w| w == format!("{SET3_SYSTEM}:2")) {
                return Err(format!("ListSystems: {systems}, expected {SET3_SYSTEM}:2"));
            }
            let locations = ctx.roms(&mut m, "locations 0", LIST_LOCATIONS, Status::Ok)?;
            if locations != "internal" {
                return Err(format!("ListLocations: {locations}"));
            }
            let settings = ctx.roms(&mut m, "settings 0", GET_SETTINGS, Status::Ok)?;
            if settings != "artwork:true" {
                return Err(format!("GetSettings: {settings}"));
            }
            let drive = ctx.roms(&mut m, "import-available 0", IMPORT_AVAILABLE, Status::Ok)?;
            if drive != "false" {
                return Err(format!("ImportAvailable without a drive: {drive}"));
            }
            Ok(())
        },
    },
    Case {
        name: "the-manager-fixes-a-match",
        covers: &[CANDIDATES, FIX_MATCH, ENTRIES_CHANGED, LIST_ROMS],
        run: |ctx| {
            let mut m = ctx.registered_manager()?;
            // An app that listed `nes` sees the entry unidentified until the match is fixed
            // (RUY-1767: ListRoms' `identified`).
            let mut app = ctx.app()?;
            app.peer.open()?;
            ctx.granted(&mut app, "system", r#"{"system":"nes"}"#, "once", &[])?;
            let before = ctx.roms(&mut app, "identified 0 nes", LIST_ROMS, Status::Ok)?;
            if !before.split('|').any(|word| word == format!("{ONE}:false")) {
                return Err(format!(
                    "ListRoms nes identified: {before}, expected {ONE}:false"
                ));
            }
            // The mock's one candidate of an entry is its own primary SHA-1.
            let sha1 = primary_sha1(ONE)?;
            let ask = format!("candidates 0 {ONE} -");
            let found = ctx.roms(&mut m, &ask, CANDIDATES, Status::Ok)?;
            if found != sha1 {
                return Err(format!("Candidates of {ONE}: {found}, expected {sha1}"));
            }
            let missing = format!("candidates 0 {MISSING} -");
            ctx.roms(&mut m, &missing, CANDIDATES, Status::NotFound)?;
            let fix = format!(r#"fix 0 {ONE} {{"match":"{sha1}"}}"#);
            ctx.roms(&mut m, &fix, FIX_MATCH, Status::Ok)?;
            ctx.signal(&mut m, 0, &format!("EntriesChanged - - {ONE}"))?;
            let after = ctx.roms(&mut app, "identified 0 nes", LIST_ROMS, Status::Ok)?;
            if !after.split('|').any(|word| word == format!("{ONE}:true")) {
                return Err(format!(
                    "ListRoms nes identified: {after}, expected {ONE}:true"
                ));
            }
            // The same fix again changes nothing, so nothing is announced (the fence below).
            ctx.roms(&mut m, &fix, FIX_MATCH, Status::Ok)?;
            let empty = format!(r#"fix 0 {ONE} {{"match":""}}"#);
            ctx.roms(&mut m, &empty, FIX_MATCH, Status::InvalidArgument)?;
            let two = format!(r#"fix 0 {ONE} {{"match":"{sha1}","title":"x"}}"#);
            ctx.roms(&mut m, &two, FIX_MATCH, Status::InvalidArgument)?;
            // A system is SetSystem's, no fix (ADR-048 A36).
            let system = format!(r#"fix 0 {ONE} {{"system":"snes"}}"#);
            ctx.roms(&mut m, &system, FIX_MATCH, Status::InvalidArgument)?;
            let gone = format!(r#"fix 0 {MISSING} {{"match":"{sha1}"}}"#);
            ctx.roms(&mut m, &gone, FIX_MATCH, Status::NotFound)?;
            ctx.fenced(&mut m)
        },
    },
    Case {
        name: "the-manager-files-entries-under-a-system",
        covers: &[SET_SYSTEM, ENTRIES_CHANGED, LIST_ENTRIES],
        run: |ctx| {
            let mut m = ctx.registered_manager()?;
            for refused in [
                "set-system 0 nes []".to_owned(),
                format!(r#"set-system 0 nes ["{MYSTERY}","{MYSTERY}"]"#),
                format!(r#"set-system 0 nes ["{MYSTERY}","x"]"#),
                format!(r#"set-system 0 bogus ["{MYSTERY}"]"#),
            ] {
                ctx.roms(&mut m, &refused, SET_SYSTEM, Status::InvalidArgument)?;
            }
            // What cannot be filed is answered in the order asked, the rest is filed: `ok`.
            let ask = format!(r#"set-system 0 nes ["{MISSING}","{MYSTERY}","{COPY}"]"#);
            let kept = ctx.roms(&mut m, &ask, SET_SYSTEM, Status::Ok)?;
            let want = format!("{MISSING}:not-found:-|{COPY}:duplicate:{ONE}");
            if kept != want {
                return Err(format!("SetSystem kept {kept}, expected {want}"));
            }
            ctx.signal(&mut m, 0, &format!("EntriesChanged - - {MYSTERY}"))?;
            let nes = format!(r#"entries 0 {{"system":"nes","ids":["{MYSTERY}","{COPY}"]}}"#);
            let listed = ctx.roms(&mut m, &nes, LIST_ENTRIES, Status::Ok)?;
            if listed != MYSTERY {
                return Err(format!("ListEntries of nes: {listed}, expected {MYSTERY}"));
            }
            // It is there already: neither changed nor kept, nothing announced (the fence below).
            let again = format!(r#"set-system 0 nes ["{MYSTERY}"]"#);
            let kept = ctx.roms(&mut m, &again, SET_SYSTEM, Status::Ok)?;
            if kept != "-" {
                return Err(format!("SetSystem again kept {kept}, expected none"));
            }
            ctx.fenced(&mut m)
        },
    },
    Case {
        name: "the-manager-deletes-through-the-shell",
        covers: &[DELETE, MANAGE_RESPONSE, ENTRIES_CHANGED, LIST_ENTRIES],
        run: |ctx| {
            let mut m = ctx.registered_manager()?;
            ctx.roms(&mut m, "delete 0 []", DELETE, Status::InvalidArgument)?;
            let twice = format!(r#"delete 0 ["{DOOMED}","{DOOMED}"]"#);
            ctx.roms(&mut m, &twice, DELETE, Status::InvalidArgument)?;
            let delete = format!(r#"delete 0 ["{DOOMED}"]"#);
            let request = request_id(&ctx.roms(&mut m, &delete, DELETE, Status::Ok)?)?;
            // One request per instance: the next is busy until the shell answered.
            ctx.roms(&mut m, &delete, DELETE, Status::Busy)?;
            let job = ctx.answer_manage(&request, Status::Ok)?;
            if !job.is_empty() {
                return Err(format!("a delete answered the job {job:?}"));
            }
            ctx.signals_are(
                &mut m,
                0,
                &[
                    format!("ManageResponse {request} ok -"),
                    format!("EntriesChanged - {DOOMED} -"),
                ],
            )?;
            let left = format!(r#"entries 0 {{"ids":["{DOOMED}"]}}"#);
            let got = ctx.roms(&mut m, &left, LIST_ENTRIES, Status::Ok)?;
            if got != "-" {
                return Err(format!("ListEntries of the deleted entry: {got}"));
            }
            Ok(())
        },
    },
    Case {
        name: "a-standard-profile-plays-through-the-shell",
        covers: &[PLAY, MANAGE_RESPONSE],
        run: |ctx| {
            // RUY-1416 (A12.1 point 2): any admitted non-guest may ask; the shell is shown the
            // request (action "play", args {id}), starts the game itself and answers; the answer
            // reaches the asking instance alone.
            let mut m = ctx.registered_manager()?;
            let mut other = ctx.registered_manager()?;
            ctx.as_standard(|| {
                ctx.roms(&mut m, "play 0 x", PLAY, Status::InvalidArgument)?;
                let asked = ctx.roms(&mut m, &format!("play 0 {ONE}"), PLAY, Status::Ok)?;
                let request = request_id(&asked)?;
                ctx.roms(&mut m, &format!("play 0 {ONE}"), PLAY, Status::Busy)?;
                let shown = ctx.manage_waiting()?;
                let want = (
                    request.clone(),
                    PROFILE.to_owned(),
                    "play".to_owned(),
                    ONE.to_owned(),
                    1,
                );
                if shown != [want.clone()] {
                    return Err(format!("the shell is shown {shown:?}, expected [{want:?}]"));
                }
                let job = ctx.answer_manage(&request, Status::Ok)?;
                if !job.is_empty() {
                    return Err(format!("a play answered the job {job:?}"));
                }
                ctx.signal(&mut m, 0, &format!("ManageResponse {request} ok -"))
            })?;
            // The other instance heard nothing before its own fence.
            ctx.fenced(&mut other)
        },
    },
    Case {
        name: "a-game-may-have-an-app-its-system-lacks",
        covers: &[HAS_APP, DEFAULT_APP],
        run: |ctx| {
            // RUY-1817 (ADR-048 A17.4, A31): HasApp asks the game, DefaultApp the system; an answer
            // the library did not give is `failed`, never "no app".
            let mut m = ctx.launched_manager()?;
            let game = format!("has-app 0 {ONE}");
            let system = "default-app 0 nes";
            let mut told = |has: &str, default: &str| -> Result<(), String> {
                let got = ctx.roms(&mut m, &game, HAS_APP, Status::Ok)?;
                if got != has {
                    return Err(format!("HasApp: {got}, expected {has}"));
                }
                let got = ctx.roms(&mut m, system, DEFAULT_APP, Status::Ok)?;
                if got != default {
                    return Err(format!("DefaultApp: {got}, expected {default}"));
                }
                Ok(())
            };
            ctx.play_apps("system:nes", &[], "")?;
            told("false", "false:false:-")?;
            ctx.play_apps(&format!("rom:{ONE}"), &["Port"], "")?;
            told("true", "false:false:-")?;
            ctx.play_apps(&format!("rom:{ONE}"), &[], "")?;
            ctx.play_apps("system:nes", &["First"], "")?;
            told("true", "false:true:First")?;
            // The rate: each connection has its own budget.
            let mut m = ctx.launched_manager()?;
            ctx.play_apps("system:nes", &["First", "Second"], "")?;
            let got = ctx.roms(&mut m, system, DEFAULT_APP, Status::Ok)?;
            if got != "false:true:-" {
                return Err(format!("DefaultApp of two apps, none chosen: {got}"));
            }
            let gone = format!("has-app 0 {MISSING}");
            ctx.roms(&mut m, &gone, HAS_APP, Status::NotFound)?;
            ctx.roms(&mut m, "has-app 0 x", HAS_APP, Status::InvalidArgument)?;
            let unknown = "default-app 0 nonsense";
            ctx.roms(&mut m, unknown, DEFAULT_APP, Status::InvalidArgument)?;
            ctx.mock_ok("StopLibrary", &(true,))?;
            let failed = ctx
                .roms(&mut m, &game, HAS_APP, Status::Failed)
                .and_then(|_| ctx.roms(&mut m, system, DEFAULT_APP, Status::Failed));
            ctx.mock_ok("StopLibrary", &(false,))?;
            failed.map(drop)
        },
    },
    Case {
        name: "a-player-chooses-a-default-app-in-the-shell",
        covers: &[CHOOSE_DEFAULT_APP, DEFAULT_APP, MANAGE_RESPONSE],
        run: |ctx| {
            // RUY-1817 (ADR-048 A17.5): any admitted non-guest may ask; the shell is shown the system,
            // stores the player's choice itself and answers; the manager reads the default again.
            let mut m = ctx.registered_manager()?;
            ctx.play_apps("system:nes", &["First", "Second"], "")?;
            ctx.as_standard(|| {
                let unknown = "choose-app 0 nonsense";
                ctx.roms(&mut m, unknown, CHOOSE_DEFAULT_APP, Status::InvalidArgument)?;
                for (answer, word, default) in [
                    (Status::Cancelled, "cancelled", "false:true:-"),
                    (Status::Ok, "ok", "true:true:First"),
                ] {
                    let ask = "choose-app 0 nes";
                    let asked = ctx.roms(&mut m, ask, CHOOSE_DEFAULT_APP, Status::Ok)?;
                    let request = request_id(&asked)?;
                    let shown = ctx.manage_waiting()?;
                    let want = (
                        request.clone(),
                        PROFILE.to_owned(),
                        "choose-default-app".to_owned(),
                        "nes".to_owned(),
                        1,
                    );
                    if shown != [want.clone()] {
                        return Err(format!("the shell is shown {shown:?}, expected [{want:?}]"));
                    }
                    let job = ctx.answer_manage(&request, answer)?;
                    if !job.is_empty() {
                        return Err(format!("a choice answered the job {job:?}"));
                    }
                    ctx.signal(&mut m, 0, &format!("ManageResponse {request} {word} -"))?;
                    let got = ctx.roms(&mut m, "default-app 0 nes", DEFAULT_APP, Status::Ok)?;
                    if got != default {
                        return Err(format!(
                            "DefaultApp after {word}: {got}, expected {default}"
                        ));
                    }
                }
                Ok(())
            })
        },
    },
    Case {
        name: "the-manager-imports-and-follows-its-job",
        covers: &[
            START_IMPORT,
            MANAGE_RESPONSE,
            JOB_CHANGED,
            LIST_JOBS,
            CANCEL_JOB,
        ],
        run: |ctx| {
            let mut m = ctx.registered_manager()?;
            // A location is an opaque id, never a path.
            let path = r#"import 0 {"location":"/run/media/x"}"#;
            ctx.roms(&mut m, path, START_IMPORT, Status::InvalidArgument)?;
            let asked = ctx.roms(&mut m, "import 0 {}", START_IMPORT, Status::Ok)?;
            let request = request_id(&asked)?;
            let job = ctx.answer_manage(&request, Status::Ok)?;
            if job.is_empty() {
                return Err("an answered import started no job".into());
            }
            ctx.signals_are(
                &mut m,
                0,
                &[
                    format!("ManageResponse {request} ok {job}"),
                    format!("JobChanged {job}:running:true:0,0,0,0,0"),
                ],
            )?;
            let jobs = ctx.roms(&mut m, "jobs 0", LIST_JOBS, Status::Ok)?;
            if !jobs
                .split('|')
                .any(|w| w == format!("{job}:running:true:0,0,0,0,0"))
            {
                return Err(format!("ListJobs: {jobs}, expected {job} running and mine"));
            }
            ctx.roms(
                &mut m,
                "cancel-job 0 job-none",
                CANCEL_JOB,
                Status::NotFound,
            )?;
            ctx.roms(
                &mut m,
                &format!("cancel-job 0 {job}"),
                CANCEL_JOB,
                Status::Ok,
            )?;
            // A job's final state is always sent.
            ctx.signal(
                &mut m,
                0,
                &format!("JobChanged {job}:finished:true:0,0,0,0,0"),
            )?;
            // What an import did is counted once it has finished, in the signal and in the list.
            let job = ctx.start_job(PROFILE)?;
            ctx.signal(
                &mut m,
                0,
                &format!("JobChanged {job}:running:true:0,0,0,0,0"),
            )?;
            ctx.mock_ok("FinishJob", &(job.as_str(), "ok"))?;
            let ended = format!("{job}:finished:true:3,1,4,2,5200000000");
            ctx.signal(&mut m, 0, &format!("JobChanged {ended}"))?;
            let jobs = ctx.roms(&mut m, "jobs 0", LIST_JOBS, Status::Ok)?;
            if !jobs.split('|').any(|w| w == ended) {
                return Err(format!("ListJobs: {jobs}, expected {ended}"));
            }
            Ok(())
        },
    },
    Case {
        name: "the-manager-follows-a-move-of-the-shell",
        covers: &[JOB_CHANGED, LIST_JOBS],
        run: |ctx| {
            let mut m = ctx.registered_manager()?;
            let job = ctx.start_move(PROFILE, "internal")?;
            let running = format!("{job}:running:true:internal:0,0,0");
            ctx.signal(&mut m, 0, &format!("JobChanged {running}"))?;
            let jobs = ctx.roms(&mut m, "jobs 0", LIST_JOBS, Status::Ok)?;
            if !jobs.split('|').any(|w| w == running) {
                return Err(format!("ListJobs: {jobs}, expected {running}"));
            }
            ctx.mock_ok("FinishJob", &(job.as_str(), "ok"))?;
            let ended = format!("{job}:finished:true:internal:3,2,6100000000");
            ctx.signal(&mut m, 0, &format!("JobChanged {ended}"))
        },
    },
    Case {
        name: "the-manager-settings-are-set",
        covers: &[GET_SETTINGS, SET_SETTING],
        run: |ctx| {
            let mut m = ctx.launched_manager()?;
            ctx.roms(&mut m, "set 0 artwork false", SET_SETTING, Status::Ok)?;
            let off = ctx.roms(&mut m, "settings 0", GET_SETTINGS, Status::Ok)?;
            ctx.roms(&mut m, "set 0 artwork true", SET_SETTING, Status::Ok)?;
            if off != "artwork:false" {
                return Err(format!("GetSettings after artwork false: {off}"));
            }
            let text = r#"set 0 artwork "yes""#;
            ctx.roms(&mut m, text, SET_SETTING, Status::InvalidArgument)?;
            let unknown = "set 0 nothing true";
            ctx.roms(&mut m, unknown, SET_SETTING, Status::InvalidArgument)?;
            let on = ctx.roms(&mut m, "settings 0", GET_SETTINGS, Status::Ok)?;
            if on == "artwork:true" {
                Ok(())
            } else {
                Err(format!("GetSettings after artwork true: {on}"))
            }
        },
    },
    Case {
        name: "the-manager-follows-the-drive",
        covers: &[IMPORT_AVAILABLE, IMPORT_AVAILABLE_CHANGED],
        run: |ctx| {
            let mut m = ctx.registered_manager()?;
            ctx.set_import_available(true)?;
            let heard = (|| {
                ctx.signal(&mut m, 0, "ImportAvailableChanged true")?;
                let got = ctx.roms(&mut m, "import-available 0", IMPORT_AVAILABLE, Status::Ok)?;
                if got == "true" {
                    Ok(())
                } else {
                    Err(format!("ImportAvailable with a drive: {got}"))
                }
            })();
            ctx.set_import_available(false)?;
            heard?;
            ctx.signal(&mut m, 0, "ImportAvailableChanged false")
        },
    },
    Case {
        name: "the-manager-follows-a-location-on-a-drive",
        covers: &[LIST_LOCATIONS, LOCATIONS_CHANGED, LIST_ENTRIES],
        run: |ctx| {
            // RUY-2235: the location stays listed with its entry while its drive is away.
            let mut m = ctx.registered_manager()?;
            ctx.with_drive_location(&mut m, |ctx, m| {
                let listed = ctx.roms(m, "locations 0", LIST_LOCATIONS, Status::Ok)?;
                let Some(drive) = listed.strip_prefix("internal|") else {
                    return Err(format!("ListLocations with a drive: {listed}"));
                };
                let on_it = format!(r#"entries 0 {{"location":"{drive}"}}"#);
                for state in ["read-only", "absent", "present"] {
                    ctx.set_drive_location(state, ONE)?;
                    ctx.signal(m, 0, "LocationsChanged")?;
                    let got = ctx.roms(m, "locations 0", LIST_LOCATIONS, Status::Ok)?;
                    if got != listed {
                        return Err(format!("ListLocations, drive {state}: {got}"));
                    }
                    let got = ctx.roms(m, &on_it, LIST_ENTRIES, Status::Ok)?;
                    if got != ONE {
                        return Err(format!("ListEntries of the drive, {state}: {got}"));
                    }
                }
                Ok(())
            })
        },
    },
    Case {
        name: "a-game-on-an-absent-drive-is-unavailable",
        covers: &[LIST_ROMS, OPEN_ROM],
        run: |ctx| {
            // RUY-2239 (ADR-048 A42.1): only an app with a grant learns that the drive is away, from
            // `available` and OpenRom; no signal tells it.
            let mut app = ctx.registered()?;
            let mut stranger = ctx.registered()?;
            ctx.granted(&mut app, "system", r#"{"system":"nes"}"#, "once", &[])?;
            let is_available = |ctx: &Ctx, app: &mut App, want: bool| {
                let got = ctx.roms(app, "available 0 nes", LIST_ROMS, Status::Ok)?;
                let want = format!("{ONE}:{want}");
                if got.split('|').any(|word| word == want) {
                    Ok(())
                } else {
                    Err(format!("ListRoms gave {got}, expected {want}"))
                }
            };
            let result = (|| {
                ctx.set_drive_location("present", ONE)?;
                is_available(ctx, &mut app, true)?;
                ctx.opens_whole(&mut app, ONE)?;
                ctx.set_drive_location("absent", ONE)?;
                is_available(ctx, &mut app, false)?;
                let open = format!("open-rom 0 {ONE}");
                ctx.roms(&mut app, &open, OPEN_ROM, Status::Unavailable)?;
                // On the drive that is away, on the console, no entry at all: the same answer.
                for id in [ONE, BIG, MISSING] {
                    let open = format!("open-rom 0 {id}");
                    ctx.roms(&mut stranger, &open, OPEN_ROM, Status::NotAllowed)?;
                }
                ctx.set_drive_location("present", ONE)?;
                ctx.opens_whole(&mut app, ONE)
            })();
            ctx.set_drive_location("none", "")?;
            result?;
            ctx.fenced(&mut app)?;
            ctx.fenced(&mut stranger)
        },
    },
    Case {
        name: "only-an-admitted-manager-hears-of-the-locations",
        covers: &[LOCATIONS_CHANGED],
        run: |ctx| {
            // RUY-2235: registered for its lifecycle, but without `roms.manage` (a third-party app)
            // or denied it (the manager app itself, in Settings): neither hears of a location.
            let mut m = ctx.registered_manager()?;
            let mut other = ctx.registered()?;
            ctx.with_drive_location(&mut m, |_, _| Ok(()))?;
            ctx.fenced(&mut other)?;
            ctx.expect(SET, &ctx.set_key(&m, "roms.manage", false)?, Status::Ok)?;
            let silent = (|| {
                ctx.set_drive_location("present", ONE)?;
                ctx.set_drive_location("none", "")?;
                ctx.fenced(&mut m)
            })();
            ctx.expect(CLEAR, &ctx.clear_key(&m, "roms.manage")?, Status::Ok)?;
            silent
        },
    },
    Case {
        name: "the-manager-opens-the-art-of-any-entry",
        covers: &[MANAGE_OPEN_ART],
        run: |ctx| {
            // RUY-1834: the manager sees the whole collection, an entry that needs a system
            // included. An entry without art, an unknown one and a deleted one are left out; no id,
            // 33 and one that is none refuse the call (RUY-2140).
            let mut m = ctx.launched_manager()?;
            let covers: [(&str, &[u8]); 3] = [
                (PALE, PALE_COVER.as_bytes()),
                (ADRIFT, ADRIFT_COVER.as_bytes()),
                (ONE, ONE_COVER.as_bytes()),
            ];
            let ids = [PALE, SET3, ADRIFT, MISSING, ONE, PALE];
            ctx.covers(&mut m, MANAGE_ART, &ids, &covers)?;
            for ids in [&[][..], &[ONE; 33], &[ONE, "x"]] {
                ctx.no_covers(&mut m, MANAGE_ART, ids, Status::InvalidArgument)?;
            }
            ctx.remove_entry(PALE)?;
            ctx.covers(&mut m, MANAGE_ART, &ids, &covers[1..]).map(drop)
        },
    },
    Case {
        name: "an-admin-deletes-the-artwork-and-the-manager-hears-it",
        covers: &[
            DELETE_ARTWORK,
            ENTRIES_CHANGED,
            MANAGE_OPEN_ART,
            LIST_ENTRIES,
        ],
        run: |ctx| {
            // RUY-1834: every cover goes, the entries stay; the entries that had one come in
            // EntriesChanged `changed`. Self-contained: which entries have a cover now is read
            // from ListEntries first (earlier cases deliver and remove some), and [`ONE`] and
            // [`ADRIFT`] (needs a system) are given one by DeliverCover so both are among them.
            // A repeat call is "ok" and announces nothing. DeliverCover then gives both their
            // scenario covers back, for whatever runs after.
            let mut m = ctx.registered_manager()?;
            for id in [ONE, ADRIFT] {
                ctx.deliver_cover(id)?;
            }
            ctx.signals_are(
                &mut m,
                0,
                &[
                    format!("EntriesChanged - - {ONE}"),
                    format!("EntriesChanged - - {ADRIFT}"),
                ],
            )?;
            let listed = ctx.roms(&mut m, "entries-art 0 {}", LIST_ENTRIES, Status::Ok)?;
            let mut had: Vec<&str> = listed
                .split('|')
                .filter_map(|word| word.split_once(':'))
                .filter(|(_, art)| *art != "-")
                .map(|(id, _)| id)
                .collect();
            had.sort_unstable();
            if !had.contains(&ONE) || !had.contains(&ADRIFT) {
                return Err(format!("ListEntries art before DeleteArtwork: {listed}"));
            }
            ctx.roms(&mut m, "delete-artwork 0", DELETE_ARTWORK, Status::Ok)?;
            let heard = m.peer.signal(0)?;
            let mut changed: Vec<&str> = heard
                .strip_prefix("EntriesChanged - - ")
                .and_then(|rest| rest.strip_suffix(" unicast"))
                .map(|ids| ids.split('|').collect())
                .unwrap_or_default();
            changed.sort_unstable();
            if changed != had {
                return Err(format!(
                    "DeleteArtwork's EntriesChanged: {heard:?}, expected `changed` = {had:?}"
                ));
            }
            ctx.covers(&mut m, MANAGE_ART, &[ONE, ADRIFT], &[])?;
            // Idempotent: nothing had art, so "ok" and no EntriesChanged (the fence below is
            // the next signal).
            ctx.roms(&mut m, "delete-artwork 0", DELETE_ARTWORK, Status::Ok)?;
            ctx.fenced(&mut m)?;
            for id in [ONE, ADRIFT] {
                ctx.deliver_cover(id)?;
            }
            ctx.signals_are(
                &mut m,
                0,
                &[
                    format!("EntriesChanged - - {ONE}"),
                    format!("EntriesChanged - - {ADRIFT}"),
                ],
            )?;
            ctx.covers(&mut m, MANAGE_ART, &[ONE], &[(ONE, ONE_COVER.as_bytes())])?;
            ctx.fenced(&mut m)
        },
    },
    Case {
        name: "the-manager-asks-for-the-games-on-drives",
        covers: &[
            MOVE,
            ADD_LOCATION,
            REMOVE_LOCATION,
            MANAGE_RESPONSE,
            LIST_LOCATIONS,
            LOCATIONS_CHANGED,
        ],
        run: |ctx| {
            let mut m = ctx.registered_manager()?;
            let result = asks_for_drives(ctx, &mut m);
            ctx.set_drive_location("none", "")?;
            result?;
            ctx.fenced(&mut m)
        },
    },
    // ---- the manager door's abuse cases ----
    Case {
        name: "an-app-that-is-no-manager-is-not-allowed-whatever-it-sends",
        covers: &[
            LIST_ENTRIES,
            LIST_SYSTEMS,
            CANDIDATES,
            FIX_MATCH,
            SET_SYSTEM,
            DELETE,
            START_IMPORT,
            PLAY,
            HAS_APP,
            DEFAULT_APP,
            CHOOSE_DEFAULT_APP,
            LIST_LOCATIONS,
            GET_SETTINGS,
            SET_SETTING,
            LIST_JOBS,
            CANCEL_JOB,
            IMPORT_AVAILABLE,
            MANAGE_OPEN_ART,
            DELETE_ARTWORK,
            MOVE,
            ADD_LOCATION,
            REMOVE_LOCATION,
        ],
        run: |ctx| {
            // Third-party apps the console launched: the launch record is not enough.
            refused_every_manage_call(ctx, Ctx::launched)?;
            // An unsandboxed caller is no app at all.
            let mut peer = Peer::spawn(UNSANDBOXED)?;
            let n = peer.open()?;
            let got = peer.command(&format!("systems {n}"))?;
            let status = got.split(' ').next().unwrap_or_default();
            ctx.expect(LIST_SYSTEMS, status, Status::NotAnApp)
        },
    },
    Case {
        name: "a-manager-the-console-did-not-launch-is-not-allowed",
        covers: &[LIST_SYSTEMS, LIST_ENTRIES, DELETE],
        run: |ctx| {
            // The listed app with no launch record (a run outside Session1): refused whatever it
            // sends; admitted once the record comes, refused again once the launch ended.
            let mut m = ctx.manager()?;
            m.peer.open()?;
            ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::NotAllowed)?;
            let bad = r#"entries 0 {"bogus":"x"}"#;
            ctx.roms(&mut m, bad, LIST_ENTRIES, Status::NotAllowed)?;
            ctx.roms(&mut m, "delete 0 []", DELETE, Status::NotAllowed)?;
            ctx.launch(&m, "", Status::Ok)?;
            ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::Ok)?;
            ctx.end_launch(&m)?;
            ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::NotAllowed)
                .map(|_| ())
        },
    },
    Case {
        name: "a-standard-profile-reads-and-imports-but-changes-nothing",
        covers: &[
            FIX_MATCH,
            SET_SYSTEM,
            SET_SETTING,
            DELETE,
            LIST_SYSTEMS,
            START_IMPORT,
            MANAGE_RESPONSE,
            MOVE,
            ADD_LOCATION,
            REMOVE_LOCATION,
        ],
        run: |ctx| {
            let mut m = ctx.launched_manager()?;
            ctx.as_standard(|| {
                let fix = format!(r#"fix 0 {ONE} {{"match":"{}"}}"#, primary_sha1(ONE)?);
                ctx.roms(&mut m, &fix, FIX_MATCH, Status::NotAllowed)?;
                let file = format!(r#"set-system 0 snes ["{ONE}"]"#);
                ctx.roms(&mut m, &file, SET_SYSTEM, Status::NotAllowed)?;
                ctx.roms(
                    &mut m,
                    "set 0 artwork false",
                    SET_SETTING,
                    Status::NotAllowed,
                )?;
                let delete = format!(r#"delete 0 ["{ONE}"]"#);
                ctx.roms(&mut m, &delete, DELETE, Status::NotAllowed)?;
                let refused = Status::NotAllowed;
                ctx.roms(&mut m, "move 0 internal {}", MOVE, refused)?;
                ctx.roms(&mut m, "add-location 0 {}", ADD_LOCATION, refused)?;
                let remove = format!("remove-location 0 {MISSING}");
                ctx.roms(&mut m, &remove, REMOVE_LOCATION, refused)?;
                // Admitted for the rest: reads, and an import (anyone admitted may ask).
                ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::Ok)?;
                let asked = ctx.roms(&mut m, "import 0 {}", START_IMPORT, Status::Ok)?;
                let request = request_id(&asked)?;
                ctx.answer_manage(&request, Status::Cancelled)?;
                ctx.signal(&mut m, 0, &format!("ManageResponse {request} cancelled -"))
            })
        },
    },
    Case {
        name: "a-standard-profile-cancels-only-its-own-jobs",
        covers: &[CANCEL_JOB, LIST_JOBS, JOB_CHANGED],
        run: |ctx| {
            let mut m = ctx.registered_manager()?;
            // An import the shell started for the other profile: not this profile's.
            let theirs = ctx.start_job(OTHER_PROFILE)?;
            ctx.signal(
                &mut m,
                0,
                &format!("JobChanged {theirs}:running:false:0,0,0,0,0"),
            )?;
            let cancel_theirs = format!("cancel-job 0 {theirs}");
            ctx.as_standard(|| {
                ctx.roms(&mut m, &cancel_theirs, CANCEL_JOB, Status::NotAllowed)?;
                let jobs = ctx.roms(&mut m, "jobs 0", LIST_JOBS, Status::Ok)?;
                if !jobs
                    .split('|')
                    .any(|w| w == format!("{theirs}:running:false:0,0,0,0,0"))
                {
                    return Err(format!("ListJobs: {jobs}, expected {theirs} still running"));
                }
                // Its own job it may cancel.
                let mine = ctx.start_job(PROFILE)?;
                ctx.signal(
                    &mut m,
                    0,
                    &format!("JobChanged {mine}:running:true:0,0,0,0,0"),
                )?;
                let cancel = format!("cancel-job 0 {mine}");
                ctx.roms(&mut m, &cancel, CANCEL_JOB, Status::Ok)?;
                ctx.signal(
                    &mut m,
                    0,
                    &format!("JobChanged {mine}:finished:true:0,0,0,0,0"),
                )
            })?;
            // An admin cancels any job.
            ctx.roms(&mut m, &cancel_theirs, CANCEL_JOB, Status::Ok)?;
            ctx.signal(
                &mut m,
                0,
                &format!("JobChanged {theirs}:finished:false:0,0,0,0,0"),
            )
        },
    },
    Case {
        name: "a-denied-roms-manage-shuts-the-door-for-that-app",
        covers: &[LIST_SYSTEMS],
        run: |ctx| {
            let mut m = ctx.launched_manager()?;
            ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::Ok)?;
            // The admin denies it for this app and profile in Settings (the mock's Manage).
            ctx.expect(SET, &ctx.set_key(&m, "roms.manage", false)?, Status::Ok)?;
            let denied = ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::NotAllowed);
            ctx.expect(CLEAR, &ctx.clear_key(&m, "roms.manage")?, Status::Ok)?;
            denied?;
            ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::Ok)
                .map(|_| ())
        },
    },
    Case {
        name: "an-inactive-profiles-manager-is-not-allowed",
        covers: &[LIST_SYSTEMS],
        run: |ctx| {
            let mut m = ctx.launched_manager()?;
            ctx.switch(OTHER_PROFILE)?;
            let refused = ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::NotAllowed);
            ctx.switch(PROFILE)?;
            refused?;
            ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::Ok)
                .map(|_| ())
        },
    },
    Case {
        name: "a-profile-switch-ends-the-managers-request",
        covers: &[DELETE, MANAGE_RESPONSE],
        run: |ctx| {
            // RUY-1720: the request of a profile that left ends cancelled; nobody may answer it
            // now and a restarted shell does not read it back.
            let mut m = ctx.registered_manager()?;
            let delete = format!(r#"delete 0 ["{DOOMED}"]"#);
            let request = request_id(&ctx.roms(&mut m, &delete, DELETE, Status::Ok)?)?;
            ctx.switch(OTHER_PROFILE)?;
            let ended = ctx.signals_are(
                &mut m,
                0,
                &[format!("ManageResponse {request} cancelled -")],
            );
            ctx.switch(PROFILE)?;
            ended?;
            if ctx.waiting()?.iter().any(|w| w.0 == request) {
                Err("a manage request of the profile that left is still listed".into())
            } else {
                Ok(())
            }
        },
    },
    Case {
        name: "a-third-party-app-hears-nothing-of-the-manager-door",
        covers: &[
            MANAGE_RESPONSE,
            JOB_CHANGED,
            IMPORT_AVAILABLE_CHANGED,
            START_IMPORT,
            CANCEL_JOB,
        ],
        run: |ctx| {
            let mut m = ctx.registered_manager()?;
            // Registered too: a third-party app, and an instance of the manager app the console
            // did not launch. Neither may hear the door's signals or another's ManageResponse.
            let mut other = ctx.registered()?;
            let mut stray = ctx.manager()?;
            stray.peer.open()?;
            ctx.expect(REGISTER, &stray.peer.call(0, "Register")?, Status::Ok)?;
            ctx.set_import_available(true)?;
            let heard = (|| {
                ctx.signal(&mut m, 0, "ImportAvailableChanged true")?;
                let asked = ctx.roms(&mut m, "import 0 {}", START_IMPORT, Status::Ok)?;
                let request = request_id(&asked)?;
                let job = ctx.answer_manage(&request, Status::Ok)?;
                ctx.signals_are(
                    &mut m,
                    0,
                    &[
                        format!("ManageResponse {request} ok {job}"),
                        format!("JobChanged {job}:running:true:0,0,0,0,0"),
                    ],
                )?;
                ctx.roms(
                    &mut m,
                    &format!("cancel-job 0 {job}"),
                    CANCEL_JOB,
                    Status::Ok,
                )?;
                ctx.signal(
                    &mut m,
                    0,
                    &format!("JobChanged {job}:finished:true:0,0,0,0,0"),
                )
            })();
            ctx.set_import_available(false)?;
            heard?;
            ctx.signal(&mut m, 0, "ImportAvailableChanged false")?;
            // Everything above was sent before these fences, each to one connection in order.
            ctx.fenced(&mut other)?;
            ctx.fenced(&mut stray)
        },
    },
    Case {
        name: "an-oversized-manage-argument-is-invalid",
        covers: &[LIST_ENTRIES, FIX_MATCH, SET_SYSTEM, DELETE, LIST_SYSTEMS],
        run: |ctx| {
            // Past the door's caps and within the bus's: refused by the door once admitted, and
            // the door answers the next call; an app that is not admitted gets not-allowed from
            // the same calls, whose arguments are never read.
            let mut m = ctx.launched_manager()?;
            let mut stranger = ctx.app()?;
            ctx.launch(&stranger, "", Status::Ok)?;
            stranger.peer.open()?;
            for (element, command) in oversized_manage() {
                let command = on_zero(&command);
                ctx.roms(&mut m, &command, element, Status::InvalidArgument)?;
                ctx.roms(&mut stranger, &command, element, Status::NotAllowed)?;
            }
            ctx.roms(&mut m, "systems 0", LIST_SYSTEMS, Status::Ok)
                .map(|_| ())
        },
    },
];

/// The elements each case covers, by name.
#[cfg(test)]
fn covered() -> std::collections::BTreeMap<&'static str, &'static [&'static str]> {
    all().map(|c| (c.name, c.covers)).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn apis(members: &[&str]) -> String {
        let entries: Vec<serde_json::Value> = members
            .iter()
            .map(|m| {
                let (i, m) = m.rsplit_once('.').expect("interface.member");
                serde_json::json!({
                    "interface": i, "member": m, "kind": "method", "stability": "experimental",
                    "since": 0, "signature": "", "file": "api/dbus/org.ruyaos.Platform1.xml"
                })
            })
            .collect();
        serde_json::Value::Array(entries).to_string()
    }

    /// Every public element the runner knows, OPEN_ART last (`a_case_for_an_element_that_...`).
    const ALL: &[&str] = &[
        REGISTER,
        SAVE_DONE,
        BACKGROUND,
        RESUME,
        STOPPING,
        REQUEST,
        CANCEL,
        RESPONSE,
        LIST_ROMS,
        OPEN_ROM,
        HELD,
        LIST_ENTRIES,
        LIST_SYSTEMS,
        CANDIDATES,
        FIX_MATCH,
        SET_SYSTEM,
        DELETE,
        MOVE,
        START_IMPORT,
        LIST_LOCATIONS,
        ADD_LOCATION,
        REMOVE_LOCATION,
        GET_SETTINGS,
        SET_SETTING,
        LIST_JOBS,
        CANCEL_JOB,
        IMPORT_AVAILABLE,
        PLAY,
        HAS_APP,
        DEFAULT_APP,
        CHOOSE_DEFAULT_APP,
        MANAGE_OPEN_ART,
        DELETE_ARTWORK,
        MANAGE_RESPONSE,
        ENTRIES_CHANGED,
        JOB_CHANGED,
        LOCATIONS_CHANGED,
        IMPORT_AVAILABLE_CHANGED,
        saves::LIST_GAMES,
        saves::LIST_SLOTS,
        saves::LIST_VERSIONS,
        saves::LIST_DAMAGED,
        saves::LIST_SAVES_JOBS,
        saves::KEEP,
        saves::SET_KEPT,
        saves::GAMES_CHANGED,
        saves::SAVES_JOB_CHANGED,
        players::GET_PLAYERS,
        players::PLAYERS_CHANGED,
        OPEN_ART,
    ];

    #[test]
    fn every_public_element_the_runner_knows_has_a_case() {
        assert_eq!(coverage(&apis(ALL)), Ok(Vec::new()));
    }

    /// RUY-1394: the oversized case's inputs are past the adapter's own caps and nothing else makes
    /// them wrong at the adapter: read with no bounds the copy succeeds, with `ROM_ARGS` it is
    /// `invalid-argument`. Raising a cap past an input (or lowering an input) fails this.
    #[test]
    fn the_oversized_requests_are_past_the_adapters_caps() {
        use ruya_platform::limits::DictBounds;
        use ruya_platform::roms_dbus::{args_of, args_within, Dict};

        const NONE: DictBounds = DictBounds {
            keys: usize::MAX,
            key: usize::MAX,
            text: usize::MAX,
            array: usize::MAX,
        };
        let requests = oversized_requests();
        assert_eq!(requests.len(), 3, "an array, a text and a key");
        for (scope, json) in requests {
            let dict: Dict = crate::peer::args_of(&json)
                .expect("the peer reads the JSON")
                .into_iter()
                .map(|(k, v)| (k, OwnedVariant::try_from(v).expect("no fds")))
                .collect();
            assert_eq!(
                args_of(&dict),
                Err(Status::InvalidArgument),
                "{scope}: within the caps"
            );
            assert!(
                args_within(&dict, &NONE).is_ok(),
                "{scope}: refused by more than the caps"
            );
        }
    }

    /// RUY-1390: the oversized manage calls are past the door's caps and nothing else makes them
    /// wrong at the adapter: the dicts read with no bounds succeed and with `MANAGE_ARGS` are
    /// `invalid-argument`; Delete's ids are distinct, well formed and more than `MAX_PAGE`. Each
    /// message is far under the bus's limit, so the bus carries it to the door. Raising a cap
    /// past an input (or lowering an input) fails this.
    #[test]
    fn the_oversized_manage_calls_are_past_the_caps_and_within_the_bus() {
        use ruya_platform::limits::{DictBounds, BUS_MESSAGE_MAX, MANAGE_ARGS, MAX_PAGE};
        use ruya_platform::roms_dbus::{args_within, Dict};
        use zbus::message::Message;

        const NONE: DictBounds = DictBounds {
            keys: usize::MAX,
            key: usize::MAX,
            text: usize::MAX,
            array: usize::MAX,
        };
        let dict_of = |json: &str| -> Dict {
            crate::peer::args_of(json)
                .expect("the peer reads the JSON")
                .into_iter()
                .map(|(k, v)| (k, OwnedVariant::try_from(v).expect("no fds")))
                .collect()
        };
        let size = |m: zbus::Result<Message>| m.expect("built").data().len();
        let call =
            |member: &'static str| Message::method_call(OBJECT_PATH, member).destination(BUS_NAME);
        // Distinct entry ids, more than a call may name.
        let too_many = |json: &str| {
            let ids: Vec<String> = serde_json::from_str(json).expect("ids");
            let distinct: BTreeSet<&String> = ids.iter().collect();
            assert_eq!(distinct.len(), ids.len());
            assert!(ids.iter().all(|id| ruya_ids::valid_entry_id(id)));
            assert!(ids.len() > MAX_PAGE as usize);
            ids
        };
        let calls = oversized_manage();
        assert_eq!(
            calls.len(),
            5,
            "an id filter, a filter key, a title, a system and a delete"
        );
        for (element, command) in calls {
            let words: Vec<&str> = command.splitn(3, ' ').collect();
            let bytes = match (element, words.as_slice()) {
                (LIST_ENTRIES, ["entries", json]) => {
                    let dict = dict_of(json);
                    assert!(
                        args_within(&dict, &NONE).is_ok(),
                        "{element}: refused by more"
                    );
                    assert_eq!(
                        args_within(&dict, &MANAGE_ARGS),
                        Err(Status::InvalidArgument)
                    );
                    size(call("ListEntries").build(&(dict, 0u32, MAX_PAGE)))
                }
                (FIX_MATCH, ["fix", id, json]) => {
                    let dict = dict_of(json);
                    assert!(
                        args_within(&dict, &NONE).is_ok(),
                        "{element}: refused by more"
                    );
                    assert_eq!(
                        args_within(&dict, &MANAGE_ARGS),
                        Err(Status::InvalidArgument)
                    );
                    size(call("FixMatch").build(&(*id, dict)))
                }
                (SET_SYSTEM, ["set-system", system, json]) => {
                    size(call("SetSystem").build(&(too_many(json), *system)))
                }
                (DELETE, ["delete", json]) => size(call("Delete").build(&(too_many(json),))),
                _ => panic!("an unexpected call {element}"),
            };
            assert!(bytes > 1 << 20, "{element}: {bytes} bytes is not large");
            assert!(
                bytes < BUS_MESSAGE_MAX / 8,
                "{element}: {bytes} bytes nears the bus limit"
            );
        }
    }

    /// RUY-1796: the art check takes "" (`-`) and a valid token, and refuses a record without
    /// `art` of signature s (`?`), a token outside [0-9a-z]{1,16}, and a list without the ids.
    #[test]
    fn the_art_check_takes_only_empty_or_valid_tokens() {
        assert_eq!(
            art_tokens_valid("L", &format!("{ONE}:-|{SET3}:3f2a9c01"), &[ONE, SET3]),
            Ok(())
        );
        for bad in ["?", "UPPER", "a-b", "0123456789abcdef0"] {
            assert!(
                art_tokens_valid("L", &format!("{ONE}:{bad}"), &[ONE]).is_err(),
                "{bad}"
            );
        }
        assert!(art_tokens_valid("L", &format!("{ONE}:-"), &[ONE, SET3]).is_err());
        assert!(art_tokens_valid("L", "-", &[ONE]).is_err());
    }

    /// The scenario's collection is what the ROM cases expect: a multi-disc set of three whose
    /// record hash is its first disc's, a single file, the largest set and the one the not-found
    /// case removes, of the systems the cases name; no member name holds the peer's separator.
    #[test]
    fn the_rom_cases_use_the_scenarios_collection() {
        let s = scenario();
        let ids: Vec<&str> = s.entries.iter().map(|e| e.id.as_str()).collect();
        assert_eq!(
            ids,
            [SET3, ONE, BIG, GONE, DOOMED, FADED, ADRIFT, PALE, HEADERED, MYSTERY, COPY]
        );
        let count = |id: &str| rom(id).expect("there").members.len();
        assert_eq!(
            [
                count(SET3),
                count(ONE),
                count(BIG),
                count(GONE),
                count(DOOMED),
                count(FADED),
                count(ADRIFT),
                count(PALE),
                count(HEADERED),
                count(MYSTERY),
                count(COPY)
            ],
            [3, 1, ruya_ids::MAX_ENTRY_MEMBERS, 1, 1, 1, 1, 1, 1, 1, 1]
        );
        // The SetSystem case's entries: both need a system, COPY of ONE's bytes.
        let system = |id: &str| rom(id).expect("there").system;
        assert_eq!([system(MYSTERY), system(COPY)], ["", ""]);
        assert_eq!(primary_sha1(COPY), primary_sha1(ONE));
        // The art cases' entries (RUY-1798, RUY-1834): ONE, ADRIFT and PALE have a cover, FADED
        // none until the case delivers it; ADRIFT needs a system.
        let art = |id: &str| rom(id).expect("there").art.is_some();
        assert_eq!(
            [art(SET3), art(ONE), art(FADED), art(ADRIFT), art(PALE)],
            [false, true, false, true, true]
        );
        assert_eq!(rom(ADRIFT).expect("there").system, "");
        assert_eq!(rom(FADED).expect("there").system, "nes");
        assert_eq!(
            primary_sha1(SET3).expect("there"),
            sha1_hex(b"disc one"),
            "an m3u's record hash is its first disc's"
        );
        // The headered case's file has the header its `snes` rule finds (ADR-048 A23).
        let file = rom(HEADERED).expect("there").members[0].text.clone();
        let len = file.expect("inline").len() as u64;
        let systems = ruya_platform::mock::image_systems().expect("the image's file parses");
        let header = systems.header_len("snes", len);
        assert_eq!(header, HEADERED_HEADER.1 as u64);
        // The discs the ListRoms cases expect served (RUY-1590): the set's two, one elsewhere.
        let discs = |id: &str| rom(id).expect("there").discs;
        assert_eq!(
            [discs(SET3), discs(ONE), discs(BIG), discs(GONE)],
            [2, 1, 1, 1]
        );
        assert_eq!(rom(BIG).expect("there").system, SET3_SYSTEM);
        assert!(rom(MISSING).is_err());
        assert!(s
            .entries
            .iter()
            .flat_map(|e| &e.members)
            .all(|m| !m.name.contains('|')));
        let json = serde_json::to_string(&s).expect("serialises");
        assert_eq!(
            Scenario::parse(&json).expect("the mock loads it").entries,
            s.entries
        );
    }

    #[test]
    fn a_new_public_element_without_a_case_fails() {
        let mut members = ALL.to_vec();
        members.push("org.ruyaos.Platform1.Lifecycle.Extra");
        assert_eq!(
            coverage(&apis(&members)),
            Ok(vec![
                "no conformance case for org.ruyaos.Platform1.Lifecycle.Extra".to_owned()
            ])
        );
    }

    #[test]
    fn a_case_for_an_element_that_is_not_public_fails() {
        let problems = coverage(&apis(&ALL[..ALL.len() - 1])).expect("an apis.json");
        assert_eq!(
            problems,
            vec![format!(
                "a case covers {OPEN_ART}, which is not a public element"
            )]
        );
    }

    #[test]
    fn elements_of_other_files_are_not_this_runners() {
        let other = serde_json::json!([{
            "interface": "org.ruyaos.Other1", "member": "Do", "file": "api/dbus/org.ruyaos.Other1.xml"
        }]);
        let mut all: Vec<serde_json::Value> = serde_json::from_str(&apis(ALL)).expect("json");
        all.push(other[0].clone());
        assert_eq!(
            coverage(&serde_json::Value::Array(all).to_string()),
            Ok(Vec::new())
        );
        assert!(coverage("{").is_err());
    }

    #[test]
    fn the_scenario_parses_and_every_case_has_its_apps() {
        let json = serde_json::to_string(&scenario()).expect("serialises");
        let s = Scenario::parse(&json).expect("a valid scenario");
        assert_eq!(s.apps.len(), APPS + MANAGERS + SAVES_APPS);
        assert!(!s.apps.contains_key(UNSANDBOXED));
        // registered() and app() each take one; no case takes more than three.
        assert!(all().count() * 3 <= APPS, "{} cases", all().count());
        // The manager instances are the image's manager app, one source (RUY-1390); no case
        // takes more than two.
        let manager = manager_id(ROMS_MANAGE);
        assert!(!manager.is_empty(), "the image lists a manager app");
        let managers = s.apps.values().filter(|a| a.app_id == manager).count();
        assert_eq!(managers, MANAGERS);
        let manager_cases = all()
            .filter(|c| c.covers.iter().any(|e| e.contains(".RomsManage.")))
            .count();
        assert!(
            manager_cases * 2 <= MANAGERS,
            "{manager_cases} manager cases"
        );
        // So of the Saves app and its door's cases.
        let saves_app = manager_id(SAVES_MANAGE);
        assert!(!saves_app.is_empty(), "the image lists the Saves app");
        assert!(saves::CASES.len() * 2 <= SAVES_APPS);
        // The first profile is the admin the manager cases take; the second is standard.
        assert_eq!(s.admins, [PROFILE.to_owned()].into());
        assert!(s.profiles.iter().any(|p| p == OTHER_PROFILE));
    }

    #[test]
    fn the_numbers_the_cases_rely_on_are_the_contracts() {
        let xml = include_str!("../../../../../api/dbus/org.ruyaos.Platform1.xml");
        assert!(xml.contains(&format!("a burst of {} calls", CALLER_RATE.capacity)));
        assert!(xml.contains(&format!("already has {MAX_NAMES} registered connections")));
        assert!(xml.contains(&format!(
            "or {MAX_NAMES} other connections of this instance"
        )));
    }

    #[test]
    fn case_names_are_unique() {
        assert_eq!(covered().len(), all().count());
    }
}
