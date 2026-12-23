import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:uuid/uuid.dart';

import '../../data/record_store.dart';
import 'board_layout.dart';
import 'board_link.dart';
import 'board_models.dart';

/// Someone else on this board right now.
@immutable
class BoardPeer {
  const BoardPeer({required this.from, required this.name, this.cursor, this.picked = const {}, this.editing, this.drafts = const {}, required this.heardAt, this.n = 0});
  final String from, name;

  /// Where their pointer is on the board. Null: not on the board.
  final Offset? cursor;
  final Set<String> picked;

  /// The thing they are writing in.
  final String? editing;

  /// What they are changing right now and did not finish.
  final Map<String, BoardData> drafts;
  final DateTime heardAt;
  final int n;

  String get firstName => name.trim().split(RegExp(r'\s+')).first;
}

/// One step that can be undone: what each thing was, and what I made of it.
class _Step {
  _Step(this.changes);
  final Map<String, (BoardData? before, BoardData? after)> changes;
}

/// An open board: what is on it, what I am doing to it, and what others are
/// doing to it.
///
/// What is shown is made of layers: the saved records, then what others told
/// over the call that the records do not have yet, then my own writes on
/// their way, then what others are dragging right now, then what I am.
class BoardController extends ChangeNotifier {
  BoardController({required this.store, required this.boardId, required this.sizeOf, required this.now, BoardLink? link}) {
    _sub = store.watch(BoardKinds.item).listen(_onRecords, onError: (Object _) {});
    this.link = link;
  }

  final RecordStore store;
  final String boardId;
  final BoardSizeOf sizeOf;
  final DateTime Function() now;
  static const _uuid = Uuid();

  late final StreamSubscription<List<Record>> _sub;
  final _saved = <String, BoardData>{};
  final _savedAt = <String, int>{};
  final _told = <String, ({BoardData? data, int? savedAt, DateTime at})>{};
  final _mine = <String, BoardData?>{};
  final _draft = <String, BoardData>{};
  final _undo = <_Step>[], _redo = <_Step>[];
  bool _closed = false;

  /// True once the saved things have arrived.
  bool ready = false;

  /// True while a change could not be saved yet. It is tried again.
  bool unsaved = false;

  Set<String> _picked = {};
  String? _editing;

  /// The colour used last, for each type of thing.
  final lastColor = <BoardItemType, int>{BoardItemType.note: BoardColor.yellow, BoardItemType.pen: BoardColor.blue, BoardItemType.arrow: BoardColor.grey};

  // ---------------------------------------------------------------- reading

  void _onRecords(List<Record> records) {
    final seen = <String>{};
    var changed = !ready;
    ready = true;
    for (final r in records) {
      if (r.data['board'] != boardId) continue;
      seen.add(r.id);
      if (_savedAt[r.id] == r.updatedAt && sameData(_saved[r.id], r.data)) continue;
      _saved[r.id] = r.data;
      _savedAt[r.id] = r.updatedAt;
      _told.remove(r.id);
      changed = true;
    }
    for (final id in _saved.keys.toSet().difference(seen)) {
      _saved.remove(id);
      _savedAt.remove(id);
      _told.remove(id);
      changed = true;
    }
    if (changed) _changed();
  }

  /// A thing as it is once every finished change is in.
  BoardData? _base(String id) {
    if (_mine.containsKey(id)) return _mine[id];
    final told = _told[id];
    return told != null ? told.data : _saved[id];
  }

  Iterable<String> get _ids => {..._saved.keys, ..._told.keys, ..._mine.keys};

  BoardScene? _scene;

  /// Everything on the board, in its place, as it looks right now.
  BoardScene get scene => _scene ??= BoardScene.of(_shown(), sizeOf: sizeOf);

  List<BoardItem> _shown() {
    final all = <String, BoardData>{
      for (final id in _ids) id: ?_base(id),
    };
    void over(Map<String, BoardData> drafts) {
      for (final e in drafts.entries) {
        final had = all[e.key];
        // A draft of a thing that is not there yet shows it (a pen line
        // being drawn). A draft of a deleted thing does not bring it back.
        if (had != null) {
          all[e.key] = {...had, ...e.value};
        } else if (e.value['type'] != null && !(_mine.containsKey(e.key) && _mine[e.key] == null)) {
          all[e.key] = e.value;
        }
      }
    }

    for (final p in _peers.values) {
      over(p.drafts);
    }
    over(_draft);
    return [
      for (final e in all.entries) ?BoardItem.of(e.key, e.value),
    ];
  }

