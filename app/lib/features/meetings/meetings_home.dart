import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/surfaces.dart';
import '../calendar/kit/popover.dart';
import '../contacts/kit.dart' show confirmWSheet;
import 'call_models.dart';
import 'call_stage.dart';
import 'meeting_plans.dart';
import 'meetings_state.dart';
import 'recording/recording_row.dart';
import 'schedule_sheet.dart';

/// What the pre-join sheet is about to join.
@immutable
class _Ask {
  const _Ask({required this.title, this.meeting});
  final String title;

  /// Null for a new meeting, which is made when the user joins.
  final Meeting? meeting;
}

String _names(List<String> people) {
  final first = [for (final p in people) p.split(' ').first];
  if (first.isEmpty) return 'Only you';
  if (first.length == 1) return first.single;
  return '${first.take(first.length - 1).join(', ')} and ${first.last}';
}

String _length(Duration d) => d.inMinutes >= 60 && d.inMinutes % 60 == 0 ? '${d.inHours} h' : '${d.inMinutes} min';

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

String _dayWord(DateTime d, DateTime now) {
  final days = _day(d).difference(_day(now)).inDays;
  return switch (days) {
    0 => 'Today',
    1 => 'Tomorrow',
    -1 => 'Yesterday',
    _ when days.abs() < 7 => DateFormat.EEEE().format(d),
    _ => DateFormat('d MMM').format(d),
  };
}

/// Meetings when no call is on: start one, join one, see what is planned.
class MeetingsHome extends ConsumerStatefulWidget {
  const MeetingsHome({super.key});

  @override
  ConsumerState<MeetingsHome> createState() => _MeetingsHomeState();
}

class _MeetingsHomeState extends ConsumerState<MeetingsHome> {
  final _code = TextEditingController();
  String? _codeProblem;
  bool _looking = false;
  _Ask? _ask;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _startNew() {
    final me = ref.read(chatRepositoryProvider).me.name.split(' ').first;
    setState(() => _ask = _Ask(title: '$me\'s meeting'));
  }

