import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/surfaces.dart';
import 'calendar_logic.dart';
import 'calendar_look.dart';
import 'calendar_repository.dart';
import 'calendar_side.dart';
import 'calendar_state.dart';
import 'event_details.dart';
import 'event_editor.dart';
import 'kit/day.dart';
import 'kit/now.dart';
import 'models.dart';
import 'month_grid.dart';
import 'quick_add.dart';
import 'time_grid.dart';

/// The Calendar screen: the small month and calendars on the left, the day,
/// week or month in the middle, and the picked event on the right.
class CalendarScreen extends ConsumerWidget {
  const CalendarScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => const _CalendarBody();
}

class _CalendarBody extends ConsumerStatefulWidget {
  const _CalendarBody();

  @override
  ConsumerState<_CalendarBody> createState() => _CalendarBodyState();
}

class _CalendarBodyState extends ConsumerState<_CalendarBody> {
  static const _side = 240.0;
  static const _panel = 308.0;
  static const _minMain = 420.0;

  /// The event the panel chose by itself (the next one up). It stays put
  /// while the screen is open, so the panel does not jump as time passes.
  String? _auto;
  var _seq = 0;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final loaded = ref.watch(calendarEventsProvider).hasValue && ref.watch(calendarsProvider).hasValue;
    final calendars = ref.watch(calendarsProvider).value ?? const <WCalendar>[];
    final events = ref.watch(calendarEventsProvider).value ?? const <CalendarEvent>[];
    final hidden = ref.watch(hiddenCalendarsProvider).value ?? const <String>{};
    final busy = ref.watch(calendarBusyProvider).value ?? const <BusyBlock>[];
    final repo = ref.watch(calendarRepositoryProvider);
    final now = ref.watch(nowProvider);
    final today = Day.of(now);
    final mode = ref.watch(calendarModeProvider);
    final focus = ref.watch(calendarFocusProvider) ?? today;
    final mini = ref.watch(calendarMiniMonthProvider) ?? focus;
    final draft = ref.watch(calendarEditorProvider);
    final picked = ref.watch(selectedOccurrenceProvider);
    final pickedOpen = ref.watch(calendarDetailsOpenProvider);
    final justAdded = ref.watch(calendarJustAddedProvider);
    final cals = {for (final c in calendars) c.id: c};

    // The days on screen.
    final week = focus.weekStart;
    final Day from, to;
    switch (mode) {
      case CalMode.day:
        from = to = focus;
      case CalMode.week:
        from = week;
        to = week.addDays(6);
      case CalMode.month:
        (from, to) = MonthGrid.range(focus);
    }
    final occs = expandEvents(events, from, to);
    var days = [focus];
    if (mode == CalMode.week) {
      // Saturday and Sunday show up only when something is on them.
      final sat = week.addDays(5), sun = week.addDays(6);
      final weekend = focus.isWeekend || occs.any((o) => !hidden.contains(o.event.calendarId) && (o.covers(sat) || o.covers(sun)));
      days = [for (var i = 0; i < (weekend ? 7 : 5); i++) week.addDays(i)];
    }

    final shown = [
      for (final e in events)
        if (!hidden.contains(e.calendarId)) e,
    ];
    final weekOccs = expandEvents(shown, week, week.addDays(6));
    final ahead = [
      for (final o in expandEvents(shown, today, today.addDays(14)))
        if (!o.allDay && o.end.isAfter(now)) o,
    ];
    final upNext = ahead.take(3).toList();
    if (justAdded != null && !upNext.any((o) => o.event.id == justAdded.eventId)) {
      final e = shown.firstWhereOrNull((e) => e.id == justAdded.eventId);
      if (e != null) upNext.add(Occurrence(event: e, start: e.start, end: e.end));
    }
    final counts = <String, int>{};
    for (final o in occs) {
      counts[o.event.calendarId] = (counts[o.event.calendarId] ?? 0) + 1;
    }
    final (miniFrom, miniTo) = MonthGrid.range(mini);
    final dots = <Day, Color>{};
    for (final o in expandEvents(shown, miniFrom, miniTo)) {
      if (!o.allDay) continue;
      for (var d = o.day; d <= o.lastDay; d = d.addDays(1)) {
        dots.putIfAbsent(d, () => calendarColor(t, cals[o.event.calendarId]));
      }
    }

