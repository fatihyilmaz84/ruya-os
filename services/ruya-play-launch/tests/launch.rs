//! The launcher end to end on a fake sandbox (RUY-901): the env deny table, placeholders, the
//! argv of each runner kind, the prefix, setup once, a failed setup, the epoch rebuild and planted
//! links, the system runner scan and the arguments.

mod common;

use common::*;
use ruya_play_format::state::launch_codes;
use ruya_play_launch::fake::{FakeDoor, FakeOs, Node, MADE};
use ruya_play_launch::os::{join, Exit, LaunchOs, MAX_COPY_DEPTH};
use ruya_play_launch::plan::{plan, substitute, Action, Inputs, Places, PrefixWork, Rebuild};
use ruya_play_launch::runners::{scan, MAX_RUNNER_DIRS};
use ruya_play_launch::state::{PrefixRecord, RunnerInUse, State, NO_PREFIX};
use ruya_play_launch::windows::Server;
use ruya_play_launch::Failure;
use serde_json::json;
use std::collections::BTreeMap;
use std::time::Duration;

fn args_of(cmd: &ruya_play_launch::os::Command) -> Vec<&str> {
    cmd.argv.iter().map(String::as_str).collect()
}

// ---- the environment ----

#[test]
fn run_env_may_not_name_what_the_platform_owns() {
    for name in [
        "LD_PRELOAD",
        "PATH",
        "XDG_DATA_HOME",
        "FLATPAK_ID",
        "RUYA_RUNNER",
        "PWD",
        "UMU_ID",
    ] {
        let mut g = Game::native();
        g.set(
            "/run",
            json!({"runner": "native", "command": ["${payload}/game"],
                             "env": {name: "/tmp/evil"}}),
        );
        let mut os = g.install();
        let err = launch(&mut os, &[]).unwrap_err();
        assert_eq!(err.code, "env.reserved", "{name}");
        assert!(os.runs.is_empty(), "{name}: nothing ran");
    }
}

#[test]
fn the_environment_is_base_then_run_env_then_the_launchers_own() {
    let g = Game::wine();
    let mut os = g.install();
    let cmd = launch(&mut os, &[]).unwrap();
    // The base environment passes.
    assert_eq!(cmd.env["PATH"], "/app/bin:/usr/bin");
    assert_eq!(cmd.env["FLATPAK_ID"], "play.com.example.hop");
    // run.env adds what the deny table lets through, after the launcher's defaults (Wine takes
    // the later entry).
    assert_eq!(cmd.env["WINEDLLOVERRIDES"], "mscoree,mshtml=;dinput8=n,b");
    // The launcher's own variables win over the base environment.
    assert_eq!(cmd.env["WINEPREFIX"], PREFIX);
    assert_eq!(cmd.env["WINELOADER"], "/app/components/wine/bin/wine");
    assert_eq!(cmd.env["WINESERVER"], "/app/components/wine/bin/wineserver");
}

#[test]
fn winearch_is_set_only_when_the_prefix_is_created() {
    let mut os = Game::wine().install();
    let first = launch(&mut os, &[]).unwrap();
    assert_eq!(first.env.get("WINEARCH").map(String::as_str), Some("win64"));
    let mut env = base_env();
    env.insert("WINEARCH".into(), "win32".into());
    let second = ruya_play_launch::prepare(&mut os, &mut FakeDoor::new(), &[], &env)
        .unwrap()
        .command;
    assert_eq!(
        second.env.get("WINEARCH"),
        None,
        "an existing prefix keeps its arch"
    );
}

#[test]
fn a_missing_data_folder_is_one_sentence() {
    let mut os = Game::native().install();
    let mut env = base_env();
    env.remove("XDG_DATA_HOME");
    let err = ruya_play_launch::prepare(&mut os, &mut FakeDoor::new(), &[], &env).unwrap_err();
    assert_eq!(err.code, "launch.environment");
    env.insert("XDG_DATA_HOME".into(), "relative/data".into());
    let err = ruya_play_launch::prepare(&mut os, &mut FakeDoor::new(), &[], &env).unwrap_err();
    assert_eq!(err.code, "launch.environment");
}

// ---- placeholders ----

fn places() -> Places {
    Places {
        payload: "/app/payload".into(),
        data: "/d".into(),
        config: "/c".into(),
        prefix: Some("/d/prefix".into()),
        disc: Some("/app/payload/disc1.iso".into()),
        game: Some("/d/.ruya-play/game".into()),
        rom: Some("/proc/self/fd/7".into()),
        components: BTreeMap::from([("wine".to_string(), "/app/runners/Wine10".to_string())]),
    }
}

#[test]
fn placeholders_substitute_only_the_named_ones() {
    let p = places();
    let cases = [
        ("${payload}/Hop.exe", "/app/payload/Hop.exe"),
        ("--save=${data}/s", "--save=/d/s"),
        ("${config}", "/c"),
        ("${prefix}/drive_c", "/d/prefix/drive_c"),
        ("${disc}", "/app/payload/disc1.iso"),
        ("${game}/System/UT.exe", "/d/.ruya-play/game/System/UT.exe"),
        ("--rom=${rom}", "--rom=/proc/self/fd/7"),
        ("${component:wine}/bin", "/app/runners/Wine10/bin"),
        ("${data}${data}", "/d/d"),
        // Anything else is literal.
        ("${HOME}/x", "${HOME}/x"),
        ("$data", "$data"),
        ("${payload", "${payload"),
        ("${}", "${}"),
        ("${PAYLOAD}", "${PAYLOAD}"),
        ("plain", "plain"),
    ];
    for (input, want) in cases {
        assert_eq!(substitute(input, &p).unwrap(), want, "{input}");
    }
}

/// Every placeholder of the format's list gets its value here (RUY-1019: `${game}` once fell
/// to `${disc}`'s value), so a name added to the list without a launcher arm fails.
#[test]
fn every_placeholder_of_the_format_has_its_own_value() {
    let p = places();
    let mut seen = Vec::new();
    for name in ruya_play_format::limits::PLACEHOLDERS {
        let got = substitute(&format!("${{{name}}}"), &p).unwrap();
        assert_ne!(got, format!("${{{name}}}"), "{name} is not substituted");
        assert!(
            !seen.contains(&got),
            "{name} has another placeholder's value {got}"
        );
        seen.push(got);
    }
}

#[test]
fn a_named_placeholder_without_a_value_fails() {
    let mut p = places();
    p.prefix = None;
    assert_eq!(
        substitute("${prefix}", &p).unwrap_err().code,
        "launch.placeholder"
    );
    p.game = None;
    assert_eq!(
        substitute("${game}/x", &p).unwrap_err().code,
        "launch.placeholder"
    );
    assert_eq!(
        substitute("${component:dosbox}", &p).unwrap_err().code,
        "launch.placeholder"
    );
}

#[test]
fn a_native_game_runs_its_command() {
    let mut os = Game::native().install();
    let cmd = launch(&mut os, &[]).unwrap();
    assert_eq!(
        args_of(&cmd),
        ["/app/payload/game", &format!("--data={DATA}/x")]
    );
    assert_eq!(cmd.cwd, "/app/payload");
    assert_eq!(
        cmd.env.get("WINEPREFIX").map(String::as_str),
        Some("/tmp/elsewhere")
    );
    assert!(os.runs.is_empty());
}

// ---- runner kinds ----

#[test]
fn wine_runs_through_its_loader() {
    let mut os = Game::wine().install();
    let cmd = launch(&mut os, &[]).unwrap();
    assert_eq!(
        args_of(&cmd),
        [
            "/app/components/wine/bin/wine",
            "/app/payload/Hop.exe",
            "-fullscreen"
        ]
    );
    let s = state(&os);
    assert_eq!(
        s.runner,
        Some(RunnerInUse {
            component: "wine".into(),
            family: "wine".into(),
            version: "9.20".into(),
            source: "bundled".into(),
            hash: None,
        })
    );
}

/// The `WINEDLLOVERRIDES` of the four programs of a first Wine launch (the first program of the new
/// prefix, its server's end, the setup step, its server's end) and of the game.
fn wine_overrides(run_env: serde_json::Value) -> Vec<Option<String>> {
    let mut g = Game::wine();
    g.set("/run/env", run_env);
    let mut os = g.install();
    let game = launch(&mut os, &[]).unwrap();
    assert_eq!(os.runs.len(), 4);
    os.runs
        .iter()
        .chain([&game])
        .map(|c| c.env.get("WINEDLLOVERRIDES").cloned())
        .collect()
}

#[test]
fn plain_wine_never_asks_to_install_mono_or_gecko() {
    let off = Some("mscoree,mshtml=".to_string());
    assert_eq!(wine_overrides(json!({})), vec![off; 5]);
    // The package's own overrides are joined: over the defaults in a setup step and the game, under
    // them in the launcher's own programs, which make the prefix.
    for package in ["dinput8=n,b", "mscoree=b;dinput8=n,b"] {
        let own = Some(format!("{package};mscoree,mshtml="));
        let theirs = Some(format!("mscoree,mshtml=;{package}"));
        assert_eq!(
            wine_overrides(json!({"WINEDLLOVERRIDES": package})),
            [own.clone(), own, theirs.clone(), theirs.clone(), theirs],
            "{package}"
        );
    }
}

