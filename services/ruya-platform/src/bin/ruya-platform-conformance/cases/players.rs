//! The cases of `org.ruyaos.Platform1.Players` (RUY-2362), over the mock's seats. That a record is exactly
//! the contract's seven keys, says nothing about a person and names no profile is the peer's check on every
//! answer (`peer::player_words`).

use ruya_platform::lifecycle::MAX_NAMES;
use ruya_platform::limits::CALLER_RATE;
use ruya_platform::Status;

use super::{App, Case, Ctx, OTHER_PROFILE, PROFILE, THIRD_PROFILE, UNSANDBOXED};
use crate::peer::Peer;

pub const GET_PLAYERS: &str = "org.ruyaos.Platform1.Players.GetPlayers";
pub const PLAYERS_CHANGED: &str = "org.ruyaos.Platform1.Players.PlayersChanged";

/// The scenario's players as the peer writes them, their colours looks.toml's.
const FIRST: &str = "1:false:3a5bd9:Player_1";
const FIRST_AWAY: &str = "1:true:3a5bd9:Player_1";
/// [`OTHER_PROFILE`] in seat 2.
const SECOND: &str = "2:false:2e7d3a:Player_2";
/// [`THIRD_PROFILE`], who has a guest's grey, in seat 2.
const GUEST: &str = "2:false:5a6478:Player_2";

/// `f` at the mock's table; afterwards the first profile sits there alone, whatever happened.
fn at_table(ctx: &mut Ctx, f: fn(&mut Ctx) -> Result<(), String>) -> Result<(), String> {
    let result = f(ctx);
    let restored = ctx
        .switch(PROFILE)
        .and_then(|()| ctx.mock_ok("StopInput", &(false,)))
        .and_then(|()| (2u32..=4).try_for_each(|slot| ctx.mock_ok("LeavePlayer", &(slot,))))
        .and_then(|()| away(ctx, 1, false));
    result.and(restored)
}

fn join(ctx: &Ctx, slot: u32, profile: &str) -> Result<(), String> {
    ctx.mock_ok("JoinPlayer", &(slot, profile))
}

fn away(ctx: &Ctx, slot: u32, away: bool) -> Result<(), String> {
    ctx.mock_ok("SetAway", &(slot, away))
}

/// GetPlayers on the app's connection 0 is "ok" with exactly `want`.
fn players(ctx: &Ctx, app: &mut App, want: &[&str]) -> Result<(), String> {
    let got = ctx.roms(app, "players 0", GET_PLAYERS, Status::Ok)?;
    if got == want.join("|") {
        Ok(())
    } else {
        Err(format!("GetPlayers: {got}, expected {want:?}"))
    }
}

/// The app hears that the players changed, and asks: `want`.
fn changed(ctx: &Ctx, app: &mut App, want: &[&str]) -> Result<(), String> {
    ctx.signal(app, 0, "PlayersChanged")?;
    players(ctx, app, want)
}

/// GetPlayers of `peer`'s connection `n` is refused with `want` and tells nobody.
fn refused(ctx: &Ctx, peer: &mut Peer, n: usize, want: Status) -> Result<(), String> {
    let got = peer.command(&format!("players {n}"))?;
    let (status, list) = got.split_once(' ').unwrap_or((&got, ""));
    ctx.expect(GET_PLAYERS, status, want)?;
    if list == "-" {
        Ok(())
    } else {
        Err(format!("GetPlayers {status} told {list}"))
    }
}

/// A fresh app, registered for its lifecycle events (the fence), that asked once.
fn asked(ctx: &mut Ctx) -> Result<App, String> {
    let mut app = ctx.registered()?;
    players(ctx, &mut app, &[FIRST])?;
    Ok(app)
}

