//! The status file `${data}/.ruya-play/state.json` (ADR-037, 05 §6.3) as the launcher reads and
//! writes it. Its format, the one parser and the failure codes are `ruya_play_format::state`'s
//! (ADR-060: app-run reads the same file through it); here are the reads and writes through
//! [`LaunchOs`] and the numbered sets the launcher keeps beside it.
//!
//! A file that cannot be read as format 1 counts as absent, which is the safe direction: without an
//! epoch a prefix that exists is rebuilt with its saves kept, and setup steps run again.

use crate::os::{AppSource, LaunchOs};
use ruya_play_format::runner::PROTON_REL;
pub use ruya_play_format::state::{
    PrefixRecord, RunnerInUse, SetupFailure, State, DIR, FILE, FORMAT, MAX_STATE_BYTES, NO_PREFIX,
};
use ruya_play_format::ReadError;

/// How the folders of a numbered set the launcher keeps are named: `<dir>/<head><n><tail>`. Only
/// the newest set is kept (05 §6.3, RUY-911): `prune_sets` in the crate root removes the others.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Sets {
    /// The folder below `${data}` that holds the sets.
    pub dir: &'static str,
    /// The text before the number.
    pub head: &'static str,
    /// The text after it.
    pub tail: &'static str,
}

/// The saves of the prefix `rel` of epoch `n`, `prefix-epoch-<n>-backup/` or
/// `proton-epoch-<n>-backup/`: made by a rebuild of that prefix from that epoch and kept until a later
/// rebuild of the same prefix makes a newer one. Two prefixes never share a set (RUY-2375).
pub fn backups(rel: &str) -> Sets {
    Sets {
        head: if rel == PROTON_REL.prefix {
            "proton-epoch-"
        } else {
            "prefix-epoch-"
        },
        ..UNNAMED_BACKUPS
    }
}

/// The sets of a launcher from before RUY-2375, `epoch-<n>-backup/`: of either prefix.
pub const UNNAMED_BACKUPS: Sets = Sets {
    dir: DIR,
    head: "epoch-",
    tail: "-backup",
};

/// What the game wrote that the game tree of build `n` no longer has a writable place for,
/// `game-kept/<n>/` (ADR-040): made by the update from that build.
pub const KEPT: Sets = Sets {
    dir: ".ruya-play/game-kept",
    head: "",
    tail: "",
};

impl Sets {
    /// The folder (below `${data}`) of set `n`.
    pub fn path(&self, n: u64) -> String {
        format!("{}/{}{n}{}", self.dir, self.head, self.tail)
    }

    /// The number of the set called `name` (in [`Self::dir`]); none for any other name.
    pub fn number(&self, name: &str) -> Option<u64> {
        let n = name.strip_prefix(self.head)?.strip_suffix(self.tail)?;
        if n.is_empty() || !n.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        n.parse().ok()
    }
}

/// Read the status file below `data`; the default when it is absent, too big, damaged or not
/// format 1 (logged). An error from the system, asking whether it is there or reading it (a
/// refused link, `EACCES`, `EIO`), is the caller's: the game's data is not to be treated as new.
pub fn read(os: &dyn LaunchOs, data: &str) -> std::io::Result<State> {
    if os.kind(data, FILE)?.is_none() {
        return Ok(State::default());
    }
    let src = AppSource::new(os, data);
    Ok(
        match ruya_play_format::read_within(&src, FILE, MAX_STATE_BYTES) {
            Ok(Some(b)) => State::parse(&b).unwrap_or_else(|| {
                os.log("the status file is not a format 1 status file; starting from none");
                State::default()
            }),
            Ok(None) => {
                os.log("the status file is too big; starting from none");
                State::default()
            }
            Err(ReadError::Content(p)) => {
                os.log(&format!(
                    "the status file cannot be read ({}); starting from none",
                    p.message
                ));
                State::default()
            }
            Err(ReadError::Io(e)) => return Err(e),
        },
    )
}

/// Write `state` as the status file below `data` atomically.
pub fn write(state: &State, os: &mut dyn LaunchOs, data: &str) -> std::io::Result<()> {
    os.write_atomic(data, FILE, &state.to_bytes())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_backup_folder_name_gives_its_epoch_back() {
        let sets = [
            UNNAMED_BACKUPS,
            backups("prefix"),
            backups(PROTON_REL.prefix),
        ];
        for (n, of) in [0, 1, 7, u64::MAX].into_iter().zip(sets.iter().cycle()) {
            let dir = of.path(n);
            let name = dir.strip_prefix(&format!("{DIR}/")).expect("in DIR");
            for s in &sets {
                assert_eq!(s.number(name), (s == of).then_some(n), "{name}");
            }
        }
        for other in [
            "state.json",
            "epoch--backup",
            "epoch-+1-backup",
            "epoch-1-backup.tmp",
            "epoch-x-backup",
            "epoch-99999999999999999999-backup",
        ] {
            assert_eq!(UNNAMED_BACKUPS.number(other), None, "{other}");
        }
    }

    #[test]
    fn a_kept_set_is_named_by_its_build() {
        assert_eq!(KEPT.path(3), ".ruya-play/game-kept/3");
        assert_eq!(KEPT.number("3"), Some(3));
        for other in ["", "3.tmp", "x", "-1", "epoch-3-backup"] {
            assert_eq!(KEPT.number(other), None, "{other}");
        }
    }
}
