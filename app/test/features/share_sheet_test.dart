// The Share window: who can see a list or doc, add people, take them out,
// switch between "only people added" and "everyone in the team".
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/backend/spaces.dart';
import 'package:wren/features/contacts/people.dart';
import 'package:wren/features/sharing/share_sheet.dart';
import 'package:wren/features/tasks/models.dart';
import 'package:wren/theme/tokens.dart';
import 'package:wren/widgets/surfaces.dart';

import '../fake_spaces.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// Does something whose work runs on real timers (the in-memory server),
/// then lets the screen catch up.
Future<void> act(WidgetTester tester, Future<void> Function() what) async {
  await tester.runAsync(() async {
    await what();
    await Future<void>.delayed(const Duration(milliseconds: 250));
  });
  await _settle(tester);
}

void main() {
  const people = [
    Person(id: '@aina:x', name: 'Aina Rahman'),
    Person(id: '@mei:x', name: 'Mei Tan'),
    Person(id: '@ravi:x', name: 'Ravi Kumar'),
  ];

  late Server server;
  late ServerRoom team;
  late SpacesHub aina;

  Future<void> open(WidgetTester tester, {SpaceSharing? sharing, bool useSharing = true}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (useSharing) shareSheetSharingProvider.overrideWithValue(sharing),
          teamDirectoryProvider.overrideWithValue(Stream.value(people)),
        ],
        child: MaterialApp(
          theme: wrenTheme(dark: false),
          home: Scaffold(
            body: WindowGround(
              child: Builder(
                builder: (context) => Center(
                  child: TextButton(onPressed: () => showShareSheet(context, kind: TaskKinds.list, id: 'l1', title: 'Launch'), child: const Text('open')),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await _settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await aina.dispose();
    await tester.pump(const Duration(seconds: 1));
  }

  setUp(() {
    server = Server();
    team = server.make(SpaceKind.team, '@aina:x')..add('@mei:x')..add('@ravi:x');
  });

  testWidgets('a new list: only me; add Mei by name; take her out again', (tester) async {
    late SpaceSharing sharing;
    await tester.runAsync(() async {
      final rooms = PersonRooms(server, '@aina:x', team.id);
      aina = SpacesHub(me: '@aina:x', rooms: rooms, roomFor: rooms.room, loadWait: const Duration(milliseconds: 200));
      await aina.put(TaskKinds.list, 'l1', {'id': 'l1', 'name': 'Launch'});
      sharing = fakeSharing(server, aina);
    });
    await tester.runAsync(() => open(tester, sharing: sharing));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await _settle(tester);

    expect(find.text('Share “Launch”'), findsOneWidget);
    expect(find.text('Only people added'), findsOneWidget);
    expect(find.textContaining('Only the people below can read it'), findsOneWidget);
    expect(find.text('You'), findsWidgets);

    await tester.enterText(find.byType(TextField), 'mei');
    await _settle(tester);
    expect(find.text('Mei Tan'), findsOneWidget);
    expect(find.text('Ravi Kumar'), findsNothing);
    await act(tester, () => tester.tap(find.text('Mei Tan')));
    final room = aina.roomOf(TaskKinds.list, 'l1')!;
    expect(server.rooms[room]!.members, {'@aina:x', '@mei:x'});
    expect(find.text('Can read and change'), findsOneWidget);

    await act(tester, () => tester.tap(find.byTooltip('Stop sharing with Mei Tan')));
    expect(server.rooms[room]!.members, {'@aina:x'});
    expect(find.text('Can read and change'), findsNothing);
    expect(find.textContaining('Wren deletes it from their computer'), findsOneWidget);
    await tester.runAsync(() => close(tester));
  });

  testWidgets('switch to everyone in the team, and back', (tester) async {
    late SpaceSharing sharing;
    await tester.runAsync(() async {
      final rooms = PersonRooms(server, '@aina:x', team.id);
      aina = SpacesHub(me: '@aina:x', rooms: rooms, roomFor: rooms.room, loadWait: const Duration(milliseconds: 200));
      await aina.put(TaskKinds.list, 'l1', {'id': 'l1', 'name': 'Launch'});
      sharing = fakeSharing(server, aina);
    });
    await tester.runAsync(() => open(tester, sharing: sharing));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await _settle(tester);

    await act(tester, () => tester.tap(find.text('Everyone in the team')));
    expect(aina.roomOf(TaskKinds.list, 'l1'), team.id);
    expect(find.textContaining('Everyone in the team can read and change it'), findsOneWidget);
    expect(find.byType(TextField), findsNothing, reason: 'no one to add: everyone already sees it');

    await act(tester, () => tester.tap(find.text('Only people added')));
    expect(aina.roomOf(TaskKinds.list, 'l1'), isNot(team.id));
    expect(find.textContaining('Only the people below can read it'), findsOneWidget);
    await tester.runAsync(() => close(tester));
  });

  testWidgets('sample data: the window says sharing needs the team server', (tester) async {
    final rooms = PersonRooms(server, '@aina:x', team.id);
    aina = SpacesHub(me: '@aina:x', rooms: rooms, roomFor: rooms.room);
    await open(tester, useSharing: false);
    expect(find.textContaining('Sharing needs your team\'s server'), findsOneWidget);
    await tester.runAsync(() => close(tester));
  });
}
