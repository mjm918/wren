import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shell/sidebar.dart' show LiveDot;
import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/icons.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import 'call_chat.dart';
import 'call_models.dart';
import 'call_stage.dart';
import 'call_view.dart' show CountMark;
import 'leave_call.dart';
import 'meetings_state.dart';
import 'recording/recording_state.dart';
import 'recording_signs.dart';

/// Where the small window sits: the space to the right and below it, so it
/// stays in its corner when the app window changes size.
@immutable
class FloatPlace {
  /// It starts a little higher than the corner: the box to write in and its
  /// button are at the bottom of a chat.
  const FloatPlace({this.right = 16, this.bottom = 76, this.width = 320, this.height = 200});
  final double right, bottom, width, height;

  static const minWidth = 220.0, minHeight = 140.0, _edge = 8.0;

  /// Moved and sized so all of it is inside [room].
  FloatPlace inside(Size room) {
    final w = width.clamp(math.min(minWidth, room.width - _edge * 2), math.max(minWidth, room.width - _edge * 2)).toDouble();
    final h = height.clamp(math.min(minHeight, room.height - _edge * 2), math.max(minHeight, room.height - _edge * 2)).toDouble();
    return FloatPlace(
      width: w,
      height: h,
      right: right.clamp(_edge, math.max(_edge, room.width - w - _edge)).toDouble(),
      bottom: bottom.clamp(_edge, math.max(_edge, room.height - h - _edge)).toDouble(),
    );
  }

  FloatPlace moved(Offset by) => FloatPlace(right: right - by.dx, bottom: bottom - by.dy, width: width, height: height);

  /// One edge or corner is pulled: [x] and [y] are -1 for left and top, 1 for
  /// right and bottom, 0 for an edge that stays.
  FloatPlace pulled(Offset by, int x, int y, Size room) {
    final maxW = x < 0 ? room.width - right - _edge : (x > 0 ? width + right - _edge : width);
    final maxH = y < 0 ? room.height - bottom - _edge : (y > 0 ? height + bottom - _edge : height);
    final w = (width + by.dx * x).clamp(math.min(minWidth, maxW), maxW).toDouble();
    final h = (height + by.dy * y).clamp(math.min(minHeight, maxH), maxH).toDouble();
    return FloatPlace(width: w, height: h, right: x > 0 ? right - (w - width) : right, bottom: y > 0 ? bottom - (h - height) : bottom);
  }
}

final floatPlaceProvider = value<FloatPlace>(const FloatPlace());

/// Put away: only a small button with the meeting's name is left.
final floatHiddenProvider = value<bool>(false);

/// The meeting in a small window, while another part of the app is open.
/// Put it over the whole app; it takes no clicks beside itself.
class FloatingCall extends ConsumerWidget {
  const FloatingCall({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final call = ref.watch(activeCallProvider);
    final away = ref.watch(sectionProvider) != Section.meetings;
    if (call == null || !away) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, box) {
        final room = box.biggest;
        final place = ref.watch(floatPlaceProvider).inside(room);
        final hidden = ref.watch(floatHiddenProvider);
        return Stack(
          children: [
            if (hidden)
              Positioned(right: place.right, bottom: place.bottom, child: _Small(call: call))
            else
              Positioned(
                right: place.right,
                bottom: place.bottom,
                width: place.width,
                height: place.height,
                child: _Window(key: ValueKey(call.session), call: call, place: place, room: room),
              ),
          ],
        );
      },
    );
  }
}

void _back(WidgetRef ref) => ref.set(sectionProvider, Section.meetings);

