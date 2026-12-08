//! Linux (and BSD) with no Secret Service: the vault falls back to a key
//! file and says so. Runs only where there is no D-Bus session at all (a
//! container or a bare server). On a desktop with a session bus it skips,
//! because there a real Secret Service may answer.

#![cfg(all(
    unix,
    not(any(target_os = "macos", target_os = "ios", target_os = "android"))
))]

use wren_vault::{FileKeyStore, KeychainKeyStore, Vault, VaultKind};

fn no_session_bus() -> bool {
    std::env::var_os("DBUS_SESSION_BUS_ADDRESS").is_none()
        && !std::env::var_os("XDG_RUNTIME_DIR")
            .map(|d| std::path::Path::new(&d).join("bus").exists())
            .unwrap_or(false)
}

#[test]
fn opens_file_only_without_secret_service() {
    if !no_session_bus() {
        eprintln!("skipped: a D-Bus session is here, so a Secret Service may answer");
        return;
    }
    // Sanity: the keychain really cannot be reached here.
    assert!(KeychainKeyStore::new("vault-0000000000000000").is_err());

    let dir = tempfile::tempdir().unwrap();
    let vault = Vault::open(dir.path()).unwrap();
    assert_eq!(vault.kind(), VaultKind::FileOnly);
    vault.set("ai.key", "sk-test").unwrap();

    let key_file = FileKeyStore::new(dir.path());
    assert!(key_file.exists());
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(key_file.path())
            .unwrap()
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(mode, 0o600);
    }
    drop(vault);

    // Opens again with the same key file.
    let vault = Vault::open(dir.path()).unwrap();
    assert_eq!(vault.kind(), VaultKind::FileOnly);
    assert_eq!(vault.get("ai.key").unwrap().as_deref(), Some("sk-test"));

    vault.destroy().unwrap();
    assert!(!key_file.exists());
    assert!(!dir.path().join("vault.bin").exists());
}
