//! Every limit of the saves (docs/specs/08-saves.md §2.2, §2.3, §3.2, §3.3), once.

/// One MiB.
const MIB: u64 = 1 << 20;
/// One GiB.
const GIB: u64 = 1 << 30;

// A slot (§2.2, §2.3).

/// The largest `slot.json`.
pub const MAX_SLOT_JSON: u64 = 64 << 10;
/// Keys in one object of a `slot.json`.
pub const MAX_KEYS: usize = 64;
/// Bytes of one key.
pub const MAX_KEY_BYTES: usize = 64;
/// The largest number, the last one every JSON reader keeps exact.
pub const MAX_NUMBER: u64 = 1 << 53;
/// Unicode characters of a title.
pub const TITLE_CHARS: usize = 80;
/// Unicode characters of a progress text.
pub const PROGRESS_CHARS: usize = 120;
/// Bytes of a save.
pub const MAX_SAVE: u64 = 256 * MIB;
/// Bytes of a state.
pub const MAX_STATE: u64 = GIB;
/// Bytes of a slot's picture.
pub const MAX_PICTURE: u64 = MIB;

// What is looked at of one app (§3.3): never shared between apps.

/// Games of one app.
pub const MAX_GAMES: usize = 200;
/// Slots of one app, its saves and states together.
pub const MAX_SLOTS: usize = 1_000;
/// Files and folders walked of one app.
pub const MAX_FILES: usize = 20_000;
/// Folders below `data` or `config` that are entered, one in the other.
pub const MAX_DEPTH: usize = 32;
/// Versions of one app that are looked at.
pub const MAX_VERSIONS: usize = 5_000;
/// Apps of one profile.
pub const MAX_APPS: usize = 1_000;

// A version (§3.2, §3.3).

/// Bytes of one version.
pub const MAX_VERSION: u64 = GIB;
/// Saves and states together go into a version up to this; above it the saves alone.
pub const MAX_WITH_STATES: u64 = 256 * MIB;
/// How far above the highest number that can be read a new version's is, for each manifest that cannot be:
/// a number that comes back later is below it.
pub const NUMBER_GAP: u64 = 1 << 20;
/// The largest manifest: [`MAX_FILES`] files with paths of some 600 bytes.
pub const MAX_MANIFEST: u64 = 16 * MIB;
/// Bytes of one path in a manifest (Linux's `PATH_MAX`).
pub const MAX_PATH_BYTES: usize = 4_096;

// How many versions stay (§3.3).

/// The newest automatic versions of a game that stay, whatever their day.
pub const NEWEST: usize = 3;
/// The earlier days of which the newest automatic version stays.
pub const EARLIER_DAYS: usize = 2;
/// Automatic versions of one game that stay, the newest, while the console's clock is not trusted: days say
/// nothing then.
pub const NEWEST_WITHOUT_CLOCK: usize = 50;
/// Versions of one game the player keeps.
pub const MAX_KEPT: usize = 10;
/// How long a deleted save stays, in seconds: 30 days.
pub const DELETED_SECS: i64 = 30 * 86_400;
/// All versions of a profile, counted at their full size: at most this ...
pub const MAX_PROFILE: u64 = 10 * GIB;
/// ... and at most this part of the disk, in percent.
pub const MAX_PROFILE_PERCENT: u64 = 5;
/// With less than this free on the disk there is no automatic version.
pub const MIN_FREE: u64 = 2 * GIB;

/// What all versions of a profile may take on a disk of `disk` bytes.
pub fn profile_limit(disk: u64) -> u64 {
    MAX_PROFILE.min(disk / 100 * MAX_PROFILE_PERCENT)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_profile_has_10_gib_or_5_percent_whichever_is_less() {
        assert_eq!(profile_limit(1_000 * GIB), 10 * GIB);
        assert_eq!(profile_limit(200 * GIB), 200 * GIB / 100 * 5);
        assert!(profile_limit(199 * GIB) < 10 * GIB);
        assert_eq!(profile_limit(0), 0);
        assert_eq!(profile_limit(u64::MAX), 10 * GIB);
    }
}
