//! The refs no remote may deploy over the image's installation (ADR-048 A15 amendment (l).6 and
//! (m), RUY-1668). Flatpak finds an extension of an image app in every installation by `Priority`,
//! and an instance records only its `ref=commit`, so a ref of the same name in `/var` could be
//! mounted into a first-party app. The image build writes [`RESERVED_REFS`]
//! (`image/flatpak/build-installation.sh`, from the installation it built); `ruya-store` reads it
//! once per transaction and refuses a deploy it covers.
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

use std::fmt;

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

    /// Does the file keep `ref_id` (the id of a ref: `app/<id>/...`'s `<id>`) from being deployed
    /// from `remote`? `Image` for a `name` or `prefix` match from any remote, `SharedPoint` for a
    /// `flathub` match from a remote other than [`SHARED_POINT_REMOTE`]; `None` otherwise.
    pub fn covers(&self, ref_id: &str, remote: &str) -> Option<Reserved> {
        if self.names.iter().any(|n| n == ref_id)
            || self.prefixes.iter().any(|p| ref_id.starts_with(p.as_str()))
        {
            return Some(Reserved::Image);
        }
        if remote != SHARED_POINT_REMOTE
            && self.shared.iter().any(|p| ref_id.starts_with(p.as_str()))
        {
            return Some(Reserved::SharedPoint);
        }
        None
    }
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
