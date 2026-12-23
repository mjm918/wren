import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../platform/platform_info.dart' as os;
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/icons.dart';
import '../../widgets/surfaces.dart';
import 'call_models.dart';
import 'call_stage.dart' show stageButtonRoom;
import 'call_wire.dart';
import 'meetings_state.dart';

// Remote control of a shown screen. The messages (topic `control`) are for
// one device:
//
//   viewer  ask   {screen, key}         may I control it?
//   sharer  yes   {screen, key, mac}
//   sharer  no    {screen, busy}
//   both    end   {screen}
//   viewer  do    {x}                   sealed with the secret of the two keys:
//             move  {n, x, y}           0..1 across the screen, may get lost
//             btn   {n, x, y, b, down}
//             wheel {n, dx, dy}
//             key   {n, k, down}        USB HID number
//             here  {n}                 once a second, while it lasts
//
// Everyone in the call gets every message, so what is typed is sealed, and
// only a message made with that secret can move anything.

/// Moves the mouse and types on this computer. The real one is Rust.
abstract interface class ScreenHands {
  void moveTo(double x, double y);
  void button(int button, bool down);
  void scroll(double dx, double dy);
  void key(int usage, bool down);

  /// Lets go of every key and button.
  void release();
  void close();
}

abstract interface class HandsDriver {
  /// Whether this kind of computer can be controlled.
  bool get supported;

  /// Whether the system allows it. With [ask] the system shows its question.
  bool allowed({bool ask = false});

  /// Throws when it does not work. [screenId] is [ScreenSource.id].
  ScreenHands open(String screenId);
}

/// Null: this computer cannot be controlled. It can still control others.
final handsDriverProvider = Provider<HandsDriver?>((ref) => null);

/// Brings Wren to the front, so the question is seen.
final showAppProvider = Provider<Future<void> Function()>(
  (ref) => () async {
    await windowManager.show();
    await windowManager.focus();
  },
);

/// Somebody else and the screen it is about.
typedef ControlWho = ({String id, String name, String screen});

@immutable
class ControlState {
  const ControlState({this.asking, this.holding, this.note, this.request, this.controller, this.needsPermission = false});

  /// I asked for this screen and wait.
  final ControlWho? asking;

  /// I control this screen.
  final ControlWho? holding;

  /// What came of it, like "Daniel said no."
  final String? note;

  /// Somebody asks for mine.
  final ControlWho? request;

  /// Somebody controls mine.
  final ControlWho? controller;

  /// I said yes, but the system does not let Wren do it yet.
  final bool needsPermission;
}

class RemoteControl extends Notifier<ControlState> {
  static const topic = 'control';

  /// Without a sign of life for this long, keys and buttons are let go.
  static const _silence = Duration(seconds: 4);

  CallSession? _session;
  ScreenHands? _hands;

  /// My half of the secret while I ask, and the other's half when they ask.
  PairKey? _pair;
  String? _theirKey;
  SealedBox? _box;
  bool _otherIsMac = true;
  int _n = 0, _seen = -1, _lastDone = -1;
  DateTime? _heardAt;
  Timer? _beat;

  @override
  ControlState build() {
    final session = _session = ref.watch(activeCallProvider.select((c) => c?.session));
    if (session == null) return const ControlState();
    final sub = session.messages.where((m) => m.topic == topic).listen(_heard);
    session.state.addListener(_look);
    ref.onDispose(() {
      sub.cancel();
      session.state.removeListener(_look);
      _letGo();
    });
    return const ControlState();
  }

  void _letGo() {
    _beat?.cancel();
    _beat = null;
    _hands?.release();
    _hands?.close();
    _hands = null;
    _box = null;
    _pair = null;
    _heardAt = null;
    _seen = _lastDone = -1;
  }

  void _send(String to, String type, [Map<String, dynamic> more = const {}, bool fast = false]) {
    unawaited(_session?.send(topic, {'type': type, ...more}, to: to, fast: fast).catchError((Object _) {}));
  }

