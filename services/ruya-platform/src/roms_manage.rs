//! The manager door's pure core (`org.ruyaos.Platform1.RomsManage`, ADR-048 A12 and A12.1; the
//! D-Bus surface, the bus policy, the mock and the conformance cases are M2). The ROM Manager
//! app reads and changes the console's collection through it.
//!
//! - **Who gets in**, in this order on every call: the caller's identity and rate
//!   (`Platform::identify_caller`, the active profile only), the admission list (the app ids of
//!   [`MANAGER_APPS_FILE`], [`ManagerApps`]), never a guest (temporary, or a kept profile with
//!   the guest role), then `roms.manage` (allowed while unset; an admin may deny it per
//!   profile), then the role ([`Op::admin_only`]), and only then the arguments: an app that is not
//!   admitted learns nothing of what it sent. Every refusal is `not-allowed`.
//! - **Requests** ([`request`]): `start-import` and `delete` (and `play`, declared but not built)
//!   return `(status, request)` at once; the shell shows its card over the frozen app, executes
//!   the action itself through GameData1 and answers ([`answer`]); the app hears
//!   `ManageResponse(request, status, job)`, never before its call replied ([`replied`]). One
//!   request per instance across both ROM doors (`busy`, `roms::instance_busy`). A request ends
//!   with the shell's answer, its instance, its profile, [`REQUEST_FOR`] or a deny of
//!   `roms.manage` (`cancelled`, the shell told). There is no app-side cancel in v1.
//! - **Direct calls** forward to GameData1 ([`GameDataManage`]); FixMatch and SetSetting are an
//!   admin's. Who may cancel which job is GameData1's rule (A12.1 point 5): the door checks
//!   admission and guest only and keeps no job map. Sets are one entry: the door checks the
//!   entry ids' form, that they are distinct and at most [`MAX_PAGE`]; all or nothing is the
//!   executor's (GameData1).
//! - **No path, no volume**: every record and id is opaque (A12 point 2); the record keys are the
//!   constants below, and a job record is rebuilt from [`JOB_KEYS`] alone ([`job_record`]).
//!
//! The forwarded flows take the core's lock only between the GameData1 calls, never across one.

use std::any::Any;
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::sync::Mutex;
use std::time::Instant;

use ruya_flatpak::valid_app_id;
use ruya_ids::valid_entry_id;
use ruya_systems::Systems;

use crate::capabilities::{State, ROMS_MANAGE};
use crate::door::{arg, with, Gate, Platform};
use crate::gamedata::{
    Fix, GameDataManage, GameDataStatus, ManageFilter, Record, RecordValue, Setting, SystemCount,
};
use crate::identity::{Caller, Identity};
use crate::limits::{
    MAX_CANDIDATES, MAX_JOB_ID, MAX_MATCH, MAX_PAGE, MAX_QUERY, MAX_REQUEST, MAX_ROM_ID,
    MAX_SETTING, REQUEST_FOR,
};
use crate::registry::Handler;
use crate::roms::{
    self, instance, system_id, ArgValue, Args, Instance, Outbox, Outgoing, RequestIds,
};
use crate::Status;

pub const INTERFACE: &str = "org.ruyaos.Platform1.RomsManage";

/// The image's admission list: one app id per line, `#` comments (owner 2026-11-29: first-party
/// apps only in v1).
pub const MANAGER_APPS_FILE: &str = "/usr/share/ruyaos/platform/manager-apps";

/// The console's own collection, the one location of v1 (A12.1 point 1).
pub const INTERNAL: &str = "internal";

// ---- the records' keys (A12.8, A12.1); M2's XML blocks must list exactly these ----

/// ManageEntry (`ListEntries`): the ROM record (`roms::ROM_KEYS`) and the manager's keys.
pub const ENTRY_KEYS: &[&str] = &[
    "id",
    "title",
    "system",
    "region",
    "hashes",
    "members",
    "available",
    "location",
    "identified",
    "match",
    "added",
    "missing",
];
/// Location (`ListLocations`, forwarded unchanged).
pub const LOCATION_KEYS: &[&str] = &["id", "name", "kind", "present", "entries", "bytes", "free"];
/// Candidate (`Candidates`).
pub const CANDIDATE_KEYS: &[&str] = &["match", "title", "system", "region"];
/// Settings (`GetSettings`).
pub const SETTINGS_KEYS: &[&str] = &["artwork"];
/// ManageJob (`ListJobs`, `JobChanged`): the one allow-list with each key's signature, shared
/// with ruya-gamedata (A12.1 point 5).
pub use ruya_jobs::record::ROM_JOB_KEYS as JOB_KEYS;
/// The job kinds the door serves.
pub use ruya_jobs::record::ROM_JOB_KINDS as JOB_KINDS;
/// ManageRequest (`ListAccessRequests`' manage requests, `ManageRequested`'s arguments).
pub const MANAGE_REQUEST_KEYS: &[&str] = &["request", "profile", "app", "action", "args"];

/// `ListEntries`' `state` filter.
const ENTRY_STATES: &[&str] = &["unidentified", "needs-system", "unavailable"];

// ---- the admission list ----

/// The app ids the manager door admits.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ManagerApps(BTreeSet<String>);

impl ManagerApps {
    /// The file's text: one app id per line, blank lines and `#` lines skipped. Any other line
    /// that is not an app id fails the whole file (fail closed: the caller admits nobody).
    pub fn parse(text: &str) -> Result<ManagerApps, String> {
        let mut apps = BTreeSet::new();
        for (n, line) in text.lines().enumerate() {
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            if !valid_app_id(line) {
                return Err(format!("line {}: not an app id", n + 1));
            }
            apps.insert(line.to_owned());
        }
        Ok(ManagerApps(apps))
    }

    /// The file at `path`; unreadable or invalid is an error (the caller logs it once and admits
    /// nobody).
    pub fn read(path: &Path) -> Result<ManagerApps, String> {
        let text =
            std::fs::read_to_string(path).map_err(|err| format!("{}: {err}", path.display()))?;
        ManagerApps::parse(&text).map_err(|err| format!("{}: {err}", path.display()))
    }

    pub fn contains(&self, app_id: &str) -> bool {
        self.0.contains(app_id)
    }
}

// ---- roles and actions ----

/// What a call does, for the role table (A12 point 3 with A12.1). Reads and `CancelJob` are no
/// `Op`: any admitted caller may make them (GameData1 decides whose job is cancelled).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Op {
    StartImport,
    Delete,
    /// Declared, not built (A12.1 point 2).
    Play,
    /// Reserved until in-place locations exist (RUY-1155).
    Move,
    RemoveLocation,
    AddLocation,
    FixMatch,
    SetSetting,
}

impl Op {
    pub const ALL: [Op; 8] = [
        Op::StartImport,
        Op::Delete,
        Op::Play,
        Op::Move,
        Op::RemoveLocation,
        Op::AddLocation,
        Op::FixMatch,
        Op::SetSetting,
    ];

