import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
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

// A button that lies on a picture. It is darker than the labels, so its white
// sign reads on a white screen too. Under the mouse it gets darker on a light
// picture and lighter on a dark one.
const _chipFill = Color(0xB82A2B2F);
const _chipHover = Color(0xF23A3C42);
const _chipPressed = Color(0xF24A4C53);

/// The gap between tiles.
const _gap = 10.0;

/// How long a tile takes to glide to its new place.
const _glide = Duration(milliseconds: 220);

/// A shown screen is about this wide for its height.
const _screenShape = 16 / 10;

/// At most this many shown things share the large place. With more, every picture gets too small to read.
const _mostSameSize = 4;

/// The room at the top left of a shown screen that belongs to the stage's own button ("Enlarge"). What lies
/// over the screen keeps out of it.
const stageButtonRoom = 48.0;

/// The colour of a face in a call. My own is the same as in the sidebar,
/// everyone else gets the colour the rest of the app gives them.
Color? callFaceColor({required bool isMe}) => isMe ? avatarColors[3] : null;

/// One thing on the stage: a person, the AI note taker, a shared screen, or
/// what everybody works on together (a doc, a mind map).
class _Spot {
  const _Spot.person(CallParticipant this.person) : ai = false, screen = null, together = false;
  const _Spot.ai() : person = null, ai = true, screen = null, together = false;
  const _Spot.screen(SharedScreen this.screen) : person = null, ai = false, together = false;
  const _Spot.together() : person = null, ai = false, screen = null, together = true;

  final CallParticipant? person;
  final SharedScreen? screen;
  final bool ai, together;

  String get id => together ? 'together' : (ai ? 'ai' : (screen != null ? 'screen/${screen!.id}' : person!.id));

  /// Something that is shown to everyone: a screen, a window, the doc or the mind map.
  bool get shown => together || screen != null;
}

/// Whether [id] is the id of something shown (see [_Spot.shown]), not of a person.
bool _isShown(String? id) => id == 'together' || (id?.startsWith('screen/') ?? false);

/// [n] tiles of the same size in [cols] columns. A last row that is not full sits in the middle.
List<Rect> _evenGrid(Size size, int n, int cols) {
  final rows = (n / cols).ceil();
  final w = (size.width - _gap * (cols - 1)) / cols;
  final h = (size.height - _gap * (rows - 1)) / rows;
  final out = <Rect>[];
  for (var i = 0; i < n; i++) {
    final row = i ~/ cols;
    final inRow = row == rows - 1 ? n - row * cols : cols;
    final left = (size.width - (inRow * w + (inRow - 1) * _gap)) / 2;
    out.add(Rect.fromLTWH(left + (i % cols) * (w + _gap), row * (h + _gap), w, h));
  }
  return out;
}

/// Where [count] shown screens go when they share one place at the same size. Pure, so it can be tested.
///
/// Every number of columns is tried, and the one that shows a 16:10 picture largest wins. So two screens are
/// stacked or stand side by side, and three or four make a grid of two by two (in a very wide or very tall
/// place they stand in one row or one column).
List<Rect> layoutShownTiles(Size size, int count) {
  if (count <= 0) return const [];
  var best = 1, bestWidth = -1.0;
  for (var cols = 1; cols <= count; cols++) {
    final rows = (count / cols).ceil();
    final w = (size.width - _gap * (cols - 1)) / cols;
    final h = (size.height - _gap * (rows - 1)) / rows;
    // How wide the picture is in a tile of this size.
    final picture = math.min(w, h * _screenShape);
    if (picture > bestWidth + .01) (best, bestWidth) = (cols, picture);
  }
  return _evenGrid(size, count, best);
}

