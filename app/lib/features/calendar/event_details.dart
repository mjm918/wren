import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import '../contacts/kit.dart' show confirmWSheet;
import 'calendar_logic.dart';
import 'calendar_look.dart';
import 'calendar_state.dart';
import 'kit/bits.dart';
import 'kit/day.dart';
import 'kit/now.dart';
import 'kit/people.dart';
import 'kit/popover.dart';
import 'models.dart';
import 'recurrence.dart';
import '../../platform/platform_info.dart' as os;

/// The panel on the right: everything about the picked event.
class EventDetails extends ConsumerStatefulWidget {
  const EventDetails({super.key, required this.occ, required this.calendar, required this.slots, required this.onEdit, required this.onClose, required this.onAdded, this.floating = false});

  final Occurrence occ;
  final WCalendar? calendar;

  /// Times everyone is free for a short follow-up.
  final List<Slot> slots;
  final VoidCallback onEdit;
  final VoidCallback onClose;

  /// Called with a follow-up that was just added.
  final ValueChanged<CalendarEvent> onAdded;

  /// Drawn over the calendar (small window) instead of beside it.
  final bool floating;

  @override
  ConsumerState<EventDetails> createState() => _EventDetailsState();
}

class _EventDetailsState extends ConsumerState<EventDetails> {
  var _preparing = false;
  String? _problem;

