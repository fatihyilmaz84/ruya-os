//! The names of the saves: a game's and a slot's folder, an id in a slot, a file of a version.

use ruya_ids::valid_entry_id;

use crate::limits::{MAX_DEPTH, MAX_NUMBER, MAX_PATH_BYTES};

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

/// The name of a version: its number `n`, then a random entry id. It is the version's id and the name of
/// its folder, so the order of versions needs no manifest.
pub fn version_name(n: u64, id: &str) -> String {
    format!("{n}-{id}")
}

/// The number in a version's name; `None` when `name` is not what [`version_name`] makes.
pub fn version_number(name: &str) -> Option<u64> {
    let (number, id) = name.split_once('-')?;
    let n = number.parse().ok()?;
    let valid = (1..=MAX_NUMBER).contains(&n) && valid_entry_id(id);
    // No sign and no leading zero: one version has one name.
    (valid && version_name(n, id) == name).then_some(n)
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
    fn a_version_has_one_name() {
        let id = "0123456789abcdef".repeat(2);
        for n in [1, 7, 10, MAX_NUMBER] {
            assert_eq!(version_number(&version_name(n, &id)), Some(n));
        }
        let capitals = id.to_uppercase();
        for bad in [
            id.clone(),
            format!("-{id}"),
            format!("0-{id}"),
            format!("07-{id}"),
            format!("+7-{id}"),
            format!("-7-{id}"),
            format!(" 7-{id}"),
            format!("7-{id}0"),
            format!("7-{id}/.."),
            format!("7--{id}"),
            format!("7-{capitals}"),
            format!("7-../../{id}"),
            format!("{}-{id}", MAX_NUMBER + 1),
            format!("{}0-{id}", u64::MAX),
            "7-".to_owned(),
            "7".to_owned(),
            String::new(),
        ] {
            assert_eq!(version_number(&bad), None, "{bad:?}");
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
