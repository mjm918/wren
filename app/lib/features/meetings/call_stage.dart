import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import 'call_models.dart';

// The tiles are dark in both looks, like a video picture would be. These
// colours come from the design board and are not theme colours.
const _tileGrounds = [
  [Color(0xFF3B3C41), Color(0xFF202124)],
  [Color(0xFF34363B), Color(0xFF1C1D20)],
  [Color(0xFF403F43), Color(0xFF252427)],
  [Color(0xFF2E3035), Color(0xFF18191B)],
];
const _selfGround = [Color(0xFF45464C), Color(0xFF26272B)];
const _rim = Color(0x29FFFFFF);
const _labelFill = Color(0x75000000);
const _mutedRed = Color(0xFFFF8A82);

/// The gap between tiles.
const _gap = 10.0;

/// The colour of a face in a call. My own is the same as in the sidebar,
/// everyone else gets the colour the rest of the app gives them.
Color? callFaceColor({required bool isMe}) => isMe ? avatarColors[3] : null;

/// One thing on the stage: a person, the AI note taker, or a shared screen.
class _Spot {
  const _Spot.person(CallParticipant this.person) : ai = false, screen = false;
  const _Spot.ai() : person = null, ai = true, screen = false;
  const _Spot.screen(CallParticipant this.person) : ai = false, screen = true;

  final CallParticipant? person;
  final bool ai, screen;

  String get id => ai ? 'ai' : (screen ? 'screen/${person!.id}' : person!.id);
}

/// Where each tile goes. Pure, so it can be tested.
///
/// With [main] one tile is large and the rest stand in a column on the
/// right. Without it the tiles fill an even grid; a last row that is not
/// full sits in the middle.
Map<String, Rect> layoutCallTiles(Size size, List<String> ids, {String? main}) {
  if (ids.isEmpty) return const {};
  if (main != null && ids.length > 1 && ids.contains(main)) {
    final sideW = (size.width - _gap) / 4;
    final bigW = size.width - _gap - sideW;
    final rest = [
      for (final id in ids)
        if (id != main) id,
    ];
    final rows = math.max(rest.length, 3);
    final h = (size.height - _gap * (rows - 1)) / rows;
    return {main: Rect.fromLTWH(0, 0, bigW, size.height), for (var i = 0; i < rest.length; i++) rest[i]: Rect.fromLTWH(bigW + _gap, i * (h + _gap), sideW, h)};
  }
  final n = ids.length;
  final cols = n <= 1 ? 1 : (n <= 4 ? 2 : 3);
  final rows = (n / cols).ceil();
  final w = (size.width - _gap * (cols - 1)) / cols;
  final h = (size.height - _gap * (rows - 1)) / rows;
  final out = <String, Rect>{};
  for (var i = 0; i < n; i++) {
    final row = i ~/ cols;
    final inRow = row == rows - 1 ? n - row * cols : cols;
    final left = (size.width - (inRow * w + (inRow - 1) * _gap)) / 2;
    out[ids[i]] = Rect.fromLTWH(left + (i % cols) * (w + _gap), row * (h + _gap), w, h);
  }
  return out;
}

/// The tiles of everyone in the call, with my own small picture on top.
class CallStage extends StatefulWidget {
  const CallStage({super.key, required this.session, required this.snapshot, required this.speakerView, required this.aiTile, this.inviteCode, this.onCopyInvite, this.onCopyGuestLink});

  final CallSession session;
  final CallSnapshot snapshot;
  final bool speakerView;

  /// Shows the "Wren AI, taking notes" tile.
  final bool aiTile;

  /// Shown with a copy button while I am alone in the call.
  final String? inviteCode;
  final Future<bool> Function()? onCopyInvite;

  /// Null where there are no guest links.
  final Future<bool> Function()? onCopyGuestLink;

  @override
  State<CallStage> createState() => _CallStageState();
}

class _CallStageState extends State<CallStage> {
  /// The person in the large tile of the speaker view: whoever spoke last.
  String? _mainId;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(CallStage old) {
    super.didUpdateWidget(old);
    _follow();
  }

  void _follow() {
    final others = widget.snapshot.others;
    final talking = others.where((p) => p.speaking).firstOrNull;
    if (talking != null) {
      _mainId = talking.id;
    } else if (!others.any((p) => p.id == _mainId)) {
      _mainId = others.firstOrNull?.id;
    }
  }

