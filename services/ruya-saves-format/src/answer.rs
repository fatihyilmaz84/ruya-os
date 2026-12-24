//! What a run of `ruya-saves-agent` prints on standard output (08 §4.1): JSON, one object a line. A `list`
//! prints one [`App`] a line and [`End`] last, so that an output that was cut shows; any other verb
//! prints one [`Done`]. Names and texts of an app are values in it, never keys or messages.
//!
//! The agent runs as the profile's user, so whoever reads an answer reads what any code of that user may
//! have written: [`read_list`] and [`read_done`] take it whole or not at all.

use std::borrow::Cow;
use std::collections::HashSet;

use serde::{Deserialize, Serialize};

use crate::limits::{
    MAX_APPS, MAX_GAMES, MAX_NUMBER, MAX_PROFILE, MAX_SLOTS, MAX_VERSIONS, PROGRESS_CHARS,
    TITLE_CHARS,
};
use crate::manifest::{Build, Reason, SlotRecord};
use crate::names::{valid_compat, valid_game, valid_slot, valid_system, version_number};
use crate::slot::{valid_text, SlotKind};
use ruya_flatpak::valid_session_app_id;

/// The longest answer of a `list`.
pub const MAX_LIST: usize = 32 << 20;
/// The longest answer of any other verb.
pub const MAX_DONE: usize = 8 << 20;

/// How the run, or one version, ended. The words are the contract.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Status {
    Ok,
    /// Nothing differs from the newest version: none was made.
    Unchanged,
    /// There is nothing to copy.
    Empty,
    /// Above 1 GiB, or more files than are walked.
    TooLarge,
    /// A folder of the game cannot be read, or a file of a block: what is there is not known to be gone.
    /// Of a run: the versions in the store cannot, so nothing is written, but `delete-version` works.
    Unreadable,
    /// The files changed twice while they were copied.
    Changed,
    /// No slot of the game is whole.
    Damaged,
    /// The disk is full or has less than 2 GiB free: no automatic version, and none is cleared for the count or the room.
    NoSpace,
    /// What is never cleared of the app's versions and the new one are more than its room.
    SavesFull,
    /// The player keeps 10 versions of this game already.
    KeptFull,
    /// No such version, or the app has no folder.
    NotFound,
    /// The version is of a newer format.
    Unsupported,
    /// The store has more versions than are read: nothing is written, but `delete-version` works.
    TooMany,
    /// A restore or delete was cut off and must be recovered first.
    Interrupted,
    /// The unit gave no store (`STATE_DIRECTORY`), or another app's.
    NoStore,
    BadRequest,
    Failed,
}

/// What of an app was not looked at.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LeftOut {
    pub games: bool,
    pub slots: bool,
    pub files: bool,
    pub versions: bool,
    /// A folder that cannot be read, or is a link.
    pub unreadable: bool,
}

impl LeftOut {
    pub fn any(&self) -> bool {
        self.games || self.slots || self.files || self.versions || self.unreadable
    }
}

/// One app of a `list`.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct App<'a> {
    pub app: Cow<'a, str>,
    /// A restore or delete was cut off: `recover` is due.
    pub journal: bool,
    pub games: Vec<GameLine<'a>>,
    /// Newest first.
    pub versions: Vec<Version<'a>>,
    /// All of its versions, at their full size. The size of a damaged one is not known: 0.
    pub bytes: u64,
    /// Those the console never clears by itself.
    pub stays: u64,
    /// The app's automatic versions are refused for its room.
    pub full: bool,
    pub left_out: LeftOut,
}

/// The last line of a `list`.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct End {
    pub end: bool,
    pub apps: usize,
    /// There are more apps than are looked at, or their folder cannot be read.
    pub left_out: bool,
    /// What all versions of the profile may take on this disk. Absent when there is no folder to measure.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub limit: Option<u64>,
}

/// The answer of a verb that writes.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Done<'a> {
    pub status: Status,
    /// Of `version`: each game that was looked at.
    pub made: Vec<Made>,
    /// The ids the count of §3.3 cleared.
    pub cleared: Vec<String>,
    /// The app's versions as they are now, newest first.
    pub versions: Vec<Version<'a>>,
    /// As in [`App`].
    pub bytes: u64,
    pub stays: u64,
    pub full: bool,
    /// `full` is true since this run: the player is told now, and not again.
    pub full_new: bool,
    /// What of the app or its store was not looked at; the games left out got no version.
    pub left_out: LeftOut,
}