    // The event in the panel: the picked one, or the next one up.
    Occurrence? find(String? key) {
      if (key == null) return null;
      final at = key.lastIndexOf('@');
      if (at < 0) return null;
      final e = events.firstWhereOrNull((e) => e.id == key.substring(0, at));
      if (e == null) return null;
      if (e.repeat == null) return Occurrence(event: e, start: e.start, end: e.end);
      final day = Day.tryParse(key.substring(at + 1));
      if (day == null) return null;
      return expandEvents([e], day, day).firstWhereOrNull((o) => o.day == day);
    }

    var current = find(picked);
    if (current == null) {
      current = find(_auto) ?? ahead.firstOrNull ?? occs.firstWhereOrNull((o) => !hidden.contains(o.event.calendarId));
      _auto = current?.key;
    }
    final shownNow = current;
    final callKey = ahead.firstWhereOrNull((o) => o.event.call && o.day == today)?.key;

    final List<Slot> slots;
    if (shownNow == null) {
      slots = const [];
    } else {
      final end = shownNow.allDay ? shownNow.lastDay.addDays(1).at() : shownNow.end;
      final begin = Day.of(end.isAfter(now) ? end : now);
      slots = findSlots(
        after: shownNow,
        all: expandEvents(events, begin, begin.addDays(21)),
        busy: busy,
        now: now,
        people: {...shownNow.event.people, repo.me},
      );
    }

    void goTo(Day d) {
      ref.set(calendarFocusProvider, d);
      ref.set(calendarMiniMonthProvider, null);
    }

    void step(int dir) => goTo(switch (mode) {
          CalMode.day => focus.addDays(dir),
          CalMode.week => focus.addDays(7 * dir),
          CalMode.month => focus.monthStart.addMonths(dir),
        });

    /// Picks an event that was just made or changed, and brings it on screen.
    void show(CalendarEvent e) {
      ref.set(calendarEditorProvider, null);
      ref.set(selectedOccurrenceProvider, '${e.id}@${e.firstDay.iso}');
      ref.set(calendarDetailsOpenProvider, true);
      ref.set(pickedSlotProvider, null);
      if (e.lastDay < from || e.firstDay > to) goTo(e.firstDay);
    }

    void openEditor({Day? day, int? startMin, int minutes = 60, bool allDay = false}) {
      final cal = calendarForNew(calendars, hidden);
      if (cal == null) return;
      var d = day;
      var m = startMin;
      if (d == null) {
        // "New event" with no place picked: the next full hour today, or
        // 9:00 on the day that is open.
        d = from <= today && today <= to ? today : focus;
        if (!allDay && m == null) m = d == today ? ((now.hour + 1).clamp(0, 23)) * 60 : 9 * 60;
      }
      final start = allDay ? d.at() : d.at((m ?? 9 * 60) ~/ 60, (m ?? 9 * 60) % 60);
      ref.set(
        calendarEditorProvider,
        EventDraft(
          isNew: true,
          seq: ++_seq,
          event: CalendarEvent(
            id: '',
            calendarId: cal.id,
            title: '',
            start: start,
            end: allDay ? start : start.add(Duration(minutes: minutes)),
            allDay: allDay,
            people: [repo.me],
            alertMinutes: allDay ? null : newEventAlertMinutes,
          ),
        ),
      );
    }

