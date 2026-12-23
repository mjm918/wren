import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'icons.dart';
import 'pressable.dart';

/// Push button. Grey fill by default, blue when [primary].
class WButton extends StatelessWidget {
  const WButton({
    super.key,
    required this.label,
    this.icon,
    this.trailing,
    this.onTap,
    this.primary = false,
    this.outlined = false,
    this.danger = false,
    this.height = 26,
    this.radius = 7,
    this.expand = false,
    this.fontWeight = FontWeight.w500,
  });

  final String label;
  final IconData? icon;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool primary, outlined, danger, expand;
  final double height, radius;
  final FontWeight fontWeight;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final big = height >= 30;
    return Pressable(
      onTap: onTap,
      pressScale: .97,
      radius: radius,
      builder: (context, s) {
        Color bg;
        if (primary) {
          bg = s.hovered ? Color.lerp(t.accent, Colors.white, .1)! : t.accent;
        } else if (outlined) {
          bg = s.pressed ? t.f2 : (s.hovered ? t.f1 : Colors.transparent);
        } else {
          bg = s.pressed ? t.f4 : (s.hovered ? t.f3 : t.f2);
        }
        final fg = primary ? Colors.white : (danger ? t.bad : t.tx);
        return AnimatedContainer(
          duration: WMotion.fast,
          height: height,
          padding: EdgeInsets.symmetric(horizontal: big ? 14 : 11),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(radius),
            border: outlined ? Border.all(color: t.line2, width: .5) : null,
          ),
          child: Row(
            mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[Icon(icon, size: big ? 15 : 14, color: fg), SizedBox(width: big ? 7 : 6)],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: big ? 13 : 12, height: 1.2, fontWeight: fontWeight, color: fg),
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 5), trailing!],
            ],
          ),
        );
      },
    );
  }
}

/// Small square glyph button.
class WIconButton extends StatelessWidget {
  const WIconButton({super.key, required this.icon, required this.label, this.onTap, this.size = 28, this.iconSize = 16, this.active = false});

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final double size, iconSize;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 600),
      child: Pressable(
        onTap: onTap,
        pressScale: .92,
        label: label,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: s.hovered || active ? t.f2 : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Icon(icon, size: iconSize, color: s.hovered || active ? t.tx : t.t2),
        ),
      ),
    );
  }
}

/// Mac segmented control with a thumb that slides.
class Segmented extends StatelessWidget {
  const Segmented({super.key, required this.items, required this.index, required this.onChanged});

  final List<String> items;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      height: 26,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: t.f1,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: t.line, width: .5),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final w = box.maxWidth / items.length;
          return Stack(
            children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 320),
                curve: WMotion.spring,
                left: w * index,
                top: 0,
                bottom: 0,
                width: w,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.segOn,
                    borderRadius: BorderRadius.circular(6),
                    boxShadow: const [BoxShadow(color: Color(0x2E000000), blurRadius: 2.5, offset: Offset(0, 1))],
                  ),
                ),
              ),
              Row(
                children: [
                  for (var i = 0; i < items.length; i++)
                    Expanded(
                      child: Pressable(
                        onTap: () => onChanged(i),
                        radius: 6,
                        selected: i == index,
                        builder: (context, s) => Center(
                          child: AnimatedDefaultTextStyle(
                            duration: WMotion.fast,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.2,
                              fontWeight: FontWeight.w500,
                              color: i == index || s.hovered ? t.tx : t.t2,
                              fontFamily: DefaultTextStyle.of(context).style.fontFamily,
                            ),
                            child: Text(items[i]),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Mac toggle switch.
class WSwitch extends StatelessWidget {
  const WSwitch({super.key, required this.value, required this.onChanged, this.label});

  final bool value;
  final ValueChanged<bool> onChanged;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: () => onChanged(!value),
      radius: 11,
      label: label,
      builder: (context, s) => AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 36,
        height: 22,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(color: value ? t.accent : t.f4, borderRadius: BorderRadius.circular(11)),
        child: AnimatedAlign(
          duration: const Duration(milliseconds: 260),
          curve: WMotion.spring,
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 18,
            height: 18,
            decoration: const BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              boxShadow: [BoxShadow(color: Color(0x4D000000), blurRadius: 3, offset: Offset(0, 1))],
            ),
          ),
        ),
      ),
    );
  }
}

