// The real app against a real chat server: a new team sees no sample data,
// and what one person adds (a task, an event, a doc, a meeting) reaches a
// teammate's device end-to-end encrypted.
//
//   cd ../server && docker compose -f compose.dev.yml up -d     (chat server on :8008)
//   flutter test integration_test/real_team_test.dart -d macos
import 'package:wren/backend/core_streams.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wren/backend/matrix_records.dart';
import 'package:wren/backend/real_spaces.dart';
import 'package:wren/backend/spaces.dart';
import 'package:wren/features/docs/docs_repository.dart';
import 'package:wren/features/sharing/share_sheet.dart';
import 'package:wren/features/tasks/models.dart';
import 'package:wren/app_overrides.dart';
import 'package:wren/backend/real.dart';
import 'package:wren/backend/team.dart';
import 'package:wren/features/calendar/calendar_state.dart';
import 'package:wren/features/calendar/models.dart';
import 'package:wren/features/docs/docs_state.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/features/tasks/tasks_state.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/src/rust/api/core.dart' as rust;

import 'support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(startRealApp);

  testWidgets('A new team has no sample data, and team data is shared encrypted', (tester) async {
    final root = Directory.systemTemp.createTempSync('wren-team-');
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

    Future<void> openPart(String label) async {
      await tester.tap(find.descendant(of: find.byType(Sidebar), matching: find.text(label)));
      await settle(tester, 600);
    }

    // What the design board shows. None of it may reach a real team.
    void noSampleData(String where) {
      for (final sample in ['Pricing review', 'Daniel Okafor', 'Pricing page', 'Launch day check-in', 'North Studio']) {
        expect(find.textContaining(sample), findsNothing, reason: 'sample data "$sample" on $where');
      }
    }

    step('1. Mei makes her account and joins the team room.');
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    final mei = await rust.registerWithToken(homeserver: home, username: nameB, password: passB, registrationToken: signUpCode);
    await rust.setDisplayName(name: meiName);
    final teamRoom = await openTeamRoom();
    await rust.shutdown();

    step('2. Aina makes hers; the app starts signed in.');
    await rust.coreStart(dataDir: '${dirA.path}/matrix', deviceName: 'Aina test device');
    final aina = await rust.registerWithToken(homeserver: home, username: nameA, password: passA, registrationToken: signUpCode);
    await rust.shutdown();
    final overrides = await appOverrides(dataDir: dirA);
    await tester.pumpWidget(WrenRoot(key: UniqueKey(), overrides: overrides));
    await waitFor(tester, find.byType(Sidebar), seconds: 60, why: 'the app to open signed in');
    final container = ProviderScope.containerOf(tester.element(find.byType(WrenApp)));
    expect(await container.read(teamRoomProvider), teamRoom, reason: 'both people are in the same team room');
    noSampleData('Messenger');
    expect(find.text('launch'), findsNothing, reason: 'no sample pinned chat');

    step('3. Contacts lists the real team.');
    await openPart('Contacts');
    // The test server's team grows with every run, and the list only builds
    // the rows in view. So Mei is looked up by name, as a person would.
    await waitFor(tester, find.widgetWithText(TextField, 'Search people'), why: 'the search box of Contacts');
    await tester.enterText(find.widgetWithText(TextField, 'Search people'), meiName);
    await waitFor(tester, find.text(meiName), why: 'Mei in Contacts');
    await tester.enterText(find.widgetWithText(TextField, 'Search people'), '');
    await settle(tester, 400);
    noSampleData('Contacts');

    step('4. Tasks: empty, then a task Aina adds shows up.');
    await openPart('Tasks');
    noSampleData('Tasks');
    final tasks = container.read(tasksRepositoryProvider);
    final list = await tasks.addList('Launch $stamp');
    await tasks.addTask(listId: list.id, title: 'Check the yearly price $stamp', assignee: aina.userId);
    await waitFor(tester, find.text('Launch $stamp'), why: 'the new task list');
    await tester.tap(find.text('Launch $stamp').first);
    await waitFor(tester, find.text('Check the yearly price $stamp'), why: 'the new task');
    // A new list is private. Aina shares it with Mei.
    final sharing = container.read(shareSheetSharingProvider)!;
    expect((await sharing.audience(TaskKinds.list, list.id)).people, [aina.userId], reason: 'a new list starts with only its maker');
    await sharing.add(TaskKinds.list, list.id, [mei.userId]);

    step('5. Calendar: the team calendar is there; a new event shows up.');
    await openPart('Calendar');
    noSampleData('Calendar');
    await waitFor(tester, find.text('Team'), why: 'the first calendar, made for a new team');
    final now = DateTime.now();
    final noon = DateTime(now.year, now.month, now.day, 12);
    await container.read(calendarRepositoryProvider).addEvent(
          CalendarEvent(id: '', calendarId: 'team', title: 'Team lunch $stamp', start: noon, end: noon.add(const Duration(hours: 1))),
        );
    await waitFor(tester, find.textContaining('Team lunch $stamp'), why: 'the new event');

    step('6. Docs: empty, then a new doc shows up.');
    await openPart('Docs');
    noSampleData('Docs');
    final plan = await container.read(docsRepositoryProvider).createDoc(title: 'Plan $stamp');
    await waitFor(tester, find.textContaining('Plan $stamp'), why: 'the new doc');
    await sharing.add(DocKinds.doc, plan.id, [mei.userId]);
    // This one stays private: Mei must never see it.
    await container.read(docsRepositoryProvider).createDoc(title: 'Private notes $stamp');
    await waitFor(tester, find.textContaining('Private notes $stamp'), why: 'the private doc');

    step('7. Meetings and Email start empty and say so.');
    await openPart('Meetings');
    await waitFor(tester, find.textContaining('Nothing planned'), why: 'the empty Meetings page');
    noSampleData('Meetings');
    final meeting = await container.read(meetingsRepositoryProvider).startInstant('Standup $stamp');
    expect(meeting.roomId, startsWith('!'), reason: 'the meeting has its own room on the server');
    await openPart('Email');
    await waitFor(tester, find.text('Add your email'), why: 'the add-account page');
    noSampleData('Email');

    step('8. Mei\'s device reads what Aina added. The server only holds encrypted events.');
    await tester.pumpWidget(const SizedBox());
    await settle(tester, 300);
    step('8a. app closed');
    await rust.shutdown().timeout(const Duration(seconds: 30), onTimeout: () => fail('Stopping Aina\'s core took over 30 s'));
    step('8b. Aina\'s core stopped');
    await rust.coreStart(dataDir: '${dirB.path}/matrix', deviceName: 'Mei test device');
    final back = await rust.restore().timeout(const Duration(seconds: 60), onTimeout: () => fail('Bringing back Mei\'s session took over 60 s'));
    expect(back?.userId, mei.userId);
    step('8c. Mei is back');
    final rooms = await until(rust.watchRooms().quick, (r) => r.any((x) => x.id == teamRoom), why: 'the team room on Mei\'s device');
    expect(rooms.firstWhere((x) => x.id == teamRoom).isEncrypted, isTrue, reason: 'team data is end-to-end encrypted');
    step('8d. Mei sees the team room');

    // Her own store, as the app opens it: every room she is in. The list and
    // the doc Aina shared come in as invites, which the app takes.
    final store = SpacesHub(me: mei.userId, rooms: RustSpaceRooms(me: mei.userId, teamRoom: Future.value(teamRoom)), roomFor: RustRecordRoom.new);
    addTearDown(() => store.dispose().timeout(const Duration(seconds: 10), onTimeout: () {}));
    Future<void> shared(String kind, String field, String value) async {
      final found = await until(store.watch(kind), (rs) => rs.any((r) => r.data[field] == value), seconds: 60, why: 'Mei to get the $kind "$value"');
      final record = found.firstWhere((r) => r.data[field] == value);
      expect(record.updatedBy, aina.userId, reason: 'the record says who wrote it');
    }

    await store.list('task').timeout(const Duration(seconds: 60), onTimeout: () => fail('Loading the team data on Mei\'s device took over 60 s'));
    step('8e. Mei\'s store is loaded');
    // Aina is offline now: what she wrote before sharing reaches Mei only
    // through the room keys handed over with the invite.
    await shared('task_list', 'name', 'Launch $stamp');
    await shared('task', 'title', 'Check the yearly price $stamp');
    await shared('calendar_event', 'title', 'Team lunch $stamp');
    await shared('doc', 'title', 'Plan $stamp');
    await shared('meeting', 'title', 'Standup $stamp');

    // She can join the meeting by its code: that puts her in its room.
    final hers = RecordMeetingsRepository(
      store,
      now: DateTime.now,
      openRoom: (address, title) => rust.openSharedRoom(aliasLocalpart: address, name: title, roomType: meetingRoomType),
    );
    final joined = await hers.findByCode(meeting.code);
    expect(joined?.roomId, meeting.roomId);
    expect(jsonEncode((await store.list('task')).map((r) => r.data['title']).toList()), contains('Check the yearly price $stamp'));
    expect([for (final r in await store.list('doc')) r.data['title']], isNot(contains('Private notes $stamp')), reason: 'a doc that was not shared stays private');
  });
}
