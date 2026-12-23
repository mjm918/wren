import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../../widgets/icons.dart';
import 'board_layout.dart';
import 'board_look.dart';
import 'board_models.dart';

/// Where I look: a place on the board at x goes to x * zoom + pan.
@immutable
class BoardCamera {
  const BoardCamera(this.pan, this.zoom);
  final Offset pan;
  final double zoom;

  static const least = .12, most = 3.0;

  Offset toScreen(Offset p) => p * zoom + pan;
  Offset toBoard(Offset p) => (p - pan) / zoom;
  Rect rectToScreen(Rect r) => Rect.fromPoints(toScreen(r.topLeft), toScreen(r.bottomRight));
  Rect rectToBoard(Rect r) => Rect.fromPoints(toBoard(r.topLeft), toBoard(r.bottomRight));

  /// Zooms while the place under [at] stays where it is.
  BoardCamera zoomed(double by, Offset at) {
    final z = (zoom * by).clamp(least, most);
    return BoardCamera(at - toBoard(at) * z, z);
  }

  BoardCamera moved(Offset by) => BoardCamera(pan + by, zoom);

  /// Shows all of [area] in a window of [size], never bigger than 100%.
  static BoardCamera fit(Rect area, Size size, {EdgeInsets room = const EdgeInsets.fromLTRB(36, 60, 36, 92)}) {
    final w = math.max(80.0, size.width - room.horizontal), h = math.max(80.0, size.height - room.vertical);
    final z = math.min(1.0, math.min(w / math.max(1, area.width), h / math.max(1, area.height))).clamp(least, most);
    return BoardCamera(Offset(room.left + w / 2, room.top + h / 2) - area.center * z, z);
  }

  @override
  bool operator ==(Object other) => other is BoardCamera && other.pan == pan && other.zoom == zoom;
  @override
  int get hashCode => Object.hash(pan, zoom);
}

/// Where things are drawn this moment, while they glide to their new places.
class BoardFrame {
  BoardFrame(this.scene, this.rects);
  final BoardScene scene;
  final Map<String, Rect> rects;

  ArrowCurve arrow(BoardItem i) => scene.arrowAt(i, rects);
}

/// The dotted ground.
class GridPainter extends CustomPainter {
  GridPainter(this.camera, this.look) : super(repaint: camera);
  final ValueNotifier<BoardCamera> camera;
  final BoardLook look;

