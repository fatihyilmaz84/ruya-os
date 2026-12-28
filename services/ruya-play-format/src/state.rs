//! The launcher's status file `${data}/.ruya-play/state.json` (ADR-037, 05 §6.3) and the codes of a
//! launch that failed before its game ran (ADR-060): what the launcher (`ruya-play-launch`) did to
//! this profile's copy of the game, for its next run, for the shell's launch splash and for
//! ruya-session's app-run, which reads the code (RUY-1972) and the game's declared exit codes
//! (RUY-2022) when the run ended non-zero. One reader, here: the launcher and app-run both use it.
//!
//! ```json
//! {"format":1,"epoch":2,"backup_of":null,"setup_done":["vcredist"],
//!  "setup_failed":null,"launch_failed":null,"exit_ok":[3],"game_build":7,
//!  "runner":{"component":"wine","family":"wine","version":"10.2","source":"system",
//!            "hash":"<64 hex>"}}
//! ```
//!
//! The file lives in the game's own data, so the game can write it: it is read as untrusted input
//! (at most [`MAX_STATE_BYTES`], every field type-checked). A file that cannot be read as format 1
//! counts as absent ([`State::parse`] answers `None`), which is the safe direction for the
//! launcher: without an epoch a prefix that exists is rebuilt with its saves kept, and setup steps
//! run again. An absent `game_build` (a file of a launcher before RUY-1019) means "no
//! game tree": one is built, keeping what a tree there holds.

use crate::limits::{MAX_EXIT_CODE, MAX_EXIT_CODES};
use serde_json::{json, Map, Value};
use std::collections::BTreeSet;

/// Where the launcher keeps its files, below `${data}`.
pub const DIR: &str = ".ruya-play";
/// The status file, below `${data}`.
pub const FILE: &str = ".ruya-play/state.json";
/// The format the launcher writes and reads.
pub const FORMAT: u64 = 1;
/// The largest status file read.
pub const MAX_STATE_BYTES: u64 = 64 * 1024;

/// The exit status of every failure of the launcher's own (ADR-060 amendment 1): the game never
/// ran. No package can declare it: `run.exit_codes` ends at [`MAX_EXIT_CODE`], one below.
pub const EXIT_LAUNCHER_FAILED: u8 = 125;

/// The status file of the `.play` app `app_id` (`play.<id>`) below its profile's home: in the
/// app's Flatpak data, `.var/app/<app_id>/data/` + [`FILE`]. `None` for an id that is not a valid
/// `.play` app id.
pub fn file_in_home(app_id: &str) -> Option<String> {
    let is_play = app_id.len() > PLAY_PREFIX.len()
        && app_id.starts_with(PLAY_PREFIX)
        && ruya_flatpak::valid_app_id(app_id);
    is_play.then(|| format!(".var/app/{app_id}/data/{FILE}"))
}

/// The Flatpak id prefix of every `.play` app (05 §6.1).
const PLAY_PREFIX: &str = "play.";

/// Why a launch failed before its game ran, for the player (ADR-060, amendment 2): exit status
/// [`EXIT_LAUNCHER_FAILED`](super::EXIT_LAUNCHER_FAILED), one stderr sentence, and the code in the
/// status file's `launch_failed`. Frozen: Session1's `LaunchFailed` carries them and the shell
/// words each one; a code not in [`ALL`] is no code. The launcher's other failures leave none.
pub mod launch_codes {
    /// A first-time setup step did not finish.
    pub const SETUP_FAILED: &str = "launch.setup_failed";
    /// The console has no runner this game can use.
    pub const NO_RUNNER: &str = "launch.no_runner";
    /// The installed package cannot be read or does not hold together.
    pub const DAMAGED: &str = "launch.damaged";
    /// No room on the disk for the game's files (best effort: without room for the status file
    /// there is no code).
    pub const NO_SPACE: &str = "launch.no_space";
    /// No ROM was given: the player said no or cancelled, nothing matched, or the time ran out
    /// (the door does not say which).
    pub const CANCELLED: &str = "launch.rom_cancelled";
    /// The game's profile is not the one playing.
    pub const NOT_ALLOWED: &str = "launch.rom_not_allowed";
    /// The ROM was deleted, or its drive is not there.
    pub const UNAVAILABLE: &str = "launch.rom_unavailable";
    /// The door failed, was busy or refused for the rate, or answered against its contract.
    pub const FAILED: &str = "launch.rom_failed";
    /// No bus, no talk line to the door, or no door on the bus.
    pub const BUS: &str = "launch.rom_bus";
    /// What the door gave is not one of the package's dumps.
    pub const MISMATCH: &str = "launch.rom_mismatch";
    /// All of them.
    pub const ALL: [&str; 10] = [
        SETUP_FAILED,
        NO_RUNNER,
        DAMAGED,
        NO_SPACE,
        CANCELLED,
        NOT_ALLOWED,
        UNAVAILABLE,
        FAILED,
        BUS,
        MISMATCH,
    ];

