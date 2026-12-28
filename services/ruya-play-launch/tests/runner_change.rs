//! A package that changes its runner, by an update or by an older build put back (RUY-2375): `prefix/`
//! (wine) and `proton/pfx` each have a record and a backup of their own, so nothing that happens to
//! one, a cut at any moment included, touches the other or is taken for its state. And the status
//! file of a launcher that kept one record for both.

mod common;

use common::*;
use ruya_play_launch::fake::{FakeOs, Node, MADE};
use ruya_play_launch::os::{Exit, LaunchOs};
use ruya_play_launch::windows::{flush_registry, Server, Wine};
use serde_json::json;
use std::collections::BTreeMap;

/// One of the two kinds of runner with a prefix.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    Wine,
    Proton,
}
use Kind::{Proton, Wine as PlainWine};

const BOTH_WAYS: [(Kind, Kind); 2] = [(PlainWine, Proton), (Proton, PlainWine)];

impl Kind {
    /// The prefix below `${data}`.
    fn rel(self) -> &'static str {
        match self {
            PlainWine => "prefix",
            Proton => "proton/pfx",
        }
    }

    fn at(self, file: &str) -> String {
        format!("{DATA}/{}/{file}", self.rel())
    }

    /// This prefix's backup of epoch `n`.
    fn backup(self, n: u64) -> String {
        let name = match self {
            PlainWine => "prefix",
            Proton => "proton",
        };
        format!("{DATA}/.ruya-play/{name}-epoch-{n}-backup")
    }

    /// What the argv of the first program in a new prefix has.
    fn first(self) -> &'static str {
        match self {
            PlainWine => "DisableHidraw",
            Proton => "cmd.exe",
        }
    }

    /// Install `build` of the game on this runner, at `epoch`.
    fn install(self, os: &mut FakeOs, build: u64, epoch: u64) {
        let mut g = match self {
            PlainWine => Game::wine(),
            Proton => proton_game(epoch),
        };
        g.set("/run/prefix/epoch", json!(epoch))
            .set("/build", json!(build));
        g.install_into(os);
        fills(os, self.first(), &format!("{DATA}/{}", self.rel()));
        os.runs.clear();
    }

    /// The player plays: a save the package declares, one it does not, and the registry.
    fn play(self, os: &mut FakeOs) {
        os.file(&self.at(SAVE), format!("{self:?} level 7"));
        os.file(&self.at("drive_c/hop.ini"), format!("{self:?} undeclared"));
        os.file(&self.at("user.reg"), format!("{self:?} registry"));
    }

    fn tree(self, os: &FakeOs) -> BTreeMap<String, Node> {
        let paths = os.below(&format!("{DATA}/{}", self.rel())).into_iter();
        paths.map(|p| (p.clone(), os.nodes[&p].clone())).collect()
    }

    fn save(self, os: &FakeOs) -> Option<String> {
        os.read(&self.at(SAVE))
            .map(|b| String::from_utf8_lossy(b).into_owned())
    }

    /// The next launch of this kind makes nothing and sets nothing up, and the prefix stays as it is.
    fn assert_left_alone(self, os: &mut FakeOs, why: &str) {
        let before = self.tree(os);
        os.runs.clear();
        launch(os, &[]).unwrap_or_else(|e| panic!("{why}: {e}"));
        assert!(os.runs.is_empty(), "{why}: {:?}", os.runs);
        assert_eq!(self.tree(os), before, "{why}: {self:?}'s prefix");
    }

    /// The next launch of this kind leaves a whole prefix with `save`, set up.
    fn assert_whole(self, os: &mut FakeOs, save: Option<&str>, why: &str) {
        launch(os, &[]).unwrap_or_else(|e| panic!("{why}: {e}"));
        for f in ["system.reg", "drive_c/windows/a.dll", "drive_c/b"] {
            assert_eq!(os.read(&self.at(f)), Some(MADE), "{why}: {self:?}'s {f}");
        }
        assert_eq!(self.save(os).as_deref(), save, "{why}: {self:?}'s save");
        let s = state(os);
        assert_eq!(s.folder.as_deref(), Some(self.rel()), "{why}");
        assert_eq!(s.prefix.setup_done, ["vcredist"], "{why}");
        assert_eq!((s.prefix.backup_of, s.prefix.making), (None, None), "{why}");
        self.assert_left_alone(os, &format!("{why}, the launch after it"));
    }
}

