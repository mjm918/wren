//! Opening and signing in to an IMAP connection, plus small protocol helpers.

use std::fmt;
use std::io;
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::{Duration, Instant};

use async_imap::imap_proto::{Response, Status};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::CryptoProvider;
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, RootCertStore, SignatureScheme};
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::net::TcpStream;
use tokio_rustls::client::TlsStream;
use tokio_rustls::TlsConnector;

use crate::error::{connect_error, imap_error, imap_login_error, imap_text, short, MailError};
use crate::types::{MailAuth, MailSettings, Security};

/// Time allowed for TCP connect + TLS + greeting + sign-in.
pub(crate) const CONNECT_TIMEOUT: Duration = Duration::from_secs(25);

/// Either a plain or a TLS socket, so one session type covers every
/// [`Security`] mode.
pub(crate) enum MailStream {
    Plain(TcpStream),
    Tls(Box<TlsStream<TcpStream>>),
}

impl fmt::Debug for MailStream {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            MailStream::Plain(_) => f.write_str("MailStream::Plain"),
            MailStream::Tls(_) => f.write_str("MailStream::Tls"),
        }
    }
}

impl AsyncRead for MailStream {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        match self.get_mut() {
            MailStream::Plain(s) => Pin::new(s).poll_read(cx, buf),
            MailStream::Tls(s) => Pin::new(s.as_mut()).poll_read(cx, buf),
        }
    }
}

impl AsyncWrite for MailStream {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        match self.get_mut() {
            MailStream::Plain(s) => Pin::new(s).poll_write(cx, buf),
            MailStream::Tls(s) => Pin::new(s.as_mut()).poll_write(cx, buf),
        }
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        match self.get_mut() {
            MailStream::Plain(s) => Pin::new(s).poll_flush(cx),
            MailStream::Tls(s) => Pin::new(s.as_mut()).poll_flush(cx),
        }
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        match self.get_mut() {
            MailStream::Plain(s) => Pin::new(s).poll_shutdown(cx),
            MailStream::Tls(s) => Pin::new(s.as_mut()).poll_shutdown(cx),
        }
    }
}

pub(crate) type Session = async_imap::Session<MailStream>;
type Client = async_imap::Client<MailStream>;

/// What the server can do, as far as we care.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Caps {
    pub idle: bool,
    pub mv: bool,
    pub uidplus: bool,
}

/// One signed-in IMAP connection.
pub(crate) struct Conn {
    pub session: Session,
    pub caps: Caps,
    pub last_used: Instant,
    /// One of the client's few working slots, held while a call uses this
    /// connection. None while it waits in the pool.
    pub slot: Option<tokio::sync::OwnedSemaphorePermit>,
}

/// Accepts any certificate. Only reachable through the hidden test options.
#[derive(Debug)]
struct AcceptAnyCert(Arc<CryptoProvider>);

impl ServerCertVerifier for AcceptAnyCert {
    fn verify_server_cert(
        &self,
        _end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &self.0.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &self.0.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.0.signature_verification_algorithms.supported_schemes()
    }
}

fn tls_config(accept_invalid_certs: bool) -> Result<Arc<ClientConfig>, MailError> {
    // Name the crypto provider ourselves. The app links other crates that
    // also use rustls, and relying on the process-wide default would panic
    // when two providers are compiled in and none is installed.
    let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let builder = ClientConfig::builder_with_provider(provider.clone())
        .with_safe_default_protocol_versions()
        .map_err(|e| MailError::Tls(short(e.to_string())))?;
    let config = if accept_invalid_certs {
        builder
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(AcceptAnyCert(provider)))
            .with_no_client_auth()
    } else {
        let mut roots = RootCertStore::empty();
        roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
        builder.with_root_certificates(roots).with_no_client_auth()
    };
    Ok(Arc::new(config))
}

async fn upgrade_to_tls(
    tcp: TcpStream,
    host: &str,
    accept_invalid_certs: bool,
) -> Result<MailStream, MailError> {
    let name = ServerName::try_from(host.to_string())
        .map_err(|_| MailError::Invalid(format!("{host} is not a valid server name")))?;
    let connector = TlsConnector::from(tls_config(accept_invalid_certs)?);
    let tls = connector.connect(name, tcp).await.map_err(|e| {
        match connect_error(host, &e) {
            // A handshake that dies without a TLS reason (the other side is
            // not speaking TLS, or hung up) is still a security set-up problem.
            MailError::CannotReach { .. } => MailError::Tls(short(e.to_string())),
            other => other,
        }
    })?;
    Ok(MailStream::Tls(Box::new(tls)))
}

