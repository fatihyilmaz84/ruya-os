//! Where an installed Flatpak's icon is on the disk (RUY-458): the PNG files Flatpak exported for
//! the app, then the ones the AppStream data of its remote brought along. It names files and gives
//! their bytes; an icon is an untrusted picture, so whether it is one is for the picture helper to
//! say (ADR-063, `pictures.rs`), which is asked for one candidate after the other.
//!
//! An SVG is never a candidate (the helper refuses it, 05 "Art"): an app that exports only one has
//! the PNG its remote drew from it.

use std::collections::{HashMap, HashSet};
use std::io;
use std::path::{Path, PathBuf};

use ruya_play_art::Role;

/// The most files tried for one app.
pub const MAX_CANDIDATES: usize = 3;
/// The most of them that are exports, so that an app whose own files are all refused still gets
/// the icon its remote made.
const MAX_EXPORTS: usize = 2;

/// One file that may be the app's icon.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Candidate {
    /// The app's own folder (an export) or its remote's AppStream folder, free of links.
    within: PathBuf,
    /// The file itself below it, every link resolved.
    file: PathBuf,
    /// The side in pixels its size folder names (`256x256@2` is 512): the order, not a checked
    /// fact.
    pub side: u32,
}

impl Candidate {
    /// The file's bytes, opened once as a regular file and through no link, so a file swapped for
    /// a link since it was looked for is not read. `None` when it is gone or over the role's cap.
    pub fn read(&self) -> Option<Vec<u8>> {
        ruya_fs::Dir::open(&self.within)
            .and_then(|dir| dir.read(&self.file, Role::FlatpakIcon.limits().max_bytes as u64))
            .ok()
    }
}

/// The size folders of one installation, listed once for all of its apps.
pub struct IconFolders {
    /// Every folder was listed. When not, an app without a candidate may have an icon all the same.
    pub complete: bool,
    /// The installation's folder, links resolved.
    root: PathBuf,
    exported: Vec<(u32, PathBuf)>,
    /// By remote.
    cached: HashMap<String, Vec<(u32, PathBuf)>>,
}

impl IconFolders {
    /// The icon folders of the installation at `root`; none of them for one that is not there. One
    /// that cannot be listed is logged and makes the rest not [`IconFolders::complete`].
    pub fn read(root: &Path) -> IconFolders {
        let mut folders = IconFolders {
            complete: true,
            root: PathBuf::new(),
            exported: Vec::new(),
            cached: HashMap::new(),
        };
        match std::fs::canonicalize(root) {
            Ok(real) => folders.root = real,
            Err(err) => {
                folders.complete = is_absent(&err);
                if !folders.complete {
                    eprintln!(
                        "ruya-library: {} does not open for icons: {err}",
                        root.display()
                    );
                }
                return folders;
            }
        }
        folders.exported = folders.sizes(&folders.root.join("exports/share/icons/hicolor"), "apps");
        for (remote, folder) in folders.list(&folders.root.join("appstream")) {
            let mut sizes = Vec::new();
            for (_arch, folder) in folders.list(&folder) {
                sizes.extend(folders.sizes(&folder.join("active/icons"), ""));
            }
            folders.cached.insert(remote, sizes);
        }
        folders
    }

    /// The side and the folder of the files of each size folder in `dir`: its `files`, itself for
    /// "". Each is listed only to know that it can be read: an app's file is asked for by its name,
    /// and one missing from a folder that cannot be read would count as no icon.
    fn sizes(&mut self, dir: &Path, files: &str) -> Vec<(u32, PathBuf)> {
        let mut sizes = Vec::new();
        for (name, folder) in self.list(dir) {
            let Some(side) = side_of(&name) else { continue };
            let folder = if files.is_empty() {
                folder
            } else {
                folder.join(files)
            };
            self.list(&folder);
            sizes.push((side, folder));
        }
        sizes
    }

    /// [`names`] of `dir`; when it cannot be listed, none and no longer complete.
    fn list(&mut self, dir: &Path) -> Vec<(String, PathBuf)> {
        names(dir).unwrap_or_else(|err| {
            eprintln!(
                "ruya-library: {} is not listed for icons: {err}",
                dir.display()
            );
            self.complete = false;
            Vec::new()
        })
    }

