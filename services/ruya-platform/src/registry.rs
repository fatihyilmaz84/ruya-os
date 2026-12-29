//! Where capabilities plug into the door: each is `(interface name, capability key, handler)`.
//! The door (`door.rs`) gates every call of an interface by its key (identity, rate, the player's
//! permission) and tells every handler what it must forget (a connection that left, an instance
//! that ended, a profile that was removed, a key denied or cleared). A new capability registers
//! here; the door is not edited. Lifecycle (`lifecycle.rs`) is the first. A gating key is an exact
//! family of the one key table (`capabilities.rs`), so its default is defined. A capability gated
//! per call by more than one key (the ROM door, `roms.rs`: one key per scope) registers its hooks
//! only ([`Registry::register_hooks`]): `admit` refuses its interface, it identifies the caller
//! itself (`Platform::identify_caller`) and checks its keys with `Platform::use_states`.

use std::any::Any;

use ruya_profiles_client::Directory;

use crate::capabilities::family;

/// A capability's state. The default hooks keep nothing.
pub trait Handler: Any + Send {
    /// The unique bus name `name` left the bus.
    fn name_gone(&mut self, _name: &str) {}
    /// The profile `profile` no longer exists.
    fn profile_gone(&mut self, _profile: &str) {}
    /// The profile `profile` is no longer the active one (a switch to another, a lock); its apps
    /// are frozen, not ended. Not told for a removed profile ([`Handler::profile_gone`]).
    fn profile_left(&mut self, _profile: &str) {}
    /// The instance whose scope is `scope` in `profile`'s user manager ended (ruya-session's
    /// NotifyLifecycle "ended").
    fn instance_ended(&mut self, _profile: &str, _scope: &str) {}
    /// The player denied or cleared `key` for `app_id` in `profile` and it is not allowed any
    /// more; told to every handler, each keeps what is not of that key.
    fn withdrawn(&mut self, _profile: &str, _app_id: &str, _key: &str) {}
    /// Profiles1 was read again: `active` is signed in ("" for nobody) and `known` says who exists.
    /// Told after [`Handler::profile_gone`] and [`Handler::profile_left`].
    fn profiles_read(&mut self, _active: &str, _known: &Directory) {}
    fn as_any_mut(&mut self) -> &mut dyn Any;
}

struct Entry {
    interface: &'static str,
    /// `None` for a hooks-only capability (`register_hooks`): no one key gates it.
    key: Option<&'static str>,
    handler: Box<dyn Handler>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RegistryError {
    /// The interface is registered already.
    Duplicate(&'static str),
    /// Not an exact family of the key table (`capabilities::family`).
    BadKey(&'static str),
    /// Not an interface of the door (`org.ruyaos.Platform1.<Name>`).
    BadInterface(&'static str),
}

impl std::fmt::Display for RegistryError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            RegistryError::Duplicate(i) => write!(f, "{i} is registered already"),
            RegistryError::BadKey(k) => write!(f, "{k:?} is not a capability key"),
            RegistryError::BadInterface(i) => write!(f, "{i:?} is not a Platform1 interface"),
        }
    }
}

impl std::error::Error for RegistryError {}

#[derive(Default)]
pub struct Registry {
    entries: Vec<Entry>,
}

impl Registry {
    /// Every capability the service serves, registered: the one list the service and the developer
    /// mock (RUY-158) both start from. A new capability adds its line here.
    pub fn served() -> Result<Registry, RegistryError> {
        let mut registry = Registry::default();
        registry.register(
            crate::lifecycle::INTERFACE,
            crate::lifecycle::KEY,
            Box::<crate::lifecycle::Lifecycle>::default(),
        )?;
        registry.register_hooks(
            crate::players::INTERFACE,
            Box::<crate::players::Players>::default(),
        )?;
        registry.register_hooks(crate::roms::INTERFACE, Box::<crate::roms::Roms>::default())?;
        registry.register_hooks(
            crate::roms_manage::INTERFACE,
            Box::<crate::roms_manage::RomsManage>::default(),
        )?;
        Ok(registry)
    }

