//! Change detection for the system Flatpak installation (T-163).
//!
//! The Store (or `flatpak` on the command line) installs, updates and removes apps; the library
//! must notice without a reboot. The fingerprint is `ruya_flatpak::installation::apps` (RUY-1377:
//! the one rule, shared with `ruya-devices`): the names of the deployed apps and of the exported
//! desktop entries and icons, for every deployed app the commit of each of its branches (T-183), so
//! an update that renames or recategorises an app is seen too, and the commit of every remote's
//! AppStream data, which has icons (RUY-458). When the fingerprint differs from the
//! last one, the caller scans again (and `Rescan` only emits `ItemsChanged` if the list really
//! differs). The polling loop in `main.rs` is the glue and is not unit-tested.
//!
//! Why polling and not inotify: no new dependency (the `inotify` crate is Linux-only and cannot be
//! tested on the Windows host), the cost is a few `readdir` calls per app every few seconds, and a
//! change shows up within one interval.

use ruya_flatpak::installation::Fingerprint;

/// Remembers the last fingerprint. The first call only records it: the service has just scanned.
#[derive(Default)]
pub struct Watcher {
    last: Option<Fingerprint>,
}

impl Watcher {
    pub fn new() -> Self {
        Watcher::default()
    }

    /// True when `current` differs from the previous call's.
    pub fn changed(&mut self, current: Fingerprint) -> bool {
        let changed = self.last.as_ref().is_some_and(|last| *last != current);
        self.last = Some(current);
        changed
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_flatpak::installation::apps;
    use std::path::Path;

    fn install(root: &Path, id: &str) {
        std::fs::create_dir_all(root.join("app").join(id)).unwrap();
        let desktop = root.join("exports/share/applications");
        std::fs::create_dir_all(&desktop).unwrap();
        std::fs::write(desktop.join(format!("{id}.desktop")), "[Desktop Entry]\n").unwrap();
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
    fn the_watcher_reports_only_real_changes() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let mut w = Watcher::new();
        assert!(!w.changed(apps(root)), "the first look is a baseline");
        assert!(!w.changed(apps(root)), "nothing happened");
        install(root, "a.b.C");
        assert!(w.changed(apps(root)), "install");
        assert!(!w.changed(apps(root)), "reported once");
        uninstall(root, "a.b.C");
        assert!(w.changed(apps(root)), "uninstall");
    }
}
