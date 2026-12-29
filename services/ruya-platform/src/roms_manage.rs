//! The manager door's pure core (`org.ruyaos.Platform1.RomsManage`, ADR-048 A12, A12.1 and
//! A12.2; the D-Bus adapter is `roms_manage_dbus.rs`). The ROM Manager app reads and changes the
//! console's collection through it. The interface is public and first-party only: every element
//! tagged experimental, the bus policy's default context allows it interface-exact, and only the
//! apps of the image's manager-apps file get past `admit` (A12.2 points 6 and 7, A15.5; opened
//! by RUY-1390).
//!
//! - **Who gets in** is the manager doors' one gate (`manager.rs`) with this door's [`DOOR`]: never a
//!   guest (temporary, or a kept profile with the guest role), `roms.manage` (allowed while unset; an
//!   admin may deny it per profile), and an admin for what [`Op::admin_only`] says.
//! - **Requests** ([`request`], [`request_default_app`]): `start-import`, `delete`, `play`,
//!   `choose-default-app`, and `move`, `add-location` and `remove-location` for the games on drives
//!   (ADR-048 A42.1) return `(status, request)` at once; the shell shows its card over the app
//!   (none for `play`: it starts the Library item `rom:<id>` through its own launch path; its
//!   Play-with picker for `choose-default-app`), executes the action itself and answers
//!   ([`answer`]); the door never launches or stores anything; the app hears
//!   `ManageResponse(request, status, job)`, never before its call replied ([`replied`]). One
//!   request per instance across both ROM doors (`busy`, `roms::instance_busy`). A request ends
//!   with an answer (the shell's or root's), its instance, its profile leaving the active seat (a
//!   switch, a lock, its removal), [`REQUEST_FOR`] or a deny of `roms.manage` (`cancelled`); the
//!   shell hears every end it did not give itself, with who ended it (`ManageClosed`,
//!   [`EndedBy`]; its own answer it learns from the reply). An admin's request of a profile that is no
//!   admin any more ends too (`not-allowed`): the role is checked at the call and until the player
//!   confirmed. There is no app-side cancel in v1.
//! - **Direct calls** forward to GameData1 ([`GameDataManage`]; OpenArt through the ROM door's
//!   `GameData::open_art`, with its seat and its share of the fds in flight); FixMatch, SetSystem,
//!   SetSetting and DeleteArtwork are an admin's. Who may cancel which job is GameData1's rule (A12.1 point 5), applied to the actor
//!   the door passes (the caller's profile and whether it is an admin, A12.2 point 1); the door
//!   keeps no job map. Sets are one entry: the door checks the entry ids' form, that they are
//!   distinct and at most [`MAX_PAGE`]; all or nothing is the executor's (GameData1).
//! - **Which apps play** a game ([`has_app`]) or a system ([`default_app`]) is Library1's answer to
//!   one PlayWithCandidates ([`PlayWith`]), asked with the profile the door identified the caller as:
//!   for that very game, never for its system (ADR-048 A17.3, A31). A read that fails, or takes
//!   longer than `builds::READ_LIMIT`, is `failed`, never "no app".
//! - **No path, no volume**: every record and id is opaque (A12 point 2). Every record the door
//!   serves is rebuilt from its table ([`served_record`] over the (key, signature) constants
//!   below, A12.2 point 2): another key, or a key of another signature, is dropped. A job's `mine`
//!   is the door's own (the job's owner is the caller's profile), never GameData1's.
//! - **Signals** (A12.2 point 5): the one [`Follower`] of GameData1 passes its announcements on:
//!   `EntriesChanged` carries at most [`MAX_PAGE`] ids ([`entries_changed`]), `JobChanged` at most
//!   two a second per job with its final state always sent ([`JobPacer`]), each only to
//!   [`recipients`]; a new owner of GameData1's name makes it re-read.
//!
//! The forwarded flows take the core's lock only between the calls of GameData1 and Library1, never
//! across one.

use std::any::Any;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::Mutex;
use std::time::Instant;

use ruya_ids::{art_ids, valid_entry_id};
use ruya_systems::Systems;

use crate::builds::within_limit;
use crate::capabilities::ROMS_MANAGE;
use crate::door::{arg, with, Directory, Gate, Manager, Platform};
use crate::gamedata::{
    Actor, Fix, GameData, GameDataManage, GameDataStatus, ManageFilter, Setting, SystemCount,
};
use crate::held;
use crate::identity::{Caller, Identity};
use crate::library1::{LibraryRefusal, PlayApps, PlayWith};
use crate::limits::{
    MAX_CANDIDATES, MAX_JOB_ID, MAX_MATCH, MAX_PAGE, MAX_QUERY, MAX_REQUEST, MAX_ROM_ID,
    MAX_SETTING, REQUEST_FOR,
};
use crate::manager::{self, Guests, Recipient};
use crate::record::{copy_of, served_all, served_record, Record, RecordValue, Table};
use crate::registry::Handler;
use crate::roms::{
    self, instance, system_form, system_id, ArgValue, Args, EndedBy, Instance, OpenedArt, Outbox,
    Outgoing, RequestIds,
};
use crate::Status;

// The tests of this door look at the gate through it.
#[cfg(test)]
use {
    crate::{capabilities::State, manager::*},
    ruya_flatpak::reserved::{ImageExtensions, ReservedRefs},
};

pub const INTERFACE: &str = "org.ruyaos.Platform1.RomsManage";

/// The console's own collection (A12.1 point 1).
pub use ruya_ids::INTERNAL_LOCATION as INTERNAL;

// ---- the records' tables (A12.8, A12.1, A12.2); each equals its block of Platform1.xml ----

/// ManageEntry (`ListEntries`): the ROM record (`roms::ROM_KEYS`, every key with its signature)
/// and the manager's keys.
pub const ENTRY_KEYS: Table = &[
    ("id", "s"),
    ("title", "s"),
    ("system", "s"),
    ("region", "s"),
    ("hashes", "a{ss}"),
    ("header", "u"),
    ("members", "a(sta{ss})"),
    ("discs", "u"),
    ("available", "b"),
    ("identified", "b"),
    ("art", "s"),
    ("location", "s"),
    ("match", "s"),
    ("added", "t"),
    ("missing", "as"),
];
/// Location (`ListLocations`).
pub const LOCATION_KEYS: Table = &[
    ("id", "s"),
    ("name", "s"),
    ("kind", "s"),
    ("present", "b"),
    ("read_only", "b"),
    ("entries", "u"),
    ("needs_system", "u"),
    ("bytes", "t"),
    ("free", "t"),
];
/// Candidate (`Candidates`).
pub const CANDIDATE_KEYS: Table = &[
    ("match", "s"),
    ("title", "s"),
    ("system", "s"),
    ("region", "s"),
];
/// KeptEntry (`SetSystem`).
pub const KEPT_KEYS: Table = &[
    ("id", "s"),
    ("reason", "s"),
    ("twin", "s"),
    ("twin_title", "s"),
];
/// Settings (`GetSettings`).
pub const SETTINGS_KEYS: Table = &[("artwork", "b")];
/// ManageJob (`ListJobs`, `JobChanged`): the one allow-list with each key's signature, shared
/// with ruya-gamedata (A12.1 point 5). Its `mine` is the door's ([`served_job`]).
pub use ruya_jobs::record::ROM_JOB_KEYS as JOB_KEYS;
/// The job kinds the door serves.
pub use ruya_jobs::record::ROM_JOB_KINDS as JOB_KINDS;
/// ManageRequest (`ListAccessRequests`' manage requests, `ManageRequested`'s arguments): built
/// by the door itself.
pub const MANAGE_REQUEST_KEYS: &[&str] = &["request", "profile", "app", "action", "args"];

/// A job record as the door serves it to `profile`: a job of a served kind ([`JOB_KINDS`]),
/// rebuilt from [`JOB_KEYS`], with `mine` the door's own (its `owner` is `profile`; a `mine` of
/// GameData1's is dropped, A12.2 point 1). `None` for a job of another kind.
pub fn served_job<V: RecordValue>(
    owner: &str,
    record: Record<V>,
    profile: &str,
) -> Option<Record<V>> {
    let kind = record.get("kind").and_then(|v| v.text())?;
    if !JOB_KINDS.contains(&kind) {
        return None;
    }
    let mut served: Record<V> = served_record(
        JOB_KEYS,
        record.into_iter().filter(|(key, _)| key != "mine"),
    );
    served.insert(
        "mine".to_owned(),
        V::boolean(!owner.is_empty() && owner == profile),
    );
    Some(served)
}

/// `ListEntries`' `state` filter.
const ENTRY_STATES: &[&str] = &["unidentified", "needs-system", "unavailable"];

// ---- roles and actions ----

/// What a call does, for the role table (A12 point 3 with A12.1). Reads and `CancelJob` are no
/// `Op`: any admitted caller may make them (GameData1 decides whose job is cancelled).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Op {
    StartImport,
    Delete,
    /// A request with no card: the shell starts `rom:<id>` (A12.1 point 2, RUY-1416).
    Play,
    /// A request the shell answers with its Play-with picker for a system (A17.5, RUY-1817).
    ChooseDefaultApp,
    /// The three of the games on drives (ADR-048 A42.1, RUY-2290): requests the shell has a card for.
    Move,
    RemoveLocation,
    AddLocation,
    FixMatch,
    /// Entries are filed under a system (ADR-048 A36).
    SetSystem,
    SetSetting,
    /// Every box art file of the collection goes (RUY-1834, ADR-048 A14).
    DeleteArtwork,
}

impl Op {
    pub const ALL: [Op; 11] = [
        Op::StartImport,
        Op::Delete,
        Op::Play,
        Op::ChooseDefaultApp,
        Op::Move,
        Op::RemoveLocation,
        Op::AddLocation,
        Op::FixMatch,
        Op::SetSystem,
        Op::SetSetting,
        Op::DeleteArtwork,
    ];

    /// Only an admin may: every console-wide change but an import. A launch is no change, and
    /// which app plays a system is the player's own choice (who may make it for all profiles is
    /// Library1's rule, applied to what the shell stores).
    pub fn admin_only(self) -> bool {
        !matches!(self, Op::StartImport | Op::Play | Op::ChooseDefaultApp)
    }

    /// The request's `action`; `None` for a direct call.
    pub fn action(self) -> Option<&'static str> {
        Some(match self {
            Op::StartImport => "start-import",
            Op::Delete => "delete",
            Op::Play => "play",
            Op::ChooseDefaultApp => "choose-default-app",
            Op::Move => "move",
            Op::RemoveLocation => "remove-location",
            Op::AddLocation => "add-location",
            Op::FixMatch | Op::SetSystem | Op::SetSetting | Op::DeleteArtwork => return None,
        })
    }
}

/// An argument the door reads only once the caller passed the gate: a dict or a value as the
/// adapter holds it, bounded and copied then (the order bucket, admit, cap, copy, parse; RUY-1369
/// bounds the copy), or one a test already holds. An app that is not admitted costs no copy.
pub trait Unread<T>: Sync {
    fn read(&self) -> Result<T, Status>;
}

impl Unread<Args> for Args {
    fn read(&self) -> Result<Args, Status> {
        Ok(self.clone())
    }
}

impl Unread<ArgValue> for ArgValue {
    fn read(&self) -> Result<ArgValue, Status> {
        Ok(self.clone())
    }
}

