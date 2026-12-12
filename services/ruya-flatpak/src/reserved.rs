//! The refs no remote may deploy over the image's installation (ADR-048 A15 amendment (l).6 and
//! (m), RUY-1668). Flatpak finds an extension of an image app in every installation by `Priority`,
//! and an instance records only its `ref=commit`, so a ref of the same name in `/var` could be
//! mounted into a first-party app. The image build writes [`RESERVED_REFS`]
//! (`image/flatpak/build-installation.sh`, from the installation it built); `ruya-store` reads it
//! once per transaction and refuses a deploy it covers. `ruya-platform` reads it at its start and
//! admits a manager app's instance only when [`extensions_admissible`] holds for the extensions
//! it loaded (amendment (m).5, RUY-1673).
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
/// amendment (m).5): the runtimes the image's installation has deployed, by id and commit
/// (`installation::deployed_runtimes`), and the reserved refs. Both live under `/usr`, which does
/// not change while the system runs (an OS update deploys at the next boot), so a service reads
/// them once, at its start.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImageExtensions {
    deployed: BTreeSet<(String, String)>,
    reserved: ReservedRefs,
}

impl ImageExtensions {
    /// The image's extensions from what a caller already has (`deployed` as `(id, commit)`).
    pub fn new(
        deployed: impl IntoIterator<Item = (String, String)>,
        reserved: ReservedRefs,
    ) -> ImageExtensions {
        ImageExtensions {
            deployed: deployed.into_iter().collect(),
            reserved,
        }
    }

    /// Reads the installation at `root` ([`crate::IMAGE_ROOT`] on the console) and the reserved
    /// refs at `reserved` ([`RESERVED_REFS`]). `Err`, naming what could not be read, when either
    /// cannot: the caller then admits no instance (fail closed).
    pub fn read(root: &Path, reserved: &Path) -> Result<ImageExtensions, String> {
        let deployed = crate::installation::deployed_runtimes(root)
            .map_err(|e| format!("{}: {e}", root.join("runtime").display()))?;
        Ok(ImageExtensions::new(
            deployed,
            ReservedRefs::read(reserved)?,
        ))
    }
}

/// Does every extension an instance loaded come from where an image app's may (ADR-048 A15
/// amendment (m).5, defence in depth)? `recorded` is the raw `[Instance] runtime-extensions` of
/// its `.flatpak-info` (`None`: absent): Flatpak's `<id>=<commit>` for each extension of the
/// runtime it mounted, joined by `;`, with `local` for the commit of an unmaintained one
/// (`flatpak-run.c` `add_extension_args`; the format is pinned with Flatpak, (l).5). An
/// allow-list that fails closed at every step: absent is refused (Flatpak always writes the key);
/// any backslash is refused (GKeyFile's escaping, as for `extra-args`); an empty value is no
/// extension and passes; otherwise every `;`-separated entry must be `<id>=<commit>` with an id
/// of the app-id grammar and a full checksum (`crate::valid_checksum`: `local`, an empty or an
/// abbreviated commit is refused), and must either be deployed in the image's installation at
/// exactly that commit (an equal commit is identical code, whichever installation it was loaded
/// from) or be a ref of a shared extension point (a `flathub` line, [`ReservedRefs::shared_point`],
/// which ruya-store deploys from Flathub only). Anything else, an empty entry included, refuses.
pub fn extensions_admissible(recorded: Option<&str>, image: &ImageExtensions) -> bool {
    let Some(text) = recorded else {
        return false;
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

    /// The image's installation as the sample: GL at commit `a` (and an older `b`), the Platform
    /// extension at `c`; the sample reserved refs.
    fn image() -> ImageExtensions {
        ImageExtensions::new(
            [(GL, 'a'), (GL, 'b'), (PLATFORM, 'c')].map(|(id, c)| (id.to_owned(), commit(c))),
            file(),
        )
    }

    fn admissible(recorded: &str) -> bool {
        extensions_admissible(Some(recorded), &image())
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
        // The /var copy that shadows the image's (the imageinst control case): same id, its own
        // commit.
        assert!(!admissible(&format!("{GL}={}", commit('9'))));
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
        assert!(!extensions_admissible(
            Some(&format!("org.ruyaos.Platform.Extra={}", commit('7'))),
            &ImageExtensions::new([], both)
        ));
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
        assert!(!extensions_admissible(None, &image()), "absent");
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

    #[test]
    fn nothing_is_admitted_from_an_empty_image() {
        let none = ImageExtensions::new([], ReservedRefs::default());
        assert!(!extensions_admissible(
            Some(&format!("{GL}={}", commit('a'))),
            &none
        ));
    }

    #[test]
    fn reading_the_image_fails_closed() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("flatpak");
        let refs = dir.path().join("reserved-refs");
        let deploy = root.join(format!("runtime/{GL}/x86_64/f44/{}", commit('a')));
        std::fs::create_dir_all(&deploy).unwrap();
        std::fs::write(deploy.join("deploy"), "x").unwrap();
        // No reserved refs yet.
        let err = ImageExtensions::read(&root, &refs).unwrap_err();
        assert!(err.contains("reserved-refs"), "{err}");
        std::fs::write(&refs, "name org.ruyaos.X\n\n").unwrap();
        assert!(ImageExtensions::read(&root, &refs)
            .unwrap_err()
            .contains("line 2"));
        std::fs::write(&refs, FILE).unwrap();
        let read = ImageExtensions::read(&root, &refs).expect("reads");
        assert!(extensions_admissible(
            Some(&format!("{GL}={}", commit('a'))),
            &read
        ));
        assert!(!extensions_admissible(
            Some(&format!("{GL}={}", commit('b'))),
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
