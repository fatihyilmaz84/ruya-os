//! The systems the collection knows (ADR-048 A8, A10 point 7): one data file,
//! `/usr/share/ruyaos/systems.toml`, with an id, a display name and the libretro database name per
//! system, an optional list of file `extensions` (ADR-048 A11 point 6) and the optional `dat` set
//! of its identification dat (ADR-048 A14), and nothing else (no BIOS: owner decision (a)). The
//! id grammar is `ruya_ids`'s
//! (`valid_system_id`: `[a-z0-9_]{1,32}`, `all` and `manage` reserved); this crate is the one
//! reader of the file, shared by `ruya-gamedata` (its `ListSystems`) and `ruya-platform` (the
//! `roms.<system>` keys it accepts); neither has a second parser (a test holds that).
//!
//! ```toml
//! [[system]]
//! id = "nes"
//! name = "Nintendo Entertainment System"
//! libretro = "Nintendo - Nintendo Entertainment System"
//! dat = "no-intro"       # optional: "no-intro" or "redump"
//! extensions = ["nes"]   # optional: lowercase [a-z0-9]{1,8}, each once per system
//! ```
//!
//! An extension names one system. One that two systems both mean (`pbp` names the PlayStation and
//! the PSP) is written under each and listed in the top-level `shared_extensions`: the file says so,
//! and a file with a double claim that does not (or a `shared_extensions` entry no two systems
//! claim) is refused whole (RUY-1876). The extensions no system may list are `NOT_SYSTEM_EXTENSIONS`
//! (archives, the generic `rom`, the set descriptors `cue` and `m3u`) and those of `disc_images`.
//! The other top-level key, `disc_images` (ADR-048 A16 point 3), lists the extensions of the
//! disc images no single system owns (`["bin", "iso", "img", "chd"]`).
//!
//! [`Systems::group`] is the one rule for what an entry is to the collection by its names (A16
//! point 3 and A20, which amend A11 point 6): a system id, a game that needs a system, an entry
//! only its bytes can tell (Unchecked), or not a game. It is the allowlist of A20 point 1: a file
//! is a ROM candidate only when a system lists its extension, it is a disc image, or it is a set
//! (the archives the helper unpacks are the helper's own `names::archive_kind`). The import
//! helper's scan and staging filter and `ruya-gamedata`'s mover call it; [`title`] is an entry's
//! title when no database entry matched it.
//!
//! A system may also carry `[[system.signature]]` blocks (ADR-048 A18; the grammar, limits and
//! matcher are the `signature` module's), and the top-level `signed_extensions` names the system
//! extensions that make a file a game only through its bytes (A20 point 2), as `disc_images` does:
//! [`Systems::group_signed`] decides such an entry by its own bytes, read through [`ReadAt`]
//! within fixed bounds; its callers hand it an [`OpenOnRead`], so a file it does not read is never
//! opened.
//!
//! A system may also carry a copier-header rule, `header = { size = 512, size_mod = 1024 }` (ADR-048
//! A23): [`Systems::header_len`] is the one computation of the bytes before the dump, and an
//! entry's hashes are of the bytes after them ([`after_header`]).

use std::io;
use std::path::Path;

use serde::Deserialize;

#[cfg(any(test, feature = "fixtures"))]
pub mod fixture;
mod signature;

use signature::FromByte;
pub use signature::{
    Boot, OpenOnRead, ReadAt, MAX_BLOCKS, MAX_MATCH, MAX_MATCHES, MAX_READ, MAX_READS, MAX_ROOT,
    READ_LIMIT, XDVDFS_BASES, XDVDFS_MAGIC,
};

/// The image's systems file.
pub const SYSTEMS_FILE: &str = "/usr/share/ruyaos/systems.toml";
/// The image's systems file as built into a developer tool (feature `image-copy`): a tool off the
/// console knows the image's systems (ruya-platform's mock, RUY-1307; `ruya-pack rom-hash`,
/// RUY-2065). A service of the console reads [`SYSTEMS_FILE`].
#[cfg(feature = "image-copy")]
pub const IMAGE_SYSTEMS: &str = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
/// The largest systems file read, in bytes.
pub const MAX_SYSTEMS_FILE: usize = 64 * 1024;
/// The longest display name or libretro database name, in bytes.
pub const MAX_NAME: usize = 128;
/// The longest file extension, in bytes (`[a-z0-9]{1,MAX_EXTENSION}`).
pub const MAX_EXTENSION: usize = 8;
/// The extensions no system lists (RUY-1876): archives the import unpacks (`zip`, `7z`), the generic
/// `rom` and the set descriptors `cue` and `m3u` (a set is always a game, A16 point 3). `gdi` is
/// not here: it is the Dreamcast's alone.
pub const NOT_SYSTEM_EXTENSIONS: [&str; 5] = ["zip", "7z", "rom", "cue", "m3u"];
/// The first 8 bytes of a CHD container (MAME's `src/lib/util/chd.h`, the header's tag): a `.chd`
/// that holds no system's signature is still a game that needs a system when it starts with them
/// (ADR-048 A20 point 3, until the CHD amendment: owner question RUY-1906).
pub const CHD_MAGIC: &[u8; 8] = b"MComprHD";
/// The disc-image extension of a CHD container.
const CHD_EXTENSION: &str = "chd";
/// The largest `size_mod` of a copier-header rule, in bytes (ADR-048 A23 point 2), so a header is
/// always shorter.
pub const MAX_HEADER_MOD: u32 = 1024 * 1024;
/// The most systems one app's `x-ruya-systems` value may name (ADR-048 A13.2).
pub const MAX_DECLARED_SYSTEMS: usize = 32;
/// The AppStream `<custom><value key=...>` an app names the systems it plays with (ADR-048
/// A13.2): read by ruya-library from an installed app's metainfo and by ruya-store from a
/// remote's catalogue, both validated by `Systems::declared` (RUY-1685).
pub const APPSTREAM_KEY: &str = "x-ruya-systems";

/// One system of the file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct System {
    pub id: String,
    pub name: String,
    pub libretro: String,
    /// The file extensions that name this system (lowercase, without the dot), in the file's order.
    /// Another system may list the same one.
    pub extensions: Vec<String>,
    /// The libretro-database set of the system's identification dat (ADR-048 A14); `None`: the
    /// system has no dat to fetch.
    pub dat: Option<DatSet>,
    /// The copier header its dumps may carry (ADR-048 A23); `None`: every file is hashed whole.
    pub header: Option<Header>,
}

/// A system's copier-header rule as the file writes it (ADR-048 A23 point 2): a file of L bytes
/// with L % `size_mod` == `size` and L > `size` starts with a header of `size` bytes that is no
/// part of the dump. `parse` holds 0 < `size` < `size_mod` <= [`MAX_HEADER_MOD`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)] // a rule: size and size_mod
pub struct Header {
    pub size: u32,
    pub size_mod: u32,
}

impl Header {
    /// The bytes of this header in a file of `len` bytes, 0 when it has none.
    fn in_len(self, len: u64) -> u64 {
        let size = u64::from(self.size);
        if len > size && len % u64::from(self.size_mod) == size {
            size
        } else {
            0
        }
    }
}

/// The part of `piece`, read `at` bytes into a file, that is after the file's first `header` bytes:
/// what a hash of the dump takes of it (ADR-048 A23 point 1).
pub fn after_header(piece: &[u8], at: u64, header: u64) -> &[u8] {
    let skip = usize::try_from(header.saturating_sub(at)).unwrap_or(usize::MAX);
    &piece[skip.min(piece.len())..]
}

/// The libretro-database set a system's identification dat belongs to, as the file writes it
/// (`dat = "no-intro"` or `dat = "redump"`; ADR-048 A14). Where the set lives on the network is
/// `ruya-romfetch`'s.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum DatSet {
    /// No-Intro: cartridges and downloads.
    NoIntro,
    /// Redump: optical discs.
    Redump,
}

impl DatSet {
    /// The value as the file writes it, which is also the set's folder in the database
    /// (`metadat/no-intro/`, `metadat/redump/`).
    pub fn as_str(self) -> &'static str {
        match self {
            DatSet::NoIntro => "no-intro",
            DatSet::Redump => "redump",
        }
    }
}

/// What an entry is to the collection (ADR-048 A16 point 3 and A20, amending A11 point 6), as
/// [`Systems::group`] decides it by its names and [`Systems::group_signed`] by its bytes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Group<'a> {
    /// A game of the one system its extension names (an unidentified one is imported there), or of
    /// the one system whose signature its primary holds.
    System(&'a str),
    /// A game whose system the player gives in the ROM Manager (A20 point 4): a set no signature
    /// or extension decides, a file of an extension several systems list that no signature
    /// decides, a signature conflict, or a CHD container. Its index `system` is `""`.
    NeedsSystem,
    /// By its names only (`Systems::group`; `group_signed` never returns it): an entry that is not
    /// a set and whose primary's extension is in `disc_images` or `signed_extensions` (A20 point
    /// 3). Only its bytes tell its system, or that it is not a game. An archive member of this
    /// group is `""` in the scan and the staging filter, and the mover signs it once unpacked.
    Unchecked,
    /// A file (on the drive or in an archive) outside A20 point 1's allowlist (a `README.txt`, a
    /// `.jpg`, a `.srm` save, a `.rom`), or one whose extension needs a signature that does not
    /// hold: never staged, never an entry, only counted.
    NotAGame,
}

impl<'a> Group<'a> {
    /// The group as the wire and the index write it: a system id, `""` for a game that needs a
    /// system and for one only its bytes can tell (the archive preview's row), `None` for not a
    /// game.
    pub fn id(self) -> Option<&'a str> {
        match self {
            Group::System(id) => Some(id),
            Group::NeedsSystem | Group::Unchecked => Some(""),
            Group::NotAGame => None,
        }
    }
}

