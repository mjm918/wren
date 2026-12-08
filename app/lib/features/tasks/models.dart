import 'package:flutter/foundation.dart';

import '../calendar/kit/day.dart';

/// Record kinds used by Tasks.
abstract final class TaskKinds {
  static const list = 'task_list';
  static const task = 'task';
  static const idea = 'task_idea';
}

/// Who wrote a line in a task's history when it was not a person.
const aiActor = 'ai';

/// A list of tasks, like "Launch".
@immutable
class TaskList {
  const TaskList({required this.id, required this.name, this.color, this.note = '', this.members = const [], this.order = 0});

  final String id;
  final String name;

  /// Dot colour as 0xAARRGGBB. Null means the app's accent colour.
  final int? color;

  /// The small line under the list name, like "Ships on Thursday, 10 Dec".
  final String note;

  /// Ids of the people on this list.
  final List<String> members;
  final double order;

  TaskList copyWith({String? name, String? note, List<String>? members}) =>
      TaskList(id: id, name: name ?? this.name, color: color, note: note ?? this.note, members: members ?? this.members, order: order);

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'color': color, 'note': note, 'members': members, 'order': order};

  factory TaskList.fromJson(Map<String, dynamic> j) => TaskList(
    id: j['id'] as String,
    name: j['name'] as String? ?? '',
    color: (j['color'] as num?)?.toInt(),
    note: j['note'] as String? ?? '',
    members: [...?(j['members'] as List?)?.cast<String>()],
    order: (j['order'] as num?)?.toDouble() ?? 0,
  );
}

/// A smaller step inside a task.
@immutable
class TaskStep {
  const TaskStep({required this.id, required this.title, this.done = false, this.ai = false});

  final String id;
  final String title;
  final bool done;

  /// True when AI wrote this step.
  final bool ai;

  TaskStep copyWith({String? title, bool? done}) => TaskStep(id: id, title: title ?? this.title, done: done ?? this.done, ai: ai);

  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'done': done, if (ai) 'ai': true};

  factory TaskStep.fromJson(Map<String, dynamic> j) => TaskStep(id: j['id'] as String, title: j['title'] as String? ?? '', done: j['done'] == true, ai: j['ai'] == true);
}

/// Where a task came from: a chat, a doc or a meeting.
@immutable
class TaskSource {
  const TaskSource({required this.kind, required this.short, required this.label, this.ref});

  /// "chat", "doc" or "meeting".
  final String kind;

  /// For the line under a task: "from [short]", like "the launch chat".
  final String short;

  /// The full link text, like "launch chat, Daniel 10:33".
  final String label;

  /// The id of the chat, doc or meeting, for the part of the app that opens it.
  final String? ref;

  Map<String, dynamic> toJson() => {'kind': kind, 'short': short, 'label': label, 'ref': ref};

  factory TaskSource.fromJson(Map<String, dynamic> j) =>
      TaskSource(kind: j['kind'] as String? ?? 'chat', short: j['short'] as String? ?? '', label: j['label'] as String? ?? '', ref: j['ref'] as String?);
}

/// One line of a task's history.
@immutable
class TaskEvent {
  const TaskEvent({required this.by, required this.what, required this.at, this.to});

  /// A person's id, or [aiActor].
  final String by;

  /// "made", "took", "gave", "done" or "opened".
  final String what;

  /// Milliseconds since 1970.
  final int at;

  /// For "gave": who got the task.
  final String? to;

  Map<String, dynamic> toJson() => {'by': by, 'what': what, 'at': at, if (to != null) 'to': to};

  factory TaskEvent.fromJson(Map<String, dynamic> j) => TaskEvent(by: j['by'] as String? ?? '', what: j['what'] as String? ?? '', at: (j['at'] as num?)?.toInt() ?? 0, to: j['to'] as String?);
}

/// The three groups a list is shown in. A task's group follows its due date.
enum TaskSection {
  today('Today'),
  week('This week'),
  later('Later');

  const TaskSection(this.label);
  final String label;
}

const _keep = Object();

@immutable
class Task {
  const Task({
    required this.id,
    required this.listId,
    required this.title,
    this.notes = '',
    this.done = false,
    this.doneAt,
    this.due,
    this.dueMinutes,
    this.assignee,
    this.flagged = false,
    this.steps = const [],
    this.source,
    this.history = const [],
    this.createdBy = '',
    this.order = 0,
  });

