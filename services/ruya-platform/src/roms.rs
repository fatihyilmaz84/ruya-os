//! The ROM door's pure core (`org.ruyaos.Platform1.Roms`, ADR-048 A1, A10 and A11; the D-Bus
//! surface is RUY-1357). An app instance asks for ROMs with a request; the request's answer comes
//! later, to that instance alone; with a grant it lists and opens ROMs as read-only fds that the
//! door forwards from GameData1 and closes right after its reply.
//!
//! - **What a request reveals** (A11 point 1). `RequestRomAccess` answers at once only for reasons
//!   that do not depend on the collection (`not-an-app`, `invalid-argument`, `busy`,
//!   `rate-limited`, `failed`, `not-allowed` for a profile that is not the active one); else it
//!   opens a request (`ok` and its id). The request then ends `ok`, `cancelled` or `failed`
//!   ([`Notice::Response`]). For `hash`, `system` and `all` the stored keys are read first and no
//!   GameData1 call is made before them: a stored no ends the request `cancelled` at once (a
//!   `hash`: a no for each SHA-1 it names; a no for some stops those, ADR-048 A39); an
//!   allow looks the collection up (`hash`; `system` and `all` are `ok` at once, entries or not);
//!   an unset key asks the shell ([`Notice::Requested`]). `pick` always asks the shell. The door
//!   calls GameData1 only after a stored allow, after the player's answer (to check its ids) or for
//!   the ROM the instance was started with.
//! - **The ROM the player started comes first** (A24, A32). Every `hash` that is not refused, a
//!   stored allow's too, and every `pick` waits, unseen by the shell, while the instance's launch
//!   record may still come (`Platform::launch_record_due`: at most 8 s after the instance's first
//!   call). A record with a ROM the request asks for answers it `ok` with that ROM alone, which the
//!   record already holds ([`grant_launch`], [`finish_lookup`]): nothing is stored or granted, also
//!   when the keys allow more. A `hash` made after the record gets it the same way. Every other
//!   end of the wait goes on by the stored keys as they are then ([`go_on`]): what a stored allow
//!   matched is kept ungranted until there ([`Matches`]). The 8 s are for the record, not for its
//!   ROM: once it names one, the request waits for that ROM's lookup as long as GameData1's call
//!   takes (A32.8). `system` and `all` never wait.
//! - **One request per instance** (`busy`), ended by the player's answer, the app's cancel, the
//!   instance's end, its profile leaving the active seat (a switch, a lock, its removal), or
//!   [`REQUEST_FOR`]; the shell hears every end of a request it was shown that it did not give
//!   itself, with who ended it ([`EndedBy`]). After [`MAX_REFUSALS`] cancels or denies by the player every further request of
//!   the instance ends `cancelled` at once; an end the door gives itself never counts. A request
//!   outlives the shell: a restarted shell reads [`list_access_requests`].
//! - **ListRoms and OpenRom** outside a grant are `not-allowed` whether or not the id exists;
//!   `not-found` only for an id the instance holds whose entry has gone. One `OpenRom` in flight
//!   per instance (`busy`), at most [`MAX_FDS_IN_FLIGHT`] fds in flight in all (`rate-limited`,
//!   and every fd of that call closed: a set is never split). A successful `OpenRom` leaves a
//!   held-open record (instance, entry id) that ends with the instance or the profile, never with
//!   a withdrawn grant (the fds stay valid) or a connection that left. GameData1 is told what each instance
//!   has open, so that no move takes it (`held.rs`).
//! - **OpenRomArt** answers up to 32 covers (A33): one art call in flight per instance, beside its
//!   `OpenRom`; at most [`MAX_ART_FDS`] of the fds in flight are covers, reserved whole before
//!   GameData1 is asked ([`fetch_art`], the manager's `OpenArt` too). An entry the instance may
//!   not see, a missing one and one without art are left out alike.
//!
//! The flows that call GameData1 (`finish_lookup`, `answer_access`, `list_roms`, `open_rom`) take
//! the core's lock only between the calls, never across one. Everything the adapter sends
//! (`RomAccessResponse`, `AccessRequested`, `AccessClosed`) waits in an outbox: [`drain`] after
//! every call that may have changed it, the hooks' (an instance's end, a profile's) included.

use std::any::Any;
use std::collections::hash_map::RandomState;
use std::collections::{BTreeMap, BTreeSet};
use std::hash::{BuildHasher, Hasher};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use ruya_ids::{
    art_ids, valid_art_token, valid_entry_id, valid_sha1, valid_system_id, MAX_ENTRY_MEMBERS,
    MAX_SYSTEM_ID,
};
use ruya_systems::Systems;

use crate::capabilities::{known_system, rom_key, State};
use crate::door::{arg, with, Gate, Manager, Platform, Refusal};
use crate::gamedata::{Cover, Entry, Filter, GameData, GameDataStatus, RecordValue};
use crate::grants::MAX_PER_INSTANCE;
use crate::held::{self, Holders};
use crate::identity::{Caller, Identity};
use crate::limits::{
    MAX_ART_FDS, MAX_FDS_IN_FLIGHT, MAX_PAGE, MAX_REFUSALS, MAX_REQUEST, MAX_ROM_ID, MAX_ROM_SCOPE,
    MAX_SHA1S, REQUEST_FOR,
};
use crate::record::{served_record, Table};
use crate::registry::Handler;
use crate::Status;

pub const INTERFACE: &str = "org.ruyaos.Platform1.Roms";

/// The table of the ROM record `ListRoms` serves, each key with its signature (A1; the XML's
/// Entry block, which `tests/contract.rs` checks this against): every record GameData1 gives is
/// rebuilt from it (`record::served_record`, ADR-048 A12.2 point 2).
pub const ROM_KEYS: Table = &[
    ("id", "s"),
    ("title", "s"),
    ("system", "s"),
    ("region", "s"),
    ("hashes", "a{ss}"),
    // The bytes before the dump in the primary member, a copier header (ADR-048 A23): the hashes
    // are of the bytes after them.
    ("header", "u"),
    ("members", "a(sta{ss})"),
    ("discs", "u"),
    ("available", "b"),
    ("identified", "b"),
    // The version token of the entry's box art, "" for none (RUY-1796): forwarded unchanged; the
    // fd is OpenRomArt's (RUY-1798).
    ("art", "s"),
];

/// The keys of `ListAccessRequests`' Request record (`roms_dbus::request_record`).
pub const REQUEST_KEYS: &[&str] = &["request", "profile", "app", "scope", "args"];

/// (profile, scope): one app instance, as `grants.rs` keys it.
pub(crate) type Instance = (String, String);

/// How long an OpenRom waits for a move that writes the entry's new place, and how often it asks.
const INDEX_WRITE_FOR: Duration = Duration::from_secs(5);
const ASK_AGAIN: Duration = Duration::from_millis(100);

pub(crate) fn instance(id: &Identity) -> Instance {
    (id.profile.clone(), id.scope.clone())
}

/// One value of a request's `args` (a{sv}) as the adapter read it; any other type is `Other`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ArgValue {
    Str(String),
    Bool(bool),
    Strs(Vec<String>),
    /// What the door shows the shell of a filter it checked; read from an app, a dict in a dict is `Other`.
    Dict(Args),
    Other,
}

pub type Args = BTreeMap<String, ArgValue>;

/// A request's scope with its arguments (A11 point 2).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Scope {
    /// The shell's picker over one system; `several` lets the player pick up to
    /// [`MAX_PER_INSTANCE`] entries, else one.
    Pick { system: String, several: bool },
    /// The entries whose primary SHA-1 is one of `sha1s` (1 to [`MAX_SHA1S`], distinct).
    Hash { system: String, sha1s: Vec<String> },
    /// Every entry of one system.
    System { system: String },
    /// The whole collection.
    All,
}

/// A system id of the systems file: `invalid-argument` for another, `failed` when the file was
/// not read (`capabilities::known_system`, the one place the systems decide).
pub(crate) fn system_id(s: &str, systems: Option<&Systems>) -> Result<String, Status> {
    let s = system_form(s)?;
    known_system(&system_key(&s), systems)?;
    Ok(s)
}

/// A system id by its form alone: whether the console knows it is for the service it is asked of.
pub(crate) fn system_form(s: &str) -> Result<String, Status> {
    let s = arg(s, MAX_SYSTEM_ID)?;
    if valid_system_id(s) {
        Ok(s.to_owned())
    } else {
        Err(Status::InvalidArgument)
    }
}

fn system_key(system: &str) -> String {
    format!("roms.{system}")
}

const ALL_KEY: &str = "roms.all";

impl Scope {
    /// `RequestRomAccess`' `scope` and `args`: an unknown scope, an unknown or missing key, a
    /// value of another type or form is `invalid-argument`.
    pub fn parse(scope: &str, args: &Args, systems: Option<&Systems>) -> Result<Scope, Status> {
        let scope = arg(scope, MAX_ROM_SCOPE)?;
        let keys: &[&str] = match scope {
            "pick" => &["system", "several"],
            "hash" => &["system", "sha1s"],
            "system" => &["system"],
            "all" => &[],
            _ => return Err(Status::InvalidArgument),
        };
        if args.keys().any(|k| !keys.contains(&k.as_str())) {
            return Err(Status::InvalidArgument);
        }
        let system = || match args.get("system") {
            Some(ArgValue::Str(s)) => system_id(s, systems),
            _ => Err(Status::InvalidArgument),
        };
        Ok(match scope {
            "pick" => Scope::Pick {
                system: system()?,
                several: match args.get("several") {
                    None => false,
                    Some(ArgValue::Bool(b)) => *b,
                    Some(_) => return Err(Status::InvalidArgument),
                },
            },
            "hash" => {
                let Some(ArgValue::Strs(sha1s)) = args.get("sha1s") else {
                    return Err(Status::InvalidArgument);
                };
                let distinct: BTreeSet<&String> = sha1s.iter().collect();
                if sha1s.is_empty()
                    || sha1s.len() > MAX_SHA1S
                    || distinct.len() != sha1s.len()
                    || !sha1s.iter().all(|s| valid_sha1(s))
                {
                    return Err(Status::InvalidArgument);
                }
                Scope::Hash {
                    system: system()?,
                    sha1s: sha1s.clone(),
                }
            }
            "system" => Scope::System { system: system()? },
            _ => Scope::All,
        })
    }

    /// The scope's name, as `AccessRequested` and `ListAccessRequests` carry it.
    pub fn name(&self) -> &'static str {
        match self {
            Scope::Pick { .. } => "pick",
            Scope::Hash { .. } => "hash",
            Scope::System { .. } => "system",
            Scope::All => "all",
        }
    }

    /// The arguments, every key written (a default included): what the shell is shown.
    pub fn args(&self) -> Args {
        let s = |v: &str| ArgValue::Str(v.to_owned());
        let mut args = Args::new();
        match self {
            Scope::Pick { system, several } => {
                args.insert("system".into(), s(system));
                args.insert("several".into(), ArgValue::Bool(*several));
            }
            Scope::Hash { system, sha1s } => {
                args.insert("system".into(), s(system));
                args.insert("sha1s".into(), ArgValue::Strs(sha1s.clone()));
            }
            Scope::System { system } => {
                args.insert("system".into(), s(system));
            }
            Scope::All => {}
        }
        args
    }

    fn system(&self) -> Option<&str> {
        match self {
            Scope::Pick { system, .. } | Scope::Hash { system, .. } | Scope::System { system } => {
                Some(system)
            }
            Scope::All => None,
        }
    }

    /// Is an entry of `system` with the primary SHA-1 `sha1` one this scope asks for?
    fn takes(&self, system: &str, sha1: &str) -> bool {
        self.system().is_none_or(|s| s == system)
            && match self {
                Scope::Hash { sha1s, .. } => sha1s.iter().any(|s| s == sha1),
                _ => true,
            }
    }

    /// The GameData1 filter of the entries this scope asks for, among `ids` when given.
    fn filter(&self, ids: Option<Vec<String>>) -> Filter {
        Filter {
            system: self.system().map(str::to_owned),
            sha1s: match self {
                Scope::Hash { sha1s, .. } => Some(sha1s.clone()),
                _ => None,
            },
            ids,
        }
    }

    /// May the ROM the instance was started with answer this scope (A24.6: never a library's)?
    fn takes_launch_rom(&self) -> bool {
        matches!(self, Scope::Pick { .. } | Scope::Hash { .. })
    }

    /// The key a library scope's answer stores or grants (`roms.<system>`, `roms.all`).
    fn library_key(&self) -> Option<String> {
        match self {
            Scope::System { system } => Some(system_key(system)),
            Scope::All => Some(ALL_KEY.to_owned()),
            Scope::Pick { .. } | Scope::Hash { .. } => None,
        }
    }
}

/// What the stored keys say of a request, before any GameData1 call.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Probe {
    /// A stored no: `cancelled` at once. A `hash` only when each SHA-1 it names has one.
    Deny,
    /// A `hash` with a denied SHA-1, nothing allowed and one that has no choice: `cancelled` too,
    /// unless the instance was started with a ROM of the request that is not denied.
    DenyUnlessStarted,
    /// A library scope allowed: `ok` at once.
    Allow,
    /// A `hash` with an allowed key for a SHA-1 that is not denied (its own or a library's): look
    /// the collection up; the keys that allow it.
    Lookup(Admit),
    /// Unset: the shell asks the player.
    Ask,
}

/// The keys that decide a `hash` lookup: its allowed and its denied `rom.<sha1>` keys and the
/// first allowed library key (`roms.<system>`, else `roms.all`).
#[derive(Debug, Clone, PartialEq, Eq)]
struct Admit {
    roms: BTreeSet<String>,
    denied: BTreeSet<String>,
    library: Option<String>,
}

impl Admit {
    /// The keys a matched entry is held under (A4: the withdrawal of one ends the id): its own
    /// `rom.<sha1>`, and the library key when that is what allows it; `None` when it is denied or
    /// neither allows it.
    fn keys_for(&self, sha1: &str) -> Option<Vec<String>> {
        let own = rom_key(sha1);
        if self.denied.contains(&own) {
            None
        } else if self.roms.contains(&own) {
            Some(vec![own])
        } else {
            self.library.clone().map(|library| vec![own, library])
        }
    }
}

/// The probe of `scope` from the states of its keys, read with one `use_states`.
fn probe(door: &Platform, id: &Identity, scope: &Scope) -> Result<Probe, Status> {
    let allowed = |s: &State| *s == State::Allow;
    Ok(match scope {
        Scope::Pick { .. } => Probe::Ask,
        Scope::Hash { system, sha1s } => {
            let mut keys: Vec<String> = sha1s.iter().map(|s| rom_key(s)).collect();
            keys.push(system_key(system));
            keys.push(ALL_KEY.to_owned());
            let refs: Vec<&str> = keys.iter().map(String::as_str).collect();
            let states = door.use_states(id, &refs)?;
            let (roms, library) = states.split_at(sha1s.len());
            let denied = |s: &State| *s == State::Deny;
            if roms.iter().all(denied) {
                Probe::Deny
            } else if states.iter().any(allowed) {
                let in_state = |state: State| {
                    let of = keys.iter().zip(roms).filter(move |(_, s)| **s == state);
                    of.map(|(k, _)| k.clone()).collect()
                };
                let mut libraries = keys[sha1s.len()..].iter().zip(library);
                Probe::Lookup(Admit {
                    roms: in_state(State::Allow),
                    denied: in_state(State::Deny),
                    library: libraries.find(|(_, s)| allowed(s)).map(|(k, _)| k.clone()),
                })
            } else if roms.iter().any(denied) {
                Probe::DenyUnlessStarted
            } else {
                Probe::Ask
            }
        }
        Scope::System { system } => {
            let key = system_key(system);
            let states = door.use_states(id, &[&key, ALL_KEY])?;
            if states.iter().any(allowed) {
                Probe::Allow
            } else if states[0] == State::Deny {
                Probe::Deny
            } else {
                Probe::Ask
            }
        }
        Scope::All => match door.use_states(id, &[ALL_KEY])?[0] {
            State::Allow => Probe::Allow,
            State::Deny => Probe::Deny,
            State::Ask => Probe::Ask,
        },
    })
}

/// Request ids: opaque, 32 hex digits, from a keyed hash of a counter (SipHash keyed from the
/// system's random source by `RandomState`), so an app cannot count other apps' requests by its
/// own ids.
/// Both ROM doors use them (`roms_manage.rs` too).
#[derive(Debug, Default)]
pub(crate) struct RequestIds {
    key: RandomState,
    next: u64,
}

impl RequestIds {
    pub(crate) fn next(&mut self) -> String {
        self.next += 1;
        let half = |part: u8| {
            let mut h = self.key.build_hasher();
            h.write_u8(part);
            h.write_u64(self.next);
            h.finish()
        };
        format!("{:016x}{:016x}", half(0), half(1))
    }
}

/// What a ROM door's request table sends, in order. The response to a request whose id its
/// opening call has not replied yet waits ([`replied`]), so an app never hears of a request
/// before it knows its id. Both doors use it (`roms_manage.rs` too).
#[derive(Debug)]
pub(crate) struct Outbox<O> {
    out: Vec<O>,
    unreplied: BTreeSet<String>,
}

impl<O> Default for Outbox<O> {
    fn default() -> Self {
        Outbox {
            out: Vec::new(),
            unreplied: BTreeSet::new(),
        }
    }
}

/// An item of an [`Outbox`]: the request a response answers, `None` for what goes to the shell.
pub(crate) trait Outgoing {
    fn response_to(&self) -> Option<&str>;
}

impl<O: Outgoing> Outbox<O> {
    pub(crate) fn push(&mut self, o: O) {
        self.out.push(o);
    }

    /// A request was opened: its response waits until [`Outbox::replied`].
    pub(crate) fn opened(&mut self, request: &str) {
        self.unreplied.insert(request.to_owned());
    }

    pub(crate) fn replied(&mut self, request: &str) {
        self.unreplied.remove(request);
    }

    /// Everything that may go out now, in order; a response still waiting stays.
    pub(crate) fn ready(&mut self) -> Vec<O> {
        let (wait, out): (Vec<O>, Vec<O>) = std::mem::take(&mut self.out)
            .into_iter()
            .partition(|o| o.response_to().is_some_and(|r| self.unreplied.contains(r)));
        self.out = wait;
        out
    }
}

/// Who or what ended a request the shell was shown. Each end reaches the shell exactly once: its
/// own answer as that call's reply, every other end as `Manage.AccessClosed` or
/// `Manage.ManageClosed` with this as its `reason` ([`EndedBy::tells_the_shell`]). Both doors use
/// it (`roms_manage.rs` too).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EndedBy {
    /// ruya-shell answered (`AnswerAccess`, `AnswerManage`; also the session-bus dev mode): the
    /// shell learns the end from its call's reply, never from a closing signal.
    Shell,
    /// root answered.
    Root,
    /// The app cancelled its own request (`CancelRomAccess`; the ROM door only).
    App,
    /// Its instance ended (`NotifyLifecycle` "ended").
    Instance,
    /// Its profile is no longer the active one (a switch, a lock) or was removed.
    Profile,
    /// "roms.manage" was denied, or an admin's request is of a profile that is no admin any more (the
    /// manager door only).
    Denied,
    /// Its 600 s ran out ([`REQUEST_FOR`]).
    Timeout,
}

impl EndedBy {
    pub fn as_str(self) -> &'static str {
        match self {
            EndedBy::Shell => "shell",
            EndedBy::Root => "root",
            EndedBy::App => "app",
            EndedBy::Instance => "ended",
            EndedBy::Profile => "profile",
            EndedBy::Denied => "denied",
            EndedBy::Timeout => "timeout",
        }
    }

    /// Is this end told to the shell by a closing signal? Every end but the shell's own answer.
    pub(crate) fn tells_the_shell(self) -> bool {
        self != EndedBy::Shell
    }
}

impl From<Manager> for EndedBy {
    fn from(by: Manager) -> EndedBy {
        match by {
            Manager::Shell => EndedBy::Shell,
            Manager::Root => EndedBy::Root,
        }
    }
}

/// A door's notice that may be a closing (`AccessClosed`, `ManageClosed`), for both doors' tests.
#[cfg(test)]
pub(crate) trait ClosedNotice {
    fn closing(&self) -> Option<(String, EndedBy)>;
}

/// The closings among `notices`, in order: (request, who ended it).
#[cfg(test)]
pub(crate) fn closed<N: ClosedNotice>(notices: &[N]) -> Vec<(String, EndedBy)> {
    notices.iter().filter_map(N::closing).collect()
}

/// What a call opens. An instance has one place for each, so its covers never wait for its ROM nor
/// the other way round (ADR-048 A33 point 5).
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum Kind {
    /// `OpenRom`: an entry's members.
    Rom,
    /// `OpenRomArt` and the manager's `OpenArt`: covers.
    Art,
}

#[derive(Debug, Default)]
struct FlightState {
    /// The fds the door holds, every call together.
    fds: usize,
    /// Those of them that are covers.
    art: usize,
    /// The calls in flight by what they open and for whom, each with the ticket of its seat.
    opening: BTreeMap<(Kind, Instance), u64>,
    next: u64,
}

/// The door's calls that hand out fds: [`MAX_FDS_IN_FLIGHT`] fds in all, at most [`MAX_ART_FDS`] of
/// them covers, and one call of each [`Kind`] per instance (its [`Seat`]). Its own small lock, so a
/// seat is released on drop without the core's; the core's lock may be held while this one is
/// taken, never the other way round.
#[derive(Debug, Clone, Default)]
pub struct Flights(Arc<Mutex<FlightState>>);

impl Flights {
    /// The counters are plain numbers, kept right by every path (no panic while held), so a
    /// poisoned lock is taken over as it is.
    fn state(&self) -> MutexGuard<'_, FlightState> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The instance's seat for a call that opens `kind`, `None` when it has one in flight already.
    fn seat(&self, kind: Kind, instance: &Instance) -> Option<Seat> {
        let place = (kind, instance.clone());
        let mut st = self.state();
        if st.opening.contains_key(&place) {
            return None;
        }
        st.next += 1;
        let ticket = st.next;
        st.opening.insert(place.clone(), ticket);
        drop(st);
        Some(Seat {
            flights: self.clone(),
            place,
            ticket,
            fds: 0,
        })
    }

    /// The instances that ended: a call still in flight for one of them hands out nothing.
    fn end_where(&self, gone: impl Fn(&Instance) -> bool) {
        self.state().opening.retain(|(_, i), _| !gone(i));
    }

    /// The fds in flight now.
    pub fn fds(&self) -> usize {
        self.state().fds
    }
}

/// One call in flight: its instance's place and the fds it carries, both given back when dropped
/// (after the reply, or on any error).
#[derive(Debug)]
pub struct Seat {
    flights: Flights,
    place: (Kind, Instance),
    ticket: u64,
    fds: usize,
}

impl Seat {
    /// Counts `n` more fds in flight; false, and nothing counted, past [`MAX_FDS_IN_FLIGHT`], or
    /// past [`MAX_ART_FDS`] when they are covers.
    pub(crate) fn carry(&mut self, n: usize) -> bool {
        let mut st = self.flights.state();
        let art = match self.place.0 {
            Kind::Rom => 0,
            Kind::Art => n,
        };
        if st.fds + n > MAX_FDS_IN_FLIGHT || st.art + art > MAX_ART_FDS {
            return false;
        }
        st.fds += n;
        st.art += art;
        self.fds += n;
        true
    }

    /// The call carries `n` fds after all (at most what it reserved): the rest is given back.
    fn settle(&mut self, n: usize) {
        let back = self.fds - n.min(self.fds);
        self.give_back(&mut self.flights.state(), back);
        self.fds -= back;
    }

    fn give_back(&self, st: &mut FlightState, n: usize) {
        st.fds -= n;
        if self.place.0 == Kind::Art {
            st.art -= n;
        }
    }

    /// Is the instance still the one that took the seat (it did not end meanwhile)?
    fn current(&self) -> bool {
        self.flights.state().opening.get(&self.place) == Some(&self.ticket)
    }
}

impl Drop for Seat {
    fn drop(&mut self) {
        let mut st = self.flights.state();
        self.give_back(&mut st, self.fds);
        if st.opening.get(&self.place) == Some(&self.ticket) {
            st.opening.remove(&self.place);
        }
    }
}

/// A successful `OpenRom`: the set's members in the entry's order (file name, read-only fd) and
/// their seat.
#[derive(Debug)]
pub struct OpenedSet<F> {
    members: Vec<(String, F)>,
    seat: Seat,
}

impl<F> OpenedSet<F> {
    pub fn members(&self) -> &[(String, F)] {
        &self.members
    }

    /// The members for the reply, each fd holding the call's seat: the adapter replies with them
    /// and they drop once the reply was sent. The seat (this call's place and its fds in flight)
    /// is released only after the last of them was closed, never while one is open.
    pub fn into_members(self) -> Vec<(String, Held<F>)> {
        let seat = Arc::new(self.seat);
        self.members
            .into_iter()
            .map(|(name, fd)| (name, Held::new(fd, &seat)))
            .collect()
    }
}

/// A successful art call: the covers that opened, in the order of the ids asked, and their seat.
#[derive(Debug)]
pub struct OpenedArt<F> {
    covers: Vec<Cover<F>>,
    seat: Seat,
}

impl<F> OpenedArt<F> {
    pub fn covers(&self) -> &[Cover<F>] {
        &self.covers
    }

    /// The records for the reply, (entry id, art token, fd), each fd holding the call's seat as
    /// [`OpenedSet::into_members`]'s do.
    pub fn into_records(self) -> Vec<(String, String, Held<F>)> {
        let seat = Arc::new(self.seat);
        self.covers
            .into_iter()
            .map(|c| (c.id, c.token, Held::new(c.fd, &seat)))
            .collect()
    }
}

/// An fd on its way to the app, with its call's [`Seat`]. The fields drop in their order: the fd
/// closes first, then this share of the seat goes (the last share releases it).
#[derive(Debug)]
pub struct Held<F> {
    fd: F,
    /// Held only to be dropped after `fd`.
    _seat: Arc<Seat>,
}

impl<F> Held<F> {
    fn new(fd: F, seat: &Arc<Seat>) -> Self {
        Held {
            fd,
            _seat: seat.clone(),
        }
    }

    pub fn fd(&self) -> &F {
        &self.fd
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    /// A `hash` allowed by the stored keys that waits for nothing but its lookup; the shell has not
    /// seen it.
    Lookup,
    /// Waiting for the instance's launch record (A24, A32), until [`Request::wait_ends`]; the shell
    /// has not seen it.
    Launch,
    /// The launch record names a ROM: its lookup is not back yet. Unseen; no wait ends it but
    /// GameData1's own answer or call limit (A32.8).
    LaunchLookup,
    /// Waiting for the player (`AnswerAccess`).
    Shell,
    /// The player answered; its ids are being checked with GameData1.
    Verifying,
}

/// What the collection has for a `hash` the stored keys allow. Kept on the request while it waits for
/// the launch record, and granted by [`go_on`] alone, which reads the keys again first.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Matches {
    /// Not looked up, or that lookup failed: [`go_on`] looks up when the keys allow it.
    Unasked,
    /// The lookup runs ([`LookupOf::Keys`]).
    Running,
    /// Each entry the request asks for: its id and its primary SHA-1.
    Found(Vec<(String, String)>),
}

#[derive(Debug)]
struct Request {
    who: Identity,
    scope: Scope,
    until: Instant,
    /// Its place among both ROM doors' requests (`Platform::next_sequence`).
    seq: u64,
    phase: Phase,
    matches: Matches,
    /// When the wait for the launch record ends and the request goes on without it
    /// ([`Phase::Launch`]). `None` in every other phase.
    wait_ends: Option<Instant>,
    /// `AccessRequested` was sent: its end without an answer is told (`AccessClosed`).
    shown: bool,
}

/// A request the shell has to answer (`AccessRequested`, `ListAccessRequests`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pending {
    /// Its place among both ROM doors' requests: `ListAccessRequests` is oldest first across
    /// them (`roms_manage::ManagePending` has the same).
    pub seq: u64,
    pub request: String,
    pub profile: String,
    pub app: String,
    pub scope: String,
    pub args: Args,
}

/// What the adapter sends ([`drain`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Notice {
    /// `RomAccessResponse(request, status, roms)`, unicast to `names`, the instance's connections.
    Response {
        names: Vec<String>,
        request: String,
        status: Status,
        roms: Vec<String>,
    },
    /// `Manage.AccessRequested`, to the shell.
    Requested(Pending),
    /// `Manage.AccessClosed(request, reason)`, to the shell: a request it was shown ended other
    /// than by its own answer (which it hears as the method's reply). A late shell answer for it
    /// is then `invalid-argument` and changes nothing, counts nothing.
    Closed { request: String, by: EndedBy },
    /// `HeldChanged`, unicast to `names`, the instance's connections: a launch record bound to it
    /// after its first call gave it its ROM ([`grant_launch`]), or the launch's end took it
    /// ([`end_launch`]).
    HeldChanged { names: Vec<String> },
}

#[derive(Debug)]
enum Out {
    Response {
        instance: Instance,
        request: String,
        status: Status,
        roms: Vec<String>,
    },
    Requested(Pending),
    Closed(String, EndedBy),
    HeldChanged(Instance),
}

impl Outgoing for Out {
    fn response_to(&self) -> Option<&str> {
        match self {
            Out::Response { request, .. } => Some(request),
            Out::Requested(_) | Out::Closed(..) | Out::HeldChanged(_) => None,
        }
    }
}

/// What an instance has open (`Manage.HeldOpen`): the entry ids an `OpenRom` handed it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HeldOpen {
    pub profile: String,
    pub app: String,
    /// The instance's scope unit (`Identity.scope`).
    pub instance: String,
    pub ids: Vec<String>,
}