  CallParticipant? _person(String id) => _session?.state.value.participants.where((p) => p.id == id).firstOrNull;
  SharedScreen? _screen(String id) => _session?.state.value.screens.where((s) => s.id == id).firstOrNull;

  /// The call changed: what is gone cannot be controlled any more.
  void _look() {
    final s = state;
    if (s.asking case final a? when _screen(a.screen) == null) state = const ControlState();
    if (s.holding case final h? when _screen(h.screen) == null) {
      _letGo();
      state = ControlState(note: '${_first(h.name)} stopped sharing.');
    }
    if (s.request case final r? when _screen(r.screen) == null || _person(r.id) == null) state = const ControlState();
    if (s.controller case final c? when _screen(c.screen) == null || _person(c.id) == null) {
      _letGo();
      state = const ControlState();
    }
  }

  static String _first(String name) => name.split(' ').first;

  // ---------------------------------------------------------------- viewer

  /// Whether I may ask to control [screen].
  bool canAsk(SharedScreen screen) => screen.whole && !screen.mine && !screen.guest;

  void ask(SharedScreen screen) {
    if (!canAsk(screen) || state.holding != null || state.controller != null || state.request != null) return;
    state = ControlState(asking: (id: screen.ownerId, name: screen.ownerName, screen: screen.id));
    final pair = _pair = PairKey();
    _send(screen.ownerId, 'ask', {'screen': screen.id, 'key': pair.public});
  }

  /// Stops asking, or stops controlling.
  void stop() {
    final s = state;
    if (s.asking case final a?) _send(a.id, 'end', {'screen': a.screen});
    if (s.holding case final h?) _send(h.id, 'end', {'screen': h.screen});
    if (s.asking == null && s.holding == null) return;
    _letGo();
    state = const ControlState();
  }

  void hideNote() => state = const ControlState();

  void _event(String type, Map<String, dynamic> data, {bool fast = false}) {
    final h = state.holding;
    final box = _box, me = _session?.state.value.me;
    if (h == null || box == null || me == null) return;
    _send(h.id, 'do', {'x': box.lock(me.id, {'type': type, 'n': _n++, ...data})}, fast);
  }

  void moveTo(Offset at) => _event('move', {'x': at.dx, 'y': at.dy}, fast: true);
  void button(Offset at, int button, bool down) => _event('btn', {'x': at.dx, 'y': at.dy, 'b': button, 'down': down});
  void scroll(Offset by) => _event('wheel', {'dx': by.dx, 'dy': by.dy});
  void key(int usage, bool down) => _event('key', {'k': _translated(usage), 'down': down});

  /// ⌘ on a Mac is Ctrl elsewhere: the shortcut the hand knows does the same
  /// thing on the other computer.
  int _translated(int usage) {
    if (os.isMac == _otherIsMac) return usage;
    return switch (usage) { 0xe0 => 0xe3, 0xe3 => 0xe0, 0xe4 => 0xe7, 0xe7 => 0xe4, _ => usage };
  }

  // ---------------------------------------------------------------- sharer

  void refuse() {
    final r = state.request;
    if (r == null) return;
    _send(r.id, 'no', {'screen': r.screen});
    state = const ControlState();
  }

  void allow() {
    final r = state.request;
    final driver = ref.read(handsDriverProvider);
    final source = r == null ? null : _session?.sourceOf(r.screen);
    if (r == null || driver == null || source == null || !source.whole) return refuse();
    if (!driver.allowed(ask: true)) {
      state = ControlState(request: r, needsPermission: true);
      return;
    }
    final ScreenHands hands;
    try {
      hands = driver.open(source.id);
    } on Object {
      return refuse();
    }
    final pair = PairKey();
    final box = pair.agree(_theirKey, topic);
    if (box == null) {
      hands.close();
      return refuse();
    }
    _letGo();
    _hands = hands;
    _box = box;
    _heardAt = DateTime.now();
    _beat = Timer.periodic(const Duration(seconds: 1), (_) {
      final at = _heardAt;
      if (at != null && DateTime.now().difference(at) > _silence) _hands?.release();
    });
    state = ControlState(controller: r);
    _send(r.id, 'yes', {'screen': r.screen, 'key': pair.public, 'mac': os.isMac});
  }

