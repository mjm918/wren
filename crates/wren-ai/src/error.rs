//! The one error type of this crate.
//!
//! `Display` gives a short sentence a normal person can read. The raw status,
//! body and technical detail stay in the fields (and in [`AiError::log_detail`])
//! for logs. Keys are scrubbed before anything is stored here.

use std::fmt;

/// Which outside service the error came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Service {
    /// The OpenAI-compatible chat server.
    Ai,
    /// ElevenLabs.
    Voice,
}

impl Service {
    fn name(self) -> &'static str {
        match self {
            Service::Ai => "AI server",
            Service::Voice => "voice service",
        }
    }
}

/// Everything that can go wrong in this crate.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AiError {
    /// The settings are wrong (bad address, bad header, empty model...).
    InvalidConfig { message: String },
    /// The caller passed something we cannot use (empty question, no text...).
    InvalidInput { message: String },
    /// We could not connect at all (DNS, refused, TLS).
    Unreachable { service: Service, detail: String },
    /// The connection dropped in the middle of an answer.
    ConnectionLost { service: Service, detail: String },
    /// The server did not answer in time.
    TimedOut { service: Service, detail: String },
    /// HTTP 401: the key is wrong or missing.
    WrongKey {
        service: Service,
        status: u16,
        body: String,
    },
    /// HTTP 403: the key is fine but may not do this.
    NotAllowed {
        service: Service,
        status: u16,
        body: String,
    },
    /// HTTP 404: wrong address, model or voice.
    NotFound {
        service: Service,
        status: u16,
        body: String,
    },
    /// HTTP 429: slow down.
    TooManyRequests {
        service: Service,
        status: u16,
        body: String,
    },
    /// The account has no credit or quota left (HTTP 402, or a quota error).
    OutOfCredit {
        service: Service,
        status: u16,
        body: String,
    },
    /// HTTP 5xx: the server broke.
    ServerDown {
        service: Service,
        status: u16,
        body: String,
    },
    /// Any other HTTP error (400, 413, 422...).
    Rejected {
        service: Service,
        status: u16,
        body: String,
    },
    /// The server answered, but not in a shape we can read.
    BadResponse { service: Service, detail: String },
    /// The server answered "OK" but put an error inside the answer or stream.
    ServerSaid {
        service: Service,
        message: String,
        body: String,
    },
    /// A local file could not be read or written.
    File { path: String, detail: String },
}

/// `Result` with [`AiError`].
pub type Result<T> = std::result::Result<T, AiError>;

impl fmt::Display for AiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            AiError::InvalidConfig { message } => {
                write!(f, "The settings are not right: {message}")
            }
            AiError::InvalidInput { message } => f.write_str(message),
            AiError::Unreachable { service, .. } => {
                write!(f, "Could not reach the {}.", service.name())
            }
            AiError::ConnectionLost { service, .. } => {
                write!(f, "The connection to the {} was lost.", service.name())
            }
            AiError::TimedOut { service, .. } => {
                write!(f, "The {} took too long to answer.", service.name())
            }
            AiError::WrongKey { service, .. } => {
                write!(f, "The {} said the key is wrong.", service.name())
            }
            AiError::NotAllowed { service, .. } => write!(
                f,
                "The {} said this key is not allowed to do that.",
                service.name()
            ),
            AiError::NotFound { service, .. } => match service {
                Service::Ai => f.write_str(
                    "The AI server could not find that. Check the address and the model name.",
                ),
                Service::Voice => {
                    f.write_str("The voice service could not find that. Check the voice.")
                }
            },
            AiError::TooManyRequests { service, .. } => write!(
                f,
                "The {} is getting too many requests. Wait a bit and try again.",
                service.name()
            ),
            AiError::OutOfCredit { service, .. } => write!(
                f,
                "The account for the {} has no credit left.",
                service.name()
            ),
            AiError::ServerDown { service, .. } => write!(
                f,
                "The {} had a problem. Try again in a bit.",
                service.name()
            ),
            AiError::Rejected { service, .. } => {
                write!(f, "The {} did not accept the request.", service.name())
            }
            AiError::BadResponse { service, .. } => write!(
                f,
                "The {} sent an answer we could not read.",
                service.name()
            ),
            AiError::ServerSaid {
                service, message, ..
            } => {
                let short: String = message.chars().take(200).collect();
                if short.trim().is_empty() {
                    write!(f, "The {} reported a problem.", service.name())
                } else {
                    write!(f, "The {} reported a problem: {}", service.name(), short)
                }
            }
            AiError::File { path, .. } => {
                write!(f, "There was a problem with the file {path}.")
            }
        }
    }
}

impl std::error::Error for AiError {}

impl AiError {
    /// The HTTP status code, when the server gave one.
    pub fn status(&self) -> Option<u16> {
        match self {
            AiError::WrongKey { status, .. }
            | AiError::NotAllowed { status, .. }
            | AiError::NotFound { status, .. }
            | AiError::TooManyRequests { status, .. }
            | AiError::OutOfCredit { status, .. }
            | AiError::ServerDown { status, .. }
            | AiError::Rejected { status, .. } => Some(*status),
            _ => None,
        }
    }

