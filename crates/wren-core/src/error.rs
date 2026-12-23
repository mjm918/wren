//! The one error type of the crate.
//!
//! Messages are written for normal people, not developers. Technical details
//! go to the log (`tracing`), not into the message.

use std::fmt;

use matrix_sdk::ruma::api::error::ErrorKind;

/// Everything that can go wrong in `wren-core`.
///
/// `Display` gives a short sentence that can be shown to the user as it is.
#[derive(Debug, Clone, PartialEq)]
pub enum WrenError {
    /// No one is signed in.
    NotLoggedIn,
    /// Someone is already signed in on this data folder.
    AlreadyLoggedIn,
    /// Wrong name or password.
    WrongCredentials,
    /// The name is already used by someone else.
    UserNameTaken,
    /// The sign-up token is wrong or used up.
    BadRegistrationToken,
    /// The server asks for a sign-up step this app cannot do.
    UnsupportedLoginFlow { details: String },
    /// The saved sign-in is no longer valid. The user has to sign in again.
    SessionExpired,
    /// The server could not be reached.
    Network { details: String },
    /// The server said no.
    Forbidden { details: String },
    /// The thing asked for does not exist (room, message, user, file).
    NotFound { what: String },
    /// The input is not valid (bad id, bad JSON, empty text).
    InvalidInput { details: String },
    /// Too many requests. Try again a bit later.
    RateLimited,
    /// The recovery key is wrong.
    WrongRecoveryKey,
    /// A backup already exists on the server. Use the recovery key instead.
    BackupExists,
    /// Something went wrong with the device check.
    Verification { details: String },
    /// Reading or writing a local file failed.
    Storage { details: String },
    /// Search could not do it. The message is the whole sentence.
    Search { message: String },
    /// The server has no call (LiveKit) service.
    CallsNotSetUp,
    /// It took too long.
    Timeout,
    /// The server answered with an error we have no better name for.
    Server { details: String },
    /// Anything else.
    Other { details: String },
}

/// Shorthand used by every function of this crate.
pub type Result<T> = std::result::Result<T, WrenError>;

impl fmt::Display for WrenError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotLoggedIn => write!(f, "You are not signed in."),
            Self::AlreadyLoggedIn => write!(f, "You are already signed in."),
            Self::WrongCredentials => write!(f, "Wrong name or password."),
            Self::UserNameTaken => write!(f, "This name is already taken."),
            Self::BadRegistrationToken => write!(f, "The sign-up code is wrong."),
            Self::UnsupportedLoginFlow { details } => {
                write!(
                    f,
                    "This server needs a sign-in step this app cannot do. ({details})"
                )
            }
            Self::SessionExpired => write!(f, "You were signed out. Please sign in again."),
            Self::Network { .. } => {
                write!(
                    f,
                    "Cannot reach the server. Check your connection and try again."
                )
            }
            Self::Forbidden { details } => {
                write!(f, "You are not allowed to do this. ({details})")
            }
            Self::NotFound { what } => write!(f, "Could not find {what}."),
            Self::InvalidInput { details } => write!(f, "That does not look right: {details}"),
            Self::RateLimited => write!(f, "Too many tries. Please wait a moment and try again."),
            Self::WrongRecoveryKey => write!(f, "The recovery key is wrong."),
            Self::BackupExists => {
                write!(
                    f,
                    "A backup already exists. Enter your recovery key instead."
                )
            }
            Self::Verification { details } => {
                write!(f, "The device check did not work. ({details})")
            }
            Self::Storage { details } => {
                write!(f, "Could not read or save data on this device. ({details})")
            }
            Self::Search { message } => write!(f, "{message}"),
            Self::CallsNotSetUp => write!(f, "This team's server has no calls set up."),
            Self::Timeout => write!(f, "This took too long. Please try again."),
            Self::Server { details } => write!(f, "The server reported a problem. ({details})"),
            Self::Other { details } => write!(f, "Something went wrong. ({details})"),
        }
    }
}

impl std::error::Error for WrenError {}

impl WrenError {
    pub(crate) fn other(e: impl fmt::Display) -> Self {
        Self::Other {
            details: e.to_string(),
        }
    }

    pub(crate) fn invalid(details: impl Into<String>) -> Self {
        Self::InvalidInput {
            details: details.into(),
        }
    }

    pub(crate) fn not_found(what: impl Into<String>) -> Self {
        Self::NotFound { what: what.into() }
    }

    pub(crate) fn storage(e: impl fmt::Display) -> Self {
        Self::Storage {
            details: e.to_string(),
        }
    }

    /// Same mapping as `From<matrix_sdk::Error>`, for errors we only hold by
    /// reference (send failures in the timeline).
    pub(crate) fn from_sdk_ref(e: &matrix_sdk::Error) -> Self {
        if let Some(kind) = e.client_api_error_kind() {
            return Self::from_kind(kind, &e.to_string()).unwrap_or_else(|| Self::Server {
                details: e.to_string(),
            });
        }
        match e {
            matrix_sdk::Error::Http(http)
                if matches!(**http, matrix_sdk::HttpError::Reqwest(_)) =>
            {
                Self::Network {
                    details: e.to_string(),
                }
            }
            other => Self::Other {
                details: other.to_string(),
            },
        }
    }

