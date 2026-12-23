import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/motion.dart';
import '../../widgets/surfaces.dart';
import '../contacts/kit.dart' show WMenuItem, showWMenu;
import 'board_controller.dart';
import 'board_layout.dart';
import 'board_link.dart';
import 'board_look.dart';
import 'board_models.dart';
import 'board_paint.dart';
import 'board_state.dart';
import 'board_tools.dart';

/// A mind map board: an endless ground with topics, notes, shapes, arrows
/// and pen lines. Fills the space it gets.
///
/// With a [link] (a call), drags, typing and pointers of the others show at
/// once. Without it the board works the same, and shows finished changes.
class BoardView extends ConsumerStatefulWidget {
  const BoardView({super.key, required this.boardId, this.link, this.autofocus = false});
  final String boardId;
  final BoardLink? link;

  /// Take the keys right away. Leave it off next to something people type in.
  final bool autofocus;

  @override
  ConsumerState<BoardView> createState() => BoardViewState();
}

enum _Drag { none, press, pan, marquee, move, resize, shape, arrow, arrowEnd, pen }

class BoardViewState extends ConsumerState<BoardView> with TickerProviderStateMixin {
  final _camera = ValueNotifier(const BoardCamera(Offset.zero, 1));
  final _focus = FocusNode(debugLabel: 'mind map');
  final _canvasKey = GlobalKey();
  late final AnimationController _fly = AnimationController(vsync: this, duration: const Duration(milliseconds: 280))..addListener(_flying);
  late final AnimationController _glide = AnimationController(vsync: this, duration: const Duration(milliseconds: 260))..addListener(() => setState(() {}));

  BoardController? _board;
  BoardMeasure? _measure;
  BoardCamera _flyFrom = const BoardCamera(Offset.zero, 1), _flyTo = const BoardCamera(Offset.zero, 1);
  Size _size = Size.zero;
  bool _placed = false;

  /// Where things were when the last change came, to glide from there.
  Map<String, Rect> _from = const {};
  BoardScene? _scene;

  BoardTool _tool = BoardTool.select;
  final _toolColor = <BoardTool, int>{};

  _Drag _drag = _Drag.none;
  int? _pointer;
  Offset _down = Offset.zero, _last = Offset.zero;
  String? _downOn, _target, _arrowFrom;
  int _grip = 0;
  bool _wasPicked = false, _space = false;
  Rect? _marquee, _resizeFrom;
  Set<String> _marqueeFrom = const {};
  ArrowCurve? _newArrow;
  final _pen = <Offset>[];

  /// The id of a shape or pen line while it is being drawn.
  String _newId = '';
  Offset _lastDownAt = Offset.zero;

  BoardController get board => _board!;
  BoardCamera get camera => _camera.value;
  BoardTool get tool => _tool;
  static final _mac = Platform.isMacOS;

  @visibleForTesting
  static bool get usesCommand => _mac;
  static final _command = _mac ? '⌘' : 'Ctrl+';

