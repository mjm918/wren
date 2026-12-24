import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:math' as math;

import 'package:appflowy_editor/appflowy_editor.dart' show HeadingBlockKeys;
import 'package:flutter_riverpod/misc.dart' show Override;

import '../../data/chat_repository.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../docs/docs_models.dart';
import '../docs/docs_repository.dart';
import '../docs/docs_state.dart';
import 'search_index.dart';
import 'search_words.dart';

/// Search over the sample data, for tests, pictures and "look around".
///
/// It reads the chats and docs anew on every search and looks for the words
/// of the question, nothing more: it has no model, so it never finds by
/// meaning. Its status only says what the real index would say, so every
/// state of the screens can be seen: set it with [setStatus].
class DemoSearchIndex implements SearchIndex {
  DemoSearchIndex({required this.chats, required this.docs, DateTime Function()? clock, IndexStatus? status, this.lively = false})
      : _clock = clock ?? DateTime.now,
        _fixed = status != null,
        _status = status ?? const IndexStatus() {
    _counted = _fixed ? Future.value() : _count();
  }

  final ChatRepository chats;
  final DocsRepository docs;
  final DateTime Function() _clock;

  /// True for "look around": a download and the work after it move forward
  /// by themselves. Tests and pictures leave it off and set each state.
  final bool lively;

  /// True once someone set the status by hand: the counts stay as given.
  bool _fixed;

  /// Done when the sample data was counted for the first time.
  late Future<void> _counted;
  IndexStatus _status;
  final _changes = StreamController<IndexStatus>.broadcast();
  Timer? _play;

  IndexStatus get status => _status;

  /// Puts the index into any state, to look at the screens.
  void setStatus(IndexStatus status) {
    _fixed = true;
    _put(status);
  }

  void _put(IndexStatus status) {
    _status = status;
    if (!_changes.isClosed) _changes.add(status);
  }

  void dispose() {
    _play?.cancel();
    _changes.close();
  }

  // ---- what there is to find ---------------------------------------------

  static final _clockTime = RegExp(r'^(\d{1,2}):(\d{2})');

  /// The day a line like "Today" or "Yesterday" in a chat stands for.
  DateTime _dayOf(String label, DateTime today, DateTime before) => switch (label.trim().toLowerCase()) {
        'today' => today,
        'yesterday' => today.subtract(const Duration(days: 1)),
        _ => before,
      };

  Future<List<_Piece>> _pieces() async {
    final now = _clock();
    final today = DateTime(now.year, now.month, now.day);
    final out = <_Piece>[];

    final all = await chats.watchChats().first;
    for (final chat in all) {
      // A talk with the AI is not something the team wrote.
      if (chat.kind == ChatKind.ai) continue;
      final entries = await chats.watchTimeline(chat.id).first;
      final lines = <_Piece>[];
      var day = today;
      for (final e in entries) {
        if (e is DayEntry) day = _dayOf(e.label, today, day);
        if (e is! MessageEntry) continue;
        final m = e.message;
        final text = (m.text ?? m.voice?.transcript ?? m.doc?.title ?? '').trim();
        if (text.isEmpty) continue;
        final clock = _clockTime.firstMatch(m.timeLabel);
        final time = clock == null ? now : DateTime(day.year, day.month, day.day, int.parse(clock.group(1)!), int.parse(clock.group(2)!));
        lines.add(_Piece(
          kind: FoundKind.message,
          id: 'message:${chat.id}:${m.id}',
          sourceId: chat.id,
          sourceTitle: chat.name,
          anchor: m.id,
          authorId: m.senderId,
          authorName: m.senderName,
          time: time,
          text: text,
          title: '${chat.kind == ChatKind.channel ? '#' : ''}${chat.name} · ${dayText(time)}',
        ));
      }
      // The AI reads a message with the two lines before and after it.
      for (final (i, p) in lines.indexed) {
        final around = lines.sublist(math.max(0, i - 2), math.min(lines.length, i + 3));
        p.reading = [for (final l in around) '${l.authorName}, ${_hm(l.time)}: ${l.text}'].join('\n');
      }
      out.addAll(lines);
    }

    final names = {chats.me.id: chats.me.name, for (final p in await chats.findPeople('')) p.id: p.name};
    for (final doc in await docs.docs()) {
      final body = await docs.loadBody(doc.id);
      final parts = <_Piece>[];
      var heading = '';
      // The blocks under one heading belong together: the AI reads them all.
      var section = <_Piece>[];
      void close() {
        final reading = [for (final p in section) p.text].join('\n');
        for (final p in section) {
          p.reading = reading.length > 1500 ? '${reading.substring(0, 1500)}…' : reading;
        }
        section = [];
      }

      for (final node in textNodesOf(body.root)) {
        final text = node.delta!.toPlainText().trim();
        if (text.isEmpty) continue;
        if (node.type == HeadingBlockKeys.type) {
          close();
          heading = text;
        }
        final piece = _Piece(
          kind: FoundKind.doc,
          id: 'doc:${doc.id}:${node.id}',
          sourceId: doc.id,
          sourceTitle: doc.shownTitle,
          anchor: node.id,
          authorId: doc.updatedBy,
          authorName: names[doc.updatedBy] ?? '',
          time: doc.updatedAt,
          text: text,
          title: heading.isEmpty ? doc.shownTitle : '${doc.shownTitle} › $heading',
        );
        section.add(piece);
        parts.add(piece);
      }
      close();
      // A doc is also found by its title. A click goes to its first line.
      final title = doc.shownTitle.trim();
      if (title.isNotEmpty && parts.isNotEmpty) {
        final start = [title, for (final p in parts.take(4)) p.text].join('\n');
        out.add(_Piece(
          kind: FoundKind.doc,
          id: 'doc:${doc.id}:title',
          sourceId: doc.id,
          sourceTitle: title,
          anchor: parts.first.anchor,
          authorId: doc.updatedBy,
          authorName: names[doc.updatedBy] ?? '',
          time: doc.updatedAt,
          text: title,
          title: title,
        )..reading = start.length > 1500 ? '${start.substring(0, 1500)}…' : start);
      }
      out.addAll(parts);
    }
    return out;
  }

