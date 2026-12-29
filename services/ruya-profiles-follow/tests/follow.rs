//! `follow` and `follow_directory` against a Profiles1 on a connected pair: what each asks, what
//! wakes it, and that only a whole answer reaches the service (ADR-062).

use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::mpsc::{channel, Receiver};
use std::sync::Arc;
use std::time::Duration;

use ruya_contract_test::profiles1::Profiles1;
use ruya_profiles_client::Directory;
use ruya_profiles_follow::{follow, follow_directory};
use zbus::Connection;

/// Long enough that no test sees a retry it did not ask for.
const NEVER: Duration = Duration::from_secs(3600);
const DEADLINE: Duration = Duration::from_secs(20);

fn directories(service: Connection, retry: Duration) -> Receiver<Vec<String>> {
    let (send, answers) = channel();
    std::thread::spawn(move || {
        zbus::block_on(follow_directory(
            &service,
            "test",
            retry,
            true,
            || async {},
            |(), dir| {
                let _ = send.send(ids(dir));
                async {}
            },
        ))
    });
    answers
}

fn followed(service: Connection) -> Receiver<(String, Vec<String>)> {
    let (send, answers) = channel();
    std::thread::spawn(move || {
        zbus::block_on(follow(&service, "test", NEVER, true, |active, dir| {
            let _ = send.send((active, ids(dir)));
            async {}
        }))
    });
    answers
}

fn ids(dir: Directory) -> Vec<String> {
    dir.ids.into_iter().collect()
}

#[test]
fn follow_directory_reads_the_two_lists_and_no_property() {
    let (mut profiles1, service) = Profiles1::new(&["p1", "p2"], &["p7"]);
    let answers = directories(service, NEVER);
    assert_eq!(
        profiles1.calls("ListGuests"),
        ["ListProfiles", "ListGuests"]
    );
    assert_eq!(answers.recv_timeout(DEADLINE).unwrap(), ["p1", "p2", "p7"]);

    // A change of the active profile is not its business; the next ProfilesChanged is.
    profiles1.activate("p2");
    profiles1.active_changed();
    profiles1.answer(Some(&["p1"]), Some(&[]));
    profiles1.profiles_changed();
    assert_eq!(
        profiles1.calls("ListGuests"),
        ["ListProfiles", "ListGuests"]
    );
    assert_eq!(answers.recv_timeout(DEADLINE).unwrap(), ["p1"]);
    profiles1.answer(Some(&["p1", "p3"]), Some(&[]));
    profiles1.name_is_back();
    assert_eq!(
        profiles1.calls("ListGuests"),
        ["ListProfiles", "ListGuests"]
    );
    assert_eq!(answers.recv_timeout(DEADLINE).unwrap(), ["p1", "p3"]);
}

#[test]
fn only_a_whole_answer_reaches_the_service() {
    let (mut profiles1, service) = Profiles1::absent();
    let answers = directories(service, NEVER);
    profiles1.calls("ListProfiles");
    profiles1.answer(None, Some(&["p7"]));
    profiles1.serve();
    profiles1.settle();
    profiles1.answer(Some(&["p1"]), None);
    profiles1.settle();
    assert!(answers.try_recv().is_err(), "no answer, or half of one");

    profiles1.answer(Some(&[]), Some(&[]));
    profiles1.settle();
    let whole = answers.recv_timeout(DEADLINE).unwrap();
    assert!(whole.is_empty(), "an empty answer is a good one: {whole:?}");
}

#[test]
fn while_there_is_no_answer_it_asks_again() {
    let (mut profiles1, service) = Profiles1::absent();
    let answers = directories(service, Duration::from_millis(20));
    for _ in 0..3 {
        profiles1.calls("ListProfiles"); // no signal woke it
    }
    profiles1.answer(Some(&["p1"]), Some(&[]));
    profiles1.serve();
    assert_eq!(answers.recv_timeout(DEADLINE).unwrap(), ["p1"]);
}

/// What `ruya-notifications` and `ruya-platform` follow: the active profile as well. Who exists comes
/// from ListLooks alone: `ruya-platform` may call neither of the other lists (RUY-74).
#[test]
fn follow_reads_the_active_profile_and_follows_its_change() {
    let (mut profiles1, service) = Profiles1::new(&["p1", "p2"], &["p7"]);
    profiles1.activate("p1");
    let answers = followed(service);
    let next = || answers.recv_timeout(DEADLINE).unwrap();
    let all = ["p1", "p2", "p7"].map(str::to_owned).to_vec();
    assert_eq!(next(), ("p1".to_owned(), all.clone()));
    let asked = profiles1.calls("ListLooks");
    for list in ["ListProfiles", "ListGuests"] {
        assert!(!asked.iter().any(|call| call == list), "{asked:?}");
    }
    profiles1.activate("p2");
    profiles1.active_changed();
    assert_eq!(next(), ("p2".to_owned(), all));
    profiles1.answer(Some(&["p2"]), Some(&[]));
    profiles1.profiles_changed();
    assert_eq!(next(), ("p2".to_owned(), vec!["p2".to_owned()]));
}

/// `apply` learns what was held before the lists were asked for, not what came while they were read.
#[test]
fn follow_directory_asks_what_is_held_before_it_reads() {
    let (mut profiles1, service) = Profiles1::new(&["p1"], &[]);
    let held = Arc::new(AtomicU32::new(1));
    let (send, answers) = channel();
    let held_back = profiles1.hold_guests();
    let now = held.clone();
    std::thread::spawn(move || {
        zbus::block_on(follow_directory(
            &service,
            "test",
            DEADLINE,
            true,
            || async { now.load(Ordering::SeqCst) },
            |before, _| {
                let _ = send.send(before);
                async {}
            },
        ))
    });
    profiles1.calls("ListGuests");
    held.store(2, Ordering::SeqCst);
    drop(held_back);
    assert_eq!(answers.recv_timeout(DEADLINE), Ok(1));
}