/// Proton brings its own Mono and Gecko: nothing is added.
#[test]
fn proton_gets_no_dll_overrides_but_the_packages() {
    for (run_env, want) in [
        (json!({}), None),
        (
            json!({"WINEDLLOVERRIDES": "dinput8=n,b"}),
            Some("dinput8=n,b"),
        ),
    ] {
        let mut g = proton_game(1);
        g.set("/run/env", run_env);
        let mut os = g.install();
        add_system_runner(&mut os, "ProtonGE10", "proton-ge", "proton", "10.0");
        let game = launch(&mut os, &[]).unwrap();
        assert!(!os.runs.is_empty());
        for c in os.runs.iter().chain([&game]) {
            assert_eq!(c.env.get("WINEDLLOVERRIDES").map(String::as_str), want);
        }
    }
}

/// The wine game turned into a Proton one on the system's runner, with this prefix epoch.
/// [`proton_game`] with the system GE-Proton, before the first launch.
fn proton_os(cwd: Option<&str>) -> FakeOs {
    let mut g = proton_game(1);
    if let Some(cwd) = cwd {
        g.manifest["run"]["cwd"] = json!(cwd);
    }
    let mut os = g.install();
    add_system_runner(
        &mut os,
        "ProtonGE10",
        "proton-ge",
        "proton",
        "GE-Proton10-9",
    );
    os
}

#[test]
fn proton_runs_waitforexitandrun_with_its_compat_folders() {
    let mut os = proton_os(None);
    os.file(
        "/app/runners/ProtonGE10/.ruya-runner-hash",
        format!("{}\n", "ab".repeat(32)),
    );
    let cmd = launch(&mut os, &[]).unwrap();
    assert_eq!(
        args_of(&cmd),
        [
            "/app/runners/ProtonGE10/proton",
            "waitforexitandrun",
            "/app/payload/Hop.exe",
            "-fullscreen"
        ]
    );
    assert_eq!(
        cmd.env.get("WINEPREFIX"),
        None,
        "Proton derives its own prefix"
    );
    assert_eq!(cmd.env["STEAM_COMPAT_DATA_PATH"], format!("{DATA}/proton"));
    assert_eq!(
        cmd.env["STEAM_COMPAT_CLIENT_INSTALL_PATH"],
        format!("{DATA}/proton/client")
    );
    assert_eq!(
        os.kind(DATA, "proton/client").unwrap(),
        Some(ruya_play_launch::os::Kind::Dir)
    );
    // The prefix is proton's pfx, made from the template.
    assert!(os
        .read(&format!("{DATA}/proton/pfx/drive_c/windows/system.ini"))
        .is_some());
    // The setup step runs through "proton run", with no wineserver step, after the first program.
    assert_eq!(os.runs.len(), 2);
    assert_eq!(
        args_of(&os.runs[1])[..3],
        [
            "/app/runners/ProtonGE10/proton",
            "run",
            "/app/payload/redist/vc.exe"
        ]
    );
    let r = state(&os).runner.unwrap();
    assert_eq!(
        (r.family.as_str(), r.source.as_str()),
        ("proton-ge", "system")
    );
    assert_eq!(r.hash, Some("ab".repeat(32)));
}

#[test]
fn proton_outside_steam_has_a_game_id_of_zero_that_nothing_overrides() {
    // protonfixes parses a game id out of STEAM_COMPAT_DATA_PATH when none of SteamAppId,
    // SteamGameId and UMU_ID is set, and stops on a path without digits (RUY-969).
    let mut os = proton_os(None);
    let mut env = base_env();
    env.insert("SteamAppId".into(), "620".into());
    env.insert("SteamGameId".into(), "620".into());
    env.insert("UMU_ID".into(), "umu-620".into());
    let cmd = ruya_play_launch::prepare(&mut os, &mut FakeDoor::new(), &[], &env)
        .unwrap()
        .command;
    assert_eq!(cmd.env["SteamAppId"], "0", "an inherited id is replaced");
    assert_eq!(cmd.env["SteamGameId"], "0");
    assert!(
        !cmd.env.contains_key("UMU_ID"),
        "an inherited umu id would beat the 0: {:?}",
        cmd.env.get("UMU_ID")
    );
    assert!(
        !os.runs[0].env.contains_key("UMU_ID"),
        "nor in a setup step"
    );
    // The setup step runs through the same environment.
    assert_eq!(os.runs[0].env["SteamAppId"], "0");
    assert_eq!(os.runs[0].env["SteamGameId"], "0");
}

#[test]
fn nothing_of_a_package_puts_proton_back_on_hidraw() {
    // RUY-2338: PROTON_* passes the deny table, and GE-Proton drops PROTON_DISABLE_HIDRAW for
    // either of the two fallbacks.
    let fallbacks = [
        "PROTON_STEAMINPUT_FALLBACK",
        "PROTON_STEAMINPUT_XINPUT_FALLBACK",
    ];
    let mut os = proton_os(None);
    let mut m: serde_json::Value =
        serde_json::from_slice(os.read("/app/play.json").unwrap()).unwrap();
    m["run"]["env"] = json!({
        "PROTON_DISABLE_HIDRAW": "0", fallbacks[0]: "1", fallbacks[1]: "1", "PROTON_LOG": "1"
    });
    os.file("/app/play.json", m.to_string());
    let cmd = launch(&mut os, &[]).unwrap();
    assert_eq!(os.runs.len(), 2, "the first program and the setup step");
    for env in [&cmd.env, &os.runs[0].env, &os.runs[1].env] {
        assert_eq!(env["PROTON_DISABLE_HIDRAW"], "1");
        for name in fallbacks {
            assert!(!env.contains_key(name), "{name}");
        }
        assert_eq!(env["PROTON_LOG"], "1", "the rest of run.env passes");
    }
}

#[test]
fn run_env_cannot_set_the_steam_game_id_names() {
    // They are not names the grammar allows (capital letters only), so with PWD and UMU_ID in the
    // deny table no package gets between the launcher and what protonfixes reads.
    for name in ["SteamAppId", "SteamGameId"] {
        let mut g = Game::native();
        g.set(
            "/run",
            json!({"runner": "native", "command": ["${payload}/game"], "env": {name: "1"}}),
        );
        let mut os = g.install();
        let err = launch(&mut os, &[]).unwrap_err();
        assert_eq!(err.code, "env.bad_name", "{name}");
        assert!(os.runs.is_empty(), "{name}: nothing ran");
    }
}

#[test]
fn every_kind_gets_the_working_folder_as_pwd() {
    // No shell sets it before the exec; protonfixes reads it without a fallback.
    let mut env = base_env();
    env.insert("PWD".into(), "/somewhere/else".into());
    let mut os = Game::native().install();
    let cmd = ruya_play_launch::prepare(&mut os, &mut FakeDoor::new(), &[], &env)
        .unwrap()
        .command;
    assert_eq!(cmd.cwd, "/app/payload");
    assert_eq!(cmd.env["PWD"], cmd.cwd);
    let mut os = Game::wine().install();
    let cmd = ruya_play_launch::prepare(&mut os, &mut FakeDoor::new(), &[], &env)
        .unwrap()
        .command;
    assert_eq!(cmd.env["PWD"], "/app/payload");
    assert_eq!(os.runs[0].env["PWD"], os.runs[0].cwd, "a setup step too");
    // run.cwd moves it along.
    let mut os = proton_os(Some("${data}/work"));
    let cmd = ruya_play_launch::prepare(&mut os, &mut FakeDoor::new(), &[], &env)
        .unwrap()
        .command;
    assert_eq!(cmd.cwd, format!("{DATA}/work"));
    assert_eq!(cmd.env["PWD"], cmd.cwd);
    assert_eq!(os.runs[0].env["PWD"], os.runs[0].cwd);
}

#[test]
fn only_proton_gets_a_steam_game_id() {
    for mut os in [Game::native().install(), Game::wine().install()] {
        let cmd = launch(&mut os, &[]).unwrap();
        assert!(!cmd.env.contains_key("SteamAppId"));
        assert!(!cmd.env.contains_key("SteamGameId"));
    }
}

#[test]
fn an_emulator_names_its_component_itself() {
    let mut g = Game::native();
    g.set(
        "/run",
        json!({"runner": "emulator", "component": "dosbox",
                         "command": ["${component:dosbox}/dosbox", "${disc}"],
                         "discs": ["payload/disc1.iso"]}),
    );
    g.manifest["components"] =
        json!([{"id": "dosbox", "type": "emulator", "source": "system", "min": "0.74"}]);
    g.files.push(("payload/disc1.iso".into(), b"iso".to_vec()));
    let mut os = g.install();
    add_system_runner(&mut os, "DOSBox", "dosbox", "emulator", "0.74.3");
    let cmd = launch(&mut os, &[]).unwrap();
    assert_eq!(
        args_of(&cmd),
        ["/app/runners/DOSBox/dosbox", "/app/payload/disc1.iso"]
    );
}

#[test]
fn a_system_runner_of_another_kind_is_refused() {
    let mut g = Game::wine();
    g.set("/components/0/source", json!("system"));
    g.manifest["components"][0]
        .as_object_mut()
        .unwrap()
        .remove("bundled");
    g.files.retain(|(p, _)| !p.starts_with("components/"));
    let mut os = g.install();
    add_system_runner(&mut os, "Odd", "wine", "proton", "10.0");
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.code, "launch.runner_kind");
}

