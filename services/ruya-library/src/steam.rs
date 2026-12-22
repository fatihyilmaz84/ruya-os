//! The profile's Steam games, read-only, from `steamapps/libraryfolders.vdf` and
//! `steamapps/appmanifest_*.acf`: the reader of `ruya-library profile-scan` (ADR-045), which
//! ruya-session runs as the profile's user. The service itself never calls it: it reads no home.
//!
//! Every file is read through `ruya_fs::Dir` (never through a link) with a size cap. The home is
//! walked relatively from one handle (`STEAM_ROOTS`), so a Steam root that is a link (or has a
//! link above it) is refused; the extra library folders `libraryfolders.vdf` names are opened as
//! bases of their own (where a library lives is the player's choice), and everything below them
//! is read never through a link.

use std::io;
use std::path::{Path, PathBuf};

use ruya_fs::{Dir, Kind as FsKind};
use ruya_vdf::{self as vdf, Value};

use crate::profile_items::{Game, SteamRead, MAX_ITEMS};

/// The Steam roots below a home (spec 03 section 5): native Steam, then the Flatpak Steam.
pub const STEAM_ROOTS: [&str; 2] = [
    ".local/share/Steam",
    ".var/app/com.valvesoftware.Steam/.local/share/Steam",
];

/// The most a `libraryfolders.vdf` may hold; a real one is a few kilobytes.
const MAX_LIBRARYFOLDERS: u64 = 1024 * 1024;
/// The most an `appmanifest_*.acf` may hold; a real one is a few kilobytes.
const MAX_MANIFEST: u64 = 1024 * 1024;
/// The most manifests read from one library; a real library has a few hundred.
const MAX_MANIFESTS: usize = 4096;

/// Entries that are tooling, not games.
const SKIPPED_PREFIXES: [&str; 3] = [
    "Proton",
    "Steam Linux Runtime",
    "Steamworks Common Redistributables",
];

/// `StateFlags` bit 4: fully installed.
const FULLY_INSTALLED: u64 = 4;

/// The data folder of the Flathub Steam below a home: what its sandbox calls `~/x` is
/// `<this>/x` on the host (the manifest's `--persist=.`).
const FLATPAK_STEAM_HOME: &str = ".var/app/com.valvesoftware.Steam";

/// The library folders a Steam root's `libraryfolders.vdf` names (new format:
/// `"0" { "path" "..." }`; old format: `"1" "path"`), in the file's order, each once, and whether
/// the file was read: no file names none and is complete; one that cannot be read or parsed names
/// none and is not.
pub fn library_paths(root: &Dir) -> (Vec<PathBuf>, bool) {
    let mut paths: Vec<PathBuf> = Vec::new();
    let rel = Path::new("steamapps").join("libraryfolders.vdf");
    let text = match read_text(root, &rel, MAX_LIBRARYFOLDERS) {
        Ok(text) => text,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return (paths, true),
        Err(err) => {
            eprintln!(
                "ruya-library: {} not read: {err}",
                root.path().join(&rel).display()
            );
            return (paths, false);
        }
    };
    let Ok(doc) = vdf::parse(&text) else {
        eprintln!(
            "ruya-library: cannot parse {}",
            root.path().join(&rel).display()
        );
        return (paths, false);
    };
    let Some(folders) = vdf::find(&doc, "libraryfolders") else {
        return (paths, false);
    };
    for entry in folders.value.entries() {
        let key = &entry.key;
        if key.is_empty() || !key.bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        let path = match &entry.value {
            Value::Str(p) => Some(p.as_str()),
            value @ Value::Obj(_) => value.get_str("path"),
        };
        if let Some(p) = path.filter(|p| !p.is_empty()) {
            let p = PathBuf::from(p);
            if !paths.contains(&p) {
                paths.push(p);
            }
        }
    }
    (paths, true)
}

/// The text of the file `rel` below `base`: an error when it is missing, a link, not a regular
/// file, over `limit` bytes or not UTF-8.
fn read_text(base: &Dir, rel: &Path, limit: u64) -> io::Result<String> {
    let bytes = base.read(rel, limit)?;
    String::from_utf8(bytes).map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "not UTF-8"))
}

/// What one `appmanifest_*.acf` says.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Manifest {
    /// A fully installed game.
    Ready(Game),
    /// A game that is there but not fully installed (an update pending, a download): its app id.
    NotReady(String),
    /// Tooling, not a game.
    Tool,
    /// Not a manifest this reader understands.
    Unreadable,
}