    pub fn register(
        &mut self,
        interface: &'static str,
        key: &'static str,
        handler: Box<dyn Handler>,
    ) -> Result<(), RegistryError> {
        if !family(key).is_some_and(|f| f.is_exact() && f.key == key) {
            return Err(RegistryError::BadKey(key));
        }
        self.push(interface, Some(key), handler)
    }

    /// A capability that hears the door's hooks but is gated by no one key: `key_of` is `None` for
    /// it, so `Platform::admit` refuses its interface (`not-allowed`) and it checks each call
    /// itself.
    pub fn register_hooks(
        &mut self,
        interface: &'static str,
        handler: Box<dyn Handler>,
    ) -> Result<(), RegistryError> {
        self.push(interface, None, handler)
    }

    fn push(
        &mut self,
        interface: &'static str,
        key: Option<&'static str>,
        handler: Box<dyn Handler>,
    ) -> Result<(), RegistryError> {
        let name = interface.strip_prefix("org.ruyaos.Platform1.");
        if !name.is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_alphanumeric())) {
            return Err(RegistryError::BadInterface(interface));
        }
        if self.entries.iter().any(|e| e.interface == interface) {
            return Err(RegistryError::Duplicate(interface));
        }
        self.entries.push(Entry {
            interface,
            key,
            handler,
        });
        Ok(())
    }

    /// The capability key that gates `interface`, `None` for an interface nobody registered.
    pub fn key_of(&self, interface: &str) -> Option<&'static str> {
        self.entries
            .iter()
            .find(|e| e.interface == interface)
            .and_then(|e| e.key)
    }

    /// The handler of `interface` as its own type.
    pub fn handler_mut<H: Handler>(&mut self, interface: &str) -> Option<&mut H> {
        self.entries
            .iter_mut()
            .find(|e| e.interface == interface)
            .and_then(|e| e.handler.as_any_mut().downcast_mut::<H>())
    }

    pub(crate) fn name_gone(&mut self, name: &str) {
        for e in &mut self.entries {
            e.handler.name_gone(name);
        }
    }

    pub(crate) fn profile_gone(&mut self, profile: &str) {
        for e in &mut self.entries {
            e.handler.profile_gone(profile);
        }
    }

    pub(crate) fn profile_left(&mut self, profile: &str) {
        for e in &mut self.entries {
            e.handler.profile_left(profile);
        }
    }

    pub(crate) fn instance_ended(&mut self, profile: &str, scope: &str) {
        for e in &mut self.entries {
            e.handler.instance_ended(profile, scope);
        }
    }

    pub(crate) fn profiles_read(&mut self, active: &str, known: &Directory) {
        for e in &mut self.entries {
            e.handler.profiles_read(active, known);
        }
    }

    pub(crate) fn withdrawn(&mut self, profile: &str, app_id: &str, key: &str) {
        for e in &mut self.entries {
            e.handler.withdrawn(profile, app_id, key);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Default)]
    struct Probe {
        seen: Vec<String>,
    }

    impl Handler for Probe {
        fn name_gone(&mut self, name: &str) {
            self.seen.push(format!("gone {name}"));
        }
        fn profile_gone(&mut self, profile: &str) {
            self.seen.push(format!("profile {profile}"));
        }
        fn profile_left(&mut self, profile: &str) {
            self.seen.push(format!("left {profile}"));
        }
        fn instance_ended(&mut self, profile: &str, scope: &str) {
            self.seen.push(format!("ended {profile} {scope}"));
        }
        fn withdrawn(&mut self, profile: &str, app_id: &str, key: &str) {
            self.seen
                .push(format!("withdrawn {profile} {app_id} {key}"));
        }
        fn as_any_mut(&mut self) -> &mut dyn Any {
            self
        }
    }

    #[derive(Default)]
    struct Quiet;

    impl Handler for Quiet {
        fn as_any_mut(&mut self) -> &mut dyn Any {
            self
        }
    }

    #[test]
    fn a_capability_plugs_in_by_interface_and_key() {
        let mut r = Registry::default();
        r.register(
            "org.ruyaos.Platform1.Probe",
            "lifecycle",
            Box::<Probe>::default(),
        )
        .expect("registers");
        r.register("org.ruyaos.Platform1.Quiet", "roms.manage", Box::new(Quiet))
            .expect("registers");
        assert_eq!(r.key_of("org.ruyaos.Platform1.Probe"), Some("lifecycle"));
        assert_eq!(r.key_of("org.ruyaos.Platform1.Quiet"), Some("roms.manage"));
        assert_eq!(r.key_of("org.ruyaos.Platform1.Other"), None);
        r.name_gone(":1.5");
        r.instance_ended("p1", "app-flatpak-org.x.App-7.scope");
        r.profile_gone("p2");
        r.profile_left("p1");
        r.withdrawn("p1", "org.x.App", "roms.snes");
        let probe = r
            .handler_mut::<Probe>("org.ruyaos.Platform1.Probe")
            .expect("typed access");
        assert_eq!(
            probe.seen,
            [
                "gone :1.5",
                "ended p1 app-flatpak-org.x.App-7.scope",
                "profile p2",
                "left p1",
                "withdrawn p1 org.x.App roms.snes"
            ],
            "every handler hears every key: each keeps what is not of it"
        );
        assert!(
            r.handler_mut::<Probe>("org.ruyaos.Platform1.Quiet")
                .is_none(),
            "another type"
        );
    }

    /// A hooks-only capability hears every hook, has no gating key, and is one interface like the
    /// others (a duplicate or a bad name is refused).
    #[test]
    fn a_hooks_only_capability_hears_the_hooks_and_no_key_gates_it() {
        let mut r = Registry::default();
        r.register_hooks("org.ruyaos.Platform1.Probe", Box::<Probe>::default())
            .expect("registers");
        assert_eq!(r.key_of("org.ruyaos.Platform1.Probe"), None);
        r.instance_ended("p1", "app-flatpak-org.x.App-7.scope");
        r.profile_gone("p2");
        let probe = r
            .handler_mut::<Probe>("org.ruyaos.Platform1.Probe")
            .expect("typed access");
        assert_eq!(
            probe.seen,
            ["ended p1 app-flatpak-org.x.App-7.scope", "profile p2"]
        );
        assert_eq!(
            r.register("org.ruyaos.Platform1.Probe", "lifecycle", Box::new(Quiet)),
            Err(RegistryError::Duplicate("org.ruyaos.Platform1.Probe"))
        );
        assert_eq!(
            r.register_hooks("org.ruyaos.Profiles1", Box::new(Quiet)),
            Err(RegistryError::BadInterface("org.ruyaos.Profiles1"))
        );
    }

    #[test]
    fn bad_registrations_are_refused() {
        let mut r = Registry::default();
        r.register(
            "org.ruyaos.Platform1.Probe",
            "lifecycle",
            Box::<Probe>::default(),
        )
        .expect("registers");
        assert_eq!(
            r.register("org.ruyaos.Platform1.Probe", "roms.all", Box::new(Quiet)),
            Err(RegistryError::Duplicate("org.ruyaos.Platform1.Probe"))
        );
        // A key must be one exact family: a family's form, a member of a parameterised family or
        // a key of no family has no single default to gate by.
        for bad in [
            "Bad Key",
            "captures",
            "roms.<system>",
            "roms.snes",
            "rom.<sha1>",
        ] {
            assert_eq!(
                r.register("org.ruyaos.Platform1.Q", bad, Box::new(Quiet)),
                Err(RegistryError::BadKey(bad))
            );
        }
        for bad in [
            "org.ruyaos.Profiles1",
            "org.ruyaos.Platform1.",
            "org.ruyaos.Platform1.A.B",
        ] {
            assert_eq!(
                r.register(bad, "roms.all", Box::new(Quiet)),
                Err(RegistryError::BadInterface(bad))
            );
        }
    }
}
