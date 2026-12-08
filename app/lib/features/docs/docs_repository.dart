import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:collection/collection.dart';
import 'package:uuid/uuid.dart';

import '../../data/record_store.dart';
import 'docs_models.dart';

/// Record kinds used by Docs.
abstract final class DocKinds {
  static const doc = 'doc';
  static const body = 'doc_body';
  static const comment = 'doc_comment';
  static const folder = 'doc_folder';
}

/// One record per doc and person: which folder I put it in, and whether I
/// pinned it. Kept in my own room, so how I sort docs is mine alone.
const docPrefKind = 'doc_pref';

/// All reading and writing of docs goes through here.
///
/// It only talks to a [RecordStore], so the same code runs on the in-memory
/// store today and on the encrypted event store later.
class DocsRepository {
  DocsRepository(this.store, {required this.clock});

  final RecordStore store;

  /// The time now. Never read the system clock in here.
  final DateTime Function() clock;
  static const _uuid = Uuid();

  String get me => store.me;

  // ---- reading ------------------------------------------------------------

  /// Every doc, newest change first.
  Stream<List<Doc>> watchDocs() {
    late final StreamController<List<Doc>> out;
    List<Record>? docs, prefs;
    final subs = <StreamSubscription<List<Record>>>[];
    void send() {
      if (docs != null && prefs != null && !out.isClosed) out.add(_docs(docs!, prefs!));
    }

    out = StreamController<List<Doc>>(
      onListen: () {
        subs.add(store.watch(DocKinds.doc).listen((r) {
          docs = r;
          send();
        }, onError: out.addError));
        subs.add(store.watch(docPrefKind).listen((r) {
          prefs = r;
          send();
        }, onError: out.addError));
      },
      onCancel: () {
        for (final s in subs) {
          unawaited(s.cancel());
        }
      },
    );
    return out.stream;
  }

  Future<List<Doc>> docs() async => _docs(await store.list(DocKinds.doc), await store.list(docPrefKind));

