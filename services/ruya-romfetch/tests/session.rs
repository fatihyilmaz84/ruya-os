//! A session over one HTTPS connection (ADR-048 A35 points 1 and 4, RUY-1442): the helper's steps
//! (`serve`) over the real client against a fake server that keeps its connections open, on
//! 127.0.0.1. The count of TLS handshakes is held here, so an upgrade of ureq cannot end the reuse
//! unseen.

mod https;

use std::collections::VecDeque;
use std::io::{self, Write};
use std::net::TcpListener;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use https::{accept, client, pki, read_head};
use ruya_romfetch::fetch::{Client, Fetch, FetchError, Timeouts};
use ruya_romfetch::serve::{serve, Helper, Served};
use ruya_romfetch::url::ALLOWED_HOSTS;
use ruya_romfetch_wire::reply::Refusal;
use ruya_romfetch_wire::SESSION_REQUESTS;
use ruya_seqpacket::serve::{Connection, Message, Session};
use ruya_systems::Systems;

const PEER: u32 = 977;

/// A server that keeps every connection open until the client closes it.
struct Server {
    port: u16,
    handshakes: Arc<AtomicUsize>,
    /// The paths asked, in order.
    asked: Arc<Mutex<Vec<String>>>,
}

/// Serve `answer(path)`: a status line and a body.
fn keep_alive(
    pki: &https::Pki,
    answer: impl Fn(&str) -> (&'static str, Vec<u8>) + Send + Sync + 'static,
) -> Server {
    let config = pki.server();
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
    let server = Server {
        port: listener.local_addr().unwrap().port(),
        handshakes: Arc::default(),
        asked: Arc::default(),
    };
    let (handshakes, asked) = (Arc::clone(&server.handshakes), Arc::clone(&server.asked));
    let answer = Arc::new(answer);
    thread::spawn(move || {
        while let Ok((tcp, _)) = listener.accept() {
            let (config, answer) = (Arc::clone(&config), Arc::clone(&answer));
            let (handshakes, asked) = (Arc::clone(&handshakes), Arc::clone(&asked));
            thread::spawn(move || {
                let mut tls = accept(&config, tcp);
                let mut first = true;
                while let Some(head) = read_head(&mut tls) {
                    if std::mem::take(&mut first) {
                        handshakes.fetch_add(1, Ordering::SeqCst);
                    }
                    let path = head.split(' ').nth(1).unwrap_or_default().to_owned();
                    let (status, body) = answer(&path);
                    asked.lock().unwrap().push(path);
                    let head = format!(
                        "HTTP/1.1 {status}\r\nContent-Length: {}\r\n\r\n",
                        body.len()
                    );
                    let _ = tls.write_all(&[head.as_bytes(), &body].concat());
                    let _ = tls.flush();
                }
            });
        }
    });
    server
}

/// The client, asked for the production host's URLs at the fake server's address.
struct AtServer(Client, u16);

impl Fetch for AtServer {
    fn budget(&self) -> Duration {
        self.0.budget()
    }
    fn get(&self, url: &str, cap: usize, within: Duration) -> Result<Vec<u8>, FetchError> {
        let host = format!("https://{}/", ALLOWED_HOSTS[0]);
        let path = url.strip_prefix(&host).expect("the one host");
        let url = format!("https://127.0.0.1:{}/{path}", self.1);
        self.0.get(&url, cap, within)
    }
}

/// The peer's side: its requests, then the end.
struct Requests(VecDeque<String>);

impl Connection for Requests {
    fn peer_uid(&self) -> Option<u32> {
        Some(PEER)
    }
    fn receive(&mut self, _max: usize) -> io::Result<Message> {
        Ok(Message {
            data: self.0.pop_front().unwrap_or_default().into_bytes(),
            ..Message::default()
        })
    }
    fn send(&mut self, _message: &[u8]) -> io::Result<()> {
        Ok(())
    }
}

impl Session for Requests {
    fn receive_within(&mut self, max: usize, _within: Duration) -> io::Result<Option<Message>> {
        self.receive(max).map(Some)
    }
}

/// What the helper served for a session of these titles' box art.
fn session(titles: impl Iterator<Item = String>, pki: &https::Pki, server: &Server) -> Vec<Served> {
    let systems = Systems::parse(
        "[[system]]\nid = \"psx\"\nname = \"P\"\nlibretro = \"Sony - PlayStation\"\ndat = \"redump\"\n",
    )
    .unwrap();
    let fetch = AtServer(client(pki, server.port, Timeouts::NAMED), server.port);
    // The session's own limits are serve.rs's tests: no time passes here.
    let now = Instant::now();
    let helper = Helper {
        peer: Some(PEER),
        systems: Some(&systems),
        fetch: &fetch,
        clock: &|| now,
    };
    let mut requests = Requests(titles.map(|t| format!("art psx boxart {t}\n")).collect());
    let mut served = Vec::new();
    serve(&mut requests, &helper, &mut |s| served.push(s.clone())).unwrap();
    served
}

fn png() -> Vec<u8> {
    use image::ImageEncoder;
    let mut out = Vec::new();
    image::codecs::png::PngEncoder::new(&mut out)
        .write_image(&[90; 40 * 30 * 3], 40, 30, image::ExtendedColorType::Rgb8)
        .unwrap();
    out
}

/// RUY-1442 criterion: 64 pictures, 404s and one symlink among them, are one TLS handshake.
#[test]
fn a_whole_session_is_one_handshake() {
    let (pki, image) = (pki(), png());
    let server = keep_alive(&pki, move |path| {
        let name = path.rsplit('/').next().unwrap();
        match name {
            "Game%200.png" => ("200 OK", b"Target.png".to_vec()),
            n if n.ends_with("9.png") => ("404 Not Found", b"404: Not Found".to_vec()),
            _ => ("200 OK", image.clone()),
        }
    });
    let titles = (0..SESSION_REQUESTS).map(|n| format!("Game {n}"));
    let served = session(titles, &pki, &server);
    assert_eq!(served.len(), SESSION_REQUESTS);
    let missing = served
        .iter()
        .filter(|s| {
            matches!(
                s,
                Served::Refused {
                    refusal: Refusal::NotFound,
                    ..
                }
            )
        })
        .count();
    let pictures = served.iter().filter(|s| matches!(s, Served::Webp { .. }));
    assert_eq!((pictures.count(), missing), (58, 6));
    let asked = server.asked.lock().unwrap();
    assert_eq!(
        asked.len(),
        SESSION_REQUESTS + 1,
        "and the symlink's target"
    );
    assert!(
        asked[1].ends_with("/Named_Boxarts/Target.png"),
        "{}",
        asked[1]
    );
    assert_eq!(server.handshakes.load(Ordering::SeqCst), 1);
}

/// A 404 whose body is longer than the client reads costs its connection, nothing else.
#[test]
fn a_long_404_only_costs_the_connection() {
    let pki = pki();
    let server = keep_alive(&pki, |_| ("404 Not Found", vec![b'x'; 5000]));
    let served = session(["A", "B"].map(str::to_owned).into_iter(), &pki, &server);
    let not_found = |s: &Served| {
        matches!(
            s,
            Served::Refused {
                refusal: Refusal::NotFound,
                ..
            }
        )
    };
    assert!(
        served.len() == 2 && served.iter().all(not_found),
        "{served:?}"
    );
    assert_eq!(server.handshakes.load(Ordering::SeqCst), 2);
}
