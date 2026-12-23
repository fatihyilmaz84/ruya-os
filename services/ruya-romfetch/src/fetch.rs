//! The HTTPS client (ADR-048 A14 point 3 and A14.6, RUY-1423): the first HTTP client of the Rust
//! tree, held to the decided stack and to rules the helper checks itself.
//!
//! **Stack.** `ureq` 3 without default features over `rustls` 0.23 with the `ring` provider,
//! passed explicitly ([`provider`]); the trust roots only from [`CA_BUNDLE`], parsed with
//! `rustls-pki-types` ([`Endpoint::system`]). The agent has `https_only(true)`,
//! `max_redirects(0)`, `proxy(None)` (no `*_proxy` variable is read) and the named timeouts
//! ([`Timeouts::NAMED`]).
//!
//! **Rules of one GET** ([`Client::get`]), each a [`FetchError`]:
//! - the URL's scheme is [`SCHEME`] and its host one of the unit's allow-list (the helper's
//!   ExecStart arguments) on the endpoint's port, else nothing is connected;
//! - the request says `Accept-Encoding: identity`; an answer with any `Content-Encoding` is
//!   refused;
//! - only 200 is a body, 404 is "not found", any 3xx (no redirect is followed) and every other
//!   status is refused;
//! - a declared `Content-Length` over the caller's cap is refused before a body byte is read,
//!   and the streamed body is cut off one byte past the cap (a chunked body has no length);
//! - a 404's body is read to its end ([`MAX_NOT_FOUND`]), else the connection could not be used
//!   again;
//! - a body shorter than its `Content-Length`, or a chunked body that ends without its last
//!   chunk, is refused: the dat parser cannot tell a dat cut between two games from a whole one
//!   (RUY-1417), so the length is this client's check.
//!
//! **One connection** (ADR-048 A35 point 1, RUY-1442). The agent keeps the one idle connection a
//! whole body left open, for the session's next GET ([`SESSION_TIME`]); any refusal but a 404
//! closes it. Every rule above holds for each GET (`tests/session.rs` counts the handshakes, so a
//! ureq upgrade cannot end the reuse unseen).
//!
//! **The seam.** An [`Endpoint`] is the hosts, the port and the roots: production builds it from
//! the ExecStart hosts, [`PORT`] and the CA bundle; the tests from `127.0.0.1`, their own port
//! and a CA they make at run time (`tests/fetch.rs`).

use std::io::{self, Read};
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use rustls::crypto::CryptoProvider;
use rustls_pki_types::pem::PemObject;
use rustls_pki_types::CertificateDer;
use ruya_romfetch_wire::SESSION_TIME;
use ureq::http::{StatusCode, Uri};
use ureq::tls::{Certificate, RootCerts, TlsConfig, TlsProvider};
use ureq::Agent;

/// The one scheme: HTTPS.
pub const SCHEME: &str = "https";
/// The port of a production endpoint.
pub const PORT: u16 = 443;
/// The system's trust roots (Fedora's `ca-certificates`), the only ones the client trusts.
pub const CA_BUNDLE: &str = "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem";
/// The largest CA bundle read (Fedora's is about 220 KB).
pub const MAX_CA_BUNDLE: u64 = 4 * 1024 * 1024;
/// The most of a 404's body that is read (GitHub's is 14 bytes).
pub const MAX_NOT_FOUND: u64 = 1024;
/// The User-Agent: what the helper is, nothing about the console.
pub const USER_AGENT: &str = "RuyaOS-romfetch";

/// The connect timeout: the name's resolution, the TCP connection and the TLS handshake.
pub const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
/// From the request sent to the answer's headers.
pub const RECEIVE_RESPONSE_TIMEOUT: Duration = Duration::from_secs(20);
/// The whole body (a 32 MiB dat at 512 KB/s).
pub const RECEIVE_BODY_TIMEOUT: Duration = Duration::from_secs(90);
/// The whole request, from the first lookup to the last body byte of its last GET (a thumbnail
/// that is a symlink takes two GETs, which share this one budget: `ruya-gamedata`'s wait of 150 s
/// and the unit's `RuntimeMaxSec=3min` are sized on it).
pub const GLOBAL_TIMEOUT: Duration = Duration::from_secs(120);

/// The timeouts of one GET (the tests shorten them; production uses [`Timeouts::NAMED`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Timeouts {
    pub connect: Duration,
    pub receive_response: Duration,
    pub receive_body: Duration,
    pub global: Duration,
}

impl Timeouts {
    pub const NAMED: Timeouts = Timeouts {
        connect: CONNECT_TIMEOUT,
        receive_response: RECEIVE_RESPONSE_TIMEOUT,
        receive_body: RECEIVE_BODY_TIMEOUT,
        global: GLOBAL_TIMEOUT,
    };
}

