import 'dart:math' as math;
import 'dart:ui';

import 'board_models.dart';

// Where everything on a board goes. Only numbers in here, no widgets: the
// same things always give the same picture on every device.

/// How big a thing is. Topics grow with their words; [depth] is 0 for the
/// middle topic, 1 for a main branch and so on.
typedef BoardSizeOf = Size Function(BoardItem item, int depth);

/// Space between a topic and its branches, and between branches.
const topicGapNear = 52.0, topicGapFar = 34.0;
const branchGapNear = 18.0, branchGapFar = 8.0;

/// One topic in its place.
class TopicPlace {
  TopicPlace(this.item, this.parent, this.root, this.depth, this.side, this.color);
  final BoardItem item;

  /// The topic above it, or null for the middle one.
  final TopicPlace? parent;
  final String root;
  final int depth;

  /// 1: branches go right. -1: left. The middle topic has both.
  final int side;
  final int? color;

  /// All branches, top to bottom.
  final children = <TopicPlace>[];
  Rect rect = Rect.zero;

  /// False when a topic above it is folded.
  bool shown = true;

  String get id => item.id;
  bool get folded => item.folded && children.isNotEmpty;

  /// Everything under it.
  Iterable<TopicPlace> get below sync* {
    for (final c in children) {
      yield c;
      yield* c.below;
    }
  }

  List<TopicPlace> on(int side) => depth > 0 ? children : [for (final c in children) if (c.side == side) c];
}

/// A board with everything in its place.
class BoardScene {
  BoardScene._(this.items, this.rects, this.topics, this.arrows, this.arrowEnds, this.order);

  final Map<String, BoardItem> items;

  /// Where each thing on show is. Folded topics are not in here.
  final Map<String, Rect> rects;
  final Map<String, TopicPlace> topics;
  final Map<String, ArrowCurve> arrows;

  /// The things each arrow is on right now. Null: a free end.
  final Map<String, (String? from, String? to)> arrowEnds;

  /// Things on show, from the back to the front.
  final List<BoardItem> order;

  /// The box an arrow stops at: room is left for a topic's fold button.
  static Rect? _dock(TopicPlace? t, Rect? r) {
    if (r == null || t == null || t.depth == 0 || t.children.isEmpty) return r;
    return t.side > 0 ? Rect.fromLTRB(r.left, r.top, r.right + 22, r.bottom) : Rect.fromLTRB(r.left - 22, r.top, r.right, r.bottom);
  }

  /// The arrow [i] when things are at [at], which can be between two places.
  ArrowCurve arrowAt(BoardItem i, Map<String, Rect> at) {
    final (from, to) = arrowEnds[i.id]!;
    return ArrowCurve.between(from: _dock(topics[from], at[from]), start: i.start, to: _dock(topics[to], at[to]), end: i.end);
  }

  Iterable<TopicPlace> get roots => topics.values.where((t) => t.parent == null);

  /// The smallest box around everything, or around [ids].
  Rect? bounds([Iterable<String>? ids]) {
    Rect? out;
    for (final id in ids ?? rects.keys) {
      final r = rects[id];
      if (r != null) out = out == null ? r : out.expandToInclude(r);
    }
    return out;
  }

  factory BoardScene.of(Iterable<BoardItem> all, {required BoardSizeOf sizeOf}) {
    final items = {for (final i in all) i.id: i};
    final rects = <String, Rect>{};
    final topics = _placeTopics([for (final i in items.values) if (i.type == BoardItemType.topic) i], sizeOf);
    for (final t in topics.values) {
      if (t.shown) rects[t.id] = t.rect;
    }
    for (final i in items.values) {
      if (i.type == BoardItemType.topic || i.type == BoardItemType.arrow) continue;
      final size = i.type == BoardItemType.pen ? Size(i.w, i.h) : sizeOf(i, 0);
      rects[i.id] = Rect.fromLTWH(i.x, i.y, size.width, size.height);
    }

    // An arrow to a folded topic points at the topic it is folded into.
    String? anchor(String? id) {
      if (id == null) return null;
      TopicPlace? t = topics[id];
      while (t != null && !t.shown) {
        t = t.parent;
      }
      return t?.id ?? (rects.containsKey(id) ? id : null);
    }

    final arrows = <String, ArrowCurve>{};
    final ends = <String, (String?, String?)>{};
    for (final i in items.values) {
      if (i.type != BoardItemType.arrow) continue;
      final on = ends[i.id] = (anchor(i.from), anchor(i.to));
      arrows[i.id] = ArrowCurve.between(from: _dock(topics[on.$1], rects[on.$1]), start: i.start, to: _dock(topics[on.$2], rects[on.$2]), end: i.end);
    }

    for (final a in arrows.entries) {
      rects[a.key] = a.value.bounds;
    }

    int layer(BoardItem i) => switch (i.type) {
      BoardItemType.box || BoardItemType.ellipse => 0,
      BoardItemType.arrow => 2,
      BoardItemType.pen => 3,
      _ => 1,
    };
    final order = [for (final i in items.values) if (rects.containsKey(i.id)) i]
      ..sort((a, b) {
        final l = layer(a) - layer(b);
        if (l != 0) return l;
        final z = a.z.compareTo(b.z);
        return z != 0 ? z : a.id.compareTo(b.id);
      });
    return BoardScene._(items, rects, topics, arrows, ends, order);
  }

