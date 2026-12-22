//! A service's view of Profiles1 (`org.ruyaos.Profiles1`): which profiles and guests exist and
//! which one is active, read once ([`fetch`]) or followed for as long as the bus is up
//! ([`follow`]); or only who exists, for a service that may not read the active profile
//! ([`follow_directory`], [`temporary_guests`]: ADR-062). The one copy of this client (RUY-1098):
//! `ruya-notifications` and `ruya-platform` use the first two, `ruya-library` the others; what a
//! service does with the answer stays its own.

use std::collections::BTreeSet;
use std::future::Future;
use std::time::Duration;

use futures_lite::{Stream, StreamExt};
use zbus::export::serde::de::DeserializeOwned;
use zbus::zvariant::Type;
use zbus::{Connection, MatchRule, Message, MessageStream};

pub const NAME: &str = "org.ruyaos.Profiles1";
pub const PATH: &str = "/org/ruyaos/Profiles1";

/// The role Profiles1 gives an admin in ListProfiles.
const ADMIN: &str = "admin";
/// The role of a kept profile that plays as a guest.
const GUEST: &str = "guest";

/// Who exists, as Profiles1 last answered: every profile id (`ids`: the kept profiles of
/// ListProfiles with the live temporary guests of ListGuests), the admins among them, the
/// temporary guests, and the kept profiles with the guest role.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Directory {
    pub ids: BTreeSet<String>,
    pub admins: BTreeSet<String>,
    pub guests: BTreeSet<String>,
    /// Kept profiles whose role is "guest": they keep their choices, unlike a temporary guest.
    pub guest_role: BTreeSet<String>,
}

impl Directory {
    /// The directory of ListProfiles' `(id, role)` pairs and ListGuests' ids.
    pub fn of<'a>(
        profiles: impl IntoIterator<Item = (&'a str, &'a str)>,
        guests: impl IntoIterator<Item = &'a str>,
    ) -> Directory {
        let mut dir = Directory::default();
        for (id, role) in profiles {
            dir.ids.insert(id.to_owned());
            if role == ADMIN {
                dir.admins.insert(id.to_owned());
            } else if role == GUEST {
                dir.guest_role.insert(id.to_owned());
            }
        }
        for id in guests {
            dir.ids.insert(id.to_owned());
            dir.guests.insert(id.to_owned());
        }
        dir
    }
}

/// One call without arguments. A plain method call, no proxy: a proxy's property cache could ask
/// `GetAll`, which not every caller's allow-list holds.
async fn call<R: DeserializeOwned + Type>(
    connection: &Connection,
    method: &'static str,
) -> zbus::Result<R> {
    connection
        .call_method(Some(NAME), PATH, Some(NAME), method, &())
        .await?
        .body()
        .deserialize()
}

/// The ids of the live temporary guests (ListGuests).
pub async fn temporary_guests(connection: &Connection) -> zbus::Result<Vec<String>> {
    let guests: Vec<(String, String, u32)> = call(connection, "ListGuests").await?;
    Ok(guests.into_iter().map(|(id, _, _)| id).collect())
}

/// Who exists: ListProfiles with ListGuests. An error when either does not answer: half a
/// directory would name a live guest (or every profile) as gone.
async fn directory(connection: &Connection) -> zbus::Result<Directory> {
    let profiles: Vec<(String, String, String, String, bool)> =
        call(connection, "ListProfiles").await?;
    let guests = temporary_guests(connection).await?;
    Ok(Directory::of(
        profiles.iter().map(|p| (p.0.as_str(), p.3.as_str())),
        guests.iter().map(String::as_str),
    ))
}

/// Profiles1's active profile (`""` for nobody) and its directory (ListProfiles with ListGuests).
pub async fn fetch(connection: &Connection) -> zbus::Result<(String, Directory)> {
    let proxy = zbus::Proxy::new(connection, NAME, PATH, NAME).await?;
    let active: String = proxy.get_property("ActiveProfile").await?;
    Ok((active, directory(connection).await?))
}

/// Profiles1's signal `member` of `interface`.
async fn signal(
    connection: &Connection,
    interface: &'static str,
    member: &'static str,
) -> zbus::Result<MessageStream> {
    let rule = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(NAME)?
        .path(PATH)?
        .interface(interface)?
        .member(member)?
        .build();
    MessageStream::for_match_rule(rule, connection, None).await
}

/// What says that the directory may have changed: ProfilesChanged (profiles and guests made or
/// removed), and Profiles1's name changing its owner.
async fn directory_changes(
    connection: &Connection,
) -> zbus::Result<impl Stream<Item = zbus::Result<Message>> + Unpin> {
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")?
        .member("NameOwnerChanged")?
        .arg(0, NAME)?
        .build();
    let changed = signal(connection, NAME, "ProfilesChanged").await?;
    let owner = MessageStream::for_match_rule(owner, connection, None).await?;
    Ok(changed.or(owner))
}

