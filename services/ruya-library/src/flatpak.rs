//! Installed Flatpak apps, from the text output of
//! `flatpak list --app --columns=application,name,origin` (tab-separated, no header), of the
//! system installation and of the image's own (`ruyaos`, ADR-048 A15.6).

use crate::catalog::{Item, Kind, Source};

use std::collections::{HashMap, HashSet};
use std::io::Read;
use std::path::{Path, PathBuf};

use quick_xml::events::Event;
use quick_xml::Reader;
use ruya_flatpak::Installation;
use ruya_systems::Systems;

/// Runs `flatpak list` and reads exported desktop entries; a trait so the rest is testable
/// without Flatpak. Each call names the installation (`Installation::System`, or the image's
/// `Installation::Image`): an app's files are read in the installation it was listed from.
pub trait AppLister: Send + Sync {
    /// The raw output of the list command for `installation`; `None` for an installation that is
    /// not there (the image's, on an image without it), which is no error and is not the same as
    /// one that lists no apps (`Listed::complete`).
    fn list(&self, installation: Installation) -> Result<Option<String>, String>;

    /// The text of the exported desktop entry of an application id, if there is one.
    fn desktop_entry(&self, _installation: Installation, _id: &str) -> Option<String> {
        None
    }

    /// The text of the installed appstream metainfo of an application id, if there is one.
    fn metainfo(&self, _installation: Installation, _id: &str) -> Option<String> {
        None
    }
}

/// What a `FixtureLister` answers for one installation.
#[derive(Default)]
struct Fixture {
    list: String,
    desktops: HashMap<String, String>,
    metainfos: HashMap<String, String>,
}

/// Fixed output, for tests and `--session` development.
#[derive(Default)]
pub struct FixtureLister {
    system: Fixture,
    image: Fixture,
}

impl FixtureLister {
    /// The system installation's list; the image's installation is empty until `with_image`.
    pub fn new(list: &str) -> Self {
        FixtureLister {
            system: Fixture {
                list: list.to_owned(),
                ..Fixture::default()
            },
            image: Fixture::default(),
        }
    }

    fn of(&self, installation: Installation) -> &Fixture {
        match installation {
            Installation::System => &self.system,
            Installation::Image => &self.image,
        }
    }

    /// Adds the desktop entry of an application id of the system installation.
    pub fn with_desktop(mut self, id: &str, text: &str) -> Self {
        self.system.desktops.insert(id.to_owned(), text.to_owned());
        self
    }

    /// Adds the appstream metainfo of an application id of the system installation.
    pub fn with_metainfo(mut self, id: &str, text: &str) -> Self {
        self.system.metainfos.insert(id.to_owned(), text.to_owned());
        self
    }

    /// Sets the image installation's list.
    pub fn with_image(mut self, list: &str) -> Self {
        self.image.list = list.to_owned();
        self
    }

    /// Adds the desktop entry of an application id of the image installation.
    pub fn with_image_desktop(mut self, id: &str, text: &str) -> Self {
        self.image.desktops.insert(id.to_owned(), text.to_owned());
        self
    }

    /// Adds the appstream metainfo of an application id of the image installation.
    pub fn with_image_metainfo(mut self, id: &str, text: &str) -> Self {
        self.image.metainfos.insert(id.to_owned(), text.to_owned());
        self
    }
}

impl AppLister for FixtureLister {
    fn list(&self, installation: Installation) -> Result<Option<String>, String> {
        Ok(Some(self.of(installation).list.clone()))
    }

    fn desktop_entry(&self, installation: Installation, id: &str) -> Option<String> {
        self.of(installation).desktops.get(id).cloned()
    }

    fn metainfo(&self, installation: Installation, id: &str) -> Option<String> {
        self.of(installation).metainfos.get(id).cloned()
    }
}

/// True when `flatpak list --installation=<id>` failed because no installation of that id is
/// configured (no `installations.d` file): flatpak says it could not find, or does not know, the
/// installation. The image's installation is optional, so this is no failure.
pub fn installation_missing(stderr: &str) -> bool {
    let text = stderr.to_lowercase();
    text.contains("installation")
        && ["could not find", "unknown", "not found", "no such"]
            .iter()
            .any(|m| text.contains(m))
}

/// The result of one `flatpak list` of `installation`, from its exit status and output: its rows,
/// `None` for an installation that is not there. A failed list of the image's installation that
/// says the installation is missing (`installation_missing`) is that and no failure: it lists no
/// apps, but it is `warn`ed through `log`, with the installation's option and
/// flatpak's own words, because an image that lost its `installations.d` file lists no first-party
/// app and would otherwise say nothing (RUY-1855). One list per installation per scan, so one line
/// per scan. Every other failure is an `Err` (`list_apps` logs it).
pub fn list_result(
    installation: Installation,
    success: bool,
    stdout: &str,
    stderr: &str,
    log: &mut dyn FnMut(&str),
) -> Result<Option<String>, String> {
    if success {
        return Ok(Some(stdout.to_owned()));
    }
    if installation == Installation::Image && installation_missing(stderr) {
        log(&format!(
            "ruya-library: warning: flatpak list {} found no installation, so the image's apps are not listed: {}",
            installation.option(),
            stderr.trim()
        ));
        return Ok(None);
    }
    Err(format!(
        "flatpak list {} failed: {}",
        installation.option(),
        stderr.trim()
    ))
}

#[cfg(target_os = "linux")]
pub struct FlatpakCli;

