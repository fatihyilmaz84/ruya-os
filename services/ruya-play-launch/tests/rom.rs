//! `${rom}` (ADR-039 amendment 2, RUY-1939): the launcher gets the player's ROM through the ROM
//! door, on a fake sandbox and a scripted door. When a launch asks (the plan step), what it asks
//! in which order, what each answer becomes, and what the status file keeps.

mod common;

use common::*;
use ruya_play_format::state::launch_codes;
use ruya_play_launch::door::{DoorError, DoorEvent, HeldRom, RecordMember};
use ruya_play_launch::fake::{DoorCall, FakeDoor, FakeOs, Node};
use ruya_play_launch::os::Command;
use ruya_play_launch::rom::{self, codes};
use ruya_play_launch::Failure;
use serde_json::json;
use std::collections::BTreeMap;

const SHA_A: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const SHA_B: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
const SHA_OTHER: &str = "cccccccccccccccccccccccccccccccccccccccc";
const SHA_CUE: &str = "dddddddddddddddddddddddddddddddddddddddd";
const ID1: &str = "11111111111111111111111111111111";
const ID2: &str = "22222222222222222222222222222222";
const ID3: &str = "33333333333333333333333333333333";
const RT: &str = "/run/user/1000";

/// The labels [`port`] gives its dumps: text the launcher must never hand on.
const LABELS: [&str; 2] = ["PlantedLabelA", "PlantedLabelB"];

/// A native port that needs the player's chip8 game (either dump) and takes it as `${rom}`.
fn port(command: serde_json::Value) -> Game {
    let mut g = Game::native();
    g.set("/run", json!({"runner": "native", "command": command}));
    g.manifest["requires"] = json!({"rom": [{
        "system": "chip8", "name": {"en": "Pong"}, "dumps": [
            {"sha1": SHA_A, "label": LABELS[0], "size": 418}, {"sha1": SHA_B, "label": LABELS[1]}
        ]
    }]});
    g
}

fn rom_port() -> Game {
    port(json!(["${payload}/game", "${rom}"]))
}

/// A held single-file entry.
fn single(id: &str, sha1: &str) -> HeldRom {
    HeldRom {
        id: id.into(),
        system: "chip8".into(),
        sha1: sha1.into(),
        discs: 1,
        members: vec![RecordMember {
            name: "pong.ch8".into(),
            sha1: Some(sha1.into()),
        }],
    }
}

/// A held cue set whose primary (its track) is `SHA_A`.
fn cue_set(id: &str) -> HeldRom {
    HeldRom {
        id: id.into(),
        system: "chip8".into(),
        sha1: SHA_A.into(),
        discs: 1,
        members: vec![
            RecordMember {
                name: "Pong.cue".into(),
                sha1: Some(SHA_CUE.into()),
            },
            RecordMember {
                name: "Pong (Track 1).bin".into(),
                sha1: Some(SHA_A.into()),
            },
        ],
    }
}

fn one_fd() -> Vec<(String, i32)> {
    vec![("pong.ch8".into(), 20)]
}

fn env() -> BTreeMap<String, String> {
    let mut env = base_env();
    env.insert("XDG_RUNTIME_DIR".into(), RT.into());
    env
}

fn start(os: &mut FakeOs, door: &mut FakeDoor) -> Result<Command, Failure> {
    ruya_play_launch::prepare(os, door, &[], &env()).map(|g| g.command)
}

fn installed(g: &Game) -> FakeOs {
    let mut os = g.install();
    os.dir(RT);
    os
}

/// The answer to the hash request, for request-1.
fn answer(status: &str, roms: &[&str]) -> DoorEvent {
    DoorEvent::Response {
        request: "request-1".into(),
        status: status.into(),
        roms: roms.iter().map(|s| s.to_string()).collect(),
    }
}

fn request_call() -> DoorCall {
    DoorCall::RequestHash {
        system: "chip8".into(),
        sha1s: vec![SHA_A.into(), SHA_B.into()],
    }
}

// ---- when a launch asks: the plan step ----

#[test]
fn a_package_whose_commands_name_no_rom_asks_the_door_nothing() {
    // requires.rom alone is the port's own business (it may call the door itself).
    let g = port(json!(["${payload}/game"]));
    let mut os = installed(&g);
    let mut door = FakeDoor::reachable(vec![single(ID1, SHA_A)], one_fd());
    let cmd = start(&mut os, &mut door).unwrap();
    assert_eq!(door.calls, Vec::<DoorCall>::new());
    assert_eq!(cmd.argv, ["/app/payload/game"]);
    assert!(os.inherited.is_empty());
}

