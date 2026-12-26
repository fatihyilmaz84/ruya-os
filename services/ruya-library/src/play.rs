//! What a `.play` app adds to its library item (RUY-852). A `.play` app is a Flatpak app whose id
//! starts with `play.`; the console wrote its art, `play.json` and `trust.json` into the
//! deployment `<root>/app/play.<id>/current/active/files/` (Flatpak does not export them, there
//! is no metainfo). Nothing here verifies a signature: the tier and the signer are what
//! `ruya-play` recorded at install time.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use ruya_play_format::manifest::{english, RomRequirement};
use ruya_play_format::resolve::Override;
use ruya_systems::Systems;

use crate::catalog::{clip, Item};
use crate::controller::Pads;
use crate::flatpak::read_capped;
use crate::runners::{read_in_place, Resolution};

/// The runners the image ships; the launcher sees them as `/app/runners` (ADR-038). Read-only
/// image data, so the unit's `ProtectSystem=strict` leaves it readable.
pub const RUNNERS_DIR: &str = "/usr/lib/ruyaos/play/runners";

/// More than this in `play.json` or `trust.json` is read as garbled (05 limits `play.json` far
/// below it).
const MAX_JSON_BYTES: u64 = 1024 * 1024;
/// The vetted art, inside `files/`.
const ART_DIR: &str = "share/ruyaos/play/art";
/// What the console decided about the package when it installed it (05 section 7.1), inside
/// `files/`.
pub const TRUST_FILE: &str = "share/ruyaos/play/trust.json";

/// The `.play` fields of a library item (Library1 keys `genres`, `players`, `controller`,
/// `age_rating`, `play_tier`, `play_signer`, `play_signer_key_id`, `play_screenshots`, and the
/// runner keys of its [`Resolution`]).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PlayInfo {
    pub genres: Vec<String>,
    pub players: Option<(u32, u32)>,
    pub controller: Option<String>,
    /// play.json's `controller_pads`: which controller its maker wants the game to see (RUY-2340).
    /// Not served in the item record.
    pub controller_pads: Option<Pads>,
    /// play.json's `run.runner` (`ruya_play_format::limits::RUNNERS`). Not served in the item record.
    pub runner_kind: Option<String>,
    /// OARS attribute to value.
    pub age_rating: Vec<(String, String)>,
    /// `official`, `developer` or `unverified`; none when `trust.json` is missing or garbled.
    pub tier: Option<String>,
    /// The signer's name as `trust.json` holds it (`signer_name`); none with no tier or no name,
    /// also for a signer that has only a key id.
    pub signer: Option<String>,
    /// The signer's key id exactly as `trust.json` holds it (`signer_id`); none with no tier or
    /// no signer. Never computed here.
    pub signer_key_id: Option<String>,
    /// The 1080p screenshots in order, at most `MAX_SCREENSHOTS`; empty when there are none.
    pub screenshots: Vec<String>,
    /// What the launch would run the game with, the package's default choice (RUY-903).
    pub resolution: Resolution,
    /// play.json's display version ("1.4.2"); none when it has none (RUY-137: an installation's
    /// version).
    pub version: Option<String>,
    /// The player's ROM the package needs (`requires.rom`, RUY-1985); none when it needs none.
    pub requires_rom: Option<PlayRom>,
}

/// A port that needs the player's own copy of a game (`requires.rom`, ADR-039 amendment): the
/// Library1 keys `play_rom_system`, `play_rom_system_name`, `play_rom_name`, `play_rom_size`,
/// `play_rom_matches` and `play_rom_match_labels`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlayRom {
    /// The validated `requires.rom` entry (its system, name and dumps).
    pub need: RomRequirement,
    /// The system's display name from `systems.toml`; the id when the file does not name it.
    pub system_name: String,
    /// The game's name as the library shows a title: English, else the first language
    /// ([`english`], the rule `title` follows), cleaned by `catalog::clip`.
    pub name: String,
    /// The ROM items (`rom:<entry-id>`) of the collection the package can use, in the launcher's
    /// pick order (`romlink::link`); empty when none is there, `None` until the collection was
    /// read once in this run: whether the player has a copy cannot be told then.
    pub matches: Option<Vec<String>>,
    /// The label the package gives the dump a match is, by the match's id, cleaned by
    /// `catalog::clip` (`romlink::link`); a match of a dump without one is not here. Display only.
    pub match_labels: BTreeMap<String, String>,
}

impl PlayRom {
    /// The entry `need` of a package, its system named by `systems`; no match yet.
    pub fn new(need: RomRequirement, systems: Option<&Systems>) -> PlayRom {
        let system = need.system.as_str();
        let system_name = systems.map_or(system, |s| s.name_of(system)).to_owned();
        let name = english(&need.name).and_then(clip).unwrap_or_default();
        PlayRom {
            need,
            system_name,
            name,
            matches: None,
            match_labels: BTreeMap::new(),
        }
    }
}

