import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../shell/sidebar.dart' show fakeTrafficLightsProvider;
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../ai/ai_setup_card.dart';
import 'auth_backend.dart';
import 'signin_controller.dart';

/// The four sign-in steps in one floating card.
class SignInScreen extends ConsumerWidget {
  const SignInScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final s = ref.watch(signInProvider);
    final fakeLights = ref.watch(fakeTrafficLightsProvider);

    return Scaffold(
      body: WindowGround(
        child: Stack(
          children: [
            const Positioned(top: 0, left: 0, right: 0, height: 52, child: DragToMoveArea(child: SizedBox.expand())),
            if (fakeLights) const Positioned(left: 22, top: 22, child: _Lights()),
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 56, 16, 40),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 460),
                      child: GlassPanel(
                        radius: 20,
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Center(child: _AppTile()),
                            const SizedBox(height: 18),
                            Stack(
                              children: [
                                AnimatedSize(
                                  duration: const Duration(milliseconds: 320),
                                  curve: WMotion.easeOut,
                                  alignment: Alignment.topCenter,
                                  child: AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 380),
                                    reverseDuration: const Duration(milliseconds: 120),
                                    switchInCurve: WMotion.easeOut,
                                    layoutBuilder: (current, previous) => Stack(
                                      alignment: Alignment.topCenter,
                                      children: [...previous, ?current],
                                    ),
                                    transitionBuilder: (child, a) => FadeTransition(
                                      opacity: a,
                                      child: SlideTransition(
                                        position: Tween(begin: Offset(s.forward ? .06 : -.06, 0), end: Offset.zero).animate(a),
                                        child: child,
                                      ),
                                    ),
                                    child: KeyedSubtree(
                                      key: ValueKey('${s.step}-${s.passwordMode}'),
                                      child: switch (s.step) {
                                        0 => const _TeamStep(),
                                        1 => s.passwordMode ? const _PasswordStep() : const _PasskeyStep(),
                                        2 => const _DeviceStep(),
                                        _ => const _AiStep(),
                                      },
                                    ),
                                  ),
                                ),
                                Positioned(left: 0, bottom: 13, child: _Dots(step: s.step)),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ).rise(0),
                    const SizedBox(height: 18),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(LucideIcons.lock, size: 12, color: t.t2),
                        const SizedBox(width: 6),
                        Flexible(child: Text('Open source. Encrypted end to end.', style: t.caption)),
                      ],
                    ).rise(6),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Lights extends StatelessWidget {
  const _Lights();
  @override
  Widget build(BuildContext context) {
    Widget dot(Color c) => Container(
          width: 12,
          height: 12,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: const Color(0x33000000), width: .5)),
        );
    return Row(children: [dot(const Color(0xFFFF5F57)), dot(const Color(0xFFFEBC2E)), dot(const Color(0xFF28C840))]);
  }
}

class _AppTile extends StatelessWidget {
  const _AppTile();
  @override
  Widget build(BuildContext context) => Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(15),
          gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF505058), Color(0xFF222226)]),
          border: Border.all(color: const Color(0x80000000), width: .5),
          boxShadow: const [BoxShadow(color: Color(0x3D000000), blurRadius: 18, offset: Offset(0, 8))],
        ),
        child: const Icon(LucideIcons.bird, size: 30, color: Colors.white),
      );
}

class _Dots extends StatelessWidget {
  const _Dots({required this.step});
  final int step;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Semantics(
      label: 'Step ${step + 1} of 4',
      child: Row(
        children: [
          for (var i = 0; i < 4; i++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 400),
              curve: WMotion.spring,
              width: i == step ? 14 : 6,
              height: 6,
              margin: const EdgeInsets.only(right: 6),
              decoration: BoxDecoration(
                color: i == step ? t.accent : (i < step ? t.t3 : t.f4),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
        ],
      ),
    );
  }
}