/// One game of a `version` run.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Made {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub game: Option<String>,
    pub status: Status,
    /// The version that was made, or that holds the same already.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub version: Option<String>,
}

/// A game an app has now. No `game`: the app's block.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct GameLine<'a> {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub game: Option<Cow<'a, str>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<Cow<'a, str>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub system: Option<Cow<'a, str>>,
    pub bytes: u64,
    /// The newest time of its files, in seconds since 1970. The app can set it.
    pub changed_at: i64,
    /// Something differs from its newest version, or it has none.
    pub changed: bool,
    pub too_large: bool,
    /// A folder of the game cannot be read: it gets no version.
    pub unreadable: bool,
    pub states_left_out: bool,
    pub slots: Vec<Slot<'a>>,
}

/// A slot, from its `slot.json`: `damaged` says that this cannot be read, nothing of the save's bytes.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Slot<'a> {
    pub kind: SlotKind,
    pub slot: Cow<'a, str>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub damaged: bool,
    /// Its format is newer than this console.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub newer: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub picture: bool,
    /// Absent when nothing is known of it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub save: Option<SaveLine<'a>>,
}

/// What a slot's last write says.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SaveLine<'a> {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<Cow<'a, str>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub progress: Option<Cow<'a, str>>,
    pub saved_at: u64,
    pub size: u64,
    pub play_seconds: u64,
    pub auto: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub compat: Option<Cow<'a, str>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub format_id: Option<Cow<'a, str>>,
}

/// An older version.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Version<'a> {
    pub version: Cow<'a, str>,
    /// Its manifest breaks the rules: it can only be deleted.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub damaged: bool,
    /// A newer console made it: it can be seen and deleted here, not restored.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub newer: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub game: Option<Cow<'a, str>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<Cow<'a, str>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub system: Option<Cow<'a, str>>,
    /// Absent: a delete whose time is not known yet.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub time: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<Reason>,
    pub kept: bool,
    pub all: bool,
    pub bytes: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app_version: Option<Cow<'a, str>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub maker: Option<Cow<'a, str>>,
    pub states_left_out: bool,
    /// How many slots the game had that are not in it, the states of `states_left_out` not counted.
    pub slots_left_out: u32,
    pub slots: Cow<'a, [SlotRecord]>,
    /// Its slots are not told here: the app's versions have more than are listed.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub slots_not_listed: bool,
}

/// A `list` that was read whole.
#[derive(Debug, Clone)]
pub struct List {
    pub apps: Vec<App<'static>>,
    pub end: End,
}

fn text(s: &Option<Cow<'_, str>>, max: usize) -> bool {
    s.as_deref().is_none_or(|s| valid_text(s, max))
}

fn id(s: &Option<Cow<'_, str>>, valid: fn(&str) -> bool) -> bool {
    s.as_deref().is_none_or(valid)
}

impl Slot<'_> {
    fn is_valid(&self) -> bool {
        let known = !self.damaged && !self.newer;
        let save = self.save.as_ref().is_none_or(|s| {
            text(&s.title, TITLE_CHARS)
                && text(&s.progress, PROGRESS_CHARS)
                && s.saved_at <= MAX_NUMBER
                && s.play_seconds <= MAX_NUMBER
                && id(&s.compat, valid_compat)
                && id(&s.format_id, valid_compat)
        });
        valid_slot(&self.slot) && save && known == self.save.is_some()
    }
}

impl GameLine<'_> {
    fn is_valid(&self) -> bool {
        let mut names = HashSet::new();
        id(&self.game, valid_game)
            && text(&self.title, TITLE_CHARS)
            && id(&self.system, valid_system)
            && (self.game.is_some() || self.slots.is_empty())
            && (self.slots.iter()).all(|s| s.is_valid() && names.insert((s.kind, &s.slot)))
    }
}

