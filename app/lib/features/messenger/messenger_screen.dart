import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/surfaces.dart';
import 'ai_panel.dart';
import 'chat_list.dart';
import 'conversation.dart';

/// Messenger: chat list, the open conversation, and the Ask AI panel.
///
/// In a wide window the AI panel sits beside the chat. In a narrow window it
/// floats over the chat instead, so the chat keeps its room.
class MessengerScreen extends ConsumerWidget {
  const MessengerScreen({super.key});

  static const _list = 296.0;
  static const _panel = 308.0;
  static const _minChat = 440.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final picked = ref.watch(aiPanelOpenProvider);
    final chatId = ref.watch(selectedChatProvider);

    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= _list + 1 + _minChat + _panel;
        final ai = picked ?? wide;
        void toggle() => ref.set(aiPanelOpenProvider, !ai);

        Widget panel({required bool floating}) => Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
              child: SizedBox(width: _panel - 8, child: AiPanel(chatId: chatId, floating: floating, onClose: toggle)),
            );

        return Stack(
          children: [
            Row(
              children: [
                const SizedBox(width: _list, child: ChatList()),
                const Hairline(vertical: true),
                Expanded(
                  child: chatId == null
                      ? const _NoChat()
                      : Conversation(key: ValueKey(chatId), chatId: chatId, aiOpen: ai, onToggleAi: toggle),
                ),
                if (wide)
                  AnimatedSize(
                    duration: const Duration(milliseconds: 320),
                    curve: WMotion.easeOut,
                    alignment: Alignment.centerLeft,
                    child: ai ? panel(floating: false) : const SizedBox(width: 0, height: double.infinity),
                  ),
              ],
            ),
            if (!wide && ai)
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                child: panel(floating: true)
                    .animate()
                    .fadeIn(duration: const Duration(milliseconds: 180))
                    .moveX(begin: 24, end: 0, duration: const Duration(milliseconds: 320), curve: WMotion.easeOut),
              ),
          ],
        );
      },
    );
  }
}

class _NoChat extends StatelessWidget {
  const _NoChat();

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Center(child: Text('Pick a chat to start.', style: t.body.copyWith(color: t.t2)));
  }
}
