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
use ruya_platform::dbus::{BUS_NAME, OBJECT_PATH};
use ruya_platform::lifecycle::{KEY, MAX_NAMES};
use ruya_platform::limits::{CALLER_RATE, MAX_ROM_SCOPE};
use ruya_platform::mock::{
    sha1_hex, Scenario, ScenarioApp, ScenarioEntry, ScenarioMember, MOCK_BUS_NAME, MOCK_PATH,
};
use ruya_platform::Status;
use zbus::zvariant::OwnedValue;
use zbus::Connection;

use crate::docs::Docs;
use crate::peer::{Peer, PATIENCE};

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
/// The scenario's profiles: every app is the first one's; the second is for "not active".
const PROFILE: &str = "p1";
const OTHER_PROFILE: &str = "p2";
/// How many apps the scenario has (more than all cases take together).
const APPS: usize = 128;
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
        id: id.to_owned(),
        system: system.to_owned(),
        title: None,
        region: None,
        primary,
        discs,
        members,
    }
}

/// The collection: [`SET3`], [`ONE`], [`BIG`] and [`GONE`], every member's bytes inline.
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
    vec![
        rom_entry(SET3, SET3_SYSTEM, 1, 2, set),
        rom_entry(ONE, "nes", 0, 1, vec![member("Mock Cart.nes", "cart")]),
        rom_entry(BIG, "psx", 1, 1, big),
        rom_entry(GONE, "nes", 0, 1, vec![member("Gone.nes", "gone")]),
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

/// The record hash of the entry `id`: its primary member's SHA-1.
fn primary_sha1(id: &str) -> Result<String, String> {
    let e = rom(id)?;
    let m = e.members.get(e.primary).ok_or("no primary")?;
    Ok(sha1_hex(m.text.as_deref().unwrap_or_default().as_bytes()))
}

/// The scenario `run` needs the mock to load (`ruya-platform-conformance scenario`).
pub fn scenario() -> Scenario {
    Scenario {
        profile: PROFILE.into(),
        profiles: [PROFILE, OTHER_PROFILE].map(str::to_owned).into(),
        active: None,
        default_app: None,
        // No admin: an admin-only key is refused (the mock's Manage counts as the shell).
        admins: BTreeSet::new(),
        apps: (1..=APPS).map(|n| (app_name(n), app_of(n))).collect(),
        entries: entries(),
    }
}

pub struct Case {
    pub name: &'static str,
    /// The public elements this case calls or receives ("<interface>.<member>").
    pub covers: &'static [&'static str],
    pub run: fn(&mut Ctx) -> Result<(), String>,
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
    let covered: BTreeSet<String> = CASES
        .iter()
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
}

