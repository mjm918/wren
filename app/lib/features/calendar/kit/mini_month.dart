import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../theme/tokens.dart';
import '../../../widgets/controls.dart';
import '../../../widgets/pressable.dart';
import 'day.dart';

/// A small month. Weeks start on Monday. Used beside the calendar and to
/// pick a date.
class MiniMonth extends StatelessWidget {
  const MiniMonth({
    super.key,
    required this.month,
    required this.today,
    required this.onPick,
    required this.onMonth,
    this.bandStart,
    this.bandEnd,
    this.picked,
    this.dots = const {},
  });

  /// Any day in the month to show.
  final Day month;
  final Day today;

  /// The days open in the big view. They get a soft band.
  final Day? bandStart, bandEnd;

  /// The chosen day, when used as a date picker.
  final Day? picked;

  /// Days that get a small dot, and its colour.
  final Map<Day, Color> dots;
  final ValueChanged<Day> onPick;

  /// Called with the first day of the month to go to.
  final ValueChanged<Day> onMonth;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final first = month.monthStart;
    final last = month.monthEnd;
    final weeks = <Day>[for (var w = first.weekStart; w <= last; w = w.addDays(7)) w];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 8, bottom: 4),
          child: Row(
            children: [
              Expanded(
                child: Text('${first.longMonth} ${first.year}', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
              ),
              WIconButton(icon: LucideIcons.chevronLeft, label: 'Last month', size: 24, iconSize: 14, onTap: () => onMonth(first.addMonths(-1))),
              WIconButton(icon: LucideIcons.chevronRight, label: 'Next month', size: 24, iconSize: 14, onTap: () => onMonth(first.addMonths(1))),
            ],
          ),
        ),
        SizedBox(
          height: 28,
          child: Row(
            children: [
              for (final d in const ['M', 'T', 'W', 'T', 'F', 'S', 'S'])
                Expanded(
                  child: Center(child: Text(d, style: TextStyle(fontSize: 11, height: 1.2, color: t.t3))),
                ),
            ],
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 240),
          curve: WMotion.easeOut,
          alignment: Alignment.topCenter,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            switchInCurve: WMotion.easeOut,
            layoutBuilder: (current, previous) => Stack(alignment: Alignment.topCenter, children: [...previous, ?current]),
            child: Column(
              key: ValueKey(first),
              mainAxisSize: MainAxisSize.min,
              children: [for (final w in weeks) _week(context, w, first)],
            ),
          ),
        ),
      ],
    );
  }

  Widget _week(BuildContext context, Day start, Day first) {
    final t = context.wt;
    final end = start.addDays(6);
    final a = bandStart, b = bandEnd;
    final banded = a != null && b != null && a <= end && b >= start;
    final from = banded ? (a < start ? 0 : a.since(start)) : 0;
    final to = banded ? (b > end ? 6 : b.since(start)) : 0;

    return SizedBox(
      height: 28,
      child: LayoutBuilder(
        builder: (context, box) {
          final w = box.maxWidth / 7;
          return Stack(
            children: [
              if (banded)
                Positioned(
                  left: w * from,
                  width: w * (to - from + 1),
                  top: 0,
                  bottom: 0,
                  child: DecoratedBox(decoration: BoxDecoration(color: t.f2, borderRadius: BorderRadius.circular(8))),
                ),
              Row(
                children: [
                  for (var i = 0; i < 7; i++) Expanded(child: _cell(context, start.addDays(i), first)),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _cell(BuildContext context, Day d, Day first) {
    final t = context.wt;
    final outside = d.month != first.month;
    final isToday = d == today;
    final isPicked = d == picked;
    final dot = outside ? null : dots[d];
    final color = isToday ? Colors.white : (outside ? t.t3.withValues(alpha: t.t3.a * .6) : (d.isWeekend ? t.t2 : t.tx));

    return Pressable(
      onTap: () => onPick(d),
      radius: 8,
      label: '${d.longWeekday} ${d.day} ${d.longMonth}',
      selected: isPicked,
      builder: (context, s) => Stack(
        alignment: Alignment.center,
        children: [
          AnimatedContainer(
            duration: WMotion.fast,
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isToday ? t.accent : (isPicked ? t.f4 : (s.hovered ? t.f2 : t.f2.withValues(alpha: 0))),
            ),
            child: Text(
              '${d.day}',
              style: TextStyle(
                fontSize: 12,
                height: 1.2,
                color: color,
                fontWeight: isToday ? FontWeight.w600 : FontWeight.w400,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (dot != null)
            Positioned(
              bottom: 1,
              child: Container(width: 4, height: 4, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            ),
        ],
      ),
    );
  }
}
