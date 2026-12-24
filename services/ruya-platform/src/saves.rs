//! The saves door's view of `org.ruyaos.Saves1` (internal; ADR-067): the seven methods of it that
//! ruya-platform may call (its `method_callers` allow-list), as a trait, so that the pure tests and the
//! developer mock answer it too. The bus client is `saves_manage_dbus.rs`. Every method names the
//! profile it means: the one the door identified its caller as, never an argument of the app's.

use std::future::Future;

use zbus::zvariant::OwnedValue;

use crate::record::Record;

/// A record Saves1 or the door serves, as the bus carries it.
pub type SavesRecord = Record<OwnedValue>;

/// Saves1's status strings, the ones its header lists (`api/dbus/org.ruyaos.Saves1.xml`). A status the
/// client does not know, or a call that failed on the bus, is `Failed`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SavesStatus {
    Ok,
    InvalidArgument,
    NotAllowed,
    /// The profile named is not the one signed in: a switch came in between.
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

impl SavesStatus {
    /// Every status, in the order of Saves1's header.
    pub const ALL: [SavesStatus; 12] = [
        SavesStatus::Ok,
        SavesStatus::InvalidArgument,
        SavesStatus::NotAllowed,
        SavesStatus::NoProfile,
        SavesStatus::Again,
        SavesStatus::NotFound,
        SavesStatus::Running,
        SavesStatus::TooLarge,
        SavesStatus::Unreadable,
        SavesStatus::Interrupted,
        SavesStatus::Busy,
        SavesStatus::Failed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            SavesStatus::Ok => "ok",
            SavesStatus::InvalidArgument => "invalid-argument",
            SavesStatus::NotAllowed => "not-allowed",
            SavesStatus::NoProfile => "no-profile",
            SavesStatus::Again => "again",
            SavesStatus::NotFound => "not-found",
            SavesStatus::Running => "running",
            SavesStatus::TooLarge => "too-large",
            SavesStatus::Unreadable => "unreadable",
            SavesStatus::Interrupted => "interrupted",
            SavesStatus::Busy => "busy",
            SavesStatus::Failed => "failed",
        }
    }

    /// The status Saves1 answered; an unknown string is `Failed` (fail closed).
    pub fn parse(status: &str) -> SavesStatus {
        SavesStatus::ALL
            .into_iter()
            .find(|s| s.as_str() == status)
            .unwrap_or(SavesStatus::Failed)
    }
}

/// `ListGames`' answer: a page of `games`, how many there are, every app and the summary.
#[derive(Debug, Default, PartialEq)]
pub struct Games {
    pub total: u32,
    pub games: Vec<SavesRecord>,
    pub apps: Vec<SavesRecord>,
    pub summary: SavesRecord,
}

/// A page of slots or versions, and how many there are.
#[derive(Debug, Default, PartialEq)]
pub struct Page {
    pub total: u32,
    pub records: Vec<SavesRecord>,
}

/// The methods of Saves1 the door forwards. Each answers its value, else the status it gave (never `Ok`).
/// Not here: `DeleteVersion`, which cannot be undone and is the shell's, after its card.
pub trait Saves: Send + Sync {
    fn list_games(
        &self,
        profile: &str,
        offset: u32,
        limit: u32,
    ) -> impl Future<Output = Result<Games, SavesStatus>> + Send;

    fn list_slots(
        &self,
        profile: &str,
        game: &str,
        offset: u32,
        limit: u32,
    ) -> impl Future<Output = Result<Page, SavesStatus>> + Send;

    fn list_versions(
        &self,
        profile: &str,
        game: &str,
        offset: u32,
        limit: u32,
    ) -> impl Future<Output = Result<Page, SavesStatus>> + Send;

    fn list_damaged(
        &self,
        profile: &str,
        app: &str,
        offset: u32,
        limit: u32,
    ) -> impl Future<Output = Result<Page, SavesStatus>> + Send;

    fn list_jobs(
        &self,
        profile: &str,
    ) -> impl Future<Output = Result<Vec<SavesRecord>, SavesStatus>> + Send;

    /// The job's id.
    fn keep(
        &self,
        profile: &str,
        game: &str,
    ) -> impl Future<Output = Result<String, SavesStatus>> + Send;

    /// The job's id.
    fn set_kept(
        &self,
        profile: &str,
        version: &str,
        kept: bool,
    ) -> impl Future<Output = Result<String, SavesStatus>> + Send;
}

#[cfg(test)]
mod tests {
    use super::SavesStatus;

    #[test]
    fn every_status_is_in_saves1s_contract() {
        let xml = include_str!("../../../api/dbus/org.ruyaos.Saves1.xml");
        let known: Vec<&str> = SavesStatus::ALL.iter().map(|s| s.as_str()).collect();
        let drift = ruya_contract_test::status_drift(xml, &known);
        assert!(drift.is_empty(), "{}", drift.join("; "));
        for status in SavesStatus::ALL {
            assert_eq!(SavesStatus::parse(status.as_str()), status);
        }
        assert_eq!(SavesStatus::parse("saved"), SavesStatus::Failed);
    }
}
