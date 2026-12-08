// Messenger and shell screens, drawn to PNG files. See shot_helper.dart.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/ai/ai_service.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/features/messenger/messenger_screen.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/state/app_state.dart';

import '../support/demo_ai.dart';
import 'shot_helper.dart';

/// Asks the AI the question from the design, then waits for the answer.
Future<void> _ask(WidgetTester t) async {
  await t.enterText(find.widgetWithText(TextField, 'Ask about this chat'), 'What is still open before Thursday?');
  await t.testTextInput.receiveAction(TextInputAction.done);
  for (var i = 0; i < 40; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  FocusManager.instance.primaryFocus?.unfocus();
  await t.pump(const Duration(milliseconds: 300));
}

void main() => shotGroup(() {
      const m = MessengerScreen();
      testWidgets('messenger dark', (t) => shotScreen(t, 'messenger-dark', dark: true, screen: m, overrides: demoAi(), act: _ask));
      testWidgets('messenger light', (t) => shotScreen(t, 'messenger-light', dark: false, screen: m, overrides: demoAi(), act: _ask));
      testWidgets('ai not set up', (t) => shotScreen(t, 'messenger-ai-off-dark', dark: true, screen: m));
      testWidgets('ai set up, nothing asked', (t) => shotScreen(t, 'messenger-ai-empty-light', dark: false, screen: m, overrides: demoAi(voiceMode: false)));
      testWidgets(
        'ai service on the internet',
        (t) => shotScreen(t, 'messenger-ai-cloud-dark', dark: true, screen: m, overrides: demoAi(ai: DemoAiService(modelName: 'gpt-4o-mini', local: false), voiceMode: false)),
      );
      testWidgets(
        'palette dark',
        (t) => shotScreen(t, 'palette-dark', dark: true, bare: true, screen: const AppShell(), overrides: [
          ...demoAi(),
          paletteOpenProvider.overrideWith(() => Val(true)),
        ]),
      );
      testWidgets(
        'no ai panel light',
        (t) => shotScreen(t, 'messenger-noai-light', dark: false, screen: m, overrides: [
          ...demoAi(),
          aiPanelOpenProvider.overrideWith(() => Val<bool?>(false)),
        ]),
      );
      testWidgets(
        'small window with ai',
        (t) => shotScreen(t, 'messenger-small-ai-light', dark: false, screen: m, size: const Size(1080, 680), act: _ask, overrides: [
          ...demoAi(),
          aiPanelOpenProvider.overrideWith(() => Val<bool?>(true)),
        ]),
      );
      for (final dark in [true, false]) {
        testWidgets(
          'settings ${dark ? 'dark' : 'light'}',
          (t) => shotScreen(t, 'settings-${dark ? 'dark' : 'light'}', dark: dark, bare: true, screen: const AppShell(), overrides: [
            ...demoAi(),
            aiProbeProvider.overrideWithValue(FakeProbe(local: FakeProbe.llama)),
            sessionProvider.overrideWith(() => Val<Account?>(DemoAuthBackend.demoAccount)),
            settingsOpenProvider.overrideWith(() => Val(true)),
          ]),
        );
      }
      testWidgets('small window', (t) => shotScreen(t, 'messenger-small-dark', dark: true, screen: m, size: const Size(1080, 680), overrides: demoAi()));
    });
