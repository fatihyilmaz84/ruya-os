//! The store's view of an app (the `a{sv}` record of the contract) and the statuses.

pub use crate::appstream::Screenshot;

/// Status strings of the method replies (stable API, `api/dbus/org.ruyaos.Store1.xml`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Ok,
    UnknownApp,
    AlreadyInstalled,
    NotInstalled,
    NoUpdate,
    /// Install or Update of an app whose minimum API level is above this console's.
    Incompatible,
    Busy,
    /// The caller is not an admin and brought no admin's PIN for what needs one.
    Forbidden,
    /// Install or Update without an admin's approval while what the app asks for cannot be read.
    PermissionsUnknown,
    Invalid,
    /// A permission the console does not withdraw (WithdrawPermission, RestorePermission).
    NotWithdrawable,
    /// WithdrawPermission or RestorePermission of a key the sandbox floor withdraws (RUY-1504).
    ConsoleWithdrawn,
    /// Install, Update, Uninstall or Rollback of an installed `.play` app: `Play1` owns those (RUY-1244).
    PlayManaged,
    /// The job actions (PauseJob, ResumeJob, CancelJob, MoveJob): no job with that id.
    UnknownJob,
    /// A job action the job's state does not allow (pausing a finished job, ...).
    WrongState,
    /// PauseJob of a job that downloads nothing (remove, rollback).
    Unsupported,
    Failed,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Ok => "ok",
            Status::UnknownApp => "unknown-app",
            Status::AlreadyInstalled => "already-installed",
            Status::NotInstalled => "not-installed",
            Status::NoUpdate => "no-update",
            Status::Incompatible => "incompatible",
            Status::Busy => "busy",
            Status::Forbidden => "forbidden",
            Status::PermissionsUnknown => "permissions-unknown",
            Status::Invalid => "invalid",
            Status::NotWithdrawable => "not-withdrawable",
            Status::ConsoleWithdrawn => "console-withdrawn",
            Status::PlayManaged => "play-managed",
            Status::UnknownJob => "unknown-job",
            Status::WrongState => "wrong-state",
            Status::Unsupported => "unsupported",
            Status::Failed => "failed",
        }
    }
}

/// Statuses of the `JobFinished` signal.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum JobStatus {
    Ok,
    Failed,
    Network,
    Signature,
    MissingRuntime,
    DiskFull,
    /// The app asks for something this console does not give (`refused::RefusedFor`): trying
    /// again changes nothing.
    Refused,
    /// The version to deploy asks for a high-risk permission no admin approved (`JobInfo::approved`).
    Forbidden,
    /// CancelJob reached the job before Flatpak deployed anything.
    Cancelled,
}

impl JobStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            JobStatus::Ok => "ok",
            JobStatus::Failed => "failed",
            JobStatus::Network => "network",
            JobStatus::Signature => "signature",
            JobStatus::MissingRuntime => "missing-runtime",
            JobStatus::DiskFull => "disk-full",
            JobStatus::Refused => "refused",
            JobStatus::Forbidden => "forbidden",
            JobStatus::Cancelled => "cancelled",
        }
    }

    pub fn parse(text: &str) -> Option<Self> {
        Some(match text {
            "ok" => JobStatus::Ok,
            "failed" => JobStatus::Failed,
            "network" => JobStatus::Network,
            "signature" => JobStatus::Signature,
            "missing-runtime" => JobStatus::MissingRuntime,
            "disk-full" => JobStatus::DiskFull,
            "refused" => JobStatus::Refused,
            "forbidden" => JobStatus::Forbidden,
            "cancelled" => JobStatus::Cancelled,
            _ => return None,
        })
    }
}

