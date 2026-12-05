//! "Only this time" (ADR-048 A3, A10 point 8): what one app instance holds beyond the stored
//! permissions, in memory only, never written. An instance is (profile, scope), its identity's
//! own record (`identity.rs`), never an argument.
//!
//! - A **pending launch grant** (profile, app id, ROM entry id) comes from ruya-session through the
//!   root-only `Manage.GrantLaunch` before `flatpak run`, since the instance's name is not known
//!   yet. It binds to the first instance of that app in that profile identified afterwards (one
//!   the door knew before the grant is not it), is used once, and ends unbound after
//!   [`PENDING_FOR`]. A newer one for the same app and profile replaces it.
//! - An instance's grants: ROM ids (a launch, a pick) and keys ("Only this time" on the permission
//!   card). A ROM id is that one ROM: it never implies a key, so a pick never becomes a library
//!   grant. Each instance holds at most [`MAX_PER_INSTANCE`] of each.
//! - They end with the instance (`NotifyLifecycle` "ended"), with the profile, and a key's with a
//!   deny or a clear of that key for that app. A ROM id a `hash` request gave is held under the key
//!   that admitted it (its `rom.<sha1>`, else `roms.<system>` or `roms.all`) and ends with a deny or a
//!   clear of that key too (ADR-048 A4: a withdrawn grant
//!   stops new OpenRom calls; RUY-1307); a pick's or a launch's is held under no key and stays.
//!
//! Pure; time is passed in.

use std::collections::{BTreeMap, BTreeSet};
use std::time::{Duration, Instant};

use crate::identity::Identity;

/// How long a launch grant waits for its instance.
pub const PENDING_FOR: Duration = Duration::from_secs(60);
/// The most ROM ids, and the most keys, one instance holds.
pub const MAX_PER_INSTANCE: usize = 256;

/// (profile, scope).
type Instance = (String, String);

#[derive(Debug)]
struct Pending {
    rom: String,
    until: Instant,
    /// The scopes of the app in the profile the door knew when the grant came: not its instance.
    before: BTreeSet<String>,
}

#[derive(Debug, Default)]
struct Held {
    app_id: String,
    /// Each ROM id with the key it is held under: `Some(<the admitting key>)` for a `hash` request's,
    /// so a withdrawal of that key ends it; `None` for a pick's or a launch's, which no key ends.
    roms: BTreeMap<String, Option<String>>,
    keys: BTreeSet<String>,
}

impl Held {
    fn is_empty(&self) -> bool {
        self.roms.is_empty() && self.keys.is_empty()
    }
}

#[derive(Debug, Default)]
pub struct Grants {
    /// By (profile, app id).
    pending: BTreeMap<(String, String), Pending>,
    held: BTreeMap<Instance, Held>,
}

fn instance(id: &Identity) -> Instance {
    (id.profile.clone(), id.scope.clone())
}

impl Grants {
    /// A launch grant of `rom` for the next instance of `app_id` in `profile`; `before` are the
    /// scopes of that app in that profile already known (they are not the one launched now).
    pub fn launch(
        &mut self,
        profile: &str,
        app_id: &str,
        rom: &str,
        before: BTreeSet<String>,
        now: Instant,
    ) {
        self.expire(now);
        self.pending.insert(
            (profile.to_owned(), app_id.to_owned()),
            Pending {
                rom: rom.to_owned(),
                until: now + PENDING_FOR,
                before,
            },
        );
    }

    /// The door identified a new connection of the instance `id`: a pending launch grant of its
    /// app in its profile binds to it. The ROM id it bound, if any.
    pub fn identified(&mut self, id: &Identity, now: Instant) -> Option<String> {
        self.expire(now);
        let key = (id.profile.clone(), id.app_id.clone());
        if self
            .pending
            .get(&key)
            .is_none_or(|p| p.before.contains(&id.scope))
        {
            return None;
        }
        let pending = self.pending.remove(&key)?;
        self.hold(id).roms.insert(pending.rom.clone(), None);
        Some(pending.rom)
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
        self.grant(id, roms.iter().map(|r| (r.as_str(), None)))
    }

    /// The instance `id` is granted the ROMs a `hash` request matched this time, each `(id, key)`
    /// held under the key that admitted it: a deny or a clear of that key ends it ([`Grants::withdrawn`]).
    /// False, and nothing granted, when it would hold more than [`MAX_PER_INSTANCE`].
    pub fn grant_hash_roms(&mut self, id: &Identity, roms: &[(String, String)]) -> bool {
        self.grant(id, roms.iter().map(|(r, k)| (r.as_str(), Some(k.as_str()))))
    }

