import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';

import '../contacts/people.dart';

DateTime _time(Object? v) => v is int ? DateTime.fromMillisecondsSinceEpoch(v) : DateTime.fromMillisecondsSinceEpoch(0);

/// One document in the list. The text itself lives in a `doc_body` record.
@immutable
class Doc {
  const Doc({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.icon = '',
    this.folderId,
    this.pinned = false,
    this.people = const [],
    this.label = '',
    this.preview = '',
    this.words = 0,
    this.updatedBy = '',
  });

  final String id;
  final String title;

  /// A short mark for the row. '' for a plain doc, 'ai' for one written by AI.
  final String icon;
  final String? folderId;
  final bool pinned;

  /// Ids of the people who work on this doc.
  final List<String> people;

  /// A short note the team gives the doc, like "Draft 3".
  final String label;

  /// The first words of the text, for the list.
  final String preview;
  final int words;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// Id of the person who changed it last.
  final String updatedBy;

  String get shownTitle => title.trim().isEmpty ? 'Untitled' : title.trim();

  Doc copyWith({
    String? title,
    String? icon,
    String? Function()? folderId,
    bool? pinned,
    List<String>? people,
    String? label,
    String? preview,
    int? words,
    DateTime? updatedAt,
    String? updatedBy,
  }) =>
      Doc(
        id: id,
        title: title ?? this.title,
        icon: icon ?? this.icon,
        folderId: folderId == null ? this.folderId : folderId(),
        pinned: pinned ?? this.pinned,
        people: people ?? this.people,
        label: label ?? this.label,
        preview: preview ?? this.preview,
        words: words ?? this.words,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        updatedBy: updatedBy ?? this.updatedBy,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'icon': icon,
        'folderId': folderId,
        'pinned': pinned,
        'people': people,
        'label': label,
        'preview': preview,
        'words': words,
        'createdAt': createdAt.millisecondsSinceEpoch,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
        'updatedBy': updatedBy,
      };

  factory Doc.fromJson(Map<String, dynamic> j) => Doc(
        id: j['id'] as String,
        title: (j['title'] as String?) ?? '',
        icon: (j['icon'] as String?) ?? '',
        folderId: j['folderId'] as String?,
        pinned: (j['pinned'] as bool?) ?? false,
        people: [...?(j['people'] as List?)?.cast<String>()],
        label: (j['label'] as String?) ?? '',
        preview: (j['preview'] as String?) ?? '',
        words: (j['words'] as int?) ?? 0,
        createdAt: _time(j['createdAt']),
        updatedAt: _time(j['updatedAt']),
        updatedBy: (j['updatedBy'] as String?) ?? '',
      );
}

/// A folder that groups docs in the list.
@immutable
class DocFolder {
  const DocFolder({required this.id, required this.name, required this.createdAt});
  final String id;
  final String name;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'createdAt': createdAt.millisecondsSinceEpoch};

  factory DocFolder.fromJson(Map<String, dynamic> j) =>
      DocFolder(id: j['id'] as String, name: (j['name'] as String?) ?? '', createdAt: _time(j['createdAt']));
}

/// One comment on a doc. A comment with no [parentId] starts a thread;
/// the others are replies to it.
@immutable
class DocComment {
  const DocComment({
    required this.id,
    required this.docId,
    required this.authorId,
    required this.text,
    required this.createdAt,
    this.parentId,
    this.quote = '',
    this.where = '',
    this.resolved = false,
    this.resolvedBy = '',
  });

  final String id;
  final String docId;
  final String? parentId;
  final String authorId;
  final String text;

  /// The words in the doc this thread is about. Only on the first comment.
  final String quote;

  /// Where the words are, like "Team, each year" for a table cell.
  final String where;
  final DateTime createdAt;

  /// Only on the first comment of a thread.
  final bool resolved;
  final String resolvedBy;

  bool get isRoot => parentId == null;

  DocComment copyWith({bool? resolved, String? resolvedBy, String? text}) => DocComment(
        id: id,
        docId: docId,
        parentId: parentId,
        authorId: authorId,
        text: text ?? this.text,
        quote: quote,
        where: where,
        createdAt: createdAt,
        resolved: resolved ?? this.resolved,
        resolvedBy: resolvedBy ?? this.resolvedBy,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'docId': docId,
        'parentId': parentId,
        'authorId': authorId,
        'text': text,
        'quote': quote,
        'where': where,
        'createdAt': createdAt.millisecondsSinceEpoch,
        'resolved': resolved,
        'resolvedBy': resolvedBy,
      };

