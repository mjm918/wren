import '../sharing/share_sheet.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../calendar/kit/bits.dart';
import '../calendar/kit/day.dart';
import '../calendar/kit/now.dart';
import '../calendar/kit/people.dart';
import 'models.dart';
import 'task_board.dart';
import 'task_row.dart';
import 'tasks_logic.dart';
import 'tasks_state.dart';
import '../../platform/platform_info.dart' as os;

/// The middle of the screen: the open list with its groups, the ideas AI
/// found, and the field for a new task.
class TaskMain extends ConsumerStatefulWidget {
  const TaskMain({super.key, required this.view, required this.selectedId, required this.onPick});

  final TasksView? view;

  /// The task open in the details panel, if the panel is open.
  final String? selectedId;
  final ValueChanged<Task> onPick;

  @override
  ConsumerState<TaskMain> createState() => _TaskMainState();
}

class _TaskMainState extends ConsumerState<TaskMain> {
  final _draft = TextEditingController();
  final _focus = FocusNode();

  /// Tasks that were already there when the list opened, and the ones that
  /// came after. Only those pop in.
  final _seen = <String>{};
  final _fresh = <String>{};
  bool _primed = false;
  String? _viewKey;
  String? _lastList;

  @override
  void dispose() {
    _draft.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _add(String? listId) async {
    final text = _draft.text.trim();
    if (text.isEmpty || listId == null) return;
    _draft.clear();
    _focus.requestFocus();
    final repo = ref.read(tasksRepositoryProvider);
    await repo.addTask(listId: listId, title: text, due: Day.of(ref.read(nowProvider)), assignee: repo.me);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final lists = ref.watch(taskListsProvider).value ?? const <TaskList>[];
    final loaded = ref.watch(allTasksProvider).hasValue;
    final tasks = ref.watch(allTasksProvider).value ?? const <Task>[];
    final ideas = ref.watch(taskIdeasProvider).value ?? const <TaskIdea>[];
    final people = ref.watch(teamPeopleProvider);
    final repo = ref.watch(tasksRepositoryProvider);
    final now = ref.watch(nowProvider);
    final today = Day.of(now);
    final me = repo.me;
    final query = ref.watch(taskSearchProvider).trim();
    final board = ref.watch(tasksLayoutProvider) == 1;
    final showOlder = ref.watch(showOlderDoneProvider);

    final view = widget.view;
    final list = view?.listId == null ? null : lists.firstWhereOrNull((l) => l.id == view!.listId);
    if (list != null) _lastList = list.id;
    final searching = query.isNotEmpty;

    final String title, sub;
    List<TaskGroup> groups;
    ListPage? page;
    if (searching) {
      groups = buildSearchPage(tasks, lists, query);
      final n = groups.fold<int>(0, (a, g) => a + g.tasks.length);
      title = 'Search';
      sub = n == 0 ? 'No task has “$query” in it' : '$n ${n == 1 ? 'task has' : 'tasks have'} “$query” in it';
    } else if (view?.smart != null) {
      groups = buildSmartPage(tasks, lists, view!.smart!, now, me);
      final n = groups.fold<int>(0, (a, g) => a + g.tasks.length);
      title = view.smart!.label;
      sub = n == 0 ? 'Nothing here' : '$n ${n == 1 ? 'task' : 'tasks'} from all lists';
    } else if (list != null) {
      page = buildListPage(tasks, list.id, now);
      groups = page.groups;
      title = list.name;
      sub = list.note;
    } else {
      groups = const [];
      title = 'Tasks';
      sub = 'Add a list to start';
    }
    final older = page?.older ?? const <Task>[];

    final viewKey = '${view?.listId}/${view?.smart}/$searching';
    if (viewKey != _viewKey) {
      _viewKey = viewKey;
      _fresh.clear();
    }
    if (loaded) {
      for (final x in tasks) {
        if (_seen.add(x.id) && _primed) _fresh.add(x.id);
      }
      _primed = true;
    }
    final fresh = _fresh;

    // New tasks go to the open list. On a shortcut they go to the list that
    // was open last.
    final addTo = list?.id ?? (lists.any((l) => l.id == _lastList) ? _lastList : lists.firstOrNull?.id);
    final canAdd = !searching && view?.smart != SmartKind.done && addTo != null;
    final addName = lists.firstWhereOrNull((l) => l.id == addTo)?.name;

    Widget row(Task task) {
      final w = Padding(
        padding: const EdgeInsets.only(bottom: 1),
        child: TaskRow(
          task: task,
          sub: subLine(task, now, me),
          late: isLate(task, today),
          selected: task.id == widget.selectedId,
          person: people.maybe(task.assignee),
          onTap: () => widget.onPick(task),
          onToggle: () => repo.setDone(task, !task.done),
        ),
      );
      return KeyedSubtree(
        key: ValueKey('task-${task.id}'),
        child: fresh.contains(task.id) ? w.pop(origin: const Alignment(-.9, 0)) : w,
      );
    }

    var step = 3;
    final body = <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 18, 24, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (list != null && !searching)
                    InlineText(key: ValueKey('list-title-${list.id}'), text: list.name, label: 'List name', style: _bigTitle(t), onSave: (v) => repo.renameList(list, v)).rise()
                  else
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: _bigTitle(t)).rise(),
                  if (sub.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption).rise(1),
                    ),
                ],
              ),
            ),
            if (page != null && !searching) ...[
              const SizedBox(width: 16),
              SizedBox(
                width: 180,
                child: _Progress(done: page.done, total: page.total, percent: page.percent).rise(2),
              ),
            ],
          ],
        ),
      ),
      if (list != null && !searching && ideas.any((i) => i.listId == list.id))
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
          child: _IdeasCard(ideas: ideas.where((i) => i.listId == list.id).toList()).rise(step++),
        ),
      if (board && page != null && !searching)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
          child: TaskBoard(tasks: page.visible.toList(), fresh: fresh, selectedId: widget.selectedId, onPick: widget.onPick).rise(step++),
        )
      else
        for (final g in groups)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GroupLabel(g.title, padding: const EdgeInsets.fromLTRB(10, 14, 10, 4)),
                for (final task in g.tasks) row(task),
              ],
            ).rise(step++),
          ),
      if (groups.isEmpty && older.isEmpty && !(board && page != null))
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
          child: Text(searching ? 'Try another word.' : (canAdd ? 'No tasks yet. Type one below and press Return.' : 'Nothing is done yet.'), style: t.body.copyWith(color: t.t2)).rise(step),
        ),
      if (older.isNotEmpty && !searching)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: _MoreDone(count: older.length, open: showOlder, onTap: () => ref.set(showOlderDoneProvider, !showOlder)),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 280),
                curve: WMotion.easeOut,
                alignment: Alignment.topCenter,
                child: !showOlder
                    ? const SizedBox(width: double.infinity)
                    : Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final (i, task) in older.indexed) row(task).rise(i)]),
                      ),
              ),
            ],
          ).rise(step),
        ),
      const SizedBox(height: 12),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragToMoveArea(
          child: SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.only(left: 24, right: 12),
              child: _TopBar(list: searching ? null : list, board: board),
            ),
          ),
        ),
        const Hairline(),
        Expanded(
          child: SingleChildScrollView(
            key: ValueKey(viewKey),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: body),
          ),
        ),
        if (canAdd)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 24, 16),
            child: WField(
              controller: _draft,
              focusNode: _focus,
              hint: list != null || addName == null ? 'New task' : 'New task in $addName',
              padding: const EdgeInsets.only(left: 12, right: 8),
              leading: Icon(LucideIcons.plus, size: 16, color: t.t2),
              onSubmitted: (_) => _add(addTo),
              trailing: const [Kbd('Return')],
            ),
          ),
      ],
    );
  }

  TextStyle _bigTitle(WrenTokens t) => TextStyle(fontSize: 28, height: 1.15, fontWeight: FontWeight.w700, letterSpacing: -1.2, color: t.accentText);
}

