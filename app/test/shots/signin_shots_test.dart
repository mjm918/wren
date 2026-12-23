// Sign-in screens drawn to PNG files. See shot_helper.dart.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/ai/ai_setup.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/features/signin/signin_screen.dart';

import 'shot_helper.dart';

class _Probe implements AiProbe {
  @override
  Future<LocalModel?> findLocal() async => const LocalModel(name: 'Llama 3.2', baseUrl: 'http://127.0.0.1:11434/v1');
  @override
  Future<List<String>> listModels(String baseUrl, String? key) async => ['gpt'];
  @override
  Future<void> checkVoiceKey(String key) async {}

  @override
  Future<void> tryModel(String baseUrl, String? key, String model) async {}
}

Future<void> _wait(WidgetTester t, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _team(WidgetTester t) async {
  await t.enterText(find.byType(TextField).first, 'north.example.com');
  await _wait(t, 1500);
}

Future<void> _passkey(WidgetTester t) async {
  await _team(t);
  await t.tap(find.text('Continue'));
  await _wait(t, 800);
}

Future<void> _device(WidgetTester t) async {
  await _passkey(t);
  await t.tap(find.text('Use passkey'));
  await _wait(t, 3000);
}

void main() => shotGroup(() {
      Future<void> shot(WidgetTester t, String name, bool dark, Future<void> Function(WidgetTester) act,
              {DeviceTrust trust = DeviceTrust.firstDevice, bool password = false, Size size = const Size(1440, 900)}) =>
          shotScreen(t, name, dark: dark, bare: true, size: size, screen: const SignInScreen(), act: act, overrides: [
            authBackendProvider.overrideWithValue(DemoAuthBackend(trust: trust, passwordServer: password)),
            aiProbeProvider.overrideWithValue(_Probe()),
          ]);

      testWidgets('1 team dark', (t) => shot(t, 'signin-1-dark', true, _team));
      testWidgets('1 team light', (t) => shot(t, 'signin-1-light', false, _team));
      testWidgets('2 passkey dark', (t) => shot(t, 'signin-2-dark', true, _passkey));
      testWidgets('2 password light', (t) => shot(t, 'signin-2-password-light', false, _passkey, password: true));
      testWidgets('3 first device dark', (t) => shot(t, 'signin-3-key-dark', true, _device));
      testWidgets('3 check dark', (t) => shot(t, 'signin-3-check-dark', true, _device, trust: DeviceTrust.needsCheck));
      testWidgets('4 ai dark', (t) => shot(t, 'signin-4-dark', true, (t) async {
            await _device(t);
            await t.tap(find.text('I saved it'));
            await _wait(t, 800);
          }));
      testWidgets('4 ai add key light small', (t) => shot(t, 'signin-4-add-light-small', false, size: const Size(1080, 680), (t) async {
            await _device(t);
            await t.tap(find.text('I saved it'));
            await _wait(t, 800);
            await t.tap(find.text('Add key').first);
            await _wait(t, 600);
          }));
    });
