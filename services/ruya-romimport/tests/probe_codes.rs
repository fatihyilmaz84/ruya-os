//! `scripts/vm-roms-probe.py romimport` (the client `vm-roms-check.sh import` runs as
//! ruya-gamedata) names the wire's codes with its own tables; they must be the crate's, or the VM
//! check would look for a name the helper never sends.

use std::path::PathBuf;

use ruya_romimport::problem::{Failure, Problem, Refusal};

/// The `N: "name",` lines of the probe's dict `name = {` ... `}`.
fn table(probe: &str, name: &str) -> Vec<(u8, String)> {
    let start = format!("{name} = {{");
    let body = probe
        .split_once(&start)
        .unwrap_or_else(|| panic!("the probe has no {name}"))
        .1;
    let body = body.split_once('}').expect("the table ends").0;
    body.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .map(|l| {
            let (code, text) = l.split_once(':').expect("N: \"name\",");
            let text = text.trim().trim_end_matches(',').trim_matches('"');
            (code.trim().parse().expect("a code"), text.to_owned())
        })
        .collect()
}

fn ours<T: Copy>(all: &[T], code: fn(T) -> u8, name: fn(T) -> &'static str) -> Vec<(u8, String)> {
    all.iter()
        .map(|v| (code(*v), name(*v).to_owned()))
        .collect()
}

#[test]
fn the_probes_tables_are_the_wires() {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../scripts/vm-roms-probe.py");
    let probe = std::fs::read_to_string(&path).expect("the probe");
    assert_eq!(
        table(&probe, "PROBLEMS"),
        ours(Problem::ALL, Problem::code, Problem::as_str)
    );
    assert_eq!(
        table(&probe, "FAILURES"),
        ours(Failure::ALL, Failure::code, Failure::as_str)
    );
    assert_eq!(
        table(&probe, "REFUSALS"),
        ours(Refusal::ALL, Refusal::code, Refusal::as_str)
    );
    // The probe speaks the wire's version (3 since ADR-048 A21.7 and A25).
    let version = format!("ROMIMPORT_VERSION = {}\n", ruya_romimport::wire::VERSION);
    assert!(
        probe.contains(&version),
        "the probe's ROMIMPORT_VERSION is not the wire's {}",
        ruya_romimport::wire::VERSION
    );
}
