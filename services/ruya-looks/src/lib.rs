//! The looks a profile can have (RUY-74, 04 section 5.19): one data file,
//! `/usr/share/ruyaos/looks/looks.toml`, with the avatars and the colours a person chooses from.
//! This crate is its one reader.
//!
//! ```toml
//! [[color]]
//! id = "red"
//! value = "#c8372b"
//!
//! [[avatar]]
//! id = "robot"
//! name = "Robot"
//! name_tr = "Robot"
//! licence = "CC-BY-SA-4.0"
//! source = "image/avatars/svg/robot.svg"
//! ```

use std::path::Path;

use serde::Deserialize;

/// The image's catalogue.
pub const LOOKS_FILE: &str = "/usr/share/ruyaos/looks/looks.toml";
/// The image's catalogue as built into a developer tool (feature `image-copy`), as
/// `ruya_systems::IMAGE_SYSTEMS`: ruya-platform's mock (RUY-2362). A service reads [`LOOKS_FILE`].
#[cfg(feature = "image-copy")]
pub const IMAGE_LOOKS: &str =
    include_str!("../../../image/rootfs/usr/share/ruyaos/looks/looks.toml");
/// The disc of a temporary guest, who chooses no colour (04 section 5.19), as 0xRRGGBB.
pub const GUEST_GREY: u32 = 0x5a_64_78;
/// The largest catalogue read, in bytes.
pub const MAX_LOOKS_FILE: usize = 64 * 1024;
/// The longest id, in bytes (`[a-z0-9_]{1,MAX_ID}`).
pub const MAX_ID: usize = 32;

/// One colour: what a profile stores and what is drawn.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Color {
    pub id: String,
    /// `#rrggbb`, lowercase.
    pub value: String,
}

/// One avatar: what a profile stores. Its picture is `avatars/<id>.png` beside the catalogue.
/// `scripts/lint-looks.ps1` asks the image's entries for every field; a reader needs the id only.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Avatar {
    pub id: String,
    /// The spoken name, in English and in Turkish.
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub name_tr: String,
    /// The picture's SPDX licence and the file it was drawn in.
    #[serde(default)]
    pub licence: String,
    #[serde(default)]
    pub source: String,
}

/// The catalogue. The default is an empty one: it has no avatar and no colour to choose.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Looks {
    colors: Vec<Color>,
    avatars: Vec<Avatar>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FileDoc {
    #[serde(default)]
    color: Vec<Color>,
    #[serde(default)]
    avatar: Vec<Avatar>,
}

fn valid_id(id: &str) -> bool {
    (1..=MAX_ID).contains(&id.len())
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
}

fn valid_value(value: &str) -> bool {
    value.strip_prefix('#').is_some_and(|hex| {
        hex.len() == 6
            && hex
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    })
}

/// Every id valid and written once.
fn check_ids<'a>(what: &str, ids: impl Iterator<Item = &'a str>) -> Result<(), String> {
    let mut seen: Vec<&str> = Vec::new();
    for id in ids {
        if !valid_id(id) {
            return Err(format!("{what} id {id:?} is not [a-z0-9_]{{1,{MAX_ID}}}"));
        }
        if seen.contains(&id) {
            return Err(format!("{what} id {id:?} is written twice"));
        }
        seen.push(id);
    }
    Ok(())
}

impl Looks {
    /// The catalogue of a file's text. An error for a file over `MAX_LOOKS_FILE`, one that is not
    /// TOML, a key that is not listed above, a bad or a double id, a value that is not `#rrggbb` and
    /// a file without a colour. A file without an avatar is a good one.
    pub fn parse(text: &str) -> Result<Looks, String> {
        if text.len() > MAX_LOOKS_FILE {
            return Err(format!("{} bytes, more than {MAX_LOOKS_FILE}", text.len()));
        }
        let doc: FileDoc = toml::from_str(text).map_err(|e| e.to_string())?;
        check_ids("color", doc.color.iter().map(|c| c.id.as_str()))?;
        check_ids("avatar", doc.avatar.iter().map(|a| a.id.as_str()))?;
        if let Some(bad) = doc.color.iter().find(|c| !valid_value(&c.value)) {
            return Err(format!(
                "color {}: {:?} is not #rrggbb in lowercase",
                bad.id, bad.value
            ));
        }
        if doc.color.is_empty() {
            return Err("names no color".into());
        }
        Ok(Looks {
            colors: doc.color,
            avatars: doc.avatar,
        })
    }

    /// The catalogue at `path` (a regular file, never through a link, at most `MAX_LOOKS_FILE`
    /// bytes).
    pub fn read(path: &Path) -> Result<Looks, String> {
        let text = ruya_fs::read_text(path, MAX_LOOKS_FILE as u64)?;
        Looks::parse(&text).map_err(|e| format!("{}: {e}", path.display()))
    }

    /// The colours, in the file's order.
    pub fn colors(&self) -> &[Color] {
        &self.colors
    }

    /// The avatars, in the file's order.
    pub fn avatars(&self) -> &[Avatar] {
        &self.avatars
    }

