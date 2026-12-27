//! The served ADR-026 v2 job record (RUY-1312): the one place that knows its keys, their D-Bus
//! types and the `a{sv}` they make (`Store1`'s `ListJobs` and `JobChanged`, `Play1`'s and
//! `Update1`'s `GetDownloadJob` and `JobChanged`; the contracts' "Job record (a{sv})" blocks).
//!
//! What a service keeps: its queue and its own job type, its kind and phase words (handed over as
//! `&'static str`), its extra status words, and its title rule. Each builds a [`JobRecord`] in its
//! `to_record()` and serves [`JobRecord::dict`].

use std::collections::BTreeMap;

use zbus::{OwnedVariant, Str};

/// `status` of a job that did what it was asked.
pub const STATUS_OK: &str = "ok";
/// `status` of a job that failed for a reason the service has no own word for.
pub const STATUS_FAILED: &str = "failed";
/// `status` of a job a cancel reached in time.
pub const STATUS_CANCELLED: &str = "cancelled";

/// `reason` of a job paused by the download policy while an app runs (RUY-31), not by the player.
pub const REASON_PLAYING: &str = "playing";
/// `reason` of a job the service stopped under while it was queued or running (it is finished,
/// `failed`).
pub const REASON_INTERRUPTED: &str = "interrupted";

/// The kind of an import of a drive's ROMs into the collection (ruya-gamedata's `Import`, RUY-1384).
pub const ROM_IMPORT: &str = "rom-import";
/// The kind of a move of entries between locations (its `Move`, RUY-2277).
pub const ROM_MOVE: &str = "rom-move";
/// The kind of a check of the games that are on a drive already (its `AddLocation`, RUY-2289).
pub const ROM_CHECK: &str = "rom-check";
/// The kinds of the ROM collection's jobs (ruya-gamedata's), the only ones the ROM Manager sees.
pub const ROM_JOB_KINDS: &[&str] = &[ROM_IMPORT, ROM_MOVE, ROM_CHECK];

/// The key of [`ROM_JOB_KEYS`] that ruya-gamedata never serves: the manager door computes it per
/// recipient from the job's owner (ADR-048 A12.2 point 1).
pub const ROM_JOB_MINE: &str = "mine";

/// The ROM Manager's job record (ADR-048 A12.1 point 5, A12.2 point 1): the one allow-list of keys,
/// each with its signature, that ruya-platform's manager door rebuilds every record from. The
/// common keys a sandboxed app may see, a ROM job's own ([`RomJobPart`]), and `mine` (b,
/// the recipient's profile started the job), which the door adds; GameData1's own record is these keys without `mine`
/// ([`gamedata_job_keys`], [`JobRecord::gamedata_dict`]). Never `source`, `app`, `position`,
/// `detail` (free text), `path` or a profile id.
pub const ROM_JOB_KEYS: &[(&str, &str)] = &[
    ("id", "s"),
    ("kind", "s"),
    ("title", "s"),
    ("location", "s"),
    ("state", "s"),
    ("status", "s"),
    ("reason", "s"),
    ("phase", "s"),
    ("percent", "u"),
    ("bytes_done", "t"),
    ("bytes_total", "t"),
    ("rate_bps", "t"),
    ("eta_s", "u"),
    ("started", "x"),
    ("finished", "x"),
    ("added", "u"),
    ("bytes_added", "t"),
    ("duplicates", "u"),
    ("not_games", "u"),
    ("problems", "u"),
    ("moved", "u"),
    ("bytes_moved", "t"),
    (ROM_JOB_MINE, "b"),
];

/// The key of a GameData1 record that [`ROM_JOB_KEYS`] has not: where a move's games come from
/// ([`RomJobPart::from`]) is for the console's own screens.
pub const ROM_JOB_FROM: &str = "from";

