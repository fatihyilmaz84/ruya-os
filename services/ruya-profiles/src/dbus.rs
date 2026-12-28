//! org.ruyaos.Profiles1 on D-Bus. Thin adapter: all rules live in `service.rs`.

use std::collections::{BTreeMap, HashMap};
use std::time::{Duration, Instant};

use zbus::object_server::SignalEmitter;
use zbus::{interface, OwnedVariant, Variant};

use crate::accounts::Accounts;
use crate::service::{
    create_guest_changed, delete_line, lock_line, switch_line, update_line, verify_line, Fields,
    ProfileService,
};

/// Chosen at runtime: real Unix users on the system bus, none in `--session` dev mode.
pub type DynAccounts = Box<dyn Accounts + Send + Sync>;

pub const BUS_NAME: &str = "org.ruyaos.Profiles1";
pub const OBJECT_PATH: &str = "/org/ruyaos/Profiles1";

/// Whole seconds for the wire, rounded up so the shell never shows "retry in 0 s" while the
/// profile is still locked.
fn retry_secs(retry_after: Duration) -> u32 {
    let secs = retry_after.as_secs() + u64::from(retry_after.subsec_nanos() > 0);
    secs.min(u64::from(u32::MAX)) as u32
}

/// An `a{sv}` record of a reply, its keys in alphabetical order.
pub type Record = BTreeMap<String, OwnedVariant>;

