//! `ruya-devices` runs once, and a call that is not a start starts nothing (RUY-2270).

use ruya_contract_test::one_instance::{assert_one_instance, Service};

#[test]
fn it_runs_once_and_ends_when_the_bus_is_lost() {
    assert_one_instance(&Service {
        program: env!("CARGO_BIN_EXE_ruya-devices"),
        bus_name: "org.ruyaos.Devices1",
        // Not by STATE_DIRECTORY: systemd separates several at `:`, which cuts a Windows path in two.
        env: |state| vec![("RUYA_DEVICES_FILE", state.join("audio.toml"))],
    });
}
