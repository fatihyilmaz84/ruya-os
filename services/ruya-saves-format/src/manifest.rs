//! `manifest.json`: what one version in the profile's store holds (08 §3.2, §3.5). It is the file
//! written last, so a folder without one is no version.
//!
//! The store is read as hostile too: code that runs unsandboxed as the profile can change it. A
//! manifest that breaks a rule here is damaged; it is shown, never restored and never cleared by the
//! console.

use std::collections::HashSet;

use serde::{Deserialize, Serialize};

use crate::limits::{
    MAX_FILES, MAX_MANIFEST, MAX_NUMBER, MAX_SLOTS, MAX_VERSION, PROGRESS_CHARS, TITLE_CHARS,
};
use crate::names::{valid_compat, valid_game, valid_path, valid_slot, valid_system};
use crate::slot::{valid_text, Generation, Slot, SlotKind};
use ruya_play_format::table::is_sha256_hex;

/// The file that makes a folder a version.
pub const MANIFEST_JSON: &str = "manifest.json";
/// The one format this console writes and restores.
pub const FORMAT: u64 = 1;
/// Bytes of an app's version text.
const MAX_APP_VERSION: usize = 64;
/// Bytes of a maker (ADR-064): `play:<claim>`, or `remote:` and a remote's name.
const MAX_MAKER: usize = 300;

/// Why a version was made (08 §3.2).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Reason {
    /// The game ended, by itself or by Stop.
    Played,
    /// The game ended in another way.
    Crashed,
    /// Changed at sign-in: nobody saw how the game ended (a power cut), so it may be torn.
    Found,
    /// The player asked for a copy.
    Kept,
    /// The present data, before a restore.
    BeforeRestore,
    /// The present data, before a fresh start.
    BeforeFresh,
    /// The saves the player deleted.
    Deleted,
}

/// The keys with the same meaning in every format, now and later: a console that went back to an older
/// image still lists and counts a newer version.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Head {
    pub format: u64,
    /// The place in the app's row of versions: one above the highest there was. The order of
    /// versions is this, never a clock. The version's name has it too ([`crate::names::version_name`]).
    pub n: u64,
    /// The app's `<game>` folder; absent for the app's whole block.
    #[serde(default)]
    pub game: Option<String>,
    /// Seconds since 1970, the console's clock. Absent: a delete of an unknown time.
    #[serde(default)]
    pub time: Option<i64>,
    #[serde(default)]
    pub kept: bool,
    /// The full size of its files.
    pub bytes: u64,
}

/// A manifest of format 1.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Manifest {
    pub format: u64,
    pub n: u64,
    pub app: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub game: Option<String>,
    /// The game's name and system, from its slots.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub system: Option<String>,
    /// When it was made, by the console's clock, right or not. A `deleted` one has a time only from a
    /// clock that was known to be right, as its 30 days are counted from it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub time: Option<i64>,
    pub reason: Reason,
    /// The player keeps it: the console never clears it.
    pub kept: bool,
    /// Only with `deleted`: it was all the game had.
    #[serde(default)]
    pub all: bool,
    /// What was installed then (ADR-064), as far as it was known.
    #[serde(flatten)]
    pub build: Build,
    pub bytes: u64,
    /// The states were left out for their size.
    #[serde(default)]
    pub states_left_out: bool,
    /// The slots the game had that are not in it: damaged, of a newer format, over the limit, or states
    /// left out for their size. An older version that holds one stays (08 §3.3).
    #[serde(default)]
    pub slots_left_out: Vec<SlotName>,
    /// The SHA-256 over path, size, times and inode of every source file: whether anything differs.
    pub sources: String,
    pub slots: Vec<SlotRecord>,
    pub files: Vec<FileRecord>,
}

/// The app a version was made with.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Build {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app_version: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub commit: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub maker: Option<String>,
}

impl Build {
    /// Whether each part that is there has its form.
    pub fn is_valid(&self) -> bool {
        let text = |s: &Option<String>, max| {
            s.as_ref()
                .is_none_or(|s| !s.is_empty() && s.len() <= max && ruya_ids::plain_text(s))
        };
        text(&self.app_version, MAX_APP_VERSION)
            && text(&self.maker, MAX_MAKER)
            && (self.commit.as_deref()).is_none_or(ruya_flatpak::valid_checksum)
    }
}

