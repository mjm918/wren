//! Small file helpers: the shape of `vault.bin`, safe writes, wiping, and
//! the lock that stops two app windows from writing at the same time.
//!
//! `vault.bin` looks like this:
//!
//! ```text
//! "WRNV" | version (1 byte) | account length (1 byte) | account | nonce (24 bytes) | sealed data
//! ```
//!
//! The account is the name of the keychain entry that holds the key. It is
//! not secret. Keeping it in the file means a vault that was moved to
//! another folder still finds its key. Everything before the sealed data is
//! also fed to the cipher as "extra data", so a changed header fails too.

use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    path::{Path, PathBuf},
    time::{Duration, SystemTime},
};

use chacha20poly1305::{
    aead::{AeadInOut, KeyInit},
    XChaCha20Poly1305, XNonce,
};
use zeroize::Zeroizing;

use crate::error::{Result, VaultError};

const MAGIC: &[u8; 4] = b"WRNV";
const VERSION: u8 = 1;
const NONCE_LEN: usize = 24;
const TAG_LEN: usize = 16;

/// Length of the key that locks the vault.
pub const KEY_LEN: usize = 32;

/// The key, wiped from memory when dropped.
pub(crate) type Key = Zeroizing<[u8; KEY_LEN]>;

/// The parts of a `vault.bin` file.
pub(crate) struct Parsed<'a> {
    pub account: String,
    /// Everything before the sealed data. Checked by the cipher.
    header: &'a [u8],
    nonce: &'a [u8],
    sealed: &'a [u8],
}

/// Reads the header of `vault.bin`. Does not need the key.
pub(crate) fn parse(bytes: &[u8]) -> Result<Parsed<'_>> {
    let damaged = |why: &str| VaultError::Damaged(why.to_string());
    if bytes.len() < MAGIC.len() + 2 || &bytes[..MAGIC.len()] != MAGIC {
        return Err(damaged("this is not a Wren vault file"));
    }
    let version = bytes[4];
    if version != VERSION {
        return Err(damaged(&format!(
            "the vault file is version {version}, this app knows only version {VERSION}"
        )));
    }
    let account_len = bytes[5] as usize;
    let account_end = 6 + account_len;
    let header_end = account_end + NONCE_LEN;
    if bytes.len() < header_end + TAG_LEN {
        return Err(damaged("the vault file is too short"));
    }
    let account = std::str::from_utf8(&bytes[6..account_end])
        .ok()
        .filter(|a| is_account_name(a))
        .ok_or_else(|| damaged("the vault file names a bad keychain entry"))?
        .to_string();
    Ok(Parsed {
        account,
        header: &bytes[..header_end],
        nonce: &bytes[account_end..header_end],
        sealed: &bytes[header_end..],
    })
}

/// True for names like `vault-0123456789abcdef`.
pub(crate) fn is_account_name(name: &str) -> bool {
    match name.strip_prefix("vault-") {
        Some(hex) => hex.len() == 16 && hex.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')),
        None => false,
    }
}

/// Opens the sealed data with the key. Gives back the plain bytes.
pub(crate) fn open_sealed(key: &Key, parsed: &Parsed<'_>) -> Result<Zeroizing<Vec<u8>>> {
    let cipher = XChaCha20Poly1305::new_from_slice(&key[..])
        .map_err(|_| VaultError::Damaged("the key has the wrong length".into()))?;
    let nonce = XNonce::try_from(parsed.nonce)
        .map_err(|_| VaultError::Damaged("the vault file is too short".into()))?;
    let mut buf = Zeroizing::new(parsed.sealed.to_vec());
    cipher
        .decrypt_in_place(&nonce, parsed.header, &mut *buf)
        .map_err(|_| VaultError::WrongKey)?;
    Ok(buf)
}

/// Seals `plain` with the key and a fresh random nonce. Gives back the
/// whole file. `plain` should have room for 16 more bytes, so it is not
/// copied while it grows.
pub(crate) fn seal(key: &Key, account: &str, mut plain: Zeroizing<Vec<u8>>) -> Result<Vec<u8>> {
    if !is_account_name(account) {
        return Err(VaultError::Invalid(format!(
            "bad keychain entry name {account}"
        )));
    }
    let mut nonce = [0u8; NONCE_LEN];
    random(&mut nonce)?;

    let mut out = Vec::with_capacity(6 + account.len() + NONCE_LEN + plain.len() + TAG_LEN);
    out.extend_from_slice(MAGIC);
    out.push(VERSION);
    out.push(account.len() as u8);
    out.extend_from_slice(account.as_bytes());
    out.extend_from_slice(&nonce);

    let cipher = XChaCha20Poly1305::new_from_slice(&key[..])
        .map_err(|_| VaultError::Damaged("the key has the wrong length".into()))?;
    cipher
        .encrypt_in_place(&XNonce::from(nonce), &out, &mut *plain)
        .map_err(|_| VaultError::Invalid("the secrets are too big".into()))?;
    // `plain` now holds the sealed bytes.
    out.extend_from_slice(&plain);
    Ok(out)
}

