import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models.dart';
import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/icons.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import 'search_index.dart';
import 'search_words.dart';

/// One thing that was found, as a row to click: where it is (the chat or
/// the doc), who wrote it and when, and the words around the hit with the
/// found words marked.
///
/// The search window and the sources under an AI answer both use it.
class FoundRow extends ConsumerWidget {
  const FoundRow({super.key, required this.found, this.selected = false, this.busy = false, this.onTap});

  final Found found;

  /// Picked with the arrow keys: drawn in the accent colour.
  final bool selected;

  /// True while it is being opened.
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final now = ref.watch(clockProvider)();
    final me = ref.watch(chatRepositoryProvider).me;
    final isDoc = found.kind == FoundKind.doc;
    final chat = isDoc ? null : (ref.watch(chatsProvider).value ?? const <Chat>[]).where((c) => c.id == found.sourceId).firstOrNull;
    final mine = found.authorId.isNotEmpty && found.authorId == me.id;
    // In a chat with one person, their name is the title already.
    final who = mine ? 'You' : (chat?.kind == ChatKind.person && found.authorName == chat?.name ? '' : found.authorName);

    final Widget face;
    if (isDoc) {
      face = GlyphTile(icon: WIcons.fileText, size: 28, onAccent: selected);
    } else if (chat != null && chat.kind == ChatKind.person) {
      face = Avatar(name: chat.name, size: 28);
    } else {
      face = GlyphTile(icon: WIcons.hash, size: 28, iconSize: 14, onAccent: selected);
    }

    return Pressable(
      onTap: busy ? null : onTap,
      radius: 9,
      selected: selected,
      label: '${isDoc ? 'Doc' : 'Message'}: ${found.sourceTitle}. ${found.line}',
      builder: (context, s) {
        final fg = selected ? Colors.white : t.tx;
        final fg2 = selected ? const Color(0xE0FFFFFF) : t.t2;
        return AnimatedContainer(
          duration: WMotion.fast,
          padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
          decoration: BoxDecoration(
            color: selected ? t.accent : (s.hovered ? t.f2 : Colors.transparent),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(padding: const EdgeInsets.only(top: 2), child: face),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        // Where it is, then who wrote it, on one line. The
                        // time keeps its place at the right edge.
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(text: found.sourceTitle),
                                if (who.isNotEmpty) TextSpan(text: '  $who', style: t.small.copyWith(color: fg2, height: 1.3, fontWeight: FontWeight.w400)),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.body.copyWith(color: fg, fontWeight: FontWeight.w600, height: 1.3),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(busy ? 'Opening…' : whenText(found.time, now), maxLines: 1, style: t.caption.copyWith(color: fg2, height: 1.3)),
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text.rich(
                      TextSpan(
                        children: [
                          for (final part in found.snippet)
                            TextSpan(text: part.text, style: part.hit ? TextStyle(color: fg, fontWeight: FontWeight.w700) : null),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.small.copyWith(color: fg2, height: 1.4),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