  @override
  Widget build(BuildContext context) {
    final snap = widget.snapshot;
    final me = snap.me;
    final others = snap.others;
    final sharer = others.where((p) => p.screenSharing).firstOrNull ?? (me != null && me.screenSharing ? me : null);
    final alone = others.isEmpty && sharer == null;

    // At most nine tiles. Past that the picture gets too small to be useful.
    final spots = <_Spot>[
      if (sharer != null) _Spot.screen(sharer),
      if (alone && me != null) _Spot.person(me),
      for (final p in others) _Spot.person(p),
      if (widget.aiTile && !alone) const _Spot.ai(),
    ].take(9).toList();

    final speaker = spots.length > 1 && (widget.speakerView || sharer != null);
    final main = !speaker ? null : (sharer != null ? spots.first.id : (_mainId ?? spots.first.id));
    final shown = speaker
        ? [
            for (final s in spots)
              if (s.id == main) s,
            ...spots.where((s) => s.id != main).take(4),
          ]
        : spots;

    return LayoutBuilder(
      builder: (context, box) {
        final size = box.biggest;
        final rects = layoutCallTiles(size, [for (final s in shown) s.id], main: main);
        final selfRight = speaker ? (size.width - _gap) / 4 + _gap + 12 : 12.0;
        // My own picture gets smaller with the stage. When it would still sit
        // on the face of the tile under it, it shrinks until it is clear of
        // the face at the side or below it, but never under 96 wide.
        var selfWidth = math.min((size.width * .185).clamp(96.0, 156.0), size.height * .42);
        final anchor = Offset(size.width - selfRight - 1, size.height - 13);
        final underId = rects.keys.where((id) => rects[id]!.contains(anchor)).firstOrNull;
        if (underId != null) {
          final under = rects[underId]!;
          final face = _faceSize(under.size, !speaker ? 96 : (underId == main ? 136 : 80)) / 2;
          final besideFace = under.width / 2 - face - 20;
          final belowFace = (under.height / 2 - face - 20) * 156 / 100;
          selfWidth = math.min(selfWidth, math.max(96.0, math.max(besideFace, belowFace)));
        }
        final selfHeight = selfWidth * 100 / 156;
        final selfRect = Rect.fromLTWH(size.width - selfRight - selfWidth, size.height - 12 - selfHeight, selfWidth, selfHeight);
        final showSelf = me != null && !alone;

        // Still on the face at its smallest size: the faces get smaller.
        double? tightFace;
        if (showSelf && underId != null) {
          final under = rects[underId]!;
          final dx = math.max(0.0, selfRect.left - under.center.dx);
          final dy = math.max(0.0, selfRect.top - under.center.dy);
          final clear = (math.sqrt(dx * dx + dy * dy) - 8) * 2;
          final normal = _faceSize(under.size, !speaker ? 96 : (underId == main ? 136 : 80));
          if (normal > clear) tightFace = math.max(44.0, clear);
        }

        /// How much of a tile's name label my own picture would cover.
        double covered(Rect tile) {
          if (!showSelf || !tile.overlaps(selfRect) || selfRect.top > tile.bottom - 10) return 0;
          return math.max(0, tile.right - 10 - selfRect.left + 8);
        }

        return Stack(
          clipBehavior: Clip.none,
          children: [
            for (var i = 0; i < shown.length; i++)
              AnimatedPositioned.fromRect(
                key: ValueKey(shown[i].id),
                duration: const Duration(milliseconds: 420),
                curve: WMotion.easeOut,
                rect: rects[shown[i].id]!,
                child:
                    _tile(
                          context,
                          shown[i],
                          i,
                          big: !speaker ? null : shown[i].id == main,
                          alone: alone,
                          labelInset: covered(rects[shown[i].id]!),
                          // In the grid all faces stay the same size.
                          face: !speaker || shown[i].id == underId ? tightFace : null,
                          shortLabel: rects[shown[i].id]!.width - 20 - covered(rects[shown[i].id]!) < 176,
                        )
                        .animate(delay: Duration(milliseconds: 40 + 60 * i))
                        .fadeIn(duration: WMotion.rise, curve: WMotion.easeOut)
                        .scaleXY(begin: .96, end: 1, duration: WMotion.rise, curve: WMotion.easeOut),
              ),
            if (showSelf)
              AnimatedPositioned(
                key: const ValueKey('self'),
                duration: const Duration(milliseconds: 420),
                curve: WMotion.easeOut,
                right: selfRight,
                bottom: 12,
                child: SelfView(
                  me: me,
                  video: widget.session.videoFor(me.id),
                  width: selfWidth,
                  height: selfHeight,
                ).animate(delay: const Duration(milliseconds: 300)).fadeIn(duration: WMotion.rise, curve: WMotion.easeOut).scaleXY(begin: .96, end: 1, duration: WMotion.rise, curve: WMotion.easeOut),
              ),
          ],
        );
      },
    );
  }

