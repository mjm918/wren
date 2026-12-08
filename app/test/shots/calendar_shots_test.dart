// The Calendar screen, drawn to PNG files. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/calendar_shots_test.dart
import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/calendar/calendar_screen.dart';
import 'package:wren/features/calendar/calendar_state.dart';
import 'package:wren/features/calendar/kit/day.dart';
import 'package:wren/features/calendar/models.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

import 'shot_helper.dart';

/// The date and time on the design board: Monday 7 December 2026, 10:42.
final boardNow = DateTime(2026, 12, 7, 10, 42);

/// The board is drawn with every part of the app in place, so the hooks to
/// other parts are filled with stand-ins here.
List<Override> wired({Future<EventBrief> Function()? prepare}) => [
      clockProvider.overrideWithValue(() => boardNow),
      calendarJoinCallProvider.overrideWithValue((_) {}),
      calendarMessageProvider.overrideWithValue((_) {}),
      calendarListenProvider.overrideWithValue((_, _) {}),
      calendarOpenLinkProvider.overrideWithValue((_) {}),
      calendarPrepareProvider.overrideWithValue(
        (e) => prepare?.call() ?? Future.value(EventBrief(eventId: e.id, onDevice: true, points: const [BriefPoint('Everything is ready to ship.')])),
      ),
    ];

Finder event(String key) => find.byKey(ValueKey('event-$key'));

/// Lets the motion from the last step finish.
Future<void> rest(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() => shotGroup(() {
      const s = CalendarScreen();
      const small = Size(1080, 680);
      const typed = 'Lunch with Mei tomorrow at 1';

      Future<void> type(WidgetTester t) async {
        await t.enterText(find.widgetWithText(TextField, 'Try: Lunch with Mei tomorrow at 1'), typed);
      }

      Future<void> add(WidgetTester t) async {
        await type(t);
        await rest(t);
        await t.tap(find.text('Add'));
      }

      testWidgets('calendar dark', (t) => shotScreen(t, 'calendar-dark', dark: true, screen: s, section: Section.calendar, overrides: wired(), act: type));
      testWidgets('calendar light', (t) => shotScreen(t, 'calendar-light', dark: false, screen: s, section: Section.calendar, overrides: wired(), act: type));
      testWidgets('calendar empty field', (t) => shotScreen(t, 'calendar-rest-dark', dark: true, screen: s, section: Section.calendar, overrides: wired()));
      testWidgets(
        'calendar small dark',
        (t) => shotScreen(t, 'calendar-small-dark', dark: true, screen: s, section: Section.calendar, size: small, overrides: wired()),
      );
      testWidgets(
        'calendar small with details',
        (t) => shotScreen(t, 'calendar-small-details-dark', dark: true, screen: s, section: Section.calendar, size: small, overrides: wired(), act: (t) async {
          await t.tap(event('pricing@2026-12-07'));
        }),
      );
      testWidgets(
        'hooks not wired',
        (t) => shotScreen(t, 'calendar-unwired-light', dark: false, screen: s, section: Section.calendar, overrides: [
          clockProvider.overrideWithValue(() => boardNow),
        ]),
      );
      testWidgets(
        'event added in plain words, another event picked, a time picked',
        (t) => shotScreen(t, 'calendar-added-light', dark: false, screen: s, section: Section.calendar, overrides: wired(), act: (t) async {
          await add(t);
          await rest(t);
          await t.tap(event('golive@2026-12-10'));
          await rest(t);
          await t.tap(find.byKey(const ValueKey('slot-1')));
        }),
      );
      testWidgets(
        'event added, dark',
        (t) => shotScreen(t, 'calendar-added-dark', dark: true, screen: s, section: Section.calendar, overrides: wired(), act: add),
      );
      testWidgets(
        'all-day event picked',
        (t) => shotScreen(t, 'calendar-allday-dark', dark: true, screen: s, section: Section.calendar, overrides: wired(), act: (t) async {
          await t.tap(event('launchday@2026-12-10'));
        }),
      );
      testWidgets(
        'calendars switched off',
        (t) => shotScreen(t, 'calendar-hidden-dark', dark: true, screen: s, section: Section.calendar, overrides: wired(), act: (t) async {
          await t.tap(find.byKey(const ValueKey('cal-north')));
          await rest(t);
          await t.tap(find.byKey(const ValueKey('cal-holidays')));
        }),
      );
      testWidgets(
        'new event editor',
        (t) => shotScreen(t, 'calendar-new-dark', dark: true, screen: s, section: Section.calendar, overrides: wired(), act: (t) async {
          final grid = t.getRect(event('checks@2026-12-09'));
          // Drag on empty space under "Final checks": Wednesday, 14:00 to 15:30.
          final from = Offset(grid.center.dx, grid.bottom + grid.height + 4);
          final g = await t.startGesture(from, kind: PointerDeviceKind.mouse);
          await t.pump(const Duration(milliseconds: 50));
          await g.moveBy(Offset(0, grid.height * .7));
          await t.pump(const Duration(milliseconds: 50));
          await g.moveBy(Offset(0, grid.height * .8));
          await t.pump(const Duration(milliseconds: 50));
          await g.up();
          await rest(t);
          await t.enterText(find.byKey(const ValueKey('event-title-field')), 'Press call');
        }),
      );
      testWidgets(
        'editing a repeating event',
        (t) => shotScreen(t, 'calendar-edit-light', dark: false, screen: s, section: Section.calendar, overrides: wired(), act: (t) async {
          await t.tap(event('sync@2026-12-09'));
          await rest(t);
          await t.tap(find.byTooltip('Edit event'));
          await rest(t);
          await t.tap(find.text('All events'));
        }),
      );
      testWidgets(
        'month view',
        (t) => shotScreen(t, 'calendar-month-dark', dark: true, screen: s, section: Section.calendar, overrides: [
          ...wired(),
          calendarModeProvider.overrideWith(() => Val(CalMode.month)),
        ]),
      );
      testWidgets(
        'month view light',
        (t) => shotScreen(t, 'calendar-month-light', dark: false, screen: s, section: Section.calendar, overrides: [
          ...wired(),
          calendarModeProvider.overrideWith(() => Val(CalMode.month)),
        ]),
      );
      testWidgets(
        'day view',
        (t) => shotScreen(t, 'calendar-day-dark', dark: true, screen: s, section: Section.calendar, overrides: [
          ...wired(),
          calendarModeProvider.overrideWith(() => Val(CalMode.day)),
        ]),
      );
      testWidgets(
        'next week, with repeating events',
        (t) => shotScreen(t, 'calendar-next-week-light', dark: false, screen: s, section: Section.calendar, overrides: [
          ...wired(),
          calendarFocusProvider.overrideWith(() => Val<Day?>(const Day(2026, 12, 14))),
        ]),
      );
      testWidgets(
        'ai is getting notes ready',
        (t) => shotScreen(t, 'calendar-busy-dark', dark: true, screen: s, section: Section.calendar, overrides: wired(prepare: () => Completer<EventBrief>().future), act: (t) async {
          await t.tap(event('design@2026-12-07'));
          await rest(t);
          await t.tap(find.text('Get me ready'));
        }),
      );
      testWidgets(
        'small window, month',
        (t) => shotScreen(t, 'calendar-small-month-light', dark: false, screen: s, section: Section.calendar, size: small, overrides: [
          ...wired(),
          calendarModeProvider.overrideWith(() => Val(CalMode.month)),
        ]),
      );
    });
