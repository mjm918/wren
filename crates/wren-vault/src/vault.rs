//! The vault: many named secrets in one sealed file, `<dir>/vault.bin`.

use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
    sync::{Mutex, MutexGuard},
};

use sha2::{Digest, Sha256};
use zeroize::{Zeroize, Zeroizing};

use crate::{
    error::{Result, VaultError},
    file::{self, DirLock, Key, KEY_LEN},
    key_store::{FileKeyStore, KeyStore, KeychainKeyStore},
};

/// File name of the sealed secrets inside the vault folder.
pub const VAULT_FILE_NAME: &str = "vault.bin";
const LOCK_FILE_NAME: &str = "vault.lock";

/// May we fall back to `vault.key` when there is no keychain? Only where a
/// keychain can really be missing (Linux without a Secret Service). On
/// macOS and Windows a keychain problem is always an error.
const FILE_FALLBACK: bool = !cfg!(any(target_os = "macos", target_os = "windows"));

/// Where the key of a vault lives.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum VaultKind {
    /// In the system keychain. This is the normal case.
    Keychain,
    /// In `vault.key` next to the vault, because no keychain could be
    /// reached (Linux without a Secret Service). Anyone who can read the
    /// folder can open the vault. The app should tell the person.
    FileOnly,
}

/// Name of the keychain entry for a vault folder: `vault-` and the first 16
/// hex digits of the SHA-256 of the folder's full path.
///
/// A vault remembers this name inside `vault.bin`, so after the folder is
/// moved it still uses its first name.
pub fn keychain_account(dir: &Path) -> Result<String> {
    let full = fs::canonicalize(dir).or_else(|_| std::path::absolute(dir))?;
    let digest = Sha256::digest(full.to_string_lossy().as_bytes());
    Ok(format!("vault-{}", &file::hex(&digest)[..16]))
}

/// Many named secrets (name -> text), sealed in one file with one key.
///
/// The key is read once when the vault opens and then kept in memory. It is
/// wiped when the vault is dropped. The file is read again on every call,
/// so a second app window sees fresh values. Safe to share between threads
/// (put it in an `Arc`).
pub struct Vault {
    dir: PathBuf,
    kind: VaultKind,
    store: Box<dyn KeyStore>,
    state: Mutex<State>,
}

struct State {
    key: Key,
    /// Keychain entry name written into the header of `vault.bin`.
    account: String,
}

impl std::fmt::Debug for Vault {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Never print the key.
        f.debug_struct("Vault")
            .field("dir", &self.dir)
            .field("kind", &self.kind)
            .finish_non_exhaustive()
    }
}

/// The secrets as plain text, wiped from memory when dropped.
#[derive(Default)]
struct Entries(BTreeMap<String, String>);

impl Drop for Entries {
    fn drop(&mut self) {
        for value in self.0.values_mut() {
            value.zeroize();
        }
    }
}

/// The entries of an old plain JSON file, wiped from memory when dropped.
struct PlainEntries(BTreeMap<String, Option<String>>);

impl Drop for PlainEntries {
    fn drop(&mut self) {
        for value in self.0.values_mut().flatten() {
            value.zeroize();
        }
    }
}

impl Vault {
    /// Opens the vault in `dir` (made if needed), with its key in the
    /// system keychain. Makes a new key the first time.
    ///
    /// On Linux with no Secret Service the key goes to `<dir>/vault.key`
    /// and [`kind`](Self::kind) says [`VaultKind::FileOnly`]. When a Secret
    /// Service shows up later, the key is moved into it on the next open.
    ///
    /// On macOS this may show a keychain prompt ("Wren wants to use your
    /// confidential information…"). The call waits until the person
    /// answers, so do not call it on a UI thread.
    pub fn open(dir: &Path) -> Result<Vault> {
        fs::create_dir_all(dir)?;
        let dir = fs::canonicalize(dir)?;
        let account = match file::read_optional(&dir.join(VAULT_FILE_NAME))? {
            Some(bytes) => file::parse(&bytes)?.account,
            None => keychain_account(&dir)?,
        };
        match KeychainKeyStore::new(&account) {
            Ok(keychain) => {
                if FILE_FALLBACK {
                    let file_store = FileKeyStore::new(&dir);
                    if file_store.exists() && move_key(&dir, &file_store, &keychain).is_err() {
                        // Could not move it. Keep using the key file, so
                        // nothing gets locked out.
                        return Vault::open_with(&dir, Box::new(file_store), VaultKind::FileOnly);
                    }
                }
                Vault::open_with(&dir, Box::new(keychain), VaultKind::Keychain)
            }
            Err(_) if FILE_FALLBACK => {
                Vault::open_with(&dir, Box::new(FileKeyStore::new(&dir)), VaultKind::FileOnly)
            }
            Err(e) => Err(e),
        }
    }

