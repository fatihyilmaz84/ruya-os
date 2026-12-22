//! The helper's steps, and the real client against the real helper over a pair of queues: what one
//! side sends is what the other reads (ADR-063 point 3, RUY-2108).

use std::io;
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};

use image::ImageEncoder as _;
use ruya_artvet::{describe, serve, Served};
use ruya_artvet_wire::client::{ask, NoPicture, Why, TOTAL, WAIT};
use ruya_artvet_wire::{Refusal, Request};
use ruya_play_art::Role;
use ruya_seqpacket::body::CHUNK;
use ruya_seqpacket::client::Exchange;
use ruya_seqpacket::serve::{Connection, Message};

const PEER: u32 = 977;
const ICON: Role = Role::FlatpakIcon;

/// A PNG of `side` x `side` that does not compress, so a large one takes several chunks.
fn png(side: u32) -> Vec<u8> {
    let mut seed = 1u32;
    let px: Vec<u8> = (0..side * side * 3)
        .map(|_| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 24) as u8
        })
        .collect();
    let mut out = Vec::new();
    image::codecs::png::PngEncoder::new(&mut out)
        .write_image(&px, side, side, image::ExtendedColorType::Rgb8)
        .unwrap();
    out
}

/// What a client sends, given beforehand; the answers are kept.
struct Script {
    uid: Option<u32>,
    messages: std::vec::IntoIter<Message>,
    read: usize,
    sent: Vec<Vec<u8>>,
}

fn script(uid: Option<u32>, messages: Vec<Message>) -> Script {
    Script {
        uid,
        messages: messages.into_iter(),
        read: 0,
        sent: Vec::new(),
    }
}

fn plain(data: &[u8]) -> Message {
    Message {
        data: data.to_vec(),
        ..Message::default()
    }
}

impl Connection for Script {
    fn peer_uid(&self) -> Option<u32> {
        self.uid
    }
    fn receive(&mut self, max: usize) -> io::Result<Message> {
        self.read += 1;
        let mut m = self.messages.next().unwrap_or_default();
        m.truncated |= m.data.len() > max;
        Ok(m)
    }
    fn send(&mut self, message: &[u8]) -> io::Result<()> {
        self.sent.push(message.to_vec());
        Ok(())
    }
}

#[test]
fn a_peer_that_is_not_the_library_is_refused_before_anything_is_read() {
    for uid in [Some(0), Some(1000), None] {
        let mut c = script(uid, vec![plain(b"flatpak-icon 3\n"), plain(b"abc")]);
        let served = serve(&mut c, Some(PEER)).unwrap();
        assert_eq!(c.sent, [b"error not-the-peer\n".to_vec()], "{uid:?}");
        assert_eq!(c.read, 0, "{uid:?}: nothing is read");
        assert_eq!(describe(&served), "refused: not-the-peer");
    }
    // No ruya-library user on this system: nobody is the peer.
    let mut c = script(Some(PEER), vec![]);
    serve(&mut c, None).unwrap();
    assert_eq!(c.sent, [b"error not-the-peer\n".to_vec()]);
}

#[test]
fn a_request_off_the_wire_is_refused_before_a_byte_of_the_source() {
    let over = format!("flatpak-icon {}\n", ICON.limits().max_bytes + 1);
    let with_fd = Message {
        fds: 1,
        ..plain(b"flatpak-icon 3\n")
    };
    for request in [
        plain(over.as_bytes()),
        plain(b"steam-cover 3\n"),
        plain(b"/var/lib/flatpak 3\n"),
        plain(&[b'x'; 100]),
        plain(b""),
        with_fd,
    ] {
        let what = format!("{request:?}");
        let mut c = script(Some(PEER), vec![request, plain(b"abc")]);
        serve(&mut c, Some(PEER)).unwrap();
        assert_eq!(c.sent, [b"error bad-request\n".to_vec()], "{what}");
        assert_eq!(c.read, 1, "{what}");
    }
}

