import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/tokens.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import 'calendar_logic.dart';
import 'calendar_look.dart';
import 'kit/day.dart';
import 'models.dart';

/// The week and day views: one column per day, the hours down the side.
///
/// It shows nine hours at a time and opens at 9:00; the rest of the day is
/// a scroll away. Click an event to pick it. Drag an event to move it.
/// Drag on empty space, or double-click it, to make a new event there.
class TimeGrid extends StatefulWidget {
  const TimeGrid({
    super.key,
    required this.days,
    required this.occs,
    required this.now,
    required this.calendars,
    required this.hidden,
    required this.selectedKey,
    required this.onPick,
    required this.onCreate,
    required this.onCreateAllDay,
    required this.onMove,
    required this.onOpenDay,
    this.draft,
    this.freshId,
    this.callKey,
  });

  final List<Day> days;

  /// Every showing that touches [days].
  final List<Occurrence> occs;
  final DateTime now;
  final List<WCalendar> calendars;

  /// Ids of calendars that are switched off. Their events are drawn faint.
  final Set<String> hidden;
  final String? selectedKey;
  final ValueChanged<Occurrence> onPick;
  final void Function(Day day, int startMin, int minutes) onCreate;
  final ValueChanged<Day> onCreateAllDay;

  /// An event was dragged by this many days and minutes.
  final void Function(Occurrence occ, int days, int minutes) onMove;
  final ValueChanged<Day> onOpenDay;

  /// A new event that is open in the editor. It is drawn as an outline.
  final CalendarEvent? draft;

  /// The id of an event that was just added. It pops in.
  final String? freshId;

  /// The showing that gets a "4 people" line: the next call.
  final String? callKey;

  @override
  State<TimeGrid> createState() => _TimeGridState();
}

class _TimeGridState extends State<TimeGrid> {
  static const _gutter = 50.0, _top = 9.0;

  ScrollController? _scroll;
  double _hourH = 0;

  // Dragging on empty space to make an event.
  Offset? _downAt;
  int? _newCol;
  int _anchor = 0, _newA = 0, _newB = 0;

  // Dragging an event to move it.
  String? _moveKey;
  Offset _moveBy = Offset.zero;

  /// How each tile came in (a pop, or its place in the rise), fixed the
  /// first time it is seen so a rebuild does not replay it.
  final _enter = <String, int>{};
  var _count = 0;

  /// False for the first frame of a week. Tiles seen then come in one after
  /// the other; a tile that shows up later comes in at once.
  var _settled = false;

  @override
  void initState() {
    super.initState();
    _settleSoon();
  }

  void _settleSoon() {
    _settled = false;
    WidgetsBinding.instance.addPostFrameCallback((_) => _settled = true);
  }

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(TimeGrid old) {
    super.didUpdateWidget(old);
    // A new week: the tiles rise in from the start again.
    if (old.days.first != widget.days.first || old.days.length != widget.days.length) {
      _enter.clear();
      _count = 0;
      _settleSoon();
    }
  }

