//! A small vault for the secrets of the Wren team app (AI keys, mail
//! passwords, the chat sign-in), locked by the system keychain.
//!
//! ```no_run
//! use wren_vault::{Vault, VaultKind};
//!
//! # fn demo() -> Result<(), wren_vault::VaultError> {
//! let vault = Vault::open(std::path::Path::new("/path/to/app/data"))?;
//! if vault.kind() == VaultKind::FileOnly {
//!     // Tell the person: no keychain, secrets are only as safe as the folder.
//! }
//! vault.set("ai.api_key", "sk-…")?;
//! let key = vault.get("ai.api_key")?;
//! # Ok(())
//! # }
//! ```
//!
//! How it works:
//!
//! - One random 32-byte key per vault, kept in the system keychain: service
//!   `Wren`, account `vault-` + 16 hex digits of the SHA-256 of the folder
//!   path. macOS: the classic login keychain. Windows: Credential Manager.
//!   Linux: Secret Service over D-Bus.
//! - All secrets sit in one file, `<dir>/vault.bin`: a JSON map
//!   (name -> text) sealed with XChaCha20-Poly1305 and a new random nonce on
//!   every write. Written to a temp file first and then renamed, readable
//!   only by this user.
//! - One key and one file means at most one keychain prompt, however many
//!   secrets there are. On macOS an app not signed with a paid Apple
//!   account can get one prompt per item, and again after each update.
//! - Linux with no Secret Service: the key goes to `<dir>/vault.key`
//!   instead, and [`Vault::kind`] says [`VaultKind::FileOnly`]. On macOS and
//!   Windows a keychain problem is always an error, never a quiet fallback.
//! - The key is read once and kept in memory, wiped on drop. Plain secrets
//!   in memory are wiped too where this crate holds them.
//! - If `vault.bin` is there but the key is gone or wrong, opening fails
//!   with [`VaultError::KeyMissing`] or [`VaultError::WrongKey`]. Nothing
//!   is deleted. [`Vault::reset`] starts over on purpose.
//!
//! Calls block (file and keychain work), and a keychain call can wait for
//! the person to answer a prompt. Call them off the UI thread.

mod error;
mod file;
mod key_store;
mod vault;

#[cfg(test)]
mod tests;

pub use error::{Result, VaultError};
pub use file::KEY_LEN;
pub use key_store::{FileKeyStore, KeyStore, KeychainKeyStore, MemoryKeyStore, SERVICE};
pub use vault::{keychain_account, Vault, VaultKind, VAULT_FILE_NAME};
