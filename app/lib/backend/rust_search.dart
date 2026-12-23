// The real search index: the one in the Rust core (`crates/wren-index`,
// run by `crates/wren-core`), on this computer only, in one locked file.
//
// The core reads the chats by itself. Docs are fed from here, because the
// app is what knows which docs this person can open.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;

import '../data/record_store.dart';
import '../features/docs/docs_models.dart' show Doc;
import '../features/docs/docs_repository.dart' show DocKinds;
import '../features/search/search_index.dart';
import '../src/rust/api/core.dart' show Failure;
import '../src/rust/api/index.dart' as rust;
import 'core_streams.dart';

/// The name of a chat as the screens show it: without a "#" in front.
String chatTitle(String name) {
  final t = name.trim();
  return t.startsWith('#') ? t.substring(1).trimLeft() : t;
}

/// One hit of the core as the screens know it. [shownId] turns the event
/// id of a message into the id it has in its chat's timeline.
Found foundFromRust(rust.IndexHit h, {String Function(String eventId)? shownId}) => Found(
  id: h.id,
  kind: h.isDoc ? FoundKind.doc : FoundKind.message,
  sourceId: h.sourceId,
  sourceTitle: h.isDoc ? h.sourceTitle.trim() : chatTitle(h.sourceTitle),
  anchor: h.isDoc || shownId == null ? h.anchor : shownId(h.anchor),
  time: DateTime.fromMillisecondsSinceEpoch(h.timeMs),
  authorId: h.authorId,
  authorName: h.authorName,
  snippet: [for (final p in h.snippet) SnippetPart(p.text, hit: p.hit)],
  score: h.score,
  byMeaning: h.byMeaning,
);

IndexStatus statusFromRust(rust.IndexState s) => IndexStatus(
  on: s.on_,
  paused: s.paused,
  messages: s.messages,
  docs: s.docs,
  chatsDone: s.chatsDone,
  chats: s.chats,
  unreadable: s.unreadable,
  bytes: s.bytes,
  smart: SmartSearch(
    step: switch (s.smart) {
      rust.IndexSmartStep.off => SmartStep.off,
      rust.IndexSmartStep.downloading => SmartStep.downloading,
      rust.IndexSmartStep.working => SmartStep.working,
      rust.IndexSmartStep.ready => SmartStep.ready,
      rust.IndexSmartStep.failed => SmartStep.failed,
    },
    bytesDone: s.smartBytesDone,
    bytesTotal: s.smartBytesTotal > 0 ? s.smartBytesTotal : SmartSearch.downloadBytes,
    done: s.smartDone,
    waiting: s.smartWaiting,
    problem: s.smartProblem,
  ),
  problem: s.problem,
);

/// A search of the screens as the core wants it.
rust.IndexQuery queryForRust(SearchQuery q) => rust.IndexQuery(
  text: q.text,
  // None named means all kinds: both false says that.
  messages: q.kinds.length == 1 && q.kinds.contains(FoundKind.message),
  docs: q.kinds.length == 1 && q.kinds.contains(FoundKind.doc),
  sourceIds: q.sourceIds,
  authorIds: q.personIds,
  fromMs: q.from?.millisecondsSinceEpoch,
  toMs: q.to?.millisecondsSinceEpoch,
  limit: q.limit < 0 ? 0 : q.limit,
);

/// One doc, ready for the index.
typedef DocToFeed = ({String id, String title, String authorId, String authorName, int timeMs, String stamp, String bodyJson});

/// A doc and a short text that changes whenever what search knows of the
/// doc changes: its name or its text.
typedef DocStamp = ({String id, String stamp});

/// What search knows of a doc right now, as one short text. A doc is fed
/// again only when this changes. Never throws, whatever the record holds:
/// one odd doc must not stop the others.
String docStamp(Record doc, Record? body) {
  final title = doc.data['title'];
  return '${title is String ? title.trim() : ''}\n${body?.updatedAt ?? 0}\n${body?.updatedBy ?? ''}';
}

/// Keeps the docs in the search index: every doc this person can open goes
/// in a few seconds after it changed, and leaves when it was deleted or is
/// no longer shared with them.
///
/// It only says what changed. The index works out which parts of a doc are
/// new, so a small edit in a long doc is little work.
///
/// One doc that cannot be fed never holds up the others, and never keeps a
/// deleted doc in the index. When something did not work, the docs are
/// looked at again later: first after [retryWait], then after twice that,
/// and so on up to [maxRetryWait].
class DocsFeeder {
  DocsFeeder({
    required this.store,
    required this.toFeed,
    required this.feed,
    required this.keep,
    this.nameOf,
    this.wait = const Duration(seconds: 3),
    this.retryWait = const Duration(seconds: 15),
    this.maxRetryWait = const Duration(minutes: 5),
  }) : _retryIn = retryWait;

