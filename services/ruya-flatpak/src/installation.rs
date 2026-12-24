//! What a Flatpak installation holds right now, as a list of names: the one rule for "did anything
//! in `/var/lib/flatpak` change" (T-163, RUY-1377). `ruya-library` watches the apps with it and
//! rescans when they change; `ruya-devices` measures the installation's size again only when
//! everything that size depends on changed. Reads directory names and symlink targets only, never
//! file contents or sizes, and no mtimes: flatpak touches directories while it works.
//!
//! The deploy commit: Flatpak lays an app (or runtime) out as `<kind>/<id>/<arch>/<branch>/<commit>/`
//! (with a `deploy` file once the deployment is complete) and points the symlink `active` at the
//! commit in use. An update deploys a new commit directory and then moves `active`; both are in the
//! fingerprint, so a half-finished deployment (a commit directory without `deploy`) is not
//! reported before it is usable, and a rollback (only `active` moves) is. Flatpak checks a
//! deployment out into `.<checksum>-XXXXXX` and renames it when it is complete: hidden names are
//! skipped.
//!
//! Two views of one installation:
//! - [`apps`]: the deployed apps, their exported desktop entries and icons, the commit of each
//!   branch and the appstream data of every remote (which has icons too).
//! - [`everything`]: that and what else makes up the size on disk: the runtimes, the removed-ref
//!   list and the names of the repository's remote refs.
//!   The objects under `repo/objects` are not in it (too many to list); a change there alone (an
//!   `ostree prune`, a pull that was never deployed) is not seen: the caller's backstop covers it.
//!
//! And two lists: [`deployed_runtimes`], the runtimes' complete deployments by id and commit (the
//! image installation's, which the manager door's admission compares an instance's extensions
//! with, ADR-048 A15 amendment (m).5), and [`deployed_apps`], the apps' complete deployments by
//! id and folder (whose metadata says which apps declare an extension point, ADR-053). And one
//! file: [`running_metadata`], the metadata an app runs with.

use std::collections::BTreeSet;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

/// A sorted list of entries; equal when nothing was installed, updated or removed. The entries
/// are opaque: only their equality is a contract.
pub type Fingerprint = Vec<String>;

fn names(dir: &Path, prefix: &str, out: &mut Fingerprint) {
    // A missing directory (no app installed yet, no Flatpak) is an empty one.
    if let Ok(entries) = std::fs::read_dir(dir) {
        for entry in entries.flatten() {
            out.push(format!("{prefix}/{}", entry.file_name().to_string_lossy()));
        }
    }
}

fn subdirs(dir: &Path) -> Vec<String> {
    // `file_type` does not follow symlinks: `current` and `active` are not directories here.
    let mut out = Vec::new();
    if let Ok(entries) = std::fs::read_dir(dir) {
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if entry.file_type().is_ok_and(|t| t.is_dir()) && !name.starts_with('.') {
                out.push(name);
            }
        }
    }
    out
}

/// The complete deployments of one branch (`<branch_dir>/<commit>/` with its `deploy` file; a
/// hidden checkout is skipped by `subdirs`).
fn deployed_commits(branch_dir: &Path) -> impl Iterator<Item = String> + '_ {
    subdirs(branch_dir)
        .into_iter()
        .filter(move |commit| branch_dir.join(commit).join("deploy").is_file())
}

/// The commits of every branch of the ref `id` under `dir` (`<dir>/<id>/<arch>/<branch>`).
fn deployments(dir: &Path, id: &str, out: &mut Fingerprint) {
    for arch in subdirs(&dir.join(id)) {
        for branch in subdirs(&dir.join(id).join(&arch)) {
            let branch_dir = dir.join(id).join(&arch).join(&branch);
            if let Ok(target) = std::fs::read_link(branch_dir.join("active")) {
                out.push(format!(
                    "active/{id}/{arch}/{branch}={}",
                    target.to_string_lossy()
                ));
            }
            for commit in deployed_commits(&branch_dir) {
                out.push(format!("commit/{id}/{arch}/{branch}/{commit}"));
            }
        }
    }
}

