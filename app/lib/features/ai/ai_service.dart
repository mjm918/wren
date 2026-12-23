import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../search/search_index.dart';

/// One chat message in plain words, as the AI gets it.
class ChatLine {
  const ChatLine({required this.who, required this.text, this.when = '', this.mine = false});
  final String who;
  final String text;
  final String when;
  final bool mine;
}

/// One turn of a talk with the AI.
class AiTurn {
  const AiTurn({required this.mine, required this.text, this.done = true, this.sources = const [], this.note = false});
  final bool mine;
  final String text;

  /// False while the answer is still coming in.
  final bool done;

  /// For an answer from everything the person can read: the sources the
  /// answer names, in the order it names them. The text itself is kept as
  /// the AI wrote it, with marks like `[2]`.
  final List<AiSource> sources;

  /// True for a line Wren wrote itself, like "nothing was found". The AI
  /// was not asked.
  final bool note;
}

/// A problem the person can read.
class AiProblem implements Exception {
  const AiProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The AI the person connected. The real one talks to the Rust core, which
/// calls any OpenAI-style service or a model on this computer.
abstract class AiService {
  /// Shown in the app, like "Llama 3.2".
  String get modelName;

  /// True when the model runs on this computer, so nothing leaves it.
  bool get local;

  /// Answers a question. The answer comes in small pieces.
  /// [about] names what the AI is looking at. [lines] is the chat it may read.
  /// [sources] is what search found for the question, best first: with
  /// them the AI answers from those texts and names the ones it used by
  /// their number in square brackets, like `[2]`.
  Stream<String> ask(String question, {String about = '', List<ChatLine> lines = const [], List<AiTurn> history = const [], List<AiSource> sources = const []});

  /// A short summary of [lines], one point per line, in small pieces.
  Stream<String> catchUp(List<ChatLine> lines);

  /// Up to three short replies the person could send next.
  Future<List<String>> smartReplies(List<ChatLine> lines);

  Future<String> translate(String text, {required String to});

  /// The things someone has to do, found in [lines]. Short task titles.
  Future<List<String>> findTasks(List<ChatLine> lines);
}

/// Reads text out loud (ElevenLabs).
abstract class Speaker {
  Future<void> say(String text);
  Future<void> stop();
}

/// Turns what the person says into text (microphone, then ElevenLabs).
abstract class Dictation {
  Future<void> start();

  /// Stops recording and returns what was said.
  Future<String> finish();
  Future<void> cancel();
}

/// null means AI is not set up. The app then says so instead of faking it.
final aiServiceProvider = Provider<AiService?>((ref) => null);

/// null means there is no voice key.
final speakerProvider = Provider<Speaker?>((ref) => null);
final dictationProvider = Provider<Dictation?>((ref) => null);

/// Turns AI points into tasks. null hides the "Make tasks" buttons.
final aiTaskSinkProvider = Provider<Future<void> Function(List<String> titles)?>((ref) => null);

/// Sample AI with fixed answers. Used by tests, screenshots and "look around".
class DemoAiService implements AiService {
  DemoAiService({this.modelName = 'Llama 3.2', this.local = true, this.wordDelay = const Duration(milliseconds: 45), this.thinkDelay = const Duration(milliseconds: 500)});

  @override
  final String modelName;
  @override
  final bool local;
  final Duration wordDelay;
  final Duration thinkDelay;

  static const answer = 'Two things are still open.\n'
      '1. The yearly price needs a second look. [Daniel, 10:33]\n'
      '2. Ravi left two comments on the doc. [Pricing page]';

  static const summary = 'Mei finished the pricing page draft and asked for a numbers check.\n'
      'Daniel says the numbers match. Only the yearly price needs a second look.\n'
      'You agreed to ship on Thursday.';

  static const replies = ['Sounds good', 'I will check the yearly price', 'Can we talk at 11?'];
  static const tasks = ['Check the yearly price', 'Fix the two comments on the pricing page'];

