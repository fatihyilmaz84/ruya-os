//! The image's runners and the launcher's resolution for a `.play` game (RUY-903, RUY-959). Both
//! are the launcher's own code (`ruya_play_launch`): the runners are [`runners::scan_in`] of the
//! image's folder, the resolution is [`ruya_play_launch::dry_run_loaded`] with a runner choice, of
//! the package the launcher's own `load_from` read (its `requires.rom` comes from that one read,
//! RUY-1985). Nothing here reads a `runner.json`, a `play.json` or decides a runner by itself.
//!
//! The pure functions take the launcher's [`LaunchOs`], so the tests run them on its in-memory
//! fake; [`with_launch_os`] gives the real one, which only Linux has.

use std::path::Path;

use ruya_play_format::manifest::RomRequirement;
use ruya_play_format::resolve::Override;
use ruya_play_launch::os::LaunchOs;
use ruya_play_launch::{dry_run_loaded, load_from, runners, DryRun, Failure};

/// One runner of the image (Library1 `Runner` record).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Runner {
    pub family: String,
    /// `wine`, `proton`, `emulator` or `engine`.
    pub kind: String,
    pub version: String,
    pub licence: Option<String>,
    pub source_url: Option<String>,
}

/// The runners the launcher would accept under `dir`, in its order (folder name); a folder it
/// skips is logged by the scan and left out.
pub fn list(os: &dyn LaunchOs, dir: &str) -> Vec<Runner> {
    runners::scan_in(os, dir)
        .into_iter()
        .map(|found| Runner {
            family: found.runner.family,
            kind: found.runner.kind,
            version: found.runner.version,
            licence: found.runner.licence,
            source_url: found.runner.source_url,
        })
        .collect()
}

/// What the launch of a game would run with (the Library1 keys `play_runner`,
/// `play_runner_source`, `play_runner_tested`, `play_resolve_error`, `play_resolve_code`,
/// `play_fallback`). All none (and no fallback) for a native game and when nothing was resolved
/// (off Linux).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Resolution {
    /// `<family> <version>` of the runner the launch would use; none for a native game and when
    /// [`Self::resolve_error`] is set.
    pub runner: Option<String>,
    /// `bundled` or `system`, with [`Self::runner`].
    pub runner_source: Option<String>,
    /// The version the developer tested the component with.
    pub runner_tested: Option<String>,
    /// One sentence: why the launch would refuse (no runner, a runner too old, damaged files).
    pub resolve_error: Option<String>,
    /// The launcher's code of that refusal (`resolve.*`, `launch.*` or a format problem code),
    /// with [`Self::resolve_error`]: the shell words a refusal by it (RUY-905).
    pub resolve_code: Option<String>,
    /// The choice could not be honoured and [`Self::runner`] is the package default's (RUY-905).
    pub fallback: bool,
}

impl Resolution {
    /// What the launcher's dry run said.
    pub fn from_result(result: Result<DryRun, Failure>) -> Resolution {
        match result {
            Ok(DryRun { runner: Some(r) }) => Resolution {
                runner: Some(format!("{} {}", r.in_use.family, r.in_use.version)),
                runner_source: Some(r.in_use.source),
                runner_tested: r.tested,
                resolve_error: None,
                resolve_code: None,
                fallback: r.fallback,
            },
            Ok(DryRun { runner: None }) => Resolution::default(),
            Err(failure) => Resolution {
                resolve_error: Some(failure.message),
                resolve_code: Some(failure.code),
                ..Resolution::default()
            },
        }
    }
}

/// What one read of a deployment gives the library: the launcher's resolution and the ROM the
/// package needs (RUY-1985).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Package {
    pub resolution: Resolution,
    /// `requires.rom` of the package's checked `play.json` (the launcher's [`load_from`], the
    /// same validated manifest the launch reads); none when it needs no ROM or cannot be read.
    pub requires_rom: Option<RomRequirement>,
}

/// The package tree at `files`, loaded once: the launcher's resolution against the runners under
/// `runners` with the choice `over` (`--runner`), and its `requires.rom`.
pub fn read(os: &dyn LaunchOs, files: &str, runners: &str, over: Override) -> Package {
    match load_from(os, files) {
        Ok(loaded) => Package {
            resolution: Resolution::from_result(dry_run_loaded(os, &loaded, runners, over)),
            requires_rom: loaded.manifest.requires.rom.into_iter().next(),
        },
        Err(failure) => Package {
            resolution: Resolution::from_result(Err(failure)),
            requires_rom: None,
        },
    }
}