  Future<void> _joinCode() async {
    final text = _code.text.trim();
    if (text.isEmpty) {
      setState(() => _codeProblem = 'Type the code first.');
      return;
    }
    setState(() {
      _looking = true;
      _codeProblem = null;
    });
    final found = await ref.read(meetingsRepositoryProvider).findByCode(text);
    if (!mounted) return;
    setState(() {
      _looking = false;
      if (found == null) {
        _codeProblem = 'No meeting has this code. Check it and try again.';
      } else {
        _ask = _Ask(title: found.title, meeting: found);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final now = ref.watch(clockProvider)();
    final all = ref.watch(meetingsProvider).value ?? const <Meeting>[];
    final endedNote = ref.watch(callEndedNoteProvider);
    // Kept ready, so the plan sheet has the calendars the moment it opens.
    ref.listen(meetingCalendarsProvider, (_, _) {});

    // A planned meeting whose day went by without anybody joining stays in
    // sight here, so it can still be joined, moved or cancelled.
    final today = [
      for (final m in all)
        if (!m.ended && !_day(m.start).isAfter(_day(now))) m,
    ]..sort((a, b) => a.start.compareTo(b.start));
    final later = [
      for (final m in all)
        if (!m.ended && _day(m.start).isAfter(_day(now))) m,
    ]..sort((a, b) => a.start.compareTo(b.start));
    final recent = [
      for (final m in all)
        if (m.ended) m,
    ]..sort((a, b) => b.start.compareTo(a.start));

    return Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DragToMoveArea(
              child: SizedBox(
                height: 52,
                child: Padding(
                  padding: const EdgeInsets.only(left: 20, right: 16),
                  child: Row(
                    children: [
                      Text('Meetings', style: t.title),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Icon(WIcons.lock, size: 11, color: t.t2),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text('Calls are encrypted end to end', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const Hairline(),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(28, 24, 28, 28),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const RecordingSaveNote(),
                        if (endedNote != null) ...[_EndedNote(text: endedNote, onClose: () => ref.set(callEndedNoteProvider, null)), const SizedBox(height: 14)],
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: _ActionCard(
                                  icon: WIcons.video,
                                  title: 'New meeting',
                                  text: 'Starts right away. Others join with the code.',
                                  child: WButton(label: 'Start a meeting', icon: WIcons.video, primary: true, height: 30, expand: true, onTap: _startNew),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: _ActionCard(
                                  icon: WIcons.calendar,
                                  title: 'Schedule a meeting',
                                  text: 'For a later day. It goes into your calendar.',
                                  child: WButton(label: 'Pick a time', icon: WIcons.calendar, height: 30, expand: true, onTap: () => showScheduleSheet(context)),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: _ActionCard(
                                  icon: WIcons.keyboard,
                                  title: 'Join with a code',
                                  text: _codeProblem ?? 'Type the code or paste the link you got.',
                                  problem: _codeProblem != null,
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: WField(
                                          controller: _code,
                                          hint: 'Code or link',
                                          height: 30,
                                          radius: 8,
                                          padding: const EdgeInsets.symmetric(horizontal: 10),
                                          onSubmitted: (_) => _joinCode(),
                                          onChanged: (_) {
                                            if (_codeProblem != null) setState(() => _codeProblem = null);
                                          },
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      WButton(label: 'Join', height: 30, onTap: _looking ? null : _joinCode),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (today.isNotEmpty) ...[_SectionTitle('Today'), _MeetingList(meetings: today, now: now, onJoin: _open)],
                        if (later.isNotEmpty) ...[_SectionTitle('Coming up'), _MeetingList(meetings: later, now: now, onJoin: _open)],
                        if (recent.isNotEmpty) ...[_SectionTitle('Recent'), _MeetingList(meetings: recent, now: now, onJoin: _again)],
                        if (today.isEmpty && later.isEmpty && recent.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 40),
                            child: Text(
                              'Nothing planned. Start a meeting now, or schedule one for later.',
                              textAlign: TextAlign.center,
                              style: t.body.copyWith(color: t.t2),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (_ask != null) _Prejoin(key: ValueKey(_ask), ask: _ask!, onClose: () => setState(() => _ask = null)),
      ],
    );
  }

  void _open(Meeting m) => setState(() => _ask = _Ask(title: m.title, meeting: m));

  /// A past meeting again: a new meeting with the same name.
  void _again(Meeting m) => setState(() => _ask = _Ask(title: m.title));
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 22, 4, 8),
    child: Text(text, style: context.wt.captionStrong),
  );
}

class _EndedNote extends StatelessWidget {
  const _EndedNote({required this.text, required this.onClose});
  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return WCard(
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
      child: Row(
        children: [
          Icon(WIcons.triangleAlert, size: 14, color: t.warn),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: t.body)),
          WIconButton(icon: WIcons.x, label: 'Hide this', onTap: onClose),
        ],
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({required this.icon, required this.title, required this.text, required this.child, this.problem = false});
  final IconData icon;
  final String title;
  final String text;
  final Widget child;
  final bool problem;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return WCard(
      radius: 14,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              GlyphTile(icon: icon, size: 36, strong: true),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong.copyWith(height: 1.3)),
                    Text(
                      text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.caption.copyWith(color: problem ? t.bad : t.t2),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Spacer(),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

class _MeetingList extends StatelessWidget {
  const _MeetingList({required this.meetings, required this.now, required this.onJoin});
  final List<Meeting> meetings;
  final DateTime now;
  final ValueChanged<Meeting> onJoin;

  @override
  Widget build(BuildContext context) => WCard(
    child: Column(
      children: [
        for (var i = 0; i < meetings.length; i++) ...[
          if (i > 0) const Hairline(indent: 14),
          _MeetingRow(key: ValueKey(meetings[i].id), meeting: meetings[i], now: now, onJoin: () => onJoin(meetings[i])),
          RecordingRows(meeting: meetings[i]),
        ],
      ],
    ),
  );
}

class _MeetingRow extends ConsumerStatefulWidget {
  const _MeetingRow({super.key, required this.meeting, required this.now, required this.onJoin});
  final Meeting meeting;
  final DateTime now;
  final VoidCallback onJoin;

  @override
  ConsumerState<_MeetingRow> createState() => _MeetingRowState();
}

class _MeetingRowState extends ConsumerState<_MeetingRow> {
  /// Said under the name for a moment, in place of the people. The row keeps
  /// its size.
  String? _note;
  bool _problem = false, _busy = false;
  Timer? _back;

  @override
  void dispose() {
    _back?.cancel();
    super.dispose();
  }

  void _say(String text, {bool problem = false, bool stays = false}) {
    _back?.cancel();
    setState(() {
      _note = text;
      _problem = problem;
    });
    if (!stays) _back = Timer(Duration(seconds: problem ? 4 : 2), () => setState(() => _note = null));
  }

  Future<void> _menu(BuildContext anchor) async {
    final m = widget.meeting;
    final pick = await showPopMenu<String>(
      anchor,
      alignRight: true,
      width: 196,
      items: [
        const PopItem(label: 'Copy invitation', value: 'copy', icon: WIcons.copy),
        // A meeting that people are in keeps its time and cannot be cancelled.
        if (m.planned) ...[
          const PopItem(label: 'Change time', value: 'change', icon: WIcons.clock),
          const PopDivider(),
          const PopItem(label: 'Cancel meeting', value: 'cancel', icon: WIcons.trash, danger: true),
        ],
      ],
    );
    if (!mounted) return;
    switch (pick) {
      case 'copy':
        await _copy();
      case 'change':
        await showScheduleSheet(context, change: widget.meeting);
      case 'cancel':
        await _cancel();
    }
  }

  Future<void> _copy() async {
    if (_busy) return;
    _busy = true;
    // The first time, the guest link is made on the way. That can take a moment.
    _say('Getting the invitation ready…', stays: true);
    try {
      final text = await ref.read(meetingPlansProvider).invitation(widget.meeting);
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) _say('Invitation copied');
    } on Object {
      if (mounted) _say('The invitation was not copied. Try again.', problem: true);
    } finally {
      _busy = false;
    }
  }

  Future<void> _cancel() async {
    final m = widget.meeting;
    final plans = ref.read(meetingPlansProvider);
    final hasCalendar = ref.read(meetingCalendarProvider) != null;
    final yes = await confirmWSheet(
      context,
      title: 'Cancel “${m.title}”?',
      note: 'The invitation you sent stops working.${hasCalendar ? ' The calendar entry goes too.' : ''}',
      confirmLabel: 'Cancel meeting',
      cancelLabel: 'Keep it',
      danger: true,
    );
    if (!yes) return;
    try {
      await plans.cancel(m);
    } on Object {
      if (mounted) _say('The meeting was not cancelled. Try again.', problem: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final m = widget.meeting;
    final now = widget.now;
    final isToday = _day(m.start) == _day(now);
    final clock = DateFormat('HH:mm').format(m.start);
    final (top, under) = m.ended ? (_dayWord(m.start, now), _length(m.length)) : (isToday ? (clock, _length(m.length)) : (_dayWord(m.start, now), clock));
    final who = m.planned && m.people.isEmpty ? 'Planned by you' : _names(m.people);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      child: Row(
        children: [
          SizedBox(
            width: 84,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  top,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.body.copyWith(fontWeight: FontWeight.w500, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
                Text(under, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                Text(_note ?? who, maxLines: 1, overflow: TextOverflow.ellipsis, style: _note != null && _problem ? t.small.copyWith(color: t.bad) : t.small),
              ],
            ),
          ),
          if (m.live) ...[const SizedBox(width: 10), const PulseDot(), const SizedBox(width: 6), Text('Live', style: t.captionStrong.copyWith(color: t.ok))],
          const SizedBox(width: 12),
          WButton(label: m.ended ? 'Call again' : 'Join', primary: m.live, height: 28, onTap: widget.onJoin),
          // What else can be done with a meeting that is not over.
          if (!m.ended) ...[
            const SizedBox(width: 4),
            Builder(
              builder: (anchor) => WIconButton(icon: WIcons.ellipsis, label: 'More for ${m.title}', onTap: () => _menu(anchor)),
            ),
          ],
        ],
      ),
    );
  }
}

/// The step before a call: check the microphone and camera, then join.
class _Prejoin extends ConsumerStatefulWidget {
  const _Prejoin({super.key, required this.ask, required this.onClose});
  final _Ask ask;
  final VoidCallback onClose;

  @override
  ConsumerState<_Prejoin> createState() => _PrejoinState();
}

class _PrejoinState extends ConsumerState<_Prejoin> {
  final _focus = FocusNode(debugLabel: 'Pre-join');
  bool _mic = true;
  bool _camera = false;
  bool _busy = false;
  String? _problem;

  /// A new meeting is made once, then used again if joining is tried twice.
  Meeting? _made;

  @override
  void initState() {
    super.initState();
    _focus.requestFocus();
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _close() {
    if (_busy) return;
    final made = _made;
    // The new meeting never started, so it should not show up as a past one.
    if (made != null) ref.read(meetingsRepositoryProvider).remove(made.id);
    widget.onClose();
  }

  Future<void> _join() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final meeting = widget.ask.meeting ?? (_made ??= await ref.read(meetingsRepositoryProvider).startInstant(widget.ask.title));
      await ref.read(activeCallProvider.notifier).join(meeting.target, mic: _mic, camera: _camera, meeting: meeting);
      // The screen now shows the call and this sheet is gone.
    } on CallProblem catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _problem = e.message;
        });
      }
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _problem = 'Could not join the call. Check your connection.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final me = ref.watch(chatRepositoryProvider).me.name;
    final m = widget.ask.meeting;
    final String who;
    if (m == null) {
      who = 'A new meeting. You will be the first one in.';
    } else if (m.people.isEmpty) {
      // A meeting this person made or planned: nobody else is named.
      who = m.live ? 'The call is on.' : 'Planned for ${DateFormat('EEEE, d MMMM').format(m.start)}, ${DateFormat('HH:mm').format(m.start)}.';
    } else {
      who = m.live ? '${_names(m.people)} ${m.people.length == 1 ? 'is' : 'are'} in the call.' : 'With ${_names(m.people)}.';
    }

    return Focus(
      focusNode: _focus,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
          _close();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _close,
              child: ColoredBox(color: t.scrim),
            ).animate().fadeIn(duration: const Duration(milliseconds: 90)),
          ),
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child:
                  SizedBox(
                        width: 400,
                        child: PopPanel(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(
                                  height: 190,
                                  child: CallTile(
                                    name: me,
                                    color: callFaceColor(isMe: true),
                                    label: SelfView.labelFor(CallParticipant(id: 'me', name: me, isMe: true, micOn: _mic, cameraOn: _camera)),
                                    muted: !_mic,
                                    avatarSize: 72,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Text(widget.ask.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title),
                                const SizedBox(height: 2),
                                Text(who, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.small),
                                const SizedBox(height: 12),
                                WCard(
                                  child: Column(
                                    children: [
                                      _SwitchRow(icon: _mic ? WIcons.mic : WIcons.micOff, label: 'Microphone', value: _mic, onChanged: (v) => setState(() => _mic = v)),
                                      const Hairline(indent: 38),
                                      _SwitchRow(icon: _camera ? WIcons.video : WIcons.videoOff, label: 'Camera', value: _camera, onChanged: (v) => setState(() => _camera = v)),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Icon(WIcons.lock, size: 11, color: t.t2),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(child: Text('End-to-end encrypted. Only people in the call can see and hear it.', style: t.caption.copyWith(height: 1.4))),
                                  ],
                                ),
                                AnimatedSize(
                                  duration: const Duration(milliseconds: 220),
                                  curve: WMotion.easeOut,
                                  alignment: Alignment.topCenter,
                                  child: _problem == null
                                      ? const SizedBox(width: double.infinity)
                                      : Padding(
                                          padding: const EdgeInsets.only(top: 10),
                                          child: Text(
                                            _problem!,
                                            style: t.small.copyWith(color: t.bad, fontWeight: FontWeight.w500),
                                          ),
                                        ),
                                ),
                                const SizedBox(height: 16),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    Flexible(
                                      child: WButton(label: 'Cancel', height: 30, onTap: _busy ? null : _close),
                                    ),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: AnimatedOpacity(
                                        duration: WMotion.fast,
                                        opacity: _busy ? .6 : 1,
                                        child: WButton(label: _busy ? 'Joining…' : 'Join now', primary: true, height: 30, onTap: _busy ? null : _join),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                      .animate()
                      .fadeIn(duration: const Duration(milliseconds: 90))
                      .scaleXY(begin: .94, end: 1, duration: WMotion.open, curve: WMotion.spring)
                      .moveY(begin: -6, end: 0, duration: WMotion.open, curve: WMotion.easeOut),
            ),
          ),
        ],
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({required this.icon, required this.label, required this.value, required this.onChanged});
  final IconData icon;
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return SizedBox(
      height: 44,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Icon(icon, size: 16, color: t.t2),
            const SizedBox(width: 10),
            Expanded(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body),
            ),
            WSwitch(value: value, label: label, onChanged: onChanged),
          ],
        ),
      ),
    );
  }
}
