import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../messenger/bubbles.dart';
import 'contact_models.dart';
import 'contacts_logic.dart';
import 'contacts_parts.dart';
import 'contacts_state.dart';
import 'kit.dart';

/// The floating Ask AI panel on the right of Contacts.
///
/// It only shows what [contactsAiProvider] sends. While that is null the
/// panel says AI is not set up, and takes no questions.
class ContactsAiPanel extends ConsumerStatefulWidget {
  const ContactsAiPanel({super.key, required this.onClose, this.floating = false});

  final VoidCallback onClose;

  /// True when the window is too narrow and the panel sits over the page.
  final bool floating;

  @override
  ConsumerState<ContactsAiPanel> createState() => _ContactsAiPanelState();
}

class _ContactsAiPanelState extends ConsumerState<ContactsAiPanel> {
  final _question = TextEditingController();

  @override
  void dispose() {
    _question.dispose();
    super.dispose();
  }

  void _ask(ContactsAi ai) {
    final text = _question.text.trim();
    if (text.isEmpty || ai.onAsk == null) return;
    ai.onAsk!(text);
    _question.clear();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final ai = ref.watch(contactsAiProvider);
    final setUp = ref.watch(contactsSetUpAiProvider);
    final canAsk = ai?.onAsk != null;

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
                  Expanded(child: Text('Ask AI', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong)),
                  if (ai != null)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 150),
                      child: Gate(
                        on: ai.onPickModel != null,
                        hint: 'Other models are not connected here yet',
                        child: WButton(
                          label: ai.model,
                          height: 24,
                          trailing: Icon(LucideIcons.chevronsUpDown, size: 11, color: t.t2),
                          onTap: ai.onPickModel,
                        ),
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
                  Expanded(child: ai == null ? _NotSetUp(onSetUp: setUp) : _Answer(ai: ai)),
                  const SizedBox(height: 12),
                  Gate(
                    on: canAsk,
                    hint: ai == null ? 'AI is not set up yet' : 'AI cannot take questions right now',
                    child: WField(
                      controller: _question,
                      hint: 'Ask about your team',
                      onSubmitted: ai == null ? null : (_) => _ask(ai),
                      trailing: [
                        if (ai?.voice ?? false) ...[
                          Waveform(bars: 5, playing: true, height: 16, color: t.accentText),
                          const SizedBox(width: 8),
                        ],
                        Pressable(
                          onTap: ai == null ? null : () => _ask(ai),
                          radius: 8,
                          pressScale: .9,
                          label: 'Ask',
                          builder: (context, s) => Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(8)),
                            child: const Icon(LucideIcons.arrowUp, size: 15, color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'AI only reads chats and docs you can already open. With a model on this ${thisComputer()}, nothing leaves it.',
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

class _NotSetUp extends StatelessWidget {
  const _NotSetUp({required this.onSetUp});
  final VoidCallback? onSetUp;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const GlyphTile(icon: LucideIcons.sparkle, size: 44, iconSize: 20),
            const SizedBox(height: 12),
            Text('AI is not set up yet', textAlign: TextAlign.center, style: t.bodyStrong),
            const SizedBox(height: 4),
            Text(
              'When a model is added, you can ask who knows about a topic or who to talk to.',
              textAlign: TextAlign.center,
              style: t.small,
            ),
            if (onSetUp != null) ...[
              const SizedBox(height: 14),
              WButton(label: 'Set up AI', onTap: onSetUp),
            ],
          ],
        ).rise(2),
      ),
    );
  }
}

class _Answer extends ConsumerWidget {
  const _Answer({required this.ai});
  final ContactsAi ai;

