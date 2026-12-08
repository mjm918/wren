// Screenshots of the Docs screen. Run with:
//   WREN_SHOTS=/some/folder flutter test test/shots/docs_shots_test.dart
import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/data/record_store.dart';
import 'package:wren/features/contacts/people.dart';
import 'package:wren/features/docs/doc_editor.dart';
import 'package:wren/features/docs/docs_models.dart';
import 'package:wren/features/docs/docs_repository.dart';
import 'package:wren/features/docs/docs_screen.dart';
import 'package:wren/features/docs/docs_seed.dart';
import 'package:wren/features/docs/docs_state.dart';
import 'package:wren/features/docs/editor_menus.dart';
import 'package:wren/widgets/controls.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

import 'shot_helper.dart';

final _now = DateTime(2026, 12, 9, 10, 42);
final List<Override> _clock = [clockProvider.overrideWithValue(() => _now)];

Person _p(String id) => sampleTeam.firstWhere((p) => p.id == id);

/// Stand-ins for the parts that are built elsewhere, so a picture can be
/// compared 1:1 with the design board. Only tests use these.
class _BoardVoice implements DocVoice {
  @override
  String get label => 'Voice by ElevenLabs';
  @override
  final ValueNotifier<DocVoiceState> state = ValueNotifier(
    const DocVoiceState(docId: 'pricing', position: Duration(seconds: 18), length: Duration(seconds: 84)),
  );
  @override
  Future<void> speak(String text) async {}
  @override
  Future<void> toggle(String docId, String text) async {}
}

class _BoardAi implements DocAi {
  @override
  String get modelLabel => 'Llama 3.2, on this Mac';
  @override
  Future<String> rewrite(String text, String ask) async => text;
  @override
  Future<String> sumUp(Doc doc, List<DocComment> comments) async => '';
}

final List<Override> _wired = [
  ..._clock,
  docAiProvider.overrideWithValue(_BoardAi()),
  docVoiceProvider.overrideWithValue(_BoardVoice()),
  shareDocHookProvider.overrideWithValue((doc) async {}),
  docPresenceProvider.overrideWith(
    (ref, docId) => Stream.value(
      docId != 'pricing'
          ? const <DocPresence>[]
          : [
              DocPresence(person: _p('mei'), path: const [0], start: 18),
              DocPresence(person: _p('ravi'), path: const [2, 14, 0], start: 12),
            ],
    ),
  ),
];

EditorState _editor(WidgetTester tester) => tester.state<DocEditorState>(find.byType(DocEditor)).editorState!;

Future<void> _pick(WidgetTester tester, Selection selection) async {
  _editor(tester).updateSelectionWithReason(selection, reason: SelectionUpdateReason.uiEvent);
  await tester.pump(const Duration(milliseconds: 400));
}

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

