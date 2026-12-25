//! `ruya-saves` runs once, and a call that is not a start starts nothing (RUY-2270).

use ruya_contract_test::one_instance::{assert_one_instance, Service};

const SAVES: Service = Service {
    program: env!("CARGO_BIN_EXE_ruya-saves"),
    bus_name: "org.ruyaos.Saves1",
    env: |_| Vec::new(),
};

#[test]
fn it_runs_once_and_ends_when_the_bus_is_lost() {
    assert_one_instance(&SAVES);
}

#[cfg(target_os = "linux")]
#[test]
fn a_stop_ends_it_in_order_and_in_time() {
    ruya_contract_test::one_instance::assert_ends_on_sigterm(&SAVES);
}
