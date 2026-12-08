import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import 'contact_models.dart';
import 'contact_sheets.dart';
import 'contacts_logic.dart';
import 'contacts_parts.dart';
import 'contacts_state.dart';
import 'kit.dart';

/// The left column: search, the People and Groups switch, and the list.
class ContactsList extends ConsumerStatefulWidget {
  const ContactsList({super.key});

  @override
  ConsumerState<ContactsList> createState() => _ContactsListState();
}

class _ContactsListState extends ConsumerState<ContactsList> {
  late final TextEditingController _search = TextEditingController(text: ref.read(contactsSearchProvider));

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _openAdd(BuildContext anchor) {
    final invite = ref.read(contactsInviteProvider);
    showWMenu(
      context,
      anchor: globalRectOf(anchor),
      width: 250,
      items: [
        WMenuItem(label: 'Add a guest', icon: LucideIcons.userRoundPlus, onTap: () => showContactSheet(context)),
        WMenuItem(label: 'New group', icon: LucideIcons.users, onTap: () => showGroupSheet(context)),
        const WMenuItem.divider(),
        WMenuItem(
          label: 'Invite a teammate',
          icon: LucideIcons.send,
          onTap: invite,
          hint: 'Invites are not connected here yet',
        ),
      ],
    );
  }

  void _clear() {
    _search.clear();
    ref.set(contactsSearchProvider, '');
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final tab = ref.watch(contactsTabProvider);
    final query = ref.watch(contactsSearchProvider);
    final people = ref.watch(contactPeopleProvider);
    final groups = ref.watch(contactGroupsProvider).value ?? const <ContactGroup>[];
    final byId = {for (final e in people) e.id: e};
    final groupId = ref.watch(openGroupProvider);
    final openGroup = groups.any((g) => g.id == groupId) ? groupId : null;
    final current = openGroup == null ? currentPerson(people, ref.watch(selectedPersonProvider)) : null;
    final now = ref.watch(clockProvider)();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragBar(
          padding: const EdgeInsets.only(left: 20, right: 12),
          children: [
            Expanded(
              child: IgnorePointer(child: Text('Contacts', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title)),
            ),
            Builder(
              builder: (anchor) => WIconButton(icon: LucideIcons.plus, label: 'Add', onTap: () => _openAdd(anchor)),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: WField(
            controller: _search,
            hint: tab == 0 ? 'Search people' : 'Search groups',
            height: 28,
            radius: 9,
            padding: const EdgeInsets.only(left: 8, right: 4),
            leading: Icon(LucideIcons.search, size: 14, color: t.t2),
            onChanged: (v) => ref.set(contactsSearchProvider, v),
            trailing: [
              if (query.isNotEmpty) WIconButton(icon: LucideIcons.x, label: 'Clear search', size: 20, iconSize: 12, onTap: _clear),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Segmented(
            items: const ['People', 'Groups'],
            index: tab,
            onChanged: (i) => ref.set(contactsTabProvider, i),
          ),
        ),
        Expanded(
          child: tab == 0
              ? _People(
                  key: const ValueKey('people'),
                  people: searchPeople(people, query),
                  query: query,
                  selectedId: current?.id,
                  now: now,
                  onPick: (e) {
                    ref.set(openGroupProvider, null);
                    ref.set(selectedPersonProvider, e.id);
                  },
                )
              : _Groups(
                  key: const ValueKey('groups'),
                  groups: searchGroups(groups, query, byId),
                  byId: byId,
                  query: query,
                  selectedId: openGroup,
                  onPick: (g) => ref.set(openGroupProvider, g.id),
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(padding: const EdgeInsets.only(top: 2), child: Icon(LucideIcons.shield, size: 12, color: t.t2)),
              const SizedBox(width: 7),
              Expanded(child: Text('Guests only see chats they are in.', style: t.caption.copyWith(height: 1.4))),
            ],
          ),
        ),
      ],
    );
  }
}

class _People extends StatelessWidget {
  const _People({super.key, required this.people, required this.query, required this.selectedId, required this.now, required this.onPick});
  final List<PersonEntry> people;
  final String query;
  final String? selectedId;
  final DateTime now;
  final ValueChanged<PersonEntry> onPick;

