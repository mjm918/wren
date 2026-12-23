import 'package:collection/collection.dart';

import '../features/ai/ai_service.dart';
import '../features/calendar/kit/day.dart';
import '../features/calendar/kit/people.dart' as kit;
import '../features/calendar/models.dart';
import '../features/contacts/contact_models.dart' show thisComputer;
import '../features/contacts/people.dart';
import '../features/docs/docs_models.dart';
import '../features/docs/docs_repository.dart';
import '../features/docs/docs_state.dart';
import '../features/tasks/models.dart';
import '../features/tasks/tasks_repository.dart';
import '../features/tasks/tasks_state.dart';

// AI for the parts of the app that have no AI of their own. Everything here
// talks to the plain [AiService], so it works with any model the person set
// up. Nothing here runs by itself: each call starts from a click.

const _noAnswer = AiProblem('The AI did not answer. Try again.');

// ---------------------------------------------------------------------------
// Cleaning what the AI writes
// ---------------------------------------------------------------------------

final _cite = RegExp(r'[ \t]*\[\d{1,2}\]');
final _listMark = RegExp(r'^[ \t]*(?:\d{1,3}[.)]|[-*•])[ \t]+', multiLine: true);

/// AI text without source marks like `[1]` and without bold marks.
/// With [lists], list marks at the start of a line go too.
String tidy(String text, {bool lists = false}) {
  final out = text.replaceAll(_cite, '').replaceAll('**', '');
  return lists ? out.replaceAll(_listMark, '') : out;
}

// ---------------------------------------------------------------------------
// Tasks
// ---------------------------------------------------------------------------

/// "Break it down with AI": smaller steps for one task.
Future<TaskBreakdown> breakDown(AiService ai, Task task) async {
  final answer = await ai.ask(
    'Split this task into 3 to 5 small steps. Give only a numbered list, with one short step on each line.',
    about: task.title,
    lines: [
      ChatLine(who: 'Task', text: task.title),
      if (task.notes.trim().isNotEmpty) ChatLine(who: 'Notes', text: task.notes.trim()),
      for (final s in task.steps) ChatLine(who: 'A step it already has', text: s.title),
    ],
  ).join();
  final have = {for (final s in task.steps) s.title.trim().toLowerCase()};
  return TaskBreakdown(
    [
      for (final step in pointsOf(answer))
        if (step.isNotEmpty && have.add(step.toLowerCase())) step,
    ],
    onDevice: ai.local,
  );
}

// ---------------------------------------------------------------------------
// Docs
// ---------------------------------------------------------------------------

/// AI for docs: rewrites picked words and sums up comments.
class LinkDocAi implements DocAi {
  LinkDocAi(this.ai, {this.people = const {}});

  final AiService ai;

  /// People by id, so a comment goes to the AI with its writer's name.
  final Map<String, Person> people;

  /// "Translate to French", "translate this into Japanese".
  static final _language = RegExp(r'^translate\b.*\b(?:to|into|in)\s+([a-z]+(?: [a-z]+)?)\s*\.?$', caseSensitive: false);

  @override
  String get modelLabel => ai.local ? '${ai.modelName}, on this ${thisComputer()}' : ai.modelName;

  @override
  Future<String> rewrite(String text, String ask) async {
    // The "Translate" button names no language, so it goes to English.
    final language = ask == DocAi.translate ? 'English' : _language.firstMatch(ask.trim())?.group(1);
    final String out;
    if (language != null) {
      out = await ai.translate(text, to: language);
    } else {
      final answer = await ai.ask(
        '$ask\nGive back only the new text and nothing else.',
        about: 'Words from a doc',
        lines: [ChatLine(who: 'Text', text: text)],
      ).join();
      out = _unquote(tidy(answer).trim(), text);
    }
    if (out.trim().isEmpty) throw _noAnswer;
    return out.trim();
  }

  /// Some models put the new text in quote marks. The doc had none.
  static String _unquote(String out, String before) {
    const marks = {'"': '"', '“': '”', '\'': '\''};
    if (out.length < 2 || before.trim().startsWith(out[0])) return out;
    return marks[out[0]] == out[out.length - 1] ? out.substring(1, out.length - 1).trim() : out;
  }

