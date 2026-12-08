// Small pieces only Contacts uses. Each one stands in for something the
// shared widgets do not have yet (see the notes on each class).
import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';

/// A 52px top bar. Any empty part of it drags the window.
///
/// The drag area sits under the buttons, not around them, so a click on a
/// button is not held back while the bar waits for a second click.
class DragBar extends StatelessWidget {
  const DragBar({super.key, required this.padding, required this.children});
  final EdgeInsets padding;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: Stack(
        children: [
          const Positioned.fill(child: DragToMoveArea(child: SizedBox.expand())),
          Positioned.fill(
            child: Padding(padding: padding, child: Row(children: children)),
          ),
        ],
      ),
    );
  }
}

/// A face with the small green "online" dot from the design board. The ring
/// around the dot takes the colour of what is behind it.
class DotAvatar extends StatelessWidget {
  const DotAvatar({super.key, required this.name, required this.color, this.size = 32, this.online = false, this.onAccent = false});
  final String name;
  final Color color;
  final double size;
  final bool online;

  /// True when the row behind is filled with the accent colour.
  final bool onAccent;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final face = Avatar(name: name, color: color, size: size);
    if (!online) return face;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        face,
        Positioned(
          right: -3,
          bottom: -3,
          child: Semantics(
            label: 'Online',
            child: AnimatedContainer(
              duration: WMotion.fast,
              width: 13,
              height: 13,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: onAccent ? t.accent : t.windowBase, shape: BoxShape.circle),
              child: Container(width: 9, height: 9, decoration: BoxDecoration(color: t.ok, shape: BoxShape.circle)),
            ),
          ),
        ),
      ],
    );
  }
}

/// The star in the top bar. Gold and filled when [on]. Pops when turned on.
class StarButton extends StatefulWidget {
  const StarButton({super.key, required this.subject, required this.on, required this.onTap});

  /// Whose star this is. A change of person does not play the pop.
  final String subject;
  final bool on;
  final VoidCallback onTap;

  @override
  State<StarButton> createState() => _StarButtonState();
}

class _StarButtonState extends State<StarButton> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 380), value: 1);

  @override
  void didUpdateWidget(StarButton old) {
    super.didUpdateWidget(old);
    if (old.subject == widget.subject && !old.on && widget.on) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final label = widget.on ? 'Remove from favourites' : 'Add to favourites';
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 600),
      child: Pressable(
        onTap: widget.onTap,
        pressScale: .92,
        label: label,
        selected: widget.on,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: s.hovered ? t.f2 : Colors.transparent, borderRadius: BorderRadius.circular(7)),
          child: ScaleTransition(
            scale: Tween(begin: .55, end: 1.0).animate(CurvedAnimation(parent: _c, curve: WMotion.spring)),
            child: CustomPaint(
              size: const Size.square(16),
              painter: _StarPainter(color: widget.on ? t.warn : (s.hovered ? t.tx : t.t2), filled: widget.on),
            ),
          ),
        ),
      ),
    );
  }
}

class _StarPainter extends CustomPainter {
  _StarPainter({required this.color, required this.filled});
  final Color color;
  final bool filled;

  // The star from the design board, on a 24 by 24 grid.
  static const _points = <Offset>[
    Offset(12, 3),
    Offset(14.7, 8.6),
    Offset(20.8, 9.5),
    Offset(16.4, 13.8),
    Offset(17.4, 19.9),
    Offset(12, 17),
    Offset(6.6, 19.9),
    Offset(7.6, 13.8),
    Offset(3.2, 9.5),
    Offset(9.3, 8.6),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 24;
    final path = Path()..addPolygon([for (final p in _points) p * k], true);
    if (filled) canvas.drawPath(path, Paint()..color = color);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.7 * k
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_StarPainter old) => old.color != color || old.filled != filled;
}

