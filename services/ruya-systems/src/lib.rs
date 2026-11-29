//! The systems the collection knows (ADR-048 A8, A10 point 7): one data file,
//! `/usr/share/ruyaos/systems.toml`, with an id, a display name and the libretro database name per
//! system, and nothing else (no BIOS: owner decision (a)). The id grammar is `ruya_ids`'s
//! (`valid_system_id`: `[a-z0-9_]{1,32}`, `all` and `manage` reserved); this crate is the one
//! reader of the file, shared by `ruya-gamedata` (its `ListSystems`) and `ruya-platform` (the
//! `roms.<system>` keys it accepts); neither has a second parser (a test holds that).
//!
//! ```toml
//! [[system]]
//! id = "nes"
//! name = "Nintendo Entertainment System"
//! libretro = "Nintendo - Nintendo Entertainment System"
//! ```

use std::path::Path;

use serde::Deserialize;

/// The image's systems file.
pub const SYSTEMS_FILE: &str = "/usr/share/ruyaos/systems.toml";
/// The largest systems file read, in bytes.
pub const MAX_SYSTEMS_FILE: usize = 64 * 1024;
/// The longest display name or libretro database name, in bytes.
pub const MAX_NAME: usize = 128;

/// One system of the file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct System {
    pub id: String,
    pub name: String,
    pub libretro: String,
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
#[serde(deny_unknown_fields)] // a system: exactly id, name, libretro
struct SystemDoc {
    id: String,
    name: String,
    libretro: String,
}

/// A display string of the service's files (the systems' names, an entry's title and region): not
/// empty, at most `max` bytes, and `ruya_ids::plain_text` (no control character, no direction
/// override).
pub fn display_text(text: &str, max: usize) -> bool {
    !text.is_empty() && text.len() <= max && ruya_ids::plain_text(text)
}

impl Systems {
    /// The systems of the text of a systems file; every rule broken is the error: larger than
    /// `MAX_SYSTEMS_FILE`, not TOML, a key that is not `id`, `name` or `libretro`, an id outside
    /// `ruya_ids::valid_system_id` (so also `all` and `manage`), an id written twice, a name that is
    /// not `display_text`, or no system at all.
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
            systems.push(System {
                id: s.id,
                name: s.name,
                libretro: s.libretro,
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
        self.0.iter().any(|s| s.id == id)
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