/// How [`Systems::group_signed`] decided an entry's group (ADR-048 A18 point 2).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Decided {
    /// By its names ([`Systems::group`]) and, for an extension that needs a signature, by none
    /// holding: no signature applied, none held (not a game, or the set's or CHD's group), or
    /// several did.
    Extension,
    /// By the one system whose signature the primary member holds.
    Signature,
}

impl Decided {
    /// The value as a log or a scan entry writes it.
    pub fn as_str(self) -> &'static str {
        match self {
            Decided::Extension => "extension",
            Decided::Signature => "signature",
        }
    }
}

/// An entry's group as [`Systems::group_signed`] decides it (ADR-048 A18 point 2).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Signed<'a> {
    pub group: Group<'a>,
    pub by: Decided,
    /// On a conflict (two or more systems' signatures held), those systems in the file's order;
    /// the group then stays [`Group::NeedsSystem`]. Empty otherwise.
    pub conflict: Vec<&'a str>,
}

/// The title of an entry no database entry matched (ADR-048 A11 point 6): the file stem of its
/// first member (a set's descriptor), the name without its last extension. A name that only starts
/// with a dot (`.nes`) is its own stem.
pub fn title(file_name: &str) -> &str {
    match file_name.rsplit_once('.') {
        Some((stem, _)) if !stem.is_empty() => stem,
        _ => file_name,
    }
}

/// The systems, in the file's order, the disc-image extensions and the extensions that need a
/// signature.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Systems {
    systems: Vec<System>,
    disc_images: Vec<String>,
    /// System extensions that make a file a game only through its bytes (ADR-048 A20 point 2).
    signed_extensions: Vec<String>,
    /// The systems' signature blocks and the windows they read (ADR-048 A18).
    signatures: signature::Table,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // the file: `disc_images`, `shared_extensions`, `signed_extensions` and [[system]] blocks only
struct FileDoc {
    #[serde(default)]
    disc_images: Vec<String>,
    #[serde(default)]
    shared_extensions: Vec<String>,
    #[serde(default)]
    signed_extensions: Vec<String>,
    #[serde(default)]
    system: Vec<SystemDoc>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)] // a system: id, name, libretro and the optional extensions, dat, header and signature
struct SystemDoc {
    id: String,
    name: String,
    libretro: String,
    #[serde(default)]
    extensions: Vec<String>,
    #[serde(default)]
    dat: Option<DatSet>,
    #[serde(default)]
    header: Option<Header>,
    #[serde(default)]
    signature: Vec<signature::SignatureDoc>,
}

/// An extension of the file's `extensions` or of a file name: `[a-z0-9]{1,MAX_EXTENSION}`.
pub fn valid_extension(ext: &str) -> bool {
    !ext.is_empty()
        && ext.len() <= MAX_EXTENSION
        && ext
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit())
}

/// A display string of the service's files (the systems' names, an entry's title and region): not
/// empty, at most `max` bytes, and `ruya_ids::plain_text` (no control character, no direction
/// override).
pub fn display_text(text: &str, max: usize) -> bool {
    !text.is_empty() && text.len() <= max && ruya_ids::plain_text(text)
}

/// The file's `signed_extensions` held to ADR-048 A20 point 2: each a valid extension written
/// once, neither in `NOT_SYSTEM_EXTENSIONS` nor in `disc_images`, listed by at least one system,
/// and every system that lists it carries a signature block (else no file of it could ever be a
/// game).
fn check_signed_extensions(
    signed_extensions: &[String],
    disc_images: &[String],
    systems: &[System],
    signatures: &signature::Table,
) -> Result<(), String> {
    for (n, ext) in signed_extensions.iter().enumerate() {
        if !valid_extension(ext) {
            return Err(format!(
                "signed_extensions: the extension {ext:?} is not [a-z0-9]{{1,{MAX_EXTENSION}}}"
            ));
        }
        if signed_extensions[..n].contains(ext) {
            return Err(format!(
                "signed_extensions: the extension {ext:?} is written twice"
            ));
        }
        if NOT_SYSTEM_EXTENSIONS.contains(&ext.as_str()) || disc_images.contains(ext) {
            return Err(format!(
                "signed_extensions: the extension {ext:?} is an archive, rom, a set descriptor or a disc image"
            ));
        }
        let mut listing = systems
            .iter()
            .enumerate()
            .filter(|(_, s)| s.extensions.contains(ext))
            .peekable();
        if listing.peek().is_none() {
            return Err(format!(
                "signed_extensions: the extension {ext:?} is listed by no system"
            ));
        }
        if let Some((_, unsigned)) = listing.find(|(n, _)| !signatures.signs(*n)) {
            return Err(format!(
                "signed_extensions: system {} lists {ext:?} and carries no signature block",
                unsigned.id
            ));
        }
    }
    Ok(())
}

/// The systems' copier-header rules held to ADR-048 A23 points 2 and 3: the numbers of
/// [`Header`], and a system only its files' names decide, so whoever hashes a file knows the rule
/// before it reads a byte. That is no signature block and no extension of `shared_extensions`. An
/// extension of `disc_images` or `signed_extensions` is refused with them: no system lists the
/// first, and [`check_signed_extensions`] wants a signature block of whoever lists the second.
fn check_headers(
    shared_extensions: &[String],
    systems: &[System],
    signatures: &signature::Table,
) -> Result<(), String> {
    for (n, system) in systems.iter().enumerate() {
        let Some(Header { size, size_mod }) = system.header else {
            continue;
        };
        let id = &system.id;
        if size == 0 || size >= size_mod || size_mod > MAX_HEADER_MOD {
            return Err(format!(
                "system {id}: its header is {size} bytes over a multiple of {size_mod}, not 0 < size < size_mod <= {MAX_HEADER_MOD}"
            ));
        }
        if signatures.signs(n) {
            return Err(format!(
                "system {id}: it carries both a header rule and a signature block"
            ));
        }
        if let Some(ext) = system
            .extensions
            .iter()
            .find(|e| shared_extensions.contains(e))
        {
            return Err(format!(
                "system {id}: it carries a header rule and lists the shared extension {ext:?}"
            ));
        }
    }
    Ok(())
}

impl Systems {
    /// The systems of the text of a systems file; every rule broken is the error: larger than
    /// `MAX_SYSTEMS_FILE`, not TOML, a top-level key that is not `disc_images`, `shared_extensions`
    /// or `system`, a system key that is not `id`, `name`, `libretro`, `extensions`, `dat`, `header` or `signature`, an id
    /// outside `ruya_ids::valid_system_id` (so also `all` and `manage`), an id written twice, a name
    /// that is not `display_text`, an extension outside `valid_extension`, listed twice by one
    /// system or in `disc_images`, a system's extension that is in `disc_images` or
    /// `NOT_SYSTEM_EXTENSIONS`, an extension two systems claim that `shared_extensions` does not
    /// list (or a `shared_extensions` entry that is invalid, written twice or claimed by fewer than
    /// two systems), a `signed_extensions` entry that is invalid, written twice, in
    /// `NOT_SYSTEM_EXTENSIONS` or `disc_images`, listed by no system, or listed by a system without
    /// a signature block (ADR-048 A20 point 2), a `header` that breaks [`Header`]'s numbers or whose
    /// system has a signature block or a shared extension (A23 point 3), or no system at all.
    pub fn parse(text: &str) -> Result<Systems, String> {
        if text.len() > MAX_SYSTEMS_FILE {
            return Err(format!(
                "{} bytes, more than {MAX_SYSTEMS_FILE}",
                text.len()
            ));
        }
        let doc: FileDoc = toml::from_str(text).map_err(|e| e.to_string())?;
        let mut systems: Vec<System> = Vec::with_capacity(doc.system.len());
        let mut signed = Vec::new();
        for s in doc.system {
            if !ruya_ids::valid_system_id(&s.id) {
                return Err(format!(
                    "system id {:?} is not [a-z0-9_]{{1,32}} or is reserved",
                    s.id
                ));
            }
            if systems.iter().any(|known| known.id == s.id) {
                return Err(format!("system id {:?} is written twice", s.id));
            }
            for (what, value) in [("name", &s.name), ("libretro", &s.libretro)] {
                if !display_text(value, MAX_NAME) {
                    return Err(format!(
                        "system {}: its {what} is empty, longer than {MAX_NAME} bytes or has a control character",
                        s.id
                    ));
                }
            }
            for (n, ext) in s.extensions.iter().enumerate() {
                if !valid_extension(ext) {
                    return Err(format!(
                        "system {}: the extension {ext:?} is not [a-z0-9]{{1,{MAX_EXTENSION}}}",
                        s.id
                    ));
                }
                if s.extensions[..n].contains(ext) {
                    return Err(format!(
                        "system {}: the extension {ext:?} is written twice",
                        s.id
                    ));
                }
                if NOT_SYSTEM_EXTENSIONS.contains(&ext.as_str()) || doc.disc_images.contains(ext) {
                    return Err(format!(
                        "system {}: the extension {ext:?} names no single system (an archive, rom, a set descriptor or a disc image)",
                        s.id
                    ));
                }
            }
            if s.signature.len() > MAX_BLOCKS {
                return Err(format!(
                    "system {}: {} signature blocks, more than {MAX_BLOCKS}",
                    s.id,
                    s.signature.len()
                ));
            }
            if !s.signature.is_empty() {
                let blocks = s
                    .signature
                    .into_iter()
                    .map(|doc| signature::block(&s.id, doc))
                    .collect::<Result<Vec<_>, String>>()?;
                signed.push((systems.len(), blocks));
            }
            systems.push(System {
                id: s.id,
                name: s.name,
                libretro: s.libretro,
                extensions: s.extensions,
                dat: s.dat,
                header: s.header,
            });
        }
        if systems.is_empty() {
            return Err("names no system".into());
        }
        for (n, ext) in doc.disc_images.iter().enumerate() {
            if !valid_extension(ext) {
                return Err(format!(
                    "disc_images: the extension {ext:?} is not [a-z0-9]{{1,{MAX_EXTENSION}}}"
                ));
            }
            if doc.disc_images[..n].contains(ext) {
                return Err(format!(
                    "disc_images: the extension {ext:?} is written twice"
                ));
            }
        }
        for (n, ext) in doc.shared_extensions.iter().enumerate() {
            if !valid_extension(ext) {
                return Err(format!(
                    "shared_extensions: the extension {ext:?} is not [a-z0-9]{{1,{MAX_EXTENSION}}}"
                ));
            }
            if doc.shared_extensions[..n].contains(ext) {
                return Err(format!(
                    "shared_extensions: the extension {ext:?} is written twice"
                ));
            }
            let claims = systems
                .iter()
                .filter(|s| s.extensions.contains(ext))
                .count();
            if claims < 2 {
                return Err(format!(
                    "shared_extensions: the extension {ext:?} is claimed by {claims} systems, not two or more"
                ));
            }
        }
        for (n, system) in systems.iter().enumerate() {
            for ext in &system.extensions {
                if let Some(other) = systems[..n].iter().find(|o| o.extensions.contains(ext)) {
                    if !doc.shared_extensions.contains(ext) {
                        return Err(format!(
                            "the extension {ext:?} is claimed by {} and {}: list it in shared_extensions if both mean it",
                            other.id, system.id
                        ));
                    }
                }
            }
        }
        let ids: Vec<&str> = systems.iter().map(|s| s.id.as_str()).collect();
        let signatures = signature::Table::new(signed, &ids)?;
        check_signed_extensions(
            &doc.signed_extensions,
            &doc.disc_images,
            &systems,
            &signatures,
        )?;
        check_headers(&doc.shared_extensions, &systems, &signatures)?;
        Ok(Systems {
            systems,
            disc_images: doc.disc_images,
            signed_extensions: doc.signed_extensions,
            signatures,
        })
    }

