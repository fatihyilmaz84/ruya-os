//! The status strings of `api/dbus/org.ruyaos.GameData1.xml` (stable API).

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    InvalidArgument,
    NotFound,
    /// Planned with CancelJob (ADR-048 A12.2 point 1, RUY-1384); in the header already, because
    /// ruya-platform's manager door forwards it.
    NotAllowed,
    /// Delete, FixMatch, SetSystem, AddLocation, RemoveLocation: an import job or another change holds the collection (`Shared::try_job`). OpenEntry: a move writes its new place.
    Busy,
    /// Move: a game it would move is open (`marks.rs`).
    InUse,
    /// OpenEntry, Delete: the entry is on a drive that is not there (ADR-048 A42 point 7), or left meanwhile. Move: none of the games can be moved now.
    Unavailable,
    /// AddLocation: the drive's file system keeps no location.
    Unsupported,
    /// AddLocation: nothing can be written to the drive.
    ReadOnly,
    /// AddLocation: another drive that is plugged in has the location.
    Twin,
    /// AddLocation: the drive is full. Move: the target has not the room for all the games.
    NoSpace,
    /// AddLocation: the index holds as many locations as it may (`index::MAX_PLACES`).
    LimitReached,
    Failed,
}

impl Status {
    /// Every status, in the order of the XML header.
    pub const ALL: [Status; 13] = [
        Status::Ok,
        Status::InvalidArgument,
        Status::NotFound,
        Status::NotAllowed,
        Status::Busy,
        Status::InUse,
        Status::Unavailable,
        Status::Unsupported,
        Status::ReadOnly,
        Status::Twin,
        Status::NoSpace,
        Status::LimitReached,
        Status::Failed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::InvalidArgument => "invalid-argument",
            Status::NotFound => "not-found",
            Status::NotAllowed => "not-allowed",
            Status::Busy => "busy",
            Status::InUse => "in-use",
            Status::Unavailable => "unavailable",
            Status::Unsupported => "unsupported",
            Status::ReadOnly => "read-only",
            Status::Twin => "twin",
            Status::NoSpace => "no-space",
            Status::LimitReached => "limit-reached",
            Status::Failed => "failed",
        }
    }
}

#[cfg(test)]
mod tests {
    use super::Status;

    /// The header's list and `Status::ALL` agree, and neither writes a status twice.
    #[test]
    fn every_status_is_in_the_contract() {
        let xml = include_str!("../../../api/dbus/org.ruyaos.GameData1.xml");
        let known: Vec<&str> = Status::ALL.iter().map(|s| s.as_str()).collect();
        let drift = ruya_contract_test::status_drift(xml, &known);
        assert!(drift.is_empty(), "{}", drift.join("; "));
    }
}
