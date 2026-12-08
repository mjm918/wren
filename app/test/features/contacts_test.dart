import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/contacts/contact_models.dart';
import 'package:wren/features/contacts/contacts_ai_panel.dart';
import 'package:wren/features/contacts/contacts_list.dart';
import 'package:wren/features/contacts/contacts_logic.dart';
import 'package:wren/features/contacts/contacts_repository.dart';
import 'package:wren/features/contacts/contacts_screen.dart';
import 'package:wren/features/contacts/contacts_seed.dart';
import 'package:wren/features/contacts/contacts_state.dart';
import 'package:wren/features/contacts/group_page.dart';
import 'package:wren/features/contacts/kit.dart';
import 'package:wren/features/contacts/people.dart';
import 'package:wren/features/contacts/person_page.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/theme/tokens.dart';
import 'package:wren/widgets/controls.dart';
import 'package:wren/widgets/surfaces.dart';

/// 10:42 in Kuala Lumpur on Wednesday 9 December 2026, as on the board.
/// Given in UTC so the tests read the same on any computer.
final _now = DateTime.utc(2026, 12, 9, 2, 42);

MemoryRecordStore _store() {
  final store = MemoryRecordStore(me: 'aina', clock: () => _now.millisecondsSinceEpoch);
  seedContactsDemo(store, _now);
  return store;
}

Future<List<Contact>> _contactsIn(RecordStore s) async => [
      for (final r in await s.list(ContactKinds.contact)) Contact.fromJson({...r.data, 'id': r.id}),
    ];

Future<List<ContactGroup>> _groupsIn(RecordStore s) async => [
      for (final r in await s.list(ContactKinds.group)) ContactGroup.fromJson({...r.data, 'id': r.id}),
    ];

Future<ContactGroup> _groupNamed(RecordStore s, String name) async => (await _groupsIn(s)).firstWhere((g) => g.name == name);

// ---------------------------------------------------------------------------
// Widget test helpers
// ---------------------------------------------------------------------------

const _big = Size(1440, 900);
const _small = Size(1080, 680);

/// Opens Contacts beside a gap as wide as the sidebar, like in the app.
Future<void> _open(WidgetTester tester, {Size size = _big, MemoryRecordStore? store, List<Override> overrides = const []}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        clockProvider.overrideWithValue(() => _now),
        contactsStoreProvider.overrideWithValue(store ?? _store()),
        ...overrides,
      ],
      child: MaterialApp(
        theme: wrenTheme(dark: false),
        home: const Scaffold(
          body: WindowGround(
            child: Row(children: [SizedBox(width: 236), Expanded(child: ContactsScreen())]),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
}

/// Lets streams, sheets and entrance motion finish. (Some dots never stop
/// moving, so pumpAndSettle cannot be used.)
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 2));
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(finder);
  await _settle(tester);
  expect(tester.takeException(), isNull);
}

Finder _inList(String text) => find.descendant(of: find.byType(ContactsList), matching: find.text(text));
Finder _inPage(String text) => find.descendant(of: find.byType(PersonPage), matching: find.text(text));
Finder _inGroupPage(String text) => find.descendant(of: find.byType(GroupPage), matching: find.text(text));
Finder _inSheet(String text) => find.descendant(of: find.byType(PopPanel), matching: find.text(text));
Finder _tab(String name) => find.descendant(of: find.byType(Segmented), matching: find.text(name));

/// The text box under a label in a sheet.
Finder _field(String label) => find.descendant(of: find.widgetWithText(WLabeled, label), matching: find.byType(TextField));

