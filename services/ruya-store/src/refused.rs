//! The updates this console refused (JobFinished `refused`, RUY-2227): for each installed app the
//! commit that asks for what the console does not give. Trying that commit again changes nothing,
//! so it is not offered; another commit of the app is. Kept beside the job table
//! (`refused.json`), with the version of the console that refused: a newer one may have other
//! rules, so it starts with none.

use std::collections::BTreeMap;
use std::path::Path;

use serde::{Deserialize, Serialize};

/// The file's name, beside the job table.
pub const REFUSED_FILE: &str = "refused.json";

/// What the console does not give an app, as far as it matters for offering the update again.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum RefusedFor {
    /// A folder and one below it (ADR-048 A15 amendment (o) point 6): only the app can change it.
    Folders,
    /// An override over its cap (amendment (p) point 4): a restore or a reset may make room.
    Length,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Update {
    commit: String,
    why: RefusedFor,
}

/// The refused commit of each app, by app id.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct RefusedUpdates {
    #[serde(default)]
    console: String,
    apps: BTreeMap<String, Update>,
}

impl RefusedUpdates {
    /// What `path` holds; none without the file. An unreadable one is none too, with the reason
    /// logged: each of its updates is then offered, and refused, once more.
    pub fn load(path: &Path) -> Self {
        let read = match std::fs::read_to_string(path) {
            Ok(text) => serde_json::from_str(&text).map_err(|e| e.to_string()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Self::default()),
            Err(e) => Err(e.to_string()),
        };
        read.unwrap_or_else(|err| {
            eprintln!("ruya-store: {} is not read: {err}", path.display());
            Self::default()
        })
    }

    pub fn save(&self, path: &Path) -> Result<(), String> {
        let text = serde_json::to_string(self).map_err(|e| e.to_string())?;
        ruya_fs::write_atomic(path, text.as_bytes()).map_err(|e| e.to_string())
    }

    /// This console's version: what another version refused is forgotten.
    pub fn on_console(&mut self, version: &str) {
        if self.console != version {
            self.console = version.to_owned();
            self.apps.clear();
        }
    }

    pub fn add(&mut self, id: &str, commit: &str, why: RefusedFor) {
        let commit = commit.to_owned();
        self.apps.insert(id.to_owned(), Update { commit, why });
    }

    pub fn contains(&self, id: &str) -> bool {
        self.apps.contains_key(id)
    }

    /// Keeps the refusals `keep` names (app id, refused commit); whether one went.
    pub fn retain(&mut self, mut keep: impl FnMut(&str, &str) -> bool) -> bool {
        let before = self.apps.len();
        self.apps.retain(|id, update| keep(id, &update.commit));
        self.apps.len() != before
    }

    /// The app's override may be shorter now: forgets a refusal for its length. Whether it was one.
    pub fn room_made(&mut self, id: &str) -> bool {
        let length = |update: &Update| update.why == RefusedFor::Length;
        self.apps.get(id).is_some_and(length) && self.apps.remove(id).is_some()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_file_keeps_them_for_this_version_of_the_console_only() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(REFUSED_FILE);
        assert_eq!(RefusedUpdates::load(&path), RefusedUpdates::default());

        let mut refused = RefusedUpdates::default();
        refused.on_console("0.0.70");
        refused.add("org.a.B", "0123", RefusedFor::Folders);
        refused.save(&path).unwrap();
        let mut read = RefusedUpdates::load(&path);
        assert_eq!(read, refused);
        read.on_console("0.0.70");
        assert!(read.contains("org.a.B"));
        read.on_console("0.0.71");
        assert!(!read.contains("org.a.B"));

        std::fs::write(&path, "not json").unwrap();
        assert_eq!(RefusedUpdates::load(&path), RefusedUpdates::default());
    }

    #[test]
    fn room_brings_back_an_update_refused_for_its_length_only() {
        let mut refused = RefusedUpdates::default();
        refused.add("org.a.Folders", "01", RefusedFor::Folders);
        refused.add("org.a.Length", "02", RefusedFor::Length);
        assert!(!refused.room_made("org.a.Folders"));
        assert!(!refused.room_made("org.a.Other"));
        assert!(refused.room_made("org.a.Length"));
        assert!(refused.contains("org.a.Folders") && !refused.contains("org.a.Length"));
    }
}
