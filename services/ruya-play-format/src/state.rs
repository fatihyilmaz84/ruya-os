//! The launcher's status file `${data}/.ruya-play/state.json` (ADR-037, 05 §6.3) and the codes of a
//! launch that failed before its game ran (ADR-060): what the launcher (`ruya-play-launch`) did to
//! this profile's copy of the game, for its next run, for the shell's launch splash and for
//! ruya-session's app-run, which reads the code (RUY-1972) and the game's declared exit codes
//! (RUY-2022) when the run ended non-zero. One reader, here: the launcher and app-run both use it.
//!
//! ```json
//! {"format":1,"folder":"prefix","epoch":2,"backup_of":null,"making":null,
//!  "setup_done":["vcredist"],
//!  "other_folders":{"proton/pfx":{"epoch":1,"backup_of":null,"making":null,"setup_done":[]}},
//!  "setup_failed":null,"launch_failed":null,"exit_ok":[3],"game_build":7,
//!  "runner":{"component":"wine","family":"wine","version":"10.2","source":"system",
//!            "hash":"<64 hex>"}}
//! ```
//!
//! **One record per prefix folder (RUY-2375).** A package that changes its runner has a prefix in
//! each of `prefix/` and `proton/pfx`; what is known of one says nothing of the other
//! ([`PrefixRecord`]). The record of the folder the last launch used stands at the top of the file and
//! `folder` names it; the others are in `other_folders`. So the launcher of an older OS version, which
//! the console may go back to, still finds the record of the prefix in use where it looks for it. It
//! does not find a backup that still counts (`backup_of`), which has the name of its folder now: gone
//! back to exactly then, it makes a prefix without the saves, and they stay in the backup. A
//! file without `folder` is one of such a launcher: [`State::adopt`].
//!
//! The file lives in the game's own data, so the game can write it: it is read as untrusted input
//! (at most [`MAX_STATE_BYTES`], every field type-checked). A file that cannot be read as format 1
//! counts as absent ([`State::parse`] answers `None`), which is the safe direction for the
//! launcher: without an epoch a prefix that exists is rebuilt with its saves kept, and setup steps
//! run again. An absent `game_build` (a file of a launcher before RUY-1019) means "no
//! game tree": one is built, keeping what a tree there holds.

use crate::limits::{MAX_EXIT_CODE, MAX_EXIT_CODES};
use crate::runner::PREFIX_RELS;
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, BTreeSet};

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

/// The [`State::folder`] of a runner without a prefix: its record has only [`PrefixRecord::setup_done`].
pub const NO_PREFIX: &str = "";

/// What the launcher knows of one prefix folder, and of no other.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PrefixRecord {
    /// The `run.prefix.epoch` of the prefix, recorded once the prefix is complete and on disk
    /// (RUY-2351). None: there is no complete prefix, whatever is at its path; no program of the
    /// package has run in it, and it is made again. Epoch 0 is a complete prefix like any other.
    pub epoch: Option<u64>,
    /// Which copy of the `prefix:` saves counts. None: the prefix's. `Some(n)`, while an epoch
    /// rebuild is under way: the one in this folder's backup of epoch `n`, which is complete and on disk; no
    /// program of the package ran since, and the prefix, whether it is there or not, is made again
    /// from it. It decides before the presence of the prefix does (RUY-2350).
    pub backup_of: Option<u64>,
    /// The prefix below `${data}` (`prefix`, `proton/pfx`) that the launcher is making: written
    /// before its first change there, cleared with the record that it is complete. No program of the
    /// package ran in it since, so what is in it is the launcher's and the runner's, perhaps cut
    /// off, and no save (RUY-2351). None in a file that was lost or damaged: then saves may be there.
    pub making: Option<String>,
    /// The `once` setup steps done for this prefix (for a runner without one: in this profile).
    pub setup_done: Vec<String>,
}

/// The status file's content.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct State {
    /// The folder [`Self::prefix`] is the record of: one of [`PREFIX_RELS`] or [`NO_PREFIX`]. None:
    /// there was no file, or it is from before the records had names ([`Self::adopt`]).
    pub folder: Option<String>,
    /// The record of [`Self::folder`], the one this launch works on ([`Self::turn_to`]).
    pub prefix: PrefixRecord,
    /// The records of the other folders.
    pub others: BTreeMap<String, PrefixRecord>,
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