class _TopBar extends ConsumerWidget {
  const _TopBar({required this.list, required this.board});
  final TaskList? list;
  final bool board;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final people = ref.watch(teamPeopleProvider);
    final inSync = ref.watch(tasksInSyncProvider);
    final canShare = ref.watch(shareSheetSharingProvider) != null;
    final askAi = ref.watch(tasksAskAiProvider);
    final l = list;
    final n = l?.members.length ?? 0;
    final who = n == 1 ? 'Only you' : '$n people';

    return Row(
      children: [
        if (l != null && n > 0) ...[
          FaceStack(people: [for (final id in l.members) people.person(id)]),
          const SizedBox(width: 5),
        ],
        if (l == null) ...[Icon(LucideIcons.layers, size: 16, color: t.t2), const SizedBox(width: 8)],
        if (l != null && inSync == true) ...[const PulseDot(), const SizedBox(width: 6)],
        Expanded(
          child: Text(l == null ? 'From all lists' : (inSync == null ? who : (inSync ? '$who, in sync' : '$who, sending changes…')), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
        ),
        if (l != null) ...[
          Hinted(
            hint: canShare ? null : 'Sharing needs your team\'s server',
            child: WIconButton(
              icon: LucideIcons.share,
              label: 'Share this list',
              onTap: canShare ? () => showShareSheet(context, kind: TaskKinds.list, id: l.id, title: l.name) : null,
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 124,
            child: Segmented(items: const ['List', 'Board'], index: board ? 1 : 0, onChanged: (i) => ref.set(tasksLayoutProvider, i)),
          ),
        ],
        const SizedBox(width: 14),
        Hinted(
          hint: askAi == null ? 'AI is not set up yet' : null,
          child: WButton(label: 'Ask AI', icon: LucideIcons.sparkle, onTap: askAi == null ? null : () => askAi(l)),
        ),
      ],
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.done, required this.total, required this.percent});
  final int done, total, percent;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('$done of $total done', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
            ),
            SwapText('$percent%', style: t.caption),
          ],
        ),
        const SizedBox(height: 6),
        Semantics(
          label: 'Progress, $percent percent',
          child: Container(
            height: 4,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: t.f2, borderRadius: BorderRadius.circular(2)),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: total == 0 ? 0 : done / total),
              duration: const Duration(milliseconds: 700),
              curve: WMotion.easeOut,
              builder: (context, v, _) => FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: v.clamp(0, 1),
                child: DecoratedBox(
                  decoration: BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(2)),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MoreDone extends StatelessWidget {
  const _MoreDone({required this.count, required this.open, required this.onTap});
  final int count;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.only(left: 6, top: 10),
      child: Pressable(
        onTap: onTap,
        radius: 7,
        selected: open,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          height: 26,
          padding: const EdgeInsets.only(left: 6, right: 8),
          decoration: BoxDecoration(color: s.pressed ? t.f2 : (s.hovered ? t.f1 : Colors.transparent), borderRadius: BorderRadius.circular(7)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedRotation(
                turns: open ? .25 : 0,
                duration: const Duration(milliseconds: 220),
                curve: WMotion.easeOut,
                child: Icon(LucideIcons.chevronRight, size: 12, color: s.hovered ? t.tx : t.t2),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  open ? 'Hide done tasks' : '$count more done ${count == 1 ? 'task' : 'tasks'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, height: 1.2, color: s.hovered ? t.tx : t.t2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tasks AI found in chats, docs and meetings. "Add" makes a real task.
class _IdeasCard extends ConsumerWidget {
  const _IdeasCard({required this.ideas});
  final List<TaskIdea> ideas;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final repo = ref.watch(tasksRepositoryProvider);
    final onDevice = ideas.every((i) => i.onDevice);
    return WCard(
      radius: 14,
      padding: const EdgeInsets.fromLTRB(14, 11, 6, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(
              children: [
                const Spark(alive: true),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Found in your chats and meetings', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                ),
                if (onDevice) ...[const SizedBox(width: 8), Icon(LucideIcons.lock, size: 11, color: t.t2), const SizedBox(width: 5), Text('Made on ${os.thisDevice}', style: t.caption)],
              ],
            ),
          ),
          for (final (i, idea) in ideas.indexed)
            DecoratedBox(
              key: ValueKey('idea-${idea.id}'),
              decoration: BoxDecoration(
                border: i == 0 ? null : Border(top: BorderSide(color: t.line)),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            idea.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.body.copyWith(height: 1.3, fontWeight: FontWeight.w500),
                          ),
                          Row(
                            children: [
                              Text('From ', style: t.caption),
                              Flexible(
                                child: SourceLink(source: idea.source, style: t.caption),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    WButton(label: 'Not now', onTap: () => repo.dismissIdea(idea.id)),
                    const SizedBox(width: 8),
                    WButton(label: 'Add', primary: true, onTap: () => repo.acceptIdea(idea)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The name of the chat, doc or meeting a task came from. It opens that
/// place when the app has wired [tasksOpenSourceProvider].
class SourceLink extends ConsumerWidget {
  const SourceLink({super.key, required this.source, required this.style});
  final TaskSource source;
  final TextStyle style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final open = ref.watch(tasksOpenSourceProvider);
    if (open == null) {
      return Tooltip(
        message: 'Opening this is not set up yet',
        waitDuration: const Duration(milliseconds: 300),
        child: Text(
          source.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style.copyWith(color: t.t2),
        ),
      );
    }
    return Pressable(
      onTap: () => open(source),
      radius: 4,
      builder: (context, s) => Text(
        source.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style.copyWith(color: t.accentText, decoration: s.hovered ? TextDecoration.underline : TextDecoration.none, decorationColor: t.accentText),
      ),
    );
  }
}
