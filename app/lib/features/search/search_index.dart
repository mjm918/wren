// Search over everything this person can read: the one interface between
// the screens (search window, Settings, Ask AI) and the index.
//
// The real index lives in Rust (`crates/wren-index`), on this computer
// only, in one locked file. The sample one (`DemoSearchIndex`) searches the
// sample data, for tests, pictures and "look around".
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What can be found.
enum FoundKind { message, doc }

/// One search, as the person set it up.
@immutable
class SearchQuery {
  const SearchQuery(this.text, {this.kinds = const {}, this.sourceIds = const [], this.personIds = const [], this.from, this.to, this.limit = 20});

  /// What the person typed: words or a whole question, in any language.
  final String text;

  /// Only these kinds. Empty: all kinds.
  final Set<FoundKind> kinds;

  /// Only these chats (`Chat.id`) or docs (`Doc.id`). Empty: everywhere.
  final List<String> sourceIds;

  /// Only things these people wrote (`PersonRef.id`, `Me.id`). Empty: anyone.
  final List<String> personIds;

  /// Only things written at this time or later.
  final DateTime? from;

  /// Only things written at this time or earlier.
  final DateTime? to;

  /// The most results to give back.
  final int limit;

  @override
  bool operator ==(Object other) =>
      other is SearchQuery &&
      other.text == text &&
      setEquals(other.kinds, kinds) &&
      listEquals(other.sourceIds, sourceIds) &&
      listEquals(other.personIds, personIds) &&
      other.from == from &&
      other.to == to &&
      other.limit == limit;

  @override
  int get hashCode => Object.hash(text, Object.hashAllUnordered(kinds), Object.hashAll(sourceIds), Object.hashAll(personIds), from, to, limit);
}

/// One run of text in a result line. Runs with [hit] are words of the
/// question: draw them marked.
@immutable
class SnippetPart {
  const SnippetPart(this.text, {this.hit = false});
  final String text;
  final bool hit;
}

/// One thing that was found: a chat message, or a part of a doc.
@immutable
class Found {
  const Found({
    required this.id,
    required this.kind,
    required this.sourceId,
    required this.sourceTitle,
    required this.anchor,
    required this.time,
    this.authorId = '',
    this.authorName = '',
    this.snippet = const [],
    this.score = 0,
    this.byMeaning = false,
  });

  /// Never changes for this piece, and is used once in the whole index.
  final String id;
  final FoundKind kind;

  /// Where it lives. A message: the id of its chat, the same as `Chat.id`.
  /// A doc part: the id of its doc, the same as `Doc.id`.
  final String sourceId;

  /// The name of the chat or the title of the doc.
  final String sourceTitle;

  /// Where to jump on a click. A message: its id, the same as `Message.id`
  /// in that chat's timeline. A doc part: the id of its first block in the
  /// editor.
  final String anchor;

  /// Who wrote it. May be empty.
  final String authorId;
  final String authorName;

  /// When it was written, in this computer's time zone.
  final DateTime time;

  /// A short cut of the text around the found words.
  final List<SnippetPart> snippet;

  /// How good the match is, 0 to 1. Only to compare hits of one search.
  final double score;

  /// True when it was found by what it means and holds none of the words.
  final bool byMeaning;

  String get line => snippet.map((p) => p.text).join();
}

/// What one search gives back.
@immutable
class SearchResults {
  const SearchResults({this.hits = const [], this.usedMeaning = false, this.waiting = 0});

  /// Best first.
  final List<Found> hits;

  /// False when the search could only look at words: smart search is off,
  /// or not ready yet.
  final bool usedMeaning;

  /// How many pieces still wait to be made findable by meaning. Those are
  /// found by their words only, for now.
  final int waiting;
}

/// One text the AI gets to read for an answer, and where it came from.
@immutable
class AiSource {
  const AiSource({required this.number, required this.title, required this.text, required this.found});

  /// 1 for the best one, 2 for the next. The AI names the sources it used
  /// by this number in square brackets, like `[2]`. The screens take the
  /// brackets out of the text and show those sources as rows under the
  /// answer.
  final int number;

