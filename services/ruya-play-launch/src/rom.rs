//! `${rom}`: the player's own copy of the game `requires.rom` names, which the launcher gets
//! through the ROM door before the game starts (ADR-039 amendment 2, 05 §6.3). The launcher is
//! the door's client inside the game's own sandbox: the same `play.<id>` identity, consent card and
//! per-profile `rom.<sha1>` choice as any app, and no fd crosses `flatpak run`. Only a launch
//! that needs it asks ([`crate::plan::rom_needed`]).
//!
//! [`fetch`], in order:
//! 1. subscribe to `RomAccessResponse` and `HeldChanged` ([`DoorClient::open`]);
//! 2. `ListRoms("held")`: an entry of the package's system whose primary `sha1` is one of the
//!    package's is used without asking; a held entry that is not one never is;
//! 3. else `RequestRomAccess("hash", {system, sha1s})` and the wait for its answer (the door ends
//!    a request at 600 s; [`ANSWER_WAIT`] adds a margin), then `ListRoms("held")` again. A
//!    `HeldChanged` while waiting (the console bound a launch ROM) is read too: a match ends the
//!    wait. A request the door has not answered is cancelled however the wait is left (a match
//!    held, the time run out, an error);
//! 4. of several matches, the one whose sha1 comes first in the package's list, then
//!    the one with the most discs, then the lowest id;
//! 5. `OpenRom(id)`: a single file is `/proc/self/fd/<n>`; a set is a folder of links,
//!    `$XDG_RUNTIME_DIR/ruya-roms/<entry-id>/` (0700), one per member named as the member, to
//!    `/proc/self/fd/<n>`, and `${rom}` is the first member's (the set's descriptor; ADR-048 A11
//!    point 7, the rules of `samples/rom-reader/src/ruya-rom-set.c`);
//! 6. the member fds lose close-on-exec ([`LaunchOs::inherit`]), so the setup steps (the
//!    launcher's children) and the game (its child or its `exec`) have them under the same numbers; nothing
//!    else does, and the bus is closed before anything runs.
//!
//! Nothing of the ROM is copied, and neither its path, id nor title is written to the status
//! file: a failure records only its code ([`crate::state::State::launch_failed`]). The codes are
//! frozen ([`codes`]): ruya-session's app-run reads them and the shell words them (ADR-060).

use crate::door::{status, DoorClient, DoorError, DoorEvent, HeldRom};
use crate::os::{join, LaunchOs};
use crate::plan::env_dir;
use crate::Failure;
use ruya_play_format::manifest::{english, RomCandidate, RomRequirement};
use std::collections::BTreeMap;
use std::time::{Duration, Instant};

/// How long the launcher waits for the answer to its request: the door's 600 s and a margin, so
/// the door's own end (`cancelled`) is what a player who never answers sees.
pub const ANSWER_WAIT: Duration = Duration::from_secs(600 + 30);

/// The folder below `$XDG_RUNTIME_DIR` that holds a set's links (one folder per entry).
pub const ROMS_DIR: &str = "ruya-roms";

/// The path of fd `n` as the process that holds it opens it.
pub fn fd_path(n: i32) -> String {
    format!("/proc/self/fd/{n}")
}

/// The failure codes of the ROM step: one stderr sentence, exit status 125
/// (`EXIT_LAUNCHER_FAILED`), and the code in the status file. Frozen (RUY-1939); their one list is `ruya_play_format::state::launch_codes`, which
/// app-run reads them back through (ADR-060, RUY-1972).
pub use ruya_play_format::state::launch_codes as codes;

/// The game's name for the sentences.
fn game(need: &RomRequirement) -> &str {
    english(&need.name).unwrap_or("the game")
}

fn failed(need: &RomRequirement, why: &str) -> Failure {
    Failure::new(
        codes::FAILED,
        format!(
            "The console could not give the game your copy of {} ({why}).",
            game(need)
        ),
    )
}

/// The failure a status other than `ok` means.
fn refused(need: &RomRequirement, call: &str, word: &str) -> Failure {
    let name = game(need);
    match word {
        status::CANCELLED => Failure::new(
            codes::CANCELLED,
            format!("The game needs your copy of {name}, and none was given to it."),
        ),
        status::NOT_ALLOWED => Failure::new(
            codes::NOT_ALLOWED,
            format!("The game can get your copy of {name} only while its profile is the one playing."),
        ),
        status::NOT_FOUND | status::UNAVAILABLE => Failure::new(
            codes::UNAVAILABLE,
            format!(
                "Your copy of {name} cannot be opened now: it was deleted, or its drive is not connected."
            ),
        ),
        other => failed(need, &format!("{call} answered {other}")),
    }
}

