//! The real Flatpak (Linux), system-wide (`--system`, as root) and non-interactive. The listings,
//! the AppStream refresh, the overrides and `AddRemote` run the `flatpak` command (its text is
//! parsed in `flatpak.rs`); the transactions run through libflatpak (`transaction.rs`).

use std::collections::BTreeMap;
use std::fs;
use std::io::Read;
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use crate::app::valid_remote_name;
use crate::flatpak::{
    classify_error, parse_installed, parse_remote_ls, parse_remotes, parse_updates, Appstream,
    AvailableUpdate, Cancel, Flatpak, FlatpakError, InstalledApp, Operation, Progress, Ready,
    RemoteApp, RemoteInfo, NO_KEY,
};
use crate::saved_data::{self, Console, Home};
use ruya_flatpak::valid_app_id;

pub struct FlatpakCli {
    /// `/var/lib/flatpak`: the system installation.
    root: PathBuf,
    /// `/var/lib/flatpak/appstream`
    appstream_root: PathBuf,
    /// `/var/home`: where the profiles' home directories are.
    homes: PathBuf,
    /// `/var/lib/flatpak/overrides`: the system installation's overrides, one keyfile per app.
    overrides_dir: PathBuf,
}

impl FlatpakCli {
    pub fn system() -> Self {
        let root = ruya_flatpak::Installation::System.root();
        FlatpakCli {
            root: root.to_owned(),
            appstream_root: root.join("appstream"),
            homes: PathBuf::from("/var/home"),
            overrides_dir: root.join("overrides"),
        }
    }
}

fn command(args: &[&str]) -> Command {
    let mut cmd = Command::new("flatpak");
    cmd.args(args)
        // English messages: the failures are recognised by their text.
        .env("LC_ALL", "C.UTF-8")
        .env("LANG", "C.UTF-8")
        .stdin(Stdio::null());
    cmd
}

/// Runs a command to its end; stdout on success, the error text on failure.
fn output(args: &[&str]) -> Result<String, String> {
    let out = command(args)
        .output()
        .map_err(|e| format!("flatpak: {e}"))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    } else {
        Err(String::from_utf8_lossy(&out.stderr).trim().to_owned())
    }
}

/// `output` of an argument list built as owned strings (`ruya_flatpak::*_command`).
fn output_of(args: &[String]) -> Result<String, String> {
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    output(&args)
}

/// Removes the system-wide override of an installed or removed app (`flatpak override --system
/// --reset <id>`, as root). `Store::drop_override` calls it after every uninstall; a service that
/// removes a Flatpak app by another path runs the same command line (`ruya_flatpak::reset_command`:
/// `ruya-play` after `Play1.Remove`), so no withdrawal outlives its app.
pub fn reset_override(id: &str) -> Result<(), String> {
    if !valid_app_id(id) {
        return Err("refused argument".to_owned());
    }
    output_of(&ruya_flatpak::reset_command(id)).map(|_| ())
}

fn arch() -> &'static str {
    match std::env::consts::ARCH {
        "aarch64" => "aarch64",
        _ => "x86_64",
    }
}

impl Flatpak for FlatpakCli {
    fn remote_apps(&self) -> Result<Vec<RemoteApp>, String> {
        let mut apps = Vec::new();
        for remote in self.remotes()?.into_iter().filter(|r| r.enabled) {
            if !valid_remote_name(&remote.name) {
                continue;
            }
            let columns = "--columns=application,origin,branch,installed-size,download-size";
            let args = ["remote-ls", "--system", "--app", columns, &remote.name];
            // The catalogue is useful without the network: fall back to flatpak's own cache.
            let listing = output(&args).or_else(|_| {
                output(&[
                    "remote-ls",
                    "--system",
                    "--app",
                    "--cached",
                    columns,
                    &remote.name,
                ])
            });
            match listing {
                Ok(text) => apps.extend(parse_remote_ls(&text)),
                Err(err) => eprintln!("ruya-store: remote {} unreadable: {err}", remote.name),
            }
        }
        Ok(apps)
    }

    fn installed(&self) -> Result<Vec<InstalledApp>, String> {
        output(&[
            "list",
            "--system",
            "--app",
            "--columns=application,branch,origin,size,version,active",
        ])
        .map(|text| parse_installed(&text))
    }

    fn updates(&self) -> Result<Vec<AvailableUpdate>, String> {
        output(&[
            "remote-ls",
            "--system",
            "--app",
            "--updates",
            "--columns=application,commit",
        ])
        .map(|text| parse_updates(&text))
    }

