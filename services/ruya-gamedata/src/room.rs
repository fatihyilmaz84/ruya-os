//! The room games take where they are moved to (ADR-048 A42.8, RUY-2307): [`need`], for CountMove's card and
//! for the check of a Move before its job begins (`move_job.rs`), and [`of_one`], for the job right before each
//! copy (`relocate.rs`).
//!
//! **On a drive** a file takes whole clusters, and so does each folder: the game's own, and the system's, which
//! gets longer with every game in it. How much a name takes in its folder depends on the file system, so
//! [`NAME`] is the most it does on any of the three that keep locations. Measured with real drives
//! (`tests/drive_mounts.rs`): on exFAT and FAT, and on NTFS, whose table of files is counted by the names. That
//! table grows by 16 clusters at a time, so [`need`] has that much more ([`MARGIN`]). Some more than a move
//! uses is right for a rule of all or nothing: too little would leave a move half done.
//! It is most on an NTFS of large clusters, which gives a short folder and a very short file none.
//!
//! The job asks again before each game, when the games before it have taken their room. So both sides count alike:
//! what the check before the job leaves out, the job would miss at the last game.
//!
//! **In the console** the rule is the same, by the blocks of its own file system ([`CONSOLE`]), against what is
//! free above the import's reserve ([`above_reserve`]). What a move writes there besides, its plan, is less for
//! each game than [`NAME`] leaves over.

use std::collections::BTreeMap;

use crate::index::Entry;
use crate::relocate;

/// What a drive's file system says of itself, as far as it matters for the games on it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Disk {
    /// What it gives out at a time (`f_frsize`, the cluster on all three).
    pub block: u64,
    /// The most bytes one file can have there (`volume::largest_file`).
    pub largest_file: u64,
}

/// The console's own file system: XFS, which the installer and the disk images make with its blocks of 4 KiB
/// (01-platform §5).
pub const CONSOLE: Disk = Disk {
    block: 4096,
    largest_file: u64::MAX,
};

/// What a move may take of the `free` bytes of the console: the import's reserve stays.
pub(crate) fn above_reserve(free: u64) -> u64 {
    free.saturating_sub(ruya_ids::ROM_RESERVE_BYTES)
}

impl Disk {
    fn whole(self, bytes: u64) -> u64 {
        let block = self.block.max(1);
        bytes.div_ceil(block).saturating_mul(block)
    }

    fn folder(self, names: usize) -> u64 {
        self.whole(NAME.saturating_mul(names as u64))
    }
}

/// The most bytes one name takes in its folder: 608 on exFAT and 672 on FAT (255 characters, 32 bytes for each
/// 15 or 13 of them), and on NTFS its record of 1 KiB and 592 bytes in an index whose blocks can be half empty.
const NAME: u64 = 2560;
/// The blocks a move of any size may take besides.
const MARGIN: u64 = 16;

/// The room the games `entries` take at the target: on the drive `to`, or in the console for `None`. A game
/// that cannot be on that drive takes none, as it stays where it is.
pub fn need<'a>(entries: impl IntoIterator<Item = &'a Entry>, to: Option<Disk>) -> u64 {
    let sum = |sum: u64, more: u64| sum.saturating_add(more);
    let disk = to.unwrap_or(CONSOLE);
    let mut names: BTreeMap<&str, usize> = BTreeMap::new();
    let sets = entries
        .into_iter()
        .filter(|e| to.is_none_or(|drive| relocate::can_be_on(e, drive)))
        .inspect(|e| *names.entry(e.system.as_str()).or_default() += 1)
        .map(|e| set(e, disk))
        .fold(0, sum);
    match names.is_empty() {
        true => 0,
        false => names
            .values()
            .map(|n| disk.folder(*n))
            .fold(sum(sets, disk.block.saturating_mul(MARGIN)), sum),
    }
}

