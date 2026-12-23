import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart' hide matches;
import 'package:wren/data/record_store.dart';
import 'package:wren/features/calendar/kit/bits.dart';
import 'package:wren/features/calendar/kit/day.dart';
import 'package:wren/features/calendar/kit/people.dart';
import 'package:wren/features/tasks/models.dart';
import 'package:wren/features/tasks/tasks_logic.dart';
import 'package:wren/features/tasks/tasks_logic.dart' as logic;
import 'package:wren/features/tasks/tasks_repository.dart';
import 'package:wren/features/tasks/tasks_screen.dart';
import 'package:wren/features/tasks/tasks_state.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/controls.dart';
import 'package:wren/widgets/surfaces.dart';

/// The date and time on the design board: Monday 7 December 2026, 10:42.
final boardNow = DateTime(2026, 12, 7, 10, 42);
final today = Day.of(boardNow);

const big = Size(1440, 900);
const small = Size(1080, 680);

({MemoryRecordStore store, TasksRepository repo}) seeded() {
  final store = MemoryRecordStore(me: 'aina', clock: () => boardNow.millisecondsSinceEpoch);
  seedTasksDemo(store, boardNow);
  addTearDown(store.dispose);
  return (store: store, repo: TasksRepository(store, now: () => boardNow));
}

Future<void> open(WidgetTester tester, {Size size = big, List<Override> overrides = const []}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        clockProvider.overrideWithValue(() => boardNow),
        sectionProvider.overrideWith(() => Val(Section.tasks)),
        ...overrides,
      ],
      child: const WrenApp(
        home: Scaffold(
          body: WindowGround(child: Row(children: [Sidebar(), Expanded(child: TasksScreen())])),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 2));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

ProviderContainer scope(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(TasksScreen)));

Future<List<Task>> tasksOf(WidgetTester tester) async {
  final records = await scope(tester).read(tasksStoreProvider).list(TaskKinds.task);
  return [for (final r in records) Task.fromJson(r.data)];
}

Future<Task> taskOf(WidgetTester tester, String id) async => (await tasksOf(tester)).firstWhere((t) => t.id == id);

Finder row(String id) => find.byKey(ValueKey('task-$id'));
Finder tick(String id) => find.descendant(of: row(id), matching: find.byType(CheckCircle));
Finder within(Finder of, String text) => find.descendant(of: of, matching: find.text(text));
Finder smart(SmartKind k) => find.byKey(ValueKey('smart-${k.name}'));
Finder listRow(String id) => find.byKey(ValueKey('list-$id'));

