import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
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
import 'people.dart';

/// One person: the top bar, the big face, the round buttons and the cards.
class PersonPage extends ConsumerWidget {
  const PersonPage({super.key, required this.entry, required this.people, required this.groups, required this.aiOpen, required this.onToggleAi});

  final PersonEntry entry;

  /// Everyone, in list order. Used by the arrows and "3 of 8".
  final List<PersonEntry> people;
  final List<ContactGroup> groups;
  final bool aiOpen;
  final VoidCallback onToggleAi;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final at = people.indexWhere((e) => e.id == entry.id);
    void go(int by) => ref.set(selectedPersonProvider, people[(at + by) % people.length].id);
    final canMove = at >= 0 && people.length > 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragBar(
          padding: const EdgeInsets.only(left: 14, right: 12),
          children: [
            WIconButton(icon: LucideIcons.chevronLeft, label: 'Previous person', onTap: canMove ? () => go(-1) : null),
            const SizedBox(width: 4),
            WIconButton(icon: LucideIcons.chevronRight, label: 'Next person', onTap: canMove ? () => go(1) : null),
            Expanded(
              child: IgnorePointer(
                child: Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: Text(at < 0 ? '' : '${at + 1} of ${people.length}', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                ),
              ),
            ),
            StarButton(
              subject: entry.id,
              on: entry.favourite,
              onTap: () => ref.read(contactsRepositoryProvider).setFavourite(entry.id, !entry.favourite),
            ),
            const SizedBox(width: 8),
            WButton(label: 'Edit', onTap: () => showContactSheet(context, entry: entry)),
            const SizedBox(width: 8),
            WButton(label: 'Ask AI', icon: LucideIcons.sparkle, primary: aiOpen, onTap: onToggleAi),
          ],
        ),
        Expanded(
          child: _PersonBody(key: ValueKey(entry.id), entry: entry, people: people, groups: groups),
        ),
      ],
    );
  }
}

class _PersonBody extends ConsumerStatefulWidget {
  const _PersonBody({super.key, required this.entry, required this.people, required this.groups});
  final PersonEntry entry;
  final List<PersonEntry> people;
  final List<ContactGroup> groups;

  @override
  ConsumerState<_PersonBody> createState() => _PersonBodyState();
}

