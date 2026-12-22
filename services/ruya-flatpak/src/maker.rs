//! Who made an installed app, and whether a stored choice is still for it (ADR-064): the one rule
//! behind the permissions of `ruya-platform` and the Play with choices of `ruya-library`. An app id
//! does not say who made the app, so a choice holds the [`Build`] it was made for. Pure: the readers
//! of the installation are `ruya-library`'s (`installed.rs`).

use std::collections::BTreeMap;
use std::io::{self, BufRead, Read};

use crate::{valid_checksum, Installation, PLAY_REMOTE};

/// The deployed Flatpak commit of an app and who made it ([`maker`]; `None`: nobody can say).
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Build {
    pub commit: String,
    pub maker: Option<String>,
}

/// What a choice that was made for one build is for the app that is installed now
/// ([`Build::carried_to`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Carried {
    /// It counts. The build it belongs to from now on, which is what its owner stores: the new
    /// commit when the same maker brought it, the maker when it was not known yet.
    To(Build),
    /// Nobody can tell now: it does not count, and it stays as it is.
    Waits,
    /// It was for another app: the player is asked, and a complete list deletes it.
    Not,
}

impl Build {
    /// Does a choice that was made for this build count for `app`, the build installed now
    /// (ADR-064 points 1 and 6)? `None`: the app is installed and its build cannot be told now
    /// (`InstalledApps` has no commit for it). An app with the stored commit is the app the player
    /// chose, whatever maker is read for it now: the choice counts and keeps the maker it has.
    pub fn carried_to(&self, app: Option<&Build>) -> Carried {
        let Some(app) = app else {
            return Carried::Waits;
        };
        let same_commit = self.commit == app.commit;
        let same_maker = self.maker.is_some() && self.maker == app.maker;
        if !same_commit && !same_maker {
            return Carried::Not;
        }
        Carried::To(Build {
            commit: app.commit.clone(),
            maker: self.maker.clone().or_else(|| app.maker.clone()),
        })
    }
}

/// The commit of the app `app_id` in the path of its deployed files, as Flatpak writes it into an
/// instance's `.flatpak-info`: `<installation>/app/<id>/<arch>/<branch>/<commit>/files`. `None` for
/// every other path: a folder of the app's own (the portal's `app-fd`), another app's files, an
/// installation RuyaOS does not run apps from.
pub fn deployed_commit<'a>(app_id: &str, path: &'a str) -> Option<&'a str> {
    let below = [Installation::System, Installation::Image]
        .iter()
        .find_map(|i| path.strip_prefix(i.root().to_str()?)?.strip_prefix("/app/"))?;
    let mut parts = below.split('/');
    let mut next = || parts.next().filter(|p| !matches!(*p, "" | "." | ".."));
    let (id, _arch, _branch, commit, files) = (next()?, next()?, next()?, next()?, next()?);
    (id == app_id && valid_checksum(commit) && files == "files" && parts.next().is_none())
        .then_some(commit)
}

/// The hex digits of a claim: 128 random bits.
pub const CLAIM_CHARS: usize = 32;

