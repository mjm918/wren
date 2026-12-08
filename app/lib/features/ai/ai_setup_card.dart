import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/surfaces.dart';
import 'ai_setup.dart';

/// The three ways to connect AI: a model on this computer, any OpenAI-style
/// service, and ElevenLabs voice. Used in sign-in and in Settings.
class AiSetupCard extends ConsumerStatefulWidget {
  const AiSetupCard({super.key, this.onError, this.canRemove = false});

  /// Gets the problem to show, or null when it is gone.
  final ValueChanged<String?>? onError;

  /// Settings lets you take a key out again. Sign-in does not need that.
  final bool canRemove;

  @override
  ConsumerState<AiSetupCard> createState() => _AiSetupCardState();
}

class _AiSetupCardState extends ConsumerState<AiSetupCard> {
  final _url = TextEditingController();
  final _key = TextEditingController();
  final _model = TextEditingController();
  final _voice = TextEditingController();
  String? _open; // 'service' or 'voice'
  bool _busy = false;

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    _model.dispose();
    _voice.dispose();
    super.dispose();
  }

  Future<void> _save(Future<void> Function() run) async {
    setState(() => _busy = true);
    widget.onError?.call(null);
    try {
      await run();
      if (mounted) {
        setState(() => _open = null);
        _key.clear();
        _voice.clear();
      }
    } on Object catch (e) {
      if (mounted) widget.onError?.call(e is AiSetupProblem ? e.message : 'Could not save. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggle(String what) {
    widget.onError?.call(null);
    setState(() => _open = _open == what ? null : what);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final ai = ref.watch(aiSetupProvider);
    final setup = ref.read(aiSetupProvider.notifier);
    final kept = ref.watch(secretsNoteProvider);

    Widget added(VoidCallback remove) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.canRemove) ...[
              WButton(label: 'Remove', onTap: remove),
              const SizedBox(width: 10),
            ] else ...[
              Text('Added', style: t.label),
              const SizedBox(width: 8),
            ],
            const SetupTick(),
          ],
        );

    return WCard(
      child: Column(
        children: [
          _AiRow(
            icon: LucideIcons.laptop,
            title: 'On this $deviceWord',
            sub: switch (ai.local) {
              LocalState.looking => 'Looking for a model on this $deviceWord.',
              LocalState.found => 'Found. Nothing leaves this $deviceWord.',
              LocalState.none => 'No model found. Start Ollama or LM Studio.',
            },
            trailing: switch (ai.local) {
              LocalState.looking => const ShimmerText('Looking…'),
              LocalState.found => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 120),
                      child: Text(ai.localModel!.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label),
                    ),
                    const SizedBox(width: 8),
                    const SetupTick(),
                  ],
                ),
              LocalState.none => WButton(label: 'Look again', onTap: setup.lookForLocal),
            },
          ),
          const Hairline(indent: 56),
          _AiRow(
            icon: LucideIcons.cloud,
            title: 'Any OpenAI-style service',
            sub: ai.serviceAdded ? '${Uri.tryParse(ai.serviceUrl ?? '')?.host ?? ''} · ${ai.serviceModel}' : 'Paste a web address and a key.',
            trailing: ai.serviceAdded ? added(setup.removeService) : WButton(label: _open == 'service' ? 'Close' : 'Add key', onTap: () => _toggle('service')),
          ),
          _Expand(
            open: _open == 'service' && !ai.serviceAdded,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  WField(controller: _url, height: 32, radius: 9, hint: 'Web address, like https://api.openai.com/v1', padding: const EdgeInsets.symmetric(horizontal: 10)),
                  const SizedBox(height: 8),
                  WField(controller: _key, height: 32, radius: 9, obscure: true, hint: 'Key', padding: const EdgeInsets.symmetric(horizontal: 10)),
                  if (kept != null) ...[const SizedBox(height: 6), _KeptNote(kept)],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: WField(controller: _model, height: 32, radius: 9, hint: 'Model (empty picks the first one)', padding: const EdgeInsets.symmetric(horizontal: 10)),
                      ),
                      const SizedBox(width: 8),
                      WButton(
                        label: _busy ? 'Checking…' : 'Save',
                        primary: true,
                        height: 32,
                        radius: 8,
                        onTap: _busy ? null : () => _save(() => setup.addService(baseUrl: _url.text, key: _key.text, model: _model.text)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const Hairline(indent: 56),
          _AiRow(
            icon: LucideIcons.audioLines,
            title: 'ElevenLabs voice',
            sub: 'Live captions, read aloud, voice chat.',
            trailing: ai.voiceAdded ? added(setup.removeVoice) : WButton(label: _open == 'voice' ? 'Close' : 'Add key', onTap: () => _toggle('voice')),
          ),
          _Expand(
            open: _open == 'voice' && !ai.voiceAdded,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: WField(controller: _voice, height: 32, radius: 9, obscure: true, hint: 'ElevenLabs key', padding: const EdgeInsets.symmetric(horizontal: 10)),
                  ),
                  const SizedBox(width: 8),
                  WButton(
                    label: _busy ? 'Checking…' : 'Save',
                    primary: true,
                    height: 32,
                    radius: 8,
                    onTap: _busy ? null : () => _save(() => setup.addVoice(_voice.text)),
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

class _Expand extends StatelessWidget {
  const _Expand({required this.open, required this.child});
  final bool open;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSize(
        duration: const Duration(milliseconds: 260),
        curve: WMotion.easeOut,
        alignment: Alignment.topCenter,
        child: open ? child.animate().fadeIn(duration: const Duration(milliseconds: 200)) : const SizedBox(width: double.infinity),
      );
}

/// The small green tick for "this is set up".
class SetupTick extends StatelessWidget {
  const SetupTick({super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(color: context.wt.ok, shape: BoxShape.circle),
        child: const Icon(LucideIcons.check, size: 12, color: Colors.white),
      ).pop(origin: Alignment.center);
}

class _AiRow extends StatelessWidget {
  const _AiRow({required this.icon, required this.title, required this.sub, required this.trailing});
  final IconData icon;
  final String title;
  final String sub;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(11, 10, 12, 10),
      child: Row(
        children: [
          GlyphTile(icon: icon, size: 34),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(fontWeight: FontWeight.w500, height: 1.3)),
                Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
              ],
            ),
          ),
          const SizedBox(width: 10),
          trailing,
        ],
      ),
    );
  }
}

/// Where the key will be kept, under the key field.
class _KeptNote extends StatelessWidget {
  const _KeptNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(padding: const EdgeInsets.only(top: 1, left: 2), child: Icon(LucideIcons.lock, size: 12, color: t.t2)),
        const SizedBox(width: 6),
        Expanded(child: Text(text, style: t.caption)),
      ],
    );
  }
}
