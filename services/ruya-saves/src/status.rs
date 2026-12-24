//! The status strings of `api/dbus/org.ruyaos.Saves1.xml` (stable API).

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    InvalidArgument,
    NotAllowed,
    NoProfile,
    Again,
    NotFound,
    Running,
    TooLarge,
    Unreadable,
    Interrupted,
    Busy,
    Failed,
}

impl Status {
    /// Every status, in the order of the XML header.
    pub const ALL: [Status; 12] = [
        Status::Ok,
        Status::InvalidArgument,
        Status::NotAllowed,
        Status::NoProfile,
        Status::Again,
        Status::NotFound,
        Status::Running,
        Status::TooLarge,
        Status::Unreadable,
        Status::Interrupted,
        Status::Busy,
        Status::Failed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::InvalidArgument => "invalid-argument",
            Status::NotAllowed => "not-allowed",
            Status::NoProfile => "no-profile",
            Status::Again => "again",
            Status::NotFound => "not-found",
            Status::Running => "running",
            Status::TooLarge => "too-large",
            Status::Unreadable => "unreadable",
            Status::Interrupted => "interrupted",
            Status::Busy => "busy",
            Status::Failed => "failed",
        }
    }

    /// The word of a call that was answered with `answer`.
    pub fn of<T>(answer: &Result<T, Status>) -> &'static str {
        answer.as_ref().err().unwrap_or(&Status::Ok).as_str()
    }
}

#[cfg(test)]
mod tests {
    use super::Status;

    /// The header's list and `Status::ALL` agree, and neither writes a status twice.
    #[test]
    fn every_status_is_in_the_contract() {
        let xml = include_str!("../../../api/dbus/org.ruyaos.Saves1.xml");
        let known: Vec<&str> = Status::ALL.iter().map(|s| s.as_str()).collect();
        let drift = ruya_contract_test::status_drift(xml, &known);
        assert!(drift.is_empty(), "{}", drift.join("; "));
    }
}
