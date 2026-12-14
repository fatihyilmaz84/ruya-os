//! The systems the collection knows (ADR-048 A8, A10 point 7): one data file,
//! `/usr/share/ruyaos/systems.toml`, with an id, a display name and the libretro database name per
//! system, an optional list of file `extensions` (ADR-048 A11 point 6) and the optional `dat` set
//! of its identification dat (ADR-048 A14), and nothing else (no BIOS: owner decision (a)). The
//! id grammar is `ruya_ids`'s
//! (`valid_system_id`: `[a-z0-9_]{1,32}`, `all` and `manage` reserved); this crate is the one
//! reader of the file, shared by `ruya-gamedata` (its `ListSystems`) and `ruya-platform` (the
//! `roms.<system>` keys it accepts); neither has a second parser (a test holds that).
//!
//! ```toml
//! [[system]]
//! id = "nes"
//! name = "Nintendo Entertainment System"
//! libretro = "Nintendo - Nintendo Entertainment System"
//! dat = "no-intro"       # optional: "no-intro" or "redump"
//! extensions = ["nes"]   # optional: lowercase [a-z0-9]{1,8}, each once per system
//! ```
//!
//! An extension may be listed under several systems (`pbp` names the PlayStation and the PSP).
//! The file's one top-level key, `disc_images` (ADR-048 A16 point 3), lists the extensions of the
//! disc images no single system owns (`["bin", "iso", "img", "chd"]`).
//!
//! [`Systems::group`] is the one rule for what an entry is to the collection (A16 point 3, which
//! amends A11 point 6): a system id, a game that needs a system, or not a game. The import
//! helper's scan and staging filter and `ruya-gamedata`'s mover call it; [`title`] is an entry's
//! title when no database entry matched it.

use std::path::Path;

use serde::Deserialize;

/// The image's systems file.
pub const SYSTEMS_FILE: &str = "/usr/share/ruyaos/systems.toml";
/// The image's systems file as built into a developer harness (feature `image-copy`): a harness
/// off the console knows the image's systems (ruya-platform's mock, RUY-1307).
#[cfg(feature = "image-copy")]
pub const IMAGE_SYSTEMS: &str = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
/// The largest systems file read, in bytes.
pub const MAX_SYSTEMS_FILE: usize = 64 * 1024;
/// The longest display name or libretro database name, in bytes.
pub const MAX_NAME: usize = 128;
/// The longest file extension, in bytes (`[a-z0-9]{1,MAX_EXTENSION}`).
pub const MAX_EXTENSION: usize = 8;
/// The most systems one app's `x-ruya-systems` value may name (ADR-048 A13.2).
pub const MAX_DECLARED_SYSTEMS: usize = 32;
/// The AppStream `<custom><value key=...>` an app names the systems it plays with (ADR-048
/// A13.2): read by ruya-library from an installed app's metainfo and by ruya-store from a
/// remote's catalogue, both validated by `Systems::declared` (RUY-1685).
pub const APPSTREAM_KEY: &str = "x-ruya-systems";

/// One system of the file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct System {
    pub id: String,
    pub name: String,
    pub libretro: String,
    /// The file extensions that name this system (lowercase, without the dot), in the file's order.
    /// Another system may list the same one.
    pub extensions: Vec<String>,
    /// The libretro-database set of the system's identification dat (ADR-048 A14); `None`: the
    /// system has no dat to fetch.
    pub dat: Option<DatSet>,
}

/// The libretro-database set a system's identification dat belongs to, as the file writes it
/// (`dat = "no-intro"` or `dat = "redump"`; ADR-048 A14). Where the set lives on the network is
/// `ruya-romfetch`'s.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum DatSet {
    /// No-Intro: cartridges and downloads.
    NoIntro,
    /// Redump: optical discs.
    Redump,
}