    /// Is `code` one of [`ALL`]?
    pub fn known(code: &str) -> bool {
        ALL.contains(&code)
    }
}

/// The runner a launch used.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RunnerInUse {
    /// The component's id in `play.json`.
    pub component: String,
    /// The runner's family.
    pub family: String,
    /// Its version.
    pub version: String,
    /// `bundled` or `system`.
    pub source: String,
    /// The runner hash (05 §7.3) when known: a system runner's `.ruya-runner-hash`.
    pub hash: Option<String>,
}

/// The last setup step that failed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SetupFailure {
    /// The step's id.
    pub step: String,
    /// One sentence for the player.
    pub message: String,
}

/// The status file's content.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct State {
    /// The `run.prefix.epoch` of the prefix, recorded once the prefix is complete and on disk
    /// (RUY-2351). None: there is no complete prefix, whatever is at its path; no program of the
    /// package has run in it, and it is made again. Epoch 0 is a complete prefix like any other.
    pub epoch: Option<u64>,
    /// Which copy of the `prefix:` saves counts. None: the prefix's. `Some(n)`, while an epoch
    /// rebuild is under way: the one in `epoch-<n>-backup/`, which is complete and on disk; no
    /// program of the package ran since, and the prefix, whether it is there or not, is made again
    /// from it. It decides before the presence of the prefix does (RUY-2350).
    pub backup_of: Option<u64>,
    /// The prefix below `${data}` (`prefix`, `proton/pfx`) that the launcher is making: written
    /// before its first change there, cleared with the record that it is complete. No program of the
    /// package ran in it since, so what is in it is the launcher's and the runner's, perhaps cut
    /// off, and no save (RUY-2351). None in a file that was lost or damaged: then saves may be there.
    pub making: Option<String>,
    /// The `once` setup steps done for this prefix.
    pub setup_done: Vec<String>,
    /// The last setup step that failed, until a launch passes every step.
    pub setup_failed: Option<SetupFailure>,
    /// The code of the last launch that failed for a reason the player can act on
    /// ([`launch_codes`]); no later launch's file carries it over. Only the code: never a path, id,
    /// title or any other text of the package. As read, any string the file holds: a reader that
    /// acts on it checks it with [`launch_codes::known`].
    pub launch_failed: Option<String>,
    /// The exit statuses the game that was started last declares a normal end (`run.exit_codes`):
    /// written only in the launcher's last save before the game, so a file of a launch that
    /// stopped earlier has none.
    pub exit_ok: BTreeSet<u8>,
    /// The runner of the last launch.
    pub runner: Option<RunnerInUse>,
    /// The package `build` the game tree of `run.writable` was made from (ADR-040); none when
    /// there is no tree.
    pub game_build: Option<u64>,
}

fn text(v: Option<&Value>) -> Option<String> {
    v.and_then(Value::as_str).map(str::to_string)
}

fn runner_of(v: &Value) -> Option<RunnerInUse> {
    let o = v.as_object()?;
    Some(RunnerInUse {
        component: text(o.get("component"))?,
        family: text(o.get("family"))?,
        version: text(o.get("version"))?,
        source: text(o.get("source"))?,
        hash: text(o.get("hash")),
    })
}

fn code_of(v: &Value) -> Option<String> {
    text(v.as_object()?.get("code"))
}

/// `exit_ok` as read: every entry a status a package can declare, at most [`MAX_EXIT_CODES`] of
/// them; anything else counts as none declared.
fn exit_ok_of(v: &Value) -> Option<BTreeSet<u8>> {
    let list = v.as_array().filter(|a| a.len() <= MAX_EXIT_CODES)?;
    list.iter()
        .map(|c| {
            c.as_u64()
                .and_then(|c| u8::try_from(c).ok())
                .filter(|c| (1..=MAX_EXIT_CODE).contains(c))
        })
        .collect()
}

fn failure_of(v: &Value) -> Option<SetupFailure> {
    let o = v.as_object()?;
    Some(SetupFailure {
        step: text(o.get("step"))?,
        message: text(o.get("message"))?,
    })
}

