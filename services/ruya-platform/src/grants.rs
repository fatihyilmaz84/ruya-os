//! "Only this time" (ADR-048 A3, A10 point 8): what one app instance holds beyond the stored
//! permissions, in memory only, never written. An instance is (profile, scope), its identity's
//! own record (`identity.rs`), never an argument.
//!
//! - A **launch record** (ADR-048 A15.3-4) comes from ruya-session through the root-only
//!   `Manage.GrantLaunch` once it identified the run's instance scope: (profile, scope) with the
//!   app and the ROM entry id it was started with, if any. One map holds them, keyed by (profile,
//!   scope): the instances the console launched. A record binds to that instance alone
//!   ([`Grants::bind`]), whether its first connection is identified before the record came (the
//!   door binds it at once and tells the instance, `Roms.HeldChanged`) or after; another instance
//!   of the same app never binds it. Its ROM is held only once it bound. An identified instance
//!   of another app drops it. A record, bound or not, ends at the first of the launch's end
//!   (`Manage.EndLaunch`, [`Grants::launch_ended`]: the run unit or the scope has ended, ADR-048
//!   A15 amendment e), the instance's end or the profile's; there is no wait limit (amendment k.4).
//!   The same record again (same app, same ROM) changes nothing ([`Recorded::Same`]: a re-grant
//!   after a restart, amendment k.2); a different one for a live record's scope is refused, never
//!   a replacement. A scope whose launch or instance has ended takes no record again
//!   ([`Recorded::Ended`]): a `GrantLaunch` that its sender gave up on can land after the
//!   `EndLaunch` or the "ended" sent behind it, and must not hold the launch ROM again. The last
//!   [`ENDED_KEPT`] such scopes are kept; a Flatpak instance id is not reused while its instance
//!   lives, and after it only by a random 32-bit draw (amendment k.4).
//! - An instance's grants: ROM ids (a launch, a pick) and keys ("Only this time" on the permission
//!   card). A ROM id is that one ROM: it never implies a key, so a pick never becomes a library
//!   grant. Each instance holds at most [`MAX_PER_INSTANCE`] of each. The launch ROM is kept apart
//!   from the others (`Held::launch`), so the launch's end takes it and nothing else: the same id
//!   picked or matched by a `hash` request stays held.
//! - They end with the instance (`NotifyLifecycle` "ended"), with the profile, and a key's with a
//!   deny or a clear of that key for that app. A ROM id a `hash` request gave is held under its
//!   `rom.<sha1>` and, when a library key admitted it, under that one too (`roms.<system>` or
//!   `roms.all`), and ends with a deny or a clear of either (ADR-048 A4: a withdrawn grant
//!   stops new OpenRom calls; RUY-1307, RUY-2202); a pick's is held under no key and stays, and so
//!   does the launch ROM, which only the launch's end takes.
//!
//! Pure.

use std::collections::{BTreeMap, BTreeSet, VecDeque};

use crate::identity::Identity;

/// The most ROM ids, and the most keys, one instance holds.
pub const MAX_PER_INSTANCE: usize = 256;
/// How many ended scopes are kept to refuse a late `GrantLaunch` of theirs ([`Recorded::Ended`]):
/// such a grant lands within the seconds its sender's timeout allows, long before this many runs
/// have ended after it.
pub const ENDED_KEPT: usize = 256;

/// (profile, scope).
type Instance = (String, String);

/// The launch record of one instance (`Manage.GrantLaunch`).
#[derive(Debug)]
struct Record {
    app_id: String,
    /// The ROM entry id it was started with; `None` for a launch without one.
    rom: Option<String>,
    /// It bound to its instance ([`Grants::bind`]).
    bound: bool,
}

/// What [`Grants::launch`] did with a launch record.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Recorded {
    /// It is the scope's record now.
    New,
    /// The scope's live record is the same (app and ROM): nothing changed (ADR-048 A15
    /// amendment k.2).
    Same,
    /// The scope's live record differs: refused, the live one stays.
    Differs,
    /// The scope's launch or instance has ended: refused (a late grant).
    Ended,
}

/// What [`Grants::bind`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Bound {
    /// No unbound record of that instance: nothing changed.
    Nothing,
    /// The record bound to the instance; the ROM it holds now, if the record had one.
    Record(Option<String>),
    /// The record named another app than the identified instance's: it is dropped.
    Dropped,
}

