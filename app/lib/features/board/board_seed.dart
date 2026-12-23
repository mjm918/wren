import 'dart:math' as math;
import 'dart:ui';

import '../../data/record_store.dart';
import 'board_layout.dart';
import 'board_models.dart';

/// The id of the sample board.
const demoBoardId = 'board-ideas';

/// Fills an in-memory store with one sample board.
void seedBoardDemo(MemoryRecordStore store, DateTime now) {
  store.seed(BoardKinds.board, [
    {'id': demoBoardId, 'title': 'Spring release ideas', 'createdAt': now.subtract(const Duration(days: 1)).millisecondsSinceEpoch, 'createdBy': 'mei'},
  ]);
  store.seed(BoardKinds.item, demoBoardItems());
}

List<Map<String, dynamic>> demoBoardItems([String board = demoBoardId]) {
  final out = <Map<String, dynamic>>[];
  var z = 0;
  void add(String id, String type, Map<String, dynamic> rest) => out.add({'id': id, 'board': board, 'type': type, 'z': z++, ...rest});
  void topic(String id, String text, String parent, int order, {int? color, int side = 1}) =>
      add(id, 'topic', {'text': text, 'parent': parent, 'order': order, 'side': side, 'color': ?color, 'x': 0, 'y': 0});

  add('t', 'topic', {'text': 'Spring release', 'x': 0, 'y': 0});
  topic('t1', 'Website', 't', 0, color: BoardColor.blue);
  topic('t11', 'New price table', 't1', 0);
  topic('t12', 'One short film', 't1', 1);
  topic('t13', 'Page for schools', 't1', 2);
  topic('t2', 'First ten minutes', 't', 1, color: BoardColor.green);
  topic('t21', 'Fewer steps to sign in', 't2', 0);
  topic('t22', 'A sample team to try', 't2', 1);
  topic('t3', 'Tell people', 't', 0, color: BoardColor.peach, side: -1);
  topic('t31', 'Mail to old users', 't3', 0);
  topic('t32', 'Posts by the team', 't3', 1);
  topic('t4', 'Risks', 't', 1, color: BoardColor.purple, side: -1);
  topic('t41', 'Store review takes a week', 't4', 0);
  topic('t42', 'Film is not ready', 't4', 1);

  add('n1', 'note', {'text': 'Ask three schools before we write the page', 'x': 480, 'y': -170, 'w': 168, 'h': 132, 'color': BoardColor.yellow});
  add('n2', 'note', {'text': 'Daniel knows someone at the store', 'x': -430, 'y': 130, 'w': 168, 'h': 120, 'color': BoardColor.purple});
  add('a1', 'arrow', {'from': 'n1', 'to': 't13', 'x1': 480, 'y1': -100, 'x2': 380, 'y2': -40, 'color': BoardColor.grey});
  add('b1', 'box', {'text': 'Must be done by 14 March', 'x': -70, 'y': 190, 'w': 236, 'h': 60, 'color': BoardColor.grey});
  add('p1', 'pen', {
    ...penData([for (var i = 0; i <= 40; i++) Offset(-44 + i * 4.6, 262 + math.sin(i / 2.6) * 3.2 - i * .06)]),
    'color': BoardColor.peach,
  });
  return out;
}