  /// I take my computer back.
  void takeBack() {
    final c = state.controller;
    if (c == null) return;
    _send(c.id, 'end', {'screen': c.screen});
    _letGo();
    state = const ControlState();
  }

  // ---------------------------------------------------------------- messages

  void _heard(CallMessage m) {
    final who = _person(m.from);
    // Guests can neither ask nor be asked.
    if (who == null || who.isMe || who.guest) return;
    final d = m.data;
    final screen = d['screen'];
    switch (d['type']) {
      case 'ask' when screen is String:
        final mine = _screen(screen);
        if (mine == null || !mine.mine || !mine.whole) return;
        final busy = state.controller != null || state.holding != null || (state.request != null && state.request!.id != m.from);
        if (busy || !(ref.read(handsDriverProvider)?.supported ?? false)) return _send(m.from, 'no', {'screen': screen, 'busy': busy});
        final key = d['key'];
        if (key is! String) return;
        _theirKey = key;
        state = ControlState(request: (id: m.from, name: who.name, screen: screen));
        unawaited(ref.read(showAppProvider)().catchError((Object _) {}));
      case 'yes' when screen is String:
        final a = state.asking;
        final box = _pair?.agree(d['key'], topic);
        if (a == null || a.id != m.from || a.screen != screen || box == null) return;
        _letGo();
        _box = box;
        _n = 0;
        _otherIsMac = d['mac'] == true;
        _beat = Timer.periodic(const Duration(seconds: 1), (_) => _event('here', const {}));
        state = ControlState(holding: a);
      case 'no' when screen is String:
        final a = state.asking;
        if (a == null || a.id != m.from || a.screen != screen) return;
        state = ControlState(note: d['busy'] == true ? '${_first(a.name)}\'s screen is busy.' : '${_first(a.name)} said no.');
      case 'end' when screen is String:
        bool it(ControlWho? w) => w != null && w.id == m.from && w.screen == screen;
        if (it(state.request)) {
          state = const ControlState();
        } else if (it(state.controller)) {
          _letGo();
          state = const ControlState();
        } else if (it(state.holding)) {
          _letGo();
          state = ControlState(note: '${_first(who.name)} took the control back.');
        }
      case 'do':
        if (state.controller?.id != m.from) return;
        final did = _box?.open(m.from, d['x']);
        if (did != null) _act(did);
    }
  }

  /// Something the person I said yes to does with my computer.
  void _act(Map<String, dynamic> d) {
    final hands = _hands, n = d['n'];
    if (hands == null || n is! int) return;
    // Nothing counts twice. Only a move may come late, and is then dropped.
    if (d['type'] != 'move') {
      if (n <= _lastDone) return;
      _lastDone = n;
    }
    _heardAt = DateTime.now();
    double? num01(Object? v) => v is num && v.isFinite ? v.toDouble() : null;
    final x = num01(d['x']), y = num01(d['y']);
    switch (d['type']) {
      case 'move':
        // A late one would pull the mouse back to where it was.
        if (x == null || y == null || n <= _seen) return;
        _seen = n;
        hands.moveTo(x, y);
      case 'btn':
        final b = d['b'], down = d['down'];
        if (x == null || y == null || b is! int || b < 0 || b > 2 || down is! bool) return;
        if (n > _seen) _seen = n;
        hands
          ..moveTo(x, y)
          ..button(b, down);
      case 'wheel':
        final dx = num01(d['dx']), dy = num01(d['dy']);
        if (dx != null && dy != null) hands.scroll(dx, dy);
      case 'key':
        final k = d['k'], down = d['down'];
        if (k is int && k >= 0 && k <= 0xffff && down is bool) hands.key(k, down);
    }
  }
}

