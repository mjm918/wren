// The Dart side of the real search index: which id a message is shown
// under, how hits and states of the core become what the screens know, and
// how docs are fed. No Rust is needed for any of it.
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/backend/matrix_chat.dart';
import 'package:wren/backend/rust_search.dart';
import 'package:wren/data/models.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/docs/docs_repository.dart' show DocKinds;
import 'package:wren/features/search/search_index.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/src/rust/api/core.dart' as rust;
import 'package:wren/src/rust/api/index.dart' as index;

rust.MessageItem _msg(String id, {String? eventId, bool own = false}) => rust.MessageItem(
  id: id,
  eventId: eventId,
  senderId: own ? '@me:wren.test' : '@mei:wren.test',
  senderName: own ? 'Me' : 'Mei',
  timestampMs: 1000,
  content: const rust.MessageContent.text(body: 'hi'),
  isOwn: own,
  isEdited: false,
  reactions: const [],
  readBy: const [],
  sendState: eventId == null ? const rust.SendState.sending() : const rust.SendState.sent(),
);

index.IndexHit _hit({bool doc = false, String title = '#launch', String anchor = r'$e1'}) => index.IndexHit(
  id: doc ? 'd1#ab' : r'$e1',
  isDoc: doc,
  sourceId: doc ? 'd1' : '!room:wren.test',
  sourceTitle: title,
  anchor: anchor,
  authorId: '@mei:wren.test',
  authorName: 'Mei',
  timeMs: 1772590500000,
  snippet: const [index.IndexSnippetPart(text: 'we ship on ', hit: false), index.IndexSnippetPart(text: 'Friday', hit: true)],
  score: 0.5,
  byMeaning: false,
);

