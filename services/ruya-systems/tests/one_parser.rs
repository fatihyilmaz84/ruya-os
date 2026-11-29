//! There is exactly one reader of `/usr/share/ruyaos/systems.toml` (RUY-1295): this crate. A
//! second one would let `ruya-gamedata` and `ruya-platform` disagree about which systems exist.
//! Two rules hold it: no other crate that uses `ruya-systems` can parse TOML (no `toml`
//! dependency), and the path of the file is code in this crate only.

use std::fs;
use std::path::{Path, PathBuf};

fn services() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("services folder")
        .to_path_buf()
}

/// Every crate folder of the workspace but this one.
fn other_crates() -> Vec<PathBuf> {
    let mut crates: Vec<PathBuf> = fs::read_dir(services())
        .expect("services folder")
        .filter_map(Result::ok)
        .map(|e| e.path())
        .filter(|p| p.join("Cargo.toml").is_file() && !p.ends_with("ruya-systems"))
        .collect();
    crates.sort();
    crates
}

fn rust_files(dir: &Path, out: &mut Vec<PathBuf>) {
    for entry in fs::read_dir(dir).into_iter().flatten().flatten() {
        let path = entry.path();
        if path.is_dir() {
            rust_files(&path, out);
        } else if path.extension().is_some_and(|e| e == "rs") {
            out.push(path);
        }
    }
}

/// The lines of the crate's Cargo.toml that name a dependency, as `name`.
fn dependencies(manifest: &str) -> Vec<String> {
    manifest
        .lines()
        .filter_map(|l| l.split_once('=').map(|(name, _)| name.trim().to_owned()))
        .collect()
}

#[test]
fn a_crate_that_uses_the_systems_crate_cannot_parse_toml_itself() {
    let mut users = 0;
    for dir in other_crates() {
        let manifest = fs::read_to_string(dir.join("Cargo.toml")).expect("manifest");
        let deps = dependencies(&manifest);
        if deps.iter().any(|d| d == "ruya-systems") {
            users += 1;
            assert!(
                !deps.iter().any(|d| d == "toml"),
                "{} uses ruya-systems and depends on toml: a second parser?",
                dir.display()
            );
        }
    }
    assert!(users >= 2, "ruya-gamedata and ruya-platform: {users}");
}

#[test]
fn the_path_of_the_systems_file_is_code_in_this_crate_only() {
    let path = "/usr/share/ruyaos/systems.toml";
    let own = fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("src/lib.rs"))
        .expect("lib.rs");
    assert!(own.contains(&format!("\"{path}\"")), "SYSTEMS_FILE is here");
    for dir in other_crates() {
        let mut files = Vec::new();
        rust_files(&dir, &mut files);
        for file in files {
            let text = fs::read_to_string(&file).expect("source");
            let code = text.lines().any(|l| {
                let l = l.trim_start();
                !l.starts_with("//") && l.contains(path)
            });
            assert!(!code, "{} names {path}: use ruya_systems", file.display());
        }
    }
}
