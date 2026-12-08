// The links between the parts of the app, tried on the sample data.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/models.dart';
import 'package:wren/features/ai/ai_service.dart';
import 'package:wren/features/calendar/calendar_state.dart';
import 'package:wren/features/calendar/kit/day.dart';
import 'package:wren/features/calendar/models.dart';
import 'package:wren/features/contacts/contact_models.dart';
import 'package:wren/features/contacts/contacts_state.dart';
import 'package:wren/features/contacts/people.dart';
import 'package:wren/features/docs/docs_state.dart';
import 'package:wren/features/email/mail_models.dart';
import 'package:wren/features/email/mail_state.dart';
import 'package:wren/features/meetings/call_models.dart';
import 'package:wren/features/meetings/demo_call.dart';
import 'package:wren/features/meetings/meetings_state.dart';
import 'package:wren/features/tasks/models.dart';
import 'package:wren/features/tasks/tasks_logic.dart';
import 'package:wren/features/tasks/tasks_state.dart';
import 'package:wren/links/app_links.dart';
import 'package:wren/links/contacts_ask.dart';
import 'package:wren/links/places.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

import 'fakes.dart';

/// A Monday, so "Thursday" and "tomorrow" are known days.
final _now = DateTime(2026, 12, 7, 10, 42);

/// The app's providers with the links on top of the sample data.
ProviderContainer box({List<Override> more = const [], CallConnector? calls}) {
  final c = ProviderContainer(overrides: [
    ...appLinks(),
    clockProvider.overrideWithValue(() => _now),
    // The sample call server, without its wait.
    callConnectorProvider.overrideWithValue(calls ?? DemoCallConnector(now: () => _now, delay: Duration.zero)),
    ...more,
  ]);
  addTearDown(c.dispose);
  return c;
}