    /// One grant of ROM ids, each with the key it is held under. An id held under no key stays so
    /// (a pick outlasts the withdrawal of a key that also gave it).
    fn grant<'a>(
        &mut self,
        id: &Identity,
        roms: impl Iterator<Item = (&'a str, Option<&'a str>)> + Clone,
    ) -> bool {
        let held = self.hold(id);
        let new: BTreeSet<&str> = roms
            .clone()
            .map(|(r, _)| r)
            .filter(|r| !held.roms.contains_key(*r))
            .collect();
        if held.roms.len() + new.len() > MAX_PER_INSTANCE {
            return false;
        }
        for (rom, key) in roms {
            let under = held
                .roms
                .entry(rom.to_owned())
                .or_insert(key.map(str::to_owned));
            if key.is_none() {
                *under = None;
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
            .is_some_and(|h| h.roms.contains_key(rom))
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
            .map(|h| h.roms.keys().cloned().collect())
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
                h.roms.retain(|_, under| under.as_deref() != Some(key));
            }
            !h.is_empty()
        });
    }

    /// The instance `scope` of `profile` ended: everything it held. How many grants it held.
    pub fn instance_ended(&mut self, profile: &str, scope: &str) -> usize {
        self.held
            .remove(&(profile.to_owned(), scope.to_owned()))
            .map_or(0, |h| h.roms.len() + h.keys.len())
    }

    /// The profile is gone: its pending and held grants.
    pub fn profile_gone(&mut self, profile: &str) {
        self.pending.retain(|(p, _), _| p != profile);
        self.held.retain(|(p, _), _| p != profile);
    }

    fn expire(&mut self, now: Instant) {
        self.pending.retain(|_, p| now < p.until);
    }

    /// How many launch grants wait (for the tests and the log).
    pub fn pending_len(&self) -> usize {
        self.pending.len()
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
            app_path: None,
        }
    }

    #[test]
    fn a_launch_grant_binds_to_the_next_instance_only_and_once() {
        let t0 = Instant::now();
        let mut g = Grants::default();
        let old = id("p1", APP, "1");
        g.launch("p1", APP, ROM_A, [old.scope.clone()].into(), t0);
        assert_eq!(
            g.identified(&old, t0),
            None,
            "an instance known before is not it"
        );
        assert_eq!(
            g.identified(&id("p2", APP, "2"), t0),
            None,
            "another profile"
        );
        assert_eq!(
            g.identified(&id("p1", "org.example.Other", "2"), t0),
            None,
            "another app"
        );
        let new = id("p1", APP, "2");
        assert_eq!(g.identified(&new, t0), Some(ROM_A.to_owned()));
        assert!(g.holds_rom(&new, ROM_A));
        let second = id("p1", APP, "3");
        assert_eq!(g.identified(&second, t0), None, "used once");
        assert!(!g.holds_rom(&second, ROM_A), "visible only to its instance");
        assert!(!g.holds_rom(&old, ROM_A));
        assert_eq!(g.pending_len(), 0);
    }

    #[test]
    fn an_unbound_launch_grant_ends_after_sixty_seconds() {
        let t0 = Instant::now();
        let mut g = Grants::default();
        g.launch("p1", APP, ROM_A, BTreeSet::new(), t0);
        let late = id("p1", APP, "2");
        assert_eq!(g.identified(&late, t0 + PENDING_FOR), None);
        assert!(!g.holds_rom(&late, ROM_A));
        g.launch("p1", APP, ROM_A, BTreeSet::new(), t0);
        let just = id("p1", APP, "3");
        assert_eq!(
            g.identified(&just, t0 + PENDING_FOR - Duration::from_millis(1)),
            Some(ROM_A.to_owned())
        );
    }

    #[test]
    fn a_newer_launch_grant_replaces_the_waiting_one() {
        let t0 = Instant::now();
        let mut g = Grants::default();
        g.launch("p1", APP, ROM_A, BTreeSet::new(), t0);
        g.launch("p1", APP, ROM_B, BTreeSet::new(), t0);
        let i = id("p1", APP, "2");
        assert_eq!(g.identified(&i, t0), Some(ROM_B.to_owned()));
        assert!(!g.holds_rom(&i, ROM_A));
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
        let t0 = Instant::now();
        let mut g = Grants::default();
        let (a, b) = (id("p1", APP, "2"), id("p1", APP, "3"));
        g.launch("p1", APP, ROM_A, BTreeSet::new(), t0);
        g.identified(&a, t0);
        g.grant_key(&a, "roms.snes");
        g.grant_roms(&b, &[ROM_B.to_owned()]);
        assert_eq!(g.instance_ended("p1", &a.scope), 2);
        assert!(!g.holds_rom(&a, ROM_A) && !g.holds_key(&a, "roms.snes"));
        assert!(g.holds_rom(&b, ROM_B));
        assert_eq!(g.instance_ended("p1", &a.scope), 0, "nothing left");
        assert_eq!(
            g.instance_ended("p2", &b.scope),
            0,
            "a scope is per profile"
        );
        assert!(g.holds_rom(&b, ROM_B));
    }

    #[test]
    fn a_profile_that_goes_takes_its_grants() {
        let t0 = Instant::now();
        let mut g = Grants::default();
        let (a, other) = (id("p1", APP, "2"), id("p2", APP, "2"));
        g.grant_roms(&a, &[ROM_A.to_owned()]);
        g.grant_roms(&other, &[ROM_A.to_owned()]);
        g.launch("p1", APP, ROM_B, BTreeSet::new(), t0);
        g.profile_gone("p1");
        assert!(!g.holds_rom(&a, ROM_A));
        assert_eq!(
            g.identified(&id("p1", APP, "9"), t0),
            None,
            "the pending one too"
        );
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
        let hashed = |rom: &str, key: &str| vec![(rom.to_owned(), key.to_owned())];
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
