import 'core_streams.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show AnyhowException;
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

import '../features/ai/ai_service.dart';
import '../features/ai/ai_setup.dart';
import '../features/meetings/call_models.dart' show CaptionLine;
import '../features/meetings/live_captions.dart';
import '../src/rust/api/ai.dart' as rust;
import '../src/rust/api/core.dart' show Failure;
import '../platform/platform_info.dart' as os;
import '../features/search/search_index.dart';

AiProblem aiProblemFrom(Object e) => switch (e) {
  AiProblem() => e,
  Failure(:final message) => AiProblem(message),
  AnyhowException(:final message) => AiProblem(message.split('\n').first),
  _ => const AiProblem('The AI did not answer. Try again.'),
};

Stream<String> _clean(Stream<String> s) => s.transform(StreamTransformer<String, String>.fromHandlers(handleError: (e, st, sink) => sink.addError(aiProblemFrom(e), st)));

Future<T> _run<T>(Future<T> Function() f) async {
  try {
    return await f();
  } on Object catch (e) {
    throw aiProblemFrom(e);
  }
}

/// The real AI: any OpenAI-style service or a model on this computer,
/// called through the Rust core.
class RustAiService implements AiService {
  RustAiService({required this.modelName, required this.baseUrl, required this.local, required this.readKey, required this.me});

  @override
  final String modelName;
  final String baseUrl;
  @override
  final bool local;

  /// Reads the key from the vault when a call needs it. null for local models.
  final Future<String?> Function() readKey;

  /// My name as it shows in chats, so replies are written in my voice.
  final String me;

  Future<rust.AiSettings> _settings() async => rust.AiSettings(baseUrl: baseUrl, apiKey: await readKey(), model: modelName);

  static List<rust.Line> _lines(List<ChatLine> lines) => [for (final l in lines) rust.Line(sender: l.who, time: l.when, text: l.text)];

  @override
  Stream<String> ask(String question, {String about = '', List<ChatLine> lines = const [], List<AiTurn> history = const [], List<AiSource> sources = const []}) async* {
    final s = await _settings();
    yield* _clean(
      rust
          .aiAsk(
            settings: s,
            question: question,
            about: about,
            kind: 'chat',
            contextLines: _lines(lines),
            past: [for (final t in history) rust.Turn(mine: t.mine, text: t.text)],
            // What search found. The AI answers from these texts and names
            // each one it used by its number, like [2].
            sources: [for (final s in sources) rust.AskSource(number: s.number, title: s.title, kind: s.found.kind == FoundKind.doc ? 'doc' : 'chat', text: s.text)],
          )
          .quick,
    );
  }

  @override
  Stream<String> catchUp(List<ChatLine> lines) async* {
    final s = await _settings();
    yield* _clean(rust.aiCatchUp(settings: s, newLines: _lines(lines), maxPoints: 4).quick);
  }

  @override
  Future<List<String>> smartReplies(List<ChatLine> lines) => _run(() async => rust.aiSmartReplies(settings: await _settings(), recent: _lines(lines), me: me, count: 3));

  @override
  Future<String> translate(String text, {required String to}) => _run(() async => (await rust.aiTranslate(settings: await _settings(), text: text, toLanguage: to)).text);

  @override
  Future<List<String>> findTasks(List<ChatLine> lines) => _run(() async => [for (final t in await rust.aiFindTasks(settings: await _settings(), from: _lines(lines))) t.title]);

  /// Writes or rewrites text (chat, docs).
  Stream<String> write(String instruction, {String? draft, String? tone}) async* {
    final s = await _settings();
    yield* _clean(rust.aiWrite(settings: s, instruction: instruction, draft: draft, tone: tone).quick);
  }

  /// Answers about any text (a doc, a list of tasks).
  Stream<String> askAbout(String question, {required String title, required String kind, required String text, List<AiTurn> history = const []}) async* {
    final s = await _settings();
    yield* _clean(
      rust
          .aiAsk(
            settings: s,
            question: question,
            about: title,
            kind: kind,
            contextLines: const [],
            contextText: text,
            past: [for (final t in history) rust.Turn(mine: t.mine, text: t.text)],
            sources: const [],
          )
          .quick,
    );
  }

