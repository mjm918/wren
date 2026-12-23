// A planned meeting and its calendar entry, kept in step. Tried on the
// sample data, without the screens.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/calendar/calendar_repository.dart';
import 'package:wren/features/calendar/calendar_state.dart';
import 'package:wren/features/calendar/kit/day.dart';
import 'package:wren/features/calendar/models.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/demo_call.dart';
import 'package:wren/features/meetings/guest_link.dart';
import 'package:wren/features/meetings/guests_state.dart';
import 'package:wren/features/meetings/meeting_plans.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/links/app_links.dart';
import 'package:wren/links/meeting_links.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

import '../fakes/fake_guest_door.dart';

/// A Monday.
final _now = DateTime(2026, 12, 7, 10, 42);
final _start = DateTime(2026, 12, 24, 15);

/// The sample data with the links of the real app on top. Without [links]
/// the parts stand alone, and a test can wire one of them its own way.
ProviderContainer box({List<Override> more = const [], DateTime Function()? clock, CallConnector? calls, bool links = true}) {
  final c = ProviderContainer(overrides: [
    if (links) ...appLinks(),
    clockProvider.overrideWithValue(clock ?? () => _now),
    callConnectorProvider.overrideWithValue(calls ?? DemoCallConnector(now: clock ?? () => _now, delay: Duration.zero)),
    ...more,
  ]);
  addTearDown(c.dispose);
  return c;
}