// ---- prefix and setup ----

const REG_ADD: [&str; 11] = [
    "/app/components/wine/bin/wine",
    "reg",
    "add",
    r"HKLM\System\CurrentControlSet\Services\WineBus",
    "/v",
    "DisableHidraw",
    "/t",
    "REG_DWORD",
    "/d",
    "1",
    "/f",
];

/// The runs after the registry step that a new or rebuilt wine prefix starts with (RUY-2338).
fn after_registry(os: &FakeOs) -> &[ruya_play_launch::os::Command] {
    assert_eq!(args_of(&os.runs[0]), REG_ADD);
    assert_eq!(
        args_of(&os.runs[1]),
        ["/app/components/wine/bin/wineserver", "-w"]
    );
    &os.runs[2..]
}

fn registry_runs(os: &FakeOs) -> usize {
    os.runs.iter().filter(|c| args_of(c) == REG_ADD).count()
}

#[test]
fn a_wine_prefix_is_kept_off_hidraw_once_when_it_is_made() {
    // From a template, and made by the registry step itself (then with the package's arch).
    for prefix in [
        json!({"arch": "win64", "template": "payload/prefix-template", "epoch": 1}),
        json!({"arch": "win64", "epoch": 1}),
    ] {
        let mut g = Game::wine();
        g.set("/run/prefix", prefix);
        let mut os = g.install();
        launch(&mut os, &[]).unwrap();
        assert_eq!(after_registry(&os).len(), 2, "then the setup step");
        for run in &os.runs[..2] {
            assert_eq!(run.env["WINEPREFIX"], PREFIX);
            assert_eq!(run.env["WINEARCH"], "win64");
        }
        // What Wine makes of a prefix without a template.
        os.dir(&format!("{PREFIX}/drive_c"));
        os.runs.clear();
        launch(&mut os, &[]).unwrap();
        assert!(os.runs.is_empty(), "not at the next launch: {:?}", os.runs);
    }
}

#[test]
fn a_rebuilt_wine_prefix_is_kept_off_hidraw_again() {
    let mut os = played_once();
    update_to_epoch(&mut os, 2);
    os.runs.clear();
    launch(&mut os, &[]).unwrap();
    assert_eq!(registry_runs(&os), 1);
    assert_eq!(after_registry(&os).len(), 2, "then the setup step");
}

/// A new Proton prefix has a first program too, before the package's: one that ends at once.
#[test]
fn a_new_proton_prefix_is_completed_by_a_program_that_ends_at_once() {
    let mut os = proton_os(None);
    launch(&mut os, &[]).unwrap();
    let run = |c: &ruya_play_launch::os::Command| args_of(c)[1..].join(" ");
    let runs: Vec<String> = os.runs.iter().map(run).collect();
    let first = r"run c:\windows\system32\cmd.exe /c exit";
    assert_eq!(runs, [first, "run /app/payload/redist/vc.exe /q"]);
    // What Proton makes of it.
    os.dir(&format!("{DATA}/proton/pfx"));
    os.runs.clear();
    launch(&mut os, &[]).unwrap();
    assert!(os.runs.is_empty(), "not at the next launch: {:?}", os.runs);
}

/// The runner fills the prefix while its first program runs: when that does not end well, nothing of
/// the package starts, and the next launch makes the prefix again, with the same 10 minutes.
#[test]
fn a_prefix_whose_first_program_fails_is_made_again_before_anything_starts() {
    let fails = [
        (Exit::Code(1), 5, "ended with code 1"),
        (Exit::Signal(6), 5, "was stopped by signal 6"),
        (Exit::Code(0), 11 * 60, "did not finish within 10 minutes"),
    ];
    for start in new_prefixes().into_iter().chain([rebuilt()]) {
        for (exit, took, why) in fails {
            let what = format!("{}, {why}", start.what);
            let mut os = start.os.clone();
            os.runs.clear();
            os.on_run(start.first, exit, Duration::from_secs(took));
            for _ in 0..2 {
                let e = launch(&mut os, &[]).unwrap_err();
                assert_eq!(e.code, "launch.setup_failed", "{what}");
                assert!(e.message.ends_with(&format!("{why}.")), "{}", e.message);
                let code = state(&os).launch_failed;
                assert_eq!(code.as_deref(), Some("launch.setup_failed"), "{what}");
                assert_eq!(
                    state(&os).setup_failed,
                    None,
                    "{what}: no step of the package"
                );
                assert_nothing_started(&os, &what);
            }
            os.rules.clear();
            // Nearly the whole limit is there for a prefix that is made again.
            os.on_run(start.first, Exit::Code(0), Duration::from_secs(9 * 60));
            assert_whole(os, &start, &what);
        }
    }
}

/// The prefix is recorded before the setup steps: one that fails does not make it again.
#[test]
fn a_failed_setup_step_does_not_make_the_prefix_again() {
    let mut os = Game::wine().install();
    os.on_run("vc.exe", Exit::Code(3), Duration::from_secs(5));
    launch(&mut os, &[]).unwrap_err();
    assert_eq!(state(&os).prefix.epoch, Some(1));
    os.runs.clear();
    launch(&mut os, &[]).unwrap_err();
    assert_eq!(registry_runs(&os), 0);
}

#[test]
fn a_new_prefix_is_the_template_copied_with_dosdevices() {
    let mut os = Game::wine().install();
    launch(&mut os, &[]).unwrap();
    assert_eq!(
        os.read(&format!("{PREFIX}/drive_c/windows/system.ini")),
        Some(&b"[boot]"[..])
    );
    assert_eq!(
        os.nodes.get(&format!("{PREFIX}/dosdevices/c:")),
        Some(&Node::Link("../drive_c".into()))
    );
    assert_eq!(
        os.nodes.get(&format!("{PREFIX}/dosdevices/z:")),
        Some(&Node::Link("/".into()))
    );
    assert_eq!(state(&os).prefix.epoch, Some(1));
}

#[test]
fn a_prefix_without_template_is_left_to_the_runner() {
    let mut g = Game::wine();
    g.set("/run/prefix", json!({"arch": "win32"}));
    let mut os = g.install();
    let cmd = launch(&mut os, &[]).unwrap();
    assert_eq!(os.kind(PREFIX, "").unwrap(), None);
    assert_eq!(cmd.env["WINEARCH"], "win32");
}

#[test]
fn setup_runs_once() {
    let mut g = Game::wine();
    g.set(
        "/run/setup",
        json!([
            {"id": "vcredist", "command": ["${payload}/redist/vc.exe", "/q"], "once": true},
            {"id": "every", "command": ["${payload}/redist/vc.exe", "/check"]}
        ]),
    );
    let mut os = g.install();
    launch(&mut os, &[]).unwrap();
    let first: Vec<Vec<String>> = after_registry(&os).iter().map(|c| c.argv.clone()).collect();
    assert_eq!(
        first,
        vec![
            vec![
                "/app/components/wine/bin/wine".to_string(),
                "/app/payload/redist/vc.exe".into(),
                "/q".into()
            ],
            vec![
                "/app/components/wine/bin/wineserver".to_string(),
                "-w".into()
            ],
            vec![
                "/app/components/wine/bin/wine".to_string(),
                "/app/payload/redist/vc.exe".into(),
                "/check".into()
            ],
            vec![
                "/app/components/wine/bin/wineserver".to_string(),
                "-w".into()
            ],
        ]
    );
    assert_eq!(
        os.runs[0].env["WINEPREFIX"], PREFIX,
        "setup runs in the game's environment"
    );
    assert_eq!(state(&os).prefix.setup_done, vec!["vcredist".to_string()]);

    os.runs.clear();
    launch(&mut os, &[]).unwrap();
    let again: Vec<&str> = os.runs.iter().map(|c| c.argv[1].as_str()).collect();
    assert_eq!(
        again,
        ["/app/payload/redist/vc.exe", "-w"],
        "only the step without once"
    );
    assert_eq!(os.runs[0].argv[2], "/check");
}

#[test]
fn a_failed_setup_is_reported_and_the_game_does_not_start() {
    let mut os = Game::wine().install();
    os.on_run("vc.exe", Exit::Code(3), Duration::from_secs(5));
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.code, "launch.setup_failed");
    assert!(
        err.message.contains("vcredist") && err.message.contains("code 3"),
        "{}",
        err.message
    );
    let s = state(&os);
    assert_eq!(
        s.setup_failed.as_ref().map(|f| f.step.as_str()),
        Some("vcredist")
    );
    assert_eq!(s.setup_failed.unwrap().message, err.message);
    assert!(s.prefix.setup_done.is_empty());
    assert_eq!(
        after_registry(&os).len(),
        1,
        "no wineserver -w after a failed step"
    );

    // The next launch runs the step again; passing clears the failure.
    os.rules.clear();
    os.runs.clear();
    launch(&mut os, &[]).unwrap();
    assert_eq!(os.runs.len(), 2);
    let s = state(&os);
    assert_eq!(s.setup_failed, None);
    assert_eq!(s.prefix.setup_done, vec!["vcredist".to_string()]);
}

#[test]
fn a_setup_step_that_runs_too_long_is_a_failure() {
    let mut os = Game::wine().install();
    os.on_run("vc.exe", Exit::Code(0), Duration::from_secs(9 * 60));
    os.on_run("wineserver", Exit::Code(0), Duration::from_secs(2 * 60));
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.code, "launch.setup_failed");
    assert!(err.message.contains("10 minutes"), "{}", err.message);
    assert_eq!(
        after_registry(&os).len(),
        2,
        "the step and its wait share one deadline"
    );
}

