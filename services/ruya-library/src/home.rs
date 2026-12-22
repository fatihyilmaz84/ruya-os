//! A profile's Home (02 section 1.10, RUY-1879): the order of the rows with a hidden flag each, the
//! pinned items in order and the items hidden from Home. The rules only: `choices.rs` keeps the
//! layout in the profile's file and `dbus.rs` serves it (`GetHome` and its setters, `HomeChanged`).
//!
//! A pin and a hidden item are stored under the installation id the caller named and served as the
//! id of the game that installation belongs to (`games::holders`), once per game, so linking two
//! installations keeps both flags. Two entries of one linked game both stay stored, so an unlink
//! gives each its own back; a call that names the game means every entry of it, and a place counts
//! games. An entry no game of the list belongs to is ignored when read.
//! Every change first settles the lists (`settle`): an installation known to be gone
//! (`View::is_gone`, and nothing else) leaves its place to the installation Play uses of the game it
//! was linked into, and is dropped when nothing of that game is left. What is only missing (a
//! drive that is not there, a game being updated, a source not read yet) stays. A Flatpak app that
//! was removed leaves the lists in the same way without a change of the player's (ADR-064,
//! `choices::ProfileState::forget`).
//!
//! The shell's mock has the same rules (`MockHomeLayout`); `api/cases/library-home.json` holds the
//! cases both are tested with.

use std::collections::{HashMap, HashSet};

use serde_json::json;

use crate::choices::Status;
use crate::games::Game;

/// The built-in rows, in their default order.
pub const BUILT_IN_ROWS: [&str; 3] = ["continue", "pinned", "added"];
/// The prefix of an app's own row: `app:<Flatpak id>`.
const APP_ROW: &str = "app:";
/// The most rows a layout holds.
pub const MAX_ROWS: usize = 64;
/// The most pinned items, and the most hidden ones, a layout holds.
pub const MAX_ITEMS: usize = 1024;
/// The most bytes of a stored row id (`app:` and the longest Flatpak id).
const MAX_ROW_ID: usize = 4 + 255;

/// The games of a profile's list by installation id (`games::holders`).
pub type Holders<'a> = HashMap<&'a str, &'a Game>;

/// One row of Home.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Row {
    pub id: String,
    pub hidden: bool,
}

/// What a profile stored of its Home. The default is what a profile without a record has.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct HomeLayout {
    /// The rows in order, every built-in one among them; empty while they are the default ones.
    rows: Vec<Row>,
    pinned: Vec<String>,
    hidden: Vec<String>,
}

/// What `GetHome` serves: every row in order, and the pinned and hidden games of the list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Home {
    pub rows: Vec<Row>,
    pub pinned: Vec<String>,
    pub hidden: Vec<String>,
}

fn default_rows() -> Vec<Row> {
    BUILT_IN_ROWS
        .iter()
        .map(|id| Row {
            id: (*id).to_owned(),
            hidden: false,
        })
        .collect()
}

/// A row id of the contract's grammar.
fn valid_row(id: &str) -> bool {
    BUILT_IN_ROWS.contains(&id)
        || id
            .strip_prefix(APP_ROW)
            .is_some_and(ruya_flatpak::valid_app_id)
}

/// A row id a file may hold: one this service does not know is kept, listed and movable.
fn storable_row(id: &str) -> bool {
    !id.is_empty() && id.len() <= MAX_ROW_ID && id.bytes().all(|b| b.is_ascii_graphic())
}

/// Moves the element at `from` to `to`, or to the end when `to` is past it.
fn move_to<T>(list: &mut Vec<T>, from: usize, to: usize) {
    let moved = list.remove(from);
    list.insert(to.min(list.len()), moved);
}

/// Whether `entry` is `item` or an installation of the same game.
fn same_game(entry: &str, item: &str, holders: &Holders) -> bool {
    entry == item
        || matches!((holders.get(entry), holders.get(item)), (Some(a), Some(b)) if a.id == b.id)
}

/// Whether `list` has `item`'s game.
fn has(list: &[String], item: &str, holders: &Holders) -> bool {
    list.iter().any(|e| same_game(e, item, holders))
}