/// Text field shell with the soft fill and a blue ring on focus.
class WField extends StatefulWidget {
  const WField({
    super.key,
    this.controller,
    this.focusNode,
    this.hint,
    this.leading,
    this.trailing = const [],
    this.height = 36,
    this.radius = 11,
    this.onSubmitted,
    this.onChanged,
    this.fontSize = 13,
    this.autofocus = false,
    this.padding = const EdgeInsets.only(left: 12, right: 4),
    this.bare = false,
    this.obscure = false,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String? hint;
  final Widget? leading;
  final List<Widget> trailing;
  final double height, radius, fontSize;
  final ValueChanged<String>? onSubmitted, onChanged;
  final bool autofocus, bare, obscure;
  final EdgeInsets padding;

  @override
  State<WField> createState() => _WFieldState();
}

class _WFieldState extends State<WField> {
  FocusNode? _own;
  FocusNode get _node => widget.focusNode ?? (_own ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _node.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _node.removeListener(_changed);
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final focused = _node.hasFocus && !widget.bare;
    final field = TextField(
      controller: widget.controller,
      focusNode: _node,
      autofocus: widget.autofocus,
      obscureText: widget.obscure,
      onSubmitted: widget.onSubmitted,
      onChanged: widget.onChanged,
      cursorColor: t.accentText,
      cursorWidth: 1.5,
      style: TextStyle(fontSize: widget.fontSize, height: 1.3, color: t.tx),
      decoration: InputDecoration(
        isCollapsed: true,
        border: InputBorder.none,
        hintText: widget.hint,
        hintStyle: TextStyle(fontSize: widget.fontSize, height: 1.3, color: t.t3),
      ),
    );
    final row = Row(
      children: [
        if (widget.leading != null) ...[widget.leading!, const SizedBox(width: 8)],
        Expanded(child: field),
        ...widget.trailing,
      ],
    );
    if (widget.bare) return SizedBox(height: widget.height, child: row);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      height: widget.height,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: t.f1,
        borderRadius: BorderRadius.circular(widget.radius),
        border: Border.all(color: focused ? t.accent : t.line2, width: focused ? 1 : .5),
      ),
      // The focus ring is drawn outside the field, so it never tints the fill.
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(widget.radius),
        border: Border.all(
          color: focused ? t.ring : t.ring.withValues(alpha: 0),
          width: 3.5,
          strokeAlign: BorderSide.strokeAlignOutside,
        ),
      ),
      child: row,
    );
  }
}

/// Small blue-tinted token, like a Mac token field.
class TokenChip extends StatelessWidget {
  const TokenChip({super.key, required this.label, this.icon});
  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(color: t.accent.withValues(alpha: .2), borderRadius: BorderRadius.circular(6)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 13, color: t.accentText), const SizedBox(width: 5)],
          Text(label, style: TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w500, color: t.accentText)),
        ],
      ),
    );
  }
}

/// Keyboard hint, like "esc".
class Kbd extends StatelessWidget {
  const Kbd(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(color: t.f2, borderRadius: BorderRadius.circular(5)),
      child: Text(text, style: TextStyle(fontSize: 11, height: 1.3, color: t.t2)),
    );
  }
}

/// A button that says "Copied" for a moment after it did its work. It keeps
/// its size, so nothing jumps.
class CopyButton extends StatefulWidget {
  const CopyButton({super.key, required this.label, required this.onCopy, this.icon = WIcons.copy, this.primary = false, this.height = 26, this.expand = false});
  final String label;
  final IconData icon;
  final bool primary, expand;
  final double height;

  /// True when it was copied. It may take a moment: the button waits.
  final Future<bool> Function() onCopy;

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  bool _done = false, _busy = false;
  Timer? _back;

  @override
  void dispose() {
    _back?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    if (_busy) return;
    setState(() => _busy = true);
    var copied = false;
    try {
      copied = await widget.onCopy();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!copied || !mounted) return;
    setState(() => _done = true);
    _back?.cancel();
    _back = Timer(const Duration(seconds: 2), () => setState(() => _done = false));
  }

  @override
  Widget build(BuildContext context) {
    Widget button({required bool done}) => WButton(
      label: done ? 'Copied' : widget.label,
      icon: done ? WIcons.check : widget.icon,
      primary: widget.primary,
      height: widget.height,
      expand: widget.expand,
      onTap: done == _done && !_busy ? _copy : null,
    );
    // While it works the button is a little faint, and stays as it is.
    final Widget shown;
    if (widget.expand) {
      shown = button(done: _done);
    } else {
      shown = Stack(
        alignment: Alignment.center,
        children: [
          // The longer of the two words sets the size.
          Visibility(visible: !_done, maintainSize: true, maintainAnimation: true, maintainState: true, child: button(done: false)),
          if (_done) Positioned.fill(child: button(done: true)),
        ],
      );
    }
    return AnimatedOpacity(duration: WMotion.fast, opacity: _busy ? .6 : 1, child: shown);
  }
}
