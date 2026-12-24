import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/chat_repository.dart';
import '../data/models.dart';
import '../widgets/icons.dart';

/// The six parts of the app, in sidebar order.
enum Section {
  messenger('Messenger', WIcons.messageCircle, 1),
  meetings('Meetings', WIcons.video, 2),
  calendar('Calendar', WIcons.calendar, 4),
  docs('Docs', WIcons.fileText, 3),
  contacts('Contacts', WIcons.users, 5),
  tasks('Tasks', WIcons.circleCheck, 4);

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

  /// For widgets that come and go: they may not change state while the screen
  /// is being built.
  void setLater(T v) => Future.microtask(() {
    if (ref.mounted) state = v;
  });
}

/// Sets [watched] while [child] is on the screen.
class Watched extends ConsumerStatefulWidget {
  const Watched({super.key, required this.watched, required this.child});
  final NotifierProvider<Val<bool>, bool> watched;
  final Widget child;

  @override
  ConsumerState<Watched> createState() => _WatchedState();
}

class _WatchedState extends ConsumerState<Watched> {
  late final Val<bool> _val = ref.read(widget.watched.notifier);

  @override
  void initState() {
    super.initState();
    _val.setLater(true);
  }

  @override
  void dispose() {
    _val.setLater(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

NotifierProvider<Val<T>, T> value<T>(T initial) => NotifierProvider<Val<T>, T>(() => Val<T>(initial));

final themeModeProvider = value<ThemeMode>(ThemeMode.system);
final sectionProvider = value<Section>(Section.messenger);
final selectedChatProvider = value<String?>('launch');

/// A message to show in its chat: the chat scrolls to it and marks it for a
/// moment. Set by a click on something that was found. The chat that shows
/// it sets this back to null.
@immutable
class ChatJump {
  const ChatJump(this.chatId, this.messageId);
  final String chatId, messageId;
}

final chatJumpProvider = value<ChatJump?>(null);

/// Chats whose list a jump to an old message made long. A jump can load
/// thousands of messages. They are needed while the person looks at that
/// chat, and not after: when they go to another chat or another part of
/// Wren, the list is let go, and the chat opens short the next time.
class LongChats extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    ref.listen(selectedChatProvider, (_, _) => _letGo());
    ref.listen(sectionProvider, (_, _) => _letGo());
    return const {};
  }

  /// A jump loaded older messages into this chat. Call it after the chat
  /// is on the screen.
  void add(String chatId) => state = {...state, chatId};

  void _letGo() {
    final shown = ref.read(sectionProvider) == Section.messenger ? ref.read(selectedChatProvider) : null;
    final left = {
      for (final id in state)
        if (id != shown) id,
    };
    if (left.isEmpty) return;
    state = state.difference(left);
    final repo = ref.read(chatRepositoryProvider);
    for (final id in left) {
      unawaited(() async {
        try {
          // True: the old list has ended. The next look at the chat asks for a new one.
          if (await repo.shortAgain(id) && ref.mounted) ref.invalidate(timelineProvider(id));
        } on Object {
          // Signed out, or the chat is gone: nothing is held then.
        }
      }());
    }
  }
}

final longChatsProvider = NotifierProvider<LongChats, Set<String>>(LongChats.new);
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