/// The game of an `appmanifest_*.acf`'s text: the app id by the shared rule
/// (`ruya_ids::valid_steam_appid`), fully installed by `StateFlags` bit 4.
pub fn parse_manifest(text: &str) -> Manifest {
    read_manifest(text).unwrap_or(Manifest::Unreadable)
}

fn read_manifest(text: &str) -> Option<Manifest> {
    let doc = Value::Obj(vdf::parse(text).ok()?);
    let state = doc.get("AppState")?;
    let appid = state.get_str("appid")?.trim();
    if !ruya_ids::valid_steam_appid(appid) {
        return None;
    }
    let flags: u64 = state.get_str("StateFlags")?.trim().parse().ok()?;
    let name = state.get_str("name").map(str::trim).unwrap_or_default();
    if SKIPPED_PREFIXES.iter().any(|p| name.starts_with(p)) {
        return Some(Manifest::Tool);
    }
    if flags & FULLY_INSTALLED == 0 || name.is_empty() {
        return Some(Manifest::NotReady(appid.to_owned()));
    }
    let last_played = state
        .get_str("LastPlayed")
        .and_then(|s| s.trim().parse::<i64>().ok())
        .unwrap_or(0)
        .max(0);
    Some(Manifest::Ready(Game {
        appid: appid.to_owned(),
        name: name.to_owned(),
        last_played,
    }))
}

/// Adds the manifests of one library folder to `found` (each app id once, at most `MAX_ITEMS` of
/// each kind). A file that cannot be read or understood is skipped, a link is not followed, and a
/// library is read up to `MAX_MANIFESTS` manifests; each of those leaves `found` incomplete, as
/// does a `steamapps` folder that cannot be listed (`must_exist`: also one that is not there, as a
/// library the file names always has one).
fn scan_library(lib: &Dir, must_exist: bool, found: &mut SteamRead) {
    let entries = match lib.entries(Path::new("steamapps")) {
        Ok(entries) => entries,
        Err(err) => {
            if must_exist || err.kind() != io::ErrorKind::NotFound {
                eprintln!(
                    "ruya-library: {}/steamapps not read: {err}",
                    lib.path().display()
                );
                found.complete = false;
            }
            return;
        }
    };
    let manifests: Vec<_> = entries
        .into_iter()
        .filter(|(name, _)| {
            let name = name.to_string_lossy();
            name.starts_with("appmanifest_") && name.ends_with(".acf")
        })
        .collect();
    if manifests.len() > MAX_MANIFESTS {
        found.complete = false;
    }
    for (name, kind) in manifests.into_iter().take(MAX_MANIFESTS) {
        let rel = Path::new("steamapps").join(name);
        let manifest = if kind == FsKind::File {
            read_text(lib, &rel, MAX_MANIFEST)
                .map_or(Manifest::Unreadable, |text| parse_manifest(&text))
        } else {
            Manifest::Unreadable
        };
        match manifest {
            Manifest::Ready(game) => {
                if found.games.iter().any(|g| g.appid == game.appid) {
                } else if found.games.len() < MAX_ITEMS {
                    found.games.push(game);
                } else {
                    found.complete = false;
                }
            }
            Manifest::NotReady(appid) => {
                if found.not_ready.contains(&appid) {
                } else if found.not_ready.len() < MAX_ITEMS {
                    found.not_ready.push(appid);
                } else {
                    found.complete = false;
                }
            }
            Manifest::Tool => {}
            Manifest::Unreadable => {
                eprintln!(
                    "ruya-library: {} not understood",
                    lib.path().join(&rel).display()
                );
                found.complete = false;
            }
        }
    }
}

/// The library folder `path` names, opened. In the Flathub Steam's file (`sandboxed`) a path
/// below the home that holds no library on the host (no `steamapps`) is the sandbox's name for a
/// folder of its data (`FLATPAK_STEAM_HOME`), the root's own entry among them; `None` for one that
/// was read already.
fn open_library(
    home: &Path,
    path: &Path,
    sandboxed: bool,
    read: &mut Vec<PathBuf>,
) -> Option<io::Result<Dir>> {
    if read.iter().any(|r| r == path) {
        return None;
    }
    let mut at = path.to_path_buf();
    let mut dir = Dir::open(path);
    let library = |d: &Dir| d.walk(Path::new("steamapps")).is_ok();
    if sandboxed && !dir.as_ref().is_ok_and(library) {
        if let Some(host) = sandbox_path(home, path) {
            if read.contains(&host) {
                return None;
            }
            if let Ok(inside) = Dir::open(&host) {
                (at, dir) = (host, Ok(inside));
            }
        }
    }
    read.push(at);
    Some(dir)
}

