import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/email/add_account.dart';
import 'package:wren/features/email/compose_sheet.dart';
import 'package:wren/features/email/demo_mail.dart';
import 'package:wren/features/email/email_screen.dart';
import 'package:wren/features/email/mail_list.dart';
import 'package:wren/features/email/mail_models.dart';
import 'package:wren/features/email/mail_state.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/sidebar.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';
import 'package:wren/widgets/surfaces.dart';

/// Wednesday 9 December 2026, 10:42. The sample mail is dated around it.
final fixedNow = DateTime(2026, 12, 9, 10, 42);

const big = Size(1440, 900);
const small = Size(1080, 680);

class NoLocalAi implements AiProbe {
  @override
  Future<LocalModel?> findLocal() async => null;
  @override
  Future<List<String>> listModels(String baseUrl, String? key) async => const [];
  @override
  Future<void> checkVoiceKey(String key) async {}
}

/// Stands in for the file windows of the system.
class FakeFiles implements MailFiles {
  FakeFiles(this.folder);
  final Directory folder;
  List<String> toAttach = const [];
  final opened = <String>[];

  @override
  Future<List<String>> pickFilesToAttach() async => toAttach;
  @override
  Future<String?> pickSavePath(String suggestedName) async => '${folder.path}/saved/$suggestedName';
  @override
  Future<String> tempPath(String name) async => '${folder.path}/open/$name';
  @override
  Future<void> open(String path) async => opened.add(path);
}

/// The sample mailbox, counting how often it is asked to look for new mail.
class CountingRepo extends DemoMailRepository {
  CountingRepo({required super.now, super.delay, super.seeded});
  final refreshed = <String>[];

  @override
  Future<void> refresh(String accountId) {
    refreshed.add(accountId);
    return super.refresh(accountId);
  }
}

late CountingRepo repo;
late FakeFiles files;

Future<void> open(
  WidgetTester tester, {
  Size size = big,
  bool seeded = true,
  bool dark = false,
  List<Override> overrides = const [],
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  repo = CountingRepo(now: () => fixedNow, delay: const Duration(milliseconds: 20), seeded: seeded);
  addTearDown(repo.dispose);
  final folder = Directory.systemTemp.createTempSync('wren_mail_test');
  addTearDown(() => folder.deleteSync(recursive: true));
  files = FakeFiles(folder);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        clockProvider.overrideWithValue(() => fixedNow),
        aiProbeProvider.overrideWithValue(NoLocalAi()),
        sectionProvider.overrideWith(() => Val(Section.email)),
        if (dark) themeModeProvider.overrideWith(() => Val(ThemeMode.dark)),
        mailRepositoryProvider.overrideWithValue(repo),
        mailFilesProvider.overrideWithValue(files),
        ...overrides,
      ],
      child: const WrenApp(
        home: Scaffold(
          body: WindowGround(child: Row(children: [Sidebar(), Expanded(child: EmailScreen())])),
        ),
      ),
    ),
  );
  await settle(tester, 1500);
}

Future<void> settle(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 50; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

ProviderContainer scope(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(EmailScreen)));
MailView view(WidgetTester tester) => scope(tester).read(mailViewProvider);

Future<String> accountId() async => (await repo.watchAccounts().first).first.id;
Future<List<MailThread>> threadsIn(String folder, {String query = ''}) async =>
    repo.watchThreads(await accountId(), folder, query: query).first;
Future<MailFolder> folderOf(String id) async => (await repo.watchFolders(await accountId()).first).firstWhere((f) => f.id == id);

/// A row of the mail list, found by a text in it.
Finder row(String text) => find.ancestor(of: find.text(text), matching: find.byType(MailRow));
Finder inList(String text) => find.descendant(of: find.byType(MailRow), matching: find.text(text));

/// A small mark that is named for screen readers: "Unread", "Flagged".
Finder marked(String label) => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label);

/// The text boxes of the sheet for writing mail: To, Subject, the mail.
Finder composeField(int i) => find.descendant(of: find.byType(ComposeSheet), matching: find.byType(TextField)).at(i);

/// Cmd on a Mac, Ctrl elsewhere.
Future<void> withCmd(WidgetTester tester, LogicalKeyboardKey key) async {
  final mod = Platform.isMacOS ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft;
  await tester.sendKeyDownEvent(mod);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(mod);
}

const demoAi = DemoMailAi(wordDelay: Duration(milliseconds: 4));

/// AI set up with a model that runs on this computer.
class LocalAiSetup extends AiSetupController {
  @override
  AiSetup build() => const AiSetup(local: LocalState.found, localModel: LocalModel(name: 'Llama 3.2', baseUrl: 'http://127.0.0.1:11434/v1'));
}

/// AI set up with a service on the internet only.
class ServiceAiSetup extends AiSetupController {
  @override
  AiSetup build() => const AiSetup(local: LocalState.none, serviceUrl: 'https://ai.example/v1', serviceModel: 'big-model', serviceAdded: true);
}

