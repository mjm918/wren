import 'dart:io' show Platform;

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../state/app_state.dart';
import '../../state/clock.dart';
import 'demo_mail.dart';
import 'mail_models.dart';
import '../../platform/platform_info.dart' as os;

/// Where mail comes from. The sample mailbox until the real engine is wired in.
final mailRepositoryProvider = Provider<MailRepository>((ref) {
  final repo = DemoMailRepository(now: ref.watch(clockProvider));
  ref.onDispose(repo.dispose);
  return repo;
});

/// AI help for mail. Null means AI is not set up.
final mailAiProvider = Provider<MailAi?>((ref) => null);

// Links to other parts of the app. Each is null until that part is wired in,
// and the button for it only shows when it is.

/// Opens the Ask AI panel for the open mail.
final mailAskAiProvider = Provider<void Function(MailThread thread, List<MailMessage> messages)?>((ref) => null);

/// Makes a task from a mail. [note] is the summary or the start of the mail.
final mailMakeTaskProvider = Provider<void Function(String title, String note)?>((ref) => null);

/// Reads text out loud.
final mailReadAloudProvider = Provider<void Function(String text)?>((ref) => null);

/// File windows and the temp folder. Swapped for a fake in tests.
abstract class MailFiles {
  /// Lets the person pick files to attach. Returns their paths.
  Future<List<String>> pickFilesToAttach();

  /// Asks where to save a file. Null when the person backs out.
  Future<String?> pickSavePath(String suggestedName);

  /// A path in the temp folder for a file with this name.
  Future<String> tempPath(String name);

  /// Opens a saved file with the app the system picks for it.
  Future<void> open(String path);
}

/// [name] made safe to save: the last part only, no control or invisible
/// characters (a right-to-left mark can make `x.exe` look like `x.jpg`),
/// never `.`, `..` or a name Windows keeps for devices (`CON`, `COM1`...).
String safeFileName(String name) {
  final last = name.split(RegExp(r'[/\\]')).last;
  final clean = last
      .replaceAll(RegExp('[\\x00-\\x1f\\x7f-\\x9f:*?"<>|\\u00ad\\u061c\\u180e\\u200b-\\u200f\\u202a-\\u202e\\u2060-\\u2064\\u2066-\\u206f\\ufeff\\ufff9-\\ufffb]'), '')
      .trim()
      .replaceAll(RegExp(r'\.+$'), '')
      .trim();
  if (clean.isEmpty || RegExp(r'^\.+$').hasMatch(clean)) return 'attachment';
  final stem = clean.split('.').first.trim().toUpperCase();
  if (RegExp(r'^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])$').hasMatch(stem)) return 'attachment';
  return clean.length > 200 ? clean.substring(0, 200) : clean;
}

class SystemMailFiles implements MailFiles {
  @override
  Future<List<String>> pickFilesToAttach() async => [for (final f in await fs.openFiles(confirmButtonText: 'Attach')) f.path];

  @override
  Future<String?> pickSavePath(String suggestedName) async => (await fs.getSaveLocation(suggestedName: suggestedName))?.path;

  @override
  Future<String> tempPath(String name) async {
    // A fresh folder each time, and only the last part of the name: the
    // sender picks the name and it must not point anywhere else.
    final dir = await (await getTemporaryDirectory()).createTemp('wren-file-');
    return '${dir.path}${Platform.pathSeparator}${safeFileName(name)}';
  }

  @override
  Future<void> open(String path) async {
    await launchUrl(Uri.file(path));
  }
}

final mailFilesProvider = Provider<MailFiles>((ref) => SystemMailFiles());

final mailAccountsProvider = StreamProvider<List<MailAccount>>((ref) => ref.watch(mailRepositoryProvider).watchAccounts());

final mailFoldersProvider = StreamProvider.family<List<MailFolder>, String>((ref, accountId) => ref.watch(mailRepositoryProvider).watchFolders(accountId));

enum MailFilter { all, unread, flagged }

/// What the person picked. Null means "the first account" and "its inbox".
final mailAccountPickProvider = value<String?>(null);
final mailFolderPickProvider = value<String?>(null);
final mailThreadPickProvider = value<String?>(null);