  factory DocComment.fromJson(Map<String, dynamic> j) => DocComment(
        id: j['id'] as String,
        docId: (j['docId'] as String?) ?? '',
        parentId: j['parentId'] as String?,
        authorId: (j['authorId'] as String?) ?? '',
        text: (j['text'] as String?) ?? '',
        quote: (j['quote'] as String?) ?? '',
        where: (j['where'] as String?) ?? '',
        createdAt: _time(j['createdAt']),
        resolved: (j['resolved'] as bool?) ?? false,
        resolvedBy: (j['resolvedBy'] as String?) ?? '',
      );
}

/// A thread: the first comment and its replies, oldest first.
@immutable
class DocThread {
  const DocThread(this.root, this.replies);
  final DocComment root;
  final List<DocComment> replies;

  List<DocComment> get all => [root, ...replies];

  static List<DocThread> group(List<DocComment> comments) {
    final sorted = [...comments]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return [
      for (final c in sorted)
        if (c.isRoot) DocThread(c, [for (final r in sorted) if (r.parentId == c.id) r]),
    ];
  }
}

/// Someone who has this doc open right now, and where their cursor is.
/// Comes from the live layer later; see `docPresenceProvider`.
@immutable
class DocPresence {
  const DocPresence({required this.person, this.path, this.start = 0, this.end});
  final Person person;

  /// The block the cursor is in, as a path into the doc. Null if not known.
  final List<int>? path;
  final int start;

  /// Set when the person has text selected inside that block.
  final int? end;
}

// ---------------------------------------------------------------------------
// The body of a doc.
//
// The editor's own JSON is stored as it is. On top of it every block keeps
// its `id`, so two people's changes can be merged block by block later.
// ---------------------------------------------------------------------------

/// The attribute that marks commented words. Its value is the thread id.
const commentAttribute = 'comment';

/// The attribute that makes a paragraph a small, quiet note.
const noteAttribute = 'note';

/// The attribute of a to-do block that holds the person it is for.
const assigneeAttribute = 'assignee';

Map<String, dynamic> bodyToJson(Document document) {
  final json = jsonDecode(jsonEncode(document.toJson())) as Map<String, dynamic>;
  _writeIds(document.root, json['document'] as Map<String, dynamic>);
  return json;
}

void _writeIds(Node node, Map<String, dynamic> json) {
  json['id'] = node.id;
  final kids = json['children'];
  if (kids is! List) return;
  var i = 0;
  for (final child in node.children) {
    if (i < kids.length) _writeIds(child, kids[i] as Map<String, dynamic>);
    i++;
  }
}

Document bodyFromJson(Map<String, dynamic> json) {
  final copy = jsonDecode(jsonEncode(json)) as Map<String, dynamic>;
  final document = Document.fromJson(copy);
  _readIds(document.root, copy['document'] as Map<String, dynamic>);
  return document;
}

void _readIds(Node node, Map<String, dynamic> json) {
  final id = json['id'];
  if (id is String && id.isNotEmpty) node.id = id;
  final kids = json['children'];
  if (kids is! List) return;
  var i = 0;
  for (final child in node.children) {
    if (i < kids.length) _readIds(child, kids[i] as Map<String, dynamic>);
    i++;
  }
}

/// Puts the block ids of [json] on the blocks of [document] (same shape).
void readIdsInto(Document document, Map<String, dynamic> json) {
  final root = json['document'];
  _readIds(document.root, (root is Map<String, dynamic>) ? root : json);
}

Document blankBody() => Document.blank(withInitialText: true);

/// Every block that holds text, in reading order.
Iterable<Node> textNodesOf(Node root) sync* {
  for (final child in root.children) {
    if (child.delta != null) yield child;
    yield* textNodesOf(child);
  }
}

String plainTextOf(Document document) =>
    textNodesOf(document.root).map((n) => n.delta!.toPlainText()).where((s) => s.trim().isNotEmpty).join('\n');

int wordCountOf(Document document) => RegExp(r'\S+').allMatches(plainTextOf(document)).length;

/// The first line of the text, for the doc list.
String previewOf(Document document, {int max = 90}) {
  final first = textNodesOf(document.root).map((n) => n.delta!.toPlainText().trim()).firstWhere((s) => s.isNotEmpty, orElse: () => '');
  final text = first.replaceAll(RegExp(r'\s+'), ' ');
  return text.length <= max ? text : '${text.substring(0, max).trimRight()}…';
}
