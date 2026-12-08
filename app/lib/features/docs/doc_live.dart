import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'docs_models.dart';

// Live co-editing.
//
// Several people edit one doc at the same time. Each copy sends its edits as
// small encrypted updates in the doc's room and merges the others' (the
// merging is done by a CRDT in the Rust core, so every copy ends with the
// same text). This file is the editor's side: the session it talks to, and
// how changes from others are put into the editor without moving the cursor.

/// One part of a text change, counted in UTF-16 units (Dart string lengths).
class LiveTextOp {
  const LiveTextOp(this.kind, {this.n = 0, this.text = '', this.attrs});

  /// 'retain', 'insert', 'delete' or 'format'.
  final String kind;
  final int n;
  final String text;
  final Map<String, dynamic>? attrs;
}

/// One step of a change from someone else.
class LiveStep {
  const LiveStep(this.kind, this.id, {this.parent, this.after, this.block, this.ops = const []});

  /// 'inserted', 'removed', 'moved', 'changed' or 'text'.
  final String kind;
  final String id;
  final String? parent;
  final String? after;

  /// The block's JSON without children ('inserted', 'changed').
  final Map<String, dynamic>? block;
  final List<LiveTextOp> ops;
}

/// Changes from someone else: the steps, and the whole doc after them.
class LiveChange {
  const LiveChange(this.steps, this.document);
  final List<LiveStep> steps;
  final Map<String, dynamic> document;
}

/// Someone else who has the doc open right now.
class LivePeer {
  const LivePeer({required this.key, required this.userId, required this.name, required this.color, this.cursor, required this.movedAt});

  /// One per device: the same person on two computers is two peers.
  final String key;
  final String userId;
  final String name;
  final Color color;

  /// Where their cursor is. Null when they are not in the text.
  final CursorMark? cursor;

  /// When their cursor last moved.
  final DateTime movedAt;

  /// Moved in the last few seconds: their name shows by the cursor.
  bool get active => DateTime.now().difference(movedAt) < const Duration(seconds: 4);

  String get firstName => name.trim().split(RegExp(r'\s+')).first;
}

/// An open doc, edited together.
abstract class DocLiveSession {
  /// The doc as the room has it. Null when nobody edited it together yet:
  /// then the saved text is used, and it becomes the start.
  Map<String, dynamic>? get start;

  /// Hands the session the editor's whole JSON after a local edit.
  void local(Map<String, dynamic> json);

  /// True when the last [local] gave blocks new ids: the editor must take
  /// them from [document].
  bool get idsAdded;

  /// The whole doc as the session has it now.
  Map<String, dynamic> get document;

  /// Changes from others.
  Stream<LiveChange> get remote;

  /// Called by the session right before it merges changes from others, so
  /// edits not handed over yet go first. The editor sets it.
  set beforeRemote(void Function()? f);

  /// True while edits wait to be sent (offline).
  ValueListenable<bool> get sending;

  /// Tells the others where my cursor is (null: not in the text).
  void cursor(CursorMark? mark);

  /// The others who have this doc open now, with their cursors.
  ValueListenable<List<LivePeer>> get peers;

  Future<void> close();
}

/// Opens the live session of a doc. Null when there is no team server
/// (sample data): the editor then saves the whole text as before.
final docLiveProvider = Provider<Future<DocLiveSession?> Function(String docId, Map<String, dynamic> saved)?>((ref) => null);

// ---------------------------------------------------------------- applying

/// Where the cursor is, by block id, so it survives changes around it.
typedef CursorMark = ({String id, int offset, String? endId, int endOffset});

CursorMark? markCursor(EditorState es) {
  final sel = es.selection;
  if (sel == null) return null;
  final a = es.getNodeAtPath(sel.start.path), b = es.getNodeAtPath(sel.end.path);
  if (a == null || b == null) return null;
  return (id: a.id, offset: sel.start.offset, endId: b.id, endOffset: sel.end.offset);
}

