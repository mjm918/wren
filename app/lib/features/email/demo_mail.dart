import 'dart:async';
import 'dart:io';

import 'mail_models.dart';

/// A mailbox kept in memory, filled with sample mail. It is here so the
/// screen can be used and tested before the real mail engine is plugged in.
class DemoMailRepository implements MailRepository {
  /// [now] is the app clock (`clockProvider`), so the sample mail is dated
  /// around the day the app shows.
  DemoMailRepository({required DateTime Function() now, this.delay = const Duration(milliseconds: 350), bool seeded = true}) : _now = now {
    if (seeded) _seed();
  }

  final DateTime Function() _now;

  /// How long "checking the sign-in" and "sending" take.
  final Duration delay;

  final _boxes = <_Box>[];
  final _changes = StreamController<void>.broadcast();
  int _n = 0;

  void dispose() => _changes.close();

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  Stream<T> _watch<T>(T Function() read) {
    late StreamController<T> c;
    StreamSubscription<void>? sub;
    c = StreamController<T>(
      onListen: () {
        c.add(read());
        sub = _changes.stream.listen((_) => c.add(read()));
      },
      // Nothing is handed back here on purpose: "first" on the stream then
      // finishes at once, also inside a widget test.
      onCancel: () {
        sub?.cancel();
      },
    );
    return c.stream;
  }

  _Box? _box(String accountId) {
    for (final b in _boxes) {
      if (b.account.id == accountId) return b;
    }
    return null;
  }

  String _id(String p) => '$p${++_n}';

  // Accounts

  @override
  Stream<List<MailAccount>> watchAccounts() => _watch(() => [for (final b in _boxes) b.account]);

  static const _known = <String, (String, int, String, int)>{
    'gmail.com': ('imap.gmail.com', 993, 'smtp.gmail.com', 465),
    'googlemail.com': ('imap.gmail.com', 993, 'smtp.gmail.com', 465),
    'outlook.com': ('outlook.office365.com', 993, 'smtp-mail.outlook.com', 587),
    'hotmail.com': ('outlook.office365.com', 993, 'smtp-mail.outlook.com', 587),
    'live.com': ('outlook.office365.com', 993, 'smtp-mail.outlook.com', 587),
    'icloud.com': ('imap.mail.me.com', 993, 'smtp.mail.me.com', 587),
    'me.com': ('imap.mail.me.com', 993, 'smtp.mail.me.com', 587),
    'yahoo.com': ('imap.mail.yahoo.com', 993, 'smtp.mail.yahoo.com', 465),
    'fastmail.com': ('imap.fastmail.com', 993, 'smtp.fastmail.com', 465),
    'northstudio.example': ('mail.northstudio.example', 993, 'mail.northstudio.example', 465),
  };

  @override
  Future<MailSettings?> guessSettings(String email) async {
    final at = email.trim().toLowerCase();
    if (!looksLikeEmail(at)) return null;
    final k = _known[at.split('@').last];
    if (k == null) return null;
    return MailSettings(email: at, incomingHost: k.$1, incomingPort: k.$2, outgoingHost: k.$3, outgoingPort: k.$4);
  }

  @override
  Future<MailAccount> addAccount(MailSettings settings) async {
    final email = settings.email.trim().toLowerCase();
    if (!looksLikeEmail(email)) throw const MailProblem('That does not look like an email address.');
    if (settings.password.isEmpty) throw const MailProblem('Type your password.');
    if (settings.incomingHost.trim().isEmpty || settings.outgoingHost.trim().isEmpty) {
      throw const MailProblem('Fill in the mail servers under Other settings.');
    }
    if (_boxes.any((b) => b.account.email == email)) throw const MailProblem('This address is already added.');
    await Future<void>.delayed(delay);
    // The sample mailbox takes any password but this one, so the "wrong
    // password" message can be seen and tested.
    if (settings.password == 'wrong') throw const MailProblem('The mail server said the password is wrong.');
    final account = MailAccount(id: _id('a'), email: email, name: settings.name.trim());
    _boxes.add(_Box(account));
    _changed();
    return account;
  }

