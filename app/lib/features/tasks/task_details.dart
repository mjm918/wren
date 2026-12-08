import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../calendar/kit/bits.dart';
import '../calendar/kit/day.dart';
import '../calendar/kit/mini_month.dart';
import '../calendar/kit/now.dart';
import '../calendar/kit/people.dart';
import '../calendar/kit/popover.dart';
import 'models.dart';
import 'task_main.dart' show SourceLink;
import 'tasks_logic.dart';
import 'tasks_state.dart';
import '../../platform/platform_info.dart' as os;

/// The floating panel on the right with everything about one task.
class TaskDetails extends ConsumerStatefulWidget {
  const TaskDetails({super.key, required this.task, required this.onClose, this.floating = false});

  final Task task;
  final VoidCallback onClose;

  /// True when the window is narrow and the panel sits over the list.
  final bool floating;

  @override
  ConsumerState<TaskDetails> createState() => _TaskDetailsState();
}

class _TaskDetailsState extends ConsumerState<TaskDetails> {
  final _step = TextEditingController();
  final _stepFocus = FocusNode();

  /// Steps that were there when the panel opened, and the ones added
  /// after. Only those pop in.
  late final _seenSteps = {for (final s in widget.task.steps) s.id};
  final _freshSteps = <String>{};

  bool _busy = false;
  TaskBreakdown? _made;
  String? _problem;

  @override
  void dispose() {
    _step.dispose();
    _stepFocus.dispose();
    super.dispose();
  }

