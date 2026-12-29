//! The ids the RuyaOS services share (RUY-1008; the Library1 item id, RUY-1051). One rule, one
//! place: a service never copies the profile-id, item-id, system-id or entry-id grammar. Flatpak
//! app ids stay in `ruya-flatpak`. Also the one plain-text rule of the strings the services keep
//! and show (`plain_text`, RUY-1153).

pub mod chars;

/// The longest profile id, in bytes.
pub const MAX_PROFILE_ID: usize = 32;

/// The prefix of a profile's Unix user name (ADR-004: one Unix user per profile).
const USER_PREFIX: &str = "ruya-";

/// A profile id as `ruya-profiles` makes them ("p3"): non-empty, at most `MAX_PROFILE_ID` bytes,
/// `[A-Za-z0-9_-]`, so it is safe as a file name and inside a unit name.
pub fn valid_profile_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= MAX_PROFILE_ID
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
}

/// The Unix user of a profile id ("p3" -> "ruya-p3"). Does not check the id.
pub fn user_of(profile_id: &str) -> String {
    format!("{USER_PREFIX}{profile_id}")
}

/// The home folder of a profile's Unix user, where `ruya-accounts` makes it ("p3" -> "/var/home/ruya-p3"). Does
/// not check the id.
pub fn home_of(profile_id: &str) -> String {
    format!("/var/home/{}", user_of(profile_id))
}

/// The profile id of a Unix user name ("ruya-p3" -> "p3"); `None` for any other user (`root`,
/// `ruya-shell`) and for a name whose id is not a valid profile id.
pub fn profile_of_user(user: &str) -> Option<&str> {
    user.strip_prefix(USER_PREFIX)
        .filter(|id| valid_profile_id(id))
}

/// The prefix of a Flatpak app's Library1 item id ("flatpak:org.example.Racer").
pub const FLATPAK_ITEM: &str = "flatpak:";
/// The prefix of a Steam game's Library1 item id ("steam:70").
pub const STEAM_ITEM: &str = "steam:";
/// The most digits a Steam app id has (a 32-bit number).
pub const MAX_STEAM_APPID: usize = 10;

/// The prefix of a ROM entry's Library1 item id ("rom:0123...", ADR-048 A8).
pub const ROM_ITEM: &str = "rom:";
/// The most bytes a ROM system id has (ADR-048 A8).
pub const MAX_SYSTEM_ID: usize = 32;
/// The system ids that are key words, never a system (ADR-048 A10 point 7: the keys `roms.all`
/// and `roms.manage`).
const RESERVED_SYSTEM_IDS: [&str; 2] = ["all", "manage"];
/// The random bytes of a ROM entry id.
pub const ENTRY_ID_BYTES: usize = 16;
/// The most member files a ROM entry has (ADR-048 A10 point 3: a 99-track disc and its cue fit;
/// one D-Bus message carries at most 253 fds, and neither OpenEntry nor OpenRom splits a set).
/// ruya-gamedata's index refuses a larger entry; Platform1's door reserves this many fds per
/// OpenRom in flight.
pub const MAX_ENTRY_MEMBERS: usize = 128;
/// The most names a set's folder on a drive may hold for the console to file, move or remove the set:
/// its members, and what other systems and the player leave beside each file (ADR-048 A42).
pub const MAX_SET_FOLDER_NAMES: usize = 4 * MAX_ENTRY_MEMBERS;
/// The fds of ROMs and covers Platform1's doors have in flight at once, for every app together
/// (ADR-048 A8, A33): Platform1 refuses more, and ruya-gamedata, which opens each of them, sizes
/// its file limit by it.
pub const MAX_FDS_IN_FLIGHT: usize = 512;
/// The most entry ids one `OpenArt` or `OpenRomArt` takes (ADR-048 A33).
pub const MAX_ART_IDS: usize = 32;
/// The bytes a ROM import keeps free on /var, the file system of the collection and of its staging
/// folder (ADR-048 A11 point 5: 2 GiB). The import helper looks before each staged file and
/// ruya-gamedata's mover before each set it copies in; A12.1's `free` of the internal location
/// is what is left above it.
pub const ROM_RESERVE_BYTES: u64 = 2 << 30;
/// The most bytes of the ROM Manager's `Candidates` query (ADR-048 A12.8): ruya-gamedata refuses
/// a longer one, and Platform1's manager door before it forwards.
pub const MAX_ROM_QUERY: usize = 256;
/// The most bytes of a ROM identification match id (a `Candidates` record's `match`, what the ROM
/// Manager's `FixMatch` takes; ADR-048 A12.8): ruya-gamedata refuses a longer one, and Platform1's
/// manager door before it forwards.
pub const MAX_ROM_MATCH: usize = 64;
/// The most entries one page of the manage listing has, and the most ids or sha1s a filter, a
/// `Delete` or an `EntriesChanged` signal names (ADR-048 A10 and A12: the 500 the D-Bus contracts
/// state). ruya-gamedata refuses more, and Platform1's doors cap their own pages and id lists at
/// the same number.
pub const MAX_PAGE: usize = 500;

