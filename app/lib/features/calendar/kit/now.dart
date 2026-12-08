import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../state/clock.dart';

/// The time right now, read through [clockProvider]. It changes once a
/// minute, so things like "in 18 min" and the red time line keep moving
/// while the screen stays open.
final nowProvider = NotifierProvider<NowNotifier, DateTime>(NowNotifier.new);

class NowNotifier extends Notifier<DateTime> {
  @override
  DateTime build() {
    final clock = ref.watch(clockProvider);
    final timer = Timer.periodic(const Duration(seconds: 10), (_) {
      final t = clock();
      final s = state;
      if (t.minute != s.minute || t.hour != s.hour || t.day != s.day || t.month != s.month || t.year != s.year) state = t;
    });
    ref.onDispose(timer.cancel);
    return clock();
  }
}
