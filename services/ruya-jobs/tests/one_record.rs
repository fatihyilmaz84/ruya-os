//! RUY-1312: the served v2 job record is built in one place, `ruya_jobs::record`. A service that
//! builds its own copy again writes the record's keys as string literals; this scans the sources
//! of every service for the keys only the job record has and fails on one outside ruya-jobs. A
//! read of a served record by its key (`record["position"]`, in a test) is not a copy and passes.

use std::fs;
use std::path::{Path, PathBuf};

/// The keys of the job record no other record or file of the services uses. The keys it shares
/// with other records (`id`, `kind`, `state`, `path`, ...) and the ones ruya-update's kept job
/// file still writes (`bytes_done`, `bytes_total`: that file is RUY-1330's) are not scanned, nor is
/// `position`: Saves1's job is a record of its own with that key, which ruya-platform's door names
/// (RUY-2208). A copy of the whole record still shows in the three here.
const KEYS: [&str; 3] = ["rate_bps", "eta_s", "resumable"];

fn rust_files(dir: &Path, out: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            rust_files(&path, out);
        } else if path.extension().is_some_and(|e| e == "rs") {
            out.push(path);
        }
    }
}

/// `file:line: key` of every served key literal in `text` that is not an index read.
fn hits(file: &str, text: &str) -> Vec<String> {
    let mut found = Vec::new();
    for (n, line) in text.lines().enumerate() {
        for key in KEYS {
            let literal = format!("\"{key}\"");
            let read = format!("[{literal}]");
            if line.replace(&read, "").contains(&literal) {
                found.push(format!("{file}:{}: {key}", n + 1));
            }
        }
    }
    found
}

#[test]
fn no_service_builds_the_job_record_itself() {
    let services = Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("ruya-jobs sits in services/")
        .to_path_buf();
    let mut files = Vec::new();
    let mut crates = 0;
    for entry in fs::read_dir(&services).expect("services/ reads").flatten() {
        let src = entry.path().join("src");
        if entry.file_name() == "ruya-jobs" || !src.is_dir() {
            continue;
        }
        crates += 1;
        rust_files(&src, &mut files);
    }
    assert!(crates > 10, "only {crates} crates found under {services:?}");
    let mut found = Vec::new();
    for file in &files {
        let text = fs::read_to_string(file).unwrap_or_default();
        let name = file
            .strip_prefix(&services)
            .unwrap_or(file)
            .to_string_lossy()
            .replace('\\', "/");
        found.extend(hits(&name, &text));
    }
    assert!(
        found.is_empty(),
        "the served job record is built by ruya_jobs::record (JobRecord::dict), not here:\n{}",
        found.join("\n")
    );
}

#[test]
fn the_scan_finds_a_copy_and_passes_a_read() {
    let copy =
        "        (\"rate_bps\", Value::from(0u64)),\n        (\"eta_s\", Value::from(0u32)),";
    assert_eq!(hits("x.rs", copy), ["x.rs:1: rate_bps", "x.rs:2: eta_s"]);
    assert!(hits("x.rs", "assert_eq!(&*record[\"eta_s\"], &v);").is_empty());
}
