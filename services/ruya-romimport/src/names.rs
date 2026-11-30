//! The rules for the names of what is imported: a path on the drive (the walk's names) and the
//! path of an archive entry (somebody else's string), ADR-048 A11 point 5. A name is a plain name
//! by the one rule (`ruya_fs::valid_file_name` and `ruya_ids::plain_text`); a hidden name (a `.`
//! first: `.Trashes`, macOS's `._x`) is skipped without a problem, because it is no game.

use crate::limits::{MAX_DEPTH, MAX_NAME, MAX_PATH};
use crate::problem::Problem;

/// A path whose names pass: plain, or with a hidden name in it (skipped).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Names {
    Plain,
    Hidden,
}

/// The rule for a path given as its names, the root first: no empty name, `.` or `..`
/// ([`Problem::UnsafePath`]); a hidden name makes it [`Names::Hidden`]; no name over
/// [`MAX_NAME`] bytes and no path over [`MAX_PATH`] ([`Problem::PathTooLong`]); at most
/// [`MAX_DEPTH`] folders above the last name ([`Problem::TooDeep`]); every name plain
/// ([`Problem::BadName`]).
pub fn check(parts: &[&str]) -> Result<Names, Problem> {
    if parts.is_empty()
        || parts
            .iter()
            .any(|p| p.is_empty() || *p == "." || *p == "..")
    {
        return Err(Problem::UnsafePath);
    }
    if parts.iter().any(|p| p.starts_with('.')) {
        return Ok(Names::Hidden);
    }
    let len = parts.iter().map(|p| p.len()).sum::<usize>() + parts.len() - 1;
    if len > MAX_PATH || parts.iter().any(|p| p.len() > MAX_NAME) {
        return Err(Problem::PathTooLong);
    }
    if parts.len() - 1 > MAX_DEPTH {
        return Err(Problem::TooDeep);
    }
    if !parts
        .iter()
        .all(|p| ruya_fs::valid_file_name(p) && ruya_ids::plain_text(p))
    {
        return Err(Problem::BadName);
    }
    Ok(Names::Plain)
}

/// An archive entry's path: its names (split at `/` and at `\`, which Windows tools write) and
/// whether it names a folder (a trailing separator). Absolute paths and a drive letter
/// (`C:`) first are [`Problem::UnsafePath`]; the names then pass [`check`].
pub fn archive_parts(name: &str) -> Result<(Vec<&str>, Names, bool), Problem> {
    if name.len() > MAX_PATH {
        return Err(Problem::PathTooLong);
    }
    if name.starts_with(['/', '\\']) || drive_letter(name) {
        return Err(Problem::UnsafePath);
    }
    let (body, folder) = match name.strip_suffix(['/', '\\']) {
        Some(body) => (body, true),
        None => (name, false),
    };
    let parts: Vec<&str> = body.split(['/', '\\']).collect();
    let names = check(&parts)?;
    Ok((parts, names, folder))
}

/// `C:` or `c:` first: a Windows drive.
fn drive_letter(name: &str) -> bool {
    let b = name.as_bytes();
    b.len() >= 2 && b[0].is_ascii_alphabetic() && b[1] == b':'
}

/// Somebody else's path as the job record may show it: every character `ruya_ids::plain_text`
/// refuses becomes `?`, and it is cut to [`MAX_PATH`] bytes. The one form in which a name of the
/// drive leaves the helper outside an entry; nothing of it is logged.
pub fn shown(path: &str) -> String {
    let mut out = String::new();
    for c in path.chars() {
        let c = if ruya_ids::plain_char(c) { c } else { '?' };
        if out.len() + c.len_utf8() > MAX_PATH {
            break;
        }
        out.push(c);
    }
    out
}

/// The last `.`-separated part of a name, lower-cased (`Game.CUE` is `cue`); none without a dot.
pub fn extension(name: &str) -> Option<String> {
    let (stem, ext) = name.rsplit_once('.')?;
    (!stem.is_empty() && !ext.is_empty()).then(|| ext.to_ascii_lowercase())
}

