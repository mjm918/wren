import 'package:collection/collection.dart';
import 'package:uuid/uuid.dart';

import '../../data/record_store.dart';
import '../calendar/kit/day.dart';
import 'models.dart';
import 'tasks_logic.dart';

/// Colours a new list can get, in turn. Null is the accent colour.
const listColors = <int?>[null, 0xFF2A9A62, 0xFFB9841A, 0xFFCF4A87, 0xFF7D63D6, 0xFF1F97A8, 0xFFD9603F];

/// Every read and write of Tasks goes through here, and from here to the
/// team's [RecordStore].
class TasksRepository {
  TasksRepository(this.store, {required this.now});

  final RecordStore store;

  /// The clock. Used for "done at", history lines and "today".
  final DateTime Function() now;

  static const _uuid = Uuid();

  String get me => store.me;
  int get _ms => now().millisecondsSinceEpoch;

  Stream<List<TaskList>> watchLists() => store.watch(TaskKinds.list).map((rs) => rs.map((r) => TaskList.fromJson({...r.data, 'id': r.id})).sortedBy<num>((l) => l.order));

  Stream<List<Task>> watchTasks() => store.watch(TaskKinds.task).map((rs) => rs.map((r) => Task.fromJson({...r.data, 'id': r.id})).sortedBy<num>((t) => t.order));

  Stream<List<TaskIdea>> watchIdeas() => store.watch(TaskKinds.idea).map((rs) => rs.map((r) => TaskIdea.fromJson({...r.data, 'id': r.id})).sortedBy<num>((i) => i.order));

  Future<void> _put(Task t) => store.put(TaskKinds.task, t.id, t.toJson());

  // Lists

  Future<TaskList> addList(String name) async {
    final lists = await store.list(TaskKinds.list);
    final list = TaskList(id: _uuid.v4(), name: name.trim(), color: listColors[lists.length % listColors.length], members: [me], order: _ms.toDouble());
    await store.put(TaskKinds.list, list.id, list.toJson());
    return list;
  }

  Future<void> renameList(TaskList list, String name) async {
    final n = name.trim();
    if (n.isEmpty || n == list.name) return;
    await store.put(TaskKinds.list, list.id, list.copyWith(name: n).toJson());
  }

  /// Deletes a list with its tasks and its AI ideas.
  Future<void> deleteList(String listId) async {
    for (final r in await store.list(TaskKinds.task)) {
      if (r.data['list'] == listId) await store.remove(TaskKinds.task, r.id);
    }
    for (final r in await store.list(TaskKinds.idea)) {
      if (r.data['list'] == listId) await store.remove(TaskKinds.idea, r.id);
    }
    await store.remove(TaskKinds.list, listId);
  }

  // Tasks

  Future<Task?> addTask({required String listId, required String title, Day? due, int? dueMinutes, String? assignee, TaskSource? source}) async {
    final text = title.trim();
    if (text.isEmpty) return null;
    final ms = _ms;
    final task = Task(
      id: _uuid.v4(),
      listId: listId,
      title: text,
      due: due,
      dueMinutes: dueMinutes,
      assignee: assignee,
      source: source,
      createdBy: me,
      order: ms.toDouble(),
      history: [TaskEvent(by: me, what: 'made', at: ms)],
    );
    await _put(task);
    return task;
  }

  Future<void> rename(Task t, String title) async {
    final text = title.trim();
    if (text.isEmpty || text == t.title) return;
    await _put(t.copyWith(title: text));
  }

  Future<void> setNotes(Task t, String notes) => _put(t.copyWith(notes: notes.trim()));

  Future<void> setDone(Task t, bool done) {
    if (t.done == done) return Future.value();
    final ms = _ms;
    return _put(
      t.copyWith(
        done: done,
        doneAt: done ? ms : null,
        history: [
          ...t.history,
          TaskEvent(by: me, what: done ? 'done' : 'opened', at: ms),
        ],
      ),
    );
  }

  Future<void> setAssignee(Task t, String? person) {
    if (t.assignee == person) return Future.value();
    return _put(
      t.copyWith(
        assignee: person,
        history: [
          ...t.history,
          if (person != null) TaskEvent(by: me, what: person == me ? 'took' : 'gave', at: _ms, to: person == me ? null : person),
        ],
      ),
    );
  }

  /// Sets the due day and time. A time with no day is dropped.
  Future<void> setDue(Task t, Day? due, {int? minutes}) => _put(t.copyWith(due: due, dueMinutes: due == null ? null : minutes));

  Future<void> setFlagged(Task t, bool flagged) => _put(t.copyWith(flagged: flagged));

