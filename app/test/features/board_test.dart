// Mind maps without the screen: places, undo, two people at once, the call.
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:wren/backend/spaces.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/board/board_controller.dart';
import 'package:wren/features/board/board_layout.dart';
import 'package:wren/features/board/board_link.dart';
import 'package:wren/features/board/board_models.dart';
import 'package:wren/features/board/board_repository.dart';
import 'package:wren/features/board/board_seed.dart';

import '../fake_spaces.dart';
import '../support/fake_board_link.dart';

Size _size(BoardItem i, int depth) => i.type == BoardItemType.topic ? Size(40.0 + i.text.length * 6, 30) : Size(i.w == 0 ? 80 : i.w, i.h == 0 ? 20 : i.h);

Future<void> tick([int ms = 5]) => Future<void>.delayed(Duration(milliseconds: ms));

/// Writes fail while [down] is true.
class _Shaky extends MemoryRecordStore {
  _Shaky() : super(me: 'aina');
  bool down = false;
  @override
  Future<void> put(String kind, String id, Map<String, dynamic> data) => down ? Future.error(Exception('offline')) : super.put(kind, id, data);
}

void main() {
  var clock = DateTime(2026, 3, 5, 10);
  final open = <BoardController>[];

  Future<BoardController> board(RecordStore store, {String id = 'b', BoardLink? link}) async {
    final c = BoardController(store: store, boardId: id, sizeOf: _size, now: () => clock, link: link);
    open.add(c);
    await tick();
    return c;
  }

  MemoryRecordStore store() => MemoryRecordStore(me: 'aina', clock: () => clock.millisecondsSinceEpoch);
  Map<String, dynamic> topic(String id, String? parent, {double order = 0, int side = 1, bool folded = false, double x = 0, double y = 0}) =>
      {'id': id, 'board': 'b', 'type': 'topic', 'text': id, 'parent': ?parent, 'order': order, 'side': side, 'folded': folded, 'x': x, 'y': y};

  BoardScene scene(List<Map<String, dynamic>> items) => BoardScene.of([for (final i in items) ?BoardItem.of(i['id'] as String, i)], sizeOf: _size);

  setUp(BoardController.forgetCopy);
  tearDown(() {
    for (final c in open) {
      c.dispose();
    }
    open.clear();
    clock = DateTime(2026, 3, 5, 10);
  });

  group('places', () {
    test('branches go left and right, in order, and never overlap', () {
      final s = scene(demoBoardItems('b'));
      final root = s.rects['t']!;
      expect(s.rects['t1']!.left, greaterThan(root.right));
      expect(s.rects['t3']!.right, lessThan(root.left));
      expect(s.rects['t31']!.right, lessThan(s.rects['t3']!.left));
      expect(s.rects['t11']!.top, lessThan(s.rects['t12']!.top));
      expect(s.rects['t1']!.bottom, lessThan(s.rects['t2']!.top));
      final all = [for (final t in s.topics.values) t.rect];
      for (var i = 0; i < all.length; i++) {
        for (var j = i + 1; j < all.length; j++) {
          expect(all[i].overlaps(all[j]), isFalse, reason: '$i and $j');
        }
      }
      // Branches sit evenly around their topic.
      expect((s.rects['t21']!.center.dy + s.rects['t22']!.center.dy) / 2, closeTo(s.rects['t2']!.center.dy, .01));
    });

    test('a folded topic hides all under it, and arrows then point at it', () {
      final s = scene([
        topic('r', null), topic('a', 'r', folded: true), topic('a1', 'a'), topic('a11', 'a1'), //
        {'id': 'n', 'board': 'b', 'type': 'note', 'x': 600, 'y': 0, 'w': 100, 'h': 100},
        {'id': 'x', 'board': 'b', 'type': 'arrow', 'from': 'n', 'to': 'a11', 'x1': 0, 'y1': 0, 'x2': 0, 'y2': 0},
      ]);
      expect(s.rects.keys, unorderedEquals(['r', 'a', 'n', 'x']));
      expect(s.arrowEnds['x'], ('n', 'a'));
      expect(s.topics['a']!.below.length, 2);
    });

    test('a topic whose parent is gone, and two topics inside each other, still show', () {
      final s = scene([topic('lost', 'gone', x: 40, y: 50), topic('p', 'q'), topic('q', 'p')]);
      expect(s.rects.keys, unorderedEquals(['lost', 'p', 'q']));
      expect(s.rects['lost']!.topLeft, const Offset(40, 50));
    });

    test('broken records do not break the board', () {
      final bad = <Map<String, dynamic>>[
        {'id': '1', 'type': 'note', 'x': 'far', 'y': double.nan, 'w': -5, 'color': 99, 'text': 7},
        {'id': '2', 'type': 'spaceship'},
        {'id': '3', 'type': 'pen', 'pts': [1, 'a', null, 4]},
        {'id': '4', 'type': 'arrow', 'from': 3, 'to': 'nothing'},
      ];
      final s = scene(bad);
      expect(s.items.keys, unorderedEquals(['1', '3', '4']));
      expect(s.items['1']!.color, isNull);
      expect(s.bounds()!.isFinite, isTrue);
    });

    test('arrow keys walk the map', () {
      final s = scene(demoBoardItems('b'));
      expect(s.next('t', dx: -1), anyOf('t3', 't4'));
      expect(s.next('t3', dx: 1), 't');
      expect(s.next('t3', dx: -1), anyOf('t31', 't32'));
      expect(s.next('t1', dy: 1), 't2');
      expect(s.next('t13', dy: 1), 't21', reason: 'goes on to the next branch');
      expect(s.next('t2', dy: 1), isNull);
    });

    test('dropping a branch: near a topic it goes under it, far away it stands alone', () {
      final s = scene(demoBoardItems('b'));
      final near = s.rects['t21']!.translate(6, 14);
      final drop = s.dropFor('t11', near)!;
      expect(drop.parent, 't2');
      expect(drop.order, inExclusiveRange(0, 1), reason: 'between the two that are there');
      expect(s.dropFor('t11', const Rect.fromLTWH(3000, 3000, 80, 30)), isNull);
      expect(s.dropFor('t1', s.rects['t11']!)?.parent, isNot(anyOf('t11', 't1')), reason: 'never into itself');
    });

    test('a pen line gets fewer points but keeps its shape and size', () {
      final line = [for (var i = 0; i < 4000; i++) Offset(i / 10, (i % 200) / 10)];
      final d = penData(line), pen = BoardItem.of('p', {'type': 'pen', ...d})!;
      expect((d['pts'] as List).length, lessThan(maxPenPoints * 2 + 1));
      expect(pen.points.first, line.first);
      expect(pen.w, closeTo(399.9, .2));
      final big = BoardItem.of('p', {'type': 'pen', ...d, 'w': 800, 'h': 40})!;
      expect(big.points.last.dx, closeTo(pen.points.last.dx * 800 / pen.w, .5), reason: 'it stretches with its box');
    });

    test('hits: circles by their round edge, lines by nearness', () {
      final s = scene([
        {'id': 'o', 'type': 'ellipse', 'x': 0, 'y': 0, 'w': 100, 'h': 100},
        {'id': 'l', 'type': 'arrow', 'x1': 200, 'y1': 0, 'x2': 300, 'y2': 0},
      ]);
      expect(s.hit(const Offset(50, 50))?.id, 'o');
      expect(s.hit(const Offset(3, 3)), isNull);
      expect(s.hit(const Offset(250, 4))?.id, 'l');
      expect(s.hit(const Offset(250, 30)), isNull);
    });
  });

  group('changing', () {
    test('a new branch, one beside it, colours, and undo of each step', () async {
      final s = store()..seed(BoardKinds.item, [topic('r', null)]);
      final c = await board(s);
      final a = c.addChild('r')!;
      c.editText('First');
      c.endEdit();
      final b = c.addSibling(a, text: 'Second', edit: false)!;
      final between = c.addSibling(a, text: 'Between', edit: false)!;
      expect([for (final k in c.scene.topics['r']!.children) k.item.text], ['First', 'Between', 'Second']);
      expect({c.item(a)!.color, c.item(b)!.color, c.item(between)!.color}.length, 3, reason: 'each main branch its own colour');
      await tick();
      expect((await s.list(BoardKinds.item)).length, 4);

      c.undo();
      expect(c.item(between), isNull);
      c.undo();
      c.undo();
      expect(c.scene.topics['r']!.children, isEmpty, reason: 'making it and naming it are one step');
      expect(c.canUndo, isFalse);
      c.redo();
      expect(c.item(a)!.text, 'First');
      await tick();
      expect((await s.list(BoardKinds.item)).map((r) => r.data['text']), unorderedEquals(['r', 'First']));
    });

    test('deleting a branch takes all under it and its arrows, and undo brings all back', () async {
      final s = store()..seed(BoardKinds.item, demoBoardItems('b'));
      final c = await board(s);
      final before = c.scene.items.length;
      c.pick(['t1']);
      c.deletePicked();
      expect(c.item('t13'), isNull);
      expect(c.item('a1'), isNull);
      expect(c.picked, {'t2'}, reason: 'its neighbour is picked');
      await tick();
      expect((await s.list(BoardKinds.item)).length, before - 5);
      c.undo();
      await tick();
      expect((await s.list(BoardKinds.item)).length, before);
      expect(c.item('a1')!.to, 't13');
    });

    test('undo leaves what someone else did after me', () async {
      final s = store()..seed(BoardKinds.item, [{'id': 'n', 'board': 'b', 'type': 'note', 'text': 'old', 'x': 0, 'y': 0, 'w': 100, 'h': 100}]);
      final c = await board(s);
      c.patch('n', {'x': 50});
      c.patch('n', {'text': 'mine'});
      await tick();
      // Another person writes over my words.
      clock = clock.add(const Duration(seconds: 1));
      await s.put(BoardKinds.item, 'n', {...c.item('n')!.data, 'text': 'theirs'});
      await tick();
      c.undo();
      expect(c.item('n')!.text, 'theirs');
      expect(c.item('n')!.x, 0, reason: 'the step with nothing left to undo is skipped, the move is undone');
      await tick();
      clock = clock.add(const Duration(seconds: 1));
      await s.remove(BoardKinds.item, 'n');
      await tick();
      c.redo();
      expect(c.item('n'), isNull, reason: 'a thing someone deleted does not come back');
    });

    test('moving: the middle topic takes the map along, a branch lands under another', () async {
      final s = store()..seed(BoardKinds.item, demoBoardItems('b'));
      final c = await board(s);
      final before = c.scene.rects['t11']!;
      c.finishMove(['t', 't1'], const Offset(30, 10));
      expect(c.scene.rects['t11']!.topLeft, before.topLeft + const Offset(30, 10));
      expect(c.item('t1')!.parent, 't', reason: 'it moved with the topic above it');

      final by = c.scene.rects['t21']!.center - c.scene.rects['t11']!.center + const Offset(0, 12);
      c.draft(c.moved(['t11'], by));
      c.finishMove(['t11'], by);
      expect(c.item('t11')!.parent, 't2');
      c.draft(c.moved(['t11'], const Offset(2000, 0)));
      c.finishMove(['t11'], const Offset(2000, 0));
      expect(c.item('t11')!.parent, isNull);
      expect(c.item('t11')!.data.containsKey('sx'), isFalse, reason: 'how far it was dragged is never saved');
    });

    test('copy, paste to another board, duplicate, and pasting lines of text', () async {
      final s = store()..seed(BoardKinds.item, demoBoardItems('b'));
      final c = await board(s), other = await board(s, id: 'c');
      c.pick(['t1', 'n1', 'a1']);
      expect(c.copy(), 'Website\n  New price table\n  One short film\n  Page for schools\nAsk three schools before we write the page');
      other.paste(at: Offset.zero);
      expect(other.scene.items.length, 6);
      final arrow = other.scene.items.values.firstWhere((i) => i.type == BoardItemType.arrow);
      expect(other.item(arrow.from!)!.type, BoardItemType.note);
      expect(other.item(arrow.to!)!.text, 'Page for schools');
      expect(other.scene.bounds()!.center.dx, closeTo(0, 1));

      c.pick(['t1']);
      c.duplicate();
      expect(c.scene.topics['t']!.children.where((k) => k.item.text == 'Website'), hasLength(2));

      c.addLines('t42', 'Plan B\n  - Shorter film\n  - No film\nAsk Ravi');
      final kids = c.scene.topics['t42']!.children;
      expect(kids.map((k) => k.item.text), ['Plan B', 'Ask Ravi']);
      expect(kids.first.children.map((k) => k.item.text), ['Shorter film', 'No film']);
      c.undo();
      expect(c.scene.topics['t42']!.children, isEmpty);
    });

    test('an empty text goes away again and leaves nothing to undo', () async {
      final c = await board(store());
      c.add(BoardItemType.text, {'x': 0, 'y': 0}, edit: true);
      c.endEdit();
      expect(c.scene.items, isEmpty);
      expect(c.canUndo, isFalse);
    });
  });

  group('two people', () {
    test('changing different things never overwrites', () async {
      final s = store()..seed(BoardKinds.item, demoBoardItems('b'));
      final aina = await board(s), mei = await board(s);
      aina.patch('n1', {'x': 900});
      mei.patch('n2', {'text': 'Call Daniel'});
      mei.patch('t21', {'text': 'One step'});
      aina.addChild('t2', text: 'From Aina', edit: false);
      mei.addChild('t2', text: 'From Mei', edit: false);
      await tick(20);
      for (final c in [aina, mei]) {
        expect(c.item('n1')!.x, 900);
        expect(c.item('n2')!.text, 'Call Daniel');
        expect(c.scene.topics['t2']!.children.map((k) => k.item.text), containsAll(['One step', 'From Aina', 'From Mei']));
      }
      expect(aina.scene.rects, mei.scene.rects, reason: 'the same picture for both');
      mei.undo();
      await tick(20);
      expect(aina.scene.topics['t2']!.children.map((k) => k.item.text), isNot(contains('From Mei')));
      expect(aina.scene.topics['t2']!.children.map((k) => k.item.text), contains('From Aina'));
    });

    test('a failed save is kept, shown and tried again', () async {
      final s = _Shaky()..down = true;
      final c = await board(s);
      final id = c.add(BoardItemType.note, {'text': 'keep me', 'x': 0, 'y': 0});
      await tick();
      expect(c.unsaved, isTrue);
      expect(c.item(id)!.text, 'keep me');
      s.down = false;
      await tick(2100);
      expect(c.unsaved, isFalse);
      expect((await s.list(BoardKinds.item)).single.data['text'], 'keep me');
    });
  });

  group('over the call', () {
    late FakeBoardCall call;
    setUp(() => call = FakeBoardCall());

    // Each has their own store that does not hear the other: only the call
    // joins them, like when the server is slow.
    Future<(BoardController, BoardController, FakeBoardLink, FakeBoardLink)> two() async {
      final l1 = call.join('@aina:x', 'Aina Rahman'), l2 = call.join('@mei:x', 'Mei Tanaka');
      final a = await board(store()..seed(BoardKinds.item, demoBoardItems('b')), link: l1);
      final m = await board(store()..seed(BoardKinds.item, demoBoardItems('b')), link: l2);
      await tick(70);
      return (a, m, l1, l2);
    }

    test('drags, typing and pointers show at once, and nothing is saved until the end', () async {
      final (a, m, _, _) = await two();
      a.pointAt(const Offset(12, 34));
      a.pick(['n1']);
      a.draft({'n1': {'x': 700.0}});
      await tick(80);
      expect(m.item('n1')!.x, 700);
      expect(m.peers.single.cursor, const Offset(12, 34));
      expect(m.peers.single.name, 'Aina Rahman');
      expect(m.peers.single.picked, {'n1'});
      expect((await m.store.list(BoardKinds.item)).firstWhere((r) => r.id == 'n1').data['x'], 480);
      a.dropDraft();
      await tick(80);
      expect(m.item('n1')!.x, 480, reason: 'a drag that was given up goes back');

      a.startEdit('t2');
      a.editText('First hour');
      await tick(80);
      expect(m.item('t2')!.text, 'First hour');
      expect(m.peers.single.editing, 't2');
      a.endEdit();
      expect(m.item('t2')!.text, 'First hour');
      expect(m.peers.single.drafts, isEmpty);
    });

    test('about 20 messages a second at most', () async {
      final (a, _, l1, _) = await two();
      l1.sent.clear();
      for (var i = 0; i < 100; i++) {
        a.draft({'n1': {'x': 500.0 + i}});
        await tick(4);
      }
      final seconds = 100 * 4 / 1000;
      expect(l1.sent.length, lessThan(20 * seconds * 1.7 + 2));
      expect(l1.sent.every((m) => m.fast), isTrue);
    });

    test('finished changes are sent the safe way and survive lost quick messages', () async {
      final (a, m, l1, _) = await two();
      l1.loseFast = true;
      a.draft({'n1': {'x': 700.0}});
      await tick(80);
      expect(m.item('n1')!.x, 480);
      a.patch('n1', {'x': 710.0});
      expect(m.item('n1')!.x, 710);
      a.pick(['n2']);
      a.deletePicked();
      expect(m.item('n2'), isNull);
    });

    test('a late old message does not bring a finished drag back', () async {
      final (a, m, l1, l2) = await two();
      a.draft({'n1': {'x': 700.0}});
      final old = l1.sent.last.data;
      await tick(60);
      a.patch('n1', {'x': 720.0});
      l2.hear('@aina:x', 'Aina Rahman', old);
      expect(m.item('n1')!.x, 720);
    });

    test('my change on top of what I was told keeps both', () async {
      final (a, m, _, _) = await two();
      a.patch('n1', {'text': 'New words'});
      m.patch('n1', {'x': 10.0});
      await tick();
      final saved = (await m.store.list(BoardKinds.item)).firstWhere((r) => r.id == 'n1').data;
      expect(saved['text'], 'New words');
      expect(saved['x'], 10);
    });

    test('once the record comes, it counts', () async {
      final (a, m, _, _) = await two();
      a.patch('n1', {'text': 'Told'});
      expect(m.item('n1')!.text, 'Told');
      clock = clock.add(const Duration(seconds: 1));
      await m.store.put(BoardKinds.item, 'n1', {...m.item('n1')!.data, 'text': 'Newer'});
      await tick();
      expect(m.item('n1')!.text, 'Newer');
    });

    test('nonsense and other boards are ignored', () async {
      final (_, m, _, l2) = await two();
      final before = m.scene.items.length;
      void hear(Map<String, dynamic> d) => l2.hear('@bad:x', 'Bad', d);
      hear({'t': 'done', 'b': 'other', 'c': {'n1': null}});
      hear({'t': 'done', 'b': 'b', 'c': 'x'});
      hear({'t': 'done', 'b': 'b', 'c': {'q': {'type': 'note', 'x': 'left', 'text': 'x' * 20000, 'evil': 1}, 'z': {'text': 'no type'}}});
      hear({'t': 'now', 'b': 'b', 'n': 1, 'x': 'a', 'y': null, 's': 3, 'e': 4, 'c': [1]});
      hear({'t': 9});
      expect(m.item('n1'), isNotNull);
      expect(m.scene.items.length, before + 1);
      expect(m.item('q')!.text.length, maxBoardText);
      expect(m.item('q')!.data.containsKey('evil'), isFalse);
    });

    test('someone who leaves is gone at once', () async {
      final (a, m, _, _) = await two();
      a.pointAt(const Offset(1, 1));
      await tick(70);
      expect(m.peers, hasLength(1));
      open.remove(a);
      a.dispose();
      expect(m.peers, isEmpty);
    });
  });

  group('list of boards', () {
    test('make, rename, find, delete', () async {
      final s = store(), repo = BoardRepository(s, clock: () => clock);
      final one = await repo.createBoard(title: ' Weekly sync ');
      expect(one.shownTitle, 'Weekly sync');
      final two = await repo.createBoard();
      expect(two.shownTitle, 'Untitled mind map');
      clock = clock.add(const Duration(minutes: 1));
      final c = await board(s, id: one.id);
      expect(c.scene.items.values.single.text, 'Weekly sync', reason: 'it starts with one topic');
      c.addChild(c.scene.items.keys.single, text: 'A', edit: false);
      await tick();
      var all = await repo.boards();
      expect(all.map((b) => b.id), [one.id, two.id], reason: 'drawing on it moves it to the top');
      expect(all.first.things, 2);
      expect(two.secret, hasLength(32));
      expect(two.secret, isNot(one.secret));
      await repo.renameBoard(two.id, 'Offsite');
      all = await repo.boards();
      expect(all.firstWhere((b) => b.id == two.id).secret, two.secret, reason: 'a new name keeps the secret of the quick line');
      expect(BoardRepository.search(all, 'off').single.id, two.id);
      await repo.deleteBoard(one.id);
      expect((await repo.boards()).map((b) => b.title), ['Offsite']);
      expect((await s.list(BoardKinds.item)).where((r) => r.data['board'] == one.id), isEmpty);
    });

    test('a board is a private room; only people it is shared with see it', () async {
      final server = Server();
      final team = server.make(SpaceKind.team, '@aina:x')
        ..add('@mei:x')
        ..add('@ravi:x');
      final hubs = <String, SpacesHub>{};
      for (final who in ['@aina:x', '@mei:x', '@ravi:x']) {
        final r = PersonRooms(server, who, team.id);
        hubs[who] = SpacesHub(me: who, rooms: r, roomFor: r.room, loadWait: const Duration(milliseconds: 300), resendDelay: const Duration(milliseconds: 20), eraseDelay: const Duration(milliseconds: 10));
      }
      final aina = hubs['@aina:x']!, mei = hubs['@mei:x']!, ravi = hubs['@ravi:x']!;
      final made = await BoardRepository(aina, clock: () => clock).createBoard(title: 'Ideas');
      final room = aina.roomOf(BoardKinds.board, made.id)!;
      expect(server.rooms[room]!.kind, SpaceKind.board);
      expect(server.rooms[room]!.members, {'@aina:x'});
      expect(team.events, isEmpty);
      expect(SpaceKind.board.shareable, isTrue);

      final sharing = fakeSharing(server, aina);
      await sharing.add(BoardKinds.board, made.id, ['@mei:x']);
      await tick(80);
      expect((await BoardRepository(mei, clock: () => clock).boards()).single.title, 'Ideas');
      expect(await BoardRepository(ravi, clock: () => clock).boards(), isEmpty);

      // Both draw at the same time, on their own devices.
      final a = await board(aina, id: made.id), m = await board(mei, id: made.id);
      await tick(60);
      final root = a.scene.items.keys.single;
      a.addChild(root, text: 'From Aina', edit: false);
      m.addChild(root, text: 'From Mei', edit: false);
      await tick(120);
      for (final c in [a, m]) {
        expect(c.scene.topics[root]!.children.map((k) => k.item.text), unorderedEquals(['From Aina', 'From Mei']));
      }
      expect(a.scene.rects, m.scene.rects);

      // Shown to the whole team, with everything on it.
      await sharing.setEveryone(BoardKinds.board, made.id, true);
      await tick(120);
      expect((await BoardRepository(ravi, clock: () => clock).boards()).single.things, 3);
      expect(aina.roomOf(BoardKinds.item, root), team.id);

      for (final c in [a, m]) {
        open.remove(c);
        c.dispose();
      }
      for (final h in hubs.values) {
        await h.dispose();
      }
    });
  });
}