#[test]
fn a_wait_that_runs_too_long_fails_the_step() {
    let mut os = Game::wine().install();
    os.on_run("wineserver", Exit::Code(0), Duration::from_secs(11 * 60));
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.code, "launch.setup_failed");
    assert_eq!(state(&os).prefix.setup_done, Vec::<String>::new());
}

// ---- the epoch rebuild ----

fn played_once() -> FakeOs {
    let mut os = Game::wine().install();
    launch(&mut os, &[]).unwrap();
    let save = format!("{PREFIX}/drive_c/users/steamuser/Documents/Hop");
    os.file(&format!("{save}/slot1.sav"), "level 7");
    os.file(
        &format!("{PREFIX}/drive_c/windows/junk.dll"),
        "old runner's file",
    );
    os
}

/// The template has a file where the game keeps its save: the player's wins, and it is whole.
fn template_save(g: &mut Game) {
    g.put(&format!("payload/prefix-template/{SAVE}"), b"level 1");
}

/// `game` after the update to `epoch`.
fn update_to_epoch(os: &mut FakeOs, epoch: u64) {
    let mut g = Game::wine();
    g.set("/run/prefix/epoch", json!(epoch));
    template_save(&mut g);
    g.install_into(os);
}

#[test]
fn an_epoch_rebuild_keeps_the_saves() {
    let mut os = played_once();
    update_to_epoch(&mut os, 2);
    os.runs.clear();
    launch(&mut os, &[]).unwrap();
    let save = format!("{PREFIX}/drive_c/users/steamuser/Documents/Hop/slot1.sav");
    assert_eq!(os.read(&save), Some(&b"level 7"[..]), "the save is back");
    assert_eq!(
        os.read(&format!("{PREFIX}/drive_c/windows/junk.dll")),
        None,
        "the prefix is new"
    );
    assert!(os
        .read(&format!("{PREFIX}/drive_c/windows/system.ini"))
        .is_some());
    assert_eq!(
        os.read(&format!(
            "{DATA}/.ruya-play/prefix-epoch-1-backup/drive_c/users/steamuser/Documents/Hop/slot1.sav"
        )),
        Some(&b"level 7"[..]),
        "the backup stays"
    );
    let s = state(&os);
    assert_eq!((s.prefix.epoch, s.prefix.backup_of), (Some(2), None));
    assert_eq!(
        after_registry(&os).len(),
        2,
        "setup runs again for the new prefix"
    );
}

/// Only the newest backup of a prefix is kept (05 §6.3): the rebuild from epoch 2 removes the one
/// from epoch 1 and an older one, and what a launcher from before RUY-2375 left; a link with a
/// backup's name goes as a link, the other prefix's backup and other names stay.
#[test]
fn only_the_newest_epoch_backup_is_kept() {
    let mut os = played_once();
    update_to_epoch(&mut os, 2);
    launch(&mut os, &[]).unwrap();
    let dir = format!("{DATA}/.ruya-play");
    os.file(&format!("{dir}/prefix-epoch-0-backup/old.sav"), "older");
    os.file(&format!("{dir}/epoch-1-backup/old.sav"), "0.0.137's");
    os.file(&format!("{dir}/proton-epoch-0-backup/o.sav"), "the other's");
    os.file("/home/p/keep/f", "not the launcher's");
    os.link(&format!("{dir}/prefix-epoch-7-backup"), "/home/p/keep");
    os.file(
        &format!("{dir}/prefix-epoch-x-backup/f"),
        "not a backup name",
    );
    update_to_epoch(&mut os, 3);
    launch(&mut os, &[]).unwrap();
    let names: Vec<String> = os
        .list(&dir, "")
        .unwrap()
        .into_iter()
        .map(|(n, _)| n)
        .collect();
    assert_eq!(
        names,
        [
            "prefix-epoch-2-backup",
            "prefix-epoch-x-backup",
            "proton-epoch-0-backup",
            "state.json"
        ]
    );
    assert_eq!(
        os.read(&format!(
            "{dir}/prefix-epoch-2-backup/drive_c/users/steamuser/Documents/Hop/slot1.sav"
        )),
        Some(&b"level 7"[..]),
        "the newest backup stays"
    );
    assert_eq!(os.read("/home/p/keep/f"), Some(&b"not the launcher's"[..]));
    assert_eq!(state(&os).prefix.epoch, Some(3));
}

// ---- a rebuild cut short (RUY-2350) ----

/// A file at the root of the prefix that was there: the last one a removal reaches, so it tells an
/// old prefix from a new one.
const OLD: &str = ".update-timestamp";

/// Where a cut left the rebuild, by the status file and the prefix.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Left {
    /// The backup is not recorded: the old prefix is whole.
    BackingUp,
    /// The backup is recorded and the old prefix is still there, or a part of it.
    Removing,
    /// The backup is recorded and there is no prefix.
    Gone,
    /// The backup is recorded and the new prefix is there, or a part of it.
    Making,
    /// The rebuild is recorded as done.
    Done,
}

fn left(os: &FakeOs, prefix: &str) -> Left {
    let there = |p: &str| os.nodes.contains_key(p);
    match state(os).prefix.backup_of {
        None if state(os).prefix.epoch == Some(1) => Left::BackingUp,
        None => Left::Done,
        Some(_) if !there(prefix) => Left::Gone,
        Some(_) if there(&format!("{prefix}/{OLD}")) => Left::Removing,
        Some(_) => Left::Making,
    }
}

/// The backup an earlier rebuild left: it goes only once this one is done.
fn older_backup() -> String {
    format!("{DATA}/.ruya-play/prefix-epoch-0-backup/old.sav")
}

/// A game played at epoch 1 whose package was updated to epoch 2.
fn to_rebuild() -> FakeOs {
    let mut os = played_once();
    os.file(&older_backup(), "older");
    os.file(&format!("{PREFIX}/{OLD}"), "1");
    update_to_epoch(&mut os, 2);
    fills(&mut os, "DisableHidraw", PREFIX);
    os.runs.clear();
    os
}

/// The first cut that leaves the rebuild at `at`.
fn cut_at(os: &FakeOs, prefix: &str, at: Left) -> FakeOs {
    every_cut(os, FakeOs::restart)
        .map(|(_, os)| os)
        .find(|os| left(os, prefix) == at)
        .expect("a cut there")
}

/// The next launch, from `os`, ends the rebuild to `epoch`: the save is back, the prefix is new and
/// set up, nothing is pending. Then the game saves again, and one more launch leaves that alone.
fn assert_recovers(mut os: FakeOs, prefix: &str, epoch: u64, why: &str) {
    launch(&mut os, &[]).unwrap_or_else(|e| panic!("{why}: {e}"));
    let save = format!("{prefix}/{SAVE}");
    let text = |os: &FakeOs| {
        os.read(&save)
            .map(|b| String::from_utf8_lossy(b).into_owned())
    };
    assert_eq!(text(&os).as_deref(), Some("level 7"), "{why}: the save");
    for old in [OLD, "drive_c/windows/junk.dll"] {
        let old = format!("{prefix}/{old}");
        assert!(!os.nodes.contains_key(&old), "{why}: {old} is still there");
    }
    for f in os.made_by.values().flatten().chain(&os.server_files) {
        // Whole: what the runner made, or the player's own when it is a declared save.
        let whole = [Some(MADE), Some(&b"the player's"[..])];
        assert!(whole.contains(&os.read(f)), "{why}: {f}: {:?}", os.read(f));
    }
    let s = state(&os);
    assert_eq!(
        (s.prefix.epoch, s.prefix.backup_of),
        (Some(epoch), None),
        "{why}"
    );
    assert_eq!(s.prefix.setup_done, ["vcredist"], "{why}");
    let setup = |os: &FakeOs| os.runs.iter().any(|c| c.argv.join(" ").contains("vc.exe"));
    assert!(setup(&os), "{why}: setup runs in the new prefix");

    os.runs.clear();
    os.file(&save, "level 8");
    let flushed = os.syncs;
    launch(&mut os, &[]).unwrap();
    assert_eq!(text(&os).as_deref(), Some("level 8"), "{why}: a newer save");
    assert!(!setup(&os), "{why}: the prefix stays");
    assert_eq!(os.syncs, flushed, "{why}: a normal launch flushes nothing");
}

