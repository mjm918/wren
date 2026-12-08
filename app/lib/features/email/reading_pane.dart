import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../ai/ai_setup.dart';
import 'mail_actions.dart';
import 'mail_models.dart';
import 'mail_state.dart';

/// The right side: the tool row and the open mail.
class ReadingPane extends ConsumerWidget {
  const ReadingPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = ref.watch(mailViewProvider);
    final thread = v.thread;
    final all = ref.watch(mailOpenMessagesProvider).value ?? const <MailMessage>[];
    final messages = thread == null ? const <MailMessage>[] : [for (final m in all) if (m.threadId == thread.id) m];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Toolbar(view: v, messages: messages),
        const Hairline(),
        Expanded(
          child: thread == null
              ? _NothingOpen(empty: v.threads.isEmpty)
              : _ThreadView(
                  key: ValueKey('${thread.accountId}/${thread.folderId}/${thread.id}'),
                  thread: thread,
                  messages: messages,
                  account: v.account!,
                  isDraft: v.folder?.role == MailFolderRole.drafts,
                ),
        ),
      ],
    );
  }
}

/// The mail an answer goes to: the last one from someone else.
MailMessage? _answerTo(List<MailMessage> messages) =>
    messages.isEmpty ? null : messages.lastWhere((m) => !m.mine, orElse: () => messages.last);

class _Toolbar extends ConsumerWidget {
  const _Toolbar({required this.view, required this.messages});
  final MailView view;
  final List<MailMessage> messages;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final th = view.thread;
    final target = _answerTo(messages);
    final askAi = ref.watch(mailAskAiProvider);
    final has = th != null;
    final canAnswer = target != null && view.folder?.role != MailFolderRole.drafts;
    final pos = view.position;

    return DragToMoveArea(
      child: SizedBox(
        height: 52,
        child: Padding(
          padding: const EdgeInsets.only(left: 16, right: 12),
          child: Row(
            children: [
              Dimmed(
                off: !has,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    WIconButton(icon: LucideIcons.archive, label: 'Archive', onTap: () => mailArchive(ref)),
                    const SizedBox(width: 2),
                    WIconButton(icon: LucideIcons.trash2, label: 'Delete', onTap: () => mailTrash(ref)),
                    const SizedBox(width: 2),
                    WIconButton(
                      icon: LucideIcons.flag,
                      label: th?.flagged ?? false ? 'Remove flag' : 'Flag',
                      active: th?.flagged ?? false,
                      onTap: () => mailToggleFlag(ref),
                    ),
                    const SizedBox(width: 2),
                    WIconButton(
                      icon: th?.unread ?? false ? LucideIcons.mailOpen : LucideIcons.mail,
                      label: th?.unread ?? false ? 'Mark as read' : 'Mark as unread',
                      onTap: () => mailMarkUnread(ref),
                    ),
                  ],
                ),
              ),
              Container(width: 1, height: 18, margin: const EdgeInsets.symmetric(horizontal: 9), color: t.line2),
              Dimmed(
                off: !canAnswer,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    WIconButton(icon: LucideIcons.reply, label: 'Reply', onTap: () => mailReply(ref, target!)),
                    const SizedBox(width: 2),
                    WIconButton(icon: LucideIcons.replyAll, label: 'Reply to all', onTap: () => mailReply(ref, target!, all: true)),
                    const SizedBox(width: 2),
                    WIconButton(icon: LucideIcons.forward, label: 'Forward', onTap: () => mailForward(ref, target!)),
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8, right: 10),
                  child: Text(
                    pos >= 0 ? '${pos + 1} of ${view.shown.length}' : '',
                    maxLines: 1,
                    textAlign: TextAlign.right,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption,
                  ),
                ),
              ),
              if (askAi != null)
                Dimmed(
                  off: !has || messages.isEmpty,
                  child: WButton(label: 'Ask AI', icon: LucideIcons.sparkle, onTap: () => askAi(th!, messages)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NothingOpen extends StatelessWidget {
  const _NothingOpen({required this.empty});
  final bool empty;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const GlyphTile(icon: LucideIcons.mail, size: 52, strong: true),
          const SizedBox(height: 14),
          Text(empty ? 'No mail here' : 'No mail open', style: t.title),
          const SizedBox(height: 4),
          Text(empty ? 'New mail shows up on the left.' : 'Pick a mail on the left to read it.', style: t.body.copyWith(color: t.t2)),
        ],
      ).rise(),
    );
  }
}