fn record<const N: usize>(entries: [(&str, Variant<'_>); N]) -> Record {
    entries
        .into_iter()
        .filter_map(|(k, v)| Some((k.to_owned(), OwnedVariant::try_from(v).ok()?)))
        .collect()
}

/// An `a{sv}` argument as the core reads it.
fn fields(argument: &HashMap<String, OwnedVariant>) -> Fields {
    let text = |v: &OwnedVariant| v.downcast_ref::<&str>().ok().map(str::to_owned);
    argument.iter().map(|(k, v)| (k.clone(), text(v))).collect()
}

pub struct ProfilesIface {
    svc: ProfileService<DynAccounts>,
}

impl ProfilesIface {
    pub fn new(svc: ProfileService<DynAccounts>) -> Self {
        ProfilesIface { svc }
    }

    /// ListProfiles' records.
    pub fn profile_records(&self) -> Vec<Record> {
        let own = |p: &crate::Profile| {
            record([
                ("id", p.id.as_str().into()),
                ("name", p.name.as_str().into()),
                ("player_name", p.player_name.as_str().into()),
                ("avatar", self.svc.avatar_of(p).into()),
                ("color", self.svc.color_of(p).into()),
                ("role", p.role.as_str().into()),
                ("has_pin", p.has_pin().into()),
            ])
        };
        self.svc.profiles().iter().map(own).collect()
    }

    /// ListLooks' records: what a service that must not know the console's names or who has a PIN
    /// reads.
    pub fn look_records(&self) -> Vec<Record> {
        let look =
            |id: &str, role: crate::Role, guest: bool, [player_name, avatar, color]: [&str; 3]| {
                record([
                    ("id", id.into()),
                    ("role", role.as_str().into()),
                    ("guest", guest.into()),
                    ("player_name", player_name.into()),
                    ("avatar", avatar.into()),
                    ("color", color.into()),
                ])
            };
        let kept = self.svc.profiles().iter().map(|p| {
            let shown = [
                p.player_name.as_str(),
                self.svc.avatar_of(p),
                self.svc.color_of(p),
            ];
            look(&p.id, p.role, false, shown)
        });
        let guests = self.svc.guests();
        let guests = guests
            .iter()
            .map(|g| look(&g.id, crate::Role::Guest, true, [""; 3]));
        kept.chain(guests).collect()
    }

    fn guest_ids(&self) -> Vec<String> {
        self.svc.guests().iter().map(|g| g.id.clone()).collect()
    }
}

#[interface(name = "org.ruyaos.Profiles1")]
impl ProfilesIface {
    fn list_profiles(&self) -> Vec<Record> {
        self.profile_records()
    }

    fn list_looks(&self) -> Vec<Record> {
        self.look_records()
    }

    async fn switch_to(
        &mut self,
        id: &str,
        pin: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> (String, u32, u32) {
        let before = self.svc.active().map(str::to_owned);
        let guests = self.guest_ids();
        let outcome = self.svc.switch_to(id, pin, Instant::now());
        eprintln!("{}", switch_line(id, &outcome));
        if self.svc.active().map(str::to_owned) != before {
            let _ = self.active_profile_changed(&emitter).await;
        }
        if self.guest_ids() != guests {
            let _ = Self::profiles_changed(&emitter).await; // the session's guests were wiped
        }
        (
            outcome.status.as_str().to_owned(),
            outcome.attempts_left,
            retry_secs(outcome.retry_after),
        )
    }

    async fn verify_pin(&mut self, id: &str, pin: &str) -> (String, u32, u32) {
        let outcome = self.svc.verify_pin(id, pin, Instant::now());
        eprintln!("{}", verify_line(id, &outcome));
        (
            outcome.status.as_str().to_owned(),
            outcome.attempts_left,
            retry_secs(outcome.retry_after),
        )
    }

    async fn lock(&mut self, #[zbus(signal_emitter)] emitter: SignalEmitter<'_>) {
        eprintln!("{}", lock_line());
        let was_active = self.svc.active().is_some();
        let guests = self.guest_ids();
        self.svc.lock();
        if was_active {
            let _ = self.active_profile_changed(&emitter).await;
        }
        if self.guest_ids() != guests {
            let _ = Self::profiles_changed(&emitter).await;
        }
    }

    async fn create_guest(
        &mut self,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> (String, String, u32) {
        let before = self.guest_ids();
        let outcome = self.svc.create_guest();
        // Also when useradd and its cleanup both failed: the half-made guest stays listed.
        if create_guest_changed(outcome.status, &before, &self.guest_ids()) {
            let _ = Self::profiles_changed(&emitter).await;
        }
        (
            outcome.status.as_str().to_owned(),
            outcome.id,
            outcome.number,
        )
    }

    async fn remove_guest(
        &mut self,
        id: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let status = self.svc.remove_guest(id);
        if status == crate::Status::Ok {
            let _ = Self::profiles_changed(&emitter).await;
        }
        status.as_str().to_owned()
    }

    fn list_guests(&self) -> Vec<(String, String, u32)> {
        self.svc
            .guests()
            .iter()
            .map(|g| (g.id.clone(), g.avatar.clone(), g.number))
            .collect()
    }

    async fn create_profile(
        &mut self,
        admin_id: &str,
        admin_pin: &str,
        profile: HashMap<String, OwnedVariant>,
        pin: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> (String, String, u32, u32) {
        let (outcome, id) =
            self.svc
                .create_profile(admin_id, admin_pin, &fields(&profile), pin, Instant::now());
        if id.is_some() {
            let _ = Self::profiles_changed(&emitter).await;
        }
        (
            outcome.status.as_str().to_owned(),
            id.unwrap_or_default(),
            outcome.attempts_left,
            retry_secs(outcome.retry_after),
        )
    }

    async fn set_pin(
        &mut self,
        id: &str,
        old_pin: &str,
        new_pin: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> (String, u32, u32) {
        let outcome = self.svc.set_pin(id, old_pin, new_pin, Instant::now());
        if outcome.status == crate::Status::Ok {
            let _ = Self::profiles_changed(&emitter).await; // has_pin may have changed
        }
        (
            outcome.status.as_str().to_owned(),
            outcome.attempts_left,
            retry_secs(outcome.retry_after),
        )
    }

    async fn update_profile(
        &mut self,
        id: &str,
        changes: HashMap<String, OwnedVariant>,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let status = self.svc.update_profile(id, &fields(&changes));
        eprintln!("{}", update_line(id, status));
        if status == crate::Status::Ok {
            let _ = Self::profiles_changed(&emitter).await;
        }
        status.as_str().to_owned()
    }

    async fn delete_profile(
        &mut self,
        admin_id: &str,
        admin_pin: &str,
        id: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> (String, u32, u32) {
        let outcome = self
            .svc
            .delete_profile(admin_id, admin_pin, id, Instant::now());
        eprintln!("{}", delete_line(id, &outcome));
        if outcome.status == crate::Status::Ok {
            let _ = Self::profiles_changed(&emitter).await;
        }
        (
            outcome.status.as_str().to_owned(),
            outcome.attempts_left,
            retry_secs(outcome.retry_after),
        )
    }

    async fn verify_admin(&mut self, admin_id: &str, admin_pin: &str) -> (String, u32, u32) {
        let outcome = self.svc.verify_admin(admin_id, admin_pin, Instant::now());
        (
            outcome.status.as_str().to_owned(),
            outcome.attempts_left,
            retry_secs(outcome.retry_after),
        )
    }

    #[zbus(property)]
    fn active_profile(&self) -> String {
        self.svc.active().unwrap_or_default().to_owned()
    }

    #[zbus(signal)]
    async fn profiles_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;
}
