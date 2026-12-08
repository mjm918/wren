import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../data/models.dart';
import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../ai/ai_chat.dart';
import '../ai/ai_service.dart';
import 'bubbles.dart';

export '../ai/ai_chat.dart' show voiceModeProvider;

/// The floating Ask AI panel on the right. It talks about the open chat.
class AiPanel extends ConsumerStatefulWidget {
  const AiPanel({super.key, required this.onClose, this.chatId, this.floating = false});

  final VoidCallback onClose;
  final String? chatId;

  /// True when the window is too narrow and the panel sits over the chat.
  final bool floating;

  @override
  ConsumerState<AiPanel> createState() => _AiPanelState();
}

class _AiPanelState extends ConsumerState<AiPanel> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  bool _listening = false;
  String? _voiceError;

  String get _chatId => widget.chatId ?? '';

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _ask([String? text]) {
    final q = (text ?? _input.text).trim();
    if (q.isEmpty) return;
    _input.clear();
    ref.read(aiChatProvider(_chatId).notifier).ask(q);
    _focus.requestFocus();
  }

  Future<void> _talk() async {
    final mic = ref.read(dictationProvider);
    if (mic == null) return;
    try {
      if (!_listening) {
        setState(() {
          _listening = true;
          _voiceError = null;
        });
        await mic.start();
      } else {
        setState(() => _listening = false);
        final said = await mic.finish();
        if (mounted && said.trim().isNotEmpty) _ask(said);
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _listening = false;
          _voiceError = e is AiProblem ? e.message : 'The microphone did not work. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final ai = ref.watch(aiServiceProvider);
    final speaker = ref.watch(speakerProvider);
    final mic = ref.watch(dictationProvider);
    final hasVoice = speaker != null;
    final voice = ref.watch(voiceModeProvider) && hasVoice;
    final chat = (ref.watch(chatsProvider).value ?? const <Chat>[]).where((c) => c.id == _chatId).firstOrNull;
    final talk = ref.watch(aiChatProvider(_chatId));

    ref.listen(aiChatProvider(_chatId), (_, _) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    });

    return GlassPanel(
      solid: widget.floating,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 46,
            child: Padding(
              padding: const EdgeInsets.only(left: 14, right: 8),
              child: Row(
                children: [
                  Icon(LucideIcons.sparkle, size: 16, color: t.accentText),
                  const SizedBox(width: 8),
                  Expanded(child: Text('Ask AI', style: t.bodyStrong)),
                  Flexible(
                    child: WButton(
                      label: ai?.modelName ?? 'Not set up',
                      height: 24,
                      trailing: Icon(LucideIcons.chevronsUpDown, size: 11, color: t.t2),
                      onTap: () => ref.set(settingsOpenProvider, true),
                    ),
                  ),
                  const SizedBox(width: 4),
                  WIconButton(icon: LucideIcons.x, label: 'Close Ask AI', onTap: widget.onClose),
                ],
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (chat != null)
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('Looking at', style: t.caption),
                        TokenChip(label: chat.name, icon: chat.kind == ChatKind.channel ? LucideIcons.hash : LucideIcons.user),
                        if (talk.turns.isNotEmpty)
                          Pressable(
                            onTap: ref.read(aiChatProvider(_chatId).notifier).clear,
                            radius: 6,
                            label: 'Start over',
                            builder: (context, s) => Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                              child: Text('Start over', style: t.caption.copyWith(color: s.hovered ? t.tx : t.t2)),
                            ),
                          ),
                      ],
                    ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: ai == null
                        ? const _NotSetUp()
                        : talk.turns.isEmpty
                            ? _Ideas(onPick: _ask)
                            : ListView(
                                controller: _scroll,
                                padding: EdgeInsets.zero,
                                children: [
                                  for (final (i, turn) in talk.turns.indexed)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 12),
                                      child: turn.mine
                                          ? Align(
                                              alignment: Alignment.centerRight,
                                              child: Bubble(mine: true, child: Text(turn.text)).pop(origin: Alignment.bottomRight),
                                            )
                                          : _Answer(turn: turn, last: i == talk.turns.length - 1, sources: [if (chat != null) chat.name]),
                                    ),
                                  if (talk.error != null) Text(talk.error!, style: t.caption.copyWith(color: t.bad)),
                                ],
                              ),
                  ),
                  const SizedBox(height: 10),
                  WCard(
                    padding: const EdgeInsets.fromLTRB(9, 9, 12, 9),
                    child: Row(
                      children: [
                        const GlyphTile(icon: LucideIcons.mic, size: 34, strong: true),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Talk instead of typing', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(fontWeight: FontWeight.w500, height: 1.3)),
                              Text(
                                _voiceError ?? (hasVoice ? 'Voice by ElevenLabs' : 'Needs an ElevenLabs key'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.caption.copyWith(color: _voiceError == null ? null : t.bad),
                              ),
                            ],
                          ),
                        ),
                        if (hasVoice)
                          WSwitch(value: voice, label: 'Voice mode', onChanged: (v) => ref.set(voiceModeProvider, v))
                        else
                          WButton(label: 'Add key', onTap: () => ref.set(settingsOpenProvider, true)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  WField(
                    controller: _input,
                    focusNode: _focus,
                    hint: _listening ? 'Listening…' : (chat == null ? 'Ask anything' : 'Ask about this chat'),
                    onSubmitted: (_) => _ask(),
                    trailing: [
                      if (voice && mic != null) ...[
                        if (_listening) ...[Waveform(bars: 5, playing: true, height: 16, color: t.accentText), const SizedBox(width: 6)],
                        WIconButton(
                          icon: _listening ? LucideIcons.square : LucideIcons.mic,
                          label: _listening ? 'Stop and ask' : 'Ask by voice',
                          active: _listening,
                          onTap: _talk,
                        ),
                        const SizedBox(width: 2),
                      ] else if (voice) ...[
                        Waveform(bars: 5, playing: true, height: 16, color: t.accentText),
                        const SizedBox(width: 8),
                      ],
                      Pressable(
                        onTap: talk.busy ? ref.read(aiChatProvider(_chatId).notifier).stop : _ask,
                        radius: 8,
                        pressScale: .9,
                        label: talk.busy ? 'Stop' : 'Ask',
                        builder: (context, s) => AnimatedOpacity(
                          opacity: ai == null ? .4 : 1,
                          duration: WMotion.fast,
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: s.hovered ? Color.lerp(t.accent, Colors.white, .1) : t.accent,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(talk.busy ? LucideIcons.square : LucideIcons.arrowUp, size: talk.busy ? 12 : 16, color: Colors.white),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    ai == null || ai.local
                        ? 'AI only sees what you pick. With a model on this $deviceWord, nothing leaves it.'
                        : 'AI only sees what you pick. It goes to ${ai.modelName} with your own key.',
                    style: t.caption.copyWith(height: 1.4),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown before AI is connected. No fake answers.
class _NotSetUp extends ConsumerWidget {
  const _NotSetUp();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    return Align(
      alignment: Alignment.topCenter,
      child: WCard(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('AI is not set up yet', style: t.bodyStrong),
            const SizedBox(height: 4),
            Text(
              'Use a model on this $deviceWord, or any OpenAI-style service with your own key.',
              style: t.body.copyWith(color: t.t2, height: 1.4),
            ),
            const SizedBox(height: 12),
            WButton(label: 'Set up AI', primary: true, onTap: () => ref.set(settingsOpenProvider, true)),
          ],
        ),
      ).rise(),
    );
  }
}

class _Ideas extends StatelessWidget {
  const _Ideas({required this.onPick});
  final ValueChanged<String> onPick;

  static const _ideas = ['What did I miss?', 'What is still open?', 'Write a reply for me'];

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Align(
      alignment: Alignment.topLeft,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Try asking', style: t.caption),
          const SizedBox(height: 8),
          for (final (i, idea) in _ideas.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: WButton(label: idea, outlined: true, radius: 9, fontWeight: FontWeight.w400, onTap: () => onPick(idea)).rise(4 + i * 3),
            ),
        ],
      ),
    );
  }
}