  Future<void> _breakDown(Future<TaskBreakdown> Function(Task task) ask) async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final made = await ask(widget.task);
      if (!mounted) return;
      await ref.read(tasksRepositoryProvider).addSteps(widget.task, made.steps, ai: true);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _made = made.steps.isEmpty ? null : made;
        _problem = made.steps.isEmpty ? 'AI found no smaller steps.' : null;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _problem = 'AI could not do this. Try again.';
        });
      }
    }
  }

  void _addStep() {
    final text = _step.text.trim();
    if (text.isEmpty) return;
    _step.clear();
    _stepFocus.requestFocus();
    ref.read(tasksRepositoryProvider).addSteps(widget.task, [text]);
  }

  Future<void> _more(BuildContext anchor, List<TaskList> lists, Day today) async {
    final task = widget.task;
    final here = sectionOf(task, today);
    final pick = await showPopMenu<String>(
      anchor,
      alignRight: true,
      items: [
        const PopLabel('Move to'),
        for (final s in TaskSection.values) PopItem(label: s.label, value: 'section:${s.name}', checked: s == here),
        if (lists.length > 1) ...[const PopDivider(), const PopLabel('List'), for (final l in lists) PopItem(label: l.name, value: 'list:${l.id}', checked: l.id == task.listId)],
        const PopDivider(),
        const PopItem(label: 'Hide details', value: 'hide', icon: LucideIcons.panelRight),
        const PopItem(label: 'Delete task', value: 'delete', icon: LucideIcons.trash2, danger: true),
      ],
    );
    if (pick == null || !mounted) return;
    final repo = ref.read(tasksRepositoryProvider);
    if (pick.startsWith('section:')) {
      await repo.moveToSection(task, TaskSection.values.byName(pick.substring(8)));
    } else if (pick.startsWith('list:')) {
      await repo.moveToList(task, pick.substring(5));
    } else if (pick == 'hide') {
      widget.onClose();
    } else if (pick == 'delete') {
      await repo.deleteTask(task.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final task = widget.task;
    final repo = ref.watch(tasksRepositoryProvider);
    final people = ref.watch(teamPeopleProvider);
    final lists = ref.watch(taskListsProvider).value ?? const <TaskList>[];
    final now = ref.watch(nowProvider);
    final today = Day.of(now);
    final ask = ref.watch(tasksBreakDownProvider);
    final who = people.maybe(task.assignee);
    final history = task.history.length > 6 ? task.history.sublist(task.history.length - 6) : task.history;
    for (final s in task.steps) {
      if (_seenSteps.add(s.id)) _freshSteps.add(s.id);
    }

    final titleStyle = t.title.copyWith(height: 1.4, color: task.done ? t.t3 : t.tx, decoration: task.done ? TextDecoration.lineThrough : TextDecoration.none, decorationColor: t.t3);

    return GlassPanel(
      solid: widget.floating,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 46,
            child: Padding(
              padding: const EdgeInsets.only(left: 14, right: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Details', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                  ),
                  WIconButton(icon: LucideIcons.flag, label: task.flagged ? 'Remove the flag' : 'Flag this task', active: task.flagged, onTap: () => repo.setFlagged(task, !task.flagged)),
                  const SizedBox(width: 4),
                  Builder(
                    builder: (anchor) => WIconButton(icon: LucideIcons.ellipsis, label: 'More', onTap: () => _more(anchor, lists, today)),
                  ),
                  if (widget.floating) ...[const SizedBox(width: 4), WIconButton(icon: LucideIcons.x, label: 'Close details', onTap: widget.onClose)],
                ],
              ),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CheckCircle(on: task.done, onTap: () => repo.setDone(task, !task.done), label: '${task.done ? 'Mark not done' : 'Mark done'}: ${task.title}'),
                      const SizedBox(width: 10),
                      Expanded(
                        child: InlineText(key: const ValueKey('task-title-field'), text: task.title, label: 'Task name', style: titleStyle, onSave: (v) => repo.rename(task, v)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  InlineText(
                    key: const ValueKey('task-notes-field'),
                    text: task.notes,
                    label: 'Notes',
                    hint: 'Add a note',
                    multiline: true,
                    allowEmpty: true,
                    style: t.body.copyWith(color: t.t2, height: 1.45),
                    onSave: (v) => repo.setNotes(task, v),
                  ),
                  const SizedBox(height: 12),
                  GroupLabel(
                    'Steps',
                    padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
                    trailing: task.steps.isEmpty ? null : SwapText('${task.stepsDone} of ${task.steps.length}', style: t.caption),
                  ),
                  const SizedBox(height: 6),
                  WCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final s in task.steps) ...[
                          _StepRow(
                            key: ValueKey('step-${s.id}'),
                            step: s,
                            pop: _freshSteps.contains(s.id),
                            onToggle: () => repo.toggleStep(task, s.id),
                            onRename: (v) => repo.renameStep(task, s.id, v),
                          ),
                          const Hairline(indent: 40),
                        ],
                        ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 36),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Row(
                              children: [
                                SizedBox(width: 18, child: Icon(LucideIcons.plus, size: 14, color: t.t3)),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    key: const ValueKey('new-step-field'),
                                    controller: _step,
                                    focusNode: _stepFocus,
                                    onSubmitted: (_) => _addStep(),
                                    cursorColor: t.accentText,
                                    cursorWidth: 1.5,
                                    style: t.body,
                                    decoration: InputDecoration(
                                      isCollapsed: true,
                                      border: InputBorder.none,
                                      hintText: 'Add a step',
                                      hintStyle: t.body.copyWith(color: t.t3),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 30,
                    child: _busy
                        ? const Center(child: ShimmerText('Thinking of smaller steps…', style: TextStyle(fontSize: 12, height: 1.2)))
                        : _made != null
                        ? Padding(
                            padding: const EdgeInsets.only(left: 2),
                            child: Row(
                              children: [
                                const Spark(size: 12),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'AI added ${_made!.steps.length} ${_made!.steps.length == 1 ? 'step' : 'steps'}.${_made!.onDevice ? ' Made on ${os.thisDevice}.' : ''}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.caption,
                                  ),
                                ),
                              ],
                            ),
                          ).rise()
                        : Hinted(
                            hint: ask == null ? 'AI is not set up yet' : null,
                            child: SoftButton(label: 'Break it down with AI', icon: LucideIcons.sparkle, onTap: ask == null ? null : () => _breakDown(ask)),
                          ),
                  ),
                  if (_problem != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6, left: 2),
                      child: Text(_problem!, style: t.caption.copyWith(color: t.bad)),
                    ),
                  const SizedBox(height: 12),
                  WCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _MetaRow(
                          label: 'Due',
                          onTap: (anchor) => showPop<void>(
                            anchor,
                            width: 236,
                            alignRight: true,
                            builder: (_) => _DuePicker(task: task, today: today),
                          ),
                          child: Text(
                            dueExact(task.due, task.dueMinutes, today),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.body.copyWith(color: task.due == null ? t.t2 : (isLate(task, today) ? t.bad : t.tx)),
                          ),
                        ),
                        const Hairline(indent: 12),
                        _MetaRow(
                          label: 'Assigned to',
                          onTap: (anchor) async {
                            final pick = await showPopMenu<String>(
                              anchor,
                              alignRight: true,
                              width: 208,
                              items: [
                                for (final p in people) PopItem(label: p.name, value: p.id, leading: Face(p, size: 16), checked: p.id == task.assignee),
                                const PopDivider(),
                                PopItem(label: 'Nobody', value: '', checked: task.assignee == null),
                              ],
                            );
                            if (pick != null) await repo.setAssignee(task, pick.isEmpty ? null : pick);
                          },
                          child: who == null
                              ? Text(
                                  'Nobody',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.body.copyWith(color: t.t2),
                                )
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Face(who, size: 20),
                                    const SizedBox(width: 10),
                                    Flexible(
                                      child: Text(who.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body),
                                    ),
                                  ],
                                ),
                        ),
                        if (task.source != null) ...[
                          const Hairline(indent: 12),
                          _MetaRow(
                            label: 'From',
                            child: SourceLink(source: task.source!, style: t.body),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (history.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const GroupLabel('Activity', padding: EdgeInsets.fromLTRB(2, 4, 2, 0)),
                    for (final e in history)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(2, 8, 2, 0),
                        child: Row(
                          children: [
                            if (e.by == aiActor) const Avatar(name: 'Wren AI', size: 20, ai: true) else Face(people.person(e.by), size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                historyLine(e, repo.me, people),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, height: 1.3, color: t.tx),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(historyTime(e, now), style: t.caption),
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
            child: Row(
              children: [
                Icon(LucideIcons.lock, size: 12, color: t.t2),
                const SizedBox(width: 6),
                Expanded(
                  child: Text('Encrypted. Only people with this list can read it.', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({super.key, required this.step, required this.pop, required this.onToggle, required this.onRename});
  final TaskStep step;
  final bool pop;
  final VoidCallback onToggle;
  final ValueChanged<String> onRename;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 35),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        child: Row(
          children: [
            CheckCircle(on: step.done, size: 18, onTap: onToggle, label: '${step.done ? 'Mark not done' : 'Mark done'}: ${step.title}'),
            const SizedBox(width: 10),
            Expanded(
              child: InlineText(
                text: step.title,
                allowEmpty: true,
                style: t.body.copyWith(height: 1.35, color: step.done ? t.t3 : t.tx, decoration: step.done ? TextDecoration.lineThrough : TextDecoration.none, decorationColor: t.t3),
                onSave: onRename,
              ),
            ),
            if (step.ai) ...[
              const SizedBox(width: 8),
              Tooltip(
                message: 'Added by AI',
                child: Spark(size: 12, color: t.accentText),
              ),
            ],
          ],
        ),
      ),
    );
    return pop ? row.pop(origin: const Alignment(-.85, 0)) : row;
  }
}

/// A line in the grey card: a name on the left, the value on the right.
class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.label, required this.child, this.onTap});
  final String label;
  final Widget child;
  final void Function(BuildContext anchor)? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    Widget row(bool hovered) => AnimatedContainer(
      duration: WMotion.fast,
      constraints: const BoxConstraints(minHeight: 35),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: hovered ? t.f1 : t.f1.withValues(alpha: 0),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 84),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.body.copyWith(color: t.t2),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Align(alignment: Alignment.centerRight, child: child),
          ),
        ],
      ),
    );
    if (onTap == null) return row(false);
    return Builder(
      builder: (anchor) => Pressable(onTap: () => onTap!(anchor), radius: 0, label: label, builder: (context, s) => row(s.hovered)),
    );
  }
}