/// A console with a GE-Proton where build 1 of the game was played on `kind`.
fn played_on(kind: Kind) -> FakeOs {
    let mut os = FakeOs::new();
    os.dir(DATA);
    add_system_runner(&mut os, "P", "proton-ge", "proton", "GE-Proton10-9");
    kind.install(&mut os, 1, 1);
    launch(&mut os, &[]).unwrap();
    kind.play(&mut os);
    os
}

/// The same, then build 2 was played on `other`.
fn played_on_both(kind: Kind, other: Kind) -> FakeOs {
    let mut os = played_on(kind);
    other.install(&mut os, 2, 1);
    launch(&mut os, &[]).unwrap();
    other.play(&mut os);
    os
}

/// The first launch on the other runner is cut anywhere, then the older build is put back, then the
/// newer one again.
#[test]
fn a_new_prefix_cut_after_a_change_of_the_runner_is_never_the_played_one() {
    for (played, new) in BOTH_WAYS {
        let mut os = played_on(played);
        new.install(&mut os, 2, 1);
        let before = played.tree(&os);
        for (how, cut) in CUTS {
            // Whether a cut met the new prefix there and not recorded, and recorded.
            let mut met = std::collections::BTreeSet::new();
            for (n, mut os) in every_cut(&os, cut) {
                let why = format!("{played:?} to {new:?}, {how} after change {n}");
                let there = os.nodes.contains_key(&format!("{DATA}/{}", new.rel()));
                met.insert((there, state(&os).prefix.epoch.is_some()));
                assert_eq!(played.tree(&os), before, "{why}");
                played.install(&mut os, 1, 1);
                played.assert_left_alone(&mut os, &format!("{why}, back"));
                new.install(&mut os, 2, 1);
                new.assert_whole(&mut os, None, &format!("{why}, back and forth"));
                assert_eq!(played.tree(&os), before, "{why}, at the end");
            }
            assert!(met.contains(&(true, false)), "{how}: never half made");
            assert!(met.contains(&(true, true)), "{how}: never recorded");
        }
    }
}

/// Both prefixes were played in. The rebuild of one for a higher epoch is cut anywhere, then the
/// package is on the other runner, then on the first again.
#[test]
fn a_rebuild_cut_before_a_change_of_the_runner_costs_neither_a_save() {
    for (rebuilt, other) in BOTH_WAYS {
        let mut os = played_on_both(other, rebuilt);
        rebuilt.install(&mut os, 3, 2);
        let before = other.tree(&os);
        for (how, cut) in CUTS {
            // The rebuild was cut before its backup counted, after, and after its record.
            let mut met = std::collections::BTreeSet::new();
            for (n, mut os) in every_cut(&os, cut) {
                let why = format!("{rebuilt:?}'s rebuild, {how} after change {n}");
                let s = state(&os).prefix;
                met.insert((s.epoch, s.backup_of));
                other.install(&mut os, 4, 1);
                other.assert_left_alone(&mut os, &format!("{why}, the other"));
                rebuilt.install(&mut os, 5, 2);
                let save = format!("{rebuilt:?} level 7");
                rebuilt.assert_whole(&mut os, Some(&save), &format!("{why}, and back"));
                assert_eq!(other.tree(&os), before, "{why}, at the end");
            }
            let every = [(None, Some(1)), (Some(1), None), (Some(2), None)];
            assert_eq!(met.into_iter().collect::<Vec<_>>(), every, "{how}");
        }
    }
}