  /// The thing under [p]. [reach] is how near to a thin line counts.
  BoardItem? hit(Offset p, {double reach = 6}) {
    for (final i in order.reversed) {
      final r = rects[i.id]!;
      switch (i.type) {
        case BoardItemType.arrow:
          if (r.inflate(reach + 6).contains(p) && nearLine(p, arrows[i.id]!.points(), reach)) return i;
        case BoardItemType.pen:
          if (r.inflate(reach + 2).contains(p) && nearLine(p, i.points, reach + 2)) return i;
        case BoardItemType.ellipse:
          final d = p - r.center;
          if (r.width > 0 && r.height > 0 && math.pow(d.dx / (r.width / 2), 2) + math.pow(d.dy / (r.height / 2), 2) <= 1) return i;
        default:
          if (r.contains(p)) return i;
      }
    }
    return null;
  }

  /// Everything the box [area] touches.
  Set<String> inside(Rect area) => {
    for (final i in order)
      if (switch (i.type) {
        BoardItemType.arrow => arrows[i.id]!.points().any(area.contains),
        BoardItemType.pen => i.points.any(area.contains),
        // A big box is picked when it is all inside, so its content can be
        // picked without it.
        BoardItemType.box || BoardItemType.ellipse => area.contains(rects[i.id]!.topLeft) && area.contains(rects[i.id]!.bottomRight),
        _ => area.overlaps(rects[i.id]!),
      })
        i.id,
  };

  // ---- moving between topics with the arrow keys -------------------------

  /// The topic to go to from [id]. [dx] and [dy] are -1, 0 or 1.
  String? next(String id, {int dx = 0, int dy = 0}) {
    final t = topics[id];
    if (t == null) return null;
    TopicPlace? nearest(Iterable<TopicPlace> list) {
      TopicPlace? best;
      for (final c in list) {
        if (best == null || (c.rect.center.dy - t.rect.center.dy).abs() < (best.rect.center.dy - t.rect.center.dy).abs()) best = c;
      }
      return best;
    }

    if (dx != 0) {
      if (t.parent != null && dx != t.side) return t.parent!.id;
      return t.folded ? null : nearest(t.on(dx))?.id;
    }
    final peers = [
      for (final o in topics.values)
        if (o.shown && o.root == t.root && o.depth == t.depth && o.side == t.side) o,
    ]..sort((a, b) => a.rect.center.dy.compareTo(b.rect.center.dy));
    final at = peers.indexOf(t) + dy;
    return at < 0 || at >= peers.length ? null : peers[at].id;
  }

  // ---- dropping a branch somewhere else ----------------------------------

  /// Where the branch [id] lands when it is let go with its box at [box].
  /// Null: far from every topic, so it becomes a mind map of its own.
  TopicDrop? dropFor(String id, Rect box) {
    final moving = topics[id];
    if (moving == null) return null;
    final own = {id, ...moving.below.map((t) => t.id)};
    TopicDrop? best;
    var bestScore = double.infinity;
    for (final t in topics.values) {
      if (!t.shown || own.contains(t.id)) continue;
      for (final side in t.depth == 0 ? const [1, -1] : [t.side]) {
        final kids = [for (final c in t.folded ? const <TopicPlace>[] : t.on(side)) if (c.id != id) c];
        // On the middle of a topic: into it. Near its top or bottom edge it
        // may as well mean the place between two topics, if there is one.
        final touches = t.rect.inflate(4).contains(box.center);
        final onIt = touches && (t.depth == 0 || (box.center.dy - t.rect.center.dy).abs() <= t.rect.height * .3);
        final gap = side > 0 ? box.left - t.rect.right : t.rect.left - box.right;
        final beside = gap >= -24 && gap <= 150;
        if (!touches && !beside) continue;
        var top = t.rect.top, bottom = t.rect.bottom;
        for (final c in kids) {
          top = math.min(top, c.rect.top);
          bottom = math.max(bottom, c.rect.bottom);
        }
        final off = math.max(0.0, math.max(top - box.center.dy, box.center.dy - bottom));
        if (!touches && off > 44) continue;
        final score = onIt ? -1.0 : (beside && off <= 44 ? gap.abs() + off * 2 : 1000.0);
        if (score >= bestScore) continue;
        bestScore = score;
        final before = onIt || !beside ? kids.length : kids.where((c) => c.rect.center.dy < box.center.dy).length;
        best = TopicDrop(t.id, side, orderBetween(before > 0 ? kids[before - 1].item.order : null, before < kids.length ? kids[before].item.order : null));
      }
    }
    return best;
  }
}

