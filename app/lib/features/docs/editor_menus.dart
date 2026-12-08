// What you can do to the text: turn a block into another kind, the "/" menu,
// the bar that shows over picked words, and the link box. All in the Wren
// look; the editor's own Material menus are not used.
import 'dart:math' as math;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../contacts/kit.dart';
import 'docs_models.dart';
import 'docs_seed.dart';
import 'docs_state.dart';
import 'editor_blocks.dart';

// ---------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------

/// A copy of [n] that keeps every block id, so a change of kind is not a
/// new block for the merge later.
Node _sameIds(Node n, {String? type, Map<String, dynamic>? attributes}) => Node(
      type: type ?? n.type,
      id: n.id,
      attributes: attributes ?? {...n.attributes},
      children: [for (final c in n.children) _sameIds(c)],
    );

Map<String, dynamic> _attributesFor(Node from, String type, int? level, [bool note = false]) => {
      blockComponentDelta: (from.delta ?? Delta()).toJson(),
      if (type == ParagraphBlockKeys.type && note) noteAttribute: true,
      if (type == HeadingBlockKeys.type) HeadingBlockKeys.level: level ?? 1,
      if (type == TodoListBlockKeys.type) TodoListBlockKeys.checked: from.attributes[TodoListBlockKeys.checked] == true,
      if (type == TodoListBlockKeys.type && from.attributes[assigneeAttribute] != null) assigneeAttribute: from.attributes[assigneeAttribute],
    };

bool _isKind(Node n, String type, int? level, [bool note = false]) =>
    n.type == type &&
    (type != HeadingBlockKeys.type || n.attributes[HeadingBlockKeys.level] == level) &&
    (type != ParagraphBlockKeys.type || (n.attributes[noteAttribute] == true) == note);

/// Turns the picked blocks into [type]. Doing it twice turns them back
/// into plain text. [note] makes a paragraph a small, quiet note.
void setBlockType(EditorState es, String type, {int? level, bool note = false}) {
  final selection = es.selection;
  if (selection == null) return;
  final nodes = es.getNodesInSelection(selection).where((n) => n.delta != null && !inTableCell(n)).toList();
  if (nodes.isEmpty) return;
  final back = nodes.every((n) => _isKind(n, type, level, note));
  final target = back ? ParagraphBlockKeys.type : type;
  final asNote = !back && note;
  final tr = es.transaction;
  for (final node in nodes) {
    if (_isKind(node, target, level, asNote)) continue;
    tr
      ..insertNode(node.path, _sameIds(node, type: target, attributes: _attributesFor(node, target, level, asNote)), deepCopy: false)
      ..deleteNode(node);
  }
  tr.afterSelection = selection;
  es.apply(tr);
}

/// The name of a block's kind, for the style button.
String blockLabel(Node? node) => switch (node?.type) {
      HeadingBlockKeys.type => 'Heading ${node!.attributes[HeadingBlockKeys.level] ?? 1}',
      BulletedListBlockKeys.type => 'List',
      NumberedListBlockKeys.type => 'Numbered',
      TodoListBlockKeys.type => 'To-do',
      QuoteBlockKeys.type => 'Quote',
      ParagraphBlockKeys.type when node!.attributes[noteAttribute] == true => 'Note',
      _ => 'Body',
    };

/// Is this text style on for the picked words (or at the cursor)?
bool inlineOn(EditorState es, String key) {
  final s = es.selection;
  if (s == null) return false;
  if (s.isCollapsed) {
    final toggled = es.toggledStyle[key];
    if (toggled is bool) return toggled;
    final delta = es.getNodeAtPath(s.start.path)?.delta;
    if (delta == null || s.start.offset == 0) return false;
    return delta.sliceAttributes(s.start.offset)?[key] == true;
  }
  return es.getNodesInSelection(s).allSatisfyInSelection(s, (delta) => delta.isNotEmpty && delta.everyAttributes((a) => a[key] == true));
}