  @override
  Future<void> removeAccount(String accountId) async {
    _boxes.removeWhere((b) => b.account.id == accountId);
    _changed();
  }

  // Folders and threads

  @override
  Stream<List<MailFolder>> watchFolders(String accountId) => _watch(() {
        final box = _box(accountId);
        if (box == null) return const [];
        return [
          for (final f in _Box.folders)
            MailFolder(
              id: f.$1,
              accountId: accountId,
              name: f.$2,
              role: f.$3,
              unread: box.msgs.where((m) => m.folderId == f.$1 && m.unread).length,
              total: box.msgs.where((m) => m.folderId == f.$1).length,
            ),
        ];
      });

  @override
  Stream<List<MailThread>> watchThreads(String accountId, String folderId, {String query = ''}) =>
      _watch(() => _threads(accountId, folderId, query));

  List<MailThread> _threads(String accountId, String folderId, String query) {
    final box = _box(accountId);
    if (box == null) return const [];
    final q = query.trim().toLowerCase();
    final groups = <String, List<_Msg>>{};
    for (final m in box.msgs) {
      if (m.folderId == folderId) groups.putIfAbsent(m.threadId, () => []).add(m);
    }
    final outgoing = folderId == 'sent' || folderId == 'drafts';
    final out = <MailThread>[];
    for (final e in groups.entries) {
      final list = e.value..sort((a, b) => a.date.compareTo(b.date));
      if (q.isNotEmpty && !list.any((m) => m.matches(q))) continue;
      final last = list.last;
      final who = outgoing ? (last.to.isEmpty ? const MailAddress('', 'No one yet') : last.to.first) : last.from;
      out.add(MailThread(
        id: e.key,
        accountId: accountId,
        folderId: folderId,
        subject: last.subject.isEmpty ? '(No subject)' : last.subject,
        from: who,
        date: last.date,
        preview: last.preview ?? last.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
        messageIds: [for (final m in list) m.id],
        unread: list.any((m) => m.unread),
        flagged: list.any((m) => m.flagged),
        hasAttachments: list.any((m) => m.attachments.isNotEmpty),
        fromTeam: who.domain.isNotEmpty && who.domain == box.account.domain,
        important: !last.bulk,
        encrypted: last.encrypted,
        tag: box.tags[e.key],
      ));
    }
    out.sort((a, b) => b.date.compareTo(a.date));
    return out;
  }

  @override
  Future<List<MailMessage>> loadThread(String accountId, String folderId, String threadId) async {
    final box = _box(accountId);
    if (box == null) return const [];
    // In the bin, drafts and junk only what is there is shown. Everywhere
    // else the whole talk is shown, with your own answers from Sent.
    const apart = {'trash', 'drafts', 'junk'};
    final list = box.msgs
        .where((m) => m.threadId == threadId && (apart.contains(folderId) ? m.folderId == folderId : !apart.contains(m.folderId)))
        .toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    return [for (final m in list) m.view()];
  }

  @override
  Future<void> refresh(String accountId) async {
    await Future<void>.delayed(delay);
    _changed();
  }

  Iterable<_Msg> _pick(String accountId, List<String> ids) {
    final box = _box(accountId);
    if (box == null) return const [];
    final set = ids.toSet();
    return box.msgs.where((m) => set.contains(m.id)).toList();
  }

  @override
  Future<void> setRead(String accountId, String folderId, List<String> messageIds, bool read) async {
    for (final m in _pick(accountId, messageIds)) {
      m.unread = !read;
    }
    _changed();
  }

  @override
  Future<void> setFlagged(String accountId, String folderId, List<String> messageIds, bool flagged) async {
    for (final m in _pick(accountId, messageIds)) {
      m.flagged = flagged;
    }
    _changed();
  }

  @override
  Future<void> archive(String accountId, String folderId, List<String> messageIds) async {
    for (final m in _pick(accountId, messageIds)) {
      m.folderId = 'archive';
    }
    _changed();
  }