impl DatSet {
    /// The value as the file writes it, which is also the set's folder in the database
    /// (`metadat/no-intro/`, `metadat/redump/`).
    pub fn as_str(self) -> &'static str {
        match self {
            DatSet::NoIntro => "no-intro",
            DatSet::Redump => "redump",
        }
    }
}

/// What an entry is to the collection (ADR-048 A16 point 3, amending A11 point 6), as
/// [`Systems::group`] decides it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Group<'a> {
    /// A game of the one system its extension names (an unidentified one is imported there).
    System(&'a str),
    /// A game whose system the player gives in the ROM Manager: a disc image, an extension several
    /// systems list, or a set whose primary member names no single system. Its index `system` is
    /// `""`.
    NeedsSystem,
    /// A loose file (on the drive or in an archive) whose extension no system lists and that is no
    /// disc image (a `README.txt`, a `.jpg`, a `.srm` save): never staged, never an entry, only
    /// counted.
    NotAGame,
}

impl<'a> Group<'a> {
    /// The group as the wire and the index write it: a system id, `""` for a game that needs a
    /// system, `None` for not a game.
    pub fn id(self) -> Option<&'a str> {
        match self {
            Group::System(id) => Some(id),
            Group::NeedsSystem => Some(""),
            Group::NotAGame => None,
        }
    }
}

/// The title of an entry no database entry matched (ADR-048 A11 point 6): the file stem of its
/// first member (a set's descriptor), the name without its last extension. A name that only starts
/// with a dot (`.nes`) is its own stem.
pub fn title(file_name: &str) -> &str {
    match file_name.rsplit_once('.') {
        Some((stem, _)) if !stem.is_empty() => stem,
        _ => file_name,
    }
}

/// The systems, in the file's order, and the disc-image extensions.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Systems {
    systems: Vec<System>,
    disc_images: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // the file: `disc_images` and [[system]] blocks only
struct FileDoc {
    #[serde(default)]
    disc_images: Vec<String>,
    #[serde(default)]
    system: Vec<SystemDoc>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // a system: id, name, libretro and the optional extensions and dat
struct SystemDoc {
    id: String,
    name: String,
    libretro: String,
    #[serde(default)]
    extensions: Vec<String>,
    #[serde(default)]
    dat: Option<DatSet>,
}

/// An extension of the file's `extensions` or of a file name: `[a-z0-9]{1,MAX_EXTENSION}`.
pub fn valid_extension(ext: &str) -> bool {
    !ext.is_empty()
        && ext.len() <= MAX_EXTENSION
        && ext
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
}

/// A display string of the service's files (the systems' names, an entry's title and region): not
/// empty, at most `max` bytes, and `ruya_ids::plain_text` (no control character, no direction
/// override).
pub fn display_text(text: &str, max: usize) -> bool {
    !text.is_empty() && text.len() <= max && ruya_ids::plain_text(text)
}

impl Systems {
    /// The systems of the text of a systems file; every rule broken is the error: larger than
    /// `MAX_SYSTEMS_FILE`, not TOML, a top-level key that is not `disc_images` or `system`, a
    /// system key that is not `id`, `name`, `libretro`, `extensions` or `dat`, an id outside
    /// `ruya_ids::valid_system_id` (so also `all` and `manage`), an id written twice, a name that is
    /// not `display_text`, an extension outside `valid_extension` or listed twice by one system or in
    /// `disc_images`, or no system at all.
    pub fn parse(text: &str) -> Result<Systems, String> {
        if text.len() > MAX_SYSTEMS_FILE {
            return Err(format!(
                "{} bytes, more than {MAX_SYSTEMS_FILE}",
                text.len()
            ));
        }
        let doc: FileDoc = toml::from_str(text).map_err(|e| e.to_string())?;
        let mut systems: Vec<System> = Vec::with_capacity(doc.system.len());
        for s in doc.system {
            if !ruya_ids::valid_system_id(&s.id) {
                return Err(format!(
                    "system id {:?} is not [a-z0-9_]{{1,32}} or is reserved",
                    s.id
                ));
            }
            if systems.iter().any(|known| known.id == s.id) {
                return Err(format!("system id {:?} is written twice", s.id));
            }
            for (what, value) in [("name", &s.name), ("libretro", &s.libretro)] {
                if !display_text(value, MAX_NAME) {
                    return Err(format!(
                        "system {}: its {what} is empty, longer than {MAX_NAME} bytes or has a control character",
                        s.id
                    ));
                }
            }
            for (n, ext) in s.extensions.iter().enumerate() {
                if !valid_extension(ext) {
                    return Err(format!(
                        "system {}: the extension {ext:?} is not [a-z0-9]{{1,{MAX_EXTENSION}}}",
                        s.id
                    ));
                }
                if s.extensions[..n].contains(ext) {
                    return Err(format!(
                        "system {}: the extension {ext:?} is written twice",
                        s.id
                    ));
                }
            }
            systems.push(System {
                id: s.id,
                name: s.name,
                libretro: s.libretro,
                extensions: s.extensions,
                dat: s.dat,
            });
        }
        if systems.is_empty() {
            return Err("names no system".into());
        }
        for (n, ext) in doc.disc_images.iter().enumerate() {
            if !valid_extension(ext) {
                return Err(format!(
                    "disc_images: the extension {ext:?} is not [a-z0-9]{{1,{MAX_EXTENSION}}}"
                ));
            }
            if doc.disc_images[..n].contains(ext) {
                return Err(format!(
                    "disc_images: the extension {ext:?} is written twice"
                ));
            }
        }
        Ok(Systems {
            systems,
            disc_images: doc.disc_images,
        })
    }