  Stream<String> _words(String text) async* {
    await Future<void>.delayed(thinkDelay);
    final parts = RegExp(r'\S+\s*').allMatches(text).map((m) => m.group(0)!);
    for (final p in parts) {
      await Future<void>.delayed(wordDelay);
      yield p;
    }
  }

  /// What the sample AI says when it was given [sources] to read: one
  /// point for each of the first two, each with the mark of its source.
  static String answerFrom(List<AiSource> sources) => [
        'Here is what I found.',
        for (final (i, s) in sources.take(2).indexed) '${i + 1}. ${_said(s)} [${s.number}]',
      ].join('\n');

  /// The found words of a source as a plain line.
  static String _said(AiSource s) {
    final line = s.found.line.replaceAll('…', '').replaceAll(RegExp(r'\s+'), ' ').trim();
    return line.isEmpty ? s.title : line;
  }

  @override
  Stream<String> ask(String question, {String about = '', List<ChatLine> lines = const [], List<AiTurn> history = const [], List<AiSource> sources = const []}) =>
      _words(sources.isEmpty ? answer : answerFrom(sources));

  @override
  Stream<String> catchUp(List<ChatLine> lines) => _words(summary);

  @override
  Future<List<String>> smartReplies(List<ChatLine> lines) async => replies;

  @override
  Future<String> translate(String text, {required String to}) async => text;

  @override
  Future<List<String>> findTasks(List<ChatLine> lines) async => tasks;
}

/// A piece of an AI answer, ready to draw.
sealed class AnswerBlock {
  const AnswerBlock();
}

class AnswerText extends AnswerBlock {
  const AnswerText(this.text);
  final String text;
}

class AnswerPoint {
  const AnswerPoint(this.text, [this.source]);
  final String text;

  /// Where the point comes from, like "Daniel, 10:33".
  final String? source;
}

class AnswerPoints extends AnswerBlock {
  const AnswerPoints(this.points);
  final List<AnswerPoint> points;
}

final _item = RegExp(r'^\s*(?:\d+[.)]|[-*•])\s+(.*)$');
final _source = RegExp(r'^(.*?)\s*\[([^\[\]]{1,60})\]\s*$');

String _plain(String s) => s.replaceAll('**', '').replaceAll('__', '').replaceAll('`', '').trim();

final _cite = RegExp(r'\s*\[(\d{1,2})\]');

/// Splits an answer into plain text and lists of points.
///
/// A point may end with its source in square brackets. The AI also marks
/// where a fact comes from with a number like `[1]`: that is the place in
/// [sources] (the names of what it was given to read). Those marks are taken
/// out of the text; on a point the name is shown as its source.
List<AnswerBlock> parseAnswer(String text, {List<String> sources = const []}) {
  final out = <AnswerBlock>[];
  var points = <AnswerPoint>[];
  final para = StringBuffer();

  void closePara() {
    final p = _plain(para.toString().replaceAll(_cite, ''));
    if (p.isNotEmpty) out.add(AnswerText(p));
    para.clear();
  }

  void closePoints() {
    if (points.isNotEmpty) out.add(AnswerPoints(points));
    points = [];
  }

  for (final line in text.split('\n')) {
    final m = _item.firstMatch(line);
    if (m != null) {
      closePara();
      var body = m.group(1)!;
      String? from;
      final cites = _cite.allMatches(body).toList();
      if (cites.isNotEmpty) {
        final n = int.parse(cites.first.group(1)!);
        if (n >= 1 && n <= sources.length) from = sources[n - 1];
        body = body.replaceAll(_cite, '');
      }
      final s = _source.firstMatch(body);
      points.add(s == null ? AnswerPoint(_plain(body), from) : AnswerPoint(_plain(s.group(1)!), s.group(2)!.trim()));
    } else if (line.trim().isEmpty) {
      closePara();
      closePoints();
    } else {
      closePoints();
      if (para.isNotEmpty) para.write(' ');
      para.write(line.trim());
    }
  }
  closePara();
  closePoints();
  return out;
}

/// The point texts of an answer, for "Make tasks".
List<String> pointsOf(String text) => [
      for (final b in parseAnswer(text))
        if (b is AnswerPoints)
          for (final p in b.points) p.text,
    ];