  static String _messageLabel(List<PersonEntry> who) => switch (who.length) {
        1 => 'Message ${who.first.person.firstName}',
        2 => 'Message both',
        3 => 'Message all three',
        _ => 'Message all ${who.length}',
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final people = ref.watch(contactPeopleProvider);
    final byId = {for (final e in people) e.id: e};
    final messageMany = ref.watch(contactsMessageManyProvider);
    final openId = ref.watch(openGroupProvider) == null ? currentPerson(people, ref.watch(selectedPersonProvider))?.id : null;
    final matches = [
      for (final m in ai.matches)
        if (byId[m.personId] != null) m,
    ];
    final who = [for (final m in matches) byId[m.personId]!];
    final quiet = ai.question == null && !ai.thinking && ai.intro == null && matches.isEmpty && ai.closing == null;

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (ai.looking.isNotEmpty)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Looking at', style: t.caption),
                for (final s in ai.looking) FlexToken(label: s.label, icon: s.isChat ? LucideIcons.hash : LucideIcons.file),
              ],
            ),
          if (quiet) ...[
            const SizedBox(height: 12),
            Text('Ask who knows about a topic, or who to talk to first.', style: t.body.copyWith(color: t.t2)),
          ],
          if (ai.question != null) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: Bubble(mine: true, child: Text(ai.question!)).pop(delayMs: 250, origin: Alignment.bottomRight),
            ),
          ],
          if (ai.thinking) ...[
            const SizedBox(height: 12),
            const Align(alignment: Alignment.centerLeft, child: Padding(padding: EdgeInsets.symmetric(horizontal: 2, vertical: 5), child: TypingDots())),
          ],
          if (ai.intro != null) ...[
            const SizedBox(height: 12),
            Text(ai.intro!, style: t.body).rise(15),
          ],
          if (matches.isNotEmpty) ...[
            const SizedBox(height: 12),
            WCard(
              padding: const EdgeInsets.all(4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < matches.length; i++)
                    _MatchRow(
                      n: i + 1,
                      entry: byId[matches[i].personId]!,
                      match: matches[i],
                      selected: matches[i].personId == openId,
                      onTap: () {
                        ref.set(openGroupProvider, null);
                        ref.set(selectedPersonProvider, matches[i].personId);
                      },
                    ),
                ],
              ),
            ).rise(18),
          ],
          if (ai.closing != null) ...[
            const SizedBox(height: 12),
            Text.rich(
              TextSpan(
                style: t.body,
                children: [
                  TextSpan(text: ai.closing),
                  if (ai.typing) const WidgetSpan(alignment: PlaceholderAlignment.middle, child: BlinkCaret()),
                ],
              ),
            ).rise(22),
          ],
          if (matches.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                Gate(
                  on: messageMany != null,
                  hint: 'Chats are not connected here yet',
                  child: WButton(label: _messageLabel(who), onTap: () => messageMany?.call([for (final e in who) e.person], null)),
                ),
                Gate(
                  on: ai.onReadAloud != null,
                  hint: 'Voice is not connected here yet',
                  child: WButton(label: 'Read aloud', icon: LucideIcons.volume2, onTap: ai.onReadAloud),
                ),
              ],
            ).rise(24),
          ],
        ],
      ),
    );
  }
}

class _MatchRow extends StatelessWidget {
  const _MatchRow({required this.n, required this.entry, required this.match, required this.selected, required this.onTap});
  final int n;
  final PersonEntry entry;
  final AiMatch match;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final p = entry.person;
    final source = match.source;
    return Pressable(
      onTap: onTap,
      radius: 9,
      selected: selected,
      label: 'Open ${p.name}',
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 9),
        decoration: BoxDecoration(
          color: selected || s.pressed ? t.f2 : (s.hovered ? t.f1 : Colors.transparent),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SizedBox(width: 8, child: Text('$n', style: t.captionStrong)),
                const SizedBox(width: 10),
                Avatar(name: p.name, color: p.color),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong.copyWith(height: 1.3)),
                      Text(match.why, style: t.small.copyWith(height: 1.3)),
                    ],
                  ),
                ),
              ],
            ),
            if (source != null && source.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 56, top: 3),
                child: match.onOpenSource == null
                    ? Text(source, style: t.caption)
                    : Pressable(
                        onTap: match.onOpenSource,
                        radius: 4,
                        label: 'Open $source',
                        builder: (context, s) => Text(
                          source,
                          style: t.caption.copyWith(
                            color: t.accentText,
                            decoration: s.hovered ? TextDecoration.underline : TextDecoration.none,
                            decorationColor: t.accentText,
                          ),
                        ),
                      ),
              ),
          ],
        ),
      ),
    );
  }
}