void _walk(Node node, Map<String, Node> out) {
  for (final c in node.children) {
    out[c.id] = c;
    _walk(c, out);
  }
}

Map<String, Node> nodesById(EditorState es) {
  final out = <String, Node>{};
  _walk(es.document.root, out);
  return out;
}

/// Moves an offset in a block through a text change.
int shiftOffset(int offset, List<LiveTextOp> ops) {
  var at = 0, out = offset;
  for (final op in ops) {
    if (at > offset) break;
    switch (op.kind) {
      case 'retain':
      case 'format':
        at += op.n;
      case 'insert':
        if (at < offset) out += op.text.length;
      case 'delete':
        final cut = (offset - at).clamp(0, op.n);
        out -= cut;
        at += op.n;
    }
  }
  return out < 0 ? 0 : out;
}

Delta deltaOf(List<LiveTextOp> ops) => Delta(operations: [
      for (final op in ops)
        switch (op.kind) {
          'insert' => TextInsert(op.text, attributes: (op.attrs == null || op.attrs!.isEmpty) ? null : op.attrs),
          'delete' => TextDelete(length: op.n),
          'format' => TextRetain(op.n, attributes: op.attrs),
          _ => TextRetain(op.n),
        },
    ]);

/// Puts changes from someone else into the editor. Keeps the cursor where it
/// was (by block and offset). Small changes go in as steps; changes to the
/// shape of the doc (blocks added or moved) load the whole doc again.
void applyLiveChange(EditorState es, LiveChange change) {
  final mark = markCursor(es);
  if (!_applySteps(es, change.steps, mark)) {
    reloadDocument(es, change.document, mark);
  }
}

bool _applySteps(EditorState es, List<LiveStep> steps, CursorMark? mark) {
  if (steps.isEmpty) return true;
  if (steps.any((s) => s.kind == 'inserted' || s.kind == 'moved')) return false;
  final nodes = nodesById(es);
  var start = mark == null ? null : (id: mark.id, offset: mark.offset);
  var end = mark == null ? null : (id: mark.endId!, offset: mark.endOffset);
  final tr = es.transaction;
  final removed = <String>{};
  for (final s in steps) {
    final node = nodes[s.id];
    if (node == null) continue;
    switch (s.kind) {
      case 'removed':
        tr.deleteNode(node);
        removed.add(s.id);
      case 'changed':
        final block = s.block;
        if (block == null || block['type'] != node.type) return false;
        final data = Map<String, dynamic>.of((block['data'] as Map?)?.cast<String, dynamic>() ?? const {});
        final hadText = node.delta != null && node.delta!.isNotEmpty;
        if (hadText || data['delta'] is! List) data.remove('delta');
        for (final k in node.attributes.keys) {
          if (k != 'delta' && !data.containsKey(k)) data[k] = null;
        }
        if (data.isNotEmpty) tr.updateNode(node, data);
      case 'text':
        final old = node.delta;
        if (old == null) return false;
        final delta = deltaOf(s.ops);
        tr.add(UpdateTextOperation(node.path, delta, delta.invert(old)));
        if (start != null && start.id == s.id) start = (id: start.id, offset: shiftOffset(start.offset, s.ops));
        if (end != null && end.id == s.id) end = (id: end.id, offset: shiftOffset(end.offset, s.ops));
    }
  }
  if (tr.operations.isEmpty) return true;
  unawaited(es.apply(tr, isRemote: true, options: const ApplyOptions(recordUndo: false), withUpdateSelection: false));
  if (start != null && end != null && !removed.contains(start.id) && !removed.contains(end.id)) {
    _select(es, start.id, start.offset, end.id, end.offset);
  } else if (mark != null) {
    es.updateSelectionWithReason(null, reason: SelectionUpdateReason.remote);
  }
  return true;
}