    /// The systems file at `path` (a regular file, never through a link, at most
    /// `MAX_SYSTEMS_FILE` bytes).
    pub fn read(path: &Path) -> Result<Systems, String> {
        let shown = path.display();
        let (Some(dir), Some(name)) = (path.parent(), path.file_name()) else {
            return Err(format!("{shown}: not a file path"));
        };
        let bytes = ruya_fs::Dir::open(dir)
            .and_then(|d| d.read(Path::new(name), MAX_SYSTEMS_FILE as u64))
            .map_err(|e| format!("{shown}: {e}"))?;
        let text = String::from_utf8(bytes).map_err(|_| format!("{shown}: not UTF-8"))?;
        Systems::parse(&text).map_err(|e| format!("{shown}: {e}"))
    }

    pub fn list(&self) -> &[System] {
        &self.systems
    }

    /// The file's `disc_images`, in its order.
    pub fn disc_images(&self) -> &[String] {
        &self.disc_images
    }

    /// True when `id` is one of the systems.
    pub fn contains(&self, id: &str) -> bool {
        self.get(id).is_some()
    }

    /// The system of `id`, if it is one of the systems.
    pub fn get(&self, id: &str) -> Option<&System> {
        self.systems.iter().find(|s| s.id == id)
    }

    /// The systems an app says it plays, from its AppStream metainfo
    /// `<custom><value key="x-ruya-systems">` (ADR-048 A13.2): the one validator of that value, for
    /// ruya-library's Play-with candidates and the Store's system filter alike. The grammar is
    /// system ids separated by commas, blanks around each allowed; a value with more than
    /// `MAX_DECLARED_SYSTEMS` ids, an empty element or one outside `ruya_ids::valid_system_id` is
    /// refused whole (no system at all: an app that writes garbage plays nothing). An id this file
    /// does not name is dropped; each id counts once, in the value's order.
    pub fn declared(&self, value: &str) -> Vec<String> {
        let ids: Vec<&str> = value.split(',').map(str::trim).collect();
        if ids.len() > MAX_DECLARED_SYSTEMS || !ids.iter().all(|id| ruya_ids::valid_system_id(id)) {
            return Vec::new();
        }
        let mut out: Vec<String> = Vec::new();
        for id in ids {
            if self.contains(id) && !out.iter().any(|known| known == id) {
                out.push(id.to_owned());
            }
        }
        out
    }

