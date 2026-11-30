//! The connection of a socket-activated helper (ADR-022 build decision 4's pattern: a socket unit
//! with `Accept=yes` and `ListenSequentialPacket=`, the helper's `StandardInput=socket`): one
//! copy of what every such helper does on it (RUY-1309). [`peer_uid`] is the `SO_PEERCRED` uid
//! the helper checks before it reads anything, [`receive`] reads one message and the descriptors
//! that came with it (`SCM_RIGHTS`, close-on-exec), [`send`] sends one message whole. The wire
//! of each helper stays its own; its decoder's error is the one [`WireError`].
//!
//! Users: `ruya-platform-identify` (the caller's pidfd), `ruya-romimport` (the drive's and the
//! staging folder's descriptors).

/// A message that is not on a helper's wire grammar (for the log): the rule it breaks.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WireError(pub &'static str);

impl std::fmt::Display for WireError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.0)
    }
}

impl std::error::Error for WireError {}

#[cfg(target_os = "linux")]
pub use linux::{peer_uid, receive, send, Received};

#[cfg(target_os = "linux")]
mod linux {
    use std::io::{self, IoSliceMut};
    use std::mem::MaybeUninit;
    use std::os::fd::{BorrowedFd, OwnedFd};

    use rustix::net::sockopt::socket_peercred;
    use rustix::net::{
        recvmsg, RecvAncillaryBuffer, RecvAncillaryMessage, RecvFlags, ReturnFlags, SendFlags,
    };

    /// One message as the socket gave it.
    #[derive(Debug)]
    pub struct Received {
        /// At most the `max_len` asked for, plus one byte when the message was longer.
        pub data: Vec<u8>,
        /// The descriptors that came with it (close-on-exec), at most `max_fds`.
        pub fds: Vec<OwnedFd>,
        /// The kernel cut the data or the descriptors short (`MSG_TRUNC`, `MSG_CTRUNC`).
        pub truncated: bool,
    }

    /// The peer's uid (`SO_PEERCRED`), `None` when it cannot be read.
    pub fn peer_uid(fd: BorrowedFd<'_>) -> Option<u32> {
        socket_peercred(fd).ok().map(|cred| cred.uid.as_raw())
    }

    /// One message of at most `max_len` bytes with at most `max_fds` descriptors. One byte more
    /// than `max_len` is read, so a longer message is seen (and the caller refuses it); room for
    /// more descriptors than `max_fds` is the caller's to ask for, so one too many is seen too.
    pub fn receive(fd: BorrowedFd<'_>, max_len: usize, max_fds: usize) -> io::Result<Received> {
        let mut data = vec![0u8; max_len + 1];
        let mut space = vec![MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(max_fds))];
        let mut control = RecvAncillaryBuffer::new(&mut space);
        let msg = recvmsg(
            fd,
            &mut [IoSliceMut::new(&mut data)],
            &mut control,
            RecvFlags::CMSG_CLOEXEC,
        )?;
        let mut fds = Vec::new();
        for message in control.drain() {
            if let RecvAncillaryMessage::ScmRights(passed) = message {
                fds.extend(passed);
            }
        }
        data.truncate(msg.bytes.min(max_len + 1));
        Ok(Received {
            data,
            fds,
            truncated: msg
                .flags
                .intersects(ReturnFlags::TRUNC | ReturnFlags::CTRUNC),
        })
    }

    /// Send `message` as one message, whole (a cut one is an error), without `SIGPIPE`.
    pub fn send(fd: BorrowedFd<'_>, message: &[u8]) -> io::Result<()> {
        if rustix::net::send(fd, message, SendFlags::NOSIGNAL)? != message.len() {
            return Err(io::Error::new(
                io::ErrorKind::WriteZero,
                "the message was cut",
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_wire_error_shows_its_rule() {
        assert_eq!(
            WireError("bytes after the end").to_string(),
            "bytes after the end"
        );
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn a_message_and_its_descriptors_arrive_and_a_longer_one_is_seen() {
        use rustix::net::{
            sendmsg, socketpair, AddressFamily, SendAncillaryBuffer, SendAncillaryMessage,
            SendFlags, SocketFlags, SocketType,
        };
        use std::io::IoSlice;
        use std::mem::MaybeUninit;
        use std::os::fd::AsFd;
        let (a, b) = socketpair(
            AddressFamily::UNIX,
            SocketType::SEQPACKET,
            SocketFlags::CLOEXEC,
            None,
        )
        .expect("pair");
        let file = std::fs::File::open("/").expect("a folder");
        let fds = [file.as_fd(), file.as_fd()];
        let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(2))];
        let mut control = SendAncillaryBuffer::new(&mut space);
        assert!(control.push(SendAncillaryMessage::ScmRights(&fds)));
        sendmsg(
            &a,
            &[IoSlice::new(&[1, 1])],
            &mut control,
            SendFlags::empty(),
        )
        .expect("send");
        let got = receive(b.as_fd(), 2, 4).expect("receive");
        assert_eq!(
            (got.data.as_slice(), got.fds.len(), got.truncated),
            (&[1u8, 1][..], 2, false)
        );
        send(a.as_fd(), &[1, 2, 3]).expect("send");
        let got = receive(b.as_fd(), 2, 4).expect("receive");
        assert_eq!(
            got.data,
            [1, 2, 3],
            "one byte past the length shows it is longer"
        );
        assert!(
            peer_uid(b.as_fd()).is_some(),
            "a socketpair has credentials"
        );
    }
}
