import 'kit/day.dart';
import 'kit/people.dart';
import 'models.dart';
import 'recurrence.dart';

/// One showing of an event on the calendar. A plain event has one; a
/// repeating event has one for every day it falls on.
class Occurrence {
  const Occurrence({required this.event, required this.start, required this.end});

  final CalendarEvent event;
  final DateTime start, end;

  bool get allDay => event.allDay;
  Day get day => Day.of(start);

  Day get lastDay {
    if (allDay) return Day.of(end);
    if (!end.isAfter(start)) return day;
    final d = Day.of(end);
    return end.hour == 0 && end.minute == 0 && d > day ? d.addDays(-1) : d;
  }

  int get minutes => allDay ? 0 : end.difference(start).inMinutes;

  /// Names this showing: the event id and the day it starts.
  String get key => '${event.id}@${day.iso}';

  bool covers(Day d) => day <= d && lastDay >= d;
}

/// Every showing of [events] that touches the days [from] to [to], in the
/// order they start. Repeating events are spread out over the range.
List<Occurrence> expandEvents(Iterable<CalendarEvent> events, Day from, Day to) {
  final out = <Occurrence>[];
  for (final e in events) {
    final first = e.firstDay;
    final span = e.lastDay.since(first);
    final rule = e.repeat;
    if (rule == null) {
      if (first <= to && e.lastDay >= from) out.add(Occurrence(event: e, start: e.start, end: e.end));
      continue;
    }
    // The end is kept as "so many days later, at this clock time", so a
    // clock change in between cannot shift it.
    final endAfter = Day.of(e.end).since(first);
    for (final d in repeatDays(rule, first, from.addDays(-span), to, skipped: e.skipped)) {
      out.add(Occurrence(
        event: e,
        start: d.at(e.start.hour, e.start.minute),
        end: d.addDays(endAfter).at(e.end.hour, e.end.minute),
      ));
    }
  }
  out.sort(compareOccurrences);
  return out;
}

int compareOccurrences(Occurrence a, Occurrence b) {
  final s = a.start.compareTo(b.start);
  if (s != 0) return s;
  final l = b.end.compareTo(a.end);
  if (l != 0) return l;
  final t = a.event.title.compareTo(b.event.title);
  return t != 0 ? t : a.event.id.compareTo(b.event.id);
}

/// A timed showing placed in a day column. Events that overlap sit side by
/// side: [col] is which lane it is in, out of [cols] lanes.
class Placed {
  const Placed({required this.occ, required this.startMin, required this.endMin, required this.col, required this.cols});
  final Occurrence occ;

  /// Minutes from midnight of the day shown, cut to that day.
  final int startMin, endMin;
  final int col, cols;
}

/// The shortest an event is drawn, in minutes. A five minute event still
/// needs room for its name.
const minShownMinutes = 20;

/// Lays out the timed events of one day. Events that overlap share the
/// width, each in its own lane; events that do not touch get the full width.
List<Placed> layoutDay(Iterable<Occurrence> all, Day day) {
  final dayStart = day.at();
  final dayEnd = day.addDays(1).at();
  final items = <({Occurrence occ, int a, int b})>[];
  for (final o in all) {
    if (o.allDay) continue;
    final noLength = !o.end.isAfter(o.start);
    final touches = o.start.isBefore(dayEnd) && (noLength ? !o.start.isBefore(dayStart) : o.end.isAfter(dayStart));
    if (!touches) continue;
    final a = o.start.isBefore(dayStart) ? 0 : o.start.hour * 60 + o.start.minute;
    var b = !o.end.isBefore(dayEnd) ? 24 * 60 : o.end.hour * 60 + o.end.minute;
    if (b < a + minShownMinutes) b = a + minShownMinutes;
    if (b > 24 * 60) b = 24 * 60;
    items.add((occ: o, a: a, b: b));
  }
  items.sort((x, y) {
    if (x.a != y.a) return x.a - y.a;
    if (x.b != y.b) return y.b - x.b;
    return compareOccurrences(x.occ, y.occ);
  });

  final out = <Placed>[];
  var group = <({Occurrence occ, int a, int b, int col})>[];
  var groupEnd = -1;
  final laneEnds = <int>[];

  void close() {
    for (final g in group) {
      out.add(Placed(occ: g.occ, startMin: g.a, endMin: g.b, col: g.col, cols: laneEnds.length));
    }
    group = [];
    laneEnds.clear();
  }

  for (final it in items) {
    if (group.isNotEmpty && it.a >= groupEnd) close();
    var lane = laneEnds.indexWhere((end) => end <= it.a);
    if (lane < 0) {
      lane = laneEnds.length;
      laneEnds.add(it.b);
    } else {
      laneEnds[lane] = it.b;
    }
    group.add((occ: it.occ, a: it.a, b: it.b, col: lane));
    if (it.b > groupEnd) groupEnd = it.b;
  }
  close();
  return out;
}