  /// Like "#pricing · 4 Mar 2026" or "Handbook › Leave".
  final String title;

  /// What the AI reads. For a message: the lines around it too, each with
  /// name and time.
  final String text;

  /// The piece, to open it on a click.
  final Found found;
}

/// Where "smart search" (finding by meaning) stands. It needs a language
/// model on this computer: one download of [SmartSearch.downloadBytes].
enum SmartStep {
  /// Not asked for. Search finds by words.
  off,

  /// The model is coming in. See `bytesDone` and `bytesTotal`.
  downloading,

  /// The model is here and goes through everything in the background. See
  /// `done` and `waiting`. Search already uses what is done.
  working,

  /// Everything can be found by meaning.
  ready,

  /// It stopped. See `problem`. Turning it on again goes on where it was.
  failed,
}

@immutable
class SmartSearch {
  const SmartSearch({this.step = SmartStep.off, this.bytesDone = 0, this.bytesTotal = downloadBytes, this.done = 0, this.waiting = 0, this.problem});

  /// The size of the model's files: 479 MB.
  static const downloadBytes = 479 * 1024 * 1024;

  final SmartStep step;
  final int bytesDone;
  final int bytesTotal;

  /// Pieces that can be found by meaning, and pieces that still wait.
  final int done;
  final int waiting;

  /// What went wrong, in plain words.
  final String? problem;
}

/// What the index holds and what it is doing, for Settings.
@immutable
class IndexStatus {
  const IndexStatus({
    this.on = true,
    this.paused = false,
    this.messages = 0,
    this.docs = 0,
    this.chatsDone = 0,
    this.chats = 0,
    this.unreadable = 0,
    this.bytes = 0,
    this.smart = const SmartSearch(),
    this.problem,
  });

  /// False: the person turned search off, and nothing is kept on this
  /// computer.
  final bool on;

  /// True: the background work waits until the person lets it go on.
  /// Search still works on what is there.
  final bool paused;

  /// Messages and docs that can be found now.
  final int messages;
  final int docs;

  /// Chats whose whole history was read, and chats in all. While
  /// `chatsDone < chats` old messages are still being read in.
  final int chatsDone;
  final int chats;

  /// Messages that could not be read because this computer has no key for
  /// them (written before the person joined). They cannot be found.
  final int unreadable;

  /// The size of the index on this computer.
  final int bytes;

  final SmartSearch smart;

  /// What is wrong with the index, in plain words. Null: nothing.
  final String? problem;

  bool get readingHistory => on && chatsDone < chats;
}

/// The search index of the signed-in person.
abstract class SearchIndex {
  /// Finds messages and docs. Works offline, and never sends anything out.
  /// An empty or blank text gives no hits.
  Future<SearchResults> search(SearchQuery query);

  /// What the index holds and does. Gives the state now, then every change.
  Stream<IndexStatus> watchStatus();

  /// Off deletes the index from this computer. On builds it again from
  /// the chats and docs.
  Future<void> setOn(bool on);

  /// Stops and starts the background work (reading old messages, smart
  /// search).
  Future<void> setPaused(bool paused);

  /// Throws the index away and builds it again.
  Future<void> rebuild();

  /// On: gets the model (goes on where a download stopped), then works
  /// through everything in the background. Off: stops, and deletes the
  /// model from this computer.
  Future<void> setSmartSearch(bool on);

  /// The pieces that best answer a question, for Ask AI, best first. The
  /// question is `query.text`. The filters of [query] pick what is found.
  /// A found chat message comes with the lines around it from the same
  /// chat, whoever wrote them: an answer says little without the question
  /// before it. `query.limit` is not used.
  Future<List<AiSource>> sourcesFor(SearchQuery query);
}

/// Null: this build has no index (a test of another part). The search
/// window then finds chats and parts of Wren by name only.
final searchIndexProvider = Provider<SearchIndex?>((ref) => null);

/// The state of the index, or null when there is none.
final indexStatusProvider = StreamProvider<IndexStatus?>((ref) {
  final index = ref.watch(searchIndexProvider);
  return index == null ? Stream.value(null) : index.watchStatus();
});
