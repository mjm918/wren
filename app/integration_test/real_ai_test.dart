// The real app with a real AI connection: an OpenAI-style service is added
// in Settings, and "Ask AI" in a chat gets its answer from it, piece by piece.
//
// The "service" is a small server this test starts on this computer, so no
// real key and no real company is used. It records what the app sends, which
// proves the rule: an AI service gets chat content only after the person asks.
//
//   cd ../server && docker compose -f compose.dev.yml up -d     (chat server on :8008)
//   flutter test integration_test/real_ai_test.dart -d macos
import 'package:wren/backend/rust_vault.dart';
import 'package:wren/backend/core_streams.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wren/app_overrides.dart';
import 'package:wren/backend/team.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/settings_sheet.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/src/rust/api/core.dart' as rust;

import 'support.dart';

/// A pretend OpenAI-style service on this computer.
class TestAiService {
  TestAiService._(this._server, this.key);

  final HttpServer _server;

  /// The only key it takes. Made up for this run.
  final String key;
  static const model = 'wren-test-model';
  static const answer = 'Mei needs the yearly price. It must be ready by Friday.';

  /// Every chat request the app sent, newest last.
  final asked = <Map<String, dynamic>>[];
  int badKeys = 0;

  /// Every request, as "GET /v1/models ok" or "... bad key". For test logs.
  final log = <String>[];

  String get address => 'http://127.0.0.1:${_server.port}/v1';

