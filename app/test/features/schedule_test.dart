// Planning a meeting for later, seen through the whole window: the sheet,
// the row under "Coming up", the calendar entry and the invitation.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/calendar/calendar_state.dart';
import 'package:wren/features/calendar/event_editor.dart';
import 'package:wren/features/calendar/kit/pickers.dart';
import 'package:wren/features/calendar/models.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/call_view.dart';
import 'package:wren/features/meetings/demo_call.dart';
import 'package:wren/features/meetings/guest_door.dart';
import 'package:wren/features/meetings/guest_link.dart';
import 'package:wren/features/meetings/guests_state.dart';
import 'package:wren/features/meetings/invitation.dart';
import 'package:wren/features/meetings/meeting_plans.dart';
import 'package:wren/features/meetings/meetings_home.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/features/meetings/schedule_sheet.dart';
import 'package:wren/links/app_links.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/controls.dart';

import '../fakes/fake_guest_door.dart';

/// A Monday morning, as on the design board.
final now = DateTime(2026, 12, 7, 10, 42);

Future<void> wait(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 50; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late FakeGuestDoor door;
  late KeyedSession session;
  late DemoMeetingsRepository meetings;
  final copied = <String>[];

  setUp(() {
    door = FakeGuestDoor();
    session = KeyedSession(now);
    meetings = DemoMeetingsRepository(now: () => now);
    copied.clear();
  });

  List<Override> overrides({bool guests = true, DateTime Function()? clock}) => [
    // The links between Meetings and Calendar, as in the real app.
    ...appLinks(),
    clockProvider.overrideWithValue(clock ?? () => now),
    callConnectorProvider.overrideWithValue(KeyedConnector(session)),
    meetingsRepositoryProvider.overrideWithValue(meetings),
    if (guests) guestDoorProvider.overrideWithValue((roomId) => door),
  ];

  /// The whole window on the Meetings page, with no call on.
  Future<ProviderContainer> open(WidgetTester tester, {Size size = const Size(1440, 900), bool guests = true, DateTime Function()? clock}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...overrides(guests: guests, clock: clock), sectionProvider.overrideWith(() => Val(Section.meetings))],
        child: const WrenApp(home: AppShell()),
      ),
    );
    await wait(tester, 1000);
    return ProviderScope.containerOf(tester.element(find.byType(AppShell)));
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.tap(f);
    await wait(tester);
  }

  Finder inSheet(Finder f) => find.descendant(of: find.byType(ScheduleSheet), matching: f);
  Finder button(String label) => find.widgetWithText(WButton, label);
  const nameField = ValueKey('meeting-name-field');
  const startField = ValueKey('meeting-start-field');
  String typedIn(WidgetTester tester, Key key) => tester.widget<EditableText>(find.descendant(of: find.byKey(key), matching: find.byType(EditableText))).controller.text;

  Future<Meeting?> meetingNamed(String title) async => (await meetings.watchMeetings().first).where((m) => m.title == title).firstOrNull;
  Future<List<CalendarEvent>> entriesOf(ProviderContainer app, String code) async => [
    for (final e in await app.read(calendarRepositoryProvider).watchEvents().first)
      if (e.meeting == code) e,
  ];

  /// The message for [m], as it has to be on the clipboard.
  String invitationFor(Meeting m, {bool link = true, bool live = false}) => invitationText(
    from: 'Aina Rahman',
    title: m.title,
    code: m.code,
    start: m.start,
    length: m.length,
    live: live,
    link: link ? 'https://team.example.com/meet/${m.guests!.id}#${m.guests!.secret}' : null,
  );

  /// Fills in the sheet that is open.
  Future<void> fill(WidgetTester tester, {String? name, String? day, String? start, String? length}) async {
    if (name != null) await tester.enterText(find.byKey(nameField), name);
    if (day != null) {
      await tap(tester, inSheet(find.byType(DayButton)));
      await tap(tester, find.bySemanticsLabel(RegExp('^$day')).last);
    }
    if (start != null) await tester.enterText(find.byKey(startField), start);
    if (length != null) {
      await tap(tester, inSheet(find.text('Length')));
      await tap(tester, find.text(length).last);
    }
    await wait(tester, 200);
  }

  /// Plans "Budget talk" for Thursday 24 December, 15:00, 45 minutes, by hand.
  Future<Meeting> plan(WidgetTester tester) async {
    await tap(tester, find.text('Pick a time'));
    await fill(tester, name: 'Budget talk', day: 'Thursday 24 December', start: '15:00', length: '45 min');
    await tap(tester, button('Schedule'));
    return (await meetingNamed('Budget talk'))!;
  }

  group('The start page', () {
    testWidgets('has three ways in: start now, schedule, join with a code', (tester) async {
      await open(tester);
      final cards = [find.text('New meeting'), find.text('Schedule a meeting'), find.text('Join with a code')];
      for (final c in cards) {
        expect(c, findsOneWidget);
      }
      final tops = {for (final c in cards) tester.getTopLeft(c).dy};
      expect(tops, hasLength(1), reason: 'side by side, in one row');
      expect(tester.getTopLeft(cards[0]).dx < tester.getTopLeft(cards[1]).dx && tester.getTopLeft(cards[1]).dx < tester.getTopLeft(cards[2]).dx, isTrue);
      expect(button('Start a meeting'), findsOneWidget);
      expect(button('Pick a time'), findsOneWidget);
      await close(tester);
    });

    testWidgets('fits the smallest window, with the sheet open and after planning', (tester) async {
      await open(tester, size: const Size(1080, 680));
      expect(find.text('Schedule a meeting'), findsOneWidget);
      await plan(tester);
      expect(find.text('Meeting planned'), findsOneWidget);
      await tap(tester, button('Done'));
      await tap(tester, find.byTooltip('More for Budget talk'));
      expect(find.text('Cancel meeting'), findsOneWidget);
      // Anything that spilled over would have failed the test by now.
      await close(tester);
    });
  });

  group('Scheduling', () {
    testWidgets('the sheet starts with a name, today, the next full hour and half an hour', (tester) async {
      await open(tester);
      await tap(tester, find.text('Pick a time'));
      expect(inSheet(find.text('Schedule a meeting')), findsOneWidget);
      expect(inSheet(find.text('It goes into your calendar by itself.')), findsOneWidget);
      expect(typedIn(tester, nameField), 'Aina\'s meeting');
      expect(inSheet(find.text('Mon 7 Dec')), findsOneWidget);
      expect(typedIn(tester, startField), '11:00');
      expect(inSheet(find.text('30 min')), findsOneWidget);
      expect(inSheet(find.textContaining('Ends at 11:30. Times are in your time zone, ${zoneWords(now.timeZoneOffset, now.timeZoneName)}.')), findsOneWidget);
      // The main button is the last one.
      expect(tester.getTopLeft(button('Cancel')).dx < tester.getTopLeft(button('Schedule')).dx, isTrue);

      // Esc closes it and nothing is planned.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await wait(tester);
      expect(find.byType(ScheduleSheet), findsNothing);
      expect(await meetingNamed('Aina\'s meeting'), isNull);
      await close(tester);
    });

    testWidgets('the sheet has a calendar picker: the usual calendar first, and the entry goes where it says', (tester) async {
      final app = await open(tester);
      await tap(tester, find.text('Pick a time'));
      final line = find.byKey(const ValueKey('meeting-calendar-line'));
      expect(inSheet(line), findsOneWidget);
      expect(find.descendant(of: line, matching: find.text('Mine')), findsOneWidget, reason: 'where a new event goes in Calendar');
      final height = tester.getSize(find.byType(ScheduleSheet)).height;

      // The same calendars as in Calendar, with the one that is picked ticked.
      await tap(tester, line);
      for (final name in ['Mine', 'North Studio', 'Launch', 'Holidays']) {
        expect(find.text(name), findsWidgets);
      }
      await tap(tester, find.text('Launch').last);
      expect(find.descendant(of: line, matching: find.text('Launch')), findsOneWidget);
      expect(find.descendant(of: line, matching: find.text('Mine')), findsNothing);
      expect(tester.getSize(find.byType(ScheduleSheet)).height, height, reason: 'picking one does not move the sheet');

      await fill(tester, name: 'Budget talk', day: 'Thursday 24 December', start: '15:00');
      await tap(tester, button('Schedule'));
      final m = (await meetingNamed('Budget talk'))!;
      final entry = (await entriesOf(app, m.code)).single;
      expect((entry.calendarId, entry.title, entry.start), ('launch', 'Budget talk', DateTime(2026, 12, 24, 15)));
      expect(find.text('Budget talk, Thursday, 24 December, 15:00. It is in your calendar.'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a calendar that is switched off is not the one picked at first', (tester) async {
      final app = await open(tester);
      await app.read(calendarRepositoryProvider).setHidden('mine', true);
      await wait(tester, 200);
      await tap(tester, find.text('Pick a time'));
      final line = find.byKey(const ValueKey('meeting-calendar-line'));
      expect(find.descendant(of: line, matching: find.text('North Studio')), findsOneWidget);
      await fill(tester, name: 'Budget talk', day: 'Thursday 24 December', start: '15:00');
      await tap(tester, button('Schedule'));
      final m = (await meetingNamed('Budget talk'))!;
      expect((await entriesOf(app, m.code)).single.calendarId, 'north');
      await close(tester);
    });

    testWidgets('a planned meeting shows under Coming up and is in the calendar with the same times', (tester) async {
      final app = await open(tester);
      final before = (await meetings.watchMeetings().first).length;
      final m = await plan(tester);

      // The meeting itself.
      expect((m.start, m.length), (DateTime(2026, 12, 24, 15), const Duration(minutes: 45)));
      expect((m.live, m.ended), (false, false));
      expect(m.code, isNotEmpty);
      expect(await meetings.watchMeetings().first, hasLength(before + 1));

      // Its calendar entry: made by itself, in the calendar new events go to.
      final entry = (await entriesOf(app, m.code)).single;
      expect((entry.title, entry.start, entry.end), ('Budget talk', DateTime(2026, 12, 24, 15), DateTime(2026, 12, 24, 15, 45)));
      expect((entry.call, entry.meeting, entry.calendarId), (true, m.code, 'mine'));
      expect((entry.allDay, entry.alertMinutes, entry.repeat), (false, newEventAlertMinutes, null));
      expect(entry.people, ['aina']);
      expect(entry.toJson().toString(), isNot(contains(m.guests!.secret)), reason: 'the link\'s secret stays with the meeting');

      // The sheet says so and shows the invitation.
      expect(find.text('Meeting planned'), findsOneWidget);
      expect(find.text('Budget talk, Thursday, 24 December, 15:00. It is in your calendar.'), findsOneWidget);
      expect(tester.widget<SelectableText>(find.byKey(const ValueKey('invitation-text'))).data, invitationFor(m));
      expect(tester.getTopLeft(button('Done')).dx < tester.getTopLeft(button('Copy invitation')).dx, isTrue, reason: 'the main button is last');

      await tap(tester, button('Done'));
      expect(find.byType(ScheduleSheet), findsNothing);
      final row = find.text('Budget talk');
      expect(row, findsOneWidget);
      expect(tester.getTopLeft(find.text('Coming up')).dy < tester.getTopLeft(row).dy, isTrue);
      expect(tester.getTopLeft(row).dy < tester.getTopLeft(find.text('Recent')).dy, isTrue);
      expect(find.text('24 Dec'), findsOneWidget);
      expect(find.text('Planned by you'), findsOneWidget);
      expect(find.byType(CallView), findsNothing, reason: 'planning does not start a call');
      await close(tester);
    });

    testWidgets('Copy invitation puts the whole message on the clipboard, and the button keeps its place', (tester) async {
      await open(tester);
      final m = await plan(tester);
      final at = tester.getRect(button('Copy invitation'));
      final done = tester.getRect(button('Done'));
      await tap(tester, button('Copy invitation'));

      expect(copied.single, invitationFor(m));
      expect(
        copied.single,
        'Aina Rahman invites you to a meeting.\n'
        '\n'
        'Budget talk\n'
        'Thursday, 24 December 2026\n'
        '15:00 to 15:45, ${zoneWords(m.start.timeZoneOffset, m.start.timeZoneName)}\n'
        '\n'
        'Join in a browser, no app needed:\n'
        'https://team.example.com/meet/${m.guests!.id}#${m.guests!.secret}\n'
        'Open the link at the time of the meeting, type your name and press "Ask to join". Someone in the meeting lets you in.\n'
        '\n'
        'Have the Wren app? Open Meetings, then paste the link or type this code under "Join with a code":\n'
        '${m.code}',
      );
      expect(button('Copied'), findsOneWidget);
      expect(tester.getRect(button('Copied')), at, reason: 'it does not jump or change size');
      expect(tester.getRect(button('Done')), done);
      await wait(tester, 2500);
      expect(button('Copied'), findsNothing);
      expect(tester.getRect(button('Copy invitation')), at);
      await close(tester);
    });

    testWidgets('Enter schedules from the name field', (tester) async {
      await open(tester);
      await tap(tester, find.text('Pick a time'));
      await tester.enterText(find.byKey(nameField), 'Quick sync');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await wait(tester);
      expect(find.text('Meeting planned'), findsOneWidget);
      final m = (await meetingNamed('Quick sync'))!;
      expect((m.start, m.length), (DateTime(2026, 12, 7, 11), const Duration(minutes: 30)));
      expect((await meetings.watchMeetings().first).where((x) => x.title == 'Quick sync'), hasLength(1), reason: 'once, not twice');
      await close(tester);
    });

    testWidgets('a time in the past is refused in plain words, and so is a time that is no time', (tester) async {
      final app = await open(tester);
      final before = (await meetings.watchMeetings().first).length;
      final events = (await app.read(calendarRepositoryProvider).watchEvents().first).length;
      await tap(tester, find.text('Pick a time'));
      final height = tester.getSize(find.byType(ScheduleSheet)).height;

      await fill(tester, name: 'Too late', start: '9:00');
      await tap(tester, button('Schedule'));
      expect(find.text('This time is in the past. Pick a later one.'), findsOneWidget);
      expect(find.text('Meeting planned'), findsNothing);
      expect(tester.getSize(find.byType(ScheduleSheet)).height, height, reason: 'the sheet does not jump');

      // This very minute is not "later" either.
      await fill(tester, start: '10:42');
      await tap(tester, button('Schedule'));
      expect(find.text('This time is in the past. Pick a later one.'), findsOneWidget);

      await fill(tester, start: 'soon');
      await tap(tester, button('Schedule'));
      expect(find.text('Use a time like 13:00.'), findsOneWidget);

      expect(await meetings.watchMeetings().first, hasLength(before), reason: 'nothing was planned');
      expect(await app.read(calendarRepositoryProvider).watchEvents().first, hasLength(events));

      // Fixed: it goes through.
      await fill(tester, start: '10:43');
      await tap(tester, button('Schedule'));
      expect(find.text('Meeting planned'), findsOneWidget);
      expect((await meetingNamed('Too late'))!.start, DateTime(2026, 12, 7, 10, 43));
      await close(tester);
    });

    testWidgets('an earlier day is refused too; a meeting over midnight says when it ends', (tester) async {
      await open(tester);
      await tap(tester, find.text('Pick a time'));
      await fill(tester, day: 'Sunday 6 December', start: '15:00');
      await tap(tester, button('Schedule'));
      expect(find.text('This time is in the past. Pick a later one.'), findsOneWidget);
      await fill(tester, day: 'Tuesday 8 December', start: '23:30', length: '1 h');
      expect(inSheet(find.textContaining('Ends at 0:30 the next day.')), findsOneWidget);
      await tap(tester, button('Schedule'));
      final m = (await meetingNamed('Aina\'s meeting'))!;
      expect((m.start, m.length), (DateTime(2026, 12, 8, 23, 30), const Duration(hours: 1)));
      await close(tester);
    });

    testWidgets('without guest links the invitation has the code and how to join in Wren', (tester) async {
      await open(tester, guests: false);
      final m = await plan(tester);
      expect(m.guests, isNull);
      await tap(tester, button('Copy invitation'));
      expect(copied.single, invitationFor(m, link: false));
      expect(copied.single, isNot(contains('http')));
      expect(copied.single, endsWith('Join in the Wren app: open Meetings, then type this code under "Join with a code":\n${m.code}'));
      await close(tester);
    });

    testWidgets('a guest server that does not answer does not stop the plan: the invitation comes without a link', (tester) async {
      door.trouble = DoorTrouble.notThere;
      final app = await open(tester);
      final m = await plan(tester);
      expect(find.text('Meeting planned'), findsOneWidget);
      expect((await entriesOf(app, m.code)), hasLength(1));
      expect(m.guests, isNull, reason: 'a link that does not work is never kept');
      await tap(tester, button('Copy invitation'));
      expect(copied.single, invitationFor(m, link: false));
      await close(tester);
    });
  });

  group('A planned row', () {
    testWidgets('its menu copies the invitation, and the row says so without moving', (tester) async {
      await open(tester);
      final m = await plan(tester);
      await tap(tester, button('Done'));
      final join = tester.getRect(find.widgetWithText(WButton, 'Join').last);

      await tap(tester, find.byTooltip('More for Budget talk'));
      expect(find.text('Copy invitation'), findsOneWidget);
      expect(find.text('Change time'), findsOneWidget);
      expect(find.text('Cancel meeting'), findsOneWidget);
      await tester.tap(find.text('Copy invitation'));
      await wait(tester, 400);
      expect(copied.single, invitationFor(m));
      expect(find.text('Invitation copied'), findsOneWidget);
      expect(find.text('Planned by you'), findsNothing);
      expect(tester.getRect(find.widgetWithText(WButton, 'Join').last), join, reason: 'nothing in the row moved');
      await wait(tester, 2500);
      expect(find.text('Invitation copied'), findsNothing);
      expect(find.text('Planned by you'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a meeting that is on has only "Copy invitation": it cannot be moved or cancelled', (tester) async {
      await open(tester);
      await tap(tester, find.byTooltip('More for Pricing review'));
      expect(find.text('Copy invitation'), findsOneWidget);
      expect(find.text('Change time'), findsNothing);
      expect(find.text('Cancel meeting'), findsNothing);
      await tester.tap(find.text('Copy invitation'));
      await wait(tester, 400);
      expect(copied.single, contains('Pricing review\nThe meeting is on now.\n'));
      // A meeting that is over has no menu.
      expect(find.byTooltip('More for Weekly sync'), findsNothing);
      await close(tester);
    });

    testWidgets('"Change time" opens the sheet filled in, and moves the meeting and its calendar entry', (tester) async {
      final app = await open(tester);
      final m = await plan(tester);
      await tap(tester, button('Done'));
      final entry = (await entriesOf(app, m.code)).single;

      await tap(tester, find.byTooltip('More for Budget talk'));
      await tap(tester, find.text('Change time'));
      expect(inSheet(find.text('Change the meeting')), findsOneWidget);
      expect(inSheet(find.text('Its calendar entry follows.')), findsOneWidget);
      expect(typedIn(tester, nameField), 'Budget talk');
      expect(inSheet(find.text('Thu 24 Dec')), findsOneWidget);
      expect(typedIn(tester, startField), '15:00');
      expect(inSheet(find.text('45 min')), findsOneWidget);

      await fill(tester, name: 'Budget review', day: 'Monday 28 December', start: '16.30', length: '1 h');
      await tap(tester, button('Save'));

      final moved = (await meetingNamed('Budget review'))!;
      expect((moved.id, moved.code), (m.id, m.code), reason: 'the same meeting: the code that was sent still works');
      expect((moved.start, moved.length), (DateTime(2026, 12, 28, 16, 30), const Duration(hours: 1)));
      expect(moved.guests, m.guests, reason: 'and so does the guest link');
      expect(await meetingNamed('Budget talk'), isNull);

      final now = (await entriesOf(app, m.code)).single;
      expect(now.id, entry.id, reason: 'the same entry moved; no second one');
      expect((now.title, now.start, now.end), ('Budget review', DateTime(2026, 12, 28, 16, 30), DateTime(2026, 12, 28, 17, 30)));
      expect((now.call, now.calendarId, now.alertMinutes), (true, entry.calendarId, entry.alertMinutes));

      expect(find.text('Meeting changed'), findsOneWidget);
      expect(find.text('Budget review, Monday, 28 December, 16:30. Its calendar entry moved too.'), findsOneWidget);
      await tap(tester, button('Copy invitation'));
      expect(copied.single, invitationFor(moved));
      expect(copied.single, contains('Budget review\nMonday, 28 December 2026\n16:30 to 17:30, '));
      await tap(tester, button('Done'));
      expect(find.text('Budget review'), findsOneWidget);
      expect(find.text('28 Dec'), findsOneWidget);
      await close(tester);
    });

    testWidgets('"Change time" shows the calendar the entry is in, and can move it to another one', (tester) async {
      final app = await open(tester);
      final m = await plan(tester);
      await tap(tester, button('Done'));
      final entry = (await entriesOf(app, m.code)).single;
      expect(entry.calendarId, 'mine');

      await tap(tester, find.byTooltip('More for Budget talk'));
      await tap(tester, find.text('Change time'));
      final line = find.byKey(const ValueKey('meeting-calendar-line'));
      expect(find.descendant(of: line, matching: find.text('Mine')), findsOneWidget);
      await tap(tester, line);
      await tap(tester, find.text('North Studio').last);
      expect(find.descendant(of: line, matching: find.text('North Studio')), findsOneWidget);
      await tap(tester, button('Save'));

      final now = (await entriesOf(app, m.code)).single;
      expect((now.id, now.calendarId), (entry.id, 'north'), reason: 'the same entry, in the other calendar');
      expect((now.title, now.start, now.end), (entry.title, entry.start, entry.end));
      final same = (await meetingNamed('Budget talk'))!;
      expect((same.code, same.start, same.length), (m.code, m.start, m.length));
      await close(tester);
    });

    testWidgets('"Change time" refuses a time in the past and changes nothing', (tester) async {
      final app = await open(tester);
      final m = await plan(tester);
      await tap(tester, button('Done'));
      await tap(tester, find.byTooltip('More for Budget talk'));
      await tap(tester, find.text('Change time'));
      await fill(tester, day: 'Tuesday 1 December');
      await tap(tester, button('Save'));
      expect(find.text('This time is in the past. Pick a later one.'), findsOneWidget);
      expect((await meetingNamed('Budget talk'))!.start, m.start);
      expect((await entriesOf(app, m.code)).single.start, m.start);
      await close(tester);
    });

    testWidgets('"Cancel meeting" asks first, then the meeting and its calendar entry are gone', (tester) async {
      final app = await open(tester);
      final m = await plan(tester);
      await tap(tester, button('Done'));
      final events = (await app.read(calendarRepositoryProvider).watchEvents().first).length;

      await tap(tester, find.byTooltip('More for Budget talk'));
      await tap(tester, find.text('Cancel meeting'));
      expect(find.text('Cancel “Budget talk”?'), findsOneWidget);
      expect(find.text('The invitation you sent stops working. The calendar entry goes too.'), findsOneWidget);
      await tap(tester, button('Keep it'));
      expect(await meetingNamed('Budget talk'), isNotNull);
      expect(await entriesOf(app, m.code), hasLength(1));

      await tap(tester, find.byTooltip('More for Budget talk'));
      await tap(tester, find.text('Cancel meeting'));
      await tap(tester, button('Cancel meeting'));
      expect(await meetingNamed('Budget talk'), isNull);
      expect(await entriesOf(app, m.code), isEmpty);
      expect(await app.read(calendarRepositoryProvider).watchEvents().first, hasLength(events - 1), reason: 'only its own entry went');
      expect(find.text('Budget talk'), findsNothing);
      expect(await meetings.findByCode(m.code), isNull, reason: 'the code no longer joins');
      await close(tester);
    });

    testWidgets('"Join" starts it: the row of a teammate would say Live, and the last one out ends it', (tester) async {
      var clock = now;
      meetings = DemoMeetingsRepository(now: () => clock);
      final app = await open(tester, clock: () => clock);
      // Planned for today at 11:00.
      await tap(tester, find.text('Pick a time'));
      await fill(tester, name: 'Budget talk');
      await tap(tester, button('Schedule'));
      await tap(tester, button('Done'));
      final m = (await meetingNamed('Budget talk'))!;
      expect(m.planned, isTrue);
      expect(tester.getTopLeft(find.text('Budget talk')).dy < tester.getTopLeft(find.text('Coming up')).dy, isTrue, reason: 'under Today');

      clock = DateTime(2026, 12, 7, 11, 1);
      final row = find.ancestor(of: find.text('Budget talk'), matching: find.byType(Row)).first;
      await tap(tester, find.descendant(of: row, matching: button('Join')));
      expect(find.text('Planned for Monday, 7 December, 11:00.'), findsOneWidget);
      await tap(tester, button('Join now'));
      await wait(tester, 800);
      expect(find.byType(CallView), findsOneWidget);
      expect(app.read(activeCallProvider)!.meeting!.code, m.code, reason: 'the planned meeting itself, not a new one');
      expect((await meetingNamed('Budget talk'))!.live, isTrue);
      expect(session.key.value.madeAt, greaterThan(100), reason: 'the link was made before: the call gets a key of its own');

      clock = DateTime(2026, 12, 7, 11, 20);
      await app.read(activeCallProvider.notifier).leave();
      await wait(tester, 800);
      final after = (await meetingNamed('Budget talk'))!;
      expect((after.live, after.ended), (false, true));
      expect(find.byType(MeetingsHome), findsOneWidget);
      expect(tester.getTopLeft(find.text('Recent')).dy < tester.getTopLeft(find.text('Budget talk')).dy, isTrue);
      await close(tester);
    });

    testWidgets('a planned meeting nobody came to stays in sight the next day, to join, move or cancel', (tester) async {
      var clock = now;
      meetings = DemoMeetingsRepository(now: () => clock);
      final app = await open(tester, clock: () => clock);
      await tap(tester, find.text('Pick a time'));
      await fill(tester, name: 'Budget talk', start: '16:00');
      await tap(tester, button('Schedule'));
      await tap(tester, button('Done'));

      // The next morning. Coming back to Meetings draws the page again.
      clock = DateTime(2026, 12, 8, 9);
      app.read(sectionProvider.notifier).set(Section.calendar);
      await wait(tester);
      app.read(sectionProvider.notifier).set(Section.meetings);
      await wait(tester);
      final row = find.text('Budget talk');
      expect(row, findsOneWidget);
      expect(tester.getTopLeft(find.text('Today')).dy < tester.getTopLeft(row).dy, isTrue);
      expect(tester.getTopLeft(row).dy < tester.getTopLeft(find.text('Recent')).dy, isTrue);
      final line = find.ancestor(of: row, matching: find.byType(Row)).first;
      expect(find.descendant(of: line, matching: find.text('Yesterday')), findsOneWidget);
      expect(find.descendant(of: line, matching: find.text('16:00')), findsOneWidget);
      await tap(tester, find.byTooltip('More for Budget talk'));
      expect(find.text('Change time'), findsOneWidget);
      expect(find.text('Cancel meeting'), findsOneWidget);
      await close(tester);
    });

    testWidgets('joining early to try it out does not end it: it stays planned', (tester) async {
      final app = await open(tester);
      final m = await plan(tester);
      await tap(tester, button('Done'));
      await app.read(activeCallProvider.notifier).join(m.target, meeting: m);
      await wait(tester, 800);
      expect((await meetingNamed('Budget talk'))!.live, isTrue);
      await app.read(activeCallProvider.notifier).leave();
      await wait(tester, 800);
      final after = (await meetingNamed('Budget talk'))!;
      expect((after.live, after.ended, after.start, after.length), (false, false, m.start, m.length));
      expect((await meetings.findByCode(m.code))?.id, m.id, reason: 'the invitation still works on the day');
      expect(find.byTooltip('More for Budget talk'), findsOneWidget);
      await close(tester);
    });
  });

  group('The guest link made before the meeting', () {
    testWidgets('is kept shut until somebody of the team joins; then the door opens and the link unlocks the call', (tester) async {
      final app = await open(tester);
      final m = await plan(tester);
      await tap(tester, button('Done'));
      final link = m.guests!;
      expect(door.open, {link.id: false}, reason: 'made on the server, but nobody can knock yet');
      expect(door.locked, isNull, reason: 'there is no call, so no key to hand over');
      expect(door.said.join(' '), isNot(contains(link.secret)), reason: 'the server never hears the secret');
      expect(GuestLink.idIn('https://team.example.com/meet/${link.id}#${link.secret}'), link.id);

      // Days later a teammate joins. Their app reads the link from the meeting.
      await app.read(activeCallProvider.notifier).join(m.target, meeting: (await meetings.findByCode(m.code))!);
      await wait(tester, 1000);
      expect(door.open[link.id], isTrue, reason: 'guests can ask to join now');
      expect(unlockForGuests(link, door.locked!), (key: session.key.value.key, title: 'Budget talk'), reason: 'the secret in the invitation opens this call');
      expect(app.read(callGuestsProvider).link, link, reason: 'the same link as in the invitation, not a new one');

      // A guest who opened the link asks, and shows up to be let in.
      door.knock([const Guest(id: 'g1', name: 'Sam Lee')]);
      await wait(tester);
      expect(find.text('Sam Lee wants to join'), findsOneWidget);

      // The invitation copied inside the call carries that same link.
      await tap(tester, find.text('Invite'));
      await tap(tester, button('Copy invitation').last);
      expect(copied.single, invitationFor((await meetingNamed('Budget talk'))!, live: true));
      expect(copied.single, contains('https://team.example.com/meet/${link.id}#${link.secret}\n'));
      await close(tester);
    });
  });

  group('In Calendar', () {
    /// Plans "Budget talk" for Wednesday 9 December, 15:00, and shows the week.
    Future<(ProviderContainer, Meeting, Finder)> planned(WidgetTester tester) async {
      final app = await open(tester);
      final made = await app.read(meetingPlansProvider).schedule(title: 'Budget talk', start: DateTime(2026, 12, 9, 15), length: const Duration(minutes: 30));
      expect(made.inCalendar, isTrue);
      final entry = (await entriesOf(app, made.meeting.code)).single;
      app.read(sectionProvider.notifier).set(Section.calendar);
      await wait(tester, 1000);
      return (app, (await meetingNamed('Budget talk'))!, find.byKey(ValueKey('event-${entry.id}@2026-12-09')));
    }

    testWidgets('the planned meeting is on its day, with "Join" and "Copy invitation"', (tester) async {
      final (app, m, entry) = await planned(tester);
      expect(entry, findsOneWidget);
      await tap(tester, entry);
      expect(find.text('Wed 9 Dec, 15:00 to 15:30'), findsOneWidget);
      expect(button('Join'), findsOneWidget);
      expect(button('Copy invitation'), findsOneWidget);
      final at = tester.getRect(button('Copy invitation'));
      await tap(tester, button('Copy invitation'));
      expect(copied.single, invitationFor(m));
      expect(button('Copied'), findsOneWidget);
      expect(tester.getRect(button('Copied')), at);

      // An event that was not made by planning a meeting has no such button.
      await wait(tester, 2500);
      await tap(tester, find.byKey(const ValueKey('event-pricing@2026-12-07')));
      expect(button('Join'), findsOneWidget);
      expect(button('Copy invitation'), findsNothing);

      // "Join" goes into the planned meeting itself.
      await tap(tester, entry);
      await tap(tester, button('Join'));
      await wait(tester, 800);
      expect(app.read(sectionProvider), Section.meetings);
      expect(app.read(activeCallProvider)!.meeting!.code, m.code);
      await close(tester);
    });

    testWidgets('renaming it and giving it another time in the editor changes the meeting', (tester) async {
      final (app, m, entry) = await planned(tester);
      await tap(tester, entry);
      await tap(tester, find.byTooltip('Edit event'));
      await tester.enterText(find.byKey(const ValueKey('event-title-field')), 'Budget review');
      await tester.enterText(find.byKey(const ValueKey('start-time-field')), '16:00');
      await wait(tester, 200);
      await tester.enterText(find.byKey(const ValueKey('end-time-field')), '17:15');
      await wait(tester, 200);
      await tap(tester, find.descendant(of: find.byType(EventEditor), matching: button('Save')));

      final now = (await meetingNamed('Budget review'))!;
      expect((now.id, now.code), (m.id, m.code));
      expect((now.start, now.length), (DateTime(2026, 12, 9, 16), const Duration(minutes: 75)));
      expect((now.live, now.ended), (false, false));
      expect((await entriesOf(app, m.code)).single.title, 'Budget review');
      await close(tester);
    });

    testWidgets('dragging it to another day and time moves the meeting', (tester) async {
      final (app, m, entry) = await planned(tester);
      final post = tester.getRect(find.byKey(const ValueKey('event-post@2026-12-08')));
      final checks = tester.getRect(find.byKey(const ValueKey('event-checks@2026-12-09')));
      final hour = checks.height + 2, column = checks.left - post.left;

      final g = await tester.startGesture(tester.getCenter(entry), kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      await g.moveBy(Offset(column * .4, hour * .4));
      await tester.pump(const Duration(milliseconds: 50));
      await g.moveBy(Offset(column * .6, hour * .6));
      await tester.pump(const Duration(milliseconds: 50));
      await g.up();
      await wait(tester, 1000);

      final moved = (await entriesOf(app, m.code)).single;
      expect((moved.start, moved.end), (DateTime(2026, 12, 10, 16), DateTime(2026, 12, 10, 16, 30)));
      final now = (await meetingNamed('Budget talk'))!;
      expect((now.start, now.length, now.code), (DateTime(2026, 12, 10, 16), const Duration(minutes: 30), m.code));
      await close(tester);
    });

    testWidgets('deleting it asks, says the meeting goes too, and cancels the meeting', (tester) async {
      final (app, m, entry) = await planned(tester);
      await tap(tester, entry);
      await tap(tester, find.byTooltip('More'));
      await tap(tester, find.text('Delete event'));
      expect(find.text('Delete “Budget talk”?'), findsOneWidget);
      expect(find.textContaining('Its meeting is cancelled too, if it has not started.'), findsOneWidget);
      await tap(tester, button('Cancel'));
      expect(await entriesOf(app, m.code), hasLength(1));
      expect(await meetingNamed('Budget talk'), isNotNull);

      await tap(tester, entry);
      await tap(tester, find.byTooltip('More'));
      await tap(tester, find.text('Delete event'));
      await tap(tester, button('Delete'));
      expect(await entriesOf(app, m.code), isEmpty);
      expect(await meetingNamed('Budget talk'), isNull, reason: 'cancelled with its entry');
      expect(await meetings.findByCode(m.code), isNull);
      await close(tester);
    });

    testWidgets('deleting it from the editor cancels the meeting too', (tester) async {
      final (app, m, entry) = await planned(tester);
      await tap(tester, entry);
      await tap(tester, find.byTooltip('Edit event'));
      await tap(tester, find.descendant(of: find.byType(EventEditor), matching: button('Delete')));
      expect(find.text('It goes for everyone in it. Its meeting is cancelled too, if it has not started.'), findsOneWidget);
      await tap(tester, button('Delete').last);
      expect(await entriesOf(app, m.code), isEmpty);
      expect(await meetingNamed('Budget talk'), isNull);
      await close(tester);
    });
  });
}
