import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../data/models.dart';
import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../../widgets/toast.dart';
import '../ai/ai_chat.dart';
import '../ai/ai_service.dart';
import 'bubbles.dart';
import 'chat_media.dart';

class Conversation extends ConsumerStatefulWidget {
  const Conversation({super.key, required this.chatId, required this.aiOpen, required this.onToggleAi});
  final String chatId;
  final bool aiOpen;
  final VoidCallback onToggleAi;

  @override
  ConsumerState<Conversation> createState() => _ConversationState();
}

class _ConversationState extends ConsumerState<Conversation> {
  final _draft = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _seen = <String>{};
  final _rows = _BuiltRows();
  bool _first = true;

  /// A message to scroll to (a search result), until it is on the screen.
  String? _jumpTo;

  /// The message that is marked right now.
  String? _marked;
  Timer? _jumpOff, _markOff;

  Timer? _typingOff;
  Timer? _noticeOff;
  Timer? _recTick;
  bool _typing = false;
  bool _loadingOlder = false;
  bool _noOlder = false;
  bool _recording = false;
  int _recSeconds = 0;
  String? _lastRead;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _draft.addListener(_onDraft);
    _scroll.addListener(_onScroll);
    // Seeing a chat marks it read, now and whenever something new comes in.
    ref.listenManual(timelineProvider(widget.chatId), (_, next) {
      final last = (next.value ?? const <TimelineEntry>[]).whereType<MessageEntry>().lastOrNull?.message.id;
      if (last != null && last != _lastRead) {
        _lastRead = last;
        ref.read(chatRepositoryProvider).markRead(widget.chatId).ignore();
      }
      // Older messages came in: the one to jump to may be among them now.
      if (_jumpTo != null) _showSoon();
    }, fireImmediately: true);
    ref.listenManual(chatJumpProvider, (_, jump) => _onJump(jump), fireImmediately: true);
  }

  // ---- jumping to one message ----------------------------------------------

  void _onJump(ChatJump? jump) {
    if (jump == null || jump.chatId != widget.chatId) return;
    // Taken. After this frame, so no provider changes while widgets build.
    Future.microtask(() {
      if (mounted && identical(ref.read(chatJumpProvider), jump)) ref.set(chatJumpProvider, null);
    });
    _jumpTo = jump.messageId;
    _jumpOff?.cancel();
    _jumpOff = Timer(const Duration(seconds: 6), () {
      if (!mounted || _jumpTo == null) return;
      _jumpTo = null;
      ref.toast('This message is gone.', bad: true);
    });
    _showSoon();
  }

  void _showSoon() => WidgetsBinding.instance.addPostFrameCallback((_) => _showMessage());

  int _indexOf(String messageId) =>
      (ref.read(timelineProvider(widget.chatId)).value ?? const <TimelineEntry>[]).indexWhere((e) => e is MessageEntry && e.message.id == messageId);

  /// Scrolls until the message is on the screen, then marks it for a moment.
  /// The list only builds the rows near the screen, so it may take a few
  /// steps of one screen each to get there.
  Future<void> _showMessage() async {
    for (var step = 0; step < 60; step++) {
      final wanted = _jumpTo;
      if (!mounted || wanted == null || !_scroll.hasClients) return;
      // My own message may be shown under the id it had while it was sent.
      final id = ref.read(chatRepositoryProvider).shownId(wanted);
      final at = _indexOf(id);
      // Not in the chat yet. This runs again when more messages come in.
      if (at < 0) return;
      final row = _rows.rowOf(id);
      if (row != null) {
        _jumpTo = null;
        _jumpOff?.cancel();
        await _scroll.position.ensureVisible(row, alignment: .5);
        if (!mounted) return;
        setState(() => _marked = id);
        _markOff?.cancel();
        _markOff = Timer(const Duration(milliseconds: 1600), () {
          if (mounted) setState(() => _marked = null);
        });
        return;
      }
      final built = _rows.oldest;
      final p = _scroll.position;
      // The newest message is at offset 0. Older ones are further along.
      final older = built == null || at < built;
      final next = (p.pixels + (older ? 1 : -1) * p.viewportDimension * .9).clamp(p.minScrollExtent, p.maxScrollExtent);
      if (next == p.pixels) return;
      _scroll.jumpTo(next);
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  @override
  void dispose() {
    _typingOff?.cancel();
    _noticeOff?.cancel();
    _recTick?.cancel();
    _jumpOff?.cancel();
    _markOff?.cancel();
    if (_recording) ref.read(voiceRecorderProvider)?.cancel().ignore();
    _draft.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _say(String text) {
    _noticeOff?.cancel();
    setState(() => _notice = text);
    _noticeOff = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  /// Tells the others I am typing, and stops a few seconds after I stop.
  void _onDraft() {
    final has = _draft.text.trim().isNotEmpty;
    _typingOff?.cancel();
    if (!has) {
      _stopTyping();
      return;
    }
    if (!_typing) {
      _typing = true;
      ref.read(chatRepositoryProvider).setTyping(widget.chatId, true).ignore();
    }
    _typingOff = Timer(const Duration(seconds: 5), _stopTyping);
  }

  void _stopTyping() {
    if (!_typing) return;
    _typing = false;
    ref.read(chatRepositoryProvider).setTyping(widget.chatId, false).ignore();
  }

  /// Near the top of the chat: get older messages.
  Future<void> _onScroll() async {
    if (_loadingOlder || _noOlder || !_scroll.hasClients || _scroll.position.extentAfter > 240) return;
    _loadingOlder = true;
    try {
      final more = await ref.read(chatRepositoryProvider).loadOlder(widget.chatId);
      if (!more) _noOlder = true;
    } on Object {
      // Try again on the next scroll.
    }
    _loadingOlder = false;
  }

  void _send() {
    final text = _draft.text.trim();
    if (text.isEmpty) return;
    _draft.clear();
    ref.read(chatRepositoryProvider).sendText(widget.chatId, text).catchError((Object _) {
      if (mounted) _say('The message was not sent. Check your connection.');
    });
    _focus.requestFocus();
  }

  Future<void> _sendFile() async {
    try {
      final path = await ref.read(pickFileProvider)();
      if (path == null) return;
      await ref.read(chatRepositoryProvider).sendFile(widget.chatId, path);
    } on Object {
      if (mounted) _say('The file was not sent. Try again.');
    }
  }

  Future<void> _startRecording() async {
    final rec = ref.read(voiceRecorderProvider);
    if (rec == null || _recording) return;
    try {
      await rec.start();
    } on Object catch (e) {
      if (mounted) _say(e is MediaProblem ? e.message : 'Could not start recording.');
      return;
    }
    if (!mounted) return;
    setState(() {
      _recording = true;
      _recSeconds = 0;
    });
    _recTick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() => _recSeconds++));
  }

  Future<void> _endRecording({required bool send}) async {
    final rec = ref.read(voiceRecorderProvider);
    _recTick?.cancel();
    setState(() => _recording = false);
    if (rec == null) return;
    try {
      if (!send) {
        await rec.cancel();
        return;
      }
      final r = await rec.stop();
      if (r == null || r.durationMs < 600) return;
      await ref.read(chatRepositoryProvider).sendVoice(widget.chatId, r.path, durationMs: r.durationMs, waveform: r.waveform);
    } on Object {
      if (mounted) _say('The voice message was not sent. Try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final chat = chats.where((c) => c.id == widget.chatId).firstOrNull;
    final entries = ref.watch(timelineProvider(widget.chatId)).value ?? const <TimelineEntry>[];
    final aiOpen = widget.aiOpen;
    final startCall = ref.watch(chatCallProvider);
    final first = _first;
    if (entries.isNotEmpty) _first = false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragToMoveArea(
          child: SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.only(left: 20, right: 12),
              child: Row(
                children: [
                  if (chat == null)
                    const SizedBox(width: 30)
                  else if (chat.kind == ChatKind.channel)
                    const GlyphTile(icon: WIcons.hash, size: 30, iconSize: 16)
                  else
                    Avatar(name: chat.name, size: 30, ai: chat.kind == ChatKind.ai),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(chat?.name ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title),
                        Row(
                          children: [
                            Icon(WIcons.lock, size: 11, color: t.t2),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(chat != null && chat.members > 0 ? '${chat.members} people, encrypted' : 'Encrypted', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (chat != null && chat.kind != ChatKind.ai) ...[
                    WIconButton(icon: WIcons.phone, label: 'Start a voice call', onTap: startCall == null ? null : () => startCall(chat, camera: false)),
                    WIconButton(icon: WIcons.video, label: 'Start a video call', onTap: startCall == null ? null : () => startCall(chat, camera: true)),
                  ],
                  const SizedBox(width: 4),
                  WButton(label: 'Ask AI', icon: WIcons.sparkle, primary: aiOpen, onTap: widget.onToggleAi),
                ],
              ),
            ),
          ),
        ),
        const Hairline(),
        Expanded(
          child: entries.isEmpty
              ? Center(
                  child: Text('No messages yet. Say hello.', style: t.body.copyWith(color: t.t2)),
                )
              : ListView.builder(
                  controller: _scroll,
                  reverse: true,
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
                  itemCount: entries.length,
                  itemBuilder: (context, i) {
                    final index = entries.length - 1 - i;
                    final e = entries[index];
                    return _BuiltRow(
                      rows: _rows,
                      index: index,
                      messageId: e is MessageEntry ? e.message.id : null,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: switch (e) {
                          DayEntry(:final label) => Center(child: Text(label, style: t.captionStrong)),
                          CatchUpEntry() => CatchUpCard(chatId: widget.chatId, entry: e),
                          MessageEntry(:final message) => MessageMark(
                            on: message.id == _marked,
                            child: MessageView(
                              key: ValueKey(message.id),
                              message: message,
                              // Only a message that has just come in pops. What was in the chat when
                              // it opened, and older ones met while scrolling up, are simply there.
                              animate: _seen.add(message.id) && !first && index >= entries.length - 2,
                              onThumb: message.mine ? null : () => ref.read(chatRepositoryProvider).toggleThumb(widget.chatId, message.id).ignore(),
                            ),
                          ),
                          TypingEntry(:final senderName) => TypingView(name: senderName),
                        },
                      ),
                    );
                  },
                ),
        ),
        SmartReplies(
          chatId: widget.chatId,
          onPick: (r) {
            _draft.text = r;
            _draft.selection = TextSelection.collapsed(offset: r.length);
            _focus.requestFocus();
          },
        ),
        if (_notice != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
            child: Text(_notice!, style: t.caption.copyWith(color: t.bad)),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 16, 14),
          child: Row(
            children: [
              WIconButton(icon: WIcons.plus, label: 'Add a file', size: 32, iconSize: 18, onTap: _recording ? null : _sendFile),
              const SizedBox(width: 8),
              if (_recording)
                Expanded(
                  child: _RecordingBar(seconds: _recSeconds, onCancel: () => _endRecording(send: false), onSend: () => _endRecording(send: true)),
                )
              else
                Expanded(
                  child: WField(
                    controller: _draft,
                    focusNode: _focus,
                    hint: 'Message ${chat?.name ?? ''}',
                    onSubmitted: (_) => _send(),
                    trailing: [
                      WIconButton(icon: WIcons.mic, label: 'Record a voice message', onTap: ref.watch(voiceRecorderProvider) == null ? null : _startRecording),
                      const SizedBox(width: 2),
                      Pressable(
                        onTap: _send,
                        radius: 8,
                        pressScale: .9,
                        label: 'Send',
                        builder: (context, s) => Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(color: s.hovered ? Color.lerp(t.accent, Colors.white, .1) : t.accent, borderRadius: BorderRadius.circular(8)),
                          child: const Icon(WIcons.arrowUp, size: 16, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The rows of the chat that are built right now. The list builds only the
/// ones near the screen.
class _BuiltRows {
  final _built = <_BuiltRowState>{};

  /// The row of a message, if it is built.
  RenderObject? rowOf(String messageId) => _built.where((r) => r.widget.messageId == messageId).firstOrNull?.context.findRenderObject();

  /// The place in the chat of the oldest row that is built.
  int? get oldest => _built.isEmpty ? null : _built.map((r) => r.widget.index).reduce((a, b) => a < b ? a : b);
}

class _BuiltRow extends StatefulWidget {
  const _BuiltRow({required this.rows, required this.index, required this.messageId, required this.child});
  final _BuiltRows rows;

  /// Its place in the chat, counted from the oldest entry.
  final int index;
  final String? messageId;
  final Widget child;

  @override
  State<_BuiltRow> createState() => _BuiltRowState();
}

class _BuiltRowState extends State<_BuiltRow> {
  @override
  void initState() {
    super.initState();
    widget.rows._built.add(this);
  }

  @override
  void dispose() {
    widget.rows._built.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A soft band behind a message that was just jumped to. It is there at
/// once and fades away when [on] goes off.
class MessageMark extends StatelessWidget {
  const MessageMark({super.key, required this.on, required this.child});
  final bool on;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: -8,
          right: -8,
          top: -5,
          bottom: -5,
          child: IgnorePointer(
            child: AnimatedContainer(
              duration: on ? Duration.zero : const Duration(milliseconds: 500),
              curve: Curves.easeOut,
              decoration: BoxDecoration(color: t.accent.withValues(alpha: on ? (t.dark ? .26 : .13) : 0), borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// Shown in place of the message box while a voice message is recorded.
class _RecordingBar extends StatelessWidget {
  const _RecordingBar({required this.seconds, required this.onCancel, required this.onSend});
  final int seconds;
  final VoidCallback onCancel, onSend;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      height: 36,
      padding: const EdgeInsets.only(left: 12, right: 4),
      decoration: BoxDecoration(color: t.f2, borderRadius: BorderRadius.circular(11)),
      child: Row(
        children: [
          PulseDot(color: t.bad),
          const SizedBox(width: 9),
          Text('Recording ${clock(seconds)}', style: t.body),
          const SizedBox(width: 12),
          Expanded(child: Waveform(playing: true, bars: 40, color: t.t3)),
          const SizedBox(width: 8),
          WIconButton(icon: WIcons.x, label: 'Throw the recording away', onTap: onCancel),
          const SizedBox(width: 2),
          Pressable(
            onTap: onSend,
            radius: 8,
            pressScale: .9,
            label: 'Send voice message',
            builder: (context, s) => Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(color: s.hovered ? Color.lerp(t.accent, Colors.white, .1) : t.accent, borderRadius: BorderRadius.circular(8)),
              child: const Icon(WIcons.arrowUp, size: 16, color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }
}

/// Short replies the AI suggests for the last message.
///
/// A model on this computer suggests by itself. A service on the internet
/// only gets the chat after the person asks for suggestions.
class SmartReplies extends ConsumerStatefulWidget {
  const SmartReplies({super.key, required this.chatId, required this.onPick});
  final String chatId;
  final ValueChanged<String> onPick;

  @override
  ConsumerState<SmartReplies> createState() => _SmartRepliesState();
}

class _SmartRepliesState extends ConsumerState<SmartReplies> {
  String? _forId;
  List<String> _replies = const [];
  bool _loading = false;

  Future<void> _load(String id) async {
    final ai = ref.read(aiServiceProvider);
    if (ai == null || _loading) return;
    setState(() {
      _loading = true;
      _forId = id;
    });
    try {
      final lines = chatLines(ref.read(timelineProvider(widget.chatId)).value ?? const [], max: 20);
      final replies = await ai.smartReplies(lines);
      if (mounted && _forId == id) setState(() => _replies = replies.take(3).toList());
    } on Object {
      if (mounted) setState(() => _replies = const []);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final ai = ref.watch(aiServiceProvider);
    final entries = ref.watch(timelineProvider(widget.chatId)).value ?? const <TimelineEntry>[];
    final last = entries.whereType<MessageEntry>().lastOrNull?.message;
    // Nothing to answer when the last message is mine.
    final lastId = (last == null || last.mine) ? null : last.id;

    if (ai == null || lastId == null) return const SizedBox.shrink();

    final fresh = _forId == lastId;
    if (!fresh && ai.local && !_loading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _forId != lastId) _load(lastId);
      });
    }

    final replies = fresh ? _replies : const <String>[];
    final Widget content;
    if (replies.isNotEmpty) {
      content = Wrap(
        key: ValueKey(lastId),
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(WIcons.sparkle, size: 14, color: t.accentText),
          for (final r in replies)
            WButton(label: r, outlined: true, radius: 9, fontWeight: FontWeight.w400, onTap: () => widget.onPick(r)).pop(origin: Alignment.centerLeft),
        ],
      );
    } else if (_loading) {
      content = Row(
        key: const ValueKey('loading'),
        children: [
          Icon(WIcons.sparkle, size: 14, color: t.accentText),
          const SizedBox(width: 6),
          const ShimmerText('Thinking of replies…'),
        ],
      );
    } else if (!ai.local && !fresh) {
      content = Row(
        key: const ValueKey('ask'),
        children: [
          Icon(WIcons.sparkle, size: 14, color: t.accentText),
          const SizedBox(width: 6),
          WButton(label: 'Suggest replies', outlined: true, radius: 9, fontWeight: FontWeight.w400, onTap: () => _load(lastId)),
        ],
      );
    } else {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
      child: Align(alignment: Alignment.centerLeft, child: content),
    );
  }
}

/// The AI summary of what you missed. Words come in as the AI writes them.
class CatchUpCard extends ConsumerStatefulWidget {
  const CatchUpCard({super.key, required this.chatId, required this.entry});
  final String chatId;
  final CatchUpEntry entry;

  @override
  ConsumerState<CatchUpCard> createState() => _CatchUpCardState();
}

class _CatchUpCardState extends ConsumerState<CatchUpCard> {
  int? _added;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) ref.read(catchUpProvider(widget.chatId).notifier).autoStart();
    });
  }

  Future<void> _makeTasks(List<String> titles) async {
    final sink = ref.read(aiTaskSinkProvider);
    if (sink == null) return;
    await sink(titles);
    if (mounted) setState(() => _added = titles.length);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final ai = ref.watch(aiServiceProvider);
    final speaker = ref.watch(speakerProvider);
    final canTask = ref.watch(aiTaskSinkProvider) != null;
    final s = ref.watch(catchUpProvider(widget.chatId));
    final ctl = ref.read(catchUpProvider(widget.chatId).notifier);
    final n = widget.entry.newCount;
    final points = s.points;
    final running = s.status == CatchUpStatus.running;
    final done = s.status == CatchUpStatus.done;

    final Widget body;
    if (ai == null) {
      body = Text('Set up AI to get a short summary of what you missed.', style: t.body.copyWith(color: t.t2));
    } else if (s.status == CatchUpStatus.idle) {
      body = Text('Ask ${ai.modelName} to sum up these $n messages.', style: t.body.copyWith(color: t.t2));
    } else if (running && points.isEmpty) {
      body = ShimmerText('Reading $n messages…');
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final l in points)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('•', style: t.body.copyWith(color: t.t3)),
                  const SizedBox(width: 8),
                  Expanded(child: Text(l, style: t.body)),
                ],
              ),
            ),
          if (s.error != null) Text(s.error!, style: t.caption.copyWith(color: t.bad)),
        ],
      );
    }

    return WCard(
      radius: 14,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(WIcons.sparkle, size: 16, color: t.accentText),
              const SizedBox(width: 8),
              Text('Catch up', style: t.bodyStrong),
              const SizedBox(width: 8),
              Expanded(
                child: Text('$n new messages since ${widget.entry.since}', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
              ),
              if (ai == null)
                WButton(label: 'Set up AI', onTap: () => ref.set(settingsOpenProvider, true))
              else if (s.status == CatchUpStatus.idle)
                WButton(label: 'Sum up', primary: true, onTap: ctl.start)
              else if (!running)
                WButton(label: 'Redo', onTap: ctl.start),
            ],
          ),
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: ai == null || s.status == CatchUpStatus.idle ? 0 : 70),
            child: Padding(padding: const EdgeInsets.fromLTRB(24, 8, 0, 10), child: body),
          ),
          if (ai != null && s.status != CatchUpStatus.idle)
            Padding(
              padding: const EdgeInsets.only(left: 24),
              child: Row(
                children: [
                  if (done && speaker != null) ...[WButton(label: 'Listen', icon: WIcons.speaker, onTap: () => speaker.say(points.join(' '))), const SizedBox(width: 6)],
                  if (done && canTask && s.tasks.isNotEmpty)
                    _added != null
                        ? WButton(label: _added == 1 ? 'Added 1 task' : 'Added $_added tasks', icon: WIcons.check)
                        : WButton(label: s.tasks.length == 1 ? 'Make 1 task' : 'Make ${s.tasks.length} tasks', onTap: () => _makeTasks(s.tasks)),
                  const Spacer(),
                  Icon(WIcons.lock, size: 11, color: t.t2),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(ai.local ? 'Made on this $deviceWord' : 'Made by ${ai.modelName}', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
