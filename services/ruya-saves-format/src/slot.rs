//! One save slot as an app leaves it (08 §2.2): a folder with a `slot.json` that names the last write
//! and, when it was whole, the one before it. The console only reads it.

use std::io;

use serde::{Deserialize, Serialize};

use ruya_fs::walk::join;
use ruya_fs::Kind;
use ruya_play_format::text;

use crate::files::{is_no_file, Files};
use crate::json::{self, Value};
use crate::limits::{MAX_PICTURE, MAX_SAVE, MAX_SLOT_JSON, MAX_STATE, PROGRESS_CHARS, TITLE_CHARS};
use crate::names::{valid_compat, valid_system};

/// The file that says what a slot holds.
pub const SLOT_JSON: &str = "slot.json";
/// The one format this console reads.
const FORMAT: u64 = 1;

/// A save or a save state.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SlotKind {
    Save,
    State,
}

impl SlotKind {
    pub const ALL: [SlotKind; 2] = [SlotKind::Save, SlotKind::State];

    /// The folder below the app's `data` that holds the games of this kind.
    pub fn folder(self) -> &'static str {
        match self {
            SlotKind::Save => "saves",
            SlotKind::State => "states",
        }
    }

    fn max_bytes(self) -> u64 {
        match self {
            SlotKind::Save => MAX_SAVE,
            SlotKind::State => MAX_STATE,
        }
    }
}

/// Why a slot has nothing to give.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Fault {
    /// No `slot.json`: nothing was saved.
    Missing,
    /// Its `slot.json` breaks the format, is no regular file or cannot be read.
    Damaged,
    /// It has a `format` this console does not know.
    Newer,
}

/// What a `slot.json` says.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Slot {
    /// The name of the game, for an app that holds several.
    pub game_title: Option<String>,
    /// The system id of its ROM.
    pub system: Option<String>,
    /// The last write.
    pub current: Generation,
    /// The one before it.
    pub previous: Option<Generation>,
}

/// One write of a slot. A text that breaks the rules is absent: it never costs a save.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Generation {
    pub n: u64,
    /// Written by the app: it decides nothing.
    pub saved_at: u64,
    pub size: u64,
    pub sha256: String,
    /// Whether the app says there is a picture ([`Generation::picture_in`] looks).
    pub picture: bool,
    pub title: Option<String>,
    pub progress: Option<String>,
    pub play_seconds: u64,
    pub auto: bool,
    pub compat: Option<String>,
    pub format_id: Option<String>,
}

/// Reads the `slot.json` of the slot folder `folder`. The caller has seen that the folder is one
/// (not a link).
pub fn read<F: Files + ?Sized>(files: &F, folder: &str, kind: SlotKind) -> Result<Slot, Fault> {
    match files.read(&join(folder, SLOT_JSON), MAX_SLOT_JSON) {
        Ok(bytes) => parse(&bytes, kind),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Err(Fault::Missing),
        Err(_) => Err(Fault::Damaged),
    }
}

/// The bytes of a `slot.json`. The rules of the file itself hold for every `format`, so that a newer
/// one is told from a damaged one.
pub fn parse(bytes: &[u8], kind: SlotKind) -> Result<Slot, Fault> {
    if bytes.len() as u64 > MAX_SLOT_JSON {
        return Err(Fault::Damaged);
    }
    let object = json::object(bytes).ok_or(Fault::Damaged)?;
    match object.get("format") {
        Some(Value::Number(FORMAT)) => slot(&object, kind).ok_or(Fault::Damaged),
        Some(Value::Number(_)) => Err(Fault::Newer),
        _ => Err(Fault::Damaged),
    }
}

/// `None`: a known key is missing or has a value it cannot have.
fn slot(object: &Value, kind: SlotKind) -> Option<Slot> {
    let game = optional(object, "game", |v| {
        matches!(v, Value::Object(_)).then_some(v)
    })?;
    let (game_title, system) = match game {
        None => (None, None),
        Some(game) => (
            shown(game, "title", TITLE_CHARS)?,
            optional(game, "system", |v| id(v, valid_system))?,
        ),
    };
    Some(Slot {
        game_title,
        system,
        current: generation(object.get("current")?, kind)?,
        previous: optional(object, "previous", |v| generation(v, kind))?,
    })
}

