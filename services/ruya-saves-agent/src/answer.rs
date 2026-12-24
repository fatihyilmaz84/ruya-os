//! What a run prints on standard output, for `ruya-saves` (which checks it again): JSON, one object a
//! line. A `list` prints one [`App`] a line and [`End`] last, so that an output that was cut shows; any
//! other verb prints one [`Done`]. Names and texts of an app are values in it, never keys or messages.

use serde::Serialize;

use ruya_saves_format::manifest::{Found, Manifest, Reason, SlotRecord};
use ruya_saves_format::slot::{Fault, SlotKind};

use crate::live::{Game, LeftOut, LiveSlot};
use crate::store::Stored;

/// How the run, or one version, ended. The words are the contract.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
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

/// One app of a `list`.
#[derive(Debug, Serialize)]
pub struct App<'a> {
    pub app: &'a str,
    /// A restore or delete was cut off: `recover` is due.
    pub journal: bool,
    pub games: Vec<GameLine<'a>>,
    pub versions: Vec<Version<'a>>,
    #[serde(flatten)]
    pub room: Room,
    pub left_out: LeftOut,
}

/// What an app's versions take.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct Room {
    /// All of them, at their full size. The size of a damaged one is not known: 0.
    pub bytes: u64,
    /// Those the console never clears by itself.
    pub stays: u64,
    /// The app's automatic versions are refused for its room.
    pub full: bool,
}

/// The last line of a `list`.
#[derive(Debug, Serialize)]
pub struct End {
    pub end: bool,
    pub apps: usize,
    /// There are more apps than are looked at, or their folder cannot be read.
    pub left_out: bool,
    /// What all versions of the profile may take on this disk. Absent when there is no folder to measure.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub limit: Option<u64>,
}

/// The answer of a verb that writes.
#[derive(Debug, Serialize)]
pub struct Done<'a> {
    pub status: Status,
    /// Of `version`: each game that was looked at.
    pub made: Vec<Made>,
    /// The ids the count of §3.3 cleared.
    pub cleared: Vec<String>,
    /// The app's versions as they are now.
    pub versions: Vec<Version<'a>>,
    #[serde(flatten)]
    pub room: Room,
    /// `full` is true since this run: the player is told now, and not again.
    pub full_new: bool,
    /// What of the app or its store was not looked at; the games left out got no version.
    pub left_out: LeftOut,
}

/// One game of a `version` run.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Made {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub game: Option<String>,
    pub status: Status,
    /// The version that was made, or that holds the same already.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub version: Option<String>,
}

/// A game an app has now. No `game`: the app's block.
#[derive(Debug, Serialize)]
pub struct GameLine<'a> {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub game: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub system: Option<&'a str>,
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
#[derive(Debug, Serialize)]
pub struct Slot<'a> {
    pub kind: SlotKind,
    pub slot: &'a str,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub damaged: bool,
    /// Its format is newer than this console.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub newer: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub picture: bool,
    /// Absent when nothing is known of it.
    #[serde(flatten)]
    pub save: Option<SaveLine<'a>>,
}

/// What a slot's last write says.
#[derive(Debug, Serialize)]
pub struct SaveLine<'a> {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub progress: Option<&'a str>,
    pub saved_at: u64,
    pub size: u64,
    pub play_seconds: u64,
    pub auto: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub compat: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub format_id: Option<&'a str>,
}

/// An older version.
#[derive(Debug, Default, Serialize)]
pub struct Version<'a> {
    pub version: &'a str,
    /// Its manifest breaks the rules: it can only be deleted.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub damaged: bool,
    /// A newer console made it: it can be seen and deleted here, not restored.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub newer: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub game: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub system: Option<&'a str>,
    /// Absent: a delete whose time is not known yet.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub time: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<Reason>,
    pub kept: bool,
    pub all: bool,
    pub bytes: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub app_version: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub maker: Option<&'a str>,
    pub states_left_out: bool,
    /// How many slots the game had that are not in it, the states of `states_left_out` not counted.
    pub slots_left_out: usize,
    pub slots: &'a [SlotRecord],
    /// Its slots are not told here: the app's versions have more than are listed.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub slots_not_listed: bool,
}

impl<'a> GameLine<'a> {
    pub fn new(game: &'a Game, changed: bool) -> GameLine<'a> {
        let known = |slot: &'a LiveSlot| slot.state.as_ref().ok();
        let mut slots = game.slots.iter().filter_map(known);
        let newest = game.sources.iter().map(|s| s.modified).max();
        GameLine {
            game: game.game.as_deref(),
            title: slots.clone().find_map(|s| s.game_title.as_deref()),
            system: slots.find_map(|s| s.system.as_deref()),
            bytes: game.bytes,
            changed_at: newest.unwrap_or(0).div_euclid(1_000_000_000),
            changed,
            too_large: game.too_large,
            unreadable: game.unreadable,
            states_left_out: game.states_left_out,
            slots: game.slots.iter().map(Slot::new).collect(),
        }
    }
}

impl<'a> Slot<'a> {
    fn new(slot: &'a LiveSlot) -> Slot<'a> {
        let save = slot.state.as_ref().ok().map(|s| &s.current);
        Slot {
            kind: slot.kind,
            slot: &slot.slot,
            damaged: slot.state == Err(Fault::Damaged),
            newer: slot.state == Err(Fault::Newer),
            picture: slot.picture,
            save: save.map(|g| SaveLine {
                title: g.title.as_deref(),
                progress: g.progress.as_deref(),
                saved_at: g.saved_at,
                size: g.size,
                play_seconds: g.play_seconds,
                auto: g.auto,
                compat: g.compat.as_deref(),
                format_id: g.format_id.as_deref(),
            }),
        }
    }
}

fn slots_left_out(manifest: &Manifest) -> usize {
    let known = |kind| kind == SlotKind::State && manifest.states_left_out;
    let slots = manifest.slots_left_out.iter();
    slots.filter(|s| !known(s.kind)).count()
}

impl<'a> Version<'a> {
    /// `room` is how many slots may still be told of the app's versions.
    pub fn new(stored: &'a Stored, room: &mut usize) -> Version<'a> {
        let version = Version {
            version: &stored.id,
            ..Version::default()
        };
        match &stored.found {
            Found::Damaged => Version {
                damaged: true,
                ..version
            },
            Found::Newer(head) => Version {
                newer: true,
                game: head.game.as_deref(),
                time: head.time,
                kept: head.kept,
                bytes: head.bytes,
                ..version
            },
            Found::Version(m) => {
                let told = m.slots.len() <= *room;
                *room -= if told { m.slots.len() } else { 0 };
                Version {
                    game: m.game.as_deref(),
                    title: m.title.as_deref(),
                    system: m.system.as_deref(),
                    time: m.time,
                    reason: Some(m.reason),
                    kept: m.kept,
                    all: m.all,
                    bytes: m.bytes,
                    app_version: m.build.app_version.as_deref(),
                    maker: m.build.maker.as_deref(),
                    states_left_out: m.states_left_out,
                    slots_left_out: slots_left_out(m),
                    slots: if told { &m.slots } else { &[] },
                    slots_not_listed: !told,
                    ..version
                }
            }
        }
    }

    /// All of an app's versions, the slots of the newest told first.
    pub fn all(stored: &'a [Stored]) -> Vec<Version<'a>> {
        let mut room = ruya_saves_format::limits::MAX_SLOTS;
        let one = |v| Version::new(v, &mut room);
        stored.iter().map(one).collect()
    }
}