/// What a Library1 item id names (ADR-041): the source and the id inside it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ItemId<'a> {
    /// A Flatpak app; its id is not checked here (the grammar is `ruya-flatpak`'s).
    Flatpak(&'a str),
    /// A Steam game: its app id, ASCII digits only.
    Steam(&'a str),
    /// A ROM entry (ADR-048 A8): its entry id, a `valid_entry_id`.
    Rom(&'a str),
}

/// A Steam app id as it appears in an item id: 1 to `MAX_STEAM_APPID` ASCII digits.
pub fn valid_steam_appid(appid: &str) -> bool {
    !appid.is_empty() && appid.len() <= MAX_STEAM_APPID && appid.bytes().all(|b| b.is_ascii_digit())
}

/// Reads a Library1 item id: `flatpak:<id>` with a non-empty id, `steam:<digits>` or
/// `rom:<entry-id>`. `None` for any other prefix, for a Steam id that is not digits and for a ROM
/// id that is not a `valid_entry_id`.
pub fn parse_item(item: &str) -> Option<ItemId<'_>> {
    if let Some(id) = item.strip_prefix(FLATPAK_ITEM) {
        return (!id.is_empty()).then_some(ItemId::Flatpak(id));
    }
    if let Some(id) = item.strip_prefix(ROM_ITEM) {
        return valid_entry_id(id).then_some(ItemId::Rom(id));
    }
    item.strip_prefix(STEAM_ITEM)
        .filter(|appid| valid_steam_appid(appid))
        .map(ItemId::Steam)
}

/// The item id of a Flatpak app ("org.example.Racer" -> "flatpak:org.example.Racer").
pub fn flatpak_item(app_id: &str) -> String {
    format!("{FLATPAK_ITEM}{app_id}")
}

/// The item id of a Steam game ("70" -> "steam:70"); `appid` is a `valid_steam_appid` already.
pub fn steam_item(appid: &str) -> String {
    format!("{STEAM_ITEM}{appid}")
}

/// The item id of a ROM entry ("0123..." -> "rom:0123..."); `entry` is a `valid_entry_id` already.
pub fn rom_item(entry: &str) -> String {
    format!("{ROM_ITEM}{entry}")
}

/// A ROM system id (ADR-048 A8 and A10 point 7): `[a-z0-9_]{1,32}`, so it is safe as a folder
/// name and inside a key (`roms.<system>`); `all` and `manage` are refused, they are key words.
pub fn valid_system_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= MAX_SYSTEM_ID
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
        && !RESERVED_SYSTEM_IDS.contains(&id)
}

/// The folder of the ROM entries that need a system, beside the systems' own (ADR-048 A11 point 6): no
/// system id has a hyphen, so none can be it.
pub const NEEDS_SYSTEM_DIR: &str = "needs-system";

/// The console's folder on a drive that is a location of the ROM collection (ADR-048 A42): the one
/// folder of a drive the console writes in.
pub const LOCATION_HOME: &str = "RuyaOS/ROMs";

/// The location id of the console's own ROM collection (ADR-048 A12.1 point 1).
pub const INTERNAL_LOCATION: &str = "internal";

/// The id of a location of the ROM collection: [`INTERNAL_LOCATION`], or a drive's, 32 lowercase hex
/// digits (the entry ids' form). Never a path or a volume.
pub fn valid_location_id(id: &str) -> bool {
    id == INTERNAL_LOCATION || valid_entry_id(id)
}

/// A ROM entry id (ADR-048 A8): what `entry_id_from` makes, `2 * ENTRY_ID_BYTES` lowercase hex
/// digits, so it is safe as a folder name and inside an item id.
pub fn valid_entry_id(id: &str) -> bool {
    lower_hex(id, 2 * ENTRY_ID_BYTES)
}

/// The entry ids of one box art call (ADR-048 A33), the one reading of its `ids`: 1 to
/// [`MAX_ART_IDS`] of them, each a [`valid_entry_id`], counted before the repeats are taken out
/// (each id stays at its first place); `None` when the list is not that.
pub fn art_ids(ids: Vec<String>) -> Option<Vec<String>> {
    if ids.is_empty() || ids.len() > MAX_ART_IDS || !ids.iter().all(|id| valid_entry_id(id)) {
        return None;
    }
    let mut once: Vec<String> = Vec::with_capacity(ids.len());
    for id in ids {
        if !once.contains(&id) {
            once.push(id);
        }
    }
    Some(once)
}

/// The last `.`-separated part of a file name, lower-cased (`Game.CUE` is `cue`); none without a
/// dot, with nothing before it (`.cue`) or nothing after it.
pub fn extension(name: &str) -> Option<String> {
    let (stem, ext) = name.rsplit_once('.')?;
    (!stem.is_empty() && !ext.is_empty()).then(|| ext.to_ascii_lowercase())
}

/// The three descriptors of a ROM set (ADR-048 point 4, A11 point 7).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SetKind {
    Cue,
    Gdi,
    M3u,
}