/// One app of the catalogue. Empty strings mean "not known" (the contract allows "" for the art).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct App {
    pub id: String,
    pub name: String,
    pub summary: String,
    pub description: String,
    pub developer: String,
    /// "official" | "community" | "developer": the trust level of the remote it comes from.
    pub source: String,
    /// "full" | "partial" | "none"
    pub controller: String,
    /// "all" | "7+" | "12+" | "16+" | "18+", "" when the metadata has no rating.
    pub age_rating: String,
    /// The API level the app asks for (`x-ruya-min-api-level`), 0 when it names none.
    pub min_api_level: u32,
    /// `min_api_level` is not above this console's level. True for an app AppStream does not
    /// describe; the shell hides an incompatible app from the Store lists.
    pub compatible: bool,
    pub permissions: Vec<String>,
    /// Whether `permissions` (and in `get_app` `new_permissions`) are what an install or the update
    /// grants. False: nobody has read them, or the remote could not be read; they then say nothing.
    pub permissions_known: bool,
    /// What the available update adds to the installed version's permissions; only `get_app`
    /// fills it, empty without an update.
    pub new_permissions: Vec<String>,
    pub installed_size: u64,
    /// Bytes an install downloads, 0 unknown.
    pub download_size: u64,
    /// Newest release in the remote's AppStream, "" unknown.
    pub version: String,
    /// Unix seconds of that release, 0 unknown.
    pub release_date: i64,
    /// Plain text of that release's notes; `get_app` only.
    pub release_notes: String,
    /// Version flatpak reports for the installed app, "" unknown.
    pub installed_version: String,
    pub license: String,
    pub categories: Vec<String>,
    /// The systems the app plays (AppStream `x-ruya-systems` through `Systems::declared`): ids the
    /// systems file names, in the value's order, once each; empty without one (RUY-1685).
    pub systems: Vec<String>,
    /// `get_app` only.
    pub screenshots: Vec<Screenshot>,
    pub icon: String,
    pub tile: String,
    pub hero: String,
    pub installed: bool,
    pub update_available: bool,
    /// Whether a remote offers it (not part of the record).
    pub offered: bool,
    /// Where to install it from (not part of the record).
    pub remote: String,
    /// The branch the remote offers it in (`stable` first): what an install asks libflatpak for. ""
    /// when no remote has listed it: it is then not installed (`Store::install`).
    pub branch: String,
    /// The remote Flatpak says the installed app came from (`flatpak list`'s origin column), "" when
    /// it is not installed or the column was empty. Not part of the record; `is_play_managed` reads it.
    pub origin: String,
}

impl App {
    /// An app of the console's own `.play` remote: `Play1` installs, updates, rolls back and removes
    /// it, so the Store's mutations refuse it (RUY-1244). An installed app is judged by the origin
    /// Flatpak reports; one that is not installed by the remote that would install it, because
    /// `Play1.Remove` leaves the commit in that remote and the catalogue still offers it. An
    /// installed app with an unread origin is not `.play`: `play.*` is also a name Flathub may ship.
    pub fn is_play_managed(&self) -> bool {
        let from = if self.installed {
            &self.origin
        } else {
            &self.remote
        };
        from == ruya_flatpak::PLAY_REMOTE
    }

    /// Whose metadata says what the app's next version asks for: its id and the remote that brings it,
    /// the origin of an installed app (another remote may offer the same id), else the one offering it.
    pub fn permissions_key(&self) -> (String, String) {
        let from = if self.installed && !self.origin.is_empty() {
            &self.origin
        } else {
            &self.remote
        };
        (self.id.clone(), from.clone())
    }

    /// Name, summary or id contains the query, ignoring case. "" matches everything.
    pub fn matches(&self, query: &str) -> bool {
        let query = query.trim().to_lowercase();
        if query.is_empty() {
            return true;
        }
        [&self.name, &self.summary, &self.id]
            .iter()
            .any(|field| field.to_lowercase().contains(&query))
    }
}

/// A remote name as flatpak accepts it, and nothing that could be read as an option.
pub fn valid_remote_name(name: &str) -> bool {
    plain_word(name)
}

/// 1 to 64 of `[A-Za-z0-9._-]`, starting with a letter or digit: remote names and branches.
fn plain_word(word: &str) -> bool {
    !word.is_empty()
        && word.len() <= 64
        && word.starts_with(|c: char| c.is_ascii_alphanumeric())
        && word
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '_' || c == '-')
}

/// A Flatpak branch ("stable", "beta", "23.08"): what a ref's last part may be, nothing that could
/// be read as an option or a path.
pub fn valid_branch(branch: &str) -> bool {
    plain_word(branch)
}

/// A commit id as `flatpak update --commit` takes it.
pub fn valid_commit(commit: &str) -> bool {
    (6..=64).contains(&commit.len()) && commit.chars().all(|c| c.is_ascii_hexdigit())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn app() -> App {
        App {
            id: "org.example.Racer".into(),
            name: "Turbo Racer".into(),
            summary: "Drive fast".into(),
            ..App::default()
        }
    }

    #[test]
    fn search_matches_name_summary_and_id_ignoring_case() {
        let a = app();
        assert!(a.matches("turbo"));
        assert!(a.matches("DRIVE"));
        assert!(a.matches("example.racer"));
        assert!(a.matches(""));
        assert!(a.matches("  "));
        assert!(!a.matches("puzzle"));
    }

    #[test]
    fn remote_names_and_commits() {
        assert!(valid_remote_name("ruyaos-beta"));
        assert!(!valid_remote_name("-oops"));
        assert!(!valid_remote_name("a b"));
        assert!(!valid_remote_name(""));
        assert!(valid_commit("0a1b2c3d4e5f"));
        assert!(!valid_commit("abc"));
        assert!(!valid_commit("--user"));
        assert!(!valid_commit("zzzzzzzz"));
    }
}
