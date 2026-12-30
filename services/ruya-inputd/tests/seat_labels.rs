//! RUY-2299: a game learns its players from what the virtual pads say, through the SDK's `ruya-input`. The
//! words are written twice, here in Rust and there in C: both are tested against `sdk/tests/seats.txt`.

use ruya_contract_test::unit_files::repo_file;
use ruya_inputd::dualsense::IDS;
use ruya_inputd::matched::Address;
use ruya_inputd::pad::{PAD_PHYS_PREFIX, VIRTUAL_BUS_USB};
use ruya_inputd::seats::SEATS;

/// The last count an address has room for.
const LAST_COUNT: u32 = 0x00ff_ffff;

#[test]
fn the_virtual_pads_say_their_seat_in_the_words_that_the_sdk_reads() {
    let file = repo_file("sdk/tests/seats.txt");
    let known: Vec<&str> = file.lines().filter(|l| !l.starts_with('#')).collect();
    let written: Vec<String> = (1..=SEATS)
        .flat_map(|seat| {
            let dualsense = |count| {
                let address = Address::made(seat, count);
                let vendor = IDS.vendor;
                format!("{seat} uniq {VIRTUAL_BUS_USB:04x}:{vendor:04x} {address}")
            };
            [
                format!("{seat} phys {PAD_PHYS_PREFIX}{seat}"),
                dualsense(1),
                dualsense(LAST_COUNT),
            ]
        })
        .collect();
    assert_eq!(
        written, known,
        "the SDK reads other words than ruya-inputd writes: change both, and seats.txt"
    );
}