/// The all-day events that cover [day].
List<Occurrence> allDayOn(Iterable<Occurrence> all, Day day) => [
      for (final o in all)
        if (o.allDay && o.covers(day)) o,
    ];

/// A meeting is a timed event with at least two people in it.
bool isMeeting(Occurrence o) => !o.allDay && o.event.people.length >= 2;

/// Minutes spent in meetings on [day]. Two meetings at the same time are
/// counted once: nobody sits in both.
int meetingMinutes(Iterable<Occurrence> all, Day day) {
  final spans = _busyOn(all, day, isMeeting)..sort((x, y) => x.a - y.a);
  var sum = 0, at = 0;
  for (final s in spans) {
    final from = s.a > at ? s.a : at;
    if (s.b > from) {
      sum += s.b - from;
      at = s.b;
    }
  }
  return sum;
}

/// A free stretch of a working day.
class FocusTime {
  const FocusTime({required this.day, required this.startMin, required this.endMin});
  final Day day;
  final int startMin, endMin;
  int get minutes => endMin - startMin;
}

/// Working hours used to look for free time.
const workStart = 9 * 60, workEnd = 18 * 60;

/// The longest free stretch left in the working week of [weekStart].
///
/// Looks at Monday to Friday, 9:00 to 18:00, from [now] on. A day with an
/// all-day event is left out. When two stretches are as long, the earlier
/// one wins. Null when the week has no free hour left.
FocusTime? bestFocus(Iterable<Occurrence> all, Day weekStart, DateTime now) {
  final today = Day.of(now);
  FocusTime? best;
  for (var i = 0; i < 5; i++) {
    final day = weekStart.addDays(i);
    if (day < today) continue;
    if (allDayOn(all, day).isNotEmpty) continue;
    var from = workStart;
    if (day == today) {
      final m = _roundUp(now.hour * 60 + now.minute, 30);
      if (m > from) from = m;
    }
    for (final gap in _freeGaps(_busyOn(all, day, (o) => true), from, workEnd)) {
      if (gap.b - gap.a < 60) continue;
      if (best == null || gap.b - gap.a > best.minutes) best = FocusTime(day: day, startMin: gap.a, endMin: gap.b);
    }
  }
  return best;
}

/// "Wednesday after 13:00", "Tuesday before 12:00", "all of Friday".
String focusWords(FocusTime f) {
  final name = f.day.longWeekday;
  if (f.startMin <= workStart && f.endMin >= workEnd) return 'all of $name';
  if (f.endMin >= workEnd) return '$name after ${minutesText(f.startMin)}';
  if (f.startMin <= workStart) return '$name before ${minutesText(f.endMin)}';
  return '$name, ${minutesText(f.startMin)} to ${minutesText(f.endMin)}';
}

/// A time when everyone can meet.
class Slot {
  const Slot({required this.day, required this.startMin, required this.minutes});
  final Day day;
  final int startMin, minutes;
  DateTime get start => day.at(startMin ~/ 60, startMin % 60);
  DateTime get end => day.at((startMin + minutes) ~/ 60, (startMin + minutes) % 60);
}

