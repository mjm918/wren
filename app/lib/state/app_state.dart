import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../data/chat_repository.dart';
import '../data/models.dart';

/// The seven parts of the app, in sidebar order.
enum Section {
  messenger('Messenger', LucideIcons.messageCircle, 1),
  meetings('Meetings', LucideIcons.video, 2),
  calendar('Calendar', LucideIcons.calendar, 4),
  docs('Docs', LucideIcons.fileText, 3),
  contacts('Contacts', LucideIcons.users, 5),
  email('Email', LucideIcons.mail, 5),
  tasks('Tasks', LucideIcons.circleCheck, 4);

  const Section(this.label, this.icon, this.buildStep);
  final String label;
  final IconData icon;

  /// Which step of the build plan this part belonged to.
  final int buildStep;
}

class Val<T> extends Notifier<T> {
  Val(this._initial);
  final T _initial;
  @override
  T build() => _initial;
  void set(T v) => state = v;
}

NotifierProvider<Val<T>, T> value<T>(T initial) => NotifierProvider<Val<T>, T>(() => Val<T>(initial));

final themeModeProvider = value<ThemeMode>(ThemeMode.system);
final sectionProvider = value<Section>(Section.messenger);
final selectedChatProvider = value<String?>('launch');
/// null means the user has not picked yet: open when the window is wide.
final aiPanelOpenProvider = value<bool?>(null);
final paletteOpenProvider = value<bool>(false);
final settingsOpenProvider = value<bool>(false);
final newChatOpenProvider = value<bool>(false);

/// Starts the app's state from zero. Used on sign-out, so nothing of the
/// person who left stays in memory for the next one. Null in tests that
/// build a screen by itself.
final appRestartProvider = Provider<void Function()?>((ref) => null);

/// Chats the person keeps in the sidebar. The sample data pins "launch".
final pinnedChatIdsProvider = value<Set<String>>(const {'launch'});

extension SetValue<T> on WidgetRef {
  void set(NotifierProvider<Val<T>, T> p, T v) => read(p.notifier).set(v);
}

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  final repo = DemoChatRepository();
  ref.onDispose(repo.dispose);
  return repo;
});

final chatsProvider = StreamProvider<List<Chat>>((ref) => ref.watch(chatRepositoryProvider).watchChats());

final timelineProvider = StreamProvider.family<List<TimelineEntry>, String>(
  (ref, chatId) => ref.watch(chatRepositoryProvider).watchTimeline(chatId),
);
