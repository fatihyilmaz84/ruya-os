//! `ruya-platform` runs once, and a call that is not a start starts nothing (RUY-2270).

use ruya_contract_test::one_instance::{assert_one_instance, Service};

#[test]
fn it_runs_once_and_ends_when_the_bus_is_lost() {
    assert_one_instance(&Service {
        program: env!("CARGO_BIN_EXE_ruya-platform"),
        bus_name: "org.ruyaos.Platform1",
        env: |_| Vec::new(),
    });
}
