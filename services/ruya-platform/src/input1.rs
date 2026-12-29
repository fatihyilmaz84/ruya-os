//! What ruya-platform reads of ruya-inputd, by the one method of it that it may call and the one signal
//! it may receive (image/security-baseline.json `method_callers` and `signal_followers`): who is seated,
//! `ListPlayers` and `PlayersChanged`, for `Platform1.Players` (RUY-2362). The id of a seat's device ends
//! where the answer is decoded ([`seats_of`]), and no answer of Input1 is ever written to the journal.

use std::time::Duration;

use futures_lite::StreamExt;
use ruya_ids::valid_profile_id;
use zbus::{Connection, MatchRule, Message, MessageStream};

use crate::dbus::Shared;
use crate::door::with;
use crate::players::{self, Seat, SEATS};
use crate::players_dbus::send_players_changed;
use crate::roms_dbus::Dict;

pub const INPUT_NAME: &str = "org.ruyaos.Input1";
pub const INPUT_PATH: &str = "/org/ruyaos/Input1";
/// While Input1 does not answer it is asked again this often.
const RETRY: Duration = Duration::from_secs(5);

/// The seats of a `ListPlayers` answer, by slot. `None` when it is not Input1's: a record without one
/// of its keys, a slot there is not or that is there twice, an id that is no profile's.
fn seats_of(records: &[Dict]) -> Option<Vec<Seat>> {
    let mut seats = Vec::with_capacity(records.len());
    for record in records {
        let slot = u32::try_from(&**record.get("slot")?).ok()?;
        let profile = <&str>::try_from(&**record.get("profile")?).ok()?;
        let device = <&str>::try_from(&**record.get("device_id")?).ok()?;
        let held = bool::try_from(&**record.get("held")?).ok()?;
        let taken = seats.iter().any(|s: &Seat| s.slot == slot);
        if !(1..=SEATS).contains(&slot) || taken || !valid_profile_id(profile) {
            return None;
        }
        seats.push(Seat {
            slot,
            profile: profile.to_owned(),
            away: held || device.is_empty(),
        });
    }
    seats.sort_by_key(|s| s.slot);
    Some(seats)
}

/// The seats now. A plain method call, no proxy (a proxy's property cache could ask `GetAll`, which the
/// allow-list does not hold).
async fn list_players(connection: &Connection) -> zbus::Result<Vec<Seat>> {
    let name = Some(INPUT_NAME);
    let reply = connection
        .call_method(name, INPUT_PATH, name, "ListPlayers", &())
        .await?;
    let records: Option<Vec<Dict>> = reply.body().deserialize().ok();
    records
        .and_then(|records| seats_of(&records))
        // Not what it was: that would name a profile or a device.
        .ok_or_else(|| zbus::Error::Failure("ListPlayers gave no list of seats".into()))
}

/// What says that the seats may have changed: PlayersChanged (its body is not read), and Input1's name
/// changing its owner.
async fn changes(
    connection: &Connection,
) -> zbus::Result<impl futures_lite::Stream<Item = zbus::Result<Message>> + Unpin> {
    let changed = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(INPUT_NAME)
        .path(INPUT_PATH)
        .interface(INPUT_NAME)
        .member("PlayersChanged")
        .build()?;
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .member("NameOwnerChanged")
        .arg(0, INPUT_NAME)
        .build()?;
    let changed = MessageStream::for_match_rule(changed, connection, None).await?;
    let owner = MessageStream::for_match_rule(owner, connection, None).await?;
    Ok(changed.or(owner))
}

/// Reads the seats into the door and tells who follows them. Without an answer the door has none, and the
/// error is the caller's to log: it names no profile and no device.
async fn read(connection: &Connection, core: &Shared) -> zbus::Result<()> {
    let (seats, result) = match list_players(connection).await {
        Ok(seats) => (Some(seats), Ok(())),
        Err(err) => (None, Err(err)),
    };
    with(core, |door| players::set_seats(door, seats));
    send_players_changed(core, connection).await;
    result
}