    /// The systems file at `path` (a regular file, never through a link, at most
    /// `MAX_SYSTEMS_FILE` bytes).
    pub fn read(path: &Path) -> Result<Systems, String> {
        let shown = path.display();
        let (Some(dir), Some(name)) = (path.parent(), path.file_name()) else {
            return Err(format!("{shown}: not a file path"));
        };
        let bytes = ruya_fs::Dir::open(dir)
            .and_then(|d| d.read(Path::new(name), MAX_SYSTEMS_FILE as u64))
            .map_err(|e| format!("{shown}: {e}"))?;
        let text = String::from_utf8(bytes).map_err(|_| format!("{shown}: not UTF-8"))?;
        Systems::parse(&text).map_err(|e| format!("{shown}: {e}"))
    }

    pub fn list(&self) -> &[System] {
        &self.systems
    }

    /// The file's `disc_images`, in its order.
    pub fn disc_images(&self) -> &[String] {
        &self.disc_images
    }

    /// The file's `signed_extensions`, in its order (ADR-048 A20 point 2).
    pub fn signed_extensions(&self) -> &[String] {
        &self.signed_extensions
    }

    /// True when `id` is one of the systems.
    pub fn contains(&self, id: &str) -> bool {
        self.get(id).is_some()
    }

    /// The system of `id`, if it is one of the systems.
    pub fn get(&self, id: &str) -> Option<&System> {
        self.systems.iter().find(|s| s.id == id)
    }

    /// The display name of `id`; `id` itself when it is none of the systems.
    pub fn name_of<'a>(&'a self, id: &'a str) -> &'a str {
        self.get(id).map_or(id, |s| &s.name)
    }

    /// The copier-header rule of `system` (ADR-048 A23): what a reader that streams a file has to
    /// know before the file's length is; [`Systems::header_len`] then says whether it has one.
    pub fn header(&self, system: &str) -> Option<Header> {
        self.get(system)?.header
    }

    /// The bytes before the dump in a file of `len` bytes of `system` (ADR-048 A23 point 2): its
    /// copier header, 0 when the file has none, the system has no rule or `system` is `""`. The one
    /// computation of it: the import helper's staging digest and the mover (`ruya-gamedata`) both
    /// ask here. `len` is the count of bytes read, never a size an archive declares. A member of a
    /// set never has a header (point 3): the caller does not ask for one.
    pub fn header_len(&self, system: &str, len: u64) -> u64 {
        self.header(system).map_or(0, |rule| rule.in_len(len))
    }

    /// Every answer [`Systems::header_len`] has for a file of `len` bytes, whatever its system (ADR-048
    /// A37 point 1): 0 and each header a system's rule finds, each once, the shortest first. The
    /// mover hashes a file after each of them, so that it can be filed under any system later.
    pub fn header_lens(&self, len: u64) -> Vec<u64> {
        let found = self.systems.iter().filter_map(|s| s.header);
        let lens: std::collections::BTreeSet<u64> = std::iter::once(0)
            .chain(found.map(|rule| rule.in_len(len)))
            .collect();
        lens.into_iter().collect()
    }

    /// The systems an app says it plays, from its AppStream metainfo
    /// `<custom><value key="x-ruya-systems">` (ADR-048 A13.2): the one validator of that value, for
    /// ruya-library's Play-with candidates and the Store's system filter alike. The grammar is
    /// system ids separated by commas, blanks around each allowed; a value with more than
    /// `MAX_DECLARED_SYSTEMS` ids, an empty element or one outside `ruya_ids::valid_system_id` is
    /// refused whole (no system at all: an app that writes garbage plays nothing). An id this file
    /// does not name is dropped; each id counts once, in the value's order.
    pub fn declared(&self, value: &str) -> Vec<String> {
        let ids: Vec<&str> = value.split(',').map(str::trim).collect();
        if ids.len() > MAX_DECLARED_SYSTEMS || !ids.iter().all(|id| ruya_ids::valid_system_id(id)) {
            return Vec::new();
        }
        let mut out: Vec<String> = Vec::new();
        for id in ids {
            if self.contains(id) && !out.iter().any(|known| known == id) {
                out.push(id.to_owned());
            }
        }
        out
    }

    /// The systems that list `ext` (lowercase, without the dot), in the file's order.
    pub fn for_extension(&self, ext: &str) -> Vec<&System> {
        self.listing(ext).collect()
    }