    Future<void> move(Occurrence o, int dDays, int dMin) async {
      final startMin = (o.start.hour * 60 + o.start.minute + dMin).clamp(0, 24 * 60 - 15);
      final start = o.day.addDays(dDays).at(startMin ~/ 60, startMin % 60);
      final wasPicked = shownNow?.key == o.key;
      if (o.event.repeat == null) {
        final meetingChanged = ref.read(calendarMeetingChangedProvider);
        final moved = await repo.moveEvent(o.event, start);
        // The planned meeting behind this event moves with it.
        if (moved.leadsMeeting) await meetingChanged?.call(moved);
        if (!mounted) return;
        if (wasPicked) ref.set(selectedOccurrenceProvider, '${o.event.id}@${Day.of(start).iso}');
      } else {
        // Only this day of a repeating event moves.
        final made = await repo.changeOneDay(o.event.id, o.day, o.event.copyWith(start: start, end: start.add(o.end.difference(o.start))));
        if (wasPicked) ref.set(selectedOccurrenceProvider, '${made.id}@${made.firstDay.iso}');
      }
    }

    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= _side + 1 + _minMain + _panel;
        final open = draft != null || ((pickedOpen ?? wide) && shownNow != null);
        final String? selectedKey;
        if (draft != null) {
          selectedKey = draft.isNew ? null : '${draft.event.id}@${(draft.day ?? draft.event.firstDay).iso}';
        } else {
          selectedKey = open ? shownNow?.key : null;
        }

        void pick(Occurrence o) {
          if (draft == null && !wide && open && o.key == shownNow?.key) {
            ref.set(calendarDetailsOpenProvider, false);
            return;
          }
          ref.set(calendarEditorProvider, null);
          ref.set(selectedOccurrenceProvider, o.key);
          ref.set(calendarDetailsOpenProvider, true);
          if (o.key != shownNow?.key) ref.set(pickedSlotProvider, null);
          if (o.lastDay < from || o.day > to) goTo(o.day);
        }

