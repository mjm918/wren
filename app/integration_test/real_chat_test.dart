// The real app against a real chat server: two people, end-to-end encrypted.
//
//   cd ../server && docker compose -f compose.dev.yml up -d     (chat server on :8008)
//   flutter test integration_test/real_chat_test.dart -d macos
//
// "Aina" uses the app's own screens. "Mei" is driven straight through the Rust
// core (one core runs at a time, so the test switches between their folders).
import 'package:wren/backend/core_streams.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wren/app_overrides.dart';
import 'package:wren/backend/real.dart';
import 'package:wren/backend/team.dart';
import 'package:wren/features/messenger/new_chat_sheet.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/settings_sheet.dart';
import 'package:wren/src/rust/api/core.dart' as rust;

import 'support.dart';

List<String> textsOf(List<rust.TimelineEntry> items) => [
      for (final e in items)
        if (e case rust.TimelineEntry_Message(:final field0))
          if (field0.content case rust.MessageContent_Text(:final body)) body,
    ];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(startRealApp);

  testWidgets('Two people chat, end-to-end encrypted, through the real app', (tester) async {
    final root = Directory.systemTemp.createTempSync('wren-e2e-');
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

    Future<void> startMei() => rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');

    Future<void> openApp() async {
      final overrides = await appOverrides(dataDir: dirA);
      await tester.pumpWidget(WrenRoot(key: UniqueKey(), overrides: overrides));
    }

    Future<void> closeApp() async {
      await tester.pumpWidget(const SizedBox());
      await settle(tester, 300);
    }

    // 1. Mei makes her account.
    step('1. Mei makes her account.');
    await startMei();
    final mei = await rust.registerWithToken(homeserver: home, username: nameB, password: passB, registrationToken: signUpCode);
    expect(mei.userId, startsWith('@$nameB:'));
    await rust.setDisplayName(name: 'Mei Test');
    // What the app does right after sign-in: join the room the whole team is in.
    await rust.openSharedRoom(aliasLocalpart: teamRoomAddress, name: 'Team', roomType: teamRoomType);
    await rust.shutdown();

    // 2. Aina makes hers with the app's sign-in screens.
    step('2. Aina makes hers with the app\'s sign-in screens.');
    await openApp();
    await waitFor(tester, find.text('Join your team'));
    await tester.enterText(find.byType(TextField).first, server);
    await waitFor(tester, find.text('Online'), why: 'the app to find the server');
    await tester.tap(find.text('Continue'));
    await waitFor(tester, find.text('New here? Create an account'));
    await tester.tap(find.text('New here? Create an account'));
    await waitFor(tester, find.text('Sign-up code from your team'));
    await tester.enterText(find.byType(TextField).at(0), nameA);
    await tester.enterText(find.byType(TextField).at(1), passA);
    await tester.enterText(find.byType(TextField).at(2), signUpCode);
    await tester.tap(find.text('Create account'));

    // First device: the app makes a recovery key.
    await waitFor(tester, find.text('I saved it'), seconds: 60, why: 'the recovery key step');
    final container = ProviderScope.containerOf(tester.element(find.byType(WrenApp)));
    final end = DateTime.now().add(const Duration(seconds: 60));
    while (container.read(signInProvider).recoveryKey == null && DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    final recoveryKey = container.read(signInProvider).recoveryKey;
    expect(recoveryKey, isNotNull, reason: 'the server gave a recovery key');
    expect(find.text(recoveryKey!), findsOneWidget, reason: 'the key is shown to the person');
    await tester.tap(find.text('I saved it'));
    await waitFor(tester, find.text('Connect AI'));
    await tester.tap(find.text('Open Wren'));
    await waitFor(tester, find.text('No chats yet.'), why: 'the empty Messenger');

    // 3. Aina starts a chat with Mei from "New chat".
    step('3. Aina starts a chat with Mei from "New chat".');
    await tester.tap(find.bySemanticsLabel('New chat'));
    await waitFor(tester, find.byType(NewChatSheet));
    // Both are in the team room now, so the server lists Mei by her name.
    await container.read(teamRoomProvider);
    await tester.enterText(find.descendant(of: find.byType(NewChatSheet), matching: find.byType(TextField)).first, nameB);
    final meiRow = find.descendant(of: find.byType(NewChatSheet), matching: find.text('Mei Test'));
    await waitFor(tester, meiRow, why: 'Mei in the people search');
    await tester.tap(meiRow);
    await waitFor(tester, find.textContaining('invited Mei Test'), why: 'the new chat to open');
    expect(find.byType(NewChatSheet), findsNothing);
    expect(find.text('Encrypted'), findsOneWidget, reason: 'the chat says it is encrypted');
    expect(find.textContaining('💕'), findsNothing, reason: 'the server adds nothing to names');
    await closeApp();
    await rust.shutdown();

    // 4. Mei joins and writes first.
    step('4. Mei joins and writes first.');
    await startMei();
    expect((await rust.restore())?.userId, mei.userId, reason: 'Mei is still signed in on her device');
    final invited = await until(rust.watchRooms().quick, (r) => r.any((x) => x.isInvite), why: 'Mei to see the invite');
    final roomId = invited.firstWhere((x) => x.isInvite).id;
    await rust.acceptInvite(roomId: roomId);
    final joined = await until(rust.watchRooms().quick, (r) => r.any((x) => x.id == roomId && !x.isInvite), why: 'Mei to be in the room');
    expect(joined.firstWhere((x) => x.id == roomId).isEncrypted, isTrue, reason: 'the chat is encrypted');
    await rust.sendText(roomId: roomId, body: 'Hi Aina, Mei here.');
    await until(
      rust.watchTimeline(roomId: roomId).quick,
      (items) => items.any((e) => e is rust.TimelineEntry_Message && e.field0.isOwn && e.field0.sendState is rust.SendState_Sent),
      why: "Mei's message to reach the server",
    );
    await rust.shutdown();

    // 5. Aina's app comes back signed in, reads it and answers.
    step('5. Aina\'s app comes back signed in, reads it and answers.');
    await openApp();
    await waitFor(tester, find.text('Mei Test'), seconds: 60, why: "Aina's chat list after a restart");
    await tester.tap(find.text('Mei Test').first);
    await waitFor(tester, find.text('Hi Aina, Mei here.'), seconds: 60, why: "Mei's message, decrypted");
    await tester.enterText(find.byType(TextField).first, 'Got it. See you at 3.');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitFor(tester, find.text('Got it. See you at 3.'), why: 'my own message in the chat');
    await waitFor(tester, find.textContaining('Delivered'), seconds: 40, why: 'my message to be sent');
    await closeApp();
    await rust.shutdown();

    // 6. Mei can read the answer.
    step('6. Mei can read the answer.');
    await startMei();
    await rust.restore();
    await until(rust.watchTimeline(roomId: roomId).quick, (items) => textsOf(items).contains('Got it. See you at 3.'), why: "Aina's answer on Mei's side");
    // A device first gets the newest messages; older ones are asked for, as
    // the chat screen does when it opens.
    await rust.paginateBack(roomId: roomId, count: 20);
    final seen = await until(rust.watchTimeline(roomId: roomId).quick, (items) => textsOf(items).contains('Hi Aina, Mei here.'), why: "Mei's own first message after asking for older ones");
    expect(textsOf(seen), containsAllInOrder(['Hi Aina, Mei here.', 'Got it. See you at 3.']));
    await rust.shutdown();

    // 7. Aina signs out, signs in again, and her recovery key opens the old chat.
    step('7. Aina signs out, signs in again, and her recovery key opens the old chat.');
    await openApp();
    await waitFor(tester, find.text('Mei Test'), seconds: 60);
    await tester.tap(find.bySemanticsLabel(RegExp('Settings')).first);
    await waitFor(tester, find.byType(SettingsSheet));
    await tester.tap(find.text('Sign out'));
    await settle(tester);
    await tester.tap(find.text('Yes, sign out'));
    await waitFor(tester, find.text('Join your team'), seconds: 40, why: 'sign-in after signing out');

    await tester.enterText(find.byType(TextField).first, server);
    await waitFor(tester, find.text('Online'));
    await tester.tap(find.text('Continue'));
    await waitFor(tester, find.text('New here? Create an account'));
    await tester.enterText(find.byType(TextField).at(0), nameA);
    await tester.enterText(find.byType(TextField).at(1), passA);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitFor(tester, find.text('No other device? Use your recovery key'), seconds: 60, why: 'the device check on a second sign-in');
    await tester.tap(find.text('No other device? Use your recovery key'));
    await waitFor(tester, find.text('Unlock'));
    await tester.enterText(find.byType(TextField).first, recoveryKey);
    await tester.tap(find.text('Unlock'));
    await waitFor(tester, find.text('Connect AI'), seconds: 60, why: 'the recovery key to be accepted');
    await tester.tap(find.text('Open Wren'));
    await waitFor(tester, find.text('Mei Test'), seconds: 60);
    await tester.tap(find.text('Mei Test').first);
    await waitFor(tester, find.text('Hi Aina, Mei here.'), seconds: 90, why: 'old messages to open with the recovery key');
    // Once in the chat list (the last message) and once as a bubble.
    expect(find.text('Got it. See you at 3.'), findsWidgets);
    await closeApp();
  });
}
