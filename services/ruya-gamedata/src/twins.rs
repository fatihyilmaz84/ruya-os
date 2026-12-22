//! What the collection already has (RUY-1930, split from `mover.rs`): the one duplicate rule
//! ([`Twins`]) and the entries it is asked about ([`Known`]). An import and FixMatch ask it by the
//! members' sha1s (`mover.rs`, `manage.rs`), the import preview by their names and sizes
//! (`scan.rs`).

use std::collections::{HashMap, HashSet};

use crate::index::{Entry, Index, Member};

/// The one duplicate rule (`mover.rs`, module docs, step 2), over any key of a member: the
/// mover's is its sha1, the scan's prediction its (name, size) (ADR-048 A16 point 4, `scan.rs`).
/// A new entry is a duplicate when one known entry has all of its members (A28 point 3): the same
/// set, a disc of a known set, a single file that is a member of one (by the mover's key never one
/// with a copier header: its sha1 is of its dump, a set member's of the whole file). Never the
/// other way round: a set is no duplicate of its own disc, which lacks the rest of it, and entries
/// that share some of their members only are different games. And only within its group: a known
/// entry of the same system, or of any system for a new entry that needs one (`""`), as that entry
/// could be filed under any; and a known entry that needs one (`""`) is a twin of a new entry of
/// any system (A18 point 7).
///
/// `T` is what the caller knows an entry by: the twins of a new entry are given by it.
pub(crate) struct Twins<K, T> {
    entries: Vec<KnownEntry<K, T>>,
    /// Any member's key -> the entries that have it.
    files: HashMap<K, Vec<usize>>,
}

struct KnownEntry<K, T> {
    system: String,
    tag: T,
    /// Its members' keys, sorted.
    keys: Vec<K>,
}

fn sorted<K: Clone + Ord>(keys: &[K]) -> Vec<K> {
    let mut keys = keys.to_vec();
    keys.sort();
    keys
}

/// Whether `all` has every key of `some`, as often as `some` has it; both are sorted.
fn contains<K: Ord>(all: &[K], some: &[K]) -> bool {
    let mut all = all.iter();
    some.iter().all(|k| all.find(|a| *a >= k) == Some(k))
}

impl<K: Clone + Eq + Ord + std::hash::Hash, T> Twins<K, T> {
    pub(crate) fn new() -> Twins<K, T> {
        Twins {
            entries: Vec::new(),
            files: HashMap::new(),
        }
    }

    /// The entry `tag` of `system` with members of `keys` is known from now on.
    pub(crate) fn remember(&mut self, system: &str, tag: T, keys: &[K]) {
        let n = self.entries.len();
        self.entries.push(KnownEntry {
            system: system.to_owned(),
            tag,
            keys: sorted(keys),
        });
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
    ///
    /// Only the entries that have the member the fewest of them have are looked at: a twin has
    /// every member, so it is among them.
    pub(crate) fn of<'t>(&'t self, system: &'t str, keys: &[K]) -> impl Iterator<Item = &'t T> {
        let having = |k| self.files.get(k).map_or(&[][..], Vec::as_slice);
        let fewest = keys.iter().map(having).min_by_key(|having| having.len());
        let keys = sorted(keys);
        fewest
            .unwrap_or_default()
            .iter()
            .map(|n| &self.entries[*n])
            .filter(move |e| system.is_empty() || e.system.is_empty() || e.system == system)
            .filter(move |e| contains(&e.keys, &keys))
            .map(|e| &e.tag)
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

#[cfg(test)]
mod tests {
    use super::*;

    /// The tags of the known entries (of one system, tagged from 0) that make `new` a duplicate.
    fn twins(known: &[&[&str]], new: &[&str]) -> Vec<usize> {
        let mut twins = Twins::new();
        for (n, keys) in known.iter().enumerate() {
            twins.remember("psx", n, keys);
        }
        twins.of("psx", new).copied().collect()
    }

    /// ADR-048 A28 point 3: a new entry is a duplicate of the known ones that have all of its
    /// members, and of no other.
    #[test]
    fn a_duplicate_is_an_entry_one_known_entry_contains() {
        let full: &[&str] = &["m3u", "cue 1", "bin 1", "cue 2", "bin 2"];
        let disc: &[&str] = &["cue 1", "bin 1"];
        assert_eq!(twins(&[full], disc), [0]);
        assert_eq!(twins(&[full], &["bin 1", "cue 1"]), [0], "in any order");
        assert_eq!(twins(&[full], &["bin 2"]), [0]);
        assert_eq!(twins(&[full], full), [0]);
        assert_eq!(twins(&[disc], full), [0usize; 0], "the rest is new");
        assert_eq!(twins(&[disc, full, disc], disc), [0, 1, 2]);
        // Two games that share a track, whichever member is the common one.
        for shared in ["a", "z"] {
            assert_eq!(twins(&[&["k", shared]], &["m", shared]), [0usize; 0]);
        }
        // Together the known ones have every member, but no one entry has.
        assert_eq!(twins(&[&["a", "b"], &["b", "c"]], &["a", "c"]), [0usize; 0]);
        assert_eq!(twins(&[full], &[]), [0usize; 0]);
    }

    /// Two members of the same bytes (two silent tracks) are two members.
    #[test]
    fn a_key_counts_as_often_as_the_entry_has_it() {
        assert_eq!(twins(&[&["a", "b", "c"]], &["a", "a", "b"]), [0usize; 0]);
        assert_eq!(twins(&[&["a", "a", "b", "c"]], &["a", "b", "a"]), [0]);
    }
}