/// The descriptor kind a member name has, by its extension: the one rule the import helper
/// recognises sets by and Platform1's mock holds a scenario set to (A11 point 7: a set's first
/// member is its descriptor).
pub fn set_kind(name: &str) -> Option<SetKind> {
    match extension(name)?.as_str() {
        "cue" => Some(SetKind::Cue),
        "gdi" => Some(SetKind::Gdi),
        "m3u" => Some(SetKind::M3u),
        _ => None,
    }
}

/// The name of the descriptor whose track or disc an entry's primary member is (ADR-048 A26 point
/// 2), given its members' names in the order `check_member_order` holds: a cue's or a gdi's own; an
/// m3u's first disc's, which follows the m3u, or the m3u's own when that disc is a plain image. A
/// track is never one, whatever its name ends in. A single file is its own; `""` for no name at all.
/// The import helper and the mover both ask here, so they group a set alike.
pub fn disc_descriptor<'a>(names: impl IntoIterator<Item = &'a str>) -> &'a str {
    let mut names = names.into_iter();
    let first = names.next().unwrap_or("");
    if set_kind(first) != Some(SetKind::M3u) {
        return first;
    }
    names
        .next()
        .filter(|disc| matches!(set_kind(disc), Some(SetKind::Cue | SetKind::Gdi)))
        .unwrap_or(first)
}

/// Why an entry's members are not in the order `OpenRom` serves (`check_member_order`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MemberOrderError {
    /// The primary index (carried) is at or past the last member (or there is no member).
    PrimaryNamesNoMember(usize),
    /// A set (more than one member) whose first member is no descriptor (m3u, cue or gdi).
    FirstIsNoDescriptor,
    /// A set whose primary is its first member, the descriptor: the primary is a file the
    /// descriptor names.
    PrimaryIsDescriptor,
}

impl std::fmt::Display for MemberOrderError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::PrimaryNamesNoMember(p) => write!(f, "its primary {p} names no member"),
            Self::FirstIsNoDescriptor => {
                write!(
                    f,
                    "a set's first member is its descriptor (m3u, cue or gdi)"
                )
            }
            Self::PrimaryIsDescriptor => {
                write!(
                    f,
                    "a set's primary is a file its descriptor names, never the descriptor"
                )
            }
        }
    }
}

/// The member order of a ROM entry (ADR-048 A11 point 7), the one rule the import helper writes,
/// the index is read with, the mover accepts and Platform1's mock holds a scenario to: a single
/// file is its own primary (0); a set (more than one member) has its descriptor first, the one an
/// app opens (`first`, the first member's name; `members` counts them), and its primary is one of
/// the files the descriptor names, so never member 0.
pub fn check_member_order(
    first: &str,
    members: usize,
    primary: usize,
) -> Result<(), MemberOrderError> {
    if primary >= members {
        return Err(MemberOrderError::PrimaryNamesNoMember(primary));
    }
    if members > 1 {
        if set_kind(first).is_none() {
            return Err(MemberOrderError::FirstIsNoDescriptor);
        }
        if primary == 0 {
            return Err(MemberOrderError::PrimaryIsDescriptor);
        }
    }
    Ok(())
}

/// Why an entry's disc count does not fit its members (`check_disc_count`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DiscCountError {
    /// The count (carried) is 0, more than the members, or, for an m3u, every member: its
    /// playlist is no disc.
    OutOfRange(usize),
    /// More than one disc (carried) in an entry whose first member is no m3u.
    ManyWithoutM3u(usize),
}

impl std::fmt::Display for DiscCountError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::OutOfRange(n) => write!(
                f,
                "its {n} discs do not fit its members (at least 1, at most one per file after \
                 an m3u playlist)"
            ),
            Self::ManyWithoutM3u(n) => {
                write!(f, "its {n} discs need an m3u as its first member")
            }
        }
    }
}

/// The disc count of a ROM entry (`discs`), the one rule the import helper's wire, the index and
/// Platform1's mock hold it to. The count itself is the import helper's (`ruya-romimport`'s
/// `sets::Set::discs`: an m3u's resolved discs, a cue or gdi one, a loose file one); this checks
/// it against the members (`first`, the first member's name; `members` counts them): a single
/// file, a cue and a gdi are 1 disc, and only an m3u first member holds more, at most one per
/// member after the playlist.
pub fn check_disc_count(first: &str, members: usize, discs: usize) -> Result<(), DiscCountError> {
    if discs == 0 || discs > members {
        return Err(DiscCountError::OutOfRange(discs));
    }
    if discs > 1 {
        if set_kind(first) != Some(SetKind::M3u) {
            return Err(DiscCountError::ManyWithoutM3u(discs));
        }
        if discs == members {
            return Err(DiscCountError::OutOfRange(discs));
        }
    }
    Ok(())
}

/// The digits of a SHA-1 in hex.
pub const SHA1_HEX: usize = 40;

/// A ROM's SHA-1 as the collection and the consent keys write it (ADR-048 A10 point 6, the key
/// `rom.<sha1>`): exactly 40 lowercase hex digits, so one ROM has one spelling.
pub fn valid_sha1(sha1: &str) -> bool {
    lower_hex(sha1, SHA1_HEX)
}