/// The link under the picked words, if all of them share one.
String? linkIn(EditorState es, Selection s) {
  final node = es.getNodeAtPath(s.start.path);
  final delta = node?.delta;
  if (delta == null) return null;
  final n = s.normalized;
  final at = n.isCollapsed ? math.max(1, n.start.offset) : n.start.offset + 1;
  final href = delta.sliceAttributes(at)?[AppFlowyRichTextKeys.href];
  return href is String ? href : null;
}

/// Puts [text] in place of the picked words.
Future<void> replaceSelectionText(EditorState es, Selection selection, String text) async {
  final s = selection.normalized;
  if (s.isSingle) {
    final node = es.getNodeAtPath(s.start.path);
    if (node?.delta == null) return;
    final tr = es.transaction..replaceText(node!, s.start.offset, s.end.offset - s.start.offset, text);
    tr.afterSelection = Selection.single(path: node.path, startOffset: s.start.offset, endOffset: s.start.offset + text.length);
    await es.apply(tr);
    return;
  }
  await es.deleteSelection(s);
  final at = es.selection?.start ?? s.start;
  await es.insertTextAtPosition(text, position: at);
}

Future<void> _putBlocks(EditorState es, Node current, List<Node> blocks, {required Path Function(Path first) caret}) async {
  final empty = current.delta?.isEmpty ?? false;
  final first = empty ? current.path : current.path.next;
  final tr = es.transaction..insertNodes(first, blocks, deepCopy: false);
  if (empty) tr.deleteNode(current);
  tr.afterSelection = Selection.collapsed(Position(path: caret(first)));
  await es.apply(tr);
}

// ---------------------------------------------------------------------------
// The "/" menu
// ---------------------------------------------------------------------------

@immutable
class SlashItem {
  const SlashItem(this.label, this.icon, this.words, this.run);
  final String label;
  final IconData icon;
  final String words;
  final Future<void> Function(EditorState es, Node node) run;
}

Future<void> _turn(EditorState es, Node node, String type, {int? level, bool note = false}) async {
  if (node.delta?.isEmpty ?? false) {
    if (_isKind(node, type, level, note)) return;
    es.selection = Selection.collapsed(Position(path: node.path));
    setBlockType(es, type, level: level, note: note);
    return;
  }
  final block = Node(type: type, attributes: _attributesFor(Node(type: type), type, level, note));
  await _putBlocks(es, node, [block], caret: (first) => first);
}

final slashItems = <SlashItem>[
  SlashItem('Text', LucideIcons.type, 'text body paragraph plain', (es, n) => _turn(es, n, ParagraphBlockKeys.type)),
  SlashItem('Heading 1', LucideIcons.heading1, 'heading 1 h1 title big', (es, n) => _turn(es, n, HeadingBlockKeys.type, level: 1)),
  SlashItem('Heading 2', LucideIcons.heading2, 'heading 2 h2', (es, n) => _turn(es, n, HeadingBlockKeys.type, level: 2)),
  SlashItem('Heading 3', LucideIcons.heading3, 'heading 3 h3 small', (es, n) => _turn(es, n, HeadingBlockKeys.type, level: 3)),
  SlashItem('Bulleted list', LucideIcons.list, 'bulleted list bullets dots', (es, n) => _turn(es, n, BulletedListBlockKeys.type)),
  SlashItem('Numbered list', LucideIcons.listOrdered, 'numbered list numbers steps', (es, n) => _turn(es, n, NumberedListBlockKeys.type)),
  SlashItem('To-do list', LucideIcons.listTodo, 'to-do todo list task check box', (es, n) => _turn(es, n, TodoListBlockKeys.type)),
  SlashItem('Quote', LucideIcons.textQuote, 'quote', (es, n) => _turn(es, n, QuoteBlockKeys.type)),
  SlashItem('Small note', LucideIcons.textInitial, 'small note caption quiet', (es, n) => _turn(es, n, ParagraphBlockKeys.type, note: true)),
  SlashItem(
    'Divider',
    LucideIcons.minus,
    'divider line rule',
    (es, n) => _putBlocks(es, n, [dividerNode(), paragraphNode()], caret: (first) => first.next),
  ),
  SlashItem(
    'Table',
    LucideIcons.table,
    'table grid rows columns',
    (es, n) => _putBlocks(
      es,
      n,
      [
        tableOf([
          ['', '', ''],
          ['', '', ''],
        ]),
        paragraphNode(),
      ],
      caret: (first) => [...first, 0, 0],
    ),
  ),
];

