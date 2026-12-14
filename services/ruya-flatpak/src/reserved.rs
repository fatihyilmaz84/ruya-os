//! The refs no remote may deploy over the image's installation (ADR-048 A15 amendment (l).6 and
//! (m), RUY-1668). Flatpak finds an extension of an image app in every installation by `Priority`,
//! and an instance records only its `ref=commit`, so a ref of the same name in `/var` could be
//! mounted into a first-party app. The image build writes [`RESERVED_REFS`]
//! (`image/flatpak/build-installation.sh`, from the installation it built); `ruya-store` reads it
//! once per transaction and refuses a deploy it covers. `ruya-platform` reads it at its start and
//! admits a manager app's instance only when [`extensions_admissible`] holds for the extensions
//! it loaded, its runtime's (amendment (m).5, RUY-1673) and its own app's (ADR-053, RUY-1686).
//!
//! The file: sorted LF lines, one rule each, matched on a ref's id only (kind, arch and branch are
//! not compared):
//! - `name <id>`: the id itself, from every remote (an image ref, or an extension point the image
//!   owns: under `org.ruyaos.` or `org.fedoraproject.`);
//! - `prefix <id>.`: every id that starts with it, from every remote (what may be mounted at an
//!   owned extension point with `subdirectories`);
//! - `flathub <id>.`: every id that starts with it, from any remote but [`SHARED_POINT_REMOTE`]
//!   (a point the image shares with Flathub's runtimes, `security-baseline.json`
//!   `flatpak_shared_extension_points`: today `org.freedesktop.Platform.GL`, whose drivers come
//!   from their owner only).

use std::collections::BTreeSet;
use std::fmt;
use std::path::Path;

/// Where the image build writes the reserved refs (read-only on the console).
pub const RESERVED_REFS: &str = "/usr/share/ruyaos/flatpak/reserved-refs";

/// The one remote a shared extension point's refs may come from (`flathub` lines).
pub const SHARED_POINT_REMOTE: &str = "flathub";

/// Why a ref may not be deployed from a remote.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reserved {
    /// A `name` or `prefix` line: the image's own, from no remote.
    Image,
    /// A `flathub` line: a shared point's ref, from [`SHARED_POINT_REMOTE`] only.
    SharedPoint,
}

/// The parsed file. `Default` is the empty set (the mock backends: nothing reserved).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ReservedRefs {
    names: Vec<String>,
    prefixes: Vec<String>,
    shared: Vec<String>,
}

/// A line of the file that is not one of its three forms.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParseError {
    /// 1-based.
    pub line: usize,
    pub text: String,
}

impl fmt::Display for ParseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "line {}: '{}' is not 'name <id>', 'prefix <id>.' or 'flathub <id>.'",
            self.line, self.text
        )
    }
}

impl ReservedRefs {
    /// Reads the file's text. Every line must be one of the three forms with an id of the app-id
    /// grammar (`crate::valid_app_id`; a prefix without its final dot); a blank line, a comment or
    /// anything else is an error, so a damaged file refuses instead of reserving less. A file with
    /// no line is an error too: the build always writes the installation's refs.
    pub fn parse(text: &str) -> Result<ReservedRefs, ParseError> {
        let mut out = ReservedRefs::default();
        for (i, line) in text.split_terminator('\n').enumerate() {
            let bad = || ParseError {
                line: i + 1,
                text: line.to_owned(),
            };
            let (kind, id) = line.split_once(' ').ok_or_else(bad)?;
            let dotted = |id: &str| {
                id.strip_suffix('.')
                    .filter(|bare| crate::valid_app_id(bare))
                    .map(|_| id.to_owned())
            };
            match kind {
                "name" if crate::valid_app_id(id) => out.names.push(id.to_owned()),
                "prefix" => out.prefixes.push(dotted(id).ok_or_else(bad)?),
                "flathub" => out.shared.push(dotted(id).ok_or_else(bad)?),
                _ => return Err(bad()),
            }
        }
        if out == ReservedRefs::default() {
            return Err(ParseError {
                line: 0,
                text: "(no line)".to_owned(),
            });
        }
        Ok(out)
    }