/// Exactly `len` digits of `[0-9a-f]`.
fn lower_hex(s: &str, len: usize) -> bool {
    s.len() == len && s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// The entry id of a ROM entry from `ENTRY_ID_BYTES` random bytes: opaque, never derived from a
/// path, a title or the content, and stable because the service stores it (a move keeps it). The
/// caller draws the bytes from the system's random source (`/dev/urandom`); this crate has no
/// dependencies and no I/O, so every service and the host tests can link it.
pub fn entry_id_from(random: [u8; ENTRY_ID_BYTES]) -> String {
    lower_hex_of(&random)
}

/// `bytes` as lowercase hex, two digits each.
fn lower_hex_of(bytes: &[u8]) -> String {
    use std::fmt::Write;
    bytes.iter().fold(String::new(), |mut hex, byte| {
        let _ = write!(hex, "{byte:02x}");
        hex
    })
}

/// The longest version token of a ROM entry's picture (RUY-1796).
pub const MAX_ART_TOKEN: usize = 16;
/// The random bytes of one art token ([`art_token_from`]): their hex fills [`MAX_ART_TOKEN`].
pub const ART_TOKEN_BYTES: usize = MAX_ART_TOKEN / 2;

/// A new version token of a ROM entry's picture from [`ART_TOKEN_BYTES`] random bytes (RUY-1797:
/// a stored picture gets a new one each time), as [`entry_id_from`] makes an id: the caller draws
/// the bytes, this crate formats them, always a [`valid_art_token`].
pub fn art_token_from(random: [u8; ART_TOKEN_BYTES]) -> String {
    lower_hex_of(&random)
}
/// The extension of an art file: the art store keeps WebP only.
pub const ART_EXTENSION: &str = "webp";

/// Which picture of a ROM entry an art file is (ADR-048 A35 points 10 and 11): one file per entry
/// and role. The names are Library1's art roles.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum ArtRole {
    /// The box art.
    Cover,
    /// A picture of the running game, drawn behind it.
    Snap,
    /// The picture of its title screen, when there is no snap.
    Title,
}

impl ArtRole {
    pub const ALL: [ArtRole; 3] = [ArtRole::Cover, ArtRole::Snap, ArtRole::Title];

    pub fn as_str(self) -> &'static str {
        match self {
            ArtRole::Cover => "cover",
            ArtRole::Snap => "snap",
            ArtRole::Title => "title",
        }
    }

    pub fn from_word(word: &str) -> Option<ArtRole> {
        ArtRole::ALL.into_iter().find(|r| r.as_str() == word)
    }
}

