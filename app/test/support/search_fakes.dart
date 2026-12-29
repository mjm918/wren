// Sample chats with more in them to find, and a sample index that writes
// down what it is asked to do. For the search tests and pictures.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:wren/data/chat_repository.dart';
import 'package:wren/data/models.dart';
import 'package:wren/features/docs/docs_state.dart';
import 'package:wren/features/search/demo_search_index.dart';
import 'package:wren/features/search/search_index.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

/// "Today" in the search tests and pictures.
final searchNow = DateTime(2026, 12, 7, 10, 42);

Message _m(String id, String who, String name, String time, String text, {bool mine = false}) =>
    Message(id: id, senderId: who, senderName: name, timeLabel: time, text: text, mine: mine);

/// The sample chats, plus messages in "design", in the chat with Mei, and a
/// long "weekly-sync" whose first message is far up.
class SearchChats extends DemoChatRepository {
  /// Every "chat message" that was asked for with [loadUntil].
  final loaded = <String>[];

  /// Messages that are gone: [loadUntil] does not find them.
  final gone = <String>{};

  /// Every chat whose long list was let go with [shortAgain].
  final shortened = <String>[];

  /// Every chat whose messages were asked for, in order.
  final watched = <String>[];

  static final _design = <TimelineEntry>[
    const DayEntry('Yesterday'),
    MessageEntry(_m('d1', 'ravi', 'Ravi Patel', '16:05', 'New icons are in the folder. The pricing table needs a wider column.')),
    MessageEntry(_m('d2', 'mei', 'Mei Tanaka', '16:20', 'I will check the icons at small sizes tomorrow.')),
    const DayEntry('Today'),
    MessageEntry(_m('d3', 'sofia', 'Sofia Marin', '09:58', 'Brand words are done. No hype on the pricing page.')),
  ];

  static final _mei = <TimelineEntry>[
    const DayEntry('Yesterday'),
    MessageEntry(_m('p1', 'mei', 'Mei Tanaka', '17:40', 'Can you look at the pricing doc before 11?')),
    MessageEntry(_m('p2', 'aina', 'Aina Rahman', '17:45', 'Yes. I will check the yearly price first.', mine: true)),
  ];

  static final _weekly = <TimelineEntry>[
    const DayEntry('Yesterday'),
    MessageEntry(_m('w0', 'tomas', 'Tomas Berg', '09:00', 'The budget for the launch party is 400.')),
    for (var i = 1; i <= 70; i++)
      MessageEntry(_m('w$i', i.isEven ? 'sofia' : 'daniel', i.isEven ? 'Sofia Marin' : 'Daniel Okafor', '09:${(i % 60).toString().padLeft(2, '0')}', 'Note $i from the weekly sync.')),
  ];

  @override
  Stream<List<TimelineEntry>> watchTimeline(String chatId) {
    watched.add(chatId);
    return switch (chatId) {
      'design' => Stream.value(_design),
      'mei' => Stream.value(_mei),
      'weekly' => Stream.value(_weekly),
      _ => super.watchTimeline(chatId),
    };
  }

  @override
  Future<bool> loadUntil(String chatId, String messageId) async {
    loaded.add('$chatId $messageId');
    return !gone.contains(messageId);
  }

  @override
  Future<bool> shortAgain(String chatId) async {
    shortened.add(chatId);
    return true;
  }
}

/// A message I sent to "design" just before I left that chat. The server
/// has it as [sentId], and search finds it by that. The chat still shows it
/// under the id it had while it was sent, and only looking at the chat
/// again tells that the two are the same: how the real chats do it.
class JustSentChats extends SearchChats {
  static const sentId = r'$sent';
  static const _shownAs = 'sending-0';
  var _seen = false;

  @override
  Stream<List<TimelineEntry>> watchTimeline(String chatId) => chatId != 'design'
      ? super.watchTimeline(chatId)
      : super.watchTimeline(chatId).map((entries) {
          _seen = true;
          return [...entries, MessageEntry(_m(_shownAs, 'aina', 'Aina Rahman', '10:41', 'The lamp order is placed.', mine: true))];
        });

  @override
  String shownId(String messageId) => _seen && messageId == sentId ? _shownAs : messageId;
}

/// The sample index. It counts what Settings asks it to do.
class WatchedIndex extends DemoSearchIndex {
  WatchedIndex({required super.chats, required super.docs, super.clock, super.status});

  /// "off", "on", "pause", "go on", "rebuild", "smart on", "smart off".
  final asked = <String>[];

  /// Every search that reached the index.
  final searches = <SearchQuery>[];

  /// Every question the AI got its texts for, with the boxes that were set.
  final asks = <SearchQuery>[];

  /// When set, a search waits this long before it answers.
  Duration? slow;

  /// When true, a search fails.
  bool broken = false;

  @override
  Future<SearchResults> search(SearchQuery query) async {
    searches.add(query);
    final wait = slow;
    if (wait != null) await Future<void>.delayed(wait);
    if (broken) throw StateError('the index is broken');
    return super.search(query);
  }

  @override
  Future<List<AiSource>> sourcesFor(SearchQuery query) {
    asks.add(query);
    return super.sourcesFor(query);
  }

  @override
  Future<void> setOn(bool on) {
    asked.add(on ? 'on' : 'off');
    return super.setOn(on);
  }

  @override
  Future<void> setPaused(bool paused) {
    asked.add(paused ? 'pause' : 'go on');
    return super.setPaused(paused);
  }

  @override
  Future<void> rebuild() {
    asked.add('rebuild');
    return super.rebuild();
  }

  @override
  Future<void> setSmartSearch(bool on) {
    asked.add(on ? 'smart on' : 'smart off');
    return super.setSmartSearch(on);
  }
}

/// A full index, as on a real team: everything read, smart search off.
const fullIndex = IndexStatus(messages: 12400, docs: 85, chatsDone: 20, chats: 20, bytes: 148 * 1024 * 1024);

IndexStatus indexWith({
  bool on = true,
  bool paused = false,
  int chatsDone = 20,
  int unreadable = 0,
  SmartSearch smart = const SmartSearch(),
  String? problem,
}) =>
    IndexStatus(on: on, paused: paused, messages: 12400, docs: 85, chatsDone: chatsDone, chats: 20, unreadable: unreadable, bytes: 148 * 1024 * 1024, smart: smart, problem: problem);

/// Search over the sample data, at a fixed time. With [status] the index
/// says that; without, it counts the sample data.
List<Override> searchSetup({SearchChats? chats, IndexStatus? status}) => [
      clockProvider.overrideWithValue(() => searchNow),
      chatRepositoryProvider.overrideWith((ref) {
        final repo = chats ?? SearchChats();
        ref.onDispose(repo.dispose);
        return repo;
      }),
      searchIndexProvider.overrideWith((ref) {
        final index = WatchedIndex(chats: ref.watch(chatRepositoryProvider), docs: ref.watch(docsRepositoryProvider), clock: ref.watch(clockProvider), status: status);
        ref.onDispose(index.dispose);
        return index;
      }),
    ];

/// The index of a running test app.
WatchedIndex indexOf(ProviderContainer app) => app.read(searchIndexProvider)! as WatchedIndex;