  @override
  void paint(Canvas canvas, Size size) {
    final c = camera.value;
    var step = 26.0 * c.zoom;
    while (step < 18) {
      step *= 2;
    }
    final dots = <Offset>[];
    for (var x = c.pan.dx % step; x < size.width; x += step) {
      for (var y = c.pan.dy % step; y < size.height; y += step) {
        dots.add(Offset(x, y));
      }
    }
    canvas.drawPoints(
      ui.PointMode.points,
      dots,
      Paint()
        ..color = look.dot
        ..strokeWidth = 1.7
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(GridPainter old) => old.look.t != look.t || old.camera != camera;
}

/// The lines from topics to their branches.
class BranchPainter extends CustomPainter {
  BranchPainter(this.frame, this.look);
  final BoardFrame frame;
  final BoardLook look;

  @override
  void paint(Canvas canvas, Size size) {
    for (final t in frame.scene.topics.values) {
      final p = t.parent;
      if (p == null || !t.shown) continue;
      final a = frame.rects[p.id]!, b = frame.rects[t.id]!, s = t.side.toDouble();
      final from = Offset(s > 0 ? a.right : a.left, a.center.dy), to = Offset(s > 0 ? b.left : b.right, b.center.dy);
      final bend = math.max(14.0, (to.dx - from.dx).abs() * .55) * s;
      canvas.drawPath(
        Path()
          ..moveTo(from.dx, from.dy)
          ..cubicTo(from.dx + bend, from.dy, to.dx - bend, to.dy, to.dx, to.dy),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = t.depth == 1 ? 2.6 : 1.8
          ..color = look.line(t.color),
      );
    }
  }

  @override
  bool shouldRepaint(BranchPainter old) => old.frame != frame || old.look.t != look.t;
}

void paintArrow(Canvas canvas, ArrowCurve c, Color color, {double width = 2.2}) {
  final from = c.at(.9), d = c.b - from;
  final along = d.distance < .01 ? const Offset(1, 0) : d / d.distance, across = Offset(-along.dy, along.dx);
  final neck = c.b - along * 10;
  final line = Path()
    ..moveTo(c.a.dx, c.a.dy)
    ..cubicTo(c.c1.dx, c.c1.dy, c.c2.dx, c.c2.dy, neck.dx, neck.dy);
  canvas.drawPath(
    line,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = width
      ..color = color,
  );
  final head = Path()
    ..moveTo(c.b.dx, c.b.dy)
    ..lineTo((neck - along + across * 5).dx, (neck - along + across * 5).dy)
    ..lineTo((neck - along - across * 5).dx, (neck - along - across * 5).dy)
    ..close();
  canvas
    ..drawPath(head, Paint()..color = color)
    ..drawPath(
      head,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 2
        ..color = color,
    );
}

void paintPen(Canvas canvas, List<Offset> line, Color color, {double width = 3}) {
  if (line.isEmpty) return;
  if (line.length == 1) {
    canvas.drawCircle(line.first, width / 2 + .5, Paint()..color = color);
    return;
  }
  // Bends through the middle of each two points, so the line looks smooth.
  final path = Path()..moveTo(line.first.dx, line.first.dy);
  for (var i = 1; i + 1 < line.length; i++) {
    final m = (line[i] + line[i + 1]) / 2;
    path.quadraticBezierTo(line[i].dx, line[i].dy, m.dx, m.dy);
  }
  path.lineTo(line.last.dx, line.last.dy);
  canvas.drawPath(
    path,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = width
      ..color = color,
  );
}

/// Arrows and pen lines, on top of the rest.
class LinePainter extends CustomPainter {
  LinePainter(this.frame, this.look);
  final BoardFrame frame;
  final BoardLook look;

  @override
  void paint(Canvas canvas, Size size) {
    for (final i in frame.scene.order) {
      if (i.type == BoardItemType.arrow) paintArrow(canvas, frame.arrow(i), look.line(i.color));
      if (i.type == BoardItemType.pen) {
        final by = frame.rects[i.id]!.topLeft - frame.scene.rects[i.id]!.topLeft;
        paintPen(canvas, [for (final p in i.points) p + by], look.line(i.color));
      }
    }
  }

  @override
  bool shouldRepaint(LinePainter old) => old.frame != frame || old.look.t != look.t;
}

/// One thing with words: a topic, a note, a text, a box or a circle.
class BoardThing extends StatelessWidget {
  const BoardThing({super.key, required this.item, required this.depth, required this.color, required this.look, required this.measure, this.writing = false});
  final BoardItem item;
  final int depth;
  final int? color;
  final BoardLook look;
  final BoardMeasure measure;

  /// Someone writes in it here: the field on top shows the words.
  final bool writing;

  static Color ink(BoardItem i, int depth, BoardLook look) => switch (i.type) {
    BoardItemType.topic when depth == 0 => Colors.white,
    BoardItemType.note => BoardLook.noteInk,
    BoardItemType.text when i.color != null => look.line(i.color),
    _ => look.t.tx,
  };

  static bool centered(BoardItem i, int depth) => i.isShape || (i.type == BoardItemType.topic && depth == 0);

  @override
  Widget build(BuildContext context) {
    final empty = item.text.isEmpty;
    final words = writing
        ? null
        : Text(
            empty ? BoardMeasure.hint(item, depth) : item.text,
            textAlign: centered(item, depth) ? TextAlign.center : TextAlign.start,
            textScaler: TextScaler.noScaling,
            style: measure.style(item, depth).copyWith(color: ink(item, depth, look).withValues(alpha: empty ? .5 : 1)),
          );
    final box = switch (item.type) {
      BoardItemType.topic => switch (depth) {
        0 => BoxDecoration(
          color: look.solid(color),
          borderRadius: BorderRadius.circular(14),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: look.t.dark ? .3 : .14), blurRadius: 14, offset: const Offset(0, 4))],
        ),
        1 => BoxDecoration(color: look.soft(color), borderRadius: BorderRadius.circular(10)),
        _ => null,
      },
      BoardItemType.note => BoxDecoration(
        color: look.note(color),
        borderRadius: BorderRadius.circular(6),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: look.t.dark ? .35 : .13), blurRadius: 12, offset: const Offset(0, 5))],
      ),
      BoardItemType.box => BoxDecoration(color: look.soft(color), borderRadius: BorderRadius.circular(12)),
      BoardItemType.ellipse => ShapeDecoration(color: look.soft(color), shape: const OvalBorder()),
      _ => null,
    };
    final inside = Padding(
      padding: measure.padding(item, depth),
      child: Align(alignment: centered(item, depth) ? Alignment.center : Alignment.topLeft, child: words),
    );
    return box == null ? inside : DecoratedBox(decoration: box, child: inside);
  }
}

/// The small round button at a topic that hides or shows its branches.
class FoldBubble extends StatelessWidget {
  const FoldBubble({super.key, required this.count, required this.folded, required this.color});
  final int count;
  final bool folded;
  final Color color;

  static const size = 18.0;

  static Offset spot(TopicPlace t, Rect r) => switch (t.depth) {
    0 => Offset(r.center.dx, r.bottom + 16),
    _ => Offset(t.side > 0 ? r.right + 15 : r.left - 15, r.center.dy),
  };

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    child: folded
        ? Text('$count', textScaler: TextScaler.noScaling, style: TextStyle(fontSize: count > 9 ? 9 : 10.5, height: 1, fontWeight: FontWeight.w700, color: Colors.white, letterSpacing: 0))
        : const Icon(WIcons.minus, size: 10, color: Colors.white),
  );
}