    /// The file at `path` ([`RESERVED_REFS`] on the console), parsed; `Err` says why it cannot be
    /// used (unreadable, or a line [`ReservedRefs::parse`] refuses), naming the file.
    pub fn read(path: &Path) -> Result<ReservedRefs, String> {
        let text = std::fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))?;
        ReservedRefs::parse(&text).map_err(|e| format!("{}: {e}", path.display()))
    }

    /// Does a `name` or `prefix` line hold `ref_id`?
    fn image(&self, ref_id: &str) -> bool {
        self.names.iter().any(|n| n == ref_id)
            || self.prefixes.iter().any(|p| ref_id.starts_with(p.as_str()))
    }

    /// Is `ref_id` a ref of a shared extension point: held by a `flathub` line and by no `name`
    /// or `prefix` line? Such a ref is deployed from [`SHARED_POINT_REMOTE`] only.
    pub fn shared_point(&self, ref_id: &str) -> bool {
        !self.image(ref_id) && self.shared.iter().any(|p| ref_id.starts_with(p.as_str()))
    }

    /// Does the file keep `ref_id` (the id of a ref: `app/<id>/...`'s `<id>`) from being deployed
    /// from `remote`? `Image` for a `name` or `prefix` match from any remote, `SharedPoint` for a
    /// `flathub` match from a remote other than [`SHARED_POINT_REMOTE`]; `None` otherwise.
    pub fn covers(&self, ref_id: &str, remote: &str) -> Option<Reserved> {
        if self.image(ref_id) {
            return Some(Reserved::Image);
        }
        if remote != SHARED_POINT_REMOTE && self.shared_point(ref_id) {
            return Some(Reserved::SharedPoint);
        }
        None
    }
}

/// What the manager door's admission compares an instance's extensions with (ADR-048 A15
/// amendment (m).5, ADR-053): the runtimes the image's installation has deployed, by id and
/// commit (`installation::deployed_runtimes`; the extensions an app's own extension point mounts
/// are runtimes too), the image's apps whose metadata declares no extension point, and the
/// reserved refs. All live under `/usr`, which does not change while the system runs (an OS
/// update deploys at the next boot), so a service reads them once, at its start.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImageExtensions {
    deployed: BTreeSet<(String, String)>,
    apps_without_points: BTreeSet<String>,
    reserved: ReservedRefs,
}

impl ImageExtensions {
    /// The image's extensions from what a caller already has (`deployed` as `(id, commit)`;
    /// `apps_without_points`, the ids of the image's apps whose metadata declares no extension
    /// point: the only apps whose instance may lack `app-extensions`).
    pub fn new(
        deployed: impl IntoIterator<Item = (String, String)>,
        apps_without_points: impl IntoIterator<Item = String>,
        reserved: ReservedRefs,
    ) -> ImageExtensions {
        ImageExtensions {
            deployed: deployed.into_iter().collect(),
            apps_without_points: apps_without_points.into_iter().collect(),
            reserved,
        }
    }

    /// Reads the installation at `root` ([`crate::IMAGE_ROOT`] on the console): its runtimes'
    /// deployments and the `metadata` of each of its apps' deployments
    /// (`installation::deployed_apps`; an app is without points only when no deployment of it
    /// declares one, [`declares_extension_point`]), and the reserved refs at `reserved`
    /// ([`RESERVED_REFS`]). `Err`, naming what could not be read, when any of them cannot (a
    /// folder, a metadata file, a metadata text the keyfile reader refuses, the reserved refs):
    /// the caller then admits no instance (fail closed).
    pub fn read(root: &Path, reserved: &Path) -> Result<ImageExtensions, String> {
        let deployed = crate::installation::deployed_runtimes(root)
            .map_err(|e| format!("{}: {e}", root.join("runtime").display()))?;
        let apps = crate::installation::deployed_apps(root)
            .map_err(|e| format!("{}: {e}", root.join("app").display()))?;
        let (mut all, mut with_point) = (BTreeSet::new(), BTreeSet::new());
        for (id, folder) in apps {
            let path = folder.join("metadata");
            let text =
                std::fs::read_to_string(&path).map_err(|e| format!("{}: {e}", path.display()))?;
            if declares_extension_point(&text).map_err(|e| format!("{}: {e}", path.display()))? {
                with_point.insert(id.clone());
            }
            all.insert(id);
        }
        Ok(ImageExtensions::new(
            deployed,
            all.difference(&with_point).cloned().collect::<Vec<_>>(),
            ReservedRefs::read(reserved)?,
        ))
    }
}