/// 0 Important, 1 Team, 2 Other.
final mailTabProvider = value<int>(0);
final mailQueryProvider = value<String>('');
final mailFilterProvider = value<MailFilter>(MailFilter.all);
final mailSearchOpenProvider = value<bool>(false);
final mailMenuOpenProvider = value<bool>(false);

/// True while the "Add your email" sheet is open over the mailbox.
final mailAddingProvider = value<bool>(false);

/// What a new mail starts with. Not null means the compose sheet is open.
class ComposeStart {
  const ComposeStart({this.title = 'New email', this.to = '', this.cc = '', this.subject = '', this.text = '', this.inReplyTo, this.draftId, this.focusBody = false});
  final String title, to, cc, subject, text;
  final String? inReplyTo, draftId;

  /// Start typing in the body, not in "To".
  final bool focusBody;
}

final mailComposeProvider = value<ComposeStart?>(null);

/// The mailbox on screen: the account, its folders, the open folder and the
/// threads the list shows.
class MailView {
  const MailView({
    required this.accounts,
    this.account,
    this.folders = const [],
    this.folder,
    this.threads = const [],
    this.shown = const [],
    this.thread,
    this.loaded = false,
    this.threadsLoaded = false,
  });

  final List<MailAccount> accounts;
  final MailAccount? account;
  final List<MailFolder> folders;
  final MailFolder? folder;

  /// Every thread in the folder that fits the search.
  final List<MailThread> threads;

  /// The threads the list shows (tab and filter applied).
  final List<MailThread> shown;
  final MailThread? thread;

  /// False until the account list has come in.
  final bool loaded;

  /// False while the thread list of the open folder is still coming in.
  final bool threadsLoaded;

  bool get isInbox => folder?.role == MailFolderRole.inbox;
  int get position => thread == null ? -1 : shown.indexWhere((t) => t.id == thread!.id);
}

/// The account and folder on screen, before any threads are read.
final _mailBoxProvider = Provider<MailView>((ref) {
  final accountsValue = ref.watch(mailAccountsProvider);
  final accounts = accountsValue.value ?? const <MailAccount>[];
  if (accounts.isEmpty) return MailView(accounts: accounts, loaded: accountsValue.hasValue);

  final pickedAccount = ref.watch(mailAccountPickProvider);
  final account = accounts.where((a) => a.id == pickedAccount).firstOrNull ?? accounts.first;
  final folders = ref.watch(mailFoldersProvider(account.id)).value ?? const <MailFolder>[];
  final pickedFolder = ref.watch(mailFolderPickProvider);
  final folder = folders.where((f) => f.id == pickedFolder).firstOrNull ?? folders.where((f) => f.role == MailFolderRole.inbox).firstOrNull ?? folders.firstOrNull;
  return MailView(accounts: accounts, account: account, folders: folders, folder: folder, loaded: true);
});

/// The threads of the open folder that fit the search. While a new folder or
/// search is loading, the old list stays, so the screen does not blink.
final mailThreadsProvider = StreamProvider<List<MailThread>>((ref) {
  final repo = ref.watch(mailRepositoryProvider);
  final accountId = ref.watch(_mailBoxProvider.select((b) => b.account?.id));
  final folderId = ref.watch(_mailBoxProvider.select((b) => b.folder?.id));
  final query = ref.watch(mailQueryProvider);
  if (accountId == null || folderId == null) return Stream.value(const <MailThread>[]);
  return repo.watchThreads(accountId, folderId, query: query);
});

final mailViewProvider = Provider<MailView>((ref) {
  final box = ref.watch(_mailBoxProvider);
  final folder = box.folder;
  if (folder == null) return box;

  final threadsValue = ref.watch(mailThreadsProvider);
  // Threads of another folder may still be here for a moment after a switch.
  final threads = [
    for (final t in threadsValue.value ?? const <MailThread>[])
      if (t.folderId == folder.id && t.accountId == box.account!.id) t,
  ];
  final tab = ref.watch(mailTabProvider);
  final filter = ref.watch(mailFilterProvider);
  final inbox = folder.role == MailFolderRole.inbox;
  final shown = [
    for (final t in threads)
      if ((!inbox ||
              switch (tab) {
                1 => t.fromTeam,
                2 => !t.fromTeam,
                _ => t.important,
              }) &&
          switch (filter) {
            MailFilter.unread => t.unread,
            MailFilter.flagged => t.flagged,
            MailFilter.all => true,
          })
        t,
  ];
  final picked = ref.watch(mailThreadPickProvider);
  // The open thread stays open while it is in the folder, even when the tab
  // or filter no longer lists it (it was just read, for one).
  final thread = threads.where((t) => t.id == picked).firstOrNull;
  return MailView(
    accounts: box.accounts,
    account: box.account,
    folders: box.folders,
    folder: folder,
    threads: threads,
    shown: shown,
    thread: thread,
    loaded: true,
    threadsLoaded: threadsValue.hasValue && !threadsValue.isLoading,
  );
});

