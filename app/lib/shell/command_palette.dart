import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/models.dart';
import '../state/app_state.dart';
import '../theme/tokens.dart';
import '../widgets/avatar.dart';
import '../widgets/controls.dart';
import '../widgets/pressable.dart';
import '../widgets/surfaces.dart';

/// Search and ask AI in one place, like Spotlight. Opens with Cmd K.
class CommandPalette extends ConsumerStatefulWidget {
  const CommandPalette({super.key});

  @override
  ConsumerState<CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends ConsumerState<CommandPalette> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  String _q = '';

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _close() => ref.set(paletteOpenProvider, false);

  void _openChat(Chat c) {
    ref.set(sectionProvider, Section.messenger);
    ref.set(selectedChatProvider, c.id);
    _close();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final q = _q.trim().toLowerCase();
    final hits = chats.where((c) => q.isEmpty || c.name.toLowerCase().contains(q)).take(5).toList();
    final sections = Section.values.where((s) => q.isNotEmpty && s.label.toLowerCase().contains(q)).toList();

    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            onTap: _close,
            child: ColoredBox(color: t.scrim),
          ).animate().fadeIn(duration: const Duration(milliseconds: 200)),
        ),
        Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 132, left: 16, right: 16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: PopPanel(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: 56,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 18, right: 16),
                        child: WField(
                          controller: _text,
                          focusNode: _focus,
                          autofocus: true,
                          bare: true,
                          height: 56,
                          fontSize: 18,
                          hint: 'Search or ask AI',
                          leading: Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(LucideIcons.search, size: 20, color: t.t2),
                          ),
                          trailing: const [Kbd('esc')],
                          onChanged: (v) => setState(() => _q = v),
                          onSubmitted: (_) {
                            if (hits.isNotEmpty && q.isNotEmpty) _openChat(hits.first);
                          },
                        ),
                      ),
                    ),
                    const Hairline(),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (q.isNotEmpty) ...[
                            _Head('Ask AI'),
                            _Row(
                              icon: LucideIcons.sparkle,
                              label: _q.trim(),
                              hint: 'Needs AI set up',
                              selected: hits.isEmpty && sections.isEmpty,
                              onTap: _close,
                            ),
                          ],
                          if (hits.isNotEmpty) ...[
                            _Head(q.isEmpty ? 'Recent chats' : 'Chats'),
                            for (final (i, c) in hits.indexed)
                              _Row(
                                icon: c.kind == ChatKind.channel ? LucideIcons.hash : null,
                                leading: c.kind == ChatKind.channel ? null : Avatar(name: c.name, size: 20, ai: c.kind == ChatKind.ai),
                                label: c.name,
                                hint: switch (c.kind) { ChatKind.channel => 'Channel', ChatKind.person => 'Person', ChatKind.ai => 'AI' },
                                selected: i == 0 && q.isNotEmpty,
                                onTap: () => _openChat(c),
                              ),
                          ],
                          if (sections.isNotEmpty) ...[
                            const _Head('Go to'),
                            for (final s in sections)
                              _Row(
                                icon: s.icon,
                                label: s.label,
                                hint: 'Part of Wren',
                                onTap: () {
                                  ref.set(sectionProvider, s);
                                  _close();
                                },
                              ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )
                .animate()
                .fadeIn(duration: const Duration(milliseconds: 160))
                .scale(begin: const Offset(.94, .94), end: const Offset(1, 1), duration: const Duration(milliseconds: 300), curve: WMotion.spring, alignment: Alignment.topCenter)
                .moveY(begin: -6, end: 0, duration: const Duration(milliseconds: 300), curve: WMotion.easeOut),
          ),
        ),
      ],
    );
  }
}

class _Head extends StatelessWidget {
  const _Head(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
        child: Text(text, style: context.wt.captionStrong),
      );
}

class _Row extends StatelessWidget {
  const _Row({this.icon, this.leading, required this.label, this.hint, this.selected = false, this.onTap});
  final IconData? icon;
  final Widget? leading;
  final String label;
  final String? hint;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 9,
      builder: (context, s) {
        final fg = selected ? Colors.white : t.tx;
        final fg2 = selected ? const Color(0xE0FFFFFF) : t.t2;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: selected ? t.accent : (s.hovered ? t.f2 : Colors.transparent),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            children: [
              if (leading != null) leading! else Icon(icon, size: 16, color: fg2),
              const SizedBox(width: 10),
              Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(color: fg, height: 1.2))),
              if (hint != null) Text(hint!, style: t.small.copyWith(color: fg2, height: 1.2)),
            ],
          ),
        );
      },
    );
  }
}