impl std::fmt::Display for ArtRole {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

/// The version token of a ROM entry's picture (GameData1's `art`, RUY-1796): 1 to
/// [`MAX_ART_TOKEN`] characters of `[0-9a-z]`, so it is safe in a file name and a new one names a
/// new file (a reader's cache of the old one is never served for it).
pub fn valid_art_token(token: &str) -> bool {
    !token.is_empty()
        && token.len() <= MAX_ART_TOKEN
        && token
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
}

/// The file name of an entry's `role` picture, `<entry-id>-<role>-<token>.webp`; `None` when `entry`
/// is not a [`valid_entry_id`] or `token` not a [`valid_art_token`]. The one place that makes the
/// name; [`parse_art_file_name`] is the one that reads it.
pub fn art_file_name(entry: &str, role: ArtRole, token: &str) -> Option<String> {
    (valid_entry_id(entry) && valid_art_token(token))
        .then(|| format!("{entry}-{role}-{token}.{ART_EXTENSION}"))
}

/// The folder of the ROM entries' pictures (tmpfiles.d/ruyaos.conf, 2750 ruya-gamedata:ruya-shell):
/// the one place its path is written. ruya-gamedata stores art there; ruya-library serves
/// [`art_path`] to the shell, which reads it through the folder's group.
pub const ART_DIR: &str = "/var/lib/ruyaos/romart";

/// The full path of an entry's `role` picture, [`ART_DIR`] and its [`art_file_name`]; `None` when
/// `entry` is not a [`valid_entry_id`] or `token` not a [`valid_art_token`] (so a token that is ""
/// - no such picture - or hostile never names a file).
pub fn art_path(entry: &str, role: ArtRole, token: &str) -> Option<String> {
    art_file_name(entry, role, token).map(|name| format!("{ART_DIR}/{name}"))
}

/// The entry id, the role and the token of an art file name ([`art_file_name`]'s exact form);
/// `None` for any other name, so an odd name in the art folder is never served.
pub fn parse_art_file_name(name: &str) -> Option<(&str, ArtRole, &str)> {
    let stem = name.strip_suffix(ART_EXTENSION)?.strip_suffix('.')?;
    let (entry, rest) = stem.split_once('-')?;
    let (role, token) = rest.split_once('-')?;
    let role = ArtRole::from_word(role)?;
    (valid_entry_id(entry) && valid_art_token(token)).then_some((entry, role, token))
}

/// After an [`art_file_name`] in its [`art_temp_name`]: the suffix `ruya_fs::temp_name` adds
/// (ruya-gamedata's tests hold the two together).
const ART_TEMP_SUFFIX: &str = ".tmp";

/// The name an art file is written under before its rename into place: its [`art_file_name`] and
/// `.tmp`. Never an art file name itself; [`is_art_temp_name`] knows it.
pub fn art_temp_name(entry: &str, role: ArtRole, token: &str) -> Option<String> {
    art_file_name(entry, role, token).map(|name| format!("{name}{ART_TEMP_SUFFIX}"))
}

/// The entry id, the role and the token of an [`art_temp_name`]; `None` for any other name.
pub fn parse_art_temp_name(name: &str) -> Option<(&str, ArtRole, &str)> {
    parse_art_file_name(name.strip_suffix(ART_TEMP_SUFFIX)?)
}

/// Whether `name` is an [`art_temp_name`] (a write that was cut short leaves one).
pub fn is_art_temp_name(name: &str) -> bool {
    parse_art_temp_name(name).is_some()
}

/// Plain text as the services keep and show it (a title, a name, a region; RUY-1153, the rule of
/// ruya-inputd's profile strings): no control character, no bidirectional override or isolate
/// (U+202A..U+202E, U+2066..U+2069), which would reorder what the shell shows around it. Length
/// and emptiness are each caller's.
pub fn plain_text(s: &str) -> bool {
    s.chars().all(plain_char)
}

/// One character of [`plain_text`] (a caller that shows somebody else's text replaces the others,
/// RUY-1309).
pub fn plain_char(c: char) -> bool {
    !(c.is_control()
        || ('\u{202a}'..='\u{202e}').contains(&c)
        || ('\u{2066}'..='\u{2069}').contains(&c))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_manage_page_is_500_as_the_contracts_state() {
        // GameData1.xml and Platform1.xml say "500" for ListEntries, Delete and EntriesChanged.
        assert_eq!(MAX_PAGE, 500);
    }

    /// ADR-048 A33 point 1: 1 to 32 entry ids, one malformed refuses the list, a repeated one
    /// stays once at its first place.
    #[test]
    fn a_box_art_call_takes_1_to_32_entry_ids_each_once() {
        let id = |n: usize| format!("{n:032x}");
        let list = |ns: &[usize]| ns.iter().map(|n| id(*n)).collect::<Vec<_>>();
        assert_eq!(art_ids(Vec::new()), None);
        let full: Vec<String> = (0..MAX_ART_IDS).map(id).collect();
        assert_eq!(art_ids(full.clone()), Some(full));
        assert_eq!(art_ids((0..33).map(id).collect()), None);
        assert_eq!(art_ids(vec![id(1); 33]), None, "33 names of one entry");
        assert_eq!(art_ids(list(&[2, 1, 2, 3, 1])), Some(list(&[2, 1, 3])));
        for bad in ["", "x", "../1", &id(10).to_uppercase()] {
            assert_eq!(art_ids(vec![id(1), bad.to_owned()]), None, "{bad:?}");
        }
    }

    #[test]
    fn set_descriptors_by_extension() {
        assert_eq!(set_kind("Game.CUE"), Some(SetKind::Cue));
        assert_eq!(set_kind("Game.gdi"), Some(SetKind::Gdi));
        assert_eq!(set_kind("Game (Disc 1).m3u"), Some(SetKind::M3u));
        for no in ["Game.bin", "cue", ".cue", "Game.cue.bin", "Game."] {
            assert_eq!(set_kind(no), None, "{no:?}");
        }
    }

    /// ADR-048 A26 point 2: the descriptor of the disc the primary is on.
    #[test]
    fn a_primarys_descriptor_is_its_own_discs() {
        for (names, want) in [
            (&["Game.nes"][..], "Game.nes"),
            (&["Game.gdi", "t1.bin", "t2.raw", "t3.bin"], "Game.gdi"),
            (&["Game.cue", "t1.bin"], "Game.cue"),
            (
                &["Game.m3u", "d1.gdi", "t1.bin", "t3.bin", "d2.cue", "u1.bin"],
                "d1.gdi",
            ),
            // The first disc is a plain image, whatever the second one is.
            (&["Game.m3u", "d1.chd", "d2.gdi", "t1.bin"], "Game.m3u"),
            // A track named like a descriptor is none, in a set of its own and in an m3u's disc.
            (&["Game.cue", "a.gdi", "b.bin"], "Game.cue"),
            (&["Game.gdi", "t1.bin", "t2.cue", "t3.bin"], "Game.gdi"),
            (&["Game.m3u", "d1.cue", "a.gdi", "b.bin"], "d1.cue"),
            (
                &["Game.m3u", "d1.gdi", "t1.bin", "t2.cue", "t3.bin"],
                "d1.gdi",
            ),
            (&[], ""),
        ] {
            assert_eq!(disc_descriptor(names.iter().copied()), want, "{names:?}");
        }
    }

    #[test]
    fn member_order_accepts_a_file_and_a_set_with_its_descriptor_first() {
        use MemberOrderError::*;
        // A single file is its own primary, whatever its name (a descriptor alone included).
        assert_eq!(check_member_order("Game.nes", 1, 0), Ok(()));
        assert_eq!(check_member_order("Game.cue", 1, 0), Ok(()));
        assert_eq!(
            check_member_order("Game.nes", 1, 1),
            Err(PrimaryNamesNoMember(1))
        );
        assert_eq!(
            check_member_order("Game.nes", 0, 0),
            Err(PrimaryNamesNoMember(0))
        );
        // A set: the descriptor first, the primary one of the files it names.
        for descriptor in ["Game.cue", "Game.GDI", "Game.m3u"] {
            assert_eq!(check_member_order(descriptor, 3, 1), Ok(()), "{descriptor}");
            assert_eq!(check_member_order(descriptor, 3, 2), Ok(()), "{descriptor}");
            assert_eq!(
                check_member_order(descriptor, 3, 0),
                Err(PrimaryIsDescriptor)
            );
            assert_eq!(
                check_member_order(descriptor, 3, 3),
                Err(PrimaryNamesNoMember(3))
            );
        }
    }

    #[test]
    fn member_order_refuses_a_set_without_its_descriptor_first() {
        use MemberOrderError::*;
        // The descriptor is not first, or there is none: the order OpenRom serves is lost.
        assert_eq!(
            check_member_order("Track 01.bin", 2, 1),
            Err(FirstIsNoDescriptor)
        );
        assert_eq!(
            check_member_order("Track 01.bin", 2, 0),
            Err(FirstIsNoDescriptor)
        );
        // 128 members (the cap): a descriptor and 127 files, or 128 files with no descriptor.
        assert_eq!(check_member_order("Big.cue", 128, 1), Ok(()));
        assert_eq!(check_member_order("Big.cue", 128, 127), Ok(()));
        assert_eq!(
            check_member_order("Big.cue", 128, 128),
            Err(PrimaryNamesNoMember(128))
        );
        assert_eq!(
            check_member_order("t000.bin", 128, 0),
            Err(FirstIsNoDescriptor)
        );
        assert_eq!(
            check_member_order("t000.bin", 128, 1),
            Err(FirstIsNoDescriptor)
        );
    }

    #[test]
    fn member_order_errors_read_as_sentences() {
        assert_eq!(
            MemberOrderError::PrimaryNamesNoMember(3).to_string(),
            "its primary 3 names no member"
        );
        assert!(MemberOrderError::FirstIsNoDescriptor
            .to_string()
            .contains("descriptor"));
        assert!(MemberOrderError::PrimaryIsDescriptor
            .to_string()
            .contains("never the descriptor"));
    }

    #[test]
    fn disc_count_is_one_unless_an_m3u_comes_first() {
        // A single file, a cue and a gdi are one disc.
        assert_eq!(check_disc_count("Game.nes", 1, 1), Ok(()));
        assert_eq!(check_disc_count("Game.cue", 3, 1), Ok(()));
        assert_eq!(check_disc_count("Game.gdi", 4, 1), Ok(()));
        // An m3u holds up to one disc per member after its playlist.
        assert_eq!(check_disc_count("Game.m3u", 3, 2), Ok(()));
        assert_eq!(check_disc_count("Game.M3U", 5, 2), Ok(()));
        assert_eq!(check_disc_count("Game.m3u", 2, 1), Ok(()));
        assert_eq!(check_disc_count("Big.m3u", 128, 127), Ok(()));
    }

    #[test]
    fn disc_count_refuses_zero_too_many_and_many_without_an_m3u() {
        use DiscCountError::*;
        assert_eq!(check_disc_count("Game.nes", 1, 0), Err(OutOfRange(0)));
        assert_eq!(check_disc_count("Game.m3u", 3, 0), Err(OutOfRange(0)));
        // One member with two discs, and more discs than members.
        assert_eq!(check_disc_count("Game.nes", 1, 2), Err(OutOfRange(2)));
        assert_eq!(check_disc_count("Game.m3u", 1, 2), Err(OutOfRange(2)));
        assert_eq!(check_disc_count("Game.m3u", 3, 4), Err(OutOfRange(4)));
        // The playlist is no disc: an m3u of 3 members holds at most 2.
        assert_eq!(check_disc_count("Game.m3u", 3, 3), Err(OutOfRange(3)));
        // More than one disc without an m3u first.
        assert_eq!(check_disc_count("Game.cue", 3, 2), Err(ManyWithoutM3u(2)));
        assert_eq!(check_disc_count("Game.gdi", 4, 2), Err(ManyWithoutM3u(2)));
        assert_eq!(check_disc_count("d1.bin", 3, 2), Err(ManyWithoutM3u(2)));
        assert!(OutOfRange(4).to_string().contains("4 discs"));
        assert!(OutOfRange(4).to_string().contains("do not fit its members"));
        assert!(ManyWithoutM3u(2).to_string().contains("m3u"));
    }

    #[test]
    fn plain_text_refuses_controls_and_direction_overrides() {
        for ok in [
            "",
            "Super Mario Bros. (World)",
            "Pok\u{e9}mon",
            "\u{30c9}\u{30e9}\u{30af}\u{30a8}",
            "a\u{200e}b",
        ] {
            assert!(plain_text(ok), "{ok:?}");
        }
        for bad in [
            "a\0b",
            "a\nb",
            "a\tb",
            "a\u{7f}b",
            "a\u{85}b",
            "a\u{202a}b",
            "a\u{202e}b",
            "a\u{2066}b",
            "a\u{2069}b",
        ] {
            assert!(!plain_text(bad), "{bad:?}");
        }
    }

    #[test]
    fn profile_ids() {
        for ok in ["p3", "guest", "a", "A_b-9", &"x".repeat(32)] {
            assert!(valid_profile_id(ok), "{ok}");
        }
        for bad in [
            "",
            "a/b",
            "a b",
            "a.b",
            "../x",
            "p\u{e9}",
            "p\0",
            &"x".repeat(33),
        ] {
            assert!(!valid_profile_id(bad), "{bad}");
        }
    }

    #[test]
    fn user_names_round_trip() {
        assert_eq!(user_of("p3"), "ruya-p3");
        assert_eq!(home_of("p3"), "/var/home/ruya-p3");
        assert_eq!(profile_of_user("ruya-p3"), Some("p3"));
        assert_eq!(profile_of_user(&user_of("a_b-1")), Some("a_b-1"));
        for bad in ["root", "ruya-", "p3", "ruya-a/b", "ruya-ruya x", ""] {
            assert_eq!(profile_of_user(bad), None, "{bad}");
        }
        assert_eq!(profile_of_user(&user_of(&"x".repeat(33))), None);
    }

    #[test]
    fn item_ids() {
        assert_eq!(
            parse_item("flatpak:org.example.Racer"),
            Some(ItemId::Flatpak("org.example.Racer"))
        );
        assert_eq!(
            parse_item(&flatpak_item("a.b.C")),
            Some(ItemId::Flatpak("a.b.C"))
        );
        assert_eq!(parse_item("steam:70"), Some(ItemId::Steam("70")));
        assert_eq!(parse_item(&steam_item("70")), Some(ItemId::Steam("70")));
        assert_eq!(
            parse_item("steam:4294967295"),
            Some(ItemId::Steam("4294967295"))
        );
        for bad in [
            "",
            "flatpak:",
            "steam:",
            "steam:7a",
            "steam:-1",
            "steam: 70",
            "steam:12345678901",
            "Steam:70",
            "org.example.Racer",
            "play:x",
            ":70",
        ] {
            assert_eq!(parse_item(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn system_ids() {
        for ok in [
            "snes",
            "ps_2",
            "a",
            "n64",
            "_",
            "0",
            &"x".repeat(32),
            "allx",
            "manager",
        ] {
            assert!(valid_system_id(ok), "{ok}");
        }
        for bad in [
            "",
            &"x".repeat(33),
            "SNES",
            "Snes",
            "ps-2",
            "a b",
            "a/b",
            "a.b",
            "p\u{e9}",
            "p\0",
            "all",
            "manage",
        ] {
            assert!(!valid_system_id(bad), "{bad:?}");
        }
    }

    #[test]
    fn entry_ids_are_opaque_hex_and_distinct() {
        let id = entry_id_from([0xab; ENTRY_ID_BYTES]);
        assert_eq!(id, "ab".repeat(16));
        assert!(valid_entry_id(&id));
        assert!(valid_entry_id(&entry_id_from([0; ENTRY_ID_BYTES])));
        // N different draws are N different ids, each valid.
        let mut seen = std::collections::HashSet::new();
        for n in 0..1000u32 {
            let mut bytes = [0u8; ENTRY_ID_BYTES];
            bytes[..4].copy_from_slice(&n.to_le_bytes());
            bytes[15] = 0x5a;
            let id = entry_id_from(bytes);
            assert!(valid_entry_id(&id), "{id}");
            assert!(seen.insert(id), "{n}");
        }
        for bad in [
            "",
            "ab",
            &"a".repeat(31),
            &"a".repeat(33),
            &"A".repeat(32),
            &"g".repeat(32),
            &"-".repeat(32),
            "../../etc/passwd/../../../ab",
        ] {
            assert!(!valid_entry_id(bad), "{bad:?}");
        }
    }

    /// RUY-2329: the console, or a drive's id; never another word, a path or a volume.
    #[test]
    fn a_location_is_the_console_or_an_id() {
        let drive = "0a".repeat(16);
        for id in [INTERNAL_LOCATION, &drive] {
            assert!(valid_location_id(id), "{id}");
        }
        for bad in [
            "",
            "Internal",
            "sdb1",
            "/run/media/x",
            &drive[1..],
            &drive.to_uppercase(),
        ] {
            assert!(!valid_location_id(bad), "{bad:?}");
        }
    }

    #[test]
    fn a_sha1_has_one_spelling() {
        assert!(valid_sha1(&"0123456789abcdef".repeat(3)[..40]));
        assert!(valid_sha1(&"f".repeat(40)));
        for bad in [
            "",
            &"a".repeat(39),
            &"a".repeat(41),
            &"A".repeat(40),
            &"g".repeat(40),
            &format!("{} ", "a".repeat(39)),
        ] {
            assert!(!valid_sha1(bad), "{bad:?}");
        }
    }

    /// RUY-1797: a drawn art token is the bytes' hex, at most MAX_ART_TOKEN long, always a valid
    /// token, and different bytes are different tokens.
    #[test]
    fn art_tokens_are_the_drawn_bytes_in_hex() {
        assert_eq!(art_token_from([0xab; ART_TOKEN_BYTES]), "ab".repeat(8));
        assert_eq!(art_token_from([0; ART_TOKEN_BYTES]).len(), MAX_ART_TOKEN);
        let mut seen = std::collections::HashSet::new();
        for n in 0..1000u32 {
            let mut bytes = [0u8; ART_TOKEN_BYTES];
            bytes[..4].copy_from_slice(&n.to_le_bytes());
            let token = art_token_from(bytes);
            assert!(valid_art_token(&token), "{token}");
            assert!(seen.insert(token), "{n}");
        }
    }

    /// RUY-1796: an art file name is `<entry-id>-<role>-<token>.webp` and nothing else; the parser reads
    /// back exactly what the builder makes and refuses every other name.
    #[test]
    fn art_file_names_round_trip_and_nothing_else_parses() {
        let entry = entry_id_from([7; ENTRY_ID_BYTES]);
        for token in ["a", "0", "3f2a9c01", &"z".repeat(MAX_ART_TOKEN)] {
            for (role, word) in ArtRole::ALL.into_iter().zip(["cover", "snap", "title"]) {
                let name = art_file_name(&entry, role, token).unwrap();
                assert_eq!(name, format!("{entry}-{word}-{token}.webp"));
                let parsed = Some((entry.as_str(), role, token));
                assert_eq!(parse_art_file_name(&name), parsed);
                let temp = art_temp_name(&entry, role, token).unwrap();
                assert_eq!(temp, format!("{name}.tmp"));
                assert!(is_art_temp_name(&temp));
                assert_eq!(parse_art_temp_name(&temp), parsed);
                assert!(!is_art_temp_name(&name));
                assert_eq!(parse_art_file_name(&temp), None, "a temp name is never art");
            }
        }
        for bad in [
            "",
            "A",
            "a-b",
            "a.b",
            "a/b",
            "ä",
            &"z".repeat(MAX_ART_TOKEN + 1),
        ] {
            assert!(!valid_art_token(bad), "{bad:?}");
            assert_eq!(art_file_name(&entry, ArtRole::Cover, bad), None, "{bad:?}");
        }
        assert_eq!(art_file_name("abc", ArtRole::Cover, "a"), None);
        for odd in [
            format!("{entry}-cover-a.png"),
            format!("{entry}-cover-A.webp"),
            format!("{entry}-Cover-a.webp"),
            format!("{entry}-boxart-a.webp"),
            format!("{entry}-a.webp"),
            format!("{entry}--a.webp"),
            format!("{entry}cover-a.webp"),
            format!("{entry}-cover-.webp"),
            format!(".{entry}-cover-a.webp"),
            format!("{entry}-cover-a.webp.tmp.tmp"),
            format!("{entry}-cover-a-b.webp"),
            format!("{entry}-cover-awebp"),
            format!("x{entry}-cover-a.webp"),
            "ABCDEF0123456789ABCDEF0123456789-cover-a.webp".to_owned(),
            "..webp".to_owned(),
            ".tmp".to_owned(),
        ] {
            assert_eq!(parse_art_file_name(&odd), None, "{odd}");
            assert!(!is_art_temp_name(&odd), "{odd}");
        }
    }

    /// RUY-1799: the path a reader opens is the art folder and the one file name, and only a
    /// valid entry and token make one.
    #[test]
    fn an_art_path_is_the_folder_and_the_file_name() {
        let entry = entry_id_from([7; ENTRY_ID_BYTES]);
        assert_eq!(
            art_path(&entry, ArtRole::Snap, "3f2a9c01"),
            Some(format!("/var/lib/ruyaos/romart/{entry}-snap-3f2a9c01.webp"))
        );
        assert_eq!(
            art_path(&entry, ArtRole::Cover, ""),
            None,
            "no token, no art"
        );
        assert_eq!(art_path(&entry, ArtRole::Cover, "../x"), None);
        assert_eq!(art_path("abc", ArtRole::Cover, "a"), None);
    }

    #[test]
    fn rom_items_round_trip() {
        let entry = entry_id_from([7; ENTRY_ID_BYTES]);
        let item = rom_item(&entry);
        assert_eq!(item, format!("rom:{entry}"));
        assert_eq!(parse_item(&item), Some(ItemId::Rom(&entry)));
        for bad in [
            "rom:",
            "rom:abc",
            "rom:ABCDEF0123456789ABCDEF0123456789",
            "rom:../x",
            "Rom:07070707070707070707070707070707",
            "rom:0707070707070707070707070707070700",
        ] {
            assert_eq!(parse_item(bad), None, "{bad:?}");
        }
    }
}
