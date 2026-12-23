import 'package:collection/collection.dart';
import 'package:uuid/uuid.dart';

import '../../data/record_store.dart';
import 'kit/day.dart';
import 'models.dart';

/// Where a new event goes when nobody picked a calendar: the first one that
/// is switched on, else the first one. Null when there is no calendar.
WCalendar? calendarForNew(List<WCalendar> calendars, Set<String> hidden) => calendars.firstWhereOrNull((c) => !hidden.contains(c.id)) ?? calendars.firstOrNull;

/// Every read and write of the calendar goes through here, and from here to
/// the team's [RecordStore].
class CalendarRepository {
  CalendarRepository(this.store, {required this.now});

  final RecordStore store;
  final DateTime Function() now;

  static const _uuid = Uuid();

  String get me => store.me;

  Stream<List<WCalendar>> watchCalendars() => store
      .watch(CalKinds.calendar)
      .map((rs) => rs.map((r) => WCalendar.fromJson({...r.data, 'id': r.id})).sortedBy<num>((c) => c.order));

  Stream<List<CalendarEvent>> watchEvents() =>
      store.watch(CalKinds.event).map((rs) => [for (final r in rs) CalendarEvent.fromJson({...r.data, 'id': r.id})]);

  Stream<List<BusyBlock>> watchBusy() =>
      store.watch(CalKinds.busy).map((rs) => [for (final r in rs) BusyBlock.fromJson({...r.data, 'id': r.id})]);

  Stream<Map<String, EventBrief>> watchBriefs() => store.watch(CalKinds.brief).map((rs) => {
        for (final r in rs) r.id: EventBrief.fromJson({...r.data, 'id': r.id}),
      });

  /// The ids of the calendars I have switched off.
  Stream<Set<String>> watchHidden() => store.watch(CalKinds.view).map((rs) {
        final mine = rs.firstWhereOrNull((r) => r.id == me);
        return {for (final id in (mine?.data['hidden'] as List?) ?? const []) id as String};
      });

  Future<void> setHidden(String calendarId, bool hidden) async {
    final mine = (await store.list(CalKinds.view)).firstWhereOrNull((r) => r.id == me);
    final set = {for (final id in (mine?.data['hidden'] as List?) ?? const []) id as String};
    if (hidden ? !set.add(calendarId) : !set.remove(calendarId)) return;
    await store.put(CalKinds.view, me, {'id': me, 'hidden': set.toList()..sort()});
  }

  /// Colours for new calendars, in turn.
  static const _colors = [0xFF2A9A62, 0xFFB9841A, 0xFFC2417A, 0xFF7A5AF8, 0xFF1F8FA8, 0xFFD2603A];

  /// Makes a calendar. It starts private: only its maker sees it, until it is
  /// shared.
  Future<WCalendar> addCalendar(String name) async {
    final all = await store.list(CalKinds.calendar);
    final c = WCalendar(
      id: _uuid.v4(),
      name: name.trim().isEmpty ? 'New calendar' : name.trim(),
      color: _colors[all.length % _colors.length],
      order: all.length,
    );
    await store.put(CalKinds.calendar, c.id, c.toJson());
    return c;
  }

  /// The calendar a new event goes to, see [calendarForNew]. Right after the
  /// app opened the list may still be on its way: this waits a moment for it.
  Future<WCalendar?> newEventCalendar({Duration wait = const Duration(seconds: 3)}) async {
    final calendars = await watchCalendars().firstWhere((c) => c.isNotEmpty, orElse: () => const []).timeout(wait, onTimeout: () => const []);
    if (calendars.isEmpty) return null;
    final hidden = await watchHidden().first.timeout(wait, onTimeout: () => const {});
    return calendarForNew(calendars, hidden);
  }

  /// The events that stand for the planned meeting with this code.
  Future<List<CalendarEvent>> eventsOfMeeting(String code) async => [
        for (final r in await store.list(CalKinds.event))
          if (r.data['meeting'] == code) CalendarEvent.fromJson({...r.data, 'id': r.id}),
      ];

  Future<CalendarEvent?> _get(String id) async {
    final r = (await store.list(CalKinds.event)).firstWhereOrNull((r) => r.id == id);
    return r == null ? null : CalendarEvent.fromJson({...r.data, 'id': r.id});
  }

