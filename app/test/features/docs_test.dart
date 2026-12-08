import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/contacts/people.dart';
import 'package:wren/features/docs/doc_editor.dart';
import 'package:wren/features/docs/docs_models.dart';
import 'package:wren/features/docs/docs_repository.dart';
import 'package:wren/features/docs/docs_screen.dart';
import 'package:wren/features/docs/docs_seed.dart';
import 'package:wren/features/docs/docs_state.dart';
import 'package:wren/features/docs/editor_blocks.dart';
import 'package:wren/features/docs/editor_menus.dart';
import 'package:wren/main.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/controls.dart';
import 'package:wren/widgets/pressable.dart';
import 'package:wren/widgets/surfaces.dart';

final _now = DateTime(2026, 12, 9, 10, 42);

MemoryRecordStore _store() {
  final store = MemoryRecordStore(me: 'aina', clock: () => _now.millisecondsSinceEpoch);
  seedDocsDemo(store, _now);
  return store;
}

DocsRepository _repo([MemoryRecordStore? store]) => DocsRepository(store ?? _store(), clock: () => _now);

const _big = Size(1440, 900);
const _small = Size(1080, 680);

/// Shows the Docs screen the way the app does: next to a 228px sidebar.
Future<MemoryRecordStore> _open(WidgetTester tester, {Size size = _big, List<Override> overrides = const [], MemoryRecordStore? store}) async {
  store ??= _store();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        clockProvider.overrideWithValue(() => _now),
        docsStoreProvider.overrideWithValue(store),
        ...overrides,
      ],
      child: const WrenApp(
        home: Scaffold(
          body: WindowGround(
            child: Row(children: [SizedBox(width: 228), Expanded(child: DocsScreen())]),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
  return store;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 2));
}

EditorState _editor(WidgetTester tester) => tester.state<DocEditorState>(find.byType(DocEditor)).editorState!;

