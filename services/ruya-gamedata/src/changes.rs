//! The entries a change touched, as GameData1's `EntriesChanged` names them.

use crate::index::MAX_PAGE;

/// The most ids one `EntriesChanged` carries across its four arrays (ADR-048 A12.2 point 5, A40
/// point 4): a change of more is sent with all four empty, "list again" (a follower reads pages
/// of `MAX_PAGE`).
pub const MAX_SIGNAL_IDS: usize = MAX_PAGE;

/// The four arrays of `EntriesChanged`. An entry is in one of them.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ChangedIds {
    pub added: Vec<String>,
    pub removed: Vec<String>,
    /// Their record changed, `art_snap` and `art_title` left aside.
    pub changed: Vec<String>,
    /// Only their `art_snap` or `art_title` changed: nothing an app sees.
    pub behind: Vec<String>,
}

impl ChangedIds {
    fn len(&self) -> usize {
        self.added.len() + self.removed.len() + self.changed.len() + self.behind.len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Keep the ids `keep` says yes to.
    pub fn retain(&mut self, keep: impl Fn(&str) -> bool) {
        for ids in [
            &mut self.added,
            &mut self.removed,
            &mut self.changed,
            &mut self.behind,
        ] {
            ids.retain(|id| keep(id));
        }
    }

    /// What the signal carries: `None` when nothing changed (no signal); all four empty when more
    /// than [`MAX_SIGNAL_IDS`] ids changed (the reader lists again); else the ids as they are.
    pub fn signal(self) -> Option<ChangedIds> {
        match self.len() {
            0 => None,
            1..=MAX_SIGNAL_IDS => Some(self),
            _ => Some(ChangedIds::default()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Criterion 2 (ADR-048 A12.2 point 5, A40 point 4): at most 500 ids across the four arrays;
    /// 501 sends four empty arrays ("list again"); nothing changed sends nothing.
    #[test]
    fn entries_changed_carries_at_most_500_ids() {
        assert_eq!(MAX_SIGNAL_IDS, 500);
        let ids = |n: usize, tag: &str| (0..n).map(|i| format!("{tag}{i}")).collect();
        let of = |added, removed, changed, behind| ChangedIds {
            added: ids(added, "a"),
            removed: ids(removed, "r"),
            changed: ids(changed, "c"),
            behind: ids(behind, "b"),
        };
        assert_eq!(of(0, 0, 0, 0).signal(), None);
        for whole in [
            of(300, 100, 99, 1),
            of(0, 1, 0, 0),
            of(0, 0, 0, 1),
            of(0, 0, 0, 500),
        ] {
            assert_eq!(whole.clone().signal(), Some(whole));
        }
        for more in [
            of(501, 0, 0, 0),
            of(200, 200, 101, 0),
            of(300, 100, 100, 1),
            of(0, 0, 0, 501),
        ] {
            assert_eq!(more.signal(), Some(ChangedIds::default()));
        }
    }
}
