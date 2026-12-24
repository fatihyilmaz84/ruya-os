//! What ruya-platform reads of ruya-library, by the three methods of it that it may call and the one
//! signal it may receive (image/security-baseline.json `method_callers` and `signal_followers`):
//! - the installed apps: `InstalledApps` and `InstalledAppsChanged` (ADR-064 point 3);
//! - which apps play an item: `PlayWithCandidates`, for the manager door's HasApp, DefaultApp and
//!   ChooseDefaultApp (ADR-048 A17.3, A31). Library1 alone decides it. Of its answer the door keeps
//!   what those members tell ([`PlayApps`]): an app id, a kind or a port's title is never taken in.
//! - what apps are called: `AppNames`, for the saves door's list (docs/specs/08-saves.md section 4.2).

use std::collections::HashMap;
use std::future::Future;
use std::sync::Arc;
use std::time::Duration;

use futures_lite::StreamExt;
use ruya_flatpak::maker::{installed_apps, InstalledRow};
use zbus::zvariant::{DynamicType, OwnedValue};
use zbus::{Connection, MatchRule, Message, MessageStream};

use crate::builds::AppList;
use crate::dbus::Shared;
use crate::saves_manage::AppNames;

pub const LIBRARY_NAME: &str = "org.ruyaos.Library1";
pub const LIBRARY_PATH: &str = "/org/ruyaos/Library1";
/// While Library1 has no complete list it is asked again this often.
const RETRY: Duration = Duration::from_secs(5);

/// Calls Library1's `member`: a plain method call, no proxy (a proxy's property cache could ask
/// `GetAll`, which the allow-list does not hold).
async fn call(
    connection: &Connection,
    member: &str,
    body: &(impl serde::Serialize + DynamicType),
) -> zbus::Result<Message> {
    connection
        .call_method(
            Some(LIBRARY_NAME),
            LIBRARY_PATH,
            Some(LIBRARY_NAME),
            member,
            body,
        )
        .await
}

/// The installed apps as Library1 answers them now.
pub fn app_list(connection: Connection) -> AppList {
    AppList::new(move || {
        let connection = connection.clone();
        async move {
            let reply = call(&connection, "InstalledApps", &()).await.ok()?;
            let (status, rows): (String, Vec<InstalledRow>) = reply.body().deserialize().ok()?;
            installed_apps(&status, rows)
        }
    })
}

/// A Candidate record of `PlayWithCandidates` (Library1.xml).
pub type Candidate = HashMap<String, OwnedValue>;

/// Which apps play an item, as far as the manager door tells it (ADR-048 A17.4, A31.4).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PlayApps {
    /// An installed app plays the item.
    pub installed: bool,
    /// The default of the item's system, when it has one.
    pub default: Option<DefaultApp>,
}

/// The default app of a system.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DefaultApp {
    /// Its title in the library.
    pub name: String,
    /// A player chose it, for the profile or for all; else it is the system's only app.
    pub chosen: bool,
}

/// Why Library1 told nothing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LibraryRefusal {
    /// `invalid`: no item, or a system the console does not know.
    Invalid,
    /// `unknown`: a game the library does not list.
    Unknown,
    /// Anything else: `failed`, a status its header lacks, a reply of another shape, no reply.
    Failed,
}

/// Library1's `PlayWithCandidates(profile, item)`, as a trait so that the pure tests and the
/// developer mock answer it too. `item` is `rom:<entry id>` or `system:<id>`.
pub trait PlayWith: Send + Sync {
    fn play_apps(
        &self,
        profile: &str,
        item: &str,
    ) -> impl Future<Output = Result<PlayApps, LibraryRefusal>> + Send;
}

/// What a `PlayWithCandidates` answer tells. A record that does not say whether it is the default,
/// or a default without its title or origin, is not Library1's: `Failed`, never a guess.
pub fn play_apps_of(status: &str, records: &[Candidate]) -> Result<PlayApps, LibraryRefusal> {
    match status {
        "ok" => {}
        "invalid" => return Err(LibraryRefusal::Invalid),
        "unknown" => return Err(LibraryRefusal::Unknown),
        _ => return Err(LibraryRefusal::Failed),
    }
    let mut apps = PlayApps {
        installed: !records.is_empty(),
        default: None,
    };
    for record in records {
        let flag = record
            .get("default")
            .and_then(|v| bool::try_from(&**v).ok())
            .ok_or(LibraryRefusal::Failed)?;
        if !flag {
            continue;
        }
        let text = |key: &str| {
            let value = record.get(key).and_then(|v| <&str>::try_from(&**v).ok());
            value.ok_or(LibraryRefusal::Failed)
        };
        let chosen = match text("origin")? {
            "system_all" | "system" => true,
            "only" => false,
            _ => return Err(LibraryRefusal::Failed),
        };
        apps.default = Some(DefaultApp {
            name: text("name")?.to_owned(),
            chosen,
        });
    }
    Ok(apps)
}

