//! Profile service logic behind org.ruyaos.Profiles1 (api/dbus/org.ruyaos.Profiles1.xml).
//! Time is passed in so lockout behaviour is testable.

use std::collections::BTreeMap;
use std::io;
use std::time::{Duration, Instant};

use argon2::password_hash::rand_core::{OsRng, RngCore};
use ruya_ids::{plain_char, user_of};
use ruya_looks::Looks;

use crate::accounts::{AccountKind, Accounts, GUEST_UIDS};
use crate::lockout::{Gate, Lockout};
use crate::pin;
use crate::store::{Guest, Profile, Role, Store};

/// Stable status strings of the D-Bus API.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    WrongPin,
    LockedOut,
    PinRequired,
    UnknownProfile,
    NotAllowed,
    Invalid,
    /// Another kept profile has the name, whatever the case.
    NameTaken,
    Failed,
    /// CreateGuest: every guest uid has been handed out once.
    Full,
}

impl Status {
    /// Every status, in the contract's order (its header lists the same, `tests/contract.rs`).
    pub const ALL: [Status; 10] = [
        Status::Ok,
        Status::WrongPin,
        Status::LockedOut,
        Status::PinRequired,
        Status::UnknownProfile,
        Status::NotAllowed,
        Status::Invalid,
        Status::NameTaken,
        Status::Failed,
        Status::Full,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::WrongPin => "wrong-pin",
            Status::LockedOut => "locked-out",
            Status::PinRequired => "pin-required",
            Status::UnknownProfile => "unknown-profile",
            Status::NotAllowed => "not-allowed",
            Status::Invalid => "invalid",
            Status::NameTaken => "name-taken",
            Status::Failed => "failed",
            Status::Full => "full",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Outcome {
    pub status: Status,
    pub attempts_left: u32,
    pub retry_after: Duration,
}

impl Outcome {
    fn of(status: Status) -> Outcome {
        Outcome {
            status,
            attempts_left: 0,
            retry_after: Duration::ZERO,
        }
    }
}

/// The answer of `create_guest`: id and number are set on `Ok` only.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GuestOutcome {
    pub status: Status,
    pub id: String,
    pub number: u32,
}

impl GuestOutcome {
    fn of(status: Status) -> GuestOutcome {
        GuestOutcome {
            status,
            id: String::new(),
            number: 0,
        }
    }
}

/// Temporary guests at once: four seats (RUY-121), and player 1 is a profile.
pub const MAX_GUESTS: u32 = 3;

/// The most taken ids one create skips before it answers `failed` (RUY-1347): the store is behind
/// the Unix users only by what an older install or half-made creates left, never by this many.
const MAX_SKIPPED_IDS: u32 = 1000;

const MAX_NAME_CHARS: usize = 32;
const MAX_PLAYER_NAME_CHARS: usize = 16;

/// An `a{sv}` argument: each key with its text, `None` for a value that is no string.
pub type Fields = BTreeMap<String, Option<String>>;

/// What CreateProfile and UpdateProfile set of a profile: the keys the caller gave, checked.
#[derive(Debug, Default)]
struct Choices {
    name: Option<String>,
    player_name: Option<String>,
    avatar: Option<String>,
    color: Option<String>,
}

impl Choices {
    /// `None` when a key is no choice ("role" too), a value is no string or a value breaks its rule.
    fn read(fields: &Fields, looks: &Looks) -> Option<Choices> {
        let mut choices = Choices::default();
        for (key, value) in fields {
            let value = value.as_deref()?;
            match key.as_str() {
                "name" => choices.name = Some(person_name(value, 1, MAX_NAME_CHARS)?),
                "player_name" => {
                    choices.player_name = Some(person_name(value, 0, MAX_PLAYER_NAME_CHARS)?);
                }
                "avatar" if value.is_empty() || looks.has_avatar(value) => {
                    choices.avatar = Some(value.to_owned());
                }
                "color" if looks.has_color(value) => choices.color = Some(value.to_owned()),
                _ => return None,
            }
        }
        Some(choices)
    }
}

/// A name as it is stored: trimmed, `min` to `max` characters, every one of them
/// `ruya_ids::plain_char` and none that ends a line, only sets a direction or shows nothing. What an
/// emoji is joined with is kept, but is no name alone.
fn person_name(given: &str, min: usize, max: usize) -> Option<String> {
    let name = given.trim();
    let fits = (min..=max).contains(&name.chars().count());
    let plain = name.chars().all(|c| {
        plain_char(c)
            && !matches!(
                c,
                '\u{2028}' | '\u{2029}' | '\u{200e}' | '\u{200f}' | '\u{061c}'
            )
            && !shows_nothing(c)
    });
    let seen = name.is_empty() || !name.chars().all(|c| is_joiner(c) || c.is_whitespace());
    (fits && plain && seen).then(|| name.to_owned())
}

/// The zero-width non-joiner (Persian spells with it), the zero-width joiner and the two variation
/// selectors that choose a text or an emoji picture: they shape what stands next to them.
fn is_joiner(c: char) -> bool {
    matches!(c, '\u{200c}' | '\u{200d}' | '\u{fe0e}' | '\u{fe0f}')
}

/// A character without a picture that is no space to Unicode either: two names that differ in it look
/// the same, and one made of it looks empty. (Unicode's Default_Ignorable_Code_Point without
/// `is_joiner`, and the blank Braille pattern.)
fn shows_nothing(c: char) -> bool {
    matches!(c,
        '\u{00ad}' | '\u{034f}' | '\u{115f}'..='\u{1160}' | '\u{17b4}'..='\u{17b5}'
        | '\u{180b}'..='\u{180f}' | '\u{200b}' | '\u{2060}'..='\u{206f}'
        | '\u{2800}' | '\u{3164}' | '\u{fe00}'..='\u{fe0d}' | '\u{feff}' | '\u{ffa0}'
        | '\u{fff0}'..='\u{fffb}' | '\u{1bca0}'..='\u{1bca3}' | '\u{1d173}'..='\u{1d17a}'
        | '\u{e0000}'..='\u{e0fff}')
}

/// What two names that differ in case only (or in joiners, which do not make a name another) have in
/// common. The console speaks Turkish too, where i has a dotted and a dotless capital: all four are
/// one letter here.
fn caseless(name: &str) -> String {
    let seen: String = name.chars().filter(|c| !is_joiner(*c)).collect();
    seen.trim()
        .chars()
        .flat_map(char::to_uppercase)
        .map(|c| if c == 'İ' { 'I' } else { c })
        .flat_map(char::to_lowercase)
        .collect()
}

/// One of `all` that is not in `used`, at random; any of them when all are used, "" when there is none.
fn random_look<'a>(all: impl Iterator<Item = &'a str>, used: &[&str]) -> String {
    let all: Vec<&str> = all.collect();
    let free: Vec<&str> = all
        .iter()
        .copied()
        .filter(|id| !used.contains(id))
        .collect();
    let from = if free.is_empty() { all } else { free };
    let mut bytes = [0; 4];
    // Without random bytes it is the first one: a look is no secret.
    let _ = OsRng.try_fill_bytes(&mut bytes);
    let at = u32::from_ne_bytes(bytes) as usize;
    from.get(at % from.len().max(1))
        .map_or_else(String::new, |id| (*id).to_owned())
}

pub struct ProfileService<A: Accounts> {
    store: Store,
    lockout: Lockout,
    accounts: A,
    looks: Looks,
    active: Option<String>,
}

impl<A: Accounts> ProfileService<A> {
    /// Starts the service on a store. Temporary guests left by an earlier run (a crash, a power
    /// cut) belong to no session any more: they are wiped here.
    pub fn new(store: Store, accounts: A, looks: Looks) -> Self {
        let mut svc = ProfileService {
            store,
            lockout: Lockout::default(),
            accounts,
            looks,
            active: None,
        };
        svc.wipe_guests();
        svc
    }

    /// The kept profiles; temporary guests are never among them (`guests`).
    pub fn profiles(&self) -> &[Profile] {
        self.store.profiles()
    }