/// The most of a deployment's `deploy` file read to find its origin (the origin is its first
/// string; the rest is the commit, subpaths and metadata).
const MAX_DEPLOY_HEAD_BYTES: u64 = 4096;

/// The remote a deployment came from: the first, NUL-terminated string of its `deploy` file (a
/// GVariant `(ssasta{sv})`), which the caller opened in the deployment's folder. `None` when the
/// file has no NUL in its first [`MAX_DEPLOY_HEAD_BYTES`] or the string is not UTF-8.
pub fn read_origin(deploy: impl Read) -> io::Result<Option<String>> {
    let mut head = Vec::new();
    deploy.take(MAX_DEPLOY_HEAD_BYTES).read_to_end(&mut head)?;
    Ok(head
        .iter()
        .position(|&b| b == 0)
        .and_then(|end| std::str::from_utf8(&head[..end]).ok())
        .map(str::to_owned))
}

/// Every complete deployment of the refs of `kind` (`app` or `runtime`) of the installation at
/// `root`, whatever its arch and branch (`<root>/<kind>/<id>/<arch>/<branch>/<commit>/` with its
/// `deploy` file), as `(id, commit, its folder)`. `Err` when `<root>/<kind>` cannot be listed; an
/// entry below it that cannot be read is a deployment that is not there.
fn complete_deployments(
    root: &Path,
    kind: &str,
) -> std::io::Result<Vec<(String, String, PathBuf)>> {
    let dir = root.join(kind);
    std::fs::read_dir(&dir)?;
    let mut out = Vec::new();
    for id in subdirs(&dir) {
        for arch in subdirs(&dir.join(&id)) {
            for branch in subdirs(&dir.join(&id).join(&arch)) {
                let branch_dir = dir.join(&id).join(&arch).join(&branch);
                for commit in deployed_commits(&branch_dir) {
                    let folder = branch_dir.join(&commit);
                    out.push((id.clone(), commit, folder));
                }
            }
        }
    }
    Ok(out)
}

/// Every runtime of the installation at `root` with each commit it has completely deployed, as
/// `(id, commit)` ([`complete_deployments`]): what an instance's `runtime-extensions` and
/// `app-extensions` are compared with (ADR-048 A15 amendment (m).5 and ADR-053,
/// `reserved::extensions_admissible`). An extension is a runtime, the extensions an app's own
/// extension point mounts included, and a commit is a checksum of its whole tree, so an equal
/// commit is identical code. `Err` when `<root>/runtime` cannot be listed: a caller admits no
/// extension then (fail closed).
pub fn deployed_runtimes(root: &Path) -> std::io::Result<BTreeSet<(String, String)>> {
    Ok(complete_deployments(root, "runtime")?
        .into_iter()
        .map(|(id, commit, _)| (id, commit))
        .collect())
}

/// Every app of the installation at `root` with the folder of each deployment it has completely
/// deployed (its `metadata` is there), as `(id, folder)` ([`complete_deployments`]): where the
/// manager door's admission reads which apps declare an extension point (ADR-053,
/// `reserved::ImageExtensions::read`). `Err` when `<root>/app` cannot be listed (fail closed).
pub fn deployed_apps(root: &Path) -> std::io::Result<Vec<(String, PathBuf)>> {
    Ok(complete_deployments(root, "app")?
        .into_iter()
        .map(|(id, _, folder)| (id, folder))
        .collect())
}

/// The metadata of the app `id` of the installation at `root` that Flatpak runs: the `metadata` of
/// the deployment the links `current` (the branch) and `active` (the commit) lead to, the file
/// `flatpak info --show-metadata` prints. The caller has checked `id` (`valid_app_id`).
pub fn running_metadata(root: &Path, id: &str) -> io::Result<String> {
    std::fs::read_to_string(root.join("app").join(id).join("current/active/metadata"))
}

/// `app/<name>` (or `runtime/<name>`) for every ref under `dir`, then the deployments of each.
fn deployed(dir: &Path, label: &str, out: &mut Fingerprint) {
    names(dir, label, out);
    for id in subdirs(dir) {
        deployments(dir, &id, out);
    }
}