  /// The docs, each with my own folder and pin.
  List<Doc> _docs(List<Record> records, List<Record> prefs) {
    final mine = {for (final p in prefs) p.id: p.data};
    return records.map((r) {
      final d = Doc.fromJson(r.data);
      final p = mine[r.id];
      if (p == null) return d;
      return d.copyWith(folderId: () => p['folderId'] as String?, pinned: p['pinned'] == true);
    }).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  Future<void> _setPref(String id, {String? Function()? folderId, bool? pinned}) async {
    final d = await doc(id);
    if (d == null) return;
    await store.put(docPrefKind, id, {
      'id': id,
      'folderId': folderId == null ? d.folderId : folderId(),
      'pinned': pinned ?? d.pinned,
    });
  }

  Future<Doc?> doc(String id) async => (await docs()).firstWhereOrNull((d) => d.id == id);

  /// Every folder, by name.
  Stream<List<DocFolder>> watchFolders() => store.watch(DocKinds.folder).map(
        (records) => records.map((r) => DocFolder.fromJson(r.data)).toList()
          ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())),
      );

  /// The comments on one doc, oldest first.
  Stream<List<DocComment>> watchComments(String docId) => store.watch(DocKinds.comment).map(
        (records) => records.map((r) => DocComment.fromJson(r.data)).where((c) => c.docId == docId).toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
      );

  /// Docs whose name, note or first words hold every word of [query].
  static List<Doc> search(List<Doc> docs, String query) {
    final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return docs;
    return docs.where((d) {
      final hay = '${d.title} ${d.label} ${d.preview}'.toLowerCase();
      return words.every(hay.contains);
    }).toList();
  }

  // ---- docs ---------------------------------------------------------------

  Future<Doc> createDoc({String title = '', String? folderId}) async {
    final now = clock();
    final doc = Doc(id: _uuid.v4(), title: title, people: [me], createdAt: now, updatedAt: now, updatedBy: me);
    // The doc first: its text and comments go where the doc is.
    await store.put(DocKinds.doc, doc.id, doc.toJson());
    await store.put(DocKinds.body, doc.id, {'id': doc.id, ...bodyToJson(blankBody())});
    if (folderId == null) return doc;
    await store.put(docPrefKind, doc.id, {'id': doc.id, 'folderId': folderId, 'pinned': false});
    return doc.copyWith(folderId: () => folderId);
  }

  Future<void> _change(String id, Doc Function(Doc) change, {bool touch = true}) async {
    final old = await doc(id);
    if (old == null) return;
    var next = change(old);
    if (touch) next = next.copyWith(updatedAt: clock(), updatedBy: me);
    await store.put(DocKinds.doc, id, next.toJson());
  }

  Future<void> renameDoc(String id, String title, {String? label}) =>
      _change(id, (d) => d.copyWith(title: title.trim(), label: label?.trim()));

  /// Puts the doc in a folder, or takes it out when [folderId] is null.
  Future<void> moveDoc(String id, String? folderId) => _setPref(id, folderId: () => folderId);

  Future<void> setPinned(String id, bool pinned) => _setPref(id, pinned: pinned);

  /// Removes the doc with its text and its comments.
  Future<void> deleteDoc(String id) async {
    for (final r in await store.list(DocKinds.comment)) {
      if (r.data['docId'] == id) await store.remove(DocKinds.comment, r.id);
    }
    await store.remove(DocKinds.body, id);
    await store.remove(docPrefKind, id);
    await store.remove(DocKinds.doc, id);
  }

  // ---- the text -----------------------------------------------------------

  /// The stored editor JSON of a doc, with block ids. Null if there is none.
  Future<Map<String, dynamic>?> bodyJson(String id) async =>
      (await store.list(DocKinds.body)).firstWhereOrNull((r) => r.id == id)?.data;

  Future<Document> loadBody(String id) async {
    final json = await bodyJson(id);
    if (json == null || json['document'] is! Map) return blankBody();
    return bodyFromJson(json);
  }

  /// Saves the text and brings the list row (first words, word count, time)
  /// up to date. The document is read before the first wait, so the caller
  /// may throw it away right after.
  Future<void> saveBody(String id, Document document) async {
    final json = {'id': id, ...bodyToJson(document)};
    final preview = previewOf(document);
    final words = wordCountOf(document);
    if (await doc(id) == null) return; // The doc was deleted in the meantime.
    await store.put(DocKinds.body, id, json);
    await _change(id, (d) => d.copyWith(preview: preview, words: words, people: d.people.contains(me) ? d.people : [...d.people, me]));
  }

  /// The doc as Markdown text, with its name as the top heading.
  Future<String> exportMarkdown(String id) async {
    final d = await doc(id);
    final body = documentToMarkdown(await loadBody(id)).trimRight();
    return '# ${d?.shownTitle ?? 'Untitled'}\n\n$body\n';
  }

  // ---- folders ------------------------------------------------------------

  Future<DocFolder> createFolder(String name) async {
    final folder = DocFolder(id: _uuid.v4(), name: name.trim(), createdAt: clock());
    await store.put(DocKinds.folder, folder.id, folder.toJson());
    return folder;
  }

  Future<void> renameFolder(String id, String name) async {
    final r = (await store.list(DocKinds.folder)).firstWhereOrNull((r) => r.id == id);
    if (r == null) return;
    await store.put(DocKinds.folder, id, {...r.data, 'name': name.trim()});
  }

  /// Removes the folder. Its docs stay and go back to the main list.
  Future<void> deleteFolder(String id) async {
    for (final d in await docs()) {
      if (d.folderId == id) await moveDoc(d.id, null);
    }
    await store.remove(DocKinds.folder, id);
  }

  // ---- comments -----------------------------------------------------------

  /// Adds a comment. With [parentId] it is a reply in that thread.
  Future<DocComment> addComment(String docId, String text, {String? parentId, String quote = '', String where = ''}) async {
    final c = DocComment(
      id: _uuid.v4(),
      docId: docId,
      parentId: parentId,
      authorId: me,
      text: text.trim(),
      quote: parentId == null ? quote.trim() : '',
      where: parentId == null ? where.trim() : '',
      createdAt: clock(),
    );
    await store.put(DocKinds.comment, c.id, c.toJson());
    return c;
  }

  /// Marks a thread as done, or opens it again.
  Future<void> resolveThread(String rootId, {bool resolved = true}) async {
    final r = (await store.list(DocKinds.comment)).firstWhereOrNull((r) => r.id == rootId);
    if (r == null) return;
    final next = DocComment.fromJson(r.data).copyWith(resolved: resolved, resolvedBy: resolved ? me : '');
    await store.put(DocKinds.comment, rootId, next.toJson());
  }

  /// Removes one comment. Removing the first one removes the whole thread.
  Future<void> deleteComment(String id) async {
    for (final r in await store.list(DocKinds.comment)) {
      if (r.id == id || r.data['parentId'] == id) await store.remove(DocKinds.comment, r.id);
    }
  }
}
