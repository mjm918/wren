// Two copies of one doc, edited at the same time through the real server:
// both end with the same text, and a teammate it is shared with reads it.
//
//   cd ../server && docker compose -f compose.dev.yml up -d     (chat server on :8008)
//   flutter test integration_test/real_docs_live_test.dart -d macos
import 'dart:convert';
import 'dart:io';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wren/app_overrides.dart';
import 'package:wren/backend/live_docs.dart';
import 'package:wren/backend/matrix_records.dart';
import 'package:wren/backend/real_spaces.dart';
import 'package:wren/backend/spaces.dart';
import 'package:wren/backend/team.dart';
import 'package:wren/features/docs/doc_editor.dart';
import 'package:wren/features/docs/doc_live.dart';
import 'package:wren/features/docs/docs_models.dart';
import 'package:wren/features/docs/docs_repository.dart';
import 'package:wren/features/docs/docs_state.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/src/rust/api/core.dart' as rust;
import 'package:wren/src/rust/api/docs.dart' as live;

import 'support.dart';

/// The plain text of every block, in order.
List<String> textsOfJson(Map<String, dynamic> json) {
  final out = <String>[];
  void walk(Map<String, dynamic> n) {
    final delta = (n['data'] as Map?)?['delta'];
    if (delta is List) out.add([for (final op in delta) (op as Map)['insert'] ?? ''].join());
    for (final c in (n['children'] as List?) ?? const []) {
      walk(c as Map<String, dynamic>);
    }
  }

  walk((json['document'] ?? json) as Map<String, dynamic>);
  return out;
}

