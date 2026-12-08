import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

import '../features/messenger/chat_media.dart';
import '../platform/platform_info.dart' as os;

/// Plays voice messages through the computer's speakers.
class AudioVoicePlayer implements VoicePlayer {
  final _player = AudioPlayer();
  Completer<void>? _playing;

  @override
  Future<void> play(String path) async {
    await stop();
    final done = _playing = Completer<void>();
    final sub = _player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await _player.play(DeviceFileSource(path));
      await done.future;
    } finally {
      await sub.cancel();
    }
  }

  @override
  Future<void> stop() async {
    final playing = _playing;
    _playing = null;
    if (playing != null && !playing.isCompleted) playing.complete();
    await _player.stop();
  }
}

/// Records voice messages from the microphone into [dir].
class MicRecorder implements VoiceRecorder {
  MicRecorder(this.dir);
  final Directory dir;
  final _rec = AudioRecorder();
  final _levels = <int>[];
  final _level = StreamController<double>.broadcast();
  StreamSubscription<Amplitude>? _sub;
  DateTime? _started;

  @override
  Stream<double> get level => _level.stream;

  @override
  Future<void> start() async {
    if (!await _rec.hasPermission()) throw MediaProblem('Wren may not use the microphone. Allow it in ${os.privacySettingsName}.');
    _levels.clear();
    final path = p.join(dir.path, 'voice-${DateTime.now().millisecondsSinceEpoch}.m4a');
    await _rec.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 44100, numChannels: 1), path: path);
    _started = DateTime.now();
    _sub = _rec.onAmplitudeChanged(const Duration(milliseconds: 100)).listen((a) {
      // -50 dB is silence, 0 dB is as loud as it gets.
      final v = ((a.current + 50) / 50).clamp(0.0, 1.0);
      _levels.add((v * 1024).round());
      _level.add(v);
    });
  }

  @override
  Future<Recording?> stop() async {
    await _sub?.cancel();
    final started = _started;
    _started = null;
    final path = await _rec.stop();
    if (path == null || started == null) return null;
    return Recording(path: path, durationMs: DateTime.now().difference(started).inMilliseconds, waveform: squeeze(_levels, 60));
  }

  @override
  Future<void> cancel() async {
    await _sub?.cancel();
    _started = null;
    await _rec.cancel();
  }
}
