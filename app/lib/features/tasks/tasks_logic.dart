import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

import '../calendar/kit/day.dart';
import '../calendar/kit/people.dart';
import 'models.dart';

/// The four round shortcuts over the lists.
enum SmartKind {
  today('Today'),
  planned('Planned'),
  mine('Assigned to me'),
  done('Done');

  const SmartKind(this.label);
  final String label;
}

/// What the middle of the screen shows: one list, or one of the shortcuts.
@immutable
class TasksView {
  const TasksView.list(String this.listId) : smart = null;
  const TasksView.smart(SmartKind this.smart) : listId = null;

  final String? listId;
  final SmartKind? smart;

  @override
  bool operator ==(Object other) => other is TasksView && other.listId == listId && other.smart == smart;

  @override
  int get hashCode => Object.hash(listId, smart);
}

/// Which group a task sits in. It follows the due date: today or late goes
/// to Today, the rest of this week to This week, and everything after that
/// (or with no date) to Later.
TaskSection sectionOf(Task t, Day today) {
  final d = t.due;
  if (d == null) return TaskSection.later;
  if (d <= today) return TaskSection.today;
  if (d <= today.weekStart.addDays(6)) return TaskSection.week;
  return TaskSection.later;
}

/// The due date a task gets when it is moved to [section].
Day dueForSection(TaskSection section, Day today) {
  switch (section) {
    case TaskSection.today:
      return today;
    case TaskSection.week:
      // Friday while the work week is on, then Sunday. On Sunday there is
      // nothing left of the week, so it stays today.
      if (today.weekday < 5) return today.weekStart.addDays(4);
      if (today.weekday < 7) return today.weekStart.addDays(6);
      return today;
    case TaskSection.later:
      return today.weekStart.addDays(7);
  }
}

bool _doneBefore(Task t, Day today) => t.done && (t.doneAt == null || Day.of(DateTime.fromMillisecondsSinceEpoch(t.doneAt!)) < today);

bool isLate(Task t, Day today) => !t.done && t.due != null && t.due! < today;

/// Short words for a due date, for the line under a task: "Today, 17:00",
/// "Tomorrow", "Wednesday", "Next week", "24 Dec".
String dueWords(Day due, int? minutes, Day today) {
  final gap = due.since(today);
  final nextWeek = today.weekStart.addDays(7);
  String day;
  if (gap == 0) {
    day = 'Today';
  } else if (gap == 1) {
    day = 'Tomorrow';
  } else if (gap == -1) {
    day = 'Yesterday';
  } else if (gap > 0 && due < nextWeek) {
    day = due.longWeekday;
  } else if (due >= nextWeek && due < nextWeek.addDays(7)) {
    day = 'Next week';
  } else {
    day = due.year == today.year ? due.dayMonth : '${due.dayMonth} ${due.year}';
  }
  return minutes == null ? day : '$day, ${minutesText(minutes, pad: true)}';
}

/// The exact due date, for the details panel: "Today, 17:00", "Wed 9 Dec".
String dueExact(Day? due, int? minutes, Day today) {
  if (due == null) return 'No date';
  final gap = due.since(today);
  var day = gap == 0 ? 'Today' : (gap == 1 ? 'Tomorrow' : (gap == -1 ? 'Yesterday' : due.weekdayDayMonth));
  if (gap.abs() > 1 && due.year != today.year) day = '$day ${due.year}';
  return minutes == null ? day : '$day, ${minutesText(minutes, pad: true)}';
}

/// The small line under a task in a list.
String subLine(Task t, DateTime now, String me) {
  final today = Day.of(now);
  if (t.done) {
    if (t.doneAt == null) return 'Done';
    final at = DateTime.fromMillisecondsSinceEpoch(t.doneAt!);
    final gap = Day.of(at).since(today);
    if (gap == 0) return 'Done today, ${timeOf(at, pad: true)}';
    if (gap == -1) return 'Done yesterday';
    return 'Done ${Day.of(at).dayMonth}';
  }
  final parts = <String>[
    if (t.due != null) dueWords(t.due!, t.dueMinutes, today),
    if (t.source != null && t.source!.short.isNotEmpty) 'from ${t.source!.short}' else if (t.createdBy == me) 'added by you',
  ];
  return parts.join(' · ');
}

/// One line of a task's history in plain words.
String historyLine(TaskEvent e, String me, List<TeamPerson> people) {
  String who(String id) => id == aiActor ? 'Wren AI' : (id == me ? 'You' : people.person(id).firstName);
  final by = who(e.by);
  switch (e.what) {
    case 'made':
      return '$by made this task';
    case 'took':
      return '$by took this task';
    case 'gave':
      final to = e.to == null ? 'nobody' : (e.to == me ? 'you' : people.person(e.to!).firstName);
      return '$by gave this to $to';
    case 'done':
      return '$by marked this done';
    case 'opened':
      return '$by opened this again';
    default:
      return '$by changed this task';
  }
}