    /// Opens the vault in `dir` with the key kept in `store`. `kind` is only
    /// what [`kind`](Self::kind) reports. For tests, and for apps that want
    /// their own key store.
    ///
    /// Fails with [`VaultError::KeyMissing`] when `vault.bin` is there but
    /// the store has no key, and with [`VaultError::WrongKey`] when the key
    /// does not open it. Nothing is ever deleted on failure.
    pub fn open_with(dir: &Path, store: Box<dyn KeyStore>, kind: VaultKind) -> Result<Vault> {
        fs::create_dir_all(dir)?;
        let dir = fs::canonicalize(dir)?;
        let path = dir.join(VAULT_FILE_NAME);
        let _lock = DirLock::take(&dir.join(LOCK_FILE_NAME), true)?;
        file::clean_old_temp_files(&path);
        file::clean_old_temp_files(&dir.join(FileKeyStore::FILE_NAME));

        let existing = file::read_optional(&path)?;
        let parsed = existing.as_deref().map(file::parse).transpose()?;
        let account = match &parsed {
            Some(p) => p.account.clone(),
            None => keychain_account(&dir)?,
        };

        let key = match store.get()? {
            Some(raw) => to_key(raw)?,
            None if parsed.is_some() => return Err(VaultError::KeyMissing),
            None => {
                let key = file::new_key()?;
                store.set(&key[..])?;
                // Read it back: a store that drops the key without an error
                // would lock the vault for good.
                let kept = match store.get()? {
                    Some(raw) => to_key(raw).is_ok_and(|back| *back == *key),
                    None => false,
                };
                if !kept {
                    let why = "the new key was not kept".to_string();
                    return Err(match kind {
                        VaultKind::Keychain => VaultError::Keychain(why),
                        VaultKind::FileOnly => VaultError::Io(why),
                    });
                }
                key
            }
        };

        match &parsed {
            // Check now that the key fits, so the app learns at start.
            Some(p) => drop(decode(&file::open_sealed(&key, p)?)?),
            // A new vault: write it now, so "file there" always means "key
            // saved".
            None => save(&path, &key, &account, &Entries::default())?,
        }

        Ok(Vault {
            dir,
            kind,
            store,
            state: Mutex::new(State { key, account }),
        })
    }

    /// Where the key lives.
    pub fn kind(&self) -> VaultKind {
        self.kind
    }

    /// The vault folder (full path).
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// Reads one secret. `Ok(None)` when there is none with that name.
    pub fn get(&self, name: &str) -> Result<Option<String>> {
        let state = self.state();
        let _lock = DirLock::take(&self.lock_path(), false)?;
        let mut entries = self.load(&state)?;
        // Take it out of our copy; the rest is wiped on drop.
        Ok(entries.0.remove(name))
    }

    /// Saves (or replaces) one secret.
    pub fn set(&self, name: &str, value: &str) -> Result<()> {
        check_name(name)?;
        let state = self.state();
        let _lock = DirLock::take(&self.lock_path(), true)?;
        let mut entries = self.load(&state)?;
        if let Some(mut old) = entries.0.insert(name.to_string(), value.to_string()) {
            old.zeroize();
        }
        save(&self.file_path(), &state.key, &state.account, &entries)
    }

    /// Forgets one secret. Not an error if there is none with that name.
    pub fn delete(&self, name: &str) -> Result<()> {
        let state = self.state();
        let _lock = DirLock::take(&self.lock_path(), true)?;
        let mut entries = self.load(&state)?;
        match entries.0.remove(name) {
            Some(mut old) => {
                old.zeroize();
                save(&self.file_path(), &state.key, &state.account, &entries)
            }
            None => Ok(()),
        }
    }

