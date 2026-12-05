//! A connection to one of the service's bus-less helpers (`SOCK_SEQPACKET`, one request per
//! connection): the ROM fetch helper `ruya-romfetch` (`fetch.rs`, RUY-1418) and the ROM import
//! helper `ruya-romimport` (`import.rs`, RUY-1384). The exchange is behind [`Exchange`], so what is
//! read from it is tested on any host with a fake; [`Connection`] is the Linux socket
//! (`ruya_seqpacket`), which takes no descriptor back: a message that came with one, or that the
//! kernel cut, is an error.

use std::io;

/// One connection to a helper.
pub trait Exchange {
    /// Send one message whole.
    fn send(&mut self, message: &[u8]) -> io::Result<()>;
    /// One message of at most `max` bytes (one byte more when it was longer, so the wire refuses
    /// it); an empty one when the helper closed the connection. A message that came with a
    /// descriptor, or was cut by the kernel, is an error.
    fn receive(&mut self, max: usize) -> io::Result<Vec<u8>>;
}

/// The Linux connection: a socket of `ruya_seqpacket::connect`, its send and receive timeouts set.
#[cfg(target_os = "linux")]
pub struct Connection(pub std::os::fd::OwnedFd);

#[cfg(target_os = "linux")]
impl Exchange for Connection {
    fn send(&mut self, message: &[u8]) -> io::Result<()> {
        use std::os::fd::AsFd as _;
        ruya_seqpacket::send(self.0.as_fd(), message)
    }

    fn receive(&mut self, max: usize) -> io::Result<Vec<u8>> {
        use std::os::fd::AsFd as _;
        let got = ruya_seqpacket::receive(self.0.as_fd(), max, 0)?;
        if got.truncated || !got.fds.is_empty() {
            return Err(io::Error::other(
                "a message was cut or came with a descriptor",
            ));
        }
        Ok(got.data)
    }
}