#[test]
fn rom_in_the_command_is_fetched_once_and_substituted() {
    let mut os = installed(&rom_port());
    let mut door = FakeDoor::reachable(vec![single(ID1, SHA_A)], one_fd());
    let cmd = start(&mut os, &mut door).unwrap();
    assert_eq!(door.opens(), 1);
    assert_eq!(cmd.argv, ["/app/payload/game", "/proc/self/fd/20"]);
    assert_eq!(os.inherited, [20]);
}

#[test]
fn a_rom_placeholder_in_run_env_stays_literal() {
    let mut g = rom_port();
    g.manifest["run"]["env"] = json!({"GAME_ROM": "${rom}"});
    let mut os = installed(&g);
    let mut door = FakeDoor::reachable(vec![single(ID1, SHA_A)], one_fd());
    let cmd = start(&mut os, &mut door).unwrap();
    assert_eq!(cmd.argv, ["/app/payload/game", "/proc/self/fd/20"]);
    assert_eq!(cmd.env["GAME_ROM"], "${rom}");
}

#[test]
fn a_once_step_that_is_done_asks_for_nothing_and_one_that_is_pending_asks_once() {
    let mut g = port(json!(["${payload}/game"]));
    g.manifest["run"]["setup"] = json!([{"id": "unpack", "command": ["${payload}/game", "--unpack", "${rom}"], "once": true}]);
    let mut os = installed(&g);
    let mut door = FakeDoor::reachable(vec![single(ID1, SHA_A)], one_fd());
    start(&mut os, &mut door).unwrap();
    assert_eq!(door.opens(), 1, "the pending step needs the ROM");
    assert_eq!(
        os.runs[0].argv,
        ["/app/payload/game", "--unpack", "/proc/self/fd/20"]
    );
    // Done once: the next launch runs no step and asks nothing.
    let mut door = FakeDoor::reachable(vec![single(ID1, SHA_A)], one_fd());
    start(&mut os, &mut door).unwrap();
    assert_eq!(door.calls, Vec::<DoorCall>::new());
    assert_eq!(os.runs.len(), 1);
}

#[test]
fn a_step_of_every_launch_asks_at_every_launch() {
    let mut g = port(json!(["${payload}/game"]));
    g.manifest["run"]["setup"] =
        json!([{"id": "check", "command": ["${payload}/game", "--check", "${rom}"]}]);
    let mut os = installed(&g);
    for _ in 0..2 {
        let mut door = FakeDoor::reachable(vec![single(ID1, SHA_A)], one_fd());
        start(&mut os, &mut door).unwrap();
        assert_eq!(door.opens(), 1);
    }
}

// ---- what it asks, in which order ----

#[test]
fn a_held_match_is_used_without_a_request_and_the_subscription_comes_first() {
    let mut os = installed(&rom_port());
    let mut door = FakeDoor::reachable(vec![single(ID1, SHA_B)], one_fd());
    start(&mut os, &mut door).unwrap();
    assert_eq!(
        door.calls,
        [
            DoorCall::Open,
            DoorCall::ListHeld,
            DoorCall::OpenRom(ID1.into()),
            DoorCall::Close
        ]
    );
}

#[test]
fn a_held_entry_that_is_no_match_is_never_used_the_door_is_asked_by_hash() {
    let mut os = installed(&rom_port());
    let mut door = FakeDoor::reachable(vec![single(ID2, SHA_OTHER)], one_fd());
    // After the player's yes, the instance holds the match too.
    door.held.push_back(Ok((
        "ok".into(),
        vec![single(ID2, SHA_OTHER), single(ID1, SHA_A)],
    )));
    door.events.push_back(Ok(answer("ok", &[ID1])));
    let cmd = start(&mut os, &mut door).unwrap();
    assert_eq!(
        door.calls,
        [
            DoorCall::Open,
            DoorCall::ListHeld,
            request_call(),
            DoorCall::Wait,
            DoorCall::ListHeld,
            DoorCall::OpenRom(ID1.into()),
            DoorCall::Close
        ]
    );
    assert_eq!(cmd.argv[1], "/proc/self/fd/20");
}

