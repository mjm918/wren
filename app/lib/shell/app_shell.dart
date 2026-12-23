import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/calendar/calendar_screen.dart';
import '../features/contacts/contacts_screen.dart';
import '../features/docs/docs_screen.dart';
import '../features/email/email_screen.dart';
import '../features/meetings/guests_ui.dart';
import '../features/meetings/meetings_screen.dart';
import '../features/messenger/messenger_screen.dart';
import '../features/messenger/new_chat_sheet.dart';
import '../features/tasks/tasks_screen.dart';
import '../state/app_state.dart';
import '../theme/tokens.dart';
import '../widgets/surfaces.dart';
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
    final openPalette = SingleActivator(LogicalKeyboardKey.keyK, meta: Platform.isMacOS, control: !Platform.isMacOS);

    return CallbackShortcuts(
      bindings: {
        openPalette: () => ref.set(paletteOpenProvider, true),
        SingleActivator(LogicalKeyboardKey.comma, meta: Platform.isMacOS, control: !Platform.isMacOS): () => ref.set(settingsOpenProvider, true),
        const SingleActivator(LogicalKeyboardKey.escape): () {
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
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 260),
                        switchInCurve: WMotion.easeOut,
                        transitionBuilder: (child, a) => FadeTransition(
                          opacity: a,
                          child: SlideTransition(position: Tween(begin: const Offset(.012, 0), end: Offset.zero).animate(a), child: child),
                        ),
                        child: KeyedSubtree(
                          key: ValueKey(section),
                          child: switch (section) {
                            Section.messenger => const MessengerScreen(),
                            Section.docs => const DocsScreen(),
                            Section.contacts => const ContactsScreen(),
                            Section.email => const EmailScreen(),
                            Section.meetings => const MeetingsScreen(),
                            Section.tasks => const TasksScreen(),
                            Section.calendar => const CalendarScreen(),
                          },
                        ),
                      ),
                    ),
                  ],
                ),
                // Under the title bar, so the window buttons stay free.
                const Positioned(top: 60, right: 16, child: KnockCards()),
                if (newChat) const NewChatSheet(),
                if (settings) const SettingsSheet(),
                if (palette) const CommandPalette(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
