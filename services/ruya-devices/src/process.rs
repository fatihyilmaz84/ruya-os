//! The service process itself: it takes an admin's PIN on its way to Profiles1 (`Storage.Format`,
//! RUY-56), so it writes no core dump, and no other program of its user reads its memory.

use std::io;

/// Makes this process non-dumpable, as `ruya-profiles` does. The programs it starts are dumpable again
/// (`execve`); they never see a PIN. A no-op off Linux.
pub fn refuse_peer_access() -> io::Result<()> {
    #[cfg(target_os = "linux")]
    {
        use rustix::process::{set_dumpable_behavior, DumpableBehavior};
        set_dumpable_behavior(DumpableBehavior::NotDumpable)?;
    }
    Ok(())
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;
    use rustix::process::{dumpable_behavior, DumpableBehavior};

    #[test]
    fn the_process_is_not_dumpable_after_it() {
        refuse_peer_access().unwrap();
        assert_eq!(dumpable_behavior().unwrap(), DumpableBehavior::NotDumpable);
    }
}