/// The prefix work by what the status file has pending and recorded, and whether the folder is
/// there: a pending backup decides first, then the folder, then the record.
#[test]
fn the_status_file_decides_the_prefix_work_before_the_folder_does() {
    let create = |epoch| {
        Some(PrefixWork {
            epoch,
            rebuild: None,
        })
    };
    let rebuild = |from, epoch| {
        let saves = vec!["drive_c/users/steamuser/Documents/Hop".into()];
        Some(PrefixWork {
            epoch,
            rebuild: Some(Rebuild { from, saves }),
        })
    };
    // The prefix that is being made, backup_of, prefix there, recorded epoch, the package's epoch.
    let cases = [
        (None, false, None, 0, create(0)),
        (None, false, Some(1), 2, create(2)),
        (None, true, None, 0, rebuild(0, 0)),
        (None, true, None, 1, rebuild(0, 1)),
        (None, true, Some(0), 0, None),
        (None, true, Some(1), 2, rebuild(1, 2)),
        (None, true, Some(2), 2, None),
        (None, true, Some(3), 2, None),
        (Some(1), false, Some(1), 2, rebuild(1, 2)),
        (Some(1), true, Some(1), 2, rebuild(1, 2)),
        (Some(1), false, Some(1), 1, rebuild(1, 1)),
        (Some(1), true, Some(1), 0, rebuild(1, 0)),
        (Some(1), false, Some(2), 3, rebuild(1, 3)),
        (Some(1), true, Some(2), 2, rebuild(1, 2)),
        (Some(0), true, None, 0, rebuild(0, 0)),
    ];
    let made_anew = [
        (Some("prefix"), None, true, None, 0, create(0)),
        (Some("prefix"), None, true, None, 1, create(1)),
        (Some("prefix"), None, false, None, 1, create(1)),
        // The backup still says where the saves are.
        (Some("prefix"), Some(1), true, None, 2, rebuild(1, 2)),
        (Some("prefix"), Some(1), false, None, 2, rebuild(1, 2)),
        // Another prefix than the one of this package's runner.
        (Some("proton/pfx"), None, true, None, 1, rebuild(0, 1)),
        (Some("proton/pfx"), None, true, Some(1), 1, None),
    ];
    let not_making = cases.map(|(b, p, e, to, want)| (None, b, p, e, to, want));
    for (making, backup_of, prefix_exists, epoch, to, want) in
        not_making.into_iter().chain(made_anew)
    {
        let mut g = Game::wine();
        g.set("/run/prefix/epoch", json!(to));
        let loaded = ruya_play_launch::load(&g.install()).unwrap();
        let state = State {
            prefix: PrefixRecord {
                epoch,
                backup_of,
                making: making.map(String::from),
                ..PrefixRecord::default()
            },
            ..State::default()
        };
        let plan = plan(&Inputs {
            manifest: &loaded.manifest,
            bundled: &loaded.bundled,
            system: &[],
            over: ruya_play_format::resolve::Override::PackageDefault,
            base_env: &base_env(),
            state: &state,
            prefix_exists,
            rom: None,
        })
        .unwrap();
        let got = plan.actions.into_iter().find_map(|a| match a {
            Action::Prefix { work, .. } => Some(work),
            _ => None,
        });
        let case = (making, backup_of, prefix_exists, epoch, to);
        assert_eq!(got, want, "{case:?}");
        let fresh = plan.command.env.contains_key("WINEARCH");
        assert_eq!(fresh, want.is_some(), "{case:?}: the prefix is made");
    }
}

/// The quickest way to a missing prefix with its saves in the backup: no cut, a failure.
#[test]
fn a_prefix_that_cannot_be_made_again_gets_its_saves_at_the_next_launch() {
    let mut os = to_rebuild();
    os.fail_write(PREFIX, std::io::ErrorKind::PermissionDenied);
    launch(&mut os, &[]).unwrap_err();
    assert_eq!(left(&os, PREFIX), Left::Gone);
    os.write_errors.clear();
    assert_recovers(os, PREFIX, 2, "the prefix could not be made");
}

#[test]
fn a_rebuild_cut_after_any_change_ends_at_the_next_launch_with_the_saves() {
    for (how, cut) in CUTS {
        let mut met = std::collections::BTreeSet::new();
        for (n, os) in every_cut(&to_rebuild(), cut) {
            let at = left(&os, PREFIX);
            met.insert(at);
            let why = format!("{how} after change {n}, {at:?}");
            if at != Left::Done {
                assert!(os.read(&older_backup()).is_some(), "{why}: older backup");
            }
            assert_recovers(os, PREFIX, 2, &why);
        }
        use Left::*;
        assert_eq!(
            met.into_iter().collect::<Vec<_>>(),
            [BackingUp, Removing, Gone, Making, Done],
            "{how}: every step was cut"
        );
    }
}

#[test]
fn a_second_cut_while_the_rebuild_is_ended_costs_no_save() {
    for at in [Left::Removing, Left::Gone, Left::Making] {
        let first = cut_at(&to_rebuild(), PREFIX, at);
        for (how, cut) in CUTS {
            let mut cuts = 0;
            for (n, os) in every_cut(&first, cut) {
                assert_recovers(
                    os,
                    PREFIX,
                    2,
                    &format!("{at:?}, then {how} after change {n}"),
                );
                cuts += 1;
            }
            assert!(cuts > 10, "{at:?}: only {cuts} cuts");
        }
    }
}

/// Another build of the package is installed between the cut and the next launch: the backup that
/// is recorded is still the one the saves come from.
#[test]
fn a_rebuild_cut_short_ends_with_the_package_that_is_there() {
    for epoch in [3, 1, 0] {
        let mut os = cut_at(&to_rebuild(), PREFIX, Left::Gone);
        update_to_epoch(&mut os, epoch);
        assert_recovers(os.clone(), PREFIX, epoch, &format!("epoch {epoch}"));
        launch(&mut os, &[]).unwrap();
        let backup = format!("{DATA}/.ruya-play/prefix-epoch-1-backup/{SAVE}");
        assert_eq!(os.read(&backup), Some(&b"level 7"[..]), "epoch {epoch}");
    }
}

#[test]
fn a_rebuild_cut_after_any_change_ends_without_a_template_and_under_proton_too() {
    let no_template = |epoch: u64| {
        let mut g = Game::wine();
        g.set("/run/prefix", json!({"arch": "win64", "epoch": epoch}));
        g
    };
    let proton = format!("{DATA}/proton/pfx");
    let runs: [(&str, FakeOs, Game, &str); 2] = [
        (
            "no template",
            no_template(1).install(),
            no_template(2),
            PREFIX,
        ),
        ("proton", proton_os(None), proton_game(2), &proton),
    ];
    for (what, mut os, update, prefix) in runs {
        launch(&mut os, &[]).unwrap();
        os.file(&format!("{prefix}/{SAVE}"), "level 7");
        os.file(&format!("{prefix}/{OLD}"), "1");
        let mut update = update;
        if what == "proton" {
            os.file(&format!("{prefix}/user.reg"), "the player's");
            declare_registry(&mut update);
        }
        update.install_into(&mut os);
        let first = if what == "proton" {
            "cmd.exe"
        } else {
            "DisableHidraw"
        };
        fills(&mut os, first, prefix);
        os.runs.clear();
        for (how, cut) in CUTS {
            for (n, os) in every_cut(&os, cut) {
                assert_recovers(os, prefix, 2, &format!("{what}, {how} after change {n}"));
            }
        }
    }
}

/// Without the flush nothing says that the copy is on disk, so the rebuild does not go on: the old
/// prefix stays until the backup is, and the backup is what counts until the new prefix is.
#[test]
fn a_flush_that_fails_leaves_the_rebuild_where_it_was() {
    use std::io::ErrorKind::{Other, StorageFull};
    for (kind, code) in [(Other, None), (StorageFull, Some(launch_codes::NO_SPACE))] {
        for (flush, at) in [(1, Left::BackingUp), (2, Left::Making)] {
            let mut os = to_rebuild();
            let before = os.clone();
            os.fail_sync(flush, kind);
            let why = format!("flush {flush}, {kind:?}");
            assert_eq!(
                launch(&mut os, &[]).unwrap_err().code,
                ["launch.epoch", "launch.prefix"][flush - 1],
                "{why}"
            );
            assert_eq!(left(&os, PREFIX), at, "{why}");
            assert_eq!(state(&os).launch_failed.as_deref(), code, "{why}");
            assert_nothing_started(&os, &why);
            if at == Left::BackingUp {
                let whole = before.below(PREFIX);
                assert_eq!(os.below(PREFIX), whole, "{why}: the prefix is untouched");
            }
            assert_recovers(os, PREFIX, 2, &why);
        }
    }
}

// ---- a new prefix that was not completed (RUY-2351) ----

/// A launch that makes a prefix.
struct Start {
    what: String,
    os: FakeOs,
    /// Where the prefix is.
    prefix: String,
    /// What the argv of the first program in it has.
    first: &'static str,
}

/// The package keeps its game's registry as a save: Proton itself makes that file too.
fn declare_registry(g: &mut Game) {
    let saves = g.manifest["data"]["saves"].as_array_mut().unwrap();
    saves.push(json!("prefix:user.reg"));
}