Future<void> until(bool Function() ok, String what) async {
  for (var i = 0; i < 600 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(ok(), isTrue, reason: 'waited for: $what');
}

/// Long enough for a link to do something, when the point is that it does not.
Future<void> pause() => Future<void>.delayed(const Duration(milliseconds: 80));

void go(ProviderContainer c, Section s) => c.read(sectionProvider.notifier).set(s);

Future<void> loadChats(ProviderContainer c) async {
  c.listen(chatsProvider, (_, _) {});
  await c.read(chatsProvider.future);
}

Future<CalendarEvent> event(ProviderContainer c, String id) async =>
    (await c.read(calendarRepositoryProvider).watchEvents().first).firstWhere((e) => e.id == id);

Future<List<Task>> allTasks(ProviderContainer c) => c.read(tasksRepositoryProvider).watchTasks().first;

Person person(String id) => sampleTeam.firstWhere((p) => p.id == id);
const lena = Person(id: 'lena', name: 'Lena Hoff', email: 'lena@brightside.example', access: Access.guest);

void main() {
  group('AI rule', () {
    test('with no AI and no voice, every AI and voice hook stays off', () {
      final c = box();
      expect(c.read(tasksBreakDownProvider), isNull);
      expect(c.read(docAiProvider), isNull);
      expect(c.read(docVoiceProvider), isNull);
      expect(c.read(calendarPrepareProvider), isNull);
      expect(c.read(calendarListenProvider), isNull);
      expect(c.read(contactsAiProvider), isNull);
      expect(c.read(aiTaskSinkProvider), isNull);
      expect(c.read(callAiProvider), isNull);
      expect(c.read(mailAiProvider), isNull);
      expect(c.read(mailReadAloudProvider), isNull);

      // "Set up AI" in Contacts is there for exactly this case.
      c.read(contactsSetUpAiProvider)!();
      expect(c.read(settingsOpenProvider), isTrue);
    });

    test('hooks that have no screen to open stay off, also with AI and voice', () {
      final c = box(more: [aiServiceProvider.overrideWithValue(ScriptAi()), speakerProvider.overrideWithValue(TestSpeaker())]);
      expect(c.read(tasksAskAiProvider), isNull);
      expect(c.read(tasksShareListProvider), isNull);
      expect(c.read(shareDocHookProvider), isNull);
      expect(c.read(contactsInviteProvider), isNull);
      expect(c.read(contactsVerifyDeviceProvider), isNull);
      expect(c.read(callAiProvider), isNull);
      expect(c.read(mailAskAiProvider), isNull);
    });

    test('the AI hooks follow the model: on when one is set up, new when it changes, off when it goes', () {
      final picked = value<AiService?>(null);
      final c = box(more: [aiServiceProvider.overrideWith((ref) => ref.watch(picked))]);
      expect(c.read(docAiProvider), isNull);

      c.read(picked.notifier).set(ScriptAi(modelName: 'One', local: false));
      expect(c.read(docAiProvider)!.modelLabel, 'One');
      expect(c.read(tasksBreakDownProvider), isNotNull);
      expect(c.read(calendarPrepareProvider), isNotNull);
      expect(c.read(contactsAiProvider)!.model, 'One');
      expect(c.read(aiTaskSinkProvider), isNotNull);
      expect(c.read(mailAiProvider), isNotNull);

      c.read(picked.notifier).set(ScriptAi(modelName: 'Two'));
      expect(c.read(docAiProvider)!.modelLabel, startsWith('Two, on this '));
      expect(c.read(contactsAiProvider)!.model, 'Two');

      c.read(picked.notifier).set(null);
      expect(c.read(docAiProvider), isNull);
      expect(c.read(contactsAiProvider), isNull);
      expect(c.read(aiTaskSinkProvider), isNull);
    });
  });

  group('Tasks', () {
    test('break it down: the AI gets the task and gives back new steps only', () async {
      final ai = ScriptAi(answer: 'Here are the steps [1]:\n1. Open the price sheet\n2. **Ask** Daniel for the numbers [1]\n3. Write down the result');
      final c = box(more: [aiServiceProvider.overrideWithValue(ai)]);
      final price = (await allTasks(c)).firstWhere((t) => t.id == 'price');

      final made = await c.read(tasksBreakDownProvider)!(price);
      expect(made.steps, ['Ask Daniel for the numbers', 'Write down the result'], reason: '"Open the price sheet" is a step already');
      expect(made.onDevice, isTrue);
      expect(ai.asked.single.about, 'Check the yearly price');
      expect(ai.asked.single.lines.first.text, 'Check the yearly price');
      expect(ai.asked.single.lines.map((l) => l.text), contains('Compare yearly and monthly'));
    });

    test('break it down: an answer with no list gives no steps, and a model on the internet is not "on this Mac"', () async {
      final c = box(more: [aiServiceProvider.overrideWithValue(ScriptAi(answer: 'I am not sure what to do here.', local: false))]);
      final made = await c.read(tasksBreakDownProvider)!((await allTasks(c)).firstWhere((t) => t.id == 'post'));
      expect(made.steps, isEmpty);
      expect(made.onDevice, isFalse);
    });

    test('the place a task came from opens: a chat, a doc, a meeting', () async {
      final c = box();
      final open = c.read(tasksOpenSourceProvider)!;

      go(c, Section.tasks);
      c.read(selectedChatProvider.notifier).set('mei');
      open(const TaskSource(kind: 'chat', short: 'the launch chat', label: 'launch chat, Daniel 10:33', ref: 'launch'));
      await until(() => c.read(sectionProvider) == Section.messenger, 'Messenger');
      expect(c.read(selectedChatProvider), 'launch');

      // The sample task names the doc by another id. Its name finds it.
      go(c, Section.tasks);
      open(const TaskSource(kind: 'doc', short: 'Pricing page, comments', label: 'Pricing page, comments', ref: 'pricing-page'));
      await until(() => c.read(sectionProvider) == Section.docs, 'Docs');
      expect(c.read(selectedDocProvider), 'pricing');

      go(c, Section.tasks);
      open(const TaskSource(kind: 'meeting', short: 'weekly-sync', label: 'weekly-sync, meeting notes', ref: 'weekly'));
      await until(() => c.read(sectionProvider) == Section.meetings, 'Meetings');
    });

    test('a chat or doc that is gone is not picked, only its part is shown', () async {
      final c = box();
      await loadChats(c);
      final open = c.read(tasksOpenSourceProvider)!;

      go(c, Section.tasks);
      open(const TaskSource(kind: 'chat', short: 'x', label: 'x', ref: 'gone'));
      await until(() => c.read(sectionProvider) == Section.messenger, 'Messenger');
      expect(c.read(selectedChatProvider), 'launch');

      go(c, Section.tasks);
      open(const TaskSource(kind: 'doc', short: 'x', label: 'No such doc', ref: 'gone'));
      await until(() => c.read(sectionProvider) == Section.docs, 'Docs');
      expect(c.read(selectedDocProvider), isNull);
    });
  });

  group('Docs', () {
    test('AI rewrites picked words and gives back only the new words', () async {
      final ai = ScriptAi(answer: '"A short line." [1]');
      final c = box(more: [aiServiceProvider.overrideWithValue(ai)]);
      final docAi = c.read(docAiProvider)!;
      expect(docAi.modelLabel, startsWith('Test model, on this '));

      expect(await docAi.rewrite('A very long line that goes on.', DocAi.shorter), 'A short line.');
      expect(ai.asked.single.question, startsWith('Make this shorter'));
      expect(ai.asked.single.lines.single.text, 'A very long line that goes on.');

      // Translating goes to the AI's own translate, not to a question.
      expect(await docAi.rewrite('Hello', DocAi.translate), '[English] Hello');
      expect(await docAi.rewrite('Hello', 'Translate this to Japanese'), '[Japanese] Hello');
      expect(ai.asked, hasLength(1));
    });

    test('an empty answer is a problem, so the doc keeps its words', () {
      final c = box(more: [aiServiceProvider.overrideWithValue(ScriptAi(answer: '  '))]);
      expect(c.read(docAiProvider)!.rewrite('Keep me', DocAi.fix), throwsA(isA<AiProblem>()));
    });

    test('AI sums up comments, with the name of who wrote each', () async {
      final ai = ScriptAi(answer: '- Two comments are about the yearly price. [1]\n- One line is too long.');
      final c = box(more: [aiServiceProvider.overrideWithValue(ai)]);
      c.listen(docAiProvider, (_, _) {});
      await c.read(teamPeopleProvider.future);
      final repo = c.read(docsRepositoryProvider);
      final pricing = (await repo.doc('pricing'))!;
      final comments = await repo.watchComments('pricing').first;

      final sum = await c.read(docAiProvider)!.sumUp(pricing, comments);
      expect(sum, 'Two comments are about the yearly price.\nOne line is too long.');
      final sent = ai.asked.single;
      expect(sent.about, 'Pricing page');
      expect(sent.lines.map((l) => l.who), ['Ravi Menon', 'Ravi Menon', 'Daniel Okafor']);
      expect(sent.lines.first.text, 'About "Every plan has the same features": This line is long. Can we cut it?');
    });

    testWidgets('the voice reads a doc, stops on the next press, and goes back to "play" when the time is up', (tester) async {
      final speaker = TestSpeaker();
      final c = box(more: [speakerProvider.overrideWithValue(speaker)]);
      final voice = c.read(docVoiceProvider)!;
      expect(voice.label, 'Voice by ElevenLabs');
      expect(voice.state.value.docId, isNull);

      await voice.toggle('pricing', 'one two three four five');
      expect(speaker.said, ['one two three four five']);
      expect(voice.state.value.docId, 'pricing');
      expect(voice.state.value.playing, isTrue);
      expect(voice.state.value.length, const Duration(seconds: 2));

      await tester.pump(const Duration(seconds: 1));
      expect(voice.state.value.position, const Duration(seconds: 1));

      // Pressed again while it reads: it stops.
      await voice.toggle('pricing', 'one two three four five');
      expect(voice.state.value.playing, isFalse);
      expect(voice.state.value.docId, isNull);
      expect(speaker.stops, 1);
      expect(speaker.said, hasLength(1));

      // Left alone, the bar goes back by itself.
      await voice.toggle('pricing', 'one two three four five');
      expect(voice.state.value.playing, isTrue);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(voice.state.value.playing, isFalse);

      // A few picked words are read without the bar.
      await voice.speak('picked words');
      expect(speaker.said.last, 'picked words');
      expect(voice.state.value.docId, isNull);
    });
  });

  group('Calendar', () {
    test('Join goes into the meeting with the event\'s name and shows it in Meetings', () async {
      final c = box();
      go(c, Section.calendar);
      c.read(calendarJoinCallProvider)!(await event(c, 'pricing'));
      await until(() => c.read(activeCallProvider) != null, 'the call');
      expect(c.read(sectionProvider), Section.meetings);
      expect(c.read(activeCallProvider)!.meeting!.id, 'pricing-review', reason: 'the meeting that is on, not a new one');
      expect(c.read(callEndedNoteProvider), isNull);
    });

    test('an event with no meeting yet gets one, and the next person lands in the same one', () async {
      final c = box();
      final repo = c.read(meetingsRepositoryProvider);
      final first = await meetingNamed(repo, 'Go live');
      final second = await meetingNamed(repo, 'Go live');
      expect(first.title, 'Go live');
      expect(second.id, first.id);
      expect((await repo.watchMeetings().first).where((m) => m.title == 'Go live'), hasLength(1));
    });

    test('a call that cannot be joined says why on the Meetings home', () async {
      final c = box(calls: NoCalls());
      go(c, Section.calendar);
      c.read(calendarJoinCallProvider)!(await event(c, 'pricing'));
      await until(() => c.read(callEndedNoteProvider) != null, 'the problem');
      expect(c.read(callEndedNoteProvider), 'This team has no calls set up.');
      expect(c.read(sectionProvider), Section.meetings);
      expect(c.read(activeCallProvider), isNull);
    });

    test('Message opens the chat with the one other person', () async {
      final chats = TestChats();
      addTearDown(chats.dispose);
      final c = box(more: [chatRepositoryProvider.overrideWithValue(chats)]);
      await loadChats(c);
      go(c, Section.calendar);
      c.read(calendarMessageProvider)!(await event(c, 'icons'));
      await until(() => c.read(sectionProvider) == Section.messenger, 'Messenger');
      expect(chats.started, ['ravi']);
      expect(c.read(selectedChatProvider), 'ravi');
    });

    test('Message for many people opens the channel that is already there, or makes one', () async {
      final chats = TestChats();
      addTearDown(chats.dispose);
      final c = box(more: [chatRepositoryProvider.overrideWithValue(chats)]);
      await loadChats(c);
      final message = c.read(calendarMessageProvider)!;

      // "Weekly sync" with all six: the weekly-sync channel has those six.
      go(c, Section.calendar);
      message(await event(c, 'sync'));
      await until(() => c.read(sectionProvider) == Section.messenger, 'Messenger');
      expect(c.read(selectedChatProvider), 'weekly');
      expect(chats.made, isEmpty);

      // "Pricing review" with four: no such channel, so one is made.
      go(c, Section.calendar);
      message(await event(c, 'pricing'));
      await until(() => c.read(sectionProvider) == Section.messenger, 'Messenger');
      expect(chats.made.single.$1, 'Pricing review');
      expect(chats.made.single.$2.toSet(), {'mei', 'daniel', 'ravi'});
      expect(c.read(selectedChatProvider), 'new-1');

      // An event with only me has nobody to write to.
      go(c, Section.calendar);
      message(await event(c, 'post'));
      await pause();
      expect(c.read(sectionProvider), Section.calendar);
    });

    test('Get me ready: the AI gets the event and what goes with it, and its points link to the doc', () async {
      final ai = ScriptAi(answer: 'Here is what matters.\n1. The yearly price for Team is still open. [Pricing page]\n2. Bring the numbers from the sheet. [1]');
      final c = box(more: [aiServiceProvider.overrideWithValue(ai)]);
      final prepare = c.read(calendarPrepareProvider)!;

      final brief = await prepare(await event(c, 'pricing'));
      expect(brief.eventId, 'pricing');
      expect(brief.onDevice, isTrue);
      expect(brief.points.map((p) => p.text), ['The yearly price for Team is still open.', 'Bring the numbers from the sheet.']);
      expect(brief.points.first.link!.kind, 'doc');
      expect(brief.points.first.link!.ref, 'pricing');
      expect(brief.points.last.link, isNull);
      expect(brief.doc!.label, 'Pricing page');
      expect(brief.doc!.ref, 'pricing');

      final sent = ai.asked.single;
      expect(sent.about, 'Pricing review');
      expect(sent.lines.first.who, 'Meeting');
      expect(sent.lines.first.text, contains('With Mei Tanaka, Daniel Okafor, Ravi Menon'));
      expect(sent.lines.firstWhere((l) => l.who == 'Doc "Pricing page"').text, contains('We keep three plans'));
      expect(sent.lines.map((l) => l.who), isNot(contains('Doc "Brand words"')), reason: 'only what shares a word with the event');

      // Another event, "Launch post": the doc and the open tasks that share
      // a word with its name. Done tasks and other docs are left out.
      await prepare(await event(c, 'post'));
      expect(ai.asked.last.lines.map((l) => l.who), ['Meeting', 'Doc "Launch plan"', 'Open task', 'Open task']);
      expect(
        ai.asked.last.lines.where((l) => l.who == 'Open task').map((l) => l.text),
        unorderedEquals(['Write the launch post (Sofia Marin)', 'Write the job post (Tomas Berg)']),
      );
    });

    test('Get me ready: plain lines still show, and an empty answer gives no points', () async {
      final plain = box(more: [aiServiceProvider.overrideWithValue(ScriptAi(answer: 'Mei wants the numbers checked.\n\nThe yearly price is open.', local: false))]);
      final brief = await plain.read(calendarPrepareProvider)!(await event(plain, 'pricing'));
      expect(brief.points.map((p) => p.text), ['Mei wants the numbers checked.', 'The yearly price is open.']);
      expect(brief.onDevice, isFalse);

      final empty = box(more: [aiServiceProvider.overrideWithValue(ScriptAi(answer: ''))]);
      expect((await empty.read(calendarPrepareProvider)!(await event(empty, 'pricing'))).points, isEmpty, reason: 'the screen then says the AI could not do it');
    });

    test('Listen reads the notes out loud', () async {
      final speaker = TestSpeaker();
      final c = box(more: [speakerProvider.overrideWithValue(speaker)]);
      final brief = (await c.read(calendarRepositoryProvider).watchBriefs().first)['pricing']!;
      c.read(calendarListenProvider)!(await event(c, 'pricing'), brief);
      await until(() => speaker.said.isNotEmpty, 'the voice');
      expect(
        speaker.said.single,
        'The draft is ready. Mei asked for a numbers check. Numbers match. The yearly price needs a second look. Ravi left two comments on the doc.',
      );
    });

    test('the links in the notes open the doc and the chat', () async {
      final c = box();
      final open = c.read(calendarOpenLinkProvider)!;

      go(c, Section.calendar);
      open(const BriefLink(label: 'Pricing page', kind: 'doc', ref: 'pricing-page'));
      await until(() => c.read(sectionProvider) == Section.docs, 'Docs');
      expect(c.read(selectedDocProvider), 'pricing');

      go(c, Section.calendar);
      c.read(selectedChatProvider.notifier).set('mei');
      open(const BriefLink(label: 'Daniel, 10:33', kind: 'chat', ref: 'launch'));
      await until(() => c.read(sectionProvider) == Section.messenger, 'Messenger');
      expect(c.read(selectedChatProvider), 'launch');
    });
  });

  group('Contacts', () {
    test('Message opens the chat with that person in Messenger', () async {
      final chats = TestChats();
      addTearDown(chats.dispose);
      final c = box(more: [chatRepositoryProvider.overrideWithValue(chats)]);
      go(c, Section.contacts);
      c.read(contactsMessageProvider)!(person('daniel'));
      await until(() => c.read(sectionProvider) == Section.messenger, 'Messenger');
      expect(chats.started, ['daniel']);
      expect(c.read(selectedChatProvider), 'daniel');

      // A guest is not on the chat server: no chat, no call.
      go(c, Section.contacts);
      c.read(contactsMessageProvider)!(lena);
      c.read(contactsCallProvider)!(lena);
      c.read(contactsVideoProvider)!(lena);
      await pause();
      expect(c.read(sectionProvider), Section.contacts);
      expect(chats.started, ['daniel']);
      expect(c.read(activeCallProvider), isNull);
    });

    test('a chat that cannot be started leaves the screen as it is', () async {
      final chats = TestChats(fail: true);
      addTearDown(chats.dispose);
      final c = box(more: [chatRepositoryProvider.overrideWithValue(chats)]);
      go(c, Section.contacts);
      c.read(contactsMessageProvider)!(person('daniel'));
      await pause();
      expect(c.read(sectionProvider), Section.contacts, reason: 'never Messenger with the wrong chat open');
      expect(c.read(selectedChatProvider), 'launch');
    });

    test('Video and Call start a call in the chat with that person', () async {
      final c = box();
      go(c, Section.contacts);
      c.read(contactsVideoProvider)!(person('mei'));
      await until(() => c.read(activeCallProvider) != null, 'the video call');
      var call = c.read(activeCallProvider)!;
      expect(call.target.roomId, 'mei');
      expect(call.target.title, 'Mei Tanaka');
      expect(call.session.state.value.me!.cameraOn, isTrue);
      expect(call.session.state.value.me!.micOn, isTrue);
      expect(c.read(sectionProvider), Section.meetings);

      go(c, Section.contacts);
      c.read(contactsCallProvider)!(person('daniel'));
      await until(() => c.read(activeCallProvider)?.target.roomId == 'daniel', 'the voice call');
      call = c.read(activeCallProvider)!;
      expect(call.session.state.value.me!.cameraOn, isFalse);
      expect(c.read(sectionProvider), Section.meetings);
    });

    test('Mail opens Email with a new mail to that person', () {
      final c = box();
      go(c, Section.contacts);
      c.read(contactsMailProvider)!(person('mei'));
      expect(c.read(mailComposeProvider)!.to, 'mei@northstudio.example');
      expect(c.read(sectionProvider), Section.email);
    });

    test('Message on a group opens its channel, and people picked by AI get a channel with their names', () async {
      final chats = TestChats();
      addTearDown(chats.dispose);
      final c = box(more: [chatRepositoryProvider.overrideWithValue(chats)]);
      await loadChats(c);
      final many = c.read(contactsMessageManyProvider)!;

      go(c, Section.contacts);
      c.read(selectedChatProvider.notifier).set('mei');
      many(sampleTeam, const ContactGroup(id: 'g-launch', name: 'Launch'));
      await until(() => c.read(sectionProvider) == Section.messenger, 'Messenger');
      expect(c.read(selectedChatProvider), 'launch');
      expect(chats.made, isEmpty);

      // The guest in the answer is left out: guests are not on the chat server.
      go(c, Section.contacts);
      many([person('mei'), person('ravi'), lena], null);
      await until(() => c.read(sectionProvider) == Section.messenger, 'Messenger');
      expect(chats.made.single.$1, 'Mei and Ravi');
      expect(chats.made.single.$2, ['mei', 'ravi']);
      expect(c.read(selectedChatProvider), 'new-1');
    });

    test('Ask AI: the question goes out with the people and docs, the answer comes back as people', () async {
      final ai = ScriptAi(
        answer: 'Two people know the pricing page.\n'
            '1. Mei Tanaka: she drew the pricing page. [Pricing page]\n'
            '2. Ravi: left comments on it.\n'
            'Start with Mei.',
      );
      final speaker = TestSpeaker();
      final c = box(more: [aiServiceProvider.overrideWithValue(ai), speakerProvider.overrideWithValue(speaker)]);
      c.listen(contactsAiProvider, (_, _) {});
      await c.read(teamPeopleProvider.future);
      await c.read(contactRecordsProvider.future);
      await c.read(docsProvider.future);

      final before = c.read(contactsAiProvider)!;
      expect(before.model, 'Test model');
      expect(before.looking.map((s) => s.label), ['Pricing page', 'Launch plan', 'Weekly sync notes', 'Brand words']);
      expect(before.question, isNull);
      expect(before.matches, isEmpty);
      expect(before.onReadAloud, isNull);
      expect(ai.asked, isEmpty, reason: 'nothing goes to the AI before the person asks');

      before.onAsk!('Who knows about the pricing page?');
      expect(c.read(contactsAiProvider)!.thinking, isTrue);
      expect(c.read(contactsAiProvider)!.question, 'Who knows about the pricing page?');
      await until(() => !c.read(contactsAskProvider).busy, 'the answer');

      final sent = ai.asked.single;
      expect(sent.question, startsWith('Who knows about the pricing page?'));
      expect(sent.lines.firstWhere((l) => l.who == 'Mei Tanaka').text, 'Designer. Design. Tokyo');
      expect(sent.lines.firstWhere((l) => l.who == 'Lena Hoff').text, contains('Brightside, outside the team'));
      expect(sent.lines.firstWhere((l) => l.who == 'Doc "Pricing page"').text, startsWith('Worked on by Mei Tanaka, Ravi Menon, Aina Rahman. We keep three plans'));
      expect(sent.lines.where((l) => l.who.startsWith('Doc ')), hasLength(4), reason: 'the same four docs the panel names');

      final after = c.read(contactsAiProvider)!;
      expect(after.thinking, isFalse);
      expect(after.typing, isFalse);
      expect(after.intro, 'Two people know the pricing page.');
      expect(after.matches.map((m) => m.personId), ['mei', 'ravi']);
      expect(after.matches.first.why, 'She drew the pricing page.');
      expect(after.matches.first.source, 'Pricing page');
      expect(after.matches.last.why, 'Left comments on it.');
      expect(after.matches.last.onOpenSource, isNull);
      expect(after.closing, 'Start with Mei.');

      // The doc under a name opens in Docs.
      go(c, Section.contacts);
      after.matches.first.onOpenSource!();
      expect(c.read(selectedDocProvider), 'pricing');
      expect(c.read(sectionProvider), Section.docs);

      after.onReadAloud!();
      await until(() => speaker.said.isNotEmpty, 'the voice');
      expect(speaker.said.single, startsWith('Two people know the pricing page. Mei Tanaka: she drew the pricing page.'));

      after.onPickModel!();
      expect(c.read(settingsOpenProvider), isTrue, reason: 'the model is picked in Settings');
    });

    test('Ask AI: when the AI does not answer, the panel says so and names no one', () async {
      final c = box(more: [aiServiceProvider.overrideWithValue(ScriptAi(fail: true))]);
      c.listen(contactsAiProvider, (_, _) {});
      await c.read(teamPeopleProvider.future);
      c.read(contactsAiProvider)!.onAsk!('Who knows about prices?');
      await until(() => !c.read(contactsAskProvider).busy, 'the answer');
      final ai = c.read(contactsAiProvider)!;
      expect(ai.closing, 'The model is off.');
      expect(ai.matches, isEmpty);
      expect(ai.intro, isNull);
      expect(ai.typing, isFalse);
      expect(ai.onReadAloud, isNull);
    });
  });

  group('AI', () {
    test('Make tasks: each point becomes a task in the open list, with the chat it came from', () async {
      final c = box(more: [aiServiceProvider.overrideWithValue(ScriptAi())]);
      await loadChats(c);
      final before = (await allTasks(c)).length;

      await c.read(aiTaskSinkProvider)!(DemoAiService.tasks);
      var made = (await allTasks(c)).where((t) => t.createdBy == 'aina' && t.source?.label == 'launch chat').toList();
      expect((await allTasks(c)).length, before + 2);
      expect(made.map((t) => t.title), DemoAiService.tasks);
      expect(made.every((t) => t.listId == 'launch'), isTrue, reason: 'no list picked means the first list');
      expect(made.first.source!.kind, 'chat');
      expect(made.first.source!.ref, 'launch');
      expect(made.first.source!.short, 'the launch chat');

      // With another list open in Tasks and another chat open in Messenger.
      c.read(tasksViewProvider.notifier).set(const TasksView.list('website'));
      c.read(selectedChatProvider.notifier).set('mei');
      await c.read(aiTaskSinkProvider)!(['Send Mei the new numbers']);
      made = (await allTasks(c)).where((t) => t.title == 'Send Mei the new numbers').toList();
      expect(made.single.listId, 'website');
      expect(made.single.source!.label, 'chat with Mei Tanaka');
      expect(made.single.source!.ref, 'mei');
    });
  });

  group('Meetings', () {
    test('Add to Tasks: an action item becomes a task with its person, its day and the meeting', () async {
      final c = box();
      final meeting = (await c.read(meetingsRepositoryProvider).findByCode('pricing-review'))!;
      await c.read(activeCallProvider.notifier).join(meeting.target, meeting: meeting);
      final add = c.read(callAddTaskProvider)!;

      await add(const CallActionItem(title: 'Check the yearly price again', who: 'Mei', when: 'tomorrow'));
      await add(const CallActionItem(title: 'Ship the pricing page', who: 'You', when: 'Thursday'));
      await add(const CallActionItem(title: 'Think about the next test'));
      final tasks = await allTasks(c);
      Task named(String title) => tasks.firstWhere((t) => t.title == title);

      final first = named('Check the yearly price again');
      expect(first.assignee, 'mei');
      expect(first.due, const Day(2026, 12, 8));
      expect(first.listId, 'launch');
      expect(first.source!.kind, 'meeting');
      expect(first.source!.label, 'Pricing review, meeting notes');
      expect(first.source!.ref, 'pricing-review');

      expect(named('Ship the pricing page').assignee, 'aina');
      expect(named('Ship the pricing page').due, const Day(2026, 12, 10));
      expect(named('Think about the next test').assignee, isNull);
      expect(named('Think about the next test').due, isNull);
    });

    test('Share notes: names the chat that is open in Messenger and posts the notes there', () async {
      final c = box();
      await loadChats(c);
      c.listen(callShareNotesProvider, (_, _) {});
      expect(c.read(callShareNotesProvider), isNull, reason: 'no call, nothing to share');

      final meeting = (await c.read(meetingsRepositoryProvider).findByCode('pricing-review'))!;
      await c.read(activeCallProvider.notifier).join(meeting.target, meeting: meeting);
      final share = c.read(callShareNotesProvider)!;
      expect(share.chatName, 'launch');

      await share.send('11:02 Mei shared the pricing page draft.\nTask: Check the yearly price | Mei | today');
      final timeline = await c.read(chatRepositoryProvider).watchTimeline('launch').first;
      final mine = timeline.whereType<MessageEntry>().map((e) => e.message).where((m) => m.mine).last;
      expect(mine.text, 'Notes from Pricing review\n11:02 Mei shared the pricing page draft.\nTo do:\n- Check the yearly price (Mei, today)');
    });

    test('Share notes: a call started in a chat shares in that chat', () async {
      final c = box();
      await loadChats(c);
      c.listen(callShareNotesProvider, (_, _) {});
      c.read(contactsCallProvider)!(person('mei'));
      await until(() => c.read(activeCallProvider) != null, 'the call');
      expect(c.read(callShareNotesProvider)!.chatName, 'Mei Tanaka');
    });
  });

  group('Email', () {
    Future<List<MailMessage>> priceListMails(ProviderContainer c) async {
      final repo = c.read(mailRepositoryProvider);
      final account = (await repo.watchAccounts().first).first;
      return repo.loadThread(account.id, 'inbox', 't1');
    }

    test('a model on this computer sums up a mail, with no marks in the text', () async {
      final ai = ScriptAi(summary: '- Lena sent the **new** price list.\n- She needs the yearly price by Wednesday. [1]');
      final c = box(more: [aiServiceProvider.overrideWithValue(ai)]);
      final mails = await priceListMails(c);

      final pieces = await c.read(mailAiProvider)!.summarize(mails).toList();
      expect(pieces.join(), 'Lena sent the new price list.\nShe needs the yearly price by Wednesday.');
      expect(pieces.length, greaterThan(3), reason: 'it comes in bit by bit');
      final line = ai.summed.single.single;
      expect(line.who, 'Lena Fischer');
      expect(line.when, '2026-12-07 10:12');
      expect(line.text, startsWith('Subject: Price list for the launch\nHi Aina, here is the new price list'));
    });

    test('a model on the internet sums up too, once the screen was told to ask it', () async {
      // The Email screen shows a "Sum up" button first for such a model
      // (see test/features/email_test.dart); this is what the button calls.
      final ai = ScriptAi(local: false);
      final c = box(more: [aiServiceProvider.overrideWithValue(ai)]);
      final mails = await priceListMails(c);

      expect(await c.read(mailAiProvider)!.summarize(mails).toList(), isNotEmpty);
      expect(ai.summed, hasLength(1));
    });

    test('a draft answer is written when the person picks a tone, on any model', () async {
      final ai = ScriptAi(answer: 'Hi Lena,\n\nThe yearly price is fine [1]. Please print.\n\nAina', local: false);
      final c = box(more: [aiServiceProvider.overrideWithValue(ai)]);
      final mails = await priceListMails(c);

      final draft = await c.read(mailAiProvider)!.draftReply(mails, 'Friendly').join();
      expect(draft, 'Hi Lena,\n\nThe yearly price is fine. Please print.\n\nAina');
      expect(ai.asked.single.question, contains('Tone: Friendly'));
      expect(ai.asked.single.about, 'Price list for the launch');
      expect(ai.asked.single.lines.single.text, contains('Can you confirm it by Wednesday?'));
    });

    test('Make a task puts the mail into Tasks with the summary as its notes', () async {
      final c = box();
      c.read(mailMakeTaskProvider)!('Price list for the launch', 'Lena sent the new price list.\nShe needs the yearly price by Wednesday.');
      Task? made;
      for (var i = 0; i < 200 && made?.notes.isEmpty != false; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        made = (await allTasks(c)).where((t) => t.title == 'Price list for the launch').firstOrNull;
      }
      expect(made!.notes, 'Lena sent the new price list.\nShe needs the yearly price by Wednesday.');
      expect(made.listId, 'launch');
      expect(made.source, isNull);
    });

    test('Listen reads the summary out loud', () async {
      final speaker = TestSpeaker();
      final c = box(more: [speakerProvider.overrideWithValue(speaker)]);
      c.read(mailReadAloudProvider)!('Lena sent the new price list.');
      await until(() => speaker.said.isNotEmpty, 'the voice');
      expect(speaker.said.single, 'Lena sent the new price list.');
    });
  });
}
