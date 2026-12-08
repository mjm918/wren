import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import 'mail_actions.dart';
import 'mail_models.dart';
import 'mail_state.dart';

/// "Add your email". Shown alone when there is no account yet, and as a
/// sheet over the mailbox when one more is added.
class AddAccount extends ConsumerStatefulWidget {
  const AddAccount({super.key, this.sheet = false});

  /// True when it floats over the mailbox and can be closed.
  final bool sheet;

  @override
  ConsumerState<AddAccount> createState() => _AddAccountState();
}

class _AddAccountState extends ConsumerState<AddAccount> {
  final _email = TextEditingController();
  final _pass = TextEditingController();
  final _name = TextEditingController();
  final _inHost = TextEditingController();
  final _inPort = TextEditingController(text: '993');
  final _outHost = TextEditingController();
  final _outPort = TextEditingController(text: '465');
  final _passFocus = FocusNode();
  Timer? _wait;
  bool _more = false, _busy = false, _serversTyped = false;
  String? _problem;

  /// What the last look-up said: null not looked up yet, true known.
  bool? _known;

  @override
  void dispose() {
    _wait?.cancel();
    for (final c in [_email, _pass, _name, _inHost, _inPort, _outHost, _outPort]) {
      c.dispose();
    }
    _passFocus.dispose();
    super.dispose();
  }