  Future<void> _prepare(Future<EventBrief> Function(CalendarEvent) ask) async {
    final event = widget.occ.event;
    setState(() {
      _preparing = true;
      _problem = null;
    });
    try {
      final brief = await ask(event);
      if (brief.points.isEmpty) throw StateError('empty');
      await ref.read(calendarRepositoryProvider).saveBrief(EventBrief(eventId: event.id, points: brief.points, doc: brief.doc, onDevice: brief.onDevice));
    } catch (_) {
      if (mounted) setState(() => _problem = 'AI could not do this. Try again.');
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  Future<void> _more(BuildContext anchor) async {
    final o = widget.occ;
    final repeats = o.event.repeat != null;
    final pick = await showPopMenu<String>(
      anchor,
      alignRight: true,
      items: [
        const PopItem(label: 'Edit event', value: 'edit', icon: WIcons.pencil),
        const PopItem(label: 'Hide details', value: 'hide', icon: WIcons.panelRight),
        const PopDivider(),
        if (repeats) ...[
          const PopItem(label: 'Delete this event', value: 'one', icon: WIcons.trash, danger: true),
          const PopItem(label: 'Delete all events', value: 'all', icon: WIcons.trash, danger: true),
        ] else
          const PopItem(label: 'Delete event', value: 'all', icon: WIcons.trash, danger: true),
      ],
    );
    if (pick == null || !mounted) return;
    final repo = ref.read(calendarRepositoryProvider);
    switch (pick) {
      case 'edit':
        widget.onEdit();
      case 'hide':
        widget.onClose();
      case 'one':
        ref.set(selectedOccurrenceProvider, null);
        await repo.skipDay(o.event.id, o.day);
      case 'all':
        final meetingDeleted = o.event.leadsMeeting ? ref.read(calendarMeetingDeletedProvider) : null;
        // This one also cancels a planned meeting, so it asks first.
        if (meetingDeleted != null) {
          final yes = await confirmWSheet(context, title: 'Delete “${o.event.title}”?', note: 'It goes for everyone in it. $meetingGoesToo', confirmLabel: 'Delete', danger: true);
          if (!yes || !mounted) return;
        }
        ref.set(selectedOccurrenceProvider, null);
        await repo.deleteEvent(o.event.id);
        await meetingDeleted?.call(o.event);
    }
  }

  Future<void> _alert(BuildContext anchor) async {
    final e = widget.occ.event;
    final pick = await showPopMenu<int>(
      anchor,
      alignRight: true,
      width: 180,
      items: [for (final m in alertChoices) PopItem(label: alertWords(m), value: m ?? -1, checked: m == e.alertMinutes)],
    );
    if (pick == null || !mounted) return;
    await ref.read(calendarRepositoryProvider).saveEvent(e.copyWith(alertMinutes: pick < 0 ? null : pick));
  }

  Future<void> _addFollowUp(Slot slot) async {
    final e = widget.occ.event;
    final repo = ref.read(calendarRepositoryProvider);
    final made = await repo.addEvent(
      CalendarEvent(
        id: '',
        calendarId: e.calendarId,
        title: 'Follow-up: ${e.title}',
        start: slot.start,
        end: slot.end,
        people: e.people.isEmpty ? [repo.me] : e.people,
        call: e.call,
        alertMinutes: 10,
      ),
    );
    if (!mounted) return;
    ref.set(pickedSlotProvider, null);
    widget.onAdded(made);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final o = widget.occ;
    final e = o.event;
    final now = ref.watch(nowProvider);
    final today = Day.of(now);
    final people = ref.watch(teamPeopleProvider);
    final brief = ref.watch(calendarBriefsProvider).value?[e.id];
    final join = ref.watch(calendarJoinCallProvider);
    final message = ref.watch(calendarMessageProvider);
    final copyInvitation = e.call && e.meeting != null ? ref.watch(calendarCopyInvitationProvider) : null;
    final prepare = ref.watch(calendarPrepareProvider);
    final listen = ref.watch(calendarListenProvider);
    final open = ref.watch(calendarOpenLinkProvider);
    final picked = ref.watch(pickedSlotProvider);
    final slot = picked != null && picked.$1 == o.key && picked.$2 < widget.slots.length ? picked.$2 : -1;
    final color = calendarColor(t, widget.calendar);
    final soon = startsInWords(o, now);
    final live = isNow(o, now);
    final who = [for (final id in e.people) people.person(id)];
    final count = who.isEmpty ? 'Nobody yet' : (who.length == 1 ? (who.first.id == ref.watch(calendarRepositoryProvider).me ? 'Only you' : '1 person') : '${who.length} people');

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
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(widget.calendar?.name ?? 'Calendar', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                  ),
                  WIconButton(icon: WIcons.pencil, label: 'Edit event', onTap: widget.onEdit),
                  Builder(
                    builder: (anchor) => WIconButton(icon: WIcons.ellipsis, label: 'More', onTap: () => _more(anchor)),
                  ),
                  if (widget.floating) WIconButton(icon: WIcons.x, label: 'Close details', onTap: widget.onClose),
                ],
              ),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    e.title,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 17, height: 1.4, fontWeight: FontWeight.w700, letterSpacing: -.2, color: t.tx),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    whenWords(o),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.body.copyWith(color: t.t2),
                  ),
                  if (e.repeat != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(
                        children: [
                          Icon(WIcons.repeat, size: 12, color: t.t2),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(repeatWords(e.repeat, e.firstDay), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                          ),
                        ],
                      ),
                    ),
                  if (soon != null || live)
                    Padding(
                      padding: const EdgeInsets.only(top: 7),
                      child: Row(
                        children: [
                          PulseDot(color: t.accentText),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              live ? 'Happening now' : 'Starts $soon',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, height: 1.4, fontWeight: FontWeight.w500, color: t.accentText),
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      for (final p in who.take(6)) Padding(padding: const EdgeInsets.only(right: 5), child: Face(p, size: 28)),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(who.length > 6 ? '+${who.length - 6}, $count' : count, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      if (e.call) ...[
                        Expanded(
                          child: Hinted(
                            hint: join == null ? 'Calls are not set up yet' : null,
                            child: WButton(label: 'Join', icon: WIcons.video, primary: true, height: 30, expand: true, onTap: join == null ? null : () => join(e)),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Hinted(
                          hint: message == null ? 'Chat is not set up yet' : null,
                          child: WButton(label: 'Message', icon: WIcons.messageCircle, height: 30, expand: true, onTap: message == null ? null : () => message(e)),
                        ),
                      ),
                    ],
                  ),
                  // An event that was made by planning a meeting: the message
                  // to send to the people who should come.
                  if (copyInvitation != null) ...[
                    const SizedBox(height: 6),
                    CopyButton(label: 'Copy invitation', height: 30, expand: true, onCopy: () => copyInvitation(e)),
                  ],
                  const SizedBox(height: 12),
                  WCard(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (e.call) ...[const InfoRow(icon: WIcons.lock, label: 'Wren Meetings', value: 'Encrypted'), const Hairline(indent: 38)],
                          if (e.place.isNotEmpty) ...[InfoRow(icon: WIcons.mapPin, label: e.place), const Hairline(indent: 38)],
                          InfoRow(icon: WIcons.bell, label: 'Alert', value: alertWords(e.alertMinutes), onTap: _alert),
                        ],
                      ),
                    ),
                  ),
                  if (e.notes.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Text(e.notes, style: t.body.copyWith(color: t.t2)),
                    ),
                  ],
                  const SizedBox(height: 12),
                  if (brief != null)
                    _BriefCard(key: ValueKey('brief-${e.id}'), brief: brief, onOpen: open, onListen: listen == null ? null : () => listen(e, brief))
                  else
                    WCard(
                      radius: 14,
                      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Spark(alive: _preparing),
                              const SizedBox(width: 10),
                              Expanded(
                                child: _preparing ? ShimmerText('Getting you ready…', style: t.body) : Text('No notes yet.', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body),
                              ),
                              if (!_preparing)
                                Hinted(
                                  hint: prepare == null ? 'AI is not set up yet' : null,
                                  child: WButton(label: 'Get me ready', onTap: prepare == null ? null : () => _prepare(prepare)),
                                ),
                            ],
                          ),
                          if (_problem != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 6, left: 26),
                              child: Text(_problem!, style: t.caption.copyWith(color: t.bad)),
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(2, 4, 2, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Expanded(
                          child: Text('Find a time', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong),
                        ),
                        const SizedBox(width: 8),
                        Text('30 min follow-up', maxLines: 1, style: t.caption),
                      ],
                    ),
                  ),
                  for (var i = 0; i < widget.slots.length; i++) ...[
                    if (i > 0) const SizedBox(height: 6),
                    _SlotRow(key: ValueKey('slot-$i'), slot: widget.slots[i], today: today, picked: slot == i, onTap: () => ref.set(pickedSlotProvider, slot == i ? null : (o.key, i))),
                  ],
                  Padding(
                    padding: const EdgeInsets.fromLTRB(2, 8, 2, 0),
                    child: Text(
                      slot >= 0
                          ? 'Picked ${_slotDay(widget.slots[slot].day, today)}, ${minutesText(widget.slots[slot].startMin)}.'
                          : switch (widget.slots.length) {
                              0 => 'No time in the next weeks when everyone is free.',
                              1 => 'Everyone is free then.',
                              2 => 'Everyone is free in both.',
                              _ => 'Everyone is free in all three.',
                            },
                      style: t.caption,
                    ),
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 220),
                    curve: WMotion.easeOut,
                    alignment: Alignment.topCenter,
                    child: slot < 0
                        ? const SizedBox(width: double.infinity)
                        : Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: WButton(label: 'Add follow-up', icon: WIcons.plus, primary: true, height: 30, expand: true, onTap: () => _addFollowUp(widget.slots[slot])),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _slotDay(Day d, Day today) => d == today ? 'Today' : d.weekdayDayMonth;

