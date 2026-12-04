//! Play of a ROM game: `Session1.LaunchItem("rom:<entry-id>", profile)` (ADR-048 A13.3-4,
//! RUY-1414).
//!
//! The app that plays it is Library1's answer (`PlayWith(profile, item)`, the one Play-with
//! store); [`decide`] turns that answer into a launch or a refusal, and it is the only way to a
//! `GrantLaunch`: **a grant follows a player act** (A13.3 as amended by lead-63). Only a choice the
//! player stored (origin `item_all`, `item`, `system_all` or `system`) launches; Library1's `only`
//! (the single installed candidate, which any app can become by declaring the system), `no_app`
//! and an empty origin answer Session1's `no-app`, and the shell asks the player (Play with). So
//! an app that declares a system and is its only candidate never receives a ROM before the player
//! chose it, and is asked about again when the only candidate changes.
//!
//! [`RomLauncher::launch`] is the order: Library1's answer, then what every launch does before its turn
//! (the profiles, a stopping run of the app, the runner choice), then in the launch turn the
//! core's checks (`Session::check_launch`), Platform1's `GrantLaunch`, and the spawn
//! (`Session::launch_item` with the item `rom:<entry-id>`). A refusal of a check grants nothing; a
//! grant that is not "ok" (or does not come within its limit) spawns nothing ("failed"). The app
//! learns its ROM from `Roms.ListRoms("held")` once it registered: there is no launch argument
//! (A13.4).

use std::future::Future;
use std::time::Duration;

use zbus::Connection;

use crate::dbus::{lock, LaunchTurn, Shared};
use crate::lifecycle::{grant_launch, Grant};
use crate::runner_choice::{ask_within, LIBRARY_IFACE, LIBRARY_NAME, LIBRARY_PATH};
use crate::session::Status;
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

/// What Play of a ROM does with Library1's `PlayWith` reply (or why there is none): the app to
/// launch, or Session1's refusal. Pure, and the only rule that leads to a `GrantLaunch`.
///
/// - "ok" with a chosen origin and an app id Session1 may launch: that app;
/// - "ok" with the origin `only` or "", and `no_app`: `no-app` (the player is asked);
/// - `unknown` (no such ROM in the collection) and `invalid`: `invalid`;
/// - `failed`, any other status, an origin Library1 does not define, an app id that is not one,
///   a failed call or no answer in time: `failed`.
pub fn decide(reply: Result<PlayWithReply, String>) -> Result<String, Status> {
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
    Ok(app)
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
/// every `Launch` and `LaunchItem` takes, Platform1's `GrantLaunch`, and how long Library1 and
/// Platform1 may each take (`runner_choice::ASK_LIMIT` on the bus).
pub struct RomLauncher<'a> {
    pub session: &'a Shared,
    pub turn: &'a LaunchTurn,
    pub grant: &'a Grant,
    pub limit: Duration,
}