/// Reads the server's first line and makes sure it is not a goodbye.
async fn read_greeting(client: &mut Client, host: &str) -> Result<(), MailError> {
    let greeting = client
        .read_response()
        .await
        .map_err(|e| imap_error(host, async_imap::error::Error::Io(e)))?;
    let Some(greeting) = greeting else {
        return Err(MailError::CannotReach {
            host: host.to_string(),
        });
    };
    if let Response::Data {
        status: Status::Bye,
        outcome,
    } = greeting.parsed()
    {
        return Err(MailError::Rejected(short(
            outcome
                .information
                .as_deref()
                .unwrap_or("the server closed the connection"),
        )));
    }
    Ok(())
}

/// SASL XOAUTH2 (Google's and Microsoft's OAuth sign-in for IMAP).
struct XOAuth2 {
    user: String,
    token: String,
    sent: bool,
}

impl async_imap::Authenticator for XOAuth2 {
    type Response = String;

    fn process(&mut self, _challenge: &[u8]) -> Self::Response {
        if self.sent {
            // On failure the server sends a JSON error as a challenge and
            // waits for an empty line before it says NO.
            return String::new();
        }
        self.sent = true;
        format!("user={}\x01auth=Bearer {}\x01\x01", self.user, self.token)
    }
}

/// SASL PLAIN, used for passwords that do not fit the plain LOGIN command.
struct Plain {
    user: String,
    password: String,
    sent: bool,
}

impl async_imap::Authenticator for Plain {
    type Response = String;

    fn process(&mut self, _challenge: &[u8]) -> Self::Response {
        if self.sent {
            return String::new();
        }
        self.sent = true;
        format!("\0{}\0{}", self.user, self.password)
    }
}

async fn sign_in(client: Client, settings: &MailSettings) -> Result<Session, MailError> {
    let host = settings.incoming.host.as_str();
    let user = settings.username.clone();
    let result = match &settings.auth {
        MailAuth::OAuthToken(token) => {
            let auth = XOAuth2 {
                user,
                token: token.clone(),
                sent: false,
            };
            client.authenticate("XOAUTH2", auth).await
        }
        MailAuth::Password(password) => {
            if user.is_ascii() && password.is_ascii() {
                client.login(&user, password).await
            } else {
                // LOGIN is ASCII-only on many servers; SASL PLAIN carries UTF-8.
                let auth = Plain {
                    user,
                    password: password.clone(),
                    sent: false,
                };
                client.authenticate("PLAIN", auth).await
            }
        }
    };
    result.map_err(|(err, _client)| imap_login_error(host, err))
}

async fn connect_inner(
    settings: &MailSettings,
    accept_invalid_certs: bool,
) -> Result<Conn, MailError> {
    let server = &settings.incoming;
    let host = server.host.as_str();
    if host.trim().is_empty() {
        return Err(MailError::Invalid("the incoming server name is empty".to_string()));
    }

    let tcp = TcpStream::connect((host, server.port))
        .await
        .map_err(|e| connect_error(host, &e))?;
    let _ = tcp.set_nodelay(true);

    let client = match server.security {
        Security::Tls => {
            let stream = upgrade_to_tls(tcp, host, accept_invalid_certs).await?;
            let mut client = Client::new(stream);
            read_greeting(&mut client, host).await?;
            client
        }
        Security::None => {
            let mut client = Client::new(MailStream::Plain(tcp));
            read_greeting(&mut client, host).await?;
            client
        }
        Security::StartTls => {
            let mut client = Client::new(MailStream::Plain(tcp));
            read_greeting(&mut client, host).await?;
            client
                .run_command_and_check_ok("STARTTLS", None)
                .await
                .map_err(|e| match e {
                    async_imap::error::Error::No(t) | async_imap::error::Error::Bad(t) => {
                        MailError::Tls(format!("the server does not offer STARTTLS: {}", imap_text(&t)))
                    }
                    other => imap_error(host, other),
                })?;
            let MailStream::Plain(tcp) = client.into_inner() else {
                return Err(MailError::Other("STARTTLS on a stream that is already TLS".to_string()));
            };
            let stream = upgrade_to_tls(tcp, host, accept_invalid_certs).await?;
            // No second greeting after STARTTLS.
            Client::new(stream)
        }
    };

    let mut session = sign_in(client, settings).await?;
    let found = session
        .capabilities()
        .await
        .map_err(|e| imap_error(host, e))?;
    let caps = Caps {
        idle: found.has_str("IDLE"),
        mv: found.has_str("MOVE"),
        uidplus: found.has_str("UIDPLUS"),
    };

    Ok(Conn {
        session,
        caps,
        last_used: Instant::now(),
        slot: None,
    })
}