    /// Forgets every secret whose name starts with `prefix`. Returns how
    /// many were there. An empty `prefix` is refused, so a mistake can never
    /// empty the whole vault.
    pub fn delete_prefix(&self, prefix: &str) -> Result<usize> {
        if prefix.is_empty() {
            return Err(VaultError::Invalid("the start of the name is empty".into()));
        }
        let state = self.state();
        let _lock = DirLock::take(&self.lock_path(), true)?;
        let mut entries = self.load(&state)?;
        let names: Vec<String> = entries
            .0
            .keys()
            .filter(|name| name.starts_with(prefix))
            .cloned()
            .collect();
        if names.is_empty() {
            return Ok(0);
        }
        for name in &names {
            if let Some(mut old) = entries.0.remove(name) {
                old.zeroize();
            }
        }
        save(&self.file_path(), &state.key, &state.account, &entries)?;
        Ok(names.len())
    }

    /// Names of all saved secrets, sorted.
    pub fn names(&self) -> Result<Vec<String>> {
        let state = self.state();
        let _lock = DirLock::take(&self.lock_path(), false)?;
        let entries = self.load(&state)?;
        Ok(entries.0.keys().cloned().collect())
    }

    /// Copies the entries of an old plain JSON file (`{"name": "text"}`) in,
    /// then writes zeros over that file and deletes it. Returns how many
    /// entries were copied.
    ///
    /// - No file: returns `Ok(0)`.
    /// - A name that is already in the vault keeps its vault value (the
    ///   vault is newer than the old file).
    /// - `null` values are skipped.
    /// - Anything else that is not text (numbers, lists, a broken file):
    ///   [`VaultError::Invalid`], and the old file is left as it is.
    pub fn import_plain_json(&self, path: &Path) -> Result<usize> {
        let Some(bytes) = file::read_optional(path)? else {
            return Ok(0);
        };
        let bytes = Zeroizing::new(bytes);
        // The parser error is not passed on: it can quote the file.
        let old = PlainEntries(serde_json::from_slice(&bytes).map_err(|_| {
            VaultError::Invalid(format!(
                "{} is not a plain list of names and texts",
                path.display()
            ))
        })?);
        if old.0.keys().any(|name| name.is_empty()) {
            return Err(VaultError::Invalid(format!(
                "{} has an entry with an empty name",
                path.display()
            )));
        }

        let count = {
            let state = self.state();
            let _lock = DirLock::take(&self.lock_path(), true)?;
            let mut entries = self.load(&state)?;
            let mut count = 0;
            for (name, value) in &old.0 {
                if let Some(value) = value {
                    if !entries.0.contains_key(name) {
                        entries.0.insert(name.clone(), value.clone());
                        count += 1;
                    }
                }
            }
            if count > 0 {
                save(&self.file_path(), &state.key, &state.account, &entries)?;
            }
            count
        };
        // Only now, with everything safe in the vault, remove the old file.
        file::wipe_and_remove(path)?;
        Ok(count)
    }

    /// Deletes `vault.bin` and the key (keychain entry or `vault.key`). For
    /// "forget this computer" and for tests. All secrets are gone after.
    pub fn destroy(self) -> Result<()> {
        {
            let _state = self.state();
            let _lock = DirLock::take(&self.lock_path(), true)?;
            file::remove_if_there(&self.file_path())?;
            self.store.delete()?;
        }
        let _ = file::remove_if_there(&self.lock_path());
        Ok(())
    }

    /// Starts over on purpose, without the key: deletes `vault.bin`,
    /// `vault.key` and the keychain entry of the vault in `dir`. Use it when
    /// [`open`](Self::open) fails with [`VaultError::KeyMissing`] or
    /// [`VaultError::WrongKey`] and the person agrees to lose the saved
    /// secrets. Not an error if there is nothing to delete.
    pub fn reset(dir: &Path) -> Result<()> {
        reset_dir(dir, None)
    }

    /// Like [`reset`](Self::reset), but deletes the key from `store`
    /// instead of from the system keychain. The partner of
    /// [`open_with`](Self::open_with).
    pub fn reset_with(dir: &Path, store: &dyn KeyStore) -> Result<()> {
        reset_dir(dir, Some(store))
    }

    fn state(&self) -> MutexGuard<'_, State> {
        // The state is only a key and a name, so it is fine after a panic.
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn file_path(&self) -> PathBuf {
        self.dir.join(VAULT_FILE_NAME)
    }

    fn lock_path(&self) -> PathBuf {
        self.dir.join(LOCK_FILE_NAME)
    }

    /// Reads and opens `vault.bin`. A missing file is an empty vault.
    fn load(&self, state: &State) -> Result<Entries> {
        match file::read_optional(&self.file_path())? {
            Some(bytes) => {
                let parsed = file::parse(&bytes)?;
                decode(&file::open_sealed(&state.key, &parsed)?)
            }
            None => Ok(Entries::default()),
        }
    }
}

