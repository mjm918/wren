import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/surfaces.dart';
import '../../widgets/toast.dart';
import '../contacts/kit.dart' show confirmWSheet;
import 'search_index.dart';
import 'search_words.dart';

/// The "Search" part of Settings: what can be found, what search is doing
/// right now, and smart search (finding by meaning).
///
/// Shows nothing in a build that has no search.
class SearchSettings extends ConsumerWidget {
  const SearchSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final index = ref.watch(searchIndexProvider);
    final status = ref.watch(indexStatusProvider).value;
    if (index == null || status == null) return const SizedBox.shrink();

    /// Runs what a button asks for. When it fails, a toast says so.
    Future<void> run(Future<void> Function() job, {String? done}) async {
      try {
        await job();
        if (done != null && context.mounted) ref.toast(done);
      } on Object {
        if (context.mounted) ref.toast('That did not work. Try again.', bad: true);
      }
    }

    Future<void> turnOff() async {
      final yes = await confirmWSheet(
        context,
        title: 'Turn off search?',
        note: 'What search keeps is deleted from this $deviceWord, so messages and docs cannot be found any more. '
            'Chats and parts of Wren are still found by name. When you turn search on again, it is built again from your chats and docs.',
        confirmLabel: 'Turn off search',
        danger: true,
      );
      if (yes) await run(() => index.setOn(false), done: 'Search is off. What it kept was deleted from this $deviceWord.');
    }

    Future<void> smartOff() async {
      final yes = await confirmWSheet(
        context,
        title: 'Turn off smart search?',
        note: 'The download of ${sizeText(SmartSearch.downloadBytes)} is deleted from this $deviceWord. '
            'Search then finds things by their words only. To turn smart search on again, it has to be downloaded again.',
        confirmLabel: 'Turn off smart search',
        danger: true,
      );
      if (yes) await run(() => index.setSmartSearch(false), done: 'Smart search is off. The download was deleted.');
    }

    final smart = status.smart;
    // Something runs in the background that "Pause" can hold.
    final working = status.readingHistory || smart.step == SmartStep.downloading || smart.step == SmartStep.working;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 18),
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 7),
          child: Text('Search', style: t.captionStrong),
        ),
        // A click swaps one state for another of a different height. The
        // card slides to its new size, so nothing jumps.
        AnimatedSize(
          duration: WMotion.open,
          curve: WMotion.easeOut,
          alignment: Alignment.topCenter,
          child: status.on
              ? _FoundCard(
                  status: status,
                  working: working,
                  onPause: () => run(() => index.setPaused(!status.paused)),
                  onRebuild: () => run(index.rebuild, done: 'Search is being built again.'),
                  onOff: turnOff,
                )
              : WCard(
                  key: const ValueKey('search-off-card'),
                  padding: const EdgeInsets.fromLTRB(12, 10, 9, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Search is off', style: t.body.copyWith(height: 1.3)),
                            const SizedBox(height: 1),
                            Text(
                              'Messages and docs cannot be found. Nothing of them is kept for search on this $deviceWord. Chats are still found by name.',
                              style: t.caption.copyWith(height: 1.4),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      WButton(label: 'Turn on search', primary: true, onTap: () => run(() => index.setOn(true), done: 'Search is on. It is reading your chats and docs.')),
                    ],
                  ),
                ),
        ),
        if (status.on) ...[
          const SizedBox(height: 8),
          AnimatedSize(
            duration: WMotion.open,
            curve: WMotion.easeOut,
            alignment: Alignment.topCenter,
            child: _SmartCard(
              smart: smart,
              paused: status.paused,
              onOn: () => run(() => index.setSmartSearch(true)),
              onOff: smartOff,
            ),
          ),
        ],
      ],
    );
  }
}

