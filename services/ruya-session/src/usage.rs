//! The play ledger's data (T-247): sessions, daily totals, the time zone and the calendar. Pure:
//! no files, no clock. `usage_tracker.rs` does the live accounting, `usage_store.rs` the files.

use std::collections::{BTreeMap, HashMap};

/// Sessions shorter than this are dropped (a launcher flash, a crash at start-up).
pub const MIN_SESSION_SECS: u32 = 10;
/// Raw sessions are kept this many days, then rolled up into daily totals.
pub const RAW_DAYS: i32 = 90;
/// Daily totals are kept this many days (24 months).
pub const ROLLUP_DAYS: i32 = 731;
/// Caps, so a runaway app or a broken clock cannot fill the disk. Over the cap the oldest raw
/// sessions are rolled up early, and the oldest daily rows dropped.
pub const MAX_RAW_SESSIONS: usize = 5000;
pub const MAX_ROWS: usize = 20_000;
/// The most `ListSessions` returns.
pub const MAX_LIST: usize = 1000;
/// The most items `GetLastPlayed` returns.
pub const MAX_LAST_PLAYED: usize = 1000;

/// Why a session ended. `Quit`, `Crashed`, `Killed` and `LaunchFailed` are the `AppExited`
/// reasons (`LaunchFailed` a run that reached running and then did not start its game, a `.play`
/// whose launcher failed, ADR-060); `TimeLimit` and `Bedtime` come from T-211.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EndReason {
    Quit,
    Crashed,
    Killed,
    LaunchFailed,
    TimeLimit,
    Bedtime,
}

impl EndReason {
    pub fn as_str(self) -> &'static str {
        match self {
            EndReason::Quit => "quit",
            EndReason::Crashed => "crashed",
            EndReason::Killed => "killed",
            EndReason::LaunchFailed => "launch-failed",
            EndReason::TimeLimit => "time-limit",
            EndReason::Bedtime => "bedtime",
        }
    }

    pub fn parse(s: &str) -> Option<EndReason> {
        Some(match s {
            "quit" => EndReason::Quit,
            "crashed" => EndReason::Crashed,
            "killed" => EndReason::Killed,
            "launch-failed" => EndReason::LaunchFailed,
            "time-limit" => EndReason::TimeLimit,
            "bedtime" => EndReason::Bedtime,
            _ => return None,
        })
    }
}

/// One run of one app. `days` is the foreground time per local day (day number since
/// 1970-01-01), decided when the time was spent; their sum is `foreground_seconds`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionRecord {
    pub app_id: String,
    /// The Library1 item id of what ran (ADR-041 point 6): `flatpak:<app_id>`, or `steam:<appid>`
    /// for a Steam game (whose `app_id` is Steam's).
    pub item: String,
    pub app_version: String,
    pub start: i64,
    pub end: i64,
    pub foreground_seconds: u32,
    pub reason: EndReason,
    pub days: Vec<(i32, u32)>,
    /// Still running (never stored).
    pub open: bool,
}

/// The totals of one item on one local day (ADR-041 point 6: a Steam game is its own row).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DayRow {
    pub app_id: String,
    pub item: String,
    pub day: i32,
    pub seconds: u32,
    pub sessions: u32,
    pub longest: u32,
    pub first: i64,
    pub last: i64,
}

impl DayRow {
    fn merge(&mut self, other: &DayRow) {
        self.seconds = self.seconds.saturating_add(other.seconds);
        self.sessions = self.sessions.saturating_add(other.sessions);
        self.longest = self.longest.max(other.longest);
        self.first = self.first.min(other.first);
        self.last = self.last.max(other.last);
    }
}

// ---------------------------------------------------------------------------------------------
// Time zone and calendar

/// The device time zone: seconds east of UTC at a moment. Asked per moment, so a DST change is
/// honoured and a zone change (T-213) affects only what is counted afterwards.
pub trait Zone {
    fn offset_secs(&self, unix: i64) -> i64;
}

#[derive(Debug, Clone, Copy)]
pub struct FixedZone(pub i64);

impl Zone for FixedZone {
    fn offset_secs(&self, _unix: i64) -> i64 {
        self.0
    }
}

/// A zone given as a table of (from unix second, offset); the offset before the first entry is
/// the first entry's. For tests (a DST day) and as an example of the rule.
#[derive(Debug, Clone)]
pub struct TableZone(pub Vec<(i64, i64)>);

