//! The HTTPS client against a fake server (RUY-1423 criterion 1, ADR-048 A14.6): an in-process
//! rustls server on 127.0.0.1 with a certificate of a CA made at run time (rcgen; no key material
//! is committed), so every rule of `fetch::Client::get` is held on any host: a body within its
//! cap and exactly its length, any 3xx, an off-list host, `http://` and any Content-Encoding
//! refused, the connect and receive timeouts, and a certificate the roots do not trust.

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::mpsc;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use rcgen::{BasicConstraints, CertificateParams, IsCa, Issuer, KeyPair};
use rustls::{ServerConfig, ServerConnection, StreamOwned};
use rustls_pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use ruya_romfetch::fetch::{provider, Client, Endpoint, Fetch, FetchError, Timeouts};

const CAP: usize = 4096;

/// Short timeouts, so a timeout test takes a second.
const QUICK: Timeouts = Timeouts {
    connect: Duration::from_millis(700),
    receive_response: Duration::from_millis(700),
    receive_body: Duration::from_millis(700),
    global: Duration::from_secs(5),
};

/// A CA and a server certificate for 127.0.0.1 signed by it.
struct Pki {
    root: CertificateDer<'static>,
    chain: Vec<CertificateDer<'static>>,
    key: PrivatePkcs8KeyDer<'static>,
}

fn pki() -> Pki {
    let ca_key = KeyPair::generate().expect("a CA key");
    let mut ca = CertificateParams::new(Vec::<String>::new()).expect("CA params");
    ca.is_ca = IsCa::Ca(BasicConstraints::Unconstrained);
    let root = ca.self_signed(&ca_key).expect("the CA").der().clone();
    let issuer = Issuer::new(ca, ca_key);
    let key = KeyPair::generate().expect("a server key");
    let leaf = CertificateParams::new(vec!["127.0.0.1".to_owned()])
        .expect("server params")
        .signed_by(&key, &issuer)
        .expect("the server certificate");
    Pki {
        root,
        chain: vec![leaf.der().clone()],
        key: PrivatePkcs8KeyDer::from(key.serialize_der()),
    }
}

type Tls = StreamOwned<ServerConnection, TcpStream>;

/// One TLS connection on 127.0.0.1: the request's head is read and sent back on the channel,
/// then `answer` writes what it wants and the connection is closed (with close_notify).
fn serve_once(
    pki: &Pki,
    answer: impl FnOnce(&mut Tls) + Send + 'static,
) -> (u16, mpsc::Receiver<String>) {
    let config = ServerConfig::builder_with_provider(provider())
        .with_safe_default_protocol_versions()
        .expect("protocol versions")
        .with_no_client_auth()
        .with_single_cert(pki.chain.clone(), PrivateKeyDer::Pkcs8(pki.key.clone_key()))
        .expect("server config");
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
    let port = listener.local_addr().unwrap().port();
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        let Ok((tcp, _)) = listener.accept() else {
            return;
        };
        let conn = ServerConnection::new(Arc::new(config)).expect("server connection");
        let mut tls = StreamOwned::new(conn, tcp);
        let mut head = Vec::new();
        let mut byte = [0u8; 1];
        while !head.ends_with(b"\r\n\r\n") {
            match tls.read(&mut byte) {
                Ok(1) => head.push(byte[0]),
                _ => return,
            }
        }
        let _ = tx.send(String::from_utf8_lossy(&head).into_owned());
        answer(&mut tls);
        tls.conn.send_close_notify();
        let _ = tls.flush();
    });
    (port, rx)
}

fn client(pki: &Pki, port: u16, timeouts: Timeouts) -> Client {
    Client::new(
        Endpoint {
            hosts: vec!["127.0.0.1".into()],
            port,
            roots: vec![pki.root.clone()],
        },
        timeouts,
    )
}

fn url(port: u16) -> String {
    format!("https://127.0.0.1:{port}/libretro/x.dat")
}

/// A server that answers `response` (raw bytes) and the client's result.
fn get_with(response: Vec<u8>) -> Result<Vec<u8>, FetchError> {
    let pki = pki();
    let (port, _) = serve_once(&pki, move |tls| {
        let _ = tls.write_all(&response);
    });
    client(&pki, port, QUICK).get(&url(port), CAP, QUICK.global)
}

fn head(status: &str, headers: &str) -> String {
    format!("HTTP/1.1 {status}\r\n{headers}Connection: close\r\n\r\n")
}