/// Holds the state of the "/" menu. It is open from the moment "/" is typed
/// until a row is picked or the cursor leaves the words after the "/".
class SlashMenu extends ChangeNotifier {
  SlashMenu(this.es) {
    es.selectionNotifier.addListener(_sync);
  }

  final EditorState es;
  Path? _path;
  int _slash = 0;
  String query = '';
  int index = 0;

  bool get isOpen => _path != null;

  List<SlashItem> get items {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return slashItems;
    return slashItems.where((i) => i.label.toLowerCase().contains(q) || i.words.split(' ').any((w) => w.startsWith(q))).toList();
  }

  void open(Path path, int slashOffset) {
    _path = path;
    _slash = slashOffset;
    query = '';
    index = 0;
    notifyListeners();
  }

  void close() {
    if (_path == null) return;
    _path = null;
    notifyListeners();
  }

  void _sync() {
    final path = _path;
    if (path == null) return;
    final s = es.selection;
    final text = es.getNodeAtPath(path)?.delta?.toPlainText();
    if (s == null || !s.isCollapsed || !s.start.path.equals(path) || text == null || s.start.offset <= _slash || text.length <= _slash || text[_slash] != '/') {
      return close();
    }
    query = text.substring(_slash + 1, math.min(s.start.offset, text.length));
    if (query.length > 20 || (items.isEmpty && query.length > 5)) return close();
    index = index.clamp(0, math.max(0, items.length - 1));
    notifyListeners();
  }

  void move(int by) {
    final n = items.length;
    if (n == 0) return;
    index = (index + by) % n;
    notifyListeners();
  }

  Future<void> pick([SlashItem? item]) async {
    final path = _path;
    final list = items;
    item ??= list.isEmpty ? null : list[index.clamp(0, list.length - 1)];
    final node = path == null ? null : es.getNodeAtPath(path);
    final caret = es.selection?.start.offset;
    close();
    if (item == null || node == null || node.delta == null || caret == null) return;
    final tr = es.transaction..deleteText(node, _slash, math.max(0, caret - _slash));
    tr.afterSelection = Selection.collapsed(Position(path: node.path, offset: _slash));
    await es.apply(tr);
    final now = es.getNodeAtPath(node.path);
    if (now != null) await item.run(es, now);
  }

  /// Typing "/" opens the menu.
  CharacterShortcutEvent get typeEvent => CharacterShortcutEvent(
        key: 'show the slash menu',
        character: '/',
        handler: (es) async {
          final s = es.selection;
          if (s == null || !s.isCollapsed) return false;
          final node = es.getNodeAtPath(s.start.path);
          if (node == null || node.delta == null || inTableCell(node)) return false;
          final tr = es.transaction..insertText(node, s.start.offset, '/');
          tr.afterSelection = Selection.collapsed(Position(path: node.path, offset: s.start.offset + 1));
          await es.apply(tr);
          open(node.path, s.start.offset);
          return true;
        },
      );

  /// Arrow keys, Return and Escape go to the menu while it is open.
  List<CommandShortcutEvent> get keyEvents {
    CommandShortcutEvent on(String command, VoidCallback run) => CommandShortcutEvent(
          key: 'slash menu $command',
          command: command,
          getDescription: null,
          handler: (_) {
            if (!isOpen) return KeyEventResult.ignored;
            run();
            return KeyEventResult.handled;
          },
        );
    return [on('arrow down', () => move(1)), on('arrow up', () => move(-1)), on('enter', pick), on('tab', pick), on('escape', close)];
  }