    /// The systems that list `ext` (lowercase, without the dot), in the file's order.
    pub fn for_extension(&self, ext: &str) -> Vec<&System> {
        self.listing(ext).collect()
    }

    /// The systems that list `ext`, in the file's order: the one filter of `for_extension` and
    /// `group`.
    fn listing<'a, 'e>(&'a self, ext: &'e str) -> impl Iterator<Item = &'a System> + use<'a, 'e> {
        self.systems
            .iter()
            .filter(move |s| s.extensions.iter().any(|e| e == ext))
    }

    /// The one rule for an entry's group (ADR-048 A16 point 3, amending A11 point 6), given its
    /// first member's name and its primary member's (a loose file is both). The system is the one
    /// the primary's extension (any case, `ruya_ids::extension`) names. Otherwise a set (its
    /// first member a cue, gdi or m3u: `ruya_ids::set_kind`) is always a game, and so is a file
    /// whose extension several systems list or that `disc_images` names: they need a system.
    /// Anything else (another extension, none at all) is not a game. Its one allocation is the
    /// lowercased extension (`ruya_ids::extension`); the import helper asks it for every file of
    /// a drive.
    pub fn group(&self, first: &str, primary: &str) -> Group<'_> {
        let ext = ruya_ids::extension(primary);
        let ext = ext.as_deref().unwrap_or("");
        let mut listing = self.listing(ext);
        match (listing.next(), listing.next()) {
            (Some(only), None) => Group::System(&only.id),
            (Some(_), Some(_)) => Group::NeedsSystem,
            (None, _) if ruya_ids::set_kind(first).is_some() => Group::NeedsSystem,
            (None, _) if self.disc_images.iter().any(|d| d == ext) => Group::NeedsSystem,
            (None, _) => Group::NotAGame,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const GOOD: &str = r#"
[[system]]
id = "nes"
name = "Nintendo Entertainment System"
libretro = "Nintendo - Nintendo Entertainment System"

[[system]]
id = "snes"
name = "Super Nintendo"
libretro = "Nintendo - Super Nintendo Entertainment System"
"#;

    fn one(id: &str) -> String {
        format!("[[system]]\nid = \"{id}\"\nname = \"N\"\nlibretro = \"L\"\n")
    }

    #[test]
    fn a_good_file_is_read_in_order() {
        let s = Systems::parse(GOOD).unwrap();
        let ids: Vec<&str> = s.list().iter().map(|s| s.id.as_str()).collect();
        assert_eq!(ids, ["nes", "snes"]);
        assert_eq!(
            s.list()[1].libretro,
            "Nintendo - Super Nintendo Entertainment System"
        );
        assert!(s.contains("snes"));
        assert!(!s.contains("n64"));
        assert_eq!(s.get("nes").unwrap().name, "Nintendo Entertainment System");
        assert_eq!(s.get("n64"), None);
    }

    /// The file the image ships parses, and every id in it is one `ruya_ids` accepts.
    #[test]
    fn the_image_file_is_valid() {
        let text = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
        let s = Systems::parse(text).unwrap();
        assert!(s.list().len() >= 10, "{}", s.list().len());
    }

    #[test]
    fn a_file_over_the_cap_is_refused() {
        let mut text = one("nes");
        text.push_str(&"#".repeat(MAX_SYSTEMS_FILE));
        let err = Systems::parse(&text).unwrap_err();
        assert!(err.contains("more than"), "{err}");
        // At the cap it is read.
        let mut text = one("nes");
        text.push('#');
        text.push_str(&"x".repeat(MAX_SYSTEMS_FILE - text.len()));
        assert!(Systems::parse(&text).is_ok());
    }

    #[test]
    fn a_duplicate_id_is_refused() {
        let err = Systems::parse(&format!("{}{}", one("nes"), one("nes"))).unwrap_err();
        assert!(err.contains("written twice"), "{err}");
    }

    #[test]
    fn an_id_outside_the_grammar_is_refused() {
        for bad in ["NES", "ps-2", "a b", "", &"x".repeat(33), "a/b", "../x"] {
            let err = Systems::parse(&one(bad)).unwrap_err();
            assert!(err.contains("is not [a-z0-9_]"), "{bad}: {err}");
        }
    }

    #[test]
    fn the_reserved_ids_are_refused() {
        for bad in ["all", "manage"] {
            let err = Systems::parse(&one(bad)).unwrap_err();
            assert!(err.contains("reserved"), "{bad}: {err}");
        }
    }

    #[test]
    fn unknown_fields_are_refused() {
        // A system key (the BIOS needs of A8 are gone: owner decision (a)) and a top-level key.
        let bios = format!("{}bios = [\"scph1001.bin\"]\n", one("psx"));
        let err = Systems::parse(&bios).unwrap_err();
        assert!(err.contains("unknown field"), "{err}");
        let top = format!("version = 1\n{}", one("psx"));
        let err = Systems::parse(&top).unwrap_err();
        assert!(err.contains("unknown field"), "{err}");
    }

    #[test]
    fn a_missing_field_or_a_bad_name_is_refused() {
        assert!(Systems::parse("[[system]]\nid = \"nes\"\nname = \"N\"\n").is_err());
        // As TOML strings: empty, a BEL character, one byte too long.
        let long = format!("\"{}\"", "n".repeat(MAX_NAME + 1));
        for bad in ["\"\"", "\"a\\u0007b\"", &long] {
            let text = format!("[[system]]\nid = \"nes\"\nname = {bad}\nlibretro = \"L\"\n");
            let err = Systems::parse(&text).unwrap_err();
            assert!(err.contains("its name"), "{bad:?}: {err}");
        }
    }

    #[test]
    fn no_system_at_all_is_refused() {
        assert!(Systems::parse("").is_err());
        assert!(Systems::parse("# nothing\n").is_err());
    }

    /// A file of systems, each `(id, extensions as TOML)`.
    fn with_extensions(systems: &[(&str, &str)]) -> Systems {
        let text: String = systems
            .iter()
            .map(|(id, ext)| {
                format!(
                    "[[system]]
id = \"{id}\"
name = \"N\"
libretro = \"L\"
extensions = {ext}
"
                )
            })
            .collect();
        Systems::parse(&text).unwrap()
    }

    #[test]
    fn extensions_are_read_and_default_to_none() {
        let s = with_extensions(&[("snes", r#"["sfc", "smc"]"#), ("nes", "[]")]);
        assert_eq!(s.list()[0].extensions, ["sfc", "smc"]);
        assert!(s.list()[1].extensions.is_empty());
        // A system without the key has none either.
        assert!(Systems::parse(GOOD).unwrap().list()[0]
            .extensions
            .is_empty());
    }

    #[test]
    fn an_extension_outside_the_grammar_or_written_twice_is_refused() {
        let long = format!("\"{}\"", "a".repeat(MAX_EXTENSION + 1));
        for bad in [
            "\"NES\"",
            "\".nes\"",
            "\"\"",
            "\"a-b\"",
            "\"n s\"",
            "\"\\u00e9\"",
            &long,
        ] {
            let text = format!(
                "{}extensions = [{bad}]
",
                one("nes")
            );
            let err = Systems::parse(&text).unwrap_err();
            assert!(err.contains("is not [a-z0-9]{1,8}"), "{bad}: {err}");
        }
        // The longest one is legal.
        let text = format!(
            "{}extensions = [\"{}\"]
",
            one("nes"),
            "a".repeat(MAX_EXTENSION)
        );
        assert!(Systems::parse(&text).is_ok());
        let twice = format!(
            "{}extensions = [\"nes\", \"nes\"]
",
            one("nes")
        );
        let err = Systems::parse(&twice).unwrap_err();
        assert!(err.contains("written twice"), "{err}");
        // A string list only.
        assert!(Systems::parse(&format!(
            "{}extensions = \"nes\"
",
            one("nes")
        ))
        .is_err());
    }

    /// ADR-048 A14: the dat set is `no-intro` or `redump`, optional, and nothing else.
    #[test]
    fn the_dat_set_is_read_and_defaults_to_none() {
        let s = Systems::parse(&format!(
            "{}dat = \"no-intro\"\n{}dat = \"redump\"\n{}",
            one("nes"),
            one("psx"),
            one("chip8")
        ))
        .unwrap();
        let sets: Vec<Option<DatSet>> = s.list().iter().map(|s| s.dat).collect();
        assert_eq!(sets, [Some(DatSet::NoIntro), Some(DatSet::Redump), None]);
        assert_eq!(DatSet::NoIntro.as_str(), "no-intro");
        assert_eq!(DatSet::Redump.as_str(), "redump");
        for bad in ["\"No-Intro\"", "\"tosec\"", "\"\"", "1", "[\"redump\"]"] {
            let text = format!("{}dat = {bad}\n", one("nes"));
            assert!(Systems::parse(&text).is_err(), "{bad}");
        }
    }

    /// Every system the image ships names its dat set: the cartridge systems No-Intro, the disc
    /// systems Redump (each checked against the database on 2026-11-30, RUY-1417). CHIP-8 has none
    /// (the libretro database holds no CHIP-8 dat, RUY-1315): `None`, as ruya-romfetch treats it.
    #[test]
    fn the_image_file_names_a_dat_set_for_every_system() {
        let text = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
        let s = Systems::parse(text).unwrap();
        for system in s.list() {
            let want = match system.id.as_str() {
                "saturn" | "dreamcast" | "psx" | "ps2" | "psp" => Some(DatSet::Redump),
                "chip8" => None,
                _ => Some(DatSet::NoIntro),
            };
            assert_eq!(system.dat, want, "{}", system.id);
        }
    }

    #[test]
    fn the_same_extension_under_several_systems_is_legal() {
        let s = with_extensions(&[("psx", r#"["pbp"]"#), ("psp", r#"["pbp", "cso"]"#)]);
        let ids: Vec<&str> = s
            .for_extension("pbp")
            .iter()
            .map(|s| s.id.as_str())
            .collect();
        assert_eq!(ids, ["psx", "psp"]);
        assert_eq!(s.for_extension("cso").len(), 1);
        assert!(s.for_extension("zip").is_empty());
    }

    /// A loose file's group and title (its first member and its primary are the file).
    fn loose<'a>(s: &'a Systems, name: &'a str) -> (Group<'a>, &'a str) {
        (s.group(name, name), title(name))
    }

    /// ADR-048 A11 point 6 as A16 point 3 amends it: the one system the extension names, the file
    /// stem as the title; several systems or a disc image: it needs a system; an extension nobody
    /// lists, or none at all: not a game.
    #[test]
    fn an_unidentified_file_goes_under_the_one_system_its_extension_names() {
        let mut s = with_extensions(&[
            ("nes", r#"["nes"]"#),
            ("psx", r#"["pbp"]"#),
            ("psp", r#"["pbp", "cso"]"#),
            ("gb", "[]"),
        ]);
        s.disc_images = vec!["chd".into()];
        let system = Group::System;
        assert_eq!(
            loose(&s, "Super Game (USA).nes"),
            (system("nes"), "Super Game (USA)")
        );
        // The extension is read in any case; only the last one counts, the rest is the title.
        assert_eq!(loose(&s, "a.b.NES"), (system("nes"), "a.b"));
        assert_eq!(loose(&s, "Game.cso"), (system("psp"), "Game"));
        // Several systems name pbp, and chd is a disc image: it needs a system, and keeps its stem.
        assert_eq!(loose(&s, "Game.pbp"), (Group::NeedsSystem, "Game"));
        assert_eq!(loose(&s, "Game.CHD"), (Group::NeedsSystem, "Game"));
        // None names zip or gb: not a game.
        assert_eq!(loose(&s, "Game.zip"), (Group::NotAGame, "Game"));
        assert_eq!(loose(&s, "Game.gb"), (Group::NotAGame, "Game"));
        // No extension, a name that only starts with a dot, and an extension beyond the grammar.
        assert_eq!(loose(&s, "Game"), (Group::NotAGame, "Game"));
        assert_eq!(loose(&s, ".nes"), (Group::NotAGame, ".nes"));
        assert_eq!(loose(&s, "Game."), (Group::NotAGame, "Game"));
        assert_eq!(loose(&s, "Game.nes-old"), (Group::NotAGame, "Game"));
        assert_eq!(Group::System("nes").id(), Some("nes"));
        assert_eq!(Group::NeedsSystem.id(), Some(""));
        assert_eq!(Group::NotAGame.id(), None);
    }

    /// A16 point 3: a set (its first member a cue, gdi or m3u) is always a game, of the system its
    /// primary member's extension names, else one that needs a system.
    #[test]
    fn a_set_is_always_a_game_of_its_primary_members_system() {
        let s = with_extensions(&[("dreamcast", r#"["gdi", "cdi"]"#), ("nes", r#"["nes"]"#)]);
        assert_eq!(
            s.group("Game.cue", "Game (Track 1).bin"),
            Group::NeedsSystem
        );
        assert_eq!(s.group("Game.GDI", "track03.bin"), Group::NeedsSystem);
        assert_eq!(s.group("Game.m3u", "Game (Disc 1).iso"), Group::NeedsSystem);
        // A primary of no known kind does not make the set no game.
        assert_eq!(s.group("Game.cue", "Game.txt"), Group::NeedsSystem);
        assert_eq!(
            s.group("Game.m3u", "Disc 1.cdi"),
            Group::System("dreamcast")
        );
        // The same names loose: the descriptor alone is a set's first member, a .txt is no game.
        assert_eq!(s.group("Game.txt", "Game.txt"), Group::NotAGame);
        assert_eq!(
            s.group("x.bin", "x.bin"),
            Group::NotAGame,
            "no disc_images here"
        );
    }

    #[test]
    fn the_image_file_names_an_extension_for_nes_and_leaves_pbp_ambiguous() {
        let text = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
        let s = Systems::parse(text).unwrap();
        assert_eq!(loose(&s, "Zelda.nes"), (Group::System("nes"), "Zelda"));
        assert_eq!(loose(&s, "Zelda.sfc"), (Group::System("snes"), "Zelda"));
        assert_eq!(loose(&s, "Game.pbp"), (Group::NeedsSystem, "Game"));
        // RUY-1315: the first-party CHIP-8 sample's system, the one that names `.ch8`.
        assert_eq!(loose(&s, "Zelda.ch8"), (Group::System("chip8"), "Zelda"));
        assert_eq!(s.for_extension("ch8").len(), 1);
    }

    /// ADR-048 A16 point 3 and 11 over the image's own file: what a drive's other files are (a
    /// readme, a cover, a save: not games), what a disc image is (it needs a system) and that a set
    /// is a game whatever its tracks are called.
    #[test]
    fn the_image_files_groups_tell_games_from_the_rest() {
        let text = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
        let s = Systems::parse(text).unwrap();
        assert_eq!(s.disc_images(), ["bin", "iso", "img", "chd"]);
        for name in [
            "README.txt",
            "cover.jpg",
            "Zelda.srm",
            "Game.sav",
            "notes.pdf",
            "Thumbs.db",
            "Game",
        ] {
            assert_eq!(s.group(name, name), Group::NotAGame, "{name}");
        }
        for name in [
            "Game.cue", "Game.iso", "Game.chd", "Game.bin", "Game.img", "Game.pbp",
        ] {
            assert_eq!(s.group(name, name), Group::NeedsSystem, "{name}");
        }
        // Sets: a cue with its bin, a gdi with its raw track, an m3u of chds: games.
        assert_eq!(
            s.group("Game.cue", "Game (Track 1).bin"),
            Group::NeedsSystem
        );
        assert_eq!(s.group("Game.gdi", "track03.raw"), Group::NeedsSystem);
        assert_eq!(s.group("Game.m3u", "Game (Disc 1).chd"), Group::NeedsSystem);
        assert_eq!(
            s.group("Game.m3u", "Game (Disc 1).cdi"),
            Group::System("dreamcast")
        );
        // Every extension a system lists is a game of that system, or needs one when shared.
        for system in s.list() {
            for ext in &system.extensions {
                let name = format!("x.{ext}");
                let want = if s.for_extension(ext).len() == 1 {
                    Group::System(&system.id)
                } else {
                    Group::NeedsSystem
                };
                assert_eq!(s.group(&name, &name), want, "{name}");
            }
        }
    }

    #[test]
    fn disc_images_are_read_and_checked() {
        let s =
            Systems::parse(&format!("disc_images = [\"iso\", \"chd\"]\n{}", one("ps2"))).unwrap();
        assert_eq!(s.disc_images(), ["iso", "chd"]);
        assert!(Systems::parse(&one("ps2"))
            .unwrap()
            .disc_images()
            .is_empty());
        for (bad, why) in [
            ("[\"ISO\"]", "is not [a-z0-9]"),
            ("[\".iso\"]", "is not [a-z0-9]"),
            ("[\"\"]", "is not [a-z0-9]"),
            ("[\"iso\", \"iso\"]", "written twice"),
        ] {
            let err = Systems::parse(&format!("disc_images = {bad}\n{}", one("ps2"))).unwrap_err();
            assert!(err.contains(why), "{bad}: {err}");
        }
        assert!(Systems::parse(&format!("disc_images = \"iso\"\n{}", one("ps2"))).is_err());
    }

    #[test]
    fn the_title_is_the_file_stem() {
        assert_eq!(title("Game (Disc 1).cue"), "Game (Disc 1)");
        assert_eq!(title("a.b.NES"), "a.b");
        assert_eq!(title("Game"), "Game");
        assert_eq!(title(".nes"), ".nes");
        assert_eq!(title("Game."), "Game");
    }

    /// ADR-048 A13.2: an app's `x-ruya-systems` value. Known ids in the value's order, once each;
    /// an unknown one dropped; garbage of any kind (a bad id, an empty element, too many) refuses
    /// the whole value.
    #[test]
    fn a_declared_systems_value_keeps_the_known_ids_and_refuses_garbage() {
        let s = Systems::parse(GOOD).unwrap();
        assert_eq!(s.declared("snes,nes"), ["snes", "nes"]);
        assert_eq!(s.declared(" nes , snes ,nes"), ["nes", "snes"]);
        assert_eq!(s.declared("nes,n64"), ["nes"], "an unknown id is dropped");
        assert!(s.declared("n64").is_empty());
        for bad in [
            "",
            "nes,",
            "nes,,snes",
            "NES",
            "nes;snes",
            "nes snes",
            "../nes",
            "nes,all",
            &"x".repeat(33),
        ] {
            assert!(s.declared(bad).is_empty(), "{bad:?}");
        }
        let many = |n: usize| vec!["nes"; n].join(",");
        assert_eq!(s.declared(&many(MAX_DECLARED_SYSTEMS)), ["nes"]);
        assert!(s.declared(&many(MAX_DECLARED_SYSTEMS + 1)).is_empty());
    }

    #[test]
    fn the_file_is_read_from_disk() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("systems.toml");
        std::fs::write(&path, GOOD).unwrap();
        assert_eq!(Systems::read(&path).unwrap().list().len(), 2);
        assert!(Systems::read(&dir.path().join("missing.toml")).is_err());
        std::fs::write(&path, "x".repeat(MAX_SYSTEMS_FILE + 1)).unwrap();
        assert!(Systems::read(&path).is_err());
    }
}
