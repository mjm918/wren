import 'dart:io';

import 'package:path/path.dart' as p;

/// The folder, inside the app's data folder, where the Email part kept the
/// list of mail accounts: one `.json` file for each person signed in to Wren.
const oldMailFolder = 'mail';

/// Every mail password was saved in the vault under this and the address.
const oldMailSecrets = 'mail:';

/// A file opened from a mail was first saved in a new folder with this start
/// of the name, in the temp folder of the system.
const oldMailOpenedFiles = 'wren-file-';

/// Wren had an Email part up to version 0.2.1. This removes what it left on
/// this device: the saved mail accounts, their passwords in the vault, and
/// the files that were opened from a mail.
///
/// It has work only one time. The accounts folder goes last, and when it is
/// gone there is nothing left to do. A problem never stops the app: what is
/// still there is tried again at the next start.
///
/// [support] is the app's data folder. [forgetSecrets] deletes every secret
/// in the vault whose name starts with what it is given. [tempDir] gives the
/// temp folder of the system.
Future<void> clearOldMail({
  required Directory support,
  required Future<void> Function(String start) forgetSecrets,
  required Future<Directory> Function() tempDir,
}) async {
  try {
    final accounts = Directory(p.join(support.path, oldMailFolder));
    // Email was never set up here, or all of this is done already.
    if (!await accounts.exists()) return;
    await forgetSecrets(oldMailSecrets);
    await _deleteOpenedFiles(tempDir);
    await accounts.delete(recursive: true);
  } on Object {
    // Left for the next start.
  }
}

/// Deletes the folders of files that were opened from a mail. One that cannot
/// be deleted (still open in another app) is left where it is.
Future<void> _deleteOpenedFiles(Future<Directory> Function() tempDir) async {
  try {
    await for (final item in (await tempDir()).list(followLinks: false)) {
      if (item is! Directory || !p.basename(item.path).startsWith(oldMailOpenedFiles)) continue;
      try {
        await item.delete(recursive: true);
      } on Object {
        // Not ours to delete, or in use.
      }
    }
  } on Object {
    // No temp folder, or it cannot be read.
  }
}