  /// Saves a new event and returns it with its id. An empty title becomes
  /// "New event". An end before the start is moved to the start.
  Future<CalendarEvent> addEvent(CalendarEvent draft) async {
    final e = _tidy(draft.copyWith(id: draft.id.isEmpty ? _uuid.v4() : draft.id, createdBy: draft.createdBy ?? me));
    await store.put(CalKinds.event, e.id, e.toJson());
    return e;
  }

  Future<void> saveEvent(CalendarEvent event) async {
    final e = _tidy(event);
    await store.put(CalKinds.event, e.id, e.toJson());
  }

  CalendarEvent _tidy(CalendarEvent e) {
    final title = e.title.trim().isEmpty ? 'New event' : e.title.trim();
    var start = e.start, end = e.end;
    if (e.allDay) {
      start = Day.of(start).at();
      end = Day.of(end).at();
    }
    if (end.isBefore(start)) end = start;
    return e.copyWith(title: title, start: start, end: end, place: e.place.trim(), notes: e.notes.trim());
  }

  /// Deletes an event. For a repeating event this deletes every day of it,
  /// its notes, and the days that were changed on their own.
  Future<void> deleteEvent(String id) async {
    await store.remove(CalKinds.event, id);
    await store.remove(CalKinds.brief, id);
    for (final r in await store.list(CalKinds.event)) {
      if (r.data['series'] == id) await store.remove(CalKinds.event, r.id);
    }
  }

  /// Takes one day out of a repeating event. The other days stay.
  Future<void> skipDay(String id, Day day) async {
    final e = await _get(id);
    if (e == null || e.repeat == null || e.skipped.contains(day)) return;
    await saveEvent(e.copyWith(skipped: [...e.skipped, day]..sort()));
  }

  /// Puts a day back that [skipDay] took out.
  Future<void> unskipDay(String id, Day day) async {
    final e = await _get(id);
    if (e == null || !e.skipped.contains(day)) return;
    await saveEvent(e.copyWith(skipped: [...e.skipped]..remove(day)));
  }

  /// Changes one day of a repeating event and leaves the rest as it was.
  /// The day is taken out of the repeating event and [changed] is saved as
  /// an event of its own. Returns that new event.
  Future<CalendarEvent> changeOneDay(String seriesId, Day day, CalendarEvent changed) async {
    await skipDay(seriesId, day);
    return addEvent(changed.copyWith(id: _uuid.v4(), repeat: null, skipped: const [], seriesId: seriesId));
  }

  /// Moves an event to a new start and keeps its length. Returns the event
  /// as it is now.
  Future<CalendarEvent> moveEvent(CalendarEvent e, DateTime start) async {
    final moved = e.copyWith(start: start, end: e.allDay ? Day.of(start).addDays(e.lastDay.since(e.firstDay)).at() : start.add(e.end.difference(e.start)));
    await saveEvent(moved);
    return moved;
  }

  Future<void> saveBrief(EventBrief brief) => store.put(CalKinds.brief, brief.eventId, brief.toJson());
}

