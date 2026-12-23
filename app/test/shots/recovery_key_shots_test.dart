// The recovery key part of Settings, drawn to PNG files: no key yet, the new
// key, and the quiet line. See shot_helper.dart.
// Run: WREN_SHOTS=/some/folder flutter test test/shots/recovery_key_shots_test.dart
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wren/features/signin/auth_backend.dart';
import 'package:wren/features/signin/signin_controller.dart';
import 'package:wren/shell/app_shell.dart';
import 'package:wren/shell/settings_sheet.dart';
import 'package:wren/state/app_state.dart';

import '../support/demo_ai.dart';
import 'shot_helper.dart';

Future<void> _wait(WidgetTester t, [int n = 12]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Finder _in(String text) => find.descendant(of: find.byType(SettingsSheet), matching: find.text(text));

/// Gives a key as long as a real one (made up here), after [delay].
class _Auth extends DemoAuthBackend {
  _Auth({super.delay, super.recoveryKey, super.recoveryKeyProblem});

  @override
  Future<String> createRecoveryKey() async {
    await super.createRecoveryKey();
    return 'EsTj 3yMp 9WqA 7hLx 2RbN 6fKc 4ZtD 8sVu 5GmY 1PnH 3QwE 7oJr';
  }
}

void main() => shotGroup(() {
      // The key is drawn in Menlo. Without it the picture shows boxes.
      setUpAll(() async {
        final menlo = File('/System/Library/Fonts/Menlo.ttc');
        if (menlo.existsSync()) {
          final bytes = menlo.readAsBytesSync();
          await (FontLoader('Menlo')..addFont(Future.value(ByteData.view(bytes.buffer)))).load();
        }
      });

      Future<void> shot(WidgetTester t, String name, bool dark, RecoveryKeyState state,
              {AuthProblem? problem, Duration delay = const Duration(milliseconds: 450), Future<void> Function(WidgetTester)? act}) =>
          shotScreen(t, 'recovery-$name-${dark ? 'dark' : 'light'}', dark: dark, bare: true, screen: const AppShell(), act: act, overrides: [
            ...demoAi(),
            authBackendProvider.overrideWithValue(_Auth(delay: delay, recoveryKey: state, recoveryKeyProblem: problem)),
            sessionProvider.overrideWith(() => Val<Account?>(DemoAuthBackend.demoAccount)),
            settingsOpenProvider.overrideWith(() => Val(true)),
          ]);

      Future<void> make(WidgetTester t) async {
        await t.tap(_in('Make a recovery key'));
        await _wait(t);
      }

      for (final dark in [false, true]) {
        final d = dark ? 'dark' : 'light';
        testWidgets('no key $d', (t) => shot(t, 'none', dark, RecoveryKeyState.disabled));
        // The key takes longer than the picture: 2.5 s against 2.25 s.
        testWidgets('making $d', (t) => shot(t, 'making', dark, RecoveryKeyState.disabled, delay: const Duration(milliseconds: 2500), act: (t) async {
              await t.tap(_in('Make a recovery key'));
              await t.pump(const Duration(milliseconds: 250));
            }));
        testWidgets('new key $d', (t) => shot(t, 'new', dark, RecoveryKeyState.disabled, act: make));
        testWidgets('new key copied $d', (t) => shot(t, 'copied', dark, RecoveryKeyState.disabled, act: (t) async {
              await make(t);
              await t.tap(_in('Copy'));
              await _wait(t, 3);
            }));
        testWidgets('could not make $d', (t) => shot(t, 'problem', dark, RecoveryKeyState.disabled, problem: const AuthProblem('The server did not answer. Try again.'), act: make));
        testWidgets('set $d', (t) => shot(t, 'set', dark, RecoveryKeyState.enabled));
      }
    });
