// Small local helpers that the shared widgets do not have yet: a pop-up
// menu, a sheet, and a "not set up yet" gate. Used by Contacts and Docs.
// They only use the shared tokens and surfaces, so they can move to
// lib/widgets later without changes.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';

/// Where a widget sits in the window, for anchoring a menu to it.
Rect globalRectOf(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// One row of a pop-up menu.
@immutable
class WMenuItem {
  const WMenuItem({required this.label, this.icon, this.onTap, this.danger = false, this.hint, this.checked = false}) : divider = false;

  /// A thin line between groups of rows.
  const WMenuItem.divider()
      : label = '',
        icon = null,
        onTap = null,
        danger = false,
        hint = null,
        checked = false,
        divider = true;

  final String label;
  final IconData? icon;

  /// Null means the row is off. [hint] then says why.
  final VoidCallback? onTap;
  final bool danger;
  final String? hint;
  final bool checked;
  final bool divider;
}

/// Opens a Mac-style pop-up menu just under [anchor] (window coordinates).
/// Closes on pick, on a click outside and on Escape.
Future<void> showWMenu(
  BuildContext context, {
  required Rect anchor,
  required List<WMenuItem> items,
  double width = 220,
  bool alignRight = false,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierColor: Colors.transparent,
    barrierDismissible: true,
    barrierLabel: 'Close menu',
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (context, _, _) => CustomSingleChildLayout(
      delegate: _MenuPlace(anchor: anchor, alignRight: alignRight),
      child: SizedBox(width: width, child: _MenuPanel(items: items)),
    ),
    transitionBuilder: (context, a, _, child) {
      final curved = CurvedAnimation(parent: a, curve: WMotion.spring, reverseCurve: Curves.easeIn);
      return FadeTransition(
        opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
        child: Transform.translate(
          offset: Offset(0, -6 * (1 - curved.value)),
          child: Transform.scale(
            scale: .94 + .06 * curved.value,
            alignment: Alignment((anchor.center.dx / MediaQuery.sizeOf(context).width) * 2 - 1, -1),
            child: child,
          ),
        ),
      );
    },
  );
}

class _MenuPlace extends SingleChildLayoutDelegate {
  _MenuPlace({required this.anchor, required this.alignRight});
  final Rect anchor;
  final bool alignRight;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size child) {
    var x = alignRight ? anchor.right - child.width : anchor.left;
    var y = anchor.bottom + 4;
    if (y + child.height > size.height - 8) y = anchor.top - 4 - child.height;
    x = x.clamp(8.0, math.max(8.0, size.width - child.width - 8));
    y = y.clamp(8.0, math.max(8.0, size.height - child.height - 8));
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_MenuPlace old) => old.anchor != anchor || old.alignRight != alignRight;
}

class _MenuPanel extends StatelessWidget {
  const _MenuPanel({required this.items});
  final List<WMenuItem> items;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Material(
      type: MaterialType.transparency,
      child: PopPanel(
        radius: 11,
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in items)
                if (item.divider)
                  Container(height: 1, margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4), color: t.line)
                else
                  _MenuRow(item: item),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.item});
  final WMenuItem item;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final off = item.onTap == null;
    final fg = off ? t.t3 : (item.danger ? t.bad : t.tx);
    return Pressable(
      onTap: off
          ? null
          : () {
              Navigator.of(context).pop();
              item.onTap!();
            },
      radius: 7,
      label: item.label,
      builder: (context, s) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        constraints: const BoxConstraints(minHeight: 30),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(color: s.hovered || s.focused ? t.f2 : Colors.transparent, borderRadius: BorderRadius.circular(7)),
        child: Row(
          children: [
            if (item.icon != null) ...[Icon(item.icon, size: 15, color: off ? t.t3 : (item.danger ? t.bad : t.t2)), const SizedBox(width: 9)],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(item.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(height: 1.25, color: fg)),
                  if (off && item.hint != null) Text(item.hint!, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.caption.copyWith(color: t.t3)),
                ],
              ),
            ),
            if (item.checked) Icon(LucideIcons.check, size: 14, color: t.accentText),
          ],
        ),
      ),
    );
  }
}

/// Opens a sheet in the middle of the window over a dim layer.
/// Closes on a click outside and on Escape; the result is then null.
Future<T?> showWSheet<T>(BuildContext context, {required WidgetBuilder builder, double width = 420}) {
  final t = context.wt;
  return showGeneralDialog<T>(
    context: context,
    barrierColor: t.scrim,
    barrierDismissible: true,
    barrierLabel: 'Close',
    transitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (context, _, _) => Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: Material(type: MaterialType.transparency, child: PopPanel(child: Builder(builder: builder))),
        ),
      ),
    ),
    transitionBuilder: (context, a, _, child) {
      final curved = CurvedAnimation(parent: a, curve: WMotion.spring, reverseCurve: Curves.easeIn);
      return FadeTransition(
        opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
        child: Transform.translate(
          offset: Offset(0, -6 * (1 - curved.value)),
          child: Transform.scale(scale: .94 + .06 * curved.value, child: child),
        ),
      );
    },
  );
}

/// The usual inside of a sheet: a title, a short note, the fields, and the
/// buttons on the right.
class WSheetBody extends StatelessWidget {
  const WSheetBody({super.key, required this.title, this.note, this.children = const [], this.actions = const []});
  final String title;
  final String? note;
  final List<Widget> children;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: t.title),
          if (note != null) ...[const SizedBox(height: 4), Text(note!, style: t.body.copyWith(color: t.t2))],
          if (children.isNotEmpty) const SizedBox(height: 14),
          ...children,
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              for (var i = 0; i < actions.length; i++) ...[if (i > 0) const SizedBox(width: 8), Flexible(child: actions[i])],
            ],
          ),
        ],
      ),
    );
  }
}

/// A caption over a field, for sheets.
class WLabeled extends StatelessWidget {
  const WLabeled({super.key, required this.label, required this.child});
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(left: 2, bottom: 4), child: Text(label, style: t.captionStrong)),
          child,
        ],
      ),
    );
  }
}

/// Asks "are you sure?". True when the person confirms.
Future<bool> confirmWSheet(
  BuildContext context, {
  required String title,
  required String note,
  required String confirmLabel,
  bool danger = false,
}) async {
  final ok = await showWSheet<bool>(
    context,
    width: 380,
    builder: (context) => WSheetBody(
      title: title,
      note: note,
      actions: [
        WButton(label: 'Cancel', height: 30, onTap: () => Navigator.of(context).pop(false)),
        WButton(label: confirmLabel, height: 30, primary: !danger, danger: danger, onTap: () => Navigator.of(context).pop(true)),
      ],
    ),
  );
  return ok ?? false;
}

/// Shows [child] dimmed and not clickable while [on] is false, with a short
/// honest [hint] on hover. For controls whose other half lives in a part of
/// the app that is not connected yet.
class Gate extends StatelessWidget {
  const Gate({super.key, required this.on, required this.hint, required this.child});
  final bool on;
  final String hint;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (on) return child;
    return Tooltip(
      message: hint,
      waitDuration: const Duration(milliseconds: 300),
      child: Semantics(
        enabled: false,
        hint: hint,
        child: Opacity(opacity: .45, child: IgnorePointer(child: child)),
      ),
    );
  }
}