/// Does a Flatpak `metadata` text declare an extension point: a group `[Extension <id>]` (with or
/// without `@<tag>`; what Flatpak reads as one is every group whose name starts with
/// `Extension `)? Read with GKeyFile's own rules (`ruya_keyfile::Keyfile::parse_lenient`); a text
/// it refuses is an `Err`, never a "no".
pub fn declares_extension_point(metadata: &str) -> Result<bool, ruya_keyfile::KeyfileError> {
    Ok(ruya_keyfile::Keyfile::parse_lenient(metadata)?
        .groups()
        .iter()
        .any(|group| group.name.starts_with("Extension ")))
}

/// Which `[Instance]` key of a `.flatpak-info` holds the extensions [`extensions_admissible`]
/// judges: the two differ only in what an absent key means.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ExtensionsKey<'a> {
    /// `runtime-extensions`, the extensions of the runtime the instance mounted (ADR-048 A15
    /// amendment (m).5). Flatpak always writes it: absent is refused.
    Runtime,
    /// `app-extensions` of an instance of the app with this id, the extensions its own extension
    /// points mounted (ADR-053; every image app declares `org.ruyaos.Platform` at `/app/ruyaos`).
    /// Absent is admitted only when the image's metadata of that app declares no extension point
    /// (an app the image does not have included: refused).
    App(&'a str),
}

impl ExtensionsKey<'_> {
    /// The key's name in `.flatpak-info` (what a refusal names).
    pub fn name(self) -> &'static str {
        match self {
            ExtensionsKey::Runtime => "runtime-extensions",
            ExtensionsKey::App(_) => "app-extensions",
        }
    }
}

/// Does every extension an instance loaded come from where an image app's may (ADR-048 A15
/// amendment (m).5 and ADR-053, defence in depth)? `recorded` is the raw value of `key` in the
/// `[Instance]` of its `.flatpak-info` (`None`: absent): Flatpak's `<id>=<commit>` for each
/// extension it mounted, joined by `;`, with `local` for the commit of an unmaintained one
/// (`flatpak-run.c` `add_extension_args`; the format is pinned with Flatpak, (l).5). An
/// allow-list that fails closed at every step: absent is refused, but for `app-extensions` of an
/// app the image has without an extension point ([`ExtensionsKey`]); any backslash is refused
/// (GKeyFile's escaping, as for `extra-args`); an empty value is no extension and passes;
/// otherwise every `;`-separated entry must be `<id>=<commit>` with an id of the app-id grammar
/// and a full checksum (`crate::valid_checksum`: `local`, an empty or an abbreviated commit is
/// refused), and must either be deployed in the image's installation at exactly that commit (an
/// equal commit is identical code, whichever installation it was loaded from) or be a ref of a
/// shared extension point (a `flathub` line, [`ReservedRefs::shared_point`], which ruya-store
/// deploys from Flathub only). Anything else, an empty entry included, refuses.
pub fn extensions_admissible(
    key: ExtensionsKey<'_>,
    recorded: Option<&str>,
    image: &ImageExtensions,
) -> bool {
    let Some(text) = recorded else {
        return match key {
            ExtensionsKey::Runtime => false,
            ExtensionsKey::App(app) => image.apps_without_points.contains(app),
        };
    };
    if text.contains('\\') {
        return false;
    }
    if text.is_empty() {
        return true;
    }
    text.split(';').all(|entry| {
        let Some((id, commit)) = entry.split_once('=') else {
            return false;
        };
        crate::valid_app_id(id)
            && crate::valid_checksum(commit)
            && (image.deployed.contains(&(id.to_owned(), commit.to_owned()))
                || image.reserved.shared_point(id))
    })
}

/// The id of a full ref (`<kind>/<id>/<arch>/<branch>`): its second part, `None` when the ref has
/// not that shape or the id is not of the app-id grammar.
pub fn ref_id(reference: &str) -> Option<&str> {
    let mut parts = reference.split('/');
    let (Some(kind), Some(id), Some(_arch), Some(_branch), None) = (
        parts.next(),
        parts.next(),
        parts.next(),
        parts.next(),
        parts.next(),
    ) else {
        return None;
    };
    (matches!(kind, "app" | "runtime") && crate::valid_app_id(id)).then_some(id)
}