  ScrollController _controller(double hourH) {
    final c = _scroll ??= ScrollController(initialScrollOffset: hourH * 9);
    if (_hourH != 0 && (hourH - _hourH).abs() > .01) {
      // The window changed size: stay on the same hour.
      final old = _hourH;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !c.hasClients) return;
        c.jumpTo((c.offset * hourH / old).clamp(0.0, c.position.maxScrollExtent));
      });
    }
    _hourH = hourH;
    return c;
  }

  int _minuteAt(double y, {int snap = 15}) => (((y / _hourH * 60) / snap).round() * snap).clamp(0, 24 * 60);

  Widget _entered(String key, String eventId, Widget child) {
    final how = _enter.putIfAbsent(key, () => eventId == widget.freshId ? -1 : (_settled ? 0 : 2 + math.min(_count++, 14)));
    return how < 0 ? child.pop(origin: Alignment.topCenter) : child.rise(how);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final days = widget.days;
    final today = Day.of(widget.now);
    final cals = {for (final c in widget.calendars) c.id: c};
    final allDay = [for (final d in days) allDayOn(widget.occs, d)];
    final draft = widget.draft;
    final lanes = allDay.fold<int>(1, (m, l) => math.max(m, math.min(l.length, 3)));

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: Row(
              children: [
                const SizedBox(width: _gutter),
                for (final d in days) Expanded(child: _DayHead(day: d, today: d == today, onTap: () => widget.onOpenDay(d))),
              ],
            ),
          ),
          Container(
            height: 10.0 + lanes * 20 + (lanes - 1) * 2,
            decoration: BoxDecoration(border: Border(top: BorderSide(color: t.line), bottom: BorderSide(color: t.line))),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: _gutter,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 9),
                      child: Text('all-day', maxLines: 1, softWrap: false, overflow: TextOverflow.clip, style: TextStyle(fontSize: 11, height: 1.2, color: t.t3)),
                    ),
                  ),
                ),
                for (var i = 0; i < days.length; i++)
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap: () => widget.onCreateAllDay(days[i]),
                      child: Container(
                        decoration: BoxDecoration(border: Border(left: BorderSide(color: t.line))),
                        padding: const EdgeInsets.only(left: 3, right: 4),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var j = 0; j < allDay[i].length && j < 3; j++) ...[
                              if (j > 0) const SizedBox(height: 2),
                              if (j == 2 && allDay[i].length > 3)
                                SizedBox(
                                  height: 20,
                                  child: Pressable(
                                    onTap: () => widget.onOpenDay(days[i]),
                                    builder: (context, s) => Align(
                                      alignment: Alignment.centerLeft,
                                      child: Padding(
                                        padding: const EdgeInsets.only(left: 8),
                                        child: Text('${allDay[i].length - 2} more', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                                      ),
                                    ),
                                  ),
                                )
                              else
                                SizedBox(
                                  key: ValueKey('event-${allDay[i][j].key}${allDay[i][j].day == days[i] ? '' : '+${days[i].since(allDay[i][j].day)}'}'),
                                  height: 20,
                                  child: _entered(
                                    'a${allDay[i][j].key}/$i',
                                    allDay[i][j].event.id,
                                    EventTile(
                                      row: true,
                                      title: allDay[i][j].event.title,
                                      color: calendarColor(t, cals[allDay[i][j].event.calendarId]),
                                      selected: allDay[i][j].key == widget.selectedKey,
                                      ghost: widget.hidden.contains(allDay[i][j].event.calendarId),
                                      onTap: widget.hidden.contains(allDay[i][j].event.calendarId) ? null : () => widget.onPick(allDay[i][j]),
                                      label: '${allDay[i][j].event.title}, all day',
                                    ),
                                  ),
                                ),
                            ],
                            if (allDay[i].isEmpty && draft != null && draft.allDay && draft.firstDay <= days[i] && draft.lastDay >= days[i])
                              SizedBox(
                                key: draft.firstDay == days[i] || (i == 0 && draft.firstDay < days[i]) ? const ValueKey('event-draft') : null,
                                height: 20,
                                child: EventTile(row: true, preview: true, title: draft.title.trim().isEmpty ? 'New event' : draft.title.trim(), color: t.accent, selected: false),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final viewH = math.max(0.0, box.maxHeight - _top);
                final hourH = math.max(44.0, viewH / 9);
                final scroll = _controller(hourH);
                final width = box.maxWidth;
                final colW = (width - _gutter) / days.length;
                final todayAt = days.indexOf(today);
                final nowMin = widget.now.hour * 60 + widget.now.minute;
                final nowY = todayAt < 0 ? null : nowMin / 60 * hourH;
                final red = nowColor(context);

                return Stack(
                  children: [
                    Positioned.fill(
                      top: _top,
                      child: SingleChildScrollView(
                        controller: scroll,
                        child: SizedBox(
                          width: width,
                          height: hourH * 24,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned.fill(
                                child: CustomPaint(
                                  painter: _GridPainter(
                                    hourH: hourH,
                                    colW: colW,
                                    cols: days.length,
                                    today: todayAt < 0 ? null : todayAt,
                                    line: t.line,
                                    tint: t.accent.withValues(alpha: .04),
                                    nowY: nowY,
                                    now: red.withValues(alpha: .3),
                                  ),
                                ),
                              ),
                              Positioned(
                                left: _gutter,
                                right: 0,
                                top: 0,
                                bottom: 0,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onDoubleTapDown: (d) => _downAt = d.localPosition,
                                  onDoubleTap: () {
                                    final at = _downAt;
                                    if (at == null) return;
                                    final col = (at.dx / colW).floor().clamp(0, days.length - 1);
                                    final m = (((at.dy / hourH * 60) / 30).floor() * 30).clamp(0, 23 * 60);
                                    widget.onCreate(days[col], m, 60);
                                  },
                                  onPanDown: (d) => _downAt = d.localPosition,
                                  onPanStart: (d) {
                                    final at = _downAt ?? d.localPosition;
                                    final m = (((at.dy / hourH * 60) / 15).floor() * 15).clamp(0, 24 * 60 - 15);
                                    setState(() {
                                      _newCol = (at.dx / colW).floor().clamp(0, days.length - 1);
                                      _anchor = m;
                                      _newA = m;
                                      _newB = m + 15;
                                    });
                                  },
                                  onPanUpdate: (d) {
                                    if (_newCol == null) return;
                                    final m = _minuteAt(d.localPosition.dy);
                                    setState(() {
                                      if (m > _anchor) {
                                        _newA = _anchor;
                                        _newB = m;
                                      } else {
                                        _newA = m;
                                        _newB = _anchor + 15;
                                      }
                                    });
                                  },
                                  onPanEnd: (_) {
                                    final col = _newCol;
                                    if (col == null) return;
                                    final a = _newA, len = math.max(30, _newB - _newA);
                                    setState(() => _newCol = null);
                                    widget.onCreate(days[col], a, len);
                                  },
                                  onPanCancel: () => setState(() => _newCol = null),
                                ),
                              ),
                              for (var i = 0; i < days.length; i++)
                                for (final p in layoutDay(widget.occs, days[i])) _tile(t, cals, p, i, colW, hourH),
                              if (_newCol == null && draft != null && !draft.allDay)
                                for (var i = 0; i < days.length; i++)
                                  for (final p in layoutDay([Occurrence(event: draft, start: draft.start, end: draft.end)], days[i]))
                                    Positioned(
                                      key: draft.firstDay == days[i] || (i == 0 && draft.firstDay < days[i]) ? const ValueKey('event-draft') : null,
                                      left: _gutter + i * colW + 4,
                                      width: colW - 8,
                                      top: p.startMin / 60 * hourH,
                                      height: math.max(16, (p.endMin - p.startMin) / 60 * hourH - 2),
                                      child: EventTile(
                                        preview: true,
                                        title: draft.title.trim().isEmpty ? 'New event' : draft.title.trim(),
                                        time: '${timeOf(draft.start)} to ${timeOf(draft.end)}',
                                        color: t.accent,
                                        selected: false,
                                      ),
                                    ),
                              if (_newCol != null)
                                Positioned(
                                  left: _gutter + _newCol! * colW + 4,
                                  width: colW - 8,
                                  top: _newA / 60 * hourH,
                                  height: math.max(16, (_newB - _newA) / 60 * hourH - 2),
                                  child: EventTile(
                                    preview: true,
                                    title: 'New event',
                                    time: '${minutesText(_newA)} to ${minutesText(_newB)}',
                                    color: t.accent,
                                    selected: false,
                                  ),
                                ),
                              if (nowY != null) ...[
                                Positioned(
                                  left: _gutter + todayAt * colW,
                                  width: colW,
                                  top: nowY - 1,
                                  height: 2,
                                  child: IgnorePointer(
                                    child: Semantics(
                                      label: 'Now, ${timeOf(widget.now)}',
                                      child: DecoratedBox(decoration: BoxDecoration(color: red, borderRadius: BorderRadius.circular(1))),
                                    ),
                                  ),
                                ),
                                Positioned(
                                  left: _gutter + todayAt * colW - 4.5,
                                  top: nowY - 4.5,
                                  width: 9,
                                  height: 9,
                                  child: IgnorePointer(
                                    child: DecoratedBox(decoration: BoxDecoration(color: red, shape: BoxShape.circle))
                                        .animate(onPlay: (c) => c.repeat(reverse: true))
                                        .scaleXY(begin: 1, end: 1.45, duration: const Duration(milliseconds: 900), curve: Curves.easeInOut),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    // The hour names. They sit over the scrolling part so the
                    // top one is not cut in half by its edge.
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: _gutter - 9,
                      child: IgnorePointer(
                        child: ClipRect(
                          child: AnimatedBuilder(
                            animation: scroll,
                            builder: (context, _) {
                              final off = scroll.hasClients ? scroll.offset : scroll.initialScrollOffset;
                              // A name that would be cut by the edge is left out.
                              bool fits(double top) => top >= -1 && top + 16 <= box.maxHeight + 1;
                              final style = TextStyle(fontSize: 11, height: 1.2, color: t.t3, fontFeatures: const [FontFeature.tabularFigures()]);
                              return Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  for (var h = 0; h < 24; h++)
                                    if ((nowY == null || (h * hourH - nowY).abs() >= 13) && fits(_top + h * hourH - off - 8))
                                      Positioned(
                                        right: 0,
                                        top: _top + h * hourH - off - 8,
                                        height: 16,
                                        child: Align(alignment: Alignment.centerRight, child: Text('$h:00', maxLines: 1, softWrap: false, style: style)),
                                      ),
                                  if (nowY != null && fits(_top + nowY - off - 8))
                                    Positioned(
                                      right: 0,
                                      top: _top + nowY - off - 8,
                                      height: 16,
                                      child: Align(
                                        alignment: Alignment.centerRight,
                                        child: Text(timeOf(widget.now), maxLines: 1, softWrap: false, style: style.copyWith(color: red, fontWeight: FontWeight.w600)),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile(WrenTokens t, Map<String, WCalendar> cals, Placed p, int col, double colW, double hourH) {
    final o = p.occ;
    final days = widget.days;
    final ghost = widget.hidden.contains(o.event.calendarId);
    final part = days[col].since(o.day);
    final key = '${o.key}${part == 0 ? '' : '+$part'}';
    final inner = colW - 8;
    final laneW = (inner - (p.cols - 1) * 2) / p.cols;
    final moving = _moveKey == key;

    // While it is dragged it snaps to quarter hours and to whole days.
    var by = Offset.zero;
    if (moving) {
      final dDays = (_moveBy.dx / colW).round().clamp(-col, days.length - 1 - col);
      final dMin = ((_moveBy.dy / hourH * 60) / 15).round() * 15;
      by = Offset(dDays * colW, dMin / 60 * hourH);
    }
    final n = o.event.people.length;
    final tile = EventTile(
      title: o.event.title,
      time: o.minutes >= 60 ? '${timeOf(o.start)} to ${timeOf(o.end)}' : timeOf(o.start),
      footer: o.key == widget.callKey && n > 1 ? '$n people' : null,
      footerIcon: LucideIcons.video,
      color: calendarColor(t, cals[o.event.calendarId]),
      selected: o.key == widget.selectedKey,
      ghost: ghost,
      onTap: ghost ? null : () => widget.onPick(o),
      label: '${o.event.title}, ${timeOf(o.start)} to ${timeOf(o.end)}',
    );

    return Positioned(
      key: ValueKey('event-$key'),
      left: _gutter + col * colW + 4 + (moving ? by.dx : p.col * (laneW + 2)),
      width: moving ? inner : laneW,
      top: p.startMin / 60 * hourH + by.dy,
      height: math.max(16, (p.endMin - p.startMin) / 60 * hourH - 2),
      child: ghost || part != 0
          ? _entered(key, o.event.id, tile)
          : GestureDetector(
              // The block follows the pointer from where it was pressed.
              dragStartBehavior: DragStartBehavior.down,
              onPanStart: (_) => setState(() {
                _moveKey = key;
                _moveBy = Offset.zero;
              }),
              onPanUpdate: (d) {
                if (_moveKey == key) setState(() => _moveBy += d.delta);
              },
              onPanEnd: (_) {
                if (_moveKey != key) return;
                final dDays = (_moveBy.dx / colW).round().clamp(-col, days.length - 1 - col);
                final dMin = ((_moveBy.dy / hourH * 60) / 15).round() * 15;
                setState(() => _moveKey = null);
                if (dDays != 0 || dMin != 0) widget.onMove(o, dDays, dMin);
              },
              onPanCancel: () => setState(() => _moveKey = null),
              child: Opacity(opacity: moving ? .85 : 1, child: _entered(key, o.event.id, tile)),
            ),
    );
  }
}

class _DayHead extends StatelessWidget {
  const _DayHead({required this.day, required this.today, required this.onTap});
  final Day day;
  final bool today;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 8,
      label: 'Open ${day.longWeekday} ${day.day} ${day.longMonth}',
      builder: (context, s) => Padding(
        padding: const EdgeInsets.only(left: 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(day.shortWeekday, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption.copyWith(color: s.hovered ? t.tx : t.t2)),
            const SizedBox(height: 1),
            if (today)
              Transform.translate(
                offset: const Offset(-5, 0),
                child: Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
                  child: Text(
                    '${day.day}',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.clip,
                    style: const TextStyle(fontSize: 17, height: 1.2, fontWeight: FontWeight.w600, letterSpacing: -.3, color: Colors.white),
                  ),
                ),
              )
            else
              SizedBox(
                height: 30,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '${day.day}',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.clip,
                    style: TextStyle(fontSize: 20, height: 1.2, fontWeight: FontWeight.w600, letterSpacing: -.3, color: t.tx),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  _GridPainter({
    required this.hourH,
    required this.colW,
    required this.cols,
    required this.today,
    required this.line,
    required this.tint,
    required this.nowY,
    required this.now,
  });

  final double hourH, colW;
  final int cols;
  final int? today;
  final Color line, tint, now;
  final double? nowY;

  static const _gutter = 50.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (today != null) {
      canvas.drawRect(Rect.fromLTWH(_gutter + today! * colW, 0, colW, size.height), Paint()..color = tint);
    }
    final pen = Paint()
      ..color = line
      ..strokeWidth = 1;
    for (var i = 0; i < cols; i++) {
      final x = _gutter + i * colW + .5;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), pen);
    }
    for (var h = 0; h < 24; h++) {
      final y = h * hourH + .5;
      canvas.drawLine(Offset(_gutter, y), Offset(size.width, y), pen);
    }
    if (nowY != null) {
      canvas.drawRect(Rect.fromLTWH(_gutter, nowY! - .5, size.width - _gutter, 1), Paint()..color = now);
    }
  }

  @override
  bool shouldRepaint(_GridPainter o) =>
      o.hourH != hourH || o.colW != colW || o.cols != cols || o.today != today || o.line != line || o.tint != tint || o.nowY != nowY || o.now != now;
}
