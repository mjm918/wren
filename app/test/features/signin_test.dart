import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/features/signin/signin_screen.dart';
import 'package:wren/main.dart';

class FakeProbe implements AiProbe {
  FakeProbe({this.local});
  final LocalModel? local;
  @override
  Future<LocalModel?> findLocal() async => local;
  @override
  Future<List<String>> listModels(String baseUrl, String? key) async {
    if (key != 'good-key') throw const AiSetupProblem('The service said the key is wrong.');
    return ['model-a', 'model-b'];
  }

  @override
  Future<void> checkVoiceKey(String key) async {
    if (key != 'voice-key') throw const AiSetupProblem('ElevenLabs said the key is wrong.');
  }

  @override
  Future<void> tryModel(String baseUrl, String? key, String model) async {}
}

const _fast = Duration(milliseconds: 20);

Future<ProviderContainer> _open(WidgetTester tester, {AuthBackend? auth, AiProbe? probe, MemoryVault? vault, Size size = const Size(1440, 900)}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(overrides: [
    authBackendProvider.overrideWithValue(auth ?? DemoAuthBackend(delay: _fast)),
    aiProbeProvider.overrideWithValue(probe ?? FakeProbe()),
    secretVaultProvider.overrideWithValue(vault ?? MemoryVault()),
  ]);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const WrenApp(home: SignInScreen())));
  await _wait(tester, 800);
  return container;
}

Future<void> _wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 50; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _toSignIn(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField).first, 'north.example.com');
  await _wait(tester, 800);
  expect(find.text('North Studio'), findsOneWidget);
  expect(find.text('Online'), findsOneWidget);
  await tester.tap(find.text('Continue'));
  await _wait(tester, 600);
}

