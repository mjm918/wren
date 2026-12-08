import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../theme/tokens.dart';
import '../../../widgets/pressable.dart';

/// The round tick box. Fills with colour and the tick springs in.
class CheckCircle extends StatelessWidget {
  const CheckCircle({super.key, required this.on, this.onTap, this.size = 22, this.color, this.ring, this.label});

  final bool on;
  final VoidCallback? onTap;
  final double size;

  /// Fill when on. The accent colour if not given.
  final Color? color;

  /// Ring when off. Grey if not given.
  final Color? ring;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final fill = color ?? t.accent;
    return Pressable(
      onTap: onTap,
      radius: size / 2,
      pressScale: .86,
      label: label,
      selected: on,
      builder: (context, s) => AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: on ? fill : fill.withValues(alpha: 0),
          border: Border.all(color: on ? fill : (ring ?? (s.hovered ? t.accent : t.t3)), width: 1.5),
        ),
        child: AnimatedScale(
          scale: on ? 1 : 0,
          duration: const Duration(milliseconds: 400),
          curve: WMotion.spring,
          child: CustomPaint(painter: _TickPainter(Colors.white, size)),
        ),
      ),
    );
  }
}

class _TickPainter extends CustomPainter {
  _TickPainter(this.color, this.box);
  final Color color;
  final double box;

  @override
  void paint(Canvas canvas, Size size) {
    // The tick from the design, drawn in a 24 box, shown at 55% of the circle.
    final side = box * .55;
    final k = side / 24;
    final o = Offset((size.width - side) / 2, (size.height - side) / 2);
    final path = Path()
      ..moveTo(o.dx + 5 * k, o.dy + 12.5 * k)
      ..lineTo(o.dx + 9.5 * k, o.dy + 17 * k)
      ..lineTo(o.dx + 19 * k, o.dy + 7.5 * k);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3 * k
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_TickPainter old) => old.color != color || old.box != box;
}

/// A control that cannot work yet. It is shown faded, and a short line says
/// why when the pointer rests on it. With [hint] null the child is shown as is.
class Hinted extends StatelessWidget {
  const Hinted({super.key, required this.hint, required this.child});
  final String? hint;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (hint == null) return child;
    return Tooltip(
      message: hint,
      waitDuration: const Duration(milliseconds: 300),
      child: Opacity(opacity: .45, child: child),
    );
  }
}

/// The small grey heading over a group.
class GroupLabel extends StatelessWidget {
  const GroupLabel(this.text, {super.key, this.trailing, this.padding = EdgeInsets.zero});
  final String text;
  final Widget? trailing;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong)),
          ?trailing,
        ],
      ),
    );
  }
}

/// A number or short text that swaps with a small rise when it changes.
class SwapText extends StatelessWidget {
  const SwapText(this.text, {super.key, this.style});
  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 260),
      switchInCurve: WMotion.spring,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: SlideTransition(position: Tween(begin: const Offset(0, .35), end: Offset.zero).animate(a), child: child),
      ),
      layoutBuilder: (current, previous) => Stack(alignment: Alignment.centerRight, children: [...previous, ?current]),
      child: Text(text, key: ValueKey(text), maxLines: 1, style: style),
    );
  }
}

/// The AI glyph. It twinkles slowly when [alive].
class Spark extends StatelessWidget {
  const Spark({super.key, this.size = 16, this.color, this.alive = false});
  final double size;
  final Color? color;
  final bool alive;

  @override
  Widget build(BuildContext context) {
    final icon = Icon(LucideIcons.sparkle, size: size, color: color ?? context.wt.accentText);
    if (!alive) return icon;
    return icon
        .animate(onPlay: (c) => c.repeat(reverse: true))
        .scaleXY(begin: 1, end: .82, duration: const Duration(milliseconds: 1300), curve: Curves.easeInOut)
        .rotate(begin: 0, end: .05, duration: const Duration(milliseconds: 1300), curve: Curves.easeInOut)
        .fade(begin: 1, end: .6, duration: const Duration(milliseconds: 1300), curve: Curves.easeInOut);
  }
}

/// Text that can be changed in place. It looks like plain text until it is
/// clicked. Enter or a click elsewhere saves; an empty text is not saved
/// unless [allowEmpty].
class InlineText extends StatefulWidget {
  const InlineText({
    super.key,
    required this.text,
    required this.onSave,
    required this.style,
    this.hint,
    this.multiline = false,
    this.allowEmpty = false,
    this.autofocus = false,
    this.onCancel,
    this.label,
  });

  final String text;
  final ValueChanged<String> onSave;
  final TextStyle style;
  final String? hint;

  /// Many lines: Enter makes a new line and only a click elsewhere saves.
  final bool multiline;
  final bool allowEmpty;
  final bool autofocus;

  /// Called when the field loses focus with nothing to save.
  final VoidCallback? onCancel;
  final String? label;

  @override
  State<InlineText> createState() => _InlineTextState();
}

class _InlineTextState extends State<InlineText> {
  late final TextEditingController _c = TextEditingController(text: widget.text);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(InlineText old) {
    super.didUpdateWidget(old);
    // Someone else changed it: show the new text unless I am typing.
    if (old.text != widget.text && !_focus.hasFocus) _c.text = widget.text;
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    // Closed in the middle of typing (another item was picked): keep the text.
    if (_focus.hasFocus) _save(closing: true);
    _focus.dispose();
    _c.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (!_focus.hasFocus) _save();
  }

  void _save({bool closing = false}) {
    final v = _c.text.trim();
    if (v == widget.text.trim() || (v.isEmpty && !widget.allowEmpty)) {
      if (closing) return;
      if (v.isEmpty && !widget.allowEmpty) _c.text = widget.text;
      widget.onCancel?.call();
      return;
    }
    widget.onSave(v);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Semantics(
      label: widget.label,
      child: TextField(
        controller: _c,
        focusNode: _focus,
        autofocus: widget.autofocus,
        minLines: 1,
        maxLines: null,
        keyboardType: widget.multiline ? TextInputType.multiline : TextInputType.text,
        textInputAction: widget.multiline ? TextInputAction.newline : TextInputAction.done,
        onSubmitted: widget.multiline ? null : (_) => _focus.unfocus(),
        // A click anywhere else ends the edit and saves it.
        onTapOutside: (_) => _focus.unfocus(),
        cursorColor: t.accentText,
        cursorWidth: 1.5,
        style: widget.style,
        decoration: InputDecoration(
          isCollapsed: true,
          border: InputBorder.none,
          hintText: widget.hint,
          hintStyle: widget.style.copyWith(color: t.t3, decoration: TextDecoration.none, fontWeight: FontWeight.w400),
        ),
      ),
    );
  }
}

/// A grey push button with the text size set by hand, for the few places
/// where the design board uses a size that the shared button does not have
/// (a 30 high button with 12 text).
class SoftButton extends StatelessWidget {
  const SoftButton({super.key, required this.label, this.icon, this.onTap, this.height = 30, this.radius = 8, this.fontSize = 12, this.iconSize = 14});

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final double height, radius, fontSize, iconSize;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      pressScale: .97,
      radius: radius,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: s.pressed ? t.f4 : (s.hovered ? t.f3 : t.f2),
          borderRadius: BorderRadius.circular(radius),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[Icon(icon, size: iconSize, color: t.tx), const SizedBox(width: 6)],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: fontSize, height: 1.2, fontWeight: FontWeight.w500, color: t.tx),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
