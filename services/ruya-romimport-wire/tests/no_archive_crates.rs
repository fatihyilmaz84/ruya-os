//! `ruya-gamedata` reads the import helper's wire through this crate and must not link the
//! helper's archive crates or hashers (RUY-1475, from the RUY-1384 review): this crate's whole
//! dependency tree, as `Cargo.lock` records it, holds none of them. The helper's own tree does
//! (the check would hold nothing if it could not see them).

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

/// What the helper pulls in to unpack and hash.
const ARCHIVE_STACK: [&str; 6] = [
    "sevenz-rust2",
    "lzma-rust2",
    "ruya-play-format",
    "sha1",
    "md-5",
    "crc32fast",
];

/// Each package of the lock file with the names of its dependencies (every version merged: the
/// check is about names).
fn lock() -> BTreeMap<String, BTreeSet<String>> {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../Cargo.lock");
    let text = std::fs::read_to_string(path).expect("services/Cargo.lock");
    let mut packages: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    let mut name = String::new();
    let mut in_deps = false;
    for line in text.lines().map(str::trim) {
        if line == "[[package]]" {
            in_deps = false;
        } else if let Some(n) = line.strip_prefix("name = ") {
            name = n.trim_matches('"').to_owned();
            packages.entry(name.clone()).or_default();
        } else if line == "dependencies = [" {
            in_deps = true;
        } else if in_deps && line == "]" {
            in_deps = false;
        } else if in_deps {
            // `"name"` or `"name version"`, with a trailing comma.
            let dep = line.trim_end_matches(',').trim_matches('"');
            let dep = dep.split(' ').next().unwrap_or_default().to_owned();
            packages.entry(name.clone()).or_default().insert(dep);
        }
    }
    packages
}

fn tree(lock: &BTreeMap<String, BTreeSet<String>>, root: &str) -> BTreeSet<String> {
    let mut seen = BTreeSet::new();
    let mut todo = vec![root.to_owned()];
    while let Some(p) = todo.pop() {
        if seen.insert(p.clone()) {
            todo.extend(lock.get(&p).into_iter().flatten().cloned());
        }
    }
    seen
}

#[test]
fn the_wire_links_no_archive_crate_or_hasher() {
    let lock = lock();
    let wire = tree(&lock, "ruya-romimport-wire");
    assert!(
        wire.contains("ruya-seqpacket"),
        "the walk reaches the dependencies: {wire:?}"
    );
    for name in ARCHIVE_STACK {
        assert!(!wire.contains(name), "ruya-romimport-wire pulls in {name}");
    }
    // The helper does, so the walk would see them.
    let helper = tree(&lock, "ruya-romimport");
    for name in ARCHIVE_STACK {
        assert!(helper.contains(name), "the helper's tree lacks {name}");
    }
}