fn generation(v: &Value, kind: SlotKind) -> Option<Generation> {
    let found = Generation {
        n: number(v.get("n")?)?,
        saved_at: number(v.get("saved_at")?)?,
        size: number(v.get("size")?)?,
        sha256: id(v.get("sha256")?, ruya_play_format::table::is_sha256_hex)?,
        picture: optional(v, "picture", flag)?.unwrap_or(false),
        title: shown(v, "title", TITLE_CHARS)?,
        progress: shown(v, "progress", PROGRESS_CHARS)?,
        play_seconds: optional(v, "play_seconds", number)?.unwrap_or(0),
        auto: optional(v, "auto", flag)?.unwrap_or(false),
        compat: optional(v, "compat", |v| id(v, valid_compat))?,
        format_id: optional(v, "format_id", |v| id(v, valid_compat))?,
    };
    let fits = kind == SlotKind::Save || (found.compat.is_some() && found.format_id.is_none());
    fits.then_some(found)
}

/// `Some(None)` when the key is not there, `None` when its value is wrong.
fn optional<'a, T>(
    object: &'a Value,
    key: &str,
    read: impl FnOnce(&'a Value) -> Option<T>,
) -> Option<Option<T>> {
    match object.get(key) {
        None => Some(None),
        Some(v) => read(v).map(Some),
    }
}

fn number(v: &Value) -> Option<u64> {
    match v {
        Value::Number(n) => Some(*n),
        _ => None,
    }
}

fn flag(v: &Value) -> Option<bool> {
    match v {
        Value::Bool(b) => Some(*b),
        _ => None,
    }
}

fn id(v: &Value, valid: impl Fn(&str) -> bool) -> Option<String> {
    match v {
        Value::Text(s) if valid(s) => Some(s.clone()),
        _ => None,
    }
}

/// A text for the player: absent when it breaks the rules, wrong only when it is no text.
fn shown(object: &Value, key: &str, max: usize) -> Option<Option<String>> {
    match object.get(key) {
        None => Some(None),
        Some(Value::Text(s)) => Some(valid_text(s, max).then(|| s.clone())),
        Some(_) => None,
    }
}

/// The rule of a title and a progress text: one plain, visible line of at most `max` characters.
pub(crate) fn valid_text(s: &str, max: usize) -> bool {
    text::check_chars(s, max).is_ok() && text::check_plain(s, false).is_ok()
}

impl Generation {
    /// The file of its bytes. Built from the number: no name is ever read from the file.
    pub fn data_name(&self) -> String {
        format!("data-{}", self.n)
    }

    /// The file of its picture.
    pub fn picture_name(&self) -> String {
        format!("picture-{}.png", self.n)
    }

    /// The name of its picture in the slot folder `folder`, when a regular file of a size a picture may
    /// have is there. Nothing here looks into it.
    pub fn picture_in<F: Files + ?Sized>(&self, files: &F, folder: &str) -> Option<String> {
        let path = join(folder, &self.picture_name());
        let there = self.picture
            && files
                .stat(&path)
                .is_ok_and(|m| m.kind == Kind::File && m.size <= MAX_PICTURE);
        there.then(|| self.picture_name())
    }

    /// Whether its bytes in the slot folder `folder` have their size and SHA-256. Reads the whole
    /// file, never more than the size it says. An error: nobody can tell, as they cannot be read.
    pub fn is_whole<F: Files + ?Sized>(
        &self,
        files: &F,
        folder: &str,
        kind: SlotKind,
    ) -> io::Result<bool> {
        if self.size > kind.max_bytes() {
            return Ok(false);
        }
        match files.hash(&join(folder, &self.data_name()), self.size) {
            Ok(found) => {
                Ok(found.is_some_and(|(sha256, size)| size == self.size && sha256 == self.sha256))
            }
            Err(e) if is_no_file(&e) => Ok(false),
            Err(e) => Err(e),
        }
    }
}
