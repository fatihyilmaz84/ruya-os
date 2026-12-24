//! The catalogue as the `a{sv}` records of `org.ruyaos.Saves1.xml`: an optional key is there when it says something.

use std::collections::HashMap;

use ruya_jobs::record::Dict;
use ruya_saves_format::answer::{Slot, Version};
use ruya_saves_format::manifest::{Reason, SlotRecord};
use ruya_saves_format::slot::SlotKind;
use zbus::zvariant::{OwnedValue, Str, Value};

use crate::catalogue::{version_id, Game};
use crate::service::{AppView, Summary};

/// A record that is being made.
#[derive(Default)]
struct Record(Dict);

impl Record {
    fn with(mut self, key: &str, value: impl Into<OwnedValue>) -> Record {
        self.0.insert(key.to_owned(), value.into());
        self
    }

    fn text(self, key: &str, text: &str) -> Record {
        self.with(key, Str::from(text.to_owned()))
    }

    fn maybe(self, key: &str, text: Option<&str>) -> Record {
        match text {
            Some(text) => self.text(key, text),
            None => self,
        }
    }

    fn known(self, key: &str, value: Option<impl Into<OwnedValue>>) -> Record {
        match value {
            Some(value) => self.with(key, value),
            None => self,
        }
    }
}

pub fn game(game: &Game, running: bool, installed: bool) -> Dict {
    Record::default()
        .text("id", &game.id)
        .text("app", &game.app)
        .maybe("title", game.title.as_deref())
        .maybe("system", game.system.as_deref())
        .with("block", game.name.is_none())
        .with("saves", game.saves)
        .with("states", game.states)
        .with("bytes", game.bytes)
        .with("changed", game.changed)
        .with("versions", game.versions)
        .with("versions_bytes", game.versions_bytes)
        .with("deleted", game.deleted)
        .known("deleted_until", game.deleted_until)
        .with("running", running)
        .with("installed", installed)
        .with("too_large", game.too_large)
        .with("unreadable", game.unreadable)
        .with("states_left_out", game.states_left_out)
        .0
}

pub fn app(app: &AppView) -> Dict {
    Record::default()
        .text("app", &app.app)
        .with("bytes", app.bytes)
        .with("stays", app.stays)
        .with("full", app.full)
        .with("damaged", app.damaged)
        .with("interrupted", app.interrupted)
        .with("left_out", app.left_out)
        .with("versions_unknown", app.versions_unknown)
        .with("running", app.running)
        .with("installed", app.installed)
        .0
}

pub fn summary(summary: &Summary) -> Dict {
    Record::default()
        .with("known", summary.known)
        .with("listing", summary.listing)
        .with("bytes", summary.bytes)
        .known("limit", summary.limit)
        .with("low_disk", summary.low_disk)
        .with("left_out", summary.left_out)
        .0
}

fn kind(kind: SlotKind) -> &'static str {
    match kind {
        SlotKind::Save => "save",
        SlotKind::State => "state",
    }
}

pub fn slot(slot: &Slot) -> Dict {
    let record = Record::default()
        .text("kind", kind(slot.kind))
        .text("slot", &slot.slot)
        .with("damaged", slot.damaged)
        .with("newer", slot.newer)
        .with("picture", slot.picture);
    let Some(save) = &slot.save else {
        return record.0;
    };
    record
        .maybe("title", save.title.as_deref())
        .maybe("progress", save.progress.as_deref())
        .with("saved_at", save.saved_at)
        .with("size", save.size)
        .with("play_seconds", save.play_seconds)
        .with("auto", save.auto)
        .0
}

pub fn version_slot(slot: &SlotRecord) -> Dict {
    Record::default()
        .text("kind", kind(slot.kind))
        .text("slot", &slot.slot)
        .maybe("title", slot.title.as_deref())
        .maybe("progress", slot.progress.as_deref())
        .with("saved_at", slot.saved_at)
        .with("size", slot.size)
        .with("play_seconds", slot.play_seconds)
        .with("auto", slot.auto)
        .with("previous", slot.previous)
        .0
}

pub fn reason(reason: Reason) -> &'static str {
    match reason {
        Reason::Played => "played",
        Reason::Crashed => "crashed",
        Reason::Found => "found",
        Reason::Kept => "kept",
        Reason::BeforeRestore => "before-restore",
        Reason::BeforeFresh => "before-fresh",
        Reason::Deleted => "deleted",
    }
}

/// A version of `app`; `None` only when its slots cannot be made a value, which their types rule out.
pub fn version(app: &str, version: &Version) -> Option<Dict> {
    // zvariant makes a value of a hash map only.
    let slots = version.slots.iter().map(version_slot);
    let slots: Vec<HashMap<_, _>> = slots.map(|s| s.into_iter().collect()).collect();
    let slots = OwnedValue::try_from(Value::from(slots)).ok()?;
    let record = Record::default()
        .text("id", &version_id(app, &version.version))
        .with("damaged", version.damaged)
        .with("newer", version.newer)
        .maybe("reason", version.reason.map(reason))
        .known("time", version.time)
        .with("kept", version.kept)
        .with("all", version.all)
        .with("bytes", version.bytes)
        .maybe("app_version", version.app_version.as_deref())
        .with("states_left_out", version.states_left_out)
        .with("slots_left_out", version.slots_left_out)
        .with("slots", slots)
        .with("slots_not_listed", version.slots_not_listed);
    Some(record.0)
}