impl Version<'_> {
    fn is_valid(&self) -> bool {
        let owned = |s: &Option<Cow<str>>| s.as_deref().map(str::to_owned);
        let build = Build {
            app_version: owned(&self.app_version),
            commit: None,
            maker: owned(&self.maker),
        };
        let mut names = HashSet::new();
        // Nothing is known of a damaged one, of a newer one only what every format says.
        let read = !self.damaged && !self.newer;
        let bare = self.game.is_none() && self.time.is_none() && !self.kept && self.bytes == 0;
        id(&self.game, valid_game)
            && text(&self.title, TITLE_CHARS)
            && id(&self.system, valid_system)
            && build.is_valid()
            && self.bytes <= MAX_NUMBER
            && self.reason.is_some() == read
            && (!self.damaged || (bare && !self.newer))
            && (read || self.slots.is_empty())
            && (self.slots.iter()).all(|s| s.is_valid() && names.insert((s.kind, &s.slot)))
    }
}

/// Whether these are the versions of one app: each valid, newest first, none twice.
fn valid_versions(versions: &[Version]) -> bool {
    let mut last = None;
    let ordered = versions.iter().all(|v| {
        let this = version_number(&v.version).map(|n| (n, v.version.as_ref()));
        let after = this.is_some() && last.is_none_or(|last| this < last);
        last = Some(this);
        after && v.is_valid()
    });
    let slots: usize = versions.iter().map(|v| v.slots.len()).sum();
    ordered && versions.len() <= MAX_VERSIONS && slots <= MAX_SLOTS
}

/// Whether `names` are the games of one app: none twice, and a block alone.
fn valid_names<'a>(names: impl Iterator<Item = Option<&'a str>>) -> bool {
    let mut seen = HashSet::new();
    names.into_iter().all(|name| seen.insert(name)) && (!seen.contains(&None) || seen.len() == 1)
}

impl App<'_> {
    fn is_valid(&self) -> bool {
        let slots: usize = self.games.iter().map(|g| g.slots.len()).sum();
        valid_session_app_id(&self.app)
            && self.games.len() <= MAX_GAMES
            && slots <= MAX_SLOTS
            && self.games.iter().all(GameLine::is_valid)
            && valid_names(self.games.iter().map(|g| g.game.as_deref()))
            && valid_versions(&self.versions)
            && self.stays <= self.bytes
    }
}

impl Done<'_> {
    fn is_valid(&self) -> bool {
        let made = |m: &Made| {
            m.game.as_deref().is_none_or(valid_game)
                && (m.version.as_deref()).is_none_or(|v| version_number(v).is_some())
        };
        self.made.len() <= MAX_GAMES
            && self.made.iter().all(made)
            && valid_names(self.made.iter().map(|m| m.game.as_deref()))
            && self.cleared.len() <= MAX_VERSIONS
            && self.cleared.iter().all(|v| version_number(v).is_some())
            && valid_versions(&self.versions)
            && self.stays <= self.bytes
            && (self.full || !self.full_new)
    }
}

/// The answer of a `list` in `bytes`; `None` when anything about it is wrong, or its end is missing.
pub fn read_list(bytes: &[u8]) -> Option<List> {
    if bytes.len() > MAX_LIST {
        return None;
    }
    let mut lines = bytes.strip_suffix(b"\n")?.split(|b| *b == b'\n');
    let end: End = serde_json::from_slice(lines.next_back()?).ok()?;
    let mut apps: Vec<App> = Vec::new();
    for line in lines {
        let app: App = serde_json::from_slice(line).ok()?;
        // The agent goes through the two folders' names in their order, each once.
        let after = apps.last().is_none_or(|last| last.app < app.app);
        // Its apps' folders and its stores are two folders with this limit.
        if !after || !app.is_valid() || apps.len() == 2 * MAX_APPS {
            return None;
        }
        apps.push(app);
    }
    let limit = end.limit.is_none_or(|limit| limit <= MAX_PROFILE);
    let whole = end.end && end.apps == apps.len() && limit;
    whole.then_some(List { apps, end })
}