impl State {
    /// The launcher starts to make the prefix at `rel`: until [`Self::prefix_done`] there is no
    /// complete one, and nothing of the player's is in it.
    pub fn prefix_begun(&mut self, rel: &str) {
        self.epoch = None;
        self.making = Some(rel.to_string());
    }

    /// The prefix was made (again) for `epoch`, is complete and is on disk: it is the copy of the
    /// saves that counts, and no setup step ran in it yet.
    pub fn prefix_done(&mut self, epoch: u64) {
        self.epoch = Some(epoch);
        self.backup_of = None;
        self.making = None;
        self.setup_done.clear();
    }

    /// Parse the file; `None` when it is not a format 1 status file.
    pub fn parse(bytes: &[u8]) -> Option<State> {
        let v: Value = serde_json::from_slice(bytes).ok()?;
        let o: &Map<String, Value> = v.as_object()?;
        if o.get("format").and_then(Value::as_u64) != Some(FORMAT) {
            return None;
        }
        let setup_done = match o.get("setup_done") {
            None | Some(Value::Null) => Vec::new(),
            Some(Value::Array(a)) => a
                .iter()
                .map(|s| s.as_str().map(str::to_string))
                .collect::<Option<Vec<_>>>()?,
            Some(_) => return None,
        };
        Some(State {
            epoch: match o.get("epoch")? {
                Value::Null => None,
                epoch => Some(epoch.as_u64()?),
            },
            backup_of: o.get("backup_of").and_then(Value::as_u64),
            making: text(o.get("making")),
            setup_done,
            setup_failed: o.get("setup_failed").and_then(failure_of),
            launch_failed: o.get("launch_failed").and_then(code_of),
            exit_ok: o.get("exit_ok").and_then(exit_ok_of).unwrap_or_default(),
            runner: o.get("runner").and_then(runner_of),
            game_build: o.get("game_build").and_then(Value::as_u64),
        })
    }

