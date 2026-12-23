//! Tests of the vault with an in-memory key store (no real keychain).

use std::{
    fs,
    path::Path,
    sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    },
    thread,
};

use crate::{
    keychain_account, FileKeyStore, KeyStore, MemoryKeyStore, Result, Vault, VaultError, VaultKind,
    KEY_LEN, VAULT_FILE_NAME,
};

fn open(dir: &Path, store: &MemoryKeyStore) -> Result<Vault> {
    Vault::open_with(dir, Box::new(store.clone()), VaultKind::Keychain)
}

fn vault_bytes(dir: &Path) -> Vec<u8> {
    fs::read(dir.join(VAULT_FILE_NAME)).unwrap()
}

/// File names in a folder, sorted.
fn files_in(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().to_string())
        .collect();
    names.sort();
    names
}

/// A key store that counts how often the key is read.
struct CountingStore {
    inner: MemoryKeyStore,
    reads: Arc<AtomicUsize>,
}

impl KeyStore for CountingStore {
    fn get(&self) -> Result<Option<Vec<u8>>> {
        self.reads.fetch_add(1, Ordering::SeqCst);
        self.inner.get()
    }
    fn set(&self, key: &[u8]) -> Result<()> {
        self.inner.set(key)
    }
    fn delete(&self) -> Result<()> {
        self.inner.delete()
    }
}

#[test]
fn round_trip() {
    let dir = tempfile::tempdir().unwrap();
    let store = MemoryKeyStore::new();
    let vault = open(dir.path(), &store).unwrap();
    assert_eq!(vault.kind(), VaultKind::Keychain);
    assert_eq!(vault.get("ai.key").unwrap(), None);

    vault.set("ai.key", "sk-test-123").unwrap();
    assert_eq!(vault.get("ai.key").unwrap().as_deref(), Some("sk-test-123"));

    // Setting again replaces.
    vault.set("ai.key", "sk-test-456").unwrap();
    assert_eq!(vault.get("ai.key").unwrap().as_deref(), Some("sk-test-456"));

    // A new vault on the same folder and key sees the same data.
    drop(vault);
    let vault = open(dir.path(), &store).unwrap();
    assert_eq!(vault.get("ai.key").unwrap().as_deref(), Some("sk-test-456"));
    // The key was made once and is 32 bytes.
    assert_eq!(store.get().unwrap().unwrap().len(), KEY_LEN);
}

#[test]
fn secrets_are_not_in_the_file_as_text() {
    let dir = tempfile::tempdir().unwrap();
    let vault = open(dir.path(), &MemoryKeyStore::new()).unwrap();
    vault.set("voice.key", "hunter2-very-plain").unwrap();
    let bytes = vault_bytes(dir.path());
    let text = String::from_utf8_lossy(&bytes);
    assert!(!text.contains("hunter2"));
    assert!(!text.contains("voice.key"), "names are sealed too");
}

#[test]
fn many_names() {
    let dir = tempfile::tempdir().unwrap();
    let store = MemoryKeyStore::new();
    let vault = open(dir.path(), &store).unwrap();
    for i in 0..300 {
        vault
            .set(&format!("name-{i:03}"), &format!("value {i}"))
            .unwrap();
    }
    let vault = {
        drop(vault);
        open(dir.path(), &store).unwrap()
    };
    let names = vault.names().unwrap();
    assert_eq!(names.len(), 300);
    for i in 0..300 {
        assert_eq!(
            vault.get(&format!("name-{i:03}")).unwrap(),
            Some(format!("value {i}"))
        );
    }
}

