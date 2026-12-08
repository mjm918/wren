// Who can see what: every list, calendar and doc in a room of its own.

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/backend/matrix_records.dart';
import 'package:wren/backend/spaces.dart';
import 'package:wren/features/calendar/models.dart';
import 'package:wren/features/contacts/contact_models.dart';
import 'package:wren/features/docs/docs_repository.dart';
import 'package:wren/features/tasks/models.dart';

import 'fake_spaces.dart';

Future<void> tick([int ms = 30]) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late Server server;
  late ServerRoom team;
  final hubs = <SpacesHub>[];
  final rooms = <String, PersonRooms>{};
  final erased = <String>[];

  SpacesHub hub(String who) {
    final r = rooms[who] = PersonRooms(server, who, team.id);
    final h = SpacesHub(
      me: who,
      rooms: r,
      roomFor: r.room,
      loadWait: const Duration(milliseconds: 300),
      resendDelay: const Duration(milliseconds: 20),
      eraseDelay: const Duration(milliseconds: 10),
      eraseExtra: (room, kind, id) async => erased.add('$who $kind/$id'),
    );
    hubs.add(h);
    return h;
  }

  SpaceSharing sharing(SpacesHub h) => fakeSharing(server, h);

  Future<List<String>> titles(SpacesHub h, String kind, [String field = 'title']) async =>
      [for (final r in await h.list(kind)) '${r.data[field]}']..sort();

  setUp(() {
    erased.clear();
    server = Server();
    team = server.make(SpaceKind.team, '@aina:x')..add('@mei:x')..add('@ravi:x');
  });

  tearDown(() async {
    for (final h in hubs) {
      await h.dispose();
    }
    hubs.clear();
  });

  test('a new list is private: only its maker can read it, even with the same server', () async {
    final aina = hub('@aina:x'), mei = hub('@mei:x');
    await aina.put(TaskKinds.list, 'l1', {'id': 'l1', 'name': 'Launch'});
    await aina.put(TaskKinds.task, 't1', {'id': 't1', 'list': 'l1', 'title': 'Check the price'});
    await tick();

    final room = aina.roomOf(TaskKinds.list, 'l1')!;
    expect(room, isNot(team.id));
    expect(aina.roomOf(TaskKinds.task, 't1'), room, reason: 'a task goes where its list is');
    expect(server.rooms[room]!.members, {'@aina:x'});
    expect(await titles(aina, TaskKinds.task), ['Check the price']);
    expect(await titles(mei, TaskKinds.task), isEmpty, reason: 'Mei is not in the room, so she has no keys');
    expect(team.events, isEmpty, reason: 'nothing was written to the team room');
  });

  test('sharing a list with one person: she sees everything in it, the third person sees nothing', () async {
    final aina = hub('@aina:x'), mei = hub('@mei:x'), ravi = hub('@ravi:x');
    await aina.put(TaskKinds.list, 'l1', {'id': 'l1', 'name': 'Launch'});
    await aina.put(TaskKinds.task, 't1', {'id': 't1', 'list': 'l1', 'title': 'Before sharing'});
    await sharing(aina).add(TaskKinds.list, 'l1', ['@mei:x']);
    await aina.put(TaskKinds.task, 't2', {'id': 't2', 'list': 'l1', 'title': 'After sharing'});
    await tick(80);

    // What was written before Mei came in reaches her too: Aina's device
    // sends its records again when someone joins (and in the real app the
    // room's history keys are handed over with the invite).
    expect(await titles(mei, TaskKinds.task), ['After sharing', 'Before sharing']);
    expect(await titles(mei, TaskKinds.list, 'name'), ['Launch']);
    expect(await titles(ravi, TaskKinds.task), isEmpty);

    // Mei adds a task; it goes into the shared room, Aina sees it.
    await mei.put(TaskKinds.task, 't3', {'id': 't3', 'list': 'l1', 'title': 'From Mei'});
    await tick(80);
    expect(await titles(aina, TaskKinds.task), containsAll(['Before sharing', 'After sharing', 'From Mei']));

    final who = await sharing(aina).audience(TaskKinds.list, 'l1');
    expect(who.everyone, isFalse);
    expect(who.people.toSet(), {'@aina:x', '@mei:x'});
  });

  test('after un-sharing, the person gets nothing new', () async {
    final aina = hub('@aina:x'), mei = hub('@mei:x');
    await aina.put(DocKinds.doc, 'd1', {'id': 'd1', 'title': 'Plan'});
    await sharing(aina).add(DocKinds.doc, 'd1', ['@mei:x']);
    await aina.put(DocKinds.body, 'd1', {'id': 'd1', 'title': 'v1'});
    await tick(80);
    expect(await titles(mei, DocKinds.body), ['v1']);

    await sharing(aina).removePerson(DocKinds.doc, 'd1', '@mei:x');
    await aina.put(DocKinds.body, 'd1', {'id': 'd1', 'title': 'v2 secret'});
    await tick(80);
    expect(await titles(mei, DocKinds.body), isNot(contains('v2 secret')));
    expect(await titles(aina, DocKinds.body), ['v2 secret']);
  });

  test('a doc\'s text and comments go with the doc; my folders and pins stay mine', () async {
    final aina = hub('@aina:x');
    await aina.put(DocKinds.doc, 'd1', {'id': 'd1', 'title': 'Plan'});
    await aina.put(DocKinds.body, 'd1', {'id': 'd1'});
    await aina.put(DocKinds.comment, 'c1', {'id': 'c1', 'docId': 'd1', 'text': 'ok'});
    await aina.put(DocKinds.folder, 'f1', {'id': 'f1', 'name': 'Work'});
    await aina.put(docPrefKind, 'd1', {'id': 'd1', 'folderId': 'f1', 'pinned': true});
    final docRoom = aina.roomOf(DocKinds.doc, 'd1');
    expect(aina.roomOf(DocKinds.body, 'd1'), docRoom);
    expect(aina.roomOf(DocKinds.comment, 'c1'), docRoom);
    final mine = aina.roomOf(DocKinds.folder, 'f1')!;
    expect(mine, isNot(docRoom));
    expect(aina.roomOf(docPrefKind, 'd1'), mine);
    expect(aina.spaces[mine], SpaceKind.mine);
    expect(server.rooms[mine]!.members, {'@aina:x'});
  });

  test('the team calendar and the address book stay with the team; a private contact does not', () async {
    final aina = hub('@aina:x'), mei = hub('@mei:x');
    await aina.put(CalKinds.calendar, teamCalendarKey, {'id': teamCalendarKey, 'name': 'Team'});
    await aina.put(CalKinds.event, 'e1', {'id': 'e1', 'calendar': teamCalendarKey, 'title': 'Standup'});
    await aina.put(CalKinds.calendar, 'c-me', {'id': 'c-me', 'name': 'Doctor'});
    await aina.put(CalKinds.event, 'e2', {'id': 'e2', 'calendar': 'c-me', 'title': 'Dentist'});
    await aina.put(CalKinds.brief, 'e2', {'eventId': 'e2', 'title': 'brief'});
    await aina.put(ContactKinds.contact, 'p1', {'id': 'p1', 'name': 'Supplier'});
    await aina.put(ContactKinds.contact, 'p2', {'id': 'p2', 'name': 'My mum', 'private': true});
    await tick(80);
    expect(aina.roomOf(CalKinds.event, 'e1'), team.id);
    expect(aina.roomOf(CalKinds.brief, 'e2'), aina.roomOf(CalKinds.event, 'e2'), reason: 'a brief goes with its event');
    expect(await titles(mei, CalKinds.event), ['Standup']);
    expect(await titles(mei, ContactKinds.contact, 'name'), ['Supplier']);
  });

  test('show to the whole team, then back to only the people added', () async {
    final aina = hub('@aina:x'), mei = hub('@mei:x');
    final share = sharing(aina);
    await aina.put(TaskKinds.list, 'l1', {'id': 'l1', 'name': 'Launch'});
    await aina.put(TaskKinds.task, 't1', {'id': 't1', 'list': 'l1', 'title': 'One'});
    await aina.put(TaskKinds.idea, 'i1', {'id': 'i1', 'list': 'l1', 'title': 'Idea'});
    final first = aina.roomOf(TaskKinds.list, 'l1')!;

    await share.setEveryone(TaskKinds.list, 'l1', true);
    await tick(80);
    expect(aina.roomOf(TaskKinds.list, 'l1'), team.id);
    expect(aina.roomOf(TaskKinds.task, 't1'), team.id);
    expect(aina.roomOf(TaskKinds.idea, 'i1'), team.id);
    expect(rooms['@aina:x']!.left, contains(first), reason: 'the empty old room is left');
    expect(await titles(mei, TaskKinds.task), ['One']);
    expect((await share.audience(TaskKinds.list, 'l1')).everyone, isTrue);

    await share.setEveryone(TaskKinds.list, 'l1', false);
    await aina.put(TaskKinds.task, 't2', {'id': 't2', 'list': 'l1', 'title': 'Two, private'});
    await tick(80);
    final back = aina.roomOf(TaskKinds.list, 'l1')!;
    expect(back, isNot(team.id));
    expect(server.rooms[back]!.members, {'@aina:x'});
    expect(await titles(aina, TaskKinds.task), ['One', 'Two, private']);
    expect(await titles(mei, TaskKinds.task), isEmpty, reason: 'the team room no longer holds them');
  });

  test('back to only the people added: the old copies leave the team room, edits by others too', () async {
    final aina = hub('@aina:x'), mei = hub('@mei:x');
    final share = sharing(aina);
    await aina.put(TaskKinds.list, 'l1', {'id': 'l1', 'name': 'Launch'});
    await aina.put(TaskKinds.task, 't1', {'id': 't1', 'list': 'l1', 'title': 'Price is 40'});
    await share.setEveryone(TaskKinds.list, 'l1', true);
    await tick(80);
    // Mei changes the task in the team room.
    await mei.put(TaskKinds.task, 't1', {'id': 't1', 'list': 'l1', 'title': 'Price is 45, says Mei'});
    await tick(80);
    expect(await titles(aina, TaskKinds.task), ['Price is 45, says Mei']);

    await share.setEveryone(TaskKinds.list, 'l1', false);
    await tick(200);
    final inTeam = team.contents.join('\n');
    expect(inTeam, isNot(contains('Price is')), reason: 'Aina deleted her copies, Mei\'s app deleted Mei\'s');
    expect(inTeam, isNot(contains('Launch')));
    expect(await titles(aina, TaskKinds.task), ['Price is 45, says Mei'], reason: 'Aina still has it, in its own room');
    expect(await titles(mei, TaskKinds.task), isEmpty);
    expect(erased, containsAll(['@aina:x task/t1', '@mei:x task/t1', '@aina:x ${TaskKinds.list}/l1']));
  });

  test('old personal records in the team room move to my own room, once', () async {
    final old = MatrixRecordStore(me: '@aina:x', openRoom: () async => PersonRooms(server, '@aina:x', team.id).room(team.id));
    await old.put(ContactKinds.favourites, '@aina:x', {'ids': ['@mei:x']});
    await old.put(CalKinds.view, '@aina:x', {'id': '@aina:x', 'hidden': <String>[]});
    await old.put(TaskKinds.list, 'old', {'id': 'old', 'name': 'Old list'});
    await old.dispose();

    final aina = hub('@aina:x'), mei = hub('@mei:x');
    expect(await aina.tidy(), 2);
    expect(await aina.tidy(), 0, reason: 'nothing left to move');
    await tick(80);
    expect(aina.spaces[aina.roomOf(ContactKinds.favourites, '@aina:x')], SpaceKind.mine);
    expect(await mei.list(ContactKinds.favourites), isEmpty);
    expect(await titles(mei, TaskKinds.list, 'name'), ['Old list'], reason: 'an old list stays shared with the team until moved');
  });

  test('putting the same new doc twice quickly makes one room', () async {
    final aina = hub('@aina:x');
    await Future.wait([
      aina.put(DocKinds.doc, 'd1', {'id': 'd1', 'title': 'a'}),
      aina.put(DocKinds.doc, 'd1', {'id': 'd1', 'title': 'b'}),
    ]);
    final docRooms = server.rooms.values.where((r) => r.kind == SpaceKind.doc).toList();
    expect(docRooms, hasLength(1));
  });

  test('cannot share private things, cannot take myself out', () async {
    final aina = hub('@aina:x');
    await aina.put(DocKinds.folder, 'f1', {'id': 'f1', 'name': 'Work'});
    await aina.put(DocKinds.doc, 'd1', {'id': 'd1', 'title': 'Plan'});
    await expectLater(sharing(aina).add(DocKinds.folder, 'f1', ['@mei:x']), throwsA(isA<SharingProblem>()));
    await expectLater(sharing(aina).removePerson(DocKinds.doc, 'd1', '@aina:x'), throwsA(isA<SharingProblem>()));
  });

  test('deleting a list leaves its empty room', () async {
    final aina = hub('@aina:x');
    await aina.put(TaskKinds.list, 'l1', {'id': 'l1', 'name': 'Launch'});
    final room = aina.roomOf(TaskKinds.list, 'l1')!;
    await aina.remove(TaskKinds.list, 'l1');
    await tick();
    expect(rooms['@aina:x']!.left, [room]);
    expect(await aina.list(TaskKinds.list), isEmpty);
  });

  test('homeOf: anything unknown stays private', () {
    expect(homeOf('something_new', 'x', const {}), isA<MineHome>());
    expect(homeOf(TaskKinds.task, 't', const {}), isA<MineHome>(), reason: 'a task without a list');
    expect(homeOf('meeting', 'm', const {}), isA<TeamHome>());
    expect(SpaceKind.ofType('app.wren.doc', 'app.wren'), SpaceKind.doc);
    expect(SpaceKind.ofType('other.doc', 'app.wren'), isNull);
  });
}