/// Title, one line under it, the body, then the buttons on the right.
class _Step extends StatelessWidget {
  const _Step({required this.title, required this.sub, required this.body, required this.actions, this.error});
  final String title;
  final String sub;
  final Widget body;
  final List<Widget> actions;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, textAlign: TextAlign.center, style: t.title.copyWith(fontSize: 22, letterSpacing: -.3, height: 1.2)),
        const SizedBox(height: 6),
        Text(sub, textAlign: TextAlign.center, style: t.body.copyWith(color: t.t2)),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 246),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                body,
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(padding: const EdgeInsets.only(top: 2), child: Icon(LucideIcons.circleAlert, size: 13, color: t.bad)),
                        const SizedBox(width: 7),
                        Expanded(child: Text(error!, style: t.small.copyWith(color: t.bad))),
                      ],
                    ),
                  ).animate().fadeIn(duration: WMotion.fast).shakeX(hz: 4, amount: 3, duration: const Duration(milliseconds: 320)),
              ],
            ),
          ),
        ),
        // The step dots sit on the left of this row (drawn by the card).
        Padding(
          padding: const EdgeInsets.only(left: 56),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: actions,
          ),
        ),
      ],
    );
  }
}

Widget _big(String label, {VoidCallback? onTap, bool primary = false, IconData? trailing, bool enabled = true}) => AnimatedOpacity(
      duration: WMotion.fast,
      opacity: enabled ? 1 : .45,
      child: WButton(
        label: label,
        primary: primary,
        height: 32,
        radius: 8,
        onTap: enabled ? onTap : null,
        trailing: trailing == null ? null : Icon(trailing, size: 15, color: primary ? Colors.white : null),
      ),
    );

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 8),
        child: Text(text, style: context.wt.label.copyWith(color: context.wt.t2)),
      );
}

// Step 1: the team's address.

class _TeamStep extends ConsumerStatefulWidget {
  const _TeamStep();
  @override
  ConsumerState<_TeamStep> createState() => _TeamStepState();
}

class _TeamStepState extends ConsumerState<_TeamStep> {
  late final _text = TextEditingController(text: ref.read(signInProvider).address);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final s = ref.watch(signInProvider);
    final c = ref.read(signInProvider.notifier);
    return _Step(
      title: 'Join your team',
      sub: 'Type the address your team gave you.',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _FieldLabel('Team address'),
          WField(
            controller: _text,
            autofocus: true,
            radius: 10,
            hint: 'team.example.com',
            leading: Icon(LucideIcons.globe, size: 15, color: t.t2),
            padding: const EdgeInsets.only(left: 11, right: 12),
            onChanged: c.setAddress,
            onSubmitted: (_) => c.continueFromTeam(),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 260),
            curve: WMotion.easeOut,
            alignment: Alignment.topCenter,
            child: switch (s.lookup) {
              Lookup.idle => const SizedBox(width: double.infinity),
              Lookup.looking => const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: WCard(
                    padding: EdgeInsets.fromLTRB(14, 17, 14, 17),
                    child: ShimmerText('Looking for your team…'),
                  ),
                ),
              Lookup.failed => Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: WCard(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                    child: Row(
                      children: [
                        Icon(LucideIcons.circleAlert, size: 16, color: t.warn),
                        const SizedBox(width: 10),
                        Expanded(child: Text(s.lookupError ?? 'Could not reach this address.', style: t.body)),
                      ],
                    ),
                  ),
                ),
              Lookup.found => Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _TeamCard(server: s.server!).rise(0),
                ),
            },
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(padding: const EdgeInsets.only(left: 2, top: 2), child: Icon(LucideIcons.lock, size: 12, color: t.t2)),
              const SizedBox(width: 7),
              Expanded(child: Text('Your team runs its own server. Wren has no server of its own.', style: t.caption)),
            ],
          ),
        ],
      ),
      actions: [_big('Continue', primary: true, enabled: s.lookup == Lookup.found, onTap: c.continueFromTeam)],
    );
  }
}