fn door_error(need: &RomRequirement, e: DoorError) -> Failure {
    match e {
        DoorError::Bus(why) => Failure::new(
            codes::BUS,
            format!(
                "The game cannot reach the console's ROM door to get your copy of {} ({why}).",
                game(need)
            ),
        ),
        DoorError::Reply(why) => failed(need, &why),
    }
}

/// The entry of `held` to use: one of the package's system whose primary sha1 is one of the
/// package's, the earliest sha1 of the package's list first, then the most
/// discs (the whole set before its first disc alone), then the lowest id
/// ([`RomRequirement::pick_order`], the rule the library links a port to its ROMs by). Never an
/// entry that is not one.
pub fn pick(need: &RomRequirement, mut held: Vec<HeldRom>) -> Option<HeldRom> {
    let best = *need
        .pick_order(held.iter().map(|e| RomCandidate {
            system: &e.system,
            sha1: &e.sha1,
            discs: e.discs,
            id: &e.id,
        }))
        .first()?;
    Some(held.swap_remove(best))
}

/// `ListRoms("held")` and [`pick`].
fn held_match(
    need: &RomRequirement,
    door: &mut dyn DoorClient,
) -> Result<Option<HeldRom>, Failure> {
    let (word, held) = door.list_held().map_err(|e| door_error(need, e))?;
    if word != status::OK {
        return Err(refused(need, "ListRoms", &word));
    }
    Ok(pick(need, held))
}

/// A request of ours that the door has not answered. It is cancelled when it is left (dropped
/// with its id still there), whichever way the wait ends: no return can forget it.
struct OpenRequest<'a> {
    door: &'a mut dyn DoorClient,
    id: Option<String>,
}

impl Drop for OpenRequest<'_> {
    fn drop(&mut self) {
        if let Some(id) = &self.id {
            let _ = self.door.cancel_request(id);
        }
    }
}

/// Ask the player (a request by hash) and wait for the answer: the entry the answer gave, or the
/// launch ROM a `HeldChanged` bound meanwhile.
fn ask(need: &RomRequirement, door: &mut dyn DoorClient) -> Result<HeldRom, Failure> {
    let (word, request) = door
        .request_hash(&need.system, &need.sha1s())
        .map_err(|e| door_error(need, e))?;
    if word != status::OK {
        return Err(refused(need, "RequestRomAccess", &word));
    }
    let mut open = OpenRequest {
        door,
        id: Some(request),
    };
    let deadline = Instant::now() + ANSWER_WAIT;
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match open
            .door
            .next_event(left)
            .map_err(|e| door_error(need, e))?
        {
            None => {
                return Err(failed(
                    need,
                    &format!(
                        "the ROM door did not answer within {} seconds",
                        ANSWER_WAIT.as_secs()
                    ),
                ));
            }
            Some(DoorEvent::HeldChanged) => {
                // Bound by the console while the request was open: the request is not needed.
                if let Some(entry) = held_match(need, &mut *open.door)? {
                    return Ok(entry);
                }
            }
            Some(DoorEvent::Response {
                request,
                status: word,
                ..
            }) if open.id.as_ref() == Some(&request) => {
                open.id = None; // answered: the door has ended it
                if word != status::OK {
                    return Err(refused(need, "the request", &word));
                }
                return held_match(need, &mut *open.door)?.ok_or_else(|| {
                    Failure::new(
                        codes::MISMATCH,
                        format!(
                            "The ROM the console gave is not a copy of {} this game can use.",
                            game(need)
                        ),
                    )
                });
            }
            Some(DoorEvent::Response { .. }) => {} // another request's answer
        }
    }
}

/// The record's member order (ADR-048 A11 point 7, `ruya_ids::check_member_order`): a set's
/// descriptor first, its primary (whose sha1 is the record's) a file it names.
fn check_record(need: &RomRequirement, entry: &HeldRom) -> Result<(), Failure> {
    let first = entry.members.first().map_or("", |m| m.name.as_str());
    let primary = entry
        .members
        .iter()
        .position(|m| m.sha1.as_deref() == Some(entry.sha1.as_str()))
        .unwrap_or(entry.members.len());
    ruya_ids::check_member_order(first, entry.members.len(), primary)
        .map_err(|e| failed(need, &format!("the ROM's record is out of order: {e}")))
}