#[derive(Debug, Default)]
struct Held {
    app_id: String,
    /// The ROM of the instance's bound launch record, until the launch ends ([`Grants::launch_ended`]).
    launch: Option<String>,
    /// Each ROM id a request gave, with the keys it is held under: a `hash` request's ends with the
    /// withdrawal of any of them; a pick's has none, so no key ends it.
    roms: BTreeMap<String, Vec<String>>,
    keys: BTreeSet<String>,
}

impl Held {
    fn is_empty(&self) -> bool {
        self.launch.is_none() && self.roms.is_empty() && self.keys.is_empty()
    }

    fn holds_rom(&self, rom: &str) -> bool {
        self.launch.as_deref() == Some(rom) || self.roms.contains_key(rom)
    }

    /// How many ROM ids it holds, the launch ROM counted once.
    fn rom_count(&self) -> usize {
        let launch_apart = self
            .launch
            .as_ref()
            .is_some_and(|rom| !self.roms.contains_key(rom));
        self.roms.len() + usize::from(launch_apart)
    }
}

#[derive(Debug, Default)]
pub struct Grants {
    /// The launch records, by (profile, scope): the instances the console launched.
    records: BTreeMap<Instance, Record>,
    held: BTreeMap<Instance, Held>,
    /// The last [`ENDED_KEPT`] scopes whose launch or instance ended, oldest first.
    ended: VecDeque<Instance>,
}

fn instance(id: &Identity) -> Instance {
    (id.profile.clone(), id.scope.clone())
}

impl Grants {
    /// The launch record of the instance `scope` of `app_id` in `profile`, started with the ROM
    /// `rom` (`None`: without one); the caller checked that `scope` is an instance scope of
    /// `app_id`. Only [`Recorded::New`] changed anything.
    pub fn launch(
        &mut self,
        profile: &str,
        app_id: &str,
        scope: &str,
        rom: Option<&str>,
    ) -> Recorded {
        let key = (profile.to_owned(), scope.to_owned());
        if let Some(live) = self.records.get(&key) {
            return if live.app_id == app_id && live.rom.as_deref() == rom {
                Recorded::Same
            } else {
                Recorded::Differs
            };
        }
        if self.ended.contains(&key) {
            return Recorded::Ended;
        }
        self.records.insert(
            key,
            Record {
                app_id: app_id.to_owned(),
                rom: rom.map(str::to_owned),
                bound: false,
            },
        );
        Recorded::New
    }

    /// The instance `id` is identified (a new connection of it, or a record that came for an
    /// instance identified before): its unbound launch record binds to it, and the record's ROM
    /// is held from now on. The one way a record binds; a record of another app is dropped.
    pub fn bind(&mut self, id: &Identity) -> Bound {
        let key = instance(id);
        let Some(record) = self.records.get_mut(&key) else {
            return Bound::Nothing;
        };
        if record.app_id != id.app_id {
            self.records.remove(&key);
            return Bound::Dropped;
        }
        if std::mem::replace(&mut record.bound, true) {
            return Bound::Nothing;
        }
        let rom = record.rom.clone();
        if let Some(rom) = &rom {
            self.hold(id).launch = Some(rom.clone());
        }
        Bound::Record(rom)
    }

    /// Is the instance `id` a launched scope now: does (profile, scope) have a live launch record
    /// of `id`'s own app (ADR-048 A15.4-5, amendments k.6 and l.4)? The manager door's binding: a
    /// run the console did not start has none, whatever its `.flatpak-info` says. Read-only; the
    /// record binds when the instance is identified ([`Grants::bind`], which drops one of another
    /// app), and it ends with the launch, the instance or the profile.
    pub fn launched(&self, id: &Identity) -> bool {
        self.records
            .get(&instance(id))
            .is_some_and(|record| record.app_id == id.app_id)
    }

    /// May the launch record of the instance `id` still come: it has none, and its launch has not
    /// ended (then none is taken any more, [`Recorded::Ended`]).
    pub fn awaits_record(&self, id: &Identity) -> bool {
        !self.launched(id) && !self.ended.contains(&instance(id))
    }

    /// The ROM the instance `id` holds through its bound launch record.
    pub fn launch_rom(&self, id: &Identity) -> Option<&str> {
        self.held.get(&instance(id))?.launch.as_deref()
    }