  @override
  Future<void> trash(String accountId, String folderId, List<String> messageIds) async {
    final box = _box(accountId);
    for (final m in _pick(accountId, messageIds)) {
      // Deleting from the bin removes the mail for good.
      if (m.folderId == 'trash') {
        box?.msgs.remove(m);
      } else {
        m.folderId = 'trash';
      }
    }
    _changed();
  }

  // Writing

  _Msg _outgoing(_Box box, OutgoingMail mail, String folderId) {
    final original = mail.inReplyTo == null ? null : box.msgs.where((m) => m.id == mail.inReplyTo).firstOrNull;
    final me = MailAddress(box.account.email, box.account.name);
    return _Msg(
      id: _id('m'),
      threadId: original?.threadId ?? _id('t'),
      folderId: folderId,
      from: me,
      to: [for (final a in mail.to) MailAddress(a)],
      cc: [for (final a in mail.cc) MailAddress(a)],
      date: _now(),
      subject: mail.subject.trim(),
      text: mail.text,
      attachments: [
        for (final p in mail.attachments)
          MailAttachment(id: _id('f'), name: p.split(Platform.pathSeparator).last, size: _sizeOf(p)),
      ],
      mine: true,
    );
  }

  int _sizeOf(String path) {
    try {
      return File(path).lengthSync();
    } on FileSystemException {
      return 0;
    }
  }

  @override
  Future<void> send(String accountId, OutgoingMail mail) async {
    final box = _box(accountId);
    if (box == null) throw const MailProblem('This account is gone.');
    final all = [...mail.to, ...mail.cc, ...mail.bcc];
    if (all.isEmpty) throw const MailProblem('Add at least one person to send to.');
    for (final a in all) {
      if (!looksLikeEmail(a)) throw MailProblem('"$a" is not an email address.');
    }
    await Future<void>.delayed(delay);
    final msg = _outgoing(box, mail, 'sent');
    box.msgs.add(msg);
    if (mail.inReplyTo != null) box.tags[msg.threadId] = 'Replied';
    if (mail.draftId != null) box.msgs.removeWhere((m) => m.id == mail.draftId && m.folderId == 'drafts');
    _changed();
  }

  @override
  Future<void> saveDraft(String accountId, OutgoingMail mail) async {
    final box = _box(accountId);
    if (box == null) return;
    if (mail.draftId != null) box.msgs.removeWhere((m) => m.id == mail.draftId && m.folderId == 'drafts');
    box.msgs.add(_outgoing(box, mail, 'drafts'));
    _changed();
  }

  @override
  Future<String> saveAttachment(String accountId, String folderId, String messageId, String attachmentId, String toPath) async {
    final msg = _pick(accountId, [messageId]).firstOrNull;
    final file = msg?.attachments.where((a) => a.id == attachmentId).firstOrNull;
    if (file == null) throw const MailProblem('That file is no longer there.');
    // The sample mailbox has no real files, so a short note is saved instead.
    try {
      File(toPath)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('This is a stand-in for "${file.name}" from the sample mailbox.\n');
    } on FileSystemException {
      throw const MailProblem('Could not save the file there.');
    }
    return toPath;
  }

  // Sample mail, taken from the design board.

