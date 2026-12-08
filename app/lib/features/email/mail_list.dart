import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/avatar.dart';
import '../../widgets/controls.dart';
import '../../widgets/motion.dart';
import '../../widgets/pressable.dart';
import '../../widgets/surfaces.dart';
import 'mail_actions.dart';
import 'mail_models.dart';
import 'mail_state.dart';

/// The left column: which mailbox, the tabs, and the mail in it.
class MailList extends ConsumerWidget {
  const MailList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.wt;
    final v = ref.watch(mailViewProvider);
    final folder = v.folder;
    final tab = ref.watch(mailTabProvider);
    final searchOpen = ref.watch(mailSearchOpenProvider);
    final menuOpen = ref.watch(mailMenuOpenProvider);
    final filter = ref.watch(mailFilterProvider);
    final query = ref.watch(mailQueryProvider);
    final now = ref.watch(clockProvider)();
    final unread = folder?.unread ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DragToMoveArea(
          child: SizedBox(
            height: 52,
            child: Padding(
              padding: const EdgeInsets.only(left: 14, right: 12),
              child: Row(
                children: [
                  // The name and the count stay together on the left; the buttons sit on the right.
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Pressable(
                            onTap: () => ref.set(mailMenuOpenProvider, !menuOpen),
                            label: 'Mailbox: ${folder?.name ?? ''}',
                            builder: (context, s) => AnimatedContainer(
                              duration: WMotion.fast,
                              height: 28,
                              padding: const EdgeInsets.only(left: 6, right: 5),
                              decoration: BoxDecoration(
                                color: s.pressed ? t.f3 : (s.hovered || menuOpen ? t.f2 : Colors.transparent),
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(folder?.name ?? 'Email', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title),
                                  ),
                                  const SizedBox(width: 5),
                                  AnimatedRotation(
                                    turns: menuOpen ? .5 : 0,
                                    duration: const Duration(milliseconds: 220),
                                    curve: WMotion.easeOut,
                                    child: Icon(LucideIcons.chevronDown, size: 13, color: t.t2),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(unread > 0 ? '$unread unread' : '', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.caption),
                        ),
                      ],
                    ),
                  ),
                  WIconButton(
                    icon: LucideIcons.listFilter,
                    label: 'Search and filter',
                    active: searchOpen || filter != MailFilter.all || query.isNotEmpty,
                    onTap: () {
                      if (searchOpen) {
                        ref.set(mailQueryProvider, '');
                        ref.set(mailFilterProvider, MailFilter.all);
                      }
                      ref.set(mailSearchOpenProvider, !searchOpen);
                    },
                  ),
                  WIconButton(icon: LucideIcons.squarePen, label: 'New email', onTap: () => mailCompose(ref)),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 260),
          curve: WMotion.easeOut,
          alignment: Alignment.topCenter,
          child: searchOpen ? const _SearchRow() : const SizedBox(width: double.infinity),
        ),
        if (v.isInbox) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Segmented(items: const ['Important', 'Team', 'Other'], index: tab, onChanged: (i) => ref.set(mailTabProvider, i)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 9, 20, 8),
            child: Row(
              children: [
                Icon(LucideIcons.arrowDownWideNarrow, size: 12, color: t.t2),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Newest first',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption,
                  ),
                ),
              ],
            ),
          ),
        ] else
          const SizedBox(height: 2),
        Expanded(
          child: v.shown.isEmpty
              ? _Empty(text: _emptyText(v, tab, filter, query))
              : ListView.builder(
                  key: ValueKey('${folder?.accountId}/${folder?.id}/$tab'),
                  padding: const EdgeInsets.only(bottom: 8),
                  itemCount: v.shown.length,
                  itemBuilder: (context, i) {
                    final th = v.shown[i];
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: MailRow(
                        key: ValueKey(th.id),
                        thread: th,
                        now: now,
                        selected: th.id == v.thread?.id,
                        onTap: () {
                          // The keys (Delete, Cmd+N) go to the list again, not to a text box.
                          FocusScope.of(context).requestScopeFocus();
                          mailOpen(ref, th);
                        },
                      ).rise(i < 12 ? i : 0),
                    );
                  },
                ),
        ),
      ],
    );
  }

  String _emptyText(MailView v, int tab, MailFilter filter, String query) {
    if (!v.threadsLoaded && v.threads.isEmpty) return '';
    if (query.isNotEmpty) return 'Nothing found for "$query".';
    if (filter == MailFilter.unread) return 'You have read everything here.';
    if (filter == MailFilter.flagged) return 'No flagged mail here.';
    if (v.isInbox && v.threads.isNotEmpty) {
      return switch (tab) {
        1 => 'No mail from your team.',
        2 => 'No other mail.',
        _ => 'Nothing important right now.',
      };
    }
    return 'No mail here.';
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: t.body.copyWith(color: t.t2),
        ),
      ),
    );
  }
}