/// The room `entry` alone takes on `disk` while a move runs: its set, and a block its system's folder may get
/// for it. Never more than what [`need`] left for the last game, so what a Move had room for is not refused by
/// its job.
pub(crate) fn of_one(entry: &Entry, disk: Disk) -> u64 {
    set(entry, disk).saturating_add(disk.block)
}

/// The files of `entry` and their folder.
fn set(entry: &Entry, disk: Disk) -> u64 {
    entry
        .members
        .iter()
        .map(|m| disk.whole(m.size))
        .fold(disk.folder(entry.members.len()), u64::saturating_add)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::index::tests::{doc, entry_json, systems};
    use crate::index::Index;

    /// `n` games of one file of `size` bytes, the first `first` of them for another system.
    fn games(n: usize, first: usize, size: u64) -> Vec<Entry> {
        let (index, left_out) =
            Index::parse(&doc(&[entry_json(1, "nes", "A", 1)]), &systems()).unwrap();
        assert!(left_out.is_empty(), "{left_out:?}");
        let mut one = index.all()[0].clone();
        one.members.truncate(1);
        one.members[0].size = size;
        let mut all = vec![one; n];
        all[..first].iter_mut().for_each(|e| e.system.clear());
        all
    }

    fn disk(block: u64) -> Disk {
        Disk {
            block,
            largest_file: u64::from(u32::MAX),
        }
    }

    /// Many small games on large clusters take many times their bytes: 117 MiB are 750 MiB of files and
    /// folders on a drive of 128 KiB clusters (786 956 288 bytes measured on exFAT, their system's folder
    /// included), and not more than that and the margin.
    #[test]
    fn small_games_take_whole_clusters() {
        let block = 128 << 10;
        let games = games(3000, 0, 40_000);
        let inside = (3000 * (10 + 1) + (3000 * NAME).div_ceil(4096) + MARGIN) * 4096;
        assert_eq!(need(&games, None), inside);
        let need = need(&games, Some(disk(block)));
        let folder = (3000 * NAME).div_ceil(block);
        assert_eq!(need, (3000 * 2 + folder + MARGIN) * block);
        assert!(need > 786_956_288 && need < 786_956_288 * 102 / 100);
    }

    /// Each system's folder is counted; no game, or none the drive can take, needs nothing.
    #[test]
    fn what_stays_needs_no_room() {
        let at = disk(4096);
        assert_eq!(need(&[], Some(at)), 0);
        assert_eq!(need(&[], None), 0);
        let mut two = games(2, 1, 4097);
        // Two blocks of file and one of folder each, two system folders.
        assert_eq!(need(&two, Some(at)), (2 * 3 + 2 + MARGIN) * 4096);
        two[0].members[0].size = 1 << 32;
        assert_eq!(need(&two, Some(at)), (3 + 1 + MARGIN) * 4096, "too big");
        two[1].members[0].name = "a:b.nes".into();
        assert_eq!(need(&two, Some(at)), 0, "nor a name it can have");
        let inside = (1 << 32) + (1 + 3 + 2 + MARGIN) * 4096;
        assert_eq!(need(&two, None), inside, "the console takes both");
    }

    /// What [`need`] says is enough for the job's own check before the last game, whatever the sizes: so a move
    /// that had room at its start and met nobody else on the drive refuses no game.
    #[test]
    fn a_move_with_room_has_it_to_the_last_game() {
        for block in [512, 4096, 128 << 10] {
            for (n, size) in [(1, 0), (2, 1), (300, 40_000), (700, block)] {
                let (games, disk) = (games(n, n / 3, size), disk(block));
                let (last, before) = games.split_last().unwrap();
                // The least room the games before the last can have left: all but the margin is used.
                let used = match before {
                    [] => 0,
                    before => need(before, Some(disk)) - MARGIN * disk.block,
                };
                let left = need(&games, Some(disk)) - used;
                assert!(left >= of_one(last, disk), "{n} of {size} on {block}");
            }
        }
    }
}
