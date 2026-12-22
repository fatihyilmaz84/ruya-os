//! What the collection already has (RUY-1930, split from `mover.rs`): the one duplicate rule
//! ([`Twins`]) and the entries it is asked about ([`Known`]). An import and FixMatch ask it by the
//! members' sha1s (`mover.rs`, `manage.rs`), the import preview by their names and sizes
//! (`scan.rs`).

use std::collections::{HashMap, HashSet};

use crate::index::{Entry, Index, Member};

/// The one duplicate rule (`mover.rs`, module docs, step 2), over any key of a member: the
/// mover's is its sha1, the scan's prediction its (name, size) (ADR-048 A16 point 4, `scan.rs`). A set is a
/// duplicate by the sorted keys of all its members, never one alone; a single file also when it is
/// a member of a known set (by the mover's key never one with a copier header: its sha1 is of its
/// dump, a set member's of the whole file); and only within its group: a known entry of the same system, or of any
/// system for a new entry that needs one (`""`), as that entry could be filed under any; and a
/// known entry that needs one (`""`) is a twin of a new entry of any system (A18 point 7).
///
/// `T` is what the caller knows an entry by: the twins of a new entry are given by it.
pub(crate) struct Twins<K, T> {
    /// The known entries: each one's system and tag.
    entries: Vec<(String, T)>,
    /// A set's sorted member keys -> the entries that have exactly them.
    sets: HashMap<Vec<K>, Vec<usize>>,
    /// Any member's key -> the entries that have it.
    files: HashMap<K, Vec<usize>>,
}

impl<K: Clone + Eq + Ord + std::hash::Hash, T> Twins<K, T> {
    pub(crate) fn new() -> Twins<K, T> {
        Twins {
            entries: Vec::new(),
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

    /// The entry `tag` of `system` with members of `keys` is known from now on.
    pub(crate) fn remember(&mut self, system: &str, tag: T, keys: &[K]) {
        let n = self.entries.len();
        self.entries.push((system.to_owned(), tag));
        if keys.len() > 1 {
            self.sets.entry(Self::set_key(keys)).or_default().push(n);
        }
        for k in keys {
            let of = self.files.entry(k.clone()).or_default();
            // Once, also when two members have the same key.
            if of.last() != Some(&n) {
                of.push(n);
            }
        }
    }

    /// The known entries that make an entry of `system` (`""`: a new one that needs a system) with
    /// members of `keys` a duplicate, the first known first; none: it is no duplicate. A known
    /// entry of `""` is a twin of a new entry of any system (ADR-048 A18 point 7: the same disc
    /// imported once as `""` and once signed is one disc).
    pub(crate) fn of<'t>(&'t self, system: &'t str, keys: &[K]) -> impl Iterator<Item = &'t T> {
        let same_keys = match keys {
            [one] => self.files.get(one),
            _ => self.sets.get(&Self::set_key(keys)),
        };
        same_keys
            .into_iter()
            .flatten()
            .map(|n| &self.entries[*n])
            .filter(move |(s, _)| system.is_empty() || s.is_empty() || s == system)
            .map(|(_, tag)| tag)
    }
}

/// The twins of a new entry of an import ([`Known::twin`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Twin {
    /// The collection has one.
    Collection,
    /// Only this job plans some: their positions among its entries, at least one.
    Job(Vec<usize>),
}

/// What the collection and the job so far hold, for the duplicate rule (an import's and
/// FixMatch's, `manage.rs`): the members' sha1s, and the ids taken.
pub(crate) struct Known {
    /// By where the entry is: `None` the collection, `Some(at)` entry `at` of this job.
    twins: Twins<String, Option<usize>>,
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
                known.add(&e.system, &e.id, &e.members, None);
            }
        }
        // A left-out entry's id stays its own: it is written back and may be read again.
        known.ids.extend(index.kept_ids().iter().cloned());
        known
    }

    fn add(&mut self, system: &str, id: &str, members: &[Member], at: Option<usize>) {
        self.twins.remember(system, at, &sha1s(members));
        self.ids.insert(id.to_owned());
    }

    /// The job plans its entry `at` as the entry `e`.
    pub(crate) fn plan(&mut self, e: &Entry, at: usize) {
        self.add(&e.system, &e.id, &e.members, Some(at));
    }

    /// An entry has the id `id` already.
    pub(crate) fn has_id(&self, id: &str) -> bool {
        self.ids.contains(id)
    }

    /// `mover.rs`, module docs, step 2: what makes an entry of `system` (`""`: a new one that needs
    /// a system) with these members a duplicate; `None`: it is none.
    pub(crate) fn twin(&self, system: &str, members: &[Member]) -> Option<Twin> {
        let mut planned = Vec::new();
        for at in self.twins.of(system, &sha1s(members)) {
            match at {
                None => return Some(Twin::Collection),
                Some(at) => planned.push(*at),
            }
        }
        (!planned.is_empty()).then_some(Twin::Job(planned))
    }
}
