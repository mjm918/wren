import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/surfaces.dart';
import 'call_models.dart';
import 'call_stage.dart';
import 'meetings_state.dart';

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

    final today = [
      for (final m in all)
        if (!m.ended && _day(m.start) == _day(now)) m,
    ]..sort((a, b) => a.start.compareTo(b.start));
    final later = [
      for (final m in all)
        if (!m.ended && _day(m.start).isAfter(_day(now))) m,
    ]..sort((a, b) => a.start.compareTo(b.start));
    final recent = [
      for (final m in all)
        if (m.ended) m,
    ]..sort((a, b) => b.start.compareTo(a.start));

    var step = 0;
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
                            Icon(LucideIcons.lock, size: 11, color: t.t2),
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
                        if (endedNote != null) ...[_EndedNote(text: endedNote, onClose: () => ref.set(callEndedNoteProvider, null)), const SizedBox(height: 14)],
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: _ActionCard(
                                  icon: LucideIcons.video,
                                  title: 'New meeting',
                                  text: 'Starts right away. Others join with the code.',
                                  child: WButton(label: 'Start a meeting', icon: LucideIcons.video, primary: true, height: 30, expand: true, onTap: _startNew),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: _ActionCard(
                                  icon: LucideIcons.keyboard,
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
                        ).rise(step++),
                        if (today.isNotEmpty) ...[_SectionTitle('Today').rise(step++), _MeetingList(meetings: today, now: now, onJoin: _open).rise(step++)],
                        if (later.isNotEmpty) ...[_SectionTitle('Coming up').rise(step++), _MeetingList(meetings: later, now: now, onJoin: _open).rise(step++)],
                        if (recent.isNotEmpty) ...[_SectionTitle('Recent').rise(step++), _MeetingList(meetings: recent, now: now, onJoin: _again).rise(step++)],
                        if (today.isEmpty && later.isEmpty && recent.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 40),
                            child: Text(
                              'Nothing planned. Start a meeting when you need one.',
                              textAlign: TextAlign.center,
                              style: t.body.copyWith(color: t.t2),
                            ),
                          ).rise(step++),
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
          Icon(LucideIcons.triangleAlert, size: 14, color: t.warn),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: t.body)),
          WIconButton(icon: LucideIcons.x, label: 'Hide this', onTap: onClose),
        ],
      ),
    ).rise();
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
        for (var i = 0; i < meetings.length; i++) ...[if (i > 0) const Hairline(indent: 14), _MeetingRow(meeting: meetings[i], now: now, onJoin: () => onJoin(meetings[i]))],
      ],
    ),
  );
}

class _MeetingRow extends StatelessWidget {
  const _MeetingRow({required this.meeting, required this.now, required this.onJoin});
  final Meeting meeting;
  final DateTime now;
  final VoidCallback onJoin;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final m = meeting;
    final isToday = _day(m.start) == _day(now);
    final clock = DateFormat('HH:mm').format(m.start);
    final (top, under) = m.ended ? (_dayWord(m.start, now), _length(m.length)) : (isToday ? (clock, _length(m.length)) : (_dayWord(m.start, now), clock));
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
                Text(_names(m.people), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.small),
              ],
            ),
          ),
          if (m.live) ...[const SizedBox(width: 10), const PulseDot(), const SizedBox(width: 6), Text('Live', style: t.captionStrong.copyWith(color: t.ok))],
          const SizedBox(width: 12),
          WButton(label: m.ended ? 'Call again' : 'Join', primary: m.live, height: 28, onTap: onJoin),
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
    final who = m == null ? 'A new meeting. You will be the first one in.' : (m.live ? '${_names(m.people)} ${m.people.length == 1 ? 'is' : 'are'} in the call.' : 'With ${_names(m.people)}.');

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
            ).animate().fadeIn(duration: const Duration(milliseconds: 180)),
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
                                      _SwitchRow(icon: _mic ? LucideIcons.mic : LucideIcons.micOff, label: 'Microphone', value: _mic, onChanged: (v) => setState(() => _mic = v)),
                                      const Hairline(indent: 38),
                                      _SwitchRow(icon: _camera ? LucideIcons.video : LucideIcons.videoOff, label: 'Camera', value: _camera, onChanged: (v) => setState(() => _camera = v)),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Icon(LucideIcons.lock, size: 11, color: t.t2),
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
                      .fadeIn(duration: const Duration(milliseconds: 160))
                      .scaleXY(begin: .94, end: 1, duration: const Duration(milliseconds: 320), curve: WMotion.spring)
                      .moveY(begin: -6, end: 0, duration: const Duration(milliseconds: 320), curve: WMotion.easeOut),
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