/// Times for a short follow-up after [after]: the first time on each of the
/// next working days when none of [people] has anything on.
///
/// Looks at 9:00 to 18:00, Monday to Friday, starting from [now] or the end
/// of the event, whichever is later. Uses the events these people are in
/// and their [busy] times. A day with an all-day event is left out.
List<Slot> findSlots({
  required Occurrence after,
  required Iterable<Occurrence> all,
  required Iterable<BusyBlock> busy,
  required DateTime now,
  required Set<String> people,
  int minutes = 30,
  int want = 3,
  int lookAheadDays = 21,
}) {
  final out = <Slot>[];
  final end = after.allDay ? after.lastDay.addDays(1).at() : after.end;
  final begin = end.isAfter(now) ? end : now;
  final firstDay = Day.of(begin);
  for (var i = 0; i < lookAheadDays && out.length < want; i++) {
    final day = firstDay.addDays(i);
    if (day.isWeekend) continue;
    if (allDayOn(all, day).any((o) => o.key != after.key)) continue;
    var from = workStart;
    if (i == 0) {
      final m = _roundUp(begin.hour * 60 + begin.minute, 30);
      if (m > from) from = m;
    }
    final taken = _busyOn(all, day, (o) => o.event.people.any(people.contains));
    final a = day.at(), b = day.addDays(1).at();
    for (final block in busy) {
      if (!people.contains(block.person)) continue;
      if (!block.start.isBefore(b) || !block.end.isAfter(a)) continue;
      taken.add((
        a: block.start.isBefore(a) ? 0 : block.start.hour * 60 + block.start.minute,
        b: !block.end.isBefore(b) ? 24 * 60 : block.end.hour * 60 + block.end.minute,
      ));
    }
    for (final gap in _freeGaps(taken, from, workEnd)) {
      final start = _roundUp(gap.a, 30);
      if (start + minutes <= gap.b) {
        out.add(Slot(day: day, startMin: start, minutes: minutes));
        break;
      }
    }
  }
  return out;
}

int _roundUp(int minutes, int step) => ((minutes + step - 1) ~/ step) * step;

List<({int a, int b})> _busyOn(Iterable<Occurrence> all, Day day, bool Function(Occurrence) want) {
  final a = day.at(), b = day.addDays(1).at();
  final out = <({int a, int b})>[];
  for (final o in all) {
    if (o.allDay || !want(o)) continue;
    if (!o.start.isBefore(b) || !o.end.isAfter(a)) continue;
    out.add((
      a: o.start.isBefore(a) ? 0 : o.start.hour * 60 + o.start.minute,
      b: !o.end.isBefore(b) ? 24 * 60 : o.end.hour * 60 + o.end.minute,
    ));
  }
  return out;
}

/// The stretches between [from] and [to] that no busy time touches.
List<({int a, int b})> _freeGaps(List<({int a, int b})> busy, int from, int to) {
  final sorted = [...busy]..sort((x, y) => x.a - y.a);
  final out = <({int a, int b})>[];
  var at = from;
  for (final s in sorted) {
    if (s.b <= at) continue;
    if (s.a >= to) break;
    if (s.a > at) out.add((a: at, b: s.a));
    if (s.b > at) at = s.b;
  }
  if (at < to) out.add((a: at, b: to));
  return out;
}

/// What a line of plain words means as an event.
class QuickEvent {
  const QuickEvent({required this.title, required this.day, this.startMin, this.minutes = 60, this.people = const []});

  final String title;
  final Day day;

  /// Minutes from midnight. Null means an all-day event.
  final int? startMin;
  final int minutes;

  /// Ids of teammates named in the words.
  final List<String> people;

  bool get allDay => startMin == null;
}

const _weekdayWords = {
  'monday': 1, 'mon': 1, 'tuesday': 2, 'tue': 2, 'tues': 2, 'wednesday': 3, 'wed': 3, 'thursday': 4, 'thu': 4, 'thur': 4, 'thurs': 4,
  'friday': 5, 'fri': 5, 'saturday': 6, 'sat': 6, 'sunday': 7, 'sun': 7, //
};

