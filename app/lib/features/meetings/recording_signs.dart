import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/tokens.dart';
import '../../widgets/icons.dart';
import '../contacts/kit.dart' show WMenuItem;
import 'recording/recording_state.dart';
import 'remote_control.dart' show CallBar;

// What people see of a recording while the meeting is on. The recording
// itself is in `recording/`.

/// "Record meeting" and "Stop recording" in the More menu. Null while
/// somebody else records: only they can stop it.
WMenuItem? recordMenuItem(WidgetRef ref) {
  final state = ref.read(callRecordingProvider);
  final recording = ref.read(callRecordingProvider.notifier);
  return switch (state.phase) {
    RecordingPhase.starting => null,
    RecordingPhase.on => state.mine ? WMenuItem(label: 'Stop recording', icon: WIcons.stop, onTap: () => unawaited(recording.stop())) : null,
    _ => WMenuItem(label: 'Record meeting', icon: WIcons.record, onTap: () => unawaited(recording.start())),
  };
}

/// A red dot and "Recording", for everybody in the meeting. Takes no room
/// while nobody records.
class RecordingSign extends ConsumerWidget {
  const RecordingSign({super.key, this.style, this.dotOnly = false});
  final TextStyle? style;

  /// For small places: only the dot.
  final bool dotOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(callRecordingProvider);
    if (!state.on) return const SizedBox.shrink();
    final t = context.wt;
    final who = state.mine ? 'You record this meeting' : '${state.by ?? 'Somebody'} records this meeting';
    return Tooltip(
      message: who,
      child: Semantics(
        label: who,
        excludeSemantics: true,
        child: Padding(
          padding: EdgeInsets.only(right: dotOnly ? 0 : 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 8, height: 8, decoration: const BoxDecoration(color: Color(0xFFE5484D), shape: BoxShape.circle)),
              if (!dotOnly) ...[const SizedBox(width: 5), Text('Recording', style: (style ?? t.caption).copyWith(color: t.tx, fontWeight: FontWeight.w600))],
            ],
          ),
        ),
      ),
    );
  }
}

/// Says once that somebody started to record, and why my own recording did
/// not work. Over every part of the app.
class RecordingCard extends ConsumerStatefulWidget {
  const RecordingCard({super.key});

  @override
  ConsumerState<RecordingCard> createState() => _RecordingCardState();
}

class _RecordingCardState extends ConsumerState<RecordingCard> {
  String? _news;
  Timer? _gone;

  void _hide() {
    _gone?.cancel();
    setState(() => _news = null);
  }

  @override
  void dispose() {
    _gone?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(callRecordingProvider, (before, now) {
      if (now.on && !(before?.on ?? false) && !now.mine) {
        _gone?.cancel();
        _gone = Timer(const Duration(seconds: 10), _hide);
        setState(() => _news = '${now.by ?? 'Somebody'} is recording this meeting for the team');
      } else if (!now.on && _news != null) {
        _hide();
      }
    });
    final state = ref.watch(callRecordingProvider);
    if (state.phase == RecordingPhase.failed && state.problem != null) {
      return CallBar(text: state.problem, lines: 2, button: 'OK', onTap: ref.read(callRecordingProvider.notifier).dismiss);
    }
    if (_news case final news?) return CallBar(text: news, button: 'OK', onTap: _hide);
    return const SizedBox.shrink();
  }
}