/// The first launch of a game: wine with a template (also with a file at a save's path) and
/// without, and Proton (with its registry as a save), at epoch 0 and 1; and a later one, after the
/// prefix of a recorded epoch was deleted, with an older backup beside it.
fn new_prefixes() -> Vec<Start> {
    let mut starts = Vec::new();
    for epoch in [0, 1] {
        let mut template = Game::wine();
        template.set("/run/prefix/epoch", json!(epoch));
        let mut plain = Game::wine();
        plain.set("/run/prefix", json!({"arch": "win64", "epoch": epoch}));
        let mut with_save = Game::wine();
        with_save.set("/run/prefix/epoch", json!(epoch));
        template_save(&mut with_save);
        let mut proton = proton_game(epoch);
        declare_registry(&mut proton);
        let mut with_save_proton = proton_game(epoch);
        template_save(&mut with_save_proton);
        let [mut proton, mut with_save_proton] = [proton, with_save_proton].map(|g| g.install());
        for os in [&mut proton, &mut with_save_proton] {
            add_system_runner(os, "P", "proton-ge", "proton", "GE-Proton10-9");
        }
        let wine = (PREFIX.to_string(), "DisableHidraw");
        let pfx = (format!("{DATA}/proton/pfx"), "cmd.exe");
        for (what, mut os, (prefix, first)) in [
            ("a template", template.install(), wine.clone()),
            ("a template with a save", with_save.install(), wine.clone()),
            ("no template", plain.install(), wine),
            ("proton", proton, pfx.clone()),
            ("proton, a template with a save", with_save_proton, pfx),
        ] {
            fills(&mut os, first, &prefix);
            starts.push(Start {
                what: format!("{what}, epoch {epoch}"),
                os,
                prefix,
                first,
            });
        }
    }
    let mut deleted = Game::wine();
    template_save(&mut deleted);
    let mut deleted = deleted.install();
    fills(&mut deleted, "DisableHidraw", PREFIX);
    launch(&mut deleted, &[]).unwrap();
    deleted.file(&older_backup(), "older");
    deleted.remove(PREFIX, "").unwrap();
    deleted.runs.clear();
    starts.push(Start {
        what: "a deleted prefix".into(),
        os: deleted,
        prefix: PREFIX.into(),
        first: "DisableHidraw",
    });
    starts
}

/// A launch that makes a prefix again for an update.
fn rebuilt() -> Start {
    Start {
        what: "a rebuild".into(),
        os: to_rebuild(),
        prefix: PREFIX.into(),
        first: "DisableHidraw",
    }
}

/// The next launch, from `os`, leaves the prefix and the status file that `start` leaves when
/// nothing goes wrong, and the one after it does nothing to them.
fn assert_whole(mut os: FakeOs, start: &Start, why: &str) {
    let prefix = |os: &FakeOs| -> Vec<(String, Node)> {
        let paths = os.below(&start.prefix).into_iter();
        paths.map(|p| (p.clone(), os.nodes[&p].clone())).collect()
    };
    let mut whole = start.os.clone();
    launch(&mut whole, &[]).unwrap();
    assert!(!prefix(&whole).is_empty(), "{why}: a prefix is made");

    launch(&mut os, &[]).unwrap_or_else(|e| panic!("{why}: {e}"));
    assert_eq!(prefix(&os), prefix(&whole), "{why}: the prefix");
    assert_eq!(state(&os), state(&whole), "{why}: the status file");
    let backup = |os: &FakeOs| os.read(&older_backup()).map(<[u8]>::to_vec);
    assert_eq!(backup(&os), backup(&whole), "{why}: an older backup");
    let flushed = os.syncs;
    os.runs.clear();
    launch(&mut os, &[]).unwrap();
    assert_eq!(prefix(&os), prefix(&whole), "{why}: at the next launch");
    assert!(os.runs.is_empty(), "{why}: {:?}", os.runs);
    assert_eq!(os.syncs, flushed, "{why}: a normal launch flushes nothing");
}

#[test]
fn a_new_prefix_cut_after_any_change_is_made_again_at_the_next_launch() {
    for start in new_prefixes() {
        for (how, cut) in CUTS {
            // Whether a cut met the prefix missing, there and not recorded, and recorded.
            let mut met = std::collections::BTreeSet::new();
            for (n, os) in every_cut(&start.os, cut) {
                let recorded = os
                    .read(STATE)
                    .and_then(State::parse)
                    .unwrap_or_default()
                    .prefix
                    .epoch;
                met.insert((os.nodes.contains_key(&start.prefix), recorded.is_some()));
                assert_whole(
                    os,
                    &start,
                    &format!("{}, {how} after change {n}", start.what),
                );
            }
            for at in [(false, false), (true, false), (true, true)] {
                assert!(met.contains(&at), "{}, {how}: no cut at {at:?}", start.what);
            }
        }
    }
}

/// The retry is cut too: what the first cut left still counts as nobody's save.
#[test]
fn a_new_prefix_cut_twice_is_made_again_all_the_same() {
    for start in new_prefixes() {
        for (how, cut) in CUTS {
            // The runner has made a part of the prefix, the last file cut off.
            let (n, first) = every_cut(&start.os, cut)
                .filter(|(_, os)| os.nodes.contains_key(&format!("{}/user.reg", start.prefix)))
                .find(|(_, os)| state(os).prefix.making.is_some())
                .expect("a cut there");
            for (m, os) in every_cut(&first, cut) {
                let why = format!("{}, {how} after change {n}, then {m}", start.what);
                assert_whole(os, &start, &why);
            }
        }
    }
}

/// The runner's server writes the registry when it ends: one that does not end in time is a first
/// program that did not finish.
#[test]
fn a_prefix_whose_server_does_not_end_is_not_recorded() {
    for start in new_prefixes().into_iter().chain([rebuilt()]) {
        let mut os = start.os.clone();
        os.server_took = Duration::from_secs(10 * 60);
        let e = launch(&mut os, &[]).unwrap_err();
        assert_eq!(e.code, "launch.setup_failed", "{}", start.what);
        assert!(e.message.ends_with("did not finish within 10 minutes."));
        assert_nothing_started(&os, &start.what);
        os.server_took = Duration::from_secs(9 * 60);
        assert_whole(os, &start, &start.what);
    }
}

/// The game may have damaged the status file after it was played: at epoch 0 too, the declared
/// saves of the prefix are kept.
#[test]
fn a_played_prefix_without_a_record_is_made_again_with_its_saves() {
    for damage in ["{not json", r#"{"format":1,"epoch":null}"#] {
        let mut os = played_once();
        update_to_epoch(&mut os, 0);
        fills(&mut os, "DisableHidraw", PREFIX);
        os.runs.clear();
        os.file(STATE, damage);
        assert_recovers(os, PREFIX, 0, damage);
    }
}

/// The record says that the prefix is on disk: without the flush there is none.
#[test]
fn a_new_prefix_that_cannot_be_flushed_is_not_recorded() {
    let start = &new_prefixes()[0];
    let mut os = start.os.clone();
    os.fail_sync(1, std::io::ErrorKind::StorageFull);
    let e = launch(&mut os, &[]).unwrap_err();
    assert_eq!(
        (e.code.as_str(), e.player_code),
        ("launch.prefix", Some(launch_codes::NO_SPACE))
    );
    assert_eq!(state(&os).prefix.epoch, None);
    assert_nothing_started(&os, "no flush");
    assert_whole(os, start, "after a flush that failed");
}

#[test]
fn an_epoch_rebuild_never_follows_a_planted_link() {
    let mut os = played_once();
    // Outside what the prefix holds: a secret the sandbox shows.
    os.file("/home/p/.ssh/id_ed25519", "secret");
    // A link inside a save folder, and a save folder that is itself a link.
    let save = format!("{PREFIX}/drive_c/users/steamuser/Documents/Hop");
    os.link(&format!("{save}/keys"), "/home/p/.ssh");
    let mut g = Game::wine();
    g.set(
        "/data/saves",
        json!([
            "prefix:drive_c/users/steamuser/Documents/Hop",
            "prefix:drive_c/users/steamuser/Saved Games/Hop",
            "prefix:drive_c/users/link/Hop"
        ]),
    )
    .set("/run/prefix/epoch", json!(2));
    g.install_into(&mut os);
    os.link(
        &format!("{PREFIX}/drive_c/users/steamuser/Saved Games/Hop"),
        "/home/p/.ssh",
    );
    os.link(&format!("{PREFIX}/drive_c/users/link"), "/home/p");
    let before = os.below("/home/p/.ssh");

    launch(&mut os, &[]).unwrap();

    // Links were copied as links, never followed: the secret is nowhere but where it was.
    let copies: Vec<_> = os
        .nodes
        .iter()
        .filter(|(k, n)| !k.starts_with("/home/p/.ssh") && **n == Node::File(b"secret".to_vec()))
        .collect();
    assert!(copies.is_empty(), "{copies:?}");
    assert_eq!(os.below("/home/p/.ssh"), before);
    assert_eq!(
        os.nodes.get(&format!("{save}/keys")),
        Some(&Node::Link("/home/p/.ssh".into()))
    );
    assert_eq!(os.read(&format!("{save}/slot1.sav")), Some(&b"level 7"[..]));
    // The save behind a linked folder is skipped with a log line.
    assert!(
        os.lines
            .borrow()
            .iter()
            .any(|l| l.contains("users/link/Hop") && l.contains("not followed")),
        "{:?}",
        os.lines.borrow()
    );
    assert_eq!(state(&os).prefix.epoch, Some(2));
}

#[test]
fn the_status_file_is_not_followed_when_it_is_a_link() {
    let mut os = Game::native().install();
    os.file("/srv/p/notes.txt", "mine");
    let planted = State {
        game_build: Some(9),
        ..State::default()
    };
    os.file("/srv/p/state.json", planted.to_bytes());
    os.link(&format!("{DATA}/.ruya-play"), "/srv/p");
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.code, "launch.state");
    // Not read through the link either: the launch stops there, it does not start from none.
    assert!(err.message.contains("not followed"), "{}", err.message);
    assert_eq!(os.read("/srv/p/notes.txt"), Some(&b"mine"[..]));
    assert_eq!(os.read("/srv/p/state.json"), Some(&planted.to_bytes()[..]));
    assert_eq!(
        os.below("/srv/p").len(),
        3,
        "nothing written behind the link"
    );
}

