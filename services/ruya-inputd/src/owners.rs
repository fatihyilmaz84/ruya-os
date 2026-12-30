//! A pad remembers its player (RUY-124, ADR-017 point 3): per stable pad id, the last
//! non-guest profile seated on it. The shell starts "Who's playing?" on that profile's card;
//! nothing signs in by it. Kept in `<StateDirectory>/owners.json` (0600), written whole and
//! atomically, at most `MAX_PADS` pads (the oldest dropped). The router asks under its lock, so the
//! write is handed out (`take_write`) and made elsewhere.

use std::fs;
use std::io;
use std::path::PathBuf;

pub const MAX_PADS: usize = 64;
const FILE: &str = "owners.json";

#[derive(Debug, Default)]
pub struct Owners {
    /// `None`: in memory only (development, tests).
    dir: Option<PathBuf>,
    /// (stable pad id, profile), the oldest first.
    list: Vec<(String, String)>,
    /// The file exists but could not be read: it is never overwritten (services/CLAUDE.md).
    unreadable: bool,
    journal: Vec<String>,
    /// The list changed since the last `take_write`.
    unsaved: bool,
}

/// The file as it must be written now.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OwnersWrite {
    dir: PathBuf,
    text: String,
}

impl OwnersWrite {
    /// Writes the file whole and flushes it; the journal line when that fails.
    pub fn write(&self) -> Result<(), String> {
        let path = self.dir.join(FILE);
        fs::create_dir_all(&self.dir)
            .and_then(|()| ruya_fs::write_atomic(&path, self.text.as_bytes()))
            .map_err(|e| format!("{}: could not be written: {e}", path.display()))
    }
}

impl Owners {
    pub fn in_memory() -> Self {
        Owners::default()
    }

    /// Reads `dir/owners.json`. Missing means no owners; unreadable (not UTF-8, not the expected
    /// JSON, an I/O error) also means none, is journaled, and the file is left alone.
    pub fn load(dir: PathBuf) -> Self {
        let mut owners = Owners {
            dir: Some(dir.clone()),
            ..Owners::default()
        };
        let path = dir.join(FILE);
        match fs::read_to_string(&path) {
            Ok(text) => match parse(&text) {
                Some(list) => owners.list = list,
                None => owners.fail(format!(
                    "{}: not the expected JSON; no pad owners are known, and the file is kept",
                    path.display()
                )),
            },
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => owners.fail(format!(
                "{}: {e}; no pad owners are known, and the file is kept",
                path.display()
            )),
        }
        owners
    }

    fn fail(&mut self, line: String) {
        self.unreadable = true;
        self.journal.push(line);
    }

    pub fn take_journal(&mut self) -> Vec<String> {
        std::mem::take(&mut self.journal)
    }

    /// The profile recorded for the pad, whatever it is now (the caller checks the account).
    pub fn get(&self, pad: &str) -> Option<&str> {
        self.list
            .iter()
            .find(|(p, _)| p == pad)
            .map(|(_, profile)| profile.as_str())
    }

    /// Records `profile` as the pad's owner (the newest entry). `live` says whether an entry's
    /// profile is still a profile account: the ones that are not are dropped as the file is
    /// written. Returns whether the pad's owner changed.
    pub fn record(&mut self, pad: &str, profile: &str, live: &dyn Fn(&str) -> bool) -> bool {
        let before = self.get(pad).map(str::to_owned);
        if before.as_deref() == Some(profile) && self.list.last().is_some_and(|(p, _)| p == pad) {
            return false; // already the newest: nothing to write
        }
        self.list.retain(|(p, _)| p != pad);
        self.list.push((pad.to_owned(), profile.to_owned()));
        self.list.retain(|(_, who)| live(who));
        while self.list.len() > MAX_PADS {
            self.list.remove(0);
        }
        self.unsaved = true;
        before.as_deref() != Some(profile)
    }

    /// The write that is due; `None` when nothing changed, when the owners are kept in memory
    /// alone, and while the file is unreadable: it is never overwritten.
    pub fn take_write(&mut self) -> Option<OwnersWrite> {
        if !std::mem::take(&mut self.unsaved) || self.unreadable {
            return None;
        }
        Some(OwnersWrite {
            dir: self.dir.clone()?,
            text: text(&self.list),
        })
    }
}

