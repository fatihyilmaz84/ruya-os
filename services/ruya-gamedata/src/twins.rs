//! What the collection already has (RUY-1930, split from `mover.rs`): the one duplicate rule
//! of a new entry ([`Twins`]) and the entries it is asked about ([`Known`]). An import asks it by
//! the members' sha1s (`mover.rs`), the import preview by their names and sizes (`scan.rs`). A fix
//! of an entry's system adds no entry and has a narrower one ([`SameEntries`]).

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
    /// How many entries [`Self::of`] looked at.
    #[cfg(test)]
    looked: std::cell::Cell<usize>,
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
            #[cfg(test)]
            looked: Default::default(),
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
            .map(|n| {
                #[cfg(test)]
                self.looked.set(self.looked.get() + 1);
                &self.entries[*n]
            })
            .filter(move |e| system.is_empty() || e.system.is_empty() || e.system == system)
            .filter(move |e| contains(&e.keys, &keys))
            .map(|e| &e.tag)
    }
}

/// What the collection and the job so far hold, for the duplicate rule: the members'
/// sha1s, and the ids taken.
pub(crate) struct Known {
    /// By where the entry is: `None` the collection, `Some(at)` entry `at` of this job.
    twins: Twins<String, Option<usize>>,
    ids: HashSet<String>,
    /// The job's entries that are copies of known ones, by their system and sorted sha1s: all of
    /// one key have the same twins, so those are looked up once per key, never kept.
    copies: HashMap<(String, Vec<String>), Vec<usize>>,
}

fn sha1s(members: &[Member]) -> Vec<String> {
    members.iter().map(|m| m.sha1.clone()).collect()
}

/// The entries of one system by exactly their members, in any order: SetSystem (`set_system.rs`)
/// files no second entry of the same members under it (ADR-048 A36 point 4). An entry that only
/// holds them does not count: a disc that came in before its whole set stays beside it (A28 point
/// 3), and can be filed as the set can.
pub(crate) struct SameEntries<'a>(HashMap<Vec<&'a str>, &'a Entry>);

impl<'a> SameEntries<'a> {
    pub(crate) fn of(index: &'a Index, system: &str) -> SameEntries<'a> {
        let mut same: HashMap<Vec<&str>, &Entry> = HashMap::new();
        for e in index.all().iter().filter(|e| e.system == system) {
            let kept = same.entry(Self::key(&e.members)).or_insert(e);
            if e.id < kept.id {
                *kept = e;
            }
        }
        SameEntries(same)
    }

    /// What two entries of the same members share: the members' sha1s, sorted.
    pub(crate) fn key(members: &[Member]) -> Vec<&str> {
        let mut key: Vec<&str> = members.iter().map(|m| m.sha1.as_str()).collect();
        key.sort_unstable();
        key
    }

    /// The entry of these members, the one of the lowest id when several have them.
    pub(crate) fn get(&self, key: &[&str]) -> Option<&'a Entry> {
        self.0.get(key).copied()
    }
}

impl Known {
    pub(crate) fn of(index: &Index) -> Known {
        let mut known = Known {
            twins: Twins::new(),
            ids: HashSet::new(),
            copies: HashMap::new(),
        };
        for e in index.all() {
            known.add(&e.system, &e.id, &e.members, None);
            // Its whole file too (ADR-048 A37 point 7): the same file that needs a system comes in by
            // that hash. No other reading: it could be another file's.
            if let Some(whole) = e.whole_sha1() {
                known.twins.remember(&e.system, None, &[whole.to_owned()]);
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

    /// `mover.rs`, module docs, step 2: the job's entry `at`, of `system` (`""`: it needs one) with
    /// these members, is a duplicate of a known one. It is then one of [`Self::copies`].
    pub(crate) fn is_copy(&mut self, system: &str, members: &[Member], at: usize) -> bool {
        let key = (system.to_owned(), sorted(&sha1s(members)));
        // Known entries are only added, so a copy's key stays one.
        if !self.copies.contains_key(&key) && self.twins.of(&key.0, &key.1).next().is_none() {
            return false;
        }
        self.copies.entry(key).or_default().push(at);
        true
    }

    /// The job's copies, those with the same system and members together, each time with where all
    /// their twins are: `None` the collection, `Some(at)` entry `at` of this job, the first known
    /// first.
    pub(crate) fn copies(
        &self,
    ) -> impl Iterator<Item = (&[usize], impl Iterator<Item = Option<usize>> + '_)> {
        self.copies.iter().map(|((system, sha1s), copies)| {
            let twins = self.twins.of(system, sha1s).copied();
            (copies.as_slice(), twins)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn members(sha1s: &[&str]) -> Vec<Member> {
        let member = |sha1: &&str| Member {
            name: "x".into(),
            size: 1,
            sha1: sha1.to_string(),
        };
        sha1s.iter().map(member).collect()
    }

    /// A drive of thousands of sets that share a disc of two files, and as many copies of the disc
    /// and of one of its files: each copy is held once, and the entries looked at grow with the entries, not with sets x copies.
    #[test]
    fn many_copies_of_what_many_sets_share_cost_no_product() {
        const N: usize = 4000;
        let mut known = Known::of(&Index::default());
        for at in 0..N {
            let (cue, system) = (format!("cue {at}"), ["", "dreamcast"][at % 2]);
            let set = members(&[&cue, "disc", "track"]);
            assert!(!known.is_copy(system, &set, at));
            known.add(system, &at.to_string(), &set, Some(at));
        }
        for shared in [&["track"][..], &["track", "disc"]] {
            for system in ["", "saturn", "dreamcast"] {
                for copy in 0..N {
                    assert!(known.is_copy(system, &members(shared), N + copy));
                }
            }
        }
        let mut held = 0;
        for (copies, twins) in known.copies() {
            held += copies.len();
            let twins = twins.count();
            assert!([N, N / 2].contains(&twins), "{twins}");
        }
        assert_eq!(held, 2 * 3 * N);
        let looked = known.twins.looked.get();
        assert!(looked <= 7 * N, "{looked} entries looked at");
    }

    /// The copies of a key are judged with every entry of the job, one planned after them too.
    #[test]
    fn a_copy_has_the_twins_planned_after_it() {
        let mut known = Known::of(&Index::default());
        known.add("psx", "a", &members(&["x"]), Some(0));
        assert!(known.is_copy("", &members(&["x"]), 1));
        assert!(!known.is_copy("nes", &members(&["x"]), 2));
        known.add("nes", "b", &members(&["x"]), Some(2));
        let copies: Vec<(&[usize], Vec<_>)> =
            known.copies().map(|(c, t)| (c, t.collect())).collect();
        assert_eq!(copies, [(&[1][..], vec![Some(0), Some(2)])]);
    }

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
