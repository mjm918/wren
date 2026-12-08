import 'package:flutter/foundation.dart';

/// A calendar date with no time and no time zone.
///
/// All date maths goes through UTC, where every day has 24 hours, so a clock
/// change (summer time) can never move or skip a day.
@immutable
class Day implements Comparable<Day> {
  const Day(this.year, this.month, this.day);

  /// The date part of [t], as it reads on the clock where the app runs.
  factory Day.of(DateTime t) => Day(t.year, t.month, t.day);

  /// Reads "2026-12-07". Throws on anything else.
  factory Day.parse(String s) => tryParse(s) ?? (throw FormatException('Not a date', s));

  static Day? tryParse(String? s) {
    if (s == null) return null;
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s);
    if (m == null) return null;
    final y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
    if (mo < 1 || mo > 12 || d < 1 || d > daysInMonth(y, mo)) return null;
    return Day(y, mo, d);
  }

  final int year, month, day;

  DateTime get _utc => DateTime.utc(year, month, day);

  /// 1 is Monday, 7 is Sunday.
  int get weekday => _utc.weekday;

  Day addDays(int n) {
    final d = DateTime.utc(year, month, day + n);
    return Day(d.year, d.month, d.day);
  }

  /// Moves by whole months. A day that does not exist in the new month (the
  /// 31st in April) becomes that month's last day.
  Day addMonths(int n, {int? keepDay}) {
    final first = DateTime.utc(year, month + n, 1);
    final want = keepDay ?? day;
    final last = daysInMonth(first.year, first.month);
    return Day(first.year, first.month, want > last ? last : want);
  }

  /// Days from [other] to this day. Negative when this day is earlier.
  int since(Day other) => _utc.difference(other._utc).inDays;

  /// The Monday of this day's week.
  Day get weekStart => addDays(1 - weekday);
  Day get monthStart => Day(year, month, 1);
  Day get monthEnd => Day(year, month, daysInMonth(year, month));
  bool get isWeekend => weekday >= 6;

  /// This date on the local clock, at the given time.
  DateTime at([int hour = 0, int minute = 0]) => DateTime(year, month, day, hour, minute);

  static int daysInMonth(int y, int m) => DateTime.utc(y, m + 1, 0).day;
  static bool isLeapYear(int y) => daysInMonth(y, 2) == 29;

  /// ISO week number: weeks start on Monday, week 1 holds the first Thursday.
  int get isoWeek {
    final thursday = addDays(4 - weekday);
    final jan1 = Day(thursday.year, 1, 1);
    return 1 + thursday.since(jan1) ~/ 7;
  }

  String get iso => '${year.toString().padLeft(4, '0')}-${_two(month)}-${_two(day)}';

  bool operator <(Day o) => compareTo(o) < 0;
  bool operator >(Day o) => compareTo(o) > 0;
  bool operator <=(Day o) => compareTo(o) <= 0;
  bool operator >=(Day o) => compareTo(o) >= 0;

  @override
  int compareTo(Day o) => year != o.year ? year - o.year : (month != o.month ? month - o.month : day - o.day);

  @override
  bool operator ==(Object other) => other is Day && other.year == year && other.month == month && other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() => iso;
}

String _two(int n) => n.toString().padLeft(2, '0');

const weekdayShort = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const weekdayLong = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const monthShort = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const monthLong = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

extension DayWords on Day {
  String get shortWeekday => weekdayShort[weekday - 1];
  String get longWeekday => weekdayLong[weekday - 1];
  String get shortMonth => monthShort[month - 1];
  String get longMonth => monthLong[month - 1];

  /// "7 Dec"
  String get dayMonth => '$day $shortMonth';

  /// "Mon 7 Dec"
  String get weekdayDayMonth => '$shortWeekday $day $shortMonth';
}

/// "9:05" by default, "09:05" with [pad].
String clockText(int hour, int minute, {bool pad = false}) => '${pad ? _two(hour) : hour}:${_two(minute)}';

String timeOf(DateTime t, {bool pad = false}) => clockText(t.hour, t.minute, pad: pad);

/// Minutes since midnight as a clock time.
String minutesText(int minutes, {bool pad = false}) => clockText(minutes ~/ 60, minutes % 60, pad: pad);

/// Reads a time someone typed: "17:00", "9.30", "5pm", "5:30 pm", "1730".
/// Returns minutes since midnight, or null.
int? parseClock(String input) {
  final s = input.trim().toLowerCase().replaceAll(' ', '');
  final m = RegExp(r'^(\d{1,2})(?:[:.h]?(\d{2}))?(am|pm)?$').firstMatch(s);
  if (m == null) return null;
  var h = int.parse(m[1]!);
  final min = m[2] == null ? 0 : int.parse(m[2]!);
  final half = m[3];
  if (min > 59) return null;
  if (half != null) {
    if (h < 1 || h > 12) return null;
    if (half == 'pm' && h < 12) h += 12;
    if (half == 'am' && h == 12) h = 0;
  }
  if (h > 23) return null;
  return h * 60 + min;
}

/// "45 min", "1 h", "9 h 30 min".
String lengthText(int minutes) {
  final h = minutes ~/ 60, m = minutes % 60;
  if (h == 0) return '$m min';
  if (m == 0) return '$h h';
  return '$h h $m min';
}
