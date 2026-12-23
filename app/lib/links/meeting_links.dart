import 'package:collection/collection.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/calendar/calendar_repository.dart';
import '../features/calendar/calendar_state.dart';
import '../features/calendar/models.dart';
import '../features/meetings/call_models.dart';
import '../features/meetings/meeting_plans.dart';
import '../features/meetings/meetings_state.dart';

// Planned meetings and the calendar, kept in step.
//
// Everything here runs when the person does something: plans, moves or
// cancels a meeting in Meetings, or moves, renames or deletes its entry in
// Calendar. Nothing watches the two lists and compares them. A calendar that
// is switched off, not shared any more or still loading must never cancel a
// meeting.
//
// The two find each other by the meeting's code, which the calendar entry
// keeps ([CalendarEvent.meeting]). The code is no secret inside the team.
// The guest link's secret stays with the meeting and never goes into the
// calendar.

/// What Meetings does to the calendar.
class CalendarForMeetings implements MeetingCalendar {
  CalendarForMeetings(this.repo, {this.wait = const Duration(seconds: 3)});
  final CalendarRepository repo;

  /// How long to wait for the list of calendars right after the app opened.
  final Duration wait;

  /// The entries the meeting leads. One day of a repeating entry that was
  /// changed on its own is left alone.
  Future<List<CalendarEvent>> _entries(Meeting m) async => [
        for (final e in await repo.eventsOfMeeting(m.code))
          if (e.leadsMeeting) e,
      ];

  @override
  Future<bool> add(Meeting m, {String? calendarId}) async {
    // The calendar the person picked, else where new events go.
    final into = calendarId ?? (await repo.newEventCalendar(wait: wait))?.id;
    if (into == null) return false;
    await repo.addEvent(
      CalendarEvent(
        id: '',
        calendarId: into,
        title: m.title,
        start: m.start,
        end: m.start.add(m.length),
        people: [repo.me],
        call: true,
        alertMinutes: newEventAlertMinutes,
        meeting: m.code,
      ),
    );
    return true;
  }

  @override
  Future<bool> change(Meeting m, {String? calendarId}) async {
    final entries = await _entries(m);
    // No entry here, and the person picked a calendar: now it gets one.
    if (entries.isEmpty) return calendarId != null && await add(m, calendarId: calendarId);
    for (final e in entries) {
      await repo.saveEvent(e.copyWith(calendarId: calendarId ?? e.calendarId, title: m.title, start: m.start, end: m.start.add(m.length), allDay: false));
    }
    return true;
  }

  @override
  Future<String?> calendarOf(Meeting m) async => (await _entries(m)).firstOrNull?.calendarId;

  @override
  Future<void> remove(Meeting m) async {
    for (final e in await _entries(m)) {
      await repo.deleteEvent(e.id);
    }
  }
}

/// The calendars to pick from when a meeting is planned, and the one a new
/// entry goes to by itself: the same rule as a new event in Calendar.
MeetingCalendars calendarsForMeetings(Ref ref) {
  final all = ref.watch(calendarsProvider).value ?? const <WCalendar>[];
  final hidden = ref.watch(hiddenCalendarsProvider).value ?? const <String>{};
  return MeetingCalendars(
    all: [for (final c in all) MeetingCalendarChoice(id: c.id, name: c.name, color: c.color)],
    usual: calendarForNew(all, hidden)?.id,
  );
}

/// The meeting with this code, as the list has it. Unlike
/// [MeetingsRepository.findByCode] this joins nothing and also finds a
/// meeting that is over.
Future<Meeting?> meetingWithCode(MeetingsRepository repo, String code) async => (await repo.watchMeetings().first).firstWhereOrNull((m) => m.code == code);

/// The calendar entry of a planned meeting was moved, renamed or got a new
/// length: the meeting follows. An entry that became "all day" has no time
/// to give, so the meeting keeps its own.
Future<void> meetingFollowsEvent(Ref ref, CalendarEvent event) async {
  final code = event.meeting;
  if (code == null || !event.leadsMeeting) return;
  final repo = ref.read(meetingsRepositoryProvider);
  final meeting = await meetingWithCode(repo, code);
  if (meeting == null || meeting.ended) return;
  final timed = !event.allDay && event.end.isAfter(event.start);
  await repo.change(meeting.id, title: event.title, start: timed ? event.start : null, length: timed ? event.end.difference(event.start) : null);
}

/// The calendar entry of a planned meeting was deleted: the meeting is
/// cancelled. One that people are in, or that is over, stays.
Future<void> cancelMeetingOfEvent(Ref ref, CalendarEvent event) async {
  final code = event.meeting;
  if (code == null || !event.leadsMeeting) return;
  final repo = ref.read(meetingsRepositoryProvider);
  final meeting = await meetingWithCode(repo, code);
  if (meeting == null || !meeting.planned) return;
  await repo.remove(meeting.id);
}

/// "Copy invitation" on a calendar entry. False when its meeting is over or
/// was cancelled: then there is nothing to invite to.
Future<bool> copyInvitationOfEvent(Ref ref, CalendarEvent event) async {
  final code = event.meeting;
  if (code == null) return false;
  final meeting = await meetingWithCode(ref.read(meetingsRepositoryProvider), code);
  if (meeting == null || meeting.ended || !ref.mounted) return false;
  final text = await ref.read(meetingPlansProvider).invitation(meeting);
  await Clipboard.setData(ClipboardData(text: text));
  return true;
}
