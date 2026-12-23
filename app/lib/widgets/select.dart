import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../features/calendar/kit/popover.dart';
import '../theme/tokens.dart';
import 'controls.dart';
import 'icons.dart';
import 'pressable.dart';

/// A pick-one box, like a Mac pop-up button. It opens a list as wide as
/// itself; a long list can be searched. Arrow keys and Enter work too.
class WSelect<T> extends StatelessWidget {
  const WSelect({
    super.key,
    required this.items,
    required this.labelOf,
    required this.onPick,
    required this.hint,
    this.value,
    this.enabled = true,
    this.height = 32,
    this.radius = 9,
  });

  final List<T> items;
  final String Function(T item) labelOf;
  final ValueChanged<T> onPick;

  /// Shown until something is picked.
  final String hint;
  final T? value;
  final bool enabled;
  final double height, radius;

  /// More rows than this get a search box.
  static const _searchOver = 12;

  Future<void> _open(BuildContext context) async {
    final box = context.findRenderObject()! as RenderBox;
    final pick = await showPop<_Picked<T>>(
      context,
      width: box.size.width,
      builder: (_) => _PickList<T>(items: items, labelOf: labelOf, value: value, search: items.length > _searchOver),
    );
    if (pick != null) onPick(pick.item);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final on = enabled && items.isNotEmpty;
    final v = value;
    return Builder(
      builder: (context) => Pressable(
        onTap: on ? () => _open(context) : null,
        radius: radius,
        label: v == null ? hint : '$hint: ${labelOf(v)}',
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          height: height,
          padding: const EdgeInsets.only(left: 10, right: 9),
          decoration: BoxDecoration(color: s.hovered && on ? t.f3 : t.f2, borderRadius: BorderRadius.circular(radius)),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  v == null ? hint : labelOf(v),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.body.copyWith(height: 1.2, color: v == null || !on ? t.t3 : t.tx),
                ),
              ),
              const SizedBox(width: 8),
              Icon(WIcons.chevronsUpDown, size: 13, color: on ? t.t2 : t.t3),
            ],
          ),
        ),
      ),
    );
  }
}

/// Wrapped, so "closed without a pick" and a picked null are not the same.
class _Picked<T> {
  const _Picked(this.item);
  final T item;
}

class _PickList<T> extends StatefulWidget {
  const _PickList({required this.items, required this.labelOf, required this.value, required this.search});
  final List<T> items;
  final String Function(T) labelOf;
  final T? value;
  final bool search;

  @override
  State<_PickList<T>> createState() => _PickListState<T>();
}

class _PickListState<T> extends State<_PickList<T>> {
  static const _row = 28.0, _tallest = 280.0;
  late List<T> _shown = widget.items;
  late int _at = widget.items.indexWhere((i) => i == widget.value);
  late final _scroll = ScrollController(initialScrollOffset: _offsetFor(_at));
  final _keys = FocusNode();

  double get _height => (_shown.length * _row).clamp(_row, _tallest);

  double _offsetFor(int i) => i < 0 ? 0 : (i * _row - _height / 2 + _row / 2).clamp(0.0, (_shown.length * _row - _height).clamp(0.0, double.infinity));

  @override
  void dispose() {
    _scroll.dispose();
    _keys.dispose();
    super.dispose();
  }

  void _find(String words) {
    final want = words.toLowerCase().split(' ').where((w) => w.isNotEmpty).toList();
    setState(() {
      _shown = [
        for (final i in widget.items)
          if (want.every(widget.labelOf(i).toLowerCase().contains)) i,
      ];
      _at = want.isEmpty || _shown.isEmpty ? -1 : 0;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _pick(T item) => closePop<_Picked<T>>(context, _Picked(item));

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent || _shown.isEmpty) return KeyEventResult.ignored;
    final step = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    if (step != 0) {
      setState(() => _at = (_at + step).clamp(0, _shown.length - 1));
      final top = _at * _row;
      if (top < _scroll.offset) {
        _scroll.jumpTo(top);
      } else if (top + _row > _scroll.offset + _height) {
        _scroll.jumpTo(top + _row - _height);
      }
      return KeyEventResult.handled;
    }
    if ((e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) && _at >= 0) {
      _pick(_shown[_at]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Focus(
      focusNode: _keys,
      autofocus: !widget.search,
      onKeyEvent: _onKey,
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.search) ...[
              WField(height: 28, radius: 7, hint: 'Search', autofocus: true, leading: Icon(WIcons.search, size: 13, color: t.t2), padding: const EdgeInsets.symmetric(horizontal: 8), onChanged: _find),
              const SizedBox(height: 5),
            ],
            if (_shown.isEmpty)
              SizedBox(height: _row, child: Center(child: Text('Nothing found', style: t.caption)))
            else
              SizedBox(
                height: _height,
                child: ListView.builder(
                  controller: _scroll,
                  itemExtent: _row,
                  padding: EdgeInsets.zero,
                  itemCount: _shown.length,
                  itemBuilder: (context, i) => PopRow(
                    label: widget.labelOf(_shown[i]),
                    leading: const SizedBox.shrink(),
                    checked: _shown[i] == widget.value,
                    active: i == _at,
                    onTap: () => _pick(_shown[i]),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