class _ThreadView extends ConsumerStatefulWidget {
  const _ThreadView({super.key, required this.thread, required this.messages, required this.account, required this.isDraft});
  final MailThread thread;
  final List<MailMessage> messages;
  final MailAccount account;
  final bool isDraft;

  @override
  ConsumerState<_ThreadView> createState() => _ThreadViewState();
}

class _ThreadViewState extends ConsumerState<_ThreadView> {
  StreamSubscription<String>? _sub;
  String _summary = '';
  String? _summaryOf;
  bool _busy = false, _failed = false;
  final _open = <String>{};

  @override
  void initState() {
    super.initState();
    _summarize();
  }

  @override
  void didUpdateWidget(_ThreadView old) {
    super.didUpdateWidget(old);
    _summarize();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  /// The mails a summary is about. Your own answer joining the thread does
  /// not ask for a new summary.
  String get _summaryKey {
    final theirs = widget.messages.where((m) => !m.mine);
    return (theirs.isEmpty ? widget.messages : theirs).map((m) => m.id).join(',');
  }

  /// Asks AI for a summary, once for each set of mails.
  ///
  /// A model on this computer reads each mail by itself. An AI service on the
  /// internet gets a mail only when the person [asked] for the summary.
  void _summarize({bool asked = false}) {
    final ai = ref.read(mailAiProvider);
    if (ai == null || widget.messages.isEmpty || widget.isDraft) return;
    final of = _summaryKey;
    if (of == _summaryOf) return;
    if (!asked && !ref.read(aiSetupProvider).activeIsLocal) {
      // Other mails are open now: drop the old summary and wait to be asked.
      _sub?.cancel();
      _summaryOf = null;
      _summary = '';
      _busy = false;
      _failed = false;
      return;
    }
    _summaryOf = of;
    _sub?.cancel();
    _summary = '';
    _busy = true;
    _failed = false;
    _sub = ai.summarize(widget.messages).listen(
      (piece) => setState(() => _summary += piece),
      onDone: () => setState(() => _busy = false),
      onError: (Object _) => setState(() {
        _busy = false;
        _failed = true;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final th = widget.thread;
    final msgs = widget.messages;
    final now = ref.watch(clockProvider)();
    final ai = ref.watch(mailAiProvider);
    ref.listen(mailAiProvider, (_, _) => _summarize());
    final last = msgs.lastOrNull;
    // The mail shown in full: the newest one from someone else. Your own
    // answers after it stay folded below, so the page does not jump on Send.
    final theirLast = msgs.lastIndexWhere((m) => !m.mine);
    final mainAt = theirLast < 0 ? msgs.length - 1 : theirLast;
    final main = mainAt < 0 ? null : msgs[mainAt];
    // With nothing older above it, its sender sits right under the subject.
    final headFirst = mainAt == 0;
    final outside = main != null && !main.mine && main.from.domain != widget.account.domain;

    final status = th.encrypted
        ? 'Encrypted end to end. Only your team can read it.'
        : (outside ? 'Not encrypted. ${main.from.first} is outside your team.' : 'Not encrypted. It goes through your mail provider.');

    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(top: 24, bottom: 16),
                  child: SelectionArea(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(th.subject, style: t.title.copyWith(fontSize: 20, letterSpacing: -.3, height: 1.25)),
                        const SizedBox(height: 14),
                        if (headFirst) _SenderRow(message: msgs.first, account: widget.account, now: now),
                        if (!widget.isDraft)
                          Padding(
                            padding: EdgeInsets.only(top: headFirst ? 12 : 0),
                            child: Row(
                              children: [
                                Icon(th.encrypted ? LucideIcons.lock : LucideIcons.lockOpen, size: 14, color: th.encrypted ? t.ok : t.warn),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Text(
                                    status,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.small.copyWith(fontWeight: FontWeight.w500, color: th.encrypted ? t.ok : t.warn),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (!widget.isDraft) ...[
                          const SizedBox(height: 16),
                          _SummaryCard(
                            hasAi: ai != null,
                            text: _summary,
                            busy: _busy || (ai != null && msgs.isEmpty),
                            failed: _failed,
                            subject: th.subject,
                            onAsk: ai != null && msgs.isNotEmpty && _summaryOf != _summaryKey && !ref.watch(aiSetupProvider.select((s) => s.activeIsLocal))
                                ? () => setState(() => _summarize(asked: true))
                                : null,
                          ),
                        ],
                        for (var i = 0; i < msgs.length; i++)
                          if (i == 0 && headFirst) ...[
                            const SizedBox(height: 18),
                            _Body(message: msgs.first, thread: th),
                          ] else ...[
                            SizedBox(height: i == 0 ? 18 : 14),
                            if (i > 0) ...[const Hairline(), const SizedBox(height: 14)],
                            if (i == mainAt || _open.contains(msgs[i].id)) ...[
                              _SenderRow(message: msgs[i], account: widget.account, now: now),
                              const SizedBox(height: 14),
                              _Body(message: msgs[i], thread: th),
                            ] else
                              _FoldedMessage(message: msgs[i], now: now, onTap: () => setState(() => _open.add(msgs[i].id))),
                          ],
                      ],
                    ),
                  ),
                ).rise(),
              ),
              if (widget.isDraft)
                Align(
                  alignment: Alignment.centerRight,
                  child: Dimmed(
                    off: last == null,
                    child: WButton(
                      label: 'Keep writing',
                      icon: LucideIcons.squarePen,
                      primary: true,
                      height: 30,
                      onTap: () => mailCompose(
                        ref,
                        ComposeStart(
                          title: 'Draft',
                          to: last!.to.map((a) => a.email).where((e) => e.isNotEmpty).join(', '),
                          cc: last.cc.map((a) => a.email).join(', '),
                          subject: last.subject,
                          text: last.text,
                          draftId: last.id,
                          focusBody: true,
                        ),
                      ),
                    ),
                  ),
                )
              else
                _ReplyPanel(thread: th, messages: msgs, account: widget.account).rise(8),
            ],
          ),
        ),
      ),
    );
  }
}