#[test]
fn the_answer_of_another_request_is_not_this_ones() {
    let mut os = installed(&rom_port());
    let mut door = FakeDoor::reachable(vec![], one_fd());
    door.held
        .push_back(Ok(("ok".into(), vec![single(ID1, SHA_A)])));
    door.events.push_back(Ok(DoorEvent::Response {
        request: "an-old-one".into(),
        status: "cancelled".into(),
        roms: vec![],
    }));
    door.events.push_back(Ok(answer("ok", &[ID1])));
    start(&mut os, &mut door).unwrap();
    assert_eq!(
        door.calls.iter().filter(|c| **c == DoorCall::Wait).count(),
        2
    );
}

#[test]
fn a_launch_rom_bound_while_the_request_waits_ends_the_wait() {
    let mut os = installed(&rom_port());
    let mut door = FakeDoor::reachable(vec![], one_fd());
    door.held
        .push_back(Ok(("ok".into(), vec![single(ID1, SHA_A)])));
    door.events.push_back(Ok(DoorEvent::HeldChanged));
    start(&mut os, &mut door).unwrap();
    assert_eq!(
        &door.calls[2..],
        [
            request_call(),
            DoorCall::Wait,
            DoorCall::ListHeld,
            DoorCall::Cancel("request-1".into()),
            DoorCall::OpenRom(ID1.into()),
            DoorCall::Close
        ]
    );
}

/// ADR-048 A32 (RUY-2110): the port takes two dumps and the player started the second one's tile. The
/// door answers with that id alone, so the launcher opens it although the other is first in the
/// package's list, whether the answer or the console's word comes first. From the port's own tile the
/// door gives both, and the package's order decides.
#[test]
fn the_copy_the_player_started_is_opened_although_the_other_is_first_in_the_list() {
    let (first, second) = (single(ID1, SHA_A), single(ID2, SHA_B));
    for (held, events, opened) in [
        (vec![second.clone()], vec![answer("ok", &[ID2])], ID2),
        (vec![second.clone()], vec![DoorEvent::HeldChanged], ID2),
        (vec![second, first], vec![answer("ok", &[ID1, ID2])], ID1),
    ] {
        let mut os = installed(&rom_port());
        let mut door = FakeDoor::reachable(vec![], one_fd());
        door.held.push_back(Ok(("ok".into(), held)));
        door.events.extend(events.into_iter().map(Ok));
        start(&mut os, &mut door).unwrap();
        assert_eq!(door.calls[2], request_call());
        let opens: Vec<_> = door
            .calls
            .iter()
            .filter(|c| matches!(c, DoorCall::OpenRom(_)))
            .collect();
        assert_eq!(opens, [&DoorCall::OpenRom(opened.into())]);
    }
}

#[test]
fn several_matches_go_in_the_packages_sha1_order_then_by_discs_then_by_id() {
    let need = rom_port();
    let m = ruya_play_launch::load(&installed(&need)).unwrap().manifest;
    let need = &m.requires.rom[0];
    let held = vec![single(ID3, SHA_A), single(ID1, SHA_B), single(ID2, SHA_A)];
    assert_eq!(rom::pick(need, held).map(|e| e.id), Some(ID2.to_string()));
    // Disc 1 alone has the whole set's primary: the set is the one to play (ADR-048 A28 point 4).
    let mut set = cue_set(ID3);
    set.discs = 2;
    let held = vec![single(ID1, SHA_A), set, single(ID2, SHA_B)];
    assert_eq!(rom::pick(need, held).map(|e| e.id), Some(ID3.to_string()));
    let mut other_system = single(ID1, SHA_A);
    other_system.system = "nes".into();
    assert_eq!(rom::pick(need, vec![other_system]), None);
}

/// ADR-039 amendment 3: a dump's label stays in the package. The request the console's card is made
/// from carries the system and the SHA-1s, and no call, status file or message has the label,
/// whether the player gives a ROM, says no, or gives one the game cannot use.
#[test]
fn a_label_reaches_neither_the_door_nor_the_status_file_nor_a_message() {
    let mut given = asked(answer("ok", &[ID1]));
    given
        .held
        .push_back(Ok(("ok".into(), vec![single(ID1, SHA_A)])));
    let mut mismatch = asked(answer("ok", &[ID2]));
    mismatch
        .held
        .push_back(Ok(("ok".into(), vec![single(ID2, SHA_OTHER)])));
    for (mut door, code) in [
        (given, None),
        (asked(answer("cancelled", &[])), Some(codes::CANCELLED)),
        (mismatch, Some(codes::MISMATCH)),
    ] {
        let mut os = installed(&rom_port());
        let result = start(&mut os, &mut door);
        let status = state(&os);
        assert_eq!(status.launch_failed.as_deref(), code);
        assert!(door.calls.contains(&request_call()), "{:?}", door.calls);
        let command = result.as_ref().ok().map(|c| (&c.argv, &c.env));
        let message = result.as_ref().err().map(|e| &e.message);
        let seen = format!("{:?} {status:?} {command:?} {message:?}", door.calls);
        for label in LABELS {
            assert!(!seen.contains(label), "{label} in {seen}");
        }
    }
}