  /// Moves a task to Today, This week or Later by changing its due date.
  Future<void> moveToSection(Task t, TaskSection section) {
    final today = Day.of(now());
    if (sectionOf(t, today) == section) return Future.value();
    return _put(t.copyWith(due: dueForSection(section, today)));
  }

  Future<void> moveToList(Task t, String listId) => t.listId == listId ? Future.value() : _put(t.copyWith(listId: listId, order: _ms.toDouble()));

  Future<void> deleteTask(String id) => store.remove(TaskKinds.task, id);

  // Steps

  Future<void> addSteps(Task t, Iterable<String> titles, {bool ai = false}) {
    final added = [
      for (final s in titles)
        if (s.trim().isNotEmpty) TaskStep(id: _uuid.v4(), title: s.trim(), ai: ai),
    ];
    if (added.isEmpty) return Future.value();
    return _put(t.copyWith(steps: [...t.steps, ...added]));
  }

  Future<void> toggleStep(Task t, String stepId) => _put(t.copyWith(steps: [for (final s in t.steps) s.id == stepId ? s.copyWith(done: !s.done) : s]));

  Future<void> renameStep(Task t, String stepId, String title) {
    final text = title.trim();
    if (text.isEmpty) return removeStep(t, stepId);
    return _put(t.copyWith(steps: [for (final s in t.steps) s.id == stepId ? s.copyWith(title: text) : s]));
  }

  Future<void> removeStep(Task t, String stepId) => _put(t.copyWith(steps: t.steps.where((s) => s.id != stepId).toList()));

  // Ideas from AI

  /// Turns an idea into a real task for today and takes the idea away.
  Future<Task?> acceptIdea(TaskIdea idea) async {
    final task = await addTask(listId: idea.listId, title: idea.title, due: Day.of(now()), assignee: idea.assignee, source: idea.source);
    await store.remove(TaskKinds.idea, idea.id);
    return task;
  }

  Future<void> dismissIdea(String id) => store.remove(TaskKinds.idea, id);
}

