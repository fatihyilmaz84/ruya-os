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
//! An extension may be listed under several systems (`pbp` names the PlayStation and the PSP);
//! `Systems::unidentified` is the rule for a file no database entry matched.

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

/// What to do with a file no database entry matched (ADR-048 A11 point 6).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Unidentified {
    /// Imported as unidentified under the one system its extension names.
    Under { system: String, title: String },
    /// Its extension names no system, or several: listed in the ROM Manager as needing a system.
    NeedsSystem { title: String },
}

/// The systems, in the file's order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Systems(Vec<System>);

#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // the file: [[system]] blocks only
struct FileDoc {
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
    /// `MAX_SYSTEMS_FILE`, not TOML, a key that is not `id`, `name`, `libretro` or `extensions`, an id outside
    /// `ruya_ids::valid_system_id` (so also `all` and `manage`), an id written twice, a name that is
    /// not `display_text`, an extension outside `valid_extension` or listed twice by one system, or no
    /// system at all.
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
        Ok(Systems(systems))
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
        &self.0
    }

    /// True when `id` is one of the systems.
    pub fn contains(&self, id: &str) -> bool {
        self.get(id).is_some()
    }

    /// The system of `id`, if it is one of the systems.
    pub fn get(&self, id: &str) -> Option<&System> {
        self.0.iter().find(|s| s.id == id)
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
        self.0
            .iter()
            .filter(|s| s.extensions.iter().any(|e| e == ext))
            .collect()
    }

    /// The rule for a file that matched no database entry (ADR-048 A11 point 6): its title is its
    /// file stem (the name without its last extension); its system is the one its extension (any
    /// case) names. No extension, an extension no system lists and one several list all give
    /// `NeedsSystem`. A name that only starts with a dot (`.nes`) has no extension.
    pub fn unidentified(&self, file_name: &str) -> Unidentified {
        let (title, ext) = match file_name.rsplit_once('.') {
            Some((stem, ext)) if !stem.is_empty() => (stem, ext.to_ascii_lowercase()),
            _ => (file_name, String::new()),
        };
        let title = title.to_owned();
        match self.for_extension(&ext)[..] {
            [only] => Unidentified::Under {
                system: only.id.clone(),
                title,
            },
            _ => Unidentified::NeedsSystem { title },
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

    fn under(system: &str, title: &str) -> Unidentified {
        Unidentified::Under {
            system: system.into(),
            title: title.into(),
        }
    }

    fn needs(title: &str) -> Unidentified {
        Unidentified::NeedsSystem {
            title: title.into(),
        }
    }

    /// ADR-048 A11 point 6: the one system the extension names, the file stem as the title; no
    /// system or several: it needs a system.
    #[test]
    fn an_unidentified_file_goes_under_the_one_system_its_extension_names() {
        let s = with_extensions(&[
            ("nes", r#"["nes"]"#),
            ("psx", r#"["pbp"]"#),
            ("psp", r#"["pbp", "cso"]"#),
            ("gb", "[]"),
        ]);
        assert_eq!(
            s.unidentified("Super Game (USA).nes"),
            under("nes", "Super Game (USA)")
        );
        // The extension is read in any case; only the last one counts, the rest is the title.
        assert_eq!(s.unidentified("a.b.NES"), under("nes", "a.b"));
        assert_eq!(s.unidentified("Game.cso"), under("psp", "Game"));
        // Several systems name pbp, none names zip or gb: it needs a system, and keeps its stem.
        assert_eq!(s.unidentified("Game.pbp"), needs("Game"));
        assert_eq!(s.unidentified("Game.zip"), needs("Game"));
        assert_eq!(s.unidentified("Game.gb"), needs("Game"));
        // No extension, a name that only starts with a dot, and an extension beyond the grammar.
        assert_eq!(s.unidentified("Game"), needs("Game"));
        assert_eq!(s.unidentified(".nes"), needs(".nes"));
        assert_eq!(s.unidentified("Game."), needs("Game"));
        assert_eq!(s.unidentified("Game.nes-old"), needs("Game"));
    }

    #[test]
    fn the_image_file_names_an_extension_for_nes_and_leaves_pbp_ambiguous() {
        let text = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
        let s = Systems::parse(text).unwrap();
        assert_eq!(s.unidentified("Zelda.nes"), under("nes", "Zelda"));
        assert_eq!(s.unidentified("Zelda.sfc"), under("snes", "Zelda"));
        assert_eq!(s.unidentified("Game.pbp"), needs("Game"));
        // RUY-1315: the first-party CHIP-8 sample's system, the one that names `.ch8`.
        assert_eq!(s.unidentified("Zelda.ch8"), under("chip8", "Zelda"));
        assert_eq!(s.for_extension("ch8").len(), 1);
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