fn parse(text: &str) -> Option<Vec<(String, String)>> {
    let value: serde_json::Value = serde_json::from_str(text).ok()?;
    let mut out = Vec::new();
    for entry in value.as_array()? {
        let pad = entry.get("pad")?.as_str()?;
        let profile = entry.get("profile")?.as_str()?;
        out.push((pad.to_owned(), profile.to_owned()));
    }
    while out.len() > MAX_PADS {
        out.remove(0);
    }
    Some(out)
}

fn text(list: &[(String, String)]) -> String {
    let entries: Vec<serde_json::Value> = list
        .iter()
        .map(|(pad, profile)| serde_json::json!({ "pad": pad, "profile": profile }))
        .collect();
    serde_json::Value::from(entries).to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn all(_: &str) -> bool {
        true
    }

    /// Makes the write that is due.
    fn save(o: &mut Owners) {
        if let Some(write) = o.take_write() {
            write.write().expect("written");
        }
    }

    #[test]
    fn the_owner_survives_a_restart_and_the_file_is_private() {
        let dir = tempfile::tempdir().expect("dir");
        let mut o = Owners::load(dir.path().to_path_buf());
        assert!(o.record("usb-1", "p2", &all));
        save(&mut o);
        let again = Owners::load(dir.path().to_path_buf());
        assert_eq!(again.get("usb-1"), Some("p2"));
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(dir.path().join(FILE))
                .expect("file")
                .permissions()
                .mode();
            assert_eq!(mode & 0o777, 0o600);
        }
        assert!(!dir.path().join("owners.json.tmp").exists());
    }

    #[test]
    fn the_last_profile_wins_and_the_same_one_changes_nothing() {
        let mut o = Owners::in_memory();
        assert!(o.record("a", "p1", &all));
        assert!(!o.record("a", "p1", &all));
        assert!(o.record("a", "p2", &all));
        assert_eq!(o.get("a"), Some("p2"));
    }

    #[test]
    fn an_owner_without_an_account_is_dropped_at_the_next_write() {
        let dir = tempfile::tempdir().expect("dir");
        let mut o = Owners::load(dir.path().to_path_buf());
        o.record("a", "gone", &all);
        o.record("b", "p1", &|who| who != "gone");
        save(&mut o);
        assert_eq!(o.get("a"), None);
        let again = Owners::load(dir.path().to_path_buf());
        assert_eq!(again.get("a"), None);
        assert_eq!(again.get("b"), Some("p1"));
    }

    #[test]
    fn the_65th_pad_drops_the_oldest() {
        let mut o = Owners::in_memory();
        for i in 0..=MAX_PADS {
            o.record(&format!("pad{i}"), "p1", &all);
        }
        assert_eq!(o.get("pad0"), None);
        assert_eq!(o.get("pad1"), Some("p1"));
        assert_eq!(o.get(&format!("pad{MAX_PADS}")), Some("p1"));
        assert_eq!(o.list.len(), MAX_PADS);
    }

    #[test]
    fn an_unreadable_file_is_journaled_and_never_overwritten() {
        let dir = tempfile::tempdir().expect("dir");
        fs::write(dir.path().join(FILE), b"{ not json").expect("write");
        let mut o = Owners::load(dir.path().to_path_buf());
        assert_eq!(o.take_journal().len(), 1);
        assert_eq!(o.get("a"), None);
        o.record("a", "p1", &all);
        assert_eq!(o.get("a"), Some("p1"), "known for this run");
        assert_eq!(o.take_write(), None);
        assert_eq!(
            fs::read(dir.path().join(FILE)).expect("kept"),
            b"{ not json"
        );
    }

    #[test]
    fn a_missing_file_means_no_owners_without_a_complaint() {
        let dir = tempfile::tempdir().expect("dir");
        let mut o = Owners::load(dir.path().to_path_buf());
        assert!(o.take_journal().is_empty());
        assert_eq!(o.get("a"), None);
    }
}