    /// True when trying the same thing again later may work.
    pub fn is_retryable(&self) -> bool {
        matches!(
            self,
            AiError::Unreachable { .. }
                | AiError::ConnectionLost { .. }
                | AiError::TimedOut { .. }
                | AiError::TooManyRequests { .. }
                | AiError::ServerDown { .. }
        )
    }

    /// A technical one-liner for logs: the plain message plus status, body and
    /// detail. Keys are never in here.
    pub fn log_detail(&self) -> String {
        let extra = match self {
            AiError::InvalidConfig { .. } | AiError::InvalidInput { .. } => String::new(),
            AiError::Unreachable { detail, .. }
            | AiError::ConnectionLost { detail, .. }
            | AiError::TimedOut { detail, .. }
            | AiError::BadResponse { detail, .. }
            | AiError::File { detail, .. } => detail.clone(),
            AiError::WrongKey { status, body, .. }
            | AiError::NotAllowed { status, body, .. }
            | AiError::NotFound { status, body, .. }
            | AiError::TooManyRequests { status, body, .. }
            | AiError::OutOfCredit { status, body, .. }
            | AiError::ServerDown { status, body, .. }
            | AiError::Rejected { status, body, .. } => format!("HTTP {status}: {body}"),
            AiError::ServerSaid { body, .. } => body.clone(),
        };
        if extra.is_empty() {
            self.to_string()
        } else {
            format!("{self} [{extra}]")
        }
    }
}

// ---------------------------------------------------------------------------
// Helpers shared by the chat and voice clients (not public API).
// ---------------------------------------------------------------------------

/// Longest server body we keep inside an error.
const MAX_BODY_CHARS: usize = 2000;

/// Removes secrets from a text and cuts it to a sane length.
pub(crate) fn scrub(text: &str, secrets: &[String]) -> String {
    let mut out = text.to_string();
    for secret in secrets {
        if secret.len() >= 4 {
            out = out.replace(secret.as_str(), "***");
        }
    }
    if out.chars().count() > MAX_BODY_CHARS {
        out = out.chars().take(MAX_BODY_CHARS).collect::<String>() + "…";
    }
    out
}

/// Turns an HTTP status and body into the right error.
pub(crate) fn from_status(
    service: Service,
    status: u16,
    body: &str,
    secrets: &[String],
) -> AiError {
    let body = scrub(body, secrets);
    let lower = body.to_ascii_lowercase();
    let out_of_credit = lower.contains("quota_exceeded")
        || lower.contains("insufficient_quota")
        || lower.contains("insufficient credits");
    if status == 402 || (out_of_credit && matches!(status, 401 | 403 | 429)) {
        return AiError::OutOfCredit {
            service,
            status,
            body,
        };
    }
    if lower.contains("missing_permissions") && matches!(status, 401 | 403) {
        return AiError::NotAllowed {
            service,
            status,
            body,
        };
    }
    match status {
        401 => AiError::WrongKey {
            service,
            status,
            body,
        },
        403 => AiError::NotAllowed {
            service,
            status,
            body,
        },
        404 => AiError::NotFound {
            service,
            status,
            body,
        },
        408 | 504 => AiError::TimedOut {
            service,
            detail: format!("HTTP {status}: {body}"),
        },
        429 => AiError::TooManyRequests {
            service,
            status,
            body,
        },
        500..=599 => AiError::ServerDown {
            service,
            status,
            body,
        },
        _ => AiError::Rejected {
            service,
            status,
            body,
        },
    }
}

/// Turns a transport error into the right error. The URL is left out on
/// purpose so nothing private ends up in logs.
pub(crate) fn from_reqwest(service: Service, error: reqwest::Error, secrets: &[String]) -> AiError {
    let is_timeout = error.is_timeout();
    let is_connect = error.is_connect();
    let is_body = error.is_body() || error.is_decode();
    let detail = scrub(&error_chain(&error.without_url()), secrets);
    if is_timeout {
        AiError::TimedOut { service, detail }
    } else if is_connect {
        AiError::Unreachable { service, detail }
    } else if is_body {
        AiError::ConnectionLost { service, detail }
    } else {
        AiError::Unreachable { service, detail }
    }
}

/// An error with all of its causes, in one line.
pub(crate) fn error_chain(error: &dyn std::error::Error) -> String {
    let mut text = error.to_string();
    let mut source = error.source();
    while let Some(inner) = source {
        let part = inner.to_string();
        if !text.contains(&part) {
            text.push_str(": ");
            text.push_str(&part);
        }
        source = inner.source();
    }
    text
}

pub(crate) fn file_error(path: &str, error: &std::io::Error) -> AiError {
    AiError::File {
        path: path.to_string(),
        detail: error.to_string(),
    }
}

pub(crate) fn invalid_input(message: &str) -> AiError {
    AiError::InvalidInput {
        message: message.to_string(),
    }
}

pub(crate) fn invalid_config(message: &str) -> AiError {
    AiError::InvalidConfig {
        message: message.to_string(),
    }
}
