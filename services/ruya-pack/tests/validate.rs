//! `validate`: the rules of the crates, the licence duty, and the shape of the result.

mod common;
use common::*;
use ruya_pack::{pkg::Opened, png};
use ruya_play_format::{EntryKind, FolderSource, Source, ZipSource};
use serde_json::json;

#[test]
fn the_init_skeleton_fails_only_on_its_placeholder_icon() {
    let t = tempfile::tempdir().unwrap();
    let dir = t.path().join("game");
    assert_ok(&run_p(&["init"], &[&dir]));
    // The skeleton has no play.files yet: build writes it, and its own validate is the check.
    let (built, _) = build(&dir, &[]);
    assert_eq!(built.exit, 1, "{}", built.text);
    assert_eq!(problem_codes(&built), ["art.too_small"]);
    let p = &built.json["problems"][0];
    assert_eq!(p["path"], json!("art/icon.png"));
    assert!(p["fix"].as_str().unwrap().contains("512x512"), "{p}");
    // No zip is left behind for a package that fails.
    assert!(!t.path().join("game.play.zip").exists());
    assert!(!t.path().join("game.play.zip.tmp").exists());
    // The folder form says the same through validate.
    let v = run_p(&["validate"], &[&dir]);
    assert_eq!(problem_codes(&v), ["art.too_small"]);
}

#[test]
fn a_filled_in_package_passes_and_reports_its_facts() {
    let t = tempfile::tempdir().unwrap();
    let dir = t.path().join("game");
    native(&dir);
    assert_ok(&build(&dir, &[]).0);
    let v = run_p(&["validate", "--json"], &[&dir]);
    assert_ok(&v);
    assert_eq!(v.json["id"], json!("com.example.mygame"));
    assert_eq!(v.json["form"], json!("folder"));
    assert_eq!(v.json["art"][0]["slot"], json!("icon"));
    assert_eq!(v.json["art"][0]["ok"], json!(true));
    assert!(v.json["installed_bytes"].as_u64().unwrap() > 0);
    // A folder with a changed file no longer matches its table.
    put(&dir, "payload/run.sh", b"#!/bin/sh\necho changed\n");
    let bad = run_p(&["validate"], &[&dir]);
    assert_eq!(bad.exit, 1);
    assert!(problem_codes(&bad)
        .iter()
        .any(|c| c == "package.size_mismatch" || c == "package.hash_mismatch"));
}

#[test]
fn every_problem_carries_code_path_message_and_fix() {
    let o = run(&["validate", "--json", "no/such/place"]);
    assert_eq!(o.exit, 3);
    let t = tempfile::tempdir().unwrap();
    let dir = t.path().join("empty");
    std::fs::create_dir(&dir).unwrap();
    let o = run_p(&["validate", "--json"], &[&dir]);
    assert_eq!(o.exit, 1);
    assert_eq!(o.json["ok"], json!(false));
    for p in o.json["problems"].as_array().unwrap() {
        for k in ["code", "path", "message", "fix"] {
            assert!(p[k].is_string(), "{k} in {p}");
        }
        assert!(!p["fix"].as_str().unwrap().is_empty());
        assert!(!p["code"].as_str().unwrap().is_empty());
    }
    assert!(problem_codes(&o).contains(&"package.no_manifest".to_string()));
}

#[test]
fn a_real_symlink_in_a_folder_fails() {
    let t = tempfile::tempdir().unwrap();
    let dir = t.path().join("game");
    native(&dir);
    let link = dir.join("payload").join("link");
    #[cfg(unix)]
    let made = std::os::unix::fs::symlink("run.sh", &link).is_ok();
    #[cfg(windows)]
    let made = std::os::windows::fs::symlink_file("run.sh", &link).is_ok();
    if !made {
        // Windows without the symlink privilege: the zip form below covers the same rule.
        eprintln!("cannot create a symlink on this host; the zip-form test covers entry.symlink");
        return;
    }
    let v = run_p(&["validate"], &[&dir]);
    assert_eq!(v.exit, 1);
    assert!(
        problem_codes(&v).contains(&"entry.symlink".to_string()),
        "{}",
        v.text
    );
    let p = v.json["problems"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["code"] == "entry.symlink")
        .unwrap();
    assert_eq!(p["path"], json!("payload/link"));
    assert!(p["fix"].as_str().unwrap().contains("--links-as-data"));
    // build refuses it too, with its own code, and writes nothing.
    let (b, zip) = build(&dir, &[]);
    assert_eq!(b.exit, 1);
    assert_eq!(problem_codes(&b), ["build.symlink"]);
    assert!(!zip.exists());
}