const _monthWords = {
  'jan': 1, 'january': 1, 'feb': 2, 'february': 2, 'mar': 3, 'march': 3, 'apr': 4, 'april': 4, 'may': 5, 'jun': 6, 'june': 6,
  'jul': 7, 'july': 7, 'aug': 8, 'august': 8, 'sep': 9, 'sept': 9, 'september': 9, 'oct': 10, 'october': 10, 'nov': 11, 'november': 11,
  'dec': 12, 'december': 12, //
};

/// Reads a line like "Lunch with Mei tomorrow at 1".
///
/// It finds the day ("today", "tomorrow", "friday", "next monday", "12 dec"),
/// the time ("at 1", "1pm", "13:00", "noon"), the length ("for 30 min",
/// "for 2 hours") and teammates by first name. What is left is the title.
/// A bare hour from 1 to 7 means the afternoon. With no time it is an
/// all-day event. With no day it is today, or tomorrow if that time has
/// passed. Null when there are no words for a title.
QuickEvent? parseQuickEvent(String text, DateTime now, List<TeamPerson> people) {
  var rest = ' ${text.trim()} ';
  if (rest.trim().isEmpty) return null;
  final today = Day.of(now);
  Day? day;
  int? startMin;
  var minutes = 60;

  String cut(RegExpMatch m) => '${rest.substring(0, m.start)} ${rest.substring(m.end)}';

  // Length: "for 30 min", "for 2 hours", "for 1.5 h".
  final len = RegExp(r'\sfor\s+(\d+(?:[.,]\d+)?)\s*(minutes|minute|mins|min|m|hours|hour|hrs|hr|h)(?=\s)', caseSensitive: false).firstMatch(rest);
  if (len != null) {
    final n = double.parse(len[1]!.replaceAll(',', '.'));
    final got = (len[2]!.toLowerCase().startsWith('m') ? n : n * 60).round();
    if (got >= 5 && got <= 24 * 60) {
      minutes = got;
      rest = cut(len);
    }
  }

  // Day words.
  final rel = RegExp(r'\s(?:on\s+)?(today|tonight|tomorrow)(?=\s)', caseSensitive: false).firstMatch(rest);
  if (rel != null) {
    day = rel[1]!.toLowerCase() == 'tomorrow' ? today.addDays(1) : today;
    rest = cut(rel);
  }
  if (day == null) {
    final names = _weekdayWords.keys.join('|');
    final wd = RegExp('\\s(?:on\\s+)?(next\\s+|this\\s+)?($names)(?=\\s)', caseSensitive: false).firstMatch(rest);
    if (wd != null) {
      final want = _weekdayWords[wd[2]!.toLowerCase()]!;
      var ahead = (want - today.weekday) % 7;
      if (ahead == 0) ahead = 7;
      var d = today.addDays(ahead);
      // "next friday" said on a Monday means the Friday of next week.
      if ((wd[1] ?? '').toLowerCase().startsWith('next') && d.weekStart == today.weekStart) d = d.addDays(7);
      day = d;
      rest = cut(wd);
    }
  }
  if (day == null) {
    final months = _monthWords.keys.join('|');
    final a = RegExp('\\s(?:on\\s+)?(\\d{1,2})(?:st|nd|rd|th)?\\s+($months)(?=\\s)', caseSensitive: false).firstMatch(rest);
    final b = a == null ? RegExp('\\s(?:on\\s+)?($months)\\s+(\\d{1,2})(?:st|nd|rd|th)?(?=\\s)', caseSensitive: false).firstMatch(rest) : null;
    final m = a ?? b;
    if (m != null) {
      final dayNo = int.parse(a != null ? m[1]! : m[2]!);
      final month = _monthWords[(a != null ? m[2]! : m[1]!).toLowerCase()]!;
      var year = today.year;
      if (dayNo >= 1 && dayNo <= Day.daysInMonth(year, month)) {
        var d = Day(year, month, dayNo);
        // A date that has passed means next year.
        if (d < today) {
          year++;
          d = Day(year, month, dayNo > Day.daysInMonth(year, month) ? Day.daysInMonth(year, month) : dayNo);
        }
        day = d;
        rest = cut(m);
      }
    }
  }

  // Time words.
  final word = RegExp(r'\s(?:at\s+)?(noon|midday|midnight)(?=\s)', caseSensitive: false).firstMatch(rest);
  if (word != null) {
    startMin = word[1]!.toLowerCase() == 'midnight' ? 0 : 12 * 60;
    rest = cut(word);
  } else {
    final at = RegExp(r'\s(at\s+)?(\d{1,2})(?:[:.](\d{2}))?\s*(am|pm)?(?=\s)', caseSensitive: false);
    for (final m in at.allMatches(rest)) {
      final saidAt = m[1] != null, half = m[4]?.toLowerCase(), mins = m[3];
      // A bare number ("room 4") is only a time after "at" or with am/pm or minutes.
      if (!saidAt && half == null && mins == null) continue;
      var h = int.parse(m[2]!);
      final mm = mins == null ? 0 : int.parse(mins);
      if (mm > 59) continue;
      if (half != null) {
        if (h < 1 || h > 12) continue;
        if (half == 'pm' && h < 12) h += 12;
        if (half == 'am' && h == 12) h = 0;
      } else if (mins == null && h >= 1 && h <= 7) {
        h += 12;
      }
      if (h > 23) continue;
      startMin = h * 60 + mm;
      rest = cut(m);
      break;
    }
  }

  // Teammates named by first name.
  final lower = rest.toLowerCase();
  final who = <String>[
    for (final p in people)
      if (RegExp('\\b${RegExp.escape(p.firstName.toLowerCase())}\\b').hasMatch(lower)) p.id,
  ];

  var title = rest.replaceAll(RegExp(r'\s+'), ' ').trim();
  // Small words left hanging at the end, after the day and time went.
  title = title.replaceAll(RegExp(r'(\s+(at|on|for|from))+$', caseSensitive: false), '').trim();
  if (title.isEmpty) return null;
  title = title[0].toUpperCase() + title.substring(1);

  if (day == null) {
    day = today;
    if (startMin != null && startMin <= now.hour * 60 + now.minute) day = today.addDays(1);
  }
  return QuickEvent(title: title, day: day, startMin: startMin, minutes: minutes, people: who);
}

