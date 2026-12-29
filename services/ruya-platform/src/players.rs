//! `org.ruyaos.Platform1.Players` (RUY-2362, ADR-022 amendment "who is playing"): which seats are
//! taken, in which colour, and whether a controller is away. Pure: `input1.rs` brings the seats,
//! `players_dbus.rs` answers and sends.
//!
//! What an app sees comes from three things: who is signed in, everybody's colour (both Profiles1)
//! and Input1's seats ([`Players::view`]). They change one after the other, so the seats count only
//! while their seat 1 is the signed-in profile; else there is seat 1 alone.
//!
//! A connection follows from its first `GetPlayers` that was `ok`, and is told once that its last
//! answer is no longer right ([`Players::tell`]), until it asks again. Input1 gives a taken seat to
//! another person in one step; an app must never take one person for another, so the seat is left
//! out of that connection's next answer, which makes the next signal ([`Players::get`]).
//!
//! A profile id stays in here: it tells two people in one seat apart and is in no answer.

use std::any::Any;
use std::collections::{BTreeMap, BTreeSet};
use std::time::Instant;

use ruya_looks::Looks;
use ruya_profiles_client::Directory;

use crate::door::{Gate, Platform};
use crate::identity::{Caller, Identity};
use crate::lifecycle::MAX_NAMES;
use crate::record::Table;
use crate::registry::Handler;
use crate::Status;

pub const INTERFACE: &str = "org.ruyaos.Platform1.Players";
/// How many seats the console has (Input1, ADR-017).
pub const SEATS: u32 = 4;
/// A Player record's keys (Platform1.xml).
pub const PLAYER_KEYS: Table = &[
    ("slot", "u"),
    ("away", "b"),
    ("color", "u"),
    ("name", "s"),
    ("shared", "b"),
    ("id", "s"),
    ("avatar", "s"),
];

/// A taken seat, as far as the door keeps what Input1 says: not which device. It has no `Debug`, so
/// that no log line can hold who sits where.
#[derive(Clone, PartialEq, Eq)]
pub struct Seat {
    /// 1 to [`SEATS`].
    pub slot: u32,
    pub profile: String,
    /// No controller of the seat is connected.
    pub away: bool,
}

/// What an app is told of a taken seat.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Player {
    pub slot: u32,
    pub away: bool,
    /// 0xRRGGBB.
    pub color: u32,
}

impl Player {
    pub fn name(&self) -> String {
        format!("Player {}", self.slot)
    }
}

/// A taken seat: what an app is told of it, and who it is, which it is not told.
#[derive(Clone, PartialEq, Eq)]
struct Taken {
    profile: String,
    player: Player,
}

/// A connection that follows the players.
struct Follower {
    /// (profile, scope) of its instance.
    instance: (String, String),
    /// Its last answer.
    seen: Vec<Taken>,
    /// It was told of a change and did not ask again.
    unread: bool,
    /// Its answers that are not sent yet: nothing is told before them.
    answering: u32,
}

/// The state of the capability (the module's comment).
#[derive(Default)]
pub struct Players {
    /// The signed-in profile, "" for nobody.
    active: String,
    /// Everybody's colour id, by profile (`Directory::colors`).
    colors: BTreeMap<String, String>,
    looks: Looks,
    /// Input1's seats, by slot; `None` while it does not answer.
    seats: Option<Vec<Seat>>,
    /// By unique bus name.
    followers: BTreeMap<String, Follower>,
    /// The connections to send a PlayersChanged.
    outbox: BTreeSet<String>,
}

impl Players {
    /// The taken seats now, by slot. Of seats 2 to 4 only those whose person Profiles1 already
    /// listed: until then their colour is not known.
    fn view(&self) -> Vec<Taken> {
        if self.active.is_empty() {
            return Vec::new();
        }
        let alone = [Seat {
            slot: 1,
            profile: self.active.clone(),
            away: false,
        }];
        let current = self.seats.as_deref().filter(|seats| {
            seats
                .iter()
                .any(|s| s.slot == 1 && s.profile == self.active)
        });
        current
            .unwrap_or(&alone)
            .iter()
            .filter_map(|seat| {
                let color = match self.colors.get(&seat.profile) {
                    Some(id) => id.as_str(),
                    None if seat.slot == 1 => "",
                    None => return None,
                };
                Some(Taken {
                    profile: seat.profile.clone(),
                    player: Player {
                        slot: seat.slot,
                        away: seat.away,
                        color: self.looks.rgb_of(color),
                    },
                })
            })
            .collect()
    }