#[cfg(test)]
mod tests {
    use super::*;

    const FILE: &str = "flathub org.freedesktop.Platform.GL.\n\
                        name org.fedoraproject.KDE6Platform\n\
                        name org.fedoraproject.Platform.GL\n\
                        name org.ruyaos.Platform\n\
                        name org.ruyaos.RomManager\n\
                        prefix org.fedoraproject.Platform.GL.\n\
                        prefix org.ruyaos.Platform.\n";

    fn file() -> ReservedRefs {
        ReservedRefs::parse(FILE).expect("the sample parses")
    }

    #[test]
    fn a_name_is_reserved_from_every_remote_and_only_itself() {
        let r = file();
        for remote in ["flathub", "fedora", "ruyaos-test"] {
            assert_eq!(
                r.covers("org.ruyaos.RomManager", remote),
                Some(Reserved::Image)
            );
            assert_eq!(
                r.covers("org.fedoraproject.KDE6Platform", remote),
                Some(Reserved::Image)
            );
        }
        // A name line is no prefix: a longer id, a shorter one and another case pass.
        for id in [
            "org.ruyaos.RomManagerX",
            "org.fedoraproject.KDE6Platform.Locale",
            "org.ruyaos.Rom",
            "org.ruyaos.rommanager",
        ] {
            assert_eq!(r.covers(id, "flathub"), None, "{id}");
        }
    }

    #[test]
    fn a_prefix_is_reserved_from_every_remote() {
        let r = file();
        for remote in ["flathub", "fedora"] {
            assert_eq!(
                r.covers("org.fedoraproject.Platform.GL.default", remote),
                Some(Reserved::Image)
            );
            assert_eq!(
                r.covers("org.ruyaos.Platform.Extra", remote),
                Some(Reserved::Image)
            );
        }
        // The point itself is reserved by its name line, and the prefix needs the dot.
        assert_eq!(
            r.covers("org.fedoraproject.Platform.GL", "flathub"),
            Some(Reserved::Image)
        );
        assert_eq!(r.covers("org.fedoraproject.Platform.GLX", "fedora"), None);
    }

    #[test]
    fn a_shared_point_comes_from_flathub_only() {
        let r = file();
        let nvidia = "org.freedesktop.Platform.GL.nvidia-x";
        assert_eq!(r.covers(nvidia, "flathub"), None);
        assert_eq!(
            r.covers("org.freedesktop.Platform.GL.default", "flathub"),
            None
        );
        for remote in ["fedora", "ruyaos-test", "Flathub", "flathub-beta", ""] {
            assert_eq!(
                r.covers(nvidia, remote),
                Some(Reserved::SharedPoint),
                "{remote}"
            );
        }
        // The prefix needs its dot: GL32 and the runtime itself are not the point's refs.
        assert_eq!(
            r.covers("org.freedesktop.Platform.GL32.default", "fedora"),
            None
        );
        assert_eq!(r.covers("org.freedesktop.Platform", "fedora"), None);
    }

    #[test]
    fn an_unrelated_ref_passes_and_the_empty_set_reserves_nothing() {
        let r = file();
        for id in [
            "org.example.Racer",
            "com.valvesoftware.Steam",
            "org.kde.Platform",
        ] {
            assert_eq!(r.covers(id, "fedora"), None, "{id}");
        }
        assert_eq!(
            ReservedRefs::default().covers("org.ruyaos.RomManager", "fedora"),
            None
        );
    }

    #[test]
    fn a_damaged_file_does_not_parse() {
        for (text, line) in [
            ("", 0),
            ("name org.ruyaos.X\n\n", 2),
            ("# comment\n", 1),
            ("name org.ruyaos.X\r\n", 1),
            ("name  org.ruyaos.X\n", 1),
            ("prefix org.ruyaos.X\n", 1),
            ("flathub org.freedesktop.Platform.GL\n", 1),
            ("name org.ruyaos.X.\n", 1),
            ("prefix org.ruyaos..\n", 1),
            ("names org.ruyaos.X\n", 1),
            ("name org.ruyaos\n", 1),
            ("name org.ruyaos.X extra\n", 1),
            ("name org.ruyaos.X\nprefix -org.x.Y.\n", 2),
        ] {
            assert_eq!(
                ReservedRefs::parse(text).map_err(|e| e.line),
                Err(line),
                "{text:?}"
            );
        }
    }