    /// The files to try for the icon of app `id`, installed from the remote `origin`, at most
    /// `MAX_CANDIDATES`: the largest exported ones first, then the largest of the remote's AppStream
    /// data. All are regular files named `<id>.png` within the role's byte and side limits (the
    /// side by the folder's name), each file once. An export counts only when it ends inside the
    /// app's own folder, a cached icon only inside its remote's; another remote's icon for the
    /// same id is never taken.
    pub fn candidates(&self, id: &str, origin: &str) -> Vec<Candidate> {
        if !ruya_flatpak::valid_app_id(id) {
            return Vec::new();
        }
        let file = format!("{id}.png");
        let look = |sizes: &[(u32, PathBuf)], within: PathBuf| {
            let mut found: Vec<Candidate> = sizes
                .iter()
                .filter_map(|(side, folder)| {
                    let file = file_within(&folder.join(&file), &within)?;
                    let (within, side) = (within.clone(), *side);
                    Some(Candidate { within, file, side })
                })
                .collect();
            found.sort_by_key(|c| std::cmp::Reverse(c.side));
            let mut seen = HashSet::new();
            found.retain(|c| seen.insert(c.file.clone()));
            found
        };
        let mut found = look(&self.exported, self.root.join("app").join(id));
        found.truncate(MAX_EXPORTS);
        if let Some(sizes) = self.cached.get(origin) {
            found.extend(look(sizes, self.root.join("appstream").join(origin)));
        }
        found.truncate(MAX_CANDIDATES);
        found
    }
}

/// Whether `err` says that there is no such folder, which is an answer: it has no icons.
fn is_absent(err: &io::Error) -> bool {
    matches!(
        err.kind(),
        io::ErrorKind::NotFound | io::ErrorKind::NotADirectory
    )
}

/// The entries of `dir` with a UTF-8 name; none when there is no such folder.
fn names(dir: &Path) -> io::Result<Vec<(String, PathBuf)>> {
    let entries = match std::fs::read_dir(dir) {
        Err(err) if is_absent(&err) => return Ok(Vec::new()),
        entries => entries?,
    };
    let mut names = Vec::new();
    for entry in entries {
        let entry = entry?;
        if let Ok(name) = entry.file_name().into_string() {
            names.push((name, entry.path()));
        }
    }
    Ok(names)
}

/// The side in pixels of a size folder's name: `<n>x<n>`, or `<n>x<n>@<scale>`; `None` for any
/// other name (`scalable`, `symbolic`) and for a side outside the role's limits.
fn side_of(name: &str) -> Option<u32> {
    let (size, scale) = match name.split_once('@') {
        Some((size, scale)) => (size, scale.parse::<u32>().ok()?),
        None => (name, 1),
    };
    let (width, height) = size.split_once('x')?;
    let side = width.parse::<u32>().ok()?.checked_mul(scale)?;
    let limits = Role::FlatpakIcon.limits();
    (width == height && (limits.min_side..=limits.max_side).contains(&side)).then_some(side)
}