    /// A profile's avatar as every reader gets it: its id, "" for the letter.
    pub fn avatar_of<'a>(&self, profile: &'a Profile) -> &'a str {
        self.looks.avatar_or_letter(&profile.avatar)
    }

    /// A profile's colour as every reader gets it: its id, the first one for a stored one that the
    /// catalogue does not have.
    pub fn color_of<'a>(&'a self, profile: &'a Profile) -> &'a str {
        self.looks.color_or_first(&profile.color)
    }

    /// Whether another kept profile than `id` has this name, whatever the case.
    fn name_taken(&self, name: &str, id: &str) -> bool {
        let wanted = caseless(name);
        let mut others = self.store.profiles().iter().filter(|p| p.id != id);
        others.any(|p| caseless(&p.name) == wanted)
    }

    /// The live temporary guests, by number.
    pub fn guests(&self) -> Vec<&Guest> {
        let mut guests: Vec<&Guest> = self.store.guests().iter().collect();
        guests.sort_by_key(|g| g.number);
        guests
    }

    fn is_guest(&self, id: &str) -> bool {
        self.store.guest(id).is_some()
    }

    pub fn active(&self) -> Option<&str> {
        self.active.as_deref()
    }

    /// The single place PINs are checked; every failure counts towards lockout.
    fn authenticate(&mut self, id: &str, given: &str, now: Instant) -> Outcome {
        let Some(profile) = self.store.get(id) else {
            return Outcome::of(Status::UnknownProfile);
        };
        let Some(hash) = profile.pin_hash.clone() else {
            return Outcome::of(Status::Ok);
        };
        if let Gate::Locked(retry_after) = self.lockout.check(id, now) {
            return Outcome {
                status: Status::LockedOut,
                attempts_left: 0,
                retry_after,
            };
        }
        if given.is_empty() {
            return Outcome {
                status: Status::PinRequired,
                attempts_left: self.lockout.attempts_left(id),
                retry_after: Duration::ZERO,
            };
        }
        if pin::verify(given, &hash) {
            self.lockout.succeed(id);
            return Outcome::of(Status::Ok);
        }
        let attempts_left = self.lockout.fail(id, now);
        match self.lockout.check(id, now) {
            Gate::Locked(retry_after) => Outcome {
                status: Status::LockedOut,
                attempts_left: 0,
                retry_after,
            },
            Gate::Open => Outcome {
                status: Status::WrongPin,
                attempts_left,
                retry_after: Duration::ZERO,
            },
        }
    }

    /// A temporary guest only joins (ADR-017 point 7): it never becomes the active profile.
    /// A switch to another profile ends the session, and with it every temporary guest.
    pub fn switch_to(&mut self, id: &str, given_pin: &str, now: Instant) -> Outcome {
        if self.is_guest(id) {
            return Outcome::of(Status::NotAllowed);
        }
        let outcome = self.authenticate(id, given_pin, now);
        if outcome.status == Status::Ok {
            if self.active.as_deref() != Some(id) {
                // A guest whose wipe fails stays recorded into the new session; the next Lock
                // (or start-up) wipes it again.
                self.wipe_guests();
            }
            self.active = Some(id.to_owned());
        }
        outcome
    }

    /// Checks a profile's PIN like `switch_to` (the same lockout) and changes nothing: a player
    /// who joins the session is signed in without becoming the active profile.
    pub fn verify_pin(&mut self, id: &str, given_pin: &str, now: Instant) -> Outcome {
        if self.is_guest(id) {
            return Outcome::of(Status::NotAllowed);
        }
        self.authenticate(id, given_pin, now)
    }

    /// Back to the picker: the session ends, and every temporary guest is wiped.
    pub fn lock(&mut self) {
        self.active = None;
        self.wipe_guests();
    }

    /// Makes a temporary guest for the signed-in session. Its uid is the lowest one in
    /// `GUEST_UIDS` never handed out before and not in use; the counter is saved before the
    /// user is made, so a uid is never handed out twice, even after a failure.
    pub fn create_guest(&mut self) -> GuestOutcome {
        let live = self.store.guests();
        if self.active.is_none() || live.len() >= MAX_GUESTS as usize {
            return GuestOutcome::of(Status::NotAllowed);
        }
        let Some(number) = (1..=MAX_GUESTS).find(|n| live.iter().all(|g| g.number != *n)) else {
            return GuestOutcome::of(Status::NotAllowed);
        };
        let mut uid = self.store.next_guest_uid(*GUEST_UIDS.start());
        loop {
            if !GUEST_UIDS.contains(&uid) {
                eprintln!(
                    "ruya-profiles: CreateGuest -> full (guest uids {}-{} are used up)",
                    GUEST_UIDS.start(),
                    GUEST_UIDS.end()
                );
                return GuestOutcome::of(Status::Full);
            }
            match self.accounts.id_in_use(uid) {
                Ok(false) => break,
                Ok(true) => uid += 1,
                Err(err) => {
                    eprintln!("ruya-profiles: CreateGuest -> failed (uid {uid}: {err})");
                    return GuestOutcome::of(Status::Failed);
                }
            }
        }
        // The id, the uid and the guest record are saved before the user exists: a crash between
        // the two leaves a record the start-up wipe finds (a missing user counts as wiped).
        let mut retried = false;
        loop {
            if !self.skip_taken_ids("CreateGuest") {
                return GuestOutcome::of(Status::Failed);
            }
            let id = self.store.reserve_id();
            self.store.set_next_guest_uid(uid + 1);
            let colors = self.looks.colors();
            let nth = self.store.profiles().len() + number as usize - 1;
            let color = colors
                .get(nth % colors.len().max(1))
                .map_or_else(String::new, |c| c.value.clone());
            self.store.insert_guest(Guest {
                id: id.clone(),
                avatar: color,
                number,
                uid,
            });
            if let Err(err) = self.store.save() {
                eprintln!("ruya-profiles: CreateGuest -> failed (store: {err})");
                self.store.remove_guest(&id);
                return GuestOutcome::of(Status::Failed);
            }
            match self.accounts.create(&id, AccountKind::Guest { uid }) {
                Ok(()) => {
                    eprintln!("ruya-profiles: CreateGuest {id} uid {uid} number {number} -> ok");
                    return GuestOutcome {
                        status: Status::Ok,
                        id,
                        number,
                    };
                }
                // The name was taken after the check (a race): nothing was made and the user is
                // not ours, so only the record goes (a wipe would never remove that user); the
                // next id, once. The uid was not used: it goes with the next id.
                Err(err) if err.kind() == io::ErrorKind::AlreadyExists => {
                    eprintln!("ruya-profiles: CreateGuest {id} uid {uid}: {err}");
                    self.store.remove_guest(&id);
                    if let Err(err) = self.store.save() {
                        eprintln!("ruya-profiles: CreateGuest: dropping the record of {id}: {err}");
                    }
                    if retried {
                        eprintln!("ruya-profiles: CreateGuest -> failed (two names were taken)");
                        return GuestOutcome::of(Status::Failed);
                    }
                    retried = true;
                }
                Err(err) => {
                    eprintln!("ruya-profiles: CreateGuest {id} uid {uid} -> failed ({err})");
                    // Wipes the half-made user and the record; if that fails too the record stays
                    // and the next wipe tries again.
                    if self.remove_guest(&id) != Status::Ok {
                        eprintln!(
                            "ruya-profiles: the half-made guest {id} stays recorded for the next wipe"
                        );
                    }
                    return GuestOutcome::of(Status::Failed);
                }
            }
        }
    }

    /// Moves the id counter past every id whose Unix user exists already (RUY-1347): the counter
    /// and the users disagree after an older install or a create whose store write failed, and
    /// useradd refuses a taken name. A skipped id is never handed out (ids are never reused).
    /// False (logged) when the user database cannot be asked or `MAX_SKIPPED_IDS` are taken.
    fn skip_taken_ids(&mut self, method: &str) -> bool {
        for _ in 0..MAX_SKIPPED_IDS {
            let id = self.store.peek_next_id();
            match self.accounts.user_exists(&id) {
                Ok(false) => return true,
                Ok(true) => {
                    eprintln!(
                        "ruya-profiles: {method}: skipped the id {id}, its user {} exists",
                        user_of(&id)
                    );
                    self.store.reserve_id();
                }
                Err(err) => {
                    eprintln!(
                        "ruya-profiles: {method} -> failed (looking up {}: {err})",
                        user_of(&id)
                    );
                    return false;
                }
            }
        }
        eprintln!("ruya-profiles: {method} -> failed (the next {MAX_SKIPPED_IDS} ids are taken)");
        false
    }

    /// Wipes one temporary guest: its record, its Unix user and its home. A regular profile is
    /// never removed here (`unknown-profile`). Like `delete_profile`, the store is saved first
    /// and a failed removal of the user puts the guest back.
    pub fn remove_guest(&mut self, id: &str) -> Status {
        let Some((index, guest)) = self.store.remove_guest(id) else {
            return Status::UnknownProfile;
        };
        if self.store.save().is_err() {
            self.store.restore_guest(index, guest);
            return Status::Failed;
        }
        if let Err(err) = self.accounts.remove_guest(id, guest.uid) {
            eprintln!("ruya-profiles: removing guest {id}: {err}");
            self.store.restore_guest(index, guest);
            let _ = self.store.save();
            return Status::Failed;
        }
        Status::Ok
    }

    /// Wipes every temporary guest (session end, service start). A guest whose user cannot be
    /// removed stays listed, so the next wipe tries again.
    fn wipe_guests(&mut self) {
        let ids: Vec<String> = self.store.guests().iter().map(|g| g.id.clone()).collect();
        for id in ids {
            let status = self.remove_guest(&id);
            eprintln!("ruya-profiles: wipe guest {id} -> {}", status.as_str());
        }
    }

    /// `profile` holds "name" and "role", and any other of the choices. Returns the outcome (status
    /// plus attempts left / retry time after a failed admin PIN) and the new id on success.
    pub fn create_profile(
        &mut self,
        admin_id: &str,
        admin_pin: &str,
        profile: &Fields,
        new_pin: &str,
        now: Instant,
    ) -> (Outcome, Option<String>) {
        let first_boot = self.store.profiles().is_empty();
        let mut fields = profile.clone();
        let role = fields.remove("role").flatten();
        let Some(role) = role.as_deref().and_then(Role::parse) else {
            return (Outcome::of(Status::Invalid), None);
        };
        // RUY-716: no new kept guests; temporary guests come from "Who's playing?". Guest-role
        // profiles stored before this still load, rename and delete.
        if role == Role::Guest {
            return (Outcome::of(Status::NotAllowed), None);
        }
        let Some(choices) = Choices::read(&fields, &self.looks) else {
            return (Outcome::of(Status::Invalid), None);
        };
        let Some(name) = choices.name else {
            return (Outcome::of(Status::Invalid), None);
        };
        // Admins must have a PIN; others may (a guest never gets here: the early return above).
        let pin_ok = if role == Role::Admin {
            pin::is_valid(new_pin)
        } else {
            new_pin.is_empty() || pin::is_valid(new_pin)
        };
        if !pin_ok {
            return (Outcome::of(Status::Invalid), None);
        }

        if first_boot {
            if role != Role::Admin {
                return (Outcome::of(Status::NotAllowed), None);
            }
        } else {
            if self.store.get(admin_id).map(|p| p.role) != Some(Role::Admin) {
                return (Outcome::of(Status::NotAllowed), None);
            }
            let auth = self.authenticate(admin_id, admin_pin, now);
            if auth.status != Status::Ok {
                return (auth, None);
            }
        }
        if self.name_taken(&name, "") {
            return (Outcome::of(Status::NameTaken), None);
        }

        let pin_hash = if new_pin.is_empty() {
            None
        } else {
            match pin::hash(new_pin) {
                Ok(h) => Some(h),
                Err(_) => return (Outcome::of(Status::Failed), None),
            }
        };

        let mut retried = false;
        let id = loop {
            if !self.skip_taken_ids("CreateProfile") {
                return (Outcome::of(Status::Failed), None);
            }
            let id = self.store.peek_next_id();
            match self.accounts.create(&id, AccountKind::Regular) {
                Ok(()) => break id,
                // The name was taken after the check (a race): the next id, once.
                Err(err) if err.kind() == io::ErrorKind::AlreadyExists && !retried => {
                    eprintln!("ruya-profiles: CreateProfile {id}: {err}; trying the next id");
                    self.store.reserve_id();
                    retried = true;
                }
                Err(err) => {
                    eprintln!("ruya-profiles: CreateProfile {id} -> failed ({err})");
                    return (Outcome::of(Status::Failed), None);
                }
            }
        };
        let avatar = choices.avatar.unwrap_or_else(|| {
            let used: Vec<&str> = self.profiles().iter().map(|p| self.avatar_of(p)).collect();
            random_look(self.looks.avatars().iter().map(|a| a.id.as_str()), &used)
        });
        let color = choices.color.unwrap_or_else(|| {
            let used: Vec<&str> = self.profiles().iter().map(|p| self.color_of(p)).collect();
            random_look(self.looks.colors().iter().map(|c| c.id.as_str()), &used)
        });
        self.store.insert(Profile {
            id: String::new(),
            name,
            player_name: choices.player_name.unwrap_or_default(),
            avatar,
            color,
            role,
            pin_hash,
        });
        if self.store.save().is_err() {
            // Nobody has it, so the same name can be tried again. Its Unix user stays: the id is used up,
            // and a file that was written in spite of the error must not name a missing user.
            self.store.remove(&id);
            return (Outcome::of(Status::Failed), None);
        }
        (Outcome::of(Status::Ok), Some(id))
    }

    /// Like `create_profile`, the outcome carries attempts left / retry time for a wrong old PIN.
    pub fn set_pin(&mut self, id: &str, old_pin: &str, new_pin: &str, now: Instant) -> Outcome {
        if self.is_guest(id) {
            return Outcome::of(Status::NotAllowed);
        }
        let Some(role) = self.store.get(id).map(|p| p.role) else {
            return Outcome::of(Status::UnknownProfile);
        };
        let allowed = match role {
            Role::Admin => pin::is_valid(new_pin),
            Role::Guest => false,
            Role::Standard => new_pin.is_empty() || pin::is_valid(new_pin),
        };
        if !allowed {
            return Outcome::of(Status::Invalid);
        }
        let auth = self.authenticate(id, old_pin, now);
        if auth.status != Status::Ok {
            return auth;
        }
        let hash = if new_pin.is_empty() {
            None
        } else {
            match pin::hash(new_pin) {
                Ok(h) => Some(h),
                Err(_) => return Outcome::of(Status::Failed),
            }
        };
        self.store.get_mut(id).expect("checked above").pin_hash = hash;
        match self.store.save() {
            Ok(()) => Outcome::of(Status::Ok),
            Err(_) => Outcome::of(Status::Failed),
        }
    }

    /// Changes what a person chose, all of `changes` or nothing. No PIN (owner, 2026-12-27): who asks
    /// is the active profile, which only this service sets. It may change itself unless it is a guest
    /// role, and an admin may change every kept profile.
    pub fn update_profile(&mut self, id: &str, changes: &Fields) -> Status {
        let Some(actor) = self.active.as_deref().and_then(|id| self.store.get(id)) else {
            return Status::NotAllowed;
        };
        let allowed = match actor.role {
            Role::Admin => !self.is_guest(id),
            Role::Standard => actor.id == id,
            Role::Guest => false,
        };
        if !allowed {
            return Status::NotAllowed;
        }
        let Some(old) = self.store.get(id).cloned() else {
            return Status::UnknownProfile;
        };
        if changes.is_empty() {
            return Status::Invalid;
        }
        let Some(choices) = Choices::read(changes, &self.looks) else {
            return Status::Invalid;
        };
        if choices
            .name
            .as_deref()
            .is_some_and(|name| self.name_taken(name, id))
        {
            return Status::NameTaken;
        }
        let new = Profile {
            name: choices.name.unwrap_or_else(|| old.name.clone()),
            player_name: choices
                .player_name
                .unwrap_or_else(|| old.player_name.clone()),
            avatar: choices.avatar.unwrap_or_else(|| old.avatar.clone()),
            color: choices.color.unwrap_or_else(|| old.color.clone()),
            ..old.clone()
        };
        self.store.replace(new);
        if self.store.save().is_err() {
            self.store.replace(old);
            return Status::Failed;
        }
        Status::Ok
    }

    /// Checks that `admin_id` is an admin and the PIN is right, and changes nothing. The shell
    /// asks before it starts an action of its own that needs an admin (a system rollback).
    /// Counts towards the shared lockout like every other PIN check. An admin without a PIN
    /// proves nothing about who asks, so it approves nothing.
    pub fn verify_admin(&mut self, admin_id: &str, admin_pin: &str, now: Instant) -> Outcome {
        let approves = |p: &Profile| p.role == Role::Admin && p.pin_hash.is_some();
        if !self.store.get(admin_id).is_some_and(approves) {
            return Outcome::of(Status::NotAllowed);
        }
        self.authenticate(admin_id, admin_pin, now)
    }

    /// Admin only. Refused for the last admin and for the active profile. The Unix user goes
    /// first: if that fails the store is untouched.
    pub fn delete_profile(
        &mut self,
        admin_id: &str,
        admin_pin: &str,
        id: &str,
        now: Instant,
    ) -> Outcome {
        if self.is_guest(id) {
            return Outcome::of(Status::NotAllowed);
        }
        let Some(target_role) = self.store.get(id).map(|p| p.role) else {
            return Outcome::of(Status::UnknownProfile);
        };
        if self.store.get(admin_id).map(|p| p.role) != Some(Role::Admin) {
            return Outcome::of(Status::NotAllowed);
        }
        let auth = self.authenticate(admin_id, admin_pin, now);
        if auth.status != Status::Ok {
            return auth;
        }
        let admins = self
            .store
            .profiles()
            .iter()
            .filter(|p| p.role == Role::Admin)
            .count();
        if self.active.as_deref() == Some(id) || (target_role == Role::Admin && admins <= 1) {
            return Outcome::of(Status::NotAllowed);
        }
        // The store is saved before `userdel`: if saving fails nothing has changed; if `userdel`
        // fails the profile is put back. A Unix user left over after a double failure is harmless
        // (ids are never reused, its shell is nologin).
        let Some((index, profile)) = self.store.remove(id) else {
            return Outcome::of(Status::UnknownProfile);
        };
        if self.store.save().is_err() {
            self.store.restore(index, profile);
            return Outcome::of(Status::Failed);
        }
        if self.accounts.remove(id).is_err() {
            self.store.restore(index, profile);
            let _ = self.store.save();
            return Outcome::of(Status::Failed);
        }
        self.lockout.succeed(id);
        Outcome::of(Status::Ok)
    }
}

