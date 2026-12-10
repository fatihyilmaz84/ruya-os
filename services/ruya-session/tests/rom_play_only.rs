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

/// The non-test code lines of every `src/*.rs`: (file name, line).
fn code_lines() -> Vec<(String, String)> {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("src");
    let mut out = Vec::new();
    for entry in std::fs::read_dir(&dir).expect("src folder") {
        let path = entry.expect("src entry").path();
        if path.extension().is_some_and(|e| e == "rs") {
            let name = path.file_name().unwrap().to_string_lossy().into_owned();
            let text = std::fs::read_to_string(&path).expect("source file");
            for line in non_test(&text).lines() {
                if !line.trim_start().starts_with("//") {
                    out.push((name.clone(), line.to_owned()));
                }
            }
        }
    }
    out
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
    let dbus = non_test(&dbus);
    let arms: Vec<&str> = dbus
        .lines()
        .filter(|l| l.contains("ItemId::Rom"))
        .map(str::trim)
        .collect();
    assert_eq!(
        arms,
        ["Some(ItemId::Rom(entry)) => self.launch_rom(entry, profile, connection).await,"],
        "dbus.rs names a ROM item in one place only: the LaunchItem arm that is launch_rom"
    );
    let launch_rom = block(dbus, "async fn launch_rom(");
    for needed in [
        "RomLauncher {",
        "ask_play_with(connection, profile, &rom_item(entry))",
    ] {
        assert!(
            launch_rom.contains(needed),
            "launch_rom asks Library1 through the RomLauncher: {needed:?} is missing from\n{launch_rom}"
        );
    }
    assert!(
        !launch_rom.contains("launch_item(") && !launch_rom.contains("launch_app("),
        "launch_rom starts nothing itself:\n{launch_rom}"
    );
}

#[test]
fn session_launch_item_has_two_callers_and_the_rom_one_follows_decide() {
    let mut calls: Vec<(String, String)> = code_lines()
        .into_iter()
        .filter(|(_, l)| l.contains("launch_item(") && !l.contains("fn launch_item("))
        .map(|(f, l)| (f, l.trim().to_owned()))
        .collect();
    calls.sort();
    let flatpak = "self.launch_item(app_id, &flatpak_item(app_id), profile, unix, launch_args)";
    let rom = "lock(self.session).launch_item(&app, &rom_item(entry), profile, unix, &launch_args)";
    assert_eq!(
        calls,
        [
            ("rom_play.rs".to_owned(), rom.to_owned()),
            ("session.rs".to_owned(), flatpak.to_owned())
        ],
        "Session::launch_item is called from the Flatpak launch and from RomLauncher only"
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
        .expect("RomLauncher::launch takes the app from decide's answer; a refusal returns");
    let started = flat
        .find(".launch_item(")
        .expect("RomLauncher::launch starts the run");
    assert!(
        decided < started,
        "the app is decided before the run starts: {flat}"
    );
    assert_eq!(
        flat.matches("let app").count(),
        1,
        "the app comes from `decide` only: {flat}"
    );
}

#[test]
fn only_the_launcher_and_the_ask_make_a_rom_item() {
    let mut users: Vec<String> = code_lines()
        .into_iter()
        .filter(|(_, l)| l.contains("rom_item("))
        .map(|(f, _)| f)
        .collect();
    users.sort();
    users.dedup();
    assert_eq!(
        users,
        ["dbus.rs", "rom_play.rs"],
        "a ROM item is made where Play of a ROM asks Library1 and starts the run, nowhere else"
    );
}
