import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/pressable.dart';
import 'contact_models.dart';
import 'contacts_logic.dart';
import 'contacts_parts.dart';
import 'contacts_state.dart';
import 'kit.dart';
import 'people.dart';

/// Opens the sheet to add a guest ([entry] is null) or to edit a person.
///
/// A guest's whole card can be changed. For a team member only what the team
/// keeps can be changed: the phone number and the notes.
Future<void> showContactSheet(BuildContext context, {PersonEntry? entry}) =>
    showWSheet<void>(context, width: 440, builder: (_) => _ContactSheet(entry: entry));

/// Opens the sheet to make a group ([group] is null) or to rename one.
/// [withPerson] puts that person in the new group.
Future<void> showGroupSheet(BuildContext context, {ContactGroup? group, String? withPerson}) =>
    showWSheet<void>(context, width: 380, builder: (_) => _GroupSheet(group: group, withPerson: withPerson));

/// Opens the list of everyone, to tick who is in the group.
Future<void> showMembersSheet(BuildContext context, {required String groupId}) =>
    showWSheet<void>(context, width: 380, builder: (_) => _MembersSheet(groupId: groupId));

/// Asks first, then deletes the group. True when it was deleted.
Future<bool> deleteGroupWithConfirm(BuildContext context, WidgetRef ref, ContactGroup group) async {
  final ok = await confirmWSheet(
    context,
    title: 'Delete ${group.name}?',
    note: 'The group goes away for everyone. The people in it stay.',
    confirmLabel: 'Delete group',
    danger: true,
  );
  if (!ok || !context.mounted) return false;
  final repo = ref.read(contactsRepositoryProvider);
  if (ref.read(openGroupProvider) == group.id) ref.set(openGroupProvider, null);
  await repo.removeGroup(group.id);
  return true;
}

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({required this.title, this.note, required this.fields, required this.footer});
  final String title;
  final String? note;
  final List<Widget> fields;
  final Widget footer;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: t.title),
          if (note != null) ...[const SizedBox(height: 4), Text(note!, style: t.body.copyWith(color: t.t2))],
          const SizedBox(height: 14),
          ...fields,
          const SizedBox(height: 8),
          footer,
        ],
      ),
    );
  }
}

Widget _pair(Widget a, Widget b) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [Expanded(child: a), const SizedBox(width: 10), Expanded(child: b)],
    );

class _ContactSheet extends ConsumerStatefulWidget {
  const _ContactSheet({this.entry});
  final PersonEntry? entry;

  @override
  ConsumerState<_ContactSheet> createState() => _ContactSheetState();
}

class _ContactSheetState extends ConsumerState<_ContactSheet> {
  PersonEntry? get _e => widget.entry;
  bool get _teamMember => _e != null && !_e!.isGuest;

  late final _name = TextEditingController(text: _e?.person.name ?? '');
  late final _role = TextEditingController(text: _e?.person.role ?? '');
  late final _company = TextEditingController(text: _e?.contact?.company ?? '');
  late final _email = TextEditingController(text: _e?.person.email ?? '');
  late final _phone = TextEditingController(text: _e?.person.phone ?? '');
  late final _city = TextEditingController(text: _e?.person.city ?? '');
  late final _time = TextEditingController(
    text: _e?.person.utcOffsetMinutes == null ? '' : formatUtcOffset(_e!.person.utcOffsetMinutes!),
  );
  late final _notes = TextEditingController(text: _e?.notes ?? '');

