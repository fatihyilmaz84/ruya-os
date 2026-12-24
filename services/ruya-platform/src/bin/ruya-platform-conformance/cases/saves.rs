//! The cases of the saves door (`org.ruyaos.Platform1.SavesManage`, RUY-2208), over the mock's saves
//! (`mock/saves.rs`). A case takes at most two instances of the Saves app ([`Ctx::saves_app`]). That no reply
//! carries a path is the peer's check on every record it reads (`peer::saves_command`).

use ruya_platform::mock::saves::{
    BLOCK, BLOCK_APP, DAMAGED, DELETED, EMULATOR_APP, GONE, GONE_APP, QUEST, RACER, RACER_APP,
    RACER_KEPT, RACER_NEWER, RACER_PLAYED,
};
use ruya_platform::Status;

use super::{on_zero, App, Case, Ctx, LIST_SYSTEMS, MANAGE_CALLS, MISSING, OTHER_PROFILE, PROFILE};
use crate::cases::{CLEAR, REGISTER, SET, UNSANDBOXED};
use crate::peer::Peer;

pub const LIST_GAMES: &str = "org.ruyaos.Platform1.SavesManage.ListGames";
pub const LIST_SLOTS: &str = "org.ruyaos.Platform1.SavesManage.ListSlots";
pub const LIST_VERSIONS: &str = "org.ruyaos.Platform1.SavesManage.ListVersions";
pub const LIST_DAMAGED: &str = "org.ruyaos.Platform1.SavesManage.ListDamaged";
pub const LIST_SAVES_JOBS: &str = "org.ruyaos.Platform1.SavesManage.ListJobs";
pub const KEEP: &str = "org.ruyaos.Platform1.SavesManage.Keep";
pub const SET_KEPT: &str = "org.ruyaos.Platform1.SavesManage.SetKept";
pub const GAMES_CHANGED: &str = "org.ruyaos.Platform1.SavesManage.GamesChanged";
pub const SAVES_JOB_CHANGED: &str = "org.ruyaos.Platform1.SavesManage.JobChanged";

/// Every method of the door.
const METHODS: &[&str] = &[
    LIST_GAMES,
    LIST_SLOTS,
    LIST_VERSIONS,
    LIST_DAMAGED,
    LIST_SAVES_JOBS,
    KEEP,
    SET_KEPT,
];

/// Every method as a peer command with arguments the door would refuse where it takes any, and the element.
const BAD_CALLS: &[(&str, &str)] = &[
    (LIST_GAMES, "saves 0 501"),
    (LIST_SLOTS, "slots ../x 0 10"),
    (LIST_VERSIONS, "versions x 0 10"),
    (LIST_DAMAGED, "damaged /etc 0 10"),
    (LIST_SAVES_JOBS, "saves-jobs"),
    (KEEP, "keep x"),
    (SET_KEPT, "set-kept x true"),
];

/// Every method with arguments the Saves app gets an answer to.
fn good_calls() -> Vec<(&'static str, String)> {
    vec![
        (LIST_GAMES, "saves 0 500".into()),
        (LIST_SLOTS, format!("slots {RACER} 0 500")),
        (LIST_VERSIONS, format!("versions {RACER} 0 500")),
        (LIST_DAMAGED, format!("damaged {BLOCK_APP} 0 500")),
        (LIST_SAVES_JOBS, "saves-jobs".into()),
        (KEEP, format!("keep {RACER}")),
        (SET_KEPT, format!("set-kept {RACER_KEPT} true")),
    ]
}

/// Every method answers `app` "not-allowed", whatever it sends (14 calls: the rate refills while they run, and
/// one more connection does not help, so each half is an instance's).
fn shut(ctx: &Ctx, app: &mut App, good: bool) -> Result<(), String> {
    let calls: Vec<(&str, String)> = if good {
        good_calls()
    } else {
        BAD_CALLS
            .iter()
            .map(|(element, c)| (*element, (*c).to_owned()))
            .collect()
    };
    for (element, command) in calls {
        let said = ctx.roms(app, &on_zero(&command), element, Status::NotAllowed)?;
        if said.split(' ').any(|word| !matches!(word, "-" | "0")) {
            return Err(format!("{element} told a refused app {said:?}"));
        }
    }
    Ok(())
}

fn equal(what: &str, got: &str, want: &str) -> Result<(), String> {
    if got == want {
        Ok(())
    } else {
        Err(format!("{what}: {got}, expected {want}"))
    }
}

