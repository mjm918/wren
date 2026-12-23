import 'package:flutter/foundation.dart';

import 'kit/day.dart';

/// The names the calendar's records are saved under in the record store.
class CalKinds {
  static const calendar = 'calendar';
  static const event = 'calendar_event';

  /// Times when a teammate is busy. Only the time is shared, not what it is.
  static const busy = 'calendar_busy';

  /// The short "before this meeting" notes that AI wrote for an event.
  static const brief = 'calendar_brief';

  /// One record per person: which calendars they have switched off.
  static const view = 'calendar_view';
}

const _keep = Object();

/// The alert a new timed event starts with: minutes before it begins.
const newEventAlertMinutes = 10;

/// One calendar in the list on the left: "Mine", "Launch"...
@immutable
class WCalendar {
  const WCalendar({required this.id, required this.name, this.color, this.order = 0});

  final String id;
  final String name;

  /// 0xAARRGGBB. Null means the app's accent colour.
  final int? color;
  final int order;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'color': color, 'order': order};

  factory WCalendar.fromJson(Map<String, dynamic> j) => WCalendar(
        id: j['id'] as String,
        name: (j['name'] as String?) ?? '',
        color: (j['color'] as num?)?.toInt(),
        order: (j['order'] as num?)?.toInt() ?? 0,
      );
}

enum Freq { daily, weekly, monthly, yearly }

/// How an event repeats.
///
/// Every [interval] days, weeks, months or years. A weekly rule can name the
/// [weekdays] (1 is Monday, 7 is Sunday); with none it uses the weekday of
/// the first day. It ends after [until] (that day still counts) or after
/// [count] times, whichever comes first. With neither it never ends.
@immutable
class Recurrence {
  const Recurrence({required this.freq, this.interval = 1, this.weekdays = const [], this.until, this.count});

  final Freq freq;
  final int interval;
  final List<int> weekdays;
  final Day? until;
  final int? count;

  Recurrence copyWith({Freq? freq, int? interval, List<int>? weekdays, Object? until = _keep, Object? count = _keep}) => Recurrence(
        freq: freq ?? this.freq,
        interval: interval ?? this.interval,
        weekdays: weekdays ?? this.weekdays,
        until: identical(until, _keep) ? this.until : until as Day?,
        count: identical(count, _keep) ? this.count : count as int?,
      );

  Map<String, dynamic> toJson() => {
        'freq': freq.name,
        'interval': interval,
        if (weekdays.isNotEmpty) 'weekdays': weekdays,
        if (until != null) 'until': until!.iso,
        if (count != null) 'count': count,
      };

  factory Recurrence.fromJson(Map<String, dynamic> j) => Recurrence(
        freq: Freq.values.firstWhere((f) => f.name == j['freq'], orElse: () => Freq.weekly),
        interval: ((j['interval'] as num?)?.toInt() ?? 1).clamp(1, 999),
        weekdays: [for (final w in (j['weekdays'] as List?) ?? const []) (w as num).toInt()],
        until: Day.tryParse(j['until'] as String?),
        count: (j['count'] as num?)?.toInt(),
      );
}

/// Something in a calendar.
///
/// A timed event runs from [start] to [end] on the local clock. An all-day
/// event covers whole days: [start] is midnight on its first day and [end]
/// is midnight on its last day (a one-day event has both on the same day).
@immutable
class CalendarEvent {
  const CalendarEvent({
    required this.id,
    required this.calendarId,
    required this.title,
    required this.start,
    required this.end,
    this.allDay = false,
    this.place = '',
    this.notes = '',
    this.people = const [],
    this.call = false,
    this.alertMinutes,
    this.repeat,
    this.skipped = const [],
    this.seriesId,
    this.createdBy,
    this.meeting,
  });

  final String id;
  final String calendarId;
  final String title;
  final DateTime start, end;
  final bool allDay;
  final String place, notes;

  /// Ids of the people who are in it.
  final List<String> people;

  /// It has a Wren Meetings call to join.
  final bool call;

