//! What the remotes said when they could last be read: each remote's apps with their branch and
//! sizes, and the updates of the installed apps. The catalogue is built from it, so a console that
//! starts before its network, or a remote that is away, still has the catalogue of the last good
//! read. Flatpak has no such memory: its cached list goes with every transaction (OSTree's prune).
//! Kept beside the job table (`last-read.json`).

use std::collections::BTreeMap;
use std::path::Path;

use ruya_jobs::table::StateFile;
use serde::{Deserialize, Serialize};

use crate::flatpak::{AvailableUpdate, InstalledApp, RemoteApp, RemoteInfo};
use crate::state::Kind;

/// The file's name, beside the job table.
pub const LAST_READ_FILE: &str = "last-read.json";

const FILE: Kind = Kind {
    name: LAST_READ_FILE,
    what: "ruya-store: last read of the remotes",
    format: 1,
    // Flathub's 3,600 apps are 0.3 MB.
    max_bytes: 16 * 1024 * 1024,
};

/// A newer commit of an installed app.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Update {
    update: AvailableUpdate,
    /// The commit that was installed then: over another one nothing is known.
    over: String,
}

/// What a remote listed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Listing {
    /// The remote's address then: at another one it is another source, though its name is the same.
    url: String,
    apps: Vec<RemoteApp>,
}

/// What the record says of a remote ([`LastRead::apps_of`]).
#[derive(Debug, PartialEq, Eq)]
pub enum Listed<'a> {
    /// The apps it offered when it could last be read.
    Apps(&'a [RemoteApp]),
    /// It could never be read.
    Never,
    /// Another source was read under its name, this one not yet.
    OfAnother,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LastRead {
    format: u64,
    /// By the remote's name; a remote that was never read is not in it.
    remotes: BTreeMap<String, Listing>,
    /// By app id; `None`: never read.
    updates: Option<BTreeMap<String, Update>>,
}

impl Default for LastRead {
    fn default() -> Self {
        LastRead {
            format: FILE.format,
            remotes: BTreeMap::new(),
            updates: None,
        }
    }
}

impl LastRead {
    /// The file beside the job table `jobs`, and what it holds: nothing without the file, and nothing
    /// from a damaged one, moved aside (`StateFile`): the next good read writes it anew.
    pub fn beside(jobs: &Path) -> (StateFile, Self) {
        FILE.beside(jobs)
    }

    pub fn save(&self, file: &StateFile) -> std::io::Result<()> {
        file.save(&serde_json::to_vec(self)?)
    }

    /// The names under which another source was read than the one that has the name in `remotes` now
    /// (none, or one at another address).
    pub fn not_of(&self, remotes: &[RemoteInfo]) -> Vec<String> {
        let same = |name: &str, url: &str| remotes.iter().any(|r| r.name == name && r.url == url);
        let gone = self.remotes.iter().filter(|(name, l)| !same(name, &l.url));
        gone.map(|(name, _)| name.clone()).collect()
    }

    /// Forgets the remotes whose names are not in `remotes`; whether one went. One at another address
    /// stays until the new source is read (`Listed::OfAnother`).
    pub fn keep_remotes(&mut self, remotes: &[RemoteInfo]) -> bool {
        let before = self.remotes.len();
        self.remotes
            .retain(|name, _| remotes.iter().any(|r| r.name == *name));
        self.remotes.len() != before
    }

    /// `remote` offers `apps`; whether that is news.
    pub fn listed(&mut self, remote: &RemoteInfo, apps: Vec<RemoteApp>) -> bool {
        if self.apps_of(&remote.name, &remote.url) == Listed::Apps(&apps) {
            return false;
        }
        let url = remote.url.clone();
        self.remotes
            .insert(remote.name.clone(), Listing { url, apps });
        true
    }

    /// What the remote `name` at the address `url` offered.
    pub fn apps_of(&self, name: &str, url: &str) -> Listed<'_> {
        match self.remotes.get(name) {
            None => Listed::Never,
            Some(listing) if listing.url == url => Listed::Apps(&listing.apps),
            Some(_) => Listed::OfAnother,
        }
    }

    /// The updates there are for `installed` (read before them); whether that is news.
    pub fn updates_read(
        &mut self,
        updates: Vec<AvailableUpdate>,
        installed: &[InstalledApp],
    ) -> bool {
        let known = updates.into_iter().filter_map(|update| {
            let app = installed.iter().find(|i| i.id == update.id)?;
            let over = app.commit.clone();
            Some((update.id.clone(), Update { update, over }))
        });
        let known = Some(known.collect());
        let news = self.updates != known;
        self.updates = known;
        news
    }

    /// Whether a newer commit than the one that is installed now is known.
    pub fn offers_update(&self, installed: &InstalledApp) -> bool {
        self.update_of(&installed.id)
            .is_some_and(|u| u.over == installed.commit)
    }

    /// Whether `commit` can still be the newest one of `id`: it is, or nothing is known.
    pub fn may_be_newest(&self, id: &str, commit: &str) -> bool {
        self.updates.is_none()
            || self
                .update_of(id)
                .is_some_and(|u| u.update.is_commit(commit))
    }

    fn update_of(&self, id: &str) -> Option<&Update> {
        self.updates.as_ref()?.get(id)
    }
}
