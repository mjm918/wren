import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/surfaces.dart';
import '../calendar/kit/now.dart';
import 'lists_column.dart';
import 'models.dart';
import 'task_details.dart';
import 'task_main.dart';
import 'tasks_logic.dart';
import 'tasks_state.dart';

/// Tasks: the lists, the open list, and the details of one task.
///
/// In a wide window the details sit beside the list. In a narrow window
/// they float over it, and only after a task is clicked.
class TasksScreen extends ConsumerWidget {
  const TasksScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => const _TasksBody();
}

class _TasksBody extends ConsumerStatefulWidget {
  const _TasksBody();

  @override
  ConsumerState<_TasksBody> createState() => _TasksBodyState();
}

class _TasksBodyState extends ConsumerState<_TasksBody> {
  static const _lists = 260.0;
  static const _panel = 308.0;
  static const _minMain = 420.0;

  /// The task the panel chose by itself, and for which list. It stays put
  /// when that task is ticked, so the tick can be undone right there.
  String? _auto;
  Object? _autoFor;

  @override
  Widget build(BuildContext context) {
    final lists = ref.watch(taskListsProvider).value ?? const <TaskList>[];
    final loading = !ref.watch(allTasksProvider).hasValue;
    final tasks = ref.watch(allTasksProvider).value ?? const <Task>[];
    final now = ref.watch(nowProvider);
    final me = ref.watch(tasksRepositoryProvider).me;
    final query = ref.watch(taskSearchProvider).trim();
    final pickedView = ref.watch(tasksViewProvider);
    final pickedTask = ref.watch(selectedTaskProvider);
    final pickedOpen = ref.watch(taskDetailsOpenProvider);

    // The open list, or the first one when nothing was picked or it is gone.
    var view = pickedView;
    if (view == null || (view.listId != null && lists.none((l) => l.id == view!.listId))) {
      view = lists.isEmpty ? null : TasksView.list(lists.first.id);
    }

    // Tasks on screen, in order, to choose which one the panel shows first.
    final List<Task> shown;
    if (query.isNotEmpty) {
      shown = buildSearchPage(tasks, lists, query).expand((g) => g.tasks).toList();
    } else if (view?.smart != null) {
      shown = buildSmartPage(tasks, lists, view!.smart!, now, me).expand((g) => g.tasks).toList();
    } else if (view?.listId != null) {
      shown = buildListPage(tasks, view!.listId!, now).visible.toList();
    } else {
      shown = const [];
    }
    final autoFor = (view, query);
    if (autoFor != _autoFor) {
      _autoFor = autoFor;
      _auto = null;
    }
    var task = tasks.firstWhereOrNull((t) => t.id == pickedTask);
    if (task == null) {
      task = tasks.firstWhereOrNull((t) => t.id == _auto) ?? shown.firstWhereOrNull((t) => !t.done) ?? shown.firstOrNull;
      _auto = task?.id;
    }

    final current = task;

    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= _lists + 1 + _minMain + _panel;
        final open = (pickedOpen ?? wide) && current != null;

        void pick(Task t) {
          if (open && t.id == current.id) {
            ref.set(taskDetailsOpenProvider, false);
          } else {
            ref.set(selectedTaskProvider, t.id);
            ref.set(taskDetailsOpenProvider, true);
          }
        }

        Widget panel({required bool floating}) => Padding(
          padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
          child: SizedBox(
            width: _panel - 8,
            child: TaskDetails(key: ValueKey(current!.id), task: current, floating: floating, onClose: () => ref.set(taskDetailsOpenProvider, false)),
          ),
        );

        return Stack(
          children: [
            Row(
              children: [
                SizedBox(
                  width: _lists,
                  child: ListsColumn(view: view),
                ),
                const Hairline(vertical: true),
                Expanded(
                  child: TaskMain(view: view, selectedId: open ? current.id : null, onPick: pick),
                ),
                if (wide)
                  AnimatedSize(
                    duration: const Duration(milliseconds: 320),
                    curve: WMotion.easeOut,
                    alignment: Alignment.centerLeft,
                    // While the tasks are still loading the room is kept, so
                    // the panel does not slide in every time Tasks is opened.
                    child: open ? panel(floating: false) : SizedBox(width: loading && pickedOpen != false ? _panel : 0, height: double.infinity),
                  ),
              ],
            ),
            if (!wide && open)
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                child: panel(
                  floating: true,
                ).animate().fadeIn(duration: const Duration(milliseconds: 180)).moveX(begin: 24, end: 0, duration: const Duration(milliseconds: 320), curve: WMotion.easeOut),
              ),
          ],
        );
      },
    );
  }
}
