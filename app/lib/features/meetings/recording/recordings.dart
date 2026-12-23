import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/record_store.dart';

/// Parts are kept well under what a team server takes in one go (50 MB on the
/// test server, 100 MB on a real one).
const recordingPartBytes = 40 * 1024 * 1024;

/// One part of a recording on the team's server: where it is and the key that
/// opens it ([source]), and the message it came in ([event]).
@immutable
class RecordingPart {
  const RecordingPart({required this.source, required this.event});
  final String source;
  final String event;

  Map<String, dynamic> toJson() => {'source': source, 'event': event};

  static RecordingPart? from(Object? m) {
    if (m is! Map || m['source'] is! String) return null;
    return RecordingPart(source: m['source'] as String, event: m['event'] as String? ?? '');
  }
}

/// A finished recording of a meeting, as the team's list knows it. This says
/// only that it is there. The keys that open it are in the meeting's own room.
@immutable
class MeetingRecording {
  const MeetingRecording({
    required this.id,
    required this.meetingId,
    required this.roomId,
    required this.by,
    required this.at,
    required this.length,
    required this.bytes,
    this.partBytes = recordingPartBytes,
    this.people = const [],
  });

  final String id;
  final String meetingId;
  final String roomId;

  /// Who recorded it. Only this person can delete it.
  final String by;
  final DateTime at;
  final Duration length;
  final int bytes;
  final int partBytes;

  /// The people of the team who were in the meeting. They can play it.
  final List<String> people;

  int get parts => (bytes + partBytes - 1) ~/ partBytes;

  Map<String, dynamic> toData() => {
    'meeting': meetingId,
    'room': roomId,
    'by': by,
    'at': at.millisecondsSinceEpoch,
    'ms': length.inMilliseconds,
    'size': bytes,
    'part': partBytes,
    'people': people,
  };

  static MeetingRecording? from(Record r) {
    final d = r.data;
    int of(String key) => (d[key] as num?)?.toInt() ?? 0;
    final meeting = d['meeting'], room = d['room'];
    if (meeting is! String || room is! String || of('size') <= 0 || of('part') <= 0) return null;
    return MeetingRecording(
      id: r.id,
      meetingId: meeting,
      roomId: room,
      by: d['by'] as String? ?? '',
      at: DateTime.fromMillisecondsSinceEpoch(of('at')),
      length: Duration(milliseconds: of('ms')),
      bytes: of('size'),
      partBytes: of('part'),
      people: (d['people'] as List? ?? const []).whereType<String>().toList(),
    );
  }
}

/// The notes about recordings, kept with the team's meetings. A kind of its
/// own, so older versions of Wren just do not see them.
class RecordingNotes {
  RecordingNotes(this.store);
  static const kind = 'recording';
  final RecordStore store;

  String get me => store.me;

  /// The recordings of meetings I was in, newest first.
  Stream<List<MeetingRecording>> watch() => store.watch(kind).map(
    (rs) => rs.map(MeetingRecording.from).nonNulls.where((r) => r.by == me || r.people.contains(me)).toList()..sort((a, b) => b.at.compareTo(a.at)),
  );

  Future<void> add(MeetingRecording r) => store.put(kind, r.id, r.toData());
  Future<void> remove(String id) => store.remove(kind, id);
}

/// Where the parts of a recording go: a room on the team's server. Everything
/// is locked on this computer first, the server only holds what it cannot open.
abstract class RecordingRoom {
  /// Sends a file into the room and comes back when the server has it. A file
  /// of this name that is already on its way is waited for, not sent twice.
  Future<RecordingPart> send(String roomId, String path);

  /// Writes down the keys of a whole recording, for the people in the room.
  Future<void> sendKeys(String roomId, String recordingId, List<RecordingPart> parts);

  /// The keys of a recording. Null when this person never got them.
  Future<List<RecordingPart>?> keys(String roomId, String recordingId);

  /// Gets a part, opened, as a file named [name].
  Future<String> fetch(RecordingPart part, String name);

  /// Deletes the opened copy [fetch] made.
  Future<void> drop(String path);

  /// Deletes the keys and the messages of a recording for everyone.
  Future<void> delete(String roomId, String recordingId, List<RecordingPart> parts);

  /// Deletes opened copies that were left behind when Wren was closed.
  Future<void> sweep();
}

/// Where recordings are noted. Null until the team's data is there.
final recordingNotesProvider = Provider<RecordingNotes?>((ref) => null);

/// Where recordings are sent. Null without a team server (sample data, tests).
final recordingRoomProvider = Provider<RecordingRoom?>((ref) => null);

final recordingsProvider = StreamProvider<List<MeetingRecording>>((ref) => ref.watch(recordingNotesProvider)?.watch() ?? Stream.value(const []));

/// The recordings of one meeting, oldest first.
final recordingsOfProvider = Provider.family<List<MeetingRecording>, String>(
  (ref, meetingId) => [
    for (final r in ref.watch(recordingsProvider).value ?? const <MeetingRecording>[])
      if (r.meetingId == meetingId) r,
  ].reversed.toList(),
);