  Widget _tile(BuildContext context, _Spot spot, int index, {required bool? big, required bool alone, double labelInset = 0, double? face, bool shortLabel = false}) {
    final p = spot.person;
    final avatar = face ?? (big == null ? 96.0 : (big ? 136.0 : 80.0));
    if (spot.ai) {
      return CallTile(
        name: 'Wren AI',
        // The long name does not fit next to my own picture in a small tile.
        label: shortLabel ? 'Wren AI' : 'Wren AI, taking notes',
        ai: true,
        variant: index,
        avatarSize: avatar,
        labelInset: labelInset,
      );
    }
    if (spot.screen) {
      final mine = p!.isMe;
      return CallTile(
        name: p.name,
        label: mine ? 'Your screen' : '${p.name.split(' ').first}\'s screen${p.guest ? ' (guest)' : ''}',
        variant: index,
        avatarSize: avatar,
        labelInset: labelInset,
        screenIcon: true,
        // My own screen is not drawn here: it would show this window inside itself.
        video: mine ? null : widget.session.videoFor(p.id, screen: true),
        note: mine ? 'You are sharing your screen.' : null,
      );
    }
    return CallTile(
      name: p!.name,
      label: p.isMe ? 'You' : (p.guest ? '${p.name} (guest)' : p.name),
      color: callFaceColor(isMe: p.isMe),
      variant: index,
      avatarSize: avatar,
      labelInset: labelInset,
      speaking: p.speaking,
      muted: !p.micOn,
      handRaised: p.handRaised,
      video: widget.session.videoFor(p.id),
      note: alone ? 'No one else is here yet.' : null,
      action: alone && widget.inviteCode != null && widget.onCopyInvite != null ? 'Copy the code ${widget.inviteCode}' : null,
      onAction: widget.onCopyInvite,
      guestAction: alone ? widget.onCopyGuestLink : null,
    );
  }
}

BoxDecoration _ground(List<Color> colors, double radius) => BoxDecoration(
  borderRadius: BorderRadius.circular(radius),
  // 155 degrees in the board's CSS: mostly down, a little to the right.
  gradient: LinearGradient(begin: const Alignment(-.42, -.9), end: const Alignment(.42, .9), colors: colors),
);

/// How large the round face in a tile is. Smaller in small tiles, so it
/// always stays inside.
double _faceSize(Size tile, double wanted, {bool withNote = false}) {
  final room = math.min(tile.width, tile.height - (withNote ? 70 : 0));
  return math.max(28.0, math.min(wanted, room * .52));
}

/// The soft light at the top of a tile.
class _TopLight extends StatelessWidget {
  const _TopLight();

  @override
  Widget build(BuildContext context) => const DecoratedBox(
    decoration: BoxDecoration(
      gradient: RadialGradient(center: Alignment(0, -.44), radius: .9, colors: [Color(0x17FFFFFF), Color(0x00FFFFFF)], stops: [0, .62]),
    ),
  );
}

/// One person (or the AI, or a shared screen) on the stage.
class CallTile extends StatelessWidget {
  const CallTile({
    super.key,
    required this.name,
    required this.label,
    this.video,
    this.color,
    this.ai = false,
    this.speaking = false,
    this.muted = false,
    this.handRaised = false,
    this.screenIcon = false,
    this.avatarSize = 96,
    this.variant = 0,
    this.labelInset = 0,
    this.note,
    this.action,
    this.onAction,
    this.guestAction,
  });

  final String name;
  final String label;
  final Widget? video;

  /// The colour of the face. Null picks one from the name.
  final Color? color;
  final bool ai, speaking, muted, handRaised, screenIcon;
  final double avatarSize;
  final int variant;