final remoteControlProvider = NotifierProvider<RemoteControl, ControlState>(RemoteControl.new);

// ---------------------------------------------------------------------------
// What the viewer sees
// ---------------------------------------------------------------------------

/// Lies over a shown screen in the large place: the button to ask, and when
/// the answer was yes, my mouse and keyboard for that computer.
class ControlOverlay extends ConsumerWidget {
  const ControlOverlay({super.key, required this.screen});
  final SharedScreen screen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(remoteControlProvider);
    final control = ref.read(remoteControlProvider.notifier);
    final first = screen.ownerName.split(' ').first;
    final holding = s.holding?.screen == screen.id;
    final asking = s.asking?.screen == screen.id;
    final Widget bar;
    if (holding) {
      bar = CallBar(text: 'You control $first\'s screen', button: 'Stop', onTap: control.stop);
    } else if (asking) {
      bar = CallBar(text: 'Asking $first…', button: 'Cancel', onTap: control.stop);
    } else if (s.note case final note?) {
      bar = CallBar(text: note, button: 'OK', onTap: control.hideNote);
    } else if (control.canAsk(screen) && s.holding == null && s.controller == null && s.asking == null) {
      bar = CallBar(button: 'Ask to control', icon: WIcons.cursor, onTap: () => control.ask(screen));
    } else {
      return const SizedBox.expand();
    }
    return LayoutBuilder(
      builder: (context, box) => Stack(
        children: [
          if (holding) Positioned.fill(child: _Reach(aspect: screen.aspect, control: control)),
          // Not yet while a small tile is still growing. The top left corner is for the stage's own button.
          if (box.maxWidth >= 220) Positioned(top: 10, left: stageButtonRoom, right: 10, child: Align(alignment: Alignment.topRight, child: bar)),
        ],
      ),
    );
  }
}

/// A line and one button, over the call or over the app.
class CallBar extends StatelessWidget {
  const CallBar({super.key, required this.button, required this.onTap, this.text, this.icon, this.lines = 1});
  final int lines;
  final String? text;
  final String button;
  final IconData? icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return PopPanel(
      radius: 11,
      child: Padding(
        padding: text == null ? const EdgeInsets.all(5) : const EdgeInsets.fromLTRB(12, 5, 5, 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (text != null) ...[
              Flexible(
                child: Text(text!, maxLines: lines, overflow: TextOverflow.ellipsis, style: t.small.copyWith(color: t.tx, fontWeight: FontWeight.w500)),
              ),
              const SizedBox(width: 10),
            ],
            WButton(label: button, icon: icon, onTap: onTap),
          ],
        ),
      ),
    );
  }
}

/// Takes the mouse and the keyboard while it is in focus.
class _Reach extends StatefulWidget {
  const _Reach({required this.control, this.aspect});
  final RemoteControl control;

  /// Width over height of the shown screen. The picture has it too, with
  /// empty bars at two sides where it does not fit.
  final double? aspect;

  @override
  State<_Reach> createState() => _ReachState();
}

class _ReachState extends State<_Reach> {
  final _focus = FocusNode();
  final _keys = <int>{};
  final _buttons = <int, int>{};
  Offset? _next;
  Offset _wheel = Offset.zero;
  Timer? _tick;
  Size _size = Size.zero;

