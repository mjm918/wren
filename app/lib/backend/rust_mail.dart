import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../features/ai/ai_setup.dart' show SecretVault;
import '../features/email/mail_models.dart';
import '../src/rust/api/core.dart' show Failure;
import '../src/rust/api/mail.dart' as rust;

/// What the repository needs from the mail engine. The real one is the Rust
/// core (IMAP and SMTP); tests can pass their own.
abstract class MailEngine {
  Future<rust.MailServers?> discover(String email);
  Future<void> open(String accountId, rust.MailLogin login);
  Future<void> close(String accountId);
  Future<List<rust.MailBox>> folders(String accountId);
  Future<List<rust.MailRow>> list(String accountId, String folder, int limit);
  Future<List<rust.MailRow>> search(String accountId, String folder, String query, int limit);
  Future<rust.MailBody> read(String accountId, String folder, int uid);
  Future<String> saveFile(String accountId, String folder, int uid, String fileId, String toPath);
  Future<void> mark(String accountId, String folder, List<int> uids, {bool? seen, bool? flagged});
  Future<void> archive(String accountId, String folder, List<int> uids);
  Future<void> trash(String accountId, String folder, List<int> uids);
  Future<String> send(String accountId, rust.MailDraft draft);
  Future<void> saveDraft(String accountId, rust.MailDraft draft);
  Future<bool> wait(String accountId, String folder, int seconds);
}

class RustMailEngine implements MailEngine {
  const RustMailEngine();
  @override
  Future<rust.MailServers?> discover(String email) => rust.mailDiscover(email: email);
  @override
  Future<void> open(String accountId, rust.MailLogin login) => rust.mailOpen(accountId: accountId, login: login);
  @override
  Future<void> close(String accountId) => rust.mailClose(accountId: accountId);
  @override
  Future<List<rust.MailBox>> folders(String accountId) => rust.mailFolders(accountId: accountId);
  @override
  Future<List<rust.MailRow>> list(String accountId, String folder, int limit) => rust.mailList(accountId: accountId, folder: folder, limit: limit);
  @override
  Future<List<rust.MailRow>> search(String accountId, String folder, String query, int limit) => rust.mailSearch(accountId: accountId, folder: folder, query: query, limit: limit);
  @override
  Future<rust.MailBody> read(String accountId, String folder, int uid) => rust.mailRead(accountId: accountId, folder: folder, uid: uid);
  @override
  Future<String> saveFile(String accountId, String folder, int uid, String fileId, String toPath) => rust.mailSaveFile(accountId: accountId, folder: folder, uid: uid, fileId: fileId, toPath: toPath);
  @override
  Future<void> mark(String accountId, String folder, List<int> uids, {bool? seen, bool? flagged}) => rust.mailMark(accountId: accountId, folder: folder, uids: uids, seen: seen, flagged: flagged);
  @override
  Future<void> archive(String accountId, String folder, List<int> uids) => rust.mailArchive(accountId: accountId, folder: folder, uids: uids);
  @override
  Future<void> trash(String accountId, String folder, List<int> uids) => rust.mailTrash(accountId: accountId, folder: folder, uids: uids);
  @override
  Future<String> send(String accountId, rust.MailDraft draft) => rust.mailSend(accountId: accountId, draft: draft);
  @override
  Future<void> saveDraft(String accountId, rust.MailDraft draft) => rust.mailSaveDraft(accountId: accountId, draft: draft);
  @override
  Future<bool> wait(String accountId, String folder, int seconds) => rust.mailWait(accountId: accountId, folder: folder, seconds: seconds);
}

MailProblem _problem(Object e) => switch (e) {
  MailProblem() => e,
  Failure(:final message) => MailProblem(message),
  _ => const MailProblem('Mail did not answer. Check your connection and try again.'),
};

MailFolderRole _role(String role) => MailFolderRole.values.asNameMap()[role] ?? MailFolderRole.other;

MailAddress _person(rust.MailPerson p) => MailAddress(p.email, p.name);

String _domain(String email) => email.contains('@') ? email.split('@').last.toLowerCase() : '';

