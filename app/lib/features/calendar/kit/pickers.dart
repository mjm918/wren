import 'package:flutter/material.dart';

import '../../../theme/tokens.dart';
import '../../../widgets/pressable.dart';
import 'day.dart';
import 'mini_month.dart';
import 'popover.dart';

// The small parts a form uses to ask for a day and a time. The event editor
// in Calendar and the sheet that plans a meeting both use them.

/// A line in a grey card: a name on the left, the value on the right.
class FormLine extends StatelessWidget {
  const FormLine({super.key, required this.label, required this.child, this.onTap, this.wide = false});
  final String label;
  final Widget child;
  final void Function(BuildContext anchor)? onTap;

  /// Give the name more room (for a line whose value is only a switch).
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    Widget row(bool hovered) => AnimatedContainer(
          duration: WMotion.fast,
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          color: hovered ? t.f1 : t.f1.withValues(alpha: 0),
          child: Row(
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: wide ? 120 : 62),
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(color: t.t2)),
              ),
              const SizedBox(width: 8),
              Expanded(child: Align(alignment: Alignment.centerRight, child: child)),
            ],
          ),
        );
    if (onTap == null) return row(false);
    return Builder(
      builder: (anchor) => Pressable(onTap: () => onTap!(anchor), label: label, builder: (context, s) => row(s.hovered)),
    );
  }
}

/// A day that opens a small month to pick another one.
class DayButton extends StatelessWidget {
  const DayButton({super.key, required this.day, required this.label, required this.onTap});
  final Day day;
  final String label;
  final void Function(BuildContext anchor) onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Builder(
      builder: (anchor) => Pressable(
        onTap: () => onTap(anchor),
        radius: 7,
        pressScale: .97,
        label: label,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(color: s.pressed ? t.f4 : (s.hovered ? t.f3 : t.f2), borderRadius: BorderRadius.circular(7)),
          child: Center(
            widthFactor: 1,
            child: Text(
              day.weekdayDayMonth,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w500, color: t.tx, fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens a small month next to the widget that owns [anchor]. Gives back the
/// day that was picked, or null when it was closed without a pick.
Future<Day?> pickDay(BuildContext anchor, {required Day picked, required Day today}) =>
    showPop<Day>(anchor, width: 236, alignRight: true, builder: (context) => _DatePop(picked: picked, today: today));

class _DatePop extends StatefulWidget {
  const _DatePop({required this.picked, required this.today});
  final Day picked, today;

  @override
  State<_DatePop> createState() => _DatePopState();
}

class _DatePopState extends State<_DatePop> {
  late Day _month = widget.picked.monthStart;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(10),
        child: MiniMonth(
          month: _month,
          today: widget.today,
          picked: widget.picked,
          onPick: (d) => closePop<Day>(context, d),
          onMonth: (m) => setState(() => _month = m),
        ),
      );
}

/// A small field for a clock time. It takes "13:00", "9.30", "5pm"...
class TimeField extends StatefulWidget {
  const TimeField({super.key, required this.minutes, required this.onChanged, required this.onBad, required this.onSubmitted});

  /// Minutes since midnight.
  final int minutes;
  final ValueChanged<int> onChanged;

  /// Told when what is typed stops or starts being a time.
  final ValueChanged<bool> onBad;
  final VoidCallback onSubmitted;

  @override
  State<TimeField> createState() => _TimeFieldState();
}

class _TimeFieldState extends State<TimeField> {
  late final _c = TextEditingController(text: minutesText(widget.minutes));
  final _focus = FocusNode();
  var _bad = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      // Leaving the field tidies what was typed ("9.30" becomes "9:30").
      if (!_focus.hasFocus && !_bad) _c.text = minutesText(widget.minutes);
    });
  }

  @override
  void didUpdateWidget(TimeField old) {
    super.didUpdateWidget(old);
    if (old.minutes != widget.minutes && !_focus.hasFocus) {
      _c.text = minutesText(widget.minutes);
      if (_bad) {
        _bad = false;
        WidgetsBinding.instance.addPostFrameCallback((_) => widget.onBad(false));
      }
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _typed(String s) {
    final m = parseClock(s);
    final bad = m == null;
    if (bad != _bad) {
      setState(() => _bad = bad);
      widget.onBad(bad);
    }
    if (m != null && m != widget.minutes) widget.onChanged(m);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return SizedBox(
      width: 58,
      child: AnimatedContainer(
        duration: WMotion.fast,
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: t.f2,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: _bad ? t.bad : t.bad.withValues(alpha: 0), width: 1),
        ),
        child: TextField(
          controller: _c,
          focusNode: _focus,
          onChanged: _typed,
          onSubmitted: (_) => widget.onSubmitted(),
          onTapOutside: (_) => _focus.unfocus(),
          textAlign: TextAlign.center,
          cursorColor: t.accentText,
          cursorWidth: 1.5,
          style: TextStyle(fontSize: 12, height: 1.3, fontWeight: FontWeight.w500, color: t.tx, fontFeatures: const [FontFeature.tabularFigures()]),
          decoration: const InputDecoration(isCollapsed: true, border: InputBorder.none),
        ),
      ),
    );
  }
}
