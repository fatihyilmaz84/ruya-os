//! A helper's side of the connection its socket unit accepted (`Accept=yes`,
//! `StandardInput=socket`), for a helper that is sent bytes and no descriptor (`ruya-romfetch`,
//! `ruya-artvet`). The steps run over an injected [`Connection`], so each is tested on any host;
//! [`Stdin`] is the Linux socket.

use std::io;
use std::time::Duration;

/// One message as the socket gave it.
#[derive(Debug, Default)]
pub struct Message {
    pub data: Vec<u8>,
    /// How many descriptors came with it (these helpers take none; they are closed).
    pub fds: usize,
    /// The kernel cut the data or the descriptors short (`MSG_TRUNC`, `MSG_CTRUNC`).
    pub truncated: bool,
}

impl Message {
    /// The bytes, `None` for a message that was cut or came with a descriptor.
    pub fn plain(self) -> Option<Vec<u8>> {
        (!self.truncated && self.fds == 0).then_some(self.data)
    }
}

/// The descriptors are counted and closed here.
#[cfg(target_os = "linux")]
impl From<crate::Received> for Message {
    fn from(got: crate::Received) -> Message {
        Message {
            data: got.data,
            fds: got.fds.len(),
            truncated: got.truncated,
        }
    }
}

/// The accepted connection.
pub trait Connection {
    /// The peer's uid (`SO_PEERCRED`), `None` when it cannot be read.
    fn peer_uid(&self) -> Option<u32>;
    /// One message of at most `max` bytes (one more is seen as `truncated`).
    fn receive(&mut self, max: usize) -> io::Result<Message>;
    fn send(&mut self, message: &[u8]) -> io::Result<()>;

    /// True when the peer is the user with uid `peer`; never when either is unknown. Root is no
    /// exception: it is refused unless it is that user.
    fn peer_is(&self, peer: Option<u32>) -> bool {
        let uid = self.peer_uid();
        uid.is_some() && uid == peer
    }

    /// Send a header, then the body in its chunks ([`crate::body`]).
    fn send_with_body(&mut self, header: &[u8], body: &[u8]) -> io::Result<()> {
        self.send(header)?;
        for chunk in crate::body::chunks(body) {
            self.send(chunk)?;
        }
        Ok(())
    }
}

/// A connection that carries several requests, one after the other (`ruya-romfetch`'s session).
pub trait Session: Connection {
    /// [`Connection::receive`], waiting at most `within`: `None` when nothing came in that time.
    /// The end of the connection is a message without a byte.
    fn receive_within(&mut self, max: usize, within: Duration) -> io::Result<Option<Message>>;
}

/// The connection on standard input.
#[cfg(target_os = "linux")]
#[derive(Default)]
pub struct Stdin(());

#[cfg(target_os = "linux")]
impl Connection for Stdin {
    fn peer_uid(&self) -> Option<u32> {
        use std::os::fd::AsFd as _;
        crate::peer_uid(io::stdin().as_fd())
    }

    fn receive(&mut self, max: usize) -> io::Result<Message> {
        use std::os::fd::AsFd as _;
        // Room for one descriptor, so a message that brings any is seen.
        crate::receive(io::stdin().as_fd(), max, 1).map(Message::from)
    }

    fn send(&mut self, message: &[u8]) -> io::Result<()> {
        use std::os::fd::AsFd as _;
        crate::send(io::stdin().as_fd(), message)
    }
}

#[cfg(target_os = "linux")]
impl Session for Stdin {
    fn receive_within(&mut self, max: usize, within: Duration) -> io::Result<Option<Message>> {
        use std::os::fd::AsFd as _;
        let got = crate::receive_within(io::stdin().as_fd(), max, 1, within)?;
        Ok(got.map(Message::from))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Peer(Option<u32>, Vec<Vec<u8>>);

    impl Connection for Peer {
        fn peer_uid(&self) -> Option<u32> {
            self.0
        }
        fn receive(&mut self, _max: usize) -> io::Result<Message> {
            Ok(Message::default())
        }
        fn send(&mut self, message: &[u8]) -> io::Result<()> {
            self.1.push(message.to_vec());
            Ok(())
        }
    }

    #[test]
    fn only_the_one_user_is_the_peer_and_nobody_when_a_uid_is_unknown() {
        assert!(Peer(Some(977), vec![]).peer_is(Some(977)));
        for (uid, peer) in [
            (Some(0), Some(977)),
            (Some(1000), Some(977)),
            (None, Some(977)),
            (Some(977), None),
            (None, None),
        ] {
            assert!(!Peer(uid, vec![]).peer_is(peer), "{uid:?} {peer:?}");
        }
    }

    #[test]
    fn a_message_that_was_cut_or_brought_a_descriptor_is_not_plain() {
        let message = |fds, truncated| Message {
            data: vec![1],
            fds,
            truncated,
        };
        assert_eq!(message(0, false).plain(), Some(vec![1]));
        assert_eq!(message(1, false).plain(), None);
        assert_eq!(message(0, true).plain(), None);
    }

    #[test]
    fn a_reply_is_its_header_and_then_the_chunks() {
        let mut c = Peer(None, vec![]);
        let body = vec![7; crate::body::CHUNK + 1];
        c.send_with_body(b"ok\n", &body).unwrap();
        assert_eq!(c.1.len(), 3);
        assert_eq!(c.1[0], b"ok\n");
        assert_eq!(c.1[1..].concat(), body);
    }
}