    /// The systems that list `ext`, in the file's order: the one filter of `for_extension` and
    /// `group`.
    fn listing<'a, 'e>(&'a self, ext: &'e str) -> impl Iterator<Item = &'a System> + use<'a, 'e> {
        self.systems
            .iter()
            .filter(move |s| s.extensions.iter().any(|e| e == ext))
    }

    /// The one rule for an entry's group by its names (ADR-048 A16 point 3, A20 and A26, amending A11
    /// point 6), given the name of the descriptor that names its primary member
    /// (`ruya_ids::disc_descriptor`) and the primary's (a loose file is both), and A20 point 1's
    /// allowlist. A set whose descriptor's extension exactly one system lists (`gdi`: the Dreamcast)
    /// is that system's, whatever its tracks are (A26 point 1). An entry that is not a set and
    /// whose primary's extension (any case, `ruya_ids::extension`) is in `disc_images` or
    /// `signed_extensions` is Unchecked: only its bytes tell ([`Systems::group_signed`]). Otherwise
    /// the system is the one the primary's extension names; a set (`descriptor` a cue, gdi or m3u:
    /// `ruya_ids::set_kind`) is always a game, and so is a file whose extension several systems
    /// list: they need a system. Anything else (another extension, `rom`, none at all) is not a
    /// game. It allocates two lowercased extensions at most and reads nothing; the import helper
    /// asks it for every file of a drive.
    pub fn group(&self, descriptor: &str, primary: &str) -> Group<'_> {
        let set = ruya_ids::set_kind(descriptor).is_some();
        if set {
            if let decided @ Group::System(_) = self.listed(descriptor) {
                return decided;
            }
        } else if self.needs_signature(&ruya_ids::extension(primary).unwrap_or_default()) {
            return Group::Unchecked;
        }
        match self.listed(primary) {
            Group::NotAGame if set => Group::NeedsSystem,
            group => group,
        }
    }

    /// What the systems' `extensions` alone say of a file `name`: the one system that lists its
    /// extension, a system to choose when several do, not a game when none does.
    fn listed(&self, name: &str) -> Group<'_> {
        let ext = ruya_ids::extension(name).unwrap_or_default();
        let mut listing = self.listing(&ext);
        match (listing.next(), listing.next()) {
            (Some(only), None) => Group::System(&only.id),
            (Some(_), Some(_)) => Group::NeedsSystem,
            (None, _) => Group::NotAGame,
        }
    }

    /// True when `ext` (lowercase) makes a file a game only through its bytes: it is in
    /// `disc_images` or `signed_extensions` (ADR-048 A20 point 2).
    fn needs_signature(&self, ext: &str) -> bool {
        self.disc_images.iter().any(|d| d == ext) || self.signed_extensions.iter().any(|s| s == ext)
    }

    /// The systems whose signature can decide a file of `ext` (ADR-048 A20 point 3), as indexes:
    /// every signed system for a disc image, the systems that list it for a `signed_extensions`
    /// one (each carries a block: `parse` holds that).
    fn candidates(&self, ext: &str) -> Vec<usize> {
        let disc_image = self.disc_images.iter().any(|d| d == ext);
        (0..self.systems.len())
            .filter(|&n| {
                self.signatures.signs(n)
                    && (disc_image || self.systems[n].extensions.iter().any(|e| e == ext))
            })
            .collect()
    }

    /// An entry's group decided by its boot track's bytes ([`Boot`], ADR-048 A29) where its names cannot decide it
    /// (ADR-048 A18 point 2 as A20 point 3 amends it): the helper (scan and import) and the mover
    /// call it; [`Systems::group`] stays the rule for names only (an archive member,
    /// `reads_member`). It never returns Unchecked. Only an Unchecked entry, or a set that needs a
    /// system whose boot track's extension needs a signature, is read; any other gets `group`
    /// decided by its names, and `src` is not touched. Of one that is read, the one candidate
    /// system ([`Systems::candidates`]) whose signature `src` holds is its group (decided by
    /// signature; a held disc block beats a held file block, A20 point 3); two or more are a conflict (`NeedsSystem`, `conflict` names them). When none
    /// holds, a set keeps its names' group (`NeedsSystem`), a `.chd` that starts with
    /// [`CHD_MAGIC`] needs a system, and anything else is not a game. Pure and bounded: at most
    /// `MAX_READS` reads of at most `MAX_READ` bytes, plus one xdvdfs root of at most `MAX_ROOT`
    /// bytes, plus one iso9660 lookup (A19 point 6: three reads of sector 16, one root of at most
    /// `MAX_ROOT` bytes, 2048 bytes of SYSTEM.CNF), plus one 8-byte read of a `.chd`; nothing is read for an extension no signed system
    /// can decide but that 8-byte read; a truncated file matches nothing; the error is `src`'s
    /// I/O error.
    pub fn group_signed(
        &self,
        descriptor: &str,
        primary: &str,
        boot: Boot<'_>,
        src: &mut dyn ReadAt,
    ) -> io::Result<Signed<'_>> {
        let group = self.group(descriptor, primary);
        let decided = |group| Signed {
            group,
            by: Decided::Extension,
            conflict: Vec::new(),
        };
        // A loose file is its own boot track; a set's may be another member than its primary.
        let ext = ruya_ids::extension(boot.name).unwrap_or_default();
        let set_to_sign = group == Group::NeedsSystem
            && ruya_ids::set_kind(descriptor).is_some()
            && self.needs_signature(&ext);
        if group != Group::Unchecked && !set_to_sign {
            return Ok(decided(group));
        }
        let src = &mut FromByte { src, at: boot.at };
        let candidates = self.candidates(&ext);
        let matched: Vec<usize> = if candidates.is_empty() {
            Vec::new()
        } else {
            let mut held = self.signatures.matching(src)?;
            held.retain(|h| candidates.contains(&h.system));
            // A disc block that holds outranks a file block (A20 point 3, RUY-1903): a cooked
            // Sega CD image also shows the Mega Drive's header at 0x100, and is the Sega CD's.
            if held.iter().any(|h| h.disc) {
                held.retain(|h| h.disc);
            }
            held.into_iter().map(|h| h.system).collect()
        };
        Ok(match matched.as_slice() {
            [one] => Signed {
                group: Group::System(&self.systems[*one].id),
                by: Decided::Signature,
                conflict: Vec::new(),
            },
            [] if set_to_sign => decided(Group::NeedsSystem),
            [] if ext == CHD_EXTENSION && chd_container(src)? => decided(Group::NeedsSystem),
            [] => decided(Group::NotAGame),
            several => Signed {
                conflict: several
                    .iter()
                    .map(|n| self.systems[*n].id.as_str())
                    .collect(),
                ..decided(Group::NeedsSystem)
            },
        })
    }
}

/// Whether `src` starts with [`CHD_MAGIC`] (one 8-byte read at 0; a shorter file does not).
fn chd_container(src: &mut dyn ReadAt) -> io::Result<bool> {
    let mut magic = [0u8; CHD_MAGIC.len()];
    let n = src.fill_at(0, &mut magic)?;
    Ok(n == magic.len() && &magic == CHD_MAGIC)
}

#[cfg(test)]
mod tests {
    use super::*;

    const GOOD: &str = r#"
[[system]]
id = "nes"
name = "Nintendo Entertainment System"
libretro = "Nintendo - Nintendo Entertainment System"

[[system]]
id = "snes"
name = "Super Nintendo"
libretro = "Nintendo - Super Nintendo Entertainment System"
"#;

    fn one(id: &str) -> String {
        format!("[[system]]\nid = \"{id}\"\nname = \"N\"\nlibretro = \"L\"\n")
    }

    #[test]
    fn a_good_file_is_read_in_order() {
        let s = Systems::parse(GOOD).unwrap();
        let ids: Vec<&str> = s.list().iter().map(|s| s.id.as_str()).collect();
        assert_eq!(ids, ["nes", "snes"]);
        assert_eq!(
            s.list()[1].libretro,
            "Nintendo - Super Nintendo Entertainment System"
        );
        assert!(s.contains("snes"));
        assert!(!s.contains("n64"));
        assert_eq!(s.name_of("snes"), s.get("snes").unwrap().name);
        assert_eq!(s.name_of("n64"), "n64");
        assert_eq!(s.get("nes").unwrap().name, "Nintendo Entertainment System");
        assert_eq!(s.get("n64"), None);
    }

    /// The file the image ships parses, and every id in it is one `ruya_ids` accepts.
    #[test]
    fn the_image_file_is_valid() {
        let text = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
        let s = Systems::parse(text).unwrap();
        assert!(s.list().len() >= 10, "{}", s.list().len());
    }

    #[test]
    fn a_file_over_the_cap_is_refused() {
        let mut text = one("nes");
        text.push_str(&"#".repeat(MAX_SYSTEMS_FILE));
        let err = Systems::parse(&text).unwrap_err();
        assert!(err.contains("more than"), "{err}");
        // At the cap it is read.
        let mut text = one("nes");
        text.push('#');
        text.push_str(&"x".repeat(MAX_SYSTEMS_FILE - text.len()));
        assert!(Systems::parse(&text).is_ok());
    }

    #[test]
    fn a_duplicate_id_is_refused() {
        let err = Systems::parse(&format!("{}{}", one("nes"), one("nes"))).unwrap_err();
        assert!(err.contains("written twice"), "{err}");
    }

    #[test]
    fn an_id_outside_the_grammar_is_refused() {
        for bad in ["NES", "ps-2", "a b", "", &"x".repeat(33), "a/b", "../x"] {
            let err = Systems::parse(&one(bad)).unwrap_err();
            assert!(err.contains("is not [a-z0-9_]"), "{bad}: {err}");
        }
    }

    #[test]
    fn the_reserved_ids_are_refused() {
        for bad in ["all", "manage"] {
            let err = Systems::parse(&one(bad)).unwrap_err();
            assert!(err.contains("reserved"), "{bad}: {err}");
        }
    }

    #[test]
    fn unknown_fields_are_refused() {
        // A system key (the BIOS needs of A8 are gone: owner decision (a)) and a top-level key.
        let bios = format!("{}bios = [\"scph1001.bin\"]\n", one("psx"));
        let err = Systems::parse(&bios).unwrap_err();
        assert!(err.contains("unknown field"), "{err}");
        let top = format!("version = 1\n{}", one("psx"));
        let err = Systems::parse(&top).unwrap_err();
        assert!(err.contains("unknown field"), "{err}");
    }

    #[test]
    fn a_missing_field_or_a_bad_name_is_refused() {
        assert!(Systems::parse("[[system]]\nid = \"nes\"\nname = \"N\"\n").is_err());
        // As TOML strings: empty, a BEL character, one byte too long.
        let long = format!("\"{}\"", "n".repeat(MAX_NAME + 1));
        for bad in ["\"\"", "\"a\\u0007b\"", &long] {
            let text = format!("[[system]]\nid = \"nes\"\nname = {bad}\nlibretro = \"L\"\n");
            let err = Systems::parse(&text).unwrap_err();
            assert!(err.contains("its name"), "{bad:?}: {err}");
        }
    }

    #[test]
    fn no_system_at_all_is_refused() {
        assert!(Systems::parse("").is_err());
        assert!(Systems::parse("# nothing\n").is_err());
    }

    /// A file of systems, each `(id, extensions as TOML)`, no extension shared.
    fn with_extensions(systems: &[(&str, &str)]) -> Systems {
        with_shared("[]", systems)
    }

    /// The same with the file's `shared_extensions` (as TOML).
    fn with_shared(shared: &str, systems: &[(&str, &str)]) -> Systems {
        let text: String = std::iter::once(format!("shared_extensions = {shared}\n"))
            .chain(systems.iter().map(|(id, ext)| {
                format!(
                    "[[system]]
id = \"{id}\"
name = \"N\"
libretro = \"L\"
extensions = {ext}
"
                )
            }))
            .collect();
        Systems::parse(&text).unwrap()
    }