/// One of the round buttons under the name: a 44px circle with a word below.
class ActionCircle extends StatelessWidget {
  const ActionCircle({super.key, required this.icon, required this.label, this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return SizedBox(
      width: 64,
      child: Pressable(
        onTap: onTap,
        radius: 12,
        label: label,
        builder: (context, s) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedScale(
              scale: s.pressed ? .9 : 1,
              duration: const Duration(milliseconds: 200),
              curve: WMotion.spring,
              child: AnimatedContainer(
                duration: WMotion.fast,
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: s.pressed ? t.f4 : (s.hovered ? t.f3 : t.f2), shape: BoxShape.circle),
                child: Icon(icon, size: 19, color: t.accentText),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.caption.copyWith(color: t.accentText),
            ),
          ],
        ),
      ),
    );
  }
}

/// The small bold word over a card, with an optional quiet line on the right.
class SectionHead extends StatelessWidget {
  const SectionHead(this.title, {super.key, this.aside});
  final String title;
  final String? aside;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 22, 14, 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(title, style: t.captionStrong),
          const SizedBox(width: 12),
          Expanded(
            child: Text(aside ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.right, style: t.caption),
          ),
        ],
      ),
    );
  }
}

/// A card whose rows are split by thin lines, like a Mac settings group.
class RowsCard extends StatelessWidget {
  const RowsCard({super.key, required this.rows, this.padding = EdgeInsets.zero});
  final List<Widget> rows;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return WCard(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Container(height: 1, color: t.line),
            rows[i],
          ],
        ],
      ),
    );
  }
}

/// One line of a details card: a grey label on the right of an 84px column,
/// then the value.
class LabelRow extends StatelessWidget {
  const LabelRow({super.key, required this.label, required this.child, this.minHeight = 36, this.padding = EdgeInsets.zero});
  final String label;
  final Widget child;
  final double minHeight;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            SizedBox(
              width: 84,
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.right, style: t.body.copyWith(color: t.t2)),
            ),
            const SizedBox(width: 14),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

/// A blue token, like the shared TokenChip, but it can be clicked and a long
/// word is cut instead of pushing the row wider.
class FlexToken extends StatelessWidget {
  const FlexToken({super.key, required this.label, this.icon, this.onTap, this.semanticLabel});
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 6,
      pressScale: .97,
      label: semanticLabel,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: 22,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(color: t.accent.withValues(alpha: s.hovered ? .28 : .2), borderRadius: BorderRadius.circular(6)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[Icon(icon, size: 13, color: t.accentText), const SizedBox(width: 5)],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w500, color: t.accentText),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A text box for a few lines, in the look of the shared one-line field.
class NotesField extends StatefulWidget {
  const NotesField({super.key, required this.controller, this.hint, this.lines = 3});
  final TextEditingController controller;
  final String? hint;
  final int lines;

  @override
  State<NotesField> createState() => _NotesFieldState();
}

class _NotesFieldState extends State<NotesField> {
  final _node = FocusNode();

  @override
  void initState() {
    super.initState();
    _node.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _node.removeListener(_changed);
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final focused = _node.hasFocus;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
      decoration: BoxDecoration(
        color: t.f1,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: focused ? t.accent : t.line2, width: focused ? 1 : .5),
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: focused ? t.ring : t.ring.withValues(alpha: 0), width: 3.5, strokeAlign: BorderSide.strokeAlignOutside),
      ),
      child: TextField(
        controller: widget.controller,
        focusNode: _node,
        minLines: widget.lines,
        maxLines: widget.lines,
        cursorColor: t.accentText,
        cursorWidth: 1.5,
        style: TextStyle(fontSize: 13, height: 1.35, color: t.tx),
        decoration: InputDecoration(
          isCollapsed: true,
          border: InputBorder.none,
          hintText: widget.hint,
          hintStyle: TextStyle(fontSize: 13, height: 1.35, color: t.t3),
        ),
      ),
    );
  }
}