    /// Only an admin may: every console-wide change but an import and a launch.
    pub fn admin_only(self) -> bool {
        !matches!(self, Op::StartImport | Op::Play)
    }

    /// The request's `action`; `None` for a direct call.
    pub fn action(self) -> Option<&'static str> {
        Some(match self {
            Op::StartImport => "start-import",
            Op::Delete => "delete",
            Op::Play => "play",
            Op::Move => "move",
            Op::RemoveLocation => "remove-location",
            Op::AddLocation => "add-location",
            Op::FixMatch | Op::SetSetting => return None,
        })
    }
}

/// A request as the app sent it, before its arguments are read (after admission and role).
#[derive(Debug, Clone, Copy)]
pub enum Asked<'a> {
    /// `StartImport(args)`: `location`, the copy target, default [`INTERNAL`].
    StartImport(&'a Args),
    /// `Delete(ids)`.
    Delete(&'a [String]),
    /// `Play(id)`.
    Play(&'a str),
}

impl Asked<'_> {
    fn op(&self) -> Op {
        match self {
            Asked::StartImport(_) => Op::StartImport,
            Asked::Delete(_) => Op::Delete,
            Asked::Play(_) => Op::Play,
        }
    }

    fn parse(&self) -> Result<Action, Status> {
        match self {
            Asked::StartImport(args) => {
                if args.keys().any(|k| k != "location") {
                    return Err(Status::InvalidArgument);
                }
                let location = match args.get("location") {
                    None => INTERNAL.to_owned(),
                    Some(ArgValue::Str(s)) => location_id(s)?,
                    Some(_) => return Err(Status::InvalidArgument),
                };
                Ok(Action::StartImport { location })
            }
            Asked::Delete(ids) => Ok(Action::Delete {
                ids: entry_ids(ids)?,
            }),
            Asked::Play(id) => Ok(Action::Play { id: entry_id(id)? }),
        }
    }
}

/// A request's action with its checked arguments.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    StartImport { location: String },
    Delete { ids: Vec<String> },
    Play { id: String },
}

impl Action {
    fn op(&self) -> Op {
        match self {
            Action::StartImport { .. } => Op::StartImport,
            Action::Delete { .. } => Op::Delete,
            Action::Play { .. } => Op::Play,
        }
    }

    pub fn name(&self) -> &'static str {
        self.op().action().unwrap_or_default()
    }

    /// The arguments, every key written (a default included): what the shell is shown.
    pub fn args(&self) -> Args {
        let s = |v: &str| ArgValue::Str(v.to_owned());
        let mut args = Args::new();
        match self {
            Action::StartImport { location } => {
                args.insert("location".into(), s(location));
            }
            Action::Delete { ids } => {
                args.insert("ids".into(), ArgValue::Strs(ids.clone()));
            }
            Action::Play { id } => {
                args.insert("id".into(), s(id));
            }
        }
        args
    }
}

fn entry_id(id: &str) -> Result<String, Status> {
    let id = arg(id, MAX_ROM_ID)?;
    if valid_entry_id(id) {
        Ok(id.to_owned())
    } else {
        Err(Status::InvalidArgument)
    }
}

/// One to [`MAX_PAGE`] distinct entry ids (a set is one id).
fn entry_ids(ids: &[String]) -> Result<Vec<String>, Status> {
    let distinct: BTreeSet<&String> = ids.iter().collect();
    if ids.is_empty()
        || ids.len() > MAX_PAGE as usize
        || distinct.len() != ids.len()
        || !ids.iter().all(|id| valid_entry_id(id))
    {
        return Err(Status::InvalidArgument);
    }
    Ok(ids.to_vec())
}

/// A location id: `internal`, or 32 lowercase hex from ruya-ids (the entry ids' form; A12
/// point 2). Never a path or a volume.
fn location_id(s: &str) -> Result<String, Status> {
    let s = arg(s, MAX_ROM_ID)?;
    if s == INTERNAL || valid_entry_id(s) {
        Ok(s.to_owned())
    } else {
        Err(Status::InvalidArgument)
    }
}

/// `ListEntries`' filter: an unknown key, a value of another type or form is
/// `invalid-argument`.
fn manage_filter(args: &Args, systems: Option<&Systems>) -> Result<ManageFilter, Status> {
    let mut filter = ManageFilter::default();
    for (key, value) in args {
        match (key.as_str(), value) {
            ("system", ArgValue::Str(s)) => filter.system = Some(system_id(s, systems)?),
            ("ids", ArgValue::Strs(ids)) => filter.ids = Some(entry_ids(ids)?),
            ("location", ArgValue::Str(s)) => filter.location = Some(location_id(s)?),
            ("state", ArgValue::Str(s)) if ENTRY_STATES.contains(&s.as_str()) => {
                filter.state = Some(s.clone())
            }
            _ => return Err(Status::InvalidArgument),
        }
    }
    Ok(filter)
}

impl Fix {
    /// `FixMatch`'s `fix`: exactly one of `match`, `system` or `title`, a string.
    fn parse(fix: &Args, systems: Option<&Systems>) -> Result<Fix, Status> {
        let mut pairs = fix.iter();
        let (Some((key, ArgValue::Str(value))), None) = (pairs.next(), pairs.next()) else {
            return Err(Status::InvalidArgument);
        };
        match key.as_str() {
            "match" => Ok(Fix::Match(arg(value, MAX_MATCH)?.to_owned())),
            "system" => Ok(Fix::System(system_id(value, systems)?)),
            "title" => Ok(Fix::Title(arg(value, MAX_QUERY)?.to_owned())),
            _ => Err(Status::InvalidArgument),
        }
    }
}

impl Setting {
    /// `SetSetting(key, value)`: a key of [`SETTINGS_KEYS`] with a value of its type.
    fn parse(key: &str, value: &ArgValue) -> Result<Setting, Status> {
        match (arg(key, MAX_SETTING)?, value) {
            ("artwork", ArgValue::Bool(b)) => Ok(Setting::Artwork(*b)),
            _ => Err(Status::InvalidArgument),
        }
    }
}

/// A job record as the door serves it: a job of a served kind, rebuilt from [`JOB_KEYS`] alone;
/// a key of the wrong type is dropped. `None` for a job of another kind.
pub fn job_record<V: RecordValue>(mut record: Record<V>) -> Option<Record<V>> {
    let kind = record.get("kind").and_then(|v| v.text())?;
    if !JOB_KINDS.contains(&kind) {
        return None;
    }
    Some(
        JOB_KEYS
            .iter()
            .filter_map(|(key, sig)| {
                record
                    .remove(*key)
                    .filter(|v| v.signature() == *sig)
                    .map(|v| ((*key).to_owned(), v))
            })
            .collect(),
    )
}

// ---- the gate ----