    /// Map a Matrix error code to one of our errors.
    fn from_kind(kind: &ErrorKind, message: &str) -> Option<Self> {
        Some(match kind {
            ErrorKind::Forbidden => Self::Forbidden {
                details: message.to_owned(),
            },
            ErrorKind::UnknownToken(_) | ErrorKind::MissingToken => Self::SessionExpired,
            ErrorKind::UserInUse => Self::UserNameTaken,
            ErrorKind::InvalidUsername => Self::invalid("this name cannot be used"),
            ErrorKind::NotFound => Self::NotFound {
                what: "what you asked for".to_owned(),
            },
            ErrorKind::LimitExceeded(_) => Self::RateLimited,
            ErrorKind::Unauthorized => Self::Forbidden {
                details: message.to_owned(),
            },
            _ => return None,
        })
    }
}

impl From<matrix_sdk::HttpError> for WrenError {
    fn from(e: matrix_sdk::HttpError) -> Self {
        tracing::debug!(error = ?e, "http error");
        if let Some(kind) = e.client_api_error_kind() {
            let message = e
                .as_client_api_error()
                .map(|err| err.to_string())
                .unwrap_or_else(|| e.to_string());
            if let Some(mapped) = Self::from_kind(kind, &message) {
                return mapped;
            }
            return Self::Server { details: message };
        }
        match &e {
            matrix_sdk::HttpError::Reqwest(_) => Self::Network {
                details: e.to_string(),
            },
            _ => Self::Server {
                details: e.to_string(),
            },
        }
    }
}

impl From<matrix_sdk::Error> for WrenError {
    fn from(e: matrix_sdk::Error) -> Self {
        match e {
            matrix_sdk::Error::Http(http) => (*http).into(),
            matrix_sdk::Error::AuthenticationRequired => Self::NotLoggedIn,
            other => {
                tracing::debug!(error = ?other, "sdk error");
                Self::Other {
                    details: other.to_string(),
                }
            }
        }
    }
}

impl From<matrix_sdk::ClientBuildError> for WrenError {
    fn from(e: matrix_sdk::ClientBuildError) -> Self {
        tracing::debug!(error = ?e, "client build error");
        match e {
            matrix_sdk::ClientBuildError::Http(http) => http.into(),
            matrix_sdk::ClientBuildError::Url(_)
            | matrix_sdk::ClientBuildError::MissingHomeserver => {
                Self::invalid("the server address is not valid")
            }
            matrix_sdk::ClientBuildError::SqliteStore(err) => Self::storage(err),
            other => Self::Network {
                details: other.to_string(),
            },
        }
    }
}

impl From<matrix_sdk_ui::timeline::Error> for WrenError {
    fn from(e: matrix_sdk_ui::timeline::Error) -> Self {
        tracing::debug!(error = ?e, "timeline error");
        Self::Other {
            details: e.to_string(),
        }
    }
}

impl From<matrix_sdk::event_cache::EventCacheError> for WrenError {
    fn from(e: matrix_sdk::event_cache::EventCacheError) -> Self {
        tracing::debug!(error = ?e, "event cache error");
        Self::Other {
            details: e.to_string(),
        }
    }
}

impl From<matrix_sdk::encryption::recovery::RecoveryError> for WrenError {
    fn from(e: matrix_sdk::encryption::recovery::RecoveryError) -> Self {
        use matrix_sdk::encryption::recovery::RecoveryError as R;
        tracing::debug!(error = ?e, "recovery error");
        match e {
            R::BackupExistsOnServer => Self::BackupExists,
            R::Sdk(err) => err.into(),
            R::SecretStorage(_) => Self::WrongRecoveryKey,
        }
    }
}

impl From<std::io::Error> for WrenError {
    fn from(e: std::io::Error) -> Self {
        Self::storage(e)
    }
}

impl From<serde_json::Error> for WrenError {
    fn from(e: serde_json::Error) -> Self {
        Self::invalid(format!("bad JSON ({e})"))
    }
}

impl From<matrix_sdk::IdParseError> for WrenError {
    fn from(e: matrix_sdk::IdParseError) -> Self {
        Self::invalid(format!("bad id ({e})"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn messages_are_plain_english() {
        assert_eq!(
            WrenError::WrongCredentials.to_string(),
            "Wrong name or password."
        );
        assert_eq!(WrenError::NotLoggedIn.to_string(), "You are not signed in.");
        assert!(WrenError::not_found("the room")
            .to_string()
            .contains("the room"));
    }

    #[test]
    fn is_std_error() {
        fn takes_err(_: &dyn std::error::Error) {}
        takes_err(&WrenError::Timeout);
    }
}