/// The relative path of every entry under `dir` that is not a directory, below `prefix`. An
/// explicit stack: no recursion, no symlink followed.
fn leaves(dir: &Path, prefix: &str, out: &mut Fingerprint) {
    let mut pending = vec![(dir.to_owned(), prefix.to_owned())];
    while let Some((dir, path)) = pending.pop() {
        let Ok(entries) = std::fs::read_dir(&dir) else {
            continue;
        };
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if entry.file_type().is_ok_and(|t| t.is_dir()) {
                pending.push((entry.path(), format!("{path}/{name}")));
            } else {
                out.push(format!("{path}/{name}"));
            }
        }
    }
}

/// The data every remote's AppStream branch holds now: `appstream/<remote>/<arch>=<commit>`.
fn collect_appstream(root: &Path, out: &mut Fingerprint) {
    let appstream = root.join("appstream");
    for remote in subdirs(&appstream) {
        for arch in subdirs(&appstream.join(&remote)) {
            let active = appstream.join(&remote).join(&arch).join("active");
            if let Ok(target) = std::fs::read_link(active) {
                out.push(format!(
                    "appstream/{remote}/{arch}={}",
                    target.to_string_lossy()
                ));
            }
        }
    }
}

fn collect_apps(root: &Path, out: &mut Fingerprint) {
    deployed(&root.join("app"), "app", out);
    names(&root.join("exports/share/applications"), "desktop", out);
    leaves(&root.join("exports/share/icons"), "icon", out);
    collect_appstream(root, out);
}

/// The deployed apps under `root` (normally `/var/lib/flatpak`) and what shows them: `app/<name>`,
/// `desktop/<name>`, `active/<id>/<arch>/<branch>=<commit>`, `commit/<id>/<arch>/<branch>/<commit>`,
/// and where their icons come from (RUY-458): `icon/hicolor/<size>/apps/<name>`, which Flatpak links
/// a moment after the app is deployed, and `appstream/<remote>/<arch>=<commit>`; sorted.
pub fn apps(root: &Path) -> Fingerprint {
    let mut out = Vec::new();
    collect_apps(root, &mut out);
    out.sort();
    out
}