/// Is the caller admitted for `op` (`None`: a read or `CancelJob`)? The order is the module's.
fn admit(
    door: &mut Platform,
    caller: &Caller<'_>,
    op: Option<Op>,
    now: Instant,
) -> Result<Identity, Status> {
    let who = door.identify_caller(caller, Gate::ActiveProfile, now)?;
    if !door.is_manager_app(&who.app_id) {
        return Err(Status::NotAllowed);
    }
    // Before the key: with its default allow a guest would pass it.
    if door.plays_as_guest(&who.profile) {
        return Err(Status::NotAllowed);
    }
    if door.use_states(&who, &[ROMS_MANAGE])?[0] != State::Allow {
        return Err(Status::NotAllowed);
    }
    if op.is_some_and(Op::admin_only) && !door.is_admin(&who.profile) {
        return Err(Status::NotAllowed);
    }
    Ok(who)
}

// ---- the request machine ----

#[derive(Debug)]
struct Request {
    who: Identity,
    action: Action,
    until: Instant,
    /// Its place among both ROM doors' requests (`Platform::next_sequence`).
    seq: u64,
}

/// A manage request the shell has to answer (`ManageRequested`, `ListAccessRequests`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ManagePending {
    /// Its place among both ROM doors' requests (`roms::Pending::seq`).
    pub seq: u64,
    pub request: String,
    pub profile: String,
    pub app: String,
    pub action: String,
    pub args: Args,
}

/// What the adapter sends ([`drain`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Notice {
    /// `ManageResponse(request, status, job)`, unicast to `names`, the instance's connections.
    Response {
        names: Vec<String>,
        request: String,
        status: Status,
        job: String,
    },
    /// `Manage.ManageRequested`, to the shell.
    Requested(ManagePending),
    /// `Manage.ManageClosed(request)`, to the shell: the request ended without its answer.
    Closed(String),
}

#[derive(Debug)]
enum Out {
    Response {
        instance: Instance,
        request: String,
        status: Status,
        job: String,
    },
    Requested(ManagePending),
    Closed(String),
}

impl Outgoing for Out {
    fn response_to(&self) -> Option<&str> {
        match self {
            Out::Response { request, .. } => Some(request),
            Out::Requested(_) | Out::Closed(_) => None,
        }
    }
}

/// The statuses the shell may answer a request with (`ManageResponse`, A12 point 7): the
/// door's own (`not-an-app`, `rate-limited`) are never an answer.
const ANSWERS: &[Status] = &[
    Status::Ok,
    Status::Cancelled,
    Status::NotAllowed,
    Status::InvalidArgument,
    Status::NotFound,
    Status::Busy,
    Status::Unavailable,
    Status::Failed,
];

/// The manager door's state, a hooks-only capability of the registry.
#[derive(Debug, Default)]
pub struct RomsManage {
    requests: BTreeMap<String, Request>,
    /// A response waits there until the request's call replied its id ([`replied`]).
    outbox: Outbox<Out>,
    ids: RequestIds,
}

fn pending_of(request: &str, r: &Request) -> ManagePending {
    ManagePending {
        seq: r.seq,
        request: request.to_owned(),
        profile: r.who.profile.clone(),
        app: r.who.app_id.clone(),
        action: r.action.name().to_owned(),
        args: r.action.args(),
    }
}

impl RomsManage {
    fn open(&mut self, who: &Identity, action: Action, seq: u64, now: Instant) -> String {
        let mut request = self.ids.next();
        while self.requests.contains_key(&request) {
            request = self.ids.next();
        }
        let r = Request {
            who: who.clone(),
            action,
            until: now + REQUEST_FOR,
            seq,
        };
        self.outbox.push(Out::Requested(pending_of(&request, &r)));
        self.outbox.opened(&request);
        self.requests.insert(request.clone(), r);
        request
    }

    fn respond(&mut self, request: &str, status: Status, job: &str) {
        let Some(r) = self.requests.remove(request) else {
            return;
        };
        eprintln!(
            "ruya-platform: {} {} manage request {request} ({}): {}",
            r.who.profile,
            r.who.scope,
            r.action.name(),
            status.as_str()
        );
        self.outbox.push(Out::Response {
            instance: instance(&r.who),
            request: request.to_owned(),
            status,
            job: job.to_owned(),
        });
    }

    /// The request ends without the shell's answer: `cancelled`, and the shell is told (it was
    /// shown every request).
    fn close(&mut self, request: &str) {
        if self.requests.contains_key(request) {
            self.respond(request, Status::Cancelled, "");
            self.outbox.push(Out::Closed(request.to_owned()));
        }
    }

    fn close_where(&mut self, gone: impl Fn(&Identity) -> bool) {
        let ended: Vec<String> = self
            .requests
            .iter()
            .filter(|(_, r)| gone(&r.who))
            .map(|(id, _)| id.clone())
            .collect();
        for request in ended {
            self.close(&request);
        }
    }
}

impl Handler for RomsManage {
    fn profile_gone(&mut self, profile: &str) {
        self.close_where(|who| who.profile == profile);
    }
    fn instance_ended(&mut self, profile: &str, scope: &str) {
        self.close_where(|who| who.profile == profile && who.scope == scope);
    }
    /// A deny of `roms.manage` ends that app's open requests in that profile.
    fn withdrawn(&mut self, profile: &str, app_id: &str, key: &str) {
        if key == ROMS_MANAGE {
            self.close_where(|who| who.profile == profile && who.app_id == app_id);
        }
    }
    fn as_any_mut(&mut self) -> &mut dyn Any {
        self
    }
}

fn handler(door: &mut Platform) -> Result<&mut RomsManage, Status> {
    door.registry_mut()
        .handler_mut::<RomsManage>(INTERFACE)
        .ok_or(Status::Failed)
}

/// Has the instance a manage request open (`roms::instance_busy` asks both doors)?
pub(crate) fn has_open(door: &mut Platform, inst: &Instance) -> bool {
    handler(door).is_ok_and(|m| m.requests.values().any(|r| instance(&r.who) == *inst))
}

/// A request from `caller` (`StartImport`, `Delete`, `Play`): its id, or the status it is refused
/// with. No GameData1 call; the shell is told at the next [`drain`].
pub fn request(
    door: &mut Platform,
    caller: &Caller<'_>,
    asked: Asked<'_>,
    now: Instant,
) -> Result<String, Status> {
    let who = admit(door, caller, Some(asked.op()), now)?;
    let action = asked.parse()?;
    if roms::instance_busy(door, &instance(&who)) {
        return Err(Status::Busy);
    }
    let seq = door.next_sequence();
    Ok(handler(door)?.open(&who, action, seq, now))
}

/// The request's call sent its reply with `request`'s id: its response may go out with the next
/// [`drain`].
pub fn replied(door: &mut Platform, request: &str) {
    if let Ok(m) = handler(door) {
        m.outbox.replied(request);
    }
}