#[test]
fn a_status_file_that_cannot_be_checked_fails_the_launch() {
    let mut os = Game::native().install();
    os.fail_kind(
        &format!("{DATA}/.ruya-play/state.json"),
        std::io::ErrorKind::PermissionDenied,
    );
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.code, "launch.state");
    assert!(err.message.contains("cannot be checked"), "{}", err.message);
}

#[test]
fn a_status_file_that_cannot_be_read_fails_the_launch() {
    let mut os = Game::native().install();
    let path = format!("{DATA}/.ruya-play/state.json");
    os.file(&path, State::default().to_bytes());
    os.fail_open(&path, std::io::ErrorKind::PermissionDenied);
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.code, "launch.state");
    assert!(os.runs.is_empty(), "the game was not started over it");
}

#[test]
fn a_prefix_that_cannot_be_checked_fails_the_launch() {
    let mut os = Game::wine().install();
    os.fail_kind(PREFIX, std::io::ErrorKind::PermissionDenied);
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.code, "launch.prefix");
    assert!(err.message.contains("cannot be checked"), "{}", err.message);
    assert!(os.runs.is_empty(), "nothing was rebuilt over it");
}

#[test]
fn a_missing_status_file_and_prefix_are_absent_not_errors() {
    let mut os = Game::wine().install();
    launch(&mut os, &[]).unwrap();
    assert_eq!(state(&os).prefix.epoch, Some(1));
}

#[test]
fn a_template_deeper_than_the_cap_is_a_prefix_failure() {
    let mut g = Game::wine();
    let deep = vec!["d"; MAX_COPY_DEPTH + 1].join("/");
    g.files
        .push((format!("payload/prefix-template/{deep}/f"), b"x".to_vec()));
    let mut os = g.install();
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.code, "launch.prefix");
    assert!(err.message.contains("folders deep"), "{}", err.message);
}

#[test]
fn a_status_file_the_game_scribbled_counts_as_absent() {
    let mut os = Game::wine().install();
    os.file(&format!("{DATA}/.ruya-play/state.json"), "{not json");
    os.dir(PREFIX);
    launch(&mut os, &[]).unwrap();
    // A prefix without a record: rebuilt with saves kept, setup again.
    assert_eq!(state(&os).prefix.epoch, Some(1));
    assert!(os.lines.borrow().iter().any(|l| l.contains("status file")));
}

// ---- the system runner scan ----

