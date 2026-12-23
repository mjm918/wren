// Mind maps on screen: clicks, keys, drags, writing, both looks, small sizes.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/board/board_controller.dart';
import 'package:wren/features/board/board_docs.dart';
import 'package:wren/features/board/board_link.dart';
import 'package:wren/features/board/board_models.dart';
import 'package:wren/features/board/board_paint.dart';
import 'package:wren/features/board/board_seed.dart';
import 'package:wren/features/board/board_state.dart';
import 'package:wren/features/board/board_tools.dart';
import 'package:wren/features/board/board_view.dart';
import 'package:wren/features/docs/doc_editor.dart';
import 'package:wren/features/docs/docs_screen.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/theme/tokens.dart';

import '../support/fake_board_link.dart';

final _now = DateTime(2026, 3, 5, 10, 42);

Future<void> _settle(WidgetTester t, [int n = 7]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<MemoryRecordStore> _open(
  WidgetTester t, {
  bool dark = false,
  Size size = const Size(1200, 800),
  Widget? screen,
  bool empty = false,
  BoardLink? link,
  List<Override> overrides = const [],
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
  final store = MemoryRecordStore(me: 'aina', clock: () => _now.millisecondsSinceEpoch);
  if (!empty) seedBoardDemo(store, _now);
  await t.pumpWidget(ProviderScope(
    overrides: [clockProvider.overrideWithValue(() => _now), boardStoreProvider.overrideWithValue(store), ...overrides],
    child: MaterialApp(theme: wrenTheme(dark: dark), home: Scaffold(body: screen ?? BoardView(boardId: demoBoardId, link: link))),
  ));
  await _settle(t);
  return store;
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 2));
}

BoardViewState _v(WidgetTester t) => t.state<BoardViewState>(find.byType(BoardView));
BoardController _b(WidgetTester t) => _v(t).board;
Offset _spot(WidgetTester t, Offset board) => t.getTopLeft(find.byType(BoardView)) + _v(t).camera.toScreen(board);
Offset _mid(WidgetTester t, String id) => _spot(t, _b(t).scene.rects[id]!.center);

Future<void> _click(WidgetTester t, Offset at) async {
  await t.tapAt(at, kind: PointerDeviceKind.mouse);
  await _settle(t, 6);
}

