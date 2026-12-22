//! A service's side of a connection to one of its bus-less helpers (one request per connection):
//! ruya-gamedata's to `ruya-romfetch` (RUY-1418) and `ruya-romimport` (RUY-1384), ruya-library's
//! to `ruya-artvet` (RUY-2108). The exchange is behind [`Exchange`], so what is read from it is
//! tested on any host with a fake; [`Client`] is the Linux socket, which takes no descriptor back:
//! a message that came with one, or that the kernel cut, is an error.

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

/// The Linux connection: a socket of [`crate::connect`], its send and receive timeouts set.
#[cfg(target_os = "linux")]
pub struct Client(pub std::os::fd::OwnedFd);

#[cfg(target_os = "linux")]
impl Exchange for Client {
    fn send(&mut self, message: &[u8]) -> io::Result<()> {
        use std::os::fd::AsFd as _;
        crate::send(self.0.as_fd(), message)
    }

    fn receive(&mut self, max: usize) -> io::Result<Vec<u8>> {
        use std::os::fd::AsFd as _;
        let got = crate::receive(self.0.as_fd(), max, 0)?;
        if got.truncated || !got.fds.is_empty() {
            return Err(io::Error::other(
                "a message was cut or came with a descriptor",
            ));
        }
        Ok(got.data)
    }
}

/// Off Linux there is no helper, so no connection is ever made: this type has no value.
#[cfg(not(target_os = "linux"))]
pub enum Client {}

#[cfg(not(target_os = "linux"))]
impl Exchange for Client {
    fn send(&mut self, _message: &[u8]) -> io::Result<()> {
        match *self {}
    }
    fn receive(&mut self, _max: usize) -> io::Result<Vec<u8>> {
        match *self {}
    }
}
