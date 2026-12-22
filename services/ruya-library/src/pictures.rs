//! The Library's checked pictures (ADR-063 points 5 to 7): a cache of WebP files the shell reads,
//! and the one worker that fills it with the icons of the installed Flatpaks (RUY-458, found by
//! `icons.rs`). No picture is decoded here: a file's bytes go to the picture helper
//! (`ruya_artvet_wire::client`) and what comes back is stored. The raw file is never served.
//!
//! A pass of the worker ([`IconWorker::pass`]) runs after the items are served, on its own thread:
//! the helper may keep it waiting for 45 s a picture, and no answer of Library1 waits for it.

use std::collections::{HashMap, HashSet};
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use ruya_artvet_wire::client::NoPicture;
use ruya_flatpak::Installation;
use ruya_fs::{Dir, Kind};
use ruya_play_art::Role;

use crate::icons::{Candidate, IconFolders};

/// The cache folder (tmpfiles.d/ruyaos.conf, 2750 ruya-library:ruya-shell; the unit's
/// `ReadWritePaths=`). Everything in it can be made again.
pub const CACHE_DIR: &str = "/var/cache/ruyaos/library-art";
/// The mode of a picture: ruya-library writes, the group ruya-shell reads (the folder's setgid bit
/// gives the group).
pub const FILE_MODE: u32 = 0o640;
/// How long found pictures may wait for the rest of a pass before they are shown: one announcement
/// for a burst of quick ones, and none waits long behind a slow one.
const SHOW_EVERY: Duration = Duration::from_secs(1);

/// What the names of the installed Flatpaks' pictures begin with: a source removes its own files
/// only (ADR-063 point 6).
const FLATPAK: &str = "flatpak-";

/// The key of the picture `source` in `role`: the SHA-256 of the role, its rule's version and the
/// bytes, so the same picture is known again after a restart and a changed one, or a changed rule,
/// has another name.
fn key(role: Role, source: &[u8]) -> io::Result<String> {
    let head = format!("{} {}\n", role.name(), role.rule_version());
    ruya_play_format::sha256_of(&mut head.as_bytes().chain(source), u64::MAX)?
        .map(|(hex, _)| hex)
        .ok_or_else(|| io::ErrorKind::InvalidData.into())
}

/// Asks the helper for the WebP of a picture; `ruya_artvet_wire::client::vet`, a fake in tests.
pub type Vet = Box<dyn FnMut(Role, &[u8]) -> Result<Vec<u8>, NoPicture> + Send>;

/// An installed Flatpak whose icon is wanted.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct App {
    /// Its item (`flatpak:<id>`).
    pub item: String,
    pub id: String,
    /// The remote it was installed from.
    pub remote: String,
    pub installation: Installation,
}

/// The icon of each item that has one: the item's id to the file's path.
pub type Icons = HashMap<String, String>;

/// What is known of an app's icon.
enum Found {
    /// The file's name in the cache.
    Picture(String),
    /// None of its candidates is a picture, as far as is known.
    Nothing,
    /// The helper has to be asked, and was not to be.
    Ask,
}

/// The worker that finds the installed Flatpaks' icons.
pub struct IconWorker {
    cache: PathBuf,
    system: PathBuf,
    image: PathBuf,
    vet: Vet,
    show_every: Duration,
    /// The keys of the pictures the helper refused: not asked for again before a restart.
    refused: HashSet<String>,
    /// What was shown last.
    shown: Icons,
}

impl IconWorker {
    /// The apps' files are read below `system` (the system installation) and `image` (the image's
    /// own); the pictures `vet` gives are kept in the folder `cache`.
    pub fn new(cache: &Path, system: &Path, image: &Path, vet: Vet) -> IconWorker {
        IconWorker {
            cache: cache.to_owned(),
            system: system.to_owned(),
            image: image.to_owned(),
            vet,
            show_every: SHOW_EVERY,
            refused: HashSet::new(),
            shown: Icons::new(),
        }
    }