impl Zone for TableZone {
    fn offset_secs(&self, unix: i64) -> i64 {
        let mut offset = self.0.first().map_or(0, |e| e.1);
        for (from, off) in &self.0 {
            if unix >= *from {
                offset = *off;
            }
        }
        offset
    }
}

/// The system's zone (`ruya_calendar::system_utc_offset_secs`: libc's zone on Linux, read again
/// when T-213 changes it while we run; elsewhere UTC).
#[derive(Debug, Clone, Copy, Default)]
pub struct SystemZone;

impl Zone for SystemZone {
    fn offset_secs(&self, unix: i64) -> i64 {
        ruya_calendar::system_utc_offset_secs(unix)
    }
}

/// The local day number (days since 1970-01-01) of a moment.
pub fn day_of(unix: i64, zone: &dyn Zone) -> i32 {
    i32::try_from((unix + zone.offset_secs(unix)).div_euclid(86_400)).unwrap_or(0)
}

/// "YYYY-MM-DD" of a day number (ruya-calendar's, for the ledger's i32 days).
pub fn format_day(day: i32) -> String {
    ruya_calendar::format_day(i64::from(day))
}

/// "YYYY-MM-DD" to a day number; `None` for anything else (including 2026-02-31).
pub fn parse_day(s: &str) -> Option<i32> {
    ruya_calendar::parse_day(s).and_then(|day| i32::try_from(day).ok())
}

// ---------------------------------------------------------------------------------------------
// The ledger of one profile

#[derive(Debug, Default, Clone)]
pub struct Ledger {
    /// Raw sessions, oldest first.
    pub sessions: Vec<SessionRecord>,
    /// Daily totals of sessions that left the raw window, sorted by (day, item).
    pub rows: Vec<DayRow>,
}

/// The rows a finished session adds: one per day it touched. The session counts on its first
/// day with counted time; `first` and `last` are its start and end on every day it touches.
fn rows_of(s: &SessionRecord) -> Vec<DayRow> {
    s.days
        .iter()
        .enumerate()
        .map(|(i, (day, secs))| DayRow {
            app_id: s.app_id.clone(),
            item: s.item.clone(),
            day: *day,
            seconds: *secs,
            sessions: u32::from(i == 0),
            longest: if i == 0 { s.foreground_seconds } else { 0 },
            first: s.start,
            last: s.end,
        })
        .collect()
}

impl Ledger {
    /// Adds a finished session. Returns true when the cap rolled older ones up, so the store
    /// has to rewrite its file instead of appending one line.
    pub fn add(&mut self, s: SessionRecord) -> bool {
        self.sessions.push(s);
        let mut rewritten = false;
        while self.sessions.len() > MAX_RAW_SESSIONS {
            let oldest = self.sessions.remove(0);
            self.fold(&oldest);
            rewritten = true;
        }
        rewritten
    }

    fn fold(&mut self, s: &SessionRecord) {
        let mut map: BTreeMap<(i32, String), DayRow> = std::mem::take(&mut self.rows)
            .into_iter()
            .map(|r| ((r.day, r.item.clone()), r))
            .collect();
        for row in rows_of(s) {
            match map.get_mut(&(row.day, row.item.clone())) {
                Some(have) => have.merge(&row),
                None => {
                    map.insert((row.day, row.item.clone()), row);
                }
            }
        }
        self.rows = map.into_values().collect();
        if self.rows.len() > MAX_ROWS {
            let excess = self.rows.len() - MAX_ROWS;
            self.rows.drain(..excess);
        }
    }

    /// Rolls sessions that ended more than `RAW_DAYS` ago into daily totals and drops totals
    /// older than `ROLLUP_DAYS`. `today` is the local day number, `now` unix seconds. Returns
    /// whether anything changed.
    pub fn roll_up(&mut self, today: i32, now: i64) -> bool {
        let cutoff = now - i64::from(RAW_DAYS) * 86_400;
        let (old, keep): (Vec<_>, Vec<_>) = std::mem::take(&mut self.sessions)
            .into_iter()
            .partition(|s| s.end < cutoff);
        self.sessions = keep;
        let mut changed = !old.is_empty();
        for s in &old {
            self.fold(s);
        }
        let before = self.rows.len();
        self.rows.retain(|r| r.day > today - ROLLUP_DAYS);
        changed |= self.rows.len() != before;
        changed
    }

