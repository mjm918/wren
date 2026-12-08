import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import 'calendar_logic.dart';
import 'calendar_state.dart';
import 'kit/bits.dart';
import 'kit/day.dart';
import 'kit/now.dart';
import 'kit/people.dart';
import 'models.dart';

/// The field over the calendar where an event is typed in plain words:
/// "Lunch with Mei tomorrow at 1". The day, time and people it understood
/// show as small marks while typing. Return or "Add" saves the event.
class QuickAdd extends ConsumerStatefulWidget {
  const QuickAdd({super.key, required this.calendarId, required this.onAdded});

  /// The calendar new events go to.
  final String? calendarId;

  /// Called with the new event, so the screen can show and pick it.
  final ValueChanged<CalendarEvent> onAdded;

  @override
  ConsumerState<QuickAdd> createState() => _QuickAddState();
}

class _QuickAddState extends ConsumerState<QuickAdd> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(_typed);
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _typed() {
    // Typing again ends the "Added" state of the last event.
    if (_text.text.isNotEmpty && ref.read(calendarJustAddedProvider) != null) {
      ref.set(calendarJustAddedProvider, null);
    }
    setState(() {});
  }

  Future<void> _add() async {
    final cal = widget.calendarId;
    final now = ref.read(nowProvider);
    final q = parseQuickEvent(_text.text, now, ref.read(teamPeopleProvider));
    if (q == null || cal == null || _busy) return;
    _busy = true;
    final repo = ref.read(calendarRepositoryProvider);
    final start = q.allDay ? q.day.at() : q.day.at(q.startMin! ~/ 60, q.startMin! % 60);
    final typed = _text.text.trim();
    try {
      final e = await repo.addEvent(CalendarEvent(
        id: '',
        calendarId: cal,
        title: q.title,
        start: start,
        end: q.allDay ? start : start.add(Duration(minutes: q.minutes)),
        allDay: q.allDay,
        people: {repo.me, ...q.people}.toList(),
        alertMinutes: q.allDay ? null : 10,
      ));
      if (!mounted) return;
      _text.clear();
      ref.set(calendarJustAddedProvider, QuickAdded(eventId: e.id, text: typed, day: q.day, startMin: q.startMin));
      widget.onAdded(e);
    } finally {
      _busy = false;
    }
  }

  Future<void> _undo(QuickAdded added) async {
    await ref.read(calendarRepositoryProvider).deleteEvent(added.eventId);
    if (!mounted) return;
    ref.set(calendarJustAddedProvider, null);
    if (ref.read(selectedOccurrenceProvider)?.startsWith('${added.eventId}@') ?? false) {
      ref.set(selectedOccurrenceProvider, null);
    }
    _text.text = added.text;
    _text.selection = TextSelection.collapsed(offset: added.text.length);
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final now = ref.watch(nowProvider);
    final people = ref.watch(teamPeopleProvider);
    final added = ref.watch(calendarJustAddedProvider);
    final q = added == null ? parseQuickEvent(_text.text, now, people) : null;
    final today = Day.of(now);

    return Semantics(
      label: 'Add an event in plain words',
      child: LayoutBuilder(
        builder: (context, box) => WField(
          controller: _text,
          focusNode: _focus,
          height: 38,
          radius: 10,
          hint: 'Try: Lunch with Mei tomorrow at 1',
          padding: const EdgeInsets.only(left: 12, right: 5),
          leading: const Spark(),
          onSubmitted: (_) {
            _add();
            _focus.requestFocus();
          },
          trailing: [
            if (q != null) ...[
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * .5),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  reverse: true,
                  child: Row(
                    children: [
                      KeyedSubtree(
                        key: ValueKey('d${q.day.iso}'),
                        child: _Mark(icon: LucideIcons.calendar, label: q.day.weekdayDayMonth).pop(origin: Alignment.center),
                      ),
                      const SizedBox(width: 6),
                      KeyedSubtree(
                        key: ValueKey('t${q.startMin}'),
                        child: _Mark(icon: LucideIcons.clock, label: q.allDay ? 'All day' : minutesText(q.startMin!)).pop(delayMs: 60, origin: Alignment.center),
                      ),
                      for (final id in q.people.take(2)) ...[
                        const SizedBox(width: 6),
                        KeyedSubtree(
                          key: ValueKey('p$id'),
                          child: _Mark(person: people.person(id), label: people.person(id).firstName).pop(delayMs: 120, origin: Alignment.center),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              WButton(label: 'Add', primary: true, height: 28, onTap: widget.calendarId == null ? null : _add),
            ],
            if (added != null) ...[
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * .55),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(color: t.ok, shape: BoxShape.circle),
                      child: const Icon(LucideIcons.check, size: 12, color: Colors.white),
                    ),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        'Added to ${_dayWords(added.day, today)}, ${added.startMin == null ? 'all day' : minutesText(added.startMin!)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.body.copyWith(height: 1.2, fontWeight: FontWeight.w500),
                      ),
                    ),
                  ],
                ),
              ).pop(origin: Alignment.centerRight),
              const SizedBox(width: 12),
              WButton(label: 'Undo', height: 28, onTap: () => _undo(added)),
            ],
          ],
        ),
      ),
    );
  }

  String _dayWords(Day d, Day today) {
    final ahead = d.since(today);
    if (ahead == 0) return 'today';
    if (ahead > 0 && ahead < 7) return d.longWeekday;
    return d.weekdayDayMonth;
  }
}

/// A small blue mark for one thing the field understood: a day, a time or
/// a person.
class _Mark extends StatelessWidget {
  const _Mark({required this.label, this.icon, this.person});
  final String label;
  final IconData? icon;
  final TeamPerson? person;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      height: 22,
      padding: EdgeInsets.only(left: person != null ? 4 : 8, right: 8),
      decoration: BoxDecoration(color: t.accent.withValues(alpha: .2), borderRadius: BorderRadius.circular(6)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 13, color: t.accentText), const SizedBox(width: 5)],
          if (person != null) ...[Avatar(name: person!.name, color: person!.color, size: 16), const SizedBox(width: 5)],
          Text(label, maxLines: 1, style: TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w500, color: t.accentText)),
        ],
      ),
    );
  }
}