  /// The code of the planned meeting this event stands for. "Join" then goes
  /// to exactly that meeting, and the two are kept in step. Null for an event
  /// that was not made by planning a meeting.
  final String? meeting;

  /// Minutes before the start to show an alert. Null means no alert.
  final int? alertMinutes;
  final Recurrence? repeat;

  /// Days of a repeating event that were deleted or moved on their own.
  final List<Day> skipped;

  /// Set on an event that was one day of a repeating event before it was
  /// changed on its own. It is the id of that repeating event.
  final String? seriesId;
  final String? createdBy;

  Day get firstDay => Day.of(start);

  /// The last day it touches. A timed event that ends at midnight does not
  /// touch the next day.
  Day get lastDay {
    if (allDay) return Day.of(end);
    if (!end.isAfter(start)) return firstDay;
    final d = Day.of(end);
    return end.hour == 0 && end.minute == 0 && d > firstDay ? d.addDays(-1) : d;
  }

  int get minutes => allDay ? 0 : end.difference(start).inMinutes;

  /// The planned meeting follows what happens to this event. One day of a
  /// repeating event that was changed on its own does not count: it only
  /// keeps the code, so "Join" still finds the meeting.
  bool get leadsMeeting => meeting != null && seriesId == null;

  CalendarEvent copyWith({
    String? id,
    String? calendarId,
    String? title,
    DateTime? start,
    DateTime? end,
    bool? allDay,
    String? place,
    String? notes,
    List<String>? people,
    bool? call,
    Object? alertMinutes = _keep,
    Object? repeat = _keep,
    List<Day>? skipped,
    Object? seriesId = _keep,
    Object? createdBy = _keep,
    Object? meeting = _keep,
  }) =>
      CalendarEvent(
        id: id ?? this.id,
        calendarId: calendarId ?? this.calendarId,
        title: title ?? this.title,
        start: start ?? this.start,
        end: end ?? this.end,
        allDay: allDay ?? this.allDay,
        place: place ?? this.place,
        notes: notes ?? this.notes,
        people: people ?? this.people,
        call: call ?? this.call,
        alertMinutes: identical(alertMinutes, _keep) ? this.alertMinutes : alertMinutes as int?,
        repeat: identical(repeat, _keep) ? this.repeat : repeat as Recurrence?,
        skipped: skipped ?? this.skipped,
        seriesId: identical(seriesId, _keep) ? this.seriesId : seriesId as String?,
        createdBy: identical(createdBy, _keep) ? this.createdBy : createdBy as String?,
        meeting: identical(meeting, _keep) ? this.meeting : meeting as String?,
      );

  /// Timed events are saved as exact moments (UTC), so people in other time
  /// zones see them at the right hour. All-day events are saved as dates.
  Map<String, dynamic> toJson() => {
        'id': id,
        'calendar': calendarId,
        'title': title,
        'allDay': allDay,
        'start': allDay ? Day.of(start).iso : start.toUtc().toIso8601String(),
        'end': allDay ? Day.of(end).iso : end.toUtc().toIso8601String(),
        if (place.isNotEmpty) 'place': place,
        if (notes.isNotEmpty) 'notes': notes,
        'people': people,
        'call': call,
        if (alertMinutes != null) 'alert': alertMinutes,
        if (repeat != null) 'repeat': repeat!.toJson(),
        if (skipped.isNotEmpty) 'skipped': [for (final d in skipped) d.iso],
        if (seriesId != null) 'series': seriesId,
        if (createdBy != null) 'by': createdBy,
        if (meeting != null) 'meeting': meeting,
      };

  factory CalendarEvent.fromJson(Map<String, dynamic> j) {
    final allDay = j['allDay'] == true;
    DateTime read(Object? v) {
      final s = v as String? ?? '';
      if (allDay) return (Day.tryParse(s.length >= 10 ? s.substring(0, 10) : s) ?? const Day(1970, 1, 1)).at();
      return (DateTime.tryParse(s) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)).toLocal();
    }