  @override
  Future<String> sumUp(Doc doc, List<DocComment> comments) async {
    final answer = await ai.ask(
      'Sum up these comments in two or three short lines. Say what is still open.',
      about: doc.shownTitle,
      lines: [
        for (final c in comments)
          ChatLine(
            who: people[c.authorId]?.name ?? 'Someone',
            text: c.quote.isEmpty ? c.text : 'About "${c.quote}": ${c.text}',
          ),
      ],
    ).join();
    final out = tidy(answer, lists: true).trim();
    if (out.isEmpty) throw _noAnswer;
    return out;
  }
}

// ---------------------------------------------------------------------------
// Calendar
// ---------------------------------------------------------------------------

const _plainWords = {'meeting', 'review', 'check', 'team', 'plan', 'next', 'week', 'with', 'from', 'call'};

/// The words of a name that say what it is about.
Set<String> _topicWords(String text) => {
      for (final w in text.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)))
        if (w.length >= 4 && !_plainWords.contains(w)) w,
    };

/// "Get me ready": a few short notes before a meeting.
///
/// The AI gets the event itself, up to two docs and six open tasks whose
/// names share a word with the event's name, and nothing else.
Future<EventBrief> prepareBrief(
  AiService ai,
  CalendarEvent event, {
  required DocsRepository docs,
  required TasksRepository tasks,
  List<kit.TeamPerson> people = const [],
}) async {
  final topic = _topicWords(event.title);
  bool near(String name) => _topicWords(name).any(topic.contains);

  final nearDocs = (await docs.docs()).where((d) => near(d.title)).take(2).toList();
  final nearTasks = (await tasks.watchTasks().first).where((t) => !t.done && near(t.title)).take(6).toList();
  final who = [
    for (final id in event.people)
      if (id != tasks.me) people.person(id).name,
  ];
  final when = event.allDay
      ? 'All day on ${Day.of(event.start).iso}'
      : '${Day.of(event.start).iso}, ${timeOf(event.start, pad: true)} to ${timeOf(event.end, pad: true)}';

  final lines = [
    ChatLine(
      who: 'Meeting',
      text: [
        event.title,
        when,
        if (who.isNotEmpty) 'With ${who.join(', ')}',
        if (event.place.isNotEmpty) 'At ${event.place}',
        if (event.notes.isNotEmpty) event.notes,
      ].join('. '),
    ),
    for (final d in nearDocs)
      ChatLine(who: 'Doc "${d.shownTitle}"', text: _start(plainTextOf(await docs.loadBody(d.id)), 1500)),
    for (final t in nearTasks)
      ChatLine(who: 'Open task', text: t.assignee == null ? t.title : '${t.title} (${people.person(t.assignee!).name})'),
  ];

  final answer = await ai.ask(
    'Get me ready for this meeting. Give 2 to 4 short points as a numbered list. Use only what you are given here. '
    'When a point comes from a doc, end it with the name of that doc in square brackets.',
    about: event.title,
    lines: lines,
  ).join();

  final blocks = parseAnswer(answer);
  final listed = [
    for (final b in blocks)
      if (b is AnswerPoints) ...b.points,
  ];
  // A model that wrote plain lines and no list still gets its lines shown.
  final said = listed.isNotEmpty
      ? listed
      : [
          for (final b in blocks)
            if (b is AnswerText) AnswerPoint(b.text),
        ];

  BriefLink link(Doc d) => BriefLink(label: d.shownTitle, kind: 'doc', ref: d.id);
  Doc? named(String? source) =>
      source == null ? null : nearDocs.firstWhereOrNull((d) => d.shownTitle.toLowerCase() == source.trim().toLowerCase());

  return EventBrief(
    eventId: event.id,
    points: [
      for (final p in said.take(5))
        if (p.text.isNotEmpty) BriefPoint(p.text, link: named(p.source) == null ? null : link(named(p.source)!)),
    ],
    doc: nearDocs.isEmpty ? null : link(nearDocs.first),
    onDevice: ai.local,
  );
}

String _start(String text, int max) => text.length <= max ? text : '${text.substring(0, max)}…';