        Widget panel({required bool floating}) => Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
              child: SizedBox(
                width: _panel - 8,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  switchInCurve: WMotion.easeOut,
                  layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, ?current]),
                  child: draft != null
                      ? EventEditor(
                          key: ValueKey('editor-${draft.seq}'),
                          draft: draft,
                          calendars: calendars,
                          floating: floating,
                          onClose: () => ref.set(calendarEditorProvider, null),
                          onSaved: show,
                          onDeleted: () {
                            ref.set(calendarEditorProvider, null);
                            ref.set(selectedOccurrenceProvider, null);
                          },
                        )
                      : EventDetails(
                          key: ValueKey('details-${shownNow!.key}'),
                          occ: shownNow,
                          calendar: cals[shownNow.event.calendarId],
                          slots: slots,
                          floating: floating,
                          onEdit: () => ref.set(calendarEditorProvider, EventDraft(event: shownNow.event, isNew: false, seq: ++_seq, day: shownNow.day)),
                          onClose: () => ref.set(calendarDetailsOpenProvider, false),
                          onAdded: show,
                        ),
                ),
              ),
            );

        final Widget view;
        if (!loaded) {
          view = const SizedBox.expand();
        } else if (mode == CalMode.month) {
          view = MonthGrid(
            key: const ValueKey('month'),
            month: focus,
            today: today,
            occs: occs,
            calendars: calendars,
            hidden: hidden,
            selectedKey: selectedKey,
            draft: draft != null && draft.isNew ? draft.event : null,
            onPick: pick,
            onOpenDay: (d) {
              ref.set(calendarModeProvider, CalMode.day);
              goTo(d);
            },
            onCreateAllDay: (d) => openEditor(day: d, allDay: true),
          );
        } else {
          view = TimeGrid(
            key: ValueKey(mode),
            days: days,
            occs: occs,
            now: now,
            calendars: calendars,
            hidden: hidden,
            selectedKey: selectedKey,
            draft: draft != null && draft.isNew ? draft.event : null,
            freshId: justAdded?.eventId,
            callKey: callKey,
            onPick: pick,
            onCreate: (d, start, minutes) => openEditor(day: d, startMin: start, minutes: minutes),
            onCreateAllDay: (d) => openEditor(day: d, allDay: true),
            onMove: move,
            onOpenDay: (d) {
              ref.set(calendarModeProvider, CalMode.day);
              goTo(d);
            },
          );
        }

        // The month named in the title: for a week, the one most of it is in.
        final titleDay = mode == CalMode.week ? week.addDays(3) : focus;
        final (back, forward) = switch (mode) {
          CalMode.day => ('Day before', 'Day after'),
          CalMode.week => ('Last week', 'Next week'),
          CalMode.month => ('Month before', 'Month after'),
        };

        return Stack(
          children: [
            Row(
              children: [
                SizedBox(
                  width: _side,
                  child: CalendarSide(
                    now: now,
                    mode: mode,
                    focus: focus,
                    calendars: calendars,
                    hidden: hidden,
                    counts: counts,
                    upNext: upNext,
                    weekOccs: weekOccs,
                    dots: dots,
                    onPick: pick,
                    onNew: openEditor,
                    onGoTo: goTo,
                  ),
                ),
                const Hairline(vertical: true),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DragToMoveArea(
                        child: SizedBox(
                          height: 52,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 20, right: 12),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.baseline,
                                    textBaseline: TextBaseline.alphabetic,
                                    children: [
                                      Flexible(
                                        flex: 3,
                                        child: Text.rich(
                                          TextSpan(
                                            text: '${titleDay.longMonth} ',
                                            children: [
                                              TextSpan(text: '${titleDay.year}', style: TextStyle(fontWeight: FontWeight.w400, color: t.t2)),
                                            ],
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 20, height: 1.2, fontWeight: FontWeight.w700, letterSpacing: -.3, color: t.tx),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Flexible(
                                        child: Text(
                                          switch (mode) {
                                            CalMode.day => focus.weekdayDayMonth,
                                            CalMode.week => 'Week ${week.isoWeek}',
                                            CalMode.month => '',
                                          },
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: t.caption,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 6),
                                WIconButton(icon: WIcons.chevronLeft, label: back, onTap: () => step(-1)),
                                const SizedBox(width: 6),
                                WButton(label: 'Today', onTap: () => goTo(today)),
                                const SizedBox(width: 6),
                                WIconButton(icon: WIcons.chevronRight, label: forward, onTap: () => step(1)),
                                const SizedBox(width: 8),
                                SizedBox(
                                  width: 190,
                                  child: Segmented(
                                    items: const ['Day', 'Week', 'Month'],
                                    index: mode.index,
                                    onChanged: (i) => ref.set(calendarModeProvider, CalMode.values[i]),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 12, 12),
                        child: QuickAdd(
                          calendarId: calendarForNew(calendars, hidden)?.id,
                          onAdded: show,
                        ),
                      ),
                      Expanded(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 220),
                          switchInCurve: WMotion.easeOut,
                          layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, ?current]),
                          child: view,
                        ),
                      ),
                    ],
                  ),
                ),
                if (wide)
                  AnimatedSize(
                    duration: const Duration(milliseconds: 320),
                    curve: WMotion.easeOut,
                    alignment: Alignment.centerLeft,
                    // While the events are still loading the room is kept, so
                    // the panel does not slide in every time Calendar is opened.
                    child: open ? panel(floating: false) : SizedBox(width: !loaded && pickedOpen != false ? _panel : 0, height: double.infinity),
                  ),
              ],
            ),
            if (!wide && open)
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                child: panel(floating: true)
                    .animate()
                    .fadeIn(duration: const Duration(milliseconds: 90))
                    .moveX(begin: 24, end: 0, duration: WMotion.open, curve: WMotion.easeOut),
              ),
          ],
        );
      },
    );
  }
}