#[test]
fn unicode_and_odd_values() {
    let dir = tempfile::tempdir().unwrap();
    let vault = open(dir.path(), &MemoryKeyStore::new()).unwrap();
    let samples = [
        ("emoji", "🔑 key ✓ 🦀"),
        ("bangla", "পাসওয়ার্ড"),
        ("chinese", "密码"),
        ("quotes", "say \"hi\" and \\ back\\slash"),
        ("control", "line\nnext\ttab\u{0}nul\u{1b}esc"),
        ("empty", ""),
        ("long", &"x".repeat(100_000)),
        ("名前 with spaces", "name can be unicode too"),
    ];
    for (name, value) in samples {
        vault.set(name, value).unwrap();
    }
    for (name, value) in samples {
        assert_eq!(vault.get(name).unwrap().as_deref(), Some(value), "{name}");
    }
}

#[test]
fn delete_and_names() {
    let dir = tempfile::tempdir().unwrap();
    let vault = open(dir.path(), &MemoryKeyStore::new()).unwrap();
    assert!(vault.names().unwrap().is_empty());
    vault.set("b", "2").unwrap();
    vault.set("a", "1").unwrap();
    vault.set("c", "3").unwrap();
    assert_eq!(vault.names().unwrap(), ["a", "b", "c"]);

    vault.delete("b").unwrap();
    assert_eq!(vault.get("b").unwrap(), None);
    assert_eq!(vault.names().unwrap(), ["a", "c"]);
    // Deleting what is not there is fine and does not rewrite the file.
    let before = vault_bytes(dir.path());
    vault.delete("nope").unwrap();
    assert_eq!(vault_bytes(dir.path()), before);
}

#[test]
fn delete_prefix_takes_only_names_that_start_with_it() {
    let dir = tempfile::tempdir().unwrap();
    let vault = open(dir.path(), &MemoryKeyStore::new()).unwrap();
    vault.set("old:a@example.test", "pw-a").unwrap();
    vault.set("old:b@example.test", "pw-b").unwrap();
    vault.set("old", "no colon").unwrap();
    vault.set("ai.old:key", "sk-test").unwrap();
    vault.set("chat.session", "{}").unwrap();

    assert_eq!(vault.delete_prefix("old:").unwrap(), 2);
    assert_eq!(
        vault.names().unwrap(),
        ["ai.old:key", "chat.session", "old"]
    );
    assert_eq!(vault.get("ai.old:key").unwrap().as_deref(), Some("sk-test"));

    // Nothing left with that start: fine, and the file is not written again.
    let before = vault_bytes(dir.path());
    assert_eq!(vault.delete_prefix("old:").unwrap(), 0);
    assert_eq!(vault_bytes(dir.path()), before);

    // An empty start would mean "everything", so it is refused.
    assert!(matches!(
        vault.delete_prefix(""),
        Err(VaultError::Invalid(_))
    ));
    assert_eq!(vault.names().unwrap().len(), 3);
}

#[test]
fn empty_name_is_invalid() {
    let dir = tempfile::tempdir().unwrap();
    let vault = open(dir.path(), &MemoryKeyStore::new()).unwrap();
    assert!(matches!(vault.set("", "x"), Err(VaultError::Invalid(_))));
}

#[test]
fn tampered_file_fails_clearly() {
    let dir = tempfile::tempdir().unwrap();
    let store = MemoryKeyStore::new();
    let vault = open(dir.path(), &store).unwrap();
    vault.set("token", "abc").unwrap();
    let good = vault_bytes(dir.path());
    let path = dir.path().join(VAULT_FILE_NAME);

    // One flipped bit in the sealed data.
    let mut bad = good.clone();
    let last = bad.len() - 1;
    bad[last] ^= 0x01;
    fs::write(&path, &bad).unwrap();
    assert_eq!(vault.get("token").unwrap_err(), VaultError::WrongKey);
    assert_eq!(open(dir.path(), &store).unwrap_err(), VaultError::WrongKey);
    // A write does not paper over it either.
    assert_eq!(vault.set("other", "x").unwrap_err(), VaultError::WrongKey);
    // Nothing was wiped.
    assert_eq!(vault_bytes(dir.path()), bad);

    // Cut short.
    fs::write(&path, &good[..20]).unwrap();
    assert!(matches!(vault.get("token"), Err(VaultError::Damaged(_))));

    // Not a vault at all.
    fs::write(&path, b"{\"token\":\"abc\"}").unwrap();
    assert!(matches!(
        open(dir.path(), &store),
        Err(VaultError::Damaged(_))
    ));

    // The good file works again.
    fs::write(&path, &good).unwrap();
    assert_eq!(vault.get("token").unwrap().as_deref(), Some("abc"));
}