/// The journal line of one profile call (`method` names it): the profile id and the status the
/// reply carries. It takes no PIN, so no PIN (nor its length) can reach the log. The id is the
/// caller's string: control characters are replaced so a call cannot forge a log line.
pub fn call_line(method: &str, id: &str, outcome: &Outcome) -> String {
    let id: String = id
        .chars()
        .map(|c| if c.is_control() { '?' } else { c })
        .collect();
    format!(
        "ruya-profiles: {method} {id} -> {}",
        outcome.status.as_str()
    )
}

/// The journal line of one `SwitchTo` call (RUY-547).
pub fn switch_line(id: &str, outcome: &Outcome) -> String {
    call_line("SwitchTo", id, outcome)
}

/// The journal line of one `VerifyPin` call: like `switch_line`, never the PIN.
pub fn verify_line(id: &str, outcome: &Outcome) -> String {
    call_line("VerifyPin", id, outcome)
}

/// The journal line of one `DeleteProfile` call (RUY-717): the deleted profile's id, no PIN.
pub fn delete_line(id: &str, outcome: &Outcome) -> String {
    call_line("DeleteProfile", id, outcome)
}

/// The journal line of one `UpdateProfile` call (RUY-74): the changed profile's id, none of its names.
pub fn update_line(id: &str, status: Status) -> String {
    call_line("UpdateProfile", id, &Outcome::of(status))
}

/// The journal line of one `Lock` call.
pub fn lock_line() -> &'static str {
    "ruya-profiles: Lock -> ok"
}