/// The launcher's resolution of the package tree at `files` against the runners under `runners`,
/// with the choice `over` (`--runner`).
pub fn resolve(os: &dyn LaunchOs, files: &str, runners: &str, over: Override) -> Resolution {
    read(os, files, runners, over).resolution
}

/// Runs `f` with the launcher's real file system. Only Linux has it; elsewhere (the Windows test
/// host) the answer is none, and the library resolves nothing and lists no runner.
#[cfg(target_os = "linux")]
pub fn with_launch_os<R>(f: impl FnOnce(&dyn LaunchOs) -> R) -> Option<R> {
    Some(f(&ruya_play_launch::linux::LinuxOs))
}

#[cfg(not(target_os = "linux"))]
pub fn with_launch_os<R>(f: impl FnOnce(&dyn LaunchOs) -> R) -> Option<R> {
    let _ = f;
    None
}

/// [`read`] on the real file system for the deployment `files` and the image's `runners`.
pub fn read_in_place(files: &Path, runners: &Path, over: Override) -> Option<Package> {
    let (files, runners) = (files.to_str()?, runners.to_str()?);
    with_launch_os(|os| read(os, files, runners, over))
}

/// [`resolve`] on the real file system for the deployment `files` and the image's `runners`.
pub fn resolve_in_place(files: &Path, runners: &Path, over: Override) -> Option<Resolution> {
    read_in_place(files, runners, over).map(|p| p.resolution)
}

