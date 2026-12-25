//! `ruya-inputd` runs once, and a call that is not a start starts nothing (RUY-2270).

use std::time::Duration;

use futures_lite::future::block_on;
use ruya_bus::{Error, Instance};
use ruya_contract_test::bus::Bus;
use ruya_contract_test::one_instance::{assert_one_instance, Service};
use ruya_contract_test::pair::within_a_minute;
use ruya_inputd::dbus::{first_look, Look, BUS_NAME};
use zbus::connection::Builder;

const INPUTD: Service = Service {
    program: env!("CARGO_BIN_EXE_ruya-inputd"),
    bus_name: BUS_NAME,
    env: |_| Vec::new(),
};

#[test]
fn it_runs_once_and_ends_when_the_bus_is_lost() {
    assert_one_instance(&INPUTD);
}

fn look(bus: &Bus) -> Look {
    let address = bus.address();
    Box::pin(async move { Instance::open(Builder::address(address.as_str())?, BUS_NAME).await })
}

#[test]
fn a_silent_bus_holds_the_start_up_no_longer_than_the_limit_and_its_late_answer_still_refuses() {
    let bus = Bus::start();
    let first = within_a_minute(look(&bus)).expect("the first start");
    block_on(first.take_name()).expect("the name is free");

    let silence = bus.silence();
    let second = within_a_minute(first_look(look(&bus), Duration::from_millis(50)));
    let Err(goes_on) = second else {
        panic!("a silent bus answered");
    };
    drop(silence);
    let found = within_a_minute(goes_on);
    assert!(matches!(found, Err(Error::AlreadyRunning(BUS_NAME))));

    // A bus that answers in time refuses at once.
    let third = within_a_minute(first_look(look(&bus), Duration::from_secs(30)));
    assert!(matches!(third, Ok(Err(Error::AlreadyRunning(BUS_NAME)))));
}

#[cfg(target_os = "linux")]
#[test]
fn it_goes_on_when_the_bus_takes_the_connection_and_says_nothing() {
    let says = "the bus does not answer; the navigation keys start without it";
    ruya_contract_test::one_instance::assert_goes_on_without_the_bus(&INPUTD, says);
}