#[cfg(target_os = "linux")]
impl AppLister for FlatpakCli {
    fn list(&self, installation: Installation) -> Result<Option<String>, String> {
        let out = std::process::Command::new("flatpak")
            // The installation's own option (`--system`, `--installation=ruyaos`), never the user
            // installation: the image serves these two (spec 03 §5), and a user installation of the
            // service's own account would be empty anyway.
            .args(["list", installation.option()])
            .args(["--app", "--columns=application,name,origin"])
            .output()
            .map_err(|e| format!("cannot run flatpak: {e}"))?;
        list_result(
            installation,
            out.status.success(),
            &String::from_utf8_lossy(&out.stdout),
            &String::from_utf8_lossy(&out.stderr),
            &mut |line| eprintln!("{line}"),
        )
    }

    fn desktop_entry(&self, installation: Installation, id: &str) -> Option<String> {
        desktop_entry_in(installation.root(), id)
    }

    fn metainfo(&self, installation: Installation, id: &str) -> Option<String> {
        metainfo_in(installation.root(), id)
    }
}

/// More than this in an app's exported desktop entry or metainfo is not read (the app wrote the
/// file; ADR-048 A13.2 bounds the metainfo read).
pub const MAX_EXPORT_BYTES: u64 = 256 * 1024;

/// The bytes of the regular file at `path`, or `None` when it is not one (a folder, a FIFO, a
/// device), cannot be read or holds more than `max` bytes. A link is followed: the installation's
/// exports are links into the app's deployment, all of it written by Flatpak as root.
/// The file is opened first (non-blocking on Unix, so a FIFO swapped in never blocks the open) and
/// its type checked on the open descriptor, so nothing changes between the check and the read.
pub fn read_capped(path: &Path, max: u64) -> Option<Vec<u8>> {
    let mut options = std::fs::OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NONBLOCK);
    }
    let file = options.open(path).ok()?;
    if !file.metadata().ok()?.is_file() {
        return None;
    }
    let mut bytes = Vec::new();
    file.take(max.saturating_add(1))
        .read_to_end(&mut bytes)
        .ok()?;
    (bytes.len() as u64 <= max).then_some(bytes)
}

/// The text of the first of `paths` that `read_capped` reads (`MAX_EXPORT_BYTES`).
fn first_text(paths: &[PathBuf]) -> Option<String> {
    paths
        .iter()
        .find_map(|p| read_capped(p, MAX_EXPORT_BYTES))
        .map(|b| String::from_utf8_lossy(&b).into_owned())
}

/// An id with a separator would leave the folders below (`valid_app_id` is the full grammar).
fn safe_id(id: &str) -> bool {
    ruya_flatpak::valid_app_id(id)
}

/// The exported desktop entry of app `id` in the installation at `root`.
pub fn desktop_entry_in(root: &Path, id: &str) -> Option<String> {
    if !safe_id(id) {
        return None;
    }
    first_text(&[root
        .join("exports/share/applications")
        .join(format!("{id}.desktop"))])
}

/// The installed metainfo of app `id` in the installation at `root`: Flatpak exports it next to
/// the desktop entry; the app's own files are the fallback (the `current` branch's active
/// deployment).
pub fn metainfo_in(root: &Path, id: &str) -> Option<String> {
    if !safe_id(id) {
        return None;
    }
    first_text(&[
        root.join(format!("exports/share/metainfo/{id}.metainfo.xml")),
        root.join(format!("exports/share/appdata/{id}.appdata.xml")),
        root.join(format!(
            "app/{id}/current/active/files/share/metainfo/{id}.metainfo.xml"
        )),
    ])
}

/// The AppStream custom value of `key` (`<custom><value key="...">text</value></custom>`): its
/// text, unescaped and trimmed, of the first such value; `None` when there is none or the document
/// is not XML up to it.
pub fn metainfo_value(xml: &str, key: &str) -> Option<String> {
    let mut reader = Reader::from_str(xml);
    let mut in_custom = 0usize;
    let mut in_value = false;
    let mut text = String::new();
    loop {
        match reader.read_event().ok()? {
            Event::Start(e) => match e.name().as_ref() {
                b"custom" => in_custom += 1,
                b"value" if in_custom > 0 => {
                    in_value = e.attributes().flatten().any(|a| {
                        a.key.as_ref() == b"key" && a.unescape_value().is_ok_and(|v| v == key)
                    });
                }
                _ => {}
            },
            Event::Text(t) if in_value => text.push_str(&t.unescape().ok()?),
            Event::CData(t) if in_value => text.push_str(std::str::from_utf8(&t).ok()?),
            Event::End(e) => match e.name().as_ref() {
                b"value" if in_value => return Some(text.trim().to_owned()),
                b"custom" => in_custom = in_custom.saturating_sub(1),
                _ => {}
            },
            Event::Eof => return None,
            _ => {}
        }
    }
}

/// The systems an app's metainfo says it plays (`ruya_systems::APPSTREAM_KEY`, validated by
/// `ruya_systems::Systems::declared`); none without a systems file.
pub fn declared_systems(metainfo: &str, systems: Option<&Systems>) -> Vec<String> {
    match (
        systems,
        metainfo_value(metainfo, ruya_systems::APPSTREAM_KEY),
    ) {
        (Some(systems), Some(value)) => systems.declared(&value),
        _ => Vec::new(),
    }
}

