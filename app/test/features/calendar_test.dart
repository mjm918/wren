import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/calendar/calendar_logic.dart';
import 'package:wren/features/calendar/calendar_repository.dart';
import 'package:wren/features/calendar/calendar_screen.dart';
import 'package:wren/features/calendar/calendar_state.dart';
import 'package:wren/features/calendar/event_editor.dart';
import 'package:wren/features/calendar/kit/day.dart';
import 'package:wren/features/calendar/kit/people.dart';
import 'package:wren/features/calendar/models.dart';
import 'package:wren/features/calendar/quick_add.dart';
import 'package:wren/features/calendar/recurrence.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/controls.dart';
import 'package:wren/widgets/surfaces.dart';

/// The date and time on the design board: Monday 7 December 2026, 10:42.
final boardNow = DateTime(2026, 12, 7, 10, 42);
final today = Day.of(boardNow);
const mon = Day(2026, 12, 7);

const big = Size(1440, 900);
const small = Size(1080, 680);

({MemoryRecordStore store, CalendarRepository repo}) seeded() {
  final store = MemoryRecordStore(me: 'aina', clock: () => boardNow.millisecondsSinceEpoch);
  seedCalendarDemo(store, boardNow);
  addTearDown(store.dispose);
  return (store: store, repo: CalendarRepository(store, now: () => boardNow));
}

Future<List<CalendarEvent>> eventsIn(RecordStore store) async =>
    [for (final r in await store.list(CalKinds.event)) CalendarEvent.fromJson({...r.data, 'id': r.id})];

CalendarEvent timed(String id, Day day, int h1, int m1, int h2, int m2, {List<String> people = const ['aina', 'mei'], Recurrence? repeat}) => CalendarEvent(
      id: id,
      calendarId: 'mine',
      title: id,
      start: day.at(h1, m1),
      end: day.at(h2, m2),
      people: people,
      repeat: repeat,
    );

Future<void> open(WidgetTester tester, {Size size = big, List<Override> overrides = const [], DateTime Function()? clock}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        clockProvider.overrideWithValue(clock ?? () => boardNow),
        sectionProvider.overrideWith(() => Val(Section.calendar)),
        ...overrides,
      ],
      child: const WrenApp(
        home: Scaffold(
          body: WindowGround(child: Row(children: [Sidebar(), Expanded(child: CalendarScreen())])),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 2));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

/// Lets motion finish. The buttons in the top bar also wait a moment for a
/// second click (a double click zooms the window), so this is a bit long.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

ProviderContainer scope(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(CalendarScreen)));

Future<List<CalendarEvent>> eventsOf(WidgetTester tester) => eventsIn(scope(tester).read(calendarStoreProvider));
Future<CalendarEvent> eventOf(WidgetTester tester, String id) async => (await eventsOf(tester)).firstWhere((e) => e.id == id);
Future<CalendarEvent> eventNamed(WidgetTester tester, String title) async => (await eventsOf(tester)).firstWhere((e) => e.title == title);

Finder event(String key) => find.byKey(ValueKey('event-$key'));
Finder inMonth(String key) => find.byKey(ValueKey('month-$key'));
Finder cal(String id) => find.byKey(ValueKey('cal-$id'));
Finder upNext(String key) => find.byKey(ValueKey('up-$key'));
Finder slot(int i) => find.byKey(ValueKey('slot-$i'));
Finder within(Finder of, String text) => find.descendant(of: of, matching: find.text(text));
Finder inEditor(String text) => within(find.byType(EventEditor), text);
Finder button(String label) => find.widgetWithText(WButton, label);
Finder quickField() => find.descendant(of: find.byType(QuickAdd), matching: find.byType(TextField));
String textIn(WidgetTester tester, String key) =>
    tester.widget<TextField>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(TextField))).controller!.text;

Future<void> tap(WidgetTester tester, Finder f) async {
  await tester.tap(f);
  await settle(tester);
}

Future<void> mouseDrag(WidgetTester tester, Offset from, Offset by) async {
  final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 50));
  await g.moveBy(by * .4);
  await tester.pump(const Duration(milliseconds: 50));
  await g.moveBy(by * .6);
  await tester.pump(const Duration(milliseconds: 50));
  await g.up();
  await settle(tester);
}