#[test]
fn a_200_with_its_length_is_the_body_and_the_request_asks_for_identity() {
    let pki = pki();
    let (port, heads) = serve_once(&pki, |tls| {
        let _ = tls.write_all(head("200 OK", "Content-Length: 5\r\n").as_bytes());
        let _ = tls.write_all(b"hello");
    });
    let body = client(&pki, port, QUICK).get(&url(port), CAP, QUICK.global);
    assert_eq!(body, Ok(b"hello".to_vec()));
    let request = heads.recv().unwrap().to_ascii_lowercase();
    assert!(
        request.starts_with("get /libretro/x.dat http/1.1\r\n"),
        "{request}"
    );
    assert!(
        request.contains("\r\naccept-encoding: identity\r\n"),
        "{request}"
    );
    assert!(
        request.contains("\r\nuser-agent: ruyaos-romfetch\r\n"),
        "{request}"
    );
    // A chunked body to its last chunk is a body too.
    let chunked =
        head("200 OK", "Transfer-Encoding: chunked\r\n") + "3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n";
    assert_eq!(get_with(chunked.into_bytes()), Ok(b"abcde".to_vec()));
}

#[test]
fn any_redirect_is_refused_and_never_followed() {
    for status in [
        "301 Moved Permanently",
        "302 Found",
        "303 See Other",
        "307 Temporary Redirect",
        "308 Permanent Redirect",
    ] {
        let pki = pki();
        let (port, _) = serve_once(&pki, move |tls| {
            let location = "Location: https://127.0.0.1:1/elsewhere\r\nContent-Length: 0\r\n";
            let _ = tls.write_all(head(status, location).as_bytes());
        });
        let code: u16 = status[..3].parse().unwrap();
        assert_eq!(
            client(&pki, port, QUICK).get(&url(port), CAP, QUICK.global),
            Err(FetchError::Redirect(code)),
            "{status}"
        );
    }
}

#[test]
fn a_404_is_not_found_and_another_status_is_refused() {
    assert_eq!(
        get_with(head("404 Not Found", "Content-Length: 0\r\n").into_bytes()),
        Err(FetchError::NotFound)
    );
    for (status, code) in [
        ("500 Internal Server Error", 500),
        ("204 No Content", 204),
        ("403 Forbidden", 403),
    ] {
        assert_eq!(
            get_with(head(status, "Content-Length: 0\r\n").into_bytes()),
            Err(FetchError::Status(code)),
            "{status}"
        );
    }
}

#[test]
fn an_off_list_host_or_port_and_http_are_refused_before_any_connection() {
    let pki = pki();
    // A listener that fails the test if anything connects.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let port = listener.local_addr().unwrap().port();
    let c = client(&pki, port, QUICK);
    for (u, want) in [
        (format!("https://example.org:{port}/x"), FetchError::OffList),
        (format!("https://localhost:{port}/x"), FetchError::OffList),
        (
            "https://raw.githubusercontent.com/x".to_owned(),
            FetchError::OffList,
        ),
        (
            format!("https://127.0.0.1:{}/x", port.wrapping_add(1)),
            FetchError::OffList,
        ),
        ("https://127.0.0.1/x".to_owned(), FetchError::OffList),
        (
            format!("https://user@127.0.0.1:{port}/x"),
            FetchError::OffList,
        ),
        (format!("http://127.0.0.1:{port}/x"), FetchError::NotHttps),
        (format!("ftp://127.0.0.1:{port}/x"), FetchError::NotHttps),
        ("not a url".to_owned(), FetchError::OffList),
    ] {
        assert_eq!(c.get(&u, CAP, QUICK.global), Err(want), "{u}");
    }
    assert!(listener.accept().is_err(), "nothing connected");
}

#[test]
fn any_content_encoding_is_refused() {
    for encoding in ["gzip", "br", "deflate", "identity"] {
        let response = head(
            "200 OK",
            &format!("Content-Encoding: {encoding}\r\nContent-Length: 3\r\n"),
        ) + "abc";
        assert_eq!(
            get_with(response.into_bytes()),
            Err(FetchError::ContentEncoding),
            "{encoding}"
        );
    }
}