/// A request as the app sent it, before its arguments are read (after admission and role).
#[derive(Clone, Copy)]
pub enum Asked<'a> {
    /// `StartImport(args)`: `location`, the copy target, default [`INTERNAL`].
    StartImport(&'a dyn Unread<Args>),
    /// `Delete(ids)`.
    Delete(&'a [String]),
    /// `Play(id)`.
    Play(&'a str),
    /// `Move(filter, location, args)`.
    Move {
        filter: &'a dyn Unread<Args>,
        location: &'a str,
        args: &'a dyn Unread<Args>,
    },
    /// `AddLocation(args)`.
    AddLocation(&'a dyn Unread<Args>),
    /// `RemoveLocation(location, args)`.
    RemoveLocation {
        location: &'a str,
        args: &'a dyn Unread<Args>,
    },
}

impl Asked<'_> {
    fn op(&self) -> Op {
        match self {
            Asked::StartImport(_) => Op::StartImport,
            Asked::Delete(_) => Op::Delete,
            Asked::Play(_) => Op::Play,
            Asked::Move { .. } => Op::Move,
            Asked::AddLocation(_) => Op::AddLocation,
            Asked::RemoveLocation { .. } => Op::RemoveLocation,
        }
    }

    fn parse(&self, systems: Option<&Systems>) -> Result<Action, Status> {
        match self {
            Asked::StartImport(args) => {
                let args = args.read()?;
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
            Asked::Move {
                filter,
                location,
                args,
            } => {
                no_args_yet(*args)?;
                Ok(Action::Move {
                    filter: manage_filter(&filter.read()?, systems)?,
                    location: location_id(location)?,
                })
            }
            Asked::AddLocation(args) => {
                no_args_yet(*args)?;
                Ok(Action::AddLocation)
            }
            Asked::RemoveLocation { location, args } => {
                no_args_yet(*args)?;
                match location_id(location)? {
                    id if id == INTERNAL => Err(Status::InvalidArgument),
                    location => Ok(Action::RemoveLocation { location }),
                }
            }
        }
    }
}

/// A request's action with its checked arguments.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    StartImport {
        location: String,
    },
    Delete {
        ids: Vec<String>,
    },
    Play {
        id: String,
    },
    ChooseDefaultApp {
        system: String,
    },
    Move {
        filter: ManageFilter,
        location: String,
    },
    AddLocation,
    RemoveLocation {
        location: String,
    },
}

impl Action {
    fn op(&self) -> Op {
        match self {
            Action::StartImport { .. } => Op::StartImport,
            Action::Delete { .. } => Op::Delete,
            Action::Play { .. } => Op::Play,
            Action::ChooseDefaultApp { .. } => Op::ChooseDefaultApp,
            Action::Move { .. } => Op::Move,
            Action::AddLocation => Op::AddLocation,
            Action::RemoveLocation { .. } => Op::RemoveLocation,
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
            Action::ChooseDefaultApp { system } => {
                args.insert("system".into(), s(system));
            }
            Action::Move { filter, location } => {
                args.insert("filter".into(), ArgValue::Dict(filter_args(filter)));
                args.insert("location".into(), s(location));
            }
            Action::AddLocation => {}
            Action::RemoveLocation { location } => {
                args.insert("location".into(), s(location));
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

/// A location id (`ruya_ids::valid_location_id`, A12 point 2).
fn location_id(s: &str) -> Result<String, Status> {
    let s = arg(s, MAX_ROM_ID)?;
    if ruya_ids::valid_location_id(s) {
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

/// The keys `filter` has, as [`manage_filter`] read them.
fn filter_args(filter: &ManageFilter) -> Args {
    let text = |value: &Option<String>| value.clone().map(ArgValue::Str);
    [
        ("system", text(&filter.system)),
        ("ids", filter.ids.clone().map(ArgValue::Strs)),
        ("location", text(&filter.location)),
        ("state", text(&filter.state)),
    ]
    .into_iter()
    .filter_map(|(key, value)| Some((key.to_owned(), value?)))
    .collect()
}

/// An `args` for which no key exists yet: any is `invalid-argument`.
fn no_args_yet(args: &dyn Unread<Args>) -> Result<(), Status> {
    if args.read()?.is_empty() {
        Ok(())
    } else {
        Err(Status::InvalidArgument)
    }
}

impl Fix {
    /// `FixMatch`'s `fix`: exactly one of `match` or `title`, a string.
    fn parse(fix: &Args) -> Result<Fix, Status> {
        let mut pairs = fix.iter();
        let (Some((key, ArgValue::Str(value))), None) = (pairs.next(), pairs.next()) else {
            return Err(Status::InvalidArgument);
        };
        match key.as_str() {
            "match" => Ok(Fix::Match(arg(value, MAX_MATCH)?.to_owned())),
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

// ---- the gate ----

/// What this door asks of a caller: no guest of either kind.
const DOOR: manager::Door = manager::Door {
    capability: ROMS_MANAGE,
    guests: Guests::Refused,
};

/// Is the identified caller `who` admitted for `op` (`None`: a read, `CancelJob`)?
fn admits(door: &Platform, who: &Identity, op: Option<Op>) -> Result<(), Status> {
    manager::admits(door, who, &DOOR, op.is_some_and(Op::admin_only))
}

/// Is the caller admitted for `op`: its identity and rate, then [`admits`].
fn admit(
    door: &mut Platform,
    caller: &Caller<'_>,
    op: Option<Op>,
    now: Instant,
) -> Result<Identity, Status> {
    manager::admit(door, caller, &DOOR, op.is_some_and(Op::admin_only), now)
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
    /// `Manage.ManageClosed(request, reason)`, to the shell: the request ended, by an answer or
    /// otherwise (every request was shown to it).
    Closed { request: String, by: EndedBy },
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
    Closed(String, EndedBy),
}

impl Outgoing for Out {
    fn response_to(&self) -> Option<&str> {
        match self {
            Out::Response { request, .. } => Some(request),
            Out::Requested(_) | Out::Closed(..) => None,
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
    Status::NoApp,
    Status::Unavailable,
    Status::ReadOnly,
    Status::Failed,
];

/// May a request of `op` end with `status`, one of [`ANSWERS`]? What the contract gives each request; why
/// the shell could not add a drive is the player's to know, never the app's (ADR-048 A42.1).
/// `read-only` is a move's alone and `no-app` a play's.
fn ends_with(op: Op, status: Status) -> bool {
    use Status::*;
    match status {
        Ok | Cancelled | NotAllowed | Busy | Failed => true,
        InvalidArgument | NotFound => op != Op::AddLocation,
        Unavailable => matches!(op, Op::Play | Op::Delete | Op::Move),
        NoApp => op == Op::Play,
        ReadOnly => op == Op::Move,
        _ => false,
    }
}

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

    /// The request ends with `status` (and `job`), told to its instance; the shell, which was shown
    /// every request, hears who ended it (`ManageClosed`) unless it answered itself (its call's
    /// reply tells it). An unknown request (ended already: a late answer) changes nothing and
    /// sends nothing.
    fn respond(&mut self, request: &str, status: Status, job: &str, by: EndedBy) {
        let Some(r) = self.requests.remove(request) else {
            return;
        };
        eprintln!(
            "ruya-platform: {} {} manage request {request} ({}): {}, by {}",
            r.who.profile,
            r.who.scope,
            r.action.name(),
            status.as_str(),
            by.as_str()
        );
        self.outbox.push(Out::Response {
            instance: instance(&r.who),
            request: request.to_owned(),
            status,
            job: job.to_owned(),
        });
        if by.tells_the_shell() {
            self.outbox.push(Out::Closed(request.to_owned(), by));
        }
    }

    /// The request ends without the shell's answer: `cancelled`.
    fn close(&mut self, request: &str, by: EndedBy) {
        self.respond(request, Status::Cancelled, "", by);
    }

    fn close_where(&mut self, gone: impl Fn(&Identity) -> bool, by: EndedBy) {
        self.end_where(|r| gone(&r.who), Status::Cancelled, by);
    }

    /// Every request that is `over` ends with `status`, and without the shell's answer.
    fn end_where(&mut self, over: impl Fn(&Request) -> bool, status: Status, by: EndedBy) {
        let ended: Vec<String> = self
            .requests
            .iter()
            .filter(|(_, r)| over(r))
            .map(|(id, _)| id.clone())
            .collect();
        for request in ended {
            self.respond(&request, status, "", by);
        }
    }
}

impl Handler for RomsManage {
    fn profile_gone(&mut self, profile: &str) {
        self.close_where(|who| who.profile == profile, EndedBy::Profile);
    }
    /// The profile's apps are frozen, not ended: their requests end, nobody may answer them now.
    fn profile_left(&mut self, profile: &str) {
        self.close_where(|who| who.profile == profile, EndedBy::Profile);
    }
    fn instance_ended(&mut self, profile: &str, scope: &str) {
        self.close_where(
            |who| who.profile == profile && who.scope == scope,
            EndedBy::Instance,
        );
    }
    /// A deny of `roms.manage` ends that app's open requests in that profile.
    fn withdrawn(&mut self, profile: &str, app_id: &str, key: &str) {
        if key == ROMS_MANAGE {
            self.close_where(
                |who| who.profile == profile && who.app_id == app_id,
                EndedBy::Denied,
            );
        }
    }
    /// A profile that is no admin any more may not have an admin's request carried out.
    fn profiles_read(&mut self, _active: &str, known: &Directory) {
        self.end_where(
            |r| r.action.op().admin_only() && !known.admins.contains(&r.who.profile),
            Status::NotAllowed,
            EndedBy::Denied,
        );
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

/// A request from `caller` (every [`Asked`]): its id, or the status it is refused
/// with. No call of another service; the shell is told at the next [`drain`]. `ChooseDefaultApp` asks
/// Library1 first: [`request_default_app`].
pub fn request(
    door: &mut Platform,
    caller: &Caller<'_>,
    asked: Asked<'_>,
    now: Instant,
) -> Result<String, Status> {
    let who = admit(door, caller, Some(asked.op()), now)?;
    let action = asked.parse(door.systems())?;
    open(door, &who, action, now)
}

/// Opens a request of the admitted caller `who`: its id, or `busy`.
fn open(
    door: &mut Platform,
    who: &Identity,
    action: Action,
    now: Instant,
) -> Result<String, Status> {
    idle(door, who)?;
    let seq = door.next_sequence();
    Ok(handler(door)?.open(who, action, seq, now))
}

/// `busy` while the instance of `who` has a request open on either ROM door.
fn idle(door: &mut Platform, who: &Identity) -> Result<(), Status> {
    if roms::instance_busy(door, &instance(who)) {
        Err(Status::Busy)
    } else {
        Ok(())
    }
}

/// `ChooseDefaultApp(system)` from `caller` (ADR-048 A17.5): the request's id, as [`request`]. That
/// the console knows the system is Library1's to say, so one PlayWithCandidates comes first (a
/// system without an app is fine: the shell's picker says so); the caller may have left or lost its
/// admission meanwhile, or opened another request, so the gate is passed again before this one opens.
pub async fn request_default_app<L: PlayWith>(
    core: &Mutex<Platform>,
    library: &L,
    caller: &Caller<'_>,
    system: &str,
    now: Instant,
) -> Result<String, Status> {
    const OP: Option<Op> = Some(Op::ChooseDefaultApp);
    let (who, system) = begin(core, caller, OP, now, |door, who| {
        let system = system_form(system)?;
        idle(door, who)?;
        Ok((who.clone(), system))
    })?;
    system_apps(library, &who, &system).await?;
    with(core, |door| {
        door.still_admits(&who, caller.name, Gate::ActiveProfile)?;
        admits(door, &who, OP)?;
        open(door, &who, Action::ChooseDefaultApp { system }, now)
    })
    .ok_or(Status::Failed)?
}

/// The request's call sent its reply with `request`'s id: its response may go out with the next
/// [`drain`].
pub fn replied(door: &mut Platform, request: &str) {
    if let Ok(m) = handler(door) {
        m.outbox.replied(request);
    }
}

/// `Manage.AnswerManage(request, status, job)` from the shell or root (`by`; the adapter checked
/// it may manage): the request ends with `status` and, for an `ok`, the job the shell started: a
/// `start-import` has one, a `move` and an `add-location` may (nothing had to move, nothing to check:
/// A42.1), and else `job` is "" (A12.1 point 4); root's answer is told to the shell as
/// `ManageClosed` "root" (the shell's own reaches it as this call's reply). A status that is no answer
/// of that action ([`ends_with`]) or a job that does not fit is `invalid-argument` and the
/// request stays open; an unknown request (one that ended already: the shell's late answer) is
/// `invalid-argument` and sends nothing.
pub fn answer(door: &mut Platform, request: &str, status: &str, job: &str, by: Manager) -> Status {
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
    let op = r.action.op();
    let a_job = arg(job, MAX_JOB_ID).is_ok();
    let fits = match op {
        Op::StartImport if status == Status::Ok => a_job,
        Op::Move | Op::AddLocation if status == Status::Ok => a_job || job.is_empty(),
        _ => job.is_empty(),
    };
    if !fits || !ends_with(op, status) {
        return Status::InvalidArgument;
    }
    m.respond(request, status, job, by.into());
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
            Out::Closed(request, by) => Notice::Closed { request, by },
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
            m.close(&request, EndedBy::Timeout);
        }
    }
}

/// When the next request runs out, for the adapter's timer.
pub fn next_deadline(door: &mut Platform) -> Option<Instant> {
    handler(door).ok()?.requests.values().map(|r| r.until).min()
}

// ---- the forwarded calls ----

/// GameData1's refusal as the door's status (A12 point 7, A12.2 point 6: its `not-allowed` stays
/// `not-allowed`); an unknown one is `failed`.
fn forwarded(status: GameDataStatus) -> Status {
    match status {
        GameDataStatus::InvalidArgument => Status::InvalidArgument,
        GameDataStatus::NotFound => Status::NotFound,
        GameDataStatus::NotAllowed => Status::NotAllowed,
        GameDataStatus::Busy => Status::Busy,
        // `unavailable` is OpenEntry's (the ROM door's OpenRom) and Delete's; no call forwarded here
        // answers it (the shell makes a confirmed Delete and a Move itself), and the next five are
        // AddLocation's, `read-only` Move's too.
        GameDataStatus::Ok
        | GameDataStatus::InUse
        | GameDataStatus::Unavailable
        | GameDataStatus::Unsupported
        | GameDataStatus::ReadOnly
        | GameDataStatus::Twin
        | GameDataStatus::NoSpace
        | GameDataStatus::LimitReached
        | GameDataStatus::Failed => Status::Failed,
    }
}

/// The gate for `op`, then `check` on the door with who called ([`manager::begin`]).
fn begin<T>(
    core: &Mutex<Platform>,
    caller: &Caller<'_>,
    op: Option<Op>,
    now: Instant,
    check: impl FnOnce(&mut Platform, &Identity) -> Result<T, Status>,
) -> Result<T, Status> {
    manager::begin(
        core,
        caller,
        &DOOR,
        op.is_some_and(Op::admin_only),
        now,
        check,
    )
}

// ---- which apps play (Library1, ADR-048 A17 and A31) ----

/// Library1's one answer for `item`, asked for the profile of `who`.
async fn play_apps<L: PlayWith>(
    library: &L,
    who: &Identity,
    item: &str,
) -> Result<PlayApps, LibraryRefusal> {
    within_limit(library.play_apps(&who.profile, item))
        .await
        .unwrap_or(Err(LibraryRefusal::Failed))
}

/// The apps of the system `system`; one Library1 does not know is `invalid-argument`.
async fn system_apps<L: PlayWith>(
    library: &L,
    who: &Identity,
    system: &str,
) -> Result<PlayApps, Status> {
    play_apps(library, who, &format!("system:{system}"))
        .await
        .map_err(|refusal| match refusal {
            LibraryRefusal::Invalid => Status::InvalidArgument,
            LibraryRefusal::Unknown | LibraryRefusal::Failed => Status::Failed,
        })
}

/// `HasApp(id)`: whether an installed app plays the entry `id`.
pub async fn has_app<L: PlayWith>(
    core: &Mutex<Platform>,
    library: &L,
    caller: &Caller<'_>,
    id: &str,
    now: Instant,
) -> Result<bool, Status> {
    let (who, id) = begin(core, caller, None, now, |_, who| {
        Ok((who.clone(), entry_id(id)?))
    })?;
    match play_apps(library, &who, &format!("rom:{id}")).await {
        Ok(apps) => Ok(apps.installed),
        Err(LibraryRefusal::Unknown) => Err(Status::NotFound),
        Err(LibraryRefusal::Invalid | LibraryRefusal::Failed) => Err(Status::Failed),
    }
}

/// `DefaultApp(system)`: Library1's answer for the system itself.
pub async fn default_app<L: PlayWith>(
    core: &Mutex<Platform>,
    library: &L,
    caller: &Caller<'_>,
    system: &str,
    now: Instant,
) -> Result<PlayApps, Status> {
    let (who, system) = begin(core, caller, None, now, |_, who| {
        Ok((who.clone(), system_form(system)?))
    })?;
    system_apps(library, &who, &system).await
}

fn status_of(answer: Result<(), Status>) -> Status {
    answer.err().unwrap_or(Status::Ok)
}

/// `ListEntries(filter, offset, limit)`: a page of at most [`MAX_PAGE`] ManageEntry records.
pub async fn list_entries<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    filter: &(impl Unread<Args> + ?Sized),
    offset: u32,
    limit: u32,
    now: Instant,
) -> Result<Vec<Record<G::Value>>, Status> {
    let filter = begin(core, caller, None, now, |door, _| {
        manage_filter(&filter.read()?, door.systems())
    })?;
    let limit = limit.min(MAX_PAGE);
    if limit == 0 {
        return Ok(Vec::new());
    }
    let page = gd
        .manage_list(&filter, offset, limit)
        .await
        .map_err(forwarded)?;
    Ok(served_all(ENTRY_KEYS, page))
}

/// `ListSystems()`: (id, name, entries, bytes) per system.
pub async fn list_systems<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    now: Instant,
) -> Result<Vec<SystemCount>, Status> {
    begin(core, caller, None, now, |_, _| Ok(()))?;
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
    let id = begin(core, caller, None, now, |_, _| {
        if !query.is_empty() {
            arg(query, MAX_QUERY)?;
        }
        entry_id(id)
    })?;
    let mut found = gd.candidates(&id, query).await.map_err(forwarded)?;
    found.truncate(MAX_CANDIDATES);
    Ok(served_all(CANDIDATE_KEYS, found))
}

/// `FixMatch(id, fix)`, an admin's: exactly one of `match` or `title`.
pub async fn fix_match<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    id: &str,
    fix: &(impl Unread<Args> + ?Sized),
    now: Instant,
) -> Status {
    let checked = begin(core, caller, Some(Op::FixMatch), now, |_, _| {
        Ok((entry_id(id)?, Fix::parse(&fix.read()?)?))
    });
    let (id, fix) = match checked {
        Ok(checked) => checked,
        Err(status) => return status,
    };
    status_of(gd.fix_match(&id, &fix).await.map_err(forwarded))
}

/// `SetSystem(ids, system)`, an admin's (ADR-048 A36): a KeptEntry record per entry GameData1 did
/// not file.
pub async fn set_system<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    ids: &[String],
    system: &str,
    now: Instant,
) -> Result<Vec<Record<G::Value>>, Status> {
    let (ids, system) = begin(core, caller, Some(Op::SetSystem), now, |door, _| {
        Ok((entry_ids(ids)?, system_id(system, door.systems())?))
    })?;
    let kept = gd.set_system(&ids, &system).await.map_err(forwarded)?;
    Ok(served_all(KEPT_KEYS, kept))
}

/// `GetSettings()`: the Settings record.
pub async fn get_settings<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    now: Instant,
) -> Result<Record<G::Value>, Status> {
    begin(core, caller, None, now, |_, _| Ok(()))?;
    let settings = gd.get_settings().await.map_err(forwarded)?;
    Ok(served_record(SETTINGS_KEYS, settings))
}

/// `SetSetting(key, value)`, an admin's.
pub async fn set_setting<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    key: &str,
    value: &(impl Unread<ArgValue> + ?Sized),
    now: Instant,
) -> Status {
    match begin(core, caller, Some(Op::SetSetting), now, |_, _| {
        Setting::parse(key, &value.read()?)
    }) {
        Ok(setting) => status_of(gd.set_setting(setting).await.map_err(forwarded)),
        Err(status) => status,
    }
}

/// `DeleteArtwork()`, an admin's (RUY-1834): every box art file goes (GameData1's DeleteArtwork,
/// which announces the entries that had art in EntriesChanged `changed`; the [`Follower`] passes
/// that on).
pub async fn delete_artwork<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    now: Instant,
) -> Status {
    match begin(core, caller, Some(Op::DeleteArtwork), now, |_, _| Ok(())) {
        Ok(()) => status_of(gd.delete_artwork().await.map_err(forwarded)),
        Err(status) => status,
    }
}

/// `OpenArt(ids)` (RUY-1834, ADR-048 A33): the box art of the entries `ids`, for any admitted
/// manager. A manager sees the whole collection (entries that need a system included, as
/// GameData1's OpenArt does), so the ids are not looked up first and nothing is taken out after.
/// The seat, the fds and the check of GameData1's answer are the ROM door's ([`roms::art_seat`],
/// [`roms::fetch_art`]).
pub async fn open_art<G: GameData>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    ids: Vec<String>,
    now: Instant,
) -> Result<OpenedArt<G::Fd>, Status> {
    let (ids, seat) = begin(core, caller, None, now, |door, who| {
        let ids = art_ids(ids).ok_or(Status::InvalidArgument)?;
        let seat = roms::art_seat(door, who, ids.len())?;
        Ok((ids, seat))
    })?;
    roms::fetch_art(core, gd, seat, &ids, |_, _| Ok(())).await
}

/// `ListJobs()`: the jobs of the served kinds, each rebuilt for the caller ([`served_job`]: `mine`
/// when the caller's profile started it).
pub async fn list_jobs<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    now: Instant,
) -> Result<Vec<Record<G::Value>>, Status> {
    let profile = begin(core, caller, None, now, |_, who| Ok(who.profile.clone()))?;
    let jobs = gd.list_jobs().await.map_err(forwarded)?;
    Ok(jobs
        .into_iter()
        .filter_map(|(owner, record)| served_job(&owner, record, &profile))
        .collect())
}

/// `CancelJob(id)`: whose job may be cancelled is GameData1's rule, applied to the actor the door
/// identified (the caller's profile and whether it is an admin, A12.2 point 1); its `not-allowed`
/// comes back unchanged.
pub async fn cancel_job<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    id: &str,
    now: Instant,
) -> Status {
    let checked = begin(core, caller, None, now, |door, who| {
        let actor = Actor {
            profile: who.profile.clone(),
            admin: door.is_admin(&who.profile),
        };
        Ok((arg(id, MAX_JOB_ID)?.to_owned(), actor))
    });
    match checked {
        Ok((id, actor)) => status_of(gd.cancel_job(&id, &actor).await.map_err(forwarded)),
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
    begin(core, caller, None, now, |_, _| Ok(()))?;
    gd.import_available().await.map_err(forwarded)
}

/// `ListLocations()`: the Location records, each rebuilt from [`LOCATION_KEYS`] (A12.2 point 2
/// withdraws A12.1 point 1's "unchanged").
pub async fn list_locations<G: GameDataManage>(
    core: &Mutex<Platform>,
    gd: &G,
    caller: &Caller<'_>,
    now: Instant,
) -> Result<Vec<Record<G::Value>>, Status> {
    begin(core, caller, None, now, |_, _| Ok(()))?;
    let locations = gd.list_locations().await.map_err(forwarded)?;
    Ok(served_all(LOCATION_KEYS, locations))
}

// ---- the signals (A12.2 point 5) ----

/// Who a RomsManage signal goes to now ([`manager::recipients`]).
pub fn recipients(door: &mut Platform) -> Vec<Recipient> {
    manager::recipients(door, &DOOR)
}

/// `EntriesChanged(added, removed, changed)` as the door sends it, from GameData1's: only entry
/// ids, and at most [`MAX_PAGE`] across the three arrays; above that, or when GameData1 sent all
/// its arrays empty, all three are empty, which means "list again" (A12.2 point 5). GameData1's
/// `behind`, the entries whose record here did not change, is not passed on: `None` (no signal)
/// when it sent nothing else (A40 point 4).
pub fn entries_changed(
    added: Vec<String>,
    removed: Vec<String>,
    changed: Vec<String>,
    behind: &[String],
) -> Option<[Vec<String>; 3]> {
    if !behind.is_empty() && added.is_empty() && removed.is_empty() && changed.is_empty() {
        return None;
    }
    let ids = |list: Vec<String>| -> Vec<String> {
        list.into_iter().filter(|id| valid_entry_id(id)).collect()
    };
    let lists = [ids(added), ids(removed), ids(changed)];
    if lists.iter().map(Vec::len).sum::<usize>() > MAX_PAGE as usize {
        return Some(Default::default());
    }
    Some(lists)
}

/// At most two `JobChanged` a second per job (A12.2 point 5; the one pace, `ruya_jobs::pace`).
pub use ruya_jobs::pace::JOB_INTERVAL;

/// Paces GameData1's `JobChanged(owner, job)` for the door on the one pacer,
/// `ruya_jobs::pace::Pacer` (RUY-1384): a job's change goes out at once when none went in the last
/// [`JOB_INTERVAL`], else the latest one waits until the interval is over ([`JobPacer::due`]); a
/// job's final state (`state` "finished") always goes out at once and ends its pacing. A job of
/// another kind is not served (the door's filter). The records are GameData1's: [`served_job`]
/// rebuilds them per recipient.
#[derive(Debug)]
pub struct JobPacer<V> {
    pace: ruya_jobs::pace::Pacer<String, (String, Record<V>)>,
}

impl<V> Default for JobPacer<V> {
    fn default() -> Self {
        JobPacer {
            pace: ruya_jobs::pace::Pacer::default(),
        }
    }
}

impl<V: RecordValue> JobPacer<V> {
    /// A change of a job: `Some` to send now, `None` held back (or not served).
    pub fn offer(
        &mut self,
        owner: String,
        record: Record<V>,
        now: Instant,
    ) -> Option<(String, Record<V>)> {
        let text = |key: &str| record.get(key).and_then(|v| v.text());
        if !text("kind").is_some_and(|kind| JOB_KINDS.contains(&kind)) {
            return None;
        }
        let id = text("id")?.to_owned();
        let last = text("state") == Some(ruya_jobs::record::State::Finished.as_str());
        self.pace.offer(id, (owner, record), last, now)
    }

    /// The held changes whose interval is over at `now`, to send now.
    pub fn due(&mut self, now: Instant) -> Vec<(String, Record<V>)> {
        self.pace.due(now)
    }

    /// When the next held change is due, for the adapter's timer.
    pub fn next_due(&self) -> Option<Instant> {
        self.pace.next_due()
    }
}

// ---- following GameData1 (A12.2 point 5, RUY-1677) ----

/// What GameData1 announced, as the door's one follower takes it: its three signals, and a new
/// owner of its bus name (ruya-gamedata started again). The service reads them off the bus
/// (`roms_manage_dbus::watch_gamedata`), the developer mock's collection makes them itself.
#[derive(Debug)]
pub enum Announced<V> {
    EntriesChanged {
        added: Vec<String>,
        removed: Vec<String>,
        changed: Vec<String>,
        /// Only their snap or title picture changed, which no record here names.
        behind: Vec<String>,
    },
    /// `JobChanged(owner, job)`: GameData1's record, with the profile that started the job.
    JobChanged {
        owner: String,
        job: Record<V>,
    },
    ImportAvailableChanged(bool),
    /// A location's drive came or went.
    LocationsChanged,
    /// GameData1's name has a new owner: whatever the door passed on may be out of date.
    Restarted,
}

/// One RomsManage signal as the door sends it.
#[derive(Debug, PartialEq)]
pub enum Change<V> {
    /// `EntriesChanged(added, removed, changed)`, as [`entries_changed`] made it.
    Entries([Vec<String>; 3]),
    /// `JobChanged(job)`: the record rebuilt for the recipients' profile ([`served_job`]).
    Job(Record<V>),
    ImportAvailable(bool),
    /// `LocationsChanged()`.
    Locations,
}

/// A signal to the connections `names`, each its own unicast copy (a RomsManage signal is never
/// broadcast).
#[derive(Debug, PartialEq)]
pub struct Signal<V> {
    pub names: Vec<String>,
    pub change: Change<V>,
}

/// What the follower passes on, before it knows to whom.
enum Told<V> {
    Entries([Vec<String>; 3]),
    Job(String, Record<V>),
    ImportAvailable(bool),
    Locations,
}

/// Each of `told` as the signals to send now: to [`recipients`], read once, and nothing at all
/// when nobody is admitted (no copy, no permission read beyond the gate's). A job goes to each
/// profile's recipients rebuilt for that profile (its `mine`); a job of a kind the door does not
/// serve goes to no one.
fn fan_out<V: RecordValue>(door: &mut Platform, told: Vec<Told<V>>) -> Vec<Signal<V>> {
    if told.is_empty() {
        return Vec::new();
    }
    let to = recipients(door);
    if to.is_empty() {
        return Vec::new();
    }
    let mut by_profile: BTreeMap<&str, Vec<String>> = BTreeMap::new();
    for r in &to {
        by_profile
            .entry(r.profile.as_str())
            .or_default()
            .push(r.name.clone());
    }
    let all: Vec<String> = to.iter().map(|r| r.name.clone()).collect();
    let mut signals = Vec::new();
    for t in told {
        match t {
            Told::Entries(lists) => signals.push(Signal {
                names: all.clone(),
                change: Change::Entries(lists),
            }),
            Told::ImportAvailable(available) => signals.push(Signal {
                names: all.clone(),
                change: Change::ImportAvailable(available),
            }),
            Told::Locations => signals.push(Signal {
                names: all.clone(),
                change: Change::Locations,
            }),
            Told::Job(owner, record) => {
                for (profile, names) in &by_profile {
                    if let Some(job) = served_job(&owner, copy_of(&record), profile) {
                        signals.push(Signal {
                            names: names.clone(),
                            change: Change::Job(job),
                        });
                    }
                }
            }
        }
    }
    signals
}

/// The manager door's one follower of GameData1 (A12.2 point 5): it takes what GameData1
/// announced ([`Announced`]) and answers the RomsManage signals to send now, each only to
/// [`recipients`] at that moment: `EntriesChanged` through [`entries_changed`] (ids only, at most
/// [`MAX_PAGE`], else "list again"), `JobChanged` through the one [`JobPacer`] (the held ones come
/// out of [`Follower::due`] at [`Follower::next_due`]) and rebuilt per profile, and
/// `ImportAvailableChanged` and `LocationsChanged` as they came. On a new owner of GameData1's name it re-reads: what was
/// held of the old owner's jobs is dropped, one `ImportAvailable` and one `ListJobs` are asked, and
/// the recipients hear "list again", what `ImportAvailable` answers now and each listed job
/// through the pacer (a finished one at once). The jobs are GameData1's alone, so the pacer keys
/// them by GameData1's own id: no job of Store1 or Play1 reaches it ("job-<n>" ids collide across
/// those services; a view that merges them keys by (service, id)). Its state is the follower
/// task's own, never the core's: the core's lock is taken only to find the recipients, never
/// across a GameData1 call.
pub struct Follower<V> {
    jobs: JobPacer<V>,
}

impl<V> Default for Follower<V> {
    fn default() -> Self {
        Follower {
            jobs: JobPacer::default(),
        }
    }
}

impl<V: RecordValue> Follower<V> {
    /// What `announced` makes the door send now (`now`: when it came).
    pub async fn take<G: GameDataManage<Value = V>>(
        &mut self,
        core: &Mutex<Platform>,
        gd: &G,
        announced: Announced<V>,
        now: Instant,
    ) -> Vec<Signal<V>> {
        let told = match announced {
            Announced::EntriesChanged {
                added,
                removed,
                changed,
                behind,
            } => entries_changed(added, removed, changed, &behind)
                .map(Told::Entries)
                .into_iter()
                .collect(),
            Announced::JobChanged { owner, job } => self
                .jobs
                .offer(owner, job, now)
                .map(|(owner, job)| Told::Job(owner, job))
                .into_iter()
                .collect(),
            Announced::ImportAvailableChanged(available) => {
                vec![Told::ImportAvailable(available)]
            }
            Announced::LocationsChanged => vec![Told::Locations],
            Announced::Restarted => {
                // It knows of no open game (`held.rs`).
                with(core, held::gamedata_restarted);
                // Nobody to tell (no manager app runs, the usual case): no GameData1 call.
                self.jobs = JobPacer::default();
                if with(core, |door| recipients(door).is_empty()).unwrap_or(true) {
                    return Vec::new();
                }
                self.reread(gd, now).await
            }
        };
        with(core, |door| fan_out(door, told)).unwrap_or_default()
    }

    /// GameData1 started again (the old owner's held changes are gone): one `ImportAvailable`
    /// and one `ListJobs` (a read that fails tells nothing of its kind; "list again" goes anyway, for the entries and
    /// the locations).
    async fn reread<G: GameDataManage<Value = V>>(&mut self, gd: &G, now: Instant) -> Vec<Told<V>> {
        // A drive that left while nobody served the name is no change to the new owner: it says nothing.
        let mut told = vec![Told::Entries(Default::default()), Told::Locations];
        if let Ok(available) = gd.import_available().await {
            told.push(Told::ImportAvailable(available));
        }
        for (owner, job) in gd.list_jobs().await.unwrap_or_default() {
            if let Some((owner, job)) = self.jobs.offer(owner, job, now) {
                told.push(Told::Job(owner, job));
            }
        }
        told
    }

    /// The held job changes whose interval is over at `now`, as the signals to send now.
    pub fn due(&mut self, core: &Mutex<Platform>, now: Instant) -> Vec<Signal<V>> {
        let told: Vec<Told<V>> = self
            .jobs
            .due(now)
            .into_iter()
            .map(|(owner, job)| Told::Job(owner, job))
            .collect();
        with(core, |door| fan_out(door, told)).unwrap_or_default()
    }

    /// When the next held job change is due, for the follower's timer.
    pub fn next_due(&self) -> Option<Instant> {
        self.jobs.next_due()
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::door::tests::{App, World, APP};
    use crate::door::{Directory, Manager};
    use crate::gamedata::fake::{entry, FakeGameData, FakeManage, FakeValue};
    use crate::library1::fake::{candidate, Library};
    use crate::library1::DefaultApp;
    use crate::limits::{CALLER_RATE, MAX_ART_FDS};
    use crate::roms::{closed, ClosedNotice, Roms, INTERFACE as ROMS};
    use futures_lite::future::block_on;
    use std::sync::Arc;
    use std::time::Duration;

    pub(crate) const MANAGER: &str = "org.ruyaos.RomManager";
    /// The image's admission list as these tests need it.
    const LIST: &str = "org.ruyaos.RomManager roms.manage\norg.ruyaos.Saves saves.manage\n";

    /// The door with both ROM doors registered and `MANAGER` admitted: p1 an admin (active), p2
    /// standard, p3 a kept profile with the guest role, g1 a temporary guest.
    pub(crate) struct T {
        pub(crate) core: Arc<Mutex<Platform>>,
        gd: FakeManage,
        library: Library,
        pub(crate) now: Instant,
        _dir: tempfile::TempDir,
    }

    fn profiles() -> Directory {
        Directory::of(
            [("p1", "admin"), ("p2", "standard"), ("p3", "guest")],
            ["g1"],
        )
    }

    /// Changes to an app's `[Instance]` keys (`image_launch_info`): a key set, or removed (`None`).
    type Change<'a> = (&'a str, Option<&'a str>);
    /// One app of [`setup_with`]: `(n, app, instance, changes)`.
    type AppSpec<'a> = (u32, &'a str, &'a str, &'a [Change<'a>]);

    /// The `[Instance]` key changes of one app of [`setup_with`]: none, a console launch's record.
    const AS_LAUNCHED: &[Change<'_>] = &[];

    /// Apps of `(n, app, instance)` of profile `p<n>` (n 4: the temporary guest `g1`, uid 1004),
    /// each launched by the console from the image's installation: its `.flatpak-info` is
    /// [`image_launch_info`] and the door has its launch record (`GrantLaunch`).
    pub(crate) fn setup(apps: &[(u32, &str, &str)]) -> (T, Vec<App>) {
        let with: Vec<_> = apps
            .iter()
            .map(|(n, a, i)| (*n, *a, *i, AS_LAUNCHED))
            .collect();
        setup_with(&with, true)
    }

    /// The profile of the apps of `n`.
    fn profile_of(n: u32) -> String {
        if n == 4 {
            "g1".to_owned()
        } else {
            format!("p{n}")
        }
    }

    /// Apps of `(n, app, instance, changes)`: their `.flatpak-info` is [`image_launch_info`] with
    /// those changes to its `[Instance]` keys, and each has its launch record when `launched`.
    fn setup_with(apps: &[AppSpec<'_>], launched: bool) -> (T, Vec<App>) {
        setup_image(apps, launched, Some(image_launch_extensions()))
    }

    /// [`setup_with`] on a door that compares the apps' extensions with `image` (`None`: the
    /// image's extensions could not be read at start).
    fn setup_image(
        apps: &[AppSpec<'_>],
        launched: bool,
        image: Option<ImageExtensions>,
    ) -> (T, Vec<App>) {
        let mut w = World::new();
        w.users.0.insert(1004, "ruya-g1".into());
        let made = apps
            .iter()
            .map(|(n, a, i, changes)| w.app_with(*n, a, i, changes))
            .collect();
        let f = w.door();
        let mut door = f
            .door
            .with_manager_apps(ManagerApps::parse(LIST).expect("parses"));
        if let Some(image) = image {
            door = door.with_image_extensions(image);
        }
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
            library: Library::default(),
            now: f.now,
            _dir: f.dir,
        };
        if launched {
            for (n, a, i, _) in apps {
                assert_eq!(t.launch(*n, a, i), Ok(false), "{a} {i}");
            }
        }
        (t, made)
    }

    /// Profiles1 says that `profile` is signed in now.
    pub(crate) fn sign_in(core: &Mutex<Platform>, profile: &str, now: Instant) {
        let mut door = core.lock().expect("core");
        door.follow_profiles(profiles(), profile, now);
    }

    impl T {
        fn door(&self) -> std::sync::MutexGuard<'_, Platform> {
            self.core.lock().expect("core")
        }

        /// `Manage.GrantLaunch` of the instance `instance` of `app` in the profile of `n`.
        fn launch(&self, n: u32, app: &str, instance: &str) -> Result<bool, Status> {
            let scope = ruya_flatpak::scope::instance_scope(app, instance).expect("valid");
            self.door().grant_launch(&profile_of(n), app, &scope, "")
        }

        /// `Manage.EndLaunch` of the instance `instance` of `app` in the profile of `n`.
        pub(crate) fn end_launch(&self, n: u32, app: &str, instance: &str) {
            let scope = ruya_flatpak::scope::instance_scope(app, instance).expect("valid");
            assert_eq!(self.door().end_launch(&profile_of(n), &scope), Ok(false));
        }

        pub(crate) fn active(&self, profile: &str) {
            sign_in(&self.core, profile, self.now);
        }

        /// A request as the adapter runs it: the call, then its reply sent (`replied`).
        pub(crate) fn ask(&self, a: &App, asked: Asked<'_>) -> Result<String, Status> {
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

        pub(crate) fn notices(&self) -> Vec<Notice> {
            drain(&mut self.door())
        }

        fn deny(&self, profile: &str, app: &str) {
            assert_eq!(
                self.door()
                    .set_permission(profile, app, ROMS_MANAGE, false, Manager::Root),
                Status::Ok
            );
        }

        /// HasApp and DefaultApp, each `after` its caller's last call (the rate).
        fn has_app(&self, a: &App, id: &str, now: Instant) -> Result<bool, Status> {
            block_on(has_app(&self.core, &self.library, &a.caller(), id, now))
        }
        fn default_app(&self, a: &App, system: &str, now: Instant) -> Result<PlayApps, Status> {
            let caller = a.caller();
            block_on(default_app(&self.core, &self.library, &caller, system, now))
        }

        /// ChooseDefaultApp as the adapter runs it: the call, then its reply sent.
        fn choose(&self, a: &App, system: &str, now: Instant) -> Result<String, Status> {
            let caller = a.caller();
            let asked = request_default_app(&self.core, &self.library, &caller, system, now);
            let opened = block_on(asked);
            if let Ok(id) = &opened {
                replied(&mut self.door(), id);
            }
            opened
        }

        fn jobs(&self, a: &App) -> Result<Vec<Record<FakeValue>>, Status> {
            block_on(list_jobs(&self.core, &self.gd, &a.caller(), self.now))
        }
    }

    pub(crate) fn import() -> Args {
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
        for ids in [&bad, &good] {
            let c = apps[0].caller();
            assert_eq!(
                block_on(set_system(&t.core, &t.gd, &c, ids, "x", t.now)).err(),
                Some(Status::NotAllowed)
            );
        }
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

    /// Each `[Instance]` key that is not a console launch's from the image's installation, as
    /// `(the key instance_keys_refusal names, the key changed, its value: None removes it)`
    /// (ADR-048 A15.5 as amended by l.2-4).
    fn refused_keys() -> Vec<(&'static str, &'static str, Option<String>)> {
        let var_app = format!("/var/lib/flatpak/app/{MANAGER}/x86_64/stable/c0ffee/files");
        let var_rt = "/var/lib/flatpak/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/c9/files";
        let ctx = |extra: &str| format!("--device=input;{extra};--usb-list=;--usb-list=;");
        vec![
            ("app-path", "app-path", None),
            ("app-path", "app-path", Some(var_app)),
            (
                "app-path",
                "app-path",
                Some(format!(
                    "/home/ruya-p1/.local/share/flatpak/app/{MANAGER}/current"
                )),
            ),
            (
                "app-path",
                "app-path",
                Some(format!(
                    "{IMAGE_APPS}/{MANAGER}.Evil/x86_64/stable/c0ffee/files"
                )),
            ),
            (
                "app-path",
                "app-path",
                Some(format!("{IMAGE_APPS}/{MANAGER}")),
            ),
            (
                "app-path",
                "app-path",
                Some(format!(
                    "{IMAGE_APPS}/org.example.Racer/x86_64/stable/c0ffee/files"
                )),
            ),
            (
                "app-path",
                "app-path",
                Some(format!(
                    "/x{IMAGE_APPS}/{MANAGER}/x86_64/stable/c0ffee/files"
                )),
            ),
            (
                "app-path",
                "app-path",
                Some(format!(
                    "{IMAGE_APPS}/{MANAGER}/../../../../var/lib/flatpak/app/{MANAGER}/x"
                )),
            ),
            ("runtime-path", "runtime-path", None),
            ("runtime-path", "runtime-path", Some(var_rt.to_owned())),
            (
                "runtime-path",
                "runtime-path",
                Some(IMAGE_RUNTIMES.to_owned()),
            ),
            (
                "runtime-path",
                "runtime-path",
                Some(format!(
                    "{IMAGE_RUNTIMES}x/org.example.Platform/x86_64/1/c/files"
                )),
            ),
            (
                "runtime-path",
                "runtime-path",
                Some(format!("{IMAGE_RUNTIMES}/../../../../{var_rt}")),
            ),
            (
                "original-app-path",
                "original-app-path",
                Some("/home/x".into()),
            ),
            (
                "original-app-path",
                "original-app-path",
                Some(String::new()),
            ),
            (
                "original-runtime-path",
                "original-runtime-path",
                Some("/usr".into()),
            ),
            (
                "original-runtime-path",
                "original-runtime-path",
                Some(String::new()),
            ),
            ("extra-args", "extra-args", None),
            ("extra-args", "extra-args", Some(String::new())),
            ("extra-args", "extra-args", Some(ctx("--filesystem=host"))),
            ("extra-args", "extra-args", Some(ctx("--env=LD_PRELOAD=/x"))),
            (
                "extra-args",
                "extra-args",
                Some(ctx("--socket=session-bus")),
            ),
            (
                "extra-args",
                "extra-args",
                Some(ctx("--talk-name=org.freedesktop.Flatpak")),
            ),
            (
                "extra-args",
                "extra-args",
                Some("--device=all;--usb-list=;--usb-list=;".into()),
            ),
            ("devel", "devel", Some("true".into())),
            ("build", "build", Some("true".into())),
            ("sandbox", "sandbox", Some("true".into())),
            ("sandbox", "sandbox", Some("1".into())),
            // ADR-048 A15 amendment (m).5: absent; the image's extension at another commit (a
            // /var copy that shadowed it); an extension the image does not deploy; an
            // unmaintained one (`local`); an empty commit.
            ("runtime-extensions", "runtime-extensions", None),
            (
                "runtime-extensions",
                "runtime-extensions",
                Some(format!("{}={}", IMAGE_LAUNCH_EXTENSION.0, "9".repeat(64))),
            ),
            (
                "runtime-extensions",
                "runtime-extensions",
                Some(format!("org.example.Evil={}", IMAGE_LAUNCH_EXTENSION.1)),
            ),
            (
                "runtime-extensions",
                "runtime-extensions",
                Some(format!("{}=local", IMAGE_LAUNCH_EXTENSION.0)),
            ),
            (
                "runtime-extensions",
                "runtime-extensions",
                Some(format!("{}=", IMAGE_LAUNCH_EXTENSION.0)),
            ),
            // ADR-053, the same for the app's own extension points: absent (the app declares a
            // point); the Platform extension at another commit (a /var copy that shadowed it);
            // an extension the image does not deploy; an unmaintained one; a damaged value; the
            // runtime's extension at its commit does not stand for the app's.
            ("app-extensions", "app-extensions", None),
            (
                "app-extensions",
                "app-extensions",
                Some(format!(
                    "{}={}",
                    IMAGE_LAUNCH_APP_EXTENSION.0,
                    "9".repeat(64)
                )),
            ),
            (
                "app-extensions",
                "app-extensions",
                Some(format!("org.example.Evil={}", IMAGE_LAUNCH_APP_EXTENSION.1)),
            ),
            (
                "app-extensions",
                "app-extensions",
                Some(format!("{}=local", IMAGE_LAUNCH_APP_EXTENSION.0)),
            ),
            (
                "app-extensions",
                "app-extensions",
                Some(format!(
                    "{}={};",
                    IMAGE_LAUNCH_APP_EXTENSION.0, IMAGE_LAUNCH_APP_EXTENSION.1
                )),
            ),
            (
                "app-extensions",
                "app-extensions",
                Some(format!(
                    "{}={}",
                    IMAGE_LAUNCH_APP_EXTENSION.0, IMAGE_LAUNCH_EXTENSION.1
                )),
            ),
        ]
    }

    /// The installation's folders the rule names are ruya_flatpak's image installation's.
    #[test]
    fn the_image_folders_are_the_image_installations() {
        let root = ruya_flatpak::IMAGE_ROOT;
        assert_eq!(IMAGE_APPS, format!("{root}/app"));
        assert_eq!(IMAGE_RUNTIMES, format!("{root}/runtime"));
    }

    /// `ruya-platform --check-instance` (vm-platform-check.sh imageinst): every key the rule
    /// reads, raw, and the rule's verdict; a record of another run is refused with its key.
    #[test]
    fn check_instance_prints_each_key_and_the_rules_verdict() {
        let image = image_launch_extensions();
        let check = |info: &[u8]| check_instance(info, Some(&image));
        let (out, ok) = check(image_launch_info(MANAGER, "77", &[]).as_bytes());
        assert!(ok, "{out}");
        let (ext, commit) = IMAGE_LAUNCH_EXTENSION;
        let (app_ext, app_commit) = IMAGE_LAUNCH_APP_EXTENSION;
        let want = format!(
            "app={MANAGER}\ninstance-id=77\n\
             app-path={IMAGE_APPS}/{MANAGER}/x86_64/stable/{IMAGE_LAUNCH_COMMIT}/files\n\
             runtime-path={IMAGE_RUNTIMES}/org.fedoraproject.KDE6Platform/x86_64/f44/c0ffee/files\n\
             original-app-path=(none)\noriginal-runtime-path=(none)\n\
             extra-args=--device=input;--usb-list=;--usb-list=;\n\
             devel=(none)\nbuild=(none)\nsandbox=(none)\n\
             runtime-extensions={ext}={commit}\napp-extensions={app_ext}={app_commit}\n\
             keys: admitted\n"
        );
        assert_eq!(out, want);
        let (out, ok) =
            check(image_launch_info(MANAGER, "77", &[("original-app-path", Some(""))]).as_bytes());
        assert!(!ok);
        assert!(out.contains("\noriginal-app-path=\n"), "{out}");
        assert!(
            out.ends_with("keys: refused (original-app-path)\n"),
            "{out}"
        );
        // The imageinst shadow case: the image's extension at the /var copy's commit.
        let shadow = format!("{ext}={}", "9".repeat(64));
        let (out, ok) = check(
            image_launch_info(MANAGER, "77", &[("runtime-extensions", Some(&shadow))]).as_bytes(),
        );
        assert!(!ok);
        assert!(
            out.contains(&format!("\nruntime-extensions={shadow}\n")),
            "{out}"
        );
        assert!(
            out.ends_with("keys: refused (runtime-extensions)\n"),
            "{out}"
        );
        // The imageinst shadow case of ADR-053: the apps' Platform extension at the /var copy's
        // commit, printed raw; and the key absent.
        let shadow = format!("{app_ext}={}", "9".repeat(64));
        let (out, ok) = check(
            image_launch_info(MANAGER, "77", &[("app-extensions", Some(&shadow))]).as_bytes(),
        );
        assert!(!ok);
        assert!(
            out.contains(&format!("\napp-extensions={shadow}\n")),
            "{out}"
        );
        assert!(out.ends_with("keys: refused (app-extensions)\n"), "{out}");
        let (out, ok) =
            check(image_launch_info(MANAGER, "77", &[("app-extensions", None)]).as_bytes());
        assert!(!ok);
        assert!(out.contains("\napp-extensions=(none)\n"), "{out}");
        assert!(out.ends_with("keys: refused (app-extensions)\n"), "{out}");
        // The image's extensions could not be read: refused, whatever the record.
        let (out, ok) = check_instance(image_launch_info(MANAGER, "77", &[]).as_bytes(), None);
        assert!(!ok);
        assert!(
            out.ends_with("keys: refused (runtime-extensions)\n"),
            "{out}"
        );
        let (out, ok) = check(b"not a flatpak-info");
        assert!(!ok);
        assert_eq!(out, "keys: refused (flatpak-info)\n");
    }

    /// ADR-048 A15 amendment (m).5: the rule's extension check against the image's installation
    /// and its reserved refs, one row per form: the image's extension at its deployed commit
    /// passes, a shared point's ref (a `flathub` line) passes, and without the image's extensions
    /// read nothing passes.
    #[test]
    fn the_instance_key_rule_checks_the_extensions() {
        let (ext, commit) = IMAGE_LAUNCH_EXTENSION;
        let shared = format!(
            "org.freedesktop.Platform.GL.nvidia-580-95-05={}",
            "7".repeat(64)
        );
        let with = |value: &str| {
            crate::identity::parse_flatpak_info(
                image_launch_info(MANAGER, "1", &[("runtime-extensions", Some(value))]).as_bytes(),
            )
            .expect("a flatpak-info")
            .instance
        };
        let reserved = ReservedRefs::parse(
            "flathub org.freedesktop.Platform.GL.\nprefix org.fedoraproject.Platform.GL.\n",
        )
        .expect("parses");
        let (app_ext, app_commit) = IMAGE_LAUNCH_APP_EXTENSION;
        let image = ImageExtensions::new(
            [(ext, commit), (app_ext, app_commit)].map(|(i, c)| (i.to_owned(), c.to_owned())),
            [],
            reserved,
        );
        let image_ext = format!("{ext}={commit}");
        for passes in [
            image_ext.clone(),
            shared.clone(),
            format!("{image_ext};{shared}"),
            String::new(),
        ] {
            assert_eq!(
                instance_keys_refusal(MANAGER, &with(&passes), Some(&image)),
                None,
                "{passes:?}"
            );
        }
        // Without its flathub line, a shared point's ref is no image extension.
        assert_eq!(
            instance_keys_refusal(MANAGER, &with(&shared), Some(&image_launch_extensions())),
            Some("runtime-extensions")
        );
        assert_eq!(
            instance_keys_refusal(MANAGER, &with(&image_ext), None),
            Some("runtime-extensions"),
            "unreadable image extensions"
        );
    }

    /// ADR-053: `app-extensions` is judged by the same predicate, against the same image read:
    /// the Platform extension at its deployed commit, a shared point's ref and no extension pass;
    /// a shadowed one does not, and without the image's extensions read nothing passes. Absent,
    /// it passes only for an app whose image metadata declares no extension point.
    #[test]
    fn the_instance_key_rule_checks_the_app_extensions() {
        let (app_ext, app_commit) = IMAGE_LAUNCH_APP_EXTENSION;
        let shared = format!(
            "org.freedesktop.Platform.GL.nvidia-580-95-05={}",
            "7".repeat(64)
        );
        let with = |value: Option<&str>| {
            crate::identity::parse_flatpak_info(
                image_launch_info(MANAGER, "1", &[("app-extensions", value)]).as_bytes(),
            )
            .expect("a flatpak-info")
            .instance
        };
        let reserved =
            ReservedRefs::parse("flathub org.freedesktop.Platform.GL.\n").expect("parses");
        let deployed = [IMAGE_LAUNCH_EXTENSION, IMAGE_LAUNCH_APP_EXTENSION]
            .map(|(i, c)| (i.to_owned(), c.to_owned()));
        let image = ImageExtensions::new(deployed.clone(), [], reserved.clone());
        let platform = format!("{app_ext}={app_commit}");
        for passes in [
            platform.clone(),
            shared.clone(),
            format!("{platform};{shared}"),
            String::new(),
        ] {
            assert_eq!(
                instance_keys_refusal(MANAGER, &with(Some(&passes)), Some(&image)),
                None,
                "{passes:?}"
            );
        }
        let shadow = format!("{app_ext}={}", "9".repeat(64));
        for refused in [
            Some(shadow.as_str()),
            Some(&format!("{platform};{shadow}")[..]),
            None,
        ] {
            assert_eq!(
                instance_keys_refusal(MANAGER, &with(refused), Some(&image)),
                Some("app-extensions"),
                "{refused:?}"
            );
        }
        assert_eq!(
            instance_keys_refusal(MANAGER, &with(Some(&platform)), None),
            Some("runtime-extensions"),
            "unreadable image extensions refuse before app-extensions is read"
        );
        // An image whose metadata of the manager declares no extension point: absent passes,
        // for that app only; a shadowed value is still refused.
        let without_point = ImageExtensions::new(deployed, [MANAGER.to_owned()], reserved);
        assert_eq!(
            instance_keys_refusal(MANAGER, &with(None), Some(&without_point)),
            None
        );
        assert_eq!(
            instance_keys_refusal(MANAGER, &with(Some(&shadow)), Some(&without_point)),
            Some("app-extensions")
        );
        let other = crate::identity::parse_flatpak_info(
            image_launch_info(APP, "1", &[("app-extensions", None)]).as_bytes(),
        )
        .expect("a flatpak-info")
        .instance;
        assert_eq!(
            instance_keys_refusal(APP, &other, Some(&without_point)),
            Some("app-extensions"),
            "another app, which the image does not list without a point"
        );
    }

    /// ADR-048 A15.5 as amended by l.2-4: a console launch's keys pass; each other key is
    /// refused and named; `false` flags and a reordered `extra-args` pass.
    #[test]
    fn the_instance_key_rule_names_each_refusal() {
        let keys = |changes: &[(&str, Option<&str>)]| {
            crate::identity::parse_flatpak_info(image_launch_info(MANAGER, "1", changes).as_bytes())
                .expect("a flatpak-info")
                .instance
        };
        let image = image_launch_extensions();
        let image = Some(&image);
        assert_eq!(instance_keys_refusal(MANAGER, &keys(&[]), image), None);
        assert_eq!(
            instance_keys_refusal(
                MANAGER,
                &keys(&[
                    ("devel", Some("false")),
                    ("build", Some("false")),
                    ("sandbox", Some("false")),
                    (
                        "extra-args",
                        Some("--usb-list=;--device=input;--usb-list=;")
                    ),
                ]),
                image
            ),
            None,
            "false flags and another order pass"
        );
        assert_eq!(
            instance_keys_refusal(APP, &keys(&[]), image),
            Some("app-path"),
            "the app path of another id"
        );
        for (want, key, value) in refused_keys() {
            assert_eq!(
                instance_keys_refusal(MANAGER, &keys(&[(key, value.as_deref())]), image),
                Some(want),
                "{key}={value:?}"
            );
        }
    }

    /// A launched listed id whose `[Instance]` keys are not a console launch's from the image's
    /// installation is refused before its arguments are read, on every member: one refusal per
    /// key (`refused_keys`), the launch record there for each. Nothing reaches GameData1.
    #[test]
    fn each_refused_instance_key_is_not_allowed_on_every_member() {
        let rows = refused_keys();
        let instances: Vec<String> = (0..rows.len()).map(|n| (n + 2).to_string()).collect();
        let changes: Vec<[(&str, Option<&str>); 1]> = rows
            .iter()
            .map(|(_, key, value)| [(*key, value.as_deref())])
            .collect();
        let mut apps: Vec<AppSpec<'_>> = vec![(1, MANAGER, "1", AS_LAUNCHED)];
        for (change, instance) in changes.iter().zip(&instances) {
            apps.push((1, MANAGER, instance, change));
        }
        let (t, apps) = setup_with(&apps, true);
        let bad = vec!["../x".to_owned()];
        let wrong_fix: Args = [("nonsense".to_owned(), ArgValue::Other)].into();
        for (a, row) in apps[1..].iter().zip(&rows) {
            let c = a.caller();
            assert_eq!(
                t.ask(a, Asked::Delete(&bad)),
                Err(Status::NotAllowed),
                "{row:?}"
            );
            assert_eq!(
                t.ask(a, Asked::StartImport(&wrong_fix)),
                Err(Status::NotAllowed)
            );
            assert_eq!(
                block_on(fix_match(&t.core, &t.gd, &c, "x", &wrong_fix, t.now)),
                Status::NotAllowed
            );
            assert_eq!(
                block_on(set_system(&t.core, &t.gd, &c, &bad, "x", t.now)).err(),
                Some(Status::NotAllowed)
            );
            assert_eq!(
                block_on(set_setting(
                    &t.core,
                    &t.gd,
                    &c,
                    "dir",
                    &ArgValue::Other,
                    t.now
                )),
                Status::NotAllowed
            );
            assert_eq!(
                block_on(cancel_job(&t.core, &t.gd, &c, "", t.now)),
                Status::NotAllowed
            );
            assert_eq!(
                block_on(list_entries(&t.core, &t.gd, &c, &wrong_fix, 0, 1, t.now)).err(),
                Some(Status::NotAllowed)
            );
            assert_eq!(
                block_on(candidates(&t.core, &t.gd, &c, "x", "", t.now)).err(),
                Some(Status::NotAllowed)
            );
            assert_eq!(t.jobs(a).err(), Some(Status::NotAllowed));
            let now = t.now + Duration::from_secs(5);
            assert_eq!(t.has_app(a, "x", now), Err(Status::NotAllowed));
            assert_eq!(t.default_app(a, "", now), Err(Status::NotAllowed));
            assert_eq!(t.choose(a, "", now), Err(Status::NotAllowed));
        }
        assert!(t.gd.calls().is_empty(), "{:?}", t.gd.calls());
        assert!(t.library.calls().is_empty());
        assert!(t.notices().is_empty());
        assert_eq!(
            t.ask(&apps[0], Asked::Delete(&bad)),
            Err(Status::InvalidArgument),
            "the launched one's arguments are read"
        );
    }

    /// ADR-048 A15 amendment (m).5, fail closed: when the image's installation or reserved refs
    /// could not be read at start, a launched manager app whose every key is a console launch's
    /// is refused all the same, and nothing reaches GameData1.
    #[test]
    fn without_the_images_extensions_read_no_manager_app_is_admitted() {
        let (t, apps) = setup_image(&[(1, MANAGER, "1", AS_LAUNCHED)], true, None);
        assert_eq!(t.jobs(&apps[0]).err(), Some(Status::NotAllowed));
        assert_eq!(
            t.ask(&apps[0], Asked::StartImport(&import())),
            Err(Status::NotAllowed)
        );
        assert!(t.gd.calls().is_empty(), "{:?}", t.gd.calls());
        // The same app on a door that read them is admitted.
        let (t, apps) = setup_with(&[(1, MANAGER, "1", AS_LAUNCHED)], true);
        assert!(t.jobs(&apps[0]).is_ok());
    }

    /// ADR-048 A15.5, amendments k.6 and l.4: the binding is the launch record. Every key passes
    /// (a plain `flatpak run --installation=ruyaos --device=input` reproduces them all), and the
    /// instance is refused until the console's record of it comes: no record, a record of
    /// another app (dropped when the instance is identified), another instance's record, a
    /// record of the instance's scope in another profile; then GrantLaunch admits it, EndLaunch
    /// refuses it again.
    #[test]
    fn the_keys_pass_and_without_its_launch_record_the_instance_is_refused() {
        let (t, apps) = setup_with(
            &[
                (1, MANAGER, "1", AS_LAUNCHED),
                (1, MANAGER, "2", AS_LAUNCHED),
                (1, MANAGER, "3", AS_LAUNCHED),
            ],
            false,
        );
        let refused = |a: &App, why: &str| {
            assert_eq!(t.jobs(a).err(), Some(Status::NotAllowed), "{why}");
            assert_eq!(
                t.ask(a, Asked::StartImport(&import())),
                Err(Status::NotAllowed),
                "{why}"
            );
        };
        refused(&apps[0], "no record: a plain flatpak run");
        // A record of another app under the scope: the identified instance drops it.
        let scope = ruya_flatpak::scope::instance_scope(MANAGER, "2").expect("valid");
        assert_eq!(
            t.door().grant_launch("p1", APP, &scope, ""),
            Err(Status::InvalidArgument),
            "the scope is not an instance scope of that app"
        );
        // Another instance's record, and the scope's record in another profile.
        assert_eq!(t.launch(1, MANAGER, "3"), Ok(false));
        assert_eq!(t.launch(2, MANAGER, "1"), Ok(false));
        refused(&apps[0], "another instance's record, another profile's");
        assert!(
            t.jobs(&apps[2]).is_ok(),
            "the launched instance is admitted"
        );
        // Its own record: admitted without being identified again; its launch's end: refused.
        assert_eq!(t.launch(1, MANAGER, "1"), Ok(false));
        assert!(t.jobs(&apps[0]).is_ok(), "launched");
        assert!(t.ask(&apps[0], Asked::StartImport(&import())).is_ok());
        t.end_launch(1, MANAGER, "1");
        assert_eq!(t.jobs(&apps[0]).err(), Some(Status::NotAllowed), "ended");
    }

    /// ADR-048 A15 amendment l.7, at the host level: each impersonation is a new instance and
    /// scope the console did not launch, so it has no launch record. Its `[Instance]` keys as
    /// that run writes them, most of which pass the key rule (the core case: a plain
    /// `flatpak run --installation=ruyaos --device=input`, `--command`, the portal's `Spawn`
    /// without `--host`, a D-Bus activation), some of which do not (`--env`, `--runtime` from
    /// /var, `--app-path`, `--usr-path`, `--devel`, `--sandbox`, the portal's empty app); every
    /// one is refused. A store app's portal `Spawn` is the store app's own id, not listed. The
    /// genuine Session1-launched instance stays admitted throughout. (`flatpak-spawn --host`
    /// runs outside every instance scope: identity refuses it, `identity.rs`.)
    #[test]
    fn every_impersonation_is_refused_and_the_launched_instance_stays_admitted() {
        let ctx = |extra: &str| format!("--device=input;{extra};--usb-list=;--usb-list=;");
        let env = ctx("--env=LD_PRELOAD=/tmp/x.so");
        let var_rt = "/var/lib/flatpak/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/c9/files";
        let cases: Vec<(&str, Vec<Change<'_>>)> = vec![
            ("(i) a plain run, every key passes", vec![]),
            ("(ii) --command, every key passes", vec![]),
            ("(iv) portal Spawn without --host, every key passes", vec![]),
            ("(vi) a D-Bus activation, every key passes", vec![]),
            ("(ii) --env", vec![("extra-args", Some(env.as_str()))]),
            (
                "(ii) --runtime from /var",
                vec![("runtime-path", Some(var_rt))],
            ),
            (
                "(ii) --app-path",
                vec![("original-app-path", Some("/home/x/app"))],
            ),
            (
                "(ii) --usr-path",
                vec![("original-runtime-path", Some("/home/x/usr"))],
            ),
            ("(ii) --devel", vec![("devel", Some("true"))]),
            ("(ii) --sandbox", vec![("sandbox", Some("true"))]),
            (
                "(iv) portal Spawn, empty app",
                vec![("original-app-path", Some(""))],
            ),
            (
                "(iv) portal Spawn --sandbox",
                vec![("sandbox", Some("true"))],
            ),
            // (v): a store app's portal Spawn is identified as the store app (below).
            ("(v) a store app's portal Spawn", vec![]),
        ];
        let instances: Vec<String> = (0..cases.len()).map(|n| (n + 2).to_string()).collect();
        let mut apps: Vec<AppSpec<'_>> = vec![(1, MANAGER, "1", AS_LAUNCHED)];
        for ((why, changes), instance) in cases.iter().zip(&instances) {
            let id = if why.starts_with("(v)") { APP } else { MANAGER };
            apps.push((1, id, instance, changes));
        }
        let (t, apps) = setup_with(&apps, false);
        assert_eq!(t.launch(1, MANAGER, "1"), Ok(false), "Session1's launch");
        let store_instance = &instances[cases.len() - 1];
        assert_eq!(
            t.launch(1, APP, store_instance),
            Ok(false),
            "the store app's own launch"
        );
        register(&t, &apps.iter().collect::<Vec<_>>());
        for (a, (why, _)) in apps[1..].iter().zip(&cases) {
            assert_eq!(t.jobs(a).err(), Some(Status::NotAllowed), "{why}");
            assert_eq!(
                t.ask(a, Asked::StartImport(&import())),
                Err(Status::NotAllowed),
                "{why}"
            );
        }
        assert!(t.jobs(&apps[0]).is_ok(), "the launcher stays admitted");
        assert_eq!(
            names(&t),
            [apps[0].name.clone()],
            "signals: the launcher alone"
        );
        assert_eq!(
            t.door().grants().records_len(),
            2,
            "no impersonation made a record"
        );
    }

    /// A record whose app is not the identified instance's is dropped when the instance is
    /// identified, and admits nothing.
    #[test]
    fn a_record_of_another_app_is_dropped_and_admits_nothing() {
        const OTHER: &str = "org.ruyaos.Other";
        let (t, apps) = setup_with(&[(1, MANAGER, "1", AS_LAUNCHED)], false);
        // GrantLaunch checks the scope against the app; a record that reached the scope for
        // another app (the grants' own rule) is dropped by the identified instance.
        let scope = ruya_flatpak::scope::instance_scope(MANAGER, "1").expect("valid");
        t.door().grants_mut().launch("p1", OTHER, &scope, None);
        assert_eq!(t.jobs(&apps[0]).err(), Some(Status::NotAllowed));
        assert_eq!(t.door().grants().records_len(), 0, "dropped");
        assert_eq!(t.jobs(&apps[0]).err(), Some(Status::NotAllowed));
    }

    /// ADR-048 A15 amendment k.6: after a restart of Platform1 its records are gone; until
    /// ruya-session's re-grant comes, a manager instance is refused `not-allowed` and skipped by
    /// the signals, and once it comes the instance is admitted again without being identified
    /// again (its connection's identity is kept, the record binds at once).
    #[test]
    fn after_a_restart_the_manager_is_refused_until_the_regrant() {
        let (t, apps) = setup_with(&[(1, MANAGER, "1", AS_LAUNCHED)], false);
        register(&t, &[&apps[0]]);
        assert_eq!(t.jobs(&apps[0]).err(), Some(Status::NotAllowed));
        assert!(names(&t).is_empty(), "the signals skip it");
        assert!(
            t.door().knows(&apps[0].name),
            "identified before the re-grant"
        );
        assert_eq!(t.launch(1, MANAGER, "1"), Ok(false), "the re-grant");
        assert!(t.jobs(&apps[0]).is_ok(), "admitted");
        assert_eq!(names(&t), [apps[0].name.clone()]);
    }

    /// Counts its reads: the adapter's dict or value, converted only when read.
    #[derive(Default)]
    struct Counted(std::sync::atomic::AtomicUsize);

    impl Counted {
        fn reads(&self) -> usize {
            self.0.load(std::sync::atomic::Ordering::SeqCst)
        }
        fn count(&self) {
            self.0.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        }
    }

    impl Unread<Args> for Counted {
        fn read(&self) -> Result<Args, Status> {
            self.count();
            Ok(Args::new())
        }
    }

    impl Unread<ArgValue> for Counted {
        fn read(&self) -> Result<ArgValue, Status> {
            self.count();
            Ok(ArgValue::Bool(true))
        }
    }

    /// A dict or a value argument is not even converted before the caller is admitted (the order
    /// bucket, admit, cap, copy, parse): an unlisted app, a listed one outside the installation,
    /// one whose launch ended and a guest cost no copy; an admitted one's arguments are read.
    #[test]
    fn no_argument_is_read_before_admission() {
        let outside = format!("/var/lib/flatpak/app/{MANAGER}/x86_64/stable/c0ffee/files");
        let (t, apps) = setup_with(
            &[
                (1, APP, "1", AS_LAUNCHED),
                (1, MANAGER, "2", &[("app-path", Some(outside.as_str()))]),
                (3, MANAGER, "3", AS_LAUNCHED),
                (1, MANAGER, "4", AS_LAUNCHED),
                (1, MANAGER, "5", AS_LAUNCHED),
            ],
            true,
        );
        // Its launch ended: no record.
        t.end_launch(1, MANAGER, "5");
        let arg = Counted::default();
        let try_all = |a: &App| {
            let c = a.caller();
            let _ = t.ask(a, Asked::StartImport(&arg));
            let _ = block_on(list_entries(&t.core, &t.gd, &c, &arg, 0, 1, t.now));
            let _ = block_on(fix_match(&t.core, &t.gd, &c, &entry(1), &arg, t.now));
            let _ = block_on(set_setting(&t.core, &t.gd, &c, "artwork", &arg, t.now));
        };
        try_all(&apps[0]);
        try_all(&apps[1]);
        try_all(&apps[4]);
        t.active("p3");
        try_all(&apps[2]);
        assert_eq!(arg.reads(), 0, "refused before any read");
        t.active("p1");
        try_all(&apps[3]);
        assert_eq!(arg.reads(), 4, "the admitted caller's arguments are read");
    }

    /// CancelJob passes the actor the door identified (A12.2 point 1): a standard profile's
    /// reaches GameData1 with `admin` false, an admin's with true; GameData1's `not-allowed`
    /// comes back unchanged.
    #[test]
    fn cancel_job_passes_the_actor_and_gamedata1s_refusal_comes_back() {
        let (t, apps) = setup(&[(2, MANAGER, "1"), (1, MANAGER, "2")]);
        t.active("p2");
        *t.gd.fail.lock().expect("fake") = Some(GameDataStatus::NotAllowed);
        let c = apps[0].caller();
        assert_eq!(
            block_on(cancel_job(&t.core, &t.gd, &c, "job-9", t.now)),
            Status::NotAllowed
        );
        t.active("p1");
        *t.gd.fail.lock().expect("fake") = None;
        assert_eq!(
            block_on(cancel_job(
                &t.core,
                &t.gd,
                &apps[1].caller(),
                "job-9",
                t.now
            )),
            Status::Ok
        );
        assert_eq!(
            t.gd.calls(),
            ["CancelJob job-9 p2 false", "CancelJob job-9 p1 true"]
        );
    }

    // ---- roles ----

    #[test]
    fn the_role_table() {
        let anyone: Vec<Op> = Op::ALL.into_iter().filter(|op| !op.admin_only()).collect();
        assert_eq!(anyone, [Op::StartImport, Op::Play, Op::ChooseDefaultApp]);
        let names: Vec<Option<&str>> = Op::ALL.into_iter().map(Op::action).collect();
        assert_eq!(
            names,
            [
                Some("start-import"),
                Some("delete"),
                Some("play"),
                Some("choose-default-app"),
                Some("move"),
                Some("remove-location"),
                Some("add-location"),
                None,
                None,
                None,
                None
            ],
            "FixMatch, SetSystem, SetSetting and DeleteArtwork are direct calls"
        );
    }

    /// RUY-1399: GameData1 answers FixMatch `busy` while an import or another change runs; the
    /// door forwards it as its own `busy` (ask again), never as `failed`.
    #[test]
    fn a_busy_collection_answers_fix_match_busy() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        t.active("p1");
        *t.gd.fail.lock().expect("fake") = Some(GameDataStatus::Busy);
        let fix: Args = [("title".to_owned(), ArgValue::Str("Racer".into()))].into();
        assert_eq!(
            block_on(fix_match(
                &t.core,
                &t.gd,
                &apps[0].caller(),
                &entry(1),
                &fix,
                t.now
            )),
            Status::Busy
        );
    }

    /// A standard profile may start an import and read; Delete, FixMatch, SetSystem, SetSetting and
    /// DeleteArtwork are an admin's: refused with no request opened and no GameData1 call. CancelJob is forwarded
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
            block_on(set_system(&t.core, &t.gd, &c, &ids, "snes", t.now)).err(),
            Some(Status::NotAllowed)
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
        assert_eq!(
            block_on(delete_artwork(&t.core, &t.gd, &c, t.now)),
            Status::NotAllowed,
            "RUY-1834: the box art is an admin's"
        );
        assert!(t.gd.calls().is_empty());
        assert_eq!(
            block_on(cancel_job(&t.core, &t.gd, &c, "job-1", t.now)),
            Status::Ok
        );
        assert_eq!(
            t.gd.calls(),
            ["CancelJob job-1 p2 false"],
            "the actor reaches GameData1: p2, no admin"
        );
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
        assert_eq!(
            block_on(delete_artwork(&t.core, &t.gd, &apps[2].caller(), t.now)),
            Status::Ok
        );
        assert_eq!(
            t.gd.calls().last().map(String::as_str),
            Some("DeleteArtwork"),
            "an admin's reaches GameData1"
        );
    }

    /// RUY-1416 (A12.1 point 2): Play is a request any admitted non-guest opens, a standard
    /// profile's included. A guest of either kind, an unlisted app and an instance whose launch
    /// ended are `not-allowed`, a malformed id `invalid-argument`, a second request `busy`; the
    /// shell is shown `play` with `{id}`, the shell's `not-found` reaches the app, and the door
    /// calls nothing (it holds no Library1 or Session1 client).
    #[test]
    fn a_play_is_a_request_of_any_admitted_non_guest() {
        let (t, apps) = setup(&[
            (2, MANAGER, "1"),
            (3, MANAGER, "2"),
            (4, MANAGER, "3"),
            (2, APP, "4"),
            (2, MANAGER, "5"),
        ]);
        let id = entry(1);
        t.active("p3");
        assert_eq!(
            t.ask(&apps[1], Asked::Play(&id)),
            Err(Status::NotAllowed),
            "a kept guest-role profile"
        );
        t.active("g1");
        assert_eq!(
            t.ask(&apps[2], Asked::Play(&id)),
            Err(Status::NotAllowed),
            "a temporary guest"
        );
        t.active("p2");
        assert_eq!(
            t.ask(&apps[3], Asked::Play(&id)),
            Err(Status::NotAllowed),
            "an unlisted app"
        );
        t.end_launch(2, MANAGER, "5");
        assert_eq!(
            t.ask(&apps[4], Asked::Play(&id)),
            Err(Status::NotAllowed),
            "an instance the console's launch no longer holds"
        );
        assert!(t.notices().is_empty(), "nothing opened");
        assert_eq!(
            t.ask(&apps[0], Asked::Play("../x")),
            Err(Status::InvalidArgument)
        );
        let request = t
            .ask(&apps[0], Asked::Play(&id))
            .expect("a standard profile plays");
        assert_eq!(t.ask(&apps[0], Asked::Play(&id)), Err(Status::Busy));
        let notices = t.notices();
        let Some(Notice::Requested(p)) = notices.first() else {
            panic!("{notices:?}");
        };
        assert_eq!(
            (p.request.as_str(), p.profile.as_str(), p.app.as_str()),
            (request.as_str(), "p2", MANAGER)
        );
        assert_eq!(
            (p.action.as_str(), &p.args),
            (
                "play",
                &[("id".to_owned(), ArgValue::Str(id.clone()))].into()
            )
        );
        assert_eq!(
            answer(&mut t.door(), &request, "not-found", "", Manager::Shell),
            Status::Ok
        );
        assert_eq!(
            response(&t.notices()),
            (Status::NotFound, String::new(), vec![apps[0].name.clone()])
        );
        assert!(t.gd.calls().is_empty(), "no GameData1 call");
    }

    // ---- which apps play (RUY-1817, ADR-048 A17, A22 and A31) ----

    const EMU: &str = "org.example.Emu";
    const PORT: &str = "play.com.example.port";

    fn emulator(origin: Option<&str>) -> Vec<crate::library1::Candidate> {
        vec![candidate(EMU, "Example Emulator", "emulator", origin)]
    }

    fn port() -> Vec<crate::library1::Candidate> {
        vec![candidate(PORT, "Example Port", "port", None)]
    }

    /// HasApp asks Library1 one thing, `rom:<id>`, for the profile the door identified: its set is
    /// true with an emulator, a port or both, and false with none, whatever the system has.
    #[test]
    fn has_app_asks_the_game_itself_for_the_callers_profile() {
        let (t, apps) = setup(&[(2, MANAGER, "1")]);
        t.active("p2");
        let both = [emulator(Some("only")), port()].concat();
        for (n, (set, system, want)) in (1u8..).zip([
            (port(), vec![], true),
            (emulator(Some("only")), emulator(Some("only")), true),
            (both, emulator(Some("only")), true),
            (vec![], vec![], false),
            // Never so on a console: it shows whose answer is given.
            (vec![], emulator(Some("only")), false),
        ]) {
            let id = entry(n);
            let item = format!("rom:{id}");
            t.library.answers(&item, "ok", set);
            t.library.answers("system:nes", "ok", system);
            let now = t.now + Duration::from_secs(n.into());
            assert_eq!(t.has_app(&apps[0], &id, now), Ok(want), "case {n}");
            assert_eq!(t.library.calls(), [("p2".to_owned(), item)]);
        }
        assert!(t.gd.calls().is_empty(), "nothing is derived from the entry");
    }

    /// DefaultApp is the system's: a port never counts, a default nobody chose says so, and
    /// neither the app ids nor a title that is no default get into the answer.
    #[test]
    fn default_app_tells_the_systems_default_and_nothing_else() {
        let (t, apps) = setup(&[(2, MANAGER, "1")]);
        t.active("p2");
        let app = |name: &str, chosen| {
            let name = name.to_owned();
            Some(DefaultApp { name, chosen })
        };
        let second = candidate("org.example.Two", "Second Emulator", "emulator", None);
        let two = |origin| [emulator(origin), vec![second.clone()]].concat();
        // The system of an entry that only a port plays.
        t.library
            .answers(&format!("rom:{}", entry(1)), "ok", port());
        assert_eq!(t.has_app(&apps[0], &entry(1), t.now), Ok(true));
        t.library.calls();
        for (n, (set, installed, default)) in (1u64..).zip([
            (vec![], false, None),
            (emulator(Some("only")), true, app("Example Emulator", false)),
            (two(None), true, None),
            (two(Some("system")), true, app("Example Emulator", true)),
            (two(Some("system_all")), true, app("Example Emulator", true)),
        ]) {
            t.library.answers("system:nes", "ok", set);
            let now = t.now + Duration::from_secs(n);
            let got = t.default_app(&apps[0], "nes", now).expect("answered");
            let told = format!("{got:?}");
            assert_eq!(got, PlayApps { installed, default }, "case {n}");
            for never in [EMU, PORT, "Example Port", "org.example.Two", "Second"] {
                assert!(!told.contains(never), "{told}");
            }
            let asked = ("p2".to_owned(), "system:nes".to_owned());
            assert_eq!(t.library.calls(), [asked]);
        }
    }

    /// What is no answer is never "no app": each word of Library1 has its status, a malformed
    /// argument is refused without a call, and a Library1 that says nothing is `failed`.
    #[test]
    fn a_library_that_does_not_answer_is_failed_never_no_app() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let a = &apps[0];
        let id = entry(1);
        let mut now = t.now;
        let mut later = || {
            now += Duration::from_secs(2);
            now
        };
        for bad in ["", "x", "rom:1", &format!("rom:{id}"), &"A".repeat(32)] {
            let got = t.has_app(a, bad, later());
            assert_eq!(got, Err(Status::InvalidArgument), "{bad:?}");
        }
        for bad in ["", "N E S", "system:nes", &"n".repeat(300)] {
            let refused = Status::InvalidArgument;
            assert_eq!(t.default_app(a, bad, later()), Err(refused), "{bad:?}");
            assert_eq!(t.choose(a, bad, later()), Err(refused), "{bad:?}");
        }
        assert!(t.library.calls().is_empty());
        for (word, of_game, of_system) in [
            ("unknown", Status::NotFound, Status::Failed),
            ("invalid", Status::Failed, Status::InvalidArgument),
            ("failed", Status::Failed, Status::Failed),
            ("surprise", Status::Failed, Status::Failed),
        ] {
            t.library.answers(&format!("rom:{id}"), word, vec![]);
            t.library.answers("system:nes", word, vec![]);
            assert_eq!(t.has_app(a, &id, later()), Err(of_game), "{word}");
            assert_eq!(t.default_app(a, "nes", later()), Err(of_system), "{word}");
            assert_eq!(t.choose(a, "nes", later()), Err(of_system), "{word}");
        }
        t.library.hangs();
        assert_eq!(t.has_app(a, &id, later()), Err(Status::Failed));
        assert_eq!(t.default_app(a, "nes", later()), Err(Status::Failed));
        assert_eq!(t.choose(a, "nes", later()), Err(Status::Failed));
        assert!(t.notices().is_empty(), "no request was opened");
    }

    /// ChooseDefaultApp is a request of any admitted non-guest: Library1 is asked once whether it
    /// knows the system, then the shell is shown it with the system, no app; its answer reaches the
    /// app without a job.
    #[test]
    fn choosing_a_default_app_is_a_request_the_shell_answers() {
        let (t, apps) = setup(&[(2, MANAGER, "1"), (3, MANAGER, "2"), (4, MANAGER, "3")]);
        t.library.answers("system:nes", "ok", vec![]);
        for (guest, a) in [("p3", &apps[1]), ("g1", &apps[2])] {
            t.active(guest);
            assert_eq!(t.choose(a, "nes", t.now), Err(Status::NotAllowed));
        }
        t.active("p2");
        assert!(t.library.calls().is_empty(), "a guest costs no call");
        let a = &apps[0];
        let mut now = t.now;
        for status in [Status::Ok, Status::Cancelled, Status::Failed] {
            now += Duration::from_secs(1);
            let request = t.choose(a, "nes", now).expect("no app is no refusal");
            let asked = ("p2".to_owned(), "system:nes".to_owned());
            assert_eq!(t.library.calls(), [asked]);
            assert_eq!(t.choose(a, "nes", now), Err(Status::Busy));
            assert!(t.library.calls().is_empty(), "busy costs no call");
            let notices = t.notices();
            let [Notice::Requested(p)] = &notices[..] else {
                panic!("{notices:?}");
            };
            assert_eq!(
                (p.request.as_str(), p.profile.as_str(), p.action.as_str()),
                (request.as_str(), "p2", "choose-default-app")
            );
            let args: Args = [("system".to_owned(), ArgValue::Str("nes".into()))].into();
            assert_eq!(p.args, args);
            let answered = |job: &str| {
                let status = status.as_str();
                answer(&mut t.door(), &request, status, job, Manager::Shell)
            };
            assert_eq!(answered("job-1"), Status::InvalidArgument, "it has no job");
            assert_eq!(answered(""), Status::Ok);
            let heard = (status, String::new(), vec![a.name.clone()]);
            assert_eq!(response(&t.notices()), heard);
        }
        assert!(t.gd.calls().is_empty(), "no GameData1 call");
    }

    /// While Library1 is asked the caller may leave, lose its launch or its profile's turn, or open
    /// another request: nothing opens then.
    #[test]
    fn the_gate_is_passed_again_after_library1_answered() {
        type Meanwhile = fn(&mut Platform, &str, Instant);
        let cases: [(Meanwhile, Status); 4] = [
            (
                |door, name, now| door.name_gone(name, now),
                Status::NotAnApp,
            ),
            (
                |door, _, _| {
                    let scope = ruya_flatpak::scope::instance_scope(MANAGER, "1").expect("valid");
                    door.end_launch("p1", &scope).expect("ended");
                },
                Status::NotAllowed,
            ),
            (
                |door, _, now| {
                    door.follow_profiles(profiles(), "p2", now);
                },
                Status::NotAllowed,
            ),
            (
                |door, name, now| {
                    let who = door.identity_of(name).expect("known").clone();
                    let action = Action::Play { id: entry(1) };
                    open(door, &who, action, now).expect("opens");
                },
                Status::Busy,
            ),
        ];
        for (n, (work, want)) in cases.into_iter().enumerate() {
            let (t, apps) = setup(&[(1, MANAGER, "1")]);
            t.library.answers("system:nes", "ok", vec![]);
            let (core, name, now) = (t.core.clone(), apps[0].name.clone(), t.now);
            t.library
                .meanwhile(move || work(&mut core.lock().expect("core"), &name, now));
            assert_eq!(t.choose(&apps[0], "nes", t.now), Err(want), "case {n}");
            let shown = t.notices();
            let chosen = |n: &Notice| matches!(n, Notice::Requested(p) if p.action != "play");
            assert!(!shown.iter().any(chosen), "case {n}: {shown:?}");
        }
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
                Asked::StartImport(&Args::from([("ids".to_owned(), ArgValue::Other)])),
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
            fix(&[("system", s("snes"))]),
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
                &fix(&[("title", s("Racer"))]),
                t.now
            )),
            Status::Ok
        );
        assert_eq!(
            t.gd.calls(),
            [format!("FixMatch {} Title(\"Racer\")", entry(1))]
        );
    }

    /// ADR-048 A36 points 1 to 3: SetSystem takes 1 to 500 distinct entry ids and a system of the
    /// image's file, else GameData1 is not asked; what it kept comes back in its order, each
    /// record rebuilt from its table; one call takes one token, however many ids.
    #[test]
    fn set_system_takes_its_form_and_answers_the_kept_entries() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let c = apps[0].caller();
        let numbered = |n: usize| -> Vec<String> { (0..n).map(|i| format!("{i:032x}")).collect() };
        let ask = |ids: &[String], system: &str, now: Instant| {
            block_on(set_system(&t.core, &t.gd, &c, ids, system, now))
        };
        let mut at = t.now;
        for (ids, system) in [
            (vec![], "snes"),
            (numbered(501), "snes"),
            (vec![entry(1), entry(2), entry(1)], "snes"),
            (vec!["../x".to_owned()], "snes"),
            (vec![entry(1)], "n64"),
            (vec![entry(1)], ""),
            (vec![entry(1)], "../snes"),
        ] {
            at += Duration::from_secs(1);
            assert_eq!(
                ask(&ids, system, at).err(),
                Some(Status::InvalidArgument),
                "{} ids, {system:?}",
                ids.len()
            );
        }
        assert!(t.gd.calls().is_empty());
        let text = |s: &str| FakeValue::Text(s.into());
        let copy: Record<FakeValue> = [
            ("id".to_owned(), text(&entry(2))),
            ("reason".to_owned(), text("duplicate")),
            ("twin".to_owned(), text(&entry(9))),
            ("twin_title".to_owned(), text("Racer")),
        ]
        .into();
        let gone: Record<FakeValue> = [
            ("id".to_owned(), text(&entry(1))),
            ("reason".to_owned(), text("not-found")),
        ]
        .into();
        let mut served = copy.clone();
        served.insert("path".to_owned(), text("/var/lib/ruyaos/roms"));
        *t.gd.kept.lock().expect("fake") = vec![served, gone.clone()];
        at += Duration::from_secs(60);
        let ids = [entry(2), entry(1)];
        assert_eq!(ask(&ids, "snes", at), Ok(vec![copy, gone]));
        assert_eq!(
            t.gd.calls(),
            [format!("SetSystem {},{} snes", entry(2), entry(1))]
        );
        // The bucket holds as many calls of 500 ids as of one.
        for _ in 1..CALLER_RATE.capacity {
            assert!(ask(&numbered(500), "snes", at).is_ok());
        }
        assert_eq!(
            ask(&numbered(500), "snes", at).err(),
            Some(Status::RateLimited)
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
        let request = |app: &App| {
            let ok = || Ok(pick.clone());
            let mut door = t.door();
            let who = door.identify_caller(&app.caller(), Gate::ActiveProfile, t.now);
            crate::roms::request_access(&mut door, &who.expect("an app"), "pick", ok, t.now)
        };
        let opened = request(&apps[0]);
        assert_eq!(
            opened.status,
            Status::Busy,
            "the ROM door sees the manage request"
        );
        let opened = request(&apps[1]);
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
        t.jobs(&apps[1])
            .expect("another instance of the app, identified and so a name the door knows");
        let mut door = t.door();
        let id = request(
            &mut door,
            &apps[0].caller(),
            Asked::StartImport(&import()),
            t.now,
        )
        .expect("opens");
        assert_eq!(
            answer(&mut door, &id, "ok", "job-7", Manager::Shell),
            Status::Ok
        );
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

    /// ADR-048 A22, A31: a Play the shell cannot start is answered `no-app` (Library1's candidate set for the
    /// entry is empty) or `unavailable` (a member's drive is absent); both reach the instance as they are.
    #[test]
    fn a_play_is_answered_no_app_or_unavailable() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        for (word, expected) in [
            ("no-app", Status::NoApp),
            ("unavailable", Status::Unavailable),
        ] {
            let id = t.ask(&apps[0], Asked::Play(&entry(1))).expect("opens");
            t.notices();
            assert_eq!(
                answer(&mut t.door(), &id, word, "", Manager::Shell),
                Status::Ok,
                "{word}"
            );
            assert_eq!(
                response(&t.notices()),
                (expected, String::new(), vec![apps[0].name.clone()])
            );
        }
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
                answer(&mut door, &id, status, job, Manager::Shell),
                Status::InvalidArgument,
                "{status} {job}"
            );
        }
        assert_eq!(
            answer(&mut door, &entry(9), "ok", "", Manager::Shell),
            Status::InvalidArgument
        );
        assert!(drain(&mut door).is_empty(), "still open");
        assert_eq!(
            answer(&mut door, &id, "not-found", "", Manager::Shell),
            Status::Ok
        );
        assert_eq!(response(&drain(&mut door)).0, Status::NotFound);
        assert_eq!(
            answer(&mut door, &id, "ok", "", Manager::Shell),
            Status::InvalidArgument,
            "answered once"
        );
        drop(door);
        let id = t
            .ask(&apps[0], Asked::StartImport(&import()))
            .expect("opens");
        t.notices();
        assert_eq!(
            answer(&mut t.door(), &id, "ok", "", Manager::Shell),
            Status::InvalidArgument,
            "an import's ok names its job"
        );
        assert_eq!(
            answer(&mut t.door(), &id, "cancelled", "", Manager::Shell),
            Status::Ok
        );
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
        let ended = |t: &T, id: &str, by: EndedBy| {
            let notices = t.notices();
            assert_eq!(response(&notices).0, Status::Cancelled, "{notices:?}");
            assert_eq!(closed(&notices), [(id.to_owned(), by)]);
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
        ended(&t, &id, EndedBy::Timeout);

        let id = t
            .ask(&apps[0], Asked::StartImport(&import()))
            .expect("opens");
        t.notices();
        let scope = ruya_flatpak::scope::instance_scope(MANAGER, "1").expect("valid");
        crate::lifecycle::notify(&mut t.door(), "p1", &scope, "ended", 0, t.now).expect("ended");
        ended(&t, &id, EndedBy::Instance);

        let id = t
            .ask(&apps[1], Asked::StartImport(&import()))
            .expect("opens");
        t.notices();
        t.deny("p1", APP);
        assert!(t.notices().is_empty(), "another app's deny ends nothing");
        t.deny("p1", MANAGER);
        ended(&t, &id, EndedBy::Denied);

        t.active("p2");
        let id = t
            .ask(&apps[2], Asked::StartImport(&import()))
            .expect("opens");
        t.notices();
        let known = Directory::of([("p1", "admin")], []);
        t.door().follow_profiles(known, "p1", t.now);
        ended(&t, &id, EndedBy::Profile);
    }

    impl ClosedNotice for Notice {
        fn closing(&self) -> Option<(String, EndedBy)> {
            match self {
                Notice::Closed { request, by } => Some((request.clone(), *by)),
                _ => None,
            }
        }
    }

    /// RUY-1720: an answer that is not the shell's own (root's) is told to the shell as
    /// `ManageClosed` "root", so a card it shows for the request closes; the shell's own answer
    /// reaches it only as its call's reply; a late answer for an ended request changes nothing
    /// and sends nothing.
    #[test]
    fn an_answer_not_the_shells_own_is_told_to_the_shell() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let ids = vec![entry(1)];
        for (manager, status) in [
            (Manager::Shell, "ok"),
            (Manager::Root, "cancelled"),
            (Manager::Root, "not-found"),
        ] {
            let id = t.ask(&apps[0], Asked::Delete(&ids)).expect("opens");
            t.notices();
            assert_eq!(
                answer(&mut t.door(), &id, status, "", manager),
                Status::Ok,
                "{status}"
            );
            let notices = t.notices();
            assert_eq!(response(&notices).0.as_str(), status);
            let told: Vec<(String, EndedBy)> = match manager {
                Manager::Shell => Vec::new(),
                Manager::Root => vec![(id.clone(), EndedBy::Root)],
            };
            assert_eq!(closed(&notices), told, "{status}");
            for late in [Manager::Shell, Manager::Root] {
                assert_eq!(
                    answer(&mut t.door(), &id, "cancelled", "", late),
                    Status::InvalidArgument,
                    "a late answer"
                );
            }
            assert!(t.notices().is_empty(), "a late answer sends nothing");
        }
    }

    /// RUY-1720 (RUY-1370 for the manager door): a switch or a lock ends the requests of the
    /// profile that left (`cancelled` to the app, `ManageClosed` "profile" to the shell), so a
    /// restarted shell reads none of them back; the shell's own answer that comes after is a
    /// quiet no-op.
    #[test]
    fn a_switch_or_a_lock_ends_the_profiles_manage_requests() {
        let (t, apps) = setup(&[(1, MANAGER, "1"), (2, MANAGER, "2")]);
        for away in ["p2", ""] {
            let id = t
                .ask(&apps[0], Asked::StartImport(&import()))
                .expect("opens");
            t.notices();
            t.active(away);
            let notices = t.notices();
            assert_eq!(response(&notices).0, Status::Cancelled, "{away:?}");
            assert_eq!(closed(&notices), [(id.clone(), EndedBy::Profile)]);
            assert!(
                list_manage_requests(&mut t.door())
                    .expect("served")
                    .is_empty(),
                "{away:?}: nothing of p1 is read back"
            );
            assert_eq!(
                answer(&mut t.door(), &id, "not-allowed", "", Manager::Shell),
                Status::InvalidArgument
            );
            assert!(t.notices().is_empty());
            t.active("p1");
            assert!(t.notices().is_empty(), "signing in ends nothing");
        }
        // The profile that comes in keeps its requests; only the one that left loses its own.
        t.active("p2");
        let theirs = t
            .ask(&apps[1], Asked::StartImport(&import()))
            .expect("p2's opens");
        t.notices();
        t.active("p2");
        assert!(t.notices().is_empty(), "the same answer again ends nothing");
        assert_eq!(
            list_manage_requests(&mut t.door()).expect("served").len(),
            1
        );
        t.active("p1");
        assert_eq!(closed(&t.notices()), [(theirs, EndedBy::Profile)]);
    }

    // ---- games on drives (ADR-048 A42.1, RUY-2290) ----

    /// A location on a drive.
    fn drive() -> String {
        "d".repeat(32)
    }

    fn text(key: &str, value: &str) -> Args {
        [(key.to_owned(), ArgValue::Str(value.to_owned()))].into()
    }

    /// The three requests as an app sends them well: a move of the whole collection, a drive to add and one to
    /// stop using.
    fn drive_requests<'a>(none: &'a dyn Unread<Args>, location: &'a str) -> [Asked<'a>; 3] {
        [
            Asked::Move {
                filter: none,
                location,
                args: none,
            },
            Asked::AddLocation(none),
            Asked::RemoveLocation {
                location,
                args: none,
            },
        ]
    }

    /// Risk 3: only an admin's profile asks, and one that may not learns nothing: a standard profile, either
    /// kind of guest, an unlisted app and a denied one are refused before an argument is read, with no request
    /// opened and no call of GameData1.
    #[test]
    fn only_an_admin_asks_for_the_drives_and_nothing_is_read_before() {
        let (t, apps) = setup(&[
            (2, MANAGER, "1"),
            (3, MANAGER, "2"),
            (4, MANAGER, "3"),
            (1, APP, "4"),
            (1, MANAGER, "5"),
        ]);
        let unread = Counted::default();
        let refused = |profile: &str, a: &App| {
            t.active(profile);
            for asked in drive_requests(&unread, "/run/media/x") {
                assert_eq!(t.ask(a, asked), Err(Status::NotAllowed), "{profile}");
            }
        };
        for (profile, a) in ["p2", "p3", "g1", "p1"].into_iter().zip(&apps) {
            refused(profile, a);
        }
        for asked in drive_requests(&unread, &drive()) {
            let (t, admin) = setup(&[(1, MANAGER, "1")]);
            assert!(t.ask(&admin[0], asked).is_ok(), "an admin's");
        }
        let read = unread.reads();
        assert!(read > 0, "the admin's arguments are read");
        t.deny("p1", MANAGER);
        refused("p1", &apps[4]);
        assert_eq!(unread.reads(), read, "refused before any read");
        assert!(t.gd.calls().is_empty(), "{:?}", t.gd.calls());
    }

    /// Risk 3: the role is an admin's until the player confirmed. Lost before that, the request ends
    /// `not-allowed` with no job, the shell's card closes ("denied") and its late answer is refused; a
    /// request that needs no admin goes on, and a second read of the same roles ends nothing.
    #[test]
    fn a_role_lost_before_the_confirmation_ends_an_admins_request() {
        let none = Args::new();
        let id = drive();
        let ids = vec![entry(1)];
        let plays = entry(1);
        let theirs = drive_requests(&none, &id);
        for asked in theirs.into_iter().chain([Asked::Delete(&ids)]) {
            let (t, apps) = setup(&[(1, MANAGER, "1"), (1, MANAGER, "2")]);
            let request = t.ask(&apps[0], asked).expect("an admin's");
            let play = t.ask(&apps[1], Asked::Play(&plays)).expect("anyone's");
            t.active("p1");
            assert!(closed(&t.notices()).is_empty(), "still an admin");
            let known = Directory::of([("p1", "standard"), ("p2", "admin")], []);
            t.door().follow_profiles(known, "p1", t.now);
            let notices = t.notices();
            let names = vec![apps[0].name.clone()];
            let ended = (Status::NotAllowed, String::new(), names);
            assert_eq!(response(&notices), ended);
            assert_eq!(closed(&notices), [(request.clone(), EndedBy::Denied)]);
            let late = answer(&mut t.door(), &request, "ok", "job-1", Manager::Shell);
            assert_eq!(late, Status::InvalidArgument);
            let open = list_manage_requests(&mut t.door()).expect("served");
            let open: Vec<&str> = open.iter().map(|p| p.request.as_str()).collect();
            assert_eq!(open, [play.as_str()]);
            assert!(t.gd.calls().is_empty(), "the door calls nothing");
        }
    }

    /// Their arguments: ListEntries' filter with its limits, a location of either form, `internal` for a move
    /// alone, and no key of `args`. A path, a volume or a UUID is no location and no key.
    #[test]
    fn the_drive_requests_take_their_form_alone() {
        let none = Args::new();
        let id = drive();
        let many: Vec<String> = (0..=MAX_PAGE).map(|n| format!("{n:032x}")).collect();
        let of_ids = |ids: &[String]| Args::from([("ids".to_owned(), ArgValue::Strs(ids.into()))]);
        let nested = Args::from([("system".to_owned(), ArgValue::Other)]);
        let bad_filters = [
            text("volume", "sdb1"),
            text("sha1s", "x"),
            text("location", "/run/media/ruya-shell/STICK"),
            text("state", "open"),
            text("system", "../nes"),
            of_ids(&[]),
            of_ids(&many),
            nested,
        ];
        let bad_places = [
            "",
            "STICK",
            "/run/media/ruya-shell/STICK",
            "/org/freedesktop/UDisks2/block_devices/sdb1",
            "1234-ABCD",
            "0b0b0b0b-0b0b-0b0b-0b0b-0b0b0b0b0b0b",
        ];
        let some = [text("volume", "sdb1"), text("location", INTERNAL)];
        let to = |filter, location, args| Asked::Move {
            filter,
            location,
            args,
        };
        let no_more = |location, args| Asked::RemoveLocation { location, args };
        let mut bad: Vec<Asked<'_>> = Vec::new();
        bad.extend(bad_filters.iter().map(|f| to(f, &id, &none)));
        bad.extend(bad_places.iter().map(|p| to(&none, p, &none)));
        bad.extend(bad_places.iter().map(|p| no_more(p, &none)));
        bad.push(no_more(INTERNAL, &none));
        for args in &some {
            bad.extend([to(&none, &id, args), no_more(&id, args)]);
            bad.push(Asked::AddLocation(args));
        }
        for (n, asked) in bad.into_iter().enumerate() {
            let (t, apps) = setup(&[(1, MANAGER, "1")]);
            assert_eq!(t.ask(&apps[0], asked), Err(Status::InvalidArgument), "{n}");
            assert!(t.notices().is_empty(), "{n}: the shell is shown nothing");
        }
    }

    /// What the shell is shown of each: the checked arguments and nothing else, the filter with the keys the
    /// app gave; they come back whole for a shell that starts again.
    #[test]
    fn the_shell_is_shown_a_drive_requests_checked_arguments() {
        let none = Args::new();
        let id = drive();
        let ids = vec![entry(1), entry(2)];
        let filter: Args = [
            ("system".to_owned(), ArgValue::Str("snes".into())),
            ("ids".to_owned(), ArgValue::Strs(ids)),
            ("location".to_owned(), ArgValue::Str(INTERNAL.into())),
            ("state".to_owned(), ArgValue::Str("needs-system".into())),
        ]
        .into();
        let shown = |filter: &Args, location: &str| -> Args {
            [
                ("filter".to_owned(), ArgValue::Dict(filter.clone())),
                ("location".to_owned(), ArgValue::Str(location.to_owned())),
            ]
            .into()
        };
        let whole = Asked::Move {
            filter: &none,
            location: INTERNAL,
            args: &none,
        };
        let some = Asked::Move {
            filter: &filter,
            location: &id,
            args: &none,
        };
        let [_, add, remove] = drive_requests(&none, &id);
        for (asked, action, args) in [
            (whole, "move", shown(&none, INTERNAL)),
            (some, "move", shown(&filter, &id)),
            (add, "add-location", Args::new()),
            (remove, "remove-location", text("location", &id)),
        ] {
            let (t, apps) = setup(&[(1, MANAGER, "1")]);
            let request = t.ask(&apps[0], asked).expect("opens");
            assert_eq!(t.ask(&apps[0], asked), Err(Status::Busy));
            let want = ManagePending {
                seq: 0,
                request,
                profile: "p1".into(),
                app: MANAGER.into(),
                action: action.into(),
                args,
            };
            let open = list_manage_requests(&mut t.door()).expect("served");
            let [Notice::Requested(told)] = &t.notices()[..] else {
                panic!("{action}: one request");
            };
            for got in [&open[0], told] {
                let got = ManagePending {
                    seq: 0,
                    ..got.clone()
                };
                assert_eq!(got, want);
            }
        }
    }

    /// Risk 5: an `ok` move and an `ok` add have a job or none, and neither form leaves the request open. No
    /// other status of theirs has one, `read-only` is a move's alone, and an add tells the app nothing of why a
    /// drive was refused.
    #[test]
    fn a_drive_request_ends_with_or_without_a_job() {
        let none = Args::new();
        let id = drive();
        let common = ["cancelled", "not-allowed", "busy", "failed"];
        let long = "j".repeat(MAX_JOB_ID + 1);
        for (n, asked) in drive_requests(&none, &id).into_iter().enumerate() {
            let (moves, adds) = (n == 0, n == 1);
            let ends = |status: &str, job: &str| -> bool {
                let (t, apps) = setup(&[(1, MANAGER, "1")]);
                let request = t.ask(&apps[0], asked).expect("opens");
                t.notices();
                let got = answer(&mut t.door(), &request, status, job, Manager::Shell);
                let notices = t.notices();
                if got == Status::Ok {
                    let (ended, told, _) = response(&notices);
                    assert_eq!((ended.as_str(), told.as_str()), (status, job));
                    return true;
                }
                assert_eq!(got, Status::InvalidArgument);
                assert!(notices.is_empty(), "it stays open");
                false
            };
            assert!(ends("ok", ""), "{n}");
            assert_eq!(ends("ok", "job-1"), moves || adds, "{n}");
            assert!(!ends("ok", &long), "{n}");
            for status in common {
                assert!(ends(status, ""), "{n} {status}");
                assert!(!ends(status, "job-1"), "{n} {status}");
            }
            for status in ["not-found", "invalid-argument"] {
                assert_eq!(ends(status, ""), !adds, "{n} {status}");
            }
            // `unavailable`: the target's drive is, or none of the games can be moved now.
            for status in ["unavailable", "read-only"] {
                assert_eq!(ends(status, ""), moves, "{n} {status}");
            }
            for word in ["no-app", "twin", "unsupported", "no-space", "limit-reached"] {
                assert!(!ends(word, ""), "{n} {word}");
            }
        }
    }

    /// The words that are not every request's: `no-app` is a play's, `unavailable` a play's, a delete's and a
    /// move's, `read-only` a move's (Platform1.xml, ManageResponse).
    #[test]
    fn a_word_of_another_request_is_no_answer() {
        let accepted: Vec<(&str, Vec<&str>)> = Op::ALL
            .into_iter()
            .filter_map(|op| {
                let own = |s: &&Status| {
                    matches!(s, Status::NoApp | Status::Unavailable | Status::ReadOnly)
                        && ends_with(op, **s)
                };
                let words = ANSWERS.iter().filter(own).map(|s| s.as_str()).collect();
                Some((op.action()?, words))
            })
            .collect();
        assert_eq!(
            accepted,
            [
                ("start-import", vec![]),
                ("delete", vec!["unavailable"]),
                ("play", vec!["no-app", "unavailable"]),
                ("choose-default-app", vec![]),
                ("move", vec!["unavailable", "read-only"]),
                ("remove-location", vec![]),
                ("add-location", vec![]),
            ]
        );
    }

    // ---- records ----

    /// No record key, job key or request key of either ROM door names a path, a mount, a volume
    /// or a directory (A12 point 11, A12.1 point 6).
    #[test]
    fn no_record_key_names_a_path_a_mount_a_volume_or_a_dir() {
        let names = |table: Table| -> Vec<&str> { table.iter().map(|(k, _)| *k).collect() };
        let lists: [(&str, Vec<&str>); 8] = [
            ("ManageEntry", names(ENTRY_KEYS)),
            ("Location", names(LOCATION_KEYS)),
            ("Candidate", names(CANDIDATE_KEYS)),
            ("Settings", names(SETTINGS_KEYS)),
            ("ManageJob", names(JOB_KEYS)),
            ("ManageRequest", MANAGE_REQUEST_KEYS.to_vec()),
            ("Rom", names(crate::roms::ROM_KEYS)),
            ("Request", crate::roms::REQUEST_KEYS.to_vec()),
        ];
        for (record, keys) in lists {
            for key in keys {
                let k = key.to_ascii_lowercase();
                assert!(
                    !(k.contains("path")
                        || k.starts_with("mount")
                        || k.starts_with("volume")
                        || k.starts_with("dir")
                        || k.contains("uuid")),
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

    /// A full ruya-jobs record, of `p1`'s import, as the fake carries it, with a profile id and a
    /// `mine` of GameData1's planted.
    fn full_job(id: &str, state: ruya_jobs::record::State) -> Record<FakeValue> {
        use ruya_jobs::record::{JobRecord, RomJobPart};
        let full = JobRecord {
            id: id.into(),
            source: "gamedata",
            kind: "rom-import",
            app: MANAGER.into(),
            title: "USB".into(),
            state,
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
            rom: Some(RomJobPart::default()),
        };
        let mut job = fake_job(&full);
        job.insert("profile".into(), FakeValue::Text("p1".into()));
        job.insert("mine".into(), FakeValue::Bool(true));
        for (key, value) in DRIVE_FACTS {
            job.insert((*key).into(), FakeValue::Text((*value).into()));
        }
        job
    }

    /// Keys of a drive that no record of a door has (ADR-048 A42.1); GameData1 serves the shell the last two.
    const DRIVE_FACTS: &[(&str, &str)] = &[
        ("mount_point", "/run/media/ruya-p1/USB"),
        ("volume_id", "vol-1"),
        ("fs_uuid", "6257-3969"),
        ("label", "USB"),
        ("from", "abababababababababababababababab"),
        ("size", "64000000000"),
    ];

    /// A job record is rebuilt from the allow-list: every other key of a full ruya-jobs record
    /// (its extras `path` and `detail`, `app`, `source` and the rest) and a profile id never
    /// pass, and a job of another kind is not served (A12.1 points 5 and 6). `mine` is the
    /// door's alone: GameData1's is dropped, and the door's says whether the job's owner is the
    /// caller's profile (A12.2 point 1).
    #[test]
    fn a_job_record_keeps_only_the_allow_list_and_mine_is_the_doors() {
        use ruya_jobs::record::State as JobState;
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let job = full_job("job-1", JobState::Running);
        let mut other = job.clone();
        other.insert("kind".into(), FakeValue::Text("install".into()));
        let theirs = full_job("job-2", JobState::Running);
        *t.gd.jobs.lock().expect("fake") = vec![
            ("p1".into(), job.clone()),
            ("p1".into(), other),
            ("p2".into(), theirs),
        ];
        let served = t.jobs(&apps[0]).expect("lists");
        assert_eq!(served.len(), 2, "the other kind is not served");
        let allowed: BTreeSet<&str> = JOB_KEYS.iter().map(|(k, _)| *k).collect();
        let kept: BTreeSet<&str> = served[0].keys().map(String::as_str).collect();
        assert_eq!(kept, allowed, "every key of the allow-list, mine included");
        for never in ["path", "detail", "app", "source", "profile"] {
            assert!(job.contains_key(never), "{never}: the fake serves it");
            assert!(!served[0].contains_key(never), "{never}");
        }
        for (never, _) in DRIVE_FACTS {
            assert!(job.contains_key(*never), "{never}: the fake serves it");
            assert!(!served[0].contains_key(*never), "{never}");
        }
        assert_eq!(served[0]["mine"], FakeValue::Bool(true), "p1's own job");
        assert_eq!(
            served[1]["mine"],
            FakeValue::Bool(false),
            "p2's job, although GameData1 planted a mine true"
        );
        let mut wrong = job.clone();
        wrong.insert("percent".into(), FakeValue::Text("40".into()));
        let rebuilt = served_job("p1", wrong, "p1").expect("a served kind");
        assert!(
            !rebuilt.contains_key("percent"),
            "a key of another signature"
        );
        assert_eq!(
            served_job("", job, "p1").expect("served")["mine"],
            FakeValue::Bool(false),
            "an empty owner is nobody's"
        );
        // A `mine` of GameData1's that is no boolean is dropped too (A21 point 6).
        for planted in [FakeValue::Text("p1".into()), FakeValue::Other("aa{sv}")] {
            for (owner, mine) in [("p1", true), ("p2", false)] {
                let mut odd = full_job("job-3", JobState::Running);
                odd.insert("mine".into(), planted.clone());
                let served = served_job(owner, odd, "p1").expect("served");
                assert_eq!(
                    served["mine"],
                    FakeValue::Bool(mine),
                    "{owner}'s job, {planted:?} planted"
                );
            }
        }
    }

    /// Every forwarded record is rebuilt from its table (A12.2 point 2): a planted `path`,
    /// `mount_point`, `volume_id`, `fs_uuid` or `dir` and a key of another signature never reach the app; the
    /// optional `region` may be absent; a full record keeps every key.
    #[test]
    fn every_forwarded_record_keeps_only_its_tables_keys() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let c = apps[0].caller();
        /// A record of every key of `table` (a text for "s", else by signature), `skip` left
        /// out, with the keys no table holds planted, and `wrong` of another signature.
        fn record(table: Table, skip: &str, wrong: &str) -> Record<FakeValue> {
            let mut r: Record<FakeValue> = table
                .iter()
                .filter(|(k, _)| *k != skip)
                .map(|(k, sig)| {
                    let v = if *sig == "s" {
                        FakeValue::Text(format!("{k}-value"))
                    } else {
                        FakeValue::Other(sig)
                    };
                    ((*k).to_owned(), v)
                })
                .collect();
            let planted = [("path", "/var/lib/ruyaos/roms/snes/x"), ("dir", "snes")];
            for (k, v) in planted.iter().chain(DRIVE_FACTS) {
                r.insert((*k).into(), FakeValue::Text((*v).into()));
            }
            r.insert(wrong.into(), FakeValue::Other("aa{sv}"));
            r
        }
        let keys = |r: &Record<FakeValue>| -> BTreeSet<String> { r.keys().cloned().collect() };
        let want = |table: Table, without: &[&str]| -> BTreeSet<String> {
            table
                .iter()
                .map(|(k, _)| (*k).to_owned())
                .filter(|k| !without.contains(&k.as_str()))
                .collect()
        };

        *t.gd.entries.lock().expect("fake") = vec![
            record(ENTRY_KEYS, "region", "title"),
            record(ENTRY_KEYS, "", "nothing"),
        ];
        let page =
            block_on(list_entries(&t.core, &t.gd, &c, &Args::new(), 0, 10, t.now)).expect("lists");
        assert_eq!(keys(&page[0]), want(ENTRY_KEYS, &["region", "title"]));
        assert_eq!(keys(&page[1]), want(ENTRY_KEYS, &[]), "a full record");

        *t.gd.candidate.lock().expect("fake") = record(CANDIDATE_KEYS, "region", "system");
        let found = block_on(candidates(&t.core, &t.gd, &c, &entry(1), "", t.now)).expect("found");
        assert_eq!(keys(&found[0]), want(CANDIDATE_KEYS, &["region", "system"]));

        *t.gd.settings.lock().expect("fake") = record(SETTINGS_KEYS, "", "x");
        let settings = block_on(get_settings(&t.core, &t.gd, &c, t.now)).expect("read");
        assert_eq!(keys(&settings), want(SETTINGS_KEYS, &[]));

        *t.gd.locations.lock().expect("fake") = vec![record(LOCATION_KEYS, "", "free")];
        let locations = block_on(list_locations(&t.core, &t.gd, &c, t.now)).expect("listed");
        assert_eq!(keys(&locations[0]), want(LOCATION_KEYS, &["free"]));
    }

    /// No table holds an a{sv} or aa{sv} value: records are flat (A12.2 point 2).
    #[test]
    fn records_are_flat() {
        for table in [
            ENTRY_KEYS,
            LOCATION_KEYS,
            CANDIDATE_KEYS,
            SETTINGS_KEYS,
            JOB_KEYS,
            crate::roms::ROM_KEYS,
        ] {
            for (key, sig) in table {
                assert!(!sig.contains("{sv}"), "{key} {sig}");
            }
        }
    }

    // ---- signals ----

    /// The registered connections of `apps`, as `Lifecycle.Register` makes them.
    fn register(t: &T, apps: &[&App]) {
        for a in apps {
            assert_eq!(
                crate::lifecycle::register(&mut t.door(), &a.caller(), t.now),
                Status::Ok
            );
        }
    }

    fn names(t: &T) -> Vec<String> {
        recipients(&mut t.door())
            .into_iter()
            .map(|r| r.name)
            .collect()
    }

    /// A signal goes only to registered connections of listed apps the console launched from
    /// the image's installation that pass the gate again when it is sent (A12.2 point 5): not an
    /// unregistered one, not another app, not one outside the installation, not one whose launch
    /// ended, and no longer after a deny, a profile switch or as a guest.
    #[test]
    fn signals_go_to_registered_admitted_instances_at_send_time() {
        let outside = format!("/var/lib/flatpak/app/{MANAGER}/x86_64/stable/c0ffee/files");
        let (t, apps) = setup_with(
            &[
                (1, MANAGER, "1", AS_LAUNCHED),
                (1, MANAGER, "2", AS_LAUNCHED),
                (1, APP, "3", AS_LAUNCHED),
                (1, MANAGER, "4", &[("app-path", Some(outside.as_str()))]),
                (3, MANAGER, "5", AS_LAUNCHED),
                (1, MANAGER, "6", AS_LAUNCHED),
            ],
            true,
        );
        register(&t, &[&apps[0], &apps[2], &apps[3], &apps[5]]);
        t.end_launch(1, MANAGER, "6");
        assert_eq!(
            recipients(&mut t.door()),
            [Recipient {
                name: apps[0].name.clone(),
                profile: "p1".into()
            }],
            "the registered, listed, installed instance alone"
        );
        t.deny("p1", MANAGER);
        assert!(names(&t).is_empty(), "a deny of roms.manage");
        assert_eq!(
            t.door()
                .clear_permission("p1", MANAGER, ROMS_MANAGE, Manager::Root),
            Status::Ok
        );
        assert_eq!(names(&t), [apps[0].name.clone()], "cleared: allowed again");
        t.active("p2");
        assert!(names(&t).is_empty(), "another profile is active");
        t.active("p3");
        register(&t, &[&apps[4]]);
        assert!(names(&t).is_empty(), "a guest-role profile hears nothing");
        t.active("p1");
        assert_eq!(names(&t), [apps[0].name.clone()]);
    }

    #[test]
    fn entries_changed_carries_at_most_500_ids_else_list_again() {
        let ids = |n: usize, from: usize| -> Vec<String> {
            (from..from + n).map(|i| format!("{i:032x}")).collect()
        };
        let [a, r, c] = entries_changed(ids(200, 0), ids(200, 1000), ids(100, 2000), &[]).unwrap();
        assert_eq!((a.len(), r.len(), c.len()), (200, 200, 100), "500 pass");
        let [a, r, c] = entries_changed(ids(200, 0), ids(200, 1000), ids(101, 2000), &[]).unwrap();
        assert!(
            a.is_empty() && r.is_empty() && c.is_empty(),
            "501: all three empty, list again"
        );
        let [a, r, c] = entries_changed(
            vec!["/var/lib/ruyaos/roms".into(), entry(1)],
            vec!["NOT-AN-ID".into()],
            Vec::new(),
            &[],
        )
        .unwrap();
        assert_eq!(
            (a, r, c),
            (vec![entry(1)], Vec::new(), Vec::new()),
            "ids only"
        );
    }

    /// RUY-1952 (A40 point 4): entries of which only a picture the door does not serve changed are
    /// not passed on, and a signal of nothing else sends nothing, as three empty arrays would mean
    /// "list again".
    #[test]
    fn a_picture_behind_is_no_news_to_the_managers() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        register(&t, &[&apps[0]]);
        let mut f = Follower::default();
        let news = |changed: usize, behind: usize| Announced::EntriesChanged {
            added: Vec::new(),
            removed: Vec::new(),
            changed: ids(changed),
            behind: ids(behind),
        };
        let sent = |lists| {
            [Signal {
                names: vec![apps[0].name.clone()],
                change: super::Change::Entries(lists),
            }]
        };
        assert!(take(&t, &mut f, news(0, 3), t.now).is_empty());
        let told = take(&t, &mut f, news(2, 3), t.now);
        assert_eq!(told, sent([vec![], vec![], ids(2)]));
        let told = take(&t, &mut f, news(0, 0), t.now);
        assert_eq!(told, sent(Default::default()), "list again");
    }

    fn job(id: &str, state: &str) -> Record<FakeValue> {
        [
            ("id".to_owned(), FakeValue::Text(id.into())),
            ("kind".to_owned(), FakeValue::Text("rom-import".into())),
            ("state".to_owned(), FakeValue::Text(state.into())),
        ]
        .into()
    }

    /// At most two JobChanged a second per job, the latest one sent once the interval is over,
    /// and the final state at once (A12.2 point 5); another kind is not served.
    #[test]
    fn job_changes_are_paced_and_the_final_state_always_goes_out() {
        let now = Instant::now();
        let ms = |n: u64| now + Duration::from_millis(n);
        let mut p = JobPacer::default();
        let state = |sent: Option<(String, Record<FakeValue>)>| {
            sent.and_then(|(_, r)| r.get("state").and_then(|v| v.text().map(str::to_owned)))
        };
        assert_eq!(
            state(p.offer("p1".into(), job("j", "queued"), ms(0))),
            Some("queued".into())
        );
        assert_eq!(
            p.offer("p1".into(), job("j", "running"), ms(100)),
            None,
            "held"
        );
        assert_eq!(
            p.offer("p1".into(), job("j", "paused"), ms(200)),
            None,
            "the latest held"
        );
        assert_eq!(
            state(p.offer("p1".into(), job("k", "running"), ms(200))),
            Some("running".into()),
            "another job is paced on its own"
        );
        assert_eq!(p.next_due(), Some(ms(500)));
        assert!(p.due(ms(499)).is_empty());
        let due = p.due(ms(500));
        assert_eq!(due.len(), 1);
        assert_eq!(state(due.into_iter().next()), Some("paused".into()));
        assert_eq!(p.offer("p1".into(), job("j", "running"), ms(600)), None);
        assert_eq!(
            state(p.offer("p1".into(), job("j", "finished"), ms(700))),
            Some("finished".into()),
            "the final state at once"
        );
        assert!(p.due(ms(5000)).is_empty(), "and nothing held of it after");
        assert_eq!(p.next_due(), None);
        let mut other = job("x", "running");
        other.insert("kind".into(), FakeValue::Text("install".into()));
        assert_eq!(
            p.offer("p1".into(), other, ms(0)),
            None,
            "not a served kind"
        );
    }

    // ---- the forwarded calls and the follower (RUY-1677) ----

    /// Each of the twelve forwarded calls maps every GameData1 status (A12 point 7, A12.2 point 6):
    /// its refusals stay what they are, `ok` gives the call's value or `ok`, and a GameData1
    /// failure is `failed`, never `unavailable`.
    #[test]
    fn each_forwarded_call_maps_gamedata1s_statuses() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let c = apps[0].caller();
        let fix: Args = [("title".to_owned(), ArgValue::Str("T".into()))].into();
        let mut at = t.now;
        let mut call = |status: GameDataStatus| -> Vec<Status> {
            *t.gd.fail.lock().expect("fake") = Some(status).filter(|s| *s != GameDataStatus::Ok);
            let mut got = Vec::new();
            let mut next = || {
                at += Duration::from_secs(1);
                at
            };
            let st = |r: Result<(), Status>| r.err().unwrap_or(Status::Ok);
            got.push(st(block_on(list_entries(
                &t.core,
                &t.gd,
                &c,
                &Args::new(),
                0,
                10,
                next(),
            ))
            .map(|_| ())));
            got.push(st(
                block_on(list_systems(&t.core, &t.gd, &c, next())).map(|_| ())
            ));
            got.push(st(block_on(candidates(
                &t.core,
                &t.gd,
                &c,
                &entry(1),
                "",
                next(),
            ))
            .map(|_| ())));
            got.push(block_on(fix_match(
                &t.core,
                &t.gd,
                &c,
                &entry(1),
                &fix,
                next(),
            )));
            got.push(st(block_on(set_system(
                &t.core,
                &t.gd,
                &c,
                &[entry(1)],
                "snes",
                next(),
            ))
            .map(|_| ())));
            got.push(st(
                block_on(get_settings(&t.core, &t.gd, &c, next())).map(|_| ())
            ));
            got.push(block_on(set_setting(
                &t.core,
                &t.gd,
                &c,
                "artwork",
                &ArgValue::Bool(false),
                next(),
            )));
            got.push(st(
                block_on(list_jobs(&t.core, &t.gd, &c, next())).map(|_| ())
            ));
            got.push(block_on(cancel_job(&t.core, &t.gd, &c, "job-1", next())));
            got.push(st(
                block_on(import_available(&t.core, &t.gd, &c, next())).map(|_| ())
            ));
            got.push(st(
                block_on(list_locations(&t.core, &t.gd, &c, next())).map(|_| ())
            ));
            got.push(block_on(delete_artwork(&t.core, &t.gd, &c, next())));
            got
        };
        for (gamedata, door) in [
            (GameDataStatus::Ok, Status::Ok),
            (GameDataStatus::InvalidArgument, Status::InvalidArgument),
            (GameDataStatus::NotFound, Status::NotFound),
            (GameDataStatus::NotAllowed, Status::NotAllowed),
            (GameDataStatus::Busy, Status::Busy),
            (GameDataStatus::InUse, Status::Failed),
            (GameDataStatus::Unavailable, Status::Failed),
            (GameDataStatus::Unsupported, Status::Failed),
            (GameDataStatus::ReadOnly, Status::Failed),
            (GameDataStatus::Twin, Status::Failed),
            (GameDataStatus::NoSpace, Status::Failed),
            (GameDataStatus::LimitReached, Status::Failed),
            (GameDataStatus::Failed, Status::Failed),
        ] {
            assert_eq!(call(gamedata), [door; 12], "{gamedata:?}");
        }
        assert_eq!(
            GameDataStatus::ALL.len(),
            13,
            "every status of GameData1 is above"
        );
    }

    /// RUY-1834, ADR-048 A33: OpenArt is any admitted manager's (a standard profile's too) and sees
    /// the whole collection, an entry that needs a system included; an id without art and one no
    /// entry has are left out. An app that is no manager and a list that is none are refused before
    /// GameData1 is asked. Its seat and fds are the ROM door's: a second call is `busy`, its covers
    /// count until the reply is gone, and past the bound it is `rate-limited` and asks nothing.
    #[test]
    fn open_art_serves_any_admitted_manager_within_the_rom_doors_bounds() {
        let (t, apps) = setup(&[(2, MANAGER, "1"), (2, APP, "2"), (2, MANAGER, "3")]);
        t.active("p2");
        let gd = FakeGameData::default();
        gd.add(1, "snes", 1);
        gd.set_art(1, "c0ver1");
        gd.add(2, "snes", 1);
        gd.add(3, "", 1);
        gd.set_art(3, "c0ver3");
        gd.needs_system(3);
        let in_flight = || {
            t.door()
                .registry_mut()
                .handler_mut::<Roms>(ROMS)
                .expect("registered")
                .fds_in_flight()
        };
        let art =
            |a: &App, ids: Vec<String>| block_on(open_art(&t.core, &gd, &a.caller(), ids, t.now));
        let of = |ns: &[u8]| ns.iter().map(|n| entry(*n)).collect::<Vec<_>>();
        let got = art(&apps[0], of(&[3, 2, 9, 1, 3])).expect("a standard profile's manager");
        let names: Vec<&str> = got.covers().iter().map(|c| c.fd.member.as_str()).collect();
        assert_eq!(
            names,
            [(3, "c0ver3"), (1, "c0ver1")].map(|(n, t)| format!("{}-{t}.webp", entry(n)))
        );
        assert_eq!((in_flight(), gd.live_fds()), (2, 2));
        assert_eq!(art(&apps[0], of(&[1])).err(), Some(Status::Busy));
        drop(got.into_records());
        assert_eq!(
            (in_flight(), gd.live_fds()),
            (0, 0),
            "given back once closed"
        );
        let none = art(&apps[0], of(&[2, 9])).expect("ok");
        assert!(none.covers().is_empty());
        drop(none);

        let asked = || gd.art_opens.load(std::sync::atomic::Ordering::SeqCst);
        let before = asked();
        for bad in [of(&[]), vec![entry(1); 33], vec![entry(1), "x".to_owned()]] {
            assert_eq!(art(&apps[0], bad).err(), Some(Status::InvalidArgument));
        }
        assert_eq!(art(&apps[1], of(&[1])).err(), Some(Status::NotAllowed));
        let full = {
            let mut door = t.door();
            let other = admit(&mut door, &apps[2].caller(), None, t.now).expect("a manager");
            roms::art_seat(&mut door, &other, MAX_ART_FDS).expect("fits")
        };
        assert_eq!(art(&apps[0], of(&[1])).err(), Some(Status::RateLimited));
        assert_eq!(asked(), before, "none of those asked GameData1");
        assert_eq!(in_flight(), MAX_ART_FDS);
        drop(full);
        *gd.art_fail.lock().expect("fake") = Some(GameDataStatus::NotFound);
        assert_eq!(art(&apps[0], of(&[1])).err(), Some(Status::Failed));
        assert_eq!((in_flight(), gd.live_fds()), (0, 0));
    }

    /// The actor CancelJob names is Profiles1's word on the profile, read when the app calls
    /// (A12.2 point 1): an admin made standard cancels as a standard profile from then on.
    #[test]
    fn cancel_jobs_admin_bit_follows_profiles1() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let c = apps[0].caller();
        assert_eq!(
            block_on(cancel_job(&t.core, &t.gd, &c, "job-1", t.now)),
            Status::Ok
        );
        let now = t.now;
        t.door().follow_profiles(
            Directory::of([("p1", "standard"), ("p2", "standard")], ["g1"]),
            "p1",
            now,
        );
        assert_eq!(
            block_on(cancel_job(&t.core, &t.gd, &c, "job-1", t.now)),
            Status::Ok
        );
        assert_eq!(
            t.gd.calls(),
            ["CancelJob job-1 p1 true", "CancelJob job-1 p1 false"]
        );
    }

    fn take(
        t: &T,
        f: &mut Follower<FakeValue>,
        a: Announced<FakeValue>,
        now: Instant,
    ) -> Vec<Signal<FakeValue>> {
        block_on(f.take(&t.core, &t.gd, a, now))
    }

    fn ids(n: usize) -> Vec<String> {
        (0..n).map(|i| format!("{i:032x}")).collect()
    }

    /// The follower passes GameData1's EntriesChanged to the recipients alone, at most 500 ids
    /// else "list again", and with no recipient sends nothing (A12.2 point 5).
    #[test]
    fn the_follower_sends_entries_to_the_recipients_alone_and_lists_again_above_500() {
        let (t, apps) = setup(&[(1, MANAGER, "1"), (1, MANAGER, "2"), (1, APP, "3")]);
        let mut f = Follower::default();
        let changed = |n| Announced::EntriesChanged {
            added: ids(n),
            removed: Vec::new(),
            changed: Vec::new(),
            behind: Vec::new(),
        };
        assert!(
            take(&t, &mut f, changed(3), t.now).is_empty(),
            "nobody registered"
        );
        register(&t, &[&apps[0], &apps[2]]);
        assert_eq!(
            take(&t, &mut f, changed(3), t.now),
            [Signal {
                names: vec![apps[0].name.clone()],
                change: super::Change::Entries([ids(3), vec![], vec![]]),
            }],
            "the registered manager alone"
        );
        assert_eq!(
            take(&t, &mut f, changed(501), t.now),
            [Signal {
                names: vec![apps[0].name.clone()],
                change: super::Change::Entries(Default::default()),
            }],
            "501 ids: list again"
        );
        assert_eq!(
            take(&t, &mut f, Announced::ImportAvailableChanged(true), t.now),
            [Signal {
                names: vec![apps[0].name.clone()],
                change: super::Change::ImportAvailable(true),
            }]
        );
        assert_eq!(
            take(&t, &mut f, Announced::LocationsChanged, t.now),
            [Signal {
                names: vec![apps[0].name.clone()],
                change: super::Change::Locations,
            }]
        );
        t.deny("p1", MANAGER);
        assert!(
            take(&t, &mut f, changed(1), t.now).is_empty(),
            "admitted at send time"
        );
        assert!(t.gd.calls().is_empty(), "no GameData1 call");
    }

    /// The state of the job a signal carries, and its `mine`.
    fn sent_job(signals: &[Signal<FakeValue>]) -> Vec<(String, FakeValue)> {
        signals
            .iter()
            .filter_map(|s| match &s.change {
                super::Change::Job(j) => Some((
                    j["state"].text().unwrap_or_default().to_owned(),
                    j["mine"].clone(),
                )),
                _ => None,
            })
            .collect()
    }

    /// The follower paces JobChanged (two a second per job, the held one when its interval is
    /// over, the final state at once) and rebuilds it for the recipients' profile (A12.2 point 5).
    #[test]
    fn the_follower_paces_job_changes_and_always_sends_the_final_state() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        register(&t, &[&apps[0]]);
        let mut f = Follower::default();
        let ms = |n: u64| t.now + Duration::from_millis(n);
        let changed = |owner: &str, state: &str| Announced::JobChanged {
            owner: owner.into(),
            job: job("job-1", state),
        };
        let mine = FakeValue::Bool(true);
        assert_eq!(
            sent_job(&take(&t, &mut f, changed("p1", "running"), ms(0))),
            [("running".to_owned(), mine.clone())]
        );
        assert!(
            take(&t, &mut f, changed("p1", "paused"), ms(100)).is_empty(),
            "held"
        );
        assert_eq!(f.next_due(), Some(ms(500)));
        assert!(f.due(&t.core, ms(499)).is_empty());
        assert_eq!(
            sent_job(&f.due(&t.core, ms(500))),
            [("paused".to_owned(), mine.clone())],
            "the held one when its interval is over"
        );
        assert!(take(&t, &mut f, changed("p1", "running"), ms(600)).is_empty());
        assert_eq!(
            sent_job(&take(&t, &mut f, changed("p1", "finished"), ms(700))),
            [("finished".to_owned(), mine)],
            "the final state at once"
        );
        assert!(f.due(&t.core, ms(5000)).is_empty() && f.next_due().is_none());
        assert_eq!(
            sent_job(&take(
                &t,
                &mut f,
                Announced::JobChanged {
                    owner: "p2".into(),
                    job: job("job-2", "running")
                },
                ms(800)
            )),
            [("running".to_owned(), FakeValue::Bool(false))],
            "another profile's job is not mine"
        );
    }

    /// RUY-2307: GameData1's new owner knows of no open game: every instance that has one is told again, also when no
    /// manager app runs. One that ended before that was heard, and that no owner was told of yet, stays due.
    #[test]
    fn a_new_gamedata1_makes_every_open_game_due() {
        let (t, _) = setup(&[(1, APP, "1")]);
        let instance = ("p1".to_owned(), "scope".to_owned());
        let ended = ("p1".to_owned(), "ended".to_owned());
        let mut tokens = {
            let mut door = t.door();
            let holders = &mut crate::roms::handler(&mut door).unwrap().holders;
            let tokens = [&ended, &instance].map(|i| holders.begin(i, &entry(1)));
            holders.end_where(|i| *i == ended);
            tokens
        };
        tokens.sort();
        take(&t, &mut Follower::default(), Announced::Restarted, t.now);
        let mut door = t.door();
        let holders = &crate::roms::handler(&mut door).unwrap().holders;
        assert_eq!(holders.due(), tokens);
    }

    /// A new owner of GameData1's name makes the follower re-read: what it held of the old
    /// owner's jobs goes, one ImportAvailable and one ListJobs are asked, and the recipients hear
    /// "list again" (entries and locations), the drive's state and every listed job; with no recipient nothing is asked.
    #[test]
    fn a_new_owner_of_gamedata1_makes_the_follower_reread() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        let mut f = Follower::default();
        let ms = |n: u64| t.now + Duration::from_millis(n);
        assert!(take(&t, &mut f, Announced::Restarted, ms(0)).is_empty());
        assert!(t.gd.calls().is_empty(), "nobody to tell: no GameData1 call");
        register(&t, &[&apps[0]]);
        let changed = |state: &str| Announced::JobChanged {
            owner: "p1".into(),
            job: job("job-1", state),
        };
        take(&t, &mut f, changed("running"), ms(0));
        assert!(
            take(&t, &mut f, changed("paused"), ms(100)).is_empty(),
            "held"
        );
        *t.gd.jobs.lock().expect("fake") = vec![("p1".into(), job("job-9", "queued"))];
        let signals = take(&t, &mut f, Announced::Restarted, ms(200));
        assert_eq!(t.gd.calls(), ["ImportAvailable", "ListJobs"]);
        let changes: Vec<&super::Change<FakeValue>> = signals.iter().map(|s| &s.change).collect();
        assert_eq!(changes.len(), 4, "{signals:?}");
        assert_eq!(
            *changes[0],
            super::Change::Entries(Default::default()),
            "list again"
        );
        assert_eq!(*changes[1], super::Change::Locations);
        assert_eq!(*changes[2], super::Change::ImportAvailable(true));
        assert_eq!(
            sent_job(&signals),
            [("queued".to_owned(), FakeValue::Bool(true))]
        );
        assert!(
            signals.iter().all(|s| s.names == [apps[0].name.clone()]),
            "to the recipients alone"
        );
        assert_eq!(f.next_due(), None, "the old owner's held change is gone");
        assert!(f.due(&t.core, ms(5000)).is_empty());
    }

    #[test]
    fn the_manager_interface_is_admitted_by_no_one_key_and_is_served() {
        let (t, apps) = setup(&[(1, MANAGER, "1")]);
        crate::door::tests::assert_hooks_only::<RomsManage>(
            &mut t.door(),
            &apps[0].caller(),
            INTERFACE,
            t.now,
        );
    }
}