  BoardItem? item(String id) => scene.items[id];

  void _changed() {
    if (_closed) return;
    _scene = null;
    final here = scene.items;
    if (_picked.any((id) => !here.containsKey(id))) _picked = {for (final id in _picked) if (here.containsKey(id)) id};
    if (_editing != null && !here.containsKey(_editing)) {
      _editing = null;
      _draft.clear();
      _scene = null;
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------- picking

  Set<String> get picked => _picked;
  BoardItem? get onlyPicked => _picked.length == 1 ? item(_picked.first) : null;

  void pick(Iterable<String> ids) {
    final next = {for (final id in ids) if (scene.items.containsKey(id)) id};
    if (setEquals(next, _picked)) return;
    _picked = next;
    _tellSoon();
    notifyListeners();
  }

  void pickAll() => pick([for (final i in scene.order) i.id]);

  // ---------------------------------------------------------------- changing

  /// Shows a change that is not finished (a drag, typing). Nothing is saved.
  void draft(Map<String, BoardData> changes) {
    _draft
      ..clear()
      ..addAll(changes);
    _changed();
    _tellSoon();
  }

  void dropDraft() {
    if (_draft.isEmpty) return;
    _draft.clear();
    _changed();
    _tellSoon();
  }

  /// Makes a finished change: shown at once, told over the call, saved, and
  /// added to undo as one step. Null deletes a thing.
  void change(Map<String, BoardData?> after) {
    _draft.clear();
    final step = <String, (BoardData?, BoardData?)>{};
    for (final e in after.entries) {
      final before = _base(e.key), next = e.value == null ? null : _tidy(e.key, e.value!);
      if (sameData(before, next)) continue;
      step[e.key] = (before, next);
    }
    if (step.isNotEmpty) {
      _undo.add(_Step(step));
      if (_undo.length > 200) _undo.removeAt(0);
      _redo.clear();
      _write({for (final e in step.entries) e.key: e.value.$2});
    }
    _changed();
    _tellSoon();
  }

  /// Changes only some fields of one thing.
  void patch(String id, BoardData fields) {
    final now = _base(id);
    if (now != null) change({id: {...now, ...fields}});
  }

  BoardData _tidy(String id, BoardData d) => {
    for (final e in d.entries)
      if (e.value != null && e.key != 'sx' && e.key != 'sy') e.key: e.value,
    'id': id,
    'board': boardId,
  };

  void _write(Map<String, BoardData?> changes) {
    for (final e in changes.entries) {
      _mine[e.key] = e.value;
      _told.remove(e.key);
      unawaited(_save(e.key));
    }
    _send({'t': 'done', 'c': changes});
  }

  final _saving = <String>{};

  Future<void> _save(String id) async {
    if (!_saving.add(id)) return;
    var wait = const Duration(seconds: 2);
    while (_mine.containsKey(id)) {
      final data = _mine[id];
      try {
        data == null ? await store.remove(BoardKinds.item, id) : await store.put(BoardKinds.item, id, data);
        if (!identical(_mine[id], data)) continue;
        _mine.remove(id);
        data == null ? _saved.remove(id) : _saved[id] = data;
        if (data == null) _savedAt.remove(id);
        wait = const Duration(seconds: 2);
        if (unsaved && _mine.isEmpty) {
          unsaved = false;
          if (!_closed) notifyListeners();
        }
      } on Object {
        if (_closed) break;
        if (!unsaved) {
          unsaved = true;
          notifyListeners();
        }
        await Future<void>.delayed(wait);
        if (_closed) break;
        wait = Duration(seconds: math.min(30, wait.inSeconds * 2));
      }
    }
    _saving.remove(id);
  }

  // ---------------------------------------------------------------- undo

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void undo() => _back(_undo, _redo);
  void redo() => _back(_redo, _undo);

  /// Takes back my last step. Only what I changed, and only where nobody
  /// changed it after me: their work stays.
  void _back(List<_Step> from, List<_Step> to) {
    _draft.clear();
    _editing = null;
    while (from.isNotEmpty) {
      final step = from.removeLast();
      final done = <String, (BoardData?, BoardData?)>{};
      for (final e in step.changes.entries) {
        final (before, after) = e.value;
        final now = _base(e.key), next = _restored(now, after, before);
        if (!sameData(now, next)) done[e.key] = (now, next);
      }
      if (done.isEmpty) continue;
      to.add(_Step(done));
      _write({for (final e in done.entries) e.key: e.value.$2});
      _picked = {for (final e in done.entries) if (e.value.$2 != null) e.key};
      break;
    }
    _changed();
    _tellSoon();
  }

  static BoardData? _restored(BoardData? now, BoardData? mine, BoardData? old) {
    // I made it: it goes away, unless someone else worked on it since.
    if (old == null) return sameData(now, mine) ? null : now;
    // I deleted it: it comes back.
    if (mine == null) return now ?? old;
    // Someone else deleted it.
    if (now == null) return null;
    final out = {...now};
    for (final k in {...mine.keys, ...old.keys}) {
      if (sameValue(mine[k], old[k]) || !sameValue(now[k], mine[k])) continue;
      old[k] == null ? out.remove(k) : out[k] = old[k];
    }
    return out;
  }

  // ---------------------------------------------------------------- adding

  double get _top => scene.items.values.fold(0.0, (a, i) => math.max(a, i.z)) + 1;

  /// Adds one thing and picks it. Returns its id.
  String add(BoardItemType type, BoardData fields, {bool edit = false}) {
    final id = _uuid.v4();
    change({id: {'type': type.name, 'z': _top, ...fields}});
    _picked = {id};
    if (edit) startEdit(id);
    _changed();
    return id;
  }

  /// A new mind map with its middle topic at [at].
  String addTopic(Offset at, {String text = '', bool edit = true}) {
    final size = sizeOf(BoardItem.of('', {'type': 'topic', 'text': text})!, 0);
    return add(BoardItemType.topic, {'text': text, 'x': _r(at.dx - size.width / 2), 'y': _r(at.dy - size.height / 2)}, edit: edit);
  }

  /// A new branch under [parent].
  String? addChild(String parent, {String text = '', bool edit = true}) => _addUnder(parent, text: text, edit: edit);

  /// A new branch right below [id]. The middle topic gets a branch instead.
  String? addSibling(String id, {String text = '', bool edit = true}) {
    final t = scene.topics[id];
    if (t == null) return null;
    return t.parent == null ? addChild(id, text: text, edit: edit) : _addUnder(t.parent!.id, after: t, text: text, edit: edit);
  }

  String? _addUnder(String parent, {TopicPlace? after, required String text, required bool edit}) {
    final p = scene.topics[parent];
    if (p == null) return null;
    final right = p.on(1).length, left = p.on(-1).length;
    // Branches fill the right side first, then the left, then in turn.
    final side = p.depth > 0 ? p.side : (after?.side ?? (right < 4 || right <= left ? 1 : -1));
    final kids = p.on(side), at = after == null ? -1 : kids.indexOf(after);
    final order = after == null
        ? orderBetween(kids.lastOrNull?.item.order, null)
        : orderBetween(after.item.order, at + 1 < kids.length ? kids[at + 1].item.order : null);
    final id = _uuid.v4();
    final fields = <String, dynamic>{
      'type': 'topic', 'text': text, 'parent': parent, 'side': side, 'order': order, 'z': _top,
      // Its place if the topic above is ever gone.
      'x': _r(side > 0 ? p.rect.right + topicGapNear : p.rect.left - topicGapNear - 60), 'y': _r(p.rect.top),
      if (p.depth == 0) 'color': _branchColor(p),
    };
    change({
      if (p.item.folded) parent: {..._base(parent)!, 'folded': false},
      id: fields,
    });
    _picked = {id};
    if (edit) startEdit(id);
    _changed();
    return id;
  }

  /// The branch colour used least on this mind map.
  int _branchColor(TopicPlace root) {
    int used(int c) => root.children.where((k) => k.color == c).length;
    return BoardColor.branches.reduce((a, b) => used(b) < used(a) ? b : a);
  }

  static double _r(double v) => (v * 10).roundToDouble() / 10;

  // ---------------------------------------------------------------- writing

  String? get editing => _editing;

  void startEdit(String id, {String? text}) {
    final i = item(id);
    if (i == null || !i.hasText) return;
    _editing = id;
    _picked = {id};
    if (text != null) _draft[id] = {'text': text};
    _changed();
    _tellSoon();
  }

  void editText(String text) {
    final id = _editing;
    if (id == null) return;
    draft({id: {'text': text}});
  }

  /// Keeps what was written. A text with no words goes away again.
  void endEdit() {
    final id = _editing;
    if (id == null) return;
    _editing = null;
    final written = _draft.remove(id)?['text'] as String?;
    final was = _base(id);
    if (was == null) {
      _changed();
      return;
    }
    final text = (written ?? was['text'] as String? ?? '').trimRight();
    final gone = text.isEmpty && was['type'] == BoardItemType.text.name;
    final after = gone ? null : {...was, 'text': text};
    // The words of a thing I just made are one step with making it.
    final last = _undo.lastOrNull?.changes[id];
    if (last != null && last.$1 == null && sameData(last.$2, was)) {
      if (gone) {
        _undo.removeLast();
        _write({id: null});
      } else if (!sameData(was, after)) {
        final next = _tidy(id, after!);
        _undo.last.changes[id] = (null, next);
        _write({id: next});
      }
      _changed();
      _tellSoon();
      return;
    }
    change({id: after});
  }

  // ---------------------------------------------------------------- moving

  /// Drags [ids] by [by]: things and middle topics move, branches float.
  Map<String, BoardData> moved(Iterable<String> ids, Offset by) {
    final out = <String, BoardData>{};
    for (final id in movable(ids)) {
      final i = item(id)!, d = _base(id);
      if (d == null) continue;
      final at = BoardItem.of(id, d)!;
      if (i.type == BoardItemType.arrow) {
        out[id] = {
          if (at.from == null) ...{'x1': _r(at.start.dx + by.dx), 'y1': _r(at.start.dy + by.dy)},
          if (at.to == null) ...{'x2': _r(at.end.dx + by.dx), 'y2': _r(at.end.dy + by.dy)},
        };
      } else if (scene.topics[id]?.parent != null) {
        out[id] = {'sx': by.dx, 'sy': by.dy};
      } else {
        out[id] = {'x': _r(at.x + by.dx), 'y': _r(at.y + by.dy)};
      }
    }
    return out;
  }

  /// Without branches whose topic above is picked too: they move with it.
  Set<String> movable(Iterable<String> ids) {
    final all = ids.toSet(), topics = scene.topics;
    bool inside(String id) {
      for (var p = topics[id]?.parent; p != null; p = p.parent) {
        if (all.contains(p.id)) return true;
      }
      return false;
    }

    return {for (final id in all) if (scene.items.containsKey(id) && !inside(id)) id};
  }

  /// Lets go of a drag: saves the new places. A branch lands under the topic
  /// it is near, or becomes a mind map of its own.
  void finishMove(Iterable<String> ids, Offset by) {
    final after = <String, BoardData?>{};
    for (final e in moved(ids, by).entries) {
      final was = _base(e.key)!, t = scene.topics[e.key];
      if (t?.parent == null) {
        after[e.key] = {...was, ...e.value};
        continue;
      }
      final drop = scene.dropFor(e.key, t!.rect);
      after[e.key] = drop == null
          ? {...was, 'parent': null, 'x': _r(t.rect.left), 'y': _r(t.rect.top), 'color': t.color}
          : {
              ...was, 'parent': drop.parent, 'side': drop.side, 'order': drop.order, //
              if (scene.topics[drop.parent]!.depth == 0) 'color': was['color'] ?? t.color else if (scene.topics[drop.parent]!.depth > 0 && t.depth == 1) 'color': null,
            };
    }
    change(after);
  }

  void nudge(Offset by) => change({for (final e in moved(_picked, by).entries) if (!e.value.containsKey('sx')) e.key: {..._base(e.key)!, ...e.value}});

  // ---------------------------------------------------------------- other changes

  /// Every branch under the picked topics too.
  Set<String> _withBranches(Iterable<String> ids) => {
    for (final id in ids) ...[id, ...?scene.topics[id]?.below.map((t) => t.id)],
  };

  void deletePicked() {
    if (_picked.isEmpty) return;
    final gone = _withBranches(_picked);
    // After deleting a branch its neighbour is picked, to go on with the keys.
    String? near;
    if (_picked.length == 1) {
      final t = scene.topics[_picked.first];
      if (t?.parent != null) {
        final peers = t!.parent!.on(t.side), at = peers.indexOf(t);
        near = at + 1 < peers.length ? peers[at + 1].id : (at > 0 ? peers[at - 1].id : t.parent!.id);
      }
    }
    for (final i in scene.items.values) {
      if (i.type == BoardItemType.arrow && (gone.contains(i.from) || gone.contains(i.to))) gone.add(i.id);
    }
    change({for (final id in gone) id: null});
    _picked = {?near};
    _changed();
  }

  void setColor(int color) {
    final after = <String, BoardData?>{};
    for (final id in _picked) {
      final d = _base(id), i = item(id);
      if (d == null || i == null) continue;
      if (i.type != BoardItemType.topic) lastColor[i.type] = color;
      after[id] = {...d, 'color': color};
    }
    change(after);
  }

  void fold(String id) {
    final t = scene.topics[id];
    if (t != null && t.children.isNotEmpty) patch(id, {'folded': !t.item.folded});
  }

  // ---------------------------------------------------------------- copying

  /// The copied things. Shared by all boards, so a copy can go to another one.
  static List<(String, BoardData)> _copied = const [];

  /// The words that were put on the computer's clipboard with the copy.
  static String copiedText = '';

  /// Copies what is picked. Returns its words, for the computer's clipboard.
  String copy() {
    final ids = _withBranches(_picked);
    _copied = [
      for (final i in scene.items.values)
        if (ids.contains(i.id))
          (
            i.id,
            {
              ..._base(i.id) ?? i.data,
              if (scene.topics[i.id] case final t? when !_picked.contains(t.parent?.id) && !ids.contains(t.parent?.id)) ...{
                'x': t.rect.left, 'y': t.rect.top, 'color': t.color, 'was': t.parent?.id, //
              },
              if (scene.arrows[i.id] case final a?) ...{'x1': a.a.dx, 'y1': a.a.dy, 'x2': a.b.dx, 'y2': a.b.dy},
            },
          ),
    ];
    final lines = <String>[];
    void topic(TopicPlace t, int depth) {
      lines.add('${'  ' * depth}${t.item.text}');
      for (final c in t.children) {
        topic(c, depth + 1);
      }
    }

    for (final id in movable(_picked)) {
      final t = scene.topics[id];
      t != null ? topic(t, 0) : (item(id)!.text.isEmpty ? null : lines.add(item(id)!.text));
    }
    return copiedText = lines.join('\n');
  }

  bool get canPaste => _copied.isNotEmpty;

  /// Where the copied things would land with a plain paste.
  Rect? get pasteBounds => BoardScene.of([for (final (id, d) in _copied) ?BoardItem.of(id, d)], sizeOf: sizeOf).bounds()?.shift(const Offset(28, 28));

  /// Makes branches under [parent] from lines of text. Lines that start
  /// further in go under the line above.
  void addLines(String parent, String text) {
    final p = scene.topics[parent];
    if (p == null) return;
    final after = <String, BoardData?>{};
    final above = <(int, String)>[];
    final order = <String, double>{};
    var z = _top;
    for (final line in text.split(RegExp(r'[\r\n]+')).take(300)) {
      final words = line.trim().replaceFirst(RegExp(r'^([-*•]|\d+[.)])\s+'), '');
      if (words.isEmpty) continue;
      final deep = line.length - line.trimLeft().length;
      while (above.isNotEmpty && above.last.$1 >= deep) {
        above.removeLast();
      }
      final under = above.isEmpty ? parent : above.last.$2, id = _uuid.v4();
      final side = p.depth == 0 ? 1 : p.side;
      order[under] = orderBetween(order[under] ?? (under == parent ? p.on(side).lastOrNull?.item.order : null), null);
      after[id] = {
        'type': 'topic', 'text': words.length > 500 ? words.substring(0, 500) : words, 'parent': under, 'side': side, 'order': order[under], 'z': z++, 'x': _r(p.rect.right + 60), 'y': _r(p.rect.top), //
        if (under == parent && p.depth == 0) 'color': BoardColor.branches[(p.children.length + order.length + after.length) % BoardColor.branches.length],
      };
      above.add((deep, id));
    }
    if (after.isEmpty) return;
    if (p.item.folded) after[parent] = {..._base(parent)!, 'folded': false};
    change(after);
  }

  /// Puts the copied things on this board. [at]: their middle. With one topic
  /// picked, copied branches go under it.
  void paste({Offset? at}) {
    if (_copied.isEmpty) return;
    final ids = {for (final (id, _) in _copied) id: _uuid.v4()};
    var by = const Offset(28, 28);
    if (at != null) {
      final there = BoardScene.of([for (final (id, d) in _copied) ?BoardItem.of(id, d)], sizeOf: sizeOf).bounds();
      if (there != null) by = at - there.center;
    }
    final onto = _picked.length == 1 ? scene.topics[_picked.first] : null;
    final after = <String, BoardData?>{};
    final heads = <String>{};
    var z = _top, order = orderBetween(onto?.on(onto.depth == 0 ? 1 : onto.side).lastOrNull?.item.order, null);
    for (final (id, d) in _copied) {
      final n = {...d, 'z': z++}..remove('was');
      double at0(String k) => switch (d[k]) { final num v => v.toDouble(), _ => 0 };
      if (d['type'] == BoardItemType.topic.name) {
        final parent = ids[d['parent']];
        if (parent != null) {
          n['parent'] = parent;
        } else if (onto != null && at == null) {
          n
            ..['parent'] = onto.id
            ..['side'] = onto.side
            ..['order'] = order++;
          if (onto.depth > 0) n['color'] = null;
        } else {
          n.remove('parent');
        }
      }
      if (d['type'] == BoardItemType.arrow.name) {
        n
          ..['from'] = ids[d['from']]
          ..['to'] = ids[d['to']]
          ..['x1'] = _r(at0('x1') + by.dx)
          ..['y1'] = _r(at0('y1') + by.dy)
          ..['x2'] = _r(at0('x2') + by.dx)
          ..['y2'] = _r(at0('y2') + by.dy);
      } else {
        n
          ..['x'] = _r(at0('x') + by.dx)
          ..['y'] = _r(at0('y') + by.dy);
      }
      if (ids[d['parent']] == null) heads.add(ids[id]!);
      after[ids[id]!] = n;
    }
    change(after);
    _picked = heads;
    _changed();
  }

  /// Makes a copy next to what is picked. A branch is copied beside itself.
  void duplicate() {
    if (_picked.isEmpty) return;
    final had = _copied, text = copiedText;
    copy();
    final was = _copied.map((c) => c.$2['was']).whereType<String>().toSet();
    if (was.length == 1 && scene.topics.containsKey(was.single)) _picked = was;
    if (was.isEmpty) _picked = {};
    paste();
    _copied = had;
    copiedText = text;
  }

  @visibleForTesting
  static void forgetCopy() {
    _copied = const [];
    copiedText = '';
  }

  // ---------------------------------------------------------------- the call

  BoardLink? _link;
  StreamSubscription<BoardMessage>? _linkSub;
  Timer? _tick, _sweep;
  Offset? _cursor;
  bool _toTell = false;
  int _n = 0;
  final _peers = <String, BoardPeer>{};

  /// Goes up when only pointers or picks of others moved, so the board itself
  /// is not drawn again.
  final peersMoved = ValueNotifier<int>(0);

  /// The others on this board, while a call joins us.
  List<BoardPeer> get peers => _peers.values.toList(growable: false);

  static const _every = Duration(milliseconds: 50), _idle = Duration(seconds: 20);

  set link(BoardLink? link) {
    if (identical(link, _link)) return;
    unawaited(_linkSub?.cancel());
    _sweep?.cancel();
    _tick?.cancel();
    _tick = null;
    _link = link;
    if (_peers.isNotEmpty) {
      _peers.clear();
      _changed();
    }
    if (link == null) return;
    _linkSub = link.messages.listen(_onMessage, onError: (Object _) {});
    _sweep = Timer.periodic(const Duration(seconds: 5), (_) => _forgetQuiet());
    // Asks who else is here, so their cursors and changes show at once.
    _send({'t': 'hi'});
    _tellSoon();
  }

  /// My pointer is at [at] on the board, or left it.
  void pointAt(Offset? at) {
    if (at == _cursor) return;
    _cursor = at;
    _tellSoon();
  }

  void _send(BoardData data, {bool fast = false}) {
    final link = _link;
    if (link == null) return;
    // Each message has a rising number, so a late one is not used.
    _n = math.max(_n + 1, now().millisecondsSinceEpoch);
    unawaited(link.send({...data, 'b': boardId, 'n': _n}, fast: fast).catchError((Object _) {}));
  }

  /// Tells the others what I am doing now, about 20 times a second at most.
  void _tellSoon() {
    if (_link == null || _closed) return;
    _toTell = true;
    if (_tick == null) _tell();
  }

  void _tell() {
    _tick = null;
    if (!_toTell || _closed) return;
    _toTell = false;
    final state = <String, dynamic>{
      't': 'now',
      if (_cursor case final c?) ...{'x': _r(c.dx), 'y': _r(c.dy)},
      if (_picked.isNotEmpty) 's': _picked.take(100).toList(),
      'e': ?_editing,
      if (_draft.isNotEmpty) 'c': _draft,
    };
    // A long pen line is too big for the quick way, and is sent less often.
    final big = _draft.isNotEmpty && jsonEncode(state).length > 1100;
    _send(state, fast: !big);
    _tick = Timer(big ? _every * 3 : _every, _tell);
  }

  void _onMessage(BoardMessage m) {
    final d = m.data;
    if (_closed || d['b'] != boardId) return;
    final n = d['n'] is int ? d['n'] as int : 0;
    final had = _peers[m.from];
    switch (d['t']) {
      case 'hi':
        _tellSoon();
      case 'bye':
        if (_peers.remove(m.from) == null) return;
        peersMoved.value++;
        _changed();
      case 'done':
        final c = d['c'];
        if (c is! Map) return;
        for (final e in c.entries.take(5000)) {
          final id = e.key;
          if (id is! String || id.length > 200) continue;
          _onDone(id, e.value is Map ? cleanItem(e.value as Map) : null);
        }
        // Finished: what they were dragging is in the change now.
        if (had != null) {
          _peers[m.from] = BoardPeer(from: m.from, name: m.name, cursor: had.cursor, picked: had.picked, editing: had.editing, heardAt: now(), n: math.max(n, had.n));
        }
        _changed();
      case 'now':
        if (had != null && n <= had.n) return;
        final x = d['x'], y = d['y'], s = d['s'], c = d['c'];
        _peers[m.from] = BoardPeer(
          from: m.from,
          name: m.name,
          cursor: x is num && y is num && x.isFinite && y.isFinite ? Offset(x.toDouble(), y.toDouble()) : null,
          picked: s is List ? s.whereType<String>().take(100).toSet() : const {},
          editing: d['e'] is String ? d['e'] as String : null,
          drafts: c is Map ? {for (final e in c.entries.take(500)) if (e.key is String && e.value is Map) e.key as String: cleanItem(e.value as Map)} : const {},
          heardAt: now(),
          n: n,
        );
        if (c is Map || (had?.drafts.isNotEmpty ?? false)) {
          _changed();
        } else {
          peersMoved.value++;
        }
    }
  }

  /// Someone finished a change. It is shown until the records have it.
  void _onDone(String id, BoardData? data) {
    if (data != null && (data['type'] == null || BoardItem.of(id, data) == null)) return;
    if (data != null) data.addAll({'id': id, 'board': boardId});
    if (_mine.containsKey(id)) return; // My own write is on its way and newer.
    if (sameData(_saved[id], data)) {
      _told.remove(id);
    } else {
      _told[id] = (data: data, savedAt: _savedAt[id], at: now());
    }
  }

  /// People who went quiet: their cursor and unfinished drags go away.
  void _forgetQuiet() {
    final t = now();
    final before = _peers.length + _told.length;
    _peers.removeWhere((_, p) => t.difference(p.heardAt) > _idle);
    // Told over the call but never saved (their computer went offline).
    _told.removeWhere((_, v) => t.difference(v.at) > const Duration(minutes: 2));
    if (_peers.length + _told.length != before) {
      peersMoved.value++;
      _changed();
    }
    // Tells the others I am still here.
    if (_cursor != null) _tellSoon();
  }

  @override
  void dispose() {
    endEdit();
    _send({'t': 'bye'});
    _closed = true;
    _tick?.cancel();
    _sweep?.cancel();
    unawaited(_linkSub?.cancel());
    unawaited(_sub.cancel());
    peersMoved.dispose();
    super.dispose();
  }
}