/// Counts how often a summary was asked for.
class CountingMailAi implements MailAi {
  int summaries = 0;
  @override
  Stream<String> summarize(List<MailMessage> thread) {
    summaries++;
    return demoAi.summarize(thread);
  }

  @override
  Stream<String> draftReply(List<MailMessage> thread, String instruction) => demoAi.draftReply(thread, instruction);
}

void main() {
  test('a file name from a mail cannot point outside its folder', () {
    expect(safeFileName('report.pdf'), 'report.pdf');
    expect(safeFileName('../../Library/LaunchAgents/x.plist'), 'x.plist');
    expect(safeFileName(r'..\..\Windows\evil.exe'), 'evil.exe');
    expect(safeFileName('/etc/passwd'), 'passwd');
    expect(safeFileName('a\u0000b\nc.txt'), 'abc.txt');
    expect(safeFileName('..'), 'attachment');
    expect(safeFileName('../'), 'attachment');
    expect(safeFileName('Bericht Übersicht.pdf'), 'Bericht Übersicht.pdf');
    expect(safeFileName('photo\u202egpj.exe'), 'photogpj.exe');
    expect(safeFileName('a\u200b\u2066b\ufeff.txt'), 'ab.txt');
    expect(safeFileName('CON'), 'attachment');
    expect(safeFileName('nul.txt'), 'attachment');
    expect(safeFileName('console.txt'), 'console.txt');
  });

  group('the sample mailbox', () {
    late DemoMailRepository r;
    late String acc;
    setUp(() async {
      r = DemoMailRepository(now: () => fixedNow, delay: Duration.zero);
      acc = (await r.watchAccounts().first).first.id;
    });
    tearDown(() => r.dispose());

    Future<List<MailThread>> inFolder(String f, {String query = ''}) => r.watchThreads(acc, f, query: query).first;

    test('knows the servers of well known mail providers', () async {
      final gmail = await r.guessSettings('someone@gmail.com');
      expect(gmail!.incomingHost, 'imap.gmail.com');
      expect(gmail.outgoingHost, 'smtp.gmail.com');
      expect(await r.guessSettings('someone@smallhost.example'), isNull);
    });

    test('adding an account checks what was typed', () async {
      const ok = MailSettings(email: 'new@gmail.com', password: 'secret', incomingHost: 'imap.gmail.com', outgoingHost: 'smtp.gmail.com');
      expect(() => r.addAccount(ok.copyWith(email: 'not an address')), throwsA(isA<MailProblem>()));
      expect(() => r.addAccount(ok.copyWith(password: '')), throwsA(isA<MailProblem>()));
      expect(() => r.addAccount(ok.copyWith(incomingHost: '')), throwsA(isA<MailProblem>()));
      expect(
        () => r.addAccount(ok.copyWith(password: 'wrong')),
        throwsA(isA<MailProblem>().having((p) => p.message, 'message', contains('password is wrong'))),
      );
      final added = await r.addAccount(ok);
      expect((await r.watchAccounts().first).map((a) => a.email), contains('new@gmail.com'));
      expect((await r.watchFolders(added.id).first).map((f) => f.role), contains(MailFolderRole.inbox));
      expect(() => r.addAccount(ok), throwsA(isA<MailProblem>()), reason: 'the same address twice');

      await r.removeAccount(added.id);
      expect((await r.watchAccounts().first).map((a) => a.email), isNot(contains('new@gmail.com')));
    });

    test('the inbox has the mail of the design, newest first', () async {
      final inbox = await inFolder('inbox');
      final main = inbox.where((t) => t.important).toList();
      expect(main.map((t) => t.from.label), [
        'Lena Fischer',
        'Mei Tanaka',
        'Daniel Okafor',
        'Pine Street Print',
        'Sofia Marin',
        'Tomas Berg',
        'Ravi Menon',
      ]);
      expect(main.first.tag, 'Needs reply');
      expect(main.first.hasAttachments, isTrue);
      expect(main.where((t) => t.unread).map((t) => t.from.first), ['Mei', 'Daniel', 'Sofia']);
      expect((await r.watchFolders(acc).first).firstWhere((f) => f.id == 'inbox').unread, 12);
      for (var i = 1; i < inbox.length; i++) {
        expect(inbox[i - 1].date.isBefore(inbox[i].date), isFalse);
      }
    });

    test('search looks in the sender, the subject and the text', () async {
      expect((await inFolder('inbox', query: 'pine street')).single.subject, 'Your order is on the way');
      expect((await inFolder('inbox', query: 'FOOTER')).single.from.label, 'Tomas Berg');
      expect((await inFolder('inbox', query: '24 icons')).single.from.label, 'Ravi Menon');
      expect(await inFolder('inbox', query: 'no such words anywhere'), isEmpty);
    });

    test('read, flag, archive and bin', () async {
      final mei = (await inFolder('inbox')).firstWhere((t) => t.from.first == 'Mei');
      await r.setRead(acc, 'inbox', mei.messageIds, true);
      await r.setFlagged(acc, 'inbox', mei.messageIds, true);
      var now = (await inFolder('inbox')).firstWhere((t) => t.id == mei.id);
      expect(now.unread, isFalse);
      expect(now.flagged, isTrue);

      await r.archive(acc, 'inbox', mei.messageIds);
      expect((await inFolder('inbox')).where((t) => t.id == mei.id), isEmpty);
      expect((await inFolder('archive')).where((t) => t.id == mei.id), hasLength(1));

      await r.trash(acc, 'archive', mei.messageIds);
      expect((await inFolder('archive')).where((t) => t.id == mei.id), isEmpty);
      expect((await inFolder('trash')).where((t) => t.id == mei.id), hasLength(1));
    });

    test('a sent mail lands in Sent, a draft in Drafts', () async {
      await r.send(acc, const OutgoingMail(to: ['lena@fischerprint.example'], subject: 'Lunch on Friday', text: 'Are you free?'));
      final sent = (await inFolder('sent')).firstWhere((t) => t.subject == 'Lunch on Friday');
      expect(sent.from.email, 'lena@fischerprint.example', reason: 'Sent shows who it went to');
      final mails = await r.loadThread(acc, 'sent', sent.id);
      expect(mails.single.mine, isTrue);
      expect(mails.single.text, 'Are you free?');

      expect(() => r.send(acc, const OutgoingMail(to: [], subject: 'x')), throwsA(isA<MailProblem>()));
      expect(() => r.send(acc, const OutgoingMail(to: ['nobody'], subject: 'x')), throwsA(isA<MailProblem>()));

      await r.saveDraft(acc, const OutgoingMail(to: ['mei@northstudio.example'], subject: 'Half done', text: 'Hi Mei'));
      expect((await inFolder('drafts')).map((t) => t.subject), contains('Half done'));
    });

    test('an answer joins the thread and marks it answered', () async {
      final lena = (await inFolder('inbox')).first;
      await r.send(
        acc,
        OutgoingMail(to: const ['lena@fischerprint.example'], subject: 'Re: ${lena.subject}', text: 'Confirmed.', inReplyTo: lena.messageIds.last),
      );
      expect((await inFolder('inbox')).first.tag, 'Replied');
      final talk = await r.loadThread(acc, 'inbox', lena.id);
      expect(talk, hasLength(2));
      expect(talk.last.mine, isTrue);
    });
  });

  group('small helpers', () {
    test('addresses', () {
      expect(splitAddresses(' a@x.io, b@y.io;c@z.io\n'), ['a@x.io', 'b@y.io', 'c@z.io']);
      expect(looksLikeEmail('a@x.io'), isTrue);
      expect(looksLikeEmail('a@x'), isFalse);
      expect(looksLikeEmail('a x@y.io'), isFalse);
    });

    test('dates read like a person says them', () {
      expect(mailListDate(DateTime(2026, 12, 9, 9, 5), fixedNow), '09:05');
      expect(mailListDate(DateTime(2026, 12, 8, 16, 40), fixedNow), 'Tue');
      expect(mailListDate(DateTime(2026, 11, 20, 8), fixedNow), '20 Nov');
      expect(mailListDate(DateTime(2025, 11, 20, 8), fixedNow), '20 Nov 2025');
      expect(mailFullDate(DateTime(2026, 12, 9, 10, 12), fixedNow), 'Today, 10:12');
      expect(mailFullDate(DateTime(2026, 12, 8, 16, 40), fixedNow), 'Tuesday, 16:40');
      expect(mailFullDate(DateTime(2026, 11, 20, 8), fixedNow), '20 November, 08:00');
    });

    test('answers and forwards start with the right people and subject', () {
      const me = MailAccount(id: 'a', email: 'aina@northstudio.example', name: 'Aina Rahman');
      final m = MailMessage(
        id: 'm',
        threadId: 't',
        from: const MailAddress('lena@fischerprint.example', 'Lena Fischer'),
        to: const [MailAddress('aina@northstudio.example', 'Aina Rahman'), MailAddress('mei@northstudio.example', 'Mei Tanaka')],
        cc: const [MailAddress('ravi@northstudio.example', 'Ravi Menon')],
        date: DateTime(2026, 12, 9, 10, 12),
        subject: 'Price list',
        text: 'Line one\n\nLine two',
      );
      final one = replyTo(m, me, fixedNow);
      expect(one.to, 'lena@fischerprint.example');
      expect(one.cc, '');
      expect(one.subject, 'Re: Price list');
      expect(one.text, contains('On Today, 10:12, Lena Fischer wrote:\n> Line one\n>\n> Line two'));
      expect(one.inReplyTo, 'm');

      final all = replyTo(m, me, fixedNow, all: true);
      expect(all.to, 'lena@fischerprint.example, mei@northstudio.example', reason: 'everyone but me');
      expect(all.cc, 'ravi@northstudio.example');

      expect(replySubject('RE: Price list'), 'RE: Price list');
      final fwd = forwardOf(m, fixedNow);
      expect(fwd.subject, 'Fwd: Price list');
      expect(fwd.to, '');
      expect(fwd.text, contains('From: Lena Fischer <lena@fischerprint.example>'));
    });

    test('the sample AI writes a summary and a draft', () async {
      final r = DemoMailRepository(now: () => fixedNow, delay: Duration.zero);
      addTearDown(r.dispose);
      final acc = (await r.watchAccounts().first).first.id;
      final lena = (await r.watchThreads(acc, 'inbox').first).first;
      final mails = await r.loadThread(acc, 'inbox', lena.id);
      const ai = DemoMailAi(wordDelay: Duration.zero);
      expect((await ai.summarize(mails).join()).split('\n'), hasLength(2));
      expect(await ai.draftReply(mails, 'Short').join(), startsWith('Hi Lena, thanks for the list.'));
      expect(await ai.draftReply(mails, 'Firm').join(), isNot(await ai.draftReply(mails, 'Friendly').join()));
    });
  });

  group('adding an account', () {
    testWidgets('with no account the screen asks for one, in plain words', (tester) async {
      await open(tester, seeded: false);
      expect(find.text('Add your email'), findsOneWidget);
      expect(find.byType(MailList), findsNothing);
      expect(find.textContaining('not encrypted end to end'), findsOneWidget);

      await tester.tap(find.text('Other settings'));
      await settle(tester);
      expect(find.text('Incoming mail server'), findsOneWidget);
      expect(find.text('Outgoing mail server'), findsOneWidget);
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        final s = text.data ?? text.textSpan?.toPlainText() ?? '';
        expect(s.contains('IMAP') || s.contains('SMTP') || s.contains('SFU') || s.toLowerCase().contains('token'), isFalse, reason: s);
      }
      await close(tester);
    });

    testWidgets('a known provider fills in the servers, a wrong password is told, the right one opens the mailbox', (tester) async {
      await open(tester, seeded: false);
      final fields = find.descendant(of: find.byType(AddAccount), matching: find.byType(TextField));
      await tester.enterText(fields.at(0), 'aina@gmail.com');
      await settle(tester);
      expect(find.text('Filled in for you'), findsOneWidget);

      await tester.tap(find.text('Other settings'));
      await settle(tester);
      expect(find.widgetWithText(TextField, 'imap.gmail.com'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'smtp.gmail.com'), findsOneWidget);

      await tester.enterText(fields.at(1), 'wrong');
      await tester.tap(find.text('Add account'));
      await settle(tester);
      expect(find.text('The mail server said the password is wrong.'), findsOneWidget);
      expect(find.text('Add your email'), findsOneWidget);

      await tester.enterText(fields.at(1), 'app-password');
      await tester.tap(find.text('Add account'));
      await settle(tester, 1000);
      expect(find.text('Add your email'), findsNothing);
      expect(find.byType(MailList), findsOneWidget);
      expect(view(tester).account!.email, 'aina@gmail.com');
      expect(find.text('No mail here'), findsOneWidget);
      await close(tester);
    });

    testWidgets('an unknown provider opens the server fields and asks for them', (tester) async {
      await open(tester, seeded: false, size: small);
      final fields = find.descendant(of: find.byType(AddAccount), matching: find.byType(TextField));
      await tester.enterText(fields.at(0), 'aina@smallhost.example');
      await settle(tester);
      expect(find.textContaining('We do not know this mail provider'), findsOneWidget);
      expect(find.text('Incoming mail server'), findsOneWidget);

      // The form is taller than this small window, so it scrolls.
      Future<void> add() async {
        await tester.ensureVisible(find.text('Add account'));
        await settle(tester, 300);
        await tester.tap(find.text('Add account'));
      }

      await tester.enterText(fields.at(1), 'secret');
      await add();
      await settle(tester);
      expect(find.text('Fill in the mail servers under Other settings.'), findsOneWidget);

      // The boxes in order: address, password, name, server in, its port, server out, its port.
      await tester.enterText(fields.at(3), 'in.smallhost.example');
      await tester.enterText(fields.at(5), 'out.smallhost.example');
      await add();
      await settle(tester, 1000);
      expect(view(tester).account!.email, 'aina@smallhost.example');
      await close(tester);
    });

    testWidgets('"Check for new mail" in the mailbox list asks the mail engine to look', (tester) async {
      await open(tester);
      expect(repo.refreshed, isEmpty);
      await tester.tap(find.text('Inbox').first);
      await settle(tester);
      await tester.tap(find.text('Check for new mail'));
      await settle(tester);
      expect(repo.refreshed, [await accountId()]);
      expect(find.text('Check for new mail'), findsNothing, reason: 'the list closes');
      expect(tester.takeException(), isNull);
      await close(tester);
    });

    testWidgets('one more account is added from the mailbox list, and an account can be taken out', (tester) async {
      await open(tester);
      await tester.tap(find.text('Inbox').first);
      await settle(tester);
      await tester.tap(find.text('Add an account'));
      await settle(tester);
      expect(find.text('Add your email'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.text('Add your email'), findsNothing, reason: 'Esc closes the sheet');

      await tester.tap(find.text('Inbox').first);
      await settle(tester);
      await tester.tap(find.byTooltip('Remove this account'));
      await settle(tester);
      expect(await repo.watchAccounts().first, hasLength(1), reason: 'it asks first');
      await tester.tap(find.text('Remove'));
      await settle(tester);
      expect(await repo.watchAccounts().first, isEmpty);
      expect(find.text('Add your email'), findsOneWidget);
      await close(tester);
    });
  });

  group('the mail list', () {
    testWidgets('shows the important mail, with unread marks, tags and dates', (tester) async {
      await open(tester);
      expect(find.text('Inbox'), findsOneWidget);
      expect(find.text('12 unread'), findsOneWidget);
      expect(find.byType(MailRow), findsNWidgets(7));
      for (final name in ['Lena Fischer', 'Mei Tanaka', 'Daniel Okafor', 'Pine Street Print', 'Sofia Marin', 'Tomas Berg', 'Ravi Menon']) {
        expect(inList(name), findsOneWidget);
      }
      expect(inList('Needs reply'), findsOneWidget);
      expect(inList('Due 11:00'), findsOneWidget);
      expect(inList('10:12'), findsOneWidget);
      expect(inList('Tue'), findsNWidgets(2));
      expect(find.descendant(of: find.byType(MailRow), matching: marked('Unread')), findsNWidgets(3));
      expect(find.text('Newest first'), findsOneWidget, reason: 'no AI, so nothing claims to be sorted by AI');
      await close(tester);
    });

    testWidgets('the tabs split team mail from the rest', (tester) async {
      await open(tester);
      await tester.tap(find.text('Team'));
      await settle(tester);
      expect(inList('Mei Tanaka'), findsOneWidget);
      expect(inList('Lena Fischer'), findsNothing);
      expect(view(tester).shown.every((t) => t.fromTeam), isTrue);

      await tester.tap(find.text('Other'));
      await settle(tester);
      expect(inList('Lena Fischer'), findsOneWidget);
      expect(inList('Mei Tanaka'), findsNothing);
      expect(view(tester).shown.length, greaterThan(7), reason: 'newsletters live here');
      await close(tester);
    });

    testWidgets('search narrows the list and the filters work', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Search and filter'));
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, 'Search'), 'footer');
      await settle(tester);
      expect(find.byType(MailRow), findsOneWidget);
      expect(inList('Tomas Berg'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, '');
      await settle(tester);
      await tester.tap(find.text('Unread'));
      await settle(tester);
      expect(view(tester).shown.map((t) => t.from.first), ['Mei', 'Daniel', 'Sofia']);

      await tester.tap(find.byTooltip('Search and filter'));
      await settle(tester);
      expect(find.byType(MailRow), findsNWidgets(7), reason: 'closing the search shows all mail again');
      await close(tester);
    });

    testWidgets('picking a row keeps the same font weight', (tester) async {
      await open(tester);
      FontWeight? weight() => tester.widget<Text>(inList('Pine Street Print')).style?.fontWeight;
      final before = weight();
      await tester.tap(inList('Pine Street Print'));
      await settle(tester);
      expect(view(tester).thread!.from.label, 'Pine Street Print');
      expect(weight(), before);
      await close(tester);
    });

    testWidgets('the mailbox list switches folder', (tester) async {
      await open(tester);
      await tester.tap(find.text('Inbox').first);
      await settle(tester);
      for (final name in ['Drafts', 'Sent', 'Archive', 'Junk', 'Bin']) {
        expect(find.text(name), findsOneWidget);
      }
      await tester.tap(find.text('Sent'));
      await settle(tester);
      expect(view(tester).folder!.role, MailFolderRole.sent);
      expect(find.text('Important'), findsNothing, reason: 'the tabs are for the inbox only');
      expect(find.byType(MailRow), findsWidgets);
      await close(tester);
    });
  });

  group('reading mail', () {
    testWidgets('the newest mail opens by itself, with its file and the honest lock line', (tester) async {
      await open(tester);
      expect(view(tester).thread!.subject, 'Price list for the launch');
      expect(find.text('Price list for the launch'), findsNWidgets(2), reason: 'in the list and as the heading');
      expect(find.textContaining('Hi Aina, here is the new price list'), findsOneWidget);
      expect(find.text('Not encrypted. Lena is outside your team.'), findsOneWidget);
      expect(find.text('Price list.xlsx'), findsOneWidget);
      expect(find.text('Sheet, 48 KB'), findsOneWidget);
      expect(find.text('1 of 7'), findsOneWidget);
      await close(tester);
    });

    testWidgets('opening an unread mail marks it read', (tester) async {
      await open(tester);
      expect((await folderOf('inbox')).unread, 12);
      await tester.tap(inList('Mei Tanaka'));
      await settle(tester);
      expect(find.text('11 unread'), findsOneWidget);
      expect((await threadsIn('inbox')).firstWhere((t) => t.from.first == 'Mei').unread, isFalse);
      expect(find.textContaining('draft 3 of the pricing page is ready'), findsOneWidget);

      await tester.tap(find.byTooltip('Mark as unread'));
      await settle(tester);
      expect(find.text('12 unread'), findsOneWidget);
      expect(find.byTooltip('Mark as read'), findsOneWidget);
      await close(tester);
    });

    testWidgets('flag', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Flag'));
      await settle(tester);
      expect((await threadsIn('inbox')).first.flagged, isTrue);
      expect(find.byTooltip('Remove flag'), findsOneWidget);
      expect(find.descendant(of: row('Lena Fischer'), matching: marked('Flagged')), findsOneWidget);

      await tester.tap(find.byTooltip('Remove flag'));
      await settle(tester);
      expect((await threadsIn('inbox')).first.flagged, isFalse);
      await close(tester);
    });

    testWidgets('archive moves the mail and opens the next one', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Archive'));
      await settle(tester);
      expect(inList('Lena Fischer'), findsNothing);
      expect((await threadsIn('archive')).map((t) => t.subject), contains('Price list for the launch'));
      expect(view(tester).thread!.from.label, 'Mei Tanaka');
      expect(find.text('1 of 6'), findsOneWidget);
      await close(tester);
    });

    testWidgets('the Delete button and the Delete key move mail to the bin', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Delete'));
      await settle(tester);
      expect((await threadsIn('trash')).map((t) => t.subject), contains('Price list for the launch'));

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await settle(tester);
      expect((await threadsIn('trash')).map((t) => t.subject), contains('Pricing page, draft 3'));
      expect(find.byType(MailRow), findsNWidgets(5));
      expect(view(tester).thread!.from.label, 'Daniel Okafor');
      await close(tester);
    });

    testWidgets('the Delete key does nothing to the mail while you type', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Search and filter'));
      await settle(tester);
      await tester.enterText(find.widgetWithText(TextField, 'Search'), 'price');
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await settle(tester);
      expect(await threadsIn('trash'), isEmpty);

      // Picking a mail gives the keys back to the list.
      await tester.tap(inList('Lena Fischer'));
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await settle(tester);
      expect((await threadsIn('trash')).map((t) => t.subject), ['Price list for the launch']);
      await close(tester);
    });

    testWidgets('a thread shows the older mail folded and opens it on a tap', (tester) async {
      await open(tester);
      await tester.tap(inList('Tomas Berg'));
      await settle(tester);
      expect(find.textContaining('Hi Aina, the legal text is approved.'), findsOneWidget);
      expect(find.text('Encrypted end to end. Only your team can read it.'), findsOneWidget);
      expect(find.byTooltip('Show this mail'), findsNothing);
      await tester.tap(marked('Show this mail'));
      await settle(tester);
      expect(find.textContaining('can we use the short legal text in the footer'), findsWidgets);
      await close(tester);
    });

    testWidgets('a file is saved where you pick, and Open hands it to the system', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Save Price list.xlsx'));
      await settle(tester);
      expect(File('${files.folder.path}/saved/Price list.xlsx').existsSync(), isTrue);
      expect(find.text('Saved'), findsOneWidget);

      await tester.tap(find.text('Open'));
      await settle(tester);
      expect(files.opened, ['${files.folder.path}/open/Price list.xlsx']);
      await close(tester);
    });
  });

  group('writing mail', () {
    testWidgets('Cmd+N opens the sheet and Esc closes it', (tester) async {
      await open(tester);
      await withCmd(tester, LogicalKeyboardKey.keyN);
      await settle(tester);
      expect(find.byType(ComposeSheet), findsOneWidget);
      expect(find.text('New email'), findsOneWidget);
      expect(find.text('Goes out as normal email. Not encrypted.'), findsWidgets);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.byType(ComposeSheet), findsNothing);
      await close(tester);
    });

    testWidgets('a new mail is sent with Cmd+Enter and shows up in Sent', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('New email'));
      await settle(tester);
      await tester.tap(find.text('Cc, Bcc'));
      await settle(tester);
      await tester.enterText(composeField(0), 'lena@fischerprint.example');
      await tester.enterText(composeField(1), 'mei@northstudio.example');
      await tester.enterText(composeField(3), 'Lunch on Friday');
      await tester.enterText(composeField(4), 'Hi Lena,\n\nAre you free on Friday?');
      files.toAttach = ['/nowhere/Menu.pdf'];
      await tester.tap(find.byTooltip('Attach files'));
      await settle(tester);
      expect(find.text('Menu.pdf'), findsOneWidget);

      await withCmd(tester, LogicalKeyboardKey.enter);
      await settle(tester);
      expect(find.byType(ComposeSheet), findsNothing);

      final sent = (await threadsIn('sent')).firstWhere((t) => t.subject == 'Lunch on Friday');
      final mail = (await repo.loadThread(await accountId(), 'sent', sent.id)).single;
      expect(mail.to.single.email, 'lena@fischerprint.example');
      expect(mail.cc.single.email, 'mei@northstudio.example');
      expect(mail.text, contains('Are you free on Friday?'));
      expect(mail.attachments.single.name, 'Menu.pdf');

      await tester.tap(find.text('Inbox').first);
      await settle(tester);
      await tester.tap(find.text('Sent'));
      await settle(tester);
      expect(inList('Lunch on Friday'), findsOneWidget);
      await close(tester);
    });

    testWidgets('a mail to nobody is not sent and says why', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('New email'));
      await settle(tester);
      final before = (await threadsIn('sent')).length;
      await tester.tap(find.descendant(of: find.byType(ComposeSheet), matching: find.text('Send')));
      await settle(tester);
      expect(find.text('Add at least one person to send to.'), findsOneWidget);
      expect(find.byType(ComposeSheet), findsOneWidget);

      await tester.enterText(composeField(0), 'lena');
      await tester.tap(find.descendant(of: find.byType(ComposeSheet), matching: find.text('Send')));
      await settle(tester);
      expect(find.text('"lena" is not an email address.'), findsOneWidget);
      expect(await threadsIn('sent'), hasLength(before));

      await tester.tap(find.text('Discard'));
      await settle(tester);
      expect(find.byType(ComposeSheet), findsNothing);
      await close(tester);
    });

    testWidgets('Save draft keeps the mail in Drafts, and it can be written on', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('New email'));
      await settle(tester);
      await tester.enterText(composeField(0), 'ravi@northstudio.example');
      await tester.enterText(composeField(1), 'Icons, one question');
      await tester.tap(find.text('Save draft'));
      await settle(tester);
      expect(find.byType(ComposeSheet), findsNothing);
      expect((await threadsIn('drafts')).map((t) => t.subject), contains('Icons, one question'));

      await tester.tap(find.text('Inbox').first);
      await settle(tester);
      await tester.tap(find.text('Drafts'));
      await settle(tester);
      await tester.tap(inList('Icons, one question'));
      await settle(tester);
      await tester.tap(find.text('Keep writing'));
      await settle(tester);
      expect(find.byType(ComposeSheet), findsOneWidget);
      expect(tester.widget<TextField>(composeField(0)).controller!.text, 'ravi@northstudio.example');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      await close(tester);
    });

    testWidgets('Reply, Reply to all and Forward start the sheet the right way', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Reply'));
      await settle(tester);
      expect(tester.widget<TextField>(composeField(0)).controller!.text, 'lena@fischerprint.example');
      expect(tester.widget<TextField>(composeField(1)).controller!.text, 'Re: Price list for the launch');
      expect(tester.widget<TextField>(composeField(2)).controller!.text, contains('> Thanks, Lena'));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);

      await tester.tap(find.byTooltip('Forward'));
      await settle(tester);
      expect(tester.widget<TextField>(composeField(0)).controller!.text, '');
      expect(tester.widget<TextField>(composeField(1)).controller!.text, 'Fwd: Price list for the launch');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);

      await tester.tap(find.byTooltip('Reply to all'));
      await settle(tester);
      expect(find.descendant(of: find.byType(ComposeSheet), matching: find.text('Reply to all')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.byType(ComposeSheet), findsNothing);
      await close(tester);
    });
  });

  group('AI', () {
    testWidgets('with no AI the screen says so calmly, and a typed answer still goes out', (tester) async {
      await open(tester);
      expect(find.text('Needs AI set up'), findsWidgets);
      expect(find.textContaining('Set up AI in Settings'), findsOneWidget);
      expect(find.text('Make a task'), findsNothing);
      expect(find.text('Ask AI'), findsNothing);

      await tester.tap(find.text('Friendly'));
      await settle(tester);
      expect(find.textContaining('Hi Lena, thank you'), findsNothing, reason: 'no AI, no draft');

      await tester.enterText(find.widgetWithText(TextField, 'Write a reply'), 'Confirmed, thanks.');
      await tester.pump();
      await tester.tap(find.text('Send'));
      await settle(tester);
      expect(find.text('Sent to Lena'), findsOneWidget);
      final sent = (await threadsIn('sent')).firstWhere((t) => t.subject == 'Re: Price list for the launch');
      final mail = (await repo.loadThread(await accountId(), 'sent', sent.id)).last;
      expect(mail.text, startsWith('Confirmed, thanks.'));
      expect(mail.text, contains('> Thanks, Lena'), reason: 'the old mail is quoted below');
      expect(inList('Replied'), findsOneWidget);
      await close(tester);
    });

    testWidgets('an AI service on the internet reads a mail only after "Sum up" is pressed', (tester) async {
      final ai = CountingMailAi();
      await open(tester, overrides: [mailAiProvider.overrideWithValue(ai), aiSetupProvider.overrideWith(ServiceAiSetup.new)]);
      await settle(tester, 1000);
      expect(ai.summaries, 0, reason: 'opening a mail sends nothing to the service');
      expect(find.text('Your AI service reads this mail only if you ask.'), findsOneWidget);
      expect(find.text('Only when you ask'), findsOneWidget);
      expect(find.textContaining('Lena sent the new price list'), findsNothing);

      await tester.tap(find.text('Sum up'));
      await settle(tester, 1000);
      expect(ai.summaries, 1);
      expect(find.text('Lena sent the new price list. The monthly prices did not change.'), findsOneWidget);
      expect(find.text('Made by AI'), findsOneWidget);
      expect(find.text('Sum up'), findsNothing);
      await close(tester);
    });

    testWidgets('with AI on this computer the mail gets a summary and a draft in the tone you pick', (tester) async {
      String? task;
      await open(
        tester,
        overrides: [
          mailAiProvider.overrideWithValue(demoAi),
          aiSetupProvider.overrideWith(LocalAiSetup.new),
          mailMakeTaskProvider.overrideWithValue((title, note) => task = '$title | $note'),
        ],
      );
      await settle(tester, 1000);
      expect(find.text('Needs AI set up'), findsNothing);
      expect(find.text('Lena sent the new price list. The monthly prices did not change.'), findsOneWidget);
      expect(find.text('She needs you to confirm the yearly price by Wednesday.'), findsOneWidget);
      expect(find.textContaining('Sorted by AI'), findsNothing, reason: 'nothing sorts mail by AI, so the list does not say so');
      expect(find.text('Newest first'), findsOneWidget);

      await tester.tap(find.text('Make a task'));
      expect(task, startsWith('Price list for the launch | Lena sent the new price list.'));

      await tester.tap(find.text('Short'));
      await settle(tester, 1000);
      expect(find.textContaining('Hi Lena, thanks for the list.', findRichText: true), findsOneWidget);
      await tester.tap(find.text('Friendly'));
      await settle(tester, 1500);
      expect(find.textContaining('thank you for sending this so fast!', findRichText: true), findsOneWidget);
      expect(find.textContaining('Hi Lena, thanks for the list.', findRichText: true), findsNothing);

      await tester.tap(find.text('Edit'));
      await settle(tester);
      final box = find.widgetWithText(TextField, 'Write a reply');
      expect(tester.widget<TextField>(box).controller!.text, contains('I will confirm by Wednesday'));
      await tester.enterText(box, 'Hi Lena, confirmed. Aina');
      await tester.pump();
      await withCmd(tester, LogicalKeyboardKey.enter);
      await settle(tester);
      expect(find.text('Sent to Lena'), findsOneWidget);
      final sent = (await threadsIn('sent')).firstWhere((t) => t.subject == 'Re: Price list for the launch');
      expect((await repo.loadThread(await accountId(), 'sent', sent.id)).last.text, startsWith('Hi Lena, confirmed. Aina'));
      await close(tester);
    });
  });

  group('fits the window', () {
    for (final size in [small, big]) {
      for (final dark in [true, false]) {
        testWidgets('${size.width.toInt()}x${size.height.toInt()} ${dark ? 'dark' : 'light'}', (tester) async {
          await open(tester, size: size, dark: dark, overrides: [mailAiProvider.overrideWithValue(demoAi)]);
          await settle(tester, 1000);
          await tester.tap(find.text('Friendly'));
          await settle(tester, 1500);
          for (final name in ['Tomas Berg', 'Sofia Marin', 'Pine Street Print']) {
            await tester.tap(inList(name));
            await settle(tester);
          }
          await tester.tap(find.byTooltip('Search and filter'));
          await settle(tester);
          await tester.tap(find.text('Inbox').first);
          await settle(tester);
          await tester.tap(find.text('Add an account'));
          await settle(tester);
          await tester.tap(find.text('Other settings'));
          await settle(tester);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await settle(tester);
          await tester.tap(find.byTooltip('Reply to all'));
          await settle(tester);
          await tester.tap(find.text('Cc, Bcc'));
          await settle(tester);
          expect(tester.takeException(), isNull);
          await close(tester);
        });
      }
    }
  });
}
