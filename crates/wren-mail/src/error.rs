//! One error type for the whole crate, in words a UI can show.

use std::error::Error as StdError;
use std::io;

use serde::{Deserialize, Serialize};

/// What can go wrong. Every variant has a plain-English line in
/// [`MailError::user_message`].
#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error, Serialize, Deserialize)]
pub enum MailError {
    /// The server did not accept the sign-in name, password or token.
    #[error("wrong email, password or token")]
    WrongPassword,
    /// The provider wants an app password instead of the normal one.
    #[error("the provider needs an app password")]
    AppPasswordNeeded,
    /// No connection: wrong host or port, no internet, or the line dropped.
    #[error("cannot reach {host}")]
    CannotReach { host: String },
    /// The secure connection could not be set up (bad or untrusted
    /// certificate, wrong security setting). Holds the technical reason.
    #[error("secure connection failed: {0}")]
    Tls(String),
    /// The server did not answer in time.
    #[error("the mail server took too long")]
    Timeout,
    /// The folder, message or attachment is not there. Holds what was missing.
    #[error("not found: {0}")]
    NotFound(String),
    /// The server understood but said no. Holds the server's own words.
    #[error("the mail server said no: {0}")]
    Rejected(String),
    /// What the caller passed in cannot work (bad address, nobody to send to).
    #[error("invalid input: {0}")]
    Invalid(String),
    /// Anything else. Holds a technical line for logs.
    #[error("{0}")]
    Other(String),
}

impl MailError {
    /// A short line in plain English, ready to show to the user.
    pub fn user_message(&self) -> String {
        match self {
            MailError::WrongPassword => {
                "The email or password is wrong. Check them and try again.".to_string()
            }
            MailError::AppPasswordNeeded => {
                "This mail provider needs an app password. Make one in your account settings and use it here."
                    .to_string()
            }
            MailError::CannotReach { host } => format!(
                "Cannot reach the mail server {host}. Check your internet and the server settings."
            ),
            MailError::Tls(_) => {
                "Could not make a safe connection to the mail server. Check the security setting."
                    .to_string()
            }
            MailError::Timeout => {
                "The mail server took too long to answer. Try again.".to_string()
            }
            MailError::NotFound(what) => format!("Could not find {what}. It may have been moved or deleted."),
            MailError::Rejected(reason) => {
                if reason.is_empty() {
                    "The mail server did not accept this.".to_string()
                } else {
                    format!("The mail server did not accept this: {reason}")
                }
            }
            MailError::Invalid(what) => format!("This cannot be sent: {what}"),
            MailError::Other(_) => "Something went wrong with mail. Try again.".to_string(),
        }
    }
}

/// Keeps error text short. Parser errors can carry a whole server reply.
pub(crate) fn short(text: impl AsRef<str>) -> String {
    const MAX: usize = 300;
    let text = text.as_ref();
    if text.chars().count() <= MAX {
        return text.to_string();
    }
    let mut out: String = text.chars().take(MAX).collect();
    out.push('…');
    out
}

/// Pulls the server's own words out of async-imap's debug-style text, e.g.
/// `code: None, info: Some("LOGIN failed.")` becomes `LOGIN failed.`.
pub(crate) fn imap_text(raw: &str) -> String {
    for key in ["information: Some(\"", "info: Some(\""] {
        if let Some(start) = raw.find(key) {
            let rest = &raw[start + key.len()..];
            if let Some(end) = rest.rfind("\")") {
                return short(rest[..end].replace("\\\"", "\"").replace("\\\\", "\\"));
            }
        }
    }
    short(raw)
}

fn rustls_reason(err: &io::Error) -> Option<String> {
    let inner = err.get_ref()?;
    if let Some(tls) = inner.downcast_ref::<rustls::Error>() {
        return Some(tls.to_string());
    }
    None
}

/// An error while opening the connection (TCP or TLS).
pub(crate) fn connect_error(host: &str, err: &io::Error) -> MailError {
    if let Some(reason) = rustls_reason(err) {
        return MailError::Tls(short(reason));
    }
    if err.kind() == io::ErrorKind::TimedOut {
        return MailError::Timeout;
    }
    MailError::CannotReach {
        host: host.to_string(),
    }
}

/// An error from an IMAP command on an open session.
pub(crate) fn imap_error(host: &str, err: async_imap::error::Error) -> MailError {
    use async_imap::error::Error as E;
    match err {
        E::Io(io) => {
            if let Some(reason) = rustls_reason(&io) {
                MailError::Tls(short(reason))
            } else if io.kind() == io::ErrorKind::TimedOut {
                MailError::Timeout
            } else if io.kind() == io::ErrorKind::Other
                && io.to_string().contains("during parsing of")
            {
                // The server sent something the IMAP parser cannot read.
                MailError::Other(short(format!("unreadable server reply: {io}")))
            } else {
                MailError::CannotReach {
                    host: host.to_string(),
                }
            }
        }
        E::ConnectionLost => MailError::CannotReach {
            host: host.to_string(),
        },
        E::No(text) | E::Bad(text) => MailError::Rejected(imap_text(&text)),
        E::Append => MailError::Rejected("the server did not take the mail".to_string()),
        E::Validate(v) => MailError::Invalid(v.to_string()),
        other => MailError::Other(short(other.to_string())),
    }
}

/// An error from signing in over IMAP.
pub(crate) fn imap_login_error(host: &str, err: async_imap::error::Error) -> MailError {
    use async_imap::error::Error as E;
    match err {
        E::No(text) | E::Bad(text) => login_rejection(&text),
        other => imap_error(host, other),
    }
}

