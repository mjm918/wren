// The Email screen, drawn to PNG files. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/email_shots_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/email/compose_sheet.dart';
import 'package:wren/features/email/demo_mail.dart';
import 'package:wren/features/email/email_screen.dart';
import 'package:wren/features/email/mail_state.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/state/clock.dart';

import 'shot_helper.dart';

/// The day on the design board: mail from "today", "Tue" and "Mon".
final boardNow = DateTime(2026, 12, 9, 10, 42);

class _Probe implements AiProbe {
  @override
  Future<LocalModel?> findLocal() async => const LocalModel(name: 'Llama 3.2', baseUrl: 'http://127.0.0.1:11434/v1');
  @override
  Future<List<String>> listModels(String baseUrl, String? key) async => ['gpt'];
  @override
  Future<void> checkVoiceKey(String key) async {}
}

/// AI set up with a service on the internet only.
class _ServiceOnly extends AiSetupController {
  @override
  AiSetup build() => const AiSetup(local: LocalState.none, serviceUrl: 'https://ai.example/v1', serviceModel: 'big-model', serviceAdded: true);
}

class _Files implements MailFiles {
  @override
  Future<List<String>> pickFilesToAttach() async => ['/tmp/Price list, checked.xlsx'];
  @override
  Future<String?> pickSavePath(String suggestedName) async => null;
  @override
  Future<String> tempPath(String name) async => '/tmp/$name';
  @override
  Future<void> open(String path) async {}
}

/// The board is drawn with AI set up and every part of the app in place, so
/// AI and the links to other parts are filled with stand-ins here.
List<Override> wired({bool ai = true}) => [
      clockProvider.overrideWithValue(() => boardNow),
      aiProbeProvider.overrideWithValue(_Probe()),
      mailFilesProvider.overrideWithValue(_Files()),
      if (ai) ...[
        mailAiProvider.overrideWithValue(const DemoMailAi()),
        mailAskAiProvider.overrideWithValue((_, _) {}),
        mailMakeTaskProvider.overrideWithValue((_, _) {}),
        mailReadAloudProvider.overrideWithValue((_) {}),
      ],
    ];

Future<void> _wait(WidgetTester t, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _friendly(WidgetTester t) async {
  await t.tap(find.text('Friendly'));
}

void main() => shotGroup(() {
      const s = EmailScreen();
      const small = Size(1080, 680);
      Future<void> shot(WidgetTester t, String name, bool dark,
              {Future<void> Function(WidgetTester)? act, Size size = const Size(1440, 900), List<Override>? overrides}) =>
          shotScreen(t, name, dark: dark, screen: s, section: Section.email, size: size, overrides: overrides ?? wired(), act: act);

      testWidgets('email dark', (t) => shot(t, 'email-dark', true, act: _friendly));
      testWidgets('email light', (t) => shot(t, 'email-light', false, act: _friendly));
      testWidgets('email small dark', (t) => shot(t, 'email-small-dark', true, size: small, act: _friendly));
      testWidgets('email small light', (t) => shot(t, 'email-small-light', false, size: small, act: _friendly));
      // An AI service on the internet: the mail is only summed up when asked.
      testWidgets('ask first light', (t) => shot(t, 'email-askfirst-light', false, overrides: [...wired(), aiSetupProvider.overrideWith(_ServiceOnly.new)]));
      testWidgets('ask first dark small', (t) => shot(t, 'email-askfirst-small-dark', true, size: small, overrides: [...wired(), aiSetupProvider.overrideWith(_ServiceOnly.new)]));
      testWidgets('no ai', (t) => shot(t, 'email-noai-light', false, overrides: wired(ai: false)));
      testWidgets('no ai dark small', (t) => shot(t, 'email-noai-small-dark', true, size: small, overrides: wired(ai: false)));
      testWidgets(
        'team mail, answered',
        (t) => shot(t, 'email-team-sent-dark', true, act: (t) async {
          await t.tap(find.text('Team'));
          await _wait(t, 400);
          await t.tap(find.text('Mei Tanaka').first);
          await _wait(t, 1500);
          await _friendly(t);
          await _wait(t, 1800);
          await t.tap(find.text('Send'));
        }),
      );
      testWidgets(
        'thread with two mails',
        (t) => shot(t, 'email-thread-light', false, act: (t) async {
          await t.tap(find.text('Tomas Berg').first);
        }),
      );
      testWidgets(
        'mailbox menu',
        (t) => shot(t, 'email-menu-dark', true, act: (t) async {
          await t.tap(find.text('Inbox').first);
        }),
      );
      testWidgets(
        'search',
        (t) => shot(t, 'email-search-light', false, act: (t) async {
          await t.tap(find.byTooltip('Search and filter'));
          await _wait(t, 400);
          await t.enterText(find.byType(TextField).first, 'yearly');
        }),
      );
      testWidgets(
        'compose',
        (t) => shot(t, 'email-compose-dark', true, act: (t) async {
          await t.tap(find.byTooltip('New email'));
          await _wait(t, 500);
          final fields = find.descendant(of: find.byType(ComposeSheet), matching: find.byType(TextField));
          await t.enterText(fields.at(0), 'lena@fischerprint.example');
          await t.enterText(fields.at(1), 'Yearly price is confirmed');
          await t.enterText(fields.at(2), 'Hi Lena,\n\nThe yearly price is confirmed. You can print the cards on Thursday.\n\nThanks for waiting,\nAina');
          await t.tap(find.byTooltip('Attach files'));
        }),
      );
      testWidgets(
        'reply light small',
        (t) => shot(t, 'email-reply-small-light', false, size: small, act: (t) async {
          await t.tap(find.byTooltip('Reply'));
        }),
      );
      List<Override> empty() => [
            ...wired(),
            mailRepositoryProvider.overrideWith((ref) => DemoMailRepository(now: () => boardNow, seeded: false)),
          ];
      testWidgets('add account dark', (t) => shot(t, 'email-add-account-dark', true, overrides: empty()));
      testWidgets(
        'add account, filled in, light',
        (t) => shot(t, 'email-add-account-light', false, overrides: empty(), act: (t) async {
          await t.enterText(find.byType(TextField).first, 'aina@gmail.com');
          await _wait(t, 600);
          await t.enterText(find.byType(TextField).at(1), 'app-password');
        }),
      );
      testWidgets(
        'add account, other settings, small',
        (t) => shot(t, 'email-add-account-other-small-dark', true, size: small, overrides: empty(), act: (t) async {
          await t.enterText(find.byType(TextField).first, 'aina@smallhost.example');
          await _wait(t, 600);
        }),
      );
      testWidgets(
        'one more account',
        (t) => shot(t, 'email-add-sheet-light', false, act: (t) async {
          await t.tap(find.text('Inbox').first);
          await _wait(t, 400);
          await t.tap(find.text('Add an account'));
        }),
      );
    });
