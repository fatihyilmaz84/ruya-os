//! Installed Flatpak apps, from the text output of
//! `flatpak list --app --columns=application,name,origin` (tab-separated, no header).

use crate::catalog::{Item, Kind, Source};

use std::collections::HashMap;
use std::io::Read;
use std::path::{Path, PathBuf};

use quick_xml::events::Event;
use quick_xml::Reader;
use ruya_systems::Systems;

/// Runs `flatpak list` and reads exported desktop entries; a trait so the rest is testable
/// without Flatpak.
pub trait AppLister: Send + Sync {
    /// The raw output of the list command.
    fn list(&self) -> Result<String, String>;

    /// The text of the exported desktop entry of an application id, if there is one.
    fn desktop_entry(&self, _id: &str) -> Option<String> {
        None
    }

    /// The text of the installed appstream metainfo of an application id, if there is one.
    fn metainfo(&self, _id: &str) -> Option<String> {
        None
    }
}

/// Fixed output, for tests and `--session` development.
pub struct FixtureLister {
    list: String,
    desktops: HashMap<String, String>,
    metainfos: HashMap<String, String>,
}

impl FixtureLister {
    pub fn new(list: &str) -> Self {
        FixtureLister {
            list: list.to_owned(),
            desktops: HashMap::new(),
            metainfos: HashMap::new(),
        }
    }

    /// Adds the desktop entry of an application id.
    pub fn with_desktop(mut self, id: &str, text: &str) -> Self {
        self.desktops.insert(id.to_owned(), text.to_owned());
        self
    }

    /// Adds the appstream metainfo of an application id.
    pub fn with_metainfo(mut self, id: &str, text: &str) -> Self {
        self.metainfos.insert(id.to_owned(), text.to_owned());
        self
    }
}

impl AppLister for FixtureLister {
    fn list(&self) -> Result<String, String> {
        Ok(self.list.clone())
    }

    fn desktop_entry(&self, id: &str) -> Option<String> {
        self.desktops.get(id).cloned()
    }

    fn metainfo(&self, id: &str) -> Option<String> {
        self.metainfos.get(id).cloned()
    }
}

/// The system installation; user installations are out of scope.
#[cfg(target_os = "linux")]
const SYSTEM_INSTALLATION: &str = "/var/lib/flatpak";

#[cfg(target_os = "linux")]
pub struct FlatpakCli;

#[cfg(target_os = "linux")]
impl AppLister for FlatpakCli {
    fn list(&self) -> Result<String, String> {
        let out = std::process::Command::new("flatpak")
            // --system: the image serves the system installation only (spec 03 §5); a user
            // installation of the service's own account would be empty anyway.
            .args([
                "list",
                "--system",
                "--app",
                "--columns=application,name,origin",
            ])
            .output()
            .map_err(|e| format!("cannot run flatpak: {e}"))?;
        if !out.status.success() {
            return Err(format!("flatpak list failed: {}", out.status));
        }
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    }

    fn desktop_entry(&self, id: &str) -> Option<String> {
        desktop_entry_in(Path::new(SYSTEM_INSTALLATION), id)
    }

