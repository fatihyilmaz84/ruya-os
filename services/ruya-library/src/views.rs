//! A profile's library views (02 section 1.11, RUY-1914): the filters, search words, sort and card
//! size it last left on each page of the library. The rules only: `choices.rs` keeps the views in
//! the profile's file and `dbus.rs` serves them (`GetViews`, `SetView`, `ViewsChanged`).
//!
//! Which sources and systems the library has now is the shell's business (`LibraryQuery` passes over
//! the absent ones), so a filter comes back with its drive. A caller's view outside the bounds is
//! refused; of a file, what is outside them is left out and the rest is kept, so a bad view never
//! costs a profile its other choices.
//!
//! The shell's mock has the same rules (`LibraryView`); `api/cases/library-views.json` holds the
//! cases both are tested with.

use std::collections::BTreeMap;

use serde_json::{json, Value};

use crate::choices::Status;

/// The pages with a view.
pub const PAGES: [&str; 2] = ["games", "apps"];
/// The sorts, the default first.
pub const SORTS: [&str; 3] = ["played", "name", "added"];
/// The card sizes, the default first.
pub const SIZES: [&str; 2] = ["medium", "small"];
/// The most chosen sources.
pub const MAX_SOURCES: usize = 8;
/// The most chosen systems: above what `systems.toml` names, and "pc" (tests/views.rs holds it there).
pub const MAX_SYSTEMS: usize = 256;
/// The most characters of the search words.
pub const MAX_QUERY: usize = 100;
/// The most characters of a source or a system.
pub const MAX_VALUE: usize = 32;

/// How a profile left one page. The default is what a page that was never changed shows.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LibraryView {
    pub source: Vec<String>,
    pub system: Vec<String>,
    pub query: String,
    pub sort: String,
    pub size: String,
}

impl Default for LibraryView {
    fn default() -> Self {
        LibraryView {
            source: Vec::new(),
            system: Vec::new(),
            query: String::new(),
            sort: SORTS[0].to_owned(),
            size: SIZES[0].to_owned(),
        }
    }
}

fn valid_value(value: &str) -> bool {
    (1..=MAX_VALUE).contains(&value.len())
        && value
            .bytes()
            .all(|b| matches!(b, b'a'..=b'z' | b'0'..=b'9' | b'_' | b'-'))
}

fn valid_query(query: &str) -> bool {
    query.chars().count() <= MAX_QUERY && !query.chars().any(char::is_control)
}

/// The values of `list` a view may hold: the valid ones, once each, the first `max`.
fn kept<'a>(list: impl IntoIterator<Item = &'a str>, max: usize) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for value in list {
        if out.len() < max && valid_value(value) && !out.iter().any(|v| v == value) {
            out.push(value.to_owned());
        }
    }
    out
}

impl LibraryView {
    /// This view with everything outside the bounds left out.
    fn bounded(&self) -> LibraryView {
        let one_of = |value: &str, all: &[&str]| {
            let value = if all.contains(&value) { value } else { all[0] };
            value.to_owned()
        };
        LibraryView {
            source: kept(self.source.iter().map(String::as_str), MAX_SOURCES),
            system: kept(self.system.iter().map(String::as_str), MAX_SYSTEMS),
            query: if valid_query(&self.query) {
                self.query.clone()
            } else {
                String::new()
            },
            sort: one_of(&self.sort, &SORTS),
            size: one_of(&self.size, &SIZES),
        }
    }

    fn to_json(&self) -> Value {
        json!({
            "source": self.source,
            "system": self.system,
            "query": self.query,
            "sort": self.sort,
            "size": self.size,
        })
    }

    fn from_json(view: &Value) -> LibraryView {
        let list = |key: &str| {
            let list = view[key].as_array().into_iter().flatten();
            list.filter_map(Value::as_str).map(str::to_owned).collect()
        };
        let text = |key: &str| view[key].as_str().unwrap_or_default().to_owned();
        LibraryView {
            source: list("source"),
            system: list("system"),
            query: text("query"),
            sort: text("sort"),
            size: text("size"),
        }
        .bounded()
    }
}

/// A profile's views by page: only those that differ from the default.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Views(BTreeMap<String, LibraryView>);

impl Views {
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    pub fn iter(&self) -> impl Iterator<Item = (&String, &LibraryView)> {
        self.0.iter()
    }

    /// `SetView`: `page` has `view` from now on. True when that is another one than before.
    pub fn set(&mut self, page: &str, view: LibraryView) -> Result<bool, Status> {
        if !PAGES.contains(&page) || view.bounded() != view {
            return Err(Status::Invalid);
        }
        let before = self.0.get(page).cloned().unwrap_or_default();
        if view == before {
            return Ok(false);
        }
        if view == LibraryView::default() {
            self.0.remove(page);
        } else {
            self.0.insert(page.to_owned(), view);
        }
        Ok(true)
    }

    /// The `views` object of the profile's file.
    pub fn to_json(&self) -> Value {
        let views = self.0.iter();
        Value::Object(views.map(|(p, v)| (p.clone(), v.to_json())).collect())
    }

    /// Reads the `views` object: what is no view of a page is left out.
    pub fn from_json(views: Option<&Value>) -> Views {
        let mut out = Views::default();
        for page in PAGES {
            if let Some(view) = views.and_then(|v| v.get(page)) {
                let view = LibraryView::from_json(view);
                if view != LibraryView::default() {
                    out.0.insert(page.to_owned(), view);
                }
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn of(view: LibraryView) -> Views {
        let mut views = Views::default();
        assert_eq!(views.set("games", view), Ok(true));
        views
    }

    #[test]
    fn a_view_is_written_and_read_back() {
        let view = LibraryView {
            source: vec!["rom".into(), "steam".into()],
            system: vec!["psx".into(), "pc".into()],
            query: "çay \u{1f375}".into(),
            sort: "added".into(),
            size: "small".into(),
        };
        let mut views = of(view.clone());
        assert_eq!(views.set("apps", view), Ok(true));
        assert_eq!(Views::from_json(Some(&views.to_json())), views);
        assert_eq!(Views::from_json(None), Views::default());
    }

    /// Of a file, each bad value goes alone.
    #[test]
    fn a_bad_value_of_a_file_is_left_out_and_the_rest_is_kept() {
        let many: Vec<String> = (0..MAX_SYSTEMS + 1).map(|n| format!("sys{n}")).collect();
        let read = Views::from_json(Some(&json!({
            "games": {
                "source": ["rom", "ROM", 7, "", "rom", "x".repeat(MAX_VALUE + 1), "steam"],
                "system": many,
                "query": "a\nb",
                "sort": "size",
                "size": "small",
                "colour": "red",
            },
            "apps": { "source": "rom", "query": "clock", "size": 3 },
            "store": { "query": "x" },
        })));
        let want = LibraryView {
            source: vec!["rom".into(), "steam".into()],
            system: many[..MAX_SYSTEMS].to_vec(),
            size: "small".into(),
            ..LibraryView::default()
        };
        let apps = LibraryView {
            query: "clock".into(),
            ..LibraryView::default()
        };
        let read: Vec<_> = read.iter().collect();
        assert_eq!(read, [(&"apps".into(), &apps), (&"games".into(), &want)]);
        for views in [json!([]), json!("x"), json!({ "games": [] })] {
            assert!(Views::from_json(Some(&views)).is_empty(), "{views}");
        }
    }
}