/// Where each tile goes. Pure, so it can be tested.
///
/// With [main] one tile is large and the rest stand in a column on the
/// right. With two or more in [sameSize] these share the large place (see
/// [layoutShownTiles]); with nothing left for the column they take the whole
/// stage. Without both the tiles fill an even grid; a last row that is not
/// full sits in the middle.
Map<String, Rect> layoutCallTiles(Size size, List<String> ids, {String? main, List<String> sameSize = const []}) {
  if (ids.isEmpty) return const {};
  final together = [
    for (final id in sameSize)
      if (ids.contains(id)) id,
  ];
  // What is in the large place: the one large tile, or the ones that share it.
  final large = main != null && ids.contains(main) ? [main] : (together.length > 1 ? together : const <String>[]);
  if (ids.length > 1 && large.isNotEmpty) {
    final sideW = (size.width - _gap) / 4;
    final rest = [
      for (final id in ids)
        if (!large.contains(id)) id,
    ];
    final bigW = rest.isEmpty ? size.width : size.width - _gap - sideW;
    final rows = math.max(rest.length, 3);
    final h = (size.height - _gap * (rows - 1)) / rows;
    final places = layoutShownTiles(Size(bigW, size.height), large.length);
    return {
      for (var i = 0; i < large.length; i++) large[i]: places[i],
      for (var i = 0; i < rest.length; i++) rest[i]: Rect.fromLTWH(bigW + _gap, i * (h + _gap), sideW, h),
    };
  }
  final n = ids.length;
  final places = _evenGrid(size, n, n <= 1 ? 1 : (n <= 4 ? 2 : 3));
  return {for (var i = 0; i < n; i++) ids[i]: places[i]};
}

/// The tiles of everyone in the call, with my own small picture on top.
class CallStage extends StatefulWidget {
  const CallStage({
    super.key,
    required this.session,
    required this.snapshot,
    required this.speakerView,
    required this.aiTile,
    this.onCopyInvite,
    this.together,
    this.overScreen,
    this.backCount = 0,
  });

  final CallSession session;
  final CallSnapshot snapshot;
  final bool speakerView;

  /// Shows the "Wren AI, taking notes" tile.
  final bool aiTile;

  /// "Copy invitation", shown while I am alone in the call. Copies the
  /// message that tells people how to join. Null where nobody can be invited.
  final Future<bool> Function()? onCopyInvite;

  /// The doc or mind map that is open for everyone. It gets the large place,
  /// alone or together with the shown screens.
  final Widget? together;

  /// What lies over a shown screen in the large place: the controls to ask
  /// for the mouse, and the mouse itself. It keeps [stageButtonRoom] at the
  /// top left free.
  final Widget? Function(SharedScreen screen)? overScreen;

  /// Goes up by one each time the user asks with the keyboard (Esc) to have
  /// everything back at its normal size.
  final int backCount;

  @override
  State<CallStage> createState() => _CallStageState();
}

class _CallStageState extends State<CallStage> {
  /// The person in the large tile of the speaker view: whoever spoke last.
  String? _mainId;

  /// What the user made large: a screen that was enlarged, or a small tile
  /// that was clicked. Null: the stage picks, and everything has its normal
  /// size.
  String? _picked;

  /// The screens of the others (and the doc or map) that were there before,
  /// to see when a new one comes.
  Set<String> _shownBefore = const {};

  /// Runs for a moment after the user changed what is large. The second click
  /// of a double-click lands on whatever moved under the mouse, and must not
  /// change it again.
  Timer? _justPicked;

  @override
  void initState() {
    super.initState();
    _shownBefore = _shownThings();
    _follow();
  }

  @override
  void dispose() {
    _justPicked?.cancel();
    super.dispose();
  }

  Set<String> _shownThings() => {
    for (final s in widget.snapshot.screens)
      if (!s.mine) 'screen/${s.id}',
    if (widget.together != null) 'together',
  };

  @override
  void didUpdateWidget(CallStage old) {
    super.didUpdateWidget(old);
    if (old.speakerView != widget.speakerView || old.backCount != widget.backCount) _picked = null;
    _follow();
  }

  /// Makes [id] large. Null puts everything back to its normal size.
  void _pick(String? id) {
    if (_justPicked?.isActive ?? false) return;
    _justPicked = Timer(kDoubleTapTimeout, () {});
    setState(() => _picked = id);
  }

