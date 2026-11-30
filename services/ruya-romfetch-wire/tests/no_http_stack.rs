//! `ruya-gamedata` reads the helper's table and reply through this crate and must not link the
//! helper's HTTPS stack (RUY-1423, from the RUY-1417 review): this crate's whole dependency tree,
//! as `Cargo.lock` records it, holds no HTTP or TLS crate. The helper's own tree does (the
//! check would hold nothing if it could not see them).

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

/// The network crates the helper pulls in (ADR-048 A14.6).
const HTTP_STACK: [&str; 5] = ["ureq", "ureq-proto", "rustls", "rustls-webpki", "ring"];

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
fn the_wire_links_no_http_or_tls_crate() {
    let lock = lock();
    let wire = tree(&lock, "ruya-romfetch-wire");
    assert!(
        wire.contains("ruya-seqpacket"),
        "the walk reaches the dependencies: {wire:?}"
    );
    for name in HTTP_STACK {
        assert!(!wire.contains(name), "ruya-romfetch-wire pulls in {name}");
    }
    // The helper does, so the walk would see them.
    let helper = tree(&lock, "ruya-romfetch");
    for name in HTTP_STACK {
        assert!(helper.contains(name), "the helper's tree lacks {name}");
    }
}