void main() {
  group('Dates and groups', () {
    test('a task sits in the group its due date gives it', () {
      Task t(Day? due) => Task(id: 'x', listId: 'l', title: 'T', due: due);
      expect(sectionOf(t(null), today), TaskSection.later);
      expect(sectionOf(t(today), today), TaskSection.today);
      expect(sectionOf(t(today.addDays(-3)), today), TaskSection.today, reason: 'late tasks stay in Today');
      expect(sectionOf(t(today.addDays(2)), today), TaskSection.week);
      expect(sectionOf(t(const Day(2026, 12, 13)), today), TaskSection.week, reason: 'Sunday is still this week');
      expect(sectionOf(t(const Day(2026, 12, 14)), today), TaskSection.later);
    });

    test('moving to a group picks a sensible due date', () {
      expect(dueForSection(TaskSection.today, today), today);
      expect(dueForSection(TaskSection.week, today), const Day(2026, 12, 11), reason: 'Friday');
      expect(dueForSection(TaskSection.week, const Day(2026, 12, 11)), const Day(2026, 12, 13), reason: 'on Friday: Sunday');
      expect(dueForSection(TaskSection.week, const Day(2026, 12, 13)), const Day(2026, 12, 13), reason: 'on Sunday: today');
      expect(dueForSection(TaskSection.later, today), const Day(2026, 12, 14));
      for (final s in TaskSection.values) {
        if (s == TaskSection.week) continue;
        expect(sectionOf(Task(id: 'x', listId: 'l', title: 'T', due: dueForSection(s, today)), today), s);
      }
    });

    test('due dates read in plain words', () {
      expect(dueWords(today, 17 * 60, today), 'Today, 17:00');
      expect(dueWords(today, 9 * 60 + 5, today), 'Today, 09:05');
      expect(dueWords(today.addDays(1), null, today), 'Tomorrow');
      expect(dueWords(today.addDays(-1), null, today), 'Yesterday');
      expect(dueWords(today.addDays(2), null, today), 'Wednesday');
      expect(dueWords(const Day(2026, 12, 14), null, today), 'Next week');
      expect(dueWords(const Day(2026, 12, 24), null, today), '24 Dec');
      expect(dueWords(const Day(2027, 1, 4), null, today), '4 Jan 2027');
      expect(dueWords(const Day(2026, 12, 1), null, today), '1 Dec');
      expect(dueExact(null, null, today), 'No date');
      expect(dueExact(today, 17 * 60, today), 'Today, 17:00');
      expect(dueExact(const Day(2026, 12, 9), null, today), 'Wed 9 Dec');
    });

    test('a task saves and loads without losing anything', () {
      const t = Task(
        id: 'a',
        listId: 'l',
        title: 'Title',
        notes: 'Notes',
        done: true,
        doneAt: 123,
        due: Day(2028, 2, 29),
        dueMinutes: 615,
        assignee: 'mei',
        flagged: true,
        steps: [TaskStep(id: 's', title: 'Step', done: true, ai: true)],
        source: TaskSource(kind: 'doc', short: 'the doc', label: 'Doc, page 2', ref: 'd1'),
        history: [TaskEvent(by: 'aina', what: 'gave', at: 5, to: 'mei')],
        createdBy: 'aina',
        order: 7,
      );
      final back = Task.fromJson(t.toJson());
      expect(back.toJson(), t.toJson());
      expect(back.due, const Day(2028, 2, 29));
      expect(back.steps.single.ai, isTrue);
      expect(back.history.single.to, 'mei');
      expect(back.copyWith(due: null, assignee: null).due, isNull);
      expect(back.copyWith(title: 'New').assignee, 'mei', reason: 'fields not named stay as they were');

      const l = TaskList(id: 'l', name: 'Launch', color: 0xFF112233, note: 'n', members: ['a', 'b'], order: 2);
      expect(TaskList.fromJson(l.toJson()).toJson(), l.toJson());
      const i = TaskIdea(id: 'i', listId: 'l', title: 'Idea', source: TaskSource(kind: 'chat', short: 's', label: 'L'), assignee: 'mei', onDevice: true);
      expect(TaskIdea.fromJson(i.toJson()).toJson(), i.toJson());
    });
  });

  group('Repository', () {
    test('the sample data has the numbers from the design board', () async {
      final s = seeded();
      final tasks = await s.repo.watchTasks().first;
      final lists = await s.repo.watchLists().first;
      expect(lists.map((l) => l.name), ['Launch', 'Website', 'Hiring', 'Personal']);
      expect(smartCounts(tasks, today, 'aina'), {SmartKind.today: 4, SmartKind.planned: 9, SmartKind.mine: 3, SmartKind.done: 21});
      expect([for (final l in lists) openCount(tasks, l.id)], [3, 5, 2, 4]);

      final page = buildListPage(tasks, 'launch', boardNow);
      expect((page.done, page.total, page.percent), (9, 12, 75));
      expect(page.groups.map((g) => g.title), ['Today', 'This week', 'Later']);
      expect(page.groups[0].tasks.map((t) => t.id), ['price', 'nums']);
      expect(page.groups[1].tasks.map((t) => t.id), ['post', 'draft', 'icons']);
      expect(page.groups[2].tasks.map((t) => t.id), ['test']);
      expect(page.older, hasLength(6));

      Task t(String id) => tasks.firstWhere((x) => x.id == id);
      expect(subLine(t('price'), boardNow, 'aina'), 'Today, 17:00 · from the launch chat');
      expect(subLine(t('nums'), boardNow, 'aina'), 'Done today, 10:33');
      expect(subLine(t('post'), boardNow, 'aina'), 'Wednesday · from weekly-sync');
      expect(subLine(t('icons'), boardNow, 'aina'), 'Done today, 09:58');
      expect(subLine(t('test'), boardNow, 'aina'), 'Next week');
      expect(subLine(t('l1'), boardNow, 'aina'), 'Done yesterday');
      expect(subLine(t('l3'), boardNow, 'aina'), 'Done 4 Dec');
      expect((await s.repo.watchIdeas().first).map((i) => i.id), ['fix', 'demo']);
    });

    test('adding, ticking, and undoing a task', () async {
      final s = seeded();
      final seen = <int>[];
      final sub = s.repo.watchTasks().listen((ts) => seen.add(ts.where((t) => t.listId == 'launch' && !t.done).length));
      await Future<void>.delayed(Duration.zero);
      final added = (await s.repo.addTask(listId: 'launch', title: '  Book the room  ', due: today, assignee: 'aina'))!;
      expect(added.title, 'Book the room');
      expect(await s.repo.addTask(listId: 'launch', title: '   '), isNull, reason: 'an empty title makes no task');

      await s.repo.setDone(added, true);
      var now = (await s.repo.watchTasks().first).firstWhere((t) => t.id == added.id);
      expect(now.done, isTrue);
      expect(now.doneAt, boardNow.millisecondsSinceEpoch);
      expect(now.history.map((h) => h.what), ['made', 'done']);
      expect(subLine(now, boardNow, 'aina'), 'Done today, 10:42');

      await s.repo.setDone(now, false);
      now = (await s.repo.watchTasks().first).firstWhere((t) => t.id == added.id);
      expect(now.done, isFalse);
      expect(now.doneAt, isNull);
      expect(now.history.last.what, 'opened');
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(seen, [3, 4, 3, 4], reason: 'the open count follows every change');
    });

    test('renaming, notes, person, due date, flag', () async {
      final s = seeded();
      Future<Task> get(String id) async => (await s.repo.watchTasks().first).firstWhere((t) => t.id == id);
      await s.repo.rename(await get('post'), ' Write the post ');
      await s.repo.rename(await get('post'), '  ');
      expect((await get('post')).title, 'Write the post', reason: 'an empty name is ignored');
      await s.repo.setNotes(await get('post'), 'Keep it short.');
      await s.repo.setAssignee(await get('post'), 'aina');
      await s.repo.setAssignee(await get('post'), 'mei');
      await s.repo.setAssignee(await get('post'), null);
      await s.repo.setDue(await get('post'), const Day(2026, 12, 24), minutes: 600);
      await s.repo.setFlagged(await get('post'), true);
      final t = await get('post');
      expect(t.notes, 'Keep it short.');
      expect(t.assignee, isNull);
      expect(t.history.map((h) => '${h.what}:${h.to}'), ['took:null', 'gave:mei']);
      expect(historyLine(t.history[0], 'aina', demoPeople), 'You took this task');
      expect(historyLine(t.history[1], 'aina', demoPeople), 'You gave this to Mei');
      expect((t.due, t.dueMinutes, t.flagged), (const Day(2026, 12, 24), 600, true));
      await s.repo.setDue(t, null, minutes: 600);
      expect((await get('post')).dueMinutes, isNull, reason: 'no day, no time');
    });

    test('moving between groups and lists, and deleting', () async {
      final s = seeded();
      Future<List<Task>> all() => s.repo.watchTasks().first;
      Future<Task> get(String id) async => (await all()).firstWhere((t) => t.id == id);

      await s.repo.moveToSection(await get('price'), TaskSection.later);
      expect(sectionOf(await get('price'), today), TaskSection.later);
      expect((await get('price')).dueMinutes, 17 * 60, reason: 'the time is kept');
      await s.repo.moveToSection(await get('test'), TaskSection.today);
      expect((await get('test')).due, today);
      expect(smartCounts(await all(), today, 'aina')[SmartKind.today], 4, reason: 'one left Today, one came in');

      await s.repo.moveToList(await get('post'), 'website');
      expect([openCount(await all(), 'launch'), openCount(await all(), 'website')], [2, 6]);

      await s.repo.deleteTask('post');
      expect((await all()).any((t) => t.id == 'post'), isFalse);

      await s.repo.deleteList('launch');
      expect((await all()).any((t) => t.listId == 'launch'), isFalse);
      expect(await s.repo.watchIdeas().first, isEmpty, reason: 'ideas for the list go too');
      expect((await s.repo.watchLists().first).map((l) => l.id), ['website', 'hiring', 'personal']);
    });

    test('lists can be added and renamed', () async {
      final s = seeded();
      final l = await s.repo.addList(' Travel ');
      expect(l.name, 'Travel');
      expect(l.members, ['aina']);
      await s.repo.renameList(l, 'Trips');
      expect((await s.repo.watchLists().first).last.name, 'Trips');
    });

    test('steps: add, tick, rename, remove', () async {
      final s = seeded();
      Future<Task> get() async => (await s.repo.watchTasks().first).firstWhere((t) => t.id == 'price');
      await s.repo.addSteps(await get(), ['Check it against last year', ' ', 'Fix the number'], ai: true);
      var t = await get();
      expect(t.steps.map((x) => x.title), ['Open the price sheet', 'Compare yearly and monthly', 'Tell Mei the result', 'Check it against last year', 'Fix the number']);
      expect(t.steps.map((x) => x.ai), [false, false, false, true, true]);
      await s.repo.toggleStep(t, 's2');
      expect((await get()).stepsDone, 2);
      await s.repo.renameStep(await get(), 's3', 'Tell Mei');
      await s.repo.renameStep(await get(), 's1', '');
      t = await get();
      expect(t.steps.map((x) => x.id).contains('s1'), isFalse, reason: 'a step with no text is removed');
      expect(t.steps.firstWhere((x) => x.id == 's3').title, 'Tell Mei');
      await s.repo.removeStep(t, 's2');
      expect((await get()).steps, hasLength(3));
    });

    test('an idea becomes a task for today, or goes away', () async {
      final s = seeded();
      final ideas = await s.repo.watchIdeas().first;
      final made = (await s.repo.acceptIdea(ideas.first))!;
      expect((made.listId, made.due, made.assignee), ('launch', today, 'mei'));
      expect(subLine(made, boardNow, 'aina'), 'Today · from Pricing page, comments');
      await s.repo.dismissIdea('demo');
      expect(await s.repo.watchIdeas().first, isEmpty);
      expect(openCount(await s.repo.watchTasks().first, 'launch'), 4);
    });

    test('shortcuts and search look in every list', () async {
      final s = seeded();
      final tasks = await s.repo.watchTasks().first;
      final lists = await s.repo.watchLists().first;
      final mine = buildSmartPage(tasks, lists, SmartKind.mine, boardNow, 'aina');
      expect(mine.map((g) => '${g.title}:${g.tasks.map((t) => t.id).join(',')}'), ['Launch:price', 'Website:w1', 'Hiring:h1']);
      final done = buildSmartPage(tasks, lists, SmartKind.done, boardNow, 'aina');
      expect(done.first.tasks.first.id, 'nums', reason: 'newest first');
      final found = buildSearchPage(tasks, lists, 'PRICE');
      expect(found.map((g) => g.title), ['Launch', 'Website']);
      expect(found.first.tasks.first.done, isFalse, reason: 'open tasks first');
      expect(logic.matches(tasks.firstWhere((t) => t.id == 'price'), 'compare yearly'), isTrue, reason: 'steps are searched too');
      expect(buildSearchPage(tasks, lists, 'zebra'), isEmpty);
    });
  });

  group('Screen', () {
    for (final size in [big, small]) {
      testWidgets('shows the board data with no overflow at ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        await open(tester, size: size);
        expect(within(smart(SmartKind.today), '4'), findsOneWidget);
        expect(within(smart(SmartKind.planned), '9'), findsOneWidget);
        expect(within(smart(SmartKind.mine), '3'), findsOneWidget);
        expect(within(smart(SmartKind.done), '21'), findsOneWidget);
        expect(within(listRow('launch'), '3'), findsOneWidget);
        expect(within(listRow('website'), '5'), findsOneWidget);
        expect(find.text('9 of 12 done'), findsOneWidget);
        expect(find.text('75%'), findsOneWidget);
        expect(find.text('Ships on Thursday, 10 Dec'), findsOneWidget);
        expect(within(row('price'), 'Today, 17:00 · from the launch chat'), findsOneWidget);
        expect(within(row('nums'), 'Done today, 10:33'), findsOneWidget);
        expect(within(row('test'), 'Next week'), findsOneWidget);
        expect(find.text('6 more done tasks'), findsOneWidget);
        expect(find.text('Found in your chats and meetings'), findsOneWidget);
        // Details open by themselves only when there is room.
        expect(find.text('Details'), size == big ? findsOneWidget : findsNothing);

        // Walk through every part once, so a layout that does not fit fails here.
        await tester.tap(row('post'));
        await settle(tester);
        expect(find.text('Details'), findsOneWidget);
        expect(find.text('Sofia Marin'), findsOneWidget);
        await tester.tap(find.byTooltip('More'));
        await settle(tester);
        expect(find.text('Delete task'), findsOneWidget);
        await tester.tap(find.text('Hide details'));
        await settle(tester);
        expect(find.text('Details'), findsNothing);
        await tester.tap(find.text('Board'));
        await settle(tester);
        expect(find.byKey(const ValueKey('board-later')), findsOneWidget);
        await tester.tap(find.text('List'));
        await tester.tap(find.text('6 more done tasks'));
        await settle(tester);
        expect(row('l1'), findsOneWidget);
        for (final k in SmartKind.values) {
          await tester.tap(smart(k));
          await settle(tester);
        }
        await tester.tap(find.byTooltip('Search tasks'));
        await settle(tester);
        await tester.enterText(find.widgetWithText(TextField, 'Search tasks'), 'price');
        await settle(tester);
        final lists = await scope(tester).read(tasksRepositoryProvider).watchLists().first;
        final n = buildSearchPage(await tasksOf(tester), lists, 'price').expand((g) => g.tasks).length;
        expect(n, greaterThan(3));
        expect(find.text('$n tasks have “price” in it'), findsOneWidget);
        await close(tester);
      });
    }

    testWidgets('typing a task and pressing Return adds it and moves the counts', (tester) async {
      await open(tester);
      await tester.enterText(find.widgetWithText(TextField, 'New task'), 'Book the room for Thursday');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      final added = (await tasksOf(tester)).firstWhere((t) => t.title == 'Book the room for Thursday');
      expect((added.listId, added.due, added.assignee), ('launch', today, 'aina'));
      expect(within(row(added.id), 'Today · added by you'), findsOneWidget);
      expect(within(listRow('launch'), '4'), findsOneWidget);
      expect(within(smart(SmartKind.today), '5'), findsOneWidget);
      expect(within(smart(SmartKind.planned), '10'), findsOneWidget);
      expect(within(smart(SmartKind.mine), '4'), findsOneWidget);
      expect(find.text('9 of 13 done'), findsOneWidget);
      expect(find.text('69%'), findsOneWidget);
      expect(tester.widget<TextField>(find.widgetWithText(TextField, 'New task')).controller!.text, isEmpty);
      await close(tester);
    });

    testWidgets('ticking a task marks it done, and ticking again undoes it', (tester) async {
      await open(tester);
      await tester.tap(tick('post'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<CheckCircle>(tick('post')).on, isTrue);
      await settle(tester);
      expect(within(row('post'), 'Done today, 10:42'), findsOneWidget);
      expect(find.text('10 of 12 done'), findsOneWidget);
      expect(find.text('83%'), findsOneWidget);
      expect(within(listRow('launch'), '2'), findsOneWidget);
      expect(within(smart(SmartKind.planned), '8'), findsOneWidget);
      expect(within(smart(SmartKind.done), '22'), findsOneWidget);
      expect((await taskOf(tester, 'post')).done, isTrue);

      await tester.tap(tick('post'));
      await settle(tester);
      expect(within(row('post'), 'Wednesday · from weekly-sync'), findsOneWidget);
      expect(find.text('9 of 12 done'), findsOneWidget);
      expect(within(smart(SmartKind.done), '21'), findsOneWidget);
      await close(tester);
    });

    testWidgets('the details panel stays on a task after it is ticked there', (tester) async {
      await open(tester);
      expect(find.text('Daniel says the numbers match the sheet. Only the yearly price needs a second look before we ship on Thursday.'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Mark done: Check the yearly price').last);
      await settle(tester);
      expect((await taskOf(tester, 'price')).done, isTrue);
      expect(find.text('You marked this done'), findsOneWidget);
      expect(find.text('launch chat, Daniel 10:33'), findsOneWidget, reason: 'still the same task');
      await close(tester);
    });

    testWidgets('details: rename, notes, steps', (tester) async {
      await open(tester);
      await tester.tap(row('post'));
      await settle(tester);
      expect(find.text('Sofia Marin'), findsOneWidget);
      expect(find.text('weekly-sync, meeting notes'), findsNWidgets(2), reason: 'once in the idea card, once in the details');

      await tester.enterText(find.byKey(const ValueKey('task-title-field')), 'Write the launch story');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect((await taskOf(tester, 'post')).title, 'Write the launch story');
      expect(within(row('post'), 'Write the launch story'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('task-notes-field')), 'Two short parts.');
      await tester.pump();
      await tester.tap(find.text('Details'));
      await settle(tester);
      expect((await taskOf(tester, 'post')).notes, 'Two short parts.');

      for (final s in ['Write a first draft', 'Ask Mei to read it']) {
        await tester.enterText(find.byKey(const ValueKey('new-step-field')), s);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester);
      }
      expect(find.text('0 of 2'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Mark done: Write a first draft'));
      await settle(tester);
      expect(find.text('1 of 2'), findsOneWidget);
      final t = await taskOf(tester, 'post');
      expect(t.steps.map((s) => '${s.title}:${s.done}'), ['Write a first draft:true', 'Ask Mei to read it:false']);
      await close(tester);
    });

    testWidgets('details: person and due date', (tester) async {
      await open(tester);
      await tester.tap(find.text('Aina Rahman').last);
      await settle(tester);
      await tester.tap(find.text('Mei Tanaka'));
      await settle(tester);
      expect((await taskOf(tester, 'price')).assignee, 'mei');
      expect(find.text('You gave this to Mei'), findsOneWidget);
      expect(within(smart(SmartKind.mine), '2'), findsOneWidget);

      await tester.tap(find.text('Today, 17:00'));
      await settle(tester);
      await tester.tap(find.text('Tomorrow'));
      await settle(tester);
      var t = await taskOf(tester, 'price');
      expect((t.due, t.dueMinutes), (const Day(2026, 12, 8), 17 * 60));
      expect(within(row('price'), 'Tomorrow, 17:00 · from the launch chat'), findsOneWidget);
      expect(within(smart(SmartKind.today), '3'), findsOneWidget);

      // A day from the small month, and a new time.
      await tester.tap(find.text('Tomorrow, 17:00'));
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, 'No time'), '9.30');
      await tester.tap(find.bySemanticsLabel(RegExp('Thursday 24 December')));
      await settle(tester);
      t = await taskOf(tester, 'price');
      expect((t.due, t.dueMinutes), (const Day(2026, 12, 24), 9 * 60 + 30));
      expect(find.text('Thu 24 Dec, 09:30'), findsOneWidget);

      await tester.tap(find.text('Thu 24 Dec, 09:30'));
      await settle(tester);
      await tester.tap(find.text('No date'));
      await settle(tester);
      expect((await taskOf(tester, 'price')).due, isNull);
      expect(within(smart(SmartKind.planned), '8'), findsOneWidget);
      await close(tester);
    });

    testWidgets('details: move to another group, flag, delete', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Flag this task'));
      await settle(tester);
      expect((await taskOf(tester, 'price')).flagged, isTrue);

      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.tap(find.text('Later').last);
      await settle(tester);
      expect(sectionOf(await taskOf(tester, 'price'), today), TaskSection.later);
      expect(within(row('price'), 'Next week, 17:00 · from the launch chat'), findsOneWidget);

      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.tap(find.text('Website').last);
      await settle(tester);
      expect((await taskOf(tester, 'price')).listId, 'website');
      expect(within(listRow('launch'), '2'), findsOneWidget);
      expect(within(listRow('website'), '6'), findsOneWidget);

      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.tap(find.text('Delete task'));
      await settle(tester);
      expect((await tasksOf(tester)).any((t) => t.id == 'price'), isFalse);
      expect(within(listRow('website'), '5'), findsOneWidget);
      await close(tester);
    });

    testWidgets('ideas from AI: Add makes a task, Not now drops it', (tester) async {
      await open(tester);
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('idea-fix')), matching: find.text('Add')));
      await settle(tester);
      expect(find.byKey(const ValueKey('idea-fix')), findsNothing);
      final made = (await tasksOf(tester)).firstWhere((t) => t.title.startsWith('Answer Ravi'));
      expect(within(row(made.id), 'Today · from Pricing page, comments'), findsOneWidget);
      expect(find.text('9 of 13 done'), findsOneWidget);

      await tester.tap(find.descendant(of: find.byKey(const ValueKey('idea-demo')), matching: find.text('Not now')));
      await settle(tester);
      expect(find.text('Found in your chats and meetings'), findsNothing);
      expect(find.text('9 of 13 done'), findsOneWidget);
      await close(tester);
    });

    testWidgets('shortcuts filter across lists, and Done has no add field', (tester) async {
      await open(tester);
      await tester.tap(smart(SmartKind.mine));
      await settle(tester);
      expect(find.text('3 tasks from all lists'), findsOneWidget);
      expect(row('price'), findsOneWidget);
      expect(row('w1'), findsOneWidget);
      expect(row('h1'), findsOneWidget);
      expect(row('post'), findsNothing);
      expect(find.widgetWithText(TextField, 'New task in Launch'), findsOneWidget);

      await tester.tap(tick('w1'));
      await settle(tester);
      expect(row('w1'), findsNothing, reason: 'a done task leaves Assigned to me');
      expect(find.text('2 tasks from all lists'), findsOneWidget);

      await tester.tap(smart(SmartKind.done));
      await settle(tester);
      expect(find.text('22 tasks from all lists'), findsOneWidget);
      expect(row('w1'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'New task in Launch'), findsNothing);

      await tester.tap(listRow('personal'));
      await settle(tester);
      expect(find.text('Only you'), findsOneWidget);
      expect(find.text('3 of 7 done'), findsOneWidget);
      expect(within(row('p1'), 'Today · added by you'), findsOneWidget);
      await close(tester);
    });

    testWidgets('search finds tasks in every list', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Search tasks'));
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, 'Search tasks'), 'passport');
      await settle(tester);
      expect(find.text('1 task has “passport” in it'), findsOneWidget);
      expect(row('p1'), findsOneWidget);
      expect(row('price'), findsNothing);
      await tester.enterText(find.widgetWithText(TextField, 'Search tasks'), 'zebra');
      await settle(tester);
      expect(find.text('No task has “zebra” in it'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await settle(tester);
      expect(find.text('9 of 12 done'), findsOneWidget);
      await close(tester);
    });

    testWidgets('lists: add, rename, delete', (tester) async {
      await open(tester);
      await tester.tap(find.text('Add list'));
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('new-list-field')), 'Travel');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      final c = scope(tester);
      final made = (await c.read(tasksRepositoryProvider).watchLists().first).last;
      expect(made.name, 'Travel');
      expect(find.text('No tasks yet. Type one below and press Return.'), findsOneWidget, reason: 'the new list is open');

      await tester.tap(listRow(made.id), buttons: kSecondaryButton);
      await settle(tester);
      await tester.tap(find.text('Rename'));
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('rename-list-field')), 'Trips');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(within(listRow(made.id), 'Trips'), findsOneWidget);

      await tester.tap(listRow('hiring'), buttons: kSecondaryButton);
      await settle(tester);
      await tester.tap(find.text('Delete list'));
      await settle(tester);
      expect(find.text('Its 5 tasks go too, for everyone.'), findsOneWidget);
      await tester.tap(find.text('Delete'));
      await settle(tester);
      expect(listRow('hiring'), findsNothing);
      expect((await tasksOf(tester)).any((t) => t.listId == 'hiring'), isFalse);
      expect(within(smart(SmartKind.mine), '2'), findsOneWidget);
      await close(tester);
    });

    testWidgets('board: a card dragged to another column changes its group', (tester) async {
      await open(tester);
      await tester.tap(find.text('Board'));
      await settle(tester);
      final from = tester.getCenter(find.byKey(const ValueKey('card-price')));
      final to = tester.getCenter(find.byKey(const ValueKey('board-later')));
      final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      await g.moveTo(Offset.lerp(from, to, .5)!);
      await tester.pump(const Duration(milliseconds: 50));
      await g.moveTo(to);
      await tester.pump(const Duration(milliseconds: 50));
      await g.up();
      await settle(tester);
      expect(sectionOf(await taskOf(tester, 'price'), today), TaskSection.later);
      expect(
        find.descendant(of: find.byKey(const ValueKey('board-later')), matching: find.byKey(const ValueKey('card-price'))),
        findsOneWidget,
      );
      await close(tester);
    });

    testWidgets('controls that need other parts of the app are off, with a reason, until wired', (tester) async {
      await open(tester);
      WButton button(String label) => tester.widget<WButton>(find.widgetWithText(WButton, label));
      expect(button('Ask AI').onTap, isNull);
      expect(tester.widget<SoftButton>(find.byType(SoftButton)).onTap, isNull);
      expect(find.byTooltip('AI is not set up yet'), findsNWidgets(2));
      expect(find.byTooltip('Sharing needs your team\'s server'), findsOneWidget);
      expect(find.byTooltip('Opening this is not set up yet'), findsNWidgets(3));
      expect(find.text('6 people'), findsOneWidget, reason: 'no claim about sync when it is not known');
      await tester.tap(find.text('Break it down with AI'), warnIfMissed: false);
      await settle(tester);
      expect((await taskOf(tester, 'price')).steps, hasLength(3), reason: 'nothing is faked');
      await close(tester);
    });

    testWidgets('wired controls call the other parts of the app', (tester) async {
      final asked = <String?>[], opened = <String?>[];
      final answer = Completer<TaskBreakdown>();
      await open(tester, overrides: [
        tasksAskAiProvider.overrideWithValue((l) => asked.add(l?.name)),
        tasksOpenSourceProvider.overrideWithValue((s) => opened.add(s.ref)),
        tasksInSyncProvider.overrideWithValue(true),
        tasksBreakDownProvider.overrideWithValue((t) {
          expect(t.id, 'price');
          return answer.future;
        }),
      ]);
      expect(find.text('6 people, in sync'), findsOneWidget);
      await tester.tap(find.text('Ask AI'));
      await tester.tap(find.text('launch chat, Daniel 10:33'));
      // The top bar also listens for a double click (to zoom the window), so
      // a single click there lands a moment later.
      await tester.pump(const Duration(milliseconds: 400));
      expect(asked, ['Launch']);
      expect(opened, ['launch']);

      await tester.tap(find.text('Break it down with AI'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Thinking of smaller steps…'), findsOneWidget);
      answer.complete(const TaskBreakdown(['Check it against last year', 'Fix the number in the doc'], onDevice: true));
      await settle(tester);
      expect(find.text('AI added 2 steps. Made on this Mac.'), findsOneWidget);
      expect(find.text('1 of 5'), findsOneWidget);
      final t = await taskOf(tester, 'price');
      expect(t.steps.where((s) => s.ai).map((s) => s.title), ['Check it against last year', 'Fix the number in the doc']);
      await close(tester);
    });

    testWidgets('a failed AI answer says so and adds nothing', (tester) async {
      await open(tester, overrides: [
        tasksBreakDownProvider.overrideWithValue((t) => Future<TaskBreakdown>.error(StateError('offline'))),
      ]);
      await tester.tap(find.text('Break it down with AI'));
      await settle(tester);
      expect(find.text('AI could not do this. Try again.'), findsOneWidget);
      expect((await taskOf(tester, 'price')).steps, hasLength(3));
      await close(tester);
    });
  });
}