/// Takes every entry of `item`'s game out of `list`; false when there is none.
fn remove(list: &mut Vec<String>, item: &str, holders: &Holders) -> bool {
    let before = list.len();
    list.retain(|e| !same_game(e, item, holders));
    list.len() != before
}

/// Adds `item`, an installation of the list, at the end (nothing when its game is there).
fn add(list: &mut Vec<String>, item: &str, holders: &Holders) -> Result<(), Status> {
    if !holders.get(item).is_some_and(|g| g.holds(item)) {
        return Err(Status::Unknown);
    }
    if has(list, item, holders) {
        return Ok(());
    }
    if list.len() >= MAX_ITEMS {
        return Err(Status::Failed);
    }
    list.push(item.to_owned());
    Ok(())
}

/// The games `list` names, in its order, once each.
fn served(list: &[String], holders: &Holders) -> Vec<String> {
    let mut seen = HashSet::new();
    list.iter()
        .filter_map(|e| holders.get(e.as_str()))
        .filter(|g| seen.insert(g.id.as_str()))
        .map(|g| g.id.clone())
        .collect()
}

fn valid_item(item: &str) -> Result<(), Status> {
    match ruya_ids::parse_item(item) {
        Some(_) => Ok(()),
        None => Err(Status::Invalid),
    }
}

impl HomeLayout {
    pub fn is_empty(&self) -> bool {
        self.rows.is_empty() && self.pinned.is_empty() && self.hidden.is_empty()
    }

    /// The installations the lists name.
    pub fn items(&self) -> impl Iterator<Item = &String> {
        self.pinned.iter().chain(&self.hidden)
    }

    /// Every row in order.
    fn rows(&self) -> Vec<Row> {
        if self.rows.is_empty() {
            default_rows()
        } else {
            self.rows.clone()
        }
    }

    /// What the profile sees.
    pub fn home(&self, holders: &Holders) -> Home {
        Home {
            rows: self.rows(),
            pinned: served(&self.pinned, holders),
            hidden: served(&self.hidden, holders),
        }
    }

    /// Brings the pinned and the hidden items in step with the list before a change (module
    /// comment); `gone` is `View::is_gone` for the profile.
    pub fn settle(&mut self, holders: &Holders, gone: impl Fn(&str) -> bool) {
        self.leave(gone, |entry| {
            let game = holders.get(entry)?;
            Some(game.preferred().id.clone())
        });
    }

    /// Every pinned or hidden installation that is `gone` leaves its place to its `heir`, or its list
    /// when it has none.
    pub fn leave(&mut self, gone: impl Fn(&str) -> bool, heir: impl Fn(&str) -> Option<String>) {
        for list in [&mut self.pinned, &mut self.hidden] {
            list.retain_mut(|entry| {
                if !gone(entry) {
                    return true;
                }
                let Some(heir) = heir(entry) else {
                    return false;
                };
                *entry = heir;
                true
            });
            // Only a move makes two entries the same: they are one, in the first one's place.
            let mut seen = HashSet::new();
            list.retain(|entry| seen.insert(entry.clone()));
        }
    }

    /// Changes the rows with `change`, given the place of `row`.
    fn change_rows(
        &mut self,
        row: &str,
        change: impl FnOnce(&mut Vec<Row>, usize),
    ) -> Result<(), Status> {
        let mut rows = self.rows();
        let Some(at) = rows.iter().position(|r| r.id == row) else {
            return Err(if valid_row(row) {
                Status::Unknown
            } else {
                Status::Invalid
            });
        };
        change(&mut rows, at);
        self.rows = if rows == default_rows() {
            Vec::new()
        } else {
            rows
        };
        Ok(())
    }

    /// `SetHomeRowHidden`.
    pub fn set_row_hidden(&mut self, row: &str, hidden: bool) -> Result<(), Status> {
        self.change_rows(row, |rows, at| rows[at].hidden = hidden)
    }

    /// `MoveHomeRow`: the other rows keep their order.
    pub fn move_row(&mut self, row: &str, index: usize) -> Result<(), Status> {
        self.change_rows(row, |rows, at| move_to(rows, at, index))
    }

