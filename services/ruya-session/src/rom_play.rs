//! Play of a ROM game: `Session1.LaunchItem("rom:<entry-id>", profile)` (ADR-048 A13.3-4,
//! RUY-1414).
//!
//! The app that plays it is Library1's answer (`PlayWith(profile, item)`, the one Play-with
//! store); [`decide`] turns that answer into a launch or a refusal, and it is the only way to a
//! launch with a ROM, so the only way to a launch record that grants one: **a grant follows a
//! player act** (A13.3 as amended by lead-63). Only a choice the player stored (origin `item_all`,
//! `item`, `system_all` or `system`) launches; Library1's `only` (the single installed candidate,
//! which any app can become by declaring the system), `no_app` and an empty origin answer
//! Session1's `no-app`, and the shell asks the player (Play with). So an app that declares a
//! system and is its only candidate never receives a ROM before the player chose it, and is asked
//! about again when the only candidate changes.
//!
//! [`RomLauncher::launch`] is the order: Library1's answer, then what every launch does before its
//! turn (the profiles, a stopping run of the app, the runner choice), then in the launch turn the
//! core's checks (`Session::check_launch`) and the spawn (`Session::launch_item` with the
//! [`PlayChoice`], whose item is `rom:<entry-id>`). The type is the guard: `LaunchItem::Rom` takes
//! a [`PlayChoice`], which has private fields and no constructor but [`decide`], so a second road
//! to a launch with a ROM does not compile (RUY-1663). Platform1 is not asked here: once the run is identified, its launch record
//! with the ROM goes to Platform1 (`Manage.GrantLaunch(profile, app, scope, rom)`, `lifecycle.rs`,
//! ADR-048 A15.4, RUY-1455), and a refused one stops the run (`launch-failed`). The app learns
//! its ROM from `Roms.ListRoms("held")`, and from `Roms.HeldChanged` when the record came after
//! its first call: there is no launch argument (A13.4).

use std::future::Future;
use std::time::Duration;

use zbus::Connection;

use crate::dbus::{lock, LaunchTurn, Shared};
use crate::runner_choice::{LIBRARY_IFACE, LIBRARY_NAME, LIBRARY_PATH};
use crate::session::{LaunchItem, Status};
use ruya_bus::call::ask_within;
use ruya_flatpak::valid_session_app_id;
use ruya_ids::rom_item;

/// Library1 `PlayWith`'s reply: (status, app, origin).
pub type PlayWithReply = (String, String, String);

/// The origins of a choice the player made (Library1 `PlayWith`; `play_with.rs` `Origin` there):
/// the game's own choice and the system's, each for all profiles or the profile's.
const CHOSEN_ORIGINS: [&str; 4] = ["item_all", "item", "system_all", "system"];

/// The origins that are no choice of the player: the single candidate, which any installed app
/// can become by declaring the system (lead-63, A13.3).
const UNCHOSEN_ORIGINS: [&str; 1] = ["only"];

/// The launch of a ROM that [`decide`] allowed: the app the player chose and the item
/// `rom:<entry-id>` it plays. The fields are private and [`decide`] is the only code that builds
/// one, so `Session::launch_item` (`LaunchItem::Rom`) cannot be reached with an app that no choice
/// of the player named, nor with an item that is not the one Library1 was asked about (the app id
/// and the item travel together, they cannot disagree).
///
/// Outside this module a value cannot be built:
///
/// ```compile_fail,E0451
/// use ruya_session::rom_play::PlayChoice;
/// let _ = PlayChoice {
///     app: "org.example.Emu".to_owned(),
///     item: "rom:0123456789abcdef0123456789abcdef".to_owned(),
/// };
/// ```
#[derive(Debug, PartialEq, Eq)]
pub struct PlayChoice {
    app: String,
    item: String,
}

impl PlayChoice {
    /// The app that plays the ROM.
    pub fn app_id(&self) -> &str {
        &self.app
    }

    /// The item id `rom:<entry-id>` of the ROM it plays.
    pub fn item(&self) -> &str {
        &self.item
    }