/// What is left when the small window is put away.
class _Small extends ConsumerWidget {
  const _Small({required this.call});
  final ActiveCall call;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final unread = ref.watch(callChatProvider.select((c) => c.unread));
    return Tooltip(
      message: 'Show the meeting',
      waitDuration: const Duration(milliseconds: 600),
      child: Pressable(
        onTap: () => ref.set(floatHiddenProvider, false),
        pressScale: .97,
        radius: 11,
        label: 'Show the meeting',
        builder: (context, s) => PopPanel(
          radius: 11,
          child: Container(
            height: 36,
            constraints: const BoxConstraints(maxWidth: 240),
            color: s.hovered ? t.f2 : Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (ref.watch(callRecordingProvider.select((r) => r.on))) const RecordingSign(dotOnly: true) else const LiveDot(),
                const SizedBox(width: 9),
                Flexible(
                  child: Text(call.target.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(fontWeight: FontWeight.w500)),
                ),
                if (unread > 0) ...[const SizedBox(width: 8), CountMark(unread)],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Window extends ConsumerStatefulWidget {
  const _Window({super.key, required this.call, required this.place, required this.room});
  final ActiveCall call;
  final FloatPlace place;
  final Size room;

  @override
  ConsumerState<_Window> createState() => _WindowState();
}

class _WindowState extends ConsumerState<_Window> {
  /// Whoever talked last.
  String? _talker;

  void _set(FloatPlace p) => ref.set(floatPlaceProvider, p.inside(widget.room));

  @override
  Widget build(BuildContext context) {
    final session = widget.call.session;
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(16), boxShadow: context.wt.popShadow),
      child: ValueListenableBuilder<CallSnapshot>(
        valueListenable: session.state,
        builder: (context, snap, _) {
          final others = snap.others;
          final talking = others.where((p) => p.speaking).firstOrNull;
          if (talking != null) _talker = talking.id;
          final person = talking ?? others.where((p) => p.id == _talker).firstOrNull ?? others.firstOrNull ?? snap.me;
          final screen = snap.screens.where((s) => !s.mine).lastOrNull;
          final me = snap.me;
          final mic = me?.micOn ?? false;
          return Stack(
            children: [
              // Drag it anywhere, click it to go back to the meeting.
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (d) => _set(widget.place.moved(d.delta)),
                  child: Pressable(
                    onTap: () => _back(ref),
                    pressScale: 1,
                    radius: 16,
                    label: 'Back to the meeting',
                    builder: (context, s) => IgnorePointer(
                      child: screen != null
                          ? CallTile(name: screen.ownerName, label: screen.label, screenIcon: true, avatarSize: 64, labelInset: _buttons, video: session.videoOfScreen(screen.id))
                          : CallTile(
                              key: ValueKey(person?.id),
                              name: person?.name ?? '',
                              label: person == null ? '' : (person.isMe ? 'Only you' : (person.guest ? '${person.name} (guest)' : person.name)),
                              color: callFaceColor(isMe: person?.isMe ?? false),
                              avatarSize: 64,
                              labelInset: _buttons,
                              speaking: person?.speaking ?? false,
                              muted: !(person?.micOn ?? true),
                              video: person == null ? null : session.videoFor(person.id),
                            ),
                    ),
                  ),
                ),
              ),
              const Positioned(top: 15, left: 14, child: RecordingSign(dotOnly: true)),
              Positioned(top: 8, right: 8, child: _TileControl(icon: WIcons.minus, label: 'Hide', onTap: () => ref.set(floatHiddenProvider, true))),
              Positioned(
                right: 8,
                bottom: 8,
                child: Row(
                  children: [
                    if (ref.watch(callChatProvider.select((c) => c.unread)) case final unread when unread > 0) ...[
                      Tooltip(
                        message: 'New messages in the meeting',
                        child: Pressable(
                          onTap: () {
                            ref.set(callChatOpenProvider, true);
                            _back(ref);
                          },
                          radius: 9,
                          label: 'New messages in the meeting',
                          builder: (context, s) => CountMark(unread),
                        ),
                      ),
                      const SizedBox(width: 7),
                    ],
                    _TileControl(icon: mic ? WIcons.mic : WIcons.micOff, label: mic ? 'Mute' : 'Unmute', off: !mic, onTap: () => unawaited(session.setMic(!mic))),
                    const SizedBox(width: 7),
                    _TileControl(icon: WIcons.phone, label: 'Leave the meeting', end: true, onTap: () => unawaited(askToLeave(context, ref))),
                  ],
                ),
              ),
              for (final (x, y) in const [(0, -1), (0, 1), (-1, 0), (1, 0), (-1, -1), (1, -1), (-1, 1), (1, 1)]) _pull(x, y),
            ],
          );
        },
      ),
    );
  }

  /// The room the buttons at the bottom need, so the name does not run
  /// under them.
  static const _buttons = 76.0;

  /// An edge or a corner to change the size with.
  Widget _pull(int x, int y) {
    const edge = 6.0, corner = 14.0;
    final cursor = switch ((x, y)) {
      (0, _) => SystemMouseCursors.resizeUpDown,
      (_, 0) => SystemMouseCursors.resizeLeftRight,
      _ when x == y => SystemMouseCursors.resizeUpLeftDownRight,
      _ => SystemMouseCursors.resizeUpRightDownLeft,
    };
    final isCorner = x != 0 && y != 0;
    return Positioned(
      left: x < 0 ? 0 : (x == 0 ? corner : null),
      right: x > 0 ? 0 : (x == 0 ? corner : null),
      top: y < 0 ? 0 : (y == 0 ? corner : null),
      bottom: y > 0 ? 0 : (y == 0 ? corner : null),
      width: isCorner ? corner : (x != 0 ? edge : null),
      height: isCorner ? corner : (y != 0 ? edge : null),
      child: MouseRegion(
        cursor: cursor,
        child: GestureDetector(
          key: ValueKey('float/$x/$y'),
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (d) => _set(widget.place.pulled(d.delta, x, y, widget.room)),
        ),
      ),
    );
  }
}

/// A round button on top of a picture. The same on every look, like the tiles.
class _TileControl extends StatelessWidget {
  const _TileControl({required this.icon, required this.label, required this.onTap, this.off = false, this.end = false});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool off, end;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    waitDuration: const Duration(milliseconds: 600),
    child: Pressable(
      onTap: onTap,
      pressScale: .92,
      radius: 15,
      label: label,
      builder: (context, s) {
        final bg = end ? (s.hovered ? const Color(0xFFF05A5F) : const Color(0xFFE5484D)) : (off ? Colors.white : (s.hovered ? const Color(0xE6505156) : const Color(0xCC3A3B40)));
        return AnimatedContainer(
          duration: WMotion.fast,
          width: 30,
          height: 30,
          decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
          child: RotationTransition(
            turns: AlwaysStoppedAnimation(end ? .375 : 0),
            child: Icon(icon, size: 15, color: off && !end ? const Color(0xFF1D1D1F) : Colors.white),
          ),
        );
      },
    ),
  );
}