#[test]
fn symlink_traversal_and_case_collision_in_a_zip_fail_with_their_codes() {
    let t = tempfile::tempdir().unwrap();
    let zip = t.path().join("bad.play.zip");
    std::fs::write(
        &zip,
        raw_zip(&[
            ("play.json", b"{}", 0o100644),
            ("play.files", b"", 0o100644),
            ("payload/link", b"run.sh", 0o120777), // a real symlink entry
            ("payload/../escape", FILE, 0o100644),
            ("payload/Game.dat", FILE, 0o100644),
            ("payload/game.dat", FILE, 0o100644),
        ]),
    )
    .unwrap();
    let v = run_p(&["validate", "--json"], &[&zip]);
    assert_eq!(v.exit, 1);
    let codes = problem_codes(&v);
    for want in ["entry.symlink", "path.traversal", "path.case_collision"] {
        assert!(codes.contains(&want.to_string()), "{want} in {codes:?}");
    }
    let by = |code: &str| {
        v.json["problems"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["code"] == code)
            .unwrap()
            .clone()
    };
    assert_eq!(by("entry.symlink")["path"], json!("payload/link"));
    assert!(by("entry.symlink")["fix"]
        .as_str()
        .unwrap()
        .contains("--links-as-data"));
    assert!(by("path.traversal")["path"]
        .as_str()
        .unwrap()
        .contains(".."));
    assert!(by("path.case_collision")["fix"]
        .as_str()
        .unwrap()
        .contains("letter case"));
}

#[test]
fn a_bundled_wine_needs_its_licence_text_and_a_source() {
    let t = tempfile::tempdir().unwrap();

    // No licence text under licences/.
    let a = t.path().join("a");
    wine_with(&a, |_| {}, false, true);
    let b = validate_folder(&a);
    assert_eq!(problem_codes(&b), ["licence.text_missing"]);
    let p = &b.json["problems"][0];
    assert_eq!(p["path"], json!("/components/0/bundled/licence"));
    assert!(p["message"].as_str().unwrap().contains("LGPL-2.1-or-later"));
    assert!(p["fix"].as_str().unwrap().contains("licences/"));

    // Text, but LGPL code without a source_url.
    let c = t.path().join("c");
    wine_with(&c, |_| {}, true, false);
    let b = validate_folder(&c);
    assert_eq!(problem_codes(&b), ["licence.source_missing"]);
    assert_eq!(
        b.json["problems"][0]["path"],
        json!("/components/0/bundled/source_url")
    );

    // The source itself under licences/ also satisfies the duty.
    // A licences/ file that merely has "source" in its name is not the source.
    put(
        &c,
        "licences/source-notes.txt",
        b"we have the source somewhere",
    );
    let b = validate_folder(&c);
    assert_eq!(problem_codes(&b), ["licence.source_missing"]);
    put(&c, "sources/wine-9.20.tar.xz", FILE);
    let b = validate_folder(&c);
    assert_ok(&b);

    // Both: ok, and a permissive licence needs no source.
    let d = t.path().join("d");
    wine_with(&d, |_| {}, true, true);
    assert_ok(&validate_folder(&d));
    let e = t.path().join("e");
    wine_with(
        &e,
        |m| {
            m["components"][0]["bundled"] =
                json!({"path": "components/wine", "version": "9.20", "licence": "MIT"})
        },
        false,
        false,
    );
    put(&e, "licences/MIT.txt", LICENCE);
    assert_ok(&validate_folder(&e));
}

#[test]
fn art_problems_name_the_file_and_the_fix() {
    let t = tempfile::tempdir().unwrap();
    let dir = t.path().join("g");
    wine_with(
        &dir,
        |m| m["art"]["hero"] = json!("art/hero.png"),
        true,
        true,
    );
    put(
        &dir,
        "art/hero.png",
        &png::solid(2400, 1200, [1, 2, 3, 255]),
    );
    let b = validate_folder(&dir);
    assert_eq!(problem_codes(&b), ["art.aspect_ratio"]);
    let p = &b.json["problems"][0];
    assert_eq!(p["path"], json!("art/hero.png"));
    assert!(p["message"].as_str().unwrap().contains("16:9"));
    assert!(p["fix"].as_str().unwrap().contains("16:9"));
    // The report lists the art that passed and the art that did not.
    let v = run_p(&["validate", "--json"], &[&dir]);
    let art = v.json["art"].as_array().unwrap();
    assert_eq!(
        art.iter().find(|a| a["slot"] == "icon").unwrap()["ok"],
        json!(true)
    );
    assert_eq!(
        art.iter().find(|a| a["slot"] == "hero").unwrap()["code"],
        json!("art.aspect_ratio")
    );
}

