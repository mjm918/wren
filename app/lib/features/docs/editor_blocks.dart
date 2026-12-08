// How blocks look in a Wren doc: text sizes and spacing from the design
// board, a round to-do box with the person it is for, and a plain table.
import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/pressable.dart';
import '../contacts/kit.dart';
import '../contacts/people.dart';
import 'docs_models.dart';

bool inTableCell(Node node) => node.parent?.type == TableCellBlockKeys.type;

TextStyle docTextStyle(WrenTokens t) => TextStyle(
  fontFamily: systemFontFamily(),
  fontFamilyFallback: const ['Segoe UI', 'Noto Sans', 'sans-serif'],
  fontSize: 15,
  height: 1.6,
  color: t.tx,
  letterSpacing: sfTracking(15),
);

/// The look of text in the editor. [openThreads] says which comment marks
/// are still open; [onLink] is called when a link is clicked.
EditorStyle docEditorStyle(WrenTokens t, {required Set<String> Function() openThreads, required void Function(Node node, int index, TextInsert text) onLink}) {
  return EditorStyle.desktop(
    padding: const EdgeInsets.symmetric(horizontal: 40),
    maxWidth: 720,
    cursorColor: t.accentText,
    cursorWidth: 1.5,
    selectionColor: t.accent.withValues(alpha: .34),
    textStyleConfiguration: TextStyleConfiguration(
      lineHeight: 1.6,
      text: docTextStyle(t),
      bold: const TextStyle(fontWeight: FontWeight.w700),
      italic: const TextStyle(fontStyle: FontStyle.italic),
      underline: const TextStyle(decoration: TextDecoration.underline),
      strikethrough: const TextStyle(decoration: TextDecoration.lineThrough),
      href: TextStyle(color: t.accentText, decoration: TextDecoration.underline, decorationColor: t.accentText.withValues(alpha: .5)),
      code: TextStyle(fontFamily: systemFontFamily(), fontSize: 14, color: t.tx, backgroundColor: t.f3),
    ),
    textSpanDecorator: (context, node, index, text, before, after) {
      final attrs = text.attributes;
      if (attrs == null) return after;
      var style = after.style ?? const TextStyle();
      GestureRecognizer? tap = after.recognizer;
      if (attrs[AppFlowyRichTextKeys.href] is String) {
        tap = TapGestureRecognizer()..onTap = () => onLink(node, index, text);
      }
      final thread = attrs[commentAttribute];
      if (thread is String && openThreads().contains(thread)) {
        style = style.copyWith(
          backgroundColor: t.warn.withValues(alpha: .22),
          decoration: TextDecoration.combine([if (style.decoration != null) style.decoration!, TextDecoration.underline]),
          decorationColor: t.warn,
          decorationThickness: 1.5,
        );
      }
      return TextSpan(text: after.text, style: style, recognizer: tap, mouseCursor: tap == null ? null : SystemMouseCursors.click);
    },
  );
}

