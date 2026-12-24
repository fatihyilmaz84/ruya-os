//! A run of `ruya-saves-agent` as `ruya-saves` hands it out and `ruya-session` carries it out (08 §4.1): the kind that
//! picks its sandbox and its bounds, and the word for what came of it. The words are the contract's
//! (`org.ruyaos.Saves1`, TakeRun and PutResult).

use std::time::Duration;

use crate::answer::{MAX_DONE, MAX_LIST};

/// The sandbox a run gets.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RunKind {
    /// Reads every app and store, writes nothing.
    List,
    /// Reads one app, writes its store.
    Version,
    /// Writes one app's store.
    Store,
}

impl RunKind {
    const ALL: [RunKind; 3] = [RunKind::List, RunKind::Version, RunKind::Store];

    pub fn word(self) -> &'static str {
        match self {
            RunKind::List => "list",
            RunKind::Version => "version",
            RunKind::Store => "store",
        }
    }

    pub fn from_word(word: &str) -> Option<RunKind> {
        Self::ALL.into_iter().find(|kind| kind.word() == word)
    }

    /// How long it may take.
    pub fn time(self) -> Duration {
        Duration::from_secs(match self {
            RunKind::List => 60,
            RunKind::Version => 120,
            RunKind::Store => 30,
        })
    }

    /// The most bytes it may print.
    pub fn max_answer(self) -> usize {
        match self {
            RunKind::List => MAX_LIST,
            RunKind::Version | RunKind::Store => MAX_DONE,
        }
    }
}

/// What came of a run.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ended {
    /// The agent ended by itself; what it printed goes with this word alone.
    Done,
    /// A folder of its sandbox is not there: the agent did not start.
    NoData,
    /// The app runs or starts: the agent was not started.
    Running,
    /// It was stopped.
    Cancelled,
    /// Another run of the app is still there: the agent was not started.
    Busy,
    Failed,
}

impl Ended {
    const ALL: [Ended; 6] = [
        Ended::Done,
        Ended::NoData,
        Ended::Running,
        Ended::Cancelled,
        Ended::Busy,
        Ended::Failed,
    ];

    pub fn word(self) -> &'static str {
        match self {
            Ended::Done => "done",
            Ended::NoData => "no-data",
            Ended::Running => "running",
            Ended::Cancelled => "cancelled",
            Ended::Busy => "busy",
            Ended::Failed => "failed",
        }
    }

    pub fn from_word(word: &str) -> Option<Ended> {
        Self::ALL.into_iter().find(|ended| ended.word() == word)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The words are the ones Saves1 gives for TakeRun's kind and PutResult's outcome, with their bounds.
    #[test]
    fn the_words_and_bounds_are_the_contracts() {
        let xml = ruya_contract_test::unit_files::repo_file("api/dbus/org.ruyaos.Saves1.xml");
        for kind in RunKind::ALL {
            assert_eq!(RunKind::from_word(kind.word()), Some(kind));
            let bound = format!("\"{}\" {} s", kind.word(), kind.time().as_secs());
            assert!(xml.contains(&bound), "{bound}");
        }
        for ended in Ended::ALL {
            assert_eq!(Ended::from_word(ended.word()), Some(ended));
            let word = format!("\"{}\"", ended.word());
            assert!(xml.contains(&word), "{word}");
        }
        assert_eq!(RunKind::from_word("change"), None);
        assert_eq!(Ended::from_word("Done"), None);
        assert_eq!(RunKind::List.max_answer(), 32 << 20);
        assert_eq!(RunKind::Version.max_answer(), 8 << 20);
        assert_eq!(RunKind::Store.max_answer(), 8 << 20);
    }
}