    /// Totals per item and day in `from..=to` (day numbers, `None` = unbounded), from the daily
    /// rows, the raw sessions and the sessions still running (`open`).
    pub fn totals(
        &self,
        from: Option<i32>,
        to: Option<i32>,
        open: &[SessionRecord],
    ) -> Vec<DayRow> {
        let mut map: BTreeMap<(i32, String), DayRow> = BTreeMap::new();
        let mut put = |row: DayRow| {
            if from.is_some_and(|f| row.day < f) || to.is_some_and(|t| row.day > t) {
                return;
            }
            match map.get_mut(&(row.day, row.item.clone())) {
                Some(have) => have.merge(&row),
                None => {
                    map.insert((row.day, row.item.clone()), row);
                }
            }
        };
        for row in &self.rows {
            put(row.clone());
        }
        for s in self.sessions.iter().chain(open) {
            for row in rows_of(s) {
                put(row);
            }
        }
        map.into_values().collect()
    }

    /// When each item was last played, at most `limit` items, the ones played last. Walks from the
    /// newest record to the oldest. An end later than `now` is a wrong clock's: it counts as one
    /// second before what was recorded after it, so such ends keep their order and none stays ahead
    /// of what is played later.
    pub fn last_played(
        &self,
        now: i64,
        limit: usize,
        open: &[SessionRecord],
    ) -> HashMap<String, i64> {
        // The sessions are in the order they were recorded; the rows, which are older, by day.
        let mut rows: Vec<(&str, i64)> = self
            .rows
            .iter()
            .map(|r| (r.item.as_str(), r.last))
            .collect();
        rows.sort_unstable_by_key(|(_, last)| std::cmp::Reverse(*last));
        let sessions = open.iter().chain(self.sessions.iter().rev());
        let mut after = now;
        let mut latest: HashMap<&str, i64> = HashMap::new();
        for (item, end) in sessions.map(|s| (s.item.as_str(), s.end)).chain(rows) {
            let end = if end > now { after - 1 } else { end };
            after = end;
            let have = latest.entry(item).or_insert(end);
            *have = (*have).max(end);
        }
        let mut all: Vec<(&str, i64)> = latest.into_iter().collect();
        all.sort_unstable_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(b.0)));
        all.truncate(limit);
        all.into_iter()
            .map(|(item, end)| (item.to_owned(), end))
            .collect()
    }

    /// Sessions that ended at or after `since`, newest first (by start), at most `limit`.
    pub fn list(&self, since: i64, limit: usize, open: &[SessionRecord]) -> Vec<SessionRecord> {
        let mut all: Vec<SessionRecord> = self
            .sessions
            .iter()
            .chain(open)
            .filter(|s| s.end >= since)
            .cloned()
            .collect();
        all.sort_by(|a, b| b.start.cmp(&a.start).then_with(|| a.item.cmp(&b.item)));
        all.truncate(limit.min(MAX_LIST));
        all
    }
}

#[cfg(test)]
pub(crate) mod testing {
    use super::*;

