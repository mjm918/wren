import 'package:intl/intl.dart';

final _day = DateFormat('EEEE, d MMMM y', 'en_US');
final _clock = DateFormat('HH:mm', 'en_US');

/// The message people get when they are invited to a meeting: what it is,
/// when, in which time zone, and how to get in.
///
/// [start] is the clock time where the person who invites is. Its day, hour
/// and minute are written as they are, and [offset] says how far that clock
/// is from GMT. [offset] and [zoneName] come from [start] when left out.
///
/// [link] is the whole guest link, with its secret. Without one the part
/// about the browser is left out. A meeting that is [live] says so instead
/// of naming a day and a time.
///
/// The button names in the text are the real ones: "Ask to join" on the
/// guest page (server/guests/web/src/App.tsx) and "Join with a code" on the
/// Meetings page.
String invitationText({
  required String from,
  required String title,
  required String code,
  required DateTime start,
  Duration length = const Duration(minutes: 30),
  String? link,
  bool live = false,
  Duration? offset,
  String? zoneName,
}) {
  final who = from.trim();
  final name = title.trim().isEmpty ? 'Meeting' : title.trim();
  final browser = link != null && link.isNotEmpty;
  return [
    who.isEmpty ? 'You are invited to a meeting.' : '$who invites you to a meeting.',
    '',
    name,
    if (live) 'The meeting is on now.' else ..._when(start, length, zoneWords(offset ?? start.timeZoneOffset, zoneName ?? start.timeZoneName)),
    '',
    if (browser) ...[
      'Join in a browser, no app needed:',
      link,
      '${live ? 'Open the link' : 'Open the link at the time of the meeting'}, type your name and press "Ask to join". Someone in the meeting lets you in.',
      '',
      'Have the Wren app? Open Meetings, then paste the link or type this code under "Join with a code":',
    ] else
      'Join in the Wren app: open Meetings, then type this code under "Join with a code":',
    code,
  ].join('\n');
}

/// The day and the time, in one line each. A meeting that ends on another
/// day names both days.
List<String> _when(DateTime start, Duration length, String zone) {
  // Only the numbers on the clock count here, so the end is worked out
  // without the computer's own time zone getting in the way.
  final from = DateTime.utc(start.year, start.month, start.day, start.hour, start.minute);
  final to = from.add(length);
  if (length <= Duration.zero) return [_day.format(from), '${_clock.format(from)}, $zone'];
  if (from.year == to.year && from.month == to.month && from.day == to.day) {
    return [_day.format(from), '${_clock.format(from)} to ${_clock.format(to)}, $zone'];
  }
  return ['${_day.format(from)}, ${_clock.format(from)}', 'to ${_day.format(to)}, ${_clock.format(to)}, $zone'];
}

final _letters = RegExp('[A-Za-z]');
final _gmtAgain = RegExp(r'^(GMT|UTC|Z)\s*([+-][\d:.]+)?$', caseSensitive: false);

/// How far a clock is from GMT: "GMT+8", "GMT-3", "GMT+5:30", or "GMT".
///
/// The zone's own [name] follows in brackets when it is a real name, like
/// "CET". Many computers only give "+08" here: then nothing is added.
String zoneWords(Duration offset, [String name = '']) {
  final minutes = offset.inMinutes;
  final h = minutes.abs() ~/ 60, m = minutes.abs() % 60;
  final gmt = minutes == 0 ? 'GMT' : 'GMT${minutes < 0 ? '-' : '+'}$h${m == 0 ? '' : ':${m.toString().padLeft(2, '0')}'}';
  final n = name.trim();
  return _letters.hasMatch(n) && !_gmtAgain.hasMatch(n) ? '$gmt ($n)' : gmt;
}
