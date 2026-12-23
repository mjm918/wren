import '../../widgets/icons.dart';
import '../sharing/share_sheet.dart';
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../../widgets/toast.dart';
import '../contacts/kit.dart';
import '../contacts/people.dart';
import 'doc_live.dart';
import 'docs_models.dart';
import 'docs_repository.dart';
import 'docs_state.dart';
import 'editor_blocks.dart';
import 'editor_menus.dart';

/// The editor that is open now, for parts that sit next to it (comments).
class DocEditorHandle {
  DocEditorHandle(this.docId, this.es);
  final String docId;
  final EditorState es;

  /// Marks the quoted words in the doc as belonging to a comment thread.
  void markComment(DocQuote q, String threadId) {
    final node = es.getNodeAtPath(q.path);
    final length = node?.delta?.length ?? 0;
    if (node == null || q.start >= q.end || q.end > length) return;
    final tr = es.transaction..formatText(node, q.start, q.end - q.start, {commentAttribute: threadId});
    es.apply(tr, withUpdateSelection: false);
  }

  /// The block and range that a thread's mark covers, if it is still there.
  (Node, int, int)? markOf(String threadId) {
    for (final node in textNodesOf(es.document.root)) {
      var at = 0;
      int? from;
      var to = 0;
      for (final op in node.delta!) {
        if (op.attributes?[commentAttribute] == threadId) {
          from ??= at;
          to = at + op.length;
        }
        at += op.length;
      }
      if (from != null) return (node, from, to);
    }
    return null;
  }

  /// Puts [text] in place of the words a thread is about. False if the
  /// words are gone.
  Future<bool> replaceMarked(String threadId, String text) async {
    final mark = markOf(threadId);
    if (mark == null) return false;
    final (node, from, to) = mark;
    await es.apply(es.transaction..replaceText(node, from, to - from, text), withUpdateSelection: false);
    return true;
  }

  String get plainText => plainTextOf(es.document);
}

class DocEditorRegistry {
  DocEditorHandle? current;
}

final docEditorRegistryProvider = Provider<DocEditorRegistry>((ref) => DocEditorRegistry());

class _LinkAsk {
  const _LinkAsk(this.selection, this.current, this.anchor);
  final Selection selection;
  final String? current;
  final Rect anchor;
}

/// The right side of Docs: the top bar, the page, and the listen bar.
class DocEditor extends ConsumerStatefulWidget {
  const DocEditor({super.key, required this.doc, required this.commentsOpen, required this.onToggleComments});
  final Doc doc;
  final bool commentsOpen;

  /// Null where there is no room for comments: then there is no button.
  final VoidCallback? onToggleComments;

  @override
  ConsumerState<DocEditor> createState() => DocEditorState();
}

class DocEditorState extends ConsumerState<DocEditor> {
  late final DocsRepository _repo = ref.read(docsRepositoryProvider);
  late final DocEditorRegistry _registry = ref.read(docEditorRegistryProvider);
  late final _title = TextEditingController(text: widget.doc.title);
  final _titleFocus = FocusNode();
  final _stackKey = GlobalKey();
  final _saving = ValueNotifier(false);

  EditorState? _es;
  SlashMenu? _slash;
  EditorScrollController? _scroll;
  DocEditorHandle? _handle;
  StreamSubscription<EditorTransactionValue>? _changes;
  Map<String, BlockComponentBuilder>? _builders;
  EditorStyle? _style;
  bool? _styleDark;

  Timer? _saveTimer, _titleTimer, _barTimer, _toastTimer, _liveTimer, _markTimer;

  /// The band over a block that was just jumped to (a search result).
  RemoteSelection? _mark;
  DocLiveSession? _live;
  StreamSubscription<LiveChange>? _liveSub;
  bool _applyingRemote = false;

  /// The others in this doc right now (live editing only).
  List<LivePeer> _peers = const [];
  bool _dirty = false, _titleDirty = false, _pointerDown = false;
  Rect? _barAnchor, _slashAnchor;
  _LinkAsk? _link;
  String? _toast;
  Set<String> _openThreads = const {};
  Map<String, Person> _people = const {};

