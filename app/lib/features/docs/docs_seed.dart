import 'package:appflowy_editor/appflowy_editor.dart';

import '../../data/record_store.dart';
import 'docs_models.dart';
import 'docs_repository.dart';

/// A table block in the editor's own shape: cells in column order, each
/// with one paragraph. A cell is a [String] or a ready [Delta].
Node tableOf(List<List<Object>> rows, {String? id}) {
  final rowsLen = rows.length;
  final colsLen = rows.isEmpty ? 0 : rows.first.length;
  final table = Node(
    type: TableBlockKeys.type,
    id: id,
    attributes: {TableBlockKeys.colsLen: colsLen, TableBlockKeys.rowsLen: rowsLen},
  );
  for (var c = 0; c < colsLen; c++) {
    for (var r = 0; r < rowsLen; r++) {
      final cell = rows[r][c];
      table.insert(
        Node(
          type: TableCellBlockKeys.type,
          attributes: {TableCellBlockKeys.colPosition: c, TableCellBlockKeys.rowPosition: r},
          children: [paragraphNode(delta: cell is Delta ? cell : (Delta()..insert('$cell')))],
        ),
      );
    }
  }
  return table;
}

Node _todo(String id, String text, String assignee, {bool checked = false}) =>
    todoListNode(checked: checked, text: text, attributes: {assigneeAttribute: assignee})..id = id;

Map<String, dynamic> _body(String docId, List<Node> blocks) => {'id': docId, ...bodyToJson(Document(root: pageNode(children: blocks)))};