impl PrefixRecord {
    /// The launcher starts to make the prefix at `rel`: until [`Self::done`] there is no complete
    /// one, and nothing of the player's is in it.
    pub fn begun(&mut self, rel: &str) {
        self.epoch = None;
        self.making = Some(rel.to_string());
    }

    /// The prefix was made (again) for `epoch`, is complete and is on disk: it is the copy of the
    /// saves that counts, and no setup step ran in it yet.
    pub fn done(&mut self, epoch: u64) {
        *self = PrefixRecord {
            epoch: Some(epoch),
            ..PrefixRecord::default()
        };
    }

    /// The record in the object `o`; `None` when it is not one.
    fn parse(o: &Map<String, Value>) -> Option<PrefixRecord> {
        let setup_done = match o.get("setup_done") {
            None | Some(Value::Null) => Vec::new(),
            Some(Value::Array(a)) => a
                .iter()
                .map(|s| s.as_str().map(str::to_string))
                .collect::<Option<Vec<_>>>()?,
            Some(_) => return None,
        };
        Some(PrefixRecord {
            epoch: match o.get("epoch")? {
                Value::Null => None,
                epoch => Some(epoch.as_u64()?),
            },
            backup_of: o.get("backup_of").and_then(Value::as_u64),
            making: text(o.get("making")),
            setup_done,
        })
    }

    fn to_json(&self) -> Value {
        json!({"epoch": self.epoch, "backup_of": self.backup_of, "making": self.making,
               "setup_done": self.setup_done})
    }
}

/// Whether `name` is a folder a record can be of.
fn is_folder(name: &str) -> bool {
    name == NO_PREFIX || PREFIX_RELS.contains(&name)
}

impl State {
    /// Give the one record of a file without [`Self::folder`] its folder; nothing for any other
    /// file. `now` is the folder of this launch's runner, `there` the prefix folders that are on
    /// the disk, `epoch` the package's. Afterwards [`Self::prefix`] is that record.
    ///
    /// The old launcher kept one record for all folders. It is of the prefix that was being made;
    /// else of this launch's, unless only another one is there. **Every other prefix that is there
    /// counts as complete and is left alone**, as by the old launcher whose record had an epoch: it
    /// was most likely played in, and to make it again would cost the saves that no `data.saves`
    /// names. Its epoch is the shared one, or the package's when the record no longer has it (it was set to none for the
    /// prefix being made). Which setup steps ran in it is not known, so they run again.
    pub fn adopt(&mut self, now: &str, there: &[&str], epoch: u64) {
        if self.folder.is_some() {
            return;
        }
        let old = &self.prefix;
        let making = PREFIX_RELS
            .into_iter()
            .find(|rel| old.making.as_deref() == Some(rel));
        let made = old.epoch.or(making.map(|_| epoch));
        let pending = old.backup_of.is_some() && now != NO_PREFIX;
        let owner = match (making, there.first()) {
            (Some(making), _) => making,
            // A record that knows of no prefix is of none, whatever the game calls its folders.
            (None, Some(other)) if made.is_some() && !pending && !there.contains(&now) => other,
            _ => now,
        };
        self.others = there
            .iter()
            .filter(|rel| made.is_some() && **rel != owner)
            .map(|rel| {
                let left_alone = PrefixRecord {
                    epoch: made,
                    ..PrefixRecord::default()
                };
                (rel.to_string(), left_alone)
            })
            .collect();
        self.folder = Some(owner.to_string());
    }

    /// Make [`Self::prefix`] the record of `folder`: an empty one when there is none. The record it
    /// was is kept with the others.
    pub fn turn_to(&mut self, folder: &str) {
        let record = match &self.folder {
            Some(now) if now == folder => return,
            _ => self.others.remove(folder).unwrap_or_default(),
        };
        let before = std::mem::replace(&mut self.prefix, record);
        if let Some(name) = self.folder.replace(folder.to_string()) {
            if before != PrefixRecord::default() {
                self.others.insert(name, before);
            }
        }
    }