List<String> textsOf(EditorState es) => [for (final n in es.document.root.children) n.delta?.toPlainText() ?? ''];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(startRealApp);

  testWidgets('A doc edited by two copies at once ends the same everywhere', (tester) async {
    final root = Directory.systemTemp.createTempSync('wren-live-');
    addTearDown(() async {
      await rust.shutdown();
      await removeFolder(root);
    });
    final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final home = 'http://$server';
    final dirA = Directory('${root.path}/aina')..createSync();
    final dirB = Directory('${root.path}/mei')..createSync();

    step('live 1. Mei and Aina make accounts.');
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    final mei = await rust.registerWithToken(homeserver: home, username: 'mei$stamp', password: 'B-$stamp-Qr47-pw', registrationToken: signUpCode);
    await openTeamRoom();
    await rust.shutdown();
    await rust.coreStart(dataDir: '${dirA.path}/matrix', deviceName: 'Aina test device');
    final aina = await rust.registerWithToken(homeserver: home, username: 'aina$stamp', password: 'A-$stamp-Tz81-pw', registrationToken: signUpCode);
    await openTeamRoom();
    await rust.shutdown();

    step('live 2. Aina makes a doc, shares it with Mei, and opens it.');
    await tester.pumpWidget(WrenRoot(key: UniqueKey(), overrides: await appOverrides(dataDir: dirA)));
    await waitFor(tester, find.byType(Sidebar), seconds: 60, why: 'the app to open signed in');
    final app = ProviderScope.containerOf(tester.element(find.byType(WrenApp)));
    final plan = await app.read(docsRepositoryProvider).createDoc(title: 'Plan $stamp');
    await app.read(spaceSharingProvider)!.add(DocKinds.doc, plan.id, [mei.userId]);
    await tester.tap(find.descendant(of: find.byType(Sidebar), matching: find.text('Docs')));
    await settle(tester, 600);
    app.read(selectedDocProvider.notifier).set(plan.id);
    await waitFor(tester, find.byType(DocEditor), why: 'the editor');
    late EditorState es;
    final ready = DateTime.now().add(const Duration(seconds: 40));
    while (true) {
      final s = tester.state<DocEditorState>(find.byType(DocEditor)).editorState;
      if (s != null) {
        es = s;
        break;
      }
      if (DateTime.now().isAfter(ready)) fail('The editor did not load the doc.');
      await tester.pump(const Duration(milliseconds: 100));
    }

    step('live 3. Aina types a line. A second copy of the doc (her other device) gets it from the room.');
    final first = es.document.root.children.first;
    final tr = es.transaction..insertText(first, 0, 'Hello');
    await es.apply(tr);
    await settle(tester, 800);
    final hub = app.read(spacesHubProvider)!;
    final other = (await RustDocLive.open(hub: hub, docId: plan.id, saved: const {}))!;
    addTearDown(other.close);
    await until(Stream.periodic(const Duration(milliseconds: 200), (_) => textsOfJson(other.document)), (t) => t.contains('Hello'),
        why: 'the other copy to have "Hello"');

    step('live 4. Both type in the same line at the same moment. Both keep their words.');
    // The other copy puts "Mei: " in front; the editor adds " (Aina)" at the end.
    final mine = other.document;
    final block = ((mine['document'] as Map)['children'] as List).first as Map<String, dynamic>;
    (block['data'] as Map)['delta'] = [
      {'insert': 'Mei: Hello'},
    ];
    other.local(mine);
    final tr2 = es.transaction..insertText(es.document.root.children.first, 5, ' (Aina)');
    await es.apply(tr2);
    final both = DateTime.now().add(const Duration(seconds: 40));
    while (textsOf(es).first != 'Mei: Hello (Aina)' || textsOfJson(other.document).first != 'Mei: Hello (Aina)') {
      if (DateTime.now().isAfter(both)) {
        fail('The copies did not meet. Editor: ${textsOf(es)}, other copy: ${textsOfJson(other.document)}');
      }
      await tester.pump(const Duration(milliseconds: 150));
    }

    step('live 5. A new line from the other copy shows in the editor, with Aina\'s cursor where it was.');
    es.selection = Selection.collapsed(Position(path: [0], offset: 3));
    final next = other.document;
    ((next['document'] as Map)['children'] as List).add({
      'type': 'paragraph',
      'id': 'from-other-$stamp',
      'data': {
        'delta': [
          {'insert': 'A second line'},
        ],
      },
    });
    other.local(next);
    await until(Stream.periodic(const Duration(milliseconds: 150), (_) => textsOf(es)), (t) => t.contains('A second line'), why: 'the new line in the editor');
    await settle(tester, 300);
    expect(es.selection?.start.path, [0]);
    expect(es.selection?.start.offset, 3, reason: 'the cursor did not jump');
    await settle(tester, 1500);
    await other.close();
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 500);

    step('live 6. Mei opens it on her device: the same text, read from encrypted updates.');
    await rust.shutdown();
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    await rust.restore();
    final team = await openTeamRoom();
    final meiHub = SpacesHub(me: mei.userId, rooms: RustSpaceRooms(me: mei.userId, teamRoom: Future.value(team)), roomFor: RustRecordRoom.new);
    addTearDown(() => meiHub.dispose().timeout(const Duration(seconds: 10), onTimeout: () {}));
    await until(meiHub.watch(DocKinds.doc), (rs) => rs.any((r) => r.id == plan.id), seconds: 60, why: 'the shared doc on Mei\'s side');
    final room = meiHub.roomOf(DocKinds.doc, plan.id)!;
    final events = await rust.loadAppEvents(roomId: room, typePrefix: RustDocLive.type);
    expect(events, isNotEmpty);
    final parts = [
      for (final e in events)
        if ((jsonDecode(e.contentJson) as Map)['u'] case final String u) base64Decode(u),
    ];
    final hers = live.LiveDoc.open(parts: parts);
    expect(textsOfJson(jsonDecode(hers.document()) as Map<String, dynamic>), ['Mei: Hello (Aina)', 'A second line']);
    expect(events.every((e) => e.senderId == aina.userId), isTrue);
    hers.dispose();

    step('live 7. Mei opens the doc too; her app tells the others she is here.');
    final meiLive = (await RustDocLive.open(hub: meiHub, docId: plan.id, saved: const {}))!;
    // Her hello goes straight to Aina's device, encrypted; the server keeps
    // it for Aina until she is online. (No close here: that says goodbye.)
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(meiLive.peers.value, isEmpty, reason: 'Aina is not online');

    step('live 8. Aina is back: she sees Mei is here, and puts her cursor in the text.');
    await rust.shutdown();
    await rust.coreStart(dataDir: '${dirA.path}/matrix', deviceName: 'Aina test device');
    await rust.restore();
    final ainaTeam = await openTeamRoom();
    final ainaHub = SpacesHub(me: aina.userId, rooms: RustSpaceRooms(me: aina.userId, teamRoom: Future.value(ainaTeam)), roomFor: RustRecordRoom.new);
    addTearDown(() => ainaHub.dispose().timeout(const Duration(seconds: 10), onTimeout: () {}));
    await until(ainaHub.watch(DocKinds.doc), (rs) => rs.any((r) => r.id == plan.id), seconds: 60, why: 'the doc on Aina\'s side');
    final ainaLive = (await RustDocLive.open(hub: ainaHub, docId: plan.id, saved: const {}))!;
    await until(
      Stream.periodic(const Duration(milliseconds: 200), (_) => ainaLive.peers.value),
      (ps) => ps.any((p) => p.userId == mei.userId),
      seconds: 30,
      why: 'Mei among the people in the doc',
    );
    final firstId = (((ainaLive.document['document'] as Map)['children'] as List).first as Map)['id'] as String;
    ainaLive.cursor((id: firstId, offset: 4, endId: firstId, endOffset: 4));
    await Future<void>.delayed(const Duration(seconds: 3));

    step('live 9. On Mei\'s side Aina\'s cursor shows at the same letter.');
    await rust.shutdown();
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    await rust.restore();
    final meiTeam = await openTeamRoom();
    final meiHub2 = SpacesHub(me: mei.userId, rooms: RustSpaceRooms(me: mei.userId, teamRoom: Future.value(meiTeam)), roomFor: RustRecordRoom.new);
    addTearDown(() => meiHub2.dispose().timeout(const Duration(seconds: 10), onTimeout: () {}));
    await until(meiHub2.watch(DocKinds.doc), (rs) => rs.any((r) => r.id == plan.id), seconds: 60, why: 'the doc on Mei\'s side');
    final meiLive2 = (await RustDocLive.open(hub: meiHub2, docId: plan.id, saved: const {}))!;
    final seen = await until(
      Stream.periodic(const Duration(milliseconds: 200), (_) => meiLive2.peers.value),
      (ps) => ps.any((p) => p.userId == aina.userId && p.cursor?.id == firstId && p.cursor?.offset == 4),
      seconds: 30,
      why: 'Aina\'s cursor on Mei\'s side',
    );
    final ainaThere = seen.firstWhere((p) => p.userId == aina.userId);
    expect(ainaThere.color, isNotNull);
    expect(ainaThere.name, isNotEmpty);
    // In Mei's editor it is drawn on the first block.
    final meiEditor = EditorState(document: bodyFromJson(meiLive2.document));
    final drawn = remoteSelectionsFor(meiEditor, seen);
    expect(drawn.single.selection.start.offset, 4);
    expect(drawn.single.selection.start.path, [0]);
    meiEditor.dispose();
    await meiLive2.close();
    // Unused on purpose: closing them would say goodbye on a stopped core.
    expect(meiLive.docId, plan.id);
    expect(ainaLive.docId, plan.id);
  });
}
