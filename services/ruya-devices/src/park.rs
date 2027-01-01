//! Parking a paused profile's sound (T-466, ADR-074 point 4). A game the Ruya Hub froze (Session1
//! `Freeze`) stops feeding its stream, but while that is linked to the sound card PipeWire keeps the
//! card running on silence (on the Dell about 1.4 % of a core and +0.15 W at idle). While every
//! running app of a profile is frozen, the profile's lasting output plays into the permanent null
//! sink (`lasting::SILENCE`), so the card has nothing to play and WirePlumber suspends it; then it
//! follows the console's output again. The apps' own streams are never moved.
//!
//! `ruya-session` decides when (it knows what is frozen) and runs `ruya-devices --park-audio` in
//! `ruya-shell`'s manager, the only place that reaches the console's PipeWire (ADR-010). Every run
//! is a full reconcile of one profile from a `pw-dump`, so a late or repeated run is harmless.
//! Nothing is remembered between runs: parked is a target in the `default` metadata. That belongs to
//! WirePlumber, so its restart ends the parking until the next run.
//! Pure here; `apply` (Linux) runs the tools.

use std::collections::BTreeSet;

use ruya_ids::profile_of_user;

use crate::lasting::{is_parked, lasting_node, LASTING_OUTPUT, SILENCE, TARGET_KEY};
use crate::pipewire::objects_of;

/// What `ruya-session` asks for one profile user: its frozen apps and all its running ones.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Request {
    pub user: String,
    pub frozen: Vec<String>,
    pub running: Vec<String>,
}

/// What a run does to the profile's lasting output, a node id.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Step {
    Park(u64),
    /// Removes the target: the output follows the console's default again.
    Unpark(u64),
}

/// The list of `--frozen=a,b` (an empty value is an empty list).
fn list(arg: &str, name: &str) -> Result<Vec<String>, String> {
    let value = arg
        .strip_prefix(name)
        .ok_or_else(|| format!("expected {name}<ids>, got {arg:?}"))?;
    let ids: Vec<String> = value
        .split(',')
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect();
    match ids
        .iter()
        .find(|id| !ruya_flatpak::valid_session_app_id(id))
    {
        Some(bad) => Err(format!("not an application id: {bad:?}")),
        None => Ok(ids),
    }
}

/// The arguments after `--park-audio`: `<user> --frozen=<ids> --running=<ids>` (comma lists).
pub fn parse_args(args: &[String]) -> Result<Request, String> {
    let [user, frozen, running] = args else {
        return Err("usage: --park-audio ruya-<id> --frozen=<ids> --running=<ids>".to_owned());
    };
    if profile_of_user(user).is_none() {
        return Err(format!("not a profile user: {user:?}"));
    }
    Ok(Request {
        user: user.clone(),
        frozen: list(frozen, "--frozen=")?,
        running: list(running, "--running=")?,
    })
}

/// What to do so that `req.user`'s lasting output is parked exactly when it should be: while the
/// profile has running apps and all of them are frozen, so a game that plays is never silenced.
/// `pulse_pid` is the main process of `ruya-pulse@<user>.service` (0: not running, so there is
/// nothing to park). A server without its output is an error: the caller tries again.
pub fn plan(json: &str, pulse_pid: u64, req: &Request) -> Result<Option<Step>, String> {
    if pulse_pid == 0 {
        return Ok(None);
    }
    let objects = objects_of(json)?;
    let output = lasting_node(&objects, LASTING_OUTPUT, pulse_pid)
        .ok_or_else(|| format!("no {LASTING_OUTPUT} of pid {pulse_pid} in the graph"))?;
    let frozen: BTreeSet<&String> = req.frozen.iter().collect();
    let should = !req.running.is_empty() && req.running.iter().all(|a| frozen.contains(a));
    Ok(match (should, is_parked(&objects, output)) {
        (true, false) => Some(Step::Park(output)),
        (false, true) => Some(Step::Unpark(output)),
        _ => None,
    })
}

/// The arguments of `pw-metadata` for `step`. `--` ends the options.
pub fn arguments(step: Step) -> Vec<String> {
    let owned = |args: &[&str]| args.iter().map(|a| (*a).to_owned()).collect();
    match step {
        Step::Park(node) => owned(&[
            "-n",
            "default",
            "--",
            &node.to_string(),
            TARGET_KEY,
            SILENCE,
            "Spa:String",
        ]),
        Step::Unpark(node) => owned(&["-n", "default", "-d", "--", &node.to_string(), TARGET_KEY]),
    }
}

/// One line for the journal.
pub fn summary(user: &str, step: Option<Step>) -> String {
    let what = match step {
        Some(Step::Park(_)) => "parked",
        Some(Step::Unpark(_)) => "unparked",
        None => "nothing to do",
    };
    format!("ruya-devices: park-audio {user}: {what}")
}

