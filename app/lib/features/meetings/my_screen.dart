import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'screen_smoothness.dart';

/// How often the screen under Wren's window redraws, kept up to date.
///
/// Flutter goes on naming the screen the window was on before it was dragged
/// to another one (seen on a Mac, 2026-12-24), so the window's place is asked
/// instead.
class MyScreen with WindowListener, WidgetsBindingObserver {
  /// [onChange] is told when [hz] is another number than before.
  MyScreen(this._onChange) {
    windowManager.addListener(this);
    WidgetsBinding.instance.addObserver(this);
    unawaited(look());
  }

  final void Function() _onChange;

  /// Zero until it is known.
  double hz = 0;

  bool _gone = false, _looking = false, _again = false;

  /// Looks again. While one look is under way, the next one waits for it.
  Future<void> look() async {
    if (_looking) {
      _again = true;
      return;
    }
    _looking = true;
    try {
      do {
        _again = false;
        final now = await _read();
        if (_gone) return;
        if (now != hz) {
          hz = now;
          _onChange();
        }
      } while (_again);
    } finally {
      _looking = false;
    }
  }

  static Future<double> _read() async {
    final all = WidgetsBinding.instance.platformDispatcher;
    try {
      final window = await windowManager.getBounds();
      final under = screenHolding(window, {for (final s in await screenRetriever.getAllDisplays()) s.id: (s.visiblePosition ?? Offset.zero) & (s.visibleSize ?? s.size)});
      final display = all.displays.where((d) => '${d.id}' == under).firstOrNull;
      if (display != null) return display.refreshRate;
    } on Object {
      // The window cannot be asked: what Flutter says has to do.
    }
    return (all.implicitView ?? all.views.firstOrNull)?.display.refreshRate ?? 0;
  }

  static const _moves = {'moved', 'resize', 'resized', 'maximize', 'unmaximize', 'enter-full-screen', 'leave-full-screen'};

  @override
  void onWindowEvent(String eventName) {
    if (_moves.contains(eventName)) unawaited(look());
  }

  /// A screen was plugged in, taken away or set to another rate.
  @override
  void didChangeMetrics() => unawaited(look());

  void dispose() {
    _gone = true;
    windowManager.removeListener(this);
    WidgetsBinding.instance.removeObserver(this);
  }
}
