import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../data/models.dart';
import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';

final chatFilterProvider = value<int>(0);

class ChatList extends ConsumerWidget {
  const ChatList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final filter = ref.watch(chatFilterProvider);
    final selected = ref.watch(selectedChatProvider);
    final all = ref.watch(chatsProvider).value ?? const <Chat>[];
    final chats = switch (filter) {
      1 => all.where((c) => c.unread > 0).toList(),
      _ => all,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragToMoveArea(
          child: SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.only(left: 20, right: 12),
              child: Row(
                children: [
                  Expanded(child: Text('Messenger', style: t.title)),
                  WIconButton(icon: LucideIcons.listFilter, label: 'Filter', onTap: () {}),
                  WIconButton(icon: LucideIcons.squarePen, label: 'New chat', onTap: () => ref.set(newChatOpenProvider, true)),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Segmented(
            items: const ['All', 'Unread', 'Mentions'],
            index: filter,
            onChanged: (i) => ref.set(chatFilterProvider, i),
          ),
        ),
        Expanded(
          child: filter == 2 || chats.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      filter == 2 ? 'No one has mentioned you.' : (filter == 1 ? 'You are all caught up.' : 'No chats yet.'),
                      textAlign: TextAlign.center,
                      style: t.body.copyWith(color: t.t2),
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 8),
                  itemCount: chats.length,
                  itemBuilder: (context, i) => ChatRow(
                    chat: chats[i],
                    selected: chats[i].id == selected,
                    onTap: () => ref.set(selectedChatProvider, chats[i].id),
                  ).rise(i),
                ),
        ),
      ],
    );
  }
}

class ChatRow extends StatelessWidget {
  const ChatRow({super.key, required this.chat, required this.selected, required this.onTap});

  final Chat chat;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final fg = selected ? Colors.white : t.tx;
    final fg2 = selected ? const Color(0xD6FFFFFF) : t.t2;
    final preview = chat.typing != null ? '${chat.typing} is typing…' : chat.preview;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Pressable(
        onTap: onTap,
        radius: 11,
        selected: selected,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          padding: const EdgeInsets.fromLTRB(20, 9, 10, 9),
          decoration: BoxDecoration(
            color: selected ? t.accent : (s.hovered ? t.f1 : Colors.transparent),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (chat.unread > 0 && !selected)
                Positioned(
                  left: -13,
                  top: 16,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
                  ).pop(delayMs: 200, origin: Alignment.center),
                ),
              Row(
                children: [
                  switch (chat.kind) {
                    ChatKind.channel => GlyphTile(icon: LucideIcons.hash, onAccent: selected),
                    ChatKind.ai => Avatar(name: chat.name, size: 40, ai: true),
                    ChatKind.person => Avatar(name: chat.name, size: 40),
                  },
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Expanded(
                              child: Text(chat.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong.copyWith(color: fg)),
                            ),
                            const SizedBox(width: 6),
                            Text(chat.timeLabel, style: t.caption.copyWith(color: fg2)),
                          ],
                        ),
                        Row(
                          children: [
                            if (chat.voicePreview) ...[Icon(LucideIcons.mic, size: 12, color: fg2), const SizedBox(width: 5)],
                            Expanded(
                              child: Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.small.copyWith(color: fg2)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