  /// Room to keep free at the right of the name, for what floats over it.
  final double labelInset;

  /// A line under the avatar, like "No one else is here yet."
  final String? note;
  final String? action;
  final Future<bool> Function()? onAction;

  /// Copies the link for people without Wren.
  final Future<bool> Function()? guestAction;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      decoration: _ground(_tileGrounds[variant % _tileGrounds.length], 16),
      // The blue line around whoever is talking sits outside the tile.
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: speaking ? t.accent : t.accent.withValues(alpha: 0), width: 2.5, strokeAlign: BorderSide.strokeAlignOutside),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: LayoutBuilder(
          builder: (context, box) {
            // The second button needs room of its own.
            final forFace = Size(box.maxWidth, box.maxHeight - (guestAction == null ? 0 : 36));
            final size = _faceSize(forFace, avatarSize, withNote: note != null);
            return Stack(
              fit: StackFit.expand,
              children: [
                const _TopLight(),
                if (video != null)
                  video!
                else
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _Face(name: name, color: color, ai: ai, screen: screenIcon, size: size, speaking: speaking),
                        if (note != null) ...[
                          const SizedBox(height: 16),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Text(
                              note!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13, height: 1.4, color: Color(0xD6FFFFFF)),
                            ),
                          ),
                        ],
                        if (action != null) ...[
                          const SizedBox(height: 10),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: _TileButton(label: action!, onTap: onAction),
                          ),
                        ],
                        if (guestAction != null) ...[
                          const SizedBox(height: 8),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: _TileButton(label: 'Copy guest link', icon: WIcons.link, onTap: guestAction),
                          ),
                        ],
                      ],
                    ),
                  ),
                // Drawn over the buttons, so clicks have to pass through it.
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: _rim, width: .5),
                    ),
                  ),
                ),
                Positioned(
                  left: 10,
                  right: 10 + math.min(labelInset, math.max(0.0, box.maxWidth - 80)),
                  bottom: 10,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _NameLabel(
                      text: label,
                      lead: ai
                          ? const PulseDot()
                          : screenIcon
                          ? const Icon(WIcons.screenShare, size: 13, color: Colors.white)
                          : speaking
                          ? const _SpeakingBars()
                          : Icon(muted ? WIcons.micOff : WIcons.mic, size: 13, color: muted ? _mutedRed : Colors.white),
                    ),
                  ),
                ),
                if (handRaised) const Positioned(right: 10, top: 10, child: _HandBadge()),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The round face in the middle of a tile, with a ring that spreads out
/// while the person talks.
class _Face extends StatelessWidget {
  const _Face({required this.name, required this.ai, required this.screen, required this.size, required this.speaking, this.color});
  final String name;
  final Color? color;
  final bool ai, screen, speaking;
  final double size;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: size),
      duration: const Duration(milliseconds: 350),
      curve: WMotion.easeOut,
      builder: (context, s, _) => SizedBox(
        width: s,
        height: s,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (speaking)
              Positioned.fill(
                left: -8,
                top: -8,
                right: -8,
                bottom: -8,
                child:
                    DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: const Color(0x6BFFFFFF), width: 1.5),
                          ),
                        )
                        .animate(onPlay: (c) => c.repeat())
                        .scaleXY(begin: .94, end: 1.18, duration: const Duration(milliseconds: 1800), curve: Curves.easeOut)
                        .fade(begin: .9, end: 0, duration: const Duration(milliseconds: 1800), curve: Curves.easeOut),
              ),
            DecoratedBox(
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: Color(0x52000000), blurRadius: 26, offset: Offset(0, 10))],
              ),
              child: screen
                  ? Container(
                      width: s,
                      height: s,
                      decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0x24FFFFFF)),
                      child: Icon(WIcons.screenShare, size: s * .42, color: Colors.white),
                    )
                  : Avatar(name: name, color: color, size: s, ai: ai),
            ),
          ],
        ),
      ),
    );
  }
}

/// Five small bars that move while someone talks. They stay tall enough to
/// read as bars at every moment.
class _SpeakingBars extends StatefulWidget {
  const _SpeakingBars();

  @override
  State<_SpeakingBars> createState() => _SpeakingBarsState();
}