void main() {
  group('message ids', () {
    test('a message from the server is shown under its event id', () {
      final ids = MessageIds();
      expect(ids.of('!a', _msg('7', eventId: r'$e7')), r'$e7');
      expect(ids.shown(r'$e7'), r'$e7');
      expect(ids.forCore(r'$e7'), r'$e7');
    });

    test('a message I send keeps its first id when the event id comes', () {
      final ids = MessageIds();
      final first = ids.of('!a', _msg('3', own: true));
      expect(first, isNot('3'), reason: 'never the core id: another timeline may use the same number');
      expect(ids.forCore(first), '3', reason: 'the core knows it by its own id while it is sent');
      // Asked again while it is still on its way: the same id.
      expect(ids.of('!a', _msg('3', own: true)), first);

      // The server took it.
      expect(ids.of('!a', _msg('3', eventId: r'$sent', own: true)), first);
      expect(ids.of('!a', _msg('3', eventId: r'$sent', own: true)), first);
      // Search finds it by its event id and gets the id that is on screen.
      expect(ids.shown(r'$sent'), first);
      // Talking to the core about it now goes by the event id, which the
      // core knows for good.
      expect(ids.forCore(first), r'$sent');

      // The core built its timeline again and gave the message a new number.
      expect(ids.of('!a', _msg('41', eventId: r'$sent', own: true)), first);
    });

    test('the chats say under which id a message is shown right now', () {
      final chats = MatrixChatRepository(const Account(userId: '@me:wren.test', homeserver: 'https://wren.test'));
      final sending = chats.ids.of('!a', _msg('3', own: true));
      // I leave the chat. The server takes the message, search finds it, and
      // the chat has not seen its event id yet.
      expect(chats.shownId(r'$sent'), r'$sent');
      // The chat is on the screen again.
      chats.ids.of('!a', _msg('3', eventId: r'$sent', own: true));
      expect(chats.shownId(r'$sent'), sending);
      expect(chats.shownId(r'$other'), r'$other');
    });

    test('two chats and two messages never share an id', () {
      final ids = MessageIds();
      final a = ids.of('!a', _msg('0', own: true));
      final b = ids.of('!b', _msg('0', own: true));
      final c = ids.of('!a', _msg('1', own: true));
      expect({a, b, c}, hasLength(3));
      // The first one is sent. A later message of a new timeline gets the
      // same core number: it must not get the first one's id.
      ids.of('!a', _msg('0', eventId: r'$one', own: true));
      final again = ids.of('!a', _msg('0', own: true));
      expect(again, isNot(a));
    });

    test('the timeline uses the ids it is given, and the core ids without', () {
      final ids = MessageIds();
      final items = [rust.TimelineEntry.message(_msg('0', eventId: r'$e0')), rust.TimelineEntry.message(_msg('1', own: true))];
      final plain = timelineFromRust(items, DateTime(2026, 3, 4)).whereType<MessageEntry>().map((e) => e.message.id);
      expect(plain, ['0', '1']);
      final shown = timelineFromRust(items, DateTime(2026, 3, 4), idOf: (m) => ids.of('!a', m)).whereType<MessageEntry>().map((e) => e.message.id).toList();
      expect(shown.first, r'$e0');
      expect(shown.last, ids.of('!a', _msg('1', own: true)));
    });
  });

  group('what the core found', () {
    test('a message hit names its chat without a # and points at the shown id', () {
      final f = foundFromRust(_hit(), shownId: (e) => 'shown-$e');
      expect(f.kind, FoundKind.message);
      expect(f.sourceId, '!room:wren.test');
      expect(f.sourceTitle, 'launch');
      expect(f.anchor, r'shown-$e1');
      expect(f.time, DateTime.fromMillisecondsSinceEpoch(1772590500000));
      expect(f.time.isUtc, isFalse, reason: 'the time is in this computer\'s time zone');
      expect(f.line, 'we ship on Friday');
      expect(f.snippet.last.hit, isTrue);
      expect(foundFromRust(_hit(title: 'Mei Tan')).sourceTitle, 'Mei Tan');
      expect(foundFromRust(_hit(title: ' # late ')).sourceTitle, 'late');
    });

    test('a doc hit keeps its block id and its title', () {
      final f = foundFromRust(_hit(doc: true, title: '#1 priorities', anchor: 'block-9'), shownId: (e) => 'never');
      expect(f.kind, FoundKind.doc);
      expect(f.sourceId, 'd1');
      expect(f.anchor, 'block-9');
      expect(f.sourceTitle, '#1 priorities', reason: 'only chat names lose the #');
    });

    test('a search asks for one kind only when one is named', () {
      expect(queryForRust(const SearchQuery('x')).messages, isFalse);
      expect(queryForRust(const SearchQuery('x')).docs, isFalse);
      final docs = queryForRust(const SearchQuery('x', kinds: {FoundKind.doc}));
      expect((docs.messages, docs.docs), (false, true));
      final messages = queryForRust(const SearchQuery('x', kinds: {FoundKind.message}));
      expect((messages.messages, messages.docs), (true, false));
      final both = queryForRust(const SearchQuery('x', kinds: {FoundKind.message, FoundKind.doc}));
      expect((both.messages, both.docs), (false, false), reason: 'both named is the same as none named');

      final from = DateTime(2026, 3, 4);
      final q = queryForRust(SearchQuery('ship', sourceIds: const ['!a'], personIds: const ['@me:wren.test'], from: from, limit: 20));
      expect(q.text, 'ship');
      expect(q.sourceIds, ['!a']);
      expect(q.authorIds, ['@me:wren.test']);
      expect(q.fromMs, from.millisecondsSinceEpoch);
      expect(q.toMs, isNull);
      expect(q.limit, 20);
    });

    test('the state of the index is passed on as it is', () {
      final s = statusFromRust(
        const index.IndexState(
          on_: true,
          paused: true,
          messages: 1200,
          docs: 7,
          chatsDone: 3,
          chats: 5,
          unreadable: 4,
          bytes: 900000,
          smart: index.IndexSmartStep.downloading,
          smartBytesDone: 1000,
          smartBytesTotal: 479383128,
          smartDone: 10,
          smartWaiting: 90,
          smartProblem: null,
          problem: 'The search index had a problem. Try again, or build it again in Settings.',
        ),
      );
      expect((s.on, s.paused, s.messages, s.docs, s.chatsDone, s.chats, s.unreadable, s.bytes), (true, true, 1200, 7, 3, 5, 4, 900000));
      expect(s.readingHistory, isTrue);
      expect(s.smart.step, SmartStep.downloading);
      expect((s.smart.bytesDone, s.smart.bytesTotal, s.smart.done, s.smart.waiting), (1000, 479383128, 10, 90));
      expect(s.problem, startsWith('The search index had a problem.'));
    });
  });

  group('feeding docs', () {
    // The feeder waits this long after a change. Short, so the tests are quick.
    const wait = Duration(milliseconds: 150);
    Future<void> settle() => Future<void>.delayed(wait * 4);

    Map<String, dynamic> doc(String id, String title, {int at = 1000}) => {
      'id': id,
      'title': title,
      'people': ['@me:wren.test'],
      'createdAt': at,
      'updatedAt': at,
      'updatedBy': '@mei:wren.test',
    };
    Map<String, dynamic> body(String id, String text) => {
      'id': id,
      'document': {
        'type': 'page',
        'children': [
          {
            'id': 'p1',
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': text},
              ],
            },
          },
        ],
      },
    };

    test('a doc goes in a moment after it changed, once, and leaves when deleted', () async {
      var now = 1000;
      final store = MemoryRecordStore(me: '@me:wren.test', clock: () => now);
      final have = <String, String>{}; // What the index holds: id to stamp.
      final fed = <DocToFeed>[];
      final feeder = DocsFeeder(
        store: store,
        wait: wait,
        nameOf: (id) => id == '@mei:wren.test' ? 'Mei' : '',
        toFeed: (docs) async => [
          for (final d in docs)
            if (have[d.id] != d.stamp) d.id,
        ],
        feed: (d) async {
          fed.add(d);
          have[d.id] = d.stamp;
        },
        keep: (ids) async => have.removeWhere((id, _) => !ids.contains(id)),
      );
      addTearDown(feeder.dispose);
      await store.put(DocKinds.doc, 'd1', doc('d1', 'Handbook'));
      await store.put(DocKinds.body, 'd1', body('d1', 'Fourteen days of leave.'));
      feeder.start();

      // Not at once.
      await Future<void>.delayed(Duration.zero);
      expect(fed, isEmpty);
      await settle();
      expect(fed, hasLength(1));
      expect(fed.single.id, 'd1');
      expect(fed.single.title, 'Handbook');
      expect((fed.single.authorId, fed.single.authorName), ('@mei:wren.test', 'Mei'));
      expect(fed.single.timeMs, 1000);
      expect(fed.single.bodyJson, contains('"id":"p1"'));
      expect(fed.single.bodyJson, contains('Fourteen days of leave.'));

      // Nothing changed: nothing is fed.
      feeder.soon();
      await settle();
      expect(fed, hasLength(1));

      // Typing: many saves, one feed, after the typing stops.
      for (var i = 0; i < 5; i++) {
        now += 500;
        await store.put(DocKinds.body, 'd1', body('d1', 'Twenty days of leave, try $i.'));
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(fed, hasLength(1));
      await settle();
      expect(fed, hasLength(2));
      expect(fed.last.bodyJson, contains('try 4'));

      // A new name alone feeds it again. A doc with no text yet goes in too.
      now += 1000;
      await store.put(DocKinds.doc, 'd1', doc('d1', 'Team handbook'));
      await store.put(DocKinds.doc, 'd2', doc('d2', ''));
      await settle();
      expect(fed.map((d) => (d.id, d.title)).skip(2), unorderedEquals([('d1', 'Team handbook'), ('d2', 'Untitled')]));
      expect(fed.firstWhere((d) => d.id == 'd2').bodyJson, '');
      expect(have.keys, unorderedEquals(['d1', 'd2']));

      // Deleted (or no longer shared with me): it leaves the index.
      await store.remove(DocKinds.body, 'd1');
      await store.remove(DocKinds.doc, 'd1');
      await settle();
      expect(have.keys, ['d2']);

      // After "build again" the index is empty: everything is fed again.
      have.clear();
      final before = fed.length;
      feeder.soon();
      await settle();
      expect(fed.length, before + 1);
      expect(fed.last.id, 'd2');

      // Closed: nothing more happens.
      feeder.dispose();
      now += 1000;
      await store.put(DocKinds.doc, 'd3', doc('d3', 'Late'));
      await settle();
      expect(fed.length, before + 1);
    });

    test('one bad doc does not stop the others, and a deleted doc still leaves', () async {
      final store = MemoryRecordStore(me: '@me:wren.test');
      final have = <String, String>{'gone': 'old'}; // What the index holds.
      final fed = <String>[];
      final kept = <List<String>>[];
      var asked = 0;
      final feeder = DocsFeeder(
        store: store,
        wait: wait,
        retryWait: wait,
        toFeed: (docs) async {
          asked++;
          return [
            for (final d in docs)
              if (have[d.id] != d.stamp) d.id,
          ];
        },
        feed: (d) async {
          if (d.id == 'refused') throw StateError('the index does not take this doc');
          fed.add(d.id);
          have[d.id] = d.stamp;
        },
        keep: (ids) async {
          kept.add([...ids]..sort());
          have.removeWhere((id, _) => !ids.contains(id));
        },
      );
      addTearDown(feeder.dispose);
      // A doc whose name is not text (the stamp must not trip over it),
      // a doc the index refuses, and two good ones around them.
      await store.put(DocKinds.doc, 'a-good', doc('a-good', 'First'));
      await store.put(DocKinds.doc, 'odd', {...doc('odd', ''), 'title': 42});
      await store.put(DocKinds.doc, 'refused', doc('refused', 'Refused'));
      await store.put(DocKinds.doc, 'z-good', doc('z-good', 'Last'));
      feeder.start();
      await settle();

      // Both good docs are in, also the one after the bad ones.
      expect(fed, containsAll(['a-good', 'z-good']));
      expect(fed, isNot(contains('refused')));
      expect(fed, isNot(contains('odd')));
      // The index was told which docs are really there, bad ones too, and
      // what it held of a doc that is gone has left.
      expect(kept.first, ['a-good', 'odd', 'refused', 'z-good']);
      expect(have.containsKey('gone'), isFalse);

      // The bad docs are tried again, a few times, and then left alone:
      // no endless circle.
      await Future<void>.delayed(wait * 30);
      final askedThen = asked;
      expect(askedThen, greaterThanOrEqualTo(DocsFeeder.maxTries));
      await Future<void>.delayed(wait * 10);
      expect(asked, askedThen, reason: 'nothing changed, so nothing is tried');
      expect(fed.where((id) => id == 'a-good'), hasLength(1));

      // A new version of the refused doc is tried again.
      await store.put(DocKinds.doc, 'refused', doc('refused', 'Renamed', at: 2000));
      await settle();
      expect(asked, greaterThan(askedThen));

      // A doc that is deleted leaves, though the bad docs are still bad.
      await store.remove(DocKinds.doc, 'z-good');
      await settle();
      expect(have.containsKey('z-good'), isFalse);
      expect(kept.last, ['a-good', 'odd', 'refused']);
    });

    test('a look that failed is tried again by itself, later and later', () async {
      final store = MemoryRecordStore(me: '@me:wren.test');
      var failing = true;
      final fed = <String>[];
      final tries = <DateTime>[];
      final feeder = DocsFeeder(
        store: store,
        wait: wait,
        retryWait: wait,
        maxRetryWait: wait * 4,
        toFeed: (docs) async {
          tries.add(DateTime.now());
          return failing ? throw StateError('search is still starting') : [for (final d in docs) d.id];
        },
        feed: (d) async => fed.add(d.id),
        keep: (_) async {},
      );
      addTearDown(feeder.dispose);
      await store.put(DocKinds.doc, 'd1', doc('d1', 'Handbook'));
      feeder.start();
      // Nobody touches a doc and nobody calls the feeder. It tries again
      // by itself: after 1, 2, 4, 4 waits.
      await Future<void>.delayed(wait * 9);
      expect(tries.length, inInclusiveRange(3, 5));
      expect(fed, isEmpty);
      final gaps = [for (var i = 1; i < tries.length; i++) tries[i].difference(tries[i - 1])];
      expect(gaps.last, greaterThan(gaps.first), reason: 'the waits grow: $gaps');

      // The index works again: the next try feeds the doc.
      failing = false;
      await Future<void>.delayed(wait * 6);
      expect(fed, ['d1']);
      // And then it rests.
      final done = tries.length;
      await Future<void>.delayed(wait * 6);
      expect(tries.length, done);
    });

    test('when the index cannot say which docs are left, that is tried again too', () async {
      final store = MemoryRecordStore(me: '@me:wren.test');
      final have = <String, String>{'gone': 'old'};
      var keepFails = true;
      final feeder = DocsFeeder(
        store: store,
        wait: wait,
        retryWait: wait,
        toFeed: (docs) async => [
          for (final d in docs)
            if (have[d.id] != d.stamp) d.id,
        ],
        feed: (d) async => have[d.id] = d.stamp,
        keep: (ids) async {
          if (keepFails) throw StateError('busy');
          have.removeWhere((id, _) => !ids.contains(id));
        },
      );
      addTearDown(feeder.dispose);
      await store.put(DocKinds.doc, 'd1', doc('d1', 'Handbook'));
      feeder.start();
      await settle();
      expect(have.keys, unorderedEquals(['gone', 'd1']));
      keepFails = false;
      await Future<void>.delayed(wait * 6);
      expect(have.keys, ['d1']);
    });

    test('an index that fails does not stop the next try', () async {
      final store = MemoryRecordStore(me: '@me:wren.test');
      var fail = true;
      final fed = <String>[];
      final feeder = DocsFeeder(
        store: store,
        wait: wait,
        toFeed: (docs) async => fail ? throw StateError('not started') : [for (final d in docs) d.id],
        feed: (d) async => fed.add(d.id),
        keep: (_) async {},
      );
      addTearDown(feeder.dispose);
      await store.put(DocKinds.doc, 'd1', doc('d1', 'Handbook'));
      feeder.start();
      await settle();
      expect(fed, isEmpty);
      fail = false;
      feeder.soon();
      await settle();
      expect(fed, ['d1']);
    });
  });

  group('the "who wrote it" list', () {
    test('looking for people with no name gives the team, without me', () async {
      final chats = MatrixChatRepository(
        const Account(userId: '@aina:wren.test', homeserver: 'https://wren.test'),
        team: () async => const [
          PersonRef(id: '@aina:wren.test', name: 'Aina'),
          PersonRef(id: '@mei:wren.test', name: 'Mei'),
          PersonRef(id: '@tomas:wren.test', name: 'Tomas'),
        ],
      );
      final people = await chats.findPeople('  ');
      expect([for (final p in people) p.id], ['@mei:wren.test', '@tomas:wren.test']);
    });

    test('with no team list it is empty, not an error', () async {
      final chats = MatrixChatRepository(const Account(userId: '@aina:wren.test', homeserver: 'https://wren.test'));
      expect(await chats.findPeople(''), isEmpty);
    });
  });
}