    /// `PinItem`: a new pin is the last one.
    pub fn pin(&mut self, item: &str, holders: &Holders) -> Result<(), Status> {
        valid_item(item)?;
        add(&mut self.pinned, item, holders)
    }

    /// `UnpinItem`.
    pub fn unpin(&mut self, item: &str, holders: &Holders) -> Result<(), Status> {
        valid_item(item)?;
        if remove(&mut self.pinned, item, holders) {
            Ok(())
        } else {
            Err(Status::Unknown)
        }
    }

    /// `MovePin`: `index` counts the pins `GetHome` serves (games, not entries); a pin it does not
    /// serve now keeps its place among the others. The lists are settled.
    pub fn move_pin(&mut self, item: &str, index: usize, holders: &Holders) -> Result<(), Status> {
        valid_item(item)?;
        let shown = served(&self.pinned, holders);
        let game = holders.get(item).ok_or(Status::Unknown)?;
        let from = shown
            .iter()
            .position(|id| *id == game.id)
            .ok_or(Status::Unknown)?;
        let to = index.min(shown.len() - 1);
        if to == from {
            return Ok(());
        }
        // Every entry of the game goes beside the game that has the place now: before it when the
        // pin comes from after it, behind it when it comes from before.
        let beside = &shown[to];
        let (moved, mut rest): (Vec<String>, Vec<String>) = std::mem::take(&mut self.pinned)
            .into_iter()
            .partition(|e| same_game(e, item, holders));
        let at = rest
            .iter()
            .position(|e| holders.get(e.as_str()).is_some_and(|g| g.id == *beside))
            .map_or(rest.len(), |at| at + usize::from(to > from));
        rest.splice(at..at, moved);
        self.pinned = rest;
        Ok(())
    }

    /// `SetItemHidden`. An item that is not hidden can be shown (nothing changes) while it is listed.
    pub fn set_item_hidden(
        &mut self,
        item: &str,
        hidden: bool,
        holders: &Holders,
    ) -> Result<(), Status> {
        valid_item(item)?;
        if hidden {
            return add(&mut self.hidden, item, holders);
        }
        if remove(&mut self.hidden, item, holders) || holders.contains_key(item) {
            Ok(())
        } else {
            Err(Status::Unknown)
        }
    }

    /// The `home` object of the profile's file.
    pub fn to_json(&self) -> serde_json::Value {
        let rows: Vec<serde_json::Value> = self
            .rows
            .iter()
            .map(|r| json!({ "id": r.id, "hidden": r.hidden }))
            .collect();
        json!({ "rows": rows, "pinned": self.pinned, "hidden": self.hidden })
    }