/// The member names a set's folder gets: each a plain file name (`ruya_fs::valid_file_name`, the
/// one rule for a ROM member's name) and none twice, so every link lands in the folder itself.
pub fn check_member_names<'a>(names: impl IntoIterator<Item = &'a str>) -> Result<(), String> {
    let mut seen = std::collections::BTreeSet::new();
    for name in names {
        if !ruya_fs::valid_file_name(name) {
            return Err(format!("the member name {name:?} is not a plain file name"));
        }
        if !seen.insert(name) {
            return Err(format!("the member name {name:?} is there twice"));
        }
    }
    Ok(())
}

/// The set's folder: `<rt>/ruya-roms/<entry-id>/` (0700) made afresh, one link per member named as
/// the member to `/proc/self/fd/<n>`; the path of the first member's link. `ruya-roms` itself is
/// made 0700, which fails when it is not the launcher's own. Links are made with ruya-fs (through
/// [`LaunchOs`]): nothing below `rt` is followed, and the path is never canonicalised.
pub fn materialise(
    os: &mut dyn LaunchOs,
    rt: &str,
    entry: &str,
    members: &[(String, i32)],
) -> std::io::Result<String> {
    use std::io::{Error, ErrorKind};
    if !ruya_ids::valid_entry_id(entry) {
        return Err(Error::other(format!("the entry id {entry:?} is not one")));
    }
    if members.is_empty() || members.len() > ruya_ids::MAX_ENTRY_MEMBERS {
        return Err(Error::other(format!("{} members", members.len())));
    }
    check_member_names(members.iter().map(|(n, _)| n.as_str())).map_err(Error::other)?;
    let dir = join(ROMS_DIR, entry);
    // The kind stays: a full disk is its own reason ([`Failure::caused_by`]).
    let fail = |e: Error| -> Error {
        let kind: ErrorKind = e.kind();
        Error::new(kind, format!("{}: {e}", join(rt, &dir)))
    };
    os.make_dirs(rt, ROMS_DIR).map_err(fail)?;
    os.set_mode(rt, ROMS_DIR, 0o700).map_err(fail)?;
    os.remove(rt, &dir).map_err(fail)?;
    os.make_dirs(rt, &dir).map_err(fail)?;
    for (name, fd) in members {
        os.symlink(&fd_path(*fd), rt, &join(&dir, name))
            .map_err(fail)?;
    }
    Ok(join(&join(rt, &dir), &members[0].0))
}

/// Get the player's ROM through the door (the steps of the module docs) and give back `${rom}`.
/// The connection is closed whatever the outcome.
pub fn fetch(
    os: &mut dyn LaunchOs,
    door: &mut dyn DoorClient,
    need: &RomRequirement,
    env: &BTreeMap<String, String>,
) -> Result<String, Failure> {
    let got = fetch_open(os, door, need, env);
    door.close();
    got
}

fn fetch_open(
    os: &mut dyn LaunchOs,
    door: &mut dyn DoorClient,
    need: &RomRequirement,
    env: &BTreeMap<String, String>,
) -> Result<String, Failure> {
    door.open().map_err(|e| door_error(need, e))?;
    let entry = match held_match(need, door)? {
        Some(entry) => entry,
        None => ask(need, door)?,
    };
    check_record(need, &entry)?;
    let (word, members) = door.open_rom(&entry.id).map_err(|e| door_error(need, e))?;
    if word != status::OK {
        return Err(refused(need, "OpenRom", &word));
    }
    let names: Vec<&str> = members.iter().map(|(n, _)| n.as_str()).collect();
    let listed: Vec<&str> = entry.members.iter().map(|m| m.name.as_str()).collect();
    if names != listed {
        return Err(failed(
            need,
            "OpenRom gave other members than the ROM's record lists",
        ));
    }
    let path = if let [(_, fd)] = members.as_slice() {
        fd_path(*fd)
    } else {
        let rt = env_dir(env, "XDG_RUNTIME_DIR")
            .map_err(|_| failed(need, "XDG_RUNTIME_DIR is not set to a folder"))?;
        materialise(os, &rt, &entry.id, &members)
            .map_err(|e| failed(need, &format!("its folder cannot be made: {e}")).caused_by(&e))?
    };
    let fds: Vec<i32> = members.iter().map(|(_, fd)| *fd).collect();
    os.inherit(&fds)
        .map_err(|e| failed(need, &format!("its files cannot be handed on: {e}")))?;
    os.log(&format!(
        "the ROM door gave the game its ROM ({} file{})",
        fds.len(),
        if fds.len() == 1 { "" } else { "s" }
    ));
    Ok(path)
}