/// What can be found now, what is still being read, and the buttons.
class _FoundCard extends StatelessWidget {
  const _FoundCard({required this.status, required this.working, required this.onPause, required this.onRebuild, required this.onOff});
  final IndexStatus status;
  final bool working;
  final VoidCallback onPause, onRebuild, onOff;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final s = status;
    final caption = t.caption.copyWith(height: 1.4);
    final chats = '${countText(s.chatsDone)} of ${manyText(s.chats, 'chat')}';
    return WCard(
      key: const ValueKey('search-on-card'),
      padding: const EdgeInsets.fromLTRB(12, 10, 9, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${holdsText(s)} can be found', style: t.body.copyWith(height: 1.3)),
          const SizedBox(height: 1),
          Text('What search needs is kept on this $deviceWord only. It takes ${sizeText(s.bytes)}.', style: caption),
          const SizedBox(height: 8),
          // One line in every state, so a click on Pause moves nothing.
          Text(
            s.readingHistory
                ? (s.paused ? 'Paused. Old messages read so far: $chats' : 'Reading old messages: $chats')
                : (s.paused ? 'Paused. New messages and docs wait until you let it go on.' : 'All old messages are read. New ones are added as they come.'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: caption.copyWith(color: t.tx),
          ),
          if (s.readingHistory) ...[
            const SizedBox(height: 6),
            Padding(padding: const EdgeInsets.only(right: 3), child: ProgressLine(value: s.chats == 0 ? 0 : s.chatsDone / s.chats)),
          ],
          if (s.unreadable > 0) ...[
            const SizedBox(height: 8),
            Text(
              '${manyText(s.unreadable, 'old message')} cannot be found. '
              '${s.unreadable == 1 ? 'It was' : 'They were'} written before you joined, and this $deviceWord has no key to read ${s.unreadable == 1 ? 'it' : 'them'}.',
              style: caption,
            ),
          ],
          if (s.problem != null) ...[
            const SizedBox(height: 8),
            Text(s.problem!, style: caption.copyWith(color: t.bad)),
          ],
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            spacing: 6,
            children: [
              WButton(label: 'Turn off search', onTap: onOff),
              WButton(label: 'Build again', onTap: onRebuild),
              // With nothing running there is nothing to pause.
              Opacity(
                opacity: working || s.paused ? 1 : .45,
                child: SteadyButton(labels: const ['Pause', 'Go on'], label: s.paused ? 'Go on' : 'Pause', onTap: working || s.paused ? onPause : null),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Smart search: what it is, what it costs, and how far it is.
///
/// The card has the same height in every state, and its button the same
/// place and size, so a click moves nothing.
class _SmartCard extends StatelessWidget {
  const _SmartCard({required this.smart, required this.paused, required this.onOn, required this.onOff});
  final SmartSearch smart;
  final bool paused;
  final VoidCallback onOn, onOff;

  static const _what = 'Finds things by what they mean, not only by their exact words. It also finds across English, Malay and Chinese.';

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final caption = t.caption.copyWith(height: 1.4);
    final now = caption.copyWith(color: t.tx);
    final all = smart.done + smart.waiting;
    final failed = smart.step == SmartStep.failed;

    Widget line(String text) => Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: now);

    /// What the card says about one step.
    Widget about(SmartStep step) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: switch (step) {
            SmartStep.off => [
                Text(
                  'It needs one download of ${sizeText(SmartSearch.downloadBytes)} and about 1 GB of memory while it works. It runs on this $deviceWord. Nothing is sent anywhere.',
                  style: caption,
                ),
              ],
            SmartStep.downloading => [
                line(paused ? 'Paused. Downloaded so far: ${downloadText(smart.bytesDone, smart.bytesTotal)}' : 'Downloading: ${downloadText(smart.bytesDone, smart.bytesTotal)}'),
                const SizedBox(height: 6),
                ProgressLine(value: smart.bytesTotal == 0 ? 0 : smart.bytesDone / smart.bytesTotal),
              ],
            SmartStep.working => [
                line(
                  paused
                      ? 'Paused. Messages and docs gone through so far: ${countText(smart.done)} of ${countText(all)}'
                      : 'Going through your messages and docs: ${countText(smart.done)} of ${countText(all)}',
                ),
                const SizedBox(height: 6),
                ProgressLine(value: all == 0 ? 0 : smart.done / all),
              ],
            SmartStep.ready => [Text('Everything is ready. It runs on this $deviceWord, and nothing is sent anywhere.', style: caption)],
            SmartStep.failed => [Text('Search still finds things by their words.', style: caption)],
          },
        );

    return WCard(
      padding: const EdgeInsets.fromLTRB(12, 10, 9, 10),
      child: Padding(
        padding: const EdgeInsets.only(right: 3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              switch (smart.step) {
                SmartStep.off || SmartStep.downloading => 'Smart search',
                SmartStep.working || SmartStep.ready => 'Smart search is on',
                SmartStep.failed => 'Smart search stopped',
              },
              style: t.body.copyWith(height: 1.3),
            ),
            const SizedBox(height: 1),
            // When it stopped, why it stopped takes the place of what it is.
            Stack(
              children: [
                _Room(shown: !failed, child: Text(_what, style: caption)),
                if (failed) Text(smart.problem ?? 'Something went wrong.', maxLines: 2, overflow: TextOverflow.ellipsis, style: caption.copyWith(color: t.bad)),
              ],
            ),
            const SizedBox(height: 4),
            // Every step takes its room here, and only the one it is at shows.
            Stack(
              children: [for (final step in SmartStep.values) _Room(shown: step == smart.step, child: about(step))],
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              spacing: 6,
              children: [
                if (failed) WButton(label: 'Turn off', onTap: onOff),
                SteadyButton(
                  labels: const ['Turn on', 'Turn off', 'Try again'],
                  label: switch (smart.step) { SmartStep.off => 'Turn on', SmartStep.failed => 'Try again', _ => 'Turn off' },
                  primary: smart.step == SmartStep.off || failed,
                  onTap: smart.step == SmartStep.off || failed ? onOn : onOff,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Keeps the room of [child] whether it shows or not.
class _Room extends StatelessWidget {
  const _Room({required this.shown, required this.child});
  final bool shown;
  final Widget child;

  @override
  Widget build(BuildContext context) => Visibility(visible: shown, maintainSize: true, maintainAnimation: true, maintainState: true, child: child);
}

/// A button whose word changes with a click ("Pause", "Go on"). It keeps
/// one size: the longest of its [labels] sets it.
class SteadyButton extends StatelessWidget {
  const SteadyButton({super.key, required this.labels, required this.label, this.onTap, this.primary = false});
  final List<String> labels;
  final String label;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: [
        for (final l in {...labels, label}) _Room(shown: false, child: WButton(label: l, primary: primary)),
        Positioned.fill(child: WButton(label: label, primary: primary, expand: true, onTap: onTap)),
      ],
    );
  }
}

/// A thin line that fills up as something gets done.
class ProgressLine extends StatelessWidget {
  const ProgressLine({super.key, required this.value});

  /// From 0 to 1.
  final double value;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: SizedBox(
        height: 3,
        width: double.infinity,
        child: Stack(
          children: [
            Positioned.fill(child: ColoredBox(color: t.f3)),
            FractionallySizedBox(
              widthFactor: value.clamp(0.0, 1.0),
              heightFactor: 1,
              alignment: Alignment.centerLeft,
              child: ColoredBox(color: t.accent),
            ),
          ],
        ),
      ),
    );
  }
}