/// The builders for every block a Wren doc can hold.
Map<String, BlockComponentBuilder> docBlockBuilders(WrenTokens t, {required EditorState editorState, required Map<String, Person> Function() people}) {
  TextStyle cellStyle(Node node) {
    final cell = node.parent!;
    if (cell.attributes[TableCellBlockKeys.rowPosition] == 0) {
      return TextStyle(fontSize: 11, height: 1.4, fontWeight: FontWeight.w600, color: t.t2, letterSpacing: sfTracking(11));
    }
    return TextStyle(
      fontSize: 14,
      height: 1.4,
      letterSpacing: sfTracking(14),
      fontWeight: cell.attributes[TableCellBlockKeys.colPosition] == 0 ? FontWeight.w600 : null,
    );
  }

  bool isNote(Node node) => node.type == ParagraphBlockKeys.type && node.attributes[noteAttribute] == true;

  final base = BlockComponentConfiguration(
    padding: (node) {
      if (!inTableCell(node)) return EdgeInsets.only(top: isNote(node) ? 7 : 4, bottom: 4);
      final head = node.parent!.attributes[TableCellBlockKeys.rowPosition] == 0;
      return EdgeInsets.fromLTRB(0, head ? 0 : 10, 10, head ? 6 : 10.5);
    },
    placeholderText: (node) => inTableCell(node) ? '' : 'Write, or type / for blocks',
    textStyle: (node, {textSpan}) {
      if (inTableCell(node)) return cellStyle(node);
      if (isNote(node)) return TextStyle(fontSize: 14, color: t.t2, letterSpacing: sfTracking(14));
      return const TextStyle();
    },
    placeholderTextStyle: (node, {textSpan}) => TextStyle(color: t.t3),
  );

  TextStyle heading(int level) => switch (level) {
    1 => TextStyle(fontSize: 24, height: 1.25, fontWeight: FontWeight.w700, letterSpacing: -.3, color: t.tx),
    2 => TextStyle(fontSize: 20, height: 1.3, fontWeight: FontWeight.w700, letterSpacing: -.3, color: t.tx),
    _ => TextStyle(fontSize: 17, height: 1.3, fontWeight: FontWeight.w700, letterSpacing: -.2, color: t.tx),
  };

  return {
    PageBlockKeys.type: PageBlockComponentBuilder(),
    ParagraphBlockKeys.type: ParagraphBlockComponentBuilder(configuration: base),
    HeadingBlockKeys.type: HeadingBlockComponentBuilder(
      configuration: base.copyWith(padding: (node) => const EdgeInsets.only(top: 24, bottom: 8), placeholderText: (node) => 'Heading'),
      textStyleBuilder: heading,
    ),
    TodoListBlockKeys.type: DocTodoBlockBuilder(
      tokens: t,
      people: people,
      configuration: base.copyWith(placeholderText: (node) => 'To-do'),
    ),
    BulletedListBlockKeys.type: BulletedListBlockComponentBuilder(
      configuration: base.copyWith(placeholderText: (node) => 'List'),
      iconBuilder: (context, node) => SizedBox(
        width: 22,
        height: 24,
        child: Align(
          alignment: const Alignment(-.3, 0),
          child: Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(color: t.t2, shape: BoxShape.circle),
          ),
        ),
      ),
    ),
    NumberedListBlockKeys.type: NumberedListBlockComponentBuilder(configuration: base.copyWith(placeholderText: (node) => 'List')),
    QuoteBlockKeys.type: QuoteBlockComponentBuilder(
      configuration: base.copyWith(
        placeholderText: (node) => 'Quote',
        textStyle: (node, {textSpan}) => TextStyle(color: t.t2),
      ),
      iconBuilder: (context, node) => Container(
        width: 3,
        margin: const EdgeInsets.only(right: 13),
        decoration: BoxDecoration(color: t.line2, borderRadius: BorderRadius.circular(2)),
      ),
    ),
    DividerBlockKeys.type: DividerBlockComponentBuilder(lineColor: t.line2, height: 25),
    TableBlockKeys.type: DocTableBlockBuilder(editorState: editorState, tokens: t),
    TableCellBlockKeys.type: DocTableCellBlockBuilder(editorState: editorState),
  };
}

// ---------------------------------------------------------------------------
// To-do
// ---------------------------------------------------------------------------

class DocTodoBlockBuilder extends BlockComponentBuilder {
  DocTodoBlockBuilder({super.configuration, required this.tokens, required this.people});
  final WrenTokens tokens;
  final Map<String, Person> Function() people;

  @override
  BlockComponentWidget build(BlockComponentContext blockComponentContext) {
    final node = blockComponentContext.node;
    return DocTodoBlock(key: node.key, node: node, configuration: configuration, tokens: tokens, people: people);
  }

  @override
  BlockComponentValidate get validate =>
      (node) => node.delta != null;
}

class DocTodoBlock extends BlockComponentStatefulWidget {
  const DocTodoBlock({super.key, required super.node, required super.configuration, required this.tokens, required this.people});
  final WrenTokens tokens;
  final Map<String, Person> Function() people;

  @override
  State<DocTodoBlock> createState() => _DocTodoBlockState();
}