    fn hold(&mut self, id: &Identity) -> &mut Held {
        self.held.entry(instance(id)).or_insert_with(|| Held {
            app_id: id.app_id.clone(),
            ..Held::default()
        })
    }

    /// The instance `id` is granted the ROMs `roms` this time (a pick: those ids only), under no
    /// key. False, and nothing granted, when it would hold more than [`MAX_PER_INSTANCE`].
    pub fn grant_roms(&mut self, id: &Identity, roms: &[String]) -> bool {
        self.grant(id, roms.iter().map(|r| (r.as_str(), &[][..])))
    }

    /// The instance `id` is granted the ROMs a `hash` request matched this time, each `(id, keys)`
    /// held under its keys: a deny or a clear of any of them ends it ([`Grants::withdrawn`]).
    /// False, and nothing granted, when it would hold more than [`MAX_PER_INSTANCE`].
    pub fn grant_hash_roms(&mut self, id: &Identity, roms: &[(String, Vec<String>)]) -> bool {
        self.grant(id, roms.iter().map(|(r, k)| (r.as_str(), k.as_slice())))
    }

    /// One grant of ROM ids, each with the keys it is held under. An id held under no key stays so
    /// (a pick outlasts the withdrawal of a key that also gave it).
    fn grant<'a>(
        &mut self,
        id: &Identity,
        roms: impl Iterator<Item = (&'a str, &'a [String])> + Clone,
    ) -> bool {
        let held = self.hold(id);
        let new: BTreeSet<&str> = roms
            .clone()
            .map(|(r, _)| r)
            .filter(|r| !held.holds_rom(r))
            .collect();
        if held.rom_count() + new.len() > MAX_PER_INSTANCE {
            return false;
        }
        for (rom, keys) in roms {
            let under = held
                .roms
                .entry(rom.to_owned())
                .or_insert_with(|| keys.to_vec());
            if keys.is_empty() {
                under.clear();
            }
        }
        true
    }

    /// The instance `id` is granted `key` this time. False when it holds [`MAX_PER_INSTANCE`].
    pub fn grant_key(&mut self, id: &Identity, key: &str) -> bool {
        let held = self.hold(id);
        if !held.keys.contains(key) && held.keys.len() >= MAX_PER_INSTANCE {
            return false;
        }
        held.keys.insert(key.to_owned());
        true
    }

    /// Does the instance `id` hold the ROM `rom` this time?
    pub fn holds_rom(&self, id: &Identity, rom: &str) -> bool {
        self.held
            .get(&instance(id))
            .is_some_and(|h| h.holds_rom(rom))
    }

    /// Does the instance `id` hold `key` this time?
    pub fn holds_key(&self, id: &Identity, key: &str) -> bool {
        self.held
            .get(&instance(id))
            .is_some_and(|h| h.keys.contains(key))
    }

    /// The ROM ids the instance `id` holds this time, sorted (the ROM door's `ListRoms("held")`).
    pub fn held_roms(&self, id: &Identity) -> Vec<String> {
        self.held
            .get(&instance(id))
            .map(|h| {
                let ids: BTreeSet<&String> = h.roms.keys().chain(&h.launch).collect();
                ids.into_iter().cloned().collect()
            })
            .unwrap_or_default()
    }

    /// The keys the instance `id` holds this time.
    pub fn keys<'a>(&'a self, id: &Identity) -> impl Iterator<Item = &'a str> + 'a {
        self.held
            .get(&instance(id))
            .into_iter()
            .flat_map(|h| h.keys.iter().map(String::as_str))
    }

    /// `key` was denied or cleared for `app_id` in `profile`: every instance of it loses that key
    /// and the ROM ids held under it.
    pub fn withdrawn(&mut self, profile: &str, app_id: &str, key: &str) {
        self.held.retain(|(p, _), h| {
            if p == profile && h.app_id == app_id {
                h.keys.remove(key);
                h.roms.retain(|_, under| !under.iter().any(|k| k == key));
            }
            !h.is_empty()
        });
    }

    /// The instance `scope` of `profile` ended: its launch record and everything it held. How
    /// many grants it held.
    pub fn instance_ended(&mut self, profile: &str, scope: &str) -> usize {
        let key = (profile.to_owned(), scope.to_owned());
        self.records.remove(&key);
        self.mark_ended(&key);
        self.held
            .remove(&key)
            .map_or(0, |h| h.rom_count() + h.keys.len())
    }

    /// The launch of the instance `scope` of `profile` ended (`Manage.EndLaunch`: its run unit or
    /// its scope has gone first, ADR-048 A15 amendment e): its launch record, bound or waiting,
    /// and the launch ROM, and nothing else (a pick, a `hash` grant or a key of the same instance
    /// stays, until the instance ends). True when the ROM ids it holds shrank (its connections
    /// are told, `Roms.HeldChanged`); nothing of another profile's instance of that scope name.
    /// The scope takes no record again ([`Recorded::Ended`]).
    pub fn launch_ended(&mut self, profile: &str, scope: &str) -> bool {
        let key = (profile.to_owned(), scope.to_owned());
        self.records.remove(&key);
        self.mark_ended(&key);
        let Some(held) = self.held.get_mut(&key) else {
            return false;
        };
        let shrank = held
            .launch
            .take()
            .is_some_and(|rom| !held.roms.contains_key(&rom));
        if held.is_empty() {
            self.held.remove(&key);
        }
        shrank
    }

    /// The profile is gone: its launch records and held grants.
    pub fn profile_gone(&mut self, profile: &str) {
        self.records.retain(|(p, _), _| p != profile);
        self.held.retain(|(p, _), _| p != profile);
        self.ended.retain(|(p, _)| p != profile);
    }

    /// The launch or the instance of `key` has ended: it takes no record again. The oldest of
    /// more than [`ENDED_KEPT`] is forgotten.
    fn mark_ended(&mut self, key: &Instance) {
        if self.ended.contains(key) {
            return;
        }
        if self.ended.len() == ENDED_KEPT {
            self.ended.pop_front();
        }
        self.ended.push_back(key.clone());
    }

    /// How many launch records there are, bound or waiting (for the tests and the log).
    pub fn records_len(&self) -> usize {
        self.records.len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const APP: &str = "org.example.Emu";
    const ROM_A: &str = "0123456789abcdef0123456789abcdef";
    const ROM_B: &str = "fedcba9876543210fedcba9876543210";

    fn id(profile: &str, app: &str, instance: &str) -> Identity {
        Identity {
            app_id: app.to_owned(),
            instance_id: instance.to_owned(),
            scope: ruya_flatpak::scope::instance_scope(app, instance).expect("valid"),
            uid: 1001,
            profile: profile.to_owned(),
            instance: Default::default(),
        }
    }

    /// `launch` of the instance `i` with `rom`.
    fn record(g: &mut Grants, i: &Identity, rom: Option<&str>) -> Recorded {
        g.launch(&i.profile, &i.app_id, &i.scope, rom)
    }

    /// ADR-048 A15.4 (RUY-1455): the record is the instance's, by (profile, scope). Another
    /// instance of the same app never binds it: one started before, one started after it (a
    /// second run, or one started outside the console), a portal or zypak sub-sandbox's scope.
    #[test]
    fn a_launch_record_binds_to_its_instance_only() {
        let mut g = Grants::default();
        let (launched, before, after, sub) = (
            id("p1", APP, "2"),
            id("p1", APP, "1"),
            id("p1", APP, "3"),
            id("p1", APP, "4"),
        );
        assert_eq!(record(&mut g, &launched, Some(ROM_A)), Recorded::New);
        for other in [&before, &after, &sub, &id("p2", APP, "2")] {
            assert_eq!(g.bind(other), Bound::Nothing, "{other:?}");
            assert!(!g.holds_rom(other, ROM_A), "{other:?}");
        }
        assert_eq!(g.bind(&launched), Bound::Record(Some(ROM_A.to_owned())));
        assert!(g.holds_rom(&launched, ROM_A));
        assert_eq!(g.bind(&launched), Bound::Nothing, "bound once");
        assert_eq!(
            g.records_len(),
            1,
            "the bound record stays: a launched scope"
        );
        assert!(!g.holds_rom(&after, ROM_A), "visible only to its instance");
    }

    /// ADR-048 A15 amendment k.6 and l.4: `launched` is a live record of the instance's own app,
    /// bound or waiting, and nothing else: no record, another instance's, another profile's,
    /// another app's, one whose launch, instance or profile ended.
    #[test]
    fn launched_is_a_live_record_of_the_instances_own_app() {
        let mut g = Grants::default();
        let i = id("p1", APP, "2");
        assert!(!g.launched(&i), "no record");
        assert_eq!(record(&mut g, &i, None), Recorded::New);
        assert!(g.launched(&i), "waiting");
        for other in [
            id("p1", APP, "3"),
            id("p2", APP, "2"),
            id("p1", "org.example.Other", "2"),
        ] {
            assert!(!g.launched(&other), "{other:?}");
        }
        assert_eq!(g.bind(&i), Bound::Record(None));
        assert!(g.launched(&i), "bound");
        g.launch_ended("p1", &i.scope);
        assert!(!g.launched(&i), "the launch ended");
        let j = id("p1", APP, "5");
        assert_eq!(record(&mut g, &j, Some(ROM_A)), Recorded::New);
        g.instance_ended("p1", &j.scope);
        assert!(!g.launched(&j), "the instance ended");
        let k = id("p2", APP, "6");
        assert_eq!(record(&mut g, &k, None), Recorded::New);
        g.profile_gone("p2");
        assert!(!g.launched(&k), "the profile is gone");
        // A record of another app under the scope is not this app's launch.
        let l = id("p1", APP, "7");
        assert_eq!(
            g.launch("p1", "org.example.Other", &l.scope, None),
            Recorded::New
        );
        assert!(!g.launched(&l));
    }

    #[test]
    fn a_launch_without_a_rom_is_a_record_that_holds_nothing() {
        let mut g = Grants::default();
        let i = id("p1", APP, "2");
        assert_eq!(record(&mut g, &i, None), Recorded::New);
        assert_eq!(g.bind(&i), Bound::Record(None));
        assert!(g.held_roms(&i).is_empty());
        assert_eq!(g.records_len(), 1);
    }

    #[test]
    fn a_record_of_another_app_is_dropped_by_the_identified_instance() {
        let mut g = Grants::default();
        let i = id("p1", APP, "2");
        // The door checks the scope against the app; the record keeps the app it was given, and
        // an instance identified as another app under that scope drops it.
        assert_eq!(
            g.launch("p1", "org.example.Other", &i.scope, Some(ROM_A)),
            Recorded::New
        );
        assert_eq!(g.bind(&i), Bound::Dropped);
        assert!(!g.holds_rom(&i, ROM_A));
        assert_eq!(g.records_len(), 0);
    }

    /// ADR-048 A15 amendment k.2 (RUY-1640): the same record again, waiting or bound, is
    /// `Same` and changes nothing (no second bind, so no `HeldChanged`); one that differs in the
    /// app or the ROM is refused and the live record stays as it was.
    #[test]
    fn the_same_record_again_changes_nothing_and_a_different_one_is_refused() {
        let mut g = Grants::default();
        let (i, plain) = (id("p1", APP, "2"), id("p1", APP, "3"));
        assert_eq!(record(&mut g, &i, Some(ROM_A)), Recorded::New);
        assert_eq!(record(&mut g, &i, Some(ROM_A)), Recorded::Same, "waiting");
        assert_eq!(record(&mut g, &i, Some(ROM_B)), Recorded::Differs);
        assert_eq!(record(&mut g, &i, None), Recorded::Differs);
        assert_eq!(
            g.launch("p1", "org.example.Other", &i.scope, Some(ROM_A)),
            Recorded::Differs
        );
        assert_eq!(g.bind(&i), Bound::Record(Some(ROM_A.to_owned())));
        assert_eq!(record(&mut g, &i, Some(ROM_A)), Recorded::Same, "bound");
        assert_eq!(g.bind(&i), Bound::Nothing, "no second bind");
        assert_eq!(record(&mut g, &i, Some(ROM_B)), Recorded::Differs);
        assert!(g.holds_rom(&i, ROM_A) && !g.holds_rom(&i, ROM_B));
        assert_eq!(g.held_roms(&i), [ROM_A]);
        // "" equals "": a record without a ROM is the same as itself, never one with a ROM.
        assert_eq!(record(&mut g, &plain, None), Recorded::New);
        assert_eq!(record(&mut g, &plain, None), Recorded::Same);
        assert_eq!(record(&mut g, &plain, Some(ROM_A)), Recorded::Differs);
        assert_eq!(g.records_len(), 2);
    }

    /// RUY-1640 (lead review): a grant that lands after the end of its own launch, or of its
    /// instance, is refused, so a late `GrantLaunch` never holds the launch ROM again; another
    /// profile's scope of that name is not affected; only the last `ENDED_KEPT` are kept.
    #[test]
    fn an_ended_scope_takes_no_record_again() {
        let mut g = Grants::default();
        let (launch, inst, other) = (id("p1", APP, "2"), id("p1", APP, "3"), id("p2", APP, "2"));
        assert!(!g.launch_ended("p1", &launch.scope), "before its grant");
        assert_eq!(record(&mut g, &launch, Some(ROM_A)), Recorded::Ended);
        assert_eq!(g.bind(&launch), Bound::Nothing);
        assert!(!g.holds_rom(&launch, ROM_A));
        assert_eq!(record(&mut g, &inst, Some(ROM_A)), Recorded::New);
        g.bind(&inst);
        g.instance_ended("p1", &inst.scope);
        assert_eq!(record(&mut g, &inst, Some(ROM_A)), Recorded::Ended);
        assert_eq!(record(&mut g, &other, Some(ROM_A)), Recorded::New);
        assert_eq!(g.records_len(), 1);
        // Two ended so far: the oldest is forgotten once ENDED_KEPT have ended after it.
        for n in 0..ENDED_KEPT - 2 {
            g.launch_ended("p1", &id("p1", APP, &format!("{}", 100 + n)).scope);
        }
        assert_eq!(record(&mut g, &launch, None), Recorded::Ended, "still kept");
        g.launch_ended("p1", &id("p1", APP, "99").scope);
        assert_eq!(record(&mut g, &launch, None), Recorded::New);
        // The profile's end forgets its ended scopes with the rest.
        g.profile_gone("p1");
        assert_eq!(record(&mut g, &inst, None), Recorded::New);
    }

    /// ADR-048 A15 amendment k.4 (RUY-1640): there is no wait limit. An unbound record lives
    /// until the launch's end, the instance's end or the profile's end, however long its
    /// instance takes to call (`Grants` takes no time at all; the door's test waits 10 x 60 s).
    #[test]
    fn an_unbound_record_ends_at_the_launch_end_or_the_profile_end_only() {
        let mut g = Grants::default();
        let (ended, gone) = (id("p1", APP, "2"), id("p1", APP, "3"));
        assert_eq!(record(&mut g, &ended, Some(ROM_A)), Recorded::New);
        assert_eq!(record(&mut g, &gone, Some(ROM_A)), Recorded::New);
        assert_eq!(g.records_len(), 2);
        assert!(!g.launch_ended("p1", &ended.scope), "nothing was held");
        assert_eq!(g.bind(&ended), Bound::Nothing);
        assert_eq!(g.records_len(), 1);
        g.profile_gone("p1");
        assert_eq!(g.bind(&gone), Bound::Nothing);
        assert_eq!(g.records_len(), 0);
    }

    /// ADR-048 A15 amendment e (RUY-1630): the launch's end takes the record and its ROM, and is
    /// idempotent; an unbound record ends too.
    #[test]
    fn the_launch_end_takes_the_record_and_its_rom() {
        let mut g = Grants::default();
        let (i, waiting, plain) = (id("p1", APP, "2"), id("p1", APP, "3"), id("p1", APP, "4"));
        assert_eq!(record(&mut g, &i, Some(ROM_A)), Recorded::New);
        g.bind(&i);
        assert!(g.launch_ended("p1", &i.scope), "the held set shrank");
        assert!(!g.holds_rom(&i, ROM_A) && g.held_roms(&i).is_empty());
        assert_eq!(g.records_len(), 0);
        assert!(!g.launch_ended("p1", &i.scope), "twice: nothing more");
        assert_eq!(g.records_len(), 0);
        // An unbound record ends as well: it never binds.
        assert_eq!(record(&mut g, &waiting, Some(ROM_B)), Recorded::New);
        assert!(!g.launch_ended("p1", &waiting.scope), "nothing was held");
        assert_eq!(g.bind(&waiting), Bound::Nothing);
        assert!(!g.holds_rom(&waiting, ROM_B));
        // A launch without a ROM shrinks nothing.
        assert_eq!(record(&mut g, &plain, None), Recorded::New);
        g.bind(&plain);
        assert!(!g.launch_ended("p1", &plain.scope));
        assert_eq!(g.records_len(), 0);
    }

    /// RUY-1630: the launch's end takes the launch ROM only. The same id picked, or matched by a
    /// `hash` request, stays held; a key stays; another profile's end of that scope name changes
    /// nothing of this one's.
    #[test]
    fn the_launch_end_leaves_a_pick_a_hash_grant_and_another_profile() {
        let key = "rom.0123456789abcdef0123456789abcdef01234567";
        let mut g = Grants::default();
        let (picked, hashed, other) = (id("p1", APP, "2"), id("p1", APP, "3"), id("p2", APP, "2"));
        for i in [&picked, &hashed, &other] {
            assert_eq!(record(&mut g, i, Some(ROM_A)), Recorded::New);
            g.bind(i);
        }
        assert!(g.grant_roms(&picked, &[ROM_A.to_owned()]));
        assert!(g.grant_key(&picked, "roms.snes"));
        assert!(g.grant_hash_roms(&hashed, &[(ROM_A.to_owned(), vec![key.to_owned()])]));
        assert!(!g.launch_ended("p2x", &picked.scope), "no such profile's");
        assert!(!g.launch_ended("p1", &picked.scope), "still held: a pick");
        assert!(g.holds_rom(&picked, ROM_A) && g.holds_key(&picked, "roms.snes"));
        assert_eq!(g.held_roms(&picked), [ROM_A]);
        assert!(!g.launch_ended("p1", &hashed.scope));
        assert!(g.holds_rom(&hashed, ROM_A), "the hash grant stays");
        g.withdrawn("p1", APP, key);
        assert!(!g.holds_rom(&hashed, ROM_A), "until its key goes");
        assert!(
            g.holds_rom(&other, ROM_A),
            "p2's instance keeps its launch ROM"
        );
        assert_eq!(g.records_len(), 1, "p2's record lives");
    }

    /// The launch ROM and the same id picked count once against [`MAX_PER_INSTANCE`].
    #[test]
    fn the_launch_rom_counts_once() {
        let mut g = Grants::default();
        let i = id("p1", APP, "2");
        assert_eq!(record(&mut g, &i, Some(ROM_A)), Recorded::New);
        g.bind(&i);
        let mut roms: Vec<String> = (1..MAX_PER_INSTANCE).map(|n| format!("{n:032x}")).collect();
        assert!(g.grant_roms(&i, &roms));
        assert!(
            !g.grant_roms(&i, &[ROM_B.to_owned()]),
            "launch + 255 is full"
        );
        roms.push(ROM_A.to_owned());
        assert!(
            g.grant_roms(&i, &roms),
            "the launch ROM picked again is no new one"
        );
        assert_eq!(g.held_roms(&i).len(), MAX_PER_INSTANCE);
    }

    #[test]
    fn a_pick_is_those_roms_and_never_a_key() {
        let mut g = Grants::default();
        let i = id("p1", APP, "2");
        assert!(g.grant_roms(&i, &[ROM_A.to_owned()]));
        assert!(g.holds_rom(&i, ROM_A) && !g.holds_rom(&i, ROM_B));
        for key in [
            "roms.snes",
            "roms.all",
            "rom.0123456789abcdef0123456789abcdef01234567",
        ] {
            assert!(!g.holds_key(&i, key), "{key}");
        }
        assert!(g.grant_key(&i, "roms.snes"));
        assert!(g.holds_key(&i, "roms.snes") && !g.holds_key(&i, "roms.all"));
        assert!(
            !g.holds_key(&id("p1", APP, "3"), "roms.snes"),
            "its instance only"
        );
    }

    #[test]
    fn an_instance_holds_a_bounded_number() {
        let mut g = Grants::default();
        let i = id("p1", APP, "2");
        let roms: Vec<String> = (0..MAX_PER_INSTANCE).map(|n| format!("{n:032x}")).collect();
        assert!(g.grant_roms(&i, &roms));
        assert!(g.grant_roms(&i, &roms[..3]), "held already: nothing new");
        assert!(!g.grant_roms(&i, &[ROM_B.to_owned()]));
        assert!(!g.holds_rom(&i, ROM_B));
        for n in 0..MAX_PER_INSTANCE {
            assert!(g.grant_key(&i, &format!("roms.s{n}")));
        }
        assert!(!g.grant_key(&i, "roms.all"));
    }

    #[test]
    fn the_end_of_the_instance_ends_its_grants_and_no_other() {
        let mut g = Grants::default();
        let (a, b) = (id("p1", APP, "2"), id("p1", APP, "3"));
        assert_eq!(record(&mut g, &a, Some(ROM_A)), Recorded::New);
        g.bind(&a);
        g.grant_key(&a, "roms.snes");
        g.grant_roms(&b, &[ROM_B.to_owned()]);
        assert_eq!(g.instance_ended("p1", &a.scope), 2);
        assert!(!g.holds_rom(&a, ROM_A) && !g.holds_key(&a, "roms.snes"));
        assert!(g.holds_rom(&b, ROM_B));
        assert_eq!(g.instance_ended("p1", &a.scope), 0, "nothing left");
        assert_eq!(g.records_len(), 0, "its launch record ended too");
        assert_eq!(
            g.instance_ended("p2", &b.scope),
            0,
            "a scope is per profile"
        );
        assert!(g.holds_rom(&b, ROM_B));
    }

    #[test]
    fn a_profile_that_goes_takes_its_grants() {
        let mut g = Grants::default();
        let (a, other) = (id("p1", APP, "2"), id("p2", APP, "2"));
        g.grant_roms(&a, &[ROM_A.to_owned()]);
        g.grant_roms(&other, &[ROM_A.to_owned()]);
        let waiting = id("p1", APP, "9");
        assert_eq!(record(&mut g, &waiting, Some(ROM_B)), Recorded::New);
        g.profile_gone("p1");
        assert!(!g.holds_rom(&a, ROM_A));
        assert_eq!(g.bind(&waiting), Bound::Nothing, "the record too");
        assert_eq!(g.records_len(), 0);
        assert!(g.holds_rom(&other, ROM_A));
    }

    #[test]
    fn a_withdrawn_key_leaves_every_instance_of_that_app() {
        let mut g = Grants::default();
        let (a, b, c) = (
            id("p1", APP, "2"),
            id("p1", APP, "3"),
            id("p1", "org.example.Other", "4"),
        );
        for i in [&a, &b, &c] {
            g.grant_key(i, "roms.snes");
            g.grant_key(i, "roms.all");
        }
        g.grant_roms(&a, &[ROM_A.to_owned()]);
        g.withdrawn("p1", APP, "roms.snes");
        assert!(!g.holds_key(&a, "roms.snes") && !g.holds_key(&b, "roms.snes"));
        assert!(g.holds_key(&a, "roms.all"), "another key stays");
        assert!(g.holds_rom(&a, ROM_A), "a ROM id is no key");
        assert!(g.holds_key(&c, "roms.snes"), "another app keeps it");
    }

    /// RUY-1307 (ADR-048 A4): a ROM a hash request gave is held under its `rom.<sha1>` key and ends
    /// with that key's withdrawal in every instance of the app; a picked or launched one stays, and
    /// so does an id a pick gave too.
    #[test]
    fn a_withdrawn_rom_key_ends_the_ids_held_under_it() {
        let key_a = "rom.0123456789abcdef0123456789abcdef01234567";
        let key_b = "rom.fedcba9876543210fedcba9876543210fedcba98";
        let (a, b, c) = (
            id("p1", APP, "2"),
            id("p1", APP, "3"),
            id("p1", "org.example.Other", "4"),
        );
        let hashed = |rom: &str, key: &str| vec![(rom.to_owned(), vec![key.to_owned()])];
        let mut g = Grants::default();
        for i in [&a, &b, &c] {
            assert!(g.grant_hash_roms(i, &hashed(ROM_A, key_a)));
        }
        assert!(g.grant_hash_roms(&a, &hashed(ROM_B, key_b)));
        // B also picked ROM_A: the pick holds it under no key, before or after the hash grant.
        assert!(g.grant_roms(&b, &[ROM_A.to_owned()]));
        assert!(g.grant_hash_roms(&b, &hashed(ROM_A, key_a)));
        g.withdrawn("p1", APP, key_a);
        assert!(!g.holds_rom(&a, ROM_A), "held under the withdrawn key");
        assert!(g.holds_rom(&a, ROM_B), "another key's ROM stays");
        assert!(g.holds_rom(&b, ROM_A), "a pick is no key");
        assert!(g.holds_rom(&c, ROM_A), "another app keeps it");
        g.withdrawn("p1", APP, key_b);
        assert!(g.held_roms(&a).is_empty());
    }
}
