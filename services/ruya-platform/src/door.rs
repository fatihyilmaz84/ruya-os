//! The door: every call of a capability's interface passes [`Platform::admit`] (the caller's rate,
//! its identity from the connection, its profile, the player's permission), and the management
//! calls (`Manage`) read, set and clear the permissions and take launch records. Pure apart from
//! the injected reads (`identity.rs`) and the permission files (`store.rs`); time is passed in.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::sync::Mutex;
use std::time::Instant;

use ruya_flatpak::maker::{Apps, Build};
use ruya_flatpak::reserved::ImageExtensions;
use ruya_flatpak::scope::is_instance_scope;
use ruya_flatpak::valid_app_id;
use ruya_ids::{valid_entry_id, valid_profile_id};
pub use ruya_profiles_client::Directory;

use ruya_systems::Systems;

use crate::builds::Builds;
use crate::capabilities::{
    family, known_system, rom_key, rom_of_key, state_of, Family, State, FAMILIES, ROMS_SYSTEM,
};
use crate::grants::{Bound, Grants, Recorded};
use crate::identity::{identify, Caller, Identity, Procfs, Users};
use crate::limits::{
    self, Buckets, CALLER_RATE, LAUNCH_RECORD_WAIT, MAX_APP_ID, MAX_CAPABILITY, MAX_IDENTIFIED,
    MAX_PROFILE_ID, MAX_ROM_ID, MAX_SCOPE,
};
use crate::manager::ManagerApps;
use crate::registry::Registry;
use crate::store::{Choice, Choices, Store, WriteError, MAX_COVERS};
use crate::Status;

/// Which profiles a call is taken from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Gate {
    /// The active (signed-in) profile only: an app of a profile that left is frozen and has no
    /// business asking for anything (api-surface.md: "a profile that is not active").
    ActiveProfile,
    /// Any existing profile: an answer to the OS (SaveDone after a Stopping, which power-off sends
    /// to every profile's apps).
    AnyProfile,
}

/// Who may call `Manage`: root and the shell's user (`shell_uid`, looked up by name; `None` when it
/// could not be found, then root only). The bus policy says the same; this is defence in depth.
pub use ruya_users::root_or_shell as may_manage;

/// Who may send lifecycle events and launch records (`NotifyLifecycle`, `GrantLaunch`,
/// `EndLaunch`, org.ruyaos.Caller "root"): root only.
pub fn may_notify(uid: u32) -> bool {
    uid == 0
}

/// Who changes a permission: root (an OS service) or the shell. An admin-only key from the shell
/// needs an admin signed in (ADR-048 A3); root is not asked.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Manager {
    Root,
    Shell,
}

impl Manager {
    /// The manager of a `Manage` caller's uid (the adapter checked that it may manage). `None`,
    /// the session-bus dev mode where nobody is checked, counts as the shell, the stricter one.
    pub fn of(uid: Option<u32>) -> Manager {
        if uid == Some(0) {
            Manager::Root
        } else {
            Manager::Shell
        }
    }
}

/// A string argument's size and characters (`limits::text`); `InvalidArgument` otherwise.
pub fn arg(s: &str, max: usize) -> Result<&str, Status> {
    limits::text(s, max).map_err(|_| Status::InvalidArgument)
}

/// The form of a scope argument that names an instance by its Flatpak scope without its app
/// (`NotifyLifecycle`, `EndLaunch`): `app-flatpak-<...>.scope`. Only an exact key matches anything.
pub fn is_scope_form(scope: &str) -> bool {
    scope.starts_with("app-flatpak-") && scope.ends_with(".scope")
}

/// Runs `f` on the shared core; `None` if a panic poisoned the lock (the call answers `failed`).
/// The adapter and the ROM door's flows (`roms.rs`) take the core this way, never across an await.
pub fn with<R>(core: &Mutex<Platform>, f: impl FnOnce(&mut Platform) -> R) -> Option<R> {
    match core.lock() {
        Ok(mut door) => Some(f(&mut door)),
        Err(_) => {
            eprintln!("ruya-platform: the core's lock is poisoned");
            None
        }
    }
}

pub struct Platform {
    procfs: Box<dyn Procfs>,
    users: Box<dyn Users>,
    /// The profiles (and guests) Profiles1 lists, with its admins and temporary guests; `None`
    /// until it answered: then nobody is a profile and nothing is removed.
    profiles: Option<Directory>,
    active: String,
    store: Store,
    /// The installed apps' builds, which decide whether a stored choice counts (`builds.rs`).
    builds: Builds,
    /// The identity of each unique name that passed the recipe, until the name leaves the bus.
    names: HashMap<String, Identity>,
    /// (profile, scope): when the instance was first identified, whatever connections it opens
    /// later; dropped with the instance and its profile. At most [`MAX_IDENTIFIED`].
    identified_at: HashMap<(String, String), Instant>,
    by_name: Buckets<String>,
    /// (profile, scope): one bucket per instance, whatever connections it opens.
    by_instance: Buckets<(String, String)>,
    registry: Registry,
    /// What instances hold "only this time" (`grants.rs`), never written.
    grants: Grants,
    /// The systems of the image's systems file, which decide the `roms.<system>` keys
    /// (`capabilities::known_system`); `None` until [`Platform::with_systems`]: those keys are
    /// refused.
    systems: Option<Systems>,
    /// The apps the manager doors admit (`manager::ManagerApps`); empty until
    /// [`Platform::with_manager_apps`]: then it admits nobody.
    manager_apps: ManagerApps,
    /// What a manager app's extensions are compared with (`manager::instance_keys_refusal`,
    /// ADR-048 A15 amendment (m).5); `None` until [`Platform::with_image_extensions`]: then the
    /// manager door admits nobody.
    image_extensions: Option<ImageExtensions>,
    /// The last place handed out among both ROM doors' requests ([`Platform::next_sequence`]).
    sequence: u64,
    /// The player's no to a `hash` request while the collection is looked up for it, by request id:
    /// kept here so that the request's end does not take it along ([`Platform::refusal_begins`]).
    refusing: BTreeMap<String, Refusal>,
}

/// A `hash` request the player refused: who asked, for what.
#[derive(Debug, Clone)]
pub struct Refusal {
    pub who: Identity,
    pub system: String,
    pub sha1s: Vec<String>,
}

impl Platform {
    pub fn new(
        procfs: Box<dyn Procfs>,
        users: Box<dyn Users>,
        store: Store,
        registry: Registry,
    ) -> Platform {
        Platform {
            procfs,
            users,
            profiles: None,
            active: String::new(),
            store,
            builds: Builds::default(),
            names: HashMap::new(),
            identified_at: HashMap::new(),
            by_name: Buckets::new(CALLER_RATE),
            by_instance: Buckets::new(CALLER_RATE),
            registry,
            grants: Grants::default(),
            systems: None,
            manager_apps: ManagerApps::default(),
            image_extensions: None,
            sequence: 0,
            refusing: BTreeMap::new(),
        }
    }

    /// The door that compares a manager app's extensions with `image` (read at start).
    pub fn with_image_extensions(mut self, image: ImageExtensions) -> Platform {
        self.image_extensions = Some(image);
        self
    }

    /// The image's extensions, `None` when they could not be read.
    pub fn image_extensions(&self) -> Option<&ImageExtensions> {
        self.image_extensions.as_ref()
    }

    /// The door that admits `apps` to the manager doors (the admission file read at start).
    pub fn with_manager_apps(mut self, apps: ManagerApps) -> Platform {
        self.manager_apps = apps;
        self
    }

    /// Does the admission list give `app_id` the manager door of `capability` (ADR-048 A12.1, ADR-067)?
    pub fn is_manager_app(&self, app_id: &str, capability: &str) -> bool {
        self.manager_apps.admits(app_id, capability)
    }

    /// The next place among both ROM doors' requests: `ListAccessRequests` lists them oldest
    /// first across the two tables.
    pub(crate) fn next_sequence(&mut self) -> u64 {
        self.sequence += 1;
        self.sequence
    }

    /// The door that knows `systems` (the systems file read at start). Without them every
    /// `roms.<system>` write fails closed (`capabilities::known_system`).
    pub fn with_systems(mut self, systems: Systems) -> Platform {
        self.systems = Some(systems);
        self
    }

    /// The active profile as Profiles1 last answered (`""` for nobody).
    pub fn active(&self) -> &str {
        &self.active
    }

    pub fn registry_mut(&mut self) -> &mut Registry {
        &mut self.registry
    }

    /// The instances' "only this time" grants (`grants.rs`).
    pub fn grants(&self) -> &Grants {
        &self.grants
    }

    pub fn grants_mut(&mut self) -> &mut Grants {
        &mut self.grants
    }

    /// The gate of a call of `interface`: [`Platform::identify_caller`], then the player's
    /// permission for the interface's capability. An interface no one key gates (a hooks-only
    /// capability, `Registry::register_hooks`) is refused here: it checks its own keys.
    pub fn admit(
        &mut self,
        caller: &Caller<'_>,
        interface: &str,
        gate: Gate,
        now: Instant,
    ) -> Result<Identity, Status> {
        let Some(key) = self.registry.key_of(interface) else {
            return Err(Status::NotAllowed);
        };
        let id = self.identify_caller(caller, gate, now)?;
        if !self.may_use(&id, key)? {
            return Err(Status::NotAllowed);
        }
        Ok(id)
    }

