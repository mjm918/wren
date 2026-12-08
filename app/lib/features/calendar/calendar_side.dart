import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import 'calendar_logic.dart';
import 'calendar_look.dart';
import 'calendar_state.dart';
import 'kit/bits.dart';
import 'kit/day.dart';
import 'kit/mini_month.dart';
import 'models.dart';
import '../../backend/spaces.dart' show teamCalendarKey;
import '../contacts/kit.dart' show showWSheet;
import '../sharing/share_sheet.dart';

/// The column on the left of the calendar: the small month, the calendars
/// with their on/off marks, what is up next, and the week in numbers.
class CalendarSide extends ConsumerWidget {
  const CalendarSide({
    super.key,
    required this.now,
    required this.mode,
    required this.focus,
    required this.calendars,
    required this.hidden,
    required this.counts,
    required this.upNext,
    required this.weekOccs,
    required this.dots,
    required this.onPick,
    required this.onNew,
    required this.onGoTo,
  });

  final DateTime now;
  final CalMode mode;
  final Day focus;
  final List<WCalendar> calendars;
  final Set<String> hidden;

  /// How many events each calendar has in the days on screen.
  final Map<String, int> counts;
  final List<Occurrence> upNext;

  /// The showings in the week of [focus], from calendars that are on.
  final List<Occurrence> weekOccs;
  final Map<Day, Color> dots;
  final ValueChanged<Occurrence> onPick;
  final VoidCallback onNew;
  final ValueChanged<Day> onGoTo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final today = Day.of(now);
    final repo = ref.watch(calendarRepositoryProvider);
    final mini = ref.watch(calendarMiniMonthProvider) ?? focus;
    final fresh = ref.watch(calendarJustAddedProvider)?.eventId;
    final cals = {for (final c in calendars) c.id: c};
    final week = focus.weekStart;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragToMoveArea(
          child: SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.only(left: 20, right: 12),
              child: Row(
                children: [
                  Expanded(child: Text('Calendar', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title)),
                  WIconButton(icon: LucideIcons.plus, label: 'New event', onTap: onNew),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: MiniMonth(
                        month: mini,
                        today: today,
                        bandStart: switch (mode) { CalMode.week => week, CalMode.day => focus, CalMode.month => null },
                        bandEnd: switch (mode) { CalMode.week => week.addDays(6), CalMode.day => focus, CalMode.month => null },
                        dots: dots,
                        onPick: onGoTo,
                        onMonth: (m) => ref.set(calendarMiniMonthProvider, m),
                      ),
                    ).rise(),
                    GroupLabel(
                      'Calendars',
                      padding: const EdgeInsets.fromLTRB(22, 14, 16, 2),
                      trailing: WIconButton(
                        icon: LucideIcons.plus,
                        label: 'New calendar',
                        size: 26,
                        iconSize: 14,
                        onTap: () => showNewCalendarSheet(context),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Column(
                        children: [
                          for (final c in calendars)
                            _CalRow(
                              key: ValueKey('cal-${c.id}'),
                              calendar: c,
                              on: !hidden.contains(c.id),
                              count: counts[c.id] ?? 0,
                              onTap: () => repo.setHidden(c.id, !hidden.contains(c.id)),
                              // The team calendar is the whole team's by design.
                              onShare: c.id == teamCalendarKey || ref.watch(shareSheetSharingProvider) == null
                                  ? null
                                  : () => showShareSheet(context, kind: CalKinds.calendar, id: c.id, title: c.name),
                            ),
                        ],
                      ),
                    ).rise(2),
                    const GroupLabel('Up next', padding: EdgeInsets.fromLTRB(22, 20, 22, 8)),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: WCard(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: AnimatedSize(
                            duration: const Duration(milliseconds: 260),
                            curve: WMotion.easeOut,
                            alignment: Alignment.topCenter,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (upNext.isEmpty)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                    child: Text('Nothing coming up.', style: t.caption),
                                  ),
                                for (var i = 0; i < upNext.length; i++) ...[
                                  if (i > 0) const Hairline(indent: 26),
                                  _UpRow(
                                    key: ValueKey('up-${upNext[i].key}'),
                                    occ: upNext[i],
                                    now: now,
                                    color: calendarColor(t, cals[upNext[i].event.calendarId]),
                                    fresh: upNext[i].event.id == fresh,
                                    onTap: () => onPick(upNext[i]),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ).rise(4),
                    GroupLabel(week == today.weekStart ? 'This week' : 'Week ${focus.isoWeek}', padding: const EdgeInsets.fromLTRB(22, 20, 22, 8)),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: _WeekCard(week: week, occs: weekOccs, now: now),
                    ).rise(6),
                  ],
                ),
              ),
              SliverFillRemaining(
                hasScrollBody: false,
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(22, 12, 22, 18),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(padding: const EdgeInsets.only(top: 2), child: Icon(LucideIcons.lock, size: 12, color: t.t2)),
                        const SizedBox(width: 7),
                        Expanded(child: Text('Events are encrypted. The server cannot read them.', style: t.caption)),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CalRow extends StatelessWidget {
  const _CalRow({super.key, required this.calendar, required this.on, required this.count, required this.onTap, this.onShare});
  final WCalendar calendar;
  final bool on;
  final int count;
  final VoidCallback onTap;
  final VoidCallback? onShare;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final c = calendarColor(t, calendar);
    return Pressable(
      onTap: onTap,
      radius: 8,
      selected: on,
      label: on ? 'Hide ${calendar.name}' : 'Show ${calendar.name}',
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(color: s.hovered ? t.f1 : t.f1.withValues(alpha: 0), borderRadius: BorderRadius.circular(8)),
        child: Row(
          children: [
            AnimatedScale(
              scale: s.pressed ? .84 : 1,
              duration: const Duration(milliseconds: 300),
              curve: WMotion.spring,
              child: IgnorePointer(child: CheckCircle(on: on, size: 16, color: c, ring: c)),
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(calendar.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(height: 1.2))),
            if (onShare != null && s.hovered)
              WIconButton(icon: LucideIcons.share, label: 'Share ${calendar.name}', size: 22, iconSize: 13, onTap: onShare)
            else if (count > 0) ...[
              const SizedBox(width: 6),
              SwapText('$count', style: TextStyle(fontSize: 12, height: 1.2, color: t.t2, fontFeatures: const [FontFeature.tabularFigures()])),
            ],
          ],
        ),
      ),
    );
  }
}

class _UpRow extends StatelessWidget {
  const _UpRow({super.key, required this.occ, required this.now, required this.color, required this.fresh, required this.onTap});
  final Occurrence occ;
  final DateTime now;
  final Color color;
  final bool fresh;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final soon = isNow(occ, now) ? 'now' : startsInWords(occ, now);
    final row = Pressable(
      onTap: onTap,
      label: occ.event.title,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        color: s.pressed ? t.f2 : (s.hovered ? t.f1 : t.f1.withValues(alpha: 0)),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Container(width: 4, height: 28, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(occ.event.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(height: 1.3, fontWeight: FontWeight.w500)),
                  Text.rich(
                    TextSpan(
                      text: shortWhen(occ, Day.of(now)),
                      children: [
                        if (soon != null) ...[
                          const TextSpan(text: ', '),
                          TextSpan(text: soon, style: TextStyle(color: t.accentText, fontWeight: FontWeight.w500)),
                        ],
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption.copyWith(height: 1.3),
                  ),
                ],
              ),
            ),
            if (fresh) ...[const SizedBox(width: 8), const SmallChip('New')],
          ],
        ),
      ),
    );
    return fresh ? row.pop(origin: const Alignment(-.6, -1)) : row;
  }
}