class _TeamCard extends StatelessWidget {
  const _TeamCard({required this.server});
  final ServerInfo server;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return WCard(
      padding: const EdgeInsets.fromLTRB(11, 10, 14, 10),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF4A4A50), Color(0xFF2C2C30)]),
              border: Border.all(color: const Color(0x66000000), width: .5),
            ),
            child: Text(
              server.name.isEmpty ? '?' : server.name.characters.first.toUpperCase(),
              style: const TextStyle(fontSize: 15, height: 1, fontWeight: FontWeight.w700, color: Colors.white),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(server.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong.copyWith(height: 1.3)),
                Text('Run by your team.', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
              ],
            ),
          ),
          const SizedBox(width: 8),
          const PulseDot(),
          const SizedBox(width: 7),
          Text('Online', style: t.caption),
        ],
      ),
    );
  }
}

// Step 2: sign in. A passkey through the team's sign-in server, or a password.

class _PasskeyStep extends ConsumerWidget {
  const _PasskeyStep();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final s = ref.watch(signInProvider);
    final c = ref.read(signInProvider.notifier);
    return _Step(
      title: 'Sign in with a passkey',
      sub: 'No password. Your $deviceWord shows it is you.',
      error: s.error,
      body: Column(
        children: [
          SizedBox(
            width: 72,
            height: 72,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: s.signedIn
                  ? Container(
                      key: const ValueKey('ok'),
                      decoration: BoxDecoration(color: t.ok, shape: BoxShape.circle),
                      child: const Icon(LucideIcons.check, size: 32, color: Colors.white),
                    ).pop(origin: Alignment.center)
                  : Stack(
                      key: const ValueKey('idle'),
                      children: [
                        const Positioned.fill(child: _Ring(delayMs: 0)),
                        const Positioned.fill(child: _Ring(delayMs: 1300)),
                        Container(
                          decoration: BoxDecoration(color: t.f2, shape: BoxShape.circle, border: Border.all(color: t.line2, width: .5)),
                          alignment: Alignment.center,
                          child: Icon(LucideIcons.fingerprint, size: 32, color: t.accentText),
                        ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            s.signedIn ? 'You are in' : (s.busy ? 'Waiting for your browser…' : 'Use your passkey'),
            style: t.bodyStrong,
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.shieldCheck, size: 12, color: t.t2),
              const SizedBox(width: 6),
              Flexible(child: Text("Checked by your team's sign-in server", style: t.caption)),
            ],
          ),
          if (s.server?.password ?? false)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: _Link('Use a password instead', onTap: c.togglePassword),
            ),
        ],
      ),
      actions: [
        _big('Back', onTap: c.back, enabled: !s.busy),
        _big(s.busy ? 'Waiting…' : 'Use passkey', primary: true, enabled: !s.busy, onTap: c.useBrowser),
      ],
    );
  }
}

class _Ring extends StatelessWidget {
  const _Ring({required this.delayMs});
  final int delayMs;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Container(
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: context.wt.accentText, width: 1.5)),
        )
            .animate(delay: Duration(milliseconds: delayMs), onPlay: (c) => c.repeat())
            .scaleXY(begin: 1, end: 1.55, duration: const Duration(milliseconds: 2600), curve: WMotion.easeOut)
            .fade(begin: .5, end: 0, duration: const Duration(milliseconds: 2600), curve: WMotion.easeOut),
      );
}

class _Link extends StatelessWidget {
  const _Link(this.text, {required this.onTap});
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
        onTap: onTap,
        radius: 4,
        builder: (context, s) => Text(
          text,
          style: context.wt.small.copyWith(
            color: context.wt.accentText,
            decoration: s.hovered ? TextDecoration.underline : TextDecoration.none,
            decorationColor: context.wt.accentText,
          ),
        ),
      );
}

class _PasswordStep extends ConsumerStatefulWidget {
  const _PasswordStep();
  @override
  ConsumerState<_PasswordStep> createState() => _PasswordStepState();
}