/// The keys of GameData1's job record (`ListJobs`, `JobChanged`): [`ROM_JOB_KEYS`] without
/// [`ROM_JOB_MINE`] and with [`ROM_JOB_FROM`], each with its signature (ADR-048 A12.2 point 1: a GameData1
/// record carries neither the owner nor `mine`).
pub fn gamedata_job_keys() -> impl Iterator<Item = (&'static str, &'static str)> {
    ROM_JOB_KEYS
        .iter()
        .copied()
        .filter(|(key, _)| *key != ROM_JOB_MINE)
        .chain([(ROM_JOB_FROM, "s")])
}

/// Where a job is (`state`). Each service uses the states it has: Play's jobs never pause, the
/// OS image job is never queued.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    /// Waiting for its turn (`position` says where).
    Queued,
    Running,
    /// Stopped; it runs again after a resume.
    Paused,
    /// Done; `status` says how.
    Finished,
}

impl State {
    /// The contract's word.
    pub fn as_str(self) -> &'static str {
        match self {
            State::Queued => "queued",
            State::Running => "running",
            State::Paused => "paused",
            State::Finished => "finished",
        }
    }

    /// The state named `word` (as [`State::as_str`] writes it).
    pub fn parse(word: &str) -> Option<State> {
        [
            State::Queued,
            State::Running,
            State::Paused,
            State::Finished,
        ]
        .into_iter()
        .find(|s| s.as_str() == word)
    }
}

/// What a job of [`ROM_JOB_KINDS`] did, in games and files (ADR-048 A21 point 3): counts only, never a
/// name. All 0 while it runs, final once it has finished, however it ended; what the other kind does is
/// 0 too.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct RomCounts {
    /// The entries it added to the collection.
    pub added: u32,
    /// The bytes of their files.
    pub bytes_added: u64,
    /// The entries that were there already.
    pub duplicates: u32,
    /// The files that are not games.
    pub not_games: u32,
    /// Everything else it refused.
    pub problems: u32,
    /// The entries a move put at their new location.
    pub moved: u32,
    /// The bytes of their files.
    pub bytes_moved: u64,
}

/// What a record of one of [`ROM_JOB_KINDS`] has beside the common keys.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct RomJobPart {
    /// Where its games go: `internal`, or the id of the location on a drive (opaque, never a path).
    pub location: String,
    /// Where a move's games come from, in the same words; "" for several places, and for the other kinds.
    pub from: String,
    pub counts: RomCounts,
}

/// The served record: the keys every service serves, then the extras one service adds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JobRecord {
    pub id: String,
    /// The service: "store", "play", "update".
    pub source: &'static str,
    /// The service's kind word.
    pub kind: &'static str,
    /// The app id, "" for the OS image.
    pub app: String,
    /// What the job is about, by the service's own title rule.
    pub title: String,
    pub state: State,
    /// "" unless finished, then a `STATUS_*` or the service's own word.
    pub status: String,
    /// "", a `REASON_*` or the service's own word.
    pub reason: String,
    /// The service's phase word ("" for none).
    pub phase: &'static str,
    /// 0-100.
    pub percent: u32,
    pub bytes_done: u64,
    /// 0 = unknown.
    pub bytes_total: u64,
    /// 0 = unknown.
    pub rate_bps: u64,
    /// 0 = unknown.
    pub eta_s: u32,
    /// 1-based among the queued jobs, 0 otherwise.
    pub position: u32,
    /// The job can be paused.
    pub resumable: bool,
    /// Unix seconds; 0 = not yet.
    pub started: i64,
    pub finished: i64,
    /// Store: why Flatpak failed the job, in its words ("" otherwise). Served when `Some`.
    pub detail: Option<String>,
    /// Play: the package path of an install ("" otherwise). Served when `Some`.
    pub path: Option<String>,
    /// GameData: where the games go and what the job did. Its keys are served when `Some`.
    pub rom: Option<RomJobPart>,
}

/// An `a{sv}` with sorted keys: replies (and busctl output, logs) read the same every time.
/// Clients must not rely on the order: a{sv} has none.
pub type Dict = BTreeMap<String, OwnedVariant>;

fn text(s: &str) -> OwnedVariant {
    OwnedVariant::from(Str::from(s.to_owned()))
}