/// A slot of a game by its name.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct SlotName {
    pub kind: SlotKind,
    pub slot: String,
}

/// One slot in a version: what its `slot.json` said of the write that was taken.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SlotRecord {
    pub kind: SlotKind,
    pub slot: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub progress: Option<String>,
    pub saved_at: u64,
    pub size: u64,
    pub play_seconds: u64,
    pub auto: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub compat: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub format_id: Option<String>,
    /// It is the write before the last one, which was damaged.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub previous: bool,
}

impl SlotRecord {
    /// The record of the slot `slot` with its write `of`: the last one, or the one before (`previous`).
    pub fn new(kind: SlotKind, slot: &str, of: &Generation, previous: bool) -> SlotRecord {
        SlotRecord {
            kind,
            slot: slot.to_owned(),
            title: of.title.clone(),
            progress: of.progress.clone(),
            saved_at: of.saved_at,
            size: of.size,
            play_seconds: of.play_seconds,
            auto: of.auto,
            compat: of.compat.clone(),
            format_id: of.format_id.clone(),
            previous,
        }
    }

    pub(crate) fn is_valid(&self) -> bool {
        let shown = |s: &Option<String>, max| s.as_ref().is_none_or(|s| valid_text(s, max));
        let id = |s: &Option<String>| s.as_deref().is_none_or(valid_compat);
        valid_slot(&self.slot)
            && shown(&self.title, TITLE_CHARS)
            && shown(&self.progress, PROGRESS_CHARS)
            && self.saved_at <= MAX_NUMBER
            && self.play_seconds <= MAX_NUMBER
            && id(&self.compat)
            && id(&self.format_id)
    }
}

/// The folder of the app a file is below.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Root {
    Data,
    Config,
}

impl Root {
    pub const ALL: [Root; 2] = [Root::Data, Root::Config];

    /// Its folder in `~/.var/app/<id>` and in a version.
    pub fn folder(self) -> &'static str {
        match self {
            Root::Data => "data",
            Root::Config => "config",
        }
    }
}

/// One file of a version, at `<root>/<path>` below the version's folder as below the app's.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileRecord {
    pub root: Root,
    pub path: String,
    pub size: u64,
    pub sha256: String,
    /// The source's permission bits; the copy itself is 0600.
    pub mode: u32,
    /// The source's last change, in nanoseconds since 1970.
    pub modified: i64,
}

/// What a `manifest.json` is.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Found {
    Version(Box<Manifest>),
    /// Of a newer format: listed, never restored, changed or cleared by the console.
    Newer(Head),
    Damaged,
}

impl Manifest {
    /// The name and system of a game in a version made from `slots`, the first that has one.
    pub fn name_after<'a>(&mut self, slots: impl IntoIterator<Item = &'a Slot>) {
        for slot in slots {
            self.title = self.title.take().or_else(|| slot.game_title.clone());
            self.system = self.system.take().or_else(|| slot.system.clone());
        }
    }

    /// The file's bytes; `None` when they are over [`MAX_MANIFEST`].
    pub fn encode(&self) -> Option<Vec<u8>> {
        let bytes = serde_json::to_vec(self).ok()?;
        (bytes.len() as u64 <= MAX_MANIFEST).then_some(bytes)
    }

    fn is_valid(&self, app: &str) -> bool {
        let mut paths = HashSet::new();
        let mut total = 0u64;
        let files = self.files.iter().all(|f| {
            total = total.saturating_add(f.size);
            valid_path(&f.path)
                && is_sha256_hex(&f.sha256)
                && f.mode <= 0o777
                && paths.insert((f.root, f.path.as_str()))
        });
        let mut names = HashSet::new();
        let slots = self
            .slots
            .iter()
            .all(|s| s.is_valid() && names.insert((s.kind, s.slot.as_str())));
        let left_out = &self.slots_left_out;
        let left_out_valid = left_out.len() <= MAX_FILES
            && left_out
                .iter()
                .all(|s| valid_slot(&s.slot) && names.insert((s.kind, s.slot.as_str())));
        let title = (self.title.as_ref()).is_none_or(|t| valid_text(t, TITLE_CHARS));
        self.app == app
            && files
            && slots
            && title
            && self.files.len() <= MAX_FILES
            && self.slots.len() <= MAX_SLOTS
            && left_out_valid
            && (self.time.is_some() || self.reason == Reason::Deleted)
            && (self.game.is_some() || (self.slots.is_empty() && left_out.is_empty()))
            && self.system.as_deref().is_none_or(valid_system)
            && self.build.is_valid()
            && total == self.bytes
            && self.bytes <= MAX_VERSION
            && is_sha256_hex(&self.sources)
    }
}

