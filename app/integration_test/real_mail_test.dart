// Real email through the Rust core, against the test mail server in Docker
// (GreenMail; start it with the command in crates/wren-mail/README.md).
//
//   flutter test integration_test/real_mail_test.dart -d macos
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:wren/backend/rust_mail.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/email/mail_models.dart';

import 'support.dart';

const host = String.fromEnvironment('WREN_MAIL_TEST_HOST', defaultValue: '127.0.0.1');

// Test mailboxes of the local test server. The password is "pw-" plus the name.
MailSettings box(String name, {String? password}) => MailSettings(
      email: '$name@example.test',
      name: name[0].toUpperCase() + name.substring(1),
      username: name,
      password: password ?? 'pw-$name',
      incomingHost: host,
      incomingPort: 3143,
      incomingSecure: false,
      outgoingHost: host,
      outgoingPort: 3025,
      outgoingSecure: false,
    );

/// Looks at a folder until a thread passes [ok].
Future<MailThread> waitForThread(RustMailRepository repo, String account, String folder, bool Function(MailThread) ok, {required String why}) async {
  final end = DateTime.now().add(const Duration(seconds: 40));
  while (DateTime.now().isBefore(end)) {
    final threads = await repo.watchThreads(account, folder).first;
    final hit = threads.where(ok).firstOrNull;
    if (hit != null) return hit;
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  fail('Waited 40 s for $why');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(startRealApp);

  testWidgets('Send, read, answer, flag and file real mail', (tester) async {
    final dir = Directory.systemTemp.createTempSync('wren-mail-');
    addTearDown(() => removeFolder(dir));
    final token = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
    final vault = MemoryVault();
    final fay = RustMailRepository(vault: vault, accountsFile: File('${dir.path}/fay.json'));
    final aina = RustMailRepository(vault: MemoryVault(), accountsFile: File('${dir.path}/aina.json'));

    // A wrong password is refused with words a person can read.
    await expectLater(
      fay.addAccount(box('fay', password: 'not-the-password')),
      throwsA(isA<MailProblem>().having((p) => p.message, 'message', contains('password'))),
    );
    expect(await fay.watchAccounts().first, isEmpty);

    final fayAcc = await fay.addAccount(box('fay'));
    final ainaAcc = await aina.addAccount(box('aina'));
    expect(fayAcc.id, 'fay@example.test');
    expect((await fay.watchAccounts().first).single.email, 'fay@example.test');
    expect(await vault.read('mail:${fayAcc.id}'), isNotNull, reason: 'the password is kept in the vault');
    expect(File('${dir.path}/fay.json').readAsStringSync(), isNot(contains('pw-')), reason: 'and never in the accounts file');

    final folders = await fay.watchFolders(fayAcc.id).first;
    final inbox = folders.firstWhere((f) => f.role == MailFolderRole.inbox);
    expect(inbox.id, isNotEmpty);

    // Fay sends Aina a mail with a file.
    final file = File('${dir.path}/price list $token.txt')..writeAsStringSync('yearly: 72\nmonthly: 6\n');
    await fay.send(fayAcc.id, OutgoingMail(to: ['aina@example.test'], subject: 'Price list $token', text: 'Hi Aina, here is the list.\nFay', attachments: [file.path]));

    final got = await waitForThread(aina, ainaAcc.id, 'INBOX', (t) => t.subject == 'Price list $token', why: "Fay's mail in Aina's inbox");
    expect(got.unread, isTrue);
    expect(got.hasAttachments, isTrue);
    expect(got.from.email, 'fay@example.test');
    expect(got.fromTeam, isTrue, reason: 'same mail domain');
    expect(got.encrypted, isFalse, reason: 'normal mail is not end-to-end encrypted, and the app must not say it is');

    final mails = await aina.loadThread(ainaAcc.id, 'INBOX', got.id);
    expect(mails.single.text, contains('here is the list'));
    expect(mails.single.mine, isFalse);
    final att = mails.single.attachments.single;
    expect(att.name, 'price list $token.txt');
    final saved = await aina.saveAttachment(ainaAcc.id, 'INBOX', mails.single.id, att.id, '${dir.path}/saved.txt');
    expect(File(saved).readAsStringSync(), 'yearly: 72\nmonthly: 6\n');

    // Read and flag it.
    await aina.setRead(ainaAcc.id, 'INBOX', got.messageIds, true);
    await aina.setFlagged(ainaAcc.id, 'INBOX', got.messageIds, true);
    final marked = await waitForThread(aina, ainaAcc.id, 'INBOX', (t) => t.id == got.id && !t.unread && t.flagged, why: 'the read and flag marks');
    expect(marked.messageIds, got.messageIds);

    // Aina answers. On Fay's side the answer joins her own mail's thread.
    await aina.send(ainaAcc.id, OutgoingMail(to: ['fay@example.test'], subject: 'Re: Price list $token', text: 'Thanks. Yearly looks right.', inReplyTo: mails.single.id));
    final answer = await waitForThread(fay, fayAcc.id, inbox.id, (t) => t.subject.contains('Price list $token'), why: "Aina's answer in Fay's inbox");
    final answerMails = await fay.loadThread(fayAcc.id, inbox.id, answer.id);
    expect(answerMails.last.text, contains('Yearly looks right'));
    final sent = (await fay.watchFolders(fayAcc.id).first).firstWhere((f) => f.role == MailFolderRole.sent);
    final mine = await waitForThread(fay, fayAcc.id, sent.id, (t) => t.subject == 'Price list $token', why: "Fay's own copy in Sent");
    expect(mine.id, answer.id, reason: 'the answer and the first mail are one conversation');

    // Search finds it; the bin takes it away.
    final found = await aina.watchThreads(ainaAcc.id, 'INBOX', query: 'Price list $token').first;
    expect(found.map((t) => t.id), contains(got.id));
    await aina.trash(ainaAcc.id, 'INBOX', got.messageIds);
    final after = await aina.watchThreads(ainaAcc.id, 'INBOX').first;
    expect(after.where((t) => t.id == got.id), isEmpty);

    // After a restart the account is still there and signs in by itself.
    final again = RustMailRepository(vault: vault, accountsFile: File('${dir.path}/fay.json'));
    expect((await again.watchAccounts().first).single.id, fayAcc.id);
    expect((await again.watchFolders(fayAcc.id).first).any((f) => f.role == MailFolderRole.inbox), isTrue);

    await again.removeAccount(fayAcc.id);
    expect(await again.watchAccounts().first, isEmpty);
    expect(await vault.read('mail:${fayAcc.id}'), isNull, reason: 'removing an account forgets its password');
    fay.dispose();
    aina.dispose();
    again.dispose();
  });
}