/// The value of `key` in the `[Desktop Entry]` group (its first line). Other groups and localized
/// keys (`Name[de]=`) are ignored; text that is not a desktop file has none.
fn entry_value<'a>(desktop: &'a str, key: &str) -> Option<&'a str> {
    let mut in_entry = false;
    for line in desktop.lines().map(str::trim) {
        if line.starts_with('[') {
            in_entry = line == "[Desktop Entry]";
        } else if in_entry {
            if let Some((name, value)) = line.split_once('=') {
                if name.trim() == key {
                    return Some(value.trim());
                }
            }
        }
    }
    None
}

/// True when the desktop entry's `Categories` list contains `category`.
fn has_category(desktop: &str, category: &str) -> bool {
    entry_value(desktop, "Categories")
        .is_some_and(|list| list.split(';').any(|c| c.trim() == category))
}

/// The unlocalized `Name=` of the desktop entry; none when it is empty.
pub fn desktop_name(desktop: &str) -> Option<String> {
    entry_value(desktop, "Name")
        .filter(|name| !name.is_empty())
        .map(str::to_owned)
}

fn unescape(text: &str) -> String {
    text.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}

/// The position of the next opening tag `<tag>` or `<tag attr...>` at or after `from` (not
/// `<tag_other>`, not a self-closing `<tag/>`), and the end of that tag.
fn open_tag(xml: &str, tag: &str, from: usize) -> Option<(usize, usize)> {
    let needle = format!("<{tag}");
    let mut at = from;
    while let Some(found) = xml[at..].find(&needle) {
        let start = at + found;
        let after = start + needle.len();
        let end = after + xml[after..].find('>')?;
        let next = xml[after..].chars().next()?;
        if (next == '>' || next.is_whitespace()) && !xml[..end].ends_with('/') {
            return Some((start, end + 1));
        }
        at = after;
    }
    None
}

/// The unlocalized `<name>` of an appstream metainfo. A `<developer>` block has a `<name>` of its
/// own (who made the app, not what it is called) and is skipped; `<name xml:lang="de">` is a
/// translation and is skipped, while other attributes (`translatable="no"`) are fine. Not an XML
/// parser: a metainfo that is not plain text of this shape gives `None` and the next source is
/// tried.
pub fn metainfo_name(xml: &str) -> Option<String> {
    let mut rest = xml.to_owned();
    while let Some((start, tag_end)) = open_tag(&rest, "developer", 0) {
        match rest[tag_end..].find("</developer>") {
            Some(end) => rest.replace_range(start..tag_end + end + "</developer>".len(), ""),
            None => rest.truncate(start),
        }
    }
    let mut from = 0;
    while let Some((start, tag_end)) = open_tag(&rest, "name", from) {
        from = tag_end;
        if rest[start..tag_end].contains("xml:lang") {
            continue;
        }
        let len = rest[tag_end..].find("</name>")?;
        let name = unescape(rest[tag_end..tag_end + len].trim());
        return Some(name).filter(|n| !n.is_empty());
    }
    None
}

/// What `flatpak list` prints when the app has no appstream name: the last part of the id.
fn is_placeholder(listed: &str, id: &str) -> bool {
    listed.is_empty() || id.rsplit('.').next() == Some(listed)
}

/// The title of an app. `flatpak list` reads the name from the remote's appstream catalog; when
/// that has none (a local or test repository, a sideload) it prints the id's last part, which is
/// no name. Then the app's own exported files are asked, in this order: the desktop entry's
/// `Name=` (every launchable app has one, and it is the name the app calls itself), then the
/// installed metainfo `<name>`; the id is the last resort. A listed name that merely equals the
/// last id part ("Notes" for `org.ruyaos.Notes`) is kept when the files do not say otherwise.
/// Every name is somebody else's text (the remote's catalog, the app's own files), so the result is
/// clipped (`catalog::clip`); a name that is nothing after that falls back to the id.
fn title_of(id: &str, listed: &str, desktop: Option<&str>, metainfo: Option<&str>) -> String {
    let named = if is_placeholder(listed, id) {
        desktop
            .and_then(desktop_name)
            .or_else(|| metainfo.and_then(metainfo_name))
            .unwrap_or_else(|| listed.to_owned())
    } else {
        listed.to_owned()
    };
    crate::catalog::clip(&named).unwrap_or_else(|| id.to_owned())
}

/// The ids of the rows whose origin (third column) is the remote `ruya-play` installs from.
pub fn play_origin_ids(output: &str) -> std::collections::HashSet<String> {
    output
        .lines()
        .filter_map(|line| {
            let mut cols = line.split('\t').map(str::trim);
            let id = cols.next().filter(|id| !id.is_empty())?;
            (cols.nth(1) == Some(ruya_flatpak::PLAY_REMOTE)).then(|| id.to_owned())
        })
        .collect()
}