Future<void> until(bool Function() ok, String what) async {
  for (var i = 0; i < 600 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(ok(), isTrue, reason: 'waited for: $what');
}

Future<void> pause() => Future<void>.delayed(const Duration(milliseconds: 80));

MeetingsRepository meetings(ProviderContainer c) => c.read(meetingsRepositoryProvider);
CalendarRepository calendar(ProviderContainer c) => c.read(calendarRepositoryProvider);

Future<Meeting?> meetingOf(ProviderContainer c, String code) async => (await meetings(c).watchMeetings().first).where((m) => m.code == code).firstOrNull;
Future<List<CalendarEvent>> entries(ProviderContainer c, String code) async => [
      for (final e in await calendar(c).watchEvents().first)
        if (e.meeting == code) e,
    ];

/// Plans "Budget talk" for Thursday 24 December, 15:00 to 15:30.
Future<(Meeting, CalendarEvent)> plan(ProviderContainer c, {String title = 'Budget talk'}) async {
  final made = await c.read(meetingPlansProvider).schedule(title: title, start: _start, length: const Duration(minutes: 30));
  expect(made.inCalendar, isTrue);
  return (made.meeting, (await entries(c, made.meeting.code)).single);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final copied = <String>[];
  setUp(() {
    copied.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
  });

  group('The calendar entry of a planned meeting', () {
    test('keeps the meeting\'s code, and old entries without one still read', () {
      final e = CalendarEvent(id: 'e1', calendarId: 'mine', title: 'Budget talk', start: _start, end: _start.add(const Duration(minutes: 30)), call: true, meeting: 'abc-defg-hjk');
      final json = e.toJson();
      expect(json['meeting'], 'abc-defg-hjk');
      final back = CalendarEvent.fromJson(json);
      expect((back.meeting, back.call, back.title, back.start, back.end), ('abc-defg-hjk', true, 'Budget talk', e.start, e.end));
      expect(back.leadsMeeting, isTrue);

      // An event from before this field was there.
      final old = Map<String, dynamic>.of(json)..remove('meeting');
      final plain = CalendarEvent.fromJson(old);
      expect(plain.meeting, isNull);
      expect(plain.leadsMeeting, isFalse);
      expect(plain.toJson().containsKey('meeting'), isFalse, reason: 'nothing is added to events that have no meeting');
      expect((plain.title, plain.start, plain.end, plain.call), (e.title, e.start, e.end, true));
      // Junk in the field counts as none.
      expect(CalendarEvent.fromJson({...json, 'meeting': ''}).meeting, isNull);
      expect(CalendarEvent.fromJson({...json, 'meeting': 7}).meeting, isNull);

      // A copy keeps it, and can drop it.
      expect(e.copyWith(title: 'Other').meeting, 'abc-defg-hjk');
      expect(e.copyWith(meeting: null).meeting, isNull);
      // One day of a repeating entry, changed on its own, only points at it.
      expect(e.copyWith(seriesId: 'e0').leadsMeeting, isFalse);
    });

    test('is made in the first calendar that is switched on, with the usual alert', () async {
      final c = box();
      final (m, e) = await plan(c);
      expect((e.calendarId, e.alertMinutes, e.call, e.meeting), ('mine', newEventAlertMinutes, true, m.code));
      expect((e.title, e.start, e.end, e.allDay), ('Budget talk', _start, _start.add(const Duration(minutes: 30)), false));
      expect(e.people, ['aina']);
      expect(e.createdBy, 'aina');

      await calendar(c).setHidden('mine', true);
      final (_, second) = await plan(c, title: 'Another one');
      expect(second.calendarId, 'north', reason: 'the same rule as a new event in Calendar');
      expect(calendarForNew(await calendar(c).watchCalendars().first, {'mine', 'north', 'launch', 'holidays'})?.id, 'mine', reason: 'all off: the first one');
      expect(calendarForNew(const [], const {}), isNull);
    });

    test('goes to the calendar that was picked, and can be moved to another one later', () async {
      final c = box();
      final plans = c.read(meetingPlansProvider);
      final made = await plans.schedule(title: 'Budget talk', start: _start, length: const Duration(minutes: 30), calendarId: 'launch');
      expect(made.inCalendar, isTrue);
      final e = (await entries(c, made.meeting.code)).single;
      expect(e.calendarId, 'launch');
      expect(await c.read(meetingCalendarProvider)!.calendarOf(made.meeting), 'launch');

      final moved = await plans.change(made.meeting, title: 'Budget talk', start: _start, length: const Duration(minutes: 30), calendarId: 'north');
      expect(moved?.inCalendar, isTrue);
      final now = (await entries(c, made.meeting.code)).single;
      expect((now.id, now.calendarId, now.start, now.end), (e.id, 'north', e.start, e.end), reason: 'the same entry, in the other calendar');

      // With no calendar picked it stays where it is.
      final later = _start.add(const Duration(hours: 1));
      await plans.change(made.meeting, title: 'Budget talk', start: later, length: const Duration(minutes: 30));
      final then = (await entries(c, made.meeting.code)).single;
      expect((then.id, then.calendarId, then.start), (e.id, 'north', later));
    });

    test('a meeting with no entry here gets one when a calendar is picked for it', () async {
      final c = box();
      final (m, e) = await plan(c);
      // Straight in the store, as when the entry was in a calendar that is
      // not shared with this person: the meeting itself stays planned.
      await calendar(c).deleteEvent(e.id);
      expect(await c.read(meetingCalendarProvider)!.calendarOf(m), isNull);

      final plans = c.read(meetingPlansProvider);
      final plain = await plans.change(m, title: m.title, start: m.start, length: m.length);
      expect(plain?.inCalendar, isNull);
      expect(await entries(c, m.code), isEmpty, reason: 'nobody picked a calendar: no entry is made');

      final added = await plans.change(m, title: m.title, start: m.start, length: m.length, calendarId: 'north');
      expect(added?.inCalendar, isTrue);
      final now = (await entries(c, m.code)).single;
      expect((now.calendarId, now.title, now.start, now.call, now.meeting), ('north', m.title, m.start, true, m.code));
    });

    test('the calendars to pick from are the person\'s own, with the one new events go to', () async {
      final c = box();
      c.listen(meetingCalendarsProvider, (_, _) {});
      await until(() => c.read(meetingCalendarsProvider).all.isNotEmpty, 'the calendars');
      final all = c.read(meetingCalendarsProvider);
      expect([for (final x in all.all) x.id], ['mine', 'north', 'launch', 'holidays']);
      expect((all.usual, all.byId('north')?.name, all.byId('north')?.color, all.byId('nope')), ('mine', 'North Studio', 0xFF2A9A62, null));

      await calendar(c).setHidden('mine', true);
      await until(() => c.read(meetingCalendarsProvider).usual == 'north', 'the next calendar that is on');

      // Not wired in: nothing to pick from.
      expect(box(links: false).read(meetingCalendarsProvider).all, isEmpty);
    });

    test('with no calendar there, the meeting is still planned, and the sheet is told', () async {
      final empty = MemoryRecordStore(me: 'aina');
      addTearDown(empty.dispose);
      final c = box(links: false, more: [
        calendarStoreProvider.overrideWithValue(empty),
        meetingCalendarProvider.overrideWith((ref) => CalendarForMeetings(ref.watch(calendarRepositoryProvider), wait: const Duration(milliseconds: 60))),
      ]);
      final made = await c.read(meetingPlansProvider).schedule(title: 'Budget talk', start: _start, length: const Duration(minutes: 30));
      expect(made.inCalendar, isFalse);
      expect((await meetingOf(c, made.meeting.code))?.planned, isTrue);
      expect(await empty.list(CalKinds.event), isEmpty);
      expect(made.invitation, contains('Budget talk\nThursday, 24 December 2026\n15:00 to 15:30, '));
    });

    test('with Calendar not wired in, a meeting is planned without an entry', () async {
      final c = box(links: false);
      expect(c.read(meetingCalendarProvider), isNull);
      final events = (await calendar(c).watchEvents().first).length;
      final made = await c.read(meetingPlansProvider).schedule(title: 'Budget talk', start: _start, length: const Duration(minutes: 30));
      expect(made.inCalendar, isNull);
      expect(await calendar(c).watchEvents().first, hasLength(events));
      await c.read(meetingPlansProvider).cancel(made.meeting);
      expect(await meetingOf(c, made.meeting.code), isNull);
    });
  });

  group('Changed in Meetings', () {
    test('a calendar that is switched off is no reason to lose anything: its entry still follows', () async {
      final c = box();
      final (m, e) = await plan(c);
      await calendar(c).setHidden('mine', true);
      await pause();
      expect((await meetingOf(c, m.code))?.planned, isTrue, reason: 'hiding a calendar never cancels a meeting');

      final later = DateTime(2026, 12, 28, 9);
      final changed = await c.read(meetingPlansProvider).change(m, title: 'Budget review', start: later, length: const Duration(hours: 1));
      expect(changed?.inCalendar, isTrue);
      final now = (await entries(c, m.code)).single;
      expect((now.id, now.title, now.start, now.end, now.calendarId), (e.id, 'Budget review', later, later.add(const Duration(hours: 1)), 'mine'));
    });

    test('an entry that somebody moved to another calendar, or made all day, is found by the code', () async {
      final c = box();
      final (m, e) = await plan(c);
      await calendar(c).saveEvent(e.copyWith(calendarId: 'launch', allDay: true, place: 'Room 2', notes: 'Bring numbers', people: ['aina', 'mei']));
      final later = DateTime(2026, 12, 29, 10);
      await c.read(meetingPlansProvider).change(m, title: 'Budget talk', start: later, length: const Duration(minutes: 45));
      final now = (await entries(c, m.code)).single;
      expect((now.start, now.end, now.allDay), (later, later.add(const Duration(minutes: 45)), false), reason: 'the meeting has a time again, so the entry has too');
      expect((now.calendarId, now.place, now.notes), ('launch', 'Room 2', 'Bring numbers'), reason: 'everything else stays as it was put');
      expect(now.people, ['aina', 'mei']);
    });

    test('a meeting whose entry is not in my calendars can still be changed; the sheet is told there was none', () async {
      final c = box();
      final (m, e) = await plan(c);
      await calendar(c).deleteEvent(e.id); // as if it lived in a calendar I cannot see
      final changed = await c.read(meetingPlansProvider).change(m, title: 'Budget talk', start: _start.add(const Duration(hours: 2)), length: const Duration(minutes: 30));
      expect(changed?.inCalendar, isNull);
      expect((await meetingOf(c, m.code))?.start, _start.add(const Duration(hours: 2)));
      expect(await entries(c, m.code), isEmpty, reason: 'no second entry is made behind their back');
    });

    test('a meeting that is over cannot be changed, and nothing moves', () async {
      var t = _now;
      final c = box(clock: () => t);
      final (m, e) = await plan(c);
      t = _start.add(const Duration(minutes: 40));
      await meetings(c).markEnded(m.id, const Duration(minutes: 30));
      expect(await c.read(meetingPlansProvider).change(m, title: 'X', start: _start.add(const Duration(days: 1)), length: const Duration(minutes: 30)), isNull);
      expect((await entries(c, m.code)).single.start, e.start);
    });

    test('cancelled: its entry goes, and the days of it that were changed on their own', () async {
      final c = box();
      final (m, e) = await plan(c);
      final events = (await calendar(c).watchEvents().first).length;
      await calendar(c).saveEvent(e.copyWith(repeat: const Recurrence(freq: Freq.weekly)));
      await calendar(c).changeOneDay(e.id, const Day(2026, 12, 31), e.copyWith(start: DateTime(2026, 12, 31, 16), end: DateTime(2026, 12, 31, 16, 30)));
      expect(await entries(c, m.code), hasLength(2));
      await c.read(meetingPlansProvider).cancel(m);
      expect(await meetingOf(c, m.code), isNull);
      expect(await entries(c, m.code), isEmpty);
      expect(await calendar(c).watchEvents().first, hasLength(events - 1), reason: 'nothing else was touched');
    });
  });

  group('Changed in Calendar', () {
    test('moved, renamed or made longer: the meeting follows and keeps its code and guest link', () async {
      final c = box();
      final (m, e) = await plan(c);
      final link = GuestLink.fresh('call-room');
      await meetings(c).setGuests(m.id, link);
      final changed = c.read(calendarMeetingChangedProvider)!;

      final moved = await calendar(c).moveEvent(e, DateTime(2026, 12, 23, 9, 15));
      await changed(moved);
      var now = (await meetingOf(c, m.code))!;
      expect((now.title, now.start, now.length), ('Budget talk', DateTime(2026, 12, 23, 9, 15), const Duration(minutes: 30)));

      final longer = moved.copyWith(title: 'Budget review', end: DateTime(2026, 12, 23, 10, 45));
      await calendar(c).saveEvent(longer);
      await changed(longer);
      now = (await meetingOf(c, m.code))!;
      expect((now.title, now.start, now.length), ('Budget review', DateTime(2026, 12, 23, 9, 15), const Duration(minutes: 90)));
      expect((now.id, now.guests, now.planned), (m.id, link, true));
    });

    test('made all day: the meeting takes the name and keeps its own time', () async {
      final c = box();
      final (m, e) = await plan(c);
      final allDay = e.copyWith(title: 'Budget day', allDay: true, start: const Day(2026, 12, 26).at(), end: const Day(2026, 12, 26).at());
      await calendar(c).saveEvent(allDay);
      await c.read(calendarMeetingChangedProvider)!(allDay);
      final now = (await meetingOf(c, m.code))!;
      expect((now.title, now.start, now.length), ('Budget day', _start, const Duration(minutes: 30)));
    });

    test('made repeating: every date keeps the one meeting and its code', () async {
      final c = box();
      final (m, e) = await plan(c);
      final weekly = e.copyWith(repeat: const Recurrence(freq: Freq.weekly));
      await calendar(c).saveEvent(weekly);
      await c.read(calendarMeetingChangedProvider)!(weekly);
      expect((await entries(c, m.code)).single.meeting, m.code);
      expect((await meetingOf(c, m.code))?.start, _start, reason: 'the first date is the meeting\'s time');

      // One day changed on its own: the meeting stays where it is.
      final oneDay = await calendar(c).changeOneDay(e.id, const Day(2026, 12, 31), weekly.copyWith(title: 'Budget talk, late', start: DateTime(2026, 12, 31, 17), end: DateTime(2026, 12, 31, 17, 30)));
      expect((oneDay.meeting, oneDay.leadsMeeting), (m.code, false));
      await c.read(calendarMeetingChangedProvider)!(oneDay);
      var now = (await meetingOf(c, m.code))!;
      expect((now.title, now.start), ('Budget talk', _start));

      // One day deleted on its own: the meeting is not cancelled.
      await calendar(c).skipDay(e.id, const Day(2027, 1, 7));
      await c.read(calendarMeetingDeletedProvider)!(oneDay);
      now = (await meetingOf(c, m.code))!;
      expect(now.planned, isTrue);

      // "Join" on that one day still goes to the one meeting.
      c.read(calendarJoinCallProvider)!(oneDay);
      await until(() => c.read(activeCallProvider) != null, 'the call');
      expect(c.read(activeCallProvider)!.meeting!.code, m.code);
    });

    test('deleted: the meeting is cancelled when it never started', () async {
      final c = box();
      final (m, e) = await plan(c);
      final others = (await meetings(c).watchMeetings().first).length - 1;
      await calendar(c).deleteEvent(e.id);
      await c.read(calendarMeetingDeletedProvider)!(e);
      expect(await meetingOf(c, m.code), isNull);
      expect(await meetings(c).watchMeetings().first, hasLength(others), reason: 'only this one');
    });

    test('deleted while people are in it, or after it is over: the meeting stays', () async {
      var t = _now;
      final c = box(clock: () => t);
      final (m, e) = await plan(c);
      await meetings(c).markLive(m.id);
      await calendar(c).deleteEvent(e.id);
      await c.read(calendarMeetingDeletedProvider)!(e);
      expect((await meetingOf(c, m.code))?.live, isTrue, reason: 'nobody is thrown out of a call by a calendar');

      t = _start.add(const Duration(minutes: 31));
      await meetings(c).markEnded(m.id, const Duration(minutes: 30));
      await c.read(calendarMeetingDeletedProvider)!(e);
      expect((await meetingOf(c, m.code))?.ended, isTrue, reason: 'it stays under Recent');
    });

    test('an event that was not made by planning a meeting changes no meeting', () async {
      final c = box();
      final before = await meetings(c).watchMeetings().first;
      final plain = (await calendar(c).watchEvents().first).firstWhere((e) => e.id == 'pricing');
      expect(plain.meeting, isNull);
      await c.read(calendarMeetingChangedProvider)!(plain.copyWith(title: 'Design weekly'));
      await c.read(calendarMeetingDeletedProvider)!(plain);
      final after = await meetings(c).watchMeetings().first;
      expect([for (final m in after) (m.id, m.title, m.start, m.ended)], [for (final m in before) (m.id, m.title, m.start, m.ended)]);
    });
  });

  group('"Join" on the calendar entry', () {
    test('goes to its own meeting, also when another meeting has the same name', () async {
      final c = box();
      // The sample data has a "Design weekly" already.
      final (m, e) = await plan(c, title: 'Design weekly');
      c.read(calendarJoinCallProvider)!(e);
      await until(() => c.read(activeCallProvider) != null, 'the call');
      expect(c.read(activeCallProvider)!.meeting!.code, m.code);
      expect(c.read(sectionProvider), Section.meetings);
      await pause();
      expect((await meetingOf(c, m.code))?.live, isTrue, reason: 'the planned one is on now');
      expect((await meetingOf(c, 'design-weekly'))?.live, isFalse, reason: 'not the other one with that name');

      // A second click while in it only shows it.
      c.read(sectionProvider.notifier).set(Section.calendar);
      c.read(calendarJoinCallProvider)!(e);
      await until(() => c.read(sectionProvider) == Section.meetings, 'Meetings to show');
      expect(c.read(activeCallProvider)!.meeting!.code, m.code);
    });

    test('goes by the name when its own meeting is over', () async {
      var t = _now;
      final c = box(clock: () => t);
      final (m, e) = await plan(c);
      t = _start.add(const Duration(minutes: 31));
      await meetings(c).markEnded(m.id, const Duration(minutes: 30));
      c.read(calendarJoinCallProvider)!(e);
      await until(() => c.read(activeCallProvider) != null, 'the call');
      final joined = c.read(activeCallProvider)!.meeting!;
      expect((joined.title, joined.code == m.code), ('Budget talk', false), reason: 'a new meeting with the event\'s name, as for any event');
    });
  });

  group('"Copy invitation" on the calendar entry', () {
    test('copies the meeting\'s invitation', () async {
      final c = box();
      final (m, e) = await plan(c);
      expect(await c.read(calendarCopyInvitationProvider)!(e), isTrue);
      expect(copied.single, await c.read(meetingPlansProvider).invitation(m));
      expect(copied.single, contains('Budget talk\nThursday, 24 December 2026\n15:00 to 15:30, '));
      expect(copied.single, endsWith(m.code));
    });

    test('copies nothing when the meeting is over or cancelled, or the event has none', () async {
      var t = _now;
      final c = box(clock: () => t);
      final (m, e) = await plan(c);
      final copy = c.read(calendarCopyInvitationProvider)!;
      expect(await copy(e.copyWith(meeting: null)), isFalse);
      t = _start.add(const Duration(minutes: 31));
      await meetings(c).markEnded(m.id, const Duration(minutes: 30));
      expect(await copy(e), isFalse);
      await meetings(c).remove(m.id);
      expect(await copy(e), isFalse);
      expect(copied, isEmpty);
    });
  });

  group('The guest link in an invitation', () {
    late FakeGuestDoor door;
    setUp(() => door = FakeGuestDoor());
    List<Override> withDoor() => [guestDoorProvider.overrideWithValue((roomId) => door)];
    String address(GuestLink l) => 'https://team.example.com/meet/${l.id}#${l.secret}';

    test('is made once, shut, and used again for every later invitation', () async {
      final c = box(more: withDoor());
      final (m, _) = await plan(c);
      final link = (await meetingOf(c, m.code))!.guests!;
      expect(door.said, ['put ${link.id} false']);
      expect(door.said.join(), isNot(contains(link.secret)));

      final again = await c.read(meetingPlansProvider).invitation((await meetingOf(c, m.code))!);
      expect(again, contains('${address(link)}\n'));
      expect(door.said, hasLength(1), reason: 'the server is not asked again');
      expect((await meetingOf(c, m.code))!.guests, link);
    });

    test('a link somebody turned off is not sent; a new one is made when nobody is in the call', () async {
      final c = box(more: withDoor());
      final (m, _) = await plan(c);
      final first = (await meetingOf(c, m.code))!.guests!;
      await meetings(c).setGuests(m.id, first.turned(on: false));

      // People are in the call: they decide about guests. No link in the text.
      await meetings(c).markLive(m.id);
      final live = await c.read(meetingPlansProvider).invitation((await meetingOf(c, m.code))!);
      expect(live, isNot(contains('http')));
      expect(live, contains('The meeting is on now.'));
      expect((await meetingOf(c, m.code))!.guests, first.turned(on: false));

      // Nobody is in it: the next invitation has a new link.
      await meetings(c).markEnded(m.id, Duration.zero); // before its time: planned again
      final planned = (await meetingOf(c, m.code))!;
      expect(planned.planned, isTrue);
      final text = await c.read(meetingPlansProvider).invitation(planned);
      final next = (await meetingOf(c, m.code))!.guests!;
      expect(next.id, isNot(first.id));
      expect(text, contains('${address(next)}\n'));
      expect(text, isNot(contains(first.secret)));
      expect(door.open, {first.id: false, next.id: false});
    });

    test('a server that never answers does not hold the invitation up', () async {
      final stuck = _StuckDoor();
      final c = box(more: [
        guestDoorProvider.overrideWithValue((roomId) => stuck),
        meetingPlansProvider.overrideWith((ref) => MeetingPlans(ref, linkWait: const Duration(milliseconds: 60))),
      ]);
      final made = await c.read(meetingPlansProvider).schedule(title: 'Budget talk', start: _start, length: const Duration(minutes: 30)).timeout(const Duration(seconds: 5));
      expect(made.inCalendar, isTrue);
      expect(made.invitation, isNot(contains('http')));
      expect(made.invitation, contains('Join in the Wren app'));
      expect((await meetingOf(c, made.meeting.code))!.guests, isNull);
      expect(stuck.closed, isTrue);
    });

    test('inside the call, the call\'s own link is used and opened at once', () async {
      final session = KeyedSession(_now);
      final c = box(more: withDoor(), calls: KeyedConnector(session));
      c.listen(callGuestsProvider, (_, _) {});
      final m = await meetings(c).startInstant('Launch plan');
      await c.read(activeCallProvider.notifier).join(m.target, meeting: m);
      await pause();
      final text = await c.read(meetingPlansProvider).invitation(m, live: true);
      final link = (await meetingOf(c, m.code))!.guests!;
      expect(text, contains('${address(link)}\n'));
      expect(door.open[link.id], isTrue);
      expect(unlockForGuests(link, door.locked!), (key: session.key.value.key, title: 'Launch plan'));
    });
  });
}

/// A guest service that takes the question and never answers.
class _StuckDoor extends FakeGuestDoor {
  bool closed = false;
  @override
  Future<String> room() => Completer<String>().future;
  @override
  void close() => closed = true;
}
