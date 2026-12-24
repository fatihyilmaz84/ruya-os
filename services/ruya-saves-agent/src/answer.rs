//! The answer's lines ([`ruya_saves_format::answer`]) from what a run found.

use std::borrow::Cow;

use ruya_saves_format::answer::{GameLine, SaveLine, Slot, Version};
use ruya_saves_format::manifest::{Found, Manifest};
use ruya_saves_format::slot::{Fault, SlotKind};

use crate::live::{Game, LiveSlot};
use crate::store::Stored;

fn text(s: &Option<String>) -> Option<Cow<'_, str>> {
    s.as_deref().map(Cow::Borrowed)
}

/// The line of a game; `changed` when something differs from its newest version.
pub fn game_line(game: &Game, changed: bool) -> GameLine<'_> {
    let mut slots = game
        .slots
        .iter()
        .filter_map(|slot| slot.state.as_ref().ok());
    let newest = game.sources.iter().map(|s| s.modified).max();
    GameLine {
        game: text(&game.game),
        title: slots.clone().find_map(|s| text(&s.game_title)),
        system: slots.find_map(|s| text(&s.system)),
        bytes: game.bytes,
        changed_at: newest.unwrap_or(0).div_euclid(1_000_000_000),
        changed,
        too_large: game.too_large,
        unreadable: game.unreadable,
        states_left_out: game.states_left_out,
        slots: game.slots.iter().map(slot_line).collect(),
    }
}

fn slot_line(slot: &LiveSlot) -> Slot<'_> {
    let save = slot.state.as_ref().ok().map(|s| &s.current);
    Slot {
        kind: slot.kind,
        slot: Cow::Borrowed(&slot.slot),
        damaged: slot.state == Err(Fault::Damaged),
        newer: slot.state == Err(Fault::Newer),
        picture: slot.picture,
        save: save.map(|g| SaveLine {
            title: text(&g.title),
            progress: text(&g.progress),
            saved_at: g.saved_at,
            size: g.size,
            play_seconds: g.play_seconds,
            auto: g.auto,
            compat: text(&g.compat),
            format_id: text(&g.format_id),
        }),
    }
}

fn slots_left_out(manifest: &Manifest) -> u32 {
    let known = |kind| kind == SlotKind::State && manifest.states_left_out;
    let slots = manifest.slots_left_out.iter();
    slots.filter(|s| !known(s.kind)).count() as u32
}

/// The line of a version. `room` is how many slots may still be told of the app's versions.
fn version_line<'a>(stored: &'a Stored, room: &mut usize) -> Version<'a> {
    let version = Version {
        version: Cow::Borrowed(&stored.id),
        ..Version::default()
    };
    match &stored.found {
        Found::Damaged => Version {
            damaged: true,
            ..version
        },
        Found::Newer(head) => Version {
            newer: true,
            game: text(&head.game),
            time: head.time,
            kept: head.kept,
            bytes: head.bytes,
            ..version
        },
        Found::Version(m) => {
            let told = m.slots.len() <= *room;
            *room -= if told { m.slots.len() } else { 0 };
            Version {
                game: text(&m.game),
                title: text(&m.title),
                system: text(&m.system),
                time: m.time,
                reason: Some(m.reason),
                kept: m.kept,
                all: m.all,
                bytes: m.bytes,
                app_version: text(&m.build.app_version),
                maker: text(&m.build.maker),
                states_left_out: m.states_left_out,
                slots_left_out: slots_left_out(m),
                slots: Cow::Borrowed(if told { &m.slots } else { &[] }),
                slots_not_listed: !told,
                ..version
            }
        }
    }
}

/// All of an app's versions, the slots of the newest told first.
pub fn version_lines(stored: &[Stored]) -> Vec<Version<'_>> {
    let mut room = ruya_saves_format::limits::MAX_SLOTS;
    let one = |v| version_line(v, &mut room);
    stored.iter().map(one).collect()
}