// ---- what each answer becomes ----

/// A launch whose door ends as `door` scripts: the failure, written to the status file, nothing
/// run, the connection closed.
fn fails(mut door: FakeDoor, code: &str) {
    let mut os = installed(&rom_port());
    let err = start(&mut os, &mut door).unwrap_err();
    assert_eq!(err.code, code, "{}", err.message);
    assert_eq!(state(&os).launch_failed.as_deref(), Some(code));
    assert!(os.runs.is_empty());
    assert!(os.inherited.is_empty());
    assert_eq!(door.calls.last(), Some(&DoorCall::Close), "{code}");
}

/// A door that holds nothing and answers the request with `event`.
fn asked(event: DoorEvent) -> FakeDoor {
    let mut door = FakeDoor::reachable(vec![], one_fd());
    door.events.push_back(Ok(event));
    door
}

#[test]
fn each_answer_maps_to_its_code_in_the_status_file() {
    fails(asked(answer("cancelled", &[])), codes::CANCELLED);
    fails(asked(answer("failed", &[])), codes::FAILED);
    // Granted, but what the instance holds then is not one of the package's dumps.
    let mut door = asked(answer("ok", &[ID2]));
    door.held
        .push_back(Ok(("ok".into(), vec![single(ID2, SHA_OTHER)])));
    fails(door, codes::MISMATCH);

    let mut door = FakeDoor::reachable(vec![], one_fd());
    door.held = [Ok(("not-allowed".to_string(), vec![]))].into();
    fails(door, codes::NOT_ALLOWED);

    let mut door = FakeDoor::reachable(vec![], one_fd());
    door.request = Ok(("busy".into(), String::new()));
    fails(door, codes::FAILED);

    for word in ["not-found", "unavailable"] {
        let mut door = FakeDoor::reachable(vec![single(ID1, SHA_A)], one_fd());
        door.opened = Ok((word.into(), vec![]));
        fails(door, codes::UNAVAILABLE);
    }

    // No bus, no talk line, no door on the bus.
    fails(FakeDoor::new(), codes::BUS);
    let mut door = FakeDoor::reachable(vec![], one_fd());
    door.held = [Err(DoorError::Bus(
        "org.freedesktop.DBus.Error.AccessDenied".into(),
    ))]
    .into();
    fails(door, codes::BUS);
}

#[test]
fn no_answer_in_time_cancels_the_request_and_fails() {
    let mut os = installed(&rom_port());
    let mut door = FakeDoor::reachable(vec![], one_fd());
    let err = start(&mut os, &mut door).unwrap_err();
    assert_eq!(err.code, codes::FAILED);
    assert!(door.calls.contains(&DoorCall::Cancel("request-1".into())));
}

/// However the wait is left without the door's answer, the request is cancelled, once.
#[test]
fn a_wait_left_on_an_error_cancels_the_request_once() {
    let lost = || DoorError::Bus("the bus connection ended".into());
    // The list after a `HeldChanged` is refused; it cannot be read; the wait itself fails.
    for (list, event, code) in [
        (
            Some(Ok(("not-allowed".to_string(), vec![]))),
            Ok(DoorEvent::HeldChanged),
            codes::NOT_ALLOWED,
        ),
        (Some(Err(lost())), Ok(DoorEvent::HeldChanged), codes::BUS),
        (None, Err(lost()), codes::BUS),
    ] {
        let mut os = installed(&rom_port());
        let mut door = FakeDoor::reachable(vec![], one_fd());
        door.held.extend(list);
        door.events.push_back(event);
        let err = start(&mut os, &mut door).unwrap_err();
        assert_eq!(err.code, code, "{}", err.message);
        let cancels: Vec<_> = door
            .calls
            .iter()
            .filter(|c| matches!(c, DoorCall::Cancel(_)))
            .collect();
        assert_eq!(cancels, [&DoorCall::Cancel("request-1".into())], "{code}");
        assert_eq!(door.calls.last(), Some(&DoorCall::Close), "{code}");
    }
}