/// Where the Flathub Steam's `~/x` is on the host, for a `path` below `home` (by either name of
/// the home: `/home` links to `/var/home` on the image).
fn sandbox_path(home: &Path, path: &Path) -> Option<PathBuf> {
    let real = std::fs::canonicalize(home).ok();
    let rest = [Some(home), real.as_deref()]
        .into_iter()
        .flatten()
        .find_map(|h| path.strip_prefix(h).ok())?;
    Some(home.join(FLATPAK_STEAM_HOME).join(rest))
}

/// Every game of the Steam libraries below `home`: each root of `STEAM_ROOTS` walked from one
/// handle on `home`, then the library folders its `libraryfolders.vdf` names (a folder that was
/// read already, a root included, is read once). At most `MAX_ITEMS` games. `complete` says the
/// whole of it was read: every root that is there, its library file, every folder it names and
/// every manifest.
pub fn scan_home(home: &Path) -> SteamRead {
    let mut found = SteamRead::new();
    let home_dir = match Dir::open(home) {
        Ok(dir) => dir,
        Err(err) => {
            eprintln!("ruya-library: cannot open {}: {err}", home.display());
            found.complete = false;
            return found;
        }
    };
    let mut read: Vec<PathBuf> = Vec::new();
    for rel in STEAM_ROOTS {
        let root = match home_dir.walk(Path::new(rel)) {
            Ok(dir) => dir,
            Err(err) => {
                if err.kind() != io::ErrorKind::NotFound {
                    eprintln!("ruya-library: {rel} not read: {err}");
                    found.complete = false;
                }
                continue;
            }
        };
        scan_library(&root, false, &mut found);
        read.push(home.join(rel));
        let (paths, listed) = library_paths(&root);
        found.complete &= listed;
        let sandboxed = rel.starts_with(FLATPAK_STEAM_HOME);
        for path in paths {
            match open_library(home, &path, sandboxed, &mut read) {
                Some(Ok(lib)) => scan_library(&lib, true, &mut found),
                Some(Err(err)) => {
                    eprintln!("ruya-library: {} not read: {err}", path.display());
                    found.complete = false;
                }
                None => {}
            }
        }
    }
    let ready: Vec<&str> = found.games.iter().map(|g| g.appid.as_str()).collect();
    found.not_ready.retain(|id| !ready.contains(&id.as_str()));
    found
}

#[cfg(test)]
mod tests {
    use super::*;

    const LIBRARYFOLDERS: &str =
        include_str!("../tests/fixtures/steam/steamapps/libraryfolders.vdf");
    const MANIFEST_RACER: &str =
        include_str!("../tests/fixtures/steam/steamapps/appmanifest_220.acf");
    const MANIFEST_PROTON: &str =
        include_str!("../tests/fixtures/lib2/steamapps/appmanifest_1493710.acf");
    const MANIFEST_PUZZLE: &str =
        include_str!("../tests/fixtures/lib2/steamapps/appmanifest_400.acf");

    /// A home with native Steam and a second library folder outside it; `@ROOT@` and `@LIB2@` in
    /// libraryfolders.vdf are the two library paths. (temp, home, root, lib2).
    fn fixture_home() -> (tempfile::TempDir, PathBuf, PathBuf, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let root = home.join(STEAM_ROOTS[0]);
        let lib2 = dir.path().join("games");
        std::fs::create_dir_all(root.join("steamapps")).unwrap();
        std::fs::create_dir_all(lib2.join("steamapps")).unwrap();
        let quote = |p: &Path| p.to_string_lossy().replace('\\', "\\\\");
        std::fs::write(
            root.join("steamapps/libraryfolders.vdf"),
            LIBRARYFOLDERS
                .replace("@ROOT@", &quote(&root))
                .replace("@LIB2@", &quote(&lib2)),
        )
        .unwrap();
        std::fs::write(root.join("steamapps/appmanifest_220.acf"), MANIFEST_RACER).unwrap();
        std::fs::write(lib2.join("steamapps/appmanifest_400.acf"), MANIFEST_PUZZLE).unwrap();
        std::fs::write(
            lib2.join("steamapps/appmanifest_1493710.acf"),
            MANIFEST_PROTON,
        )
        .unwrap();
        (dir, home, root, lib2)
    }

