import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/pressable.dart';
import 'board_look.dart';
import 'board_models.dart';

/// What a click or a drag on the board does.
enum BoardTool {
  select('Move and pick', 'V', WIcons.cursor),
  topic('Mind map topic', 'M', WIcons.mindMap),
  note('Sticky note', 'N', WIcons.stickyNote),
  text('Text', 'T', WIcons.type),
  box('Box', 'R', WIcons.shapeBox),
  ellipse('Circle', 'O', WIcons.shapeCircle),
  arrow('Arrow', 'A', WIcons.arrowUpRight),
  pen('Pen', 'P', WIcons.penNib);

  const BoardTool(this.label, this.letter, this.icon);
  final String label, letter;
  final IconData icon;

  BoardItemType? get makes => BoardItemType.values.asNameMap()[name];

  /// A short line that says how to use it.
  String get how => switch (this) {
    select => 'Drag to move around. Hold Shift and drag to pick many.',
    topic => 'Click where the mind map starts.',
    note || text => 'Click where it goes.',
    box || ellipse => 'Click, or drag to size it.',
    arrow => 'Drag from one thing to another.',
    pen => 'Draw. Press Escape when you are done.',
  };
}

/// The glass under the board's bars. Its shadow is small, so it does not
/// darken the things on the board next to it.
class BoardPanel extends StatelessWidget {
  const BoardPanel({super.key, required this.child, this.radius = 13, this.padding = EdgeInsets.zero});
  final Widget child;
  final double radius;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final t = context.wt, r = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: t.dark ? .34 : .13), blurRadius: 18, offset: const Offset(0, 5))],
      ),
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
          child: DecoratedBox(
            decoration: BoxDecoration(color: t.pop, borderRadius: r, border: Border.all(color: t.glassRim, width: .5)),
            child: Padding(padding: padding, child: child),
          ),
        ),
      ),
    );
  }
}

/// One square button of the board's bars.
class BoardButton extends StatelessWidget {
  const BoardButton({super.key, required this.icon, required this.label, this.hint, this.onTap, this.active = false, this.size = 34});
  final IconData icon;
  final String label;

  /// The key for it, shown after the label.
  final String? hint;
  final VoidCallback? onTap;
  final bool active;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Tooltip(
      message: hint == null ? label : '$label   $hint',
      preferBelow: false,
      waitDuration: const Duration(milliseconds: 350),
      child: Pressable(
        onTap: onTap,
        radius: 9,
        label: label,
        selected: active,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: active ? t.accent : (s.pressed ? t.f3 : (s.hovered ? t.f2 : t.f2.withValues(alpha: 0))),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, size: 17, color: active ? Colors.white : (onTap == null ? t.t3.withValues(alpha: .5) : t.tx)),
        ),
      ),
    );
  }
}

class _Gap extends StatelessWidget {
  const _Gap();
  @override
  Widget build(BuildContext context) => Container(width: 1, height: 20, margin: const EdgeInsets.symmetric(horizontal: 6), color: context.wt.line2);
}

/// The bar with the tools, at the bottom of the board.
class BoardToolbar extends StatelessWidget {
  const BoardToolbar({super.key, required this.tool, required this.onTool, this.onUndo, this.onRedo, required this.command});
  final BoardTool tool;
  final ValueChanged<BoardTool> onTool;
  final VoidCallback? onUndo, onRedo;

  /// "⌘" or "Ctrl+".
  final String command;

  /// How wide the bar is, to know what fits next to it.
  static const width = 8 * 36.0 + 2 * 34 + 13 + 12;

  @override
  Widget build(BuildContext context) => BoardPanel(
    radius: 15,
    padding: const EdgeInsets.all(6),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final b in BoardTool.values)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 1),
            child: BoardButton(icon: b.icon, label: b.label, hint: b.letter, active: b == tool, onTap: () => onTool(b)),
          ),
        const _Gap(),
        BoardButton(icon: WIcons.undo, label: 'Undo', hint: '${command}Z', onTap: onUndo),
        BoardButton(icon: WIcons.redo, label: 'Redo', hint: command == '⌘' ? '⇧⌘Z' : 'Ctrl+Shift+Z', onTap: onRedo),
      ],
    ),
  );
}

/// Zoom out, how big it is now, zoom in, and show everything.
class BoardZoomBar extends StatelessWidget {
  const BoardZoomBar({super.key, required this.zoom, required this.onZoom, required this.onReset, required this.onFit, required this.command});
  final double zoom;
  final ValueChanged<double> onZoom;
  final VoidCallback onReset, onFit;
  final String command;

