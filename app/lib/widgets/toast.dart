import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/tokens.dart';
import 'icons.dart';
import 'motion.dart';
import 'surfaces.dart';

/// A short line that says how something went. It shows at the bottom of the
/// window for a moment and then goes away by itself.
@immutable
class Toast {
  const Toast(this.text, {this.bad = false});
  final String text;

  /// True when it says that something did not work.
  final bool bad;
}

class ToastController extends Notifier<Toast?> {
  static const _stay = Duration(milliseconds: 3200);
  Timer? _off;

  @override
  Toast? build() {
    ref.onDispose(() => _off?.cancel());
    return null;
  }

  void show(String text, {bool bad = false}) {
    _off?.cancel();
    state = Toast(text, bad: bad);
    _off = Timer(_stay, () {
      if (ref.mounted) state = null;
    });
  }
}

final toastProvider = NotifierProvider<ToastController, Toast?>(ToastController.new);

extension ShowToast on WidgetRef {
  /// Says [text] at the bottom of the window for a moment.
  void toast(String text, {bool bad = false}) => read(toastProvider.notifier).show(text, bad: bad);
}

/// Where toasts show. It sits once over the whole app.
class ToastHost extends ConsumerWidget {
  const ToastHost({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final toast = ref.watch(toastProvider);
    if (toast == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: Center(
        child: Semantics(
          liveRegion: true,
          child: PopPanel(
            radius: 9,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(toast.bad ? WIcons.circleAlert : WIcons.circleCheck, size: 14, color: toast.bad ? t.warn : t.ok),
                  const SizedBox(width: 8),
                  Flexible(child: Text(toast.text, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.body)),
                ],
              ),
            ),
          ),
        ).pop(origin: Alignment.bottomCenter),
      ),
    );
  }
}
