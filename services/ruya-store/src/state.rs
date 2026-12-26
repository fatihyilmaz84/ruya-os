//! The service's small state files beside its job table: one JSON object each with a `format` number,
//! rebuildable, so a damaged one is moved aside and its default stands (`StateFile`).

use std::path::Path;

use ruya_jobs::table::{check_format, StateFile, StateRead, Unreadable};
use serde::de::DeserializeOwned;
use serde::Deserialize;

/// What a state file is: its name, its format and the most it may hold.
pub struct Kind {
    pub name: &'static str,
    /// What the journal calls it.
    pub what: &'static str,
    pub format: u64,
    pub max_bytes: u64,
}

/// The file's format, read first.
#[derive(Deserialize)]
struct Format {
    format: u64,
}

impl Kind {
    /// The file beside the job table `jobs`, and what it holds: the default without the file and from
    /// a damaged one.
    pub fn beside<T: DeserializeOwned + Default>(&self, jobs: &Path) -> (StateFile, T) {
        let path = jobs.with_file_name(self.name);
        let mut file = StateFile::new(path, self.max_bytes, self.what);
        let held = match file.load(|bytes| self.decode(bytes)) {
            StateRead::Parsed(held) => held,
            StateRead::Absent | StateRead::Quarantined | StateRead::LeftAlone => T::default(),
        };
        (file, held)
    }

    fn decode<T: DeserializeOwned>(&self, bytes: &[u8]) -> Result<T, Unreadable> {
        // The holder reads one byte past the cap, so a longer file shows here.
        let max = self.max_bytes;
        if bytes.len() as u64 > max {
            return Err(Unreadable::Corrupt(format!("it is over {max} bytes")));
        }
        let corrupt = |e: serde_json::Error| Unreadable::Corrupt(e.to_string());
        let read: Format = serde_json::from_slice(bytes).map_err(corrupt)?;
        check_format(read.format, self.format)?;
        serde_json::from_slice(bytes).map_err(corrupt)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A console that went back to an older image: what the newer one wrote is neither read nor lost.
    #[test]
    fn a_file_of_a_newer_format_is_neither_read_nor_written_over() {
        #[derive(Debug, Default, PartialEq, Deserialize)]
        struct Held {
            apps: Vec<String>,
        }
        const KIND: Kind = Kind {
            name: "held.json",
            what: "test",
            format: 1,
            max_bytes: 100,
        };
        let dir = tempfile::tempdir().unwrap();
        let jobs = dir.path().join("jobs");
        let path = dir.path().join(KIND.name);
        let read = |text: &str| {
            std::fs::write(&path, text).unwrap();
            KIND.beside::<Held>(&jobs)
        };
        assert_eq!(read(r#"{"format":1,"apps":["a"]}"#).1.apps, ["a"]);
        let newer = r#"{"format":2,"apps":["a"]}"#;
        let (file, held) = read(newer);
        assert_eq!(held, Held::default());
        file.save(b"{}").unwrap();
        assert_eq!(std::fs::read_to_string(&path).unwrap(), newer);
    }
}
