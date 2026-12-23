import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/calendar/calendar_screen.dart';
import '../features/contacts/contacts_screen.dart';
import '../features/docs/docs_screen.dart';
import '../features/meetings/floating_call.dart';
import '../features/meetings/guests_ui.dart';
import '../features/meetings/meetings_screen.dart';
import '../features/meetings/meetings_state.dart';
import '../features/meetings/recording_signs.dart';
import '../features/meetings/remote_control.dart';
import '../features/messenger/messenger_screen.dart';
import '../features/messenger/new_chat_sheet.dart';
import '../features/search/search_index.dart';
import '../features/tasks/tasks_screen.dart';
import '../state/app_state.dart';
import '../widgets/surfaces.dart';
import '../widgets/toast.dart';
import 'command_palette.dart';
import 'settings_sheet.dart';
import 'sidebar.dart';

class AppShell extends ConsumerWidget {
  const AppShell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final section = ref.watch(sectionProvider);
    final palette = ref.watch(paletteOpenProvider);
    final settings = ref.watch(settingsOpenProvider);
    final newChat = ref.watch(newChatOpenProvider);
    // Kept at hand, so Settings and the search window know at once what
    // search is doing and nothing pops in after they open.
    ref.listen(indexStatusProvider, (_, _) {});
    final openPalette = SingleActivator(LogicalKeyboardKey.keyK, meta: Platform.isMacOS, control: !Platform.isMacOS);

    return CallbackShortcuts(
      bindings: {
        openPalette: () => ref.set(paletteOpenProvider, true),
        SingleActivator(LogicalKeyboardKey.comma, meta: Platform.isMacOS, control: !Platform.isMacOS): () => ref.set(settingsOpenProvider, true),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          // With nothing of its own to close, Esc is for the meeting: an enlarged screen goes back to normal size.
          if (!palette && !settings && !newChat) ref.set(callStageBackProvider, ref.read(callStageBackProvider) + 1);
          ref.set(paletteOpenProvider, false);
          ref.set(settingsOpenProvider, false);
          ref.set(newChatOpenProvider, false);
        },
        SingleActivator(LogicalKeyboardKey.keyN, meta: Platform.isMacOS, control: !Platform.isMacOS): () {
          ref.set(sectionProvider, Section.messenger);
          ref.set(newChatOpenProvider, true);
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: WindowGround(
            child: Stack(
              children: [
                Row(
                  children: [
                    const Sidebar(),
                    Expanded(
                      // The part picked in the sidebar is shown at once, like in a Mac app.
                      child: KeyedSubtree(
                        key: ValueKey(section),
                        child: switch (section) {
                          Section.messenger => const MessengerScreen(),
                          Section.docs => const DocsScreen(),
                          Section.contacts => const ContactsScreen(),
                          Section.meetings => const MeetingsScreen(),
                          Section.tasks => const TasksScreen(),
                          Section.calendar => const CalendarScreen(),
                        },
                      ),
                    ),
                  ],
                ),
                // The meeting goes on in a small window over the other parts.
                const Positioned.fill(child: FloatingCall()),
                // Under the title bar, so the window buttons stay free.
                const Positioned(top: 60, right: 16, child: KnockCards()),
                const Positioned(top: 10, left: 16, right: 16, child: Align(alignment: Alignment.topCenter, child: _CallCards())),
                if (newChat) const NewChatSheet(),
                if (settings) const SettingsSheet(),
                if (palette) const CommandPalette(),
                // What just happened, in a few words, over everything else.
                const Positioned(left: 16, right: 16, bottom: 22, child: ToastHost()),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// What a meeting asks or says, over every part of the app.
class _CallCards extends StatelessWidget {
  const _CallCards();

  @override
  Widget build(BuildContext context) => const Column(mainAxisSize: MainAxisSize.min, spacing: 8, children: [ControlCards(), RecordingCard()]);
}
