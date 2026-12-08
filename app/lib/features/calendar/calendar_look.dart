import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../../widgets/pressable.dart';
import 'models.dart';

/// The colour of a calendar. One without a colour uses the app's accent.
Color calendarColor(WrenTokens t, WCalendar? c) => c?.color == null ? t.accent : Color(c!.color!);

/// The deeper colour a picked event is filled with, so white text reads
/// well on it. The pairs from the design board are used as given; other
/// colours are made a fifth darker.
Color strongColor(WrenTokens t, Color c) {
  if (c == t.accent) return t.accent;
  const known = {0xFF2A9A62: 0xFF1F7D4E, 0xFFE07A2C: 0xFFB85A14, 0xFFCF4A87: 0xFFB53A74};
  final hit = known[c.toARGB32()];
  if (hit != null) return Color(hit);
  final hsl = HSLColor.fromColor(c);
  return hsl.withLightness((hsl.lightness * .8).clamp(0, 1)).toColor();
}

/// The time line colour: a warm red, as in the system calendar.
Color nowColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? const Color(0xFFFF5A4F) : const Color(0xFFC9271B);

String alertWords(int? minutes) => switch (minutes) {
      null => 'None',
      0 => 'At start',
      60 => '1 hour before',
      1440 => '1 day before',
      final m when m % 60 == 0 => '${m ~/ 60} hours before',
      final m => '$m min before',
    };

const alertChoices = <int?>[null, 0, 5, 10, 15, 30, 60, 1440];

/// One event drawn on the calendar: a tinted block with a colour bar on its
/// left. Picked, it fills with the deeper colour. An event from a calendar
/// that is switched off is drawn faint.
class EventTile extends StatelessWidget {
  const EventTile({
    super.key,
    required this.title,
    required this.color,
    required this.selected,
    this.time,
    this.footer,
    this.footerIcon,
    this.ghost = false,
    this.preview = false,
    this.row = false,
    this.radius = 7,
    this.onTap,
    this.label,
  });

  final String title;

  /// The small line under the title, like "11:00 to 12:00".
  final String? time;

  /// A last line pinned to the bottom, like "4 people". Shown when it fits.
  final String? footer;
  final IconData? footerIcon;
  final Color color;
  final bool selected;

  /// From a calendar that is switched off.
  final bool ghost;

  /// An event that is still being made in the editor.
  final bool preview;

  /// One line high: title and time side by side (all-day row, month view).
  final bool row;
  final double radius;
  final VoidCallback? onTap;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = ghost ? Color.lerp(color, t.t3, .7)! : color;
    final strong = strongColor(t, color);
    final soft = dark ? c.withValues(alpha: .22) : Color.lerp(Colors.white, c, .15)!;
    final softHover = dark ? c.withValues(alpha: .3) : Color.lerp(Colors.white, c, .22)!;
    final fg = selected ? Colors.white : t.tx;
    final sub = selected ? Colors.white.withValues(alpha: .88) : Color.lerp(t.tx, c, .48)!;

    Widget body(bool hovered) => AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          decoration: BoxDecoration(
            color: selected ? strong : (hovered ? softHover : soft),
            borderRadius: BorderRadius.circular(radius),
            border: preview ? Border.all(color: t.accent, width: 1) : null,
            boxShadow: selected ? [BoxShadow(color: Colors.black.withValues(alpha: .26), blurRadius: 16, offset: const Offset(0, 6))] : const [],
          ),
          clipBehavior: Clip.antiAlias,
          child: LayoutBuilder(
            builder: (context, box) {
              final h = box.maxHeight;
              final tight = h < 26;
              // Two lines need 30. A block a little short of the full
              // padding gets less of it, before it drops the time.
              final pad = tight ? 0.0 : ((h - 30) / 2).clamp(1.0, 4.0);
              final bar = Positioned(
                left: 3,
                top: tight ? 2 : 3,
                bottom: tight ? 2 : 3,
                width: 3,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  decoration: BoxDecoration(color: selected ? Colors.white.withValues(alpha: .55) : c, borderRadius: BorderRadius.circular(2)),
                ),
              );
              final titleText = Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, height: 1.25, fontWeight: FontWeight.w600, color: fg),
              );
              final timeStyle = TextStyle(fontSize: 11, height: 1.25, color: sub, fontFeatures: const [FontFeature.tabularFigures()]);

              if (row || h < 32) {
                return Stack(
                  children: [
                    bar,
                    Padding(
                      padding: const EdgeInsets.only(left: 11, right: 6),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Row(
                          children: [
                            Flexible(child: titleText),
                            if (time != null && row) ...[const SizedBox(width: 6), Text(time!, maxLines: 1, style: timeStyle)],
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              }
              final showFooter = footer != null && h >= 54;
              return Stack(
                children: [
                  bar,
                  Padding(
                    padding: EdgeInsets.fromLTRB(11, pad, 6, pad),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        titleText,
                        if (time != null) Padding(padding: const EdgeInsets.only(top: 1), child: Text(time!, maxLines: 1, overflow: TextOverflow.ellipsis, style: timeStyle)),
                        if (showFooter) ...[
                          const Spacer(),
                          Row(
                            children: [
                              if (footerIcon != null) ...[Icon(footerIcon, size: 12, color: sub), const SizedBox(width: 4)],
                              Flexible(child: Text(footer!, maxLines: 1, overflow: TextOverflow.ellipsis, style: timeStyle)),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        );

    if (preview || onTap == null) return IgnorePointer(child: Opacity(opacity: ghost ? .16 : 1, child: body(false)));
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 300),
      opacity: ghost ? .16 : 1,
      child: Pressable(
        onTap: onTap,
        pressScale: .97,
        radius: radius,
        label: label,
        selected: selected,
        builder: (context, s) => AnimatedScale(
          scale: s.hovered && !s.pressed ? 1.025 : 1,
          duration: const Duration(milliseconds: 250),
          curve: WMotion.spring,
          child: body(s.hovered),
        ),
      ),
    );
  }
}

/// The small "New" mark.
class SmallChip extends StatelessWidget {
  const SmallChip(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: t.accent.withValues(alpha: .2), borderRadius: BorderRadius.circular(6)),
      child: Text(text, maxLines: 1, style: TextStyle(fontSize: 11, height: 1.2, fontWeight: FontWeight.w500, color: t.accentText)),
    );
  }
}

/// A line of a grey card with an icon: name on the left, value on the right.
class InfoRow extends StatelessWidget {
  const InfoRow({super.key, required this.icon, required this.label, this.value, this.onTap});
  final IconData icon;
  final String label;
  final String? value;
  final void Function(BuildContext anchor)? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    Widget row(bool hovered) => AnimatedContainer(
          duration: WMotion.fast,
          constraints: const BoxConstraints(minHeight: 33),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          color: hovered ? t.f1 : t.f1.withValues(alpha: 0),
          child: Row(
            children: [
              Icon(icon, size: 16, color: t.t2),
              const SizedBox(width: 10),
              Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body)),
              if (value != null) ...[
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 130),
                  child: Text(value!, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                ),
              ],
            ],
          ),
        );
    if (onTap == null) return row(false);
    return Builder(
      builder: (anchor) => Pressable(onTap: () => onTap!(anchor), builder: (context, s) => row(s.hovered)),
    );
  }
}