class _PersonBodyState extends ConsumerState<_PersonBody> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Keeps "11:42 in Tokyo" and "Seen 5 min ago" up to date.
    _tick = Timer.periodic(const Duration(seconds: 20), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _open(String personId) {
    ref.set(openGroupProvider, null);
    ref.set(selectedPersonProvider, personId);
  }

  void _openGroup(String groupId) {
    ref.set(contactsTabProvider, 1);
    ref.set(openGroupProvider, groupId);
  }

  void _changeGroups(BuildContext anchor) {
    final repo = ref.read(contactsRepositoryProvider);
    final id = widget.entry.id;
    showWMenu(
      context,
      anchor: globalRectOf(anchor),
      alignRight: true,
      items: [
        for (final g in widget.groups) WMenuItem(label: g.name, checked: g.has(id), onTap: () => repo.setMember(g.id, id, !g.has(id))),
        if (widget.groups.isNotEmpty) const WMenuItem.divider(),
        WMenuItem(label: 'New group', onTap: () => showGroupSheet(context, withPerson: id)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final e = widget.entry;
    final p = e.person;
    final now = ref.watch(clockProvider)();
    final online = e.onlineAt(now);
    final line = roleAndTime(p, now);
    final mine = groupsOf(e.id, widget.groups);

    // A guest is a card the team keeps, not someone on the chat server.
    final message = p.isGuest ? null : ref.watch(contactsMessageProvider);
    final call = p.isGuest ? null : ref.watch(contactsCallProvider);
    final video = p.isGuest ? null : ref.watch(contactsVideoProvider);
    final mail = ref.watch(contactsMailProvider);
    final hasEmail = p.email.trim().isNotEmpty;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 18, 28, 20),
      child: Center(
        child: Column(
          children: [
            Column(
              children: [
                DecoratedBox(
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [BoxShadow(color: Color(0x33000000), blurRadius: 26, offset: Offset(0, 10))],
                  ),
                  child: Avatar(name: p.name, color: p.color, size: 96),
                ).pop(origin: Alignment.center),
                const SizedBox(height: 12),
                Text(
                  p.name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 22, height: 1.4, fontWeight: FontWeight.w700, color: t.tx, letterSpacing: sfTracking(22) - .3),
                ),
                const SizedBox(height: 1),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (online) ...[Semantics(label: 'Online', child: const PulseDot()), const SizedBox(width: 7)],
                    Flexible(
                      child: Text(
                        line.isEmpty ? (e.isGuest ? 'Guest' : 'Team member') : line,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.body.copyWith(color: t.t2),
                      ),
                    ),
                  ],
                ),
              ],
            ).rise(),
            const SizedBox(height: 20),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Gate(
                  on: message != null,
                  hint: 'Chats are not connected here yet',
                  child: ActionCircle(icon: LucideIcons.messageCircle, label: 'Message', onTap: () => message?.call(p)),
                ),
                const SizedBox(width: 10),
                Gate(
                  on: call != null,
                  hint: 'Calls are not connected here yet',
                  child: ActionCircle(icon: LucideIcons.phone, label: 'Call', onTap: () => call?.call(p)),
                ),
                const SizedBox(width: 10),
                Gate(
                  on: video != null,
                  hint: 'Video calls are not connected here yet',
                  child: ActionCircle(icon: LucideIcons.video, label: 'Video', onTap: () => video?.call(p)),
                ),
                const SizedBox(width: 10),
                Gate(
                  on: mail != null && hasEmail,
                  hint: hasEmail ? 'Email is not connected here yet' : 'No email address for ${p.firstName}',
                  child: ActionCircle(icon: LucideIcons.mail, label: 'Mail', onTap: () => mail?.call(p)),
                ),
              ],
            ).rise(2),
            const SizedBox(height: 26),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _details(context, e, mail).rise(4),
                  const SectionHead('Devices', aside: 'Chats are locked to these devices').rise(6),
                  _devices(context, e, now).rise(7),
                  const SectionHead('Access').rise(8),
                  _access(context, e, mine).rise(9),
                  if (e.notes.trim().isNotEmpty) ...[
                    const SectionHead('Notes', aside: 'Kept by the team').rise(10),
                    WCard(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 11),
                      child: Text(e.notes.trim(), style: t.body),
                    ).rise(11),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _details(BuildContext context, PersonEntry e, void Function(Person)? mail) {
    final t = context.wt;
    final p = e.person;
    final email = p.email.trim();
    final boss = widget.people.firstWhereOrNull((x) => x.id == p.managerId);
    Widget plain(String text, {Color? color}) =>
        Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(color: color ?? t.tx));

    return RowsCard(
      padding: const EdgeInsets.only(left: 14, right: 8),
      rows: [
        LabelRow(
          label: 'Work email',
          child: email.isEmpty
              ? plain('Not added', color: t.t3)
              : Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _EmailLink(email: email, onTap: mail == null ? null : () => mail(p)),
                      ),
                    ),
                    _CopyButton(text: email),
                  ],
                ),
        ),
        LabelRow(
          label: 'Phone',
          child: p.phone.trim().isEmpty
              ? plain('Not added', color: t.t3)
              : Text(
                  p.phone.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.body.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                ),
        ),
        LabelRow(label: 'Team', child: e.teamLine.trim().isEmpty ? plain('Not set', color: t.t3) : plain(e.teamLine)),
        LabelRow(
          label: e.isGuest ? 'Invited by' : 'Manager',
          child: boss != null
              ? Align(
                  alignment: Alignment.centerLeft,
                  child: Transform.translate(
                    offset: const Offset(-4, 0),
                    child: _PersonLink(person: boss.person, onTap: () => _open(boss.id)),
                  ),
                )
              : plain(
                  p.access == Access.owner ? 'No one. ${p.firstName} owns this team.' : (e.isGuest ? 'Not known' : 'Not set'),
                  color: t.t2,
                ),
        ),
        LabelRow(label: 'Joined', child: p.joined == null ? plain('Not known', color: t.t3) : plain(monthYear(p.joined!))),
      ],
    );
  }

  Widget _devices(BuildContext context, PersonEntry e, DateTime now) {
    final t = context.wt;
    final verify = ref.watch(contactsVerifyDeviceProvider);
    return RowsCard(
      padding: const EdgeInsets.only(left: 10, right: 14),
      rows: [
        for (final d in e.devices)
          _DeviceRow(key: ValueKey(d.id), device: d, now: now, onVerify: verify == null ? null : () => verify(e.person, d)),
        if (e.devices.isEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                child: Text('No devices yet. ${e.person.firstName} has not signed in.', style: t.body.copyWith(color: t.t2)),
              ),
            ),
          ),
      ],
    );
  }

  Widget _access(BuildContext context, PersonEntry e, List<ContactGroup> mine) {
    final t = context.wt;
    final a = e.person.access;
    return RowsCard(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      rows: [
        LabelRow(
          label: 'Role',
          child: Row(
            children: [
              Text(a.label, style: t.body.copyWith(fontWeight: FontWeight.w500)),
              const SizedBox(width: 10),
              Expanded(child: Text(a.can, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.right, style: t.caption)),
            ],
          ),
        ),
        LabelRow(
          label: 'Groups',
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: mine.isEmpty
                      ? Text('Not in a group yet', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(color: t.t2))
                      : Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [for (final g in mine) FlexToken(label: g.name, semanticLabel: 'Open group ${g.name}', onTap: () => _openGroup(g.id))],
                        ),
                ),
              ),
              Transform.translate(
                offset: const Offset(6, 0),
                child: Builder(
                  builder: (anchor) => WIconButton(
                    icon: LucideIcons.plus,
                    label: 'Change groups',
                    size: 24,
                    iconSize: 14,
                    onTap: () => _changeGroups(anchor),
                  ),
                ),
              ),
            ],
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 34),
          child: Row(
            children: [
              Icon(LucideIcons.shieldCheck, size: 13, color: t.t2),
              const SizedBox(width: 7),
              Expanded(
                child: Text("The role is managed by your team's sign-in server", maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The email address. A link when the Email part is connected.
class _EmailLink extends StatelessWidget {
  const _EmailLink({required this.email, required this.onTap});
  final String email;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final text = Text(email, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(color: t.accentText));
    if (onTap == null) {
      return Tooltip(message: 'Email is not connected here yet', waitDuration: const Duration(milliseconds: 300), child: text);
    }
    return Pressable(
      onTap: onTap,
      radius: 4,
      label: 'Write to $email',
      builder: (context, s) => Text(
        email,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: t.body.copyWith(
          color: t.accentText,
          decoration: s.hovered ? TextDecoration.underline : TextDecoration.none,
          decorationColor: t.accentText,
        ),
      ),
    );
  }
}

/// Copies [text]. Shows a green tick for a moment after.
class _CopyButton extends StatefulWidget {
  const _CopyButton({required this.text});
  final String text;

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _copied = false;
  Timer? _back;

  @override
  void dispose() {
    _back?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _copied = true);
    _back?.cancel();
    _back = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final label = _copied ? 'Copied' : 'Copy email';
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 600),
      child: Pressable(
        onTap: _copy,
        pressScale: .92,
        label: label,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          width: 28,
          height: 28,
          decoration: BoxDecoration(color: s.hovered ? t.f2 : Colors.transparent, borderRadius: BorderRadius.circular(7)),
          child: _copied
              ? Icon(LucideIcons.check, key: const ValueKey('done'), size: 16, color: t.ok).pop(origin: Alignment.center)
              : Icon(LucideIcons.copy, key: const ValueKey('copy'), size: 16, color: s.hovered ? t.tx : t.t2),
        ),
      ),
    );
  }
}