  void _seed() {
    final account = MailAccount(id: _id('a'), email: 'aina@northstudio.example', name: 'Aina Rahman');
    final box = _Box(account);
    _boxes.add(box);
    final me = MailAddress(account.email, account.name);
    final now = _now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime at(int daysAgo, int h, int m) => today.subtract(Duration(days: daysAgo)).add(Duration(hours: h, minutes: m));

    void add(
      String thread,
      String folder,
      MailAddress from,
      DateTime date,
      String subject,
      List<String> body, {
      String? preview,
      bool unread = false,
      String? tag,
      (String, int)? file,
      bool bulk = false,
      List<MailAddress>? to,
      bool flagged = false,
    }) {
      final mine = from == me;
      final team = from.domain == account.domain;
      box.msgs.add(_Msg(
        id: _id('m'),
        threadId: thread,
        folderId: folder,
        from: from,
        to: to ?? [me],
        date: date,
        subject: subject,
        text: body.join('\n\n'),
        preview: preview,
        attachments: [if (file != null) MailAttachment(id: _id('f'), name: file.$1, size: file.$2)],
        unread: unread,
        flagged: flagged,
        // On the board, mail inside the team is shown as encrypted. A real
        // mail engine sets this only when it is true.
        encrypted: team && !bulk && folder != 'junk' && (to ?? [me]).every((a) => a.domain == account.domain),
        mine: mine,
        bulk: bulk,
      ));
      if (tag != null) box.tags[thread] = tag;
    }

    const lena = MailAddress('lena@fischerprint.example', 'Lena Fischer');
    const mei = MailAddress('mei@northstudio.example', 'Mei Tanaka');
    const daniel = MailAddress('daniel@northstudio.example', 'Daniel Okafor');
    const pine = MailAddress('orders@pinestreetprint.example', 'Pine Street Print');
    const sofia = MailAddress('sofia@northstudio.example', 'Sofia Marin');
    const tomas = MailAddress('tomas@northstudio.example', 'Tomas Berg');
    const ravi = MailAddress('ravi@northstudio.example', 'Ravi Menon');

    add('t1', 'inbox', lena, at(0, 10, 12), 'Price list for the launch', [
      'Hi Aina, here is the new price list for the launch. The monthly prices are the same as before, so nothing changes on the cards for those.',
      'The yearly price is now 20% lower. Can you confirm it by Wednesday? We print the cards on Thursday morning and I cannot change them after that.',
      'Thanks, Lena',
    ], preview: 'Here is the new price list. Can you confirm the yearly price by Wednesday?', tag: 'Needs reply', file: ('Price list.xlsx', 48000));
    add('t2', 'inbox', mei, at(0, 9, 48), 'Pricing page, draft 3', [
      'Hi Aina, draft 3 of the pricing page is ready. I changed the yearly plan box so the saving is easier to see.',
      'Please take a look before the review at 11:00. Comments in the doc are best.',
      'Mei',
    ], preview: 'I changed the yearly plan box. Please look before the review.', unread: true, tag: 'Due 11:00');
    add('t3', 'inbox', daniel, at(0, 9, 20), 'Numbers for the sheet', [
      'Hi Aina, I went through the sheet again. Every row matches the pricing page now.',
      'The only open point is the yearly price. Lena sent a new number today, so we need to pick one.',
      'Daniel',
    ], preview: 'All rows match now. Only the yearly price is still open.', unread: true, file: ('Pricing check.xlsx', 31000));
    add('t4', 'inbox', pine, at(1, 16, 40), 'Your order is on the way', [
      'Hello, your order of 200 launch cards has shipped.',
      'It should arrive on Wednesday. You do not need to do anything.',
      'Pine Street Print',
    ], preview: 'Your 200 launch cards have shipped. They arrive on Wednesday.');
    add('t5', 'inbox', sofia, at(1, 14, 5), 'Launch day plan', [
      'Hi all, here is the plan for Thursday. Each of us has one job and one time.',
      'Aina, you post the news at 09:00. Tell me today if a time is wrong for you.',
      'Sofia',
    ], preview: 'Here is who does what on Thursday. Tell me if a time is wrong.', unread: true, tag: 'Has a task', file: ('Launch day plan.pdf', 120000));
    add('t6', 'sent', me, at(2, 15, 10), 'Legal text for the footer', [
      'Hi Tomas, can we use the short legal text in the footer of the pricing page? The long one does not fit.',
      'Aina',
    ], to: [tomas]);
    add('t6', 'inbox', tomas, at(2, 17, 30), 'Legal text for the footer', [
      'Hi Aina, the legal text is approved.',
      'You can use the short version in the footer of the pricing page. No more changes from my side.',
      'Tomas',
    ], preview: 'Approved. You can use the short version on the pricing page.');
    add('t7', 'inbox', ravi, at(2, 11, 15), 'New icons', [
      'Hi Aina, the new icon set is done.',
      'You will find 24 icons in two sizes in the design folder. Tell me if one looks off.',
      'Ravi',
    ], preview: 'The set is in the design folder. 24 icons in two sizes.', file: ('Icons.zip', 2100000));

    // Bulk mail. It is unread and only shows under "Other".
    const bulk = <(String, String, String, String)>[
      ('Cloud Desk', 'billing@clouddesk.example', 'Your invoice for November', 'Your invoice is ready. The amount is the same as last month.'),
      ('Design Weekly', 'hello@designweekly.example', 'Issue 212: small type, big screens', 'This week: how to set small type so it stays easy to read.'),
      ('Font House', 'news@fonthouse.example', 'Winter sale starts today', 'All text families are 30% off until the end of the month.'),
      ('Rail Tickets', 'no-reply@railtickets.example', 'Your trip on Friday', 'Your seat is booked. The train leaves at 08:14 from platform 3.'),
      ('Stock Shots', 'team@stockshots.example', 'New photos this week', 'We added 240 new photos of offices and cities.'),
      ('Domain Desk', 'support@domaindesk.example', 'Your name renews in 30 days', 'Nothing to do. We will renew it on the day and send you a note.'),
      ('Survey Box', 'notes@surveybox.example', '3 new answers to your survey', 'Three more people answered "Launch card feedback".'),
      ('Print Monthly', 'post@printmonthly.example', 'The December issue is out', 'Inside: paper that feels good and costs less.'),
      ('Lunch Club', 'menu@lunchclub.example', 'Menu for next week', 'Monday is soup day. Pick your lunches before Friday.'),
    ];
    for (var i = 0; i < bulk.length; i++) {
      final b = bulk[i];
      add('b$i', 'inbox', MailAddress(b.$2, b.$1), at(3 + i, 8 + i, 5 * i), b.$3, [b.$4], unread: true, bulk: true);
    }

    add('s1', 'sent', me, at(4, 13, 20), 'Launch cards, final file', [
      'Hello, here is the final file for the 200 launch cards. Please print it as it is.',
      'Aina',
    ], to: [pine], file: ('Launch cards.pdf', 860000));
    add('d1', 'drafts', me, at(1, 18, 2), 'Launch post, first try', [
      'We made pricing simple. One plan for small teams, one for big ones.',
    ], to: const []);
    add('r1', 'archive', sofia, at(12, 9, 0), 'Welcome to North Studio', [
      'Hi Aina, welcome to the team. Your first week is mostly meeting people.',
      'Sofia',
    ]);
    add('r2', 'archive', ravi, at(9, 15, 45), 'Photo shoot dates', [
      'Hi Aina, the photo shoot is on the 14th and 15th. Both days start at 10:00.',
      'Ravi',
    ]);
    add('j1', 'junk', const MailAddress('win@prizes.example', 'Prize Team'), at(5, 3, 12), 'You won a prize', [
      'Click the link to get your prize today.',
    ], unread: true, bulk: true);
  }
}

