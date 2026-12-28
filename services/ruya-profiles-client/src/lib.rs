//! A service's view of Profiles1 (`org.ruyaos.Profiles1`), read once: which profiles and guests
//! exist and which one is active. The one decoder of its answers (RUY-1098, RUY-2358); what a
//! service does with them stays its own. Nothing here listens to a signal: following is
//! `ruya-profiles-follow`, so a service that only asks needs no signal right (RUY-1437).

use std::collections::BTreeSet;

use ruya_ids::valid_profile_id;
use zbus::export::serde::de::DeserializeOwned;
use zbus::Connection;
use zbus::Type;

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

/// One kept profile of ListProfiles: what a service reads of it. The reply is decoded here and
/// nowhere else.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Profile {
    pub id: String,
    /// "admin", "standard" or "guest".
    pub role: String,
    pub has_pin: bool,
}

impl Profile {
    pub fn is_admin(&self) -> bool {
        self.role == ADMIN
    }
}

/// ListProfiles' row: id, display name, avatar colour, role, has PIN.
type Row = (String, String, String, String, bool);

/// The records of a ListProfiles answer. One whose id is outside the grammar `ruya-profiles` makes
/// is left out (it could name no file, unit or Unix user). An answer of which no record is usable
/// is an error, never "there are no profiles".
fn records(rows: Vec<Row>) -> zbus::Result<Vec<Profile>> {
    let answered = !rows.is_empty();
    let profiles: Vec<Profile> = rows
        .into_iter()
        .filter_map(|(id, _, _, role, has_pin)| {
            if !valid_profile_id(&id) {
                eprintln!("Profiles1 ListProfiles: a record with the bad id {id:?} is left out");
                return None;
            }
            Some(Profile { id, role, has_pin })
        })
        .collect();
    if answered && profiles.is_empty() {
        return Err(zbus::Error::Failure(
            "no usable record in ListProfiles".into(),
        ));
    }
    Ok(profiles)
}

/// The kept profiles (ListProfiles). Temporary guests are not among them ([`temporary_guests`]).
pub async fn profiles(connection: &Connection) -> zbus::Result<Vec<Profile>> {
    records(call(connection, "ListProfiles").await?)
}

/// The active profile's id, "" for nobody.
pub async fn active_profile(connection: &Connection) -> zbus::Result<String> {
    let proxy = zbus::Proxy::new(connection, NAME, PATH, NAME).await?;
    proxy.get_property("ActiveProfile").await
}

/// Whether the active profile is an admin. Without an answer it is not.
pub async fn active_is_admin(connection: &Connection) -> bool {
    let Ok(active) = active_profile(connection).await else {
        return false;
    };
    let Ok(all) = profiles(connection).await else {
        return false;
    };
    all.iter().any(|p| p.id == active && p.is_admin())
}

/// The ids of the live temporary guests (ListGuests).
pub async fn temporary_guests(connection: &Connection) -> zbus::Result<Vec<String>> {
    let guests: Vec<(String, String, u32)> = call(connection, "ListGuests").await?;
    Ok(guests.into_iter().map(|(id, _, _)| id).collect())
}

/// Who exists: ListProfiles with ListGuests. An error when either does not answer: half a
/// directory would name a live guest (or every profile) as gone.
pub async fn directory(connection: &Connection) -> zbus::Result<Directory> {
    let all = profiles(connection).await?;
    let guests = temporary_guests(connection).await?;
    Ok(Directory::of(
        all.iter().map(|p| (p.id.as_str(), p.role.as_str())),
        guests.iter().map(String::as_str),
    ))
}

/// Profiles1's active profile (`""` for nobody) and its directory (ListProfiles with ListGuests).
pub async fn fetch(connection: &Connection) -> zbus::Result<(String, Directory)> {
    let active = active_profile(connection).await?;
    Ok((active, directory(connection).await?))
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

    fn row(id: &str, role: &str) -> Row {
        (
            id.to_owned(),
            format!("Name of {id}"),
            "#112233".to_owned(),
            role.to_owned(),
            true,
        )
    }

    fn ids(rows: Vec<Row>) -> Vec<String> {
        records(rows).unwrap().into_iter().map(|p| p.id).collect()
    }

    #[test]
    fn list_profiles_rows_become_ids() {
        let listed = ids(vec![
            row("p1", "admin"),
            row("p2", "standard"),
            row("guest", "guest"),
        ]);
        assert_eq!(listed, ["p1", "p2", "guest"]);
    }

    #[test]
    fn rows_with_a_bad_id_are_dropped() {
        let listed = ids(vec![
            row("p1", "admin"),
            row("", "standard"),
            row("p 2", "standard"),
            row("../root", "standard"),
            row("p;id", "standard"),
        ]);
        assert_eq!(listed, ["p1"]);
        assert!(ids(Vec::new()).is_empty());
    }

    #[test]
    fn an_answer_with_no_usable_record_is_no_empty_list() {
        assert!(records(vec![row("", "admin"), row("p 2", "standard")]).is_err());
    }
}
