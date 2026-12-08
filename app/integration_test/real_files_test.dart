// The real app sends a file and a voice message in an encrypted chat, and
// opens a file that comes back. The server only ever holds encrypted bytes.
//
//   cd ../server && docker compose -f compose.dev.yml up -d     (chat server on :8008)
//   flutter test integration_test/real_files_test.dart -d macos
//
// The microphone is not used: the voice message is a sound file made here.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wren/app_overrides.dart';
import 'package:wren/backend/core_streams.dart';
import 'package:wren/backend/team.dart';
import 'package:wren/features/messenger/chat_media.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/src/rust/api/core.dart' as rust;
import 'package:wren/state/app_state.dart';

import 'support.dart';

/// One second of silence as a small sound file.
Uint8List quietWav({int seconds = 1, int rate = 8000}) {
  final samples = seconds * rate;
  final b = BytesBuilder();
  void text(String s) => b.add(ascii.encode(s));
  void u32(int v) => b.add((ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
  void u16(int v) => b.add((ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List());
  text('RIFF');
  u32(36 + samples * 2);
  text('WAVE');
  text('fmt ');
  u32(16);
  u16(1);
  u16(1);
  u32(rate);
  u32(rate * 2);
  u16(2);
  u16(16);
  text('data');
  u32(samples * 2);
  b.add(Uint8List(samples * 2));
  return b.toBytes();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(startRealApp);

  testWidgets('A file and a voice message go through an encrypted chat, both ways', (tester) async {
    final root = Directory.systemTemp.createTempSync('wren-files-');
    addTearDown(() async {
      await rust.shutdown();
      await removeFolder(root);
    });
    final dirA = Directory('${root.path}/aina')..createSync();
    final dirB = Directory('${root.path}/mei')..createSync();
    final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final nameA = 'aina$stamp', nameB = 'mei$stamp';
    final passA = 'A-$stamp-Tz81-pw', passB = 'B-$stamp-Qr47-pw';
    final home = 'http://$server';
    final meiName = 'Mei $stamp';

    // What gets sent. The words in the file must never show up on the server.
    final secret = 'The yearly price is 96, do not tell anyone. $stamp';
    final ainaFile = File('${root.path}/Price notes $stamp.txt')..writeAsStringSync('$secret\n' * 40);
    final voiceFile = File('${root.path}/voice-$stamp.wav')..writeAsBytesSync(quietWav());
    final meiFile = File('${root.path}/Answer $stamp.txt')..writeAsStringSync('Fine by me. $stamp\n' * 25);
    final opened = <String>[];

    step('files 1. Mei and Aina make accounts. Aina opens a chat with Mei, Mei joins.');
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    final mei = await rust.registerWithToken(homeserver: home, username: nameB, password: passB, registrationToken: signUpCode);
    await rust.setDisplayName(name: meiName);
    await openTeamRoom();
    await rust.shutdown();
    await rust.coreStart(dataDir: '${dirA.path}/matrix', deviceName: 'Aina test device');
    await rust.registerWithToken(homeserver: home, username: nameA, password: passA, registrationToken: signUpCode);
    await openTeamRoom();
    final chat = await rust.createDm(userId: mei.userId);
    await rust.shutdown();
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    await rust.restore();
    await until(rust.watchRooms().quick, (r) => r.any((x) => x.id == chat && x.isInvite), why: 'Mei to see the invite');
    await rust.acceptInvite(roomId: chat);
    await until(rust.watchRooms().quick, (r) => r.any((x) => x.id == chat && !x.isInvite), why: 'Mei to be in the chat');
    await rust.sendText(roomId: chat, body: 'Send me the notes when you can.');
    await until(
      rust.watchTimeline(roomId: chat).quick,
      (items) => items.any((e) => e is rust.TimelineEntry_Message && e.field0.isOwn && e.field0.sendState is rust.SendState_Sent),
      why: "Mei's message to reach the server",
    );
    await rust.shutdown();

    Future<ProviderContainer> openApp() async {
      await tester.pumpWidget(
        WrenRoot(
          key: UniqueKey(),
          overrides: [
            ...await appOverrides(dataDir: dirA),
            // The file window of macOS cannot be driven from a test.
            pickFileProvider.overrideWithValue(() async => ainaFile.path),
            openFileProvider.overrideWithValue((path) async => opened.add(path)),
          ],
        ),
      );
      await waitFor(tester, find.byType(Sidebar), seconds: 60, why: 'the app to open signed in');
      await waitFor(tester, find.text(meiName), seconds: 60, why: 'the chat with Mei');
      await tester.tap(find.text(meiName).first);
      await waitFor(tester, find.text('Send me the notes when you can.'), seconds: 60, why: "Mei's message, decrypted");
      return ProviderScope.containerOf(tester.element(find.byType(WrenApp)));
    }

    step('files 2. Aina adds a file with the + button. It shows in the chat.');
    var app = await openApp();
    await tester.tap(find.byTooltip('Add a file'));
    await waitFor(tester, find.textContaining('Price notes $stamp'), seconds: 40, why: 'the file in the chat');

    step('files 3. She sends a voice message. It shows in the chat too.');
    await app.read(chatRepositoryProvider).sendVoice(chat, voiceFile.path, durationMs: 1000, waveform: [for (var i = 0; i < 24; i++) 200 + i * 20]);
    await waitFor(tester, find.text('0:01'), seconds: 40, why: 'the voice message in the chat, with its length');
    expect(find.text('Voice message'), findsWidgets, reason: 'the chat list says what the last message was');
    await settle(tester, 3000);
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 300);
    await rust.shutdown();

    step('files 4. Mei gets both, decrypted. The bytes are the same as the ones Aina sent.');
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    await rust.restore();
    bool has<T extends rust.MessageContent>(List<rust.TimelineEntry> items) =>
        items.any((e) => e is rust.TimelineEntry_Message && e.field0.content is T);
    String kinds(List<rust.TimelineEntry> items) =>
        [for (final e in items) if (e case rust.TimelineEntry_Message(:final field0)) field0.content.runtimeType.toString().replaceAll('MessageContent_', '')].join(', ');
    var lastSeen = '';
    await until(
      rust.watchTimeline(roomId: chat).quick,
      (items) {
        lastSeen = kinds(items);
        return has<rust.MessageContent_Voice>(items);
      },
      seconds: 60,
      why: 'the voice message on Mei\'s side',
    ).catchError((Object e) => fail('$e. Mei sees: $lastSeen'));
    // A device first gets the newest messages; older ones are asked for, as
    // the chat screen does when it opens.
    await rust.paginateBack(roomId: chat, count: 20);
    final got = await until(
      rust.watchTimeline(roomId: chat).quick,
      (items) {
        lastSeen = kinds(items);
        return has<rust.MessageContent_File>(items) && has<rust.MessageContent_Voice>(items);
      },
      seconds: 60,
      why: 'the file and the voice message on Mei\'s side',
    ).catchError((Object e) => fail('$e. Mei sees: $lastSeen'));
    final contents = [for (final e in got) if (e case rust.TimelineEntry_Message(:final field0)) field0.content];
    final file = contents.whereType<rust.MessageContent_File>().single;
    final voice = contents.whereType<rust.MessageContent_Voice>().single;
    expect(file.name, 'Price notes $stamp.txt');
    expect(file.size?.toInt(), ainaFile.lengthSync());
    // An encrypted file comes with its own key; a plain one would only have an address.
    expect(jsonDecode(file.sourceJson).toString(), contains('key'), reason: 'the file was encrypted before it left Aina\'s Mac');
    expect(jsonDecode(voice.sourceJson).toString(), contains('key'), reason: 'the voice message was encrypted too');
    final filePath = await rust.downloadMedia(sourceJson: file.sourceJson, fileNameHint: file.name);
    expect(File(filePath).readAsBytesSync(), ainaFile.readAsBytesSync(), reason: 'the file arrives unchanged');
    final voicePath = await rust.downloadMedia(sourceJson: voice.sourceJson, fileNameHint: voice.name);
    expect(File(voicePath).readAsBytesSync(), voiceFile.readAsBytesSync(), reason: 'the voice message arrives unchanged');
    expect(voice.durationMs.toInt(), 1000);
    expect(voice.isVoiceMessage, isTrue);

    step('files 5. What the server holds for the file is not readable.');
    // The address of the stored bytes is public to people on the server. If
    // they were not encrypted, the words of the file would be right there.
    final address = RegExp(r'mxc://([^/"]+)/([A-Za-z0-9_\-]+)').firstMatch(file.sourceJson);
    expect(address, isNotNull, reason: 'the file has an address on the server');
    final client = HttpClient();
    var sawBytes = 0;
    for (final path in ['/_matrix/client/v1/media/download/${address![1]}/${address[2]}', '/_matrix/media/v3/download/${address[1]}/${address[2]}']) {
      final req = await client.getUrl(Uri.parse('$home$path'));
      final res = await req.close();
      final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
      if (res.statusCode == 200) {
        sawBytes += bytes.length;
        expect(latin1.decode(bytes).contains('yearly price'), isFalse, reason: 'the server holds no readable words of the file');
      }
    }
    client.close(force: true);
    debugPrint('FILES stored bytes seen without signing in: $sawBytes');

    step('files 6. Mei sends a file back.');
    await rust.sendFile(roomId: chat, path: meiFile.path);
    await until(
      rust.watchTimeline(roomId: chat).quick,
      (items) => items.any((e) =>
          e is rust.TimelineEntry_Message && e.field0.isOwn && e.field0.content is rust.MessageContent_File && e.field0.sendState is rust.SendState_Sent),
      seconds: 60,
      why: "Mei's file to reach the server",
    );
    await rust.shutdown();

    step('files 7. Aina sees it, clicks it, and it opens with the right content.');
    app = await openApp();
    await waitFor(tester, find.textContaining('Answer $stamp'), seconds: 60, why: "Mei's file in the chat");
    // The exact name is the file in the chat (the chat list says "File: …").
    await tester.tap(find.text('Answer $stamp.txt').first);
    final end = DateTime.now().add(const Duration(seconds: 40));
    while (opened.isEmpty) {
      if (DateTime.now().isAfter(end)) await waitFor(tester, find.text('this never shows'), seconds: 1, why: 'the file to be fetched and opened');
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(File(opened.single).readAsBytesSync(), meiFile.readAsBytesSync(), reason: 'the file Aina opens is the one Mei sent');
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 300);
  });
}