/// A place under [parent], on one side, at one spot between its branches.
class TopicDrop {
  const TopicDrop(this.parent, this.side, this.order);
  final String parent;
  final int side;
  final double order;
}

/// A number between two others, to put something between two neighbours
/// without changing them.
double orderBetween(double? a, double? b) {
  if (a == null && b == null) return 0;
  if (a == null) return b! - 1;
  if (b == null) return a + 1;
  return (a + b) / 2;
}

Map<String, TopicPlace> _placeTopics(List<BoardItem> items, BoardSizeOf sizeOf) {
  final byId = {for (final i in items) i.id: i};
  final kids = <String, List<BoardItem>>{};
  final roots = <BoardItem>[];
  for (final i in items) {
    // The topic above was deleted while someone added to it: nothing is
    // lost, it stands by itself at its last place.
    if (i.parent == null || !byId.containsKey(i.parent)) {
      roots.add(i);
    } else {
      (kids[i.parent!] ??= []).add(i);
    }
  }
  int inOrder(BoardItem a, BoardItem b) {
    final o = a.order.compareTo(b.order);
    return o != 0 ? o : a.id.compareTo(b.id);
  }

  for (final list in kids.values) {
    list.sort(inOrder);
  }
  final out = <String, TopicPlace>{};

  TopicPlace grow(BoardItem item, TopicPlace? parent, bool shown) {
    final depth = parent == null ? 0 : parent.depth + 1;
    final side = depth == 1 ? item.side : (parent?.side ?? 1);
    final place = TopicPlace(item, parent, parent?.root ?? item.id, depth, side, item.color ?? (depth > 1 ? parent!.color : null))..shown = shown;
    out[item.id] = place;
    for (final c in kids[item.id] ?? const <BoardItem>[]) {
      if (!out.containsKey(c.id)) place.children.add(grow(c, place, shown && !item.folded));
    }
    return place;
  }

  final trees = [for (final r in roots) grow(r, null, true)];
  // Two people moved two branches into each other at the same moment: that is
  // a ring with no start. The first by id becomes the start.
  final lost = [for (final i in items) if (!out.containsKey(i.id)) i]..sort((a, b) => a.id.compareTo(b.id));
  for (final i in lost) {
    if (!out.containsKey(i.id)) trees.add(grow(i, null, true));
  }

  final heights = <String, double>{};
  double block(TopicPlace t, Iterable<TopicPlace> children) {
    if (t.folded || children.isEmpty) return t.rect.height;
    final gap = t.depth == 0 ? branchGapNear : branchGapFar;
    var sum = -gap;
    for (final c in children) {
      sum += (heights[c.id] ??= block(c, c.children)) + gap;
    }
    return math.max(t.rect.height, sum);
  }

  void size(TopicPlace t) {
    t.rect = Offset.zero & sizeOf(t.item, t.depth);
    t.children.forEach(size);
  }

  void place(TopicPlace t, int side) {
    final children = t.on(side);
    if (children.isEmpty || t.folded) return;
    final gap = t.depth == 0 ? branchGapNear : branchGapFar;
    final away = t.depth == 0 ? topicGapNear : topicGapFar;
    var total = -gap;
    for (final c in children) {
      total += heights[c.id]! + gap;
    }
    var y = t.rect.center.dy - total / 2;
    for (final c in children) {
      final tall = heights[c.id]!;
      final x = side > 0 ? t.rect.right + away : t.rect.left - away - c.rect.width;
      c.rect = (Offset(x, y + tall / 2 - c.rect.height / 2) + c.item.shift) & c.rect.size;
      place(c, side);
      y += tall + gap;
    }
  }

  for (final t in trees) {
    size(t);
    t.rect = Offset(t.item.x, t.item.y) & t.rect.size;
    for (final side in const [1, -1]) {
      block(t, t.on(side));
      place(t, side);
    }
  }
  return out;
}