/// The ROM door's state, a hooks-only capability of the registry.
#[derive(Debug, Default)]
pub struct Roms {
    requests: BTreeMap<String, Request>,
    /// The player's cancels and denies per instance.
    refusals: BTreeMap<Instance, u32>,
    /// (app id, entry ids) per instance.
    pub(crate) held_open: BTreeMap<Instance, (String, BTreeSet<String>)>,
    /// As whom GameData1 has marked those.
    pub(crate) holders: Holders,
    /// The instances with a `hash` that ended `ok` ([`late_record`]).
    answered: BTreeSet<Instance>,
    flights: Flights,
    /// A response waits there until `RequestRomAccess` replied its request's id ([`replied`]).
    outbox: Outbox<Out>,
    ids: RequestIds,
}

impl Roms {
    pub(crate) fn has_open(&self, inst: &Instance) -> bool {
        self.requests.values().any(|r| instance(&r.who) == *inst)
    }

    fn refused(&self, inst: &Instance) -> u32 {
        self.refusals.get(inst).copied().unwrap_or(0)
    }

    fn open(
        &mut self,
        who: &Identity,
        scope: Scope,
        phase: Phase,
        seq: u64,
        now: Instant,
    ) -> String {
        let mut request = self.ids.next();
        while self.requests.contains_key(&request) {
            request = self.ids.next();
        }
        self.requests.insert(
            request.clone(),
            Request {
                who: who.clone(),
                scope,
                until: now + REQUEST_FOR,
                seq,
                phase,
                matches: Matches::Unasked,
                wait_ends: None,
                shown: false,
            },
        );
        self.outbox.opened(&request);
        request
    }

    fn in_phase(&self, request: &str, phase: Phase) -> Option<&Request> {
        self.requests.get(request).filter(|r| r.phase == phase)
    }

    /// The request is in `phase` from now on, and waits for no launch record.
    fn set_phase(&mut self, request: &str, phase: Phase) {
        self.wait(request, phase, None);
    }

    /// The request is in `phase`; in [`Phase::Launch`] it waits for its record until `wait_ends`.
    fn wait(&mut self, request: &str, phase: Phase, wait_ends: Option<Instant>) {
        if let Some(r) = self.requests.get_mut(request) {
            r.phase = phase;
            r.wait_ends = wait_ends;
        }
    }

    /// The lookup of the entries the request's `hash` names starts.
    fn look_up_matches(&mut self, request: &str) -> Option<Lookup> {
        let r = self.requests.get_mut(request)?;
        r.matches = Matches::Running;
        Some(Lookup {
            request: request.to_owned(),
            of: LookupOf::Keys,
            filter: r.scope.filter(None),
        })
    }

    /// The lookup of `rom`, the ROM the request's instance was started with, starts; the request
    /// waits for it.
    fn look_up_launch_rom(&mut self, request: &str, rom: String) -> Option<Lookup> {
        self.set_phase(request, Phase::LaunchLookup);
        let r = self.requests.get(request)?;
        Some(Lookup {
            request: request.to_owned(),
            of: LookupOf::LaunchRom,
            filter: r.scope.filter(Some(vec![rom])),
        })
    }

    /// The request ends with `status` and `roms`, told to its instance. A request the shell may
    /// have been shown ends with [`Roms::end`].
    fn respond(&mut self, request: &str, status: Status, roms: Vec<String>) {
        let Some(r) = self.requests.remove(request) else {
            return;
        };
        eprintln!(
            "ruya-platform: {} {} rom request {request} ({}): {}",
            r.who.profile,
            r.who.scope,
            r.scope.name(),
            status.as_str()
        );
        if status == Status::Ok && matches!(r.scope, Scope::Hash { .. }) {
            self.answered.insert(instance(&r.who));
        }
        self.outbox.push(Out::Response {
            instance: instance(&r.who),
            request: request.to_owned(),
            status,
            roms,
        });
    }

    /// The request ends with `status` and `roms`, told to its instance; the shell, when it had
    /// been shown it and did not end it itself, hears who did (`AccessClosed`).
    fn end(&mut self, request: &str, status: Status, roms: Vec<String>, by: EndedBy) {
        let shown = self.requests.get(request).is_some_and(|r| r.shown);
        self.respond(request, status, roms);
        if shown && by.tells_the_shell() {
            self.outbox.push(Out::Closed(request.to_owned(), by));
        }
    }

    /// The request goes to the shell (the card or the picker).
    fn ask_shell(&mut self, request: &str) {
        let Some(r) = self.requests.get_mut(request) else {
            return;
        };
        r.phase = Phase::Shell;
        r.wait_ends = None;
        r.shown = true;
        let pending = pending_of(request, r);
        self.outbox.push(Out::Requested(pending));
    }

    /// The request of the instance `inst` a launch record that comes now can still answer (it has one
    /// request at most): one that waits for it, or whose time for it passed while the lookup of
    /// its matches runs on.
    fn before_launch(&self, inst: &Instance) -> Option<(String, Phase)> {
        self.requests
            .iter()
            .find(|(_, r)| {
                matches!(r.phase, Phase::Launch | Phase::Lookup) && instance(&r.who) == *inst
            })
            .map(|(id, r)| (id.clone(), r.phase))
    }

    /// The request ends without the player's answer: `cancelled`, the shell told when it had been
    /// shown it. Never a refusal: only the player's cancel or deny counts toward
    /// [`MAX_REFUSALS`] ([`Roms::refuse`]).
    fn close(&mut self, request: &str, by: EndedBy) {
        self.end(request, Status::Cancelled, Vec::new(), by);
    }

    /// The player cancelled or denied the request (`by` answered it): one more refusal of its
    /// instance.
    fn refuse(&mut self, request: &str, by: EndedBy) {
        if let Some(inst) = self.requests.get(request).map(|r| instance(&r.who)) {
            self.count_refusal(&inst);
        }
        self.close(request, by);
    }

    fn count_refusal(&mut self, inst: &Instance) {
        *self.refusals.entry(inst.clone()).or_default() += 1;
    }

    /// The answer that was counted did not go through: the player answers again.
    fn uncount_refusal(&mut self, inst: &Instance) {
        if let Some(n) = self.refusals.get_mut(inst) {
            *n = n.saturating_sub(1);
        }
    }

    /// Every request of an instance `of` holds ends without the player's answer ([`Roms::close`]).
    fn close_where(&mut self, of: impl Fn(&Instance) -> bool, by: EndedBy) {
        let ended: Vec<String> = self
            .requests
            .iter()
            .filter(|(_, r)| of(&instance(&r.who)))
            .map(|(id, _)| id.clone())
            .collect();
        for request in ended {
            self.close(&request, by);
        }
    }

    /// The launch of the instance `scope` of `profile` ended: its request that waits for the launch
    /// record, or for that record's lookup, ends. One the shell has stays the player's to answer.
    fn close_waiting(&mut self, profile: &str, scope: &str) {
        let waiting = self
            .requests
            .iter()
            .find(|(_, r)| {
                matches!(r.phase, Phase::Launch | Phase::LaunchLookup)
                    && r.who.profile == profile
                    && r.who.scope == scope
            })
            .map(|(id, _)| id.clone());
        if let Some(request) = waiting {
            self.close(&request, EndedBy::Instance);
        }
    }

    /// The instances `gone` ended: their requests (`cancelled`, the shell told), their refusals,
    /// their held-open records, whether a `hash` of theirs was answered, their calls in flight.
    fn end_where(&mut self, gone: impl Fn(&Instance) -> bool, by: EndedBy) {
        self.close_where(&gone, by);
        self.refusals.retain(|i, _| !gone(i));
        self.held_open.retain(|i, _| !gone(i));
        self.holders.end_where(&gone);
        self.answered.retain(|i| !gone(i));
        self.flights.end_where(&gone);
    }

    /// The fds in flight now (for the tests and the log).
    pub fn fds_in_flight(&self) -> usize {
        self.flights.fds()
    }
}

fn pending_of(request: &str, r: &Request) -> Pending {
    Pending {
        seq: r.seq,
        request: request.to_owned(),
        profile: r.who.profile.clone(),
        app: r.who.app_id.clone(),
        scope: r.scope.name().to_owned(),
        args: r.scope.args(),
    }
}

impl Handler for Roms {
    // A connection that left ends nothing: a request belongs to its instance, whose other
    // connections still get the answer, and an fd handed out stays valid.
    fn profile_gone(&mut self, profile: &str) {
        self.end_where(|(p, _)| p == profile, EndedBy::Profile);
    }
    /// The profile's apps are frozen, not ended: their requests end (nobody may answer them now,
    /// and none is left for a restarted shell to read back), their grants and records stay.
    fn profile_left(&mut self, profile: &str) {
        self.close_where(|(p, _)| p == profile, EndedBy::Profile);
    }
    fn instance_ended(&mut self, profile: &str, scope: &str) {
        self.end_where(|(p, s)| p == profile && s == scope, EndedBy::Instance);
    }
    // A withdrawn key ends no request and no held-open record: the fds already handed out stay
    // valid until closed (ADR-048 A4); new calls see the withdrawal.
    fn as_any_mut(&mut self) -> &mut dyn Any {
        self
    }
}

pub(crate) fn handler(door: &mut Platform) -> Result<&mut Roms, Status> {
    door.registry_mut()
        .handler_mut::<Roms>(INTERFACE)
        .ok_or(Status::Failed)
}

/// What the adapter sends now: every response (with the instance's connections as they are now),
/// request and closed notice since the last drain, in order. A response to a request whose id
/// was not replied yet stays for a later drain ([`replied`]).
pub fn drain(door: &mut Platform) -> Vec<Notice> {
    let out = match handler(door) {
        Ok(roms) => roms.outbox.ready(),
        Err(_) => return Vec::new(),
    };
    out.into_iter()
        .map(|o| match o {
            Out::Response {
                instance: (profile, scope),
                request,
                status,
                roms,
            } => Notice::Response {
                names: door.names_of(&profile, &scope),
                request,
                status,
                roms,
            },
            Out::Requested(p) => Notice::Requested(p),
            Out::Closed(request, by) => Notice::Closed { request, by },
            Out::HeldChanged((profile, scope)) => Notice::HeldChanged {
                names: door.names_of(&profile, &scope),
            },
        })
        .collect()
}

/// `Manage.GrantLaunch` (the adapter checked the caller is root): the launch record
/// (`Platform::grant_launch`). When it bound at once and gave the instance its ROM, every
/// identified connection of the instance is told (`HeldChanged`, with the next [`drain`]). It
/// ends the wait of the instance's request (A24.4-5, A32), whatever the answer: with a ROM the
/// adapter runs the returned lookup after its reply ([`finish_lookup`]), else the request goes on
/// by the stored keys ([`go_on`]), which may be a lookup too.
pub fn grant_launch(
    door: &mut Platform,
    profile: &str,
    app_id: &str,
    scope: &str,
    rom_id: &str,
) -> (Status, Option<Lookup>) {
    let status = match door.grant_launch(profile, app_id, scope, rom_id) {
        Ok(true) => {
            held_changed(door, profile, scope);
            if let Some(line) = late_record(door, profile, scope) {
                eprintln!("{line}");
            }
            Status::Ok
        }
        Ok(false) => Status::Ok,
        Err(status) => status,
    };
    (status, record_came(door, profile, scope))
}

/// The line for the log when the launch record of the instance `scope` of `profile` came with a ROM
/// after a `hash` of that instance was answered without it (A32.7): that answer cannot be taken back.
/// The scope only, no title and no id.
fn late_record(door: &mut Platform, profile: &str, scope: &str) -> Option<String> {
    handler(door)
        .ok()?
        .answered
        .contains(&(profile.to_owned(), scope.to_owned()))
        .then(|| {
            format!(
                "ruya-platform: {profile} {scope}: a hash request was answered before the launch record named its rom"
            )
        })
}

/// The launch record of the instance `scope` of `profile` came, or was refused: the request it can
/// still answer goes on to the lookup of the record's ROM; without one a wait for it is over.
fn record_came(door: &mut Platform, profile: &str, scope: &str) -> Option<Lookup> {
    let roms = handler(door).ok()?;
    let (request, phase) = roms.before_launch(&(profile.to_owned(), scope.to_owned()))?;
    let who = roms.requests.get(&request)?.who.clone();
    match door.grants().launch_rom(&who).map(str::to_owned) {
        Some(rom) => handler(door).ok()?.look_up_launch_rom(&request, rom),
        None if phase == Phase::Launch => go_on(door, &request),
        None => None,
    }
}

/// The request goes on without the launch record's ROM, by the stored keys as they are now: a no
/// stored while it waited or looked up wins over everything it found (A4, A32.4).
fn go_on(door: &mut Platform, request: &str) -> Option<Lookup> {
    let r = handler(door).ok()?.requests.get(request)?;
    let (who, scope) = (r.who.clone(), r.scope.clone());
    let probed = probe(door, &who, &scope);
    go_on_by(door, request, probed)
}

/// [`go_on`] with the keys just read. An allowed `hash` is `ok` with the matches a key allows
/// ([`Admit::keys_for`]), granted to the instance this time (so `ListRoms("held")` and `OpenRom` see
/// them); while they are not known it waits for their lookup, which the adapter runs when it is
/// returned. A match under an unset or a denied key is neither given nor named (A39). With no allowed
/// match the request is `cancelled` when a SHA-1 it names is denied, else it goes to the shell
/// like an unset key (the card offers Import when nothing matches at all).
fn go_on_by(door: &mut Platform, request: &str, probed: Result<Probe, Status>) -> Option<Lookup> {
    let roms = handler(door).ok()?;
    let admit = match probed {
        Ok(Probe::Lookup(admit)) => admit,
        Ok(Probe::Ask) => {
            roms.ask_shell(request);
            return None;
        }
        Ok(Probe::Allow) => {
            roms.respond(request, Status::Ok, Vec::new());
            return None;
        }
        Ok(Probe::Deny | Probe::DenyUnlessStarted) => {
            roms.respond(request, Status::Cancelled, Vec::new());
            return None;
        }
        Err(_) => {
            roms.respond(request, Status::Failed, Vec::new());
            return None;
        }
    };
    roms.set_phase(request, Phase::Lookup);
    let r = roms.requests.get(request)?;
    let found = match &r.matches {
        Matches::Unasked => return roms.look_up_matches(request),
        Matches::Running => return None,
        Matches::Found(found) => found,
    };
    // Each id is held under its keys: a later deny or clear of one ends it.
    let keyed: Vec<(String, Vec<String>)> = found
        .iter()
        .filter_map(|(id, sha1)| admit.keys_for(sha1).map(|keys| (id.clone(), keys)))
        .collect::<BTreeMap<_, _>>()
        .into_iter()
        .collect();
    if keyed.is_empty() {
        if admit.denied.is_empty() {
            roms.ask_shell(request);
        } else {
            roms.respond(request, Status::Cancelled, Vec::new());
        }
        return None;
    }
    let who = r.who.clone();
    let granted = door.grants_mut().grant_hash_roms(&who, &keyed);
    let roms = handler(door).ok()?;
    if granted {
        let ids = keyed.into_iter().map(|(id, _)| id).collect();
        roms.respond(request, Status::Ok, ids);
    } else {
        roms.respond(request, Status::Failed, Vec::new());
    }
    None
}

/// `Manage.EndLaunch` (the adapter checked the caller is root): the launch record and its ROM end
/// (`Platform::end_launch`). When what the instance holds shrank, every identified connection of
/// it is told (`HeldChanged`, with the next [`drain`]), as when it grew. A request that still waits
/// for the record ends `cancelled`: none can come any more (A24).
pub fn end_launch(door: &mut Platform, profile: &str, scope: &str) -> Status {
    match door.end_launch(profile, scope) {
        Ok(shrank) => {
            if shrank {
                held_changed(door, profile, scope);
            }
            if let Ok(roms) = handler(door) {
                roms.close_waiting(profile, scope);
            }
            Status::Ok
        }
        Err(status) => status,
    }
}

/// What the instance `scope` of `profile` holds changed: its connections are told with the next
/// [`drain`] (`HeldChanged`).
fn held_changed(door: &mut Platform, profile: &str, scope: &str) {
    if let Ok(roms) = handler(door) {
        roms.outbox
            .push(Out::HeldChanged((profile.to_owned(), scope.to_owned())));
    }
}

/// `RequestRomAccess` sent its reply with `request`'s id: the request's response may go out with
/// the next [`drain`].
pub fn replied(door: &mut Platform, request: &str) {
    if let Ok(roms) = handler(door) {
        roms.outbox.replied(request);
    }
}

/// What a [`Lookup`] looks for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum LookupOf {
    /// The entries a `hash` names, which the stored keys allow.
    Keys,
    /// The ROM the instance was started with.
    LaunchRom,
}

/// A request's lookup ([`finish_lookup`]), run after the reply of the call that left it
/// (`RequestRomAccess`, `GrantLaunch`), or by the timer ([`expire`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Lookup {
    request: String,
    of: LookupOf,
    filter: Filter,
}

/// `RequestRomAccess`' answer: the status and the request id (empty unless `ok`), and the lookup
/// a stored allow or the launch ROM asks for, which the adapter runs after its reply.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Opened {
    pub status: Status,
    pub request: String,
    pub lookup: Option<Lookup>,
}

impl Opened {
    /// A request that was not opened: `status` and no id.
    pub fn refused(status: Status) -> Opened {
        Opened {
            status,
            request: String::new(),
            lookup: None,
        }
    }
}

/// `Roms.RequestRomAccess(scope, args)` from the instance `who`, whom `AppList::enter` identified,
/// under the core's lock; no GameData1 call. The order is the token bucket (`enter`), then `args` (the adapter's bounded copy of the caller's dict, so
/// a caller the bucket refuses costs no copy), then the parse; an `args` that answers an error
/// ends the request with that status before anything opens or counts.
pub fn request_access(
    door: &mut Platform,
    who: &Identity,
    scope: &str,
    args: impl FnOnce() -> Result<Args, Status>,
    now: Instant,
) -> Opened {
    match open_request(door, who, scope, args, now) {
        Ok(opened) => opened,
        Err(status) => Opened::refused(status),
    }
}

fn open_request(
    door: &mut Platform,
    who: &Identity,
    scope: &str,
    args: impl FnOnce() -> Result<Args, Status>,
    now: Instant,
) -> Result<Opened, Status> {
    let args = args()?;
    let scope = Scope::parse(scope, &args, door.systems())?;
    let inst = instance(who);
    if instance_busy(door, &inst) {
        return Err(Status::Busy);
    }
    let roms = handler(door)?;
    // The nag rule does not depend on the collection, so it comes before the keys.
    let probe = if roms.refused(&inst) >= MAX_REFUSALS {
        Probe::Deny
    } else {
        probe(door, who, &scope)?
    };
    // The ROM the player started may answer it: one the record names already, or may still name.
    let waits = probe != Probe::Deny && scope.takes_launch_rom();
    let launch_rom = door
        .grants()
        .launch_rom(who)
        .filter(|_| waits && matches!(scope, Scope::Hash { .. }))
        .map(str::to_owned);
    let record_due = door.launch_record_due(who, now).filter(|_| waits);
    let seq = door.next_sequence();
    let roms = handler(door)?;
    let request = roms.open(who, scope, Phase::Lookup, seq, now);
    let lookup = if let Some(rom) = launch_rom {
        roms.look_up_launch_rom(&request, rom)
    } else if record_due.is_some() {
        roms.wait(&request, Phase::Launch, record_due);
        matches!(probe, Probe::Lookup(_))
            .then(|| roms.look_up_matches(&request))
            .flatten()
    } else {
        go_on_by(door, &request, Ok(probe))
    };
    Ok(Opened {
        status: Status::Ok,
        request,
        lookup,
    })
}

/// Runs a request's lookup, and the one its outcome may leave (the matches of the stored keys, when
/// the launch ROM was not the answer): at most two in a row.
pub async fn finish_lookup<G: GameData>(core: &Mutex<Platform>, gd: &G, lookup: Lookup) {
    let mut next = Some(lookup);
    while let Some(lookup) = next {
        let found = gd.list_entries(&lookup.filter, 0, MAX_PAGE).await;
        next = with(core, |door| lookup_done(door, &lookup, found)).flatten();
    }
}

/// A lookup ended. The entries are checked here too, not only by the filter: of the request's system
/// and hashes, and for a launch ROM the id the record named.
fn lookup_done<R>(
    door: &mut Platform,
    lookup: &Lookup,
    found: Result<Vec<Entry<R>>, GameDataStatus>,
) -> Option<Lookup> {
    let roms = handler(door).ok()?;
    // The request may have ended while the lookup ran (cancelled, timed out, its instance gone).
    let r = roms.requests.get_mut(&lookup.request)?;
    let found = found.map(|entries| {
        entries
            .into_iter()
            .filter(|e| r.scope.takes(&e.system, &e.sha1))
            .map(|e| (e.id, e.sha1))
            .collect::<Vec<_>>()
    });
    match lookup.of {
        LookupOf::Keys => {
            let failed = found.is_err();
            r.matches = found.map_or(Matches::Unasked, Matches::Found);
            match r.phase {
                Phase::Lookup if failed => {
                    roms.respond(&lookup.request, Status::Failed, Vec::new());
                    None
                }
                Phase::Lookup => go_on(door, &lookup.request),
                // The launch record may still answer it; the matches are kept, ungranted.
                _ => None,
            }
        }
        LookupOf::LaunchRom if r.phase == Phase::LaunchLookup => {
            let named = lookup.filter.ids.as_deref().unwrap_or_default();
            let rom = found
                .unwrap_or_default()
                .into_iter()
                .find(|(id, _)| named.contains(id));
            match rom {
                Some((rom, sha1)) => {
                    launch_rom_found(door, &lookup.request, rom, &sha1);
                    None
                }
                None => go_on(door, &lookup.request),
            }
        }
        // The request went on without this lookup.
        LookupOf::LaunchRom => None,
    }
}

/// The request asks for `rom`, the ROM its instance was started with and holds: `ok` with that one
/// (A24.4, A32.2), unless a `hash` names it and the player's no is about that very ROM (A39).
fn launch_rom_found(door: &mut Platform, request: &str, rom: String, sha1: &str) {
    let Some((who, scope)) = handler(door)
        .ok()
        .and_then(|roms| roms.requests.get(request))
        .map(|r| (r.who.clone(), r.scope.clone()))
    else {
        return;
    };
    let states = match scope {
        Scope::Hash { .. } => door.use_states(&who, &[&rom_key(sha1)]),
        _ => Ok(Vec::new()),
    };
    let Ok(roms) = handler(door) else {
        return;
    };
    match states {
        Ok(states) if states.contains(&State::Deny) => {
            roms.respond(request, Status::Cancelled, Vec::new());
        }
        Err(_) => roms.respond(request, Status::Failed, Vec::new()),
        Ok(_) => roms.respond(request, Status::Ok, vec![rom]),
    }
}

/// The player's answer (`AnswerAccess`' `choice`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Choice {
    Always,
    Once,
    Deny,
    Cancel,
}

impl Choice {
    pub fn parse(choice: &str) -> Result<Choice, Status> {
        match choice {
            "always" => Ok(Choice::Always),
            "once" => Ok(Choice::Once),
            "deny" => Ok(Choice::Deny),
            "cancel" => Ok(Choice::Cancel),
            _ => Err(Status::InvalidArgument),
        }
    }
}

enum Step {
    Done(Status),
    Verify(Filter),
}

/// `Manage.AnswerAccess(request, choice, ids)` from the shell or root (`by`; the adapter checked
/// it may manage). The ids are the pick or the hash match; each is checked with one GameData1
/// `ListEntries` (its system, and for `hash` its primary SHA-1 against the request's); a mismatch
/// is `invalid-argument` and grants nothing (the request stays open). `always` stores the keys
/// through `Platform::answer_permission` (a pick has none, so it is `once`; a guest's is `once`; a
/// key the store refuses, a 257th `rom.*` say, is `once` and answers `limit-reached`). An instance
/// that holds as many as it may gets nothing: `too-many-held`, and the app hears `failed`. A `deny`
/// of a `hash` looks up which of its SHA-1s the collection has ([`refused`]): the no is about those
/// (`Platform::refuse_roms`); without a match it stores nothing. A lookup that fails answers `failed`
/// and leaves the request open. The no outlives the request: one that ends during the lookup (the app
/// cancels, its instance ends, its profile leaves) is stored all the same.
pub async fn answer_access<G: GameData>(
    core: &Mutex<Platform>,
    gd: &G,
    request: &str,
    choice: &str,
    ids: &[String],
    by: Manager,
) -> Status {
    let (request, choice) = match (arg(request, MAX_REQUEST), Choice::parse(choice)) {
        (Ok(request), Ok(choice)) => (request, choice),
        _ => return Status::InvalidArgument,
    };
    let distinct: BTreeSet<&String> = ids.iter().collect();
    if ids.len() > MAX_PER_INSTANCE
        || distinct.len() != ids.len()
        || !ids.iter().all(|id| valid_entry_id(id))
    {
        return Status::InvalidArgument;
    }
    let step = with(core, |door| answer_begin(door, request, choice, ids, by));
    let filter = match step {
        Some(Step::Verify(filter)) => filter,
        Some(Step::Done(status)) => return status,
        None => return Status::Failed,
    };
    let found = gd.list_entries(&filter, 0, MAX_PAGE).await;
    with(core, |door| {
        answer_end(door, request, choice, ids, found, by)
    })
    .unwrap_or(Status::Failed)
}

fn answer_begin(
    door: &mut Platform,
    request: &str,
    choice: Choice,
    ids: &[String],
    by: Manager,
) -> Step {
    let roms = match handler(door) {
        Ok(roms) => roms,
        Err(status) => return Step::Done(status),
    };
    let Some(r) = roms.in_phase(request, Phase::Shell) else {
        return Step::Done(Status::InvalidArgument);
    };
    let fits = match (choice, &r.scope) {
        (Choice::Deny | Choice::Cancel, _) => ids.is_empty(),
        (_, Scope::Pick { several, .. }) => !ids.is_empty() && (*several || ids.len() == 1),
        (_, Scope::Hash { .. }) => !ids.is_empty(),
        (_, Scope::System { .. } | Scope::All) => ids.is_empty(),
    };
    if !fits {
        return Step::Done(Status::InvalidArgument);
    }
    let filter = match (choice, &r.scope) {
        (Choice::Deny, Scope::Hash { system, sha1s }) => {
            let refusal = Refusal {
                who: r.who.clone(),
                system: system.clone(),
                sha1s: sha1s.clone(),
            };
            let filter = r.scope.filter(None);
            roms.count_refusal(&instance(&refusal.who));
            roms.set_phase(request, Phase::Verifying);
            door.refusal_begins(request, refusal);
            return Step::Verify(filter);
        }
        _ if ids.is_empty() => return Step::Done(apply(door, request, choice, &[], &[], by)),
        _ => Filter {
            ids: Some(ids.to_vec()),
            ..Filter::default()
        },
    };
    roms.set_phase(request, Phase::Verifying);
    Step::Verify(filter)
}

fn answer_end<R>(
    door: &mut Platform,
    request: &str,
    choice: Choice,
    ids: &[String],
    found: Result<Vec<Entry<R>>, GameDataStatus>,
    by: Manager,
) -> Status {
    if let Some(refusal) = door.refusal_ends(request) {
        return refused(door, request, &refusal, found, by);
    }
    let roms = match handler(door) {
        Ok(roms) => roms,
        Err(status) => return status,
    };
    let Some(r) = roms.in_phase(request, Phase::Verifying) else {
        // It ended while its ids were checked (timed out, cancelled, its instance gone).
        return Status::InvalidArgument;
    };
    let entries = match found {
        Ok(entries) => entries,
        Err(_) => {
            roms.set_phase(request, Phase::Shell);
            return Status::Failed;
        }
    };
    let fitting = entries.iter().filter(|e| r.scope.takes(&e.system, &e.sha1));
    let matched: BTreeSet<&str> = fitting.map(|e| e.id.as_str()).collect();
    let asked: BTreeSet<&str> = ids.iter().map(String::as_str).collect();
    if matched != asked {
        roms.set_phase(request, Phase::Shell);
        return Status::InvalidArgument;
    }
    let keyed = keyed_roms(entries.iter().filter(|e| asked.contains(e.id.as_str())));
    apply(door, request, choice, ids, &keyed, by)
}

/// The lookup of a `hash` request the player refused is back: the no is stored for the copies there are,
/// also when the request ended meanwhile, and then the request ends, `cancelled` for the app. It was counted when
/// the player said it. A failed lookup leaves an open request open, not counted, for another try. With the request gone
/// nobody can try again, so every ROM it named that has no choice of its own gets a no: the player sees rows for dumps they may not have, but
/// what they refused stays refused.
fn refused<R>(
    door: &mut Platform,
    request: &str,
    refusal: &Refusal,
    found: Result<Vec<Entry<R>>, GameDataStatus>,
    by: Manager,
) -> Status {
    let Refusal { who, system, sha1s } = refusal;
    let matched: BTreeSet<String> = match found {
        Ok(entries) => entries
            .into_iter()
            .filter(|e| e.system == *system && sha1s.contains(&e.sha1))
            .map(|e| e.sha1)
            .collect(),
        Err(_) => {
            if let Ok(roms) = handler(door) {
                if roms.in_phase(request, Phase::Verifying).is_some() {
                    roms.set_phase(request, Phase::Shell);
                    roms.uncount_refusal(&instance(who));
                    return Status::Failed;
                }
            }
            let own = match door.own_choices(who) {
                Ok(own) => own,
                Err(status) => return status,
            };
            let unset = |s: &&String| !own.contains_key(&rom_key(s));
            sha1s.iter().filter(unset).cloned().collect()
        }
    };
    let status = if door.is_guest(&who.profile) {
        Status::Ok
    } else {
        door.refuse_roms(who, sha1s, &matched, by)
    };
    if let Ok(roms) = handler(door) {
        roms.close(request, by.into());
    }
    status
}

/// Each entry's id with its `rom.<sha1>` key (the primary SHA-1's), one pair per id: what the
/// player's answer to a `hash` request holds each id under (`grants::Grants::grant_hash_roms`) and
/// what its `always` stores.
fn keyed_roms<'a, R: 'a>(
    entries: impl Iterator<Item = &'a Entry<R>>,
) -> Vec<(String, Vec<String>)> {
    entries
        .map(|e| (e.id.clone(), vec![rom_key(&e.sha1)]))
        .collect::<BTreeMap<_, _>>()
        .into_iter()
        .collect()
}

