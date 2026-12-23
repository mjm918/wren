import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/surfaces.dart';
import 'guest_door.dart';
import 'guests_state.dart';
import 'meeting_plans.dart';
import 'meetings_state.dart';

/// "Sam wants to join", at the top right of the window like a Mac banner. It
/// shows in every part of the app, because a call goes on while the user
/// looks at something else.
class KnockCards extends ConsumerWidget {
  const KnockCards({super.key});

  static const _most = 3;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final guests = ref.watch(callGuestsProvider);
    final title = ref.watch(activeCallProvider.select((c) => c?.target.title)) ?? '';
    final more = guests.waiting.length - _most;
    final door = ref.read(callGuestsProvider.notifier);
    return SizedBox(
      width: 316,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final g in guests.waiting.take(_most))
            Padding(
              key: ValueKey(g.id),
              padding: const EdgeInsets.only(bottom: 8),
              child: _KnockCard(
                guest: g,
                meeting: title,
                onLetIn: () => door.letIn(g),
                onRefuse: () => door.refuse(g),
              ).animate().fadeIn(duration: const Duration(milliseconds: 90)).moveX(begin: 28, end: 0, duration: const Duration(milliseconds: 420), curve: WMotion.easeOut),
            ),
          if (more > 0)
            PopPanel(
              radius: 10,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                child: Text(more == 1 ? '1 more person is waiting' : '$more more people are waiting', style: t.caption),
              ),
            ),
        ],
      ),
    );
  }
}

class _KnockCard extends StatelessWidget {
  const _KnockCard({required this.guest, required this.meeting, required this.onLetIn, required this.onRefuse});
  final Guest guest;
  final String meeting;
  final VoidCallback onLetIn, onRefuse;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Semantics(
      container: true,
      liveRegion: true,
      child: PopPanel(
        radius: 14,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Avatar(name: guest.name, size: 36),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${guest.name} wants to join', maxLines: 2, overflow: TextOverflow.ellipsis, style: t.bodyStrong),
                        const SizedBox(height: 1),
                        Text(meeting.isEmpty ? 'Guest, not on your team' : 'Guest, for $meeting', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 11),
              Row(
                children: [
                  Expanded(
                    child: WButton(label: 'Say no', height: 28, expand: true, onTap: onRefuse),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: WButton(label: 'Let in', primary: true, height: 28, expand: true, onTap: onLetIn),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Copies the message that invites people to the call that is on: what it
/// is, that it is on now, and how to get in. The guest link is in it when
/// this call can have guests; it is made now when there is none yet. True
/// when the message is on the clipboard.
Future<bool> copyCallInvitation(WidgetRef ref) async {
  final meeting = ref.read(activeCallProvider)?.meeting;
  // A link that is being made is not asked for a second time.
  if (meeting == null || ref.read(callGuestsProvider).busy) return false;
  final text = await ref.read(meetingPlansProvider).invitation(meeting, live: true);
  await Clipboard.setData(ClipboardData(text: text));
  return true;
}

/// "Invite" at the top of a call: the invitation to send, the code for
/// teammates, and whether guests can ask to join.
class InviteButton extends ConsumerStatefulWidget {
  const InviteButton({super.key, required this.code, this.small = false});

  /// What teammates type to join.
  final String code;

  /// Only the icon, where there is little room.
  final bool small;

  @override
  ConsumerState<InviteButton> createState() => _InviteButtonState();
}

class _InviteButtonState extends ConsumerState<InviteButton> {
  final _menu = OverlayPortalController();
  final _link = LayerLink();

  void _toggle() {
    if (!_menu.isShowing) ref.read(callGuestsProvider.notifier).clearProblem();
    _menu.toggle();
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _menu,
        overlayChildBuilder: (context) => Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _menu.hide),
            ),
            Positioned(
              left: 0,
              top: 0,
              child: CompositedTransformFollower(
                link: _link,
                showWhenUnlinked: false,
                targetAnchor: Alignment.bottomRight,
                followerAnchor: Alignment.topRight,
                offset: const Offset(0, 8),
                child: SizedBox(width: 296, child: InvitePanel(code: widget.code))
                    .animate()
                    .fadeIn(duration: const Duration(milliseconds: 90))
                    .scaleXY(begin: .94, end: 1, duration: WMotion.open, curve: WMotion.spring, alignment: Alignment.topRight),
              ),
            ),
          ],
        ),
        child: widget.small ? WIconButton(icon: WIcons.userPlus, label: 'Invite people', onTap: _toggle) : WButton(label: 'Invite', icon: WIcons.userPlus, onTap: _toggle),
      ),
    );
  }
}

class InvitePanel extends ConsumerWidget {
  const InvitePanel({super.key, required this.code});
  final String code;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final guests = ref.watch(callGuestsProvider);
    final on = guests.link?.on ?? false;
    return PopPanel(
      radius: 14,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Invite people', style: t.bodyStrong),
            const SizedBox(height: 2),
            Text(
              guests.possible ? 'A message with the link and how to join. Paste it into a chat or an email.' : 'A message with the code and how to join. Paste it into a chat or an email.',
              style: t.caption.copyWith(height: 1.4),
            ),
            const SizedBox(height: 10),
            CopyButton(label: guests.busy ? 'One moment…' : 'Copy invitation', primary: true, height: 30, expand: true, onCopy: () => copyCallInvitation(ref)),
            const SizedBox(height: 14),
            const Hairline(),
            const SizedBox(height: 13),
            Text('Your team', style: t.bodyStrong),
            const SizedBox(height: 2),
            Text('They type this code under Meetings.', style: t.caption),
            const SizedBox(height: 9),
            WCard(
              radius: 9,
              padding: const EdgeInsets.fromLTRB(11, 6, 6, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(code, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body),
                  ),
                  const SizedBox(width: 8),
                  CopyButton(
                    label: 'Copy code',
                    onCopy: () async {
                      await Clipboard.setData(ClipboardData(text: code));
                      return true;
                    },
                  ),
                ],
              ),
            ),
            if (guests.possible) ...[
              const SizedBox(height: 14),
              const Hairline(),
              const SizedBox(height: 13),
              Text('Guests', style: t.bodyStrong),
              const SizedBox(height: 2),
              Text(
                switch ((guests.link?.on ?? true, guests.newLinkNext)) {
                  (true, _) => 'They join in a browser with the link in the invitation, without Wren. You let each one in.',
                  // Nobody is in by the old link: it stays off for good.
                  (false, true) => 'The guest link is off. The next invitation you copy has a new link.',
                  (false, false) => 'The guest link is off. Copying the invitation turns it on again.',
                },
                style: t.caption.copyWith(height: 1.4),
              ),
              if (guests.link != null) ...[
                const SizedBox(height: 11),
                Row(
                  children: [
                    Expanded(child: Text(on ? 'Guests can ask to join' : 'The guest link is off', style: t.body)),
                    WSwitch(
                      label: 'Guests can ask to join',
                      value: on,
                      onChanged: (v) => ref.read(callGuestsProvider.notifier).turn(on: v),
                    ),
                  ],
                ),
              ],
              if (guests.problem != null) ...[const SizedBox(height: 10), Text(guests.problem!, style: t.caption.copyWith(color: t.warn, height: 1.4))],
            ],
          ],
        ),
      ),
    );
  }
}