/// The file `path` leads to, links resolved, below the folder `within` (itself free of links):
/// `None` when it is not inside it, not a regular file, empty or over the role's byte cap.
fn file_within(path: &Path, within: &Path) -> Option<PathBuf> {
    let real = std::fs::canonicalize(path).ok()?;
    let meta = std::fs::symlink_metadata(&real).ok()?;
    let max = Role::FlatpakIcon.limits().max_bytes as u64;
    if !meta.is_file() || !(1..=max).contains(&meta.len()) {
        return None;
    }
    Some(real.strip_prefix(within).ok()?.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "org.example.Racer";
    const MAX: usize = 2 * 1024 * 1024;

    /// An installation as Flatpak lays it out: `app/<id>/current` -> `x86_64/stable`, `active` ->
    /// the commit, and every exported file a link through both into the deployment.
    struct Installation {
        dir: tempfile::TempDir,
    }

    fn native(path: &str) -> PathBuf {
        path.split('/').collect()
    }

    /// A link at `at`, replacing one that is there.
    fn link(target: &Path, at: &Path, _folder: bool) {
        std::fs::create_dir_all(at.parent().unwrap()).unwrap();
        #[cfg(unix)]
        {
            let _ = std::fs::remove_file(at);
            std::os::unix::fs::symlink(target, at).unwrap();
        }
        #[cfg(windows)]
        if _folder {
            let _ = std::fs::remove_dir(at);
            std::os::windows::fs::symlink_dir(target, at).unwrap();
        } else {
            let _ = std::fs::remove_file(at);
            std::os::windows::fs::symlink_file(target, at).unwrap();
        }
    }

    fn write(path: &Path, bytes: usize) {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, vec![b'x'; bytes]).unwrap();
    }

    impl Installation {
        /// `None` where this host lets nobody make a link (Windows without developer mode).
        fn new() -> Option<Installation> {
            let dir = tempfile::tempdir().unwrap();
            #[cfg(windows)]
            if std::os::windows::fs::symlink_file("a", dir.path().join("probe")).is_err() {
                eprintln!("cannot create a symlink on this host");
                return None;
            }
            Some(Installation { dir })
        }

        fn at(&self, path: &str) -> PathBuf {
            self.dir.path().join(native(path))
        }

        /// Deploys `commit` of app `id` and makes it the active one.
        fn deploy(&self, id: &str, commit: &str) {
            std::fs::create_dir_all(self.at(&format!("app/{id}/x86_64/stable/{commit}"))).unwrap();
            let branch = format!("app/{id}/x86_64/stable");
            link(&native(commit), &self.at(&format!("{branch}/active")), true);
            link(
                &native("x86_64/stable"),
                &self.at(&format!("app/{id}/current")),
                true,
            );
        }

        /// The link Flatpak exports for `<size>/apps/<name>` of app `id`.
        fn export_link(&self, id: &str, size: &str, name: &str) {
            let inside = format!("share/icons/hicolor/{size}/apps/{name}");
            link(
                &native(&format!(
                    "../../../../../../app/{id}/current/active/export/{inside}"
                )),
                &self.at(&format!("exports/{inside}")),
                false,
            );
        }

        fn deployed(&self, id: &str, commit: &str, size: &str, name: &str) -> PathBuf {
            self.at(&format!(
                "app/{id}/x86_64/stable/{commit}/export/share/icons/hicolor/{size}/apps/{name}"
            ))
        }

        fn export(&self, id: &str, commit: &str, size: &str, name: &str, bytes: usize) {
            write(&self.deployed(id, commit, size, name), bytes);
            self.export_link(id, size, name);
        }

        fn cache(&self, remote: &str, size: &str, bytes: usize) {
            let arch = format!("appstream/{remote}/x86_64");
            write(
                &self.at(&format!("{arch}/c0ffee/icons/{size}/{ID}.png")),
                bytes,
            );
            link(&native("c0ffee"), &self.at(&format!("{arch}/active")), true);
        }

        /// The candidates as `(side, path below the installation)`.
        fn found(&self, id: &str, origin: &str) -> Vec<(u32, String)> {
            let root = std::fs::canonicalize(self.dir.path()).unwrap();
            IconFolders::read(self.dir.path())
                .candidates(id, origin)
                .into_iter()
                .map(|c| {
                    let path = c.within.join(&c.file);
                    let below = path.strip_prefix(&root).unwrap().to_string_lossy();
                    (c.side, below.replace('\\', "/"))
                })
                .collect()
        }

        fn sides(&self) -> Vec<u32> {
            self.found(ID, "flathub").iter().map(|(s, _)| *s).collect()
        }
    }

    fn exported(commit: &str, size: &str) -> String {
        format!("app/{ID}/x86_64/stable/{commit}/export/share/icons/hicolor/{size}/apps/{ID}.png")
    }

    fn cached(remote: &str, size: &str) -> String {
        format!("appstream/{remote}/x86_64/c0ffee/icons/{size}/{ID}.png")
    }

    #[test]
    fn a_size_folder_names_a_square_within_the_roles_sides() {
        assert_eq!(side_of("128x128"), Some(128));
        assert_eq!(side_of("64x64@2"), Some(128));
        assert_eq!(side_of("256x256@2"), Some(512));
        assert_eq!(side_of("1024x1024"), Some(1024));
        for name in [
            "scalable",
            "symbolic",
            "",
            "x",
            "0x0",
            "64x64",
            "127x127",
            "64x48",
            "64",
            "-64x-64",
            "2048x2048",
            "1024x1024@2",
            "64x64@",
            "64x64@0",
            "4294967295x4294967295@2",
        ] {
            assert_eq!(side_of(name), None, "{name}");
        }
    }

    #[test]
    fn the_largest_exports_come_first_then_the_largest_cached_icon() {
        let Some(i) = Installation::new() else { return };
        i.deploy(ID, "aaaa");
        let png = format!("{ID}.png");
        i.export(ID, "aaaa", "48x48", &png, 10);
        i.export(ID, "aaaa", "128x128", &png, 10);
        i.cache("flathub", "128x128", 10);
        i.cache("flathub", "128x128@2", 10);
        assert_eq!(
            i.found(ID, "flathub"),
            [
                (128, exported("aaaa", "128x128")),
                (256, cached("flathub", "128x128@2")),
                (128, cached("flathub", "128x128")),
            ],
            "an export of 48 px is none"
        );
        i.export(ID, "aaaa", "256x256", &png, 10);
        i.export(ID, "aaaa", "512x512", &png, 10);
        assert_eq!(
            i.found(ID, "flathub"),
            [
                (512, exported("aaaa", "512x512")),
                (256, exported("aaaa", "256x256")),
                (256, cached("flathub", "128x128@2")),
            ],
            "three in all, the remote's among them"
        );
    }

    #[test]
    fn the_bytes_are_the_files_and_a_link_put_in_its_place_is_not_read() {
        let Some(i) = Installation::new() else { return };
        i.cache("flathub", "128x128", 10);
        let found = IconFolders::read(i.dir.path()).candidates(ID, "flathub");
        assert_eq!(found[0].read(), Some(vec![b'x'; 10]));
        let file = i.at(&cached("flathub", "128x128"));
        write(&file, MAX + 1);
        assert_eq!(found[0].read(), None, "it grew over the cap");
        write(&i.at("secret.png"), 10);
        link(&i.at("secret.png"), &file, false);
        assert_eq!(found[0].read(), None);
    }

    #[test]
    fn an_app_that_exports_only_an_svg_has_its_remotes_png() {
        let Some(i) = Installation::new() else { return };
        i.deploy(ID, "aaaa");
        i.export(ID, "aaaa", "scalable", &format!("{ID}.svg"), 10);
        i.export(ID, "aaaa", "256x256", &format!("{ID}.svg"), 10);
        assert_eq!(i.found(ID, "flathub"), []);
        i.cache("flathub", "128x128", 10);
        assert_eq!(
            i.found(ID, "flathub"),
            [(128, cached("flathub", "128x128"))]
        );
    }

    #[test]
    fn another_remotes_icon_or_another_apps_is_never_taken() {
        let Some(i) = Installation::new() else { return };
        i.deploy(ID, "aaaa");
        i.export(ID, "aaaa", "256x256", &format!("{ID}.Helper.png"), 10);
        i.cache("elsewhere", "128x128", 10);
        for origin in ["flathub", "", "..", "elsewhere/../elsewhere"] {
            assert_eq!(i.found(ID, origin), [], "{origin}");
        }
        assert_eq!(i.found(ID, "elsewhere").len(), 1);
    }

    #[test]
    fn an_empty_file_a_huge_one_and_a_folder_are_left_out() {
        let Some(i) = Installation::new() else { return };
        i.deploy(ID, "aaaa");
        let png = format!("{ID}.png");
        i.export(ID, "aaaa", "1024x1024", &png, MAX + 1);
        i.export(ID, "aaaa", "512x512", &png, 0);
        std::fs::create_dir_all(i.deployed(ID, "aaaa", "256x256", &png)).unwrap();
        i.export_link(ID, "256x256", &png);
        i.export(ID, "aaaa", "128x128", &png, MAX);
        assert_eq!(i.sides(), [128]);
    }

    #[test]
    fn a_link_out_of_the_apps_own_folder_is_refused() {
        let Some(i) = Installation::new() else { return };
        let png = format!("{ID}.png");
        let other = "org.example.Other";
        i.deploy(ID, "aaaa");
        i.deploy(other, "bbbb");
        i.export(other, "bbbb", "256x256", "org.example.Other.png", 10);
        let outside = tempfile::tempdir().unwrap();
        write(&outside.path().join("secret.png"), 10);
        // The export is a proper link; the deployed file behind it is one that leads away: out of
        // the installation, and into another app.
        for (size, target) in [
            ("512x512", outside.path().join("secret.png")),
            (
                "256x256",
                i.deployed(other, "bbbb", "256x256", "org.example.Other.png"),
            ),
        ] {
            link(&target, &i.deployed(ID, "aaaa", size, &png), false);
            i.export_link(ID, size, &png);
        }
        // An app whose id only starts with this one's is another app too.
        let longer = format!("{ID}.Extra");
        i.deploy(&longer, "cccc");
        i.export(&longer, "cccc", "128x128", "x.png", 10);
        link(
            &i.deployed(&longer, "cccc", "128x128", "x.png"),
            &i.deployed(ID, "aaaa", "128x128", &png),
            false,
        );
        i.export_link(ID, "128x128", &png);
        // A cached icon that leads out of its remote's folder.
        i.cache("flathub", "128x128", 10);
        link(
            &outside.path().join("secret.png"),
            &i.at(&cached("flathub", "128x128")),
            false,
        );
        assert!(i.sides().is_empty());
        // A link that stays inside the app's folder is the app's own business, and one file
        // under two sizes is one candidate, of the larger.
        i.export(ID, "aaaa", "192x192", &png, 10);
        link(
            &i.deployed(ID, "aaaa", "192x192", &png),
            &i.deployed(ID, "aaaa", "384x384", &png),
            false,
        );
        i.export_link(ID, "384x384", &png);
        assert_eq!(i.found(ID, "flathub"), [(384, exported("aaaa", "192x192"))]);
    }

    #[test]
    fn an_update_names_another_file_and_a_removed_app_none() {
        let Some(i) = Installation::new() else { return };
        let png = format!("{ID}.png");
        i.deploy(ID, "aaaa");
        i.export(ID, "aaaa", "128x128", &png, 10);
        assert_eq!(i.found(ID, "flathub"), [(128, exported("aaaa", "128x128"))]);
        write(&i.deployed(ID, "bbbb", "128x128", &png), 10);
        i.deploy(ID, "bbbb");
        assert_eq!(i.found(ID, "flathub"), [(128, exported("bbbb", "128x128"))]);
        // Removed: the deployment is gone, the export's link leads nowhere.
        std::fs::remove_dir_all(i.at(&format!("app/{ID}"))).unwrap();
        assert_eq!(i.found(ID, "flathub"), []);
    }

    #[test]
    fn no_icon_no_installation_and_no_id_are_no_candidates() {
        let Some(i) = Installation::new() else { return };
        i.deploy(ID, "aaaa");
        assert_eq!(i.found(ID, "flathub"), []);
        i.cache("flathub", "128x128", 10);
        for id in ["", "..", "../org.example.Racer", "org.example.Racer/x"] {
            assert_eq!(i.found(id, "flathub"), [], "{id}");
        }
        let gone = IconFolders::read(&i.at("not-there"));
        assert_eq!(gone.candidates(ID, "flathub"), []);
    }

    /// RUY-2119: a folder that is not there has no icons; one that cannot be listed says nothing.
    #[test]
    fn a_folder_that_cannot_be_listed_is_not_an_empty_one() {
        // No path of any host: neither "not found" nor a folder.
        let unreadable = Path::new("a\0b");
        assert!(names(unreadable).is_err());
        assert!(!IconFolders::read(unreadable).complete);
        let dir = tempfile::tempdir().unwrap();
        let at = |path: &str| dir.path().join(native(path));
        assert!(IconFolders::read(&at("not-there")).complete);
        assert!(IconFolders::read(dir.path()).complete, "without a folder");
        // Files among the remotes and the architectures are no folders.
        write(&at("appstream/.lock"), 1);
        write(&at("appstream/flathub/.timestamp"), 1);
        write(
            &at("appstream/elsewhere/x86_64/active/icons/128x128/x.png"),
            1,
        );
        let folders = IconFolders::read(dir.path());
        assert!(folders.complete);
        assert_eq!(folders.cached["elsewhere"].len(), 1);

        let Some(i) = Installation::new() else { return };
        i.cache("flathub", "128x128", 10);
        let active = i.at("appstream/elsewhere/x86_64/active");
        link(&active, &active, true);
        let folders = IconFolders::read(i.dir.path());
        assert!(!folders.complete, "a link to itself cannot be listed");
        assert_eq!(folders.candidates(ID, "flathub").len(), 1, "the others are");
    }

    /// RUY-2119: a size folder that cannot be listed, one of either kind, makes the read incomplete.
    #[test]
    fn a_size_folder_that_cannot_be_listed_is_not_an_empty_one() {
        for bad in [
            "exports/share/icons/hicolor/128x128",
            "exports/share/icons/hicolor/128x128/apps",
            "appstream/flathub/x86_64/active/icons/128x128",
        ] {
            let Some(i) = Installation::new() else { return };
            let bad = i.at(bad);
            std::fs::create_dir_all(bad.parent().unwrap()).unwrap();
            assert!(IconFolders::read(i.dir.path()).complete, "not there yet");
            link(&bad, &bad, true);
            let folders = IconFolders::read(i.dir.path());
            assert!(!folders.complete, "{}", bad.display());
        }
    }
}