/// [`list`] on the real file system.
pub fn list_in_place(dir: &Path) -> Vec<Runner> {
    dir.to_str()
        .and_then(|dir| with_launch_os(|os| list(os, dir)))
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use ruya_play_format::runner::Entry;
    use ruya_play_launch::fake::FakeOs;
    use ruya_play_launch::plan::Root;
    use ruya_play_launch::state::RunnerInUse;

    use super::*;

    fn runner(source: &str, tested: Option<&str>) -> DryRun {
        DryRun {
            runner: Some(Root {
                path: "/r".into(),
                entry: Entry::default_for("wine"),
                in_use: RunnerInUse {
                    component: "wine".into(),
                    family: "wine".into(),
                    version: "10.2".into(),
                    source: source.into(),
                    hash: None,
                },
                tested: tested.map(str::to_owned),
                fallback: false,
            }),
        }
    }

    #[test]
    fn a_resolved_runner_fills_the_three_runner_fields() {
        let r = Resolution::from_result(Ok(runner("system", Some("9.20"))));
        assert_eq!(r.runner.as_deref(), Some("wine 10.2"));
        assert_eq!(r.runner_source.as_deref(), Some("system"));
        assert_eq!(r.runner_tested.as_deref(), Some("9.20"));
        assert_eq!(r.resolve_error, None);
        assert_eq!(r.resolve_code, None);
        assert!(!r.fallback);
    }

    /// RUY-905: the launcher's fallback flag reaches the resolution.
    #[test]
    fn a_choice_that_fell_back_is_flagged() {
        let mut dry = runner("system", None);
        dry.runner.as_mut().unwrap().fallback = true;
        let r = Resolution::from_result(Ok(dry));
        assert!(r.fallback);
        assert_eq!(r.runner.as_deref(), Some("wine 10.2"));
    }

    #[test]
    fn a_native_game_has_no_runner_fields() {
        let r = Resolution::from_result(Ok(DryRun { runner: None }));
        assert_eq!(r, Resolution::default());
    }

    #[test]
    fn a_refusal_is_its_sentence_and_nothing_else() {
        let r = Resolution::from_result(Err(Failure::new("resolve.system_too_old", "Too old.")));
        assert_eq!(r.resolve_error.as_deref(), Some("Too old."));
        assert_eq!(r.resolve_code.as_deref(), Some("resolve.system_too_old"));
        assert_eq!(r.runner, None);
        assert!(!r.fallback);
    }

    const DIR: &str = "/usr/lib/ruyaos/play/runners";

    /// RUY-959: the runners are the launcher's scan: two good folders in name order, a broken
    /// `runner.json` left out with a line in the log.
    #[test]
    fn the_runners_are_the_folders_the_launcher_accepts() {
        let mut os = FakeOs::new();
        os.file(
            &format!("{DIR}/ProtonGE11/runner.json"),
            r#"{"format":1,"family":"proton-ge","kind":"proton","version":"GE-Proton11-13","arch":"x86_64","entry":{"proton":"proton"},"licence":"BSD-3-Clause","source_url":"https://example.org/ge"}"#,
        );
        os.file(
            &format!("{DIR}/ProtonGE11/proton"),
            "#!/usr/bin/env python3",
        );
        os.file(&format!("{DIR}/Broken/runner.json"), "{ not json");
        os.file(
            &format!("{DIR}/Wine10/runner.json"),
            r#"{"format":1,"family":"wine","kind":"wine","version":"10.0","arch":"x86_64","entry":{"wine":"bin/wine","wineserver":"bin/wineserver"}}"#,
        );
        os.file(&format!("{DIR}/Wine10/bin/wine"), "elf");
        os.file(&format!("{DIR}/Wine10/bin/wineserver"), "elf");
        let got = list(&os, DIR);
        assert_eq!(
            got,
            vec![
                Runner {
                    family: "proton-ge".into(),
                    kind: "proton".into(),
                    version: "GE-Proton11-13".into(),
                    licence: Some("BSD-3-Clause".into()),
                    source_url: Some("https://example.org/ge".into()),
                },
                Runner {
                    family: "wine".into(),
                    kind: "wine".into(),
                    version: "10.0".into(),
                    licence: None,
                    source_url: None,
                },
            ]
        );
        let lines = os.lines.borrow();
        assert!(
            lines
                .iter()
                .any(|l| l.contains("Broken/runner.json") && l.contains("runner skipped")),
            "{lines:?}"
        );
    }

    /// A native package installed at `/files` (play.json, play.files and its two files), its
    /// manifest with `extra` merged in.
    fn package(extra: serde_json::Value) -> FakeOs {
        let mut manifest = serde_json::json!({
            "format": 1, "id": "com.example.port", "name": {"en": "Port"},
            "version": "1.0", "build": 1, "art": {"icon": "art/icon.png"},
            "run": {"runner": "native", "command": ["${payload}/game"]}
        });
        for (k, v) in extra.as_object().unwrap() {
            manifest[k] = v.clone();
        }
        let files: [(&str, &[u8]); 2] = [("art/icon.png", b"icon"), ("payload/game", b"elf")];
        let mut os = FakeOs::new();
        let mut table = String::new();
        for (path, bytes) in files {
            let sha = ruya_play_format::sha256_of(&mut &bytes[..], u64::MAX)
                .unwrap()
                .unwrap()
                .0;
            table.push_str(&format!(
                "{{\"h\":\"{sha}\",\"p\":\"{path}\",\"s\":{},\"t\":\"f\"}}\n",
                bytes.len()
            ));
            os.file(&format!("/files/{path}"), bytes);
        }
        os.file("/files/play.json", manifest.to_string());
        os.file("/files/play.files", table);
        os
    }

    /// RUY-1985: one load of the package gives the resolution and requires.rom from the checked
    /// play.json; no requires.rom gives none; a package the launcher refuses gives neither.
    #[test]
    fn one_read_gives_the_resolution_and_the_rom_the_package_needs() {
        let sha = "a".repeat(40);
        let os = package(serde_json::json!({"requires": {"rom": [
            {"system": "megadrive", "name": {"en": "Lanternfall"},
             "dumps": [{"sha1": sha, "label": "USA", "size": 7}]}
        ]}}));
        let got = read(&os, "/files", DIR, Override::PackageDefault);
        assert_eq!(got.resolution, Resolution::default(), "a native game");
        let need = got.requires_rom.expect("the package needs a ROM");
        assert_eq!(need.system, "megadrive");
        assert_eq!(need.sha1s(), [sha]);
        assert_eq!(need.dumps[0].label.as_deref(), Some("USA"));
        assert_eq!(need.dumps[0].size, Some(7));

        let plain = read(
            &package(serde_json::json!({})),
            "/files",
            DIR,
            Override::PackageDefault,
        );
        assert_eq!(plain, Package::default());

        // The format refuses a requires.rom without a name: damaged, so no ROM is claimed.
        let bad = package(serde_json::json!({"requires": {"rom": [
            {"system": "megadrive", "dumps": [{"sha1": "a".repeat(40)}]}
        ]}}));
        let got = read(&bad, "/files", DIR, Override::PackageDefault);
        assert!(got.requires_rom.is_none());
        assert!(got.resolution.resolve_error.is_some(), "{got:?}");
    }

    #[test]
    fn no_runners_folder_is_no_runners() {
        assert_eq!(list(&FakeOs::new(), DIR), Vec::new());
    }
}