/// Follows Profiles1 for as long as the bus is up: reads it now and again on its ActiveProfile
/// change, ProfilesChanged (profiles and guests made or removed) and its name coming back, and
/// hands each answer to `apply(active, directory)`. While Profiles1 does not answer it is asked every
/// `retry`; the caller never exits for it. `answering` is whether it answered last (a change is
/// logged as `who`, once each way). Returns when the bus closes.
pub async fn follow<F, Fut>(
    connection: &Connection,
    who: &str,
    retry: Duration,
    answering: bool,
    mut apply: F,
) where
    F: FnMut(String, Directory) -> Fut,
    Fut: Future<Output = ()>,
{
    let changes = async {
        let active = signal(
            connection,
            "org.freedesktop.DBus.Properties",
            "PropertiesChanged",
        )
        .await?;
        Ok(active.or(directory_changes(connection).await?))
    }
    .await;
    let read = || fetch(connection);
    let apply = |(active, dir)| apply(active, dir);
    follow_answers(who, "Profiles1", retry, answering, changes, read, apply).await;
}

/// [`follow`] without the active profile, for a service that keeps something per profile and drops
/// what belongs to nobody (ADR-062): ListProfiles and ListGuests now and again on ProfilesChanged
/// and on the name coming back. It reads no property and follows no PropertiesChanged.
///
/// `held` says, before each read, whose state the service holds; `apply` gets that with the answer.
/// Only what was held before the read may be dropped: a profile made between the two calls is in
/// neither list, and what it stored meanwhile must stay. `apply` gets whole answers only: no
/// answer, an error or one list of the two never reaches it.
pub async fn follow_directory<H, HFut, T, F, Fut>(
    connection: &Connection,
    who: &str,
    retry: Duration,
    answering: bool,
    held: H,
    mut apply: F,
) where
    H: Fn() -> HFut,
    HFut: Future<Output = T>,
    F: FnMut(T, Directory) -> Fut,
    Fut: Future<Output = ()>,
{
    let changes = directory_changes(connection).await;
    let read = || async {
        let before = held().await;
        Ok((before, directory(connection).await?))
    };
    let apply = |(before, dir)| apply(before, dir);
    follow_answers(who, "Profiles1", retry, answering, changes, read, apply).await;
}

/// The loop of [`follow`] and [`follow_directory`], also for what a service keeps in line with
/// another service (`service`, its name in the log): `read` now and again on each of `changes`, each
/// good answer to `apply`; every `retry` while there is none.
pub async fn follow_answers<S, T, R, RFut, F, Fut>(
    who: &str,
    service: &str,
    retry: Duration,
    mut answering: bool,
    changes: zbus::Result<S>,
    read: R,
    mut apply: F,
) where
    S: Stream<Item = zbus::Result<Message>> + Unpin,
    R: Fn() -> RFut,
    RFut: Future<Output = zbus::Result<T>>,
    F: FnMut(T) -> Fut,
    Fut: Future<Output = ()>,
{
    let mut changes = match changes {
        Ok(changes) => changes,
        Err(err) => return eprintln!("{who}: cannot follow {service}: {err}"),
    };
    loop {
        // Read after the streams are set up, so no change is missed in between.
        match read().await {
            Ok(answer) => {
                if !answering {
                    eprintln!("{who}: {service} answers again");
                }
                answering = true;
                apply(answer).await;
            }
            Err(err) => {
                if answering {
                    eprintln!(
                        "{who}: {service} not readable, asking again every {} s: {err}",
                        retry.as_secs()
                    );
                }
                answering = false;
            }
        }
        let next = async { changes.next().await.is_some() };
        let up = if answering {
            next.await
        } else {
            futures_lite::future::or(next, async {
                async_io::Timer::after(retry).await;
                true
            })
            .await
        };
        if !up {
            return eprintln!("{who}: the bus closed, {service} is not followed");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_directory_names_the_admins_and_the_temporary_guests() {
        let dir = Directory::of(
            [("p1", "admin"), ("p2", "standard"), ("p3", "guest")],
            ["p11"],
        );
        let set =
            |ids: &[&str]| -> BTreeSet<String> { ids.iter().map(|s| s.to_string()).collect() };
        assert_eq!(dir.ids, set(&["p1", "p2", "p3", "p11"]));
        assert_eq!(dir.admins, set(&["p1"]));
        assert_eq!(
            dir.guests,
            set(&["p11"]),
            "a kept profile with the guest role is not a temporary guest"
        );
        assert_eq!(dir.guest_role, set(&["p3"]), "but it has the guest role");
        assert_eq!(Directory::of([], []), Directory::default());
    }
}