/// The curve of an arrow, from [a] to [b].
class ArrowCurve {
  const ArrowCurve(this.a, this.c1, this.c2, this.b);
  final Offset a, c1, c2, b;

  /// Joins two things from side to side. An end without a thing is a point.
  factory ArrowCurve.between({Rect? from, required Offset start, Rect? to, required Offset end}) {
    final (a, n1) = _edge(from, start, to ?? (end & Size.zero));
    final (b, n2) = _edge(to, end, from ?? (start & Size.zero));
    final far = (b - a).distance;
    final pull = (far * .42).clamp(12.0, 170.0);
    return ArrowCurve(
      a,
      n1 == Offset.zero ? Offset.lerp(a, b, .33)! : a + n1 * pull,
      n2 == Offset.zero ? Offset.lerp(b, a, .33)! : b + n2 * pull,
      b,
    );
  }

  /// The side of [r] that looks at [other]: where the free space between the
  /// two is widest, so the line does not cross the things in between.
  static (Offset, Offset) _edge(Rect? r, Offset free, Rect other) {
    if (r == null) return (free, Offset.zero);
    final d = other.center - r.center;
    const gap = 5.0;
    final wide = math.max(other.left - r.right, r.left - other.right), tall = math.max(other.top - r.bottom, r.top - other.bottom);
    if (wide >= 24 || wide >= tall) {
      final s = d.dx < 0 ? -1.0 : 1.0;
      return (Offset(s < 0 ? r.left - gap : r.right + gap, r.center.dy), Offset(s, 0));
    }
    final s = d.dy < 0 ? -1.0 : 1.0;
    return (Offset(r.center.dx, s < 0 ? r.top - gap : r.bottom + gap), Offset(0, s));
  }

  Offset at(double t) {
    final u = 1 - t;
    return a * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + b * (t * t * t);
  }

  List<Offset> points([int steps = 24]) => [for (var i = 0; i <= steps; i++) at(i / steps)];

  Rect get bounds {
    var r = Rect.fromPoints(a, b);
    for (final p in points(12)) {
      r = r.expandToInclude(p & Size.zero);
    }
    return r;
  }
}

bool nearLine(Offset p, List<Offset> line, double reach) {
  if (line.length == 1) return (line.first - p).distance <= reach;
  for (var i = 0; i + 1 < line.length; i++) {
    if (_toSegment(p, line[i], line[i + 1]) <= reach) return true;
  }
  return false;
}

double _toSegment(Offset p, Offset a, Offset b) {
  final d = b - a, len = d.distanceSquared;
  if (len == 0) return (p - a).distance;
  final t = (((p - a).dx * d.dx + (p - a).dy * d.dy) / len).clamp(0.0, 1.0);
  return (p - (a + d * t)).distance;
}

/// Drops points a pen line does not need, so it stays small to send and save.
List<Offset> thinLine(List<Offset> line, {double near = .7, int most = maxPenPoints}) {
  var out = line;
  var slack = near;
  do {
    out = _thin(line, slack);
    slack *= 1.6;
  } while (out.length > most);
  return out;
}

List<Offset> _thin(List<Offset> line, double near) {
  if (line.length < 3) return line;
  final keep = List.filled(line.length, false)
    ..first = true
    ..last = true;
  final todo = [(0, line.length - 1)];
  while (todo.isNotEmpty) {
    final (from, to) = todo.removeLast();
    var worst = near, at = -1;
    for (var i = from + 1; i < to; i++) {
      final d = _toSegment(line[i], line[from], line[to]);
      if (d > worst) {
        worst = d;
        at = i;
      }
    }
    if (at < 0) continue;
    keep[at] = true;
    todo
      ..add((from, at))
      ..add((at, to));
  }
  return [for (var i = 0; i < line.length; i++) if (keep[i]) line[i]];
}

/// The saved form of a pen line: its box and its points inside that box.
Map<String, dynamic> penData(List<Offset> line) {
  final points = thinLine(line);
  var box = points.first & Size.zero;
  for (final p in points) {
    box = box.expandToInclude(p & Size.zero);
  }
  double tenth(double v) => (v * 10).roundToDouble() / 10;
  return {
    'x': tenth(box.left), 'y': tenth(box.top), 'w': tenth(box.width), 'h': tenth(box.height), 'ow': tenth(box.width), 'oh': tenth(box.height), //
    'pts': [for (final p in points) ...[tenth(p.dx - box.left), tenth(p.dy - box.top)]],
  };
}