class _SearchRow extends ConsumerStatefulWidget {
  const _SearchRow();
  @override
  ConsumerState<_SearchRow> createState() => _SearchRowState();
}

class _SearchRowState extends ConsumerState<_SearchRow> {
  late final _text = TextEditingController(text: ref.read(mailQueryProvider));
  Timer? _wait;

  @override
  void dispose() {
    _wait?.cancel();
    _text.dispose();
    super.dispose();
  }

  // A short wait, so a real mail server is not asked on every key.
  void _typed(String s) {
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 220), () => ref.set(mailQueryProvider, s.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final filter = ref.watch(mailFilterProvider);
    void pick(MailFilter f) => ref.set(mailFilterProvider, filter == f ? MailFilter.all : f);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Row(
        children: [
          Expanded(
            child: WField(
              controller: _text,
              autofocus: true,
              height: 28,
              radius: 8,
              hint: 'Search',
              leading: Icon(LucideIcons.search, size: 14, color: t.t2),
              padding: const EdgeInsets.only(left: 8, right: 8),
              onChanged: _typed,
            ),
          ),
          const SizedBox(width: 6),
          MailToggle(label: 'Unread', selected: filter == MailFilter.unread, onTap: () => pick(MailFilter.unread)),
          const SizedBox(width: 6),
          MailToggle(label: 'Flagged', selected: filter == MailFilter.flagged, onTap: () => pick(MailFilter.flagged)),
        ],
      ).animate().fadeIn(duration: const Duration(milliseconds: 200)),
    );
  }
}

class MailRow extends StatelessWidget {
  const MailRow({super.key, required this.thread, required this.selected, required this.onTap, required this.now});

  final MailThread thread;
  final bool selected;
  final VoidCallback onTap;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final th = thread;
    final fg = selected ? Colors.white : t.tx;
    final fg2 = selected ? const Color(0xD6FFFFFF) : t.t2;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Pressable(
        onTap: onTap,
        radius: 11,
        selected: selected,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          padding: const EdgeInsets.fromLTRB(20, 9, 10, 9),
          decoration: BoxDecoration(color: selected ? t.accent : (s.hovered ? t.f1 : Colors.transparent), borderRadius: BorderRadius.circular(11)),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (th.unread && !selected)
                Positioned(
                  left: -13,
                  top: 9,
                  child: Semantics(
                    label: 'Unread',
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(color: t.accent, shape: BoxShape.circle),
                    ),
                  ).pop(origin: Alignment.center),
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Avatar(name: th.from.label, size: 32, color: th.fromTeam ? null : avatarNeutral),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                th.from.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.bodyStrong.copyWith(color: fg),
                              ),
                            ),
                            if (th.flagged) ...[
                              const SizedBox(width: 6),
                              Semantics(
                                label: 'Flagged',
                                child: Icon(LucideIcons.flag, size: 11, color: selected ? Colors.white : t.warn),
                              ),
                            ],
                            if (th.hasAttachments) ...[
                              const SizedBox(width: 6),
                              Semantics(
                                label: 'Has a file',
                                child: Icon(LucideIcons.paperclip, size: 11, color: fg2),
                              ),
                            ],
                            if (th.encrypted) ...[
                              const SizedBox(width: 6),
                              Semantics(
                                label: 'Encrypted',
                                child: Icon(LucideIcons.lock, size: 11, color: fg2),
                              ),
                            ],
                            const SizedBox(width: 6),
                            Text(mailListDate(th.date, now), style: t.caption.copyWith(color: fg2)),
                          ],
                        ),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                th.subject,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.body.copyWith(color: fg),
                              ),
                            ),
                            if (th.count > 1) ...[const SizedBox(width: 6), Text('${th.count}', style: t.caption.copyWith(color: fg2))],
                            if (th.tag != null) ...[const SizedBox(width: 6), _Tag(th.tag!, onAccent: selected)],
                          ],
                        ),
                        Text(
                          th.preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.small.copyWith(color: fg2, height: 1.4),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The small note on a row: "Needs reply", "Replied".
class _Tag extends StatelessWidget {
  const _Tag(this.text, {required this.onAccent});
  final String text;
  final bool onAccent;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Container(
      height: 16,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(color: onAccent ? const Color(0x3DFFFFFF) : t.accent.withValues(alpha: .2), borderRadius: BorderRadius.circular(5)),
      child: Center(
        widthFactor: 1,
        child: Text(
          text,
          maxLines: 1,
          style: TextStyle(fontSize: 10.5, height: 1.2, fontWeight: FontWeight.w600, color: onAccent ? Colors.white : t.accentText),
        ),
      ),
    );
  }
}

