import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import 'call_recorder.dart';
import 'recordings.dart';

/// One recording on this computer that is not on the team's server yet. It is
/// a folder with the video and `job.json`, so nothing is lost when Wren or the
/// Mac stops in the middle.
class RecordingJob {
  RecordingJob._(this.folder, this._d);

  final Directory folder;
  final Map<String, dynamic> _d;

  String get id => p.basename(folder.path);
  String get video => p.join(folder.path, 'video.mp4');

  /// Whose recording it is. Another person on this computer never sends it.
  String get me => _d['me'] as String? ?? '';
  String get roomId => _d['room'] as String? ?? '';

  /// Null for a call in a chat: then the videos go into the chat itself.
  String? get meetingId => _d['meeting'] as String?;
  DateTime get at => DateTime.fromMillisecondsSinceEpoch((_d['at'] as num?)?.toInt() ?? 0);
  List<String> get people => (_d['people'] as List? ?? const []).cast<String>();
  int get bytes => (_d['size'] as num?)?.toInt() ?? 0;
  int get ms => (_d['ms'] as num?)?.toInt() ?? 0;

  /// The video is finished and can be sent.
  bool get ready => _d['ready'] == true;

  /// What the server has already.
  List<RecordingPart> get sent => [for (final x in _d['sent'] as List? ?? const []) ?RecordingPart.from(x)];

  /// The videos for a chat, once they are cut: the file, and the name the
  /// chat shows.
  List<({String from, String name})>? get files => switch (_d['files']) {
    final List l => [for (final x in l.cast<Map>()) (from: x['from'] as String, name: x['name'] as String)],
    _ => null,
  };
  bool get keysSent => _d['keys'] == true;

  void _put(Map<String, dynamic> more) {
    _d.addAll(more);
    // Written next to it first: a half-written note is never left behind.
    final part = File(p.join(folder.path, 'job.part'))..writeAsStringSync(jsonEncode(_d), flush: true);
    part.renameSync(p.join(folder.path, 'job.json'));
  }

  void setPeople(Iterable<String> ids) => _put({'people': ids.toList()..sort()});
  void finish(RecordingFacts f) => _put({'ready': true, 'ms': f.ms, 'size': f.bytes});
  void addSent(RecordingPart x) => _put({'sent': [for (final s in sent) s.toJson(), x.toJson()]});
  void setFiles(List<({String from, String name})> all) => _put({'files': [for (final f in all) {'from': f.from, 'name': f.name}]});
  void setKeysSent() => _put({'keys': true});

  void delete() {
    if (folder.existsSync()) folder.deleteSync(recursive: true);
  }
}

/// The recordings waiting on this computer.
class RecordingShelf {
  RecordingShelf(this.root);
  final Directory root;

  RecordingJob begin({required String me, required String roomId, required String? meetingId, required DateTime at, required Iterable<String> people}) {
    final random = Random.secure();
    final id = [for (var i = 0; i < 12; i++) random.nextInt(36).toRadixString(36)].join();
    final folder = Directory(p.join(root.path, id))..createSync(recursive: true);
    return RecordingJob._(folder, {})
      .._put({'me': me, 'room': roomId, 'meeting': meetingId, 'at': at.millisecondsSinceEpoch, 'people': people.toList()..sort()});
  }

  /// Oldest first. What cannot be read is left alone.
  List<RecordingJob> list() {
    if (!root.existsSync()) return const [];
    final out = <RecordingJob>[];
    for (final folder in root.listSync().whereType<Directory>()) {
      try {
        final d = jsonDecode(File(p.join(folder.path, 'job.json')).readAsStringSync());
        if (d is Map<String, dynamic>) out.add(RecordingJob._(folder, d));
      } on Object {
        continue;
      }
    }
    return out..sort((a, b) => a.at.compareTo(b.at));
  }
}

/// Brings waiting recordings to the team's server, one after the other. When
/// that does not work it tries again later, also after Wren was closed.
class RecordingSender {
  RecordingSender({
    required this.shelf,
    required this.recorder,
    required this.room,
    required this.notes,
    required this.changed,
    this.partBytes = recordingPartBytes,
    this.pauses = const [Duration(seconds: 10), Duration(seconds: 30), Duration(minutes: 2), Duration(minutes: 5)],
  });

  final RecordingShelf shelf;
  final CallRecorder? recorder;
  final RecordingRoom room;
  final RecordingNotes notes;
  final void Function() changed;
  final int partBytes;