/// Fills a store with the docs from the design board. [now] is "today".
void seedDocsDemo(MemoryRecordStore store, DateTime now) {
  DateTime daysAgo(int days, int hour, int minute) => DateTime(now.year, now.month, now.day - days, hour, minute);

  final pricing = <Node>[
    paragraphNode(
      delta: Delta()
        ..insert('We keep three plans, and the names are plain so no one has to guess. ')
        ..insert('Every plan has the same features', attributes: {commentAttribute: 'c-long-line'})
        ..insert(', and the only thing that changes from one plan to the next is how many people can join the team.'),
    )..id = 'intro',
    headingNode(level: 3, text: 'Plans')..id = 'h-plans',
    tableOf(id: 'plans', [
      ['Plan', 'People', 'Each month', 'Each year'],
      ['Starter', 'Up to 5', 'Free', 'Free'],
      ['Team', 'Up to 50', r'$6 a person', Delta()..insert(r'$72 a person', attributes: {commentAttribute: 'c-yearly'})],
      ['Studio', 'No limit', r'$12 a person', r'$120 a person'],
    ]),
    paragraphNode(text: 'Each year costs the same as ten months. Two months are free.', attributes: {noteAttribute: true})..id = 'note',
    headingNode(level: 3, text: 'Before launch')..id = 'h-launch',
    _todo('t1', 'The numbers match the sheet', 'daniel', checked: true),
    _todo('t2', 'Check the yearly price', 'aina'),
    _todo('t3', 'Ship on Thursday', 'mei'),
    _todo('t4', 'Tell everyone in launch', 'sofia'),
  ];

  final bodies = <String, List<Node>>{
    'pricing': pricing,
    'launch-plan': [
      paragraphNode(text: 'Thursday: ship. Friday: tell everyone.'),
      headingNode(level: 3, text: 'Thursday'),
      todoListNode(checked: false, text: 'Turn on the new pricing page', attributes: {assigneeAttribute: 'ravi'}),
      todoListNode(checked: false, text: 'Check sign-up on a clean Mac', attributes: {assigneeAttribute: 'tomas'}),
      headingNode(level: 3, text: 'Friday'),
      bulletedListNode(text: 'Post in Launch'),
      bulletedListNode(text: 'Send the email to every team'),
    ],
    'weekly-sync': [
      paragraphNode(text: 'Pricing page is in draft 3. The yearly price for Team needs one more check.'),
      headingNode(level: 3, text: 'What we agreed'),
      bulletedListNode(text: 'Ship on Thursday'),
      bulletedListNode(text: 'Daniel checks the numbers against the sheet'),
      bulletedListNode(text: 'Sofia writes the launch post'),
    ],
    'brand-words': [
      paragraphNode(text: 'Plain words. Short lines. No hype.'),
      quoteNode(delta: Delta()..insert('If a friend would not say it, we do not write it.')),
      bulletedListNode(text: 'Say what it does'),
      bulletedListNode(text: 'Say who it is for'),
    ],
    'icon-set': [
      paragraphNode(text: 'Ravi: new icons are in the folder'),
      numberedListNode(delta: Delta()..insert('Check them at small sizes')),
      numberedListNode(delta: Delta()..insert('Pick one line weight')),
    ],
    'hiring': [
      paragraphNode(text: 'The role, the pay, and who talks to whom'),
      headingNode(level: 3, text: 'The role'),
      paragraphNode(text: 'A designer who can also write. Works with Mei.'),
    ],
    'goals': [
      paragraphNode(text: 'Three goals, one owner each'),
      numberedListNode(delta: Delta()..insert('Ship the new pricing. Aina')),
      numberedListNode(delta: Delta()..insert('Halve the time to first chat. Ravi')),
      numberedListNode(delta: Delta()..insert('Answer every support mail in a day. Tomas')),
    ],
  };

  Doc doc(String id, String title, DateTime at, String by, {bool pinned = false, String icon = '', String label = '', List<String> people = const []}) {
    final document = Document(root: pageNode(children: bodies[id]!.map((n) => n.deepCopy())));
    return Doc(
      id: id,
      title: title,
      icon: icon,
      pinned: pinned,
      label: label,
      people: people,
      preview: previewOf(document),
      words: wordCountOf(document),
      createdAt: at,
      updatedAt: at,
      updatedBy: by,
    );
  }

  store.seed(DocKinds.body, [for (final e in bodies.entries) _body(e.key, e.value)]);
  store.seed(DocKinds.doc, [
    doc('pricing', 'Pricing page', now.subtract(const Duration(minutes: 4)), 'mei', pinned: true, label: 'Draft 3', people: ['mei', 'ravi', 'aina']),
    doc('launch-plan', 'Launch plan', daysAgo(1, 16, 20), 'aina', pinned: true, people: ['aina', 'sofia']),
    doc('weekly-sync', 'Weekly sync notes', daysAgo(2, 15, 5), 'aina', icon: 'ai', people: ['aina']),
    doc('brand-words', 'Brand words', daysAgo(2, 11, 40), 'sofia', people: ['sofia', 'mei']),
    doc('icon-set', 'Icon set, round 2', daysAgo(6, 14, 0), 'ravi', people: ['ravi', 'mei']),
    doc('hiring', 'Hiring a designer', daysAgo(8, 10, 15), 'aina', people: ['aina']),
    doc('goals', 'Goals for next quarter', daysAgo(11, 9, 30), 'aina', people: ['aina', 'daniel']),
  ].map((d) => d.toJson()));

  DocComment comment(String id, String by, int minutesAgo, String text, {String? parent, String quote = '', String where = ''}) => DocComment(
        id: id,
        docId: 'pricing',
        parentId: parent,
        authorId: by,
        text: text,
        quote: quote,
        where: where,
        createdAt: now.subtract(Duration(minutes: minutesAgo)),
      );

  store.seed(DocKinds.comment, [
    comment('c-long-line', 'ravi', 13, 'This line is long. Can we cut it?', quote: 'Every plan has the same features'),
    comment('c-yearly', 'ravi', 12, r'Two months free makes this $60, not $72.', quote: r'$72 a person', where: 'Team, each year'),
    comment('c-yearly-1', 'daniel', 9, r'Yes. The sheet says $60.', parent: 'c-yearly'),
  ].map((c) => c.toJson()));
}