#[test]
fn an_oversize_body_is_refused_declared_or_streamed() {
    // Declared: refused from the header, the body is not read.
    let declared = head("200 OK", &format!("Content-Length: {}\r\n", CAP + 1));
    assert_eq!(get_with(declared.into_bytes()), Err(FetchError::TooLarge));
    // Streamed: a chunked body one byte past the cap.
    let mut streamed = head("200 OK", "Transfer-Encoding: chunked\r\n").into_bytes();
    streamed.extend(format!("{:x}\r\n", CAP + 1).bytes());
    streamed.extend(vec![b'x'; CAP + 1]);
    streamed.extend(b"\r\n0\r\n\r\n");
    assert_eq!(get_with(streamed), Err(FetchError::TooLarge));
    // Exactly the cap is a body.
    let mut at_cap = head("200 OK", &format!("Content-Length: {CAP}\r\n")).into_bytes();
    at_cap.extend(vec![b'x'; CAP]);
    assert_eq!(get_with(at_cap).map(|b| b.len()), Ok(CAP));
}

#[test]
fn a_body_shorter_than_declared_or_without_its_last_chunk_is_refused() {
    let mut short = head("200 OK", "Content-Length: 100\r\n").into_bytes();
    short.extend(vec![b'x'; 50]);
    assert_eq!(get_with(short), Err(FetchError::Short));
    // A chunked body that ends between two chunks: the dat parser would take it as a whole dat.
    let cut = head("200 OK", "Transfer-Encoding: chunked\r\n") + "3\r\nabc\r\n";
    assert_eq!(get_with(cut.into_bytes()), Err(FetchError::Short));
    // Or inside a chunk.
    let cut = head("200 OK", "Transfer-Encoding: chunked\r\n") + "a\r\nabc";
    assert_eq!(get_with(cut.into_bytes()), Err(FetchError::Short));
}

#[test]
fn a_server_that_never_shakes_hands_is_a_connect_timeout() {
    let pki = pki();
    // TCP is accepted, TLS never answered.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        let held = listener.accept();
        thread::sleep(Duration::from_secs(5));
        drop(held);
    });
    let started = Instant::now();
    assert_eq!(
        client(&pki, port, QUICK).get(&url(port), CAP, QUICK.global),
        Err(FetchError::Timeout)
    );
    assert!(
        started.elapsed() < Duration::from_secs(3),
        "{:?}",
        started.elapsed()
    );
}

/// RUY-1854: a GET ends within the time its caller gives it, whatever the named timeouts are (the
/// second GET of a followed link gets only what the request has left).
#[test]
fn a_get_ends_within_the_time_it_is_given() {
    let pki = pki();
    let (port, _) = serve_once(&pki, |_| thread::sleep(Duration::from_secs(5)));
    let started = Instant::now();
    // QUICK's receive timeout is 700 ms: only the given 150 ms can end this GET sooner.
    assert_eq!(
        client(&pki, port, QUICK).get(&url(port), CAP, Duration::from_millis(150)),
        Err(FetchError::Timeout)
    );
    assert!(
        started.elapsed() < Duration::from_millis(600),
        "{:?}",
        started.elapsed()
    );
}

#[test]
fn a_server_that_stalls_is_a_receive_timeout() {
    // No answer to the request.
    let pki = pki();
    let (port, _) = serve_once(&pki, |_| thread::sleep(Duration::from_secs(5)));
    let started = Instant::now();
    assert_eq!(
        client(&pki, port, QUICK).get(&url(port), CAP, QUICK.global),
        Err(FetchError::Timeout)
    );
    assert!(
        started.elapsed() < Duration::from_secs(3),
        "{:?}",
        started.elapsed()
    );
    // The headers, then part of the body, then nothing.
    let (port, _) = serve_once(&pki, |tls| {
        let _ = tls.write_all(head("200 OK", "Content-Length: 100\r\n").as_bytes());
        let _ = tls.write_all(&[b'x'; 10]);
        let _ = tls.flush();
        thread::sleep(Duration::from_secs(5));
    });
    let started = Instant::now();
    assert_eq!(
        client(&pki, port, QUICK).get(&url(port), CAP, QUICK.global),
        Err(FetchError::Timeout)
    );
    assert!(
        started.elapsed() < Duration::from_secs(3),
        "{:?}",
        started.elapsed()
    );
}

#[test]
fn a_certificate_the_roots_do_not_trust_is_unreachable() {
    let server = pki();
    let other = pki();
    let (port, _) = serve_once(&server, |tls| {
        let _ = tls.write_all(head("200 OK", "Content-Length: 2\r\n").as_bytes());
        let _ = tls.write_all(b"ok");
    });
    assert_eq!(
        client(&other, port, QUICK).get(&url(port), CAP, QUICK.global),
        Err(FetchError::Unreachable)
    );
}