    /// Parse the file; `None` when it is not a format 1 status file.
    pub fn parse(bytes: &[u8]) -> Option<State> {
        let v: Value = serde_json::from_slice(bytes).ok()?;
        let o: &Map<String, Value> = v.as_object()?;
        if o.get("format").and_then(Value::as_u64) != Some(FORMAT) {
            return None;
        }
        let folder = text(o.get("folder")).filter(|name| is_folder(name));
        // A record that cannot be read is none, and so are all without the name of the first.
        let others = o.get("other_folders").and_then(Value::as_object);
        let others = others
            .filter(|_| folder.is_some())
            .into_iter()
            .flatten()
            .filter(|(name, _)| is_folder(name) && folder.as_ref() != Some(*name))
            .filter_map(|(name, r)| Some((name.clone(), PrefixRecord::parse(r.as_object()?)?)))
            .collect();
        Some(State {
            prefix: PrefixRecord::parse(o)?,
            folder,
            others,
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
        let others: Map<String, Value> = self
            .others
            .iter()
            .map(|(name, r)| (name.clone(), r.to_json()))
            .collect();
        let v = json!({
            "format": FORMAT,
            "folder": self.folder,
            "epoch": self.prefix.epoch,
            "backup_of": self.prefix.backup_of,
            "making": self.prefix.making,
            "setup_done": self.prefix.setup_done,
            "other_folders": others,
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
            folder: Some("proton/pfx".into()),
            prefix: PrefixRecord {
                epoch: Some(3),
                backup_of: Some(2),
                making: Some("proton/pfx".into()),
                setup_done: vec!["vcredist".into()],
            },
            others: [
                ("prefix".to_string(), complete(1)),
                (NO_PREFIX.to_string(), PrefixRecord::default()),
            ]
            .into(),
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
            State::parse(file.as_bytes()).map(|s| s.prefix.epoch)
        };
        assert_eq!(read("0"), Some(Some(0)));
        assert_eq!(read("null"), Some(None));
        assert_eq!(read("\"0\""), None, "not a file of the launcher");
    }

    #[test]
    fn a_new_prefix_has_nothing_done() {
        let mut r = PrefixRecord {
            epoch: Some(1),
            backup_of: Some(1),
            making: None,
            setup_done: vec!["vcredist".into()],
        };
        r.begun("prefix");
        assert_eq!((r.epoch, r.backup_of), (None, Some(1)));
        assert_eq!(r.making.as_deref(), Some("prefix"));
        r.done(2);
        assert_eq!(r, complete(2));
    }

    /// The record of a complete prefix that no setup step ran in.
    fn complete(epoch: u64) -> PrefixRecord {
        PrefixRecord {
            epoch: Some(epoch),
            ..PrefixRecord::default()
        }
    }

    #[test]
    fn each_folder_keeps_its_own_record() {
        let played = PrefixRecord {
            setup_done: vec!["vcredist".into()],
            ..complete(1)
        };
        let mut s = State {
            folder: Some("prefix".into()),
            prefix: played.clone(),
            ..State::default()
        };
        s.turn_to("prefix");
        assert_eq!(s.prefix, played);
        s.turn_to("proton/pfx");
        assert_eq!(s.prefix, PrefixRecord::default(), "nothing is known of it");
        s.prefix.begun("proton/pfx");
        let mut s = State::parse(&s.to_bytes()).expect("a status file");
        s.turn_to("prefix");
        assert_eq!(s.prefix, played);
        assert_eq!(s.others["proton/pfx"].making.as_deref(), Some("proton/pfx"));
        s.turn_to(NO_PREFIX);
        assert_eq!(s.prefix, PrefixRecord::default());
        assert_eq!(s.others.len(), 2);
    }

    /// The game can write the file: a record of no folder, a second one of the same folder and one
    /// that is no record are none, and the rest of the file stands. A name the launcher does not
    /// know makes the file one without names.
    #[test]
    fn a_foreign_record_is_none() {
        let read = |folder: &str, others: &str| {
            let file =
                format!(r#"{{"format":1,"epoch":2,"folder":{folder},"other_folders":{others}}}"#);
            let s = State::parse(file.as_bytes()).expect("a status file");
            assert_eq!(s.prefix.epoch, Some(2));
            (s.folder, s.others.into_keys().collect::<Vec<_>>())
        };
        let others = r#"{"prefix":{"epoch":1},"proton/pfx":{"epoch":1},"/etc":{"epoch":1}}"#;
        let wine = Some("prefix".to_string());
        assert_eq!(
            read("\"prefix\"", others),
            (wine.clone(), vec!["proton/pfx".to_string()])
        );
        for bad in ["null", "[]", r#"{"proton/pfx":3}"#, r#"{"proton/pfx":{}}"#] {
            assert_eq!(read("\"prefix\"", bad), (wine.clone(), vec![]), "{bad}");
        }
        for bad in ["null", "7", "\"../x\""] {
            assert_eq!(read(bad, others), (None, vec![]), "{bad}");
        }
    }

    /// The file of a launcher that kept one record for all folders: whose it is, and that every other
    /// prefix there is left alone.
    #[test]
    fn a_record_without_a_name_gets_its_folder() {
        const WINE: &str = "prefix";
        const PROTON: &str = "proton/pfx";
        // epoch, backup_of, making; this launch's folder, the folders there; the owner, the others.
        let e = Some(1);
        type Case<'a> = (
            (Option<u64>, Option<u64>, Option<&'a str>),
            (&'a str, &'a [&'a str]),
            (&'a str, &'a [(&'a str, u64)]),
        );
        let cases: [Case<'_>; 16] = [
            ((None, None, None), (WINE, &[]), (WINE, &[])),
            ((None, None, None), (WINE, &[WINE, PROTON]), (WINE, &[])),
            ((None, None, None), (NO_PREFIX, &[]), (NO_PREFIX, &[])),
            // A native game that calls a folder of its own `prefix`.
            ((None, None, None), (NO_PREFIX, &[WINE]), (NO_PREFIX, &[])),
            ((e, None, None), (WINE, &[WINE]), (WINE, &[])),
            ((e, None, None), (WINE, &[]), (WINE, &[])),
            // The runner was changed just now.
            ((e, None, None), (WINE, &[PROTON]), (PROTON, &[])),
            ((e, None, None), (NO_PREFIX, &[PROTON]), (PROTON, &[])),
            // It was changed before.
            (
                (e, None, None),
                (WINE, &[WINE, PROTON]),
                (WINE, &[(PROTON, 1)]),
            ),
            (
                (e, None, None),
                (PROTON, &[WINE, PROTON]),
                (PROTON, &[(WINE, 1)]),
            ),
            // One was being made: the other has the package's epoch.
            ((None, None, Some(WINE)), (WINE, &[WINE]), (WINE, &[])),
            ((None, None, Some(WINE)), (PROTON, &[WINE]), (WINE, &[])),
            (
                (None, None, Some(WINE)),
                (PROTON, &[WINE, PROTON]),
                (WINE, &[(PROTON, 5)]),
            ),
            (
                (None, e, Some(PROTON)),
                (WINE, &[WINE]),
                (PROTON, &[(WINE, 5)]),
            ),
            // A rebuild of a launcher that did not say of what.
            ((e, e, None), (PROTON, &[]), (PROTON, &[])),
            ((e, e, None), (PROTON, &[WINE]), (PROTON, &[(WINE, 1)])),
        ];
        for case in cases {
            let ((epoch, backup_of, making), (now, there), (owner, others)) = case;
            let record = PrefixRecord {
                epoch,
                backup_of,
                making: making.map(String::from),
                setup_done: vec!["vcredist".into()],
            };
            let mut s = State {
                prefix: record.clone(),
                ..State::default()
            };
            s.adopt(now, there, 5);
            assert_eq!(s.folder.as_deref(), Some(owner), "{case:?}");
            assert_eq!(s.prefix, record, "{case:?}: it is not changed");
            let want: BTreeMap<_, _> = others
                .iter()
                .map(|(name, epoch)| (name.to_string(), complete(*epoch)))
                .collect();
            assert_eq!(s.others, want, "{case:?}");
            // Only once.
            let named = s.clone();
            s.adopt(WINE, &[WINE, PROTON], 9);
            assert_eq!(s, named, "{case:?}");
        }
    }

    /// The game can write the file: an `exit_ok` with anything a package cannot declare (0, the
    /// launcher's own status, a signal's, a text) counts as none, and the rest of the file stands.
    #[test]
    fn exit_ok_takes_only_what_a_package_can_declare() {
        let read = |list: &str| {
            let file = format!(r#"{{"format":1,"epoch":2,"exit_ok":{list}}}"#);
            let state = State::parse(file.as_bytes()).expect("a status file");
            assert_eq!(state.prefix.epoch, Some(2), "{list}");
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