    // ---- extensions_admissible (ADR-048 A15 amendment (m).5, RUY-1673) ----

    /// A commit: 64 lower-case hex characters, `c` repeated.
    fn commit(c: char) -> String {
        c.to_string().repeat(64)
    }

    const GL: &str = "org.fedoraproject.Platform.GL.default";
    const PLATFORM: &str = "org.ruyaos.Platform";

    /// An image app that declares the Platform extension point (every first-party app does).
    const MANAGER: &str = "org.ruyaos.RomManager";
    /// An image app whose metadata declares no extension point.
    const PLAIN: &str = "org.ruyaos.samples.Plain";

    /// The image's installation as the sample: GL at commit `a` (and an older `b`), the Platform
    /// extension at `c`, [`PLAIN`] without an extension point; the sample reserved refs.
    fn image() -> ImageExtensions {
        ImageExtensions::new(
            [(GL, 'a'), (GL, 'b'), (PLATFORM, 'c')].map(|(id, c)| (id.to_owned(), commit(c))),
            [PLAIN.to_owned()],
            file(),
        )
    }

    /// The verdict on a recorded value as `runtime-extensions`, and the same verdict as
    /// `app-extensions` of an app with and of one without an extension point (one predicate for
    /// both keys, ADR-053): every row of the tables below is a row of both.
    fn admissible(recorded: &str) -> bool {
        let image = image();
        let runtime = extensions_admissible(ExtensionsKey::Runtime, Some(recorded), &image);
        for app in [MANAGER, PLAIN] {
            assert_eq!(
                extensions_admissible(ExtensionsKey::App(app), Some(recorded), &image),
                runtime,
                "app-extensions of {app}: {recorded:?}"
            );
        }
        runtime
    }

    #[test]
    fn an_image_extension_at_its_deployed_commit_is_admitted() {
        assert!(admissible(&format!("{GL}={}", commit('a'))));
        assert!(admissible(&format!(
            "{GL}={};{PLATFORM}={}",
            commit('a'),
            commit('c')
        )));
        assert!(
            admissible(&format!("{GL}={}", commit('b'))),
            "every deployed commit"
        );
        assert!(admissible(""), "no extension at all");
    }

    #[test]
    fn an_image_extension_at_another_commit_is_refused() {
        // The /var copy that shadows the image's (the imageinst control cases): same id, its own
        // commit; the runtime's GL driver and the apps' Platform extension (ADR-053).
        assert!(!admissible(&format!("{GL}={}", commit('9'))));
        assert!(!admissible(&format!("{PLATFORM}={}", commit('9'))));
        assert!(
            admissible(&format!("{PLATFORM}={}", commit('c'))),
            "the image's own"
        );
        // One shadowed entry among good ones refuses the whole list.
        assert!(!admissible(&format!(
            "{GL}={};{PLATFORM}={}",
            commit('a'),
            commit('9')
        )));
        // A commit of another of the image's runtimes is not this one's.
        assert!(!admissible(&format!("{PLATFORM}={}", commit('a'))));
    }

    #[test]
    fn an_extension_the_image_does_not_deploy_is_refused() {
        for id in [
            "org.example.Evil",
            "org.fedoraproject.Platform.GL.nvidia-x",
            "org.ruyaos.Platform.Extra",
            "org.freedesktop.Platform.GL32.default",
        ] {
            assert!(!admissible(&format!("{id}={}", commit('a'))), "{id}");
        }
    }

    #[test]
    fn a_shared_points_ref_is_admitted_at_any_commit() {
        for id in [
            "org.freedesktop.Platform.GL.default",
            "org.freedesktop.Platform.GL.nvidia-580-95-05",
        ] {
            assert!(admissible(&format!("{id}={}", commit('7'))), "{id}");
            assert!(
                admissible(&format!("{GL}={};{id}={}", commit('a'), commit('7'))),
                "{id} beside an image one"
            );
        }
        // A flathub line never opens what a name or prefix line holds.
        let both =
            ReservedRefs::parse("flathub org.ruyaos.Platform.\nprefix org.ruyaos.Platform.\n")
                .expect("parses");
        assert!(!both.shared_point("org.ruyaos.Platform.Extra"));
        let image = ImageExtensions::new([], [], both);
        for key in [ExtensionsKey::Runtime, ExtensionsKey::App(MANAGER)] {
            assert!(
                !extensions_admissible(
                    key,
                    Some(&format!("org.ruyaos.Platform.Extra={}", commit('7'))),
                    &image
                ),
                "{key:?}"
            );
        }
    }

