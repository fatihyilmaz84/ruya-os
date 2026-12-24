//! The player's jobs (Saves1's Job record): one table for the signed-in profile, in memory, with its waiting and running
//! jobs and the last finished ones.

use ruya_jobs::record::{Dict, JobRecord, State, STATUS_FAILED, STATUS_OK};
use ruya_saves_format::answer::Status as Word;
use zbus::zvariant::{OwnedValue, Str};

use crate::catalogue::{version_id, Game};

/// Jobs that may wait.
pub const MAX_QUEUED: usize = 32;
/// Finished jobs that are kept, the newest.
pub const KEEP_FINISHED: usize = 16;

/// What the player asked for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Keep,
    SetKept(bool),
    DeleteVersion,
}

impl Kind {
    fn word(self) -> &'static str {
        match self {
            Kind::Keep => "keep",
            Kind::SetKept(_) => "set-kept",
            Kind::DeleteVersion => "delete-version",
        }
    }
}

#[derive(Debug, Clone)]
pub struct Job {
    pub n: u64,
    pub kind: Kind,
    pub app: String,
    /// `None`: the version is damaged, so nobody knows whose it is.
    pub game: Option<Game>,
    /// The version's name in the store: what the job is about, or what `Keep` made.
    pub version: Option<String>,
    pub state: State,
    /// Why it failed.
    pub reason: Option<String>,
    pub started: i64,
    pub finished: i64,
}

impl Job {
    pub fn id(&self) -> String {
        format!("job-{}", self.n)
    }

    /// The Job record; `position` among the waiting ones, from 1 on.
    fn dict(&self, position: u32) -> Dict {
        let done = self.state == State::Finished;
        let status = match (done, &self.reason) {
            (false, _) => "",
            (true, None) => STATUS_OK,
            (true, Some(_)) => STATUS_FAILED,
        };
        let title = self.game.as_ref().and_then(|g| g.title.clone());
        let mut dict = JobRecord {
            id: self.id(),
            source: "saves",
            kind: self.kind.word(),
            app: self.app.clone(),
            title: title.unwrap_or_default(),
            state: self.state,
            status: status.to_owned(),
            reason: self.reason.clone().unwrap_or_default(),
            phase: "",
            percent: if status == STATUS_OK { 100 } else { 0 },
            bytes_done: 0,
            bytes_total: 0,
            rate_bps: 0,
            eta_s: 0,
            position,
            resumable: false,
            started: self.started,
            finished: self.finished,
            detail: None,
            path: None,
            import: None,
        }
        .dict();
        let text = |s: String| OwnedValue::from(Str::from(s));
        if let Some(game) = &self.game {
            dict.insert("game".to_owned(), text(game.id.clone()));
        }
        if let Some(version) = &self.version {
            dict.insert("version".to_owned(), text(version_id(&self.app, version)));
        }
        dict
    }
}

/// The word of the agent as a job's reason: one of those the contract lists.
pub fn reason(word: Word) -> &'static str {
    match word {
        Word::TooLarge => "too-large",
        Word::Unreadable => "unreadable",
        Word::Changed => "changed",
        Word::Damaged => "damaged",
        Word::NoSpace => "no-space",
        Word::KeptFull => "kept-full",
        Word::Empty | Word::NotFound => "not-found",
        Word::Unsupported => "unsupported",
        Word::TooMany => "too-many",
        Word::Interrupted => "interrupted",
        // SavesFull stops only what the console does by itself; the rest is no player's business.
        Word::Ok
        | Word::Unchanged
        | Word::SavesFull
        | Word::NoStore
        | Word::BadRequest
        | Word::Failed => "failed",
    }
}

#[derive(Debug, Default)]
pub struct Jobs {
    last: u64,
    /// Oldest first; finished ones among them.
    jobs: Vec<Job>,
}

impl Jobs {
    /// Adds a job; `None` when too many wait.
    pub fn add(
        &mut self,
        kind: Kind,
        app: &str,
        game: Option<Game>,
        version: Option<String>,
    ) -> Option<u64> {
        if self.waiting().count() >= MAX_QUEUED {
            return None;
        }
        self.last += 1;
        self.jobs.push(Job {
            n: self.last,
            kind,
            app: app.to_owned(),
            game,
            version,
            state: State::Queued,
            reason: None,
            started: 0,
            finished: 0,
        });
        Some(self.last)
    }

    pub fn waiting(&self) -> impl Iterator<Item = &Job> {
        self.jobs.iter().filter(|j| j.state == State::Queued)
    }

    pub fn get(&self, n: u64) -> Option<&Job> {
        self.jobs.iter().find(|j| j.n == n)
    }

    pub fn start(&mut self, n: u64, now: i64) {
        if let Some(job) = self.jobs.iter_mut().find(|j| j.n == n) {
            (job.state, job.started) = (State::Running, now);
        }
    }

    /// Ends a job: `Ok` with the version it is about, or why it failed.
    pub fn finish(&mut self, n: u64, how: Result<Option<String>, &str>, now: i64) {
        if let Some(job) = self.jobs.iter_mut().find(|j| j.n == n) {
            (job.state, job.finished) = (State::Finished, now);
            match how {
                Ok(version) => job.version = version.or(job.version.take()),
                Err(reason) => job.reason = Some(reason.to_owned()),
            }
        }
        let finished = |j: &Job| j.state == State::Finished;
        let count = self.jobs.iter().filter(|j| finished(j)).count();
        if count > KEEP_FINISHED {
            if let Some(oldest) = self.jobs.iter().position(finished) {
                self.jobs.remove(oldest);
            }
        }
    }

    pub fn dict(&self, n: u64) -> Option<Dict> {
        let place = self.waiting().position(|j| j.n == n);
        let place = place.map_or(0, |at| at as u32 + 1);
        self.get(n).map(|job| job.dict(place))
    }

    pub fn dicts(&self) -> Vec<Dict> {
        self.jobs.iter().filter_map(|j| self.dict(j.n)).collect()
    }
}
