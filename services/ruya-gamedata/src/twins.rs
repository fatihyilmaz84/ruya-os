//! What the collection already has (RUY-1930, split from `mover.rs`): the one duplicate rule
//! ([`Twins`]) and the entries it is asked about ([`Known`]). An import and FixMatch ask it by the
//! members' sha1s (`mover.rs`, `manage.rs`), the import preview by their names and sizes
//! (`scan.rs`).

use std::collections::{HashMap, HashSet};

use crate::index::{Index, Member};

/// The one duplicate rule (`mover.rs`, module docs, step 2), over any key of a member: the
/// mover's is its sha1, the scan's prediction its (name, size) (ADR-048 A16 point 4, `scan.rs`). A set is a
/// duplicate by the sorted keys of all its members, never one alone; a single file also when it is
/// a member of a known set (by the mover's key never one with a copier header: its sha1 is of its
/// dump, a set member's of the whole file); and only within its group: a known entry of the same system, or of any
/// system for a new entry that needs one (`""`), as that entry could be filed under any; and a
/// known entry that needs one (`""`) is a twin of a new entry of any system (A18 point 7).
pub(crate) struct Twins<K> {
    /// A set's sorted member keys -> the systems of the entries that have them.
    sets: HashMap<Vec<K>, Vec<String>>,
    /// Any member's key -> the systems of the entries that have it.
    files: HashMap<K, Vec<String>>,
}

impl<K: Clone + Eq + Ord + std::hash::Hash> Twins<K> {
    pub(crate) fn new() -> Twins<K> {
        Twins {
            sets: HashMap::new(),
            files: HashMap::new(),
        }
    }

    /// The members' keys, sorted: a set's key, whatever the order of its members.
    fn set_key(keys: &[K]) -> Vec<K> {
        let mut key = keys.to_vec();
        key.sort();
        key
    }

    /// An entry of `system` with members of `keys` is known from now on.
    pub(crate) fn remember(&mut self, system: &str, keys: &[K]) {
        let push = |list: &mut Vec<String>| {
            if !list.iter().any(|s| s == system) {
                list.push(system.to_owned());
            }
        };
        if keys.len() > 1 {
            push(self.sets.entry(Self::set_key(keys)).or_default());
        }
        for k in keys {
            push(self.files.entry(k.clone()).or_default());
        }
    }

    /// An entry of `system` (`""`: a new one that needs a system) with members of `keys` would be
    /// a duplicate. A known entry of `""` is a twin of a new entry of any system (ADR-048 A18
    /// point 7: the same disc imported once as `""` and once signed is one disc).
    pub(crate) fn duplicate(&self, system: &str, keys: &[K]) -> bool {
        let same = |systems: &Vec<String>| {
            system.is_empty() || systems.iter().any(|s| s.is_empty() || s == system)
        };
        match keys {
            [one] => self.files.get(one).is_some_and(same),
            _ => self.sets.get(&Self::set_key(keys)).is_some_and(same),
        }
    }
}

/// What the collection and the job so far hold, for the duplicate rule (an import's and
/// FixMatch's, `manage.rs`): the members' sha1s, and the ids taken.
pub(crate) struct Known {
    twins: Twins<String>,
    ids: HashSet<String>,
}

fn sha1s(members: &[Member]) -> Vec<String> {
    members.iter().map(|m| m.sha1.clone()).collect()
}

impl Known {
    pub(crate) fn of(index: &Index) -> Known {
        Known::build(index, None)
    }

    /// As [`Self::of`], but entry `id` does not count as a twin: FixMatch's fix of that entry is
    /// not a duplicate of itself (a needs-a-system entry is a twin of any system, A18 point 7).
    /// Its id stays taken.
    pub(crate) fn of_except(index: &Index, id: &str) -> Known {
        Known::build(index, Some(id))
    }

    fn build(index: &Index, except: Option<&str>) -> Known {
        let mut known = Known {
            twins: Twins::new(),
            ids: HashSet::new(),
        };
        for e in index.all() {
            if except == Some(e.id.as_str()) {
                known.ids.insert(e.id.clone());
            } else {
                known.remember(&e.system, &e.id, &e.members);
            }
        }
        // A left-out entry's id stays its own: it is written back and may be read again.
        known.ids.extend(index.kept_ids().iter().cloned());
        known
    }

    pub(crate) fn remember(&mut self, system: &str, id: &str, members: &[Member]) {
        self.twins.remember(system, &sha1s(members));
        self.ids.insert(id.to_owned());
    }

    /// An entry has the id `id` already.
    pub(crate) fn has_id(&self, id: &str) -> bool {
        self.ids.contains(id)
    }

    /// `mover.rs`, module docs, step 2: an entry of `system` (`""`: a new one that needs a
    /// system) with these members would be a duplicate.
    pub(crate) fn duplicate(&self, system: &str, members: &[Member]) -> bool {
        self.twins.duplicate(system, &sha1s(members))
    }
}