Future<void> _wait(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The sample docs plus one doc that shows every kind of block and text
/// style, and one folder.
Future<List<Override>> _kit({bool folder = false}) async {
  final store = MemoryRecordStore(me: 'aina', clock: () => _now.millisecondsSinceEpoch);
  seedDocsDemo(store, _now);
  final document = Document(
    root: pageNode(
      children: [
        paragraphNode(
          delta: Delta()
            ..insert('Text can be ')
            ..insert('bold', attributes: {'bold': true})
            ..insert(', ')
            ..insert('italic', attributes: {'italic': true})
            ..insert(', ')
            ..insert('underlined', attributes: {'underline': true})
            ..insert(', ')
            ..insert('struck out', attributes: {'strikethrough': true})
            ..insert(', ')
            ..insert('code', attributes: {'code': true})
            ..insert(' or ')
            ..insert('a link', attributes: {'href': 'https://northstudio.example'})
            ..insert('.'),
        ),
        headingNode(level: 1, text: 'Heading 1'),
        headingNode(level: 2, text: 'Heading 2'),
        headingNode(level: 3, text: 'Heading 3'),
        bulletedListNode(text: 'A list'),
        bulletedListNode(text: 'With two lines'),
        numberedListNode(delta: Delta()..insert('First step')),
        numberedListNode(delta: Delta()..insert('Second step')),
        todoListNode(checked: true, text: 'Done already', attributes: {assigneeAttribute: 'mei'}),
        todoListNode(checked: false, text: 'Still to do'),
        quoteNode(delta: Delta()..insert('If a friend would not say it, we do not write it.')),
        dividerNode(),
        paragraphNode(),
      ],
    ),
  );
  final at = _now.subtract(const Duration(minutes: 1));
  store.seed(DocKinds.body, [
    {'id': 'kit', ...bodyToJson(document)},
  ]);
  store.seed(DocKinds.doc, [
    Doc(id: 'kit', title: 'Everything a doc can hold', createdAt: at, updatedAt: at, updatedBy: 'aina', people: const ['aina'], preview: previewOf(document), words: wordCountOf(document)).toJson(),
  ]);
  if (folder) {
    final repo = DocsRepository(store, clock: () => _now);
    final launch = await repo.createFolder('Launch');
    await repo.moveDoc('goals', launch.id);
    await repo.moveDoc('icon-set', launch.id);
    await repo.createFolder('Hiring');
  }
  return [..._clock, docsStoreProvider.overrideWithValue(store), selectedDocProvider.overrideWith(() => Val<String?>(folder ? null : 'kit'))];
}

void main() {
  shotGroup(() {
    testWidgets('docs dark', (tester) async {
      await shotScreen(tester, 'docs-dark', dark: true, section: Section.docs, overrides: _clock, screen: const DocsScreen());
    });

    testWidgets('docs light', (tester) async {
      await shotScreen(tester, 'docs-light', dark: false, section: Section.docs, overrides: _clock, screen: const DocsScreen());
    });

    testWidgets('docs small dark', (tester) async {
      await shotScreen(
        tester,
        'docs-small-dark',
        dark: true,
        section: Section.docs,
        overrides: _clock,
        size: const Size(1080, 680),
        screen: const DocsScreen(),
      );
    });

    for (final dark in [true, false]) {
      testWidgets('docs wired like the board ${dark ? 'dark' : 'light'}', (tester) async {
        await shotScreen(
          tester,
          'docs-wired-${dark ? 'dark' : 'light'}',
          dark: dark,
          section: Section.docs,
          overrides: _wired,
          screen: const DocsScreen(),
          act: (tester) => _pick(tester, Selection.single(path: [0], startOffset: 69, endOffset: 201)),
        );
      });
    }
    for (final dark in [true, false]) {
      testWidgets('every block and text style ${dark ? 'dark' : 'light'}', (tester) async {
        await shotScreen(tester, 'docs-format-${dark ? 'dark' : 'light'}', dark: dark, section: Section.docs, overrides: await _kit(), screen: const DocsScreen());
      });
    }

    testWidgets('slash menu', (tester) async {
      await shotScreen(
        tester,
        'docs-slash-dark',
        dark: true,
        section: Section.docs,
        overrides: await _kit(),
        screen: const DocsScreen(),
        act: (tester) async {
          _editor(tester).updateSelectionWithReason(Selection.collapsed(Position(path: [12])), reason: SelectionUpdateReason.uiEvent);
          await tester.pump(const Duration(milliseconds: 100));
          await _type(tester, '/');
          await _wait(tester);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        },
      );
    });

    testWidgets('bar over picked words, nothing wired', (tester) async {
      await shotScreen(
        tester,
        'docs-toolbar-dark',
        dark: true,
        section: Section.docs,
        overrides: _clock,
        screen: const DocsScreen(),
        act: (tester) => _pick(tester, Selection.single(path: [3], startOffset: 0, endOffset: 39)),
      );
    });

    testWidgets('link box', (tester) async {
      await shotScreen(
        tester,
        'docs-link-light',
        dark: false,
        section: Section.docs,
        overrides: await _kit(),
        screen: const DocsScreen(),
        act: (tester) async {
          await _pick(tester, Selection.single(path: [0], startOffset: 58, endOffset: 64));
          await tester.tap(find.descendant(of: find.byType(SelectionBar), matching: find.byTooltip('Link')));
          await _wait(tester);
        },
      );
    });

    testWidgets('comments: one resolved, one being written', (tester) async {
      await shotScreen(
        tester,
        'docs-comments-dark',
        dark: true,
        section: Section.docs,
        overrides: _clock,
        screen: const DocsScreen(),
        act: (tester) async {
          await tester.tap(find.widgetWithText(WButton, 'Resolve'));
          await _wait(tester);
          await _pick(tester, Selection.single(path: [3], startOffset: 0, endOffset: 39));
          await tester.tap(find.widgetWithText(WButton, 'Comment'));
          await _wait(tester);
          await tester.enterText(find.widgetWithText(TextField, 'Add a comment'), 'Say this on the page too?');
        },
      );
    });

    testWidgets('folders and the row menu', (tester) async {
      await shotScreen(
        tester,
        'docs-folder-dark',
        dark: true,
        section: Section.docs,
        overrides: await _kit(folder: true),
        screen: const DocsScreen(),
        act: (tester) async {
          await tester.tap(find.text('Brand words'), buttons: kSecondaryButton);
          await _wait(tester);
        },
      );
    });

    testWidgets('small window with comments over the page', (tester) async {
      await shotScreen(
        tester,
        'docs-small-comments-dark',
        dark: true,
        section: Section.docs,
        overrides: _clock,
        size: const Size(1080, 680),
        screen: const DocsScreen(),
        act: (tester) async {
          await tester.tap(find.byTooltip('Comments'));
          await _wait(tester);
        },
      );
    });
  });
}