    /// The file's bytes (one JSON object and a newline).
    pub fn to_bytes(&self) -> Vec<u8> {
        let runner = self.runner.as_ref().map(|r| {
            json!({"component": r.component, "family": r.family, "version": r.version,
                   "source": r.source, "hash": r.hash})
        });
        let failed = self
            .setup_failed
            .as_ref()
            .map(|f| json!({"step": f.step, "message": f.message}));
        let v = json!({
            "format": FORMAT,
            "epoch": self.epoch,
            "backup_of": self.backup_of,
            "making": self.making,
            "setup_done": self.setup_done,
            "setup_failed": failed,
            "launch_failed": self.launch_failed.as_ref().map(|code| json!({"code": code})),
            "exit_ok": self.exit_ok,
            "runner": runner,
            "game_build": self.game_build,
        });
        let mut out = v.to_string().into_bytes();
        out.push(b'\n');
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn game_build_is_kept_and_an_old_file_has_none() {
        let s = State {
            game_build: Some(4),
            ..State::default()
        };
        assert_eq!(
            State::parse(&s.to_bytes()).map(|s| s.game_build),
            Some(Some(4))
        );
        // A status file of a launcher before RUY-1019: no tree.
        let old = br#"{"format":1,"epoch":1,"backup_of":null,"setup_done":[]}"#;
        assert_eq!(State::parse(old).map(|s| s.game_build), Some(None));
        // A value the game wrote that is no build counts as none (a rebuild that keeps data).
        let odd = br#"{"format":1,"epoch":1,"game_build":"7"}"#;
        assert_eq!(State::parse(odd).map(|s| s.game_build), Some(None));
    }

    #[test]
    fn round_trip() {
        let s = State {
            epoch: Some(3),
            backup_of: Some(2),
            making: Some("proton/pfx".into()),
            setup_done: vec!["vcredist".into()],
            setup_failed: Some(SetupFailure {
                step: "dx".into(),
                message: "It failed.".into(),
            }),
            launch_failed: Some(launch_codes::CANCELLED.into()),
            exit_ok: [3, MAX_EXIT_CODE].into(),
            runner: Some(RunnerInUse {
                component: "wine".into(),
                family: "wine".into(),
                version: "10.2".into(),
                source: "system".into(),
                hash: None,
            }),
            game_build: Some(9),
        };
        assert_eq!(State::parse(&s.to_bytes()), Some(s));
        assert_eq!(
            State::parse(&State::default().to_bytes()),
            Some(State::default())
        );
    }

    /// `null` is a file without a complete prefix, 0 an epoch like any other.
    #[test]
    fn no_epoch_is_not_epoch_0() {
        let read = |epoch: &str| {
            let file = format!(r#"{{"format":1,"epoch":{epoch}}}"#);
            State::parse(file.as_bytes()).map(|s| s.epoch)
        };
        assert_eq!(read("0"), Some(Some(0)));
        assert_eq!(read("null"), Some(None));
        assert_eq!(read("\"0\""), None, "not a file of the launcher");
    }

    #[test]
    fn a_new_prefix_has_nothing_done() {
        let mut s = State {
            epoch: Some(1),
            backup_of: Some(1),
            setup_done: vec!["vcredist".into()],
            game_build: Some(4),
            ..State::default()
        };
        s.prefix_begun("prefix");
        assert_eq!((s.epoch, s.backup_of), (None, Some(1)));
        assert_eq!(s.making.as_deref(), Some("prefix"));
        s.prefix_done(2);
        let want = State {
            epoch: Some(2),
            game_build: Some(4),
            ..State::default()
        };
        assert_eq!(s, want);
    }

    /// The game can write the file: an `exit_ok` with anything a package cannot declare (0, the
    /// launcher's own status, a signal's, a text) counts as none, and the rest of the file stands.
    #[test]
    fn exit_ok_takes_only_what_a_package_can_declare() {
        let read = |list: &str| {
            let file = format!(r#"{{"format":1,"epoch":2,"exit_ok":{list}}}"#);
            let state = State::parse(file.as_bytes()).expect("a status file");
            assert_eq!(state.epoch, Some(2), "{list}");
            state.exit_ok.into_iter().collect::<Vec<_>>()
        };
        assert_eq!(read("[1,124]"), [1, MAX_EXIT_CODE]);
        assert_eq!(EXIT_LAUNCHER_FAILED, MAX_EXIT_CODE + 1);
        let many = format!("{:?}", (1..=17).collect::<Vec<u8>>());
        for bad in [
            "null",
            "3",
            "{}",
            "[3,0]",
            "[3,125]",
            "[3,126]",
            "[3,139]",
            "[3,256]",
            "[3,259]",
            "[3,-1]",
            "[3,\"4\"]",
            "[3,1.5]",
            &many,
        ] {
            assert_eq!(read(bad), Vec::<u8>::new(), "{bad}");
        }
        // A status file from before RUY-2022.
        let old = br#"{"format":1,"epoch":1}"#;
        assert_eq!(State::parse(old).map(|s| s.exit_ok), Some(BTreeSet::new()));
    }

    #[test]
    fn a_foreign_file_is_none() {
        for bad in [
            &b"not json"[..],
            br#"[]"#,
            br#"{"format":2,"epoch":1}"#,
            br#"{"format":1}"#,
            br#"{"format":1,"epoch":-1}"#,
            br#"{"format":1,"epoch":1,"setup_done":[1]}"#,
            br#"{"format":1,"epoch":1,"setup_done":"x"}"#,
        ] {
            assert_eq!(State::parse(bad), None, "{}", String::from_utf8_lossy(bad));
        }
    }

    #[test]
    fn the_file_in_a_home_is_a_play_apps_only() {
        assert_eq!(
            file_in_home("play.com.example.hop").as_deref(),
            Some(".var/app/play.com.example.hop/data/.ruya-play/state.json")
        );
        for other in [
            "",
            "play.",
            "play",
            "org.ruyaos.Racer",
            "com.valvesoftware.Steam",
            "play.x/../y",
            "play.a b",
        ] {
            assert_eq!(file_in_home(other), None, "{other:?}");
        }
    }

    /// The codes are frozen (Session1's LaunchFailed, ADR-060): the list is exactly these ten, and
    /// nothing else is one.
    #[test]
    fn the_launch_codes_are_the_closed_list() {
        assert_eq!(
            launch_codes::ALL,
            [
                "launch.setup_failed",
                "launch.no_runner",
                "launch.damaged",
                "launch.no_space",
                "launch.rom_cancelled",
                "launch.rom_not_allowed",
                "launch.rom_unavailable",
                "launch.rom_failed",
                "launch.rom_bus",
                "launch.rom_mismatch",
            ]
        );
        for code in launch_codes::ALL {
            assert!(launch_codes::known(code), "{code}");
        }
        for other in [
            "",
            "launch.rom",
            "launch.rom_cancelled ",
            "LAUNCH.ROM_CANCELLED",
            "launch.runner_missing",
            "resolve.no_system_runner",
            "launch.state",
        ] {
            assert!(!launch_codes::known(other), "{other:?}");
        }
    }
}
