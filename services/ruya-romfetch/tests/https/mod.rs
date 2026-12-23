//! The fake HTTPS server's parts, shared by the tests of the client (`fetch.rs`) and of a session
//! (`session.rs`): a CA and a certificate made at run time (ADR-048 A14.6: no key material is
//! committed), one TLS connection, a request's head, and a client that trusts the CA.

use std::io::Read;
use std::net::TcpStream;
use std::sync::Arc;

use rcgen::{BasicConstraints, CertificateParams, IsCa, Issuer, KeyPair};
use rustls::{ServerConfig, ServerConnection, StreamOwned};
use rustls_pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use ruya_romfetch::fetch::{provider, Client, Endpoint, Timeouts};

/// A CA and a server certificate for 127.0.0.1 signed by it.
pub struct Pki {
    pub root: CertificateDer<'static>,
    chain: Vec<CertificateDer<'static>>,
    key: PrivatePkcs8KeyDer<'static>,
}

pub fn pki() -> Pki {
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

pub type Tls = StreamOwned<ServerConnection, TcpStream>;

impl Pki {
    /// The server's TLS configuration.
    pub fn server(&self) -> Arc<ServerConfig> {
        let config = ServerConfig::builder_with_provider(provider())
            .with_safe_default_protocol_versions()
            .expect("protocol versions")
            .with_no_client_auth()
            .with_single_cert(
                self.chain.clone(),
                PrivateKeyDer::Pkcs8(self.key.clone_key()),
            )
            .expect("server config");
        Arc::new(config)
    }
}

/// The TLS side of an accepted connection (the handshake runs with the first read).
pub fn accept(config: &Arc<ServerConfig>, tcp: TcpStream) -> Tls {
    let conn = ServerConnection::new(Arc::clone(config)).expect("server connection");
    StreamOwned::new(conn, tcp)
}

/// The next request's head; `None` when the client closed the connection.
pub fn read_head(tls: &mut Tls) -> Option<String> {
    let mut head = Vec::new();
    let mut byte = [0u8; 1];
    while !head.ends_with(b"\r\n\r\n") {
        match tls.read(&mut byte) {
            Ok(1) => head.push(byte[0]),
            _ => return None,
        }
    }
    Some(String::from_utf8_lossy(&head).into_owned())
}

pub fn client(pki: &Pki, port: u16, timeouts: Timeouts) -> Client {
    Client::new(
        Endpoint {
            hosts: vec!["127.0.0.1".into()],
            port,
            roots: vec![pki.root.clone()],
        },
        timeouts,
    )
}