void main() {
  testWidgets('Passkey sign-in on a first device ends in the app', (tester) async {
    final c = await _open(tester);
    expect(find.text('Join your team'), findsOneWidget);
    await _toSignIn(tester);
    expect(find.text('Sign in with a passkey'), findsOneWidget);

    await tester.tap(find.text('Use passkey'));
    await _wait(tester, 1400);
    expect(find.textContaining('Check this'), findsOneWidget);
    expect(find.text('4mT8 Kq2x 9bRw Zc5n'), findsOneWidget);

    await tester.tap(find.text('Copy'));
    await _wait(tester, 200);
    expect(find.text('Copied'), findsOneWidget);
    await tester.tap(find.text('I saved it'));
    await _wait(tester, 600);
    expect(find.text('Connect AI'), findsOneWidget);

    expect(c.read(sessionProvider), isNull);
    await tester.tap(find.text('Open Wren'));
    await _wait(tester, 100);
    expect(c.read(sessionProvider)?.userId, '@aina:north.example.com');
    await _wait(tester, 600);
  });

  testWidgets('A wrong address says so and Continue stays off', (tester) async {
    final c = await _open(tester);
    await tester.enterText(find.byType(TextField).first, 'nothing');
    await _wait(tester, 800);
    expect(find.text('No team server at this address.'), findsOneWidget);
    await tester.tap(find.text('Continue'));
    await _wait(tester, 300);
    expect(c.read(signInProvider).step, 0);
  });

  testWidgets('Password servers show name and password, and can create an account', (tester) async {
    await _open(tester, auth: DemoAuthBackend(delay: _fast, passwordServer: true));
    await _toSignIn(tester);
    expect(find.text('Sign in'), findsWidgets);
    expect(find.text('Password'), findsOneWidget);

    await tester.tap(find.widgetWithText(GestureDetector, 'Sign in').last);
    await _wait(tester, 300);
    expect(find.text('Type your name and password.'), findsOneWidget);

    await tester.tap(find.text('New here? Create an account'));
    await _wait(tester, 300);
    expect(find.text('Sign-up code from your team'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'aina');
    await tester.enterText(find.byType(TextField).at(1), 'secret');
    await tester.enterText(find.byType(TextField).at(2), 'code');
    await tester.tap(find.text('Create account'));
    await _wait(tester, 1400);
    expect(find.textContaining('Check this'), findsOneWidget);
  });

  testWidgets('A later device is checked with matching numbers', (tester) async {
    final c = await _open(tester, auth: DemoAuthBackend(delay: _fast, trust: DeviceTrust.needsCheck));
    await _toSignIn(tester);
    await tester.tap(find.text('Use passkey'));
    await _wait(tester, 1400);
    expect(find.text('Do these match your other device?'), findsOneWidget);
    expect(find.text('47'), findsOneWidget);
    expect(find.text('86'), findsOneWidget);
    await tester.tap(find.text('They match'));
    await _wait(tester, 700);
    expect(find.text('Connect AI'), findsOneWidget);
    expect(c.read(signInProvider).trust, DeviceTrust.trusted);
  });

  testWidgets('Numbers that do not match stop the check; the recovery key works instead', (tester) async {
    await _open(tester, auth: DemoAuthBackend(delay: _fast, trust: DeviceTrust.needsCheck));
    await _toSignIn(tester);
    await tester.tap(find.text('Use passkey'));
    await _wait(tester, 1400);
    await tester.tap(find.text("They don't match"));
    await _wait(tester, 500);
    expect(find.text('The numbers did not match.'), findsOneWidget);

    await tester.tap(find.text('No other device? Use your recovery key'));
    await _wait(tester, 300);
    await tester.enterText(find.byType(TextField).first, 'short');
    await tester.tap(find.text('Unlock'));
    await _wait(tester, 400);
    expect(find.textContaining('That key is not right'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '4mT8 Kq2x 9bRw Zc5n');
    await tester.tap(find.text('Unlock'));
    await _wait(tester, 700);
    expect(find.text('Connect AI'), findsOneWidget);
  });

  testWidgets('Connect AI: finds a local model, checks keys, keeps keys out of the state', (tester) async {
    final vault = MemoryVault();
    final c = await _open(tester, probe: FakeProbe(local: const LocalModel(name: 'llama3.2', baseUrl: 'http://127.0.0.1:11434/v1')), vault: vault);
    await _toSignIn(tester);
    await tester.tap(find.text('Use passkey'));
    await _wait(tester, 1400);
    await tester.tap(find.text('I saved it'));
    await _wait(tester, 700);
    expect(find.text('llama3.2'), findsOneWidget);

    await tester.tap(find.text('Add key').first);
    await _wait(tester, 400);
    await tester.tap(find.text('Provider'));
    await _wait(tester, 400);
    await tester.tap(find.text('Other (web address)'));
    await _wait(tester, 400);
    await tester.enterText(find.byType(TextField).at(0), 'https://ai.example.com/v1/');
    await tester.enterText(find.byType(TextField).at(1), 'bad');
    await _wait(tester, 1000);
    expect(find.text('The service said the key is wrong.'), findsNothing, reason: 'a typed address is asked only after a click');
    await tester.tap(find.text('Get models'));
    await _wait(tester, 400);
    expect(find.text('The service said the key is wrong.'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(1), 'good-key');
    await _wait(tester, 100);
    await tester.tap(find.text('Get models'));
    await _wait(tester, 400);
    await tester.tap(find.text('Model'));
    await _wait(tester, 400);
    await tester.tap(find.text('model-a'));
    await _wait(tester, 400);
    await tester.tap(find.text('Save'));
    await _wait(tester, 600);
    expect(find.text('Added'), findsOneWidget);
    final ai = c.read(aiSetupProvider);
    expect(ai.serviceUrl, 'https://ai.example.com/v1');
    expect(ai.serviceModel, 'model-a');
    expect(await vault.read(AiSetupController.keyService), 'good-key');
    expect(ai.activeIsLocal, isTrue, reason: 'the model on this computer is preferred');

    await tester.tap(find.text('Add key'));
    await _wait(tester, 400);
    await tester.enterText(find.byType(TextField).first, 'voice-key');
    await _wait(tester, 100);
    await tester.tap(find.text('Save'));
    await _wait(tester, 600);
    expect(find.text('Added'), findsNWidgets(2));
    expect(await vault.read(AiSetupController.keyVoice), 'voice-key');
  });

  testWidgets('Sign-in fits the smallest window', (tester) async {
    await _open(tester, size: const Size(1080, 680));
    await _toSignIn(tester);
    await tester.tap(find.text('Use passkey'));
    await _wait(tester, 1400);
    await tester.tap(find.text('I saved it'));
    await _wait(tester, 700);
    expect(find.text('Connect AI'), findsOneWidget);
  });
}
