import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import 'calendar_look.dart';
import 'calendar_state.dart';
import 'kit/day.dart';
import 'kit/mini_month.dart';
import 'kit/now.dart';
import 'kit/people.dart';
import 'kit/popover.dart';
import 'models.dart';

/// The panel on the right while an event is made or changed: title, calendar,
/// time, repeat, place, call, people, alert and notes.
class EventEditor extends ConsumerStatefulWidget {
  const EventEditor({
    super.key,
    required this.draft,
    required this.calendars,
    required this.onClose,
    required this.onSaved,
    required this.onDeleted,
    this.floating = false,
  });

  final EventDraft draft;
  final List<WCalendar> calendars;
  final VoidCallback onClose;
  final ValueChanged<CalendarEvent> onSaved;
  final VoidCallback onDeleted;
  final bool floating;

  @override
  ConsumerState<EventEditor> createState() => _EventEditorState();
}

class _EventEditorState extends ConsumerState<EventEditor> {
  late final CalendarEvent _series = widget.draft.event;
  late CalendarEvent _e;
  late bool _one;
  late final _title = TextEditingController(text: widget.draft.event.title);
  late final _place = TextEditingController(text: widget.draft.event.place);
  late final _notes = TextEditingController(text: widget.draft.event.notes);
  var _badStart = false, _badEnd = false, _saving = false;
  String? _problem;

  /// The clock times to go back to when "All day" is switched off.
  int _startMin = 9 * 60, _endMin = 10 * 60;

  bool get _repeating => !widget.draft.isNew && _series.repeat != null && widget.draft.day != null;

  @override
  void initState() {
    super.initState();
    _one = _repeating;
    _e = _one ? _oneDay() : _series;
    if (!_e.allDay) {
      _startMin = _e.start.hour * 60 + _e.start.minute;
      _endMin = _e.end.hour * 60 + _e.end.minute;
    }
    _title.addListener(() {
      if (_title.text != _e.title) _set(_e.copyWith(title: _title.text));
    });
  }

  @override
  void dispose() {
    _title.dispose();
    _place.dispose();
    _notes.dispose();
    super.dispose();
  }

  /// The picked day of a repeating event, as an event of its own.
  CalendarEvent _oneDay() {
    final day = widget.draft.day!;
    final endAfter = Day.of(_series.end).since(_series.firstDay);
    return _series.copyWith(
      start: day.at(_series.start.hour, _series.start.minute),
      end: day.addDays(endAfter).at(_series.end.hour, _series.end.minute),
      repeat: null,
      skipped: const [],
    );
  }

  void _set(CalendarEvent e) {
    setState(() {
      _e = e;
      _problem = null;
    });
    // A new event is drawn on the calendar while it is made.
    if (widget.draft.isNew) ref.set(calendarEditorProvider, widget.draft.copyWith(event: e));
  }

  void _setStartDay(Day d) {
    final shift = d.since(_e.firstDay);
    final endDay = Day.of(_e.end).addDays(shift);
    _set(_e.copyWith(start: d.at(_e.start.hour, _e.start.minute), end: endDay.at(_e.end.hour, _e.end.minute)));
  }

  void _setEndDay(Day d) => _set(_e.copyWith(end: d.at(_e.end.hour, _e.end.minute)));

  void _setStartMin(int m) {
    // The end moves with the start, so the length stays.
    final length = _e.end.difference(_e.start);
    final start = _e.firstDay.at(m ~/ 60, m % 60);
    _startMin = m;
    final end = start.add(length.isNegative ? Duration.zero : length);
    _endMin = end.hour * 60 + end.minute;
    _set(_e.copyWith(start: start, end: end));
  }

  void _setEndMin(int m) {
    _endMin = m;
    _set(_e.copyWith(end: Day.of(_e.end).at(m ~/ 60, m % 60)));
  }

  void _setAllDay(bool on) {
    if (on) {
      _set(_e.copyWith(allDay: true, start: _e.firstDay.at(), end: _e.lastDay.at()));
    } else {
      final end = _endMin > _startMin ? _endMin : _startMin + 60;
      _set(_e.copyWith(
        allDay: false,
        start: _e.firstDay.at(_startMin ~/ 60, _startMin % 60),
        end: Day.of(_e.end).at(end ~/ 60, end % 60),
      ));
    }
  }