/// Library1 on the bus.
pub struct LibraryClient {
    connection: Connection,
}

impl LibraryClient {
    pub fn new(connection: Connection) -> LibraryClient {
        LibraryClient { connection }
    }
}

impl PlayWith for LibraryClient {
    async fn play_apps(&self, profile: &str, item: &str) -> Result<PlayApps, LibraryRefusal> {
        const MEMBER: &str = "PlayWithCandidates";
        let failed = |err: zbus::Error| {
            eprintln!("ruya-platform: Library1.{MEMBER} {item}: {err}");
            LibraryRefusal::Failed
        };
        let reply = call(&self.connection, MEMBER, &(profile, item))
            .await
            .map_err(failed)?;
        let (status, records): (String, Vec<Candidate>) =
            reply.body().deserialize().map_err(failed)?;
        play_apps_of(&status, &records)
            .inspect_err(|_| eprintln!("ruya-platform: Library1.{MEMBER} {item}: {status}"))
    }
}

impl AppNames for LibraryClient {
    async fn app_names(&self, apps: &[String]) -> Option<HashMap<String, String>> {
        const MEMBER: &str = "AppNames";
        let failed = |err: zbus::Error| eprintln!("ruya-platform: Library1.{MEMBER}: {err}");
        let reply = call(&self.connection, MEMBER, &(apps,)).await;
        let reply = reply.map_err(failed).ok()?;
        let (status, names) = reply.body().deserialize().map_err(failed).ok()?;
        app_names_of(status, names)
    }
}

/// The names of an `AppNames` answer; `None` unless it is `ok`.
fn app_names_of(status: String, names: HashMap<String, String>) -> Option<HashMap<String, String>> {
    if status != "ok" {
        eprintln!("ruya-platform: Library1.AppNames: {status}");
        return None;
    }
    Some(names)
}

/// What says that the installed apps may have changed: InstalledAppsChanged, and Library1's name
/// changing its owner.
async fn changes(
    connection: &Connection,
) -> zbus::Result<impl futures_lite::Stream<Item = zbus::Result<Message>> + Unpin> {
    let changed = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(LIBRARY_NAME)?
        .path(LIBRARY_PATH)?
        .interface(LIBRARY_NAME)?
        .member("InstalledAppsChanged")?
        .build();
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")?
        .member("NameOwnerChanged")?
        .arg(0, LIBRARY_NAME)?
        .build();
    let changed = MessageStream::for_match_rule(changed, connection, None).await?;
    let owner = MessageStream::for_match_rule(owner, connection, None).await?;
    Ok(changed.or(owner))
}

/// Keeps the stored choices in line with the installed apps for as long as the bus is up: at start,
/// on each change and when Library1's name comes back, `AppList::read`.
pub async fn follow_library(connection: Connection, core: Shared, apps: Arc<AppList>) {
    let read = || async {
        let whole = apps.read(&core).await;
        whole
            .then_some(())
            .ok_or_else(|| zbus::Error::Failure("no complete list of the installed apps".into()))
    };
    ruya_profiles_client::follow_answers(
        "ruya-platform",
        "Library1",
        RETRY,
        true,
        changes(&connection).await,
        read,
        |()| async {},
    )
    .await;
}

/// ruya-library's PlayWithCandidates in the tests of the door: raw records, read as the client
/// reads them.
#[cfg(test)]
pub(crate) mod fake {
    use super::*;
    use std::collections::BTreeMap;
    use std::sync::Mutex;
    use zbus::zvariant::Value;

    /// One Candidate record, every key Library1.xml names; `origin` makes it the default.
    pub fn candidate(app: &str, name: &str, kind: &str, origin: Option<&str>) -> Candidate {
        let mut record: Vec<(&str, Value<'_>)> = vec![
            ("app", app.into()),
            ("name", name.into()),
            ("kind", kind.into()),
            ("chosen", origin.is_some().into()),
            ("default", origin.is_some().into()),
        ];
        record.extend(origin.map(|o| ("origin", o.into())));
        record
            .into_iter()
            .map(|(k, v)| (k.to_owned(), OwnedValue::try_from(v).expect("no fd")))
            .collect()
    }