String _toLine(MailMessage m, MailAccount me) {
  if (m.to.isEmpty) return 'To no one yet';
  final mine = m.to.any((a) => a.email.toLowerCase() == me.email.toLowerCase());
  final first = mine ? 'you' : m.to.first.label;
  final more = m.to.length + m.cc.length - 1;
  return more > 0 ? 'To $first and $more more' : 'To $first';
}

class _SenderRow extends StatelessWidget {
  const _SenderRow({required this.message, required this.account, required this.now});
  final MailMessage message;
  final MailAccount account;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final m = message;
    final team = m.from.domain == account.domain;
    return Row(
      children: [
        Avatar(name: m.from.label, size: 36, color: team ? null : avatarNeutral),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(text: m.mine ? 'You' : m.from.label, style: t.bodyStrong.copyWith(height: 1.35)),
                  const WidgetSpan(child: SizedBox(width: 7)),
                  TextSpan(text: m.from.email, style: t.small.copyWith(height: 1.35)),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(_toLine(m, account), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Text(mailFullDate(m.date, now), style: t.caption),
      ],
    );
  }
}

/// An older mail in a thread, shown as one line until it is clicked.
class _FoldedMessage extends StatelessWidget {
  const _FoldedMessage({required this.message, required this.now, required this.onTap});
  final MailMessage message;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final m = message;
    return Pressable(
      onTap: onTap,
      radius: 9,
      label: 'Show this mail',
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(color: s.hovered ? t.f1 : Colors.transparent, borderRadius: BorderRadius.circular(9)),
        child: Row(
          children: [
            Avatar(name: m.from.label, size: 24),
            const SizedBox(width: 10),
            Text(m.mine ? 'You' : m.from.first, style: t.bodyStrong),
            const SizedBox(width: 8),
            Expanded(
              child: Text(m.text.replaceAll(RegExp(r'\s+'), ' '), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(color: t.t2)),
            ),
            const SizedBox(width: 10),
            Text(mailListDate(m.date, now), style: t.caption),
          ],
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.message, required this.thread});
  final MailMessage message;
  final MailThread thread;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final parts = message.text.split(RegExp(r'\n\s*\n')).map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    final style = TextStyle(fontSize: 14, height: 1.6, color: t.tx, letterSpacing: sfTracking(14));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < parts.length; i++)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
            // Lines that start with ">" are the older mail, so they are quieter.
            child: Text(parts[i], style: parts[i].startsWith('>') || parts[i].startsWith('On ') && parts[i].contains('\n>') ? style.copyWith(color: t.t2) : style),
          ),
        for (final f in message.attachments)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: _FileCard(key: ValueKey(f.id), file: f, message: message, thread: thread),
          ),
      ],
    );
  }
}