  /// One version of a doc is tried this often. After that it is left
  /// alone until the doc changes.
  static const maxTries = 3;

  /// Where the docs are: every doc and doc text I can read.
  final RecordStore store;

  /// Asks the index which of these docs it does not have in this version.
  final Future<List<String>> Function(List<DocStamp> docs) toFeed;

  /// Puts one doc into the index, in place of what was there.
  final Future<void> Function(DocToFeed doc) feed;

  /// Tells the index which docs there are. All others leave it.
  final Future<void> Function(List<String> ids) keep;

  /// The name of a person, for "who changed it last".
  final String Function(String userId)? nameOf;

  /// How long after a change the docs are looked at. More changes in that
  /// time start the wait again, so typing does not feed on every letter.
  final Duration wait;

  /// How long after a look that did not work the next one comes, at first
  /// and at most.
  final Duration retryWait, maxRetryWait;

  final _subs = <StreamSubscription<List<Record>>>[];
  Timer? _timer, _retry;
  Duration _retryIn;
  bool _running = false, _again = false, _closed = false;

  /// Docs that could not be fed: which version, and how often it was tried.
  final _failed = <String, ({String stamp, int tries})>{};

  /// Starts to follow the docs. Looks at all of them once, soon.
  void start() {
    if (_closed || _subs.isNotEmpty) return;
    for (final kind in const [DocKinds.doc, DocKinds.body]) {
      _subs.add(store.watch(kind).listen((_) => soon(), onError: (Object _) {}));
    }
    soon();
  }

  /// Looks at all docs again in a moment.
  void soon() {
    if (_closed) return;
    _timer?.cancel();
    _timer = Timer(wait, () => unawaited(now()));
  }

  /// Looks at all docs now and feeds what changed. Never throws. When
  /// something did not work, it looks again later by itself.
  Future<void> now() async {
    if (_closed) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    _retry?.cancel();
    _retry = null;
    var ok = false;
    try {
      ok = await _sync();
    } on Object catch (e) {
      debugPrint('search: the docs were not fed: $e');
    } finally {
      _running = false;
    }
    if (_closed) return;
    if (_again) {
      _again = false;
      soon();
    }
    if (ok) {
      _retryIn = retryWait;
    } else {
      // Later, and later still every time: never in a tight circle.
      _retry = Timer(_retryIn, () => unawaited(now()));
      final next = _retryIn * 2;
      _retryIn = next > maxRetryWait ? maxRetryWait : next;
    }
  }

  /// One look at all docs. True when all of it worked.
  Future<bool> _sync() async {
    // `list` waits until every room has been read once, so a doc that is
    // only slow to load is not taken for a deleted one.
    final docs = await store.list(DocKinds.doc);
    final bodies = {for (final r in await store.list(DocKinds.body)) r.id: r};
    if (_closed) return true;
    final stamps = {for (final d in docs) d.id: docStamp(d, bodies[d.id])};
    // A doc that changed, or is gone, starts fresh.
    _failed.removeWhere((id, failed) => stamps[id] != failed.stamp);
    var ok = true;

    var need = const <String>{};
    try {
      need = (await toFeed([for (final d in docs) (id: d.id, stamp: stamps[d.id]!)])).toSet();
    } on Object catch (e) {
      ok = false;
      debugPrint('search: could not ask which docs to feed: $e');
    }

    for (final record in docs) {
      if (_closed) return true;
      if (!need.contains(record.id)) continue;
      final stamp = stamps[record.id]!;
      final tried = _failed[record.id]?.tries ?? 0;
      // This version of the doc cannot be fed. It is tried again when
      // the doc changes.
      if (tried >= maxTries) continue;
      // Each doc on its own: one that fails does not stop the others.
      try {
        final body = bodies[record.id];
        final doc = Doc.fromJson(record.data);
        final by = doc.updatedBy;
        await feed((
          id: record.id,
          title: doc.shownTitle,
          authorId: by,
          authorName: by.isEmpty ? '' : (nameOf?.call(by) ?? ''),
          timeMs: doc.updatedAt.millisecondsSinceEpoch,
          stamp: stamp,
          bodyJson: body == null ? '' : jsonEncode(body.data),
        ));
        _failed.remove(record.id);
      } on Object catch (e) {
        _failed[record.id] = (stamp: stamp, tries: tried + 1);
        if (tried + 1 < maxTries) ok = false;
        debugPrint('search: a doc was not fed (try ${tried + 1} of $maxTries): $e');
      }
    }

    if (_closed) return true;
    // Always, also when something above failed: a doc that was deleted,
    // or is no longer shared with me, must leave the index. The list is
    // the docs that are really there, fed or not.
    try {
      await keep([for (final d in docs) d.id]);
    } on Object catch (e) {
      ok = false;
      debugPrint('search: could not tell the index which docs are left: $e');
    }
    return ok;
  }

