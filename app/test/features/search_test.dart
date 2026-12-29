// Search: the search window, opening what was found, Ask AI about
// everything, and Settings › Search. All of it runs on the sample data.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/ai/ai_chat.dart';
import 'package:wren/features/ai/ai_service.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/docs/doc_editor.dart';
import 'package:wren/features/docs/docs_repository.dart';
import 'package:wren/features/docs/docs_seed.dart';
import 'package:wren/features/docs/docs_state.dart';
import 'package:wren/features/messenger/conversation.dart';
import 'package:wren/features/search/ask_everything.dart';
import 'package:wren/features/search/demo_search_index.dart';
import 'package:wren/features/search/found_row.dart';
import 'package:wren/features/search/open_found.dart';
import 'package:wren/features/search/search_index.dart';
import 'package:wren/features/search/search_settings.dart';
import 'package:wren/features/search/search_words.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/shell/command_palette.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/widgets/controls.dart';
import 'package:wren/widgets/select.dart';
import 'package:wren/widgets/surfaces.dart';
import 'package:wren/widgets/toast.dart';

import '../support/demo_ai.dart';
import '../support/search_fakes.dart';

Future<void> _wait(WidgetTester tester, [int tenths = 10]) async {
  for (var i = 0; i < tenths; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The whole app on the sample data, with search (unless [index] is false).
Future<ProviderContainer> _open(
  WidgetTester tester, {
  bool index = true,
  bool ai = true,
  AiService? service,
  IndexStatus? status,
  SearchChats? chats,
  List<Override> more = const [],
  Size size = const Size(1440, 900),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...searchSetup(chats: chats, status: status).take(index ? 3 : 2),
        if (ai) ...demoAi(ai: service, voiceMode: false),
        ...more,
      ],
      child: const WrenApp(home: AppShell()),
    ),
  );
  await _wait(tester, 30);
  return ProviderScope.containerOf(tester.element(find.byType(AppShell)));
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 8));
}

final _field = find.widgetWithText(TextField, 'Search or ask AI');

/// Opens the search window and types [words].
Future<void> _search(WidgetTester tester, ProviderContainer app, [String? words]) async {
  app.read(paletteOpenProvider.notifier).set(true);
  await _wait(tester, 5);
  if (words != null) await _type(tester, words);
}

Future<void> _type(WidgetTester tester, String words) async {
  await tester.enterText(_field, words);
  await _wait(tester, 5);
}

Future<void> _askWithKeys(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pump();
}

/// The found rows on the screen, top to bottom.
List<FoundRow> _rows(WidgetTester tester) => tester.widgetList<FoundRow>(find.byType(FoundRow)).toList();

List<String> _ids(WidgetTester tester) => [for (final r in _rows(tester)) r.found.id];

/// The search window's own panel.
final _window = find.descendant(of: find.byType(CommandPalette), matching: find.byType(PopPanel)).first;

/// Picks [item] in the box of the search window that now says [box].
Future<void> _pick(WidgetTester tester, String box, String item) async {
  await tester.tap(find.descendant(of: find.byType(CommandPalette), matching: find.text(box)).first);
  await _wait(tester, 5);
  await tester.tap(find.text(item).last);
  await _wait(tester, 6);
}

Future<void> _settings(WidgetTester tester, ProviderContainer app) async {
  app.read(settingsOpenProvider.notifier).set(true);
  await _wait(tester, 8);
  await tester.ensureVisible(find.byType(SearchSettings));
  final view = tester.state<ScrollableState>(find.ancestor(of: find.byType(SearchSettings), matching: find.byType(Scrollable)).first);
  view.position.jumpTo(view.position.maxScrollExtent);
  await _wait(tester, 3);
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(WButton, label).last);
  await _wait(tester, 8);
}

/// A line that is on the screen. Each Settings card also lays out what it
/// says in its other states, unseen, to keep one size.
Finder _shown(String text) => find.text(text).hitTestable();

/// The two cards of Settings › Search.
Rect _card(WidgetTester tester, {required bool smart}) {
  final cards = find.descendant(of: find.byType(SearchSettings), matching: find.byType(WCard));
  return tester.getRect(smart ? cards.last : cards.first);
}

final _settingsSetup = <Override>[
  aiProbeProvider.overrideWithValue(FakeProbe(local: FakeProbe.llama)),
  sessionProvider.overrideWith(() => Val<Account?>(DemoAuthBackend.demoAccount)),
];

/// An AI that says a fixed thing, whatever it is given.
class _SaysAi extends DemoAiService {
  _SaysAi(this.says);
  final String says;
  int asks = 0;
  List<AiSource> given = const [];

  @override
  Stream<String> ask(String question, {String about = '', List<ChatLine> lines = const [], List<AiTurn> history = const [], List<AiSource> sources = const []}) {
    asks++;
    given = sources;
    return Stream.value(says);
  }
}

DemoSearchIndex _index({SearchChats? chats, IndexStatus? status, bool lively = false}) {
  final store = MemoryRecordStore(me: 'aina', clock: () => searchNow.millisecondsSinceEpoch);
  seedDocsDemo(store, searchNow);
  final repo = chats ?? SearchChats();
  final index = DemoSearchIndex(chats: repo, docs: DocsRepository(store, clock: () => searchNow), clock: () => searchNow, status: status, lively: lively);
  addTearDown(() {
    index.dispose();
    repo.dispose();
  });
  return index;
}

AiSource _source(int n) => AiSource(
      number: n,
      title: 'Source $n',
      text: 'Text $n',
      found: Found(id: 'f$n', kind: FoundKind.message, sourceId: 'launch', sourceTitle: 'launch', anchor: 'm$n', time: searchNow),
    );