class _FileCard extends ConsumerStatefulWidget {
  const _FileCard({super.key, required this.file, required this.message, required this.thread});
  final MailAttachment file;
  final MailMessage message;
  final MailThread thread;

  @override
  ConsumerState<_FileCard> createState() => _FileCardState();
}

class _FileCardState extends ConsumerState<_FileCard> {
  String? _note;
  bool _bad = false, _busy = false;

  Future<void> _run({required bool open}) async {
    if (_busy) return;
    final files = ref.read(mailFilesProvider);
    final repo = ref.read(mailRepositoryProvider);
    final f = widget.file;
    final th = widget.thread;
    try {
      final path = open ? await files.tempPath(f.name) : await files.pickSavePath(f.name);
      if (path == null) return;
      setState(() => _busy = true);
      final saved = await repo.saveAttachment(th.accountId, th.folderId, widget.message.id, f.id, path);
      if (open) await files.open(saved);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _bad = false;
        _note = open ? null : 'Saved';
      });
    } on MailProblem catch (e) {
      _failed(e.message);
    } on Object {
      _failed(open ? 'Could not open the file.' : 'Could not save the file.');
    }
  }

  void _failed(String why) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _bad = true;
      _note = why;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final f = widget.file;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 300),
      child: WCard(
        radius: 14,
        padding: const EdgeInsets.fromLTRB(9, 9, 10, 9),
        child: Row(
          children: [
            const GlyphTile(icon: LucideIcons.fileText, size: 34, iconSize: 16),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong.copyWith(height: 1.3)),
                  Text(
                    _note ?? f.meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption.copyWith(height: 1.3, color: _note == null ? t.t2 : (_bad ? t.bad : t.ok)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            WIconButton(icon: LucideIcons.download, label: 'Save ${f.name}', iconSize: 15, onTap: () => _run(open: false)),
            const SizedBox(width: 4),
            WButton(label: 'Open', onTap: () => _run(open: true)),
          ],
        ),
      ),
    );
  }
}

/// The AI summary on top of a mail.
class _SummaryCard extends ConsumerWidget {
  const _SummaryCard({required this.hasAi, required this.text, required this.busy, required this.failed, required this.subject, this.onAsk});
  final bool hasAi, busy, failed;
  final String text, subject;

  /// Set while an AI service on the internet waits to be asked.
  final VoidCallback? onAsk;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final local = hasAi && ref.watch(aiSetupProvider.select((s) => s.activeIsLocal));
    final makeTask = ref.watch(mailMakeTaskProvider);
    final readAloud = ref.watch(mailReadAloudProvider);
    final lines = text.split('\n').where((l) => l.trim().isNotEmpty).toList();
    final done = hasAi && !busy && !failed && lines.isNotEmpty;