/// `Manage.AnswerManage(request, status, job)` from the shell or root (the adapter checked it may
/// manage): the request ends with `status` and, for an `ok` `start-import`, the job the shell
/// started (A12.1 point 4: else `job` is ""). An unknown request, a status that is no answer or
/// a job that does not fit is `invalid-argument` and the request stays open.
pub fn answer(door: &mut Platform, request: &str, status: &str, job: &str) -> Status {
    let Ok(request) = arg(request, MAX_REQUEST) else {
        return Status::InvalidArgument;
    };
    let Some(status) = ANSWERS.iter().copied().find(|s| s.as_str() == status) else {
        return Status::InvalidArgument;
    };
    let m = match handler(door) {
        Ok(m) => m,
        Err(status) => return status,
    };
    let Some(r) = m.requests.get(request) else {
        return Status::InvalidArgument;
    };
    let carries_job = status == Status::Ok && r.action.op() == Op::StartImport;
    let fits = if carries_job {
        arg(job, MAX_JOB_ID).is_ok()
    } else {
        job.is_empty()
    };
    if !fits {
        return Status::InvalidArgument;
    }
    m.respond(request, status, job);
    Status::Ok
}

/// What the adapter sends now: every response (to the instance's connections as they are now),
/// request and closed notice since the last drain, in order; a response whose request's id was
/// not replied yet stays for a later drain.
pub fn drain(door: &mut Platform) -> Vec<Notice> {
    let out = match handler(door) {
        Ok(m) => m.outbox.ready(),
        Err(_) => return Vec::new(),
    };
    out.into_iter()
        .map(|o| match o {
            Out::Response {
                instance: (profile, scope),
                request,
                status,
                job,
            } => Notice::Response {
                names: door.names_of(&profile, &scope),
                request,
                status,
                job,
            },
            Out::Requested(p) => Notice::Requested(p),
            Out::Closed(r) => Notice::Closed(r),
        })
        .collect()
}

/// The open manage requests, oldest first (`seq`): `ListAccessRequests` merges them with
/// `roms::list_access_requests` by `seq`.
pub fn list_manage_requests(door: &mut Platform) -> Result<Vec<ManagePending>, Status> {
    let mut open: Vec<ManagePending> = handler(door)?
        .requests
        .iter()
        .map(|(id, r)| pending_of(id, r))
        .collect();
    open.sort_by_key(|p| p.seq);
    Ok(open)
}

/// Ends every request whose time ran out at `now` (`cancelled`, the shell told).
pub fn expire(door: &mut Platform, now: Instant) {
    if let Ok(m) = handler(door) {
        let late: Vec<String> = m
            .requests
            .iter()
            .filter(|(_, r)| r.until <= now)
            .map(|(id, _)| id.clone())
            .collect();
        for request in late {
            m.close(&request);
        }
    }
}

/// When the next request runs out, for the adapter's timer.
pub fn next_deadline(door: &mut Platform) -> Option<Instant> {
    handler(door).ok()?.requests.values().map(|r| r.until).min()
}

// ---- the forwarded calls ----

/// GameData1's refusal as the door's status (A12 point 7); an unknown one is `failed`.
fn forwarded(status: GameDataStatus) -> Status {
    match status {
        GameDataStatus::InvalidArgument => Status::InvalidArgument,
        GameDataStatus::NotFound => Status::NotFound,
        GameDataStatus::Ok | GameDataStatus::Failed => Status::Failed,
    }
}

/// The gate, then `check` on the door (the arguments), under the core's lock; never across the
/// GameData1 call that follows.
fn begin<T>(
    core: &Mutex<Platform>,
    caller: &Caller<'_>,
    op: Option<Op>,
    now: Instant,
    check: impl FnOnce(&Platform) -> Result<T, Status>,
) -> Result<T, Status> {
    with(core, |door| {
        admit(door, caller, op, now)?;
        check(door)
    })
    .ok_or(Status::Failed)?
}

fn status_of(answer: Result<(), Status>) -> Status {
    answer.err().unwrap_or(Status::Ok)
}

/// `ListEntries(filter, offset, limit)`: a page of at most [`MAX_PAGE`] ManageEntry records.
pub async fn list_entries<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    filter: &Args,
    offset: u32,
    limit: u32,
    now: Instant,
) -> Result<Vec<Record<G::Value>>, Status> {
    let filter = begin(core, caller, None, now, |door| {
        manage_filter(filter, door.systems())
    })?;
    let limit = limit.min(MAX_PAGE);
    if limit == 0 {
        return Ok(Vec::new());
    }
    gd.manage_list(&filter, offset, limit)
        .await
        .map_err(forwarded)
}

/// `ListSystems()`: (id, name, entries, bytes) per system.
pub async fn list_systems<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    now: Instant,
) -> Result<Vec<SystemCount>, Status> {
    begin(core, caller, None, now, |_| Ok(()))?;
    gd.manage_systems().await.map_err(forwarded)
}

/// `Candidates(id, query)`: at most [`MAX_CANDIDATES`] Candidate records; an empty query asks
/// for the best guesses.
pub async fn candidates<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    id: &str,
    query: &str,
    now: Instant,
) -> Result<Vec<Record<G::Value>>, Status> {
    let id = begin(core, caller, None, now, |_| {
        if !query.is_empty() {
            arg(query, MAX_QUERY)?;
        }
        entry_id(id)
    })?;
    let mut found = gd.candidates(&id, query).await.map_err(forwarded)?;
    found.truncate(MAX_CANDIDATES);
    Ok(found)
}

/// `FixMatch(id, fix)`, an admin's: exactly one of `match`, `system` or `title`.
pub async fn fix_match<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    id: &str,
    fix: &Args,
    now: Instant,
) -> Status {
    let checked = begin(core, caller, Some(Op::FixMatch), now, |door| {
        Ok((entry_id(id)?, Fix::parse(fix, door.systems())?))
    });
    let (id, fix) = match checked {
        Ok(checked) => checked,
        Err(status) => return status,
    };
    status_of(gd.fix_match(&id, &fix).await.map_err(forwarded))
}

/// `GetSettings()`: the Settings record.
pub async fn get_settings<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    now: Instant,
) -> Result<Record<G::Value>, Status> {
    begin(core, caller, None, now, |_| Ok(()))?;
    gd.get_settings().await.map_err(forwarded)
}

/// `SetSetting(key, value)`, an admin's.
pub async fn set_setting<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    key: &str,
    value: &ArgValue,
    now: Instant,
) -> Status {
    match begin(core, caller, Some(Op::SetSetting), now, |_| {
        Setting::parse(key, value)
    }) {
        Ok(setting) => status_of(gd.set_setting(setting).await.map_err(forwarded)),
        Err(status) => status,
    }
}

/// `ListJobs()`: the jobs of the served kinds, each rebuilt from [`JOB_KEYS`] ([`job_record`]).
pub async fn list_jobs<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    now: Instant,
) -> Result<Vec<Record<G::Value>>, Status> {
    begin(core, caller, None, now, |_| Ok(()))?;
    let jobs = gd.list_jobs().await.map_err(forwarded)?;
    Ok(jobs.into_iter().filter_map(job_record).collect())
}

/// `CancelJob(id)`: whose job may be cancelled is GameData1's rule; the door admits and
/// forwards.
pub async fn cancel_job<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    id: &str,
    now: Instant,
) -> Status {
    match begin(core, caller, None, now, |_| {
        Ok(arg(id, MAX_JOB_ID)?.to_owned())
    }) {
        Ok(id) => status_of(gd.cancel_job(&id).await.map_err(forwarded)),
        Err(status) => status,
    }
}