/// "Mon 7 Dec, 11:00 to 12:00", "Thu 10 Dec, all day", "Mon 7 to Wed 9 Dec".
String whenWords(Occurrence o) {
  final a = o.day, b = o.lastDay;
  if (o.allDay) {
    if (a == b) return '${a.weekdayDayMonth}, all day';
    return '${a.weekdayDayMonth} to ${b.weekdayDayMonth}';
  }
  final endDay = Day.of(o.end);
  if (endDay == a || (b == a)) return '${a.weekdayDayMonth}, ${timeOf(o.start)} to ${timeOf(o.end)}';
  return '${a.weekdayDayMonth}, ${timeOf(o.start)} to ${endDay.weekdayDayMonth}, ${timeOf(o.end)}';
}

/// "in 18 min". Null when it has started or is more than an hour away.
String? startsInWords(Occurrence o, DateTime now) {
  if (o.allDay) return null;
  final m = o.start.difference(now).inMinutes;
  if (o.start.isAfter(now) && m <= 60) return m <= 0 ? 'in under a minute' : 'in ${lengthText(m)}';
  return null;
}

/// True while a timed event is going on.
bool isNow(Occurrence o, DateTime now) => !o.allDay && !o.start.isAfter(now) && o.end.isAfter(now);

/// "Today 11:00", "Tue 10:00", "21 Dec 9:30", "Thu, all day".
String shortWhen(Occurrence o, Day today) {
  final d = o.day;
  final ahead = d.since(today);
  final dayWord = ahead == 0 ? 'Today' : (ahead > 0 && ahead < 7 ? d.shortWeekday : d.dayMonth);
  return o.allDay ? '$dayWord, all day' : '$dayWord ${timeOf(o.start)}';
}