/// The claim of a `.play` id's key record as `ruya-play` writes it into the app's `trust.json`:
/// exactly [`CLAIM_CHARS`] lower-case hex digits.
pub fn valid_claim(claim: &str) -> bool {
    claim.len() == CLAIM_CHARS
        && claim
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Who made the app deployed in `installation` from the remote `origin`: the one place that
/// decides it (ADR-064 point 2).
/// - `image` for an app of the image's own installation,
/// - `play:<claim>` for a signed `.play`. `claim` reads the app's `trust.json`; it is asked only for
///   an app from [`PLAY_REMOTE`], so the file means nothing in an app of another remote,
/// - `remote:<name>` for a remote that Flatpak enumerates,
/// - `None` for everything else. The hidden remote Flatpak makes for a `.flatpak` bundle is named
///   after the app, so its name says nothing about who made it.
pub fn maker(
    installation: Installation,
    origin: &str,
    remotes: &Remotes,
    claim: impl FnOnce() -> Option<String>,
) -> Option<String> {
    if installation == Installation::Image {
        return Some("image".to_owned());
    }
    if origin == PLAY_REMOTE {
        return claim()
            .filter(|c| valid_claim(c))
            .map(|c| format!("play:{c}"));
    }
    remotes
        .enumerates(origin)
        .then(|| format!("remote:{origin}"))
}

/// The most bytes of a `repo/config`. Far above any real one: Flatpak copies each remote's
/// description into it, and those are the remote's operator's to write.
const MAX_CONFIG_BYTES: u64 = 16 * 1024 * 1024;
/// The bytes of a line that are looked at: a header or the one key read here fits many times. The
/// rest of a longer line (a description) is skipped.
const LINE_HEAD: u64 = 4096;

/// The remotes of an installation, each with whether Flatpak enumerates it (`flatpak remote-ls`,
/// the Store).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Remotes(BTreeMap<String, bool>);

impl Remotes {
    /// The remotes of an installation's `repo/config`: every `[remote "<name>"]`, enumerated when
    /// its `xa.noenumerate` is absent or false. Any other value of the key hides the remote, which
    /// is the safe reading: its apps have no maker. Only the group headers and that key are read
    /// (GKeyFile's rules: a repeated group goes on, the last value of a key wins). An error for a
    /// line that is no group, `key=value` or comment, and past [`MAX_CONFIG_BYTES`].
    pub fn read(config: impl BufRead) -> io::Result<Remotes> {
        let mut config = config.take(MAX_CONFIG_BYTES + 1);
        let mut remotes = BTreeMap::new();
        // The remote whose keys follow; `None` in another group.
        let mut current: Option<String> = None;
        let mut head = Vec::new();
        for number in 1.. {
            head.clear();
            if config
                .by_ref()
                .take(LINE_HEAD)
                .read_until(b'\n', &mut head)?
                == 0
            {
                break;
            }
            if head.last() != Some(&b'\n') {
                config.skip_until(b'\n')?;
            }
            let bad = || io::Error::other(format!("line {number} is not a key file's"));
            let line = String::from_utf8_lossy(&head);
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            if let Some(header) = line.strip_prefix('[') {
                let group = header.strip_suffix(']').ok_or_else(bad)?;
                current = group
                    .strip_prefix("remote \"")
                    .and_then(|name| name.strip_suffix('"'))
                    .map(str::to_owned);
                if let Some(name) = &current {
                    remotes.entry(name.clone()).or_insert(true);
                }
                continue;
            }
            let (key, value) = line.split_once('=').ok_or_else(bad)?;
            if let Some(name) = current.as_ref().filter(|_| key.trim() == "xa.noenumerate") {
                remotes.insert(name.clone(), matches!(value.trim(), "false" | "0"));
            }
        }
        if config.limit() == 0 {
            return Err(io::Error::other(format!("over {MAX_CONFIG_BYTES} bytes")));
        }
        Ok(Remotes(remotes))
    }

    fn enumerates(&self, remote: &str) -> bool {
        self.0.get(remote).copied().unwrap_or(false)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn build(commit: &str, maker: Option<&str>) -> Build {
        Build {
            commit: commit.to_owned(),
            maker: maker.map(str::to_owned),
        }
    }

    #[test]
    fn the_commit_is_read_from_the_path_of_a_deployment_only() {
        const ID: &str = "org.example.Racer";
        let c = "0123456789abcdef".repeat(4);
        for root in ["/var/lib/flatpak", "/usr/lib/ruyaos/flatpak"] {
            let path = format!("{root}/app/{ID}/x86_64/stable/{c}/files");
            assert_eq!(deployed_commit(ID, &path), Some(c.as_str()), "{path}");
        }
        for path in [
            String::new(),
            format!("/var/home/ruya-p1/.var/app/{ID}/cache/x86_64/stable/{c}/files"),
            format!(
                "/var/home/ruya-p1/.var/app/{ID}/var/lib/flatpak/app/{ID}/x86_64/stable/{c}/files"
            ),
            format!("/var/home/ruya-p1/.local/share/flatpak/app/{ID}/x86_64/stable/{c}/files"),
            format!("/var/lib/flatpak/app/org.example.Chess/x86_64/stable/{c}/files"),
            format!("/var/lib/flatpak/runtime/{ID}/x86_64/stable/{c}/files"),
            format!("/var/lib/flatpak/app/{ID}/../{ID}/{c}/files"),
            format!("/var/lib/flatpak/app/{ID}/x86_64//{c}/files"),
            format!("/var/lib/flatpak/app/{ID}/x86_64/stable/{c}"),
            format!("/var/lib/flatpak/app/{ID}/x86_64/stable/{c}/files/bin"),
            format!("/var/lib/flatpak/app/{ID}/x86_64/stable/active/files"),
            format!("/var/lib/flatpak/app/{ID}/x86_64/stable/{}/files", &c[..63]),
        ] {
            assert_eq!(deployed_commit(ID, &path), None, "{path}");
        }
    }

    /// (stored commit, stored maker) x (the app's commit, its maker): ADR-064 points 1 and 6.
    #[test]
    fn a_choice_counts_for_its_commit_or_its_maker_and_for_nothing_else() {
        let (a, b) = (Some("remote:a"), Some("remote:b"));
        type Row<'a> = (
            (&'a str, Option<&'a str>),
            (&'a str, Option<&'a str>),
            Option<(&'a str, Option<&'a str>)>,
            &'a str,
        );
        let count = |to: Option<(&str, Option<&str>)>| match to {
            Some((c, m)) => Carried::To(build(c, m)),
            None => Carried::Not,
        };
        let rows: [Row; 10] = [
            (("1", a), ("1", a), Some(("1", a)), "nothing changed"),
            (("1", None), ("1", None), Some(("1", None)), "nor here"),
            (("1", None), ("1", a), Some(("1", a)), "the maker is learnt"),
            (("1", a), ("1", None), Some(("1", a)), "and not unlearnt"),
            (
                ("1", a),
                ("1", b),
                Some(("1", a)),
                "the same build from another maker: it counts and stays as it is",
            ),
            (("1", a), ("2", a), Some(("2", a)), "the maker's update"),
            (("1", a), ("2", b), None, "another maker's build"),
            (("1", a), ("2", None), None, "a build of nobody"),
            (("1", None), ("2", a), None, "unsigned, then signed"),
            (("1", None), ("2", None), None, "two unsigned builds"),
        ];
        for ((commit, maker), (app_commit, app_maker), want, what) in rows {
            assert_eq!(
                build(commit, maker).carried_to(Some(&build(app_commit, app_maker))),
                count(want),
                "{what}"
            );
            let waits = build(commit, maker).carried_to(None);
            assert_eq!(waits, Carried::Waits, "a half-changed app, {what}");
        }
    }

    const CLAIM: &str = "0123456789abcdef0123456789abcdef";
    const CONFIG: &str = "[core]\nrepo_version=1\nmode=bare-user-only\n\n\
        [remote \"flathub\"]\nurl=https://example.org/repo/\nxa.title=Flathub\n\n\
        [remote \"shown\"]\nurl=https://example.org/b/\nxa.noenumerate=false\n\n\
        [remote \"racer-origin\"]\nurl=\nxa.noenumerate=true\n\n\
        [remote \"odd\"]\nxa.noenumerate=maybe\n\n\
        [remote \"ruyaos-play-local\"]\nurl=file:///x\nxa.noenumerate=true\n";

    fn who(installation: Installation, origin: &str, claim: Option<&str>) -> Option<String> {
        let remotes = Remotes::read(CONFIG.as_bytes()).unwrap();
        maker(installation, origin, &remotes, || claim.map(str::to_owned))
    }

    #[test]
    fn the_maker_of_an_app() {
        let system = Installation::System;
        let some = |s: &str| Some(s.to_owned());
        assert_eq!(who(Installation::Image, "", None), some("image"));
        assert_eq!(who(system, "flathub", None), some("remote:flathub"));
        assert_eq!(who(system, "shown", None), some("remote:shown"));
        // The hidden remote of a bundle, one with a value nobody can read, one that is gone.
        for hidden in ["racer-origin", "odd", "gone", "core", ""] {
            assert_eq!(who(system, hidden, None), None, "{hidden:?}");
        }
        // Hidden too, and known by its claim.
        assert_eq!(
            who(system, PLAY_REMOTE, Some(CLAIM)),
            Some(format!("play:{CLAIM}"))
        );
        assert_eq!(who(system, PLAY_REMOTE, None), None, "unsigned");
        let upper = CLAIM.to_uppercase();
        for bad in ["", "0123", upper.as_str(), &format!("{CLAIM}0")] {
            assert_eq!(who(system, PLAY_REMOTE, Some(bad)), None, "{bad:?}");
        }
    }

    #[test]
    fn a_claim_in_an_app_of_another_remote_is_not_even_read() {
        let remotes = Remotes::read(CONFIG.as_bytes()).unwrap();
        for (origin, want) in [
            ("flathub", Some("remote:flathub".to_owned())),
            ("racer-origin", None),
        ] {
            let got = maker(Installation::System, origin, &remotes, || {
                panic!("trust.json of an app from {origin} was read")
            });
            assert_eq!(got, want);
        }
    }

    #[test]
    fn a_config_that_is_no_key_file_is_an_error() {
        for bad in [
            "[remote \"a\"]\nurl",
            "[remote \"a\"",
            "[remote \"a\"]\n\0\n",
        ] {
            assert!(Remotes::read(bad.as_bytes()).is_err(), "{bad:?}");
        }
        assert_eq!(Remotes::read(&b""[..]).unwrap(), Remotes::default());
    }

    /// Whoever runs a remote writes its description, and Flatpak copies it into the config: it can
    /// neither make the file unreadable nor say anything about a remote.
    #[test]
    fn a_remotes_long_description_is_skipped() {
        let long = format!(
            "{}[remote \"evil\"]\\nxa.noenumerate=true",
            "x".repeat(70_000)
        );
        let config = format!(
            "[remote \"a\"]\nxa.description={long}\nxa.noenumerate=true\n\
             [remote \"b\"]\nxa.noenumerate = false \nxa.comment={long}\n\
             # {long}\n[remote \"a\"]\nurl=\n[other]\nxa.noenumerate=true\n[remote \"c\"]\n"
        );
        let remotes = Remotes::read(config.as_bytes()).unwrap();
        let shown = ["a", "b", "c", "evil"].map(|r| remotes.enumerates(r));
        assert_eq!(shown, [false, true, true, false]);
    }

    /// A config that was not read to its end may hide what makes a remote hidden.
    #[test]
    fn a_config_over_the_bound_is_an_error_and_never_half_a_list() {
        let start = "[remote \"a\"]\nurl=";
        let of_size = |size: u64| {
            let rest = size - start.len() as u64;
            Remotes::read(io::BufReader::new(
                start.as_bytes().chain(io::repeat(b'x').take(rest)),
            ))
        };
        assert!(of_size(MAX_CONFIG_BYTES).is_ok());
        assert!(of_size(MAX_CONFIG_BYTES + 1).is_err());
    }
}
