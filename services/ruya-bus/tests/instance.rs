//! Two processes and one name, on a bus of the test's own (RUY-2270).

use std::pin::pin;
use std::time::Duration;

use futures_lite::future::{block_on, poll_once};
use ruya_bus::{Error, Instance};
use ruya_contract_test::bus::{Bus, DO_NOT_QUEUE};
use ruya_contract_test::pair::within_a_minute;
use zbus::connection::Builder;

const NAME: &str = "org.ruyaos.Test1";
const PATH: &str = "/org/ruyaos/Test1";

fn open(bus: &Bus) -> Result<Instance, Error> {
    let to = Builder::address(bus.address().as_str());
    within_a_minute(Instance::open(to, NAME))
}

struct Echo;

#[zbus::interface(name = "org.ruyaos.Test1")]
impl Echo {
    fn echo(&self, text: String) -> String {
        text
    }
}

#[test]
fn a_second_start_is_refused_before_it_asks_for_the_name() {
    let bus = Bus::start();
    let first = open(&bus).expect("the first start");
    block_on(first.take_name()).expect("the name is free");
    let second = open(&bus);
    assert!(matches!(second, Err(Error::AlreadyRunning(NAME))));
    assert_eq!(bus.asked_and_connected(), (1, 2));
    // It replaced nobody, nobody may replace it, and it never waits in a queue.
    assert_eq!(bus.owner(NAME).map(|o| o.flags), Some(DO_NOT_QUEUE));
}

#[test]
fn of_two_starts_at_the_same_moment_the_first_that_asks_keeps_the_name() {
    let bus = Bus::start();
    let (first, second) = (open(&bus).expect("free"), open(&bus).expect("still free"));
    block_on(first.take_name()).expect("the name is free");
    let owner = bus.owner(NAME);
    let refused = block_on(second.take_name());
    assert!(matches!(refused, Err(Error::AlreadyRunning(NAME))));
    assert_eq!(bus.owner(NAME), owner);
}

#[test]
fn a_service_whose_work_ended_serves_on_until_the_bus_is_lost() {
    let bus = Bus::start();
    let service = open(&bus).expect("free");
    let mut serving = pin!(service.until_lost(async {}));
    let ended = block_on(poll_once(serving.as_mut()));
    assert!(ended.is_none(), "its work's end ended it");
    bus.stop();
    let why = within_a_minute(serving);
    assert!(matches!(why, Error::Lost(NAME)), "{why}");
}

#[test]
fn two_objects_of_one_interface_at_one_path_are_an_error() {
    let bus = Bus::start();
    let service = open(&bus).expect("free");
    block_on(service.serve_at(PATH, Echo)).expect("served");
    let twice = block_on(service.serve_at(PATH, Echo));
    assert!(matches!(twice, Err(Error::Bus(_))));
}

/// RUY-2309: the bus hands the call a service was started for over together with the name. Before the first object is
/// served, too, there is an answer: the process listens since `open`, not since some task of `serve_at` ran, which
/// a test sees only now and then.
#[test]
fn the_call_a_service_is_started_for_is_answered() {
    let bus = Bus::start();
    let service = open(&bus).expect("free");
    let start = |path, interface| {
        let held = bus.hold_call(path, interface, "Echo");
        block_on(service.take_name()).expect("the name is free");
        let answer = held.recv_timeout(Duration::from_secs(10));
        block_on(service.connection().release_name(NAME)).expect("released");
        answer.expect("the call was lost: no answer")
    };
    let unknown = Err("org.freedesktop.DBus.Error.UnknownObject".to_owned());
    assert_eq!(start(PATH, NAME), unknown);
    // The object `open` itself has used is gone.
    assert_eq!(
        start("/org/ruyaos", "org.freedesktop.DBus.ObjectManager"),
        unknown
    );
    block_on(service.serve_at(PATH, Echo)).expect("served");
    assert_eq!(start(PATH, NAME), Ok("held".to_owned()));
}

/// RUY-2409 (RUSTSEC-2026-0724): one message with a header field the specification does not define must not end the
/// service's reading; a normal call after it is answered.
#[test]
fn a_message_with_an_unknown_header_field_does_not_cut_the_service_off() {
    let bus = Bus::start();
    let service = open(&bus).expect("free");
    block_on(service.serve_at(PATH, Echo)).expect("served");
    bus.ping_with_unknown_field();
    let held = bus.hold_call(PATH, NAME, "Echo");
    within_a_minute(service.take_name()).expect("the name is free");
    let answer = held.recv_timeout(Duration::from_secs(10));
    assert_eq!(
        answer.expect("the service is cut off: no answer"),
        Ok("held".to_owned())
    );
}
