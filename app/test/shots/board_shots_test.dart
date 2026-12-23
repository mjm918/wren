// Mind maps, drawn to PNG files. See shot_helper.dart.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/board/board_models.dart';
import 'package:wren/features/board/board_seed.dart';
import 'package:wren/features/board/board_state.dart';
import 'package:wren/features/board/board_view.dart';
import 'package:wren/features/docs/docs_screen.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

import '../support/fake_board_link.dart';
import 'shot_helper.dart';

final _now = DateTime(2026, 3, 5, 10, 42);

List<Override> _over({String? open = demoBoardId, bool empty = false}) {
  final store = MemoryRecordStore(me: 'aina', clock: () => _now.millisecondsSinceEpoch);
  if (empty) {
    store.seed(BoardKinds.board, [{'id': 'e', 'title': 'Team offsite', 'createdAt': _now.millisecondsSinceEpoch}]);
  } else {
    seedBoardDemo(store, _now);
  }
  return [
    clockProvider.overrideWithValue(() => _now),
    boardStoreProvider.overrideWithValue(store),
    if (open != null) selectedBoardProvider.overrideWith(() => Val<String?>(open)),
  ];
}

Future<void> _wait(WidgetTester t, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

BoardViewState _view(WidgetTester t) => t.state<BoardViewState>(find.byType(BoardView));

Future<void> _click(WidgetTester t, String id) async {
  final v = _view(t), box = t.getTopLeft(find.byType(BoardView));
  await t.tapAt(box + v.camera.toScreen(v.board.scene.rects[id]!.center), kind: PointerDeviceKind.mouse);
  await _wait(t);
}

void main() => shotGroup(() {
      for (final dark in [true, false]) {
        final look = dark ? 'dark' : 'light';
        testWidgets('docs $look', (t) => shotScreen(t, 'docs-$look', dark: dark, section: Section.docs, screen: const DocsScreen(), overrides: _over(), act: (t) => _click(t, 't2')));
        testWidgets('small $look', (t) => shotScreen(t, 'small-$look', dark: dark, section: Section.docs, size: const Size(1080, 680), screen: const DocsScreen(), overrides: _over(), act: (t) => _click(t, 'n1')));
        testWidgets('call $look', (t) {
          final call = FakeBoardCall();
          final mei = call.join('@mei:x', 'Mei Tanaka'), ravi = call.join('@ravi:x', 'Ravi Shah');
          return shotScreen(t, 'call-$look', dark: dark, bare: true, size: const Size(1200, 760), screen: BoardView(boardId: demoBoardId, link: call.join('@aina:x', 'Aina')), overrides: _over(), act: (t) async {
            await mei.send({'t': 'now', 'b': demoBoardId, 'n': 1, 'x': 430.0, 'y': 60.0, 's': ['t22'], 'e': 't22', 'c': {'t22': {'text': 'A sample team to try, with real chats'}}});
            await ravi.send({'t': 'now', 'b': demoBoardId, 'n': 1, 'x': -470.0, 'y': 190.0, 's': ['n2'], 'c': {'n2': {'x': -560.0, 'y': 120.0}}});
            await _wait(t);
            await t.tap(find.bySemanticsLabel('Pen'));
          });
        });
      }
      testWidgets('empty', (t) => shotScreen(t, 'empty-light', dark: false, section: Section.docs, screen: const DocsScreen(), overrides: _over(open: 'e', empty: true)));
      testWidgets('writing', (t) => shotScreen(t, 'writing-dark', dark: true, section: Section.docs, screen: const DocsScreen(), overrides: _over(), act: (t) async {
            await _click(t, 't12');
            await t.sendKeyEvent(LogicalKeyboardKey.enter);
            await _wait(t);
            await t.enterText(find.byType(TextField).last, 'Three short films, one for each kind of team');
          }));
      testWidgets('narrow', (t) => shotScreen(t, 'narrow-dark', dark: true, bare: true, size: const Size(460, 620), screen: const BoardView(boardId: demoBoardId), overrides: _over(), act: (t) => _click(t, 't')));
      testWidgets('many', (t) => shotScreen(t, 'many-light', dark: false, bare: true, size: const Size(1200, 760), screen: const BoardView(boardId: demoBoardId), overrides: _over(), act: (t) async {
            final v = _view(t);
            v.board.fold('t1');
            await _wait(t);
            v.board.pick(['a1', 'p1', 'b1', 't4', 'n2']);
          }));
    });