  void dispose() {
    _closed = true;
    _timer?.cancel();
    _retry?.cancel();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
  }
}

/// The search index of the signed-in person, kept by the Rust core.
class RustSearchIndex implements SearchIndex {
  /// [modelDir] is where the language model of smart search is kept
  /// (`<app folder>/models/minilm`). [shownId] gives the id a message has
  /// in its chat's timeline, from its event id. [docs] is where the docs
  /// are, to keep them in the index; [nameOf] names the people in them.
  RustSearchIndex({required this.modelDir, String Function(String eventId)? shownId, RecordStore? docs, String Function(String userId)? nameOf, Duration feedWait = const Duration(seconds: 3)}) : _shownId = shownId {
    if (docs == null) return;
    _feeder = DocsFeeder(
      store: docs,
      nameOf: nameOf,
      wait: feedWait,
      toFeed: (list) async {
        await start();
        return rust.indexDocsToFeed(docs: [for (final d in list) rust.IndexDocStamp(id: d.id, stamp: d.stamp)]);
      },
      feed: (d) => rust.indexFeedDoc(doc: rust.IndexDoc(id: d.id, title: d.title, authorId: d.authorId, authorName: d.authorName, timeMs: d.timeMs, stamp: d.stamp, bodyJson: d.bodyJson)),
      keep: (ids) => rust.indexKeepDocs(docIds: ids),
    );
  }

  final String modelDir;
  final String Function(String eventId)? _shownId;
  DocsFeeder? _feeder;
  Future<void>? _started;
  bool _closed = false;

  /// Opens the index and starts the background work. Safe to call often:
  /// it runs once. After a failure the next call tries again.
  Future<void> start() => _started ??= _start();

  Future<void> _start() async {
    try {
      await rust.indexStart(modelDir: modelDir);
    } on Object {
      _started = null;
      rethrow;
    }
    if (!_closed) _feeder?.start();
  }

  Found _found(rust.IndexHit h) => foundFromRust(h, shownId: _shownId);

  @override
  Future<SearchResults> search(SearchQuery query) async {
    if (query.text.trim().isEmpty) return const SearchResults();
    await start();
    final r = await rust.indexSearch(query: queryForRust(query));
    return SearchResults(hits: [for (final h in r.hits) _found(h)], usedMeaning: r.usedMeaning, waiting: r.waiting);
  }

  @override
  Stream<IndexStatus> watchStatus() async* {
    try {
      await start();
    } on Object catch (e) {
      yield IndexStatus(problem: e is Failure && e.kind == 'Search' ? e.message : 'Search could not start. Close Wren and open it again.');
      return;
    }
    yield* rust.indexWatchState().quick.map(statusFromRust);
  }

  @override
  Future<void> setOn(bool on) async {
    await start();
    await rust.indexSetOn(on_: on);
    // The chats come back by themselves. The docs are fed from here.
    if (on) _feeder?.soon();
  }

  @override
  Future<void> setPaused(bool paused) async {
    await start();
    await rust.indexSetPaused(paused: paused);
  }

  @override
  Future<void> rebuild() async {
    await start();
    await rust.indexRebuild();
    _feeder?.soon();
  }

  @override
  Future<void> setSmartSearch(bool on) async {
    await start();
    await rust.indexSetSmart(on_: on);
  }

  @override
  Future<List<AiSource>> sourcesFor(String question, {List<String> sourceIds = const []}) async {
    if (question.trim().isEmpty) return const [];
    await start();
    final found = await rust.indexSources(question: question, sourceIds: sourceIds, utcOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes);
    return [for (final s in found) AiSource(number: s.number, title: s.title, text: s.text, found: _found(s.hit))];
  }

  /// Stops feeding docs. The index itself stays open in the core until
  /// sign-out or until the app closes.
  void dispose() {
    _closed = true;
    _feeder?.dispose();
  }
}