  void _emailTyped(String s) {
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 300), _guess);
  }

  /// Fills the server names when the mail provider is a known one.
  Future<void> _guess() async {
    final email = _email.text.trim();
    if (!looksLikeEmail(email)) return;
    final found = await ref.read(mailRepositoryProvider).guessSettings(email);
    if (!mounted || email != _email.text.trim()) return;
    setState(() {
      _known = found != null;
      if (found != null && !_serversTyped) {
        _inHost.text = found.incomingHost;
        _inPort.text = '${found.incomingPort}';
        _outHost.text = found.outgoingHost;
        _outPort.text = '${found.outgoingPort}';
      }
      // A provider we do not know needs its servers typed in.
      if (found == null) _more = true;
    });
  }

  Future<void> _add() async {
    if (_busy) return;
    _wait?.cancel();
    setState(() {
      _busy = true;
      _problem = null;
    });
    await _guess();
    if (!mounted) return;
    try {
      final account = await ref.read(mailRepositoryProvider).addAccount(MailSettings(
            email: _email.text.trim(),
            password: _pass.text,
            name: _name.text.trim(),
            incomingHost: _inHost.text.trim(),
            incomingPort: int.tryParse(_inPort.text.trim()) ?? 993,
            outgoingHost: _outHost.text.trim(),
            outgoingPort: int.tryParse(_outPort.text.trim()) ?? 465,
          ));
      if (!mounted) return;
      ref.set(mailAccountPickProvider, account.id);
      ref.set(mailFolderPickProvider, null);
      ref.set(mailThreadPickProvider, null);
      ref.set(mailAddingProvider, false);
    } on MailProblem catch (e) {
      _failed(e.message, more: e.message.contains('Other settings'));
    } on Object {
      _failed('Could not reach the mail server. Check your connection and try again.');
    }
  }

  void _failed(String why, {bool more = false}) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _problem = why;
      if (more) _more = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    // In a short window the picture on top makes room for the server fields.
    final tight = _more && MediaQuery.sizeOf(context).height < 780;
    final form = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.sheet)
          AnimatedSize(
            duration: const Duration(milliseconds: 260),
            curve: WMotion.easeOut,
            alignment: Alignment.topCenter,
            child: tight
                ? const SizedBox(width: double.infinity)
                : const Padding(
                    padding: EdgeInsets.only(bottom: 14),
                    child: Center(child: GlyphTile(icon: LucideIcons.mail, size: 52, strong: true)),
                  ),
          ),
        Text('Add your email', textAlign: TextAlign.center, style: t.title.copyWith(fontSize: 22, letterSpacing: -.3, height: 1.2)),
        const SizedBox(height: 6),
        Text('Read and answer your mail here, next to your chats.', textAlign: TextAlign.center, style: t.body.copyWith(color: t.t2)),
        const SizedBox(height: 20),
        const _Label('Email address'),
        WField(
          controller: _email,
          autofocus: true,
          radius: 10,
          hint: 'you@example.com',
          leading: Icon(LucideIcons.mail, size: 15, color: t.t2),
          padding: const EdgeInsets.only(left: 11, right: 12),
          onChanged: _emailTyped,
          onSubmitted: (_) => _passFocus.requestFocus(),
        ),
        const SizedBox(height: 12),
        const _Label('Password'),
        WField(
          controller: _pass,
          focusNode: _passFocus,
          radius: 10,
          obscure: true,
          leading: Icon(LucideIcons.keyRound, size: 15, color: t.t2),
          padding: const EdgeInsets.only(left: 11, right: 12),
          onSubmitted: (_) => _add(),
        ),
        const SizedBox(height: 7),
        Padding(
          padding: const EdgeInsets.only(left: 2),
          child: Text('Some mail providers give you a special app password for this. Use that one if yours does.', style: t.caption),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: Pressable(
            onTap: () => setState(() => _more = !_more),
            label: 'Other settings',
            builder: (context, s) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedRotation(
                    turns: _more ? .25 : 0,
                    duration: const Duration(milliseconds: 220),
                    curve: WMotion.easeOut,
                    child: Icon(LucideIcons.chevronRight, size: 13, color: t.t2),
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text('Other settings', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label.copyWith(color: s.hovered ? t.tx : t.t2)),
                  ),
                  if (_known == true && !_more) ...[
                    const SizedBox(width: 8),
                    Icon(LucideIcons.check, size: 12, color: t.ok).pop(origin: Alignment.center),
                    const SizedBox(width: 4),
                    Flexible(child: Text('Filled in for you', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption.copyWith(color: t.ok))),
                  ],
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 260),
          curve: WMotion.easeOut,
          alignment: Alignment.topCenter,
          child: !_more
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_known == false)
                        Padding(
                          padding: const EdgeInsets.only(left: 2, bottom: 10),
                          child: Text('We do not know this mail provider. Ask them for these two server names.', style: t.caption),
                        ),
                      const _Label('Your name'),
                      _small(_name, 'Shown on mail you send'),
                      const SizedBox(height: 10),
                      const _Label('Incoming mail server'),
                      _server(_inHost, _inPort, 'mail.example.com'),
                      const SizedBox(height: 10),
                      const _Label('Outgoing mail server'),
                      _server(_outHost, _outPort, 'mail.example.com'),
                    ],
                  ).animate().fadeIn(duration: const Duration(milliseconds: 200)),
                ),
        ),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(padding: const EdgeInsets.only(top: 2, left: 2), child: Icon(LucideIcons.lockOpen, size: 12, color: t.t2)),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                'Email goes through your mail provider, so it is not encrypted end to end like your chats and calls.',
                style: t.caption.copyWith(height: 1.4),
              ),
            ),
          ],
        ),
        if (_problem != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(padding: const EdgeInsets.only(top: 2), child: Icon(LucideIcons.circleAlert, size: 13, color: t.bad)),
                const SizedBox(width: 7),
                Expanded(child: Text(_problem!, style: t.small.copyWith(color: t.bad))),
              ],
            ).animate(key: ValueKey(_problem)).fadeIn(duration: WMotion.fast).shakeX(hz: 4, amount: 3, duration: const Duration(milliseconds: 320)),
          ),
        const SizedBox(height: 18),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (widget.sheet) ...[
              WButton(label: 'Cancel', height: 32, radius: 8, onTap: () => ref.set(mailAddingProvider, false)),
              const SizedBox(width: 8),
            ],
            Dimmed(
              off: _busy,
              child: WButton(label: _busy ? 'Checking…' : 'Add account', primary: true, height: 32, radius: 8, onTap: _add),
            ),
          ],
        ),
      ],
    );

    final card = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: widget.sheet
          ? PopPanel(radius: 18, child: Padding(padding: const EdgeInsets.fromLTRB(28, 26, 28, 22), child: form))
          : GlassPanel(radius: 18, padding: const EdgeInsets.fromLTRB(28, 28, 28, 22), child: form),
    );

    final body = Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: widget.sheet
            ? card
                .animate()
                .fadeIn(duration: const Duration(milliseconds: 160))
                .scale(begin: const Offset(.96, .96), end: const Offset(1, 1), duration: const Duration(milliseconds: 320), curve: WMotion.spring)
            : card.rise(),
      ),
    );
    if (!widget.sheet) return body;
    return Stack(
      children: [
        Positioned.fill(child: ColoredBox(color: t.scrim).animate().fadeIn(duration: const Duration(milliseconds: 180))),
        body,
      ],
    );
  }

  Widget _small(TextEditingController c, String hint) =>
      WField(controller: c, height: 32, radius: 9, hint: hint, padding: const EdgeInsets.symmetric(horizontal: 10));

  Widget _server(TextEditingController host, TextEditingController port, String hint) => Row(
        children: [
          Expanded(
            child: WField(
              controller: host,
              height: 32,
              radius: 9,
              hint: hint,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              onChanged: (_) => _serversTyped = true,
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 74,
            child: Tooltip(
              message: 'Port',
              child: WField(controller: port, height: 32, radius: 9, hint: 'Port', padding: const EdgeInsets.symmetric(horizontal: 10)),
            ),
          ),
        ],
      );
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 7),
        child: Text(text, style: context.wt.label.copyWith(color: context.wt.t2)),
      );
}