/// Fills `buf` with random bytes from the system.
pub(crate) fn random(buf: &mut [u8]) -> Result<()> {
    getrandom::fill(buf).map_err(|e| VaultError::Io(format!("no random numbers available: {e}")))
}

/// A new random key.
pub(crate) fn new_key() -> Result<Key> {
    let mut key = Zeroizing::new([0u8; KEY_LEN]);
    random(&mut key[..])?;
    Ok(key)
}

/// Reads a whole file. `Ok(None)` when it is not there.
pub(crate) fn read_optional(path: &Path) -> Result<Option<Vec<u8>>> {
    match fs::read(path) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.into()),
    }
}

/// Opens a file for writing that only this user can read (`0600` on unix).
fn private_options() -> OpenOptions {
    let mut options = OpenOptions::new();
    options.write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options
}

/// Name of a temp file next to `path`: `.<name>.<random>.tmp`.
fn temp_path(path: &Path) -> Result<PathBuf> {
    let mut tag = [0u8; 8];
    random(&mut tag)?;
    let name = path
        .file_name()
        .ok_or_else(|| VaultError::Invalid("the path has no file name".into()))?
        .to_string_lossy();
    Ok(path.with_file_name(format!(".{name}.{}.tmp", hex(&tag))))
}

/// Writes `bytes` to `path` so that a crash never leaves half a file: write
/// a temp file in the same folder, flush it to disk, then rename it over the
/// old one. The file is readable only by this user.
pub(crate) fn write_atomic(path: &Path, bytes: &[u8]) -> Result<()> {
    let tmp = temp_path(path)?;
    let result = (|| -> Result<()> {
        let mut file = private_options().create_new(true).open(&tmp)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        drop(file);
        rename(&tmp, path)?;
        sync_dir(path);
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}

#[cfg(not(windows))]
fn rename(from: &Path, to: &Path) -> io::Result<()> {
    fs::rename(from, to)
}

/// On Windows a virus scanner or the search indexer can hold the file for a
/// moment, so the rename is tried a few times.
#[cfg(windows)]
fn rename(from: &Path, to: &Path) -> io::Result<()> {
    let mut tries = 0;
    loop {
        match fs::rename(from, to) {
            Err(e) if e.kind() == io::ErrorKind::PermissionDenied && tries < 10 => {
                tries += 1;
                std::thread::sleep(Duration::from_millis(30));
            }
            other => return other,
        }
    }
}

/// Makes the rename itself safe on disk (unix only). Best effort.
fn sync_dir(path: &Path) {
    #[cfg(unix)]
    if let Some(dir) = path.parent() {
        if let Ok(d) = File::open(dir) {
            let _ = d.sync_all();
        }
    }
    #[cfg(not(unix))]
    let _ = path;
}

/// Writes zeros over a file, then deletes it. Not an error if it is not
/// there.
///
/// This is best effort: on SSDs and on file systems like APFS the old
/// blocks can stay on the disk for a while, out of reach of normal apps.
pub(crate) fn wipe_and_remove(path: &Path) -> Result<()> {
    match OpenOptions::new().write(true).open(path) {
        Ok(mut file) => {
            let len = file.metadata()?.len();
            let zeros = [0u8; 4096];
            let mut left = len;
            while left > 0 {
                let n = left.min(zeros.len() as u64) as usize;
                file.write_all(&zeros[..n])?;
                left -= n as u64;
            }
            file.sync_all()?;
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(e.into()),
    }
    remove_if_there(path)
}

/// Deletes a file. Not an error if it is not there.
pub(crate) fn remove_if_there(path: &Path) -> Result<()> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e.into()),
    }
}