  RemoteControl get _c => widget.control;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_focusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
    // The mouse says where it is far more often than it is worth telling.
    _tick = Timer.periodic(const Duration(milliseconds: 33), (_) => _flush());
  }

  @override
  void dispose() {
    _tick?.cancel();
    _letGo();
    _focus.dispose();
    super.dispose();
  }

  void _flush() {
    if (_next case final at?) {
      _next = null;
      _c.moveTo(at);
    }
    if (_wheel != Offset.zero) {
      _c.scroll(_wheel);
      _wheel = Offset.zero;
    }
  }

  void _letGo() {
    for (final k in _keys) {
      _c.key(k, false);
    }
    _keys.clear();
  }

  void _focusChanged() {
    if (!_focus.hasFocus) _letGo();
  }

  /// A place in this box as 0..1 across the picture. Null beside it.
  Offset? _at(Offset local, {bool anywhere = false}) {
    var box = Offset.zero & _size;
    final aspect = widget.aspect;
    if (aspect != null && aspect > 0 && !_size.isEmpty) {
      final fit = applyBoxFit(BoxFit.contain, Size(aspect * 1000, 1000), _size).destination;
      box = Alignment.center.inscribe(fit, box);
    }
    if (box.isEmpty || (!anywhere && !box.contains(local))) return null;
    return Offset(((local.dx - box.left) / box.width).clamp(0.0, 1.0), ((local.dy - box.top) / box.height).clamp(0.0, 1.0));
  }

  void _down(PointerDownEvent e) {
    _focus.requestFocus();
    final at = _at(e.localPosition);
    if (at == null) return;
    final button = switch (e.buttons) { kSecondaryButton => 1, kMiddleMouseButton => 2, _ => 0 };
    _buttons[e.pointer] = button;
    _next = null;
    _c.button(at, button, true);
  }

  void _up(PointerEvent e) {
    final button = _buttons.remove(e.pointer);
    if (button == null) return;
    _next = null;
    _c.button(_at(e.localPosition, anywhere: true) ?? Offset.zero, button, false);
  }

  void _move(PointerEvent e) => _next = _at(e.localPosition, anywhere: _buttons.isNotEmpty) ?? _next;

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final hid = e.physicalKey.usbHidUsage;
    if (hid >> 16 != 7) return KeyEventResult.ignored;
    final usage = hid & 0xffff;
    if (e is KeyUpEvent) {
      if (_keys.remove(usage)) _c.key(usage, false);
    } else {
      _keys.add(usage);
      _c.key(usage, true);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _size = box.biggest;
      return Focus(
        focusNode: _focus,
        onKeyEvent: _key,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerUp: _up,
          onPointerCancel: _up,
          onPointerMove: _move,
          onPointerHover: _move,
          onPointerSignal: (e) {
            if (e is PointerScrollEvent) _wheel += e.scrollDelta;
          },
          onPointerPanZoomStart: (_) {},
          onPointerPanZoomUpdate: (e) => _wheel -= e.panDelta,
          child: ListenableBuilder(
            listenable: _focus,
            builder: (context, _) => DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.wt.accent.withValues(alpha: _focus.hasFocus ? 1 : .35), width: 2.5),
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
    },
  );
}

// ---------------------------------------------------------------------------
// What the person who shares sees
// ---------------------------------------------------------------------------

/// The question "may Mei control your screen?", and a bar with "Stop" for as
/// long as somebody does. Over every part of the app.
class ControlCards extends ConsumerWidget {
  const ControlCards({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final s = ref.watch(remoteControlProvider);
    final control = ref.read(remoteControlProvider.notifier);
    if (s.controller case final who?) {
      return CallBar(text: '${who.name} controls your screen', button: 'Stop', onTap: control.takeBack);
    }
    final who = s.request;
    if (who == null) return const SizedBox.shrink();
    final first = who.name.split(' ').first;
    return SizedBox(
      width: 380,
      child: PopPanel(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Let $first control your screen?', style: t.bodyStrong),
              const SizedBox(height: 4),
              Text(
                s.needsPermission
                    ? 'Your ${os.deviceWord} does not let Wren do this yet. Turn Wren on under Accessibility in ${os.privacySettingsName}, then press Allow again.'
                    : '$first can click and type in everything on this ${os.deviceWord} until you press Stop.',
                style: t.body.copyWith(color: t.t2),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(child: WButton(label: 'Do not allow', height: 30, expand: true, onTap: control.refuse)),
                  const SizedBox(width: 8),
                  Expanded(child: WButton(label: 'Allow', height: 30, primary: true, expand: true, onTap: control.allow)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