/// A small face and a name that opens that person, like the manager line.
class _PersonLink extends StatelessWidget {
  const _PersonLink({required this.person, required this.onTap});
  final Person person;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 7,
      label: 'Open ${person.name}',
      builder: (context, s) => AnimatedContainer(
        duration: WMotion.fast,
        height: 26,
        padding: const EdgeInsets.only(left: 4, right: 8),
        decoration: BoxDecoration(
          color: s.pressed ? t.f3 : (s.hovered ? t.f2 : Colors.transparent),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Avatar(name: person.name, color: person.color, size: 20),
            const SizedBox(width: 7),
            Flexible(child: Text(person.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body)),
          ],
        ),
      ),
    );
  }
}

class _DeviceRow extends StatefulWidget {
  const _DeviceRow({super.key, required this.device, required this.now, required this.onVerify});
  final Device device;
  final DateTime now;

  /// Checks the device's keys. Null while that part is not connected.
  final Future<void> Function()? onVerify;

  @override
  State<_DeviceRow> createState() => _DeviceRowState();
}

class _DeviceRowState extends State<_DeviceRow> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _verify() async {
    final run = widget.onVerify;
    if (run == null || _busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    var failed = false;
    try {
      await run();
    } catch (_) {
      failed = true;
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _failed = failed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final d = widget.device;
    final small = TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w500, letterSpacing: sfTracking(12));

    final Widget state;
    if (d.verified) {
      state = Row(
        key: const ValueKey('ok'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.check, size: 14, color: t.ok),
          const SizedBox(width: 5),
          Text('Verified', style: small.copyWith(color: t.ok)),
        ],
      ).pop(origin: Alignment.center);
    } else if (_busy) {
      state = ShimmerText('Checking keys…', key: const ValueKey('busy'), style: small);
    } else {
      state = Gate(
        key: const ValueKey('ask'),
        on: widget.onVerify != null,
        hint: 'Checking devices is not connected here yet',
        child: WButton(label: 'Verify', onTap: _verify),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Row(
        children: [
          GlyphTile(icon: d.kind == DeviceKind.phone ? LucideIcons.smartphone : LucideIcons.laptop, size: 34, iconSize: 16),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.body.copyWith(fontWeight: FontWeight.w500, height: 1.3)),
                Text(
                  _failed && !d.verified ? 'Could not check. Try again.' : d.seenLabel(widget.now),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.caption.copyWith(height: 1.3, color: _failed && !d.verified ? t.bad : t.t2),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          state,
        ],
      ),
    );
  }
}