    /// Finds the icons of `apps`, the installed ones, and hands them to `show` whenever they
    /// changed: first the ones the cache has, then the ones the helper makes. After an
    /// unreachable helper, or a picture that cannot be stored, it is asked for nothing more in this
    /// pass; the apps left have no icon until the next one. When `complete` (every installation
    /// was listed) and every icon folder was listed too, the pictures no app has are deleted, after
    /// `show`; otherwise nothing is, and an app keeps the icon it has.
    pub fn pass(&mut self, apps: &[App], complete: bool, show: &mut dyn FnMut(&Icons)) {
        let dir = match Dir::open(&self.cache) {
            Ok(dir) => dir,
            Err(err) => {
                return eprintln!(
                    "ruya-library: no icons, {} does not open: {err}",
                    self.cache.display()
                )
            }
        };
        let system = IconFolders::read(&self.system);
        let image = IconFolders::read(&self.image);
        let complete = complete && system.complete && image.complete;
        let candidates = |app: &App| {
            let folders = match app.installation {
                Installation::System => &system,
                Installation::Image => &image,
            };
            folders.candidates(&app.id, &app.remote)
        };

        let mut icons = self.shown.clone();
        if complete {
            let held: HashSet<&str> = apps.iter().map(|a| a.item.as_str()).collect();
            icons.retain(|item, _| held.contains(item.as_str()));
        }
        let mut seen = HashSet::new();
        // An app whose picture is still to be made keeps the one it has.
        let mut to_ask = Vec::new();
        for app in apps {
            match self.find(&dir, app, &candidates(app), &mut seen, None) {
                Found::Ask => to_ask.push(app),
                known => self.set(&mut icons, app, known, complete),
            }
        }
        self.show(&icons, show);

        let mut since = Instant::now();
        let mut asking = true;
        for app in to_ask {
            let found = if asking {
                self.find(&dir, app, &candidates(app), &mut seen, Some(&mut asking))
            } else {
                Found::Nothing
            };
            self.set(&mut icons, app, found, complete);
            if since.elapsed() >= self.show_every {
                self.show(&icons, show);
                since = Instant::now();
            }
        }
        self.show(&icons, show);

        if complete {
            self.refused.retain(|key| seen.contains(key));
            if let Err(err) = self.sweep(&dir) {
                eprintln!("ruya-library: old icons not removed: {err}");
            }
        }
    }

    /// The first of `candidates` that is a picture. With `ask` the helper is asked for one that is
    /// not known, and `ask` becomes false when it cannot be reached or its answer cannot be stored.
    /// The keys looked at go to `seen`.
    fn find(
        &mut self,
        dir: &Dir,
        app: &App,
        candidates: &[Candidate],
        seen: &mut HashSet<String>,
        mut ask: Option<&mut bool>,
    ) -> Found {
        let role = Role::FlatpakIcon;
        for candidate in candidates {
            // The bytes hashed are the bytes sent.
            let Some(source) = candidate.read() else {
                continue;
            };
            let Ok(key) = key(role, &source) else {
                continue;
            };
            seen.insert(key.clone());
            if self.refused.contains(&key) {
                continue;
            }
            let name = format!("{FLATPAK}{key}.webp");
            if matches!(dir.kind(Path::new(&name)), Ok(Some(Kind::File))) {
                return Found::Picture(name);
            }
            let Some(asking) = ask.as_deref_mut() else {
                return Found::Ask;
            };
            match (self.vet)(role, &source) {
                Ok(webp) => match dir.write_with_mode(Path::new(&name), &webp, FILE_MODE) {
                    Ok(()) => return Found::Picture(name),
                    Err(err) => {
                        eprintln!(
                            "ruya-library: no new icons until the next refresh, the one of {} is not stored: {err}",
                            app.id
                        );
                        *asking = false;
                        return Found::Nothing;
                    }
                },
                Err(why @ NoPicture::Refused(_)) => {
                    eprintln!(
                        "ruya-library: an icon of {} of {} px: {why}",
                        app.id, candidate.side
                    );
                    self.refused.insert(key);
                }
                Err(why @ NoPicture::Unreachable(_)) => {
                    eprintln!(
                        "ruya-library: no new icons until the next refresh, from {} on: {why}",
                        app.id
                    );
                    *asking = false;
                    return Found::Nothing;
                }
            }
        }
        Found::Nothing
    }

    /// `app`'s icon in `icons` as `found` says; that it has none only when the read was `complete`.
    fn set(&self, icons: &mut Icons, app: &App, found: Found, complete: bool) {
        match found {
            Found::Picture(name) => {
                let path = self.cache.join(name).to_string_lossy().into_owned();
                icons.insert(app.item.clone(), path);
            }
            Found::Nothing | Found::Ask if complete => {
                icons.remove(&app.item);
            }
            Found::Nothing | Found::Ask => {}
        }
    }

    /// Shows `icons` unless they are what is shown.
    fn show(&mut self, icons: &Icons, show: &mut dyn FnMut(&Icons)) {
        if *icons != self.shown {
            self.shown.clone_from(icons);
            show(icons);
        }
    }

