import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/tokens.dart';
import '../../widgets/motion.dart';
import '../../widgets/surfaces.dart';
import '../ai/ai_chat.dart';
import '../ai/ai_service.dart';
import '../ai/answer_blocks.dart';
import 'found_row.dart';
import 'search_index.dart';
import 'search_words.dart';

/// What the person reads when search found nothing for a question. The AI
/// is not asked then: it would only guess.
const nothingFoundForQuestion = 'Nothing about this was found in your chats and docs.';

/// A talk with the AI about everything the person can read.
///
/// For each question, search first gets the pieces that fit it. The AI
/// answers from those and names the ones it used. There is one talk for each
/// place that has one: the Ask AI panel and the search window.
class AskEverythingController extends Notifier<AiChatState> {
  AskEverythingController(this.place);
  final String place;
  StreamSubscription<String>? _sub;
  int _round = 0;

  @override
  AiChatState build() {
    ref.onDispose(() => _sub?.cancel());
    return const AiChatState();
  }

  /// With [within] the answer comes from what that search may find: its
  /// chats and docs, people, time and kind. A found chat message is read
  /// with the lines around it. (The text of [within] is not used.)
  Future<void> ask(String question, {SearchQuery? within}) async {
    final q = question.trim();
    final ai = ref.read(aiServiceProvider);
    final index = ref.read(searchIndexProvider);
    if (q.isEmpty || ai == null || index == null || state.busy) return;

    final history = state.turns;
    final mine = AiTurn(mine: true, text: q);
    final round = ++_round;
    state = AiChatState(turns: [...history, mine, const AiTurn(mine: false, text: '', done: false)], busy: true);

    final List<AiSource> sources;
    try {
      sources = await index.sourcesFor(
        SearchQuery(
          q,
          kinds: within?.kinds ?? const {},
          sourceIds: within?.sourceIds ?? const [],
          personIds: within?.personIds ?? const [],
          from: within?.from,
          to: within?.to,
        ),
      );
    } on Object {
      if (ref.mounted && round == _round) state = AiChatState(turns: [...history, mine], error: 'Search did not work. Try again.');
      return;
    }
    // Stopped or cleared while search was looking.
    if (!ref.mounted || round != _round) return;
    if (sources.isEmpty) {
      state = AiChatState(turns: [...history, mine, const AiTurn(mine: false, text: nothingFoundForQuestion, note: true)]);
      return;
    }

    final buf = StringBuffer();
    void put({required bool done, String? error}) {
      if (!ref.mounted || round != _round) return;
      final text = buf.toString();
      final answer = AiTurn(mine: false, text: text, done: done, sources: done ? sourcesUsed(text, sources) : const []);
      state = AiChatState(turns: [...history, mine, if (!done || text.isNotEmpty) answer], busy: !done, error: error);
    }

    _sub?.cancel();
    _sub = ai
        .ask(
          q,
          about: 'Your chats and docs',
          sources: sources,
          // Earlier turns go along as plain text. A line Wren wrote is not one.
          history: [
            for (final t in history)
              if (!t.note) AiTurn(mine: t.mine, text: withoutMarks(t.text)),
          ],
        )
        .listen(
          (piece) {
            buf.write(piece);
            put(done: false);
          },
          onError: (Object e) => put(done: true, error: e is AiProblem ? e.message : 'The AI did not answer. Try again.'),
          onDone: () {
            put(done: true);
            final text = withoutMarks(buf.toString());
            if (round == _round && ref.mounted && text.isNotEmpty && ref.read(voiceModeProvider)) ref.read(speakerProvider)?.say(spokenText(text));
          },
          cancelOnError: true,
        );
  }

  void stop() {
    _round++;
    _sub?.cancel();
    if (!state.busy) return;
    final turns = [...state.turns];
    if (turns.isNotEmpty && !turns.last.mine) {
      final last = turns.removeLast();
      if (last.text.isNotEmpty) turns.add(AiTurn(mine: false, text: last.text));
    }
    state = AiChatState(turns: turns);
  }

  void clear() {
    _round++;
    _sub?.cancel();
    state = const AiChatState();
  }

  /// For a screen that closes: it may not change state while it goes away.
  void clearLater() => Future.microtask(() {
        if (ref.mounted) clear();
      });
}

final askEverythingProvider = NotifierProvider.family<AskEverythingController, AiChatState, String>(AskEverythingController.new);

/// One answer from everything: the written answer, and under it the sources
/// the answer used, as rows to click. The marks like `[2]` the AI writes are
/// never shown.
class EverythingAnswer extends StatelessWidget {
  const EverythingAnswer({super.key, required this.turn, required this.onOpen, this.opening});
  final AiTurn turn;
  final ValueChanged<Found> onOpen;

  /// The id of the source that is being opened right now.
  final String? opening;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    if (turn.note) return Text(turn.text, style: t.body.copyWith(color: t.t2, height: 1.4));
    final text = withoutMarks(turn.text);
    if (text.trim().isEmpty) {
      return const Align(alignment: Alignment.centerLeft, child: ShimmerText('Looking through your chats and docs…'));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnswerBlocks(blocks: parseAnswer(text), live: !turn.done),
        if (turn.sources.isNotEmpty) ...[
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 5),
            child: Text('Based on', style: t.captionStrong),
          ),
          WCard(
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final s in turn.sources) FoundRow(found: s.found, busy: opening == s.found.id, onTap: () => onOpen(s.found)),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}