pub const CASES: &[Case] = &[
    Case {
        name: "the-app-sees-who-joins-and-who-leaves",
        covers: &[GET_PLAYERS, PLAYERS_CHANGED],
        run: |ctx| {
            at_table(ctx, |ctx| {
                // No Lifecycle.Register is needed.
                let mut app = ctx.app()?;
                app.peer.open()?;
                players(ctx, &mut app, &[FIRST])?;
                join(ctx, 2, OTHER_PROFILE)?;
                changed(ctx, &mut app, &[FIRST, SECOND])?;
                ctx.mock_ok("LeavePlayer", &(2u32,))?;
                changed(ctx, &mut app, &[FIRST])
            })
        },
    },
    Case {
        name: "the-app-sees-a-controller-go-and-come-back",
        covers: &[GET_PLAYERS, PLAYERS_CHANGED],
        run: |ctx| {
            at_table(ctx, |ctx| {
                let mut app = asked(ctx)?;
                away(ctx, 1, true)?;
                changed(ctx, &mut app, &[FIRST_AWAY])?;
                away(ctx, 1, false)?;
                changed(ctx, &mut app, &[FIRST])?;
                ctx.fenced(&mut app)
            })
        },
    },
    Case {
        name: "another-person-in-a-seat-is-an-empty-seat-first",
        covers: &[GET_PLAYERS, PLAYERS_CHANGED],
        run: |ctx| {
            at_table(ctx, |ctx| {
                let mut app = asked(ctx)?;
                join(ctx, 2, OTHER_PROFILE)?;
                changed(ctx, &mut app, &[FIRST, SECOND])?;
                join(ctx, 2, THIRD_PROFILE)?;
                changed(ctx, &mut app, &[FIRST])?;
                changed(ctx, &mut app, &[FIRST, GUEST])?;
                ctx.fenced(&mut app)
            })
        },
    },
    Case {
        name: "many-changes-are-one-signal-until-the-app-asks",
        covers: &[PLAYERS_CHANGED],
        run: |ctx| {
            at_table(ctx, |ctx| {
                let mut app = asked(ctx)?;
                for n in 0..10 {
                    away(ctx, 1, n % 2 == 0)?;
                }
                away(ctx, 1, true)?;
                ctx.signal(&mut app, 0, "PlayersChanged")?;
                ctx.fenced(&mut app)?;
                players(ctx, &mut app, &[FIRST_AWAY])
            })
        },
    },
    Case {
        name: "while-the-controllers-service-is-silent-there-is-seat-1",
        covers: &[GET_PLAYERS, PLAYERS_CHANGED],
        run: |ctx| {
            at_table(ctx, |ctx| {
                let mut app = asked(ctx)?;
                join(ctx, 2, OTHER_PROFILE)?;
                changed(ctx, &mut app, &[FIRST, SECOND])?;
                ctx.mock_ok("StopInput", &(true,))?;
                changed(ctx, &mut app, &[FIRST])?;
                ctx.mock_ok("StopInput", &(false,))?;
                changed(ctx, &mut app, &[FIRST, SECOND])
            })
        },
    },
    Case {
        name: "an-inactive-profiles-app-hears-of-the-players-when-it-is-back",
        covers: &[GET_PLAYERS, PLAYERS_CHANGED],
        run: |ctx| {
            at_table(ctx, |ctx| {
                let mut app = asked(ctx)?;
                join(ctx, 2, THIRD_PROFILE)?;
                changed(ctx, &mut app, &[FIRST, GUEST])?;
                ctx.switch(OTHER_PROFILE)?;
                away(ctx, 1, true)?;
                refused(ctx, &mut app.peer, 0, Status::NotAllowed)?;
                ctx.fenced(&mut app)?;
                ctx.switch(PROFILE)?;
                changed(ctx, &mut app, &[FIRST])?;
                ctx.fenced(&mut app)
            })
        },
    },
    Case {
        name: "only-an-app-that-asked-hears-of-the-players",
        covers: &[PLAYERS_CHANGED],
        run: |ctx| {
            at_table(ctx, |ctx| {
                let mut app = asked(ctx)?;
                let mut other = ctx.registered()?;
                away(ctx, 1, true)?;
                ctx.signal(&mut app, 0, "PlayersChanged")?;
                ctx.fenced(&mut other)
            })
        },
    },
    Case {
        name: "an-unsandboxed-caller-learns-no-players",
        covers: &[GET_PLAYERS],
        run: |ctx| {
            let mut peer = Peer::spawn(UNSANDBOXED)?;
            let n = peer.open()?;
            refused(ctx, &mut peer, n, Status::NotAnApp)
        },
    },
    Case {
        name: "a-flood-of-getplayers-is-rate-limited",
        covers: &[GET_PLAYERS],
        run: |ctx| {
            let mut app = ctx.app()?;
            let n = app.peer.open()?;
            for i in 1..=CALLER_RATE.capacity {
                players(ctx, &mut app, &[FIRST]).map_err(|e| format!("call {i}: {e}"))?;
            }
            refused(ctx, &mut app.peer, n, Status::RateLimited)
        },
    },
    Case {
        name: "a-ninth-connection-may-not-follow-the-players",
        covers: &[GET_PLAYERS],
        run: |ctx| {
            let mut app = ctx.app()?;
            for i in 0..MAX_NAMES {
                let n = app.peer.open()?;
                let got = app.peer.command(&format!("players {n}"))?;
                let status = got.split(' ').next().unwrap_or_default();
                ctx.expect(GET_PLAYERS, status, Status::Ok)
                    .map_err(|e| format!("connection {i}: {e}"))?;
            }
            let n = app.peer.open()?;
            refused(ctx, &mut app.peer, n, Status::RateLimited)
        },
    },
];