    fn remotes(&self) -> Result<Vec<RemoteInfo>, String> {
        output(&["remotes", "--system", "--columns=name,title,options"])
            .map(|text| parse_remotes(&text))
    }

    fn appstream(&self, remote: &str) -> Option<Appstream> {
        if !valid_remote_name(remote) {
            return None;
        }
        let active = self.appstream_root.join(remote).join(arch()).join("active");
        let xml = read_appstream(&active)?;
        Some(Appstream {
            xml,
            icon_base: active.join("icons").to_string_lossy().into_owned(),
        })
    }

    fn metadata(&self, remote: &str, id: &str) -> Option<String> {
        if !valid_remote_name(remote) || !valid_app_id(id) {
            return None;
        }
        // The remote's copy; an installed app whose remote cannot be reached has its own.
        output(&["remote-info", "--system", "--show-metadata", remote, id])
            .ok()
            .or_else(|| self.installed_metadata(id))
    }

    fn installed_metadata(&self, id: &str) -> Option<String> {
        if !valid_app_id(id) {
            return None;
        }
        ruya_flatpak::installation::running_metadata(&self.root, id).ok()
    }

    fn run(
        &self,
        op: &Operation,
        cancel: &Cancel,
        progress: &mut dyn FnMut(Progress),
        ready: &mut Ready<'_>,
    ) -> Result<(), FlatpakError> {
        crate::transaction::run(op, cancel, progress, ready)?;
        saved_data::finish(op, self);
        Ok(())
    }

    fn update_appstream(&self, remote: &str) -> Result<(), String> {
        if !valid_remote_name(remote) {
            return Err("refused argument".to_owned());
        }
        output(&[
            "update",
            "--appstream",
            "--system",
            "--noninteractive",
            remote,
        ])
        .map(|_| ())
    }

    fn version(&self) -> Option<String> {
        output(&["--version"]).ok()
    }

    fn show_override(&self, id: &str) -> Result<String, String> {
        if !valid_app_id(id) {
            return Err("refused argument".to_owned());
        }
        crate::service::read_override(&self.overrides_dir, id)
    }

    fn overrides(&self) -> Result<BTreeMap<String, String>, String> {
        crate::service::read_overrides(&self.overrides_dir)
    }

    fn add_override(&self, id: &str, args: &[String]) -> Result<(), String> {
        // The arguments come from `overrides::withdraw_args` (fixed options, paths from the app's
        // own metadata), each one argument of its own: no shell sees them.
        if !valid_app_id(id) || !args.iter().all(|a| a.starts_with("--")) {
            return Err("refused argument".to_owned());
        }
        output_of(&ruya_flatpak::override_command(id, args)).map(|_| ())
    }

    fn reset_override(&self, id: &str) -> Result<(), String> {
        reset_override(id)
    }

    fn write_override(&self, id: &str, keyfile: &str) -> Result<(), String> {
        if !valid_app_id(id) {
            return Err("refused argument".to_owned());
        }
        if keyfile.is_empty() {
            return reset_override(id);
        }
        // Where `flatpak override --system` keeps it; replaced whole, never half written. 0644 as
        // Flatpak writes it: `flatpak run` reads it as the player.
        fs::create_dir_all(&self.overrides_dir)
            .and_then(|()| {
                ruya_fs::write_atomic_readable(&self.overrides_dir.join(id), keyfile.as_bytes())
            })
            .map_err(|e| format!("{}: {e}", self.overrides_dir.join(id).display()))
    }

    fn add_remote(&self, name: &str, url: &str) -> Result<(), FlatpakError> {
        // No --no-gpg-verify, ever: a remote without a key fails here.
        output(&["remote-add", "--system", "--if-not-exists", name, url])
            .map_err(|err| classify_error(&err))?;
        // Belt and braces: whatever flatpak accepted must verify signatures, or it goes again.
        let signed = self
            .remotes()
            .map_err(FlatpakError::Other)?
            .iter()
            .any(|r| r.name == name && r.signed);
        if !signed {
            let _ = output(&["remote-delete", "--system", "--force", name]);
            return Err(FlatpakError::Signature(format!("{name}: {NO_KEY}")));
        }
        Ok(())
    }
}

impl Console for FlatpakCli {
    fn forget(&self, id: &str) -> Result<String, String> {
        futures_lite::future::block_on(saved_data::forget(zbus::Connection::system(), id))
    }