#[test]
fn a_source_off_its_length_or_with_a_descriptor_is_refused() {
    let with_fd = Message {
        fds: 1,
        ..plain(b"abc")
    };
    for source in [
        vec![plain(b"abcd")],
        vec![plain(b"ab")],
        vec![plain(b"ab"), plain(b"cd")],
        vec![with_fd],
    ] {
        let mut messages = vec![plain(b"flatpak-icon 3\n")];
        messages.extend(source);
        let mut c = script(Some(PEER), messages);
        let served = serve(&mut c, Some(PEER)).unwrap();
        assert_eq!(
            c.sent,
            [b"ready\n".to_vec(), b"error bad-request\n".to_vec()]
        );
        assert!(describe(&served).starts_with("flatpak-icon: 3 bytes refused: bad-request ("));
    }
}

/// One end of a connection.
struct End {
    to: Sender<Vec<u8>>,
    from: Receiver<Vec<u8>>,
}

impl End {
    fn pair() -> (End, End) {
        let (to_helper, helper_from) = channel();
        let (to_client, client_from) = channel();
        let client = End {
            to: to_helper,
            from: client_from,
        };
        let helper = End {
            to: to_client,
            from: helper_from,
        };
        (client, helper)
    }

    fn put(&self, message: &[u8]) -> io::Result<()> {
        let gone = |_| io::Error::from(io::ErrorKind::BrokenPipe);
        self.to.send(message.to_vec()).map_err(gone)
    }

    /// The next message, an empty one when the other end is closed; an error, never a hang, when
    /// both ends wait for each other.
    fn take(&self, max: usize) -> io::Result<Vec<u8>> {
        let mut m = match self.from.recv_timeout(WAIT) {
            Ok(m) => m,
            Err(RecvTimeoutError::Disconnected) => Vec::new(),
            Err(RecvTimeoutError::Timeout) => return Err(io::ErrorKind::TimedOut.into()),
        };
        m.truncate(max + 1);
        Ok(m)
    }
}

impl Exchange for End {
    fn send(&mut self, message: &[u8]) -> io::Result<()> {
        self.put(message)
    }
    fn receive(&mut self, max: usize) -> io::Result<Vec<u8>> {
        self.take(max)
    }
}

impl Connection for End {
    fn peer_uid(&self) -> Option<u32> {
        Some(PEER)
    }
    fn receive(&mut self, max: usize) -> io::Result<Message> {
        let data = self.take(max)?;
        let truncated = data.len() > max;
        Ok(Message {
            data,
            fds: 0,
            truncated,
        })
    }
    fn send(&mut self, message: &[u8]) -> io::Result<()> {
        self.put(message)
    }
}

/// The client's answer and what the helper says it did.
fn exchange(source: &[u8], peer: u32) -> (Result<Vec<u8>, NoPicture>, Served) {
    let (client, mut helper) = End::pair();
    let served = std::thread::spawn(move || serve(&mut helper, Some(peer)).unwrap());
    let got = ask(|| Ok(client), ICON, source, TOTAL);
    (got, served.join().unwrap())
}

#[test]
fn the_client_and_the_helper_make_a_webp_of_an_icon() {
    let source = png(256);
    assert!(source.len() > 2 * CHUNK, "several chunks");
    let (got, served) = exchange(&source, PEER);
    let webp = got.expect("a WebP");
    assert_eq!(webp, ruya_play_art::vet_role(ICON, &source).unwrap());
    assert_eq!(
        describe(&served),
        format!(
            "flatpak-icon: {} bytes to a webp of {} bytes",
            source.len(),
            webp.len()
        )
    );
}

#[test]
fn a_picture_the_vetting_refuses_is_refused_and_another_peer_is_unreachable() {
    let (got, served) = exchange(&png(64), PEER);
    assert!(matches!(
        got,
        Err(NoPicture::Refused(Why::Word(Refusal::BadImage)))
    ));
    let Served::Refused {
        request, detail, ..
    } = served
    else {
        panic!("refused")
    };
    assert_eq!(detail, ruya_play_art::codes::TOO_SMALL);
    assert_eq!(request.map(|r: Request| r.role), Some(ICON));

    let (got, _) = exchange(&png(128), PEER + 1);
    assert!(matches!(
        got,
        Err(NoPicture::Unreachable(Why::Word(Refusal::NotThePeer)))
    ));
}