  final String id;
  final String listId;
  final String title;
  final String notes;
  final bool done;

  /// When it was ticked, in milliseconds since 1970.
  final int? doneAt;
  final Day? due;

  /// The due time as minutes since midnight. Null when only the day matters.
  final int? dueMinutes;

  /// The id of the person who does it. Null when nobody was picked.
  final String? assignee;
  final bool flagged;
  final List<TaskStep> steps;
  final TaskSource? source;
  final List<TaskEvent> history;
  final String createdBy;
  final double order;

  int get stepsDone => steps.where((s) => s.done).length;

  Task copyWith({
    String? listId,
    String? title,
    String? notes,
    bool? done,
    Object? doneAt = _keep,
    Object? due = _keep,
    Object? dueMinutes = _keep,
    Object? assignee = _keep,
    bool? flagged,
    List<TaskStep>? steps,
    List<TaskEvent>? history,
    double? order,
  }) => Task(
    id: id,
    listId: listId ?? this.listId,
    title: title ?? this.title,
    notes: notes ?? this.notes,
    done: done ?? this.done,
    doneAt: identical(doneAt, _keep) ? this.doneAt : doneAt as int?,
    due: identical(due, _keep) ? this.due : due as Day?,
    dueMinutes: identical(dueMinutes, _keep) ? this.dueMinutes : dueMinutes as int?,
    assignee: identical(assignee, _keep) ? this.assignee : assignee as String?,
    flagged: flagged ?? this.flagged,
    steps: steps ?? this.steps,
    source: source,
    history: history ?? this.history,
    createdBy: createdBy,
    order: order ?? this.order,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'list': listId,
    'title': title,
    'notes': notes,
    'done': done,
    'doneAt': doneAt,
    'due': due?.iso,
    'dueMinutes': dueMinutes,
    'assignee': assignee,
    'flagged': flagged,
    'steps': [for (final s in steps) s.toJson()],
    'source': source?.toJson(),
    'history': [for (final h in history) h.toJson()],
    'by': createdBy,
    'order': order,
  };

  factory Task.fromJson(Map<String, dynamic> j) => Task(
    id: j['id'] as String,
    listId: j['list'] as String? ?? '',
    title: j['title'] as String? ?? '',
    notes: j['notes'] as String? ?? '',
    done: j['done'] == true,
    doneAt: (j['doneAt'] as num?)?.toInt(),
    due: Day.tryParse(j['due'] as String?),
    dueMinutes: (j['dueMinutes'] as num?)?.toInt(),
    assignee: j['assignee'] as String?,
    flagged: j['flagged'] == true,
    steps: [for (final s in (j['steps'] as List?) ?? const []) TaskStep.fromJson(Map<String, dynamic>.from(s as Map))],
    source: j['source'] == null ? null : TaskSource.fromJson(Map<String, dynamic>.from(j['source'] as Map)),
    history: [for (final h in (j['history'] as List?) ?? const []) TaskEvent.fromJson(Map<String, dynamic>.from(h as Map))],
    createdBy: j['by'] as String? ?? '',
    order: (j['order'] as num?)?.toDouble() ?? 0,
  );
}

/// A task that AI found in a chat, a doc or a meeting and offers to add.
/// The AI part of the app writes these; Tasks only shows them.
@immutable
class TaskIdea {
  const TaskIdea({required this.id, required this.listId, required this.title, required this.source, this.assignee, this.onDevice = false, this.order = 0});

  final String id;
  final String listId;
  final String title;
  final TaskSource source;
  final String? assignee;

  /// True when the model that found it ran on this computer.
  final bool onDevice;
  final double order;

  Map<String, dynamic> toJson() => {'id': id, 'list': listId, 'title': title, 'source': source.toJson(), 'assignee': assignee, 'onDevice': onDevice, 'order': order};

  factory TaskIdea.fromJson(Map<String, dynamic> j) => TaskIdea(
    id: j['id'] as String,
    listId: j['list'] as String? ?? '',
    title: j['title'] as String? ?? '',
    source: TaskSource.fromJson(Map<String, dynamic>.from((j['source'] as Map?) ?? const {})),
    assignee: j['assignee'] as String?,
    onDevice: j['onDevice'] == true,
    order: (j['order'] as num?)?.toDouble() ?? 0,
  );
}