#[test]
fn wrong_key_fails() {
    let dir = tempfile::tempdir().unwrap();
    let vault = open(dir.path(), &MemoryKeyStore::new()).unwrap();
    vault.set("token", "abc").unwrap();
    drop(vault);
    let before = vault_bytes(dir.path());

    let other = MemoryKeyStore::with_key(&[9u8; KEY_LEN]);
    assert_eq!(open(dir.path(), &other).unwrap_err(), VaultError::WrongKey);

    // A key of the wrong size is reported, not used.
    let short = MemoryKeyStore::with_key(&[1u8; 5]);
    assert!(matches!(
        open(dir.path(), &short),
        Err(VaultError::Damaged(_))
    ));

    assert_eq!(vault_bytes(dir.path()), before, "nothing was wiped");
}

#[test]
fn missing_key_fails_and_reset_starts_over() {
    let dir = tempfile::tempdir().unwrap();
    let vault = open(dir.path(), &MemoryKeyStore::new()).unwrap();
    vault.set("token", "abc").unwrap();
    drop(vault);
    let before = vault_bytes(dir.path());

    // The key is gone (say the keychain was cleared).
    let empty = MemoryKeyStore::new();
    assert_eq!(
        open(dir.path(), &empty).unwrap_err(),
        VaultError::KeyMissing
    );
    assert_eq!(vault_bytes(dir.path()), before, "nothing was wiped");
    assert_eq!(empty.get().unwrap(), None, "no new key was made");

    // Starting over on purpose.
    let old_store = MemoryKeyStore::with_key(&[3u8; KEY_LEN]);
    Vault::reset_with(dir.path(), &old_store).unwrap();
    assert!(
        files_in(dir.path()).is_empty(),
        "{:?}",
        files_in(dir.path())
    );
    assert_eq!(old_store.get().unwrap(), None, "the store's key is deleted");
    let vault = open(dir.path(), &empty).unwrap();
    assert!(vault.names().unwrap().is_empty());
    // Reset on a folder that is not there is fine.
    Vault::reset_with(&dir.path().join("not-here"), &empty).unwrap();
}

#[test]
fn key_is_read_once() {
    let dir = tempfile::tempdir().unwrap();
    let inner = MemoryKeyStore::new();
    let reads = Arc::new(AtomicUsize::new(0));
    let store = CountingStore {
        inner: inner.clone(),
        reads: reads.clone(),
    };
    let vault = Vault::open_with(dir.path(), Box::new(store), VaultKind::Keychain).unwrap();
    let after_open = reads.load(Ordering::SeqCst);
    for i in 0..20 {
        vault.set(&format!("n{i}"), "v").unwrap();
        vault.get(&format!("n{i}")).unwrap();
    }
    vault.names().unwrap();
    assert_eq!(
        reads.load(Ordering::SeqCst),
        after_open,
        "the key is cached"
    );
}

#[test]
fn writes_are_atomic_and_private() {
    let dir = tempfile::tempdir().unwrap();
    let vault = open(dir.path(), &MemoryKeyStore::new()).unwrap();
    for i in 0..50 {
        vault.set(&format!("n{i}"), &format!("v{i}")).unwrap();
    }
    vault.delete("n3").unwrap();
    // Only the vault and its lock file: no temp file left behind.
    assert_eq!(files_in(dir.path()), ["vault.bin", "vault.lock"]);

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = fs::metadata(dir.path().join(VAULT_FILE_NAME))
            .unwrap()
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(mode, 0o600);
    }
}

