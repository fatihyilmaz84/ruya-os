//! The one walker of `Cargo.lock` for the tests that keep a heavy crate out of a wire crate's
//! dependency tree (`ruya-romfetch-wire`: no HTTP stack, RUY-1423; `ruya-romimport-wire`: no
//! archive crate or hasher, RUY-1475). A dev-dependency of those crates, with no dependencies of
//! its own.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

/// Each package of the lock file with the names of its dependencies (every version merged: the
/// checks are about names).
fn packages(lock: &str) -> BTreeMap<String, BTreeSet<String>> {
    let mut packages: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    let mut name = String::new();
    let mut in_deps = false;
    for line in lock.lines().map(str::trim) {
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

/// The names of `root` and of everything it depends on, through `Cargo.lock` in `workspace`.
pub fn lock_tree(workspace: &Path, root: &str) -> BTreeSet<String> {
    let text = std::fs::read_to_string(workspace.join("Cargo.lock")).expect("Cargo.lock");
    let lock = packages(&text);
    let mut seen = BTreeSet::new();
    let mut todo = vec![root.to_owned()];
    while let Some(p) = todo.pop() {
        if seen.insert(p.clone()) {
            todo.extend(lock.get(&p).into_iter().flatten().cloned());
        }
    }
    seen
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_tree_follows_dependencies_by_name_and_stops_at_leaves() {
        let lock = "[[package]]\nname = \"a\"\nversion = \"1\"\ndependencies = [\n \"b 0.1.0\",\n \"c\",\n]\n\n\
                    [[package]]\nname = \"b\"\nversion = \"0.1.0\"\ndependencies = [\n \"c\",\n]\n\n\
                    [[package]]\nname = \"c\"\nversion = \"2\"\n\n[[package]]\nname = \"d\"\nversion = \"1\"\n";
        let p = packages(lock);
        assert_eq!(p["a"], BTreeSet::from(["b".to_owned(), "c".to_owned()]));
        assert!(p["c"].is_empty() && p.contains_key("d"));
    }
}
