import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/surfaces.dart';
import 'guest_door.dart';
import 'guests_state.dart';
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
              ).animate().fadeIn(duration: const Duration(milliseconds: 180)).moveX(begin: 28, end: 0, duration: const Duration(milliseconds: 420), curve: WMotion.easeOut),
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

/// Copies the guest link. True when it is on the clipboard.
Future<bool> copyGuestLink(WidgetRef ref) async {
  final link = await ref.read(callGuestsProvider.notifier).linkToShare();
  if (link == null) return false;
  await Clipboard.setData(ClipboardData(text: link));
  return true;
}

/// "Invite" at the top of a call: the code for teammates, the link for guests.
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
                    .fadeIn(duration: const Duration(milliseconds: 140))
                    .scaleXY(begin: .94, end: 1, duration: const Duration(milliseconds: 300), curve: WMotion.spring, alignment: Alignment.topRight),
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
              Text('They join in a browser, without Wren. You let each one in.', style: t.caption.copyWith(height: 1.4)),
              const SizedBox(height: 10),
              CopyButton(
                label: guests.busy ? 'One moment…' : (guests.newLinkNext ? 'Copy new guest link' : 'Copy guest link'),
                icon: WIcons.link,
                primary: true,
                height: 30,
                expand: true,
                onCopy: () => copyGuestLink(ref),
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
              if (guests.problem != null) ...[const SizedBox(height: 10), Text(guests.problem!, style: t.caption.copyWith(color: t.warn, height: 1.4)).rise(4)],
            ],
          ],
        ),
      ),
    );
  }
}

/// A button that says "Copied" for a moment after it did its work. It keeps
/// its size, so nothing jumps.
class CopyButton extends StatefulWidget {
  const CopyButton({super.key, required this.label, required this.onCopy, this.icon = WIcons.copy, this.primary = false, this.height = 26, this.expand = false});
  final String label;
  final IconData icon;
  final bool primary, expand;
  final double height;

  /// True when it was copied.
  final Future<bool> Function() onCopy;

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  bool _done = false;
  Timer? _back;

  @override
  void dispose() {
    _back?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    if (!await widget.onCopy() || !mounted) return;
    setState(() => _done = true);
    _back?.cancel();
    _back = Timer(const Duration(seconds: 2), () => setState(() => _done = false));
  }

  @override
  Widget build(BuildContext context) {
    Widget button({required bool done}) => WButton(
      label: done ? 'Copied' : widget.label,
      icon: done ? WIcons.check : widget.icon,
      primary: widget.primary,
      height: widget.height,
      expand: widget.expand,
      onTap: done == _done ? _copy : null,
    );
    if (widget.expand) return button(done: _done);
    return Stack(
      alignment: Alignment.center,
      children: [
        // The longer of the two words sets the size.
        Visibility(visible: !_done, maintainSize: true, maintainAnimation: true, maintainState: true, child: button(done: false)),
        if (_done) Positioned.fill(child: button(done: true)),
      ],
    );
  }
}