  Future<void> _pickDay(BuildContext anchor, Day now, ValueChanged<Day> onPick) async {
    final today = Day.of(ref.read(nowProvider));
    final d = await showPop<Day>(anchor, width: 236, alignRight: true, builder: (context) => _DatePop(picked: now, today: today));
    if (d != null && mounted) onPick(d);
  }

  Future<void> _pickCalendar(BuildContext anchor) async {
    final t = context.wt;
    final id = await showPopMenu<String>(
      anchor,
      alignRight: true,
      width: 200,
      items: [
        for (final c in widget.calendars)
          PopItem(
            label: c.name,
            value: c.id,
            checked: c.id == _e.calendarId,
            leading: SizedBox(
              width: 16,
              child: Center(
                child: Container(width: 10, height: 10, decoration: BoxDecoration(color: calendarColor(t, c), borderRadius: BorderRadius.circular(3))),
              ),
            ),
          ),
      ],
    );
    if (id != null && mounted) _set(_e.copyWith(calendarId: id));
  }

  Future<void> _pickRepeat(BuildContext anchor) async {
    final now = _e.repeat?.freq;
    final pick = await showPopMenu<String>(
      anchor,
      alignRight: true,
      width: 180,
      items: [
        PopItem(label: 'Never', value: 'none', checked: now == null),
        const PopDivider(),
        PopItem(label: 'Every day', value: 'daily', checked: now == Freq.daily),
        PopItem(label: 'Every week', value: 'weekly', checked: now == Freq.weekly),
        PopItem(label: 'Every month', value: 'monthly', checked: now == Freq.monthly),
        PopItem(label: 'Every year', value: 'yearly', checked: now == Freq.yearly),
      ],
    );
    if (pick == null || !mounted) return;
    if (pick == 'none') {
      _set(_e.copyWith(repeat: null));
    } else {
      final freq = Freq.values.byName(pick);
      final old = _e.repeat;
      _set(_e.copyWith(repeat: Recurrence(freq: freq, interval: old?.interval ?? 1, until: old?.until, count: old?.count)));
    }
  }

  Future<void> _pickEnds(BuildContext anchor) async {
    final r = _e.repeat!;
    final pick = await showPopMenu<String>(
      anchor,
      alignRight: true,
      width: 200,
      items: [
        PopItem(label: 'Never', value: 'never', checked: r.until == null && r.count == null),
        PopItem(label: 'On a day', value: 'until', checked: r.until != null),
        PopItem(label: 'After some times', value: 'count', checked: r.until == null && r.count != null),
      ],
    );
    if (pick == null || !mounted) return;
    switch (pick) {
      case 'never':
        _set(_e.copyWith(repeat: r.copyWith(until: null, count: null)));
      case 'until':
        _set(_e.copyWith(repeat: r.copyWith(until: r.until ?? _e.firstDay.addMonths(3), count: null)));
      case 'count':
        _set(_e.copyWith(repeat: r.copyWith(until: null, count: r.count ?? 10)));
    }
  }

  Future<void> _pickAlert(BuildContext anchor) async {
    final pick = await showPopMenu<int>(
      anchor,
      alignRight: true,
      width: 180,
      items: [for (final m in alertChoices) PopItem(label: alertWords(m), value: m ?? -1, checked: m == _e.alertMinutes)],
    );
    if (pick != null && mounted) _set(_e.copyWith(alertMinutes: pick < 0 ? null : pick));
  }

  Future<void> _pickPeople(BuildContext anchor) async {
    final people = ref.read(teamPeopleProvider);
    final id = await showPopMenu<String>(
      anchor,
      width: 220,
      items: [
        for (final p in people) PopItem(label: p.name, value: p.id, checked: _e.people.contains(p.id), leading: Face(p, size: 16)),
      ],
    );
    if (id == null || !mounted) return;
    final now = [..._e.people];
    if (!now.remove(id)) now.add(id);
    // Keep the team's order, so faces do not jump around.
    now.sort((a, b) => people.indexWhere((p) => p.id == a).compareTo(people.indexWhere((p) => p.id == b)));
    _set(_e.copyWith(people: now));
  }

