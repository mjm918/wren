import 'dart:async';
import 'dart:math' show Random;

import 'package:uuid/uuid.dart';

import '../../data/record_store.dart';
import 'board_models.dart';

/// Making, naming, finding and deleting mind maps. What is on an open board
/// is handled by the `BoardController`.
class BoardRepository {
  BoardRepository(this.store, {required this.clock});

  final RecordStore store;

  /// The time now. Never read the system clock in here.
  final DateTime Function() clock;
  static const _uuid = Uuid();

  /// Every board I can see, newest change first.
  Stream<List<Board>> watchBoards() {
    late final StreamController<List<Board>> out;
    List<Record>? boards, items;
    final subs = <StreamSubscription<List<Record>>>[];
    void send() {
      if (boards != null && items != null && !out.isClosed) out.add(_boards(boards!, items!));
    }

    out = StreamController<List<Board>>(
      onListen: () {
        subs
          ..add(store.watch(BoardKinds.board).listen((r) {
            boards = r;
            send();
          }, onError: out.addError))
          ..add(store.watch(BoardKinds.item).listen((r) {
            items = r;
            send();
          }, onError: out.addError));
      },
      onCancel: () {
        for (final s in subs) {
          unawaited(s.cancel());
        }
      },
    );
    return out.stream;
  }

  Future<List<Board>> boards() async => _boards(await store.list(BoardKinds.board), await store.list(BoardKinds.item));

  /// The time of a board is the time of the newest thing on it. The board's
  /// own record is only written when it is renamed, so drawing on it never
  /// undoes someone's new name.
  static List<Board> _boards(List<Record> boards, List<Record> items) {
    final newest = <String, int>{}, count = <String, int>{};
    for (final i in items) {
      final b = i.data['board'];
      if (b is! String) continue;
      count[b] = (count[b] ?? 0) + 1;
      if (i.updatedAt > (newest[b] ?? 0)) newest[b] = i.updatedAt;
    }
    DateTime time(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);
    return [
      for (final r in boards)
        Board(
          id: r.id,
          title: r.data['title'] is String ? r.data['title'] as String : '',
          createdAt: time(r.data['createdAt'] is int ? r.data['createdAt'] as int : r.updatedAt),
          createdBy: r.data['createdBy'] is String ? r.data['createdBy'] as String : '',
          updatedAt: time((newest[r.id] ?? 0) > r.updatedAt ? newest[r.id]! : r.updatedAt),
          things: count[r.id] ?? 0,
          secret: r.data['live'] is String ? r.data['live'] as String : '',
        ),
    ]..sort((a, b) {
        final t = b.updatedAt.compareTo(a.updatedAt);
        return t != 0 ? t : a.id.compareTo(b.id);
      });
  }

  /// Makes a board with one topic in the middle to start from. It is private
  /// until it is shared.
  Future<Board> createBoard({String title = ''}) async {
    final now = clock(), id = _uuid.v4(), name = title.trim();
    final random = Random.secure();
    final secret = [for (var i = 0; i < 32; i++) random.nextInt(16).toRadixString(16)].join();
    // The board first: the things on it go where the board is.
    await store.put(BoardKinds.board, id, {'id': id, 'title': name, 'createdAt': now.millisecondsSinceEpoch, 'createdBy': store.me, 'live': secret});
    final topic = _uuid.v4();
    await store.put(BoardKinds.item, topic, {'id': topic, 'board': id, 'type': BoardItemType.topic.name, 'text': name.isEmpty ? 'Main idea' : name, 'x': 0, 'y': 0, 'z': 0});
    return Board(id: id, title: name, createdAt: now, updatedAt: now, createdBy: store.me, things: 1, secret: secret);
  }

  Future<void> renameBoard(String id, String title) async {
    for (final r in await store.list(BoardKinds.board)) {
      if (r.id == id) await store.put(BoardKinds.board, id, {...r.data, 'title': title.trim()});
    }
  }

  /// Removes the board and everything on it, for everyone.
  Future<void> deleteBoard(String id) async {
    final things = [for (final r in await store.list(BoardKinds.item)) if (r.data['board'] == id) r.id];
    await Future.wait([for (final t in things) store.remove(BoardKinds.item, t)]);
    await store.remove(BoardKinds.board, id);
  }

  /// Boards whose name holds every word of [query].
  static List<Board> search(List<Board> boards, String query) {
    final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    return [for (final b in boards) if (words.every(b.shownTitle.toLowerCase().contains)) b];
  }
}