    /// Deletes this source's files that no shown icon names, a half-written one too.
    fn sweep(&self, dir: &Dir) -> io::Result<()> {
        let kept: HashSet<&std::ffi::OsStr> = self
            .shown
            .values()
            .filter_map(|path| Path::new(path).file_name())
            .collect();
        for (name, _) in dir.entries(Path::new(""))? {
            let own = name.to_str().is_some_and(|n| n.starts_with(FLATPAK));
            if own && !kept.contains(name.as_os_str()) {
                dir.remove(Path::new(&name), 0)?;
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_artvet_wire::client::Why;
    use std::sync::{Arc, Mutex};

    /// What the fake helper is asked for: the sources, in order.
    type Asked = Arc<Mutex<Vec<Vec<u8>>>>;

    struct Console {
        dir: tempfile::TempDir,
        asked: Asked,
        worker: IconWorker,
        /// What was shown, one entry a time, each with the cache's files at that moment.
        shown: Vec<(Icons, Vec<String>)>,
    }

    /// Makes a "WebP" of a source; `bad...` is refused, `down...` finds no helper.
    fn fake(asked: &Asked) -> Vet {
        let asked = asked.clone();
        Box::new(move |role, source| {
            assert_eq!(role, Role::FlatpakIcon);
            asked.lock().unwrap().push(source.to_vec());
            if source.starts_with(b"bad") {
                return Err(NoPicture::Refused(Why::TooLong));
            }
            if source.starts_with(b"down") {
                return Err(NoPicture::Unreachable(Why::TooLong));
            }
            Ok([b"webp of ", source].concat())
        })
    }

    fn app(id: &str) -> App {
        App {
            item: format!("flatpak:{id}"),
            id: id.into(),
            remote: "flathub".into(),
            installation: Installation::System,
        }
    }

    const A: &str = "org.example.A";
    const B: &str = "org.example.B";
    const C: &str = "org.example.C";

    impl Console {
        fn new() -> Console {
            let dir = tempfile::tempdir().unwrap();
            std::fs::create_dir(dir.path().join("cache")).unwrap();
            let asked = Asked::default();
            let worker = Console::start(dir.path(), &asked);
            Console {
                dir,
                asked,
                worker,
                shown: Vec::new(),
            }
        }

        fn start(dir: &Path, asked: &Asked) -> IconWorker {
            let [cache, system, image] = ["cache", "system", "image"].map(|n| dir.join(n));
            IconWorker::new(&cache, &system, &image, fake(asked))
        }

        /// The remote's icon of `id` of `side` px, in the installation `root`.
        fn icon(&self, root: &str, id: &str, side: u32, bytes: &[u8]) {
            let folder = format!("{root}/appstream/flathub/x86_64/active/icons/{side}x{side}");
            let folder = self.dir.path().join(folder);
            std::fs::create_dir_all(&folder).unwrap();
            std::fs::write(folder.join(format!("{id}.png")), bytes).unwrap();
        }

        fn files(dir: &Path) -> Vec<String> {
            let mut names: Vec<String> = std::fs::read_dir(dir.join("cache"))
                .unwrap()
                .map(|e| e.unwrap().file_name().into_string().unwrap())
                .collect();
            names.sort();
            names
        }

        fn pass(&mut self, apps: &[App], complete: bool) {
            let (dir, shown) = (self.dir.path().to_owned(), &mut self.shown);
            self.worker.pass(apps, complete, &mut |icons| {
                shown.push((icons.clone(), Console::files(&dir)));
            });
        }

        /// What the helper was asked for since the last time.
        fn asked(&self) -> Vec<String> {
            std::mem::take(&mut *self.asked.lock().unwrap())
                .into_iter()
                .map(|s| String::from_utf8(s).unwrap())
                .collect()
        }

        /// The bytes of the icon shown last for `id`.
        fn icon_of(&self, id: &str) -> Option<String> {
            let path = self.shown.last()?.0.get(&format!("flatpak:{id}"))?;
            Some(std::fs::read_to_string(path).unwrap())
        }
    }

    #[test]
    fn an_icon_is_vetted_once_and_known_after_a_restart() {
        let mut c = Console::new();
        c.icon("system", A, 128, b"a");
        c.pass(&[app(A), app(B)], true);
        assert_eq!(c.icon_of(A).as_deref(), Some("webp of a"));
        assert_eq!(c.icon_of(B), None);
        assert_eq!(c.asked(), ["a"]);
        let shown = c.shown.len();
        c.pass(&[app(A), app(B)], true);
        assert_eq!(c.asked(), [""; 0]);
        assert_eq!(c.shown.len(), shown, "nothing changed, nothing is shown");

        c.worker = Console::start(c.dir.path(), &c.asked);
        c.pass(&[app(A), app(B)], true);
        assert_eq!(c.asked(), [""; 0], "a restart starts no helper");
        assert_eq!(c.icon_of(A).as_deref(), Some("webp of a"));
        assert_eq!(c.shown.len(), shown + 1);
    }

    #[test]
    fn the_name_is_of_the_role_the_rules_version_and_the_bytes() {
        let name = key(Role::FlatpakIcon, b"a").unwrap();
        let by_hand = ruya_play_format::sha256_of(&mut &b"flatpak-icon 1\na"[..], 100);
        assert_eq!(name, by_hand.unwrap().unwrap().0);
        assert_ne!(name, key(Role::FlatpakIcon, b"b").unwrap());
        let mut c = Console::new();
        c.icon("system", A, 128, b"a");
        c.pass(&[app(A)], true);
        assert_eq!(
            Console::files(c.dir.path()),
            [format!("flatpak-{name}.webp")]
        );
    }

    #[test]
    fn an_update_is_shown_at_a_new_path_before_the_old_file_goes() {
        let mut c = Console::new();
        c.icon("system", A, 128, b"a1");
        c.pass(&[app(A)], true);
        let old = Console::files(c.dir.path());
        c.icon("system", A, 128, b"a2");
        c.pass(&[app(A)], true);
        assert_eq!(c.icon_of(A).as_deref(), Some("webp of a2"));
        let (_, files) = c.shown.last().unwrap();
        assert!(
            files.contains(&old[0]),
            "still there when the new one was shown"
        );
        assert_eq!(files.len(), 2);
        assert_eq!(Console::files(c.dir.path()).len(), 1);
        assert_eq!(
            c.shown.len(),
            2,
            "the old one was shown until the new one was"
        );
    }

    #[test]
    fn an_uninstalled_apps_file_goes_and_a_failed_list_deletes_nothing() {
        let mut c = Console::new();
        c.icon("system", A, 128, b"a");
        c.icon("system", B, 128, b"b");
        c.pass(&[app(A), app(B)], true);
        // Another source's file, and what a write that was cut off left.
        let cache = c.dir.path().join("cache");
        std::fs::write(cache.join("steam-1.webp"), b"s").unwrap();
        std::fs::write(cache.join("flatpak-1.webp.tmp"), b"half").unwrap();
        c.pass(&[], false);
        assert_eq!(Console::files(c.dir.path()).len(), 4);
        assert_eq!(c.shown.len(), 1, "their icons are kept for the next list");
        c.pass(&[app(A)], true);
        let files = Console::files(c.dir.path());
        assert_eq!(files.len(), 2, "{files:?}");
        assert!(files.contains(&"steam-1.webp".to_owned()));
        assert_eq!(c.icon_of(A).as_deref(), Some("webp of a"));
        assert_eq!(c.icon_of(B), None);
    }

    #[test]
    fn a_refused_picture_gives_way_to_the_next_and_is_asked_for_once() {
        let mut c = Console::new();
        c.icon("system", A, 256, b"bad 256");
        c.icon("system", A, 128, b"small");
        c.icon("system", B, 128, b"bad b");
        c.pass(&[app(A), app(B)], true);
        assert_eq!(c.asked(), ["bad 256", "small", "bad b"]);
        assert_eq!(c.icon_of(A).as_deref(), Some("webp of small"));
        assert_eq!(c.icon_of(B), None);
        c.pass(&[app(A), app(B)], true);
        assert_eq!(c.asked(), [""; 0]);
        c.icon("system", B, 128, b"good b");
        c.pass(&[app(A), app(B)], true);
        assert_eq!(c.asked(), ["good b"], "its bytes changed");
        assert_eq!(c.icon_of(B).as_deref(), Some("webp of good b"));

        c.icon("system", B, 128, b"bad b");
        c.worker = Console::start(c.dir.path(), &c.asked);
        c.pass(&[app(B)], true);
        assert_eq!(c.asked(), ["bad b"], "a restart asks again");
    }

    #[test]
    fn an_unreachable_helper_is_asked_once_a_pass_and_again_at_the_next() {
        let mut c = Console::new();
        c.icon("system", C, 128, b"c");
        c.pass(&[app(C)], true);
        c.asked();
        c.icon("system", A, 128, b"down");
        c.icon("system", B, 128, b"b");
        let all = [app(A), app(B), app(C)];
        c.pass(&all, true);
        assert_eq!(c.asked(), ["down"]);
        assert_eq!(c.icon_of(B), None);
        assert_eq!(c.icon_of(C).as_deref(), Some("webp of c"), "a known one");
        c.pass(&all, true);
        assert_eq!(c.asked(), ["down"], "it was not refused");
        c.icon("system", A, 128, b"a");
        c.pass(&all, true);
        assert_eq!(c.asked(), ["a", "b"]);
        assert_eq!(c.icon_of(B).as_deref(), Some("webp of b"));
    }

    /// RUY-2119: a cache that takes no file starts one helper a pass, not one an app.
    #[test]
    fn a_picture_that_cannot_be_stored_ends_the_asking_until_the_next_pass() {
        let mut c = Console::new();
        c.icon("system", A, 128, b"a");
        c.icon("system", B, 128, b"b");
        let name = format!("{FLATPAK}{}.webp", key(Role::FlatpakIcon, b"a").unwrap());
        let taken = c.dir.path().join("cache");
        let taken = taken.join(ruya_fs::temp_name(name.as_ref()));
        std::fs::create_dir(&taken).unwrap();
        c.pass(&[app(A), app(B)], false);
        c.pass(&[app(A), app(B)], false);
        assert_eq!(c.asked(), ["a", "a"], "once a pass");
        assert!(c.shown.is_empty());
        std::fs::remove_dir(&taken).unwrap();
        c.pass(&[app(A), app(B)], true);
        assert_eq!(c.asked(), ["a", "b"]);
        assert_eq!(c.icon_of(B).as_deref(), Some("webp of b"));
    }

    /// RUY-2119 (ADR-063 point 6): icon folders that cannot be listed do not say that an app has no
    /// icon, however complete the list of apps is.
    #[test]
    fn an_icon_and_its_file_stay_while_its_folders_cannot_be_listed() {
        let mut c = Console::new();
        c.icon("system", A, 128, b"a");
        c.pass(&[app(A)], true);
        let files = Console::files(c.dir.path());
        let system = std::mem::replace(&mut c.worker.system, "a\0b".into());
        c.pass(&[app(A)], true);
        c.pass(&[], true);
        assert_eq!(c.shown.len(), 1, "nothing changed");
        assert_eq!(Console::files(c.dir.path()), files);
        c.worker.system = system;
        c.pass(&[], true);
        assert_eq!(c.shown.last().unwrap().0.len(), 0);
        assert_eq!(Console::files(c.dir.path()), [""; 0]);
    }

    #[test]
    fn known_icons_are_shown_before_the_helper_is_asked_and_new_ones_as_they_come() {
        let mut c = Console::new();
        c.icon("system", C, 128, b"c");
        c.pass(&[app(C)], true);
        c.worker = Console::start(c.dir.path(), &c.asked);
        c.worker.show_every = Duration::ZERO;
        c.shown.clear();
        c.icon("system", A, 128, b"a");
        c.icon("system", B, 128, b"b");
        c.pass(&[app(A), app(B), app(C)], true);
        let sizes: Vec<usize> = c.shown.iter().map(|(icons, _)| icons.len()).collect();
        assert_eq!(sizes, [1, 2, 3]);
        assert!(c.shown[0].0.contains_key(&format!("flatpak:{C}")));
    }

    #[test]
    fn an_app_of_the_image_has_the_images_icon() {
        let mut c = Console::new();
        c.icon("system", A, 128, b"of the system");
        c.icon("image", A, 128, b"of the image");
        let mut own = app(A);
        own.installation = Installation::Image;
        c.pass(&[own], true);
        assert_eq!(c.icon_of(A).as_deref(), Some("webp of of the image"));
    }

    #[test]
    fn without_the_cache_folder_no_helper_is_asked() {
        let mut c = Console::new();
        c.icon("system", A, 128, b"a");
        std::fs::remove_dir(c.dir.path().join("cache")).unwrap();
        c.pass(&[app(A)], true);
        assert!(c.shown.is_empty());
        assert_eq!(c.asked(), [""; 0]);
    }

    #[cfg(unix)]
    #[test]
    fn a_picture_is_0640() {
        use std::os::unix::fs::PermissionsExt;
        let mut c = Console::new();
        c.icon("system", A, 128, b"a");
        c.pass(&[app(A)], true);
        let path = &c.shown[0].0[&format!("flatpak:{A}")];
        let mode = std::fs::metadata(path).unwrap().permissions().mode();
        assert_eq!(mode & 0o7777, FILE_MODE);
    }
}