/// Opens a connection to the incoming server and signs in.
pub(crate) async fn connect(
    settings: &MailSettings,
    accept_invalid_certs: bool,
) -> Result<Conn, MailError> {
    match tokio::time::timeout(CONNECT_TIMEOUT, connect_inner(settings, accept_invalid_certs)).await
    {
        Ok(result) => result,
        // A host that swallows packets looks the same as one that is down.
        Err(_) => Err(MailError::CannotReach {
            host: settings.incoming.host.clone(),
        }),
    }
}

/// Writes UIDs as a compact IMAP set: `1:3,7,9:10`.
pub(crate) fn uid_set(uids: &[u32]) -> String {
    let mut sorted: Vec<u32> = uids.iter().copied().filter(|u| *u != 0).collect();
    sorted.sort_unstable();
    sorted.dedup();

    let mut out = String::new();
    let mut i = 0;
    while i < sorted.len() {
        let start = sorted[i];
        let mut end = start;
        while i + 1 < sorted.len() && sorted[i + 1] == end + 1 {
            i += 1;
            end = sorted[i];
        }
        if !out.is_empty() {
            out.push(',');
        }
        if start == end {
            out.push_str(&start.to_string());
        } else {
            out.push_str(&format!("{start}:{end}"));
        }
        i += 1;
    }
    out
}

/// Runs a SEARCH command (give it whole, e.g. `UID SEARCH ALL`) and returns
/// the numbers the server lists.
///
/// async-imap's own `search` reads a refused command (NO or BAD) as "nothing
/// found". Here a refusal is an error, so callers can tell the two apart.
pub(crate) async fn search_numbers(
    session: &mut Session,
    command: &str,
) -> Result<Vec<u32>, async_imap::error::Error> {
    use async_imap::error::Error;
    use async_imap::imap_proto::MailboxDatum;

    let tag = session.run_command(command).await?;
    let mut found = Vec::new();
    loop {
        let Some(reply) = session.read_response().await? else {
            return Err(Error::ConnectionLost);
        };
        match reply.parsed() {
            Response::Done {
                tag: done,
                status,
                outcome,
            } if *done == tag => {
                // Same text shape async-imap uses, so `imap_text` reads it.
                let text = format!("code: None, info: {:?}", outcome.information);
                return match status {
                    Status::Ok => Ok(found),
                    Status::No => Err(Error::No(text)),
                    _ => Err(Error::Bad(text)),
                };
            }
            Response::MailboxData(MailboxDatum::Search(numbers)) => {
                found.extend(numbers.iter().copied());
            }
            _ => {}
        }
    }
}

/// A quoted IMAP string for use inside a SEARCH command.
pub(crate) fn quote(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 2);
    out.push('"');
    for c in text.chars() {
        match c {
            '"' | '\\' => {
                out.push('\\');
                out.push(c);
            }
            // Line breaks would end the command early.
            '\r' | '\n' | '\0' => out.push(' '),
            _ => out.push(c),
        }
    }
    out.push('"');
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_imap::Authenticator;

    #[test]
    fn uid_sets_are_compact() {
        assert_eq!(uid_set(&[]), "");
        assert_eq!(uid_set(&[5]), "5");
        assert_eq!(uid_set(&[3, 1, 2]), "1:3");
        assert_eq!(uid_set(&[1, 2, 3, 7, 9, 10, 10, 0]), "1:3,7,9:10");
        assert_eq!(uid_set(&[u32::MAX, u32::MAX - 1]), "4294967294:4294967295");
    }

    #[test]
    fn search_text_is_quoted_safely() {
        assert_eq!(quote("hello"), "\"hello\"");
        assert_eq!(quote("say \"hi\" \\ bye"), "\"say \\\"hi\\\" \\\\ bye\"");
        assert_eq!(quote("a\r\nb LOGOUT"), "\"a  b LOGOUT\"");
    }

    #[test]
    fn xoauth2_string_has_the_right_shape() {
        let mut auth = XOAuth2 {
            user: "aina@example.test".into(),
            token: "tok123".into(),
            sent: false,
        };
        assert_eq!(
            auth.process(b""),
            "user=aina@example.test\x01auth=Bearer tok123\x01\x01"
        );
        // The second round (the server's error message) is answered with nothing.
        assert_eq!(auth.process(b"{\"status\":\"400\"}"), "");
    }

    #[test]
    fn sasl_plain_string_has_the_right_shape() {
        let mut auth = Plain {
            user: "aina".into(),
            password: "pässword".into(),
            sent: false,
        };
        assert_eq!(auth.process(b""), "\0aina\0pässword");
    }

    #[test]
    fn tls_config_builds_both_ways() {
        assert!(tls_config(false).is_ok());
        assert!(tls_config(true).is_ok());
    }
}