/// "9 h 30 min in meetings", a bar for each working day, and the best free
/// stretch left in the week.
class _WeekCard extends StatelessWidget {
  const _WeekCard({required this.week, required this.occs, required this.now});
  final Day week;
  final List<Occurrence> occs;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final mins = [for (var i = 0; i < 5; i++) meetingMinutes(occs, week.addDays(i))];
    final total = mins.fold<int>(0, (a, b) => a + b);
    final top = mins.reduce(math.max);
    final busiest = top == 0 ? -1 : mins.indexOf(top);
    final focus = bestFocus(occs, week, now);
    final past = week.addDays(4) < Day.of(now);

    return WCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      lengthText(total),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 17, height: 1.3, fontWeight: FontWeight.w700, letterSpacing: -.2, color: t.tx),
                    ),
                    Text('in meetings', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption.copyWith(height: 1.3)),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Semantics(
                label: busiest < 0 ? 'Meeting time per day. No meetings.' : 'Meeting time per day. ${weekdayLong[busiest]} is the busiest.',
                child: SizedBox(
                  height: 34,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (var i = 0; i < 5; i++) ...[
                        if (i > 0) const SizedBox(width: 5),
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 320),
                          curve: WMotion.easeOut,
                          width: 9,
                          height: top == 0 ? 3.0 : math.max(3.0, 34 * mins[i] / top),
                          decoration: BoxDecoration(color: i == busiest ? t.accent : t.f4, borderRadius: BorderRadius.circular(3)),
                        )
                            .animate(delay: Duration(milliseconds: 240 + 60 * i))
                            .scaleY(begin: 0, end: 1, alignment: Alignment.bottomCenter, duration: const Duration(milliseconds: 700), curve: WMotion.spring),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          Container(
            margin: const EdgeInsets.only(top: 10),
            padding: const EdgeInsets.only(top: 10),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: t.line))),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(padding: EdgeInsets.only(top: 2), child: Spark(size: 14)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    focus != null
                        ? 'Best time to focus: ${focusWords(focus)}.'
                        : (past ? 'This week is over.' : 'No free hour left this week.'),
                    style: t.body,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks for a name, then makes a private calendar.
Future<void> showNewCalendarSheet(BuildContext context) => showWSheet<void>(context, width: 360, builder: (_) => const _NewCalendarSheet());

class _NewCalendarSheet extends ConsumerStatefulWidget {
  const _NewCalendarSheet();
  @override
  ConsumerState<_NewCalendarSheet> createState() => _NewCalendarSheetState();
}

class _NewCalendarSheetState extends ConsumerState<_NewCalendarSheet> {
  final _name = TextEditingController();
  bool _busy = false;
  String? _problem;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await ref.read(calendarRepositoryProvider).addCalendar(_name.text);
      if (mounted) Navigator.of(context).pop();
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _problem = 'The calendar was not made. Check your connection and try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('New calendar', style: t.title),
          const SizedBox(height: 4),
          Text('Only you see it until you share it.', style: t.body.copyWith(color: t.t2)),
          const SizedBox(height: 14),
          WField(controller: _name, hint: 'Name, like Family or Trips', height: 32, radius: 9, autofocus: true, onSubmitted: (_) => _make(), padding: const EdgeInsets.symmetric(horizontal: 10)),
          if (_problem != null) ...[const SizedBox(height: 8), Text(_problem!, style: t.caption.copyWith(color: t.bad))],
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              WButton(label: 'Cancel', height: 30, onTap: () => Navigator.of(context).pop()),
              const SizedBox(width: 8),
              WButton(label: _busy ? 'Making…' : 'Make calendar', height: 30, primary: true, onTap: _busy ? null : _make),
            ],
          ),
        ],
      ),
    );
  }
}
