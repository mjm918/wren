// Clearing what the Email part of older versions left on a device.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wren/backend/old_mail.dart';

void main() {
  late Directory support, temp;
  late Map<String, String> vault;
  late List<String> asked;

  /// What the vault does for "forget every name that starts with this".
  Future<void> forget(String start) async {
    asked.add(start);
    vault.removeWhere((name, _) => name.startsWith(start));
  }

  Future<Directory> tempDir() async => temp;

  List<String> namesIn(Directory dir) => [for (final f in dir.listSync()) p.basename(f.path)]..sort();

  void put(Directory dir, String path, [String text = 'x']) => File(p.join(dir.path, path))
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  setUp(() {
    final root = Directory.systemTemp.createTempSync('wren-old-mail-test-');
    addTearDown(() => root.deleteSync(recursive: true));
    support = Directory(p.join(root.path, 'support'))..createSync();
    temp = Directory(p.join(root.path, 'temp'))..createSync();
    asked = [];
    vault = {
      'mail:aina@northstudio.example': 'pw-1',
      'mail:aina@home.example': 'pw-2',
      'mail': 'not a mail password',
      'ai.service.key': 'sk-test',
      'voice.elevenlabs.key': 'el-test',
      'chat.session': '{}',
    };
    // What a device looks like after the Email part was used.
    put(support, 'mail/%40aina%3Anorthstudio.example.json', '[{"email":"aina@northstudio.example"}]');
    put(support, 'mail/nobody.json', '[]');
    put(support, 'vault.bin');
    put(support, 'matrix/store.db');
    put(support, 'recordings/one.wren');
    put(support, 'mailbox-notes.txt');
    put(temp, 'wren-file-a1b2c3/price list.pdf');
    put(temp, 'wren-file-d4e5f6/photo.jpg');
    put(temp, 'wren-file-note.txt');
    put(temp, 'wren-voice-1.m4a');
    put(temp, 'other-app/wren-file-x/keep.txt');
  });

  test('the accounts, their passwords and the opened files go, and nothing else', () async {
    await clearOldMail(support: support, forgetSecrets: forget, tempDir: tempDir);

    expect(namesIn(support), ['mailbox-notes.txt', 'matrix', 'recordings', 'vault.bin']);
    expect(vault.keys, ['mail', 'ai.service.key', 'voice.elevenlabs.key', 'chat.session']);
    expect(asked, ['mail:']);
    // Only folders that start with the name, right inside the temp folder.
    expect(namesIn(temp), ['other-app', 'wren-file-note.txt', 'wren-voice-1.m4a']);
    expect(File(p.join(temp.path, 'other-app', 'wren-file-x', 'keep.txt')).existsSync(), isTrue);
  });

  test('it has work only one time', () async {
    await clearOldMail(support: support, forgetSecrets: forget, tempDir: tempDir);
    vault['mail:new@later.example'] = 'not from the Email part';
    put(temp, 'wren-file-later/file.txt');

    await clearOldMail(support: support, forgetSecrets: forget, tempDir: tempDir);
    expect(asked, ['mail:'], reason: 'the vault is not asked again');
    expect(vault.containsKey('mail:new@later.example'), isTrue);
    expect(Directory(p.join(temp.path, 'wren-file-later')).existsSync(), isTrue);
  });

  test('a device that never had Email is left alone', () async {
    Directory(p.join(support.path, 'mail')).deleteSync(recursive: true);
    var tempAsked = false;

    await clearOldMail(
      support: support,
      forgetSecrets: forget,
      tempDir: () async {
        tempAsked = true;
        return temp;
      },
    );
    expect(asked, isEmpty);
    expect(tempAsked, isFalse);
    expect(vault, hasLength(6));
    expect(namesIn(temp), hasLength(5));
  });

  test('a vault problem does not stop the app, and the next start tries again', () async {
    await clearOldMail(support: support, forgetSecrets: (_) async => throw StateError('the keychain said no'), tempDir: tempDir);
    expect(Directory(p.join(support.path, 'mail')).existsSync(), isTrue, reason: 'kept, so it is tried again');
    expect(vault, hasLength(6));

    await clearOldMail(support: support, forgetSecrets: forget, tempDir: tempDir);
    expect(Directory(p.join(support.path, 'mail')).existsSync(), isFalse);
    expect(vault.keys.where((name) => name.startsWith('mail:')), isEmpty);
  });

  test('no temp folder: the accounts and passwords still go', () async {
    await clearOldMail(support: support, forgetSecrets: forget, tempDir: () async => throw const FileSystemException('no temp folder'));
    expect(Directory(p.join(support.path, 'mail')).existsSync(), isFalse);
    expect(vault.keys.where((name) => name.startsWith('mail:')), isEmpty);

    // Also when the temp folder is gone.
    put(support, 'mail/nobody.json', '[]');
    temp.deleteSync(recursive: true);
    await clearOldMail(support: support, forgetSecrets: forget, tempDir: tempDir);
    expect(Directory(p.join(support.path, 'mail')).existsSync(), isFalse);
  });
}