class _SpeakingBarsState extends State<_SpeakingBars> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, _) => CustomPaint(size: const Size(18.5, 13), painter: _BarsPainter(_c.value)),
  );
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.t);
  final double t;

  static const _tall = [.5, .95, .68, 1.0, .46];
  static const _late = [0.0, .35, .7, .15, .5];

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Colors.white;
    for (var i = 0; i < _tall.length; i++) {
      final move = .76 + .24 * math.sin((t + _late[i]) * 2 * math.pi);
      final h = size.height * _tall[i] * move;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(i * 4.0, (size.height - h) / 2, 2.5, h), const Radius.circular(1.25)), paint);
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => old.t != t;
}

/// The small dark label with the name, at the bottom left of a tile.
class _NameLabel extends StatelessWidget {
  const _NameLabel({required this.text, this.lead, this.small = false});
  final String text;
  final Widget? lead;
  final bool small;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          height: small ? 22 : 26,
          padding: EdgeInsets.symmetric(horizontal: small ? 7 : 9),
          decoration: BoxDecoration(
            color: _labelFill,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: _rim, width: .5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (lead != null) ...[lead!, const SizedBox(width: 6)],
              Flexible(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: small ? 11 : 12, height: 1.2, fontWeight: FontWeight.w500, color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HandBadge extends StatelessWidget {
  const _HandBadge();

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Semantics(
      label: 'Hand is up',
      child: Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(color: t.accent, borderRadius: BorderRadius.circular(8)),
        child: const Icon(WIcons.hand, size: 14, color: Colors.white),
      ),
    ).pop(origin: Alignment.center);
  }
}

/// A button that sits on a dark tile.
/// Copies something, and says "Copied" for a moment when it did. It keeps its
/// size, so nothing jumps.
class _TileButton extends StatefulWidget {
  const _TileButton({required this.label, this.icon = WIcons.copy, this.onTap});
  final String label;
  final IconData icon;

  /// True when it was copied.
  final Future<bool> Function()? onTap;

  @override
  State<_TileButton> createState() => _TileButtonState();
}

class _TileButtonState extends State<_TileButton> {
  bool _done = false;
  Timer? _back;

  @override
  void dispose() {
    _back?.cancel();
    super.dispose();
  }

  Future<void> _tap() async {
    if (!await (widget.onTap?.call() ?? Future.value(false)) || !mounted) return;
    setState(() => _done = true);
    _back?.cancel();
    _back = Timer(const Duration(seconds: 2), () => setState(() => _done = false));
  }

  static const _style = TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w500, color: Colors.white);

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: _tap,
      pressScale: .97,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(color: s.pressed ? const Color(0x3DFFFFFF) : (s.hovered ? const Color(0x2EFFFFFF) : const Color(0x1FFFFFFF)), borderRadius: BorderRadius.circular(7)),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Opacity(
              opacity: _done ? 0 : 1,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(widget.icon, size: 14, color: Colors.white),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(widget.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: _style),
                  ),
                ],
              ),
            ),
            if (_done)
              const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(WIcons.check, size: 14, color: Colors.white),
                  SizedBox(width: 7),
                  Text('Copied', style: _style),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// My own small picture, floating over the stage.
class SelfView extends StatelessWidget {
  const SelfView({super.key, required this.me, this.video, this.width = 156, this.height = 100});
  final CallParticipant me;
  final Widget? video;
  final double width, height;

  static String labelFor(CallParticipant me) => me.cameraOn ? (me.micOn ? 'You' : 'You, muted') : 'You, camera off';

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      width: width,
      height: height,
      decoration: _ground(_selfGround, 12).copyWith(
        boxShadow: [
          BoxShadow(color: t.windowBase, spreadRadius: 2),
          const BoxShadow(color: Color(0x66000000), blurRadius: 26, offset: Offset(0, 12)),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const _TopLight(),
            if (video != null)
              video!
            else // In a small picture the face sits higher, clear of the label.
              Align(
                alignment: Alignment(0, height < 84 ? -.55 : 0),
                child: Avatar(name: me.name, color: callFaceColor(isMe: true), size: math.min(40, height * .4)),
              ),
            Positioned(
              left: 6,
              right: 6,
              bottom: 6,
              child: Align(
                alignment: Alignment.centerLeft,
                child: _NameLabel(text: labelFor(me), small: true),
              ),
            ),
            if (me.handRaised) const Positioned(right: 6, top: 6, child: _HandBadge()),
          ],
        ),
      ),
    );
  }
}