/// Where the client may connect, and whom it trusts there.
#[derive(Debug, Clone)]
pub struct Endpoint {
    /// The host allow-list (the unit's ExecStart arguments).
    pub hosts: Vec<String>,
    pub port: u16,
    /// The trust roots (DER).
    pub roots: Vec<CertificateDer<'static>>,
}

impl Endpoint {
    /// The production endpoint: these hosts on [`PORT`], trusting [`CA_BUNDLE`]'s roots.
    pub fn system(hosts: Vec<String>) -> io::Result<Endpoint> {
        Ok(Endpoint {
            hosts,
            port: PORT,
            roots: read_roots(Path::new(CA_BUNDLE))?,
        })
    }

    /// No host and no root: every URL is off the list (the helper's endpoint when its unit's
    /// hosts or the CA bundle are unusable; it still answers, `failed`).
    pub fn closed() -> Endpoint {
        Endpoint {
            hosts: Vec::new(),
            port: PORT,
            roots: Vec::new(),
        }
    }
}

/// The certificates of a PEM bundle (at most [`MAX_CA_BUNDLE`] bytes; at least one).
pub fn read_roots(path: &Path) -> io::Result<Vec<CertificateDer<'static>>> {
    let mut pem = Vec::new();
    std::fs::File::open(path)?
        .take(MAX_CA_BUNDLE + 1)
        .read_to_end(&mut pem)?;
    if pem.len() as u64 > MAX_CA_BUNDLE {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "the CA bundle is over its cap",
        ));
    }
    let roots = CertificateDer::pem_slice_iter(&pem)
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, format!("{e:?}")))?;
    if roots.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "the CA bundle holds no certificate",
        ));
    }
    Ok(roots)
}

/// A host of the allow-list: a lowercase DNS name or an IP address, nothing else (no port, no
/// user, no wildcard).
pub fn valid_host(host: &str) -> bool {
    !host.is_empty()
        && host.len() <= 253
        && host.bytes().all(|b| {
            b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'.' || b == b':'
        })
        && !host.starts_with(['.', '-'])
        && !host.ends_with(['.', '-'])
}

/// The crypto provider: ring, passed explicitly (ADR-048 A14.6).
pub fn provider() -> Arc<CryptoProvider> {
    Arc::new(rustls::crypto::ring::default_provider())
}

/// Why a GET gave no body.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FetchError {
    /// The scheme is not [`SCHEME`].
    NotHttps,
    /// The host or port is not the endpoint's (the URL is not even resolved).
    OffList,
    /// 404.
    NotFound,
    /// A 3xx: no redirect is followed.
    Redirect(u16),
    /// Any other status but 200.
    Status(u16),
    /// The answer has a Content-Encoding.
    ContentEncoding,
    /// The declared or the streamed body is over the cap.
    TooLarge,
    /// The body ended before its declared length or its last chunk.
    Short,
    /// The answer is not HTTP the client reads.
    Malformed,
    /// A connect, receive or global timeout passed.
    Timeout,
    /// The name did not resolve, the connection or the TLS handshake failed (the certificate
    /// not trusted by the roots included).
    Unreachable,
}

impl std::fmt::Display for FetchError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            FetchError::NotHttps => f.write_str("not https"),
            FetchError::OffList => f.write_str("a host off the allow-list"),
            FetchError::NotFound => f.write_str("not found"),
            FetchError::Redirect(s) => write!(f, "a redirect ({s})"),
            FetchError::Status(s) => write!(f, "status {s}"),
            FetchError::ContentEncoding => f.write_str("a content encoding"),
            FetchError::TooLarge => f.write_str("a body over its cap"),
            FetchError::Short => f.write_str("a body shorter than declared"),
            FetchError::Malformed => f.write_str("a malformed answer"),
            FetchError::Timeout => f.write_str("a timeout"),
            FetchError::Unreachable => f.write_str("unreachable"),
        }
    }
}

impl std::error::Error for FetchError {}

/// A GET of a URL with a body cap: what the helper's steps call (a fake in their tests).
pub trait Fetch {
    /// The whole time one request has, all its GETs together ([`Timeouts::global`]).
    fn budget(&self) -> Duration;
    /// One GET that ends within `within` (the request's budget less what its earlier GETs
    /// used): a [`FetchError::Timeout`] when it takes longer.
    fn get(&self, url: &str, cap: usize, within: Duration) -> Result<Vec<u8>, FetchError>;
}

/// The HTTPS client of one endpoint.
pub struct Client {
    agent: Agent,
    endpoint: Endpoint,
    global: Duration,
}

