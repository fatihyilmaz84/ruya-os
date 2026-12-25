//! The status strings of `api/dbus/org.ruyaos.Platform1.xml` (stable API).

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    NotAnApp,
    NotAllowed,
    RateLimited,
    InvalidArgument,
    LimitReached,
    TooManyHeld,
    NotRegistered,
    Saved,
    Timeout,
    Cancelled,
    Busy,
    NotFound,
    /// OpenRom: the set has more members than the app's connection takes fds (ADR-048 A34).
    TooManyFds,
    /// ManageResponse of Play: no installed app plays the entry (ADR-048 A31).
    NoApp,
    Unavailable,
    /// ManageResponse of Move: nothing can be written to the target (ADR-048 A42.1).
    ReadOnly,
    /// Keep: the app runs, is paused or starts.
    Running,
    TooLarge,
    Unreadable,
    /// Keep, SetKept: a restore or delete of the app was cut off.
    Interrupted,
    Failed,
}

impl Status {
    /// Every status, in the order of the XML header.
    pub const ALL: [Status; 22] = [
        Status::Ok,
        Status::NotAnApp,
        Status::NotAllowed,
        Status::RateLimited,
        Status::InvalidArgument,
        Status::LimitReached,
        Status::TooManyHeld,
        Status::NotRegistered,
        Status::Saved,
        Status::Timeout,
        Status::Cancelled,
        Status::Busy,
        Status::NotFound,
        Status::TooManyFds,
        Status::NoApp,
        Status::Unavailable,
        Status::ReadOnly,
        Status::Running,
        Status::TooLarge,
        Status::Unreadable,
        Status::Interrupted,
        Status::Failed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::NotAnApp => "not-an-app",
            Status::NotAllowed => "not-allowed",
            Status::RateLimited => "rate-limited",
            Status::InvalidArgument => "invalid-argument",
            Status::LimitReached => "limit-reached",
            Status::TooManyHeld => "too-many-held",
            Status::NotRegistered => "not-registered",
            Status::Saved => "saved",
            Status::Timeout => "timeout",
            Status::Cancelled => "cancelled",
            Status::Busy => "busy",
            Status::NotFound => "not-found",
            Status::TooManyFds => "too-many-fds",
            Status::NoApp => "no-app",
            Status::Unavailable => "unavailable",
            Status::ReadOnly => "read-only",
            Status::Running => "running",
            Status::TooLarge => "too-large",
            Status::Unreadable => "unreadable",
            Status::Interrupted => "interrupted",
            Status::Failed => "failed",
        }
    }
}

#[cfg(test)]
mod tests {
    use super::Status;

    /// The header's list and `Status::ALL` agree, each status once and in the same order (the
    /// reader and its own tests are `ruya_contract_test::status_drift`'s, RUY-1153).
    #[test]
    fn every_status_is_in_the_contract() {
        let xml = include_str!("../../../api/dbus/org.ruyaos.Platform1.xml");
        let known: Vec<&str> = Status::ALL.iter().map(|s| s.as_str()).collect();
        let drift = ruya_contract_test::status_drift(xml, &known);
        assert!(drift.is_empty(), "{}", drift.join("; "));
    }
}