    #[test]
    fn an_unmaintained_or_empty_commit_is_refused() {
        for id in [GL, "org.freedesktop.Platform.GL.default"] {
            for bad in [
                "local",
                "",
                "aaaaaaa",
                &commit('A'),
                &format!("{}a", commit('a')),
            ] {
                assert!(!admissible(&format!("{id}={bad}")), "{id}={bad}");
            }
        }
    }

    #[test]
    fn a_damaged_record_is_refused() {
        let good = format!("{GL}={}", commit('a'));
        assert!(
            !extensions_admissible(ExtensionsKey::Runtime, None, &image()),
            "absent"
        );
        for bad in [
            format!("{good};"),
            format!(";{good}"),
            format!("{good};;{PLATFORM}={}", commit('c')),
            ";".to_owned(),
            GL.to_owned(),
            format!("{GL} = {}", commit('a')),
            format!("{GL}={}\\;", commit('a')),
            format!("runtime/{GL}/x86_64/f44={}", commit('a')),
            format!("{GL}={}={}", commit('a'), commit('a')),
            format!("={}", commit('a')),
        ] {
            assert!(!admissible(&bad), "{bad:?}");
        }
    }

    /// ADR-053: an absent `app-extensions` is admitted only for an app the image has whose
    /// metadata declares no extension point; `runtime-extensions` absent never is.
    #[test]
    fn an_absent_app_extensions_passes_only_for_an_image_app_without_a_point() {
        let image = image();
        assert!(extensions_admissible(
            ExtensionsKey::App(PLAIN),
            None,
            &image
        ));
        for app in [MANAGER, "org.example.NotInTheImage", ""] {
            assert!(
                !extensions_admissible(ExtensionsKey::App(app), None, &image),
                "{app:?}"
            );
        }
        // Only the exact id: a longer or a shorter one is another app.
        for app in [&format!("{PLAIN}X")[..], "org.ruyaos.samples"] {
            assert!(
                !extensions_admissible(ExtensionsKey::App(app), None, &image),
                "{app:?}"
            );
        }
        assert!(!extensions_admissible(ExtensionsKey::Runtime, None, &image));
        assert_eq!(ExtensionsKey::Runtime.name(), "runtime-extensions");
        assert_eq!(ExtensionsKey::App(PLAIN).name(), "app-extensions");
    }

    #[test]
    fn nothing_is_admitted_from_an_empty_image() {
        let none = ImageExtensions::new([], [], ReservedRefs::default());
        for key in [ExtensionsKey::Runtime, ExtensionsKey::App(MANAGER)] {
            assert!(
                !extensions_admissible(key, Some(&format!("{GL}={}", commit('a'))), &none),
                "{key:?}"
            );
            assert!(!extensions_admissible(key, None, &none), "{key:?} absent");
        }
    }