  @override
  void dispose() {
    es.selectionNotifier.removeListener(_sync);
    super.dispose();
  }
}

class SlashMenuView extends StatelessWidget {
  const SlashMenuView({super.key, required this.menu});
  final SlashMenu menu;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return ListenableBuilder(
      listenable: menu,
      builder: (context, _) {
        final items = menu.items;
        return SizedBox(
          width: 232,
          child: PopPanel(
            radius: 11,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(5),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(9, 5, 9, 4),
                    child: Text(items.isEmpty ? 'No block with that name' : 'Blocks', style: t.captionStrong),
                  ),
                  for (var i = 0; i < items.length; i++)
                    Pressable(
                      onTap: () => menu.pick(items[i]),
                      radius: 7,
                      label: items[i].label,
                      builder: (context, s) {
                        final on = i == menu.index;
                        return AnimatedContainer(
                          duration: const Duration(milliseconds: 100),
                          height: 30,
                          padding: const EdgeInsets.symmetric(horizontal: 9),
                          decoration: BoxDecoration(
                            color: on ? t.accent : (s.hovered ? t.f2 : Colors.transparent),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Row(
                            children: [
                              Icon(items[i].icon, size: 15, color: on ? Colors.white : t.t2),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  items[i].label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.body.copyWith(color: on ? Colors.white : t.tx),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Placing a floating panel next to the text it belongs to
// ---------------------------------------------------------------------------

/// Puts [child] just under [anchor] (or over it when there is no room).
/// Use inside a Stack that covers the editor.
class Anchored extends StatelessWidget {
  const Anchored({super.key, required this.anchor, required this.child, this.gap = 8});
  final Rect anchor;
  final Widget child;
  final double gap;

  @override
  Widget build(BuildContext context) =>
      Positioned.fill(child: CustomSingleChildLayout(delegate: _Place(anchor, gap), child: child));
}

class _Place extends SingleChildLayoutDelegate {
  _Place(this.anchor, this.gap);
  final Rect anchor;
  final double gap;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(maxWidth: math.max(0, constraints.maxWidth - 24), maxHeight: math.max(0, constraints.maxHeight - 16));

  @override
  Offset getPositionForChild(Size size, Size child) {
    final x = anchor.left.clamp(12.0, math.max(12.0, size.width - child.width - 12)).toDouble();
    var y = anchor.bottom + gap;
    if (y + child.height > size.height - 8) y = anchor.top - gap - child.height;
    return Offset(x, y.clamp(8.0, math.max(8.0, size.height - child.height - 8)).toDouble());
  }

  @override
  bool shouldRelayout(_Place old) => old.anchor != anchor || old.gap != gap;
}

// ---------------------------------------------------------------------------
// Small format buttons (B, I, U...) used in the top bar and the floating bar
// ---------------------------------------------------------------------------

class FormatButton extends StatelessWidget {
  const FormatButton({super.key, required this.label, required this.child, this.onTap, this.active = false, this.width = 27});
  final String label;
  final Widget child;
  final VoidCallback? onTap;
  final bool active;
  final double width;

  /// A letter drawn in the style it stands for.
  factory FormatButton.letter(String letter, {Key? key, required String label, VoidCallback? onTap, bool active = false, TextStyle? style}) =>
      FormatButton(
        key: key,
        label: label,
        onTap: onTap,
        active: active,
        child: Builder(
          builder: (context) => Text(
            letter,
            style: TextStyle(fontSize: 13, height: 1, fontWeight: FontWeight.w600, color: active ? context.wt.accentText : context.wt.tx).merge(style),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 600),
      child: Pressable(
        onTap: onTap,
        radius: 6,
        label: label,
        selected: active,
        builder: (context, s) => AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: width,
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? t.f3 : (s.hovered ? t.f2 : Colors.transparent),
            borderRadius: BorderRadius.circular(6),
          ),
          child: IconTheme(data: IconThemeData(size: 14, color: active ? t.accentText : t.tx), child: child),
        ),
      ),
    );
  }
}

/// B, I, U, S, code. Rebuilds as the cursor moves.
class InlineFormatButtons extends StatelessWidget {
  const InlineFormatButtons({super.key, required this.es, this.more = false});
  final EditorState es;

  /// Also show strike-through and code.
  final bool more;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([es.selectionNotifier, es.toggledStyleNotifier]),
      builder: (context, _) {
        Widget letter(String l, String name, String key, TextStyle style) =>
            FormatButton.letter(l, label: name, active: inlineOn(es, key), style: style, onTap: () => es.toggleAttribute(key));
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            letter('B', 'Bold', AppFlowyRichTextKeys.bold, const TextStyle(fontWeight: FontWeight.w700)),
            letter('I', 'Italic', AppFlowyRichTextKeys.italic, const TextStyle(fontStyle: FontStyle.italic, fontWeight: FontWeight.w500)),
            letter('U', 'Underline', AppFlowyRichTextKeys.underline, const TextStyle(decoration: TextDecoration.underline)),
            if (more) ...[
              letter('S', 'Strike through', AppFlowyRichTextKeys.strikethrough, const TextStyle(decoration: TextDecoration.lineThrough)),
              FormatButton(
                label: 'Code',
                active: inlineOn(es, AppFlowyRichTextKeys.code),
                onTap: () => es.toggleAttribute(AppFlowyRichTextKeys.code),
                child: const Icon(LucideIcons.code),
              ),
            ],
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// The bar over picked words
// ---------------------------------------------------------------------------

class SelectionBar extends StatefulWidget {
  const SelectionBar({super.key, required this.es, required this.ai, required this.voice, required this.onLink, required this.onComment});
  final EditorState es;
  final DocAi? ai;
  final DocVoice? voice;
  final VoidCallback onLink;
  final VoidCallback onComment;

  @override
  State<SelectionBar> createState() => _SelectionBarState();
}

class _SelectionBarState extends State<SelectionBar> {
  final _ask = TextEditingController();
  final _askFocus = FocusNode();
  bool _busy = false;
  bool _holding = false;
  String? _error;

  EditorState get es => widget.es;

  @override
  void initState() {
    super.initState();
    _askFocus.addListener(_hold);
  }

  /// While the ask field has the keyboard, the editor must keep its picked
  /// words. The editor has a counter for exactly that.
  void _hold() {
    if (_askFocus.hasFocus == _holding) return;
    _holding = _askFocus.hasFocus;
    _holding ? keepEditorFocusNotifier.increase() : keepEditorFocusNotifier.decrease();
  }

  @override
  void dispose() {
    _askFocus.removeListener(_hold);
    if (_holding) keepEditorFocusNotifier.decrease();
    _ask.dispose();
    _askFocus.dispose();
    super.dispose();
  }

  String get _picked {
    final s = es.selection;
    return s == null ? '' : es.getTextInSelection(s).join('\n');
  }

  Future<void> _rewrite(String ask) async {
    final ai = widget.ai, s = es.selection;
    if (ai == null || s == null || ask.trim().isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final out = await ai.rewrite(_picked, ask.trim());
      if (!mounted) return;
      await replaceSelectionText(es, s, out);
      _ask.clear();
    } catch (_) {
      if (mounted) setState(() => _error = 'That did not work. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final ai = widget.ai, voice = widget.voice;
    final separator = Container(width: 1, height: 14, margin: const EdgeInsets.symmetric(horizontal: 4), color: t.line2);

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 472),
      child: PopPanel(
        radius: 12,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  InlineFormatButtons(es: es, more: true),
                  separator,
                  ListenableBuilder(
                    listenable: es.selectionNotifier,
                    builder: (context, _) => FormatButton(
                      label: 'Link',
                      active: es.selection != null && linkIn(es, es.selection!) != null,
                      onTap: widget.onLink,
                      child: const Icon(LucideIcons.link),
                    ),
                  ),
                  const Spacer(),
                  Flexible(flex: 0, child: WButton(label: 'Comment', icon: LucideIcons.messageSquare, onTap: widget.onComment)),
                ],
              ),
              const SizedBox(height: 8),
              if (_busy)
                SizedBox(
                  height: 62,
                  child: Row(
                    children: [
                      const SizedBox(width: 6),
                      Icon(LucideIcons.sparkle, size: 14, color: t.accentText),
                      const SizedBox(width: 8),
                      const Flexible(child: ShimmerText('Rewriting…')),
                      const Spacer(),
                      Flexible(child: Text(ai?.modelLabel ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption)),
                      const SizedBox(width: 6),
                    ],
                  ),
                )
              else ...[
                Row(
                  children: [
                    for (final (label, icon, ask) in const [
                      ('Shorter', LucideIcons.textAlignStart, DocAi.shorter),
                      ('Fix writing', LucideIcons.check, DocAi.fix),
                      ('Translate', LucideIcons.languages, DocAi.translate),
                    ]) ...[
                      Expanded(
                        child: Gate(
                          on: ai != null,
                          hint: 'AI is not set up yet',
                          child: WButton(label: label, icon: icon, expand: true, onTap: () => _rewrite(ask)),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Gate(
                        on: voice != null,
                        hint: 'No voice is set up yet',
                        child: WButton(label: 'Read aloud', icon: LucideIcons.volume2, expand: true, onTap: () => voice?.speak(_picked)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Gate(
                  on: ai != null,
                  hint: 'AI is not set up yet',
                  child: WField(
                    controller: _ask,
                    focusNode: _askFocus,
                    height: 30,
                    radius: 8,
                    padding: const EdgeInsets.only(left: 9, right: 6),
                    hint: 'Ask AI to change this',
                    leading: Icon(LucideIcons.sparkle, size: 14, color: t.accentText),
                    trailing: const [Kbd('Return')],
                    onSubmitted: _rewrite,
                  ),
                ),
              ],
              if (ai == null || _error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 7, 4, 0),
                  child: Text(
                    _error ?? 'AI is not set up yet. You can still format, link and comment.',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption.copyWith(color: _error != null ? t.bad : t.t2),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The link box
// ---------------------------------------------------------------------------

class LinkBox extends StatefulWidget {
  const LinkBox({super.key, required this.current, required this.onApply, required this.onRemove, required this.onOpen, required this.onClose});

  /// The link that is there now, or null.
  final String? current;
  final ValueChanged<String> onApply;
  final VoidCallback onRemove;
  final VoidCallback onOpen;
  final VoidCallback onClose;

  @override
  State<LinkBox> createState() => _LinkBoxState();
}

class _LinkBoxState extends State<LinkBox> {
  late final _url = TextEditingController(text: widget.current ?? '');

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  void _apply() {
    var url = _url.text.trim();
    if (url.isEmpty) return widget.onRemove();
    if (!url.contains('://') && !url.startsWith('mailto:')) url = 'https://$url';
    widget.onApply(url);
  }

  @override
  Widget build(BuildContext context) {
    final has = widget.current != null;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): widget.onClose},
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: PopPanel(
          radius: 12,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: WField(
                        controller: _url,
                        autofocus: true,
                        height: 30,
                        radius: 8,
                        padding: const EdgeInsets.only(left: 9, right: 6),
                        hint: 'Paste or type a link',
                        leading: Icon(LucideIcons.link, size: 14, color: context.wt.t2),
                        onSubmitted: (_) => _apply(),
                      ),
                    ),
                    const SizedBox(width: 6),
                    WButton(label: has ? 'Change' : 'Add link', primary: true, height: 30, radius: 8, onTap: _apply),
                  ],
                ),
                if (has) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(child: WButton(label: 'Open link', icon: LucideIcons.externalLink, expand: true, onTap: widget.onOpen)),
                      const SizedBox(width: 6),
                      Expanded(child: WButton(label: 'Remove link', icon: LucideIcons.unlink, expand: true, onTap: widget.onRemove)),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
