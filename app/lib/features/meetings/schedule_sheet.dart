import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/surfaces.dart';
import '../calendar/kit/day.dart';
import '../calendar/kit/pickers.dart';
import '../calendar/kit/popover.dart';
import '../contacts/kit.dart' show showWSheet;
import 'call_models.dart';
import 'invitation.dart';
import 'meeting_plans.dart';

/// Opens the sheet that plans a meeting for a later day and time. With
/// [change] it opens filled in, to give that meeting another name or time.
///
/// After "Schedule" the same sheet shows the invitation to send.
Future<void> showScheduleSheet(BuildContext context, {Meeting? change}) => showWSheet<void>(context, width: 420, builder: (_) => ScheduleSheet(change: change));

class ScheduleSheet extends ConsumerStatefulWidget {
  const ScheduleSheet({super.key, this.change});

  /// The planned meeting to change. Null plans a new one.
  final Meeting? change;

  @override
  ConsumerState<ScheduleSheet> createState() => _ScheduleSheetState();
}

class _ScheduleSheetState extends ConsumerState<ScheduleSheet> {
  /// The lengths to pick from, in minutes.
  static const _lengths = [15, 30, 45, 60, 90, 120];

  late final TextEditingController _name;
  late final String _plainName;
  late Day _day;
  late int _startMin, _minutes;
  bool _badTime = false, _busy = false;
  String? _problem;

  /// The calendar the person picked here. Null: they did not pick one.
  String? _calendar;

  /// For a meeting that is changed: the calendar its entry is in now.
  String? _entryCalendar;

  /// Set once it is planned: the sheet then shows the invitation.
  PlannedMeeting? _done;

  @override
  void initState() {
    super.initState();
    final had = widget.change;
    final now = ref.read(clockProvider)();
    final me = ref.read(chatRepositoryProvider).me.name.split(' ').first;
    _plainName = me.isEmpty ? 'Meeting' : '$me\'s meeting';
    _name = TextEditingController(text: had?.title ?? _plainName);
    // The name is picked, so typing replaces it at once.
    _name.selection = TextSelection(baseOffset: 0, extentOffset: _name.text.length);
    // A new meeting: the next full hour.
    final start = had?.start ?? DateTime(now.year, now.month, now.day, now.hour + 1);
    _day = Day.of(start);
    _startMin = start.hour * 60 + start.minute;
    _minutes = had?.length.inMinutes ?? 30;
    if (had != null) {
      ref.read(meetingCalendarProvider)?.calendarOf(had).then((id) {
        if (mounted && id != null) setState(() => _entryCalendar = id);
      }, onError: (Object _) {});
    }
  }

  /// The calendar the entry is in, or goes into.
  String? _calendarId(MeetingCalendars calendars) => _calendar ?? (widget.change == null ? calendars.usual : _entryCalendar);

  Widget _dot(WrenTokens t, MeetingCalendarChoice c) =>
      Container(width: 10, height: 10, decoration: BoxDecoration(color: c.color == null ? t.accent : Color(c.color!), borderRadius: BorderRadius.circular(3)));

