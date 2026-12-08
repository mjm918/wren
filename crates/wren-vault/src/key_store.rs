//! Where the one key that locks the vault lives.
//!
//! - [`KeychainKeyStore`]: the system keychain (macOS Keychain, Windows
//!   Credential Manager, Secret Service on Linux).
//! - [`FileKeyStore`]: a `vault.key` file next to the vault. Only used on
//!   Linux when no Secret Service is running.
//! - [`MemoryKeyStore`]: in memory only, for tests.

use std::{
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};

use zeroize::Zeroizing;

use crate::{
    error::{Result, VaultError},
    file::{self, KEY_LEN},
};

/// Service name of every Wren entry in the system keychain.
pub const SERVICE: &str = "Wren";

/// A place that keeps the 32-byte key of a vault.
///
/// Calls are short and blocking (a keychain call can wait while the system
/// shows a prompt). Implementations must be safe to call from any thread.
pub trait KeyStore: Send + Sync {
    /// Read the key. `Ok(None)` when no key is saved.
    fn get(&self) -> Result<Option<Vec<u8>>>;
    /// Save (or replace) the key.
    fn set(&self, key: &[u8]) -> Result<()>;
    /// Forget the key. Not an error if none is saved.
    fn delete(&self) -> Result<()>;
}

/// Keeps the key in the system keychain, under service [`SERVICE`] and the
/// given account name.
pub struct KeychainKeyStore {
    account: String,
    entry: keyring_core::Entry,
}

impl std::fmt::Debug for KeychainKeyStore {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("KeychainKeyStore")
            .field("account", &self.account)
            .finish_non_exhaustive()
    }
}

impl KeychainKeyStore {
    /// Connects to the system keychain. On Linux this fails when no Secret
    /// Service is running. Does not read or write anything yet.
    pub fn new(account: &str) -> Result<Self> {
        if account.is_empty() {
            return Err(VaultError::Invalid("the keychain account is empty".into()));
        }
        let store = system_store().map_err(keychain_error)?;
        let entry =
            keyring_core::Entry::new_in_store(&store, SERVICE, account).map_err(keychain_error)?;
        Ok(Self {
            account: account.to_string(),
            entry,
        })
    }

    /// The account name of the keychain entry.
    pub fn account(&self) -> &str {
        &self.account
    }
}

impl KeyStore for KeychainKeyStore {
    fn get(&self) -> Result<Option<Vec<u8>>> {
        match self.entry.get_secret() {
            Ok(key) => Ok(Some(key)),
            Err(keyring_core::Error::NoEntry) => Ok(None),
            Err(e) => Err(keychain_error(e)),
        }
    }

    fn set(&self, key: &[u8]) -> Result<()> {
        self.entry.set_secret(key).map_err(keychain_error)
    }

    fn delete(&self) -> Result<()> {
        match self.entry.delete_credential() {
            Ok(()) | Err(keyring_core::Error::NoEntry) => Ok(()),
            Err(e) => Err(keychain_error(e)),
        }
    }
}

fn keychain_error(e: keyring_core::Error) -> VaultError {
    // `Display` of keyring errors never shows secret bytes.
    VaultError::Keychain(e.to_string())
}

/// The classic macOS keychain (the login keychain). It works for apps that
/// are not signed with a paid Apple account. The newer "data protection"
/// keychain does not, so it is not used.
#[cfg(target_os = "macos")]
fn system_store() -> keyring_core::Result<Arc<keyring_core::CredentialStore>> {
    let store: Arc<keyring_core::CredentialStore> =
        apple_native_keyring_store::keychain::Store::new()?;
    Ok(store)
}

/// Windows Credential Manager. The entry shows up as `vault-….Wren`.
#[cfg(target_os = "windows")]
fn system_store() -> keyring_core::Result<Arc<keyring_core::CredentialStore>> {
    let store: Arc<keyring_core::CredentialStore> = windows_native_keyring_store::Store::new()?;
    Ok(store)
}

/// Secret Service over D-Bus (GNOME Keyring, KWallet, KeePassXC). Making the
/// store opens the D-Bus connection, so it fails right away when there is no
/// Secret Service.
#[cfg(all(
    unix,
    not(any(target_os = "macos", target_os = "ios", target_os = "android"))
))]
fn system_store() -> keyring_core::Result<Arc<keyring_core::CredentialStore>> {
    let store: Arc<keyring_core::CredentialStore> =
        zbus_secret_service_keyring_store::Store::new()?;
    Ok(store)
}

/// Any other system: no keychain support.
#[cfg(not(any(
    target_os = "macos",
    target_os = "windows",
    all(
        unix,
        not(any(target_os = "macos", target_os = "ios", target_os = "android"))
    )
)))]
fn system_store() -> keyring_core::Result<Arc<keyring_core::CredentialStore>> {
    Err(keyring_core::Error::NotSupportedByStore(
        "this system has no keychain support in Wren".into(),
    ))
}

/// Keeps the key in `<dir>/vault.key`, readable only by this user. Much
/// weaker than a keychain: anyone who can read the folder can open the
/// vault. Used only when there is no keychain.
#[derive(Debug, Clone)]
pub struct FileKeyStore {
    path: PathBuf,
}

impl FileKeyStore {
    /// File name used inside the vault folder.
    pub const FILE_NAME: &'static str = "vault.key";

    /// Use `vault.key` inside `dir`.
    pub fn new(dir: &Path) -> Self {
        Self {
            path: dir.join(Self::FILE_NAME),
        }
    }

    /// Full path of the key file.
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// True when the key file is there.
    pub fn exists(&self) -> bool {
        self.path.exists()
    }
}

impl KeyStore for FileKeyStore {
    fn get(&self) -> Result<Option<Vec<u8>>> {
        // Read a little more than a key, so a wrong file shows up as wrong
        // instead of being read whole.
        match file::read_small(&self.path, KEY_LEN as u64)? {
            Some(bytes) => Ok(Some(bytes.to_vec())),
            None => Ok(None),
        }
    }

    fn set(&self, key: &[u8]) -> Result<()> {
        if let Some(dir) = self.path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        file::write_atomic(&self.path, key)
    }

    fn delete(&self) -> Result<()> {
        file::wipe_and_remove(&self.path)
    }
}

/// Keeps the key in memory only. For tests. Clones share the same key, so a
/// test can "reopen" a vault with the same store.
#[derive(Clone, Default)]
pub struct MemoryKeyStore {
    key: Arc<Mutex<Option<Zeroizing<Vec<u8>>>>>,
}

impl std::fmt::Debug for MemoryKeyStore {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("MemoryKeyStore").finish_non_exhaustive()
    }
}

impl MemoryKeyStore {
    /// An empty store.
    pub fn new() -> Self {
        Self::default()
    }

    /// A store that already holds `key`.
    pub fn with_key(key: &[u8]) -> Self {
        let store = Self::default();
        *store.lock() = Some(Zeroizing::new(key.to_vec()));
        store
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Option<Zeroizing<Vec<u8>>>> {
        // A panic in another test thread must not hide the key.
        self.key.lock().unwrap_or_else(|e| e.into_inner())
    }
}

impl KeyStore for MemoryKeyStore {
    fn get(&self) -> Result<Option<Vec<u8>>> {
        Ok(self.lock().as_ref().map(|k| k.to_vec()))
    }

    fn set(&self, key: &[u8]) -> Result<()> {
        *self.lock() = Some(Zeroizing::new(key.to_vec()));
        Ok(())
    }

    fn delete(&self) -> Result<()> {
        *self.lock() = None;
        Ok(())
    }
}
