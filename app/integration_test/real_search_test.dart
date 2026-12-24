// Search in the real app against a real chat server: old and new messages
// and a doc are found, a found message can be jumped to, and Ask AI gets
// its sources. Everything end-to-end encrypted, and the index stays on
// this computer.
//
//   cd ../server && docker compose -f compose.dev.yml up -d     (chat server on :8008)
//   flutter test integration_test/real_search_test.dart -d macos
//
// "Aina" uses the real app. "Mei" is driven straight through the Rust core
// (one core runs at a time, so the test switches between their folders).
// Smart search stays off: nothing is downloaded.
import 'dart:io';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wren/app_overrides.dart';
import 'package:wren/backend/rust_search.dart';
import 'package:wren/backend/team.dart';
import 'package:wren/data/models.dart';
import 'package:wren/features/docs/docs_state.dart';
import 'package:wren/features/search/open_found.dart';
import 'package:wren/features/search/search_index.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/src/rust/api/core.dart' as rust;
import 'package:wren/src/rust/api/vault.dart' as rust_vault;
import 'package:wren/state/app_state.dart';

import 'support.dart';

/// The name of the index key in the vault (`app/rust/src/api/index.rs`).
const indexKeyName = 'search.index.key';

bool _hasBlock(Node node, String id) => node.id == id || node.children.any((c) => _hasBlock(c, id));