  bool _timeWrong = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _name.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    for (final c in [_name, _role, _company, _email, _phone, _city, _time, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _canSave => _teamMember || _name.text.trim().isNotEmpty;

  Future<void> _save() async {
    if (!_canSave || _busy) return;
    final repo = ref.read(contactsRepositoryProvider);
    final e = _e;

    int? offset;
    if (!_teamMember && _time.text.trim().isNotEmpty) {
      offset = parseUtcOffset(_time.text);
      if (offset == null) {
        setState(() => _timeWrong = true);
        return;
      }
    }

    setState(() => _busy = true);
    if (e == null) {
      final c = await repo.addGuest(
        name: _name.text,
        role: _role.text,
        company: _company.text,
        email: _email.text,
        phone: _phone.text,
        city: _city.text,
        utcOffsetMinutes: offset,
        notes: _notes.text,
      );
      if (!mounted) return;
      ref.set(contactsTabProvider, 0);
      ref.set(openGroupProvider, null);
      ref.set(selectedPersonProvider, c.id);
    } else if (_teamMember) {
      // Only keep a phone number that differs from the server's.
      final server = (ref.read(teamPeopleProvider).value ?? const <Person>[]).firstWhereOrNull((p) => p.id == e.id)?.phone ?? '';
      final typed = _phone.text.trim();
      await repo.saveExtras(e.id, phone: typed == server.trim() ? '' : typed, notes: _notes.text);
    } else {
      await repo.saveGuest(
        e.contact!.copyWith(
          name: _name.text.trim(),
          role: _role.text.trim(),
          company: _company.text.trim(),
          email: _email.text.trim(),
          phone: _phone.text.trim(),
          city: _city.text.trim(),
          utcOffsetMinutes: offset,
          clearUtcOffset: offset == null,
          notes: _notes.text.trim(),
        ),
      );
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final e = _e;
    if (e == null) return;
    final ok = await confirmWSheet(
      context,
      title: 'Delete ${e.name}?',
      note: 'This removes the contact for everyone on the team, and takes them out of their groups.',
      confirmLabel: 'Delete contact',
      danger: true,
    );
    if (!ok || !mounted) return;
    await ref.read(contactsRepositoryProvider).removeGuest(e.id);
    if (!mounted) return;
    if (ref.read(selectedPersonProvider) == e.id) ref.set(selectedPersonProvider, null);
    Navigator.of(context).pop();
  }

  Widget _field(String label, TextEditingController c, {String? hint, bool autofocus = false}) => WLabeled(
        label: label,
        child: WField(controller: c, hint: hint, height: 32, radius: 9, autofocus: autofocus, onSubmitted: (_) => _save()),
      );

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final e = _e;
    final first = e?.person.firstName ?? '';

    return _SheetFrame(
      title: e == null ? 'Add a guest' : 'Edit ${e.name}',
      note: e == null
          ? 'Someone outside the team, like a client. The whole team sees this card.'
          : (_teamMember ? 'The team keeps the phone number and the notes. The rest comes from your sign-in server.' : null),
      fields: [
        if (_teamMember) ...[
          _field('Phone', _phone, hint: 'With country code', autofocus: true),
        ] else ...[
          _field('Name', _name, hint: 'Full name', autofocus: e == null),
          _pair(_field('What they do', _role, hint: 'Like Client or Writer'), _field('Works at', _company, hint: 'Company')),
          _pair(_field('Email', _email, hint: 'Email address'), _field('Phone', _phone, hint: 'With country code')),
          _pair(_field('City', _city, hint: 'Like Berlin'), _field('Hours ahead of UTC', _time, hint: 'Like +1 or -5')),
          if (_timeWrong)
            Padding(
              padding: const EdgeInsets.only(left: 2, bottom: 10),
              child: Text('Write the hours like +1, -5 or +5:30.', style: t.caption.copyWith(color: t.bad)),
            ),
        ],
        WLabeled(
          label: _teamMember ? 'Notes about $first' : 'Notes',
          child: NotesField(controller: _notes, hint: 'Anything the team should know'),
        ),
      ],
      footer: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: e != null && !_teamMember ? WButton(label: 'Delete', height: 30, danger: true, onTap: _delete) : const SizedBox(),
            ),
          ),
          WButton(label: 'Cancel', height: 30, onTap: () => Navigator.of(context).pop()),
          const SizedBox(width: 8),
          Gate(
            on: _canSave,
            hint: 'Add a name first',
            child: WButton(label: e == null ? 'Add guest' : 'Save', height: 30, primary: true, onTap: _save),
          ),
        ],
      ),
    );
  }
}

class _GroupSheet extends ConsumerStatefulWidget {
  const _GroupSheet({this.group, this.withPerson});
  final ContactGroup? group;
  final String? withPerson;

  @override
  ConsumerState<_GroupSheet> createState() => _GroupSheetState();
}

