import 'dart:async';

import 'models.dart';

/// Where chats come from. The demo one holds sample data; the real one talks
/// to the Rust core.
abstract class ChatRepository {
  Me get me;
  Stream<List<Chat>> watchChats();
  Stream<List<TimelineEntry>> watchTimeline(String chatId);
  Future<void> sendText(String chatId, String text);

  /// Tells the others I have seen this chat.
  Future<void> markRead(String chatId) async {}
  Future<void> sendFile(String chatId, String path) async {}

  /// Sends a recorded voice message.
  Future<void> sendVoice(String chatId, String path, {required int durationMs, List<int> waveform = const []}) async {}

  /// Gets a file of a message onto this computer. Returns where it is.
  Future<String?> fetchFile(String source, {String? name}) async => null;

  /// Adds or takes back my thumbs-up on a message.
  Future<void> toggleThumb(String chatId, String messageId) async {}
  Future<void> setTyping(String chatId, bool typing) async {}

  /// Loads older messages. False when there are no more.
  Future<bool> loadOlder(String chatId) async => false;

  /// Loads older messages until the one with [messageId] is in the
  /// timeline of [chatId], so the screen can jump to it (a search result).
  /// False when it is not there: deleted, or it could not be reached.
  Future<bool> loadUntil(String chatId, String messageId) async => true;

  /// The id the message [messageId] has in [watchTimeline] right now. A
  /// message I sent keeps the id it had before the server took it, and the
  /// server's own id for it is known only once the timeline has seen it. So
  /// ask at the moment of looking, not before.
  String shownId(String messageId) => messageId;

  /// Lets the older messages go that [loadUntil] loaded into [chatId]: there
  /// can be thousands. True when it did: every [watchTimeline] of the chat
  /// has ended then, and a new one starts with the short list.
  Future<bool> shortAgain(String chatId) async => false;

  /// Opens (or makes) the one-to-one chat with a person. Returns its id.
  Future<String> startChat(String userId) async => userId;

  /// Makes a new channel and returns its id.
  Future<String> createChannel(String name, List<String> inviteUserIds) async => name;

  /// People on the team whose name or id has [query] in it.
  Future<List<PersonRef>> findPeople(String query) async => const [];
  void dispose() {}
}

/// Sample data, the same as on the design canvas. Used before sign-in is
/// wired and for screenshots.
class DemoChatRepository extends ChatRepository {
  DemoChatRepository() {
    _emit();
  }

  @override
  final Me me = const Me(id: 'aina', name: 'Aina Rahman', team: 'North Studio');

  final _timeline = StreamController<List<TimelineEntry>>.broadcast();
  final List<Message> _sent = [];
  var _n = 0;

  static const _people = <PersonRef>[
    PersonRef(id: 'mei', name: 'Mei Tanaka'),
    PersonRef(id: 'daniel', name: 'Daniel Okafor'),
    PersonRef(id: 'sofia', name: 'Sofia Marin'),
    PersonRef(id: 'tomas', name: 'Tomas Berg'),
    PersonRef(id: 'ravi', name: 'Ravi Patel'),
  ];

  @override
  Future<List<PersonRef>> findPeople(String query) async {
    final q = query.trim().toLowerCase();
    return [
      for (final p in _people)
        if (q.isEmpty || p.name.toLowerCase().contains(q)) p,
    ];
  }

  static const _chats = <Chat>[
    Chat(id: 'launch', name: 'launch', kind: ChatKind.channel, timeLabel: '10:42', typing: 'Mei', members: 6),
    Chat(id: 'mei', name: 'Mei Tanaka', kind: ChatKind.person, timeLabel: '10:31', preview: 'Can you look at the pricing doc before 11?', unread: 2),
    Chat(id: 'design', name: 'design', kind: ChatKind.channel, timeLabel: '09:58', preview: 'Ravi: New icons are in the folder', unread: 1, members: 5),
    Chat(id: 'ai', name: 'Wren AI', kind: ChatKind.ai, timeLabel: '09:00', preview: 'Your morning brief is ready'),
    Chat(id: 'daniel', name: 'Daniel Okafor', kind: ChatKind.person, timeLabel: 'Tue', preview: 'Thanks, got the file.'),
    Chat(id: 'sofia', name: 'Sofia Marin', kind: ChatKind.person, timeLabel: 'Tue', preview: 'Voice message, 0:42', voicePreview: true),
    Chat(id: 'weekly', name: 'weekly-sync', kind: ChatKind.channel, timeLabel: 'Mon', preview: 'Meeting ended. Notes are ready.', members: 6),
    Chat(id: 'tomas', name: 'Tomas Berg', kind: ChatKind.person, timeLabel: 'Mon', preview: 'See you on Thursday'),
  ];

  List<TimelineEntry> _entries() => [
        const DayEntry('Yesterday'),
        const MessageEntry(Message(id: 'm0', senderId: 'sofia', senderName: 'Sofia Marin', timeLabel: '18:20', text: 'The launch list is in Tasks. 9 of 12 done.')),
        const CatchUpEntry(newCount: 14, since: 'yesterday, 18:20'),
        const DayEntry('Today'),
        const MessageEntry(Message(
          id: 'm1',
          senderId: 'mei',
          senderName: 'Mei Tanaka',
          timeLabel: '10:24',
          text: 'The pricing page draft is ready. Can someone check the numbers?',
          translatedFrom: 'Japanese',
          doc: DocRef(title: 'Pricing page', meta: 'Doc, edited 4 min ago'),
        )),
        const MessageEntry(Message(
          id: 'm2',
          senderId: 'ravi',
          senderName: 'Ravi Menon',
          timeLabel: '10:29',
          text: 'Reading it now. Two small fixes, I left them as comments.',
          thumbs: 2,
        )),
        const MessageEntry(Message(
          id: 'm4',
          senderId: 'aina',
          senderName: 'Aina Rahman',
          timeLabel: '10:31',
          mine: true,
          text: "Looks good. Let's ship on Thursday.",
          status: 'Read by 4 · 10:31',
        )),
        const MessageEntry(Message(
          id: 'm3',
          senderId: 'daniel',
          senderName: 'Daniel Okafor',
          timeLabel: '10:33',
          voice: VoiceNote(
            seconds: 42,
            transcript: 'The numbers match the sheet. Only the yearly price needs a second look.',
            transcribedBy: 'ElevenLabs Scribe',
          ),
        )),
        for (final m in _sent) MessageEntry(m),
        const TypingEntry('mei', 'Mei Tanaka'),
      ];

  void _emit() => _timeline.add(_entries());

  @override
  Stream<List<Chat>> watchChats() async* {
    yield _chats;
  }

  @override
  Stream<List<TimelineEntry>> watchTimeline(String chatId) async* {
    yield chatId == 'launch' ? _entries() : const [];
    if (chatId == 'launch') yield* _timeline.stream;
  }

  @override
  Future<void> sendText(String chatId, String text) async {
    final id = 'sent${_n++}';
    _sent.add(Message(id: id, senderId: me.id, senderName: me.name, timeLabel: 'now', mine: true, text: text, status: 'Sending…'));
    _emit();
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final i = _sent.indexWhere((m) => m.id == id);
    if (i >= 0) _sent[i] = _sent[i].copyWith(status: 'Delivered');
    _emit();
  }

  @override
  void dispose() {
    _timeline.close();
  }
}