/// Mails of one conversation become one row: the newest mail speaks for it.
/// [rows] come newest first. Colleagues are people with my mail domain.
List<MailThread> threadsOf(List<rust.MailRow> rows, {required String accountId, required String folderId, required String myEmail}) {
  final byKey = <String, List<rust.MailRow>>{};
  for (final r in rows) {
    byKey.putIfAbsent(r.threadKey.isEmpty ? 'uid-${r.uid}' : r.threadKey, () => []).add(r);
  }
  final mine = _domain(myEmail);
  final out = <MailThread>[];
  for (final e in byKey.entries) {
    final mails = e.value..sort((a, b) => b.dateMs.compareTo(a.dateMs));
    final newest = mails.first;
    final oldest = mails.last;
    out.add(
      MailThread(
        id: e.key,
        accountId: accountId,
        folderId: folderId,
        subject: oldest.subject.isEmpty ? '(no subject)' : oldest.subject,
        from: _person(newest.from),
        date: DateTime.fromMillisecondsSinceEpoch(newest.dateMs),
        preview: newest.preview,
        messageIds: [for (final m in mails.reversed) '${m.uid}'],
        unread: mails.any((m) => !m.seen),
        flagged: mails.any((m) => m.flagged),
        hasAttachments: mails.any((m) => m.hasAttachments),
        fromTeam: mine.isNotEmpty && _domain(newest.from.email) == mine,
        // Normal email is not end-to-end encrypted, and nothing sorts it yet.
        encrypted: false,
        important: true,
      ),
    );
  }
  out.sort((a, b) => b.date.compareTo(a.date));
  return out;
}

/// Real email: the person's own mailbox over IMAP and SMTP, through the Rust
/// core. Accounts are remembered in [accountsFile]; passwords live in [vault].
class RustMailRepository implements MailRepository {
  RustMailRepository({required this.vault, required this.accountsFile, this.engine = const RustMailEngine(), this.pageSize = 80, this.waitSeconds = 120});

  final SecretVault vault;
  final File accountsFile;
  final MailEngine engine;
  final int pageSize;

  /// How long one "tell me when something changes" wait on the server lasts.
  final int waitSeconds;

  final _accounts = <String, MailSettings>{};
  final _open = <String, Future<void>>{};
  final _rows = <String, Map<int, rust.MailRow>>{};
  final _accountsOut = StreamController<List<MailAccount>>.broadcast();
  final _bumps = StreamController<String>.broadcast();
  Future<void>? _loaded;
  bool _closed = false;

  static String _vaultKey(String accountId) => 'mail:$accountId';