    #[test]
    fn extensions_are_read_and_default_to_none() {
        let s = with_extensions(&[("snes", r#"["sfc", "smc"]"#), ("nes", "[]")]);
        assert_eq!(s.list()[0].extensions, ["sfc", "smc"]);
        assert!(s.list()[1].extensions.is_empty());
        // A system without the key has none either.
        assert!(Systems::parse(GOOD).unwrap().list()[0]
            .extensions
            .is_empty());
    }

    #[test]
    fn an_extension_outside_the_grammar_or_written_twice_is_refused() {
        let long = format!("\"{}\"", "a".repeat(MAX_EXTENSION + 1));
        for bad in [
            "\"NES\"",
            "\".nes\"",
            "\"\"",
            "\"a-b\"",
            "\"n s\"",
            "\"\\u00e9\"",
            &long,
        ] {
            let text = format!(
                "{}extensions = [{bad}]
",
                one("nes")
            );
            let err = Systems::parse(&text).unwrap_err();
            assert!(err.contains("is not [a-z0-9]{1,8}"), "{bad}: {err}");
        }
        // The longest one is legal.
        let text = format!(
            "{}extensions = [\"{}\"]
",
            one("nes"),
            "a".repeat(MAX_EXTENSION)
        );
        assert!(Systems::parse(&text).is_ok());
        let twice = format!(
            "{}extensions = [\"nes\", \"nes\"]
",
            one("nes")
        );
        let err = Systems::parse(&twice).unwrap_err();
        assert!(err.contains("written twice"), "{err}");
        // A string list only.
        assert!(Systems::parse(&format!(
            "{}extensions = \"nes\"
",
            one("nes")
        ))
        .is_err());
    }

    /// ADR-048 A14: the dat set is `no-intro` or `redump`, optional, and nothing else.
    #[test]
    fn the_dat_set_is_read_and_defaults_to_none() {
        let s = Systems::parse(&format!(
            "{}dat = \"no-intro\"\n{}dat = \"redump\"\n{}",
            one("nes"),
            one("psx"),
            one("chip8")
        ))
        .unwrap();
        let sets: Vec<Option<DatSet>> = s.list().iter().map(|s| s.dat).collect();
        assert_eq!(sets, [Some(DatSet::NoIntro), Some(DatSet::Redump), None]);
        assert_eq!(DatSet::NoIntro.as_str(), "no-intro");
        assert_eq!(DatSet::Redump.as_str(), "redump");
        for bad in ["\"No-Intro\"", "\"tosec\"", "\"\"", "1", "[\"redump\"]"] {
            let text = format!("{}dat = {bad}\n", one("nes"));
            assert!(Systems::parse(&text).is_err(), "{bad}");
        }
    }

    /// The names of the libretro catalogues (`tests/libretro-catalogue.txt`, the directory listings
    /// of libretro-database's metadat folders and of libretro-thumbnails, fetched 2026-12-18).
    const CATALOGUE: &str = include_str!("../tests/libretro-catalogue.txt");

    /// Whether the catalogue lists `<set>/<name>`.
    fn catalogued(set: &str, name: &str) -> bool {
        let want = format!("{set}/{name}");
        CATALOGUE.lines().any(|l| l == want)
    }

    fn image_systems() -> Systems {
        Systems::parse(include_str!(
            "../../../image/rootfs/usr/share/ruyaos/systems.toml"
        ))
        .unwrap()
    }

    /// Every dat the image names is a file the catalogue lists under that set (so ruya-romfetch's
    /// `metadat/<set>/<libretro>.dat` exists: RUY-1417, RUY-1876), and a system without a dat is one
    /// the catalogue has no dat for under its libretro name (CHIP-8, RUY-1315: nothing to fetch).
    #[test]
    fn the_image_file_names_a_dat_set_for_every_system() {
        for system in image_systems().list() {
            match system.dat {
                Some(set) => assert!(
                    catalogued(set.as_str(), &system.libretro),
                    "{}: {}/{} is not in the catalogue",
                    system.id,
                    set.as_str(),
                    system.libretro
                ),
                None => assert!(
                    !catalogued("no-intro", &system.libretro)
                        && !catalogued("redump", &system.libretro),
                    "{}: the catalogue has a dat for {:?}, name its set",
                    system.id,
                    system.libretro
                ),
            }
        }
    }

    /// The spec's list (docs/specs/03-services-and-apps.md, "ROM systems and lanes") under `label`.
    fn spec_list(label: &str) -> Vec<&'static str> {
        let spec = include_str!("../../../docs/specs/03-services-and-apps.md");
        let line = spec
            .lines()
            .find_map(|l| l.strip_prefix(label))
            .unwrap_or_else(|| panic!("the spec has no {label:?} line"));
        line.trim_end_matches('.').split(", ").collect()
    }

    /// The systems whose libretro name is no libretro-thumbnails folder (ruya-romfetch finds no art
    /// for them yet) and those without a dat are the lists the spec states; a new system with none is
    /// added to the spec on purpose, never by accident.
    #[test]
    fn the_systems_without_art_or_a_dat_are_the_ones_the_spec_lists() {
        let s = image_systems();
        let no_folder: Vec<&str> = s
            .list()
            .iter()
            .filter(|s| !catalogued("thumbnails", &s.libretro))
            .map(|s| s.id.as_str())
            .collect();
        assert_eq!(
            no_folder,
            spec_list("Systems without a thumbnails folder: ")
        );
        let no_dat: Vec<&str> = s
            .list()
            .iter()
            .filter(|s| s.dat.is_none())
            .map(|s| s.id.as_str())
            .collect();
        assert_eq!(no_dat, spec_list("Systems without a dat: "));
    }

    /// The "Recognised by" cell of the system at `n`, as docs/specs/03 5.1 writes it.
    fn recognised_by(s: &Systems, n: usize) -> String {
        let extensions: Vec<String> = s.list()[n]
            .extensions
            .iter()
            .map(|ext| {
                let mut cell = format!("`{ext}`");
                if s.signed_extensions().contains(ext) {
                    cell.push_str(" (needs its bytes)");
                }
                if s.for_extension(ext).len() > 1 {
                    cell.push_str(" (shared)");
                }
                cell
            })
            .collect();
        let mut parts = Vec::new();
        if !extensions.is_empty() {
            parts.push(extensions.join(", "));
        }
        let media = s.signatures.media(n);
        if !media.is_empty() {
            parts.push(format!("signature ({})", media.join(", ")));
        }
        if parts.is_empty() {
            return "nothing yet".into();
        }
        parts.join("; ")
    }

    /// RUY-2027: the spec's table of systems is the image's file, row by row and in its order: id,
    /// name, libretro name, dat and what a file is recognised by. The Lane column is the spec's own.
    #[test]
    fn the_spec_table_is_the_image_file_row_by_row() {
        let spec = include_str!("../../../docs/specs/03-services-and-apps.md");
        let head = "| id | System | libretro name | dat | Recognised by | Lane |";
        let rows: Vec<String> = spec
            .lines()
            .skip_while(|l| *l != head)
            .skip(2) // the head and the line under it
            .take_while(|l| l.starts_with('|'))
            .map(|l| {
                let cells: Vec<&str> = l.trim_matches('|').split('|').map(str::trim).collect();
                assert_eq!(cells.len(), 6, "{l}");
                format!("| {} |", cells[..5].join(" | "))
            })
            .collect();
        let s = image_systems();
        let expected: Vec<String> = s
            .list()
            .iter()
            .enumerate()
            .map(|(n, system)| {
                format!(
                    "| `{}` | {} | {} | {} | {} |",
                    system.id,
                    system.name,
                    system.libretro,
                    system.dat.map_or("none", DatSet::as_str),
                    recognised_by(&s, n)
                )
            })
            .collect();
        for (row, want) in rows.iter().zip(&expected) {
            assert_eq!(row, want, "docs/specs/03, 5.1: the row is not the file's");
        }
        assert_eq!(rows.len(), expected.len(), "docs/specs/03, 5.1: rows");
    }

    /// RUY-1876: the image's table follows its conventions: an id is the community short name
    /// (`[a-z0-9]{1,32}`, no separator), a name and a libretro name are set, and a system's extension
    /// is lowercase `[a-z0-9]{1,8}` and never a disc image, an archive, `rom`, `cue` or `m3u`.
    #[test]
    fn the_image_file_follows_the_table_conventions() {
        let s = image_systems();
        assert!(s.list().len() >= 100, "{}", s.list().len());
        for system in s.list() {
            let id = &system.id;
            assert!(
                id.bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit()),
                "{id}: an id has letters and digits only"
            );
            assert!(
                !system.name.is_empty() && !system.libretro.is_empty(),
                "{id}"
            );
            for ext in &system.extensions {
                assert!(valid_extension(ext), "{id}: {ext}");
                assert!(!s.disc_images().contains(ext), "{id}: {ext}");
                assert!(
                    !NOT_SYSTEM_EXTENSIONS.contains(&ext.as_str()),
                    "{id}: {ext}"
                );
            }
        }
        // RUY-1876 round 2: extensions real non-game files carry stay out (docs/specs/03 "Extensions
        // dropped"): Valve packages, VB.NET source, Java programs, Quake data, gettext, e-books. Doom
        // WADs, 3D Studio models and certificates came back as signed extensions (RUY-1903).
        for ext in ["vpk", "vb", "jar", "pak", "po", "prc"] {
            assert!(s.for_extension(ext).is_empty(), "{ext} names a system");
        }
        // Every extension a system lists is a lowercase file extension of its group.
        for ext in ["bin", "iso", "img", "chd"] {
            assert!(s.disc_images().iter().any(|d| d == ext), "{ext}");
        }
    }

    /// The 18 systems of the table before RUY-1876 are unchanged: id, name, libretro name, dat set
    /// and extensions (an id names a folder and a consent key; nothing here is renamed).
    #[test]
    fn the_first_eighteen_systems_are_unchanged() {
        /// One system as the file wrote it before RUY-1876: id, name, libretro name, dat set, extensions.
        type Old = (
            &'static str,
            &'static str,
            &'static str,
            Option<DatSet>,
            &'static [&'static str],
        );
        let old: [Old; 18] = [
            (
                "nes",
                "Nintendo Entertainment System",
                "Nintendo - Nintendo Entertainment System",
                Some(DatSet::NoIntro),
                &["nes"],
            ),
            (
                "snes",
                "Super Nintendo Entertainment System",
                "Nintendo - Super Nintendo Entertainment System",
                Some(DatSet::NoIntro),
                &["sfc", "smc"],
            ),
            (
                "n64",
                "Nintendo 64",
                "Nintendo - Nintendo 64",
                Some(DatSet::NoIntro),
                &["z64", "n64", "v64"],
            ),
            (
                "gb",
                "Game Boy",
                "Nintendo - Game Boy",
                Some(DatSet::NoIntro),
                &["gb"],
            ),
            (
                "gbc",
                "Game Boy Color",
                "Nintendo - Game Boy Color",
                Some(DatSet::NoIntro),
                &["gbc"],
            ),
            (
                "gba",
                "Game Boy Advance",
                "Nintendo - Game Boy Advance",
                Some(DatSet::NoIntro),
                &["gba"],
            ),
            (
                "nds",
                "Nintendo DS",
                "Nintendo - Nintendo DS",
                Some(DatSet::NoIntro),
                &["nds"],
            ),
            (
                "mastersystem",
                "Sega Master System",
                "Sega - Master System - Mark III",
                Some(DatSet::NoIntro),
                &["sms"],
            ),
            (
                "megadrive",
                "Sega Mega Drive / Genesis",
                "Sega - Mega Drive - Genesis",
                Some(DatSet::NoIntro),
                &["md", "gen", "smd"],
            ),
            (
                "gamegear",
                "Sega Game Gear",
                "Sega - Game Gear",
                Some(DatSet::NoIntro),
                &["gg"],
            ),
            (
                "saturn",
                "Sega Saturn",
                "Sega - Saturn",
                Some(DatSet::Redump),
                &[],
            ),
            (
                "dreamcast",
                "Sega Dreamcast",
                "Sega - Dreamcast",
                Some(DatSet::Redump),
                &["gdi", "cdi"],
            ),
            (
                "psx",
                "PlayStation",
                "Sony - PlayStation",
                Some(DatSet::Redump),
                &["pbp"],
            ),
            (
                "ps2",
                "PlayStation 2",
                "Sony - PlayStation 2",
                Some(DatSet::Redump),
                &[],
            ),
            (
                "psp",
                "PlayStation Portable",
                "Sony - PlayStation Portable",
                Some(DatSet::Redump),
                &["pbp", "cso"],
            ),
            (
                "pcengine",
                "PC Engine / TurboGrafx-16",
                "NEC - PC Engine - TurboGrafx 16",
                Some(DatSet::NoIntro),
                &["pce"],
            ),
            (
                "atari2600",
                "Atari 2600",
                "Atari - 2600",
                Some(DatSet::NoIntro),
                &["a26"],
            ),
            ("chip8", "CHIP-8", "CHIP-8", None, &["ch8"]),
        ];
        let s = image_systems();
        for (n, (id, name, libretro, dat, extensions)) in old.iter().enumerate() {
            let got = s.get(id).unwrap_or_else(|| panic!("{id} is gone"));
            assert_eq!(
                (got.name.as_str(), got.libretro.as_str(), got.dat),
                (*name, *libretro, *dat),
                "{id}"
            );
            assert_eq!(got.extensions, *extensions, "{id}");
            // The first eighteen keep their place in the file; new systems follow.
            assert_eq!(s.list().iter().position(|x| x.id == *id), Some(n), "{id}");
        }
    }

