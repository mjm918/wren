// Stand-ins for the links tests: an AI that says what the test tells it to,
// a voice that only keeps what it was asked to say, and a chat server that
// keeps what was started on it.
import 'dart:math';

import 'package:wren/data/chat_repository.dart';
import 'package:wren/features/ai/ai_service.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/search/search_index.dart';

typedef Asked = ({String question, String about, List<ChatLine> lines});

class ScriptAi implements AiService {
  ScriptAi({
    this.answer = DemoAiService.answer,
    this.summary = DemoAiService.summary,
    this.modelName = 'Test model',
    this.local = true,
    this.fail = false,
  });

  /// What [ask] and [catchUp] write back.
  final String answer, summary;
  @override
  final String modelName;
  @override
  final bool local;

  /// The AI gives a problem and no text.
  final bool fail;

  final asked = <Asked>[];
  final summed = <List<ChatLine>>[];

  /// Text comes in pieces of three letters, so marks get cut in half.
  Stream<String> _pieces(String text) => fail
      ? Stream.error(const AiProblem('The model is off.'))
      : Stream.fromIterable([for (var i = 0; i < text.length; i += 3) text.substring(i, min(i + 3, text.length))]);

  @override
  Stream<String> ask(String question, {String about = '', List<ChatLine> lines = const [], List<AiTurn> history = const [], List<AiSource> sources = const []}) {
    asked.add((question: question, about: about, lines: lines));
    return _pieces(answer);
  }

  @override
  Stream<String> catchUp(List<ChatLine> lines) {
    summed.add(lines);
    return _pieces(summary);
  }

  @override
  Future<List<String>> smartReplies(List<ChatLine> lines) async => const [];

  @override
  Future<String> translate(String text, {required String to}) async => '[$to] $text';

  @override
  Future<List<String>> findTasks(List<ChatLine> lines) async => const [];
}

class TestSpeaker implements Speaker {
  final said = <String>[];
  int stops = 0;

  @override
  Future<void> say(String text) async => said.add(text);

  @override
  Future<void> stop() async => stops++;
}

/// The sample chats, and a note of every chat that was started or made.
class TestChats extends DemoChatRepository {
  TestChats({this.fail = false});

  /// Starting a chat does not work, like with no connection.
  final bool fail;
  final started = <String>[];
  final made = <(String, List<String>)>[];

  @override
  Future<String> startChat(String userId) async {
    if (fail) throw StateError('offline');
    started.add(userId);
    return userId;
  }

  @override
  Future<String> createChannel(String name, List<String> inviteUserIds) async {
    made.add((name, inviteUserIds));
    return 'new-${made.length}';
  }
}

/// A call server that lets nobody in.
class NoCalls implements CallConnector {
  @override
  Future<CallSession> join(CallTarget target, {bool mic = true, bool camera = false}) async =>
      throw const CallProblem('This team has no calls set up.');
}
