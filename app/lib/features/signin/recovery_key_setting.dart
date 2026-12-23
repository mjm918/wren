import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/surfaces.dart';
import 'auth_backend.dart';
import 'recovery_key_card.dart';
import 'signin_controller.dart';

/// What Settings knows about the recovery key.
class RecoveryKeyInfo {
  const RecoveryKeyInfo({this.state = RecoveryKeyState.unknown, this.making = false, this.newKey, this.copied = false, this.made = false, this.error});

  final RecoveryKeyState state;
  final bool making;

  /// A key that was just made here. It is kept (in memory only) until the
  /// person says they saved it, because it cannot be shown a second time.
  final String? newKey;
  final bool copied;

  /// A key was made here, so there is one, whatever [state] says right now.
  final bool made;
  final String? error;

  bool get showKey => making || newKey != null;
  bool get hasKey => made || state == RecoveryKeyState.enabled || state == RecoveryKeyState.incomplete;
}

class RecoveryKeyController extends Notifier<RecoveryKeyInfo> {
  @override
  RecoveryKeyInfo build() {
    // Another person signed in: forget everything about the last one.
    ref.watch(sessionProvider);
    final sub = ref.watch(authBackendProvider).watchRecoveryKey().listen(
      // Once the core itself says there is a key, it is the one to believe,
      // also when it later says the key is gone.
      (s) => state = _with(state: s, made: s == RecoveryKeyState.enabled ? false : null, error: state.error),
      // Not signed in, or the core is gone. The state stays as it is.
      onError: (Object _) {},
    );
    ref.onDispose(() => unawaited(sub.cancel()));
    return const RecoveryKeyInfo();
  }

  RecoveryKeyInfo _with({RecoveryKeyState? state, bool? making, String? newKey, bool? copied, bool? made, String? error}) => RecoveryKeyInfo(
        state: state ?? this.state.state,
        making: making ?? this.state.making,
        newKey: newKey ?? this.state.newKey,
        copied: copied ?? this.state.copied,
        made: made ?? this.state.made,
        error: error,
      );

  Future<void> make() async {
    if (state.showKey) return;
    state = _with(making: true);
    try {
      final key = await ref.read(authBackendProvider).createRecoveryKey();
      if (ref.mounted) state = _with(making: false, newKey: key, made: true);
    } on Object catch (e) {
      if (ref.mounted) state = _with(making: false, error: _say(e));
    }
  }

  String _say(Object e) {
    if (e is! AuthProblem) return 'Something went wrong. Try again.';
    // The core says "enter your recovery key instead", but there is no place
    // for that in Settings.
    if (e.code == 'BackupExists') return 'This account already has a backup, so a new key cannot be made here.';
    return e.message;
  }

  void markCopied() => state = _with(copied: true);

  /// The person kept the key somewhere. It is not shown again.
  void saved() => state = RecoveryKeyInfo(state: state.state, made: true);
}

final recoveryKeyProvider = NotifierProvider<RecoveryKeyController, RecoveryKeyInfo>(RecoveryKeyController.new);

/// The recovery key part of Settings, under the account:
/// a warning with a button when there is no key, the new key once it is
/// made, and one quiet line when there is one.
class RecoveryKeySetting extends ConsumerWidget {
  const RecoveryKeySetting({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final k = ref.watch(recoveryKeyProvider);
    final c = ref.read(recoveryKeyProvider.notifier);

    final Widget child;
    if (k.showKey) {
      child = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RecoveryKeyCard(recoveryKey: k.newKey, copied: k.copied, onCopied: c.markCopied),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: _line(t, 'This key is shown only once. Save it now.')),
              const SizedBox(width: 10),
              Opacity(
                opacity: k.newKey == null ? .45 : 1,
                child: WButton(label: 'I saved it', primary: true, onTap: k.newKey == null ? null : c.saved),
              ),
            ],
          ),
        ],
      );
    } else if (k.hasKey) {
      child = _line(t, 'Recovery key: set');
    } else if (k.state == RecoveryKeyState.disabled) {
      child = WCard(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Row(
          children: [
            // As wide as the face in the card above, so the words line up.
            SizedBox(width: 36, child: Icon(WIcons.triangleAlert, size: 20, color: t.warn)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('No recovery key yet', style: t.bodyStrong.copyWith(height: 1.3)),
                  const SizedBox(height: 1),
                  Text('Without it you cannot read old chats after you lose this $deviceWord.', style: t.caption.copyWith(height: 1.4)),
                  if (k.error != null) ...[
                    const SizedBox(height: 3),
                    Text(k.error!, style: t.caption.copyWith(height: 1.4, color: t.bad)),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            WButton(label: 'Make a recovery key', primary: true, onTap: c.make),
          ],
        ),
      );
    } else {
      // Not known yet. The empty line keeps the place of 'Recovery key: set',
      // so nothing below moves when the answer comes.
      child = _line(t, '');
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      // A click here swaps one part for another of a different height. The
      // rest of Settings slides to its new place and does not jump.
      // The key starts this over when the first answer comes in, so what
      // is true when Settings opens is just there, with no slide.
      child: AnimatedSize(
        key: ValueKey(k.state == RecoveryKeyState.unknown),
        duration: WMotion.open,
        curve: WMotion.easeOut,
        alignment: Alignment.topCenter,
        child: child,
      ),
    );
  }

  Widget _line(WrenTokens t, String text) => Padding(
        padding: const EdgeInsets.only(left: 2),
        child: Text(text, style: t.caption.copyWith(height: 1.4)),
      );
}
