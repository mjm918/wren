// The encrypted team-data store, with a room that lives in memory.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/backend/matrix_records.dart';

/// What the server would hold: a list of events. Each person only gets the
/// events sent while they were in the room (like keys in a real room).
class FakeServer {
  final events = <(RecordEvent, Set<String> readers)>[];
  final rooms = <String, FakeRoom>{};
  final members = <String>{};
  var _n = 0;
  bool offline = false;

  FakeRoom join(String who) {
    members.add(who);
    final room = rooms[who] = FakeRoom(this, who);
    for (final r in rooms.values) {
      r.memberCount.add(members.length);
    }
    return room;
  }

  String send(String who, String json) {
    if (offline) throw Exception('offline');
    final e = RecordEvent(eventId: '\$e${_n++}', senderId: who, contentJson: json);
    events.add((e, Set.of(members)));
    for (final r in rooms.values) {
      r.live.add(e);
    }
    return e.eventId;
  }
}

class FakeRoom implements RecordRoom {
  FakeRoom(this.server, this.who);
  final FakeServer server;
  final String who;
  final live = StreamController<RecordEvent>.broadcast();
  final memberCount = StreamController<int>.broadcast();

  @override
  Future<String> send(String contentJson) async => server.send(who, contentJson);
  @override
  Future<List<RecordEvent>> load() async => [
        for (final (e, readers) in server.events)
          if (readers.contains(who)) e,
      ];
  @override
  Stream<RecordEvent> watch() => live.stream;
  @override
  Stream<int> watchMembers() async* {
    yield server.members.length;
    yield* memberCount.stream;
  }

  @override
  Future<void> redact(String eventId) async {
    if (server.offline) throw Exception('offline');
    final i = server.events.indexWhere((x) => x.$1.eventId == eventId);
    if (i < 0) return;
    if (server.events[i].$1.senderId != who) throw Exception('only your own');
    server.events.removeAt(i);
  }
}