  Future<void> _pickCalendar(BuildContext anchor) async {
    final t = context.wt;
    final calendars = ref.read(meetingCalendarsProvider);
    final now = _calendarId(calendars);
    final id = await showPopMenu<String>(
      anchor,
      alignRight: true,
      width: 200,
      items: [
        for (final c in calendars.all)
          PopItem(
            label: c.name,
            value: c.id,
            checked: c.id == now,
            leading: SizedBox(width: 16, child: Center(child: _dot(t, c))),
          ),
      ],
    );
    if (id != null && mounted) setState(() => _calendar = id);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  DateTime get _start => _day.at(_startMin ~/ 60, _startMin % 60);

  Future<void> _pickDay(BuildContext anchor) async {
    final d = await pickDay(anchor, picked: _day, today: Day.of(ref.read(clockProvider)()));
    if (d == null || !mounted) return;
    setState(() {
      _day = d;
      _problem = null;
    });
  }

  Future<void> _pickLength(BuildContext anchor) async {
    final choices = {..._lengths, _minutes}.toList()..sort();
    final m = await showPopMenu<int>(
      anchor,
      alignRight: true,
      width: 160,
      items: [for (final c in choices) PopItem(label: lengthText(c), value: c, checked: c == _minutes)],
    );
    if (m != null && mounted) setState(() => _minutes = m);
  }

  Future<void> _submit() async {
    if (_busy || _done != null) return;
    final String? wrong;
    if (_badTime) {
      wrong = 'Use a time like 13:00.';
    } else if (!_start.isAfter(ref.read(clockProvider)())) {
      wrong = 'This time is in the past. Pick a later one.';
    } else {
      wrong = null;
    }
    if (wrong != null) {
      setState(() => _problem = wrong);
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    final had = widget.change;
    final title = _name.text.trim().isEmpty ? _plainName : _name.text.trim();
    final length = Duration(minutes: _minutes);
    final plans = ref.read(meetingPlansProvider);
    // A new meeting goes where the line says. One that is changed only moves
    // to another calendar when the person picked one.
    final calendar = had == null ? _calendarId(ref.read(meetingCalendarsProvider)) : _calendar;
    try {
      final done = had == null
          ? await plans.schedule(title: title, start: _start, length: length, calendarId: calendar)
          : await plans.change(had, title: title, start: _start, length: length, calendarId: calendar);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _done = done;
        if (done == null) _problem = 'This meeting is over or was cancelled.';
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _problem = '${had == null ? 'The meeting was not planned.' : 'The meeting was not changed.'} Check your connection and try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final done = _done;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      child: done == null ? _form(context) : _planned(context, done),
    );
  }

  Widget _form(BuildContext context) {
    final t = context.wt;
    final changing = widget.change != null;
    final hasCalendar = ref.watch(meetingCalendarProvider) != null;
    final calendars = ref.watch(meetingCalendarsProvider);
    final calendar = calendars.byId(_calendarId(calendars));
    final start = _start;
    final end = start.add(Duration(minutes: _minutes));
    final ends = 'Ends at ${timeOf(end)}${Day.of(end) == _day ? '' : ' the next day'}';
    // Enter plans it from anywhere in the sheet, not only from a field.
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.enter): _submit, const SingleActivator(LogicalKeyboardKey.numpadEnter): _submit},
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(changing ? 'Change the meeting' : 'Schedule a meeting', style: t.title),
          const SizedBox(height: 4),
          Text(
            switch ((changing, hasCalendar)) {
              (false, true) => 'It goes into your calendar by itself.',
              (true, true) => 'Its calendar entry follows.',
              _ => 'Pick a name, a day and a time.',
            },
            style: t.body.copyWith(color: t.t2),
          ),
          const SizedBox(height: 14),
          WField(
            key: const ValueKey('meeting-name-field'),
            controller: _name,
            hint: 'Name of the meeting',
            height: 32,
            radius: 9,
            autofocus: true,
            onSubmitted: (_) => _submit(),
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          const SizedBox(height: 10),
          WCard(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FormLine(
                    label: 'Day',
                    child: DayButton(day: _day, label: 'Day of the meeting', onTap: _pickDay),
                  ),
                  const Hairline(indent: 12),
                  FormLine(
                    label: 'Starts',
                    child: TimeField(
                      key: const ValueKey('meeting-start-field'),
                      minutes: _startMin,
                      onChanged: (m) => setState(() {
                        _startMin = m;
                        _problem = null;
                      }),
                      onBad: (bad) => setState(() => _badTime = bad),
                      onSubmitted: _submit,
                    ),
                  ),
                  const Hairline(indent: 12),
                  FormLine(
                    label: 'Length',
                    onTap: _pickLength,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(lengthText(_minutes), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body),
                        ),
                        const SizedBox(width: 6),
                        Icon(WIcons.chevronsUpDown, size: 13, color: t.t2),
                      ],
                    ),
                  ),
                  // Always there when there is a calendar, so the sheet keeps
                  // its height while the list of calendars comes in.
                  if (hasCalendar) ...[
                    const Hairline(indent: 12),
                    FormLine(
                      key: const ValueKey('meeting-calendar-line'),
                      label: 'Calendar',
                      onTap: calendars.all.isEmpty ? null : _pickCalendar,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (calendar != null) ...[_dot(t, calendar), const SizedBox(width: 7)],
                          Flexible(
                            child: Text(calendar?.name ?? 'None', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(color: calendar == null ? t.t2 : null)),
                          ),
                          const SizedBox(width: 6),
                          Icon(WIcons.chevronsUpDown, size: 13, color: t.t2),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 8, 2, 0),
            // The line is always there, so the sheet keeps its height when a
            // problem shows up.
            child: Text(
              _problem ?? '$ends. Times are in your time zone, ${zoneWords(start.timeZoneOffset, start.timeZoneName)}.',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.caption.copyWith(color: _problem == null ? t.t2 : t.bad),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              WButton(label: 'Cancel', height: 30, onTap: () => Navigator.of(context).pop()),
              const SizedBox(width: 8),
              _SteadyButton(label: changing ? 'Save' : 'Schedule', busyLabel: changing ? 'Saving…' : 'Scheduling…', busy: _busy, onTap: _submit),
            ],
          ),
        ],
      ),
    );
  }

  Widget _planned(BuildContext context, PlannedMeeting done) {
    final t = context.wt;
    final m = done.meeting;
    final changing = widget.change != null;
    final when = '${DateFormat('EEEE, d MMMM', 'en_US').format(m.start)}, ${timeOf(m.start)}';
    final calendar = switch ((done.inCalendar, changing)) {
      (true, false) => ' It is in your calendar.',
      (true, true) => ' Its calendar entry moved too.',
      (false, false) => ' It could not be put in your calendar. Add it there yourself.',
      (false, true) => ' Its calendar entry could not be changed. Change it in Calendar.',
      (null, _) => '',
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(WIcons.circleCheck, size: 16, color: t.ok),
            const SizedBox(width: 7),
            Expanded(
              child: Text(changing ? 'Meeting changed' : 'Meeting planned', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text('${m.title}, $when.$calendar', style: t.body.copyWith(color: t.t2)),
        const SizedBox(height: 14),
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 5),
          child: Text(changing ? 'The new invitation' : 'The invitation', style: t.captionStrong),
        ),
        WCard(
          radius: 10,
          child: ConstrainedBox(
            // Room for the whole message. A very long one scrolls.
            constraints: const BoxConstraints(maxHeight: 330),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: SelectableText(done.invitation, key: const ValueKey('invitation-text'), style: t.small.copyWith(color: t.tx, height: 1.45)),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 8, 2, 0),
          child: Text(
            changing ? 'Send it again, so people know the new time.' : 'Send it to the people who should come: in a chat or an email.',
            style: t.caption,
          ),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            WButton(label: 'Done', height: 30, onTap: () => Navigator.of(context).pop()),
            const SizedBox(width: 8),
            CopyButton(
              label: 'Copy invitation',
              primary: true,
              height: 30,
              onCopy: () async {
                await Clipboard.setData(ClipboardData(text: done.invitation));
                return true;
              },
            ),
          ],
        ),
      ],
    );
  }
}

/// The main button of a form. While the form works it says so and cannot be
/// pressed again. It keeps one size the whole time: the longer of its two
/// words sets it.
class _SteadyButton extends StatelessWidget {
  const _SteadyButton({required this.label, required this.busyLabel, required this.busy, required this.onTap});
  final String label, busyLabel;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    Widget button(String text, {VoidCallback? onTap}) => WButton(label: text, primary: true, height: 30, expand: true, onTap: onTap);
    return AnimatedOpacity(
      duration: WMotion.fast,
      opacity: busy ? .6 : 1,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Visibility(visible: false, maintainSize: true, maintainAnimation: true, maintainState: true, child: WButton(label: busyLabel, primary: true, height: 30)),
          Positioned.fill(child: button(busy ? busyLabel : label, onTap: busy ? null : onTap)),
        ],
      ),
    );
  }
}
