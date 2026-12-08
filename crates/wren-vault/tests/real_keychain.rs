//! Uses the REAL system keychain. Ignored by default. Run with:
//!
//! ```text
//! cargo test --test real_keychain -- --ignored --nocapture
//! ```
//!
//! The test makes one entry (service "Wren", a new account name for a new
//! temp folder) and always deletes it at the end, even when it fails. It
//! prints the account name (not secret), so you can check afterwards that
//! nothing is left, e.g. on macOS:
//! `security find-generic-password -s Wren -a <account>`.

use wren_vault::{keychain_account, KeyStore, KeychainKeyStore, Vault, VaultError, VaultKind};

/// Deletes the keychain entry when dropped, also after a failed assert.
struct DeleteEntryOnDrop(String);

impl Drop for DeleteEntryOnDrop {
    fn drop(&mut self) {
        match KeychainKeyStore::new(&self.0).and_then(|k| k.delete()) {
            Ok(()) => eprintln!("cleanup: keychain entry {} is gone", self.0),
            Err(e) => eprintln!("cleanup: could not delete keychain entry {}: {e}", self.0),
        }
    }
}

#[test]
#[ignore = "uses the real system keychain"]
fn real_keychain_round_trip() {
    let dir = tempfile::tempdir().unwrap();
    let account = keychain_account(dir.path()).unwrap();
    eprintln!("keychain account: {account}");
    let _cleanup = DeleteEntryOnDrop(account.clone());

    // First open: makes the key and puts it in the keychain.
    let vault = Vault::open(dir.path()).unwrap();
    assert_eq!(vault.kind(), VaultKind::Keychain);
    vault
        .set("test.name", "test value ✓ (not a real secret)")
        .unwrap();
    drop(vault);

    let entry = KeychainKeyStore::new(&account).unwrap();
    let saved_len = entry.get().unwrap().map(|k| k.len());
    assert_eq!(saved_len, Some(32), "a 32-byte key is in the keychain");

    // Second open: reads the key back from the keychain.
    let vault = Vault::open(dir.path()).unwrap();
    assert_eq!(vault.kind(), VaultKind::Keychain);
    assert_eq!(
        vault.get("test.name").unwrap().as_deref(),
        Some("test value ✓ (not a real secret)")
    );
    drop(vault);

    // The key is gone from the keychain: a clear error, the file stays.
    entry.delete().unwrap();
    assert_eq!(Vault::open(dir.path()).unwrap_err(), VaultError::KeyMissing);
    assert!(dir.path().join("vault.bin").exists());

    // Start over on purpose.
    Vault::reset(dir.path()).unwrap();
    let vault = Vault::open(dir.path()).unwrap();
    assert!(vault.names().unwrap().is_empty());

    // Destroy removes the file and the keychain entry.
    vault.destroy().unwrap();
    assert_eq!(entry.get().unwrap(), None);
    assert!(!dir.path().join("vault.bin").exists());
}

/// Linux: a vault that started with `vault.key` (no Secret Service back
/// then) moves its key into the Secret Service once there is one.
#[cfg(all(
    unix,
    not(any(target_os = "macos", target_os = "ios", target_os = "android"))
))]
#[test]
#[ignore = "uses the real system keychain"]
fn key_file_moves_into_secret_service() {
    use wren_vault::FileKeyStore;

    let dir = tempfile::tempdir().unwrap();
    let account = keychain_account(dir.path()).unwrap();
    eprintln!("keychain account: {account}");
    let _cleanup = DeleteEntryOnDrop(account.clone());

    let key_file = FileKeyStore::new(dir.path());
    let vault =
        Vault::open_with(dir.path(), Box::new(key_file.clone()), VaultKind::FileOnly).unwrap();
    vault.set("ai.key", "sk-test").unwrap();
    drop(vault);
    assert!(key_file.exists());

    let vault = Vault::open(dir.path()).unwrap();
    assert_eq!(vault.kind(), VaultKind::Keychain);
    assert!(!key_file.exists(), "the key file is wiped after the move");
    assert_eq!(vault.get("ai.key").unwrap().as_deref(), Some("sk-test"));
    vault.destroy().unwrap();
    assert_eq!(
        KeychainKeyStore::new(&account).unwrap().get().unwrap(),
        None
    );
}