/// Pick a due day and, if wanted, a time.
class _DuePicker extends ConsumerStatefulWidget {
  const _DuePicker({required this.task, required this.today});
  final Task task;
  final Day today;

  @override
  ConsumerState<_DuePicker> createState() => _DuePickerState();
}

class _DuePickerState extends ConsumerState<_DuePicker> {
  late Day _month = (widget.task.due ?? widget.today).monthStart;
  late final _time = TextEditingController(text: widget.task.dueMinutes == null ? '' : minutesText(widget.task.dueMinutes!, pad: true));
  bool _badTime = false;

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  /// The typed time, or null when the field is empty. Marks the field when
  /// the text is not a time.
  ({bool ok, int? minutes}) _readTime() {
    final text = _time.text.trim();
    if (text.isEmpty) return (ok: true, minutes: null);
    final m = parseClock(text);
    setState(() => _badTime = m == null);
    return (ok: m != null, minutes: m);
  }

  void _set(Day? day) {
    final time = _readTime();
    if (!time.ok) return;
    ref.read(tasksRepositoryProvider).setDue(widget.task, day, minutes: time.minutes);
    closePop<void>(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final today = widget.today;
    final due = widget.task.due;
    final nextWeek = today.weekStart.addDays(7);
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PopRow(label: 'Today', note: today.shortWeekday, checked: due == today, onTap: () => _set(today)),
          PopRow(label: 'Tomorrow', note: today.addDays(1).shortWeekday, checked: due == today.addDays(1), onTap: () => _set(today.addDays(1))),
          PopRow(label: 'Next week', note: nextWeek.weekdayDayMonth, checked: due == nextWeek, onTap: () => _set(nextWeek)),
          PopRow(label: 'No date', checked: due == null, onTap: () => _set(null)),
          Container(height: 1, margin: const EdgeInsets.symmetric(vertical: 6), color: t.line),
          MiniMonth(month: _month, today: today, picked: due, onPick: _set, onMonth: (m) => setState(() => _month = m)),
          Container(height: 1, margin: const EdgeInsets.symmetric(vertical: 6), color: t.line),
          Row(
            children: [
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Time',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.body.copyWith(color: _badTime ? t.bad : t.t2),
                ),
              ),
              SizedBox(
                width: 112,
                child: WField(
                  key: const ValueKey('due-time-field'),
                  controller: _time,
                  height: 28,
                  radius: 8,
                  hint: 'No time',
                  padding: const EdgeInsets.only(left: 9, right: 4),
                  onSubmitted: (_) => _set(due ?? today),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
