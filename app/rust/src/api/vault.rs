//! The vault: secrets kept encrypted with a key in the system keychain
//! (macOS Keychain, Windows Credential Manager, Linux Secret Service). Holds
//! the AI and voice keys and the chat sign-in.
//!
//! One vault per app folder. The Rust core and the Dart side share it.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use wren_core::{FileSecretStore, SecretStore, StoredSession, WrenError};
use wren_vault::{Vault, VaultError, VaultKind};

use super::core::Failure;

static VAULTS: Mutex<Option<HashMap<PathBuf, Arc<Vault>>>> = Mutex::new(None);

impl From<VaultError> for Failure {
    fn from(e: VaultError) -> Self {
        let kind = match e {
            VaultError::KeyMissing | VaultError::WrongKey => "VaultLocked",
            VaultError::Keychain(_) => "Keychain",
            _ => "Vault",
        };
        Failure { kind: kind.into(), message: e.user_message() }
    }
}

fn blocking_failure() -> Failure {
    Failure { kind: "Other".into(), message: "The app could not reach its saved keys.".into() }
}

/// The vault of a folder, opened once. Blocks while the keychain answers
/// (on a Mac it may ask the person first), so call it off the main thread.
pub(crate) fn vault_at(dir: &Path) -> Result<Arc<Vault>, VaultError> {
    let dir = dir.to_path_buf();
    {
        let guard = VAULTS.lock().map_err(|_| VaultError::Io("locked".into()))?;
        if let Some(v) = guard.as_ref().and_then(|m| m.get(&dir)) {
            return Ok(v.clone());
        }
    }
    std::fs::create_dir_all(&dir).map_err(|e| VaultError::Io(e.to_string()))?;
    let vault = match Vault::open(&dir) {
        Ok(v) => v,
        // The key is gone (another computer, another user, a copied folder):
        // what was saved cannot be read any more. Start a new vault; the
        // person signs in again. A "Deny" in the keychain prompt is not this.
        Err(VaultError::KeyMissing | VaultError::WrongKey) => {
            Vault::reset(&dir)?;
            Vault::open(&dir)?
        }
        Err(e) => return Err(e),
    };
    let vault = Arc::new(vault);
    // Secrets that older versions kept in a plain file move in, and the file goes.
    let _ = vault.import_plain_json(&dir.join("keys.json"));
    let mut guard = VAULTS.lock().map_err(|_| VaultError::Io("locked".into()))?;
    let map = guard.get_or_insert_with(HashMap::new);
    Ok(map.entry(dir).or_insert(vault).clone())
}

async fn run<T: Send + 'static>(f: impl FnOnce() -> Result<T, VaultError> + Send + 'static) -> Result<T, Failure> {
    tokio::task::spawn_blocking(f).await.map_err(|_| blocking_failure())?.map_err(Failure::from)
}

/// Where the secrets of a folder are kept, for the Settings screen.
pub struct VaultInfo {
    /// True when the key is in the system keychain. False on a Linux
    /// computer without one: then the key is in a file next to the vault.
    pub in_keychain: bool,
}

/// Opens the vault of a folder. Moves in what older versions kept in
/// `keys.json`.
pub async fn vault_open(dir: String) -> Result<VaultInfo, Failure> {
    run(move || Ok(VaultInfo { in_keychain: vault_at(Path::new(&dir))?.kind() == VaultKind::Keychain })).await
}

pub async fn vault_get(dir: String, name: String) -> Result<Option<String>, Failure> {
    run(move || vault_at(Path::new(&dir))?.get(&name)).await
}

pub async fn vault_set(dir: String, name: String, value: String) -> Result<(), Failure> {
    run(move || vault_at(Path::new(&dir))?.set(&name, &value)).await
}

pub async fn vault_delete(dir: String, name: String) -> Result<(), Failure> {
    run(move || vault_at(Path::new(&dir))?.delete(&name)).await
}

/// Forgets every secret whose name starts with `prefix` and says how many
/// there were. The app uses it to clear what a part it no longer has left
/// behind. An empty `prefix` is an error.
pub async fn vault_delete_prefix(dir: String, prefix: String) -> Result<u32, Failure> {
    run(move || Ok(vault_at(Path::new(&dir))?.delete_prefix(&prefix)? as u32)).await
}

/// Removes a folder's vault and its key in the keychain. For tests, and for
/// "forget everything on this computer".
pub async fn vault_forget(dir: String) -> Result<(), Failure> {
    run(move || {
        let path = PathBuf::from(&dir);
        if let Ok(mut guard) = VAULTS.lock() {
            if let Some(m) = guard.as_mut() {
                m.remove(&path);
            }
        }
        if path.join(wren_vault::VAULT_FILE_NAME).exists() {
            Vault::reset(&path)?;
        }
        Ok(())
    })
    .await
}

/// The chat sign-in, kept in the vault. Older versions kept it in
/// `session.json`; it moves in on first use and the file goes.
pub(crate) struct VaultSecretStore {
    vault: Arc<Vault>,
    old: FileSecretStore,
}

const SESSION: &str = "chat.session";

impl VaultSecretStore {
    pub(crate) fn new(vault: Arc<Vault>, data_dir: &Path) -> Self {
        Self { vault, old: FileSecretStore::new(data_dir) }
    }
}

fn storage(e: impl std::fmt::Display) -> WrenError {
    WrenError::Storage { details: e.to_string() }
}

impl SecretStore for VaultSecretStore {
    fn load(&self) -> wren_core::Result<Option<StoredSession>> {
        if let Some(json) = self.vault.get(SESSION).map_err(storage)? {
            return serde_json::from_str(&json).map(Some).map_err(storage);
        }
        match self.old.load()? {
            Some(old) => {
                self.save(&old)?;
                self.old.clear()?;
                Ok(Some(old))
            }
            None => Ok(None),
        }
    }

    fn save(&self, session: &StoredSession) -> wren_core::Result<()> {
        let json = serde_json::to_string(session).map_err(storage)?;
        self.vault.set(SESSION, &json).map_err(storage)
    }

    fn clear(&self) -> wren_core::Result<()> {
        self.vault.delete(SESSION).map_err(storage)?;
        self.old.clear()
    }
}
