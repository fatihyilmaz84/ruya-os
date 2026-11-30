//! The ROM Manager's console-wide settings (ADR-048 A12.8 `GetSettings` and `SetSetting`,
//! RUY-1366): one small JSON file in the service's state folder beside the index,
//! `settings.json`:
//!
//! ```json
//! {"format": 1, "artwork": true}
//! ```
//!
//! A key that is not there has its default ([`Settings::default`]); a key this module does not
//! know is ignored, so a file a newer image wrote in the same format still reads (RUY-900).
//!
//! **Damage** follows the job-table row of `services/PATTERNS.md` ("A damaged state file"): the
//! settings are rebuildable (one switch the player sets again), so a file that cannot be read or
//! parsed as a whole (an I/O error other than not-found, a link or anything that is not a regular
//! file, more than [`MAX_SETTINGS`] bytes, not UTF-8, not a JSON object, no `format`, format 0 or
//! an older one, a known key of another type) is moved aside to `settings.json.corrupt` by
//! `ruya_jobs::table::move_aside` (one kept), logged once, and the defaults are served. When that
//! rename fails, or the format is newer (a bootc rollback: the newer image still needs the file),
//! the file is left as it is and the settings are kept in memory only until the next start: a
//! `SetSetting` then changes what is served and writes nothing. A damaged file is never
//! overwritten in place.
//!
//! **Writes** go through `ruya_fs::write_atomic` (0600, flushed, renamed over the file): the file
//! first, then the value served ([`SettingsStore::set`]), one writer at a time.

use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, RwLock};

use ruya_jobs::table::{corrupt_path, move_aside, Unreadable};
use zbus::zvariant::Value;

use crate::mover::poisoned;
use crate::status::Status;

/// The settings file in the service's state folder.
pub const SETTINGS_FILE: &str = "settings.json";
/// The format this service writes.
pub const FORMAT: u64 = 1;
/// The largest settings file read, in bytes; a longer one is damaged.
pub const MAX_SETTINGS: u64 = 4096;

/// The Settings record's values.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Settings {
    /// Box art and metadata are fetched (on by default: the owner's decision of RUY-1148, 04 §5.6).
    pub artwork: bool,
}

impl Default for Settings {
    fn default() -> Settings {
        Settings { artwork: true }
    }
}

/// One setting `SetSetting` changes: a key of the Settings record with a value of its type.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Setting {
    Artwork(bool),
}

impl Setting {
    /// `SetSetting(key, value)`: `InvalidArgument` for a key the record does not have and for a
    /// value of another type.
    pub fn parse(key: &str, value: &Value<'_>) -> Result<Setting, Status> {
        match (key, value) {
            ("artwork", Value::Bool(b)) => Ok(Setting::Artwork(*b)),
            _ => Err(Status::InvalidArgument),
        }
    }
}

impl Settings {
    /// These settings with `setting` set.
    pub fn with(self, setting: Setting) -> Settings {
        match setting {
            Setting::Artwork(artwork) => Settings { artwork },
        }
    }

    /// The file's text.
    pub fn encode(self) -> String {
        format!("{{\"format\":{FORMAT},\"artwork\":{}}}\n", self.artwork)
    }

    /// The settings in `bytes` (no I/O; [`SettingsFile::load`] reads the file).
    pub fn parse(bytes: &[u8]) -> Result<Settings, Unreadable> {
        let corrupt = |why: &str| Err(Unreadable::Corrupt(why.to_owned()));
        if bytes.len() as u64 > MAX_SETTINGS {
            return corrupt("it is larger than 4 KiB");
        }
        let Ok(text) = std::str::from_utf8(bytes) else {
            return corrupt("it is not UTF-8 text");
        };
        let Ok(serde_json::Value::Object(doc)) = serde_json::from_str::<serde_json::Value>(text)
        else {
            return corrupt("it is not a JSON object");
        };
        let Some(format) = doc.get("format").and_then(serde_json::Value::as_u64) else {
            return corrupt("it has no format number");
        };
        if format > FORMAT {
            return Err(Unreadable::Newer(format));
        }
        if format != FORMAT {
            return Err(Unreadable::Corrupt(format!(
                "its format {format} is not {FORMAT}"
            )));
        }
        let mut settings = Settings::default();
        if let Some(artwork) = doc.get("artwork") {
            let Some(artwork) = artwork.as_bool() else {
                return corrupt("its artwork is not true or false");
            };
            settings.artwork = artwork;
        }
        Ok(settings)
    }
}

