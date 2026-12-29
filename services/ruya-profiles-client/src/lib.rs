//! A service's view of Profiles1 (`org.ruyaos.Profiles1`), read once: which profiles and guests
//! exist and which one is active. The one decoder of its answers (RUY-1098, RUY-2358); what a
//! service does with them stays its own. Nothing here listens to a signal: following is
//! `ruya-profiles-follow`, so a service that only asks needs no signal right (RUY-1437).

use std::collections::{BTreeMap, BTreeSet, HashMap};

use ruya_ids::valid_profile_id;
use zbus::export::serde::de::DeserializeOwned;
use zbus::{Connection, OwnedVariant, Type};

pub const NAME: &str = "org.ruyaos.Profiles1";
pub const PATH: &str = "/org/ruyaos/Profiles1";

/// The roles Profiles1 answers.
const ADMIN: &str = "admin";
const STANDARD: &str = "standard";
/// Of a temporary guest, and of a kept profile that plays as one.
const GUEST: &str = "guest";

/// Who exists, as Profiles1 last answered: every profile id (`ids`: the kept profiles with the live
/// temporary guests), the admins among them, the
/// temporary guests, and the kept profiles with the guest role.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Directory {
    pub ids: BTreeSet<String>,
    pub admins: BTreeSet<String>,
    pub guests: BTreeSet<String>,
    /// Kept profiles whose role is "guest": they keep their choices, unlike a temporary guest.
    pub guest_role: BTreeSet<String>,
    /// Everybody's colour id by profile id, "" for a temporary guest. Only [`fetch`] reads them
    /// (ListLooks); else empty.
    pub colors: BTreeMap<String, String>,
}

impl Directory {
    /// The directory of the kept profiles' `(id, role)` pairs and the temporary guests' ids.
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

/// One person of ListLooks: a kept profile or a temporary guest, without the console's name for them
/// and without a word about a PIN.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Look {
    pub id: String,
    /// "admin", "standard" or "guest".
    pub role: String,
    /// A temporary guest.
    pub guest: bool,
    /// The name games may see, "" for none.
    pub player_name: String,
    /// The avatar's id, "" for the letter.
    pub avatar: String,
    /// The colour's id, "" for a temporary guest.
    pub color: String,
}

/// One `a{sv}` record of an answer. A key nobody here asks for is ignored.
type Record = HashMap<String, OwnedVariant>;

fn text(record: &Record, key: &str) -> Option<String> {
    let value = record.get(key)?.downcast_ref::<&str>().ok()?;
    Some(value.to_owned())
}

fn flag(record: &Record, key: &str) -> Option<bool> {
    record.get(key)?.downcast_ref::<bool>().ok()
}

/// The records of `method`'s answer, each read by `read` with its id and role. One without an id of
/// the grammar `ruya-profiles` makes (it could name no file, unit or Unix user) or without a role
/// that exists is left out. An answer of which no record is usable is an error, never "there are no
/// profiles".
fn records<T>(
    method: &str,
    answer: Vec<Record>,
    read: impl Fn(String, String, &Record) -> T,
) -> zbus::Result<Vec<T>> {
    let answered = !answer.is_empty();
    let usable: Vec<T> = answer
        .iter()
        .filter_map(|record| {
            let id = text(record, "id").filter(|id| valid_profile_id(id));
            let role = text(record, "role").filter(|r| [ADMIN, STANDARD, GUEST].contains(&&**r));
            let (Some(id), Some(role)) = (id, role) else {
                let [id, role] = ["id", "role"].map(|key| text(record, key));
                eprintln!(
                    "Profiles1 {method}: a record with the id {id:?} and the role {role:?} is left out"
                );
                return None;
            };
            Some(read(id, role, record))
        })
        .collect();
    if answered && usable.is_empty() {
        return Err(zbus::Error::Failure(format!(
            "no usable record in {method}"
        )));
    }
    Ok(usable)
}

fn profile(id: String, role: String, record: &Record) -> Profile {
    Profile {
        id,
        role,
        // Without the key the closed side: whoever asks for a PIN because of it asks.
        has_pin: flag(record, "has_pin").unwrap_or(true),
    }
}

fn look(id: String, role: String, record: &Record) -> Look {
    let of = |key| text(record, key).unwrap_or_default();
    Look {
        id,
        role,
        // Without the key the closed side: a temporary guest keeps nothing.
        guest: flag(record, "guest").unwrap_or(true),
        player_name: of("player_name"),
        avatar: of("avatar"),
        color: of("color"),
    }
}

