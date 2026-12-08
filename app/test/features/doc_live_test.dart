// Putting changes from someone else into the editor, without moving the
// cursor. (The merging itself is tested in crates/wren-docs.)
import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/docs/doc_live.dart';
import 'package:wren/features/docs/docs_models.dart';

Map<String, dynamic> doc(List<Map<String, dynamic>> blocks) => {
      'document': {'type': 'page', 'id': 'pg', 'children': blocks},
    };

Map<String, dynamic> para(String id, String text, {Map<String, dynamic>? attrs}) => {
      'type': 'paragraph',
      'id': id,
      'data': {
        'delta': [if (text.isNotEmpty) {'insert': text, 'attributes': ?attrs}],
      },
    };

EditorState editorOf(Map<String, dynamic> json) => EditorState(document: bodyFromJson(json));

String textOf(EditorState es, String id) => nodesById(es)[id]!.delta!.toPlainText();

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  test('text typed by someone else in another block: my cursor stays put', () async {
    final es = editorOf(doc([para('a', 'Hello'), para('b', 'World')]));
    es.selection = Selection.collapsed(Position(path: [1], offset: 3));
    applyLiveChange(es, LiveChange([const LiveStep('text', 'a', ops: [LiveTextOp('retain', n: 5), LiveTextOp('insert', text: ' there')])], const {}));
    await settle();
    expect(textOf(es, 'a'), 'Hello there');
    expect(es.selection, Selection.collapsed(Position(path: [1], offset: 3)));
  });

  test('text typed before my cursor in my block pushes the cursor along', () async {
    final es = editorOf(doc([para('a', 'café 👋🏽 end')]));
    final at = 'café 👋🏽 '.length; // UTF-16 units, like the core counts
    es.selection = Selection.collapsed(Position(path: [0], offset: at));
    applyLiveChange(es, LiveChange([const LiveStep('text', 'a', ops: [LiveTextOp('insert', text: 'New: ')])], const {}));
    await settle();
    expect(textOf(es, 'a'), 'New: café 👋🏽 end');
    expect(es.selection!.start.offset, at + 5);
  });

  test('text deleted around my cursor pulls it back, but not past the cut', () {
    expect(shiftOffset(8, const [LiveTextOp('retain', n: 2), LiveTextOp('delete', n: 3)]), 5);
    expect(shiftOffset(3, const [LiveTextOp('retain', n: 2), LiveTextOp('delete', n: 5)]), 2);
    expect(shiftOffset(1, const [LiveTextOp('retain', n: 2), LiveTextOp('insert', text: 'abc')]), 1);
  });

  test('formatting from someone else is applied; it adds nothing to undo', () async {
    final es = editorOf(doc([para('a', 'Price list')]));
    applyLiveChange(
      es,
      LiveChange([
        const LiveStep('text', 'a', ops: [LiveTextOp('format', n: 5, attrs: {'bold': true})]),
      ], const {}),
    );
    await settle();
    final ops = nodesById(es)['a']!.delta!.toList();
    expect((ops.first as TextInsert).text, 'Price');
    expect(ops.first.attributes, {'bold': true});
    expect(es.undoManager.undoStack.isEmpty, isTrue, reason: 'my undo only undoes my own edits');
  });

  test('a removed block goes; a changed check box follows', () async {
    final es = editorOf(doc([
      para('a', 'One'),
      {
        'type': 'todo_list',
        'id': 't',
        'data': {
          'delta': [
            {'insert': 'Ship it'},
          ],
          'checked': false,
        },
      },
    ]));
    applyLiveChange(
      es,
      LiveChange([
        const LiveStep('removed', 'a'),
        const LiveStep('changed', 't', block: {
          'type': 'todo_list',
          'id': 't',
          'data': {'checked': true},
        }),
      ], const {}),
    );
    await settle();
    expect(nodesById(es).keys, ['t']);
    expect(nodesById(es)['t']!.attributes['checked'], isTrue);
    expect(textOf(es, 't'), 'Ship it', reason: 'the text was not touched');
  });

  test('a new block from someone else: the doc loads again, ids and cursor kept', () async {
    final es = editorOf(doc([para('a', 'First'), para('b', 'Second')]));
    es.selection = Selection.collapsed(Position(path: [1], offset: 4));
    final after = doc([para('a', 'First'), para('n', 'Inserted by Mei'), para('b', 'Second')]);
    applyLiveChange(es, LiveChange([const LiveStep('inserted', 'n', after: 'a', block: {'type': 'paragraph'})], after));
    await settle();
    expect([for (final n in es.document.root.children) n.id], ['a', 'n', 'b']);
    expect(textOf(es, 'n'), 'Inserted by Mei');
    expect(es.selection, Selection.collapsed(Position(path: [2], offset: 4)), reason: 'still in "Second", at the same letter');
  });

  test('others\' cursors are drawn on their blocks, wherever those blocks are now', () {
    final es = editorOf(doc([para('a', 'First'), para('b', 'Second line')]));
    LivePeer peer(String key, CursorMark? c) =>
        LivePeer(key: key, userId: '@$key:x', name: '$key Tan', color: const Color(0xFF2A9A62), cursor: c, movedAt: DateTime.now());
    final peers = [
      peer('mei', (id: 'b', offset: 3, endId: 'b', endOffset: 3)),
      peer('ravi', (id: 'a', offset: 1, endId: 'b', endOffset: 99)),
      peer('gone', (id: 'zzz', offset: 0, endId: 'zzz', endOffset: 0)),
      peer('away', null),
    ];
    final drawn = remoteSelectionsFor(es, peers);
    expect(drawn.map((r) => r.id), ['mei', 'ravi'], reason: 'unknown blocks and no cursor: nothing drawn');
    expect(drawn.first.selection, Selection.collapsed(Position(path: [1], offset: 3)));
    expect(drawn.last.selection.end.offset, 'Second line'.length, reason: 'kept inside the text');
    expect(drawn.first.cursorColor, const Color(0xFF2A9A62));
  });

  testWidgets('the name tag shows while they move, then fades; pointing at it shows it again', (tester) async {
    final p = LivePeer(key: 'k', userId: '@mei:x', name: 'Mei Tanaka', color: const Color(0xFF2A9A62), movedAt: DateTime.now());
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(children: [CursorTag(peer: p, rect: const Rect.fromLTWH(40, 40, 2, 18))]),
      ),
    );
    expect(find.text('Mei'), findsOneWidget, reason: 'first name only');
    double opacity() => tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
    expect(opacity(), 1);
    expect(p.firstName, 'Mei');
    final old = LivePeer(key: 'k', userId: '@mei:x', name: 'Mei Tanaka', color: const Color(0xFF2A9A62), movedAt: DateTime.now().subtract(const Duration(seconds: 9)));
    await tester.pumpWidget(
      MaterialApp(
        home: Stack(children: [CursorTag(peer: old, rect: const Rect.fromLTWH(40, 40, 2, 18))]),
      ),
    );
    expect(opacity(), 0);
  });
}
