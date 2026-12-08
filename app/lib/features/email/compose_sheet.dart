import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import 'mail_actions.dart';
import 'mail_models.dart';
import 'mail_state.dart';

/// The sheet for writing a mail. It floats over the mailbox.
class ComposeSheet extends ConsumerStatefulWidget {
  const ComposeSheet({super.key, required this.start, required this.accountId});
  final ComposeStart start;
  final String accountId;

  @override
  ConsumerState<ComposeSheet> createState() => ComposeSheetState();
}

class ComposeSheetState extends ConsumerState<ComposeSheet> {
  late final _to = TextEditingController(text: widget.start.to);
  late final _cc = TextEditingController(text: widget.start.cc);
  final _bcc = TextEditingController();
  late final _subject = TextEditingController(text: widget.start.subject);
  late final _body = TextEditingController(text: widget.start.text);
  final _toFocus = FocusNode();
  final _bodyFocus = FocusNode();
  final _files = <String>[];
  late bool _showCc = widget.start.cc.isNotEmpty;
  bool _busy = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    // An answer starts above the old mail, so the caret goes to the top.
    _body.selection = const TextSelection.collapsed(offset: 0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) (widget.start.focusBody ? _bodyFocus : _toFocus).requestFocus();
    });
  }

  @override
  void dispose() {
    for (final c in [_to, _cc, _bcc, _subject, _body]) {
      c.dispose();
    }
    _toFocus.dispose();
    _bodyFocus.dispose();
    super.dispose();
  }

  OutgoingMail get _mail => OutgoingMail(
        to: splitAddresses(_to.text),
        cc: splitAddresses(_cc.text),
        bcc: splitAddresses(_bcc.text),
        subject: _subject.text.trim(),
        text: _body.text,
        attachments: List.of(_files),
        inReplyTo: widget.start.inReplyTo,
        draftId: widget.start.draftId,
      );

  void _close() => ref.set(mailComposeProvider, null);

  /// Sends the mail. Also called by Cmd+Enter.
  Future<void> send() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await ref.read(mailRepositoryProvider).send(widget.accountId, _mail);
      if (!mounted) return;
      ref.set(mailReloadProvider, ref.read(mailReloadProvider) + 1);
      _close();
    } on MailProblem catch (e) {
      _failed(e.message);
    } on Object {
      _failed('Could not send. Check your connection and try again.');
    }
  }

  void _failed(String why) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _problem = why;
    });
  }

  Future<void> _saveDraft() async {
    await ref.read(mailRepositoryProvider).saveDraft(widget.accountId, _mail);
    if (mounted) _close();
  }

  Future<void> _attach() async {
    try {
      final picked = await ref.read(mailFilesProvider).pickFilesToAttach();
      if (!mounted || picked.isEmpty) return;
      setState(() => _files.addAll(picked.where((p) => !_files.contains(p))));
    } on Object {
      _failed('Could not open the file window.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final bodyStyle = TextStyle(fontSize: 14, height: 1.5, color: t.tx, letterSpacing: sfTracking(14));

    return Stack(
      children: [
        Positioned.fill(
          child: ColoredBox(color: t.scrim).animate().fadeIn(duration: const Duration(milliseconds: 180)),
        ),
        Center(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640, maxHeight: 620),
              child: PopPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: 46,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 16, right: 8),
                        child: Row(
                          children: [
                            Expanded(child: Text(widget.start.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong)),
                            const Kbd('esc'),
                            const SizedBox(width: 6),
                            WIconButton(icon: LucideIcons.x, label: 'Close', onTap: _close),
                          ],
                        ),
                      ),
                    ),
                    const Hairline(),
                    _Line(
                      label: 'To',
                      controller: _to,
                      focusNode: _toFocus,
                      hint: 'name@example.com',
                      trailing: _showCc
                          ? null
                          : Pressable(
                              onTap: () => setState(() => _showCc = true),
                              label: 'Add Cc and Bcc',
                              builder: (context, s) => Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                child: Text('Cc, Bcc', style: t.small.copyWith(color: s.hovered ? t.tx : t.t2)),
                              ),
                            ),
                    ),
                    const Hairline(indent: 16),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 240),
                      curve: WMotion.easeOut,
                      alignment: Alignment.topCenter,
                      child: _showCc
                          ? Column(
                              children: [
                                _Line(label: 'Cc', controller: _cc),
                                const Hairline(indent: 16),
                                _Line(label: 'Bcc', controller: _bcc),
                                const Hairline(indent: 16),
                              ],
                            )
                          : const SizedBox(width: double.infinity),
                    ),
                    _Line(label: 'Subject', controller: _subject),
                    const Hairline(),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: TextField(
                          controller: _body,
                          focusNode: _bodyFocus,
                          maxLines: null,
                          expands: true,
                          textAlignVertical: TextAlignVertical.top,
                          cursorColor: t.accentText,
                          cursorWidth: 1.5,
                          style: bodyStyle,
                          decoration: InputDecoration(
                            isCollapsed: true,
                            border: InputBorder.none,
                            hintText: 'Write your mail',
                            hintStyle: bodyStyle.copyWith(color: t.t3),
                          ),
                        ),
                      ),
                    ),
                    if (_files.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final f in _files) _FileChip(name: f.split(Platform.pathSeparator).last, onRemove: () => setState(() => _files.remove(f))),
                          ],
                        ),
                      ),
                    if (_problem != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                        child: Row(
                          children: [
                            Icon(LucideIcons.circleAlert, size: 13, color: t.bad),
                            const SizedBox(width: 7),
                            Expanded(child: Text(_problem!, style: t.small.copyWith(color: t.bad))),
                          ],
                        ).animate(key: ValueKey(_problem)).fadeIn(duration: WMotion.fast).shakeX(hz: 4, amount: 3, duration: const Duration(milliseconds: 320)),
                      ),
                    const Hairline(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
                      child: Row(
                        children: [
                          WIconButton(icon: LucideIcons.paperclip, label: 'Attach files', onTap: _attach),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Goes out as normal email. Not encrypted.',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.caption,
                            ),
                          ),
                          const SizedBox(width: 6),
                          WButton(label: 'Discard', danger: true, onTap: _close),
                          const SizedBox(width: 6),
                          WButton(label: 'Save draft', onTap: _saveDraft),
                          const SizedBox(width: 6),
                          Dimmed(
                            off: _busy,
                            child: WButton(label: _busy ? 'Sending…' : 'Send', icon: LucideIcons.arrowUp, primary: true, onTap: send),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              )
                  .animate()
                  .fadeIn(duration: const Duration(milliseconds: 160))
                  .scale(begin: const Offset(.96, .96), end: const Offset(1, 1), duration: const Duration(milliseconds: 320), curve: WMotion.spring)
                  .moveY(begin: 10, end: 0, duration: const Duration(milliseconds: 320), curve: WMotion.easeOut),
            ),
          ),
        ),
      ],
    );
  }
}

/// One labelled line of the sheet: To, Cc, Subject.
class _Line extends StatelessWidget {
  const _Line({required this.label, required this.controller, this.focusNode, this.hint, this.trailing});
  final String label;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String? hint;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 10),
      child: Row(
        children: [
          SizedBox(width: 58, child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(color: t.t2))),
          Expanded(child: WField(controller: controller, focusNode: focusNode, hint: hint, bare: true, height: 38)),
          ?trailing,
        ],
      ),
    );
  }
}

class _FileChip extends StatelessWidget {
  const _FileChip({required this.name, required this.onRemove});
  final String name;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      height: 26,
      padding: const EdgeInsets.only(left: 8, right: 3),
      decoration: BoxDecoration(color: t.f2, borderRadius: BorderRadius.circular(7)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.paperclip, size: 12, color: t.t2),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label),
          ),
          const SizedBox(width: 2),
          WIconButton(icon: LucideIcons.x, label: 'Remove $name', size: 20, iconSize: 12, onTap: onRemove),
        ],
      ),
    );
  }
}