    /// A double claim of an extension is the file's to say (`shared_extensions`): refused when it is
    /// not said, refused when a name there is claimed by fewer than two, valid when it matches.
    #[test]
    fn a_double_claimed_extension_must_be_listed_as_shared() {
        let two = |shared: &str| {
            format!(
                "shared_extensions = {shared}\n{}extensions = [\"x1\"]\n{}extensions = [\"x1\"]\n",
                one("a"),
                one("b")
            )
        };
        let err = Systems::parse(&two("[]")).unwrap_err();
        assert!(err.contains("claimed by a and b"), "{err}");
        assert!(Systems::parse(&two("[\"x1\"]")).is_ok());
        // A shared name no two systems claim, a bad or doubled one.
        for (shared, why) in [
            ("[\"x2\"]", "claimed by 0 systems"),
            ("[\"x1\", \"x2\"]", "claimed by 0 systems"),
            ("[\"X1\"]", "is not [a-z0-9]"),
            ("[\"x1\", \"x1\"]", "written twice"),
        ] {
            let err = Systems::parse(&two(shared)).unwrap_err();
            assert!(err.contains(why), "{shared}: {err}");
        }
        let alone = format!(
            "shared_extensions = [\"x1\"]\n{}extensions = [\"x1\"]\n",
            one("a")
        );
        assert!(Systems::parse(&alone)
            .unwrap_err()
            .contains("claimed by 1 systems"));
    }

    /// An archive, `rom`, a set descriptor and a disc image name no single system: a system that
    /// lists one is refused.
    #[test]
    fn an_extension_no_single_system_owns_is_refused() {
        for ext in ["zip", "7z", "rom", "cue", "m3u", "iso"] {
            let text = format!(
                "disc_images = [\"iso\"]\n{}extensions = [\"{ext}\"]\n",
                one("a")
            );
            let err = Systems::parse(&text).unwrap_err();
            assert!(err.contains("names no single system"), "{ext}: {err}");
        }
    }

