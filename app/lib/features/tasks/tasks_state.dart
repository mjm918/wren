import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/record_store.dart';
import '../../state/app_state.dart';
import '../../state/clock.dart';
import 'models.dart';
import 'tasks_logic.dart';
import 'tasks_repository.dart';

/// Where Tasks keeps its data. The default holds the sample data from the
/// design board. The app swaps in the team's encrypted store here.
final tasksStoreProvider = Provider<RecordStore>((ref) {
  final clock = ref.watch(clockProvider);
  final store = MemoryRecordStore(me: 'aina', clock: () => clock().millisecondsSinceEpoch);
  seedTasksDemo(store, clock());
  ref.onDispose(store.dispose);
  return store;
});

final tasksRepositoryProvider = Provider<TasksRepository>((ref) => TasksRepository(ref.watch(tasksStoreProvider), now: ref.watch(clockProvider)));

final taskListsProvider = StreamProvider<List<TaskList>>((ref) => ref.watch(tasksRepositoryProvider).watchLists());
final allTasksProvider = StreamProvider<List<Task>>((ref) => ref.watch(tasksRepositoryProvider).watchTasks());
final taskIdeasProvider = StreamProvider<List<TaskIdea>>((ref) => ref.watch(tasksRepositoryProvider).watchIdeas());

// What is open on the screen.

/// The open list or shortcut. Null means the first list.
final tasksViewProvider = value<TasksView?>(null);

/// The task shown in the details panel. Null means the first open task.
final selectedTaskProvider = value<String?>(null);

/// Whether the details panel is open. Null means the user has not picked
/// yet: open when the window is wide.
final taskDetailsOpenProvider = value<bool?>(null);

/// 0 is the list, 1 is the board.
final tasksLayoutProvider = value<int>(0);

/// The text in the search field. Empty means no search.
final taskSearchProvider = value<String>('');
final taskSearchOpenProvider = value<bool>(false);

/// Whether tasks ticked before today are unfolded.
final showOlderDoneProvider = value<bool>(false);

// Hooks into other parts of the app. Each is null until that part is wired.
// While a hook is null its control is shown faded with a short line why.

/// What AI sends back when asked to split a task.
class TaskBreakdown {
  const TaskBreakdown(this.steps, {this.onDevice = false});
  final List<String> steps;

  /// True when the model ran on this computer.
  final bool onDevice;
}

/// "Break it down with AI": gets a task, returns smaller steps.
final tasksBreakDownProvider = Provider<Future<TaskBreakdown> Function(Task task)?>((ref) => null);

/// "Ask AI" in the top bar. Gets the open list, or null on a shortcut.
final tasksAskAiProvider = Provider<void Function(TaskList? list)?>((ref) => null);

/// "Share this list".
final tasksShareListProvider = Provider<void Function(TaskList list)?>((ref) => null);

/// Opens the chat, doc or meeting a task came from.
final tasksOpenSourceProvider = Provider<void Function(TaskSource source)?>((ref) => null);

/// Whether this device has sent and got everything. Null when not known;
/// then the top bar only says how many people are on the list.
final tasksInSyncProvider = Provider<bool?>((ref) => null);