#[test]
fn old_temp_files_are_cleaned_on_open() {
    let dir = tempfile::tempdir().unwrap();
    let store = MemoryKeyStore::new();
    drop(open(dir.path(), &store).unwrap());

    // As if a crash happened in the middle of a write, long ago.
    let stale = dir.path().join(".vault.bin.0011223344556677.tmp");
    fs::write(&stale, b"half written").unwrap();
    let old = std::time::SystemTime::now() - std::time::Duration::from_secs(3600);
    fs::File::options()
        .write(true)
        .open(&stale)
        .unwrap()
        .set_modified(old)
        .unwrap();
    // A fresh one could be a write in flight in another process.
    let fresh = dir.path().join(".vault.bin.8899aabbccddeeff.tmp");
    fs::write(&fresh, b"in flight").unwrap();

    drop(open(dir.path(), &store).unwrap());
    assert!(!stale.exists());
    assert!(fresh.exists());
}

#[test]
fn header_names_the_keychain_entry() {
    let dir = tempfile::tempdir().unwrap();
    drop(open(dir.path(), &MemoryKeyStore::new()).unwrap());
    let account = keychain_account(dir.path()).unwrap();
    assert!(account.starts_with("vault-") && account.len() == 22);
    let bytes = vault_bytes(dir.path());
    assert!(bytes
        .windows(account.len())
        .any(|w| w == account.as_bytes()));
}

#[test]
fn moved_vault_keeps_its_first_name() {
    let root = tempfile::tempdir().unwrap();
    let first = root.path().join("first");
    let second = root.path().join("second");
    let store = MemoryKeyStore::new();
    let vault = open(&first, &store).unwrap();
    vault.set("a", "1").unwrap();
    drop(vault);
    let first_account = keychain_account(&first).unwrap();

    fs::rename(&first, &second).unwrap();
    assert_ne!(keychain_account(&second).unwrap(), first_account);
    let vault = open(&second, &store).unwrap();
    vault.set("b", "2").unwrap();
    let bytes = vault_bytes(&second);
    assert!(bytes
        .windows(first_account.len())
        .any(|w| w == first_account.as_bytes()));
    assert_eq!(vault.get("a").unwrap().as_deref(), Some("1"));
}