  /// For tests: the editor's state once the text has loaded.
  EditorState? get editorState => _es;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    var document = await _repo.loadBody(widget.doc.id);
    // Edited together: the room's copy is the doc.
    final openLive = ref.read(docLiveProvider);
    DocLiveSession? live;
    if (openLive != null) {
      try {
        live = await openLive(widget.doc.id, bodyToJson(document));
      } on Object catch (e) {
        debugPrint('docs: live editing is off for this doc: $e');
      }
      final start = live?.start;
      if (start != null) document = bodyFromJson(start);
    }
    if (!mounted) {
      unawaited(live?.close());
      return;
    }
    final es = EditorState(document: document);
    _changes = es.transactionStream.listen((e) {
      if (e.$1 != TransactionTime.after || e.$2.operations.isEmpty || _applyingRemote) return;
      _changed();
      _liveSoon();
      // Blocks may have moved: the others' cursors follow their blocks.
      if (_peers.isNotEmpty) _showLiveCursors();
    });
    if (live != null) {
      _live = live;
      live.beforeRemote = _sendLiveNow;
      _liveSub = live.remote.listen((change) {
        final es = _es;
        if (es == null) return;
        _applyingRemote = true;
        try {
          applyLiveChange(es, change);
        } finally {
          _applyingRemote = false;
        }
        _showLiveCursors();
        // Someone else's text is saved by them; the list row follows.
      });
      live.peers.addListener(_onPeers);
    }
    es.selectionNotifier.addListener(_onSelection);
    final slash = SlashMenu(es)..addListener(_onSlash);
    final scroll = EditorScrollController(editorState: es);
    scroll.offsetNotifier.addListener(_onScroll);
    _threadsChanged(ref.read(docCommentsProvider(widget.doc.id)).value ?? const []);
    setState(() {
      _es = es;
      _peers = live?.peers.value ?? const [];
      _slash = slash;
      _scroll = scroll;
      _handle = _registry.current = DocEditorHandle(widget.doc.id, es);
    });
    _applyPresence(ref.read(docPresenceProvider(widget.doc.id)).value ?? const []);
    _live?.cursor(markCursor(es));
    _onJump(ref.read(docJumpProvider));
  }

  // ---- jumping to one block -------------------------------------------------

  /// The id of the mark among the cursors the editor draws.
  static const _markId = 'wren-found';

  /// Shows the block a search result points to: scrolls there and marks it
  /// for a moment.
  void _onJump(DocJump? jump) {
    final es = _es;
    // Not loaded yet: this runs again when the text is there.
    if (jump == null || jump.docId != widget.doc.id || es == null) return;
    // Taken. Later, so no provider changes while widgets build.
    Future.microtask(() {
      if (mounted && identical(ref.read(docJumpProvider), jump)) ref.set(docJumpProvider, null);
    });
    // The doc itself was found, not a part of it: show its top.
    if (jump.blockId.isEmpty) {
      _showTop(es, 0);
      return;
    }
    final block = nodesById(es)[jump.blockId];
    if (block == null) {
      ref.toast('This part is no longer in the doc.', bad: true);
      return;
    }
    _showBlock(es, block, 0);
  }

  /// Scrolls to the top of the doc. Nothing is marked.
  void _showTop(EditorState es, int tries) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _es != es) return;
      final list = _scroll?.itemScrollController;
      if (list == null || !list.isAttached) {
        // The page is not drawn yet. Look again after the next picture.
        if (tries < 20) _showTop(es, tries + 1);
        return;
      }
      list.jumpTo(index: 0);
    });
  }

  void _showBlock(EditorState es, Node block, int tries) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _es != es) return;
      final list = _scroll?.itemScrollController;
      if (list == null || !list.isAttached) {
        // The page is not drawn yet. Look again after the next picture.
        if (tries < 20) _showBlock(es, block, tries + 1);
        return;
      }
      // The page's own header is the first thing in the list.
      list.jumpTo(index: block.path.first + 1, alignment: .12);
      // A table or a list marks its first line of text.
      final text = block.delta != null ? block : textNodesOf(block).firstOrNull;
      final length = text?.delta?.length ?? 0;
      if (text == null || length == 0) return;
      final t = context.wt;
      _mark = RemoteSelection(
        id: _markId,
        selection: Selection(start: Position(path: text.path), end: Position(path: text.path, offset: length)),
        selectionColor: t.accent.withValues(alpha: t.dark ? .42 : .24),
        cursorColor: t.accent.withValues(alpha: 0),
      );
      _drawCursors(es.remoteSelections.value);
      _markTimer?.cancel();
      _markTimer = Timer(const Duration(milliseconds: 1600), () {
        _mark = null;
        if (mounted && _es == es) _drawCursors(es.remoteSelections.value);
      });
    });
  }

  /// Draws the others' cursors, and the mark of a jump when there is one.
  void _drawCursors(List<RemoteSelection> cursors) {
    final mark = _mark;
    _es?.remoteSelections.value = [
      for (final c in cursors)
        if (c.id != _markId) c,
      ?mark,
    ];
  }

  /// True while a block is marked. For tests.
  bool get hasMark => _mark != null;

  void _onPeers() {
    final live = _live;
    if (live == null || !mounted) return;
    setState(() => _peers = live.peers.value);
    _showLiveCursors();
  }

  /// Draws the others' cursors where their blocks are now.
  void _showLiveCursors() {
    final es = _es;
    if (es == null || _live == null) return;
    _drawCursors(remoteSelectionsFor(es, _peers));
  }

  @override
  void didUpdateWidget(DocEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_titleFocus.hasFocus && !_titleDirty && _title.text != widget.doc.title) _title.text = widget.doc.title;
  }

  @override
  void dispose() {
    for (final timer in [_saveTimer, _titleTimer, _barTimer, _toastTimer, _liveTimer, _markTimer]) {
      timer?.cancel();
    }
    final es = _es;
    if (es != null) {
      _sendLiveNow();
      _live?.beforeRemote = null;
      _live?.peers.removeListener(_onPeers);
      unawaited(_liveSub?.cancel());
      unawaited(_live?.close());
      if (_dirty) _repo.saveBody(widget.doc.id, es.document);
      if (_registry.current == _handle) _registry.current = null;
      es.selectionNotifier.removeListener(_onSelection);
      _changes?.cancel();
      _slash?.dispose();
      _scroll?.dispose();
      if (_link != null) keepEditorFocusNotifier.decrease();
      es.dispose();
    }
    if (_titleDirty) _repo.renameDoc(widget.doc.id, _title.text);
    _title.dispose();
    _titleFocus.dispose();
    _saving.dispose();
    super.dispose();
  }

  // ---- saving -------------------------------------------------------------

  void _changed() {
    _dirty = true;
    _saving.value = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), save);
  }

  /// Hands the edits to the live session a moment after typing stops.
  void _liveSoon() {
    if (_live == null) return;
    _liveTimer?.cancel();
    _liveTimer = Timer(const Duration(milliseconds: 200), _sendLiveNow);
  }

  void _sendLiveNow() {
    _liveTimer?.cancel();
    final live = _live, es = _es;
    if (live == null || es == null) return;
    live.local(bodyToJson(es.document));
    // A block got an id it did not have (or had twice): take it, so the
    // next edit does not add the block again.
    if (live.idsAdded) readIdsInto(es.document, live.document);
  }

  /// Writes the text now. Called by itself a moment after typing stops.
  Future<void> save() async {
    _saveTimer?.cancel();
    final es = _es;
    if (es == null || !_dirty) return;
    _dirty = false;
    await _repo.saveBody(widget.doc.id, es.document);
    if (mounted && !_dirty) _saving.value = false;
  }

  void _titleChanged(String _) {
    _titleDirty = true;
    _titleTimer?.cancel();
    _titleTimer = Timer(const Duration(milliseconds: 400), () {
      _titleDirty = false;
      _repo.renameDoc(widget.doc.id, _title.text);
    });
  }

  // ---- floating parts -----------------------------------------------------

  Rect? _selectionRect() {
    final es = _es;
    final box = _stackKey.currentContext?.findRenderObject();
    if (es == null || box is! RenderBox) return null;
    final rects = es.selectionRects();
    if (rects.isEmpty) return null;
    final all = rects.reduce((a, b) => a.expandToInclude(b));
    return box.globalToLocal(all.topLeft) & all.size;
  }

  /// The comment threads whose marked words touch the selection.
  Set<String> _threadsAt(Selection? selection) {
    final es = _es;
    if (es == null || selection == null) return const {};
    final s = selection.normalized;
    final ids = <String>{};
    for (final node in es.getNodesInSelection(s)) {
      final delta = node.delta;
      if (delta == null) continue;
      final from = node.path.equals(s.start.path) ? s.start.offset : 0;
      final to = node.path.equals(s.end.path) ? s.end.offset : delta.length;
      var at = 0;
      for (final op in delta) {
        final id = op.attributes?[commentAttribute];
        final end = at + op.length;
        if (id is String && (from == to ? at <= from && end >= from : at < to && end > from)) ids.add(id);
        at = end;
      }
    }
    return ids;
  }

  void _tellActiveThreads() {
    final ids = _threadsAt(_es?.selection);
    final docId = widget.doc.id;
    // After this frame, so a provider is never changed while widgets build.
    scheduleMicrotask(() {
      if (!mounted) return;
      final (oldDoc, oldIds) = ref.read(docActiveThreadsProvider);
      if (oldDoc == docId && oldIds.length == ids.length && oldIds.containsAll(ids)) return;
      ref.set(docActiveThreadsProvider, (docId, ids));
    });
  }

  void _onSelection() {
    final es = _es;
    if (es != null) _live?.cursor(markCursor(es));
    _barTimer?.cancel();
    _tellActiveThreads();
    final s = _es?.selection;
    final picked = s != null && !s.isCollapsed && !(_slash?.isOpen ?? false);
    if (!picked) {
      if (_barAnchor != null && mounted) setState(() => _barAnchor = null);
      return;
    }
    if (_pointerDown) return;
    _barTimer = Timer(const Duration(milliseconds: 160), _placeBar);
  }

  void _placeBar() {
    if (!mounted) return;
    final s = _es?.selection;
    if (s == null || s.isCollapsed) return;
    final rect = _selectionRect();
    if (rect != _barAnchor) setState(() => _barAnchor = rect);
  }

  void _onSlash() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !(_slash?.isOpen ?? false)) return;
      final rect = _selectionRect();
      if (rect != _slashAnchor) setState(() => _slashAnchor = rect);
    });
  }

  void _onScroll() {
    if (_barAnchor == null && !(_slash?.isOpen ?? false)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_barAnchor != null) _placeBar();
      if (_slash?.isOpen ?? false) _onSlash();
    });
  }

  void _say(String text) {
    _toastTimer?.cancel();
    setState(() => _toast = text);
    _toastTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  // ---- links --------------------------------------------------------------

  void _askLink() {
    final es = _es, s = es?.selection;
    if (es == null || s == null || _link != null) return;
    final rect = _selectionRect();
    if (rect == null) return;
    keepEditorFocusNotifier.increase();
    setState(() => _link = _LinkAsk(s.normalized, linkIn(es, s), rect));
  }

  void _closeLink() {
    if (_link == null) return;
    setState(() => _link = null);
    keepEditorFocusNotifier.decrease();
  }

  void _setLink(String? href) {
    final es = _es, ask = _link;
    if (es == null || ask == null) return;
    _closeLink();
    if (ask.selection.isCollapsed) return;
    es.formatDelta(ask.selection, {AppFlowyRichTextKeys.href: href});
  }

  void _linkTapped(Node node, int index, TextInsert text) {
    final es = _es;
    if (es == null) return;
    es.updateSelectionWithReason(
      Selection.single(path: node.path, startOffset: index, endOffset: index + text.length),
      reason: SelectionUpdateReason.uiEvent,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _askLink();
    });
  }

  Future<void> _openLink(String href) async {
    final uri = Uri.tryParse(href);
    try {
      if (uri == null || !await launchUrl(uri)) _say('Could not open that link');
    } catch (_) {
      if (mounted) _say('Could not open that link');
    }
  }

  // ---- comments, sharing, people -----------------------------------------

  void _commentOnPicked() {
    final es = _es, s = es?.selection?.normalized;
    if (es == null || s == null || s.isCollapsed) return;
    final node = es.getNodeAtPath(s.start.path);
    var text = es.getTextInSelection(s).join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.length > 120) text = '${text.substring(0, 120).trimRight()}…';
    var where = '';
    if (node != null && inTableCell(node)) {
      final cell = node.parent!, table = cell.parent!;
      String at(int col, int row) => tableCell(table, col, row)?.children.firstOrNull?.delta?.toPlainText().trim() ?? '';
      final row = at(0, cell.attributes[TableCellBlockKeys.rowPosition] as int);
      final col = at(cell.attributes[TableCellBlockKeys.colPosition] as int, 0);
      where = [row, col.toLowerCase()].where((s) => s.isNotEmpty).join(', ');
    }
    ref.set(
      docQuoteProvider,
      DocQuote(
        docId: widget.doc.id,
        text: text,
        where: where,
        path: s.start.path,
        start: s.start.offset,
        end: s.isSingle ? s.end.offset : (node?.delta?.length ?? s.start.offset),
      ),
    );
    if (!widget.commentsOpen) widget.onToggleComments?.call();
  }

  void _threadsChanged(List<DocComment> comments) {
    final open = {for (final c in comments) if (c.isRoot && !c.resolved) c.id};
    if (open.length == _openThreads.length && open.containsAll(_openThreads)) return;
    _openThreads = open;
    final es = _es;
    if (es == null) return;
    for (final node in textNodesOf(es.document.root)) {
      if (node.delta!.any((op) => op.attributes?[commentAttribute] != null)) node.notify();
    }
  }

  /// When the sample cursors were put in (their names show for a moment).
  DateTime _presenceShownAt = DateTime.now();

  void _applyPresence(List<DocPresence> people) {
    _presenceShownAt = DateTime.now();
    final es = _es;
    // Edited together: the live session draws the cursors.
    if (es == null || _live != null) return;
    _drawCursors([
      for (final p in people)
        if (p.path != null && es.getNodeAtPath(p.path!)?.delta != null)
          RemoteSelection(
            id: p.person.id,
            selection: Selection(
              start: Position(path: p.path!, offset: p.start),
              end: Position(path: p.path!, offset: p.end ?? p.start),
            ),
            selectionColor: p.person.color.withValues(alpha: .24),
            cursorColor: p.person.color,
            builder: (context, selection, rect) => CursorTag(
              rect: rect,
              peer: LivePeer(key: p.person.id, userId: p.person.id, name: p.person.name, color: p.person.color, movedAt: _presenceShownAt),
            ),
          ),
    ]);
  }

  Future<void> _export() async {
    try {
      await save();
      final text = await _repo.exportMarkdown(widget.doc.id);
      final path = await ref.read(docFileSaverProvider)(markdownFileName(widget.doc.shownTitle), text);
      if (!mounted || path == null) return;
      _say('Saved as ${path.split(Platform.pathSeparator).last}');
    } catch (_) {
      if (mounted) _say('Could not save the file');
    }
  }

  void _shareMenu(BuildContext anchor) {
    final canShare = ref.read(shareSheetSharingProvider) != null;
    showWMenu(
      context,
      anchor: globalRectOf(anchor),
      alignRight: true,
      width: 250,
      items: [
        WMenuItem(label: 'Export as Markdown…', icon: WIcons.fileDown, onTap: _export),
        const WMenuItem.divider(),
        WMenuItem(
          label: 'Share with people…',
          icon: WIcons.userPlus,
          hint: canShare ? null : 'Sharing needs your team\'s server',
          onTap: canShare ? () => showShareSheet(context, kind: DocKinds.doc, id: widget.doc.id, title: widget.doc.shownTitle) : null,
        ),
      ],
    );
  }

  Future<void> _styleMenu(BuildContext anchor) async {
    final es = _es;
    if (es == null) return;
    final now = blockLabel(es.selection == null ? null : es.getNodeAtPath(es.selection!.start.path));
    WMenuItem item(String label, IconData icon, String type, [int? level, bool note = false]) =>
        WMenuItem(label: label, icon: icon, checked: label == now, onTap: () => setBlockType(es, type, level: level, note: note));
    keepEditorFocusNotifier.increase();
    await showWMenu(
      context,
      anchor: globalRectOf(anchor),
      width: 190,
      items: [
        item('Body', WIcons.type, ParagraphBlockKeys.type),
        item('Heading 1', WIcons.heading1, HeadingBlockKeys.type, 1),
        item('Heading 2', WIcons.heading2, HeadingBlockKeys.type, 2),
        item('Heading 3', WIcons.heading3, HeadingBlockKeys.type, 3),
        const WMenuItem.divider(),
        item('List', WIcons.list, BulletedListBlockKeys.type),
        item('Numbered', WIcons.listOrdered, NumberedListBlockKeys.type),
        item('To-do', WIcons.listTodo, TodoListBlockKeys.type),
        item('Quote', WIcons.textQuote, QuoteBlockKeys.type),
        item('Note', WIcons.textInitial, ParagraphBlockKeys.type, null, true),
      ],
    );
    keepEditorFocusNotifier.decrease();
  }

  // ---- build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final doc = widget.doc;
    _people = ref.watch(docPeopleProvider);
    ref.listen(docPeopleProvider, (_, next) {
      // To-do blocks show a face; draw them again when the people arrive.
      _people = next;
      for (final node in textNodesOf(_es?.document.root ?? Node(type: 'page'))) {
        if (node.attributes[assigneeAttribute] != null) node.notify();
      }
    });
    ref.listen(docCommentsProvider(doc.id), (_, next) => _threadsChanged(next.value ?? const []));
    ref.listen(docPresenceProvider(doc.id), (_, next) => _applyPresence(next.value ?? const []));
    ref.listen(docJumpProvider, (_, next) => _onJump(next));
    final presence = _live != null
        ? [for (final p in _peers) DocPresence(person: Person(id: p.userId, name: p.name, colorValue: p.color.toARGB32(), online: true))]
        : ref.watch(docPresenceProvider(doc.id)).value ?? const <DocPresence>[];
    final es = _es;

    if (es != null && _styleDark != t.dark) {
      _styleDark = t.dark;
      _style = docEditorStyle(t, openThreads: () => _openThreads, onLink: _linkTapped);
      _builders = docBlockBuilders(t, editorState: es, people: () => _people);
    }

    return Column(
      children: [
        _topBar(context, doc, presence),
        const Hairline(),
        Expanded(
          child: es == null
              ? const SizedBox.expand()
              : Listener(
                  onPointerDown: (_) => _pointerDown = true,
                  onPointerUp: (_) {
                    _pointerDown = false;
                    _onSelection();
                  },
                  onPointerCancel: (_) => _pointerDown = false,
                  child: Stack(
                    key: _stackKey,
                    children: [
                      Positioned.fill(
                        child: AppFlowyEditor(
                          key: ValueKey(t.dark),
                          editorState: es,
                          editorStyle: _style!,
                          blockComponentBuilders: _builders!,
                          editorScrollController: _scroll,
                          characterShortcutEvents: [_slash!.typeEvent, ...standardCharacterShortcutEvents.where((e) => e.character != '/')],
                          commandShortcutEvents: [
                            ..._slash!.keyEvents,
                            CommandShortcutEvent(
                              key: 'wren link',
                              command: 'ctrl+k',
                              macOSCommand: 'cmd+k',
                              getDescription: null,
                              handler: (es) {
                                if (es.selection == null || es.selection!.isCollapsed) return KeyEventResult.ignored;
                                _askLink();
                                return KeyEventResult.handled;
                              },
                            ),
                            ...standardCommandShortcutEvents.where((e) => e.key != showLinkMenuCommand.key),
                          ],
                          header: _pageHeader(context, doc),
                          footer: const SizedBox(height: 72),
                        ),
                      ),
                      if (_slash!.isOpen && _slashAnchor != null)
                        Anchored(anchor: _slashAnchor!, gap: 6, child: SlashMenuView(menu: _slash!).pop(origin: Alignment.topLeft)),
                      if (_barAnchor != null && _link == null)
                        Anchored(
                          anchor: _barAnchor!,
                          child: SelectionBar(
                            es: es,
                            ai: ref.watch(docAiProvider),
                            voice: ref.watch(docVoiceProvider),
                            onLink: _askLink,
                            onComment: _commentOnPicked,
                          ).pop(origin: Alignment.topLeft),
                        ),
                      if (_link != null)
                        Anchored(
                          anchor: _link!.anchor,
                          child: LinkBox(
                            current: _link!.current,
                            onApply: _setLink,
                            onRemove: () => _setLink(null),
                            onOpen: () {
                              final href = _link!.current!;
                              _closeLink();
                              _openLink(href);
                            },
                            onClose: _closeLink,
                          ).pop(origin: Alignment.topLeft),
                        ),
                      if (_toast != null)
                        Positioned(
                          left: 16,
                          right: 16,
                          bottom: 14,
                          child: Center(
                            child: PopPanel(
                              radius: 9,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(WIcons.circleCheck, size: 14, color: t.ok),
                                    const SizedBox(width: 8),
                                    Flexible(child: Text(_toast!, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body)),
                                  ],
                                ),
                              ),
                            ).pop(origin: Alignment.bottomCenter),
                          ),
                        ),
                    ],
                  ),
                ),
        ),
        ListenBar(doc: doc, text: () => _handle?.plainText ?? ''),
      ],
    );
  }

  Widget _topBar(BuildContext context, Doc doc, List<DocPresence> presence) {
    final t = context.wt;
    final es = _es;
    final ids = <String>{for (final p in presence) p.person.id, ...doc.people};
    final faces = [
      for (final id in ids)
        if (presence.where((p) => p.person.id == id).firstOrNull?.person ?? _people[id] case final Person p) p,
    ].take(4).toList();
    final here = {for (final p in presence) p.person.id};
    final hereNames = [for (final f in faces) if (here.contains(f.id)) f.name];

    return DragToMoveArea(
      child: SizedBox(
        height: 52,
        child: Padding(
          padding: const EdgeInsets.only(left: 20, right: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(doc.shownTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title.copyWith(height: 1.2)),
                    const SizedBox(height: 1),
                    ValueListenableBuilder(
                      valueListenable: _saving,
                      builder: (context, saving, _) => Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!saving) ...[Icon(WIcons.lock, size: 10, color: t.t2), const SizedBox(width: 4)],
                          Flexible(child: Text(saving ? 'Saving…' : 'Saved, encrypted', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (es != null)
                Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(color: t.f1, borderRadius: BorderRadius.circular(9), border: Border.all(color: t.line, width: .5)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Builder(
                        builder: (anchor) => Pressable(
                          onTap: () => _styleMenu(anchor),
                          radius: 6,
                          label: 'Text style',
                          builder: (context, s) => AnimatedContainer(
                            duration: WMotion.fast,
                            height: 24,
                            padding: const EdgeInsets.only(left: 8, right: 5),
                            decoration: BoxDecoration(color: s.hovered ? t.f2 : Colors.transparent, borderRadius: BorderRadius.circular(6)),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ValueListenableBuilder(
                                  valueListenable: es.selectionNotifier,
                                  builder: (context, s, _) => Text(blockLabel(s == null ? null : es.getNodeAtPath(s.start.path)), style: t.label),
                                ),
                                const SizedBox(width: 4),
                                Icon(WIcons.chevronsUpDown, size: 11, color: t.t2),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Container(width: 1, height: 14, margin: const EdgeInsets.symmetric(horizontal: 3), color: t.line2),
                      InlineFormatButtons(es: es),
                      FormatButton(label: 'List', onTap: () => setBlockType(es, BulletedListBlockKeys.type), child: const Icon(WIcons.list)),
                      FormatButton(label: 'Link', onTap: _askLink, child: const Icon(WIcons.link)),
                    ],
                  ),
                ),
              const SizedBox(width: 10),
              if (faces.isNotEmpty)
                Tooltip(
                  message: hereNames.isEmpty
                      ? faces.map((p) => p.name).join(', ')
                      : '${hereNames.join(', ')} ${hereNames.length == 1 ? 'is' : 'are'} here now',
                  waitDuration: const Duration(milliseconds: 600),
                  child: SizedBox(
                    width: 24.0 + (faces.length - 1) * 20,
                    height: 28,
                    child: Stack(
                      children: [
                        for (var i = 0; i < faces.length; i++)
                          Positioned(
                            left: i * 20.0 - 2,
                            top: 0,
                            child: Container(
                              padding: const EdgeInsets.all(2),
                              decoration: BoxDecoration(color: t.windowBase, shape: BoxShape.circle),
                              child: Avatar(name: faces[i].name, color: faces[i].color, size: 24),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(width: 10),
              Builder(builder: (anchor) => WButton(label: 'Share', icon: WIcons.share, onTap: () => _shareMenu(anchor))),
              const SizedBox(width: 6),
              if (widget.onToggleComments != null) WIconButton(icon: WIcons.messageSquare, label: 'Comments', active: widget.commentsOpen, onTap: widget.onToggleComments),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pageHeader(BuildContext context, Doc doc) {
    final t = context.wt;
    final now = ref.watch(clockProvider)();
    final who = doc.updatedBy == _repo.me ? 'You' : (_people[doc.updatedBy]?.firstName ?? 'Someone');
    final line = [if (doc.label.isNotEmpty) '${doc.label}.', '$who changed it ${agoLabel(doc.updatedAt, now)}.'].join(' ');
    final titleStyle = TextStyle(
      fontFamily: systemFontFamily(),
      fontSize: 28,
      height: 1.2,
      fontWeight: FontWeight.w700,
      letterSpacing: -.4,
      color: t.tx,
    );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(40, 34, 40, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _title,
                focusNode: _titleFocus,
                onChanged: _titleChanged,
                onSubmitted: (_) => _es?.updateSelectionWithReason(
                  Selection.collapsed(Position(path: [0])),
                  reason: SelectionUpdateReason.uiEvent,
                ),
                style: titleStyle,
                cursorColor: t.accentText,
                cursorWidth: 1.5,
                maxLines: 1,
                decoration: InputDecoration.collapsed(hintText: 'Untitled', hintStyle: titleStyle.copyWith(color: t.t3)),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(child: Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption)),
                  const SizedBox(width: 12),
                  Text(doc.words == 1 ? '1 word' : '${doc.words} words', style: t.caption),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The bar under the page that reads the doc out loud. It only works when a
/// voice is set up; until then it says so and stays off.
class ListenBar extends ConsumerWidget {
  const ListenBar({super.key, required this.doc, required this.text});
  final Doc doc;
  final String Function() text;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final voice = ref.watch(docVoiceProvider);

    Widget bar(DocVoiceState s) {
      final mine = s.docId == doc.id;
      final playing = mine && s.playing;
      final part = mine && s.length > Duration.zero ? (s.position.inMilliseconds / s.length.inMilliseconds).clamp(0.0, 1.0) : 0.0;
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
        child: WCard(
          padding: const EdgeInsets.fromLTRB(10, 9, 14, 9),
          child: Row(
            children: [
              Gate(
                on: voice != null,
                hint: 'No voice is set up yet',
                child: Pressable(
                  onTap: () => voice?.toggle(doc.id, text()),
                  radius: 15,
                  pressScale: .94,
                  label: playing ? 'Pause' : 'Listen to this doc',
                  builder: (context, st) => Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
                    child: CustomPaint(painter: _PlayGlyph(playing)),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                flex: 0,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Listen to this doc', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(fontWeight: FontWeight.w500, height: 1.25)),
                    Text(voice?.label ?? 'No voice is set up yet', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (voice != null && mine) ...[
                Waveform(bars: 14, playing: playing, color: t.accentText, height: 18),
                const SizedBox(width: 12),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: SizedBox(
                      height: 3,
                      child: Stack(
                        children: [
                          Positioned.fill(child: ColoredBox(color: t.f3)),
                          FractionallySizedBox(widthFactor: part, child: ColoredBox(color: t.accent, child: const SizedBox.expand())),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text('${clockLabel(s.position)} of ${clockLabel(s.length)}', style: t.caption),
              ] else
                const Spacer(),
            ],
          ),
        ),
      );
    }

    if (voice == null) return bar(const DocVoiceState());
    return ValueListenableBuilder(valueListenable: voice.state, builder: (context, s, _) => bar(s));
  }
}

/// A filled play triangle, or two pause bars.
class _PlayGlyph extends CustomPainter {
  _PlayGlyph(this.playing);
  final bool playing;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Colors.white;
    final c = size.center(Offset.zero);
    if (playing) {
      for (final dx in [-4.5, 1.5]) {
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(c.dx + dx, c.dy - 5, 3, 10), const Radius.circular(1)), paint);
      }
      return;
    }
    final path = ui.Path()
      ..moveTo(c.dx - 3.5, c.dy - 5.5)
      ..lineTo(c.dx + 5.5, c.dy)
      ..lineTo(c.dx - 3.5, c.dy + 5.5)
      ..close();
    canvas.drawPath(path, paint..strokeJoin = StrokeJoin.round);
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_PlayGlyph old) => old.playing != playing;
}