void main() {
  group('Days', () {
    test('month ends, leap years and week numbers', () {
      expect(const Day(2027, 1, 31).addMonths(1), const Day(2027, 2, 28));
      expect(const Day(2028, 1, 31).addMonths(1), const Day(2028, 2, 29));
      expect(const Day(2027, 3, 31).addMonths(1), const Day(2027, 4, 30));
      expect(const Day(2026, 12, 31).addMonths(2), const Day(2027, 2, 28));
      expect(const Day(2027, 1, 15).addMonths(-2), const Day(2026, 11, 15));
      expect(Day.isLeapYear(2028), isTrue);
      expect(Day.isLeapYear(2027), isFalse);
      expect(Day.isLeapYear(2100), isFalse);
      expect(Day.isLeapYear(2000), isTrue);
      expect(Day.daysInMonth(2028, 2), 29);
      expect(mon.weekday, 1);
      expect(mon.isoWeek, 50);
      expect(const Day(2027, 1, 1).isoWeek, 53);
      expect(const Day(2027, 1, 4).isoWeek, 1);
      expect(const Day(2026, 12, 10).weekStart, mon);
      expect(const Day(2026, 12, 13).weekStart, mon);
      expect(Day.tryParse('2026-02-30'), isNull);
      expect(Day.tryParse('2028-02-29'), const Day(2028, 2, 29));
      expect(Day.parse('2026-12-07'), mon);
      expect(mon.iso, '2026-12-07');
    });

    test('a clock change never moves or skips a day', () {
      // The last Sunday of March and of October, and the US dates.
      for (final d in const [Day(2026, 3, 29), Day(2026, 10, 25), Day(2026, 3, 8), Day(2026, 11, 1)]) {
        expect(d.addDays(1).since(d), 1);
        expect(d.since(d.addDays(-1)), 1);
        expect(d.addDays(-1).addDays(2).since(d), 1);
        final week = [for (var i = -3; i <= 3; i++) d.addDays(i)];
        expect({for (final x in week) x.iso}.length, 7);
      }
      expect(const Day(2026, 11, 1).since(const Day(2026, 3, 8)), 238);
    });

    test('reads clock times and writes lengths', () {
      expect(parseClock('17:00'), 17 * 60);
      expect(parseClock('9.30'), 9 * 60 + 30);
      expect(parseClock('5pm'), 17 * 60);
      expect(parseClock('12am'), 0);
      expect(parseClock('12 pm'), 12 * 60);
      expect(parseClock('1730'), 17 * 60 + 30);
      expect(parseClock('25:00'), isNull);
      expect(parseClock('9:75'), isNull);
      expect(parseClock('soon'), isNull);
      expect(lengthText(45), '45 min');
      expect(lengthText(60), '1 h');
      expect(lengthText(570), '9 h 30 min');
    });
  });

  group('Repeating', () {
    List<String> days(Recurrence r, Day first, Day from, Day to, {List<Day> skipped = const []}) =>
        [for (final d in repeatDays(r, first, from, to, skipped: skipped)) d.iso];

    test('every day, and every few days', () {
      expect(days(const Recurrence(freq: Freq.daily), mon, mon, mon.addDays(4)), ['2026-12-07', '2026-12-08', '2026-12-09', '2026-12-10', '2026-12-11']);
      expect(days(const Recurrence(freq: Freq.daily, interval: 3), mon, mon, mon.addDays(8)), ['2026-12-07', '2026-12-10', '2026-12-13']);
      expect(days(const Recurrence(freq: Freq.daily, interval: 0), mon, mon, mon.addDays(1)), ['2026-12-07', '2026-12-08'], reason: 'a gap under 1 counts as 1');
      expect(days(const Recurrence(freq: Freq.daily), mon, mon.addDays(-7), mon.addDays(-1)), isEmpty, reason: 'nothing before the first day');
      expect(days(const Recurrence(freq: Freq.daily), mon, mon.addDays(3), mon), isEmpty, reason: 'a range that ends before it starts');
    });

    test('every week, on chosen weekdays, every few weeks', () {
      expect(days(const Recurrence(freq: Freq.weekly), mon, mon, mon.addDays(20)), ['2026-12-07', '2026-12-14', '2026-12-21']);
      const wed = Day(2026, 12, 9);
      const r = Recurrence(freq: Freq.weekly, interval: 2, weekdays: [1, 3, 5]);
      expect(
        days(r, wed, mon, const Day(2026, 12, 27)),
        ['2026-12-09', '2026-12-11', '2026-12-21', '2026-12-23', '2026-12-25'],
        reason: 'Monday 7 is before the first day, and the week of the 14th is skipped',
      );
      expect(days(const Recurrence(freq: Freq.weekly, weekdays: [6, 7]), mon, mon, mon.addDays(13)), ['2026-12-12', '2026-12-13', '2026-12-19', '2026-12-20']);
    });

    test('every month keeps the day, or takes the month end', () {
      const r = Recurrence(freq: Freq.monthly);
      expect(
        days(r, const Day(2027, 1, 31), const Day(2027, 1, 1), const Day(2027, 6, 30)),
        ['2027-01-31', '2027-02-28', '2027-03-31', '2027-04-30', '2027-05-31', '2027-06-30'],
      );
      expect(days(r, const Day(2028, 1, 31), const Day(2028, 2, 1), const Day(2028, 2, 29)), ['2028-02-29'], reason: 'leap year');
      expect(days(r, const Day(2027, 1, 30), const Day(2027, 2, 1), const Day(2027, 3, 31)), ['2027-02-28', '2027-03-30']);
      expect(
        days(const Recurrence(freq: Freq.monthly, interval: 2), const Day(2026, 12, 15), const Day(2026, 12, 1), const Day(2027, 5, 1)),
        ['2026-12-15', '2027-02-15', '2027-04-15'],
      );
    });

    test('every year, and 29 February', () {
      const r = Recurrence(freq: Freq.yearly);
      const leap = Day(2028, 2, 29);
      expect(days(r, leap, const Day(2029, 1, 1), const Day(2029, 12, 31)), ['2029-02-28']);
      expect(days(r, leap, const Day(2032, 1, 1), const Day(2032, 12, 31)), ['2032-02-29']);
      expect(days(r, const Day(2026, 1, 1), const Day(2026, 12, 28), const Day(2027, 1, 3)), ['2027-01-01']);
      expect(
        days(const Recurrence(freq: Freq.yearly, interval: 4), leap, const Day(2028, 1, 1), const Day(2040, 12, 31)),
        ['2028-02-29', '2032-02-29', '2036-02-29', '2040-02-29'],
      );
    });

    test('stops on a day, or after some times', () {
      expect(days(const Recurrence(freq: Freq.daily, until: Day(2026, 12, 9)), mon, mon, mon.addDays(30)), ['2026-12-07', '2026-12-08', '2026-12-09'], reason: 'the last day still counts');
      expect(days(const Recurrence(freq: Freq.daily, count: 3), mon, mon, mon.addDays(30)), ['2026-12-07', '2026-12-08', '2026-12-09']);
      expect(days(const Recurrence(freq: Freq.daily, count: 0), mon, mon, mon.addDays(30)), isEmpty);
      expect(days(const Recurrence(freq: Freq.monthly, count: 2), const Day(2027, 1, 31), const Day(2027, 1, 1), const Day(2027, 12, 31)), ['2027-01-31', '2027-02-28']);
      expect(days(const Recurrence(freq: Freq.yearly, count: 2), mon, mon, const Day(2030, 1, 1)), ['2026-12-07', '2027-12-07']);
      const wed = Day(2026, 12, 9);
      const r = Recurrence(freq: Freq.weekly, weekdays: [1, 3, 5], count: 4);
      expect(days(r, wed, mon, const Day(2027, 1, 31)), ['2026-12-09', '2026-12-11', '2026-12-14', '2026-12-16']);
      expect(days(r, wed, const Day(2026, 12, 14), const Day(2027, 1, 31)), ['2026-12-14', '2026-12-16'], reason: 'the count holds when the range starts later');
      expect(days(const Recurrence(freq: Freq.weekly, until: Day(2026, 12, 21)), mon, mon, const Day(2027, 1, 31)), ['2026-12-07', '2026-12-14', '2026-12-21']);
    });

    test('skipped days are left out and still use up a number', () {
      const r = Recurrence(freq: Freq.daily, count: 3);
      expect(days(r, mon, mon, mon.addDays(30), skipped: [mon.addDays(1)]), ['2026-12-07', '2026-12-09']);
      expect(
        days(const Recurrence(freq: Freq.weekly), mon, mon, mon.addDays(21), skipped: [mon.addDays(7), mon.addDays(8)]),
        ['2026-12-07', '2026-12-21', '2026-12-28'],
      );
    });

    test('a range far from the first day', () {
      const first = Day(2020, 1, 1);
      const far = Day(2026, 12, 7);
      expect(days(const Recurrence(freq: Freq.daily), first, far, far), ['2026-12-07']);
      final even = far.since(first).isEven;
      expect(days(const Recurrence(freq: Freq.daily, interval: 2), first, far, far.addDays(1)), [even ? '2026-12-07' : '2026-12-08']);
      // Every 2 weeks from Monday 5 January 2026: the Mondays 14 days apart.
      const start = Day(2026, 1, 5);
      final got = repeatDays(const Recurrence(freq: Freq.weekly, interval: 2), start, const Day(2027, 6, 1), const Day(2027, 6, 30));
      expect(got, isNotEmpty);
      for (final d in got) {
        expect(d.weekday, 1);
        expect(d.since(start) % 14, 0);
      }
      expect(got.length, 2);
      expect(days(const Recurrence(freq: Freq.monthly), const Day(2020, 1, 31), const Day(2028, 2, 1), const Day(2028, 2, 29)), ['2028-02-29']);
      expect(days(const Recurrence(freq: Freq.daily, count: 10), mon, const Day(2027, 1, 1), const Day(2027, 12, 31)), isEmpty);
      expect(days(const Recurrence(freq: Freq.yearly), const Day(1990, 6, 15), const Day(2026, 1, 1), const Day(2026, 12, 31)), ['2026-06-15']);
    });

    test('across a clock change the days stay one apart', () {
      final got = repeatDays(const Recurrence(freq: Freq.daily), const Day(2026, 3, 27), const Day(2026, 3, 27), const Day(2026, 3, 31));
      expect([for (final d in got) d.iso], ['2026-03-27', '2026-03-28', '2026-03-29', '2026-03-30', '2026-03-31']);
      final weeks = repeatDays(const Recurrence(freq: Freq.weekly), const Day(2026, 10, 19), const Day(2026, 10, 19), const Day(2026, 11, 9));
      expect([for (final d in weeks) d.iso], ['2026-10-19', '2026-10-26', '2026-11-02', '2026-11-09']);
    });

    test('says the rule in plain words', () {
      expect(repeatWords(null, mon), 'Does not repeat');
      expect(repeatWords(const Recurrence(freq: Freq.weekly), mon), 'Every week');
      expect(repeatWords(const Recurrence(freq: Freq.daily, interval: 3), mon), 'Every 3 days');
      expect(repeatWords(const Recurrence(freq: Freq.weekly, interval: 2, weekdays: [1, 3]), mon), 'Every 2 weeks on Mon, Wed');
      expect(repeatWords(const Recurrence(freq: Freq.weekly, weekdays: [1]), mon), 'Every week');
      expect(repeatWords(const Recurrence(freq: Freq.monthly, count: 5), mon), 'Every month, 5 times');
      expect(repeatWords(const Recurrence(freq: Freq.yearly, until: Day(2027, 3, 7)), mon), 'Every year, until 7 Mar 2027');
    });
  });

  group('Events on days', () {
    test('the board week holds every event once, the next week only the repeating ones', () async {
      final s = seeded();
      final all = await eventsIn(s.store);
      final week = expandEvents(all, mon, mon.addDays(6));
      expect(week.map((o) => o.event.id).toSet(), {'standup', 'pricing', 'design', 'post', 'icons', 'sync', 'checks', 'launchday', 'golive', 'toast', 'lookback', 'plan'});
      expect(week.length, 12);
      expect([for (final o in week.take(3)) o.key], ['standup@2026-12-07', 'pricing@2026-12-07', 'design@2026-12-07'], reason: 'in the order they start');
      final next = expandEvents(all, mon.addDays(7), mon.addDays(13));
      expect([for (final o in next) o.key], ['standup@2026-12-14', 'sync@2026-12-16', 'plan@2026-12-18']);
      final newYear = expandEvents(all, const Day(2027, 1, 1), const Day(2027, 1, 1));
      expect([for (final o in newYear) o.event.id], ['newyear', 'plan'], reason: 'the all-day one first');
      expect(newYear.first.allDay, isTrue);
    });

    test('events over several days, over midnight, and repeating ones that started before the range', () {
      final trip = CalendarEvent(id: 'trip', calendarId: 'mine', title: 'Trip', start: mon.at(), end: mon.addDays(2).at(), allDay: true);
      expect(expandEvents([trip], mon.addDays(2), mon.addDays(4)).single.lastDay, mon.addDays(2));
      expect(expandEvents([trip], mon.addDays(3), mon.addDays(4)), isEmpty);
      expect(allDayOn(expandEvents([trip], mon, mon.addDays(6)), mon.addDays(1)).single.event.id, 'trip');

      final night = CalendarEvent(
        id: 'night',
        calendarId: 'mine',
        title: 'Night shift',
        start: mon.at(23),
        end: mon.addDays(1).at(1),
        repeat: const Recurrence(freq: Freq.daily),
      );
      final got = expandEvents([night], mon.addDays(3), mon.addDays(3));
      expect([for (final o in got) o.key], ['night@2026-12-09', 'night@2026-12-10'], reason: 'the one from the night before still touches the day');
      expect(got.first.end, mon.addDays(3).at(1));
      expect(got.first.minutes, 120);
    });

    test('events at the same time sit side by side', () {
      List<Placed> lay(List<CalendarEvent> es) => layoutDay(expandEvents(es, mon, mon), mon);
      Placed of(List<Placed> ps, String id) => ps.firstWhere((p) => p.occ.event.id == id);

      final alone = lay([timed('a', mon, 9, 0, 10, 0), timed('b', mon, 10, 0, 11, 0)]);
      expect([for (final p in alone) (p.col, p.cols)], [(0, 1), (0, 1)], reason: 'touching is not overlapping');

      final two = lay([timed('a', mon, 9, 0, 11, 0), timed('b', mon, 10, 0, 12, 0), timed('c', mon, 11, 0, 12, 0)]);
      expect((of(two, 'a').col, of(two, 'a').cols), (0, 2));
      expect((of(two, 'b').col, of(two, 'b').cols), (1, 2));
      expect((of(two, 'c').col, of(two, 'c').cols), (0, 2), reason: 'c takes the lane a left');

      final three = lay([timed('a', mon, 9, 0, 10, 0), timed('b', mon, 9, 0, 10, 0), timed('c', mon, 9, 30, 10, 30), timed('d', mon, 14, 0, 15, 0)]);
      expect({of(three, 'a').col, of(three, 'b').col, of(three, 'c').col}, {0, 1, 2});
      expect(of(three, 'c').cols, 3);
      expect((of(three, 'd').col, of(three, 'd').cols), (0, 1), reason: 'a later event gets the full width again');

      final short = lay([timed('a', mon, 9, 0, 9, 5)]).single;
      expect(short.endMin - short.startMin, minShownMinutes);

      final late = CalendarEvent(id: 'late', calendarId: 'mine', title: 'Late', start: mon.addDays(-1).at(22), end: mon.at(2));
      final cut = layoutDay(expandEvents([late], mon, mon), mon).single;
      expect((cut.startMin, cut.endMin), (0, 120), reason: 'cut to the day that is drawn');
      final allDay = CalendarEvent(id: 'x', calendarId: 'mine', title: 'X', start: mon.at(), end: mon.at(), allDay: true);
      expect(lay([allDay]), isEmpty, reason: 'all-day events are not in the time grid');
    });

    test('meeting time, the best time to focus, and free times, as on the board', () async {
      final s = seeded();
      final all = await eventsIn(s.store);
      final busy = [for (final r in await s.store.list(CalKinds.busy)) BusyBlock.fromJson({...r.data, 'id': r.id})];
      final week = expandEvents(all, mon, mon.addDays(6));
      final perDay = [for (var i = 0; i < 5; i++) meetingMinutes(week, mon.addDays(i))];
      expect(perDay, [165, 60, 120, 105, 120]);
      expect(lengthText(perDay.reduce((a, b) => a + b)), '9 h 30 min');

      final focus = bestFocus(week, mon, boardNow)!;
      expect((focus.day, focus.startMin, focus.endMin), (const Day(2026, 12, 9), 13 * 60, 18 * 60));
      expect(focusWords(focus), 'Wednesday after 13:00');
      expect(bestFocus(week, mon, mon.addDays(7).at(9)), isNull, reason: 'the week is over');

      final pricing = week.firstWhere((o) => o.event.id == 'pricing');
      final slots = findSlots(after: pricing, all: expandEvents(all, mon, mon.addDays(21)), busy: busy, now: boardNow, people: {...pricing.event.people});
      expect([for (final x in slots) (x.day.iso, minutesText(x.startMin))], [('2026-12-07', '15:00'), ('2026-12-08', '9:30'), ('2026-12-09', '11:00')]);
      expect(slots.every((x) => x.minutes == 30), isTrue);
      expect(slots.first.end, mon.at(15, 30));

      // With nobody busy the first free half hour is right after the meeting.
      final free = findSlots(after: pricing, all: [pricing], busy: const [], now: boardNow, people: {'aina'});
      expect((free.first.day, free.first.startMin), (mon, 12 * 60));
      expect(free.map((x) => x.day.weekday), [1, 2, 3]);
    });

    test('only events with someone else count as meetings, and overlaps are not counted twice', () {
      final a = timed('a', mon, 9, 0, 10, 0);
      final b = timed('b', mon, 9, 30, 10, 30);
      final solo = timed('solo', mon, 12, 0, 13, 0, people: ['aina']);
      final occs = expandEvents([a, b, solo], mon, mon);
      expect(isMeeting(occs.firstWhere((o) => o.event.id == 'solo')), isFalse);
      expect(meetingMinutes(occs, mon), 90, reason: '9:00 to 10:30, with the shared half hour counted once');
      expect(meetingMinutes(occs, mon.addDays(1)), 0);
      final night = CalendarEvent(id: 'n', calendarId: 'mine', title: 'Night', start: mon.at(23), end: mon.addDays(1).at(1), people: const ['aina', 'mei']);
      final over = expandEvents([night], mon, mon.addDays(1));
      expect((meetingMinutes(over, mon), meetingMinutes(over, mon.addDays(1))), (60, 60), reason: 'cut at midnight');
    });

    test('plain words about an event', () {
      Occurrence occ(CalendarEvent e) => Occurrence(event: e, start: e.start, end: e.end);
      final pricing = occ(timed('pricing', mon, 11, 0, 12, 0));
      expect(whenWords(pricing), 'Mon 7 Dec, 11:00 to 12:00');
      expect(startsInWords(pricing, boardNow), 'in 18 min');
      expect(startsInWords(pricing, mon.at(9)), isNull, reason: 'more than an hour away');
      expect(isNow(pricing, mon.at(11, 30)), isTrue);
      expect(isNow(pricing, boardNow), isFalse);
      expect(shortWhen(pricing, today), 'Today 11:00');
      expect(shortWhen(occ(timed('post', mon.addDays(1), 10, 0, 11, 30)), today), 'Tue 10:00');
      final day = occ(CalendarEvent(id: 'd', calendarId: 'launch', title: 'Launch day', start: mon.addDays(3).at(), end: mon.addDays(3).at(), allDay: true));
      expect(whenWords(day), 'Thu 10 Dec, all day');
      expect(day.key, 'd@2026-12-10');
    });
  });

  group('Plain words', () {
    QuickEvent? read(String s) => parseQuickEvent(s, boardNow, demoPeople);

    test('the line on the board', () {
      final q = read('Lunch with Mei tomorrow at 1')!;
      expect(q.title, 'Lunch with Mei');
      expect(q.day, const Day(2026, 12, 8));
      expect(q.startMin, 13 * 60);
      expect(q.minutes, 60);
      expect(q.people, ['mei']);
      expect(q.allDay, isFalse);
    });

    test('days, times, lengths and people', () {
      final call = read('Call Daniel friday 9:30 for 30 min')!;
      expect((call.title, call.day.iso, call.startMin, call.minutes), ('Call Daniel', '2026-12-11', 570, 30));
      expect(call.people, ['daniel']);
      final dentist = read('Dentist 12 jan at 8am')!;
      expect((dentist.title, dentist.day.iso, dentist.startMin), ('Dentist', '2027-01-12', 480), reason: 'a date that has passed means next year');
      final party = read('Party 31 dec at 8pm for 3 hours')!;
      expect((party.title, party.day.iso, party.startMin, party.minutes), ('Party', '2026-12-31', 1200, 180));
      expect(read('Standup noon')!.startMin, 720);
      expect(read('Gym at 6')!.startMin, 18 * 60, reason: 'a bare hour from 1 to 7 is the afternoon');
      expect(read('Gym at 6')!.day, today);
      final review = read('Review at 9')!;
      expect((review.day.iso, review.startMin), ('2026-12-08', 540), reason: '9:00 has passed today, so it is tomorrow');
      expect(read('Lunch on friday')!.title, 'Lunch');
      expect(read('Lunch on friday')!.day.iso, '2026-12-11');
      expect(read('Offsite next monday')!.day.iso, '2026-12-14');
      expect(read('Retro monday')!.day.iso, '2026-12-14', reason: 'said on a Monday, "monday" is the next one');
      expect(read('Plan with Ravi and Sofia today at 15:30')!.people, ['ravi', 'sofia']);
    });

    test('no time makes an all-day event, and a bare number is not a time', () {
      final offsite = read('Offsite next monday')!;
      expect(offsite.allDay, isTrue);
      final room = read('Room 4 tidy up')!;
      expect((room.title, room.allDay, room.day), ('Room 4 tidy up', true, today));
    });

    test('nothing to name the event gives nothing', () {
      expect(read(''), isNull);
      expect(read('   '), isNull);
      expect(read('tomorrow at 1'), isNull);
    });
  });

  group('Saved shape', () {
    test('a timed event goes to JSON and back', () {
      final e = CalendarEvent(
        id: 'e1',
        calendarId: 'launch',
        title: 'Go live',
        start: mon.at(10),
        end: mon.at(10, 45),
        place: 'Room 2',
        notes: 'Bring cake',
        people: const ['aina', 'mei'],
        call: true,
        alertMinutes: 15,
        repeat: const Recurrence(freq: Freq.weekly, interval: 2, weekdays: [1, 3], until: Day(2027, 3, 7)),
        skipped: const [Day(2026, 12, 21)],
        seriesId: 's1',
        createdBy: 'aina',
      );
      final j = e.toJson();
      expect(j['start'], mon.at(10).toUtc().toIso8601String(), reason: 'saved as an exact moment');
      final back = CalendarEvent.fromJson(Map<String, dynamic>.from(j));
      expect(back.toJson(), j);
      expect((back.start, back.end), (e.start, e.end));
      expect((back.repeat!.freq, back.repeat!.interval, back.repeat!.until), (Freq.weekly, 2, const Day(2027, 3, 7)));
      expect(back.repeat!.weekdays, [1, 3]);
      expect(back.skipped, const [Day(2026, 12, 21)]);
      expect((back.seriesId, back.createdBy, back.alertMinutes, back.call, back.place, back.notes), ('s1', 'aina', 15, true, 'Room 2', 'Bring cake'));
    });

    test('an all-day event is saved as plain dates', () {
      final e = CalendarEvent(id: 'd', calendarId: 'launch', title: 'Launch', start: mon.at(), end: mon.addDays(2).at(), allDay: true, repeat: const Recurrence(freq: Freq.yearly, count: 3));
      final j = e.toJson();
      expect((j['start'], j['end']), ('2026-12-07', '2026-12-09'));
      final back = CalendarEvent.fromJson(Map<String, dynamic>.from(j));
      expect((back.firstDay, back.lastDay, back.allDay, back.repeat!.count), (mon, mon.addDays(2), true, 3));
      expect(back.alertMinutes, isNull);
    });

    test('broken data does not crash', () {
      final e = CalendarEvent.fromJson({'id': 'x', 'start': 'nonsense', 'end': null, 'skipped': ['nope', '2026-12-07']});
      expect((e.title, e.calendarId), ('', ''));
      expect(e.people, isEmpty);
      expect(e.repeat, isNull);
      expect(e.skipped, [mon]);
      expect(e.end.isBefore(e.start), isFalse);
    });

    test('calendars, busy times and notes go to JSON and back', () {
      const c = WCalendar(id: 'north', name: 'North Studio', color: 0xFF2A9A62, order: 1);
      expect(WCalendar.fromJson(c.toJson()).toJson(), c.toJson());
      final b = BusyBlock(id: 'b', person: 'mei', start: mon.at(12), end: mon.at(14));
      final b2 = BusyBlock.fromJson(b.toJson());
      expect((b2.person, b2.start, b2.end), ('mei', b.start, b.end));
      const brief = EventBrief(
        eventId: 'pricing',
        onDevice: true,
        doc: BriefLink(label: 'Pricing page', kind: 'doc', ref: 'pricing-page'),
        points: [BriefPoint('The draft is ready.', link: BriefLink(label: 'launch, 10:24', kind: 'chat', ref: 'launch')), BriefPoint('No link here.')],
      );
      final back = EventBrief.fromJson(Map<String, dynamic>.from(brief.toJson()));
      expect(back.toJson(), brief.toJson());
      expect((back.eventId, back.onDevice, back.doc!.label, back.points.first.link!.ref), ('pricing', true, 'Pricing page', 'launch'));
      expect(back.points.last.link, isNull);
    });
  });

  group('Repository', () {
    test('watch gives the board data and sees changes', () async {
      final s = seeded();
      final seen = <int>[];
      final sub = s.repo.watchEvents().listen((es) => seen.add(es.length));
      await Future<void>.delayed(Duration.zero);
      final made = await s.repo.addEvent(timed('', mon, 13, 0, 14, 0));
      await Future<void>.delayed(Duration.zero);
      await s.repo.deleteEvent(made.id);
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(seen, [13, 14, 13]);
      expect((await s.repo.watchCalendars().first).map((c) => c.name), ['Mine', 'North Studio', 'Launch', 'Holidays']);
      expect((await s.repo.watchBusy().first).length, 3);
      expect((await s.repo.watchBriefs().first).keys, ['pricing']);
    });

    test('add gives an id, a name and an owner, and tidies the times', () async {
      final s = seeded();
      final made = await s.repo.addEvent(CalendarEvent(id: '', calendarId: 'mine', title: '  ', start: mon.at(13), end: mon.at(12), place: ' Room 2 '));
      expect(made.id, isNotEmpty);
      expect((made.title, made.createdBy, made.place), ('New event', 'aina', 'Room 2'));
      expect(made.end, made.start, reason: 'an end before the start is moved to the start');
      final saved = (await eventsIn(s.store)).firstWhere((e) => e.id == made.id);
      expect(saved.toJson(), made.toJson());
      final other = await s.repo.addEvent(timed('', mon, 13, 0, 14, 0));
      expect(other.id, isNot(made.id));
    });

    test('save, move and delete', () async {
      final s = seeded();
      Future<CalendarEvent> get(String id) async => (await eventsIn(s.store)).firstWhere((e) => e.id == id);
      await s.repo.saveEvent((await get('design')).copyWith(title: 'Design review', alertMinutes: null));
      expect((await get('design')).title, 'Design review');
      expect((await get('design')).alertMinutes, isNull);

      await s.repo.moveEvent(await get('icons'), mon.addDays(2).at(16, 30));
      final icons = await get('icons');
      expect((icons.start, icons.end), (mon.addDays(2).at(16, 30), mon.addDays(2).at(17, 30)), reason: 'the length stays');

      final trip = await s.repo.addEvent(CalendarEvent(id: '', calendarId: 'mine', title: 'Trip', start: mon.at(), end: mon.addDays(2).at(), allDay: true));
      await s.repo.moveEvent(trip, mon.addDays(7).at());
      final moved = await get(trip.id);
      expect((moved.firstDay, moved.lastDay), (mon.addDays(7), mon.addDays(9)));

      await s.repo.deleteEvent('pricing');
      expect((await eventsIn(s.store)).any((e) => e.id == 'pricing'), isFalse);
      expect(await s.repo.watchBriefs().first, isEmpty, reason: 'its notes go too');
    });

    test('one day of a repeating event can go, come back, or change on its own', () async {
      final s = seeded();
      Future<CalendarEvent> get(String id) async => (await eventsIn(s.store)).firstWhere((e) => e.id == id);
      final wed = mon.addDays(2), nextWed = mon.addDays(9);

      await s.repo.skipDay('sync', nextWed);
      await s.repo.skipDay('sync', nextWed);
      expect((await get('sync')).skipped, [nextWed]);
      expect(expandEvents([await get('sync')], mon, mon.addDays(20)).map((o) => o.day), [wed, mon.addDays(16)]);
      await s.repo.unskipDay('sync', nextWed);
      expect((await get('sync')).skipped, isEmpty);
      await s.repo.skipDay('pricing', mon);
      expect((await get('pricing')).skipped, isEmpty, reason: 'only repeating events have days to skip');

      final sync = await get('sync');
      final one = await s.repo.changeOneDay('sync', wed, sync.copyWith(title: 'Sync, short', start: wed.at(9), end: wed.at(9, 30)));
      expect((one.id == 'sync', one.seriesId, one.title), (false, 'sync', 'Sync, short'));
      expect(one.repeat, isNull);
      expect((await get('sync')).skipped, [wed]);
      final all = expandEvents(await eventsIn(s.store), mon, mon.addDays(13));
      expect(all.where((o) => o.event.title.startsWith('Sync') || o.event.id == 'sync').map((o) => o.key), ['${one.id}@2026-12-09', 'sync@2026-12-16']);

      await s.repo.deleteEvent('sync');
      expect((await eventsIn(s.store)).any((e) => e.id == 'sync' || e.seriesId == 'sync'), isFalse, reason: 'the changed day goes with the rest');
    });

    test('hidden calendars are remembered for me', () async {
      final s = seeded();
      expect(await s.repo.watchHidden().first, isEmpty);
      await s.repo.setHidden('north', true);
      await s.repo.setHidden('holidays', true);
      await s.repo.setHidden('north', true);
      expect(await s.repo.watchHidden().first, {'north', 'holidays'});
      await s.repo.setHidden('north', false);
      expect(await s.repo.watchHidden().first, {'holidays'});
      final other = CalendarRepository(MemoryRecordStore(me: 'mei', clock: () => 0), now: () => boardNow);
      expect(other.me, 'mei');
    });
  });

  group('Calendar screen', () {
    testWidgets('shows the board week at 1440 x 900', (tester) async {
      await open(tester);
      expect(find.text('December 2026'), findsNWidgets(2));
      expect(find.text('Week 50'), findsOneWidget);
      for (final key in const [
        'standup@2026-12-07', 'pricing@2026-12-07', 'design@2026-12-07', 'post@2026-12-08', 'icons@2026-12-08', 'sync@2026-12-09', //
        'checks@2026-12-09', 'launchday@2026-12-10', 'golive@2026-12-10', 'toast@2026-12-10', 'lookback@2026-12-11', 'plan@2026-12-11',
      ]) {
        expect(event(key), findsOneWidget, reason: key);
      }
      expect(within(event('post@2026-12-08'), '10:00 to 11:30'), findsOneWidget);
      expect(within(event('golive@2026-12-10'), '10:00'), findsOneWidget, reason: 'a short event shows only its start');
      expect(within(event('pricing@2026-12-07'), '4 people'), findsOneWidget, reason: 'the next call today');
      expect(find.bySemanticsLabel(RegExp('^Now, 10:42')), findsWidgets);

      expect(within(cal('mine'), '3'), findsOneWidget);
      expect(within(cal('north'), '6'), findsOneWidget);
      expect(within(cal('launch'), '3'), findsOneWidget);
      expect(upNext('pricing@2026-12-07'), findsOneWidget);
      expect(within(upNext('pricing@2026-12-07'), 'Pricing review'), findsOneWidget);
      expect(upNext('design@2026-12-07'), findsOneWidget);
      expect(upNext('post@2026-12-08'), findsOneWidget);
      expect(find.text('9 h 30 min'), findsOneWidget);
      expect(find.textContaining('Wednesday after 13:00'), findsOneWidget);

      // The next event is open on the right.
      expect(find.text('Mon 7 Dec, 11:00 to 12:00'), findsOneWidget);
      expect(find.text('Starts in 18 min'), findsOneWidget);
      expect(find.text('4 people'), findsNWidgets(2));
      expect(find.text('Before this meeting'), findsOneWidget);
      expect(find.text('10 min before'), findsOneWidget);
      expect(within(slot(0), 'Today'), findsOneWidget);
      expect(within(slot(0), '15:00 to 15:30'), findsOneWidget);
      expect(within(slot(1), 'Tue 8 Dec'), findsOneWidget);
      expect(within(slot(1), '9:30 to 10:00'), findsOneWidget);
      expect(within(slot(2), 'Wed 9 Dec'), findsOneWidget);
      expect(within(slot(2), '11:00 to 11:30'), findsOneWidget);
      expect(find.text('Everyone is free in all three.'), findsOneWidget);
      await close(tester);
    });

    testWidgets('fits a 1080 x 680 window: details and the editor float over the week', (tester) async {
      await open(tester, size: small);
      expect(event('lookback@2026-12-11'), findsOneWidget);
      expect(find.text('Starts in 18 min'), findsNothing, reason: 'no room for the panel until an event is picked');

      await tap(tester, event('pricing@2026-12-07'));
      expect(find.text('Starts in 18 min'), findsOneWidget);
      expect(find.byTooltip('Close details'), findsOneWidget);
      await tap(tester, event('pricing@2026-12-07'));
      expect(find.text('Starts in 18 min'), findsNothing, reason: 'a second click puts it away');

      await tap(tester, event('design@2026-12-07'));
      expect(find.text('Mon 7 Dec, 14:00 to 15:00'), findsOneWidget);
      await tap(tester, find.byTooltip('Close details'));
      expect(find.text('Mon 7 Dec, 14:00 to 15:00'), findsNothing);

      await tap(tester, find.byTooltip('New event'));
      expect(inEditor('New event'), findsOneWidget);
      await tap(tester, inEditor('Repeat'));
      await tap(tester, find.text('Every week').last);
      await tap(tester, inEditor('Stops'));
      await tap(tester, find.text('On a day').last);
      expect(inEditor('Sun 7 Mar'), findsOneWidget);
      await tap(tester, find.byTooltip('Close editor'));
      expect(find.byType(EventEditor), findsNothing);

      await tap(tester, find.text('Month'));
      expect(inMonth('pricing@2026-12-07'), findsOneWidget);
      await tap(tester, find.text('Day'));
      expect(event('pricing@2026-12-07'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a calendar switched off goes faint, cannot be clicked, and leaves the counts', (tester) async {
      await open(tester);
      await tap(tester, cal('north'));
      expect(scope(tester).read(hiddenCalendarsProvider).value, {'north'});
      expect(find.bySemanticsLabel(RegExp('^Show North Studio')), findsWidgets);
      expect(find.text('3 h 45 min'), findsOneWidget, reason: 'only meetings from calendars that are on');
      expect(upNext('design@2026-12-07'), findsNothing);
      expect(upNext('checks@2026-12-09'), findsOneWidget);
      expect(find.textContaining('Tuesday after 11:30'), findsOneWidget);

      await tester.tap(event('design@2026-12-07'), warnIfMissed: false);
      await settle(tester);
      expect(find.text('Mon 7 Dec, 14:00 to 15:00'), findsNothing);
      expect(find.text('Mon 7 Dec, 11:00 to 12:00'), findsOneWidget);

      await tap(tester, cal('north'));
      expect(scope(tester).read(hiddenCalendarsProvider).value, isEmpty);
      expect(find.text('9 h 30 min'), findsOneWidget);
      await tap(tester, event('design@2026-12-07'));
      expect(find.text('Mon 7 Dec, 14:00 to 15:00'), findsOneWidget);
      await close(tester);
    });

    testWidgets('moves through weeks, days and months', (tester) async {
      await open(tester);
      await tap(tester, find.byTooltip('Next week'));
      expect(find.text('Week 51'), findsNWidgets(2));
      expect(event('standup@2026-12-14'), findsOneWidget);
      expect(event('sync@2026-12-16'), findsOneWidget);
      expect(event('plan@2026-12-18'), findsOneWidget);
      expect(event('pricing@2026-12-07'), findsNothing);
      expect(find.text('2 h 45 min'), findsOneWidget);
      await tap(tester, find.byTooltip('Last week'));
      await tap(tester, find.byTooltip('Last week'));
      expect(find.text('Week 49'), findsNWidgets(2));
      expect(find.byKey(const ValueKey('event-standup@2026-11-30')), findsNothing, reason: 'it had not started yet');
      await tap(tester, button('Today'));
      expect(find.text('Week 50'), findsOneWidget);
      expect(event('pricing@2026-12-07'), findsOneWidget);

      await tap(tester, find.text('Day'));
      expect(find.text('Mon 7 Dec'), findsOneWidget);
      expect(event('pricing@2026-12-07'), findsOneWidget);
      expect(event('post@2026-12-08'), findsNothing);
      await tap(tester, find.byTooltip('Day after'));
      expect(event('post@2026-12-08'), findsOneWidget);
      expect(event('pricing@2026-12-07'), findsNothing);
      await tap(tester, find.byTooltip('Day before'));
      expect(event('pricing@2026-12-07'), findsOneWidget);

      await tap(tester, find.text('Month'));
      expect(find.byKey(const ValueKey('day-2026-12-07')), findsOneWidget);
      expect(inMonth('pricing@2026-12-07'), findsOneWidget);
      expect(inMonth('standup@2026-12-28'), findsOneWidget);
      expect(inMonth('launchday@2026-12-10'), findsOneWidget);
      await tap(tester, find.byTooltip('Month after'));
      expect(find.text('January 2027'), findsNWidgets(2));
      expect(inMonth('newyear@2027-01-01'), findsOneWidget);
      await tap(tester, find.byTooltip('Month before'));
      await tap(tester, find.bySemanticsLabel(RegExp('^Open Thursday 10 December')).first);
      expect(scope(tester).read(calendarModeProvider), CalMode.day);
      expect(event('golive@2026-12-10'), findsOneWidget);
      expect(event('launchday@2026-12-10'), findsOneWidget);
      await close(tester);
    });

    testWidgets('the small month picks a day and can page on its own', (tester) async {
      await open(tester);
      await tap(tester, find.bySemanticsLabel(RegExp('^Thursday 24 December')).first);
      expect(find.text('Week 52'), findsNWidgets(2));
      expect(event('standup@2026-12-21'), findsOneWidget);
      await tap(tester, find.byTooltip('Next month'));
      expect(find.text('January 2027'), findsOneWidget);
      expect(find.text('December 2026'), findsOneWidget, reason: 'the week on screen stays');
      await tap(tester, find.bySemanticsLabel(RegExp('^Friday 1 January')).first);
      expect(event('newyear@2027-01-01'), findsOneWidget);
      expect(find.text('Week 53'), findsNWidgets(2));
      await close(tester);
    });

    testWidgets('a picked event shows its details', (tester) async {
      await open(tester);
      await tap(tester, event('golive@2026-12-10'));
      expect(find.text('Thu 10 Dec, 10:00 to 10:45'), findsOneWidget);
      expect(find.text('6 people'), findsOneWidget);
      expect(find.text('No notes yet.'), findsOneWidget);
      expect(find.text('Does not repeat'), findsNothing);

      await tap(tester, event('launchday@2026-12-10'));
      expect(find.text('Thu 10 Dec, all day'), findsOneWidget);
      expect(button('Join'), findsNothing, reason: 'no call on this one');

      await tap(tester, event('sync@2026-12-09'));
      expect(find.text('Wed 9 Dec, 9:00 to 10:00'), findsOneWidget);
      expect(find.text('Every week'), findsOneWidget);

      await tap(tester, upNext('post@2026-12-08'));
      expect(find.text('Tue 8 Dec, 10:00 to 11:30'), findsOneWidget);
      expect(find.text('Only you'), findsOneWidget);

      // The alert can be changed right there.
      await tap(tester, find.text('10 min before'));
      await tap(tester, find.text('30 min before').last);
      expect((await eventOf(tester, 'post')).alertMinutes, 30);
      expect(find.text('30 min before'), findsOneWidget);
      await close(tester);
    });

    testWidgets('plain words add an event, and Undo takes it back', (tester) async {
      await open(tester);
      await tester.enterText(quickField(), 'Lunch with Mei tomorrow at 1');
      await settle(tester);
      expect(within(find.byType(QuickAdd), 'Tue 8 Dec'), findsOneWidget);
      expect(within(find.byType(QuickAdd), '13:00'), findsOneWidget);
      expect(within(find.byType(QuickAdd), 'Mei'), findsOneWidget);

      await tap(tester, button('Add'));
      final lunch = await eventNamed(tester, 'Lunch with Mei');
      expect((lunch.start, lunch.end), (DateTime(2026, 12, 8, 13), DateTime(2026, 12, 8, 14)));
      expect((lunch.calendarId, lunch.alertMinutes, lunch.allDay), ('mine', 10, false));
      expect(lunch.people, ['aina', 'mei']);
      expect(find.text('Added to Tuesday, 13:00'), findsOneWidget);
      expect(event('${lunch.id}@2026-12-08'), findsOneWidget);
      expect(within(upNext('${lunch.id}@2026-12-08'), 'New'), findsOneWidget);
      expect(within(cal('mine'), '4'), findsOneWidget);
      expect(find.text('10 h 30 min'), findsOneWidget, reason: 'the week total is worked out, not typed in');
      expect(find.text('Tue 8 Dec, 13:00 to 14:00'), findsOneWidget, reason: 'the new event is picked');
      expect(tester.widget<TextField>(quickField()).controller!.text, isEmpty);

      await tap(tester, button('Undo'));
      expect((await eventsOf(tester)).any((e) => e.title == 'Lunch with Mei'), isFalse);
      expect(tester.widget<TextField>(quickField()).controller!.text, 'Lunch with Mei tomorrow at 1');
      expect(find.text('9 h 30 min'), findsOneWidget);
      expect(within(cal('mine'), '3'), findsOneWidget);
      expect(find.text('Added to Tuesday, 13:00'), findsNothing);
      await close(tester);
    });

    testWidgets('plain words with no time make an all-day event, and Return adds it', (tester) async {
      await open(tester);
      await tester.enterText(quickField(), 'Offsite friday');
      await settle(tester);
      expect(within(find.byType(QuickAdd), 'All day'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      final e = await eventNamed(tester, 'Offsite');
      expect((e.allDay, e.firstDay, e.lastDay), (true, const Day(2026, 12, 11), const Day(2026, 12, 11)));
      expect(find.text('Added to Friday, all day'), findsOneWidget);
      expect(event('${e.id}@2026-12-11'), findsOneWidget);
      expect(find.text('Fri 11 Dec, all day'), findsOneWidget);

      // Words with nothing to name the event add nothing.
      await tester.enterText(quickField(), 'tomorrow at 1');
      await settle(tester);
      final before = (await eventsOf(tester)).length;
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect((await eventsOf(tester)).length, before);
      await close(tester);
    });

    testWidgets('the plus button makes a new event, drawn while it is made', (tester) async {
      await open(tester);
      await tap(tester, find.byTooltip('New event'));
      expect(inEditor('New event'), findsOneWidget);
      expect(textIn(tester, 'start-time-field'), '11:00', reason: 'the next full hour');
      expect(textIn(tester, 'end-time-field'), '12:00');
      expect(inEditor('Mon 7 Dec'), findsNWidgets(2));
      expect(find.byKey(const ValueKey('event-draft')), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('event-title-field')), 'Press call');
      await settle(tester);
      expect(within(find.byKey(const ValueKey('event-draft')), 'Press call'), findsOneWidget);
      final before = (await eventsOf(tester)).length;
      await tap(tester, button('Save'));
      final all = await eventsOf(tester);
      expect(all.length, before + 1);
      final made = all.firstWhere((e) => e.title == 'Press call');
      expect((made.start, made.end, made.calendarId, made.alertMinutes), (mon.at(11), mon.at(12), 'mine', 10));
      expect(made.people, ['aina']);
      expect(find.byType(EventEditor), findsNothing);
      expect(find.byKey(const ValueKey('event-draft')), findsNothing);
      expect(find.text('Only you'), findsOneWidget);

      // It is at the same time as "Pricing review", so the two share the column.
      final a = tester.getRect(event('pricing@2026-12-07'));
      final b = tester.getRect(event('${made.id}@2026-12-07'));
      final full = tester.getRect(event('standup@2026-12-07'));
      expect(a.width, lessThan(full.width * .55));
      expect(b.width, lessThan(full.width * .55));
      expect((a.left - b.left).abs(), greaterThan(a.width * .9));
      expect(a.overlaps(b), isFalse);

      await tap(tester, find.byTooltip('New event'));
      await tester.enterText(find.byKey(const ValueKey('event-title-field')), 'Never mind');
      await tap(tester, button('Cancel'));
      expect((await eventsOf(tester)).any((e) => e.title == 'Never mind'), isFalse);
      expect(find.byKey(const ValueKey('event-draft')), findsNothing);
      await close(tester);
    });

    testWidgets('a double click or a drag on the week starts a new event there', (tester) async {
      await open(tester);
      final post = tester.getRect(event('post@2026-12-08'));
      final hour = (post.height + 2) / 1.5;
      final at = Offset(post.center.dx, post.top + 3 * hour + 6);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(at);
      await settle(tester);
      expect(inEditor('New event'), findsOneWidget);
      expect(inEditor('Tue 8 Dec'), findsNWidgets(2));
      expect((textIn(tester, 'start-time-field'), textIn(tester, 'end-time-field')), ('13:00', '14:00'));
      await tap(tester, button('Cancel'));

      final checks = tester.getRect(event('checks@2026-12-09'));
      await mouseDrag(tester, Offset(checks.center.dx, checks.top + 2 * hour + 3), Offset(0, hour * 1.5));
      expect(inEditor('New event'), findsOneWidget);
      expect(inEditor('Wed 9 Dec'), findsNWidgets(2));
      expect((textIn(tester, 'start-time-field'), textIn(tester, 'end-time-field')), ('14:00', '15:30'));
      await tester.enterText(find.byKey(const ValueKey('event-title-field')), 'Walk');
      await tap(tester, button('Save'));
      final walk = await eventNamed(tester, 'Walk');
      expect((walk.start, walk.end), (DateTime(2026, 12, 9, 14), DateTime(2026, 12, 9, 15, 30)));

      // A double click in the all-day row starts an all-day event.
      final allDay = tester.getRect(event('launchday@2026-12-10'));
      final spot = Offset(post.center.dx, allDay.center.dy);
      await tester.tapAt(spot);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(spot);
      await settle(tester);
      expect(inEditor('New event'), findsOneWidget);
      expect(find.byKey(const ValueKey('start-time-field')), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('event-title-field')), 'Day off');
      await tap(tester, button('Save'));
      final off = await eventNamed(tester, 'Day off');
      expect((off.allDay, off.firstDay), (true, const Day(2026, 12, 8)));
      await close(tester);
    });

    testWidgets('edit changes the name, time, place, people, calendar, alert, call and notes', (tester) async {
      await open(tester);
      await tap(tester, event('design@2026-12-07'));
      await tap(tester, find.byTooltip('Edit event'));
      expect(inEditor('Edit event'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('event-title-field')), 'Design review');
      await tester.enterText(find.byKey(const ValueKey('start-time-field')), '15:00');
      await settle(tester);
      expect(textIn(tester, 'end-time-field'), '16:00', reason: 'the end moves with the start');
      await tester.enterText(find.byKey(const ValueKey('end-time-field')), '16.30');
      await tester.enterText(find.byKey(const ValueKey('event-place-field')), 'Room 2');
      await tester.enterText(find.byKey(const ValueKey('event-notes-field')), 'Bring the mock-ups');
      await settle(tester);

      await tap(tester, inEditor('Calendar'));
      await tap(tester, find.text('Launch').last);
      await tap(tester, find.byTooltip('Add or remove people'));
      await tap(tester, find.text('Mei Tanaka'));
      await tap(tester, find.byTooltip('Add or remove people'));
      await tap(tester, find.text('Sofia Marin'));
      await tap(tester, inEditor('Alert'));
      await tap(tester, find.text('1 hour before').last);
      await tester.ensureVisible(find.descendant(of: find.byType(EventEditor), matching: find.byType(WSwitch)).last);
      await tap(tester, find.descendant(of: find.byType(EventEditor), matching: find.byType(WSwitch)).last);
      await tap(tester, button('Save'));

      final e = await eventOf(tester, 'design');
      expect((e.title, e.start, e.end), ('Design review', mon.at(15), mon.at(16, 30)));
      expect((e.place, e.notes, e.calendarId, e.alertMinutes, e.call), ('Room 2', 'Bring the mock-ups', 'launch', 60, false));
      expect(e.people, ['aina', 'mei', 'ravi']);
      expect(find.byType(EventEditor), findsNothing);
      expect(find.text('Mon 7 Dec, 15:00 to 16:30'), findsOneWidget);
      expect(find.text('Room 2'), findsOneWidget);
      expect(find.text('Bring the mock-ups'), findsOneWidget);
      expect(within(cal('launch'), '4'), findsOneWidget);
      expect(within(cal('north'), '5'), findsOneWidget);
      await close(tester);
    });

    testWidgets('the editor says what is wrong and saves nothing until it is fixed', (tester) async {
      await open(tester);
      await tap(tester, event('design@2026-12-07'));
      await tap(tester, find.byTooltip('Edit event'));
      await tester.enterText(find.byKey(const ValueKey('start-time-field')), 'abc');
      await tap(tester, button('Save'));
      expect(find.text('Use a time like 13:00.'), findsOneWidget);
      expect((await eventOf(tester, 'design')).start, mon.at(14));

      await tester.enterText(find.byKey(const ValueKey('start-time-field')), '14:00');
      await tester.enterText(find.byKey(const ValueKey('end-time-field')), '13:00');
      await tap(tester, button('Save'));
      expect(find.text('The end must be after the start.'), findsOneWidget);
      expect((await eventOf(tester, 'design')).end, mon.at(15));

      await tester.enterText(find.byKey(const ValueKey('end-time-field')), '5pm');
      await tap(tester, button('Save'));
      expect((await eventOf(tester, 'design')).end, mon.at(17));
      expect(find.byType(EventEditor), findsNothing);
      await close(tester);
    });

    testWidgets('a new event can repeat: every 2 weeks on Monday and Wednesday, 9 times', (tester) async {
      await open(tester);
      await tap(tester, find.byTooltip('New event'));
      await tester.enterText(find.byKey(const ValueKey('event-title-field')), 'Yoga');
      await tap(tester, inEditor('Repeat'));
      await tap(tester, find.text('Every week').last);
      await tap(tester, find.byTooltip('More gap'));
      expect(inEditor('weeks'), findsOneWidget);
      await tap(tester, inEditor('W'));
      await tap(tester, inEditor('M'));
      await tap(tester, inEditor('Stops'));
      await tap(tester, find.text('On a day').last);
      expect(inEditor('Sun 7 Mar'), findsOneWidget);
      await tap(tester, inEditor('Stops'));
      await tap(tester, find.text('After some times').last);
      await tap(tester, find.byTooltip('Less times'));
      await tap(tester, button('Save'));

      final yoga = await eventNamed(tester, 'Yoga');
      final r = yoga.repeat!;
      expect((r.freq, r.interval, r.count), (Freq.weekly, 2, 9));
      expect(r.weekdays, [1, 3], reason: 'the start day cannot be switched off');
      expect(r.until, isNull);
      expect(find.text('Every 2 weeks on Mon, Wed, 9 times'), findsOneWidget);
      expect(event('${yoga.id}@2026-12-07'), findsOneWidget);
      expect(event('${yoga.id}@2026-12-09'), findsOneWidget);
      await tap(tester, find.byTooltip('Next week'));
      expect(find.byKey(ValueKey('event-${yoga.id}@2026-12-14')), findsNothing);
      await tap(tester, find.byTooltip('Next week'));
      expect(event('${yoga.id}@2026-12-21'), findsOneWidget);
      expect(event('${yoga.id}@2026-12-23'), findsOneWidget);
      await close(tester);
    });

    testWidgets('one day of a repeating event can be changed, or all of them', (tester) async {
      await open(tester);
      await tap(tester, event('sync@2026-12-09'));
      await tap(tester, find.byTooltip('Edit event'));
      expect(inEditor('This event'), findsOneWidget);
      expect(inEditor('Repeat'), findsNothing, reason: 'one day has no repeat rule');
      await tester.enterText(find.byKey(const ValueKey('event-title-field')), 'Sync, short');
      await tester.enterText(find.byKey(const ValueKey('end-time-field')), '9:30');
      await tap(tester, button('Save'));
      final sync = await eventOf(tester, 'sync');
      expect(sync.title, 'Weekly sync');
      expect(sync.skipped, [const Day(2026, 12, 9)]);
      final one = await eventNamed(tester, 'Sync, short');
      expect((one.seriesId, one.start, one.end), ('sync', DateTime(2026, 12, 9, 9), DateTime(2026, 12, 9, 9, 30)));
      expect(one.repeat, isNull);
      expect(event('sync@2026-12-09'), findsNothing);
      expect(event('${one.id}@2026-12-09'), findsOneWidget);

      await tap(tester, event('standup@2026-12-07'));
      await tap(tester, find.byTooltip('Edit event'));
      await tap(tester, inEditor('All events'));
      expect(inEditor('Repeat'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('event-title-field')), 'Daily stand-up');
      await tap(tester, inEditor('Repeat'));
      await tap(tester, find.text('Every day').last);
      await tap(tester, button('Save'));
      final standup = await eventOf(tester, 'standup');
      expect((standup.title, standup.repeat!.freq), ('Daily stand-up', Freq.daily));
      expect(standup.skipped, isEmpty);
      expect(event('standup@2026-12-08'), findsOneWidget);
      expect(event('standup@2026-12-11'), findsOneWidget);
      await close(tester);
    });

    testWidgets('delete: one day, every day, a plain event, and from the editor', (tester) async {
      await open(tester);
      await tap(tester, event('sync@2026-12-09'));
      await tap(tester, find.byTooltip('More'));
      await tap(tester, find.text('Delete this event'));
      expect((await eventOf(tester, 'sync')).skipped, [const Day(2026, 12, 9)]);
      expect(event('sync@2026-12-09'), findsNothing);

      await tap(tester, event('plan@2026-12-11'));
      await tap(tester, find.byTooltip('More'));
      await tap(tester, find.text('Delete all events'));
      expect((await eventsOf(tester)).any((e) => e.id == 'plan'), isFalse);
      expect(event('plan@2026-12-11'), findsNothing);

      await tap(tester, event('toast@2026-12-10'));
      await tap(tester, find.byTooltip('More'));
      expect(find.text('Delete this event'), findsNothing);
      await tap(tester, find.text('Delete event'));
      expect((await eventsOf(tester)).any((e) => e.id == 'toast'), isFalse);

      await tap(tester, event('design@2026-12-07'));
      await tap(tester, find.byTooltip('Edit event'));
      await tap(tester, button('Delete'));
      expect(find.text('Delete “Design check”?'), findsOneWidget);
      await tap(tester, button('Cancel').last);
      expect((await eventsOf(tester)).any((e) => e.id == 'design'), isTrue);
      await tap(tester, button('Delete'));
      await tap(tester, button('Delete').last);
      expect((await eventsOf(tester)).any((e) => e.id == 'design'), isFalse);
      expect(find.byType(EventEditor), findsNothing);
      expect(event('design@2026-12-07'), findsNothing);
      expect(find.text('Mon 7 Dec, 11:00 to 12:00'), findsOneWidget, reason: 'the panel goes back to the next event');
      await close(tester);
    });

    testWidgets('an event dragged with the mouse moves to that day and time', (tester) async {
      await open(tester);
      final post = tester.getRect(event('post@2026-12-08'));
      final checks = tester.getRect(event('checks@2026-12-09'));
      final hour = checks.height + 2;
      final column = checks.left - post.left;

      await mouseDrag(tester, tester.getCenter(event('icons@2026-12-08')), Offset(column, hour));
      final icons = await eventOf(tester, 'icons');
      expect((icons.start, icons.end), (DateTime(2026, 12, 9, 16, 30), DateTime(2026, 12, 9, 17, 30)));
      expect(event('icons@2026-12-09'), findsOneWidget);

      // It snaps to quarter hours.
      await mouseDrag(tester, tester.getCenter(event('lookback@2026-12-11')), Offset(0, hour * .3));
      expect((await eventOf(tester, 'lookback')).start, DateTime(2026, 12, 11, 11, 15));

      // Dragging one day of a repeating event moves only that day.
      await mouseDrag(tester, tester.getCenter(event('standup@2026-12-07')), Offset(column, 0));
      final standup = await eventOf(tester, 'standup');
      expect(standup.start, mon.at(9, 30));
      expect(standup.skipped, [mon]);
      final moved = (await eventsOf(tester)).firstWhere((e) => e.seriesId == 'standup');
      expect((moved.start, moved.end), (DateTime(2026, 12, 8, 9, 30), DateTime(2026, 12, 8, 10, 15)));
      expect(moved.repeat, isNull);
      await close(tester);
    });

    testWidgets('a free time can be picked and added as a follow-up', (tester) async {
      await open(tester);
      await tap(tester, slot(1));
      expect(find.text('Picked Tue 8 Dec, 9:30.'), findsOneWidget);
      await tap(tester, slot(1));
      expect(find.text('Everyone is free in all three.'), findsOneWidget, reason: 'a second click lets go of it');
      expect(button('Add follow-up'), findsNothing);

      await tap(tester, slot(1));
      await tap(tester, button('Add follow-up'));
      final made = await eventNamed(tester, 'Follow-up: Pricing review');
      expect((made.start, made.end), (DateTime(2026, 12, 8, 9, 30), DateTime(2026, 12, 8, 10)));
      expect(made.people.toSet(), {'aina', 'mei', 'daniel', 'ravi'});
      expect(event('${made.id}@2026-12-08'), findsOneWidget);
      expect(find.text('Tue 8 Dec, 9:30 to 10:00'), findsOneWidget);
      await close(tester);
    });

    testWidgets('controls that need other parts of the app are off, with a reason, until wired', (tester) async {
      await open(tester);
      WButton b(String label) => tester.widget<WButton>(button(label));
      expect(b('Join').onTap, isNull);
      expect(b('Message').onTap, isNull);
      expect(b('Listen').onTap, isNull);
      expect(b('Open doc').onTap, isNull);
      expect(find.byTooltip('Calls are not set up yet'), findsOneWidget);
      expect(find.byTooltip('Chat is not set up yet'), findsOneWidget);
      expect(find.byTooltip('Reading aloud is not set up yet'), findsOneWidget);
      expect(find.byTooltip('Opening this is not set up yet'), findsWidgets);

      await tap(tester, event('design@2026-12-07'));
      expect(b('Get me ready').onTap, isNull);
      expect(find.byTooltip('AI is not set up yet'), findsOneWidget);
      await tester.tap(find.text('Get me ready'), warnIfMissed: false);
      await settle(tester);
      expect(scope(tester).read(calendarBriefsProvider).value!.keys, ['pricing'], reason: 'nothing is faked');
      expect(find.text('No notes yet.'), findsOneWidget);
      await close(tester);
    });

    testWidgets('wired controls call the other parts of the app', (tester) async {
      final joined = <String>[], messaged = <String>[], heard = <String>[], opened = <String>[];
      final answer = Completer<EventBrief>();
      await open(tester, overrides: [
        calendarJoinCallProvider.overrideWithValue((e) => joined.add(e.id)),
        calendarMessageProvider.overrideWithValue((e) => messaged.add(e.id)),
        calendarListenProvider.overrideWithValue((e, brief) => heard.add('${e.id}: ${brief.points.length}')),
        calendarOpenLinkProvider.overrideWithValue((l) => opened.add('${l.kind} ${l.label}')),
        calendarPrepareProvider.overrideWithValue((e) {
          expect(e.id, 'design');
          return answer.future;
        }),
      ]);
      await tap(tester, button('Join'));
      await tap(tester, button('Message'));
      await tap(tester, button('Listen'));
      await tap(tester, button('Open doc'));
      await tester.tapOnText(find.textRange.ofSubstring('launch, 10:24'));
      await settle(tester);
      expect(joined, ['pricing']);
      expect(messaged, ['pricing']);
      expect(heard, ['pricing: 3']);
      expect(opened, ['doc Pricing page', 'chat launch, 10:24']);

      await tap(tester, event('design@2026-12-07'));
      await tester.tap(button('Get me ready'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Getting you ready…'), findsOneWidget);
      answer.complete(const EventBrief(eventId: 'whatever', onDevice: true, points: [BriefPoint('Sofia sent new mock-ups.'), BriefPoint('Two icons still need a dark version.')]));
      await settle(tester);
      expect(find.text('Before this meeting'), findsOneWidget);
      expect(find.text('On this Mac'), findsOneWidget);
      expect(find.textContaining('Sofia sent new mock-ups.'), findsOneWidget);
      final saved = scope(tester).read(calendarBriefsProvider).value!;
      expect(saved.keys.toSet(), {'pricing', 'design'}, reason: 'saved under the event it was asked for');
      expect(saved['design']!.points.length, 2);
      await close(tester);
    });

    testWidgets('a failed AI answer says so and saves nothing', (tester) async {
      await open(tester, overrides: [
        calendarPrepareProvider.overrideWithValue((e) => Future<EventBrief>.error(StateError('offline'))),
      ]);
      await tap(tester, event('design@2026-12-07'));
      await tap(tester, button('Get me ready'));
      expect(find.text('AI could not do this. Try again.'), findsOneWidget);
      expect(scope(tester).read(calendarBriefsProvider).value!.keys, ['pricing']);
      await close(tester);
    });

    testWidgets('time passing moves the now line and the words about the next event', (tester) async {
      var now = boardNow;
      await open(tester, clock: () => now);
      expect(find.text('Starts in 18 min'), findsOneWidget);
      now = DateTime(2026, 12, 7, 11, 5);
      await tester.pump(const Duration(minutes: 1));
      await settle(tester);
      expect(find.text('Happening now'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('^Now, 11:05')), findsWidgets);
      await close(tester);
    });
  });
}