/// One app of the scenario, run as a peer process.
pub struct App {
    pub peer: Peer,
    pub name: String,
    pub app_id: String,
    pub scope: String,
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
        let app = app_of(n);
        let scope = instance_scope(&app.app_id, &app.instance).ok_or("no scope")?;
        Ok(App {
            peer: Peer::spawn(&app_name(n))?,
            name: app_name(n),
            app_id: app.app_id,
            scope,
        })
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
        body: &(impl serde::Serialize + zbus::zvariant::DynamicType),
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
        body: &(impl serde::Serialize + zbus::zvariant::DynamicType),
    ) -> Result<(String, Vec<T>), String>
    where
        T: serde::de::DeserializeOwned + zbus::zvariant::Type,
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
        if request.len() != 32 || !request.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(format!("RequestRomAccess gave the request id {request:?}"));
        }
        Ok(request.to_owned())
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

    /// A Roms command of the app on its connection 0, whose reply starts with a status: that
    /// status checked against `element`'s, the rest returned.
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

    /// The requests waiting for the player (Manage.ListAccessRequests): (request, app, scope).
    fn waiting(&self) -> Result<Vec<(String, String, String)>, String> {
        let (status, list) =
            self.listed::<HashMap<String, OwnedValue>>("ListAccessRequests", &())?;
        if status != Status::Ok.as_str() {
            return Err(format!("ListAccessRequests: {status}"));
        }
        let text = |r: &HashMap<String, OwnedValue>, k: &str| {
            r.get(k)
                .and_then(|v| <&str>::try_from(&**v).ok())
                .unwrap_or_default()
                .to_owned()
        };
        Ok(list
            .iter()
            .map(|r| (text(r, "request"), text(r, "app"), text(r, "scope")))
            .collect())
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
        let got = self.call(MOCK_BUS_NAME, MOCK_PATH, MOCK, "RemoveEntry", &(id,))?;
        if got == Status::Ok.as_str() {
            Ok(())
        } else {
            Err(format!("RemoveEntry {id}: {got}"))
        }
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

async fn call(
    conn: &Connection,
    dest: &str,
    path: &str,
    iface: &str,
    member: &str,
    body: &(impl serde::Serialize + zbus::zvariant::DynamicType),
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

pub const CASES: &[Case] = &[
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
            let app = ctx.app()?;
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
            if ctx.choices_of(&app)?.is_empty() {
                Ok(())
            } else {
                Err("a refused roms.manage was written".into())
            }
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
            let mut app = ctx.app()?;
            app.peer.open()?;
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
            // A set opens whole: every member, in the entry's order, each a regular file opened
            // read-only that does not reopen for writing, with the scenario's bytes.
            ctx.opens_whole(&mut app, SET3)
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
    // ---- the launch record's end (RUY-1630, ADR-048 A15 amendment e) ----
    Case {
        name: "the-launch-end-takes-the-launch-rom-only",
        covers: &[HELD, LIST_ROMS, OPEN_ROM],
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
        name: "open-rom-art-is-not-built-yet",
        covers: &[OPEN_ART],
        run: |ctx| {
            let mut app = ctx.app()?;
            app.peer.open()?;
            let got = app.peer.command(&format!("art 0 {SET3}"))?;
            if got == "error org.freedesktop.DBus.Error.UnknownMethod" {
                Ok(())
            } else {
                Err(format!("OpenRomArt answered {got:?}; it is declared only"))
            }
        },
    },
    Case {
        name: "rom-request-reveals-nothing",
        covers: &[REQUEST, RESPONSE],
        run: |ctx| {
            // An owned and an absent SHA-1 with the key unset, and an owned one with a stored
            // no: each request opens alike, none ends with anything but "cancelled", and the door
            // asks the collection nothing (ADR-048 A11 point 1).
            let (mut owned, mut absent, mut denied) = (ctx.app()?, ctx.app()?, ctx.app()?);
            for a in [&mut owned, &mut absent, &mut denied] {
                a.peer.open()?;
            }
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
            let mut app = ctx.app()?;
            app.peer.open()?;
            let pick = r#"{"system":"psx"}"#;
            ctx.granted(&mut app, "pick", pick, "once", &[BIG])?;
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
            let mut held = ctx.app()?;
            held.peer.open()?;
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
            let mut app = ctx.app()?;
            app.peer.open()?;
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
];

/// The elements each case covers, by name.
#[cfg(test)]
fn covered() -> std::collections::BTreeMap<&'static str, &'static [&'static str]> {
    CASES.iter().map(|c| (c.name, c.covers)).collect()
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

    const ALL: &[&str] = &[
        REGISTER, SAVE_DONE, BACKGROUND, RESUME, STOPPING, REQUEST, CANCEL, RESPONSE, LIST_ROMS,
        OPEN_ROM, HELD, OPEN_ART,
    ];

    #[test]
    fn every_lifecycle_and_roms_element_has_a_case() {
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
                .map(|(k, v)| (k, OwnedValue::try_from(v).expect("no fds")))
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

    /// The scenario's collection is what the ROM cases expect: a multi-disc set of three whose
    /// record hash is its first disc's, a single file, the largest set and the one the not-found
    /// case removes, of the systems the cases name; no member name holds the peer's separator.
    #[test]
    fn the_rom_cases_use_the_scenarios_collection() {
        let s = scenario();
        let ids: Vec<&str> = s.entries.iter().map(|e| e.id.as_str()).collect();
        assert_eq!(ids, [SET3, ONE, BIG, GONE]);
        let count = |id: &str| rom(id).expect("there").members.len();
        assert_eq!(
            [count(SET3), count(ONE), count(BIG), count(GONE)],
            [3, 1, ruya_ids::MAX_ENTRY_MEMBERS, 1]
        );
        assert_eq!(
            primary_sha1(SET3).expect("there"),
            sha1_hex(b"disc one"),
            "an m3u's record hash is its first disc's"
        );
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
        assert_eq!(s.apps.len(), APPS);
        assert!(!s.apps.contains_key(UNSANDBOXED));
        // registered() and app() each take one; no case takes more than three.
        assert!(CASES.len() * 3 <= APPS, "{} cases", CASES.len());
    }

    #[test]
    fn the_numbers_the_cases_rely_on_are_the_contracts() {
        let xml = include_str!("../../../../../api/dbus/org.ruyaos.Platform1.xml");
        assert!(xml.contains(&format!("a burst of {} calls", CALLER_RATE.capacity)));
        assert!(xml.contains(&format!("already has {MAX_NAMES} registered connections")));
    }

    #[test]
    fn case_names_are_unique() {
        assert_eq!(covered().len(), CASES.len());
    }
}