/// The list under the mailbox name: every account with its folders.
class MailboxMenu extends ConsumerStatefulWidget {
  const MailboxMenu({super.key});

  @override
  ConsumerState<MailboxMenu> createState() => _MailboxMenuState();
}

class _MailboxMenuState extends ConsumerState<MailboxMenu> {
  /// The account that is asked about before it is removed.
  String? _asking;

  void _remove(MailAccount a, MailView v) {
    ref.set(mailMenuOpenProvider, false);
    if (a.id == v.account?.id) {
      ref.set(mailAccountPickProvider, null);
      ref.set(mailFolderPickProvider, null);
      ref.set(mailThreadPickProvider, null);
    }
    ref.read(mailRepositoryProvider).removeAccount(a.id);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    final v = ref.watch(mailViewProvider);
    return PopPanel(
      radius: 14,
      child: SizedBox(
        width: 248,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final a in v.accounts) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 4, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(a.email, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.captionStrong),
                      ),
                      WIconButton(
                        icon: LucideIcons.circleMinus,
                        label: 'Remove this account',
                        size: 22,
                        iconSize: 13,
                        active: _asking == a.id,
                        onTap: () => setState(() => _asking = _asking == a.id ? null : a.id),
                      ),
                    ],
                  ),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: WMotion.easeOut,
                  alignment: Alignment.topCenter,
                  child: _asking != a.id
                      ? const SizedBox(width: double.infinity)
                      : Padding(
                          padding: const EdgeInsets.fromLTRB(10, 2, 6, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text('Take this account out of Wren? Your mail stays with your mail provider.', style: t.caption.copyWith(height: 1.35)),
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  WButton(label: 'Keep', onTap: () => setState(() => _asking = null)),
                                  const SizedBox(width: 6),
                                  WButton(label: 'Remove', danger: true, onTap: () => _remove(a, v)),
                                ],
                              ),
                            ],
                          ).animate().fadeIn(duration: const Duration(milliseconds: 180)),
                        ),
                ),
                for (final f in ref.watch(mailFoldersProvider(a.id)).value ?? const <MailFolder>[])
                  _MenuRow(
                    icon: mailFolderIcon(f.role),
                    label: f.name,
                    count: f.unread,
                    selected: a.id == v.account?.id && f.id == v.folder?.id,
                    onTap: () => mailPickFolder(ref, f),
                  ),
                const Padding(padding: EdgeInsets.symmetric(vertical: 5, horizontal: 6), child: Hairline()),
              ],
              _MenuRow(
                icon: LucideIcons.refreshCw,
                label: 'Check for new mail',
                onTap: () {
                  ref.set(mailMenuOpenProvider, false);
                  final repo = ref.read(mailRepositoryProvider);
                  for (final a in v.accounts) {
                    repo.refresh(a.id).ignore();
                  }
                },
              ),
              _MenuRow(
                icon: LucideIcons.plus,
                label: 'Add an account',
                onTap: () {
                  ref.set(mailMenuOpenProvider, false);
                  ref.set(mailAddingProvider, true);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label, required this.onTap, this.count = 0, this.selected = false});
  final IconData icon;
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return Pressable(
      onTap: onTap,
      radius: 8,
      selected: selected,
      builder: (context, s) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(color: selected ? t.accent : (s.hovered ? t.f2 : Colors.transparent), borderRadius: BorderRadius.circular(8)),
        child: Row(
          children: [
            Icon(icon, size: 15, color: selected ? const Color(0xE0FFFFFF) : t.t2),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.body.copyWith(color: selected ? Colors.white : t.tx),
              ),
            ),
            if (count > 0) Text('$count', style: t.small.copyWith(color: selected ? const Color(0xE0FFFFFF) : t.t2)),
          ],
        ),
      ),
    );
  }
}