  static String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  /// Counts what the sample data holds, for the status.
  Future<void> _count() async {
    try {
      final pieces = await _pieces();
      if (_fixed) return;
      final all = await chats.watchChats().first;
      final n = all.where((c) => c.kind != ChatKind.ai).length;
      _put(IndexStatus(
        on: _status.on,
        paused: _status.paused,
        messages: pieces.where((p) => p.kind == FoundKind.message).length,
        docs: {for (final p in pieces) if (p.kind == FoundKind.doc) p.sourceId}.length,
        chatsDone: n,
        chats: n,
        bytes: pieces.fold(0, (sum, p) => sum + utf8.encode(p.text).length),
        smart: _status.smart,
      ));
    } on Object {
      // The sample data is gone (the app is closing). The status stays.
    }
  }

  // ---- finding ------------------------------------------------------------

  /// Words that say nothing about what is looked for.
  static const _small = {
    'a', 'an', 'and', 'are', 'about', 'at', 'be', 'by', 'can', 'did', 'do', 'does', 'for', 'from', 'has', 'have', 'how', 'i', 'in', 'is',
    'it', 'me', 'my', 'of', 'on', 'or', 'our', 'that', 'the', 'this', 'to', 'us', 'was', 'we', 'what', 'when', 'where', 'which', 'who',
    'why', 'will', 'with', 'you', 'your',
  };

  static final _word = RegExp(r'[\p{L}\p{N}]+', unicode: true);

  /// Writing with no spaces between words (Chinese, Japanese, Korean).
  static final _noSpaces = RegExp(r'[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]');

  /// The words of a question that are worth looking for, each one once.
  static List<String> wordsOf(String text) {
    final all = {for (final m in _word.allMatches(text.toLowerCase())) m.group(0)!}.toList();
    final strong = all.where((w) => !_small.contains(w)).toList();
    return strong.isEmpty ? all : strong;
  }

  /// "check" finds "checks" and "checking"; "numbers" finds "number".
  static bool _same(String asked, String written) =>
      written.startsWith(asked) || (asked.length > 4 && written.length >= 4 && asked.startsWith(written) && asked.length - written.length <= 2);