  /// How long to wait before each new try. The last one is used again and again.
  final List<Duration> pauses;

  /// The one being recorded right now: not to be touched.
  String? recording;

  bool _running = false, _again = false, _closed = false;
  Timer? _later;
  int _failed = 0;

  /// 0 to 1 while there is something to send, else null.
  double? progress;

  /// It did not work just now and is tried again soon.
  bool waiting = false;

  /// Sends what is ready. Safe to call at any time.
  Future<void> run() async {
    _later?.cancel();
    if (_closed) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    var left = false;
    do {
      _again = left = false;
      for (final job in shelf.list()) {
        if (_closed) return;
        if (job.me != notes.me || job.id == recording) continue;
        try {
          if (!job.ready && !await _rescue(job)) continue;
          await _send(job);
          _failed = 0;
        } on Object catch (e) {
          // One that does not get through does not hold up the others.
          debugPrint('recording: not sent yet: $e');
          left = true;
        }
      }
    } while (_again && !_closed);
    _running = false;
    if (_closed) return;
    waiting = left;
    if (left) {
      progress ??= 0;
      _later = Timer(pauses[min(_failed++, pauses.length - 1)], run);
    } else {
      progress = null;
    }
    changed();
  }

  /// Wren was closed or crashed while recording. What is there is kept.
  Future<bool> _rescue(RecordingJob job) async {
    final recorder = this.recorder;
    if (recorder == null) return false;
    final facts = File(job.video).existsSync() ? await recorder.look(job.video) : null;
    if (facts == null || facts.ms < 1000) {
      job.delete();
      return false;
    }
    job.finish(facts);
    return true;
  }

  void _at(double value) {
    progress = value;
    if (!_closed) changed();
  }

  Future<void> _send(RecordingJob job) async {
    // Somebody cleaned up by hand: there is nothing left to send.
    if (job.files == null && !File(job.video).existsSync()) return job.delete();
    _at(0);
    if (job.meetingId == null) {
      await _sendToChat(job);
    } else {
      await _sendParts(job);
    }
    job.delete();
  }

  Future<void> _sendParts(RecordingJob job) async {
    final recording = MeetingRecording(
      id: job.id,
      meetingId: job.meetingId!,
      roomId: job.roomId,
      by: job.me,
      at: job.at,
      length: Duration(milliseconds: job.ms),
      bytes: job.bytes,
      partBytes: partBytes,
      people: job.people,
    );
    final from = await File(job.video).open();
    try {
      for (var i = job.sent.length; i < recording.parts; i++) {
        _at(i / recording.parts);
        // Named by recording and number, so a part that was on its way when
        // Wren closed is found again.
        final piece = File(p.join(job.folder.path, partName(job.id, i)));
        await from.setPosition(i * partBytes);
        await piece.writeAsBytes(await from.read(partBytes), flush: true);
        final sent = await room.send(job.roomId, piece.path);
        job.addSent(sent);
        await piece.delete();
      }
    } finally {
      await from.close();
    }
    _at(1);
    if (!job.keysSent) {
      await room.sendKeys(job.roomId, job.id, job.sent);
      job.setKeysSent();
    }
    await notes.add(recording);
  }

  static String partName(String id, int number) => 'wren-recording-$id-${number + 1}.bin';

  /// A call in a chat: the people of the chat find the video where they talk.
  Future<void> _sendToChat(RecordingJob job) async {
    var files = job.files;
    if (files == null) {
      final paths = job.bytes <= partBytes ? [job.video] : await recorder!.split(job.video, job.folder.path, partBytes);
      final name = 'Call recording ${DateFormat('d MMM yyyy HH.mm').format(job.at)}';
      files = [for (final (i, path) in paths.indexed) (from: p.basename(path), name: '$name${paths.length > 1 ? ' (${i + 1} of ${paths.length})' : ''}.mp4')];
      job.setFiles(files);
    }
    for (var i = job.sent.length; i < files.length; i++) {
      _at(i / files.length);
      final from = File(p.join(job.folder.path, files[i].from)), to = p.join(job.folder.path, files[i].name);
      if (from.existsSync()) await from.rename(to);
      job.addSent(await room.send(job.roomId, to));
    }
    _at(1);
  }

  void close() {
    _closed = true;
    _later?.cancel();
  }
}