    /// Who calls, in this order: the connection's bucket (before any read, so a flood costs
    /// nothing), the identity (cached per unique name; a new one binds the launch record of its scope),
    /// the instance's bucket, the profile (`gate`). Every call of an app passes it, through
    /// [`Platform::admit`] or (the ROM door) directly.
    pub fn identify_caller(
        &mut self,
        caller: &Caller<'_>,
        gate: Gate,
        now: Instant,
    ) -> Result<Identity, Status> {
        if !self.by_name.take(&caller.name.to_owned(), now) {
            return Err(Status::RateLimited);
        }
        let id = match self.names.get(caller.name) {
            Some(id) => id.clone(),
            None => {
                let profiles = self.profiles.as_ref();
                let found = identify(&*self.procfs, &*self.users, caller, |p| {
                    profiles.is_some_and(|known| known.ids.contains(p))
                });
                match found {
                    Ok(id) => {
                        self.names.insert(caller.name.to_owned(), id.clone());
                        self.first_identified(&id, now);
                        self.bind_record(&id);
                        id
                    }
                    Err(why) => {
                        eprintln!("ruya-platform: {} is not an app: {why}", caller.name);
                        return Err(Status::NotAnApp);
                    }
                }
            }
        };
        if !self
            .by_instance
            .take(&(id.profile.clone(), id.scope.clone()), now)
        {
            return Err(Status::RateLimited);
        }
        if gate == Gate::ActiveProfile && id.profile != self.active {
            return Err(Status::NotAllowed);
        }
        Ok(id)
    }

    /// The instance `id` was identified at `now`: kept when it is the first time.
    fn first_identified(&mut self, id: &Identity, now: Instant) {
        let instance = (id.profile.clone(), id.scope.clone());
        if self.identified_at.len() < MAX_IDENTIFIED {
            self.identified_at.entry(instance).or_insert(now);
        }
    }

    /// Until when a request of the instance `id` waits for its launch record (ADR-048 A24.2):
    /// [`LAUNCH_RECORD_WAIT`] after the instance's first call, never after a request. `None` when it
    /// does not wait: the record is there, none can come any more, or the time has passed.
    pub fn launch_record_due(&self, id: &Identity, now: Instant) -> Option<Instant> {
        let first = self
            .identified_at
            .get(&(id.profile.clone(), id.scope.clone()))?;
        Some(*first + LAUNCH_RECORD_WAIT).filter(|due| now < *due && self.grants.awaits_record(id))
    }

    /// What the door knows of the installed apps' builds (`builds.rs`).
    pub fn builds(&self) -> &Builds {
        &self.builds
    }

    pub(crate) fn builds_mut(&mut self) -> &mut Builds {
        &mut self.builds
    }

    /// May the instance `id` go on after a wait, as the connection `name` was identified before it:
    /// the connection is still there and `gate` still lets its profile through.
    pub(crate) fn still_admits(&self, id: &Identity, name: &str, gate: Gate) -> Result<(), Status> {
        if self.names.get(name) != Some(id) {
            return Err(Status::NotAnApp);
        }
        if gate == Gate::ActiveProfile && id.profile != self.active {
            return Err(Status::NotAllowed);
        }
        Ok(())
    }

    /// Would a read of the installed apps tell more of the instance `id`: it has a stored allow, and
    /// nobody said yet who made the build it runs (`Builds::worth_a_read`). No file is read for a
    /// build that is known.
    pub(crate) fn worth_a_read(&self, id: &Identity) -> bool {
        let Some(commit) = id.commit() else {
            return false;
        };
        self.builds.of_commit(&id.app_id, commit).is_none()
            && self
                .app_choices(&id.profile, &id.app_id)
                .is_ok_and(|choices| {
                    choices
                        .values()
                        .any(|c| self.builds.worth_a_read(c, &id.app_id, commit))
                })
    }

    /// Every stored choice, by profile. A file that cannot be read is left out: nothing in it is
    /// changed.
    pub(crate) fn held_choices(&self) -> BTreeMap<String, Choices> {
        let profiles = self.store.profiles().unwrap_or_else(|err| {
            eprintln!("ruya-platform: permission files not listed: {err}");
            Default::default()
        });
        profiles
            .into_iter()
            .filter_map(|profile| match self.store.load(&profile) {
                Ok(choices) => Some((profile, choices)),
                Err(err) => {
                    eprintln!("ruya-platform: permissions of {profile} not readable: {err}");
                    None
                }
            })
            .collect()
    }

    /// `apps` is the whole list of installed apps. The stored choices `held` (what there was before
    /// the list was asked for) go along with the update of their maker, learn a maker that was not
    /// known, or go with the app they were for (`Builds::reconciled`). An instance that still runs a
    /// build whose choice went keeps what it holds until it ends: it is the app the player chose.
    pub(crate) fn follow_apps(&mut self, held: &BTreeMap<String, Choices>, apps: Apps) {
        self.builds.follow(apps);
        for (profile, choices) in held {
            let judge = |app_id: &str, choice: &Choice| self.builds.reconciled(app_id, choice);
            match self.store.reconcile(profile, choices, judge) {
                Ok(deleted) => {
                    for (app_id, key) in deleted {
                        eprintln!(
                            "ruya-platform: {profile} {app_id} {key} forgotten: the app it was for is not installed any more"
                        );
                    }
                }
                Err(err) => {
                    eprintln!(
                        "ruya-platform: permissions of {profile} not brought up to date: {err}"
                    )
                }
            }
        }
    }

    /// May the instance `id` use `key` now: allowed, or asked and granted this time to that
    /// instance (`grants.rs`). A ROM id the instance holds is no key: a pick never opens a
    /// library scope.
    pub fn may_use(&self, id: &Identity, key: &str) -> Result<bool, Status> {
        Ok(self.use_states(id, &[key])?[0] == State::Allow)
    }

    /// The state of each of `keys` for the instance `id`, with one read of its permission file:
    /// the player's choice when it counts for the build the instance runs (`builds.rs`), else the
    /// family's default, and an unset key the instance was granted
    /// this time (`grants.rs`) is `Allow`. The ROM door tells a stored no (`Deny`) from a key
    /// still to ask (`Ask`), which [`Platform::may_use`] folds into one `false`.
    pub fn use_states(&self, id: &Identity, keys: &[&str]) -> Result<Vec<State>, Status> {
        let own = self.own_choices(id)?;
        Ok(keys
            .iter()
            .map(|key| match state_of(key, self.chosen(id, &own, key)) {
                State::Ask if self.grants.holds_key(id, key) => State::Allow,
                state => state,
            })
            .collect())
    }

    /// Does the instance `id` hold some `roms.<system>` key now, stored allowed or granted this
    /// time? One read of its permission file; the ROM door asks it before it looks an entry's
    /// system up, so an app with no such key costs no GameData1 call.
    pub fn may_use_some_system(&self, id: &Identity) -> Result<bool, Status> {
        let system_key = |key: &str| family(key).is_some_and(|f| f.key == ROMS_SYSTEM);
        let own = self.own_choices(id)?;
        Ok(own
            .iter()
            .any(|(key, choice)| choice.allowed && system_key(key))
            || self.grants.keys(id).any(system_key))
    }

    /// The player's yes or no for `key` that counts for the instance `id`, whose choices are `own`: a
    /// no they just gave ([`Platform::refusal_begins`]), the key's own choice, or for a ROM without one the no
    /// that covers it (`Choice::covers_rom`, ADR-048 A39).
    fn chosen(&self, id: &Identity, own: &BTreeMap<String, Choice>, key: &str) -> Option<bool> {
        let Some(sha1) = rom_of_key(key) else {
            return own.get(key).map(|choice| choice.allowed);
        };
        let just_refused = self.refusing.values().any(|r| {
            r.who.profile == id.profile
                && r.who.app_id == id.app_id
                && r.sha1s.iter().any(|s| s == sha1)
        });
        if just_refused {
            return Some(false);
        }
        let covered = || own.values().any(|choice| choice.covers_rom(sha1));
        own.get(key)
            .map(|choice| choice.allowed)
            .or_else(|| covered().then_some(false))
    }

    /// The player refused the `hash` request `request`: until its lookup is back
    /// ([`Platform::refusal_ends`]) every ROM it names is refused to the app, whatever ends the request.
    pub(crate) fn refusal_begins(&mut self, request: &str, refusal: Refusal) {
        self.refusing.insert(request.to_owned(), refusal);
    }

    /// The lookup of the refused `request` is back: what was refused, for [`Platform::refuse_roms`].
    pub(crate) fn refusal_ends(&mut self, request: &str) -> Option<Refusal> {
        self.refusing.remove(request)
    }

    /// The choices the player made for the build the instance `id` runs, key by key.
    pub(crate) fn own_choices(&self, id: &Identity) -> Result<BTreeMap<String, Choice>, Status> {
        let mut choices = self.app_choices(&id.profile, &id.app_id)?;
        choices.retain(|_, choice| self.builds.counts(choice, &id.app_id, id.commit()));
        Ok(choices)
    }

    /// The player's choices for (profile, app), whatever build they were for; a file that cannot be
    /// read fails closed.
    fn app_choices(&self, profile: &str, app_id: &str) -> Result<BTreeMap<String, Choice>, Status> {
        match self.store.load(profile) {
            Ok(mut apps) => Ok(apps.remove(app_id).unwrap_or_default()),
            Err(err) => {
                eprintln!("ruya-platform: permissions of {profile} not readable: {err}");
                Err(Status::Failed)
            }
        }
    }

    /// The unique names identified as the instance `scope` of `profile`, sorted: where a signal
    /// for that instance alone goes (the ROM door's `RomAccessResponse`).
    pub fn names_of(&self, profile: &str, scope: &str) -> Vec<String> {
        let mut names: Vec<String> = self
            .names
            .iter()
            .filter(|(_, id)| id.profile == profile && id.scope == scope)
            .map(|(name, _)| name.clone())
            .collect();
        names.sort();
        names
    }