/// One item per row. A row without an application id is skipped; a missing name falls back to
/// the id (see `title_of`). The origin column is the item's `remote`. The kind is `game` when the
/// desktop entry has the category `Game`, else `app`; a game that also has `Emulator` is an
/// `emulator`. `systems` are the ones its metainfo declares (`declared_systems`, known to
/// `systems`). Each app's desktop entry and metainfo are read once.
pub fn parse_list(
    output: &str,
    installation: Installation,
    lister: &dyn AppLister,
    systems: Option<&Systems>,
) -> Vec<Item> {
    output
        .lines()
        .filter_map(|line| {
            let mut cols = line.split('\t').map(str::trim);
            let id = cols.next().filter(|id| !id.is_empty())?;
            let desktop = lister.desktop_entry(installation, id);
            let metainfo = lister.metainfo(installation, id);
            let title = title_of(
                id,
                cols.next().unwrap_or(""),
                desktop.as_deref(),
                metainfo.as_deref(),
            );
            let remote = cols.next().unwrap_or("").to_owned();
            let is_in = |category| {
                desktop
                    .as_deref()
                    .is_some_and(|text| has_category(text, category))
            };
            let game = is_in("Game");
            Some(Item {
                id: format!("flatpak:{id}"),
                kind: if game { Kind::Game } else { Kind::App },
                title,
                source: Source::Flatpak,
                launch: format!("flatpak:{id}"),
                art: Vec::new(),
                last_played: 0,
                added: 0,
                play: None,
                declared: Vec::new(),
                rom: None,
                systems: metainfo
                    .as_deref()
                    .map(|m| declared_systems(m, systems))
                    .unwrap_or_default(),
                image: installation == Installation::Image,
                emulator: game && is_in("Emulator"),
                remote,
            })
        })
        .collect()
}

/// The apps `list_apps` found.
pub struct Listed {
    /// One item per app id; an id in both installations is the image's (`Item::image`).
    pub items: Vec<Item>,
    /// The ids of the system installation's apps that come from the `ruya-play` remote
    /// (`play_origin_ids`).
    pub play_ids: HashSet<String>,
    /// True when both installations were listed: only then is the list the whole truth (a failed
    /// list or a missing installation adds nothing, which is no sign the apps are gone:
    /// `added.rs`).
    pub complete: bool,
}

