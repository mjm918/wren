import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/tokens.dart';
import 'call_view.dart';
import 'meetings_home.dart';
import 'meetings_state.dart';

/// Meetings: the list of meetings, or the live call when one is on.
///
/// The call itself lives in [activeCallProvider], not in this screen, so it
/// keeps going while the user is in another part of the app.
class MeetingsScreen extends ConsumerWidget {
  const MeetingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final call = ref.watch(activeCallProvider);
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 360),
      switchInCurve: WMotion.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: ScaleTransition(scale: Tween(begin: .985, end: 1.0).animate(a), child: child),
      ),
      child: call == null ? const MeetingsHome(key: ValueKey('home')) : CallView(key: ValueKey(call.session), call: call),
    );
  }
}