  void _toggleWeekday(int w) {
    final r = _e.repeat!;
    final own = _e.firstDay.weekday;
    final days = {...(r.weekdays.isEmpty ? [own] : r.weekdays)};
    // The day the event starts on always stays in.
    if (w == own) return;
    if (!days.remove(w)) days.add(w);
    days.add(own);
    _set(_e.copyWith(repeat: r.copyWith(weekdays: days.toList()..sort())));
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_badStart || _badEnd) {
      setState(() => _problem = 'Use a time like 13:00.');
      return;
    }
    var e = _e.copyWith(title: _title.text, place: _place.text, notes: _notes.text);
    if (e.allDay ? Day.of(e.end) < Day.of(e.start) : !e.end.isAfter(e.start)) {
      setState(() => _problem = e.allDay ? 'The last day is before the first day.' : 'The end must be after the start.');
      return;
    }
    final r = e.repeat;
    if (r != null && r.freq == Freq.weekly && r.weekdays.isNotEmpty && !r.weekdays.contains(e.firstDay.weekday)) {
      e = e.copyWith(repeat: r.copyWith(weekdays: [...r.weekdays, e.firstDay.weekday]..sort()));
    }
    if (r != null && r.until != null && r.until! < e.firstDay) {
      setState(() => _problem = 'It stops repeating before it starts.');
      return;
    }
    _saving = true;
    final repo = ref.read(calendarRepositoryProvider);
    try {
      CalendarEvent saved;
      if (widget.draft.isNew) {
        saved = await repo.addEvent(e);
      } else if (_one) {
        saved = await repo.changeOneDay(_series.id, widget.draft.day!, e);
      } else {
        await repo.saveEvent(e);
        saved = e;
      }
      if (mounted) widget.onSaved(saved);
    } finally {
      _saving = false;
    }
  }

  Future<void> _delete(BuildContext anchor) async {
    final many = _series.repeat != null && !_one;
    final yes = await showPop<bool>(
      anchor,
      width: 236,
      builder: (context) => _Confirm(
        title: 'Delete “${_series.title}”?',
        body: many ? 'Every day of this repeating event goes, for everyone.' : 'It goes for everyone in it.',
      ),
    );
    if (yes != true || !mounted) return;
    final repo = ref.read(calendarRepositoryProvider);
    if (_one) {
      await repo.skipDay(_series.id, widget.draft.day!);
    } else {
      await repo.deleteEvent(_series.id);
    }
    if (mounted) widget.onDeleted();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final e = _e;
    final isNew = widget.draft.isNew;
    final people = ref.watch(teamPeopleProvider);
    final cal = widget.calendars.where((c) => c.id == e.calendarId).firstOrNull;
    final r = e.repeat;
    final unit = switch (r?.freq) { Freq.daily => 'day', Freq.weekly => 'week', Freq.monthly => 'month', Freq.yearly => 'year', null => '' };
    final weekdays = r == null ? const <int>{} : {...(r.weekdays.isEmpty ? [e.firstDay.weekday] : r.weekdays)};
    final who = [for (final id in e.people) people.person(id)];

    return GlassPanel(
      solid: widget.floating,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 46,
            child: Padding(
              padding: const EdgeInsets.only(left: 14, right: 8),
              child: Row(
                children: [
                  Expanded(child: Text(isNew ? 'New event' : 'Edit event', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong)),
                  WIconButton(icon: LucideIcons.x, label: 'Close editor', onTap: widget.onClose),
                ],
              ),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_repeating) ...[
                    Segmented(
                      items: const ['This event', 'All events'],
                      index: _one ? 0 : 1,
                      onChanged: (i) {
                        _one = i == 0;
                        _set((_one ? _oneDay() : _series).copyWith(title: _title.text));
                      },
                    ),
                    const SizedBox(height: 10),
                  ],
                  WField(
                    key: const ValueKey('event-title-field'),
                    controller: _title,
                    hint: 'Title',
                    height: 34,
                    radius: 9,
                    autofocus: isNew,
                    onSubmitted: (_) => _save(),
                  ),
                  const SizedBox(height: 10),
                  WCard(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _Line(
                            label: 'Calendar',
                            onTap: _pickCalendar,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(width: 10, height: 10, decoration: BoxDecoration(color: calendarColor(t, cal), borderRadius: BorderRadius.circular(3))),
                                const SizedBox(width: 7),
                                Flexible(child: Text(cal?.name ?? 'None', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body)),
                              ],
                            ),
                          ),
                          const Hairline(indent: 12),
                          _Line(label: 'All day', child: WSwitch(value: e.allDay, onChanged: _setAllDay, label: 'All day')),
                          const Hairline(indent: 12),
                          _Line(
                            label: 'Starts',
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(child: _DayButton(day: e.firstDay, label: 'Start day', onTap: (a) => _pickDay(a, e.firstDay, _setStartDay))),
                                if (!e.allDay) ...[
                                  const SizedBox(width: 6),
                                  _TimeField(
                                    key: const ValueKey('start-time-field'),
                                    minutes: e.start.hour * 60 + e.start.minute,
                                    onChanged: _setStartMin,
                                    onBad: (bad) => setState(() => _badStart = bad),
                                    onSubmitted: _save,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const Hairline(indent: 12),
                          _Line(
                            label: 'Ends',
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(child: _DayButton(day: Day.of(e.end), label: 'End day', onTap: (a) => _pickDay(a, Day.of(e.end), _setEndDay))),
                                if (!e.allDay) ...[
                                  const SizedBox(width: 6),
                                  _TimeField(
                                    key: const ValueKey('end-time-field'),
                                    minutes: e.end.hour * 60 + e.end.minute,
                                    onChanged: _setEndMin,
                                    onBad: (bad) => setState(() => _badEnd = bad),
                                    onSubmitted: _save,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (!_one) ...[
                            const Hairline(indent: 12),
                            _Line(
                              label: 'Repeat',
                              onTap: _pickRepeat,
                              child: Text(r == null ? 'Never' : 'Every $unit', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body),
                            ),
                            if (r != null) ...[
                              const Hairline(indent: 12),
                              _Line(
                                label: 'Every',
                                child: _Stepper(
                                  value: r.interval,
                                  min: 1,
                                  max: 99,
                                  unit: r.interval == 1 ? unit : '${unit}s',
                                  name: 'gap',
                                  onChanged: (n) => _set(e.copyWith(repeat: r.copyWith(interval: n))),
                                ),
                              ),
                              if (r.freq == Freq.weekly)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 2, 12, 9),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      for (var w = 1; w <= 7; w++)
                                        _WeekdayDot(letter: weekdayShort[w - 1][0], name: weekdayLong[w - 1], on: weekdays.contains(w), onTap: () => _toggleWeekday(w)),
                                    ],
                                  ),
                                ),
                              const Hairline(indent: 12),
                              _Line(
                                label: 'Stops',
                                onTap: _pickEnds,
                                child: Text(
                                  r.until != null ? 'On a day' : (r.count != null ? 'After some times' : 'Never'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.body,
                                ),
                              ),
                              if (r.until != null) ...[
                                const Hairline(indent: 12),
                                _Line(
                                  label: 'Last day',
                                  child: _DayButton(
                                    day: r.until!,
                                    label: 'Last day',
                                    onTap: (a) => _pickDay(a, r.until!, (d) => _set(e.copyWith(repeat: r.copyWith(until: d)))),
                                  ),
                                ),
                              ] else if (r.count != null) ...[
                                const Hairline(indent: 12),
                                _Line(
                                  label: 'After',
                                  child: _Stepper(
                                    value: r.count!,
                                    min: 1,
                                    max: 999,
                                    unit: r.count == 1 ? 'time' : 'times',
                                    name: 'times',
                                    onChanged: (n) => _set(e.copyWith(repeat: r.copyWith(count: n))),
                                  ),
                                ),
                              ],
                            ],
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  WCard(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _Line(
                            label: 'Place',
                            child: _PlainField(key: const ValueKey('event-place-field'), controller: _place, hint: 'Add a place', align: TextAlign.right),
                          ),
                          const Hairline(indent: 12),
                          _Line(
                            label: 'Call',
                            wide: true,
                            child: WSwitch(value: e.call, onChanged: (v) => _set(e.copyWith(call: v)), label: 'Wren Meetings call'),
                          ),
                          const Hairline(indent: 12),
                          _Line(
                            label: 'Alert',
                            onTap: _pickAlert,
                            child: Text(alertWords(e.alertMinutes), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(2, 14, 2, 8),
                    child: Text('People', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong),
                  ),
                  Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final p in who) Face(p, size: 26),
                      Builder(
                        builder: (anchor) => Pressable(
                          onTap: () => _pickPeople(anchor),
                          radius: 13,
                          pressScale: .92,
                          label: 'Add or remove people',
                          builder: (context, s) => Tooltip(
                            message: 'Add or remove people',
                            waitDuration: const Duration(milliseconds: 600),
                            child: AnimatedContainer(
                              duration: WMotion.fast,
                              width: 26,
                              height: 26,
                              decoration: BoxDecoration(color: s.hovered ? t.f3 : t.f2, shape: BoxShape.circle),
                              child: Icon(LucideIcons.plus, size: 14, color: t.t2),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(2, 14, 2, 8),
                    child: Text('Notes', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong),
                  ),
                  WCard(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    child: _PlainField(key: const ValueKey('event-notes-field'), controller: _notes, hint: 'Add notes', lines: 3),
                  ),
                ],
              ),
            ),
          ),
          if (_problem != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Text(_problem!, style: t.caption.copyWith(color: t.bad)),
            ),
          const Hairline(),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Row(
              children: [
                if (!isNew) Builder(builder: (anchor) => WButton(label: 'Delete', danger: true, onTap: () => _delete(anchor))),
                const Spacer(),
                WButton(label: 'Cancel', onTap: widget.onClose),
                const SizedBox(width: 6),
                WButton(label: 'Save', primary: true, onTap: _save),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A line in a grey card: a name on the left, the value on the right.
class _Line extends StatelessWidget {
  const _Line({required this.label, required this.child, this.onTap, this.wide = false});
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
class _DayButton extends StatelessWidget {
  const _DayButton({required this.day, required this.label, required this.onTap});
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

/// A small field for a clock time. It takes "13:00", "9.30", "5pm"...
class _TimeField extends StatefulWidget {
  const _TimeField({super.key, required this.minutes, required this.onChanged, required this.onBad, required this.onSubmitted});
  final int minutes;
  final ValueChanged<int> onChanged;
  final ValueChanged<bool> onBad;
  final VoidCallback onSubmitted;

  @override
  State<_TimeField> createState() => _TimeFieldState();
}

class _TimeFieldState extends State<_TimeField> {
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
  void didUpdateWidget(_TimeField old) {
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

/// A text field with no box, for use inside a card.
class _PlainField extends StatelessWidget {
  const _PlainField({super.key, required this.controller, required this.hint, this.lines = 1, this.align = TextAlign.start});
  final TextEditingController controller;
  final String hint;
  final int lines;
  final TextAlign align;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return TextField(
      controller: controller,
      minLines: lines,
      maxLines: lines == 1 ? 1 : 8,
      textAlign: align,
      keyboardType: lines == 1 ? TextInputType.text : TextInputType.multiline,
      cursorColor: t.accentText,
      cursorWidth: 1.5,
      style: t.body,
      decoration: InputDecoration(
        isCollapsed: true,
        border: InputBorder.none,
        hintText: hint,
        hintStyle: t.body.copyWith(color: t.t3),
      ),
    );
  }
}

/// Minus, a number, plus, and what is counted ("2 weeks").
class _Stepper extends StatelessWidget {
  const _Stepper({required this.value, required this.min, required this.max, required this.unit, required this.name, required this.onChanged});
  final int value, min, max;
  final String unit, name;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        WIconButton(icon: LucideIcons.minus, label: 'Less $name', size: 22, iconSize: 12, onTap: value > min ? () => onChanged(value - 1) : null),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 22),
          child: Text(
            '$value',
            textAlign: TextAlign.center,
            maxLines: 1,
            style: TextStyle(fontSize: 13, height: 1.2, fontWeight: FontWeight.w500, color: t.tx, fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ),
        WIconButton(icon: LucideIcons.plus, label: 'More $name', size: 22, iconSize: 12, onTap: value < max ? () => onChanged(value + 1) : null),
        const SizedBox(width: 6),
        Flexible(child: Text(unit, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body)),
      ],
    );
  }
}

/// A round weekday mark: filled when the event repeats on that day.
class _WeekdayDot extends StatelessWidget {
  const _WeekdayDot({required this.letter, required this.name, required this.on, required this.onTap});
  final String letter, name;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 13,
      pressScale: .9,
      selected: on,
      label: name,
      builder: (context, s) => AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 26,
        height: 26,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: on ? t.accent : (s.hovered ? t.f3 : t.f2), shape: BoxShape.circle),
        child: Text(
          letter,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.clip,
          style: TextStyle(fontSize: 11, height: 1.2, fontWeight: FontWeight.w500, color: on ? Colors.white : t.t2),
        ),
      ),
    );
  }
}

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

class _Confirm extends StatelessWidget {
  const _Confirm({required this.title, required this.body});
  final String title, body;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
          const SizedBox(height: 3),
          Text(body, style: t.caption),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: WButton(label: 'Cancel', expand: true, onTap: () => closePop<bool>(context, false))),
              const SizedBox(width: 6),
              Expanded(child: WButton(label: 'Delete', danger: true, expand: true, onTap: () => closePop<bool>(context, true))),
            ],
          ),
        ],
      ),
    );
  }
}
