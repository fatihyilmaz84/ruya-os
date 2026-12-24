//! The stop of a program (SIGTERM, SIGINT) taken by a thread, so that it ends in its own order (RUY-2243).

use std::io;

/// Runs `then` in a thread of its own at the first SIGTERM or SIGINT. The signals end the process no longer: `then`, or
/// whoever it tells, does. Call it before anything starts a thread, as an older thread would still take
/// the signal the old way. A program this one starts later has the signals blocked too.
/// Off Linux it does nothing.
#[cfg(target_os = "linux")]
pub fn on_stop(then: impl FnOnce() + Send + 'static) -> io::Result<()> {
    // SAFETY: plain libc calls on a sigset_t this function owns.
    let (set, blocked) = unsafe {
        let mut set: libc::sigset_t = std::mem::zeroed();
        libc::sigemptyset(&mut set);
        libc::sigaddset(&mut set, libc::SIGTERM);
        libc::sigaddset(&mut set, libc::SIGINT);
        let blocked = libc::pthread_sigmask(libc::SIG_BLOCK, &set, std::ptr::null_mut());
        (set, blocked)
    };
    if blocked != 0 {
        return Err(io::Error::from_raw_os_error(blocked));
    }
    let wait = move || {
        let mut signal = 0;
        // SAFETY: `set` is initialised and `signal` a valid out pointer.
        if unsafe { libc::sigwait(&set, &mut signal) } == 0 {
            then();
        }
    };
    let thread = std::thread::Builder::new().name("stop".to_owned());
    thread.spawn(wait).map(drop)
}

#[cfg(not(target_os = "linux"))]
pub fn on_stop(_then: impl FnOnce() + Send + 'static) -> io::Result<()> {
    Ok(())
}