/// Wipes temp files that a crash left behind next to `path`. Only touches
/// files older than a minute, so a write in flight in another process is
/// left alone.
pub(crate) fn clean_old_temp_files(path: &Path) {
    let (Some(dir), Some(name)) = (path.parent(), path.file_name()) else {
        return;
    };
    let prefix = format!(".{}.", name.to_string_lossy());
    let Ok(list) = fs::read_dir(dir) else {
        return;
    };
    for item in list.flatten() {
        let file_name = item.file_name().to_string_lossy().to_string();
        if !(file_name.starts_with(&prefix) && file_name.ends_with(".tmp")) {
            continue;
        }
        let old = item
            .metadata()
            .and_then(|m| m.modified())
            .ok()
            .and_then(|t| SystemTime::now().duration_since(t).ok())
            .is_some_and(|age| age > Duration::from_secs(60));
        if old {
            let _ = wipe_and_remove(&item.path());
        }
    }
}

/// Holds a lock on `<dir>/vault.lock` until dropped. Many readers can hold
/// it at once; a writer holds it alone. This guards against a second app
/// window or process. Threads in one process are kept apart by the mutex in
/// [`Vault`](crate::Vault).
pub(crate) struct DirLock {
    _file: File,
}

impl DirLock {
    pub(crate) fn take(path: &Path, exclusive: bool) -> Result<DirLock> {
        let file = private_options().create(true).truncate(false).open(path)?;
        if exclusive {
            file.lock()?;
        } else {
            file.lock_shared()?;
        }
        Ok(DirLock { _file: file })
    }
}

/// Reads up to `limit` bytes of a small file.
pub(crate) fn read_small(path: &Path, limit: u64) -> Result<Option<Zeroizing<Vec<u8>>>> {
    match File::open(path) {
        Ok(file) => {
            let mut buf = Zeroizing::new(Vec::with_capacity(limit as usize + 1));
            file.take(limit + 1).read_to_end(&mut buf)?;
            Ok(Some(buf))
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.into()),
    }
}

/// Lowercase hex text of some bytes.
pub(crate) fn hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_key() -> Key {
        Zeroizing::new([7u8; KEY_LEN])
    }

    const ACCOUNT: &str = "vault-0123456789abcdef";

    #[test]
    fn seal_and_open() {
        let key = sample_key();
        let mut plain = Zeroizing::new(Vec::with_capacity(64));
        plain.extend_from_slice(b"{\"a\":\"b\"}");
        let file = seal(&key, ACCOUNT, plain).unwrap();
        let parsed = parse(&file).unwrap();
        assert_eq!(parsed.account, ACCOUNT);
        assert_eq!(&open_sealed(&key, &parsed).unwrap()[..], b"{\"a\":\"b\"}");
    }

    #[test]
    fn same_text_seals_differently() {
        let key = sample_key();
        let a = seal(&key, ACCOUNT, Zeroizing::new(b"same".to_vec())).unwrap();
        let b = seal(&key, ACCOUNT, Zeroizing::new(b"same".to_vec())).unwrap();
        assert_ne!(a, b, "every write must use a new nonce");
    }

    #[test]
    fn changed_header_fails() {
        let key = sample_key();
        let mut file = seal(&key, ACCOUNT, Zeroizing::new(b"x".to_vec())).unwrap();
        // Point the file at another (valid looking) keychain entry.
        let last = 6 + ACCOUNT.len() - 1;
        file[last] = if file[last] == b'f' { b'e' } else { b'f' };
        let parsed = parse(&file).unwrap();
        assert_eq!(
            open_sealed(&key, &parsed).unwrap_err(),
            VaultError::WrongKey
        );
    }

    #[test]
    fn bad_files_are_damaged() {
        assert!(matches!(parse(b""), Err(VaultError::Damaged(_))));
        assert!(matches!(
            parse(b"hello world, not a vault"),
            Err(VaultError::Damaged(_))
        ));
        let key = sample_key();
        let mut file = seal(&key, ACCOUNT, Zeroizing::new(b"x".to_vec())).unwrap();
        file[4] = 9;
        assert!(matches!(parse(&file), Err(VaultError::Damaged(_))));
        let file = seal(&key, ACCOUNT, Zeroizing::new(b"x".to_vec())).unwrap();
        assert!(matches!(parse(&file[..30]), Err(VaultError::Damaged(_))));
    }

    #[test]
    fn account_names() {
        assert!(is_account_name(ACCOUNT));
        assert!(!is_account_name("vault-0123"));
        assert!(!is_account_name("vault-0123456789ABCDEF"));
        assert!(!is_account_name("other-0123456789abcdef"));
    }

    #[test]
    fn wipe_removes() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("old.json");
        fs::write(&path, b"secret stuff").unwrap();
        wipe_and_remove(&path).unwrap();
        assert!(!path.exists());
        // Twice is fine.
        wipe_and_remove(&path).unwrap();
    }
}
