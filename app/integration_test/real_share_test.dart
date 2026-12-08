// Who can see what, on a real server: a list shared with one teammate is
// unreadable for another, and after un-sharing the first gets nothing new.
//
//   cd ../server && docker compose -f compose.dev.yml up -d     (chat server on :8008)
//   flutter test integration_test/real_share_test.dart -d macos
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wren/app_overrides.dart';
import 'package:wren/backend/core_streams.dart';
import 'package:wren/backend/matrix_records.dart';
import 'package:wren/backend/real_spaces.dart';
import 'package:wren/backend/spaces.dart';
import 'package:wren/backend/team.dart';
import 'package:wren/features/tasks/models.dart';
import 'package:wren/features/tasks/tasks_state.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/src/rust/api/core.dart' as rust;
import 'package:wren/widgets/controls.dart';

import 'support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(startRealApp);

  testWidgets('A shared list: Mei reads it, Ravi cannot; after un-sharing Mei gets nothing new', (tester) async {
    final root = Directory.systemTemp.createTempSync('wren-share-');
    addTearDown(() async {
      await rust.shutdown();
      await removeFolder(root);
    });
    final stamp = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final home = 'http://$server';
    final dirs = {for (final who in ['aina', 'mei', 'ravi']) who: Directory('${root.path}/$who')..createSync()};
    final ids = <String, String>{};
    final names = {'aina': 'Aina $stamp', 'mei': 'Mei $stamp', 'ravi': 'Ravi $stamp'};

    Future<void> become(String who, {bool make = false}) async {
      await rust.shutdown();
      await rust.coreStart(dataDir: '${dirs[who]!.path}/matrix', deviceName: '$who test device');
      if (make) {
        final a = await rust.registerWithToken(homeserver: home, username: '$who$stamp', password: '$who-$stamp-Kx93-pw', registrationToken: signUpCode);
        ids[who] = a.userId;
        await rust.setDisplayName(name: names[who]!);
      } else {
        await rust.restore();
      }
    }

    /// The person's store, as the app opens it: every room they are in.
    Future<SpacesHub> hubOf(String who) async {
      final team = await openTeamRoom();
      final hub = SpacesHub(me: ids[who]!, rooms: RustSpaceRooms(me: ids[who]!, teamRoom: Future.value(team)), roomFor: RustRecordRoom.new);
      addTearDown(() => hub.dispose().timeout(const Duration(seconds: 10), onTimeout: () {}));
      return hub;
    }

    Future<List<String>> titles(SpacesHub hub) async => [for (final r in await hub.list(TaskKinds.task)) '${r.data['title']}']..sort();

    step('share 1. Mei and Ravi make accounts and join the team.');
    await become('mei', make: true);
    await openTeamRoom();
    await become('ravi', make: true);
    await openTeamRoom();

    step('share 2. Aina makes a list in the app and shares it with Mei from the Share window.');
    await become('aina', make: true);
    await openTeamRoom();
    await rust.shutdown();
    await tester.pumpWidget(WrenRoot(key: UniqueKey(), overrides: await appOverrides(dataDir: dirs['aina'])));
    await waitFor(tester, find.byType(Sidebar), seconds: 60, why: 'the app to open signed in');
    final app = ProviderScope.containerOf(tester.element(find.byType(WrenApp)));
    final tasks = app.read(tasksRepositoryProvider);
    final list = await tasks.addList('Salaries $stamp');
    await tasks.addTask(listId: list.id, title: 'Before sharing $stamp');
    await tester.tap(find.descendant(of: find.byType(Sidebar), matching: find.text('Tasks')));
    await settle(tester, 600);
    await waitFor(tester, find.text('Salaries $stamp'), why: 'the new list');
    await tester.tap(find.text('Salaries $stamp').first);
    await settle(tester, 600);
    await tester.tap(find.byTooltip('Share this list'));
    await waitFor(tester, find.text('Share “Salaries $stamp”'), why: 'the Share window');
    await waitFor(tester, find.text('Only people added'), why: 'who can see it');
    await tester.tap(find.widgetWithText(TextField, 'Add people by name'));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Add people by name'), names['mei']!);
    // The name is in the box too; the person row is a plain Text.
    final meiRow = find.byWidgetPredicate((w) => w is Text && w.data == names['mei']);
    await waitFor(tester, meiRow, why: 'Mei in the people to add');
    await tester.tap(meiRow.first);
    await waitFor(tester, find.text('Added, not opened yet'), seconds: 30, why: 'Mei added to the list');
    expect(find.text(names['ravi']!), findsNothing);
    await tester.tap(find.widgetWithText(WButton, 'Done'));
    await settle(tester, 400);
    await tasks.addTask(listId: list.id, title: 'After sharing $stamp');
    final listRoom = app.read(spacesHubProvider)!.roomOf(TaskKinds.list, list.id)!;
    await settle(tester, 1500);
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 300);

    step('share 3. Mei opens the app on her side: the list comes in, with what was written before she was added.');
    await become('mei');
    final mei = await hubOf('mei');
    await until(mei.watch(TaskKinds.task), (rs) => rs.length >= 2, seconds: 60, why: 'both tasks on Mei\'s side');
    expect(await titles(mei), ['After sharing $stamp', 'Before sharing $stamp']);
    await mei.put(TaskKinds.task, 'from-mei', {'id': 'from-mei', 'list': list.id, 'title': 'From Mei $stamp'});
    expect(mei.roomOf(TaskKinds.task, 'from-mei'), mei.roomOf(TaskKinds.list, list.id), reason: 'her task goes into the shared list\'s room');
    await mei.dispose();

    step('share 4. Ravi is on the same server and in the same team, and sees nothing of it.');
    await become('ravi');
    final ravi = await hubOf('ravi');
    await ravi.list(TaskKinds.task);
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(await titles(ravi), isEmpty, reason: 'Ravi was not added');
    final raviRooms = await rust.watchRooms().quick.first;
    expect(raviRooms.where((r) => (r.roomType ?? '').endsWith('.list')), isEmpty, reason: 'Ravi is not even in the room');
    await ravi.dispose();

    step('share 5. Aina sees Mei\'s task, stops sharing with her, and writes something new.');
    await become('aina');
    final aina = await hubOf('aina');
    await until(aina.watch(TaskKinds.task), (rs) => rs.any((r) => r.data['title'] == 'From Mei $stamp'), seconds: 60, why: 'Mei\'s task on Aina\'s side');
    final sharing = SpaceSharing(
      hub: aina,
      members: (roomId) async => [for (final m in await rust.roomMembers(roomId: roomId)) (userId: m.userId, joined: m.isJoined)],
      invite: (roomId, userId) => rust.invite(roomId: roomId, userId: userId),
      remove: (roomId, userId) => rust.removeMember(roomId: roomId, userId: userId),
      roomsChanged: () => rust.watchRooms().quick.map((_) {}),
    );
    expect((await sharing.audience(TaskKinds.list, list.id)).people.toSet(), {ids['aina'], ids['mei']});
    await sharing.removePerson(TaskKinds.list, list.id, ids['mei']!);
    await aina.put(TaskKinds.task, 'after-removal', {'id': 'after-removal', 'list': list.id, 'title': 'After removal $stamp'});
    expect((await sharing.audience(TaskKinds.list, list.id)).people, [ids['aina']]);
    await aina.dispose();

    step('share 6. Mei gets nothing new, and her app deletes the list from her computer.');
    await become('mei');
    await wipeRoomsWhenLeft();
    final meiAgain = await hubOf('mei');
    await meiAgain.list(TaskKinds.task);
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(await titles(meiAgain), isNot(contains('After removal $stamp')));
    expect(await meiAgain.list(TaskKinds.list), isEmpty, reason: 'she is out of the room, so the list is not shown');
    final wipedBy = DateTime.now().add(const Duration(seconds: 30));
    while (true) {
      try {
        await rust.loadAppEvents(roomId: listRoom, typePrefix: RustRecordRoom.type);
      } on Object {
        break; // The room is gone from her device: nothing of it to read.
      }
      if (DateTime.now().isAfter(wipedBy)) fail('The list is still on Mei\'s computer.');
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    expect((await rust.watchRooms().quick.first).where((r) => r.id == listRoom), isEmpty);
    await meiAgain.dispose();

    step('share 7. Aina deletes a task: her app deletes its old copies from the room too.');
    await become('aina');
    final ainaAgain = await hubOf('aina');
    await until(ainaAgain.watch(TaskKinds.task), (rs) => rs.any((r) => r.data['title'] == 'Before sharing $stamp'), seconds: 60, why: 'the task');
    final before = (await ainaAgain.list(TaskKinds.task)).firstWhere((r) => r.data['title'] == 'Before sharing $stamp');
    await ainaAgain.remove(TaskKinds.task, before.id);
    final erasedBy = DateTime.now().add(const Duration(seconds: 30));
    while (true) {
      final left = await rust.loadAppEvents(roomId: listRoom, typePrefix: RustRecordRoom.type);
      if (!left.any((e) => e.contentJson.contains('Before sharing $stamp'))) break;
      if (DateTime.now().isAfter(erasedBy)) fail('The deleted task is still in the room.');
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    expect(await titles(ainaAgain), isNot(contains('Before sharing $stamp')));
    await ainaAgain.dispose();
  });
}
