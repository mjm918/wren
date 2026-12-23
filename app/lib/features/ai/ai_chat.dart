import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models.dart';
import '../../state/app_state.dart';
import 'ai_service.dart';

/// Turns a conversation into plain lines for the AI.
/// With [newOnly], only what came after the "Catch up" mark.
List<ChatLine> chatLines(List<TimelineEntry> entries, {bool newOnly = false, int max = 80}) {
  var from = 0;
  if (newOnly) {
    final i = entries.indexWhere((e) => e is CatchUpEntry);
    if (i >= 0) from = i + 1;
  }
  final out = <ChatLine>[];
  for (final e in entries.skip(from)) {
    if (e is! MessageEntry) continue;
    final m = e.message;
    final text = m.text ?? m.voice?.transcript ?? (m.doc == null ? null : 'Shared the doc "${m.doc!.title}"');
    if (text == null || text.trim().isEmpty) continue;
    out.add(ChatLine(who: m.senderName, text: text, when: m.timeLabel, mine: m.mine));
  }
  return out.length > max ? out.sublist(out.length - max) : out;
}

class AiChatState {
  const AiChatState({this.turns = const [], this.busy = false, this.error});
  final List<AiTurn> turns;
  final bool busy;
  final String? error;
}

/// The talk with the AI about one chat.
class AiChatController extends Notifier<AiChatState> {
  AiChatController(this.chatId);
  final String chatId;
  StreamSubscription<String>? _sub;

  @override
  AiChatState build() {
    ref.onDispose(() => _sub?.cancel());
    return const AiChatState();
  }

  void ask(String question) {
    final q = question.trim();
    final ai = ref.read(aiServiceProvider);
    if (q.isEmpty || ai == null || state.busy) return;

    final history = state.turns;
    final chats = ref.read(chatsProvider).value ?? const <Chat>[];
    final chat = chats.where((c) => c.id == chatId).firstOrNull;
    final lines = chatLines(ref.read(timelineProvider(chatId)).value ?? const []);
    final buf = StringBuffer();

    state = AiChatState(turns: [...history, AiTurn(mine: true, text: q), const AiTurn(mine: false, text: '', done: false)], busy: true);

    void put({required bool done, String? error}) {
      if (!ref.mounted) return;
      final answer = AiTurn(mine: false, text: buf.toString(), done: done);
      final keep = done && buf.isEmpty ? <AiTurn>[] : [answer];
      state = AiChatState(turns: [...history, AiTurn(mine: true, text: q), ...keep], busy: !done, error: error);
    }

    _sub?.cancel();
    _sub = ai.ask(q, about: chat?.name ?? '', lines: lines, history: history).listen(
      (piece) {
        buf.write(piece);
        put(done: false);
      },
      onError: (Object e) => put(done: true, error: e is AiProblem ? e.message : 'The AI did not answer. Try again.'),
      onDone: () {
        put(done: true);
        final text = buf.toString();
        if (text.isNotEmpty && ref.read(voiceModeProvider)) ref.read(speakerProvider)?.say(spokenText(text));
      },
      cancelOnError: true,
    );
  }

  void stop() {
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
    _sub?.cancel();
    state = const AiChatState();
  }
}

final aiChatProvider = NotifierProvider.family<AiChatController, AiChatState, String>(AiChatController.new);

/// Speak answers out loud and take questions by voice.
final voiceModeProvider = value<bool>(false);

/// What the Ask AI panel answers from. False: the open chat. True:
/// everything the person can read, through search.
final aiEverythingProvider = value<bool>(false);

/// An answer without list marks and source notes, for reading out loud.
String spokenText(String answer) => [
      for (final b in parseAnswer(answer))
        switch (b) {
          AnswerText(:final text) => text,
          AnswerPoints(:final points) => points.map((p) => p.text).join(' '),
        },
    ].join(' ');

enum CatchUpStatus { idle, running, done, failed }

class CatchUpState {
  const CatchUpState({this.status = CatchUpStatus.idle, this.text = '', this.tasks = const [], this.error});
  final CatchUpStatus status;
  final String text;

  /// Things to do that the AI found in the new messages.
  final List<String> tasks;
  final String? error;

  /// The summary so far, one point per line.
  List<String> get points => [
        for (final l in text.split('\n'))
          if (l.trim().isNotEmpty) l.replaceFirst(RegExp(r'^\s*(?:\d+[.)]|[-*•])\s+'), '').replaceAll('**', '').trim(),
      ];
}

/// The "Catch up" summary of the new messages in one chat.
class CatchUpController extends Notifier<CatchUpState> {
  CatchUpController(this.chatId);
  final String chatId;
  StreamSubscription<String>? _sub;

  @override
  CatchUpState build() {
    ref.onDispose(() => _sub?.cancel());
    return const CatchUpState();
  }

  /// Starts by itself only when the model runs on this computer.
  /// A service on the internet gets the chat only after the person asks.
  void autoStart() {
    if (state.status == CatchUpStatus.idle && (ref.read(aiServiceProvider)?.local ?? false)) start();
  }

  void start() {
    final ai = ref.read(aiServiceProvider);
    if (ai == null) return;
    final lines = chatLines(ref.read(timelineProvider(chatId)).value ?? const [], newOnly: true);
    final buf = StringBuffer();
    state = const CatchUpState(status: CatchUpStatus.running);
    _sub?.cancel();
    _sub = ai.catchUp(lines).listen(
      (piece) {
        buf.write(piece);
        if (ref.mounted) state = CatchUpState(status: CatchUpStatus.running, text: buf.toString());
      },
      onError: (Object e) {
        if (ref.mounted) state = CatchUpState(status: CatchUpStatus.failed, text: buf.toString(), error: e is AiProblem ? e.message : 'The AI did not answer. Try again.');
      },
      onDone: () async {
        if (!ref.mounted) return;
        state = CatchUpState(status: CatchUpStatus.done, text: buf.toString());
        try {
          final tasks = await ai.findTasks(lines);
          if (ref.mounted && state.status == CatchUpStatus.done) state = CatchUpState(status: CatchUpStatus.done, text: buf.toString(), tasks: tasks);
        } on Object {
          // No tasks is fine. The summary is still there.
        }
      },
      cancelOnError: true,
    );
  }
}

final catchUpProvider = NotifierProvider.family<CatchUpController, CatchUpState, String>(CatchUpController.new);