    /// The identity the unique name `name` was identified as, while it is on the bus (the
    /// manager door's signals check it again at send time).
    pub fn identity_of(&self, name: &str) -> Option<&Identity> {
        self.names.get(name)
    }

    /// The systems of the image's systems file, `None` when it was not read
    /// (`capabilities::known_system`).
    pub fn systems(&self) -> Option<&Systems> {
        self.systems.as_ref()
    }

    /// Is `profile` a temporary guest (`guest` of Profiles1's ListLooks)? A guest keeps nothing: the ROM
    /// door turns its Always into Only this time, and the saves door refuses it.
    pub fn is_guest(&self, profile: &str) -> bool {
        self.profiles
            .as_ref()
            .is_some_and(|dir| dir.guests.contains(profile))
    }

    /// Does `profile` play as a guest: a temporary guest, or a kept profile with the guest role?
    /// The ROM Manager's door refuses both (ADR-048 A12.1). Unknown before Profiles1 answered: then
    /// nobody is identified anyway.
    pub fn plays_as_guest(&self, profile: &str) -> bool {
        self.profiles
            .as_ref()
            .is_some_and(|dir| dir.guests.contains(profile) || dir.guest_role.contains(profile))
    }

    /// Is `profile` an admin (the role of Profiles1's ListLooks)?
    pub fn is_admin(&self, profile: &str) -> bool {
        self.profiles
            .as_ref()
            .is_some_and(|dir| dir.admins.contains(profile))
    }

    /// Profiles1 said which profiles exist (with its admins and temporary guests) and which is
    /// active. Everything of a profile that is gone is dropped: its cached identities, the
    /// capabilities' state, its "only this time" grants, its permission file (also a file left of
    /// a profile removed while the service was down). A profile that is still there but no longer
    /// the active one (a switch, a lock) is told to the capabilities (`Handler::profile_left`:
    /// the ROM doors end its requests). The profiles whose file was removed.
    pub fn follow_profiles(&mut self, known: Directory, active: &str, now: Instant) -> Vec<String> {
        let gone: Vec<String> = self
            .profiles
            .iter()
            .flat_map(|d| d.ids.iter())
            .filter(|p| !known.ids.contains(*p))
            .cloned()
            .collect();
        self.names.retain(|_, id| known.ids.contains(&id.profile));
        self.identified_at.retain(|(p, _), _| known.ids.contains(p));
        for profile in &gone {
            self.registry.profile_gone(profile);
            self.grants.profile_gone(profile);
        }
        if !self.active.is_empty() && self.active != active && !gone.contains(&self.active) {
            self.registry.profile_left(&self.active);
        }
        self.registry
            .admins_read(&|profile| known.admins.contains(profile));
        self.by_instance.forget_full(now);
        let removed = match self.store.retain(&known.ids) {
            Ok(removed) => removed,
            Err(err) => {
                eprintln!("ruya-platform: permission files not swept: {err}");
                Vec::new()
            }
        };
        self.profiles = Some(known);
        self.active = active.to_owned();
        removed
    }

    /// A unique name left the bus: its identity, its bucket and what the capabilities hold for it.
    pub fn name_gone(&mut self, name: &str, now: Instant) {
        self.names.remove(name);
        self.by_name.forget(&name.to_owned());
        self.by_instance.forget_full(now);
        self.registry.name_gone(name);
    }

    /// After a call was served: the bus says whether `name` still has an owner. A name that left
    /// while the call waited for its credentials had its NameOwnerChanged handled before the call
    /// cached or registered it, so it is forgotten now (`name_gone` is the same either way).
    pub fn forget_if_gone(&mut self, name: &str, has_owner: bool, now: Instant) {
        if !has_owner {
            self.name_gone(name, now);
        }
    }

    /// Is an identity cached for the unique name `name`?
    pub fn knows(&self, name: &str) -> bool {
        self.names.contains_key(name)
    }

    fn known_profile(&self, profile: &str) -> Result<&Directory, Status> {
        let profile = arg(profile, MAX_PROFILE_ID)?;
        match &self.profiles {
            Some(dir) if valid_profile_id(profile) && dir.ids.contains(profile) => Ok(dir),
            _ => Err(Status::InvalidArgument),
        }
    }

    /// `Manage.ListCapabilities`: every family of the key table with its unset state and whether
    /// it is admin only.
    pub fn list_capabilities(&self) -> Vec<(String, String, bool)> {
        FAMILIES
            .iter()
            .map(|f| (f.key.to_owned(), f.unset.as_str().to_owned(), f.admin_only))
            .collect()
    }

    /// `Manage.ListPermissions`: every (app id, capability, allowed) the player set for `profile`.
    pub fn list_permissions(&self, profile: &str) -> Result<Vec<(String, String, bool)>, Status> {
        self.known_profile(profile)?;
        let choices = self.store.load(profile).map_err(|err| {
            eprintln!("ruya-platform: permissions of {profile} not readable: {err}");
            Status::Failed
        })?;
        Ok(choices
            .into_iter()
            .flat_map(|(app, caps)| {
                caps.into_iter()
                    .map(move |(cap, choice)| (app.clone(), cap, choice.allowed))
            })
            .collect())
    }