  @override
  Widget build(BuildContext context) {
    if (people.isEmpty) return _Nothing(query.trim().isEmpty ? 'No people yet.' : 'No one matches "${query.trim()}".');
    final team = [
      for (final e in people)
        if (!e.isGuest) e,
    ];
    final guests = [
      for (final e in people)
        if (e.isGuest) e,
    ];
    var step = 0;
    Widget row(PersonEntry e) => KeyedSubtree(
          key: ValueKey(e.id),
          child: _PersonRow(entry: e, online: e.onlineAt(now), selected: e.id == selectedId, onTap: () => onPick(e)).rise(step++),
        );
    return ListView(
      padding: const EdgeInsets.only(bottom: 8),
      children: [
        if (team.isNotEmpty) ...[
          _ListHead('Team', team.length, top: 12),
          for (final e in team) row(e),
        ],
        if (guests.isNotEmpty) ...[
          _ListHead('Guests', guests.length, top: team.isEmpty ? 12 : 14),
          for (final e in guests) row(e),
        ],
      ],
    );
  }
}

class _Groups extends StatelessWidget {
  const _Groups({super.key, required this.groups, required this.byId, required this.query, required this.selectedId, required this.onPick});
  final List<ContactGroup> groups;
  final Map<String, PersonEntry> byId;
  final String query;
  final String? selectedId;
  final ValueChanged<ContactGroup> onPick;

  @override
  Widget build(BuildContext context) {
    if (groups.isEmpty) {
      return _Nothing(query.trim().isEmpty ? 'No groups yet. Make one with the plus button.' : 'No group matches "${query.trim()}".');
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 8),
      children: [
        _ListHead('Groups', groups.length, top: 12),
        for (var i = 0; i < groups.length; i++)
          KeyedSubtree(
            key: ValueKey(groups[i].id),
            child: _GroupRow(
              group: groups[i],
              line: groupLine(groups[i], byId),
              count: membersOf(groups[i], byId).length,
              selected: groups[i].id == selectedId,
              onTap: () => onPick(groups[i]),
            ).rise(i),
          ),
      ],
    );
  }
}

class _Nothing extends StatelessWidget {
  const _Nothing(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 28, 20, 0),
        child: Text(text, textAlign: TextAlign.center, style: t.body.copyWith(color: t.t2)),
      ),
    );
  }
}

class _ListHead extends StatelessWidget {
  const _ListHead(this.title, this.count, {required this.top});
  final String title;
  final int count;
  final double top;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, top, 20, 5),
      child: Row(
        children: [
          Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong)),
          Text('$count', style: t.small.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        ],
      ),
    );
  }
}

/// The shared look of a list row: 11px corners, blue when it is the open one.
class _Row extends StatelessWidget {
  const _Row({required this.selected, required this.onTap, required this.label, required this.builder});
  final bool selected;
  final VoidCallback onTap;
  final String label;
  final List<Widget> Function(Color main, Color sub) builder;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 1),
      child: Pressable(
        onTap: onTap,
        radius: 11,
        pressScale: .985,
        selected: selected,
        label: label,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: selected ? t.accent : (s.hovered ? t.f1 : Colors.transparent),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Row(children: builder(selected ? Colors.white : t.tx, selected ? const Color(0xD6FFFFFF) : t.t2)),
        ),
      ),
    );
  }
}

class _TwoLines extends StatelessWidget {
  const _TwoLines({required this.title, required this.sub, required this.main, required this.subColor});
  final String title;
  final String sub;
  final Color main;
  final Color subColor;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyStrong.copyWith(height: 1.3, color: main)),
        Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.small.copyWith(height: 1.3, color: subColor)),
      ],
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({required this.entry, required this.online, required this.selected, required this.onTap});
  final PersonEntry entry;
  final bool online;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final p = entry.person;
    return _Row(
      selected: selected,
      onTap: onTap,
      label: p.name,
      builder: (main, sub) => [
        DotAvatar(name: p.name, color: p.color, online: online, onAccent: selected),
        const SizedBox(width: 10),
        Expanded(
          child: _TwoLines(title: p.name, sub: p.role.isEmpty ? (entry.isGuest ? 'Guest' : 'Team member') : p.role, main: main, subColor: sub),
        ),
        if (entry.isMe) ...[const SizedBox(width: 8), Text('You', style: t.caption.copyWith(color: sub))],
      ],
    );
  }
}

class _GroupRow extends StatelessWidget {
  const _GroupRow({required this.group, required this.line, required this.count, required this.selected, required this.onTap});
  final ContactGroup group;
  final String line;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return _Row(
      selected: selected,
      onTap: onTap,
      label: group.name,
      builder: (main, sub) => [
        GlyphTile(icon: LucideIcons.users, size: 32, iconSize: 16, onAccent: selected),
        const SizedBox(width: 10),
        Expanded(child: _TwoLines(title: group.name, sub: line, main: main, subColor: sub)),
        const SizedBox(width: 8),
        Text('$count', style: t.caption.copyWith(color: sub)),
      ],
    );
  }
}
