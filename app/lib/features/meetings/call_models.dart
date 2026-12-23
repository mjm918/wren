import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'guest_link.dart';

// ---------------------------------------------------------------------------
// Joining a call
// ---------------------------------------------------------------------------

/// A key that encrypts a call, and when it was made (milliseconds since 1970).
typedef CallKey = ({String key, int madeAt});

/// What the team server hands out so this device can enter one call room.
@immutable
class CallTicket {
  const CallTicket({required this.url, required this.token, required this.e2eeKey, this.keyMadeAt = 0, this.laterKeys, this.changeKey, this.who});

  /// Address of the call server.
  final String url;

  /// Pass for this one room.
  final String token;

  /// Shared secret for media encryption. The call server never sees it.
  final String e2eeKey;
  final int keyMadeAt;

  /// A newer secret, when the room gets one while the call is on. The call
  /// switches to it, so everyone ends up on the same one. Listening also
  /// keeps this device handing the secret to people who join the room later.
  final Stream<CallKey>? laterKeys;

  /// Gives the call a new secret. It comes in through [laterKeys].
  final Future<void> Function()? changeKey;

  /// Who is who in the call: the call server's id of a device, to the id of
  /// the person it belongs to. The call server only hands out codes, so the
  /// people say this themselves, encrypted, in the call's room.
  final ValueListenable<Map<String, String>>? who;
}

/// Gets a ticket for a room. The real one asks the chat server.
abstract class CallTicketSource {
  Future<CallTicket> ticket(String roomId);
}

/// The room to join.
@immutable
class CallTarget {
  const CallTarget({required this.roomId, required this.title});
  final String roomId;
  final String title;
}

/// Opens calls. Throws [CallProblem] with a message people can read.
abstract class CallConnector {
  Future<CallSession> join(CallTarget target, {bool mic = true, bool camera = false});
}

/// Something went wrong with a call. [message] is shown to the user as is.
class CallProblem implements Exception {
  const CallProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

// ---------------------------------------------------------------------------
// A live call
// ---------------------------------------------------------------------------

enum CallPhase { connecting, live, reconnecting, ended }

@immutable
class CallParticipant {
  const CallParticipant({
    required this.id,
    required this.name,
    this.micOn = true,
    this.cameraOn = false,
    this.speaking = false,
    this.screenSharing = false,
    this.isMe = false,
    this.handRaised = false,
    this.guest = false,
  });

  final String id;
  final String name;
  final bool micOn, cameraOn, speaking, screenSharing, isMe, handRaised;

  /// Not somebody of the team: joined from a browser with a guest link.
  final bool guest;

  CallParticipant copyWith({bool? micOn, bool? cameraOn, bool? speaking, bool? screenSharing, bool? handRaised}) => CallParticipant(
    id: id,
    name: name,
    isMe: isMe,
    guest: guest,
    micOn: micOn ?? this.micOn,
    cameraOn: cameraOn ?? this.cameraOn,
    speaking: speaking ?? this.speaking,
    screenSharing: screenSharing ?? this.screenSharing,
    handRaised: handRaised ?? this.handRaised,
  );

  @override
  bool operator ==(Object other) =>
      other is CallParticipant &&
      other.id == id &&
      other.name == name &&
      other.micOn == micOn &&
      other.cameraOn == cameraOn &&
      other.speaking == speaking &&
      other.screenSharing == screenSharing &&
      other.isMe == isMe &&
      other.handRaised == handRaised &&
      other.guest == guest;

  @override
  int get hashCode => Object.hash(id, name, micOn, cameraOn, speaking, screenSharing, isMe, handRaised, guest);
}

/// Everything the screen needs to draw a call at one moment.
@immutable
class CallSnapshot {
  const CallSnapshot({required this.phase, required this.participants, required this.startedAt, required this.encrypted, this.problem});

  final CallPhase phase;

  /// Everyone in the call, me included.
  final List<CallParticipant> participants;

  /// When the call began. The screen shows the time since then.
  final DateTime startedAt;

  /// True only when sound and picture are encrypted end to end.
  final bool encrypted;

  /// A short line to show, like "Could not turn on the camera." Null when all is well.
  final String? problem;

  CallParticipant? get me => participants.where((p) => p.isMe).firstOrNull;
  List<CallParticipant> get others => [
    for (final p in participants)
      if (!p.isMe) p,
  ];

  CallSnapshot copyWith({CallPhase? phase, List<CallParticipant>? participants, String? Function()? problem}) =>
      CallSnapshot(phase: phase ?? this.phase, participants: participants ?? this.participants, startedAt: startedAt, encrypted: encrypted, problem: problem == null ? this.problem : problem());
}

/// One live call.
abstract class CallSession {
  ValueListenable<CallSnapshot> get state;

  /// The moving picture of a person, or of the screen they share.
  /// Null means there is none: show the avatar tile.
  Widget? videoFor(String participantId, {bool screen = false});

  Future<void> setMic(bool on);
  Future<void> setCamera(bool on);
  Future<void> setScreenShare(bool on);
  Future<void> setHandRaised(bool up);
  Future<void> leave();
}

/// A call whose key this device knows and can change. Only such a call can
/// have guests: they need its key, locked with the secret of their link.
abstract interface class KeyedCall {
  ValueListenable<CallKey> get key;

