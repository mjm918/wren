import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../data/models.dart';
import '../platform/platform_info.dart' as os;
import '../features/meetings/meetings_state.dart';
import '../state/app_state.dart';
import '../theme/tokens.dart';
import '../updates/update_views.dart';
import '../widgets/avatar.dart';
import '../widgets/motion.dart';
import '../widgets/pressable.dart';
import '../widgets/surfaces.dart';

/// Draws stand-in traffic lights. Only for screenshots and for systems that
/// do not draw their own inside the window.
final fakeTrafficLightsProvider = value<bool>(false);

class Sidebar extends ConsumerWidget {
  const Sidebar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final section = ref.watch(sectionProvider);
    final me = ref.watch(chatRepositoryProvider).me;
    final chats = ref.watch(chatsProvider).value ?? const [];
    final unread = chats.fold<int>(0, (a, c) => a + c.unread);
    final pinnedIds = ref.watch(pinnedChatIdsProvider);
    final pinned = [
      for (final c in chats)
        if (pinnedIds.contains(c.id)) c,
    ];
    final inCall = ref.watch(activeCallProvider) != null;
    final fakeLights = ref.watch(fakeTrafficLightsProvider);

    return Padding(
      padding: const EdgeInsets.all(8),
      child: SizedBox(
        width: 220,
        child: GlassPanel(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Room for the window buttons. Dragging here moves the window.
              DragToMoveArea(
                child: SizedBox(
                  height: Platform.isMacOS || fakeLights ? 40 : 12,
                  child: fakeLights ? const _FakeLights() : null,
                ),
              ),
              _WorkspaceRow(team: me.team),
              const SizedBox(height: 6),
              _SearchButton(onTap: () => ref.set(paletteOpenProvider, true)),
              const SizedBox(height: 10),
              for (final s in Section.values)
                SidebarRow(
                  icon: s.icon,
                  label: s.label,
                  selected: s == section,
                  onTap: () => ref.set(sectionProvider, s),
                  trailing: switch (s) {
                    Section.messenger when unread > 0 => _Count('$unread'),
                    Section.meetings when inCall => const LiveDot(),
                    _ => null,
                  },
                ),
              if (pinned.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 18, 8, 6),
                  child: Text('Pinned', style: t.captionStrong),
                ),
              for (final c in pinned)
                SidebarRow(
                  icon: c.kind == ChatKind.channel ? LucideIcons.hash : LucideIcons.messageCircle,
                  label: c.name,
                  quiet: true,
                  onTap: () {
                    ref.set(sectionProvider, Section.messenger);
                    ref.set(selectedChatProvider, c.id);
                  },
                ),
              const Spacer(),
              const UpdateSidebarRow(),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                child: Row(
                  children: [
                    Icon(LucideIcons.lock, size: 12, color: t.t2),
                    const SizedBox(width: 7),
                    Flexible(child: Text('Encrypted end to end', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption)),
                  ],
                ),
              ),
              _UserRow(name: me.name),
            ],
          ),
        ),
      ),
    );
  }
}

class _FakeLights extends StatelessWidget {
  const _FakeLights();

  @override
  Widget build(BuildContext context) {
    Widget dot(Color c) => Container(
          width: 12,
          height: 12,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: const Color(0x33000000), width: .5)),
        );
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Row(children: [dot(const Color(0xFFFF5F57)), dot(const Color(0xFFFEBC2E)), dot(const Color(0xFF28C840))]),
    );
  }
}

class SidebarRow extends StatelessWidget {
  const SidebarRow({super.key, required this.icon, required this.label, this.selected = false, this.quiet = false, this.onTap, this.trailing});

  final IconData icon;
  final String label;
  final bool selected, quiet;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 8,
      selected: selected,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: selected ? t.f2 : (s.hovered ? t.f1 : Colors.transparent),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: quiet ? t.t2 : t.accentText),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                // Same weight when selected: only the row fill changes.
                style: t.body.copyWith(height: 1.2),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

class _Count extends StatelessWidget {
  const _Count(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(text, style: context.wt.small.copyWith(fontFeatures: const [FontFeature.tabularFigures()]));
}

class _WorkspaceRow extends StatelessWidget {
  const _WorkspaceRow({required this.team});
  final String team;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: () {},
      radius: 8,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(color: s.hovered ? t.f1 : Colors.transparent, borderRadius: BorderRadius.circular(8)),
        child: Row(
          children: [
            Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(7),
                gradient: const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF4A4A50), Color(0xFF2C2C30)]),
                border: Border.all(color: const Color(0x66000000), width: .5),
              ),
              child: Text(
                team.isEmpty ? 'W' : team.characters.first.toUpperCase(),
                style: const TextStyle(fontSize: 12, height: 1, fontWeight: FontWeight.w700, color: Colors.white),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(team.isEmpty ? 'Wren' : team, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong.copyWith(height: 1.2))),
            Icon(LucideIcons.chevronsUpDown, size: 13, color: t.t3),
          ],
        ),
      ),
    );
  }
}

class _SearchButton extends StatelessWidget {
  const _SearchButton({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 9,
      label: 'Search or ask AI',
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: s.hovered ? t.f2 : t.f1,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: t.line2, width: .5),
        ),
        child: Row(
          children: [
            Icon(LucideIcons.search, size: 14, color: t.t2),
            const SizedBox(width: 7),
            Expanded(child: Text('Search or ask AI', style: t.body.copyWith(color: t.t3, height: 1.2))),
            Text(os.shortcutLabel('K'), style: t.caption),
          ],
        ),
      ),
    );
  }
}

class _UserRow extends ConsumerWidget {
  const _UserRow({required this.name});
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    return Pressable(
      onTap: () => ref.set(settingsOpenProvider, true),
      label: 'Settings',
      radius: 8,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(color: s.hovered ? t.f1 : Colors.transparent, borderRadius: BorderRadius.circular(8)),
        child: Row(
          children: [
            Avatar(name: name, color: avatarColors[3]),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong.copyWith(height: 1.25)),
                  Text('Active', style: t.caption),
                ],
              ),
            ),
            Icon(LucideIcons.slidersHorizontal, size: 16, color: t.t2),
          ],
        ),
      ),
    );
  }
}

/// Live dot shown on the Meetings row while a meeting is running.
class LiveDot extends StatelessWidget {
  const LiveDot({super.key});
  @override
  Widget build(BuildContext context) => const PulseDot();
}