/// Fills [store] with the lists, tasks and ideas from the design board.
/// Dates are set from [now], so "today" on the board is today.
void seedTasksDemo(MemoryRecordStore store, DateTime now) {
  final today = Day.of(now);
  int at(int hour, int minute, [int daysAgo = 0]) => today.addDays(-daysAgo).at(hour, minute).millisecondsSinceEpoch;
  final ship = today.addDays(3);
  const all = ['mei', 'daniel', 'ravi', 'sofia', 'aina', 'tomas'];

  store.seed(TaskKinds.list, [
    TaskList(id: 'launch', name: 'Launch', note: 'Ships on ${ship.longWeekday}, ${ship.dayMonth}', members: all, order: 0).toJson(),
    const TaskList(id: 'website', name: 'Website', color: 0xFF2A9A62, members: all, order: 1).toJson(),
    const TaskList(id: 'hiring', name: 'Hiring', color: 0xFFB9841A, members: ['aina', 'tomas', 'sofia'], order: 2).toJson(),
    const TaskList(id: 'personal', name: 'Personal', color: 0xFFCF4A87, members: ['aina'], order: 3).toJson(),
  ]);

  var n = 0;
  Task open(String id, String list, String title, {Day? due, int? minutes, String? who, String by = 'aina', TaskSource? source}) =>
      Task(id: id, listId: list, title: title, due: due, dueMinutes: minutes, assignee: who, createdBy: by, source: source, order: (n++).toDouble());
  Task done(String id, String list, String title, int doneAt, {Day? due, String? who, String by = 'aina'}) =>
      Task(id: id, listId: list, title: title, due: due, assignee: who, createdBy: by, done: true, doneAt: doneAt, order: (n++).toDouble());

  final tasks = <Task>[
    // Launch: the six on the board, in board order.
    Task(
      id: 'price',
      listId: 'launch',
      title: 'Check the yearly price',
      notes: 'Daniel says the numbers match the sheet. Only the yearly price needs a second look before we ship on ${ship.longWeekday}.',
      due: today,
      dueMinutes: 17 * 60,
      assignee: 'aina',
      createdBy: aiActor,
      source: const TaskSource(kind: 'chat', short: 'the launch chat', label: 'launch chat, Daniel 10:33', ref: 'launch'),
      steps: const [
        TaskStep(id: 's1', title: 'Open the price sheet', done: true),
        TaskStep(id: 's2', title: 'Compare yearly and monthly'),
        TaskStep(id: 's3', title: 'Tell Mei the result'),
      ],
      history: [
        TaskEvent(by: aiActor, what: 'made', at: at(10, 34)),
        TaskEvent(by: 'aina', what: 'took', at: at(10, 38)),
      ],
      order: (n++).toDouble(),
    ),
    done('nums', 'launch', 'Check the numbers against the sheet', at(10, 33), due: today, who: 'daniel', by: 'mei'),
    open(
      'post',
      'launch',
      'Write the launch post',
      due: today.addDays(2),
      who: 'sofia',
      by: aiActor,
      source: const TaskSource(kind: 'meeting', short: 'weekly-sync', label: 'weekly-sync, meeting notes', ref: 'weekly'),
    ),
    done('draft', 'launch', 'Draft the pricing page', at(10, 24), due: today.addDays(1), who: 'mei', by: 'mei'),
    done('icons', 'launch', 'New icons for the pricing page', at(9, 58), due: today.addDays(1), who: 'ravi', by: 'ravi'),
    open('test', 'launch', 'Plan the next price test', due: today.weekStart.addDays(7), who: 'tomas', by: 'tomas'),
    // Launch: done before today. Folded under "6 more done tasks".
    done('l1', 'launch', 'Pick the launch date', at(16, 5, 1), who: 'aina'),
    done('l2', 'launch', 'Agree on the three plans', at(11, 40, 2), who: 'mei', by: 'mei'),
    done('l3', 'launch', 'Set up the price sheet', at(15, 12, 3), who: 'daniel', by: 'daniel'),
    done('l4', 'launch', 'Write the questions and answers', at(9, 30, 4), who: 'sofia', by: 'sofia'),
    done('l5', 'launch', 'Test the checkout', at(17, 45, 5), who: 'tomas', by: 'tomas'),
    done('l6', 'launch', 'Book the launch call', at(10, 10, 6), who: 'aina'),

    // Website
    open('w1', 'website', 'Fix the menu on small screens', due: today, who: 'aina', by: 'ravi'),
    open('w2', 'website', 'Add the new prices to the home page', due: today.addDays(3), who: 'mei', by: 'mei'),
    open('w3', 'website', 'Write the About page', due: today.weekStart.addDays(8), who: 'sofia', by: 'sofia'),
    open('w4', 'website', 'Make the big photos smaller', who: 'ravi', by: 'ravi'),
    open('w5', 'website', 'Check the links at the bottom', who: 'daniel', by: 'daniel'),
    done('w6', 'website', 'Buy the domain', at(12, 0, 20), who: 'aina'),
    done('w7', 'website', 'Set up hosting', at(12, 0, 18), who: 'tomas', by: 'tomas'),
    done('w8', 'website', 'Pick the colours', at(12, 0, 15), who: 'ravi', by: 'ravi'),
    done('w9', 'website', 'Draw the logo', at(12, 0, 12), who: 'ravi', by: 'ravi'),
    done('w10', 'website', 'Write the home page', at(12, 0, 9), who: 'sofia', by: 'sofia'),
    done('w11', 'website', 'Add the contact form', at(12, 0, 7), who: 'tomas', by: 'tomas'),

    // Hiring
    open('h1', 'hiring', 'Read three designer portfolios', due: today, who: 'aina', by: 'tomas'),
    open('h2', 'hiring', 'Write the job post', who: 'tomas', by: 'tomas'),
    done('h3', 'hiring', 'List what the role needs', at(14, 0, 10), who: 'aina'),
    done('h4', 'hiring', 'Agree on the pay range', at(14, 0, 8), who: 'tomas', by: 'tomas'),
    done('h5', 'hiring', 'Ask Sofia who she knows', at(14, 0, 6), who: 'aina'),

    // Personal: nobody is picked, the list is only mine.
    open('p1', 'personal', 'Renew my passport', due: today),
    open('p2', 'personal', 'Book the dentist', due: today.addDays(4)),
    open('p3', 'personal', 'Call the bank'),
    open('p4', 'personal', 'Buy a gift for Mei'),
    done('p5', 'personal', 'Pay the rent', at(8, 30, 6)),
    done('p6', 'personal', 'Order new glasses', at(19, 0, 9)),
    done('p7', 'personal', 'Back up the laptop', at(21, 15, 13)),
  ];
  store.seed(TaskKinds.task, tasks.map((t) => t.toJson()));

  store.seed(TaskKinds.idea, [
    const TaskIdea(
      id: 'fix',
      listId: 'launch',
      title: 'Answer Ravi’s two comments on the pricing page',
      source: TaskSource(kind: 'doc', short: 'Pricing page, comments', label: 'Pricing page, comments', ref: 'pricing-page'),
      assignee: 'mei',
      onDevice: true,
      order: 0,
    ).toJson(),
    const TaskIdea(
      id: 'demo',
      listId: 'launch',
      title: 'Record a short demo for the launch post',
      source: TaskSource(kind: 'meeting', short: 'weekly-sync, meeting notes', label: 'weekly-sync, meeting notes', ref: 'weekly'),
      assignee: 'sofia',
      onDevice: true,
      order: 1,
    ).toJson(),
  ]);
}