/// Runs one reconcile (Linux): the pulse server's pid from `ruya-shell`'s own manager, `pw-dump`,
/// then the step. A failed step is an error (exit 1), so `ruya-session` tries again: an output left
/// on the null sink after a thaw would play unheard until the next Freeze.
#[cfg(target_os = "linux")]
pub fn apply(req: &Request) -> Result<String, String> {
    use crate::pipewire::run;
    let unit = format!("ruya-pulse@{}.service", req.user);
    let pid = run(
        "systemctl",
        &["--user", "show", "-p", "MainPID", "--value", &unit],
    )
    .ok()
    .and_then(|s| s.trim().parse::<u64>().ok())
    .unwrap_or(0);
    let step = plan(&run("pw-dump", &[])?, pid, req)?;
    if let Some(step) = step {
        let args = arguments(step);
        let args: Vec<&str> = args.iter().map(String::as_str).collect();
        run("pw-metadata", &args)?;
    }
    Ok(summary(&req.user, step))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lasting::testing::*;

    #[test]
    fn the_lists_take_session_app_ids_only() {
        assert_eq!(
            list("--frozen=org.a.B,org.c.D", "--frozen=").unwrap(),
            ["org.a.B", "org.c.D"]
        );
        // A bare name, a digit-first element and an id over the Session1 cap were accepted before.
        for bad in [
            "firefox",
            "org.1x.App",
            &format!("org.a.{}", "x".repeat(120)),
        ] {
            assert!(
                list(&format!("--frozen={bad}"), "--frozen=").is_err(),
                "{bad}"
            );
        }
    }

    const PULSE: u64 = 900;
    const GAME: &[&str] = &["org.x.Game"];

    fn s(v: &[&str]) -> Vec<String> {
        v.iter().map(|x| (*x).to_owned()).collect()
    }

    fn req(frozen: &[&str], running: &[&str]) -> Request {
        Request {
            user: "ruya-p1".to_owned(),
            frozen: s(frozen),
            running: s(running),
        }
    }

    /// p1's sound server (its output is 52) with an app's stream that calls itself the lasting
    /// output, and another profile's server (62), with these outputs parked.
    fn graph(parked: &[u64]) -> String {
        let mut parts = vec![app_stream(10, 50, LASTING_OUTPUT)];
        parts.extend(server(50, PULSE));
        parts.extend(server(60, 901));
        let entries: Vec<(u64, Option<&str>)> =
            parked.iter().map(|n| (*n, Some(SILENCE))).collect();
        parts.push(targets(&entries));
        dump(&parts)
    }

    #[test]
    fn a_profile_whose_only_game_is_frozen_has_its_lasting_output_parked_and_nothing_else() {
        let step = plan(&graph(&[]), PULSE, &req(GAME, GAME)).unwrap();
        assert_eq!(step, Some(Step::Park(52)));
        assert_eq!(
            arguments(step.unwrap()),
            s(&[
                "-n",
                "default",
                "--",
                "52",
                "target.object",
                "ruya-silence",
                "Spa:String"
            ])
        );
    }

    #[test]
    fn the_thaw_takes_the_target_away() {
        let step = plan(&graph(&[52]), PULSE, &req(&[], GAME)).unwrap();
        assert_eq!(step, Some(Step::Unpark(52)));
        assert_eq!(
            arguments(step.unwrap()),
            s(&["-n", "default", "-d", "--", "52", "target.object"])
        );
    }

    #[test]
    fn a_game_that_plays_is_never_silenced_by_a_frozen_one_of_the_same_profile() {
        let both = req(GAME, &["org.x.Game", "org.x.Other"]);
        assert_eq!(plan(&graph(&[]), PULSE, &both), Ok(None));
        // It started beside a frozen one: what was parked is heard again.
        assert_eq!(
            plan(&graph(&[52]), PULSE, &both),
            Ok(Some(Step::Unpark(52)))
        );
    }

    #[test]
    fn nothing_is_parked_without_a_frozen_app_or_a_sound_server() {
        for r in [req(&[], GAME), req(&[], &[])] {
            assert_eq!(plan(&graph(&[]), PULSE, &r), Ok(None));
        }
        assert_eq!(plan(&graph(&[]), 0, &req(GAME, GAME)), Ok(None));
    }

    #[test]
    fn a_reconcile_is_idempotent_and_leaves_the_other_profile() {
        assert_eq!(plan(&graph(&[52, 62]), PULSE, &req(GAME, GAME)), Ok(None));
        assert_eq!(plan(&graph(&[62]), PULSE, &req(&[], GAME)), Ok(None));
    }

    #[test]
    fn a_sound_server_without_its_output_is_an_error() {
        let parts = [client(50, PULSE), app_stream(10, 50, LASTING_OUTPUT)];
        for r in [req(GAME, GAME), req(&[], GAME)] {
            assert!(plan(&dump(&parts), PULSE, &r).is_err());
        }
    }

    #[test]
    fn the_arguments_are_checked() {
        let ok = parse_args(&s(&[
            "ruya-p1",
            "--frozen=org.x.Game",
            "--running=org.x.Game,org.y.B",
        ]))
        .unwrap();
        assert_eq!(ok.frozen, s(&["org.x.Game"]));
        assert_eq!(ok.running, s(&["org.x.Game", "org.y.B"]));
        let empty = parse_args(&s(&["ruya-p1", "--frozen=", "--running="])).unwrap();
        assert!(empty.frozen.is_empty() && empty.running.is_empty());
        for bad in [
            s(&["root", "--frozen=", "--running="]),
            s(&["ruya-", "--frozen=", "--running="]),
            s(&["ruya-p1", "--frozen=a;b", "--running="]),
            s(&["ruya-p1", "--running=", "--frozen="]),
            s(&["ruya-p1", "--frozen="]),
        ] {
            assert!(parse_args(&bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn the_summary_says_what_was_done() {
        for (step, what) in [
            (Some(Step::Park(1)), "parked"),
            (Some(Step::Unpark(1)), "unparked"),
            (None, "nothing to do"),
        ] {
            assert_eq!(
                summary("ruya-p1", step),
                format!("ruya-devices: park-audio ruya-p1: {what}")
            );
        }
    }
}
