import 'dart:async';

import 'package:flutter/foundation.dart';

import '../features/ai/ai_service.dart';
import '../features/docs/docs_state.dart';

/// Reads docs out loud with the app's [Speaker].
///
/// The speaker can only start and stop, and it does not say when it is done.
/// So "pause" stops the voice and "play" starts from the top again, and the
/// time on the bar is worked out from the number of words.
class SpeakerDocVoice implements DocVoice {
  SpeakerDocVoice(this.speaker);

  final Speaker speaker;
  final _state = ValueNotifier(const DocVoiceState());
  Timer? _clock;
  int _run = 0;

  /// About how fast the voice reads.
  static const _wordsEachSecond = 2.5;

  @override
  String get label => 'Voice by ElevenLabs';

  @override
  ValueListenable<DocVoiceState> get state => _state;

  @override
  Future<void> toggle(String docId, String text) async {
    final wasReadingIt = _state.value.playing && _state.value.docId == docId;
    await _stop();
    if (wasReadingIt || text.trim().isEmpty) return;

    final run = _run;
    final words = RegExp(r'\S+').allMatches(text).length;
    final length = Duration(seconds: (words / _wordsEachSecond).ceil());
    _state.value = DocVoiceState(docId: docId, playing: true, length: length);
    try {
      await speaker.say(text);
    } on Object {
      // The bar has no place for a problem. It goes back to "play".
      if (run == _run) _state.value = const DocVoiceState();
      return;
    }
    if (run != _run) {
      // It was stopped while the voice was still loading.
      if (!_state.value.playing) await speaker.stop();
      return;
    }
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      final at = _state.value.position + const Duration(seconds: 1);
      if (at >= length) {
        _clock?.cancel();
        _state.value = const DocVoiceState();
      } else {
        _state.value = DocVoiceState(docId: docId, playing: true, position: at, length: length);
      }
    });
  }

  @override
  Future<void> speak(String text) async {
    await _stop();
    if (text.trim().isEmpty) return;
    try {
      await speaker.say(text);
    } on Object {
      // Nothing was read. The button can be pressed again.
    }
  }

  Future<void> _stop() async {
    _run++;
    _clock?.cancel();
    _clock = null;
    final wasOn = _state.value.playing;
    _state.value = const DocVoiceState();
    if (wasOn) await speaker.stop();
  }

  void dispose() {
    _run++;
    _clock?.cancel();
    if (_state.value.playing) unawaited(speaker.stop());
    _state.dispose();
  }
}