/// Marks drawn at screen size on top: what is picked, by me and by others,
/// the grips, the box while picking many, and where a branch will land.
class MarkPainter extends CustomPainter {
  MarkPainter({
    required this.frame,
    required this.camera,
    required this.look,
    required this.picked,
    required this.others,
    required this.grips,
    required this.marquee,
    required this.target,
    required this.newArrow,
    super.repaint,
  });
  final BoardFrame frame;
  final ValueNotifier<BoardCamera> camera;
  final BoardLook look;
  final Set<String> picked;

  /// Things others have picked, with their colour.
  final List<(String, Color)> others;
  final List<Offset> grips;
  final Rect? marquee;

  /// The thing an arrow or a branch lands on.
  final String? target;
  final ArrowCurve? newArrow;

  double _round(BoardItem i, double z) => switch (i.type) {
    BoardItemType.topic => switch (frame.scene.topics[i.id]!.depth) {
      0 => 14.0,
      1 => 10.0,
      _ => 6.0,
    },
    BoardItemType.note => 6.0,
    BoardItemType.box => 12.0,
    _ => 4.0,
  } * z;

  void _ring(Canvas canvas, String id, Color color, double out, double width) {
    final i = frame.scene.items[id], r = frame.rects[id];
    if (i == null || r == null) return;
    final c = camera.value, paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = color;
    if (i.type == BoardItemType.arrow || i.type == BoardItemType.pen) {
      canvas
        ..save()
        ..translate(c.pan.dx, c.pan.dy)
        ..scale(c.zoom);
      final soft = color.withValues(alpha: .28);
      if (i.type == BoardItemType.arrow) {
        paintArrow(canvas, frame.arrow(i), soft, width: 2.2 + 7 / c.zoom);
      } else {
        paintPen(canvas, i.points, soft, width: 3 + 7 / c.zoom);
      }
      canvas.restore();
      if (i.type == BoardItemType.arrow) return;
      canvas.drawRRect(RRect.fromRectAndRadius(c.rectToScreen(r).inflate(6), const Radius.circular(4)), paint);
      return;
    }
    final s = c.rectToScreen(r).inflate(out);
    if (i.type == BoardItemType.ellipse) {
      canvas.drawOval(s, paint);
    } else {
      canvas.drawRRect(RRect.fromRectAndRadius(s, Radius.circular(_round(i, c.zoom) + out)), paint);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final c = camera.value, accent = look.t.accent;
    for (final (id, color) in others) {
      _ring(canvas, id, color, 5, 2);
    }
    if (target != null) {
      final r = frame.rects[target];
      if (r != null) canvas.drawRRect(RRect.fromRectAndRadius(c.rectToScreen(r).inflate(6), const Radius.circular(14)), Paint()..color = accent.withValues(alpha: .22));
      _ring(canvas, target!, accent, 4, 2.5);
    }
    for (final id in picked) {
      _ring(canvas, id, look.t.dark ? Color.lerp(accent, Colors.white, .3)! : accent, 3, 2);
    }
    if (newArrow != null) {
      canvas
        ..save()
        ..translate(c.pan.dx, c.pan.dy)
        ..scale(c.zoom);
      paintArrow(canvas, newArrow!, accent);
      canvas.restore();
    }
    for (final g in grips) {
      final at = c.toScreen(g);
      canvas
        ..drawCircle(at + const Offset(0, .5), 6, Paint()..color = const Color(0x33000000))
        ..drawCircle(at, 5.5, Paint()..color = accent)
        ..drawCircle(at, 3.5, Paint()..color = Colors.white);
    }
    if (marquee != null) {
      final r = RRect.fromRectAndRadius(c.rectToScreen(marquee!), const Radius.circular(3));
      canvas
        ..drawRRect(r, Paint()..color = accent.withValues(alpha: .14))
        ..drawRRect(
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = accent.withValues(alpha: .7),
        );
    }
  }

  @override
  bool shouldRepaint(MarkPainter old) => true;
}

/// Someone else's pointer with their name.
class PeerCursor extends StatelessWidget {
  const PeerCursor({super.key, required this.name, required this.color});
  final String name;
  final Color color;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      CustomPaint(size: const Size(17, 20), painter: _PointerPainter(color)),
      Positioned(
        left: 13,
        top: 16,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 130),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(6),
            boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 5, offset: Offset(0, 1.5))],
          ),
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, height: 1.15, fontWeight: FontWeight.w600, color: Colors.white, letterSpacing: sfTracking(11)),
          ),
        ),
      ),
    ],
  );
}

class _PointerPainter extends CustomPainter {
  const _PointerPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(1.5, 1.5)
      ..lineTo(5.6, 17)
      ..lineTo(8.9, 10.6)
      ..lineTo(15.6, 8.2)
      ..close();
    canvas
      ..drawShadow(path, Colors.black, 2.5, true)
      ..drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 3
          ..color = Colors.white,
      )
      ..drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_PointerPainter old) => old.color != color;
}
