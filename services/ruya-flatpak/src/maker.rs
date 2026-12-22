//! Who made an installed app, and whether a stored choice is still for it (ADR-064): the one rule
//! behind the permissions of `ruya-platform` and the Play with choices of `ruya-library`. An app id
//! does not say who made the app, so a choice holds the [`Build`] it was made for. Pure: the readers
//! of the installation are `ruya-library`'s (`installed.rs`).

use std::collections::BTreeSet;

use ruya_keyfile::{Keyfile, KeyfileError};

use crate::{valid_checksum, Installation, PLAY_REMOTE};

/// The deployed Flatpak commit of an app and who made it ([`maker`]; `None`: nobody can say).
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Build {
    pub commit: String,
    pub maker: Option<String>,
}

impl Build {
    /// Does a choice that was made for this build count for `app`, the build installed now
    /// (ADR-064 points 1 and 6)? `None`: it does not, the player is asked and a complete list
    /// deletes it. Else the build the choice belongs to from now on, which is what its owner
    /// stores: the new commit when the same maker brought it, the maker when it was not known yet.
    /// An app with the stored commit is the app the player chose, whatever maker is read for it
    /// now: the choice counts and keeps the maker it has.
    pub fn carried_to(&self, app: &Build) -> Option<Build> {
        let same_commit = self.commit == app.commit;
        let same_maker = self.maker.is_some() && self.maker == app.maker;
        (same_commit || same_maker).then(|| Build {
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

/// The remotes of an installation that Flatpak enumerates (`flatpak remote-ls`, the Store).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Remotes(BTreeSet<String>);

impl Remotes {
    /// The remotes of the text of an installation's `repo/config`: every `[remote "<name>"]`
    /// whose `xa.noenumerate` is absent or false. Any other value of the key hides the remote,
    /// which is the safe reading: its apps have no maker.
    pub fn parse(config: &str) -> Result<Remotes, KeyfileError> {
        Ok(Remotes(
            Keyfile::parse_lenient(config)?
                .groups()
                .iter()
                .filter(|g| matches!(g.get("xa.noenumerate"), None | Some("false" | "0")))
                .filter_map(|g| g.name.strip_prefix("remote \"")?.strip_suffix('"'))
                .map(str::to_owned)
                .collect(),
        ))
    }

    fn enumerates(&self, remote: &str) -> bool {
        self.0.contains(remote)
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
                build(commit, maker).carried_to(&build(app_commit, app_maker)),
                want.map(|(c, m)| build(c, m)),
                "{what}"
            );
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
        let remotes = Remotes::parse(CONFIG).unwrap();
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
        let remotes = Remotes::parse(CONFIG).unwrap();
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
        assert!(Remotes::parse("[remote \"a\"]\nurl").is_err());
        assert_eq!(Remotes::parse("").unwrap(), Remotes::default());
    }
}