/// Whether `CreateGuest` changed the guest list the shell shows: on `ok`, and also when a failed
/// `useradd` and its failed cleanup left the half-made guest recorded and listed.
pub fn create_guest_changed(status: Status, before: &[String], after: &[String]) -> bool {
    status == Status::Ok || before != after
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::accounts::NoAccounts;
    use crate::lockout::{FIRST_LOCKOUT, FREE_ATTEMPTS};

    #[test]
    fn delete_line_names_the_profile_and_status_and_cannot_be_forged() {
        let ok = Outcome::of(Status::Ok);
        assert_eq!(
            delete_line("p2", &ok),
            "ruya-profiles: DeleteProfile p2 -> ok"
        );
        let failed = Outcome::of(Status::Failed);
        assert_eq!(
            delete_line("p2", &failed),
            "ruya-profiles: DeleteProfile p2 -> failed"
        );
        assert_eq!(
            update_line("p2", Status::NameTaken),
            "ruya-profiles: UpdateProfile p2 -> name-taken"
        );
        let forged = delete_line("p2\nruya-profiles: Lock -> ok", &ok);
        assert!(!forged.contains('\n'));
    }

    #[test]
    fn journal_lines_name_the_profile_and_status_and_never_the_pin() {
        let mut f = fixture();
        let wrong = f.svc.switch_to("p1", "9876", f.now);
        let line = switch_line("p1", &wrong);
        assert_eq!(line, "ruya-profiles: SwitchTo p1 -> wrong-pin");
        let right = f.svc.switch_to("p1", "1234", f.now);
        let line = switch_line("p1", &right);
        assert_eq!(line, "ruya-profiles: SwitchTo p1 -> ok");
        assert!(!line.contains("1234") && !line.contains("9876"));
        assert_eq!(
            switch_line("a\nb", &wrong),
            "ruya-profiles: SwitchTo a?b -> wrong-pin"
        );
        assert_eq!(lock_line(), "ruya-profiles: Lock -> ok");
    }

    /// A catalogue of its own: two avatars and three colours.
    fn looks() -> Looks {
        let color = |id: &str, value: &str| format!("[[color]]\nid = {id:?}\nvalue = {value:?}\n");
        let avatar = |id: &str| format!("[[avatar]]\nid = {id:?}\n");
        let text = [
            color("red", "#c8372b"),
            color("green", "#2e7d3a"),
            color("blue", "#3a5bd9"),
            avatar("robot"),
            avatar("rocket"),
        ];
        Looks::parse(&text.concat()).unwrap()
    }

    fn fields(entries: &[(&str, &str)]) -> Fields {
        let own = |(k, v): &(&str, &str)| ((*k).to_owned(), Some((*v).to_owned()));
        entries.iter().map(own).collect()
    }

    impl<A: Accounts> ProfileService<A> {
        /// `create_profile` with a name and a role only.
        fn create(
            &mut self,
            admin_id: &str,
            admin_pin: &str,
            name: &str,
            role: &str,
            new_pin: &str,
            now: Instant,
        ) -> (Outcome, Option<String>) {
            let profile = fields(&[("name", name), ("role", role)]);
            self.create_profile(admin_id, admin_pin, &profile, new_pin, now)
        }

        fn update(&mut self, id: &str, changes: &[(&str, &str)]) -> Status {
            self.update_profile(id, &fields(changes))
        }

        fn profile(&self, id: &str) -> Profile {
            self.store.get(id).unwrap().clone()
        }
    }

    struct Fixture {
        dir: tempfile::TempDir,
        svc: ProfileService<NoAccounts>,
        now: Instant,
    }

    /// Admin "p1" (PIN 1234) and standard "p2" without PIN.
    fn fixture() -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        let mut svc = ProfileService::new(store, NoAccounts, looks());
        let now = Instant::now();
        let (o, id) = svc.create("", "", "Admin", "admin", "1234", now);
        assert_eq!((o.status, id), (Status::Ok, Some("p1".into())));
        let (o, id) = svc.create("p1", "1234", "Kid", "standard", "", now);
        assert_eq!((o.status, id), (Status::Ok, Some("p2".into())));
        Fixture { dir, svc, now }
    }

    #[test]
    fn first_profile_must_be_admin_with_pin() {
        let dir = tempfile::tempdir().unwrap();
        let mut svc = ProfileService::new(
            Store::open(dir.path().join("p.toml")).unwrap(),
            NoAccounts,
            looks(),
        );
        let now = Instant::now();
        assert_eq!(
            svc.create("", "", "Kid", "standard", "", now).0.status,
            Status::NotAllowed
        );
        assert_eq!(
            svc.create("", "", "Admin", "admin", "", now).0.status,
            Status::Invalid
        );
        assert_eq!(
            svc.create("", "", "Admin", "admin", "1234", now).0.status,
            Status::Ok
        );
    }

    #[test]
    fn creating_more_profiles_needs_admin_credentials() {
        let Fixture { mut svc, now, .. } = fixture();
        assert_eq!(
            svc.create("p1", "9999", "X", "standard", "", now).0.status,
            Status::WrongPin
        );
        assert_eq!(
            svc.create("p2", "", "X", "standard", "", now).0.status,
            Status::NotAllowed
        );
        assert_eq!(
            svc.create("p1", "1234", "Guest", "guest", "", now).0.status,
            Status::NotAllowed
        );
        assert_eq!(
            svc.create("p1", "1234", "G2", "guest", "1111", now)
                .0
                .status,
            Status::NotAllowed
        );
        // The role is checked before the name (RUY-728): the mock answers the same.
        assert_eq!(
            svc.create("p1", "1234", "", "guest", "", now).0.status,
            Status::NotAllowed
        );
        assert_eq!(
            svc.create("p1", "1234", "  ", "standard", "", now).0.status,
            Status::Invalid
        );
        assert_eq!(
            svc.create("p1", "1234", "X", "superuser", "", now).0.status,
            Status::Invalid
        );
    }

    #[test]
    fn stored_guest_role_profile_still_loads_changes_and_deletes() {
        // RUY-716: CreateProfile refuses guests, but one stored earlier keeps working.
        let Fixture { mut svc, now, .. } = fixture();
        svc.store.insert(Profile {
            id: String::new(),
            name: "Old guest".to_owned(),
            player_name: String::new(),
            avatar: "#5a6478".to_owned(),
            color: String::new(),
            role: Role::Guest,
            pin_hash: None,
        });
        svc.store.save().unwrap();
        let id = svc
            .profiles()
            .iter()
            .find(|p| p.role == Role::Guest)
            .unwrap()
            .id
            .clone();
        assert_eq!(svc.switch_to(&id, "", now).status, Status::Ok);
        assert_eq!(
            svc.update(&id, &[("name", "Visitor")]),
            Status::NotAllowed,
            "a guest role does not change itself"
        );
        assert_eq!(svc.switch_to("p1", "1234", now).status, Status::Ok);
        assert_eq!(svc.update(&id, &[("name", "Visitor")]), Status::Ok);
        assert_eq!(
            svc.profiles().iter().find(|p| p.id == id).unwrap().name,
            "Visitor"
        );
        assert_eq!(svc.switch_to("p1", "1234", now).status, Status::Ok);
        assert_eq!(
            svc.delete_profile("p1", "1234", &id, now).status,
            Status::Ok
        );
        assert!(svc.profiles().iter().all(|p| p.id != id));
    }

    #[test]
    fn switching_checks_pin_only_when_set() {
        let Fixture { mut svc, now, .. } = fixture();
        assert_eq!(svc.switch_to("p2", "", now).status, Status::Ok);
        assert_eq!(svc.active(), Some("p2"));
        assert_eq!(svc.switch_to("p1", "", now).status, Status::PinRequired);
        assert_eq!(
            svc.active(),
            Some("p2"),
            "failed switch keeps the current profile"
        );
        assert_eq!(svc.switch_to("p1", "1234", now).status, Status::Ok);
        assert_eq!(svc.active(), Some("p1"));
        assert_eq!(
            svc.switch_to("nope", "", now).status,
            Status::UnknownProfile
        );
        svc.lock();
        assert_eq!(svc.active(), None);
    }

    #[test]
    fn wrong_pins_lead_to_lockout_shared_across_operations() {
        let Fixture { mut svc, now, .. } = fixture();
        for left in (1..FREE_ATTEMPTS).rev() {
            let o = svc.switch_to("p1", "0000", now);
            assert_eq!((o.status, o.attempts_left), (Status::WrongPin, left));
        }
        let o = svc.switch_to("p1", "0000", now);
        assert_eq!(
            (o.status, o.retry_after),
            (Status::LockedOut, FIRST_LOCKOUT)
        );
        // Even the right PIN and admin actions are refused while locked out.
        assert_eq!(svc.switch_to("p1", "1234", now).status, Status::LockedOut);
        assert_eq!(
            svc.create("p1", "1234", "X", "standard", "", now).0.status,
            Status::LockedOut
        );
        assert_eq!(
            svc.switch_to("p1", "1234", now + FIRST_LOCKOUT).status,
            Status::Ok
        );
    }

    #[test]
    fn create_profile_reports_attempts_and_retry_time() {
        let Fixture { mut svc, now, .. } = fixture();
        for expected in (1..FREE_ATTEMPTS).rev() {
            let (o, id) = svc.create("p1", "0000", "X", "standard", "", now);
            assert_eq!((o.status, o.attempts_left), (Status::WrongPin, expected));
            assert_eq!(o.retry_after, Duration::ZERO);
            assert_eq!(id, None);
        }
        let (o, id) = svc.create("p1", "0000", "X", "standard", "", now);
        assert_eq!(
            (o.status, o.attempts_left, o.retry_after),
            (Status::LockedOut, 0, FIRST_LOCKOUT)
        );
        assert_eq!(id, None);
        // Still locked: the right PIN reports the remaining time, not success.
        let (o, _) = svc.create("p1", "1234", "X", "standard", "", now);
        assert_eq!(
            (o.status, o.retry_after),
            (Status::LockedOut, FIRST_LOCKOUT)
        );
        // Success carries zeros.
        let later = now + FIRST_LOCKOUT;
        let (o, id) = svc.create("p1", "1234", "X", "standard", "", later);
        assert_eq!(
            (o.status, o.attempts_left, o.retry_after),
            (Status::Ok, 0, Duration::ZERO)
        );
        assert_eq!(id.as_deref(), Some("p3"));
    }

    #[test]
    fn set_pin_reports_attempts_and_retry_time() {
        let Fixture { mut svc, now, .. } = fixture();
        for expected in (1..FREE_ATTEMPTS).rev() {
            let o = svc.set_pin("p1", "0000", "5678", now);
            assert_eq!((o.status, o.attempts_left), (Status::WrongPin, expected));
            assert_eq!(o.retry_after, Duration::ZERO);
        }
        let o = svc.set_pin("p1", "0000", "5678", now);
        assert_eq!(
            (o.status, o.attempts_left, o.retry_after),
            (Status::LockedOut, 0, FIRST_LOCKOUT)
        );
        let o = svc.set_pin("p1", "1234", "5678", now + FIRST_LOCKOUT);
        assert_eq!(
            (o.status, o.attempts_left, o.retry_after),
            (Status::Ok, 0, Duration::ZERO)
        );
        // Rule failures are not PIN failures: no counts, and they do not touch the counter.
        let o = svc.set_pin("p1", "5678", "", now + FIRST_LOCKOUT);
        assert_eq!((o.status, o.attempts_left), (Status::Invalid, 0));
        let o = svc.set_pin("nope", "", "1234", now);
        assert_eq!(o.status, Status::UnknownProfile);
    }

    #[test]
    fn pin_rules_for_set_pin() {
        let Fixture { mut svc, now, .. } = fixture();
        assert_eq!(
            svc.set_pin("p1", "1234", "", now).status,
            Status::Invalid,
            "admins keep a PIN"
        );
        assert_eq!(
            svc.set_pin("p1", "0000", "5678", now).status,
            Status::WrongPin
        );
        assert_eq!(svc.set_pin("p1", "1234", "5678", now).status, Status::Ok);
        assert_eq!(svc.switch_to("p1", "5678", now).status, Status::Ok);
        assert_eq!(svc.set_pin("p2", "", "4321", now).status, Status::Ok);
        assert_eq!(svc.switch_to("p2", "", now).status, Status::PinRequired);
        assert_eq!(svc.set_pin("p2", "4321", "", now).status, Status::Ok);
        assert_eq!(svc.switch_to("p2", "", now).status, Status::Ok);
    }

    // ---- RUY-74: what a person chose ----

    #[test]
    fn who_may_update() {
        let Fixture { mut svc, now, .. } = fixture();
        svc.create("p1", "1234", "Bo", "standard", "", now);
        let name = [("name", "New")];
        for id in ["p1", "p2", "nope", ""] {
            assert_eq!(svc.update(id, &name), Status::NotAllowed, "locked: {id}");
        }
        // A standard profile: itself, and nobody else; it does not learn which ids exist.
        assert_eq!(svc.switch_to("p2", "", now).status, Status::Ok);
        for id in ["p1", "p3", "nope", ""] {
            assert_eq!(svc.update(id, &name), Status::NotAllowed, "as p2: {id}");
        }
        assert_eq!(svc.update("p2", &[("name", "  Ada  ")]), Status::Ok);
        assert_eq!(svc.profile("p2").name, "Ada");
        // An admin: everybody, without a PIN.
        assert_eq!(svc.switch_to("p1", "1234", now).status, Status::Ok);
        assert_eq!(svc.update("p3", &[("name", "Cem")]), Status::Ok);
        assert_eq!(svc.update("p1", &[("name", "Root")]), Status::Ok);
        assert_eq!(svc.update("nope", &name), Status::UnknownProfile);
        // The session ended: so did the right.
        svc.lock();
        assert_eq!(svc.update("p1", &name), Status::NotAllowed);
        let names: Vec<&str> = svc.profiles().iter().map(|p| p.name.as_str()).collect();
        assert_eq!(names, ["Root", "Ada", "Cem"]);
    }

    /// The caller cannot say who it is: a key that tries is an unknown key.
    #[test]
    fn a_caller_cannot_name_the_actor() {
        let Fixture { mut svc, now, .. } = fixture();
        svc.switch_to("p2", "", now);
        for key in ["actor_id", "admin_id", "id", "actor_pin"] {
            let claim = [("name", "Mine"), (key, "p1")];
            assert_eq!(svc.update("p1", &claim), Status::NotAllowed, "{key}");
            assert_eq!(svc.update("p2", &claim), Status::Invalid, "{key}");
        }
        assert_eq!(svc.profile("p1").name, "Admin");
        assert_eq!(svc.profile("p2").name, "Kid");
    }

    #[test]
    fn an_unknown_key_or_a_bad_value_changes_nothing() {
        let Fixture { mut svc, now, .. } = fixture();
        svc.switch_to("p1", "1234", now);
        let before = svc.profile("p2");
        for (key, value) in [
            ("role", "admin"),
            ("pin", "1234"),
            ("pin_hash", ""),
            ("has_pin", "x"),
            ("Name", "Bo"),
            ("avatar", "nobody"),
            ("avatar", "../robot"),
            ("avatar", "red"),
            ("color", ""),
            ("color", "robot"),
            ("color", "#c8372b"),
        ] {
            let changes = [("name", "Bo"), ("player_name", "bo"), (key, value)];
            let changes = if key == "name" {
                &changes[2..]
            } else {
                &changes[..]
            };
            assert_eq!(svc.update("p2", changes), Status::Invalid, "{key}={value}");
        }
        assert_eq!(svc.update("p2", &[]), Status::Invalid, "nothing to change");
        let mut number = fields(&[("name", "Bo")]);
        number.insert("color".into(), None);
        assert_eq!(svc.update_profile("p2", &number), Status::Invalid);
        assert_eq!(svc.profile("p2"), before);
    }

    #[test]
    fn the_names_have_limits() {
        let Fixture { mut svc, now, .. } = fixture();
        svc.switch_to("p2", "", now);
        let bad = [
            "a\tb",
            "a\nb",
            "a\u{7f}",
            "a\u{202e}b",
            "a\u{2066}b",
            "a\u{200f}b",
            "a\u{061c}b",
            "a\u{2028}b",
            "a\u{2029}b",
            "a\u{ad}b",
            "a\u{200b}b",
            "a\u{2060}b",
            "a\u{feff}b",
            "a\u{ffa0}b",
            "a\u{e0041}b",
            "\u{3164}",
            "\u{2800}",
            "\u{200d}",
            "\u{200d}\u{fe0f}",
            "\u{200c}",
            "\u{200c} \u{200d}",
        ];
        for (key, max) in [("name", 32), ("player_name", 16)] {
            for bad in bad {
                assert_eq!(svc.update("p2", &[(key, bad)]), Status::Invalid, "{bad:?}");
            }
            let fits = "ü".repeat(max);
            let padded = format!("  {fits} ");
            assert_eq!(svc.update("p2", &[(key, &padded)]), Status::Ok, "{key}");
            let over = "ü".repeat(max + 1);
            assert_eq!(svc.update("p2", &[(key, &over)]), Status::Invalid, "{key}");
        }
        let kid = svc.profile("p2");
        assert_eq!(
            (kid.name, kid.player_name),
            ("ü".repeat(32), "ü".repeat(16))
        );
        for empty in ["", "   "] {
            assert_eq!(svc.update("p2", &[("name", empty)]), Status::Invalid);
            assert_eq!(svc.update("p2", &[("player_name", empty)]), Status::Ok);
        }
        assert_eq!(svc.profile("p2").player_name, "", "never the name instead");
        // A name keeps what shapes it: a farmer, a red heart, a Persian word with its non-joiner.
        for joined in [
            "\u{1f469}\u{200d}\u{1f33e}",
            "Ada \u{2764}\u{fe0f}",
            "\u{645}\u{6cc}\u{200c}\u{646}\u{627}",
        ] {
            assert_eq!(svc.update("p2", &[("name", joined)]), Status::Ok);
            assert_eq!(svc.profile("p2").name, joined);
        }
    }

    #[test]
    fn a_name_is_taken_whatever_its_case() {
        let Fixture { mut svc, now, .. } = fixture();
        svc.switch_to("p1", "1234", now);
        svc.update("p1", &[("name", "Işık Ünal")]);
        for same in [
            "Işık Ünal",
            "IŞIK ÜNAL",
            "ışık ünal",
            " İşik ünal ",
            "Işık\u{200d} Ünal",
            "Işık\u{200c} Ünal",
            "Işık Ünal \u{200c}",
        ] {
            assert_eq!(
                svc.update("p2", &[("name", same)]),
                Status::NameTaken,
                "{same}"
            );
            let (o, id) = svc.create("p1", "1234", same, "standard", "", now);
            assert_eq!((o.status, id), (Status::NameTaken, None), "{same}");
        }
        assert_eq!(svc.profile("p2").name, "Kid", "nothing changed");
        assert_eq!(svc.profiles().len(), 2);
        // Its own name in another case is no other's; a player name may be anybody's.
        assert_eq!(svc.update("p2", &[("name", "KID")]), Status::Ok);
        for id in ["p1", "p2"] {
            assert_eq!(svc.update(id, &[("player_name", "Ace")]), Status::Ok);
        }
        // Without the PIN nobody learns that the name is taken.
        let (o, _) = svc.create("p1", "0000", "kid", "standard", "", now);
        assert_eq!(o.status, Status::WrongPin);
    }

    #[test]
    fn an_update_keeps_what_it_does_not_name_and_the_pin() {
        let Fixture { dir, mut svc, now } = fixture();
        svc.switch_to("p1", "1234", now);
        let look = [
            ("avatar", "robot"),
            ("color", "blue"),
            ("player_name", "Ace"),
        ];
        assert_eq!(svc.update("p1", &look), Status::Ok);
        assert_eq!(svc.update("p1", &[("avatar", "")]), Status::Ok);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        let mut again = ProfileService::new(store, NoAccounts, looks());
        let p1 = again.profile("p1");
        assert_eq!(
            [&p1.name, &p1.player_name, &p1.avatar, &p1.color],
            ["Admin", "Ace", "", "blue"]
        );
        assert_eq!(p1.role, Role::Admin);
        assert_eq!(again.switch_to("p1", "1234", now).status, Status::Ok);
    }

    /// The lockout belongs to the PIN calls: an update neither needs it open nor clears it.
    #[test]
    fn an_update_leaves_the_lockout_alone() {
        let Fixture { mut svc, now, .. } = fixture();
        svc.switch_to("p1", "1234", now);
        for _ in 0..FREE_ATTEMPTS {
            svc.verify_admin("p1", "0000", now);
        }
        assert_eq!(svc.update("p1", &[("name", "Root")]), Status::Ok);
        let o = svc.verify_admin("p1", "1234", now);
        assert_eq!(
            (o.status, o.retry_after),
            (Status::LockedOut, FIRST_LOCKOUT)
        );
    }

    #[test]
    fn a_failed_save_takes_the_update_back() {
        let Fixture { dir, mut svc, now } = fixture();
        svc.switch_to("p1", "1234", now);
        // A directory in the place of the temporary file: the write fails.
        std::fs::create_dir(dir.path().join("profiles.toml.tmp")).unwrap();
        let before = svc.profile("p2");
        assert_eq!(svc.update("p2", &[("name", "Bo")]), Status::Failed);
        assert_eq!(svc.profile("p2"), before);
    }

    #[test]
    fn a_failed_save_leaves_no_new_profile() {
        let Fixture { dir, mut svc, now } = fixture();
        let before = svc.profiles().to_vec();
        let in_the_way = dir.path().join("profiles.toml.tmp");
        std::fs::create_dir(&in_the_way).unwrap();
        let (o, id) = svc.create("p1", "1234", "Bo", "standard", "", now);
        assert_eq!((o.status, id), (Status::Failed, None));
        assert_eq!(svc.profiles(), before);
        // Trying again works, with an id nobody had.
        std::fs::remove_dir(&in_the_way).unwrap();
        let (o, id) = svc.create("p1", "1234", "Bo", "standard", "", now);
        assert_eq!((o.status, id.as_deref()), (Status::Ok, Some("p4")));
    }

    #[test]
    fn a_new_profile_gets_a_look_nobody_has() {
        for _ in 0..5 {
            let Fixture { mut svc, now, .. } = fixture();
            svc.create("p1", "1234", "Third", "standard", "", now);
            let mut colors: Vec<&str> = svc.profiles().iter().map(|p| svc.color_of(p)).collect();
            colors.sort_unstable();
            assert_eq!(colors, ["blue", "green", "red"]);
            let mut avatars: Vec<&str> = svc.profiles().iter().map(|p| svc.avatar_of(p)).collect();
            assert_ne!(avatars[0], avatars[1]);
            avatars.retain(|a| !["robot", "rocket"].contains(a));
            assert!(
                avatars.is_empty(),
                "all taken: any of the set, not the letter"
            );
            // All colours are taken: any of them.
            let (o, id) = svc.create("p1", "1234", "Fourth", "standard", "", now);
            assert_eq!(o.status, Status::Ok);
            assert!(looks().has_color(&svc.profile(&id.unwrap()).color));
        }
    }

    #[test]
    fn a_new_profile_keeps_what_was_chosen() {
        let Fixture { mut svc, now, .. } = fixture();
        let mut make = |more: &[(&str, &str)]| {
            let mut entries = vec![("name", "Ada"), ("role", "standard")];
            entries.extend_from_slice(more);
            svc.create_profile("p1", "1234", &fields(&entries), "", now)
        };
        for bad in [
            ("color", "none"),
            ("avatar", "none"),
            ("pin", "1"),
            ("id", "p9"),
            ("player_name", "12345678901234567"),
        ] {
            assert_eq!(make(&[bad]).0.status, Status::Invalid, "{bad:?}");
        }
        let (_, id) = make(&[("avatar", ""), ("color", "red"), ("player_name", " Ace ")]);
        let ada = svc.profile(&id.unwrap());
        assert_eq!(
            [&ada.avatar, &ada.color, &ada.player_name],
            ["", "red", "Ace"]
        );
        for missing in ["name", "role"] {
            let mut profile = fields(&[("name", "Bo"), ("role", "standard")]);
            profile.remove(missing);
            let (o, _) = svc.create_profile("p1", "1234", &profile, "", now);
            assert_eq!(o.status, Status::Invalid, "no {missing}");
        }
    }

    /// A store from before RUY-74 (the avatar held a colour), and one that names a look the image no
    /// longer has. Showing it changes nothing in the store.
    #[test]
    fn an_unknown_stored_look_is_the_letter_and_the_first_colour() {
        let Fixture { mut svc, .. } = fixture();
        let p1 = svc.store.get_mut("p1").unwrap();
        p1.avatar = "#3a5bd9".into();
        p1.color = String::new();
        let p1 = svc.profile("p1");
        assert_eq!((svc.avatar_of(&p1), svc.color_of(&p1)), ("", "red"));
        assert_eq!(p1.avatar, "#3a5bd9");
    }

    #[test]
    fn without_a_catalogue_everybody_still_signs_in() {
        let Fixture { dir, svc, now } = fixture();
        drop(svc);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        let mut svc = ProfileService::new(store, NoAccounts, Looks::default());
        assert_eq!(svc.switch_to("p1", "1234", now).status, Status::Ok);
        assert_eq!(svc.update("p1", &[("color", "red")]), Status::Invalid);
        assert_eq!(svc.update("p1", &[("name", "Root")]), Status::Ok);
        assert_eq!(svc.create_guest().status, Status::Ok);
        let (o, _) = svc.create("p1", "1234", "Bo", "standard", "", now);
        assert_eq!(o.status, Status::Ok);
    }

    type Shared<T> = std::sync::Arc<std::sync::Mutex<T>>;

    /// Fake accounts: records the useradd arguments of every create, every removal, and answers
    /// `id_in_use` from a set of taken ids.
    #[derive(Clone, Default)]
    struct Recording {
        removed: Shared<Vec<String>>,
        /// (id, uid) of every guest removal asked for.
        removed_guests: Shared<Vec<(String, u32)>>,
        /// `useradd_args` of every create.
        created: Shared<Vec<Vec<String>>>,
        in_use: Shared<Vec<u32>>,
        fail: bool,
        fail_create: Shared<bool>,
        fail_remove_guest: Shared<bool>,
        /// When set, every create reads this store file and notes whether it already lists the
        /// new user's id as a guest.
        probe: Shared<Option<std::path::PathBuf>>,
        recorded_at_create: Shared<Vec<bool>>,
        /// Profile ids whose Unix user exists (`user_exists`; a create answers `exists` for them).
        taken: Shared<Vec<String>>,
        /// The next this many creates find their name taken after the check (a race).
        raced: Shared<u32>,
        /// `user_exists` cannot ask the user database.
        lookup_fails: Shared<bool>,
    }

    impl Recording {
        fn guest_uids(&self) -> Vec<u32> {
            self.created
                .lock()
                .unwrap()
                .iter()
                .filter_map(|args| {
                    let at = args.iter().position(|a| a == "--uid")?;
                    args[at + 1].parse().ok()
                })
                .collect()
        }
    }

    impl Accounts for Recording {
        fn create(&self, profile_id: &str, kind: AccountKind) -> std::io::Result<()> {
            self.created
                .lock()
                .unwrap()
                .push(crate::accounts::useradd_args(profile_id, kind));
            if let Some(path) = self.probe.lock().unwrap().clone() {
                let store = Store::open(path).unwrap();
                let listed = store.guests().iter().any(|g| g.id == profile_id);
                self.recorded_at_create.lock().unwrap().push(listed);
            }
            let mut raced = self.raced.lock().unwrap();
            if *raced > 0 {
                *raced -= 1;
                self.taken.lock().unwrap().push(profile_id.to_owned());
            }
            if self.taken.lock().unwrap().iter().any(|t| t == profile_id) {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::AlreadyExists,
                    "ruya-accounts: create: exists",
                ));
            }
            if *self.fail_create.lock().unwrap() {
                return Err(std::io::Error::other("useradd failed"));
            }
            Ok(())
        }
        fn remove(&self, profile_id: &str) -> std::io::Result<()> {
            if self.fail {
                return Err(std::io::Error::other("userdel failed"));
            }
            self.removed.lock().unwrap().push(profile_id.to_owned());
            Ok(())
        }
        fn remove_guest(&self, profile_id: &str, uid: u32) -> std::io::Result<()> {
            if *self.fail_remove_guest.lock().unwrap() {
                return Err(std::io::Error::other("userdel failed"));
            }
            self.removed_guests
                .lock()
                .unwrap()
                .push((profile_id.to_owned(), uid));
            Ok(())
        }
        fn id_in_use(&self, id: u32) -> std::io::Result<bool> {
            Ok(self.in_use.lock().unwrap().contains(&id))
        }
        fn user_exists(&self, profile_id: &str) -> std::io::Result<bool> {
            if *self.lookup_fails.lock().unwrap() {
                return Err(std::io::Error::from_raw_os_error(5));
            }
            Ok(self.taken.lock().unwrap().iter().any(|t| t == profile_id))
        }
    }

    /// The ids of every create asked for, in order (the user name is the last useradd argument).
    fn created_ids(accounts: &Recording) -> Vec<String> {
        accounts
            .created
            .lock()
            .unwrap()
            .iter()
            .filter_map(|args| args.last()?.strip_prefix("ruya-").map(str::to_owned))
            .collect()
    }

    /// An empty store (first boot) on `accounts`.
    fn empty_service(accounts: Recording) -> (tempfile::TempDir, ProfileService<Recording>) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        (dir, ProfileService::new(store, accounts, looks()))
    }

    // ---- RUY-1347: the id counter and the Unix users disagree ----

    /// The first-boot admin "Owner" (PIN 1234).
    fn first_admin(svc: &mut ProfileService<Recording>) -> (Outcome, Option<String>) {
        svc.create("", "", "Owner", "admin", "1234", Instant::now())
    }

    #[test]
    fn a_new_profile_skips_an_id_whose_user_exists() {
        // The Dell after RUY-1130: a new store, and ruya-p1 left from the old install.
        let accounts = Recording::default();
        accounts.taken.lock().unwrap().push("p1".into());
        let (dir, mut svc) = empty_service(accounts.clone());
        let now = Instant::now();
        let (o, id) = first_admin(&mut svc);
        assert_eq!((o.status, id.as_deref()), (Status::Ok, Some("p2")));
        assert_eq!(created_ids(&accounts), ["p2"], "useradd never hears of p1");
        // The skipped id stays used up across a restart, and the next one follows on.
        drop(svc);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        assert_eq!(store.peek_next_id(), "p3");
        let mut svc = ProfileService::new(store, accounts.clone(), looks());
        let (o, id) = svc.create("p2", "1234", "Kid", "standard", "", now);
        assert_eq!((o.status, id.as_deref()), (Status::Ok, Some("p3")));
    }

    #[test]
    fn every_taken_id_in_a_row_is_skipped_and_a_guest_skips_them_too() {
        let accounts = Recording::default();
        let (_dir, mut svc, _now) = signed_in(accounts.clone());
        accounts
            .taken
            .lock()
            .unwrap()
            .extend(["p3".into(), "p4".into(), "p6".into()]);
        let g = svc.create_guest();
        assert_eq!((g.status, g.id.as_str()), (Status::Ok, "p5"));
        let g = svc.create_guest();
        assert_eq!((g.status, g.id.as_str()), (Status::Ok, "p7"));
        assert_eq!(created_ids(&accounts)[2..], ["p5", "p7"]);
    }

    #[test]
    fn a_name_taken_after_the_check_tries_the_next_id_once() {
        let accounts = Recording::default();
        *accounts.raced.lock().unwrap() = 1;
        let (_dir, mut svc) = empty_service(accounts.clone());
        let (o, id) = first_admin(&mut svc);
        assert_eq!((o.status, id.as_deref()), (Status::Ok, Some("p2")));
        assert_eq!(created_ids(&accounts), ["p1", "p2"]);
        let ids: Vec<_> = svc.profiles().iter().map(|p| p.id.as_str()).collect();
        assert_eq!(ids, ["p2"]);
    }

    #[test]
    fn a_second_taken_name_in_one_create_is_failed() {
        let accounts = Recording::default();
        *accounts.raced.lock().unwrap() = 2;
        let (dir, mut svc) = empty_service(accounts.clone());
        let (o, id) = first_admin(&mut svc);
        assert_eq!((o.status, id), (Status::Failed, None));
        assert_eq!(created_ids(&accounts), ["p1", "p2"], "one retry, no more");
        assert!(svc.profiles().is_empty());
        // Trying again later goes on past both (their users exist now), not back to p1.
        let (o, id) = first_admin(&mut svc);
        assert_eq!((o.status, id.as_deref()), (Status::Ok, Some("p3")));
        assert_eq!(created_ids(&accounts), ["p1", "p2", "p3"]);
        drop(svc);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        assert_eq!(store.profiles().len(), 1);
    }

    #[test]
    fn a_guest_whose_name_is_taken_after_the_check_keeps_no_record_and_wipes_nothing() {
        let accounts = Recording::default();
        let (dir, mut svc, _now) = signed_in(accounts.clone());
        *accounts.raced.lock().unwrap() = 1;
        let g = svc.create_guest();
        assert_eq!((g.status, g.id.as_str(), g.number), (Status::Ok, "p4", 1));
        assert_eq!(created_ids(&accounts)[2..], ["p3", "p4"]);
        assert!(
            accounts.removed_guests.lock().unwrap().is_empty(),
            "the user that was there is not ours: never removed"
        );
        assert_eq!(svc.guests().len(), 1);
        assert_eq!(
            svc.guests()[0].uid,
            50000,
            "the unused uid goes to the next id"
        );
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        let ids: Vec<_> = store.guests().iter().map(|g| g.id.as_str()).collect();
        assert_eq!(ids, ["p4"], "no record of p3");

        *accounts.raced.lock().unwrap() = 2;
        assert_eq!(svc.create_guest(), GuestOutcome::of(Status::Failed));
        assert_eq!(svc.guests().len(), 1, "no record of either taken name");
        assert!(accounts.removed_guests.lock().unwrap().is_empty());
    }

    #[test]
    fn a_user_database_that_cannot_be_asked_makes_no_user() {
        let accounts = Recording::default();
        *accounts.lookup_fails.lock().unwrap() = true;
        let (_dir, mut svc) = empty_service(accounts.clone());
        let (o, id) = first_admin(&mut svc);
        assert_eq!((o.status, id), (Status::Failed, None));
        assert!(created_ids(&accounts).is_empty());
    }

    #[test]
    fn the_skip_is_bounded() {
        let accounts = Recording::default();
        accounts
            .taken
            .lock()
            .unwrap()
            .extend((1..=MAX_SKIPPED_IDS).map(|n| format!("p{n}")));
        let (_dir, mut svc) = empty_service(accounts.clone());
        let (o, _) = first_admin(&mut svc);
        assert_eq!(o.status, Status::Failed);
        assert!(created_ids(&accounts).is_empty());
        let (o, id) = first_admin(&mut svc);
        assert_eq!(
            (o.status, id),
            (Status::Ok, Some(format!("p{}", MAX_SKIPPED_IDS + 1)))
        );
    }

    fn recording_fixture(
        accounts: Recording,
    ) -> (tempfile::TempDir, ProfileService<Recording>, Instant) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        let mut svc = ProfileService::new(store, accounts, looks());
        let now = Instant::now();
        svc.create("", "", "Admin", "admin", "1234", now);
        svc.create("p1", "1234", "Kid", "standard", "", now);
        (dir, svc, now)
    }

    #[test]
    fn verify_admin_rules() {
        let accounts = Recording::default();
        let (_dir, mut svc, now) = recording_fixture(accounts);
        assert_eq!(svc.verify_admin("p1", "1234", now).status, Status::Ok);
        assert_eq!(
            svc.verify_admin("p2", "", now).status,
            Status::NotAllowed,
            "a standard profile is not an admin"
        );
        assert_eq!(
            svc.verify_admin("nope", "1234", now).status,
            Status::NotAllowed
        );
        let o = svc.verify_admin("p1", "0000", now);
        assert_eq!(
            (o.status, o.attempts_left),
            (Status::WrongPin, FREE_ATTEMPTS - 1)
        );
        assert_eq!(svc.verify_admin("p1", "1234", now).status, Status::Ok);
    }

    #[test]
    fn verify_admin_refuses_an_admin_without_a_pin() {
        let (_dir, mut svc, now) = recording_fixture(Recording::default());
        svc.store.get_mut("p2").unwrap().role = Role::Admin;
        for pin in ["", "1234"] {
            assert_eq!(svc.verify_admin("p2", pin, now).status, Status::NotAllowed);
        }
    }

    /// Two admins: wrong tries count for the one they were made for, and asking without a PIN
    /// tells whether one is locked out and is no try.
    #[test]
    fn verify_admin_locks_out_each_admin_alone() {
        let (_dir, mut svc, now) = recording_fixture(Recording::default());
        let (made, id) = svc.create("p1", "1234", "Second", "admin", "5678", now);
        assert_eq!((made.status, id.as_deref()), (Status::Ok, Some("p3")));
        for _ in 0..FREE_ATTEMPTS * 2 {
            let asked = svc.verify_admin("p3", "", now);
            assert_eq!(
                (asked.status, asked.attempts_left),
                (Status::PinRequired, FREE_ATTEMPTS)
            );
        }
        for _ in 0..FREE_ATTEMPTS {
            svc.verify_admin("p3", "1234", now);
        }
        let asked = svc.verify_admin("p3", "", now);
        assert_eq!(asked.status, Status::LockedOut);
        assert!(asked.retry_after > Duration::ZERO);
        let first = svc.verify_admin("p1", "0000", now);
        assert_eq!(
            (first.status, first.attempts_left),
            (Status::WrongPin, FREE_ATTEMPTS - 1),
            "the first admin has all its tries"
        );
        assert_eq!(svc.verify_admin("p1", "1234", now).status, Status::Ok);
    }

    #[test]
    fn delete_rules_and_effects() {
        let accounts = Recording::default();
        let (dir, mut svc, now) = recording_fixture(accounts.clone());
        assert_eq!(
            svc.delete_profile("p1", "1234", "nope", now).status,
            Status::UnknownProfile
        );
        assert_eq!(
            svc.delete_profile("p2", "", "p1", now).status,
            Status::NotAllowed,
            "only admins delete"
        );
        assert_eq!(
            svc.delete_profile("p1", "1234", "p1", now).status,
            Status::NotAllowed,
            "the last admin stays"
        );
        assert_eq!(svc.switch_to("p2", "", now).status, Status::Ok);
        assert_eq!(
            svc.delete_profile("p1", "1234", "p2", now).status,
            Status::NotAllowed,
            "the active profile stays"
        );
        svc.lock();
        let o = svc.delete_profile("p1", "0000", "p2", now);
        assert_eq!(
            (o.status, o.attempts_left),
            (Status::WrongPin, FREE_ATTEMPTS - 1)
        );
        assert!(accounts.removed.lock().unwrap().is_empty());
        assert_eq!(
            svc.delete_profile("p1", "1234", "p2", now).status,
            Status::Ok
        );
        assert_eq!(*accounts.removed.lock().unwrap(), vec!["p2".to_owned()]);
        assert_eq!(svc.profiles().len(), 1);
        // Ids are never reused.
        let (o, id) = svc.create("p1", "1234", "Again", "standard", "", now);
        assert_eq!((o.status, id.as_deref()), (Status::Ok, Some("p3")));
        // The change survives a restart.
        drop(svc);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        let ids: Vec<_> = store.profiles().iter().map(|p| p.id.as_str()).collect();
        assert_eq!(ids, ["p1", "p3"]);
    }

    #[test]
    fn delete_counts_towards_lockout_and_drops_it_with_the_profile() {
        let (_dir, mut svc, now) = recording_fixture(Recording::default());
        for _ in 0..FREE_ATTEMPTS {
            svc.delete_profile("p1", "0000", "p2", now);
        }
        let o = svc.delete_profile("p1", "1234", "p2", now);
        assert_eq!(o.status, Status::LockedOut);
    }

    #[test]
    fn a_second_admin_can_be_deleted() {
        let (_dir, mut svc, now) = recording_fixture(Recording::default());
        svc.create("p1", "1234", "Admin2", "admin", "4321", now);
        assert_eq!(
            svc.delete_profile("p1", "1234", "p3", now).status,
            Status::Ok
        );
    }

    #[test]
    fn failing_account_removal_leaves_the_profile() {
        let accounts = Recording {
            fail: true,
            ..Recording::default()
        };
        let (dir, mut svc, now) = recording_fixture(accounts);
        assert_eq!(
            svc.delete_profile("p1", "1234", "p2", now).status,
            Status::Failed
        );
        assert_eq!(svc.profiles().len(), 2);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        assert_eq!(store.profiles().len(), 2);
    }

    #[test]
    fn failing_store_write_keeps_the_unix_user() {
        let accounts = Recording::default();
        let (dir, mut svc, now) = recording_fixture(accounts.clone());
        // A directory where the file should be makes the atomic rename fail.
        let path = dir.path().join("profiles.toml");
        std::fs::remove_file(&path).unwrap();
        std::fs::create_dir(&path).unwrap();
        assert_eq!(
            svc.delete_profile("p1", "1234", "p2", now).status,
            Status::Failed
        );
        assert_eq!(svc.profiles().len(), 2);
        assert!(accounts.removed.lock().unwrap().is_empty());
    }

    #[test]
    fn state_survives_restart() {
        let Fixture { dir, svc, now } = fixture();
        drop(svc);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        let mut again = ProfileService::new(store, NoAccounts, looks());
        assert_eq!(again.profiles().len(), 2);
        assert_eq!(again.switch_to("p1", "1234", now).status, Status::Ok);
    }

    // ---- RUY-125: VerifyPin and temporary guests ----

    /// The recording fixture with p1 (admin, PIN 1234) signed in.
    fn signed_in(accounts: Recording) -> (tempfile::TempDir, ProfileService<Recording>, Instant) {
        let (dir, mut svc, now) = recording_fixture(accounts);
        assert_eq!(svc.switch_to("p1", "1234", now).status, Status::Ok);
        (dir, svc, now)
    }

    fn guest_numbers(svc: &ProfileService<Recording>) -> Vec<u32> {
        svc.guests().iter().map(|g| g.number).collect()
    }

    #[test]
    fn verify_pin_checks_and_never_signs_in() {
        let (_dir, mut svc, now) = recording_fixture(Recording::default());
        assert_eq!(svc.switch_to("p2", "", now).status, Status::Ok);
        let o = svc.verify_pin("p1", "1234", now);
        assert_eq!((o.status, o.attempts_left), (Status::Ok, 0));
        assert_eq!(svc.active(), Some("p2"), "the right PIN does not switch");
        let o = svc.verify_pin("p1", "0000", now);
        assert_eq!(
            (o.status, o.attempts_left),
            (Status::WrongPin, FREE_ATTEMPTS - 1)
        );
        let o = svc.verify_pin("p1", "", now);
        assert_eq!(
            (o.status, o.attempts_left),
            (Status::PinRequired, FREE_ATTEMPTS - 1)
        );
        assert_eq!(svc.verify_pin("p2", "", now).status, Status::Ok, "no PIN");
        assert_eq!(
            svc.verify_pin("nope", "", now).status,
            Status::UnknownProfile
        );
        assert_eq!(svc.active(), Some("p2"), "VerifyPin never switches");
    }

    #[test]
    fn verify_pin_shares_the_lockout_with_switch_to() {
        let (_dir, mut svc, now) = recording_fixture(Recording::default());
        for _ in 1..FREE_ATTEMPTS {
            assert_eq!(svc.verify_pin("p1", "0000", now).status, Status::WrongPin);
        }
        let o = svc.verify_pin("p1", "0000", now);
        assert_eq!(
            (o.status, o.retry_after),
            (Status::LockedOut, FIRST_LOCKOUT)
        );
        assert_eq!(svc.switch_to("p1", "1234", now).status, Status::LockedOut);
        assert_eq!(svc.verify_pin("p1", "1234", now).status, Status::LockedOut);
        assert_eq!(svc.active(), None);
    }

    #[test]
    fn guests_are_numbered_lowest_free_and_capped_at_three() {
        let (_dir, mut svc, _now) = signed_in(Recording::default());
        let mut ids = Vec::new();
        for expected in 1..=MAX_GUESTS {
            let g = svc.create_guest();
            assert_eq!((g.status, g.number), (Status::Ok, expected));
            ids.push(g.id);
        }
        assert_eq!(ids, ["p3", "p4", "p5"], "ids come from the profile counter");
        assert_eq!(svc.create_guest(), GuestOutcome::of(Status::NotAllowed));
        assert_eq!(svc.remove_guest("p3"), Status::Ok);
        assert_eq!(guest_numbers(&svc), [2, 3]);
        let g = svc.create_guest();
        assert_eq!((g.status, g.id.as_str(), g.number), (Status::Ok, "p6", 1));
        assert_eq!(guest_numbers(&svc), [1, 2, 3]);
        // Their colours come from the catalogue.
        assert!(svc
            .guests()
            .iter()
            .all(|g| looks().colors().iter().any(|c| c.value == g.avatar)));
    }

    #[test]
    fn a_guest_needs_a_signed_in_profile() {
        let (_dir, mut svc, _now) = recording_fixture(Recording::default());
        assert_eq!(svc.create_guest(), GuestOutcome::of(Status::NotAllowed));
        assert!(svc.guests().is_empty());
    }

    #[test]
    fn guests_are_not_profiles_and_only_join() {
        let (_dir, mut svc, now) = signed_in(Recording::default());
        let g = svc.create_guest();
        assert_eq!(g.status, Status::Ok);
        let ids: Vec<_> = svc.profiles().iter().map(|p| p.id.as_str()).collect();
        assert_eq!(ids, ["p1", "p2"], "ListProfiles never shows a guest");
        let id = g.id.as_str();
        assert_eq!(svc.switch_to(id, "", now).status, Status::NotAllowed);
        assert_eq!(svc.verify_pin(id, "", now).status, Status::NotAllowed);
        assert_eq!(svc.set_pin(id, "", "4321", now).status, Status::NotAllowed);
        assert_eq!(svc.update(id, &[("name", "Bob")]), Status::NotAllowed);
        assert_eq!(
            svc.delete_profile("p1", "1234", id, now).status,
            Status::NotAllowed
        );
        assert_eq!(svc.active(), Some("p1"));
        assert_eq!(svc.guests().len(), 1, "nothing removed the guest");
    }

    #[test]
    fn remove_guest_never_removes_a_profile() {
        let accounts = Recording::default();
        let (_dir, mut svc, _now) = signed_in(accounts.clone());
        assert_eq!(svc.remove_guest("p2"), Status::UnknownProfile);
        assert_eq!(svc.remove_guest("nope"), Status::UnknownProfile);
        assert_eq!(svc.profiles().len(), 2);
        assert!(accounts.removed.lock().unwrap().is_empty());
        assert!(accounts.removed_guests.lock().unwrap().is_empty());
    }

    #[test]
    fn remove_guest_wipes_the_user_and_a_failure_keeps_the_guest() {
        let accounts = Recording::default();
        let (dir, mut svc, _now) = signed_in(accounts.clone());
        let g = svc.create_guest();
        *accounts.fail_remove_guest.lock().unwrap() = true;
        assert_eq!(svc.remove_guest(&g.id), Status::Failed);
        assert_eq!(svc.guests().len(), 1);
        *accounts.fail_remove_guest.lock().unwrap() = false;
        assert_eq!(svc.remove_guest(&g.id), Status::Ok);
        assert_eq!(
            *accounts.removed_guests.lock().unwrap(),
            vec![(g.id.clone(), 50000)]
        );
        assert!(svc.guests().is_empty());
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        assert!(store.guests().is_empty(), "the removal is saved");
    }

    #[test]
    fn lock_and_a_profile_change_wipe_every_guest() {
        let accounts = Recording::default();
        let (dir, mut svc, now) = signed_in(accounts.clone());
        svc.create_guest();
        svc.create_guest();
        // Signing the same profile in again is not a session change.
        assert_eq!(svc.switch_to("p1", "1234", now).status, Status::Ok);
        assert_eq!(svc.guests().len(), 2);
        // A failed switch changes nothing either.
        assert_eq!(svc.switch_to("p1", "0000", now).status, Status::WrongPin);
        assert_eq!(svc.guests().len(), 2);
        assert_eq!(svc.switch_to("p2", "", now).status, Status::Ok);
        assert!(svc.guests().is_empty(), "a switch ends the session");
        assert_eq!(accounts.removed_guests.lock().unwrap().len(), 2);

        svc.create_guest();
        svc.lock();
        assert!(svc.guests().is_empty(), "Lock ends the session");
        assert_eq!(accounts.removed_guests.lock().unwrap().len(), 3);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        assert!(store.guests().is_empty());
    }

    #[test]
    fn a_restart_wipes_every_guest() {
        let accounts = Recording::default();
        let (dir, mut svc, _now) = signed_in(accounts.clone());
        svc.create_guest();
        svc.create_guest();
        drop(svc); // a crash: no Lock
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        assert_eq!(store.guests().len(), 2, "the guests were persisted");
        let again = ProfileService::new(store, accounts.clone(), looks());
        assert!(again.guests().is_empty());
        let removed: Vec<_> = accounts
            .removed_guests
            .lock()
            .unwrap()
            .iter()
            .map(|(id, _)| id.clone())
            .collect();
        assert_eq!(removed, ["p3", "p4"]);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        assert!(store.guests().is_empty());
    }

    #[test]
    fn guest_uids_go_up_and_are_never_reused() {
        let accounts = Recording::default();
        let (dir, mut svc, now) = signed_in(accounts.clone());
        let a = svc.create_guest();
        let b = svc.create_guest();
        assert_eq!(svc.remove_guest(&b.id), Status::Ok);
        assert_eq!(svc.remove_guest(&a.id), Status::Ok);
        svc.create_guest();
        svc.lock();
        // A restart reads the counter back.
        drop(svc);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        let mut svc = ProfileService::new(store, accounts.clone(), looks());
        assert_eq!(svc.switch_to("p1", "1234", now).status, Status::Ok);
        svc.create_guest();
        assert_eq!(accounts.guest_uids(), [50000, 50001, 50002, 50003]);
    }

    #[test]
    fn a_uid_in_use_is_skipped_and_a_failed_create_burns_its_uid() {
        let accounts = Recording::default();
        accounts
            .in_use
            .lock()
            .unwrap()
            .extend([50000, 50001, 50003]);
        let (_dir, mut svc, _now) = signed_in(accounts.clone());
        let g = svc.create_guest();
        assert_eq!(g.status, Status::Ok);
        assert_eq!(svc.guests()[0].uid, 50002);
        *accounts.fail_create.lock().unwrap() = true;
        let failed = svc.create_guest();
        assert_eq!(failed, GuestOutcome::of(Status::Failed));
        assert_eq!(svc.guests().len(), 1, "no record of a failed guest");
        assert_eq!(
            accounts.removed_guests.lock().unwrap().last(),
            Some(&("p4".to_owned(), 50004)),
            "the half-made user is removed"
        );
        *accounts.fail_create.lock().unwrap() = false;
        let g = svc.create_guest();
        assert_eq!((g.status, g.id.as_str()), (Status::Ok, "p5"));
        assert_eq!(accounts.guest_uids(), [50002, 50004, 50005]);
    }

    #[test]
    fn the_guest_record_is_saved_before_useradd_and_a_restart_wipes_a_half_made_user() {
        let accounts = Recording::default();
        let (dir, mut svc, _now) = signed_in(accounts.clone());
        *accounts.probe.lock().unwrap() = Some(dir.path().join("profiles.toml"));
        // useradd fails and the cleanup fails too: as after a crash, only the record is left.
        *accounts.fail_create.lock().unwrap() = true;
        *accounts.fail_remove_guest.lock().unwrap() = true;
        let before: Vec<String> = svc.guests().iter().map(|g| g.id.clone()).collect();
        assert_eq!(svc.create_guest(), GuestOutcome::of(Status::Failed));
        assert_eq!(*accounts.recorded_at_create.lock().unwrap(), [true]);
        // RUY-652: the guest stays listed, so the D-Bus adapter must signal the change.
        let after: Vec<String> = svc.guests().iter().map(|g| g.id.clone()).collect();
        assert_eq!(after.len(), 1, "the half-made guest is listed");
        assert!(create_guest_changed(Status::Failed, &before, &after));
        assert!(!create_guest_changed(Status::Failed, &before, &before));
        drop(svc);
        let store = Store::open(dir.path().join("profiles.toml")).unwrap();
        assert_eq!(store.guests().len(), 1, "the record survived the failure");
        *accounts.fail_create.lock().unwrap() = false;
        *accounts.fail_remove_guest.lock().unwrap() = false;
        let again = ProfileService::new(store, accounts.clone(), looks());
        assert!(again.guests().is_empty());
        assert_eq!(
            *accounts.removed_guests.lock().unwrap(),
            vec![("p3".to_owned(), 50000)],
            "the start-up wipe removes the half-made user"
        );
    }

    #[test]
    fn a_wipe_that_failed_during_a_switch_is_retried_at_the_next_lock() {
        let accounts = Recording::default();
        let (_dir, mut svc, now) = signed_in(accounts.clone());
        svc.create_guest();
        *accounts.fail_remove_guest.lock().unwrap() = true;
        assert_eq!(svc.switch_to("p2", "", now).status, Status::Ok);
        assert_eq!(svc.guests().len(), 1, "the guest could not be wiped yet");
        assert!(accounts.removed_guests.lock().unwrap().is_empty());
        *accounts.fail_remove_guest.lock().unwrap() = false;
        svc.lock();
        assert!(svc.guests().is_empty());
        assert_eq!(accounts.removed_guests.lock().unwrap().len(), 1);
    }

    #[test]
    fn the_guest_range_runs_out() {
        let accounts = Recording::default();
        let (dir, svc, now) = signed_in(accounts.clone());
        drop(svc);
        // A store whose counter is at the last guest uid.
        let path = dir.path().join("profiles.toml");
        let text = std::fs::read_to_string(&path).unwrap();
        std::fs::write(&path, format!("next_guest_uid = 59999\n{text}")).unwrap();
        let store = Store::open(&path).unwrap();
        let mut svc = ProfileService::new(store, accounts.clone(), looks());
        svc.switch_to("p1", "1234", now);
        assert_eq!(svc.create_guest().status, Status::Ok);
        assert_eq!(svc.create_guest(), GuestOutcome::of(Status::Full));
        assert_eq!(accounts.guest_uids(), [59999]);
    }

    #[test]
    fn useradd_gets_a_guest_uid_for_a_guest_and_a_cap_for_a_profile() {
        let accounts = Recording::default();
        let (_dir, mut svc, now) = signed_in(accounts.clone());
        svc.create_guest();
        svc.create("p1", "1234", "Bo", "standard", "", now);
        let created = accounts.created.lock().unwrap().clone();
        // p1 and p2 (the fixture), the guest p3, the profile p4.
        assert_eq!(created.len(), 4);
        for args in [&created[0], &created[1], &created[3]] {
            let joined = args.join(" ");
            assert!(joined.contains("-K UID_MAX=49999"), "{joined}");
            assert!(!joined.contains("--uid"), "{joined}");
        }
        let guest = created[2].join(" ");
        assert!(guest.contains("--uid 50000"), "{guest}");
        assert!(guest.contains("RuyaOS profile (guest)"), "{guest}");
        assert!(!guest.contains("UID_MAX"), "{guest}");
        assert!(
            guest.contains("-K SUB_UID_COUNT=0 -K SUB_GID_COUNT=0"),
            "{guest}"
        );
        for args in [&created[0], &created[3]] {
            assert!(
                !args.join(" ").contains("SUB_"),
                "profiles keep their subid range"
            );
        }
    }

    #[test]
    fn verify_pin_journal_line_never_has_the_pin() {
        let (_dir, mut svc, now) = recording_fixture(Recording::default());
        let o = svc.verify_pin("p1", "9876", now);
        let line = verify_line("p1", &o);
        assert_eq!(line, "ruya-profiles: VerifyPin p1 -> wrong-pin");
        assert!(!line.contains("9876"));
    }
}