/// Deletes the files of the vault in `dir`, and its key: from `store` when
/// given, else from the system keychain.
fn reset_dir(dir: &Path, store: Option<&dyn KeyStore>) -> Result<()> {
    if !dir.exists() {
        return Ok(());
    }
    let dir = fs::canonicalize(dir)?;
    let path = dir.join(VAULT_FILE_NAME);
    let lock_path = dir.join(LOCK_FILE_NAME);
    let result = {
        let _lock = DirLock::take(&lock_path, true)?;
        // The entry named in the file, and the one for this folder (they
        // differ when the folder was moved).
        let mut accounts = vec![keychain_account(&dir)?];
        if let Some(bytes) = file::read_optional(&path)? {
            if let Ok(parsed) = file::parse(&bytes) {
                if parsed.account != accounts[0] {
                    accounts.push(parsed.account);
                }
            }
        }
        file::remove_if_there(&path)?;
        FileKeyStore::new(&dir).delete()?;

        match store {
            Some(store) => store.delete(),
            None => {
                let mut result = Ok(());
                for account in accounts {
                    match KeychainKeyStore::new(&account) {
                        Ok(keychain) => {
                            if let Err(e) = keychain.delete() {
                                result = Err(e);
                            }
                        }
                        // No keychain here: there is nothing in it to delete.
                        Err(_) if FILE_FALLBACK => {}
                        Err(e) => result = Err(e),
                    }
                }
                result
            }
        }
    };
    let _ = file::remove_if_there(&lock_path);
    result
}

/// Moves a leftover `vault.key` into the keychain (Linux, after a Secret
/// Service showed up). The file is wiped only after the keychain gives the
/// same key back.
fn move_key(dir: &Path, file_store: &FileKeyStore, keychain: &KeychainKeyStore) -> Result<()> {
    let _lock = DirLock::take(&dir.join(LOCK_FILE_NAME), true)?;
    let Some(raw) = file_store.get()? else {
        return Ok(());
    };
    let key = to_key(raw)?;
    match keychain.get()? {
        Some(raw) => {
            if *to_key(raw)? != *key {
                return Err(VaultError::Keychain(
                    "the keychain already has a different key".into(),
                ));
            }
        }
        None => {
            keychain.set(&key[..])?;
            let kept = match keychain.get()? {
                Some(raw) => to_key(raw).is_ok_and(|back| *back == *key),
                None => false,
            };
            if !kept {
                return Err(VaultError::Keychain("the key was not kept".into()));
            }
        }
    }
    file_store.delete()
}

/// Turns raw bytes from a key store into a key, and wipes the raw bytes.
fn to_key(raw: Vec<u8>) -> Result<Key> {
    let raw = Zeroizing::new(raw);
    if raw.len() != KEY_LEN {
        return Err(VaultError::Damaged(
            "the saved key has the wrong length".into(),
        ));
    }
    let mut key = Zeroizing::new([0u8; KEY_LEN]);
    key.copy_from_slice(&raw);
    Ok(key)
}

fn check_name(name: &str) -> Result<()> {
    if name.is_empty() {
        return Err(VaultError::Invalid("the name is empty".into()));
    }
    Ok(())
}

/// Plain bytes (JSON) to entries.
fn decode(plain: &[u8]) -> Result<Entries> {
    // The parser error is not passed on: it can quote a secret.
    serde_json::from_slice(plain)
        .map(Entries)
        .map_err(|_| VaultError::Damaged("the secrets inside are not in the right shape".into()))
}

/// Entries to JSON, sealed, written safely.
fn save(path: &Path, key: &Key, account: &str, entries: &Entries) -> Result<()> {
    // Room for the worst case (every char escaped as \u00XX) plus the 16
    // byte tag, so the buffer never grows and leaves copies behind.
    let room = 2
        + 16
        + entries
            .0
            .iter()
            .map(|(k, v)| 6 * (k.len() + v.len()) + 6)
            .sum::<usize>();
    let mut plain = Zeroizing::new(Vec::with_capacity(room));
    serde_json::to_writer(&mut *plain, &entries.0)
        .map_err(|e| VaultError::Io(format!("could not write the secrets: {e}")))?;
    let sealed = file::seal(key, account, plain)?;
    file::write_atomic(path, &sealed)
}