    fn appids(games: &[Game]) -> Vec<&str> {
        let mut ids: Vec<&str> = games.iter().map(|g| g.appid.as_str()).collect();
        ids.sort_unstable();
        ids
    }

    fn manifest(appid: &str, flags: &str) -> String {
        format!("\"AppState\"\n{{\n\"appid\" \"{appid}\"\n\"name\" \"Game {appid}\"\n\"StateFlags\" \"{flags}\"\n}}\n")
    }

    #[test]
    fn the_fixture_home_yields_the_two_real_games() {
        let (_dir, home, _, _) = fixture_home();
        let mut games = scan_home(&home).games;
        games.sort_by(|a, b| a.appid.cmp(&b.appid));
        assert_eq!(appids(&games), ["220", "400"], "Proton is skipped");
        assert_eq!(games[0].name, "Turbo Racer");
        assert_eq!(games[0].last_played, 1_700_000_000);
        assert_eq!(games[1].name, "Block Puzzle");
        assert_eq!(games[1].last_played, 0, "no LastPlayed means unknown");
    }

    #[test]
    fn both_roots_are_read_and_a_game_in_both_counts_once() {
        let (_dir, home, _, _) = fixture_home();
        let flat = home.join(STEAM_ROOTS[1]).join("steamapps");
        std::fs::create_dir_all(&flat).unwrap();
        std::fs::write(flat.join("appmanifest_70.acf"), manifest("70", "4")).unwrap();
        std::fs::write(flat.join("appmanifest_220.acf"), MANIFEST_RACER).unwrap();
        assert_eq!(appids(&scan_home(&home).games), ["220", "400", "70"]);
    }

    #[test]
    fn library_paths_lists_the_folders_once() {
        let (_dir, home, root, lib2) = fixture_home();
        let steam = Dir::open(&home)
            .unwrap()
            .walk(Path::new(STEAM_ROOTS[0]))
            .unwrap();
        assert_eq!(
            library_paths(&steam).0,
            vec![root, lib2],
            "Steam lists the root itself first"
        );
    }