/// Bumped after a mail is sent, so the open thread is read again.
final mailReloadProvider = value<int>(0);

/// The mails of the open thread. While another thread loads, the old mails
/// may still be here for a moment: check [MailMessage.threadId] before use.
final mailOpenMessagesProvider = FutureProvider<List<MailMessage>>((ref) async {
  final repo = ref.watch(mailRepositoryProvider);
  ref.watch(mailReloadProvider);
  final key = ref.watch(
    mailViewProvider.select((v) {
      final t = v.thread;
      return t == null ? null : (t.accountId, t.folderId, t.id, t.messageIds.join(','));
    }),
  );
  if (key == null) return const [];
  return repo.loadThread(key.$1, key.$2, key.$3);
});

/// "this Mac" on a Mac, "this computer" elsewhere.
String get thisComputer => os.thisDevice;

const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

String _clock(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

int _daysBefore(DateTime d, DateTime now) => DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;

/// Short date for a list row: "10:12", "Tue", "3 Dec".
String mailListDate(DateTime d, DateTime now) {
  final ago = _daysBefore(d, now);
  if (ago <= 0) return _clock(d);
  if (ago < 7) return _days[d.weekday - 1].substring(0, 3);
  final day = '${d.day} ${_months[d.month - 1].substring(0, 3)}';
  return d.year == now.year ? day : '$day ${d.year}';
}

/// Full date for an open mail: "Today, 10:12", "Tuesday, 16:40", "3 December, 16:40".
String mailFullDate(DateTime d, DateTime now) {
  final ago = _daysBefore(d, now);
  if (ago <= 0) return 'Today, ${_clock(d)}';
  if (ago < 7) return '${_days[d.weekday - 1]}, ${_clock(d)}';
  final day = '${d.day} ${_months[d.month - 1]}';
  return '${d.year == now.year ? day : '$day ${d.year}'}, ${_clock(d)}';
}

String replySubject(String subject) => subject.toLowerCase().startsWith('re:') ? subject : 'Re: $subject';
String forwardSubject(String subject) => subject.toLowerCase().startsWith('fwd:') ? subject : 'Fwd: $subject';

/// The old mail, set below a new one with "> " in front of each line.
String quoteOf(MailMessage m, DateTime now) {
  final lines = m.text.split('\n').map((l) => l.isEmpty ? '>' : '> $l').join('\n');
  return '\n\nOn ${mailFullDate(m.date, now)}, ${m.from.label} wrote:\n$lines';
}

ComposeStart replyTo(MailMessage m, MailAccount me, DateTime now, {bool all = false, String text = ''}) {
  bool notMe(MailAddress a) => a.email.toLowerCase() != me.email.toLowerCase();
  // Answering your own mail goes to the people you wrote to.
  final to = m.mine ? m.to : [m.from, if (all) ...m.to.where(notMe)];
  final cc = all ? m.cc.where(notMe) : const <MailAddress>[];
  return ComposeStart(
    title: all ? 'Reply to all' : 'Reply',
    to: to.map((a) => a.email).toSet().join(', '),
    cc: cc.map((a) => a.email).toSet().join(', '),
    subject: replySubject(m.subject),
    text: '$text${quoteOf(m, now)}',
    inReplyTo: m.id,
    focusBody: true,
  );
}

ComposeStart forwardOf(MailMessage m, DateTime now) => ComposeStart(
  title: 'Forward',
  subject: forwardSubject(m.subject),
  text: '\n\nForwarded mail\nFrom: ${m.from.label} <${m.from.email}>\nDate: ${mailFullDate(m.date, now)}\nSubject: ${m.subject}\n\n${m.text}',
);