    #[test]
    fn an_extension_point_is_a_group_named_extension() {
        for (text, want) in [
            (
                "[Application]\nname=a.b.C\n\n[Extension org.ruyaos.Platform]\ndirectory=ruyaos\n",
                true,
            ),
            (
                "[Application]\nname=a.b.C\n[Extension org.ruyaos.Platform@0]\ndirectory=ruyaos\n",
                true,
            ),
            ("  [Extension a.b.D]  \n", true),
            (
                "[Application]\nname=a.b.C\n[Context]\nshared=network;\n",
                false,
            ),
            (
                "[Application]\nname=a.b.C\n[Extensions]\n[ExtensionX a.b]\n",
                false,
            ),
            ("[Application]\nname=Extension a.b\n", false),
            ("", false),
        ] {
            assert_eq!(declares_extension_point(text), Ok(want), "{text:?}");
        }
        for bad in [
            "[Application\nname=a\n",
            "name=a\n",
            "[Application]\nnot a line\n",
        ] {
            assert!(declares_extension_point(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn reading_the_image_fails_closed() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("flatpak");
        let refs = dir.path().join("reserved-refs");
        let deploy = |kind: &str, id: &str, c: char| {
            let folder = root.join(format!("{kind}/{id}/x86_64/f44/{}", commit(c)));
            std::fs::create_dir_all(&folder).unwrap();
            std::fs::write(folder.join("deploy"), "x").unwrap();
            folder
        };
        deploy("runtime", GL, 'a');
        deploy("runtime", PLATFORM, 'c');
        // No app/ yet: refused, as no runtime/ is.
        let err = ImageExtensions::read(&root, &refs).unwrap_err();
        assert!(err.contains("app"), "{err}");
        let manager = deploy("app", MANAGER, 'd');
        let plain = deploy("app", PLAIN, 'e');
        std::fs::write(plain.join("metadata"), "[Application]\nname=x\n").unwrap();
        // The manager's metadata is missing: unreadable, refused.
        let err = ImageExtensions::read(&root, &refs).unwrap_err();
        assert!(err.contains("metadata"), "{err}");
        // A metadata the keyfile reader refuses is no "no extension point".
        std::fs::write(manager.join("metadata"), "[Application]\nnot a line\n").unwrap();
        let err = ImageExtensions::read(&root, &refs).unwrap_err();
        assert!(err.contains("metadata") && err.contains("line 2"), "{err}");
        std::fs::write(
            manager.join("metadata"),
            format!("[Application]\nname={MANAGER}\n\n[Extension {PLATFORM}]\ndirectory=ruyaos\n"),
        )
        .unwrap();
        // No reserved refs yet.
        let err = ImageExtensions::read(&root, &refs).unwrap_err();
        assert!(err.contains("reserved-refs"), "{err}");
        std::fs::write(&refs, "name org.ruyaos.X\n\n").unwrap();
        assert!(ImageExtensions::read(&root, &refs)
            .unwrap_err()
            .contains("line 2"));
        std::fs::write(&refs, FILE).unwrap();
        let read = ImageExtensions::read(&root, &refs).expect("reads");
        let runtime = ExtensionsKey::Runtime;
        assert!(extensions_admissible(
            runtime,
            Some(&format!("{GL}={}", commit('a'))),
            &read
        ));
        assert!(!extensions_admissible(
            runtime,
            Some(&format!("{GL}={}", commit('b'))),
            &read
        ));
        // The apps' Platform extension is a runtime of the installation; only the app without a
        // point may lack app-extensions.
        for app in [MANAGER, PLAIN] {
            let key = ExtensionsKey::App(app);
            assert!(extensions_admissible(
                key,
                Some(&format!("{PLATFORM}={}", commit('c'))),
                &read
            ));
            assert!(!extensions_admissible(
                key,
                Some(&format!("{PLATFORM}={}", commit('9'))),
                &read
            ));
        }
        assert!(!extensions_admissible(
            ExtensionsKey::App(MANAGER),
            None,
            &read
        ));
        assert!(extensions_admissible(
            ExtensionsKey::App(PLAIN),
            None,
            &read
        ));
        // A second deployment of the plain app that declares a point: no longer without one.
        let again = deploy("app", PLAIN, 'f');
        std::fs::write(again.join("metadata"), "[Extension a.b.C]\ndirectory=c\n").unwrap();
        let read = ImageExtensions::read(&root, &refs).expect("reads");
        assert!(!extensions_admissible(
            ExtensionsKey::App(PLAIN),
            None,
            &read
        ));
        // No installation.
        let err = ImageExtensions::read(&dir.path().join("none"), &refs).unwrap_err();
        assert!(err.contains("runtime"), "{err}");
    }

    #[test]
    fn the_id_of_a_ref() {
        assert_eq!(
            ref_id("runtime/org.freedesktop.Platform.GL.default/x86_64/1.4"),
            Some("org.freedesktop.Platform.GL.default")
        );
        assert_eq!(
            ref_id("app/org.example.Racer/x86_64/stable"),
            Some("org.example.Racer")
        );
        for bad in [
            "",
            "org.example.Racer",
            "app/org.example.Racer/x86_64",
            "app/org.example.Racer/x86_64/stable/x",
            "other/org.example.Racer/x86_64/stable",
            "app/Racer/x86_64/stable",
        ] {
            assert_eq!(ref_id(bad), None, "{bad:?}");
        }
    }
}