  void _follow() {
    final now = _shownThings();
    // What the user enlarged is not shown any more: back to normal size.
    final all = {...now, for (final s in widget.snapshot.screens) 'screen/${s.id}'};
    if (_isShown(_picked) && !all.contains(_picked)) _picked = null;
    // A new screen never takes the place of a screen the user enlarged: there
    // it shows up as a small tile. Only a person who was made large gives way.
    if (now.difference(_shownBefore).isNotEmpty && !_isShown(_picked)) _picked = null;
    _shownBefore = now;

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
    // The others' screens first: mine is on my own desk already.
    final screens = [...snap.screens.where((s) => !s.mine), ...snap.screens.where((s) => s.mine)];
    final together = widget.together != null;
    final showing = screens.isNotEmpty || together;
    final alone = others.isEmpty && !showing;

    // A shown screen, a doc or a mind map is used right to its edges. Then my
    // own picture stands in the column with the others, not on top of it.
    final inColumn = showing && others.isNotEmpty && me != null;

    // At most nine tiles. Past that the picture gets too small to be useful.
    final spots = <_Spot>[
      if (together) const _Spot.together(),
      for (final s in screens) _Spot.screen(s),
      if (alone && me != null) _Spot.person(me),
      for (final p in others) _Spot.person(p),
      if (widget.aiTile && !alone) const _Spot.ai(),
    ].take(9).toList();
    if (inColumn) spots.add(_Spot.person(me));

    final picked = spots.any((s) => s.id == _picked) ? _picked : null;
    final speaker = spots.length > 1 && (widget.speakerView || showing || picked != null);
    // Everything that is shown: the doc or mind map, then the screens.
    final things = [
      for (final s in spots)
        if (s.shown) s.id,
    ];
    // Normal size: with two or more shown and none made large, they share the
    // large place. More than fit there stand in the column, to be clicked.
    final sameSize = picked == null && things.length > 1 ? things.take(_mostSameSize).toList() : const <String>[];
    final main = !speaker || sameSize.isNotEmpty
        ? null
        : (picked ?? (showing ? spots.first.id : (_mainId ?? spots.first.id)));
    final large = main == null ? sameSize : [main];
    final shown = speaker
        ? [
            for (final s in spots)
              if (large.contains(s.id)) s,
            ...spots.where((s) => !large.contains(s.id) && s.person?.isMe != true).take(4),
            for (final s in spots)
              if (!large.contains(s.id) && s.person?.isMe == true) s,
          ]
        : spots;
    // Null: no button. False: "Enlarge". True: "Back to normal size".
    bool? enlarged(_Spot s) {
      if (sameSize.contains(s.id)) return false;
      return s.shown && s.id == picked && things.length > 1 ? true : null;
    }

    return LayoutBuilder(
      builder: (context, box) {
        final size = box.biggest;
        final rects = layoutCallTiles(size, [for (final s in shown) s.id], main: main, sameSize: sameSize);
        // My own picture floats left of the column, when there is one.
        final selfRight = speaker && shown.length > large.length ? (size.width - _gap) / 4 + _gap + 12 : 12.0;
        // My own picture gets smaller with the stage. When it would still sit
        // on the face of the tile under it, it shrinks until it is clear of
        // the face at the side or below it, but never under 96 wide.
        var selfWidth = math.min((size.width * .185).clamp(96.0, 156.0), size.height * .42);
        final anchor = Offset(size.width - selfRight - 1, size.height - 13);
        final underId = rects.keys.where((id) => rects[id]!.contains(anchor)).firstOrNull;
        if (underId != null) {
          final under = rects[underId]!;
          final face = _faceSize(under.size, !speaker ? 96 : (large.contains(underId) ? 136 : 80)) / 2;
          final besideFace = under.width / 2 - face - 20;
          final belowFace = (under.height / 2 - face - 20) * 156 / 100;
          selfWidth = math.min(selfWidth, math.max(96.0, math.max(besideFace, belowFace)));
        }
        final selfHeight = selfWidth * 100 / 156;
        final selfRect = Rect.fromLTWH(size.width - selfRight - selfWidth, size.height - 12 - selfHeight, selfWidth, selfHeight);
        final showSelf = me != null && !alone && !inColumn && !(together && others.isEmpty);

        // Still on the face at its smallest size: the faces get smaller.
        double? tightFace;
        if (showSelf && underId != null) {
          final under = rects[underId]!;
          final dx = math.max(0.0, selfRect.left - under.center.dx);
          final dy = math.max(0.0, selfRect.top - under.center.dy);
          final clear = (math.sqrt(dx * dx + dy * dy) - 8) * 2;
          final normal = _faceSize(under.size, !speaker ? 96 : (large.contains(underId) ? 136 : 80));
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
                duration: _glide,
                curve: WMotion.easeOut,
                rect: rects[shown[i].id]!,
                child:
                    _tile(
                          context,
                          shown[i],
                          i,
                          big: !speaker ? null : large.contains(shown[i].id),
                          enlarged: enlarged(shown[i]),
                          alone: alone,
                          labelInset: covered(rects[shown[i].id]!),
                          // In the grid all faces stay the same size.
                          face: !speaker || shown[i].id == underId ? tightFace : null,
                          shortLabel: rects[shown[i].id]!.width - 20 - covered(rects[shown[i].id]!) < 176,
                        ),
              ),
            if (showSelf)
              AnimatedPositioned(
                key: const ValueKey('self'),
                duration: _glide,
                curve: WMotion.easeOut,
                right: selfRight,
                bottom: 12,
                child: SelfView(
                  me: me,
                  video: widget.session.videoFor(me.id),
                  width: selfWidth,
                  height: selfHeight,
                ),
              ),
          ],
        );
      },
    );
  }

  /// A small tile is clicked to make it large; the large one is clicked to
  /// let the stage pick again.
  ///
  /// A shown screen in the large place is not clicked: the clicks may be for
  /// what lies over it. With other things shown next to it ([enlarged] is
  /// not null) it has a button at its top left, and a double-click does the
  /// same: "Enlarge", or "Back to normal size".
  Widget _tile(
    BuildContext context,
    _Spot spot,
    int index, {
    required bool? big,
    required bool? enlarged,
    required bool alone,
    double labelInset = 0,
    double? face,
    bool shortLabel = false,
  }) {
    final resize = enlarged == null ? null : () => _pick(enlarged ? null : spot.id);
    // The doc or mind map has a bar of its own, and shows the button there.
    if (spot.together && big != false) return StageResize(enlarged: enlarged, onTap: resize, child: widget.together!);
    final tile = _drawn(
      context,
      spot,
      index,
      big: big,
      alone: alone,
      labelInset: labelInset,
      face: face,
      shortLabel: shortLabel,
    );
    if (alone || widget.snapshot.participants.length + widget.snapshot.screens.length < 3 && widget.together == null) return tile;
    final over = big != false && spot.screen != null ? widget.overScreen?.call(spot.screen!) : null;
    if (over != null || resize != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          // Under what lies over the screen: a double-click that is meant for the other computer stays there.
          GestureDetector(onDoubleTap: resize, child: tile),
          ?over,
          if (resize != null) Positioned(left: 10, top: 10, child: ResizeButton(enlarged: enlarged!, onTap: resize)),
        ],
      );
    }
    if (big != false && spot.id != _picked && big != null) return tile;
    if (big ?? false) return Pressable(onTap: () => _pick(null), pressScale: 1, radius: 16, label: 'Back to everyone', builder: (context, s) => tile);
    return Pressable(
      onTap: () => _pick(spot.id),
      pressScale: .99,
      radius: 16,
      label: 'Make this large',
      builder: (context, s) => tile,
    );
  }

  Widget _drawn(
    BuildContext context,
    _Spot spot,
    int index, {
    required bool? big,
    required bool alone,
    double labelInset = 0,
    double? face,
    bool shortLabel = false,
  }) {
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
    if (spot.together) return CallTile(name: '', label: 'What you work on together', variant: index, avatarSize: avatar, labelInset: labelInset, screenIcon: true);
    if (spot.screen case final screen?) {
      return CallTile(
        name: screen.ownerName,
        label: screen.label,
        variant: index,
        avatarSize: avatar,
        labelInset: labelInset,
        screenIcon: true,
        // My own screen is not drawn here: it would show this window inside itself.
        video: screen.mine ? null : widget.session.videoOfScreen(screen.id),
        note: screen.mine ? (big == false ? null : 'You are sharing your ${screen.whole ? 'screen' : 'window'}.') : null,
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
      action: alone && widget.onCopyInvite != null ? 'Copy invitation' : null,
      onAction: widget.onCopyInvite,
    );
  }
}