impl JobRecord {
    /// The record as it goes on the wire: every common key always, an extra when it is `Some`.
    pub fn dict(&self) -> Dict {
        let mut d = Dict::new();
        let mut put = |key: &str, value: OwnedVariant| {
            d.insert(key.to_owned(), value);
        };
        put("id", text(&self.id));
        put("source", text(self.source));
        put("kind", text(self.kind));
        put("app", text(&self.app));
        put("title", text(&self.title));
        put("state", text(self.state.as_str()));
        put("status", text(&self.status));
        put("reason", text(&self.reason));
        put("phase", text(self.phase));
        put("percent", OwnedVariant::from(self.percent));
        put("bytes_done", OwnedVariant::from(self.bytes_done));
        put("bytes_total", OwnedVariant::from(self.bytes_total));
        put("rate_bps", OwnedVariant::from(self.rate_bps));
        put("eta_s", OwnedVariant::from(self.eta_s));
        put("position", OwnedVariant::from(self.position));
        put("resumable", OwnedVariant::from(self.resumable));
        put("started", OwnedVariant::from(self.started));
        put("finished", OwnedVariant::from(self.finished));
        if let Some(detail) = &self.detail {
            put("detail", text(detail));
        }
        if let Some(path) = &self.path {
            put("path", text(path));
        }
        if let Some(RomJobPart {
            location,
            from,
            counts,
        }) = &self.rom
        {
            put("location", text(location));
            put(ROM_JOB_FROM, text(from));
            put("added", OwnedVariant::from(counts.added));
            put("bytes_added", OwnedVariant::from(counts.bytes_added));
            put("duplicates", OwnedVariant::from(counts.duplicates));
            put("not_games", OwnedVariant::from(counts.not_games));
            put("problems", OwnedVariant::from(counts.problems));
            put("moved", OwnedVariant::from(counts.moved));
            put("bytes_moved", OwnedVariant::from(counts.bytes_moved));
        }
        d
    }