    #[test]
    fn old_format_library_folders() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(dir.path().join("steamapps")).unwrap();
        std::fs::write(
            dir.path().join("steamapps/libraryfolders.vdf"),
            "\"LibraryFolders\"\n{\n\t\"TimeNextStatsReport\"\t\"1\"\n\t\"1\"\t\"/mnt/other\"\n}\n",
        )
        .unwrap();
        let paths = library_paths(&Dir::open(dir.path()).unwrap()).0;
        assert_eq!(paths, vec![PathBuf::from("/mnt/other")]);
    }

    #[test]
    fn a_missing_home_root_or_broken_library_file_gives_what_is_there() {
        let dir = tempfile::tempdir().unwrap();
        assert!(scan_home(&dir.path().join("nobody")).games.is_empty());
        assert!(scan_home(dir.path()).games.is_empty(), "no Steam at all");
        let root = dir.path().join(STEAM_ROOTS[0]);
        std::fs::create_dir_all(root.join("steamapps")).unwrap();
        std::fs::write(root.join("steamapps/libraryfolders.vdf"), "\"a\" {").unwrap();
        std::fs::write(root.join("steamapps/appmanifest_9.acf"), manifest("9", "4")).unwrap();
        assert!(library_paths(&Dir::open(&root).unwrap()).0.is_empty());
        assert_eq!(appids(&scan_home(dir.path()).games), ["9"]);
    }

    fn game_of(manifest: &str) -> Option<Game> {
        match parse_manifest(manifest) {
            Manifest::Ready(game) => Some(game),
            _ => None,
        }
    }

    #[test]
    fn only_fully_installed_manifests_count() {
        assert!(game_of(&manifest("7", "4")).is_some());
        assert!(game_of(&manifest("7", "6")).is_some(), "bit 4 among others");
        for flags in ["1026", "0"] {
            assert_eq!(
                parse_manifest(&manifest("7", flags)),
                Manifest::NotReady("7".into()),
                "{flags}: there, bit 4 clear"
            );
        }
        assert_eq!(parse_manifest(&manifest("7", "x")), Manifest::Unreadable);
    }

    #[test]
    fn app_ids_follow_the_shared_rule() {
        assert!(game_of(&manifest("1234567890", "4")).is_some());
        assert!(
            game_of(&manifest("12345678901", "4")).is_none(),
            "eleven digits"
        );
        assert!(game_of(&manifest("../x", "4")).is_none());
        assert!(game_of(&manifest("", "4")).is_none());
    }

    #[test]
    fn keys_in_any_case() {
        let text = "\"AppState\" { \"AppID\" \"9\" \"Name\" \"Nine\" \"stateflags\" \"4\" \"lastplayed\" \"5\" }";
        let game = game_of(text).unwrap();
        assert_eq!(game.appid, "9");
        assert_eq!(game.last_played, 5);
    }

    #[test]
    fn tooling_is_skipped() {
        for name in [
            "Proton 9.0",
            "Proton Experimental",
            "Steam Linux Runtime 3.0 (sniper)",
            "Steamworks Common Redistributables",
        ] {
            let text = format!(
                "\"AppState\" {{ \"appid\" \"1\" \"name\" \"{name}\" \"StateFlags\" \"4\" }}"
            );
            assert_eq!(parse_manifest(&text), Manifest::Tool, "{name}");
        }
    }

    #[test]
    fn garbage_manifests_are_none() {
        for text in ["", "\"AppState\" {", "\"Other\" { \"appid\" \"1\" }"] {
            assert_eq!(parse_manifest(text), Manifest::Unreadable, "{text}");
        }
    }

    #[test]
    fn an_oversized_manifest_is_refused() {
        let (_dir, home, root, _) = fixture_home();
        let big = format!(
            "{}{}",
            manifest("220", "4"),
            " ".repeat(MAX_MANIFEST as usize)
        );
        std::fs::write(root.join("steamapps/appmanifest_220.acf"), big).unwrap();
        assert_eq!(
            appids(&scan_home(&home).games),
            ["400"],
            "only the small manifest is read"
        );
    }

    #[test]
    fn an_oversized_library_file_leaves_the_root_only() {
        let (_dir, home, root, _) = fixture_home();
        let file = root.join("steamapps/libraryfolders.vdf");
        // A comment pads the real fixture past the cap and it still parses: only the cap refuses it.
        let mut big = std::fs::read_to_string(&file).unwrap();
        big.push_str(&format!("//{}\n", "x".repeat(MAX_LIBRARYFOLDERS as usize)));
        std::fs::write(&file, big).unwrap();
        assert_eq!(appids(&scan_home(&home).games), ["220"]);
    }

    #[test]
    fn more_manifests_than_the_caps_are_not_read() {
        let (_dir, home, root, _) = fixture_home();
        // 4097 more manifests in the root library: past both caps.
        for id in 1000..1000 + MAX_MANIFESTS + 1 {
            let at = root.join(format!("steamapps/appmanifest_{id}.acf"));
            std::fs::write(at, manifest(&id.to_string(), "4")).unwrap();
        }
        let games = scan_home(&home).games;
        assert_eq!(
            games.len(),
            MAX_ITEMS,
            "the home stops at the document's cap"
        );
        assert!(
            !games.iter().any(|g| g.appid == "400"),
            "the second library adds nothing past the cap"
        );
    }

    /// RUY-1880: a library that is not there (a drive not mounted) makes the read incomplete,
    /// and it is complete again when it is back.
    #[test]
    fn a_missing_library_folder_leaves_the_read_incomplete() {
        let (dir, home, _, lib2) = fixture_home();
        assert!(scan_home(&home).complete);
        let away = dir.path().join("unplugged");
        std::fs::rename(&lib2, &away).unwrap();
        let read = scan_home(&home);
        assert_eq!(appids(&read.games), ["220"]);
        assert!(!read.complete);
        // An empty mount point is as missing.
        std::fs::create_dir(&lib2).unwrap();
        assert!(!scan_home(&home).complete);
        std::fs::remove_dir(&lib2).unwrap();
        std::fs::rename(&away, &lib2).unwrap();
        assert!(scan_home(&home).complete);
    }

    #[test]
    fn what_cannot_be_read_or_understood_leaves_the_read_incomplete() {
        for (rel, content) in [
            ("steamapps/appmanifest_9.acf", "\"AppState\" {"),
            ("steamapps/libraryfolders.vdf", "\"a\" {"),
        ] {
            let (_dir, home, root, _) = fixture_home();
            std::fs::write(root.join(rel), content).unwrap();
            assert!(!scan_home(&home).complete, "{rel}");
        }
        // A manifest that cannot be read: not text, or (below) a folder in its place.
        let (_dir, home, root, _) = fixture_home();
        std::fs::write(root.join("steamapps/appmanifest_9.acf"), [0xff, 0xfe]).unwrap();
        assert!(!scan_home(&home).complete, "not UTF-8");
        let (_dir, home, root, _) = fixture_home();
        std::fs::create_dir(root.join("steamapps/appmanifest_9.acf")).unwrap();
        assert!(!scan_home(&home).complete);
        // No Steam, or none of its folders yet, is a whole read of nothing.
        let none = tempfile::tempdir().unwrap();
        assert!(scan_home(none.path()).complete);
        std::fs::create_dir_all(none.path().join(STEAM_ROOTS[0])).unwrap();
        assert!(scan_home(none.path()).complete);
    }

    #[test]
    fn a_game_being_updated_is_not_ready() {
        let (_dir, home, root, _) = fixture_home();
        std::fs::write(
            root.join("steamapps/appmanifest_220.acf"),
            manifest("220", "1026"),
        )
        .unwrap();
        let read = scan_home(&home);
        assert_eq!(appids(&read.games), ["400"]);
        assert_eq!(read.not_ready, ["220"]);
        assert!(read.complete);
    }

    /// The Flathub Steam names folders by its sandbox's paths: `~/x` is
    /// `~/.var/app/com.valvesoftware.Steam/x` on the host, the root itself first.
    #[test]
    fn the_flathub_steams_sandbox_paths_are_the_data_folder() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let data = home.join(FLATPAK_STEAM_HOME);
        let root = home.join(STEAM_ROOTS[1]);
        let games = data.join("Games");
        std::fs::create_dir_all(root.join("steamapps")).unwrap();
        std::fs::create_dir_all(games.join("steamapps")).unwrap();
        let quote = |p: &Path| p.to_string_lossy().replace('\\', "\\\\");
        let vdf = format!(
            "\"libraryfolders\" {{ \"0\" {{ \"path\" \"{}\" }} \"1\" {{ \"path\" \"{}\" }} }}",
            quote(&home.join(STEAM_ROOTS[0])),
            quote(&home.join("Games")),
        );
        std::fs::write(root.join("steamapps/libraryfolders.vdf"), vdf).unwrap();
        std::fs::write(
            games.join("steamapps/appmanifest_8.acf"),
            manifest("8", "4"),
        )
        .unwrap();
        let read = scan_home(&home);
        assert_eq!(appids(&read.games), ["8"]);
        assert!(read.complete);
        // A folder of that name on the host with no library in it hides nothing.
        std::fs::create_dir_all(home.join("Games")).unwrap();
        let read = scan_home(&home);
        assert_eq!(appids(&read.games), ["8"]);
        assert!(read.complete);
    }

    #[cfg(unix)]
    #[test]
    fn a_link_to_a_manifest_is_refused() {
        let (dir, home, root, _) = fixture_home();
        let elsewhere = dir.path().join("elsewhere.acf");
        std::fs::write(&elsewhere, manifest("7", "4")).unwrap();
        std::os::unix::fs::symlink(&elsewhere, root.join("steamapps/appmanifest_7.acf")).unwrap();
        assert_eq!(appids(&scan_home(&home).games), ["220", "400"]);
    }

    #[cfg(unix)]
    #[test]
    fn a_steam_root_that_is_a_link_is_refused() {
        let (dir, home, root, _) = fixture_home();
        let moved = dir.path().join("moved-steam");
        std::fs::rename(&root, &moved).unwrap();
        std::os::unix::fs::symlink(&moved, &root).unwrap();
        assert!(
            scan_home(&home).games.is_empty(),
            "the root and the libraries it names are not read"
        );
        // A link higher up (.local) is refused the same way.
        std::fs::remove_file(&root).unwrap();
        let local = home.join(".local");
        let elsewhere = dir.path().join("moved-local");
        std::fs::rename(&local, &elsewhere).unwrap();
        std::fs::rename(&moved, elsewhere.join("share/Steam")).unwrap();
        std::os::unix::fs::symlink(&elsewhere, &local).unwrap();
        assert!(scan_home(&home).games.is_empty());
    }

    #[cfg(unix)]
    #[test]
    fn a_link_to_the_library_file_leaves_the_root_only() {
        let (dir, home, root, _) = fixture_home();
        let real = root.join("steamapps/libraryfolders.vdf");
        let moved = dir.path().join("moved.vdf");
        std::fs::rename(&real, &moved).unwrap();
        std::os::unix::fs::symlink(&moved, &real).unwrap();
        assert_eq!(appids(&scan_home(&home).games), ["220"]);
    }
}