  /// Gives the call a new key and hands it to everyone of the team in it.
  Future<void> changeKey();
}

// ---------------------------------------------------------------------------
// The list of meetings
// ---------------------------------------------------------------------------

@immutable
class Meeting {
  const Meeting({
    required this.id,
    required this.title,
    required this.roomId,
    required this.code,
    required this.start,
    this.length = const Duration(minutes: 30),
    this.people = const [],
    this.live = false,
    this.ended = false,
    this.guests,
  });

  final String id;
  final String title;
  final String roomId;

  /// The link for people without Wren. Null until somebody makes it.
  final GuestLink? guests;

  /// What people type to join.
  final String code;
  final DateTime start;

  /// Planned length, or how long it took once it has ended.
  final Duration length;

  /// Names of the other people. Does not include me.
  final List<String> people;

  /// People are in the room right now.
  final bool live;
  final bool ended;

  CallTarget get target => CallTarget(roomId: roomId, title: title);

  Meeting copyWith({Duration? length, bool? live, bool? ended, GuestLink? guests}) => Meeting(
    guests: guests ?? this.guests,
    id: id,
    title: title,
    roomId: roomId,
    code: code,
    start: start,
    people: people,
    length: length ?? this.length,
    live: live ?? this.live,
    ended: ended ?? this.ended,
  );
}

abstract class MeetingsRepository {
  /// Planned, live and past meetings, in any order.
  Stream<List<Meeting>> watchMeetings();

  /// Makes a meeting that starts now.
  Future<Meeting> startInstant(String title);

  /// Finds a meeting from a code or a pasted link. Null when there is none.
  Future<Meeting?> findByCode(String code);

  /// Called when the last person leaves. [length] is how long it took.
  Future<void> markEnded(String meetingId, Duration length);

  /// Keeps the meeting's guest link, so everyone of the team in the meeting
  /// has the same one and can let people in.
  Future<void> setGuests(String meetingId, GuestLink link);

  /// Drops a meeting that was made but never started.
  Future<void> remove(String meetingId);
}

// ---------------------------------------------------------------------------
// AI in a call
// ---------------------------------------------------------------------------

/// One thing a person said, as text.
@immutable
class CaptionLine {
  const CaptionLine({required this.speakerId, required this.speakerName, required this.text, required this.at, this.done = false});

  final String speakerId;
  final String speakerName;
  final String text;

  /// When the person started this line.
  final DateTime at;

  /// False while the words are still coming in.
  final bool done;
}

/// Live captions and notes. Null in [callAiProvider] means AI is not set up.
abstract class CallAi {
  /// The name of what turns speech into text, as the user knows it, like
  /// "ElevenLabs Scribe". Shown next to the captions. Empty shows no name.
  String get captionsBy;

  /// What people say, as text. The same line is sent again as it grows, then
  /// one last time with [CaptionLine.done] set.
  Stream<CaptionLine> captions(CallSession s);

  /// Notes for everything said so far, sent piece by piece as plain text.
  ///
  /// One note per line. A line may start with a time, like
  /// `11:02 Mei shared the pricing page draft.` A line that starts with
  /// `Task:` is an action item, written as `Task: what to do | who | when`
  /// (who and when may be left out). See [CallNotes.parse].
  Stream<String> notes(List<CaptionLine> lines);
}

@immutable
class CallNote {
  const CallNote({required this.text, this.time = ''});
  final String time;
  final String text;
}

@immutable
class CallActionItem {
  const CallActionItem({required this.title, this.who = '', this.when = ''});
  final String title;
  final String who;
  final String when;

  @override
  bool operator ==(Object other) => other is CallActionItem && other.title == title && other.who == who && other.when == when;
  @override
  int get hashCode => Object.hash(title, who, when);
}

/// The notes text from [CallAi.notes], read into notes and action items.
@immutable
class CallNotes {
  const CallNotes({this.notes = const [], this.tasks = const []});
  final List<CallNote> notes;
  final List<CallActionItem> tasks;

  bool get isEmpty => notes.isEmpty && tasks.isEmpty;

  static final _time = RegExp(r'^(\d{1,2}:\d{2})\s+(.+)$');
  static final _bullet = RegExp(r'^[-*•]\s+');

  static CallNotes parse(String text) {
    final notes = <CallNote>[];
    final tasks = <CallActionItem>[];
    for (final raw in text.split('\n')) {
      final line = raw.trim().replaceFirst(_bullet, '');
      if (line.isEmpty) continue;
      if (line.toLowerCase().startsWith('task:')) {
        final parts = line.substring(5).split('|').map((p) => p.trim()).toList();
        if (parts.first.isEmpty) continue;
        tasks.add(CallActionItem(title: parts[0], who: parts.length > 1 ? parts[1] : '', when: parts.length > 2 ? parts[2] : ''));
        continue;
      }
      final m = _time.firstMatch(line);
      notes.add(m == null ? CallNote(text: line) : CallNote(time: m.group(1)!, text: m.group(2)!));
    }
    return CallNotes(notes: notes, tasks: tasks);
  }
}
