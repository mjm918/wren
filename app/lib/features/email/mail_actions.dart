import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import '../../theme/tokens.dart';
import '../../widgets/pressable.dart';
import 'mail_models.dart';
import 'mail_state.dart';

// What the person can do with mail. Each function takes the screen's [ref].

/// Opens a thread and marks it read.
void mailOpen(WidgetRef ref, MailThread t) {
  ref.set(mailThreadPickProvider, t.id);
  if (t.unread) ref.read(mailRepositoryProvider).setRead(t.accountId, t.folderId, t.messageIds, true);
}

/// The thread to open after the open one leaves the list: the next, else the one before.
MailThread? _after(MailView v) {
  final i = v.position;
  if (i < 0) return null;
  if (i + 1 < v.shown.length) return v.shown[i + 1];
  return i > 0 ? v.shown[i - 1] : null;
}

void _leave(WidgetRef ref, Future<void> Function(MailRepository repo, MailThread t) act) {
  final v = ref.read(mailViewProvider);
  final t = v.thread;
  if (t == null) return;
  final next = _after(v);
  act(ref.read(mailRepositoryProvider), t);
  if (next == null) {
    ref.set(mailThreadPickProvider, null);
  } else {
    mailOpen(ref, next);
  }
}

void mailArchive(WidgetRef ref) => _leave(ref, (repo, t) => repo.archive(t.accountId, t.folderId, t.messageIds));
void mailTrash(WidgetRef ref) => _leave(ref, (repo, t) => repo.trash(t.accountId, t.folderId, t.messageIds));

void mailToggleFlag(WidgetRef ref) {
  final t = ref.read(mailViewProvider).thread;
  if (t == null) return;
  ref.read(mailRepositoryProvider).setFlagged(t.accountId, t.folderId, t.messageIds, !t.flagged);
}

void mailMarkUnread(WidgetRef ref) {
  final t = ref.read(mailViewProvider).thread;
  if (t == null) return;
  ref.read(mailRepositoryProvider).setRead(t.accountId, t.folderId, t.messageIds, t.unread);
}

void mailPickFolder(WidgetRef ref, MailFolder f) {
  ref.set(mailAccountPickProvider, f.accountId);
  ref.set(mailFolderPickProvider, f.id);
  ref.set(mailThreadPickProvider, null);
  ref.set(mailMenuOpenProvider, false);
}

void mailCompose(WidgetRef ref, [ComposeStart start = const ComposeStart()]) {
  ref.set(mailMenuOpenProvider, false);
  ref.set(mailComposeProvider, start);
}

void mailReply(WidgetRef ref, MailMessage m, {bool all = false, String text = ''}) {
  final me = ref.read(mailViewProvider).account;
  if (me == null) return;
  mailCompose(ref, replyTo(m, me, ref.read(clockProvider)(), all: all, text: text));
}

void mailForward(WidgetRef ref, MailMessage m) => mailCompose(ref, forwardOf(m, ref.read(clockProvider)()));

IconData mailFolderIcon(MailFolderRole role) => switch (role) {
      MailFolderRole.inbox => LucideIcons.inbox,
      MailFolderRole.sent => LucideIcons.send,
      MailFolderRole.drafts => LucideIcons.file,
      MailFolderRole.archive => LucideIcons.archive,
      MailFolderRole.junk => LucideIcons.shieldAlert,
      MailFolderRole.trash => LucideIcons.trash2,
      MailFolderRole.other => LucideIcons.folder,
    };

/// A small button that stays tinted while it is picked: a tone, a filter.
class MailToggle extends StatelessWidget {
  const MailToggle({super.key, required this.label, required this.selected, this.onTap});
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.wt;
    return AnimatedOpacity(
      duration: WMotion.fast,
      opacity: onTap == null ? .45 : 1,
      child: Pressable(
        onTap: onTap,
        pressScale: .97,
        selected: selected,
        builder: (context, s) => AnimatedContainer(
          duration: WMotion.fast,
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            color: selected ? t.accent.withValues(alpha: .24) : (s.pressed ? t.f4 : (s.hovered ? t.f3 : t.f2)),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 1.2, fontWeight: FontWeight.w500, color: selected ? t.accentText : t.tx),
            ),
          ),
        ),
      ),
    );
  }
}

/// A push button that can be greyed out.
class Dimmed extends StatelessWidget {
  const Dimmed({super.key, required this.off, required this.child});
  final bool off;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        ignoring: off,
        child: AnimatedOpacity(duration: WMotion.fast, opacity: off ? .45 : 1, child: child),
      );
}
