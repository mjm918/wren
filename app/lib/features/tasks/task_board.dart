import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/tokens.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../calendar/kit/bits.dart';
import '../calendar/kit/day.dart';
import '../calendar/kit/now.dart';
import '../calendar/kit/people.dart';
import 'models.dart';
import 'task_row.dart';
import 'tasks_logic.dart';
import 'tasks_state.dart';

/// The same list as three columns: Today, This week, Later. A card can be
/// dragged to another column, which changes its due date.
class TaskBoard extends ConsumerWidget {
  const TaskBoard({super.key, required this.tasks, required this.fresh, required this.selectedId, required this.onPick});

  final List<Task> tasks;
  final Set<String> fresh;
  final String? selectedId;
  final ValueChanged<Task> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final today = Day.of(ref.watch(nowProvider));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, s) in TaskSection.values.indexed) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            child: _BoardColumn(key: ValueKey('board-${s.name}'), section: s, tasks: tasks.where((t) => sectionOf(t, today) == s).toList(), fresh: fresh, selectedId: selectedId, onPick: onPick),
          ),
        ],
      ],
    );
  }
}

class _BoardColumn extends ConsumerWidget {
  const _BoardColumn({super.key, required this.section, required this.tasks, required this.fresh, required this.selectedId, required this.onPick});

  final TaskSection section;
  final List<Task> tasks;
  final Set<String> fresh;
  final String? selectedId;
  final ValueChanged<Task> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final repo = ref.watch(tasksRepositoryProvider);
    final now = ref.watch(nowProvider);
    final today = Day.of(now);
    final people = ref.watch(teamPeopleProvider);

    return DragTarget<Task>(
      onWillAcceptWithDetails: (d) => sectionOf(d.data, today) != section,
      onAcceptWithDetails: (d) => repo.moveToSection(d.data, section),
      builder: (context, incoming, _) => AnimatedContainer(
        duration: WMotion.fast,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: incoming.isNotEmpty ? t.f3 : t.f1,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: incoming.isNotEmpty ? t.accent : t.line, width: incoming.isNotEmpty ? 1 : .5),
        ),
        child: LayoutBuilder(
          builder: (context, box) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              GroupLabel(
                section.label,
                padding: const EdgeInsets.fromLTRB(4, 2, 4, 6),
                trailing: SwapText('${tasks.length}', style: t.caption),
              ),
              if (tasks.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 10, 4, 12),
                  child: Text('Drag a task here', style: t.caption.copyWith(color: t.t3)),
                ),
              for (final task in tasks)
                Padding(
                  key: ValueKey('card-${task.id}'),
                  padding: const EdgeInsets.only(top: 6),
                  child: Builder(
                    builder: (context) {
                      final card = _BoardCard(
                        task: task,
                        sub: subLine(task, now, repo.me),
                        late: isLate(task, today),
                        person: people.maybe(task.assignee),
                        selected: task.id == selectedId,
                        onTap: () => onPick(task),
                        onToggle: () => repo.setDone(task, !task.done),
                      );
                      final drag = Draggable<Task>(
                        data: task,
                        feedback: SizedBox(
                          width: box.maxWidth,
                          child: Material(
                            type: MaterialType.transparency,
                            child: Opacity(opacity: .92, child: card),
                          ),
                        ),
                        childWhenDragging: Opacity(opacity: .3, child: card),
                        child: card,
                      );
                      return fresh.contains(task.id) ? drag.pop(origin: Alignment.topCenter) : drag;
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BoardCard extends StatelessWidget {
  const _BoardCard({required this.task, required this.sub, required this.late, required this.person, required this.selected, required this.onTap, required this.onToggle});

  final Task task;
  final String sub;
  final bool late, selected;
  final TeamPerson? person;
  final VoidCallback onTap, onToggle;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 10,
      pressScale: .98,
      selected: selected,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
        decoration: BoxDecoration(
          color: selected ? t.f3 : (s.hovered ? t.f2 : t.card),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: t.cardRim, width: .5),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CheckCircle(on: task.done, size: 20, onTap: onToggle, label: '${task.done ? 'Mark not done' : 'Mark done'}: ${task.title}'),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TaskTitle(task.title, done: task.done, maxLines: 2),
                  if (sub.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.caption.copyWith(color: late ? t.bad : t.t2),
                      ),
                    ),
                ],
              ),
            ),
            if (person != null) ...[const SizedBox(width: 8), Face(person!, size: 22)],
          ],
        ),
      ),
    );
  }
}