/// Both are rebuilt from the same epoch: each has its own backup, and the one of the other stays.
#[test]
fn each_prefix_keeps_its_own_backup() {
    for (one, other) in BOTH_WAYS {
        let mut os = played_on_both(one, other);
        for (build, kind) in [(3, one), (4, other)] {
            kind.install(&mut os, build, 2);
            launch(&mut os, &[]).unwrap();
        }
        for kind in [one, other] {
            let backup = format!("{}/{SAVE}", kind.backup(1));
            let want = format!("{kind:?} level 7");
            assert_eq!(os.read(&backup), Some(want.as_bytes()), "{kind:?}");
            assert_eq!(kind.save(&os), Some(want));
        }
    }
}

/// A step that ran in one prefix did not run in the other, nor for a runner without one.
#[test]
fn the_setup_steps_are_those_of_the_folder() {
    let mut os = played_on(PlainWine);
    Proton.install(&mut os, 2, 1);
    launch(&mut os, &[]).unwrap();
    let ran = |os: &FakeOs| os.runs.iter().any(|c| c.argv.join(" ").contains("vc.exe"));
    assert!(ran(&os), "in the new prefix too");
    let mut native = Game::native();
    native.set("/build", json!(3));
    native.manifest["run"]["setup"] =
        json!([{"id": "vcredist", "command": ["${payload}/game"], "once": true}]);
    native.install_into(&mut os);
    for runs in [1, 0] {
        os.runs.clear();
        launch(&mut os, &[]).unwrap();
        assert_eq!(os.runs.len(), runs, "once in the profile");
    }
    for (build, kind) in [(4, PlainWine), (5, Proton)] {
        kind.install(&mut os, build, 1);
        kind.assert_left_alone(&mut os, "after the native build");
    }
}

// ---- the status file of a launcher before RUY-2375 ----

/// The file as image 0.0.137 writes it.
fn old_file(epoch: &str, backup_of: &str, making: &str) -> String {
    format!(
        r#"{{"backup_of":{backup_of},"epoch":{epoch},"exit_ok":[],"format":1,"game_build":null,"launch_failed":null,"making":{making},"runner":{{"component":"wine","family":"wine","hash":null,"source":"bundled","version":"9.20"}},"setup_done":["vcredist"],"setup_failed":null}}"#
    ) + "\n"
}

/// The owner's games: played with the old launcher, on one runner or on both. Nothing is made
/// again, now or when the runner changes back, so also a save that no package declares stays.
#[test]
fn an_old_file_costs_nobody_a_prefix() {
    for (one, now) in BOTH_WAYS {
        let mut os = played_on(one);
        os.file(STATE, old_file("1", "null", "null"));
        os.runs.clear();
        one.assert_left_alone(&mut os, &format!("only {one:?}"));

        // The runner changes with the first launch of the new launcher.
        let mut os = played_on(one);
        os.file(STATE, old_file("1", "null", "null"));
        let before = one.tree(&os);
        now.install(&mut os, 2, 1);
        now.assert_whole(&mut os, None, &format!("{one:?} to {now:?}"));
        assert_eq!(one.tree(&os), before);
        one.install(&mut os, 1, 1);
        one.assert_left_alone(&mut os, "and back");

        // It changed before that.
        let mut os = played_on_both(one, now);
        os.file(STATE, old_file("1", "null", "null"));
        now.assert_left_alone(&mut os, &format!("both, {now:?}"));
        assert_other_is_kept(&mut os, one, "both");
    }
}

/// Back on `kind`, whose steps the old file does not tell: they run again, in the prefix that is
/// there.
fn assert_other_is_kept(os: &mut FakeOs, kind: Kind, why: &str) {
    let before = kind.tree(os);
    kind.install(os, 9, 1);
    launch(os, &[]).unwrap();
    let ran: Vec<String> = os.runs.iter().map(|c| c.argv.join(" ")).collect();
    assert!(
        !ran.iter().any(|r| r.contains(kind.first())),
        "{why}: {ran:?}"
    );
    assert!(ran.iter().any(|r| r.contains("vc.exe")), "{why}: {ran:?}");
    assert_eq!(kind.tree(os), before, "{why}: {kind:?}'s prefix");
    kind.assert_left_alone(os, why);
}

