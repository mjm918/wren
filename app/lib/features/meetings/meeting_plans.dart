import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_state.dart';
import 'call_models.dart';
import 'guest_link.dart';
import 'guests_state.dart';
import 'invitation.dart';
import 'meetings_state.dart';

/// What Meetings asks of the calendar, so a planned meeting shows up there
/// by itself and stays in step.
///
/// Each of these runs when the person does something to a meeting. Nothing
/// here looks at the calendar on its own.
abstract class MeetingCalendar {
  /// Puts the meeting in the calendar with [calendarId], or in the one that
  /// new events go to. False when there is no calendar to put it in.
  Future<bool> add(Meeting meeting, {String? calendarId});

  /// The meeting has a new name, start or length: its entry follows. With
  /// [calendarId] the entry also goes to that calendar, and a meeting that
  /// had no entry here gets one there. False when there is nothing to move.
  Future<bool> change(Meeting meeting, {String? calendarId});

  /// The calendar the meeting's entry is in. Null when it has none here.
  Future<String?> calendarOf(Meeting meeting);

  /// The meeting was cancelled: its entry goes.
  Future<void> remove(Meeting meeting);
}

/// The calendar that planned meetings go into. Null until the app wires it
/// in: then a meeting is planned without a calendar entry.
final meetingCalendarProvider = Provider<MeetingCalendar?>((ref) => null);

/// One calendar a planned meeting can go into.
@immutable
class MeetingCalendarChoice {
  const MeetingCalendarChoice({required this.id, required this.name, this.color});
  final String id, name;

  /// 0xAARRGGBB. Null means the app's accent colour.
  final int? color;
}

/// The calendars to pick from when a meeting is planned.
@immutable
class MeetingCalendars {
  const MeetingCalendars({this.all = const [], this.usual});
  final List<MeetingCalendarChoice> all;

  /// Where the entry goes when the person picks nothing: the calendar that
  /// new events go to.
  final String? usual;

  MeetingCalendarChoice? byId(String? id) {
    for (final c in all) {
      if (c.id == id) return c;
    }
    return null;
  }
}

/// The calendars of this person. None until the app wires the calendar in.
final meetingCalendarsProvider = Provider<MeetingCalendars>((ref) => const MeetingCalendars());

/// A meeting that was just planned or changed.
@immutable
class PlannedMeeting {
  const PlannedMeeting({required this.meeting, required this.invitation, this.inCalendar});
  final Meeting meeting;

  /// The message to send to the people who should come.
  final String invitation;

  /// True: the calendar has it. False: that did not work. Null: there is no
  /// calendar here, or no entry of this meeting in it.
  final bool? inCalendar;
}

/// Plans meetings: makes them, moves them, cancels them, and writes the
/// invitation. The calendar and the guest link are taken care of on the way.
class MeetingPlans {
  MeetingPlans(this._ref, {this.linkWait = const Duration(seconds: 12)});
  final Ref _ref;

  /// Making a guest link asks the team's server twice. A slow server must
  /// not hold up an invitation: it is then written without the link.
  final Duration linkWait;

  MeetingsRepository get _repo => _ref.read(meetingsRepositoryProvider);

  /// True when the calendar did it, false when that failed. Null when there
  /// is no calendar, or nothing in it to do this to.
  Future<bool?> _inCalendar(Future<bool?> Function(MeetingCalendar calendar) job) async {
    final calendar = _ref.mounted ? _ref.read(meetingCalendarProvider) : null;
    if (calendar == null) return null;
    try {
      return await job(calendar);
    } on Object {
      return false;
    }
  }

  /// Plans a meeting and puts it in the calendar: the one with [calendarId],
  /// or the one new events go to. Throws when the meeting itself could not
  /// be made.
  Future<PlannedMeeting> schedule({required String title, required DateTime start, required Duration length, String? calendarId}) async {
    final meeting = await _repo.schedule(title: title, start: start, length: length);
    final inCalendar = await _inCalendar((c) => c.add(meeting, calendarId: calendarId));
    return PlannedMeeting(meeting: meeting, inCalendar: inCalendar, invitation: await invitation(meeting));
  }

  /// Gives a planned meeting a new name, start or length, and moves its
  /// calendar entry. With [calendarId] the entry goes to that calendar. Null
  /// when the meeting is gone or over.
  Future<PlannedMeeting?> change(Meeting meeting, {required String title, required DateTime start, required Duration length, String? calendarId}) async {
    final changed = await _repo.change(meeting.id, title: title, start: start, length: length);
    if (changed == null) return null;
    // An entry in a calendar this person cannot see is not theirs to move.
    final inCalendar = await _inCalendar((c) async => await c.change(changed, calendarId: calendarId) ? true : null);
    return PlannedMeeting(meeting: changed, inCalendar: inCalendar, invitation: await invitation(changed));
  }

  /// Cancels a planned meeting. Its calendar entry goes too.
  Future<void> cancel(Meeting meeting) async {
    await _repo.remove(meeting.id);
    await _inCalendar((c) async {
      await c.remove(meeting);
      return true;
    });
  }

  /// The message that invites people to [meeting], with the guest link when
  /// there can be one.
  Future<String> invitation(Meeting meeting, {bool? live}) async {
    final link = await guestAddress(meeting);
    return invitationText(
      from: _ref.mounted ? _ref.read(chatRepositoryProvider).me.name : '',
      title: meeting.title,
      code: meeting.code,
      start: meeting.start,
      length: meeting.length,
      link: link,
      live: live ?? meeting.live,
    );
  }

  /// The meeting's guest link, as the address to send. It is made now when
  /// there is none yet. Null where there are no guest links, and when making
  /// one did not work.
  ///
  /// A link made before the meeting works later: when somebody of the team
  /// joins, their app opens the door of the link that is kept with the
  /// meeting and hands over the key of the call (see `CallGuestsController`).
  /// Until then the guest's page says that nobody is there yet, and waits.
  Future<String?> guestAddress(Meeting meeting) async {
    final open = _ref.mounted ? _ref.read(guestDoorProvider) : null;
    if (open == null || meeting.roomId.isEmpty) return null;
    // I am in this meeting's call: the call's own door does it, and hands
    // the key to the server at once.
    if (_ref.read(activeCallProvider)?.meeting?.id == meeting.id) {
      return _ref.read(callGuestsProvider.notifier).linkToShare();
    }
    final door = open(meeting.roomId);
    try {
      final had = meeting.guests;
      if (had != null && had.on) return '${door.address(had.id)}#${had.secret}';
      // Somebody in the call turned the link off. Guests may still be in by
      // it, and a new link would take them out. The people in the call decide.
      if (had != null && meeting.live) return null;
      return await () async {
        final link = GuestLink.fresh(await door.room());
        // First the server, then the team: a link that does not work is
        // never kept or sent. The door stays shut until somebody of the team
        // is in the call.
        await door.put(link.id, open: false);
        await _repo.setGuests(meeting.id, link);
        return '${door.address(link.id)}#${link.secret}';
      }().timeout(linkWait);
    } on Object {
      return null;
    } finally {
      door.close();
    }
  }
}

final meetingPlansProvider = Provider<MeetingPlans>(MeetingPlans.new);