    final start = read(j['start']);
    var end = read(j['end']);
    if (end.isBefore(start)) end = start;
    return CalendarEvent(
      id: j['id'] as String,
      calendarId: (j['calendar'] as String?) ?? '',
      title: (j['title'] as String?) ?? '',
      start: start,
      end: end,
      allDay: allDay,
      place: (j['place'] as String?) ?? '',
      notes: (j['notes'] as String?) ?? '',
      people: [for (final p in (j['people'] as List?) ?? const []) p as String],
      call: j['call'] == true,
      alertMinutes: (j['alert'] as num?)?.toInt(),
      repeat: j['repeat'] is Map ? Recurrence.fromJson(Map<String, dynamic>.from(j['repeat'] as Map)) : null,
      skipped: [
        for (final d in (j['skipped'] as List?) ?? const [])
          if (Day.tryParse(d as String?) case final Day day) day,
      ],
      seriesId: j['series'] as String?,
      createdBy: j['by'] as String?,
      meeting: switch (j['meeting']) {
        final String code when code.isNotEmpty => code,
        _ => null,
      },
    );
  }
}

/// A time when one person cannot meet. What they do then stays private.
@immutable
class BusyBlock {
  const BusyBlock({required this.id, required this.person, required this.start, required this.end});

  final String id;
  final String person;
  final DateTime start, end;

  Map<String, dynamic> toJson() => {
        'id': id,
        'person': person,
        'start': start.toUtc().toIso8601String(),
        'end': end.toUtc().toIso8601String(),
      };

  factory BusyBlock.fromJson(Map<String, dynamic> j) => BusyBlock(
        id: j['id'] as String,
        person: (j['person'] as String?) ?? '',
        start: (DateTime.tryParse(j['start'] as String? ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)).toLocal(),
        end: (DateTime.tryParse(j['end'] as String? ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)).toLocal(),
      );
}

/// Something a note points to: a chat message or a doc.
@immutable
class BriefLink {
  const BriefLink({required this.label, required this.kind, this.ref});

  /// The words shown, like "Daniel, 10:33".
  final String label;

  /// 'chat' or 'doc'.
  final String kind;

  /// The id of the chat or doc, for the part of the app that opens it.
  final String? ref;

  Map<String, dynamic> toJson() => {'label': label, 'kind': kind, if (ref != null) 'ref': ref};

  factory BriefLink.fromJson(Map<String, dynamic> j) =>
      BriefLink(label: (j['label'] as String?) ?? '', kind: (j['kind'] as String?) ?? 'chat', ref: j['ref'] as String?);
}

@immutable
class BriefPoint {
  const BriefPoint(this.text, {this.link});
  final String text;
  final BriefLink? link;

  Map<String, dynamic> toJson() => {'text': text, if (link != null) 'link': link!.toJson()};

  factory BriefPoint.fromJson(Map<String, dynamic> j) => BriefPoint(
        (j['text'] as String?) ?? '',
        link: j['link'] is Map ? BriefLink.fromJson(Map<String, dynamic>.from(j['link'] as Map)) : null,
      );
}

/// The few lines AI wrote to get someone ready for a meeting. The id is the
/// id of the event.
@immutable
class EventBrief {
  const EventBrief({required this.eventId, required this.points, this.doc, this.onDevice = false});

  final String eventId;
  final List<BriefPoint> points;

  /// The doc the meeting is about, for the "Open doc" button.
  final BriefLink? doc;

  /// The notes were made on this computer and never left it.
  final bool onDevice;

  Map<String, dynamic> toJson() => {
        'id': eventId,
        'points': [for (final p in points) p.toJson()],
        if (doc != null) 'doc': doc!.toJson(),
        'onDevice': onDevice,
      };

  factory EventBrief.fromJson(Map<String, dynamic> j) => EventBrief(
        eventId: j['id'] as String,
        points: [for (final p in (j['points'] as List?) ?? const []) BriefPoint.fromJson(Map<String, dynamic>.from(p as Map))],
        doc: j['doc'] is Map ? BriefLink.fromJson(Map<String, dynamic>.from(j['doc'] as Map)) : null,
        onDevice: j['onDevice'] == true,
      );
}
