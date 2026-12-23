import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../data/record_store.dart';
import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../contacts/people.dart';
import 'docs_models.dart';
import 'docs_repository.dart';
import 'docs_seed.dart';

// ---------------------------------------------------------------------------
// Data
// ---------------------------------------------------------------------------

/// Where docs are kept. Default: an in-memory store with the sample docs.
/// The real app overrides this with the encrypted store.
final docsStoreProvider = Provider<RecordStore>((ref) {
  final clock = ref.watch(clockProvider);
  final store = MemoryRecordStore(me: 'aina', clock: () => clock().millisecondsSinceEpoch);
  seedDocsDemo(store, clock());
  ref.onDispose(store.dispose);
  return store;
});

final docsRepositoryProvider = Provider<DocsRepository>(
  (ref) => DocsRepository(ref.watch(docsStoreProvider), clock: ref.watch(clockProvider)),
);

final docsProvider = StreamProvider<List<Doc>>((ref) => ref.watch(docsRepositoryProvider).watchDocs());
final docFoldersProvider = StreamProvider<List<DocFolder>>((ref) => ref.watch(docsRepositoryProvider).watchFolders());
final docCommentsProvider = StreamProvider.family<List<DocComment>, String>(
  (ref, docId) => ref.watch(docsRepositoryProvider).watchComments(docId),
);

/// People by id, to show names and avatar colours on docs and comments.
final docPeopleProvider = Provider<Map<String, Person>>(
  (ref) => {for (final p in ref.watch(teamPeopleProvider).value ?? const <Person>[]) p.id: p},
);

// ---------------------------------------------------------------------------
// What is on screen
// ---------------------------------------------------------------------------

/// The open doc. Null opens the first doc in the list.
final selectedDocProvider = value<String?>(null);
final docSearchProvider = value<String>('');

/// A block to show in its doc: the doc scrolls to it and marks it for a
/// moment. Set by a click on something that was found. The editor that shows
/// it sets this back to null.
///
/// An empty [blockId] means the doc itself, with no part: it shows its top.
@immutable
class DocJump {
  const DocJump(this.docId, this.blockId);
  final String docId, blockId;
}

final docJumpProvider = value<DocJump?>(null);

/// Is the comments panel open? Null means: open when the window has room.
final docCommentsOpenProvider = value<bool?>(null);

/// The doc and the comment threads whose words the cursor is on right now.
/// The comments panel shows those threads with an accent bar.
final docActiveThreadsProvider = value<(String, Set<String>)>(('', <String>{}));

/// Words picked in the doc that the next new comment is about.
final docQuoteProvider = value<DocQuote?>(null);

@immutable
class DocQuote {
  const DocQuote({required this.docId, required this.text, this.where = '', this.path = const [], this.start = 0, this.end = 0});
  final String docId;
  final String text;
  final String where;

  /// The block and the place in it, so the words can be marked in the doc.
  final List<int> path;
  final int start, end;
}

// ---------------------------------------------------------------------------
// Parts that live in other areas of the app. Each one is a provider that is
// null (or empty) until that area is connected. The screen then shows the
// control switched off with a short line that says why. Nothing is faked.
// ---------------------------------------------------------------------------

/// People who have a doc open right now, with their cursors.
/// Default: no one. The live layer overrides this.
final docPresenceProvider = StreamProvider.family<List<DocPresence>, String>((ref, docId) => Stream.value(const []));

/// AI for docs: rewrite picked words, sum up comments.
abstract class DocAi {
  static const shorter = 'Make this shorter';
  static const fix = 'Fix the writing';
  static const translate = 'Translate this';

  /// Short name of the model, like "Llama 3.2, on this Mac".
  String get modelLabel;

  /// Returns [text] changed the way [ask] says.
  Future<String> rewrite(String text, String ask);

  /// A few plain lines that sum up the open comments.
  Future<String> sumUp(Doc doc, List<DocComment> comments);
}

/// Default: null, AI is not set up.
final docAiProvider = Provider<DocAi?>((ref) => null);

@immutable
class DocVoiceState {
  const DocVoiceState({this.docId, this.playing = false, this.position = Duration.zero, this.length = Duration.zero});

  /// The doc being read, or null when nothing was started.
  final String? docId;
  final bool playing;
  final Duration position, length;
}

/// Reads text out loud.
abstract class DocVoice {
  /// Like "Voice by ElevenLabs".
  String get label;
  ValueListenable<DocVoiceState> get state;

  /// Starts or pauses reading the whole doc.
  Future<void> toggle(String docId, String text);

  /// Reads a few picked words.
  Future<void> speak(String text);
}

/// Default: null, no voice is set up.
final docVoiceProvider = Provider<DocVoice?>((ref) => null);

/// Opens "share this doc with people". Default: null, not connected.
final shareDocHookProvider = Provider<Future<void> Function(Doc doc)?>((ref) => null);

/// Saves text to a file the person picks. Returns the path, or null if they
/// closed the dialog. Tests swap this for a fake.
typedef DocFileSaver = Future<String?> Function(String suggestedName, String text);

final docFileSaverProvider = Provider<DocFileSaver>((ref) => saveTextWithDialog);

Future<String?> saveTextWithDialog(String suggestedName, String text) async {
  final place = await getSaveLocation(
    suggestedName: suggestedName,
    acceptedTypeGroups: const [
      XTypeGroup(label: 'Markdown', extensions: ['md']),
    ],
  );
  if (place == null) return null;
  await File(place.path).writeAsString(text);
  return place.path;
}

/// A safe file name for a doc, like "Pricing page.md".
String markdownFileName(String title) {
  final clean = title.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  return '${clean.isEmpty ? 'Untitled' : clean}.md';
}

// ---------------------------------------------------------------------------
// Time words
// ---------------------------------------------------------------------------

int _daysBetween(DateTime at, DateTime now) => DateTime(now.year, now.month, now.day).difference(DateTime(at.year, at.month, at.day)).inDays;

/// Short time for a list row: "10:38" today, "Tue" this week, "3 Dec" before.
String docTimeLabel(DateTime at, DateTime now) {
  final days = _daysBetween(at, now);
  if (days <= 0) return DateFormat('HH:mm').format(at);
  if (days < 6) return DateFormat('EEE').format(at);
  return DateFormat(at.year == now.year ? 'd MMM' : 'd MMM y').format(at);
}

/// "just now", "4 min ago", "2 hours ago", "yesterday", "on 3 Dec".
String agoLabel(DateTime at, DateTime now) {
  final gap = now.difference(at);
  if (gap.inMinutes < 1) return 'just now';
  if (gap.inMinutes < 60) return '${gap.inMinutes} min ago';
  final days = _daysBetween(at, now);
  if (days <= 0) return gap.inHours == 1 ? '1 hour ago' : '${gap.inHours} hours ago';
  if (days == 1) return 'yesterday';
  if (days < 6) return 'on ${DateFormat('EEEE').format(at)}';
  return 'on ${DateFormat('d MMM').format(at)}';
}

/// "0:18"
String clockLabel(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