    /// The record as GameData1 serves it (`ListJobs`, `JobChanged`): [`Self::dict`] with only the
    /// keys of [`gamedata_job_keys`] (their signatures are [`Self::dict`]'s, which the test
    /// `the_gamedata_record_is_the_rom_keys_without_mine_and_with_from` holds to the allow-list's).
    pub fn gamedata_dict(&self) -> Dict {
        self.dict()
            .into_iter()
            .filter(|(key, _)| gamedata_job_keys().any(|(k, _)| k == key))
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zbus::Variant;

    fn record() -> JobRecord {
        JobRecord {
            id: "job-1".to_owned(),
            source: "store",
            kind: "install",
            app: "org.example.Racer".to_owned(),
            title: "Racer".to_owned(),
            state: State::Running,
            status: String::new(),
            reason: String::new(),
            phase: "download",
            percent: 40,
            bytes_done: 4,
            bytes_total: 10,
            rate_bps: 2,
            eta_s: 3,
            position: 0,
            resumable: true,
            started: 100,
            finished: 0,
            detail: None,
            path: None,
            rom: None,
        }
    }

    #[test]
    fn the_dict_has_every_common_key_with_its_type() {
        let d = record().dict();
        let sigs: Vec<String> = d
            .iter()
            .map(|(k, v)| format!("{k}:{}", v.value_signature()))
            .collect();
        assert_eq!(
            sigs,
            [
                "app:s",
                "bytes_done:t",
                "bytes_total:t",
                "eta_s:u",
                "finished:x",
                "id:s",
                "kind:s",
                "percent:u",
                "phase:s",
                "position:u",
                "rate_bps:t",
                "reason:s",
                "resumable:b",
                "source:s",
                "started:x",
                "state:s",
                "status:s",
                "title:s",
            ]
        );
        assert_eq!(&*d["state"], &Variant::from("running"));
        assert_eq!(&*d["rate_bps"], &Variant::from(2u64));
    }

    /// The ROM Manager's keys are common keys of the served record and a ROM job's own with the
    /// same signature, apart from `mine`, which the manager door adds; no other extra is among them.
    #[test]
    fn the_rom_job_keys_are_common_keys_the_counts_and_mine() {
        let mut r = record();
        r.rom = Some(RomJobPart::default());
        r.detail = Some(String::new());
        r.path = Some(String::new());
        let d = r.dict();
        for (key, sig) in ROM_JOB_KEYS {
            if *key == "mine" {
                assert!(!d.contains_key(*key));
                assert_eq!(*sig, "b");
            } else {
                assert_eq!(d[*key].value_signature().to_string(), *sig, "{key}");
            }
        }
        for never in ["source", "app", "position", "detail", "path", ROM_JOB_FROM] {
            assert!(d.contains_key(never), "{never}: the record has it");
            assert!(ROM_JOB_KEYS.iter().all(|(k, _)| *k != never), "{never}");
        }
    }

    /// GameData1's record is the ROM Manager's keys without `mine` and with `from`, each with its
    /// signature, and no extra or other common key, whatever the record holds.
    #[test]
    fn the_gamedata_record_is_the_rom_keys_without_mine_and_with_from() {
        let mut r = record();
        r.detail = Some("why".to_owned());
        r.path = Some("/run/media/x".to_owned());
        r.rom = Some(RomJobPart::default());
        let d = r.gamedata_dict();
        let served: Vec<(String, String)> = d
            .iter()
            .map(|(k, v)| (k.clone(), v.value_signature().to_string()))
            .collect();
        let mut want: Vec<(String, String)> = ROM_JOB_KEYS
            .iter()
            .filter(|(k, _)| *k != ROM_JOB_MINE)
            .chain(&[("from", "s")])
            .map(|(k, s)| ((*k).to_owned(), (*s).to_owned()))
            .collect();
        want.sort();
        assert_eq!(served, want);
        assert_eq!(gamedata_job_keys().count(), ROM_JOB_KEYS.len());
        assert_eq!(ROM_JOB_KINDS, ["rom-import", "rom-move", "rom-check"]);
    }

    #[test]
    fn an_extra_is_served_only_when_set() {
        let mut r = record();
        r.detail = Some(String::new());
        r.path = Some("/run/media/x.play".to_owned());
        let d = r.dict();
        assert_eq!(d.len(), 20);
        assert_eq!(&*d["detail"], &Variant::from(""));
        assert_eq!(&*d["path"], &Variant::from("/run/media/x.play"));
        r.rom = Some(RomJobPart {
            location: "internal".to_owned(),
            from: "ab".repeat(16),
            counts: RomCounts {
                added: 1,
                bytes_added: 5,
                duplicates: 2,
                not_games: 3,
                problems: 4,
                moved: 6,
                bytes_moved: 7,
            },
        });
        let d = r.dict();
        assert_eq!(d.len(), 29);
        assert_eq!(&*d["location"], &Variant::from("internal"));
        assert_eq!(&*d["from"], &Variant::from("ab".repeat(16)));
        assert_eq!(&*d["bytes_added"], &Variant::from(5u64));
        assert_eq!(&*d["bytes_moved"], &Variant::from(7u64));
        for (key, n) in [
            ("added", 1u32),
            ("duplicates", 2),
            ("not_games", 3),
            ("problems", 4),
            ("moved", 6),
        ] {
            assert_eq!(&*d[key], &Variant::from(n), "{key}");
        }
    }

    #[test]
    fn states_read_back_their_words() {
        for s in [
            State::Queued,
            State::Running,
            State::Paused,
            State::Finished,
        ] {
            assert_eq!(State::parse(s.as_str()), Some(s));
        }
        assert_eq!(State::parse("done"), None);
        assert_eq!(
            (STATUS_OK, STATUS_FAILED, STATUS_CANCELLED),
            ("ok", "failed", "cancelled")
        );
        assert_eq!(
            (REASON_PLAYING, REASON_INTERRUPTED),
            ("playing", "interrupted")
        );
    }
}
