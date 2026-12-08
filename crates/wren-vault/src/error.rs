//! One error type for the whole crate, in words a UI can show.
//!
//! No error ever holds a secret value. Messages may hold a file path or a
//! reason from the system.

use std::io;

/// What can go wrong. Every variant has a plain line in
/// [`VaultError::user_message`].
#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error)]
pub enum VaultError {
    /// `vault.bin` is there, but its key is gone from the keychain (or from
    /// `vault.key`). Nothing was deleted. The app can call
    /// [`Vault::reset`](crate::Vault::reset) to start over on purpose.
    #[error("the key for the vault is missing")]
    KeyMissing,
    /// The key does not open `vault.bin`. Either it is the wrong key, or
    /// someone changed the file. The two look the same to us.
    #[error("the key does not open the vault")]
    WrongKey,
    /// `vault.bin` or the saved key is not in the shape we expect. Holds
    /// what was wrong.
    #[error("the vault is damaged: {0}")]
    Damaged(String),
    /// The system keychain could not be used (locked, the person said
    /// "Deny", or the system failed). Holds the reason from the system.
    #[error("keychain error: {0}")]
    Keychain(String),
    /// What the caller passed in cannot work (empty name, an old file that
    /// is not a plain list of names and texts). Holds what was wrong.
    #[error("invalid input: {0}")]
    Invalid(String),
    /// Reading or writing a file failed. Holds the reason.
    #[error("file error: {0}")]
    Io(String),
}

/// Shorthand used by every function of this crate.
pub type Result<T> = std::result::Result<T, VaultError>;

impl VaultError {
    /// A short line in plain English, ready to show to the user.
    pub fn user_message(&self) -> String {
        match self {
            VaultError::KeyMissing => {
                "Your saved passwords and keys are locked, and the key to open them is gone. \
                 You can start over, but then you need to sign in again."
                    .to_string()
            }
            VaultError::WrongKey => {
                "Your saved passwords and keys could not be opened. The key does not fit, \
                 or the file was changed."
                    .to_string()
            }
            VaultError::Damaged(_) => {
                "The file with your saved passwords and keys is damaged.".to_string()
            }
            VaultError::Keychain(_) => {
                "Could not use the system keychain. If a keychain window asked, choose Allow \
                 and try again."
                    .to_string()
            }
            VaultError::Invalid(what) => format!("This cannot be saved: {what}"),
            VaultError::Io(_) => {
                "Could not read or write your saved passwords and keys. Check that the disk \
                 is not full and try again."
                    .to_string()
            }
        }
    }
}

impl From<io::Error> for VaultError {
    fn from(e: io::Error) -> Self {
        VaultError::Io(e.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn user_messages_are_plain() {
        let all = [
            VaultError::KeyMissing,
            VaultError::WrongKey,
            VaultError::Damaged("too short".into()),
            VaultError::Keychain("errSecAuthFailed".into()),
            VaultError::Invalid("the name is empty".into()),
            VaultError::Io("disk full".into()),
        ];
        for e in &all {
            let msg = e.user_message();
            assert!(!msg.is_empty());
            assert!(msg.ends_with('.') || msg.contains(": "), "{msg}");
        }
        // Technical detail stays out of what the user reads.
        assert!(!VaultError::Keychain("errSecAuthFailed".into())
            .user_message()
            .contains("errSec"));
        assert!(!VaultError::Damaged("too short".into())
            .user_message()
            .contains("short"));
    }
}
