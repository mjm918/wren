import 'dart:async';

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
    this.personId,
    this.ready = true,
  });

  final String id;
  final String name;
  final bool micOn, cameraOn, speaking, screenSharing, isMe, handRaised;

  /// Not somebody of the team: joined from a browser with a guest link.
  final bool guest;

  /// Who of the team this is, like "@mei:example.org". Null for guests, and
  /// until the person's device has said it.
  final String? personId;

  /// Messages reach this device. A moment after it came in.
  final bool ready;

  CallParticipant copyWith({bool? micOn, bool? cameraOn, bool? speaking, bool? screenSharing, bool? handRaised}) => CallParticipant(
    id: id,
    name: name,
    isMe: isMe,
    guest: guest,
    personId: personId,
    ready: ready,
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
      other.guest == guest &&
      other.personId == personId &&
      other.ready == ready;

  @override
  int get hashCode => Object.hash(id, name, micOn, cameraOn, speaking, screenSharing, isMe, handRaised, guest, personId, ready);
}

/// A screen or a window somebody shows in the call. One person can show more
/// than one, and several people can show theirs at the same time.
@immutable
class SharedScreen {
  const SharedScreen({required this.id, required this.ownerId, required this.ownerName, this.mine = false, this.guest = false, this.whole = true, this.number = 0, this.aspect});

  final String id;
  final String ownerId;
  final String ownerName;
  final bool mine, guest;

  /// The whole screen, not one window. Only this can be controlled from afar.
  final bool whole;

  /// 1, 2, 3... when the person shows more than one, else 0.
  final int number;

  /// Width over height, when it is known.
  final double? aspect;

  /// "Your screen", "Mei's screen 2", "Tom's window (guest)".
  String get label {
    final what = '${whole ? 'screen' : 'window'}${number > 0 ? ' $number' : ''}';
    return mine ? 'Your $what' : '${ownerName.split(' ').first}\'s $what${guest ? ' (guest)' : ''}';
  }

  @override
  bool operator ==(Object other) =>
      other is SharedScreen && other.id == id && other.ownerId == ownerId && other.ownerName == ownerName && other.mine == mine && other.guest == guest && other.whole == whole && other.number == number && other.aspect == aspect;
  @override
  int get hashCode => Object.hash(id, ownerId, ownerName, mine, guest, whole, number, aspect);
}

/// A screen or window of this computer that can be shown in a call.
@immutable
class ScreenSource {
  const ScreenSource({required this.id, required this.name, required this.whole, this.picture});
  final String id;
  final String name;
  final bool whole;

  /// A small picture of it (JPEG or PNG), when there is one.
  final Uint8List? picture;
}

/// A small message from another device in the call. See `CallWire`.
@immutable
class CallMessage {
  const CallMessage({required this.topic, required this.from, required this.data});
  final String topic;

  /// The participant id of the device that sent it.
  final String from;
  final Map<String, dynamic> data;
}

/// Everything the screen needs to draw a call at one moment.
@immutable
class CallSnapshot {
  const CallSnapshot({required this.phase, required this.participants, required this.startedAt, required this.encrypted, this.problem, this.screens = const []});

  final CallPhase phase;

  /// Everyone in the call, me included.
  final List<CallParticipant> participants;

  /// Every screen and window that is shown now, the oldest first.
  final List<SharedScreen> screens;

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

  CallSnapshot copyWith({CallPhase? phase, List<CallParticipant>? participants, List<SharedScreen>? screens, String? Function()? problem}) => CallSnapshot(
    phase: phase ?? this.phase,
    participants: participants ?? this.participants,
    screens: screens ?? this.screens,
    startedAt: startedAt,
    encrypted: encrypted,
    problem: problem == null ? this.problem : problem(),
  );
}

/// One live call.
abstract class CallSession {
  ValueListenable<CallSnapshot> get state;

  /// The moving picture of a person. Null means there is none: show the
  /// avatar tile.
  Widget? videoFor(String participantId);

  /// The moving picture of a [SharedScreen], by its id.
  Widget? videoOfScreen(String screenId);

  Future<void> setMic(bool on);
  Future<void> setCamera(bool on);
  Future<void> setHandRaised(bool up);

  /// The screens and windows of this computer, to pick from.
  Future<List<ScreenSource>> screenSources();

  /// Shows these to everyone, next to what I already show.
  Future<void> shareScreens(List<ScreenSource> sources);

  /// Stops showing one of mine, or all of them.
  Future<void> stopSharing([String? screenId]);

  /// What of this computer [screenId] is. Null when it is not mine.
  ScreenSource? sourceOf(String screenId);

  /// Messages from the other devices in the call, locked end to end.
  Stream<CallMessage> get messages;

  /// Sends a message to everyone, or for the device [to]. The others do not
  /// see that one, but it is no secret: it reaches every device in the call.
  /// What only some may read goes in a `SealedBox` first. With [fast] it may
  /// get lost on a bad line (for things that are old a moment later).
  Future<void> send(String topic, Map<String, dynamic> data, {String? to, bool fast = false});

  /// Gives the sound of one person as it comes: 16 kHz, one channel, 16 bit.
  /// Null when there is no sound to give. Call the result to stop.
  FutureOr<void> Function()? hear(String participantId, void Function(Uint8List pcm) onSound);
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

  /// Planned for later: nobody is in it and it has not ended.
  bool get planned => !live && !ended;

  Meeting copyWith({String? title, DateTime? start, Duration? length, bool? live, bool? ended, GuestLink? guests}) => Meeting(
    guests: guests ?? this.guests,
    id: id,
    title: title ?? this.title,
    roomId: roomId,
    code: code,
    start: start ?? this.start,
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

  /// Plans a meeting for later. It gets its code and its room now, so people
  /// can be invited before it starts. Nobody is in it yet.
  Future<Meeting> schedule({required String title, required DateTime start, Duration length = const Duration(minutes: 30)});

  /// Gives a meeting that has not ended a new name, start or planned length.
  /// What is left out stays. Null when there is no such meeting.
  Future<Meeting?> change(String meetingId, {String? title, DateTime? start, Duration? length});

  /// Finds a meeting from a code or a pasted link. Null when there is none.
  Future<Meeting?> findByCode(String code);

  /// Called when somebody of the team joins: people are in it now.
  Future<void> markLive(String meetingId);

  /// Called when the last person leaves. [length] is how long it took.
  ///
  /// A planned meeting that everybody left before its time is not over: it
  /// goes back to planned, so the invitation still works at the right time.
  Future<void> markEnded(String meetingId, Duration length);

  /// Keeps the meeting's guest link, so everyone of the team in the meeting
  /// has the same one and can let people in.
  Future<void> setGuests(String meetingId, GuestLink link);

  /// Drops a meeting that never started: a new one that was not joined, or
  /// a planned one that is cancelled.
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

/// Live captions and notes. Null in [callAiProvider] means there are none.
abstract class CallAi {
  /// The name of what turns speech into text, as the user knows it, like
  /// "ElevenLabs Scribe". Shown next to the captions. Empty shows no name.
  String get captionsBy;

  /// False without a voice key: then there are no captions.
  bool get hasCaptions;

  /// False without a model to write them: then there are only captions.
  bool get hasNotes;

  /// What people say, as text. The same line is sent again as it grows, then
  /// one last time with [CaptionLine.done] set.
  Stream<CaptionLine> captions(CallSession s);

  /// How long to wait after a finished line before the notes are written
  /// again, when there are [lines] lines.
  Duration notesPause(int lines);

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
