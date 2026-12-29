import 'core_streams.dart';
import 'dart:async';

import 'package:intl/intl.dart';

import '../data/chat_repository.dart';
import '../data/models.dart';
import '../features/signin/auth_backend.dart';
import '../src/rust/api/core.dart' as rust;
import 'matrix_auth.dart';

/// "10:42" today, "Tue" this week, "3 Dec" before that.
String chatTimeLabel(int timestampMs, DateTime now) {
  final t = DateTime.fromMillisecondsSinceEpoch(timestampMs);
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inDays;
  if (days <= 0) return DateFormat.Hm().format(t);
  if (days < 7) return DateFormat.E().format(t);
  return DateFormat('d MMM').format(t);
}

/// "Today", "Yesterday", "Monday", or "3 December".
String dayLabel(int timestampMs, DateTime now) {
  final t = DateTime.fromMillisecondsSinceEpoch(timestampMs);
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inDays;
  if (days <= 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days < 7) return DateFormat.EEEE().format(t);
  return DateFormat(t.year == now.year ? 'd MMMM' : 'd MMMM y').format(t);
}

String fileSize(int? bytes) {
  if (bytes == null) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

String _join(String a, String b) => b.isEmpty ? a : '$a, $b';

final _localpart = RegExp(r'^[a-z0-9._=/+-]+$');

/// "mei" or "@mei:example.org" as a full user id on [server]. null when the
/// text cannot be a sign-in name (spaces, capitals, other signs).
String? exactUserId(String typed, String server) {
  var q = typed.trim();
  if (q.startsWith('@')) q = q.substring(1);
  final at = q.indexOf(':');
  final name = at < 0 ? q : q.substring(0, at);
  final host = at < 0 ? server : q.substring(at + 1);
  if (name.isEmpty || host.isEmpty || !_localpart.hasMatch(name)) return null;
  return '@$name:$host';
}

/// One room of the server as a row in the chat list.
Chat chatFromRoom(rust.RoomSummary r, DateTime now) {
  final last = r.lastMessage;
  final preview = last == null ? (r.isInvite ? 'Invited you' : '') : (r.isDirect || last.senderName.isEmpty ? last.text : '${last.senderName.split(' ').first}: ${last.text}');
  return Chat(
    id: r.id,
    name: r.name,
    kind: r.isDirect ? ChatKind.person : ChatKind.channel,
    preview: preview,
    timeLabel: last == null ? '' : chatTimeLabel(last.timestampMs, now),
    unread: r.unreadMessages.toInt(),
    members: r.isDirect ? 0 : r.joinedMembers.toInt(),
    encrypted: r.isEncrypted,
  );
}

/// Which id a message has in a chat's timeline (`Message.id`).
///
/// A message that came from the server is known by its event id: the same
/// on every device and after every restart, so a search result can point at
/// it. A message I send is on screen before the server gave it an event
/// id. It keeps the id it got then for as long as the app runs, so its row
/// is not built again (and does not pop in a second time) when the event id
/// comes.
class MessageIds {
  var _next = 0;

  /// Messages that have no event id yet, by chat and the core's own id.
  final _sending = <String, String>{};

  /// Event id to shown id, for the messages that were sent from here.
  final _shown = <String, String>{};

  /// Shown id to the id the core knows the message by.
  final _core = <String, String>{};

  /// The id to show a message under.
  String of(String chatId, rust.MessageItem m) {
    final eventId = m.eventId;
    final key = '$chatId\n${m.id}';
    if (eventId == null) {
      final id = _sending[key] ??= 'sending-${_next++}';
      _core[id] = m.id;
      return id;
    }
    final was = _sending.remove(key);
    if (was == null) return _shown[eventId] ?? eventId;
    _shown[eventId] = was;
    _core[was] = eventId;
    return was;
  }

  /// The id a message with this event id has (or will have) in its timeline.
  String shown(String eventId) => _shown[eventId] ?? eventId;

  /// The id to name a shown message by when talking to the core.
  String forCore(String shownId) => _core[shownId] ?? shownId;
}

Message _message(rust.MessageItem m, String id) {
  String? text;
  DocRef? doc;
  VoiceNote? voice;
  switch (m.content) {
    case rust.MessageContent_Text(:final body):
      text = body;
    case rust.MessageContent_Emote(:final body):
      text = '${m.senderName} $body';
    case rust.MessageContent_Image(:final name, :final caption, :final size, :final mxcOrSourceJson):
      doc = DocRef(title: name, meta: _join('Picture', fileSize(size?.toInt())), source: mxcOrSourceJson);
      text = caption;
    case rust.MessageContent_File(:final name, :final caption, :final size, :final sourceJson):
      doc = DocRef(title: name, meta: _join('File', fileSize(size?.toInt())), source: sourceJson);
      text = caption;
    case rust.MessageContent_Video(:final name, :final caption, :final size, :final sourceJson):
      doc = DocRef(title: name, meta: _join('Video', fileSize(size?.toInt())), source: sourceJson);
      text = caption;
    case rust.MessageContent_Voice(:final durationMs, :final sourceJson):
      voice = VoiceNote(seconds: (durationMs.toInt() / 1000).round(), source: sourceJson);
    case rust.MessageContent_Redacted():
      text = 'This message was deleted.';
    case rust.MessageContent_UnableToDecrypt():
      text = 'Waiting for the key to read this message.';
    case rust.MessageContent_Unsupported(:final kind):
      text = 'This kind of message cannot be shown yet ($kind).';
  }
  final status = !m.isOwn
      ? null
      : switch (m.sendState) {
          rust.SendState_Sending() => 'Sending…',
          rust.SendState_Failed() => 'Not sent',
          rust.SendState_Sent() => m.readBy.isEmpty ? 'Delivered' : 'Read by ${m.readBy.length}',
        };
  final time = DateFormat.Hm().format(DateTime.fromMillisecondsSinceEpoch(m.timestampMs));
  return Message(
    id: id,
    senderId: m.senderId,
    senderName: m.senderName,
    timeLabel: time,
    mine: m.isOwn,
    text: text,
    doc: doc,
    voice: voice,
    thumbs: m.reactions.where((r) => r.key.startsWith('👍')).fold(0, (n, r) => n + r.count),
    status: status == null ? null : (status.startsWith('Read') || status == 'Delivered' ? '$status · $time' : status),
  );
}

/// The core's timeline as the rows the chat screen draws.
///
/// The "new messages" mark becomes the Catch up card when at least
/// [catchUpFrom] messages came after it. Only my last message keeps its
/// "Delivered" line; older ones keep it only while sending or when it failed.
///
/// [idOf] gives the id each message is shown under. Without it, that is the
/// core's own id.
List<TimelineEntry> timelineFromRust(
  List<rust.TimelineEntry> items,
  DateTime now, {
  int catchUpFrom = 5,
  List<String> typing = const [],
  String Function(rust.MessageItem message)? idOf,
}) {
  final out = <TimelineEntry>[];
  String? lastTime;
  for (final (i, e) in items.indexed) {
    switch (e) {
      case rust.TimelineEntry_DayDivider(:final timestampMs):
        out.add(DayEntry(dayLabel(timestampMs, now)));
      case rust.TimelineEntry_Notice(:final text):
        out.add(DayEntry(text));
      case rust.TimelineEntry_ReadMarker():
        final after = items.skip(i + 1).whereType<rust.TimelineEntry_Message>().where((m) => !m.field0.isOwn).length;
        if (after >= catchUpFrom) out.add(CatchUpEntry(newCount: after, since: lastTime ?? 'your last visit'));
      case rust.TimelineEntry_Message(:final field0):
        out.add(MessageEntry(_message(field0, idOf == null ? field0.id : idOf(field0))));
        lastTime = '${dayLabel(field0.timestampMs, now).toLowerCase()}, ${DateFormat.Hm().format(DateTime.fromMillisecondsSinceEpoch(field0.timestampMs))}';
    }
  }

  final lastMine = out.lastIndexWhere((e) => e is MessageEntry && e.message.mine);
  for (var i = 0; i < out.length; i++) {
    final e = out[i];
    if (e is! MessageEntry || !e.message.mine || i == lastMine) continue;
    final s = e.message.status;
    if (s != null && s != 'Sending…' && s != 'Not sent') out[i] = MessageEntry(e.message.withoutStatus());
  }
  for (final name in typing.take(1)) {
    out.add(TypingEntry(name, name));
  }
  return out;
}

/// Chats from the team's server, through the Rust core.
class MatrixChatRepository extends ChatRepository {
  MatrixChatRepository(this.account, {DateTime Function()? clock, MessageIds? ids, this.team}) : _now = clock ?? DateTime.now, ids = ids ?? MessageIds();

  /// The people of the team. Asked when someone looks for people without
  /// typing a name (the "who wrote it" list of search).
  final Future<List<PersonRef>> Function()? team;

  final Account account;
  final DateTime Function() _now;

  /// Which id each message is shown under. Search uses the same one, so a
  /// found message can be jumped to.
  final MessageIds ids;
  final _accepting = <String>{};

  @override
  Me get me => Me(id: account.userId, name: account.name, team: teamNameFromAddress(account.serverName));

  bool _isData(rust.RoomSummary r) => (r.roomType ?? '').startsWith(rust.appNamespace());

  @override
  Stream<List<Chat>> watchChats() => rust.watchRooms().quick.map((rooms) {
    for (final r in rooms.where((r) => r.isInvite)) {
      // On a team server an invite means "you were added". Join right away.
      if (_accepting.add(r.id)) rust.acceptInvite(roomId: r.id).catchError((Object _) => _accepting.remove(r.id));
    }
    return [
      for (final r in rooms)
        if (!_isData(r)) chatFromRoom(r, _now()),
    ];
  });

  @override
  Stream<List<TimelineEntry>> watchTimeline(String chatId) {
    late final StreamController<List<TimelineEntry>> out;
    StreamSubscription<List<rust.TimelineEntry>>? a;
    StreamSubscription<List<String>>? b;
    var items = const <rust.TimelineEntry>[];
    var typing = const <String>[];
    void emit() {
      if (!out.isClosed) out.add(timelineFromRust(items, _now(), typing: typing, idOf: (m) => ids.of(chatId, m)));
    }

    out = StreamController<List<TimelineEntry>>(
      onListen: () {
        a = rust.watchTimeline(roomId: chatId).quick.listen((v) {
          items = v;
          emit();
        }, onError: out.addError);
        b = rust.watchTyping(roomId: chatId).quick.listen((v) {
          typing = v;
          emit();
        }, onError: (Object _) {});
      },
      onCancel: () async {
        await a?.cancel();
        await b?.cancel();
      },
    );
    return out.stream;
  }

  @override
  Future<void> sendText(String chatId, String text) => rust.sendText(roomId: chatId, body: text);

  @override
  Future<void> markRead(String chatId) => rust.markRead(roomId: chatId);

  @override
  Future<void> sendFile(String chatId, String path) => rust.sendFile(roomId: chatId, path: path);

  @override
  Future<void> sendVoice(String chatId, String path, {required int durationMs, List<int> waveform = const []}) =>
      rust.sendVoice(roomId: chatId, path: path, durationMs: BigInt.from(durationMs), waveform: waveform);

  @override
  Future<String?> fetchFile(String source, {String? name}) => rust.downloadMedia(sourceJson: source, fileNameHint: name);

  @override
  Future<void> toggleThumb(String chatId, String messageId) => rust.toggleReaction(roomId: chatId, itemId: ids.forCore(messageId), key: '👍');

  @override
  Future<void> setTyping(String chatId, bool typing) => rust.setTyping(roomId: chatId, typing: typing);

  @override
  Future<bool> loadOlder(String chatId) => rust.paginateBack(roomId: chatId, count: 40);

  /// Reads older messages, a page at a time, until the message is in the
  /// timeline. The core stops by itself: at the first message of the chat,
  /// after 20,000 older messages, or after a minute.
  @override
  Future<bool> loadUntil(String chatId, String messageId) => rust.loadUntil(roomId: chatId, messageId: ids.forCore(messageId));

  @override
  String shownId(String messageId) => ids.shown(messageId);

  @override
  Future<bool> shortAgain(String chatId) => rust.shortenTimeline(roomId: chatId);

  @override
  Future<String> startChat(String userId) => rust.createDm(userId: userId);

  @override
  Future<String> createChannel(String name, List<String> inviteUserIds) => rust.createRoom(name: name, inviteUserIds: inviteUserIds);

  @override
  Future<List<PersonRef>> findPeople(String query) async {
    final q = query.trim();
    if (q.isEmpty) {
      // The server has no "everyone" list. The team room has.
      final everyone = await team?.call() ?? const <PersonRef>[];
      return [
        for (final person in everyone)
          if (person.id != account.userId) person,
      ];
    }
    final found = await rust.searchUsers(term: q, limit: 20);
    final people = [
      for (final u in found)
        if (u.userId != account.userId) PersonRef(id: u.userId, name: (u.displayName ?? '').isEmpty ? u.userId : u.displayName!),
    ];
    // The server only lists people I already share a room with. A sign-in
    // name typed in full still works: offer it as an exact address.
    final exact = exactUserId(q, account.serverName);
    if (exact != null && exact != account.userId && !people.any((p) => p.id == exact)) {
      people.add(PersonRef(id: exact, name: exact.substring(1).split(':').first));
    }
    return people;
  }
}