    #[derive(Default)]
    pub struct Library {
        items: Mutex<BTreeMap<String, (String, Vec<Candidate>)>>,
        calls: Mutex<Vec<(String, String)>>,
        hangs: std::sync::atomic::AtomicBool,
        /// Runs while an item is asked for.
        #[allow(clippy::type_complexity)]
        during: Mutex<Option<Box<dyn FnMut() + Send>>>,
    }

    impl Library {
        /// The answer for `item` from now on; an item without one is `unknown`.
        pub fn answers(&self, item: &str, status: &str, records: Vec<Candidate>) {
            let mut items = self.items.lock().expect("items");
            items.insert(item.to_owned(), (status.to_owned(), records));
        }
        /// It never answers from now on.
        pub fn hangs(&self) {
            self.hangs.store(true, std::sync::atomic::Ordering::SeqCst);
        }
        pub fn meanwhile(&self, work: impl FnMut() + Send + 'static) {
            *self.during.lock().expect("during") = Some(Box::new(work));
        }
        /// Every (profile, item) asked for since the last look.
        pub fn calls(&self) -> Vec<(String, String)> {
            std::mem::take(&mut self.calls.lock().expect("calls"))
        }
    }

    impl PlayWith for Library {
        async fn play_apps(&self, profile: &str, item: &str) -> Result<PlayApps, LibraryRefusal> {
            self.calls
                .lock()
                .expect("calls")
                .push((profile.to_owned(), item.to_owned()));
            if self.hangs.load(std::sync::atomic::Ordering::SeqCst) {
                std::future::pending::<()>().await;
            }
            if let Some(work) = self.during.lock().expect("during").as_mut() {
                work();
            }
            let items = self.items.lock().expect("items");
            match items.get(item) {
                Some((status, records)) => play_apps_of(status, records),
                None => Err(LibraryRefusal::Unknown),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::fake::candidate;
    use super::*;

    /// The records are read by the keys Library1.xml names, and one that is not its shape is
    /// `Failed`: never "no app", never a default that was guessed.
    #[test]
    fn a_candidate_set_is_read_by_its_contract_and_fails_closed() {
        const EMULATOR: &str = "org.example.Emu";
        let default = |name: &str, chosen| {
            let name = name.to_owned();
            Some(DefaultApp { name, chosen })
        };
        let other = candidate("org.example.Two", "Two", "emulator", None);
        let one = |origin| candidate(EMULATOR, "Emu", "emulator", Some(origin));
        for (records, installed, want) in [
            (vec![], false, None),
            (vec![other.clone()], true, None),
            (vec![one("only")], true, default("Emu", false)),
            (
                vec![other.clone(), one("system")],
                true,
                default("Emu", true),
            ),
            (
                vec![one("system_all"), other.clone()],
                true,
                default("Emu", true),
            ),
        ] {
            let want = PlayApps {
                installed,
                default: want,
            };
            assert_eq!(play_apps_of("ok", &records), Ok(want));
        }
        let xml = include_str!("../../../api/dbus/org.ruyaos.Library1.xml");
        let documented = &ruya_contract_test::parse_records(xml).expect("parses")["Candidate"];
        for key in one("only").keys() {
            assert!(documented.contains_key(key), "Library1.xml names {key}");
        }
        assert_eq!(documented.len(), one("only").len());

        let without = |key: &str| {
            let mut record = one("only");
            record.remove(key);
            record
        };
        for broken in [
            without("default"),
            without("name"),
            without("origin"),
            one("item"),
        ] {
            assert_eq!(
                play_apps_of("ok", &[other.clone(), broken]),
                Err(LibraryRefusal::Failed)
            );
        }
        for (status, want) in [
            ("invalid", LibraryRefusal::Invalid),
            ("unknown", LibraryRefusal::Unknown),
            ("failed", LibraryRefusal::Failed),
            ("no_app", LibraryRefusal::Failed),
            ("", LibraryRefusal::Failed),
        ] {
            assert_eq!(play_apps_of(status, &[one("only")]), Err(want), "{status}");
        }
    }
}
