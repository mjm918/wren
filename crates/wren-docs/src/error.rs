//! The one error type of this crate.

/// What can go wrong. Each one has a short, plain line.
#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error)]
pub enum Error {
    /// The document JSON could not be read. Holds why.
    #[error("bad document: {0}")]
    BadJson(String),
    /// The bytes are not a Loro update or snapshot, or they are broken.
    #[error("bad update: {0}")]
    BadUpdate(String),
    /// The version bytes could not be read.
    #[error("bad version: {0}")]
    BadVersion(String),
    /// Loro said no to something we asked. This is a bug in this crate.
    /// Holds Loro's own words for the logs.
    #[error("internal error: {0}")]
    Internal(String),
}

/// Short for `Result<T, Error>`.
pub type Result<T> = std::result::Result<T, Error>;

impl From<loro::LoroError> for Error {
    fn from(e: loro::LoroError) -> Self {
        Error::Internal(e.to_string())
    }
}
