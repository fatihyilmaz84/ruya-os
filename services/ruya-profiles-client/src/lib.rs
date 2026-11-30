//! A service's view of Profiles1 (`org.ruyaos.Profiles1`): which profiles and guests exist and
//! which one is active, read once ([`fetch`]) or followed for as long as the bus is up
//! ([`follow`]). The one copy of this client (RUY-1098): `ruya-notifications` and `ruya-platform`
//! use it; what a service does with the answer stays its own.

use std::collections::BTreeSet;
use std::future::Future;
use std::time::Duration;

use zbus::{Connection, MatchRule, MessageStream};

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

/// Profiles1's active profile (`""` for nobody) and its directory (ListProfiles with ListGuests).
pub async fn fetch(connection: &Connection) -> zbus::Result<(String, Directory)> {
    let proxy = zbus::Proxy::new(connection, NAME, PATH, NAME).await?;
    let active: String = proxy.get_property("ActiveProfile").await?;
    let profiles: Vec<(String, String, String, String, bool)> =
        proxy.call("ListProfiles", &()).await?;
    let guests: Vec<(String, String, u32)> = proxy.call("ListGuests", &()).await?;
    let dir = Directory::of(
        profiles.iter().map(|p| (p.0.as_str(), p.3.as_str())),
        guests.iter().map(|g| g.0.as_str()),
    );
    Ok((active, dir))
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
    mut answering: bool,
    mut apply: F,
) where
    F: FnMut(String, Directory) -> Fut,
    Fut: Future<Output = ()>,
{
    let rule = |interface: &'static str, member: &'static str| {
        MatchRule::builder()
            .msg_type(zbus::message::Type::Signal)
            .sender(NAME)
            .and_then(|b| b.path(PATH))
            .and_then(|b| b.interface(interface))
            .and_then(|b| b.member(member))
            .map(|b| b.build())
    };
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .and_then(|b| b.member("NameOwnerChanged"))
        .and_then(|b| b.arg(0, NAME))
        .map(|b| b.build());
    let (Ok(props), Ok(changed), Ok(owner)) = (
        rule("org.freedesktop.DBus.Properties", "PropertiesChanged"),
        rule(NAME, "ProfilesChanged"),
        owner,
    ) else {
        return eprintln!("{who}: cannot follow Profiles1");
    };
    let streams = (
        MessageStream::for_match_rule(props, connection, None).await,
        MessageStream::for_match_rule(changed, connection, None).await,
        MessageStream::for_match_rule(owner, connection, None).await,
    );
    let (Ok(a), Ok(b), Ok(c)) = streams else {
        return eprintln!("{who}: cannot follow Profiles1");
    };
    let mut stream = futures_lite::stream::or(futures_lite::stream::or(a, b), c);
    loop {
        // Read after the streams are set up, so no change is missed in between.
        match fetch(connection).await {
            Ok((active, dir)) => {
                if !answering {
                    eprintln!("{who}: Profiles1 answers again");
                }
                answering = true;
                apply(active, dir).await;
            }
            Err(err) => {
                if answering {
                    eprintln!(
                        "{who}: Profiles1 not readable, asking again every {} s: {err}",
                        retry.as_secs()
                    );
                }
                answering = false;
            }
        }
        let next = async { futures_lite::StreamExt::next(&mut stream).await.is_some() };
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
            return eprintln!("{who}: the bus closed, Profiles1 is not followed");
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