  /// Where the words of the question are in [text]: (start, end) of each
  /// hit, and how many different words were found.
  static (List<(int, int)>, int) _hits(String text, List<String> asked) {
    final spans = <(int, int)>[];
    final seen = <String>{};
    final lower = text.toLowerCase();
    for (final m in _word.allMatches(lower)) {
      final written = m.group(0)!;
      for (final a in asked) {
        if (_noSpaces.hasMatch(a)) continue;
        if (_same(a, written)) {
          seen.add(a);
          spans.add((m.start, m.end));
          break;
        }
      }
    }
    for (final a in asked) {
      if (!_noSpaces.hasMatch(a)) continue;
      for (var at = lower.indexOf(a); at >= 0; at = lower.indexOf(a, at + a.length)) {
        seen.add(a);
        spans.add((at, at + a.length));
      }
    }
    spans.sort((x, y) => x.$1.compareTo(y.$1));
    return (spans, seen.length);
  }

  /// A short cut of [text] around the first hit, with the hits marked.
  static List<SnippetPart> _snippet(String text, List<(int, int)> spans, {int max = 150}) {
    var from = 0, to = text.length;
    if (text.length > max) {
      final first = spans.isEmpty ? 0 : spans.first.$1;
      from = math.max(0, first - 40);
      // Start at a whole word.
      if (from > 0) {
        final space = text.indexOf(' ', from);
        if (space >= 0 && space < first) from = space + 1;
      }
      to = math.min(text.length, from + max);
      if (to < text.length) {
        final space = text.lastIndexOf(' ', to);
        if (space > from + max ~/ 2) to = space;
      }
    }
    final out = <SnippetPart>[];
    var at = from;
    if (from > 0) out.add(const SnippetPart('…'));
    for (final (start, end) in spans) {
      if (end <= at || start >= to) continue;
      final s = math.max(start, at), e = math.min(end, to);
      if (s > at) out.add(SnippetPart(text.substring(at, s)));
      out.add(SnippetPart(text.substring(s, e), hit: true));
      at = e;
    }
    if (at < to) out.add(SnippetPart(text.substring(at, to)));
    if (to < text.length) out.add(const SnippetPart('…'));
    return out;
  }

  /// The pieces that hold words of [text], best first: the ones with more
  /// of the words come first, and among those the newer ones.
  /// The filters of a search: kind, place, person and time.
  static bool Function(_Piece p) _within(SearchQuery query) =>
      (p) =>
          (query.kinds.isEmpty || query.kinds.contains(p.kind)) &&
          (query.sourceIds.isEmpty || query.sourceIds.contains(p.sourceId)) &&
          (query.personIds.isEmpty || query.personIds.contains(p.authorId)) &&
          (query.from == null || !p.time.isBefore(query.from!)) &&
          (query.to == null || !p.time.isAfter(query.to!));

  Future<List<Found>> _find(String text, {bool Function(_Piece p)? where, required int limit, List<_Piece>? keep}) async {
    final asked = wordsOf(text);
    if (asked.isEmpty || !_status.on) return const [];
    final hits = <(_Piece, Found)>[];
    for (final p in await _pieces()) {
      if (where != null && !where(p)) continue;
      final (spans, found) = _hits(p.text, asked);
      // At least half of the words have to be there.
      if (found == 0 || found * 2 < asked.length) continue;
      hits.add((
        p,
        Found(
          id: p.id,
          kind: p.kind,
          sourceId: p.sourceId,
          sourceTitle: p.sourceTitle,
          anchor: p.anchor,
          authorId: p.authorId,
          authorName: p.authorName,
          time: p.time,
          snippet: _snippet(p.text, spans),
          score: found / asked.length,
        ),
      ));
    }
    hits.sort((a, b) {
      final byScore = b.$2.score.compareTo(a.$2.score);
      return byScore != 0 ? byScore : b.$2.time.compareTo(a.$2.time);
    });
    final best = hits.take(limit).toList();
    keep?.addAll(best.map((h) => h.$1));
    return [for (final h in best) h.$2];
  }

  @override
  Future<SearchResults> search(SearchQuery query) async {
    final hits = await _find(query.text, limit: query.limit, where: _within(query));
    // What the real index would say in this state. See the note on the class.
    final smart = _status.smart;
    final byMeaning = smart.step == SmartStep.ready || smart.step == SmartStep.working;
    return SearchResults(hits: hits, usedMeaning: byMeaning, waiting: byMeaning ? smart.waiting : 0);
  }