/// The JSON of the file at `path`: a regular file that is no link (`flatpak::read_capped` reads it,
/// at most `MAX_JSON_BYTES`).
fn read_json(path: &Path) -> Option<serde_json::Value> {
    if !std::fs::symlink_metadata(path).ok()?.is_file() {
        return None;
    }
    serde_json::from_slice(&read_capped(path, MAX_JSON_BYTES)?).ok()
}

/// `json` when it is a trust record in the format this version reads.
pub fn trust_record(json: serde_json::Value) -> Option<serde_json::Value> {
    (json.get("format").and_then(serde_json::Value::as_u64) == Some(1)).then_some(json)
}

/// At most this many genres (05 section 4).
const MAX_GENRES: usize = 4;

fn text(v: &serde_json::Value, key: &str) -> Option<String> {
    v.get(key)?.as_str().and_then(clip)
}

/// The name in English, else the first language (the library has no player language).
fn title(manifest: &serde_json::Value) -> Option<String> {
    let names = manifest.get("name")?.as_object()?;
    let pick = |v: &serde_json::Value| v.as_str().and_then(clip);
    names
        .get("en")
        .and_then(pick)
        .or_else(|| names.values().find_map(pick))
}

fn players(manifest: &serde_json::Value) -> Option<(u32, u32)> {
    let p = manifest.get("players")?;
    let n = |k: &str| {
        p.get(k)
            .and_then(serde_json::Value::as_u64)
            .map(|n| u32::try_from(n).unwrap_or(u32::MAX))
    };
    Some((n("min")?, n("max")?))
}

fn age_rating(manifest: &serde_json::Value) -> Vec<(String, String)> {
    let Some(content) = manifest
        .get("age_rating")
        .and_then(|a| a.get("content"))
        .and_then(serde_json::Value::as_object)
    else {
        return Vec::new();
    };
    let mut out: Vec<(String, String)> = content
        .iter()
        .filter_map(|(k, v)| Some((k.clone(), v.as_str()?.to_owned())))
        .collect();
    out.sort();
    out
}

/// The language keys of a per-language logo, in the order the importer numbers `logo-<n>`
/// (the sorted keys of the `art.logo` map); empty when the logo is one file.
fn logo_langs(manifest: &serde_json::Value) -> Vec<String> {
    let mut langs: Vec<String> = manifest
        .get("art")
        .and_then(|a| a.get("logo"))
        .and_then(serde_json::Value::as_object)
        .map(|m| m.keys().cloned().collect())
        .unwrap_or_default();
    langs.sort();
    langs
}

fn regular_files(dir: &Path) -> Vec<PathBuf> {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut files: Vec<PathBuf> = entries
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .map(|e| e.path())
        .collect();
    files.sort();
    files
}

/// The art roles of the vetted art folder and its screenshots: its files, and the files of each
/// `logo-<n>` folder with the language the manifest gives that number.
fn art(art_dir: &Path, manifest: &serde_json::Value) -> (Vec<(String, String)>, Vec<String>) {
    let langs = logo_langs(manifest);
    let mut slots: Vec<(Option<String>, Vec<PathBuf>)> = vec![(None, regular_files(art_dir))];
    if let Ok(entries) = std::fs::read_dir(art_dir) {
        let mut dirs: Vec<(usize, PathBuf)> = entries
            .flatten()
            .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
            .filter_map(|e| {
                let n = e
                    .file_name()
                    .to_str()?
                    .strip_prefix("logo-")?
                    .parse::<usize>()
                    .ok()?;
                Some((n, e.path()))
            })
            .collect();
        dirs.sort();
        for (n, dir) in dirs {
            slots.push((langs.get(n).cloned(), regular_files(&dir)));
        }
    }
    let (roles, screenshots) = ruya_play_art::art_roles(
        slots
            .iter()
            .map(|(lang, files)| (lang.as_deref(), files.as_slice())),
    );
    // An installed app has no Play1 record, so the game page gets its screenshots and the
    // trailer's poster from here too.
    (
        roles.into_iter().collect(),
        screenshots
            .into_iter()
            .take(usize::from(ruya_play_art::MAX_SCREENSHOTS))
            .collect(),
    )
}