/// Whether the name is an archive the helper unpacks (`zip`, `7z`, by its extension).
pub fn archive_kind(name: &str) -> Option<ArchiveKind> {
    match extension(name)?.as_str() {
        "zip" => Some(ArchiveKind::Zip),
        "7z" => Some(ArchiveKind::SevenZ),
        _ => None,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ArchiveKind {
    Zip,
    SevenZ,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_plain_path_passes_and_a_hidden_one_is_skipped() {
        assert_eq!(check(&["roms", "Game (USA).nes"]), Ok(Names::Plain));
        assert_eq!(check(&["roms", ".Trashes", "x"]), Ok(Names::Hidden));
        assert_eq!(check(&["._Game.nes"]), Ok(Names::Hidden));
    }

    #[test]
    fn dots_and_empty_names_are_unsafe() {
        for parts in [&["..", "x"][..], &["a", ".", "b"], &["a", "", "b"], &[]] {
            assert_eq!(check(parts), Err(Problem::UnsafePath), "{parts:?}");
        }
    }

    #[test]
    fn length_and_depth_are_capped() {
        let long = "n".repeat(MAX_NAME + 1);
        assert_eq!(check(&[long.as_str()]), Err(Problem::PathTooLong));
        let name = "n".repeat(MAX_NAME);
        assert_eq!(check(&[name.as_str()]), Ok(Names::Plain));
        // Four names of 255 and three slashes are 1023 bytes; a fifth is over.
        let four = [name.as_str(); 4];
        assert_eq!(check(&four), Ok(Names::Plain));
        let five = [name.as_str(); 5];
        assert_eq!(check(&five), Err(Problem::PathTooLong));
        let deep: Vec<&str> = std::iter::repeat("d").take(MAX_DEPTH + 1).collect();
        assert_eq!(check(&deep), Ok(Names::Plain), "16 folders and the file");
        let deeper: Vec<&str> = std::iter::repeat("d").take(MAX_DEPTH + 2).collect();
        assert_eq!(check(&deeper), Err(Problem::TooDeep));
    }

    #[test]
    fn control_characters_and_overrides_are_bad_names() {
        assert_eq!(check(&["a\u{7}b"]), Err(Problem::BadName));
        assert_eq!(check(&["evil\u{202e}sen.bin"]), Err(Problem::BadName));
        assert_eq!(check(&["a\\b"]), Err(Problem::BadName));
    }

    #[test]
    fn archive_paths_are_split_and_absolute_ones_refused() {
        assert_eq!(
            archive_parts("dir/Game.cue"),
            Ok((vec!["dir", "Game.cue"], Names::Plain, false))
        );
        assert_eq!(
            archive_parts("dir\\sub\\"),
            Ok((vec!["dir", "sub"], Names::Plain, true))
        );
        for bad in [
            "/etc/passwd",
            "\\x",
            "C:x.bin",
            "c:\\x.bin",
            "../x",
            "a/../../x",
            "a//b",
            "./x",
        ] {
            assert_eq!(archive_parts(bad), Err(Problem::UnsafePath), "{bad}");
        }
        assert_eq!(
            archive_parts(&"a".repeat(MAX_PATH + 1)),
            Err(Problem::PathTooLong)
        );
    }

    #[test]
    fn shown_replaces_what_is_not_plain() {
        assert_eq!(shown("a\u{1b}[31mb\u{202e}c"), "a?[31mb?c");
        assert_eq!(shown(&"é".repeat(MAX_PATH)).len(), MAX_PATH);
    }

    #[test]
    fn extensions_and_archives() {
        assert_eq!(extension("Game.CUE").as_deref(), Some("cue"));
        assert_eq!(extension("noext"), None);
        assert_eq!(extension(".cue"), None);
        assert_eq!(archive_kind("A.ZIP"), Some(ArchiveKind::Zip));
        assert_eq!(archive_kind("a.7z"), Some(ArchiveKind::SevenZ));
        assert_eq!(archive_kind("a.rar"), None);
    }
}