  @override
  Future<List<AiSource>> sourcesFor(SearchQuery query) async {
    final pieces = <_Piece>[];
    final hits = await _find(query.text, limit: 6, keep: pieces, where: _within(query));
    return [
      for (final (i, hit) in hits.indexed) AiSource(number: i + 1, title: pieces[i].title, text: pieces[i].reading, found: hit),
    ];
  }

  // ---- the status ---------------------------------------------------------

  @override
  Stream<IndexStatus> watchStatus() async* {
    await _counted;
    yield _status;
    yield* _changes.stream;
  }

  IndexStatus _with({bool? on, bool? paused, SmartSearch? smart}) => IndexStatus(
        on: on ?? _status.on,
        paused: paused ?? _status.paused,
        messages: _status.messages,
        docs: _status.docs,
        chatsDone: _status.chatsDone,
        chats: _status.chats,
        unreadable: _status.unreadable,
        bytes: _status.bytes,
        smart: smart ?? _status.smart,
        problem: _status.problem,
      );

  @override
  Future<void> setOn(bool on) async {
    _play?.cancel();
    if (!on) {
      // Off: nothing is kept, and the model goes too.
      _put(const IndexStatus(on: false));
      return;
    }
    _put(const IndexStatus());
    _fixed = false;
    await (_counted = _count());
  }

  @override
  Future<void> setPaused(bool paused) async {
    _put(_with(paused: paused));
    if (!paused) _move();
  }

  @override
  Future<void> rebuild() async {
    if (!_status.on) return;
    // Counts that were set by hand stay: there is nothing behind them to read again.
    if (_fixed) return _put(_status);
    await (_counted = _count());
  }

  @override
  Future<void> setSmartSearch(bool on) async {
    _play?.cancel();
    if (!on) {
      _put(_with(smart: const SmartSearch()));
      return;
    }
    // A download that stopped goes on where it was.
    final had = _status.smart;
    final whole = had.bytesDone >= had.bytesTotal;
    _put(_with(
      smart: whole && had.step != SmartStep.off
          ? SmartSearch(step: SmartStep.working, bytesDone: had.bytesTotal, done: had.done, waiting: had.waiting)
          : SmartSearch(step: SmartStep.downloading, bytesDone: had.step == SmartStep.off ? 0 : had.bytesDone),
    ));
    _move();
  }

  /// "Look around" only: the download and the work go forward by themselves.
  void _move() {
    _play?.cancel();
    if (!lively) return;
    _play = Timer.periodic(const Duration(milliseconds: 400), (timer) {
      final s = _status.smart;
      if (!_status.on || _status.paused || (s.step != SmartStep.downloading && s.step != SmartStep.working)) {
        timer.cancel();
        return;
      }
      final all = _status.messages + _status.docs;
      if (s.step == SmartStep.downloading) {
        final got = math.min(s.bytesTotal, s.bytesDone + 24 * 1024 * 1024);
        _put(_with(smart: got < s.bytesTotal ? SmartSearch(step: SmartStep.downloading, bytesDone: got) : SmartSearch(step: SmartStep.working, bytesDone: got, waiting: all)));
      } else {
        final int done = math.min(all, s.done + math.max(1, all ~/ 8));
        _put(_with(smart: SmartSearch(step: done < all ? SmartStep.working : SmartStep.ready, bytesDone: s.bytesTotal, done: done, waiting: all - done)));
      }
    });
  }
}

/// One thing the sample index can find.
class _Piece {
  _Piece({
    required this.kind,
    required this.id,
    required this.sourceId,
    required this.sourceTitle,
    required this.anchor,
    required this.authorId,
    required this.authorName,
    required this.time,
    required this.text,
    required this.title,
  });

  final FoundKind kind;
  final String id, sourceId, sourceTitle, anchor, authorId, authorName, text;
  final DateTime time;

  /// Its name as an AI source.
  final String title;

  /// What the AI gets to read for it: the piece and what is around it.
  String reading = '';
}

/// Sample data with search: what `--dart-define=WREN_DEMO=true` adds.
List<Override> demoSearch({bool lively = true}) => [
      searchIndexProvider.overrideWith((ref) {
        final index = DemoSearchIndex(
          chats: ref.watch(chatRepositoryProvider),
          docs: ref.watch(docsRepositoryProvider),
          clock: ref.watch(clockProvider),
          lively: lively,
        );
        ref.onDispose(index.dispose);
        return index;
      }),
    ];
