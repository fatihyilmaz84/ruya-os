//! The bus adapter takes the door's fd only (RUY-1831): a service's `dbus.rs` names `OwnedFd` only
//! as the bus's `zbus::zvariant::OwnedFd` in a reply type (never `OwnedFd::from`, `::new`,
//! `from_raw_fd`), so an fd the fd rule has not passed has no way in by a line there. The
//! conversion is `From<ViewFd>` (`open.rs`). A source read, host and Linux alike (the interface is
//! Linux only). Every service that hands out fds calls [`assert_only_view_fds`] from a test.

/// Panics when `source`, the text of a service's `dbus.rs` up to its `mod tests`, has no
/// `zbus::zvariant::OwnedFd` reply type or builds an fd by another route than the door's `ViewFd`.
pub fn assert_only_view_fds(source: &str) {
    let code = source.split("\n#[cfg(test)]\nmod tests {").next().unwrap();
    assert!(
        code.contains("zbus::zvariant::OwnedFd"),
        "the reply types moved: update this test"
    );
    assert_eq!(raw_fd_lines(code), Vec::<String>::new());
}

/// The lines of `source` that build an fd by a route other than the door's `ViewFd`.
fn raw_fd_lines(source: &str) -> Vec<String> {
    source
        .lines()
        .filter(|l| !l.trim_start().starts_with("//"))
        .filter(|l| {
            let mut rest = *l;
            let mut raw = l.contains("from_raw_fd") || l.contains("FromRawFd");
            while let Some(at) = rest.find("OwnedFd") {
                let (before, after) = rest.split_at(at);
                let after = &after["OwnedFd".len()..];
                raw |= !before.ends_with("zvariant::") || after.starts_with("::");
                rest = after;
            }
            raw
        })
        .map(|l| l.trim().to_owned())
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_scan_sees_a_raw_fd() {
        for line in [
            "zbus::zvariant::OwnedFd::from(fd)",
            "std::os::fd::OwnedFd::from(file)",
            "let fd = unsafe { OwnedFd::from_raw_fd(3) };",
            "use std::os::fd::FromRawFd;",
            "fn f() -> Vec<OwnedFd> {",
        ] {
            assert_eq!(raw_fd_lines(line).len(), 1, "{line}");
        }
        for line in [
            "fn f() -> (String, Vec<zbus::zvariant::OwnedFd>) {",
            "// OwnedFd::from(fd) in a comment",
            "fds.into_iter().map(Into::into).collect(),",
        ] {
            assert!(raw_fd_lines(line).is_empty(), "{line}");
        }
    }

    const REPLY: &str = "fn f() -> Vec<zbus::zvariant::OwnedFd> {}\n";

    #[test]
    fn a_reply_of_view_fds_passes_and_its_tests_are_not_read() {
        assert_only_view_fds(&format!(
            "{REPLY}\n#[cfg(test)]\nmod tests {{\n    use std::os::fd::OwnedFd;\n}}\n"
        ));
    }

    #[test]
    #[should_panic(expected = "OwnedFd::from(file)")]
    fn a_raw_fd_in_an_adapter_fails() {
        assert_only_view_fds(&format!("{REPLY}let fd = OwnedFd::from(file);\n"));
    }

    #[test]
    #[should_panic(expected = "the reply types moved")]
    fn an_adapter_without_the_reply_type_fails() {
        assert_only_view_fds("fn f() {}\n");
    }
}