/// The old launcher was cut while it made one prefix (again), beside the other, whose epoch was gone
/// from the file then. Both ways on: the other runner first, and the same one. The launch that names
/// the records is cut everywhere too.
#[test]
fn an_old_file_of_a_cut_rebuild_costs_neither_prefix_a_save() {
    for (cut_one, other) in BOTH_WAYS {
        for pending in [true, false] {
            let mut os = played_on_both(cut_one, other);
            let making = format!("\"{}\"", cut_one.rel());
            let backup_of = if pending { "1" } else { "null" };
            os.file(STATE, old_file("null", backup_of, &making));
            // The prefix is half made; its save is in the backup, which has no name yet.
            os.remove(DATA, cut_one.rel()).unwrap();
            os.file(&cut_one.at("drive_c/half"), "");
            let save = format!("{cut_one:?} level 7");
            if pending {
                let set = format!("{DATA}/.ruya-play/epoch-1-backup/{SAVE}");
                os.file(&set, save.clone());
            }
            let save = pending.then_some(save.as_str());
            let before = other.tree(&os);

            for first in [other, cut_one] {
                let mut os = os.clone();
                first.install(&mut os, 5, 1);
                let uncut = std::iter::once((usize::MAX, os.clone()));
                for (how, cut) in CUTS {
                    for (n, mut os) in every_cut(&os, cut).chain(uncut.clone()) {
                        let why = format!("{cut_one:?} cut, {first:?} first, {how} after {n}");
                        first.install(&mut os, 5, 1);
                        launch(&mut os, &[]).unwrap();
                        assert_eq!(other.tree(&os), before, "{why}");
                        cut_one.install(&mut os, 6, 1);
                        cut_one.assert_whole(&mut os, save, &why);
                        assert!(!os.nodes.contains_key(&cut_one.at("drive_c/half")), "{why}");
                        other.install(&mut os, 7, 1);
                        launch(&mut os, &[]).unwrap();
                        assert_eq!(other.tree(&os), before, "{why}, at the end");
                    }
                }
            }
        }
    }
}

/// An OS that goes back one version has the old launcher: it finds the record of the prefix in use
/// where it was.
#[test]
fn an_older_launcher_finds_the_record_of_the_prefix_in_use() {
    for (one, now) in BOTH_WAYS {
        let mut os = played_on_both(one, now);
        now.assert_left_alone(&mut os, "a launch more");
        let file: serde_json::Value = serde_json::from_slice(os.read(STATE).unwrap()).unwrap();
        assert_eq!(file["format"], 1);
        assert_eq!(file["epoch"], 1);
        assert_eq!(file["backup_of"], json!(null));
        assert_eq!(file["making"], json!(null));
        assert_eq!(file["setup_done"], json!(["vcredist"]));
    }
}

/// The game has something of its own where another runner's prefix would be: a file or a link on the
/// way, or at the end. It is no prefix, and the launch goes on. An error of the disk is still one.
#[test]
fn what_a_game_calls_like_the_other_prefix_is_none() {
    let own: [fn(&mut FakeOs, &str); 2] = [
        |os, path| {
            os.file(path, "the game's");
        },
        |os, path| {
            os.link(path, "/home/p");
        },
    ];
    for put in own {
        for (path, kind) in [
            ("proton", Some(PlainWine)),
            ("proton/pfx", Some(PlainWine)),
            ("prefix", Some(Proton)),
            ("proton", None),
            ("prefix", None),
        ] {
            let mut os = kind.map_or_else(|| Game::native().install(), played_on);
            os.file(STATE, old_file("1", "null", "null"));
            put(&mut os, &format!("{DATA}/{path}"));
            launch(&mut os, &[]).unwrap_or_else(|e| panic!("{path}, {kind:?}: {e}"));
            assert!(state(&os).others.is_empty(), "{path}, {kind:?}");
        }
    }
    let mut os = played_on(PlainWine);
    os.file(STATE, old_file("1", "null", "null"));
    os.fail_kind(
        &format!("{DATA}/proton"),
        std::io::ErrorKind::PermissionDenied,
    );
    assert_eq!(launch(&mut os, &[]).unwrap_err().code, "launch.prefix");
}