class _Box {
  _Box(this.account);
  final MailAccount account;
  final msgs = <_Msg>[];
  final tags = <String, String>{};

  static const folders = <(String, String, MailFolderRole)>[
    ('inbox', 'Inbox', MailFolderRole.inbox),
    ('drafts', 'Drafts', MailFolderRole.drafts),
    ('sent', 'Sent', MailFolderRole.sent),
    ('archive', 'Archive', MailFolderRole.archive),
    ('junk', 'Junk', MailFolderRole.junk),
    ('trash', 'Bin', MailFolderRole.trash),
  ];
}

class _Msg {
  _Msg({
    required this.id,
    required this.threadId,
    required this.folderId,
    required this.from,
    required this.date,
    this.to = const [],
    this.cc = const [],
    this.subject = '',
    this.text = '',
    this.preview,
    this.attachments = const [],
    this.unread = false,
    this.flagged = false,
    this.encrypted = false,
    this.mine = false,
    this.bulk = false,
  });

  final String id;
  final String threadId;
  String folderId;
  final MailAddress from;
  final List<MailAddress> to, cc;
  final DateTime date;
  final String subject, text;
  final String? preview;
  final List<MailAttachment> attachments;
  bool unread, flagged;
  final bool encrypted, mine, bulk;

  bool matches(String q) =>
      subject.toLowerCase().contains(q) ||
      text.toLowerCase().contains(q) ||
      from.name.toLowerCase().contains(q) ||
      from.email.toLowerCase().contains(q) ||
      to.any((a) => a.email.toLowerCase().contains(q) || a.name.toLowerCase().contains(q));