    pub fn has_color(&self, id: &str) -> bool {
        self.colors.iter().any(|c| c.id == id)
    }

    pub fn has_avatar(&self, id: &str) -> bool {
        self.avatars.iter().any(|a| a.id == id)
    }

    /// A stored colour as it is shown: itself, or the first one when the catalogue does not have it
    /// ("" from an empty catalogue).
    pub fn color_or_first<'a>(&'a self, id: &'a str) -> &'a str {
        if self.has_color(id) {
            id
        } else {
            self.colors.first().map_or("", |c| &c.id)
        }
    }

    /// The colour that is drawn for the `color` of Profiles1's ListLooks, as 0xRRGGBB: a temporary
    /// guest ("") is [`GUEST_GREY`], a colour the catalogue does not have the first one, and from
    /// an empty catalogue everybody is grey.
    pub fn rgb_of(&self, id: &str) -> u32 {
        if id.is_empty() {
            return GUEST_GREY;
        }
        let shown = self.color_or_first(id);
        let color = self.colors.iter().find(|c| c.id == shown);
        color
            .and_then(|c| u32::from_str_radix(c.value.strip_prefix('#')?, 16).ok())
            .unwrap_or(GUEST_GREY)
    }

    /// A stored avatar as it is shown: itself, or "" (the letter) when the catalogue does not have it.
    pub fn avatar_or_letter<'a>(&self, id: &'a str) -> &'a str {
        if self.has_avatar(id) {
            id
        } else {
            ""
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const TWO: &str = "[[color]]\nid = \"red\"\nvalue = \"#c8372b\"\n\
                       [[color]]\nid = \"sky_2\"\nvalue = \"#1974ad\"\n\
                       [[avatar]]\nid = \"robot\"\n";

    #[test]
    fn a_catalogue_reads_in_its_order() {
        let looks = Looks::parse(TWO).unwrap();
        let ids: Vec<&str> = looks.colors().iter().map(|c| c.id.as_str()).collect();
        assert_eq!(ids, ["red", "sky_2"]);
        assert_eq!(looks.avatars()[0].id, "robot");
        assert!(looks.has_color("red") && !looks.has_color("robot") && !looks.has_color(""));
        assert!(looks.has_avatar("robot") && !looks.has_avatar("red") && !looks.has_avatar(""));
    }

    #[test]
    fn an_unknown_colour_is_the_first_and_an_unknown_avatar_the_letter() {
        let looks = Looks::parse(TWO).unwrap();
        assert_eq!(looks.color_or_first("sky_2"), "sky_2");
        assert_eq!(looks.color_or_first("#3a5bd9"), "red");
        assert_eq!(looks.avatar_or_letter("robot"), "robot");
        assert_eq!(looks.avatar_or_letter("#3a5bd9"), "");
        assert_eq!(Looks::default().color_or_first("red"), "");
    }

    #[test]
    fn a_colour_as_a_number_is_grey_for_a_guest_and_without_a_catalogue() {
        let looks = Looks::parse(TWO).unwrap();
        assert_eq!(looks.rgb_of("red"), 0xc8_37_2b);
        assert_eq!(looks.rgb_of("sky_2"), 0x19_74_ad);
        assert_eq!(looks.rgb_of("gone"), 0xc8_37_2b, "the first one");
        assert_eq!(looks.rgb_of(""), GUEST_GREY, "a temporary guest");
        assert_eq!(Looks::default().rgb_of("red"), GUEST_GREY);
    }

    #[test]
    fn a_bad_catalogue_is_refused_whole() {
        let color = |id: &str, value: &str| format!("[[color]]\nid = {id:?}\nvalue = {value:?}\n");
        let red = color("red", "#c8372b");
        for (text, says) in [
            (String::new(), "names no color"),
            ("[[avatar]]\nid = \"robot\"\n".into(), "names no color"),
            ("not toml".into(), "TOML"),
            (color("Red", "#c8372b"), "is not [a-z0-9_]"),
            (color("", "#c8372b"), "is not [a-z0-9_]"),
            (color(&"a".repeat(33), "#c8372b"), "is not [a-z0-9_]"),
            (format!("{red}{red}"), "written twice"),
            (color("red", "#C8372B"), "is not #rrggbb"),
            (color("red", "c8372b"), "is not #rrggbb"),
            (color("red", "#c8372"), "is not #rrggbb"),
            (format!("{red}name = \"Red\"\n"), "unknown field"),
            (format!("{red}[[theme]]\nid = \"x\"\n"), "unknown field"),
            (format!("{red}[[avatar]]\nid = \"a/b\"\n"), "avatar id"),
            (format!("{red}#{}", "x".repeat(MAX_LOOKS_FILE)), "more than"),
        ] {
            let err = Looks::parse(&text).unwrap_err();
            assert!(err.contains(says), "{says}: {err}");
        }
    }

    #[test]
    fn a_missing_file_is_an_error_that_names_it() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("looks.toml");
        assert!(Looks::read(&path).unwrap_err().contains("looks.toml"));
        std::fs::write(&path, TWO).unwrap();
        assert_eq!(Looks::read(&path), Looks::parse(TWO));
    }
}