/// The settings file of the service.
#[derive(Debug)]
pub struct SettingsFile {
    path: PathBuf,
    memory_only: bool,
}

impl SettingsFile {
    /// The file `settings.json` in the state folder `state` (the service's own, trusted).
    pub fn in_state(state: &Path) -> SettingsFile {
        SettingsFile {
            path: state.join(SETTINGS_FILE),
            memory_only: false,
        }
    }

    /// Whether this start keeps the settings in memory only (module docs).
    pub fn memory_only(&self) -> bool {
        self.memory_only
    }

    /// Read the settings once at start. Never fails: no file is the defaults, a damaged one is
    /// moved aside or left alone as the module says, and what happened is logged once.
    pub fn load(&mut self) -> Settings {
        let bytes = match self.read() {
            Ok(Some(bytes)) => bytes,
            Ok(None) => return Settings::default(),
            Err(e) => return self.quarantine(&format!("it cannot be read ({e})")),
        };
        match Settings::parse(&bytes) {
            Ok(settings) => settings,
            Err(Unreadable::Newer(found)) => {
                self.memory_only = true;
                eprintln!(
                    "ruya-gamedata: {}: format {found} is newer than {FORMAT} (a newer image wrote \
                     it); left as it is, the settings are kept in memory only until the next start",
                    self.path.display()
                );
                Settings::default()
            }
            Err(Unreadable::Corrupt(why)) => self.quarantine(&why),
        }
    }

    /// Write `settings` (atomically, 0600); nothing in memory-only mode.
    pub fn save(&self, settings: Settings) -> io::Result<()> {
        if self.memory_only {
            return Ok(());
        }
        ruya_fs::write_atomic(&self.path, settings.encode().as_bytes())
    }

    /// The file's bytes, `None` when nothing is there. A link, a folder or a device is refused by
    /// `ruya_fs::open_file` (an error, so damaged); one byte past the cap is read so a longer file
    /// is seen as such.
    fn read(&self) -> io::Result<Option<Vec<u8>>> {
        let file = match ruya_fs::open_file(&self.path) {
            Ok(f) => f,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e),
        };
        let mut bytes = Vec::new();
        file.take(MAX_SETTINGS + 1).read_to_end(&mut bytes)?;
        Ok(Some(bytes))
    }

    /// Move the damaged file aside and serve the defaults; memory-only when that fails.
    fn quarantine(&mut self, why: &str) -> Settings {
        let aside = corrupt_path(&self.path);
        match move_aside(&self.path) {
            Ok(()) => eprintln!(
                "ruya-gamedata: {} is damaged: {why}; moved to {}, the defaults are served",
                self.path.display(),
                aside.display()
            ),
            Err(e) => {
                self.memory_only = true;
                eprintln!(
                    "ruya-gamedata: {} is damaged: {why}; moving it to {} failed ({e}), the \
                     settings are kept in memory only until the next start",
                    self.path.display(),
                    aside.display()
                );
            }
        }
        Settings::default()
    }
}

/// The settings as the bus calls share them: the value served under a read lock, and the file
/// under the writer's lock, so a reader never waits for the file.
pub struct SettingsStore {
    file: Mutex<SettingsFile>,
    current: RwLock<Settings>,
}

impl SettingsStore {
    /// The settings of `file`, read once ([`SettingsFile::load`]).
    pub fn load(mut file: SettingsFile) -> SettingsStore {
        let current = file.load();
        SettingsStore {
            file: Mutex::new(file),
            current: RwLock::new(current),
        }
    }

    /// The settings served now.
    pub fn get(&self) -> Result<Settings, Status> {
        self.current.read().map(|s| *s).map_err(poisoned)
    }