impl Head {
    fn is_valid(&self) -> bool {
        self.n <= MAX_NUMBER
            && (self.time).is_none_or(|time| (0..=MAX_NUMBER as i64).contains(&time))
            && self.bytes <= MAX_NUMBER
            && self.game.as_deref().is_none_or(valid_game)
    }
}

/// Which of the `times` of an app's versions, the oldest version first, can be right when it is `now`: none that
/// is still to come, and none before that of an older version. A delete with another one counts as one of an
/// unknown time (08 §3.3).
pub fn known_times(times: impl IntoIterator<Item = Option<i64>>, now: i64) -> Vec<bool> {
    let mut latest = i64::MIN;
    let known = times.into_iter().map(|time| {
        let time = time.filter(|time| *time <= now);
        let known = time.is_some_and(|time| time >= latest);
        latest = latest.max(time.unwrap_or(latest));
        known
    });
    known.collect()
}

/// Reads the bytes of the manifest of the version number `n` in the store of `app`.
pub fn parse(bytes: &[u8], app: &str, n: u64) -> Found {
    let head = serde_json::from_slice::<Head>(bytes).ok();
    let Some(head) = head.filter(|head| head.is_valid() && head.n == n) else {
        return Found::Damaged;
    };
    if head.format > FORMAT {
        return Found::Newer(head);
    }
    match serde_json::from_slice::<Manifest>(bytes) {
        Ok(m) if m.format == FORMAT && m.is_valid(app) => Found::Version(Box::new(m)),
        _ => Found::Damaged,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const APP: &str = "org.example.Game";

    fn manifest() -> Manifest {
        let sha256 = "ab".repeat(32);
        Manifest {
            format: FORMAT,
            n: 3,
            app: APP.to_owned(),
            game: Some("main".to_owned()),
            title: Some("Lanternfall".to_owned()),
            system: Some("snes".to_owned()),
            time: Some(1_766_480_400),
            reason: Reason::BeforeRestore,
            kept: false,
            all: false,
            build: Build {
                app_version: Some("1.2".to_owned()),
                commit: Some("0f".repeat(32)),
                maker: Some("remote:flathub".to_owned()),
            },
            bytes: 7,
            states_left_out: false,
            slots_left_out: vec![SlotName {
                kind: SlotKind::State,
                slot: "slot1".to_owned(),
            }],
            sources: sha256.clone(),
            slots: vec![SlotRecord {
                kind: SlotKind::Save,
                slot: "slot1".to_owned(),
                title: Some("Harbour".to_owned()),
                progress: None,
                saved_at: 5,
                size: 7,
                play_seconds: 0,
                auto: true,
                compat: None,
                format_id: Some("sram".to_owned()),
                previous: false,
            }],
            files: vec![FileRecord {
                root: Root::Data,
                path: "saves/main/slot1/data-7".to_owned(),
                size: 7,
                sha256,
                mode: 0o644,
                modified: 12,
            }],
        }
    }

    fn json(change: impl FnOnce(&mut serde_json::Map<String, serde_json::Value>)) -> Vec<u8> {
        let mut value = serde_json::to_value(manifest()).expect("json");
        change(value.as_object_mut().expect("object"));
        serde_json::to_vec(&value).expect("json")
    }

    #[test]
    fn a_time_to_come_and_one_before_an_older_versions_are_not_known() {
        let known = |times: &[Option<i64>]| known_times(times.iter().copied(), 100);
        assert_eq!(known(&[Some(1), Some(1), Some(100)]), [true; 3]);
        assert_eq!(known(&[Some(5), Some(4), Some(6)]), [true, false, true]);
        // One that is still to come is unknown itself and says nothing of those after it.
        assert_eq!(known(&[Some(101), None, Some(50)]), [false, false, true]);
    }

    #[test]
    fn what_is_written_is_read_again() {
        let one = manifest();
        let bytes = one.encode().expect("small");
        assert_eq!(parse(&bytes, APP, 3), Found::Version(Box::new(one.clone())));
        let text = String::from_utf8(bytes.clone()).expect("text");
        assert!(text.contains(r#""reason":"before-restore""#), "{text}");
        // Only a delete may have no time.
        let mut deleted = one.clone();
        deleted.reason = Reason::Deleted;
        deleted.time = None;
        let encoded = deleted.encode().expect("small");
        assert_eq!(parse(&encoded, APP, 3), Found::Version(Box::new(deleted)));
        // A manifest that was moved to another app's store is not that app's.
        assert_eq!(parse(&bytes, "org.example.Other", 3), Found::Damaged);
        // Nor is one in the folder of another number that version.
        assert_eq!(parse(&bytes, APP, 4), Found::Damaged);
        // Written once more, for every length it is cut at: never a version, never a panic.
        for end in 0..bytes.len() {
            assert_eq!(parse(&bytes[..end], APP, 3), Found::Damaged, "{end}");
        }
    }

    #[test]
    fn a_manifest_that_breaks_a_rule_is_damaged() {
        use serde_json::json as j;
        let file = |change: fn(&mut serde_json::Value)| {
            json(|m| change(&mut m.get_mut("files").expect("files")[0]))
        };
        let cases = [
            ("a path up", file(|f| f["path"] = j!("../../other"))),
            ("an absolute path", file(|f| f["path"] = j!("/etc/passwd"))),
            ("an unknown root", file(|f| f["root"] = j!("cache"))),
            (
                "a hash in capitals",
                file(|f| f["sha256"] = j!("AB".repeat(32))),
            ),
            ("another total", file(|f| f["size"] = j!(8))),
            ("a mode with setuid", file(|f| f["mode"] = j!(0o4755))),
            ("a game that is a path", json(|m| m["game"] = j!("../x"))),
            ("a reason nobody has", json(|m| m["reason"] = j!("because"))),
            (
                "a title with a line break",
                json(|m| m["title"] = j!("a\nb")),
            ),
            (
                "a maker with a control",
                json(|m| m["maker"] = j!("a\u{7}")),
            ),
            ("no app", json(|m| drop(m.remove("app")))),
            ("a number above 2^53", json(|m| m["n"] = j!(MAX_NUMBER + 1))),
            ("a time before 1970", json(|m| m["time"] = j!(-1))),
            ("no time", json(|m| drop(m.remove("time")))),
            (
                "a slot both held and left out",
                json(|m| m["slots_left_out"][0]["kind"] = j!("save")),
            ),
            (
                "a left-out slot that is a path",
                json(|m| m["slots_left_out"][0]["slot"] = j!("../x")),
            ),
            ("a time of no year", json(|m| m["time"] = j!(i64::MAX))),
            ("format 0", json(|m| m["format"] = j!(0))),
            ("slots of a block", json(|m| drop(m.remove("game")))),
            (
                "a file twice",
                json(|m| {
                    let one = m["files"][0].clone();
                    m["bytes"] = j!(14);
                    m["files"].as_array_mut().expect("files").push(one);
                }),
            ),
            ("no object", b"[]".to_vec()),
        ];
        for (what, bytes) in cases {
            assert_eq!(parse(&bytes, APP, 3), Found::Damaged, "{what}");
        }
    }

    #[test]
    fn a_newer_format_is_known_by_its_head_alone() {
        let bytes = json(|m| {
            m.retain(|k, _| ["n", "game", "time", "kept", "bytes"].contains(&k.as_str()));
            m.insert("format".to_owned(), 2.into());
            m.insert("files".to_owned(), "another shape".into());
        });
        let Found::Newer(head) = parse(&bytes, APP, 3) else {
            panic!("a newer format");
        };
        assert_eq!((head.format, head.n, head.bytes), (2, 3, 7));
        assert_eq!(head.game.as_deref(), Some("main"));
    }
}