#[test]
fn usage_errors_exit_two_and_io_errors_three() {
    for a in [
        &["frobnicate"][..],
        &["validate"],
        &["validate", "a", "b"],
        &["validate", "--nope", "x"],
        &[],
    ] {
        let o = run(a);
        assert_eq!(o.exit, 2, "{a:?}: {}", o.text);
        assert_eq!(o.json["ok"], json!(false));
        assert_eq!(o.json["problems"][0]["code"], json!("usage.error"));
        assert!(o.json["problems"][0]["fix"]
            .as_str()
            .unwrap()
            .contains("--help"));
    }
    let o = run(&["validate", "--system-runner", "wine", "x"]);
    assert_eq!(o.exit, 2);
    let o = run(&["inspect", "no/such/file.play.zip"]);
    assert_eq!(o.exit, 3);
    assert_eq!(o.json["problems"][0]["code"], json!("io.error"));
    assert_eq!(run(&["--help"]).exit, 0);
    assert_eq!(run(&["validate", "--help"]).exit, 0);
}

#[test]
fn a_zip_over_four_gib_and_a_file_over_four_gib_warn_about_fat32() {
    use ruya_play_format::{FileEntry, Package};
    let m = {
        let t = tempfile::tempdir().unwrap();
        let dir = t.path().join("g");
        native(&dir);
        let (b, zip) = build(&dir, &[]);
        assert_ok(&b);
        ruya_play_format::validate_zip_file(&zip, &Default::default())
            .unwrap()
            .manifest
    };
    let pkg = Package {
        manifest: m,
        files: vec![FileEntry::File {
            path: "payload/huge.bin".into(),
            size: 5_000_000_000,
            sha256: "0".repeat(64),
            executable: false,
        }],
        installed_bytes: 5_000_000_000,
        runners: Default::default(),
    };
    let mut w = Vec::new();
    ruya_pack::validate::fat32(&pkg, 4_294_967_296, &mut w);
    assert_eq!(w.len(), 2);
    assert!(w
        .iter()
        .all(|x| x.code == "size.fat32" && x.fix.contains("exFAT")));
    assert_eq!(w[0].path, "payload/huge.bin");
    let mut none = Vec::new();
    ruya_pack::validate::fat32(&pkg, 4_294_967_295, &mut none);
    assert_eq!(
        none.len(),
        1,
        "only the file: a zip of 4 GiB - 1 still fits"
    );
}

#[test]
fn licence_files_match_by_whole_words_not_by_substring() {
    let t = tempfile::tempdir().unwrap();
    // "wine" is inside "swineherd" and "winery" but names neither.
    let a = t.path().join("a");
    wine_with(&a, |_| {}, false, true);
    put(&a, "licences/swineherd.txt", LICENCE);
    put(&a, "licences/winery/readme.txt", LICENCE);
    let b = validate_folder(&a);
    assert_eq!(problem_codes(&b), ["licence.text_missing"]);
    // A folder named for the component counts, and so does the licence id as a file name.
    put(&a, "licences/Wine/COPYING.LIB", LICENCE);
    assert_ok(&validate_folder(&a));
    let c = t.path().join("c");
    wine_with(&c, |_| {}, false, true);
    put(&c, "licences/LGPL-2.1-or-later.txt", LICENCE);
    assert_ok(&validate_folder(&c));
}

#[test]
fn a_reserved_top_level_name_is_refused_with_its_own_fix_but_a_nested_one_is_not() {
    // The console writes .ref, launcher, runners and share into the installed app (RUY-870,
    // RUY-900).
    for rel in [".ref/x", "launcher/bin/a", "runners/x", "share/x"] {
        let t = tempfile::tempdir().unwrap();
        let dir = t.path().join("game");
        native(&dir);
        put(&dir, rel, FILE);
        let (built, _) = build(&dir, &[]);
        assert_eq!(built.exit, 1, "{rel}: {}", built.text);
        let p = built.json["problems"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["code"] == json!("table.reserved_top_level"))
            .unwrap_or_else(|| panic!("{rel}: {}", built.json));
        assert_eq!(p["path"], json!(rel));
        assert!(p["fix"].as_str().unwrap().contains("another folder"), "{p}");
    }
    let t = tempfile::tempdir().unwrap();
    let dir = t.path().join("game");
    native(&dir);
    put(&dir, "payload/share/x", FILE);
    put(&dir, "payload/.ref/x", FILE);
    assert_ok(&build(&dir, &[]).0);
}