    pub fn rec(app: &str, start: i64, fg: u32, day: i32) -> SessionRecord {
        SessionRecord {
            app_id: app.to_owned(),
            item: ruya_ids::flatpak_item(app),
            app_version: "1.0".to_owned(),
            start,
            end: start + i64::from(fg),
            foreground_seconds: fg,
            reason: EndReason::Quit,
            days: vec![(day, fg)],
            open: false,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::testing::rec;
    use super::*;

    const A: &str = "org.ruyaos.Racer";
    const B: &str = "org.ruyaos.Puzzle";

    #[test]
    fn calendar_round_trips() {
        assert_eq!(format_day(0), "1970-01-01");
        assert_eq!(parse_day("1970-01-01"), Some(0));
        assert_eq!(
            parse_day("2026-11-07"),
            i32::try_from(ruya_calendar::days_from_civil(2026, 11, 7)).ok()
        );
        assert_eq!(
            format_day(parse_day("2024-02-29").unwrap_or(0)),
            "2024-02-29"
        );
        for day in [-800, 0, 59, 60, 19_000, 20_400, 40_000] {
            assert_eq!(parse_day(&format_day(day)), Some(day));
        }
        for bad in [
            "",
            "2026-2-3",
            "2026-02-30",
            "2026-13-01",
            "2026/02/03",
            "20260203",
            "2026-02-0x",
        ] {
            assert_eq!(parse_day(bad), None, "{bad}");
        }
    }

    #[test]
    fn a_moment_belongs_to_the_local_day() {
        let istanbul = FixedZone(3 * 3600);
        let t = 20_400 * 86_400 + 22 * 3600; // 22:00 UTC
        assert_eq!(day_of(t, &FixedZone(0)), 20_400);
        assert_eq!(day_of(t, &istanbul), 20_401); // 01:00 the next day
        assert_eq!(day_of(t, &FixedZone(-5 * 3600)), 20_400);
        assert_eq!(day_of(-1, &FixedZone(0)), -1); // before 1970
    }

    #[test]
    fn a_table_zone_follows_dst() {
        // Berlin, 2026-03-29: 01:00 UTC the clocks go from +1 to +2.
        let change = ruya_calendar::days_from_civil(2026, 3, 29) * 86_400 + 3600;
        let berlin = TableZone(vec![(0, 3600), (change, 7200)]);
        assert_eq!(berlin.offset_secs(change - 1), 3600);
        assert_eq!(berlin.offset_secs(change), 7200);
        assert_eq!(TableZone(vec![]).offset_secs(5), 0);
    }

    #[test]
    fn the_system_zone_answers() {
        // Whatever the host's zone is, the answer is a plausible offset.
        assert!(SystemZone.offset_secs(1_700_000_000).abs() <= 15 * 3600);
    }

    #[test]
    fn totals_merge_raw_rolled_and_open_sessions() {
        let mut l = Ledger::default();
        l.add(rec(A, 20_400 * 86_400 + 100, 600, 20_400));
        l.add(rec(A, 20_400 * 86_400 + 2000, 300, 20_400));
        l.add(rec(B, 20_401 * 86_400, 120, 20_401));
        l.rows.push(DayRow {
            app_id: A.to_owned(),
            item: ruya_ids::flatpak_item(A),
            day: 20_300,
            seconds: 1000,
            sessions: 2,
            longest: 700,
            first: 5,
            last: 6,
        });
        let open = rec(B, 20_401 * 86_400 + 500, 60, 20_401);
        let t = l.totals(None, None, &[open]);
        let got: Vec<_> = t
            .iter()
            .map(|r| (r.day, r.app_id.as_str(), r.seconds, r.sessions, r.longest))
            .collect();
        assert_eq!(
            got,
            [
                (20_300, A, 1000, 2, 700),
                (20_400, A, 900, 2, 600),
                (20_401, B, 180, 2, 120),
            ]
        );
        assert_eq!(l.totals(Some(20_400), Some(20_400), &[]).len(), 1);
        assert_eq!(l.totals(Some(20_402), None, &[]).len(), 0);
    }

    /// The items of `last_played`, the last played first.
    fn order(l: &Ledger, now: i64, limit: usize, open: &[SessionRecord]) -> Vec<String> {
        let mut all: Vec<_> = l.last_played(now, limit, open).into_iter().collect();
        all.sort_by_key(|(_, end)| std::cmp::Reverse(*end));
        all.into_iter()
            .map(|(item, _)| item.replace("flatpak:org.ruyaos.", ""))
            .collect()
    }

    #[test]
    fn last_played_is_the_latest_end_in_raw_rolled_and_open_sessions() {
        let day = |d: i32| i64::from(d) * 86_400;
        let mut l = Ledger::default();
        for (app, d) in [
            (A, 20_000),
            (B, 20_001),
            (A, 20_300),
            ("org.ruyaos.Old", 19_990),
        ] {
            l.add(rec(app, day(d), 60, d));
        }
        l.roll_up(20_400, day(20_400));
        assert!(l.sessions.is_empty(), "all rolled up");
        l.add(rec(B, day(20_390), 60, 20_390));
        let now = day(20_400);
        let got = l.last_played(now, 10, &[]);
        assert_eq!(got.len(), 3);
        assert_eq!(got["flatpak:org.ruyaos.Racer"], day(20_300) + 60);
        assert_eq!(got["flatpak:org.ruyaos.Puzzle"], day(20_390) + 60);
        assert_eq!(order(&l, now, 10, &[]), ["Puzzle", "Racer", "Old"]);
        assert_eq!(
            order(&l, now, 2, &[]),
            ["Puzzle", "Racer"],
            "the last played stay"
        );
        let open = rec("org.ruyaos.Old", now - 60, 60, 20_399);
        assert_eq!(order(&l, now, 10, &[open]), ["Old", "Puzzle", "Racer"]);
    }

    #[test]
    fn a_session_from_a_wrong_clock_does_not_stay_in_front() {
        let now = 20_400 * 86_400;
        let year = 365 * 86_400;
        let mut l = Ledger::default();
        l.add(rec(B, now - 5000, 60, 20_399));
        // The clock was a year ahead for one session.
        l.add(rec(A, now + year, 60, 20_765));
        assert_eq!(
            order(&l, now, 10, &[]),
            ["Racer", "Puzzle"],
            "it was the last"
        );
        assert!(l.last_played(now, 10, &[])["flatpak:org.ruyaos.Racer"] < now);
        l.add(rec(B, now - 100, 60, 20_399));
        assert_eq!(order(&l, now, 10, &[]), ["Puzzle", "Racer"]);
        assert_eq!(
            l.last_played(now, 10, &[])["flatpak:org.ruyaos.Racer"],
            now - 41
        );
    }

    #[test]
    fn a_clock_behind_every_session_keeps_the_order() {
        // A console whose clock lost its battery, before it has reached a time server.
        let now = 20_000 * 86_400;
        let mut l = Ledger::default();
        l.add(rec("org.ruyaos.Old", now + 86_400, 60, 20_001));
        l.add(rec(B, now + 86_400, 60, 20_001));
        l.roll_up(20_200, now + 200 * 86_400);
        assert_eq!(l.rows.len(), 2);
        l.add(rec(A, now + 300 * 86_400, 60, 20_300));
        l.add(rec(B, now + 301 * 86_400, 60, 20_301));
        assert_eq!(order(&l, now, 10, &[]), ["Puzzle", "Racer", "Old"]);
    }

    #[test]
    fn rows_are_per_item_not_per_app() {
        // ADR-041 point 6 (RUY-1051): a Steam game is its own row beside Steam's, with the same
        // app_id, in the totals and when it is rolled up.
        const STEAM: &str = "com.valvesoftware.Steam";
        let game = |start: i64, fg: u32| {
            let mut s = rec(STEAM, start, fg, 20_400);
            s.item = "steam:70".to_owned();
            s
        };
        let mut l = Ledger::default();
        l.add(rec(STEAM, 20_400 * 86_400, 100, 20_400));
        l.add(game(20_400 * 86_400 + 200, 300));
        l.add(game(20_400 * 86_400 + 900, 50));
        let rows = |t: &[DayRow]| -> Vec<(String, String, u32, u32)> {
            t.iter()
                .map(|r| (r.app_id.clone(), r.item.clone(), r.seconds, r.sessions))
                .collect()
        };
        let expected = [
            (STEAM.to_owned(), format!("flatpak:{STEAM}"), 100, 1),
            (STEAM.to_owned(), "steam:70".to_owned(), 350, 2),
        ];
        assert_eq!(rows(&l.totals(None, None, &[])), expected);
        assert!(l.roll_up(20_500, 20_400 * 86_400 + 100 * 86_400));
        assert_eq!(rows(&l.rows), expected);
    }

    #[test]
    fn a_session_across_midnight_counts_once_and_splits_its_time() {
        let mut l = Ledger::default();
        let mut s = rec(A, 20_400 * 86_400 + 86_000, 500, 20_400);
        s.days = vec![(20_400, 300), (20_401, 200)];
        l.add(s);
        let t = l.totals(None, None, &[]);
        assert_eq!(
            (t[0].day, t[0].seconds, t[0].sessions, t[0].longest),
            (20_400, 300, 1, 500)
        );
        assert_eq!(
            (t[1].day, t[1].seconds, t[1].sessions, t[1].longest),
            (20_401, 200, 0, 0)
        );
    }

    #[test]
    fn list_is_newest_first_filtered_and_limited() {
        let mut l = Ledger::default();
        for i in 0..5 {
            l.add(rec(A, 1_000 * (i + 1), 100, 0));
        }
        let all = l.list(0, 10, &[]);
        assert_eq!(
            all.iter().map(|s| s.start).collect::<Vec<_>>(),
            [5000, 4000, 3000, 2000, 1000]
        );
        assert_eq!(l.list(0, 2, &[]).len(), 2);
        assert_eq!(l.list(3_050, 10, &[]).len(), 3); // ended at or after 3050: 2100 is out
        assert_eq!(l.list(0, 100_000, &[]).len(), 5);
    }

    #[test]
    fn roll_up_at_ninety_days() {
        let now = 20_500 * 86_400 + 40_000;
        let day = |n: i32| now - i64::from(n) * 86_400;
        let mut l = Ledger::default();
        l.add(rec(A, day(95), 600, 20_405));
        l.add(rec(A, day(95) + 4000, 400, 20_405));
        l.add(rec(B, day(89), 300, 20_411));
        let changed = l.roll_up(20_500, now);
        assert!(changed);
        assert_eq!(l.sessions.len(), 1);
        assert_eq!(l.sessions[0].app_id, B);
        assert_eq!(l.rows.len(), 1);
        let r = &l.rows[0];
        assert_eq!(
            (r.app_id.as_str(), r.day, r.seconds, r.sessions, r.longest),
            (A, 20_405, 1000, 2, 600)
        );
        // The totals are the same before and after (no double counting).
        let t = l.totals(None, None, &[]);
        assert_eq!(t.iter().map(|r| r.seconds).sum::<u32>(), 1300);
        assert!(!l.roll_up(20_500, now), "nothing more to roll");
    }

    #[test]
    fn rolled_up_rows_are_dropped_after_24_months() {
        let mut l = Ledger::default();
        for day in [20_500 - ROLLUP_DAYS, 20_500 - ROLLUP_DAYS + 1, 20_000] {
            l.rows.push(DayRow {
                app_id: A.to_owned(),
                item: ruya_ids::flatpak_item(A),
                day,
                seconds: 60,
                sessions: 1,
                longest: 60,
                first: 0,
                last: 0,
            });
        }
        assert!(l.roll_up(20_500, 20_500 * 86_400));
        let days: Vec<i32> = l.rows.iter().map(|r| r.day).collect();
        assert_eq!(days, [20_500 - ROLLUP_DAYS + 1, 20_000]);
    }

    #[test]
    fn the_caps_roll_up_early_and_drop_the_oldest() {
        let mut l = Ledger::default();
        let mut rewrote = false;
        for i in 0..(MAX_RAW_SESSIONS + 3) {
            rewrote |= l.add(rec(
                A,
                1_000_000 + i as i64 * 100,
                60,
                20_000 + (i % 7) as i32,
            ));
        }
        assert!(rewrote);
        assert_eq!(l.sessions.len(), MAX_RAW_SESSIONS);
        let total: u32 = l.totals(None, None, &[]).iter().map(|r| r.seconds).sum();
        assert_eq!(
            total,
            60 * (MAX_RAW_SESSIONS as u32 + 3),
            "rolled up, not lost"
        );

        let mut l = Ledger::default();
        for i in 0..(MAX_ROWS + 10) {
            l.rows.push(DayRow {
                app_id: A.to_owned(),
                item: ruya_ids::flatpak_item(A),
                day: i as i32,
                seconds: 1,
                sessions: 1,
                longest: 1,
                first: 0,
                last: 0,
            });
        }
        l.fold(&rec(B, 0, 60, MAX_ROWS as i32 + 100));
        assert_eq!(l.rows.len(), MAX_ROWS);
        assert_eq!(l.rows.last().map(|r| r.app_id.as_str()), Some(B));
    }

    #[test]
    fn end_reasons_round_trip() {
        for r in [
            EndReason::Quit,
            EndReason::Crashed,
            EndReason::Killed,
            EndReason::LaunchFailed,
            EndReason::TimeLimit,
            EndReason::Bedtime,
        ] {
            assert_eq!(EndReason::parse(r.as_str()), Some(r));
        }
        // ADR-060: the ledger keeps a .play launcher's failed start as "launch-failed".
        assert_eq!(
            EndReason::parse("launch-failed"),
            Some(EndReason::LaunchFailed)
        );
        assert_eq!(EndReason::parse("launch_failed"), None);
        assert_eq!(EndReason::parse(""), None);
    }
}
