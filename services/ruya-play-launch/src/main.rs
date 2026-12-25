//! `ruya-play-launch [--runner=package|bundled|system]`: prepare the game and start it (ADR-037).
//! A failure is one sentence on stderr and exit status 125 (`EXIT_LAUNCHER_FAILED`, ADR-060).

use std::process::ExitCode;

fn main() -> ExitCode {
    ExitCode::from(ruya_play_launch::launcher_status(launch))
}

/// Prepare the game and start it: the exit status of a game under Wine or Proton, which is run here;
/// any other replaces this process. None when that failed, the reason said on stderr.
#[cfg(target_os = "linux")]
fn launch() -> Option<u8> {
    use ruya_play_launch::linux::{exec, LinuxDoor, LinuxOs};
    use ruya_play_launch::os::LaunchOs;
    use ruya_play_launch::supervise::Supervisor;
    use std::collections::BTreeMap;

    let mut os = LinuxOs;
    let args: Vec<String> = match std::env::args_os()
        .skip(1)
        .map(|a| a.into_string())
        .collect()
    {
        Ok(a) => a,
        Err(_) => {
            os.log("The launcher was started with an argument it does not know.");
            return None;
        }
    };
    let mut base_env = BTreeMap::new();
    for (k, v) in std::env::vars_os() {
        match (k.into_string(), v.into_string()) {
            (Ok(k), Ok(v)) => {
                base_env.insert(k, v);
            }
            (Ok(k), Err(_)) => os.log(&format!("{k} is not UTF-8 text; the game does not get it")),
            _ => os.log("a variable whose name is not UTF-8 text is left out"),
        }
    }
    // Holds the fds of the player's ROM (when the game needs it) until the game has started.
    let mut door = LinuxDoor::new();
    match ruya_play_launch::prepare(&mut os, &mut door, &args, &base_env) {
        Ok(game) => {
            let started = match &game.windows {
                Some(server) => Supervisor::new().and_then(|s| s.run(&os, &game, server)),
                None => Err(exec(&game.command)),
            };
            started
                .inspect_err(|e| os.log(&format!("The game could not be started ({e}).")))
                .ok()
        }
        Err(f) => {
            os.log(&format!("{} [{}]", f.message, f.code));
            None
        }
    }
}

#[cfg(not(target_os = "linux"))]
fn launch() -> Option<u8> {
    eprintln!("ruya-play-launch: the launcher runs inside a game's sandbox on RuyaOS (Linux).");
    None
}