    /// Set one setting: the file is written first, then the value served. A write that fails
    /// changes nothing and is `Failed` (logged).
    pub fn set(&self, setting: Setting) -> Result<(), Status> {
        let file = self.file.lock().map_err(poisoned)?;
        let next = self.get()?.with(setting);
        file.save(next).map_err(|e| {
            eprintln!("ruya-gamedata: SetSetting: the settings were not written: {e}");
            Status::Failed
        })?;
        *self.current.write().map_err(poisoned)? = next;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store(dir: &Path) -> SettingsStore {
        SettingsStore::load(SettingsFile::in_state(dir))
    }

    #[test]
    fn no_file_serves_the_defaults_and_a_set_is_written_then_read_back() {
        let dir = tempfile::tempdir().unwrap();
        let s = store(dir.path());
        assert_eq!(s.get(), Ok(Settings { artwork: true }));
        assert!(!dir.path().join(SETTINGS_FILE).exists(), "nothing written");
        assert_eq!(s.set(Setting::Artwork(false)), Ok(()));
        assert_eq!(s.get(), Ok(Settings { artwork: false }));
        assert_eq!(
            std::fs::read_to_string(dir.path().join(SETTINGS_FILE)).unwrap(),
            "{\"format\":1,\"artwork\":false}\n"
        );
        // The next start reads what was written.
        assert_eq!(store(dir.path()).get(), Ok(Settings { artwork: false }));
    }

    #[test]
    fn a_missing_key_is_its_default_and_an_unknown_key_is_ignored() {
        assert_eq!(Settings::parse(b"{\"format\":1}"), Ok(Settings::default()));
        assert_eq!(
            Settings::parse(b"{\"format\":1,\"artwork\":false,\"later\":[1]}"),
            Ok(Settings { artwork: false })
        );
    }

    /// The job table's policy (ruya-jobs `table`): a damaged file is moved aside to
    /// `settings.json.corrupt` (an older one replaced), never overwritten, and the defaults are
    /// served; the next write makes a new file beside it.
    #[test]
    fn a_damaged_file_is_moved_aside_and_the_defaults_are_served() {
        let too_long = vec![b' '; MAX_SETTINGS as usize + 1];
        let cases: [&[u8]; 7] = [
            b"not json",
            b"[1, 2]",
            b"{\"artwork\":false}",
            b"{\"format\":0,\"artwork\":false}",
            b"{\"format\":1,\"artwork\":\"no\"}",
            b"\xff\xfe",
            &too_long,
        ];
        for damaged in cases {
            let dir = tempfile::tempdir().unwrap();
            let file = dir.path().join(SETTINGS_FILE);
            let aside = dir.path().join("settings.json.corrupt");
            std::fs::write(&aside, "an older damaged file").unwrap();
            std::fs::write(&file, damaged).unwrap();
            let s = store(dir.path());
            let shown = String::from_utf8_lossy(damaged);
            assert_eq!(s.get(), Ok(Settings::default()), "{shown}");
            assert!(!file.exists(), "{shown}: moved aside");
            assert_eq!(std::fs::read(&aside).unwrap(), damaged, "{shown}");
            assert_eq!(s.set(Setting::Artwork(false)), Ok(()), "{shown}");
            assert_eq!(std::fs::read(&aside).unwrap(), damaged, "{shown}: kept");
            assert_eq!(
                std::fs::read_to_string(&file).unwrap(),
                Settings { artwork: false }.encode()
            );
        }
    }

    /// A newer image's file (a bootc rollback) is left as it is; a set changes what is served and
    /// writes nothing until the next start.
    #[test]
    fn a_newer_format_is_left_alone_and_kept_in_memory_only() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join(SETTINGS_FILE);
        let newer = "{\"format\":2,\"artwork\":false}";
        std::fs::write(&file, newer).unwrap();
        let mut f = SettingsFile::in_state(dir.path());
        assert_eq!(f.load(), Settings::default());
        assert!(f.memory_only());
        let s = SettingsStore::load(SettingsFile::in_state(dir.path()));
        assert_eq!(s.set(Setting::Artwork(false)), Ok(()));
        assert_eq!(s.get(), Ok(Settings { artwork: false }));
        assert_eq!(std::fs::read_to_string(&file).unwrap(), newer);
        assert!(!dir.path().join("settings.json.corrupt").exists());
    }

    /// A write that fails changes nothing: the old value is still served.
    #[test]
    fn a_failed_write_changes_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let s = store(&dir.path().join("no such folder"));
        assert_eq!(s.set(Setting::Artwork(false)), Err(Status::Failed));
        assert_eq!(s.get(), Ok(Settings::default()));
    }

    #[test]
    fn set_setting_takes_a_known_key_with_a_value_of_its_type() {
        assert_eq!(
            Setting::parse("artwork", &Value::Bool(false)),
            Ok(Setting::Artwork(false))
        );
        for (key, value) in [
            ("artwork", Value::from("true")),
            ("artwork", Value::U32(1)),
            ("Artwork", Value::Bool(true)),
            ("region", Value::Bool(true)),
            ("", Value::Bool(true)),
        ] {
            assert_eq!(
                Setting::parse(key, &value),
                Err(Status::InvalidArgument),
                "{key} {value:?}"
            );
        }
    }
}
