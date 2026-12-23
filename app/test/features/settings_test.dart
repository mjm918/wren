import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/main.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/shell/settings_sheet.dart';
import 'package:wren/state/app_state.dart';
import 'package:wren/widgets/select.dart';

class _Probe implements AiProbe {
  _Probe({this.local});
  final LocalModel? local;
  @override
  Future<LocalModel?> findLocal() async => local;
  @override
  Future<List<String>> listModels(String baseUrl, String? key) async {
    if (key != 'good-key') throw const AiSetupProblem('The service said the key is wrong.');
    return ['big-model', 'small-model'];
  }

  @override
  Future<void> checkVoiceKey(String key) async {
    if (key != 'good-voice') throw const AiSetupProblem('ElevenLabs said the key is wrong.');
  }

  @override
  Future<void> tryModel(String baseUrl, String? key, String model) async {}
}

class _Auth extends DemoAuthBackend {
  int signOuts = 0;
  @override
  Future<void> signOut() async => signOuts++;
}

Future<ProviderContainer> _open(WidgetTester tester, List<Override> overrides) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1440, 900);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(overrides: overrides, child: const WrenApp(home: AppShell())));
  await tester.pump(const Duration(seconds: 3));
  return ProviderScope.containerOf(tester.element(find.byType(AppShell)));
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

/// Lets animations (the sheet, the form sliding open) finish.
Future<void> _wait(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('Settings opens from the sidebar and closes with Esc', (tester) async {
    await _open(tester, [aiProbeProvider.overrideWithValue(_Probe())]);
    expect(find.byType(SettingsSheet), findsNothing);
    // The row with your name at the bottom of the sidebar.
    await tester.tap(find.text('Active'));
    await _wait(tester);
    expect(find.byType(SettingsSheet), findsOneWidget);
    expect(find.text('AI and voice'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _wait(tester);
    expect(find.byType(SettingsSheet), findsNothing);
    await _close(tester);
  });

  testWidgets('Picking Dark changes the look', (tester) async {
    final c = await _open(tester, [aiProbeProvider.overrideWithValue(_Probe()), settingsOpenProvider.overrideWith(() => Val(true))]);
    await tester.tap(find.text('Dark'));
    await _wait(tester);
    expect(c.read(themeModeProvider), ThemeMode.dark);
    await _close(tester);
  });

  testWidgets('A wrong key is refused; a good key is saved and can be removed', (tester) async {
    final vault = MemoryVault();
    final c = await _open(tester, [
      aiProbeProvider.overrideWithValue(_Probe()),
      secretVaultProvider.overrideWithValue(vault),
      settingsOpenProvider.overrideWith(() => Val(true)),
    ]);
    expect(find.text('No model found. Start Ollama or LM Studio.'), findsOneWidget);

    // The chat's AI panel behind the sheet has its own "Add key"; use the one in Settings.
    await tester.tap(find.descendant(of: find.byType(SettingsSheet), matching: find.text('Add key')).first);
    await _wait(tester);
    await tester.tap(find.text('Provider'));
    await _wait(tester);
    await tester.tap(find.text('OpenAI'));
    await _wait(tester);
    // The models come by themselves a moment after the key is in.
    await tester.enterText(find.widgetWithText(TextField, 'Key'), 'bad-key-1');
    await _wait(tester);
    expect(find.text('The service said the key is wrong.'), findsOneWidget);
    expect(c.read(aiSetupProvider).serviceAdded, isFalse);

    await tester.enterText(find.widgetWithText(TextField, 'Key'), 'good-key');
    await _wait(tester);
    expect(find.text('The service said the key is wrong.'), findsNothing);
    await tester.tap(find.text('Save'));
    await _wait(tester);
    expect(c.read(aiSetupProvider).serviceAdded, isFalse, reason: 'no model is picked yet');
    await tester.tap(find.text('Model'));
    await _wait(tester);
    await tester.tap(find.text('small-model'));
    await _wait(tester);
    await tester.tap(find.text('Save'));
    await _wait(tester);
    expect(c.read(aiSetupProvider).serviceAdded, isTrue);
    expect(c.read(aiSetupProvider).activeModel, 'small-model');
    final sheet = find.byType(SettingsSheet);
    expect(find.descendant(of: sheet, matching: find.text('OpenAI')), findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('small-model')), findsOneWidget);
    expect(await vault.read(AiSetupController.keyService), 'good-key');
    expect(await vault.read(AiSetupController.keyServiceUrl), 'https://api.openai.com/v1');

    // Another model, without typing the key again.
    await tester.tap(find.text('Change'));
    await _wait(tester);
    expect(find.widgetWithText(TextField, 'Key (saved)'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(WSelect<String>), matching: find.text('small-model')));
    await _wait(tester);
    await tester.tap(find.text('big-model'));
    await _wait(tester);
    await tester.tap(find.text('Save'));
    await _wait(tester);
    expect(c.read(aiSetupProvider).activeModel, 'big-model');
    expect(await vault.read(AiSetupController.keyService), 'good-key');

    await tester.tap(find.text('Change'));
    await _wait(tester);
    await tester.tap(find.text('Remove'));
    await _wait(tester);
    expect(c.read(aiSetupProvider).serviceAdded, isFalse);
    expect(await vault.read(AiSetupController.keyService), isNull);
    expect(find.text('Pick a provider and paste a key.'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('With a local model and a service you can pick which one answers', (tester) async {
    final c = await _open(tester, [
      aiProbeProvider.overrideWithValue(_Probe(local: const LocalModel(name: 'llama3.2', baseUrl: 'http://127.0.0.1:11434/v1'))),
      settingsOpenProvider.overrideWith(() => Val(true)),
    ]);
    await c.read(aiSetupProvider.notifier).addService(baseUrl: 'https://ai.example.test/v1', key: 'good-key');
    await _wait(tester);
    expect(c.read(aiSetupProvider).activeModel, 'llama3.2');
    await tester.tap(find.text('The service'));
    await _wait(tester);
    expect(c.read(aiSetupProvider).activeModel, 'big-model');
    expect(c.read(aiSetupProvider).activeIsLocal, isFalse);
    await _close(tester);
  });

  testWidgets('Sign out asks first, then goes back to sign-in', (tester) async {
    final auth = _Auth();
    final c = await _open(tester, [
      aiProbeProvider.overrideWithValue(_Probe()),
      authBackendProvider.overrideWithValue(auth),
      sessionProvider.overrideWith(() => Val<Account?>(DemoAuthBackend.demoAccount)),
      settingsOpenProvider.overrideWith(() => Val(true)),
    ]);
    expect(find.textContaining('@aina:north.example.com'), findsOneWidget);
    await tester.tap(find.text('Sign out'));
    await _wait(tester);
    expect(auth.signOuts, 0);
    expect(find.textContaining('Keep your recovery key'), findsOneWidget);
    await tester.tap(find.text('Yes, sign out'));
    await _wait(tester);
    expect(auth.signOuts, 1);
    expect(c.read(sessionProvider), isNull);
    expect(c.read(settingsOpenProvider), isFalse);
    await _close(tester);
  });
}