    /// A choice for a test of the core (`session.rs`, `lifecycle.rs`), which launches a ROM item
    /// without Library1. Compiled in tests only: production code has [`decide`] alone.
    #[cfg(test)]
    pub fn made_by_a_test(app: &str, entry: &str) -> Self {
        Self {
            app: app.to_owned(),
            item: rom_item(entry),
        }
    }
}

/// What Play of the ROM `entry` does with Library1's `PlayWith` reply (or why there is none): the
/// launch, or Session1's refusal. Pure, and the only rule that leads to a launch with a ROM (the
/// only code that builds a [`PlayChoice`]).
///
/// - "ok" with a chosen origin and an app id Session1 may launch: that app;
/// - "ok" with the origin `only` or "", and `no_app`: `no-app` (the player is asked);
/// - `unknown` (no such ROM in the collection) and `invalid`: `invalid`;
/// - `failed`, any other status, an origin Library1 does not define, an app id that is not one,
///   a failed call or no answer in time: `failed`.
pub fn decide(entry: &str, reply: Result<PlayWithReply, String>) -> Result<PlayChoice, Status> {
    let (status, app, origin) = match reply {
        Ok(reply) => reply,
        Err(why) => {
            eprintln!("ruya-session: Library1 PlayWith failed ({why}): the ROM is not launched");
            return Err(Status::Failed);
        }
    };
    match status.as_str() {
        "ok" => {}
        "no_app" => return Err(Status::NoApp),
        "unknown" | "invalid" => return Err(Status::Invalid),
        other => {
            eprintln!("ruya-session: Library1 PlayWith answered \"{other}\"");
            return Err(Status::Failed);
        }
    }
    if origin.is_empty() || UNCHOSEN_ORIGINS.contains(&origin.as_str()) {
        // A suggestion, not a choice: the shell asks the player, whose answer is stored.
        return Err(Status::NoApp);
    }
    if !CHOSEN_ORIGINS.contains(&origin.as_str()) {
        eprintln!("ruya-session: Library1 PlayWith answered the origin {origin:?}");
        return Err(Status::Failed);
    }
    if !valid_session_app_id(&app) {
        eprintln!("ruya-session: Library1 PlayWith answered the app {app:?}");
        return Err(Status::Failed);
    }
    Ok(PlayChoice {
        app,
        item: rom_item(entry),
    })
}

/// `Library1.PlayWith(profile, item)` over `connection`: (status, app, origin).
pub async fn ask_play_with(
    connection: &Connection,
    profile: &str,
    item: &str,
) -> zbus::Result<PlayWithReply> {
    connection
        .call_method(
            Some(LIBRARY_NAME),
            LIBRARY_PATH,
            Some(LIBRARY_IFACE),
            "PlayWith",
            &(profile, item),
        )
        .await?
        .body()
        .deserialize()
}

/// What Play of a ROM goes through besides the call's own arguments: the session, the launch turn
/// every `Launch` and `LaunchItem` takes, and how long Library1 may take
/// (`runner_choice::ASK_LIMIT` on the bus).
pub struct RomLauncher<'a> {
    pub session: &'a Shared,
    pub turn: &'a LaunchTurn,
    pub limit: Duration,
}

