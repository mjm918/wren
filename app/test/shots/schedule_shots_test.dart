// Planning a meeting, drawn to PNG files. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/schedule_shots_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/calendar/calendar_state.dart';
import 'package:wren/features/calendar/kit/pickers.dart';
import 'package:wren/features/meetings/demo_call.dart';
import 'package:wren/features/meetings/guests_state.dart';
import 'package:wren/features/meetings/meeting_plans.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/features/meetings/schedule_sheet.dart';
import 'package:wren/links/app_links.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/controls.dart';

import '../fakes/fake_guest_door.dart';
import 'shot_helper.dart';

Future<void> _wait(WidgetTester t, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() => shotGroup(() {
  final now = DateTime(2026, 12, 7, 10, 42);

  /// The whole window on the Meetings page, with the links of the real app.
  Future<void> shot(WidgetTester t, String name, {required bool dark, Size size = const Size(1440, 900), Future<void> Function(ProviderContainer app)? act}) async {
    final key = GlobalKey();
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = size * 2;
    addTearDown(t.view.reset);
    debugDisableShadows = false;
    // Copying answers at once, as on a real computer.
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    final door = FakeGuestDoor();
    final meetings = DemoMeetingsRepository(now: () => now);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...appLinks(),
          clockProvider.overrideWithValue(() => now),
          callConnectorProvider.overrideWithValue(KeyedConnector(KeyedSession(now))),
          meetingsRepositoryProvider.overrideWithValue(meetings),
          guestDoorProvider.overrideWithValue((roomId) => door),
          sectionProvider.overrideWith(() => Val(Section.meetings)),
          themeModeProvider.overrideWith(() => Val(dark ? ThemeMode.dark : ThemeMode.light)),
          fakeTrafficLightsProvider.overrideWith(() => Val(true)),
        ],
        child: RepaintBoundary(
          key: key,
          child: const WrenApp(home: AppShell()),
        ),
      ),
    );
    await _wait(t, 1000);
    final app = ProviderScope.containerOf(t.element(find.byType(AppShell)));
    await act?.call(app);
    await _wait(t, 1200);
    final box = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async {
      final image = await box.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$shotsDir/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    });
    debugDisableShadows = true;
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f);
    await _wait(t, 600);
  }

  /// Opens the sheet and fills it in: Budget talk, Thursday 24 December, 15:00, 45 minutes.
  Future<void> fill(WidgetTester t) async {
    await tap(t, find.text('Pick a time'));
    await t.enterText(find.byKey(const ValueKey('meeting-name-field')), 'Budget talk');
    await tap(t, find.descendant(of: find.byType(ScheduleSheet), matching: find.byType(DayButton)));
    await tap(t, find.bySemanticsLabel(RegExp('^Thursday 24 December')).last);
    await t.enterText(find.byKey(const ValueKey('meeting-start-field')), '15:00');
    await tap(t, find.descendant(of: find.byType(ScheduleSheet), matching: find.text('Length')));
    await tap(t, find.text('45 min').last);
    // Out of the time field, so the picture has no typing marks in it.
    await tap(t, find.descendant(of: find.byType(ScheduleSheet), matching: find.text('Schedule a meeting')));
  }

  Future<void> plan(WidgetTester t) async {
    await fill(t);
    await tap(t, find.widgetWithText(WButton, 'Schedule'));
  }

  for (final dark in [false, true]) {
    final look = dark ? 'dark' : 'light';
    testWidgets('start page $look', (t) => shot(t, '1-start-$look', dark: dark));
    testWidgets('start page, smallest window $look', (t) => shot(t, '1-start-small-$look', dark: dark, size: const Size(1080, 680)));
    testWidgets('the sheet $look', (t) => shot(t, '2-sheet-$look', dark: dark, act: (_) => fill(t)));
    testWidgets(
      'the sheet, day picker $look',
      (t) => shot(
        t,
        '2-sheet-day-$look',
        dark: dark,
        act: (_) async {
          await tap(t, find.text('Pick a time'));
          await tap(t, find.descendant(of: find.byType(ScheduleSheet), matching: find.byType(DayButton)));
        },
      ),
    );
    testWidgets(
      'the sheet, calendar menu $look',
      (t) => shot(
        t,
        '2-sheet-calendar-$look',
        dark: dark,
        act: (_) async {
          await tap(t, find.text('Pick a time'));
          await tap(t, find.byKey(const ValueKey('meeting-calendar-line')));
        },
      ),
    );
    testWidgets(
      'the sheet, length menu $look',
      (t) => shot(
        t,
        '2-sheet-length-$look',
        dark: dark,
        act: (_) async {
          await tap(t, find.text('Pick a time'));
          await tap(t, find.descendant(of: find.byType(ScheduleSheet), matching: find.text('Length')));
        },
      ),
    );
    testWidgets(
      'the sheet, a time in the past $look',
      (t) => shot(
        t,
        '2-sheet-past-$look',
        dark: dark,
        act: (_) async {
          await tap(t, find.text('Pick a time'));
          await t.enterText(find.byKey(const ValueKey('meeting-start-field')), '9:00');
          await tap(t, find.widgetWithText(WButton, 'Schedule'));
        },
      ),
    );
    testWidgets('planned, with the invitation $look', (t) => shot(t, '3-planned-$look', dark: dark, act: (_) => plan(t)));
    testWidgets('planned, smallest window $look', (t) => shot(t, '3-planned-small-$look', dark: dark, size: const Size(1080, 680), act: (_) => plan(t)));
    testWidgets(
      'planned, copied $look',
      (t) => shot(
        t,
        '3-planned-copied-$look',
        dark: dark,
        act: (_) async {
          await plan(t);
          await t.tap(find.widgetWithText(WButton, 'Copy invitation'));
          await t.pump(const Duration(milliseconds: 300));
        },
      ),
    );
    testWidgets(
      'the row and its menu $look',
      (t) => shot(
        t,
        '4-menu-$look',
        dark: dark,
        act: (_) async {
          await plan(t);
          await tap(t, find.widgetWithText(WButton, 'Done'));
          await tap(t, find.byTooltip('More for Budget talk'));
        },
      ),
    );
    testWidgets(
      'the row says it copied $look',
      (t) => shot(
        t,
        '4-row-copied-$look',
        dark: dark,
        act: (_) async {
          await plan(t);
          await tap(t, find.widgetWithText(WButton, 'Done'));
          await tap(t, find.byTooltip('More for Budget talk'));
          await t.tap(find.text('Copy invitation'));
          await t.pump(const Duration(milliseconds: 300));
        },
      ),
    );
    testWidgets(
      'change time $look',
      (t) => shot(
        t,
        '4-change-$look',
        dark: dark,
        act: (_) async {
          await plan(t);
          await tap(t, find.widgetWithText(WButton, 'Done'));
          await tap(t, find.byTooltip('More for Budget talk'));
          await tap(t, find.text('Change time'));
        },
      ),
    );
    testWidgets(
      'the cancel question $look',
      (t) => shot(
        t,
        '5-cancel-$look',
        dark: dark,
        act: (_) async {
          await plan(t);
          await tap(t, find.widgetWithText(WButton, 'Done'));
          await tap(t, find.byTooltip('More for Budget talk'));
          await tap(t, find.text('Cancel meeting'));
        },
      ),
    );
    testWidgets(
      'in a call, the Invite panel $look',
      (t) => shot(
        t,
        '6-invite-$look',
        dark: dark,
        act: (app) async {
          final made = await app.read(meetingsRepositoryProvider).startInstant('Launch plan');
          await app.read(activeCallProvider.notifier).join(made.target, meeting: made);
          await _wait(t, 800);
          await app.read(callGuestsProvider.notifier).linkToShare();
          await _wait(t, 400);
          await tap(t, find.text('Invite'));
        },
      ),
    );
    testWidgets(
      'in a call, alone $look',
      (t) => shot(
        t,
        '6-alone-$look',
        dark: dark,
        act: (app) async {
          final made = await app.read(meetingsRepositoryProvider).startInstant('Launch plan');
          await app.read(activeCallProvider.notifier).join(made.target, meeting: made);
          await _wait(t, 800);
        },
      ),
    );
    testWidgets(
      'the calendar entry $look',
      (t) => shot(
        t,
        '7-calendar-$look',
        dark: dark,
        act: (app) async {
          final made = await app.read(meetingPlansProvider).schedule(title: 'Budget talk', start: DateTime(2026, 12, 9, 15), length: const Duration(minutes: 45));
          final entry = (await app.read(calendarRepositoryProvider).eventsOfMeeting(made.meeting.code)).single;
          app.read(sectionProvider.notifier).set(Section.calendar);
          await _wait(t, 1000);
          await tap(t, find.byKey(ValueKey('event-${entry.id}@2026-12-09')));
        },
      ),
    );
    testWidgets(
      'the calendar entry, delete question $look',
      (t) => shot(
        t,
        '7-calendar-delete-$look',
        dark: dark,
        act: (app) async {
          final made = await app.read(meetingPlansProvider).schedule(title: 'Budget talk', start: DateTime(2026, 12, 9, 15), length: const Duration(minutes: 45));
          final entry = (await app.read(calendarRepositoryProvider).eventsOfMeeting(made.meeting.code)).single;
          app.read(sectionProvider.notifier).set(Section.calendar);
          await _wait(t, 1000);
          await tap(t, find.byKey(ValueKey('event-${entry.id}@2026-12-09')));
          await tap(t, find.byTooltip('More'));
          await tap(t, find.text('Delete event'));
        },
      ),
    );
  }
});