/// One AI answer: text, numbered points, and what you can do with it.
class _Answer extends ConsumerStatefulWidget {
  const _Answer({required this.turn, required this.last, this.sources = const []});
  final AiTurn turn;
  final bool last;

  /// The names of what the AI was given to read, for its `[1]` marks.
  final List<String> sources;

  @override
  ConsumerState<_Answer> createState() => _AnswerState();
}

class _AnswerState extends ConsumerState<_Answer> {
  int? _added;
  bool _adding = false;

  Future<void> _makeTasks(List<String> titles) async {
    final sink = ref.read(aiTaskSinkProvider);
    if (sink == null || _adding) return;
    setState(() => _adding = true);
    try {
      await sink(titles);
      if (mounted) setState(() => _added = titles.length);
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final turn = widget.turn;
    if (turn.text.isEmpty) return const Align(alignment: Alignment.centerLeft, child: ShimmerText('Thinking…'));

    final blocks = parseAnswer(turn.text, sources: widget.sources);
    final points = pointsOf(turn.text);
    final speaker = ref.watch(speakerProvider);
    final canTask = ref.watch(aiTaskSinkProvider) != null && points.isNotEmpty;
    final live = !turn.done;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, b) in blocks.indexed)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
            child: switch (b) {
              AnswerText(:final text) => Text.rich(
                  TextSpan(
                    style: t.body.copyWith(height: 1.4),
                    children: [
                      TextSpan(text: text),
                      if (live && i == blocks.length - 1) const WidgetSpan(alignment: PlaceholderAlignment.middle, child: BlinkCaret()),
                    ],
                  ),
                ),
              AnswerPoints(points: final ps) => WCard(
                  child: Column(
                    children: [
                      for (final (n, p) in ps.indexed) ...[
                        if (n > 0) const Hairline(indent: 30),
                        _Point(n: n + 1, text: p.text, source: p.source, caret: live && i == blocks.length - 1 && n == ps.length - 1),
                      ],
                    ],
                  ),
                ),
            },
          ),
        if (turn.done && widget.last && (canTask || speaker != null)) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (canTask)
                _added != null
                    ? WButton(label: _added == 1 ? 'Added 1 task' : 'Added $_added tasks', icon: LucideIcons.check)
                    : WButton(label: points.length == 1 ? 'Make 1 task' : 'Make ${points.length} tasks', onTap: () => _makeTasks(points)),
              if (speaker != null) WButton(label: 'Read aloud', icon: LucideIcons.volume2, onTap: () => speaker.say(spokenText(turn.text))),
            ],
          ).rise(3),
        ],
      ],
    );
  }
}

class _Point extends StatelessWidget {
  const _Point({required this.n, required this.text, this.source, this.caret = false});
  final int n;
  final String text;
  final String? source;
  final bool caret;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Text('$n', style: t.captionStrong)),
          const SizedBox(width: 10),
          Expanded(
            child: Text.rich(
              TextSpan(
                style: t.body,
                children: [
                  TextSpan(text: source == null ? text : '$text '),
                  if (source != null) TextSpan(text: source, style: TextStyle(color: t.accentText)),
                  if (caret) const WidgetSpan(alignment: PlaceholderAlignment.middle, child: BlinkCaret()),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