void main() {
  // -------------------------------------------------------------------------
  // Models and plain logic
  // -------------------------------------------------------------------------

  group('models', () {
    test('a contact and a group survive a trip through JSON', () {
      final c = Contact(
        id: 'c1',
        guest: true,
        name: 'Lena Hoff',
        role: 'Client',
        company: 'Brightside',
        email: 'lena@brightside.example',
        phone: '+49 30 5550 0176',
        city: 'Berlin',
        utcOffsetMinutes: 60,
        colorValue: 0xFF7C7C82,
        invitedBy: 'aina',
        joined: DateTime(2026, 11, 16),
        notes: 'Signs off the copy.',
      );
      final back = Contact.fromJson(c.toJson());
      expect(back.toJson(), c.toJson());
      expect(back.joined, DateTime(2026, 11, 16));
      expect(back.guest, isTrue);

      final g = ContactGroup(id: 'g1', name: 'Design', note: 'Pixels', memberIds: const ['mei', 'ravi'], order: 2, created: DateTime(2025, 1, 6));
      final g2 = ContactGroup.fromJson(g.toJson());
      expect(g2.toJson(), g.toJson());
      expect(g2.memberIds, ['mei', 'ravi']);
    });

    test('time differences are read and written in plain form', () {
      expect(parseUtcOffset('+9'), 540);
      expect(parseUtcOffset('9'), 540);
      expect(parseUtcOffset('-5'), -300);
      expect(parseUtcOffset('+5:30'), 330);
      expect(parseUtcOffset('UTC+1'), 60);
      expect(parseUtcOffset('soon'), isNull);
      expect(parseUtcOffset('+25'), isNull);
      expect(formatUtcOffset(540), '+9');
      expect(formatUtcOffset(330), '+5:30');
      expect(formatUtcOffset(-300), '-5');
      expect(formatUtcOffset(0), '+0');
    });

    test('a person shows the time where they are', () {
      final mei = sampleTeam.firstWhere((p) => p.id == 'mei');
      expect(mei.localTime(_now), '11:42');
      expect(roleAndTime(mei, _now), 'Designer · 11:42 in Tokyo');
      expect(roleAndTime(const Person(id: 'x', name: 'X', role: 'Writer'), _now), 'Writer');
      expect(roleAndTime(const Person(id: 'x', name: 'X', city: 'Oslo'), _now), 'Oslo');
    });

    test('a device says when it was seen and if it was checked', () {
      const mac = Device(id: 'a', name: 'MacBook Air', verified: true, active: true);
      expect(mac.seenLabel(_now), 'Seen now');
      expect(mac.activeAt(_now), isTrue);

      final old = Device(id: 'b', name: 'iPhone', verified: true, lastSeen: _now.subtract(const Duration(hours: 5)));
      expect(old.seenLabel(_now), 'Seen 5 hours ago');
      expect(old.activeAt(_now), isFalse);

      final fresh = Device(id: 'c', name: 'iPhone', kind: DeviceKind.phone, added: _now.subtract(const Duration(days: 1)));
      expect(fresh.seenLabel(_now), 'Added yesterday, not checked yet');
      expect(fresh.copyWith(verified: true, checkedAt: _now).seenLabel(_now), 'Checked just now');
    });
  });

  group('putting people together', () {
    test('team members come first by name, then guests, with the team records on top', () {
      final people = mergePeople(
        team: sampleTeam.reversed.toList(),
        contacts: const [
          Contact(id: 'omar', guest: true, name: 'Omar Farid', role: 'Freelance writer', company: 'Freelance', invitedBy: 'aina'),
          Contact(id: 'lena', guest: true, name: 'Lena Hoff', company: 'Brightside'),
          Contact(id: 'mei', phone: '+81 90 0000 0000', notes: 'Back on Monday.'),
        ],
        favourites: const {'mei', 'lena'},
        devices: sampleDevices(_now),
        me: 'aina',
      );

      expect([for (final e in people) e.id], ['aina', 'daniel', 'mei', 'ravi', 'sofia', 'tomas', 'lena', 'omar']);

      final mei = people[2];
      expect(mei.person.name, 'Mei Tanaka', reason: 'the name still comes from the directory');
      expect(mei.person.phone, '+81 90 0000 0000', reason: "the team's phone number wins");
      expect(mei.notes, 'Back on Monday.');
      expect(mei.favourite, isTrue);
      expect(mei.isGuest, isFalse);
      expect(mei.teamLine, 'Design');
      expect(mei.devices.length, 2);

      final aina = people.first;
      expect(aina.isMe, isTrue);
      expect(aina.contact, isNull);
      expect(aina.person.phone, '+60 3 5550 0142');

      final lena = people[6];
      expect(lena.isGuest, isTrue);
      expect(lena.person.access, Access.guest);
      expect(lena.teamLine, 'Brightside, outside the team');
      expect(lena.favourite, isTrue);
      expect(lena.onlineAt(_now), isFalse);

      final omar = people[7];
      expect(omar.person.managerId, 'aina');
      expect(omar.onlineAt(_now), isTrue, reason: 'his laptop is in use right now');
    });

    test('a record for a team member is never listed as a second person', () {
      final people = mergePeople(
        team: sampleTeam,
        contacts: const [Contact(id: 'mei', guest: true, name: 'Mei (old guest card)', notes: 'Was a guest once.')],
      );
      expect(people.where((e) => e.id == 'mei').length, 1);
      expect(people.firstWhere((e) => e.id == 'mei').person.name, 'Mei Tanaka');
      expect(people.firstWhere((e) => e.id == 'mei').notes, 'Was a guest once.');
    });

    test('search looks at the name, job, place, email and notes', () {
      final people = mergePeople(
        team: sampleTeam,
        contacts: const [
          Contact(id: 'lena', guest: true, name: 'Lena Hoff', role: 'Client at Brightside', company: 'Brightside', city: 'Berlin'),
          Contact(id: 'ravi', notes: 'Knows the billing code.'),
        ],
      );
      List<String> ids(String q) => [for (final e in searchPeople(people, q)) e.id];
      expect(ids(''), hasLength(7));
      expect(ids('mei'), ['mei']);
      expect(ids('TOKYO'), ['mei']);
      expect(ids('finance'), ['daniel']);
      expect(ids('brightside'), ['lena']);
      expect(ids('billing'), ['ravi']);
      expect(ids('northstudio support'), ['tomas']);
      expect(ids('nobody here'), isEmpty);
    });

    test('the page opens on the picked person, else the first favourite, else the first', () {
      final plain = mergePeople(team: sampleTeam, contacts: const []);
      expect(currentPerson(plain, null)!.id, 'aina');
      expect(currentPerson(plain, 'tomas')!.id, 'tomas');
      expect(currentPerson(plain, 'gone')!.id, 'aina');
      final starred = mergePeople(team: sampleTeam, contacts: const [], favourites: const {'mei'});
      expect(currentPerson(starred, null)!.id, 'mei');
      expect(currentPerson(const [], null), isNull);
    });
  });

  // -------------------------------------------------------------------------
  // Repository
  // -------------------------------------------------------------------------

  group('repository', () {
    late MemoryRecordStore store;
    late ContactsRepository repo;

    setUp(() {
      store = _store();
      repo = ContactsRepository(store, now: () => _now);
    });

    tearDown(() => store.dispose());

    test('the demo data has the guests, groups and favourite from the board', () async {
      final contacts = await repo.watchContacts().first;
      expect([for (final c in contacts) c.name]..sort(), ['Lena Hoff', 'Omar Farid']);
      expect(contacts.every((c) => c.guest), isTrue);

      final groups = await repo.watchGroups().first;
      expect([for (final g in groups.take(5)) g.name], ['Launch', 'Design', 'Product', 'Finance', 'Admins']);
      expect(groups, hasLength(10));
      expect(groups.first.memberIds, hasLength(6));

      expect(await repo.watchFavourites().first, {'mei'});

      final byId = {for (final e in mergePeople(team: sampleTeam, contacts: contacts)) e.id: e};
      expect([for (final g in groups.take(5)) groupLine(g, byId)], ['Everyone on the team', 'Mei, Ravi', 'Aina', 'Daniel', 'Can change team settings']);
      expect([for (final g in groupsOf('ravi', groups)) g.name], ['Engineering', 'Design', 'Launch']);
      expect([for (final g in groupsOf('aina', groups)) g.name], ['Product', 'Launch', 'Admins']);
      expect([for (final g in groupsOf('lena', groups)) g.name], ['Brightside launch']);
      expect([for (final g in searchGroups(groups, 'ravi', byId)) g.name], ['Launch', 'Design', 'Engineering']);
    });

    test('adding a guest saves a record and tells everyone who is watching', () async {
      final seen = <int>[];
      final sub = repo.watchContacts().listen((list) => seen.add(list.length));
      await pumpEventQueue();

      final c = await repo.addGuest(name: '  Nora Lind ', role: 'Photographer', company: 'Lind Studio', city: 'Oslo', utcOffsetMinutes: 60);
      await pumpEventQueue();
      await sub.cancel();

      expect(seen, [2, 3]);
      expect(c.name, 'Nora Lind');
      expect(c.guest, isTrue);
      expect(c.invitedBy, 'aina');
      expect(c.joined, _now);
      expect(c.id, isNot('nora'));
      expect(c.id.length, 36, reason: 'a uuid');

      final saved = (await _contactsIn(store)).firstWhere((x) => x.id == c.id);
      expect(saved.toJson(), c.toJson());
      expect(repo.addGuest(name: '   '), throwsArgumentError);
    });

    test('a guest can be changed and deleted; deleting also clears groups and the star', () async {
      final lena = (await _contactsIn(store)).firstWhere((c) => c.id == 'lena');
      await repo.saveGuest(lena.copyWith(phone: '+49 30 1111 2222', notes: 'Call after lunch.', clearUtcOffset: true));
      final changed = (await _contactsIn(store)).firstWhere((c) => c.id == 'lena');
      expect(changed.phone, '+49 30 1111 2222');
      expect(changed.notes, 'Call after lunch.');
      expect(changed.utcOffsetMinutes, isNull);
      expect(changed.name, 'Lena Hoff');
      expect(repo.saveGuest(lena.copyWith(name: ' ')), throwsArgumentError);

      await repo.setFavourite('lena', true);
      expect(await repo.watchFavourites().first, {'mei', 'lena'});

      await repo.removeGuest('lena');
      expect((await _contactsIn(store)).map((c) => c.id), ['omar']);
      expect((await _groupNamed(store, 'Brightside launch')).memberIds, isEmpty);
      expect(await repo.watchFavourites().first, {'mei'});

      // A team member is not a guest record: nothing to delete.
      await repo.removeGuest('mei');
      expect((await _groupNamed(store, 'Design')).memberIds, ['mei', 'ravi']);
    });

    test('for a team member only the extras are kept, and an empty record goes away', () async {
      await repo.saveExtras('mei', phone: ' +81 90 0000 0000 ', notes: 'Back on Monday.');
      var mei = (await _contactsIn(store)).firstWhere((c) => c.id == 'mei');
      expect(mei.guest, isFalse);
      expect(mei.name, isEmpty);
      expect(mei.phone, '+81 90 0000 0000');
      expect(mei.notes, 'Back on Monday.');

      await repo.saveExtras('mei', notes: 'Back on Tuesday.');
      mei = (await _contactsIn(store)).firstWhere((c) => c.id == 'mei');
      expect(mei.phone, isEmpty);
      expect(mei.notes, 'Back on Tuesday.');

      await repo.saveExtras('mei');
      expect((await _contactsIn(store)).any((c) => c.id == 'mei'), isFalse);
      expect(repo.saveExtras('lena', notes: 'x'), throwsArgumentError);
    });

    test('favourites are kept per person', () async {
      await repo.setFavourite('ravi', true);
      await repo.setFavourite('ravi', true);
      expect(await repo.watchFavourites().first, {'mei', 'ravi'});
      await repo.setFavourite('mei', false);
      expect(await repo.watchFavourites().first, {'ravi'});

      final records = await store.list(ContactKinds.favourites);
      expect(records.single.id, 'aina', reason: 'one record per person, named after them');
      expect(records.single.data['ids'], ['ravi']);
    });

    test('groups can be made, renamed, filled, emptied and deleted', () async {
      final g = await repo.addGroup('  Writers ', note: 'Words', memberIds: ['omar', 'omar']);
      expect(g.name, 'Writers');
      expect(g.memberIds, ['omar']);
      expect(repo.addGroup(' '), throwsArgumentError);

      var groups = await repo.watchGroups().first;
      expect(groups.last.id, g.id, reason: 'a new group goes to the end of the list');
      expect(groupNameTaken(groups, 'writers'), isTrue);
      expect(groupNameTaken(groups, 'writers', exceptId: g.id), isFalse);

      await repo.updateGroup(g.id, name: 'Copy team', note: '');
      await repo.updateGroup(g.id, name: '   ');
      var saved = await _groupNamed(store, 'Copy team');
      expect(saved.note, isEmpty);

      await repo.addMember(g.id, 'sofia');
      await repo.addMember(g.id, 'sofia');
      saved = await _groupNamed(store, 'Copy team');
      expect(saved.memberIds, ['omar', 'sofia']);

      await repo.removeMember(g.id, 'omar');
      await repo.setMember(g.id, 'mei', true);
      await repo.setMember(g.id, 'sofia', false);
      saved = await _groupNamed(store, 'Copy team');
      expect(saved.memberIds, ['mei']);

      await repo.removeGroup(g.id);
      groups = await repo.watchGroups().first;
      expect(groups.any((x) => x.id == g.id), isFalse);
      expect(groups, hasLength(10));
    });
  });

  // -------------------------------------------------------------------------
  // The screen
  // -------------------------------------------------------------------------

  testWidgets('opens on the favourite person with the people from the board', (tester) async {
    await _open(tester);

    expect(_inList('Contacts'), findsOneWidget);
    for (final name in ['Aina Rahman', 'Daniel Okafor', 'Mei Tanaka', 'Ravi Menon', 'Sofia Marin', 'Tomas Berg', 'Lena Hoff', 'Omar Farid']) {
      expect(_inList(name), findsOneWidget, reason: name);
    }
    expect(_inList('You'), findsOneWidget);
    expect(_inList('Team'), findsOneWidget);
    expect(_inList('Guests'), findsOneWidget);
    expect(_inList('6'), findsOneWidget);
    expect(_inList('2'), findsOneWidget);
    expect(_inList('Guests only see chats they are in.'), findsOneWidget);

    expect(find.text('3 of 8'), findsOneWidget);
    expect(_inPage('Mei Tanaka'), findsOneWidget);
    expect(_inPage('Designer · 11:42 in Tokyo'), findsOneWidget);
    for (final text in ['Message', 'Call', 'Video', 'Mail']) {
      expect(_inPage(text), findsOneWidget, reason: text);
    }
    expect(_inPage('mei@northstudio.example'), findsOneWidget);
    expect(_inPage('+81 3 5550 0164'), findsOneWidget);
    expect(_inPage('Design'), findsNWidgets(2), reason: 'the team line and the group token');
    expect(_inPage('Aina Rahman'), findsOneWidget, reason: 'the manager');
    expect(_inPage('January 2025'), findsOneWidget);
    expect(_inPage('MacBook Air'), findsOneWidget);
    expect(_inPage('Seen now'), findsOneWidget);
    expect(_inPage('Verified'), findsOneWidget);
    expect(_inPage('Added yesterday, not checked yet'), findsOneWidget);
    expect(_inPage('Verify'), findsOneWidget);
    expect(_inPage('Member'), findsOneWidget);
    expect(_inPage('Reads and writes in these groups'), findsOneWidget);
    expect(_inPage('Launch'), findsOneWidget);
    expect(find.byTooltip('Remove from favourites'), findsOneWidget);
    expect(find.byType(ContactsAiPanel), findsNothing, reason: 'AI is not set up, so the panel stays shut');

    await _close(tester);
  });

  testWidgets('clicking a person opens their page, and the arrows go round', (tester) async {
    await _open(tester);

    await _tap(tester, _inList('Aina Rahman'));
    expect(find.text('1 of 8'), findsOneWidget);
    expect(_inPage('Product lead · 10:42 in Kuala Lumpur'), findsOneWidget);
    expect(_inPage('No one. Aina owns this team.'), findsOneWidget);
    expect(_inPage('This ${thisComputer()}'), findsOneWidget);
    expect(_inPage('Seen 1 hour ago'), findsOneWidget);
    expect(_inPage('Owner'), findsOneWidget);
    for (final g in ['Product', 'Launch', 'Admins']) {
      expect(_inPage(g), findsWidgets, reason: g);
    }
    expect(find.byTooltip('Add to favourites'), findsOneWidget);

    await _tap(tester, find.byTooltip('Previous person'));
    expect(find.text('8 of 8'), findsOneWidget);
    expect(_inPage('Freelance writer · 06:42 in Dubai'), findsOneWidget);
    expect(_inPage('Freelance, outside the team'), findsOneWidget);
    expect(_inPage('Invited by'), findsOneWidget);
    expect(_inPage('December 2026'), findsOneWidget);
    expect(_inPage('Guest'), findsOneWidget);
    expect(_inPage('Only sees chats in these groups'), findsOneWidget);
    expect(_inPage('Launch copy'), findsOneWidget);

    await _tap(tester, find.byTooltip('Next person'));
    expect(find.text('1 of 8'), findsOneWidget);
    await _tap(tester, find.byTooltip('Next person'));
    expect(find.text('2 of 8'), findsOneWidget);
    expect(_inPage('Finance · 10:42 in Singapore'), findsOneWidget);

    await _close(tester);
  });

  testWidgets('clicking the manager opens that person', (tester) async {
    await _open(tester);
    expect(find.text('3 of 8'), findsOneWidget);
    await _tap(tester, _inPage('Aina Rahman'));
    expect(find.text('1 of 8'), findsOneWidget);
    expect(_inPage('aina@northstudio.example'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('the time on the page follows the clock', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = _big;
    addTearDown(tester.view.reset);
    var now = _now;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [clockProvider.overrideWithValue(() => now), contactsStoreProvider.overrideWithValue(_store())],
        child: MaterialApp(
          theme: wrenTheme(dark: true),
          home: const Scaffold(body: WindowGround(child: ContactsScreen())),
        ),
      ),
    );
    await _settle(tester);
    expect(_inPage('Designer · 11:42 in Tokyo'), findsOneWidget);

    now = _now.add(const Duration(minutes: 3));
    await tester.pump(const Duration(seconds: 21));
    expect(_inPage('Designer · 11:45 in Tokyo'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('search narrows the list by name, job or place', (tester) async {
    await _open(tester);
    final box = find.widgetWithText(TextField, 'Search people');

    await tester.enterText(box, 'tokyo');
    await _settle(tester);
    expect(_inList('Mei Tanaka'), findsOneWidget);
    expect(_inList('Daniel Okafor'), findsNothing);
    expect(_inList('Guests'), findsNothing);
    expect(_inList('1'), findsOneWidget);

    await tester.enterText(box, 'writer');
    await _settle(tester);
    expect(_inList('Omar Farid'), findsOneWidget);
    expect(_inList('Team'), findsNothing);
    expect(_inList('Mei Tanaka'), findsNothing);

    await tester.enterText(box, 'zzz');
    await _settle(tester);
    expect(_inList('No one matches "zzz".'), findsOneWidget);

    await _tap(tester, find.byTooltip('Clear search'));
    expect(_inList('Daniel Okafor'), findsOneWidget);
    expect(_inList('Lena Hoff'), findsOneWidget);

    await _close(tester);
  });

  testWidgets('the star marks a favourite and saves it', (tester) async {
    final store = _store();
    await _open(tester, store: store);

    await _tap(tester, _inList('Ravi Menon'));
    await _tap(tester, find.byTooltip('Add to favourites'));
    expect(find.byTooltip('Remove from favourites'), findsOneWidget);
    expect((await store.list(ContactKinds.favourites)).single.data['ids'], ['mei', 'ravi']);

    await _tap(tester, find.byTooltip('Remove from favourites'));
    expect(find.byTooltip('Add to favourites'), findsOneWidget);
    expect((await store.list(ContactKinds.favourites)).single.data['ids'], ['mei']);

    await _close(tester);
  });

  testWidgets('copying the email puts it on the clipboard and shows a tick for a moment', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await _open(tester);
    await tester.tap(find.byTooltip('Copy email'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(copied, ['mei@northstudio.example']);
    expect(find.byTooltip('Copied'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('Copy email'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('a guest can be added through the sheet', (tester) async {
    final store = _store();
    await _open(tester, store: store);

    await _tap(tester, find.byTooltip('Add'));
    expect(find.text('Invites are not connected here yet'), findsOneWidget, reason: 'the invite row says why it is off');
    await _tap(tester, find.text('Add a guest'));
    expect(_inSheet('Add a guest'), findsOneWidget);

    // Without a name the button does nothing.
    await tester.tap(_inSheet('Add guest'), warnIfMissed: false);
    await _settle(tester);
    expect(_inSheet('Add guest'), findsOneWidget);
    expect(await _contactsIn(store), hasLength(2));

    await tester.enterText(_field('Name'), 'Nora Lind');
    await tester.enterText(_field('What they do'), 'Photographer');
    await tester.enterText(_field('Works at'), 'Lind Studio');
    await tester.enterText(_field('Email'), 'nora@lind.example');
    await tester.enterText(_field('Phone'), '+47 22 55 01 10');
    await tester.enterText(_field('City'), 'Oslo');
    await tester.enterText(_field('Hours ahead of UTC'), 'one');
    await tester.pump();

    // A time that cannot be read is not saved.
    await _tap(tester, _inSheet('Add guest'));
    expect(_inSheet('Write the hours like +1, -5 or +5:30.'), findsOneWidget);
    expect(await _contactsIn(store), hasLength(2));

    await tester.enterText(_field('Hours ahead of UTC'), '+1');
    await tester.enterText(_field('Notes'), 'Shoots the launch photos.');
    await tester.pump();
    await _tap(tester, _inSheet('Add guest'));

    expect(find.byType(PopPanel), findsNothing, reason: 'the sheet closed');
    expect(_inList('Nora Lind'), findsOneWidget);
    expect(_inList('3'), findsOneWidget, reason: 'three guests now');
    expect(find.text('8 of 9'), findsOneWidget, reason: 'the new guest is open');
    expect(_inPage('Photographer · 03:42 in Oslo'), findsOneWidget);
    expect(_inPage('nora@lind.example'), findsOneWidget);
    expect(_inPage('+47 22 55 01 10'), findsOneWidget);
    expect(_inPage('Lind Studio, outside the team'), findsOneWidget);
    expect(_inPage('Aina Rahman'), findsOneWidget, reason: 'invited by me');
    expect(_inPage('December 2026'), findsOneWidget);
    expect(_inPage('No devices yet. Nora has not signed in.'), findsOneWidget);
    expect(_inPage('Not in a group yet'), findsOneWidget);
    expect(_inPage('Shoots the launch photos.'), findsOneWidget);

    final saved = (await _contactsIn(store)).firstWhere((c) => c.name == 'Nora Lind');
    expect(saved.guest, isTrue);
    expect(saved.utcOffsetMinutes, 60);
    expect(saved.invitedBy, 'aina');
    expect(saved.company, 'Lind Studio');

    await _close(tester);
  });

  testWidgets('a guest can be edited and deleted', (tester) async {
    final store = _store();
    await _open(tester, store: store);

    await _tap(tester, _inList('Lena Hoff'));
    expect(_inPage('+49 30 5550 0176'), findsOneWidget);
    await _tap(tester, find.text('Edit'));
    expect(_inSheet('Edit Lena Hoff'), findsOneWidget);

    await tester.enterText(_field('Name'), 'Lena Hoffmann');
    await tester.enterText(_field('Phone'), '+49 30 1111 2222');
    await tester.enterText(_field('Notes'), 'Signs off the launch copy.');
    await tester.pump();
    await _tap(tester, _inSheet('Save'));

    expect(find.byType(PopPanel), findsNothing);
    expect(_inList('Lena Hoffmann'), findsOneWidget);
    expect(_inPage('+49 30 1111 2222'), findsOneWidget);
    expect(_inPage('Notes'), findsOneWidget);
    expect(_inPage('Signs off the launch copy.'), findsOneWidget);
    final saved = (await _contactsIn(store)).firstWhere((c) => c.id == 'lena');
    expect(saved.name, 'Lena Hoffmann');
    expect(saved.utcOffsetMinutes, 60, reason: 'what was not touched stays');

    await _tap(tester, find.text('Edit'));
    await _tap(tester, _inSheet('Delete'));
    expect(find.text('Delete Lena Hoffmann?'), findsOneWidget);
    await _tap(tester, find.text('Delete contact'));

    expect(find.byType(PopPanel), findsNothing);
    expect(_inList('Lena Hoffmann'), findsNothing);
    expect(_inList('1'), findsOneWidget, reason: 'one guest left');
    expect(find.text('3 of 7'), findsOneWidget, reason: 'back on the favourite');
    expect((await _contactsIn(store)).map((c) => c.id), ['omar']);
    expect((await _groupNamed(store, 'Brightside launch')).memberIds, isEmpty);

    await _close(tester);
  });

  testWidgets('for a team member only the phone and notes can be changed', (tester) async {
    final store = _store();
    await _open(tester, store: store);

    await _tap(tester, find.text('Edit'));
    expect(_inSheet('Edit Mei Tanaka'), findsOneWidget);
    expect(find.widgetWithText(WLabeled, 'Name'), findsNothing);
    expect(find.widgetWithText(WLabeled, 'Email'), findsNothing);
    expect(_inSheet('Delete'), findsNothing);

    await tester.enterText(_field('Phone'), '+81 90 0000 0000');
    await tester.enterText(_field('Notes about Mei'), 'Away on Fridays.');
    await tester.pump();
    await _tap(tester, _inSheet('Save'));

    expect(_inPage('+81 90 0000 0000'), findsOneWidget);
    expect(_inPage('Away on Fridays.'), findsOneWidget);
    expect(_inPage('Mei Tanaka'), findsOneWidget);
    var record = (await _contactsIn(store)).firstWhere((c) => c.id == 'mei');
    expect(record.guest, isFalse);
    expect(record.phone, '+81 90 0000 0000');
    expect(record.notes, 'Away on Fridays.');
    expect(record.name, isEmpty, reason: 'the name is not copied from the directory');

    // Putting the server's number back and clearing the note removes the record.
    await _tap(tester, find.text('Edit'));
    await tester.enterText(_field('Phone'), '+81 3 5550 0164');
    await tester.enterText(_field('Notes about Mei'), '');
    await tester.pump();
    await _tap(tester, _inSheet('Save'));
    expect(_inPage('+81 3 5550 0164'), findsOneWidget);
    expect(_inPage('Notes'), findsNothing);
    expect((await _contactsIn(store)).any((c) => c.id == 'mei'), isFalse);

    await _close(tester);
  });

  testWidgets('people from the team directory are merged with the team records', (tester) async {
    final store = MemoryRecordStore(me: 'kofi', clock: () => _now.millisecondsSinceEpoch);
    store.seed(ContactKinds.contact, [
      const Contact(id: 'kofi', phone: '+233 30 000 0000', notes: 'Prefers calls.').toJson(),
      const Contact(id: 'g1', guest: true, name: 'Ida Moe', role: 'Auditor', company: 'Moe and Co').toJson(),
    ]);
    final directory = [
      Person(id: 'zed', name: 'Zed Park', role: 'Engineer', team: 'Platform', managerId: 'kofi', joined: DateTime(2026, 2, 2)),
      Person(id: 'kofi', name: 'Kofi Boateng', role: 'Founder', city: 'Accra', utcOffsetMinutes: 0, email: 'kofi@acme.example', phone: '+233 30 111 1111', team: 'Leads', access: Access.owner),
    ];
    await _open(
      tester,
      store: store,
      overrides: [
        teamDirectoryProvider.overrideWithValue(Stream.value(directory)),
        deviceDirectoryProvider.overrideWithValue(Stream.value(const <String, List<Device>>{})),
      ],
    );

    expect(_inList('Kofi Boateng'), findsOneWidget);
    expect(_inList('Zed Park'), findsOneWidget);
    expect(_inList('Ida Moe'), findsOneWidget);
    expect(_inList('Mei Tanaka'), findsNothing);
    expect(_inList('You'), findsOneWidget);

    expect(find.text('1 of 3'), findsOneWidget);
    expect(_inPage('Founder · 02:42 in Accra'), findsOneWidget);
    expect(_inPage('+233 30 000 0000'), findsOneWidget, reason: "the team's number, not the directory's");
    expect(_inPage('+233 30 111 1111'), findsNothing);
    expect(_inPage('Prefers calls.'), findsOneWidget);
    expect(_inPage('No one. Kofi owns this team.'), findsOneWidget);
    expect(_inPage('No devices yet. Kofi has not signed in.'), findsOneWidget);

    await _tap(tester, _inList('Ida Moe'));
    expect(_inPage('Auditor'), findsOneWidget);
    expect(_inPage('Moe and Co, outside the team'), findsOneWidget);
    expect(_inPage('Not known'), findsWidgets, reason: 'no inviter and no join date on record');

    await _close(tester);
  });

  testWidgets('groups can be made, renamed, filled, emptied and deleted', (tester) async {
    final store = _store();
    await _open(tester, store: store);

    await _tap(tester, _tab('Groups'));
    for (final name in ['Launch', 'Design', 'Product', 'Finance', 'Admins', 'Engineering', 'Marketing', 'Support', 'Brightside launch', 'Launch copy']) {
      expect(_inList(name), findsOneWidget, reason: name);
    }
    expect(_inList('Everyone on the team'), findsOneWidget);
    expect(_inList('Mei, Ravi'), findsOneWidget);
    expect(_inList('10'), findsOneWidget);
    expect(find.text('3 of 8'), findsOneWidget, reason: 'the person stays open until a group is clicked');

    // New group.
    await _tap(tester, find.byTooltip('Add'));
    await _tap(tester, find.text('New group'));
    await tester.enterText(_field('Name'), 'design');
    await tester.pump();
    expect(_inSheet('There is already a group called design.'), findsOneWidget);
    await tester.tap(_inSheet('Create'), warnIfMissed: false);
    await _settle(tester);
    expect(await _groupsIn(store), hasLength(10));

    await tester.enterText(_field('Name'), 'Writers');
    await tester.enterText(_field('What it is for'), 'Words for the launch');
    await tester.pump();
    await _tap(tester, _inSheet('Create'));
    expect(find.byType(PopPanel), findsNothing);
    expect(_inList('Writers'), findsOneWidget);
    expect(find.byType(GroupPage), findsOneWidget, reason: 'the new group is open');
    expect(find.text('11 of 11'), findsOneWidget);
    expect(_inGroupPage('Writers'), findsOneWidget);
    expect(_inGroupPage('0 people · Words for the launch'), findsOneWidget);
    expect(_inGroupPage('No one here yet.'), findsOneWidget);

    // Add two people.
    await _tap(tester, _inGroupPage('Add people').first);
    expect(_inSheet('People in Writers'), findsOneWidget);
    expect(_inSheet('Aina Rahman'), findsOneWidget, reason: 'the sheet lists everyone');
    final pick = find.descendant(of: find.byType(PopPanel), matching: find.byType(TextField));
    await tester.enterText(pick, 'omar');
    await _settle(tester);
    expect(_inSheet('Aina Rahman'), findsNothing);
    await _tap(tester, _inSheet('Omar Farid'));
    await tester.enterText(pick, 'marketing');
    await _settle(tester);
    await _tap(tester, _inSheet('Sofia Marin'));
    await _tap(tester, _inSheet('Done'));
    expect((await _groupNamed(store, 'Writers')).memberIds, ['omar', 'sofia']);
    expect(_inGroupPage('2 people · Words for the launch'), findsOneWidget);
    expect(_inGroupPage('Omar Farid'), findsOneWidget);
    expect(_inGroupPage('Sofia Marin'), findsOneWidget);

    // Take one out.
    await _tap(tester, find.byTooltip('Take Omar out of Writers'));
    expect((await _groupNamed(store, 'Writers')).memberIds, ['sofia']);
    expect(_inGroupPage('Omar Farid'), findsNothing);
    expect(_inGroupPage('1 person · Words for the launch'), findsOneWidget);

    // Rename.
    await _tap(tester, find.text('Rename'));
    await tester.enterText(_field('Name'), 'Copy team');
    await tester.enterText(_field('What it is for'), '');
    await tester.pump();
    await _tap(tester, _inSheet('Save'));
    expect(_inList('Copy team'), findsOneWidget);
    expect(_inList('Writers'), findsNothing);
    expect(_inList('Sofia'), findsNWidgets(2), reason: 'Marketing and Copy team: with no note the line lists first names');
    expect(_inGroupPage('1 person'), findsOneWidget);
    expect((await _groupNamed(store, 'Copy team')).note, isEmpty);

    // A member's row opens that person, and the group shows on their page.
    await _tap(tester, _inGroupPage('Sofia Marin'));
    expect(find.byType(PersonPage), findsOneWidget);
    expect(find.text('5 of 8'), findsOneWidget);
    expect(_inPage('Copy team'), findsOneWidget);

    // The token on the page goes back to the group.
    await _tap(tester, _inPage('Copy team'));
    expect(find.byType(GroupPage), findsOneWidget);
    expect(_inGroupPage('Copy team'), findsOneWidget);

    // Delete.
    await _tap(tester, find.byTooltip('Delete group'));
    expect(find.text('Delete Copy team?'), findsOneWidget);
    await _tap(tester, find.text('Delete group'));
    expect(find.byType(GroupPage), findsNothing);
    expect(_inList('Copy team'), findsNothing);
    expect((await _groupsIn(store)).any((g) => g.name == 'Copy team'), isFalse);
    expect(await _groupsIn(store), hasLength(10));

    await _close(tester);
  });

  testWidgets("a person's groups can be changed from their page", (tester) async {
    final store = _store();
    await _open(tester, store: store);

    expect(_inPage('Finance'), findsNothing);
    await _tap(tester, find.byTooltip('Change groups'));
    await _tap(tester, find.descendant(of: find.byType(PopPanel), matching: find.text('Finance')));
    expect(_inPage('Finance'), findsOneWidget);
    expect((await _groupNamed(store, 'Finance')).memberIds, ['daniel', 'mei']);

    await _tap(tester, find.byTooltip('Change groups'));
    await _tap(tester, find.descendant(of: find.byType(PopPanel), matching: find.text('Launch')));
    expect(_inPage('Launch'), findsNothing);
    expect((await _groupNamed(store, 'Launch')).memberIds, isNot(contains('mei')));

    await _close(tester);
  });

  testWidgets('searching in Groups finds a group by its name or its people', (tester) async {
    await _open(tester);
    await _tap(tester, _tab('Groups'));
    final box = find.widgetWithText(TextField, 'Search groups');

    await tester.enterText(box, 'ravi');
    await _settle(tester);
    expect(_inList('Engineering'), findsOneWidget);
    expect(_inList('Design'), findsOneWidget);
    expect(_inList('Launch'), findsOneWidget);
    expect(_inList('Finance'), findsNothing);

    await tester.enterText(box, 'bright');
    await _settle(tester);
    expect(_inList('Brightside launch'), findsOneWidget);
    expect(_inList('Design'), findsNothing);

    await tester.enterText(box, 'zzz');
    await _settle(tester);
    expect(_inList('No group matches "zzz".'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('buttons for parts that are not connected are off and say why', (tester) async {
    await _open(tester);

    for (final hint in [
      'Chats are not connected here yet',
      'Calls are not connected here yet',
      'Video calls are not connected here yet',
      'Email is not connected here yet',
      'Checking devices is not connected here yet',
    ]) {
      expect(find.byTooltip(hint), findsWidgets, reason: hint);
    }

    // Clicking them does nothing: no "Checking keys", still not verified.
    await tester.tap(_inPage('Verify'), warnIfMissed: false);
    await tester.tap(_inPage('Message'), warnIfMissed: false);
    await _settle(tester);
    expect(find.text('Checking keys…'), findsNothing);
    expect(_inPage('Verified'), findsOneWidget);
    expect(_inPage('Verify'), findsOneWidget);

    // Ask AI opens the panel, which says AI is not set up and has no answer.
    await _tap(tester, find.text('Ask AI'));
    expect(find.byType(ContactsAiPanel), findsOneWidget);
    expect(find.text('AI is not set up yet'), findsOneWidget);
    expect(find.text('Three people. Best match first.'), findsNothing);
    expect(find.text('Set up AI'), findsNothing);
    expect(find.byTooltip('AI is not set up yet'), findsOneWidget);

    await _tap(tester, find.byTooltip('Close Ask AI'));
    expect(find.byType(ContactsAiPanel), findsNothing);
    await _close(tester);
  });

  testWidgets('once connected, the buttons call the other parts of the app', (tester) async {
    final calls = <String>[];
    var devices = sampleDevices(_now);
    final changes = StreamController<Map<String, List<Device>>>.broadcast();
    addTearDown(changes.close);

    await _open(
      tester,
      overrides: [
        contactsMessageProvider.overrideWithValue((p) => calls.add('message ${p.id}')),
        contactsCallProvider.overrideWithValue((p) => calls.add('call ${p.id}')),
        contactsVideoProvider.overrideWithValue((p) => calls.add('video ${p.id}')),
        contactsMailProvider.overrideWithValue((p) => calls.add('mail ${p.id}')),
        contactsInviteProvider.overrideWithValue(() => calls.add('invite')),
        contactsMessageManyProvider.overrideWithValue((people, group) => calls.add('many ${group?.name} ${people.map((p) => p.id).join(',')}')),
        deviceDirectoryProvider.overrideWithValue(
          Stream.multi((c) {
            c.add(devices);
            final sub = changes.stream.listen(c.add);
            c.onCancel = sub.cancel;
          }),
        ),
        contactsVerifyDeviceProvider.overrideWithValue((person, device) async {
          calls.add('verify ${person.id} ${device.id}');
          await Future<void>.delayed(const Duration(seconds: 2));
          devices = {
            ...devices,
            person.id: [
              for (final d in devices[person.id]!) d.id == device.id ? d.copyWith(verified: true, checkedAt: _now) : d,
            ],
          };
          changes.add(devices);
        }),
      ],
    );

    await _tap(tester, _inPage('Message'));
    await _tap(tester, _inPage('Call'));
    await _tap(tester, _inPage('Video'));
    await _tap(tester, _inPage('Mail'));
    await _tap(tester, _inPage('mei@northstudio.example'));
    expect(calls, ['message mei', 'call mei', 'video mei', 'mail mei', 'mail mei']);
    calls.clear();

    // Verify: the row waits for the check, then shows what the device list says.
    await tester.tap(_inPage('Verify'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, ['verify mei mei-phone']);
    expect(find.text('Checking keys…'), findsOneWidget);
    expect(_inPage('Verified'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await _settle(tester);
    expect(find.text('Checking keys…'), findsNothing);
    expect(_inPage('Verified'), findsNWidgets(2));
    expect(_inPage('Checked just now'), findsOneWidget);
    expect(_inPage('Verify'), findsNothing);
    calls.clear();

    await _tap(tester, find.byTooltip('Add'));
    await _tap(tester, find.text('Invite a teammate'));
    expect(calls, ['invite']);
    calls.clear();

    await _tap(tester, _tab('Groups'));
    await _tap(tester, _inList('Design'));
    await _tap(tester, _inGroupPage('Message'));
    expect(calls, ['many Design mei,ravi']);

    await _close(tester);
  });

  testWidgets('a check that fails says so and can be tried again', (tester) async {
    var tries = 0;
    await _open(
      tester,
      overrides: [
        contactsVerifyDeviceProvider.overrideWithValue((person, device) async {
          tries++;
          throw StateError('keys do not match');
        }),
      ],
    );
    await _tap(tester, _inPage('Verify'));
    expect(tries, 1);
    expect(_inPage('Could not check. Try again.'), findsOneWidget);
    expect(_inPage('Verify'), findsOneWidget);
    expect(_inPage('Verified'), findsOneWidget, reason: 'only the laptop, as before');
    await _close(tester);
  });

  testWidgets('Ask AI shows what the AI part sends, and nothing of its own', (tester) async {
    final asked = <String>[];
    final calls = <String>[];
    final ai = ContactsAi(
      model: 'Test model',
      looking: const [AiSource('launch', isChat: true), AiSource('Pricing page')],
      question: 'Who knows about pricing?',
      intro: 'Two people.',
      matches: [
        AiMatch(personId: 'daniel', why: 'Checked the numbers.', source: 'launch, 10:33', onOpenSource: () => calls.add('source')),
        const AiMatch(personId: 'ravi', why: 'Left two comments.', source: 'Pricing page'),
        const AiMatch(personId: 'someone-gone', why: 'Not on the team any more.'),
      ],
      closing: 'Ask Daniel first.',
      onAsk: asked.add,
      onReadAloud: () => calls.add('read'),
    );

    await _open(
      tester,
      overrides: [
        contactsAiProvider.overrideWithValue(ai),
        contactsMessageManyProvider.overrideWithValue((people, group) => calls.add('many ${people.map((p) => p.id).join(',')}')),
      ],
    );

    final panel = find.byType(ContactsAiPanel);
    Finder inPanel(String text) => find.descendant(of: panel, matching: find.text(text));
    expect(panel, findsOneWidget, reason: 'a wide window with AI set up opens the panel');
    expect(inPanel('AI is not set up yet'), findsNothing);
    expect(inPanel('Test model'), findsOneWidget);
    expect(inPanel('launch'), findsOneWidget);
    expect(inPanel('Pricing page'), findsNWidgets(2), reason: 'the token and one source');
    expect(inPanel('Who knows about pricing?'), findsOneWidget);
    expect(inPanel('Two people.'), findsOneWidget);
    expect(inPanel('Daniel Okafor'), findsOneWidget);
    expect(inPanel('Ravi Menon'), findsOneWidget);
    expect(inPanel('Not on the team any more.'), findsNothing, reason: 'a person we do not know is left out');
    expect(inPanel('Mei Tanaka'), findsNothing);
    expect(find.byTooltip('Other models are not connected here yet'), findsOneWidget);

    // A match opens that person.
    await _tap(tester, inPanel('Ravi Menon'));
    expect(find.text('4 of 8'), findsOneWidget);
    expect(_inPage('ravi@northstudio.example'), findsOneWidget);

    await _tap(tester, inPanel('launch, 10:33'));
    await _tap(tester, inPanel('Message both'));
    await _tap(tester, inPanel('Read aloud'));
    expect(calls, ['source', 'many daniel,ravi', 'read']);

    await tester.enterText(find.widgetWithText(TextField, 'Ask about your team'), 'Who is free today?');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(asked, ['Who is free today?']);

    await _tap(tester, find.byTooltip('Close Ask AI'));
    expect(panel, findsNothing);
    await _close(tester);
  });

  // The test font is much wider than the real one, so this is a hard check
  // that nothing is pushed out of its row.
  for (final size in [_big, _small]) {
    testWidgets('nothing overflows at ${size.width.toInt()} by ${size.height.toInt()}', (tester) async {
      final ai = ContactsAi(
        model: 'A model with a rather long name',
        looking: const [AiSource('launch', isChat: true), AiSource('Pricing page for the big launch in spring')],
        question: 'Who knows about pricing?',
        intro: 'Three people. Best match first.',
        matches: const [
          AiMatch(personId: 'mei', why: 'Wrote the pricing page draft.', source: 'Pricing page'),
          AiMatch(personId: 'daniel', why: 'Checked the numbers against the sheet.', source: 'launch, 10:33'),
          AiMatch(personId: 'ravi', why: 'Left two comments on the doc.', source: 'Pricing page, comments'),
        ],
        closing: 'Mei is online now, so ask Mei first.',
        typing: true,
        voice: true,
        onAsk: (_) {},
        onPickModel: () {},
        onReadAloud: () {},
      );
      final store = _store();
      final repo = ContactsRepository(store, now: () => _now);
      await repo.addGuest(
        name: 'Maximiliana Konstantinopoulou-Featherstonehaugh',
        role: 'Senior partner for cross-border regulatory questions',
        company: 'Konstantinopoulou, Featherstonehaugh and Partners',
        email: 'maximiliana.konstantinopoulou@a-very-long-company-name.example',
        phone: '+30 21 0555 0123 ext. 4471',
        city: 'Thessaloniki',
        utcOffsetMinutes: 120,
        notes: 'Likes long emails. ' * 12,
      );
      final long = await repo.addGroup('People who look after the long tail of customer questions', note: 'A long line about what this group is for, and then some more');
      await repo.addMember(long.id, 'mei');

      await _open(tester, size: size, store: store, overrides: [contactsAiProvider.overrideWithValue(ai)]);
      expect(tester.takeException(), isNull);
      final wide = size.width >= 1440;
      expect(find.byType(ContactsAiPanel), wide ? findsOneWidget : findsNothing);

      // Every person, with the panel shut and open.
      for (var i = 0; i < 9; i++) {
        await _tap(tester, find.byTooltip('Next person'));
      }
      await _tap(tester, find.byTooltip(wide ? 'Close Ask AI' : 'Next person'));
      for (var i = 0; i < 9; i++) {
        await _tap(tester, find.byTooltip('Next person'));
      }
      await _tap(tester, _inList('Maximiliana Konstantinopoulou-Featherstonehaugh'));
      await _tap(tester, find.byTooltip('Change groups'));
      await _tap(tester, find.descendant(of: find.byType(PopPanel), matching: find.text('People who look after the long tail of customer questions')));

      // Sheets.
      await _tap(tester, find.text('Edit'));
      await _tap(tester, _inSheet('Cancel'));
      await _tap(tester, find.byTooltip('Add'));
      await _tap(tester, find.text('Add a guest'));
      await _tap(tester, _inSheet('Cancel'));
      await _tap(tester, _inList('Mei Tanaka'));
      await _tap(tester, find.text('Edit'));
      await _tap(tester, _inSheet('Cancel'));

      // Groups.
      await _tap(tester, _tab('Groups'));
      await _tap(tester, _inList('Launch'));
      for (var i = 0; i < 11; i++) {
        await _tap(tester, find.byTooltip('Next group'));
      }
      await _tap(tester, _inGroupPage('Add people').first);
      await _tap(tester, _inSheet('Done'));
      await _tap(tester, find.text('Rename'));
      await _tap(tester, _inSheet('Cancel'));
      await _tap(tester, find.byTooltip('Delete group'));
      await _tap(tester, find.text('Cancel'));
      await _tap(tester, find.byTooltip('Add'));
      await _tap(tester, find.text('New group'));
      await _tap(tester, _inSheet('Cancel'));

      // The AI panel again, over a group and over a person.
      await _tap(tester, find.text('Ask AI').first);
      expect(find.byType(ContactsAiPanel), findsOneWidget);
      await _tap(tester, _tab('People'));
      await _tap(tester, _inList('Tomas Berg'));
      expect(tester.takeException(), isNull);

      await _close(tester);
    });
  }
}
