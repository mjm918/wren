import '../features/meetings/remote_control.dart';
import '../src/rust/api/hands.dart' as rust;

/// Remote control of this computer, by the Rust core.
class RustHandsDriver implements HandsDriver {
  @override
  late final bool supported = rust.handsSupported();

  @override
  bool allowed({bool ask = false}) => rust.handsAllowed(ask: ask);

  @override
  ScreenHands open(String screenId) => _RustHands(rust.Hands.open(screenId: screenId));
}

class _RustHands implements ScreenHands {
  _RustHands(this._h);
  final rust.Hands _h;

  @override
  void moveTo(double x, double y) => _h.moveTo(x: x, y: y);
  @override
  void button(int button, bool down) => _h.button(button: button, down: down);
  @override
  void scroll(double dx, double dy) => _h.scroll(dx: dx, dy: dy);
  @override
  void key(int usage, bool down) => _h.key(usage: usage, down: down);
  @override
  void release() => _h.release();
  @override
  void close() => _h.dispose();
}