    return WCard(
      radius: 14,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.sparkle, size: 16, color: hasAi ? t.accentText : t.t2),
              const SizedBox(width: 8),
              Text('Summary', style: t.bodyStrong),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (local) ...[Icon(LucideIcons.lock, size: 11, color: t.t2), const SizedBox(width: 5)],
                    Flexible(
                      child: Text(
                        hasAi ? (local ? 'Made on $thisComputer' : (onAsk != null ? 'Only when you ask' : 'Made by AI')) : 'Needs AI set up',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.caption,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (!hasAi)
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 6),
              child: Text('Set up AI in Settings and each mail gets a short summary here.', style: t.body.copyWith(color: t.t2)),
            )
          else if (onAsk != null)
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 6),
              child: Row(
                children: [
                  Expanded(child: Text('Your AI service reads this mail only if you ask.', style: t.body.copyWith(color: t.t2))),
                  const SizedBox(width: 10),
                  WButton(label: 'Sum up', height: 28, radius: 8, onTap: onAsk),
                ],
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 0, 2),
              child: failed
                  ? Text('AI could not read this mail. Try again later.', style: t.body.copyWith(color: t.t2))
                  : lines.isEmpty
                      ? const ShimmerText('Reading the mail…')
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (var i = 0; i < lines.length; i++)
                              Padding(
                                padding: EdgeInsets.only(top: i == 0 ? 0 : 4),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('•', style: t.body.copyWith(color: t.t3)),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text.rich(
                                        TextSpan(style: t.body, children: [
                                          TextSpan(text: lines[i].trim()),
                                          if (busy && i == lines.length - 1) const WidgetSpan(alignment: PlaceholderAlignment.middle, child: BlinkCaret()),
                                        ]),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
            ),
            if (done && (makeTask != null || readAloud != null))
              Padding(
                padding: const EdgeInsets.only(left: 24, top: 8),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (makeTask != null) WButton(label: 'Make a task', onTap: () => makeTask(subject, lines.join('\n'))),
                    if (readAloud != null) WButton(label: 'Listen', icon: LucideIcons.volume2, onTap: () => readAloud(lines.join(' '))),
                  ],
                ).animate().fadeIn(duration: const Duration(milliseconds: 260)),
              ),
          ],
        ],
      ),
    );
  }
}

/// The answer box at the bottom. AI writes a first draft in the tone you
/// pick, or you type your own. Nothing is sent until you press Send.
class _ReplyPanel extends ConsumerStatefulWidget {
  const _ReplyPanel({required this.thread, required this.messages, required this.account});
  final MailThread thread;
  final List<MailMessage> messages;
  final MailAccount account;

  @override
  ConsumerState<_ReplyPanel> createState() => _ReplyPanelState();
}

class _ReplyPanelState extends ConsumerState<_ReplyPanel> {
  static const _tones = ['Short', 'Friendly', 'Firm'];

  final _text = TextEditingController();
  final _focus = FocusNode();
  StreamSubscription<String>? _sub;
  String? _tone;
  String? _problem;
  String? _sentTo;
  bool _writing = false, _editing = false, _sending = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _sub?.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _write(String tone) {
    final ai = ref.read(mailAiProvider);
    if (ai == null || widget.messages.isEmpty) return;
    _sub?.cancel();
    _text.clear();
    setState(() {
      _tone = tone;
      _writing = true;
      _editing = false;
      _sentTo = null;
      _problem = null;
    });
    _sub = ai.draftReply(widget.messages, tone).listen(
      (piece) => _text.text += piece,
      onDone: () => setState(() => _writing = false),
      onError: (Object _) => setState(() {
        _writing = false;
        _problem = 'AI could not write a draft. You can type your own.';
      }),
    );
  }

  void _edit() {
    setState(() {
      _editing = true;
      _sentTo = null;
    });
    _text.selection = TextSelection.collapsed(offset: _text.text.length);
    _focus.requestFocus();
  }

  Future<void> _send() async {
    final target = _answerTo(widget.messages);
    final text = _text.text.trim();
    if (target == null || text.isEmpty || _writing || _sending) return;
    final start = replyTo(target, widget.account, ref.read(clockProvider)(), text: text);
    setState(() {
      _sending = true;
      _problem = null;
    });
    try {
      await ref.read(mailRepositoryProvider).send(
            widget.thread.accountId,
            OutgoingMail(to: splitAddresses(start.to), subject: start.subject, text: start.text, inReplyTo: target.id),
          );
      if (!mounted) return;
      setState(() {
        _sending = false;
        _editing = false;
        _sentTo = (target.mine ? target.to.firstOrNull : target.from)?.first ?? '';
      });
      ref.set(mailReloadProvider, ref.read(mailReloadProvider) + 1);
    } on MailProblem catch (e) {
      _failed(e.message);
    } on Object {
      _failed('Could not send. Check your connection and try again.');
    }
  }

