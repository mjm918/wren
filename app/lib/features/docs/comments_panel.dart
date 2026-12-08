import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../contacts/kit.dart';
import '../contacts/people.dart';
import 'doc_editor.dart';
import 'docs_models.dart';
import 'docs_repository.dart';
import 'docs_state.dart';

/// The comments on the open doc: threads, replies, resolve, and a box to
/// add a new one.
class DocCommentsPanel extends ConsumerStatefulWidget {
  const DocCommentsPanel({super.key, required this.doc, required this.onClose, this.floating = false});
  final Doc doc;
  final VoidCallback onClose;

  /// True when the panel lies over the page instead of next to it.
  final bool floating;

  @override
  ConsumerState<DocCommentsPanel> createState() => _DocCommentsPanelState();
}

class _DocCommentsPanelState extends ConsumerState<DocCommentsPanel> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  String? _replyTo;
  String? _fixing;
  bool _summing = false;
  String? _sum;
  String? _note;

  DocsRepository get _repo => ref.read(docsRepositoryProvider);

  @override
  void didUpdateWidget(DocCommentsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.doc.id != widget.doc.id) {
      _text.clear();
      _replyTo = _fixing = _sum = _note = null;
      _summing = false;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  DocQuote? get _quote {
    final q = ref.read(docQuoteProvider);
    return q?.docId == widget.doc.id ? q : null;
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    final reply = _replyTo, quote = _quote;
    _text.clear();
    setState(() => _replyTo = null);
    if (reply != null) {
      await _repo.addComment(widget.doc.id, text, parentId: reply);
      return;
    }
    final made = await _repo.addComment(widget.doc.id, text, quote: quote?.text ?? '', where: quote?.where ?? '');
    if (quote == null || !mounted) return;
    final editor = ref.read(docEditorRegistryProvider).current;
    if (editor?.docId == widget.doc.id) editor!.markComment(quote, made.id);
    ref.set(docQuoteProvider, null);
  }

  void _reply(DocThread thread) {
    ref.set(docQuoteProvider, null);
    setState(() => _replyTo = thread.root.id);
    _focus.requestFocus();
  }

  Future<void> _fix(DocThread thread) async {
    final ai = ref.read(docAiProvider);
    final editor = ref.read(docEditorRegistryProvider).current;
    if (ai == null || _fixing != null) return;
    setState(() {
      _fixing = thread.root.id;
      _note = null;
    });
    try {
      final ask = thread.all.map((c) => c.text).join('\n');
      final out = await ai.rewrite(thread.root.quote, ask);
      final done = editor?.docId == widget.doc.id && await editor!.replaceMarked(thread.root.id, out);
      if (mounted && !done) setState(() => _note = 'Those words are no longer in the doc.');
    } catch (_) {
      if (mounted) setState(() => _note = 'That did not work. Try again.');
    } finally {
      if (mounted) setState(() => _fixing = null);
    }
  }

  Future<void> _sumUp(List<DocThread> open) async {
    final ai = ref.read(docAiProvider);
    if (ai == null || _summing) return;
    setState(() {
      _summing = true;
      _sum = null;
    });
    try {
      final out = await ai.sumUp(widget.doc, [for (final t in open) ...t.all]);
      if (mounted) setState(() => _sum = out);
    } catch (_) {
      if (mounted) setState(() => _note = 'That did not work. Try again.');
    } finally {
      if (mounted) setState(() => _summing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final doc = widget.doc;
    final people = ref.watch(docPeopleProvider);
    final threads = DocThread.group(ref.watch(docCommentsProvider(doc.id)).value ?? const []);
    final open = threads.where((x) => !x.root.resolved).toList();
    final done = threads.where((x) => x.root.resolved).toList();
    final ai = ref.watch(docAiProvider);
    final (activeDoc, activeThreads) = ref.watch(docActiveThreadsProvider);
    final now = ref.watch(clockProvider)();
    final quote = ref.watch(docQuoteProvider);
    final myQuote = quote?.docId == doc.id ? quote : null;
    final replyThread = open.where((x) => x.root.id == _replyTo).firstOrNull;
    ref.listen(docQuoteProvider, (_, q) {
      if (q?.docId == doc.id) {
        setState(() => _replyTo = null);
        _focus.requestFocus();
      }
    });

    String name(String id) => id == _repo.me ? 'You' : (people[id]?.name ?? 'Someone');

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
                  Icon(LucideIcons.messageSquare, size: 15, color: t.accentText),
                  const SizedBox(width: 8),
                  Flexible(child: Text('Comments', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(open.isEmpty ? 'None open' : '${open.length} open', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                  ),
                  WIconButton(icon: LucideIcons.x, label: 'Close comments', onTap: widget.onClose),
                ],
              ),
            ),
          ),
          Expanded(
            child: threads.isEmpty
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    child: Text(
                      'No comments yet. Pick some words in the doc and press Comment, or write one below.',
                      style: t.body.copyWith(color: t.t2),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                    children: [
                      for (final (i, thread) in open.indexed)
                        Padding(
                          key: ValueKey(thread.root.id),
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _ThreadCard(
                            thread: thread,
                            now: now,
                            person: (id) => people[id],
                            name: name,
                            fixing: _fixing == thread.root.id,
                            canFix: ai != null,
                            active: activeDoc == widget.doc.id && activeThreads.contains(thread.root.id),
                            onReply: () => _reply(thread),
                            onResolve: () => _repo.resolveThread(thread.root.id),
                            onFix: () => _fix(thread),
                          ),
                        ).rise(i + 1),
                      for (final thread in done)
                        Padding(
                          key: ValueKey(thread.root.id),
                          padding: const EdgeInsets.only(bottom: 10),
                          child: WCard(
                            padding: const EdgeInsets.fromLTRB(12, 9, 9, 9),
                            child: Row(
                              children: [
                                Icon(LucideIcons.circleCheck, size: 16, color: t.ok).pop(origin: Alignment.center),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Resolved by ${name(thread.root.resolvedBy).replaceFirst('You', 'you')}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: t.body.copyWith(fontWeight: FontWeight.w500, height: 1.25),
                                      ),
                                      Text(
                                        thread.root.quote.isEmpty ? thread.root.text : thread.root.quote,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: t.caption,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                WButton(label: 'Undo', onTap: () => _repo.resolveThread(thread.root.id, resolved: false)),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_note != null) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 8), child: Text(_note!, style: t.caption.copyWith(color: t.bad))),
                if (open.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: WCard(
                      padding: const EdgeInsets.all(4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Gate(
                            on: ai != null,
                            hint: 'AI is not set up yet',
                            child: Pressable(
                              onTap: _summing ? null : () => _sumUp(open),
                              radius: 8,
                              label: 'Sum up comments',
                              builder: (context, s) => AnimatedContainer(
                                duration: const Duration(milliseconds: 120),
                                height: 36,
                                padding: const EdgeInsets.symmetric(horizontal: 9),
                                decoration: BoxDecoration(color: s.hovered ? t.f2 : Colors.transparent, borderRadius: BorderRadius.circular(8)),
                                child: Row(
                                  children: [
                                    Icon(LucideIcons.sparkle, size: 15, color: t.accentText),
                                    const SizedBox(width: 9),
                                    Expanded(
                                      child: _summing
                                          ? ShimmerText(open.length == 1 ? 'Reading 1 comment…' : 'Reading ${open.fold(0, (n, x) => n + x.all.length)} comments…')
                                          : Text(
                                              'Sum up comments',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: t.body.copyWith(fontWeight: FontWeight.w500),
                                            ),
                                    ),
                                    Icon(LucideIcons.chevronRight, size: 14, color: t.t2),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (ai == null)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(9, 0, 9, 6),
                              child: Text('AI is not set up yet.', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                            ),
                          if (_sum != null)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(9, 2, 9, 7),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(_sum!, style: t.body),
                                  const SizedBox(height: 4),
                                  Text(ai?.modelLabel ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                                ],
                              ),
                            ).rise(),
                        ],
                      ),
                    ),
                  ),
                if (myQuote != null || replyThread != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 0, 6),
                    child: Row(
                      children: [
                        Container(width: 2, height: 14, decoration: BoxDecoration(color: t.warn, borderRadius: BorderRadius.circular(1))),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            replyThread != null ? 'Replying to ${name(replyThread.root.authorId)}' : 'On “${myQuote!.text}”',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.caption,
                          ),
                        ),
                        WIconButton(
                          icon: LucideIcons.x,
                          label: 'Clear',
                          size: 22,
                          iconSize: 12,
                          onTap: () {
                            ref.set(docQuoteProvider, null);
                            setState(() => _replyTo = null);
                          },
                        ),
                      ],
                    ),
                  ),
                WField(
                  controller: _text,
                  focusNode: _focus,
                  hint: replyThread != null ? 'Write a reply' : 'Add a comment',
                  onSubmitted: (_) => _send(),
                  trailing: [
                    Pressable(
                      onTap: _send,
                      radius: 8,
                      pressScale: .94,
                      label: 'Send comment',
                      builder: (context, s) => Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(8)),
                        child: const Icon(LucideIcons.arrowUp, size: 15, color: Colors.white),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ThreadCard extends StatelessWidget {
  const _ThreadCard({
    required this.thread,
    required this.now,
    required this.person,
    required this.name,
    required this.fixing,
    required this.canFix,
    required this.active,
    required this.onReply,
    required this.onResolve,
    required this.onFix,
  });

  final DocThread thread;
  final DateTime now;
  final Person? Function(String id) person;
  final String Function(String id) name;
  final bool fixing, canFix;

  /// The cursor is on this thread's words in the doc.
  final bool active;
  final VoidCallback onReply, onResolve, onFix;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final root = thread.root;
    final answered = thread.replies.isNotEmpty;
    final fix = Gate(
      on: canFix,
      hint: 'AI is not set up yet',
      child: WButton(label: 'Fix with AI', icon: LucideIcons.sparkle, onTap: fixing ? null : onFix),
    );

    return WCard(
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (root.quote.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 0, 2, 10),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AnimatedContainer(
                      duration: WMotion.fast,
                      width: 2,
                      decoration: BoxDecoration(color: active ? t.accent : t.warn, borderRadius: BorderRadius.circular(1)),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'On “${root.quote}”${root.where.isEmpty ? '' : ', ${root.where}'}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.caption,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          for (final (i, c) in thread.all.indexed)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Avatar(name: person(c.authorId)?.name ?? name(c.authorId), color: person(c.authorId)?.color, size: 28),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(left: 12, bottom: 3),
                          child: Text(
                            '${name(c.authorId)} · ${docTimeLabel(c.createdAt, now)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.caption,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(color: t.bubble, borderRadius: BorderRadius.circular(16)),
                          child: Text(c.text, style: t.body),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(left: 36, top: 10),
            child: fixing
                ? const SizedBox(height: 26, child: Align(alignment: Alignment.centerLeft, child: ShimmerText('Fixing…')))
                : Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: answered
                        ? [
                            WButton(label: 'Resolve', icon: LucideIcons.check, primary: true, onTap: onResolve),
                            WButton(label: 'Reply', onTap: onReply),
                          ]
                        : [
                            WButton(label: 'Reply', onTap: onReply),
                            if (root.quote.isNotEmpty) fix,
                            WIconButton(icon: LucideIcons.check, label: 'Resolve', size: 26, iconSize: 14, onTap: onResolve),
                          ],
                  ),
          ),
        ],
      ),
    );
  }
}
