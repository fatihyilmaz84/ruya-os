//! The records (`a{sv}`) the manager and ROM doors pass on from another service: every one is rebuilt
//! from a table of its keys and their signatures ([`served_record`], ADR-048 A12.2 point 2), so that a
//! key the contract does not name never reaches an app.

use std::collections::BTreeMap;

/// A record another service serves (`a{sv}`), its values as the client reads them.
pub type Record<V> = BTreeMap<String, V>;

/// What the doors read of a forwarded record's value: its D-Bus signature (a key of the wrong
/// type is dropped) and the text of a string; the one value the door adds itself, a job's
/// `mine` (A12.2 point 1); and a copy, for a job record served to recipients of two profiles
/// (`roms_manage::Follower`; `None` when it cannot be copied, then that key is left out).
pub trait RecordValue: Send + Sized {
    fn signature(&self) -> String;
    fn text(&self) -> Option<&str>;
    fn boolean(b: bool) -> Self;
    fn duplicate(&self) -> Option<Self>;
}

/// A served record's table: each key with its D-Bus signature. The ROM doors' records are flat: none of their
/// tables holds an `a{sv}` or `aa{sv}` value (A12.2 point 2). A saved version has one list of records, which the
/// saves door rebuilds from a table of its own (`saves_manage::served_version`).
pub type Table = &'static [(&'static str, &'static str)];

/// The record `record` as the door serves it: only the keys of `table`, each with its signature
/// there; every other key, and a key of another signature, is dropped (A12.2 point 2). Every
/// door builds each forwarded record with it, so another service's bug that served a `path` reaches no
/// app.
pub fn served_record<V, R>(table: Table, record: impl IntoIterator<Item = (String, V)>) -> R
where
    V: RecordValue,
    R: FromIterator<(String, V)>,
{
    record
        .into_iter()
        .filter(|(key, value)| {
            table
                .iter()
                .any(|(k, sig)| k == key && value.signature() == *sig)
        })
        .collect()
}

/// Each of `records` rebuilt from `table` ([`served_record`]).
pub fn served_all<V: RecordValue>(table: Table, records: Vec<Record<V>>) -> Vec<Record<V>> {
    records
        .into_iter()
        .map(|record| served_record(table, record))
        .collect()
}

/// `record` with every value copied ([`RecordValue::duplicate`]; a value that cannot be copied is
/// left out).
pub fn copy_of<V: RecordValue>(record: &Record<V>) -> Record<V> {
    record
        .iter()
        .filter_map(|(k, v)| Some((k.clone(), v.duplicate()?)))
        .collect()
}
