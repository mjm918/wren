import 'dart:ui' show Offset;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

/// What is saved about one thing.
typedef BoardData = Map<String, dynamic>;

/// Record kinds used by mind maps.
abstract final class BoardKinds {
  static const board = 'board';

  /// One thing on a board: a topic, a note, an arrow... Each has a record of
  /// its own, so two people changing two things never overwrite each other.
  static const item = 'board_item';
}

/// A mind map in the list. What is on it lives in `board_item` records.
@immutable
class Board {
  const Board({required this.id, required this.title, required this.createdAt, required this.updatedAt, this.createdBy = '', this.things = 0, this.secret = ''});

  final String id;
  final String title;
  final DateTime createdAt;

  /// The newest change to the board or to anything on it.
  final DateTime updatedAt;
  final String createdBy;

  /// How many things are on it.
  final int things;

  /// Seals the quick messages about it in a call. Only people the mind map
  /// is shared with have it.
  final String secret;

  String get shownTitle => title.trim().isEmpty ? 'Untitled mind map' : title.trim();
}

enum BoardItemType { topic, note, text, box, ellipse, arrow, pen }

/// The colours a thing can have. The board keeps the number, the look decides
/// the real colour for light and dark.
abstract final class BoardColor {
  static const yellow = 0, peach = 1, green = 2, blue = 3, purple = 4, grey = 5;
  static const names = ['Yellow', 'Peach', 'Green', 'Blue', 'Purple', 'Grey'];

  /// Colours given to new branches, one after another.
  static const branches = [blue, green, peach, purple, yellow];
}

/// The longest text one thing can hold, and the most points of a pen line.
/// A record must fit in one encrypted event.
const maxBoardText = 6000;
const maxPenPoints = 1500;
const _far = 1e6;

/// One thing on a board. [data] is what is saved; the getters read it safely,
/// so a broken or newer record can never break the screen.
@immutable
class BoardItem {
  const BoardItem._(this.id, this.type, this.data);

  final String id;
  final BoardItemType type;
  final Map<String, dynamic> data;

  /// Null when this is not something this version knows.
  static BoardItem? of(String id, Map<String, dynamic> data) {
    final type = BoardItemType.values.asNameMap()[data['type']];
    return type == null ? null : BoardItem._(id, type, data);
  }

  double _n(String key, [double otherwise = 0]) {
    final v = data[key];
    return v is num && v.isFinite ? v.toDouble().clamp(-_far, _far) : otherwise;
  }

  String? _id(String key) {
    final v = data[key];
    return v is String && v.isNotEmpty ? v : null;
  }

  double get x => _n('x');
  double get y => _n('y');
  double get w => _n('w').clamp(0, _far);
  double get h => _n('h').clamp(0, _far);
  double get z => _n('z');
  String get text => data['text'] is String ? data['text'] as String : '';
  int? get color {
    final v = data['color'];
    return v is int && v >= 0 && v < BoardColor.names.length ? v : null;
  }

  // Topics.
  String? get parent => _id('parent');
  double get order => _n('order');

  /// 1: right of the middle topic. -1: left of it.
  int get side => _n('side', 1) < 0 ? -1 : 1;
  bool get folded => data['folded'] == true;

  /// While a branch is being dragged: how far it is from its place. Never saved.
  Offset get shift => Offset(_n('sx'), _n('sy'));

  // Arrows. An end that is on a thing follows it; else it is a free point.
  String? get from => _id('from');
  String? get to => _id('to');
  Offset get start => Offset(_n('x1'), _n('y1'));
  Offset get end => Offset(_n('x2'), _n('y2'));

  /// The points of a pen line, in board places.
  List<Offset> get points {
    final raw = data['pts'];
    if (raw is! List) return const [];
    final sx = _n('ow') > 0 ? w / _n('ow') : 1.0, sy = _n('oh') > 0 ? h / _n('oh') : 1.0;
    final out = <Offset>[];
    for (var i = 0; i + 1 < raw.length && out.length < maxPenPoints; i += 2) {
      final a = raw[i], b = raw[i + 1];
      if (a is num && b is num && a.isFinite && b.isFinite) out.add(Offset(x + a * sx, y + b * sy));
    }
    return out;
  }

  /// True for things people can write in.
  bool get hasText => type != BoardItemType.arrow && type != BoardItemType.pen;
  bool get isShape => type == BoardItemType.box || type == BoardItemType.ellipse;
}

/// Same content? A missing field and an empty one count as the same.
bool sameData(Map<String, dynamic>? a, Map<String, dynamic>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  for (final k in {...a.keys, ...b.keys}) {
    if (!sameValue(a[k], b[k])) return false;
  }
  return true;
}

bool sameValue(Object? a, Object? b) => const DeepCollectionEquality().equals(a, b);

const _numbers = {'x', 'y', 'w', 'h', 'z', 'order', 'side', 'sx', 'sy', 'x1', 'y1', 'x2', 'y2', 'ow', 'oh'};
const _ids = {'board', 'type', 'parent', 'from', 'to'};

/// Keeps only fields a board knows, with sane values. Used for what other
/// people's apps send over the call.
Map<String, dynamic> cleanItem(Map<Object?, Object?> raw) {
  final out = <String, dynamic>{};
  for (final MapEntry(:key, :value) in raw.entries) {
    if (key is! String) continue;
    if (value == null) {
      if (_ids.contains(key) || key == 'color' || key == 'folded') out[key] = null;
    } else if (_numbers.contains(key)) {
      if (value is num && value.isFinite) out[key] = value.clamp(-_far, _far);
    } else if (_ids.contains(key)) {
      if (value is String && value.length <= 200) out[key] = value;
    } else if (key == 'text') {
      if (value is String) out[key] = value.length > maxBoardText ? value.substring(0, maxBoardText) : value;
    } else if (key == 'color') {
      if (value is int && value >= 0 && value < BoardColor.names.length) out[key] = value;
    } else if (key == 'folded') {
      if (value is bool) out[key] = value;
    } else if (key == 'pts' && value is List && value.length <= maxPenPoints * 2) {
      if (value.every((v) => v is num && v.isFinite)) out[key] = List<num>.from(value);
    }
  }
  return out;
}