    /// `GetPlayers` of the connection `name` of the instance `id` (the door admitted it): the
    /// players, and it follows from now on. A seat that another person has than in its last answer
    /// is left out of this one. [`Players::replied`] must follow once the answer was sent.
    fn get(&mut self, id: &Identity, name: &str) -> Result<Vec<Player>, Status> {
        let instance = (id.profile.clone(), id.scope.clone());
        if !self.followers.contains_key(name) {
            let of_instance = |f: &&Follower| f.instance == instance;
            if self.followers.values().filter(of_instance).count() >= MAX_NAMES {
                return Err(Status::RateLimited);
            }
        }
        let mut seen = self.view();
        let follower = self
            .followers
            .entry(name.to_owned())
            .or_insert_with(|| Follower {
                instance,
                seen: Vec::new(),
                unread: false,
                answering: 0,
            });
        seen.retain(|now| {
            let last = &follower.seen;
            !last
                .iter()
                .any(|l| l.player.slot == now.player.slot && l.profile != now.profile)
        });
        let players = seen.iter().map(|t| t.player).collect();
        follower.seen = seen;
        follower.unread = false;
        follower.answering += 1;
        self.outbox.remove(name);
        Ok(players)
    }

    /// An answer of the connection `name` was sent: what changed meanwhile is told now.
    fn replied(&mut self, name: &str) {
        if let Some(follower) = self.followers.get_mut(name) {
            follower.answering = follower.answering.saturating_sub(1);
        }
        self.tell();
    }

    /// Queues a PlayersChanged for each follower whose last answer is no longer right: once until it
    /// asks again, never before an answer that is on its way, and only to the signed-in profile's
    /// apps (the others are frozen; [`Handler::profiles_read`] comes back here when theirs returns).
    fn tell(&mut self) {
        let now = self.view();
        for (name, follower) in &mut self.followers {
            if follower.instance.0 != self.active {
                // Its profile left before the signal was sent: it is told when that is back.
                if self.outbox.remove(name) {
                    follower.unread = false;
                }
            } else if !follower.unread && follower.answering == 0 && follower.seen != now {
                follower.unread = true;
                self.outbox.insert(name.clone());
            }
        }
    }

    fn end_where(&mut self, gone: impl Fn(&str, &(String, String)) -> bool) {
        self.followers.retain(|name, f| !gone(name, &f.instance));
        let followers = &self.followers;
        self.outbox.retain(|name| followers.contains_key(name));
    }
}

impl Handler for Players {
    fn name_gone(&mut self, name: &str) {
        self.end_where(|n, _| n == name);
    }
    fn profile_gone(&mut self, profile: &str) {
        self.end_where(|_, (p, _)| p == profile);
    }
    fn instance_ended(&mut self, profile: &str, scope: &str) {
        self.end_where(|_, (p, s)| p == profile && s == scope);
    }
    fn profiles_read(&mut self, active: &str, known: &Directory) {
        self.active = active.to_owned();
        self.colors = known.colors.clone();
        self.tell();
    }
    fn as_any_mut(&mut self) -> &mut dyn Any {
        self
    }
}

fn handler(door: &mut Platform) -> Result<&mut Players, Status> {
    door.registry_mut()
        .handler_mut::<Players>(INTERFACE)
        .ok_or(Status::Failed)
}

/// `Players.GetPlayers` from `caller`: the signed-in profile's apps only. After an `Ok` the adapter
/// calls [`replied`] once the answer was sent.
pub fn get(door: &mut Platform, caller: &Caller<'_>, now: Instant) -> Result<Vec<Player>, Status> {
    let id = door.identify_caller(caller, Gate::ActiveProfile, now)?;
    handler(door)?.get(&id, caller.name)
}

/// [`Players::replied`] for the adapter.
pub fn replied(door: &mut Platform, name: &str) {
    if let Ok(players) = handler(door) {
        players.replied(name);
    }
}

/// Input1's seats, by slot; `None` when it did not answer.
pub fn set_seats(door: &mut Platform, seats: Option<Vec<Seat>>) {
    if let Ok(players) = handler(door) {
        players.seats = seats;
        players.tell();
    }
}