  static Future<TestAiService> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final s = TestAiService._(server, 'test-key-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}');
    unawaited(server.forEach(s._handle));
    return s;
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      log.add('${req.method} ${req.uri.path} ${req.headers.value('authorization') == 'Bearer $key' ? 'ok' : 'bad key'}');
      if (req.headers.value('authorization') != 'Bearer $key') {
        badKeys++;
        res.statusCode = 401;
        res.write(jsonEncode({'error': {'message': 'Incorrect API key provided.'}}));
      } else if (req.method == 'GET' && req.uri.path == '/v1/models') {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'object': 'list', 'data': [{'id': model, 'object': 'model'}]}));
      } else if (req.method == 'POST' && req.uri.path == '/v1/chat/completions') {
        final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
        asked.add(body);
        if (body['stream'] == true) {
          res.headers.set('content-type', 'text/event-stream');
          res.bufferOutput = false;
          for (final word in answer.split(' ')) {
            res.write('data: ${jsonEncode({'choices': [{'index': 0, 'delta': {'content': '$word '}}]})}\n\n');
            await res.flush();
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
          res.write('data: ${jsonEncode({'choices': [{'index': 0, 'delta': <String, dynamic>{}, 'finish_reason': 'stop'}]})}\n\n');
          res.write('data: [DONE]\n\n');
        } else {
          res.headers.contentType = ContentType.json;
          res.write(jsonEncode({'choices': [{'index': 0, 'message': {'role': 'assistant', 'content': answer}, 'finish_reason': 'stop'}]}));
        }
      } else {
        res.statusCode = 404;
      }
    } on Object {
      res.statusCode = 500;
    }
    await res.close();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(startRealApp);

  testWidgets('An AI service is added in Settings and answers in a chat, only when asked', (tester) async {
    final root = Directory.systemTemp.createTempSync('wren-ai-');
    final ai = await TestAiService.start();
    addTearDown(() async {
      await ai.stop();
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
    const line = 'Can you send me the yearly price by Friday?';

    Future<ProviderContainer> openApp() async {
      await tester.pumpWidget(WrenRoot(key: UniqueKey(), overrides: await appOverrides(dataDir: dirA)));
      await waitFor(tester, find.byType(Sidebar), seconds: 60, why: 'the app to open signed in');
      return ProviderScope.containerOf(tester.element(find.byType(WrenApp)));
    }

    step('ai 1. Mei and Aina make accounts. Aina opens a chat with Mei.');
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    final mei = await rust.registerWithToken(homeserver: home, username: nameB, password: passB, registrationToken: signUpCode);
    await rust.setDisplayName(name: meiName);
    await openTeamRoom();
    await rust.shutdown();
    await rust.coreStart(dataDir: '${dirA.path}/matrix', deviceName: 'Aina test device');
    await rust.registerWithToken(homeserver: home, username: nameA, password: passA, registrationToken: signUpCode);
    await openTeamRoom();
    final roomId = await rust.createDm(userId: mei.userId);
    await rust.shutdown();

    step('ai 2. Mei joins and writes.');
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    await rust.restore();
    await until(rust.watchRooms().quick, (r) => r.any((x) => x.id == roomId && x.isInvite), why: 'Mei to see the invite');
    await rust.acceptInvite(roomId: roomId);
    await until(rust.watchRooms().quick, (r) => r.any((x) => x.id == roomId && !x.isInvite), why: 'Mei to be in the chat');
    await rust.sendText(roomId: roomId, body: line);
    await until(
      rust.watchTimeline(roomId: roomId).quick,
      (items) => items.any((e) => e is rust.TimelineEntry_Message && e.field0.isOwn && e.field0.sendState is rust.SendState_Sent),
      why: "Mei's message to reach the server",
    );
    await rust.shutdown();

    step('ai 3. Aina opens the chat. With no AI set up, Ask AI says so.');
    var app = await openApp();
    await waitFor(tester, find.text(meiName), seconds: 60, why: 'the chat with Mei');
    await tester.tap(find.text(meiName).first);
    await waitFor(tester, find.text(line), seconds: 60, why: "Mei's message, decrypted");
    await tester.tap(find.text('Ask AI').first);
    await waitFor(tester, find.text('AI is not set up yet'), why: 'the Ask AI panel without AI');
    expect(ai.asked, isEmpty);

    step('ai 4. She adds the service in Settings: a wrong key is refused, the right one is taken.');
    await tester.tap(find.text('Set up AI'));
    await waitFor(tester, find.byType(SettingsSheet), why: 'Settings');
    final inSettings = find.byType(SettingsSheet);
    await waitFor(tester, find.descendant(of: inSettings, matching: find.text('Add key')), why: 'the AI part of Settings');
    await tester.tap(find.descendant(of: inSettings, matching: find.text('Add key')).first);
    await settle(tester, 600);
    await tester.tap(find.descendant(of: inSettings, matching: find.text('Provider')));
    await settle(tester, 500);
    await tester.tap(find.text('Other (web address)').last);
    await settle(tester, 500);
    await tester.enterText(find.widgetWithText(TextField, 'Web address, like https://ai.example.com/v1'), ai.address);
    await tester.enterText(find.widgetWithText(TextField, 'Key'), 'not-the-key');
    await settle(tester, 300);
    await tester.tap(find.descendant(of: inSettings, matching: find.text('Get models')));
    await waitFor(tester, find.text('The service said the key is wrong.'), why: 'the wrong key to be refused');
    expect(app.read(aiSetupProvider).serviceAdded, isFalse);
    expect(ai.badKeys, greaterThan(0));

    // On a Mac a click outside a text box takes the cursor out of it, so the
    // box is clicked first, like a person would.
    final keyBox = find.widgetWithText(TextField, 'Key');
    await tester.tap(keyBox);
    await settle(tester, 300);
    await tester.enterText(keyBox, ai.key);
    await settle(tester, 300);
    expect(tester.widget<TextField>(keyBox).controller!.text == ai.key, isTrue, reason: 'the new key is in the box');
    await tester.tap(find.descendant(of: inSettings, matching: find.text('Get models')));
    await waitFor(tester, find.descendant(of: inSettings, matching: find.text('Save')), why: 'the list of models');
    if (find.descendant(of: inSettings, matching: find.text(TestAiService.model)).evaluate().isEmpty) {
      await tester.tap(find.descendant(of: inSettings, matching: find.text('Model')));
      await settle(tester, 500);
      await tester.tap(find.text(TestAiService.model).last);
      await settle(tester, 500);
    }
    await tester.tap(find.descendant(of: inSettings, matching: find.text('Save')).first);
    final addEnd = DateTime.now().add(const Duration(seconds: 20));
    while (!app.read(aiSetupProvider).serviceAdded) {
      if (DateTime.now().isAfter(addEnd)) {
        debugPrint('AI service saw: ${ai.log.join(' | ')}');
        await waitFor(tester, find.text('this never shows'), seconds: 1, why: 'the service to be added');
      }
      await tester.pump(const Duration(milliseconds: 100));
    }
    await settle(tester, 600);
    expect(app.read(aiSetupProvider).activeModel, TestAiService.model, reason: 'the model she picked');
    expect(app.read(aiSetupProvider).activeIsLocal, isFalse);
    await tester.tap(find.bySemanticsLabel(RegExp('Close settings')).first);
    await settle(tester, 800);

    step('ai 5. No chat was sent to the service yet. She asks; the answer comes from it.');
    // Adding it tries the model once, with a line that has nothing to do with
    // any chat.
    expect(ai.asked, hasLength(1));
    expect(ai.asked.single['messages'], [{'role': 'user', 'content': 'Reply with the single word: OK'}], reason: 'adding a service sends no chat content');
    ai.asked.clear();
    await waitFor(tester, find.widgetWithText(TextField, 'Ask about this chat'), why: 'the Ask AI box');
    await settle(tester, 1500);
    expect(ai.asked, isEmpty, reason: 'an open chat sends nothing to an internet service by itself');
    await tester.enterText(find.widgetWithText(TextField, 'Ask about this chat'), 'What does Mei need?');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitFor(tester, find.textContaining('It must be ready by Friday.', findRichText: true), seconds: 40, why: 'the answer of the service');
    expect(ai.asked, hasLength(1));
    final sent = ai.asked.single;
    expect(sent['model'], TestAiService.model);
    final words = jsonEncode(sent['messages']);
    expect(words, contains('What does Mei need?'), reason: 'the question was sent');
    expect(words, contains('yearly price by Friday'), reason: 'the open chat was sent with it, so the answer can be about it');
    debugPrint('AI asked: stream=${sent['stream']} messages=${(sent['messages'] as List).length}');

    step('ai 6. The key is kept encrypted, locked with the Mac\'s Keychain, and survives a restart.');
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 300);
    await rust.shutdown();
    // No file on disk holds the key as plain text: it is in the vault, which
    // is encrypted with a key that lives in the Keychain.
    final plain = [
      for (final f in dirA.listSync(recursive: true).whereType<File>())
        if (f.lengthSync() < 4 * 1024 * 1024 && latin1.decode(f.readAsBytesSync()).contains(ai.key)) f.path,
    ];
    expect(plain, isEmpty, reason: 'no file holds the key as plain text');
    final vaultFile = File('${dirA.path}/vault.bin');
    expect(vaultFile.existsSync(), isTrue, reason: 'the vault is in the app folder');
    expect(vaultFile.statSync().modeString(), 'rw-------', reason: 'only this user can read the vault file');
    expect(File('${dirA.path}/keys.json').existsSync(), isFalse, reason: 'the old plain key file is not used');
    expect(File('${dirA.path}/matrix/session.json').existsSync(), isFalse, reason: 'the chat sign-in is in the vault too');
    final hash = await Process.run('/bin/sh', ['-c', 'printf %s "\$1" | shasum -a 256', 'sh', dirA.resolveSymbolicLinksSync()]);
    final account = 'vault-${(hash.stdout as String).substring(0, 16)}';
    final inKeychain = await Process.run('security', ['find-generic-password', '-s', 'Wren', '-a', account]);
    expect(inKeychain.exitCode, 0, reason: 'the vault key is in the Keychain (service Wren, account $account)');
    expect('${inKeychain.stdout}${inKeychain.stderr}', isNot(contains(ai.key)));
    app = await openApp();
    final backEnd = DateTime.now().add(const Duration(seconds: 20));
    while (!app.read(aiSetupProvider).serviceAdded) {
      if (DateTime.now().isAfter(backEnd)) fail('After a restart the AI service was gone.');
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(app.read(aiSetupProvider).activeModel, TestAiService.model);

    step('ai 7. She takes the service out again. The key is deleted.');
    await app.read(aiSetupProvider.notifier).removeService();
    expect(app.read(aiSetupProvider).serviceAdded, isFalse);
    expect(await RustVault(dirA.path).read(AiSetupController.keyService), isNull, reason: 'the key is gone from the vault');
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 300);
  });
}