/// The time of a history line: the clock time today, the date before that.
String historyTime(TaskEvent e, DateTime now) {
  final at = DateTime.fromMillisecondsSinceEpoch(e.at);
  return Day.of(at) == Day.of(now) ? timeOf(at, pad: true) : Day.of(at).dayMonth;
}

bool inSmart(Task t, SmartKind kind, Day today, String me) => switch (kind) {
  SmartKind.today => !t.done && t.due != null && t.due! <= today,
  SmartKind.planned => !t.done && t.due != null,
  SmartKind.mine => !t.done && t.assignee == me,
  SmartKind.done => t.done,
};

Map<SmartKind, int> smartCounts(Iterable<Task> tasks, Day today, String me) => {for (final k in SmartKind.values) k: tasks.where((t) => inSmart(t, k, today, me)).length};

int openCount(Iterable<Task> tasks, String listId) => tasks.where((t) => t.listId == listId && !t.done).length;

/// A heading and the tasks under it.
@immutable
class TaskGroup {
  const TaskGroup({required this.title, required this.tasks, this.section, this.listId});
  final String title;
  final List<Task> tasks;
  final TaskSection? section;
  final String? listId;
}

/// One list, ready to draw.
@immutable
class ListPage {
  const ListPage({required this.groups, required this.older, required this.done, required this.total});

  /// Today, This week, Later. A group with no tasks is left out.
  final List<TaskGroup> groups;

  /// Tasks ticked before today. They are folded away under "N more done tasks".
  final List<Task> older;
  final int done, total;

  int get open => total - done;
  int get percent => total == 0 ? 0 : (done / total * 100).round();
  Iterable<Task> get visible => groups.expand((g) => g.tasks);
}

ListPage buildListPage(Iterable<Task> all, String listId, DateTime now) {
  final today = Day.of(now);
  final mine = all.where((t) => t.listId == listId).sortedBy<num>((t) => t.order);
  final older = mine.where((t) => _doneBefore(t, today)).sortedBy<num>((t) => -(t.doneAt ?? 0));
  final shown = mine.where((t) => !_doneBefore(t, today));
  return ListPage(
    groups: [
      for (final s in TaskSection.values)
        if (shown.any((t) => sectionOf(t, today) == s)) TaskGroup(title: s.label, section: s, tasks: shown.where((t) => sectionOf(t, today) == s).toList()),
    ],
    older: older,
    done: mine.where((t) => t.done).length,
    total: mine.length,
  );
}

int _byDue(Task a, Task b) {
  final ad = a.due, bd = b.due;
  if (ad == null || bd == null) return ad == bd ? a.order.compareTo(b.order) : (ad == null ? 1 : -1);
  final c = ad.compareTo(bd);
  if (c != 0) return c;
  final am = a.dueMinutes ?? 24 * 60, bm = b.dueMinutes ?? 24 * 60;
  return am != bm ? am.compareTo(bm) : a.order.compareTo(b.order);
}

/// A shortcut ("Today", "Done"...): tasks from every list, one group per list.
List<TaskGroup> buildSmartPage(Iterable<Task> all, List<TaskList> lists, SmartKind kind, DateTime now, String me) {
  final today = Day.of(now);
  return [
    for (final l in lists)
      if (all.any((t) => t.listId == l.id && inSmart(t, kind, today, me)))
        TaskGroup(
          title: l.name,
          listId: l.id,
          tasks: all.where((t) => t.listId == l.id && inSmart(t, kind, today, me)).sorted(kind == SmartKind.done ? (a, b) => (b.doneAt ?? 0).compareTo(a.doneAt ?? 0) : _byDue),
        ),
  ];
}

bool matches(Task t, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return t.title.toLowerCase().contains(q) || t.notes.toLowerCase().contains(q) || t.steps.any((s) => s.title.toLowerCase().contains(q));
}

/// Search results from every list, open tasks first, one group per list.
List<TaskGroup> buildSearchPage(Iterable<Task> all, List<TaskList> lists, String query) => [
  for (final l in lists)
    if (all.any((t) => t.listId == l.id && matches(t, query)))
      TaskGroup(title: l.name, listId: l.id, tasks: all.where((t) => t.listId == l.id && matches(t, query)).sorted((a, b) => a.done != b.done ? (a.done ? 1 : -1) : _byDue(a, b))),
];
