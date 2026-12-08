import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import 'calendar_logic.dart';
import 'calendar_look.dart';
import 'kit/day.dart';
import 'models.dart';

/// The month view: one box per day, a line per event.
///
/// Click an event to pick it. Click a day number, or "2 more", to open that
/// day. Double-click a day to make an all-day event there.
class MonthGrid extends StatelessWidget {
  const MonthGrid({
    super.key,
    required this.month,
    required this.today,
    required this.occs,
    required this.calendars,
    required this.hidden,
    required this.selectedKey,
    required this.onPick,
    required this.onOpenDay,
    required this.onCreateAllDay,
    this.draft,
  });

  /// Any day in the month to show.
  final Day month;
  final Day today;
  final List<Occurrence> occs;
  final List<WCalendar> calendars;
  final Set<String> hidden;
  final String? selectedKey;
  final ValueChanged<Occurrence> onPick;
  final ValueChanged<Day> onOpenDay;
  final ValueChanged<Day> onCreateAllDay;
  final CalendarEvent? draft;

  /// The first and last day drawn for the month of [month]: whole weeks.
  static (Day, Day) range(Day month) {
    final from = month.monthStart.weekStart;
    final to = month.monthEnd.weekStart.addDays(6);
    return (from, to);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final (from, to) = range(month);
    final weeks = (to.since(from) + 1) ~/ 7;
    final cals = {for (final c in calendars) c.id: c};

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: Row(
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 9),
                      child: Text(weekdayShort[i], maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: t.line),
                  right: BorderSide(color: t.line),
                ),
              ),
              child: Column(
                children: [
                  for (var w = 0; w < weeks; w++)
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < 7; i++)
                            Expanded(
                              child: _Cell(
                                day: from.addDays(w * 7 + i),
                                inMonth: from.addDays(w * 7 + i).month == month.month,
                                isToday: from.addDays(w * 7 + i) == today,
                                occs: [
                                  for (final o in occs)
                                    if (o.covers(from.addDays(w * 7 + i))) o,
                                ],
                                cals: cals,
                                hidden: hidden,
                                selectedKey: selectedKey,
                                onPick: onPick,
                                onOpenDay: onOpenDay,
                                onCreateAllDay: onCreateAllDay,
                                draft: draft != null && draft!.firstDay <= from.addDays(w * 7 + i) && draft!.lastDay >= from.addDays(w * 7 + i) ? draft : null,
                              ).rise(1 + w),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell({
    required this.day,
    required this.inMonth,
    required this.isToday,
    required this.occs,
    required this.cals,
    required this.hidden,
    required this.selectedKey,
    required this.onPick,
    required this.onOpenDay,
    required this.onCreateAllDay,
    required this.draft,
  });

  final Day day;
  final bool inMonth, isToday;
  final List<Occurrence> occs;
  final Map<String, WCalendar> cals;
  final Set<String> hidden;
  final String? selectedKey;
  final ValueChanged<Occurrence> onPick;
  final ValueChanged<Day> onOpenDay;
  final ValueChanged<Day> onCreateAllDay;
  final CalendarEvent? draft;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    // All-day events first, then by time.
    final list = [...occs]
      ..sort((a, b) {
        if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
        return compareOccurrences(a, b);
      });

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onDoubleTap: () => onCreateAllDay(day),
      child: Container(
        key: ValueKey('day-${day.iso}'),
        decoration: BoxDecoration(
          color: isToday ? t.accent.withValues(alpha: .04) : null,
          border: Border(
            top: BorderSide(color: t.line),
            left: BorderSide(color: t.line),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(3, 3, 4, 3),
        child: LayoutBuilder(
          builder: (context, box) {
            final room = box.maxHeight - 26;
            final fit = room <= 0 ? 0 : room ~/ 20;
            final total = list.length + (draft == null ? 0 : 1);
            final more = total > fit;
            // One line is given up to say how many more there are.
            final show = more ? (fit - 1).clamp(0, list.length) : list.length;
            final wide = box.maxWidth >= 120;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 24,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Pressable(
                      onTap: () => onOpenDay(day),
                      radius: 6,
                      label: 'Open ${day.longWeekday} ${day.day} ${day.longMonth}',
                      builder: (context, s) => AnimatedContainer(
                        duration: WMotion.fast,
                        height: 22,
                        // Today is a true circle. Other days get a soft
                        // square when the pointer is on them.
                        width: isToday ? 22 : null,
                        constraints: const BoxConstraints(minWidth: 22),
                        margin: const EdgeInsets.only(left: 3),
                        padding: EdgeInsets.symmetric(horizontal: isToday ? 0 : 4),
                        decoration: BoxDecoration(
                          color: isToday ? t.accent : (s.hovered ? t.f2 : t.f2.withValues(alpha: 0)),
                          borderRadius: BorderRadius.circular(isToday ? 11 : 6),
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            day.day == 1 && !isToday ? '1 ${day.shortMonth}' : '${day.day}',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.clip,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.2,
                              fontWeight: FontWeight.w500,
                              color: isToday ? Colors.white : (inMonth ? (day.isWeekend ? t.t2 : t.tx) : t.t3),
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                for (var i = 0; i < show; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: SizedBox(
                      key: ValueKey('month-${list[i].key}${list[i].day == day ? '' : '+${day.since(list[i].day)}'}'),
                      height: 18,
                      child: EventTile(
                        row: true,
                        radius: 5,
                        title: list[i].event.title,
                        time: list[i].allDay || !wide || list[i].day != day ? null : timeOf(list[i].start),
                        color: calendarColor(t, cals[list[i].event.calendarId]),
                        selected: list[i].key == selectedKey,
                        ghost: hidden.contains(list[i].event.calendarId),
                        onTap: hidden.contains(list[i].event.calendarId) ? null : () => onPick(list[i]),
                        label: '${list[i].event.title}, ${whenWords(list[i])}',
                      ),
                    ),
                  ),
                if (draft != null && !more)
                  SizedBox(
                    key: draft!.firstDay == day ? const ValueKey('event-draft') : null,
                    height: 18,
                    child: EventTile(
                      row: true,
                      radius: 5,
                      preview: true,
                      title: draft!.title.trim().isEmpty ? 'New event' : draft!.title.trim(),
                      color: t.accent,
                      selected: false,
                    ),
                  ),
                if (more && fit >= 1)
                  SizedBox(
                    height: 18,
                    child: Pressable(
                      onTap: () => onOpenDay(day),
                      radius: 5,
                      label: 'Show all of ${day.longWeekday} ${day.day} ${day.longMonth}',
                      builder: (context, s) => Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: Text(
                            '${total - show} more',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.caption.copyWith(color: s.hovered ? t.tx : t.t2),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