  /// Notes for a meeting, in the form `CallNotes.parse` reads.
  Future<String> meetingNotes(List<CaptionLine> said) => _run(() async {
    String two(int n) => n.toString().padLeft(2, '0');
    final n = await rust.aiMeetingNotes(
      settings: await _settings(),
      said: [for (final l in said) rust.Line(sender: l.speakerName, time: '${two(l.at.hour)}:${two(l.at.minute)}', text: l.text)],
    );
    return callNotesText(
      summary: n.summary,
      decisions: n.decisions,
      tasks: [for (final t in n.actionItems) (title: t.title, who: t.assignee, due: t.due)],
    );
  });
}

/// Setup checks. The tiny question that proves a key and a model goes through
/// the same Rust code as every later question.
class RustAiProbe extends HttpAiProbe {
  @override
  Future<void> tryModel(String baseUrl, String? key, String model) async {
    final rust.AiCheck check;
    try {
      check = await rust.aiCheck(settings: rust.AiSettings(baseUrl: baseUrl, apiKey: key, model: model));
    } on Object catch (e) {
      throw AiSetupProblem(aiProblemFrom(e).message);
    }
    if (!check.ok) throw AiSetupProblem(check.note);
  }
}

/// Reads text out loud with ElevenLabs and plays it.
class RustSpeaker implements Speaker {
  RustSpeaker({required this.readKey, required this.tempDir});
  final Future<String?> Function() readKey;
  final Directory tempDir;
  final _player = AudioPlayer();
  var _n = 0;

  @override
  Future<void> say(String text) => _run(() async {
    final key = await readKey();
    if (key == null || text.trim().isEmpty) return;
    await _player.stop();
    final out = p.join(tempDir.path, 'say-${_n++ % 4}.mp3');
    final path = await rust.voiceSpeak(
      settings: rust.VoiceSettings(apiKey: key),
      text: text,
      outPath: out,
    );
    await _player.play(DeviceFileSource(path));
  });

  @override
  Future<void> stop() => _player.stop();
}

/// Records the microphone and turns it into text with ElevenLabs.
class RustDictation implements Dictation {
  RustDictation({required this.readKey, required this.tempDir});
  final Future<String?> Function() readKey;
  final Directory tempDir;
  final _rec = AudioRecorder();

  String get _file => p.join(tempDir.path, 'dictation.wav');

  @override
  Future<void> start() async {
    if (!await _rec.hasPermission()) throw AiProblem('Wren may not use the microphone. Allow it in ${os.privacySettingsName}.');
    await _rec.start(const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1), path: _file);
  }

  @override
  Future<String> finish() => _run(() async {
    final path = await _rec.stop();
    final key = await readKey();
    if (path == null || key == null) return '';
    return (await rust.voiceHear(
      settings: rust.VoiceSettings(apiKey: key),
      audioPath: path,
    )).text;
  });

  @override
  Future<void> cancel() async {
    await _rec.cancel();
  }
}

/// Live speech to text by ElevenLabs, for the captions of a call.
class RustEars implements Ears {
  RustEars._(this._ears);
  final rust.LiveEars _ears;

  static Future<Ears> open(Future<String?> Function() readKey) => _run(() async {
    final key = await readKey();
    if (key == null) throw const AiProblem('Add a voice key in Settings.');
    return RustEars._(await rust.LiveEars.open(settings: rust.VoiceSettings(apiKey: key)));
  });

  @override
  late final Stream<({String text, bool done})> words = _ears.words().quick.map((w) => (text: w.text, done: w.done)).handleError((Object e) => throw aiProblemFrom(e));

  @override
  Future<void> hear(Uint8List pcm) => _run(() => _ears.hear(pcm: pcm));

  @override
  void close() => _ears.close();
}
