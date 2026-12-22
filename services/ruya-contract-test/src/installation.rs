//! The two Flatpak installations of a console on disk, laid out as Flatpak lays them out (ADR-064):
//! an app is a deployment folder named after its commit, below the links `current` and `active`.

use std::path::{Path, PathBuf};

/// The `repo/config` of the system installation (`Console`).
pub const CONFIG: &str =
    "[core]\nrepo_version=1\n\n[remote \"flathub\"]\nurl=https://example.org/\n\n\
    [remote \"racer-origin\"]\nurl=\nxa.noenumerate=true\n\n\
    [remote \"ruyaos-play-local\"]\nurl=\nxa.noenumerate=true\n";
/// A claim of a key record.
pub const CLAIM: &str = "5b0c6f1de2a94738b1c05d9e7f3a2648";

/// The commit whose digits are all `digit`.
pub fn commit(digit: char) -> String {
    String::from(digit).repeat(64)
}

fn put(path: &Path, bytes: &[u8]) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, bytes).unwrap();
}

/// A link to a folder at `at`, replacing one that is there.
pub fn link(target: &str, at: &Path) {
    unlink(at);
    let target: PathBuf = target.split('/').collect();
    #[cfg(unix)]
    std::os::unix::fs::symlink(target, at).unwrap();
    #[cfg(windows)]
    std::os::windows::fs::symlink_dir(target, at).unwrap();
}

pub fn unlink(at: &Path) {
    #[cfg(unix)]
    let _ = std::fs::remove_file(at);
    #[cfg(windows)]
    let _ = std::fs::remove_dir(at);
}

/// The two installations of a console, both there and empty. The system's has the remotes `flathub`
/// (enumerated), `racer-origin` and `ruyaos-play-local` (hidden).
pub struct Console {
    dir: tempfile::TempDir,
}

impl Console {
    /// `None` where this host lets nobody make a link (Windows without developer mode).
    pub fn new() -> Option<Console> {
        let dir = tempfile::tempdir().unwrap();
        #[cfg(windows)]
        if std::os::windows::fs::symlink_file("a", dir.path().join("probe")).is_err() {
            eprintln!("cannot create a symlink on this host");
            return None;
        }
        let console = Console { dir };
        put(&console.system().join("repo/config"), CONFIG.as_bytes());
        std::fs::create_dir_all(console.image()).unwrap();
        Some(console)
    }

    pub fn system(&self) -> PathBuf {
        self.dir.path().join("system")
    }

    pub fn image(&self) -> PathBuf {
        self.dir.path().join("image")
    }

    /// The folder of app `id` in the system installation.
    pub fn app(&self, id: &str) -> PathBuf {
        self.system().join("app").join(id)
    }

    /// Deploys `commit` of `id` from `origin` below `root` and makes it the one that runs. Its
    /// folder.
    pub fn deploy_in(&self, root: &Path, id: &str, origin: &str, commit: &str) -> PathBuf {
        let app = root.join("app").join(id);
        let branch = app.join("x86_64").join("stable");
        let folder = branch.join(commit);
        put(
            &folder.join("deploy"),
            format!("{origin}\0{commit}\0").as_bytes(),
        );
        link(commit, &branch.join("active"));
        link("x86_64/stable", &app.join("current"));
        folder
    }

    pub fn deploy(&self, id: &str, origin: &str, commit: &str) -> PathBuf {
        self.deploy_in(&self.system(), id, origin, commit)
    }

    /// Uninstalls `id` from the system installation.
    pub fn remove(&self, id: &str) {
        std::fs::remove_dir_all(self.app(id)).unwrap();
    }
}

/// Writes `text` as the `trust.json` of the `.play` deployed in `folder`.
pub fn trust(folder: &Path, text: &str) {
    put(
        &folder.join("files/share/ruyaos/play/trust.json"),
        text.as_bytes(),
    );
}

/// The `trust.json` of a signed `.play` whose key record has `claim`.
pub fn signed(claim: &str) -> String {
    format!(
        r#"{{"format":1,"tier":"developer","signer_id":"3f9a41c07be2d6058e21b4a9d0c7f312","signer_name":"X","store_signed":false,"claim":"{claim}"}}"#
    )
}