    #[test]
    fn the_same_extension_under_several_systems_is_legal() {
        let s = with_shared(
            r#"["pbp"]"#,
            &[("psx", r#"["pbp"]"#), ("psp", r#"["pbp", "cso"]"#)],
        );
        let ids: Vec<&str> = s
            .for_extension("pbp")
            .iter()
            .map(|s| s.id.as_str())
            .collect();
        assert_eq!(ids, ["psx", "psp"]);
        assert_eq!(s.for_extension("cso").len(), 1);
        assert!(s.for_extension("zip").is_empty());
    }

    /// A loose file's group and title (its first member and its primary are the file).
    fn loose<'a>(s: &'a Systems, name: &'a str) -> (Group<'a>, &'a str) {
        (s.group(name, name), title(name))
    }

    /// ADR-048 A11 point 6 as A16 point 3 and A20 amend it: the one system the extension names,
    /// the file stem as the title; several systems: it needs a system; a disc image: only its
    /// bytes tell (Unchecked, `""` by name); an extension nobody lists, or none at all: not a game.
    #[test]
    fn an_unidentified_file_goes_under_the_one_system_its_extension_names() {
        let mut s = with_shared(
            r#"["pbp"]"#,
            &[
                ("nes", r#"["nes"]"#),
                ("psx", r#"["pbp"]"#),
                ("psp", r#"["pbp", "cso"]"#),
                ("gb", "[]"),
            ],
        );
        s.disc_images = vec!["chd".into()];
        let system = Group::System;
        assert_eq!(
            loose(&s, "Super Game (USA).nes"),
            (system("nes"), "Super Game (USA)")
        );
        // The extension is read in any case; only the last one counts, the rest is the title.
        assert_eq!(loose(&s, "a.b.NES"), (system("nes"), "a.b"));
        assert_eq!(loose(&s, "Game.cso"), (system("psp"), "Game"));
        // Several systems name pbp: it needs a system; chd is a disc image: its bytes tell. Both
        // keep their stem.
        assert_eq!(loose(&s, "Game.pbp"), (Group::NeedsSystem, "Game"));
        assert_eq!(loose(&s, "Game.CHD"), (Group::Unchecked, "Game"));
        // None names zip or gb: not a game.
        assert_eq!(loose(&s, "Game.zip"), (Group::NotAGame, "Game"));
        assert_eq!(loose(&s, "Game.gb"), (Group::NotAGame, "Game"));
        // No extension, a name that only starts with a dot, and an extension beyond the grammar.
        assert_eq!(loose(&s, "Game"), (Group::NotAGame, "Game"));
        assert_eq!(loose(&s, ".nes"), (Group::NotAGame, ".nes"));
        assert_eq!(loose(&s, "Game."), (Group::NotAGame, "Game"));
        assert_eq!(loose(&s, "Game.nes-old"), (Group::NotAGame, "Game"));
        assert_eq!(Group::System("nes").id(), Some("nes"));
        assert_eq!(Group::NeedsSystem.id(), Some(""));
        assert_eq!(Group::Unchecked.id(), Some(""));
        assert_eq!(Group::NotAGame.id(), None);
    }

    /// A16 point 3 and A26 point 1: a set (its descriptor a cue, gdi or m3u) is always a game: of
    /// the one system that lists its descriptor's extension, else of the one its primary member's
    /// extension names, else one that needs a system.
    #[test]
    fn a_set_is_always_a_game_of_its_descriptors_or_its_primary_members_system() {
        let s = with_extensions(&[("dreamcast", r#"["gdi", "cdi"]"#), ("nes", r#"["nes"]"#)]);
        assert_eq!(
            s.group("Game.cue", "Game (Track 1).bin"),
            Group::NeedsSystem
        );
        for track in ["track03.bin", "track03.raw", "track03.nes"] {
            assert_eq!(s.group("Game.GDI", track), Group::System("dreamcast"));
        }
        // A descriptor two systems list names none: the primary decides.
        let text = format!(
            "shared_extensions = [\"gdi\"]\n{}extensions = [\"gdi\"]\n{}extensions = [\"gdi\", \"raw\"]\n",
            one("dreamcast"),
            one("naomi")
        );
        let two = Systems::parse(&text).unwrap();
        assert_eq!(two.group("Game.gdi", "track03.bin"), Group::NeedsSystem);
        assert_eq!(two.group("Game.gdi", "track03.raw"), Group::System("naomi"));
        assert_eq!(s.group("Game.m3u", "Game (Disc 1).iso"), Group::NeedsSystem);
        // A primary of no known kind does not make the set no game.
        assert_eq!(s.group("Game.cue", "Game.txt"), Group::NeedsSystem);
        assert_eq!(
            s.group("Game.m3u", "Disc 1.cdi"),
            Group::System("dreamcast")
        );
        // The same names loose: the descriptor alone is a set's first member, a .txt is no game.
        assert_eq!(s.group("Game.txt", "Game.txt"), Group::NotAGame);
        assert_eq!(
            s.group("x.bin", "x.bin"),
            Group::NotAGame,
            "no disc_images here"
        );
    }

    #[test]
    fn the_image_file_names_an_extension_for_nes_and_leaves_pbp_ambiguous() {
        let text = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
        let s = Systems::parse(text).unwrap();
        assert_eq!(loose(&s, "Zelda.nes"), (Group::System("nes"), "Zelda"));
        assert_eq!(loose(&s, "Zelda.sfc"), (Group::System("snes"), "Zelda"));
        assert_eq!(loose(&s, "Game.pbp"), (Group::NeedsSystem, "Game"));
        // RUY-1315: the first-party CHIP-8 sample's system, the one that names `.ch8`.
        assert_eq!(loose(&s, "Zelda.ch8"), (Group::System("chip8"), "Zelda"));
        assert_eq!(s.for_extension("ch8").len(), 1);
    }

    /// ADR-048 A16 point 3, A20 points 1 and 3 over the image's own file: what a drive's other
    /// files are (a readme, a cover, a save, a `.rom`: not games), what a disc image is (only its
    /// bytes tell) and that a set is a game whatever its tracks are called.
    #[test]
    fn the_image_files_groups_tell_games_from_the_rest() {
        let text = include_str!("../../../image/rootfs/usr/share/ruyaos/systems.toml");
        let s = Systems::parse(text).unwrap();
        assert_eq!(s.disc_images(), ["bin", "iso", "img", "chd"]);
        for name in [
            "README.txt",
            "cover.jpg",
            "Zelda.srm",
            "Game.sav",
            "notes.pdf",
            "Thumbs.db",
            "Game.rom",
            "Game",
        ] {
            assert_eq!(s.group(name, name), Group::NotAGame, "{name}");
        }
        for name in ["Game.cue", "Game.pbp"] {
            assert_eq!(s.group(name, name), Group::NeedsSystem, "{name}");
        }
        // `md` needs the Mega Drive's signature (RUY-1903).
        assert_eq!(s.group("notes.md", "notes.md"), Group::Unchecked);
        for name in [
            "Game.iso",
            "Game.chd",
            "Game.bin",
            "Game.img",
            "isolinux.bin",
            "kernel.img",
        ] {
            assert_eq!(s.group(name, name), Group::Unchecked, "{name}");
        }
        // Sets: a cue with its bin, a gdi with its raw track, an m3u of chds: games.
        assert_eq!(
            s.group("Game.cue", "Game (Track 1).bin"),
            Group::NeedsSystem
        );
        assert_eq!(
            s.group("Game.gdi", "track03.raw"),
            Group::System("dreamcast")
        );
        assert_eq!(s.group("Game.m3u", "Game (Disc 1).chd"), Group::NeedsSystem);
        assert_eq!(
            s.group("Game.m3u", "Game (Disc 1).cdi"),
            Group::System("dreamcast")
        );
        // Every extension a system lists is a game of that system, or needs one when shared.
        for system in s.list() {
            for ext in &system.extensions {
                let name = format!("x.{ext}");
                let want = if s.signed_extensions().contains(ext) {
                    Group::Unchecked
                } else if s.for_extension(ext).len() == 1 {
                    Group::System(&system.id)
                } else {
                    Group::NeedsSystem
                };
                assert_eq!(s.group(&name, &name), want, "{name}");
            }
        }
    }

    #[test]
    fn disc_images_are_read_and_checked() {
        let s =
            Systems::parse(&format!("disc_images = [\"iso\", \"chd\"]\n{}", one("ps2"))).unwrap();
        assert_eq!(s.disc_images(), ["iso", "chd"]);
        assert!(Systems::parse(&one("ps2"))
            .unwrap()
            .disc_images()
            .is_empty());
        for (bad, why) in [
            ("[\"ISO\"]", "is not [a-z0-9]"),
            ("[\".iso\"]", "is not [a-z0-9]"),
            ("[\"\"]", "is not [a-z0-9]"),
            ("[\"iso\", \"iso\"]", "written twice"),
        ] {
            let err = Systems::parse(&format!("disc_images = {bad}\n{}", one("ps2"))).unwrap_err();
            assert!(err.contains(why), "{bad}: {err}");
        }
        assert!(Systems::parse(&format!("disc_images = \"iso\"\n{}", one("ps2"))).is_err());
    }

    #[test]
    fn the_title_is_the_file_stem() {
        assert_eq!(title("Game (Disc 1).cue"), "Game (Disc 1)");
        assert_eq!(title("a.b.NES"), "a.b");
        assert_eq!(title("Game"), "Game");
        assert_eq!(title(".nes"), ".nes");
        assert_eq!(title("Game."), "Game");
    }

    /// ADR-048 A13.2: an app's `x-ruya-systems` value. Known ids in the value's order, once each;
    /// an unknown one dropped; garbage of any kind (a bad id, an empty element, too many) refuses
    /// the whole value.
    #[test]
    fn a_declared_systems_value_keeps_the_known_ids_and_refuses_garbage() {
        let s = Systems::parse(GOOD).unwrap();
        assert_eq!(s.declared("snes,nes"), ["snes", "nes"]);
        assert_eq!(s.declared(" nes , snes ,nes"), ["nes", "snes"]);
        assert_eq!(s.declared("nes,n64"), ["nes"], "an unknown id is dropped");
        assert!(s.declared("n64").is_empty());
        for bad in [
            "",
            "nes,",
            "nes,,snes",
            "NES",
            "nes;snes",
            "nes snes",
            "../nes",
            "nes,all",
            &"x".repeat(33),
        ] {
            assert!(s.declared(bad).is_empty(), "{bad:?}");
        }
        let many = |n: usize| vec!["nes"; n].join(",");
        assert_eq!(s.declared(&many(MAX_DECLARED_SYSTEMS)), ["nes"]);
        assert!(s.declared(&many(MAX_DECLARED_SYSTEMS + 1)).is_empty());
    }

    /// The Mega Drive's `SEGA` at 0x100 as a signature block (a test's; RUY-1903 cites the row the
    /// image gets).
    const SEGA_BLOCK: &str =
        "[[system.signature]]\nmedia = \"file\"\nmatch = [{ offset = 256, hex = \"53454741\" }]\n";

    /// Another system's block (no two carry the same one).
    const SEGA_32X_BLOCK: &str =
        "[[system.signature]]\nmedia = \"file\"\nmatch = [{ offset = 256, hex = \"5345474120333258\" }]\n";

    /// A file whose system `a` lists `md` and `gen` (signed when `a_signs`) and system `b` lists
    /// `x1` (never signed), with this `signed_extensions` (as TOML).
    fn signed_file(signed: &str, a_signs: bool) -> String {
        format!(
            "disc_images = [\"iso\"]\nsigned_extensions = {signed}\n{}extensions = [\"md\", \"gen\"]\n{}{}extensions = [\"x1\"]\n",
            one("a"),
            if a_signs { SEGA_BLOCK } else { "" },
            one("b")
        )
    }

    /// ADR-048 A20 point 2: `signed_extensions` is read, and each of its rules refuses the file
    /// whole: the grammar, written twice, an archive, `rom`, a descriptor or a disc image, listed
    /// by no system, listed by a system without a signature block.
    #[test]
    fn signed_extensions_are_read_and_each_rule_refuses_the_file() {
        let s = Systems::parse(&signed_file("[\"md\"]", true)).unwrap();
        assert_eq!(s.signed_extensions(), ["md"]);
        assert!(Systems::parse(&signed_file("[]", false))
            .unwrap()
            .signed_extensions()
            .is_empty());
        assert!(Systems::parse(&one("a"))
            .unwrap()
            .signed_extensions()
            .is_empty());
        for (signed, a_signs, why) in [
            ("[\"MD\"]", true, "is not [a-z0-9]{1,8}"),
            ("[\"\"]", true, "is not [a-z0-9]{1,8}"),
            ("[\"md\", \"md\"]", true, "written twice"),
            (
                "[\"rom\"]",
                true,
                "an archive, rom, a set descriptor or a disc image",
            ),
            (
                "[\"zip\"]",
                true,
                "an archive, rom, a set descriptor or a disc image",
            ),
            (
                "[\"cue\"]",
                true,
                "an archive, rom, a set descriptor or a disc image",
            ),
            (
                "[\"iso\"]",
                true,
                "an archive, rom, a set descriptor or a disc image",
            ),
            ("[\"x2\"]", true, "listed by no system"),
            (
                "[\"x1\"]",
                true,
                "system b lists \"x1\" and carries no signature block",
            ),
            (
                "[\"md\"]",
                false,
                "system a lists \"md\" and carries no signature block",
            ),
            ("\"md\"", true, "invalid type"),
        ] {
            let err = Systems::parse(&signed_file(signed, a_signs)).unwrap_err();
            assert!(err.contains(why), "{signed} {a_signs}: {err}");
        }
    }

    /// ADR-048 A20 point 3: by its names, an entry that is not a set and whose primary's extension
    /// is in `disc_images` or `signed_extensions` is Unchecked (`""`); in a set the same extension
    /// keeps its names' group; an extension no one signs keeps its system.
    #[test]
    fn an_extension_that_needs_a_signature_is_unchecked_unless_in_a_set() {
        let s = Systems::parse(&signed_file("[\"md\"]", true)).unwrap();
        for name in ["Game.md", "notes.MD", "Game.iso"] {
            assert_eq!(s.group(name, name), Group::Unchecked, "{name}");
        }
        assert_eq!(s.group("Game.gen", "Game.gen"), Group::System("a"));
        assert_eq!(s.group("Game.m3u", "Disc 1.md"), Group::System("a"));
        assert_eq!(s.group("Game.m3u", "Disc 1.iso"), Group::NeedsSystem);
        assert_eq!(s.group("Game.rom", "Game.rom"), Group::NotAGame);
        assert_eq!(s.group("Game.txt", "Game.txt"), Group::NotAGame);
    }

    /// ADR-048 A20 point 10 over the image's table: every system that lists a `signed_extensions`
    /// extension carries a block, and every signed system's id is named in 03 section 5.1's
    /// Signatures point, where its row cites its source (the lanes table names every id, so it
    /// does not count).
    #[test]
    fn the_image_tables_signed_systems_have_blocks_and_are_in_the_spec() {
        let s = image_systems();
        for ext in s.signed_extensions() {
            for system in s.for_extension(ext) {
                let n = s.list().iter().position(|x| x.id == system.id).unwrap();
                assert!(s.signatures.signs(n), "{} lists {ext}", system.id);
            }
        }
        let spec = include_str!("../../../docs/specs/03-services-and-apps.md");
        let from = spec.find("### 5.1 ").expect("03 section 5.1");
        let section = spec[from..]
            .lines()
            .find(|l| l.starts_with("- **Signatures**"))
            .expect("03 section 5.1's Signatures point");
        let signed: Vec<&str> = (0..s.list().len())
            .filter(|&n| s.signatures.signs(n))
            .map(|n| s.list()[n].id.as_str())
            .collect();
        assert!(!signed.is_empty());
        for id in signed {
            assert!(
                section.contains(&format!("`{id}`")),
                "03 section 5.1 does not name {id}"
            );
        }
    }

    /// System "a" with the TOML line `header` and the extension `h`, beside "b" (signed, `md`) and
    /// "c" and "d" (both `st`); `ext` is one more extension of "a", `block` its signature block.
    fn header_file(header: &str, ext: &str, block: &str) -> String {
        format!(
            "disc_images = [\"iso\"]\nshared_extensions = [\"st\"]\nsigned_extensions = [\"md\"]\n\
             {}extensions = [\"h\"{ext}]\n{header}\n{block}\
             {}extensions = [\"md\"]\n{SEGA_BLOCK}\
             {}extensions = [\"st\"]\n{}extensions = [\"st\"]\n",
            one("a"),
            one("b"),
            one("c"),
            one("d")
        )
    }

    const SNES_HEADER: &str = "header = { size = 512, size_mod = 1024 }";

    /// ADR-048 A23 point 2: a rule is read, and a system without one has none.
    #[test]
    fn a_header_rule_is_read_and_defaults_to_none() {
        let s = Systems::parse(&header_file(SNES_HEADER, "", "")).unwrap();
        let rule = Header {
            size: 512,
            size_mod: 1024,
        };
        assert_eq!(s.header("a"), Some(rule));
        assert_eq!(s.header("c"), None);
        assert_eq!(s.header(""), None);
        let largest = "header = { size = 1048575, size_mod = 1048576 }";
        assert!(Systems::parse(&header_file(largest, "", "")).is_ok());
    }

    fn header_refusal(header: &str, ext: &str, block: &str) -> String {
        Systems::parse(&header_file(header, ext, block)).unwrap_err()
    }

    #[test]
    fn a_header_of_no_bytes_is_refused() {
        let err = header_refusal("header = { size = 0, size_mod = 1024 }", "", "");
        assert!(err.contains("system a: its header is 0 bytes"), "{err}");
    }

    #[test]
    fn a_header_not_shorter_than_its_grid_is_refused() {
        for size in [1024, 1025] {
            let rule = format!("header = {{ size = {size}, size_mod = 1024 }}");
            let err = header_refusal(&rule, "", "");
            assert!(err.contains("not 0 < size < size_mod"), "{err}");
        }
    }

    #[test]
    fn a_header_grid_over_a_mebibyte_is_refused() {
        let err = header_refusal("header = { size = 512, size_mod = 1048577 }", "", "");
        assert!(err.contains("size_mod <= 1048576"), "{err}");
    }

    #[test]
    fn a_header_rule_of_another_shape_is_refused() {
        for (rule, why) in [
            (
                "header = { size = 512, size_mod = 1024, magic = \"NES\" }",
                "unknown field",
            ),
            ("header = { size = 512 }", "missing field"),
            ("header = { size = -1, size_mod = 1024 }", "invalid value"),
            ("header = 512", "invalid type"),
        ] {
            let err = header_refusal(rule, "", "");
            assert!(err.contains(why), "{rule}: {err}");
        }
    }

    #[test]
    fn a_header_rule_beside_a_signature_block_is_refused() {
        let err = header_refusal(SNES_HEADER, "", SEGA_32X_BLOCK);
        assert!(
            err.contains("system a: it carries both a header rule and a signature block"),
            "{err}"
        );
    }

    #[test]
    fn a_header_rule_on_a_shared_extension_is_refused() {
        let err = header_refusal(SNES_HEADER, ", \"st\"", "");
        assert!(err.contains("lists the shared extension \"st\""), "{err}");
    }

    /// A signed extension wants a signature block of its system, which a rule excludes: refused
    /// with the block and without it.
    #[test]
    fn a_header_rule_on_a_signed_extension_is_refused() {
        let shared = |text: String| text.replace("[\"st\"]\nsigned", "[\"st\", \"md\"]\nsigned");
        for (block, why) in [
            (SEGA_32X_BLOCK, "both a header rule and a signature block"),
            ("", "carries no signature block"),
        ] {
            let text = shared(header_file(SNES_HEADER, ", \"md\"", block));
            let err = Systems::parse(&text).unwrap_err();
            assert!(err.contains(why), "{err}");
        }
    }

    #[test]
    fn a_header_rule_on_a_disc_image_is_refused() {
        let err = header_refusal(SNES_HEADER, ", \"iso\"", "");
        assert!(err.contains("\"iso\" names no single system"), "{err}");
    }

    /// ADR-048 A23 over the image's table: the systems with a rule are those whose dat lists
    /// headerless hashes (docs/specs/03, 5.1), and each is one its files' names alone decide
    /// (point 3).
    #[test]
    fn the_images_header_rules_are_the_proven_ones() {
        let s = image_systems();
        let ruled: Vec<(&str, u32, u32)> = s
            .list()
            .iter()
            .filter_map(|x| Some((x.id.as_str(), x.header?.size, x.header?.size_mod)))
            .collect();
        assert_eq!(
            ruled,
            [
                ("nes", 16, 1024),
                ("snes", 512, 1024),
                ("fds", 16, 65500),
                ("atari7800", 128, 1024),
                ("lynx", 64, 1024),
            ]
        );
        for (id, ..) in ruled {
            let n = s.list().iter().position(|x| x.id == id).unwrap();
            assert!(!s.signatures.signs(n), "{id}");
            for ext in &s.list()[n].extensions {
                let name = format!("Game.{ext}");
                assert_eq!(s.group(&name, &name), Group::System(id), "{ext}");
            }
        }
    }

    #[test]
    fn the_header_length_is_the_rules_on_the_grid_and_else_none() {
        let s = image_systems();
        for (system, len, want) in [
            ("snes", 1536, 512),
            ("snes", 4 * 1024 * 1024 + 512, 512),
            ("snes", 1024, 0),
            ("snes", 1000, 0),
            ("snes", 512, 0),
            ("snes", 0, 0),
            ("gb", 1536, 0),
            ("", 1536, 0),
            ("nosuch", 1536, 0),
        ] {
            assert_eq!(s.header_len(system, len), want, "{system:?} {len}");
        }
    }

    /// ADR-048 A37 point 1: the readings of a length are the answers of every system's rule, each
    /// once; a length may be on the grids of several.
    #[test]
    fn the_header_lengths_are_those_of_every_system() {
        let s = image_systems();
        // 512 over a multiple of 1024 and 16 over a multiple of 65500.
        let both = (1..)
            .map(|sides| sides * 65500 + 16)
            .find(|len| len % 1024 == 512)
            .unwrap();
        for (len, want) in [
            (1024, &[0][..]),
            (1000, &[0]),
            (512, &[0]),
            (0, &[0]),
            (1024 + 512, &[0, 512]),
            (1024 + 16, &[0, 16]),
            (65500 + 16, &[0, 16]),
            (1024 + 128, &[0, 128]),
            (1024 + 64, &[0, 64]),
            (both, &[0, 16, 512]),
        ] {
            assert_eq!(s.header_lens(len), want, "{len}");
            for system in s.list() {
                assert!(want.contains(&s.header_len(&system.id, len)));
            }
        }
    }

    #[test]
    fn a_piece_after_the_header_is_what_is_left_of_it() {
        assert_eq!(after_header(b"abcd", 0, 0), b"abcd");
        assert_eq!(after_header(b"abcd", 0, 3), b"d");
        assert_eq!(after_header(b"abcd", 0, 4), b"");
        assert_eq!(after_header(b"abcd", 0, 9), b"");
        assert_eq!(after_header(b"abcd", 7, 9), b"cd");
        assert_eq!(after_header(b"abcd", 9, 9), b"abcd");
    }

    #[test]
    fn the_file_is_read_from_disk() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("systems.toml");
        std::fs::write(&path, GOOD).unwrap();
        assert_eq!(Systems::read(&path).unwrap().list().len(), 2);
        assert!(Systems::read(&dir.path().join("missing.toml")).is_err());
        std::fs::write(&path, "x".repeat(MAX_SYSTEMS_FILE + 1)).unwrap();
        assert!(Systems::read(&path).is_err());
    }
}