#[test]
fn import_plain_json_moves_entries_in() {
    let dir = tempfile::tempdir().unwrap();
    let vault = open(dir.path(), &MemoryKeyStore::new()).unwrap();
    vault.set("kept", "vault value").unwrap();

    let old = dir.path().join("secrets.json");
    fs::write(
        &old,
        r#"{"ai.key":"sk-old","voice.key":"el-old","kept":"old value","gone":null}"#,
    )
    .unwrap();
    assert_eq!(vault.import_plain_json(&old).unwrap(), 2);
    assert!(!old.exists(), "the old plain file is deleted");
    assert_eq!(vault.get("ai.key").unwrap().as_deref(), Some("sk-old"));
    assert_eq!(vault.get("voice.key").unwrap().as_deref(), Some("el-old"));
    assert_eq!(vault.get("kept").unwrap().as_deref(), Some("vault value"));
    assert_eq!(vault.get("gone").unwrap(), None);

    // No file: nothing to do.
    assert_eq!(vault.import_plain_json(&old).unwrap(), 0);

    // A file we cannot read is left alone.
    fs::write(&old, r#"{"pin": 1234}"#).unwrap();
    let err = vault.import_plain_json(&old).unwrap_err();
    assert!(matches!(&err, VaultError::Invalid(_)));
    assert!(
        !err.to_string().contains("1234"),
        "errors never quote the file"
    );
    assert!(old.exists());
    fs::write(&old, b"not json").unwrap();
    assert!(matches!(
        vault.import_plain_json(&old),
        Err(VaultError::Invalid(_))
    ));
    assert!(old.exists());
}

#[test]
fn destroy_removes_file_and_key() {
    let dir = tempfile::tempdir().unwrap();
    let store = MemoryKeyStore::new();
    let vault = open(dir.path(), &store).unwrap();
    vault.set("token", "abc").unwrap();
    vault.destroy().unwrap();
    assert!(
        files_in(dir.path()).is_empty(),
        "{:?}",
        files_in(dir.path())
    );
    assert_eq!(store.get().unwrap(), None);

    // Opening again makes a fresh, empty vault.
    let vault = open(dir.path(), &store).unwrap();
    assert!(vault.names().unwrap().is_empty());
}

#[test]
fn two_threads_write_at_once() {
    let dir = tempfile::tempdir().unwrap();
    let vault = Arc::new(open(dir.path(), &MemoryKeyStore::new()).unwrap());
    let handles: Vec<_> = (0..2)
        .map(|t| {
            let vault = vault.clone();
            thread::spawn(move || {
                for i in 0..40 {
                    vault
                        .set(&format!("t{t}-{i}"), &format!("v{t}-{i}"))
                        .unwrap();
                    assert_eq!(
                        vault.get(&format!("t{t}-{i}")).unwrap(),
                        Some(format!("v{t}-{i}"))
                    );
                }
            })
        })
        .collect();
    for h in handles {
        h.join().unwrap();
    }
    assert_eq!(vault.names().unwrap().len(), 80, "no write was lost");
}

#[test]
fn two_vaults_on_one_folder_do_not_lose_writes() {
    // Like two app windows: two Vault values, same folder and key. Only the
    // file lock keeps them apart.
    let dir = tempfile::tempdir().unwrap();
    let store = MemoryKeyStore::new();
    drop(open(dir.path(), &store).unwrap());
    let handles: Vec<_> = (0..3)
        .map(|t| {
            let vault = open(dir.path(), &store).unwrap();
            thread::spawn(move || {
                for i in 0..25 {
                    vault.set(&format!("w{t}-{i}"), "v").unwrap();
                }
            })
        })
        .collect();
    for h in handles {
        h.join().unwrap();
    }
    let vault = open(dir.path(), &store).unwrap();
    assert_eq!(vault.names().unwrap().len(), 75);
}

#[test]
fn file_key_store_round_trip() {
    let dir = tempfile::tempdir().unwrap();
    let store = FileKeyStore::new(dir.path());
    assert_eq!(store.get().unwrap(), None);
    store.set(&[5u8; KEY_LEN]).unwrap();
    assert_eq!(store.get().unwrap(), Some(vec![5u8; KEY_LEN]));
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = fs::metadata(store.path()).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600);
    }
    store.delete().unwrap();
    assert!(!store.path().exists());
    store.delete().unwrap();

    // A vault with its key in the file.
    let vault = Vault::open_with(dir.path(), Box::new(store.clone()), VaultKind::FileOnly).unwrap();
    assert_eq!(vault.kind(), VaultKind::FileOnly);
    vault.set("a", "1").unwrap();
    assert!(store.exists());
    vault.destroy().unwrap();
    assert!(!store.exists());
}

#[test]
fn debug_hides_secrets() {
    let dir = tempfile::tempdir().unwrap();
    let store = MemoryKeyStore::with_key(&[0xAB; KEY_LEN]);
    let vault = open(dir.path(), &store).unwrap();
    vault.set("token", "secret-token").unwrap();
    let text = format!("{vault:?} {store:?}");
    assert!(!text.contains("secret-token"));
    assert!(!text.to_lowercase().contains("abababab"));
    assert!(!text.contains("171, 171"));
}

#[test]
fn vault_is_send_and_sync() {
    fn check<T: Send + Sync>() {}
    check::<Vault>();
    check::<crate::KeychainKeyStore>();
}
