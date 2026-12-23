import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../features/meetings/recording/recordings.dart';
import '../src/rust/api/core.dart' as rust;
import 'core_streams.dart';

/// Recordings in the rooms of the team's server, through the Rust core. Files
/// are encrypted on this device before they are sent; the keys travel as an
/// encrypted event in the same room, so only its people can open them.
class RustRecordingRoom implements RecordingRoom {
  RustRecordingRoom({required this.media, required this.temp});

  /// Where the core puts opened files.
  final Directory media;

  /// Where a whole recording is put together to play it elsewhere.
  final Directory temp;

  static String get keyType => '${rust.appNamespace()}.video';

  /// Long enough for one part on a slow line.
  static const _longest = Duration(minutes: 30);

  /// My message with this file, if the room has one.
  static rust.MessageItem? _mine(List<rust.TimelineEntry> items, String name) {
    for (final e in items.reversed) {
      if (e is! rust.TimelineEntry_Message || !e.field0.isOwn) continue;
      final has = switch (e.field0.content) {
        rust.MessageContent_File(name: final n) => n == name,
        rust.MessageContent_Video(name: final n) => n == name,
        _ => false,
      };
      if (has) return e.field0;
    }
    return null;
  }

  static String _source(rust.MessageItem m) => switch (m.content) {
    rust.MessageContent_File(:final sourceJson) => sourceJson,
    rust.MessageContent_Video(:final sourceJson) => sourceJson,
    _ => '',
  };

  @override
  Future<RecordingPart> send(String roomId, String path) async {
    final name = p.basename(path);
    final done = Completer<RecordingPart>();
    final first = Completer<bool>();
    late final StreamSubscription<List<rust.TimelineEntry>> sub;
    sub = rust.watchTimeline(roomId: roomId).quick.listen((items) {
      final m = _mine(items, name);
      if (!first.isCompleted) first.complete(m != null);
      if (m == null || done.isCompleted) return;
      final state = m.sendState;
      if (state is rust.SendState_Failed) {
        // Taken back, so the next try does not leave two of them.
        unawaited(rust.redact(roomId: roomId, itemId: m.id).catchError((Object _) {}));
        done.completeError(StateError('not sent: ${state.reason}'));
      } else if (state is rust.SendState_Sent && m.eventId != null && !_source(m).contains('send-queue.localhost')) {
        done.complete(RecordingPart(source: _source(m), event: m.eventId!));
      }
    }, onError: (Object e) {
      if (!first.isCompleted) first.completeError(e);
      if (!done.isCompleted) done.completeError(e);
    });
    // Nobody may be waiting yet when it fails.
    unawaited(done.future.then<void>((_) {}, onError: (Object _) {}));
    try {
      // Already on its way from before Wren was closed: only wait for it.
      final there = await first.future.timeout(const Duration(seconds: 20), onTimeout: () => false);
      if (!there) await rust.sendFile(roomId: roomId, path: path);
      return await done.future.timeout(_longest);
    } finally {
      await sub.cancel();
    }
  }

  @override
  Future<void> sendKeys(String roomId, String recordingId, List<RecordingPart> parts) async {
    // A second one after a crash does no harm: the first that fits is used.
    await rust.sendAppEvent(roomId: roomId, eventType: keyType, contentJson: jsonEncode({'id': recordingId, 'parts': [for (final x in parts) x.toJson()]}));
  }

  Future<List<(String event, List<RecordingPart>)>> _keys(String roomId, String recordingId) async {
    final out = <(String, List<RecordingPart>)>[];
    for (final e in await rust.loadAppEvents(roomId: roomId, typePrefix: keyType)) {
      final d = jsonDecode(e.contentJson);
      if (d is! Map || d['id'] != recordingId || d['parts'] is! List) continue;
      out.add((e.eventId, [for (final x in d['parts'] as List) ?RecordingPart.from(x)]));
    }
    return out;
  }

  @override
  Future<List<RecordingPart>?> keys(String roomId, String recordingId) async => (await _keys(roomId, recordingId)).firstOrNull?.$2;

  @override
  Future<String> fetch(RecordingPart part, String name) => rust.downloadMedia(sourceJson: part.source, fileNameHint: name);

  @override
  Future<void> drop(String path) async {
    final file = File(path);
    // Only what [fetch] made: a file of its own folder in the media folder.
    if (!p.isWithin(media.path, path) || !await file.exists()) return;
    await file.delete();
    final folder = file.parent;
    if (await folder.list().isEmpty) await folder.delete();
  }

  @override
  Future<void> delete(String roomId, String recordingId, List<RecordingPart> parts) async {
    // The keys first: without them nobody can open the rest.
    for (final (event, _) in await _keys(roomId, recordingId)) {
      await rust.redactEvent(roomId: roomId, eventId: event);
    }
    for (final x in parts) {
      if (x.event.isNotEmpty) await rust.redactEvent(roomId: roomId, eventId: x.event);
    }
  }

  @override
  Future<void> sweep() async {
    if (await temp.exists()) {
      await for (final file in temp.list()) {
        if (file is File && p.basename(file.path).startsWith('wren-recording-')) await file.delete();
      }
    }
    if (!await media.exists()) return;
    await for (final folder in media.list()) {
      if (folder is! Directory) continue;
      await for (final file in folder.list()) {
        if (file is File && p.basename(file.path).startsWith('wren-recording-')) await drop(file.path);
      }
    }
  }
}