  static const width = 170.0;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return BoardPanel(
      radius: 13,
      padding: const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BoardButton(icon: WIcons.minus, label: 'Zoom out', hint: '$command−', size: 28, onTap: () => onZoom(1 / 1.25)),
          Tooltip(
            message: 'Back to 100%   ${command}0',
            preferBelow: false,
            waitDuration: const Duration(milliseconds: 350),
            child: Pressable(
              onTap: onReset,
              label: 'Zoom ${(zoom * 100).round()}%',
              radius: 7,
              builder: (context, s) => Container(
                width: 50,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: s.hovered ? t.f2 : null, borderRadius: BorderRadius.circular(7)),
                child: Text('${(zoom * 100).round()}%', style: t.label.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ),
          ),
          BoardButton(icon: WIcons.plus, label: 'Zoom in', hint: '$command+', size: 28, onTap: () => onZoom(1.25)),
          const _Gap(),
          BoardButton(icon: WIcons.fitScreen, label: 'Show everything', hint: '⇧1', size: 28, onTap: onFit),
        ],
      ),
    );
  }
}

/// A row of colours to pick from.
class ColorRow extends StatelessWidget {
  const ColorRow({super.key, required this.value, required this.onPick, required this.colorOf});
  final int? value;
  final ValueChanged<int> onPick;
  final Color Function(int) colorOf;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var i = 0; i < BoardColor.names.length; i++)
        Tooltip(
          message: BoardColor.names[i],
          preferBelow: false,
          waitDuration: const Duration(milliseconds: 350),
          child: Pressable(
            onTap: () => onPick(i),
            radius: 13,
            pressScale: .9,
            label: BoardColor.names[i],
            selected: value == i,
            builder: (context, s) => SizedBox(
              width: 26,
              height: 28,
              child: Center(
                child: AnimatedContainer(
                  duration: WMotion.fast,
                  curve: WMotion.easeOut,
                  width: s.hovered || value == i ? 20 : 17,
                  height: s.hovered || value == i ? 20 : 17,
                  decoration: BoxDecoration(color: colorOf(i), shape: BoxShape.circle),
                  child: value == i ? Icon(WIcons.check, size: 11, color: colorOf(i).computeLuminance() > .45 ? BoardLook.noteInk : Colors.white) : null,
                ),
              ),
            ),
          ),
        ),
    ],
  );
}

/// The bar over what is picked: its colour, a new branch, delete.
class PickedBar extends StatelessWidget {
  const PickedBar({super.key, required this.color, required this.colorOf, required this.onColor, this.onBranch, required this.onDelete});
  final int? color;
  final Color Function(int) colorOf;
  final ValueChanged<int> onColor;
  final VoidCallback? onBranch;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) => FittedBox(fit: BoxFit.scaleDown, child: _bar(context));

  Widget _bar(BuildContext context) => BoardPanel(
    radius: 12,
    child: Padding(
      padding: const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onBranch != null) ...[
            WButton(label: 'Branch', icon: WIcons.plus, height: 28, radius: 8, onTap: onBranch),
            const SizedBox(width: 6),
          ],
          ColorRow(value: color, onPick: onColor, colorOf: colorOf),
          const SizedBox(width: 4),
          BoardButton(icon: WIcons.trash, label: 'Delete', size: 28, onTap: onDelete),
        ],
      ),
    ),
  );
}

/// Puts its child centred over [target] or under it, where it covers less of
/// [others], and never outside the board.
class NearTarget extends SingleChildLayoutDelegate {
  const NearTarget(this.target, {this.others = const [], this.gap = 14, this.bottomRoom = 70});
  final Rect target;
  final List<Rect> others;
  final double gap, bottomRoom;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints(maxWidth: (constraints.maxWidth - 16).clamp(0, double.infinity), maxHeight: constraints.maxHeight);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    const edge = 8.0;
    final x = (target.center.dx - childSize.width / 2).clamp(edge, (size.width - childSize.width - edge).clamp(edge, double.infinity));
    final lowest = (size.height - childSize.height - bottomRoom).clamp(edge, double.infinity);
    final over = target.top - gap - childSize.height, under = target.bottom + gap;
    double covered(double y) {
      final me = Offset(x, y) & childSize;
      var sum = 0.0;
      for (final o in others) {
        final both = me.intersect(o);
        if (both.width > 0 && both.height > 0) sum += both.width * both.height;
      }
      return sum;
    }

    final fitsOver = over >= edge, fitsUnder = under <= lowest;
    final y = fitsOver && (!fitsUnder || covered(over) <= covered(under)) ? over : under;
    return Offset(x, y.clamp(edge, lowest));
  }

  @override
  bool shouldRelayout(NearTarget old) => old.target != target || !listEquals(old.others, others) || old.gap != gap || old.bottomRoom != bottomRoom;
}
