//! RUY-1421 (the architect's check 2, lead-60): a ROM item (`rom:<entry-id>`) is launched through
//! Library1's `PlayWith` and nothing else (ADR-048 A13.3, as amended by lead-63).
//!
//! `rom_play.rs` unit-tests the rule itself (`decide`: only a choice the player stored launches).
//! What those tests cannot see is a second road around it: a new call of `Session::launch_item`
//! with a ROM item, or a `LaunchItem` arm for a ROM that does not ask Library1. This reads the
//! service's own non-test source (the text before `#[cfg(test)]`, comments left out) and holds the
//! shape of the one road:
//!
//! - `LaunchItem`'s `ItemId::Rom` arm is `launch_rom`, which builds a `RomLauncher` and asks
//!   `ask_play_with`; no other code of `dbus.rs` names `ItemId::Rom`;
//! - `Session::launch_item` is called from exactly two places: the Flatpak `launch` (with
//!   `flatpak_item`) and `RomLauncher::launch`, after `decide` has made the app;
//! - `rom_item(` (the only maker of a ROM item) is used by `rom_play.rs` and `dbus.rs` only.

use std::path::PathBuf;

use ruya_contract_test::unit_files::repo_file;

/// What to do when a test below fails on a harmless edit.
const UPDATE: &str = concat!(
    "rename or reflow: update the expected text here; ",
    "a new road for a ROM item must go through RomLauncher::launch/decide"
);

/// The non-test code of every `src/*.rs` with comments left out and white space collapsed (a
/// rustfmt reflow or a renamed local must not matter): (file name, text).
fn sources() -> Vec<(String, String)> {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("src");
    let mut out = Vec::new();
    for entry in std::fs::read_dir(&dir).expect("src folder") {
        let path = entry.expect("src entry").path();
        if path.extension().is_some_and(|e| e == "rs") {
            let name = path.file_name().unwrap().to_string_lossy().into_owned();
            let text = std::fs::read_to_string(&path).expect("source file");
            out.push((name, code_only(&text)));
        }
    }
    out.sort();
    out
}

/// The text before the first test module, comment lines out, white space collapsed.
fn code_only(text: &str) -> String {
    non_test(text)
        .lines()
        .filter(|l| !l.trim_start().starts_with("//"))
        .collect::<Vec<_>>()
        .join(" ")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

/// The `len` characters of `text` that follow the first `needle` (the call's arguments).
fn after(text: &str, needle: &str, len: usize) -> String {
    let at = text.find(needle).expect("the call is there") + needle.len();
    text[at..].chars().take(len).collect()
}

/// A file's text before its first test module.
fn non_test(text: &str) -> &str {
    text.split("\n#[cfg(test)]").next().unwrap()
}

/// The code of the function or arm that starts at `from` in `text`, up to the first closing brace
/// line at the indentation of `from`'s line (the end of the block).
fn block<'a>(text: &'a str, from: &str) -> &'a str {
    let start = text
        .find(from)
        .unwrap_or_else(|| panic!("{from:?} is not in the source"));
    let line_start = text[..start].rfind('\n').map_or(0, |i| i + 1);
    let indent = text[line_start..].len() - text[line_start..].trim_start().len();
    let mut end = text.len();
    let mut pos = text[start..]
        .find('\n')
        .map_or(text.len(), |i| start + i + 1);
    while pos < text.len() {
        let rest = &text[pos..];
        let line_len = rest.find('\n').map_or(rest.len(), |i| i + 1);
        let line = &rest[..line_len];
        let lead = line.len() - line.trim_start().len();
        if lead == indent && line.trim_start().starts_with('}') {
            end = pos + line_len;
            break;
        }
        pos += line_len;
    }
    &text[line_start..end]
}

#[test]
fn launch_item_for_a_rom_is_launch_rom_which_asks_library1() {
    let dbus = repo_file("services/ruya-session/src/dbus.rs");
    let flat = code_only(&dbus);
    assert_eq!(
        flat.matches("ItemId::Rom").count(),
        1,
        "dbus.rs names a ROM item in one place only, LaunchItem's arm: {UPDATE}"
    );
    assert!(
        after(&flat, "ItemId::Rom", 80).contains("self.launch_rom("),
        "LaunchItem's ROM arm is launch_rom: {UPDATE}"
    );
    let launch_rom = block(non_test(&dbus), "async fn launch_rom(");
    let launch_rom = launch_rom.split_whitespace().collect::<Vec<_>>().join(" ");
    for needed in ["RomLauncher {", "ask_play_with(", "&rom_item("] {
        assert!(
            launch_rom.contains(needed),
            "launch_rom asks Library1 through the RomLauncher, {needed:?} is missing ({UPDATE}):
{launch_rom}"
        );
    }
    assert!(
        !launch_rom.contains("launch_item(") && !launch_rom.contains("launch_app("),
        "launch_rom starts nothing itself ({UPDATE}):
{launch_rom}"
    );
}

#[test]
fn session_launch_item_has_two_callers_and_the_rom_one_follows_decide() {
    let mut callers: Vec<(String, String)> = Vec::new();
    for (file, text) in sources() {
        let n = text.matches(".launch_item(").count();
        assert!(
            n <= 1,
            "{file} calls launch_item {n} times, one call per file ({UPDATE})"
        );
        if n == 1 {
            callers.push((file, after(&text, ".launch_item(", 80)));
        }
    }
    let files: Vec<&str> = callers.iter().map(|(f, _)| f.as_str()).collect();
    assert_eq!(
        files,
        ["rom_play.rs", "session.rs"],
        "Session::launch_item is called from RomLauncher and the Flatpak launch only ({UPDATE})"
    );
    assert!(
        callers[0].1.contains("&rom_item(") && callers[0].1.contains("&app"),
        "RomLauncher passes the decided `app` and a ROM item ({UPDATE}): {}",
        callers[0].1
    );
    assert!(
        callers[1].1.contains("&flatpak_item("),
        "the Flatpak launch passes a Flatpak item ({UPDATE}): {}",
        callers[1].1
    );
    // In RomLauncher::launch the app is the answer of `decide` and nothing else.
    let play = repo_file("services/ruya-session/src/rom_play.rs");
    let launch = block(non_test(&play), "pub async fn launch<R, RF>(");
    let flat = launch.split_whitespace().collect::<Vec<_>>().join(" ");
    let decided = flat
        .find(concat!(
            "let app = match decide(ask_within(self.limit, play_with).await) { ",
            "Ok(app) => app, Err(status) => return (status, String::new()), };"
        ))
        .unwrap_or_else(|| {
            panic!("RomLauncher::launch takes the app from decide's answer ({UPDATE}): {flat}")
        });
    let started = flat
        .find(".launch_item(")
        .unwrap_or_else(|| panic!("RomLauncher::launch starts the run ({UPDATE}): {flat}"));
    assert!(
        decided < started,
        "the app is decided before the run starts ({UPDATE}): {flat}"
    );
    assert_eq!(
        flat.matches("let app =").count(),
        1,
        "the app comes from `decide` only ({UPDATE}): {flat}"
    );
}

#[test]
fn only_the_launcher_and_the_ask_make_a_rom_item() {
    let users: Vec<String> = sources()
        .into_iter()
        .filter(|(_, text)| text.contains("rom_item("))
        .map(|(f, _)| f)
        .collect();
    assert_eq!(
        users,
        ["dbus.rs", "rom_play.rs"],
        "a ROM item is made where Play of a ROM asks Library1 and starts the run, nowhere else ({UPDATE})"
    );
}
