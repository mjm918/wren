//! Where the saved sign-in lives.
//!
//! The Matrix SDK does not keep the access token for us. We keep it, together
//! with the key that unlocks the local databases, behind the small
//! [`SecretStore`] trait. The only implementation here writes one JSON file
//! with `0600` permissions. An OS keychain version can be added later by
//! implementing the same three methods.

use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
};

use serde::{Deserialize, Serialize};

use crate::error::{Result, WrenError};

/// Everything needed to come back as the same user on the same device.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct StoredSession {
    pub homeserver: String,
    pub user_id: String,
    pub device_id: String,
    pub access_token: String,
    pub refresh_token: Option<String>,
    /// Random secret that unlocks the local SQLite databases (hex, 32 bytes).
    pub store_passphrase: String,
    /// Name of the folder under `<data_dir>/store/` with the databases of
    /// this sign-in. Every sign-in gets a new one, so an old database that
    /// is still closing can never get mixed up with a new one.
    pub store_id: String,
}

impl std::fmt::Debug for StoredSession {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Never print tokens or the store secret.
        f.debug_struct("StoredSession")
            .field("homeserver", &self.homeserver)
            .field("user_id", &self.user_id)
            .field("device_id", &self.device_id)
            .finish_non_exhaustive()
    }
}

/// A place to keep the saved session.
///
/// Calls are short and blocking. Implementations must be safe to call from
/// any thread.
pub trait SecretStore: Send + Sync + 'static {
    /// Read the saved session. `Ok(None)` when nothing is saved.
    fn load(&self) -> Result<Option<StoredSession>>;
    /// Save (or replace) the session.
    fn save(&self, session: &StoredSession) -> Result<()>;
    /// Forget the session. Not an error if nothing is saved.
    fn clear(&self) -> Result<()>;
}

/// Keeps the session in `<dir>/session.json`, readable only by the owner.
#[derive(Debug, Clone)]
pub struct FileSecretStore {
    path: PathBuf,
}

impl FileSecretStore {
    /// File name used inside the data folder.
    pub const FILE_NAME: &'static str = "session.json";

    /// Use `session.json` inside `dir`.
    pub fn new(dir: impl AsRef<Path>) -> Self {
        Self {
            path: dir.as_ref().join(Self::FILE_NAME),
        }
    }

    /// Full path of the session file.
    pub fn path(&self) -> &Path {
        &self.path
    }
}

impl SecretStore for FileSecretStore {
    fn load(&self) -> Result<Option<StoredSession>> {
        match fs::read(&self.path) {
            Ok(bytes) => {
                let session = serde_json::from_slice(&bytes).map_err(|e| {
                    WrenError::storage(format!("the saved session is damaged ({e})"))
                })?;
                Ok(Some(session))
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(WrenError::storage(e)),
        }
    }

    fn save(&self, session: &StoredSession) -> Result<()> {
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent)?;
        }
        let json = serde_json::to_vec_pretty(session).map_err(WrenError::storage)?;

        // Write to a temp file first, then rename, so a crash never leaves a
        // half-written session behind.
        let tmp = self.path.with_extension("json.tmp");
        {
            let mut options = fs::OpenOptions::new();
            options.write(true).create(true).truncate(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            let mut file = options.open(&tmp)?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                // `mode` above only applies when the file is new.
                file.set_permissions(fs::Permissions::from_mode(0o600))?;
            }
            file.write_all(&json)?;
            file.sync_all()?;
        }
        fs::rename(&tmp, &self.path)?;
        Ok(())
    }

    fn clear(&self) -> Result<()> {
        match fs::remove_file(&self.path) {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(WrenError::storage(e)),
        }
    }
}

/// Make a fresh random secret for the local databases (64 hex chars).
pub(crate) fn new_store_passphrase() -> Result<String> {
    let mut bytes = [0u8; 32];
    getrandom::fill(&mut bytes)
        .map_err(|e| WrenError::other(format!("no random numbers available: {e}")))?;
    Ok(hex_encode(&bytes))
}

pub(crate) fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

pub(crate) fn hex_decode(text: &str) -> Option<Vec<u8>> {
    if !text.len().is_multiple_of(2) {
        return None;
    }
    let digit = |c: u8| match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        b'A'..=b'F' => Some(c - b'A' + 10),
        _ => None,
    };
    text.as_bytes()
        .chunks(2)
        .map(|pair| Some(digit(pair[0])? << 4 | digit(pair[1])?))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> StoredSession {
        StoredSession {
            homeserver: "http://localhost:8008".into(),
            user_id: "@a:localhost".into(),
            device_id: "DEV".into(),
            access_token: "secret-token".into(),
            refresh_token: None,
            store_passphrase: new_store_passphrase().unwrap(),
            store_id: "abc123".into(),
        }
    }

    #[test]
    fn round_trip_and_clear() {
        let dir = tempfile::tempdir().unwrap();
        let store = FileSecretStore::new(dir.path());
        assert_eq!(store.load().unwrap(), None);

        let session = sample();
        store.save(&session).unwrap();
        assert_eq!(store.load().unwrap(), Some(session.clone()));

        // Saving again replaces the old one.
        let mut other = session;
        other.access_token = "other".into();
        store.save(&other).unwrap();
        assert_eq!(store.load().unwrap().unwrap().access_token, "other");

        store.clear().unwrap();
        assert_eq!(store.load().unwrap(), None);
        // Clearing twice is fine.
        store.clear().unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn file_is_private() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let store = FileSecretStore::new(dir.path());
        store.save(&sample()).unwrap();
        let mode = fs::metadata(store.path()).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600);
    }

    #[test]
    fn damaged_file_is_a_storage_error() {
        let dir = tempfile::tempdir().unwrap();
        let store = FileSecretStore::new(dir.path());
        fs::write(store.path(), b"not json").unwrap();
        assert!(matches!(store.load(), Err(WrenError::Storage { .. })));
    }

    #[test]
    fn debug_hides_secrets() {
        let text = format!("{:?}", sample());
        assert!(!text.contains("secret-token"));
        assert!(!text.contains("store_passphrase"));
    }

    #[test]
    fn passphrase_is_random_hex() {
        let a = new_store_passphrase().unwrap();
        let b = new_store_passphrase().unwrap();
        assert_ne!(a, b);
        assert_eq!(a.len(), 64);
        assert_eq!(hex_decode(&a).unwrap().len(), 32);
        assert_eq!(hex_encode(&hex_decode(&a).unwrap()), a);
        assert_eq!(hex_decode("zz"), None);
        assert_eq!(hex_decode("abc"), None);
    }
}
