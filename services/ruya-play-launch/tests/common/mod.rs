//! An installed game in a [`FakeOs`]: `/app` with `play.json`, `play.files` and the listed files,
//! system runners under `/app/runners`, and the sandbox's environment.
#![allow(dead_code)]

use ruya_play_launch::fake::{FakeDoor, FakeOs};
use ruya_play_launch::os::Command;
use ruya_play_launch::state::State;
use ruya_play_launch::Failure;
use serde_json::{json, Value};
use std::collections::BTreeMap;

pub const DATA: &str = "/home/p/.var/app/play.com.example.hop/data";
pub const CONFIG: &str = "/home/p/.var/app/play.com.example.hop/config";
pub const PREFIX: &str = "/home/p/.var/app/play.com.example.hop/data/prefix";

pub const STATE: &str = "/home/p/.var/app/play.com.example.hop/data/.ruya-play/state.json";

/// A package as installed.
pub struct Game {
    pub manifest: Value,
    /// Regular files below `/app` (not the root files).
    pub files: Vec<(String, Vec<u8>)>,
    /// The files of [`Self::files`] the table marks executable (`x:1`).
    pub executable: Vec<String>,
}

/// A runner.json of format 1.
pub fn runner_json(family: &str, kind: &str, version: &str) -> String {
    let entry = match kind {
        "wine" => r#","entry":{"wine":"bin/wine","wineserver":"bin/wineserver"}"#,
        "proton" => r#","entry":{"proton":"proton"}"#,
        _ => "",
    };
    format!(
        r#"{{"format":1,"family":"{family}","kind":"{kind}","version":"{version}","arch":"x86_64"{entry}}}"#
    )
}

impl Game {
    /// A native game.
    pub fn native() -> Game {
        Game {
            manifest: json!({
                "format": 1, "id": "com.example.hop", "name": {"en": "Hop"},
                "version": "1.0", "build": 1, "art": {"icon": "art/icon.png"},
                "run": {"runner": "native", "command": ["${payload}/game", "--data=${data}/x"]}
            }),
            files: vec![
                ("art/icon.png".into(), b"icon".to_vec()),
                ("payload/game".into(), b"elf".to_vec()),
            ],
            executable: Vec::new(),
        }
    }

    /// A Windows game on a bundled Wine 9.20 (`source: newest`, `min` 9.0), with a prefix
    /// template, a once setup step and a save inside the prefix.
    pub fn wine() -> Game {
        let mut g = Game::native();
        g.manifest = json!({
            "format": 1, "id": "com.example.hop", "name": {"en": "Hop"},
            "version": "1.0", "build": 1, "art": {"icon": "art/icon.png"},
            "components": [{
                "id": "wine", "type": "wine", "source": "newest", "min": "9.0",
                "bundled": {"path": "components/wine", "version": "9.20",
                            "licence": "LGPL-2.1-or-later"}
            }],
            "run": {
                "runner": "wine", "component": "wine",
                "command": ["${payload}/Hop.exe", "-fullscreen"],
                "env": {"WINEDLLOVERRIDES": "dinput8=n,b"},
                "prefix": {"arch": "win64", "template": "payload/prefix-template", "epoch": 1},
                "setup": [{"id": "vcredist", "command": ["${payload}/redist/vc.exe", "/q"], "once": true}]
            },
            "data": {"saves": ["prefix:drive_c/users/steamuser/Documents/Hop"]}
        });
        g.files.extend(
            [
                ("payload/Hop.exe", &b"MZ"[..]),
                ("payload/redist/vc.exe", b"MZ redist"),
                (
                    "payload/prefix-template/drive_c/windows/system.ini",
                    b"[boot]",
                ),
                ("components/wine/bin/wine", b"elf"),
                ("components/wine/bin/wineserver", b"elf"),
                ("licences/LGPL-2.1.txt", b"text"),
            ]
            .into_iter()
            .map(|(p, d)| (p.to_string(), d.to_vec())),
        );
        g
    }

    /// Set `pointer` (a JSON pointer into the manifest) to `v`.
    pub fn set(&mut self, pointer: &str, v: Value) -> &mut Self {
        *self.manifest.pointer_mut(pointer).expect("pointer exists") = v;
        self
    }

    /// The `play.files` text, with each file's real SHA-256 (the launch does not check them; the
    /// game tree's update compares the files with them, ADR-040).
    pub fn table(&self) -> String {
        let mut files = self.files.clone();
        files.sort_by(|a, b| a.0.as_bytes().cmp(b.0.as_bytes()));
        let mut out = String::new();
        for (p, d) in &files {
            let x = if self.executable.contains(p) {
                ",\"x\":1"
            } else {
                ""
            };
            out.push_str(&format!(
                "{{\"h\":\"{}\",\"p\":{},\"s\":{},\"t\":\"f\"{x}}}\n",
                sha256(d),
                serde_json::to_string(p).unwrap(),
                d.len()
            ));
        }
        out
    }

    /// Put `bytes` at `path` below `/app` (a new file, or a new content for one).
    pub fn put(&mut self, path: &str, bytes: &[u8]) -> &mut Self {
        self.files.retain(|(p, _)| p != path);
        self.files.push((path.to_string(), bytes.to_vec()));
        self
    }

    /// The game installed in a fresh fake.
    pub fn install(&self) -> FakeOs {
        let mut os = FakeOs::new();
        self.install_into(&mut os);
        os.dir(DATA);
        os
    }