  // ---------------------------------------------------------------- setup

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final style = DefaultTextStyle.of(context).style;
    if (_measure == null || _measure!.base.fontFamily != style.fontFamily) {
      _measure = BoardMeasure(TextStyle(fontFamily: style.fontFamily, fontFamilyFallback: style.fontFamilyFallback));
      if (_board != null) _open();
    }
    if (_board == null) _open();
  }

  void _open() {
    _board?.removeListener(_onBoard);
    _board?.dispose();
    _scene = null;
    _from = const {};
    _placed = false;
    _drag = _Drag.none;
    _board = BoardController(
      store: ref.read(boardStoreProvider),
      boardId: widget.boardId,
      sizeOf: _measure!.sizeOf,
      now: ref.read(clockProvider),
      link: widget.link,
    )..addListener(_onBoard);
  }

  @override
  void didUpdateWidget(BoardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.boardId != widget.boardId) {
      _open();
    } else if (oldWidget.link != widget.link) {
      board.link = widget.link;
    }
  }

  @override
  void dispose() {
    _fly.dispose();
    _glide.dispose();
    _board?.removeListener(_onBoard);
    _board?.dispose();
    _camera.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onBoard() {
    if (!mounted) return;
    final scene = board.scene;
    if (!identical(scene, _scene)) {
      final still = _scene == null || _drag != _Drag.none || MediaQuery.disableAnimationsOf(context);
      final now = _frame?.rects ?? const <String, Rect>{};
      _scene = scene;
      _from = still ? const {} : now;
      final moves = !still && scene.rects.entries.any((e) => _from[e.key] != null && _from[e.key] != e.value);
      if (moves) {
        _glide.forward(from: 0);
      } else {
        _from = const {};
      }
    }
    setState(() {});
  }

  /// Everything where it is this moment.
  BoardFrame? get _frame {
    final s = _scene;
    if (s == null) return null;
    if (_from.isEmpty || !_glide.isAnimating) return BoardFrame(s, s.rects);
    final t = WMotion.easeOut.transform(_glide.value);
    return BoardFrame(s, {
      for (final e in s.rects.entries) e.key: _from[e.key] == null || e.key == board.editing ? e.value : Rect.lerp(_from[e.key], e.value, t)!,
    });
  }

  // ---------------------------------------------------------------- looking around

  void _flying() {
    final t = WMotion.easeOut.transform(_fly.value);
    _camera.value = BoardCamera(Offset.lerp(_flyFrom.pan, _flyTo.pan, t)!, lerpDouble(_flyFrom.zoom, _flyTo.zoom, t)!);
  }

  void _look(BoardCamera to, {bool fly = true}) {
    if (!fly || MediaQuery.disableAnimationsOf(context)) {
      _fly.stop();
      _camera.value = to;
      return;
    }
    _flyFrom = camera;
    _flyTo = to;
    _fly.forward(from: 0);
  }

  void _resized(Size size) {
    if (size == _size) return;
    // The middle stays in the middle when a panel opens beside the board.
    if (_placed && _size != Size.zero) {
      final by = Offset(size.width - _size.width, size.height - _size.height) / 2;
      _fly.stop();
      _camera.value = camera.moved(by);
    }
    _size = size;
  }

  void showAll({bool fly = true}) {
    final all = board.scene.bounds();
    _look(all == null ? BoardCamera(_size.center(Offset.zero), 1) : BoardCamera.fit(all, _size), fly: fly);
  }

  void zoomBy(double by) => _look(camera.zoomed(by, _size.center(Offset.zero)));
  void _zoomReset() => _look(camera.zoomed(1 / camera.zoom, _size.center(Offset.zero)));

  Rect get _clear => Rect.fromLTRB(24, 24, math.max(60, _size.width - 24), math.max(60, _size.height - 84));

  /// Moves the view just enough to see [id].
  void _reveal(String? id) {
    final r = board.scene.rects[id];
    if (r == null) return;
    final to = _fly.isAnimating ? _flyTo : camera;
    final s = to.rectToScreen(r).inflate(12), room = _clear;
    double by(double from, double till, double least, double most) => from < least ? least - from : (till > most ? math.max(most - till, least - from) : 0);
    final move = Offset(by(s.left, s.right, room.left, room.right), by(s.top, s.bottom, room.top, room.bottom));
    if (move != Offset.zero) _look(to.moved(move));
  }

  // ---------------------------------------------------------------- pointer

  bool get _shift => HardwareKeyboard.instance.isShiftPressed;
  bool get _cmd => _mac ? HardwareKeyboard.instance.isMetaPressed : HardwareKeyboard.instance.isControlPressed;

  Offset _at(Offset screen) => camera.toBoard(screen);

  List<Offset> get _grips {
    final i = board.onlyPicked;
    if (i == null || board.editing != null || _drag == _Drag.move || _tool != BoardTool.select) return const [];
    if (i.type == BoardItemType.arrow) {
      final c = board.scene.arrows[i.id]!;
      return [c.a, c.b];
    }
    if (i.type == BoardItemType.topic) return const [];
    final r = board.scene.rects[i.id]!;
    if (i.type == BoardItemType.text) return [r.centerRight];
    return [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];
  }

  TopicPlace? _bubbleAt(Offset screen) {
    for (final t in board.scene.topics.values) {
      if (!t.shown || t.children.isEmpty || !_bubbleShown(t)) continue;
      if ((camera.toScreen(FoldBubble.spot(t, t.rect)) - screen).distance <= math.max(9, 11 * camera.zoom)) return t;
    }
    return null;
  }

  bool _bubbleShown(TopicPlace t) {
    if (t.folded) return true;
    if (_drag != _Drag.none || board.editing == t.id) return false;
    return (board.picked.length == 1 && board.picked.contains(t.id)) || _hoverOn == t.id;
  }

  String? _hoverOn;

  void _hovered(PointerHoverEvent e) {
    board.pointAt(_at(e.localPosition));
    // The bubble hangs outside the topic: the way to it counts as the topic.
    final over = board.scene.hit(_at(e.localPosition), reach: 6 / camera.zoom)?.id ?? _bubbleAt(e.localPosition)?.id;
    if (over != _hoverOn) setState(() => _hoverOn = over);
  }

  void _pointerDown(PointerDownEvent e) {
    if (_pointer != null) return;
    _pointer = e.pointer;
    _fly.stop();
    if (board.editing != null) board.endEdit();
    _focus.requestFocus();
    _down = _last = e.localPosition;
    final p = _at(e.localPosition);
    final hit = board.scene.hit(p, reach: 7 / camera.zoom);
    _downOn = hit?.id;
    if (e.buttons & kSecondaryButton != 0) {
      if (hit != null && !board.picked.contains(hit.id)) board.pick([hit.id]);
      if (hit == null) board.pick(const []);
      return;
    }
    if (e.buttons & kMiddleMouseButton != 0 || _space) {
      setState(() => _drag = _Drag.pan);
      return;
    }
    final again = e.timeStamp - _downStamp < const Duration(milliseconds: 420) && (e.localPosition - _lastDownAt).distance < 6;
    _downStamp = again ? Duration.zero : e.timeStamp;
    _lastDownAt = e.localPosition;
    _newId = 'new-${math.Random().nextInt(1 << 32)}';

    switch (_tool) {
      case BoardTool.select:
        final bubble = _bubbleAt(e.localPosition);
        if (bubble != null) {
          _downOn = null;
          _pointer = null;
          board.fold(bubble.id);
          return;
        }
        final grips = _grips;
        final g = grips.indexWhere((g) => (camera.toScreen(g) - e.localPosition).distance <= 11);
        if (g >= 0) {
          _grip = g;
          final i = board.onlyPicked!;
          _resizeFrom = board.scene.rects[i.id];
          setState(() => _drag = i.type == BoardItemType.arrow ? _Drag.arrowEnd : _Drag.resize);
          return;
        }
        if (again) {
          _pointer = null;
          if (hit == null) {
            _made(board.addTopic(p));
          } else if (hit.hasText) {
            board.startEdit(hit.id);
          }
          return;
        }
        _wasPicked = hit != null && board.picked.contains(hit.id);
        if (hit != null) {
          if (_shift) {
            board.pick(_wasPicked ? board.picked.difference({hit.id}) : {...board.picked, hit.id});
          } else if (!_wasPicked) {
            board.pick([hit.id]);
          }
        }
        setState(() => _drag = _Drag.press);
      case BoardTool.topic || BoardTool.note || BoardTool.text:
        setState(() => _drag = _Drag.press);
      case BoardTool.box || BoardTool.ellipse:
        setState(() => _drag = _Drag.shape);
      case BoardTool.arrow:
        _arrowFrom = hit?.type == BoardItemType.arrow ? null : hit?.id;
        setState(() => _drag = _Drag.arrow);
      case BoardTool.pen:
        _pen
          ..clear()
          ..add(p);
        setState(() => _drag = _Drag.pen);
        _drawPen();
    }
  }

  Duration _downStamp = Duration.zero;

  Map<String, dynamic> _penFields() => {'type': 'pen', 'z': 1e5, ...penData(_pen), 'color': _colorFor(BoardTool.pen)};
  void _drawPen() => board.draft({_newId: _penFields()});

  int _colorFor(BoardTool tool) => _toolColor[tool] ?? board.lastColor[tool.makes] ?? BoardColor.blue;

  void _pointerMove(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    final at = e.localPosition, p = _at(at), from = _at(_down);
    if (_drag == _Drag.press) {
      if ((at - _down).distance < 4) return;
      if (_tool != BoardTool.select) return;
      if (_downOn != null && board.picked.contains(_downOn)) {
        _drag = _Drag.move;
      } else if (_shift) {
        _drag = _Drag.marquee;
        _marqueeFrom = board.picked;
      } else {
        _drag = _Drag.pan;
      }
    }
    switch (_drag) {
      case _Drag.pan:
        _camera.value = camera.moved(at - _last);
        setState(() {});
      case _Drag.marquee:
        setState(() => _marquee = Rect.fromPoints(from, p));
        board.pick({..._marqueeFrom, ...board.scene.inside(_marquee!)});
      case _Drag.move:
        board.draft(board.moved(board.picked, p - from));
        final only = board.onlyPicked;
        final t = only == null ? null : board.scene.topics[only.id];
        _target = t?.parent == null ? null : board.scene.dropFor(t!.id, t.rect)?.parent;
      case _Drag.resize:
        _resize(p);
      case _Drag.shape:
        if ((at - _down).distance < 4) break;
        final r = _shapeRect(from, p);
        board.draft({_newId: {'type': _tool.name, 'x': r.left, 'y': r.top, 'w': r.width, 'h': r.height, 'color': _colorFor(_tool)}});
      case _Drag.arrow:
        final on = _landOn(p, not: _arrowFrom);
        setState(() {
          _target = on;
          _newArrow = ArrowCurve.between(from: board.scene.rects[_arrowFrom], start: from, to: board.scene.rects[on], end: p);
        });
      case _Drag.arrowEnd:
        final i = board.onlyPicked!;
        _target = _landOn(p, not: _grip == 0 ? i.to : i.from);
        board.draft({i.id: _grip == 0 ? {'from': _target, 'x1': p.dx, 'y1': p.dy} : {'to': _target, 'x2': p.dx, 'y2': p.dy}});
      case _Drag.pen:
        if ((p - _pen.last).distance * camera.zoom < 1.2) break;
        _pen.add(p);
        _drawPen();
      case _Drag.none || _Drag.press:
    }
    _last = at;
    board.pointAt(p);
  }

  /// The thing an arrow would land on at [p].
  String? _landOn(Offset p, {String? not}) {
    final scene = board.scene;
    for (final i in scene.order.reversed) {
      if (i.id == not || !i.hasText) continue;
      if (scene.rects[i.id]!.inflate(8 / camera.zoom).contains(p)) return i.id;
    }
    return null;
  }

  /// With Shift held a box is square and a circle is round.
  Rect _shapeRect(Offset a, Offset b) {
    if (!_shift) return Rect.fromPoints(a, b);
    final d = b - a, s = math.max(d.dx.abs(), d.dy.abs());
    return Rect.fromPoints(a, a + Offset(d.dx < 0 ? -s : s, d.dy < 0 ? -s : s));
  }

  void _resize(Offset p) {
    final i = board.onlyPicked, was = _resizeFrom;
    if (i == null || was == null) return;
    if (i.type == BoardItemType.text) {
      board.draft({i.id: {'w': math.max(40.0, p.dx - was.left)}});
      return;
    }
    const least = 24.0;
    final fixed = [was.bottomRight, was.bottomLeft, was.topLeft, was.topRight][_grip];
    final left = _grip == 0 || _grip == 3, top = _grip < 2;
    var w = math.max(least, left ? fixed.dx - p.dx : p.dx - fixed.dx), h = math.max(least, top ? fixed.dy - p.dy : p.dy - fixed.dy);
    if ((_shift || i.type == BoardItemType.pen) && was.width > 0 && was.height > 0) {
      final by = math.max(w / was.width, h / was.height);
      w = was.width * by;
      h = was.height * by;
    }
    final r = Rect.fromLTWH(left ? fixed.dx - w : fixed.dx, top ? fixed.dy - h : fixed.dy, w, h);
    double tenth(double v) => (v * 10).roundToDouble() / 10;
    board.draft({i.id: {'x': tenth(r.left), 'y': tenth(r.top), 'w': tenth(r.width), 'h': tenth(r.height)}});
  }

  void _pointerUp(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    final p = _at(e.localPosition), from = _at(_down), drag = _drag;
    if (drag == _Drag.none) {
      // Only the right button gets here.
      unawaited(_menu(e.position, p));
      return;
    }
    final target = _target;
    _drag = _Drag.none;
    _target = null;
    _newArrow = null;
    _marquee = null;
    switch (drag) {
      case _Drag.press:
        switch (_tool) {
          case BoardTool.topic:
            _made(board.addTopic(p));
          case BoardTool.note:
            const s = BoardMeasure.noteSize;
            _made(board.add(BoardItemType.note, {'text': '', 'x': p.dx - s.width / 2, 'y': p.dy - s.height / 2, 'w': s.width, 'h': s.height, 'color': _colorFor(BoardTool.note)}, edit: true));
          case BoardTool.text:
            _made(board.add(BoardItemType.text, {'text': '', 'x': p.dx - 4, 'y': p.dy - 13, 'color': ?_toolColor[BoardTool.text]}, edit: true));
          default:
            if (_downOn == null && !_shift) board.pick(const []);
            if (_wasPicked && !_shift) board.pick([_downOn!]);
        }
      case _Drag.move:
        board.finishMove(board.picked, p - from);
      case _Drag.resize || _Drag.arrowEnd:
        final i = board.onlyPicked;
        if (i != null && (p - from).distance > .5) {
          final keep = drag == _Drag.arrowEnd
              ? (_grip == 0 ? {'from': target, 'x1': p.dx, 'y1': p.dy} : {'to': target, 'x2': p.dx, 'y2': p.dy})
              : {for (final k in i.type == BoardItemType.text ? const ['w'] : const ['x', 'y', 'w', 'h']) k: i.data[k]};
          board.patch(i.id, keep);
        } else {
          board.dropDraft();
        }
      case _Drag.shape:
        const s = BoardMeasure.shapeSize;
        final small = (e.localPosition - _down).distance < 8;
        final r = small ? Rect.fromCenter(center: p, width: _tool == BoardTool.box ? s.width : 130, height: _tool == BoardTool.box ? s.height : 130) : _shapeRect(from, p);
        _made(board.add(_tool.makes!, {'text': '', 'x': r.left, 'y': r.top, 'w': math.max(24, r.width), 'h': math.max(24, r.height), 'color': _colorFor(_tool)}));
      case _Drag.arrow:
        if ((e.localPosition - _down).distance > 10) {
          _made(board.add(BoardItemType.arrow, {'from': ?_arrowFrom, 'to': ?target, 'x1': from.dx, 'y1': from.dy, 'x2': p.dx, 'y2': p.dy, 'color': _colorFor(BoardTool.arrow)}));
        }
      case _Drag.pen:
        final fields = _penFields()..remove('z');
        board.add(BoardItemType.pen, fields);
        board.pick(const []);
      case _Drag.pan || _Drag.marquee || _Drag.none:
    }
    setState(() {});
  }

  /// After making something the pointer tool is back.
  void _made(String id) {
    setState(() => _tool = BoardTool.select);
    _reveal(id);
  }

  void _pointerCancel(PointerCancelEvent e) {
    if (e.pointer != _pointer) return;
    _stopDrag();
  }

  void _stopDrag() {
    _pointer = null;
    setState(() {
      _drag = _Drag.none;
      _target = null;
      _newArrow = null;
      _marquee = null;
    });
    board.dropDraft();
  }

  void _signal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(e, (_) {
        _fly.stop();
        if (_cmd || HardwareKeyboard.instance.isControlPressed) {
          _camera.value = camera.zoomed(math.exp(-e.scrollDelta.dy / 260), e.localPosition);
        } else {
          final d = _shift && e.scrollDelta.dx == 0 ? Offset(e.scrollDelta.dy, 0) : e.scrollDelta;
          _camera.value = camera.moved(-d);
        }
      });
    } else if (e is PointerScaleEvent) {
      _camera.value = camera.zoomed(e.scale, e.localPosition);
    }
  }

  double _padScale = 1;

  /// Two fingers on a trackpad: move, or pinch to zoom.
  void _padMove(PointerPanZoomUpdateEvent e) {
    var next = camera;
    if (_cmd) {
      next = next.zoomed(math.exp(e.localPanDelta.dy / 200), e.localPosition);
    } else {
      next = next.moved(e.localPanDelta);
    }
    if (e.scale != _padScale) {
      next = next.zoomed(e.scale / _padScale, e.localPosition);
      _padScale = e.scale;
    }
    _camera.value = next;
  }

  // ---------------------------------------------------------------- keys

  void setTool(BoardTool tool) {
    board.endEdit();
    if (tool != BoardTool.select) board.pick(const []);
    setState(() => _tool = tool);
    _focus.requestFocus();
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.space && (_space || board.picked.isEmpty)) {
      final down = e is! KeyUpEvent;
      if (down != _space) setState(() => _space = down);
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent || board.editing != null) return KeyEventResult.ignored;
    if (_cmd) return _commandKey(key) ? KeyEventResult.handled : KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed) return KeyEventResult.ignored;

    final only = board.onlyPicked, topic = only == null ? null : board.scene.topics[only.id];
    if (key == LogicalKeyboardKey.escape) {
      if (_drag != _Drag.none) {
        _stopDrag();
      } else if (_tool != BoardTool.select) {
        setState(() => _tool = BoardTool.select);
      } else if (board.picked.isNotEmpty) {
        board.pick(const []);
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) {
      if (board.picked.isEmpty) return KeyEventResult.ignored;
      board.deletePicked();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      if (topic == null) return KeyEventResult.ignored;
      _reveal(board.addChild(topic.id));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      if (topic != null) {
        _reveal(board.addSibling(topic.id));
      } else if (only != null && only.hasText) {
        board.startEdit(only.id);
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f2 && only != null) {
      board.startEdit(only.id);
      return KeyEventResult.handled;
    }
    final way = switch (key) {
      LogicalKeyboardKey.arrowLeft => const Offset(-1, 0),
      LogicalKeyboardKey.arrowRight => const Offset(1, 0),
      LogicalKeyboardKey.arrowUp => const Offset(0, -1),
      LogicalKeyboardKey.arrowDown => const Offset(0, 1),
      _ => null,
    };
    if (way != null) {
      if (topic != null) {
        final next = board.scene.next(topic.id, dx: way.dx.toInt(), dy: way.dy.toInt());
        if (next != null) {
          board.pick([next]);
          _reveal(next);
        }
      } else if (board.picked.isNotEmpty) {
        board.nudge(way * (_shift ? 10 : 1));
      } else {
        _look(camera.moved(way * -80));
      }
      return KeyEventResult.handled;
    }
    if (_shift && e.physicalKey == PhysicalKeyboardKey.digit1) {
      showAll();
      return KeyEventResult.handled;
    }
    final ch = e.character;
    if (ch == null || ch.isEmpty || ch.codeUnitAt(0) < 32 || HardwareKeyboard.instance.isAltPressed && ch.trim().isEmpty) return KeyEventResult.ignored;
    if (only != null && only.hasText) {
      if (e is KeyRepeatEvent || ch == ' ') return KeyEventResult.handled;
      board.startEdit(only.id, text: ch);
      return KeyEventResult.handled;
    }
    for (final b in BoardTool.values) {
      if (ch.toUpperCase() == b.letter) {
        setTool(b);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  bool _commandKey(LogicalKeyboardKey key) {
    switch (key) {
      case LogicalKeyboardKey.keyZ:
        _shift ? board.redo() : board.undo();
      case LogicalKeyboardKey.keyY when !_mac:
        board.redo();
      case LogicalKeyboardKey.keyA:
        board.pickAll();
      case LogicalKeyboardKey.keyC:
        _copy();
      case LogicalKeyboardKey.keyX:
        _copy();
        board.deletePicked();
      case LogicalKeyboardKey.keyV:
        unawaited(_paste());
      case LogicalKeyboardKey.keyD:
        board.duplicate();
      case LogicalKeyboardKey.slash:
        if (board.onlyPicked case final i?) board.fold(i.id);
      case LogicalKeyboardKey.equal || LogicalKeyboardKey.add || LogicalKeyboardKey.numpadAdd:
        zoomBy(1.25);
      case LogicalKeyboardKey.minus || LogicalKeyboardKey.numpadSubtract:
        zoomBy(1 / 1.25);
      case LogicalKeyboardKey.digit0 || LogicalKeyboardKey.numpad0:
        _zoomReset();
      default:
        return false;
    }
    return true;
  }

  void _copy() {
    if (board.picked.isEmpty) return;
    unawaited(Clipboard.setData(ClipboardData(text: board.copy())));
  }

  /// Pastes things copied from a board, or words copied anywhere: under the
  /// picked topic as branches, or as a text.
  Future<void> _paste({Offset? at}) async {
    String? text;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } on Object {
      text = null;
    }
    if (!mounted) return;
    final middle = _at(_size.center(Offset.zero));
    if (board.canPaste && (text == null || text.isEmpty || text == BoardController.copiedText)) {
      final there = board.pasteBounds;
      final seen = there != null && camera.rectToBoard(Offset.zero & _size).overlaps(there);
      board.paste(at: at ?? (seen || (board.onlyPicked != null && board.scene.topics.containsKey(board.onlyPicked!.id)) ? null : middle));
      return;
    }
    if (text == null || text.trim().isEmpty) return;
    final only = board.onlyPicked;
    if (at == null && only != null && only.type == BoardItemType.topic) {
      board.addLines(only.id, text);
      return;
    }
    final words = text.trim(), p = at ?? middle;
    board.add(BoardItemType.text, {'text': words.length > maxBoardText ? words.substring(0, maxBoardText) : words, 'x': p.dx, 'y': p.dy, if (words.length > 60) 'w': 360});
  }

  Future<void> _menu(Offset global, Offset p) async {
    final only = board.onlyPicked, topic = only == null ? null : board.scene.topics[only.id];
    final any = board.picked.isNotEmpty;
    await showWMenu(
      context,
      anchor: global & Size.zero,
      width: 210,
      items: any
          ? [
              if (topic != null) WMenuItem(label: 'New branch', icon: WIcons.mindMap, onTap: () => _reveal(board.addChild(topic.id))),
              if (only != null && only.hasText) WMenuItem(label: 'Edit text', icon: WIcons.pencil, onTap: () => board.startEdit(only.id)),
              if (topic != null && topic.children.isNotEmpty) WMenuItem(label: topic.item.folded ? 'Show branches' : 'Hide branches', icon: WIcons.rows, onTap: () => board.fold(topic.id)),
              if (only == null || only.hasText) const WMenuItem.divider(),
              WMenuItem(label: 'Copy', icon: WIcons.copy, onTap: _copy),
              WMenuItem(label: 'Duplicate', icon: WIcons.layers, onTap: board.duplicate),
              const WMenuItem.divider(),
              WMenuItem(label: 'Delete', icon: WIcons.trash, danger: true, onTap: board.deletePicked),
            ]
          : [
              WMenuItem(label: 'New topic here', icon: WIcons.mindMap, onTap: () => _made(board.addTopic(p))),
              WMenuItem(
                label: 'New note here',
                icon: WIcons.stickyNote,
                onTap: () => _made(board.add(BoardItemType.note, {'text': '', 'x': p.dx, 'y': p.dy, 'w': BoardMeasure.noteSize.width, 'h': BoardMeasure.noteSize.height, 'color': _colorFor(BoardTool.note)}, edit: true)),
              ),
              WMenuItem(label: 'Paste here', icon: WIcons.copy, onTap: () => unawaited(_paste(at: p))),
              const WMenuItem.divider(),
              WMenuItem(label: 'Pick everything', icon: WIcons.cursor, onTap: board.pickAll),
              WMenuItem(label: 'Show everything', icon: WIcons.fitScreen, onTap: showAll),
            ],
    );
  }

  // ---------------------------------------------------------------- build

  MouseCursor get _mouse {
    if (_drag == _Drag.pan) return SystemMouseCursors.grabbing;
    if (_space) return SystemMouseCursors.grab;
    return switch (_tool) {
      BoardTool.select => SystemMouseCursors.basic,
      BoardTool.text => SystemMouseCursors.text,
      _ => SystemMouseCursors.precise,
    };
  }

  @override
  Widget build(BuildContext context) {
    // A new account or team has another store: open the board from there.
    ref.listen(boardStoreProvider, (_, _) => setState(_open));
    final t = context.wt, look = BoardLook(t);
    return ClipRect(
      child: LayoutBuilder(
        builder: (context, box) {
          _resized(box.biggest);
          if (!_placed && board.ready && !_size.isEmpty) {
            _placed = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) showAll(fly: false);
            });
          }
          _scene ??= board.scene;
          final frame = _frame!;
          final empty = board.ready && frame.scene.items.isEmpty && _tool == BoardTool.select;
          final wide = _size.width >= BoardToolbar.width + 2 * (BoardZoomBar.width + 28);
          final hintRoom = _size.width >= BoardToolbar.width + 2 * 270;
          return Stack(
            children: [
              Positioned.fill(
                child: Focus(
                  focusNode: _focus,
                  autofocus: widget.autofocus,
                  onKeyEvent: _key,
                  child: MouseRegion(
                    cursor: _mouse,
                    onExit: (_) => board.pointAt(null),
                    child: Listener(
                      key: _canvasKey,
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: _pointerDown,
                      onPointerMove: _pointerMove,
                      onPointerUp: _pointerUp,
                      onPointerCancel: _pointerCancel,
                      onPointerHover: _hovered,
                      onPointerSignal: _signal,
                      onPointerPanZoomStart: (_) {
                        _fly.stop();
                        _padScale = 1;
                      },
                      onPointerPanZoomUpdate: _padMove,
                      child: Semantics(
                        label: 'Mind map',
                        container: true,
                        child: Stack(
                          children: [
                            Positioned.fill(child: ColoredBox(color: look.ground)),
                            Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: GridPainter(_camera, look)))),
                            Positioned.fill(child: _things(frame, look)),
                            Positioned.fill(
                              child: CustomPaint(
                                painter: MarkPainter(
                                  frame: frame,
                                  camera: _camera,
                                  look: look,
                                  picked: board.picked,
                                  others: [
                                    for (final p in board.peers)
                                      for (final id in p.picked) (id, avatarColorFor(p.from)),
                                  ],
                                  grips: _drag == _Drag.none || _drag == _Drag.arrowEnd || _drag == _Drag.resize ? _grips : const [],
                                  marquee: _marquee,
                                  target: _target,
                                  newArrow: _newArrow,
                                  repaint: Listenable.merge([_camera, board.peersMoved]),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (board.editing != null && frame.rects[board.editing] != null) _editor(frame, look),
              Positioned.fill(child: IgnorePointer(child: _people())),
              if (empty) _start(t),
              if (board.picked.isNotEmpty && board.editing == null && _drag == _Drag.none && _tool == BoardTool.select) _pickedBar(frame, look),
              _bottom(wide, look),
              Positioned(
                right: 14,
                top: wide ? null : 12,
                bottom: wide ? 14 : null,
                child: ValueListenableBuilder(
                  valueListenable: _camera,
                  builder: (context, c, _) => BoardZoomBar(zoom: c.zoom, onZoom: zoomBy, onReset: _zoomReset, onFit: showAll, command: _command),
                ),
              ),
              if (hintRoom)
                Positioned(
                  left: 18,
                  bottom: 24,
                  width: 230,
                  child: IgnorePointer(child: Text(_hint(frame.scene), style: t.caption)),
                ),
              if (board.unsaved)
                Positioned(
                  left: 12,
                  top: 12,
                  child: BoardPanel(
                    radius: 10,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(WIcons.triangleAlert, size: 14, color: t.warn),
                        const SizedBox(width: 7),
                        Text('Not saved yet. Trying again…', style: t.label),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  String _hint(BoardScene scene) {
    if (_tool != BoardTool.select) return _tool.how;
    if (board.editing != null) return scene.topics.containsKey(board.editing) ? 'Enter when done. Tab adds a branch.' : 'Escape when done.';
    final only = board.onlyPicked;
    if (only?.type == BoardItemType.topic) return 'Tab adds a branch, Enter one more beside it. Arrow keys move.';
    return board.picked.isEmpty ? _tool.how : '';
  }

  final _drawn = <String, (Object, Widget)>{};

  /// Everything on the board, drawn at board size and then moved and zoomed
  /// as one picture, so looking around is smooth.
  Widget _things(BoardFrame frame, BoardLook look) {
    final scene = frame.scene;
    Widget thing(BoardItem i) {
      final topic = scene.topics[i.id], depth = topic?.depth ?? 0;
      final color = topic?.color ?? i.color, writing = board.editing == i.id;
      final size = frame.rects[i.id]!.size;
      final key = (i.type, i.text, depth, color, writing, look.t.dark, look.t.accent, size);
      final had = _drawn[i.id];
      final Widget child;
      if (had != null && had.$1 == key) {
        child = had.$2;
      } else {
        child = _Appear(
          // Things that were there from the start do not pop in.
          still: !_placed || i.id.startsWith('new-'),
          child: BoardThing(item: i, depth: depth, color: color, look: look, measure: _measure!, writing: writing),
        );
        _drawn[i.id] = (key, child);
      }
      return Positioned.fromRect(key: ValueKey(i.id), rect: frame.rects[i.id]!, child: child);
    }

    if (_drawn.length > scene.items.length * 2 + 50) _drawn.removeWhere((id, _) => !scene.items.containsKey(id));
    final shapes = <Widget>[], others = <Widget>[], bubbles = <Widget>[];
    for (final i in scene.order) {
      if (!i.hasText) continue;
      (i.isShape ? shapes : others).add(thing(i));
    }
    for (final t in scene.topics.values) {
      if (!t.shown || t.children.isEmpty || !_bubbleShown(t)) continue;
      final at = FoldBubble.spot(t, frame.rects[t.id]!);
      bubbles.add(
        Positioned(
          key: ValueKey('fold ${t.id}'),
          left: at.dx - FoldBubble.size / 2,
          top: at.dy - FoldBubble.size / 2,
          child: FoldBubble(count: t.below.length, folded: t.folded, color: look.solid(t.color)),
        ),
      );
    }
    return ValueListenableBuilder(
      valueListenable: _camera,
      builder: (context, c, child) => Transform(
        transform: Matrix4.identity()
          ..translateByDouble(c.pan.dx, c.pan.dy, 0, 1)
          ..scaleByDouble(c.zoom, c.zoom, 1, 1),
        child: child,
      ),
      child: RepaintBoundary(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            ...shapes,
            Positioned.fill(child: CustomPaint(painter: BranchPainter(frame, look))),
            ...others,
            Positioned.fill(child: CustomPaint(painter: LinePainter(frame, look))),
            ...bubbles,
          ],
        ),
      ),
    );
  }

  Widget _editor(BoardFrame frame, BoardLook look) {
    final id = board.editing!, item = frame.scene.items[id]!, depth = frame.scene.topics[id]?.depth ?? 0;
    final rect = frame.rects[id]!;
    return ValueListenableBuilder(
      valueListenable: _camera,
      builder: (context, c, child) {
        final at = c.toScreen(rect.topLeft);
        return Positioned(
          left: at.dx,
          top: at.dy,
          width: rect.width,
          height: rect.height,
          child: Transform.scale(scale: c.zoom, alignment: Alignment.topLeft, child: child),
        );
      },
      child: _Writer(
        key: ValueKey('write $id'),
        item: item,
        depth: depth,
        look: look,
        measure: _measure!,
        onChanged: board.editText,
        onLeave: () {
          if (mounted && board.editing == id) board.endEdit();
        },
        onDone: ({bool branch = false}) {
          final topic = item.type == BoardItemType.topic;
          board.endEdit();
          _focus.requestFocus();
          if (branch && topic) _reveal(board.addChild(id));
        },
      ),
    );
  }

  /// The others' pointers.
  Widget _people() => ListenableBuilder(
    listenable: Listenable.merge([_camera, board.peersMoved]),
    builder: (context, _) => Stack(
      children: [
        for (final p in board.peers)
          if (p.cursor != null)
            AnimatedPositioned(
              key: ValueKey(p.from),
              duration: Duration(milliseconds: _fly.isAnimating || _drag == _Drag.pan ? 0 : 90),
              left: camera.toScreen(p.cursor!).dx,
              top: camera.toScreen(p.cursor!).dy,
              child: PeerCursor(name: p.editing == null ? p.firstName : '${p.firstName} is writing', color: avatarColorFor(p.from)),
            ),
      ],
    ),
  );

  Widget _start(WrenTokens t) => Positioned.fill(
    bottom: 70,
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const GlyphTile(icon: WIcons.mindMap, size: 44),
            const SizedBox(height: 14),
            Text('An empty board', style: t.title),
            const SizedBox(height: 4),
            Text('Start with one topic, or pick a note, a shape or the pen below.', textAlign: TextAlign.center, style: t.body.copyWith(color: t.t2)),
            const SizedBox(height: 16),
            WButton(label: 'Add a topic', icon: WIcons.mindMap, primary: true, height: 30, onTap: () => _made(board.addTopic(_at(_size.center(Offset.zero))))),
          ],
        ),
      ),
    ),
  );

  Widget _pickedBar(BoardFrame frame, BoardLook look) => Positioned.fill(
    child: ValueListenableBuilder(
      valueListenable: _camera,
      builder: (context, c, child) {
        final r = board.scene.bounds(board.picked);
        if (r == null) return const SizedBox.shrink();
        final s = c.rectToScreen(r);
        // Nothing of it is on screen: the bar would point at nothing.
        if (!s.overlaps(Offset.zero & _size)) return const SizedBox.shrink();
        final near = [
          for (final i in board.scene.order)
            if (i.hasText && !board.picked.contains(i.id)) c.rectToScreen(board.scene.rects[i.id]!),
        ];
        return CustomSingleChildLayout(delegate: NearTarget(s, others: near), child: child);
      },
      child: () {
        final only = board.onlyPicked;
        final colors = {for (final id in board.picked) board.scene.topics[id]?.color ?? board.item(id)?.color};
        final notes = board.picked.every((id) => board.item(id)?.type == BoardItemType.note);
        return PickedBar(
          color: colors.length == 1 ? colors.first : null,
          colorOf: notes ? look.note : look.solid,
          onColor: board.setColor,
          onBranch: only?.type == BoardItemType.topic ? () => _reveal(board.addChild(only!.id)) : null,
          onDelete: board.deletePicked,
        ).pop(origin: Alignment.bottomCenter);
      }(),
    ),
  );

  Widget _bottom(bool wide, BoardLook look) {
    final colored = _tool != BoardTool.select && _tool != BoardTool.topic && _tool != BoardTool.text;
    return Positioned(
      left: 10,
      right: 10,
      bottom: 14,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (colored) ...[
            BoardPanel(
              radius: 13,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: ColorRow(
                value: _colorFor(_tool),
                colorOf: _tool == BoardTool.note ? look.note : look.solid,
                onPick: (c) => setState(() => _toolColor[_tool] = c),
              ),
            ).pop(origin: Alignment.bottomCenter),
            const SizedBox(height: 8),
          ],
          FittedBox(
            fit: BoxFit.scaleDown,
            child: BoardToolbar(tool: _tool, onTool: setTool, onUndo: board.canUndo ? board.undo : null, onRedo: board.canRedo ? board.redo : null, command: _command),
          ),
        ],
      ),
    );
  }
}

/// A new thing grows in softly.
class _Appear extends StatefulWidget {
  const _Appear({required this.child, required this.still});
  final Widget child;
  final bool still;

  @override
  State<_Appear> createState() => _AppearState();
}

class _AppearState extends State<_Appear> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 220), value: widget.still ? 1 : 0);

  @override
  void initState() {
    super.initState();
    if (!widget.still) _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, child) {
      if (_c.value == 1) return child!;
      final t = WMotion.easeOut.transform(_c.value);
      return Opacity(
        opacity: t,
        child: Transform.scale(scale: .92 + .08 * t, child: child),
      );
    },
    child: widget.child,
  );
}

/// The field to write in a thing, right where its words are.
class _Writer extends StatefulWidget {
  const _Writer({super.key, required this.item, required this.depth, required this.look, required this.measure, required this.onChanged, required this.onDone, required this.onLeave});
  final BoardItem item;
  final int depth;
  final BoardLook look;
  final BoardMeasure measure;
  final ValueChanged<String> onChanged;
  final void Function({bool branch}) onDone;

  /// The person went to write somewhere else.
  final VoidCallback onLeave;

  @override
  State<_Writer> createState() => _WriterState();
}

class _WriterState extends State<_Writer> {
  late final _text = TextEditingController.fromValue(
    TextEditingValue(text: widget.item.text, selection: TextSelection.collapsed(offset: widget.item.text.length)),
  );
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus
      ..addListener(_left)
      ..requestFocus();
  }

  bool _had = false;
  void _left() {
    if (_had && !_focus.hasFocus) widget.onLeave();
    _had = _focus.hasFocus;
  }

  @override
  void dispose() {
    _focus.removeListener(_left);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    // While picking a letter from a list (Chinese, Japanese...) the keys are
    // for that list.
    if (e is KeyUpEvent || _text.value.composing.isValid) return KeyEventResult.ignored;
    final k = HardwareKeyboard.instance, topic = widget.item.type == BoardItemType.topic;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.escape:
        widget.onDone();
      case LogicalKeyboardKey.tab:
        widget.onDone(branch: topic);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        if (k.isMetaPressed || k.isControlPressed || (topic && !k.isShiftPressed)) {
          widget.onDone();
        } else if (topic) {
          final v = _text.value, s = v.selection;
          _text.value = TextEditingValue(text: v.text.replaceRange(s.start, s.end, '\n'), selection: TextSelection.collapsed(offset: s.start + 1));
          widget.onChanged(_text.text);
        } else {
          return KeyEventResult.ignored;
        }
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.item, style = widget.measure.style(i, widget.depth), pad = widget.measure.padding(i, widget.depth);
    final ink = BoardThing.ink(i, widget.depth, widget.look), centered = BoardThing.centered(i, widget.depth);
    // The field keeps a little room for its cursor. It gets that much more,
    // so its lines break where the shown words break.
    const caret = 1.5, room = caret + 1;
    return Focus(
      onKeyEvent: _key,
      canRequestFocus: false,
      skipTraversal: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(pad.left, pad.top, math.max(0, pad.right - room), pad.bottom),
        child: Align(
          alignment: centered ? Alignment.center : Alignment.topLeft,
          child: MediaQuery.withNoTextScaling(
            child: TextField(
              controller: _text,
              focusNode: _focus,
              maxLines: null,
              textAlign: centered ? TextAlign.center : TextAlign.start,
              style: style.copyWith(color: ink),
              strutStyle: StrutStyle.disabled,
              cursorColor: ink,
              cursorWidth: caret,
              inputFormatters: [LengthLimitingTextInputFormatter(maxBoardText)],
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: BoardMeasure.hint(i, widget.depth),
                hintMaxLines: 1,
                hintStyle: style.copyWith(color: ink.withValues(alpha: .45)),
              ),
              onChanged: widget.onChanged,
            ),
          ),
        ),
      ),
    );
  }
}
