//! The pictures the helper refused for good ([`Missed`], ADR-048 A35 point 9; `covers.rs` says
//! which refusals are): remembered by (system, match sha1, kind) in the state folder's
//! [`MISSED_FILE`] and never asked again, after a restart too; never by entry id or title, so a
//! FixMatch to another row is asked by itself, a Delete needs no pruning and the file names no game.
//! The file is written after [`WRITE_EVERY`] new misses and when a run ends or stops
//! ([`Missed::flush`]), not once per miss: a power cut costs at most that many repeated questions.

use std::collections::BTreeSet;
use std::path::Path;
use std::sync::Mutex;

use ruya_jobs::table::{check_format, StateFile, StateRead, Unreadable};
use ruya_romfetch_wire::request::ArtKind;

/// The missed pictures' file in the service's state folder.
pub const MISSED_FILE: &str = "missed-art";
/// Its format.
pub const MISSED_FORMAT: u64 = 2;
/// The most rows it holds; a miss past it is not remembered (asked again at the next start).
pub const MAX_MISSED: usize = 32_768;
/// How many new misses are written together.
pub const WRITE_EVERY: usize = 32;
/// The longest word of a kind.
const MAX_KIND: usize = 6;
/// Its largest file: the format line and `MAX_MISSED` lines of a system id (at most
/// `ruya_ids::MAX_SYSTEM_ID`), a sha1 and a kind, two spaces and a line feed.
const MAX_MISSED_BYTES: u64 =
    16 + MAX_MISSED as u64 * (ruya_ids::MAX_SYSTEM_ID + ruya_ids::SHA1_HEX + MAX_KIND + 3) as u64;