pub const CASES: &[Case] = &[
    Case {
        name: "the-saves-app-reads-the-saves-in-one-call",
        covers: &[LIST_GAMES],
        run: |ctx| {
            let mut app = ctx.launched_saves_app()?;
            let all = ctx.roms(&mut app, "saves 0 0 500", LIST_GAMES, Status::Ok)?;
            // The games newest first, then each app with its name and whether it is full; the library does not know the
            // removed one.
            let want = format!(
                "5 {RACER}|{QUEST}|{BLOCK}|{DELETED}|{GONE} \
                 {BLOCK_APP}:Block_Town:true|{EMULATOR_APP}:Pocket_Emulator:false|\
                 {GONE_APP}:-:false|{RACER_APP}:Turbo_Racer:false"
            );
            equal("ListGames", &all, &want)?;
            // A page is a page of the games; the apps are whole on it.
            let page = ctx.roms(&mut app, "saves 0 1 2", LIST_GAMES, Status::Ok)?;
            let apps = want.rsplit(' ').next().unwrap_or_default();
            equal("a page", &page, &format!("5 {QUEST}|{BLOCK} {apps}"))?;
            let none = ctx.roms(&mut app, "saves 0 0 0", LIST_GAMES, Status::Ok)?;
            equal("a limit of 0", &none, &format!("5 - {apps}"))?;
            // Without the library the names are missing and nothing else.
            ctx.mock_ok("StopLibrary", &(true,))?;
            let bare = ctx.roms(&mut app, "saves 0 0 0", LIST_GAMES, Status::Ok);
            ctx.mock_ok("StopLibrary", &(false,))?;
            let bare = bare?;
            if bare.matches(":-:").count() != 4 {
                return Err(format!("without the library: {bare}"));
            }
            Ok(())
        },
    },
    Case {
        name: "the-saves-app-reads-slots-and-versions",
        covers: &[LIST_SLOTS, LIST_VERSIONS, LIST_DAMAGED],
        run: |ctx| {
            let mut app = ctx.launched_saves_app()?;
            let slots = format!("slots 0 {RACER} 0 500");
            let slots = ctx.roms(&mut app, &slots, LIST_SLOTS, Status::Ok)?;
            equal(
                "ListSlots",
                &slots,
                "4 save.slot1|save.autosave|save.slot2:damaged|state.quick",
            )?;
            let page = format!("slots 0 {RACER} 1 1");
            let page = ctx.roms(&mut app, &page, LIST_SLOTS, Status::Ok)?;
            equal("a page of slots", &page, "4 save.autosave")?;
            let block = format!("slots 0 {BLOCK} 0 500");
            equal(
                "a block",
                &ctx.roms(&mut app, &block, LIST_SLOTS, Status::Ok)?,
                "0 -",
            )?;
            // The newest first; nobody knows the slots of a newer console's version.
            let versions = format!("versions 0 {DELETED} 0 500");
            let versions = ctx.roms(&mut app, &versions, LIST_VERSIONS, Status::Ok)?;
            if !versions.starts_with("1 ") || !versions.ends_with(":deleted:false:1") {
                return Err(format!("the deleted game's versions: {versions}"));
            }
            let versions = format!("versions 0 {RACER} 0 500");
            let versions = ctx.roms(&mut app, &versions, LIST_VERSIONS, Status::Ok)?;
            for want in [
                format!("{RACER_PLAYED}:played:"),
                format!("{RACER_KEPT}:kept:"),
                format!("{RACER_NEWER}:-:false:0"),
            ] {
                if !versions.contains(&want) {
                    return Err(format!("the versions {versions} lack {want}"));
                }
            }
            let damaged = format!("damaged 0 {BLOCK_APP} 0 500");
            let damaged = ctx.roms(&mut app, &damaged, LIST_DAMAGED, Status::Ok)?;
            equal("ListDamaged", &damaged, &format!("1 {DAMAGED}:-:false:0"))?;
            for (element, command) in [
                (LIST_SLOTS, format!("slots 0 {MISSING} 0 1")),
                (LIST_VERSIONS, format!("versions 0 {MISSING} 0 1")),
                (LIST_DAMAGED, "damaged 0 org.example.Nobody 0 1".into()),
            ] {
                ctx.roms(&mut app, &command, element, Status::NotFound)?;
            }
            Ok(())
        },
    },
    Case {
        name: "the-saves-app-keeps-a-version-and-lets-it-go",
        covers: &[
            KEEP,
            SET_KEPT,
            LIST_SAVES_JOBS,
            GAMES_CHANGED,
            SAVES_JOB_CHANGED,
        ],
        run: |ctx| {
            let mut app = ctx.registered_saves_app()?;
            let keep = |game: &str| format!("keep 0 {game}");
            let job = ctx.roms(&mut app, &keep(GONE), KEEP, Status::Ok)?;
            let told = |job: &str, kind: &str| {
                [
                    format!("JobChanged {job}:{kind}:queued:-:-"),
                    format!("JobChanged {job}:{kind}:finished:ok:-"),
                    format!("GamesChanged {GONE}"),
                ]
            };
            ctx.signals_are(&mut app, 0, &told(&job, "keep"))?;
            let set = "set-kept 0 5b000000000000000000000000000005 false";
            let job = ctx.roms(&mut app, set, SET_KEPT, Status::Ok)?;
            ctx.signals_are(&mut app, 0, &told(&job, "set-kept"))?;
            // No room: the job says why, and no game changed.
            let job = ctx.roms(&mut app, &keep(BLOCK), KEEP, Status::Ok)?;
            let failed = [
                format!("JobChanged {job}:keep:queued:-:-"),
                format!("JobChanged {job}:keep:finished:failed:no-space"),
            ];
            ctx.signals_are(&mut app, 0, &failed)?;
            let jobs = ctx.roms(&mut app, "saves-jobs 0", LIST_SAVES_JOBS, Status::Ok)?;
            let last = jobs.rsplit('|').next().unwrap_or_default();
            equal(
                "the last job",
                last,
                &format!("{job}:keep:finished:failed:no-space"),
            )?;
            ctx.roms(&mut app, &keep(QUEST), KEEP, Status::Running)?;
            ctx.roms(&mut app, &keep(MISSING), KEEP, Status::NotFound)?;
            let set = format!("set-kept 0 {MISSING} true");
            ctx.roms(&mut app, &set, SET_KEPT, Status::NotFound)?;
            ctx.fenced(&mut app)
        },
    },
    Case {
        name: "a-version-nobody-can-read-is-not-kept",
        covers: &[SET_KEPT, SAVES_JOB_CHANGED],
        run: |ctx| {
            let mut app = ctx.registered_saves_app()?;
            for (version, why) in [(DAMAGED, "damaged"), (RACER_NEWER, "unsupported")] {
                let set = format!("set-kept 0 {version} true");
                let job = ctx.roms(&mut app, &set, SET_KEPT, Status::Ok)?;
                let told = [
                    format!("JobChanged {job}:set-kept:queued:-:-"),
                    format!("JobChanged {job}:set-kept:finished:failed:{why}"),
                ];
                ctx.signals_are(&mut app, 0, &told)?;
            }
            ctx.fenced(&mut app)
        },
    },
    Case {
        name: "the-saves-app-tries-again-while-the-saves-are-not-there-yet",
        covers: METHODS,
        run: |ctx| {
            let mut app = ctx.registered_saves_app()?;
            let state = |state: &str, on: bool| ctx.mock_ok("SetSavesState", &(state, on));
            // The profile is signed in and the saves service was not told: "failed", not "not-allowed".
            state("starting", true)?;
            let starting = good_calls().into_iter().try_for_each(|(element, command)| {
                let call = on_zero(&command);
                ctx.roms(&mut app, &call, element, Status::Failed).map(drop)
            });
            state("starting", false)?;
            starting?;
            ctx.signals_are(
                &mut app,
                0,
                &["GamesChanged -".into(), "GamesChanged -".into()],
            )?;
            // Then it reads them.
            state("listing", true)?;
            let list = "saves 0 0 500";
            let reading = ctx.roms(&mut app, list, LIST_GAMES, Status::Ok);
            state("listing", false)?;
            equal("while the saves are read", &reading?, "0 - - reading")?;
            ctx.signals_are(
                &mut app,
                0,
                &["GamesChanged -".into(), "GamesChanged -".into()],
            )?;
            let all = ctx.roms(&mut app, list, LIST_GAMES, Status::Ok)?;
            if !all.starts_with(&format!("5 {RACER}|")) {
                return Err(format!("once they are read: {all}"));
            }
            ctx.fenced(&mut app)
        },
    },
    Case {
        name: "the-saves-door-checks-the-saves-apps-arguments",
        covers: METHODS,
        run: |ctx| {
            let mut app = ctx.launched_saves_app()?;
            for (element, command) in BAD_CALLS {
                let want = if *element == LIST_SAVES_JOBS {
                    Status::Ok
                } else {
                    Status::InvalidArgument
                };
                ctx.roms(&mut app, &on_zero(command), element, want)?;
            }
            Ok(())
        },
    },
    Case {
        name: "the-saves-door-tells-a-third-party-app-nothing",
        covers: METHODS,
        run: |ctx| {
            // Launched by the console: the launch record is not enough.
            for good in [true, false] {
                let mut app = ctx.app()?;
                ctx.launch(&app, "", Status::Ok)?;
                app.peer.open()?;
                shut(ctx, &mut app, good)?;
            }
            // The app's id alone is not enough either: a run the console did not start.
            let mut stray = ctx.saves_app()?;
            stray.peer.open()?;
            shut(ctx, &mut stray, true)?;
            let mut peer = Peer::spawn(UNSANDBOXED)?;
            let n = peer.open()?;
            let got = peer.command(&format!("saves {n} 0 500"))?;
            let status = got.split(' ').next().unwrap_or_default();
            ctx.expect(LIST_GAMES, status, Status::NotAnApp)
        },
    },
    Case {
        name: "the-rom-manager-is-not-allowed-on-the-saves-door",
        covers: METHODS,
        run: |ctx| {
            for good in [true, false] {
                let mut manager = ctx.launched_manager()?;
                shut(ctx, &mut manager, good)?;
                // Its own door is open to it.
                ctx.roms(&mut manager, "systems 0", LIST_SYSTEMS, Status::Ok)?;
            }
            Ok(())
        },
    },
    Case {
        name: "the-saves-app-is-not-allowed-on-the-rom-door",
        covers: &[LIST_SYSTEMS, LIST_GAMES],
        run: |ctx| {
            // Half the calls each, within the caller's burst.
            let half = MANAGE_CALLS.len().div_ceil(2);
            for calls in MANAGE_CALLS.chunks(half) {
                let mut app = ctx.launched_saves_app()?;
                for (element, command) in calls {
                    ctx.roms(&mut app, &on_zero(command), element, Status::NotAllowed)?;
                }
            }
            Ok(())
        },
    },
    Case {
        name: "a-denied-key-or-another-profile-shuts-the-saves-door",
        covers: &[LIST_GAMES],
        run: |ctx| {
            let mut app = ctx.launched_saves_app()?;
            let list = "saves 0 0 0";
            ctx.roms(&mut app, list, LIST_GAMES, Status::Ok)?;
            ctx.expect(SET, &ctx.set_key(&app, "saves.manage", false)?, Status::Ok)?;
            let denied = ctx.roms(&mut app, list, LIST_GAMES, Status::NotAllowed);
            ctx.expect(CLEAR, &ctx.clear_key(&app, "saves.manage")?, Status::Ok)?;
            denied?;
            ctx.switch(OTHER_PROFILE)?;
            let away = ctx.roms(&mut app, list, LIST_GAMES, Status::NotAllowed);
            ctx.switch(PROFILE)?;
            away?;
            // A profile that is no admin has saves like any other.
            ctx.as_standard(|| ctx.roms(&mut app, list, LIST_GAMES, Status::Ok).map(drop))?;
            ctx.end_launch(&app)?;
            ctx.roms(&mut app, list, LIST_GAMES, Status::NotAllowed)
                .map(drop)
        },
    },
    Case {
        name: "only-the-saves-app-hears-the-saves-doors-signals",
        covers: &[GAMES_CHANGED, SAVES_JOB_CHANGED],
        run: |ctx| {
            let mut app = ctx.registered_saves_app()?;
            // Registered too: a third-party app, the ROM Manager, and the Saves app in a run the console did not start.
            let mut other = ctx.registered()?;
            let mut manager = ctx.registered_manager()?;
            let mut stray = ctx.saves_app()?;
            stray.peer.open()?;
            ctx.expect(REGISTER, &stray.peer.call(0, "Register")?, Status::Ok)?;
            let set = format!("set-kept 0 {RACER_KEPT} true");
            let job = ctx.roms(&mut app, &set, SET_KEPT, Status::Ok)?;
            ctx.signals_are(
                &mut app,
                0,
                &[
                    format!("JobChanged {job}:set-kept:queued:-:-"),
                    format!("JobChanged {job}:set-kept:finished:ok:-"),
                    format!("GamesChanged {RACER}"),
                ],
            )?;
            // Saves1 started again: read everything again.
            ctx.mock_ok("RestartSaves", &())?;
            ctx.signal(&mut app, 0, "GamesChanged -")?;
            // Everything above was sent before these fences, each to one connection in order.
            ctx.fenced(&mut other)?;
            ctx.fenced(&mut manager)?;
            ctx.fenced(&mut stray)
        },
    },
];