  Future<T> _run<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on Object catch (e) {
      throw _problem(e);
    }
  }

  // ---- accounts

  Future<void> _load() => _loaded ??= () async {
    if (!await accountsFile.exists()) return;
    try {
      final list = jsonDecode(await accountsFile.readAsString()) as List<dynamic>;
      for (final item in list.cast<Map<String, dynamic>>()) {
        final s = MailSettings(
          email: item['email'] as String,
          name: item['name'] as String? ?? '',
          username: item['username'] as String?,
          incomingHost: item['incomingHost'] as String,
          incomingPort: item['incomingPort'] as int,
          incomingSecure: item['incomingSecure'] as bool? ?? true,
          outgoingHost: item['outgoingHost'] as String,
          outgoingPort: item['outgoingPort'] as int,
          outgoingSecure: item['outgoingSecure'] as bool? ?? true,
        );
        _accounts[s.email.toLowerCase()] = s;
      }
    } on Object {
      // A broken file means no saved accounts. The person adds them again.
    }
  }();

  Future<void> _save() async {
    await accountsFile.parent.create(recursive: true);
    await accountsFile.writeAsString(
      jsonEncode([
        for (final s in _accounts.values)
          {
            'email': s.email,
            'name': s.name,
            'username': s.username,
            'incomingHost': s.incomingHost,
            'incomingPort': s.incomingPort,
            'incomingSecure': s.incomingSecure,
            'outgoingHost': s.outgoingHost,
            'outgoingPort': s.outgoingPort,
            'outgoingSecure': s.outgoingSecure,
          },
      ]),
    );
  }

  List<MailAccount> _list() => [for (final e in _accounts.entries) MailAccount(id: e.key, email: e.value.email, name: e.value.name)];

  rust.MailLogin _login(MailSettings s, String password) => rust.MailLogin(
    email: s.email,
    name: s.name,
    username: s.username,
    password: password,
    incoming: rust.MailServer(host: s.incomingHost, port: s.incomingPort, secure: s.incomingSecure),
    outgoing: rust.MailServer(host: s.outgoingHost, port: s.outgoingPort, secure: s.outgoingSecure),
  );

  /// Signs in to a saved account once, the first time something needs it.
  Future<void> _ensureOpen(String accountId) {
    final running = _open[accountId];
    if (running != null) return running;
    final f = () async {
      await _load();
      final s = _accounts[accountId];
      final password = await vault.read(_vaultKey(accountId));
      if (s == null || password == null) throw const MailProblem('This mail account is not connected. Add it again.');
      await engine.open(accountId, _login(s, password));
    }();
    _open[accountId] = f;
    // A failed sign-in may work next time (offline now, back later).
    f.catchError((Object _) {
      _open.remove(accountId);
    });
    return f;
  }

  @override
  Stream<List<MailAccount>> watchAccounts() async* {
    await _load();
    yield _list();
    yield* _accountsOut.stream;
  }

  @override
  Future<MailSettings?> guessSettings(String email) => _run(() async {
    final found = await engine.discover(email.trim());
    if (found == null) return null;
    return MailSettings(
      email: email.trim(),
      incomingHost: found.incoming.host,
      incomingPort: found.incoming.port,
      incomingSecure: found.incoming.secure,
      outgoingHost: found.outgoing.host,
      outgoingPort: found.outgoing.port,
      outgoingSecure: found.outgoing.secure,
    );
  });

  @override
  Future<MailAccount> addAccount(MailSettings settings) => _run(() async {
    await _load();
    final id = settings.email.trim().toLowerCase();
    if (id.isEmpty || !id.contains('@')) throw const MailProblem('Type your full email address.');
    await engine.open(id, _login(settings, settings.password));
    _accounts[id] = settings.copyWith(password: '');
    _open[id] = Future.value();
    await vault.write(_vaultKey(id), settings.password);
    await _save();
    _accountsOut.add(_list());
    return MailAccount(id: id, email: settings.email.trim(), name: settings.name);
  });

  @override
  Future<void> removeAccount(String accountId) => _run(() async {
    await _load();
    _accounts.remove(accountId);
    _open.remove(accountId);
    _rows.removeWhere((key, _) => key.startsWith('$accountId\n'));
    await engine.close(accountId);
    await vault.delete(_vaultKey(accountId));
    await _save();
    _accountsOut.add(_list());
  });

  // ---- reading

  /// Gives [load]'s result now and again whenever the account is told to refresh.
  /// With [pollFolder], the server is also asked to say when that folder changes.
  Stream<T> _live<T>(String accountId, Future<T> Function() load, {String? pollFolder}) {
    late final StreamController<T> out;
    StreamSubscription<String>? sub;
    Future<void> emit() async {
      try {
        final v = await _run(load);
        if (!out.isClosed) out.add(v);
      } on Object catch (e, st) {
        if (!out.isClosed) out.addError(e, st);
      }
    }

    out = StreamController<T>(
      onListen: () {
        sub = _bumps.stream.where((a) => a == accountId).listen((_) => emit());
        emit();
        if (pollFolder != null) _watchFolder(accountId, pollFolder);
      },
      onCancel: () {
        if (pollFolder != null) _unwatchFolder(accountId, pollFolder);
        return sub?.cancel();
      },
    );
    return out.stream;
  }

  // One waiting loop per folder, however many parts of the app look at it.
  final _watchers = <String, int>{};
  final _polling = <String>{};

  void _watchFolder(String accountId, String folder) {
    final key = '$accountId\n$folder';
    _watchers[key] = (_watchers[key] ?? 0) + 1;
    if (_polling.add(key)) unawaited(_poll(accountId, folder, key));
  }

  void _unwatchFolder(String accountId, String folder) {
    final key = '$accountId\n$folder';
    final left = (_watchers[key] ?? 1) - 1;
    if (left <= 0) {
      _watchers.remove(key);
    } else {
      _watchers[key] = left;
    }
  }

  /// While someone looks at the folder, wait for the server to say "new mail".
  Future<void> _poll(String accountId, String folder, String key) async {
    try {
      while (!_closed && (_watchers[key] ?? 0) > 0) {
        try {
          await _ensureOpen(accountId);
          final changed = await engine.wait(accountId, folder, waitSeconds);
          if (changed && !_closed && (_watchers[key] ?? 0) > 0) _bumps.add(accountId);
        } on Object {
          await Future<void>.delayed(const Duration(seconds: 20));
        }
      }
    } finally {
      _polling.remove(key);
    }
  }

  @override
  Stream<List<MailFolder>> watchFolders(String accountId) => _live(accountId, () async {
    await _ensureOpen(accountId);
    return [for (final f in await engine.folders(accountId)) MailFolder(id: f.id, accountId: accountId, name: f.name, role: _role(f.role), unread: f.unread, total: f.total)];
  });

  @override
  Stream<List<MailThread>> watchThreads(String accountId, String folderId, {String query = ''}) {
    final q = query.trim();
    return _live(accountId, () async {
      await _ensureOpen(accountId);
      final rows = q.isEmpty ? await engine.list(accountId, folderId, pageSize) : await engine.search(accountId, folderId, q, pageSize);
      final cache = _rows.putIfAbsent('$accountId\n$folderId', () => {});
      if (q.isEmpty) cache.clear();
      for (final r in rows) {
        cache[r.uid] = r;
      }
      return threadsOf(rows, accountId: accountId, folderId: folderId, myEmail: _accounts[accountId]?.email ?? '');
    }, pollFolder: q.isEmpty ? folderId : null);
  }

  @override
  Future<List<MailMessage>> loadThread(String accountId, String folderId, String threadId) => _run(() async {
    await _ensureOpen(accountId);
    final cache = _rows['$accountId\n$folderId'] ?? const <int, rust.MailRow>{};
    final rows = [
      for (final r in cache.values)
        if ((r.threadKey.isEmpty ? 'uid-${r.uid}' : r.threadKey) == threadId) r,
    ]..sort((a, b) => a.dateMs.compareTo(b.dateMs));
    final me = (_accounts[accountId]?.email ?? '').toLowerCase();
    final bodies = await Future.wait([for (final r in rows) engine.read(accountId, folderId, r.uid)]);
    return [
      for (final b in bodies)
        MailMessage(
          id: '${b.row.uid}',
          threadId: threadId,
          from: _person(b.row.from),
          date: DateTime.fromMillisecondsSinceEpoch(b.row.dateMs),
          to: [for (final p in b.row.to) _person(p)],
          cc: [for (final p in b.row.cc) _person(p)],
          subject: b.row.subject,
          text: b.text,
          attachments: [for (final f in b.files) MailAttachment(id: f.id, name: f.name, size: f.size, mime: f.mime)],
          unread: !b.row.seen,
          flagged: b.row.flagged,
          encrypted: false,
          mine: me.isNotEmpty && b.row.from.email.toLowerCase() == me,
        ),
    ];
  });

  @override
  Future<void> refresh(String accountId) async {
    _bumps.add(accountId);
  }

  // ---- changing

  static List<int> _uids(List<String> ids) => [for (final id in ids) int.tryParse(id)].whereType<int>().toList();

  Future<void> _change(String accountId, Future<void> Function() change) => _run(() async {
    await _ensureOpen(accountId);
    await change();
    _bumps.add(accountId);
  });

  @override
  Future<void> setRead(String accountId, String folderId, List<String> messageIds, bool read) => _change(accountId, () => engine.mark(accountId, folderId, _uids(messageIds), seen: read));

  @override
  Future<void> setFlagged(String accountId, String folderId, List<String> messageIds, bool flagged) => _change(accountId, () => engine.mark(accountId, folderId, _uids(messageIds), flagged: flagged));

  @override
  Future<void> archive(String accountId, String folderId, List<String> messageIds) => _change(accountId, () => engine.archive(accountId, folderId, _uids(messageIds)));

  @override
  Future<void> trash(String accountId, String folderId, List<String> messageIds) => _change(accountId, () => engine.trash(accountId, folderId, _uids(messageIds)));

  /// The app knows a mail by its number in the folder; a reply needs the
  /// mail's own id, which the list we loaded has.
  rust.MailDraft _draft(String accountId, OutgoingMail mail) {
    String? replyTo;
    final uid = int.tryParse(mail.inReplyTo ?? '');
    if (uid != null) {
      for (final e in _rows.entries) {
        if (!e.key.startsWith('$accountId\n')) continue;
        final id = e.value[uid]?.messageId;
        if (id != null && id.isNotEmpty) replyTo = id;
      }
    }
    return rust.MailDraft(to: mail.to, cc: mail.cc, bcc: mail.bcc, subject: mail.subject, text: mail.text, attachmentPaths: mail.attachments, inReplyTo: replyTo, references: [?replyTo]);
  }

  @override
  Future<void> send(String accountId, OutgoingMail mail) => _change(accountId, () async {
    if (mail.to.isEmpty && mail.cc.isEmpty && mail.bcc.isEmpty) throw const MailProblem('Add at least one person to send to.');
    await engine.send(accountId, _draft(accountId, mail));
  });

  @override
  Future<void> saveDraft(String accountId, OutgoingMail mail) => _change(accountId, () => engine.saveDraft(accountId, _draft(accountId, mail)));

  @override
  Future<String> saveAttachment(String accountId, String folderId, String messageId, String attachmentId, String toPath) => _run(() async {
    await _ensureOpen(accountId);
    final uid = int.tryParse(messageId);
    if (uid == null) throw const MailProblem('That file is no longer there.');
    return engine.saveFile(accountId, folderId, uid, attachmentId, toPath);
  });

  void dispose() {
    _closed = true;
    _accountsOut.close();
    _bumps.close();
  }
}