class _GroupSheetState extends ConsumerState<_GroupSheet> {
  late final _name = TextEditingController(text: widget.group?.name ?? '');
  late final _note = TextEditingController(text: widget.group?.note ?? '');
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _name.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    super.dispose();
  }

  bool _taken(List<ContactGroup> groups) => groupNameTaken(groups, _name.text, exceptId: widget.group?.id);

  Future<void> _save() async {
    final groups = ref.read(contactGroupsProvider).value ?? const <ContactGroup>[];
    if (_name.text.trim().isEmpty || _taken(groups) || _busy) return;
    setState(() => _busy = true);
    final repo = ref.read(contactsRepositoryProvider);
    final old = widget.group;
    if (old == null) {
      final person = widget.withPerson;
      final g = await repo.addGroup(_name.text, note: _note.text, memberIds: [?person]);
      if (person == null && mounted) {
        ref.set(contactsTabProvider, 1);
        ref.set(openGroupProvider, g.id);
      }
    } else {
      await repo.updateGroup(old.id, name: _name.text, note: _note.text);
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final groups = ref.watch(contactGroupsProvider).value ?? const <ContactGroup>[];
    final taken = _name.text.trim().isNotEmpty && _taken(groups);
    final ok = _name.text.trim().isNotEmpty && !taken;
    final old = widget.group;

    return _SheetFrame(
      title: old == null ? 'New group' : 'Rename group',
      note: old == null ? 'A group is a set of people, like a team or a project.' : null,
      fields: [
        WLabeled(
          label: 'Name',
          child: WField(controller: _name, hint: 'Like Design', height: 32, radius: 9, autofocus: true, onSubmitted: (_) => _save()),
        ),
        if (taken)
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 10),
            child: Text('There is already a group called ${_name.text.trim()}.', style: t.caption.copyWith(color: t.bad)),
          ),
        WLabeled(
          label: 'What it is for',
          child: WField(controller: _note, hint: 'One short line. You can leave it empty.', height: 32, radius: 9, onSubmitted: (_) => _save()),
        ),
      ],
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          WButton(label: 'Cancel', height: 30, onTap: () => Navigator.of(context).pop()),
          const SizedBox(width: 8),
          Gate(
            on: ok,
            hint: taken ? 'Pick another name' : 'Add a name first',
            child: WButton(label: old == null ? 'Create' : 'Save', height: 30, primary: true, onTap: _save),
          ),
        ],
      ),
    );
  }
}

class _MembersSheet extends ConsumerStatefulWidget {
  const _MembersSheet({required this.groupId});
  final String groupId;

  @override
  ConsumerState<_MembersSheet> createState() => _MembersSheetState();
}

class _MembersSheetState extends ConsumerState<_MembersSheet> {
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _search.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final group = (ref.watch(contactGroupsProvider).value ?? const <ContactGroup>[]).firstWhereOrNull((g) => g.id == widget.groupId);
    final people = searchPeople(ref.watch(contactPeopleProvider), _search.text);
    final repo = ref.read(contactsRepositoryProvider);

    return _SheetFrame(
      title: group == null ? 'People' : 'People in ${group.name}',
      note: 'Click a person to add them or take them out.',
      fields: [
        WField(
          controller: _search,
          hint: 'Search people',
          height: 30,
          radius: 9,
          autofocus: true,
          padding: const EdgeInsets.only(left: 8, right: 4),
          leading: Icon(LucideIcons.search, size: 14, color: t.t2),
        ),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 300),
          child: people.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 18),
                  child: Text('No one matches "${_search.text.trim()}".', textAlign: TextAlign.center, style: t.body.copyWith(color: t.t2)),
                )
              : ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [
                    for (final e in people)
                      _PickRow(
                        key: ValueKey(e.id),
                        entry: e,
                        picked: group?.has(e.id) ?? false,
                        onTap: group == null ? null : () => repo.setMember(group.id, e.id, !group.has(e.id)),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 10),
      ],
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [WButton(label: 'Done', height: 30, primary: true, onTap: () => Navigator.of(context).pop())],
      ),
    );
  }
}

class _PickRow extends StatelessWidget {
  const _PickRow({super.key, required this.entry, required this.picked, required this.onTap});
  final PersonEntry entry;
  final bool picked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final p = entry.person;
    return Pressable(
      onTap: onTap,
      radius: 8,
      selected: picked,
      label: p.name,
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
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
                  Text(p.role.isEmpty ? (entry.isGuest ? 'Guest' : 'Team member') : p.role, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                ],
              ),
            ),
            const SizedBox(width: 8),
            AnimatedScale(
              scale: picked ? 1 : 0,
              duration: const Duration(milliseconds: 220),
              curve: WMotion.spring,
              child: Icon(LucideIcons.check, size: 16, color: t.accentText),
            ),
          ],
        ),
      ),
    );
  }
}