#[test]
fn members_other_than_the_record_lists_are_refused() {
    let door = FakeDoor::reachable(vec![single(ID1, SHA_A)], vec![("other.ch8".into(), 20)]);
    fails(door, codes::FAILED);
}

#[test]
fn the_codes_are_frozen() {
    assert_eq!(
        [
            codes::CANCELLED,
            codes::NOT_ALLOWED,
            codes::UNAVAILABLE,
            codes::FAILED,
            codes::BUS,
            codes::MISMATCH,
        ],
        [
            "launch.rom_cancelled",
            "launch.rom_not_allowed",
            "launch.rom_unavailable",
            "launch.rom_failed",
            "launch.rom_bus",
            "launch.rom_mismatch"
        ]
    );
}

// ---- a set, and what the status file keeps ----

#[test]
fn a_set_is_a_folder_of_links_and_rom_is_its_first_member() {
    let mut os = installed(&rom_port());
    let opened = vec![
        ("Pong.cue".to_string(), 20),
        ("Pong (Track 1).bin".to_string(), 21),
    ];
    let mut door = FakeDoor::reachable(vec![cue_set(ID1)], opened);
    let cmd = start(&mut os, &mut door).unwrap();
    let dir = format!("{RT}/ruya-roms/{ID1}");
    assert_eq!(cmd.argv[1], format!("{dir}/Pong.cue"));
    assert_eq!(
        os.nodes.get(&format!("{dir}/Pong.cue")),
        Some(&Node::Link("/proc/self/fd/20".into()))
    );
    assert_eq!(
        os.nodes.get(&format!("{dir}/Pong (Track 1).bin")),
        Some(&Node::Link("/proc/self/fd/21".into()))
    );
    assert_eq!(os.modes.get(&format!("{RT}/ruya-roms")), Some(&0o700));
    assert_eq!(os.inherited, [20, 21]);
}

#[test]
fn a_set_with_a_member_name_that_is_no_plain_name_is_refused() {
    for bad in ["../escape", "sub/x.bin", ".hidden", ""] {
        let mut set = cue_set(ID1);
        set.members[1].name = bad.into();
        let opened = vec![("Pong.cue".to_string(), 20), (bad.to_string(), 21)];
        let mut os = installed(&rom_port());
        let mut door = FakeDoor::reachable(vec![set], opened);
        let err = start(&mut os, &mut door).unwrap_err();
        assert_eq!(err.code, codes::FAILED, "{bad:?}");
        assert!(os.below(&format!("{RT}/ruya-roms")).is_empty(), "{bad:?}");
    }
}

#[test]
fn a_set_out_of_member_order_is_refused() {
    let mut set = cue_set(ID1);
    set.members.swap(0, 1); // the primary first: no descriptor leads
    let opened = vec![
        ("Pong (Track 1).bin".to_string(), 20),
        ("Pong.cue".to_string(), 21),
    ];
    fails(FakeDoor::reachable(vec![set], opened), codes::FAILED);
}

#[test]
fn the_status_file_keeps_the_code_only_and_a_later_launch_clears_it() {
    let mut os = installed(&rom_port());
    let mut door = asked(answer("cancelled", &[]));
    start(&mut os, &mut door).unwrap_err();
    assert_eq!(state(&os).launch_failed.as_deref(), Some(codes::CANCELLED));
    let mut door = FakeDoor::reachable(vec![single(ID1, SHA_A)], one_fd());
    start(&mut os, &mut door).unwrap();
    assert_eq!(state(&os).launch_failed, None);
    let text = String::from_utf8(
        os.read(&format!("{DATA}/.ruya-play/state.json"))
            .unwrap()
            .to_vec(),
    )
    .unwrap();
    for secret in [ID1, "/proc/self/fd", "pong.ch8", "Pong"] {
        assert!(!text.contains(secret), "{secret} in {text}");
    }
}

#[test]
fn a_set_folder_that_meets_a_full_disk_leaves_no_space() {
    let mut os = installed(&rom_port());
    os.fail_write(&format!("{RT}/ruya-roms"), std::io::ErrorKind::StorageFull);
    let opened = vec![
        ("Pong.cue".to_string(), 20),
        ("Pong (Track 1).bin".to_string(), 21),
    ];
    let mut door = FakeDoor::reachable(vec![cue_set(ID1)], opened);
    let err = start(&mut os, &mut door).unwrap_err();
    assert_eq!(err.code, codes::FAILED);
    assert_eq!(err.player_code, Some(launch_codes::NO_SPACE));
}
