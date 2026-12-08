import '../../data/models.dart';
import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

/// A problem with sound or files the person can read.
class MediaProblem implements Exception {
  const MediaProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Plays voice messages. One sound at a time.
abstract class VoicePlayer {
  /// Plays the file at [path]. Ends when the sound ends or something stops it.
  Future<void> play(String path);
  Future<void> stop();
}

/// A finished voice recording.
class Recording {
  const Recording({required this.path, required this.durationMs, this.waveform = const []});
  final String path;
  final int durationMs;

  /// How loud it was over time, 0 to 1024.
  final List<int> waveform;
}

/// Records a voice message from the microphone.
abstract class VoiceRecorder {
  Future<void> start();

  /// How loud it is right now, 0 to 1.
  Stream<double> get level;

  /// Stops and returns the recording. null when nothing was recorded.
  Future<Recording?> stop();
  Future<void> cancel();
}

/// null where there is no sound (tests, sample data): bubbles only animate.
/// Starts (or joins) the call of a chat. Null means calls are not connected,
/// and the call buttons are switched off.
final chatCallProvider = Provider<void Function(Chat chat, {required bool camera})?>((ref) => null);

final voicePlayerProvider = Provider<VoicePlayer?>((ref) => null);

/// null hides nothing but turns the microphone button off.
final voiceRecorderProvider = Provider<VoiceRecorder?>((ref) => null);

/// Opens a file with the computer's own app for it.
final openFileProvider = Provider<Future<void> Function(String path)>(
  (ref) => (path) async {
    if (!await launchUrl(Uri.file(path))) throw const MediaProblem('Could not open the file.');
  },
);

/// Lets the person pick a file to send. Returns its path, or null.
final pickFileProvider = Provider<Future<String?> Function()>((ref) => () async => (await openFile())?.path);

/// Makes a long list of loudness values at most [max] long by averaging.
List<int> squeeze(List<int> levels, int max) {
  if (levels.length <= max || max <= 0) return List.of(levels);
  final out = <int>[];
  for (var i = 0; i < max; i++) {
    final from = i * levels.length ~/ max, to = (i + 1) * levels.length ~/ max;
    var sum = 0;
    for (var j = from; j < to; j++) {
      sum += levels[j];
    }
    out.add(to > from ? sum ~/ (to - from) : 0);
  }
  return out;
}

String clock(int seconds) => '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