/// `ImportAvailable()`: whether a removable volume is mounted (nothing is read).
pub async fn import_available<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    now: Instant,
) -> Result<bool, Status> {
    begin(core, caller, None, now, |_| Ok(()))?;
    gd.import_available().await.map_err(forwarded)
}

/// `ListLocations()`: the Location records, forwarded unchanged (A12.1 point 1).
pub async fn list_locations<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    now: Instant,
) -> Result<Vec<Record<G::Value>>, Status> {
    begin(core, caller, None, now, |_| Ok(()))?;
    gd.list_locations().await.map_err(forwarded)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::door::tests::{App, World, APP};
    use crate::door::{Directory, Manager};
    use crate::gamedata::fake::{entry, FakeManage, FakeValue};
    use crate::roms::{Roms, INTERFACE as ROMS};
    use futures_lite::future::block_on;
    use std::sync::Arc;
    use std::time::Duration;

    const MANAGER: &str = "org.ruyaos.RomManager";

    /// The door with both ROM doors registered and `MANAGER` admitted: p1 an admin (active), p2
    /// standard, p3 a kept profile with the guest role, g1 a temporary guest.
    struct T {
        core: Arc<Mutex<Platform>>,
        gd: FakeManage,
        now: Instant,
        _dir: tempfile::TempDir,
    }

    fn profiles() -> Directory {
        Directory::of(
            [("p1", "admin"), ("p2", "standard"), ("p3", "guest")],
            ["g1"],
        )
    }

    /// Apps of `(n, app, instance)`; profile `pg1` is uid 1004 (the temporary guest).
    fn setup(apps: &[(u32, &str, &str)]) -> (T, Vec<App>) {
        let mut w = World::new();
        w.users.0.insert(1004, "ruya-g1".into());
        let apps = apps.iter().map(|(n, a, i)| w.app(*n, a, i)).collect();
        let f = w.door();
        let mut door = f
            .door
            .with_manager_apps(ManagerApps::parse(MANAGER).expect("parses"));
        door.registry_mut()
            .register_hooks(ROMS, Box::<Roms>::default())
            .expect("registers");
        door.registry_mut()
            .register_hooks(INTERFACE, Box::<RomsManage>::default())
            .expect("registers");
        door.follow_profiles(profiles(), "p1", f.now);
        let t = T {
            core: Arc::new(Mutex::new(door)),
            gd: FakeManage::default(),
            now: f.now,
            _dir: f.dir,
        };
        (t, apps)
    }

    impl T {
        fn door(&self) -> std::sync::MutexGuard<'_, Platform> {
            self.core.lock().expect("core")
        }

        fn active(&self, profile: &str) {
            let now = self.now;
            self.door().follow_profiles(profiles(), profile, now);
        }

        /// A request as the adapter runs it: the call, then its reply sent (`replied`).
        fn ask(&self, a: &App, asked: Asked<'_>) -> Result<String, Status> {
            self.ask_at(a, asked, self.now)
        }

        fn ask_at(&self, a: &App, asked: Asked<'_>, now: Instant) -> Result<String, Status> {
            let mut door = self.door();
            let opened = request(&mut door, &a.caller(), asked, now);
            if let Ok(id) = &opened {
                replied(&mut door, id);
            }
            opened
        }

        fn notices(&self) -> Vec<Notice> {
            drain(&mut self.door())
        }

        fn deny(&self, profile: &str, app: &str) {
            assert_eq!(
                self.door()
                    .set_permission(profile, app, ROMS_MANAGE, false, Manager::Root),
                Status::Ok
            );
        }

        fn jobs(&self, a: &App) -> Result<Vec<Record<FakeValue>>, Status> {
            block_on(list_jobs(&self.core, &self.gd, &a.caller(), self.now))
        }
    }

    fn import() -> Args {
        Args::new()
    }

    /// The one response among `notices`: (status, job, names).
    fn response(notices: &[Notice]) -> (Status, String, Vec<String>) {
        let found: Vec<_> = notices
            .iter()
            .filter_map(|n| match n {
                Notice::Response {
                    names, status, job, ..
                } => Some((*status, job.clone(), names.clone())),
                _ => None,
            })
            .collect();
        assert_eq!(found.len(), 1, "one response: {notices:?}");
        found[0].clone()
    }

    // ---- the admission file ----

    #[test]
    fn the_admission_file_takes_app_ids_and_comments_and_fails_closed() {
        let apps =
            ManagerApps::parse("# first-party\n\norg.ruyaos.RomManager\n  org.ruyaos.Other  \n")
                .expect("parses");
        assert!(apps.contains("org.ruyaos.RomManager"));
        assert!(apps.contains("org.ruyaos.Other"));
        assert!(!apps.contains("org.example.Racer"));
        for bad in [
            "org.ruyaos.RomManager\n/usr/bin/x\n",
            "org.ruyaos.RomManager # inline\n",
            "RomManager\n",
        ] {
            assert!(
                ManagerApps::parse(bad).is_err(),
                "{bad:?}: the whole file fails"
            );
        }
        let dir = tempfile::tempdir().expect("temp dir");
        assert!(
            ManagerApps::read(&dir.path().join("manager-apps")).is_err(),
            "a missing file is an error"
        );
        let file = dir.path().join("apps");
        std::fs::write(&file, "org.ruyaos.RomManager\n").expect("writes");
        assert_eq!(ManagerApps::read(&file), ManagerApps::parse(MANAGER));
    }

    /// Without the file read (a door with no admission list) nobody is admitted.
    #[test]
    fn without_the_admission_list_nobody_is_admitted() {
        let mut w = World::new();
        let a = w.app(1, MANAGER, "1");
        let mut f = w.door();
        f.door
            .registry_mut()
            .register_hooks(INTERFACE, Box::<RomsManage>::default())
            .expect("registers");
        assert_eq!(
            request(
                &mut f.door,
                &a.caller(),
                Asked::StartImport(&import()),
                f.now
            ),
            Err(Status::NotAllowed)
        );
    }

    // ---- who gets in ----

    /// An unlisted app is refused before its arguments are read: bad and good arguments answer
    /// alike, and nothing reaches GameData1.
    #[test]
    fn an_unlisted_app_is_not_allowed_before_its_arguments_are_read() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, MANAGER, "2")]);
        let bad = vec!["../x".to_owned()];
        let good = vec![entry(1)];
        for ids in [&bad, &good] {
            assert_eq!(t.ask(&apps[0], Asked::Delete(ids)), Err(Status::NotAllowed));
        }
        let fix: Args = [("nonsense".to_owned(), ArgValue::Other)].into();
        assert_eq!(
            block_on(fix_match(
                &t.core,
                &t.gd,
                &apps[0].caller(),
                "x",
                &fix,
                t.now
            )),
            Status::NotAllowed
        );
        assert_eq!(t.jobs(&apps[0]).err(), Some(Status::NotAllowed));
        assert!(t.gd.calls().is_empty(), "{:?}", t.gd.calls());
        assert!(t.notices().is_empty());
        assert_eq!(
            t.ask(&apps[1], Asked::Delete(&bad)),
            Err(Status::InvalidArgument),
            "the listed app's arguments are read"
        );
    }

    /// A temporary guest and a kept guest-role profile, their key unset (allowed by default),
    /// are both refused; so is a profile that is not the active one.
    #[test]
    fn guests_of_both_kinds_and_an_inactive_profile_are_not_allowed() {
        let (t, apps) = setup(&[(3, MANAGER, "1"), (4, MANAGER, "2"), (2, MANAGER, "3")]);
        t.door().follow_profiles(profiles(), "p3", t.now);
        assert_eq!(
            t.door().state("p3", MANAGER, ROMS_MANAGE),
            Ok(State::Allow),
            "unset: the default allows"
        );
        assert_eq!(
            t.ask(&apps[0], Asked::StartImport(&import())),
            Err(Status::NotAllowed)
        );
        assert_eq!(t.jobs(&apps[0]).err(), Some(Status::NotAllowed));
        t.active("g1");
        assert_eq!(
            t.ask(&apps[1], Asked::StartImport(&import())),
            Err(Status::NotAllowed)
        );
        assert_eq!(t.jobs(&apps[1]).err(), Some(Status::NotAllowed));
        assert_eq!(
            t.ask(&apps[2], Asked::StartImport(&import())),
            Err(Status::NotAllowed),
            "p2 is not the active profile"
        );
        t.active("p2");
        assert!(
            t.ask(&apps[2], Asked::StartImport(&import())).is_ok(),
            "now it is"
        );
        assert!(t.gd.calls().is_empty());
    }

    /// An admin's deny of `roms.manage` for a profile shuts the door for that profile.
    #[test]
    fn a_denied_roms_manage_is_not_allowed() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        assert!(t.jobs(&apps[0]).is_ok());
        t.deny("p1", MANAGER);
        assert_eq!(t.jobs(&apps[0]).err(), Some(Status::NotAllowed));
        assert_eq!(
            t.ask(&apps[0], Asked::StartImport(&import())),
            Err(Status::NotAllowed)
        );
    }

    // ---- roles ----

    #[test]
    fn the_role_table() {
        let anyone: Vec<Op> = Op::ALL.into_iter().filter(|op| !op.admin_only()).collect();
        assert_eq!(anyone, [Op::StartImport, Op::Play]);
        let names: Vec<Option<&str>> = Op::ALL.into_iter().map(Op::action).collect();
        assert_eq!(
            names,
            [
                Some("start-import"),
                Some("delete"),
                Some("play"),
                Some("move"),
                Some("remove-location"),
                Some("add-location"),
                None,
                None
            ],
            "FixMatch and SetSetting are direct calls"
        );
    }

    /// A standard profile may start an import and read; Delete, FixMatch and SetSetting are an
    /// admin's: refused with no request opened and no GameData1 call. CancelJob is forwarded
    /// for anyone admitted (GameData1 decides whose job it is).
    #[test]
    fn a_standard_profile_imports_and_an_admin_changes() {
        let (t, apps) = setup(&[(2, MANAGER, "1"), (2, MANAGER, "2"), (1, MANAGER, "3")]);
        t.active("p2");
        let ids = vec![entry(1)];
        assert_eq!(
            t.ask(&apps[0], Asked::Delete(&ids)),
            Err(Status::NotAllowed)
        );
        assert!(t.notices().is_empty(), "no request opened");
        assert!(list_manage_requests(&mut t.door())
            .expect("served")
            .is_empty());
        let fix: Args = [("title".to_owned(), ArgValue::Str("Racer".into()))].into();
        let c = apps[0].caller();
        assert_eq!(
            block_on(fix_match(&t.core, &t.gd, &c, &entry(1), &fix, t.now)),
            Status::NotAllowed
        );
        assert_eq!(
            block_on(set_setting(
                &t.core,
                &t.gd,
                &c,
                "artwork",
                &ArgValue::Bool(false),
                t.now
            )),
            Status::NotAllowed
        );
        assert!(t.gd.calls().is_empty());
        assert_eq!(
            block_on(cancel_job(&t.core, &t.gd, &c, "job-1", t.now)),
            Status::Ok
        );
        assert_eq!(t.gd.calls(), ["CancelJob job-1"]);
        assert!(t.ask(&apps[1], Asked::StartImport(&import())).is_ok());

        t.active("p1");
        assert!(
            t.ask(&apps[2], Asked::Delete(&ids)).is_ok(),
            "an admin deletes"
        );
        assert_eq!(
            block_on(fix_match(
                &t.core,
                &t.gd,
                &apps[2].caller(),
                &entry(1),
                &fix,
                t.now
            )),
            Status::Ok
        );
        assert_eq!(
            block_on(set_setting(
                &t.core,
                &t.gd,
                &apps[2].caller(),
                "artwork",
                &ArgValue::Bool(false),
                t.now
            )),
            Status::Ok
        );
    }

    // ---- arguments ----

    #[test]
    fn a_requests_arguments_are_checked_and_shown_whole() {
        let (t, apps) = setup(&[(1, MANAGER, "1"), (1, MANAGER, "2")]);
        let a = &apps[0];
        let many: Vec<String> = (0..=MAX_PAGE).map(|n| format!("{n:032x}")).collect();
        let twice = vec![entry(1), entry(1)];
        let upper = vec!["g".repeat(32)];
        let path = |s: &str| -> Args { [("location".to_owned(), ArgValue::Str(s.into()))].into() };
        for (case, asked) in [
            ("no ids", Asked::Delete(&[])),
            ("501 ids", Asked::Delete(&many)),
            ("twice", Asked::Delete(&twice)),
            ("not an id", Asked::Delete(&upper)),
            ("a path", Asked::StartImport(&path("/run/media/x"))),
            (
                "a key of no import",
                Asked::StartImport(&[("ids".to_owned(), ArgValue::Other)].into()),
            ),
            ("a play of no id", Asked::Play("x")),
        ] {
            assert_eq!(t.ask(a, asked), Err(Status::InvalidArgument), "{case}");
        }
        assert!(
            t.ask(a, Asked::Delete(&many[..MAX_PAGE as usize])).is_ok(),
            "500 ids"
        );
        let notices = t.notices();
        let Some(Notice::Requested(p)) = notices.first() else {
            panic!("{notices:?}");
        };
        assert_eq!((p.action.as_str(), p.app.as_str()), ("delete", MANAGER));
        assert_eq!(p.args.len(), 1);
        t.ask(&apps[1], Asked::StartImport(&import()))
            .expect("opens");
        let Some(Notice::Requested(p)) = t.notices().first().cloned() else {
            panic!("requested");
        };
        assert_eq!(
            (p.action.as_str(), p.args),
            (
                "start-import",
                [("location".to_owned(), ArgValue::Str(INTERNAL.into()))].into()
            ),
            "the default location is written"
        );
    }

    #[test]
    fn a_fix_and_a_setting_take_exactly_their_form() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let c = apps[0].caller();
        let fix = |pairs: &[(&str, ArgValue)]| -> Args {
            pairs
                .iter()
                .map(|(k, v)| ((*k).to_owned(), v.clone()))
                .collect()
        };
        let s = |v: &str| ArgValue::Str(v.into());
        for bad in [
            fix(&[]),
            fix(&[("match", s("m")), ("title", s("t"))]),
            fix(&[("system", s("n64"))]),
            fix(&[("title", ArgValue::Bool(true))]),
            fix(&[("path", s("/x"))]),
        ] {
            assert_eq!(
                block_on(fix_match(&t.core, &t.gd, &c, &entry(1), &bad, t.now)),
                Status::InvalidArgument,
                "{bad:?}"
            );
        }
        assert_eq!(
            block_on(set_setting(&t.core, &t.gd, &c, "artwork", &s("yes"), t.now)),
            Status::InvalidArgument
        );
        assert_eq!(
            block_on(set_setting(
                &t.core,
                &t.gd,
                &c,
                "dir",
                &ArgValue::Bool(true),
                t.now
            )),
            Status::InvalidArgument
        );
        assert!(t.gd.calls().is_empty());
        assert_eq!(
            block_on(fix_match(
                &t.core,
                &t.gd,
                &c,
                &entry(1),
                &fix(&[("system", s("snes"))]),
                t.now
            )),
            Status::Ok
        );
        assert_eq!(
            t.gd.calls(),
            [format!("FixMatch {} System(\"snes\")", entry(1))]
        );
    }

    #[test]
    fn list_filters_pages_and_candidates_are_bounded() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let c = apps[0].caller();
        let filter: Args = [
            ("system".to_owned(), ArgValue::Str("snes".into())),
            ("state".to_owned(), ArgValue::Str("needs-system".into())),
        ]
        .into();
        block_on(list_entries(&t.core, &t.gd, &c, &filter, 0, 9999, t.now)).expect("lists");
        assert!(t.gd.calls()[0].ends_with(" 0 500"), "{:?}", t.gd.calls());
        for bad in [
            [("state".to_owned(), ArgValue::Str("mounted".into()))].into(),
            [("volume".to_owned(), ArgValue::Str("x".into()))].into(),
            [("location".to_owned(), ArgValue::Str("/mnt".into()))].into(),
        ] {
            let bad: Args = bad;
            assert_eq!(
                block_on(list_entries(&t.core, &t.gd, &c, &bad, 0, 10, t.now)).err(),
                Some(Status::InvalidArgument),
                "{bad:?}"
            );
        }
        let found = block_on(candidates(&t.core, &t.gd, &c, &entry(1), "", t.now)).expect("found");
        assert_eq!(found.len(), MAX_CANDIDATES);
        *t.gd.fail.lock().expect("fake") = Some(GameDataStatus::NotFound);
        assert_eq!(
            block_on(candidates(&t.core, &t.gd, &c, &entry(1), "x", t.now)).err(),
            Some(Status::NotFound)
        );
    }

    // ---- the request machine ----

    #[test]
    fn one_request_per_instance_across_both_rom_doors() {
        let (t, apps) = setup(&[(1, MANAGER, "1"), (1, MANAGER, "2")]);
        t.ask(&apps[0], Asked::StartImport(&import()))
            .expect("opens");
        assert_eq!(
            t.ask(&apps[0], Asked::StartImport(&import())),
            Err(Status::Busy)
        );
        let pick: Args = [("system".to_owned(), ArgValue::Str("snes".into()))].into();
        let opened =
            crate::roms::request_access(&mut t.door(), &apps[0].caller(), "pick", &pick, t.now);
        assert_eq!(
            opened.status,
            Status::Busy,
            "the ROM door sees the manage request"
        );
        let opened =
            crate::roms::request_access(&mut t.door(), &apps[1].caller(), "pick", &pick, t.now);
        assert_eq!(opened.status, Status::Ok);
        crate::roms::replied(&mut t.door(), &opened.request);
        assert_eq!(
            t.ask(&apps[1], Asked::StartImport(&import())),
            Err(Status::Busy),
            "and the manager door the ROM request"
        );
        let manage = list_manage_requests(&mut t.door()).expect("served");
        let roms = crate::roms::list_access_requests(&mut t.door()).expect("served");
        assert!(manage[0].seq < roms[0].seq, "one order across both tables");
    }

    #[test]
    fn no_response_before_the_reply_and_the_answer_reaches_the_instance_only() {
        let (t, apps) = setup(&[(1, MANAGER, "1"), (1, MANAGER, "2")]);
        let mut door = t.door();
        let id = request(
            &mut door,
            &apps[0].caller(),
            Asked::StartImport(&import()),
            t.now,
        )
        .expect("opens");
        assert_eq!(answer(&mut door, &id, "ok", "job-7"), Status::Ok);
        let notices = drain(&mut door);
        assert!(
            notices
                .iter()
                .all(|n| !matches!(n, Notice::Response { .. })),
            "the response waits for the reply: {notices:?}"
        );
        replied(&mut door, &id);
        let (status, job, names) = response(&drain(&mut door));
        assert_eq!((status, job.as_str()), (Status::Ok, "job-7"));
        assert_eq!(names, [apps[0].name.clone()]);
    }

    #[test]
    fn manage_response_statuses_and_jobs() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let ids = vec![entry(1)];
        let id = t.ask(&apps[0], Asked::Delete(&ids)).expect("opens");
        t.notices();
        let mut door = t.door();
        for (status, job) in [
            ("ok", "job-1"),
            ("rate-limited", ""),
            ("not-an-app", ""),
            ("denied", ""),
        ] {
            assert_eq!(
                answer(&mut door, &id, status, job),
                Status::InvalidArgument,
                "{status} {job}"
            );
        }
        assert_eq!(
            answer(&mut door, &entry(9), "ok", ""),
            Status::InvalidArgument
        );
        assert!(drain(&mut door).is_empty(), "still open");
        assert_eq!(answer(&mut door, &id, "not-found", ""), Status::Ok);
        assert_eq!(response(&drain(&mut door)).0, Status::NotFound);
        assert_eq!(
            answer(&mut door, &id, "ok", ""),
            Status::InvalidArgument,
            "answered once"
        );
        drop(door);
        let id = t
            .ask(&apps[0], Asked::StartImport(&import()))
            .expect("opens");
        t.notices();
        assert_eq!(
            answer(&mut t.door(), &id, "ok", ""),
            Status::InvalidArgument,
            "an import's ok names its job"
        );
        assert_eq!(answer(&mut t.door(), &id, "cancelled", ""), Status::Ok);
        assert_eq!(
            response(&t.notices()),
            (Status::Cancelled, String::new(), vec![apps[0].name.clone()])
        );
    }

    /// The request ends `cancelled`, the shell told, on a timeout, the instance's end, the
    /// profile's removal and a deny of `roms.manage`.
    #[test]
    fn a_request_ends_with_its_time_instance_profile_and_a_deny() {
        let (t, apps) = setup(&[(1, MANAGER, "1"), (1, MANAGER, "2"), (2, MANAGER, "3")]);
        let ended = |t: &T, id: &str| {
            let notices = t.notices();
            assert_eq!(response(&notices).0, Status::Cancelled, "{notices:?}");
            assert!(
                notices.contains(&Notice::Closed(id.to_owned())),
                "{notices:?}"
            );
            assert!(list_manage_requests(&mut t.door())
                .expect("served")
                .is_empty());
        };
        let id = t
            .ask(&apps[0], Asked::StartImport(&import()))
            .expect("opens");
        t.notices();
        assert_eq!(next_deadline(&mut t.door()), Some(t.now + REQUEST_FOR));
        expire(&mut t.door(), t.now + REQUEST_FOR - Duration::from_secs(1));
        assert!(t.notices().is_empty(), "not yet");
        expire(&mut t.door(), t.now + REQUEST_FOR);
        ended(&t, &id);

        let id = t
            .ask(&apps[0], Asked::StartImport(&import()))
            .expect("opens");
        t.notices();
        let scope = ruya_flatpak::scope::instance_scope(MANAGER, "1").expect("valid");
        crate::lifecycle::notify(&mut t.door(), "p1", &scope, "ended", 0, t.now).expect("ended");
        ended(&t, &id);

        let id = t
            .ask(&apps[1], Asked::StartImport(&import()))
            .expect("opens");
        t.notices();
        t.deny("p1", APP);
        assert!(t.notices().is_empty(), "another app's deny ends nothing");
        t.deny("p1", MANAGER);
        ended(&t, &id);

        t.active("p2");
        let id = t
            .ask(&apps[2], Asked::StartImport(&import()))
            .expect("opens");
        t.notices();
        let known = Directory::of([("p1", "admin")], []);
        t.door().follow_profiles(known, "p1", t.now);
        ended(&t, &id);
    }

    // ---- records ----

    /// No record key, job key or request key of either ROM door names a path, a mount, a volume
    /// or a directory (A12 point 11, A12.1 point 6).
    #[test]
    fn no_record_key_names_a_path_a_mount_a_volume_or_a_dir() {
        let jobs: Vec<&str> = JOB_KEYS.iter().map(|(k, _)| *k).collect();
        let lists: [(&str, &[&str]); 8] = [
            ("ManageEntry", ENTRY_KEYS),
            ("Location", LOCATION_KEYS),
            ("Candidate", CANDIDATE_KEYS),
            ("Settings", SETTINGS_KEYS),
            ("ManageJob", &jobs),
            ("ManageRequest", MANAGE_REQUEST_KEYS),
            ("Rom", crate::roms::ROM_KEYS),
            ("Request", crate::roms::REQUEST_KEYS),
        ];
        for (record, keys) in lists {
            for key in keys {
                let k = key.to_ascii_lowercase();
                assert!(
                    !(k.contains("path")
                        || k.starts_with("mount")
                        || k.starts_with("volume")
                        || k.starts_with("dir")),
                    "{record}: {key}"
                );
            }
        }
        assert!(
            ENTRY_KEYS.starts_with(crate::roms::ROM_KEYS),
            "A1's record and the manager's keys"
        );
    }

    /// A ruya-jobs record as the fake carries it: strings as text, anything else by signature.
    fn fake_job(record: &ruya_jobs::record::JobRecord) -> Record<FakeValue> {
        record
            .dict()
            .into_iter()
            .map(|(key, value)| {
                let sig = value.value_signature().to_string();
                let v = match <&str>::try_from(&*value) {
                    Ok(text) => FakeValue::Text(text.to_owned()),
                    Err(_) => FakeValue::Other(
                        ["u", "t", "x", "b"]
                            .into_iter()
                            .find(|s| *s == sig)
                            .expect("a job record's types"),
                    ),
                };
                (key, v)
            })
            .collect()
    }

    /// A job record is rebuilt from the allow-list: every other key of a full ruya-jobs record
    /// (its extras `path` and `detail`, `app`, `source` and the rest) and a profile id never
    /// pass, a key of the wrong type is dropped (a `mine` carrying a profile id), and a job of
    /// another kind is not served (A12.1 points 5 and 6).
    #[test]
    fn a_job_record_keeps_only_the_allow_list() {
        use ruya_jobs::record::{JobRecord, State as JobState};
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let full = JobRecord {
            id: "job-1".into(),
            source: "gamedata",
            kind: "rom-import",
            app: MANAGER.into(),
            title: "USB".into(),
            state: JobState::Running,
            status: String::new(),
            reason: String::new(),
            phase: "copy",
            percent: 40,
            bytes_done: 4,
            bytes_total: 10,
            rate_bps: 2,
            eta_s: 3,
            position: 0,
            resumable: false,
            started: 100,
            finished: 0,
            detail: Some("copying /run/media/ruya-p1/USB".into()),
            path: Some("/run/media/ruya-p1/USB/roms".into()),
        };
        let mut job = fake_job(&full);
        job.insert("profile".into(), FakeValue::Text("p1".into()));
        job.insert("mine".into(), FakeValue::Text("p1".into()));
        let mut other = job.clone();
        other.insert("kind".into(), FakeValue::Text("install".into()));
        *t.gd.jobs.lock().expect("fake") = vec![job.clone(), other];
        let served = t.jobs(&apps[0]).expect("lists");
        assert_eq!(served.len(), 1, "the other kind is not served");
        let allowed: BTreeSet<&str> = JOB_KEYS.iter().map(|(k, _)| *k).collect();
        let kept: BTreeSet<&str> = served[0].keys().map(String::as_str).collect();
        let mut want = allowed.clone();
        want.remove("mine");
        assert_eq!(kept, want, "a mine that is no boolean is dropped");
        for key in job.keys() {
            if !allowed.contains(key.as_str()) {
                assert!(!served[0].contains_key(key), "{key}");
            }
        }
        for never in ["path", "detail", "app", "source", "profile"] {
            assert!(job.contains_key(never), "{never}: the fake serves it");
            assert!(!served[0].contains_key(never), "{never}");
        }
        job.insert("mine".into(), FakeValue::Other("b"));
        let kept = job_record(job).expect("a served kind");
        assert!(kept.contains_key("mine"), "a boolean mine passes");
    }

    #[test]
    fn the_manager_interface_is_admitted_by_no_one_key_and_is_served() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let mut door = t.door();
        assert_eq!(door.registry_mut().key_of(INTERFACE), None);
        assert_eq!(
            door.admit(&apps[0].caller(), INTERFACE, Gate::ActiveProfile, t.now)
                .err(),
            Some(Status::NotAllowed)
        );
        assert!(crate::registry::Registry::served()
            .expect("registers")
            .handler_mut::<RomsManage>(INTERFACE)
            .is_some());
    }
}
