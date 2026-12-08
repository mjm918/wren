import 'kit/day.dart';
import 'models.dart';

/// The days a repeating event falls on, from [from] to [to] (both count).
///
/// [first] is the day of the very first time. Everything here is plain date
/// maths on [Day], so clock changes (summer time) cannot move a day.
///
/// Rules:
/// - daily: every [Recurrence.interval] days.
/// - weekly: on the chosen weekdays, every N weeks. Weeks start on Monday
///   and are counted from the week of [first]. Days before [first] are out.
/// - monthly: on the same day of the month. If the month is too short (the
///   31st in April, the 30th in February) it falls on the month's last day.
/// - yearly: on the same date. 29 February falls on 28 February in years
///   that have no 29th.
/// - [Recurrence.until]: that day still counts.
/// - [Recurrence.count]: the first time is number one. Skipped days still
///   use up a number, so deleting one day does not add a new one at the end.
/// - [skipped] days are left out.
List<Day> repeatDays(Recurrence rule, Day first, Day from, Day to, {Iterable<Day> skipped = const []}) {
  final out = <Day>[];
  if (to < from || to < first) return out;
  final step = rule.interval < 1 ? 1 : rule.interval;
  final count = rule.count;
  if (count != null && count <= 0) return out;
  var last = to;
  if (rule.until != null && rule.until! < last) last = rule.until!;
  if (last < first) return out;
  final skip = skipped.toSet();

  void add(Day d) {
    if (d >= from && d <= last && !skip.contains(d)) out.add(d);
  }

  switch (rule.freq) {
    case Freq.daily:
      // Jump close to the range, so far-away ranges stay fast.
      var k = from > first ? (from.since(first) + step - 1) ~/ step : 0;
      while (count == null || k < count) {
        final d = first.addDays(k * step);
        if (d > last) break;
        add(d);
        k++;
      }

    case Freq.weekly:
      final days = (rule.weekdays.isEmpty ? [first.weekday] : rule.weekdays.where((w) => w >= 1 && w <= 7).toSet().toList())..sort();
      if (days.isEmpty) return out;
      final base = first.weekStart;
      // How many of the first week's days are on or after the first day.
      final inFirstWeek = days.where((w) => w >= first.weekday).length;
      var week = from > first ? from.weekStart.since(base) ~/ (7 * step) : 0;
      outer:
      while (true) {
        final monday = base.addDays(week * step * 7);
        if (monday > last) break;
        for (var i = 0; i < days.length; i++) {
          final d = monday.addDays(days[i] - 1);
          if (d < first) continue;
          final number = week == 0 ? days.sublist(0, i).where((w) => w >= first.weekday).length : inFirstWeek + (week - 1) * days.length + i;
          if (count != null && number >= count) break outer;
          if (d > last) break outer;
          add(d);
        }
        week++;
      }

    case Freq.monthly:
      final monthsApart = (from.year - first.year) * 12 + from.month - first.month;
      var k = monthsApart > 0 ? monthsApart ~/ step : 0;
      while (count == null || k < count) {
        final d = first.addMonths(k * step);
        if (d > last) break;
        add(d);
        k++;
      }

    case Freq.yearly:
      final yearsApart = from.year - first.year;
      var k = yearsApart > 0 ? yearsApart ~/ step : 0;
      while (count == null || k < count) {
        final d = first.addMonths(k * step * 12);
        if (d > last) break;
        add(d);
        k++;
      }
  }
  return out;
}

/// "Every week", "Every 2 weeks on Mon, Wed", "Every month, 5 times"...
String repeatWords(Recurrence? rule, Day first) {
  if (rule == null) return 'Does not repeat';
  final n = rule.interval < 1 ? 1 : rule.interval;
  final unit = switch (rule.freq) { Freq.daily => 'day', Freq.weekly => 'week', Freq.monthly => 'month', Freq.yearly => 'year' };
  var s = n == 1 ? 'Every $unit' : 'Every $n ${unit}s';
  if (rule.freq == Freq.weekly) {
    final days = (rule.weekdays.toSet().toList()..sort());
    if (days.length > 1 || (days.length == 1 && days.first != first.weekday)) {
      s += ' on ${days.map((w) => weekdayShort[w - 1]).join(', ')}';
    }
  }
  if (rule.count != null) s += ', ${rule.count} ${rule.count == 1 ? 'time' : 'times'}';
  if (rule.until != null) s += ', until ${rule.until!.dayMonth} ${rule.until!.year}';
  return s;
}
