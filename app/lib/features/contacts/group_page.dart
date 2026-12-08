import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import 'contact_models.dart';
import 'contact_sheets.dart';
import 'contacts_logic.dart';
import 'contacts_parts.dart';
import 'contacts_state.dart';
import 'kit.dart';

/// One group: its name, who is in it, and the buttons to change both.
class GroupPage extends ConsumerWidget {
  const GroupPage({super.key, required this.group, required this.groups, required this.people, required this.aiOpen, required this.onToggleAi});

  final ContactGroup group;

  /// Every group, in list order. Used by the arrows and "2 of 10".
  final List<ContactGroup> groups;
  final List<PersonEntry> people;
  final bool aiOpen;
  final VoidCallback onToggleAi;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final at = groups.indexWhere((g) => g.id == group.id);
    void go(int by) => ref.set(openGroupProvider, groups[(at + by) % groups.length].id);
    final canMove = at >= 0 && groups.length > 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragBar(
          padding: const EdgeInsets.only(left: 14, right: 12),
          children: [
            WIconButton(icon: LucideIcons.chevronLeft, label: 'Previous group', onTap: canMove ? () => go(-1) : null),
            const SizedBox(width: 4),
            WIconButton(icon: LucideIcons.chevronRight, label: 'Next group', onTap: canMove ? () => go(1) : null),
            Expanded(
              child: IgnorePointer(
                child: Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: Text(at < 0 ? '' : '${at + 1} of ${groups.length}', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                ),
              ),
            ),
            WIconButton(icon: LucideIcons.trash2, label: 'Delete group', onTap: () => deleteGroupWithConfirm(context, ref, group)),
            const SizedBox(width: 8),
            WButton(label: 'Rename', onTap: () => showGroupSheet(context, group: group)),
            const SizedBox(width: 8),
            WButton(label: 'Ask AI', icon: LucideIcons.sparkle, primary: aiOpen, onTap: onToggleAi),
          ],
        ),
        Expanded(
          child: _GroupBody(key: ValueKey(group.id), group: group, people: people),
        ),
      ],
    );
  }
}

class _GroupBody extends ConsumerWidget {
  const _GroupBody({super.key, required this.group, required this.people});
  final ContactGroup group;
  final List<PersonEntry> people;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final byId = {for (final e in people) e.id: e};
    final members = membersOf(group, byId);
    final messageMany = ref.watch(contactsMessageManyProvider);
    final repo = ref.read(contactsRepositoryProvider);
    final note = group.note.trim();

    void open(PersonEntry e) {
      ref.set(contactsTabProvider, 0);
      ref.set(openGroupProvider, null);
      ref.set(selectedPersonProvider, e.id);
    }

    void addPeople() => showMembersSheet(context, groupId: group.id);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 18, 28, 20),
      child: Center(
        child: Column(
          children: [
            Column(
              children: [
                Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(color: t.f2, borderRadius: BorderRadius.circular(26)),
                  child: Icon(LucideIcons.users, size: 40, color: t.t2),
                ).pop(origin: Alignment.center),
                const SizedBox(height: 12),
                Text(
                  group.name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 22, height: 1.4, fontWeight: FontWeight.w700, color: t.tx, letterSpacing: sfTracking(22) - .3),
                ),
                const SizedBox(height: 1),
                Text(
                  [peopleCount(members.length), if (note.isNotEmpty) note].join(' · '),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.body.copyWith(color: t.t2),
                ),
              ],
            ).rise(),
            const SizedBox(height: 20),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Gate(
                  on: messageMany != null && members.isNotEmpty,
                  hint: members.isEmpty ? 'No one in this group yet' : 'Chats are not connected here yet',
                  child: ActionCircle(
                    icon: LucideIcons.messageCircle,
                    label: 'Message',
                    onTap: () => messageMany?.call([for (final e in members) e.person], group),
                  ),
                ),
                const SizedBox(width: 10),
                ActionCircle(icon: LucideIcons.userRoundPlus, label: 'Add people', onTap: addPeople),
              ],
            ).rise(2),
            const SizedBox(height: 26),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RowsCard(
                    padding: const EdgeInsets.only(left: 6, right: 8),
                    rows: [
                      for (final e in members)
                        _MemberRow(
                          key: ValueKey(e.id),
                          entry: e,
                          groupName: group.name,
                          onOpen: () => open(e),
                          onRemove: () => repo.removeMember(group.id, e.id),
                        ),
                      if (members.isEmpty)
                        ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 52),
                          child: Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text('No one here yet.', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(color: t.t2)),
                                ),
                                WButton(label: 'Add people', onTap: addPeople),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ).rise(4),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                    child: Text(
                      'A group is a list the team keeps. Taking someone out does not remove them from the team.',
                      style: t.caption.copyWith(height: 1.4),
                    ),
                  ).rise(6),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MemberRow extends StatelessWidget {
  const _MemberRow({super.key, required this.entry, required this.groupName, required this.onOpen, required this.onRemove});
  final PersonEntry entry;
  final String groupName;
  final VoidCallback onOpen;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final p = entry.person;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          Expanded(
            child: Pressable(
              onTap: onOpen,
              radius: 8,
              label: 'Open ${p.name}',
              builder: (context, s) => AnimatedContainer(
                duration: WMotion.fast,
                margin: const EdgeInsets.symmetric(vertical: 4),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(color: s.hovered ? t.f1 : Colors.transparent, borderRadius: BorderRadius.circular(8)),
                child: Row(
                  children: [
                    Avatar(name: p.name, color: p.color),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(fontWeight: FontWeight.w500, height: 1.3)),
                          Text(
                            p.role.isEmpty ? (entry.isGuest ? 'Guest' : 'Team member') : p.role,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.caption.copyWith(height: 1.3),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          WIconButton(icon: LucideIcons.x, label: 'Take ${p.firstName} out of $groupName', size: 26, iconSize: 14, onTap: onRemove),
        ],
      ),
    );
  }
}