    /// Write `/app` into `os` (replacing the root files: an update).
    pub fn install_into(&self, os: &mut FakeOs) {
        os.file("/app/play.json", self.manifest.to_string());
        os.file("/app/play.files", self.table());
        for (p, d) in &self.files {
            os.file(&format!("/app/{p}"), d.clone());
        }
    }
}

/// [`Game::wine`] on the OS's GE-Proton, at `epoch`.
pub fn proton_game(epoch: u64) -> Game {
    let mut g = Game::wine();
    g.set(
        "/components/0",
        json!({"id": "proton", "type": "proton", "source": "system", "min": "9"}),
    )
    .set("/run/component", json!("proton"))
    .set("/run/runner", json!("proton"))
    .set("/run/prefix/epoch", json!(epoch));
    g.files.retain(|(p, _)| !p.starts_with("components/"));
    g
}

/// The SHA-256 of `bytes` as `play.files` writes it.
pub fn sha256(bytes: &[u8]) -> String {
    ruya_play_format::sha256_of(&mut &bytes[..], u64::MAX)
        .expect("a slice reads")
        .expect("no limit")
        .0
}

/// A system runner folder `/app/runners/<name>` with its `runner.json` and entries.
pub fn add_system_runner(os: &mut FakeOs, name: &str, family: &str, kind: &str, version: &str) {
    add_runner_at(os, &format!("/app/runners/{name}"), family, kind, version);
}

/// A runner folder at `root` with its `runner.json` and entries.
pub fn add_runner_at(os: &mut FakeOs, root: &str, family: &str, kind: &str, version: &str) {
    os.file(
        &format!("{root}/runner.json"),
        runner_json(family, kind, version),
    );
    match kind {
        "wine" => {
            os.file(&format!("{root}/bin/wine"), "elf");
            os.file(&format!("{root}/bin/wineserver"), "elf");
        }
        "proton" => {
            os.file(&format!("{root}/proton"), "#!/usr/bin/env python3");
        }
        _ => {}
    }
}

/// The sandbox's environment.
pub fn base_env() -> BTreeMap<String, String> {
    [
        ("PATH", "/app/bin:/usr/bin"),
        ("HOME", "/home/p"),
        ("FLATPAK_ID", "play.com.example.hop"),
        ("XDG_DATA_HOME", DATA),
        ("XDG_CONFIG_HOME", CONFIG),
        ("WINEPREFIX", "/tmp/elsewhere"),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_string(), v.to_string()))
    .collect()
}

/// `prepare` with these arguments and the default environment.
pub fn launch(os: &mut FakeOs, args: &[&str]) -> Result<Command, Failure> {
    let args: Vec<String> = args.iter().map(|s| s.to_string()).collect();
    ruya_play_launch::prepare(os, &mut FakeDoor::new(), &args, &base_env()).map(|g| g.command)
}

/// The status file as the launcher left it.
pub fn state(os: &FakeOs) -> State {
    let bytes = os
        .read(&format!("{DATA}/.ruya-play/state.json"))
        .expect("the status file exists");
    State::parse(bytes).expect("the status file parses")
}

/// Nothing of the package ran in a prefix that is not recorded, that is being made, or whose saves
/// are in the backup.
pub fn assert_nothing_started(os: &FakeOs, why: &str) {
    let recorded = os.read(STATE).and_then(State::parse).unwrap_or_default();
    let recorded = recorded.prefix;
    if recorded.epoch.is_none() || recorded.backup_of.is_some() || recorded.making.is_some() {
        let of_package = |c: &Command| c.argv.join(" ").contains("/app/payload");
        assert!(!os.runs.iter().any(of_package), "{why}: {:?}", os.runs);
    }
}

/// The declared save of [`Game::wine`], in the prefix.
pub const SAVE: &str = "drive_c/users/steamuser/Documents/Hop/slot1.sav";

/// What the runner makes of the prefix while its `first` program runs, and what its server writes
/// when it ends.
pub fn fills(os: &mut FakeOs, first: &str, prefix: &str) {
    let at = |f: &str| format!("{prefix}/{f}");
    os.on_run_make(
        first,
        &["user.reg", "drive_c/windows/a.dll", "drive_c/b"].map(at),
    );
    os.server_files = vec![at("system.reg")];
}

/// The two ways a launch ends half way.
pub type Cut = fn(&mut FakeOs) -> &mut FakeOs;
pub const CUTS: [(&str, Cut); 2] = [
    ("a kill", FakeOs::restart),
    ("a power cut", FakeOs::power_cut),
];

/// `os` after a launch that ends with `cut` once `n` things changed; none when the launch got to
/// its end before.
pub fn cut_launch(os: &FakeOs, n: usize, cut: Cut) -> Option<FakeOs> {
    let mut os = os.clone();
    os.cut_after(n);
    launch(&mut os, &[]).err()?;
    cut(&mut os);
    assert_nothing_started(&os, &format!("cut after change {n}"));
    Some(os)
}

/// Every state the next launch can leave behind when it is cut: after its first change, its
/// second, and so on to its end.
pub fn every_cut(os: &FakeOs, cut: Cut) -> impl Iterator<Item = (usize, FakeOs)> + '_ {
    (0..).map_while(move |n| Some((n, cut_launch(os, n, cut)?)))
}