/// [`apps`] and everything else the installation's size depends on: the runtimes (same layout as
/// the apps, each entry prefixed `runtime:`), the names in `.removed/` and the remote refs under `repo/refs/remotes`, sorted.
pub fn everything(root: &Path) -> Fingerprint {
    let mut out = Vec::new();
    collect_apps(root, &mut out);

    let mut runtimes = Vec::new();
    deployed(&root.join("runtime"), "runtime", &mut runtimes);
    out.extend(runtimes.into_iter().map(|e| format!("runtime:{e}")));

    names(&root.join(".removed"), "removed", &mut out);
    leaves(&root.join("repo/refs/remotes"), "ref", &mut out);
    out.sort();
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_origin_is_the_first_string_of_the_deploy_file() {
        let read = |bytes: &[u8]| read_origin(bytes).unwrap();
        assert_eq!(read(b"flathub\0c0ffee\0rest"), Some("flathub".to_owned()));
        assert_eq!(read(b""), None);
        assert_eq!(read(b"flathub"), None, "no end");
        assert_eq!(read(b"\xff\0"), None, "not UTF-8");
        assert_eq!(read(&[b'a'; 5000]), None, "no end in what is read");
    }

    /// Folders stand for the links `current` and `active` here: the path is the same.
    #[test]
    fn the_running_metadata_is_the_current_deployments() {
        let root = tempfile::tempdir().unwrap();
        let app = root.path().join("app/org.example.Racer");
        for (folder, text) in [("current/active", "runs"), ("x86_64/beta/c0ffee", "other")] {
            std::fs::create_dir_all(app.join(folder)).unwrap();
            std::fs::write(app.join(folder).join("metadata"), text).unwrap();
        }
        let read = |id: &str| running_metadata(root.path(), id);
        assert_eq!(read("org.example.Racer").unwrap(), "runs");
        assert!(read("org.example.Gone").is_err());
    }

    fn install(root: &Path, id: &str) {
        std::fs::create_dir_all(root.join("app").join(id)).unwrap();
        let apps = root.join("exports/share/applications");
        std::fs::create_dir_all(&apps).unwrap();
        std::fs::write(apps.join(format!("{id}.desktop")), "[Desktop Entry]\n").unwrap();
    }

    /// Deploys `commit` of the ref `kind/id` (stable branch, x86_64) the way flatpak does: a
    /// directory with a `deploy` file. `active` is a symlink and tested separately (Windows may
    /// not allow it).
    fn deploy_in(root: &Path, kind: &str, id: &str, commit: &str) {
        let dir = root.join(kind).join(id).join("x86_64/stable").join(commit);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("deploy"), "x").unwrap();
    }

    fn deploy(root: &Path, id: &str, commit: &str) {
        deploy_in(root, "app", id, commit);
    }

    fn uninstall(root: &Path, id: &str) {
        std::fs::remove_dir_all(root.join("app").join(id)).unwrap();
        std::fs::remove_file(
            root.join("exports/share/applications")
                .join(format!("{id}.desktop")),
        )
        .unwrap();
    }

    #[test]
    fn a_missing_installation_is_empty() {
        let dir = tempfile::tempdir().unwrap();
        assert!(apps(&dir.path().join("nothing-here")).is_empty());
        assert!(everything(&dir.path().join("nothing-here")).is_empty());
    }

    #[test]
    fn install_and_uninstall_change_the_fingerprint() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let empty = apps(root);
        install(root, "org.example.Racer");
        let one = apps(root);
        assert_ne!(empty, one);
        assert_eq!(
            one,
            ["app/org.example.Racer", "desktop/org.example.Racer.desktop"]
        );
        install(root, "org.example.Notes");
        assert_ne!(one, apps(root));
        uninstall(root, "org.example.Racer");
        uninstall(root, "org.example.Notes");
        assert_eq!(empty, apps(root));
    }

    #[test]
    fn an_update_that_only_changes_the_deploy_commit_changes_the_fingerprint() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        install(root, "org.example.Racer");
        deploy(root, "org.example.Racer", "aaaa");
        let before = apps(root);
        // Same app name, same exported desktop entry: only the commit differs.
        deploy(root, "org.example.Racer", "bbbb");
        let after = apps(root);
        assert_ne!(before, after);
        assert!(after.contains(&"commit/org.example.Racer/x86_64/stable/bbbb".to_owned()));
    }

    #[test]
    fn a_commit_that_is_not_deployed_yet_is_not_a_change() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        install(root, "org.example.Racer");
        deploy(root, "org.example.Racer", "aaaa");
        let before = apps(root);
        let partial = root.join("app/org.example.Racer/x86_64/stable/bbbb/files");
        std::fs::create_dir_all(partial).unwrap();
        assert_eq!(before, apps(root), "no deploy file yet");
    }

    #[test]
    fn a_hidden_checkout_directory_is_not_a_commit() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        install(root, "org.example.Racer");
        deploy(root, "org.example.Racer", "aaaa");
        let before = apps(root);
        // Flatpak's temporary checkout; even a `deploy` file in it must not count.
        deploy(root, "org.example.Racer", ".bbbb-AbC123");
        assert_eq!(before, apps(root));
    }

    #[cfg(unix)]
    #[test]
    fn moving_the_active_link_changes_the_fingerprint() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        install(root, "org.example.Racer");
        deploy(root, "org.example.Racer", "aaaa");
        deploy(root, "org.example.Racer", "bbbb");
        let branch = root.join("app/org.example.Racer/x86_64/stable");
        std::os::unix::fs::symlink("aaaa", branch.join("active")).unwrap();
        let on_a = apps(root);
        assert!(on_a.contains(&"active/org.example.Racer/x86_64/stable=aaaa".to_owned()));
        std::fs::remove_file(branch.join("active")).unwrap();
        std::os::unix::fs::symlink("bbbb", branch.join("active")).unwrap();
        assert_ne!(on_a, apps(root), "a rollback or an update moves `active`");
    }

    #[test]
    fn the_same_state_gives_the_same_fingerprint() {
        let dir = tempfile::tempdir().unwrap();
        install(dir.path(), "a.b.C");
        install(dir.path(), "d.e.F");
        assert_eq!(apps(dir.path()), apps(dir.path()));
        assert_eq!(everything(dir.path()), everything(dir.path()));
    }

    // `everything`: what only the size depends on.

    #[test]
    fn everything_contains_the_apps() {
        let dir = tempfile::tempdir().unwrap();
        install(dir.path(), "a.b.C");
        let all = everything(dir.path());
        assert!(apps(dir.path()).iter().all(|e| all.contains(e)));
    }

    #[test]
    fn a_new_runtime_commit_changes_everything_and_not_the_apps() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        deploy_in(root, "runtime", "org.example.Platform", "aaaa");
        let (apps_before, all_before) = (apps(root), everything(root));
        deploy_in(root, "runtime", "org.example.Platform", "bbbb");
        assert_eq!(apps_before, apps(root), "the library does not care");
        assert_ne!(all_before, everything(root));
    }

    #[test]
    fn a_runtime_that_is_not_deployed_yet_is_not_a_change() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        deploy_in(root, "runtime", "org.example.Platform", "aaaa");
        let before = everything(root);
        std::fs::create_dir_all(root.join("runtime/org.example.Platform/x86_64/stable/bbbb/files"))
            .unwrap();
        assert_eq!(before, everything(root), "no deploy file yet");
    }

    #[cfg(unix)]
    #[test]
    fn a_moved_active_link_of_a_runtime_or_of_the_appstream_changes_everything() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        deploy_in(root, "runtime", "org.example.Platform", "aaaa");
        deploy_in(root, "runtime", "org.example.Platform", "bbbb");
        let branch = root.join("runtime/org.example.Platform/x86_64/stable");
        std::os::unix::fs::symlink("aaaa", branch.join("active")).unwrap();
        let appstream = root.join("appstream/flathub/x86_64");
        std::fs::create_dir_all(appstream.join("c1")).unwrap();
        std::fs::create_dir_all(appstream.join("c2")).unwrap();
        std::os::unix::fs::symlink("c1", appstream.join("active")).unwrap();

        let (before, apps_before) = (everything(root), apps(root));
        std::fs::remove_file(branch.join("active")).unwrap();
        std::os::unix::fs::symlink("bbbb", branch.join("active")).unwrap();
        let runtime_moved = everything(root);
        assert_ne!(before, runtime_moved, "a runtime update moves `active`");

        std::fs::remove_file(appstream.join("active")).unwrap();
        std::os::unix::fs::symlink("c2", appstream.join("active")).unwrap();
        assert_ne!(
            runtime_moved,
            everything(root),
            "an appstream refresh moves `active`"
        );
        assert_ne!(
            apps_before,
            apps(root),
            "and may bring the apps other icons"
        );
    }

    /// Flatpak exports an app's files after it deployed it, so its icon may come a look later.
    #[test]
    fn an_exported_icon_is_a_change() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        install(root, "org.example.Racer");
        let before = apps(root);
        let icons = root.join("exports/share/icons/hicolor/256x256/apps");
        std::fs::create_dir_all(&icons).unwrap();
        assert_eq!(before, apps(root), "a folder is none");
        std::fs::write(icons.join("org.example.Racer.png"), "x").unwrap();
        assert!(apps(root).contains(&"icon/hicolor/256x256/apps/org.example.Racer.png".to_owned()));
    }

    #[test]
    fn a_removed_entry_and_a_new_remote_ref_change_everything() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let empty = everything(root);

        std::fs::create_dir_all(root.join(".removed")).unwrap();
        std::fs::write(root.join(".removed/org.example.Racer.abc"), "").unwrap();
        let removed = everything(root);
        assert_ne!(empty, removed, "an uninstall leaves a `.removed` entry");

        let refs = root.join("repo/refs/remotes/flathub/app/org.example.Racer/x86_64");
        std::fs::create_dir_all(&refs).unwrap();
        std::fs::write(refs.join("stable"), "0".repeat(64)).unwrap();
        let refd = everything(root);
        assert_ne!(removed, refd, "a pulled ref is a change");
        assert!(refd.contains(&"ref/flathub/app/org.example.Racer/x86_64/stable".to_owned()));
    }

    // `deployed_runtimes`: what the manager door's admission compares extensions with.

    #[test]
    fn deployed_runtimes_lists_each_complete_deployment_by_id_and_commit() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        deploy_in(
            root,
            "runtime",
            "org.fedoraproject.Platform.GL.default",
            "aaaa",
        );
        deploy_in(
            root,
            "runtime",
            "org.fedoraproject.Platform.GL.default",
            "bbbb",
        );
        deploy_in(root, "runtime", "org.ruyaos.Platform", "cccc");
        // An app, a half-finished deployment and a hidden checkout are no runtime's deployment.
        deploy_in(root, "app", "org.ruyaos.RomManager", "dddd");
        std::fs::create_dir_all(root.join("runtime/org.ruyaos.Platform/x86_64/stable/eeee/files"))
            .unwrap();
        deploy_in(root, "runtime", "org.ruyaos.Platform", ".ffff-AbC123");
        let got: Vec<(String, String)> = deployed_runtimes(root).unwrap().into_iter().collect();
        let want: Vec<(String, String)> = [
            ("org.fedoraproject.Platform.GL.default", "aaaa"),
            ("org.fedoraproject.Platform.GL.default", "bbbb"),
            ("org.ruyaos.Platform", "cccc"),
        ]
        .iter()
        .map(|(i, c)| ((*i).to_owned(), (*c).to_owned()))
        .collect();
        assert_eq!(got, want);
    }

    #[test]
    fn deployed_runtimes_of_an_installation_without_runtimes_is_an_error() {
        let dir = tempfile::tempdir().unwrap();
        assert!(deployed_runtimes(&dir.path().join("nothing-here")).is_err());
        assert!(deployed_runtimes(dir.path()).is_err(), "no runtime/");
        std::fs::create_dir_all(dir.path().join("runtime")).unwrap();
        assert_eq!(deployed_runtimes(dir.path()).unwrap(), BTreeSet::new());
    }

    // `deployed_apps`: where the admission reads which apps declare an extension point.

    #[test]
    fn deployed_apps_lists_each_complete_deployment_by_id_and_folder() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        deploy(root, "org.ruyaos.RomManager", "aaaa");
        deploy(root, "org.ruyaos.RomManager", "bbbb");
        deploy(root, "org.example.Racer", "cccc");
        // A runtime, a half-finished deployment and a hidden checkout are no app's deployment.
        deploy_in(root, "runtime", "org.ruyaos.Platform", "dddd");
        std::fs::create_dir_all(root.join("app/org.example.Racer/x86_64/stable/eeee/files"))
            .unwrap();
        deploy(root, "org.example.Racer", ".ffff-AbC123");
        let mut got = deployed_apps(root).unwrap();
        got.sort();
        let folder =
            |id: &str, commit: &str| root.join("app").join(id).join("x86_64/stable").join(commit);
        assert_eq!(
            got,
            [
                (
                    "org.example.Racer".to_owned(),
                    folder("org.example.Racer", "cccc")
                ),
                (
                    "org.ruyaos.RomManager".to_owned(),
                    folder("org.ruyaos.RomManager", "aaaa")
                ),
                (
                    "org.ruyaos.RomManager".to_owned(),
                    folder("org.ruyaos.RomManager", "bbbb")
                ),
            ]
        );
        assert!(deployed_apps(&root.join("nothing-here")).is_err());
        let runtimes_only = tempfile::tempdir().unwrap();
        deploy_in(
            runtimes_only.path(),
            "runtime",
            "org.ruyaos.Platform",
            "dddd",
        );
        assert!(deployed_apps(runtimes_only.path()).is_err(), "no app/");
    }

    #[test]
    fn a_file_written_inside_a_deployment_is_not_a_change() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        deploy(root, "org.example.Racer", "aaaa");
        deploy_in(root, "runtime", "org.example.Platform", "aaaa");
        let before = everything(root);
        for inside in [
            "app/org.example.Racer/x86_64/stable/aaaa/files/bin",
            "runtime/org.example.Platform/x86_64/stable/aaaa/files/lib",
            "repo/objects/ab/cdef.file",
        ] {
            let path = root.join(inside);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, "payload").unwrap();
        }
        assert_eq!(before, everything(root));
    }
}