impl Client {
    pub fn new(endpoint: Endpoint, timeouts: Timeouts) -> Client {
        let roots: Vec<Certificate<'static>> = endpoint
            .roots
            .iter()
            .map(|der| Certificate::from_der(der.as_ref()).to_owned())
            .collect();
        let tls = TlsConfig::builder()
            .provider(TlsProvider::Rustls)
            .root_certs(RootCerts::Specific(Arc::new(roots)))
            .unversioned_rustls_crypto_provider(provider())
            .build();
        let agent: Agent = Agent::config_builder()
            .https_only(true)
            .max_redirects(0)
            .save_redirect_history(false)
            .proxy(None)
            // The status is this client's rule (a 3xx is never a body).
            .http_status_as_error(false)
            .user_agent(USER_AGENT)
            .max_idle_connections(1)
            .max_idle_age(SESSION_TIME)
            .timeout_connect(Some(timeouts.connect))
            .timeout_recv_response(Some(timeouts.receive_response))
            .timeout_recv_body(Some(timeouts.receive_body))
            .tls_config(tls)
            .build()
            .into();
        Client {
            agent,
            endpoint,
            global: timeouts.global,
        }
    }

    /// The URL's checks before anything is connected: [`SCHEME`], a host of the allow-list, the
    /// endpoint's port, no user part.
    fn check_url(&self, url: &str) -> Result<(), FetchError> {
        let uri: Uri = url.parse().map_err(|_| FetchError::OffList)?;
        if uri.scheme_str() != Some(SCHEME) {
            return Err(FetchError::NotHttps);
        }
        let authority = uri.authority().ok_or(FetchError::OffList)?;
        let host = authority.host();
        if authority.as_str().contains('@')
            || !self.endpoint.hosts.iter().any(|h| h == host)
            || authority.port_u16().unwrap_or(PORT) != self.endpoint.port
        {
            return Err(FetchError::OffList);
        }
        Ok(())
    }
}

/// An error of the agent before the body: the status line, the headers, the connection.
fn before_body(e: ureq::Error) -> FetchError {
    match e {
        ureq::Error::Timeout(_) => FetchError::Timeout,
        ureq::Error::RequireHttpsOnly(_) => FetchError::NotHttps,
        ureq::Error::TooManyRedirects | ureq::Error::RedirectFailed => FetchError::Redirect(0),
        ureq::Error::Protocol(_) | ureq::Error::LargeResponseHeader(..) => FetchError::Malformed,
        _ => FetchError::Unreachable,
    }
}

/// An error while the body is read: over the cap, a timeout, else the body ended early or broke
/// its framing.
fn in_body(e: ureq::Error) -> FetchError {
    match e {
        ureq::Error::BodyExceedsLimit(_) => FetchError::TooLarge,
        ureq::Error::Timeout(_) => FetchError::Timeout,
        _ => FetchError::Short,
    }
}

impl Fetch for Client {
    fn budget(&self) -> Duration {
        self.global
    }

    fn get(&self, url: &str, cap: usize, within: Duration) -> Result<Vec<u8>, FetchError> {
        self.check_url(url)?;
        let mut response = self
            .agent
            .get(url)
            .config()
            .timeout_global(Some(within))
            .build()
            .header("Accept-Encoding", "identity")
            .call()
            .map_err(before_body)?;
        let status = response.status();
        if status.is_redirection() {
            return Err(FetchError::Redirect(status.as_u16()));
        }
        if status == StatusCode::NOT_FOUND {
            // A longer body, or one that fails, costs the connection and nothing else.
            let body = response.body_mut().with_config().limit(MAX_NOT_FOUND);
            let _ = body.read_to_vec();
            return Err(FetchError::NotFound);
        }
        if status != StatusCode::OK {
            return Err(FetchError::Status(status.as_u16()));
        }
        if response.headers().contains_key("content-encoding") {
            return Err(FetchError::ContentEncoding);
        }
        let declared = response.body().content_length();
        if declared.is_some_and(|n| n > cap as u64) {
            return Err(FetchError::TooLarge);
        }
        // ureq ends a body at its Content-Length or its last chunk and fails one that ends before
        // (in_body: Short); tests/fetch.rs holds that across ureq upgrades.
        let body = response
            .body_mut()
            .with_config()
            .limit(cap as u64)
            .read_to_vec()
            .map_err(in_body)?;
        Ok(body)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_host_of_the_allow_list_is_a_plain_name() {
        for host in ["raw.githubusercontent.com", "127.0.0.1", "a-b.example"] {
            assert!(valid_host(host), "{host}");
        }
        for host in [
            "",
            "Raw.GitHubUserContent.com",
            "user@host",
            "host/path",
            "*.example",
            ".example",
            "example.",
            "-x",
            "a b",
        ] {
            assert!(!valid_host(host), "{host}");
        }
        assert!(!valid_host(&"a".repeat(254)));
    }
}