class _PasswordStepState extends ConsumerState<_PasswordStep> {
  final _name = TextEditingController();
  final _pass = TextEditingController();
  final _code = TextEditingController();
  final _passFocus = FocusNode();

  @override
  void dispose() {
    _name.dispose();
    _pass.dispose();
    _code.dispose();
    _passFocus.dispose();
    super.dispose();
  }

  void _go() => ref.read(signInProvider.notifier).usePassword(_name.text, _pass.text, signUpCode: _code.text);

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final s = ref.watch(signInProvider);
    final c = ref.read(signInProvider.notifier);
    final hasBrowser = s.server?.browser.isNotEmpty ?? false;
    return _Step(
      title: s.createMode ? 'Create your account' : 'Sign in',
      sub: 'On ${s.server?.name ?? 'your team server'}.',
      error: s.error,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _FieldLabel('Name'),
          WField(
            controller: _name,
            autofocus: true,
            radius: 10,
            hint: 'aina',
            leading: Icon(LucideIcons.users, size: 15, color: t.t2),
            padding: const EdgeInsets.only(left: 11, right: 12),
            onSubmitted: (_) => _passFocus.requestFocus(),
          ),
          const SizedBox(height: 12),
          const _FieldLabel('Password'),
          WField(
            controller: _pass,
            focusNode: _passFocus,
            radius: 10,
            obscure: true,
            leading: Icon(LucideIcons.keyRound, size: 15, color: t.t2),
            padding: const EdgeInsets.only(left: 11, right: 12),
            onSubmitted: (_) => _go(),
          ),
          if (s.createMode) ...[
            const SizedBox(height: 12),
            const _FieldLabel('Sign-up code from your team'),
            WField(
              controller: _code,
              radius: 10,
              leading: Icon(LucideIcons.shieldCheck, size: 15, color: t.t2),
              padding: const EdgeInsets.only(left: 11, right: 12),
              onSubmitted: (_) => _go(),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 14,
            runSpacing: 6,
            children: [
              _Link(s.createMode ? 'I already have an account' : 'New here? Create an account', onTap: c.toggleCreate),
              if (hasBrowser) _Link('Use a passkey instead', onTap: c.togglePassword),
            ],
          ),
        ],
      ),
      actions: [
        _big('Back', onTap: c.back, enabled: !s.busy),
        _big(s.busy ? 'One moment…' : (s.createMode ? 'Create account' : 'Sign in'), primary: true, enabled: !s.busy, onTap: _go),
      ],
    );
  }
}

// Step 3: check this device, or keep the new recovery key.

class _DeviceStep extends ConsumerStatefulWidget {
  const _DeviceStep();
  @override
  ConsumerState<_DeviceStep> createState() => _DeviceStepState();
}

class _DeviceStepState extends ConsumerState<_DeviceStep> {
  final _key = TextEditingController();

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final s = ref.watch(signInProvider);
    final c = ref.read(signInProvider.notifier);
    final first = s.trust == DeviceTrust.firstDevice;