/// Writes `keys` for the request's (profile, app) through `Platform::answer_permission`; the
/// first refusal stops the writes and is answered. A guest keeps nothing: nothing is written.
fn store(
    door: &mut Platform,
    who: &Identity,
    keys: &[String],
    allowed: bool,
    by: Manager,
) -> Status {
    if door.is_guest(&who.profile) {
        return Status::Ok;
    }
    for key in keys {
        let status = door.answer_permission(who, key, allowed, by);
        if status != Status::Ok {
            return status;
        }
    }
    Status::Ok
}

/// The answer, its `ids` checked: `matched` are the entries the player chose, each with its
/// `rom.<sha1>` key (`keyed_roms`: what a `hash` grant is held under and its `always` stores).
fn apply(
    door: &mut Platform,
    request: &str,
    choice: Choice,
    ids: &[String],
    matched: &[(String, Vec<String>)],
    by: Manager,
) -> Status {
    let Ok(roms) = handler(door) else {
        return Status::Failed;
    };
    let Some(r) = roms.requests.get(request) else {
        return Status::InvalidArgument;
    };
    let (who, scope) = (r.who.clone(), r.scope.clone());
    match choice {
        Choice::Cancel => {
            if let Ok(roms) = handler(door) {
                roms.refuse(request, by.into());
            }
            Status::Ok
        }
        Choice::Deny => {
            // A library's key; a pick has none. A `hash` is [`refused`]'s: its matches first.
            let keys: Vec<String> = scope.library_key().into_iter().collect();
            let status = store(door, &who, &keys, false, by);
            if let Ok(roms) = handler(door) {
                roms.refuse(request, by.into());
            }
            status
        }
        Choice::Once | Choice::Always => {
            grant(door, request, &who, &scope, choice, ids, matched, by)
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn grant(
    door: &mut Platform,
    request: &str,
    who: &Identity,
    scope: &Scope,
    choice: Choice,
    ids: &[String],
    matched: &[(String, Vec<String>)],
    by: Manager,
) -> Status {
    let always = choice == Choice::Always && !door.is_guest(&who.profile);
    let mut status = Status::Ok;
    let (granted, roms) = match scope {
        Scope::Pick { .. } | Scope::Hash { .. } => {
            // Granted first: an instance that holds as many as it may gets nothing this time, and
            // then nothing is stored either (the app hears `failed`, never a stored yes it lacks).
            // A hash's ids are held under their keys, so withdrawing a key ends them (A4); a
            // pick's under none (a pick never implies a key).
            let granted = match scope {
                Scope::Hash { .. } => door.grants_mut().grant_hash_roms(who, matched),
                _ => door.grants_mut().grant_roms(who, ids),
            };
            if granted && always && matches!(scope, Scope::Hash { .. }) {
                let keys: BTreeSet<String> = matched.iter().flat_map(|(_, k)| k.clone()).collect();
                let keys: Vec<String> = keys.into_iter().collect();
                status = store(door, who, &keys, true, by);
            }
            (granted, ids.to_vec())
        }
        Scope::System { .. } | Scope::All => {
            let key = scope.library_key().unwrap_or_default();
            // A stored yes counts for nobody while the app's build cannot be told (`builds.rs`): the
            // instance that was answered holds the key itself then.
            let holds = always && {
                status = store(door, who, std::slice::from_ref(&key), true, by);
                status == Status::Ok && door.may_use(who, &key) == Ok(true)
            };
            (holds || door.grants_mut().grant_key(who, &key), Vec::new())
        }
    };
    let Ok(r) = handler(door) else {
        return Status::Failed;
    };
    if granted {
        r.end(request, Status::Ok, roms, by.into());
        status
    } else {
        // The instance holds as many as it may (grants.rs): nothing more this time.
        r.end(request, Status::Failed, Vec::new(), by.into());
        Status::TooManyHeld
    }
}

/// `Roms.CancelRomAccess(request)` from `caller`: its own open request ends `cancelled` (the shell
/// is told). Another instance's request and an unknown id are the same `not-allowed`.
pub fn cancel_access(
    door: &mut Platform,
    caller: &Caller<'_>,
    request: &str,
    now: Instant,
) -> Status {
    let who = match door.identify_caller(caller, Gate::AnyProfile, now) {
        Ok(who) => who,
        Err(status) => return status,
    };
    let Ok(request) = arg(request, MAX_REQUEST) else {
        return Status::InvalidArgument;
    };
    let roms = match handler(door) {
        Ok(roms) => roms,
        Err(status) => return status,
    };
    if roms
        .requests
        .get(request)
        .is_none_or(|r| instance(&r.who) != instance(&who))
    {
        return Status::NotAllowed;
    }
    roms.close(request, EndedBy::App);
    Status::Ok
}

/// `Manage.ListAccessRequests`: every request the shell has to answer, oldest first (`seq`).
pub fn list_access_requests(door: &mut Platform) -> Result<Vec<Pending>, Status> {
    let roms = handler(door)?;
    let mut open: Vec<Pending> = roms
        .requests
        .iter()
        .filter(|(_, r)| r.shown && r.phase == Phase::Shell)
        .map(|(id, r)| pending_of(id, r))
        .collect();
    open.sort_by_key(|p| p.seq);
    Ok(open)
}

/// Has the instance a request open at either ROM door? One at a time (`busy`): one card over a
/// frozen app (ADR-048 A12.4).
pub(crate) fn instance_busy(door: &mut Platform, inst: &Instance) -> bool {
    handler(door).is_ok_and(|roms| roms.has_open(inst)) || crate::roms_manage::has_open(door, inst)
}

/// `Manage.HeldOpen`: per instance, the entries an `OpenRom` handed it.
pub fn held_open(door: &mut Platform) -> Result<Vec<HeldOpen>, Status> {
    Ok(handler(door)?
        .held_open
        .iter()
        .map(|((profile, scope), (app, ids))| HeldOpen {
            profile: profile.clone(),
            app: app.clone(),
            instance: scope.clone(),
            ids: ids.iter().cloned().collect(),
        })
        .collect())
}

/// Ends every request whose time ran out at `now` (`cancelled`, the shell told), and every wait for a
/// launch record that did: the request goes on by the stored keys ([`go_on`]). The adapter runs the
/// lookups that takes ([`finish_lookup`]).
#[must_use = "a request may wait for its lookup"]
pub fn expire(door: &mut Platform, now: Instant) -> Vec<Lookup> {
    let Ok(roms) = handler(door) else {
        return Vec::new();
    };
    let late: Vec<String> = roms
        .requests
        .iter()
        .filter(|(_, r)| r.until <= now)
        .map(|(id, _)| id.clone())
        .collect();
    for request in late {
        roms.close(&request, EndedBy::Timeout);
    }
    let waited: Vec<String> = roms
        .requests
        .iter()
        .filter(|(_, r)| r.wait_ends.is_some_and(|at| at <= now))
        .map(|(id, _)| id.clone())
        .collect();
    waited
        .iter()
        .filter_map(|request| go_on(door, request))
        .collect()
}

/// When the next request, or the next wait for a launch record, runs out, for the adapter's timer.
pub fn next_deadline(door: &mut Platform) -> Option<Instant> {
    handler(door)
        .ok()?
        .requests
        .values()
        .map(|r| r.wait_ends.unwrap_or(r.until).min(r.until))
        .min()
}

/// `Roms.ListRoms(scope, offset, limit)` from `caller`: one page (at most [`MAX_PAGE`]) of the
/// records GameData1 gives, each rebuilt from [`ROM_KEYS`]. `held` is the entries the instance holds this
/// time (a pick, a hash, a launch), a system id that system's (`roms.<system>` or `roms.all`),
/// `all` the collection (`roms.all`); outside a grant `not-allowed`, before any GameData1 call.
pub async fn list_roms<G: GameData>(
    core: &Mutex<Platform>,
    gd: &G,
    who: &Identity,
    scope: &str,
    offset: u32,
    limit: u32,
) -> Result<Vec<G::Record>, Status> {
    let filter = with(core, |door| list_filter(door, who, scope)).ok_or(Status::Failed)??;
    let limit = limit.min(MAX_PAGE);
    let Some(filter) = filter.filter(|_| limit > 0) else {
        return Ok(Vec::new());
    };
    match gd.list_entries(&filter, offset, limit).await {
        Ok(entries) => Ok(entries
            .into_iter()
            .map(|e| served_record(ROM_KEYS, e.record))
            .collect()),
        Err(_) => Err(Status::Failed),
    }
}

/// The filter of a `ListRoms` scope the instance may list; `None` when it holds nothing.
fn list_filter(door: &Platform, who: &Identity, scope: &str) -> Result<Option<Filter>, Status> {
    let scope = arg(scope, MAX_ROM_SCOPE)?;
    let allowed = |s: &State| *s == State::Allow;
    match scope {
        "held" => {
            let ids = door.grants().held_roms(who);
            Ok((!ids.is_empty()).then(|| Filter {
                ids: Some(ids),
                ..Filter::default()
            }))
        }
        "all" => {
            if door.may_use(who, ALL_KEY)? {
                Ok(Some(Filter::default()))
            } else {
                Err(Status::NotAllowed)
            }
        }
        system => {
            let system = system_id(system, door.systems())?;
            let key = system_key(&system);
            if door.use_states(who, &[&key, ALL_KEY])?.iter().any(allowed) {
                Ok(Some(Filter {
                    system: Some(system),
                    ..Filter::default()
                }))
            } else {
                Err(Status::NotAllowed)
            }
        }
    }
}

/// Why the instance may open an entry.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Basis {
    /// It holds the id this time (a pick, a hash, a launch grant).
    Held,
    /// `roms.all`.
    All,
    /// `roms.<system>` of the entry's system, looked up first.
    System(String),
}

impl Basis {
    fn holds(&self, door: &Platform, who: &Identity, rom: &str) -> Result<bool, Status> {
        match self {
            Basis::Held => Ok(door.grants().holds_rom(who, rom)),
            Basis::All => door.may_use(who, ALL_KEY),
            Basis::System(system) => door.may_use(who, &system_key(system)),
        }
    }
}

/// `Roms.OpenRom(id, max_fds)` from `caller`: the set's read-only fds in the entry's order, forwarded
/// from GameData1 `OpenEntry`. `max_fds` is the most fds the app's connection takes in one message
/// (ADR-048 A34): a larger set is `too-many-fds`, said only to an instance that may open it. Outside a grant `not-allowed` (an id that does not exist too); with no
/// grant at all, before any GameData1 call. `not-found` only for a held id whose entry has gone;
/// `unavailable`, for every kind of grant, when its drive is not connected or no longer has it.
/// Every fd is closed on every error path; on success they are closed when the [`OpenedSet`] is
/// dropped after the reply.
pub async fn open_rom<G: GameData>(
    core: &Mutex<Platform>,
    gd: &G,
    who: &Identity,
    id: &str,
    max_fds: u32,
) -> Result<OpenedSet<G::Fd>, Status> {
    let (rom, mut seat, basis) =
        with(core, |door| open_begin(door, who, id, max_fds)).ok_or(Status::Failed)??;
    let basis = match basis {
        Some(basis) => basis,
        None => {
            // Only the entry's system tells whether one of the instance's `roms.<system>` keys
            // covers it: one lookup, then that key.
            let listed = app_view(gd, &[rom.to_owned()]).await?;
            let Some(entry) = listed.into_iter().next() else {
                return Err(Status::NotAllowed);
            };
            let basis = Basis::System(entry.system);
            if !with(core, |door| basis.holds(door, who, rom)).ok_or(Status::Failed)?? {
                return Err(Status::NotAllowed);
            }
            basis
        }
    };
    // The largest set is reserved before OpenEntry is asked, so the seat never counts more than
    // MAX_FDS_IN_FLIGHT, not even while an answer arrives; what the set does not use is given back.
    // The process holds each counted fd up to limits::FD_COPIES times (the peak is 2N per call:
    // GameData1's reply while it is read, the app's reply while it is sent), which the unit's
    // LimitNOFILE covers.
    if !seat.carry(MAX_ENTRY_MEMBERS) {
        eprintln!(
            "ruya-platform: {} {}: OpenRom refused, {MAX_FDS_IN_FLIGHT} fds in flight",
            who.profile, who.scope
        );
        return Err(Status::RateLimited);
    }
    let holder = with(core, |door| open_asked(door, who, rom, &seat)).ok_or(Status::Failed)??;
    let opened = opened_set(core, gd, (who, rom, &holder), &basis, max_fds, &mut seat).await;
    let over = |door: &mut Platform| {
        let (roms, instance) = (handler(door)?, instance(who));
        let has = roms.held_open.contains_key(&instance);
        roms.holders.end(&instance, &holder, has);
        Ok::<(), Status>(())
    };
    with(core, over).ok_or(Status::Failed)??;
    match opened {
        Ok(members) => Ok(OpenedSet { members, seat }),
        Err(status) => {
            // It is not open after all. The instance opens nothing else until GameData1 knows: the seat is taken.
            seat.settle(0);
            held::tell(core, gd, &holder).await;
            Err(status)
        }
    }
}

/// The token the instance has as a holder (`held.rs`), which opens `rom` from now on. `failed` when it ended.
fn open_asked(
    door: &mut Platform,
    who: &Identity,
    rom: &str,
    seat: &Seat,
) -> Result<String, Status> {
    if !seat.current() {
        return Err(Status::Failed);
    }
    Ok(handler(door)?.holders.begin(&instance(who), rom))
}

/// GameData1's OpenEntry, asked again while a move writes the entry's new place: that is one write of the index, so
/// the game starts a moment later and not at all only after [`INDEX_WRITE_FOR`].
async fn open_entry<G: GameData>(
    gd: &G,
    rom: &str,
    holder: &str,
) -> Result<Vec<(String, G::Fd)>, GameDataStatus> {
    let until = Instant::now() + INDEX_WRITE_FOR;
    loop {
        match gd.open_entry(rom, holder).await {
            Err(GameDataStatus::Busy) if Instant::now() < until => {
                async_io::Timer::after(ASK_AGAIN).await;
            }
            answer => return answer,
        }
    }
}

/// [`open_rom`] from GameData1's OpenEntry of `rom` for `holder` on.
async fn opened_set<G: GameData>(
    core: &Mutex<Platform>,
    gd: &G,
    (who, rom, holder): (&Identity, &str, &str),
    basis: &Basis,
    max_fds: u32,
    seat: &mut Seat,
) -> Result<Vec<(String, G::Fd)>, Status> {
    let members = match open_entry(gd, rom, holder).await {
        Ok(members) => members,
        Err(GameDataStatus::NotFound) if *basis == Basis::Held => return Err(Status::NotFound),
        Err(GameDataStatus::NotFound) => return Err(Status::NotAllowed),
        // Said only while the grant holds, as the fds are handed out (`open_end`).
        Err(GameDataStatus::Unavailable) => {
            let holds = with(core, |door| basis.holds(door, who, rom)).ok_or(Status::Failed)??;
            return Err(if holds {
                Status::Unavailable
            } else {
                Status::NotAllowed
            });
        }
        Err(_) => return Err(Status::Failed),
    };
    if members.is_empty() || members.len() > MAX_ENTRY_MEMBERS {
        eprintln!(
            "ruya-platform: GameData1 answered {} members for {rom}: refused",
            members.len()
        );
        return Err(Status::Failed);
    }
    seat.settle(members.len());
    let fits = members.len() <= max_fds as usize;
    with(core, |door| open_end(door, who, rom, basis, seat, fits)).ok_or(Status::Failed)??;
    Ok(members)
}

/// The checked entry id `id`, its seat (`busy` when it has one) and the basis of its
/// grant: `None` when only the entry's system can tell (the instance holds some `roms.<system>`);
/// `not-allowed` when it holds nothing that could open it. The caller was identified (and its
/// bucket counted) before `id` is looked at, so an unknown caller is `not-an-app` and a flood
/// `rate-limited` whatever `id` is. A `max_fds` of 0 is `invalid-argument` as a malformed `id` is.
fn open_begin<'a>(
    door: &mut Platform,
    who: &Identity,
    id: &'a str,
    max_fds: u32,
) -> Result<(&'a str, Seat, Option<Basis>), Status> {
    let rom = entry_id_arg(id)?;
    if max_fds == 0 {
        return Err(Status::InvalidArgument);
    }
    let seat = handler(door)?
        .flights
        .seat(Kind::Rom, &instance(who))
        .ok_or(Status::Busy)?;
    let basis = basis_of(door, who, rom)?;
    Ok((rom, seat, basis))
}

/// `id` as an entry id: `invalid-argument` when it is over [`MAX_ROM_ID`], has a control
/// character or is no entry id. Asked after the caller is identified.
fn entry_id_arg(id: &str) -> Result<&str, Status> {
    let rom = arg(id, MAX_ROM_ID)?;
    if valid_entry_id(rom) {
        Ok(rom)
    } else {
        Err(Status::InvalidArgument)
    }
}

/// The basis of the instance's grant for `rom`: `None` when only the entry's system can tell (the
/// instance holds some `roms.<system>`); `not-allowed` when it holds nothing that could open it.
fn basis_of(door: &Platform, who: &Identity, rom: &str) -> Result<Option<Basis>, Status> {
    if door.grants().holds_rom(who, rom) {
        Ok(Some(Basis::Held))
    } else if door.may_use(who, ALL_KEY)? {
        Ok(Some(Basis::All))
    } else if door.may_use_some_system(who)? {
        Ok(None)
    } else {
        Err(Status::NotAllowed)
    }
}

/// After `OpenEntry`: the grant still holds (a withdrawal while it ran is seen) and the instance
/// did not end; only then whether the set fits the app's `max_fds`, and the held-open record.
fn open_end(
    door: &mut Platform,
    who: &Identity,
    rom: &str,
    basis: &Basis,
    seat: &Seat,
    fits: bool,
) -> Result<(), Status> {
    if !basis.holds(door, who, rom)? {
        return Err(Status::NotAllowed);
    }
    if !seat.current() {
        return Err(Status::Failed);
    }
    if !fits {
        return Err(Status::TooManyFds);
    }
    handler(door)?
        .held_open
        .entry(instance(who))
        .or_insert_with(|| (who.app_id.clone(), BTreeSet::new()))
        .1
        .insert(rom.to_owned());
    Ok(())
}

/// The entries `ids` (at most a page) as an app may see them, one `ListEntries` (GameData1's app
/// view): a missing id and an entry that needs a system are both not there.
async fn app_view<G: GameData>(gd: &G, ids: &[String]) -> Result<Vec<Entry<G::Record>>, Status> {
    let filter = Filter {
        ids: Some(ids.to_vec()),
        ..Filter::default()
    };
    let mut entries = gd
        .list_entries(&filter, 0, ids.len().min(MAX_PAGE as usize) as u32)
        .await
        .map_err(|_| Status::Failed)?;
    entries.retain(|e| ids.contains(&e.id));
    Ok(entries)
}

/// `Roms.OpenRomArt(ids)` from `caller` (RUY-1798, ADR-048 A33): the box art of the entries among
/// `ids` the instance may see, with OpenRom's grant rules. With no ROM grant at all it is
/// `not-allowed` and nothing is asked of GameData1. GameData1's OpenArt finds every entry of its
/// index, those that need a system included, so the ids are always looked up in the app's view
/// first (one `ListEntries`, what `ListRoms` lists), whatever the grants: an entry missing there,
/// one the instance may not see and one whose record's `art` is "" are left out alike, before
/// OpenArt is asked. The grants are read again after OpenArt, and what was withdrawn is left out.
pub async fn open_rom_art<G: GameData>(
    core: &Mutex<Platform>,
    gd: &G,
    who: &Identity,
    ids: Vec<String>,
) -> Result<OpenedArt<G::Fd>, Status> {
    let (ids, mut seat) = with(core, |door| {
        let ids = art_ids(ids).ok_or(Status::InvalidArgument)?;
        if !may_open_some_rom(door, who)? {
            return Err(Status::NotAllowed);
        }
        let seat = art_seat(door, who, ids.len())?;
        Ok((ids, seat))
    })
    .ok_or(Status::Failed)??;
    // The systems of the listed entries that have art, by id.
    let systems: BTreeMap<String, String> = app_view(gd, &ids)
        .await?
        .into_iter()
        .filter_map(|e| {
            let has_art = e.record.into_iter().any(|(key, value)| {
                key == "art" && value.text().is_some_and(|token| !token.is_empty())
            });
            has_art.then_some((e.id, e.system))
        })
        .collect();
    let ids: Vec<String> = with(core, |door| {
        let seen = visible(door, who, &systems)?;
        Ok(ids
            .into_iter()
            .filter(|id| seen.contains(id.as_str()))
            .collect())
    })
    .ok_or(Status::Failed)??;
    seat.settle(ids.len());
    fetch_art(core, gd, seat, &ids, |door, covers| {
        let seen = visible(door, who, &systems)?;
        covers.retain(|c| seen.contains(c.id.as_str()));
        Ok(())
    })
    .await
}

/// Does the instance hold any ROM grant now: an entry this time, `roms.all` or some
/// `roms.<system>`?
fn may_open_some_rom(door: &Platform, who: &Identity) -> Result<bool, Status> {
    Ok(!door.grants().held_roms(who).is_empty()
        || door.may_use(who, ALL_KEY)?
        || door.may_use_some_system(who)?)
}

/// The seat of an art call for `n` covers, every fd reserved before GameData1 is asked: `busy`
/// while the instance has another, `rate-limited` when they do not all fit.
pub(crate) fn art_seat(door: &mut Platform, who: &Identity, n: usize) -> Result<Seat, Status> {
    let mut seat = handler(door)?
        .flights
        .seat(Kind::Art, &instance(who))
        .ok_or(Status::Busy)?;
    if !seat.carry(n) {
        eprintln!(
            "ruya-platform: {} {}: {n} covers refused, {MAX_ART_FDS} art fds or \
             {MAX_FDS_IN_FLIGHT} fds in flight",
            who.profile, who.scope
        );
        return Err(Status::RateLimited);
    }
    Ok(seat)
}

/// The covers of `ids` (each once, `seat` holds an fd for each) from GameData1's `OpenArt`, the one
/// call both ROM doors make for box art. GameData1's answer is checked: only ids it was asked for,
/// each once, each with a valid token; any other answer, and any status but `ok`, is `failed` and
/// every fd closed. Then, under the core's lock, the instance must not have ended, and `recheck`
/// takes out what the caller may not have any more. With no id nothing is asked.
pub(crate) async fn fetch_art<G: GameData>(
    core: &Mutex<Platform>,
    gd: &G,
    mut seat: Seat,
    ids: &[String],
    recheck: impl FnOnce(&mut Platform, &mut Vec<Cover<G::Fd>>) -> Result<(), Status>,
) -> Result<OpenedArt<G::Fd>, Status> {
    let mut covers = match ids {
        [] => Vec::new(),
        ids => gd.open_art(ids).await.map_err(|_| Status::Failed)?,
    };
    let place = |c: &Cover<G::Fd>| ids.iter().position(|id| *id == c.id);
    let mut seen = BTreeSet::new();
    let sound = covers
        .iter()
        .all(|c| place(c).is_some_and(|at| seen.insert(at)) && valid_art_token(&c.token));
    if !sound {
        eprintln!("ruya-platform: GameData1.OpenArt: an answer that was not asked for: refused");
        return Err(Status::Failed);
    }
    covers.sort_by_key(place);
    with(core, |door| {
        if !seat.current() {
            return Err(Status::Failed);
        }
        recheck(door, &mut covers)
    })
    .ok_or(Status::Failed)??;
    seat.settle(covers.len());
    Ok(OpenedArt { covers, seat })
}

/// The entries of `systems` (id to system) the instance may see now: one it holds, or one of a
/// system it may list. One read of its permission file, however many there are.
fn visible<'a>(
    door: &Platform,
    who: &Identity,
    systems: &'a BTreeMap<String, String>,
) -> Result<BTreeSet<&'a str>, Status> {
    let keys: Vec<String> = systems.values().map(|s| system_key(s)).collect();
    let mut asked: Vec<&str> = vec![ALL_KEY];
    asked.extend(keys.iter().map(String::as_str));
    let states = door.use_states(who, &asked)?;
    let all = states.first() == Some(&State::Allow);
    Ok(systems
        .keys()
        .zip(states.iter().skip(1))
        .filter(|(id, state)| all || **state == State::Allow || door.grants().holds_rom(who, id))
        .map(|(id, _)| id.as_str())
        .collect())
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::builds::fake::Library;
    use crate::builds::AppList;
    use crate::door::tests::{directory, known, App, World, APP, OTHER};
    use crate::gamedata::fake::{entry, sha1, FakeFd, FakeGameData, FakeValue};
    use crate::gamedata::Record;
    use crate::manager::IMAGE_LAUNCH_COMMIT;
    use crate::store::MAX_COVERS;
    use futures_lite::future::block_on;
    use std::sync::atomic::Ordering;
    use std::time::Duration;

    /// The door with the ROM door registered, p1 active, over a fake collection: entry 1 (snes,
    /// one member), 2 (snes, a 3-member set), 3 (nes, one member), 4 (psx, a 128-member set).
    pub(crate) struct T {
        pub(crate) core: Arc<Mutex<Platform>>,
        gd: FakeGameData,
        library: Library,
        apps: Arc<AppList>,
        now: Instant,
        _dir: tempfile::TempDir,
    }

    /// [`setup_before_records`] with each app started by the console without a ROM, as it starts every
    /// app: its launch record is there, so its requests wait for none (A24).
    pub(crate) fn setup(apps: &[(u32, &str, &str)]) -> (T, Vec<App>) {
        let (t, callers) = setup_before_records(apps);
        t.started_without_rom(apps);
        (t, callers)
    }

    /// The door before any launch record came.
    fn setup_before_records(apps: &[(u32, &str, &str)]) -> (T, Vec<App>) {
        let mut w = World::new();
        let apps = apps.iter().map(|(n, a, i)| w.app(*n, a, i)).collect();
        let mut f = w.door();
        f.door
            .registry_mut()
            .register_hooks(INTERFACE, Box::<Roms>::default())
            .expect("registers");
        let gd = FakeGameData::default();
        gd.add(1, "snes", 1);
        gd.add(2, "snes", 3);
        gd.add(3, "nes", 1);
        gd.add(4, "psx", 128);
        let library = Library::default();
        let t = T {
            core: Arc::new(Mutex::new(f.door)),
            gd,
            apps: Arc::new(library.list()),
            library,
            now: f.now,
            _dir: f.dir,
        };
        (t, apps)
    }

    fn strs(v: &[String]) -> ArgValue {
        ArgValue::Strs(v.to_vec())
    }

    fn args(pairs: &[(&str, ArgValue)]) -> Args {
        pairs
            .iter()
            .map(|(k, v)| ((*k).to_owned(), v.clone()))
            .collect()
    }

    pub(crate) fn sys(system: &str) -> Args {
        args(&[("system", ArgValue::Str(system.into()))])
    }

    fn hash(system: &str, sha1s: &[String]) -> Args {
        args(&[
            ("system", ArgValue::Str(system.into())),
            ("sha1s", strs(sha1s)),
        ])
    }

    fn pick(system: &str, several: bool) -> Args {
        args(&[
            ("system", ArgValue::Str(system.into())),
            ("several", ArgValue::Bool(several)),
        ])
    }

    impl T {
        fn door(&self) -> std::sync::MutexGuard<'_, Platform> {
            self.core.lock().expect("core")
        }

        fn at(&self, secs: u64) -> Instant {
            self.now + Duration::from_secs(secs)
        }

        /// `RequestRomAccess` as the adapter runs it: the call, then its reply sent (`replied`).
        pub(crate) fn request(&self, a: &App, scope: &str, args: &Args) -> Opened {
            self.request_at(a, scope, args, self.now)
        }

        fn request_at(&self, a: &App, scope: &str, args: &Args, now: Instant) -> Opened {
            let who = match self.enter(a, now) {
                Ok(who) => who,
                Err(status) => return Opened::refused(status),
            };
            let mut door = self.door();
            let opened = request_access(&mut door, &who, scope, || Ok(args.clone()), now);
            replied(&mut door, &opened.request);
            opened
        }

        /// The caller `a` as the adapter identifies it before each call.
        fn enter(&self, a: &App, now: Instant) -> Result<Identity, Status> {
            let gate = Gate::ActiveProfile;
            block_on(self.apps.enter(&self.core, &a.caller(), gate, now))
        }

        pub(crate) fn notices(&self) -> Vec<Notice> {
            drain(&mut self.door())
        }

        /// `Manage.GrantLaunch` of p1's instance `instance` of `app` with the ROM `rom`, and the
        /// lookup it leaves for a waiting request.
        fn grant(&self, app: &str, instance: &str, rom: &str) -> (Status, Option<Lookup>) {
            let scope = crate::door::tests::scope_of(app, instance);
            grant_launch(&mut self.door(), "p1", app, &scope, rom)
        }

        /// [`T::grant`] as the adapter runs it: the reply, then the lookup.
        fn launch(&self, app: &str, instance: &str, rom: &str) -> Status {
            let (status, lookup) = self.grant(app, instance, rom);
            if let Some(lookup) = lookup {
                self.look_up(lookup);
            }
            status
        }

        /// The launch records of `apps` (profile number, app, instance), each without a ROM.
        fn started_without_rom(&self, apps: &[(u32, &str, &str)]) {
            for (n, app, instance) in apps {
                let scope = crate::door::tests::scope_of(app, instance);
                let granted = grant_launch(&mut self.door(), &format!("p{n}"), app, &scope, "");
                assert_eq!(granted, (Status::Ok, None), "{app} {instance}");
            }
        }

        fn look_up(&self, lookup: Lookup) {
            block_on(finish_lookup(&self.core, &self.gd, lookup));
        }

        /// [`expire`] as the adapter's timer runs it: the lookups it leaves too.
        fn expire(&self, now: Instant) {
            let lookups = expire(&mut self.door(), now);
            for lookup in lookups {
                self.look_up(lookup);
            }
        }

        fn listed(&self) -> usize {
            list_access_requests(&mut self.door())
                .expect("served")
                .len()
        }

        fn answer(&self, request: &str, choice: &str, ids: &[String]) -> Status {
            block_on(answer_access(
                &self.core,
                &self.gd,
                request,
                choice,
                ids,
                Manager::Shell,
            ))
        }

        fn open(&self, a: &App, id: &str) -> Result<OpenedSet<FakeFd>, Status> {
            self.open_at(a, id, self.now)
        }

        fn open_at(&self, a: &App, id: &str, now: Instant) -> Result<OpenedSet<FakeFd>, Status> {
            let who = self.enter(a, now)?;
            block_on(open_rom(&self.core, &self.gd, &who, id, 128))
        }

        /// `OpenRom(id, max_fds)` of `a`, `secs` after the start.
        fn open_max(
            &self,
            a: &App,
            id: &str,
            max_fds: u32,
            secs: u64,
        ) -> Result<OpenedSet<FakeFd>, Status> {
            let who = self.enter(a, self.at(secs))?;
            block_on(open_rom(&self.core, &self.gd, &who, id, max_fds))
        }

        fn list(&self, a: &App, scope: &str) -> Result<Vec<Record<FakeValue>>, Status> {
            let who = self.enter(a, self.now)?;
            block_on(list_roms(&self.core, &self.gd, &who, scope, 0, MAX_PAGE))
        }

        fn set(&self, profile: &str, app: &str, key: &str, allowed: bool) {
            assert_eq!(
                self.door()
                    .set_permission(profile, app, key, allowed, Manager::Root),
                Status::Ok,
                "{key}"
            );
        }

        fn state(&self, profile: &str, app: &str, key: &str) -> State {
            self.door().state(profile, app, key).expect("readable")
        }

        /// The ids the instance of `a` holds this time (what `ListRoms("held")` asks for).
        fn held(&self, a: &App) -> Vec<String> {
            let mut door = self.door();
            let who = door
                .identify_caller(&a.caller(), Gate::ActiveProfile, self.now)
                .expect("identified");
            door.grants().held_roms(&who)
        }

        fn held_open(&self) -> Vec<HeldOpen> {
            held_open(&mut self.door()).expect("served")
        }

        fn in_flight(&self) -> usize {
            handler(&mut self.door()).expect("served").fds_in_flight()
        }

        /// `OpenRomArt(ids)` of `a` at `secs` after the start (each test spreads its calls so the
        /// token bucket never refuses one it does not mean to).
        fn art_at(&self, a: &App, ids: &[String], secs: u64) -> Result<OpenedArt<FakeFd>, Status> {
            let who = self.enter(a, self.at(secs))?;
            block_on(open_rom_art(&self.core, &self.gd, &who, ids.to_vec()))
        }

        fn art_opens(&self) -> usize {
            self.gd.art_opens.load(std::sync::atomic::Ordering::SeqCst)
        }

        /// `count` entries of `system` with art, `entry(from)` on.
        fn covers(&self, system: &str, from: u8, count: u8) -> Vec<String> {
            let ids: Vec<String> = (from..from + count).map(entry).collect();
            for n in from..from + count {
                self.gd.add(n, system, 1);
                self.gd.set_art(n, &format!("t{n}"));
            }
            ids
        }
    }

    /// The (id, token) of each cover, in order; each fd is the one its token names.
    fn covers_of(art: &OpenedArt<FakeFd>) -> Vec<(String, String)> {
        art.covers()
            .iter()
            .map(|c| {
                assert_eq!(c.fd.member, format!("{}-{}.webp", c.id, c.token));
                (c.id.clone(), c.token.clone())
            })
            .collect()
    }

    /// The one response among `notices` (its status and ids), and the names it goes to.
    fn response(notices: &[Notice]) -> (Status, Vec<String>, Vec<String>) {
        let found: Vec<_> = notices
            .iter()
            .filter_map(|n| match n {
                Notice::Response {
                    names,
                    status,
                    roms,
                    ..
                } => Some((*status, roms.clone(), names.clone())),
                _ => None,
            })
            .collect();
        assert_eq!(found.len(), 1, "one response: {notices:?}");
        found[0].clone()
    }

    fn requested(notices: &[Notice]) -> bool {
        notices.iter().any(|n| matches!(n, Notice::Requested(_)))
    }

    fn member_names(set: &OpenedSet<FakeFd>) -> Vec<String> {
        set.members().iter().map(|(name, _)| name.clone()).collect()
    }

    // ---- D1a criterion 1: what a request reveals (`rom-request-reveals-nothing`) ----

    /// Owned, absent and stored-deny SHA-1s answer identically: `ok` and a request id at once, no
    /// lookup, no GameData1 call, and in the end `cancelled` with no ids. The stored no is read
    /// before any lookup (no timing oracle on the collection).
    #[test]
    fn rom_request_reveals_nothing() {
        let (t, apps) = setup(&[
            (1, APP, "1"),
            (1, APP, "2"),
            (1, OTHER, "3"),
            (1, OTHER, "4"),
        ]);
        let (owned, absent) = (sha1(2), sha1(99));
        t.set("p1", OTHER, &rom_key(&owned), false);
        t.set("p1", OTHER, &rom_key(&absent), false);
        let cases = [
            ("owned, unset", &apps[0], &owned, false),
            ("absent, unset", &apps[1], &absent, false),
            ("owned, stored deny", &apps[2], &owned, true),
            ("absent, stored deny", &apps[3], &absent, true),
        ];
        let mut ends = Vec::new();
        for (case, app, sha, denied) in cases {
            let opened = t.request(app, "hash", &hash("snes", std::slice::from_ref(sha)));
            assert_eq!(opened.status, Status::Ok, "{case}");
            assert_eq!(opened.request.len(), 32, "{case}");
            assert_eq!(opened.lookup, None, "{case}: nothing to look up");
            assert_eq!(
                t.gd.calls(),
                0,
                "{case}: no GameData1 call before the answer"
            );
            let mut notices = t.notices();
            if !denied {
                assert!(requested(&notices), "{case}: the shell asks: {notices:?}");
                assert_eq!(t.answer(&opened.request, "cancel", &[]), Status::Ok);
                notices = t.notices();
            }
            let (status, roms, names) = response(&notices);
            assert_eq!(
                names,
                std::slice::from_ref(&app.name),
                "{case}: to the instance alone"
            );
            ends.push((status, roms));
            assert_eq!(t.gd.calls(), 0, "{case}");
        }
        assert!(
            ends.iter().all(|e| *e == (Status::Cancelled, Vec::new())),
            "{ends:?}"
        );
    }

    /// A no for each named SHA-1, or for one with nothing allowed, is `cancelled` without a
    /// lookup, a library allow or not; only an allow looks the collection up, and then once.
    #[test]
    fn a_stored_no_and_only_an_allow_looks_up() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        t.set("p1", APP, &rom_key(&sha1(2)), false);
        for (dumps, library) in [
            (vec![sha1(1), sha1(2)], false),
            (vec![sha1(2)], false),
            (vec![sha1(2)], true),
        ] {
            if library {
                t.set("p1", APP, "roms.snes", true);
            }
            let opened = t.request(&apps[0], "hash", &hash("snes", &dumps));
            assert_eq!((opened.status, opened.lookup), (Status::Ok, None));
            let notices = t.notices();
            assert!(!requested(&notices), "{dumps:?} {library}");
            assert_eq!(response(&notices).0, Status::Cancelled);
            assert_eq!(t.gd.calls(), 0);
        }
        t.set("p1", APP, &rom_key(&sha1(1)), true);
        let opened = t.request(&apps[1], "hash", &hash("snes", &[sha1(1)]));
        assert_eq!(t.gd.calls(), 0, "the lookup runs after the reply");
        assert!(t.notices().is_empty());
        let lookup = opened.lookup.expect("a stored allow looks up");
        t.look_up(lookup);
        assert_eq!(t.gd.calls(), 1);
        let (status, roms, _) = response(&t.notices());
        assert_eq!((status, roms), (Status::Ok, vec![entry(1)]));
    }

    /// A `hash` allowed by the system key with no match goes to the shell like an unset key (the
    /// card offers Import); a `system` or `all` allow is `ok` at once with no call.
    #[test]
    fn an_allowed_hash_with_no_match_asks_and_a_library_allow_is_ok_at_once() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2"), (1, APP, "3")]);
        t.set("p1", APP, "roms.snes", true);
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(99)]));
        t.look_up(opened.lookup.expect("looks up"));
        let notices = t.notices();
        assert!(requested(&notices), "{notices:?}");
        assert_eq!(t.answer(&opened.request, "cancel", &[]), Status::Ok);
        t.notices();
        let calls = t.gd.calls();
        t.request(&apps[1], "system", &sys("snes"));
        assert_eq!(response(&t.notices()).0, Status::Ok);
        t.set("p1", APP, "roms.all", true);
        t.request(&apps[2], "all", &Args::new());
        assert_eq!(response(&t.notices()).0, Status::Ok);
        assert_eq!(t.gd.calls(), calls, "a library scope looks nothing up");
    }

    // ---- D1a criterion 2: grammar ----

    #[test]
    fn the_request_grammar() {
        let (t, apps) = setup(&[(1, APP, "1"), (2, APP, "2")]);
        let a = &apps[0];
        let upper = sha1(0xab).to_uppercase();
        let seventeen: Vec<String> = (0..17).map(sha1).collect();
        let bad: Vec<(&str, Args)> = vec![
            ("bogus", Args::new()),
            ("", Args::new()),
            ("held", Args::new()),
            ("pick", Args::new()),
            ("pick", args(&[("system", ArgValue::Bool(true))])),
            (
                "pick",
                args(&[
                    ("system", ArgValue::Str("snes".into())),
                    ("several", ArgValue::Str("yes".into())),
                ]),
            ),
            (
                "pick",
                args(&[
                    ("system", ArgValue::Str("snes".into())),
                    ("extra", ArgValue::Bool(true)),
                ]),
            ),
            ("system", sys("SNES")),
            ("system", sys("all")),
            ("system", sys("manage")),
            ("system", sys("gba")),
            ("system", sys("")),
            ("system", args(&[("system", ArgValue::Other)])),
            ("hash", hash("snes", &[])),
            ("hash", hash("snes", &seventeen)),
            ("hash", hash("snes", &[sha1(1), sha1(1)])),
            ("hash", hash("snes", &[upper])),
            ("hash", hash("snes", &[sha1(1)[..39].to_owned()])),
            ("hash", sys("snes")),
            (
                "hash",
                args(&[
                    ("system", ArgValue::Str("snes".into())),
                    ("sha1s", ArgValue::Str(sha1(1))),
                ]),
            ),
            ("all", sys("snes")),
        ];
        for (i, (scope, args)) in bad.iter().enumerate() {
            let opened = t.request_at(a, scope, args, t.at(i as u64));
            assert_eq!(
                opened,
                Opened::refused(Status::InvalidArgument),
                "{scope} {args:?}"
            );
        }
        assert!(t.notices().is_empty());
        let late = t.at(100);
        assert_eq!(
            t.request_at(&apps[1], "all", &Args::new(), late),
            Opened::refused(Status::NotAllowed),
            "an app of a profile that is not the active one"
        );
        assert_eq!(t.gd.calls(), 0);
    }

    /// `pick` opens the picker whatever the stored keys say.
    #[test]
    fn a_pick_always_opens_the_picker() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, OTHER, "2")]);
        t.set("p1", APP, "roms.snes", true);
        t.set("p1", APP, "roms.all", true);
        t.set("p1", OTHER, "roms.snes", false);
        for (i, (a, app)) in apps.iter().zip([APP, OTHER]).enumerate() {
            let opened = t.request(a, "pick", &pick("snes", false));
            assert_eq!(opened.status, Status::Ok);
            let notices = t.notices();
            assert_eq!(
                notices,
                [Notice::Requested(Pending {
                    seq: i as u64 + 1,
                    request: opened.request.clone(),
                    profile: "p1".into(),
                    app: app.into(),
                    scope: "pick".into(),
                    args: pick("snes", false),
                })]
            );
        }
        assert_eq!(t.gd.calls(), 0);
    }

    // ---- D1a criterion 3: rates and fds ----

    #[test]
    fn a_second_open_request_of_an_instance_is_busy() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        let first = t.request(&apps[0], "pick", &pick("snes", false));
        assert_eq!(first.status, Status::Ok);
        assert_eq!(
            t.request(&apps[0], "all", &Args::new()),
            Opened::refused(Status::Busy)
        );
        assert_eq!(
            t.request(&apps[1], "all", &Args::new()).status,
            Status::Ok,
            "another instance"
        );
        assert_eq!(t.answer(&first.request, "cancel", &[]), Status::Ok);
        assert_eq!(
            t.request(&apps[0], "all", &Args::new()).status,
            Status::Ok,
            "its request ended; the other instance's open one is not its"
        );
    }

    /// Five instances of APP in profile p1, which may list every system (`roms.all`): enough
    /// to fill the 512 fds in flight with the 128-member entry and ask once more.
    fn five_instances_with_roms_all() -> (T, Vec<App>) {
        let list: Vec<(u32, &str, String)> = (1..=5).map(|n| (1, APP, n.to_string())).collect();
        let list: Vec<(u32, &str, &str)> =
            list.iter().map(|(n, a, i)| (*n, *a, i.as_str())).collect();
        let (t, apps) = setup(&list);
        t.set("p1", APP, "roms.all", true);
        (t, apps)
    }

    /// One OpenRom in flight per instance; at most 512 fds in flight in all, and a call past it
    /// closes every fd it got (a set is never split); nothing is kept once the replies are gone.
    #[test]
    fn one_open_rom_in_flight_per_instance_and_512_fds_in_all() {
        let (t, apps) = five_instances_with_roms_all();
        let psx = entry(4);
        let first = t.open(&apps[0], &psx).expect("opens");
        assert_eq!(first.members().len(), 128, "128 members are served");
        let calls = t.gd.calls();
        assert_eq!(
            t.open(&apps[0], &entry(1)).err(),
            Some(Status::Busy),
            "its reply is not sent yet"
        );
        assert_eq!(t.gd.calls(), calls, "busy calls nothing");
        let mut held = vec![first];
        for a in &apps[1..4] {
            held.push(t.open(a, &psx).expect("fits"));
        }
        assert_eq!((t.in_flight(), t.gd.live_fds()), (512, 512));
        let calls = t.gd.calls();
        assert_eq!(t.open(&apps[4], &psx).err(), Some(Status::RateLimited));
        assert_eq!(
            (t.in_flight(), t.gd.live_fds(), t.gd.calls()),
            (512, 512, calls),
            "refused before OpenEntry: the largest set is reserved first, no fd was opened"
        );
        let mut members = held.pop().expect("held").into_members();
        let last = members.pop().expect("a member");
        drop(members);
        assert_eq!(
            (t.in_flight(), t.gd.live_fds()),
            (512, 385),
            "the seat counts until the last fd of the reply is gone"
        );
        drop(last);
        assert_eq!((t.in_flight(), t.gd.live_fds()), (384, 384));
        assert!(t.open(&apps[4], &psx).is_ok(), "room again");
        drop(held);
        assert_eq!((t.in_flight(), t.gd.live_fds()), (0, 0));
        assert!(
            t.open(&apps[0], &entry(1)).is_ok(),
            "the seat was given back"
        );
        assert_eq!((t.in_flight(), t.gd.live_fds()), (0, 0));
    }

    /// ADR-048 A34: a set larger than the app's connection takes is `too-many-fds`, never a part of
    /// it; every fd and the call's place are given back and nothing is recorded as open.
    #[test]
    fn a_set_over_the_apps_max_fds_is_too_many_fds() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, OTHER, "2"), (1, APP, "3")]);
        t.gd.add(17, "psx", 17);
        t.set("p1", APP, "roms.all", true);
        let (a, set) = (&apps[0], entry(17));
        assert_eq!(t.open_max(a, &set, 16, 0).err(), Some(Status::TooManyFds));
        assert_eq!((t.in_flight(), t.gd.live_fds()), (0, 0));
        assert!(t.held_open().is_empty(), "it was not opened");

        for max_fds in [17, 128, u32::MAX] {
            let opened = t.open_max(a, &set, max_fds, 1).expect("its place is free");
            assert_eq!(opened.members().len(), 17);
        }
        assert_eq!(
            t.open_max(a, &entry(1), 1, 2)
                .map(|s| s.members().len())
                .ok(),
            Some(1)
        );

        let calls = t.gd.calls();
        assert_eq!(
            t.open_max(a, &set, 0, 3).err(),
            Some(Status::InvalidArgument)
        );
        assert_eq!(t.gd.calls(), calls, "0 asks nothing");

        // Without a grant the size is not told; nor once it was withdrawn while the set was opened.
        for max_fds in [16, 128] {
            let refused = t.open_max(&apps[1], &set, max_fds, 4).err();
            assert_eq!(refused, Some(Status::NotAllowed), "{max_fds}");
        }
        let core = t.core.clone();
        *t.gd.on_open.lock().expect("fake") = Some(Box::new(move || {
            let mut door = core.lock().expect("free");
            door.set_permission("p1", APP, "roms.all", false, Manager::Root);
        }));
        assert_eq!(
            t.open_max(&apps[2], &set, 16, 5).err(),
            Some(Status::NotAllowed)
        );
        assert_eq!((t.in_flight(), t.gd.live_fds()), (0, 0));
    }

    /// No fd outlives the call on any error path.
    #[test]
    fn no_fd_is_kept_on_any_error_path() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2"), (1, APP, "3")]);
        let a = &apps[0];
        t.set("p1", APP, "roms.all", true);
        *t.gd.fail.lock().expect("fake") = Some(GameDataStatus::Failed);
        assert_eq!(t.open(a, &entry(2)).err(), Some(Status::Failed));
        *t.gd.fail.lock().expect("fake") = None;
        assert_eq!(t.gd.live_fds(), 0);

        // The grant withdrawn while OpenEntry ran: its fds are closed, nothing is recorded. The
        // fake takes the core's lock inside the call: the door does not hold it across.
        let core = t.core.clone();
        *t.gd.on_open.lock().expect("fake") = Some(Box::new(move || {
            let status = core.lock().expect("free").set_permission(
                "p1",
                APP,
                "roms.all",
                false,
                Manager::Root,
            );
            assert_eq!(status, Status::Ok);
        }));
        assert_eq!(t.open(&apps[1], &entry(2)).err(), Some(Status::NotAllowed));
        assert_eq!(t.gd.live_fds(), 0);
        assert!(t.held_open().is_empty());

        // The instance ended while OpenEntry ran: nothing is handed out or recorded.
        t.set("p1", APP, "roms.all", true);
        let core = t.core.clone();
        let scope = ruya_flatpak::scope::instance_scope(APP, "3").expect("valid");
        *t.gd.on_open.lock().expect("fake") = Some(Box::new(move || {
            core.lock().expect("free").instance_ended("p1", &scope);
        }));
        assert_eq!(t.open(&apps[2], &entry(2)).err(), Some(Status::Failed));
        assert_eq!((t.gd.live_fds(), t.in_flight()), (0, 0));
        assert!(t.held_open().is_empty());
    }

    /// The token buckets count the ROM door's calls like every other.
    #[test]
    fn the_token_bucket_still_counts_calls() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        for _ in 0..10 {
            assert_eq!(t.list(&apps[0], "all").err(), Some(Status::NotAllowed));
        }
        assert_eq!(t.list(&apps[0], "all").err(), Some(Status::RateLimited));
        assert_eq!(t.open(&apps[0], &entry(1)).err(), Some(Status::RateLimited));
        assert_eq!(t.gd.calls(), 0);
    }

    /// RUY-1369: a request's `args` are read after the token bucket: a caller it refuses costs no
    /// copy. The bucket is `AppList::enter`'s, and a request is opened for the identity that gives.
    #[test]
    fn a_rate_limited_caller_is_refused_before_its_request() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        for _ in 0..10 {
            assert_eq!(t.list(&apps[0], "all").err(), Some(Status::NotAllowed));
        }
        assert_eq!(t.enter(&apps[0], t.now).err(), Some(Status::RateLimited));
        let refused = t.request(&apps[0], "all", &Args::new());
        assert_eq!(refused, Opened::refused(Status::RateLimited));
        assert!(t.notices().is_empty());
    }

    /// ADR-064 points 1 and 4 at the door: the permission of another build counts for the same
    /// maker's app only; any other app under the id is refused and asks the player.
    #[test]
    fn another_makers_build_asks_again_and_may_read_nothing_meanwhile() {
        let before = "0b".repeat(32);
        let maker = Some("play:0123456789abcdef0123456789abcdef");
        for (now, allowed) in [(maker, true), (None, false), (Some("remote:x"), false)] {
            let (t, apps) = setup(&[(1, APP, "1")]);
            let a = &apps[0];
            for installed in [&[][..], &[(APP, before.as_str(), maker)]] {
                t.library.installs(installed);
                assert!(block_on(t.apps.read(&t.core)));
            }
            t.set("p1", APP, "roms.all", true);
            t.library.reads();
            t.library.installs(&[(APP, IMAGE_LAUNCH_COMMIT, now)]);
            if allowed {
                assert_eq!(t.list(a, "all").map(|l| l.len()), Ok(4));
                assert!(t.open(a, &entry(1)).is_ok());
                t.request(a, "all", &Args::new());
                assert!(!requested(&t.notices()), "no card");
            } else {
                assert_eq!(t.list(a, "all").err(), Some(Status::NotAllowed), "{now:?}");
                assert_eq!(t.open(a, &entry(1)).err(), Some(Status::NotAllowed));
                let art = t.art_at(a, &[entry(1)], 0).err();
                assert_eq!(art, Some(Status::NotAllowed));
                assert_eq!(t.gd.calls(), 0);
                let opened = t.request(a, "all", &Args::new());
                assert!(requested(&t.notices()), "{now:?}: the card");
                assert_eq!(t.answer(&opened.request, "always", &[]), Status::Ok);
                assert_eq!(t.list(a, "all").map(|l| l.len()), Ok(4));
            }
            assert_eq!(t.library.reads(), 1, "{now:?}");
        }
    }

    /// An app Flatpak left half changed: no stored yes counts, so the player is asked at each start,
    /// and what they answer holds for the instance that asked.
    #[test]
    fn an_always_for_an_app_whose_build_cannot_be_told_holds_for_the_instance() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        t.library.installs(&[(APP, "", None)]);
        assert!(block_on(t.apps.read(&t.core)));
        let opened = t.request(&apps[0], "all", &Args::new());
        assert!(requested(&t.notices()), "the card");
        assert_eq!(t.answer(&opened.request, "always", &[]), Status::Ok);
        assert_eq!(t.list(&apps[0], "all").map(|l| l.len()), Ok(4));
        let next = t.list(&apps[1], "all").err();
        assert_eq!(next, Some(Status::NotAllowed), "the next instance asks");
        // Its build is known again: the stored answer counts.
        t.library.installs(&[(APP, IMAGE_LAUNCH_COMMIT, None)]);
        assert!(block_on(t.apps.read(&t.core)));
        assert_eq!(t.list(&apps[1], "all").map(|l| l.len()), Ok(4));
    }

    /// RUY-1369: `args` that cannot be read end the request `invalid-argument`: nothing opens
    /// (the instance's next request is not `busy`), nothing goes to the shell or the app.
    #[test]
    fn args_that_cannot_be_read_open_nothing() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let who = t.enter(&apps[0], t.now).expect("an app");
        let opened = request_access(
            &mut t.door(),
            &who,
            "all",
            || Err(Status::InvalidArgument),
            t.now,
        );
        assert_eq!(opened.status, Status::InvalidArgument);
        assert!(opened.request.is_empty());
        assert!(t.notices().is_empty(), "no AccessRequested, no response");
        assert_eq!(t.request(&apps[0], "all", &Args::new()).status, Status::Ok);
    }

    // ---- D1a criterion 4: AnswerAccess ----

    /// A pick grants exactly the picked ids, to that instance only (every connection of it), with
    /// one GameData1 call to check them.
    #[test]
    fn a_pick_grants_exactly_the_picked_ids_to_that_instance_only() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2"), (1, APP, "1")]);
        let (a, other, a_again) = (&apps[0], &apps[1], &apps[2]);
        let opened = t.request(a, "pick", &pick("snes", true));
        t.notices();
        assert_eq!(
            t.answer(&opened.request, "once", &[entry(1), entry(2)]),
            Status::Ok
        );
        assert_eq!(t.gd.calls(), 1, "one ListEntries checks the ids");
        let (status, roms, _) = response(&t.notices());
        assert_eq!((status, roms), (Status::Ok, vec![entry(1), entry(2)]));
        assert_eq!(member_names(&t.open(a, &entry(2)).expect("held")).len(), 3);
        assert_eq!(t.open(a, &entry(3)).err(), Some(Status::NotAllowed));
        assert_eq!(
            t.open(other, &entry(1)).err(),
            Some(Status::NotAllowed),
            "another instance of the app"
        );
        assert!(
            t.open(a_again, &entry(1)).is_ok(),
            "another connection of the same instance"
        );
        assert_eq!(
            t.state("p1", APP, "roms.snes"),
            State::Ask,
            "a pick is no key"
        );
    }

    /// The answer's ids are checked; a mismatch grants nothing and leaves the request open.
    #[test]
    fn the_answers_ids_are_checked() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        let opened = t.request(&apps[0], "pick", &pick("snes", false));
        let r = opened.request.clone();
        let mismatches: Vec<(&str, Vec<String>)> = vec![
            ("once", vec![entry(3)]),
            ("once", vec![entry(77)]),
            ("once", vec![entry(1), entry(2)]),
            ("once", vec![]),
            ("once", vec!["xyz".into()]),
            ("once", vec![entry(1), entry(1)]),
            ("deny", vec![entry(1)]),
            ("maybe", vec![entry(1)]),
        ];
        for (choice, ids) in &mismatches {
            assert_eq!(
                t.answer(&r, choice, ids),
                Status::InvalidArgument,
                "{choice} {ids:?}"
            );
        }
        assert_eq!(t.answer("nope", "cancel", &[]), Status::InvalidArgument);
        assert_eq!(
            t.answer(&"x".repeat(65), "cancel", &[]),
            Status::InvalidArgument
        );
        assert_eq!(t.gd.calls(), 2, "only the well-formed ids were looked up");
        let who = identity(&t, &apps[0]);
        assert!(!t.door().grants().holds_rom(&who, &entry(3)));
        assert_eq!(
            list_access_requests(&mut t.door()).expect("served").len(),
            1,
            "still open"
        );
        let opened = t.request(&apps[1], "hash", &hash("snes", &[sha1(1)]));
        assert_eq!(
            t.answer(&opened.request, "once", &[entry(2)]),
            Status::InvalidArgument,
            "a hash answer must match the request's SHA-1s"
        );
        assert_eq!(t.answer(&opened.request, "once", &[entry(1)]), Status::Ok);
        assert_eq!(t.answer(&r, "once", &[entry(1)]), Status::Ok);
    }

    fn identity(t: &T, a: &App) -> Identity {
        t.door()
            .identify_caller(&a.caller(), Gate::AnyProfile, t.at(1000))
            .expect("known")
    }

    /// Always stores the library key, Once grants it to the instance only, a guest's Always is
    /// Once and a pick's Always stores nothing.
    #[test]
    fn always_stores_once_grants_this_time_and_a_guest_keeps_nothing() {
        let (t, apps) = setup(&[
            (1, APP, "1"),
            (1, APP, "2"),
            (1, OTHER, "3"),
            (1, OTHER, "4"),
            (1, OTHER, "5"),
        ]);
        let opened = t.request(&apps[0], "system", &sys("snes"));
        t.notices();
        assert_eq!(t.answer(&opened.request, "always", &[]), Status::Ok);
        assert_eq!(response(&t.notices()).0, Status::Ok);
        assert_eq!(t.state("p1", APP, "roms.snes"), State::Allow);
        t.request(&apps[1], "system", &sys("snes"));
        assert_eq!(response(&t.notices()).0, Status::Ok, "stored: no card");

        let opened = t.request(&apps[2], "system", &sys("snes"));
        t.notices();
        assert_eq!(t.answer(&opened.request, "once", &[]), Status::Ok);
        t.notices();
        assert_eq!(
            t.state("p1", OTHER, "roms.snes"),
            State::Ask,
            "never written"
        );
        assert!(t.list(&apps[2], "snes").is_ok(), "this instance may list");
        assert_eq!(t.list(&apps[3], "snes").err(), Some(Status::NotAllowed));

        let opened = t.request(&apps[4], "pick", &pick("snes", false));
        t.notices();
        assert_eq!(t.answer(&opened.request, "always", &[entry(1)]), Status::Ok);
        assert_eq!(
            t.door().list_permissions("p1").expect("readable").len(),
            1,
            "a pick stores no key"
        );
    }

    #[test]
    fn a_guests_always_is_once() {
        let started = [(3, APP, "1"), (3, APP, "2")];
        let (t, apps) = setup_before_records(&started);
        t.door()
            .follow_profiles(directory(&["p1", "p2", "p3"], &[], &["p3"]), "p3", t.now);
        t.started_without_rom(&started);
        let opened = t.request(&apps[0], "system", &sys("nes"));
        t.notices();
        assert_eq!(t.answer(&opened.request, "always", &[]), Status::Ok);
        assert_eq!(response(&t.notices()).0, Status::Ok);
        assert_eq!(t.state("p3", APP, "roms.nes"), State::Ask, "nothing kept");
        assert_eq!(t.list(&apps[0], "nes").expect("held this time").len(), 1);
        assert_eq!(t.list(&apps[1], "nes").err(), Some(Status::NotAllowed));
        let opened = t.request(&apps[1], "hash", &hash("snes", &[sha1(2)]));
        t.notices();
        assert_eq!(t.answer(&opened.request, "deny", &[]), Status::Ok);
        assert_eq!(response(&t.notices()).0, Status::Cancelled);
        assert_eq!(
            t.state("p3", APP, &rom_key(&sha1(2))),
            State::Ask,
            "nor a no"
        );
    }

    /// A stored Always that would be a 257th `rom.*` key is Once, and the shell hears
    /// `limit-reached`; the app hears `ok`.
    #[test]
    fn a_257th_rom_key_is_once_and_limit_reached() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        for n in 0..256u32 {
            t.set("p1", APP, &format!("rom.{n:040x}"), true);
        }
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
        assert!(requested(&t.notices()));
        assert_eq!(
            t.answer(&opened.request, "always", &[entry(2)]),
            Status::LimitReached
        );
        let (status, roms, _) = response(&t.notices());
        assert_eq!((status, roms), (Status::Ok, vec![entry(2)]));
        assert_eq!(t.state("p1", APP, &rom_key(&sha1(2))), State::Ask);
        assert_eq!(
            t.open(&apps[0], &entry(2)).expect("once").members().len(),
            3
        );
    }

    /// Don't allow stores a no for every copy; at the cap it writes nothing more and the app
    /// still hears only `cancelled`. The next request with a stored no asks nobody.
    #[test]
    fn a_deny_stores_a_no_and_stops_at_the_cap() {
        let (t, apps) = setup(&[
            (1, APP, "1"),
            (1, APP, "2"),
            (1, OTHER, "3"),
            (1, OTHER, "4"),
        ]);
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(1), sha1(2)]));
        t.notices();
        assert_eq!(t.answer(&opened.request, "deny", &[]), Status::Ok);
        assert_eq!(response(&t.notices()).0, Status::Cancelled);
        assert_eq!(t.state("p1", APP, &rom_key(&sha1(1))), State::Deny);
        assert_eq!(t.state("p1", APP, &rom_key(&sha1(2))), State::Deny);
        t.request(&apps[1], "hash", &hash("snes", &[sha1(2)]));
        let notices = t.notices();
        assert!(!requested(&notices));
        assert_eq!(response(&notices).0, Status::Cancelled);

        for n in 0..255u32 {
            t.set("p1", OTHER, &format!("rom.{n:040x}"), true);
        }
        let shas = [sha1(1), sha1(2), sha1(3)];
        let opened = t.request(&apps[2], "hash", &hash("snes", &shas));
        t.notices();
        assert_eq!(t.answer(&opened.request, "deny", &[]), Status::LimitReached);
        assert_eq!(response(&t.notices()).0, Status::Cancelled);
        let states: Vec<State> = shas
            .iter()
            .map(|s| t.state("p1", OTHER, &rom_key(s)))
            .collect();
        assert_eq!(states, [State::Deny, State::Ask, State::Ask]);
    }

    /// A launch record's ROM opens, and no other, with no lookup for the other.
    #[test]
    fn a_launch_record_opens_only_its_rom() {
        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        let set = t.open(&apps[0], &entry(2)).expect("its rom");
        assert_eq!(
            member_names(&set),
            ["disc 0.bin", "disc 1.bin", "disc 2.bin"]
        );
        assert_eq!(t.gd.calls(), 1);
        drop(set);
        assert_eq!(t.open(&apps[0], &entry(1)).err(), Some(Status::NotAllowed));
        assert_eq!(t.gd.calls(), 1, "no grant at all: no GameData1 call");
        assert_eq!(t.list(&apps[0], "held").expect("held").len(), 1);
        assert!(
            t.notices().is_empty(),
            "bound at its first call: nobody to tell"
        );
    }

    /// ADR-048 A15.4 (RUY-1455): a record that comes after the instance's first call binds at once
    /// and every identified connection of that instance, and none other, is told `HeldChanged`;
    /// the instance then lists and opens its ROM. Another instance of the same app, started by
    /// the console or not, holds nothing and hears nothing.
    #[test]
    fn a_late_launch_record_binds_and_tells_its_instance_only() {
        let (t, apps) = setup_before_records(&[(1, APP, "1"), (1, APP, "1"), (1, APP, "2")]);
        for a in &apps {
            assert_eq!(t.list(a, "held").expect("held").len(), 0);
        }
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        let mut names = vec![apps[0].name.clone(), apps[1].name.clone()];
        names.sort();
        assert_eq!(t.notices(), [Notice::HeldChanged { names }]);
        assert_eq!(t.list(&apps[0], "held").expect("held").len(), 1);
        assert_eq!(t.list(&apps[1], "held").expect("held").len(), 1);
        assert!(t.list(&apps[2], "held").expect("held").is_empty());
        assert_eq!(t.open(&apps[2], &entry(2)).err(), Some(Status::NotAllowed));
        drop(t.open(&apps[0], &entry(2)).expect("its rom"));
        // A launch without a ROM, and a refused second record, tell nobody.
        assert_eq!(t.launch(APP, "2", ""), Status::Ok);
        assert_eq!(t.launch(APP, "1", &entry(3)), Status::InvalidArgument);
        assert!(t.notices().is_empty());
        assert!(t.open(&apps[0], &entry(3)).is_err(), "no swap of the ROM");
    }

    /// ADR-048 A15 amendment e (RUY-1630): `EndLaunch` takes the launch ROM from the instance,
    /// and its connections hear `HeldChanged` (the held set shrank); a second one, or one for the
    /// same scope name in another profile, answers ok and changes nothing of p1's.
    #[test]
    fn the_launch_end_takes_the_rom_and_tells_its_instance() {
        let (t, apps) = setup_before_records(&[(1, APP, "1"), (2, APP, "1")]);
        let scope = crate::door::tests::scope_of(APP, "1");
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        t.notices();
        assert_eq!(t.list(&apps[0], "held").expect("held").len(), 1);
        assert_eq!(end_launch(&mut t.door(), "p2", &scope), Status::Ok);
        assert!(t.notices().is_empty(), "p2's end of that scope name");
        assert_eq!(t.list(&apps[0], "held").expect("held").len(), 1);
        assert_eq!(end_launch(&mut t.door(), "p1", &scope), Status::Ok);
        assert_eq!(
            t.notices(),
            [Notice::HeldChanged {
                names: vec![apps[0].name.clone()]
            }]
        );
        assert!(t.list(&apps[0], "held").expect("held").is_empty());
        assert_eq!(t.open(&apps[0], &entry(2)).err(), Some(Status::NotAllowed));
        assert_eq!(end_launch(&mut t.door(), "p1", &scope), Status::Ok);
        assert!(t.notices().is_empty(), "twice: nothing more");
        // RUY-1640: the ended launch's scope takes no record again (a grant that landed late).
        assert_eq!(t.launch(APP, "1", &entry(3)), Status::InvalidArgument);
        assert!(t.list(&apps[0], "held").expect("held").is_empty());
        assert!(t.notices().is_empty());
    }

    // ---- ADR-048 A24: a card waits for the launch record (RUY-1994) ----

    /// Every end of a wait in one place: what the app and the shell hear.
    fn waits(t: &T, what: &str) {
        assert_eq!(t.notices(), [], "{what}: nobody hears of a waiting request");
        assert_eq!(t.listed(), 0, "{what}: a restarted shell does not read it");
    }

    fn ms(n: u64) -> Duration {
        Duration::from_millis(n)
    }

    /// The race of RUY-1987: the port asks by hash before its record came. The record with a ROM of
    /// that hash answers it `ok` with that ROM alone, after one lookup; no card is ever asked for and
    /// nothing is stored.
    #[test]
    fn a_waiting_hash_gets_its_launch_rom_with_no_card_and_nothing_stored() {
        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        let shas = [sha1(1), sha1(2)];
        let opened = t.request(&apps[0], "hash", &hash("snes", &shas));
        assert_eq!((opened.status, opened.lookup), (Status::Ok, None));
        waits(&t, "before the record");
        assert_eq!(t.gd.calls(), 0);
        let (status, lookup) = t.grant(APP, "1", &entry(2));
        assert_eq!(status, Status::Ok);
        let held = vec![apps[0].name.clone()];
        assert_eq!(
            t.notices(),
            [Notice::HeldChanged {
                names: held.clone()
            }]
        );
        assert_eq!(t.gd.calls(), 0, "the lookup runs after GrantLaunch's reply");
        t.look_up(lookup.expect("the record's ROM is looked up"));
        assert_eq!(
            t.notices(),
            [Notice::Response {
                names: held,
                request: opened.request,
                status: Status::Ok,
                roms: vec![entry(2)],
            }]
        );
        assert_eq!(t.gd.calls(), 1);
        assert_eq!(
            *t.gd.filters.lock().expect("fake"),
            [Filter {
                system: Some("snes".into()),
                sha1s: Some(shas.to_vec()),
                ids: Some(vec![entry(2)]),
            }]
        );
        for key in [rom_key(&sha1(1)), rom_key(&sha1(2)), system_key("snes")] {
            assert_eq!(t.state("p1", APP, &key), State::Ask, "{key}");
        }
        assert_eq!(
            t.open(&apps[0], &entry(1)).err(),
            Some(Status::NotAllowed),
            "the other hash it named is not granted"
        );
        assert_eq!(next_deadline(&mut t.door()), None);
        // The same record again (a re-grant) looks nothing up.
        assert_eq!(t.grant(APP, "1", &entry(2)), (Status::Ok, None));
    }

    /// A record without a ROM (the port's own page), a refused one, and a ROM the request does not
    /// ask for each put the card up at once, long before the deadline.
    #[test]
    fn a_record_that_does_not_answer_the_request_is_a_card_at_once() {
        for (what, rom, status) in [
            ("no ROM", String::new(), Status::Ok),
            (
                "a refused record",
                "no-id".to_owned(),
                Status::InvalidArgument,
            ),
            ("another hash", entry(1), Status::Ok),
            ("another system", entry(3), Status::Ok),
            ("an entry that has gone", entry(9), Status::Ok),
        ] {
            let (t, apps) = setup_before_records(&[(1, APP, "1")]);
            let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
            waits(&t, what);
            assert_eq!(t.launch(APP, "1", &rom), status, "{what}");
            let notices = t.notices();
            assert!(requested(&notices), "{what}: {notices:?}");
            assert_eq!(t.listed(), 1, "{what}");
            assert_eq!(
                next_deadline(&mut t.door()),
                Some(t.now + REQUEST_FOR),
                "{what}: its 600 s run from the request"
            );
            assert_eq!(t.answer(&opened.request, "once", &[entry(2)]), Status::Ok);
            assert_eq!(response(&t.notices()).1, [entry(2)], "{what}");
        }
    }

    /// Without a record the card comes at 8 s after the instance's first call and not before; a
    /// request after that asks at once.
    #[test]
    fn without_a_record_the_card_comes_at_the_deadline() {
        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        // The first call starts the time, not the request.
        t.list(&apps[0], "held").expect("held");
        let opened = t.request_at(&apps[0], "hash", &hash("snes", &[sha1(2)]), t.at(3));
        let due = next_deadline(&mut t.door()).expect("it waits");
        assert_eq!(due, t.at(8));
        t.expire(due - ms(1));
        waits(&t, "1 ms before");
        t.expire(due);
        assert!(requested(&t.notices()), "the card");
        assert_eq!(next_deadline(&mut t.door()), Some(t.at(3) + REQUEST_FOR));
        // A record that comes now answers nothing: the player has the card.
        assert_eq!(t.grant(APP, "1", &entry(2)).1, None);
        assert!(!requested(&t.notices()));
        assert_eq!(t.answer(&opened.request, "cancel", &[]), Status::Ok);

        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        t.list(&apps[0], "held").expect("held");
        t.request_at(&apps[0], "hash", &hash("snes", &[sha1(2)]), t.at(8));
        assert!(requested(&t.notices()), "at the deadline: no wait");
    }

    /// The 8 s are for the record, not for its ROM (A32.8): a `hash` and a `pick` whose record
    /// came wait past them for that ROM's lookup, and get the started copy from its late answer.
    #[test]
    fn the_deadline_ends_no_launch_roms_lookup() {
        for args in [
            ("hash", hash("snes", &[sha1(2)])),
            ("pick", pick("snes", true)),
        ] {
            let (scope, args) = args;
            let (t, apps) = setup_before_records(&[(1, APP, "1")]);
            t.request(&apps[0], scope, &args);
            let lookup = t.grant(APP, "1", &entry(2)).1.expect("looks up");
            t.notices();
            t.expire(t.at(8));
            waits(&t, scope);
            assert_eq!(next_deadline(&mut t.door()), Some(t.at(0) + REQUEST_FOR));
            t.look_up(lookup);
            answered_with(&t, &apps[0], &[entry(2)], scope);
        }
    }

    /// The instance's end and the app's cancel still close a request whose lookup runs past the
    /// 8 s, and a no stored meanwhile wins over the answer (A4).
    #[test]
    fn a_lookup_past_the_deadline_is_closed_and_refused_as_before() {
        for end in ["cancel", "EndLaunch", "deny"] {
            let (t, apps) = setup_before_records(&[(1, APP, "1")]);
            let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
            let lookup = t.grant(APP, "1", &entry(2)).1.expect("looks up");
            t.notices();
            t.expire(t.at(8));
            let scope = crate::door::tests::scope_of(APP, "1");
            match end {
                "cancel" => {
                    let caller = apps[0].caller();
                    let status = cancel_access(&mut t.door(), &caller, &opened.request, t.at(9));
                    assert_eq!(status, Status::Ok);
                }
                "EndLaunch" => assert_eq!(end_launch(&mut t.door(), "p1", &scope), Status::Ok),
                _ => t.set("p1", APP, &rom_key(&sha1(2)), false),
            }
            // The answer that arrives after the end grants nothing and asks nothing.
            t.look_up(lookup);
            let notices = t.notices();
            assert_eq!(response(&notices).0, Status::Cancelled, "{end}");
            assert!(!requested(&notices), "{end}");
            assert_eq!(next_deadline(&mut t.door()), None, "{end}");
        }
    }

    /// A lookup that failed is the card, not `failed`.
    #[test]
    fn a_failed_launch_lookup_is_the_card() {
        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
        *t.gd.fail.lock().expect("fake") = Some(GameDataStatus::Failed);
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        assert!(requested(&t.notices()));
    }

    /// Security: the door checks the answer of the launch ROM's lookup itself. A GameData1 that lists
    /// more than the filter asks for (another entry the request names, or the launch
    /// ROM of another system than the request's) gives the app nothing: the card.
    #[test]
    fn a_launch_lookup_that_lists_another_entry_is_the_card() {
        for (launched, listed) in [(2, 1), (3, 3)] {
            let (t, apps) = setup_before_records(&[(1, APP, "1")]);
            t.request(&apps[0], "hash", &hash("snes", &[sha1(1), sha1(2)]));
            let (_, lookup) = t.grant(APP, "1", &entry(launched));
            let only = Filter {
                ids: Some(vec![entry(listed)]),
                ..Filter::default()
            };
            let found = block_on(t.gd.list_entries(&only, 0, MAX_PAGE));
            assert_eq!(found.as_ref().map(Vec::len), Ok(1));
            lookup_done(&mut t.door(), &lookup.expect("a lookup"), found);
            assert!(
                requested(&t.notices()),
                "launched {launched}, listed {listed}"
            );
        }
    }

    /// A `pick` gets the launch ROM when it is of its system, else the picker.
    #[test]
    fn a_waiting_pick_gets_a_launch_rom_of_its_system_only() {
        for several in [false, true] {
            let (t, apps) = setup_before_records(&[(1, APP, "1"), (1, OTHER, "2")]);
            t.request(&apps[0], "pick", &pick("snes", several));
            t.request(&apps[1], "pick", &pick("snes", several));
            waits(&t, "both");
            assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
            let notices = t.notices();
            assert!(!requested(&notices));
            assert_eq!(
                response(&notices),
                (Status::Ok, vec![entry(2)], vec![apps[0].name.clone()])
            );
            assert_eq!(t.launch(OTHER, "2", &entry(3)), Status::Ok);
            assert!(requested(&t.notices()), "a nes ROM is no answer for snes");
        }
    }

    /// `system` and `all` ask at once: a launch ROM never stands in for a library key.
    #[test]
    fn the_library_scopes_never_wait() {
        for (scope, args) in [("system", sys("snes")), ("all", Args::new())] {
            let (t, apps) = setup_before_records(&[(1, APP, "1")]);
            t.request(&apps[0], scope, &args);
            assert!(requested(&t.notices()), "{scope}");
            assert_eq!(t.grant(APP, "1", &entry(2)).1, None, "{scope}");
        }
    }

    /// A stored allow whose lookup finds nothing would be the card too: it waits as well, and a
    /// stored no never waits.
    #[test]
    fn a_lookup_without_a_match_waits_and_a_stored_no_does_not() {
        let (t, apps) = setup_before_records(&[(1, APP, "1"), (1, OTHER, "2")]);
        t.set("p1", APP, "roms.snes", true);
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(99)]));
        t.look_up(opened.lookup.expect("a stored allow looks up"));
        waits(&t, "no match");
        assert_eq!(next_deadline(&mut t.door()), Some(t.at(8)));
        assert_eq!(t.launch(APP, "1", ""), Status::Ok);
        assert!(requested(&t.notices()));
        t.set("p1", OTHER, &rom_key(&sha1(2)), false);
        t.request(&apps[1], "hash", &hash("snes", &[sha1(2)]));
        assert_eq!(response(&t.notices()).0, Status::Cancelled);
    }

    /// A no stored while the request waited wins over the launch ROM and over the card.
    #[test]
    fn a_no_stored_during_the_wait_wins() {
        for rom in [entry(2), String::new()] {
            let (t, apps) = setup_before_records(&[(1, APP, "1")]);
            t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
            t.set("p1", APP, &rom_key(&sha1(2)), false);
            assert_eq!(t.launch(APP, "1", &rom), Status::Ok);
            let notices = t.notices();
            assert!(!requested(&notices), "{rom:?}");
            assert_eq!(response(&notices).0, Status::Cancelled, "{rom:?}");
        }
    }

    /// The record first: `ListRoms("held")` has the ROM, a `pick` asks the player as before, and a
    /// `hash` that names it is answered with it, no card (A32.3; a card before that).
    #[test]
    fn a_record_before_the_first_call_answers_a_hash_and_no_pick() {
        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        assert_eq!(t.list(&apps[0], "held").expect("held").len(), 1);
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
        t.look_up(opened.lookup.expect("the record's ROM is looked up"));
        answered_with(&t, &apps[0], &[entry(2)], "hash");
        t.request(&apps[0], "pick", &pick("snes", false));
        assert!(requested(&t.notices()));
    }

    /// A waiting request is the instance's one open request, and every end of the launch, the
    /// instance or its profile ends it `cancelled`. The shell, which never saw it, hears nothing; and
    /// no record is waited for after the launch's end.
    #[test]
    fn a_waiting_request_is_busy_and_ends_with_its_launch() {
        let scope = crate::door::tests::scope_of(APP, "1");
        type End<'a> = &'a dyn Fn(&mut Platform, Instant);
        let ends: [(&str, End); 4] = [
            ("EndLaunch", &|door, _| {
                assert_eq!(end_launch(door, "p1", &scope), Status::Ok);
            }),
            ("ended", &|door, now| {
                crate::lifecycle::notify(door, "p1", &scope, "ended", 0, now).expect("ended");
            }),
            ("a switch", &|door, now| {
                door.follow_profiles(known(&["p1", "p2"]), "p2", now);
            }),
            ("the profile's end", &|door, now| {
                door.follow_profiles(known(&["p2"]), "p2", now);
            }),
        ];
        for looking_up in [false, true] {
            for (what, end) in &ends {
                let (t, apps) = setup_before_records(&[(1, APP, "1")]);
                t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
                assert_eq!(
                    t.request(&apps[0], "pick", &pick("snes", false)).status,
                    Status::Busy,
                    "{what}"
                );
                let lookup = looking_up.then(|| t.grant(APP, "1", &entry(2)).1.expect("looks up"));
                t.notices();
                end(&mut t.door(), t.now);
                let notices = t.notices();
                assert_eq!(response(&notices).0, Status::Cancelled, "{what}");
                assert!(closed(&notices).is_empty(), "{what}: {notices:?}");
                assert_eq!(next_deadline(&mut t.door()), None, "{what}");
                if let Some(lookup) = lookup {
                    t.look_up(lookup);
                    assert_eq!(t.notices(), [], "{what}: its lookup answers nothing");
                }
            }
        }
        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        t.list(&apps[0], "held").expect("held");
        assert_eq!(end_launch(&mut t.door(), "p1", &scope), Status::Ok);
        t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
        assert!(requested(&t.notices()), "no record can come any more");
    }

    /// Security: asking early, again and again, or from another connection or process of the same
    /// scope buys no more time: the deadline stays 8 s after the instance's first call.
    #[test]
    fn asking_again_or_from_a_second_process_waits_no_longer() {
        let (t, apps) = setup_before_records(&[(1, APP, "1"), (1, APP, "1"), (1, APP, "2")]);
        for (i, a) in [&apps[0], &apps[0], &apps[1], &apps[0]]
            .into_iter()
            .enumerate()
        {
            let at = t.at(2 * i as u64);
            let opened = t.request_at(a, "hash", &hash("snes", &[sha1(2)]), at);
            assert_eq!(next_deadline(&mut t.door()), Some(t.at(8)), "round {i}");
            assert_eq!(
                cancel_access(&mut t.door(), &a.caller(), &opened.request, at),
                Status::Ok
            );
            t.notices();
            // Its connection leaves the bus and comes back as a new one.
            t.door().name_gone(&a.name, at);
        }
        t.request_at(&apps[1], "pick", &pick("snes", false), t.at(8));
        assert!(requested(&t.notices()), "at 8 s every process asks at once");
        t.request_at(&apps[2], "pick", &pick("snes", false), t.at(8));
        assert_eq!(
            next_deadline(&mut t.door()),
            Some(t.at(16)),
            "another instance has its own time"
        );
    }

    /// Security: the wait neither counts nor hides a refusal. The app's own cancels while waiting
    /// count nothing, the player's no after a wait counts, and an instance refused three times gets
    /// `cancelled` at once, record or not.
    #[test]
    fn the_wait_counts_no_refusal_and_misses_none() {
        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        let a = &apps[0];
        for i in 0..4u64 {
            let opened = t.request_at(a, "pick", &pick("snes", false), t.at(i));
            waits(&t, "still asked after its own cancels");
            assert_eq!(
                cancel_access(&mut t.door(), &a.caller(), &opened.request, t.at(i)),
                Status::Ok
            );
            assert_eq!(response(&t.notices()).0, Status::Cancelled);
        }
        for i in 4..7u64 {
            // One refused after a wait, two asked at once.
            let (scope, args) = if i == 4 {
                ("pick", pick("snes", false))
            } else {
                ("system", sys("snes"))
            };
            let opened = t.request_at(a, scope, &args, t.at(i));
            if i == 4 {
                t.expire(t.at(8));
            }
            assert!(requested(&t.notices()), "{i}");
            assert_eq!(t.answer(&opened.request, "cancel", &[]), Status::Ok);
            t.notices();
        }
        t.request_at(a, "pick", &pick("snes", false), t.at(7));
        assert_eq!(response(&t.notices()).0, Status::Cancelled);
    }

    /// Security: another instance's record, of the same app or in another profile, answers nothing.
    #[test]
    fn another_instances_record_answers_nothing() {
        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
        assert_eq!(t.grant(APP, "2", &entry(2)), (Status::Ok, None));
        let scope = crate::door::tests::scope_of(APP, "1");
        assert_eq!(
            grant_launch(&mut t.door(), "p2", APP, &scope, &entry(2)),
            (Status::Ok, None)
        );
        waits(&t, "another instance's record");
        assert_eq!(t.open(&apps[0], &entry(2)).err(), Some(Status::NotAllowed));
    }

    // ---- ADR-048 A32: a hash is answered with the ROM the player started (RUY-2110) ----

    /// The ways the stored keys can allow both dumps, entries 1 and 2, of a port that accepts either.
    fn both_allowed() -> [(&'static str, Vec<String>); 3] {
        [
            (
                "each one's own key",
                vec![rom_key(&sha1(1)), rom_key(&sha1(2))],
            ),
            ("the system's key", vec![system_key("snes")]),
            ("the key of all", vec![ALL_KEY.to_owned()]),
        ]
    }

    fn both_dumps() -> Args {
        hash("snes", &[sha1(1), sha1(2)])
    }

    /// An instance of a port that accepts both dumps, each allowed by its own key, before its
    /// launch record came.
    fn port_with_both() -> (T, App) {
        let (t, mut apps) = setup_before_records(&[(1, APP, "1")]);
        for n in [1, 2] {
            t.set("p1", APP, &rom_key(&sha1(n)), true);
        }
        (t, apps.remove(0))
    }

    /// The request ended `ok` with `ids` and the shell heard nothing; the instance holds them, and
    /// nothing else.
    fn answered_with(t: &T, a: &App, ids: &[String], what: &str) {
        let notices = t.notices();
        assert!(!requested(&notices), "{what}: no card: {notices:?}");
        assert_eq!(
            response(&notices),
            (Status::Ok, ids.to_vec(), vec![a.name.clone()]),
            "{what}"
        );
        assert_eq!(t.held(a), ids, "{what}: held");
    }

    /// The bug of RUY-2110: a port accepts two dumps, both allowed, and the player starts the second
    /// one's tile. The port asks before its record came; the answer is that dump alone, and it
    /// holds nothing else.
    #[test]
    fn an_allowed_hash_that_asked_early_gets_the_started_copy_only() {
        for (what, keys) in both_allowed() {
            let (t, apps) = setup_before_records(&[(1, APP, "1")]);
            for key in &keys {
                t.set("p1", APP, key, true);
            }
            let opened = t.request(&apps[0], "hash", &both_dumps());
            waits(&t, what);
            t.look_up(opened.lookup.expect("a stored allow looks up"));
            waits(&t, what);
            assert_eq!(t.held(&apps[0]), Vec::<String>::new(), "{what}: held early");
            assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
            answered_with(&t, &apps[0], &[entry(2)], what);
        }
    }

    /// One "Always" is enough when two entries have the same primary hash: the started one is the
    /// answer, asked before the record or after it.
    #[test]
    fn of_two_entries_with_one_hash_the_started_one_is_the_answer() {
        for early in [true, false] {
            let (t, a) = port_with_both();
            t.gd.add(5, "snes", 1);
            for e in t.gd.entries.lock().expect("fake").iter_mut() {
                if e.id == entry(5) {
                    e.sha1 = sha1(1);
                }
            }
            let asks = || {
                let opened = t.request(&a, "hash", &hash("snes", &[sha1(1)]));
                t.look_up(opened.lookup.expect("looks up"));
            };
            if early {
                asks();
            }
            assert_eq!(t.launch(APP, "1", &entry(5)), Status::Ok);
            if !early {
                t.notices();
                asks();
            }
            answered_with(&t, &a, &[entry(5)], &format!("early {early}"));
        }
    }

    /// The same for a `hash` made after the record, at once or long after it, with a stored allow and
    /// with an unset key: one lookup, no card.
    #[test]
    fn a_hash_after_the_record_gets_the_started_copy_only() {
        let unset = ("unset", Vec::new());
        for (what, keys) in both_allowed().into_iter().chain([unset]) {
            for secs in [0, 30] {
                let (t, apps) = setup_before_records(&[(1, APP, "1")]);
                for key in &keys {
                    t.set("p1", APP, key, true);
                }
                assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
                assert_eq!(t.held(&apps[0]), [entry(2)], "{what}: its record's");
                let opened = t.request_at(&apps[0], "hash", &both_dumps(), t.at(secs));
                waits(&t, what);
                t.look_up(opened.lookup.expect("the record's ROM is looked up"));
                answered_with(&t, &apps[0], &[entry(2)], what);
                assert_eq!(t.gd.calls(), 1, "{what}");
            }
        }
    }

    /// Every end of the wait that is not the started ROM goes on by the stored keys: an allow gives
    /// all the matches it covers with no card, asked before the record or after it.
    #[test]
    fn without_a_started_copy_an_allow_gives_all_its_matches() {
        let both = [entry(1), entry(2)];
        for (what, rom) in [
            ("no ROM", String::new()),
            ("another system", entry(3)),
            ("an entry that has gone", entry(9)),
        ] {
            for early in [true, false] {
                let (t, a) = port_with_both();
                let asks = || {
                    let opened = t.request(&a, "hash", &both_dumps());
                    t.look_up(opened.lookup.expect("looks up"));
                };
                if early {
                    asks();
                    waits(&t, what);
                }
                assert_eq!(t.launch(APP, "1", &rom), Status::Ok, "{what}");
                if !early {
                    t.notices();
                    asks();
                }
                let notices = t.notices();
                assert!(!requested(&notices), "{what}, early {early}: no card");
                assert_eq!(response(&notices).1, both, "{what}, early {early}");
                assert!(both.iter().all(|id| t.held(&a).contains(id)), "{what}");
            }
        }
        // A refused record, and none at all until the deadline.
        for refused in [true, false] {
            let (t, a) = port_with_both();
            let opened = t.request(&a, "hash", &both_dumps());
            t.look_up(opened.lookup.expect("looks up"));
            if refused {
                assert_eq!(t.launch(APP, "1", "no-id"), Status::InvalidArgument);
            } else {
                t.expire(t.at(8) - ms(1));
                waits(&t, "1 ms before the deadline");
                t.expire(t.at(8));
            }
            answered_with(&t, &a, &both, &format!("refused {refused}"));
            assert_eq!(
                t.gd.calls(),
                1,
                "the matches kept from the request's lookup"
            );
        }
    }

    /// A launch ROM's lookup is waited for past the 8 s, asked before the record or after it, with a
    /// stored allow or without: nothing at the deadline; its answer gives exactly the started copy,
    /// its failure goes on by the keys.
    #[test]
    fn a_hanging_launch_lookup_is_waited_for_past_the_deadline() {
        for early in [true, false] {
            for allowed in [true, false] {
                for fails in [true, false] {
                    let what = format!("early {early}, allowed {allowed}, fails {fails}");
                    let (t, apps) = setup_before_records(&[(1, APP, "1")]);
                    if allowed {
                        t.set("p1", APP, "roms.snes", true);
                    }
                    let hanging = if early {
                        let opened = t.request(&apps[0], "hash", &both_dumps());
                        assert_eq!(opened.lookup.is_some(), allowed, "{what}");
                        if let Some(lookup) = opened.lookup {
                            t.look_up(lookup);
                        }
                        t.grant(APP, "1", &entry(2)).1
                    } else {
                        t.list(&apps[0], "held").expect("held");
                        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
                        t.request_at(&apps[0], "hash", &both_dumps(), t.at(3))
                            .lookup
                    };
                    let hanging = hanging.expect("the launch ROM's lookup");
                    t.notices();
                    t.expire(t.at(8));
                    waits(&t, &what);
                    if fails {
                        let failed = Err(GameDataStatus::Failed);
                        // Bound first: the door's guard must be gone before the next lookup.
                        let next = lookup_done::<()>(&mut t.door(), &hanging, failed);
                        if let Some(next) = next {
                            t.look_up(next);
                        }
                        if allowed {
                            answered_with(&t, &apps[0], &[entry(1), entry(2)], &what);
                        } else {
                            assert!(requested(&t.notices()), "{what}");
                        }
                    } else {
                        t.look_up(hanging);
                        answered_with(&t, &apps[0], &[entry(2)], &what);
                    }
                }
            }
        }
    }

    /// A failed lookup of the launch ROM goes on by the stored keys, never `failed` by itself. A failed
    /// lookup of the matches leaves the started ROM the answer; without one it is tried again.
    #[test]
    fn a_failed_lookup_while_waiting_goes_on() {
        let fail = |t: &T, status| *t.gd.fail.lock().expect("fake") = status;
        // The launch ROM's lookup fails, the matches are there.
        let (t, a) = port_with_both();
        let opened = t.request(&a, "hash", &both_dumps());
        t.look_up(opened.lookup.expect("looks up"));
        fail(&t, Some(GameDataStatus::Failed));
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        answered_with(&t, &a, &[entry(1), entry(2)], "the launch ROM's");
        // The matches' lookup fails.
        for (rom, back, want) in [
            (entry(2), true, Some(vec![entry(2)])),
            (String::new(), true, Some(vec![entry(1), entry(2)])),
            (String::new(), false, None),
        ] {
            let (t, a) = port_with_both();
            let opened = t.request(&a, "hash", &both_dumps());
            fail(&t, Some(GameDataStatus::Failed));
            t.look_up(opened.lookup.expect("looks up"));
            waits(&t, "a failed lookup of the matches");
            if back {
                fail(&t, None);
            }
            assert_eq!(t.launch(APP, "1", &rom), Status::Ok);
            match want {
                Some(ids) => answered_with(&t, &a, &ids, "the matches'"),
                None => assert_eq!(response(&t.notices()).0, Status::Failed),
            }
        }
    }

    /// The record, or the deadline, while the matches' lookup still runs: the started ROM is the
    /// answer whatever that lookup finds; without one the request ends when it does.
    #[test]
    fn the_wait_can_end_before_the_matches_are_known() {
        for (rom, want) in [
            (Some(entry(2)), vec![entry(2)]),
            (Some(String::new()), vec![entry(1), entry(2)]),
            (None, vec![entry(1), entry(2)]),
        ] {
            let what = format!("{rom:?}");
            let (t, a) = port_with_both();
            let matches = t.request(&a, "hash", &both_dumps()).lookup;
            let matches = matches.expect("looks up");
            let started = rom.as_deref().is_some_and(|rom| !rom.is_empty());
            match &rom {
                Some(rom) => assert_eq!(t.launch(APP, "1", rom), Status::Ok),
                None => t.expire(t.at(8)),
            }
            if started {
                answered_with(&t, &a, &want, &what);
                t.look_up(matches);
                assert_eq!((t.notices(), t.held(&a)), (vec![], want), "{what}");
            } else {
                waits(&t, &what);
                assert_eq!(t.gd.calls(), 0, "{what}: no second lookup beside it");
                t.look_up(matches);
                answered_with(&t, &a, &want, &what);
            }
        }
    }

    /// The keys are read again when the wait ends, by the record or the deadline: a no stored meanwhile
    /// wins, an allow cleared meanwhile gives nothing and with none left it is the card, one stored
    /// meanwhile gives its matches.
    #[test]
    fn the_keys_of_the_waits_end_decide() {
        for at_deadline in [true, false] {
            let end = |t: &T| {
                if at_deadline {
                    t.expire(t.at(8));
                } else {
                    assert_eq!(t.launch(APP, "1", ""), Status::Ok);
                }
            };
            let clear = |t: &T, n| {
                let key = rom_key(&sha1(n));
                let cleared = t.door().clear_permission("p1", APP, &key, Manager::Shell);
                assert_eq!(cleared, Status::Ok);
            };
            let asked = || {
                let (t, a) = port_with_both();
                let opened = t.request(&a, "hash", &both_dumps());
                t.look_up(opened.lookup.expect("looks up"));
                (t, a)
            };
            let what = format!("at the deadline: {at_deadline}");

            // A no for one: the other's allow still answers (A39). A no for both, or for one with the
            // other's allow gone, does not ask.
            let (t, a) = asked();
            t.set("p1", APP, &rom_key(&sha1(2)), false);
            end(&t);
            answered_with(&t, &a, &[entry(1)], &what);

            let (t, a) = asked();
            t.set("p1", APP, &rom_key(&sha1(2)), false);
            clear(&t, 1);
            end(&t);
            let notices = t.notices();
            assert!(!requested(&notices), "{what}");
            assert_eq!(response(&notices).0, Status::Cancelled, "{what}");
            assert!(t.held(&a).is_empty(), "{what}");

            // One of the two cleared: the other's allow still answers, without the cleared one (A39).
            let (t, a) = asked();
            clear(&t, 2);
            end(&t);
            answered_with(&t, &a, &[entry(1)], &what);

            let (t, a) = asked();
            clear(&t, 1);
            clear(&t, 2);
            end(&t);
            assert!(requested(&t.notices()), "{what}: cleared is the card");
            assert!(t.held(&a).is_empty(), "{what}");

            let (t, apps) = setup_before_records(&[(1, APP, "1")]);
            assert_eq!(t.request(&apps[0], "hash", &both_dumps()).lookup, None);
            t.set("p1", APP, "roms.snes", true);
            end(&t);
            answered_with(&t, &apps[0], &[entry(1), entry(2)], &what);
        }
        // A no stored while the lookup of a launch ROM that is there already runs.
        let (t, a) = port_with_both();
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        let opened = t.request(&a, "hash", &both_dumps());
        t.set("p1", APP, &rom_key(&sha1(2)), false);
        t.look_up(opened.lookup.expect("looks up"));
        assert_eq!(response(&t.notices()).0, Status::Cancelled);
    }

    /// An allowed request that waits is as unseen as an unset one: the instance holds nothing, another
    /// request of it is `busy`, and its own cancel or the launch's end closes it, whatever its
    /// lookups say after that. The same while a launch ROM that is there already is looked up.
    #[test]
    fn an_allowed_request_that_waits_is_busy_and_closed_as_any() {
        for recorded in [false, true] {
            for by_cancel in [true, false] {
                let what = format!("recorded {recorded}, by cancel {by_cancel}");
                let (t, a) = port_with_both();
                if recorded {
                    assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
                }
                // Past the 8 s the launch ROM's lookup has no deadline of the door's own.
                let at = t.at(if recorded { 30 } else { 0 });
                t.list(&a, "held").expect("held");
                let opened = t.request_at(&a, "hash", &both_dumps(), at);
                waits(&t, &what);
                let second = t.request_at(&a, "hash", &both_dumps(), at);
                assert_eq!(second.status, Status::Busy, "{what}");
                if by_cancel {
                    let status = cancel_access(&mut t.door(), &a.caller(), &opened.request, at);
                    assert_eq!(status, Status::Ok, "{what}");
                } else {
                    let scope = crate::door::tests::scope_of(APP, "1");
                    assert_eq!(end_launch(&mut t.door(), "p1", &scope), Status::Ok);
                }
                let notices = t.notices();
                assert_eq!(response(&notices).0, Status::Cancelled, "{what}");
                assert!(closed(&notices).is_empty(), "{what}: the shell saw none");
                t.look_up(opened.lookup.expect("looks up"));
                assert_eq!(t.notices(), [], "{what}");
                let held = if recorded && by_cancel {
                    vec![entry(2)]
                } else {
                    vec![]
                };
                assert_eq!(t.held(&a), held, "{what}");
            }
        }
    }

    /// Security: a stored allow buys no more time either: asked again, or from another process of the
    /// instance, the wait ends 8 s after the instance's first call.
    #[test]
    fn an_allowed_hash_asked_again_waits_no_longer() {
        let (t, apps) = setup_before_records(&[(1, APP, "1"), (1, APP, "1")]);
        t.set("p1", APP, "roms.snes", true);
        for (i, a) in [&apps[0], &apps[1], &apps[0]].into_iter().enumerate() {
            let at = t.at(2 * i as u64);
            let opened = t.request_at(a, "hash", &both_dumps(), at);
            t.look_up(opened.lookup.expect("looks up"));
            waits(&t, "still in the 8 s");
            assert_eq!(next_deadline(&mut t.door()), Some(t.at(8)), "round {i}");
            let status = cancel_access(&mut t.door(), &a.caller(), &opened.request, at);
            assert_eq!(status, Status::Ok);
            t.notices();
        }
        let opened = t.request_at(&apps[1], "hash", &both_dumps(), t.at(8));
        t.look_up(opened.lookup.expect("looks up"));
        assert_eq!(response(&t.notices()).1, [entry(1), entry(2)]);
    }

    /// A32.5: with a stored library allow and a started ROM, `system` and `all` answer at once as
    /// before, and a `pick` after the record opens the picker.
    #[test]
    fn a_started_copy_changes_nothing_for_the_other_scopes() {
        for (scope, args) in [("system", sys("snes")), ("all", Args::new())] {
            let (t, apps) = setup_before_records(&[(1, APP, "1")]);
            t.set("p1", APP, ALL_KEY, true);
            assert_eq!(t.request(&apps[0], scope, &args).lookup, None);
            assert_eq!(response(&t.notices()).0, Status::Ok, "{scope}: no wait");
        }
        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        t.set("p1", APP, ALL_KEY, true);
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        t.request(&apps[0], "pick", &pick("snes", false));
        assert!(requested(&t.notices()), "the picker");
    }

    /// A32.7: a record that comes after the 8 s takes no answer back; it is one line in the log, with
    /// the scope and no id. One that comes while the matches are still looked up is in time.
    #[test]
    fn a_record_after_the_answer_is_one_line_in_the_log() {
        let scope = crate::door::tests::scope_of(APP, "1");
        let (t, a) = port_with_both();
        let opened = t.request(&a, "hash", &both_dumps());
        t.look_up(opened.lookup.expect("looks up"));
        assert_eq!(late_record(&mut t.door(), "p1", &scope), None);
        t.expire(t.at(8));
        assert_eq!(response(&t.notices()).1, [entry(1), entry(2)]);
        assert_eq!(t.grant(APP, "1", &entry(2)), (Status::Ok, None));
        assert_eq!(t.held(&a), [entry(1), entry(2)], "nothing taken back");
        let line = late_record(&mut t.door(), "p1", &scope).expect("a line");
        assert!(line.contains(&scope), "{line}");
        assert!(
            !line.contains(&entry(1)) && !line.contains(&entry(2)),
            "{line}"
        );
        assert_eq!(late_record(&mut t.door(), "p2", &scope), None);
        crate::lifecycle::notify(&mut t.door(), "p1", &scope, "ended", 0, t.now).expect("ended");
        assert_eq!(late_record(&mut t.door(), "p1", &scope), None);

        let (t, a) = port_with_both();
        t.list(&a, "held").expect("held");
        let opened = t.request_at(&a, "hash", &both_dumps(), t.at(9));
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        answered_with(&t, &a, &[entry(2)], "the lookup still ran");
        t.look_up(opened.lookup.expect("looks up"));
        assert_eq!(t.notices(), []);
    }

    // ---- D1a criterion 5: time, the instance's end, nagging ----

    #[test]
    fn a_request_ends_cancelled_after_600_seconds_and_the_shell_is_told() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let opened = t.request(&apps[0], "all", &Args::new());
        t.notices();
        let deadline = next_deadline(&mut t.door()).expect("one open");
        assert_eq!(deadline, t.now + REQUEST_FOR);
        t.expire(deadline - Duration::from_millis(1));
        assert!(t.notices().is_empty(), "not yet");
        t.expire(deadline);
        let notices = t.notices();
        assert_eq!(response(&notices).0, Status::Cancelled);
        assert!(notices.contains(&Notice::Closed {
            request: opened.request.clone(),
            by: EndedBy::Timeout
        }));
        assert_eq!(next_deadline(&mut t.door()), None);
        assert_eq!(
            t.answer(&opened.request, "cancel", &[]),
            Status::InvalidArgument
        );
    }

    /// The instance's end (NotifyLifecycle "ended", through the door's hook) ends its request;
    /// a request outlives the shell: nothing of it follows the shell's names.
    #[test]
    fn the_instances_end_ends_its_request_and_the_shell_can_list_it() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        let one = t.request(&apps[0], "all", &Args::new());
        let two = t.request(&apps[1], "pick", &pick("nes", false));
        t.notices();
        let listed = list_access_requests(&mut t.door()).expect("served");
        assert_eq!(listed.len(), 2, "a restarted shell reads them");
        t.door().name_gone(":1.999", t.now);
        assert_eq!(
            list_access_requests(&mut t.door()).expect("served").len(),
            2
        );
        let scope = ruya_flatpak::scope::instance_scope(APP, "1").expect("valid");
        crate::lifecycle::notify(&mut t.door(), "p1", &scope, "ended", 0, t.now).expect("ended");
        let notices = t.notices();
        assert_eq!(response(&notices).0, Status::Cancelled);
        assert!(notices.contains(&Notice::Closed {
            request: one.request.clone(),
            by: EndedBy::Instance
        }));
        let listed = list_access_requests(&mut t.door()).expect("served");
        assert_eq!(
            listed.iter().map(|p| p.request.clone()).collect::<Vec<_>>(),
            [two.request]
        );
    }

    #[test]
    fn after_three_refusals_every_request_is_cancelled_at_once() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        let a = &apps[0];
        for (i, choice) in ["cancel", "deny", "cancel"].into_iter().enumerate() {
            let opened = t.request_at(a, "pick", &pick("snes", false), t.at(i as u64));
            assert!(requested(&t.notices()));
            assert_eq!(t.answer(&opened.request, choice, &[]), Status::Ok);
            assert_eq!(response(&t.notices()).0, Status::Cancelled);
        }
        let opened = t.request_at(a, "pick", &pick("snes", false), t.at(5));
        assert_eq!(
            opened.status,
            Status::Ok,
            "the request opens: nothing is told apart"
        );
        let notices = t.notices();
        assert!(!requested(&notices), "nobody is asked: {notices:?}");
        assert_eq!(response(&notices).0, Status::Cancelled);
        t.request(&apps[1], "pick", &pick("snes", false));
        assert!(requested(&t.notices()), "another instance is asked");
    }

    /// A timeout is not the player's refusal.
    #[test]
    fn a_timeout_is_no_refusal() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        for i in 0..4u64 {
            let at = t.now + REQUEST_FOR * (i as u32 + 1);
            t.request_at(&apps[0], "pick", &pick("snes", false), at - REQUEST_FOR);
            assert!(requested(&t.notices()), "round {i}");
            t.expire(at);
            t.notices();
        }
    }

    #[test]
    fn an_app_cancels_its_own_request_only() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, OTHER, "2")]);
        let mine = t.request(&apps[0], "pick", &pick("snes", false));
        let theirs = t.request(&apps[1], "pick", &pick("snes", false));
        t.notices();
        let c = |a: &App, r: &str| cancel_access(&mut t.door(), &a.caller(), r, t.now);
        assert_eq!(c(&apps[0], &theirs.request), Status::NotAllowed);
        assert_eq!(
            c(&apps[0], &entry(9)),
            Status::NotAllowed,
            "an unknown id alike"
        );
        assert!(t.notices().is_empty());
        assert_eq!(c(&apps[0], &mine.request), Status::Ok);
        let notices = t.notices();
        assert_eq!(response(&notices).0, Status::Cancelled);
        assert!(notices.contains(&Notice::Closed {
            request: mine.request.clone(),
            by: EndedBy::App
        }));
        assert_eq!(c(&apps[0], &mine.request), Status::NotAllowed, "ended");
        assert_eq!(t.answer(&theirs.request, "cancel", &[]), Status::Ok);
    }

    impl ClosedNotice for Notice {
        fn closing(&self) -> Option<(String, EndedBy)> {
            match self {
                Notice::Closed { request, by } => Some((request.clone(), *by)),
                _ => None,
            }
        }
    }

    /// RUY-1720: each end of a request the shell was shown reaches it once: root's answer as
    /// `AccessClosed` "root" (a card the shell shows closes), the shell's own answer only as its
    /// call's reply (no closing signal it would hear before that reply); a request it was never
    /// shown (a stored allow or no) is not told to it.
    #[test]
    fn the_shell_hears_every_end_it_did_not_give_itself() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let a = &apps[0];
        // Each round asks for another system: a "once" grants its key to the instance.
        let by = |manager: Manager, choice: &str, system: &str| {
            let opened = t.request(a, "system", &sys(system));
            assert!(requested(&t.notices()), "{system}");
            let answered = block_on(answer_access(
                &t.core,
                &t.gd,
                &opened.request,
                choice,
                &[],
                manager,
            ));
            assert_eq!(answered, Status::Ok, "{choice}");
            let notices = t.notices();
            (response(&notices).0, closed(&notices), opened.request)
        };
        let (status, told, _) = by(Manager::Shell, "once", "snes");
        assert_eq!((status, told), (Status::Ok, Vec::new()));
        let (status, told, id) = by(Manager::Root, "once", "nes");
        assert_eq!((status, told), (Status::Ok, vec![(id, EndedBy::Root)]));
        let (status, told, id) = by(Manager::Root, "cancel", "psx");
        assert_eq!(
            (status, told),
            (Status::Cancelled, vec![(id, EndedBy::Root)])
        );
        // Stored: answered at once, never shown, nothing to close.
        t.set("p1", APP, "roms.all", true);
        t.request(a, "all", &Args::new());
        let notices = t.notices();
        assert_eq!(response(&notices).0, Status::Ok);
        assert!(closed(&notices).is_empty(), "{notices:?}");
    }

    /// RUY-1720: a profile that leaves the active seat (a switch, a lock) has its open requests
    /// ended by the door (`cancelled`, the shell told why), so a restarted shell reads none of
    /// them back; and those ends are not the player's refusals: four switches later the app is
    /// still asked.
    #[test]
    fn a_switch_or_a_lock_ends_the_profiles_requests_and_counts_no_refusal() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let a = &apps[0];
        for (i, away) in ["p2", "", "p2", ""].into_iter().enumerate() {
            let opened = t.request_at(a, "pick", &pick("snes", false), t.at(i as u64));
            assert_eq!(opened.status, Status::Ok, "round {i}");
            assert!(requested(&t.notices()), "round {i}: asked");
            t.door().follow_profiles(known(&["p1", "p2"]), away, t.now);
            let notices = t.notices();
            assert_eq!(response(&notices).0, Status::Cancelled, "round {i}");
            assert_eq!(
                closed(&notices),
                [(opened.request.clone(), EndedBy::Profile)]
            );
            assert!(
                list_access_requests(&mut t.door())
                    .expect("served")
                    .is_empty(),
                "round {i}: nothing of the profile that left is read back"
            );
            t.door().follow_profiles(known(&["p1", "p2"]), "p1", t.now);
            assert!(t.notices().is_empty(), "round {i}: signing in ends nothing");
        }
        let opened = t.request_at(a, "pick", &pick("snes", false), t.at(9));
        assert!(requested(&t.notices()), "still asked: no refusal counted");
        // A Profiles1 answer that changes nothing ends nothing.
        t.door().follow_profiles(known(&["p1", "p2"]), "p1", t.now);
        assert!(t.notices().is_empty());
        assert_eq!(
            list_access_requests(&mut t.door()).expect("served").len(),
            1
        );
        assert_eq!(t.answer(&opened.request, "cancel", &[]), Status::Ok);
    }

    /// RUY-1720: the shell's answer for a request the door ended already (the shell's own cancel
    /// of a request of the profile that left, arriving after the door's close) is a quiet no-op:
    /// `invalid-argument`, nothing sent, nothing counted.
    #[test]
    fn a_late_answer_for_an_ended_request_is_a_quiet_no_op() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let a = &apps[0];
        for i in 0..4u64 {
            let opened = t.request_at(a, "pick", &pick("snes", false), t.at(i));
            t.notices();
            t.door().follow_profiles(known(&["p1", "p2"]), "p2", t.now);
            t.notices();
            for choice in ["cancel", "deny"] {
                assert_eq!(
                    t.answer(&opened.request, choice, &[]),
                    Status::InvalidArgument,
                    "round {i}: {choice}"
                );
                assert!(t.notices().is_empty(), "round {i}: {choice} sends nothing");
            }
            t.door().follow_profiles(known(&["p1", "p2"]), "p1", t.now);
        }
        t.request_at(a, "pick", &pick("snes", false), t.at(9));
        assert!(requested(&t.notices()), "no late answer counted");
    }

    // ---- D1a criterion 6: multi-disc sets, held-open, not-found ----

    /// `rom.<primary-sha1>` covers the whole set: the hash grant is the entry, and OpenRom hands
    /// out every member in the entry's order; ListRoms forwards the record unchanged.
    #[test]
    fn a_set_is_granted_and_opened_as_one_entry() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, &rom_key(&sha1(2)), true);
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
        t.look_up(opened.lookup.expect("allowed"));
        let (status, roms, _) = response(&t.notices());
        assert_eq!((status, roms), (Status::Ok, vec![entry(2)]));
        let set = t.open(&apps[0], &entry(2)).expect("held");
        assert_eq!(
            member_names(&set),
            ["disc 0.bin", "disc 1.bin", "disc 2.bin"]
        );
        let fd_names: Vec<&str> = set
            .members()
            .iter()
            .map(|(_, fd)| fd.member.as_str())
            .collect();
        assert_eq!(
            fd_names,
            ["disc 0.bin", "disc 1.bin", "disc 2.bin"],
            "each fd its member's"
        );
        drop(set);
        let listed = t.list(&apps[0], "held").expect("held");
        let record = t.gd.entries.lock().expect("fake")[1].record();
        assert_eq!(
            listed,
            [record],
            "one record per set, every key of it served"
        );
    }

    /// ListRoms rebuilds every record from its table (ADR-048 A12.2 point 2): a key GameData1
    /// should not serve (a path, a mount, a volume, a dir), one that is the manager's alone (the
    /// location, its label, the missing members) and a key of another signature never
    /// reach the app; the optional `region` may be absent.
    #[test]
    fn list_roms_serves_only_the_tables_keys() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, ALL_KEY, true);
        let planted = |key: &str, value: FakeValue| (key.to_owned(), value);
        t.gd.entries.lock().expect("fake")[0].extra = [
            planted("path", FakeValue::Text("/var/lib/ruyaos/roms/snes".into())),
            planted("mount_point", FakeValue::Text("/run/media/x".into())),
            planted("volume", FakeValue::Text("vol-1".into())),
            planted("fs_uuid", FakeValue::Text("6257-3969".into())),
            planted("dir", FakeValue::Text("snes".into())),
            planted("location", FakeValue::Text("ab".repeat(16))),
            planted("name", FakeValue::Text("My stick".into())),
            planted("missing", FakeValue::Other("as")),
            planted("region", FakeValue::Other("u")),
        ]
        .into();
        let listed = t.list(&apps[0], "all").expect("allowed");
        let keys: BTreeSet<&str> = listed[0].keys().map(String::as_str).collect();
        let want: BTreeSet<&str> = [
            "id",
            "title",
            "system",
            "hashes",
            "header",
            "members",
            "discs",
            "available",
            "identified",
            "art",
        ]
        .into_iter()
        .collect();
        assert_eq!(
            keys, want,
            "the table's keys; a region of another signature is dropped"
        );
    }

    /// RUY-1796 (RUY-1450's decision 2): ListRoms passes GameData1's `art` token through as it is:
    /// an entry with art carries its token, one without carries "", and a value of another
    /// signature is dropped like any key of the table.
    #[test]
    fn list_roms_passes_the_art_token_through_unchanged() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, ALL_KEY, true);
        let art = |t: &T| -> Vec<Option<FakeValue>> {
            t.list(&apps[0], "all")
                .expect("allowed")
                .iter()
                .map(|r| r.get("art").cloned())
                .collect()
        };
        t.gd.entries.lock().expect("fake")[0]
            .extra
            .insert("art".into(), FakeValue::Text("3f2a9c01".into()));
        let listed = art(&t);
        assert_eq!(listed[0], Some(FakeValue::Text("3f2a9c01".into())));
        assert!(listed.len() > 1);
        assert!(listed[1..]
            .iter()
            .all(|v| *v == Some(FakeValue::Text(String::new()))));
        t.gd.entries.lock().expect("fake")[0]
            .extra
            .insert("art".into(), FakeValue::Other("b"));
        assert_eq!(art(&t)[0], None, "another signature is dropped");
    }

    /// RUY-1767: ListRoms passes GameData1's `identified` through as it is (no recomputation): a
    /// matched entry's true and an unmatched one's false reach the app, and a value of another
    /// signature is dropped like any key of the table.
    #[test]
    fn list_roms_passes_identified_through_unchanged() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, ALL_KEY, true);
        let identified = |t: &T| -> Vec<Option<FakeValue>> {
            t.list(&apps[0], "all")
                .expect("allowed")
                .iter()
                .map(|r| r.get("identified").cloned())
                .collect()
        };
        let count = t.gd.entries.lock().expect("fake").len();
        assert_eq!(
            identified(&t),
            vec![Some(FakeValue::Bool(true)); count],
            "matched"
        );
        t.gd.entries.lock().expect("fake")[0]
            .extra
            .insert("identified".into(), FakeValue::Bool(false));
        let listed = identified(&t);
        assert_eq!(listed[0], Some(FakeValue::Bool(false)), "unmatched");
        assert!(listed[1..]
            .iter()
            .all(|v| *v == Some(FakeValue::Bool(true))));
        t.gd.entries.lock().expect("fake")[0]
            .extra
            .insert("identified".into(), FakeValue::Text("yes".into()));
        assert_eq!(identified(&t)[0], None, "another signature is dropped");
    }

    #[test]
    fn one_held_open_record_per_entry_ended_once() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "1")]);
        t.set("p1", APP, "roms.all", true);
        drop(t.open(&apps[0], &entry(2)).expect("opens"));
        drop(t.open(&apps[1], &entry(2)).expect("opens again"));
        drop(t.open(&apps[0], &entry(1)).expect("opens"));
        let scope = ruya_flatpak::scope::instance_scope(APP, "1").expect("valid");
        let record = HeldOpen {
            profile: "p1".into(),
            app: APP.into(),
            instance: scope.clone(),
            ids: vec![entry(1), entry(2)],
        };
        assert_eq!(t.held_open(), std::slice::from_ref(&record));
        t.set("p1", APP, "roms.all", false);
        t.door().name_gone(&apps[0].name, t.now);
        assert_eq!(
            t.held_open(),
            [record],
            "a withdrawal or a name leaving keeps it"
        );
        t.door().instance_ended("p1", &scope);
        assert!(t.held_open().is_empty());
        t.door().instance_ended("p1", &scope);
        assert!(t.held_open().is_empty(), "ended once");

        t.set("p1", APP, "roms.all", true);
        drop(t.open(&apps[1], &entry(3)).expect("opens"));
        assert_eq!(t.held_open().len(), 1);
        t.door()
            .follow_profiles(directory(&["p2"], &[], &[]), "p2", t.now);
        assert!(t.held_open().is_empty(), "the profile is gone");
    }

    /// Every SetHeld that is due arrives.
    fn told(t: &T) {
        assert!(block_on(held::tell_due(&t.core, &t.gd)));
    }

    /// RUY-2307: GameData1 has a mark of each game for each instance that opened it, from the open on without another
    /// call, until the instance or its profile ends.
    #[test]
    fn gamedata1_knows_what_each_instance_has_open() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        t.set("p1", APP, "roms.all", true);
        for (a, n) in [(0, 2), (0, 1), (1, 2)] {
            drop(t.open(&apps[a], &entry(n)).expect("opens"));
        }
        told(&t);
        assert_eq!(t.gd.held_calls.load(Ordering::SeqCst), 0);
        let mut marked = t.gd.marked();
        marked.sort();
        assert_eq!(marked, [vec![entry(1), entry(2)], vec![entry(2)]]);
        t.door().instance_ended(
            "p1",
            &ruya_flatpak::scope::instance_scope(APP, "1").unwrap(),
        );
        told(&t);
        assert_eq!(t.gd.marked(), [[entry(2)]], "the other one has it still");
        t.door()
            .follow_profiles(directory(&["p2"], &[], &[]), "p2", t.now);
        told(&t);
        assert!(t.gd.marked().is_empty(), "the profile is gone");
        assert_eq!(t.gd.held_calls.load(Ordering::SeqCst), 2);
    }

    /// An open that came to nothing after GameData1 was asked is no open game: too many fds, a grant that was
    /// withdrawn, an answer that failed, an instance that ended meanwhile. What the instance opened before stays.
    #[test]
    fn an_open_that_came_to_nothing_leaves_no_mark() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, "roms.all", true);
        let scope = ruya_flatpak::scope::instance_scope(APP, "1").unwrap();
        drop(t.open(&apps[0], &entry(1)).expect("opens"));
        let before = vec![vec![entry(1)]];
        let too_many = t.open_max(&apps[0], &entry(2), 1, 1).err();
        assert_eq!(too_many, Some(Status::TooManyFds));
        assert_eq!(t.gd.marked(), before);
        *t.gd.fail.lock().unwrap() = Some(GameDataStatus::Failed);
        assert!(t.open_max(&apps[0], &entry(2), 128, 2).is_err());
        *t.gd.fail.lock().unwrap() = None;
        assert_eq!(t.gd.marked(), before);
        let core = t.core.clone();
        *t.gd.on_open.lock().unwrap() = Some(Box::new(move || {
            let mut door = core.lock().unwrap();
            door.set_permission("p1", APP, "roms.all", false, Manager::Root);
        }));
        let withdrawn = t.open_max(&apps[0], &entry(2), 128, 3).err();
        assert_eq!(withdrawn, Some(Status::NotAllowed));
        assert_eq!(t.gd.marked(), before);

        t.set("p1", APP, "roms.all", true);
        let core = t.core.clone();
        *t.gd.on_open.lock().unwrap() = Some(Box::new(move || {
            core.lock().unwrap().instance_ended("p1", &scope);
        }));
        assert!(t.open_max(&apps[0], &entry(2), 128, 4).is_err());
        assert!(t.gd.marked().is_empty(), "it ended while the game opened");
        let roms = &mut t.door();
        assert!(handler(roms).unwrap().holders.is_empty(), "nothing is kept");
    }

    /// After a restart of GameData1, which knows nothing, it is told of every instance again, with the game one is
    /// opening in that moment; a SetHeld that was on its way when a game was opened does not take its mark.
    #[test]
    fn a_new_gamedata1_is_told_again() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let t = Arc::new(t);
        t.set("p1", APP, "roms.all", true);
        drop(t.open(&apps[0], &entry(1)).expect("opens"));
        let restart = |t: &T| {
            t.gd.marks.lock().unwrap().clear();
            held::gamedata_restarted(&mut t.door());
        };
        let within = Arc::clone(&t);
        *t.gd.on_open.lock().unwrap() = Some(Box::new(move || {
            restart(&within);
            told(&within);
        }));
        drop(t.open(&apps[0], &entry(2)).expect("opens"));
        assert_eq!(t.gd.marked(), [[entry(1), entry(2)]]);

        restart(&t);
        let within = Arc::clone(&t);
        let app = apps.into_iter().next().unwrap();
        *t.gd.on_held.lock().unwrap() = Some(Box::new(move || {
            drop(within.open(&app, &entry(3)).expect("opens"));
        }));
        told(&t);
        assert_eq!(t.gd.marked(), [[entry(1), entry(2), entry(3)]]);
        t.gd.on_open.lock().unwrap().take();
    }

    /// The task sends what is due as soon as an instance ended, and again after a SetHeld that did not arrive.
    #[test]
    fn an_instance_that_ended_is_told_until_it_arrives() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, "roms.all", true);
        drop(t.open(&apps[0], &entry(1)).expect("opens"));
        t.gd.held_fails.store(1, Ordering::SeqCst);
        let scope = ruya_flatpak::scope::instance_scope(APP, "1").unwrap();
        t.door().instance_ended("p1", &scope);
        assert!(!block_on(held::tell_due(&t.core, &t.gd)));
        assert_eq!(t.gd.marked(), [[entry(1)]]);
        told(&t);
        assert!(t.gd.marked().is_empty());

        drop(t.open_max(&apps[0], &entry(1), 128, 1).expect("opens"));
        let ended = async {
            t.door().instance_ended("p1", &scope);
            while !t.gd.marked().is_empty() {
                futures_lite::future::yield_now().await;
            }
        };
        let too_long = async {
            async_io::Timer::after(Duration::from_secs(20)).await;
            panic!("nobody told GameData1");
        };
        let run = held::run(&t.core, &t.gd);
        block_on(futures_lite::future::or(
            ended,
            futures_lite::future::or(run, too_long),
        ));
    }

    /// A game that is opened in the moment a move writes its new place starts: GameData1 is asked again.
    #[test]
    fn an_open_waits_for_a_move_that_writes_the_index() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, "roms.all", true);
        t.gd.busy.store(2, Ordering::SeqCst);
        drop(t.open(&apps[0], &entry(2)).expect("opens"));
        assert_eq!(t.gd.opens.load(Ordering::SeqCst), 3);
        assert_eq!(t.gd.marked(), [[entry(2)]]);
    }

    #[test]
    fn a_held_id_whose_entry_went_is_not_found_and_any_other_not_allowed() {
        let (t, apps) = setup_before_records(&[(1, APP, "1"), (1, OTHER, "2")]);
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        t.gd.remove(2);
        assert_eq!(t.open(&apps[0], &entry(2)).err(), Some(Status::NotFound));
        t.set("p1", OTHER, "roms.all", true);
        assert_eq!(
            t.open(&apps[1], &entry(2)).err(),
            Some(Status::NotAllowed),
            "not held: a missing id is not told apart"
        );
        assert_eq!(t.gd.live_fds(), 0);
    }

    /// Outside a grant an existing and a missing id answer alike, and with no grant at all no
    /// GameData1 call is made.
    #[test]
    fn outside_a_grant_existing_and_missing_ids_answer_alike() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, OTHER, "2")]);
        let a = &apps[0];
        for id in [entry(1), entry(99)] {
            assert_eq!(t.open(a, &id).err(), Some(Status::NotAllowed));
        }
        for scope in ["snes", "all"] {
            assert_eq!(t.list(a, scope).err(), Some(Status::NotAllowed));
        }
        assert_eq!(t.list(a, "held").expect("nothing"), []);
        assert_eq!(t.gd.calls(), 0);
        assert_eq!(t.open(a, "xyz").err(), Some(Status::InvalidArgument));
        assert_eq!(t.list(a, "gba").err(), Some(Status::InvalidArgument));

        let b = &apps[1];
        t.set("p1", OTHER, "roms.nes", true);
        for id in [entry(1), entry(99)] {
            assert_eq!(t.open(b, &id).err(), Some(Status::NotAllowed), "{id}");
        }
        assert_eq!(t.gd.opens.load(std::sync::atomic::Ordering::SeqCst), 0);
        assert!(t.open(b, &entry(3)).is_ok(), "its system's entry");
        assert_eq!(t.list(b, "nes").expect("allowed").len(), 1);
        assert_eq!(t.list(b, "snes").err(), Some(Status::NotAllowed));
    }

    /// RUY-2239 (ADR-048 A42.1): a game on a drive that is away stays listed with `available`
    /// false and opens as `unavailable` under every kind of grant, with no fd, no seat and no
    /// held-open record left; it opens again once the drive is back.
    #[test]
    fn a_game_on_an_absent_drive_is_unavailable_under_every_grant() {
        let (t, apps) = setup_before_records(&[(1, APP, "1"), (1, OTHER, "2"), (1, OTHER, "3")]);
        assert_eq!(t.launch(APP, "1", &entry(1)), Status::Ok);
        t.gd.set_away(1, true);
        let available = |a: &App, scope: &str| {
            let listed = t.list(a, scope).expect("allowed");
            let id = FakeValue::Text(entry(1));
            let record = listed.iter().find(|r| r["id"] == id).expect("listed");
            record["available"].clone()
        };
        let grants = [
            (&apps[0], "", "held"),
            (&apps[1], "roms.snes", "snes"),
            (&apps[2], ALL_KEY, "all"),
        ];
        for (a, key, scope) in grants {
            if !key.is_empty() {
                t.set("p1", OTHER, key, true);
            }
            t.gd.set_away(1, true);
            let held = t.held_open();
            assert_eq!(available(a, scope), FakeValue::Bool(false), "{scope}");
            assert_eq!(
                t.open(a, &entry(1)).err(),
                Some(Status::Unavailable),
                "{scope}"
            );
            assert_eq!((t.gd.live_fds(), t.in_flight()), (0, 0), "{scope}");
            assert_eq!(t.held_open(), held, "{scope}");
            t.gd.set_away(1, false);
            assert_eq!(available(a, scope), FakeValue::Bool(true), "{scope}");
            assert!(t.open(a, &entry(1)).is_ok(), "{scope}");
        }
    }

    /// RUY-2239: whoever may not open a game does not learn that it is on a drive that is away: a
    /// present, an absent and an unknown id answer alike with no grant, with another system's and
    /// with another entry held, and OpenEntry is not asked. A grant withdrawn while OpenEntry runs
    /// says it no more.
    #[test]
    fn without_a_grant_an_absent_drives_game_is_not_allowed_as_any() {
        let (t, apps) = setup_before_records(&[(1, APP, "1"), (1, APP, "2"), (1, OTHER, "3")]);
        t.gd.set_away(2, true);
        assert_eq!(t.launch(APP, "2", &entry(3)), Status::Ok);
        t.set("p1", OTHER, "roms.nes", true);
        for (a, what) in apps.iter().zip(["no grant", "another held", "roms.nes"]) {
            for id in [entry(1), entry(2), entry(99)] {
                assert_eq!(
                    t.open(a, &id).err(),
                    Some(Status::NotAllowed),
                    "{what}: {id}"
                );
            }
        }
        assert_eq!(t.gd.opens.load(std::sync::atomic::Ordering::SeqCst), 0);

        t.set("p1", OTHER, ALL_KEY, true);
        assert_eq!(
            t.open(&apps[2], &entry(2)).err(),
            Some(Status::Unavailable),
            "granted now"
        );
        let core = t.core.clone();
        *t.gd.on_open.lock().expect("fake") = Some(Box::new(move || {
            let mut door = core.lock().expect("free");
            let status = door.set_permission("p1", OTHER, ALL_KEY, false, Manager::Root);
            assert_eq!(status, Status::Ok);
        }));
        assert_eq!(
            t.open(&apps[2], &entry(2)).err(),
            Some(Status::NotAllowed),
            "withdrawn meanwhile"
        );
    }

    // ---- RUY-1357 (D1b): the order of the answers, the fd reservation, a hash always ----

    /// RUY-1357 criterion 1, in the core: a request that ends at once (a stored allow) answers
    /// `ok` and its id, and its RomAccessResponse waits until that reply was sent (`replied`);
    /// then it goes to every connection of that instance and to no other instance's.
    #[test]
    fn a_response_waits_for_its_requests_reply_and_goes_to_that_instance_only() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "1"), (1, APP, "2")]);
        t.set("p1", APP, "roms.all", true);
        for a in &apps[1..] {
            identity(&t, a);
        }
        let who = t.enter(&apps[0], t.now).expect("an app");
        let opened = request_access(&mut t.door(), &who, "all", || Ok(Args::new()), t.now);
        assert_eq!((opened.status, opened.request.len()), (Status::Ok, 32));
        assert!(t.notices().is_empty(), "nothing before the reply was sent");
        assert!(t.notices().is_empty(), "nor on a later drain");
        replied(&mut t.door(), &opened.request);
        let (status, roms, names) = response(&t.notices());
        assert_eq!((status, roms), (Status::Ok, Vec::new()));
        let mut both = vec![apps[0].name.clone(), apps[1].name.clone()];
        both.sort();
        assert_eq!(
            names, both,
            "both connections of instance 1, none of instance 2"
        );
        assert!(t.notices().is_empty(), "sent once");
    }

    /// A Manage answer that arrives before the app's reply was sent waits too.
    #[test]
    fn an_answer_before_the_reply_waits_for_it() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let who = t.enter(&apps[0], t.now).expect("an app");
        let opened = request_access(&mut t.door(), &who, "system", || Ok(sys("snes")), t.now);
        let notices = t.notices();
        assert!(requested(&notices), "the shell may be asked at once");
        assert_eq!(t.answer(&opened.request, "once", &[]), Status::Ok);
        assert!(t.notices().is_empty(), "the app's reply is not sent yet");
        replied(&mut t.door(), &opened.request);
        assert_eq!(response(&t.notices()).0, Status::Ok);
    }

    /// RUY-1306 review (1): the largest set's fds are counted before OpenEntry is asked, and what
    /// the set does not use is given back once it arrived.
    #[test]
    fn the_largest_set_is_reserved_before_open_entry() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, "roms.all", true);
        let core = t.core.clone();
        let during = Arc::new(Mutex::new(None));
        let seen = during.clone();
        *t.gd.on_open.lock().expect("fake") = Some(Box::new(move || {
            let fds = handler(&mut core.lock().expect("free"))
                .expect("served")
                .fds_in_flight();
            *seen.lock().expect("seen") = Some(fds);
        }));
        let set = t.open(&apps[0], &entry(1)).expect("opens");
        assert_eq!(*during.lock().expect("seen"), Some(MAX_ENTRY_MEMBERS));
        assert_eq!(t.in_flight(), 1, "one member after all");
        drop(set);
        assert_eq!(t.in_flight(), 0);
    }

    /// RUY-1306 review (2): a reply's fds close before their seat is released, so the counter
    /// never drops while one of them is open (the fields of `Held` drop in their order).
    #[test]
    fn the_fds_close_before_their_seat_is_released() {
        #[derive(Debug)]
        struct Probe {
            flights: Flights,
            seen: Arc<Mutex<Vec<usize>>>,
        }
        impl Drop for Probe {
            fn drop(&mut self) {
                let fds = self.flights.fds();
                self.seen.lock().expect("seen").push(fds);
            }
        }
        let flights = Flights::default();
        let inst = ("p1".to_owned(), "app.scope".to_owned());
        let mut seat = flights.seat(Kind::Rom, &inst).expect("free");
        assert!(seat.carry(2));
        let seen = Arc::new(Mutex::new(Vec::new()));
        let probe = || Probe {
            flights: flights.clone(),
            seen: seen.clone(),
        };
        let set = OpenedSet {
            members: vec![("a.cue".to_owned(), probe()), ("a.bin".to_owned(), probe())],
            seat,
        };
        drop(set.into_members());
        assert_eq!(
            *seen.lock().expect("seen"),
            [2, 2],
            "each fd closed while its seat still counted it"
        );
        assert_eq!(flights.fds(), 0);
        assert!(
            flights.seat(Kind::Rom, &inst).is_some(),
            "the seat is free again"
        );
    }

    /// RUY-1306 review (3), RUY-1773: an Always or a Once of a hash that cannot be granted (the
    /// instance holds 256 already) stores no key: the app hears `failed`, the shell
    /// `too-many-held`, never the store cap's `limit-reached`.
    #[test]
    fn a_hash_answer_at_the_instance_cap_stores_nothing() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let who = identity(&t, &apps[0]);
        let full: Vec<String> = (0..MAX_PER_INSTANCE).map(|n| format!("{n:032x}")).collect();
        assert!(t.door().grants_mut().grant_roms(&who, &full));
        for choice in ["always", "once"] {
            let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(2)]));
            assert!(requested(&t.notices()), "{choice}");
            assert_eq!(
                t.answer(&opened.request, choice, &[entry(2)]),
                Status::TooManyHeld,
                "{choice}"
            );
            assert_eq!(response(&t.notices()).0, Status::Failed, "{choice}");
            assert_eq!(
                t.state("p1", APP, &rom_key(&sha1(2))),
                State::Ask,
                "{choice}: no stored yes the app was not given"
            );
        }
    }

    /// RUY-1307 (ADR-048 A4): a withdrawn grant stops new OpenRom calls. An id a hash request gave
    /// (the player's Always, a stored allow's lookup, a Once) ends with a deny or a clear of its
    /// `rom.<sha1>` in every instance of the app; what was handed out stays held open; a pick is no
    /// key and stays.
    #[test]
    fn a_withdrawn_rom_key_stops_opening_what_its_hash_gave() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2"), (1, APP, "3")]);
        let key = rom_key(&sha1(1));
        // Always: stored, and held by this instance under the key.
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(1)]));
        assert!(requested(&t.notices()));
        assert_eq!(t.answer(&opened.request, "always", &[entry(1)]), Status::Ok);
        assert_eq!(response(&t.notices()).1, vec![entry(1)]);
        // Opened, and sent: the fds are the app's now (the door's close after the reply).
        drop(t.open(&apps[0], &entry(1)).expect("granted"));
        // A stored allow: the next instance's lookup grants it at once, under the key too.
        let opened = t.request(&apps[1], "hash", &hash("snes", &[sha1(1)]));
        t.look_up(opened.lookup.expect("looks up"));
        assert_eq!(response(&t.notices()).1, vec![entry(1)]);
        // A pick of the same entry holds it under no key.
        let opened = t.request(&apps[2], "pick", &pick("snes", false));
        t.notices();
        assert_eq!(t.answer(&opened.request, "once", &[entry(1)]), Status::Ok);
        t.notices();
        assert_eq!(
            t.door().clear_permission("p1", APP, &key, Manager::Shell),
            Status::Ok
        );
        for a in &apps[..2] {
            assert_eq!(t.open(a, &entry(1)).err(), Some(Status::NotAllowed));
            assert_eq!(t.list(a, "held").map(|l| l.len()), Ok(0));
        }
        assert!(t.open(&apps[2], &entry(1)).is_ok(), "a pick is no key");
        assert_eq!(
            t.held_open().len(),
            2,
            "the held-open records stay: the fds handed out are still valid"
        );
        // A Once, then a deny of the key: the same.
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(1)]));
        t.notices();
        assert_eq!(t.answer(&opened.request, "once", &[entry(1)]), Status::Ok);
        t.notices();
        assert!(t.open(&apps[0], &entry(1)).is_ok());
        t.set("p1", APP, &key, false);
        assert_eq!(t.open(&apps[0], &entry(1)).err(), Some(Status::NotAllowed));
    }

    /// RUY-1307 round 2 (ADR-048 A4): a hash a library key admitted (`roms.<system>` or
    /// `roms.all`, its own `rom.<sha1>` unset) is held under that key: a clear or a deny of it ends
    /// the id, as it ends the library scope.
    #[test]
    fn a_library_key_that_admitted_a_hash_ends_what_it_gave() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2"), (1, APP, "3"), (1, APP, "4")]);
        let cases = [
            (system_key("snes"), false),
            (system_key("snes"), true),
            (ALL_KEY.to_owned(), false),
            (ALL_KEY.to_owned(), true),
        ];
        for ((key, deny), app) in cases.iter().zip(&apps) {
            t.set("p1", APP, key, true);
            let opened = t.request(app, "hash", &hash("snes", &[sha1(1)]));
            t.look_up(opened.lookup.expect("looks up"));
            assert_eq!(response(&t.notices()).1, vec![entry(1)], "{key}");
            assert_eq!(t.list(app, "held").map(|l| l.len()), Ok(1), "{key}");
            drop(t.open(app, &entry(1)).expect("granted"));
            if *deny {
                t.set("p1", APP, key, false);
            } else {
                assert_eq!(
                    t.door().clear_permission("p1", APP, key, Manager::Shell),
                    Status::Ok
                );
            }
            assert_eq!(
                t.open(app, &entry(1)).err(),
                Some(Status::NotAllowed),
                "{key} withdrawn (deny {deny})"
            );
            assert_eq!(t.list(app, "held").map(|l| l.len()), Ok(0), "{key}");
            assert_eq!(
                t.door().clear_permission("p1", APP, key, Manager::Shell),
                Status::Ok
            );
        }
    }

    /// RUY-1307 round 2: a deny or a clear that lands while a stored allow's lookup runs wins:
    /// the keys are read again when the lookup ends, nothing is granted.
    #[test]
    fn a_withdrawal_during_the_lookup_wins() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2"), (1, APP, "3")]);
        let key = rom_key(&sha1(1));
        // Denied while it ran: cancelled.
        t.set("p1", APP, &key, true);
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(1)]));
        t.set("p1", APP, &key, false);
        t.look_up(opened.lookup.expect("looks up"));
        let (status, roms, _) = response(&t.notices());
        assert_eq!((status, roms), (Status::Cancelled, vec![]));
        assert_eq!(t.open(&apps[0], &entry(1)).err(), Some(Status::NotAllowed));
        // Cleared while it ran: unset, so the player is asked; nothing is held.
        t.set("p1", APP, &key, true);
        let opened = t.request(&apps[1], "hash", &hash("snes", &[sha1(1)]));
        assert_eq!(
            t.door().clear_permission("p1", APP, &key, Manager::Shell),
            Status::Ok
        );
        t.look_up(opened.lookup.expect("looks up"));
        assert!(requested(&t.notices()), "asks the shell");
        assert_eq!(t.open(&apps[1], &entry(1)).err(), Some(Status::NotAllowed));
        // A library key cleared while it ran, the rom key still allowed: held under the rom key.
        let system = system_key("snes");
        t.set("p1", APP, &system, true);
        t.set("p1", APP, &key, true);
        let opened = t.request(&apps[2], "hash", &hash("snes", &[sha1(1)]));
        assert_eq!(
            t.door()
                .clear_permission("p1", APP, &system, Manager::Shell),
            Status::Ok
        );
        t.look_up(opened.lookup.expect("looks up"));
        assert_eq!(response(&t.notices()).1, vec![entry(1)]);
        assert!(t.open(&apps[2], &entry(1)).is_ok());
    }

    // ---- RUY-2199 (ADR-048 A39): one allowed SHA-1 of several is enough ----

    /// The owner's case: a port names two dumps and the player has one. Always for it, and the next
    /// instance gets it with no word to the shell, until another maker's build is installed.
    #[test]
    fn an_always_for_the_one_copy_of_two_dumps_is_not_asked_again() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2"), (1, APP, "3")]);
        let dumps = hash("snes", &[sha1(99), sha1(1)]);
        let opened = t.request(&apps[0], "hash", &dumps);
        assert!(requested(&t.notices()), "unset: the card");
        assert_eq!(t.answer(&opened.request, "always", &[entry(1)]), Status::Ok);
        t.notices();
        let opened = t.request(&apps[1], "hash", &dumps);
        t.look_up(opened.lookup.expect("the one allow looks up"));
        answered_with(&t, &apps[1], &[entry(1)], "the next instance");
        // ADR-064: the choice was for that build. Another maker's asks, before any lookup.
        t.library
            .installs(&[(APP, "0c".repeat(32).as_str(), Some("remote:x"))]);
        assert!(block_on(t.apps.read(&t.core)));
        let opened = t.request(&apps[2], "hash", &dumps);
        assert_eq!(opened.lookup, None);
        assert!(requested(&t.notices()), "another maker's build: the card");
    }

    /// Two copies, one allowed: that one alone is given and named. The other can be neither listed
    /// nor opened, and a clear or a deny of the key ends what it gave.
    #[test]
    fn of_two_copies_only_the_allowed_one_is_given() {
        for deny in [false, true] {
            let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
            let key = rom_key(&sha1(2));
            t.set("p1", APP, &key, true);
            let opened = t.request(&apps[0], "hash", &both_dumps());
            t.look_up(opened.lookup.expect("looks up"));
            answered_with(&t, &apps[0], &[entry(2)], "one of two");
            assert_eq!(t.list(&apps[0], "held").map(|l| l.len()), Ok(1));
            assert_eq!(t.open(&apps[0], &entry(1)).err(), Some(Status::NotAllowed));
            drop(t.open(&apps[0], &entry(2)).expect("allowed"));
            if deny {
                t.set("p1", APP, &key, false);
            } else {
                let cleared = t.door().clear_permission("p1", APP, &key, Manager::Shell);
                assert_eq!(cleared, Status::Ok);
            }
            assert_eq!(t.held(&apps[0]), Vec::<String>::new(), "deny {deny}");
            assert_eq!(t.open(&apps[0], &entry(2)).err(), Some(Status::NotAllowed));
            // The next request: a no is `cancelled` with no card, an unset key asks.
            let opened = t.request(&apps[1], "hash", &both_dumps());
            assert_eq!(opened.lookup, None, "deny {deny}");
            let notices = t.notices();
            assert_eq!(requested(&notices), !deny, "deny {deny}");
            if deny {
                assert_eq!(response(&notices).0, Status::Cancelled);
            }
        }
    }

    /// The allowed dump is not in the collection and an unset one is: the shell asks, and the app
    /// neither holds the other nor hears of it.
    #[test]
    fn an_allowed_dump_that_is_not_there_asks_for_the_unset_one() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, &rom_key(&sha1(99)), true);
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(99), sha1(1)]));
        t.look_up(opened.lookup.expect("looks up"));
        let notices = t.notices();
        assert!(matches!(notices[..], [Notice::Requested(_)]), "{notices:?}");
        assert_eq!(t.held(&apps[0]), Vec::<String>::new());
        assert_eq!(t.answer(&opened.request, "once", &[entry(1)]), Status::Ok);
        assert_eq!(response(&t.notices()).1, vec![entry(1)]);
    }

    // ---- RUY-2202 (ADR-048 A39): a no is about the copy the player was asked about ----

    /// The rows of APP in p1 as the shell lists them: (key, allowed).
    fn rows(t: &T) -> Vec<(String, bool)> {
        let listed = t.door().list_permissions("p1").expect("listed");
        listed.into_iter().map(|(_, key, yes)| (key, yes)).collect()
    }

    /// How the instance's request by `sha1s` ends: "ok", "cancelled" or "asks" (the app cancels
    /// it then), and whether a lookup came first.
    fn ends(t: &T, a: &App, sha1s: &[String]) -> (&'static str, bool) {
        let opened = t.request(a, "hash", &hash("snes", sha1s));
        assert_eq!(opened.status, Status::Ok);
        let looked = opened.lookup.is_some();
        if let Some(lookup) = opened.lookup {
            t.look_up(lookup);
        }
        let notices = t.notices();
        if requested(&notices) {
            let cancelled = cancel_access(&mut t.door(), &a.caller(), &opened.request, t.now);
            assert_eq!(cancelled, Status::Ok);
            t.notices();
            return ("asks", looked);
        }
        (response(&notices).0.as_str(), looked)
    }

    /// `a` asks by `sha1s` and the player says Don't allow on the card.
    fn refused(t: &T, a: &App, sha1s: &[String]) {
        let opened = t.request(a, "hash", &hash("snes", sha1s));
        if let Some(lookup) = opened.lookup {
            t.look_up(lookup);
        }
        assert!(requested(&t.notices()), "the card");
        assert_eq!(t.answer(&opened.request, "deny", &[]), Status::Ok);
        assert_eq!(response(&t.notices()).0, Status::Cancelled);
    }

    /// The owner's case: two dumps named, one copy, Don't allow. One row, and the next start is
    /// refused with no card; that row to Always gives the copy, to Ask each time brings the card.
    #[test]
    fn dont_allow_then_the_row_changed_decides_the_next_start() {
        let list: Vec<(u32, &str, String)> = (1..=4).map(|n| (1, APP, n.to_string())).collect();
        let list: Vec<_> = list.iter().map(|(n, a, i)| (*n, *a, i.as_str())).collect();
        let (t, apps) = setup(&list);
        let dumps = [sha1(1), sha1(99)];
        let key = rom_key(&sha1(1));
        refused(&t, &apps[0], &dumps);
        assert_eq!(rows(&t), [(key.clone(), false)], "one row, for the copy");
        assert_eq!(ends(&t, &apps[1], &dumps), ("cancelled", false));
        t.set("p1", APP, &key, true);
        assert_eq!(ends(&t, &apps[2], &dumps), ("ok", true));
        assert_eq!(t.held(&apps[2]), [entry(1)]);
        let cleared = t.door().clear_permission("p1", APP, &key, Manager::Shell);
        assert_eq!(cleared, Status::Ok);
        assert_eq!(ends(&t, &apps[3], &dumps), ("asks", false));
    }

    /// After one refusal the app cannot tell which of the dumps the player has: each one alone, in
    /// the collection or not, ends the same way, and none is looked up. A change of the row
    /// takes the covered ones along.
    #[test]
    fn a_refusal_does_not_tell_which_dump_is_there() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2"), (1, APP, "3")]);
        let dumps = [sha1(1), sha1(98), sha1(99)];
        refused(&t, &apps[0], &dumps);
        let calls = t.gd.calls();
        for sha1 in &dumps {
            let end = ends(&t, &apps[1], std::slice::from_ref(sha1));
            assert_eq!(end, ("cancelled", false), "{sha1}");
        }
        assert_eq!(t.gd.calls(), calls, "nothing looked up");
        // A dump the request did not name is asked about, and one imported later stays refused.
        assert_eq!(ends(&t, &apps[1], &[sha1(97)]), ("asks", false));
        t.gd.add(99, "snes", 1);
        assert_eq!(ends(&t, &apps[1], &[sha1(99)]), ("cancelled", false));
        t.set("p1", APP, &rom_key(&sha1(1)), true);
        for sha1 in &dumps[1..] {
            let end = ends(&t, &apps[2], std::slice::from_ref(sha1));
            assert_eq!(end, ("asks", false), "{sha1}");
        }
    }

    /// A choice of its own wins over being covered, whether it was there before the refusal (then it
    /// is not covered at all) or came after it.
    #[test]
    fn a_covered_dump_with_a_choice_of_its_own_is_not_refused() {
        for before in [true, false] {
            let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
            let own = rom_key(&sha1(99));
            if before {
                t.set("p1", APP, &own, true);
            }
            refused(&t, &apps[0], &[sha1(1), sha1(99)]);
            t.set("p1", APP, &own, true);
            t.gd.add(99, "snes", 1);
            let dumps = [sha1(1), sha1(99)];
            assert_eq!(ends(&t, &apps[1], &dumps), ("ok", true), "{before}");
            assert_eq!(t.held(&apps[1]), [entry(99)], "{before}");
            // Unset again: covered by the refusal only when it had no choice then.
            let cleared = t.door().clear_permission("p1", APP, &own, Manager::Shell);
            assert_eq!(cleared, Status::Ok);
            let want = if before { "asks" } else { "cancelled" };
            assert_eq!(ends(&t, &apps[1], &[sha1(99)]), (want, false), "{before}");
        }
    }

    /// Two copies refused at once (root's answer: the shell's picker has no Don't allow): a no for
    /// each, and changing one row leaves the other's no and what it covers.
    #[test]
    fn two_refused_copies_each_keep_what_they_cover() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        let dumps = [sha1(1), sha1(2), sha1(99)];
        refused(&t, &apps[0], &dumps);
        let (one, two) = (rom_key(&sha1(1)), rom_key(&sha1(2)));
        assert_eq!(rows(&t), [(one.clone(), false), (two, false)]);
        t.set("p1", APP, &one, true);
        assert_eq!(ends(&t, &apps[1], &dumps), ("ok", true));
        assert_eq!(t.held(&apps[1]), [entry(1)], "the allowed one only");
        assert_eq!(ends(&t, &apps[1], &[sha1(99)]), ("cancelled", false));
    }

    /// Two instances with a card open at once, each naming the same copy and another dump: the second
    /// no keeps what the first covers, also when both name as many as they can.
    #[test]
    fn a_second_refusal_of_a_copy_keeps_what_the_first_covers() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2"), (1, APP, "3")]);
        let first = t.request(&apps[0], "hash", &hash("snes", &[sha1(1), sha1(98)]));
        let second = t.request(&apps[1], "hash", &hash("snes", &[sha1(1), sha1(99)]));
        for opened in [first, second] {
            assert_eq!(t.answer(&opened.request, "deny", &[]), Status::Ok);
        }
        t.notices();
        assert_eq!(rows(&t).len(), 1);
        for n in [1, 98, 99] {
            let end = ends(&t, &apps[2], &[sha1(n)]);
            assert_eq!(end, ("cancelled", false), "dump {n}");
        }

        let ids: Vec<String> = (1..=6).map(|n| n.to_string()).collect();
        let list: Vec<_> = ids.iter().map(|i| (1, APP, i.as_str())).collect();
        let (t, apps) = setup(&list);
        let full = |k: usize| [vec![sha1(1)], dumps_from(k * 15, 15)].concat();
        let open = |k: usize| t.request(&apps[k], "hash", &hash("snes", &full(k)));
        for opened in [open(0), open(1)] {
            assert_eq!(t.answer(&opened.request, "deny", &[]), Status::Ok);
        }
        t.notices();
        // An instance has a burst of 10 calls.
        for (i, sha1) in dumps_from(0, 30).iter().enumerate() {
            let end = ends(&t, &apps[2 + i / 10], std::slice::from_ref(sha1));
            assert_eq!(end, ("cancelled", false), "{sha1}");
        }
        let unnamed = dumps_from(30, 1);
        assert_eq!(ends(&t, &apps[5], &unnamed), ("asks", false), "not named");
    }

    /// `n` SHA-1s the collection does not have, from the `from`th on.
    fn dumps_from(from: usize, n: usize) -> Vec<String> {
        (from..from + n)
            .map(|n| format!("{:040x}", 0xabc000 + n))
            .collect()
    }

    /// The bound: a no with a full list covers every ROM, so the app cannot tell what did not fit. A choice
    /// of its own still wins, and changing the row ends it.
    #[test]
    fn a_no_that_covers_as_many_as_it_can_covers_every_rom() {
        let ids: Vec<String> = (1..=20).map(|n| n.to_string()).collect();
        let list: Vec<_> = ids.iter().map(|i| (1, APP, i.as_str())).collect();
        let (t, apps) = setup(&list);
        let cards = MAX_COVERS / 15 + 1;
        let opened: Vec<Opened> = (0..cards)
            .map(|k| {
                let named = [vec![sha1(1)], dumps_from(k * 15, 15)].concat();
                t.request(&apps[k], "hash", &hash("snes", &named))
            })
            .collect();
        for opened in opened {
            assert_eq!(t.answer(&opened.request, "deny", &[]), Status::Ok);
        }
        t.notices();
        assert_eq!(rows(&t), [(rom_key(&sha1(1)), false)]);
        let last = dumps_from(cards * 15 - 1, 1);
        let unnamed = dumps_from(cards * 15, 1);
        for dumps in [&last, &unnamed, &vec![sha1(2)]] {
            assert_eq!(ends(&t, &apps[18], dumps), ("cancelled", false));
        }
        t.set("p1", APP, &rom_key(&sha1(2)), true);
        assert_eq!(ends(&t, &apps[18], &[sha1(2)]), ("ok", true));
        t.set("p1", APP, &rom_key(&sha1(1)), true);
        for dumps in [&last, &unnamed] {
            assert_eq!(ends(&t, &apps[18], dumps), ("asks", false));
        }
    }

    /// The player's no counts from the moment they gave it: whatever ends the request while the
    /// collection is looked up, it is stored, for the copy only, and meanwhile a new request does not ask.
    /// Were the lookup to fail then, every dump named gets a no.
    #[test]
    fn a_request_that_ends_during_its_refusal_is_refused_all_the_same() {
        for end in ["cancel", "ended", "profile"] {
            for fails in [false, true] {
                let what = format!("{end}, the lookup fails: {fails}");
                let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2"), (1, APP, "3")]);
                let dumps = [sha1(1), sha1(99)];
                let opened = t.request(&apps[0], "hash", &hash("snes", &dumps));
                t.notices();
                let begun = answer_begin(
                    &mut t.door(),
                    &opened.request,
                    Choice::Deny,
                    &[],
                    Manager::Shell,
                );
                let Step::Verify(filter) = begun else {
                    panic!("a deny looks up");
                };
                match end {
                    "cancel" => {
                        let status =
                            cancel_access(&mut t.door(), &apps[0].caller(), &opened.request, t.now);
                        assert_eq!(status, Status::Ok);
                    }
                    "ended" => t
                        .door()
                        .instance_ended("p1", &crate::door::tests::scope_of(APP, "1")),
                    _ => {
                        for active in ["p2", "p1"] {
                            t.door().follow_profiles(
                                directory(&["p1", "p2"], &[], &[]),
                                active,
                                t.now,
                            );
                        }
                    }
                }
                assert_eq!(t.listed(), 0, "{what}: the request is gone");
                t.notices();
                assert_eq!(ends(&t, &apps[1], &dumps), ("cancelled", false), "{what}");
                let found = if fails {
                    Err(GameDataStatus::Failed)
                } else {
                    block_on(t.gd.list_entries(&filter, 0, MAX_PAGE))
                };
                let status = answer_end(
                    &mut t.door(),
                    &opened.request,
                    Choice::Deny,
                    &[],
                    found,
                    Manager::Shell,
                );
                assert_eq!(status, Status::Ok, "{what}");
                assert!(t.notices().is_empty(), "{what}: the app hears nothing more");
                let mut want = vec![(rom_key(&sha1(1)), false)];
                if fails {
                    want.push((rom_key(&sha1(99)), false));
                    want.sort();
                }
                assert_eq!(rows(&t), want, "{what}");
                for sha1 in &dumps {
                    let end = ends(&t, &apps[2], std::slice::from_ref(sha1));
                    assert_eq!(end, ("cancelled", false), "{what}");
                }
                // It is one of the three refusals of an instance that lives on, and of no other.
                let counted = handler(&mut t.door())
                    .expect("roms")
                    .refused(&("p1".to_owned(), crate::door::tests::scope_of(APP, "1")));
                assert_eq!(counted, u32::from(end != "ended"), "{what}");
            }
        }
    }

    /// The lookup failed after the request had gone: nobody knows which copy the no was about, so it is
    /// written over no choice the player made.
    #[test]
    fn a_refusal_that_is_never_looked_up_keeps_the_choices_there_are() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        // Allowed, but not in the collection: the card comes.
        t.set("p1", APP, &rom_key(&sha1(99)), true);
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(1), sha1(99)]));
        t.look_up(opened.lookup.expect("the allow looks up"));
        assert!(requested(&t.notices()));
        let shell = Manager::Shell;
        let begun = answer_begin(&mut t.door(), &opened.request, Choice::Deny, &[], shell);
        assert!(matches!(begun, Step::Verify(_)));
        let caller = apps[0].caller();
        let status = cancel_access(&mut t.door(), &caller, &opened.request, t.now);
        assert_eq!(status, Status::Ok);
        t.notices();
        let found: Result<Vec<Entry<FakeValue>>, _> = Err(GameDataStatus::Failed);
        let status = answer_end(
            &mut t.door(),
            &opened.request,
            Choice::Deny,
            &[],
            found,
            shell,
        );
        assert_eq!(status, Status::Ok);
        let mut want = vec![(rom_key(&sha1(1)), false), (rom_key(&sha1(99)), true)];
        want.sort();
        assert_eq!(rows(&t), want);
        // The way out: the real copy's row to Always.
        t.set("p1", APP, &rom_key(&sha1(1)), true);
        let dumps = [sha1(1), sha1(99)];
        assert_eq!(ends(&t, &apps[1], &dumps), ("ok", true));
    }

    /// The same no set again in Settings keeps what it covers; another value, or none, drops it.
    #[test]
    fn the_same_no_again_keeps_what_it_covers() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        let key = rom_key(&sha1(1));
        refused(&t, &apps[0], &[sha1(1), sha1(99)]);
        t.set("p1", APP, &key, false);
        assert_eq!(ends(&t, &apps[1], &[sha1(99)]), ("cancelled", false));
        t.set("p1", APP, &key, true);
        t.set("p1", APP, &key, false);
        assert_eq!(ends(&t, &apps[1], &[sha1(99)]), ("asks", false));
    }

    /// A no beside an unset copy asks nobody; beside an allow it stops only its own copy, also when
    /// a library key is what allows; with the allowed one gone it is `cancelled`.
    #[test]
    fn a_no_stops_its_own_copy_only() {
        let deny = |t: &T| t.set("p1", APP, &rom_key(&sha1(2)), false);
        let dumps = [sha1(1), sha1(2)];
        for allow in [None, Some(rom_key(&sha1(1))), Some(system_key("snes"))] {
            let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
            deny(&t);
            let Some(key) = allow else {
                assert_eq!(ends(&t, &apps[0], &dumps), ("cancelled", false));
                continue;
            };
            t.set("p1", APP, &key, true);
            assert_eq!(ends(&t, &apps[0], &dumps), ("ok", true), "{key}");
            assert_eq!(t.held(&apps[0]), [entry(1)], "{key}");
            t.gd.remove(1);
            assert_eq!(ends(&t, &apps[1], &dumps), ("cancelled", true), "{key}");
        }
        // The no ends what a library key gave, too.
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, "roms.snes", true);
        assert_eq!(ends(&t, &apps[0], &dumps), ("ok", true));
        assert_eq!(t.held(&apps[0]), [entry(1), entry(2)]);
        deny(&t);
        assert_eq!(t.held(&apps[0]), [entry(1)]);
    }

    /// The ROM the player started: a no for that very dump cancels, a no for another does not, asked
    /// before the record or after it; without a started ROM the no beside an unset dump is
    /// `cancelled` when the wait ends, unseen by the shell.
    #[test]
    fn only_a_no_for_the_started_copy_refuses_it() {
        for early in [true, false] {
            for (started, want) in [
                (entry(1), Status::Ok),
                (entry(2), Status::Cancelled),
                (String::new(), Status::Cancelled),
            ] {
                let what = format!("early {early}, started with {started:?}");
                let (t, apps) = setup_before_records(&[(1, APP, "1")]);
                t.set("p1", APP, &rom_key(&sha1(2)), false);
                let ask = || {
                    let opened = t.request(&apps[0], "hash", &both_dumps());
                    if let Some(lookup) = opened.lookup {
                        t.look_up(lookup);
                    }
                };
                if early {
                    ask();
                    waits(&t, &what);
                }
                assert_eq!(t.launch(APP, "1", &started), Status::Ok);
                if !early {
                    t.notices();
                    ask();
                }
                let notices = t.notices();
                assert!(!requested(&notices), "{what}");
                let (status, roms, _) = response(&notices);
                assert_eq!(status, want, "{what}");
                let given = if want == Status::Ok {
                    vec![started]
                } else {
                    vec![]
                };
                assert_eq!(roms, given, "{what}");
            }
        }
    }

    /// Don't allow needs the collection: while GameData1 fails the answer is `failed`, nothing is
    /// stored and the card stays. With no copy there it stores nothing and counts as a refusal.
    #[test]
    fn a_deny_that_cannot_be_looked_up_stays_open_and_one_without_a_copy_stores_nothing() {
        let (t, apps) = setup(&[(1, APP, "1"), (1, APP, "2")]);
        let opened = t.request(&apps[0], "hash", &hash("snes", &[sha1(1)]));
        t.notices();
        *t.gd.fail.lock().expect("fake") = Some(GameDataStatus::Failed);
        assert_eq!(t.answer(&opened.request, "deny", &[]), Status::Failed);
        assert_eq!((t.notices(), t.listed()), (vec![], 1), "still open");
        let counted = || {
            let inst = ("p1".to_owned(), crate::door::tests::scope_of(APP, "1"));
            handler(&mut t.door()).expect("roms").refused(&inst)
        };
        assert_eq!(counted(), 0, "an answer that did not go through");
        assert!(rows(&t).is_empty());
        *t.gd.fail.lock().expect("fake") = None;
        assert_eq!(t.answer(&opened.request, "deny", &[]), Status::Ok);
        assert_eq!(counted(), 1, "once");
        assert_eq!(rows(&t), [(rom_key(&sha1(1)), false)]);
        for _ in 0..MAX_REFUSALS {
            refused(&t, &apps[1], &[sha1(99)]);
        }
        assert_eq!(rows(&t).len(), 1, "nothing more stored");
        assert_eq!(ends(&t, &apps[1], &[sha1(99)]), ("cancelled", false));
    }

    /// ADR-064 holds for the whole record: the maker's update takes the covered dumps along, and
    /// another maker's app is asked about each.
    #[test]
    fn what_a_no_covers_goes_with_its_build() {
        let maker = Some("play:0123456789abcdef0123456789abcdef");
        let next = "0c".repeat(32);
        for (now, want) in [(maker, "cancelled"), (Some("remote:x"), "asks")] {
            let (t, apps) = setup(&[(1, APP, "1")]);
            t.library.installs(&[(APP, IMAGE_LAUNCH_COMMIT, maker)]);
            assert!(block_on(t.apps.read(&t.core)));
            refused(&t, &apps[0], &[sha1(1), sha1(99)]);
            t.library.installs(&[(APP, &next, now)]);
            assert!(block_on(t.apps.read(&t.core)));
            // The update is the installed build now: its instance would run `next`. Back to the
            // instance's own build, by the same maker, the record is judged once more.
            t.library.installs(&[(APP, IMAGE_LAUNCH_COMMIT, now)]);
            assert!(block_on(t.apps.read(&t.core)));
            for n in [1, 99] {
                let end = ends(&t, &apps[0], &[sha1(n)]);
                assert_eq!(end, (want, false), "{now:?} dump {n}");
            }
        }
    }

    // ---- the door's parts ----

    /// The ROM door registers its hooks only: no one key admits its interface.
    #[test]
    fn the_rom_interface_is_admitted_by_no_one_key() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        crate::door::tests::assert_hooks_only::<Roms>(
            &mut t.door(),
            &apps[0].caller(),
            INTERFACE,
            t.now,
        );
    }

    #[test]
    fn request_ids_are_opaque_and_distinct() {
        let mut ids = RequestIds::default();
        let (a, b) = (ids.next(), ids.next());
        assert_ne!(a, b);
        for id in [&a, &b] {
            assert!(valid_entry_id(id), "{id}");
        }
    }

    // ---- RUY-1798: OpenRomArt ----

    /// ADR-048 A33: which covers an instance gets. With no ROM grant `not-allowed` and no GameData1
    /// call; else the entries it may see that have art, in the order asked, each once with its
    /// token. One it may not see, a missing one, one without art and one that needs a system are
    /// left out alike: the same calls, and OpenArt is never asked for them.
    #[test]
    fn open_rom_art_answers_what_the_instance_may_see() {
        let (t, apps) = setup_before_records(&[(1, APP, "1"), (1, OTHER, "2")]);
        let (a, b) = (&apps[0], &apps[1]);
        t.gd.set_art(1, "c0ver1");
        t.gd.set_art(3, "c0ver3");
        for ids in [[entry(1)], [entry(99)]] {
            assert_eq!(t.art_at(a, &ids, 0).err(), Some(Status::NotAllowed));
        }
        assert_eq!(t.gd.calls(), 0, "no grant at all: GameData1 is not asked");

        // Entry 2 held, without art first. 1 has art but is not a's, 99 is not there.
        assert_eq!(t.launch(APP, "1", &entry(2)), Status::Ok);
        for id in [entry(1), entry(2), entry(99)] {
            let calls = t.gd.calls();
            let art = t.art_at(a, std::slice::from_ref(&id), 1).expect("served");
            assert_eq!(covers_of(&art), [], "{id}");
            assert_eq!(t.gd.calls() - calls, 1, "{id}: one ListEntries");
        }
        assert_eq!(t.art_opens(), 0);
        t.gd.set_art(2, "c0ver2");
        let ids = [entry(99), entry(2), entry(1), entry(2)];
        let art = t.art_at(a, &ids, 2).expect("its cover");
        assert_eq!(covers_of(&art), [(entry(2), "c0ver2".to_owned())]);
        assert_eq!((t.in_flight(), t.gd.live_fds()), (1, 1));
        let records = art.into_records();
        assert_eq!(records.len(), 1);
        assert_eq!((t.in_flight(), t.gd.live_fds()), (1, 1), "until it is sent");
        drop(records);
        assert_eq!((t.in_flight(), t.gd.live_fds()), (0, 0));

        // A system grant covers its system's entries, whichever way they are asked.
        t.set("p1", OTHER, "roms.snes", true);
        let art = t
            .art_at(b, &[entry(3), entry(2), entry(1)], 0)
            .expect("snes");
        let snes = [(2, "c0ver2"), (1, "c0ver1")].map(|(n, t)| (entry(n), t.to_owned()));
        assert_eq!(covers_of(&art), snes);
        drop(art);

        // GameData1's OpenArt would serve an entry that needs a system; no app learns of it.
        t.set("p1", OTHER, "roms.all", true);
        t.gd.needs_system(1);
        let art = t.art_at(b, &[entry(1), entry(3)], 1).expect("served");
        assert_eq!(covers_of(&art), [(entry(3), "c0ver3".to_owned())]);
        assert_eq!(
            t.gd.art_asked.lock().expect("fake").last(),
            Some(&vec![entry(3)])
        );
        assert_eq!(
            block_on(t.gd.open_art(&[entry(1)])).expect("found").len(),
            1
        );
    }

    /// 1 to 32 ids, counted with the repeats; none, more or a malformed one among good ones is
    /// `invalid-argument`: no fd, no seat, no GameData1 call.
    #[test]
    fn open_rom_art_takes_1_to_32_ids() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let a = &apps[0];
        t.set("p1", APP, "roms.all", true);
        let ids = t.covers("snes", 10, 33);
        let mut bad = ids[..3].to_vec();
        bad[1] = "../x".to_owned();
        for (n, ids) in [&[][..], &ids, &vec![entry(10); 33], &bad]
            .into_iter()
            .enumerate()
        {
            let answer = t.art_at(a, ids, n as u64);
            assert_eq!(answer.err(), Some(Status::InvalidArgument), "case {n}");
        }
        assert_eq!((t.gd.calls(), t.in_flight()), (0, 0));
        let calls = t.gd.calls();
        let art = t.art_at(a, &ids[..32], 5).expect("32");
        assert_eq!(art.covers().len(), 32);
        assert_eq!(
            t.gd.calls() - calls,
            2,
            "one ListEntries and one OpenArt for 32"
        );
    }

    /// A cover replaced after the app read its record comes under its new token, with the new
    /// bytes: the token is OpenArt's, never the listing's.
    #[test]
    fn a_cover_replaced_meanwhile_comes_with_its_new_token() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        t.set("p1", APP, "roms.all", true);
        t.gd.set_art(1, "0ld");
        let listed = t.list(&apps[0], "all").expect("listed");
        assert_eq!(listed[0]["art"].text(), Some("0ld"));
        t.gd.set_art(1, "new");
        let art = t.art_at(&apps[0], &[entry(1)], 0).expect("served");
        assert_eq!(covers_of(&art), [(entry(1), "new".to_owned())]);
    }

    /// RUY-1841: OpenRom and OpenRomArt know who the caller is, and count its call in its bucket,
    /// before they look at `id`: an oversized id from a caller that is no app is `not-an-app`, from
    /// an app `invalid-argument`, and a flood of them from an app is `rate-limited` after its
    /// burst, not `invalid-argument` for ever.
    #[test]
    fn open_rom_and_open_rom_art_identify_the_caller_before_the_id() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let a = &apps[0];
        let stranger = Caller {
            name: ":1.999",
            uid: Some(1001),
            pid: Some(1),
            pidfd: Some(1),
        };
        let long = "9".repeat(MAX_ROM_ID + 1);
        let open = |who: &Caller<'_>| {
            let entered = block_on(t.apps.enter(&t.core, who, Gate::ActiveProfile, t.now));
            entered
                .and_then(|who| block_on(open_rom(&t.core, &t.gd, &who, &long, 128)).map(drop))
                .expect_err("refused")
        };
        let art = |who: &Caller<'_>| {
            let ids = vec![long.clone()];
            let entered = block_on(t.apps.enter(&t.core, who, Gate::ActiveProfile, t.now));
            entered
                .and_then(|who| block_on(open_rom_art(&t.core, &t.gd, &who, ids)).map(drop))
                .expect_err("refused")
        };
        assert_eq!(open(&stranger), Status::NotAnApp);
        assert_eq!(art(&stranger), Status::NotAnApp);
        assert_eq!(open(&a.caller()), Status::InvalidArgument);
        assert_eq!(art(&a.caller()), Status::InvalidArgument);
        // Two calls so far counted in a's bucket; the rest of its burst, then the refusal.
        for _ in 2..crate::limits::CALLER_RATE.capacity {
            assert_eq!(open(&a.caller()), Status::InvalidArgument);
        }
        assert_eq!(open(&a.caller()), Status::RateLimited);
        assert_eq!(art(&a.caller()), Status::RateLimited);
        assert_eq!(t.gd.calls(), 0, "GameData1 was never asked");
    }

    /// GameData1's answer is not trusted as it comes (ADR-048 A33 point 7): an id not asked for, one
    /// twice, a token that is none, and any status but `ok` are `failed`, every fd closed.
    #[test]
    fn an_answer_of_gamedata1_that_was_not_asked_for_is_refused() {
        let (t, apps) = setup(&[(1, APP, "1")]);
        let a = &apps[0];
        t.set("p1", APP, "roms.all", true);
        t.gd.set_art(1, "c0ver1");
        t.gd.set_art(2, "c0ver2");
        let ids = [entry(1), entry(2)];
        let answer = |pairs: &[(u8, &str)]| {
            let pairs = pairs.iter().map(|(n, t)| (entry(*n), (*t).to_owned()));
            *t.gd.art_answer.lock().expect("fake") = Some(pairs.collect());
        };
        let wrong: [&[(u8, &str)]; 4] = [
            &[(1, "c0ver1"), (3, "c0ver3")],
            &[(1, "c0ver1"), (1, "c0ver1")],
            &[(1, "c0ver1"), (2, "")],
            &[(1, "Not/One"), (2, "c0ver2")],
        ];
        for (n, pairs) in wrong.into_iter().enumerate() {
            answer(pairs);
            let got = t.art_at(a, &ids, n as u64).err();
            assert_eq!(got, Some(Status::Failed), "{pairs:?}");
            assert_eq!((t.gd.live_fds(), t.in_flight()), (0, 0), "{pairs:?}");
        }
        answer(&[(2, "c0ver2"), (1, "c0ver1")]);
        let art = t.art_at(a, &ids, 5).expect("in another order");
        let asked = [(1, "c0ver1"), (2, "c0ver2")].map(|(n, t)| (entry(n), t.to_owned()));
        assert_eq!(covers_of(&art), asked, "the records follow the ids");
        drop(art);
        *t.gd.art_answer.lock().expect("fake") = None;

        for (n, gave) in GameDataStatus::ALL.into_iter().skip(1).enumerate() {
            *t.gd.art_fail.lock().expect("fake") = Some(gave);
            let got = t.art_at(a, &ids, 10 + n as u64).err();
            assert_eq!(got, Some(Status::Failed), "{gave:?}");
        }
        *t.gd.art_fail.lock().expect("fake") = None;
        *t.gd.fail.lock().expect("fake") = Some(GameDataStatus::Failed);
        let opens = t.art_opens();
        assert_eq!(t.art_at(a, &ids, 20).err(), Some(Status::Failed));
        assert_eq!(t.art_opens(), opens, "no lookup, no OpenArt");
        *t.gd.fail.lock().expect("fake") = None;
        assert_eq!((t.gd.live_fds(), t.in_flight()), (0, 0));
        assert!(t.art_at(a, &ids, 21).is_ok(), "the place was given back");
    }

    /// The grants are read again after OpenArt: what was withdrawn meanwhile is left out and its fd
    /// closed, what the instance holds another way stays. An instance that ended gets nothing.
    #[test]
    fn a_grant_withdrawn_during_the_art_call_hands_out_nothing() {
        let (t, apps) = setup_before_records(&[(1, APP, "1")]);
        let a = &apps[0];
        t.gd.set_art(1, "c0ver1");
        t.gd.set_art(3, "c0ver3");
        assert_eq!(t.launch(APP, "1", &entry(3)), Status::Ok);
        t.set("p1", APP, "roms.snes", true);
        let meanwhile = |f: fn(&mut Platform)| {
            let core = t.core.clone();
            *t.gd.on_open.lock().expect("fake") =
                Some(Box::new(move || f(&mut core.lock().expect("free"))));
        };
        meanwhile(|door| {
            let status = door.set_permission("p1", APP, "roms.snes", false, Manager::Root);
            assert_eq!(status, Status::Ok);
        });
        let art = t.art_at(a, &[entry(1), entry(3)], 0).expect("served");
        assert_eq!(covers_of(&art), [(entry(3), "c0ver3".to_owned())]);
        assert_eq!((t.gd.live_fds(), t.in_flight()), (1, 1));
        drop(art);

        meanwhile(|door| {
            handler(door)
                .expect("served")
                .end_where(|_| true, EndedBy::Instance)
        });
        assert_eq!(t.art_at(a, &[entry(3)], 1).err(), Some(Status::Failed));
        assert_eq!((t.gd.live_fds(), t.in_flight()), (0, 0));
    }

    /// ADR-048 A33 point 5: one art call in flight per instance, whichever connection asks; its
    /// OpenRom has a place of its own, and each works during the other.
    #[test]
    fn a_second_art_call_is_busy_and_open_rom_is_not() {
        let (t, apps) = setup_before_records(&[(1, APP, "1"), (1, APP, "1"), (1, APP, "2")]);
        t.set("p1", APP, "roms.all", true);
        let ids = t.covers("snes", 10, 2);
        let first = t.art_at(&apps[0], &ids, 0).expect("served").into_records();
        for a in &apps[..2] {
            assert_eq!(t.art_at(a, &ids, 0).err(), Some(Status::Busy));
        }
        assert!(t.art_at(&apps[2], &ids, 0).is_ok(), "another instance");
        let rom = t.open(&apps[1], &entry(1)).expect("its OpenRom works");
        assert_eq!(t.open(&apps[0], &entry(1)).err(), Some(Status::Busy));
        drop(first);
        assert!(t.art_at(&apps[0], &ids, 1).is_ok(), "during its OpenRom");
        drop(rom);
        assert_eq!((t.in_flight(), t.gd.live_fds()), (0, 0));
    }

    /// ADR-048 A33 point 5: covers hold at most 128 of the 512 fds. A call that does not fit whole
    /// is `rate-limited`, reserves nothing and asks GameData1 nothing; a set of 128 still opens
    /// then. What the ROMs hold counts for the covers too.
    #[test]
    fn covers_hold_at_most_128_fds_and_never_keep_a_rom_from_opening() {
        let (t, apps) = five_instances_with_roms_all();
        let ids = t.covers("snes", 10, 32);
        let mut art: Vec<_> = (0..4)
            .map(|n| {
                t.art_at(&apps[n], &ids[usize::from(n == 3)..], 0)
                    .expect("fits")
            })
            .collect();
        assert_eq!(t.in_flight(), 127);
        let calls = t.gd.calls();
        assert_eq!(
            t.art_at(&apps[4], &ids[..2], 0).err(),
            Some(Status::RateLimited),
            "one of the two would fit"
        );
        assert_eq!((t.in_flight(), t.gd.calls()), (127, calls), "nothing done");
        let last = t.art_at(&apps[4], &ids[..1], 1).expect("the 128th");
        let psx = entry(4);
        let mut sets: Vec<_> = (0..3)
            .map(|n| t.open(&apps[n], &psx).expect("a set of 128"))
            .collect();
        assert_eq!((t.in_flight(), t.gd.live_fds()), (512, 512));
        assert_eq!(t.open(&apps[3], &psx).err(), Some(Status::RateLimited));

        // The 512 bound the covers as well: 32 of them gone, a fourth set does not fit, but 32
        // other covers do.
        drop((art.remove(0), last));
        assert_eq!(t.in_flight(), 479);
        art.push(t.art_at(&apps[0], &ids, 1).expect("fits"));
        assert_eq!((t.in_flight(), t.gd.live_fds()), (511, 511));
        drop(sets.pop());
        assert_eq!(t.in_flight(), 383);
        drop((art, sets));
        assert_eq!((t.in_flight(), t.gd.live_fds()), (0, 0));
    }

    /// The two bounds of a seat apart (the calls above reach 512 only with covers at 128 or less).
    #[test]
    fn a_seat_counts_covers_within_both_bounds() {
        let flights = Flights::default();
        let seat = |kind, n: usize| {
            flights
                .seat(kind, &("p1".to_owned(), n.to_string()))
                .expect("free")
        };
        let mut roms = seat(Kind::Rom, 1);
        assert!(roms.carry(MAX_FDS_IN_FLIGHT - 10));
        let mut art = seat(Kind::Art, 1);
        assert!(!art.carry(11), "past the 512");
        assert!(art.carry(10));
        drop(roms);
        assert!(!art.carry(MAX_ART_FDS - 9), "past the 128");
        assert!(art.carry(MAX_ART_FDS - 10));
        art.settle(1);
        assert_eq!(flights.fds(), 1);
        assert!(seat(Kind::Art, 2).carry(MAX_ART_FDS - 1), "given back");
        drop(art);
        assert_eq!(flights.fds(), 0);
    }
}