/// The catalogue the colours are looked up in (read at start; an empty one until then).
pub fn set_looks(door: &mut Platform, looks: Looks) {
    if let Ok(players) = handler(door) {
        players.looks = looks;
        players.tell();
    }
}

/// Takes the connections to send a PlayersChanged.
pub fn drain(door: &mut Platform) -> Vec<String> {
    handler(door).map_or_else(
        |_| Vec::new(),
        |players| std::mem::take(&mut players.outbox).into_iter().collect(),
    )
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::door::tests::{assert_hooks_only, App, Fixture, World, APP, OTHER};
    use std::time::Duration;

    const CATALOGUE: &str = "[[color]]\nid = \"red\"\nvalue = \"#aa0000\"\n\
                             [[color]]\nid = \"green\"\nvalue = \"#00aa00\"\n\
                             [[color]]\nid = \"blue\"\nvalue = \"#0000aa\"\n";

    /// ListLooks' directory: (id, colour id), "" for a temporary guest.
    fn known(looks: &[(&str, &str)]) -> Directory {
        let (guests, kept): (Vec<_>, Vec<_>) = looks.iter().partition(|(_, c)| c.is_empty());
        let mut dir = Directory::of(
            kept.iter().map(|(id, _)| (*id, "standard")),
            guests.iter().map(|(id, _)| *id),
        );
        dir.colors = looks
            .iter()
            .map(|(id, c)| ((*id).to_owned(), (*c).to_owned()))
            .collect();
        dir
    }

    const EVERYBODY: &[(&str, &str)] =
        &[("p1", "red"), ("p2", "green"), ("p3", "blue"), ("g1", "")];

    /// The door with p1 signed in and [`EVERYBODY`], and Input1's seats from [`Table::sit`].
    struct Table {
        f: Fixture,
        now: Instant,
    }

    impl Table {
        /// p1 alone in seat 1, and the door's callers `apps` (the n of `pn`, the app, the instance).
        fn new(apps: &[(u32, &str, &str)]) -> (Table, Vec<App>) {
            let mut world = World::new();
            let apps = apps
                .iter()
                .map(|(n, app, i)| world.app(*n, app, i))
                .collect();
            let mut f = world.door();
            let registry = f.door.registry_mut();
            registry
                .register_hooks(INTERFACE, Box::<Players>::default())
                .expect("registers");
            set_looks(&mut f.door, Looks::parse(CATALOGUE).expect("parses"));
            let now = f.now;
            let mut t = Table { f, now };
            t.profiles("p1", EVERYBODY);
            t.sit(&[(1, "p1", false)]);
            (t, apps)
        }

        fn profiles(&mut self, active: &str, looks: &[(&str, &str)]) {
            self.f.door.follow_profiles(known(looks), active, self.now);
        }

        fn sit(&mut self, seats: &[(u32, &str, bool)]) {
            let seat = |(slot, profile, away): &(u32, &str, bool)| Seat {
                slot: *slot,
                profile: (*profile).to_owned(),
                away: *away,
            };
            set_seats(&mut self.f.door, Some(seats.iter().map(seat).collect()));
        }

        /// GetPlayers up to where its reply is sent, one second after the call before it.
        fn call(&mut self, app: &App) -> Result<String, Status> {
            self.now += Duration::from_secs(1);
            answer(&mut self.f.door, app, self.now)
        }

        /// The whole GetPlayers: its answer, and its reply is sent.
        fn ask(&mut self, app: &App) -> String {
            let answer = self.call(app).expect("answered");
            replied(&mut self.f.door, &app.name);
            answer
        }

        /// Who is told since the last look.
        fn told(&mut self) -> Vec<String> {
            drain(&mut self.f.door)
        }

        /// `app` alone is told, and asks: its answer.
        fn told_and_asks(&mut self, app: &App) -> String {
            assert_eq!(self.told(), [app.name.as_str()]);
            self.ask(app)
        }
    }

    /// A door with p1 signed in and [`EVERYBODY`], and nobody's seats.
    pub fn door() -> Platform {
        Table::new(&[]).0.f.door
    }

    /// [`door`] with an app of p1 that asked once and saw p1's red.
    pub fn followed() -> (Platform, App) {
        let (t, app) = asked();
        (t.f.door, app)
    }

    /// GetPlayers up to where its reply is sent, as words.
    pub fn answer(door: &mut Platform, app: &App, now: Instant) -> Result<String, Status> {
        let word = |p: &Player| {
            let away = if p.away { " away" } else { "" };
            format!("{} {:06x}{away}", p.slot, p.color)
        };
        let players = get(door, &app.caller(), now)?;
        Ok(players.iter().map(word).collect::<Vec<_>>().join(", "))
    }

    /// The seats as an app would see them.
    pub fn shown(door: &mut Platform) -> String {
        let view = handler(door).expect("registered").view();
        let word = |t: &Taken| {
            let away = if t.player.away { " away" } else { "" };
            format!("{}{away}", t.player.slot)
        };
        view.iter().map(word).collect::<Vec<_>>().join(", ")
    }

    const ONE: &str = "1 aa0000";

    /// p1 at the table with one app that asked once: seat 1 alone.
    fn asked() -> (Table, App) {
        let (mut t, mut apps) = Table::new(&[(1, APP, "1")]);
        let app = apps.remove(0);
        assert_eq!(t.ask(&app), ONE);
        assert!(t.told().is_empty(), "nothing changed");
        (t, app)
    }

    #[test]
    fn no_key_gates_the_players() {
        let (mut t, apps) = Table::new(&[(1, APP, "1")]);
        assert_hooks_only::<Players>(&mut t.f.door, &apps[0].caller(), INTERFACE, t.now);
    }

    #[test]
    fn who_joins_and_who_leaves_is_told_once_each() {
        let (mut t, app) = asked();
        t.sit(&[(1, "p1", false), (2, "p2", false)]);
        assert_eq!(t.told_and_asks(&app), "1 aa0000, 2 00aa00");
        t.sit(&[(1, "p1", false), (2, "p2", false), (4, "g1", false)]);
        assert_eq!(
            t.told_and_asks(&app),
            "1 aa0000, 2 00aa00, 4 5a6478",
            "a temporary guest is grey"
        );
        t.sit(&[(1, "p1", false), (4, "g1", false)]);
        assert_eq!(t.told_and_asks(&app), "1 aa0000, 4 5a6478");
        assert!(t.told().is_empty());
    }

    #[test]
    fn a_controller_that_goes_and_comes_back_is_told() {
        let (mut t, app) = asked();
        t.sit(&[(1, "p1", true)]);
        assert_eq!(t.told_and_asks(&app), "1 aa0000 away");
        // Seat 1 after its hold ran out, and after a sign-in with the keyboard: Input1 says the same.
        t.sit(&[(1, "p1", true)]);
        assert!(t.told().is_empty(), "no change");
        t.sit(&[(1, "p1", false)]);
        assert_eq!(t.told_and_asks(&app), ONE);
        // Another pad in the same hands: the seats are the same ones.
        t.sit(&[(1, "p1", false)]);
        assert!(t.told().is_empty());
    }

    /// An app must never take one person for another, also when the two look the same.
    #[test]
    fn another_person_in_a_seat_is_seen_as_an_empty_seat_first() {
        for looks in [
            EVERYBODY,
            &[("p1", "red"), ("p2", "blue"), ("p3", "blue")][..],
        ] {
            let (mut t, app) = asked();
            t.profiles("p1", looks);
            t.sit(&[(1, "p1", false), (2, "p2", false)]);
            t.told_and_asks(&app);
            t.sit(&[(1, "p1", false), (2, "p3", false)]);
            assert_eq!(t.told_and_asks(&app), ONE, "the seat is empty first");
            assert_eq!(
                t.told_and_asks(&app),
                "1 aa0000, 2 0000aa",
                "then the new one"
            );
            assert!(t.told().is_empty());
        }
    }

    #[test]
    fn two_who_swap_their_seats_both_leave_first() {
        let (mut t, app) = asked();
        t.sit(&[(1, "p1", false), (2, "p2", false), (3, "p3", false)]);
        t.told_and_asks(&app);
        t.sit(&[(1, "p1", false), (2, "p3", false), (3, "p2", false)]);
        assert_eq!(t.told_and_asks(&app), ONE);
        assert_eq!(t.told_and_asks(&app), "1 aa0000, 2 0000aa, 3 00aa00");
    }

    #[test]
    fn the_same_person_back_before_the_app_asks_keeps_the_seat() {
        let (mut t, app) = asked();
        let both = [(1, "p1", false), (2, "p2", false)];
        t.sit(&both);
        t.told_and_asks(&app);
        t.sit(&[(1, "p1", false), (2, "p3", false)]);
        t.sit(&both);
        assert_eq!(t.told_and_asks(&app), "1 aa0000, 2 00aa00");
        assert!(t.told().is_empty(), "no empty seat was made up");
    }

    #[test]
    fn a_new_colour_is_told_and_a_person_not_listed_yet_is_left_out() {
        let (mut t, app) = asked();
        t.profiles("p1", &[("p1", "blue")]);
        assert_eq!(t.told_and_asks(&app), "1 0000aa");
        t.sit(&[(1, "p1", false), (2, "g7", false)]);
        assert!(t.told().is_empty(), "nobody knows g7's colour yet");
        t.profiles("p1", &[("p1", "blue"), ("g7", "")]);
        assert_eq!(t.told_and_asks(&app), "1 0000aa, 2 5a6478");
    }

    #[test]
    fn without_a_catalogue_everybody_is_grey() {
        let (mut t, app) = asked();
        set_looks(&mut t.f.door, Looks::default());
        assert_eq!(t.told_and_asks(&app), "1 5a6478");
    }

    /// Profiles1 and Input1 say one after the other that another profile signed in: the seats of the
    /// one before are nobody's.
    #[test]
    fn the_seats_count_only_while_their_first_is_the_signed_in_profile() {
        let (mut t, apps) = Table::new(&[(1, APP, "1"), (2, APP, "2")]);
        let old = [(1, "p1", true), (2, "p3", false)];
        t.sit(&old);
        t.profiles("p2", EVERYBODY);
        assert_eq!(t.ask(&apps[1]), "1 00aa00", "Profiles1 first");
        t.sit(&[(1, "p2", false)]);
        assert!(t.told().is_empty());
        // Input1 first: the app of p2 is told of seats that are not p2's no more.
        t.sit(&[(1, "p1", false), (3, "p3", false)]);
        assert!(t.told().is_empty());
        t.profiles("p1", EVERYBODY);
        assert_eq!(t.ask(&apps[0]), "1 aa0000, 3 0000aa");
        // Nobody is signed in: no app is.
        t.profiles("", EVERYBODY);
        assert_eq!(t.call(&apps[0]), Err(Status::NotAllowed));
        assert!(t.told().is_empty());
    }

    #[test]
    fn without_input1_there_is_seat_1_alone() {
        let (mut t, app) = asked();
        t.sit(&[(1, "p1", true), (2, "p2", false)]);
        t.told_and_asks(&app);
        set_seats(&mut t.f.door, None);
        assert_eq!(t.told_and_asks(&app), ONE);
        // It is back, and does not know who sat where until the shell seats them again.
        t.sit(&[]);
        assert!(t.told().is_empty());
        t.sit(&[(1, "p1", false), (2, "p2", false)]);
        assert_eq!(t.told_and_asks(&app), "1 aa0000, 2 00aa00");
    }

    #[test]
    fn a_change_is_told_once_until_the_app_asks_again() {
        let (mut t, app) = asked();
        for n in 0..10 {
            t.sit(&[(1, "p1", n % 2 == 0), (2, "p2", false)]);
        }
        assert_eq!(t.told(), [app.name.as_str()]);
        t.sit(&[(1, "p1", false)]);
        assert!(t.told().is_empty(), "not asked yet");
        // A refused call is no answer: it still did not hear.
        while t
            .f
            .door
            .identify_caller(&app.caller(), Gate::ActiveProfile, t.now)
            .is_ok()
        {}
        let refused = get(&mut t.f.door, &app.caller(), t.now);
        assert_eq!(refused, Err(Status::RateLimited));
        t.sit(&[(1, "p1", false), (3, "p3", false)]);
        assert!(t.told().is_empty());
        t.now += Duration::from_secs(5);
        assert_eq!(t.ask(&app), "1 aa0000, 3 0000aa");
        t.sit(&[(1, "p1", false)]);
        assert_eq!(t.told_and_asks(&app), ONE);
    }

    #[test]
    fn nothing_is_told_before_the_answer_was_sent() {
        let (mut t, app) = asked();
        assert_eq!(t.call(&app), Ok(ONE.into()));
        assert_eq!(t.call(&app), Ok(ONE.into()));
        t.sit(&[(1, "p1", true)]);
        assert!(t.told().is_empty());
        replied(&mut t.f.door, &app.name);
        assert!(t.told().is_empty(), "the second answer is still on its way");
        replied(&mut t.f.door, &app.name);
        assert_eq!(t.told_and_asks(&app), "1 aa0000 away");
    }

    /// Its apps are frozen: a signal would only wait for them.
    #[test]
    fn an_app_of_a_profile_that_left_hears_nothing_until_it_is_back() {
        let (mut t, app) = asked();
        t.sit(&[(1, "p1", false), (2, "p2", false)]);
        t.told_and_asks(&app);
        t.profiles("p2", EVERYBODY);
        t.sit(&[(1, "p2", false)]);
        t.sit(&[(1, "p2", true), (3, "p3", false)]);
        assert!(t.told().is_empty());
        assert_eq!(t.call(&app), Err(Status::NotAllowed));
        t.sit(&[(1, "p1", false)]);
        t.profiles("p1", EVERYBODY);
        assert_eq!(t.told_and_asks(&app), ONE);
        // It leaves before its signal was sent: the signal waits for its return.
        t.sit(&[(1, "p1", true)]);
        t.profiles("p2", EVERYBODY);
        assert!(t.told().is_empty());
        t.profiles("p1", EVERYBODY);
        assert_eq!(t.told_and_asks(&app), "1 aa0000 away");
        // Back with nothing changed: nothing to hear.
        t.profiles("", EVERYBODY);
        t.profiles("p1", EVERYBODY);
        assert!(t.told().is_empty());
    }

    #[test]
    fn each_connection_has_its_own_last_answer() {
        let (mut t, apps) = Table::new(&[(1, APP, "1"), (1, OTHER, "2"), (1, OTHER, "3")]);
        t.ask(&apps[0]);
        t.sit(&[(1, "p1", false), (2, "p2", false)]);
        assert_eq!(t.told(), [apps[0].name.as_str()], "nobody else asked");
        assert_eq!(t.ask(&apps[1]), "1 aa0000, 2 00aa00");
        t.sit(&[(1, "p1", false), (2, "p3", false)]);
        assert_eq!(t.told(), [apps[1].name.as_str()]);
        assert_eq!(t.ask(&apps[0]), "1 aa0000, 2 0000aa", "it never saw p2");
        assert_eq!(t.ask(&apps[1]), ONE);
    }

    #[test]
    fn an_instance_follows_with_eight_connections() {
        let nine: Vec<(u32, &str, &str)> = vec![(1, APP, "1"); MAX_NAMES + 1];
        let (mut t, apps) = Table::new(&nine);
        for app in &apps[..MAX_NAMES] {
            t.ask(app);
            t.now += Duration::from_secs(1);
        }
        assert_eq!(t.call(&apps[MAX_NAMES]), Err(Status::RateLimited));
        t.ask(&apps[0]);
        t.sit(&[(1, "p1", true)]);
        assert_eq!(t.told().len(), MAX_NAMES);
        t.f.door.name_gone(&apps[3].name, t.now);
        t.now += Duration::from_secs(5);
        assert_eq!(t.ask(&apps[MAX_NAMES]), "1 aa0000 away", "a place is free");
    }

    #[test]
    fn a_connection_an_instance_or_a_profile_that_is_gone_is_forgotten() {
        let scope = ruya_flatpak::scope::instance_scope(APP, "1").expect("valid");
        type End<'a> = &'a dyn Fn(&mut Table, &App);
        let gone: [End<'_>; 3] = [
            &|t, app| t.f.door.name_gone(&app.name, t.now),
            &|t, _| t.f.door.instance_ended("p1", &scope),
            &|t, _| t.profiles("", &[("p2", "green")]),
        ];
        for end in gone {
            let (mut t, app) = asked();
            t.sit(&[(1, "p1", true)]);
            end(&mut t, &app);
            assert!(t.told().is_empty(), "its signal goes with it");
            t.profiles("p1", EVERYBODY);
            t.sit(&[(1, "p1", false), (2, "p2", false)]);
            assert!(t.told().is_empty());
            replied(&mut t.f.door, &app.name);
        }
    }
}
