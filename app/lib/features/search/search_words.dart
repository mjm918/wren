// The words and numbers the search screens show, and the small text work
// around an AI answer that names its sources.
import 'package:intl/intl.dart';

import 'search_index.dart';

final _count = NumberFormat.decimalPattern('en_US');

/// "12,400"
String countText(int n) => _count.format(n);

/// "1 message", "12,400 messages"
String manyText(int n, String one, [String? many]) => '${countText(n)} ${n == 1 ? one : (many ?? '${one}s')}';

/// "12,400 messages and 85 docs"
String holdsText(IndexStatus s) => '${manyText(s.messages, 'message')} and ${manyText(s.docs, 'doc')}';

const _mb = 1024 * 1024;

/// The size of something on this computer: "148 MB", "1.2 GB".
String sizeText(int bytes) {
  if (bytes < _mb) return bytes <= 0 ? '0 MB' : 'less than 1 MB';
  final mb = bytes / _mb;
  if (mb < 1000) return '${mb.round()} MB';
  final gb = mb / 1024;
  return '${gb >= 10 ? gb.round() : gb.toStringAsFixed(1)} GB';
}

/// How far a download is: "212 of 479 MB".
String downloadText(int done, int total) => '${(done / _mb).round()} of ${(total / _mb).round()} MB';

/// When something was written, for a result row: "10:24" today, "Yesterday",
/// "Tue" this week, "3 Dec" this year, "3 Dec 2025" before.
String whenText(DateTime at, DateTime now) {
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(at.year, at.month, at.day)).inDays;
  if (days <= 0) return DateFormat('HH:mm').format(at);
  if (days == 1) return 'Yesterday';
  if (days < 6) return DateFormat('EEE').format(at);
  return DateFormat(at.year == now.year ? 'd MMM' : 'd MMM y').format(at);
}

/// "4 Mar 2026"
String dayText(DateTime at) => DateFormat('d MMM y').format(at);

// ---------------------------------------------------------------------------
// An AI answer that names its sources by number, like `[2]`, `[1, 3]` or
// `[1-3]`. Some models write the brackets the Chinese way: `【2】`.
// ---------------------------------------------------------------------------

final _marks = RegExp(r'[ \t]*[\[【](\d{1,2}(?:\s*[,;，、\-–]\s*\d{1,2})*)[\]】]');

/// A mark the AI has only half written yet, at the very end of the text.
final _halfMark = RegExp(r'[ \t]*[\[【][\d,;，、\-–\s]*$');

/// One number, or a run of numbers like `1-3`.
final _numbers = RegExp(r'(\d+)(?:\s*[\-–]\s*(\d+))?');

/// The answer as the person reads it: without the source marks.
String withoutMarks(String answer) => answer.replaceAll(_marks, '').replaceFirst(_halfMark, '');

/// The sources the answer names, in the order it names them, each one once.
/// A number that is not in [given] is left out.
List<AiSource> sourcesUsed(String answer, List<AiSource> given) {
  final byNumber = {for (final s in given) s.number: s};
  final out = <AiSource>[];
  for (final m in _marks.allMatches(answer)) {
    for (final n in _numbers.allMatches(m.group(1)!)) {
      final first = int.parse(n.group(1)!);
      final last = n.group(2) == null ? first : int.parse(n.group(2)!);
      for (var i = first; i <= last; i++) {
        final s = byNumber[i];
        if (s != null && !out.contains(s)) out.add(s);
      }
    }
  }
  return out;
}