/// A .NET program for any processor: the i386 header, and a CLR header that says "IL only".
fn net_program() -> Vec<u8> {
    let mut b = program(0x014c, 0x010b);
    b.resize(0x240, 0);
    let mut put = |at: usize, value: u32| b[at..at + 4].copy_from_slice(&value.to_le_bytes());
    put(0x84 + 2, 1); // one section, and an optional header of 0xe0 bytes
    put(0x84 + 16, 0xe0);
    put(0x98 + 92, 16); // data directories; number 14 is the CLR's
    put(0x98 + 96 + 14 * 8, 0x2008);
    put(0x98 + 0xe0 + 12, 0x2000); // the section: its address, its size and place in the file
    put(0x98 + 0xe0 + 16, 0x40);
    put(0x98 + 0xe0 + 20, 0x200);
    put(0x208 + 16, 0x1); // the CLR header's flags
    b
}

/// The header of a Windows program (`machine`, `magic` of its optional header), then plain words.
fn program(machine: u16, magic: u16) -> Vec<u8> {
    let mut b = vec![0u8; 0x180];
    b[..2].copy_from_slice(b"MZ");
    b[0x3c] = 0x80;
    b[0x80..0x84].copy_from_slice(b"PE\0\0");
    b[0x84..0x86].copy_from_slice(&machine.to_le_bytes());
    b[0x98..0x9a].copy_from_slice(&magic.to_le_bytes());
    b.extend_from_slice(FILE);
    b
}

/// `validate` on the zip form of the package folder `dir`, the zip held in memory: only the reader
/// differs from the folder's check.
fn validate_zipped(dir: &std::path::Path) -> ruya_pack::Outcome {
    let folder = FolderSource::new(dir);
    let files: Vec<(String, Vec<u8>)> = folder
        .entries()
        .unwrap()
        .into_iter()
        .filter(|e| e.kind == EntryKind::File)
        .map(|e| {
            let bytes = std::fs::read(dir.join(&e.path)).unwrap();
            (e.path, bytes)
        })
        .collect();
    let entries: Vec<(&str, &[u8], u32)> = files
        .iter()
        .map(|(name, bytes)| (name.as_str(), bytes.as_slice(), 0o100644))
        .collect();
    let zip = raw_zip(&entries);
    let opened = Opened {
        path: "in-memory.play.zip".into(),
        is_dir: false,
        file_bytes: zip.len() as u64,
        source: Box::new(ZipSource::new(std::io::Cursor::new(zip)).unwrap()),
    };
    let checked = ruya_pack::validate::check(&*opened.source, &[], opened.file_bytes);
    let reply = ruya_pack::validate::report(&opened, checked);
    ruya_pack::Outcome::of("validate", Ok(reply))
}

/// The `run.needs_multiarch` warnings of `o`: where, and what the message names.
fn multiarch_warnings(o: &ruya_pack::Outcome) -> Vec<(String, String)> {
    assert_ok(o); // a warning never changes the exit code
    let warnings = o.json["warnings"].as_array().unwrap();
    warnings
        .iter()
        .filter(|w| w["code"] == "run.needs_multiarch")
        .map(|w| {
            assert!(w["fix"].as_str().unwrap().contains("permissions.multiarch"));
            let text = |k: &str| w[k].as_str().unwrap().to_string();
            (
                text("path"),
                text("message").split(' ').next().unwrap().into(),
            )
        })
        .collect()
}

#[test]
fn a_windows_game_asking_for_the_door_is_a_warning() {
    let t = tempfile::tempdir().unwrap();
    let said = |name: &str, windows: bool, platform: serde_json::Value| {
        let dir = t.path().join(name);
        let edit = |m: &mut serde_json::Value| m["permissions"] = json!({ "platform": platform });
        if windows {
            wine_with(&dir, edit, true, true);
        } else {
            native(&dir);
            let file = dir.join("play.json");
            let mut m = serde_json::from_slice(&std::fs::read(&file).unwrap()).unwrap();
            edit(&mut m);
            std::fs::write(&file, m.to_string()).unwrap();
        }
        let o = validate_folder(&dir);
        assert_ok(&o); // a warning never changes the exit code
        let warnings = o.json["warnings"].as_array().unwrap();
        warnings
            .iter()
            .filter(|w| w["code"] == "run.platform_unused")
            .map(|w| w["path"].as_str().unwrap().to_string())
            .collect::<Vec<_>>()
    };
    let asked = json!(["lifecycle"]);
    assert_eq!(said("wine", true, asked.clone()), ["/permissions/platform"]);
    assert_eq!(said("empty", true, json!([])), Vec::<String>::new());
    assert_eq!(said("native", false, asked), Vec::<String>::new());
}