Future<void> tick() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late FakeServer server;
  var now = 1000;
  MatrixRecordStore store(String who, {Future<void> Function(String, String)? onErase}) => MatrixRecordStore(
        me: who,
        openRoom: () async => server.join(who),
        clock: () => now,
        resendDelay: const Duration(milliseconds: 30),
        eraseDelay: const Duration(milliseconds: 10),
        onErase: onErase,
      );

  setUp(() {
    server = FakeServer();
    now = 1000;
  });

  test('what one person saves, the other sees; deleting works for both', () async {
    final a = store('@aina:x'), b = store('@mei:x');
    await a.ready();
    await b.ready();
    final seen = <List<String>>[];
    final sub = b.watch('task').listen((r) => seen.add([for (final x in r) '${x.id}:${x.data['title']}']));

    await a.put('task', 't1', {'title': 'Check the price'});
    now = 1100;
    await a.put('task', 't2', {'title': 'Ship'});
    await tick();
    expect(seen.last, unorderedEquals(['t1:Check the price', 't2:Ship']));
    expect((await b.list('task')).firstWhere((r) => r.id == 't1').updatedBy, '@aina:x');
    expect(await b.list('event'), isEmpty, reason: 'kinds do not mix');

    now = 1200;
    await b.remove('task', 't1');
    await tick();
    expect([for (final r in await a.list('task')) r.id], ['t2']);
    await sub.cancel();
  });

  test('the newest change wins, whatever order it arrives in', () async {
    final a = store('@aina:x');
    await a.ready();
    final room = server.rooms['@aina:x']!;
    String ev(String title, int ts) => jsonEncode({'k': 'task', 'id': 't', 'd': {'title': title}, 'ts': ts});
    room.live.add(RecordEvent(eventId: 'n', senderId: '@mei:x', contentJson: ev('new', 2000)));
    room.live.add(RecordEvent(eventId: 'o', senderId: '@ravi:x', contentJson: ev('old', 1500)));
    room.live.add(RecordEvent(eventId: 'n', senderId: '@mei:x', contentJson: ev('same event twice', 9000)));
    await tick();
    expect((await a.list('task')).single.data['title'], 'new');

    // The same time from two people: both devices pick the same winner.
    room.live.add(RecordEvent(eventId: 'p', senderId: '@zoe:x', contentJson: ev('zoe', 2000)));
    room.live.add(RecordEvent(eventId: 'q', senderId: '@abe:x', contentJson: ev('abe', 2000)));
    await tick();
    expect((await a.list('task')).single.data['title'], 'zoe');

    // Broken events are skipped.
    room.live.add(const RecordEvent(eventId: 'bad1', senderId: '@mei:x', contentJson: 'not json'));
    room.live.add(RecordEvent(eventId: 'bad2', senderId: '@mei:x', contentJson: jsonEncode({'k': 'task', 'id': 5})));
    await tick();
    expect(await a.list('task'), hasLength(1));
  });

  test('my own change is never older than what I see, even with a slow clock', () async {
    final a = store('@aina:x');
    await a.ready();
    server.rooms['@aina:x']!.live.add(RecordEvent(eventId: 'f', senderId: '@mei:x', contentJson: jsonEncode({'k': 'task', 'id': 't', 'd': {'title': 'from the future'}, 'ts': 5000})));
    await tick();
    await a.put('task', 't', {'title': 'mine'});
    final r = (await a.list('task')).single;
    expect(r.data['title'], 'mine');
    expect(r.updatedAt, 5001);
  });

  test('a change that cannot be sent is taken back', () async {
    final a = store('@aina:x');
    await a.put('task', 't', {'title': 'saved'});
    server.offline = true;
    await expectLater(a.put('task', 't', {'title': 'not saved'}), throwsException);
    expect((await a.list('task')).single.data['title'], 'saved');
    await expectLater(a.put('task', 'u', {'title': 'new, not saved'}), throwsException);
    expect(await a.list('task'), hasLength(1));
  });

  test('someone who joins later gets the records sent again', () async {
    final a = store('@aina:x');
    await a.put('task', 't1', {'title': 'Old task'});
    await a.put('task', 't2', {'title': 'Deleted task'});
    await a.remove('task', 't2');
    final before = server.events.length;

    final b = store('@mei:x');
    await b.ready();
    expect(await b.list('task'), isEmpty, reason: 'Mei has no keys for what came before her');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect([for (final r in await b.list('task')) '${r.id}:${r.data['title']}'], ['t1:Old task']);
    final texts = [for (final (e, _) in server.events) e.contentJson];
    expect(texts.where((c) => c.contains('Old task')), hasLength(2), reason: 'only live records I wrote are sent again');
    expect(texts.where((c) => c.contains('Deleted task')), isEmpty, reason: 'the deleted one was erased');
    expect(before, greaterThan(0));
    expect((await a.list('task')).single.updatedAt, (await b.list('task')).single.updatedAt, reason: 'sending again changes nothing');
  });

  test('a newcomer gets passed-on kinds from anyone, once, when the writer is away', () async {
    MatrixRecordStore passing(String who) => MatrixRecordStore(
          me: who,
          openRoom: () async => server.join(who),
          clock: () => now,
          resendDelay: const Duration(milliseconds: 30),
          eraseDelay: const Duration(milliseconds: 10),
          passOn: const {'ai'},
        );
    final a = passing('@a:x'), b = passing('@b:x'), c = passing('@c:x');
    await a.ready();
    await b.ready();
    await c.ready();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await a.put('ai', 'service', {'model': 'big'});
    await a.put('task', 't1', {'title': 'Only its writer sends this again'});
    await tick();
    await a.dispose();

    final d = passing('@d:x');
    await d.ready();
    expect(await d.list('ai'), isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect((await d.list('ai')).single.data['model'], 'big');
    expect(await d.list('task'), isEmpty);

    // Deleting it erases every copy, also the ones others passed on.
    now += 10;
    await b.remove('ai', 'service');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await d.list('ai'), isEmpty);
    final left = [for (final (e, _) in server.events) if (e.contentJson.contains('"big"')) e.senderId];
    expect(left.where((who) => who != '@a:x'), isEmpty, reason: 'only the app that is closed has not erased its copy yet');
  });

  test('deleted means deleted: each person deletes what they wrote to it', () async {
    final a = store('@a:x'), b = store('@b:x');
    await a.put('task', 't1', {'title': 'Secret plan'});
    now += 10;
    await tick();
    await b.put('task', 't1', {'title': 'Secret plan, edited by B'});
    now += 10;
    await a.put('task', 't2', {'title': 'Keep me'});
    await tick();
    final erasedByB = <String>[];
    // B's app runs; A deletes the task.
    final b2 = store('@b:x', onErase: (k, id) async => erasedByB.add('$k/$id'));
    await b2.list('task');
    now += 10;
    await a.remove('task', 't1');
    for (var i = 0; i < 20 && server.events.any((e) => e.$1.contentJson.contains('Secret')); i++) {
      await tick();
    }
    final left = [for (final (e, _) in server.events) e.contentJson];
    expect(left.where((c) => c.contains('Secret')), isEmpty, reason: 'A deleted its copy and B its own');
    expect(left.where((c) => c.contains('Keep me')), isNotEmpty, reason: 'live records stay');
    expect((await b2.list('task')).map((r) => r.id), ['t2']);
    expect(erasedByB, ['task/t1']);
    await b.dispose();
    await b2.dispose();
  });

  test('a record made again right after a delete is not erased', () async {
    final a = store('@a:x');
    await a.put('task', 't1', {'title': 'First'});
    now += 10;
    await a.remove('task', 't1');
    now += 10;
    await a.put('task', 't1', {'title': 'Back again'});
    await tick();
    await tick();
    final left = [for (final (e, _) in server.events) e.contentJson];
    expect(left.where((c) => c.contains('Back again')), hasLength(1));
    expect((await a.list('task')).single.data['title'], 'Back again');
  });

  test('offline: the old copies are deleted once back online', () async {
    final a = store('@a:x');
    await a.put('task', 't1', {'title': 'Private'});
    now += 10;
    await a.remove('task', 't1');
    server.offline = true;
    await tick();
    await tick();
    expect(server.events.where((e) => e.$1.contentJson.contains('Private')), isNotEmpty);
    server.offline = false;
    now += 10;
    await a.put('task', 't9', {'title': 'Anything'});
    await tick();
    await tick();
    expect(server.events.where((e) => e.$1.contentJson.contains('Private')), isEmpty);
  });
}
