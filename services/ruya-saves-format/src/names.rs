//! The names of the saves: a game's and a slot's folder, an id in a slot, a file of a version.

use crate::limits::{MAX_DEPTH, MAX_PATH_BYTES};

fn all(s: &str, max: usize, ok: impl Fn(u8) -> bool) -> bool {
    !s.is_empty() && s.len() <= max && s.bytes().all(ok)
}

/// A folder's name: `[a-z0-9][a-z0-9._-]*`, so never `.`, `..`, a path or something hidden.
fn folder(s: &str, max: usize) -> bool {
    all(
        s,
        max,
        |b| matches!(b, b'a'..=b'z' | b'0'..=b'9' | b'.' | b'_' | b'-'),
    ) && !s.starts_with(['.', '_', '-'])
}

/// The `<game>` of a slot: `main`, the app's own id, or `rom-<sha1>`.
pub fn valid_game(s: &str) -> bool {
    folder(s, 64)
}

/// The `<slot>` of a slot.
pub fn valid_slot(s: &str) -> bool {
    folder(s, 32)
}

/// A `compat` or a `format_id`.
pub fn valid_compat(s: &str) -> bool {
    all(s, 64, |b| {
        b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'+' | b'-')
    })
}

/// A `system` as the slot format has it. (`ruya_ids::valid_system_id` also refuses the console's
/// reserved words; to the format those are ordinary names of a system nobody has.)
pub fn valid_system(s: &str) -> bool {
    all(s, 32, |b| matches!(b, b'a'..=b'z' | b'0'..=b'9' | b'_'))
}

/// The path of a file in a version, below `data` or `config`: names joined by `/`, none empty, `.` or
/// `..`, no NUL, at most [`MAX_DEPTH`] folders and [`MAX_PATH_BYTES`] bytes. Any other character is the
/// game's to use, so a path is data wherever it is shown.
pub fn valid_path(path: &str) -> bool {
    path.len() <= MAX_PATH_BYTES
        && !path.contains('\0')
        && path.split('/').count() <= MAX_DEPTH + 1
        && path
            .split('/')
            .all(|name| !matches!(name, "" | "." | "..") && name.len() <= 255)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_folder_name_is_never_a_path_or_hidden() {
        for ok in ["main", "7", "rom-8934c0", "a.b_c-d", &"x".repeat(32)] {
            assert!(valid_game(ok) && valid_slot(ok), "{ok}");
        }
        assert!(valid_game(&"x".repeat(64)) && !valid_slot(&"x".repeat(33)));
        for bad in [
            "",
            ".",
            "..",
            ".x",
            "-x",
            "_x",
            "a/b",
            "A",
            "é",
            "a b",
            "a\0",
            &"x".repeat(65),
        ] {
            assert!(!valid_game(bad) && !valid_slot(bad), "{bad:?}");
        }
    }

    #[test]
    fn a_path_stays_below_its_root() {
        let deep = vec!["d"; MAX_DEPTH + 1].join("/");
        for ok in ["f", "saves/main/slot1/data-7", ".hidden", "a b\n", &deep] {
            assert!(valid_path(ok), "{ok:?}");
        }
        for bad in [
            "",
            "/f",
            "f/",
            "a//b",
            "..",
            "a/../b",
            "./a",
            "a\0b",
            &format!("{deep}/x"),
            &"x".repeat(256),
        ] {
            assert!(!valid_path(bad), "{bad:?}");
        }
    }
}