void main() {
  group('words', () {
    test('numbers, sizes and times are written the plain way', () {
      expect(countText(12400), '12,400');
      expect(manyText(1, 'chat'), '1 chat');
      expect(manyText(20, 'chat'), '20 chats');
      expect(holdsText(const IndexStatus(messages: 12400, docs: 85)), '12,400 messages and 85 docs');
      expect(holdsText(const IndexStatus(messages: 1, docs: 1)), '1 message and 1 doc');
      expect(sizeText(148 * 1024 * 1024), '148 MB');
      expect(downloadText(212 * 1024 * 1024, SmartSearch.downloadBytes), '212 of 479 MB');
      expect(whenText(DateTime(2026, 12, 7, 10, 24), searchNow), '10:24');
      expect(whenText(DateTime(2026, 12, 6, 17, 40), searchNow), 'Yesterday');
      expect(whenText(DateTime(2026, 12, 3, 9), searchNow), 'Thu');
      expect(whenText(DateTime(2026, 11, 2, 9), searchNow), '2 Nov');
      expect(whenText(DateTime(2025, 11, 2, 9), searchNow), '2 Nov 2025');
    });

    test('the marks of sources never reach the screen', () {
      expect(withoutMarks('Ship on Thursday [1]. The price is open [2][3].'), 'Ship on Thursday. The price is open.');
      expect(withoutMarks('Both say so [1, 3]\n- One [2]\n- Two 【4】'), 'Both say so\n- One\n- Two');
      expect(withoutMarks('All three agree [1-3].'), 'All three agree.');
      // A mark that is only half there yet, while the answer comes in.
      expect(withoutMarks('Ship on Thursday ['), 'Ship on Thursday');
      expect(withoutMarks('Ship on Thursday [1'), 'Ship on Thursday');
      expect(withoutMarks('Ship on Thursday [1,'), 'Ship on Thursday');
      // Other brackets are the person's own text.
      expect(withoutMarks('See [the plan] and [Daniel, 10:33].'), 'See [the plan] and [Daniel, 10:33].');
    });

    test('only the sources the answer names are kept, in its order, each once', () {
      final given = [for (var n = 1; n <= 4; n++) _source(n)];
      expect(sourcesUsed('Second [2]. First [1]. Again [2].', given).map((s) => s.number), [2, 1]);
      expect(sourcesUsed('Both [3, 1].', given).map((s) => s.number), [3, 1]);
      expect(sourcesUsed('A run [2-4].', given).map((s) => s.number), [2, 3, 4]);
      expect(sourcesUsed('Not one of them [9].', given), isEmpty);
      expect(sourcesUsed('No marks at all.', given), isEmpty);
    });

    test('the sample AI answers from the sources and names them', () async {
      final answer = DemoAiService.answerFrom([_source(1), _source(2), _source(3)]);
      expect(answer, contains('[1]'));
      expect(answer, contains('[2]'));
      expect(sourcesUsed(answer, [_source(1), _source(2), _source(3)]).map((s) => s.number), [1, 2]);
      final said = await DemoAiService(thinkDelay: Duration.zero, wordDelay: Duration.zero).ask('q', sources: [_source(1)]).join();
      expect(said, DemoAiService.answerFrom([_source(1)]));
    });
  });

  group('the sample index', () {
    test('finds messages and docs by their words, best first, hits marked', () async {
      final index = _index();
      final got = await index.search(const SearchQuery('yearly price'));
      expect(got.hits, isNotEmpty);
      expect(got.usedMeaning, isFalse);
      // Best first, and the ones with both words before the ones with one.
      final scores = [for (final h in got.hits) h.score];
      expect(scores, [...scores]..sort((a, b) => b.compareTo(a)));
      expect(got.hits.first.score, 1);
      final message = got.hits.firstWhere((h) => h.id == 'message:launch:m3');
      expect(message.kind, FoundKind.message);
      expect(message.sourceId, 'launch');
      expect(message.sourceTitle, 'launch');
      expect(message.anchor, 'm3');
      expect(message.authorName, 'Daniel Okafor');
      expect(message.time, DateTime(2026, 12, 7, 10, 33));
      expect(message.line, 'The numbers match the sheet. Only the yearly price needs a second look.');
      expect([for (final p in message.snippet) if (p.hit) p.text], ['yearly', 'price']);
      // A part of a doc opens at its block.
      final part = got.hits.firstWhere((h) => h.kind == FoundKind.doc && h.line == 'Check the yearly price');
      expect(part.sourceId, 'pricing');
      expect(part.sourceTitle, 'Pricing page');
      expect(part.anchor, 't2');
    });

    test('a doc is found by its title too, and blank words find nothing', () async {
      final index = _index();
      final got = await index.search(const SearchQuery('hiring designer'));
      expect(got.hits.first.id, 'doc:hiring:title');
      expect(got.hits.first.anchor, isNotEmpty);
      expect((await index.search(const SearchQuery('   '))).hits, isEmpty);
      expect((await index.search(const SearchQuery('zebra crossing'))).hits, isEmpty);
    });

    test('every way of narrowing down is applied', () async {
      final index = _index();
      Future<List<Found>> find(SearchQuery q) async => (await index.search(q)).hits;

      final all = await find(const SearchQuery('pricing'));
      expect(all.map((h) => h.kind).toSet(), {FoundKind.message, FoundKind.doc});

      final messages = await find(const SearchQuery('pricing', kinds: {FoundKind.message}));
      expect(messages, isNotEmpty);
      expect(messages.every((h) => h.kind == FoundKind.message), isTrue);
      final docs = await find(const SearchQuery('pricing', kinds: {FoundKind.doc}));
      expect(docs, isNotEmpty);
      expect(docs.every((h) => h.kind == FoundKind.doc), isTrue);

      final design = await find(const SearchQuery('pricing', sourceIds: ['design']));
      expect(design.map((h) => h.anchor).toSet(), {'d1', 'd3'});

      final byMei = await find(const SearchQuery('pricing', personIds: ['mei'], kinds: {FoundKind.message}));
      expect(byMei.map((h) => h.anchor).toSet(), {'m1', 'p1'});
      final mine = await find(const SearchQuery('yearly price', personIds: ['aina'], kinds: {FoundKind.message}));
      expect(mine.map((h) => h.anchor), ['p2']);

      final today = await find(SearchQuery('pricing', kinds: const {FoundKind.message}, from: DateTime(2026, 12, 7)));
      expect(today.map((h) => h.anchor).toSet(), {'m1', 'd3'});
      final before = await find(SearchQuery('pricing', kinds: const {FoundKind.message}, to: DateTime(2026, 12, 6, 23, 59)));
      expect(before.map((h) => h.anchor).toSet(), {'d1', 'p1'});

      expect(await find(const SearchQuery('pricing', limit: 2)), hasLength(2));
      expect(await find(const SearchQuery('note weekly sync', limit: 500)), hasLength(greaterThan(60)));
    });

    test('gives the AI numbered sources, with the lines around a message', () async {
      final index = _index();
      final sources = await index.sourcesFor(const SearchQuery('What is still open on the yearly price?'));
      expect(sources, isNotEmpty);
      expect(sources.length, lessThanOrEqualTo(6));
      expect([for (final s in sources) s.number], [for (var i = 1; i <= sources.length; i++) i]);
      final message = sources.firstWhere((s) => s.found.id == 'message:launch:m3');
      expect(message.title, '#launch · 7 Dec 2026');
      expect(message.text, contains('Daniel Okafor, 10:33: The numbers match the sheet.'));
      expect(message.text, contains('Aina Rahman, 10:31: Looks good.'));
      final part = sources.firstWhere((s) => s.found.kind == FoundKind.doc && s.found.anchor == 't2');
      expect(part.title, 'Pricing page › Before launch');
      expect(part.text, contains('Ship on Thursday'));

      final inDesign = await index.sourcesFor(const SearchQuery('pricing', sourceIds: ['design']));
      expect(inDesign.every((s) => s.found.sourceId == 'design'), isTrue);
      expect(await index.sourcesFor(const SearchQuery('Who has the holiday rota?')), isEmpty);

      // The other boxes of the search window hold for the AI too.
      final everything = await index.sourcesFor(const SearchQuery('pricing'));
      expect(everything.map((s) => s.found.kind).toSet(), {FoundKind.message, FoundKind.doc});
      final docsOnly = await index.sourcesFor(const SearchQuery('pricing', kinds: {FoundKind.doc}));
      expect(docsOnly, isNotEmpty);
      expect(docsOnly.every((s) => s.found.kind == FoundKind.doc), isTrue);
      final someone = everything.firstWhere((s) => s.found.kind == FoundKind.message).found;
      final byThem = await index.sourcesFor(SearchQuery('pricing', personIds: [someone.authorId]));
      expect(byThem, isNotEmpty);
      expect(byThem.every((s) => s.found.authorId == someone.authorId), isTrue);
      expect(await index.sourcesFor(SearchQuery('pricing', from: DateTime(2100))), isEmpty);
    });

    test('says what it holds, and can be put into every state', () async {
      final index = _index();
      final seen = <IndexStatus>[];
      final sub = index.watchStatus().listen(seen.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      expect(seen.single.on, isTrue);
      expect(seen.single.messages, greaterThan(70));
      expect(seen.single.docs, 7);
      expect(seen.single.chatsDone, seen.single.chats);
      expect(seen.single.readingHistory, isFalse);

      await index.setPaused(true);
      await index.setSmartSearch(true);
      await pumpEventQueue();
      expect(seen.last.paused, isTrue);
      expect(seen.last.smart.step, SmartStep.downloading);
      expect(seen.last.smart.bytesDone, 0);

      index.setStatus(indexWith(chatsDone: 14, unreadable: 312, smart: const SmartSearch(step: SmartStep.failed, bytesDone: 1000, problem: 'The download stopped.')));
      await pumpEventQueue();
      expect(seen.last.readingHistory, isTrue);
      expect(seen.last.unreadable, 312);
      // Trying again goes on where the download stopped.
      await index.setSmartSearch(true);
      await pumpEventQueue();
      expect(seen.last.smart.step, SmartStep.downloading);
      expect(seen.last.smart.bytesDone, 1000);
      await index.setSmartSearch(false);
      await pumpEventQueue();
      expect(seen.last.smart.step, SmartStep.off);

      // Off: nothing is kept and nothing is found. On: built again.
      await index.setOn(false);
      await pumpEventQueue();
      expect(seen.last.on, isFalse);
      expect(seen.last.messages, 0);
      expect((await index.search(const SearchQuery('pricing'))).hits, isEmpty);
      await index.setOn(true);
      await pumpEventQueue();
      expect(seen.last.on, isTrue);
      expect(seen.last.messages, greaterThan(70));
      expect((await index.search(const SearchQuery('pricing'))).hits, isNotEmpty);
    });

    test('says it used meaning only while smart search works or is ready', () async {
      for (final (step, used) in [(SmartStep.off, false), (SmartStep.downloading, false), (SmartStep.failed, false), (SmartStep.working, true), (SmartStep.ready, true)]) {
        final index = _index(status: indexWith(smart: SmartSearch(step: step, waiting: step == SmartStep.working ? 40 : 0)));
        final got = await index.search(const SearchQuery('pricing'));
        expect(got.usedMeaning, used, reason: '$step');
        expect(got.waiting, step == SmartStep.working ? 40 : 0, reason: '$step');
      }
    });

    testWidgets('for "look around" a download and the work after it move on by themselves', (tester) async {
      final index = _index(status: indexWith(), lively: true);
      await index.setSmartSearch(true);
      expect(index.status.smart.step, SmartStep.downloading);
      await tester.pump(const Duration(seconds: 2));
      expect(index.status.smart.bytesDone, greaterThan(0));
      await index.setPaused(true);
      final held = index.status.smart.bytesDone;
      await tester.pump(const Duration(seconds: 2));
      expect(index.status.smart.bytesDone, held);
      await index.setPaused(false);
      await tester.pump(const Duration(seconds: 30));
      expect(index.status.smart.step, SmartStep.ready);
      expect(index.status.smart.waiting, 0);
    });
  });

  group('the search window', () {
    testWidgets('without an index it is as it was: chats and parts of Wren by name', (tester) async {
      final app = await _open(tester, index: false);
      await _search(tester, app);
      expect(find.text('Recent chats'), findsOneWidget);
      expect(find.descendant(of: find.byType(CommandPalette), matching: find.byType(WSelect<(String, String?)>)), findsNothing);
      expect(find.text('Anyone'), findsNothing);
      expect(find.text('Move'), findsNothing);

      await _type(tester, 'de');
      expect(find.text('Chats'), findsOneWidget);
      expect(find.text('Channel'), findsOneWidget);
      expect(find.text('Needs AI set up'), findsOneWidget);
      expect(find.byType(FoundRow), findsNothing);
      expect(find.text('Messages and docs'), findsNothing);
      expect(find.textContaining('Smart search'), findsNothing);

      await _type(tester, 'tasks');
      expect(find.text('Go to'), findsOneWidget);
      expect(find.text('Part of Wren'), findsOneWidget);

      // Enter opens the first chat that fits, as before.
      await _type(tester, 'de');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _wait(tester, 3);
      expect(app.read(selectedChatProvider), 'design');
      expect(app.read(paletteOpenProvider), isFalse);
      await _close(tester);
    });

    testWidgets('typing finds messages and docs, best first, with the found words marked', (tester) async {
      final app = await _open(tester);
      await _search(tester, app, 'yearly price');
      expect(find.text('Messages and docs'), findsOneWidget);
      final rows = _rows(tester);
      expect(rows.length, greaterThan(3));
      expect(rows.map((r) => r.found.score).toList(), [...rows.map((r) => r.found.score)]..sort((a, b) => b.compareTo(a)));
      // The first row under "Ask AI" is the picked one.
      expect(rows.first.selected, isTrue);
      expect(rows.skip(1).any((r) => r.selected), isFalse);

      // What it is, who and when, and the words around the hit.
      final row = find.byWidgetPredicate((w) => w is FoundRow && w.found.id == 'message:launch:m3');
      expect(find.descendant(of: row, matching: find.textContaining('launch', findRichText: true)), findsWidgets);
      expect(find.descendant(of: row, matching: find.textContaining('Daniel Okafor', findRichText: true)), findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('10:33')), findsOneWidget);
      final line = tester.widget<RichText>(find.descendant(of: row, matching: find.byType(RichText)).last);
      final marked = <String>[];
      line.text.visitChildren((span) {
        if (span is TextSpan && span.style?.fontWeight == FontWeight.w700) marked.add(span.text ?? '');
        return true;
      });
      expect(marked, ['yearly', 'price']);
      // Something I wrote says "You".
      final mine = find.byWidgetPredicate((w) => w is FoundRow && w.found.id == 'message:mei:p2');
      expect(find.descendant(of: mine, matching: find.textContaining('You', findRichText: true)), findsOneWidget);

      // Chats and parts of Wren are still found by name, over the rest.
      await _type(tester, 'design');
      expect(find.text('Chats'), findsOneWidget);
      expect(find.text('Channel'), findsOneWidget);
      await _type(tester, 'docs');
      expect(find.text('Go to'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('it waits for a pause in typing and drops a late answer to an old search', (tester) async {
      final app = await _open(tester);
      final index = indexOf(app);
      await _search(tester, app);

      // Typing on: the index is not asked for every key.
      await tester.enterText(_field, 'pri');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(_field, 'pricing');
      await tester.pump(const Duration(milliseconds: 100));
      expect(index.searches, isEmpty);
      await tester.pump(const Duration(milliseconds: 100));
      expect(index.searches.map((q) => q.text), ['pricing']);
      await _wait(tester, 2);
      final pricing = _ids(tester);
      expect(pricing, isNotEmpty);

      // A slow answer to "budget" comes back after "launch party" was typed.
      index.slow = const Duration(milliseconds: 600);
      await tester.enterText(_field, 'budget');
      await tester.pump(const Duration(milliseconds: 200));
      // The old rows stay while the new search runs: no empty list between.
      expect(_ids(tester), pricing);
      index.slow = const Duration(milliseconds: 100);
      await tester.enterText(_field, 'tell everyone');
      await tester.pump(const Duration(milliseconds: 400));
      final wanted = _ids(tester);
      expect(wanted, isNotEmpty);
      expect(wanted, isNot(contains('message:weekly:w0')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(index.searches.map((q) => q.text), ['pricing', 'budget', 'tell everyone']);
      expect(_ids(tester), wanted);
      await _close(tester);
    });

    testWidgets('the window keeps its size while results come and go', (tester) async {
      final app = await _open(tester);
      await _search(tester, app);
      final empty = tester.getSize(_window);
      final box = tester.getSize(find.byType(WSelect<(String, String?)>).first);
      await _type(tester, 'pricing');
      expect(tester.getSize(_window), empty);
      await _type(tester, 'holiday rota');
      expect(find.text('No message or doc has these words.'), findsOneWidget);
      expect(tester.getSize(_window), empty);
      await _type(tester, 'pricing');
      await _pick(tester, 'Anyone', 'Mei Tanaka');
      expect(tester.getSize(_window), empty);
      // A box does not change size with what it says.
      expect(tester.getSize(find.byType(WSelect<(String, String?)>).first), box);
      await _close(tester);
    });

    testWidgets('Up, Down and Enter work the list', (tester) async {
      final app = await _open(tester);
      await _search(tester, app, 'budget');
      expect(_ids(tester), ['message:weekly:w0']);
      expect(_rows(tester).single.selected, isTrue);

      // Up goes to "Ask AI", Down comes back, Down at the end stays.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(_rows(tester).single.selected, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(_rows(tester).single.selected, isTrue);

      await _type(tester, 'pricing');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect([for (final r in _rows(tester)) r.selected].indexOf(true), 2);
      final third = _rows(tester)[2].found;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _wait(tester, 10);
      expect(app.read(paletteOpenProvider), isFalse);
      if (third.kind == FoundKind.message) {
        expect(app.read(selectedChatProvider), third.sourceId);
      } else {
        expect(app.read(selectedDocProvider), third.sourceId);
      }
      await _close(tester);
    });

    testWidgets('narrowing down by person, chat, date and kind', (tester) async {
      final app = await _open(tester);
      final index = indexOf(app);
      await _search(tester, app, 'pricing');
      expect(index.searches.last, const SearchQuery('pricing'));

      await _pick(tester, 'Anyone', 'Mei Tanaka');
      expect(index.searches.last.personIds, ['mei']);
      expect(_rows(tester).every((r) => r.found.authorId == 'mei'), isTrue);
      expect(_rows(tester), isNotEmpty);

      await _pick(tester, 'Any kind', 'Messages');
      expect(index.searches.last.kinds, {FoundKind.message});
      expect(find.text('Messages and docs'), findsNothing);
      expect(_ids(tester), ['message:launch:m1', 'message:mei:p1']);

      await _pick(tester, 'Any time', 'Today');
      expect(index.searches.last.from, DateTime(2026, 12, 7));
      expect(_ids(tester), ['message:launch:m1']);

      await _pick(tester, 'Any chat', 'design');
      expect(index.searches.last.sourceIds, ['design']);
      expect(find.byType(FoundRow), findsNothing);
      expect(find.text('No message or doc fits. The boxes above narrow it down.'), findsOneWidget);

      await _pick(tester, 'Mei Tanaka', 'Anyone');
      await _pick(tester, 'Today', 'Any time');
      expect(index.searches.last, const SearchQuery('pricing', kinds: {FoundKind.message}, sourceIds: ['design']));
      expect(_ids(tester), ['message:design:d3', 'message:design:d1']);

      // A chat holds no docs: picking Docs lets go of the chat.
      await _pick(tester, 'Messages', 'Docs');
      expect(index.searches.last, const SearchQuery('pricing', kinds: {FoundKind.doc}));
      expect(_rows(tester).every((r) => r.found.kind == FoundKind.doc), isTrue);
      expect(find.descendant(of: find.byType(CommandPalette), matching: find.text('Any chat')), findsOneWidget);

      // "You" finds what I wrote.
      await _pick(tester, 'Docs', 'Messages');
      await _type(tester, 'yearly price');
      await _pick(tester, 'Anyone', 'You');
      expect(index.searches.last.personIds, ['aina']);
      expect(_ids(tester), ['message:mei:p2']);
      await _close(tester);
    });

    testWidgets('one quiet line, and only where it helps', (tester) async {
      // Smart search off and things were found: not a word about it.
      var app = await _open(tester);
      await _search(tester, app, 'pricing');
      expect(find.textContaining('Smart search'), findsNothing);
      expect(find.textContaining('reading old messages'), findsNothing);
      // Nothing found, and finding by meaning could have helped: one line.
      await _type(tester, 'holiday rota');
      expect(find.text('Search looked for these words only. Smart search, in Settings, also finds things by what they mean.'), findsOneWidget);
      await _close(tester);

      // Smart search ready: nothing more to say.
      app = await _open(tester, status: indexWith(smart: const SmartSearch(step: SmartStep.ready, bytesDone: SmartSearch.downloadBytes, done: 12485)));
      await _search(tester, app, 'holiday rota');
      expect(find.text('No message or doc has these words.'), findsOneWidget);
      expect(find.textContaining('Smart search'), findsNothing);
      await _close(tester);

      // Still coming in.
      app = await _open(tester, status: indexWith(smart: const SmartSearch(step: SmartStep.downloading, bytesDone: 1000)));
      await _search(tester, app, 'holiday rota');
      expect(find.text('Smart search is not ready yet, so search looked for these words only.'), findsOneWidget);
      await _close(tester);

      // Old messages still being read: said once, at the bottom.
      app = await _open(tester, status: indexWith(chatsDone: 14));
      await _search(tester, app, 'pricing');
      expect(find.text('Still reading old messages: 14 of 20 chats.'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('a search that fails says so, and search turned off says so too', (tester) async {
      var app = await _open(tester);
      indexOf(app).broken = true;
      await _search(tester, app, 'pricing');
      expect(find.text('Search did not work. Try again.'), findsOneWidget);
      expect(find.byType(FoundRow), findsNothing);
      await _close(tester);

      app = await _open(tester, status: const IndexStatus(on: false));
      await _search(tester, app, 'de');
      expect(find.text('Anyone'), findsNothing);
      expect(find.text('Channel'), findsOneWidget);
      expect(find.text('Finding messages and docs is turned off. You can turn it on in Settings.'), findsOneWidget);
      expect(indexOf(app).searches, isEmpty);
      await _close(tester);
    });
  });

  group('opening what was found', () {
    testWidgets('a message: its chat opens, scrolls to it and marks it for a moment', (tester) async {
      final chats = SearchChats();
      final app = await _open(tester, chats: chats);
      await _search(tester, app, 'budget');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _wait(tester, 8);

      expect(chats.loaded, ['weekly w0']);
      expect(app.read(paletteOpenProvider), isFalse);
      expect(app.read(sectionProvider), Section.messenger);
      expect(app.read(selectedChatProvider), 'weekly');
      // It is the first of 71 messages, far above where the chat opens.
      final message = find.textContaining('The budget for the launch party is 400.', findRichText: true);
      expect(message, findsOneWidget);
      final list = tester.getRect(find.byType(Conversation));
      expect(list.contains(tester.getCenter(message)), isTrue);
      final mark = find.ancestor(of: message, matching: find.byType(MessageMark));
      expect(tester.widget<MessageMark>(mark).on, isTrue);
      expect(tester.widgetList<MessageMark>(find.byType(MessageMark)).where((m) => m.on), hasLength(1));

      // The mark goes away by itself. The chat stays where it is.
      await _wait(tester, 30);
      expect(tester.widgetList<MessageMark>(find.byType(MessageMark)).where((m) => m.on), isEmpty);
      expect(list.contains(tester.getCenter(message)), isTrue);
      expect(app.read(toastProvider), isNull);
      await _close(tester);
    });

    testWidgets('the old messages a jump loaded are let go when the person leaves that chat', (tester) async {
      final chats = SearchChats();
      final app = await _open(tester, chats: chats);
      await _search(tester, app, 'budget');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _wait(tester, 8);
      expect(app.read(selectedChatProvider), 'weekly');
      // While the chat is on the screen nothing is let go.
      expect(chats.shortened, isEmpty);
      expect(app.read(longChatsProvider), {'weekly'});

      // Another part of Wren: the chat is not on the screen any more.
      int asked() => chats.watched.where((id) => id == 'weekly').length;
      final before = asked();
      app.read(sectionProvider.notifier).set(Section.docs);
      await _wait(tester, 4);
      expect(chats.shortened, ['weekly']);
      expect(app.read(longChatsProvider), isEmpty);
      // The old list has ended: the chat's messages are asked for again, and they are there.
      app.read(sectionProvider.notifier).set(Section.messenger);
      await _wait(tester, 4);
      expect(asked(), greaterThan(before));
      expect(find.textContaining('Note 70 from the weekly sync.', findRichText: true), findsOneWidget);

      // A chat that no jump made long is left alone.
      app.read(selectedChatProvider.notifier).set('design');
      await _wait(tester, 4);
      app.read(selectedChatProvider.notifier).set('launch');
      await _wait(tester, 4);
      expect(chats.shortened, ['weekly']);

      // A second jump, then another chat: let go again.
      await _search(tester, app, 'budget');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _wait(tester, 8);
      expect(app.read(selectedChatProvider), 'weekly');
      app.read(selectedChatProvider.notifier).set('design');
      await _wait(tester, 4);
      expect(chats.shortened, ['weekly', 'weekly']);
      await _close(tester);
    });

    testWidgets('a message I sent just before I left the chat is found there too', (tester) async {
      final chats = JustSentChats();
      final app = await _open(tester, chats: chats);
      final shell = tester.element(find.byType(Conversation));
      bool? opened;
      openFound(
        shell,
        Found(id: 'message:design:sent', kind: FoundKind.message, sourceId: 'design', sourceTitle: 'design', anchor: JustSentChats.sentId, time: searchNow),
      ).then((v) => opened = v).ignore();
      await _wait(tester, 8);

      expect(opened, isTrue);
      expect(chats.loaded, [r'design $sent']);
      expect(app.read(selectedChatProvider), 'design');
      final message = find.textContaining('The lamp order is placed.', findRichText: true);
      final mark = find.ancestor(of: message, matching: find.byType(MessageMark));
      expect(tester.widget<MessageMark>(mark).on, isTrue);
      // And nothing says later that it is gone.
      await _wait(tester, 70);
      expect(app.read(toastProvider), isNull);
      expect(find.text('This message is gone.'), findsNothing);
      await _close(tester);
    });

    testWidgets('a message that is gone: a toast says so and everything stays put', (tester) async {
      final chats = SearchChats()..gone.add('w0');
      final app = await _open(tester, chats: chats);
      await _search(tester, app, 'budget');
      await tester.tap(find.byType(FoundRow));
      await _wait(tester, 5);

      expect(chats.loaded, ['weekly w0']);
      expect(find.text('This message is gone.'), findsOneWidget);
      expect(app.read(toastProvider)!.bad, isTrue);
      expect(app.read(paletteOpenProvider), isTrue);
      expect(app.read(selectedChatProvider), 'launch');
      expect(app.read(chatJumpProvider), isNull);
      expect(_ids(tester), ['message:weekly:w0']);
      expect(tester.widget<TextField>(_field).controller!.text, 'budget');

      // The toast goes away by itself.
      await _wait(tester, 40);
      expect(find.text('This message is gone.'), findsNothing);
      await _close(tester);
    });

    testWidgets('a part of a doc: the doc opens at that block and marks it for a moment', (tester) async {
      final app = await _open(tester);
      await _search(tester, app, 'two months free');
      final first = _rows(tester).first.found;
      expect(first.id, 'doc:pricing:note');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _wait(tester, 10);

      expect(app.read(paletteOpenProvider), isFalse);
      expect(app.read(sectionProvider), Section.docs);
      expect(app.read(selectedDocProvider), 'pricing');
      final editor = tester.state<DocEditorState>(find.byType(DocEditor));
      expect(editor.hasMark, isTrue);
      expect(find.textContaining('Two months are free', findRichText: true), findsWidgets);
      expect(app.read(docJumpProvider), isNull);

      await _wait(tester, 25);
      expect(editor.hasMark, isFalse);
      expect(app.read(toastProvider), isNull);
      await _close(tester);
    });

    testWidgets('a doc found by its name alone, with no part: the doc opens at its top', (tester) async {
      final app = await _open(tester);
      final shell = tester.element(find.byType(AppShell));
      // What the index gives for a doc that has only a name: no block.
      final byName = Found(id: 'doc:pricing', kind: FoundKind.doc, sourceId: 'pricing', sourceTitle: 'Pricing', anchor: '', time: searchNow);

      bool? opened;
      openFound(shell, byName).then((v) => opened = v);
      await _wait(tester, 10);

      expect(opened, isTrue);
      expect(app.read(toastProvider), isNull, reason: 'no "this part is gone"');
      expect(app.read(sectionProvider), Section.docs);
      expect(app.read(selectedDocProvider), 'pricing');
      // The doc is on screen, nothing is marked, and the jump was taken.
      final editor = tester.state<DocEditorState>(find.byType(DocEditor));
      expect(editor.hasMark, isFalse);
      expect(app.read(docJumpProvider), isNull);

      // Also when the doc is open already and a part of it was shown: the
      // same doc found by its name goes back to the top, with no toast.
      openFound(shell, Found(id: 'doc:pricing:note', kind: FoundKind.doc, sourceId: 'pricing', sourceTitle: 'Pricing', anchor: 'note', time: searchNow));
      await _wait(tester, 10);
      expect(editor.hasMark, isTrue);
      await _wait(tester, 25);
      opened = null;
      openFound(shell, byName).then((v) => opened = v);
      await _wait(tester, 10);
      expect(opened, isTrue);
      expect(editor.hasMark, isFalse);
      expect(app.read(docJumpProvider), isNull);
      expect(app.read(toastProvider), isNull);

      // A doc that is gone is still "gone", also with no part named.
      opened = null;
      openFound(shell, Found(id: 'doc:deleted-doc', kind: FoundKind.doc, sourceId: 'deleted-doc', sourceTitle: 'Old', anchor: '', time: searchNow)).then((v) => opened = v);
      await _wait(tester, 3);
      expect(opened, isFalse);
      expect(find.text('This doc is gone.'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('a part or a doc that is gone: a toast says so and the app stays where it is', (tester) async {
      final app = await _open(tester);
      final shell = tester.element(find.byType(AppShell));
      Found part(String doc, String block) => Found(id: 'doc:$doc:$block', kind: FoundKind.doc, sourceId: doc, sourceTitle: 'Old', anchor: block, time: searchNow);

      bool? opened;
      Future<void> open(Found found) async {
        opened = null;
        openFound(shell, found).then((v) => opened = v);
        await _wait(tester, 3);
      }

      await open(part('pricing', 'deleted-block'));
      expect(opened, isFalse);
      expect(find.text('This part is no longer in the doc.'), findsOneWidget);
      expect(app.read(sectionProvider), Section.messenger);
      expect(app.read(docJumpProvider), isNull);

      await open(part('deleted-doc', 'intro'));
      expect(opened, isFalse);
      expect(find.text('This doc is gone.'), findsOneWidget);
      expect(app.read(sectionProvider), Section.messenger);

      await open(Found(id: 'x', kind: FoundKind.message, sourceId: 'left-chat', sourceTitle: 'old', anchor: 'm1', time: searchNow));
      expect(opened, isFalse);
      expect(find.text('This chat is gone.'), findsOneWidget);
      expect(app.read(selectedChatProvider), 'launch');
      await _close(tester);
    });
  });

  group('Ask AI about everything', () {
    testWidgets('in the search window: the answer, and under it the sources as rows', (tester) async {
      final ai = CountingAi();
      final app = await _open(tester, service: ai);
      await _search(tester, app, 'What is still open on the yearly price?');
      expect(find.text('Answer from your chats and docs'), findsOneWidget);
      final size = tester.getSize(_window);

      await _askWithKeys(tester);
      expect(find.text('Looking through your chats and docs…'), findsOneWidget);
      await _wait(tester, 50);
      expect(ai.asks, 1);
      expect(tester.getSize(_window), size);
      expect(find.textContaining('Here is what I found.', findRichText: true), findsOneWidget);
      // No bracket numbers, anywhere.
      expect(find.textContaining(RegExp(r'\[\d'), findRichText: true), findsNothing);
      expect(find.text('Based on'), findsOneWidget);
      final rows = _rows(tester);
      expect(rows, hasLength(2));
      expect(find.text('Answered on this Mac. Nothing left it.'), findsOneWidget);
      expect(find.text('Messages and docs'), findsNothing);

      // Esc goes back to the results. The window stays open.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _wait(tester, 3);
      expect(app.read(paletteOpenProvider), isTrue);
      expect(find.text('Based on'), findsNothing);
      expect(find.text('Messages and docs'), findsOneWidget);

      // A click on the "Ask AI" row asks too. A source row opens its place.
      await tester.tap(find.text('Answer from your chats and docs'));
      await _wait(tester, 50);
      expect(ai.asks, 2);
      final source = _rows(tester).firstWhere((r) => r.found.kind == FoundKind.message).found;
      await tester.tap(find.byWidgetPredicate((w) => w is FoundRow && w.found.id == source.id));
      await _wait(tester, 10);
      expect(app.read(paletteOpenProvider), isFalse);
      expect(app.read(selectedChatProvider), source.sourceId);
      // The talk is over when the window closes.
      expect(app.read(askEverythingProvider('search')).turns, isEmpty);
      await _close(tester);
    });

    testWidgets('when nothing is found it says so and does not ask the AI', (tester) async {
      final ai = CountingAi();
      final app = await _open(tester, service: ai);
      await _search(tester, app, 'Who has the holiday rota?');
      await _askWithKeys(tester);
      await _wait(tester, 10);
      expect(find.text(nothingFoundForQuestion), findsOneWidget);
      expect(ai.asks, 0);
      expect(find.text('Based on'), findsNothing);
      expect(find.byType(FoundRow), findsNothing);
      expect(find.textContaining('Nothing left it'), findsNothing);
      await _close(tester);
    });

    testWidgets('only the sources the answer names are shown, and none when it names none', (tester) async {
      var ai = _SaysAi('The price is open [2]. Mei asked for a check.');
      var app = await _open(tester, service: ai);
      await _search(tester, app, 'yearly price');
      await _askWithKeys(tester);
      await _wait(tester, 10);
      expect(ai.given.length, greaterThan(2));
      expect(find.text('The price is open. Mei asked for a check.'), findsOneWidget);
      expect(_ids(tester), [ai.given[1].found.id]);
      await _close(tester);

      ai = _SaysAi('I am not sure.');
      app = await _open(tester, service: ai);
      await _search(tester, app, 'yearly price');
      await _askWithKeys(tester);
      await _wait(tester, 10);
      expect(find.text('I am not sure.'), findsOneWidget);
      expect(find.text('Based on'), findsNothing);
      expect(find.byType(FoundRow), findsNothing);
      await _close(tester);
    });

    testWidgets('a chat picked in the boxes is where the answer comes from', (tester) async {
      final ai = _SaysAi('Brand words are done [1].');
      final app = await _open(tester, service: ai);
      await _search(tester, app, 'pricing');
      await _pick(tester, 'Any chat', 'design');
      expect(find.text('Answer from design'), findsOneWidget);
      await _askWithKeys(tester);
      await _wait(tester, 10);
      expect(ai.given, isNotEmpty);
      expect(ai.given.every((s) => s.found.sourceId == 'design'), isTrue);
      await _close(tester);
    });

    testWidgets('every box holds for the answer too: who, when and what kind', (tester) async {
      final ai = _SaysAi('Here it is [1].');
      final app = await _open(tester, service: ai);
      final index = indexOf(app);
      await _search(tester, app, 'pricing');
      await _pick(tester, 'Anyone', 'Mei Tanaka');
      await _pick(tester, 'Any kind', 'Messages');
      await _pick(tester, 'Any time', 'Today');
      await _askWithKeys(tester);
      await _wait(tester, 10);
      // The AI gets its texts through the same boxes as the list.
      expect(index.asks, [index.searches.last]);
      expect(index.asks.single, SearchQuery('pricing', kinds: const {FoundKind.message}, personIds: const ['mei'], from: DateTime(2026, 12, 7)));
      expect(ai.given.every((s) => s.found.kind == FoundKind.message && s.found.authorId == 'mei'), isTrue);
      await _close(tester);
    });

    testWidgets('a service on the internet is named before anything is sent', (tester) async {
      final ai = CountingAi(modelName: 'gpt-4o-mini', local: false);
      final app = await _open(tester, service: ai);
      await _search(tester, app, 'yearly price');
      expect(find.text('Sends what it finds to gpt-4o-mini'), findsOneWidget);
      expect(ai.asks, 0);
      await _askWithKeys(tester);
      await _wait(tester, 50);
      expect(ai.asks, 1);
      expect(find.text('What was found went to gpt-4o-mini with your own key.'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('without AI the search window still finds, and asking is as before', (tester) async {
      final app = await _open(tester, ai: false);
      await _search(tester, app, 'yearly price');
      expect(find.text('Needs AI set up'), findsOneWidget);
      expect(find.byType(FoundRow), findsWidgets);
      // No key is offered for what cannot be done.
      expect(find.text('⌘ Return'), findsNothing);
      expect(find.text('Return'), findsOneWidget);
      await _askWithKeys(tester);
      await _wait(tester, 5);
      expect(find.text('Based on'), findsNothing);
      expect(app.read(askEverythingProvider('search')).turns, isEmpty);
      await _close(tester);
    });

    testWidgets('in the Ask AI panel: "This chat" or "Everything"', (tester) async {
      final ai = CountingAi();
      final app = await _open(tester, service: ai);
      expect(find.text('This chat'), findsOneWidget);
      expect(find.text('Everything'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Ask about this chat'), findsOneWidget);
      final choice = tester.getRect(find.byType(Segmented).last);

      await tester.tap(find.text('Everything'));
      await _wait(tester, 5);
      expect(app.read(aiEverythingProvider), isTrue);
      expect(tester.getRect(find.byType(Segmented).last), choice);
      expect(find.text('Chats and docs'), findsOneWidget);
      expect(find.text('What did we decide this week?'), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextField, 'Ask about everything'), 'What is still open on the yearly price?');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('What is still open on the yearly price?'), findsOneWidget);
      await _wait(tester, 50);
      expect(ai.asks, 1);
      expect(find.textContaining('Here is what I found.', findRichText: true), findsOneWidget);
      expect(find.textContaining(RegExp(r'\[\d'), findRichText: true), findsNothing);
      expect(find.text('Based on'), findsOneWidget);
      expect(_rows(tester), hasLength(2));

      // A source row opens its place: here a part of a doc.
      final doc = _rows(tester).firstWhere((r) => r.found.kind == FoundKind.doc).found;
      await tester.tap(find.byWidgetPredicate((w) => w is FoundRow && w.found.id == doc.id));
      await _wait(tester, 10);
      expect(app.read(sectionProvider), Section.docs);
      expect(app.read(selectedDocProvider), doc.sourceId);

      // Back in the chat, the two talks are apart: "This chat" is empty.
      app.read(sectionProvider.notifier).set(Section.messenger);
      await _wait(tester, 5);
      expect(find.text('Based on'), findsOneWidget);
      await tester.tap(find.text('This chat'));
      await _wait(tester, 5);
      expect(find.text('Based on'), findsNothing);
      expect(find.text('What did I miss?'), findsOneWidget);
      await tester.tap(find.text('Everything'));
      await _wait(tester, 5);
      await tester.tap(find.text('Start over'));
      await _wait(tester, 5);
      expect(find.text('Based on'), findsNothing);
      expect(find.text('What did we decide this week?'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('the panel, with nothing found, says so and does not ask the AI', (tester) async {
      final ai = CountingAi();
      final app = await _open(tester, service: ai);
      app.read(aiEverythingProvider.notifier).set(true);
      await _wait(tester, 3);
      await tester.enterText(find.widgetWithText(TextField, 'Ask about everything'), 'Who has the holiday rota?');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _wait(tester, 10);
      expect(find.text(nothingFoundForQuestion), findsOneWidget);
      expect(ai.asks, 0);
      expect(find.text('Based on'), findsNothing);
      await _close(tester);
    });

    testWidgets('without an index, or with search off, the panel is as it was', (tester) async {
      var app = await _open(tester, index: false);
      expect(find.text('Everything'), findsNothing);
      expect(find.text('This chat'), findsNothing);
      expect(find.widgetWithText(TextField, 'Ask about this chat'), findsOneWidget);
      // Even when "Everything" was picked before.
      app.read(aiEverythingProvider.notifier).set(true);
      await _wait(tester, 3);
      expect(find.widgetWithText(TextField, 'Ask about this chat'), findsOneWidget);
      await _close(tester);

      app = await _open(tester, status: const IndexStatus(on: false));
      expect(find.text('Everything'), findsNothing);
      expect(find.widgetWithText(TextField, 'Ask about this chat'), findsOneWidget);
      await _close(tester);

      app = await _open(tester, ai: false);
      expect(find.text('Everything'), findsNothing);
      expect(find.text('AI is not set up yet'), findsWidgets);
      await _close(tester);
    });
  });

  group('Settings › Search', () {
    testWidgets('says what can be found, and what is still being read', (tester) async {
      final app = await _open(tester, status: indexWith(chatsDone: 14, unreadable: 312), more: _settingsSetup);
      await _settings(tester, app);
      expect(find.text('12,400 messages and 85 docs can be found'), findsOneWidget);
      expect(find.text('What search needs is kept on this Mac only. It takes 148 MB.'), findsOneWidget);
      expect(find.text('Reading old messages: 14 of 20 chats'), findsOneWidget);
      expect(find.text('312 old messages cannot be found. They were written before you joined, and this Mac has no key to read them.'), findsOneWidget);
      expect(tester.widget<ProgressLine>(find.byType(ProgressLine).first).value, closeTo(.7, .001));

      // Everything read: the line and the sentence are gone.
      indexOf(app).setStatus(indexWith(unreadable: 1));
      await _wait(tester, 5);
      expect(find.textContaining('Reading old messages'), findsNothing);
      expect(find.text('All old messages are read. New ones are added as they come.'), findsOneWidget);
      expect(find.text('1 old message cannot be found. It was written before you joined, and this Mac has no key to read it.'), findsOneWidget);
      indexOf(app).setStatus(indexWith(problem: 'The disk is full. Search stopped.'));
      await _wait(tester, 5);
      expect(find.textContaining('cannot be found'), findsNothing);
      expect(find.text('The disk is full. Search stopped.'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('Pause and Go on, and Build again', (tester) async {
      final app = await _open(tester, status: indexWith(chatsDone: 14), more: _settingsSetup);
      final index = indexOf(app);
      await _settings(tester, app);
      final card = _card(tester, smart: false);
      final button = tester.getRect(find.byType(SteadyButton).first);

      await _tap(tester, 'Pause');
      expect(index.asked, ['pause']);
      expect(find.text('Paused. Old messages read so far: 14 of 20 chats'), findsOneWidget);
      expect(_shown('Go on'), findsOneWidget);
      expect(_shown('Pause'), findsNothing);
      // The card and the button did not move or change size.
      expect(_card(tester, smart: false), card);
      expect(tester.getRect(find.byType(SteadyButton).first), button);

      await _tap(tester, 'Go on');
      expect(index.asked, ['pause', 'go on']);
      expect(find.text('Reading old messages: 14 of 20 chats'), findsOneWidget);
      expect(tester.getRect(find.byType(SteadyButton).first), button);

      await _tap(tester, 'Build again');
      expect(index.asked, ['pause', 'go on', 'rebuild']);
      expect(find.text('Search is being built again.'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('Turn off search asks first, says what is deleted, and can be turned on again', (tester) async {
      final app = await _open(tester, status: indexWith(), more: _settingsSetup);
      final index = indexOf(app);
      await _settings(tester, app);

      await _tap(tester, 'Turn off search');
      expect(find.text('Turn off search?'), findsOneWidget);
      expect(find.textContaining('is deleted from this Mac'), findsOneWidget);
      expect(find.textContaining('it is built again from your chats and docs'), findsOneWidget);
      await _tap(tester, 'Cancel');
      expect(index.asked, isEmpty);
      expect(find.text('12,400 messages and 85 docs can be found'), findsOneWidget);

      await _tap(tester, 'Turn off search');
      await _tap(tester, 'Turn off search');
      expect(index.asked, ['off']);
      expect(find.text('Search is off'), findsOneWidget);
      expect(find.text('Smart search'), findsNothing);
      expect(find.textContaining('What it kept was deleted from this Mac.'), findsOneWidget);

      await _tap(tester, 'Turn on search');
      expect(index.asked, ['off', 'on']);
      expect(find.text('Search is off'), findsNothing);
      expect(find.textContaining('can be found'), findsOneWidget);
      expect(find.text('Smart search'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('smart search: what it is and costs, and every step of turning it on', (tester) async {
      const what = 'Finds things by what they mean, not only by their exact words. It also finds across English, Malay and Chinese.';
      const cost = 'It needs one download of 479 MB and about 1 GB of memory while it works. It runs on this Mac. Nothing is sent anywhere.';
      final app = await _open(tester, status: indexWith(), more: _settingsSetup);
      final index = indexOf(app);
      await _settings(tester, app);
      expect(_shown('Smart search'), findsOneWidget);
      expect(_shown(what), findsOneWidget);
      expect(_shown(cost), findsOneWidget);
      expect(_shown('Turn on'), findsOneWidget);
      final card = _card(tester, smart: true);
      final button = tester.getRect(find.byType(SteadyButton).last);

      /// Nothing moved: the card and its button are where and as big as before.
      void steady() {
        expect(_card(tester, smart: true), card);
        expect(tester.getRect(find.byType(SteadyButton).last), button);
      }

      await _tap(tester, 'Turn on');
      expect(index.asked, ['smart on']);
      expect(_shown('Downloading: 0 of 479 MB'), findsOneWidget);
      expect(_shown(cost), findsNothing);
      expect(_shown('Turn on'), findsNothing);
      expect(_shown('Turn off'), findsOneWidget);
      steady();

      index.setStatus(indexWith(smart: const SmartSearch(step: SmartStep.downloading, bytesDone: 212 * 1024 * 1024)));
      await _wait(tester, 5);
      expect(_shown('Downloading: 212 of 479 MB'), findsOneWidget);
      expect(tester.widget<ProgressLine>(find.byType(ProgressLine).hitTestable()).value, closeTo(212 / 479, .001));
      steady();

      index.setStatus(indexWith(paused: true, smart: const SmartSearch(step: SmartStep.downloading, bytesDone: 212 * 1024 * 1024)));
      await _wait(tester, 5);
      expect(_shown('Paused. Downloaded so far: 212 of 479 MB'), findsOneWidget);
      steady();

      index.setStatus(indexWith(smart: const SmartSearch(step: SmartStep.working, bytesDone: SmartSearch.downloadBytes, done: 8200, waiting: 4200)));
      await _wait(tester, 5);
      expect(_shown('Smart search is on'), findsOneWidget);
      expect(_shown('Going through your messages and docs: 8,200 of 12,400'), findsOneWidget);
      expect(_shown('Downloading: 479 of 479 MB'), findsNothing);
      steady();

      index.setStatus(indexWith(paused: true, smart: const SmartSearch(step: SmartStep.working, bytesDone: SmartSearch.downloadBytes, done: 8200, waiting: 4200)));
      await _wait(tester, 5);
      expect(_shown('Paused. Messages and docs gone through so far: 8,200 of 12,400'), findsOneWidget);
      expect(_shown('Go on'), findsOneWidget);
      steady();

      index.setStatus(indexWith(smart: const SmartSearch(step: SmartStep.ready, bytesDone: SmartSearch.downloadBytes, done: 12400)));
      await _wait(tester, 5);
      expect(_shown('Smart search is on'), findsOneWidget);
      expect(_shown('Everything is ready. It runs on this Mac, and nothing is sent anywhere.'), findsOneWidget);
      steady();

      // Turning it off asks first and says the download is deleted.
      await _tap(tester, 'Turn off');
      expect(find.text('Turn off smart search?'), findsOneWidget);
      expect(find.textContaining('The download of 479 MB is deleted from this Mac.'), findsOneWidget);
      await _tap(tester, 'Cancel');
      expect(index.asked, ['smart on']);
      await _tap(tester, 'Turn off');
      await _tap(tester, 'Turn off smart search');
      expect(index.asked, ['smart on', 'smart off']);
      expect(_shown('Smart search'), findsOneWidget);
      expect(_shown(cost), findsOneWidget);
      expect(_shown('Turn on'), findsOneWidget);
      expect(find.text('Smart search is off. The download was deleted.'), findsOneWidget);
      steady();
      await _close(tester);
    });

    testWidgets('smart search that stopped says why in plain words and can be tried again', (tester) async {
      final app = await _open(
        tester,
        status: indexWith(smart: const SmartSearch(step: SmartStep.failed, bytesDone: 212 * 1024 * 1024, problem: 'The download stopped. Check your connection.')),
        more: _settingsSetup,
      );
      final index = indexOf(app);
      await _settings(tester, app);
      expect(_shown('Smart search stopped'), findsOneWidget);
      expect(_shown('The download stopped. Check your connection.'), findsOneWidget);
      expect(_shown('Search still finds things by their words.'), findsOneWidget);
      expect(_shown('Turn off'), findsOneWidget);
      expect(_shown('Try again'), findsOneWidget);
      final card = _card(tester, smart: true);
      final button = tester.getRect(find.byType(SteadyButton).last);

      // It goes on where it stopped, and nothing moved under the click.
      await _tap(tester, 'Try again');
      expect(index.asked, ['smart on']);
      expect(_shown('Downloading: 212 of 479 MB'), findsOneWidget);
      expect(_shown('Try again'), findsNothing);
      expect(_shown('The download stopped. Check your connection.'), findsNothing);
      expect(_card(tester, smart: true), card);
      expect(tester.getRect(find.byType(SteadyButton).last), button);
      await _close(tester);
    });

    testWidgets('Pause holds a download too, and the card says so without moving', (tester) async {
      final app = await _open(tester, status: indexWith(smart: const SmartSearch(step: SmartStep.downloading, bytesDone: 212 * 1024 * 1024)), more: _settingsSetup);
      final index = indexOf(app);
      await _settings(tester, app);
      expect(_shown('All old messages are read. New ones are added as they come.'), findsOneWidget);
      final card = _card(tester, smart: false);
      final button = tester.getRect(find.byType(SteadyButton).first);

      await _tap(tester, 'Pause');
      expect(index.asked, ['pause']);
      expect(_shown('Paused. New messages and docs wait until you let it go on.'), findsOneWidget);
      expect(_shown('Paused. Downloaded so far: 212 of 479 MB'), findsOneWidget);
      expect(_card(tester, smart: false), card);
      expect(tester.getRect(find.byType(SteadyButton).first), button);

      // With nothing running there is nothing to pause.
      index.setStatus(indexWith());
      await _wait(tester, 5);
      await _tap(tester, 'Pause');
      expect(index.asked, ['pause']);
      await _close(tester);
    });

    testWidgets('when a button cannot do its work, a toast says so', (tester) async {
      final app = await _open(
        tester,
        index: false,
        more: [
          ..._settingsSetup,
          searchIndexProvider.overrideWith((ref) {
            final index = _StuckIndex(chats: ref.watch(chatRepositoryProvider), docs: ref.watch(docsRepositoryProvider), status: indexWith(chatsDone: 14));
            ref.onDispose(index.dispose);
            return index;
          }),
        ],
      );
      await _settings(tester, app);
      await _tap(tester, 'Pause');
      expect(find.text('That did not work. Try again.'), findsOneWidget);
      expect(find.text('Reading old messages: 14 of 20 chats'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('a build with no index has no Search part in Settings', (tester) async {
      final app = await _open(tester, index: false, more: _settingsSetup);
      app.read(settingsOpenProvider.notifier).set(true);
      await _wait(tester, 8);
      expect(find.text('AI and voice'), findsOneWidget);
      expect(find.text('Search'), findsNothing);
      expect(find.text('Smart search'), findsNothing);
      expect(find.byType(ToastHost), findsOneWidget);
      await _close(tester);
    });
  });
}

/// An index whose background work cannot be paused.
class _StuckIndex extends DemoSearchIndex {
  _StuckIndex({required super.chats, required super.docs, super.status});

  @override
  Future<void> setPaused(bool paused) async => throw StateError('stuck');
}
