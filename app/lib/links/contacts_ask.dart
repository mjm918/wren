import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/ai/ai_chat.dart' show spokenText;
import '../features/ai/ai_service.dart';
import '../features/contacts/contacts_state.dart';
import '../features/contacts/people.dart';
import '../features/docs/docs_models.dart';
import '../features/docs/docs_state.dart';
import '../state/app_state.dart';

// "Ask AI" in Contacts: who knows about a topic, who to talk to first.

/// The docs the AI may read for a question about people: the four that
/// changed last. The panel shows exactly these under "Looking at".
final contactsAskDocsProvider = Provider<List<Doc>>(
  (ref) => (ref.watch(docsProvider).value ?? const <Doc>[]).take(4).toList(),
);

/// The last question and what the AI has written back so far.
@immutable
class PeopleAsk {
  const PeopleAsk({this.question, this.text = '', this.busy = false, this.problem});
  final String? question;
  final String text;
  final bool busy;

  /// A line to show when the AI did not answer.
  final String? problem;
}

class ContactsAskController extends Notifier<PeopleAsk> {
  StreamSubscription<String>? _answer;

  @override
  PeopleAsk build() {
    // Another model starts with an empty panel.
    ref.watch(aiServiceProvider);
    ref.onDispose(() => _answer?.cancel());
    return const PeopleAsk();
  }

  void ask(String question) {
    final q = question.trim();
    final ai = ref.read(aiServiceProvider);
    if (ai == null || q.isEmpty) return;

    final people = ref.read(contactPeopleProvider);
    final names = {for (final e in people) e.id: e.name};
    final docs = ref.read(contactsAskDocsProvider);
    final lines = [
      for (final e in people)
        ChatLine(
          who: e.name,
          text: [e.person.role, e.teamLine, e.person.city, e.notes].where((s) => s.trim().isNotEmpty).join('. '),
        ),
      for (final d in docs)
        ChatLine(
          who: 'Doc "${d.shownTitle}"',
          text: [
            if (d.people.isNotEmpty) 'Worked on by ${d.people.map((id) => names[id] ?? id).join(', ')}',
            if (d.preview.isNotEmpty) d.preview,
          ].join('. '),
        ),
    ];

    final text = StringBuffer();
    void show({required bool busy, String? problem}) {
      if (ref.mounted) state = PeopleAsk(question: q, text: text.toString(), busy: busy, problem: problem);
    }

    _answer?.cancel();
    show(busy: true);
    _answer = ai
        .ask(
          '$q\nName the people who fit, three at most, as a numbered list. On each line: the full name, a colon, then one short reason. '
          'When a reason comes from a doc, end the line with the name of that doc in square brackets. '
          'Put one short line before the list and one after it. Use only what you are given here.',
          about: 'The team',
          lines: lines,
        )
        .listen(
          (piece) {
            text.write(piece);
            show(busy: true);
          },
          onError: (Object e) => show(busy: false, problem: e is AiProblem ? e.message : 'The AI did not answer. Try again.'),
          onDone: () => show(busy: false),
          cancelOnError: true,
        );
  }
}

final contactsAskProvider = NotifierProvider<ContactsAskController, PeopleAsk>(ContactsAskController.new);

/// One person the AI named, and why.
typedef PersonFound = ({Person person, String why, String? source});

/// An answer about people, read into the parts the panel shows: the first
/// line, the people it names, and the rest.
({String? intro, List<PersonFound> found, String? closing}) readPeopleAnswer(String text, List<Person> people) {
  final before = <String>[], after = <String>[];
  final found = <PersonFound>[];
  var listSeen = false;
  for (final block in parseAnswer(text)) {
    switch (block) {
      case AnswerText(:final text):
        (listSeen ? after : before).add(text);
      case AnswerPoints(:final points):
        listSeen = true;
        for (final p in points) {
          final who = _named(p.text, people) ?? _named(p.source ?? '', people);
          if (who == null || found.any((f) => f.person.id == who.id)) {
            // Nothing the AI said is dropped: it goes under the list.
            after.add(p.text);
          } else {
            found.add((person: who, why: _why(p.text, who), source: p.source));
          }
        }
    }
  }
  return (
    intro: before.isEmpty ? null : before.join(' '),
    found: found,
    closing: after.isEmpty ? null : after.join(' '),
  );
}

/// The person whose name comes first in [text].
Person? _named(String text, List<Person> people) {
  Person? first;
  var at = text.length;
  for (final p in people) {
    for (final name in {p.name.trim(), p.firstName}) {
      if (name.isEmpty) continue;
      final found = RegExp('(?<!\\p{L})${RegExp.escape(name)}(?!\\p{L})', caseSensitive: false, unicode: true).firstMatch(text);
      if (found != null && found.start < at) {
        first = p;
        at = found.start;
      }
    }
  }
  return first;
}

/// The reason without the name in front: "Mei Tanaka: drew it" is "Drew it".
String _why(String text, Person p) {
  for (final name in [p.name.trim(), p.firstName]) {
    if (name.isEmpty) continue;
    final lead = RegExp('^${RegExp.escape(name)}\\s*[:,–—-]\\s*', caseSensitive: false).firstMatch(text);
    if (lead != null && lead.end < text.length) return text[lead.end].toUpperCase() + text.substring(lead.end + 1);
  }
  return text;
}

/// What the Ask AI panel shows. Null while AI is not set up.
ContactsAi? contactsAi(Ref ref) {
  final ai = ref.watch(aiServiceProvider);
  if (ai == null) return null;
  final asked = ref.watch(contactsAskProvider);
  final docs = ref.watch(contactsAskDocsProvider);
  final speaker = ref.watch(speakerProvider);
  final people = [for (final e in ref.watch(contactPeopleProvider)) e.person];
  // This is built again with every piece of the answer. The buttons hold on
  // to these, not to `ref`, so a click between two pieces still works.
  final controller = ref.read(contactsAskProvider.notifier);
  final settings = ref.read(settingsOpenProvider.notifier);
  final pickDoc = ref.read(selectedDocProvider.notifier);
  final section = ref.read(sectionProvider.notifier);

  final answer = readPeopleAnswer(asked.text, people);
  final done = !asked.busy && asked.text.trim().isNotEmpty;
  return ContactsAi(
    model: ai.modelName,
    looking: [for (final d in docs) AiSource(d.shownTitle)],
    question: asked.question,
    thinking: asked.busy && asked.text.isEmpty,
    intro: answer.intro,
    matches: [
      for (final f in answer.found)
        AiMatch(
          personId: f.person.id,
          why: f.why,
          source: f.source,
          onOpenSource: switch (docs.firstWhereOrNull((d) => d.shownTitle.toLowerCase() == f.source?.trim().toLowerCase())) {
            null => null,
            final doc => () {
                pickDoc.set(doc.id);
                section.set(Section.docs);
              },
          },
        ),
    ],
    closing: asked.problem ?? answer.closing,
    typing: asked.busy && asked.text.isNotEmpty,
    onAsk: controller.ask,
    // The model is picked in Settings.
    onPickModel: () => settings.set(true),
    onReadAloud: speaker == null || !done ? null : () => unawaited(speaker.say(spokenText(asked.text)).catchError((Object _) {})),
  );
}