#[test]
fn the_scan_skips_links_bad_files_and_missing_entries() {
    let mut os = FakeOs::new();
    add_system_runner(&mut os, "A-Wine10", "wine", "wine", "10.2");
    add_system_runner(&mut os, "B-Repeat", "wine", "wine", "10.2");
    // A link to a valid runner elsewhere: never followed.
    add_runner_at(&mut os, "/opt/Wine12", "wine", "wine", "12.0");
    os.link("/app/runners/C-Link", "/opt/Wine12");
    os.file(
        "/app/runners/D-Bad/runner.json",
        r#"{"format":1,"family":"Wine"}"#,
    );
    os.file(
        "/app/runners/E-NoEntry/runner.json",
        runner_json("wine", "wine", "11.0"),
    );
    os.dir("/app/runners/F-Empty");
    os.file("/app/runners/G-Future/runner.json", r#"{"format":2}"#);
    add_system_runner(&mut os, "H-Proton", "proton-ge", "proton", "GE-Proton10-9");
    os.link("/app/runners/H-Proton/proton", "/usr/bin/python3");
    add_system_runner(&mut os, "I-Hash", "wine", "wine", "9.0");
    os.file("/app/runners/I-Hash/.ruya-runner-hash", "f".repeat(64));
    add_system_runner(&mut os, "J-BadHash", "wine", "wine", "8.0");
    os.file("/app/runners/J-BadHash/.ruya-runner-hash", "nothex");
    let found = scan(&os);
    let names: Vec<_> = found.iter().map(|f| f.root.as_str()).collect();
    assert_eq!(
        names,
        [
            "/app/runners/A-Wine10",
            "/app/runners/I-Hash",
            "/app/runners/J-BadHash"
        ]
    );
    assert_eq!(found[1].hash, Some("f".repeat(64)));
    assert_eq!(found[2].hash, None);
    let log = os.lines.borrow().join("\n");
    for needle in [
        "B-Repeat",
        "C-Link",
        "D-Bad",
        "E-NoEntry",
        "F-Empty",
        "G-Future",
        "H-Proton",
        "J-BadHash",
    ] {
        assert!(log.contains(needle), "{needle} is logged:\n{log}");
    }
}

#[test]
fn the_scan_reads_at_most_32_folders() {
    let mut os = FakeOs::new();
    for i in 0..=MAX_RUNNER_DIRS {
        add_system_runner(
            &mut os,
            &format!("W{i:02}"),
            "wine",
            "wine",
            &format!("10.{i}"),
        );
    }
    os.file("/app/runners/a-file", "not a folder");
    let found = scan(&os);
    assert_eq!(found.len(), MAX_RUNNER_DIRS);
    assert_eq!(
        found.last().unwrap().root,
        format!("/app/runners/W{:02}", MAX_RUNNER_DIRS - 1)
    );
    assert!(os.lines.borrow().iter().any(|l| l.contains("W32")));
}

#[test]
fn no_runners_folder_is_no_system_runners() {
    let os = FakeOs::new();
    assert!(scan(&os).is_empty());
    assert!(os.lines.borrow().is_empty());
}

// ---- the package and the arguments ----

#[test]
fn a_damaged_package_is_one_sentence() {
    let mut os = Game::native().install();
    os.file("/app/play.json", r#"{"format": 1, "id": "x"}"#);
    let err = launch(&mut os, &[]).unwrap_err();
    assert!(err.message.contains("reinstall"), "{}", err.message);

    let mut os = Game::native().install();
    os.nodes.remove("/app/play.files");
    let err = launch(&mut os, &[]).unwrap_err();
    assert!(err.message.contains("play.files"), "{}", err.message);

    // A file the table does not list is refused, as at install.
    let mut g = Game::native();
    g.files.retain(|(p, _)| p != "payload/game");
    let mut os = g.install();
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.code, "run.command_missing");
}

#[test]
fn a_bundled_runner_json_is_read_at_launch() {
    let mut g = Game::wine();
    g.files.push((
        "components/wine/runner.json".into(),
        br#"{"format":1,"family":"wine-ge","kind":"wine","version":"8.26","arch":"x86_64","entry":{"wine":"bin/wine64","wineserver":"bin/wineserver"}}"#.to_vec(),
    ));
    g.files
        .push(("components/wine/bin/wine64".into(), b"elf".to_vec()));
    let mut os = g.install();
    // A newer system runner of another family never replaces it.
    add_system_runner(&mut os, "Wine11", "wine", "wine", "11.0");
    let cmd = launch(&mut os, &[]).unwrap();
    assert_eq!(cmd.argv[0], "/app/components/wine/bin/wine64");
    assert_eq!(state(&os).runner.unwrap().family, "wine-ge");
}

#[test]
fn runner_arg_is_what_parse_args_reads_back() {
    use ruya_play_format::resolve::Override;
    use ruya_play_launch::{parse_args, runner_arg};
    assert_eq!(runner_arg(Override::PackageDefault), None);
    for choice in [Override::Bundled, Override::System] {
        let arg = runner_arg(choice).expect("a flag");
        assert_eq!(parse_args(&[arg]).unwrap(), choice);
    }
    assert_eq!(
        runner_arg(Override::Bundled).as_deref(),
        Some("--runner=bundled")
    );
    assert_eq!(
        runner_arg(Override::System).as_deref(),
        Some("--runner=system")
    );
}

#[test]
fn the_runner_argument() {
    use ruya_play_format::resolve::Override;
    use ruya_play_launch::parse_args;
    let s = |v: &[&str]| v.iter().map(|a| a.to_string()).collect::<Vec<_>>();
    assert_eq!(parse_args(&s(&[])).unwrap(), Override::PackageDefault);
    assert_eq!(
        parse_args(&s(&["--runner=package"])).unwrap(),
        Override::PackageDefault
    );
    assert_eq!(
        parse_args(&s(&["--runner=bundled"])).unwrap(),
        Override::Bundled
    );
    assert_eq!(
        parse_args(&s(&["--runner=system"])).unwrap(),
        Override::System
    );
    for bad in [
        &["--runner=newest"][..],
        &["--runner"],
        &["-c", "sh"],
        &["--runner=system", "--runner=bundled"],
    ] {
        assert_eq!(
            parse_args(&s(bad)).unwrap_err().code,
            "launch.argument",
            "{bad:?}"
        );
    }
}

#[test]
fn the_system_override_reaches_the_resolver() {
    let mut os = Game::wine().install();
    add_system_runner(&mut os, "Wine9", "wine", "wine", "9.10");
    // newest: the bundled 9.20 beats 9.10.
    let cmd = launch(&mut os, &[]).unwrap();
    assert_eq!(cmd.argv[0], "/app/components/wine/bin/wine");
    let cmd = launch(&mut os, &["--runner=system"]).unwrap();
    assert_eq!(cmd.argv[0], "/app/runners/Wine9/bin/wine");
    assert_eq!(state(&os).runner.unwrap().source, "system");
}

#[test]
fn the_status_file_keeps_the_last_runner() {
    let mut os = Game::native().install();
    launch(&mut os, &[]).unwrap();
    assert_eq!(
        state(&os),
        State {
            folder: Some(NO_PREFIX.into()),
            runner: None,
            ..State::default()
        }
    );
}

// ----- the codes of a launch that failed (ADR-060 amendment 2, RUY-2074) ----------------------

/// A status file of a past launch, with a code and declared exits of its own.
fn past_run() -> State {
    State {
        launch_failed: Some(launch_codes::CANCELLED.into()),
        exit_ok: [3].into(),
        ..State::default()
    }
}

/// The launch over a past run's file fails and leaves `code`, and no declared exit codes.
fn leaves(mut os: FakeOs, args: &[&str], code: &str) -> State {
    os.file(STATE, past_run().to_bytes());
    launch(&mut os, args).unwrap_err();
    let after = state(&os);
    assert_eq!(after.launch_failed.as_deref(), Some(code));
    assert!(after.exit_ok.is_empty());
    after
}

#[test]
fn a_failed_setup_step_leaves_its_code() {
    let mut os = Game::wine().install();
    os.on_run("vc.exe", Exit::Code(1), Duration::from_secs(5));
    let after = leaves(os, &[], "launch.setup_failed");
    assert!(after.setup_failed.is_some(), "what the setup saved stays");
}

#[test]
fn a_runner_that_cannot_be_had_leaves_no_runner() {
    let mut g = Game::wine();
    g.set("/components/0/source", json!("system"));
    g.manifest["components"][0]
        .as_object_mut()
        .expect("a component")
        .remove("bundled");
    g.files.retain(|(p, _)| !p.starts_with("components/"));
    let err = launch(&mut g.install(), &[]).unwrap_err();
    assert!(err.code.starts_with("resolve."), "{}", err.code);
    leaves(g.install(), &[], "launch.no_runner");

    for code in ["launch.runner_missing", "launch.runner_kind"] {
        assert_eq!(
            Failure::new(code, "x").player_code,
            Some("launch.no_runner"),
            "{code}"
        );
    }
}

#[test]
fn a_damaged_package_leaves_its_code_whatever_is_wrong_with_it() {
    let mut os = Game::native().install();
    os.file("/app/play.json", r#"{"format": 1, "id": "x"}"#);
    leaves(os, &[], "launch.damaged");

    let mut os = Game::native().install();
    os.nodes.remove("/app/play.files");
    leaves(os, &[], "launch.damaged");

    let mut g = Game::native();
    g.files.retain(|(p, _)| p != "payload/game");
    leaves(g.install(), &[], "launch.damaged");
}

#[test]
fn a_full_disk_leaves_no_space() {
    use std::io::ErrorKind::StorageFull;
    // The prefix template cannot be copied.
    let mut os = Game::wine().install();
    os.fail_write(PREFIX, StorageFull);
    leaves(os, &[], "launch.no_space");

    // Best effort: no room for the status file either, so no code and the old file stays.
    let mut os = Game::native().install();
    let old = past_run().to_bytes();
    os.file(STATE, old.clone());
    os.fail_write(&format!("{DATA}/.ruya-play"), StorageFull);
    assert_eq!(launch(&mut os, &[]).unwrap_err().code, "launch.state");
    assert_eq!(os.read(STATE), Some(&old[..]), "not this run's file");
}

/// The failures the player can do nothing about leave no code, and no code of a past run is
/// carried into a file this launch writes.
#[test]
fn a_failure_without_a_code_leaves_none_of_a_past_run() {
    // Refused before the status file is read: it is not touched.
    let mut os = Game::native().install();
    let old = past_run().to_bytes();
    os.file(STATE, old.clone());
    launch(&mut os, &["--nope"]).unwrap_err();
    assert_eq!(os.read(STATE), Some(&old[..]));

    // A rebuild saves where it got to, then fails on a folder, and not because the disk is full.
    let mut os = played_once();
    let mut file = state(&os);
    file.launch_failed = Some(launch_codes::CANCELLED.into());
    os.file(STATE, file.to_bytes());
    update_to_epoch(&mut os, 2);
    os.fail_write(PREFIX, std::io::ErrorKind::PermissionDenied);
    let err = launch(&mut os, &[]).unwrap_err();
    assert_eq!(err.player_code, None, "{}", err.code);
    let after = state(&os);
    assert!(
        after.prefix.backup_of.is_some(),
        "the file is this launch's"
    );
    assert_eq!(after.launch_failed, None);
}

// ----- the declared exit codes (ADR-060 amendment 1, RUY-2022) -------------------------------

fn declares(mut g: Game, codes: serde_json::Value) -> Game {
    g.manifest["run"]["exit_codes"] = codes;
    g
}

#[test]
fn the_codes_a_game_declares_are_in_the_file_of_a_launch_that_starts_it() {
    let g = declares(Game::native(), json!({"3": "ok", "17": "ok"}));
    let mut os = g.install();
    launch(&mut os, &[]).unwrap();
    assert_eq!(state(&os).exit_ok, [3, 17].into());
    // An update that declares nothing: the last launch's codes are gone.
    Game::native().install_into(&mut os);
    launch(&mut os, &[]).unwrap();
    assert_eq!(state(&os).exit_ok, [].into());
}

/// A launch that stops at a setup step saves the failure, so its file is this run's: it must not
/// carry the codes of the launch before, nor this package's.
#[test]
fn a_launch_that_stops_before_the_game_leaves_no_declared_codes() {
    let mut g = declares(Game::wine(), json!({"1": "ok"}));
    g.set("/run/setup/0/once", json!(false));
    let mut os = g.install();
    launch(&mut os, &[]).unwrap();
    assert_eq!(state(&os).exit_ok, [1].into());
    os.on_run("vc.exe", Exit::Code(3), Duration::from_secs(5));
    launch(&mut os, &[]).unwrap_err();
    let after = state(&os);
    assert!(after.setup_failed.is_some(), "the file is this launch's");
    assert_eq!(after.exit_ok, [].into());
}

#[test]
fn a_panic_of_the_launcher_is_its_own_failure_status() {
    use ruya_play_format::limits::MAX_EXIT_CODE;
    let status = ruya_play_launch::launcher_status(|| panic!("a bug (this test's)"));
    assert_eq!(status, 125);
    assert!(status > MAX_EXIT_CODE, "no package can declare it");
}

/// The program itself, outside a game's sandbox: it cannot start anything, says so and ends 125.
#[test]
fn the_program_ends_its_own_failures_with_125() {
    let out = std::process::Command::new(env!("CARGO_BIN_EXE_ruya-play-launch"))
        .output()
        .expect("the launcher runs");
    assert_eq!(out.status.code(), Some(125));
    assert!(!out.stderr.is_empty(), "it says why");
}

/// Which games the launcher stays the parent of (RUY-2273): every kind with a prefix, no other; and
/// the name it knows their Wine server by, and their prefix, whose registry it flushes (RUY-2375).
#[test]
fn only_a_game_under_wine_or_proton_is_run_by_the_launcher() {
    let mut own_name = Game::wine();
    own_name
        .put("components/wine/runner.json", br#"{"format":1,"family":"wine-ge","kind":"wine","version":"9.20","arch":"x86_64","entry":{"wine":"bin/wine","wineserver":"bin/server"}}"#)
        .put("components/wine/bin/server", b"elf");
    let wine = |path| (Some(Server::new(Some(path))), Some(PREFIX.to_string()));
    for (mut os, windows) in [
        (Game::native().install(), (None, None)),
        (Game::wine().install(), wine("bin/wineserver")),
        (own_name.install(), wine("bin/server")),
        (
            proton_os(None),
            (Some(Server::new(None)), Some(format!("{DATA}/proton/pfx"))),
        ),
    ] {
        let game = ruya_play_launch::prepare(&mut os, &mut FakeDoor::new(), &[], &base_env());
        let wine = game.unwrap().windows;
        assert_eq!(wine.as_ref().map(|w| w.server.clone()), windows.0);
        assert_eq!(wine.map(|w| join(&w.data, &w.prefix)), windows.1);
    }
}

/// Wine's error lines, for the reason of a game that dies while it loads (RUY-2272).
#[test]
fn a_windows_game_writes_wines_errors_unless_its_package_says_otherwise() {
    let env_of = |mut os: FakeOs| (launch(&mut os, &[]).unwrap().env, os);
    let (env, os) = env_of(Game::wine().install());
    assert_eq!(env["WINEDEBUG"], "-all,err+all");
    assert!(
        !os.runs[0].env.contains_key("WINEDEBUG"),
        "a setup step runs as it did"
    );
    assert_eq!(env_of(proton_os(None)).0["WINEDEBUG"], "-all,err+all");
    assert!(!env_of(Game::native().install()).0.contains_key("WINEDEBUG"));
    // The package's own word wins; with PROTON_LOG Proton chooses the channels itself.
    let own = |env: serde_json::Value| Game::wine().set("/run/env", env).install();
    let (env, _) = env_of(own(json!({"WINEDEBUG": "+relay"})));
    assert_eq!(env["WINEDEBUG"], "+relay");
    let (env, _) = env_of(own(json!({"PROTON_LOG": "1"})));
    assert!(!env.contains_key("WINEDEBUG"));
}
