import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/ai/ai_setup.dart';
import '../features/ai/ai_setup_card.dart';
import '../features/search/search_settings.dart';
import '../features/signin/recovery_key_setting.dart';
import '../features/signin/signin_controller.dart';
import '../state/app_state.dart';
import '../theme/tokens.dart';
import '../updates/update_views.dart';
import '../widgets/avatar.dart';
import '../widgets/controls.dart';
import '../widgets/icons.dart';
import '../widgets/surfaces.dart';

/// Settings: who you are, how the app looks, updates, what AI it may use,
/// and search.
class SettingsSheet extends ConsumerStatefulWidget {
  const SettingsSheet({super.key});

  @override
  ConsumerState<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends ConsumerState<SettingsSheet> {
  String? _aiError;
  bool _confirmOut = false;
  bool _leaving = false;

  void _close() => ref.set(settingsOpenProvider, false);

  Future<void> _signOut() async {
    setState(() => _leaving = true);
    try {
      await ref.read(authBackendProvider).signOut();
    } on Object {
      // Even if the server cannot be reached, this device forgets the session.
    }
    if (!mounted) return;
    // Start from zero, so nothing of this person stays in memory.
    final restart = ref.read(appRestartProvider);
    if (restart != null) return restart();
    ref.invalidate(signInProvider);
    ref.set(settingsOpenProvider, false);
    ref.set(sessionProvider, null);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final account = ref.watch(sessionProvider);
    final me = ref.watch(chatRepositoryProvider).me;
    final name = account?.name ?? me.name;
    final mode = ref.watch(themeModeProvider);
    final ai = ref.watch(aiSetupProvider);
    const modes = [ThemeMode.system, ThemeMode.light, ThemeMode.dark];

    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            onTap: _close,
            child: ColoredBox(color: t.scrim),
          ).animate().fadeIn(duration: const Duration(milliseconds: 90)),
        ),
        Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: PopPanel(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: 48,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 18, right: 10),
                        child: Row(
                          children: [
                            Expanded(child: Text('Settings', style: t.title)),
                            WIconButton(icon: WIcons.x, label: 'Close settings', onTap: _close),
                          ],
                        ),
                      ),
                    ),
                    const Hairline(),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _Label('You'),
                            WCard(
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                              child: Row(
                                children: [
                                  Avatar(name: name, color: avatarColors[3], size: 36),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong.copyWith(height: 1.3)),
                                        Text(
                                          account == null ? me.team : '${account.userId} · ${account.serverName}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: t.caption,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  if (_confirmOut) ...[
                                    WButton(label: 'Cancel', onTap: _leaving ? null : () => setState(() => _confirmOut = false)),
                                    const SizedBox(width: 6),
                                    WButton(label: _leaving ? 'Signing out…' : 'Yes, sign out', danger: true, onTap: _leaving ? null : _signOut),
                                  ] else
                                    WButton(label: 'Sign out', onTap: () => setState(() => _confirmOut = true)),
                                ],
                              ),
                            ),
                            if (_confirmOut)
                              Padding(
                                padding: const EdgeInsets.only(top: 8, left: 2),
                                child: Text(
                                  'Keep your recovery key. You need it to read old chats when you sign in again.',
                                  style: t.caption.copyWith(height: 1.4),
                                ),
                              ),
                            const RecoveryKeySetting(),
                            const SizedBox(height: 18),
                            _Label('Look'),
                            WCard(
                              padding: const EdgeInsets.fromLTRB(12, 9, 9, 9),
                              child: Row(
                                children: [
                                  Expanded(child: Text('Light or dark', style: t.body)),
                                  SizedBox(
                                    width: 230,
                                    child: Segmented(
                                      items: const ['Auto', 'Light', 'Dark'],
                                      index: modes.indexOf(mode),
                                      onChanged: (i) => ref.set(themeModeProvider, modes[i]),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 18),
                            _Label('Updates'),
                            const UpdateSettings(),
                            const SizedBox(height: 18),
                            _Label('AI and voice'),
                            AiSetupCard(canRemove: true, onError: (e) => setState(() => _aiError = e)),
                            if (ai.localModel != null && ai.serviceAdded) ...[
                              const SizedBox(height: 8),
                              WCard(
                                padding: const EdgeInsets.fromLTRB(12, 9, 9, 9),
                                child: Row(
                                  children: [
                                    Expanded(child: Text('Answer with', style: t.body)),
                                    SizedBox(
                                      width: 230,
                                      child: Segmented(
                                        items: ['This $deviceWord', 'The service'],
                                        index: ai.useLocal ? 0 : 1,
                                        onChanged: (i) => ref.read(aiSetupProvider.notifier).preferLocal(i == 0),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            Padding(
                              padding: const EdgeInsets.only(top: 8, left: 2),
                              child: Text(
                                _aiError ?? (ai.hasTeam ? 'One key works for the whole team. AI only sees what you pick.' : 'Keys stay on this $deviceWord. AI only sees what you pick.'),
                                style: t.caption.copyWith(height: 1.4, color: _aiError == null ? null : t.bad),
                              ),
                            ),
                            const SearchSettings(),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              )
                  .animate()
                  .fadeIn(duration: const Duration(milliseconds: 90))
                  .scale(begin: const Offset(.97, .97), end: const Offset(1, 1), duration: WMotion.open, curve: WMotion.easeOut),
            ),
          ),
        ),
      ],
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(left: 2, bottom: 7),
        child: Text(text, style: context.wt.captionStrong),
      );
}