    fn metainfo(&self, id: &str) -> Option<String> {
        metainfo_in(Path::new(SYSTEM_INSTALLATION), id)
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

/// The AppStream key an emulator names the systems it plays with (ADR-048 A13.2).
pub const SYSTEMS_KEY: &str = "x-ruya-systems";

/// The systems an app's metainfo says it plays (`SYSTEMS_KEY`, validated by
/// `ruya_systems::Systems::declared`); none without a systems file.
pub fn declared_systems(metainfo: &str, systems: Option<&Systems>) -> Vec<String> {
    match (systems, metainfo_value(metainfo, SYSTEMS_KEY)) {
        (Some(systems), Some(value)) => systems.declared(&value),
        _ => Vec::new(),
    }
}

/// True when the `[Desktop Entry]` group's `Categories` list contains `Game`. Other groups and
/// localized keys are ignored; text that is not a desktop file is simply not a game.
pub fn is_game(desktop: &str) -> bool {
    let mut in_entry = false;
    for line in desktop.lines().map(str::trim) {
        if line.starts_with('[') {
            in_entry = line == "[Desktop Entry]";
        } else if in_entry {
            if let Some((key, value)) = line.split_once('=') {
                if key.trim() == "Categories" {
                    return value.split(';').any(|c| c.trim() == "Game");
                }
            }
        }
    }
    false
}

/// The unlocalized `Name=` of the `[Desktop Entry]` group (`Name[de]=` is a different key).
pub fn desktop_name(desktop: &str) -> Option<String> {
    let mut in_entry = false;
    for line in desktop.lines().map(str::trim) {
        if line.starts_with('[') {
            in_entry = line == "[Desktop Entry]";
        } else if in_entry {
            if let Some((key, value)) = line.split_once('=') {
                if key.trim() == "Name" {
                    return Some(value.trim().to_owned()).filter(|v| !v.is_empty());
                }
            }
        }
    }
    None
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
/// the id (see `title_of`). The origin column is not used yet. The kind is `game` when the desktop
/// entry's categories say so (`is_game`), else `app`; `systems` are the ones its metainfo declares
/// (`declared_systems`, known to `systems`). Each app's desktop entry and metainfo are read once.
pub fn parse_list(output: &str, lister: &dyn AppLister, systems: Option<&Systems>) -> Vec<Item> {
    output
        .lines()
        .filter_map(|line| {
            let mut cols = line.split('\t').map(str::trim);
            let id = cols.next().filter(|id| !id.is_empty())?;
            let desktop = lister.desktop_entry(id);
            let metainfo = lister.metainfo(id);
            let title = title_of(
                id,
                cols.next().unwrap_or(""),
                desktop.as_deref(),
                metainfo.as_deref(),
            );
            Some(Item {
                id: format!("flatpak:{id}"),
                kind: if desktop.as_deref().is_some_and(is_game) {
                    Kind::Game
                } else {
                    Kind::App
                },
                title,
                source: Source::Flatpak,
                launch: format!("flatpak:{id}"),
                art: Vec::new(),
                last_played: 0,
                play: None,
                declared: Vec::new(),
                rom: None,
                systems: metainfo
                    .as_deref()
                    .map(|m| declared_systems(m, systems))
                    .unwrap_or_default(),
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn none() -> FixtureLister {
        FixtureLister::new("")
    }

    fn kind_of(desktop: Option<&str>) -> Kind {
        let row = "x.Y\tWhy\tflathub\n";
        let mut lister = FixtureLister::new(row);
        if let Some(text) = desktop {
            lister = lister.with_desktop("x.Y", text);
        }
        parse_list(row, &lister, None)[0].kind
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

    fn title_with(row: &str, desktop: Option<&str>, metainfo: Option<&str>) -> String {
        let mut lister = FixtureLister::new(row);
        if let Some(text) = desktop {
            lister = lister.with_desktop("org.example.TestGame", text);
        }
        if let Some(text) = metainfo {
            lister = lister.with_metainfo("org.example.TestGame", text);
        }
        parse_list(row, &lister, None)[0].title.clone()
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
        let items = parse_list(row, &lister, Some(&systems));
        assert_eq!(items[0].title, "Evil Emu");
        assert_eq!(
            crate::play_with::candidates(&items, "psx")[0].name,
            "Evil Emu"
        );
        let row = format!("org.example.Emu\t{big}\tflathub\n");
        let lister = FixtureLister::new(&row).with_metainfo("org.example.Emu", &emu);
        let items = parse_list(&row, &lister, Some(&systems));
        assert_eq!(crate::play_with::candidates(&items, "psx")[0].name, clipped);
    }

    #[test]
    fn empty_output_is_no_items() {
        assert!(parse_list("", &none(), None).is_empty());
        assert!(parse_list("\n\n", &none(), None).is_empty());
    }

    #[test]
    fn normal_rows() {
        let items = parse_list(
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
        let items = parse_list(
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
        let items = parse_list("a.b.C\tCee\tflathub\r\n\r\n", &none(), None);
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
            parse_list(row, &lister, Some(&systems))[0].systems.clone()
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
        assert!(parse_list(row, &lister, None)[0].systems.is_empty());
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
            fn list(&self) -> Result<String, String> {
                Ok(String::new())
            }
            fn desktop_entry(&self, _id: &str) -> Option<String> {
                self.0.fetch_add(1, Ordering::SeqCst);
                Some("[Desktop Entry]\nCategories=Game;\n".into())
            }
            fn metainfo(&self, _id: &str) -> Option<String> {
                self.1.fetch_add(1, Ordering::SeqCst);
                Some("<component><name>Named</name></component>".into())
            }
        }
        let lister = Counting(AtomicUsize::new(0), AtomicUsize::new(0));
        let items = parse_list("a.b.C\tC\tx\nd.e.F\tF\tx\n", &lister, None);
        assert_eq!(items[0].title, "Named");
        assert_eq!(items[0].kind, Kind::Game);
        assert_eq!(lister.0.load(Ordering::SeqCst), 2);
        assert_eq!(lister.1.load(Ordering::SeqCst), 2);
    }
}