/// Loads the whole doc again, with the same block ids, and puts the cursor
/// back on the same block.
void reloadDocument(EditorState es, Map<String, dynamic> json, [CursorMark? mark]) {
  final fresh = bodyFromJson(json);
  final tr = es.transaction;
  final old = es.document.root.children.toList();
  final kids = [for (final c in fresh.root.children) c.deepCopy()];
  tr.insertNodes([0], kids);
  if (old.isNotEmpty) tr.deleteNodes(old);
  unawaited(es.apply(tr, isRemote: true, options: const ApplyOptions(recordUndo: false), withUpdateSelection: false));
  readIdsInto(es.document, json);
  if (mark != null) _select(es, mark.id, mark.offset, mark.endId ?? mark.id, mark.endOffset);
}

void _select(EditorState es, String startId, int startOffset, String endId, int endOffset) {
  final nodes = nodesById(es);
  final a = nodes[startId], b = nodes[endId];
  if (a == null || b == null) {
    es.updateSelectionWithReason(null, reason: SelectionUpdateReason.remote);
    return;
  }
  int clamp(Node n, int o) => o.clamp(0, n.delta?.length ?? 0);
  es.updateSelectionWithReason(
    Selection(start: Position(path: a.path, offset: clamp(a, startOffset)), end: Position(path: b.path, offset: clamp(b, endOffset))),
    reason: SelectionUpdateReason.remote,
  );
}

// ---------------------------------------------------------------- others' cursors

/// The others' cursors as the editor draws them: a thin line in their
/// colour, their text selection lightly tinted, and their first name in a
/// small tag above the line while they move.
List<RemoteSelection> remoteSelectionsFor(EditorState es, List<LivePeer> peers) {
  final nodes = nodesById(es);
  final out = <RemoteSelection>[];
  for (final p in peers) {
    final c = p.cursor;
    if (c == null) continue;
    final a = nodes[c.id], b = nodes[c.endId ?? c.id];
    if (a == null || b == null) continue;
    int clamp(Node n, int o) => o.clamp(0, n.delta?.length ?? 0);
    out.add(
      RemoteSelection(
        id: p.key,
        selection: Selection(
          start: Position(path: a.path, offset: clamp(a, c.offset)),
          end: Position(path: b.path, offset: clamp(b, c.endOffset)),
        ),
        cursorColor: p.color,
        selectionColor: p.color.withValues(alpha: .2),
        builder: (context, selection, rect) => CursorTag(peer: p, rect: rect),
      ),
    );
  }
  return out;
}

/// The name tag above someone's cursor. Shows while they move, then fades;
/// pointing at their cursor shows it again.
class CursorTag extends StatefulWidget {
  const CursorTag({super.key, required this.peer, required this.rect});
  final LivePeer peer;
  final Rect rect;

  @override
  State<CursorTag> createState() => _CursorTagState();
}

class _CursorTagState extends State<CursorTag> {
  bool _hover = false;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    _plan();
  }

  @override
  void didUpdateWidget(CursorTag old) {
    super.didUpdateWidget(old);
    if (old.peer.movedAt != widget.peer.movedAt) _plan();
  }

  void _plan() {
    _hide?.cancel();
    final left = const Duration(seconds: 4) - DateTime.now().difference(widget.peer.movedAt);
    if (left > Duration.zero) _hide = Timer(left, () => mounted ? setState(() {}) : null);
  }

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.peer, r = widget.rect;
    final shown = _hover || p.active;
    const tagHeight = 17.0;
    return Positioned(
      left: r.left - 1,
      top: r.top - tagHeight,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Semantics(
          label: '${p.name} is here',
          child: AnimatedOpacity(
            opacity: shown ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            child: Container(
              height: tagHeight,
              padding: const EdgeInsets.symmetric(horizontal: 5),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: p.color,
                borderRadius: const BorderRadius.only(topLeft: Radius.circular(3), topRight: Radius.circular(3), bottomRight: Radius.circular(3)),
              ),
              child: Text(
                p.firstName,
                maxLines: 1,
                style: const TextStyle(fontSize: 11, height: 1.1, fontWeight: FontWeight.w600, color: Colors.white, letterSpacing: 0),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