impl RomLauncher<'_> {
    /// `LaunchItem("rom:<entry>", profile)`: the status and the instance ("" unless "ok").
    ///
    /// `ask(item)` is Library1's answer for the item `rom:<entry>`, waited for at most `limit`;
    /// `ready(app)` is what every launch does before its turn (the profiles read again, a stopping
    /// run of the app waited for) and gives the launch arguments, `Err` for "failed". The checks
    /// and the spawn happen in one turn, which every `Launch` and `LaunchItem` takes: a second Play
    /// of a ROM for the same app finds the first one's run there and is "already-running".
    pub async fn launch<A, AF, R, RF>(
        &self,
        entry: &str,
        profile: &str,
        unix: i64,
        ask: A,
        ready: R,
    ) -> (Status, String)
    where
        A: FnOnce(String) -> AF,
        AF: Future<Output = zbus::Result<PlayWithReply>>,
        R: FnOnce(String) -> RF,
        RF: Future<Output = Result<Vec<String>, ()>>,
    {
        let asked = ask(rom_item(entry));
        let choice = match decide(entry, ask_within(self.limit, asked).await) {
            Ok(choice) => choice,
            Err(status) => return (status, String::new()),
        };
        let Ok(launch_args) = ready(choice.app_id().to_owned()).await else {
            return (Status::Failed, String::new());
        };
        let _turn = self.turn.lock().await;
        if let Err(status) = lock(self.session).check_launch(choice.app_id(), profile) {
            return (status, String::new());
        }
        lock(self.session).launch_item(LaunchItem::Rom(choice), profile, unix, &launch_args)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dbus::DynSpawner;
    use crate::directory::ProfileSnapshot;
    use crate::session::Session;
    use crate::spawner::FakeSpawner;
    use futures_lite::future::block_on;
    use std::sync::{Arc, Mutex};

    const EMU: &str = "org.example.Emu";
    const ENTRY: &str = "0123456789abcdef0123456789abcdef";
    const LIMIT: Duration = Duration::from_secs(5);

    fn reply(status: &str, app: &str, origin: &str) -> Result<PlayWithReply, String> {
        Ok((status.to_owned(), app.to_owned(), origin.to_owned()))
    }

    #[test]
    fn only_a_choice_the_player_made_launches() {
        for origin in ["item_all", "item", "system_all", "system"] {
            let choice = decide(ENTRY, reply("ok", EMU, origin)).expect(origin);
            assert_eq!(choice.app_id(), EMU, "{origin}");
            assert_eq!(choice.item(), format!("rom:{ENTRY}"), "{origin}");
        }
        // The single candidate is a suggestion: the player is asked (lead-63, A13.3).
        assert_eq!(decide(ENTRY, reply("ok", EMU, "only")), Err(Status::NoApp));
        assert_eq!(decide(ENTRY, reply("ok", EMU, "")), Err(Status::NoApp));
        assert_eq!(decide(ENTRY, reply("no_app", "", "")), Err(Status::NoApp));
        assert_eq!(
            decide(ENTRY, reply("unknown", "", "")),
            Err(Status::Invalid)
        );
        assert_eq!(
            decide(ENTRY, reply("invalid", "", "")),
            Err(Status::Invalid)
        );
        assert_eq!(decide(ENTRY, reply("failed", "", "")), Err(Status::Failed));
        assert_eq!(
            decide(ENTRY, reply("not_allowed", "", "")),
            Err(Status::Failed)
        );
        // An origin Library1 does not define, or an app id Session1 may not launch.
        assert_eq!(
            decide(ENTRY, reply("ok", EMU, "player")),
            Err(Status::Failed)
        );
        assert_eq!(
            decide(ENTRY, reply("ok", "", "system")),
            Err(Status::Failed)
        );
        assert_eq!(
            decide(ENTRY, reply("ok", "../x", "system")),
            Err(Status::Failed)
        );
        assert_eq!(
            decide(ENTRY, Err("no answer".to_owned())),
            Err(Status::Failed)
        );
        assert_eq!(Status::NoApp.as_str(), "no-app");
    }

    struct Console {
        shared: Shared,
        spy: FakeSpawner,
        turn: LaunchTurn,
    }

    /// p1 and p2, EMU and another emulator installed, nothing running.
    fn console() -> Console {
        let fake = FakeSpawner::new()
            .with_app(EMU)
            .with_app("org.example.Other");
        let spy = fake.observer();
        let spawner: DynSpawner = Box::new(fake);
        let dir = ProfileSnapshot::new(["p1".to_owned(), "p2".to_owned()]);
        Console {
            shared: Arc::new(Mutex::new(Session::new(spawner, dir, Vec::new()))),
            spy,
            turn: Arc::new(async_lock::Mutex::new(())),
        }
    }

    impl Console {
        fn starts(&self) -> Vec<String> {
            self.spy
                .calls()
                .into_iter()
                .filter(|c| c.starts_with("start "))
                .collect()
        }
    }

    /// Play of ENTRY as `profile`, Library1 answering `answer`.
    fn play(
        c: &Console,
        limit: Duration,
        profile: &str,
        answer: Result<PlayWithReply, String>,
    ) -> (Status, String) {
        let launcher = RomLauncher {
            session: &c.shared,
            turn: &c.turn,
            limit,
        };
        let ask = |_item: String| async move { answer.map_err(zbus::Error::Failure) };
        block_on(launcher.launch(ENTRY, profile, 7, ask, |_| async { Ok(Vec::new()) }))
    }

    #[test]
    fn a_chosen_app_runs_with_the_rom_as_its_item() {
        let c = console();
        let (status, instance) = play(&c, LIMIT, "p1", reply("ok", EMU, "system"));
        assert_eq!(status, Status::Ok);
        assert_eq!(c.starts(), [format!("start ruya-p1 {EMU}")]);
        // The record carries the ROM: now-playing, play time and the launch record (its ROM,
        // `lifecycle.rs`) name rom:<entry-id>.
        let list = lock(&c.shared).list();
        assert_eq!(list.len(), 1);
        assert_eq!(
            (
                list[0].instance.as_str(),
                list[0].app_id.as_str(),
                list[0].item.as_str()
            ),
            (instance.as_str(), EMU, format!("rom:{ENTRY}").as_str())
        );
    }

    #[test]
    fn a_chosen_port_runs_with_the_rom_and_its_runner_is_asked_for() {
        // RUY-2095: a .play port made for the ROM, the player's choice for this game.
        const PORT: &str = "play.org.example.dx";
        let spawner: DynSpawner = Box::new(FakeSpawner::new().with_app(PORT));
        let dir = ProfileSnapshot::new(["p1".to_owned()]);
        let shared: Shared = Arc::new(Mutex::new(Session::new(spawner, dir, Vec::new())));
        let turn: LaunchTurn = Arc::new(async_lock::Mutex::new(()));
        let launcher = RomLauncher {
            session: &shared,
            turn: &turn,
            limit: LIMIT,
        };
        let play = |origin: &'static str, runners: Arc<Mutex<Vec<String>>>| {
            let ask = move |_item: String| async move {
                reply("ok", PORT, origin).map_err(zbus::Error::Failure)
            };
            let runner = move |app: String| {
                runners.lock().unwrap().push(app);
                async { Ok(Vec::new()) }
            };
            block_on(launcher.launch(ENTRY, "p1", 7, ask, runner)).0
        };
        let runners = Arc::new(Mutex::new(Vec::new()));
        assert_eq!(play("only", runners.clone()), Status::NoApp, "not chosen");
        assert_eq!(play("item", runners.clone()), Status::Ok);
        assert_eq!(*runners.lock().unwrap(), [PORT]);
        let list = lock(&shared).list();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].app_id, PORT);
        assert_eq!(list[0].item, format!("rom:{ENTRY}"));
    }

    #[test]
    fn library1_is_asked_about_the_item_that_is_then_launched() {
        let c = console();
        let launcher = RomLauncher {
            session: &c.shared,
            turn: &c.turn,
            limit: LIMIT,
        };
        let asked = Mutex::new(Vec::new());
        let ask = |item: String| {
            asked.lock().unwrap().push(item);
            async { Ok(("ok".to_owned(), EMU.to_owned(), "item".to_owned())) }
        };
        let got = block_on(launcher.launch(ENTRY, "p1", 7, ask, |_| async { Ok(Vec::new()) }));
        assert_eq!(got.0, Status::Ok);
        assert_eq!(*asked.lock().unwrap(), [format!("rom:{ENTRY}")]);
        assert_eq!(lock(&c.shared).list()[0].item, format!("rom:{ENTRY}"));
    }

    #[test]
    fn no_choice_answers_no_app_and_starts_nothing() {
        for answer in [
            reply("ok", EMU, "only"),
            reply("ok", EMU, ""),
            reply("no_app", "", ""),
        ] {
            let c = console();
            assert_eq!(
                play(&c, LIMIT, "p1", answer.clone()).0,
                Status::NoApp,
                "{answer:?}"
            );
            assert!(c.starts().is_empty(), "{answer:?}");
        }
    }

    #[test]
    fn an_app_that_is_the_only_candidate_gets_no_rom_until_the_player_chose_it() {
        // Abuse case (lead-60/63): any installed app may declare any system. Alone, it is
        // Library1's "only" candidate; that never starts it with the ROM. Once the player picked
        // it (SetPlayWith "system:<id>"), Library1 answers "system" and it runs with the ROM.
        let hostile = "org.example.Other";
        let c = console();
        for _ in 0..3 {
            assert_eq!(
                play(&c, LIMIT, "p1", reply("ok", hostile, "only")).0,
                Status::NoApp
            );
        }
        assert!(c.starts().is_empty(), "started without a choice");
        assert_eq!(
            play(&c, LIMIT, "p1", reply("ok", hostile, "system")).0,
            Status::Ok
        );
        assert_eq!(c.starts(), [format!("start ruya-p1 {hostile}")]);
    }

    #[test]
    fn a_running_emulator_is_already_running_and_starts_nothing() {
        let c = console();
        assert_eq!(lock(&c.shared).launch(EMU, "p1", 1, &[]).0, Status::Ok);
        assert_eq!(
            play(&c, LIMIT, "p1", reply("ok", EMU, "item")).0,
            Status::AlreadyRunning
        );
        assert_eq!(c.starts().len(), 1, "nothing more started");
    }

    #[test]
    fn a_refused_check_starts_nothing() {
        let c = console();
        // Not installed (any more), and a profile that is not one.
        assert_eq!(
            play(&c, LIMIT, "p1", reply("ok", "org.example.Gone", "system")).0,
            Status::UnknownApp
        );
        assert_eq!(
            play(&c, LIMIT, "p9", reply("ok", EMU, "system")).0,
            Status::UnknownProfile
        );
        assert!(c.starts().is_empty());
    }

    #[test]
    fn a_library_that_does_not_answer_launches_nothing() {
        let c = console();
        let launcher = RomLauncher {
            session: &c.shared,
            turn: &c.turn,
            limit: Duration::from_millis(50),
        };
        let silent = |_item: String| futures_lite::future::pending::<zbus::Result<PlayWithReply>>();
        let got = block_on(launcher.launch(ENTRY, "p1", 7, silent, |_| async { Ok(Vec::new()) }));
        assert_eq!(got.0, Status::Failed);
        assert!(c.starts().is_empty());
    }

    #[test]
    fn two_plays_of_one_emulator_start_it_once_with_one_rom() {
        // The second Play waits for the turn and finds the first run: one run, one ROM item.
        let c = console();
        let launcher = RomLauncher {
            session: &c.shared,
            turn: &c.turn,
            limit: LIMIT,
        };
        let other = "fedcba9876543210fedcba9876543210";
        let ready = |_: String| async {
            // The launch takes a moment: the other Play arrives meanwhile.
            async_io::Timer::after(Duration::from_millis(30)).await;
            Ok(Vec::new())
        };
        let answer =
            |_item: String| async { Ok(("ok".to_owned(), EMU.to_owned(), "system".to_owned())) };
        let (first, second) = block_on(futures_lite::future::zip(
            launcher.launch(ENTRY, "p1", 7, answer, ready),
            launcher.launch(other, "p1", 7, answer, ready),
        ));
        let mut statuses = [first.0, second.0];
        statuses.sort_by_key(|s| s.as_str());
        assert_eq!(statuses, [Status::AlreadyRunning, Status::Ok]);
        assert_eq!(c.starts().len(), 1);
        let list = lock(&c.shared).list();
        assert!(
            [format!("rom:{ENTRY}"), format!("rom:{other}")].contains(&list[0].item),
            "{list:?}"
        );
    }
}