/// Tells what is drawn in the large place whether it can be made large or put
/// back. A doc or a mind map has a bar of its own, and shows the
/// [ResizeButton] there.
class StageResize extends InheritedWidget {
  const StageResize({super.key, required this.enlarged, required this.onTap, required super.child});

  /// False: it has its normal size, next to other shown things. True: it was
  /// made large. Null: it is the only thing shown, so there is no button.
  final bool? enlarged;
  final VoidCallback? onTap;

  static StageResize? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<StageResize>();

  @override
  bool updateShouldNotify(StageResize old) => old.enlarged != enlarged;
}

/// The button that makes a shown thing large, or puts it back to its normal
/// size. It keeps its place and its size: only the sign changes.
///
/// On a picture it is a dark chip with a white sign, so it reads on a white
/// screen and on a black one. In a bar (not [onPicture]) it has the colours
/// of the other buttons there.
class ResizeButton extends StatelessWidget {
  const ResizeButton({super.key, required this.enlarged, required this.onTap, this.onPicture = true});
  final bool enlarged, onPicture;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final label = enlarged ? 'Back to normal size' : 'Enlarge';
    final side = onPicture ? 28.0 : 26.0;
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 600),
      child: Pressable(
        onTap: onTap,
        radius: onPicture ? 8 : 7,
        label: label,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          width: side,
          height: side,
          decoration: BoxDecoration(
            color: onPicture
                ? (s.pressed ? _chipPressed : (s.hovered ? _chipHover : _chipFill))
                : (s.pressed ? t.f4 : (s.hovered ? t.f3 : t.f2)),
            borderRadius: BorderRadius.circular(onPicture ? 8 : 7),
            border: onPicture ? Border.all(color: _rim, width: .5) : null,
          ),
          child: Icon(enlarged ? WIcons.minimize : WIcons.maximize, size: 15, color: onPicture ? Colors.white : t.tx),
        ),
      ),
    );
  }
}

BoxDecoration _ground(List<Color> colors, double radius) => BoxDecoration(
  borderRadius: BorderRadius.circular(radius),
  // 155 degrees in the board's CSS: mostly down, a little to the right.
  gradient: LinearGradient(begin: const Alignment(-.42, -.9), end: const Alignment(.42, .9), colors: colors),
);

/// How large the round face in a tile is. Smaller in small tiles, so it
/// always stays inside, and above the name.
double _faceSize(Size tile, double wanted, {bool withNote = false}) {
  final room = math.min(tile.width, tile.height - (withNote ? 70 : 0));
  final overName = withNote ? wanted : math.max(36.0, tile.height - 80);
  return math.max(28.0, math.min(math.min(wanted, overName), room * .52));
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

  /// A copy button under the note, and what it copies. True when it did.
  final String? action;
  final Future<bool> Function()? onAction;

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
            final size = _faceSize(Size(box.maxWidth, box.maxHeight), avatarSize, withNote: note != null);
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
  const _TileButton({required this.label, this.onTap});
  final String label;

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
                  const Icon(WIcons.copy, size: 14, color: Colors.white),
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