/// The answer of any other verb in `bytes`; `None` when anything about it is wrong.
pub fn read_done(bytes: &[u8]) -> Option<Done<'static>> {
    if bytes.len() > MAX_DONE {
        return None;
    }
    let done: Done = serde_json::from_slice(bytes).ok()?;
    done.is_valid().then_some(done)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    fn name(n: u64) -> String {
        crate::names::version_name(n, &"0123456789abcdef".repeat(2))
    }

    fn version(n: u64) -> Value {
        json!({"version": name(n), "game": "main", "title": "Lanternfall", "system": "snes", "time": 5,
            "reason": "played", "kept": false, "all": false, "bytes": 7, "states_left_out": false,
            "maker": "remote:flathub", "slots_left_out": 0, "slots": [{"kind": "save", "slot": "slot1",
            "title": "Harbour", "saved_at": 5, "size": 7, "play_seconds": 0, "auto": true}]})
    }

    fn left_out() -> Value {
        json!({"games": false, "slots": false, "files": false, "versions": false, "unreadable": false})
    }

    fn app(id: &str) -> Value {
        json!({"app": id, "journal": false, "bytes": 14, "stays": 7, "full": false, "left_out": left_out(),
            "versions": [version(2), version(1)],
            "games": [{"game": "main", "title": "Lanternfall", "system": "snes", "bytes": 9,
                "changed_at": 5, "changed": true, "too_large": false, "unreadable": false,
                "states_left_out": false,
                "slots": [{"kind": "save", "slot": "slot1", "picture": true, "save": {"title": "Harbour",
                    "progress": "3 of 9", "saved_at": 5, "size": 7, "play_seconds": 60, "auto": false}},
                    {"kind": "state", "slot": "slot1", "damaged": true}]}]})
    }

    fn done() -> Value {
        json!({"status": "ok", "made": [{"game": "main", "status": "ok", "version": name(2)}], "cleared": [name(9)],
            "versions": [version(2), version(1)], "bytes": 14, "stays": 7, "full": false, "full_new": false,
            "left_out": left_out()})
    }

    fn lines(lines: &[Value]) -> Vec<u8> {
        let all: String = lines.iter().map(|l| format!("{l}\n")).collect();
        all.into_bytes()
    }

    fn end(apps: usize) -> Value {
        json!({"end": true, "apps": apps, "left_out": false, "limit": 10})
    }

    #[test]
    fn a_list_is_read_whole_or_not_at_all() {
        let whole = lines(&[app("org.a.A"), app("org.a.B"), end(2)]);
        let list = read_list(&whole).expect("whole");
        assert_eq!((list.apps.len(), list.end.limit), (2, Some(10)));
        assert_eq!(list.apps[0].games[0].slots[1].save, None);
        assert_eq!(read_list(&lines(&[end(0)])).expect("empty").apps.len(), 0);
        // Cut anywhere, it is none.
        for at in 0..whole.len() {
            assert!(read_list(&whole[..at]).is_none(), "{at}");
        }
        let refused = |what: &str, all: &[Value]| {
            assert!(read_list(&lines(all)).is_none(), "{what}");
        };
        refused("another count", &[app("org.a.A"), end(2)]);
        refused("an app twice", &[app("org.a.A"), app("org.a.A"), end(2)]);
        refused("out of order", &[app("org.a.B"), app("org.a.A"), end(2)]);
        refused("after the end", &[end(1), app("org.a.A")]);
        let no_end = json!({"end": false, "apps": 0, "left_out": false});
        refused("no end", &[no_end]);
        let endless = with(end(0), "/limit", json!(MAX_PROFILE + 1));
        refused("a limit nobody has", &[endless]);
        let mut long = lines(&[end(0)]);
        long.splice(0..0, vec![b' '; MAX_LIST]);
        assert!(read_list(&long).is_none(), "too long");
    }

    /// Changes one thing of a valid value, by its JSON pointer.
    fn with(mut value: Value, at: &str, new: Value) -> Value {
        let (parent, key) = at.rsplit_once('/').expect("a pointer");
        let parent = value.pointer_mut(parent).expect(at);
        match parent.as_array_mut() {
            Some(items) => items[key.parse::<usize>().expect(at)] = new,
            None => parent[key] = new,
        }
        value
    }

    #[test]
    fn one_wrong_thing_drops_the_whole_answer() {
        let long = "x".repeat(TITLE_CHARS + 1);
        let shared = [
            ("/versions/0/version", json!("../../x")),
            ("/versions/0/version", json!(name(1))),
            ("/versions/0/game", json!("../x")),
            ("/versions/0/title", json!("a\u{202e}b")),
            ("/versions/0/reason", json!("because")),
            ("/versions/0/reason", json!(null)),
            ("/versions/0/damaged", json!(true)),
            ("/versions/0/newer", json!(true)),
            ("/versions/0/maker", json!("a\u{7}")),
            ("/versions/0/bytes", json!(MAX_NUMBER + 1)),
            ("/versions/0/bytes", json!(-1)),
            ("/versions/0/slots/0/slot", json!("..")),
            ("/versions/0/slots/0/title", json!("a\nb")),
            ("/versions/0/slots/0/path", json!(7)),
            ("/versions/0/path", json!("/etc")),
            ("/stays", json!(15)),
            ("/left_out/path", json!(true)),
        ];
        let of_app = [
            ("/app", json!("../x")),
            ("/path", json!("/etc")),
            ("/games/0/title", json!(long)),
            ("/games/0/system", json!("SNES")),
            ("/games/0/game", json!(null)),
            ("/games/0/slots/0/slot", json!("a/b")),
            ("/games/0/slots/1/kind", json!("save")),
            ("/games/0/slots/1/save", json!({"saved_at": 1})),
            ("/games/0/slots/0/save", json!(null)),
            ("/games/0/slots/0/save/progress", json!("a\u{1b}[0m")),
            ("/games/0/slots/0/save/saved_at", json!(MAX_NUMBER + 1)),
            ("/games/0/slots/0/save/compat", json!("a b")),
        ];
        let of_done = [
            ("/status", json!("fine")),
            ("/made/0/game", json!("..")),
            ("/made/0/version", json!("7")),
            ("/cleared/0", json!("..")),
            ("/full_new", json!(true)),
        ];
        // A key the format does not have is one thing wrong too, but the record of a slot in a version is the
        // manifest's, which passes over it.
        let ignored = |at: &str| at == "/versions/0/slots/0/path";
        for (at, new) in shared.iter().chain(&of_app) {
            let list = lines(&[with(app("org.a.A"), at, new.clone()), end(1)]);
            assert_eq!(read_list(&list).is_some(), ignored(at), "{at}: {new}");
        }
        assert!(read_done(done().to_string().as_bytes()).is_some());
        for (at, new) in shared.iter().chain(&of_done) {
            let one = with(done(), at, new.clone()).to_string();
            assert_eq!(
                read_done(one.as_bytes()).is_some(),
                ignored(at),
                "{at}: {new}"
            );
        }
        let text = done().to_string();
        let twice = text.replacen('{', r#"{"full":true,"#, 1);
        let two = format!("{text}\n{text}");
        for bad in ["", "null", "[]", &twice, &two, &text[..text.len() - 1]] {
            assert!(read_done(bad.as_bytes()).is_none(), "{bad}");
        }
        let long = format!("{text}{}", " ".repeat(MAX_DONE));
        assert!(read_done(long.as_bytes()).is_none());
    }

    #[test]
    fn more_than_the_limits_is_refused() {
        let list = |app: Value| read_list(&lines(&[app, end(1)])).is_some();
        let games = |n: usize| {
            let game = |i| {
                with(
                    app("org.a.A")["games"][0].clone(),
                    "/game",
                    json!(format!("g{i}")),
                )
            };
            let games: Vec<Value> = (0..n).map(game).collect();
            with(app("org.a.A"), "/games", json!(games))
        };
        assert!(list(games(MAX_GAMES)));
        assert!(!list(games(MAX_GAMES + 1)));
        let slots = |n: usize| {
            let slot = |i| json!({"kind": "save", "slot": format!("s{i}"), "newer": true});
            let slots: Vec<Value> = (0..n).map(slot).collect();
            with(app("org.a.A"), "/games/0/slots", json!(slots))
        };
        assert!(list(slots(MAX_SLOTS)));
        assert!(!list(slots(MAX_SLOTS + 1)));
        let versions = |n: u64| {
            let bare = |n| {
                json!({"version": name(n), "damaged": true, "kept": false, "all": false, "bytes": 0,
                "states_left_out": false, "slots_left_out": 0, "slots": []})
            };
            let versions: Vec<Value> = (1..=n).rev().map(bare).collect();
            with(app("org.a.A"), "/versions", json!(versions))
        };
        assert!(list(versions(MAX_VERSIONS as u64)));
        assert!(!list(versions(MAX_VERSIONS as u64 + 1)));
    }
}