    fn homes(&self) -> Vec<Home> {
        let entries = match fs::read_dir(&self.homes) {
            Ok(entries) => entries,
            Err(err) => {
                eprintln!("ruya-store: {}: {err}", self.homes.display());
                return Vec::new();
            }
        };
        // Of the entry itself: a link is no home.
        let homes = entries.flatten().filter_map(|entry| {
            let meta = entry.metadata().ok()?;
            (meta.is_dir() && meta.uid() != 0).then(|| Home {
                path: entry.path(),
                uid: meta.uid(),
                gid: meta.gid(),
            })
        });
        homes.collect()
    }

    fn remove(&self, path: &Path, home: &Home) {
        remove_as(path, home.uid, home.gid);
    }
}

fn remove_as(path: &Path, uid: u32, gid: u32) {
    let result = Command::new("rm")
        .arg("-rf")
        .arg("--")
        .arg(path)
        .uid(uid)
        .gid(gid)
        .stdin(Stdio::null())
        .status();
    match result {
        Ok(status) if status.success() => {}
        Ok(status) => eprintln!("ruya-store: removing {} failed ({status})", path.display()),
        Err(err) => eprintln!("ruya-store: removing {} failed: {err}", path.display()),
    }
}

/// `appstream.xml.gz`, else `appstream.xml`, in flatpak's `active` directory.
fn read_appstream(active: &Path) -> Option<String> {
    if let Ok(file) = fs::File::open(active.join("appstream.xml.gz")) {
        let mut xml = String::new();
        flate2::read::GzDecoder::new(file)
            .take(256 << 20)
            .read_to_string(&mut xml)
            .ok()?;
        return Some(xml);
    }
    fs::read_to_string(active.join("appstream.xml")).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_saves_format::{APPS, STORES};
    use std::os::unix::fs::{chown, symlink, PermissionsExt};

    const APP: &str = "org.example.Game";

    /// Changing the user needs root, as the service is. CI's tests run as another user: run this one in WSL, as root.
    #[test]
    fn saved_data_is_removed_as_the_owner_of_each_home() {
        if fs::metadata("/proc/self").unwrap().uid() != 0 {
            return eprintln!("not run: needs root");
        }
        let top = tempfile::tempdir().unwrap();
        let open = |path: &Path| fs::set_permissions(path, fs::Permissions::from_mode(0o755));
        open(top.path()).unwrap();
        let make = |path: PathBuf, uid: u32, mode: u32| {
            fs::create_dir(&path).unwrap();
            fs::set_permissions(&path, fs::Permissions::from_mode(mode)).unwrap();
            chown(&path, Some(uid), Some(uid)).unwrap();
            path
        };
        let home = |name: &str, uid| make(top.path().join(name), uid, 0o700);
        let below = |home: &Path, rel: &str, uid| {
            let mut path = home.to_owned();
            for part in rel.split('/') {
                path.push(part);
                if !path.exists() {
                    make(path.clone(), uid, 0o700);
                }
            }
            path
        };
        let version = format!("{STORES}/{APP}/versions/1-x");
        // p2 has no app folder; p3 planted a link to the stores of p4, which is root's and so no home.
        let (p1, p2) = (home("p1", 61001), home("p2", 61002));
        let (p3, p4) = (home("p3", 61003), home("p4", 0));
        let root = below(&p4, &version, 0);
        let data = below(&p1, &format!("{APPS}/{APP}/data"), 61001);
        let gone = [below(&p1, &version, 61001), below(&p2, &version, 61002)];
        let state = below(&p3, ".local/state/ruyaos", 61003);
        symlink(p4.join(STORES), state.join("saves")).unwrap();
        symlink(&p1, top.path().join("p5")).unwrap();

        let cli = FlatpakCli {
            homes: top.path().to_owned(),
            ..FlatpakCli::system()
        };
        let mut homes: Vec<u32> = cli.homes().iter().map(|h| h.uid).collect();
        homes.sort_unstable();
        assert_eq!(homes, [61001, 61002, 61003]);
        for home in cli.homes() {
            for folder in [APPS, STORES] {
                cli.remove(&home.path.join(folder).join(APP), &home);
            }
        }
        assert!(!data.exists() && !gone.iter().any(|path| path.exists()));
        assert!(p1.join(STORES).exists(), "the folder of all stores stays");
        assert!(root.exists(), "p3 may not remove it, so its link does not");
    }
}