/// Fills a store with the calendar from the design board: the working week
/// around [now], with the board's people, calendars and events.
void seedCalendarDemo(MemoryRecordStore store, DateTime now) {
  final mon = Day.of(now).weekStart;
  const all = ['aina', 'mei', 'daniel', 'ravi', 'sofia', 'tomas'];

  store.seed(CalKinds.calendar, [
    const WCalendar(id: 'mine', name: 'Mine', order: 0).toJson(),
    const WCalendar(id: 'north', name: 'North Studio', color: 0xFF2A9A62, order: 1).toJson(),
    const WCalendar(id: 'launch', name: 'Launch', color: 0xFFE07A2C, order: 2).toJson(),
    const WCalendar(id: 'holidays', name: 'Holidays', color: 0xFFCF4A87, order: 3).toJson(),
  ]);

  CalendarEvent ev(
    String id,
    String cal,
    String title,
    int day,
    int h1,
    int m1,
    int h2,
    int m2,
    List<String> people, {
    bool call = false,
    int? alert,
    Recurrence? repeat,
  }) {
    final d = mon.addDays(day);
    return CalendarEvent(
      id: id,
      calendarId: cal,
      title: title,
      start: d.at(h1, m1),
      end: d.at(h2, m2),
      people: people,
      call: call,
      alertMinutes: alert,
      repeat: repeat,
      createdBy: 'aina',
    );
  }

  const weekly = Recurrence(freq: Freq.weekly);
  final thu = mon.addDays(3);
  store.seed(CalKinds.event, [
    ev('standup', 'north', 'Team stand-up', 0, 9, 30, 10, 15, all, call: true, alert: 10, repeat: weekly).toJson(),
    ev('pricing', 'mine', 'Pricing review', 0, 11, 0, 12, 0, ['aina', 'mei', 'daniel', 'ravi'], call: true, alert: 10).toJson(),
    ev('design', 'north', 'Design check', 0, 14, 0, 15, 0, ['aina', 'ravi', 'sofia'], call: true, alert: 10).toJson(),
    ev('post', 'mine', 'Launch post', 1, 10, 0, 11, 30, ['aina'], alert: 10).toJson(),
    ev('icons', 'north', 'Icon review', 1, 15, 30, 16, 30, ['aina', 'ravi'], call: true, alert: 10).toJson(),
    ev('sync', 'north', 'Weekly sync', 2, 9, 0, 10, 0, all, call: true, alert: 10, repeat: weekly).toJson(),
    ev('checks', 'launch', 'Final checks', 2, 12, 0, 13, 0, ['aina', 'mei', 'daniel'], call: true, alert: 10).toJson(),
    CalendarEvent(
      id: 'launchday',
      calendarId: 'launch',
      title: 'Launch day',
      start: thu.at(),
      end: thu.at(),
      allDay: true,
      people: all,
      alertMinutes: 10,
      createdBy: 'aina',
    ).toJson(),
    ev('golive', 'launch', 'Go live', 3, 10, 0, 10, 45, all, call: true, alert: 10).toJson(),
    ev('toast', 'north', 'Team toast', 3, 16, 0, 17, 0, all, alert: 10).toJson(),
    ev('lookback', 'north', 'Look back', 4, 11, 0, 12, 0, all, call: true, alert: 10).toJson(),
    ev('plan', 'mine', 'Plan next week', 4, 15, 0, 16, 0, ['aina', 'tomas'], alert: 10, repeat: weekly).toJson(),
    CalendarEvent(
      id: 'newyear',
      calendarId: 'holidays',
      title: 'New Year’s Day',
      start: Day(mon.year, 1, 1).at(),
      end: Day(mon.year, 1, 1).at(),
      allDay: true,
      repeat: const Recurrence(freq: Freq.yearly),
    ).toJson(),
  ]);

  // Times teammates are busy with things that are not on a shared calendar.
  BusyBlock busy(String id, String person, int day, int h1, int m1, int h2, int m2) =>
      BusyBlock(id: id, person: person, start: mon.addDays(day).at(h1, m1), end: mon.addDays(day).at(h2, m2));
  store.seed(CalKinds.busy, [
    busy('b1', 'mei', 0, 12, 0, 14, 0).toJson(),
    busy('b2', 'daniel', 1, 9, 0, 9, 30).toJson(),
    busy('b3', 'ravi', 2, 10, 0, 11, 0).toJson(),
  ]);

  store.seed(CalKinds.brief, [
    const EventBrief(
      eventId: 'pricing',
      onDevice: true,
      doc: BriefLink(label: 'Pricing page', kind: 'doc', ref: 'pricing-page'),
      points: [
        BriefPoint('The draft is ready. Mei asked for a numbers check.', link: BriefLink(label: 'launch, 10:24', kind: 'chat', ref: 'launch')),
        BriefPoint('Numbers match. The yearly price needs a second look.', link: BriefLink(label: 'Daniel, 10:33', kind: 'chat', ref: 'launch')),
        BriefPoint('Ravi left two comments on the doc.', link: BriefLink(label: 'Pricing page', kind: 'doc', ref: 'pricing-page')),
      ],
    ).toJson(),
  ]);
}
