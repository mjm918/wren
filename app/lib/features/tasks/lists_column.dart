import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../calendar/kit/bits.dart';
import '../calendar/kit/day.dart';
import '../calendar/kit/now.dart';
import '../calendar/kit/popover.dart';
import 'models.dart';
import 'tasks_logic.dart';
import 'tasks_state.dart';

/// The left column: four shortcuts with live counts, then the lists.
class ListsColumn extends ConsumerStatefulWidget {
  const ListsColumn({super.key, required this.view});

  /// What is open in the middle, so the right row can be marked.
  final TasksView? view;

  @override
  ConsumerState<ListsColumn> createState() => _ListsColumnState();
}

class _ListsColumnState extends ConsumerState<ListsColumn> {
  final _search = TextEditingController();
  bool _adding = false;
  String? _renaming;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _open(TasksView v) {
    ref.set(tasksViewProvider, v);
    ref.set(selectedTaskProvider, null);
    ref.set(showOlderDoneProvider, false);
    if (ref.read(taskSearchProvider).isNotEmpty) _closeSearch();
  }

  void _closeSearch() {
    _search.clear();
    ref.set(taskSearchProvider, '');
    ref.set(taskSearchOpenProvider, false);
  }

  Future<void> _listMenu(BuildContext rowContext, TaskList list, Offset at, int tasks) async {
    final pick = await showPopMenu<String>(
      rowContext,
      anchor: at & Size.zero,
      width: 180,
      items: const [
        PopItem(label: 'Rename', value: 'rename', icon: LucideIcons.pencil),
        PopDivider(),
        PopItem(label: 'Delete list', value: 'delete', icon: LucideIcons.trash2, danger: true),
      ],
    );
    if (!mounted) return;
    if (pick == 'rename') setState(() => _renaming = list.id);
    if (pick == 'delete' && rowContext.mounted) {
      final yes = await showPop<bool>(
        rowContext,
        width: 236,
        builder: (context) => _ConfirmDelete(name: list.name, tasks: tasks),
      );
      if (yes == true) await ref.read(tasksRepositoryProvider).deleteList(list.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final lists = ref.watch(taskListsProvider).value ?? const <TaskList>[];
    final tasks = ref.watch(allTasksProvider).value ?? const <Task>[];
    final repo = ref.watch(tasksRepositoryProvider);
    final today = Day.of(ref.watch(nowProvider));
    final counts = smartCounts(tasks, today, repo.me);
    final searching = ref.watch(taskSearchOpenProvider);
    final query = ref.watch(taskSearchProvider);
    final view = query.trim().isEmpty ? widget.view : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragToMoveArea(
          child: SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.only(left: 20, right: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text('Tasks', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title),
                  ),
                  WIconButton(icon: LucideIcons.search, label: 'Search tasks', active: searching, onTap: () => searching ? _closeSearch() : ref.set(taskSearchOpenProvider, true)),
                  WIconButton(icon: LucideIcons.plus, label: 'New list', onTap: () => setState(() => _adding = true)),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 240),
          curve: WMotion.easeOut,
          alignment: Alignment.topCenter,
          child: !searching
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: WField(
                    controller: _search,
                    autofocus: true,
                    height: 28,
                    radius: 9,
                    hint: 'Search tasks',
                    padding: const EdgeInsets.only(left: 8, right: 2),
                    leading: Icon(LucideIcons.search, size: 14, color: t.t2),
                    onChanged: (v) => ref.set(taskSearchProvider, v),
                    trailing: [
                      if (query.isNotEmpty)
                        WIconButton(
                          icon: LucideIcons.x,
                          label: 'Clear search',
                          size: 22,
                          iconSize: 13,
                          onTap: () {
                            _search.clear();
                            ref.set(taskSearchProvider, '');
                          },
                        ),
                    ],
                  ),
                ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(child: _card(SmartKind.today, LucideIcons.calendar, t.accent, counts, view).rise(1)),
                  const SizedBox(width: 8),
                  Expanded(child: _card(SmartKind.planned, LucideIcons.clock, const Color(0xFFDC4A3F), counts, view).rise(2)),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: _card(SmartKind.mine, LucideIcons.userRound, const Color(0xFFD9820F), counts, view).rise(3)),
                  const SizedBox(width: 8),
                  Expanded(child: _card(SmartKind.done, LucideIcons.check, const Color(0xFF77777D), counts, view).rise(4)),
                ],
              ),
            ],
          ),
        ),
        const GroupLabel('My lists', padding: EdgeInsets.fromLTRB(20, 22, 20, 6)),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              for (final l in lists)
                Padding(
                  padding: const EdgeInsets.only(bottom: 1),
                  child: Builder(
                    builder: (rowContext) => GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onSecondaryTapUp: (d) => _listMenu(rowContext, l, d.globalPosition, tasks.where((x) => x.listId == l.id).length),
                      child: _ListRow(
                        key: ValueKey('list-${l.id}'),
                        list: l,
                        open: openCount(tasks, l.id),
                        selected: view?.listId == l.id,
                        renaming: _renaming == l.id,
                        onTap: () => _open(TasksView.list(l.id)),
                        onRename: (name) {
                          repo.renameList(l, name);
                          setState(() => _renaming = null);
                        },
                        onCancel: () => setState(() => _renaming = null),
                      ),
                    ),
                  ),
                ),
              if (_adding)
                _NewListRow(
                  onSave: (name) async {
                    setState(() => _adding = false);
                    final list = await repo.addList(name);
                    if (mounted) _open(TasksView.list(list.id));
                  },
                  onCancel: () => setState(() => _adding = false),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
          child: Pressable(
            onTap: () => setState(() => _adding = true),
            radius: 8,
            builder: (context, s) => AnimatedContainer(
              duration: WMotion.fast,
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(color: s.hovered ? t.f1 : Colors.transparent, borderRadius: BorderRadius.circular(8)),
              child: Row(
                children: [
                  Icon(LucideIcons.plus, size: 16, color: t.t2),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      'Add list',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.body.copyWith(height: 1.2, color: t.t2),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _card(SmartKind kind, IconData icon, Color color, Map<SmartKind, int> counts, TasksView? view) =>
      _SmartCard(key: ValueKey('smart-${kind.name}'), label: kind.label, icon: icon, color: color, count: counts[kind] ?? 0, selected: view?.smart == kind, onTap: () => _open(TasksView.smart(kind)));
}

class _SmartCard extends StatelessWidget {
  const _SmartCard({super.key, required this.label, required this.icon, required this.color, required this.count, required this.selected, required this.onTap});
  final String label;
  final IconData icon;
  final Color color;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 12,
      pressScale: .96,
      selected: selected,
      label: '$label, $count',
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 9),
        decoration: BoxDecoration(
          color: selected ? t.f3 : (s.hovered ? t.f2 : t.card),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: t.cardRim, width: .5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                  child: Icon(icon, size: 13, color: Colors.white),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: SwapText(
                      '$count',
                      style: TextStyle(fontSize: 20, height: 1, fontWeight: FontWeight.w700, letterSpacing: -.3, color: t.tx, fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 9),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 1.4, fontWeight: FontWeight.w600, color: t.t2),
            ),
          ],
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot(this.color);
  final int? color;

  @override
  Widget build(BuildContext context) => Container(
    width: 10,
    height: 10,
    margin: const EdgeInsets.symmetric(horizontal: 3),
    decoration: BoxDecoration(color: color == null ? context.wt.accent : Color(color!), shape: BoxShape.circle),
  );
}

class _ListRow extends StatelessWidget {
  const _ListRow({super.key, required this.list, required this.open, required this.selected, required this.renaming, required this.onTap, required this.onRename, required this.onCancel});

  final TaskList list;
  final int open;
  final bool selected, renaming;
  final VoidCallback onTap, onCancel;
  final ValueChanged<String> onRename;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: renaming ? null : onTap,
      radius: 8,
      selected: selected,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(color: selected ? t.f2 : (s.hovered ? t.f1 : Colors.transparent), borderRadius: BorderRadius.circular(8)),
        child: Row(
          children: [
            _Dot(list.color),
            const SizedBox(width: 9),
            Expanded(
              child: renaming
                  ? InlineText(key: const ValueKey('rename-list-field'), text: list.name, autofocus: true, style: t.body.copyWith(height: 1.2), onSave: onRename, onCancel: onCancel)
                  // Same weight when selected: only the row fill changes.
                  : Text(list.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(height: 1.2)),
            ),
            if (!renaming) ...[
              const SizedBox(width: 6),
              SwapText('$open', style: t.small.copyWith(height: 1.2, fontFeatures: const [FontFeature.tabularFigures()])),
            ],
          ],
        ),
      ),
    );
  }
}

class _NewListRow extends StatelessWidget {
  const _NewListRow({required this.onSave, required this.onCancel});
  final ValueChanged<String> onSave;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(color: t.f1, borderRadius: BorderRadius.circular(8)),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: t.t3, width: 1.5),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: InlineText(key: const ValueKey('new-list-field'), text: '', hint: 'List name', autofocus: true, style: t.body.copyWith(height: 1.2), onSave: onSave, onCancel: onCancel),
          ),
        ],
      ),
    ).pop(origin: Alignment.centerLeft);
  }
}

class _ConfirmDelete extends StatelessWidget {
  const _ConfirmDelete({required this.name, required this.tasks});
  final String name;
  final int tasks;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Delete “$name”?', style: t.bodyStrong),
          const SizedBox(height: 3),
          Text(tasks == 0 ? 'The list is empty.' : 'Its $tasks ${tasks == 1 ? 'task goes' : 'tasks go'} too, for everyone.', style: t.small),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: WButton(label: 'Cancel', expand: true, onTap: () => closePop<bool>(context, false)),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: WButton(label: 'Delete', danger: true, expand: true, onTap: () => closePop<bool>(context, true)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