/// The kept profiles (ListProfiles). Temporary guests are not among them ([`temporary_guests`]).
pub async fn profiles(connection: &Connection) -> zbus::Result<Vec<Profile>> {
    records(
        "ListProfiles",
        call(connection, "ListProfiles").await?,
        profile,
    )
}

/// Everybody who exists and how they look (ListLooks): the kept profiles and the temporary guests, in
/// one answer.
pub async fn looks(connection: &Connection) -> zbus::Result<Vec<Look>> {
    records("ListLooks", call(connection, "ListLooks").await?, look)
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

/// The directory of ListLooks' answer, with the colours.
fn directory_of(looks: Vec<Look>) -> Directory {
    let (guests, kept): (Vec<&Look>, Vec<&Look>) = looks.iter().partition(|look| look.guest);
    let mut dir = Directory::of(
        kept.iter().map(|p| (p.id.as_str(), p.role.as_str())),
        guests.iter().map(|g| g.id.as_str()),
    );
    dir.colors = looks.into_iter().map(|l| (l.id, l.color)).collect();
    dir
}

/// Profiles1's active profile (`""` for nobody) and its directory, from ListLooks: the door for
/// sandboxed apps reads this and may not call ListProfiles (RUY-74).
pub async fn fetch(connection: &Connection) -> zbus::Result<(String, Directory)> {
    let active = active_profile(connection).await?;
    Ok((active, directory_of(looks(connection).await?)))
}

#[cfg(test)]
mod tests {
    use zbus::Variant;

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

    fn record(entries: &[(&str, Variant<'_>)]) -> Record {
        let own = |(k, v): &(&str, Variant<'_>)| ((*k).to_owned(), v.try_to_owned().unwrap());
        entries.iter().map(own).collect()
    }

    fn row(id: &str, role: &str) -> Record {
        record(&[("id", id.into()), ("role", role.into())])
    }

    fn profiles(answer: Vec<Record>) -> zbus::Result<Vec<Profile>> {
        records("ListProfiles", answer, profile)
    }

    fn ids(answer: Vec<Record>) -> Vec<String> {
        let read = profiles(answer).unwrap();
        read.into_iter().map(|p| p.id).collect()
    }

    #[test]
    fn the_records_become_profiles_and_an_unknown_key_is_ignored() {
        let mut p1 = row("p1", "admin");
        p1.extend(record(&[
            ("has_pin", false.into()),
            ("name", "Ada".into()),
            ("birthday", 7u32.into()),
        ]));
        let read = profiles(vec![p1, row("guest", "guest")]).unwrap();
        let of = |id: &str, role: &str, has_pin| Profile {
            id: id.into(),
            role: role.into(),
            has_pin,
        };
        assert_eq!(
            read,
            [of("p1", "admin", false), of("guest", "guest", true)],
            "without the key a PIN is asked for"
        );
    }

    #[test]
    fn a_record_without_a_valid_id_or_role_is_left_out() {
        let listed = ids(vec![
            row("p1", "admin"),
            row("", "standard"),
            row("p 2", "standard"),
            row("../root", "standard"),
            row("p;id", "standard"),
            row("p3", "owner"),
            row("p4", ""),
            record(&[("id", "p5".into())]),
            record(&[("role", "admin".into())]),
            record(&[("id", 6u32.into()), ("role", "admin".into())]),
            record(&[]),
        ]);
        assert_eq!(listed, ["p1"]);
        assert!(ids(Vec::new()).is_empty());
    }

    #[test]
    fn an_answer_with_no_usable_record_is_no_empty_list() {
        assert!(profiles(vec![row("", "admin"), row("p 2", "standard")]).is_err());
    }

    #[test]
    fn a_look_reads_its_keys_and_without_guest_it_is_one() {
        let mut full = row("p1", "standard");
        full.extend(record(&[
            ("player_name", "Ace".into()),
            ("avatar", "robot".into()),
            ("color", "blue".into()),
            ("guest", false.into()),
        ]));
        let read = records("ListLooks", vec![full, row("p2", "guest")], look).unwrap();
        let of = |id: &str, role: &str, guest, [player_name, avatar, color]: [&str; 3]| Look {
            id: id.into(),
            role: role.into(),
            guest,
            player_name: player_name.into(),
            avatar: avatar.into(),
            color: color.into(),
        };
        assert_eq!(
            read,
            [
                of("p1", "standard", false, ["Ace", "robot", "blue"]),
                of("p2", "guest", true, ["", "", ""])
            ]
        );
        let dir = directory_of(read);
        assert_eq!(
            dir,
            Directory {
                colors: [("p1".into(), "blue".into()), ("p2".into(), String::new())].into(),
                ..Directory::of([("p1", "standard")], ["p2"])
            },
            "who exists and their colours, never a player name"
        );
    }
}