    /// The checks of a change of (profile, app, key) by `by`: the arguments, then the two rules
    /// the service can tell itself (ADR-048 A3): a temporary guest keeps nothing, and an
    /// admin-only key from the shell needs an admin signed in. Who may change whose permissions
    /// otherwise is the shell's rule (`Platform.mayChange`).
    fn may_change(
        &self,
        profile: &str,
        app_id: &str,
        key: &str,
        by: Manager,
    ) -> Result<&'static Family, Status> {
        let dir = self.known_profile(profile)?;
        let (Ok(app_id), Ok(key)) = (arg(app_id, MAX_APP_ID), arg(key, MAX_CAPABILITY)) else {
            return Err(Status::InvalidArgument);
        };
        let Some(fam) = family(key).filter(|_| valid_app_id(app_id)) else {
            return Err(Status::InvalidArgument);
        };
        if dir.guests.contains(profile) {
            return Err(Status::NotAllowed);
        }
        if fam.admin_only && by == Manager::Shell && !dir.admins.contains(&self.active) {
            return Err(Status::NotAllowed);
        }
        Ok(fam)
    }

    /// What the app's instances hold of `key` ends: the capabilities' state (Lifecycle: its
    /// registrations) and their "only this time" grants of it.
    fn withdraw(&mut self, profile: &str, app_id: &str, key: &str) {
        self.registry.withdrawn(profile, app_id, key);
        self.grants.withdrawn(profile, app_id, key);
    }

    /// `Manage.SetPermission`: the choice is for the installed app. An allow is `Failed` while that
    /// is not known (the adapter reads the list first, `AppList::know`); a no is stored anyway.
    pub fn set_permission(
        &mut self,
        profile: &str,
        app_id: &str,
        capability: &str,
        allowed: bool,
        by: Manager,
    ) -> Status {
        let build = self.builds.installed(app_id).cloned();
        // The same no again changes nothing: what it covers stays, unless it was another maker's app's.
        let stored = self.store.load(profile).unwrap_or_default();
        let stored = stored.get(app_id).and_then(|keys| keys.get(capability));
        let covers = stored
            .filter(|_| !allowed)
            .filter(|no| {
                build.is_none() || no.build.is_none() || self.builds.is_installed(app_id, no)
            })
            .map_or_else(BTreeSet::new, |no| no.covers.clone());
        let choice = Choice {
            allowed,
            build,
            covers,
        };
        self.change_permission(profile, app_id, capability, choice, by)
    }

    /// The player's answer to a request of the instance `who`: the choice is for the build that
    /// asked.
    pub fn answer_permission(
        &mut self,
        who: &Identity,
        capability: &str,
        allowed: bool,
        by: Manager,
    ) -> Status {
        self.store_answer(who, capability, allowed, BTreeSet::new(), by)
    }

    /// The player's no to a `hash` request of the instance `who` that named `sha1s`, `matched` of them
    /// in the collection: a no for each matched one, which covers the others that have no choice of
    /// their own (ADR-048 A39). The first refusal of the store stops the writes and is answered.
    pub fn refuse_roms(
        &mut self,
        who: &Identity,
        sha1s: &[String],
        matched: &BTreeSet<String>,
        by: Manager,
    ) -> Status {
        let own = match self.own_choices(who) {
            Ok(own) => own,
            Err(status) => return status,
        };
        let covers: BTreeSet<String> = sha1s
            .iter()
            .filter(|s| !matched.contains(*s) && !own.contains_key(&rom_key(s)))
            .cloned()
            .collect();
        for sha1 in matched {
            // Refused before, by a card of another instance that was open too: what that no covers stays.
            // What does not fit needs no place: a full list covers every ROM.
            let key = rom_key(sha1);
            let mut all = own
                .get(&key)
                .map_or_else(BTreeSet::new, |no| no.covers.clone());
            for covered in &covers {
                if all.len() < MAX_COVERS {
                    all.insert(covered.clone());
                }
            }
            let status = self.store_answer(who, &key, false, all, by);
            if status != Status::Ok {
                return status;
            }
        }
        Status::Ok
    }

    /// Stores an answer for the build the instance `who` runs.
    fn store_answer(
        &mut self,
        who: &Identity,
        capability: &str,
        allowed: bool,
        covers: BTreeSet<String>,
        by: Manager,
    ) -> Status {
        let build = who.commit().map(|commit| {
            let known = self.builds.of_commit(&who.app_id, commit);
            known.cloned().unwrap_or_else(|| Build {
                commit: commit.to_owned(),
                maker: None,
            })
        });
        let choice = Choice {
            allowed,
            build,
            covers,
        };
        self.change_permission(&who.profile, &who.app_id, capability, choice, by)
    }

    /// Stores `choice`. Denying ends what the app holds of it.
    fn change_permission(
        &mut self,
        profile: &str,
        app_id: &str,
        capability: &str,
        choice: Choice,
        by: Manager,
    ) -> Status {
        let allowed = choice.allowed;
        if let Err(status) = self.may_change(profile, app_id, capability, by) {
            return status;
        }
        if let Err(status) = known_system(capability, self.systems.as_ref()) {
            eprintln!(
                "ruya-platform: {profile} {app_id} {capability} refused: {}",
                if status == Status::Failed {
                    "the systems file was not read"
                } else {
                    "not a system of the systems file"
                }
            );
            return status;
        }
        if allowed && choice.build.is_none() {
            eprintln!(
                "ruya-platform: {profile} {app_id} {capability} refused: the installed app is not known"
            );
            return Status::Failed;
        }
        // An allow of an instance of another build: the installed app's own choice stays. Whoever was
        // answered holds the access itself (`roms::grant`).
        if allowed && !self.builds.is_installed(app_id, &choice) {
            let stored = self.store.load(profile).unwrap_or_default();
            let stored = stored.get(app_id).and_then(|keys| keys.get(capability));
            if stored.is_some_and(|choice| self.builds.is_installed(app_id, choice)) {
                eprintln!(
                    "ruya-platform: {profile} {app_id} {capability}: an instance of another build was \
                     allowed it, the installed app's choice stays"
                );
                return Status::Ok;
            }
        }
        match self.store.set(profile, app_id, capability, choice) {
            Ok(()) => {}
            Err(WriteError::Io(err)) => {
                eprintln!("ruya-platform: permission of {profile} not written: {err}");
                return Status::Failed;
            }
            Err(limit) => {
                eprintln!("ruya-platform: {profile} {app_id} {capability} refused: {limit}");
                return Status::LimitReached;
            }
        }
        eprintln!("ruya-platform: {profile} {app_id} {capability} = {allowed}");
        if !allowed {
            self.withdraw(profile, app_id, capability);
        }
        Status::Ok
    }

    /// `Manage.ClearPermission`: the key is unset again, its family's default. When that is not
    /// "allow" (the ROM families ask), what the app holds of it ends, as with a deny.
    pub fn clear_permission(
        &mut self,
        profile: &str,
        app_id: &str,
        capability: &str,
        by: Manager,
    ) -> Status {
        let fam = match self.may_change(profile, app_id, capability, by) {
            Ok(fam) => fam,
            Err(status) => return status,
        };
        match self.store.clear(profile, app_id, capability) {
            Ok(true) => eprintln!("ruya-platform: {profile} {app_id} {capability} cleared"),
            Ok(false) => {}
            Err(err) => {
                eprintln!("ruya-platform: permission of {profile} not written: {err}");
                return Status::Failed;
            }
        }
        if State::of(None, fam.unset) != State::Allow {
            self.withdraw(profile, app_id, capability);
        }
        Status::Ok
    }

    /// The instance `id` was identified: its launch record binds (`Grants::bind`, the one way a
    /// record binds). True when that gave it a ROM (its connections are told, `Roms.HeldChanged`).
    fn bind_record(&mut self, id: &Identity) -> bool {
        match self.grants.bind(id) {
            Bound::Nothing => false,
            Bound::Record(rom) => {
                eprintln!(
                    "ruya-platform: {} {}: its launch record is bound (rom {})",
                    id.profile,
                    id.scope,
                    rom.as_deref().unwrap_or("none")
                );
                rom.is_some()
            }
            Bound::Dropped => {
                eprintln!(
                    "ruya-platform: {} {}: a launch record of another app than {} dropped",
                    id.profile, id.scope, id.app_id
                );
                false
            }
        }
    }

    /// `Manage.GrantLaunch` (the adapter checked the caller is root): the launch record of the
    /// instance `scope` of `app_id` in `profile`, with the ROM entry `rom_id` ("" for none;
    /// `grants.rs`). When a connection of that instance is identified already, the record binds
    /// at once: `Ok(true)` when that gave it a ROM, so its connections are to be told
    /// (`roms::grant_launch`). The same record as the scope's live one is `Ok(false)` and changes
    /// nothing (a re-grant after a restart, ADR-048 A15 amendment k.2). A scope that is not an
    /// instance scope of `app_id`, whose live record differs, or whose launch or instance has
    /// ended (a late grant, `Recorded::Ended`) is `InvalidArgument`.
    pub fn grant_launch(
        &mut self,
        profile: &str,
        app_id: &str,
        scope: &str,
        rom_id: &str,
    ) -> Result<bool, Status> {
        self.known_profile(profile)?;
        let app_id = arg(app_id, MAX_APP_ID)?;
        let scope = arg(scope, MAX_SCOPE)?;
        // "" is a launch without a ROM; any other id is checked as every argument is.
        let rom = match rom_id {
            "" => None,
            id => Some(arg(id, MAX_ROM_ID)?),
        };
        if !valid_app_id(app_id)
            || !is_instance_scope(app_id, scope)
            || rom.is_some_and(|rom| !valid_entry_id(rom))
        {
            return Err(Status::InvalidArgument);
        }
        let rom_name = rom.unwrap_or("none");
        match self.grants.launch(profile, app_id, scope, rom) {
            Recorded::New => {}
            Recorded::Same => {
                eprintln!(
                    "ruya-platform: {profile} {scope}: the same launch record of {app_id} again (rom {rom_name}), kept"
                );
                return Ok(false);
            }
            Recorded::Differs => {
                eprintln!("ruya-platform: {profile} {scope}: a launch record is there already");
                return Err(Status::InvalidArgument);
            }
            Recorded::Ended => {
                eprintln!(
                    "ruya-platform: {profile} {scope}: its launch has ended, no launch record of {app_id} (rom {rom_name})"
                );
                return Err(Status::InvalidArgument);
            }
        }
        eprintln!("ruya-platform: {profile} {scope}: launch record of {app_id} (rom {rom_name})");
        let known = self
            .names
            .values()
            .find(|id| id.profile == profile && id.scope == scope)
            .cloned();
        Ok(known.is_some_and(|id| self.bind_record(&id)))
    }

    /// `Manage.EndLaunch` (the adapter checked the caller is root): the launch of the instance
    /// `scope` of `profile` ended (its run unit or its scope has gone first, ADR-048 A15 amendment
    /// e): its launch record and the launch ROM end, nothing else (`Grants::launch_ended`; the
    /// registrations end with `NotifyLifecycle` "ended"). Idempotent. `Ok(true)` when what the
    /// instance holds shrank, so its connections are to be told (`roms::end_launch`). An unknown
    /// profile or a malformed scope is `InvalidArgument`, as for `GrantLaunch`.
    pub fn end_launch(&mut self, profile: &str, scope: &str) -> Result<bool, Status> {
        self.known_profile(profile)?;
        let scope = arg(scope, MAX_SCOPE)?;
        if !is_scope_form(scope) {
            return Err(Status::InvalidArgument);
        }
        let shrank = self.grants.launch_ended(profile, scope);
        eprintln!(
            "ruya-platform: {profile} {scope}: the launch ended{}",
            if shrank { ", its rom dropped" } else { "" }
        );
        Ok(shrank)
    }

    /// `NotifyLifecycle` "ended": the instance `scope` of `profile` has gone; everything it held
    /// ends (the capabilities' state, its "only this time" grants).
    pub fn instance_ended(&mut self, profile: &str, scope: &str) {
        self.registry.instance_ended(profile, scope);
        self.identified_at
            .remove(&(profile.to_owned(), scope.to_owned()));
        let dropped = self.grants.instance_ended(profile, scope);
        eprintln!("ruya-platform: {profile} {scope} ended, {dropped} grant(s) dropped");
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::capabilities::sample_systems;
    use crate::identity::fake::{FakeProcfs, FakeUsers, Process};
    use crate::lifecycle::{self, Lifecycle};
    use crate::manager::IMAGE_LAUNCH_COMMIT;
    use std::time::Duration;

    pub const APP: &str = "org.example.Racer";
    pub const OTHER: &str = "org.example.Chess";

    /// A caller of `app` instance `instance` as `ruya-<profile>` (uid 1000 + n of `pn`), through
    /// pidfd `fd` and pid `pid`.
    pub struct App {
        pub name: String,
        pub uid: u32,
        pub pid: u32,
        pub fd: i32,
    }

    impl App {
        pub fn caller(&self) -> Caller<'_> {
            Caller {
                name: &self.name,
                uid: Some(self.uid),
                pid: Some(self.pid),
                pidfd: Some(self.fd),
            }
        }
    }

    pub struct World {
        pub procfs: FakeProcfs,
        pub users: FakeUsers,
        next: u32,
        /// The app ids of its callers, installed as [`installed`] lists them.
        apps: Vec<String>,
    }

    impl World {
        pub fn new() -> World {
            let mut users = FakeUsers::default();
            for n in 1..=3 {
                users.0.insert(1000 + n, format!("ruya-p{n}"));
            }
            World {
                procfs: FakeProcfs::default(),
                users,
                next: 0,
                apps: vec![APP.to_owned(), OTHER.to_owned()],
            }
        }

        /// A sandboxed caller of `app` instance `instance` of profile `p<n>`, launched by the
        /// console from the image's installation: its `.flatpak-info` is
        /// `manager::image_launch_info` (a launch record is the door's to get, `grant_launch`).
        pub fn app(&mut self, n: u32, app: &str, instance: &str) -> App {
            self.app_with(n, app, instance, &[])
        }

        /// As [`World::app`], with `changes` to its `[Instance]` keys (a key set to `Some(value)`,
        /// removed with `None`; `manager::image_launch_info`).
        pub fn app_with(
            &mut self,
            n: u32,
            app: &str,
            instance: &str,
            changes: &[(&str, Option<&str>)],
        ) -> App {
            self.next += 1;
            self.apps.push(app.to_owned());
            let (uid, pid, fd) = (1000 + n, 5000 + self.next, 100 + self.next as i32);
            let scope = ruya_flatpak::scope::instance_scope(app, instance).expect("valid");
            let info = crate::manager::image_launch_info(app, instance, changes);
            self.procfs.pidfd(fd, &[pid as i32]);
            self.procfs.processes.insert(
                pid,
                Process {
                    owner: uid,
                    info: Ok(info.into_bytes()),
                    cgroup: Ok(format!(
                        "0::/user.slice/user-{uid}.slice/user@{uid}.service/app.slice/{scope}\n"
                    )
                    .into_bytes()),
                },
            );
            App {
                name: format!(":1.{}", self.next),
                uid,
                pid,
                fd,
            }
        }

        /// The door over this world in a new temporary folder, with Lifecycle registered,
        /// profiles p1 and p2, p1 active, and every app installed in the build its callers run.
        pub fn door(self) -> Fixture {
            let apps = installed(&self.apps);
            let mut f = self.door_before_profiles1();
            f.door.follow_apps(&f.door.held_choices(), apps);
            f.door.follow_profiles(known(&["p1", "p2"]), "p1", f.now);
            f
        }

        /// The door as it starts, before Profiles1 answered.
        pub fn door_before_profiles1(self) -> Fixture {
            let dir = tempfile::tempdir().expect("temp dir");
            let now = Instant::now();
            let mut registry = Registry::default();
            registry
                .register(
                    lifecycle::INTERFACE,
                    lifecycle::KEY,
                    Box::<Lifecycle>::default(),
                )
                .expect("registers");
            let store = Store::open(&dir.path().join("platform")).expect("opens");
            let door = Platform::new(Box::new(self.procfs), Box::new(self.users), store, registry)
                .with_systems(sample_systems());
            Fixture { door, dir, now }
        }
    }

    /// The installed apps `ids`, each in the build [`World::app`]'s callers run, one maker's.
    pub fn installed(ids: &[String]) -> Apps {
        ids.iter()
            .map(|id| (id.clone(), Some(build(IMAGE_LAUNCH_COMMIT, Some("image")))))
            .collect()
    }

    pub fn build(commit: &str, maker: Option<&str>) -> Build {
        Build {
            commit: commit.to_owned(),
            maker: maker.map(str::to_owned),
        }
    }

    impl Platform {
        /// The state of `key` that (profile, app)'s stored choice alone gives, whatever build it is
        /// for.
        pub fn state(&self, profile: &str, app_id: &str, key: &str) -> Result<State, Status> {
            let choices = self.app_choices(profile, app_id)?;
            Ok(state_of(key, choices.get(key).map(|c| c.allowed)))
        }
    }

    /// A door, the folder its files are in (removed when the fixture goes) and the time it was
    /// made.
    pub struct Fixture {
        pub door: Platform,
        pub dir: tempfile::TempDir,
        pub now: Instant,
    }

    impl Fixture {
        pub fn file(&self, profile: &str) -> std::path::PathBuf {
            self.dir
                .path()
                .join("platform")
                .join("profiles")
                .join(format!("{profile}.json"))
        }
    }

    /// A hooks-only capability (`Registry::register_hooks`): no one key admits `interface`, even
    /// for an app the door identifies, and `Registry::served()` serves its handler `H`.
    pub fn assert_hooks_only<H: crate::registry::Handler>(
        door: &mut Platform,
        caller: &Caller<'_>,
        interface: &str,
        now: Instant,
    ) {
        assert_eq!(door.registry_mut().key_of(interface), None);
        assert_eq!(
            door.admit(caller, interface, Gate::ActiveProfile, now)
                .err(),
            Some(Status::NotAllowed)
        );
        assert!(Registry::served()
            .expect("registers")
            .handler_mut::<H>(interface)
            .is_some());
    }

    /// Profiles1's directory of `ids`, with no admin and no temporary guest.
    pub fn known(ids: &[&str]) -> Directory {
        directory(ids, &[], &[])
    }

    /// `ids` with the admins and the temporary guests named (a guest is in `ids` too).
    pub fn directory(ids: &[&str], admins: &[&str], guests: &[&str]) -> Directory {
        Directory::of(
            ids.iter().filter(|id| !guests.contains(id)).map(|id| {
                (
                    *id,
                    if admins.contains(id) {
                        "admin"
                    } else {
                        "standard"
                    },
                )
            }),
            guests.iter().copied(),
        )
    }

    const L: &str = lifecycle::INTERFACE;
    const SHA1: &str = "0123456789abcdef0123456789abcdef01234567";
    const ROM_ID: &str = "00112233445566778899aabbccddeeff";

    fn rom_key() -> String {
        format!("rom.{SHA1}")
    }

    /// The door with one app of p1 (instance 7) admitted through Lifecycle: the fixture, the app
    /// and its identity.
    fn one_admitted() -> (Fixture, App, Identity) {
        let mut w = World::new();
        let a = w.app(1, APP, "7");
        let mut f = w.door();
        let id = f
            .door
            .admit(&a.caller(), L, Gate::ActiveProfile, f.now)
            .expect("admitted");
        (f, a, id)
    }

    /// The listing is the key table's families (ADR-048 A3), whatever the registry holds: the
    /// ROM families are listed before their interface exists (RUY-1154; before it, the
    /// registry's keys, RUY-1104).
    #[test]
    fn capabilities_are_the_tables_families_with_their_defaults() {
        let f = World::new().door();
        let s = |k: &str, d: &str, a: bool| (k.to_owned(), d.to_owned(), a);
        assert_eq!(
            f.door.list_capabilities(),
            [
                s("lifecycle", "allow", false),
                s("rom.<sha1>", "ask", false),
                s("roms.<system>", "ask", false),
                s("roms.all", "ask", false),
                s("roms.manage", "allow", true),
                s("saves.manage", "allow", false),
            ]
        );
    }

    #[test]
    fn unset_is_the_familys_default_and_never_a_silent_deny() {
        let (mut f, _a, id) = one_admitted();
        let door = &mut f.door;
        assert_eq!(door.state("p1", APP, "lifecycle"), Ok(State::Allow));
        assert_eq!(
            door.state("p1", APP, "roms.manage"),
            Ok(State::Allow),
            "the manager door's own key allows while unset (A12.1); its door admits listed apps only"
        );
        for key in [rom_key(), "roms.snes".into(), "roms.all".into()] {
            assert_eq!(door.state("p1", APP, &key), Ok(State::Ask), "{key}");
            assert_eq!(door.may_use(&id, &key), Ok(false), "asking is not having");
        }
        assert_eq!(
            door.set_permission("p1", APP, "roms.snes", true, Manager::Shell),
            Status::Ok
        );
        assert_eq!(door.may_use(&id, "roms.snes"), Ok(true));
        assert_eq!(
            door.set_permission("p1", APP, "roms.snes", false, Manager::Shell),
            Status::Ok
        );
        assert_eq!(door.state("p1", APP, "roms.snes"), Ok(State::Deny));
        assert_eq!(
            door.clear_permission("p1", APP, "roms.snes", Manager::Shell),
            Status::Ok
        );
        assert_eq!(
            door.state("p1", APP, "roms.snes"),
            Ok(State::Ask),
            "cleared: ask again"
        );
        assert_eq!(door.list_permissions("p1"), Ok(vec![]));
    }

    #[test]
    fn set_and_clear_take_every_family_and_refuse_what_is_none() {
        let mut f = World::new().door();
        let door = &mut f.door;
        door.follow_profiles(directory(&["p1", "p2"], &["p1"], &[]), "p1", f.now);
        for key in [
            rom_key(),
            "roms.snes".into(),
            "roms.all".into(),
            "roms.manage".into(),
        ] {
            assert_eq!(
                door.set_permission("p1", APP, &key, true, Manager::Shell),
                Status::Ok,
                "{key}"
            );
            assert_eq!(
                door.clear_permission("p1", APP, &key, Manager::Shell),
                Status::Ok,
                "{key}"
            );
        }
        for bad in ["bios.psx", "roms.", "roms.ALL", "rom.ABC", "captures", ""] {
            assert_eq!(
                door.set_permission("p1", APP, bad, true, Manager::Shell),
                Status::InvalidArgument,
                "{bad:?}"
            );
            assert_eq!(
                door.clear_permission("p1", APP, bad, Manager::Shell),
                Status::InvalidArgument,
                "{bad:?}"
            );
        }
        assert_eq!(
            door.clear_permission("p9", APP, "roms.all", Manager::Shell),
            Status::InvalidArgument
        );
        assert_eq!(
            door.clear_permission("p1", "Racer", "roms.all", Manager::Shell),
            Status::InvalidArgument
        );
        assert_eq!(
            door.clear_permission("p1", APP, "roms.all", Manager::Shell),
            Status::Ok,
            "nothing set is ok"
        );
    }

    #[test]
    fn a_roms_system_key_must_be_a_system_of_the_file() {
        let mut f = World::new().door();
        assert_eq!(
            f.door
                .set_permission("p1", APP, "roms.snes", true, Manager::Shell),
            Status::Ok
        );
        let before = std::fs::read(f.file("p1")).expect("a file");
        for unknown in ["roms.n64", "roms.nes2"] {
            assert_eq!(
                f.door
                    .set_permission("p1", APP, unknown, true, Manager::Shell),
                Status::InvalidArgument,
                "{unknown}"
            );
        }
        assert_eq!(
            std::fs::read(f.file("p1")).expect("a file"),
            before,
            "nothing written"
        );
        for key in ["roms.all", "roms.manage", "lifecycle"] {
            assert_eq!(
                f.door.set_permission("p1", APP, key, true, Manager::Root),
                Status::Ok,
                "{key} is no system"
            );
        }
        assert_eq!(
            f.door
                .clear_permission("p1", APP, "roms.n64", Manager::Shell),
            Status::Ok,
            "clearing a key of a system that is not there is fine"
        );
    }

    #[test]
    fn without_the_systems_file_every_roms_system_write_fails_closed() {
        let mut f = World::new().door();
        f.door.systems = None;
        for key in ["roms.snes", "roms.nes", "roms.n64"] {
            assert_eq!(
                f.door.set_permission("p1", APP, key, true, Manager::Shell),
                Status::Failed,
                "{key}"
            );
        }
        assert!(!f.file("p1").exists(), "nothing written");
        assert_eq!(
            f.door
                .set_permission("p1", APP, "roms.all", true, Manager::Shell),
            Status::Ok,
            "the other keys do not need the file"
        );
    }

    #[test]
    fn the_513th_key_of_an_app_is_limit_reached_but_an_existing_key_changes() {
        let mut f = World::new().door();
        let door = &mut f.door;
        assert_eq!(
            door.set_permission("p1", APP, "roms.snes", true, Manager::Shell),
            Status::Ok
        );
        // Up to the cap with keys the store takes (the systems check is on top of it).
        let yes = Choice {
            allowed: true,
            build: Some(build(IMAGE_LAUNCH_COMMIT, None)),
            covers: BTreeSet::new(),
        };
        for n in 0..crate::store::MAX_APP_KEYS - 1 {
            door.store
                .set("p1", APP, &format!("roms.k{n}"), yes.clone())
                .expect("writes");
        }
        assert_eq!(
            door.set_permission("p1", APP, "roms.all", true, Manager::Shell),
            Status::LimitReached
        );
        assert_eq!(
            door.set_permission("p1", APP, "roms.snes", false, Manager::Shell),
            Status::Ok,
            "a key that is set may change"
        );
        assert_eq!(
            door.set_permission("p1", "org.example.Chess", "roms.all", true, Manager::Shell),
            Status::Ok,
            "per app"
        );
    }

    #[test]
    fn the_257th_rom_key_is_limit_reached_not_not_allowed() {
        let mut f = World::new().door();
        let door = &mut f.door;
        for n in 0..crate::store::MAX_ROM_KEYS {
            let key = format!("rom.{n:040x}");
            assert_eq!(
                door.set_permission("p1", APP, &key, true, Manager::Shell),
                Status::Ok
            );
        }
        let next = format!("rom.{:040x}", crate::store::MAX_ROM_KEYS);
        assert_eq!(
            door.set_permission("p1", APP, &next, true, Manager::Shell),
            Status::LimitReached
        );
        assert_eq!(
            door.list_permissions("p1").expect("lists").len(),
            crate::store::MAX_ROM_KEYS,
            "nothing evicted"
        );
    }

    #[test]
    fn roms_manage_needs_an_admin_signed_in_from_the_shell() {
        let mut f = World::new().door();
        let (door, now) = (&mut f.door, f.now);
        door.follow_profiles(directory(&["p1", "p2"], &["p1"], &[]), "p2", now);
        let by = Manager::Shell;
        assert_eq!(
            door.set_permission("p2", APP, "roms.manage", true, by),
            Status::NotAllowed
        );
        assert_eq!(
            door.set_permission("p1", APP, "roms.manage", true, by),
            Status::NotAllowed,
            "for an admin's profile too: who is signed in counts"
        );
        assert_eq!(
            door.clear_permission("p2", APP, "roms.manage", by),
            Status::NotAllowed
        );
        assert_eq!(
            door.set_permission("p2", APP, "roms.all", true, Manager::Shell),
            Status::Ok,
            "other keys are the shell's rule"
        );
        assert_eq!(
            door.list_permissions("p2").expect("lists").len(),
            1,
            "the refused set wrote nothing"
        );
        assert_eq!(
            door.set_permission("p2", APP, "roms.manage", true, Manager::Root),
            Status::Ok,
            "root is an OS service, not a player"
        );
        door.follow_profiles(directory(&["p1", "p2"], &["p1"], &[]), "p1", now);
        assert_eq!(
            door.set_permission("p2", APP, "roms.manage", false, Manager::Shell),
            Status::Ok
        );
        assert_eq!(
            door.clear_permission("p2", APP, "roms.manage", Manager::Shell),
            Status::Ok
        );
        door.follow_profiles(directory(&["p1", "p2"], &["p1"], &[]), "", now);
        assert_eq!(
            door.set_permission("p1", APP, "roms.manage", true, Manager::Shell),
            Status::NotAllowed,
            "nobody signed in"
        );
        assert_eq!(Manager::of(Some(0)), Manager::Root);
        assert_eq!(Manager::of(Some(990)), Manager::Shell);
        assert_eq!(
            Manager::of(None),
            Manager::Shell,
            "unchecked dev mode is the stricter one"
        );
    }

    #[test]
    fn a_temporary_guest_persists_nothing() {
        let mut f = World::new().door();
        let guest_file = f.file("p11");
        let (door, now) = (&mut f.door, f.now);
        door.follow_profiles(directory(&["p1", "p11"], &["p1"], &["p11"]), "p1", now);
        for by in [Manager::Shell, Manager::Root] {
            assert_eq!(
                door.set_permission("p11", APP, "roms.all", true, by),
                Status::NotAllowed
            );
            assert_eq!(
                door.set_permission("p11", APP, "lifecycle", false, by),
                Status::NotAllowed
            );
            assert_eq!(
                door.clear_permission("p11", APP, "roms.all", by),
                Status::NotAllowed
            );
        }
        assert!(!guest_file.exists(), "nothing written for a guest");
        assert_eq!(door.list_permissions("p11"), Ok(vec![]));
        assert_eq!(
            door.grant_launch("p11", APP, &scope_of(APP, "3"), ROM_ID),
            Ok(false),
            "only this time is in memory"
        );
        assert!(!guest_file.exists(), "the launch record neither");
    }

    #[test]
    fn deny_and_clear_withdraw_the_key_and_its_instance_grants() {
        let (mut f, a, id) = one_admitted();
        let (door, now) = (&mut f.door, f.now);
        for key in ["roms.snes", "roms.all"] {
            assert!(door.grants_mut().grant_key(&id, key));
        }
        assert_eq!(
            door.may_use(&id, "roms.snes"),
            Ok(true),
            "asked, granted this time"
        );
        assert_eq!(
            door.set_permission("p1", APP, "roms.snes", false, Manager::Shell),
            Status::Ok
        );
        assert!(
            !door.grants().holds_key(&id, "roms.snes"),
            "a deny drops it at once"
        );
        assert!(
            door.grants().holds_key(&id, "roms.all"),
            "another key stays"
        );
        assert_eq!(
            door.clear_permission("p1", APP, "roms.all", Manager::Shell),
            Status::Ok
        );
        assert!(
            !door.grants().holds_key(&id, "roms.all"),
            "a clear to ask drops it too"
        );
        // A clear back to "allow" (lifecycle) withdraws nothing: the registration stays.
        assert_eq!(
            crate::lifecycle::register(door, &a.caller(), now),
            Status::Ok
        );
        assert_eq!(
            door.clear_permission("p1", APP, "lifecycle", Manager::Shell),
            Status::Ok
        );
        let l = door
            .registry_mut()
            .handler_mut::<Lifecycle>(L)
            .expect("lifecycle");
        assert_eq!(l.names("p1", &id.scope), std::slice::from_ref(&a.name));
    }

    #[test]
    fn a_pick_never_implies_a_library_grant() {
        let (mut f, _a, id) = one_admitted();
        let door = &mut f.door;
        assert!(door.grants_mut().grant_roms(&id, &[ROM_ID.to_owned()]));
        for key in ["roms.snes", "roms.all", &rom_key()] {
            assert_eq!(door.may_use(&id, key), Ok(false), "{key}");
        }
    }

    /// The scope of `app`'s instance `instance`.
    pub fn scope_of(app: &str, instance: &str) -> String {
        ruya_flatpak::scope::instance_scope(app, instance).expect("valid")
    }

    /// ADR-048 A15.4 (RUY-1455): the launch record is keyed by (profile, scope). It binds to its
    /// instance when that is identified after it, and to no other instance of the app: one known
    /// before, one identified after (a second run, a sub-sandbox, one started outside the
    /// console), the same scope in another profile.
    #[test]
    fn a_launch_record_binds_to_its_scope_only() {
        let mut w = World::new();
        let before = w.app(1, APP, "7");
        let launched = w.app(1, APP, "8");
        let after = w.app(1, APP, "9");
        let other_profile = w.app(2, APP, "8");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        let old = door
            .admit(&before.caller(), L, Gate::ActiveProfile, now)
            .expect("admitted");
        assert_eq!(
            door.grant_launch("p1", APP, &scope_of(APP, "8"), ROM_ID),
            Ok(false),
            "nothing of it identified yet: nobody to tell"
        );
        let later = door
            .admit(&after.caller(), L, Gate::ActiveProfile, now)
            .expect("admitted");
        let elsewhere = door
            .admit(&other_profile.caller(), L, Gate::AnyProfile, now)
            .expect("admitted");
        let new = door
            .admit(&launched.caller(), L, Gate::ActiveProfile, now)
            .expect("admitted");
        assert!(door.grants().holds_rom(&new, ROM_ID), "bound to its scope");
        for other in [&old, &later, &elsewhere] {
            assert!(!door.grants().holds_rom(other, ROM_ID), "{other:?}");
        }
        door.instance_ended("p1", &new.scope);
        assert!(
            !door.grants().holds_rom(&new, ROM_ID),
            "ended with its instance"
        );
        assert_eq!(door.grants().records_len(), 0);
    }

    /// The record came after the instance's first call: it binds at once, and the door says its
    /// connections are to be told (`Roms.HeldChanged`, `roms::grant_launch`).
    #[test]
    fn a_launch_record_after_the_first_call_binds_at_once() {
        let mut w = World::new();
        let a = w.app(1, APP, "8");
        let b = w.app(1, APP, "9");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        let id = door
            .admit(&a.caller(), L, Gate::ActiveProfile, now)
            .expect("admitted");
        assert!(!door.grants().holds_rom(&id, ROM_ID));
        assert_eq!(door.grant_launch("p1", APP, &id.scope, ROM_ID), Ok(true));
        assert!(door.grants().holds_rom(&id, ROM_ID));
        // A record without a ROM binds as well, but gives nothing to tell.
        let plain = door
            .admit(&b.caller(), L, Gate::ActiveProfile, now)
            .expect("admitted");
        assert_eq!(door.grant_launch("p1", APP, &plain.scope, ""), Ok(false));
        assert_eq!(door.grants().records_len(), 2);
    }

    /// ADR-048 A15 amendment k.2 (RUY-1640): the same record again, before or after it bound,
    /// answers ok and tells nobody (`Ok(false)`: no `HeldChanged`); a different one is refused
    /// and the live record stays.
    #[test]
    fn the_same_launch_record_again_is_ok_and_changes_nothing() {
        let mut w = World::new();
        let a = w.app(1, APP, "8");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        let scope = scope_of(APP, "8");
        assert_eq!(door.grant_launch("p1", APP, &scope, ROM_ID), Ok(false));
        assert_eq!(door.grant_launch("p1", APP, &scope, ROM_ID), Ok(false));
        let id = door
            .admit(&a.caller(), L, Gate::ActiveProfile, now)
            .expect("admitted");
        assert!(door.grants().holds_rom(&id, ROM_ID));
        assert_eq!(
            door.grant_launch("p1", APP, &scope, ROM_ID),
            Ok(false),
            "bound already: nothing to tell"
        );
        for differs in ["", "ffeeddccbbaa99887766554433221100"] {
            assert_eq!(
                door.grant_launch("p1", APP, &scope, differs),
                Err(Status::InvalidArgument),
                "{differs:?}"
            );
        }
        assert_eq!(door.grants().held_roms(&id), [ROM_ID]);
        assert_eq!(door.grants().records_len(), 1);
    }

    /// ADR-048 A24.1: the time of an instance's first call is kept once, goes with the instance and
    /// its profile, and is kept for at most [`MAX_IDENTIFIED`] instances (one more never waits).
    #[test]
    fn the_first_calls_time_is_kept_once_and_bounded() {
        let mut w = World::new();
        let (a, again) = (w.app(1, APP, "8"), w.app(1, APP, "8"));
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        let id = door
            .identify_caller(&a.caller(), Gate::ActiveProfile, now)
            .expect("identified");
        let later = now + Duration::from_secs(5);
        door.identify_caller(&again.caller(), Gate::ActiveProfile, later)
            .expect("identified");
        assert_eq!(
            door.launch_record_due(&id, later),
            Some(now + LAUNCH_RECORD_WAIT)
        );
        door.instance_ended("p1", &id.scope);
        assert!(door.identified_at.is_empty());
        door.first_identified(&id, now);
        door.follow_profiles(known(&["p2"]), "p2", now);
        assert!(door.identified_at.is_empty());
        for n in 0..=MAX_IDENTIFIED {
            let scope = scope_of(APP, &n.to_string());
            let id = Identity {
                scope,
                ..id.clone()
            };
            door.first_identified(&id, now);
            assert_eq!(
                door.launch_record_due(&id, now).is_some(),
                n < MAX_IDENTIFIED,
                "{n}"
            );
        }
    }

    /// ADR-048 A15 amendment k.4 (RUY-1640): an unbound record has no wait limit. The instance
    /// that calls for the first time ten minutes after its record came still binds it.
    #[test]
    fn an_unbound_launch_record_waits_without_a_limit() {
        let mut w = World::new();
        let a = w.app(1, APP, "8");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        assert_eq!(
            door.grant_launch("p1", APP, &scope_of(APP, "8"), ROM_ID),
            Ok(false)
        );
        let late = now + Duration::from_secs(10 * 60);
        let id = door
            .admit(&a.caller(), L, Gate::ActiveProfile, late)
            .expect("admitted");
        assert!(
            door.grants().holds_rom(&id, ROM_ID),
            "bound after 10 x 60 s"
        );
        assert_eq!(door.grants().records_len(), 1);
    }

    /// RUY-1640 (lead review): a `GrantLaunch` that lands after the `EndLaunch` sent behind it
    /// (its sender gave up waiting; each call runs in its own task here) is refused and holds
    /// nothing, even when a joined process keeps the scope and calls.
    #[test]
    fn a_grant_that_lands_after_its_launch_end_is_refused() {
        let mut w = World::new();
        let a = w.app(1, APP, "8");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        let scope = scope_of(APP, "8");
        assert_eq!(door.end_launch("p1", &scope), Ok(false));
        assert_eq!(
            door.grant_launch("p1", APP, &scope, ROM_ID),
            Err(Status::InvalidArgument)
        );
        let id = door
            .admit(&a.caller(), L, Gate::ActiveProfile, now)
            .expect("admitted");
        assert!(!door.grants().holds_rom(&id, ROM_ID));
        assert_eq!(door.grants().records_len(), 0);
    }

    #[test]
    fn a_launch_record_is_checked_and_never_replaced() {
        let mut f = World::new().door();
        let door = &mut f.door;
        let scope = scope_of(APP, "8");
        let upper = "00112233445566778899AABBCCDDEEFF";
        for (p, app, s, rom) in [
            ("p9", APP, scope.as_str(), ROM_ID),
            ("p1", "Racer", scope.as_str(), ROM_ID),
            ("p1", APP, scope.as_str(), SHA1),
            ("p1", APP, scope.as_str(), upper),
            // Another app's scope, a sub-sandbox's scope name that is no instance's, no scope.
            ("p1", APP, &scope_of(OTHER, "8"), ROM_ID),
            ("p1", APP, "app-flatpak-org.example.Racer-8x.scope", ROM_ID),
            ("p1", APP, "", ROM_ID),
        ] {
            assert_eq!(
                door.grant_launch(p, app, s, rom),
                Err(Status::InvalidArgument),
                "{p} {app} {s} {rom}"
            );
        }
        assert_eq!(door.grants().records_len(), 0);
        assert_eq!(door.grant_launch("p1", APP, &scope, ROM_ID), Ok(false));
        assert_eq!(
            door.grant_launch("p1", APP, &scope, SHA1[..32].as_ref()),
            Err(Status::InvalidArgument),
            "a different record for a live scope is refused: no swap of the ROM"
        );
    }

    /// RUY-1630: EndLaunch's arguments are checked as GrantLaunch's (an unknown profile, a
    /// malformed scope); a refused one ends nothing. A well-formed scope without a record is ok.
    #[test]
    fn a_launch_end_is_checked_and_idempotent() {
        let mut f = World::new().door();
        let door = &mut f.door;
        let scope = scope_of(APP, "8");
        assert_eq!(door.grant_launch("p1", APP, &scope, ROM_ID), Ok(false));
        let long = format!("app-flatpak-{}.scope", "x".repeat(300));
        for (p, s) in [
            ("p9", scope.as_str()),
            ("", scope.as_str()),
            ("../p1", scope.as_str()),
            ("p1", ""),
            ("p1", "ruya-app-ruya-p1-org.example.Racer.service"),
            ("p1", "app-flatpak-x\n.scope"),
            ("p1", long.as_str()),
        ] {
            assert_eq!(
                door.end_launch(p, s),
                Err(Status::InvalidArgument),
                "{p} {s}"
            );
        }
        assert_eq!(door.grants().records_len(), 1, "nothing ended");
        assert_eq!(door.end_launch("p1", &scope_of(APP, "9")), Ok(false));
        assert_eq!(
            door.grants().records_len(),
            1,
            "another scope's record lives"
        );
        assert_eq!(
            door.end_launch("p1", &scope),
            Ok(false),
            "unbound: no ROM held"
        );
        assert_eq!(door.grants().records_len(), 0);
        assert_eq!(door.end_launch("p1", &scope), Ok(false), "twice");
    }

    #[test]
    fn grants_go_with_their_profile() {
        let mut w = World::new();
        let a2 = w.app(2, APP, "7");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        let id = door
            .admit(&a2.caller(), L, Gate::AnyProfile, now)
            .expect("admitted");
        assert!(door.grants_mut().grant_roms(&id, &[ROM_ID.to_owned()]));
        door.follow_profiles(known(&["p1"]), "p1", now);
        assert!(!door.grants().holds_rom(&id, ROM_ID));
    }

    #[test]
    fn a_permitted_app_is_admitted_as_itself() {
        let mut w = World::new();
        let a = w.app(1, APP, "7");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        let id = door
            .admit(&a.caller(), L, Gate::ActiveProfile, now)
            .expect("admitted");
        assert_eq!(
            (
                id.app_id.as_str(),
                id.profile.as_str(),
                id.instance_id.as_str()
            ),
            (APP, "p1", "7")
        );
    }

    #[test]
    fn permission_off_is_not_allowed() {
        let mut w = World::new();
        let a = w.app(1, APP, "7");
        let b = w.app(1, OTHER, "8");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        assert_eq!(
            door.set_permission("p1", APP, "lifecycle", false, Manager::Shell),
            Status::Ok
        );
        assert_eq!(
            door.admit(&a.caller(), L, Gate::ActiveProfile, now),
            Err(Status::NotAllowed)
        );
        assert!(
            door.admit(&b.caller(), L, Gate::ActiveProfile, now).is_ok(),
            "only that app"
        );
        assert_eq!(
            door.set_permission("p1", APP, "lifecycle", true, Manager::Shell),
            Status::Ok
        );
        assert!(door.admit(&a.caller(), L, Gate::ActiveProfile, now).is_ok());
    }

    #[test]
    fn a_choice_belongs_to_its_profile() {
        let mut w = World::new();
        let a2 = w.app(2, APP, "7");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        door.follow_profiles(known(&["p1", "p2"]), "p2", now);
        assert_eq!(
            door.set_permission("p1", APP, "lifecycle", false, Manager::Shell),
            Status::Ok
        );
        assert!(
            door.admit(&a2.caller(), L, Gate::ActiveProfile, now)
                .is_ok(),
            "p1's choice is not p2's"
        );
    }

    #[test]
    fn the_active_profile_is_the_last_answer() {
        let w = World::new();
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        assert_eq!(door.active(), "p1", "the fixture's first answer");
        door.follow_profiles(known(&["p1", "p2"]), "p2", now);
        assert_eq!(door.active(), "p2");
        door.follow_profiles(known(&["p1", "p2"]), "", now);
        assert_eq!(door.active(), "", "a lock is nobody again");
    }

    #[test]
    fn an_unregistered_interface_admits_nobody() {
        let mut w = World::new();
        let a = w.app(1, APP, "7");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        assert_eq!(
            door.admit(
                &a.caller(),
                "org.ruyaos.Platform1.Captures",
                Gate::ActiveProfile,
                now
            ),
            Err(Status::NotAllowed)
        );
    }

    #[test]
    fn an_app_of_an_inactive_profile_is_refused_where_the_gate_says_so() {
        let mut w = World::new();
        let a2 = w.app(2, APP, "7");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        assert_eq!(
            door.admit(&a2.caller(), L, Gate::ActiveProfile, now),
            Err(Status::NotAllowed)
        );
        assert!(
            door.admit(&a2.caller(), L, Gate::AnyProfile, now).is_ok(),
            "an answer to the OS"
        );
        // Nobody signed in (locked): no profile is active.
        door.follow_profiles(known(&["p1", "p2"]), "", now);
        assert_eq!(
            door.admit(&a2.caller(), L, Gate::ActiveProfile, now),
            Err(Status::NotAllowed)
        );
        door.follow_profiles(known(&["p1", "p2"]), "p2", now);
        assert!(
            door.admit(&a2.caller(), L, Gate::ActiveProfile, now)
                .is_ok(),
            "signed in again"
        );
    }

    #[test]
    fn nobody_is_an_app_before_profiles1_answered() {
        let mut w = World::new();
        let a = w.app(1, APP, "7");
        let mut f = w.door_before_profiles1();
        let (door, now) = (&mut f.door, f.now);
        assert_eq!(
            door.admit(&a.caller(), L, Gate::AnyProfile, now),
            Err(Status::NotAnApp)
        );
        assert_eq!(
            door.set_permission("p1", APP, "lifecycle", false, Manager::Shell),
            Status::InvalidArgument
        );
    }

    #[test]
    fn a_deleted_profile_loses_its_apps_and_its_file() {
        let mut w = World::new();
        let a2 = w.app(2, APP, "7");
        let mut f = w.door();
        let file = f.file("p2");
        let (door, now) = (&mut f.door, f.now);
        assert_eq!(
            door.set_permission("p2", APP, "lifecycle", true, Manager::Shell),
            Status::Ok
        );
        assert!(
            door.admit(&a2.caller(), L, Gate::AnyProfile, now).is_ok(),
            "cached now"
        );
        assert!(file.exists());
        assert_eq!(door.follow_profiles(known(&["p1"]), "p1", now), ["p2"]);
        assert!(!file.exists(), "the file went with the profile");
        assert_eq!(
            door.admit(
                &a2.caller(),
                L,
                Gate::AnyProfile,
                now + Duration::from_secs(60)
            ),
            Err(Status::NotAnApp),
            "the cached identity went too"
        );
        assert_eq!(door.list_permissions("p2"), Err(Status::InvalidArgument));
    }

    #[test]
    fn a_flood_is_cut_per_connection_before_any_read() {
        let mut w = World::new();
        let a = w.app(1, APP, "7");
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        // Not an app at all: refused by the bucket from the 11th call on, with no read.
        let stranger = Caller {
            name: ":1.999",
            uid: Some(1001),
            pid: Some(1),
            pidfd: Some(1),
        };
        for _ in 0..CALLER_RATE.capacity {
            assert_eq!(
                door.admit(&stranger, L, Gate::ActiveProfile, now),
                Err(Status::NotAnApp)
            );
        }
        assert_eq!(
            door.admit(&stranger, L, Gate::ActiveProfile, now),
            Err(Status::RateLimited)
        );
        for _ in 0..CALLER_RATE.capacity {
            assert!(door.admit(&a.caller(), L, Gate::ActiveProfile, now).is_ok());
        }
        assert_eq!(
            door.admit(&a.caller(), L, Gate::ActiveProfile, now),
            Err(Status::RateLimited)
        );
        assert!(
            door.admit(
                &a.caller(),
                L,
                Gate::ActiveProfile,
                now + CALLER_RATE.refill
            )
            .is_ok(),
            "refilled"
        );
    }

    #[test]
    fn an_instance_has_one_bucket_whatever_its_connections() {
        let mut w = World::new();
        let conns: Vec<App> = (0..CALLER_RATE.capacity + 1)
            .map(|_| w.app(1, APP, "7"))
            .collect();
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        for c in &conns[..CALLER_RATE.capacity as usize] {
            assert!(door.admit(&c.caller(), L, Gate::ActiveProfile, now).is_ok());
        }
        assert_eq!(
            door.admit(
                &conns[CALLER_RATE.capacity as usize].caller(),
                L,
                Gate::ActiveProfile,
                now
            ),
            Err(Status::RateLimited),
            "a new connection of the same instance shares its bucket"
        );
    }

    #[test]
    fn the_identity_is_kept_per_connection_until_it_leaves() {
        let mut w = World::new();
        let a = w.app(1, APP, "7");
        // The pidfd names the process for the recipe's three looks (the door's, the helper's, the
        // door's re-check), then the process is gone.
        w.procfs
            .pidfd(a.fd, &[a.pid as i32, a.pid as i32, a.pid as i32, -1]);
        let mut f = w.door();
        let (door, now) = (&mut f.door, f.now);
        door.admit(&a.caller(), L, Gate::ActiveProfile, now)
            .expect("admitted");
        // The connection is the same peer: its identity is not read again.
        door.admit(&a.caller(), L, Gate::ActiveProfile, now)
            .expect("still itself");
        // When the name leaves the bus it is forgotten; the recipe runs again and sees the end.
        door.name_gone(&a.name, now);
        assert_eq!(
            door.admit(&a.caller(), L, Gate::ActiveProfile, now),
            Err(Status::NotAnApp)
        );
    }

    #[test]
    fn manage_arguments_are_checked() {
        let mut f = World::new().door();
        let door = &mut f.door;
        for (p, app, cap) in [
            ("p9", APP, "lifecycle"),
            ("../p1", APP, "lifecycle"),
            ("p1\n", APP, "lifecycle"),
            ("p1", "Racer", "lifecycle"),
            ("p1", "org.example.Racer\u{0}", "lifecycle"),
            ("p1", &"a.b.".repeat(100), "lifecycle"),
            ("p1", APP, "captures"),
            ("p1", APP, ""),
            ("p1", APP, &"x".repeat(1000)),
        ] {
            assert_eq!(
                door.set_permission(p, app, cap, false, Manager::Shell),
                Status::InvalidArgument,
                "{p:?} {app:?} {cap:?}"
            );
        }
        assert_eq!(door.list_permissions("p1"), Ok(vec![]));
        assert_eq!(
            door.set_permission("p1", APP, "lifecycle", false, Manager::Shell),
            Status::Ok
        );
        assert_eq!(
            door.list_permissions("p1"),
            Ok(vec![(APP.to_owned(), "lifecycle".to_owned(), false)])
        );
        assert_eq!(
            door.list_permissions(&"p".repeat(10_000)),
            Err(Status::InvalidArgument)
        );
    }

    #[test]
    fn a_corrupt_permission_file_fails_closed() {
        let mut w = World::new();
        let a = w.app(1, APP, "7");
        let mut f = w.door();
        let file = f.file("p1");
        let (door, now) = (&mut f.door, f.now);
        assert_eq!(
            door.set_permission("p1", OTHER, "lifecycle", true, Manager::Shell),
            Status::Ok
        );
        std::fs::write(&file, "{").expect("write");
        assert_eq!(
            door.admit(&a.caller(), L, Gate::ActiveProfile, now),
            Err(Status::Failed)
        );
        assert_eq!(
            door.set_permission("p1", APP, "lifecycle", true, Manager::Shell),
            Status::Failed
        );
        assert_eq!(door.list_permissions("p1"), Err(Status::Failed));
        assert_eq!(
            std::fs::read_to_string(&file).expect("read"),
            "{",
            "never overwritten"
        );
    }

    #[test]
    fn only_root_sends_lifecycle_events() {
        // Manage itself is root and the shell: `ruya_users::root_or_shell`, tested there.
        assert!(may_notify(0));
        assert!(!may_notify(990), "the shell may not send lifecycle events");
    }
}