/// Reads the deployment of `play.<id>` below `root` into `item`: the title and the `.play`
/// fields from `play.json`, the art, the tier and signer from `trust.json`, and the runner the
/// launch would use against the image's `runners` and the ROM it needs (`systems` names its
/// system). An app that has no
/// readable `play.json` (not deployed, missing, garbled) is left as it is: a plain item.
pub fn enrich(
    item: &mut Item,
    flatpak_id: &str,
    root: &Path,
    runners: &Path,
    systems: Option<&Systems>,
) {
    let Some(files) = deployment_files(root, flatpak_id) else {
        return;
    };
    let Some(manifest) = read_json(&files.join("play.json")).filter(serde_json::Value::is_object)
    else {
        return;
    };
    if let Some(t) = title(&manifest) {
        item.title = t;
    }
    let (roles, screenshots) = art(&files.join(ART_DIR), &manifest);
    item.art = roles;
    let trust = read_json(&files.join(TRUST_FILE)).and_then(trust_record);
    let tier = trust
        .as_ref()
        .and_then(|t| text(t, "tier"))
        .filter(|t| matches!(t.as_str(), "official" | "developer" | "unverified"));
    // A tier-less item has no signer either: both come from the same file. A key without a name
    // has no name here (RUY-1201): the key id is served on its own as `signer_key_id`.
    let signer = tier
        .as_ref()
        .and(trust.as_ref().and_then(|t| text(t, "signer_name")));
    let signer_key_id = tier
        .as_ref()
        .and(trust.as_ref().and_then(|t| text(t, "signer_id")));
    let mut info = PlayInfo {
        genres: manifest
            .get("genres")
            .and_then(serde_json::Value::as_array)
            .map(|g| {
                g.iter()
                    .filter_map(|s| s.as_str().and_then(clip))
                    .take(MAX_GENRES)
                    .collect()
            })
            .unwrap_or_default(),
        players: players(&manifest),
        controller: text(&manifest, "controller"),
        controller_pads: text(&manifest, "controller_pads").and_then(|word| Pads::parse(&word)),
        runner_kind: manifest.get("run").and_then(|run| text(run, "runner")),
        age_rating: age_rating(&manifest),
        tier,
        signer,
        signer_key_id,
        screenshots,
        version: text(&manifest, "version"),
        ..PlayInfo::default()
    };
    // One load of the package (the launcher's): the resolution and requires.rom from the checked
    // play.json. Off Linux there is no launcher file system: neither is read.
    if let Some(package) = read_in_place(&files, runners, Override::PackageDefault) {
        info.resolution = package.resolution;
        info.requires_rom = package.requires_rom.map(|need| PlayRom::new(need, systems));
    }
    item.play = Some(info);
}

/// The deployed files of the `.play` app `play.<id>` below the Flatpak installation `root`
/// (`<root>/app/play.<id>/current/active/files`); none for an id that is not a `.play` one or
/// would leave the folder.
pub fn deployment_files(root: &Path, flatpak_id: &str) -> Option<PathBuf> {
    if !flatpak_id.starts_with("play.")
        || flatpak_id.len() == "play.".len()
        || flatpak_id.contains(['/', '\\'])
        || flatpak_id.chars().any(char::is_control)
    {
        return None;
    }
    Some(
        root.join("app")
            .join(flatpak_id)
            .join("current")
            .join("active")
            .join("files"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_play_format::manifest::{Localized, RomDump};

    fn need(system: &str, names: &[(&str, &str)]) -> RomRequirement {
        RomRequirement {
            system: system.into(),
            name: names
                .iter()
                .map(|(k, v)| (k.to_string(), v.to_string()))
                .collect::<Localized>(),
            dumps: vec![RomDump {
                sha1: "a".repeat(40),
                label: None,
                size: None,
            }],
        }
    }

    /// ADR-039 amendment 3: the size shown for the package is its first dump's, never another's.
    #[test]
    fn a_ports_rom_has_the_size_of_its_first_dump() {
        let mut need = need("chip8", &[("en", "Pong")]);
        need.dumps.push(RomDump {
            sha1: "b".repeat(40),
            label: None,
            size: Some(9),
        });
        assert_eq!(PlayRom::new(need.clone(), None).need.size(), None);
        need.dumps[0].size = Some(7);
        assert_eq!(PlayRom::new(need, None).need.size(), Some(7));
    }

    /// RUY-1985: the system's name is systems.toml's, else its id; the game's name is the English
    /// one (the rule a title follows), else the first, cleaned like every outside text.
    #[test]
    fn a_ports_rom_is_named_like_a_title_and_its_system_like_a_roms() {
        let systems = Systems::parse(
            "[[system]]\nid = \"megadrive\"\nname = \"Mega Drive\"\nlibretro = \"M\"\n",
        )
        .unwrap();
        let named = PlayRom::new(
            need(
                "megadrive",
                &[("de", "Laternenfall"), ("en", " Lantern\u{7}fall ")],
            ),
            Some(&systems),
        );
        assert_eq!(named.system_name, "Mega Drive");
        assert_eq!(named.name, "Lanternfall");
        assert!(named.matches.is_none(), "the collection was not asked");
        assert_eq!(
            PlayRom::new(need("chip8", &[("en", "Pong")]), Some(&systems)).system_name,
            "chip8",
            "a system the file does not name reads as its id"
        );
        assert_eq!(
            PlayRom::new(need("megadrive", &[("en", "Pong")]), None).system_name,
            "megadrive",
            "no systems file"
        );
        assert_eq!(
            PlayRom::new(
                need("megadrive", &[("de", "Laternenfall"), ("fr", "Lanterne")]),
                None
            )
            .name,
            "Laternenfall",
            "no English: the first language"
        );
    }
}
