//! The launcher's door client speaks the contract (RUY-1939): every call and signal it uses is a
//! member of `org.ruyaos.Platform1.Roms` in `api/dbus/org.ruyaos.Platform1.xml` with the shape
//! `door.rs` writes, the record keys it reads are the Entry record's, and every status word it
//! tells apart is one of the contract's.

use ruya_contract_test::{documented_statuses, parse, parse_records, read_contract};
use ruya_play_launch::door::{CALLS, INTERFACE, SIGNALS, STATUSES};

const FILE: &str = "org.ruyaos.Platform1.xml";

#[test]
fn every_call_and_signal_is_the_contracts() {
    let xml = read_contract(FILE);
    let interfaces = parse(&xml).expect("the contract parses");
    let roms = interfaces.get(INTERFACE).expect("the Roms interface");
    for (method, shape) in CALLS {
        assert_eq!(
            roms.get(&format!("method {method}")).map(String::as_str),
            Some(shape),
            "{method}"
        );
    }
    for (signal, shape) in SIGNALS {
        assert_eq!(
            roms.get(&format!("signal {signal}")).map(String::as_str),
            Some(shape),
            "{signal}"
        );
    }
}

#[test]
fn the_record_keys_it_reads_are_the_entry_records() {
    let xml = read_contract(FILE);
    let records = parse_records(&xml).expect("the records parse");
    let entry = records.get("Entry").expect("the Entry record");
    for (key, signature) in [
        ("id", "s"),
        ("system", "s"),
        ("hashes", "a{ss}"),
        ("members", "a(sta{ss})"),
    ] {
        let got = entry
            .get(key)
            .unwrap_or_else(|| panic!("Entry has no {key}"));
        assert_eq!(got.signature, signature, "{key}");
        assert!(!got.optional, "{key} is always there");
    }
}

#[test]
fn every_status_word_it_tells_apart_is_the_contracts() {
    let documented = documented_statuses(&read_contract(FILE));
    for word in STATUSES {
        assert!(
            documented.iter().any(|d| d == word),
            "{word} is not a status of {FILE}"
        );
    }
}