/// A native game may call a folder of its own `prefix`: its setup steps stay done.
#[test]
fn a_native_game_with_a_folder_called_prefix_keeps_its_record() {
    let mut g = Game::native();
    g.manifest["run"]["setup"] =
        json!([{"id": "vcredist", "command": ["${payload}/game"], "once": true}]);
    let mut os = g.install();
    os.dir(&format!("{DATA}/prefix"));
    os.file(STATE, old_file("null", "null", "null"));
    launch(&mut os, &[]).unwrap();
    assert!(os.runs.is_empty(), "{:?}", os.runs);
}

// ---- the end of a setup step and of a Windows game ----

/// A step writes the registry of a played prefix, at every launch or after an update. Its server is
/// waited for, under Proton too, and what it wrote is on disk before the status file is written.
#[test]
fn the_registry_survives_a_power_cut_after_a_setup_step() {
    for kind in [PlainWine, Proton] {
        for once in [true, false] {
            let mut os = played_on(kind);
            let mut g = match kind {
                PlainWine => Game::wine(),
                Proton => proton_game(1),
            };
            let step = json!({"id": "new", "command": ["${payload}/redist/vc.exe"], "once": once});
            g.set("/run/prefix/epoch", json!(1)).set("/build", json!(2));
            g.manifest["run"]["setup"] = json!([step]);
            g.install_into(&mut os);
            let registry = kind.at("system.reg");
            os.file(&registry, "before the step");
            let why = format!("{kind:?}, once: {once}");

            for (n, os) in every_cut(&os, FakeOs::power_cut) {
                if state(&os).prefix.setup_done.contains(&"new".to_string()) {
                    assert_eq!(os.read(&registry), Some(MADE), "{why}, cut after {n}");
                }
            }
            let mut done = os.clone();
            launch(&mut done, &[]).unwrap();
            done.power_cut();
            assert_eq!(done.read(&registry), Some(MADE), "{why}");

            // A step that fails is written down too, and what the server wrote before is as safe.
            let mut failed = os.clone();
            failed.unflushed.insert(registry.clone());
            failed.on_run("vc.exe", Exit::Code(3), std::time::Duration::from_secs(1));
            assert_eq!(
                launch(&mut failed, &[]).unwrap_err().code,
                "launch.setup_failed"
            );
            failed.power_cut();
            assert_eq!(
                failed.read(&registry),
                Some(&b"before the step"[..]),
                "{why}, a failed step"
            );

            // A registry that is a link is the player's own arrangement: the game still starts.
            os.link(&registry, "/home/p/system.reg");
            os.server_files.clear();
            launch(&mut os, &[]).unwrap_or_else(|e| panic!("{why}: {e}"));
        }
    }
}

/// The power goes right after the game has ended: the registry is whole, and nothing else was
/// waited for. No registry, no word.
#[test]
fn the_registry_survives_a_power_cut_after_the_game() {
    for kind in [PlainWine, Proton] {
        let mut os = played_on(kind);
        let wine = Wine {
            server: Server::new(None),
            data: DATA.into(),
            prefix: kind.rel().into(),
        };
        let registry = ["system.reg", "user.reg", "userdef.reg"].map(|f| kind.at(f));
        for f in &registry {
            os.file(f, "what the server wrote");
            os.unflushed.insert(f.clone());
        }
        os.file("/home/p/download", "half");
        os.unflushed.insert("/home/p/download".into());
        let flushes = os.syncs;
        os.lines.borrow_mut().clear();
        flush_registry(&mut os, &wine);
        assert_eq!(os.syncs, flushes, "not the whole disk");
        assert!(os.lines.borrow()[0].starts_with("the registry is on disk; the flush took 0."));
        os.power_cut();
        for f in &registry {
            assert_eq!(os.read(f), Some(&b"what the server wrote"[..]), "{f}");
        }
        assert_eq!(os.read("/home/p/download"), Some(&b""[..]));

        for f in &registry {
            os.remove(f, "").unwrap();
        }
        os.lines.borrow_mut().clear();
        flush_registry(&mut os, &wine);
        assert!(os.lines.borrow().is_empty());
    }
}