impl RomLauncher<'_> {
    /// `LaunchItem("rom:<entry>", profile)`: the status and the instance ("" unless "ok").
    ///
    /// `play_with` is Library1's answer and the grant Platform1's, each waited for at most
    /// `limit`; `ready(app)` is what every launch does before its turn (the profiles read again,
    /// a stopping run of the app waited for) and gives the launch arguments, `Err` for "failed".
    /// The checks, the grant and the spawn happen in one turn, which every `Launch` and
    /// `LaunchItem` takes: a second Play of a ROM for the same app finds the first one's run there
    /// and is "already-running", so a pending grant is never replaced by another before its run
    /// started (Platform1 keeps one per profile and app). A spawn that fails after the grant
    /// leaves it pending until it ends unbound (60 s, Platform1's `PENDING_FOR`), for the app the
    /// player chose.
    pub async fn launch<R, RF>(
        &self,
        entry: &str,
        profile: &str,
        unix: i64,
        play_with: impl Future<Output = zbus::Result<PlayWithReply>>,
        ready: R,
    ) -> (Status, String)
    where
        R: FnOnce(String) -> RF,
        RF: Future<Output = Result<Vec<String>, ()>>,
    {
        let app = match decide(ask_within(self.limit, play_with).await) {
            Ok(app) => app,
            Err(status) => return (status, String::new()),
        };
        let Ok(launch_args) = ready(app.clone()).await else {
            return (Status::Failed, String::new());
        };
        let _turn = self.turn.lock().await;
        if let Err(status) = lock(self.session).check_launch(&app, profile) {
            return (status, String::new());
        }
        if let Err(why) = grant_launch(self.grant, self.limit, profile, &app, entry).await {
            eprintln!(
                "ruya-session: no launch grant of rom:{entry} for {app} of {profile} ({why}): not launched"
            );
            return (Status::Failed, String::new());
        }
        lock(self.session).launch_item(&app, &rom_item(entry), profile, unix, &launch_args)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dbus::DynSpawner;
    use crate::directory::ProfileSnapshot;
    use crate::lifecycle::Reply;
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
            assert_eq!(
                decide(reply("ok", EMU, origin)),
                Ok(EMU.to_owned()),
                "{origin}"
            );
        }
        // The single candidate is a suggestion: the player is asked (lead-63, A13.3).
        assert_eq!(decide(reply("ok", EMU, "only")), Err(Status::NoApp));
        assert_eq!(decide(reply("ok", EMU, "")), Err(Status::NoApp));
        assert_eq!(decide(reply("no_app", "", "")), Err(Status::NoApp));
        assert_eq!(decide(reply("unknown", "", "")), Err(Status::Invalid));
        assert_eq!(decide(reply("invalid", "", "")), Err(Status::Invalid));
        assert_eq!(decide(reply("failed", "", "")), Err(Status::Failed));
        assert_eq!(decide(reply("not_allowed", "", "")), Err(Status::Failed));
        // An origin Library1 does not define, or an app id Session1 may not launch.
        assert_eq!(decide(reply("ok", EMU, "player")), Err(Status::Failed));
        assert_eq!(decide(reply("ok", "", "system")), Err(Status::Failed));
        assert_eq!(decide(reply("ok", "../x", "system")), Err(Status::Failed));
        assert_eq!(decide(Err("no answer".to_owned())), Err(Status::Failed));
        assert_eq!(Status::NoApp.as_str(), "no-app");
    }

    /// The fake Platform1's `GrantLaunch`: each call (profile, app, ROM) and whether anything had
    /// been started when it came.
    type GrantLog = Arc<Mutex<Vec<(String, String, String, bool)>>>;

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

    /// A Platform1 that logs each grant and answers `answer()`.
    fn grant(spy: &FakeSpawner, answer: fn() -> Reply) -> (Grant, GrantLog) {
        let log: GrantLog = Arc::default();
        let (seen, spy) = (log.clone(), spy.observer());
        let grant: Grant = Arc::new(move |profile, app, rom| {
            let started = spy.calls().iter().any(|c| c.starts_with("start "));
            seen.lock().unwrap().push((profile, app, rom, started));
            answer()
        });
        (grant, log)
    }

    fn ok() -> Reply {
        Box::pin(async { Ok("ok".to_owned()) })
    }

    /// Play of ENTRY as `profile`, Library1 answering `answer`.
    fn play(
        c: &Console,
        grant: &Grant,
        limit: Duration,
        profile: &str,
        answer: Result<PlayWithReply, String>,
    ) -> (Status, String) {
        let launcher = RomLauncher {
            session: &c.shared,
            turn: &c.turn,
            grant,
            limit,
        };
        let play_with = async move { answer.map_err(zbus::Error::Failure) };
        block_on(launcher.launch(ENTRY, profile, 7, play_with, |_| async { Ok(Vec::new()) }))
    }

    #[test]
    fn a_chosen_app_is_granted_the_rom_before_it_runs() {
        let c = console();
        let (grant, log) = grant(&c.spy, ok);
        let (status, instance) = play(&c, &grant, LIMIT, "p1", reply("ok", EMU, "system"));
        assert_eq!(status, Status::Ok);
        assert_eq!(c.starts(), [format!("start ruya-p1 {EMU}")]);
        assert_eq!(
            *log.lock().unwrap(),
            [("p1".into(), EMU.into(), ENTRY.into(), false)],
            "one grant of that ROM for that app, before anything started"
        );
        // The record carries the ROM: now-playing and play time name rom:<entry-id>.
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
    fn no_choice_answers_no_app_and_grants_nothing() {
        for answer in [
            reply("ok", EMU, "only"),
            reply("ok", EMU, ""),
            reply("no_app", "", ""),
        ] {
            let c = console();
            let (grant, log) = grant(&c.spy, ok);
            assert_eq!(
                play(&c, &grant, LIMIT, "p1", answer.clone()).0,
                Status::NoApp,
                "{answer:?}"
            );
            assert!(log.lock().unwrap().is_empty(), "{answer:?}");
            assert!(c.starts().is_empty(), "{answer:?}");
        }
    }

    #[test]
    fn an_app_that_is_the_only_candidate_gets_no_rom_until_the_player_chose_it() {
        // Abuse case (lead-60/63): any installed app may declare any system. Alone, it is
        // Library1's "only" candidate; that never grants it the ROM. Once the player picked it
        // (SetPlayWith "system:<id>"), Library1 answers "system" and the launch grants.
        let hostile = "org.example.Other";
        let c = console();
        let (grant, log) = grant(&c.spy, ok);
        for _ in 0..3 {
            assert_eq!(
                play(&c, &grant, LIMIT, "p1", reply("ok", hostile, "only")).0,
                Status::NoApp
            );
        }
        assert!(log.lock().unwrap().is_empty(), "granted without a choice");
        assert!(c.starts().is_empty());
        assert_eq!(
            play(&c, &grant, LIMIT, "p1", reply("ok", hostile, "system")).0,
            Status::Ok
        );
        assert_eq!(log.lock().unwrap().len(), 1);
        assert_eq!(log.lock().unwrap()[0].1, hostile);
    }

    #[test]
    fn a_running_emulator_is_already_running_and_grants_nothing() {
        let c = console();
        assert_eq!(lock(&c.shared).launch(EMU, "p1", 1, &[]).0, Status::Ok);
        let (grant, log) = grant(&c.spy, ok);
        assert_eq!(
            play(&c, &grant, LIMIT, "p1", reply("ok", EMU, "item")).0,
            Status::AlreadyRunning
        );
        assert!(log.lock().unwrap().is_empty());
        assert_eq!(c.starts().len(), 1, "nothing more started");
    }

    #[test]
    fn a_refused_check_grants_nothing() {
        let c = console();
        let (grant, log) = grant(&c.spy, ok);
        // Not installed (any more), and a profile that is not one.
        assert_eq!(
            play(
                &c,
                &grant,
                LIMIT,
                "p1",
                reply("ok", "org.example.Gone", "system")
            )
            .0,
            Status::UnknownApp
        );
        assert_eq!(
            play(&c, &grant, LIMIT, "p9", reply("ok", EMU, "system")).0,
            Status::UnknownProfile
        );
        assert!(log.lock().unwrap().is_empty());
        assert!(c.starts().is_empty());
    }

    #[test]
    fn a_grant_that_is_not_ok_stops_the_launch() {
        fn not_allowed() -> Reply {
            Box::pin(async { Ok("not-allowed".to_owned()) })
        }
        fn broken() -> Reply {
            Box::pin(async { Err(zbus::Error::Failure("no Platform1".into())) })
        }
        fn never() -> Reply {
            Box::pin(futures_lite::future::pending())
        }
        for (answer, limit) in [
            (not_allowed as fn() -> Reply, LIMIT),
            (broken, LIMIT),
            (never, Duration::from_millis(50)),
        ] {
            let c = console();
            let (grant, log) = grant(&c.spy, answer);
            assert_eq!(
                play(&c, &grant, limit, "p1", reply("ok", EMU, "system")),
                (Status::Failed, String::new())
            );
            assert_eq!(log.lock().unwrap().len(), 1, "asked once");
            assert!(c.starts().is_empty(), "nothing runs without its grant");
            assert!(lock(&c.shared).list().is_empty());
        }
    }

    #[test]
    fn a_library_that_does_not_answer_launches_nothing() {
        let c = console();
        let (grant, log) = grant(&c.spy, ok);
        let launcher = RomLauncher {
            session: &c.shared,
            turn: &c.turn,
            grant: &grant,
            limit: Duration::from_millis(50),
        };
        let silent = futures_lite::future::pending::<zbus::Result<PlayWithReply>>();
        let got = block_on(launcher.launch(ENTRY, "p1", 7, silent, |_| async { Ok(Vec::new()) }));
        assert_eq!(got.0, Status::Failed);
        assert!(log.lock().unwrap().is_empty());
        assert!(c.starts().is_empty());
    }

    #[test]
    fn two_plays_of_one_emulator_start_it_once_with_the_rom_it_was_granted() {
        // Platform1 keeps one pending grant per profile and app (a newer replaces it): the second
        // Play waits for the turn, finds the first run and grants nothing.
        let c = console();
        let log: GrantLog = Arc::default();
        let seen = log.clone();
        let grant: Grant = Arc::new(move |profile, app, rom| {
            seen.lock().unwrap().push((profile, app, rom, false));
            Box::pin(async {
                // Platform1 takes a moment: the other Play arrives meanwhile.
                async_io::Timer::after(Duration::from_millis(30)).await;
                Ok("ok".to_owned())
            })
        });
        let other = "fedcba9876543210fedcba9876543210";
        let launcher = RomLauncher {
            session: &c.shared,
            turn: &c.turn,
            grant: &grant,
            limit: LIMIT,
        };
        let ready = |_: String| async { Ok(Vec::new()) };
        let answer = || async { Ok(("ok".to_owned(), EMU.to_owned(), "system".to_owned())) };
        let (first, second) = block_on(futures_lite::future::zip(
            launcher.launch(ENTRY, "p1", 7, answer(), ready),
            launcher.launch(other, "p1", 7, answer(), ready),
        ));
        let mut statuses = [first.0, second.0];
        statuses.sort_by_key(|s| s.as_str());
        assert_eq!(statuses, [Status::AlreadyRunning, Status::Ok]);
        assert_eq!(c.starts().len(), 1);
        let granted = log.lock().unwrap().clone();
        assert_eq!(granted.len(), 1, "{granted:?}");
        let list = lock(&c.shared).list();
        assert_eq!(list[0].item, format!("rom:{}", granted[0].2));
    }
}