/// Reads a sign-in refusal. Most mean "wrong password"; a few providers say
/// more, and that is worth telling the user.
pub(crate) fn login_rejection(server_text: &str) -> MailError {
    let lower = server_text.to_ascii_lowercase();
    if lower.contains("application-specific password")
        || lower.contains("app password")
        || lower.contains("app-specific password")
    {
        return MailError::AppPasswordNeeded;
    }
    MailError::WrongPassword
}

/// The first I/O error among an error and everything that caused it.
fn io_in_chain<'a>(err: &'a (dyn StdError + 'static)) -> Option<&'a io::Error> {
    let mut cur: Option<&(dyn StdError + 'static)> = Some(err);
    while let Some(e) = cur {
        if let Some(io) = e.downcast_ref::<io::Error>() {
            return Some(io);
        }
        cur = e.source();
    }
    None
}

/// An error from the SMTP side.
pub(crate) fn smtp_error(host: &str, err: &lettre::transport::smtp::Error) -> MailError {
    let detail = err
        .source()
        .map(|s| s.to_string())
        .unwrap_or_else(|| err.to_string());
    if err.is_tls() {
        return MailError::Tls(short(detail));
    }
    // lettre files a failed TLS handshake under "connection error"; the real
    // reason (bad certificate, the port does not speak TLS) sits inside.
    let io = io_in_chain(err);
    if let Some(reason) = io.and_then(rustls_reason) {
        return MailError::Tls(short(reason));
    }
    if err.is_timeout() {
        return MailError::Timeout;
    }
    if let Some(code) = err.status() {
        let code = code.to_string();
        return match code.as_str() {
            // 535: bad credentials. 534: mechanism too weak / app password
            // needed. 530: sign-in required (we did sign in, so it was refused).
            "535" | "534" | "530" => login_rejection(&detail),
            _ => MailError::Rejected(short(format!("{code} {detail}"))),
        };
    }
    if io.is_some() {
        return MailError::CannotReach {
            host: host.to_string(),
        };
    }
    let text = err.to_string();
    if text.starts_with("Connection error") || text.starts_with("network error") {
        return MailError::CannotReach {
            host: host.to_string(),
        };
    }
    MailError::Other(short(text))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn user_messages_are_plain() {
        let all = [
            MailError::WrongPassword,
            MailError::AppPasswordNeeded,
            MailError::CannotReach {
                host: "imap.example.test".into(),
            },
            MailError::Tls("UnknownIssuer".into()),
            MailError::Timeout,
            MailError::NotFound("the folder Old".into()),
            MailError::Rejected("mailbox full".into()),
            MailError::Rejected(String::new()),
            MailError::Invalid("nobody to send to".into()),
            MailError::Other("nom error kind Tag".into()),
        ];
        for e in &all {
            let msg = e.user_message();
            assert!(msg.ends_with('.') || msg.contains(": "), "{msg}");
            assert!(!msg.is_empty());
        }
        assert_eq!(
            MailError::WrongPassword.user_message(),
            "The email or password is wrong. Check them and try again."
        );
        assert!(MailError::CannotReach {
            host: "imap.example.test".into()
        }
        .user_message()
        .contains("imap.example.test"));
        // Technical detail stays out of what the user reads.
        assert!(!MailError::Tls("UnknownIssuer".into())
            .user_message()
            .contains("UnknownIssuer"));
        assert!(!MailError::Other("nom error kind Tag".into())
            .user_message()
            .contains("nom"));
        assert!(MailError::Rejected("mailbox full".into())
            .user_message()
            .contains("mailbox full"));
    }

    #[test]
    fn imap_text_takes_the_server_words() {
        assert_eq!(
            imap_text("code: None, info: Some(\"LOGIN failed. Invalid login/password\")"),
            "LOGIN failed. Invalid login/password"
        );
        assert_eq!(
            imap_text("outcome: Outcome { code: Some(TryCreate), information: Some(\"No such \\\"box\\\"\") }"),
            "No such \"box\""
        );
        assert_eq!(imap_text("something else"), "something else");
    }

    #[test]
    fn login_rejections() {
        assert_eq!(
            login_rejection("[AUTHENTICATIONFAILED] Invalid credentials (Failure)"),
            MailError::WrongPassword
        );
        assert_eq!(
            login_rejection("[ALERT] Application-specific password required: https://support.example.test/185833 (Failure)"),
            MailError::AppPasswordNeeded
        );
    }

    #[test]
    fn io_errors_map_by_kind() {
        let refused = io::Error::new(io::ErrorKind::ConnectionRefused, "refused");
        assert_eq!(
            connect_error("h.example.test", &refused),
            MailError::CannotReach {
                host: "h.example.test".into()
            }
        );
        let tls = io::Error::new(
            io::ErrorKind::InvalidData,
            rustls::Error::General("bad cert".into()),
        );
        assert!(matches!(
            connect_error("h.example.test", &tls),
            MailError::Tls(_)
        ));
    }

    #[test]
    fn short_cuts_long_text() {
        let long = "x".repeat(5000);
        assert!(short(&long).chars().count() <= 301);
        assert_eq!(short("ok"), "ok");
    }

    #[test]
    fn errors_serialize() {
        let e = MailError::CannotReach {
            host: "h.example.test".into(),
        };
        let json = serde_json::to_string(&e).unwrap();
        let back: MailError = serde_json::from_str(&json).unwrap();
        assert_eq!(e, back);
    }
}
