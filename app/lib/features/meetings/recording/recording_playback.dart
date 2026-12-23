import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../messenger/chat_media.dart' show openFileProvider;
import 'call_recorder.dart';
import 'recording_jobs.dart';
import 'recordings.dart';

/// Plays while it still loads. Null where there is none: then the whole file
/// is fetched and opened in the computer's own player.
final recordingPlayerProvider = Provider<RecordingPlayer?>((ref) => null);

/// Asks where to save a recording. Null means the person changed their mind.
final recordingSavePlaceProvider = Provider<Future<String?> Function(String name)>(
  (ref) => (name) async => (await getSaveLocation(suggestedName: name, acceptedTypeGroups: const [XTypeGroup(label: 'Video', extensions: ['mp4'])]))?.path,
);

/// A folder for files that are only needed for a moment.
final recordingTempProvider = Provider<Directory>((ref) => Directory.systemTemp);

enum RecordingBusy { opening, saving, deleting }

/// What is going on with one recording in the list.
@immutable
class RecordingAct {
  const RecordingAct({this.busy, this.done = 0, this.problem});
  final RecordingBusy? busy;

  /// 0 to 1 while the parts come in.
  final double done;
  final String? problem;
}

/// Plays, saves and deletes recordings. Keeps what is going on by recording.
class RecordingPlayback extends Notifier<Map<String, RecordingAct>> {
  static const _notFound = 'You cannot open this recording on this device. It opens on devices that were in the meeting.';

  @override
  Map<String, RecordingAct> build() => const {};

  void _set(String id, RecordingAct? act) {
    if (!ref.mounted) return;
    state = act == null ? ({...state}..remove(id)) : {...state, id: act};
  }

  bool _busy(String id) => state[id]?.busy != null;

  Future<List<RecordingPart>> _keys(MeetingRecording r) async {
    final parts = await ref.read(recordingRoomProvider)!.keys(r.roomId, r.id);
    if (parts == null || parts.length < r.parts) throw const RecordingProblem(_notFound);
    return parts;
  }

  Future<void> _do(MeetingRecording r, RecordingBusy what, String ifItFails, Future<void> Function() job) async {
    if (_busy(r.id) || ref.read(recordingRoomProvider) == null) return;
    _set(r.id, RecordingAct(busy: what));
    try {
      await job();
      _set(r.id, null);
    } on RecordingProblem catch (e) {
      _set(r.id, RecordingAct(problem: e.message));
    } on Object catch (e) {
      debugPrint('recording: $e');
      _set(r.id, RecordingAct(problem: ifItFails));
    }
  }

  Future<void> play(MeetingRecording r, String title) => _do(r, RecordingBusy.opening, 'Could not open the recording. Check your connection.', () async {
    final room = ref.read(recordingRoomProvider)!;
    final parts = await _keys(r);
    final player = ref.read(recordingPlayerProvider);
    if (player == null) {
      final file = p.join(ref.read(recordingTempProvider).path, 'wren-recording-${r.id}.mp4');
      if (!File(file).existsSync()) await _join(r, parts, file, RecordingBusy.opening);
      return ref.read(openFileProvider)(file);
    }
    final fetched = <int, Future<String>>{};
    await player.open(
      id: r.id,
      title: title,
      bytes: r.bytes,
      partBytes: r.partBytes,
      fetch: (i) {
        final job = fetched[i] ??= room.fetch(parts[i], RecordingSender.partName(r.id, i));
        // Trying again later must be possible.
        return job.onError<Object>((e, _) {
          fetched.remove(i);
          throw e;
        });
      },
      closed: () async {
        // The opened copies are only there while somebody watches.
        for (final f in fetched.values.toList()) {
          await f.then(room.drop).catchError((Object _) {});
        }
      },
    );
  });

  Future<void> close(String id) async => ref.read(recordingPlayerProvider)?.close(id);

  /// Saves the whole recording as one file. Null when the person said no.
  Future<void> save(MeetingRecording r, String name) async {
    if (_busy(r.id)) return;
    final to = await ref.read(recordingSavePlaceProvider)(name);
    if (to == null || !ref.mounted) return;
    await _do(r, RecordingBusy.saving, 'Could not save the recording. Check your connection and the free space.', () async => _join(r, await _keys(r), to, RecordingBusy.saving));
  }

  /// Puts the parts together into [to]. Nothing half-done stays behind.
  Future<void> _join(MeetingRecording r, List<RecordingPart> parts, String to, RecordingBusy what) async {
    final room = ref.read(recordingRoomProvider)!;
    final half = File('$to.part');
    try {
      final out = await half.open(mode: FileMode.write);
      try {
        for (var i = 0; i < r.parts; i++) {
          _set(r.id, RecordingAct(busy: what, done: i / r.parts));
          final piece = await room.fetch(parts[i], RecordingSender.partName(r.id, i));
          try {
            await out.writeFrom(await File(piece).readAsBytes());
          } finally {
            await room.drop(piece);
          }
        }
        if (await out.length() != r.bytes) throw const RecordingProblem('A part of this recording is missing on the server.');
      } finally {
        await out.close();
      }
      await half.rename(to);
    } on Object {
      if (half.existsSync()) half.deleteSync();
      rethrow;
    }
  }

  /// Deletes my recording for everyone.
  Future<void> delete(MeetingRecording r) => _do(r, RecordingBusy.deleting, 'Could not delete the recording. Check your connection.', () async {
    final room = ref.read(recordingRoomProvider)!;
    await close(r.id);
    await room.delete(r.roomId, r.id, await room.keys(r.roomId, r.id) ?? const []);
    await ref.read(recordingNotesProvider)!.remove(r.id);
  });
}

final recordingPlaybackProvider = NotifierProvider<RecordingPlayback, Map<String, RecordingAct>>(RecordingPlayback.new);