  void _failed(String why) {
    if (!mounted) return;
    setState(() {
      _sending = false;
      _problem = why;
    });
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.enter) return KeyEventResult.ignored;
    final cmd = Platform.isMacOS ? HardwareKeyboard.instance.isMetaPressed : HardwareKeyboard.instance.isControlPressed;
    if (!cmd) return KeyEventResult.ignored;
    _send();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final ai = ref.watch(mailAiProvider) != null;
    final local = ai && ref.watch(aiSetupProvider.select((s) => s.activeIsLocal));
    final hasText = _text.text.trim().isNotEmpty;
    final ready = hasText && !_writing && !_sending;
    // Without AI the box is a plain answer box you type in.
    final typing = _editing || !ai;
    final sent = _sentTo != null;

    final hint = !ai
        ? 'Needs AI set up'
        : _writing
            ? 'Writing…'
            : _tone == null
                ? 'Pick a tone'
                : (local ? '$_tone draft, written on $thisComputer' : '$_tone draft');
    final bodyStyle = t.body.copyWith(height: 1.5);

    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(LucideIcons.sparkle, size: 16, color: ai ? t.accentText : t.t2),
              const SizedBox(width: 8),
              // One line of text, so the hint is cut first when room is short.
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: ai ? 'Reply with AI' : 'Reply', style: t.bodyStrong),
                    const WidgetSpan(child: SizedBox(width: 8)),
                    if (_writing)
                      WidgetSpan(alignment: PlaceholderAlignment.baseline, baseline: TextBaseline.alphabetic, child: ShimmerText(hint, style: t.caption))
                    else
                      TextSpan(text: hint, style: t.caption),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              for (final tone in _tones) ...[
                const SizedBox(width: 8),
                MailToggle(label: tone, selected: _tone == tone, onTap: ai && !_sending ? () => _write(tone) : null),
              ],
            ],
          ),
          const SizedBox(height: 10),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: typing || _writing || sent ? null : _edit,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              constraints: const BoxConstraints(minHeight: 60, maxHeight: 132),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: t.f1,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: typing && _focus.hasFocus ? t.accent : t.line2, width: typing && _focus.hasFocus ? 1 : .5),
              ),
              child: typing
                  ? Focus(
                      onKeyEvent: _key,
                      onFocusChange: (_) => setState(() {}),
                      child: TextField(
                        controller: _text,
                        focusNode: _focus,
                        minLines: 2,
                        maxLines: 5,
                        enabled: !_sending,
                        cursorColor: t.accentText,
                        cursorWidth: 1.5,
                        style: bodyStyle,
                        decoration: InputDecoration(
                          isCollapsed: true,
                          border: InputBorder.none,
                          hintText: 'Write a reply',
                          hintStyle: bodyStyle.copyWith(color: t.t3),
                        ),
                      ),
                    )
                  : Align(
                      // Short text sits at the top; a long draft keeps its newest line in view.
                      alignment: Alignment.topLeft,
                      heightFactor: 1,
                      child: SingleChildScrollView(
                      reverse: true,
                      child: _tone == null
                          ? Text('Pick a tone and AI writes a first draft. You can change it before you send.', style: bodyStyle.copyWith(color: t.t3))
                          : Text.rich(
                              TextSpan(style: bodyStyle, children: [
                                TextSpan(text: _text.text),
                                if (!sent) const WidgetSpan(alignment: PlaceholderAlignment.middle, child: BlinkCaret()),
                              ]),
                            ),
                    ),
                    ),
            ),
          ),
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 26),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _problem ?? (widget.thread.encrypted ? 'Goes out encrypted to your team.' : 'Goes out as normal email. Not encrypted.'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption.copyWith(color: _problem == null ? t.t2 : t.bad),
                  ),
                ),
                const SizedBox(width: 6),
                if (sent)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.check, size: 14, color: t.ok),
                      const SizedBox(width: 6),
                      Text('Sent to $_sentTo', style: t.small.copyWith(fontWeight: FontWeight.w600, color: t.ok)),
                    ],
                  ).pop(origin: Alignment.centerRight)
                else ...[
                  if (ai && !_editing) ...[
                    Dimmed(off: !ready, child: WButton(label: 'Edit', onTap: _edit)),
                    const SizedBox(width: 6),
                  ],
                  Dimmed(
                    off: !ready,
                    child: WButton(label: _sending ? 'Sending…' : 'Send', icon: LucideIcons.arrowUp, primary: true, onTap: _send),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