/// Pumps the app until [ok] says yes.
Future<void> eventually(WidgetTester tester, bool Function() ok, {int seconds = 30, required String why}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('Waited $seconds s for $why');
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(startRealApp);

  testWidgets('Messages and docs are found, opened at the right place, and given to Ask AI', (tester) async {
    final root = Directory.systemTemp.createTempSync('wren-search-');
    addTearDown(() async {
      await rust.shutdown();
      await removeFolder(root);
    });
    final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final home = 'http://$server';
    final dirA = Directory('${root.path}/aina')..createSync();
    final dirB = Directory('${root.path}/mei')..createSync();
    // Words nobody else on the server uses.
    final oldWord = 'papaya$stamp', docWord = 'durian$stamp', newWord = 'rambutan$stamp';
    final channel = 'launch-$stamp';
    // Accounts made for this run on the test server, like in the other real tests.
    final nameA = 'aina$stamp', nameB = 'mei$stamp';
    final passA = 'A-$stamp-Tz81-pw', passB = 'B-$stamp-Qr47-pw';

    step('search 1. Aina and Mei make accounts.');
    await rust.coreStart(dataDir: '${dirA.path}/matrix', deviceName: 'Aina test device');
    final aina = await rust.registerWithToken(homeserver: home, username: nameA, password: passA, registrationToken: signUpCode);
    await rust.setDisplayName(name: 'Aina Test');
    await openTeamRoom();
    await rust.shutdown();
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    await rust.registerWithToken(homeserver: home, username: nameB, password: passB, registrationToken: signUpCode);
    await rust.setDisplayName(name: 'Mei Test');
    await openTeamRoom();

    step('search 2. Mei makes a channel with Aina and writes more than one screen of messages.');
    final roomId = await rust.createRoom(name: channel, inviteUserIds: [aina.userId]);
    await rust.shutdown();
    // Aina joins (the app would do this by itself), so Mei's messages are
    // encrypted for her device too.
    await rust.coreStart(dataDir: '${dirA.path}/matrix', deviceName: 'Aina test device');
    await rust.restore();
    await until(rust.watchRooms(), (rooms) => rooms.any((r) => r.id == roomId && r.isInvite), seconds: 60, why: 'the invite on Aina\'s side');
    await rust.acceptInvite(roomId: roomId);
    await rust.shutdown();
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    await rust.restore();
    await until(rust.watchRooms(), (rooms) => rooms.any((r) => r.id == roomId && r.joinedMembers.toInt() == 2), seconds: 60, why: 'Mei to see Aina in the channel');
    await rust.sendText(roomId: roomId, body: 'We ship the $oldWord build on Friday.');
    const fillers = 60;
    for (var i = 0; i < fillers; i++) {
      await rust.sendText(roomId: roomId, body: 'filler line $i');
    }
    await until(
      rust.watchTimeline(roomId: roomId),
      (items) => items.whereType<rust.TimelineEntry_Message>().where((m) => m.field0.eventId != null && m.field0.sendState is rust.SendState_Sent).length >= fillers + 1,
      seconds: 120,
      why: 'all of Mei\'s messages to be sent',
    );
    await rust.shutdown();

    step('search 3. Aina opens the app. Search reads the old messages in the background.');
    await tester.pumpWidget(WrenRoot(key: UniqueKey(), overrides: await appOverrides(dataDir: dirA)));
    await waitFor(tester, find.byType(Sidebar), seconds: 60, why: 'the app to open signed in');
    final context = tester.element(find.byType(WrenApp));
    final app = ProviderScope.containerOf(context);
    final index = app.read(searchIndexProvider);
    expect(index, isA<RustSearchIndex>(), reason: 'the real app has the real index');
    final first = await until(index!.watchStatus(), (_) => true, seconds: 20, why: 'the first state of the index');
    expect(first.on, isTrue);
    expect(first.smart.step, SmartStep.off, reason: 'smart search is off until the person asks for it');
    final read = await until(index.watchStatus(), (s) => s.chats > 0 && s.chatsDone == s.chats && s.messages > fillers, seconds: 120, why: 'every chat to be read to its first message');
    expect(read.problem, isNull);
    expect(read.unreadable, 0, reason: 'Aina was in the channel before the first message');
    expect(File('${dirA.path}/matrix/search/wren-index.db').existsSync(), isTrue);
    expect(await rust_vault.vaultGet(dir: dirA.path, name: indexKeyName), hasLength(64), reason: 'the key of the index is in the vault');

    step('search 4. The first message of the channel is found by one of its words.');
    final old = await index.search(SearchQuery(oldWord));
    expect(old.hits, hasLength(1));
    final found = old.hits.single;
    expect(found.kind, FoundKind.message);
    expect(found.sourceId, roomId);
    expect(found.sourceTitle, channel);
    expect(found.authorName, 'Mei Test');
    expect(found.line, contains(oldWord));
    expect(found.snippet.where((p) => p.hit).map((p) => p.text), [oldWord]);
    expect(found.time.isUtc, isFalse);
    expect(old.usedMeaning, isFalse);
    // The same search, narrowed the way the search window does it.
    final narrow = await index.search(SearchQuery(oldWord, kinds: const {FoundKind.message}, sourceIds: [roomId], from: DateTime.now().subtract(const Duration(days: 1)), limit: 20));
    expect(narrow.hits.map((h) => h.id), [found.id]);
    expect((await index.search(SearchQuery(oldWord, kinds: const {FoundKind.doc}))).hits, isEmpty);
    expect((await index.search(SearchQuery(oldWord, personIds: [aina.userId]))).hits, isEmpty, reason: 'Mei wrote it, not Aina');
    expect((await index.search(const SearchQuery('  '))).hits, isEmpty);

    step('search 5. A click on it loads the chat back to that message and opens it there.');
    final chats = app.read(chatRepositoryProvider);
    await until(chats.watchChats(), (list) => list.any((c) => c.id == roomId), why: 'the channel in the chat list');
    expect(await chats.loadUntil(found.sourceId, found.anchor), isTrue);
    await until(
      chats.watchTimeline(roomId),
      (entries) => entries.any((e) => e is MessageEntry && e.message.id == found.anchor && (e.message.text ?? '').contains(oldWord)),
      seconds: 10,
      why: 'the found message in the timeline, under the id search gave',
    );
    expect(await chats.loadUntil(found.sourceId, r'$nothing-like-this:example.org'), isFalse, reason: 'a message that is not there ends with false, not with a wait');
    await eventually(tester, () => app.read(chatsProvider).value?.any((c) => c.id == roomId) ?? false, why: 'the app to list the channel');
    expect(await openFound(context, found), isTrue);
    expect(app.read(selectedChatProvider), roomId);
    await waitFor(tester, find.textContaining(oldWord, findRichText: true), why: 'the found message on screen');

    step('search 6. A message Aina writes now is found within seconds, under the id it has on screen.');
    await chats.sendText(roomId, 'The $newWord order is in.');
    final shown = await until(
      chats.watchTimeline(roomId),
      (entries) => entries.any((e) => e is MessageEntry && (e.message.text ?? '').contains(newWord) && e.message.status != 'Sending…'),
      why: 'Aina\'s message to be sent',
    );
    final shownId = shown.whereType<MessageEntry>().firstWhere((e) => (e.message.text ?? '').contains(newWord)).message.id;
    final fresh = await until(Stream.periodic(const Duration(milliseconds: 300)).asyncMap((_) => index.search(SearchQuery(newWord))), (r) => r.hits.isNotEmpty, seconds: 15, why: 'the new message to be found');
    expect(fresh.hits.single.anchor, shownId, reason: 'a message sent from here keeps its id on screen, and search points at that id');
    expect(fresh.hits.single.authorId, aina.userId);
    expect(await chats.loadUntil(roomId, fresh.hits.single.anchor), isTrue);

    step('search 7. A doc Aina writes is found a few seconds later, at the right block.');
    final docs = app.read(docsRepositoryProvider);
    final plan = await docs.createDoc(title: 'Plan $stamp');
    final body = Document(
      root: pageNode(
        children: [
          headingNode(level: 1, delta: Delta()..insert('Fruit')),
          paragraphNode(delta: Delta()..insert('The $docWord stall opens at seven.')),
        ],
      ),
    );
    final blockId = body.root.children.last.id;
    await docs.saveBody(plan.id, body);
    final inDoc = await until(Stream.periodic(const Duration(milliseconds: 500)).asyncMap((_) => index.search(SearchQuery(docWord))), (r) => r.hits.isNotEmpty, seconds: 40, why: 'the doc to be found');
    final part = inDoc.hits.single;
    expect(part.kind, FoundKind.doc);
    expect(part.sourceId, plan.id);
    expect(part.sourceTitle, 'Plan $stamp');
    expect(part.anchor, blockId, reason: 'the anchor is the id of the block in the editor');
    expect(await docs.doc(part.sourceId), isNotNull);
    expect(_hasBlock((await docs.loadBody(part.sourceId)).root, part.anchor), isTrue);
    await until(index.watchStatus(), (s) => s.docs >= 1, why: 'the doc to be counted');
    expect((await index.search(SearchQuery(docWord, kinds: const {FoundKind.message}))).hits, isEmpty);
    expect(await openFound(context, part), isTrue);
    expect(app.read(selectedDocProvider), plan.id);
    expect(app.read(sectionProvider), Section.docs);
    await settle(tester, 800);

    step('search 8. Ask AI gets its sources: numbered from 1, each one a place that can be opened.');
    final sources = await index.sourcesFor(SearchQuery('when does the $docWord stall open and what about the $oldWord build'));
    expect(sources, isNotEmpty);
    expect([for (final s in sources) s.number], [for (var i = 1; i <= sources.length; i++) i]);
    expect(sources.every((s) => s.text.trim().isNotEmpty && s.title.trim().isNotEmpty), isTrue);
    final titles = [for (final s in sources) s.title];
    final fromDoc = sources.firstWhere((s) => s.found.kind == FoundKind.doc && s.text.contains(docWord), orElse: () => fail('The doc is not among the sources: $titles'));
    expect(fromDoc.found.sourceId, plan.id);
    expect(fromDoc.found.anchor, blockId);
    final fromChat = sources.firstWhere((s) => s.found.kind == FoundKind.message && s.text.contains(oldWord), orElse: () => fail('The message is not among the sources: $titles'));
    expect(fromChat.found.sourceId, roomId);
    expect(fromChat.found.anchor, found.anchor, reason: 'the row under an answer opens the same message');
    expect(fromChat.found.line, isNotEmpty);
    // Only from one chat, the way "Ask about this chat" does it.
    final onlyChat = await index.sourcesFor(SearchQuery('the $oldWord build', sourceIds: [roomId]));
    expect(onlyChat, isNotEmpty);
    expect(onlyChat.every((s) => s.found.sourceId == roomId), isTrue);
    // The other boxes of the search window hold for the AI too: kind and time.
    final onlyDocs = await index.sourcesFor(SearchQuery('when does the $docWord stall open and what about the $oldWord build', kinds: {FoundKind.doc}));
    expect(onlyDocs, isNotEmpty);
    expect(onlyDocs.every((s) => s.found.kind == FoundKind.doc), isTrue);
    expect(await index.sourcesFor(SearchQuery('the $oldWord build', from: DateTime.now().add(const Duration(days: 1)))), isEmpty);
    expect(await index.sourcesFor(const SearchQuery('   ')), isEmpty);

    step('search 9. Pause, off and on again: the state says so, and the index comes back.');
    await index.setPaused(true);
    await until(index.watchStatus(), (s) => s.paused, why: 'the index to say it is paused');
    await index.setPaused(false);
    await until(index.watchStatus(), (s) => !s.paused, why: 'the index to go on');
    await index.setOn(false);
    final off = await until(index.watchStatus(), (s) => !s.on, why: 'search to be off');
    expect(off.messages, 0);
    expect(File('${dirA.path}/matrix/search/wren-index.db').existsSync(), isFalse, reason: 'off keeps nothing on this computer');
    expect((await index.search(SearchQuery(oldWord))).hits, isEmpty);
    await index.setOn(true);
    await until(index.watchStatus(), (s) => s.on && s.chats > 0 && s.chatsDone == s.chats && s.messages > fillers, seconds: 120, why: 'the index to be built again');
    expect((await index.search(SearchQuery(oldWord))).hits, hasLength(1));
    await until(Stream.periodic(const Duration(milliseconds: 500)).asyncMap((_) => index.search(SearchQuery(docWord))), (r) => r.hits.isNotEmpty, seconds: 40, why: 'the doc to be fed again');

    step('search 10. Sign-out leaves no index and no key behind.');
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 500);
    await rust.logout();
    expect(Directory('${dirA.path}/matrix/search').existsSync(), isFalse);
    expect(await rust_vault.vaultGet(dir: dirA.path, name: indexKeyName), isNull);
  });
}