/// One free time. Picked, it gets a blue edge and a tick.
class _SlotRow extends StatelessWidget {
  const _SlotRow({super.key, required this.slot, required this.today, required this.picked, required this.onTap});
  final Slot slot;
  final Day today;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final time = '${minutesText(slot.startMin)} to ${minutesText(slot.startMin + slot.minutes)}';
    return Pressable(
      onTap: onTap,
      radius: 9,
      pressScale: .98,
      selected: picked,
      label: '${_slotDay(slot.day, today)}, $time',
      builder: (context, s) => AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        height: 38,
        padding: const EdgeInsets.only(left: 12, right: 10),
        decoration: BoxDecoration(
          color: picked ? t.accent.withValues(alpha: .16) : (s.hovered ? t.f2 : t.f1),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: picked ? t.accent : t.line2, width: picked ? 1.5 : .5),
        ),
        child: Row(
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 120),
              child: Text(
                _slotDay(slot.day, today),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.body.copyWith(height: 1.2, fontWeight: FontWeight.w500),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(time, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption.copyWith(height: 1.2)),
            ),
            const SizedBox(width: 8),
            if (picked)
              Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
                child: const Icon(WIcons.check, size: 12, color: Colors.white),
              ).pop(origin: Alignment.center)
            else
              Text('All free', maxLines: 1, style: t.caption.copyWith(height: 1.2)),
          ],
        ),
      ),
    );
  }
}

/// "Before this meeting": a few numbered lines from AI, each with a link to
/// where it comes from.
class _BriefCard extends StatefulWidget {
  const _BriefCard({super.key, required this.brief, required this.onOpen, required this.onListen});
  final EventBrief brief;
  final void Function(BriefLink)? onOpen;
  final VoidCallback? onListen;

  @override
  State<_BriefCard> createState() => _BriefCardState();
}

class _BriefCardState extends State<_BriefCard> {
  final _taps = <TapGestureRecognizer>[];

  @override
  void dispose() {
    for (final r in _taps) {
      r.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final brief = widget.brief;
    final open = widget.onOpen;
    for (final r in _taps) {
      r.dispose();
    }
    _taps.clear();

    InlineSpan link(BriefLink l) {
      TapGestureRecognizer? tap;
      if (open != null) {
        tap = TapGestureRecognizer()..onTap = () => open(l);
        _taps.add(tap);
      }
      return TextSpan(
        text: l.label,
        style: TextStyle(color: open == null ? t.accentText.withValues(alpha: .55) : t.accentText),
        recognizer: tap,
        mouseCursor: open == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
      );
    }

    return WCard(
      radius: 14,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Spark(),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Before this meeting', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
              ),
              if (brief.onDevice) ...[const SizedBox(width: 8), Text('On ${os.thisDevice}', maxLines: 1, style: t.caption)],
            ],
          ),
          const SizedBox(height: 9),
          for (var i = 0; i < brief.points.length; i++)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: SizedBox(
                      width: 8,
                      child: Text('${i + 1}', maxLines: 1, softWrap: false, overflow: TextOverflow.clip, style: t.captionStrong),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        text: brief.points[i].text,
                        children: [
                          if (brief.points[i].link != null) ...[const TextSpan(text: ' '), link(brief.points[i].link!)],
                        ],
                      ),
                      style: t.body,
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 11),
          Row(
            children: [
              Hinted(
                hint: widget.onListen == null ? 'Reading aloud is not set up yet' : null,
                child: WButton(label: 'Listen', icon: WIcons.speaker, onTap: widget.onListen),
              ),
              if (brief.doc != null) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Hinted(
                    hint: open == null ? 'Opening this is not set up yet' : null,
                    child: WButton(label: 'Open doc', onTap: open == null ? null : () => open(brief.doc!)),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