Future<void> _drag(WidgetTester t, Offset from, Offset to) async {
  final g = await t.startGesture(from, kind: PointerDeviceKind.mouse);
  for (var i = 1; i <= 8; i++) {
    await g.moveTo(Offset.lerp(from, to, i / 8)!);
    await t.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await _settle(t);
}

Future<void> _keys(WidgetTester t, LogicalKeyboardKey key, {bool cmd = false, bool shift = false}) async {
  final c = _mac ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft;
  if (cmd) await t.sendKeyDownEvent(c);
  if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await t.sendKeyEvent(key);
  if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (cmd) await t.sendKeyUpEvent(c);
  await _settle(t);
}

final _mac = BoardViewState.usesCommand;

Future<void> _tool(WidgetTester t, BoardTool tool) async {
  await t.tap(find.bySemanticsLabel(tool.label));
  await _settle(t, 3);
}

void main() {
  setUp(BoardController.forgetCopy);

  testWidgets('build a mind map with the keys only', (t) async {
    final store = await _open(t);
    await _click(t, _mid(t, 't2'));
    expect(_b(t).picked, {'t2'});
    await _keys(t, LogicalKeyboardKey.tab);
    await t.enterText(find.byType(TextField), 'Third');
    await _keys(t, LogicalKeyboardKey.enter);
    expect(_b(t).editing, isNull);
    await _keys(t, LogicalKeyboardKey.enter);
    await t.enterText(find.byType(TextField), 'Fourth');
    await _keys(t, LogicalKeyboardKey.tab);
    await t.enterText(find.byType(TextField), 'Deeper');
    await _keys(t, LogicalKeyboardKey.escape);
    final kids = _b(t).scene.topics['t2']!.children;
    expect(kids.map((k) => k.item.text), ['Fewer steps to sign in', 'A sample team to try', 'Third', 'Fourth']);
    expect(kids.last.children.single.item.text, 'Deeper');
    expect(find.text('Deeper'), findsOneWidget);
    expect((await store.list(BoardKinds.item)).where((r) => r.data['text'] == 'Fourth'), hasLength(1));

    await _keys(t, LogicalKeyboardKey.arrowLeft);
    expect(_b(t).onlyPicked!.text, 'Fourth');
    await _keys(t, LogicalKeyboardKey.arrowUp);
    expect(_b(t).onlyPicked!.text, 'Third');
    await _keys(t, LogicalKeyboardKey.backspace);
    expect(find.text('Third'), findsNothing);
    await _keys(t, LogicalKeyboardKey.keyZ, cmd: true);
    expect(find.text('Third'), findsOneWidget);
    await _keys(t, LogicalKeyboardKey.keyZ, cmd: true, shift: true);
    expect(find.text('Third'), findsNothing);
    await _close(t);
  });

  testWidgets('typing on a picked thing writes in it, double click edits its words', (t) async {
    await _open(t);
    await _click(t, _mid(t, 'n1'));
    await t.sendKeyEvent(LogicalKeyboardKey.keyH, character: 'H');
    await _settle(t, 2);
    expect(_b(t).editing, 'n1');
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, 'H');
    await t.enterText(find.byType(TextField), 'Hello');
    await _click(t, _spot(t, const Offset(0, -260)));
    expect(_b(t).item('n1')!.text, 'Hello');

    final at = _mid(t, 't1');
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 60));
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await _settle(t);
    expect(_b(t).editing, 't1');
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, 'Website');
    // Shift+Enter makes a new line in a topic, Enter ends.
    await _keys(t, LogicalKeyboardKey.enter, shift: true);
    expect(_b(t).item('t1')!.text, 'Website\n');
    await _keys(t, LogicalKeyboardKey.enter);
    expect(_b(t).item('t1')!.text, 'Website');
    await _close(t);
  });

  testWidgets('the words do not jump when writing starts', (t) async {
    await _open(t);
    for (final id in ['t', 't1', 't12', 'n1', 'b1']) {
      final before = t.getRect(find.text(_b(t).item(id)!.text));
      _b(t).startEdit(id);
      await _settle(t, 3);
      final after = t.getRect(find.byType(EditableText));
      expect(after.top, closeTo(before.top, 1), reason: id);
      expect(after.height, closeTo(before.height, 1.5), reason: id);
      expect(after.left, lessThan(before.left + 1.5), reason: id);
      _b(t).endEdit();
      await _settle(t, 3);
    }
    await _close(t);
  });

  testWidgets('each tool makes its thing, and one undo takes it away', (t) async {
    await _open(t, empty: true, size: const Size(1200, 800));
    expect(find.text('An empty board'), findsOneWidget);
    for (final tool in [BoardTool.topic, BoardTool.note, BoardTool.text]) {
      await _tool(t, tool);
      await _click(t, const Offset(300, 200));
      expect(_b(t).editing, isNotNull);
      await t.enterText(find.byType(TextField), 'Words');
      await _keys(t, LogicalKeyboardKey.escape);
      expect(_b(t).scene.items.values.single.type, tool.makes);
      expect(_b(t).scene.items.values.single.text, 'Words');
      expect(_v(t).tool, BoardTool.select);
      await _keys(t, LogicalKeyboardKey.keyZ, cmd: true);
      expect(_b(t).scene.items, isEmpty);
    }
    for (final tool in [BoardTool.box, BoardTool.ellipse, BoardTool.arrow, BoardTool.pen]) {
      await _tool(t, tool);
      await _drag(t, const Offset(300, 200), const Offset(460, 300));
      final made = _b(t).scene.items.values.single;
      expect(made.type, tool.makes);
      expect(_b(t).scene.rects[made.id]!.width, closeTo(160 / _v(t).camera.zoom, 8));
      await _keys(t, LogicalKeyboardKey.escape);
      _b(t).undo();
      await _settle(t);
      expect(_b(t).scene.items, isEmpty);
    }
    await _close(t);
  });

  testWidgets('an arrow joins two things and follows them', (t) async {
    await _open(t);
    await _tool(t, BoardTool.arrow);
    await _drag(t, _mid(t, 'n2'), _mid(t, 'b1'));
    final arrow = _b(t).onlyPicked!;
    expect((arrow.from, arrow.to), ('n2', 'b1'));
    final before = _b(t).scene.arrows[arrow.id]!.b;
    await _click(t, _spot(t, const Offset(0, -260)));
    await _drag(t, _mid(t, 'b1'), _mid(t, 'b1') + const Offset(0, 40));
    expect(_b(t).scene.arrows[arrow.id]!.b.dy, greaterThan(before.dy + 20));
    await _close(t);
  });

  testWidgets('drag moves a thing, empty ground moves the view, Shift picks many', (t) async {
    final store = await _open(t);
    final was = _b(t).item('n1')!.x;
    await _drag(t, _mid(t, 'n1'), _mid(t, 'n1') + const Offset(-60, -40));
    expect(_b(t).item('n1')!.x, closeTo(was - 60 / _v(t).camera.zoom, 1));
    expect((await store.list(BoardKinds.item)).firstWhere((r) => r.id == 'n1').data['x'], _b(t).item('n1')!.x);

    final pan = _v(t).camera.pan;
    await _drag(t, const Offset(600, 60), const Offset(640, 110));
    expect(_v(t).camera.pan - pan, const Offset(40, 50));

    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    final all = _b(t).scene.rects['t1']!.expandToInclude(_b(t).scene.rects['t13']!).inflate(8);
    await _drag(t, _spot(t, all.topLeft), _spot(t, all.bottomRight));
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(_b(t).picked, containsAll(['t1', 't11', 't12', 't13']));
    expect(_b(t).picked, isNot(contains('t')));
    await _close(t);
  });

  testWidgets('a branch dragged onto another topic goes there', (t) async {
    await _open(t);
    await _drag(t, _mid(t, 't32'), _mid(t, 't2'));
    expect(_b(t).item('t32')!.parent, 't2');
    expect(_b(t).scene.rects['t32']!.left, greaterThan(_b(t).scene.rects['t2']!.right));
    await _close(t);
  });

  testWidgets('resize by the corner; a pen line keeps its shape', (t) async {
    await _open(t);
    await _click(t, _mid(t, 'n2'));
    final r = _b(t).scene.rects['n2']!;
    await _drag(t, _spot(t, r.bottomRight), _spot(t, r.bottomRight + const Offset(50, 30)));
    expect(_b(t).scene.rects['n2']!.width, closeTo(r.width + 50, 2));
    expect(_b(t).scene.rects['n2']!.topLeft, r.topLeft);
    await _close(t);
  });

  testWidgets('scroll moves, with Command it zooms at the pointer, keys zoom and fit', (t) async {
    await _open(t);
    const at = Offset(700, 300);
    final mouse = TestPointer(9, PointerDeviceKind.mouse)..hover(at);
    final pan = _v(t).camera.pan;
    await t.sendEventToBinding(mouse.scroll(const Offset(10, 25)));
    expect(_v(t).camera.pan, pan - const Offset(10, 25));
    final under = _v(t).camera.toBoard(at), zoom = _v(t).camera.zoom;
    await t.sendKeyDownEvent(_mac ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft);
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 80)));
    await t.sendKeyUpEvent(_mac ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft);
    expect(_v(t).camera.zoom, lessThan(zoom));
    expect((_v(t).camera.toBoard(at) - under).distance, lessThan(.01));

    // Two fingers on a trackpad.
    final pad = TestPointer(10, PointerDeviceKind.trackpad);
    await t.sendEventToBinding(pad.panZoomStart(at));
    final z = _v(t).camera.zoom;
    await t.sendEventToBinding(pad.panZoomUpdate(at, scale: 1.5));
    await t.sendEventToBinding(pad.panZoomEnd());
    expect(_v(t).camera.zoom, closeTo(z * 1.5, .001));

    await _click(t, _spot(t, const Offset(0, -240)));
    await _keys(t, LogicalKeyboardKey.digit0, cmd: true);
    expect(_v(t).camera.zoom, closeTo(1, .001));
    await _keys(t, LogicalKeyboardKey.equal, cmd: true);
    expect(_v(t).camera.zoom, closeTo(1.25, .001));
    await t.tap(find.bySemanticsLabel('Show everything'));
    await _settle(t);
    final view = Offset.zero & const Size(1200, 800);
    final seen = _v(t).camera.rectToScreen(_b(t).scene.bounds()!);
    expect(view.contains(seen.topLeft) && view.contains(seen.bottomRight), isTrue);
    await _close(t);
  });

  testWidgets('fold by the small button, colour and delete from the bar', (t) async {
    await _open(t);
    await _click(t, _mid(t, 't1'));
    final spot = FoldBubble.spot(_b(t).scene.topics['t1']!, _b(t).scene.rects['t1']!);
    await _click(t, _spot(t, spot));
    expect(_b(t).item('t1')!.folded, isTrue);
    expect(find.text('New price table'), findsNothing);
    expect(find.text('3'), findsOneWidget);
    await _click(t, _spot(t, spot));
    expect(find.text('New price table'), findsOneWidget);

    await t.tap(find.bySemanticsLabel('Purple'));
    await _settle(t);
    expect(_b(t).item('t1')!.color, BoardColor.purple);
    expect(_b(t).scene.topics['t12']!.color, BoardColor.purple, reason: 'its branches follow');
    await t.tap(find.text('Branch'));
    await _settle(t);
    await _keys(t, LogicalKeyboardKey.escape);
    expect(_b(t).scene.topics['t1']!.children, hasLength(4));
    await _click(t, _mid(t, 't4'));
    await t.tap(find.bySemanticsLabel('Delete'));
    await _settle(t);
    expect(find.text('Risks'), findsNothing);
    await _close(t);
  });

  testWidgets('copy and paste with the keys, and paste words from another app', (t) async {
    String? clip;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (m) async {
      if (m.method == 'Clipboard.setData') clip = (m.arguments as Map)['text'] as String;
      if (m.method == 'Clipboard.getData') return {'text': clip};
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _open(t);
    await _click(t, _mid(t, 'n1'));
    await _keys(t, LogicalKeyboardKey.keyC, cmd: true);
    expect(clip, 'Ask three schools before we write the page');
    await _keys(t, LogicalKeyboardKey.keyV, cmd: true);
    expect(find.text(clip!), findsNWidgets(2));
    await _keys(t, LogicalKeyboardKey.keyD, cmd: true);
    expect(find.text(clip!), findsNWidgets(3));
    clip = 'One\nTwo';
    await _click(t, _mid(t, 't4'));
    await _keys(t, LogicalKeyboardKey.keyV, cmd: true);
    expect(_b(t).scene.topics['t4']!.children.map((k) => k.item.text), containsAll(['One', 'Two']));
    await _close(t);
  });

  testWidgets('right click has a menu', (t) async {
    await _open(t);
    await t.tapAt(_mid(t, 't1'), kind: PointerDeviceKind.mouse, buttons: kSecondaryButton);
    await _settle(t);
    await t.tap(find.text('Hide branches'));
    await _settle(t);
    expect(_b(t).item('t1')!.folded, isTrue);
    await t.tapAt(_spot(t, const Offset(0, -240)), kind: PointerDeviceKind.mouse, buttons: kSecondaryButton);
    await _settle(t);
    await t.tap(find.text('New note here'));
    await _settle(t);
    expect(_b(t).editing, isNotNull);
    await _keys(t, LogicalKeyboardKey.escape);
    await _close(t);
  });

  testWidgets('in a call: the other person\'s pointer, name and drag show', (t) async {
    final call = FakeBoardCall();
    final mei = call.join('@mei:x', 'Mei Tanaka');
    await _open(t, link: call.join('@aina:x', 'Aina'));
    await mei.send({'t': 'now', 'b': demoBoardId, 'n': 1, 'x': 0, 'y': -100, 's': ['n1'], 'c': {'n1': {'x': 300}}});
    await _settle(t);
    expect(find.text('Mei'), findsOneWidget);
    expect(t.getTopLeft(find.byType(PeerCursor)), offsetMoreOrLessEquals(_spot(t, const Offset(0, -100)), epsilon: .5));
    expect(_b(t).item('n1')!.x, 300);
    await mei.send({'t': 'now', 'b': demoBoardId, 'n': 2, 'x': 0, 'y': -100, 'e': 't1', 's': ['t1']});
    await _settle(t);
    expect(find.text('Mei is writing'), findsOneWidget);
    await mei.send({'t': 'bye', 'b': demoBoardId, 'n': 3});
    await _settle(t);
    expect(find.byType(PeerCursor), findsNothing);
    await _close(t);
  });

  testWidgets('on a big board a drag builds only what moves', (t) async {
    final store = await _open(t, empty: true);
    store.seed(BoardKinds.item, [
      {'id': 'r', 'board': demoBoardId, 'type': 'topic', 'text': 'Root', 'x': 0, 'y': 0},
      for (var i = 0; i < 20; i++) {'id': 'b$i', 'board': demoBoardId, 'type': 'topic', 'text': 'Branch $i', 'parent': 'r', 'order': i, 'side': i.isEven ? 1 : -1, 'x': 0, 'y': 0},
      for (var i = 0; i < 600; i++) {'id': 'k$i', 'board': demoBoardId, 'type': 'topic', 'text': 'Idea number $i', 'parent': 'b${i % 20}', 'order': i, 'x': 0, 'y': 0},
      for (var i = 0; i < 200; i++) {'id': 'n$i', 'board': demoBoardId, 'type': 'note', 'text': 'Note $i', 'x': 1500 + i % 20 * 200, 'y': i ~/ 20 * 160, 'w': 168, 'h': 132},
    ]);
    await _settle(t);
    expect(_b(t).scene.rects.length, 821);
    Widget thing(String text) => t.widget(find.ancestor(of: find.text(text), matching: find.byType(BoardThing)));
    final still = thing('Note 7'), topic = thing('Idea number 40');
    for (var i = 0; i < 5; i++) {
      _b(t).draft({'n5': {'x': 2500.0 + i, 'text': 'Moving $i'}});
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('Moving 4'), findsOneWidget);
    expect(identical(thing('Note 7'), still), isTrue, reason: 'only the thing that changes is built again');
    expect(identical(thing('Idea number 40'), topic), isTrue);
    _b(t).dropDraft();
    await _close(t);
  });

  testWidgets('words being written are kept when the board closes', (t) async {
    final store = await _open(t);
    _b(t).startEdit('n2');
    await _settle(t, 2);
    await t.enterText(find.byType(TextField), 'Half done');
    await _close(t);
    expect((await store.list(BoardKinds.item)).firstWhere((r) => r.id == 'n2').data['text'], 'Half done');
  });

  for (final dark in [true, false]) {
    for (final size in const [Size(1080, 680), Size(820, 600), Size(420, 520), Size(300, 300)]) {
      testWidgets('nothing spills over at ${size.width.round()}x${size.height.round()}, ${dark ? 'dark' : 'light'}', (t) async {
        await _open(t, dark: dark, size: size);
        for (final id in ['t', 't2', 'n1']) {
          await _click(t, _mid(t, id));
        }
        await _tool(t, BoardTool.pen);
        expect(t.takeException(), isNull);
        final bar = t.getRect(find.byType(BoardToolbar)), zoom = t.getRect(find.byType(BoardZoomBar));
        expect(bar.left >= 0 && bar.right <= size.width && bar.bottom <= size.height, isTrue);
        expect(zoom.left >= 0 && zoom.right <= size.width, isTrue);
        expect(bar.overlaps(zoom), isFalse);
        await _close(t);
      });
    }
  }

  group('in Docs', () {
    testWidgets('listed beside the docs: open, make, rename, delete', (t) async {
      final store = await _open(t, screen: const DocsScreen(), size: const Size(1080, 680));
      expect(find.text('Mind maps'), findsOneWidget);
      expect(find.byType(DocEditor), findsOneWidget);
      await t.tap(find.text('Spring release ideas'));
      await _settle(t);
      expect(find.byType(BoardView), findsOneWidget);
      expect(find.byType(DocEditor), findsNothing);
      expect(t.takeException(), isNull);

      await t.tap(find.byTooltip('New mind map'));
      await _settle(t);
      expect(find.text('Untitled mind map'), findsNWidgets(2), reason: 'in the list and over the board');
      expect(find.text('Main idea'), findsOneWidget);

      await t.tap(find.byTooltip('More'));
      await _settle(t);
      await t.tap(find.text('Rename…'));
      await _settle(t);
      await t.enterText(find.byType(TextField).last, 'Offsite');
      await t.tap(find.text('Save'));
      await _settle(t);
      expect(find.text('Offsite'), findsNWidgets(2));

      await t.tap(find.byTooltip('More'));
      await _settle(t);
      await t.tap(find.text('Delete…'));
      await _settle(t);
      await t.tap(find.text('Delete').last);
      await _settle(t);
      expect(find.text('Offsite'), findsNothing);
      expect(find.byType(DocEditor), findsOneWidget, reason: 'back to the docs');
      expect(await store.list(BoardKinds.board), hasLength(1));
      await _close(t);
    });

    testWidgets('picking a doc closes the mind map; search finds mind maps', (t) async {
      await _open(t, screen: const DocsScreen());
      await t.tap(find.text('Launch plan').first);
      await _settle(t);
      await t.tap(find.text('Spring release ideas'));
      await _settle(t);
      expect(find.byType(BoardPage), findsOneWidget);
      await t.tap(find.text('Launch plan').first);
      await _settle(t);
      expect(find.byType(BoardPage), findsNothing);
      await t.enterText(find.byType(TextField).first, 'spring');
      await _settle(t);
      expect(find.text('Spring release ideas'), findsOneWidget);
      await _close(t);
    });
  });
}
