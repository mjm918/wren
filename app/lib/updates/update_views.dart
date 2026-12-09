import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../shell/sidebar.dart' show SidebarRow;
import '../state/app_state.dart';
import '../theme/tokens.dart';
import '../widgets/controls.dart';
import '../widgets/motion.dart';
import '../widgets/surfaces.dart';
import 'updates.dart';

/// One line saying where the updater is.
String updateStatus(UpdateState s) {
  final r = s.release;
  return switch (s.stage) {
    UpdateStage.off => 'This build does not look for updates.',
    UpdateStage.idle => 'Looks for a new version every few hours.',
    UpdateStage.checking => 'Looking for a new version…',
    UpdateStage.upToDate =>
      s.checkedAt == null ? 'Up to date.' : 'Up to date. Last looked at ${DateFormat.jm().format(s.checkedAt!)}.',
    UpdateStage.available => 'Wren ${r?.label} is out.',
    UpdateStage.downloading => 'Downloading ${r?.label}… ${(s.progress * 100).floor()}%',
    UpdateStage.ready => '${r?.label} is ready. Restart Wren to use it.',
    UpdateStage.manual => 'Wren ${r?.label} is out. ${s.note ?? ''}'.trim(),
    UpdateStage.installing => 'Restarting…',
    UpdateStage.failed => s.note ?? 'Something went wrong.',
  };
}

Future<void> _openPage(String? page) async {
  final uri = Uri.tryParse(page ?? '');
  if (uri != null) await launchUrl(uri);
}

/// The "Updates" part of Settings.
class UpdateSettings extends ConsumerWidget {
  const UpdateSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final s = ref.watch(updateProvider);
    final u = ref.read(updateProvider.notifier);
    final action = switch (s.stage) {
      UpdateStage.idle || UpdateStage.upToDate || UpdateStage.failed => WButton(label: 'Check now', onTap: u.check),
      UpdateStage.checking => const WButton(label: 'Check now'),
      UpdateStage.available => WButton(label: 'Download', primary: true, onTap: u.download),
      UpdateStage.ready => WButton(label: 'Restart to update', primary: true, onTap: u.restartToUpdate),
      UpdateStage.manual => WButton(label: 'Download page', onTap: () => _openPage(s.release?.page)),
      UpdateStage.off || UpdateStage.downloading || UpdateStage.installing => null,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WCard(
          padding: const EdgeInsets.fromLTRB(12, 10, 9, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s.current.isEmpty ? 'Wren' : 'Wren ${s.current}', style: t.body.copyWith(height: 1.3)),
                    const SizedBox(height: 1),
                    AnimatedSwitcher(
                      duration: WMotion.fast,
                      layoutBuilder: (current, previous) => Stack(alignment: Alignment.centerLeft, children: [...previous, ?current]),
                      child: Text(
                        updateStatus(s),
                        key: ValueKey('${s.stage}${s.note}'),
                        style: t.caption.copyWith(height: 1.4, color: s.stage == UpdateStage.failed ? t.bad : null),
                      ),
                    ),
                    if (s.stage == UpdateStage.downloading) ...[
                      const SizedBox(height: 7),
                      _Bar(value: s.progress),
                    ],
                  ],
                ),
              ),
              if (action != null) ...[const SizedBox(width: 10), action],
            ],
          ),
        ),
        // A copy that cannot replace itself has nothing to download by itself.
        if (s.stage != UpdateStage.off && s.stage != UpdateStage.manual) ...[
          const SizedBox(height: 8),
          WCard(
            padding: const EdgeInsets.fromLTRB(12, 9, 9, 9),
            child: Row(
              children: [
                Expanded(child: Text('Download new versions by themselves', style: t.body)),
                WSwitch(value: s.auto, label: 'Download new versions by themselves', onChanged: u.setAuto),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Thin progress line for the download.
class _Bar extends StatelessWidget {
  const _Bar({required this.value});
  final double value;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: SizedBox(
        height: 3,
        child: Stack(
          children: [
            Positioned.fill(child: ColoredBox(color: t.f3)),
            AnimatedFractionallySizedBox(
              duration: WMotion.fast,
              widthFactor: value.clamp(0, 1),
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

/// Sidebar line shown once there is something to do about a new version.
class UpdateSidebarRow extends ConsumerWidget {
  const UpdateSidebarRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(updateProvider);
    final Widget? row = switch (s.stage) {
      UpdateStage.ready || UpdateStage.installing => SidebarRow(
          icon: LucideIcons.circleArrowUp,
          label: s.stage == UpdateStage.installing ? 'Restarting…' : 'Restart to update',
          onTap: ref.read(updateProvider.notifier).restartToUpdate,
        ),
      UpdateStage.available || UpdateStage.manual => SidebarRow(
          icon: LucideIcons.circleArrowUp,
          label: 'New version of Wren',
          onTap: () => ref.set(settingsOpenProvider, true),
        ),
      _ => null,
    };
    return AnimatedSize(
      duration: WMotion.fast,
      curve: WMotion.easeOut,
      alignment: Alignment.bottomCenter,
      child: row == null
          ? const SizedBox(width: double.infinity)
          : Padding(padding: const EdgeInsets.only(bottom: 6), child: row.rise()),
    );
  }
}
