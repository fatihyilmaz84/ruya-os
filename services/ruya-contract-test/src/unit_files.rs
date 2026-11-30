//! Test helper (RUY-1389): read a file of the repository and assert on a systemd unit's keys.
//!
//! The `tests/units.rs` of a service check that the image's units agree with the crate (a socket
//! path, a user, a limit). They all read a unit or drop-in from the repository and ask for one key
//! that must be set exactly once; the three readers live here, once.

use std::path::PathBuf;

/// The text of `rel`, a path from the repository root (`image/rootfs/...`).
pub fn repo_file(rel: &str) -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join(rel);
    std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
}

/// Every value of `key=` in a unit, in order. A comment never matches: it starts with `#`, a
/// key does not.
pub fn values(text: &str, key: &str) -> Vec<String> {
    text.lines()
        .map(str::trim)
        .filter_map(|l| l.strip_prefix(key)?.strip_prefix('='))
        .map(|v| v.trim().to_owned())
        .collect()
}

/// The value of `key=`, which must be set exactly once.
pub fn one(text: &str, key: &str) -> String {
    let v = values(text, key);
    assert_eq!(v.len(), 1, "{key}= must be set exactly once: {v:?}");
    v[0].clone()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn values_skip_comments_and_other_keys_and_trim_the_value() {
        let text = "[Service]\n#Key=no\n  Key= a \nOther=b\nKey=c\nKeyLong=d\n";
        assert_eq!(values(text, "Key"), ["a", "c"]);
        assert_eq!(values(text, "Missing"), Vec::<String>::new());
    }

    #[test]
    fn one_returns_the_single_value() {
        assert_eq!(one("A=1\nB=2\n", "B"), "2");
    }

    #[test]
    #[should_panic(expected = "must be set exactly once")]
    fn one_refuses_a_key_set_twice() {
        one("A=1\nA=2\n", "A");
    }

    #[test]
    #[should_panic(expected = "must be set exactly once")]
    fn one_refuses_a_missing_key() {
        one("A=1\n", "B");
    }

    #[test]
    fn repo_file_reads_from_the_repository_root() {
        assert!(repo_file("CLAUDE.md").contains("RuyaOS"));
    }
}