#[test]
fn a_32_bit_windows_program_without_multiarch_is_a_warning() {
    let t = tempfile::tempdir().unwrap();
    let (i386, x86_64) = (program(0x014c, 0x010b), program(0x8664, 0x020b));
    let game = "payload/StarHopper.exe";
    let said = |name: &str, exe: &[u8], edit: &dyn Fn(&mut serde_json::Value)| {
        let dir = t.path().join(name);
        let edit = |m: &mut serde_json::Value| {
            m["permissions"] = json!({});
            edit(m);
        };
        wine_with(&dir, edit, true, true);
        put(&dir, game, exe);
        put(&dir, "payload/redist/setup.exe", &i386);
        let folder = multiarch_warnings(&validate_folder(&dir));
        assert_eq!(
            folder,
            multiarch_warnings(&validate_zipped(&dir)),
            "{name}: the folder and the zip"
        );
        folder
    };
    let at = |path: &str, file: &str| (path.to_string(), file.to_string());
    let main = vec![at("/run/command/0", game)];

    assert_eq!(said("i386", &i386, &|_| {}), main);
    assert_eq!(said("x86_64", &x86_64, &|_| {}), []);
    let asked = |m: &mut serde_json::Value| m["permissions"] = json!({"multiarch": true});
    assert_eq!(said("asked", &i386, &asked), []);
    let refused = |m: &mut serde_json::Value| m["permissions"] = json!({"multiarch": false});
    assert_eq!(said("refused", &i386, &refused), main);
    assert_eq!(said("cut", &i386[..0x90], &|_| {}), [], "a cut-off header");
    assert_eq!(said("script", b"@echo off\r\n", &|_| {}), [], "no program");

    // A program for any processor runs as 64-bit, but not in a 32-bit prefix.
    let net = net_program();
    let prefix = |arch: &'static str| {
        move |m: &mut serde_json::Value| m["run"]["prefix"] = json!({"arch": arch})
    };
    assert_eq!(said("net", &net, &|_| {}), []);
    assert_eq!(said("net64", &net, &prefix("win64")), []);
    assert_eq!(said("net32", &net, &prefix("win32")), main);

    // The game tree names the same file, and a setup step is started as well; a file named twice
    // is said once.
    let tree = |m: &mut serde_json::Value| {
        m["run"]["command"] = json!(["${game}/StarHopper.exe"]);
        m["run"]["cwd"] = json!("${game}");
        m["run"]["writable"] = json!(["save"]);
        m["run"]["setup"] = json!([
            {"id": "own", "command": ["${payload}/StarHopper.exe", "/regserver"]},
            {"id": "redist", "command": ["${payload}/redist/setup.exe"]}
        ]);
    };
    let setup = at("/run/setup/1/command/0", "payload/redist/setup.exe");
    assert_eq!(said("tree", &i386, &tree), [main[0].clone(), setup.clone()]);
    assert_eq!(said("setup", &x86_64, &tree), [setup]);
}

#[test]
fn a_proton_package_gets_the_multiarch_warning_and_a_native_one_does_not() {
    let t = tempfile::tempdir().unwrap();
    let i386 = program(0x014c, 0x010b);
    let net = net_program();
    // Proton's prefix is always a 64-bit one, whatever `arch` says, so a program for any processor
    // runs as 64-bit there.
    for (name, runner, exe, n) in [
        ("proton", "proton", &i386, 1),
        ("net", "proton", &net, 0),
        ("native", "native", &i386, 0),
    ] {
        let dir = t.path().join(name);
        native(&dir);
        put(&dir, "payload/game.exe", exe);
        let text = std::fs::read(dir.join("play.json")).unwrap();
        let mut m: serde_json::Value = serde_json::from_slice(&text).unwrap();
        m["run"] = json!({"runner": runner, "command": ["${payload}/game.exe"]});
        if runner == "proton" {
            m["run"]["component"] = json!("proton");
            m["run"]["prefix"] = json!({"arch": "win32"});
            m["components"] =
                json!([{"id": "proton", "type": "proton", "source": "system", "min": "10.0"}]);
        }
        put(&dir, "play.json", m.to_string().as_bytes());
        let checked = validate_folder(&dir);
        assert_eq!(multiarch_warnings(&checked).len(), n, "{name}");
    }
}
