import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../theme/tokens.dart';
import '../../../widgets/controls.dart';
import '../../../widgets/icons.dart';
import '../../../widgets/surfaces.dart';
import '../../contacts/kit.dart' show WMenuItem, WSheetBody, globalRectOf, showWMenu, showWSheet;
import '../../contacts/people.dart' show teamPeopleProvider;
import '../call_models.dart' show Meeting;
import 'recording_playback.dart';
import 'recording_state.dart';
import 'recordings.dart';

/// "52 min", "1 h 5 min", "40 s".
String recordingLength(Duration d) {
  if (d.inSeconds < 60) return '${d.inSeconds} s';
  final minutes = (d.inSeconds / 60).round();
  if (minutes < 60) return '$minutes min';
  return '${minutes ~/ 60} h${minutes % 60 == 0 ? '' : ' ${minutes % 60} min'}';
}

/// "412 MB", "1.2 GB".
String recordingSize(int bytes) {
  const mb = 1000 * 1000;
  if (bytes >= 1000 * mb) return '${(bytes / mb / 1000).toStringAsFixed(1)} GB';
  if (bytes >= 10 * mb) return '${(bytes / mb).round()} MB';
  return '${(bytes / mb).clamp(.1, 10).toStringAsFixed(1)} MB';
}

/// The recordings of a past meeting, under its row in the list.
class RecordingRows extends ConsumerWidget {
  const RecordingRows({super.key, required this.meeting, this.indent = 110});
  final Meeting meeting;

  /// Lines the recordings up with the name of the meeting.
  final double indent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(recordingsOfProvider(meeting.id));
    return Column(
      children: [
        for (final r in all)
          Padding(
            key: ValueKey(r.id),
            padding: EdgeInsets.fromLTRB(indent, 0, 10, 10),
            child: _RecordingRow(recording: r, meeting: meeting, several: all.length > 1),
          ),
      ],
    );
  }
}

class _RecordingRow extends ConsumerWidget {
  const _RecordingRow({required this.recording, required this.meeting, required this.several});
  final MeetingRecording recording;
  final Meeting meeting;
  final bool several;

  String get _file {
    final name = meeting.title.replaceAll(RegExp(r'[/\\:*?"<>|]'), ' ').trim();
    return '${name.isEmpty ? 'Meeting' : name} ${DateFormat('yyyy-MM-dd HH.mm').format(recording.at)}.mp4';
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final playback = ref.read(recordingPlaybackProvider.notifier);
    final sure = await showWSheet<bool>(
      context,
      width: 360,
      builder: (context) => WSheetBody(
        title: 'Delete this recording?',
        note: 'It is gone for everyone who was in “${meeting.title}”. You cannot get it back.',
        actions: [
          WButton(label: 'Cancel', height: 30, onTap: () => Navigator.of(context).pop(false)),
          WButton(label: 'Delete', height: 30, danger: true, onTap: () => Navigator.of(context).pop(true)),
        ],
      ),
    );
    if (sure == true) await playback.delete(recording);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final r = recording;
    final act = ref.watch(recordingPlaybackProvider.select((m) => m[r.id]));
    final playback = ref.read(recordingPlaybackProvider.notifier);
    final mine = r.by == ref.watch(recordingNotesProvider)?.me;
    final by = mine ? 'you' : (ref.watch(teamPeopleProvider).value ?? const []).where((p) => p.id == r.by).firstOrNull?.name.split(' ').first;
    final percent = '${((act?.done ?? 0) * 100).round()}%';
    final under =
        act?.problem ??
        switch (act?.busy) {
          RecordingBusy.opening => act!.done > 0 ? 'Opening, $percent' : 'Opening…',
          RecordingBusy.saving => 'Saving to this computer, $percent',
          RecordingBusy.deleting => 'Deleting…',
          null => '${recordingLength(r.length)}, ${recordingSize(r.bytes)}${by == null ? '' : ', recorded by $by'}',
        };
    final busy = act?.busy != null;
    return DecoratedBox(
      decoration: BoxDecoration(color: t.f1, borderRadius: BorderRadius.circular(9)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 7, 8, 7),
        child: Row(
          children: [
            const GlyphTile(icon: WIcons.video, size: 30),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(several ? 'Recording from ${DateFormat('HH:mm').format(r.at)}' : 'Recording', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.label),
                  Text(under, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.caption.copyWith(color: act?.problem == null ? t.t2 : t.bad)),
                ],
              ),
            ),
            const SizedBox(width: 10),
            WButton(label: 'Play', icon: WIcons.play, height: 28, onTap: busy ? null : () => playback.play(r, meeting.title)),
            const SizedBox(width: 4),
            Builder(
              builder: (context) => WIconButton(
                icon: WIcons.ellipsis,
                label: 'More for this recording',
                onTap: busy
                    ? null
                    : () => showWMenu(
                        context,
                        anchor: globalRectOf(context),
                        alignRight: true,
                        items: [
                          WMenuItem(label: 'Save to computer', icon: WIcons.download, onTap: () => playback.save(r, _file)),
                          if (mine) ...[const WMenuItem.divider(), WMenuItem(label: 'Delete', icon: WIcons.trash, danger: true, onTap: () => _delete(context, ref))],
                        ],
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Tells on the home screen that my recording is still on its way, or why
/// there is none.
class RecordingSaveNote extends ConsumerWidget {
  const RecordingSaveNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final s = ref.watch(callRecordingProvider);
    final failed = s.phase == RecordingPhase.failed;
    if (!failed && s.phase != RecordingPhase.saving) return const SizedBox(width: double.infinity);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: WCard(
        padding: const EdgeInsets.fromLTRB(12, 9, 9, 9),
        child: Row(
          children: [
            Icon(failed ? WIcons.triangleAlert : WIcons.video, size: 15, color: failed ? t.warn : t.t2),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(failed ? s.problem ?? 'The recording did not work.' : (s.waiting ? 'Your recording waits for the connection' : 'Saving your recording'), style: t.body),
                  if (!failed) ...[
                    Text(s.waiting ? 'It is safe on this computer and is sent by itself.' : 'You can go on working. If you close Wren, it goes on next time.', style: t.caption),
                    const SizedBox(height: 7),
                    _Line(value: s.saved),
                  ],
                ],
              ),
            ),
            if (failed) ...[const SizedBox(width: 8), WIconButton(icon: WIcons.x, label: 'Hide this', onTap: ref.read(callRecordingProvider.notifier).dismiss)],
          ],
        ),
      ),
    );
  }
}

/// A thin line that fills up.
class _Line extends StatelessWidget {
  const _Line({required this.value});
  final double value;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Semantics(
      label: 'Saved',
      value: '${(value * 100).round()}%',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: SizedBox(
          height: 4,
          child: ColoredBox(
            color: t.f2,
            child: Align(
              alignment: Alignment.centerLeft,
              child: AnimatedFractionallySizedBox(
                duration: const Duration(milliseconds: 400),
                curve: WMotion.easeOut,
                // A little is always filled, so it reads as a line.
                widthFactor: value.clamp(.02, 1.0),
                heightFactor: 1,
                child: ColoredBox(color: t.accent),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