    /// Reads the `home` object (`None`: the file has none, the default). A built-in row the rows lack
    /// comes after them.
    pub fn from_json(home: Option<&serde_json::Value>) -> Result<Self, String> {
        let Some(home) = home else {
            return Ok(HomeLayout::default());
        };
        let list = |key: &str, max: usize| match home.get(key).map(|l| l.as_array()) {
            Some(Some(l)) if l.len() <= max => Ok(l),
            _ => Err(format!("home has no valid {key}")),
        };
        let items = |key: &str| {
            list(key, MAX_ITEMS)?
                .iter()
                .map(|i| match i.as_str() {
                    Some(i) if ruya_ids::parse_item(i).is_some() => Ok(i.to_owned()),
                    _ => Err(format!("home {key} holds {i}, no item id")),
                })
                .collect::<Result<Vec<String>, String>>()
        };
        let mut rows: Vec<Row> = Vec::new();
        for r in list("rows", MAX_ROWS)? {
            let id = r.get("id").and_then(|v| v.as_str());
            let hidden = r.get("hidden").and_then(|v| v.as_bool());
            match (id, hidden) {
                (Some(id), Some(hidden))
                    if storable_row(id) && !rows.iter().any(|known| known.id == id) =>
                {
                    rows.push(Row {
                        id: id.to_owned(),
                        hidden,
                    });
                }
                _ => return Err(format!("{r} is no row")),
            }
        }
        if !rows.is_empty() {
            for row in default_rows() {
                if !rows.iter().any(|known| known.id == row.id) {
                    rows.push(row);
                }
            }
        }
        if rows.len() > MAX_ROWS {
            return Err("home has too many rows".into());
        }
        Ok(HomeLayout {
            rows,
            pinned: items("pinned")?,
            hidden: items("hidden")?,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::games::{group, holders, GameChoices};
    use crate::profile_items::item;

    /// Steam games `steam:<n>`, each a game of its own.
    fn games(appids: &[u32]) -> Vec<Game> {
        let items: Vec<_> = appids
            .iter()
            .map(|n| {
                item(&crate::profile_items::Game {
                    appid: n.to_string(),
                    name: format!("Game {n}"),
                    last_played: 0,
                })
            })
            .collect();
        group(&items, &GameChoices::default())
    }

    fn ids(rows: &[Row]) -> Vec<(&str, bool)> {
        rows.iter().map(|r| (r.id.as_str(), r.hidden)).collect()
    }

    fn stored(rows: serde_json::Value) -> Result<HomeLayout, String> {
        HomeLayout::from_json(Some(&json!({ "rows": rows, "pinned": [], "hidden": [] })))
    }

    #[test]
    fn the_rows_move_and_hide_and_the_default_is_stored_as_nothing() {
        let mut home = HomeLayout::default();
        assert_eq!(
            ids(&home.rows()),
            [("continue", false), ("pinned", false), ("added", false)]
        );
        home.move_row("added", 0).unwrap();
        home.set_row_hidden("pinned", true).unwrap();
        assert_eq!(
            ids(&home.rows()),
            [("added", false), ("continue", false), ("pinned", true)]
        );
        assert!(!home.is_empty());
        home.move_row("added", 99).unwrap();
        assert_eq!(home.rows().last().unwrap().id, "added", "past the end");
        home.set_row_hidden("pinned", false).unwrap();
        assert!(home.is_empty(), "the default order again");
    }

    #[test]
    fn a_row_outside_the_layout_is_unknown_or_invalid() {
        let mut home = HomeLayout::default();
        for row in ["app:org.example.App", "app:org.example.App2"] {
            assert_eq!(home.set_row_hidden(row, true), Err(Status::Unknown));
            assert_eq!(home.move_row(row, 0), Err(Status::Unknown));
        }
        for row in ["", "downloads", "app:", "app:../x", "Continue", "app:App"] {
            assert_eq!(
                home.set_row_hidden(row, true),
                Err(Status::Invalid),
                "{row}"
            );
            assert_eq!(home.move_row(row, 0), Err(Status::Invalid), "{row}");
        }
        assert!(home.is_empty());
    }

    #[test]
    fn a_stored_row_the_service_does_not_know_is_kept_and_takes_the_calls() {
        let mut home = stored(json!([
            { "id": "someday", "hidden": true },
            { "id": "app:org.example.App", "hidden": false },
            { "id": "added", "hidden": false },
        ]))
        .unwrap();
        let before = [
            ("someday", true),
            ("app:org.example.App", false),
            ("added", false),
            ("continue", false),
            ("pinned", false),
        ];
        assert_eq!(ids(&home.rows()), before, "the missing built-in ones after");
        home.set_row_hidden("someday", false).unwrap();
        home.move_row("someday", 1).unwrap();
        assert_eq!(
            ids(&home.rows())[..2],
            [("app:org.example.App", false), ("someday", false)]
        );
        let again = HomeLayout::from_json(Some(&home.to_json())).unwrap();
        assert_eq!(again, home, "written and read back");
    }

    #[test]
    fn a_file_with_too_many_or_broken_rows_is_refused() {
        let rows = |n: usize| {
            let rows: Vec<_> = (0..n)
                .map(|n| json!({ "id": format!("app:org.example.App{n}"), "hidden": false }))
                .collect();
            stored(json!(rows))
        };
        assert_eq!(rows(MAX_ROWS - 3).unwrap().rows().len(), MAX_ROWS);
        assert!(rows(MAX_ROWS - 2).is_err(), "no room for the built-in rows");
        assert!(rows(MAX_ROWS + 1).is_err());
        let twice = json!([{ "id": "added", "hidden": false }, { "id": "added", "hidden": true }]);
        assert!(stored(twice).is_err());
        assert!(stored(json!([{ "id": "x".repeat(MAX_ROW_ID + 1), "hidden": false }])).is_err());
    }

    #[test]
    fn a_moved_pin_keeps_the_order_of_the_others() {
        let list = games(&[1, 2, 3, 4]);
        let choices = GameChoices::default();
        let seen = holders(&list, &choices);
        let mut home = HomeLayout::default();
        for id in ["steam:3", "steam:1", "steam:4", "steam:2"] {
            home.pin(id, &seen).unwrap();
        }
        home.pin("steam:3", &seen).unwrap();
        assert_eq!(
            home.home(&seen).pinned,
            ["steam:3", "steam:1", "steam:4", "steam:2"],
            "the newest last, a second pin of one changes nothing"
        );
        home.move_pin("steam:3", 2, &seen).unwrap();
        assert_eq!(
            home.home(&seen).pinned,
            ["steam:1", "steam:4", "steam:3", "steam:2"]
        );
        home.move_pin("steam:2", 0, &seen).unwrap();
        assert_eq!(
            home.home(&seen).pinned,
            ["steam:2", "steam:1", "steam:4", "steam:3"]
        );
        home.move_pin("steam:2", 99, &seen).unwrap();
        assert_eq!(home.home(&seen).pinned.last().unwrap(), "steam:2");
        home.unpin("steam:4", &seen).unwrap();
        assert_eq!(home.unpin("steam:4", &seen), Err(Status::Unknown));
        assert_eq!(home.move_pin("steam:4", 0, &seen), Err(Status::Unknown));
        assert_eq!(home.pin("steam:9", &seen), Err(Status::Unknown));
    }

    /// The caller counts the pins it sees: one that is not served now is passed over and keeps its
    /// place among the others.
    #[test]
    fn a_pin_moves_by_the_places_that_are_served() {
        let all = games(&[1, 2, 3]);
        let choices = GameChoices::default();
        let mut home = HomeLayout::default();
        for id in ["steam:1", "steam:2", "steam:3"] {
            home.pin(id, &holders(&all, &choices)).unwrap();
        }
        let some = games(&[1, 3]);
        let seen = holders(&some, &choices);
        assert_eq!(home.home(&seen).pinned, ["steam:1", "steam:3"]);
        home.move_pin("steam:1", 1, &seen).unwrap();
        assert_eq!(home.home(&seen).pinned, ["steam:3", "steam:1"]);
        assert_eq!(home.move_pin("steam:2", 0, &seen), Err(Status::Unknown));
        assert_eq!(
            home.home(&holders(&all, &choices)).pinned,
            ["steam:2", "steam:3", "steam:1"]
        );
        home.unpin("steam:2", &seen).unwrap();
    }

    #[test]
    fn a_full_list_takes_no_more() {
        let many: Vec<u32> = (1..=MAX_ITEMS as u32 + 1).collect();
        let list = games(&many);
        let choices = GameChoices::default();
        let seen = holders(&list, &choices);
        let mut home = HomeLayout::default();
        for n in 1..=MAX_ITEMS {
            home.pin(&format!("steam:{n}"), &seen).unwrap();
            home.set_item_hidden(&format!("steam:{n}"), true, &seen)
                .unwrap();
        }
        let one_more = format!("steam:{}", MAX_ITEMS + 1);
        assert_eq!(home.pin(&one_more, &seen), Err(Status::Failed));
        assert_eq!(
            home.set_item_hidden(&one_more, true, &seen),
            Err(Status::Failed)
        );
        assert_eq!(home.pin("steam:1", &seen), Ok(()), "pinned already");
        assert_eq!(
            HomeLayout::from_json(Some(&home.to_json())),
            Ok(home.clone())
        );
        let mut over = home.to_json();
        over["pinned"].as_array_mut().unwrap().push(json!(one_more));
        assert!(HomeLayout::from_json(Some(&over)).is_err());
    }
}