/// The apps of the image's installation and of the system installation, each read with its own
/// installation's files (`parse_list`). An id in both appears once, as the image's: the image's app
/// is the one `ruya-session` runs (`ruya_flatpak::installation_for`). An installation whose list
/// fails (logged) adds nothing and does not stop the other.
pub fn list_apps(lister: &dyn AppLister, systems: Option<&Systems>) -> Listed {
    let complete = std::cell::Cell::new(true);
    let text_of = |installation: Installation| {
        let rows = lister.list(installation).unwrap_or_else(|err| {
            eprintln!("ruya-library: Flatpak list unavailable: {err}");
            None
        });
        complete.set(complete.get() && rows.is_some());
        rows.unwrap_or_default()
    };
    let mut items = parse_list(
        &text_of(Installation::Image),
        Installation::Image,
        lister,
        systems,
    );
    let system = text_of(Installation::System);
    let shadowed: HashSet<String> = items.iter().map(|item| item.id.clone()).collect();
    let own_rows: String = system
        .lines()
        .filter(|line| {
            let id = line.split('\t').next().map_or("", str::trim);
            !shadowed.contains(&format!("flatpak:{id}"))
        })
        .flat_map(|line| [line, "\n"])
        .collect();
    items.extend(parse_list(&own_rows, Installation::System, lister, systems));
    Listed {
        items,
        play_ids: play_origin_ids(&system),
        complete: complete.get(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn none() -> FixtureLister {
        FixtureLister::new("")
    }

    /// `parse_list` of a system installation's rows.
    fn parse(output: &str, lister: &dyn AppLister, systems: Option<&Systems>) -> Vec<Item> {
        parse_list(output, Installation::System, lister, systems)
    }

    fn kind_of(desktop: Option<&str>) -> Kind {
        let row = "x.Y\tWhy\tflathub\n";
        let mut lister = FixtureLister::new(row);
        if let Some(text) = desktop {
            lister = lister.with_desktop("x.Y", text);
        }
        parse(row, &lister, None)[0].kind
    }

    #[test]
    fn game_category_makes_a_game() {
        let d = "[Desktop Entry]\nName=Tux\nCategories=Game;ArcadeGame;\n";
        assert_eq!(kind_of(Some(d)), Kind::Game);
        assert_eq!(
            kind_of(Some("[Desktop Entry]\nCategories = Utility; Game\n")),
            Kind::Game
        );
    }

    #[test]
    fn other_categories_no_file_and_garbage_are_apps() {
        assert_eq!(
            kind_of(Some("[Desktop Entry]\nCategories=AudioVideo;\n")),
            Kind::App
        );
        assert_eq!(kind_of(None), Kind::App);
        assert_eq!(kind_of(Some("\u{0}\u{1}=;;[[\n=\n[")), Kind::App);
        assert_eq!(kind_of(Some("")), Kind::App);
    }

    #[test]
    fn game_outside_the_desktop_entry_group_is_an_app() {
        let d = "[Desktop Entry]\nName=X\n[Desktop Action new]\nCategories=Game;\n";
        assert_eq!(kind_of(Some(d)), Kind::App);
        assert_eq!(kind_of(Some("[Other]\nCategories=Game;\n")), Kind::App);
    }

    #[test]
    fn localized_and_similar_keys_are_ignored() {
        let d = "[Desktop Entry]\nCategories[de]=Game;\nXCategories=Game;\nCategories=Utility;\n";
        assert_eq!(kind_of(Some(d)), Kind::App);
    }

    /// `Emulator` alone is also a virtual machine (GNOME Boxes), so it takes `Game` too.
    #[test]
    fn the_categories_game_and_emulator_together_make_an_emulator() {
        let row = "x.Y\tWhy\tflathub\n";
        for (categories, wanted) in [
            ("Game;Emulator;", true),
            ("Emulator;Qt;Game", true),
            ("Game;ArcadeGame;", false),
            ("System;Development;Emulator;", false),
            ("Game;TerminalEmulator;", false),
        ] {
            let text = format!("[Desktop Entry]\nCategories={categories}\n");
            let lister = FixtureLister::new(row).with_desktop("x.Y", &text);
            assert_eq!(
                parse(row, &lister, None)[0].emulator,
                wanted,
                "{categories}"
            );
        }
        assert!(!parse(row, &none(), None)[0].emulator, "no desktop entry");
    }

    fn title_with(row: &str, desktop: Option<&str>, metainfo: Option<&str>) -> String {
        let mut lister = FixtureLister::new(row);
        if let Some(text) = desktop {
            lister = lister.with_desktop("org.example.TestGame", text);
        }
        if let Some(text) = metainfo {
            lister = lister.with_metainfo("org.example.TestGame", text);
        }
        parse(row, &lister, None)[0].title.clone()
    }

    const PLACEHOLDER: &str = "org.example.TestGame\tTestGame\ttest\n";

    #[test]
    fn a_placeholder_title_becomes_the_desktop_entry_name() {
        let d = "[Desktop Entry]\nName[de]=Testspiel\nName=Test Game\nCategories=Game;\n";
        assert_eq!(title_with(PLACEHOLDER, Some(d), None), "Test Game");
        // No name column at all is a placeholder too.
        assert_eq!(
            title_with("org.example.TestGame\t\ttest\n", Some(d), None),
            "Test Game"
        );
    }

    #[test]
    fn without_a_desktop_name_the_metainfo_name_is_used() {
        let m = "<component>\n <id>org.example.TestGame</id>\n <name xml:lang=\"de\">Testspiel</name>\n <name>Test &amp; Game</name>\n</component>";
        assert_eq!(title_with(PLACEHOLDER, None, Some(m)), "Test & Game");
        let no_name = "[Desktop Entry]\nCategories=Game;\n";
        assert_eq!(
            title_with(PLACEHOLDER, Some(no_name), Some(m)),
            "Test & Game"
        );
        let dev = "<component><developer><name>Some Studio</name></developer><name>Real Name</name></component>";
        assert_eq!(title_with(PLACEHOLDER, None, Some(dev)), "Real Name");
        let only_dev = "<component><developer><name>Some Studio</name></developer></component>";
        assert_eq!(title_with(PLACEHOLDER, None, Some(only_dev)), "TestGame");
    }

    #[test]
    fn metainfo_name_takes_other_attributes_but_not_translations() {
        let m = "<component><name xml:lang=\"de\">Testspiel</name><name translatable=\"no\">Test Game</name></component>";
        assert_eq!(title_with(PLACEHOLDER, None, Some(m)), "Test Game");
        let only_translated = "<component><name xml:lang=\"de\">Testspiel</name></component>";
        assert_eq!(
            title_with(PLACEHOLDER, None, Some(only_translated)),
            "TestGame"
        );
        // `<developer_name>` is not a `<developer>` block and must not cut the document short.
        let m =
            "<component><developer_name>Studio</developer_name><name>Real Name</name></component>";
        assert_eq!(title_with(PLACEHOLDER, None, Some(m)), "Real Name");
        assert_eq!(
            metainfo_name("<names>x</names><name/><name>Y</name>").as_deref(),
            Some("Y")
        );
    }

    #[test]
    fn the_desktop_name_wins_over_the_metainfo_and_a_real_listed_name_over_both() {
        let d = "[Desktop Entry]\nName=From Desktop\n";
        let m = "<component><name>From Metainfo</name></component>";
        assert_eq!(title_with(PLACEHOLDER, Some(d), Some(m)), "From Desktop");
        assert_eq!(
            title_with(
                "org.example.TestGame\tListed Name\ttest\n",
                Some(d),
                Some(m)
            ),
            "Listed Name"
        );
    }

    #[test]
    fn no_source_keeps_the_listed_name_or_the_id() {
        assert_eq!(title_with(PLACEHOLDER, None, None), "TestGame");
        assert_eq!(
            title_with("org.example.TestGame\t\ttest\n", None, None),
            "org.example.TestGame"
        );
        assert_eq!(
            title_with(
                PLACEHOLDER,
                Some("[Desktop Entry]\nName=\n"),
                Some("<broken")
            ),
            "TestGame"
        );
    }

    /// Every name is third-party text (RUY-1435): the listed one, the desktop entry's and the
    /// metainfo's lose control characters and bidirectional overrides and are cut at
    /// `MAX_TEXT_CHARS`; a name that is nothing after that is the id. `ListItems` serves these
    /// titles and `PlayWithCandidates` the same ones (`play_with::candidates`).
    #[test]
    fn hostile_names_are_clipped_from_every_source() {
        let id = "org.example.TestGame";
        let hostile = |name: &str| format!("\u{7} \u{202e}{name}\u{2066}\u{1b}\u{9b}");
        let big = "A".repeat(1 << 20);
        let listed_row = |name: &str| format!("{id}\t{name}\ttest\n");
        let desktop = |name: &str| format!("[Desktop Entry]\nName={name}\n");
        let metainfo = |name: &str| format!("<component><name>{name}</name></component>");
        let clipped = "A".repeat(crate::catalog::MAX_TEXT_CHARS);

        for name in [hostile("Evil"), big.clone()] {
            let want = if name.len() > 1000 { &clipped } else { "Evil" };
            assert_eq!(title_with(&listed_row(&name), None, None), want, "listed");
            assert_eq!(
                title_with(PLACEHOLDER, Some(&desktop(&name)), None),
                want,
                "desktop"
            );
            assert_eq!(
                title_with(PLACEHOLDER, None, Some(&metainfo(&name))),
                want,
                "metainfo"
            );
        }
        // Nothing left of the name: the id.
        let nothing = hostile("");
        assert_eq!(title_with(&listed_row(&nothing), None, None), id);
        assert_eq!(title_with(PLACEHOLDER, Some(&desktop(&nothing)), None), id);

        // The served titles: a hostile emulator's name reaches PlayWithCandidates clipped.
        let systems = ruya_systems::Systems::parse(SYSTEMS).unwrap();
        let emu = emulator("psx").replace("<name>Emu</name>", &format!("<name>{big}</name>"));
        let row = "org.example.Emu\tEmu\tflathub\n";
        let lister = FixtureLister::new(row)
            .with_desktop("org.example.Emu", &desktop(&hostile("Evil Emu")))
            .with_metainfo("org.example.Emu", &emu);
        let items = parse(row, &lister, Some(&systems));
        assert_eq!(items[0].title, "Evil Emu");
        assert_eq!(
            crate::play_with::candidates(&items, "psx", &[])[0].name,
            "Evil Emu"
        );
        let row = format!("org.example.Emu\t{big}\tflathub\n");
        let lister = FixtureLister::new(&row).with_metainfo("org.example.Emu", &emu);
        let items = parse(&row, &lister, Some(&systems));
        assert_eq!(
            crate::play_with::candidates(&items, "psx", &[])[0].name,
            clipped
        );
    }

    #[test]
    fn empty_output_is_no_items() {
        assert!(parse("", &none(), None).is_empty());
        assert!(parse("\n\n", &none(), None).is_empty());
    }

    #[test]
    fn normal_rows() {
        let items = parse(
            "org.example.Racer\tTurbo Racer\tflathub\norg.example.Doc\tDocs\tflathub\n",
            &none(),
            None,
        );
        assert_eq!(items.len(), 2);
        assert_eq!(items[0].id, "flatpak:org.example.Racer");
        assert_eq!(items[0].title, "Turbo Racer");
        assert_eq!(items[0].launch, "flatpak:org.example.Racer");
        assert_eq!(items[0].kind, Kind::App);
        assert_eq!(items[0].source, Source::Flatpak);
    }

    #[test]
    fn rows_with_missing_columns() {
        let items = parse(
            "org.example.OnlyId\norg.example.NoOrigin\tNamed\n\torphan name\t\n",
            &none(),
            None,
        );
        assert_eq!(items.len(), 2, "the row without an id is skipped");
        assert_eq!(items[0].title, "org.example.OnlyId");
        assert_eq!(items[1].title, "Named");
    }

    #[test]
    fn windows_line_endings_and_blank_rows() {
        let items = parse("a.b.C\tCee\tflathub\r\n\r\n", &none(), None);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].title, "Cee");
    }

    const SYSTEMS: &str = "[[system]]\nid = \"psx\"\nname = \"PlayStation\"\nlibretro = \"P\"\n\
                           [[system]]\nid = \"snes\"\nname = \"Super Nintendo\"\nlibretro = \"S\"\n";

    fn emulator(value: &str) -> String {
        format!(
            "<component><id>org.example.Emu</id><name>Emu</name>\
             <custom><value key=\"x-ruya-controller\">full</value>\
             <value key=\"x-ruya-systems\">{value}</value></custom></component>"
        )
    }

    /// ADR-048 A13.2: an app's systems are its metainfo's `x-ruya-systems`, through the one
    /// validator (`Systems::declared`); a value in another element, a lookalike key or garbage
    /// gives none.
    #[test]
    fn the_metainfo_names_the_systems_an_app_plays() {
        let systems = ruya_systems::Systems::parse(SYSTEMS).unwrap();
        let row = "org.example.Emu\tEmu\tflathub\n";
        let systems_of = |metainfo: &str| {
            let lister = FixtureLister::new(row).with_metainfo("org.example.Emu", metainfo);
            parse(row, &lister, Some(&systems))[0].systems.clone()
        };
        assert_eq!(systems_of(&emulator("snes, psx")), ["snes", "psx"]);
        assert_eq!(systems_of(&emulator("psx,n64")), ["psx"]);
        assert_eq!(
            systems_of(&emulator("&#112;sx")),
            ["psx"],
            "XML escapes are text"
        );
        assert_eq!(systems_of(&emulator("<![CDATA[psx]]>")), ["psx"]);
        for hostile in [
            emulator("psx/../snes"),
            emulator("psx;snes"),
            emulator(&vec!["psx"; 33].join(",")),
            "<component><value key=\"x-ruya-systems\">psx</value></component>".to_owned(),
            "<component><custom><value key=\"x-ruya-systemsx\">psx</value></custom></component>"
                .to_owned(),
            "<component><custom><value key=\"x-ruya-systems\">psx".to_owned(),
            "not xml at all <<<".to_owned(),
        ] {
            assert!(systems_of(&hostile).is_empty(), "{hostile}");
        }
        // No systems file: nothing is a candidate.
        let lister = FixtureLister::new(row).with_metainfo("org.example.Emu", &emulator("psx"));
        assert!(parse(row, &lister, None)[0].systems.is_empty());
    }

    /// The metainfo is read from the installation with a cap (`MAX_EXPORT_BYTES`): a larger file,
    /// a folder in its place and an id that would leave the installation give nothing.
    #[test]
    fn the_metainfo_read_is_bounded() {
        let root = tempfile::tempdir().unwrap();
        let id = "org.example.Emu";
        let file = root
            .path()
            .join(format!("app/{id}/current/active/files/share/metainfo"))
            .join(format!("{id}.metainfo.xml"));
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        let body = emulator("psx");
        std::fs::write(&file, &body).unwrap();
        assert_eq!(metainfo_in(root.path(), id).as_deref(), Some(body.as_str()));
        let mut big = body.into_bytes();
        big.resize(MAX_EXPORT_BYTES as usize + 1, b' ');
        std::fs::write(&file, &big).unwrap();
        assert_eq!(metainfo_in(root.path(), id), None, "one byte over the cap");
        big.truncate(MAX_EXPORT_BYTES as usize);
        std::fs::write(&file, &big).unwrap();
        assert!(metainfo_in(root.path(), id).is_some(), "at the cap");
        std::fs::remove_file(&file).unwrap();
        std::fs::create_dir(&file).unwrap();
        assert_eq!(metainfo_in(root.path(), id), None, "a folder");
        for bad in ["../org.example.Emu", "org/example", "a..b.c", ""] {
            assert_eq!(metainfo_in(root.path(), bad), None, "{bad}");
            assert_eq!(desktop_entry_in(root.path(), bad), None, "{bad}");
        }
    }

    #[test]
    fn the_desktop_entry_and_the_metainfo_are_read_once_per_app() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        struct Counting(AtomicUsize, AtomicUsize);
        impl AppLister for Counting {
            fn list(&self, _: Installation) -> Result<Option<String>, String> {
                Ok(Some(String::new()))
            }
            fn desktop_entry(&self, _: Installation, _id: &str) -> Option<String> {
                self.0.fetch_add(1, Ordering::SeqCst);
                Some("[Desktop Entry]\nCategories=Game;\n".into())
            }
            fn metainfo(&self, _: Installation, _id: &str) -> Option<String> {
                self.1.fetch_add(1, Ordering::SeqCst);
                Some("<component><name>Named</name></component>".into())
            }
        }
        let lister = Counting(AtomicUsize::new(0), AtomicUsize::new(0));
        let items = parse("a.b.C\tC\tx\nd.e.F\tF\tx\n", &lister, None);
        assert_eq!(items[0].title, "Named");
        assert_eq!(items[0].kind, Kind::Game);
        assert_eq!(lister.0.load(Ordering::SeqCst), 2);
        assert_eq!(lister.1.load(Ordering::SeqCst), 2);
    }

    /// The image's installation `ruyaos` is listed beside `--system` (ADR-048 A15.6): each app's
    /// files are read in the installation it was listed from, and only the image's are marked.
    #[test]
    fn the_image_installation_is_listed_beside_the_system_one() {
        let lister = FixtureLister::new("org.example.Racer\tTurbo Racer\tflathub\n")
            .with_image("org.ruyaos.Notes\tNotes\truyaos\norg.ruyaos.Racer\tRacer\truyaos\n")
            .with_image_desktop(
                "org.ruyaos.Racer",
                "[Desktop Entry]\nName=Image Racer\nCategories=Game;\n",
            )
            .with_image_metainfo(
                "org.ruyaos.Racer",
                "<component><name>Metainfo Racer</name></component>",
            );
        let items = list_apps(&lister, None).items;
        let seen: Vec<(&str, bool, Kind)> = items
            .iter()
            .map(|i| (i.id.as_str(), i.image, i.kind))
            .collect();
        assert_eq!(
            seen,
            [
                ("flatpak:org.ruyaos.Notes", true, Kind::App),
                ("flatpak:org.ruyaos.Racer", true, Kind::Game),
                ("flatpak:org.example.Racer", false, Kind::App),
            ]
        );
        // The image's own desktop entry named the placeholder "Racer"; the system's files were
        // not asked for it.
        assert_eq!(items[1].title, "Image Racer");
        assert_eq!(items[2].title, "Turbo Racer");
    }

    /// An id in both lists appears once, as the image's, with the image's own files (the system's
    /// desktop entry would make it an app named "System Copy").
    #[test]
    fn an_id_in_both_installations_is_listed_once_as_the_images() {
        let both = "org.ruyaos.Notes\tNotes\truyaos\n";
        let lister = FixtureLister::new(&format!("{both}org.example.Other\tOther\tflathub\n"))
            .with_desktop(
                "org.ruyaos.Notes",
                "[Desktop Entry]\nName=System Copy\nCategories=Utility;\n",
            )
            .with_image(both)
            .with_image_desktop(
                "org.ruyaos.Notes",
                "[Desktop Entry]\nName=Image Notes\nCategories=Game;\n",
            );
        let items = list_apps(&lister, None).items;
        let ids: Vec<&str> = items.iter().map(|i| i.id.as_str()).collect();
        assert_eq!(
            ids,
            ["flatpak:org.ruyaos.Notes", "flatpak:org.example.Other"]
        );
        assert!(items[0].image && !items[1].image);
        assert_eq!(items[0].kind, Kind::Game, "the image's desktop entry");
        // The system's row names it differently: the image's row is the one listed.
        let lister = FixtureLister::new("org.ruyaos.Notes\tSystem Name\tflathub\n")
            .with_image("org.ruyaos.Notes\tImage Name\truyaos\n");
        let items = list_apps(&lister, None).items;
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].title, "Image Name");
    }

    /// No `ruyaos` installation (an image without it, no `installations.d` file): the lister gives
    /// no rows, and the system apps stand, none marked.
    #[test]
    fn a_missing_image_installation_leaves_the_system_list() {
        let lister = FixtureLister::new("org.example.Racer\tTurbo Racer\tflathub\n");
        let items = list_apps(&lister, None).items;
        assert_eq!(items.len(), 1);
        assert!(!items[0].image);
        assert!(list_apps(&none(), None).items.is_empty());
    }

    #[test]
    fn flatpak_says_when_the_installation_is_missing() {
        for stderr in [
            "error: Could not find installation ruyaos\n",
            "error: Unknown installation ruyaos",
            "Installation 'ruyaos' not found",
        ] {
            assert!(installation_missing(stderr), "{stderr}");
        }
        for stderr in [
            "",
            "error: Failed to open /usr/lib/ruyaos/flatpak/repo: Permission denied",
            "error: unknown option --foo",
            "error: not found: org.ruyaos.Notes",
        ] {
            assert!(!installation_missing(stderr), "{stderr}");
        }
    }

    /// RUY-1855: an image that lost its `installations.d` file lists no first-party app, so the
    /// missing installation is warned about (the option and flatpak's words), and still no failure.
    #[test]
    fn a_missing_image_installation_is_logged_and_no_failure() {
        let stderr = "error: Could not find installation ruyaos\n";
        let mut lines = Vec::new();
        let out = list_result(Installation::Image, false, "", stderr, &mut |l| {
            lines.push(l.to_owned())
        });
        assert_eq!(
            out,
            Ok(None),
            "no failure: there is no installation to list"
        );
        assert_eq!(lines.len(), 1, "one line: {lines:?}");
        assert!(
            lines[0].contains("--installation=ruyaos")
                && lines[0].contains("Could not find installation ruyaos"),
            "{lines:?}"
        );

        // Any other failure is an error for `list_apps` to log, not a warning here; the system
        // installation is never optional; a success says nothing.
        let mut quiet = |l: &str| panic!("unexpected log line: {l}");
        assert!(list_result(
            Installation::Image,
            false,
            "",
            "error: Permission denied",
            &mut quiet
        )
        .is_err());
        assert!(list_result(Installation::System, false, "", stderr, &mut quiet).is_err());
        assert_eq!(
            list_result(Installation::Image, true, "a\tb\tc\n", "", &mut quiet),
            Ok(Some("a\tb\tc\n".to_owned()))
        );
    }

    /// RUY-1880: a missing image installation (RUY-1855's case, through `list_result`) lists
    /// nothing and leaves the read incomplete; one that is there and empty is complete.
    #[test]
    fn a_missing_installation_is_not_a_complete_read() {
        struct NoImage(FixtureLister);
        impl AppLister for NoImage {
            fn list(&self, installation: Installation) -> Result<Option<String>, String> {
                if installation == Installation::Image {
                    let stderr = "error: Could not find installation ruyaos\n";
                    return list_result(installation, false, "", stderr, &mut |_| {});
                }
                self.0.list(installation)
            }
        }
        let fixture = || FixtureLister::new("org.example.Racer\tTurbo Racer\tflathub\n");
        let gone = list_apps(&NoImage(fixture()), None);
        assert_eq!(gone.items.len(), 1, "the system apps are served");
        assert!(!gone.complete);
        assert!(list_apps(&fixture(), None).complete, "listed and empty");
    }

    /// One installation failing does not take the other with it (and is logged).
    #[test]
    fn a_failing_installation_does_not_stop_the_other() {
        struct Failing(Installation, FixtureLister);
        impl AppLister for Failing {
            fn list(&self, installation: Installation) -> Result<Option<String>, String> {
                if installation == self.0 {
                    Err("flatpak list failed".into())
                } else {
                    self.1.list(installation)
                }
            }
        }
        let fixture = || {
            FixtureLister::new("org.example.Racer\tTurbo Racer\tflathub\n")
                .with_image("org.ruyaos.Notes\tNotes\truyaos\n")
        };
        let ids = |lister: &dyn AppLister| -> Vec<String> {
            list_apps(lister, None)
                .items
                .into_iter()
                .map(|i| i.id)
                .collect()
        };
        assert_eq!(
            ids(&Failing(Installation::System, fixture())),
            ["flatpak:org.ruyaos.Notes"],
            "the system list failing, the image's answers"
        );
        assert_eq!(
            ids(&Failing(Installation::Image, fixture())),
            ["flatpak:org.example.Racer"],
            "the image list failing, the system list stands"
        );
    }

    /// Only a system app can come from the `ruya-play` remote: the ids `list_apps` reports for the
    /// play enrichment are the system list's, never the image's.
    #[test]
    fn the_play_origin_ids_are_the_system_lists() {
        let lister = FixtureLister::new(&format!(
            "play.example.Game\tGame\t{remote}\norg.example.Other\tOther\tflathub\n",
            remote = ruya_flatpak::PLAY_REMOTE
        ))
        .with_image(&format!(
            "org.ruyaos.Notes\tNotes\t{remote}\n",
            remote = ruya_flatpak::PLAY_REMOTE
        ));
        let listed = list_apps(&lister, None);
        assert_eq!(
            listed.play_ids,
            HashSet::from(["play.example.Game".to_owned()])
        );
    }
}
