import 'package:flutter/material.dart';

import '../../../theme/tokens.dart';
import '../../../widgets/icons.dart';
import '../../../widgets/pressable.dart';
import '../../../widgets/surfaces.dart';

/// Opens a small floating panel next to the widget that owns [context].
///
/// It opens under the widget, or above it when there is no room. A click
/// outside or the Escape key closes it. Returns what the panel was closed
/// with (see [closePop]).
Future<T?> showPop<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  double width = 240,
  bool alignRight = false,
  Rect? anchor,
}) {
  final nav = Navigator.of(context);
  final navBox = nav.context.findRenderObject()! as RenderBox;
  Rect at;
  if (anchor != null) {
    at = navBox.globalToLocal(anchor.topLeft) & anchor.size;
  } else {
    final box = context.findRenderObject()! as RenderBox;
    at = box.localToGlobal(Offset.zero, ancestor: navBox) & box.size;
  }
  return nav.push(_PopRoute<T>(anchor: at, width: width, alignRight: alignRight, builder: builder));
}

void closePop<T>(BuildContext context, [T? result]) => Navigator.of(context).pop(result);

class _PopRoute<T> extends PopupRoute<T> {
  _PopRoute({required this.anchor, required this.width, required this.alignRight, required this.builder});

  final Rect anchor;
  final double width;
  final bool alignRight;
  final WidgetBuilder builder;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Close';

  @override
  Duration get transitionDuration => WMotion.open;

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 110);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    return SizedBox(
      width: width,
      child: Material(
        type: MaterialType.transparency,
        child: PopPanel(radius: 12, child: builder(context)),
      ),
    );
  }

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    final fade = CurvedAnimation(parent: animation, curve: const Interval(0, .55, curve: Curves.easeOut), reverseCurve: Curves.easeIn);
    final grow = CurvedAnimation(parent: animation, curve: WMotion.spring, reverseCurve: Curves.easeIn);
    return CustomSingleChildLayout(
      delegate: _PopPlace(anchor: anchor, alignRight: alignRight),
      child: FadeTransition(
        opacity: fade,
        child: ScaleTransition(
          scale: Tween(begin: .94, end: 1.0).animate(grow),
          alignment: alignRight ? Alignment.topRight : Alignment.topLeft,
          child: child,
        ),
      ),
    );
  }
}

class _PopPlace extends SingleChildLayoutDelegate {
  _PopPlace({required this.anchor, required this.alignRight});
  final Rect anchor;
  final bool alignRight;

  static const _gap = 6.0, _edge = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(maxWidth: constraints.maxWidth - _edge * 2, maxHeight: constraints.maxHeight - _edge * 2);

  @override
  Offset getPositionForChild(Size size, Size child) {
    var x = alignRight ? anchor.right - child.width : anchor.left;
    var y = anchor.bottom + _gap;
    if (y + child.height > size.height - _edge) {
      final above = anchor.top - _gap - child.height;
      y = above >= _edge ? above : size.height - _edge - child.height;
    }
    x = x.clamp(_edge, (size.width - _edge - child.width).clamp(_edge, double.infinity));
    return Offset(x, y < _edge ? _edge : y);
  }

  @override
  bool shouldRelayout(_PopPlace old) => old.anchor != anchor || old.alignRight != alignRight;
}

/// One line in a menu.
sealed class PopEntry<T> {
  const PopEntry();
}

class PopItem<T> extends PopEntry<T> {
  const PopItem({required this.label, required this.value, this.icon, this.leading, this.checked = false, this.danger = false, this.note});
  final String label;
  final T value;
  final IconData? icon;
  final Widget? leading;
  final bool checked, danger;
  final String? note;
}

class PopDivider<T> extends PopEntry<T> {
  const PopDivider();
}

class PopLabel<T> extends PopEntry<T> {
  const PopLabel(this.text);
  final String text;
}

/// Opens a menu next to the widget that owns [context] and returns the
/// value of the picked line, or null.
Future<T?> showPopMenu<T>(
  BuildContext context, {
  required List<PopEntry<T>> items,
  double width = 212,
  bool alignRight = false,
  Rect? anchor,
}) {
  return showPop<T>(
    context,
    width: width,
    alignRight: alignRight,
    anchor: anchor,
    builder: (context) => PopMenuBody<T>(items: items),
  );
}

class PopMenuBody<T> extends StatelessWidget {
  const PopMenuBody({super.key, required this.items});
  final List<PopEntry<T>> items;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(5),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final e in items)
            switch (e) {
              PopDivider<T>() => Container(height: 1, margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), color: t.line),
              PopLabel<T>(:final text) => Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 3),
                  child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong),
                ),
              PopItem<T>() => PopRow(
                  label: e.label,
                  icon: e.icon,
                  leading: e.leading,
                  checked: e.checked,
                  danger: e.danger,
                  note: e.note,
                  onTap: () => closePop<T>(context, e.value),
                ),
            },
        ],
      ),
    );
  }
}

/// A menu line: icon or tick, text, and a small note on the right.
class PopRow extends StatelessWidget {
  const PopRow({super.key, required this.label, this.icon, this.leading, this.checked = false, this.danger = false, this.active = false, this.note, this.onTap});
  final String label;
  final IconData? icon;
  final Widget? leading;
  final bool checked, danger;

  /// Reached with the arrow keys: shown like a row under the mouse.
  final bool active;
  final String? note;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final fg = danger ? t.bad : t.tx;
    return Pressable(
      onTap: onTap,
      radius: 7,
      selected: checked,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(color: s.hovered || active ? t.f2 : Colors.transparent, borderRadius: BorderRadius.circular(7)),
        child: Row(
          children: [
            if (leading != null)
              leading!
            else
              SizedBox(width: 16, child: icon == null ? null : Icon(icon, size: 14, color: danger ? t.bad : t.t2)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(height: 1.2, color: fg)),
            ),
            if (note != null) ...[
              const SizedBox(width: 8),
              Text(note!, style: t.caption),
            ],
            if (checked) ...[const SizedBox(width: 8), Icon(WIcons.check, size: 14, color: t.accentText)],
          ],
        ),
      ),
    );
  }
}
