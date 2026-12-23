import 'dart:io';

import '../features/ai/ai_setup.dart';
import '../src/rust/api/vault.dart' as rust;
import '../platform/platform_info.dart' as os;

/// Secrets (AI and voice keys) in the vault of the app folder: one encrypted
/// file, with its key in the system keychain. The Rust core keeps the chat
/// sign-in in the same vault.
class RustVault implements SecretVault {
  RustVault(this.dir);

  /// The app folder.
  final String dir;

  @override
  Future<String?> read(String name) => rust.vaultGet(dir: dir, name: name);

  @override
  Future<void> write(String name, String value) => rust.vaultSet(dir: dir, name: name, value: value);

  @override
  Future<void> delete(String name) => rust.vaultDelete(dir: dir, name: name);

  /// Deletes every secret whose name starts with [start].
  Future<void> deleteStartingWith(String start) => rust.vaultDeletePrefix(dir: dir, prefix: start);
}

/// A plain line for Settings: where keys are kept.
String vaultNote({required bool inKeychain}) {
  if (!inKeychain) return 'Saved encrypted on ${os.thisDevice}. No system keychain was found, so its key is in a file only you can read.';
  if (Platform.isMacOS) return 'Saved encrypted, locked with your Mac\'s Keychain.';
  if (Platform.isWindows) return 'Saved encrypted, locked with Windows Credential Manager.';
  return 'Saved encrypted, locked with your system keyring.';
}
