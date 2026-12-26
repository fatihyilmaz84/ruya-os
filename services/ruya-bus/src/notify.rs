//! `sd_notify` without libsystemd, for a service whose unit is `Type=notify`: `READY=1` once what
//! the units ordered after it need is there (ruya-inputd: the navigation keyboard; ruya-store: the
//! installed apps' sandbox floors), and `WATCHDOG=1` from an event loop (ruya-inputd, 06-input.md
//! §8.1, so a hung loop is restarted).

use std::time::Duration;

/// How often to ping: a sixth of `WATCHDOG_USEC`. While a device is slow to resume, every process
/// stands still and systemd's clock runs, so a wake may take the timeout less one interval before a
/// healthy service is killed: five sixths of it here, half with the interval sd_watchdog_enabled(3)
/// advises. The shell has the same rule (`shell/src/system/SystemdWatchdog`).
pub fn watchdog_interval(usec: Option<&str>) -> Option<Duration> {
    let usec: u64 = usec?.trim().parse().ok()?;
    (usec > 0).then(|| Duration::from_micros(usec / 6))
}

pub struct Notifier {
    #[cfg(target_os = "linux")]
    target: Option<(
        std::os::unix::net::UnixDatagram,
        std::os::unix::net::SocketAddr,
    )>,
}

impl Notifier {
    /// From `NOTIFY_SOCKET`; a no-op when it is unset (run by hand, `--session`).
    pub fn from_env() -> Notifier {
        #[cfg(target_os = "linux")]
        {
            use std::os::linux::net::SocketAddrExt;
            use std::os::unix::net::{SocketAddr, UnixDatagram};
            let target = std::env::var("NOTIFY_SOCKET").ok().and_then(|path| {
                let addr = match path.strip_prefix('@') {
                    Some(name) => SocketAddr::from_abstract_name(name.as_bytes()).ok()?,
                    None => SocketAddr::from_pathname(&path).ok()?,
                };
                Some((UnixDatagram::unbound().ok()?, addr))
            });
            Notifier { target }
        }
        #[cfg(not(target_os = "linux"))]
        Notifier {}
    }

    pub fn send(&self, state: &str) {
        #[cfg(target_os = "linux")]
        if let Some((socket, addr)) = &self.target {
            if let Err(err) = socket.send_to_addr(state.as_bytes(), addr) {
                eprintln!("sd_notify {state} failed: {err}");
            }
        }
        #[cfg(not(target_os = "linux"))]
        let _ = state;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_watchdog_is_pinged_at_a_sixth_of_its_timeout() {
        assert_eq!(
            watchdog_interval(Some("30000000")),
            Some(Duration::from_secs(5))
        );
        assert_eq!(watchdog_interval(Some("0")), None);
        assert_eq!(watchdog_interval(Some("x")), None);
        assert_eq!(watchdog_interval(None), None);
    }
}
