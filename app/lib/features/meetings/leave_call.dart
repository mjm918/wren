import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../contacts/kit.dart' show confirmWSheet;
import 'meetings_state.dart';
import 'recording/recording_state.dart';

bool _asking = false;

/// Asks before I leave the call that is on. True when I left.
///
/// The words fit what happens: leaving is one thing, ending the meeting for
/// everybody who is still there is another.
Future<bool> askToLeave(BuildContext context, WidgetRef ref) async {
  final call = ref.read(activeCallProvider);
  if (call == null || _asking) return false;
  final leave = ref.read(activeCallProvider.notifier).leave;
  final others = ref.read(activeCallProvider.notifier).others;
  final guests = others.where((p) => p.guest).length;
  final ends = others.length == guests;
  final recording = ref.read(callRecordingProvider);
  _asking = true;
  final bool yes;
  try {
    yes = await confirmWSheet(
      context,
      title: ends ? 'End this meeting?' : 'Leave this meeting?',
      note: switch ((ends, guests)) {
        (true, 0) => 'You are the only one here, so the meeting ends.',
        (true, 1) => 'You are the last one of the team here. It ends for the guest too.',
        (true, _) => 'You are the last one of the team here. It ends for the $guests guests too.',
        _ => 'The others stay in the call. You can come back while it is on.',
      } +
          (recording.on && recording.mine ? ' Your recording stops and is saved.' : ''),
      confirmLabel: ends ? 'End meeting' : 'Leave meeting',
      danger: true,
    );
  } finally {
    _asking = false;
  }
  // The call may have ended by itself while the question was open.
  if (!yes || !identical(ref.context.mounted ? ref.read(activeCallProvider)?.session : call.session, call.session)) return false;
  unawaited(leave());
  return true;
}

/// The app's own navigator, to ask something from code that has no place on
/// the screen, like a link.
final appNavigator = GlobalKey<NavigatorState>(debugLabel: 'app');

/// Asks before another call takes the place of the one that is on.
final askToSwitchCallProvider = Provider<Future<bool> Function(ActiveCall now)>(
  (ref) => (now) async {
    final context = appNavigator.currentContext;
    if (context == null || _asking) return context == null;
    final others = ref.read(activeCallProvider.notifier).others;
    final ends = others.isNotEmpty && others.every((p) => p.guest);
    _asking = true;
    try {
      return await confirmWSheet(
        context,
        title: 'Leave the meeting you are in?',
        note: 'You are in “${now.target.title}”. You can only be in one at a time.${ends ? ' It ends for the guests too.' : ''}',
        confirmLabel: 'Leave and join',
        danger: true,
      );
    } finally {
      _asking = false;
    }
  },
);