/// Keeps the door's seats Input1's for as long as the bus is up: read at start, after each change and
/// when Input1's name comes back; without an answer the door has none (seat 1 alone is shown).
pub async fn follow_input(connection: Connection, core: Shared) {
    ruya_profiles_follow::follow_answers(
        "ruya-platform",
        "Input1",
        RETRY,
        true,
        changes(&connection).await,
        || read(&connection, &core),
        |()| async {},
    )
    .await;
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use zbus::connection::{socket::Channel, Builder};
    use zbus::{fdo, interface, OwnedVariant, Variant};

    fn record(slot: u32, profile: &str, device: &str, held: bool) -> Dict {
        let entries: [(&str, Variant<'_>); 5] = [
            ("slot", slot.into()),
            ("profile", profile.into()),
            ("device_id", device.into()),
            ("held", held.into()),
            ("held_secs", u32::from(held).into()),
        ];
        entries
            .into_iter()
            .map(|(k, v)| (k.to_owned(), OwnedVariant::try_from(v).expect("no fd")))
            .collect()
    }

    fn words(records: &[Dict]) -> Option<Vec<String>> {
        let seats = seats_of(records)?;
        let word = |s: Seat| format!("{} {} {}", s.slot, s.profile, s.away);
        Some(seats.into_iter().map(word).collect())
    }

    /// Away: the pad is gone and its seat waits, or there is none.
    #[test]
    fn a_seat_is_away_while_it_is_held_or_has_no_device() {
        let records = [
            record(3, "p3", "usb:3", true),
            record(1, "p1", "", false),
            record(2, "p2", "usb:2", false),
        ];
        let want = ["1 p1 true", "2 p2 false", "3 p3 true"].map(str::to_owned);
        assert_eq!(words(&records), Some(want.into()), "by slot");
        assert_eq!(words(&[]), Some(Vec::new()), "nobody is signed in");
    }

    /// The keys read are Input1.xml's, and an answer of another shape gives no seat at all.
    #[test]
    fn an_answer_of_another_shape_is_no_list_of_seats() {
        let good = || record(1, "p1", "usb:1", false);
        let xml = include_str!("../../../api/dbus/org.ruyaos.Input1.xml");
        let documented = &ruya_contract_test::parse_records(xml).expect("parses")["Player"];
        for (key, value) in &good() {
            assert_eq!(
                documented[key].signature,
                value.value_signature().to_string()
            );
        }
        for key in ["slot", "profile", "device_id", "held"] {
            let mut without = good();
            without.remove(key);
            assert!(words(&[without]).is_none(), "without {key}");
            let mut other = good();
            other.insert(
                key.into(),
                OwnedVariant::try_from(Variant::from(7u64)).unwrap(),
            );
            assert!(words(&[other]).is_none(), "another {key}");
        }
        for bad in [
            record(0, "p2", "usb:2", false),
            record(5, "p2", "usb:2", false),
            record(1, "p2", "usb:2", false),
            record(2, "../p2", "usb:2", false),
            record(2, "", "usb:2", false),
        ] {
            assert!(words(&[good(), bad]).is_none());
        }
    }

    /// Input1's end: what ListPlayers answers now.
    struct Input(Arc<Mutex<Answer>>);

    enum Answer {
        Seats(Vec<Dict>),
        Error,
    }

    #[interface(name = "org.ruyaos.Input1")]
    impl Input {
        fn list_players(&self) -> fdo::Result<Vec<Dict>> {
            match &*self.0.lock().expect("the answer") {
                Answer::Seats(seats) => {
                    let copy = |r: &Dict| -> Dict {
                        let copy = |(k, v): (&String, &OwnedVariant)| {
                            (k.clone(), v.try_clone().expect("no fd"))
                        };
                        r.iter().map(copy).collect()
                    };
                    Ok(seats.iter().map(copy).collect())
                }
                Answer::Error => Err(fdo::Error::Failed("no seats".into())),
            }
        }
    }

    /// Input1 answers, answers something else, an error, and again: the door has its seats, none, and its
    /// seats again, and what the journal is given never says who sits where or on what.
    #[test]
    fn the_doors_seats_are_the_last_good_answer_and_an_error_names_nobody() {
        const DEVICE: &str = "usb:canary";
        let answer = Arc::new(Mutex::new(Answer::Error));
        let set = |to| *answer.lock().expect("the answer") = to;
        let two = || {
            Answer::Seats(vec![
                record(1, "p1", DEVICE, false),
                record(2, "p2", "", false),
            ])
        };
        let core: Shared = Arc::new(Mutex::new(players::tests::door()));
        let shown = || with(&core, players::tests::shown).expect("the core");
        zbus::block_on(async {
            let (served, asking) = Channel::pair();
            let guid = zbus::Guid::generate();
            let end = |socket| Builder::authenticated_socket(socket, guid.clone()).p2p();
            let input = end(served).serve_at(INPUT_PATH, Input(answer.clone()));
            let input = input.build();
            let both = futures_lite::future::try_zip(input, end(asking).build());
            let (_input, connection) = both.await.expect("connected");
            let read = || read(&connection, &core);

            set(two());
            read().await.expect("seats");
            assert_eq!(shown(), "1, 2 away");
            set(Answer::Error);
            assert!(read().await.is_err());
            assert_eq!(shown(), "1", "seat 1 alone");
            set(two());
            read().await.expect("seats again");
            assert_eq!(shown(), "1, 2 away");
            set(Answer::Seats(vec![
                record(1, "p1", DEVICE, false),
                record(9, "p2", DEVICE, false),
            ]));
            let err = read().await.expect_err("no seat 9");
            assert_eq!(shown(), "1");
            for text in [err.to_string(), format!("{err:?}")] {
                assert!(!text.contains("canary") && !text.contains("p2"), "{text}");
            }
        });
    }
}
