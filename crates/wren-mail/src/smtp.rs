//! Sending over SMTP with `lettre`.

use std::time::Duration;

use lettre::address::Envelope;
use lettre::transport::smtp::authentication::{Credentials, Mechanism};
use lettre::transport::smtp::client::{CertificateStore, Tls, TlsParameters};
use lettre::{AsyncSmtpTransport, AsyncTransport, Tokio1Executor};

use crate::error::{short, smtp_error, MailError};
use crate::types::{MailAuth, MailSettings, Security};

/// Applies to connecting and to every single read and write.
const IO_TIMEOUT: Duration = Duration::from_secs(30);
/// Upper bound for a whole send, so a stalled server cannot hang the app.
const SEND_TIMEOUT: Duration = Duration::from_secs(300);
const CHECK_TIMEOUT: Duration = Duration::from_secs(40);

type Transport = AsyncSmtpTransport<Tokio1Executor>;

fn transport(settings: &MailSettings, accept_invalid_certs: bool) -> Result<Transport, MailError> {
    let server = &settings.outgoing;
    let host = server.host.trim();
    if host.is_empty() {
        return Err(MailError::Invalid("the outgoing server name is empty".to_string()));
    }

    let tls = match server.security {
        Security::None => Tls::None,
        Security::Tls | Security::StartTls => {
            let params = TlsParameters::builder(host.to_string())
                // Mozilla's root list, compiled in. No OpenSSL, no system store.
                .certificate_store(CertificateStore::WebpkiRoots)
                // Both are the hidden test switch (off by default): a test
                // server's certificate is self-signed and names no host.
                .dangerous_accept_invalid_certs(accept_invalid_certs)
                .dangerous_accept_invalid_hostnames(accept_invalid_certs)
                .build_rustls()
                .map_err(|e| MailError::Tls(short(e.to_string())))?;
            if server.security == Security::Tls {
                Tls::Wrapper(params)
            } else {
                Tls::Required(params)
            }
        }
    };

    let (secret, mechanisms) = match &settings.auth {
        MailAuth::Password(p) => (p.clone(), vec![Mechanism::Plain, Mechanism::Login]),
        MailAuth::OAuthToken(t) => (t.clone(), vec![Mechanism::Xoauth2]),
    };

    Ok(Transport::builder_dangerous(host)
        .port(server.port)
        .tls(tls)
        .credentials(Credentials::new(settings.username.clone(), secret))
        .authentication(mechanisms)
        .timeout(Some(IO_TIMEOUT))
        .build())
}

/// Connects, upgrades to TLS if asked, signs in, and hangs up.
pub(crate) async fn check(settings: &MailSettings, accept_invalid_certs: bool) -> Result<(), MailError> {
    let host = settings.outgoing.host.as_str();
    let transport = transport(settings, accept_invalid_certs)?;
    match tokio::time::timeout(CHECK_TIMEOUT, transport.test_connection()).await {
        Err(_) => Err(MailError::CannotReach {
            host: host.to_string(),
        }),
        Ok(Err(e)) => Err(smtp_error(host, &e)),
        Ok(Ok(true)) => Ok(()),
        Ok(Ok(false)) => Err(MailError::CannotReach {
            host: host.to_string(),
        }),
    }
}

/// Hands one finished mail to the outgoing server.
pub(crate) async fn send(
    settings: &MailSettings,
    accept_invalid_certs: bool,
    envelope: &Envelope,
    mail: &[u8],
) -> Result<(), MailError> {
    let host = settings.outgoing.host.as_str();
    let transport = transport(settings, accept_invalid_certs)?;
    match tokio::time::timeout(SEND_TIMEOUT, transport.send_raw(envelope, mail)).await {
        Err(_) => Err(MailError::Timeout),
        Ok(Err(e)) => Err(smtp_error(host, &e)),
        Ok(Ok(_)) => Ok(()),
    }
}