Future<void> _caret(WidgetTester tester, List<int> path, int offset) async {
  _editor(tester).updateSelectionWithReason(Selection.collapsed(Position(path: path, offset: offset)), reason: SelectionUpdateReason.uiEvent);
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _pick(WidgetTester tester, List<int> path, int from, int to) async {
  _editor(tester).updateSelectionWithReason(Selection.single(path: path, startOffset: from, endOffset: to), reason: SelectionUpdateReason.uiEvent);
  await tester.pump(const Duration(milliseconds: 400));
}

/// Types like a person would: one key at a time through the text input.
Future<void> _type(WidgetTester tester, String text) async {
  final es = _editor(tester);
  final input = tester.state<KeyboardServiceWidgetState>(find.byType(KeyboardServiceWidget)).textInputService;
  for (final ch in text.split('')) {
    final s = es.selection!;
    final plain = es.getNodeAtPath(s.end.path)!.delta!.toPlainText();
    await input.apply([
      TextEditingDeltaInsertion(
        oldText: ' $plain',
        textInserted: ch,
        insertionOffset: s.startIndex + 1,
        selection: TextSelection.collapsed(offset: s.startIndex + 2),
        composing: TextRange.empty,
      ),
    ]);
    await tester.pump(const Duration(milliseconds: 20));
  }
}

String _blockText(WidgetTester tester, int index) => _editor(tester).document.root.children[index].delta!.toPlainText();

Future<Map<String, dynamic>> _body(MemoryRecordStore store, String id) async =>
    (await store.list(DocKinds.body)).firstWhere((r) => r.id == id).data;

void main() {
  group('docs data', () {
    test('the sample docs are the ones on the design board', () async {
      final docs = await _repo().docs();
      expect(docs.map((d) => d.title), [
        'Pricing page',
        'Launch plan',
        'Weekly sync notes',
        'Brand words',
        'Icon set, round 2',
        'Hiring a designer',
        'Goals for next quarter',
      ]);
      expect(docs.where((d) => d.pinned).map((d) => d.title), ['Pricing page', 'Launch plan']);
      expect(docs.firstWhere((d) => d.id == 'brand-words').preview, 'Plain words. Short lines. No hype.');
      expect(docs.first.label, 'Draft 3');
      expect(docs.first.people, ['mei', 'ravi', 'aina']);
    });

    test('time words match the board', () {
      expect(docTimeLabel(_now.subtract(const Duration(minutes: 4)), _now), '10:38');
      expect(docTimeLabel(DateTime(2026, 12, 8, 16), _now), 'Tue');
      expect(docTimeLabel(DateTime(2026, 12, 3, 14), _now), '3 Dec');
      expect(docTimeLabel(DateTime(2026, 11, 28, 9), _now), '28 Nov');
      expect(agoLabel(_now.subtract(const Duration(minutes: 4)), _now), '4 min ago');
      expect(agoLabel(DateTime(2026, 12, 8, 16), _now), 'yesterday');
    });

    test('search looks in names and first words', () async {
      final docs = await _repo().docs();
      expect(DocsRepository.search(docs, 'plan').map((d) => d.id), containsAll(['pricing', 'launch-plan']));
      expect(DocsRepository.search(docs, 'hype').single.id, 'brand-words');
      expect(DocsRepository.search(docs, 'goals quarter').single.id, 'goals');
      expect(DocsRepository.search(docs, 'zebra'), isEmpty);
      expect(DocsRepository.search(docs, '  ').length, docs.length);
    });

    test('create, rename, pin, move to a folder, delete', () async {
      final store = _store();
      final repo = _repo(store);
      final made = await repo.createDoc(title: 'Notes');
      expect((await repo.docs()).length, 8);
      expect(await repo.bodyJson(made.id), isNotNull);

      await repo.renameDoc(made.id, 'Launch notes', label: 'Draft 1');
      await repo.setPinned(made.id, true);
      final folder = await repo.createFolder('Launch');
      await repo.moveDoc(made.id, folder.id);
      var doc = (await repo.doc(made.id))!;
      expect([doc.title, doc.label, doc.pinned, doc.folderId], ['Launch notes', 'Draft 1', true, folder.id]);

      await repo.renameFolder(folder.id, 'Launch week');
      expect((await repo.watchFolders().first).single.name, 'Launch week');
      await repo.deleteFolder(folder.id);
      doc = (await repo.doc(made.id))!;
      expect(doc.folderId, isNull, reason: 'docs stay when their folder goes');

      await repo.addComment(made.id, 'Looks good');
      await repo.deleteDoc(made.id);
      expect(await repo.doc(made.id), isNull);
      expect(await repo.bodyJson(made.id), isNull);
      expect((await store.list(DocKinds.comment)).where((r) => r.data['docId'] == made.id), isEmpty);
    });

    test('the text is stored as the editor JSON and keeps block ids', () async {
      final store = _store();
      final repo = _repo(store);
      final json = (await repo.bodyJson('pricing'))!;
      final blocks = (json['document'] as Map)['children'] as List;
      expect(blocks.map((b) => (b as Map)['id']).take(3), ['intro', 'h-plans', 'plans']);
      expect((blocks[1] as Map)['type'], 'heading');

      final document = await repo.loadBody('pricing');
      expect(document.root.children.map((n) => n.id).take(3), ['intro', 'h-plans', 'plans']);
      document.root.children.first.updateAttributes({
        'delta': (Delta()..insert('Three plans. Plain names.')).toJson(),
      });
      await repo.saveBody('pricing', document);

      final again = await repo.loadBody('pricing');
      expect(again.root.children.first.id, 'intro');
      expect(again.root.children.first.delta!.toPlainText(), 'Three plans. Plain names.');
      final doc = (await repo.doc('pricing'))!;
      expect(doc.preview, 'Three plans. Plain names.');
      expect(doc.updatedBy, 'aina');
      expect(doc.words, wordCountOf(again));
    });

    test('Markdown export has the heading, the table and the to-dos', () async {
      final md = await _repo().exportMarkdown('pricing');
      expect(md, startsWith('# Pricing page\n\n'));
      expect(md, contains('We keep three plans, and the names are plain so no one has to guess.'));
      expect(md, contains('### Plans'));
      expect(md, contains('|Plan|People|Each month|Each year|'));
      expect(md, contains(r'|Team|Up to 50|$6 a person|$72 a person|'));
      expect(md, contains('- [x] The numbers match the sheet'));
      expect(md, contains('- [ ] Ship on Thursday'));

      final brand = await _repo().exportMarkdown('brand-words');
      expect(brand, contains('> If a friend would not say it, we do not write it.'));
      expect(brand, contains('* Say what it does'));
    });

    test('comments: add, reply, resolve, open again', () async {
      final repo = _repo();
      var threads = DocThread.group(await repo.watchComments('pricing').first);
      expect(threads.length, 2);
      expect(threads[1].replies.single.text, r'Yes. The sheet says $60.');

      final root = await repo.addComment('pricing', 'Is Studio right?', quote: 'No limit', where: 'Studio, people');
      await repo.addComment('pricing', 'Yes.', parentId: root.id);
      await repo.resolveThread(root.id);
      threads = DocThread.group(await repo.watchComments('pricing').first);
      final mine = threads.firstWhere((t) => t.root.id == root.id);
      expect([mine.root.quote, mine.root.where, mine.root.resolved, mine.root.resolvedBy], ['No limit', 'Studio, people', true, 'aina']);
      expect(mine.replies.single.text, 'Yes.');

      await repo.resolveThread(root.id, resolved: false);
      expect((await repo.watchComments('pricing').first).firstWhere((c) => c.id == root.id).resolved, false);
    });
  });

  group('docs screen', () {
    for (final size in [_big, _small]) {
      testWidgets('shows the board at ${size.width.toInt()}x${size.height.toInt()} with nothing cut off', (tester) async {
        await _open(tester, size: size);
        for (final title in ['Launch plan', 'Weekly sync notes', 'Brand words', 'Icon set, round 2', 'Hiring a designer', 'Goals for next quarter']) {
          expect(find.text(title), findsOneWidget);
        }
        expect(find.text('Pinned'), findsOneWidget);
        expect(find.text('Recent'), findsOneWidget);
        expect(find.text('7 docs, all encrypted'), findsOneWidget);
        expect(find.text('Written by AI from the meeting'), findsOneWidget);
        expect(find.text('Draft 3. Mei changed it 4 min ago.'), findsOneWidget);
        expect(find.text('Saved, encrypted'), findsOneWidget);
        expect(find.textContaining('We keep three plans', findRichText: true), findsWidgets);
        expect(find.byType(DocTableBlock), findsOneWidget);
        // The page is a lazy list, so the to-dos at the end are only built
        // when the window is tall enough to show them.
        if (size == _big) expect(find.byType(DocTodoBlock), findsNWidgets(4));
        expect(_editor(tester).document.root.children.where((n) => n.type == 'todo_list').length, 4);

        // Comments are next to the page in a wide window, and float over it
        // in a small one.
        if (size == _small) {
          expect(find.text('Comments'), findsNothing);
          await tester.tap(find.byTooltip('Comments'));
          await _settle(tester);
        }
        expect(find.text('2 open'), findsOneWidget);
        expect(find.text('This line is long. Can we cut it?'), findsOneWidget);
        expect(find.text(r'Yes. The sheet says $60.'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _close(tester);
      });
    }

    testWidgets('typing in search narrows the list', (tester) async {
      await _open(tester);
      await tester.enterText(find.widgetWithText(TextField, 'Search docs'), 'hype');
      await _settle(tester);
      expect(find.text('Found'), findsOneWidget);
      expect(find.text('Brand words'), findsOneWidget);
      expect(find.text('Launch plan'), findsNothing);

      await tester.enterText(find.widgetWithText(TextField, 'Search docs'), 'zebra');
      await _settle(tester);
      expect(find.text('Nothing found'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('new doc, name it, write in it, and it is saved', (tester) async {
      final store = await _open(tester);
      await tester.tap(find.byTooltip('New doc'));
      await _settle(tester);
      expect(find.text('8 docs, all encrypted'), findsOneWidget);
      expect(find.text('Untitled'), findsWidgets);

      final title = find.descendant(of: find.byType(AppFlowyEditor), matching: find.byType(TextField));
      await tester.enterText(title, 'Launch notes');
      await _settle(tester);
      expect(find.text('Launch notes'), findsWidgets);
      final made = (await store.list(DocKinds.doc)).map((r) => Doc.fromJson(r.data)).firstWhere((d) => d.title == 'Launch notes');

      await _caret(tester, [0], 0);
      await _type(tester, 'Ship on Thursday');
      expect(find.text('Saving…'), findsOneWidget);
      await _settle(tester);
      expect(find.text('Saved, encrypted'), findsOneWidget);

      final body = await _body(store, made.id);
      expect(bodyFromJson(body).root.children.first.delta!.toPlainText(), 'Ship on Thursday');
      final doc = Doc.fromJson((await store.list(DocKinds.doc)).firstWhere((r) => r.id == made.id).data);
      expect([doc.preview, doc.words], ['Ship on Thursday', 3]);
      expect(find.text('3 words'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('typing is saved by itself and is there when the doc is opened again', (tester) async {
      final store = await _open(tester);
      final before = await _body(store, 'pricing');
      await _caret(tester, [3], 0);
      await _type(tester, 'New: ');
      await _settle(tester);

      final after = await _body(store, 'pricing');
      expect(after, isNot(equals(before)));
      final blocks = (after['document'] as Map)['children'] as List;
      expect((blocks[3] as Map)['id'], 'note', reason: 'the block keeps its id when its text changes');
      expect(bodyFromJson(after).root.children[3].delta!.toPlainText(), startsWith('New: Each year costs'));

      await tester.tap(find.text('Launch plan'));
      await _settle(tester);
      expect(_blockText(tester, 0), 'Thursday: ship. Friday: tell everyone.');
      await tester.tap(find.text('Pricing page'));
      await _settle(tester);
      expect(_blockText(tester, 3), startsWith('New: Each year costs'));
      await _close(tester);
    });

    testWidgets('leaving a doc right after typing does not lose the text', (tester) async {
      final store = await _open(tester);
      await _caret(tester, [3], 0);
      await _type(tester, 'Fast ');
      await tester.tap(find.text('Launch plan'));
      await _settle(tester);
      expect(bodyFromJson(await _body(store, 'pricing')).root.children[3].delta!.toPlainText(), startsWith('Fast Each year'));
      await _close(tester);
    });

    testWidgets('the "/" menu turns a line into a heading or a to-do', (tester) async {
      await _open(tester);
      await tester.tap(find.byTooltip('New doc'));
      await _settle(tester);

      await _caret(tester, [0], 0);
      await _type(tester, '/');
      await _settle(tester);
      expect(find.byType(SlashMenuView), findsOneWidget);
      expect(find.text('Bulleted list'), findsOneWidget);
      await _type(tester, 'head');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Heading 2'), findsOneWidget);
      expect(find.text('Quote'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(find.byType(SlashMenuView), findsNothing);
      var first = _editor(tester).document.root.children.first;
      expect([first.type, first.attributes['level'], first.delta!.toPlainText()], ['heading', 2, '']);

      await _type(tester, 'Plan');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      await _type(tester, '/');
      await _settle(tester);
      await tester.tap(find.text('To-do list'));
      await _settle(tester);
      await _type(tester, 'Call Mei');
      await _settle(tester);
      final blocks = _editor(tester).document.root.children;
      expect(blocks.map((n) => n.type).take(2), ['heading', 'todo_list']);
      expect(blocks[1].delta!.toPlainText(), 'Call Mei');

      // Escape closes the menu and leaves the "/" as plain text.
      await _type(tester, ' /');
      await _settle(tester);
      expect(find.byType(SlashMenuView), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.byType(SlashMenuView), findsNothing);
      expect(_blockText(tester, 1), 'Call Mei /');
      await _close(tester);
    });

    testWidgets('the "/" menu adds a divider and a table', (tester) async {
      await _open(tester);
      await tester.tap(find.byTooltip('New doc'));
      await _settle(tester);
      await _caret(tester, [0], 0);
      await _type(tester, 'Top');
      await _type(tester, '/div');
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(_editor(tester).document.root.children.map((n) => n.type), ['paragraph', 'divider', 'paragraph']);

      await _type(tester, '/table');
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      final table = _editor(tester).document.root.children.firstWhere((n) => n.type == 'table');
      expect([table.attributes['colsLen'], table.attributes['rowsLen'], table.children.length], [3, 2, 6]);
      expect(find.byType(DocTableBlock), findsOneWidget);
      await _type(tester, 'Plan');
      expect(tableCell(table, 0, 0)!.children.first.delta!.toPlainText(), 'Plan');
      expect(tester.takeException(), isNull);
      await _close(tester);
    });

    testWidgets('the bar over picked words makes them bold, and the top bar changes the block', (tester) async {
      await _open(tester);
      await _pick(tester, [3], 0, 9);
      expect(find.byType(SelectionBar), findsOneWidget);
      expect(find.text('AI is not set up yet. You can still format, link and comment.'), findsOneWidget);

      await tester.tap(find.descendant(of: find.byType(SelectionBar), matching: find.byTooltip('Bold')));
      await _settle(tester);
      final ops = _editor(tester).document.root.children[3].delta!.toList();
      expect((ops.first as TextInsert).text, 'Each year');
      expect(ops.first.attributes?['bold'], true);

      // Note -> Heading 2 from the style button in the top bar.
      expect(find.text('Note'), findsOneWidget, reason: 'the style button names the kind of the picked block');
      await tester.tap(find.text('Note'));
      await _settle(tester);
      await tester.tap(find.text('Heading 2'));
      await _settle(tester);
      final block = _editor(tester).document.root.children[3];
      expect([block.type, block.attributes['level'], block.id], ['heading', 2, 'note']);
      expect(find.text('Heading 2'), findsOneWidget, reason: 'the style button now names the new kind');
      await _close(tester);
    });

    testWidgets('a link is added from the picked words', (tester) async {
      await _open(tester);
      await _pick(tester, [3], 0, 9);
      await tester.tap(find.descendant(of: find.byType(SelectionBar), matching: find.byTooltip('Link')));
      await _settle(tester);
      expect(find.byType(LinkBox), findsOneWidget);
      await tester.enterText(find.descendant(of: find.byType(LinkBox), matching: find.byType(TextField)), 'northstudio.example/pricing');
      await tester.tap(find.text('Add link'));
      await _settle(tester);
      expect(find.byType(LinkBox), findsNothing);
      final ops = _editor(tester).document.root.children[3].delta!.toList();
      expect(ops.first.attributes?['href'], 'https://northstudio.example/pricing');
      await _close(tester);
    });

    testWidgets('ticking a to-do changes the doc', (tester) async {
      final store = await _open(tester);
      final second = find.byType(DocTodoBlock).at(1);
      await tester.tap(find.descendant(of: second, matching: find.byType(Pressable)).first);
      await _settle(tester);
      final saved = bodyFromJson(await _body(store, 'pricing')).root.children[6];
      expect([saved.id, saved.attributes['checked'], saved.attributes[assigneeAttribute]], ['t2', true, 'aina']);
      await _close(tester);
    });

    testWidgets('comments: add one on picked words, reply, resolve and undo', (tester) async {
      final store = await _open(tester);
      await _pick(tester, [3], 0, 9);
      await tester.tap(find.widgetWithText(WButton, 'Comment'));
      await _settle(tester);
      expect(find.text('On “Each year”'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'Add a comment'), 'Say "a year" here?');
      await tester.tap(find.bySemanticsLabel('Send comment'));
      await _settle(tester);
      expect(find.text('3 open'), findsOneWidget);
      expect(find.text('Say "a year" here?'), findsOneWidget);
      final made = (await store.list(DocKinds.comment)).map((r) => DocComment.fromJson(r.data)).firstWhere((c) => c.text.startsWith('Say'));
      expect([made.quote, made.authorId, made.parentId], ['Each year', 'aina', null]);
      final marked = _editor(tester).document.root.children[3].delta!.first;
      expect(marked.attributes?[commentAttribute], made.id, reason: 'the words are marked in the doc');

      // Reply in the first thread.
      await tester.tap(find.widgetWithText(WButton, 'Reply').first);
      await _settle(tester);
      expect(find.text('Replying to Ravi Menon'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'Write a reply'), 'Cut it.');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect(find.text('Cut it.'), findsOneWidget);
      final reply = (await store.list(DocKinds.comment)).map((r) => DocComment.fromJson(r.data)).firstWhere((c) => c.text == 'Cut it.');
      expect(reply.parentId, 'c-long-line');

      // Resolve, then undo.
      await tester.tap(find.widgetWithText(WButton, 'Resolve').first);
      await _settle(tester);
      expect(find.text('Resolved by you'), findsOneWidget);
      expect(find.text('2 open'), findsOneWidget);
      await tester.tap(find.widgetWithText(WButton, 'Undo'));
      await _settle(tester);
      expect(find.text('Resolved by you'), findsNothing);
      expect(find.text('3 open'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('rename, move to a new folder and delete from the row menu', (tester) async {
      final store = await _open(tester);
      Future<void> menu(String title, String item) async {
        await tester.tap(find.text(title), buttons: kSecondaryButton);
        await _settle(tester);
        await tester.tap(find.text(item));
        await _settle(tester);
      }

      await menu('Brand words', 'Rename…');
      await tester.enterText(find.widgetWithText(TextField, 'Untitled').last, 'Brand voice');
      await tester.tap(find.widgetWithText(WButton, 'Save'));
      await _settle(tester);
      expect(find.text('Brand voice'), findsOneWidget);
      expect(find.text('Brand words'), findsNothing);

      await menu('Brand voice', 'Move to a new folder…');
      await tester.enterText(find.widgetWithText(TextField, 'Like "Launch"'), 'Brand');
      await tester.tap(find.widgetWithText(WButton, 'Make folder'));
      await _settle(tester);
      expect(find.text('Brand'), findsOneWidget);
      final folder = (await store.list(DocKinds.folder)).single;
      expect((await store.list(docPrefKind)).firstWhere((r) => r.id == 'brand-words').data['folderId'], folder.id, reason: 'where I put a doc is kept as my own choice');

      await menu('Brand voice', 'Take out of the folder');
      expect(find.text('No docs in this folder'), findsOneWidget);

      await menu('Goals for next quarter', 'Delete…');
      await tester.tap(find.widgetWithText(WButton, 'Delete'));
      await _settle(tester);
      expect(find.text('Goals for next quarter'), findsNothing);
      expect(find.text('6 docs, all encrypted'), findsOneWidget);
      expect((await store.list(DocKinds.body)).any((r) => r.id == 'goals'), false);
      await _close(tester);
    });

    testWidgets('export writes Markdown through the save dialog', (tester) async {
      String? name, text;
      await _open(
        tester,
        overrides: [
          docFileSaverProvider.overrideWithValue((n, t) async {
            name = n;
            text = t;
            return '/tmp/$n';
          }),
        ],
      );
      await tester.tap(find.widgetWithText(WButton, 'Share'));
      await _settle(tester);
      expect(find.text('Sharing needs your team\'s server'), findsOneWidget, reason: 'sample data has no server to share through, so it says so');
      await tester.tap(find.text('Export as Markdown…'));
      await _settle(tester);
      expect(name, 'Pricing page.md');
      expect(text, startsWith('# Pricing page'));
      expect(text, contains('- [x] The numbers match the sheet'));
      expect(find.text('Saved as Pricing page.md'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await _close(tester);
    });

    testWidgets('people in the doc come from the presence provider, and none are made up', (tester) async {
      await _open(tester);
      expect(find.text('Mei and Ravi are in this doc'), findsNothing);
      expect(_editor(tester).remoteSelections.value, isEmpty);
      await _close(tester);

      final mei = sampleTeam.firstWhere((p) => p.id == 'mei'), ravi = sampleTeam.firstWhere((p) => p.id == 'ravi');
      await _open(
        tester,
        overrides: [
          docPresenceProvider.overrideWith(
            (ref, id) => Stream.value(
              id != 'pricing'
                  ? const <DocPresence>[]
                  : [DocPresence(person: mei, path: const [0], start: 18), DocPresence(person: ravi, path: const [3], start: 4, end: 9)],
            ),
          ),
        ],
      );
      expect(find.text('Mei and Ravi are in this doc'), findsOneWidget);
      expect(_editor(tester).remoteSelections.value.map((r) => r.id), ['mei', 'ravi']);
      await _close(tester);
    });
    testWidgets('clicking in the text, in a table cell and in the title puts the cursor there', (tester) async {
      await _open(tester);
      final es = _editor(tester);
      final note = es.document.root.children[3];
      await tester.tapAt(note.rect.topLeft + const Offset(3, 14));
      await tester.pump(const Duration(milliseconds: 100));
      expect(es.selection?.start.path, [3]);
      await _type(tester, 'A');
      expect(_blockText(tester, 3), startsWith('AEach year'));

      // Wait, so the next click is not read as a double click.
      await tester.pump(const Duration(milliseconds: 800));
      final table = es.document.root.children[2];
      final cell = tableCell(table, 1, 2)!.children.first;
      await tester.tapAt(cell.rect.topLeft + const Offset(2, 16));
      await tester.pump(const Duration(milliseconds: 100));
      expect(es.selection?.start.path, cell.path);
      await _type(tester, 'X');
      expect(cell.delta!.toPlainText(), 'XUp to 50');

      final title = find.descendant(of: find.byType(AppFlowyEditor), matching: find.byType(TextField));
      await tester.tap(title);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<TextField>(title).focusNode!.hasFocus, true);
      await _settle(tester);
      await _close(tester);
    });

    testWidgets('Mac keys and Markdown-style typing work', (tester) async {
      await _open(tester);
      await _pick(tester, [3], 0, 9);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump(const Duration(milliseconds: 100));
      final first = _editor(tester).document.root.children[3].delta!.first;
      expect([first.attributes?['bold'], first.attributes?['italic']], [true, true]);

      await tester.tap(find.byTooltip('New doc'));
      await _settle(tester);
      await _caret(tester, [0], 0);
      await _type(tester, '- Milk\nTea');
      await _settle(tester);
      final blocks = _editor(tester).document.root.children;
      expect(blocks.map((n) => n.type), ['bulleted_list', 'bulleted_list']);
      expect(blocks.map((n) => n.delta!.toPlainText()), ['Milk', 'Tea']);
      await _close(tester);
    });

    testWidgets('a to-do can be given to someone, and a table can grow', (tester) async {
      await _open(tester);
      final es = _editor(tester);
      await tester.tap(find.descendant(of: find.byType(DocTodoBlock).at(1), matching: find.text('AR')));
      await _settle(tester);
      await tester.tap(find.text('Ravi Menon').last);
      await _settle(tester);
      expect(es.document.root.children[6].attributes[assigneeAttribute], 'ravi');

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byType(DocTableBlock)));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.descendant(of: find.byType(DocTableBlock), matching: find.byIcon(LucideIcons.ellipsis)));
      await _settle(tester);
      await tester.tap(find.text('Add a row'));
      await _settle(tester);
      final table = es.document.root.children[2];
      expect([table.attributes['rowsLen'], table.children.length], [5, 20]);
      expect(tester.takeException(), isNull);
      await _close(tester);
    });

    testWidgets('with AI and a voice plugged in, the AI and listen controls work', (tester) async {
      final voice = _FakeVoice();
      await _open(tester, overrides: [docAiProvider.overrideWithValue(_FakeAi()), docVoiceProvider.overrideWithValue(voice)]);
      await _pick(tester, [3], 0, 39);
      expect(find.text('AI is not set up yet. You can still format, link and comment.'), findsNothing);
      await tester.tap(find.widgetWithText(WButton, 'Shorter'));
      await _settle(tester);
      expect(_blockText(tester, 3), 'Short. Two months are free.');

      await tester.tap(find.text('Sum up comments'));
      await _settle(tester);
      expect(find.text('3 comments, all about price.'), findsOneWidget);

      await tester.tap(find.widgetWithText(WButton, 'Fix with AI'));
      await _settle(tester);
      expect(_blockText(tester, 0), contains('guess. Fixed., and the only thing'));

      await tester.tap(find.descendant(of: find.byType(ListenBar), matching: find.byType(Pressable)));
      await tester.pump(const Duration(milliseconds: 100));
      expect(voice.asked.single, startsWith('pricing:We keep three plans'));
      expect(find.text('Voice from the test'), findsOneWidget);
      await _close(tester);
    });

    testWidgets('the thread under the cursor is known, so the panel can mark it', (tester) async {
      await _open(tester);
      final scope = ProviderScope.containerOf(tester.element(find.byType(DocsScreen)));
      expect(scope.read(docActiveThreadsProvider).$2, isEmpty);
      await _pick(tester, [0], 75, 80);
      expect(scope.read(docActiveThreadsProvider).$1, 'pricing');
      expect(scope.read(docActiveThreadsProvider).$2, {'c-long-line'});
      await _caret(tester, [3], 0);
      expect(scope.read(docActiveThreadsProvider).$2, isEmpty);
      await _close(tester);
    });

    testWidgets('without AI or a voice those controls are off and say why', (tester) async {
      await _open(tester);
      expect(find.text('No voice is set up yet'), findsOneWidget);
      expect(find.text('AI is not set up yet.'), findsOneWidget);
      final before = _blockText(tester, 0);
      await tester.tap(find.widgetWithText(WButton, 'Fix with AI'), warnIfMissed: false);
      await tester.tap(find.text('Sum up comments'), warnIfMissed: false);
      await _settle(tester);
      expect(_blockText(tester, 0), before);
      await _close(tester);
    });
  });
}

class _FakeAi implements DocAi {
  @override
  String get modelLabel => 'Test model';
  @override
  Future<String> rewrite(String text, String ask) async => ask == DocAi.shorter ? 'Short.' : 'Fixed.';
  @override
  Future<String> sumUp(Doc doc, List<DocComment> comments) async => '${comments.length} comments, all about price.';
}

class _FakeVoice implements DocVoice {
  final asked = <String>[];
  @override
  String get label => 'Voice from the test';
  @override
  final ValueNotifier<DocVoiceState> state = ValueNotifier(const DocVoiceState());
  @override
  Future<void> speak(String text) async => asked.add('say:$text');
  @override
  Future<void> toggle(String docId, String text) async {
    asked.add('$docId:$text');
    state.value = DocVoiceState(docId: docId, playing: true, length: const Duration(seconds: 84));
  }
}