  MailMessage view() => MailMessage(
        id: id,
        threadId: threadId,
        from: from,
        to: to,
        cc: cc,
        date: date,
        subject: subject,
        text: text,
        attachments: attachments,
        unread: unread,
        flagged: flagged,
        encrypted: encrypted,
        mine: mine,
      );
}

/// Stand-in AI for tests and screenshots. It gives ready-made text word by
/// word, the way a real model does. It does not think.
class DemoMailAi implements MailAi {
  const DemoMailAi({this.wordDelay = const Duration(milliseconds: 45)});
  final Duration wordDelay;

  static const _summaries = <String, List<String>>{
    'Price list for the launch': ['Lena sent the new price list. The monthly prices did not change.', 'She needs you to confirm the yearly price by Wednesday.'],
    'Pricing page, draft 3': ['Mei changed the yearly plan box on the pricing page.', 'She wants your comments before the 11:00 review.'],
    'Numbers for the sheet': ['All rows in the sheet match the pricing page now.', 'The yearly price is the only open point.'],
    'Your order is on the way': ['Your 200 launch cards have shipped.', 'They should arrive on Wednesday. Nothing to do.'],
    'Launch day plan': ['Sofia shared who does what on launch day.', 'Your part: post the news at 09:00 on Thursday.'],
    'Legal text for the footer': ['The legal text is approved.', 'Use the short version on the pricing page.'],
    'New icons': ['The new icon set is in the design folder.', 'There are 24 icons in two sizes.'],
  };

  Stream<String> _words(String text) async* {
    final words = text.split(' ');
    for (var i = 0; i < words.length; i++) {
      await Future<void>.delayed(wordDelay);
      yield i == 0 ? words[i] : ' ${words[i]}';
    }
  }

  @override
  Stream<String> summarize(List<MailMessage> thread) {
    if (thread.isEmpty) return const Stream.empty();
    // The newest mail from someone else says what the talk is about.
    final last = thread.lastWhere((m) => !m.mine, orElse: () => thread.last);
    final lines = _summaries[last.subject.replaceFirst(RegExp(r'^((Re|Fwd): )+', caseSensitive: false), '')] ??
        ['${last.from.first} wrote about "${last.subject}".', last.text.split(RegExp(r'(?<=[.!?])\s')).first.trim()];
    return _words(lines.join('\n'));
  }

  @override
  Stream<String> draftReply(List<MailMessage> thread, String instruction) {
    if (thread.isEmpty) return const Stream.empty();
    final other = thread.lastWhere((m) => !m.mine, orElse: () => thread.last);
    final first = other.from.first;
    final tone = instruction.toLowerCase();
    final String text;
    if (other.subject == 'Price list for the launch') {
      text = switch (tone) {
        'short' => 'Hi Lena, thanks for the list. We are checking the yearly price now. I will confirm by Wednesday. Aina',
        'firm' => 'Hi Lena, the monthly prices are confirmed. The yearly price is not final yet. Please do not print before I confirm it on Wednesday. Aina',
        _ =>
          'Hi Lena, thank you for sending this so fast! The monthly prices look right. We are taking one more look at the yearly price, and I will confirm by Wednesday, in good time for printing. Best, Aina',
      };
    } else {
      text = switch (tone) {
        'short' => 'Hi $first, thanks, got it. I will look at it today. Aina',
        'firm' => 'Hi $first, I have this. I need until tomorrow morning to answer. Please wait for my reply before you go on. Aina',
        _ => 'Hi $first, thank you for this! I will read it properly today and come back to you before the end of the day. Aina',
      };
    }
    return _words(text);
  }
}