/// One remembered miss: a system id, a match sha1 and a kind's word.
type Row = (String, String, &'static str);

fn row(system: &str, match_id: &str, kind: ArtKind) -> Row {
    (system.to_owned(), match_id.to_owned(), kind.as_str())
}

/// The misses in memory and their small state file of rebuildable data
/// (`ruya_jobs::table::StateFile`: a damaged file, or one of an older format, is moved to
/// `.corrupt`). Shared: the identification thread reads and adds, DeleteArtwork (the bus) clears.
/// Its lock is a leaf, held across its own small file's write only.
pub struct Missed {
    inner: Mutex<Inner>,
}

struct Inner {
    file: StateFile,
    rows: BTreeSet<Row>,
    /// New rows since the file was last written.
    unwritten: usize,
}

impl Inner {
    fn write(&mut self) {
        match self.file.save(encode(&self.rows).as_bytes()) {
            Ok(()) => self.unwritten = 0,
            // Tried again with the next group or at the end of the run.
            Err(e) => eprintln!("ruya-gamedata: art: the missed covers are not written: {e}"),
        }
    }
}

/// The file's text: `format 2`, then one `<system> <sha1> <kind>` line per row.
fn encode(rows: &BTreeSet<Row>) -> String {
    let mut text = format!("format {MISSED_FORMAT}\n");
    for (system, sha1, kind) in rows {
        text.push_str(&format!("{system} {sha1} {kind}\n"));
    }
    text
}

/// The rows of the file's `bytes`: strictly its form (UTF-8, the format line, each line a valid
/// system id, sha1 and kind, every line ended, at most `MAX_MISSED` rows); anything else is damaged.
fn decode(bytes: &[u8]) -> Result<BTreeSet<Row>, Unreadable> {
    let corrupt = |why: &str| Unreadable::Corrupt(why.to_owned());
    let text = std::str::from_utf8(bytes).map_err(|_| corrupt("it is not UTF-8"))?;
    let body = text
        .strip_suffix('\n')
        .ok_or_else(|| corrupt("its last line is not ended"))?;
    let mut lines = body.split('\n');
    let format = lines
        .next()
        .and_then(|l| l.strip_prefix("format "))
        .and_then(|n| n.parse::<u64>().ok())
        .ok_or_else(|| corrupt("it has no format line"))?;
    check_format(format, MISSED_FORMAT)?;
    let mut rows = BTreeSet::new();
    for line in lines {
        rows.insert(
            parse(line).ok_or_else(|| corrupt("a line is not a system, a sha1 and a kind"))?,
        );
        if rows.len() > MAX_MISSED {
            return Err(corrupt("it holds more rows than its cap"));
        }
    }
    Ok(rows)
}

fn parse(line: &str) -> Option<Row> {
    let (system, rest) = line.split_once(' ')?;
    let (sha1, kind) = rest.split_once(' ')?;
    let kind = ArtKind::from_word(kind)?;
    (ruya_ids::valid_system_id(system) && ruya_ids::valid_sha1(sha1))
        .then(|| row(system, sha1, kind))
}

impl Missed {
    /// The misses of the state folder `state`, read once (none: no file, or a damaged one moved
    /// aside, logged by the policy).
    pub fn load(state: &Path) -> Missed {
        let mut file = StateFile::new(
            state.join(MISSED_FILE),
            MAX_MISSED_BYTES,
            "ruya-gamedata: missed covers",
        );
        let rows = match file.load(decode) {
            StateRead::Parsed(rows) => rows,
            StateRead::Absent | StateRead::Quarantined | StateRead::LeftAlone => BTreeSet::new(),
        };
        Missed {
            inner: Mutex::new(Inner {
                file,
                rows,
                unwritten: 0,
            }),
        }
    }

    /// Whether the `kind` picture of `match_id` in `system` is a remembered miss.
    pub fn contains(&self, system: &str, match_id: &str, kind: ArtKind) -> bool {
        self.inner
            .lock()
            .is_ok_and(|g| g.rows.contains(&row(system, match_id, kind)))
    }

    /// Remember the miss of the `kind` picture of `match_id` in `system`, written with its group
    /// (module docs). Past `MAX_MISSED` rows it is not remembered.
    pub fn insert(&self, system: &str, match_id: &str, kind: ArtKind) {
        if !ruya_ids::valid_system_id(system) || !ruya_ids::valid_sha1(match_id) {
            return;
        }
        let Ok(mut g) = self.inner.lock() else { return };
        if g.rows.len() >= MAX_MISSED {
            eprintln!(
                "ruya-gamedata: art: the missed covers are full ({MAX_MISSED}); not remembered"
            );
            return;
        }
        if g.rows.insert(row(system, match_id, kind)) {
            g.unwritten += 1;
            if g.unwritten % WRITE_EVERY == 0 {
                g.write();
            }
        }
    }

    /// Write the misses not written yet (a run ended or stopped); nothing when there are none.
    pub fn flush(&self) {
        let Ok(mut g) = self.inner.lock() else { return };
        if g.unwritten > 0 {
            g.write();
        }
    }

    /// Forget every miss (DeleteArtwork: the pictures are asked again) and remove the file.
    pub fn clear(&self) {
        let Ok(mut g) = self.inner.lock() else { return };
        g.rows.clear();
        g.unwritten = 0;
        if let Err(e) = g.file.remove() {
            eprintln!("ruya-gamedata: art: the missed covers' file is not removed: {e}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const BOXART: ArtKind = ArtKind::Boxart;

    /// The file: strictly its form (a damaged one, or one of format 1, moved to `.corrupt`,
    /// starting empty, so its pictures are asked again), at most MAX_MISSED rows; a newer format is
    /// left alone.
    #[test]
    fn a_damaged_missed_file_is_moved_aside() {
        assert!(ArtKind::ALL.iter().all(|k| k.as_str().len() <= MAX_KIND));
        let sha = "a".repeat(40);
        let good = format!("format 2\nnes {sha} boxart\nnes {sha} snap\n");
        assert_eq!(encode(&decode(good.as_bytes()).unwrap()), good);
        assert_eq!(decode(b"format 2\n").unwrap().len(), 0);
        for bad in [
            format!("format 2\nnes {sha} boxart"),
            format!("format 2\nNES {sha} boxart\n"),
            format!("format 2\nnes {} boxart\n", "A".repeat(40)),
            format!("format 2\nnes  {sha} boxart\n"),
            format!("format 2\nnes {sha}\n"),
            format!("format 2\nnes {sha} cover\n"),
            format!("format 2\nnes {sha} boxart \n"),
            "format 2\n\n".to_owned(),
            format!("nes {sha} boxart\n"),
            format!("format 1\nnes {sha}\n"),
        ] {
            assert!(
                matches!(decode(bad.as_bytes()), Err(Unreadable::Corrupt(_))),
                "{bad:?}"
            );
        }
        assert!(matches!(decode(b"format 3\n"), Err(Unreadable::Newer(3))));
        let mut many = String::from("format 2\n");
        for n in 0..=MAX_MISSED {
            many.push_str(&format!("nes {n:040x} boxart\n"));
        }
        assert!(many.len() as u64 <= MAX_MISSED_BYTES);
        assert!(matches!(
            decode(many.as_bytes()),
            Err(Unreadable::Corrupt(_))
        ));
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join(MISSED_FILE), b"garbage").unwrap();
        let m = Missed::load(dir.path());
        assert!(!m.contains("nes", &sha, BOXART));
        assert!(dir.path().join(format!("{MISSED_FILE}.corrupt")).exists());
        m.insert("nes", &sha, BOXART);
        m.flush();
        let again = Missed::load(dir.path());
        assert!(again.contains("nes", &sha, BOXART));
        assert!(!again.contains("nes", &sha, ArtKind::Snap), "each kind");
    }

    /// RUY-1442 criterion: 100 misses write the file at most 4 times, and the end of the run
    /// writes the rest.
    #[test]
    fn misses_are_written_in_groups_and_at_the_end() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join(MISSED_FILE);
        let m = Missed::load(dir.path());
        let mut writes = 0;
        // Each write is seen: the file is taken away after it.
        let mut written = || {
            std::fs::remove_file(&file).is_ok() && {
                writes += 1;
                true
            }
        };
        for n in 0..100 {
            m.insert("nes", &format!("{n:040x}"), BOXART);
            m.insert("nes", &format!("{n:040x}"), BOXART); // known: not counted again
            assert_eq!(written(), (n + 1) % WRITE_EVERY == 0, "after {}", n + 1);
        }
        m.flush();
        assert_eq!(decode(&std::fs::read(&file).unwrap()).unwrap().len(), 100);
        assert!(written());
        m.flush();
        assert!(!written(), "nothing new, nothing written");
        assert_eq!(writes, 4);
    }
}
