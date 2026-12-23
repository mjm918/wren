// Sample AI for tests and screenshots: fixed answers, no network.
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:wren/features/ai/ai_chat.dart';
import 'package:wren/features/ai/ai_service.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/features/search/search_index.dart';

class QuietSpeaker implements Speaker {
  final said = <String>[];
  @override
  Future<void> say(String text) async => said.add(text);
  @override
  Future<void> stop() async {}
}

/// Counts what the app sends to the AI, to prove nothing goes out unasked.
class CountingAi extends DemoAiService {
  CountingAi({super.modelName, super.local});
  int asks = 0, catchUps = 0, replies = 0;

  @override
  Stream<String> ask(String question, {String about = '', List<ChatLine> lines = const [], List<AiTurn> history = const [], List<AiSource> sources = const []}) {
    asks++;
    return super.ask(question, about: about, lines: lines, history: history, sources: sources);
  }

  @override
  Stream<String> catchUp(List<ChatLine> lines) {
    catchUps++;
    return super.catchUp(lines);
  }

  @override
  Future<List<String>> smartReplies(List<ChatLine> lines) {
    replies++;
    return super.smartReplies(lines);
  }
}

/// AI and voice both set up, like on the design canvas.
List<Override> demoAi({AiService? ai, Speaker? speaker, List<List<String>>? madeTasks, bool voiceMode = true}) => [
      aiServiceProvider.overrideWithValue(ai ?? DemoAiService()),
      speakerProvider.overrideWithValue(speaker ?? QuietSpeaker()),
      aiTaskSinkProvider.overrideWithValue((titles) async => madeTasks?.add(titles)),
      voiceModeProvider.overrideWith(() => Val(voiceMode)),
    ];

/// Stands in for the network checks during AI setup.
class FakeProbe implements AiProbe {
  FakeProbe({this.local});
  final LocalModel? local;

  static const llama = LocalModel(name: 'Llama 3.2', baseUrl: 'http://127.0.0.1:11434/v1');

  @override
  Future<LocalModel?> findLocal() async => local;

  @override
  Future<List<String>> listModels(String baseUrl, String? key) async {
    if (key != 'good-key') throw const AiSetupProblem('The service said the key is wrong.');
    return ['big-model', 'small-model'];
  }

  @override
  Future<void> checkVoiceKey(String key) async {
    if (key != 'good-voice') throw const AiSetupProblem('ElevenLabs said the key is wrong.');
  }

  @override
  Future<void> tryModel(String baseUrl, String? key, String model) async {}
}
