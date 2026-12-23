import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/demo_call.dart';
import 'package:wren/features/meetings/recording/call_recorder.dart';
import 'package:wren/features/meetings/recording/recordings.dart';

/// Writes a small file instead of a video.
class FakeRecorder implements CallRecorder {
  final scenes = <Map<String, Object?>>[];
  final _problems = StreamController<String>.broadcast();
  String? path;
  bool on = false;

  /// What the "video" holds, and how long it says it is.
  List<int> content = List.generate(25, (i) => i);
  int ms = 62000;
  String? cannotStart, cannotStop;

  @override
  Future<void> start(String path, Map<String, Object?> scene) async {
    if (cannotStart != null) throw RecordingProblem(cannotStart!);
    this.path = path;
    on = true;
    scenes.add(scene);
  }

  @override
  Future<void> show(Map<String, Object?> scene) async => scenes.add(scene);

  @override
  Future<RecordingFacts> stop() async {
    on = false;
    if (cannotStop != null) throw RecordingProblem(cannotStop!);
    File(path!).writeAsBytesSync(content);
    return RecordingFacts(ms: ms, bytes: content.length);
  }

  @override
  Future<RecordingFacts?> look(String path) async {
    final bytes = File(path).lengthSync();
    return bytes == 0 ? null : RecordingFacts(ms: ms, bytes: bytes);
  }

  @override
  Future<List<String>> split(String path, String folder, int most) async {
    final all = File(path).readAsBytesSync();
    return [
      for (var i = 0; i * most < all.length; i++)
        (File(p.join(folder, 'video-${i + 1}.mp4'))..writeAsBytesSync(all.sublist(i * most, (i + 1) * most > all.length ? all.length : (i + 1) * most))).path,
    ];
  }

  @override
  Stream<String> get problems => _problems.stream;
  void breakDown(String why) => _problems.add(why);
}

/// A room on a pretend server.
class FakeRecordingRoom implements RecordingRoom {
  FakeRecordingRoom(this.folder);
  final Directory folder;

  /// (room, file name, content), in the order they were sent.
  final files = <({String room, String name, List<int> bytes})>[];
  final sentKeys = <String, List<RecordingPart>>{};
  final deleted = <String>[];
  final opened = <String>{};

  /// Sending fails this many more times.
  int failures = 0;
  Completer<void>? hold;
  int swept = 0;

  @override
  Future<RecordingPart> send(String roomId, String path) async {
    if (failures > 0) {
      failures--;
      throw const SocketException('no connection');
    }
    await hold?.future;
    files.add((room: roomId, name: p.basename(path), bytes: File(path).readAsBytesSync()));
    return RecordingPart(source: '${files.length - 1}', event: 'event-${files.length - 1}');
  }

  @override
  Future<void> sendKeys(String roomId, String recordingId, List<RecordingPart> parts) async => sentKeys[recordingId] = parts;
  @override
  Future<List<RecordingPart>?> keys(String roomId, String recordingId) async => sentKeys[recordingId];

  @override
  Future<String> fetch(RecordingPart part, String name) async {
    if (failures > 0) {
      failures--;
      throw const SocketException('no connection');
    }
    final file = File(p.join(folder.path, name))..writeAsBytesSync(files[int.parse(part.source)].bytes);
    opened.add(file.path);
    return file.path;
  }

  @override
  Future<void> drop(String path) async {
    opened.remove(path);
    File(path).deleteSync();
  }

  @override
  Future<void> delete(String roomId, String recordingId, List<RecordingPart> parts) async {
    sentKeys.remove(recordingId);
    deleted.addAll([for (final x in parts) x.event]);
  }

  @override
  Future<void> sweep() async => swept++;
}

/// A call whose tracks can be recorded: "mei" has "mei-mic" and "mei-cam".
class RecordableDemoCall extends DemoCallSession implements RecordableCall {
  RecordableDemoCall({required super.now, required super.people}) : super(script: const []);

  @override
  String? cameraTrackOf(String participantId) => '$participantId-cam';
  @override
  String? micTrackOf(String participantId) => '$participantId-mic';
  @override
  String? screenTrackOf(String screenId) => '$screenId-screen';

  bool kept = false;
  @override
  void keepVideos(bool on) => kept = on;

  ValueNotifier<CallSnapshot> get _s => state as ValueNotifier<CallSnapshot>;
  void people(List<CallParticipant> all) => _s.value = _s.value.copyWith(participants: all);
  void phase(CallPhase to) => _s.value = _s.value.copyWith(phase: to);
}