    final Widget body;
    final List<Widget> actions;
    if (first) {
      body = WCard(
        padding: const EdgeInsets.fromLTRB(14, 11, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Recovery key', style: t.body.copyWith(fontWeight: FontWeight.w500, height: 1.35)),
                      if (s.recoveryKey == null)
                        const ShimmerText('Making your key…')
                      else
                        SelectableText(
                          s.recoveryKey!,
                          style: TextStyle(
                            fontFamily: Platform.isMacOS ? 'Menlo' : 'Consolas',
                            fontFamilyFallback: const ['SF Mono', 'Consolas', 'monospace'],
                            fontSize: 12.5,
                            height: 1.4,
                            letterSpacing: .2,
                            color: t.tx,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                WButton(
                  label: s.keyCopied ? 'Copied' : 'Copy',
                  icon: s.keyCopied ? LucideIcons.check : null,
                  onTap: s.recoveryKey == null
                      ? null
                      : () {
                          Clipboard.setData(ClipboardData(text: s.recoveryKey!));
                          c.markKeyCopied();
                        },
                ),
              ],
            ),
            const SizedBox(height: 7),
            Text('Keep it safe. It opens your chats if you lose every device.', style: t.caption),
          ],
        ),
      );
      actions = [_big('I saved it', primary: true, enabled: s.recoveryKey != null, onTap: c.continueFromDevice)];
    } else if (s.typeKey) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _FieldLabel('Recovery key'),
          WField(
            controller: _key,
            autofocus: true,
            radius: 10,
            leading: Icon(LucideIcons.keyRound, size: 15, color: t.t2),
            padding: const EdgeInsets.only(left: 11, right: 12),
            onSubmitted: c.useRecoveryKey,
          ),
          const SizedBox(height: 12),
          Align(alignment: Alignment.centerLeft, child: _Link('Check with another device instead', onTap: c.startCheck)),
        ],
      );
      actions = [_big(s.busy ? 'One moment…' : 'Unlock', primary: true, enabled: !s.busy, onTap: () => c.useRecoveryKey(_key.text))];
    } else {
      final symbols = s.checkSymbols;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WCard(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
            child: Column(
              children: [
                if (symbols == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 22),
                    child: ShimmerText(s.checkWaiting ? 'Open Wren on your other device and accept…' : 'Starting the check…'),
                  )
                else ...[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      PulseDot(color: t.accentText),
                      const SizedBox(width: 7),
                      Flexible(child: Text('Do these match your other device?', style: t.caption)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final (i, sym) in symbols.indexed) _CodeTile(symbol: sym, big: symbols.length <= 3).pop(delayMs: 80 + 70 * i, origin: Alignment.center),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Align(alignment: Alignment.centerLeft, child: _Link('No other device? Use your recovery key', onTap: () => c.showKeyEntry(true))),
        ],
      );
      actions = [
        _big("They don't match", enabled: symbols != null && !s.busy, onTap: () => c.answerCheck(match: false)),
        _big('They match', primary: true, enabled: symbols != null && !s.busy, onTap: () => c.answerCheck(match: true)),
      ];
    }

    return _Step(
      title: 'Check this $deviceWord',
      sub: 'This keeps everyone else out of your chats.',
      error: s.error,
      body: body,
      actions: actions,
    );
  }
}

class _CodeTile extends StatelessWidget {
  const _CodeTile({required this.symbol, required this.big});
  final CheckSymbol symbol;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final tile = Container(
      width: big ? 78 : 46,
      height: big ? 58 : 46,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: t.f1, borderRadius: BorderRadius.circular(12), border: Border.all(color: t.line, width: .5)),
      child: Text(
        symbol.symbol,
        style: TextStyle(
          fontSize: big ? (symbol.symbol.length > 2 ? 24 : 30) : 24,
          height: 1.1,
          fontWeight: FontWeight.w700,
          letterSpacing: -.5,
          color: t.tx,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    if (symbol.label.isEmpty) return tile;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [tile, const SizedBox(height: 4), Text(symbol.label, style: t.caption)],
    );
  }
}

// Step 4: connect AI. All optional.

class _AiStep extends ConsumerStatefulWidget {
  const _AiStep();
  @override
  ConsumerState<_AiStep> createState() => _AiStepState();
}

class _AiStepState extends ConsumerState<_AiStep> {
  String? _error;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final c = ref.read(signInProvider.notifier);
    return _Step(
      title: 'Connect AI',
      sub: 'Pick what Wren may use. You bring the keys.',
      error: _error,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AiSetupCard(onError: (e) => setState(() => _error = e)),
          const SizedBox(height: 10),
          Text('You can skip this. Wren works without AI.', textAlign: TextAlign.center, style: t.caption),
        ],
      ),
      actions: [_big('Open Wren', primary: true, trailing: LucideIcons.arrowRight, onTap: c.finish)],
    );
  }
}
