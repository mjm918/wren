//! One error type for the whole crate, in words a UI can show.
//!
//! No error ever holds the key or the text of a message.

use std::io;

/// What can go wrong. Every variant has a plain line in
/// [`IndexError::user_message`].
#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error)]
pub enum IndexError {
    /// The key does not open the index file. Either it is the wrong key, or
    /// the file is damaged. The two look the same to us. The index can
    /// always be built again: see [`Index::open_or_rebuild`](crate::Index::open_or_rebuild).
    #[error("the key does not open the search index")]
    WrongKey,
    /// What the caller passed in cannot work (empty id, a vector of the
    /// wrong length). Holds what was wrong.
    #[error("invalid input: {0}")]
    Invalid(String),
    /// The database refused something. Holds the reason from SQLite.
    #[error("search index error: {0}")]
    Database(String),
    /// The model is not in its folder yet, or a file is missing. Word
    /// search works without it. Holds what is missing.
    #[error("the search model is not ready: {0}")]
    ModelMissing(String),
    /// A model file does not have the size or the SHA-256 we pinned. It is
    /// never loaded. Holds the file name.
    #[error("a search model file failed its check: {0}")]
    ModelCheckFailed(String),
    /// The model could not be loaded or run. Holds the reason.
    #[error("the search model failed: {0}")]
    Model(String),
    /// The model download failed (no network, the server said no). Holds
    /// the reason. What was downloaded so far is kept for the next try.
    #[error("the model download failed: {0}")]
    Download(String),
    /// The caller stopped the download. What was downloaded so far is kept.
    #[error("the model download was stopped")]
    Cancelled,
    /// Reading or writing a file failed. Holds the reason.
    #[error("file error: {0}")]
    Io(String),
}

/// Shorthand used by every function of this crate.
pub type Result<T> = std::result::Result<T, IndexError>;

impl IndexError {
    /// A short line in plain English, ready to show to the user.
    pub fn user_message(&self) -> String {
        match self {
            IndexError::WrongKey => {
                "The search index could not be opened. It will be built again.".to_string()
            }
            IndexError::Invalid(what) => format!("This cannot be searched or stored: {what}"),
            IndexError::Database(_) => {
                "The search index had a problem. Try again, or build it again in Settings."
                    .to_string()
            }
            IndexError::ModelMissing(_) => {
                "Smart search is not downloaded yet. Search by exact words still works.".to_string()
            }
            IndexError::ModelCheckFailed(_) => {
                "The smart search download is damaged. Download it again.".to_string()
            }
            IndexError::Model(_) => {
                "Smart search could not start. Search by exact words still works.".to_string()
            }
            IndexError::Download(_) => {
                "The smart search download did not finish. Check the internet and try again."
                    .to_string()
            }
            IndexError::Cancelled => "The download was stopped.".to_string(),
            IndexError::Io(_) => {
                "Could not read or write the search index. Check that the disk is not full."
                    .to_string()
            }
        }
    }
}

impl From<io::Error> for IndexError {
    fn from(e: io::Error) -> Self {
        IndexError::Io(e.to_string())
    }
}

impl From<rusqlite::Error> for IndexError {
    fn from(e: rusqlite::Error) -> Self {
        // SQLCipher reports a wrong key as "file is not a database".
        if let rusqlite::Error::SqliteFailure(code, _) = &e {
            if code.code == rusqlite::ErrorCode::NotADatabase {
                return IndexError::WrongKey;
            }
        }
        IndexError::Database(e.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn user_messages_are_plain() {
        let all = [
            IndexError::WrongKey,
            IndexError::Invalid("the id is empty".into()),
            IndexError::Database("SQLITE_FULL".into()),
            IndexError::ModelMissing("onnx/model.onnx".into()),
            IndexError::ModelCheckFailed("onnx/model.onnx".into()),
            IndexError::Model("bad graph".into()),
            IndexError::Download("dns error".into()),
            IndexError::Cancelled,
            IndexError::Io("disk full".into()),
        ];
        for e in &all {
            let msg = e.user_message();
            assert!(!msg.is_empty());
            assert!(msg.ends_with('.') || msg.contains(": "), "{msg}");
        }
        // Technical detail stays out of what the user reads.
        assert!(!IndexError::Database("SQLITE_FULL".into())
            .user_message()
            .contains("SQLITE"));
        assert!(!IndexError::Download("dns error".into())
            .user_message()
            .contains("dns"));
    }
}