class _DocTodoBlockState extends State<DocTodoBlock>
    with
        SelectableMixin,
        DefaultSelectableMixin,
        BlockComponentConfigurable,
        BlockComponentBackgroundColorMixin,
        NestedBlockComponentStatefulWidgetMixin,
        BlockComponentTextDirectionMixin,
        BlockComponentAlignMixin {
  @override
  final forwardKey = GlobalKey(debugLabel: 'flowy_rich_text');

  @override
  GlobalKey<State<StatefulWidget>> get containerKey => widget.node.key;

  @override
  GlobalKey<State<StatefulWidget>> blockComponentKey = GlobalKey(debugLabel: TodoListBlockKeys.type);

  @override
  BlockComponentConfiguration get configuration => widget.configuration;

  @override
  Node get node => widget.node;

  bool get checked => widget.node.attributes[TodoListBlockKeys.checked] == true;
  bool _hover = false;

  void _toggle() {
    final tr = editorState.transaction..updateNode(node, {TodoListBlockKeys.checked: !checked});
    editorState.apply(tr, withUpdateSelection: false);
  }

  void _assign(String? personId) {
    final tr = editorState.transaction..updateNode(node, {assigneeAttribute: personId});
    editorState.apply(tr, withUpdateSelection: false);
  }

  void _pickPerson(BuildContext anchor) {
    final current = node.attributes[assigneeAttribute];
    showWMenu(
      context,
      anchor: globalRectOf(anchor),
      alignRight: true,
      width: 200,
      items: [
        for (final p in widget.people().values) WMenuItem(label: p.name, checked: p.id == current, onTap: () => _assign(p.id)),
        if (current != null) ...[const WMenuItem.divider(), WMenuItem(label: 'No one', icon: LucideIcons.userMinus, onTap: () => _assign(null))],
      ],
    );
  }

  @override
  Widget buildComponent(BuildContext context, {bool withBackgroundColor = true}) {
    final t = widget.tokens;
    final textDirection = calculateTextDirection(layoutDirection: Directionality.maybeOf(context));
    final person = widget.people()[node.attributes[assigneeAttribute]];

    Widget child = MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        textDirection: textDirection,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3, right: 10),
            child: _TodoBox(checked: checked, tokens: t, onTap: editorState.editable ? _toggle : null),
          ),
          Expanded(
            child: AppFlowyRichText(
              key: forwardKey,
              delegate: this,
              node: widget.node,
              editorState: editorState,
              textAlign: alignment?.toTextAlign ?? textAlign,
              placeholderText: placeholderText,
              textDirection: textDirection,
              textSpanDecorator: (textSpan) => textSpan
                  .updateTextStyle(textStyleWithTextSpan())
                  .updateTextStyle(checked ? TextStyle(color: t.t2, decoration: TextDecoration.lineThrough, decorationColor: t.t2) : null),
              placeholderTextSpanDecorator: (textSpan) => textSpan.updateTextStyle(placeholderTextStyleWithTextSpan(textSpan: textSpan)),
              cursorColor: editorState.editorStyle.cursorColor,
              selectionColor: editorState.editorStyle.selectionColor,
              cursorWidth: editorState.editorStyle.cursorWidth,
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 22,
            height: 24,
            child: Builder(
              builder: (anchor) => person != null
                  ? Pressable(
                      onTap: () => _pickPerson(anchor),
                      radius: 11,
                      label: 'For ${person.name}',
                      builder: (context, s) => Center(
                        child: Avatar(name: person.name, color: person.color, size: 22),
                      ),
                    )
                  : AnimatedOpacity(
                      opacity: _hover ? 1 : 0,
                      duration: WMotion.fast,
                      child: IgnorePointer(
                        ignoring: !_hover,
                        child: Pressable(
                          onTap: () => _pickPerson(anchor),
                          radius: 11,
                          label: 'Give this to someone',
                          builder: (context, s) => Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(color: s.hovered ? t.f3 : t.f2, shape: BoxShape.circle),
                            child: Icon(LucideIcons.userPlus, size: 12, color: t.t2),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );

    child = Container(key: blockComponentKey, padding: padding, decoration: withBackgroundColor ? decoration : null, child: child);

    return BlockSelectionContainer(
      node: node,
      delegate: this,
      listenable: editorState.selectionNotifier,
      remoteSelection: editorState.remoteSelections,
      blockColor: editorState.editorStyle.selectionColor,
      supportTypes: const [BlockSelectionType.block],
      child: child,
    );
  }
}

class _TodoBox extends StatelessWidget {
  const _TodoBox({required this.checked, required this.tokens, required this.onTap});
  final bool checked;
  final WrenTokens tokens;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    return Pressable(
      onTap: onTap,
      radius: 9,
      pressScale: .9,
      label: checked ? 'Done' : 'Not done',
      builder: (context, s) => AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: WMotion.easeOut,
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          color: checked ? t.accent : Colors.transparent,
          shape: BoxShape.circle,
          border: Border.all(color: checked ? t.accent : (s.hovered ? t.t2 : t.t3), width: 1.5),
        ),
        child: AnimatedScale(
          scale: checked ? 1 : 0,
          duration: const Duration(milliseconds: 260),
          curve: WMotion.spring,
          child: const Icon(LucideIcons.check, size: 11, color: Colors.white),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Table. Uses the editor's own table data (cells in column order, one
// paragraph in each), so its shortcuts and the Markdown export keep working.
// Only the look is ours: no boxes, hairlines between rows, a quiet top row.
// ---------------------------------------------------------------------------

Node? tableCell(Node table, int col, int row) {
  for (final n in table.children) {
    if (n.attributes[TableCellBlockKeys.colPosition] == col && n.attributes[TableCellBlockKeys.rowPosition] == row) return n;
  }
  return null;
}

class DocTableBlockBuilder extends BlockComponentBuilder {
  DocTableBlockBuilder({required this.editorState, required this.tokens});
  final EditorState editorState;
  final WrenTokens tokens;

  @override
  BlockComponentWidget build(BlockComponentContext blockComponentContext) {
    final node = blockComponentContext.node;
    return DocTableBlock(key: node.key, node: node, configuration: configuration, editorState: editorState, tokens: tokens);
  }

  @override
  BlockComponentValidate get validate => (node) {
    final cols = node.attributes[TableBlockKeys.colsLen], rows = node.attributes[TableBlockKeys.rowsLen];
    return cols is int && rows is int && cols > 0 && rows > 0 && node.children.length == cols * rows;
  };
}

class DocTableBlock extends BlockComponentStatefulWidget {
  const DocTableBlock({super.key, required super.node, required super.configuration, required this.editorState, required this.tokens});
  final EditorState editorState;
  final WrenTokens tokens;

  @override
  State<DocTableBlock> createState() => _DocTableBlockState();
}

class _DocTableBlockState extends State<DocTableBlock> with SelectableMixin {
  final _tableKey = GlobalKey();
  bool _hover = false;

  Node get node => widget.node;
  EditorState get editorState => widget.editorState;
  int get _cols => node.attributes[TableBlockKeys.colsLen] as int;
  int get _rows => node.attributes[TableBlockKeys.rowsLen] as int;

  /// The cell the cursor is in, if it is in this table.
  (int col, int row)? get _cursorCell {
    final path = editorState.selection?.start.path;
    if (path == null) return null;
    final mine = node.path;
    if (path.length <= mine.length) return null;
    for (var i = 0; i < mine.length; i++) {
      if (path[i] != mine[i]) return null;
    }
    final cell = node.children.elementAtOrNull(path[mine.length]);
    if (cell == null) return null;
    return (cell.attributes[TableCellBlockKeys.colPosition] as int, cell.attributes[TableCellBlockKeys.rowPosition] as int);
  }

  void _menu(BuildContext anchor) {
    final at = _cursorCell;
    final col = at?.$1 ?? _cols - 1, row = at?.$2 ?? _rows - 1;
    showWMenu(
      context,
      anchor: globalRectOf(anchor),
      alignRight: true,
      width: 200,
      items: [
        WMenuItem(label: 'Add a row', icon: LucideIcons.rows3, onTap: () => TableActions.add(node, row + 1, editorState, TableDirection.row)),
        WMenuItem(label: 'Add a column', icon: LucideIcons.columns3, onTap: () => TableActions.add(node, col + 1, editorState, TableDirection.col)),
        const WMenuItem.divider(),
        WMenuItem(
          label: at == null ? 'Delete the last row' : 'Delete this row',
          onTap: _rows > 1 ? () => TableActions.delete(node, row, editorState, TableDirection.row) : null,
        ),
        WMenuItem(
          label: at == null ? 'Delete the last column' : 'Delete this column',
          onTap: _cols > 1 ? () => TableActions.delete(node, col, editorState, TableDirection.col) : null,
        ),
        WMenuItem(label: 'Delete the table', icon: LucideIcons.trash2, danger: true, onTap: () => editorState.apply(editorState.transaction..deleteNode(node))),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final cols = _cols, rows = _rows;
    Widget child = Table(
      key: _tableKey,
      columnWidths: {for (var c = 0; c < cols; c++) c: FlexColumnWidth(cols == 1 ? 1 : (c == 0 ? 26 : 74 / (cols - 1)))},
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      children: [
        for (var r = 0; r < rows; r++)
          TableRow(
            decoration: r == 0
                ? null
                : BoxDecoration(
                    border: Border(top: BorderSide(color: t.line)),
                  ),
            children: [
              for (var c = 0; c < cols; c++)
                switch (tableCell(node, c, r)) {
                  final Node cell => editorState.renderer.build(context, cell),
                  null => const SizedBox.shrink(),
                },
            ],
          ),
      ],
    );

    child = MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: child),
          if (editorState.editable)
            Positioned(
              right: 0,
              top: -4,
              child: AnimatedOpacity(
                opacity: _hover ? 1 : 0,
                duration: WMotion.fast,
                child: Builder(
                  builder: (anchor) => Pressable(
                    onTap: _hover ? () => _menu(anchor) : null,
                    radius: 6,
                    label: 'Table',
                    builder: (context, s) => Container(
                      width: 24,
                      height: 20,
                      decoration: BoxDecoration(color: s.hovered ? t.f3 : t.f2, borderRadius: BorderRadius.circular(6)),
                      child: Icon(LucideIcons.ellipsis, size: 14, color: t.t2),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    return BlockSelectionContainer(
      node: node,
      delegate: this,
      listenable: editorState.selectionNotifier,
      remoteSelection: editorState.remoteSelections,
      blockColor: editorState.editorStyle.selectionColor,
      supportTypes: const [BlockSelectionType.block],
      child: child,
    );
  }

  RenderBox get _box => context.findRenderObject()! as RenderBox;

  @override
  Position start() => Position(path: node.path, offset: 0);

  @override
  Position end() => Position(path: node.path, offset: 1);

  @override
  Position getPositionInOffset(Offset start) => end();

  @override
  List<Rect> getRectsInSelection(Selection selection, {bool shiftWithBaseOffset = false}) {
    final table = _tableKey.currentContext?.findRenderObject();
    if (table is RenderBox) {
      return [(shiftWithBaseOffset ? table.localToGlobal(Offset.zero, ancestor: _box) : Offset.zero) & table.size];
    }
    return [Offset.zero & _box.size];
  }

  @override
  Selection getSelectionInRange(Offset start, Offset end) => Selection.single(path: node.path, startOffset: 0, endOffset: 1);

  @override
  bool get shouldCursorBlink => false;

  @override
  CursorStyle get cursorStyle => CursorStyle.cover;

  @override
  Offset localToGlobal(Offset offset, {bool shiftWithBaseOffset = false}) => _box.localToGlobal(offset);

  @override
  Rect getBlockRect({bool shiftWithBaseOffset = false}) => getRectsInSelection(Selection.invalid()).first;

  @override
  Rect? getCursorRectInPosition(Position position, {bool shiftWithBaseOffset = false}) {
    final size = _box.size;
    return Rect.fromLTWH(-size.width / 2, 0, size.width, size.height);
  }
}

class DocTableCellBlockBuilder extends BlockComponentBuilder {
  DocTableCellBlockBuilder({required this.editorState});
  final EditorState editorState;

  @override
  BlockComponentWidget build(BlockComponentContext blockComponentContext) {
    final node = blockComponentContext.node;
    return DocTableCellBlock(key: node.key, node: node, configuration: configuration, editorState: editorState);
  }

  @override
  BlockComponentValidate get validate =>
      (node) => node.children.isNotEmpty;
}

class DocTableCellBlock extends BlockComponentStatefulWidget {
  const DocTableCellBlock({super.key, required super.node, required super.configuration, required this.editorState});
  final EditorState editorState;

  @override
  State<DocTableCellBlock> createState() => _DocTableCellBlockState();
}

class _DocTableCellBlockState extends State<DocTableCellBlock> {
  @override
  Widget build(BuildContext context) => widget.editorState.renderer.build(context, widget.node.children.first);
}
